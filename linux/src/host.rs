//! The session with one Mac: opens captures, replays its mouse and keyboard, passes everything else along.

use crate::{
    SHELL,
    capture::{self, CURSOR, Cmd, DESKTOP, Margins, SHM, Stream, TRACE},
    clipboard::{self, Event},
    desktop, drag::{self, Load, Said, Way}, files, gpu, log,
    proto::{self, Fields, now_us, send},
    reader, screen,
};
use pipewire as pw;
use serde::Deserialize;
use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    sync::{Arc, Condvar, Mutex, MutexGuard, Weak, atomic::{AtomicBool, Ordering::Relaxed}, mpsc},
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use zbus::{
    blocking::{Connection, MessageIterator, fdo::DBusProxy},
    message::Flags,
    zvariant::{DynamicType, OwnedObjectPath, OwnedValue, Value},
};

pub const SC: (&str, &str) = ("org.gnome.Mutter.ScreenCast", "/org/gnome/Mutter/ScreenCast");
const RD: (&str, &str) = ("org.gnome.Mutter.RemoteDesktop", "/org/gnome/Mutter/RemoteDesktop");
const RD_SESSION: &str = "org.gnome.Mutter.RemoteDesktop.Session";
pub const SC_SESSION: &str = "org.gnome.Mutter.ScreenCast.Session";
const SC_STREAM: &str = "org.gnome.Mutter.ScreenCast.Stream";

type Error = Box<dyn std::error::Error>;
type Row = (u64, i32, i32, i32, i32, i32);

/// A system dialog: recorded as a screen area, its "margins" are x, y, width, height.
fn is_area(window: u64) -> bool { window >> 40 != 0 && window != DESKTOP }

#[derive(Deserialize)]
struct Window { #[serde(rename = "appId")] app: String, #[serde(default)] pid: i32, x: i32, y: i32, w: i32, h: i32, focus: bool, minimized: bool, #[serde(default)] id: u64, #[serde(default)] popup: bool, #[serde(default)] kind: String }

#[derive(Default)]
struct Tables {
    nodes: HashMap<String, u32>, // stream path -> PipeWire node
    margins: HashMap<u64, (Margins, i32)>, // window -> shadow, process
    windows: Vec<Window>,
    told: Vec<serde_json::Value>, // the last list, see `known`
    sound: Option<(String, HashSet<i32>)>, // the program the Mac listens to
    looked: HashSet<i32>, // processes already looked at for `tell_bars`
    pointer: (i32, i32),
    scale: f64,
}

struct Host {
    bus: Connection,
    input: OwnedObjectPath, // RemoteDesktop session
    cast: OwnedObjectPath,  // ScreenCast session
    tables: Mutex<Tables>,
    changed: Condvar,
    streams: Mutex<HashMap<u32, (Arc<Stream>, JoinHandle<()>)>>,
    asked: Mutex<HashMap<u32, (u64, bool)>>, // what the Mac wants to see: window, at half its size. Its stream may still be on its way
    cursor: Mutex<Cursor>,
    pipewire: Mutex<pw::channel::Sender<Cmd>>,
    clipboard: mpsc::Sender<Event>,
    drag: Mutex<Option<Drag>>,
    place: Mutex<(Weak<Stream>, f64, f64)>, // of the Mac's mouse. Weak: a stream still held here would never let its monitor go
    pressed: AtomicBool,
}

/// The stream that tells the cursor, and the window it should be `of`, not before `from`. `used`: the one that has the keyboard, or had it last. See `follow`.
#[derive(Default)]
struct Cursor { of: u64, from: u64, used: u64, told: Option<Arc<Stream>>, busy: bool }

/// What the Mac holds over a window.
struct Drag { hand: drag::Handle, held: bool, started: bool, dropped: Option<Instant>, uris: String }
/// Files that are coming (names), files of the PC (paths from the home folder), addresses, text. `lands`: dropped at once.
#[derive(Deserialize, Default)]
#[serde(default)]
struct Dragged { names: Vec<String>, paths: Vec<String>, uris: Vec<String>, text: String, moves: bool, lands: bool }

pub fn call<B: serde::Serialize + DynamicType>(bus: &Connection, dest: &str, path: &str, iface: &str, method: &str, body: &B) -> Option<zbus::Message> {
    bus.call_method(Some(dest), path, Some(iface), method, body).map_err(|e| log!("{iface}.{method}: {e}")).ok()
}
/// Without waiting for an answer: input must not queue behind a round trip.
pub fn fire<B: serde::Serialize + DynamicType>(bus: &Connection, dest: &str, path: &str, iface: &str, method: &str, body: &B) {
    let m = zbus::Message::method_call(path, method).and_then(|m| m.destination(dest)).and_then(|m| m.interface(iface)).and_then(|m| m.with_flags(Flags::NoReplyExpected)).and_then(|m| m.build(body));
    if let Err(e) = m.and_then(|m| bus.send(&m)) { log!("{method}: {e}"); }
}

/// Every window that is shown takes 27 open files in PipeWire and 23 here, and both may only have 1024 of them. Beyond that,
/// PipeWire hands out invalid ones and gnome-shell crashes on them (pw_mempool_import, 1.0.5), with every program of the session.
fn many_files() {
    let raise = |pid: i32| unsafe {
        let mut l = libc::rlimit { rlim_cur: 0, rlim_max: 0 };
        if libc::prlimit(pid, libc::RLIMIT_NOFILE, std::ptr::null(), &mut l) == 0 && l.rlim_cur < l.rlim_max {
            l.rlim_cur = l.rlim_max;
            if libc::prlimit(pid, libc::RLIMIT_NOFILE, &l, std::ptr::null_mut()) != 0 { log!("open files of {pid}: {}", std::io::Error::last_os_error()); }
        }
    };
    raise(0);
    let me = unsafe { libc::getuid() };
    for p in std::fs::read_dir("/proc").into_iter().flatten().flatten() {
        let Some(pid) = p.file_name().to_str().and_then(|n| n.parse().ok()) else { continue };
        let ours = p.metadata().is_ok_and(|m| std::os::unix::fs::MetadataExt::uid(&m) == me);
        if ours && std::fs::read_to_string(p.path().join("comm")).is_ok_and(|c| c.trim() == "pipewire") { raise(pid); }
    }
}

pub fn run() -> Result<(), Error> {
    many_files();
    let env = |n: &str| std::env::var(n).ok();
    catch_crashes();
    TRACE.store(env("TL_TRACE").is_some(), Relaxed);
    SHM.store(env("TL_SHM").is_some(), Relaxed);
    if env("TL_420").is_some() { gpu::USE_444.store(false, Relaxed); }
    if let Some(q) = env("TL_QP").and_then(|q| q.parse().ok()) { let _ = gpu::QP.set(q); }

    // First of all, so that the way through UDP is found while the rest gets ready.
    let (said, from_mac) = mpsc::channel();
    proto::listen(said);
    let bus = Connection::session()?;
    gpu::init().map_err(|e| format!("VAAPI: {e}"))?;
    wait_unlocked(&bus);
    thread::spawn(|| std::sync::LazyLock::force(&capture::CURSORS));

    let signals = MessageIterator::from(&bus);
    let dbus = DBusProxy::new(&bus)?;
    for r in ["type='signal',interface='org.gnome.Mutter.ScreenCast.Stream',member='PipeWireStreamAdded'", "type='signal',interface='org.gnome.Mutter.RemoteDesktop.Session',member='Closed'",
              "type='signal',interface='org.gnome.Mutter.RemoteDesktop.Session',member='SelectionOwnerChanged'", "type='signal',interface='org.gnome.Mutter.RemoteDesktop.Session',member='SelectionTransfer'",
              "type='signal',interface='org.gnome.Mutter.DisplayConfig',member='MonitorsChanged'",
              &format!("type='signal',path='{}',interface='{}'", SHELL.1, SHELL.2)] { dbus.add_match_rule(zbus::MatchRule::try_from(r)?)?; }

    let need = |m: Option<zbus::Message>| m.ok_or("GNOME refused the session");
    let input: OwnedObjectPath = need(call(&bus, RD.0, RD.1, RD.0, "CreateSession", &()))?.body().deserialize()?;
    let id: OwnedValue = need(call(&bus, RD.0, &input, "org.freedesktop.DBus.Properties", "Get", &(RD_SESSION, "SessionId")))?.body().deserialize()?;
    let cast: OwnedObjectPath = need(call(&bus, SC.0, SC.1, SC.0, "CreateSession", &(HashMap::from([("remote-desktop-session-id", Value::from(id))]),)))?.body().deserialize()?;
    need(call(&bus, RD.0, &input, RD_SESSION, "Start", &()))?;

    let (tx, rx) = pw::channel::channel();
    let (up, ready) = mpsc::channel();
    thread::Builder::new().name("pipewire".into()).spawn(move || capture::run(rx, up))?;
    if !ready.recv()? { return Err("no PipeWire".into()); }
    let clipboard = clipboard::start(bus.clone(), input.to_string());
    let host: &'static Host = Box::leak(Box::new(Host { clipboard, bus: bus.clone(), input, cast, tables: Default::default(), changed: Condvar::new(), streams: Default::default(), asked: Default::default(), cursor: Default::default(), pipewire: Mutex::new(tx), drag: Default::default(), place: Default::default(), pressed: Default::default() }));

    { let bus = bus.clone(); thread::spawn(move || stay_in_memory(&bus)); }

    host.tell_scale();
    let list = bus.call_method(Some(SHELL.0), SHELL.1, Some(SHELL.2), "List", &()).ok().and_then(|m| m.body().deserialize::<(String, Vec<Row>)>().ok());
    send(b'H', 0, &[format!("{{\"protocol\":2,\"extension\":{}}}", list.is_some()).as_bytes()]);
    let reader = list.is_some().then(reader::start);
    match list { Some((json, rows)) => host.windows(json, rows, reader.as_ref()), None => log!("GNOME extension not loaded") }

    let told = reader.clone();
    thread::Builder::new().name("signals".into()).spawn(move || signals.for_each(|m| if let Ok(m) = m { host.signal(&m, told.as_ref()) }))?;
    while let Some((kind, sid, body)) = from_mac.recv().ok().filter(|m| m.0 != 0) { host.handle(kind, sid, &body, reader.as_ref()); }
    // The Mac hung up.
    crate::open::end();
    let all: Vec<u32> = host.streams().keys().copied().collect();
    all.into_iter().for_each(|s| host.close(s));
    let (done, end) = mpsc::channel();
    host.order(Cmd::Quit(done));
    let _ = end.recv_timeout(Duration::from_secs(1));
    proto::close();
    std::process::exit(0)
}

/// What draws, films and plays must never wait for the disk: on a PC short of memory, GNOME alone had 800 MB in the
/// swap, and each forgotten page touched again is a hiccup on the Mac. Until the next restart of the PC.
fn stay_in_memory(bus: &Connection) {
    for unit in ["org.gnome.Shell@wayland.service", "pipewire.service", "pipewire-pulse.service", "wireplumber.service"] {
        if let Err(e) = bus.call_method(Some("org.freedesktop.systemd1"), "/org/freedesktop/systemd1", Some("org.freedesktop.systemd1.Manager"), "SetUnitProperties", &(unit, true, vec![("MemorySwapMax", Value::from(0u64))])) { log!("GNOME may be swapped out: {e}"); break; }
    }
    // This program: what it has used so far, and again later for what came since. Not MCL_FUTURE, which makes
    // the video driver's own reservations fail once the limit of locked memory is reached.
    loop {
        if unsafe { libc::mlockall(libc::MCL_CURRENT | libc::MCL_ONFAULT) } != 0 { log!("this program may be swapped out: {}", std::io::Error::last_os_error()); return; }
        thread::sleep(Duration::from_secs(20));
    }
}

/// GNOME refuses any capture while the screen is locked: tell the Mac, then wait for the user to unlock.
fn wait_unlocked(bus: &Connection) {
    let locked = || bus.call_method(Some("org.gnome.ScreenSaver"), "/org/gnome/ScreenSaver", Some("org.gnome.ScreenSaver"), "GetActive", &()).ok().and_then(|m| m.body().deserialize::<bool>().ok()).unwrap_or(false);
    let mut told = false;
    while locked() {
        if !told { log!("the PC is locked, waiting"); send(b'Z', 0, &[b"locked"]); told = true; }
        thread::sleep(Duration::from_millis(500));
        if proto::alone() { std::process::exit(0); }
    }
}

impl Host {
    fn tables(&self) -> MutexGuard<'_, Tables> { self.tables.lock().unwrap_or_else(|e| e.into_inner()) }
    fn asked(&self) -> MutexGuard<'_, HashMap<u32, (u64, bool)>> { self.asked.lock().unwrap_or_else(|e| e.into_inner()) }
    fn streams(&self) -> MutexGuard<'_, HashMap<u32, (Arc<Stream>, JoinHandle<()>)>> { self.streams.lock().unwrap_or_else(|e| e.into_inner()) }
    fn order(&self, c: Cmd) { let _ = self.pipewire.lock().unwrap().send(c); }

    // ------------------------------------------------------------ from GNOME

    fn signal(&'static self, m: &zbus::Message, reader: Option<&reader::Orders>) {
        let h = m.header();
        let (Some(name), Some(path)) = (h.member(), h.path()) else { return };
        let b = m.body();
        match name.as_str() {
            "PipeWireStreamAdded" => if let Ok(n) = b.deserialize() { self.tables().nodes.insert(path.to_string(), n); self.changed.notify_all(); },
            "Changed" if path.as_str() == SHELL.1 => if let Ok((json, rows)) = b.deserialize() { self.windows(json, rows, reader) },
            "Resized" => if let Ok(id) = b.deserialize::<u64>() { send(b'R', 0, &[&id.to_le_bytes()]) },
            // Only the Mac app whose mouse did it cares.
            "Dragged" => if let Ok(j) = b.deserialize::<String>() && { if TRACE.load(Relaxed) { log!("dragged {j}"); } self.pressed.load(Relaxed) } { thread::spawn(move || send(b'J', 0, &[serde_json::json!({"dragged": files::dragged(&j)}).to_string().as_bytes()])); },
            "Grab" => if let Ok((id, moving)) = b.deserialize::<(u64, bool)>() { send(b'G', 0, &[&id.to_le_bytes(), &[moving as u8]]) },
            "Closed" if *path == *self.input => { log!("GNOME closed the session"); send(b'Z', 0, &[]); proto::close(); crate::open::end(); unsafe { libc::_exit(0) } }
            "SelectionOwnerChanged" if *path == *self.input => if let Ok(o) = b.deserialize::<HashMap<String, OwnedValue>>() {
                let types = o.get("mime-types").and_then(|v| <(Vec<String>,)>::try_from(v.try_clone().ok()?).ok()).map(|t| t.0).unwrap_or_default();
                let _ = self.clipboard.send(Event::Owner(types, o.get("session-is-owner").is_some_and(|v| bool::try_from(v).unwrap_or(false))));
            },
            "SelectionTransfer" if *path == *self.input => if let Ok((mime, serial)) = b.deserialize() { let _ = self.clipboard.send(Event::Asked(mime, serial)); },
            "MonitorsChanged" => { thread::spawn(move || { self.tell_scale(); desktop::arrange(&self.bus) }); }
            _ => {}
        }
    }

    fn tell_scale(&self) {
        let k = desktop::scale(&self.bus);
        let mut t = self.tables();
        if t.scale != k { t.scale = k; send(b'D', 0, &[&(k as f32).to_le_bytes()]); }
    }

    fn windows(&'static self, json: String, rows: Vec<Row>, reader: Option<&reader::Orders>) {
        {
            let mut t = self.tables();
            t.margins = rows.into_iter().map(|(id, l, t, r, b, pid)| (id, (Margins { l, t, r, b }, pid))).collect();
            t.windows = serde_json::from_str(&json).unwrap_or_default();
            crate::open::front(t.windows.iter().find(|w| w.focus && !w.popup).map_or("", |w| &w.app));
            for (s, _) in self.streams().values().filter(|(s, _)| !is_area(s.win)) { if let Some((m, _)) = t.margins.get(&s.win) { s.set_margins(*m); } }
        }
        self.changed.notify_all();
        let used = self.tables().windows.iter().find(|w| w.focus && !w.popup && !is_area(w.id)).map(|w| w.id);
        if let Some(w) = used.filter(|w| std::mem::replace(&mut self.cursor().used, *w) != *w) { self.follow(Some(w), false); }
        if TRACE.load(Relaxed) { log!("{} list {}", now_us() / 1000 % 100000, self.tables().windows.iter().filter(|w| w.focus).map(|w| format!("{}x{}", w.w, w.h)).collect::<String>()); }
        self.tell_bars();
        if self.known(&json) { return; }
        send(b'W', 0, &[json.as_bytes()]);
        self.route_sound();
        if let Some(r) = reader { let _ = r.send(reader::Order::Windows(json)); }
    }

    /// Nothing in that list is new for a small app of the Mac: only titles of other programs have changed, and it does not show them.
    fn known(&self, json: &str) -> bool {
        let Some(only) = reader::ONLY.get() else { return false };
        let mut list: Vec<serde_json::Value> = serde_json::from_str(json).unwrap_or_default();
        for w in &mut list { if w["parent"] == 0 && w["appId"] != only.as_str() { w["title"].take(); } }
        let mut t = self.tables();
        let same = t.told == list;
        t.told = list;
        same
    }

    /// The programs whose title bars are drawn by Qt, before their windows: the Mac puts its own bar instead.
    fn tell_bars(&self) {
        let mut t = self.tables();
        let new: Vec<i32> = t.windows.iter().map(|w| w.pid).filter(|p| *p > 0 && !t.looked.contains(p)).collect::<HashSet<_>>().into_iter().collect();
        t.looked.extend(&new);
        drop(t);
        let qt: Vec<i32> = new.into_iter().filter(|p| std::fs::read(format!("/proc/{p}/maps")).is_ok_and(|m| [&b"libQt5WaylandClient"[..], b"libQt6WaylandClient"].iter().any(|n| m.windows(n.len()).any(|w| w == *n)))).collect();
        if !qt.is_empty() { send(b'J', 0, &[serde_json::json!({"qt": qt}).to_string().as_bytes()]); }
    }

    /// The program may have started, or have new processes.
    fn route_sound(&self) {
        let mut t = self.tables();
        let Some((app, before)) = t.sound.take() else { return };
        let pids: HashSet<i32> = if app == "*" { HashSet::from([0]) } else { t.windows.iter().filter(|w| w.app == app && w.pid > 0).map(|w| w.pid).collect() };
        if pids != before { self.order(Cmd::Sound(true, pids.clone())); }
        t.sound = Some((app, pids));
    }

    // ------------------------------------------------------------ from the Mac

    fn handle(&'static self, kind: u8, sid: u32, p: &[u8], reader: Option<&reader::Orders>) {
        let stream = self.streams().get(&sid).map(|(s, _)| s.clone());
        let mut f = Fields(p);
        let shell = |method: &str, win: u64| if win != 0 { fire(&self.bus, SHELL.0, SHELL.1, SHELL.2, method, &(win,)) };
        let win = match (&stream, kind) { (None, b'F' | b'Q') if sid == 0 => Fields(p).u64().unwrap_or(0), _ => self.asked().get(&sid).map_or(0, |a| a.0) };
        let _: Option<()> = (|| {
            match kind {
                b'a' => { let seq = f.u32()?; proto::shown(sid, seq); stream?.acknowledge(seq) }
                b'I' => stream?.want_key(),
                b'r' => stream?.expect_resize(),
                b'h' => { let on = f.u8()? != 0; if let Some(a) = self.asked().get_mut(&sid) { a.1 = on; } stream?.halve(on) }
                b'n' => stream?.hide(f.u8()? != 0),
                b'O' => {
                    let win = f.u64()?;
                    let half = win != DESKTOP && f.u8() == Some(1);
                    let screen = f.u16().zip(f.u16()).zip(f.u8()).map(|((w, h), s)| (w as u32, h as u32, s)).filter(|s| s.0 > 0);
                    self.asked().insert(sid, (win, half));
                    // A window may take seconds on a busy PC: the mouse and the keyboard of the others do not wait for it.
                    if win == DESKTOP { self.open(sid, win, screen) } else { thread::spawn(move || self.open(sid, win, screen)); }
                }
                b't' => { let _ = self.clipboard.send(Event::On(f.u8()? != 0, f.u8() == Some(1))); }
                b'i' => { let _ = self.clipboard.send(Event::Coming(p.to_vec())); }
                b'T' => { let _ = self.clipboard.send(Event::Mac(p.to_vec())); }
                b'X' => { proto::hide(sid); let win = self.asked().remove(&sid).map_or(0, |a| a.0); if win == DESKTOP { self.close(sid) } else { thread::spawn(move || self.close(sid)); } }
                b'M' => {
                    let (s, x, y) = (stream?, f.f32()? as f64, f.f32()? as f64);
                    if !x.is_finite() || !y.is_finite() { return None; }   // a program that moves the mouse of the Mac can send that
                    let (m, k) = if is_area(s.win) { (Margins::default(), 1.) } else { (s.margins(), self.pointer_scale(s.win)) };
                    if s.win == DESKTOP { self.tables().pointer = (x as i32, y as i32); }
                    let at = ((x + m.l as f64) / k, (y + m.t as f64) / k);
                    // Until it has started, a drag needs the pointer to stay on the window it starts from.
                    *self.place.lock().unwrap() = (Arc::downgrade(&s), at.0, at.1);
                    if !is_area(s.win) && self.tables().windows.iter().any(|w| w.id == s.win && !w.popup) { self.follow(Some(s.win), true); }   // a menu belongs to its window
                    if self.drag().as_ref().is_none_or(|d| d.started) { self.point(0.); }
                }
                b'B' => { let (b, down) = (f.u32()? as i32, f.u8()? != 0); self.pressed.store(down, Relaxed); self.input("NotifyPointerButton", &(b, down)) }
                b'K' => self.input("NotifyKeyboardKeycode", &(f.u32()?, f.u8()? != 0)),
                // A whole shortcut, by its name: "ctrl+comma".
                b'k' => {
                    let keys = crate::hig::syms(&String::from_utf8_lossy(p)).unwrap_or_default();
                    for (k, down) in keys.iter().map(|k| (k, true)).chain(keys.iter().rev().map(|k| (k, false))) { self.input("NotifyKeyboardKeysym", &(*k, down)); }
                }
                b'A' => { // pixels
                    let (x, y, source) = (f.f32()? as f64, f.f32()? as f64, f.u8()?);
                    let k = if std::env::var_os("TL_RAW_SCROLL").is_some() { 1. } else { let c = self.scroll_of(win); if source & 2 != 0 { c.0 } else { c.1 } };
                    self.input("NotifyPointerAxis", &(x / k, y / k, source as u32))
                }
                b'F' => shell("Activate", win),
                b'Q' => shell("Close", win),
                b'R' => { let (w, h) = (f.u16()? as i32, f.u16()? as i32); if TRACE.load(Relaxed) { log!("{} asked {w}x{h}", now_us() / 1000 % 100000); } if let Some(s) = &stream { s.expect_size(w, h); } if win != 0 { fire(&self.bus, SHELL.0, SHELL.1, SHELL.2, "Resize", &(win, w, h)) } }
                b'l' => if self.drag().is_none() {   // a drag needs the pointer
                    *self.place.lock().unwrap() = Default::default();
                    fire(&self.bus, SHELL.0, SHELL.1, SHELL.2, "Leave", &())
                }
                b'w' => shell("Redraw", win),
                b'u' => { let on = f.u8()? != 0; if win != 0 { fire(&self.bus, SHELL.0, SHELL.1, SHELL.2, "Fullscreen", &(win, on)) } }
                b'd' => match f.u8()? {
                    1 => {
                        let what: Dragged = serde_json::from_slice(f.0).map_err(|e| log!("drag: {e}")).ok()?;
                        self.give_up();
                        self.drag_over(win, what);
                    }
                    2 => {
                        // With the files that came meanwhile: if they are not where the app was told, once more.
                        let came: Vec<String> = serde_json::from_slice(f.0).unwrap_or_default();
                        let uris = files::list(came.iter().map(Path::new));
                        let mut g = self.drag();
                        match g.as_mut() {
                            Some(d) if came.is_empty() || d.uris == uris => d.dropped = Some(Instant::now()),
                            _ if came.is_empty() => {}
                            _ => { drop(g); self.give_up(); self.drag_over(win, Dragged { paths: came, moves: true, lands: true, ..Default::default() }); }
                        }
                    }
                    // The Mac goes on with what was dragged out of a window of the PC. Escape ends it here without a drop.
                    3 => {
                        fire(&self.bus, SHELL.0, SHELL.1, SHELL.2, "Leave", &());
                        for down in [true, false] { self.input("NotifyKeyboardKeycode", &(1u32, down)); }
                        self.input("NotifyPointerButton", &(0x110, false));
                        self.pressed.store(false, Relaxed);
                    }
                    _ => self.give_up(),
                },
                b'N' => fire(&self.bus, SHELL.0, SHELL.1, SHELL.2, "Client", &(f.u8()? != 0,)),
                b'J' => { let _ = reader?.send(reader::Order::Mac(String::from_utf8_lossy(p).into_owned())); }
                b'S' => {
                    let on = f.u8()? != 0;
                    let app = String::from_utf8_lossy(f.0).into_owned();
                    self.tables().sound = on.then(|| (app, HashSet::new()));
                    if on { self.route_sound() } else { self.order(Cmd::Sound(false, HashSet::new())) }
                }
                b'D' => { let (bus, w, h, s) = (self.bus.clone(), f.u16()? as u32, f.u16()? as u32, f.u8()? as u32); thread::spawn(move || screen::want(&bus, w, h, s)); }
                b'm' => self.order(Cmd::Mic(f.u8()? != 0)),
                b'U' | b'v' => self.order(Cmd::Voice(p.to_vec(), kind == b'v')),
                b'g' => crate::slow::told(p),
                b'P' => send(b'P', 0, &[&p[..p.len().min(8)], &now_us().to_le_bytes()]),
                _ => {}
            }
            Some(())
        })();
    }

    /// The pointer goes where the Mac's mouse is.
    fn point(&self, aside: f64) {
        let p = self.place.lock().unwrap();
        if let Some(s) = p.0.upgrade() { self.input("NotifyPointerMotionAbsolute", &(s.path.as_str(), p.1 + aside, p.2)); }
    }
    fn drag(&self) -> MutexGuard<'_, Option<Drag>> { self.drag.lock().unwrap_or_else(|e| e.into_inner()) }

    /// The Mac drags something over a window. The pointer of the PC is already where its mouse is.
    fn drag_over(&'static self, win: u64, d: Dragged) {
        let say = |what: &str, on: bool| send(b'J', 0, &[serde_json::json!({"drag": {what: on}}).to_string().as_bytes()]);
        let raise = |win: u64| fire(&self.bus, SHELL.0, SHELL.1, SHELL.2, "Raise", &(win,));
        if win != 0 && win != DESKTOP { raise(win); }
        let uris = files::list(files::landing(&d.names).iter().map(PathBuf::as_path)) + &files::list(d.paths.iter().map(|p| files::real(p)).collect::<Vec<_>>().iter().map(PathBuf::as_path)) + &d.uris.iter().map(|u| format!("{u}\r\n")).collect::<String>();
        let display = call(&self.bus, SHELL.0, SHELL.1, "org.freedesktop.DBus.Properties", "Get", &(SHELL.2, "Display")).and_then(|m| m.body().deserialize::<OwnedValue>().ok()).and_then(|v| String::try_from(v).ok()).unwrap_or("wayland-0".into());
        let (lands, (tx, mut rx)) = (d.lands, mpsc::channel());
        // What was only sent to be put in a folder does not stay in ours as well. The original of a file that is only lent stays where it is.
        let moves = d.moves && !d.paths.iter().any(|p| !p.starts_with('/') && !files::real(p).starts_with(crate::apps::home()));
        let folder = self.tables().windows.iter().any(|w| w.id == win && ["nautilus", "nemo", "thunar", "dolphin", "pcmanfm"].iter().any(|n| w.app.to_lowercase().contains(n)));
        let how = if folder && moves && (lands || !d.names.is_empty()) { Way::Move } else if moves { Way::Either } else { Way::Copy };
        // Where the pointer of the PC is, and stays until the drag has started: the mouse of the Mac goes on meanwhile.
        let here = || { let p = self.place.lock().unwrap(); p.0.upgrade().map(|s| (s.path.to_string(), p.1, p.2)) };
        let mut from = here();
        let load = Load { uris: uris.clone(), text: d.text, way: how };
        let hand = match drag::start(&display, load.clone(), tx) { Ok(h) => h, Err(e) => { log!("drag: {e}"); return say("over", false); } };
        *self.drag() = Some(Drag { hand, held: false, started: false, dropped: lands.then(Instant::now), uris });
        thread::spawn(move || {
            // Slow is not unwilling: an app that was in the swap, or a GNOME out of breath, may need seconds before the first answer.
            const TO_START: Duration = Duration::from_secs(5);
            const SILENT: Duration = Duration::from_secs(4);
            const UNWILLING: Duration = Duration::from_millis(1600);
            let (began, mut started, mut answered, mut wanted, mut up, mut step) = (Instant::now(), None::<Instant>, None::<Instant>, None::<Instant>, false, 0.);
            let mut tried = began;
            let ms = |t: Option<Instant>| t.map_or("never".into(), |t| format!("{} ms", (t - began).as_millis()));
            loop {
                let s = match rx.recv_timeout(Duration::from_millis(16)) { Ok(s) => Some(s), Err(mpsc::RecvTimeoutError::Timeout) => None, Err(_) => break };
                if TRACE.load(Relaxed) && let Some(s) = s { log!("{} drag: {s:?}", now_us() / 1000 % 100000); }
                match s {
                    Some(Said::Under) => if let Some(d) = self.drag().as_mut() && !d.held { d.held = true; self.input("NotifyPointerButton", &(0x110, true)); },
                    Some(Said::Started) => {
                        started = Some(Instant::now());
                        if let Some(d) = self.drag().as_mut() { d.started = true; }
                        self.point(0.);
                        say("started", true);
                    }
                    Some(Said::Answered) => answered = Some(Instant::now()),
                    Some(Said::Wanted(on)) => { wanted = on.then(Instant::now); say("wanted", on); }
                    Some(Said::Over(taken)) => {
                        if up && !taken { log!("drag: not taken; started after {}, first answer after {}, over after {} ms", ms(started), ms(answered), began.elapsed().as_millis()); }
                        say("over", taken);
                        break;
                    }
                    None => {}
                }
                if up { if began.elapsed() > Duration::from_secs(90) { break; } continue; }   // the app reads what it got after the button is up
                let (mut g, now) = (self.drag(), Instant::now());
                let Some(d) = g.as_mut() else { continue };
                let Some(start) = started else {
                    if began.elapsed() > TO_START { log!("drag: it never started"); drop(g); self.give_up(); }
                    else if tried.elapsed() > Duration::from_millis(500) {
                        // The pointer was taken elsewhere meanwhile: once more, from where the mouse is now.
                        if std::mem::take(&mut d.held) { self.input("NotifyPointerButton", &(0x110, false)); }
                        drop(g);
                        from = here();
                        if let Some((path, x, y)) = &from { self.input("NotifyPointerMotionAbsolute", &(path.as_str(), *x, *y)); }
                        let (tx, r) = mpsc::channel();
                        match drag::start(&display, load.clone(), tx) {
                            Ok(hand) => {
                                rx = r;
                                let old = match self.drag().as_mut() { Some(d) => std::mem::replace(&mut d.hand, hand), None => hand };
                                old.stop();
                            }
                            Err(e) => log!("drag: {e}"),
                        }
                        log!("drag: started again after {} ms", began.elapsed().as_millis());
                        tried = Instant::now();
                    } else if !d.held && tried.elapsed() > Duration::from_millis(50) && let Some((path, x, y)) = &from {
                        // GNOME may only notice what came under the pointer once it moves.
                        step = 1. - step;
                        self.input("NotifyPointerMotionAbsolute", &(path.as_str(), x + step, *y));
                    }
                    continue
                };
                let Some(dropped) = d.dropped else { continue };
                // The app may not have seen it yet, or only shows where it takes things once something is over it: a hand moves a little.
                // A browser says yes before the page has: that yes has to last.
                let enough = if let Some(w) = wanted { now - w > Duration::from_millis(100) && now - start > Duration::from_millis(if lands { 260 } else { 0 }) }
                    else { now - start > if answered.is_some() { UNWILLING } else { SILENT } && now - dropped > Duration::from_millis(600) && answered.is_none_or(|a| now - a > Duration::from_millis(600)) };
                if enough {
                    self.input("NotifyPointerButton", &(0x110, false));
                    say("dropped", true);
                    (up, *g) = (true, None);
                } else { step = 1. - step; self.point(step); }
            }
            raise(0);
        });
    }
    /// The mouse left, or the Mac changed its mind. What was offered goes away first: the button may be over some app when it goes up.
    fn give_up(&self) {
        let Some(d) = self.drag().take() else { return };
        if d.held { fire(&self.bus, SHELL.0, SHELL.1, SHELL.2, "Leave", &()); }
        d.hand.stop();
        if d.held { self.input("NotifyPointerButton", &(0x110, false)); }
    }

    /// Mutter films a window when its stream starts, then only when something changes in it. PipeWire loses that first picture when
    /// this side is too busy, with other windows for instance: one where nothing moves would never appear.
    fn insist(&self, sid: u32, win: u64) {
        let Some(s) = self.streams().get(&sid).map(|s| s.0.clone()) else { return };
        for ms in [600, 1200, 2400] {   // 30 at once take up to 400 ms by themselves; not for ever, GNOME may have nothing to film
            if s.seen(Duration::from_millis(ms)) { return; }
            log!("stream {sid}: no picture yet");
            fire(&self.bus, SHELL.0, SHELL.1, SHELL.2, "Redraw", &(win,));
        }
    }
    fn input<B: serde::Serialize + DynamicType>(&self, method: &str, body: &B) { fire(&self.bus, RD.0, &self.input, RD_SESSION, method, body) }

    fn open(&'static self, sid: u32, win: u64, screen: Option<(u32, u32, u8)>) {
        // GNOME may be too busy to answer: that is no reason for a window never to appear.
        for i in 0..if win == DESKTOP { 2 } else { 4 } {
            if !self.asked().contains_key(&sid) { return; }   // closed in the meantime
            if i > 0 { log!("stream {sid}: again"); thread::sleep(Duration::from_millis(250 * i)); }
            if self.try_open(sid, win, screen).is_some() {
                if !self.asked().contains_key(&sid) { self.close(sid); } else if win != DESKTOP && !is_area(win) { self.insist(sid, win); }
                return;
            }
            if win != DESKTOP && !self.tables().margins.contains_key(&win) { break; }   // no longer there
        }
        send(b'E', sid, &[]);
    }
    fn try_open(&'static self, sid: u32, win: u64, screen: Option<(u32, u32, u8)>) -> Option<()> {
        let (t0, mut turn) = (now_us(), None);
        // Never ask for cursor metadata on an area: Mutter 46.2 swaps two arguments there and gnome-shell crashes
        // (meta_screen_cast_area_stream_src_set_cursor_metadata: transform and scale). Windows are not affected.
        // The cursor of a window has its own stream (capture::Use::Cursor).
        let mut o = HashMap::from([("cursor-mode", Value::from(if win == DESKTOP { 2u32 } else { 0 }))]);
        let r = if win == DESKTOP {
            match screen {
                Some((w, h, scale)) => {
                    let old: Vec<u32> = self.streams().iter().filter(|(_, (s, _))| s.size.is_some()).map(|(i, _)| *i).collect();
                    old.into_iter().for_each(|s| self.close(s));
                    screen::release(&self.bus);
                    turn = Some(desktop::alone(&self.bus)?);
                    desktop::want(&self.bus, w, h, scale); call(&self.bus, SC.0, &self.cast, SC_SESSION, "RecordVirtual", &(o,))
                }
                None => call(&self.bus, SC.0, &self.cast, SC_SESSION, "RecordMonitor", &("", o)),
            }
        } else if is_area(win) {
            let a = self.tables().margins.get(&win)?.0; // None: closed in the meantime
            call(&self.bus, SC.0, &self.cast, SC_SESSION, "RecordArea", &(a.l, a.t, a.r, a.b, o))
        } else {
            if win != 0 { o.insert("window-id", Value::from(win)); }
            call(&self.bus, SC.0, &self.cast, SC_SESSION, "RecordWindow", &(o,))
        };
        let path: OwnedObjectPath = r?.body().deserialize().ok()?;
        let node = self.start(&path, None)?;
        let t = self.tables();
        let margins = if is_area(win) { Margins::default() } else { t.margins.get(&win).map(|m| m.0).unwrap_or_default() };
        let outlined = is_area(win) || t.windows.iter().any(|w| w.id == win && (w.popup || w.kind == "dialog" || w.kind == "modal"));
        let s = Stream::new(sid, win, path.to_string(), margins, screen.map(|s| (s.0, s.1)), outlined, self.pipewire.lock().unwrap().clone());
        s.halve(self.asked().get(&sid).is_some_and(|a| a.1));
        let w = thread::Builder::new().name(format!("encode {sid}")).spawn({ let s = s.clone(); move || s.worker() }).ok()?;
        self.streams().insert(sid, (s.clone(), w));
        drop(t);
        self.follow(None, false);
        s.halve(self.asked().get(&sid).is_some_and(|a| a.1));
        self.order(Cmd::Open(s, node));
        if let Some(t) = turn { desktop::added(&self.bus, t); }
        log!("stream {sid}: window {win} node {node} ready in {} ms", (now_us() - t0) / 1000);
        Some(())
    }
    /// The PipeWire node of a new stream. `of`: it never comes when that window closes meanwhile.
    fn start(&self, path: &OwnedObjectPath, of: Option<u64>) -> Option<u32> {
        call(&self.bus, SC.0, path, SC_STREAM, "Start", &())?;
        let (t, _) = self.changed.wait_timeout_while(self.tables(), Duration::from_secs(3), |t| !t.nodes.contains_key(path.as_str()) && of.is_none_or(|i| t.windows.iter().any(|w| w.id == i))).unwrap_or_else(|e| e.into_inner());
        let node = t.nodes.get(path.as_str()).copied();
        drop(t);
        if node.is_none() { log!("no PipeWire node for {path}"); fire(&self.bus, SC.0, path, SC_STREAM, "Stop", &()); }
        node
    }
    fn cursor(&self) -> MutexGuard<'_, Cursor> { self.cursor.lock().unwrap_or_else(|e| e.into_inner()) }
    /// The cursor is followed in one window, the one in use: it is known there before the mouse comes, and the programs, with a `Host`
    /// each, share one capture. If the Mac's mouse moves over another window of ours, in that one until the next is in use. Not in all:
    /// at each redraw of anything Mutter asks every stream that tells a cursor, and about every other time it answers with a copy of its
    /// whole window that nobody reads. With 30 windows shown, one that moved had hundreds of copies made a second.
    /// For a move it starts `now`, else a little later: windows often close one right after the other, and Mutter 46.2 crashes when a
    /// capture through memory starts on one that is closing (meta_window_actor_capture_into).
    fn follow(&'static self, to: Option<u64>, now: bool) {
        let mut c = self.cursor();
        if let Some(w) = to { c.of = w; }
        if self.heard(&c) == Some(2) { return; }
        c.from = if now { 0 } else { now_us() + 300_000 };
        if std::mem::replace(&mut c.busy, true) { return; }
        drop(c);
        thread::spawn(move || {
            let (mut last, mut left) = (None, 5);
            loop {
                // Mutter tells a shape once, and on a busy PC its first picture leaves before this side listens: then only places come,
                // or nothing if the mouse rests.
                for _ in 0..15 { if self.heard(&self.cursor()) != Some(0) { break; } thread::sleep(Duration::from_millis(10)); }
                let mut c = self.cursor();
                let on = self.wanted(&c);
                if on != last { (last, left) = (on, 5); }
                if left == 0 { if let Some(s) = &c.told { s.told.store(2, Relaxed); } }   // not at each move again
                if left == 0 || self.heard(&c) == Some(2) { c.busy = false; return; }
                let (old, from) = (c.told.take(), c.from);
                drop(c);
                if let Some(s) = old { self.end(&s); }
                let Some((sid, win)) = on else { continue };
                if now_us() < from { thread::sleep(Duration::from_millis(10)); continue; }
                left -= 1;
                let s = self.watch_cursor(sid, win);
                if s.is_none() { thread::sleep(Duration::from_millis(100)); }
                self.cursor().told = s;
            }
        });
    }
    /// The stream and the window whose cursor should be followed, if one of them is filmed here.
    fn wanted(&self, c: &Cursor) -> Option<(u32, u64)> {
        let streams = self.streams();
        [c.of, c.used].into_iter().find_map(|w| streams.iter().filter(|(_, (s, _))| s.win == w).map(|(i, _)| (*i, w)).max())
    }
    /// What its stream told: 2, all there is, 1, a place without a shape, 0, nothing although the mouse is there, or was over one that
    /// has closed. None: another one is needed.
    fn heard(&self, c: &Cursor) -> Option<u8> {
        if c.told.as_ref().map(|s| (s.sid & !CURSOR, s.win)) != self.wanted(c) { return None; }
        let here = |w: u64| { let p = self.place.lock().unwrap(); p.0.upgrade().map_or(!p.0.ptr_eq(&Weak::new()), |p| p.win == w) };
        Some(c.told.as_ref().map_or(2, |s| match s.told.load(Relaxed) { 0 if !here(s.win) => 2, n => n }))
    }
    fn watch_cursor(&self, sid: u32, win: u64) -> Option<Arc<Stream>> {
        let o = HashMap::from([("cursor-mode", Value::from(2u32)), ("window-id", Value::from(win))]);
        let path: OwnedObjectPath = call(&self.bus, SC.0, &self.cast, SC_SESSION, "RecordWindow", &(o,))?.body().deserialize().ok()?;
        let node = self.start(&path, Some(win))?;
        let s = Stream::cursor(sid, win, path.to_string(), self.pipewire.lock().unwrap().clone());
        self.order(Cmd::Open(s.clone(), node));
        Some(s)
    }

    fn close(&'static self, sid: u32) {
        let Some((s, w)) = self.streams().remove(&sid) else { return };
        s.stop();
        let _ = w.join();
        self.follow(None, false);
        if s.size.is_some() { desktop::remove(&self.bus, || self.end(&s)) } else { self.end(&s) }
    }
    fn end(&self, s: &Stream) {
        let (done, end) = mpsc::channel();
        self.order(Cmd::Close(s.sid, done));
        let _ = end.recv_timeout(Duration::from_secs(2));
        fire(&self.bus, SC.0, &s.path, SC_STREAM, "Stop", &());
        self.tables().nodes.remove(&s.path);
    }

    /// In a filmed window of a Wayland app Mutter multiplies the place of the pointer by the scale of the screen
    /// (meta_window_actor_transform_relative_position: the surface is scaled); not in one of an X11 app.
    fn pointer_scale(&self, win: u64) -> f64 {
        static X11: Mutex<Option<HashMap<i32, bool>>> = Mutex::new(None);
        let (k, pid) = { let t = self.tables(); (t.scale, t.margins.get(&win).map_or(0, |m| m.1)) };
        if win == DESKTOP || k <= 1. || *X11.lock().unwrap().get_or_insert_default().entry(pid).or_insert_with(|| pid > 0 && is_x11(pid)) { 1. } else { k }
    }

    /// How many pixels an app scrolls per unit it receives (wheel, fingers); every toolkit has its own idea (tests/measure_scroll.py).
    fn scroll_of(&self, win: u64) -> (f64, f64) {
        static KNOWN: Mutex<Option<HashMap<i32, (f64, f64)>>> = Mutex::new(None);
        const GTK4: (f64, f64) = (7., 2.5);
        let pid = {
            let t = self.tables();
            if win == DESKTOP {   // the window under the pointer; when several are, the one in use is most likely in front
                let (x, y) = t.pointer;
                t.windows.iter().filter(|w| !w.minimized && (w.x..w.x + w.w).contains(&x) && (w.y..w.y + w.h).contains(&y)).max_by_key(|w| w.focus).map(|w| w.pid)
            } else { t.margins.get(&win).map(|m| m.1) }
        };
        let Some(pid) = pid.filter(|p| *p != 0) else { return GTK4 };
        *KNOWN.lock().unwrap().get_or_insert_default().entry(pid).or_insert_with(|| {
            let exe = std::fs::read_link(format!("/proc/{pid}/exe")).unwrap_or_default();
            // Chromium, Electron and their cousins all ship xxx_100_percent.pak next to the program.
            let chromium = exe.parent().and_then(|d| std::fs::read_dir(d).ok()).is_some_and(|mut d| d.any(|e| e.is_ok_and(|e| e.file_name().to_string_lossy().ends_with("_100_percent.pak"))));
            let maps = std::fs::read(format!("/proc/{pid}/maps")).unwrap_or_default();
            let maps = String::from_utf8_lossy(&maps);
            let (name, r) = if chromium { ("chromium", (12., 12.)) } else if !maps.contains("libgtk-4.so") && maps.contains("libgtk-3.so") { ("gtk3", (7., 7.1)) } else { ("gtk4 or other", GTK4) };
            log!("scrolling of {}: {name}", exe.display());
            r
        })
    }
}

/// Its only connection to a display is one to Xwayland.
fn is_x11(pid: i32) -> bool {
    let Ok(o) = std::process::Command::new("ss").args(["-xpnH"]).stdin(std::process::Stdio::null()).output() else { return false };
    let (text, who) = (String::from_utf8_lossy(&o.stdout).into_owned(), format!("pid={pid},"));
    // state, queues, then: address, inode, peer address, peer inode, users
    let rows: Vec<Vec<&str>> = text.lines().map(|l| l.split_whitespace().collect()).filter(|r: &Vec<&str>| r.len() >= 8).collect();
    let mine: HashSet<&str> = rows.iter().filter(|r| r.last().is_some_and(|u| u.contains(&who))).map(|r| r[5]).collect();
    let on = |path: &str| rows.iter().any(|r| r[4].contains(path) && mine.contains(r[7]));
    let x = on("/.X11-unix/") && !on("/wayland-");
    if x { log!("process {pid} is an X11 app"); }
    x
}

/// Says where, then dies: the Mac connects again.
fn catch_crashes() {
    extern "C" fn crash(sig: i32) {
        unsafe {
            let mut f = [std::ptr::null_mut(); 40];
            let text = b"[pc] crash\n";
            libc::write(2, text.as_ptr().cast(), text.len());
            let n = libc::backtrace(f.as_mut_ptr(), 40);
            libc::backtrace_symbols_fd(f.as_ptr(), n, 2);
            libc::_exit(128 + sig)
        }
    }
    unsafe {
        for s in [libc::SIGSEGV, libc::SIGABRT, libc::SIGBUS, libc::SIGFPE] { libc::signal(s, crash as *const () as usize); }
        libc::signal(libc::SIGPIPE, libc::SIG_IGN);
    }
}
