//! One end of the conversation. No socket, no clock: `receive` a packet, `transmit` the next one, `timeout` says when to look again.
//!
//! A packet: u64 number, then sealed (AES-256-GCM, a key for each direction): pieces one after the other, each with its kind.
//!   1 what arrived: u64 last one, u32 µs it waited, u8 n, then n times (u32 how many in a row, u32 how many missing before them)
//!   2 a lane: u8 lane, u64 offset, u16 length, bytes. Lane 0 is first and never waits, lane 1 takes what is left
//!   3 part of a picture: u32 stream, u32 number, u64 how far lane 0 has to be, u32 length, u16 part, u16 parts, u16 spares, u8 key, u16 length, bytes
//!   4 sound: u8 kind, u32 stream, u32 number, u16 length, bytes
//!   5 are you there    6 goodbye    7 nothing, to fill up the rest (see `Pace::probing`)
//! A message in a lane: u32 length, u8 kind, u32 stream, bytes, as through SSH. Kind 0 in lane 0: what follows waits until lane 1 is there (u64 offset).

use crate::{Us, pace::{Pace, Stamp}};
use reed_solomon_simd as rs;
use ring::aead::{AES_256_GCM, Aad, LessSafeKey, Nonce, UnboundKey};
use std::{collections::{BTreeMap, HashMap, VecDeque}, io::Read};

const MS: Us = 1000;
/// Fits every network and every VPN.
pub const PACKET: usize = 1200;
const ROOM: usize = PACKET - 8 - 16;
const PART: usize = 1100;
const PART_HEAD: usize = 1 + 4 + 4 + 8 + 4 + 2 + 2 + 2 + 1 + 2;
/// The largest sound packet, with the one before next to it.
pub const SOUND: usize = 540;
const WAIT: u8 = 0;

#[derive(Debug, PartialEq)]
pub enum Event {
    /// Packets go through both ways.
    Up,
    Message { kind: u8, sid: u32, body: Vec<u8> },
    Goodbye,
}

/// Parts of a line, none touching another.
#[derive(Default, Clone, Debug)]
struct Spans(BTreeMap<u64, u64>);
impl Spans {
    fn add(&mut self, mut a: u64, mut b: u64) {
        if a >= b { return; }
        if let Some((&s, &e)) = self.0.range(..=a).next_back() && e >= a { a = s; b = b.max(e); }
        while let Some((&s, &e)) = self.0.range(a..=b).next() { b = b.max(e); self.0.remove(&s); }
        self.0.insert(a, b);
    }
    fn cut(&mut self, a: u64, b: u64) {
        if a >= b { return; }
        if let Some((&s, &e)) = self.0.range(..a).next_back() && e > a { self.0.insert(s, a); if e > b { self.0.insert(b, e); } }
        while let Some((&s, &e)) = self.0.range(a..b).next() { self.0.remove(&s); if e > b { self.0.insert(b, e); } }
    }
    fn first(&self) -> Option<(u64, u64)> { self.0.first_key_value().map(|(a, b)| (*a, *b)) }
}

/// Bytes in order, until they are known to have arrived.
#[derive(Default)]
struct Out { data: VecDeque<u8>, base: u64, sent: u64, acked: Spans, lost: Spans, again: Us, step: Us }
impl Out {
    fn end(&self) -> u64 { self.base + self.data.len() as u64 }
    fn waiting(&self) -> bool { self.sent < self.end() || !self.lost.0.is_empty() }
    fn push(&mut self, kind: u8, sid: u32, parts: &[&[u8]]) {
        self.data.extend((parts.iter().map(|p| p.len()).sum::<usize>() as u32).to_le_bytes());
        self.data.push_back(kind);
        self.data.extend(sid.to_le_bytes());
        for p in parts { self.data.extend(*p); }
    }
    fn next(&mut self, most: usize) -> Option<(u64, u64)> {
        if let Some((a, b)) = self.lost.first() { let b = b.min(a + most as u64); self.lost.cut(a, b); return Some((a, b)); }
        (self.sent < self.end()).then(|| { let a = self.sent; self.sent = self.end().min(a + most as u64); (a, self.sent) })
    }
    fn arrived(&mut self, a: u64, b: u64) {
        self.lost.cut(a, b);
        self.acked.add(a.max(self.base), b);
        // `sent` may have been taken back, and then held by what was on its way (see `transmit`): never behind what has arrived.
        if let Some((_, b)) = self.acked.first().filter(|s| s.0 <= self.base) { self.sent = self.sent.max(b); }
        while let Some((a, b)) = self.acked.first().filter(|s| s.0 <= self.base) { self.acked.0.remove(&a); self.data.drain(..(b - self.base) as usize); self.base = b; }
        // A large copy is not kept for ever; what comes 60 times a second does not grow again each time.
        if self.data.is_empty() && self.data.capacity() > 1 << 20 { self.data = VecDeque::new(); }
    }
    fn gone(&mut self, a: u64, b: u64) {
        let mut s = Spans::default();
        s.add(a.max(self.base), b);
        for (&x, &y) in self.acked.0.range(..b) { s.cut(x, y); }
        for (x, y) in s.0 { self.lost.add(x, y); }
    }
    fn copy(&self, a: u64, b: u64, to: &mut Vec<u8>) {
        let (x, y) = ((a - self.base) as usize, (b - self.base) as usize);
        let (h, t) = self.data.as_slices();
        if x < h.len() { to.extend(&h[x..y.min(h.len())]); }
        if y > h.len() { to.extend(&t[x.max(h.len()) - h.len()..y - h.len()]); }
    }
}

#[derive(Default)]
struct In { next: u64, parts: BTreeMap<u64, Vec<u8>>, held: usize, ready: VecDeque<u8>, waits: Option<u64> }
impl In {
    /// Something new?
    fn take(&mut self, at: u64, d: &[u8]) -> bool {
        let end = at + d.len() as u64;
        if end <= self.next || self.held > 256 << 20 { return false; }
        if at > self.next {
            if self.parts.get(&at).is_none_or(|p| p.len() < d.len()) { self.held += d.len(); if let Some(o) = self.parts.insert(at, d.to_vec()) { self.held -= o.len(); } }
            return true;
        }
        self.ready.extend(&d[(self.next - at) as usize..]);
        self.next = end;
        while let Some(e) = self.parts.first_entry().filter(|e| *e.key() <= self.next) {
            let (at, d) = e.remove_entry();
            self.held -= d.len();
            let end = at + d.len() as u64;
            if end > self.next { self.ready.extend(&d[(self.next - at) as usize..]); self.next = end; }
        }
        true
    }
    fn message(&mut self) -> Option<(u8, u32, Vec<u8>)> {
        if self.waits.is_some() || self.ready.len() < 9 { return None; }
        let h: Vec<u8> = self.ready.iter().take(9).copied().collect();
        let n = u32::from_le_bytes(h[..4].try_into().unwrap()) as usize;
        if self.ready.len() < 9 + n { return None; }
        self.ready.drain(..9);
        // Not one byte after the other: everybody waits meanwhile, 25 ms for 32 MB.
        let mut body = vec![0; n];
        self.ready.read_exact(&mut body).unwrap();
        if self.ready.is_empty() && self.ready.capacity() > 1 << 16 { self.ready = VecDeque::new(); }
        Some((h[4], u32::from_le_bytes(h[5..].try_into().unwrap()), body))
    }
}

#[derive(Clone, Copy, PartialEq)]
enum Part { New, Away(u8), Lost, There }
/// A picture on its way out, in `k` parts and `m` spares: any `k` of them are enough. Those from `now` on only leave after `hold`:
/// what is lost is often lost several in a row, and a small picture is then gone with its spares.
struct Leaving { now: usize, hold: Us, sid: u32, no: u32, key: bool, after: u64, len: u32, size: usize, k: usize, m: usize, parts: Vec<u8>, state: Vec<Part>, there: usize, away: usize, next: usize, lost: usize }
impl Leaving {
    fn unsent(&self) -> usize { self.now.saturating_sub(self.next) * self.size }
    /// The next part to send: one that is missing over there, else a new one.
    fn pick(&self, now: Us) -> Option<usize> {
        if self.lost > 0 && self.there + self.away < self.k { return self.state.iter().position(|s| *s == Part::Lost); }
        (self.next < self.now || self.next < self.k + self.m && now >= self.hold).then_some(self.next)
    }
}
/// A picture on its way in.
struct Coming { key: bool, after: u64, len: usize, size: usize, k: usize, m: usize, parts: Vec<u8>, has: Vec<bool>, spares: Vec<(usize, Vec<u8>)>, got: usize, whole: Option<Vec<u8>> }

enum What { Lane(u8, u64, u64), Part(u32, u32, u16) }
struct Sent { stamp: Stamp, size: usize, what: Vec<What> }

#[derive(Default, Clone, Copy, Debug)]
pub struct Counts { pub sent: u64, pub received: u64, pub lost: u64, pub repaired: u64, pub resent: u64, pub bytes_out: u64, pub bytes_in: u64 }

pub struct Core {
    seal: LessSafeKey,
    open: LessSafeKey,
    pub pace: Pace,
    pub counts: Counts,
    pub events: VecDeque<Event>,
    number: u64,
    // what arrived
    seen: Vec<(u64, u64)>, // numbers, from and to (not included), oldest first
    floor: u64,
    last_at: Us, news: u32, answer_at: Option<Us>,
    pub heard: Us,
    /// The last packet received left after all the others.
    pub newest: bool,
    up: bool, over: bool,
    lanes_in: [In; 2],
    coming: HashMap<u32, (u32, BTreeMap<u32, Coming>)>, // stream -> next picture expected
    sounds: HashMap<u8, u32>,
    // what leaves
    lanes: [Out; 2],
    presses: VecDeque<u64>, // in the first lane, where the kind of each stands
    leaving: VecDeque<Leaving>,
    numbers: HashMap<u32, u32>,
    sound: VecDeque<(Us, u8, u32, u32, Vec<u8>)>, sound_before: Option<(u8, u32, u32, Vec<u8>)>, sound_no: u32,
    sent: VecDeque<Option<Sent>>, sent_from: u64,
    answered: Option<(u64, Us)>, // the last one that arrived over there, and when it left
    asked: Us, // last packet that needs an answer
    tries: u32,
    spare_probe: u32,
    spoke: Us,
    share: u32,
    goodbye: u32,
}

fn key(k: &[u8; 32]) -> LessSafeKey { LessSafeKey::new(UnboundKey::new(&AES_256_GCM, k).unwrap()) }
fn nonce(n: u64) -> Nonce { let mut b = [0; 12]; b[..8].copy_from_slice(&n.to_le_bytes()); Nonce::assume_unique_for_key(b) }

impl Core {
    /// `keys`: 64 random bytes both ends got through SSH. `first`: the end that speaks first (the Mac).
    pub fn new(keys: &[u8; 64], first: bool, now: Us) -> Core {
        let (a, b): (&[u8; 32], &[u8; 32]) = (keys[..32].try_into().unwrap(), keys[32..].try_into().unwrap());
        let (s, o) = if first { (a, b) } else { (b, a) };
        Core { seal: key(s), open: key(o), pace: Pace::new(first), counts: Counts::default(), events: VecDeque::new(), number: 0, seen: vec![], floor: 0, last_at: 0, news: 0, answer_at: None, heard: now, newest: false, up: false, over: false,
            lanes_in: Default::default(), coming: HashMap::new(), sounds: HashMap::new(), lanes: Default::default(), presses: VecDeque::new(), leaving: VecDeque::new(), numbers: HashMap::new(), sound: VecDeque::new(), sound_before: None, sound_no: 0,
            sent: VecDeque::new(), sent_from: 0, answered: None, asked: 0, tries: 0, spare_probe: if first { 1 } else { 0 }, spoke: 0, share: 0, goodbye: 0 }
    }
    pub fn is_up(&self) -> bool { self.up }
    /// The bytes of the lanes: on their way out, then in.
    #[cfg(test)]
    pub fn rings(&self) -> [&VecDeque<u8>; 4] { let ([a, b], [c, d]) = (&self.lanes, &self.lanes_in); [&a.data, &b.data, &c.ready, &d.ready] }

    // ---------------------------------------------------------------- to send

    /// In order, ahead of everything else.
    pub fn say(&mut self, kind: u8, sid: u32, parts: &[&[u8]]) { let l = &mut self.lanes[0]; if !l.waiting() && l.data.is_empty() { l.step = 0; } l.push(kind, sid, parts); }
    /// The same, for what a hand does.
    pub fn press(&mut self, kind: u8, sid: u32, parts: &[&[u8]]) { let l = &self.lanes[0]; self.presses.retain(|p| *p >= l.base); self.presses.push_back(l.end() + 4); self.say(kind, sid, parts); }
    /// What a hand did and nobody has confirmed becomes messages that mean nothing (a `WAIT` without its 8 bytes). If one has arrived after all, what is sent again of it is not looked at.
    pub fn forget(&mut self) { let l = &mut self.lanes[0]; for p in self.presses.drain(..) { if p >= l.base { l.data[(p - l.base) as usize] = 0; } } }
    /// In order among themselves, with what is left of the network.
    pub fn say_later(&mut self, kind: u8, sid: u32, parts: &[&[u8]]) { self.lanes[1].push(kind, sid, parts); }
    pub fn later_pending(&self) -> bool { !self.lanes[1].data.is_empty() }
    /// What is said from now on only arrives after everything that was left for later.
    pub fn after_all(&mut self) { if self.later_pending() { let end = self.lanes[1].end(); self.lanes[0].push(WAIT, 0, &[&end.to_le_bytes()]); } }

    /// The next picture of a stream.
    pub fn show(&mut self, now: Us, sid: u32, key: bool, body: &[&[u8]]) {
        let no = { let n = self.numbers.entry(sid).or_insert(0); let v = *n; *n += 1; v };
        if key { self.leaving.retain(|l| l.sid != sid); }   // it does not need those before
        let len: usize = body.iter().map(|b| b.len()).sum();
        let k = len.div_ceil(PART).max(1);
        let size = (len.div_ceil(k).max(2) + 1) & !1;
        let at_once = self.spares(k).min(65000 - k.min(65000));
        let m = at_once + if at_once > 0 && k <= 4 && ((k * size) as f64) < self.pace.rate() * 5000. { k } else { 0 };
        let mut parts = Vec::with_capacity((k + m) * size);
        for b in body { parts.extend(*b); }
        parts.resize(k * size, 0);
        if m > 0 {
            if k == 1 { for _ in 0..m { parts.extend_from_within(..size); } }
            else if let Ok(spares) = rs::encode(k, m, parts.chunks_exact(size)) { for s in spares { parts.extend(s); } }
        }
        let m = parts.len() / size - k;
        let hold = now + (self.pace.srtt / 8).clamp(9 * MS, 16 * MS);
        self.leaving.push_back(Leaving { now: k + at_once.min(m), hold, sid, no, key, after: self.lanes[0].end(), len: len as u32, size, k, m, parts, state: vec![Part::New; k + m], there: 0, away: 0, next: 0, lost: 0 });
    }
    /// How many spare parts. Next door a lost one is there again before anybody notices; far away it costs a round trip.
    fn spares(&self, k: usize) -> usize {
        let (p, near) = (self.pace.loss(), self.pace.min_rtt() < 12 * MS);
        if near && p < 0.003 { return 0; }
        let p = p.max(if near { 0. } else { 0.002 }) * 1.3;
        let e = k as f64 * p;
        ((e + 2.2 * e.sqrt()).ceil() as usize).clamp(1, k.div_ceil(2) + 1)
    }
    /// Nobody looks at that stream any more.
    pub fn hide(&mut self, sid: u32) { self.leaving.retain(|l| l.sid != sid); }
    /// Bytes of pictures that have not left yet.
    pub fn unsent(&self) -> usize { self.leaving.iter().map(Leaving::unsent).sum() }

    /// Sound: lost rather than late. At most `SOUND` bytes.
    pub fn play(&mut self, now: Us, kind: u8, sid: u32, body: Vec<u8>) { self.sound_no += 1; self.sound.push_back((now, kind, sid, self.sound_no, body)); }

    pub fn goodbye(&mut self) { self.goodbye = 3; }

    fn urgent(&self) -> bool { self.lanes[0].waiting() || !self.sound.is_empty() }

    /// The next packet, if one may leave now.
    pub fn transmit(&mut self, now: Us) -> Option<Vec<u8>> {
        self.find_lost(now);
        let mut p = Vec::with_capacity(PACKET);
        p.extend(self.number.to_le_bytes());
        let mut what = vec![];
        if self.goodbye > 0 { self.goodbye -= 1; p.push(6); return Some(self.finish(p, now, what, false)); }
        if self.over { return None; }

        let probe = self.probe(now);
        let due = self.answer_at.is_some_and(|t| t <= now);
        let paced = self.pace.open(now) || probe;
        let pictures = self.leaving.iter().any(|l| l.pick(now).is_some());
        let echo = self.echo(now);
        if self.answer_at.is_some() && (due || echo || self.urgent() || paced && (pictures || self.lanes[1].waiting()) || self.spare_probe > 0) { self.write_answer(&mut p, now); }
        let head = p.len();

        // Keys, mouse, lists. What has not been answered yet comes along again while it is short: a lost packet is then never noticed.
        if self.lanes[0].waiting() || echo {
            let l = &mut self.lanes[0];
            let fresh = l.end() - l.sent;
            if l.sent > l.base && l.end() - l.base <= 500 && fresh > 0 && fresh < 200 || echo && l.end() - l.base <= 1000 { l.lost.0.clear(); l.sent = l.base; }
            // Nobody answers: a key tells the other end that the line is back, however much was on its way.
            let room = self.pace.inflight < 4 << 20 || self.tries > 0 && fresh < 1000;
            while l.waiting() && p.len() + 12 + 32 < 8 + ROOM && room {
                let Some((a, b)) = l.next(8 + ROOM - p.len() - 12) else { break };
                Self::write_lane(l, 0, a, b, &mut p);
                what.push(What::Lane(0, a, b));
            }
            if p.len() > head { l.step = if l.step == 0 { 9 * MS } else { (l.step * 5 / 2).min(150 * MS) }; l.again = now + l.step; }
        }
        while let Some((t, ..)) = self.sound.front() {
            if *t + 250 * MS < now { self.sound.pop_front(); continue; }
            let need: usize = self.sound.front().map_or(0, |s| s.4.len() + 12) + if self.lossy() { self.sound_before.as_ref().map_or(0, |b| b.3.len() + 12) } else { 0 };
            if p.len() + need > 8 + ROOM { break; }
            let (_, kind, sid, no, d) = self.sound.pop_front().unwrap();
            if self.lossy() && let Some((k, s, n, b)) = &self.sound_before { Self::write_sound(*k, *s, *n, b, &mut p); }
            Self::write_sound(kind, sid, no, &d, &mut p);
            self.sound_before = Some((kind, sid, no, d));
        }
        if paced {
            self.share = self.share.wrapping_add(1);
            // What is left for later still gets something while pictures keep coming.
            if self.share % 10 == 0 && self.lanes[1].waiting() { self.write_later(&mut p, &mut what); }
            // The picture that has the least left goes first: a key pressed in one window does not wait for the film in another. In order within a stream.
            loop {
                let mut best: Option<(usize, usize, usize)> = None;
                let mut before: Vec<u32> = vec![];
                for (i, l) in self.leaving.iter().enumerate() {
                    let Some(n) = l.pick(now) else { continue };
                    if n >= l.next && n < l.now && before.contains(&l.sid) { continue; }
                    before.push(l.sid);
                    let left = if n < l.next { 0 } else if n >= l.now { usize::MAX } else { l.unsent() };
                    if best.is_none_or(|b| left < b.0) { best = Some((left, i, n)); }
                }
                let Some((_, i, n)) = best else { break };
                let l = &mut self.leaving[i];
                if p.len() + PART_HEAD + l.size > 8 + ROOM { break; }
                p.push(3);
                p.extend(l.sid.to_le_bytes()); p.extend(l.no.to_le_bytes()); p.extend(l.after.to_le_bytes()); p.extend(l.len.to_le_bytes());
                for v in [n, l.k, l.m] { p.extend((v as u16).to_le_bytes()); }
                p.push(l.key as u8);
                p.extend((l.size as u16).to_le_bytes());
                p.extend(&l.parts[n * l.size..(n + 1) * l.size]);
                if l.state[n] == Part::Lost { l.lost -= 1; self.counts.resent += 1; }
                l.state[n] = Part::Away(1);
                l.away += 1;
                l.next = l.next.max(n + 1);
                what.push(What::Part(l.sid, l.no, n as u16));
            }
            if self.lanes[1].waiting() { self.write_later(&mut p, &mut what); }
        }
        if probe && what.is_empty() { self.again(&mut p, &mut what); }
        if self.spare_probe > 0 && what.is_empty() { self.spare_probe -= 1; p.push(5); }
        if pictures && !paced { self.pace.busy(); }
        let probing = self.up && self.pace.probing(now);
        if probing && what.is_empty() && p.len() <= head {
            if paced { if due && p.len() == 8 { self.write_answer(&mut p, now); } p.push(7); p.resize(8 + ROOM, 0); return Some(self.finish(p, now, what, true)); }
        } else if p.len() == 8 && !probing {
            if !self.over && !pictures && !self.lanes[1].waiting() { self.pace.idle(); }
        }
        if p.len() == 8 {
            if due { self.write_answer(&mut p, now); }
            if p.len() == 8 {
                if self.up && now.saturating_sub(self.spoke) >= 1000 * MS { p.push(5); return Some(self.finish(p, now, what, true)); }
                return None;
            }
        }
        let asks = !what.is_empty() || p.len() > head;
        Some(self.finish(p, now, what, asks))
    }

    fn lossy(&self) -> bool { self.pace.loss() > 0.002 || self.pace.min_rtt() > 20 * MS }
    fn write_sound(kind: u8, sid: u32, no: u32, d: &[u8], p: &mut Vec<u8>) { p.push(4); p.push(kind); p.extend(sid.to_le_bytes()); p.extend(no.to_le_bytes()); p.extend((d.len() as u16).to_le_bytes()); p.extend(d); }
    fn write_lane(l: &Out, n: u8, a: u64, b: u64, p: &mut Vec<u8>) { p.push(2); p.push(n); p.extend(a.to_le_bytes()); p.extend(((b - a) as u16).to_le_bytes()); l.copy(a, b, p); }
    fn write_later(&mut self, p: &mut Vec<u8>, what: &mut Vec<What>) {
        let l = &mut self.lanes[1];
        while l.waiting() && p.len() + 12 + 32 < 8 + ROOM {
            let Some((a, b)) = l.next(8 + ROOM - p.len() - 12) else { break };
            Self::write_lane(l, 1, a, b, p);
            what.push(What::Lane(1, a, b));
        }
    }
    fn write_answer(&mut self, p: &mut Vec<u8>, now: Us) {
        let Some(&(_, top)) = self.seen.last() else { return };
        p.push(1);
        p.extend((top - 1).to_le_bytes());
        p.extend((now.saturating_sub(self.last_at).min(u32::MAX as u64) as u32).to_le_bytes());
        let r: Vec<_> = self.seen.iter().rev().take(20).collect();
        p.push(r.len() as u8);
        let mut before = top;
        for (a, b) in r { p.extend(((b - a) as u32).to_le_bytes()); p.extend(((before - b) as u32).to_le_bytes()); before = *a; }
        (self.answer_at, self.news) = (None, 0);
    }

    fn finish(&mut self, mut p: Vec<u8>, now: Us, what: Vec<What>, asks: bool) -> Vec<u8> {
        let head: [u8; 8] = p[..8].try_into().unwrap();
        let tag = self.seal.seal_in_place_separate_tag(nonce(self.number), Aad::from(head), &mut p[8..]).unwrap();
        p.extend(tag.as_ref());
        if self.sent.is_empty() { self.sent_from = self.number; }
        self.sent.push_back(asks.then(|| Sent { stamp: self.pace.sent(now, p.len()), size: p.len(), what }));
        while self.sent.front().is_some_and(|s| s.is_none()) { self.sent.pop_front(); self.sent_from += 1; }
        if asks { self.asked = now; }
        self.number += 1;
        self.spoke = now;
        self.counts.sent += 1;
        self.counts.bytes_out += p.len() as u64;
        p
    }

    // ---------------------------------------------------------------- what came of it

    /// Far away, the last thing said is said again before anybody can know that it was lost.
    fn echo(&self, now: Us) -> bool { let l = &self.lanes[0]; self.up && !l.data.is_empty() && !l.waiting() && l.end() - l.base <= 1000 && self.lossy() && l.step > 0 && l.step < self.pace.srtt && l.again <= now }

    fn probe_at(&self) -> Option<Us> { self.sent.iter().any(Option::is_some).then(|| self.asked + (self.pace.patience() << self.tries.saturating_sub(1).min(5)).min(1500 * MS)) }
    /// No answer for too long.
    fn probe(&mut self, now: Us) -> bool {
        if self.probe_at().is_none_or(|t| t > now) { return false; }
        self.tries += 1;
        true
    }
    /// The oldest thing that nobody has confirmed, once more.
    fn again(&mut self, p: &mut Vec<u8>, what: &mut Vec<What>) {
        let l = &self.lanes[0];
        if l.sent > l.base {
            let b = l.sent.min(l.base + (8 + ROOM - p.len() - 12) as u64);
            Self::write_lane(l, 0, l.base, b, p);
            return what.push(What::Lane(0, l.base, b));
        }
        if let Some(l) = self.leaving.iter_mut().find(|l| l.there < l.k) && let Some(n) = l.state.iter().rposition(|s| matches!(s, Part::Away(_))) && p.len() + PART_HEAD + l.size <= 8 + ROOM {
            // The same part twice on its way; either counts.
            let c = match l.state[n] { Part::Away(c) => c, _ => 0 };
            l.state[n] = Part::Away(c.saturating_add(1));
            p.push(3);
            p.extend(l.sid.to_le_bytes()); p.extend(l.no.to_le_bytes()); p.extend(l.after.to_le_bytes()); p.extend(l.len.to_le_bytes());
            for v in [n, l.k, l.m] { p.extend((v as u16).to_le_bytes()); }
            p.push(l.key as u8);
            p.extend((l.size as u16).to_le_bytes());
            p.extend(&l.parts[n * l.size..(n + 1) * l.size]);
            self.counts.resent += 1;
            return what.push(What::Part(l.sid, l.no, n as u16));
        }
        p.push(5);
    }

    fn find_lost(&mut self, now: Us) {
        // Three later ones have arrived, or it is older than the others by more than a round trip.
        let Some(top) = self.answered else { return };
        let late = self.pace.srtt * 9 / 8 + 2 * MS;
        let mut out = vec![];
        for (i, s) in self.sent.iter_mut().enumerate() {
            let n = self.sent_from + i as u64;
            if n >= top.0 { break; }
            if s.as_ref().is_some_and(|s| top.0 - n >= 3 && top.1 >= s.stamp.at || now.saturating_sub(s.stamp.at) > late) { out.push(s.take().unwrap()); }
        }
        for s in out {
            self.pace.gone(s.size);
            self.counts.lost += 1;
            for w in s.what { self.missing(w); }
        }
        while self.sent.front().is_some_and(|s| s.is_none()) { self.sent.pop_front(); self.sent_from += 1; }
    }
    fn lost_at(&self) -> Option<Us> {
        let top = self.answered?;
        let late = self.pace.srtt * 9 / 8 + 2 * MS;
        self.sent.iter().enumerate().take_while(|(i, _)| self.sent_from + (*i as u64) < top.0).find_map(|(_, s)| s.as_ref().map(|s| s.stamp.at + late + 1))
    }
    fn missing(&mut self, w: What) {
        match w {
            What::Lane(n, a, b) => self.lanes[n as usize].gone(a, b),
            What::Part(sid, no, i) => if let Some(l) = self.leaving.iter_mut().find(|l| l.sid == sid && l.no == no) {
                match l.state[i as usize] { Part::Away(c) if c > 1 => l.state[i as usize] = Part::Away(c - 1), Part::Away(_) => { l.state[i as usize] = Part::Lost; l.away -= 1; l.lost += 1; } _ => {} }
            }
        }
    }
    fn there(&mut self, w: What) {
        match w {
            What::Lane(n, a, b) => self.lanes[n as usize].arrived(a, b),
            What::Part(sid, no, i) => if let Some(at) = self.leaving.iter().position(|l| l.sid == sid && l.no == no) {
                let l = &mut self.leaving[at];
                match l.state[i as usize] { Part::Away(_) => l.away -= 1, Part::Lost => l.lost -= 1, _ => return }
                l.state[i as usize] = Part::There;
                l.there += 1;
                if l.there >= l.k { self.leaving.remove(at); }
            }
        }
    }

    /// When to call `transmit` again if nothing happens before.
    pub fn timeout(&mut self, now: Us) -> Us {
        if self.over { return now + 1000 * MS; }
        // Before the first answer nothing is said on a beat: what is tried again has its own time below.
        let mut t = 1000 * MS + if self.up { self.spoke } else { now };
        if let Some(a) = self.answer_at { t = t.min(a); }
        if let Some(a) = self.probe_at() { t = t.min(a); }
        if let Some(a) = self.lost_at() { t = t.min(a); }
        let l = &self.lanes[0];
        if self.up && !l.data.is_empty() && !l.waiting() && l.end() - l.base <= 1000 && l.step > 0 && l.step < self.pace.srtt && self.lossy() { t = t.min(l.again); }
        if (self.lanes[1].waiting() || self.leaving.iter().any(|l| l.pick(now).is_some()) || self.up && self.pace.probing(now)) && let Some(a) = self.pace.next(now) { t = t.min(a); }
        if let Some(a) = self.leaving.iter().filter(|l| l.next == l.now && l.next < l.k + l.m && l.hold > now).map(|l| l.hold).min() { t = t.min(a); }
        t.max(now)
    }

    // ---------------------------------------------------------------- received

    /// false: not from the other end, or seen already.
    pub fn receive(&mut self, now: Us, d: &mut [u8]) -> bool {
        if d.len() < 8 + 16 { return false; }
        let (head, body) = d.split_at_mut(8);
        let head: [u8; 8] = (*head).try_into().unwrap();
        let n = u64::from_le_bytes(head);
        if n < self.floor || self.seen.iter().rev().any(|r| r.0 <= n && n < r.1) { return false; }
        let Ok(body) = self.open.open_in_place(nonce(n), Aad::from(head), body) else { return false };
        let body = &*body;
        self.counts.received += 1;
        if self.counts.received == 1 { self.spare_probe = 1; }   // does it hear us as well?
        self.counts.bytes_in += (body.len() + 24) as u64;
        let silence = now.saturating_sub(self.heard);
        self.heard = now;
        // In its place among those that arrived.
        let i = self.seen.partition_point(|r| r.0 <= n);
        let newest = i == self.seen.len();
        self.newest = newest;
        if newest { self.last_at = now; }
        let gap = newest && self.seen.last().is_some_and(|r| r.1 < n);
        let (left, right) = (i > 0 && self.seen[i - 1].1 == n, i < self.seen.len() && self.seen[i].0 == n + 1);
        match (left, right) {
            (true, true) => { self.seen[i - 1].1 = self.seen[i].1; self.seen.remove(i); }
            (true, false) => self.seen[i - 1].1 = n + 1,
            (false, true) => self.seen[i].0 = n,
            _ => self.seen.insert(i, (n, n + 1)),
        }
        if self.seen.len() > 64 { self.floor = self.seen.remove(0).1; }

        let (mut f, mut asks, mut soon) = (Reader(body), false, gap || !newest);
        while let Some(kind) = f.u8() {
            let ok = match kind {
                1 => self.on_answer(now, &mut f),
                2 => { asks = true; (|| {
                    let (lane, at, n) = (f.u8()?, f.u64()?, f.u16()? as usize);
                    let d = f.bytes(n)?;
                    let l = self.lanes_in.get_mut(lane as usize)?;
                    if l.take(at, d) { soon |= lane == 0; self.deliver(); }
                    Some(())
                })() }
                3 => { asks = true; let done = self.on_part(&mut f); soon |= done == Some(true); done.map(|_| ()) }
                4 => (|| {
                    let (kind, sid, no, n) = (f.u8()?, f.u32()?, f.u32()?, f.u16()? as usize);
                    let d = f.bytes(n)?;
                    let last = self.sounds.entry(kind).or_insert(0);
                    if no > *last { *last = no; self.events.push_back(Event::Message { kind, sid, body: d.to_vec() }); }
                    asks = true;
                    Some(())
                })(),
                5 => { (asks, soon) = (true, true); Some(()) }
                7 => { asks = true; None }
                6 => { if !self.over { self.over = true; self.events.push_back(Event::Goodbye); } Some(()) }
                _ => None,
            };
            if ok.is_none() { break; }
        }
        // It is heard again: what was lost meanwhile goes once more at once, not when the timer rings, and the tries after that one do not wait long
        // either. Not all from the start: if only the way there is dead, every word heard would bring a handful.
        if self.tries > 0 && silence > self.pace.patience() { (self.tries, self.asked) = (self.tries.min(2), 0); }
        if asks {
            self.news += 1;
            // At once when it matters; else a few at a time.
            let t = if soon || self.news >= 10 { now } else { now + 2 * MS };
            self.answer_at = Some(self.answer_at.map_or(t, |a| a.min(t)));
        }
        true
    }

    fn on_answer(&mut self, now: Us, f: &mut Reader) -> Option<()> {
        let (last, waited, n) = (f.u64()?, f.u32()? as Us, f.u8()?);
        if last >= self.number { return None; }
        let (mut end, mut newest, mut got) = (last + 1, None::<(u64, Stamp)>, vec![]);
        for _ in 0..n {
            let (count, gap) = (f.u32()? as u64, f.u32()? as u64);
            let to = end.checked_sub(gap)?;
            let from = to.checked_sub(count)?;
            for i in from.max(self.sent_from)..to.min(self.sent_from + self.sent.len() as u64) {
                if let Some(s) = self.sent[(i - self.sent_from) as usize].take() {
                    self.pace.acked(s.size);
                    if newest.is_none_or(|n| n.0 < i) { newest = Some((i, s.stamp)); }
                    got.extend(s.what);
                }
            }
            end = from;
        }
        if let Some((n, stamp)) = newest {
            self.pace.answer(now, stamp, if n == last { waited } else { 0 });
            self.tries = 0;
            if self.answered.is_none_or(|a| a.0 < n) { self.answered = Some((n, stamp.at)); }
            if !self.up { self.up = true; self.events.push_back(Event::Up); }
        }
        for w in got { self.there(w); }
        while self.sent.front().is_some_and(|s| s.is_none()) { self.sent.pop_front(); self.sent_from += 1; }
        self.find_lost(now);
        Some(())
    }

    /// Some(true): that picture is whole.
    fn on_part(&mut self, f: &mut Reader) -> Option<bool> {
        let (sid, no, after, len) = (f.u32()?, f.u32()?, f.u64()?, f.u32()? as usize);
        let (i, k, m, key, size) = (f.u16()? as usize, f.u16()? as usize, f.u16()? as usize, f.u8()? != 0, f.u16()? as usize);
        let d = f.bytes(size)?;
        if k == 0 || i >= k + m || len > k * size || size == 0 { return None; }
        let (next, all) = self.coming.entry(sid).or_insert((0, BTreeMap::new()));
        if no < *next || all.len() > 600 { return Some(false); }
        let c = all.entry(no).or_insert_with(|| Coming { key, after, len, size, k, m, parts: vec![0; k * size], has: vec![false; k], spares: vec![], got: 0, whole: None });
        if c.whole.is_some() || (c.k, c.m, c.size, c.len) != (k, m, size, len) { return Some(false); }
        if i < k { if c.has[i] { return Some(false); } c.has[i] = true; c.parts[i * size..(i + 1) * size].copy_from_slice(d); }
        else { if c.spares.iter().any(|s| s.0 == i - k) { return Some(false); } c.spares.push((i - k, d.to_vec())); }
        c.got += 1;
        if c.got < k { return Some(false); }
        if !c.spares.is_empty() && c.has.iter().any(|h| !h) {
            self.counts.repaired += 1;
            if k == 1 { let s = c.spares[0].1.clone(); c.parts.copy_from_slice(&s); }
            else {
                let have = c.has.iter().enumerate().filter(|h| *h.1).map(|(i, _)| (i, &c.parts[i * size..(i + 1) * size]));
                let Ok(back) = rs::decode(k, m, have, c.spares.iter().map(|(i, s)| (*i, s))) else { return Some(false) };
                for (i, s) in back { c.parts[i * size..(i + 1) * size].copy_from_slice(&s); }
            }
        }
        let mut whole = std::mem::take(&mut c.parts);
        whole.truncate(len);
        c.whole = Some(whole);
        c.spares = vec![];
        self.deliver();
        Some(true)
    }

    /// Everything whose turn has come.
    fn deliver(&mut self) {
        while let Some((kind, sid, body)) = self.lanes_in[1].message() { self.events.push_back(Event::Message { kind, sid, body }); }
        loop {
            let there = self.lanes_in[1].next;
            let l = &mut self.lanes_in[0];
            if l.waits.is_some_and(|w| w <= there) { l.waits = None; }
            let Some((kind, sid, body)) = l.message() else { break };
            if kind == WAIT { l.waits = body.try_into().ok().map(u64::from_le_bytes); } else { self.events.push_back(Event::Message { kind, sid, body }); }
        }
        // How far lane 0 has been handed over, not only received.
        let told = self.lanes_in[0].next - self.lanes_in[0].ready.len() as u64;
        for (sid, (next, all)) in &mut self.coming {
            loop {
                // The next one, or a later one that stands alone.
                let Some(no) = all.iter().rev().find(|(_, c)| c.key && c.whole.is_some()).map(|(n, _)| *n).or_else(|| all.get(next).is_some_and(|c| c.whole.is_some()).then_some(*next)) else { break };
                if all[&no].after > told { break; }
                let c = all.remove(&no).unwrap();
                *next = no + 1;
                all.retain(|n, _| *n > no);
                self.events.push_back(Event::Message { kind: b'V', sid: *sid, body: c.whole.unwrap() });
            }
        }
    }
}

struct Reader<'a>(&'a [u8]);
macro_rules! number { ($($n:ident)*) => { $( fn $n(&mut self) -> Option<$n> { let (a, b) = self.0.split_first_chunk()?; self.0 = b; Some($n::from_le_bytes(*a)) } )* } }
impl<'a> Reader<'a> {
    number!(u8 u16 u32 u64);
    fn bytes(&mut self, n: usize) -> Option<&'a [u8]> { if self.0.len() < n { return None; } let (a, b) = self.0.split_at(n); self.0 = b; Some(a) }
}
