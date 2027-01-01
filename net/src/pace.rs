//! How fast to send. What the network lets through is measured on what arrives (as BBR does); a queue somewhere on the way is seen
//! in the round trips that never get short any more; one that stays although less is sent is not ours. A single lost or late packet says nothing: radios do that all the time, and the
//! one of a Mac with AirDrop on is away for 93 ms every 524 ms.

use crate::Us;
use std::collections::VecDeque;

const MS: Us = 1000;
/// Longest silence of a radio that is not a traffic jam.
const DEAF: Us = 110 * MS;
/// Packets that may leave at once.
const BURST: f64 = 12_000.;

/// What a packet knew when it left, to tell the speed once it has arrived.
#[derive(Clone, Copy, Default)]
pub struct Stamp { pub at: Us, delivered: u64, delivered_at: Us, first: Us, limited: bool }

pub struct Pace {
    /// Bytes per microsecond (1 = 8 Mbit/s).
    best: VecDeque<(u64, f64)>, // rounds, speeds
    round: u64, round_ends: u64,
    pub delivered: u64, delivered_at: Us, first: Us,
    limited_until: u64, // what leaves before that many bytes have arrived does not show how fast the network is: there was nothing more to send
    pub inflight: usize,
    pub srtt: Us, var: Us,
    least: VecDeque<(Us, Us)>,  // when, round trip: the shortest of the last seconds
    lately: VecDeque<(Us, Us)>,
    starting: bool, plateau: (f64, u32), first_rate: f64, window: f64,
    gain: f64,
    tokens: f64, tokens_at: Us,
    backlog: bool,
    arrived: f64, lost: f64, // forgotten little by little
    round_lost: (u32, u32),
    /// Waiting that does not come from us (a network that trembles, somebody else's download), and when it was measured.
    calm: (f64, Us),
    jam: Option<Jam>,
    /// Pictures would be finer at that speed, said when.
    wish: (f64, Us),
    probe: Option<Probe>, next_probe: Us, probe_wait: Us,
    keys: bool,
    /// The start went on although the round trips had grown; they are longer than they should be right now.
    kept: bool, full: bool,
}
/// Pictures that fit the speed we believe in never show that there is more. While finer ones are wished for, a round trip is filled up now and then.
#[derive(Clone, Copy)]
struct Probe { rate: f64, before: f64, until: Us, judged: Us }
/// The longest queue since it began and when that was, the speed before.
#[derive(Clone, Copy)]
struct Jam { most: Us, at: Us, rounds: u32, rate: f64 }

impl Default for Pace {
    fn default() -> Pace {
        Pace { best: VecDeque::new(), round: 0, round_ends: 0, delivered: 0, delivered_at: 0, first: 0, limited_until: 0, inflight: 0, srtt: 0, var: 0, least: VecDeque::new(), lately: VecDeque::new(),
            starting: true, plateau: (0., 0), first_rate: 3., window: 128e3, gain: 2., tokens: BURST, tokens_at: 0, backlog: false, arrived: 0., lost: 0., round_lost: (0, 0), calm: (0., 0), jam: None, wish: (0., 0), probe: None, next_probe: 0, probe_wait: 0, keys: false, kept: false, full: false }
    }
}

impl Pace {
    /// `keys`: this end sends keys and answers, no pictures (the Mac).
    pub fn new(keys: bool) -> Pace { Pace { keys, ..Pace::default() } }
    /// What was known of this network the last time.
    pub fn hint(&mut self, rate: f64) { if rate > 0. { self.first_rate = (rate * 0.7).clamp(0.2, 60.); self.window = (self.first_rate * 60e3).clamp(48e3, 4e6); } }

    pub fn min_rtt(&self) -> Us { self.least.iter().map(|l| l.1).min().unwrap_or(if self.srtt > 0 { self.srtt } else { 100 * MS }) }
    pub fn waiting(&self) -> Us { self.lately.iter().map(|l| l.1).min().map_or(0, |r| r.saturating_sub(self.min_rtt())) }
    /// What waits in queues on the way because of us.
    pub fn queue(&self) -> Us { self.waiting().saturating_sub(self.calm.0 as Us) }
    fn measured(&self) -> f64 { self.best.iter().map(|b| b.1).fold(0., f64::max) }
    /// Bytes per microsecond the network is believed to take.
    pub fn rate(&self) -> f64 { if self.starting { self.measured().max(self.first_rate) } else { self.measured().max(0.02) } }
    /// Bytes per microsecond that may go into pictures: the queue on the way empties meanwhile, and there is room for the rest.
    pub fn budget(&self) -> f64 { self.rate() * 0.8 * (1. - (self.queue().saturating_sub(4 * MS)) as f64 / 80_000.).clamp(0.3, 1.) }
    pub fn sure(&self) -> bool { !self.starting }
    /// Part of the packets that do not arrive.
    pub fn loss(&self) -> f64 { self.lost / (self.lost + self.arrived).max(200.) }

    fn window(&self) -> usize {
        if self.starting { return self.window as usize; }
        ((self.rate() * (2 * self.min_rtt() + DEAF) as f64) as usize).max(24_000)
    }
    /// Bytes per microsecond that leave.
    fn speed(&self, now: Us) -> f64 { match self.probe { Some(p) if now < p.until => p.rate, _ => self.rate() * if self.starting { 2. } else { self.gain } } }
    /// Bytes per microsecond that would be of use.
    pub fn want(&mut self, now: Us, rate: f64) { self.wish = (rate.min(15.), now); }
    /// Is there room for more than what is sent? true: fill up what leaves.
    pub fn probing(&mut self, now: Us) -> bool {
        let m = self.measured();
        if let Some(p) = self.probe {
            if now < p.until { return true; }
            if now < p.judged { return false; }
            self.probe = None;
            if m > p.before * 1.15 { (self.probe_wait, self.next_probe) = (0, now); } else {
                self.probe_wait = (self.probe_wait * 2).clamp(4_000 * MS, 60_000 * MS);
                self.next_probe = now + self.probe_wait;
                self.starting = false;
            }
        }
        if m <= 0. || self.starting && self.delivered < 300_000 || self.jam.is_some() || now < self.next_probe || self.wish.1 + 300 * MS < now || self.wish.0 < m * 1.05 { return false; }
        let until = now + (self.min_rtt() * 5 / 4).max(15 * MS);
        self.probe = Some(Probe { rate: (2. * m).min(self.wish.0 * 1.2), before: m, until, judged: until + self.srtt + 30 * MS });
        true
    }
    fn refill(&mut self, now: Us) {
        let r = self.speed(now);
        self.tokens = (self.tokens + (now - self.tokens_at.min(now)) as f64 * r).min(BURST.max(r * 1500.));
        self.tokens_at = now;
    }
    /// May a packet that can wait leave now?
    pub fn open(&mut self, now: Us) -> bool { self.refill(now); self.tokens > 0. && self.inflight < self.window() }
    /// When to ask again. None: only once something has arrived.
    pub fn next(&self, now: Us) -> Option<Us> {
        if self.inflight >= self.window() { return None; }
        let r = self.speed(now);
        Some(now + if self.tokens > 0. { 0 } else { (-self.tokens / r) as Us + 1 })
    }

    pub fn sent(&mut self, now: Us, bytes: usize) -> Stamp {
        if self.inflight == 0 { (self.first, self.delivered_at) = (now, now); }
        self.inflight += bytes;
        self.refill(now);
        self.tokens = (self.tokens - bytes as f64).max(-BURST);   // the sound never waits: what it takes too much is not held against the pictures for minutes
        Stamp { at: now, delivered: self.delivered, delivered_at: self.delivered_at, first: self.first, limited: self.limited_until > self.delivered }
    }
    /// Nothing left to send although there was room.
    pub fn idle(&mut self) { self.limited_until = self.delivered + self.inflight.max(1) as u64; self.backlog = false; }
    pub fn busy(&mut self) { self.backlog = true; }

    pub fn acked(&mut self, bytes: usize) { self.inflight = self.inflight.saturating_sub(bytes); self.delivered += bytes as u64; self.arrived = self.arrived * 0.9995 + 1.; self.lost *= 0.9995; self.round_lost.0 += 1; if self.starting && !self.full { self.window += bytes as f64; } }
    /// Nobody will say whether it arrived.
    pub fn forget(&mut self, bytes: usize) { self.inflight = self.inflight.saturating_sub(bytes); }
    pub fn gone(&mut self, bytes: usize) { self.inflight = self.inflight.saturating_sub(bytes); self.lost += 1.; self.round_lost.1 += 1; }

    /// After the packets of one answer were counted: the last of them that left, and how long the answer itself waited.
    pub fn answer(&mut self, now: Us, s: Stamp, waited: Us) {
        let whole = now.saturating_sub(s.at).max(1);
        let rtt = whole.saturating_sub(waited.min(whole - whole / 4)).max(1);
        if self.srtt == 0 {
            (self.srtt, self.var) = (rtt, rtt / 2);
            if self.starting && self.first_rate == 3. && rtt < 12 * MS { self.first_rate = 25.; self.window = self.window.max(512e3); }   // next door
        } else {
            self.var = (3 * self.var + self.srtt.abs_diff(rtt)) / 4;
            self.srtt = (7 * self.srtt + rtt) / 8;
        }
        // The shortest of the last 20 s, one per second; of the last round trip, and longer than a radio can be deaf.
        while self.least.front().is_some_and(|l| l.0 + 20_000 * MS < now) { self.least.pop_front(); }
        match self.least.back_mut() { Some(l) if l.0 + 1000 * MS > now => l.1 = l.1.min(rtt), _ => self.least.push_back((now, rtt)) }
        let old = now.saturating_sub(DEAF + 20 * MS + self.srtt.min(200 * MS));
        while self.lately.front().is_some_and(|l| l.0 < old) { self.lately.pop_front(); }
        match self.lately.back_mut() { Some(l) if l.0 + 5 * MS > now => l.1 = l.1.min(rtt), _ => self.lately.push_back((now, rtt)) }

        self.full = self.kept && rtt > self.min_rtt() + 20 * MS;

        let span = (now - s.delivered_at.min(now)).max(s.at.saturating_sub(s.first));
        self.delivered_at = now;
        self.first = s.at;
        self.calm = (self.calm.0 * (1. - (now - self.calm.1.min(now)) as f64 / 12e6).max(0.), now);
        let queue = self.queue();
        let jam = queue > (self.min_rtt() / 4).max(18 * MS);
        if s.delivered >= self.round_ends {   // a round trip later
            self.round_ends = self.delivered;
            if !s.limited { self.round += 1; }
            let (a, l) = std::mem::take(&mut self.round_lost);
            let bad = l > 3 && l * 8 > a + l;
            if self.starting && !s.limited {
                let m = self.measured();
                if m > self.plateau.0 * 1.25 { self.plateau = (m, 0) } else { self.plateau.1 += 1; }
                if self.plateau.1 >= 3 || bad { self.starting = false; }
            }
            // Next door, the radio was away while next to nothing was on its way: not our queue, and the speed of keys is not that of the network.
            // The first large copy will find out, from a small window (every key had made it larger) that stops growing at the first queue.
            // Not far away: on a slow line that start would hold back the keys for longer than the copy is worth.
            if self.starting && jam { if self.keys && self.min_rtt() < 12 * MS && self.delivered - s.delivered < 24_000 { (self.kept, self.window) = (true, 48e3); } else { self.starting = false; } }
            if jam && let Some(p) = &mut self.probe { p.until = p.until.min(now); }
            if jam {
                let (w, rate) = (self.waiting(), self.measured());   // not a first guess
                let j = self.jam.get_or_insert(Jam { most: 0, at: now, rounds: 0, rate });
                if w > j.most { (j.most, j.at, j.rounds) = (w, now, 0); } else { j.rounds += 1; }
                // Less was sent for long enough to empty it.
                if j.rounds >= 4 && now - j.at > 300 * MS + 2 * self.srtt {
                    if w * 10 > j.most * 6 { self.calm.0 = j.most as f64; self.best.push_back((self.round, j.rate)); self.jam = None; } else { (j.most, j.at, j.rounds) = (w, now, 0); }
                }
            } else { self.jam = None; }
            self.gain = if jam { (1. - queue as f64 / 90_000.).clamp(0.35, 0.8) } else if bad { 0.9 } else if self.backlog && queue < (self.min_rtt() / 10).max(5 * MS) { 1.25 } else { 1. };
        }
        if span > 0 && span >= self.min_rtt() / 2 {
            let speed = (self.delivered - s.delivered) as f64 / span as f64;
            if !s.limited || speed > self.measured() {
                match self.best.back_mut() { Some(b) if b.0 == self.round => b.1 = b.1.max(speed), _ => self.best.push_back((self.round, speed)) }
            }
        }
        // The best of the last rounds; in a jam only what gets through right now counts.
        let keep = if jam { 2 } else { 10 };
        while self.best.len() > 1 && self.best.front().is_some_and(|b| b.0 + keep < self.round) { self.best.pop_front(); }
    }

    /// Time to give up waiting for an answer.
    pub fn patience(&self) -> Us { if self.srtt == 0 { 150 * MS } else { self.srtt + (4 * self.var).clamp(6 * MS, (self.srtt / 2).max(40 * MS)) + 4 * MS } }
    /// Another way to the same machine.
    pub fn restart(&mut self) { let (d, f) = (self.delivered, self.inflight); *self = Pace { delivered: d, inflight: f, ..Pace::new(self.keys) }; }
}
