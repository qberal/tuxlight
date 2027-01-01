//! The clipboard, shared with the Mac through GNOME's own remote desktop session: no extension needed.
//! On the wire (kind T, both ways): pieces of u8 what, u32 length, bytes. 1 text, 2 HTML, 3 PNG; text or PNG comes first.
//! Last, 8: the number of this copy (u32), higher each time. A large one is slower than the keys and than a small one copied after it, so it is
//! said before it comes (kind i: its number, then a u8 for each of its pieces; only the number: it will not come after all). When something was
//! copied since, on either side, it comes too late and is left aside. The Mac says that it looks at the numbers with a 1 after the u8 of t.
//! Without numbers the last one that arrives wins.

use crate::{log, proto::{Fields, send}};
use std::{
    collections::HashMap,
    fs::File,
    hash::{DefaultHasher, Hash, Hasher},
    io::{Read, Write},
    os::fd::{AsRawFd, OwnedFd},
    path::PathBuf,
    sync::{Arc, atomic::{AtomicBool, Ordering::Relaxed}, mpsc::{self, RecvTimeoutError, Sender}},
    thread,
    time::{Duration, Instant, SystemTime},
};
use zbus::{blocking::Connection, zvariant::{self, DynamicType, Value}};

const RD: &str = "org.gnome.Mutter.RemoteDesktop";
const SESSION: &str = "org.gnome.Mutter.RemoteDesktop.Session";
const MAX: usize = 32 << 20;
const TEXT: [&str; 5] = ["text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "STRING", "TEXT"];
/// Password managers mark secrets with this; those never leave the PC.
/// GNOME keeps a copy of what is copied and offers it again when its owner goes, in one type and without the mark; the extension does too,
/// after a text typed by pasting. So a marked copy is read here, and remembered as a number, to know it again.
const SECRET: &str = "x-kde-passwordManagerHint";
/// Apps often take the clipboard several times in a row: only the last one counts.
const SETTLE: Duration = Duration::from_millis(80);
/// Larger ones let the keys pass.
const LARGE: usize = 4096;
/// The Mac looks at the numbers: a small copy need not wait for a large one before it.
static NUMBERS: AtomicBool = AtomicBool::new(false);
pub fn aside(size: usize, behind: bool) -> bool { size > LARGE || behind && !NUMBERS.load(Relaxed) }

pub enum Event {
    /// Share it or not; whether the Mac looks at the numbers.
    On(bool, bool),
    /// Somebody copied something: its types, and whether it was us.
    Owner(Vec<String>, bool),
    /// An app pastes what the Mac copied: type, serial.
    Asked(String, u32),
    Mac(Vec<u8>),
    /// A large copy of the Mac is on its way.
    Coming(Vec<u8>),
}

type Piece = (u8, Arc<Vec<u8>>);
/// `old`: something was copied here since.
struct Coming { no: u32, old: bool }
/// The last marked copy. `Unread`: its owner went before we could read it.
#[derive(Clone, Copy, PartialEq)]
enum Marked { No, Unread, Read(u64) }
/// `newest`: the last number of the Mac. `said`: ours.
struct Board { bus: Connection, session: String, held: Vec<Piece>, last: u64, newest: u32, said: u32, coming: Option<Coming>, marked: Marked }

pub fn start(bus: Connection, session: String) -> Sender<Event> {
    let (tx, rx) = mpsc::channel();
    let run = move || {
        let (mut b, mut on, mut types, mut due) = (Board { bus, session, held: vec![], last: 0, newest: 0, said: 0, coming: None, marked: Marked::No }, false, vec![], None::<Instant>);
        let mut since = None::<Instant>;   // never disabled again: Mutter 46 then refuses to enable it a second time
        loop {
            let e = match due {
                Some(t) => rx.recv_timeout(t.saturating_duration_since(Instant::now())),
                None => rx.recv().map_err(|_| RecvTimeoutError::Disconnected),
            };
            match e {
                Ok(Event::On(want, numbers)) => {
                    NUMBERS.store(numbers, Relaxed);
                    if !want { b.coming = None; b.newest = 0; }
                    if want && since.is_none() && b.call("EnableClipboard", &(HashMap::<&str, Value>::new(),)).is_some() { since = Some(Instant::now()); }
                    (on, due) = (want && since.is_some(), None);
                }
                // GNOME first tells what is already there; the Mac keeps its own until something new is copied.
                Ok(Event::Owner(t, mine)) => {
                    if let Some(c) = b.coming.as_mut().filter(|_| !t.is_empty()) { c.old |= !mine && typing().is_none(); }
                    if !t.is_empty() { b.mark(&t, mine); }   // empty: the owner has gone, and GNOME comes next
                    due = (on && !mine && !t.is_empty() && since.is_some_and(|s| s.elapsed() > Duration::from_millis(200))).then(|| Instant::now() + SETTLE); types = t;
                }
                Ok(Event::Asked(mime, serial)) => b.hand(&b.held, &mime, serial),
                Ok(Event::Mac(d)) => if on && b.offer(&d) { due = None },
                Ok(Event::Coming(d)) => if on { due = None; b.expect(&d) },
                Err(RecvTimeoutError::Timeout) => match typing() {
                    Some(left) => due = Some(Instant::now() + left),
                    // Typed by pasting while a copy of the Mac is on its way: not a copy of somebody.
                    None => { due = None; if b.coming.as_ref().is_none_or(|c| c.old) { b.take(&types); } }
                },
                Err(RecvTimeoutError::Disconnected) => return,
            }
        }
    };
    let _ = thread::Builder::new().name("clipboard".into()).spawn(run);
    tx
}

/// Some text is typed by pasting it (see Type in the extension): the clipboard is not the user's for a moment.
fn marker() -> PathBuf { PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR").unwrap_or_default()).join("tuxlight-typing") }
pub fn typing_starts() { let _ = File::create(marker()); }
fn typing() -> Option<Duration> {
    let age = SystemTime::now().duration_since(marker().metadata().ok()?.modified().ok()?).ok()?;
    Duration::from_millis(900).checked_sub(age)
}

fn digest(p: &Piece) -> u64 { let mut h = DefaultHasher::new(); (p.0, &p.1[..]).hash(&mut h); h.finish() }

fn pieces(d: &[u8]) -> Option<Vec<Piece>> {
    let (mut f, mut out) = (Fields(d), vec![]);
    while !f.0.is_empty() {
        let (what, n) = (f.u8()?, f.u32()? as usize);
        let (a, rest) = f.0.split_at_checked(n)?;
        out.push((what, Arc::new(a.to_vec())));
        f.0 = rest;
    }
    (!out.is_empty()).then_some(out)
}

fn call<B: serde::Serialize + DynamicType>(bus: &Connection, session: &str, method: &str, body: &B) -> Option<zbus::Message> {
    bus.call_method(Some(RD), session, Some(SESSION), method, body).map_err(|e| log!("{method}: {e}")).ok()
}

impl Board {
    fn call<B: serde::Serialize + DynamicType>(&self, method: &str, body: &B) -> Option<zbus::Message> { call(&self.bus, &self.session, method, body) }
    /// From now on GNOME asks us when somebody pastes.
    fn hold(&self, what: impl Iterator<Item = u8>) {
        let mut types: Vec<&str> = vec![];
        for w in what { match w { 1 => types.extend(TEXT), 2 => types.push("text/html"), 3 => types.push("image/png"), _ => {} } }
        self.call("SetSelection", &(HashMap::from([("mime-types", Value::from(types))]),));
    }

    /// The Mac copied something large. Until it has come, whoever pastes gets what is there, as before.
    fn expect(&mut self, d: &[u8]) {
        let mut f = Fields(d);
        let Some(no) = f.u32() else { return };
        if f.0.is_empty() { self.coming.take_if(|c| c.no == no); return; }
        if no <= self.newest { return; }   // a packet was lost: the copy itself was faster
        (self.newest, self.last, self.coming) = (no, 0, Some(Coming { no, old: false }));
    }
    /// Without opening it first, GNOME does not listen, and whoever pastes stands still for 15 s.
    fn refuse(&self, serial: u32) { drop(self.write(serial)); self.call("SelectionWriteDone", &(serial, false)); }
    fn write(&self, serial: u32) -> Option<zvariant::OwnedFd> { self.call("SelectionWrite", &(serial,))?.body().deserialize().ok() }

    /// The Mac copied something. Nothing: it is something it keeps for itself, so whatever comes next from here is new to it.
    /// False: it came too late.
    fn offer(&mut self, d: &[u8]) -> bool {
        let Some(mut p) = pieces(d) else { self.last = 0; return true };
        let no = p.pop_if(|p| p.0 == 8).and_then(|p| p.1[..].try_into().ok()).map(u32::from_le_bytes);
        if p.is_empty() { return false; }
        if let Some(no) = no {
            let c = self.coming.take_if(|c| c.no <= no).filter(|c| c.no == no);
            if c.map_or(no <= self.newest, |c| c.old) { log!("clipboard: a copy of the Mac came too late"); return false; }
            self.newest = no;
        }
        self.last = digest(&p[0]);
        self.held = p;
        self.hold(self.held.iter().map(|p| p.0));
        true
    }

    fn hand(&self, held: &[Piece], mime: &str, serial: u32) {
        let what = match mime { "text/html" => 2, "image/png" => 3, _ => 1 };
        let Some(data) = held.iter().find(|p| p.0 == what).map(|p| p.1.clone()) else { return self.refuse(serial) };
        let Some(fd) = self.write(serial) else { return };
        let (bus, session) = (self.bus.clone(), self.session.clone());
        // The app takes its time, or never reads: not on this thread.
        let _ = thread::Builder::new().name("paste".into()).spawn(move || {
            let mut f = File::from(OwnedFd::from(fd));
            let ok = f.write_all(&data).is_ok();
            drop(f);
            call(&bus, &session, "SelectionWriteDone", &(serial, ok));
        });
    }

    /// The text, or else the picture: office apps also offer a picture of the text.
    fn first(&self, types: &[String]) -> Option<Piece> {
        let has = |t: &str| types.iter().any(|x| x == t);
        let (what, d) = match TEXT.iter().find(|t| has(t)) { Some(t) => (1, utf8(self.read(t)?)), None if has("image/png") => (3, self.read("image/png")?), None => return None };
        (!d.is_empty()).then(|| (what, Arc::new(d)))
    }
    /// At once, also while nothing is shared: its owner may go right after.
    fn mark(&mut self, types: &[String], mine: bool) {
        if types.iter().any(|t| t == SECRET) { self.marked = self.first(types).map_or(Marked::Unread, |p| Marked::Read(digest(&p))); }
        else if (mine || types.len() > 1) && self.marked == Marked::Unread { self.marked = Marked::No; }   // somebody else's
    }

    /// Something was copied on the PC.
    fn take(&mut self, types: &[String]) {
        let has = |t: &str| types.iter().any(|x| x == t);
        if has(SECRET) { return; }
        let Some(p) = self.first(types) else { return };
        let (d, mut out) = (digest(&p), vec![p]);
        if types.len() == 1 && [Marked::Unread, Marked::Read(d)].contains(&self.marked) { self.marked = Marked::Read(d); return; }
        if d == self.last { return; }
        self.last = d;
        if out[0].0 == 1 && has("text/html") && let Some(h) = self.read("text/html").map(utf8).filter(|h| !h.is_empty() && h.len() < 4 << 20) { out.push((2, Arc::new(h))); }
        self.said += 1;
        let (no, what) = (self.said.to_le_bytes(), out.iter().map(|p| p.0).collect::<Vec<_>>());
        if NUMBERS.load(Relaxed) {
            out.push((8, Arc::new(no.to_vec())));
            if out.iter().map(|p| p.1.len() + 5).sum::<usize>() > LARGE { send(b'i', 0, &[&no, &what]); }
        }
        let heads: Vec<[u8; 5]> = out.iter().map(|(w, b)| { let n = (b.len() as u32).to_le_bytes(); [*w, n[0], n[1], n[2], n[3]] }).collect();
        send(b'T', 0, &out.iter().zip(&heads).flat_map(|((_, b), h)| [&h[..], &b[..]]).collect::<Vec<_>>());
    }

    fn read(&self, mime: &str) -> Option<Vec<u8>> {
        let fd = self.call("SelectionRead", &(mime,))?.body().deserialize::<zvariant::OwnedFd>().ok()?;
        let (mut f, mut out, mut part) = (File::from(OwnedFd::from(fd)), vec![], vec![0; 1 << 16]);
        loop {
            let mut p = libc::pollfd { fd: f.as_raw_fd(), events: libc::POLLIN, revents: 0 };
            if unsafe { libc::poll(&mut p, 1, 3000) } <= 0 { log!("clipboard: no answer for {mime}"); return None; }
            match f.read(&mut part).ok()? { 0 => return Some(out), n => out.extend(&part[..n]) }
            if out.len() > MAX { log!("clipboard: too large"); return None; }
        }
    }
}

/// Firefox gives its HTML in UTF-16.
fn utf8(b: Vec<u8>) -> Vec<u8> {
    if b.len() > 3 && b.len() % 2 == 0 && (b.starts_with(&[0xff, 0xfe]) || (b[1] == 0 && b[3] == 0)) {
        let u: Vec<u16> = b.chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect();
        return String::from_utf16_lossy(&u).trim_start_matches('\u{feff}').trim_end_matches('\0').as_bytes().to_vec();
    }
    b
}
