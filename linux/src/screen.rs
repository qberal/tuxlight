//! The screen the windows are on while a Mac shows them one by one: as large as the Mac's, at its density. GNOME films a
//! window with the pixels of the screen it is on, and the PC's own has four times fewer than a Retina one: text would be blurry.
//!
//! It belongs to a process of its own (`tuxlight screen`), not to the session of a Mac: adding and removing monitors is
//! what Mutter does worst (see desktop.rs), and Wi-Fi drops connections all day long. It outlives them and goes `grace`
//! after the last one. The sessions talk to it over D-Bus:
//!   Want(width, height, scale)   this session needs that much; width 0: nothing any more
//!   Release()                    make room for the whole desktop (desktop.rs); answers once the monitor is gone

use crate::{capture::{self, Cmd, DESKTOP, Stream}, desktop, host::{SC, SC_SESSION, call, fire}, log};
use pipewire as pw;
use std::{
    collections::{HashMap, VecDeque},
    os::unix::process::CommandExt,
    process::{Command, Stdio},
    sync::mpsc::{self, Receiver, RecvTimeoutError},
    thread,
    time::{Duration, Instant},
};
use zbus::{blocking::{Connection, MessageIterator}, zvariant::{OwnedObjectPath, Value}};

const NAME: &str = "io.github.qberal.Tuxlight.Screen";
const PATH: &str = "/io/github/qberal/Tuxlight/Screen";
const DBUS: (&str, &str) = ("org.freedesktop.DBus", "/org/freedesktop/DBus");

// ---------------------------------------------------------------- asked by the session of a Mac

fn there(bus: &Connection) -> bool {
    bus.call_method(Some(DBUS.0), DBUS.1, Some(DBUS.0), "NameHasOwner", &(NAME,)).ok().and_then(|m| m.body().deserialize().ok()).unwrap_or(false)
}

pub fn want(bus: &Connection, w: u32, h: u32, scale: u32) {
    // No answer: that process was leaving. The next one waits until its monitor is gone.
    for _ in 0..5 { if ask(bus, w, h, scale) { return; } thread::sleep(Duration::from_millis(100)); }
}
fn ask(bus: &Connection, w: u32, h: u32, scale: u32) -> bool {
    if !there(bus) {
        if w == 0 { return true; }
        let log = std::env::var("XDG_RUNTIME_DIR").ok().and_then(|d| std::fs::File::create(d + "/tuxlight-screen.log").ok());
        let mut c = Command::new(std::env::current_exe().unwrap_or_else(|_| "tuxlight".into()));
        c.arg("screen").stdin(Stdio::null()).stdout(Stdio::null()).stderr(log.map_or_else(Stdio::null, Stdio::from));
        unsafe { c.pre_exec(|| { libc::setsid(); Ok(()) }) };   // stays when this session ends
        if let Err(e) = c.spawn() { log!("screen: {e}"); return true; }
        for _ in 0..150 { if there(bus) { break; } thread::sleep(Duration::from_millis(20)); }
    }
    bus.call_method(Some(NAME), PATH, Some(NAME), "Want", &(w, h, scale)).is_ok()
}

pub fn release(bus: &Connection) { if there(bus) { call(bus, NAME, PATH, NAME, "Release", &()); } }

// ---------------------------------------------------------------- the process

#[derive(Clone, Copy, PartialEq)]
struct Size { w: u32, h: u32, scale: u32 }
struct Screen { sid: u32, size: Size, session: OwnedObjectPath }

enum Event { Want(String, Size, zbus::Message), Release(zbus::Message), Gone(String), Node(String, u32), Monitors, Closed(String), End }

pub fn hold() -> Result<(), Box<dyn std::error::Error>> {
    let bus = Connection::session()?;
    let messages = MessageIterator::from(&bus);
    for r in ["type='signal',interface='org.gnome.Mutter.ScreenCast.Stream',member='PipeWireStreamAdded'", "type='signal',interface='org.gnome.Mutter.ScreenCast.Session',member='Closed'",
              "type='signal',interface='org.gnome.Mutter.DisplayConfig',member='MonitorsChanged'", "type='signal',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg2=''"] {
        bus.call_method(Some(DBUS.0), DBUS.1, Some(DBUS.0), "AddMatch", &(r,))?;
    }
    let (tx, rx) = mpsc::channel();
    thread::spawn(move || {
        for m in messages.map_while(Result::ok) { if let Some(e) = event(m) { let _ = tx.send(e); } }
        let _ = tx.send(Event::End);
    });
    let (orders, inbox) = pw::channel::channel();
    let (up, ready) = mpsc::channel();
    thread::spawn(move || capture::run(inbox, up));
    if !ready.recv()? { return Err("no PipeWire".into()); }
    if bus.request_name(NAME).is_err() { return Ok(()); }   // another one was faster

    let grace = Duration::from_secs(std::env::var("TL_GRACE").ok().and_then(|s| s.parse().ok()).unwrap_or(600));
    let (mut clients, mut later, mut alone) = (HashMap::<String, Size>::new(), VecDeque::new(), Instant::now());
    let (mut screen, mut sid): (Option<Screen>, u32) = (None, 0);
    let drop_it = |s: Option<Screen>| if let Some(s) = s {
        desktop::remove(&bus, || {
            let (done, end) = mpsc::channel();
            let _ = orders.send(Cmd::Close(s.sid, done));
            let _ = end.recv_timeout(Duration::from_secs(2));
            fire(&bus, SC.0, &s.session, SC_SESSION, "Stop", &());
        });
        log!("screen: gone");
    };
    loop {
        match later.pop_front().map_or_else(|| rx.recv_timeout(Duration::from_secs(1)), Ok) {
            Ok(Event::Want(who, s, m)) => {
                if s.w > 0 { clients.insert(who, s); } else { clients.remove(&who); }
                let _ = bus.reply(&m.header(), &());
                if clients.is_empty() { break; }
            }
            Ok(Event::Gone(who)) => if clients.remove(&who).is_some() { alone = Instant::now(); },
            Ok(Event::Release(m)) => {
                drop_it(screen.take());
                let _ = bus.release_name(NAME);
                let _ = bus.reply(&m.header(), &());
                return Ok(());
            }
            Ok(Event::Monitors) => desktop::arrange(&bus),
            Ok(Event::Closed(p)) => if screen.as_ref().is_some_and(|s| s.session.as_str() == p) { return Ok(()); }   // GNOME locked the session: asked again once it is open
            Ok(Event::Node(..)) | Err(RecvTimeoutError::Timeout) => {}
            Ok(Event::End) | Err(RecvTimeoutError::Disconnected) => return Ok(()),
        }
        if clients.is_empty() { if alone.elapsed() > grace { break; } else { continue; } }
        let need = clients.values().fold(Size { w: 0, h: 0, scale: 1 }, |a, b| Size { w: a.w.max(b.w), h: a.h.max(b.h), scale: a.scale.max(b.scale) });
        if screen.as_ref().is_some_and(|s| s.size.scale == need.scale && s.size.w >= need.w && s.size.h >= need.h) { continue; }
        drop_it(screen.take());
        sid += 1;
        screen = make(&bus, &rx, &mut later, &orders, need, sid);
        if screen.is_none() { log!("screen: GNOME refused it"); break; }
    }
    let _ = bus.release_name(NAME);   // whoever asks from now on starts another one
    drop_it(screen.take());
    Ok(())
}

fn event(m: zbus::Message) -> Option<Event> {
    let h = m.header();
    let (name, b) = (h.member()?.to_string(), m.body());
    match (m.message_type(), name.as_str()) {
        (zbus::message::Type::MethodCall, "Want") => {
            let (w, h_, scale) = b.deserialize().ok()?;
            Some(Event::Want(h.sender()?.to_string(), Size { w, h: h_, scale }, m.clone()))
        }
        (zbus::message::Type::MethodCall, "Release") => Some(Event::Release(m.clone())),
        (zbus::message::Type::Signal, "NameOwnerChanged") => b.deserialize::<(String, String, String)>().ok().filter(|n| n.2.is_empty()).map(|n| Event::Gone(n.0)),
        (zbus::message::Type::Signal, "PipeWireStreamAdded") => Some(Event::Node(h.path()?.to_string(), b.deserialize().ok()?)),
        (zbus::message::Type::Signal, "MonitorsChanged") => Some(Event::Monitors),
        (zbus::message::Type::Signal, "Closed") => Some(Event::Closed(h.path()?.to_string())),
        _ => None,
    }
}

fn make(bus: &Connection, rx: &Receiver<Event>, later: &mut VecDeque<Event>, orders: &pw::channel::Sender<Cmd>, size: Size, sid: u32) -> Option<Screen> {
    let turn = desktop::alone(bus)?;
    desktop::want(bus, size.w, size.h, size.scale as u8);
    let session: OwnedObjectPath = call(bus, SC.0, SC.1, SC.0, "CreateSession", &(HashMap::<&str, Value>::new(),))?.body().deserialize().ok()?;
    let path: OwnedObjectPath = call(bus, SC.0, &session, SC_SESSION, "RecordVirtual", &(HashMap::from([("cursor-mode", Value::from(0u32))]),))?.body().deserialize().ok()?;
    call(bus, SC.0, &session, SC_SESSION, "Start", &())?;
    let node = loop {
        match rx.recv_timeout(Duration::from_secs(3)).ok()? {
            Event::Node(p, n) if p == path.as_str() => break n,
            e => later.push_back(e),
        }
    };
    let s = Stream::unread(sid, DESKTOP, path.to_string(), (size.w, size.h), orders.clone());
    let _ = orders.send(Cmd::Open(s, node));   // GNOME adds the monitor once the size is agreed; `arrange` does the rest
    desktop::added(bus, turn);
    log!("screen: {}x{} scale {}", size.w, size.h, size.scale);
    Some(Screen { sid, size, session })
}
