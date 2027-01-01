//! What the PC and the Mac say to each other.
//!   through SSH, frames on stdin and stdout: u32 payload length, u8 kind, u32 stream id, payload (little endian)
//!   then over UDP (../../net), as soon as the Mac could reach the port that Y tells: same messages, without the length
//!
//! Both ways:   i a large copy is on its way (see clipboard.rs)
//!              y the last thing said through SSH: the rest comes over UDP. Until the other end has read it, what UDP brings waits
//! To the Mac:   Y {port, keys, addresses} for UDP
//! From the Mac: z it leaves for good (SSH that breaks says nothing: over UDP the session goes on)
//! To the Mac:   H hello (JSON)          W windows (JSON)        J menus, dialogs, icons... (JSON, see reader.rs)
//!               V video                 L outline of a window   c, C cursor (known name, picture)
//!               S sound (s16le, 48 kHz, stereo) from older versions, s in Opus (u32 number, 10 ms)     G GNOME started moving a window
//!               E stream over           P clock                 Z locked / session over
//!               D pixels per point of the PC's screen (f32), before the windows and when it changes
//!               T clipboard (see clipboard.rs)          U a program of the PC records, or not any more (u8)
//!               J also: {drag: {started|wanted|over}} what the app under a drag of the Mac says, {dragged: {files, urls, text, size}} what is dragged
//!                 out of a window of the PC (empty: over), {qt: [process]} programs whose title bars Qt draws, {open: …} see open.rs
//!               R GNOME passed the new size on to the app (u64 window): what comes next is the app's answer
//! From the Mac: O open, X close, a acknowledge, I key frame, M B A K input, F focus, Q close window, R resize, r an edge is about to be dragged,
//!               h send the pictures of a window at half its size (u8), u full screen on the PC (u8), w film it again,
//!               n nobody can see a window (u8): five pictures a second are enough,
//!               l the pointer left our windows,
//!               J commands (JSON), N a Mac is there, S sound on/off (u8, then the app id, * for all), P clock,
//!               t share the clipboard (u8), T clipboard, m offer the Mac's microphone (u8), U what it hears (s16le, 48 kHz, mono) when it cannot do Opus, v in Opus (u32 number, 10 ms)
//!               d a drag of the Mac over a window (u8): 1 begins, then JSON {names, paths, uris, text, moves, lands}; 2 let go, then the paths of what
//!                 was sent meanwhile; 0 leaves; 3 the Mac takes over what was dragged out of the window (see drag.rs)
//!               D the screen the windows should be on: u16 width, u16 height in pixels, u8 scale (width 0: none, see screen.rs)
//! Sizes and places are in pixels of the PC everywhere.
//! O takes a window id and h, or the whole desktop: u64::MAX, then u16 width, u16 height, u8 scale of a screen made for the Mac
//! (width 0: the PC's own screen). For another size: open another one, the first is closed (see desktop.rs).

use tuxlight_net::{core::Event, pace::{Pace, Stamp}, wire::{self, Wire}};
use std::{
    collections::HashMap,
    io::Write,
    sync::{Arc, Mutex, MutexGuard, OnceLock, atomic::{AtomicBool, AtomicU64, Ordering::{Acquire, Release}}, mpsc::Sender},
    time::Duration,
};

pub fn now_us() -> u64 {
    let mut t = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut t) };
    t.tv_sec as u64 * 1_000_000 + t.tv_nsec as u64 / 1000
}

#[macro_export]
macro_rules! log { ($($a:tt)*) => { $crate::proto::log(format_args!($($a)*)) } }
/// Not eprintln, which panics once SSH is gone.
pub fn log(a: std::fmt::Arguments) { let _ = writeln!(std::io::stderr(), "[pc] {a}"); }

fn write_all(mut b: &[u8]) {
    while !b.is_empty() {
        let r = unsafe { libc::write(1, b.as_ptr().cast(), b.len()) };
        if r < 0 && std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
            continue;
        }
        if r <= 0 {
            crate::open::end();
            unsafe { libc::_exit(0) } // the Mac is gone; Mutter ends the session with our D-Bus connection
        }
        b = &b[r as usize..];
    }
}

static OUT: Mutex<()> = Mutex::new(());
static NET: OnceLock<Arc<Wire>> = OnceLock::new();
/// Everything goes over UDP.
static DIRECT: AtomicBool = AtomicBool::new(false);
static GONE: AtomicBool = AtomicBool::new(false);
/// When the Mac last said something, whichever way it came. It does so each second.
static HEARD: AtomicU64 = AtomicU64::new(0);
fn net() -> Option<&'static Arc<Wire>> { if DIRECT.load(Acquire) { NET.get() } else { None } }
fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> { m.lock().unwrap_or_else(|e| e.into_inner()) }

pub fn send(kind: u8, sid: u32, parts: &[&[u8]]) {
    if let Some(w) = net() { return over(w, kind, sid, parts); }
    let one = lock(&OUT);
    if let Some(w) = net() { drop(one); return over(w, kind, sid, parts); }
    write(kind, sid, parts);
}
fn write(kind: u8, sid: u32, parts: &[&[u8]]) {
    let mut head = [0u8; 9];
    head[..4].copy_from_slice(&(parts.iter().map(|p| p.len()).sum::<usize>() as u32).to_le_bytes());
    head[4] = kind;
    head[5..].copy_from_slice(&sid.to_le_bytes());
    if kind == b'V' { lock(&TCP).left(now_us(), sid, parts); }
    write_all(&head);
    parts.iter().for_each(|p| write_all(p));
}
fn over(w: &Wire, kind: u8, sid: u32, parts: &[&[u8]]) {
    let n: usize = parts.iter().map(|p| p.len()).sum();
    match kind {
        b'V' => w.show(sid, parts[0][0] & 1 != 0, parts),
        b's' => w.play(kind, sid, &parts.concat()),
        // A picture that was copied does not hold back the keyboard. Always the last copy that wins: a short one after a long one waits for it, unless they have numbers.
        b'T' => w.with(|c| if crate::clipboard::aside(n, c.later_pending()) { c.say_later(kind, sid, parts) } else { c.say(kind, sid, parts) }),
        _ => w.say(kind, sid, parts),
    }
}
/// Nothing depends on when it arrives, nor on what is said before or after: icons, previews.
pub fn send_later(kind: u8, sid: u32, parts: &[&[u8]]) { if let Some(w) = net() { w.say_later(kind, sid, parts) } else { send(kind, sid, parts) } }

/// Over UDP, at how many bytes per microsecond.
pub fn direct() -> Option<f64> { net().map(|w| w.state().rate) }

/// What the network has room for now.
pub struct Room {
    /// Pictures of one window on their way or not yet shown.
    pub pictures: u32,
    /// Those that have left are not even out of here: a newer one would only wait behind them.
    pub full: bool,
    /// Bytes per microsecond for pictures.
    pub rate: f64,
}
pub fn room() -> Room {
    let Some(w) = net() else { return lock(&TCP).room(now_us()) };
    let s = w.state();
    // A radio that is deaf for 100 ms gets the newest picture first when it listens again.
    Room { pictures: 4 + ((s.best_rtt + 110_000.) / 16_667.) as u32, full: s.unsent > s.budget * 4000., rate: s.budget }
}
/// Pictures would be finer with that many bytes per microsecond: worth looking whether there is room.
pub fn want(rate: f64) { if let Some(w) = net() { w.with(|c| c.pace.want(now_us(), rate)); } }
/// Nobody looks at that stream any more.
pub fn hide(sid: u32) { if let Some(w) = net() { w.with(|c| c.hide(sid)); } lock(&TCP).hide(sid); }
/// That picture is on the Mac's screen.
pub fn shown(sid: u32, seq: u32) { lock(&TCP).shown(now_us(), sid, seq); }

/// Through SSH only the Mac can tell what has arrived, one picture at a time.
#[derive(Default)]
struct Tcp { pace: Pace, away: HashMap<(u32, u32), (Stamp, usize)>, held: bool }
static TCP: std::sync::LazyLock<Mutex<Tcp>> = std::sync::LazyLock::new(Default::default);
impl Tcp {
    fn left(&mut self, now: u64, sid: u32, parts: &[&[u8]]) {
        let Some(seq) = parts[0].get(9..13).and_then(|b| b.try_into().ok()).map(u32::from_le_bytes) else { return };
        let n = parts.iter().map(|p| p.len()).sum();
        // Only what had to wait shows how fast the line is. A film sends what it has: taken for the speed of the line it got 0.8 of that, and so on, down to the coarsest pictures.
        if !std::mem::take(&mut self.held) && (self.pace.inflight + n) as f64 <= self.most() { self.pace.idle(); }
        let s = self.pace.sent(now, n);
        self.away.insert((sid, seq), (s, n));
    }
    fn shown(&mut self, now: u64, sid: u32, seq: u32) {
        let Some((s, n)) = self.away.remove(&(sid, seq)) else { return };
        self.pace.acked(n);
        self.pace.answer(now, s, 0);
    }
    fn hide(&mut self, sid: u32) { let Tcp { pace, away, .. } = self; away.retain(|k, (_, n)| { if k.0 == sid { pace.forget(*n); } k.0 != sid }); }
    /// More bytes than that on their way wait somewhere. While the speed is a guess only a few pictures: where packets get lost, more of them kept the keys waiting for seconds.
    fn most(&self) -> f64 { (self.pace.budget() * (self.pace.min_rtt() as f64 * 1.25 + 30_000.)).min(if self.pace.sure() { f64::MAX } else { 90_000. }) }
    fn room(&mut self, now: u64) -> Room {
        // An answer that is overdue says so sooner than the bytes do. A little may follow all the same: TCP notices a lost packet by what comes behind it.
        let (rtt, late) = (self.pace.min_rtt(), |at: u64| now.saturating_sub(at) > self.pace.min_rtt() * 5 / 4 + 30_000);
        let full = self.pace.inflight as f64 > if self.away.values().any(|a| late(a.0.at)) { self.most().min(20_000.) } else { self.most() };
        self.held |= full;
        // One for each window all the same: a key does not wait until the film in another one is through.
        Room { pictures: if full { 1 } else { 2 + ((rtt + 20_000) / 16_667) as u32 }, full: false, rate: self.pace.budget() }
    }
}

/// A message of the Mac: kind, stream id, payload. Kind 0: it is gone.
pub type Said = (u8, u32, Vec<u8>);
struct Inbox { open: bool, held: Vec<Said> }

/// Everything the Mac says goes to `to`, one after the other, whichever way it comes.
pub fn listen(to: Sender<Said>) {
    static INBOX: Mutex<Inbox> = Mutex::new(Inbox { open: false, held: vec![] });
    if std::env::var("TL_NET").as_deref() != Ok("0") {
        let keys = wire::keys();
        let out = to.clone();
        let heard = move |e| match e {
            // SSH may be slow to take what it still has: the network does not wait for it.
            Event::Up => { std::thread::spawn(|| { let _one = lock(&OUT); write(b'y', 0, &[]); DIRECT.store(true, Release); if let Some(a) = NET.get().and_then(|w| w.peer()) { crate::log!("over UDP, {}", if a.ip().is_ipv4() { "IPv4" } else { "IPv6" }); } }); }
            Event::Goodbye => { let _ = out.send((0, 0, vec![])); }
            Event::Message { kind, sid, body } => { HEARD.store(now_us(), Release); let mut i = lock(&INBOX); if i.open { let _ = out.send((kind, sid, body)); } else { i.held.push((kind, sid, body)); } }
        };
        match Wire::serve(&keys, heard) {
            Ok((w, port)) => {
                if std::env::var_os("TL_TRACE").is_some() { let w = w.clone(); std::thread::spawn(move || loop { std::thread::sleep(Duration::from_millis(200)); if direct().is_some() { crate::log!("{} net {:?} {:?}", now_us() / 1000 % 100000, w.state(), w.counts()); } }); }
                let _ = NET.set(w);
                let a: Vec<String> = wire::addresses().iter().map(|a| a.to_string()).collect();
                send(b'Y', 0, &[serde_json::json!({"port": port, "keys": wire::to_hex(&keys), "addresses": a}).to_string().as_bytes()]);
            }
            Err(e) => crate::log!("no UDP: {e}"),
        }
    }
    // A Mac that vanishes, asleep or on another network, leaves SSH waiting for hours, and the screen of the PC off.
    HEARD.store(now_us(), Release);
    let (gone, quiet) = (to.clone(), std::env::var("TL_QUIET").ok().and_then(|v| v.parse().ok()).unwrap_or(180) * 1_000_000);
    std::thread::spawn(move || {
        while now_us().saturating_sub(HEARD.load(Acquire)) < quiet { std::thread::sleep(Duration::from_secs(1)); }
        crate::log!("not a word from the Mac for {} s: it is gone", quiet / 1_000_000);
        GONE.store(true, Release);
        let _ = gone.send((0, 0, vec![]));
        // What still waits to be written to it must not hold the end back.
        std::thread::sleep(Duration::from_secs(5));
        std::process::exit(0)
    });
    std::thread::spawn(move || {
        while let Some((kind, sid, body)) = receive() {
            HEARD.store(now_us(), Release);
            match kind {
                b'y' => { let mut i = lock(&INBOX); i.open = true; for m in i.held.drain(..) { let _ = to.send(m); } }
                b'z' => { let _ = to.send((0, 0, vec![])); }
                _ => { let _ = to.send((kind, sid, body)); }
            }
        }
        // SSH is gone. The Mac may only have changed networks.
        GONE.store(true, Release);
        while let Some(w) = net() && w.state().silent < 30e6 { std::thread::sleep(Duration::from_millis(500)); }
        let _ = to.send((0, 0, vec![]));
    });
}
/// Nobody is there any more.
pub fn alone() -> bool { GONE.load(Acquire) && net().is_none() }
pub fn close() { if let Some(w) = NET.get() { w.close(); } }

fn read_all(b: &mut [u8]) -> bool {
    let mut at = 0;
    while at < b.len() {
        let r = unsafe { libc::read(0, b[at..].as_mut_ptr().cast(), b.len() - at) };
        if r < 0 && std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
            continue;
        }
        if r <= 0 {
            return false;
        }
        at += r as usize;
    }
    true
}

/// The next message that comes through SSH. None: it is gone.
fn receive() -> Option<Said> {
    let mut h = [0u8; 9];
    if !read_all(&mut h) {
        return None;
    }
    let n = u32::from_le_bytes(h[..4].try_into().unwrap());
    if n > 1 << 26 {
        return None;
    }
    let mut body = vec![0; n as usize];
    read_all(&mut body).then(|| (h[4], u32::from_le_bytes(h[5..].try_into().unwrap()), body))
}

/// Little endian numbers at the start of a payload.
pub struct Fields<'a>(pub &'a [u8]);
macro_rules! number { ($($n:ident)*) => { $( pub fn $n(&mut self) -> Option<$n> {
    let (a, b) = self.0.split_first_chunk()?;
    self.0 = b;
    Some($n::from_le_bytes(*a))
} )* } }
impl Fields<'_> {
    number!(u8 u16 u32 u64 f32);
}

#[cfg(test)]
mod tests {
    use super::*;
    /// Through SSH: 30 pictures a second of `most` bytes at best for `s` seconds, 2.5 bytes per microsecond, 40 ms there and back. What the last ones got.
    fn film(t: &mut Tcp, most: f64, s: u32) -> f64 {
        let (mut on_way, mut free, mut got) = (std::collections::VecDeque::<(u64, u32)>::new(), 0, 0.);
        for i in 0..s * 30 {
            let now = 1_000_000 + i as u64 * 33_333;
            while let Some(&(at, seq)) = on_way.front().filter(|p| p.0 <= now) { t.shown(at, 1, seq); on_way.pop_front(); }
            let room = t.room(now);
            if on_way.len() >= room.pictures as usize || room.full { continue; }
            got = (room.rate * 14_000.).min(most);
            let mut head = [0; 13]; head[9..].copy_from_slice(&i.to_le_bytes());
            t.left(now, 1, &[&head, &vec![0; got as usize]]);
            free = now.max(free) + (got / 2.5) as u64;
            on_way.push_back((free + 40_000, i));
        }
        got
    }
    #[test]
    fn a_film_keeps_its_quality() {
        let got = film(&mut Tcp::default(), 30_000., 30);
        assert!(got > 10_000., "{got} bytes for a picture");
    }
    #[test]
    fn the_film_does_not_stop_the_keys() {
        let mut t = Tcp::default();
        film(&mut t, 30_000., 5);
        // Nothing comes back any more: one picture for each window, no second one.
        let room = t.room(7_000_000);
        assert!(room.pictures == 1 && !room.full);
    }
    #[test]
    fn a_guess_sends_little() {
        let (mut t, mut n) = (Tcp::default(), 0u32);
        while t.room(1_000_000).pictures > 1 {
            let mut head = [0; 13]; head[9..].copy_from_slice(&n.to_le_bytes()); n += 1;
            t.left(1_000_000, 1, &[&head, &[0; 30_000]]);
        }
        assert!(n <= 4, "{n} pictures before the first answer");
    }
}
