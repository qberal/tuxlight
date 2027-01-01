//! One PipeWire stream per window: GNOME films, the newest picture is encoded and sent.
//! Everything PipeWire runs on one thread (`run`); each stream has its own encoding thread (`worker`).

use crate::{
    cursor,
    gpu::{self, Data, Encoder, MODIFIERS, Picture, Rect},
    log,
    proto::{self, now_us, send},
    mic::Mic,
    sound::Sound,
};
use pipewire as pw;
use pw::{
    properties::properties,
    spa::{
        param::ParamType,
        pod::{ChoiceValue, Object, Pod, Property, PropertyFlags, Value, serialize::PodSerializer},
        sys::*,
        utils::{Choice, ChoiceEnum, ChoiceFlags, Direction, Fraction, Id, Rectangle, SpaTypes},
    },
    stream::{Stream as PwStream, StreamFlags, StreamListener, StreamRc, StreamState},
};
use std::{
    collections::{HashMap, HashSet},
    ffi::c_void,
    sync::{Arc, Condvar, Mutex, MutexGuard, atomic::{AtomicBool, Ordering::Relaxed}, mpsc},
};

/// The "window" that is the whole desktop.
pub const DESKTOP: u64 = u64::MAX;
/// TL_TRACE=1: every capture and what became of it. TL_SHM=1: no zero-copy, for the tests.
pub static TRACE: AtomicBool = AtomicBool::new(false);
pub static SHM: AtomicBool = AtomicBool::new(false);
/// Made by a thread of the host. Only a cursor that comes before it is there waits: GNOME does not tell it again until it changes.
pub static CURSORS: std::sync::LazyLock<cursor::Known> = std::sync::LazyLock::new(cursor::known);

/// The invisible shadow around a window: left, top, right, bottom.
#[derive(Clone, Copy, Default, PartialEq, Debug)]
pub struct Margins { pub l: i32, pub t: i32, pub r: i32, pub b: i32 }

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub struct Buf(*mut pw::sys::pw_buffer);
unsafe impl Send for Buf {}

#[derive(Clone, Copy, Default)]
struct Format { id: u32, w: u32, h: u32, modifier: u64 }

#[derive(Default)]
struct State {
    run: bool,
    films: bool, // PipeWire says so, GNOME starts with a picture
    want_key: bool,
    again: bool,
    fresh_mask: bool,
    resizing: bool,
    expected: Option<(i32, i32)>, // the size the Mac asked for: its encoder can be ready before the app has drawn
    half: bool, // the Mac shows it on a screen with half as many pixels per point
    hidden: bool, // nobody can see it on the Mac
    acked: u32,
    margins: Margins,
    format: Format,
    pending: Option<(Buf, Rect, u64)>, // newest capture
    held: Option<(Buf, Rect)>,         // last one sent, kept so it can be sent again
    busy: Option<Buf>,                 // being encoded
    surfaces: HashMap<Buf, u32>,
}
impl State {
    /// How long the newest capture may still wait because nobody sees it. Another size, or what was asked for, goes at once.
    fn rest(&self, last: std::time::Instant) -> Option<std::time::Duration> {
        let (new, old) = (self.pending?.1, self.held?.1);
        HIDDEN.checked_sub(last.elapsed()).filter(|t| self.hidden && !self.again && !t.is_zero() && (new.w, new.h) == (old.w, old.h))
    }
}

/// What a stream is for.
#[derive(Clone, Copy, PartialEq)]
enum Use {
    Picture,
    /// Only the cursor. For Mutter 46 telling the cursor is filming: asked together with the picture, it says it at every
    /// redraw, then waits 16.7 ms before the next picture, which is the one that shows the key or the click.
    Cursor,
    /// Only there so that its monitor exists (screen.rs).
    Nothing,
}
/// Added to the number of a window's stream: the one of its cursor.
pub const CURSOR: u32 = 1 << 31;

pub struct Stream {
    pub sid: u32,
    pub win: u64,
    pub path: String,
    pub size: Option<(u32, u32)>, // of a virtual monitor: ours to choose
    outlined: bool, // a menu or a dialog: the Mac needs its outline
    used: Use,
    pub told: std::sync::atomic::AtomicU8, // of the cursor: 1, its place, 2, its shape
    state: Mutex<State>,
    wake: Condvar,
    to_loop: Mutex<pw::channel::Sender<Cmd>>,
}

/// Orders for the PipeWire thread.
pub enum Cmd {
    Open(Arc<Stream>, u32),
    Close(u32, mpsc::Sender<()>),
    Queue(u32, Buf),
    /// Play here (false) or on the Mac (true) the sound of these processes.
    Sound(bool, HashSet<i32>),
    Mic(bool),
    /// true: Opus.
    Voice(Vec<u8>, bool),
    Quit(mpsc::Sender<()>),
}

impl Stream {
    pub fn new(sid: u32, win: u64, path: String, margins: Margins, size: Option<(u32, u32)>, outlined: bool, to_loop: pw::channel::Sender<Cmd>) -> Arc<Stream> {
        Arc::new(Stream { sid, win, path, size, outlined, used: Use::Picture, told: Default::default(), state: Mutex::new(State { run: true, margins, ..Default::default() }), wake: Condvar::new(), to_loop: Mutex::new(to_loop) })
    }
    pub fn unread(sid: u32, win: u64, path: String, size: (u32, u32), to_loop: pw::channel::Sender<Cmd>) -> Arc<Stream> {
        Self::bare(sid, win, path, Some(size), Use::Nothing, to_loop)
    }
    pub fn cursor(sid: u32, win: u64, path: String, to_loop: pw::channel::Sender<Cmd>) -> Arc<Stream> { Self::bare(sid | CURSOR, win, path, None, Use::Cursor, to_loop) }
    fn bare(sid: u32, win: u64, path: String, size: Option<(u32, u32)>, used: Use, to_loop: pw::channel::Sender<Cmd>) -> Arc<Stream> {
        Arc::new(Stream { sid, win, path, size, outlined: false, used, told: Default::default(), state: Default::default(), wake: Condvar::new(), to_loop: Mutex::new(to_loop) })
    }
    fn lock(&self) -> MutexGuard<'_, State> { self.state.lock().unwrap_or_else(|e| e.into_inner()) }
    pub fn margins(&self) -> Margins { self.lock().margins }
    pub fn set_margins(&self, m: Margins) {
        let mut s = self.lock();
        if s.margins != m {
            (s.margins, s.again, s.fresh_mask) = (m, true, true);
            self.wake.notify_all();
        }
    }
    pub fn acknowledge(&self, seq: u32) { self.lock().acked = seq; self.wake.notify_all(); }
    pub fn want_key(&self) { let mut s = self.lock(); (s.want_key, s.again) = (true, true); self.wake.notify_all(); }
    pub fn halve(&self, on: bool) { let mut s = self.lock(); if s.half != on { (s.half, s.again) = (on, true); self.wake.notify_all(); } }
    pub fn hide(&self, on: bool) { self.lock().hidden = on; self.wake.notify_all(); }
    /// An edge of the window is about to be dragged.
    pub fn expect_resize(&self) {
        let mut s = self.lock();
        s.resizing = true;
        s.expected = s.held.map(|(_, c)| (c.w - s.margins.l - s.margins.r, c.h - s.margins.t - s.margins.b));
        self.wake.notify_all();
    }
    pub fn expect_size(&self, w: i32, h: i32) { self.lock().expected = Some((w, h)); self.wake.notify_all(); }
    pub fn stop(&self) { self.lock().run = false; self.wake.notify_all(); }
    /// Is there a picture (or is it over) so long after GNOME has started to film?
    pub fn seen(&self, t: std::time::Duration) -> bool {
        let none = |s: &mut State| s.run && s.pending.is_none() && s.held.is_none();
        let s = self.wake.wait_while(self.lock(), |s| none(s) && !s.films).unwrap_or_else(|e| e.into_inner());
        !self.wake.wait_timeout_while(s, t, none).unwrap_or_else(|e| e.into_inner()).1.timed_out()
    }
    fn give_back(&self, b: Buf) { let _ = self.to_loop.lock().unwrap().send(Cmd::Queue(self.sid, b)); }

    pub fn worker(self: Arc<Self>) {
        let (mut enc, mut mask, mut seq, mut fine) = (Coder::default(), Mask::default(), 0u32, Fine::default());
        let mut s = self.lock();
        while s.run {
            if let Some((w, h)) = s.expected.take() {
                let n = if s.half { 2 } else { 1 };
                enc.expect(self.sid, (coded(w / n), coded(h / n)), (coded(s.format.w as i32 / n), coded(s.format.h as i32 / n)), std::mem::take(&mut s.resizing));
            }
            if let Some(t) = s.rest(fine.last) { s = self.wake.wait_timeout(s, t).unwrap_or_else(|e| e.into_inner()).0; continue }
            let resend = s.pending.is_none() && s.again && s.held.is_some();
            let (away, room) = (seq.wrapping_sub(s.acked), proto::room());
            let blocked = away >= room.pictures || room.full;
            if s.pending.is_none() && !resend || blocked {
                let (work, waits) = (s.held.is_some() && (enc.loose() || enc.making()), s.pending.is_some() || resend);
                // Meanwhile only the newest capture is kept. The Mac tells what it has shown; how much has left, nobody does.
                let look = [waits.then_some(if away >= room.pictures { AWAY } else { LOOK }), work.then_some(if enc.making() { MAKING } else { STEADY }),
                    // Nothing gets sharper before the Mac has shown the last one, which wakes us.
                    s.held.and(fine.due()).filter(|_| !waits && seq == s.acked).map(|d| if blocked { d.max(LOOK) } else { d })].into_iter().flatten().min();
                let Some(t) = look else { s = self.wake.wait(s).unwrap_or_else(|e| e.into_inner()); continue };
                let (g, t) = self.wake.wait_timeout(s, t).unwrap_or_else(|e| e.into_inner());
                s = g;
                if t.timed_out() && s.held.is_some() {
                    if work && enc.ready() { s.again = true; }   // with an encoder of its size
                    if s.pending.is_none() && !s.again && seq == s.acked && !blocked && fine.due().is_some_and(|d| d.is_zero()) { (s.again, fine.sharpen, fine.pause) = (true, true, fine.last.elapsed() + Fine::PAUSE); }   // if nothing comes of it, not again at once
                }
                continue;
            }
            let (mut old, mut captured) = (None, 0); // 0: a repeat, not a new capture
            if let Some((b, crop, t)) = s.pending.take_if(|_| !resend) {
                old = s.held.replace((b, crop));
                captured = t;
            }
            let (b, crop) = s.held.unwrap();
            (s.again, s.busy) = (false, Some(b));
            drop(s);
            self.encode(b, crop, captured, &mut enc, &mut mask, &mut seq, &mut fine, room.rate);
            self.lock().busy = None;
            self.wake.notify_all();
            if let Some((o, _)) = old { self.give_back(o); }
            s = self.lock();
        }
        // The Mac let go while the last one was still on its way out, and does not answer for it. Through SSH that held back every other window.
        proto::hide(self.sid);
    }

    fn encode(&self, b: Buf, crop: Rect, captured: u64, enc: &mut Coder, mask: &mut Mask, seq: &mut u32, fine: &mut Fine, rate: f64) {
        let (mut m, f, known, fresh, half) = { let mut s = self.lock(); (s.margins, s.format, s.surfaces.get(&b).copied(), std::mem::take(&mut s.fresh_mask), s.half) };
        if fresh { mask.size = (0, 0); }
        if TRACE.load(Relaxed) { log!("{} encode crop {}x{} margins {m:?} seq {} {}", now_us() / 1000 % 100000, crop.w, crop.h, *seq + 1, if captured == 0 { "again" } else { "" }); }
        let (mut w, mut h) = (crop.w - m.l - m.r, crop.h - m.t - m.b);
        if w < 16 || h < 16 { (m, w, h) = (Margins::default(), crop.w, crop.h); }
        if w < 1 || h < 1 { return; }
        let n = if half { 2 } else { 1 };
        let (ow, oh) = ((w + n - 1) / n, (h + n - 1) / n);
        match enc.prepare(self.sid, (coded(ow), coded(oh)), (ow, oh), (coded(f.w as i32 / n), coded(f.h as i32 / n))) {
            None => { self.lock().run = false; return; }
            Some(true) => self.lock().want_key = true,
            Some(false) => {}
        }
        let Some(e) = enc.encoder.as_mut() else { return };
        let part = Rect { x: crop.x + m.l, y: crop.y + m.t, w, h };
        let _ = unsafe { with_picture(b, &f, |p| {
            let Some(surface) = known.or_else(|| gpu::import(p)) else { return };
            if known.is_none() { self.lock().surfaces.insert(b, surface); }
            if f.id == SPA_VIDEO_FORMAT_BGRA && self.outlined { mask.send(self.sid, p, part); }
            let key = std::mem::take(&mut self.lock().want_key);
            let (cw, ch) = (e.w, e.h);
            let first = std::mem::take(&mut e.fresh);
            let px = ow as f64 * oh as f64;
            let sharpening = fine.sharpen;
            let (coarser, small) = if e.flexible() { fine.choose(rate, key || first, px) } else { (0, false) };
            if coarser > 0 { proto::want(fine.wish); }
            // In a corner of the encoder in use: the next one can have its whole size again.
            let small = small && !half;
            let (ow, oh) = if small { ((ow + 1) / 2, (oh + 1) / 2) } else { (ow, oh) };
            e.encode(p, surface, part, (ow, oh), key, coarser, |key, packet| {
                fine.learn(packet.len() as f64, key, px, coarser, small, rate);
                if sharpening && coarser == 0 { fine.sharp(); }
                *seq = seq.wrapping_add(1);
                let mut head = vec![key as u8 | ((half || small) as u8) << 1];
                for v in [ow, oh, cw, ch] { head.extend((v as u16).to_le_bytes()); }
                head.extend(seq.to_le_bytes());
                head.extend(captured.to_le_bytes());
                head.extend(now_us().to_le_bytes());
                send(b'V', self.sid, &[&head, packet]);
                if TRACE.load(Relaxed) { log!("{} sent {}x{} in {cw}x{ch}, {} bytes, {coarser} coarser{} | rate {rate:.2} whole {:.0} moving {:.0} dull {:.0}", now_us() / 1000 % 100000, w + m.l + m.r, h + m.t + m.b, packet.len(), if small { " half" } else { "" }, fine.whole * px / 1000., fine.moving / 1000., fine.dull / 1000.); }
            });
        }) };
    }
}

/// Between two pictures of a window nobody sees: not none, the Dock, Mission Control or a call may show it, and the Mac may be wrong.
/// Less often gains little: the encoder does not recognise what has moved that far, and `Fine` forgets what a picture weighs.
const HIDDEN: std::time::Duration = std::time::Duration::from_millis(200);
const LOOK: std::time::Duration = std::time::Duration::from_millis(1);
/// The Mac's answer wakes us. In case the network lets more of them go meanwhile.
const AWAY: std::time::Duration = std::time::Duration::from_millis(50);
const MAKING: std::time::Duration = std::time::Duration::from_millis(15);

/// How fine the pictures may be so that each one is there before the next. On a slow network a page that changes comes coarse
/// and at once, on a very slow one at half its size as well, and gets sharp when nothing moves any more.
struct Fine {
    /// Of what is on the screen: 0 is the best there is. When it came.
    shown: i32, last: std::time::Instant,
    /// Bytes at the best quality: of a picture lately, of all of it for one pixel, of what is on the screen and could be sharper.
    moving: f64, whole: f64, dull: f64,
    sharpen: bool, small: bool, slow: u32, pause: std::time::Duration,
    /// Bytes per microsecond with which pictures would be the best there is.
    wish: f64,
}
impl Default for Fine { fn default() -> Fine { Fine { shown: 0, last: std::time::Instant::now(), moving: 0., whole: 0.1, dull: 0., sharpen: false, small: false, slow: 0, pause: Fine::PAUSE, wish: 0. } } }
impl Fine {
    const COARSEST: i32 = 25;
    const PAUSE: std::time::Duration = std::time::Duration::from_millis(140);
    /// Letters at half their size are easier to read than letters coarser than that.
    const SMALLER: f64 = 19.;
    /// A quarter of the pixels, but fuller ones.
    const QUARTER: f64 = 0.36;
    /// That much coarser is half the bytes: measured on pages of text and on pictures, between 7 and 11.
    const HALF: f64 = 9.;
    /// Bytes, in how long (µs), at which rate: that much coarser.
    fn need(bytes: f64, us: f64, rate: f64) -> f64 { Self::HALF * (bytes / (rate * us).max(1.)).max(0.01).log2() }
    /// How much coarser, and at half its size?
    fn choose(&mut self, rate: f64, key: bool, px: f64) -> (i32, bool) {
        let whole = self.whole * px;
        if self.last.elapsed().as_millis() > 300 { self.moving *= 0.3; }
        // Pictures may take 0.8 of the speed (`Pace::budget`).
        self.wish = if key { whole / 100_000. } else { (self.moving / 14_000.).max(whole / 250_000.) } / 0.8;
        if std::mem::take(&mut self.sharpen) {
            let least = if std::mem::take(&mut self.small) { Self::COARSEST } else { self.shown - 9 };
            self.slow = 0;
            return ((Self::need(self.dull.min(whole), 200_000., rate).min(least as f64).ceil() as i32).max(0), false);
        }
        let moving = if key { 0. } else { Self::need(self.moving, 14_000., rate) };
        self.slow = if moving > Self::SMALLER { self.slow + 1 } else { 0 };
        if self.slow >= 3 { self.small = true; } else if moving < Self::SMALLER - 12. { self.small = false; }
        // Everything may be different in the next one.
        let q = moving.max(Self::need(whole, if key { 100_000. } else { 250_000. }, rate)) + if self.small { Self::HALF * Self::QUARTER.log2() } else { 0. };
        ((q.ceil() as i32).clamp(0, Self::COARSEST), self.small)
    }
    fn learn(&mut self, bytes: f64, key: bool, px: f64, coarser: i32, small: bool, rate: f64) {
        let (best, now) = (bytes * 2f64.powf(coarser as f64 / Self::HALF) / if small { Self::QUARTER } else { 1. }, std::time::Instant::now());
        if key { self.whole = (best / px.max(1.)).clamp(0.01, 0.25); } else { self.moving = best.max(self.moving * 0.7 + best * 0.3); }
        let coarse = coarser > 0 || small;
        self.dull = if key || small { if coarse { self.whole * px } else { 0. } } else if coarse { (self.dull + best).min(self.whole * px) } else if best > self.dull { 0. } else { self.dull };
        (self.shown, self.last) = (if coarse { coarser.max(1) } else if self.dull > 0. { self.shown } else { 0 }, now);
        // A sharper one that would keep the network busy for long does not come between two keys.
        let sharper = self.dull * 2f64.powf((9 - self.shown) as f64 / Self::HALF).min(1.);
        self.pause = Self::PAUSE.max(std::time::Duration::from_micros((4. * sharper / rate.max(0.01)).min(1.2e6) as u64));
    }
    /// It was the last one of its kind: nothing on the screen is dull any more.
    fn sharp(&mut self) { (self.shown, self.dull) = (0, 0.); }
    /// When what is on the screen could get sharper.
    fn due(&self) -> Option<std::time::Duration> { (self.shown > 0).then(|| self.pause.saturating_sub(self.last.elapsed())) }
}

fn coded(v: i32) -> i32 { ((v + 63) & !63).max(128) }

/// Making an encoder takes 40 to 140 ms, so another thread does it while the one in use goes on. While an edge is being dragged
/// it has room for more, and gives way to one of its size, which works faster, once the window has not moved for `STEADY`.
#[derive(Default)]
struct Coder { encoder: Option<Encoder>, next: Option<((i32, i32), mpsc::Receiver<Option<Encoder>>)>, done: Option<Encoder>, need: (i32, i32), size: (i32, i32), moved: Option<std::time::Instant> }
const STEADY: std::time::Duration = std::time::Duration::from_millis(500);
fn holds(e: (i32, i32), need: (i32, i32)) -> bool { need.0 <= e.0 && need.1 <= e.1 }
impl Coder {
    fn has(&self) -> (i32, i32) { self.encoder.as_ref().map_or((0, 0), |e| (e.w, e.h)) }
    /// Much larger than the window.
    fn loose(&self) -> bool { let e = self.has(); e.0 as i64 * e.1 as i64 * 4 > (self.need.0 + 64) as i64 * (self.need.1 + 64) as i64 * 5 }
    fn steady(&self) -> bool { self.moved.is_none_or(|t| t.elapsed() >= STEADY) }
    fn making(&self) -> bool { self.next.is_some() || self.done.is_some() }
    /// There is a better one than the one in use, or it is time to make it.
    fn ready(&mut self) -> bool { self.look(); self.done.is_some() || self.loose() && self.steady() && !self.making() }
    fn look(&mut self) {
        match self.next.as_ref().map(|n| n.1.try_recv()) {
            Some(Ok(e)) => (self.done, self.next) = (e, None),
            Some(Err(mpsc::TryRecvError::Disconnected)) => self.next = None,
            _ => {}
        }
    }
    fn coming(&self, size: (i32, i32)) -> bool { self.next.as_ref().is_some_and(|n| holds(n.0, size)) || self.done.as_ref().is_some_and(|e| holds((e.w, e.h), size)) }
    fn make(&mut self, sid: u32, size: (i32, i32)) {
        if self.coming(size) { return; }
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || { let _ = tx.send(Encoder::open(sid, size.0, size.1)); });
        (self.next, self.done) = (Some((size, rx)), None);
    }
    /// Half as large again.
    fn room(need: (i32, i32), most: (i32, i32)) -> (i32, i32) { (coded(need.0 * 3 / 2).min(most.0).max(need.0), coded(need.1 * 3 / 2).min(most.1).max(need.1)) }
    fn expect(&mut self, sid: u32, need: (i32, i32), most: (i32, i32), drag: bool) {
        if drag { self.moved = Some(std::time::Instant::now()); }
        let (moving, e) = (!self.steady(), self.has());
        if e.0 == 0 { return; }
        let soon = |v: i32, m: i32| if moving { (v * 8 / 7).min(m) } else { v };
        let least = (soon(need.0, most.0), soon(need.1, most.1));
        if !holds(e, least) && !self.coming(least) { self.make(sid, if moving { Self::room(need, most) } else { need }); }
    }
    /// Some(true): it is a new one and starts with a key frame.
    fn prepare(&mut self, sid: u32, need: (i32, i32), size: (i32, i32), most: (i32, i32)) -> Option<bool> {
        let first = self.encoder.is_none();
        if self.size != size { (self.size, self.moved) = (size, (!first).then(std::time::Instant::now)); }
        self.need = need;
        self.look();
        if !holds(self.has(), need) && self.next.as_ref().is_some_and(|n| holds(n.0, need)) { self.done = self.next.take().and_then(|n| n.1.recv().ok()).flatten(); }
        if self.done.as_ref().is_some_and(|e| holds((e.w, e.h), need)) {
            let old = std::mem::replace(&mut self.encoder, self.done.take());
            std::thread::spawn(move || drop(old));
            return Some(true);
        }
        self.done = None;
        if holds(self.has(), need) {
            if self.loose() && self.steady() { self.make(sid, need); }
            return Some(false);
        }
        self.encoder = None;
        let (w, h) = if first || self.steady() { need } else { Self::room(need, most) };
        self.encoder = Encoder::open(sid, w, h);
        self.encoder.as_ref().map(|_| true)
    }
}

/// The video has no transparency: send the window's outline (rounded corners, menu arrows) when it changes.
/// Payload: u16 w, u16 h, then runs of (u16 length, u8 alpha). Only looked at shortly after a size change, opening animations included.
#[derive(Default)]
struct Mask { size: (i32, i32), until: u64, last: Vec<u8> }
impl Mask {
    fn send(&mut self, sid: u32, p: &Picture, r: Rect) {
        if self.size != (r.w, r.h) { *self = Mask { size: (r.w, r.h), until: now_us() + 700_000, last: vec![] }; }
        if now_us() > self.until || r.x < 0 || r.y < 0 || r.x + r.w > p.w as i32 || r.y + r.h > p.h as i32 { return; }
        let Some(px) = gpu::read_pixels(p, r) else { return };
        let mut out: Vec<u8> = [r.w as u16, r.h as u16].iter().flat_map(|v| v.to_le_bytes()).collect();
        // Drop what is left of the PC's shadow in the corners; the Mac draws its own.
        let (mut value, mut run) = (None, 0u16);
        for a in px.chunks_exact(4).map(|c| if c[3] <= 48 { 0 } else { ((c[3] as u32 - 48) * 255 / 207) as u8 }).map(Some).chain([None]) {
            if a != value || run == u16::MAX {
                if let Some(v) = value.filter(|_| run > 0) { out.extend(run.to_le_bytes()); out.push(v); }
                (value, run) = (a, 0);
            }
            run += 1;
        }
        if out != self.last { send(b'L', sid, &[&out]); self.last = out; }
    }
}

unsafe fn with_picture<R>(b: Buf, f: &Format, then: impl FnOnce(&Picture) -> R) -> Option<R> {
    unsafe {
        let sb = (*b.0).buffer.as_ref()?;
        let datas = std::slice::from_raw_parts(sb.datas, sb.n_datas as usize);
        let planes: Vec<_> = datas.iter().map(|d| ((*d.chunk).offset, (*d.chunk).stride as u32)).collect();
        let d = datas.first()?;
        let data = if d.type_ == SPA_DATA_DmaBuf { Data::DmaBuf(d.fd as i32) } else if d.data.is_null() { return None } else { Data::Memory(std::slice::from_raw_parts(d.data.cast(), d.maxsize as usize)) };
        Some(then(&Picture { w: f.w, h: f.h, modifier: f.modifier, planes: &planes, data }))
    }
}

unsafe fn meta<T>(b: &spa_buffer, kind: u32) -> Option<&T> {
    unsafe { std::slice::from_raw_parts(b.metas, b.n_metas as usize).iter().find(|m| m.type_ == kind && m.size as usize >= size_of::<T>()).and_then(|m| m.data.cast::<T>().as_ref()) }
}

// ---------------------------------------------------------------- the PipeWire thread

struct Open { stream: Arc<Stream>, pw: StreamRc, listener: StreamListener<()>, valid: Arc<Mutex<HashSet<Buf>>> }

pub fn run(rx: pw::channel::Receiver<Cmd>, ready: mpsc::Sender<bool>) {
    pw::init();
    let connect = || -> Result<_, pw::Error> {
        let l = pw::main_loop::MainLoopRc::new(None)?;
        let core = pw::context::ContextRc::new(&l, None)?.connect_rc(None)?;
        Ok((l, core))
    };
    let (l, core) = match connect() {
        Ok(x) => x,
        Err(e) => { log!("cannot reach PipeWire: {e}"); let _ = ready.send(false); return; }
    };
    // Restarted, or crashed: nothing comes through this connection any more, and what is opened stays empty. Mac or `screen`, another process is started.
    let _gone = core.add_listener_local().error(|id, _, r, _| if id == 0 && r == -libc::EPIPE { log!("PipeWire is gone"); proto::close(); crate::open::end(); unsafe { libc::_exit(0) } }).register();
    let (open, sound) = (std::cell::RefCell::new(HashMap::<u32, Open>::new()), Sound::new(core.clone()));
    let mic = Mic::new(core.clone());
    let quit = l.clone();
    let _orders = rx.attach(l.loop_(), move |c| match c {
        Cmd::Open(s, node) => match start(&core, s.clone(), node) {
            Ok(o) => { open.borrow_mut().insert(s.sid, o); }
            Err(e) => { log!("stream {}: {e}", s.sid); send(b'E', s.sid, &[]); }
        },
        Cmd::Queue(sid, b) => if let Some(o) = open.borrow().get(&sid) && o.valid.lock().unwrap().contains(&b) { unsafe { o.pw.queue_raw_buffer(b.0) } },
        Cmd::Close(sid, done) => {
            let gone = open.borrow_mut().remove(&sid);
            if let Some(o) = gone { finish(o); }
            let _ = done.send(());
        }
        Cmd::Sound(on, pids) => sound.set(on, pids),
        Cmd::Mic(on) => mic.offer(on),
        Cmd::Voice(d, small) => if small { mic.heard_opus(&d) } else { mic.heard(&d) },
        Cmd::Quit(done) => { sound.set(false, HashSet::new()); mic.offer(false); open.borrow_mut().drain().for_each(|(_, o)| finish(o)); let _ = core.sync(0); let _ = done.send(()); quit.quit(); }
    });
    let _ = ready.send(true);
    l.run();
}

fn finish(o: Open) {
    let Open { stream, pw, listener, .. } = o;
    listener.unregister();
    drop(pw);
    let left = std::mem::take(&mut stream.lock().surfaces);
    left.into_values().for_each(gpu::free);
}

fn start(core: &pw::core::CoreRc, s: Arc<Stream>, node: u32) -> Result<Open, pw::Error> {
    let p = StreamRc::new(core.clone(), "tuxlight", properties! { *pw::keys::MEDIA_TYPE => "Video", *pw::keys::MEDIA_CATEGORY => "Capture", *pw::keys::MEDIA_ROLE => "Screen" })?;
    let valid = Arc::new(Mutex::new(HashSet::new()));
    let listener = p.add_local_listener::<()>()
        .state_changed({ let s = s.clone(); move |_, _, old, new| {
            if new == StreamState::Streaming { s.lock().films = true; s.wake.notify_all(); }
            if matches!(new, StreamState::Error(_)) || new == StreamState::Unconnected && old != StreamState::Unconnected { log!("stream {} ended {new:?}", s.sid); if s.used == Use::Picture { send(b'E', s.sid, &[]); } }
        }})
        .param_changed({ let s = s.clone(); move |p, _, id, param| if let Some(param) = param.filter(|_| id == ParamType::Format.as_raw()) { on_format(p, &s, param) } })
        .add_buffer({ let v = valid.clone(); move |_, _, b| { v.lock().unwrap().insert(Buf(b)); } })
        .remove_buffer({ let (v, s) = (valid.clone(), s.clone()); move |_, _, b| {
            let b = Buf(b);
            v.lock().unwrap().remove(&b);
            let mut st = s.lock();
            while st.busy == Some(b) { st = s.wake.wait(st).unwrap_or_else(|e| e.into_inner()); }
            st.pending.take_if(|p| p.0 == b);
            st.held.take_if(|h| h.0 == b);
            if let Some(x) = st.surfaces.remove(&b) { gpu::free(x); }
        }})
        .process({ let s = s.clone(); move |p, _| if s.used != Use::Nothing { while let Some(b) = unsafe { p.dequeue_raw_buffer().as_mut() } {
            if s.used == Use::Picture { on_capture(p, &s, Buf(b)) } else { unsafe { on_cursor(&s, &*b.buffer); p.queue_raw_buffer(b) } }
        } } })
        .register()?;
    let formats: Vec<_> = [true, false].into_iter().filter(|d| !(*d && SHM.load(Relaxed))).map(|d| bytes(format(d, s.size, if s.used == Use::Cursor { 30 } else { 60 }))).collect();
    let mut pods: Vec<&Pod> = formats.iter().map(|b| Pod::from_bytes(b).unwrap()).collect();
    p.connect(Direction::Input, Some(node), StreamFlags::AUTOCONNECT | StreamFlags::DONT_RECONNECT | StreamFlags::MAP_BUFFERS, &mut pods)?;
    Ok(Open { stream: s, pw: p, listener, valid })
}

fn on_capture(p: &PwStream, s: &Stream, b: Buf) {
    unsafe {
        let sb = &*(*b.0).buffer;
        on_cursor(s, sb);
        let (d, head) = (&*sb.datas, meta::<spa_meta_header>(sb, SPA_META_Header));
        if (*d.chunk).flags & SPA_CHUNK_FLAG_CORRUPTED as i32 != 0 || head.is_some_and(|h| h.flags & SPA_META_HEADER_FLAG_CORRUPTED != 0) || (d.type_ != SPA_DATA_DmaBuf && (*d.chunk).size == 0) {
            return p.queue_raw_buffer(b.0);
        }
        let mut st = s.lock();
        let crop = match meta::<spa_meta_region>(sb, SPA_META_VideoCrop).map(|m| m.region) {
            Some(r) if r.size.width != 0 && r.size.height != 0 => Rect { x: r.position.x, y: r.position.y, w: r.size.width as i32, h: r.size.height as i32 },
            _ => Rect { x: 0, y: 0, w: st.format.w as i32, h: st.format.h as i32 },
        };
        let at = head.filter(|h| h.pts > 0).map_or_else(now_us, |h| h.pts as u64 / 1000);
        if TRACE.load(Relaxed) { log!("{} capture crop {}x{}{}", now_us() / 1000 % 100000, crop.w, crop.h, if st.pending.is_some() { " (replaces one)" } else { "" }); }
        let old = st.pending.replace((b, crop, at));
        drop(st);
        s.wake.notify_all();
        if let Some((o, ..)) = old { p.queue_raw_buffer(o.0); }
    }
}

/// The Mac shows its own cursor when it has the same one. On the whole desktop it gets the PC's picture: Mutter leaves the
/// pointer in what it films when nothing moves around it, and the two must cover each other exactly.
unsafe fn on_cursor(s: &Stream, b: &spa_buffer) {
    unsafe {
        let Some(c) = meta::<spa_meta_cursor>(b, SPA_META_Cursor).filter(|c| c.id != 0) else { return };
        s.told.fetch_max(1 + (c.bitmap_offset != 0) as u8, Relaxed);
        if c.bitmap_offset == 0 { return; }
        let bm = (c as *const spa_meta_cursor).cast::<u8>().add(c.bitmap_offset as usize).cast::<spa_meta_bitmap>();
        let (w, h) = ((*bm).size.width as usize, (*bm).size.height as usize);
        if w > 1024 || h > 1024 { return; }
        let mut px = vec![0; w * h * 4];
        if w > 0 {
            for (y, row) in px.chunks_exact_mut(w * 4).enumerate() {
                std::ptr::copy_nonoverlapping(bm.cast::<u8>().add((*bm).offset as usize + y * (*bm).stride as usize), row.as_mut_ptr(), w * 4);
            }
        }
        let name = CURSORS.name(&px, w, h);
        let sid = s.sid & !CURSOR;
        if let Some(n) = name.filter(|n| s.win != DESKTOP || *n == "none") { return send(b'c', sid, &[n.as_bytes()]); }
        let mut head = Vec::new();
        for v in [c.hotspot.x as i16 as u16, c.hotspot.y as i16 as u16, w as u16, h as u16] { head.extend(v.to_le_bytes()); }
        head.push(((*bm).format == SPA_VIDEO_FORMAT_BGRA) as u8);
        send(b'C', sid, &[&head, &px]);
    }
}

// ---------------------------------------------------------------- formats

pub fn bytes(o: Object) -> Vec<u8> { PodSerializer::serialize(std::io::Cursor::new(Vec::new()), &Value::Object(o)).unwrap().0.into_inner() }
pub fn prop(key: u32, value: Value) -> Property { Property { key, flags: PropertyFlags::empty(), value } }
pub fn id(v: u32) -> Value { Value::Id(Id(v)) }
fn choice<T: pw::spa::pod::CanonicalFixedSizedPod>(e: ChoiceEnum<T>) -> Choice<T> { Choice(ChoiceFlags::empty(), e) }

fn on_format(p: &PwStream, s: &Stream, param: &Pod) {
    let mut v = pw::spa::param::video::VideoInfoRaw::new();
    if v.parse(param).is_err() { return; }
    let dmabuf = unsafe { !spa_pod_find_prop(param.as_raw_ptr(), std::ptr::null(), SPA_FORMAT_VIDEO_modifier).is_null() };
    let f = Format { id: v.format().as_raw(), w: v.size().width, h: v.size().height, modifier: v.modifier() };
    log!("stream {}: capture {}x{} fmt {} {} modifier {:#x}", s.sid, f.w, f.h, f.id, if dmabuf { "dmabuf" } else { "shm" }, f.modifier);
    s.lock().format = f;
    // A Retina screenful is 30 MB: one being filmed, one waiting, one being encoded, one kept to be sent again, one to spare.
    let buffers = if s.used == Use::Picture { 5 } else { 2 };
    let types = if dmabuf { 1 << SPA_DATA_DmaBuf } else { 1 << SPA_DATA_MemFd | 1 << SPA_DATA_MemPtr };
    let meta = |kind, size| Object { type_: SpaTypes::ObjectParamMeta.as_raw(), id: ParamType::Meta.as_raw(), properties: vec![prop(SPA_PARAM_META_type, id(kind)), prop(SPA_PARAM_META_size, size)] };
    let cursor = |n: usize| (size_of::<spa_meta_cursor>() + size_of::<spa_meta_bitmap>() + n * n * 4) as i32;
    let params: Vec<_> = [
        Object { type_: SpaTypes::ObjectParamBuffers.as_raw(), id: ParamType::Buffers.as_raw(), properties: vec![
            prop(SPA_PARAM_BUFFERS_buffers, Value::Choice(ChoiceValue::Int(choice(ChoiceEnum::Range { default: buffers, min: 2, max: 16 })))),
            prop(SPA_PARAM_BUFFERS_dataType, Value::Choice(ChoiceValue::Int(choice(ChoiceEnum::Flags { default: types, flags: vec![] })))),
        ] },
        meta(SPA_META_Header, Value::Int(size_of::<spa_meta_header>() as i32)),
        meta(SPA_META_VideoCrop, Value::Int(size_of::<spa_meta_region>() as i32)),
        meta(SPA_META_Cursor, Value::Choice(ChoiceValue::Int(choice(ChoiceEnum::Range { default: cursor(64), min: cursor(1), max: cursor(1024) })))),
    ].into_iter().map(bytes).collect();
    let mut pods: Vec<&Pod> = params.iter().map(|b| Pod::from_bytes(b).unwrap()).collect();
    if let Err(e) = p.update_params(&mut pods) { log!("stream {}: {e}", s.sid); }
}

static HZ: std::sync::LazyLock<u32> = std::sync::LazyLock::new(|| std::env::var("TL_HZ").ok().and_then(|v| v.parse().ok()).unwrap_or(120));

fn format(dmabuf: bool, size: Option<(u32, u32)>, hz: u32) -> Object {
    let mut p = vec![
        prop(SPA_FORMAT_mediaType, id(SPA_MEDIA_TYPE_video)),
        prop(SPA_FORMAT_mediaSubtype, id(SPA_MEDIA_SUBTYPE_raw)),
        prop(SPA_FORMAT_VIDEO_format, Value::Choice(ChoiceValue::Id(choice(ChoiceEnum::Enum { default: Id(SPA_VIDEO_FORMAT_BGRA), alternatives: vec![Id(SPA_VIDEO_FORMAT_BGRA), Id(SPA_VIDEO_FORMAT_BGRx)] })))),
    ];
    if dmabuf {
        p.push(Property { key: SPA_FORMAT_VIDEO_modifier, flags: PropertyFlags::from_bits_retain(SPA_POD_PROP_FLAG_MANDATORY | SPA_POD_PROP_FLAG_DONT_FIXATE),
            value: Value::Choice(ChoiceValue::Long(choice(ChoiceEnum::Enum { default: MODIFIERS[0], alternatives: MODIFIERS.to_vec() }))) });
    }
    // GNOME films windows 60 times a second at most, but on a faster screen an app draws sooner after a key or a click.
    let (r, f) = (|w, h| Rectangle { width: w, height: h }, |n| Fraction { num: n, denom: 1 });
    p.push(prop(SPA_FORMAT_VIDEO_size, match size {
        Some((w, h)) => Value::Rectangle(r(w, h)),
        None => Value::Choice(ChoiceValue::Rectangle(choice(ChoiceEnum::Range { default: r(1920, 1200), min: r(1, 1), max: r(16384, 16384) }))),
    }));
    p.push(prop(SPA_FORMAT_VIDEO_framerate, Value::Choice(ChoiceValue::Fraction(choice(ChoiceEnum::Range { default: f(0), min: f(0), max: f(240) })))));
    p.push(prop(SPA_FORMAT_VIDEO_maxFramerate, match size {
        Some(_) => Value::Fraction(f(*HZ)),   // of a range, GNOME takes 60
        None => Value::Fraction(f(hz)),
    }));
    Object { type_: SpaTypes::ObjectParamFormat.as_raw(), id: ParamType::EnumFormat.as_raw(), properties: p }
}

#[allow(dead_code)]
type Raw = *mut c_void;
