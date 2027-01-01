//! A copy that gives way to keys and pictures: how much of it may leave now.
//!
//! A copy fills the queue of the router, and the keys stand in it. Who sends one asks here before each piece, and says what has not arrived yet.
//! While somebody works behind a queue (the Mac says so each second) no more is on its way than the line takes in one round trip. Otherwise what
//! the line takes in a second: TCP never needs more, and a queue seen later is gone as soon. Never slower than 0.6 of the speed it had,
//! whatever is said about the queue; and now and then it tries more, for that speed may be wrong, and the queue somebody else's.

use crate::Us;
use std::collections::VecDeque;

/// ms that wait in the queue, ms the way takes without it, and when that was said.
pub type Queue = (f64, f64, Us);

const SECOND: Us = 1_000_000;
/// The speed while giving way is at least that part of the speed before.
pub const LEAST: f64 = 0.6;

#[derive(Default)]
pub struct Slow {
    began: Us,
    asked: Us,
    /// First as any other copy, for a second and until TCP has found the speed of the line.
    found: Us,
    sent: u64,
    /// When, what had arrived and what had been sent: one second of it.
    seen: VecDeque<(Us, u64, u64)>,
    /// Bytes per microsecond: what was sent and what arrived in that second, and the best of the last ones. While it gives way: the best of the
    /// time before.
    put: f64,
    got: f64,
    speed: f64,
    /// Since when less than the least arrives, and less than is sent.
    poor: Us,
    /// Not arrived yet, as last told; what may still leave before it is told again; when something left; when it was told.
    away: f64,
    left: f64,
    last: Us,
    told: Us,
    /// Bytes on their way while it gives way. 0: it does not.
    room: f64,
    heard: Us,
    /// How often the queue was said since more was tried last; while it is tried, what arrived, what was on its way and what waited before.
    since: u32,
    before: (f64, f64, f64),
    /// What waits without us (somebody else's download, a radio that trembles), for how long we believe it.
    calm: (f64, Us),
    /// No giving way until then.
    until: Us,
}

impl Slow {
    /// How many of `wish` bytes may leave now. 0: ask again in a moment. `away`: sent before and not arrived, when that can be told.
    /// `near`: under 10 ms there and back.
    pub fn next(&mut self, now: Us, near: bool, away: Option<u64>, queue: Option<Queue>, wish: usize) -> usize {
        // The first time, or after a pause of whoever sends: how fast it was says nothing.
        if self.began == 0 || now - self.asked > SECOND / 2 && away.is_some_and(|a| a < 64_000) {
            (self.began, self.last, self.told, self.found) = (now, now, now, now + SECOND); (self.speed, self.got, self.room) = (0., 0., 0.);
            self.seen = [(now, self.sent.saturating_sub(away.unwrap_or(0)), self.sent)].into();
        }
        self.asked = now;
        let blind = now - self.told > SECOND;
        let queue = queue.filter(|_| now >= self.until.max(self.found));
        if let Some(a) = away { (self.away, self.told) = (a as f64, now); self.look(now, queue.is_some() && self.speed > 0., blind); }
        let limit = match queue {
            None if near || blind => { self.room = 0.; f64::INFINITY }
            None => { self.room = 0.; (self.speed * SECOND as f64).max(128e3) }
            Some(_) if self.speed == 0. => 0.,   // its socket was full all the time: once it is not, we know
            Some(q) => { self.steer(now, q); self.room.max(3000.) }
        };
        self.left = if away.is_some() { limit - self.away } else { self.left.min(limit) };
        let n = if queue.is_some() { (self.speed * 10e3).clamp(2048., 262144.) } else { self.left.max(32768.) } as usize;
        let n = n.min(wish);
        let least = self.speed * LEAST;
        // More helps only if less is on its way than the least needs for a way that long.
        let enough = self.got >= least || queue.is_some_and(|(all, way, _)| self.away > least * (way + all) * 1500. + 4096.);
        if self.left <= 0. && (blind || enough || (now - self.last) as f64 * least < n as f64) {
            if now - self.last < SECOND * if self.speed == 0. { 2 } else { 20 } { return 0; }
            self.until = now + 60 * SECOND;   // nobody can tell any more, or the connection is dead
        }
        self.last = now;
        self.sent += n as u64;
        self.left -= n as f64;
        n
    }

    fn look(&mut self, now: Us, gives: bool, blind: bool) {
        if now - self.seen[self.seen.len() - 1].0 < if now - self.began < SECOND { 100_000 } else { 250_000 } { return; }
        let arrived = self.sent.saturating_sub(self.away as u64);
        self.seen.push_back((now, arrived, self.sent));
        while self.seen.len() > 2 && now - self.seen[1].0 >= SECOND { self.seen.pop_front(); }
        let (when, what, put) = self.seen[0];   // long ago if nobody could tell
        (self.put, self.got) = ((self.sent - put) as f64 / (now - when) as f64, arrived.saturating_sub(what) as f64 / (now - when) as f64);
        if !gives {
            let young = now - self.began < 5 * SECOND;
            if young && (self.got > self.speed * 1.25 || self.got == 0.) { self.found = self.found.max(now + SECOND / 2); }
            self.speed = self.got.max(self.speed * if young { 1. } else { 0.9 });
        }
        // Somebody else's queue delays what arrives; a line that has become slower takes less and less of it.
        if !gives || self.got > self.speed * LEAST || self.put <= self.got * 1.03 { self.poor = now; }
        if gives { self.speed = self.got.max(self.speed * if blind { 0.5 } else if now - self.poor > SECOND * 3 / 2 { 0.9 } else { 1. }); }   // blind: there was always enough to send
    }

    /// Once for each time the queue was said.
    fn steer(&mut self, now: Us, (all, way, at): Queue) {
        if at == self.heard && self.room > 0. { return; }
        self.heard = at;
        self.calm.0 = if now < self.calm.1 { self.calm.0.min(all) } else { 0. };
        let (late, fits) = (all - self.calm.0, self.speed * (way + self.calm.0) * 1000.);
        if self.room == 0. { self.room = fits; return; }
        // Each five seconds one with more. Arrives more of it, then the line was not full: the speed was that of a slow disk, or what waits is not ours.
        self.since += 1;
        let (got, room, waited) = self.before;
        if got > 0. && self.got > got * 1.2 && all < waited + 15. { (self.calm, self.before.0) = ((waited, now + 60 * SECOND), self.got); self.room += self.room.min(self.got * 300e3); return; }
        if got > 0. { (self.room, self.before.0, self.since) = (room, 0., 0); }
        if self.since >= 5 && self.got > 0. && self.put > self.got * 0.9 {   // less is sent: what left before is still on its way
            self.before = (self.got, self.room, all);
            let there = self.got * (way + all) * 1000.;
            self.room = self.room.max(there) + (there / 2.).min(self.got * 300e3);
            return;
        }
        self.room = (self.room * if late > 40. { 0.8 } else if late < 20. { 1.25 } else { 1. }).clamp(fits * LEAST, fits * 3.);
    }
}

/// The same for Swift.
#[unsafe(no_mangle)]
pub extern "C" fn tuxlight_slow() -> *mut Slow { Box::into_raw(Box::default()) }
/// `away` below 0: nobody can tell now. `at`: when the queue was last seen, 0 if there is none.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_next(s: *mut Slow, near: bool, away: i64, late: f64, way: f64, at: Us, wish: usize) -> usize { unsafe { &mut *s }.next(crate::now_us(), near, u64::try_from(away).ok(), (at > 0).then_some((late, way, at)), wish) }
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_slow_free(s: *mut Slow) { drop(unsafe { Box::from_raw(s) }); }

#[cfg(test)]
mod tests {
    use super::*;

    struct Dice(u64);
    impl Dice { fn roll(&mut self) -> f64 { self.0 ^= self.0 << 13; self.0 ^= self.0 >> 7; self.0 ^= self.0 << 17; (self.0 >> 11) as f64 / (1u64 << 53) as f64 } }

    /// A line that does not exist: Mbit/s, ms there and back, bytes the router keeps, ms a radio adds now and then; from `after` s on, that many times as fast, and first
    /// nothing at all for `gap` s; `others`: ms that everything waits without us; `little`: for so many s no more than 20 KB each 50 ms
    /// are wanted; `video`: our own pictures take that part of the line, and less when they wait.
    #[derive(Clone, Copy, Debug)]
    struct Line { mbit: f64, way: f64, room: f64, jitter: f64, after: f64, times: f64, gap: f64, others: f64, little: f64, video: f64 }
    const fn line(mbit: f64, way: f64, room: f64) -> Line { Line { mbit, way, room, jitter: 0., after: 1e9, times: 1., gap: 0., others: 0., little: 0., video: 0. } }

    /// What is said about the queue.
    #[derive(Clone, Copy, PartialEq, Debug)]
    enum Said { Nothing, True, Nonsense }

    /// A copy of so many bytes over an ordinary TCP connection, ms after ms: how many seconds it takes, and what a key waits in the queue at each ms.
    fn copy(l: Line, bytes: f64, gives: bool, said: Said, dice: &mut Dice) -> (f64, Vec<f64>) {
        let (mut s, mut left, mut kept, mut socket, mut full, mut queue, mut window) = (Slow::default(), bytes, 0f64, 0f64, 131e3, 0f64, 14e3);
        let (mut back, mut waits, mut late, mut heard) = (VecDeque::<(u64, f64)>::new(), vec![], VecDeque::from([0f64; 4]), None);
        let (mut flying, mut lost, mut want, mut video, mut takes) = (0f64, 0u64, f64::MAX, 0f64, l.video);
        for ms in 1..4_000_000u64 {
            let (now, t) = (ms * 1000, ms as f64 / 1000. - l.after);
            let rate = l.mbit * 125. * if t < 0. { 1. } else if t < l.gap { 1e-3 } else { l.times };
            while let Some(b) = back.front().filter(|b| b.0 <= ms).copied() { back.pop_front(); flying -= b.1; if window < 4e6 { window += if lost == 0 { b.1 } else { b.1 * 1448. * 8. / window }; } }
            if left <= 0. && kept + socket + flying < 1. { return (ms as f64 / 1000., waits); }
            // As the programs do it: pieces of 256 KB, asked again every 2 ms. ssh keeps 2 MB, and its socket, up to 4, says nothing when it is full.
            if ms as f64 / 1000. > l.little { want = f64::MAX; } else if ms % 50 == 0 { want = 20e3; }
            while left > 0. && kept < 2e6 && want > 0. {
                let wish = left.min(262_144.).min(want) as usize;
                let n = if gives { s.next(now, l.way < 10., (socket + flying < full * 0.87).then_some((socket + flying) as u64), heard, wish) } else { wish };
                if n == 0 { break; }
                kept += n as f64; left -= n as f64; want -= n as f64;
                let go = kept.min((full - socket - flying).max(0.)); kept -= go; socket += go;
            }
            let go = kept.min((full - socket - flying).max(0.)); kept -= go; socket += go;
            if kept > 0. && window > full * 0.8 && full < 4e6 { full *= 1.1; }
            let go = socket.min((window - flying).max(0.)); socket -= go; flying += go; queue += go;
            video += takes * rate;
            if ms % 100 == 0 { takes = if (queue + video) / rate > 50. { takes * 0.85 } else { (takes * 1.05).min(l.video) }; }
            video = video.min((l.room - queue).max(0.));
            if queue > l.room { let over = queue - l.room; queue = l.room; flying -= over; socket += over; if ms > lost { window *= 0.7; lost = ms + l.way as u64 + (l.room / rate) as u64; } }
            let all = queue + video;
            let part = (rate / all.max(1.)).min(1.);
            let out = queue * part; queue -= out; video -= video * part;
            if out > 0. { back.push_back((ms + (l.way + l.others) as u64, out)); }
            waits.push(all * (1. - part) / rate);
            if ms % 250 == 0 { late.pop_front(); late.push_back(all * (1. - part) / rate + dice.roll() * l.jitter); }
            if ms % 1000 == 0 { let w = l.others + late.iter().copied().fold(f64::MAX, f64::min); heard = match said {
                Said::Nothing => None,
                Said::True => if w > 30. || heard.is_some() { Some((w, l.way, now)) } else { None },
                Said::Nonsense => if dice.roll() < 0.8 { Some((dice.roll().powi(4) * 2000., 1. + dice.roll().powi(3) * 400., now)) } else { None },
            }; }
        }
        panic!("it never ends: {l:?} {said:?}");
    }
    fn middle(w: &[f64]) -> f64 { let mut w = w.to_vec(); w.sort_by(f64::total_cmp); w[w.len() / 2] }

    const LINES: [(&str, Line, f64); 8] = [("Wi-Fi", line(100., 3., 1.5e6), 400e6), ("4G up", line(5., 50., 625e3), 20e6), ("4G down", line(15., 50., 1.9e6), 60e6), ("ADSL up", line(1., 30., 128e3), 4e6), ("ADSL down", line(20., 30., 500e3), 80e6), ("slow up", line(0.4, 100., 64e3), 2e6), ("far", line(50., 80., 1e6), 200e6), ("trembling", Line { jitter: 40., ..line(5., 50., 625e3) }, 20e6)];

    #[test]
    fn keys_do_not_wait() {
        for (name, l, bytes) in LINES {
            let (d, e) = (&mut Dice(7), &mut Dice(7));
            let (was, old) = copy(l, bytes, false, Said::True, d);
            let (is, new) = copy(l, bytes, true, Said::True, e);
            let (old, new) = (middle(&old[6000..]), middle(&new[6000..]));
            println!("{name:10} a key waits {old:4.0} -> {new:3.0} ms, the copy {was:3.0} -> {is:3.0} s");
            assert!(new < 45. && new < old / 2., "{name}: {old} -> {new}");
            assert!(is < was * 1.6, "{name}: {was} -> {is}");
        }
    }
    /// Nobody works, or there is no queue: as if none of this existed.
    #[test]
    fn nothing_changes() {
        for (name, l, bytes) in [("home", line(900., 1., 4e6), 400e6), ("good Wi-Fi", line(300., 3., 1e6), 200e6), ("far and fast", line(300., 100., 4e6), 400e6)].into_iter().chain(LINES) {
            let (was, _) = copy(l, bytes, false, Said::Nothing, &mut Dice(7));
            let (is, _) = copy(l, bytes, true, Said::Nothing, &mut Dice(7));
            println!("{name:12} {was:.2} -> {is:.2} s");
            assert!(is < was * 1.01 + 0.05, "{name}: {was} -> {is}");
        }
    }
    /// Our own pictures take less when they wait: that is no room for the copy.
    #[test]
    fn pictures_too() {
        for (name, l, bytes) in LINES { for video in [0.4, 0.8] {
            let l = Line { video, ..l };
            let (was, old) = copy(l, bytes, false, Said::True, &mut Dice(7));
            let (is, new) = copy(l, bytes, true, Said::True, &mut Dice(7));
            let (old, new) = (middle(&old[6000..]), middle(&new[6000..]));
            println!("{name:10} and pictures, {video}: a key waits {old:4.0} -> {new:3.0} ms, the copy {was:3.0} -> {is:3.0} s");
            assert!(is < was * 2., "{name}: {was} -> {is}");
        } }
    }
    /// A queue that is not ours: the copy does not wait for it to go.
    #[test]
    fn queue_of_others() {
        for (name, l, bytes) in LINES { for others in [50., 300.] {
            let l = Line { others, jitter: 30., ..l };
            let (was, old) = copy(l, bytes, false, Said::True, &mut Dice(7));
            let (is, new) = copy(l, bytes, true, Said::True, &mut Dice(7));
            let (old, new) = (middle(&old[6000..]), middle(&new[6000..]));
            println!("{name:10} behind {others} ms: {was:.1} -> {is:.1} s, a key {old:4.0} -> {new:3.0} ms more");
            assert!(is < was * 1.25, "{name}: {was} -> {is}");
        } }
    }
    /// Any line, and anything said about it: a copy takes 2.5 times as long at most, 4.5 times if that is nonsense, and ten seconds. Of 100,000 (RUNS, SEED)
    /// seven took longer, 4.3 times at most, five of them next to pictures that wanted most of the line all the time: the others push those away.
    #[test]
    fn never_much_slower() {
        let (n, seed) = (std::env::var("RUNS").ok().and_then(|v| v.parse().ok()).unwrap_or(150u64), std::env::var("SEED").ok().and_then(|v| v.parse().ok()).unwrap_or(1u64));
        let mut worst = [(0., 0); 2];
        for i in seed..seed + n {
            let d = &mut Dice(i * 7919 + 1); for _ in 0..9 { d.roll(); }
            let mbit = 0.3 * 1000f64.powf(d.roll());
            let l = Line { mbit, way: 1. * 300f64.powf(d.roll()), room: mbit * 125. * (20. + 1500. * d.roll()), jitter: 100. * d.roll() * (d.roll() > 0.5) as u32 as f64, after: 1. + 20. * d.roll(), times: 10f64.powf(2. * d.roll() - 1.), gap: 0., others: 0., little: 0., video: 0. };
            let l = Line { gap: if d.roll() < 0.3 { 6. * d.roll() } else { 0. }, others: if d.roll() < 0.3 { 300. * d.roll() } else { 0. }, ..l };
            let (bytes, said) = ((mbit * 125e3 * (2. + 40. * d.roll())).floor(), if d.roll() < 0.5 { Said::True } else { Said::Nonsense });
            let l = Line { little: if d.roll() < 0.3 { 12. * d.roll() } else { 0. }, video: if d.roll() < 0.3 { 0.8 * d.roll() } else { 0. }, ..l };
            let (was, is) = (copy(l, bytes, false, said, &mut Dice(i)).0, copy(l, bytes, true, said, &mut Dice(i)).0);
            // Compared with the line at its slowest: what comes later may meet a slower one, and a faster one cannot be seen behind a queue that is not there.
            let slow = if l.times < 1. { was.max(bytes / (mbit * 125e3 * l.times)) } else { copy(Line { times: 1., ..l }, bytes, false, said, &mut Dice(i)).0 };
            let w = &mut worst[(said == Said::True) as usize];
            if slow > 10. && is / slow > w.0 { *w = (is / slow, i); }
            assert!(is < slow * if said == Said::True { 2.5 } else { 4.5 } + 10., "seed {i}: {was:.1} -> {is:.1} s, {l:?} {said:?}");
        }
        println!("the worst of {n}, copies over 10 s: what was said is true {:?}, nonsense {:?}", worst[1], worst[0]);
    }
}
