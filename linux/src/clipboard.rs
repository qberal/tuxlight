//! The clipboard, shared with the Mac through GNOME's own remote desktop session: no extension needed.
//! On the wire (kind T, both ways): pieces of u8 what, u32 length, bytes. 1 text, 2 HTML, 3 PNG; text or PNG comes first.

use crate::{log, proto::{Fields, send}};
use std::{
    collections::HashMap,
    fs::File,
    hash::{DefaultHasher, Hash, Hasher},
    io::{Read, Write},
    os::fd::{AsRawFd, OwnedFd},
    path::PathBuf,
    sync::{Arc, mpsc::{self, RecvTimeoutError, Sender}},
    thread,
    time::{Duration, Instant, SystemTime},
};
use zbus::{blocking::Connection, zvariant::{self, DynamicType, Value}};

const RD: &str = "org.gnome.Mutter.RemoteDesktop";
const SESSION: &str = "org.gnome.Mutter.RemoteDesktop.Session";
const MAX: usize = 32 << 20;
const TEXT: [&str; 5] = ["text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "STRING", "TEXT"];
/// Password managers mark secrets with this; those never leave the PC.
const SECRET: &str = "x-kde-passwordManagerHint";
/// Apps often take the clipboard several times in a row: only the last one counts.
const SETTLE: Duration = Duration::from_millis(80);

pub enum Event {
    On(bool),
    /// Somebody copied something: its types, and whether it was us.
    Owner(Vec<String>, bool),
    /// An app pastes what the Mac copied: type, serial.
    Asked(String, u32),
    Mac(Vec<u8>),
}

type Piece = (u8, Arc<Vec<u8>>);
struct Board { bus: Connection, session: String, held: Vec<Piece>, last: u64 }

pub fn start(bus: Connection, session: String) -> Sender<Event> {
    let (tx, rx) = mpsc::channel();
    let run = move || {
        let (mut b, mut on, mut types, mut due) = (Board { bus, session, held: vec![], last: 0 }, false, vec![], None::<Instant>);
        let mut since = None::<Instant>;   // never disabled again: Mutter 46 then refuses to enable it a second time
        loop {
            let e = match due {
                Some(t) => rx.recv_timeout(t.saturating_duration_since(Instant::now())),
                None => rx.recv().map_err(|_| RecvTimeoutError::Disconnected),
            };
            match e {
                Ok(Event::On(want)) => {
                    if want && since.is_none() && b.call("EnableClipboard", &(HashMap::<&str, Value>::new(),)).is_some() { since = Some(Instant::now()); }
                    (on, due) = (want && since.is_some(), None);
                }
                // GNOME first tells what is already there; the Mac keeps its own until something new is copied.
                Ok(Event::Owner(t, mine)) => { due = (on && !mine && !t.is_empty() && since.is_some_and(|s| s.elapsed() > Duration::from_millis(200))).then(|| Instant::now() + SETTLE); types = t; }
                Ok(Event::Asked(mime, serial)) => b.give(&mime, serial),
                Ok(Event::Mac(d)) => if on { due = None; b.offer(&d) },
                Err(RecvTimeoutError::Timeout) => match typing() {
                    Some(left) => due = Some(Instant::now() + left),
                    None => { due = None; b.take(&types); }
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

impl Board {
    fn call<B: serde::Serialize + DynamicType>(&self, method: &str, body: &B) -> Option<zbus::Message> {
        self.bus.call_method(Some(RD), self.session.as_str(), Some(SESSION), method, body).map_err(|e| log!("{method}: {e}")).ok()
    }

    /// The Mac copied something. Nothing: it is something it keeps for itself, so whatever comes next from here is new to it.
    fn offer(&mut self, d: &[u8]) {
        let Some(p) = pieces(d) else { self.last = 0; return };
        let mut types: Vec<&str> = vec![];
        for (what, _) in &p { match what { 1 => types.extend(TEXT), 2 => types.push("text/html"), 3 => types.push("image/png"), _ => {} } }
        self.last = digest(&p[0]);
        self.held = p;
        self.call("SetSelection", &(HashMap::from([("mime-types", Value::from(types))]),));
    }

    fn give(&self, mime: &str, serial: u32) {
        let what = match mime { "text/html" => 2, "image/png" => 3, _ => 1 };
        let Some(data) = self.held.iter().find(|p| p.0 == what).map(|p| p.1.clone()) else { self.call("SelectionWriteDone", &(serial, false)); return };
        let Some(fd) = self.call("SelectionWrite", &(serial,)).and_then(|m| m.body().deserialize::<zvariant::OwnedFd>().ok()) else { return };
        let b = Board { bus: self.bus.clone(), session: self.session.clone(), held: vec![], last: 0 };
        // The app takes its time, or never reads: not on this thread.
        let _ = thread::Builder::new().name("paste".into()).spawn(move || {
            let mut f = File::from(OwnedFd::from(fd));
            let ok = f.write_all(&data).is_ok();
            drop(f);
            b.call("SelectionWriteDone", &(serial, ok));
        });
    }

    /// Something was copied on the PC.
    fn take(&mut self, types: &[String]) {
        let has = |t: &str| types.iter().any(|x| x == t);
        if has(SECRET) { return; }
        let mut out = vec![];
        // Text first: office apps also offer a picture of the text.
        if let Some(t) = TEXT.iter().find(|t| has(t)) {
            let Some(text) = self.read(t).map(utf8).filter(|t| !t.is_empty()) else { return };
            out.push((1u8, Arc::new(text)));
        } else if has("image/png") {
            let Some(png) = self.read("image/png").filter(|p| !p.is_empty()) else { return };
            out.push((3, Arc::new(png)));
        } else { return }
        let d = digest(&out[0]);
        if d == self.last { return; }
        self.last = d;
        if out[0].0 == 1 && has("text/html") && let Some(h) = self.read("text/html").map(utf8).filter(|h| !h.is_empty() && h.len() < 4 << 20) { out.push((2, Arc::new(h))); }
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
