//! A copy that gives way to keys and pictures: how much of it may leave now.
//!
//! A copy fills the queue of the router, and the keys stand in it. Who sends one asks here before each piece, and says what has not arrived yet.
//! While somebody works behind a queue (the Mac says so each second) no more is on its way than the line takes in one round trip. Otherwise what
//! the line takes in a second: TCP never needs more, and a queue seen later is gone as soon. It asks for 0.6 of the speed it had at
//! least; and now and then it tries more, for that speed may be wrong, and the queue somebody else's. If it gets too little, or the queue stays,
//! somebody else may take what it leaves (or our own pictures: while they move it waits longer). Then it is a copy like any other for five
//! seconds. Does that bring much more, it stays one for a minute; otherwise it was right to give way, and does not ask again for a minute.

use crate::Us;
use std::collections::VecDeque;

/// ms that wait in the queue, ms the way takes without it, when that was said, and whether our own pictures move (they fill it too).
pub type Queue = (f64, f64, Us, bool);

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
    /// When, what had arrived and what had been sent: three seconds of it.
    seen: VecDeque<(Us, u64, u64)>,
    /// Bytes per microsecond: what was sent and what arrived in that second, and the best of the last ones. While it gives way: the best of the
    /// time before.
    put: f64,
    got: f64,
    speed: f64,
    /// What arrived per microsecond in three seconds. What TCP had to send again makes the rest arrive at once.
    long: f64,
    /// The best speed since it was last like any other, when it last gave way, and for how long it got nothing where 0.4 of that is due, or the queue stayed (us).
    knew: f64,
    held: Us,
    owed: f64,
    /// Like any other copy for five seconds: what arrived before. Until when that is not asked again. Whether our own pictures move.
    tested: f64,
    sure: Us,
    moves: bool,
    /// ms that wait and are ours, as last told.
    late: f64,
    /// Since when less than the least arrives, and less than is sent.
    poor: Us,
    /// Not arrived yet, as last told; what may still leave before it is told again; when something left; when it was told.
    away: f64,
    left: f64,
    last: Us,
    told: Us,
    /// What had been sent then.
    known: u64,
    /// Bytes on their way while it gives way. 0: it does not. Since when it does.
    room: f64,
    gave: Us,
    heard: Us,
    /// How often the queue was said since more was tried last; while it is tried, what arrived, what was on its way and what waited before.
    since: u32,
    before: (f64, f64, f64),
    tried: Us,
    /// The most that waited in the last reports before that.
    most: f64,
    /// What waits without us (somebody else's download, a radio that trembles), for how long we believe it.
    calm: (f64, Us),
    /// And how many ms our bytes were on their way then.
    takes: f64,
    /// No giving way until then, and no limit at all.
    until: Us,
    free: Us,
}

impl Slow {
    /// How many of `wish` bytes may leave now. 0: ask again in a moment. `away`: sent before and not arrived, when that can be told.
    /// `near`: under 10 ms there and back.
    pub fn next(&mut self, now: Us, near: bool, away: Option<u64>, queue: Option<Queue>, wish: usize) -> usize {
        // The first time, or after a pause of whoever sends: how fast it was says nothing.
        if self.began == 0 || now - self.asked > SECOND / 2 && away.is_some_and(|a| a < 64_000) {
            (self.began, self.last, self.told, self.found) = (now, now, now, now + SECOND); (self.speed, self.got, self.room, self.left) = (0., 0., 0., 128e3);
            self.seen = [(now, self.sent.saturating_sub(away.unwrap_or(0)), self.sent)].into();
            if self.sent == 0 && queue.is_some_and(|q| q.0 > 60.) { self.found = now + 5 * SECOND; }   // not its own queue: what it gets next to the other takes longer to see
        }
        self.asked = now;
        let blind = now - self.told > SECOND;
        let queue = queue.filter(|_| now >= self.until.max(self.found));
        if let Some(a) = away { (self.away, self.told, self.known) = (a as f64, now, self.sent); self.look(now, queue.is_some() && self.speed > 0., blind); }
        let limit = match queue {
            None if near || blind || now < self.free => { (self.room, self.gave) = (0., now); f64::INFINITY }
            // Next to somebody else's it takes long to arrive. To see whether there is one, two seconds of the line will do.
            None => { (self.room, self.gave) = (0., now); let line = self.speed * SECOND as f64; if now >= self.until { line.max(128e3) } else if self.until - now > 5 * SECOND { line.max(128e3) * 4. } else { line.max(self.knew * SECOND as f64) * 2. } }
            Some(_) if self.speed == 0. => 0.,   // its socket was full all the time: once it is not, we know
            Some(q) => { self.steer(now, q); self.room.max(3000.) }
        };
        self.left = if away.is_some() || limit.is_infinite() { limit - self.away } else { self.left.min(limit) };   // none: also when nobody can tell
        let n = if queue.is_some() { (self.speed * 10e3).clamp(2048., 262144.) } else { self.left.max(32768.) } as usize;
        let n = n.min(wish);
        let least = self.speed * LEAST;
        // More helps only if less is on its way than the least needs for a way that long. That is believed until what left before has gone: a round trip
        // does not tell how long our bytes take next to somebody else's.
        let enough = self.got >= least || now - self.gave < 3 * SECOND && queue.is_some_and(|(all, way, ..)| self.away > least * (way + all) * 1500. + 4096.);
        // Alone, its socket is soon no longer full: another copy fills it.
        if now - self.told > SECOND / 2 && queue.is_some() && (now - self.gave) as f64 > 3e6 + 2. * (self.away + (self.sent - self.known) as f64) / self.speed.max(self.knew) { self.until = now + 60 * SECOND; }
        if self.left <= 0. && (blind || enough || (now - self.last) as f64 * least < n as f64) {
            if now - self.last < SECOND * if queue.is_none() || self.speed == 0. { 2 } else { 20 } { return 0; }
            // Nobody can tell any more, the connection is dead, or what is on its way is another copy's.
            (self.until, self.free) = (now + 60 * SECOND, now + 10 * SECOND);
        }
        self.last = now;
        self.sent += n as u64;
        self.left -= n as f64;
        n
    }

    fn look(&mut self, now: Us, gives: bool, blind: bool) {
        if now - self.seen[self.seen.len() - 1].0 < if now - self.began < SECOND { 100_000 } else { 250_000 } { return; }
        let (arrived, before) = (self.sent.saturating_sub(self.away as u64), self.seen[self.seen.len() - 1].0);
        self.seen.push_back((now, arrived, self.sent));
        while self.seen.len() > 2 && now - self.seen[1].0 >= 3 * SECOND { self.seen.pop_front(); }
        let rate = |s: &(Us, u64, u64)| arrived.saturating_sub(s.1) as f64 / (now - s.0) as f64;
        self.long = rate(&self.seen[0]);
        let (when, what, put) = *self.seen.iter().rev().find(|s| now - s.0 >= SECOND).unwrap_or(&self.seen[0]);   // long ago if nobody could tell
        (self.put, self.got) = ((self.sent - put) as f64 / (now - when) as f64, arrived.saturating_sub(what) as f64 / (now - when) as f64);
        if !gives {
            let young = now - self.began < 5 * SECOND;
            if young && (self.got > self.speed * 1.25 || self.got == 0.) { self.found = self.found.max(now + SECOND / 2); }
            // What it takes now is the line's only once it has been like any other for a while.
            self.speed = self.got.max(self.speed * if young || now - self.held < 2 * SECOND { 1. } else { 0.9 });
        }
        // Somebody else's queue delays what arrives; a line that has become slower takes less and less of it.
        if !gives || self.got > self.speed * LEAST || self.put <= self.got * 1.03 { self.poor = now; }
        if gives { self.speed = self.got.min(self.long).max(self.speed * if blind { 0.5 } else if now - self.poor > SECOND * 3 / 2 { 0.9 } else { 1. }); }   // blind: there was always enough to send
        self.knew = self.knew.max(self.speed);
        if gives { self.held = now; }
        if self.tested > 0. && now + SECOND / 2 > self.until {
            if self.long > self.tested * 1.7 { self.until = now + 60 * SECOND; } else { (self.sure, self.calm.1) = (now + 60 * SECOND, 0); }   // it asks for 0.6 of the speed: 1 / 0.6
            self.tested = 0.;
        }
        if now < self.until || now - self.began < 5 * SECOND { (self.knew, self.owed) = (self.speed, 0.); return; }
        // It gets its part, and the queue goes, or it is a copy like any other for a while. While pictures move, the queue may be theirs: nobody scrolls for long.
        let (part, time) = (self.got / self.knew, (now - before) as f64);
        if gives && now > self.sure { self.owed += ((self.late + self.calm.0) / (30. + 6. / self.knew) - 1. + 3. * (0.8 - part)).clamp(-1., 1.) * time * if self.moves { 0.25 } else { 1. }; }
        else if !gives || self.late > 40. + 6. / self.got.max(self.knew * 0.1).max(0.01) { self.owed += (0.4 - part) * time; }
        self.owed = self.owed.max(0.);
        if self.owed > 4e6 { (self.tested, self.until) = (self.long, now + 5 * SECOND); }
    }

    /// Once for each time the queue was said.
    fn steer(&mut self, now: Us, (all, way, at, moves): Queue) {
        self.moves = moves;
        if at == self.heard && self.room > 0. { return; }
        self.heard = at;
        (self.calm.0, self.takes) = if now < self.calm.1 { (self.calm.0.min(all), self.takes) } else { (0., 0.) };
        self.late = all - self.calm.0;
        let (late, fits) = (self.late, self.speed * (way + self.calm.0).max(self.takes) * 1000.);
        if self.room == 0. { self.room = fits; return; }
        // Each five seconds one with more. Arrives more of it, then the line was not full: the speed was that of a slow disk, or what waits is not ours.
        self.since += 1;
        if self.before.0 == 0. { self.most = if self.since < 3 { all } else { self.most.max(all) }; }
        let (got, room, waited) = self.before;
        if got > 0. && ((now - self.tried) as f64) < (way + all) * 1000. + 0.8e6 { return; }   // it has not arrived yet
        // Much more of it, and somebody else's queue may have changed by as much.
        if got > 0. && self.got > got * 1.2 && all < self.most * 1.2 + if self.got > got * 1.5 { 55. } else { 15. } {
            if !self.moves { (self.calm, self.takes) = ((waited, now + 60 * SECOND), self.away / self.got / 1000.); }   // pictures that stop leave more room, too
            (self.before, self.tried) = ((self.got.max(self.long), self.room, waited), now); self.room += self.room.min(self.got * 300e3); return;
        }
        if got > 0. { (self.room, self.before.0, self.since) = (room, 0., 0); }
        if self.since >= 5 && self.got > 0. && self.put > self.got * 0.9 {   // less is sent: what left before is still on its way
            (self.before, self.tried) = ((self.got.max(self.long), self.room, all), now);
            let there = (self.got * (way + all) * 1000.).max(self.away);
            self.room = self.room.max(there) + (there / 2.).min(self.got * (300. + all * 0.35) * 1000.);
            return;
        }
        let rough = self.calm.0 * 0.2;   // a long queue is never the same twice
        self.room = (self.room * if late > 40. + rough { 0.8 } else if late < 20. + rough { 1.25 } else { 1. }).clamp(fits * LEAST, fits * 3.);
    }
}

/// The same for Swift.
#[unsafe(no_mangle)]
pub extern "C" fn tuxlight_slow() -> *mut Slow { Box::into_raw(Box::default()) }
/// `away` below 0: nobody can tell now. `at`: when the queue was last seen, 0 if there is none.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_next(s: *mut Slow, near: bool, away: i64, late: f64, way: f64, at: Us, moves: bool, wish: usize) -> usize { unsafe { &mut *s }.next(crate::now_us(), near, u64::try_from(away).ok(), (at > 0).then_some((late, way, at, moves)), wish) }
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_slow_free(s: *mut Slow) { drop(unsafe { Box::from_raw(s) }); }

#[cfg(test)]
mod tests {
    use super::*;

    struct Dice(u64);
    impl Dice { fn roll(&mut self) -> f64 { self.0 ^= self.0 << 13; self.0 ^= self.0 >> 7; self.0 ^= self.0 << 17; (self.0 >> 11) as f64 / (1u64 << 53) as f64 } }

    /// A line that does not exist: Mbit/s, ms there and back, bytes the router keeps, ms a radio adds now and then; from `after` s on, that many times as fast, and first
    /// nothing at all for `gap` s; `others`: ms that everything waits without us; `little`: for so many s no more than 20 KB each 50 ms
    /// are wanted; `video`: our own pictures take that part of the line until `stop` s, and less when they wait; `other`: somebody else copies too, as today, since 5 s before, with that many bytes on
    /// their way at most, `soft`: over a TCP that stops its fast start as soon as something waits (cubic), `pieces`: and each so many bytes only when the ones before have arrived, as macOS reads the mounted folder; `beside`: another copy
    /// of ours over the same connection, which keeps that many bytes on their way, and was there 5 s earlier; `wave`: each 2 s another speed, less by up to that part.
    #[derive(Clone, Copy, Debug)]
    struct Line { mbit: f64, way: f64, room: f64, jitter: f64, after: f64, times: f64, gap: f64, others: f64, little: f64, video: f64, stop: f64, other: f64, pieces: bool, beside: f64, wave: f64, soft: bool }
    const fn line(mbit: f64, way: f64, room: f64) -> Line { Line { mbit, way, room, jitter: 0., after: 1e9, times: 1., gap: 0., others: 0., little: 0., video: 0., stop: 1e9, other: 0., pieces: false, beside: 0., wave: 0., soft: false } }

    /// What is said about the queue.
    #[derive(Clone, Copy, PartialEq, Debug)]
    enum Said { Nothing, True, Nonsense }

    /// A copy of so many bytes over an ordinary TCP connection, ms after ms: how many seconds it takes, and what a key waits in the queue at each ms.
    fn copy(l: Line, bytes: f64, gives: bool, said: Said, dice: &mut Dice) -> (f64, Vec<f64>) {
        let (mut s, mut left, mut kept, mut socket, mut full, mut queue, mut window) = (Slow::default(), bytes, 0f64, 0f64, 131e3, 0f64, 14e3);
        let (mut back, mut waits, mut late, mut heard) = (VecDeque::<(u64, f64)>::new(), vec![], VecDeque::from([0f64; 4]), None);
        let (mut flying, mut stuck, mut lost, mut want, mut video, mut takes) = (0f64, 0f64, 0u64, f64::MAX, 0f64, l.video);
        let (mut their, mut their_window, mut their_back, mut on_way, mut piece, mut their_loss) = (0f64, 14e3, VecDeque::<(u64, f64)>::new(), 0f64, l.other, 0u64);
        let (first, mut wave) = (if l.beside + l.other > 0. { 5000 } else { 0 }, 1f64);
        let (mut put, mut last, mut came) = (0f64, 0f64, 0f64);   // into the socket, the last of ours, out at the other end
        for ms in 1..4_000_000u64 {
            let (now, t) = (ms * 1000, ms as f64 / 1000. - l.after);
            if l.wave > 0. && ms % 2000 == 0 { wave = 1. - l.wave * dice.roll(); }
            let rate = l.mbit * 125. * wave * if t < 0. { 1. } else if t < l.gap { 1e-3 } else { l.times };
            if ms >= lost { stuck = 0.; }   // what came after a lost packet counts as arrived only once that one has
            while let Some(b) = back.front().filter(|b| b.0 <= ms).copied() { back.pop_front(); flying -= b.1; came += b.1; if ms < lost { stuck += b.1; } if window < 4e6 { window += if lost == 0 { b.1 } else { b.1 * 1448. * 8. / window }; } }
            if left <= 0. && kept < 1. && came > last - 1. { return ((ms - first) as f64 / 1000., waits); }
            // As the programs do it: pieces of 256 KB, asked again every 2 ms. ssh keeps 2 MB, and its socket, up to 4, says nothing when it is full.
            let free = (full - socket - flying - stuck).max(0.);
            let go = if l.beside == 0. { 0. } else if gives { (free / 2.).min((l.beside - full + free).max(0.)) } else { free / 2. }; socket += go; put += go;
            if ms as f64 / 1000. > l.little { want = f64::MAX; } else if ms % 50 == 0 { want = 20e3; }
            while left > 0. && kept < 2e6 && want > 0. && ms > first {
                let wish = left.min(262_144.).min(want) as usize;
                let n = if gives { s.next(now, l.way < 10., (socket + flying + stuck < full * 0.87).then_some((socket + flying + stuck) as u64), heard, wish) } else { wish };
                if n == 0 { break; }
                kept += n as f64; left -= n as f64; want -= n as f64;
                let go = kept.min((full - socket - flying - stuck).max(0.)); kept -= go; socket += go; put += go; if go > 0. { last = put; }
            }
            let go = kept.min((full - socket - flying - stuck).max(0.)); kept -= go; socket += go; put += go; if go > 0. { last = put; }
            if kept > 0. && window > full * 0.8 && full < 4e6 { full *= 1.1; }
            let go = socket.min((window - flying).max(0.)); socket -= go; flying += go; queue += go;
            while let Some(b) = their_back.front().filter(|b| b.0 <= ms).copied() { their_back.pop_front(); on_way -= b.1; their_window = (their_window + if their_loss == 0 { b.1 } else { b.1 * 1448. * 8. / their_window }).min(l.other.max(14e3)); }
            if !l.pieces || piece < 1. && on_way < 1. { piece = l.other; }
            let go = piece.min((their_window - on_way).max(0.)); piece -= go; on_way += go; their += go;
            if ms as f64 / 1000. > l.stop { video = 0.; takes = 0.; }
            video += takes * rate;
            if ms % 100 == 0 { takes = if (queue + video + their) / rate > 50. { takes * 0.85 } else { (takes * 1.05).min(l.video) }; }
            video = video.min((l.room - queue - their).max(0.));
            if queue + their > l.room {
                let (over, ours, soon) = (queue + their - l.room, queue / (queue + their), ms + l.way as u64 + (l.room / (l.mbit * 125. * if t < 0. { 1. } else { l.times })) as u64);
                queue -= over * ours; flying -= over * ours; socket += over * ours; if ms > lost && over * ours > 0. { window *= 0.7; lost = soon; }
                their -= over * (1. - ours); on_way -= over * (1. - ours); piece += over * (1. - ours); if ms > their_loss && ours < 1. { their_window *= 0.7; their_loss = soon; }
            }
            let all = queue + video + their;
            let part = (rate / all.max(1.)).min(1.);
            let (out, gone) = (queue * part, their * part); queue -= out; their -= gone; video -= video * part;
            if out > 0. { back.push_back((ms + (l.way + l.others) as u64, out)); }
            if gone > 0. { their_back.push_back((ms + (l.way + l.others) as u64, gone)); }
            waits.push(all * (1. - part) / rate);
            if l.soft && lost == 0 && ms > first && all * (1. - part) / rate > (l.way / 8.).clamp(4., 16.) { lost = 1; }
            if ms % 250 == 0 { late.pop_front(); late.push_back(all * (1. - part) / rate + dice.roll() * l.jitter); }
            if ms % 1000 == 0 { let w = l.others + late.iter().copied().fold(f64::MAX, f64::min); heard = match said {
                Said::Nothing => None,
                Said::True => if w > 30. || heard.is_some() { Some((w, l.way, now, l.video > 0. && (ms as f64) < (l.stop + 2.) * 1000.)) } else { None },
                Said::Nonsense => if dice.roll() < 0.8 { Some((dice.roll().powi(4) * 2000., 1. + dice.roll().powi(3) * 400., now, dice.roll() < 0.3)) } else { None },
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
    /// And when they stop, more arrives of the copy: that does not mean that it may have more.
    #[test]
    fn pictures_stop() {
        for (name, l, bytes) in LINES {
            let waits: Vec<f64> = (0..40).map(|i| {
                let l = Line { video: 0.3 + 0.015 * i as f64, stop: 8. + 0.2 * i as f64, jitter: l.jitter.max(20.), ..l };
                let (_, w) = copy(l, bytes, true, Said::True, &mut Dice(7 + i));
                middle(&w[(l.stop as usize + 2) * 1000..(l.stop as usize + 12) * 1000])
            }).collect();
            let slow = waits.iter().filter(|w| **w > 60.).count();
            println!("{name:10} after pictures: a key waits {:3.0} ms, over 60 in {slow} of 40", middle(&waits));
            assert!(slow < 2, "{name}: {waits:?}");
        }
    }
    /// Another copy fills the same socket all the time, so nobody can tell what has arrived: like any other copy, after one wait.
    #[test]
    fn nobody_can_tell() {
        for near in [true, false] { for told in [0, 3000] { for queue in [None, Some((300., 50.))] {
            let (mut s, mut idle, mut most) = (Slow::default(), 0u64, 0u64);
            for ms in (1..40_000u64).step_by(2) {
                let away = (ms < told).then_some(50_000);
                let n = s.next(ms * 1000, near, away, queue.filter(|_| ms > 2000).map(|(a, w)| (a, w, ms / 1000, false)), 262_144);
                if n < 262_144 { idle += 2; most = most.max(idle); } else { idle = 0; }
            }
            println!("nobody can tell, near {near}, told for {told} ms, a queue {}: waits {most} ms", queue.is_some());
            assert!(idle == 0 && most < if queue.is_none() { if near { 1 } else { 1100 } } else { 4100 }, "waits {most}, at the end {idle} ms");
        } } }
    }
    /// Two copies at once over the one connection: what the other has on its way is not ours to wait for.
    #[test]
    fn two_at_once() {
        for (name, l, bytes) in LINES { for said in [Said::Nothing, Said::True] { for much in [0.05, 0.1, 0.3, 0.6, 1e3] {
            let (l, bytes) = (Line { beside: l.mbit * 125e3 * much, ..l }, bytes / 2.);
            let (was, is) = (copy(l, bytes, false, said, &mut Dice(7)).0, copy(l, bytes, true, said, &mut Dice(7)).0);
            println!("{name:10} two at once, {much} s of the line, {said:?}: {was:.1} -> {is:.1} s");
            assert!(is < was * if said == Said::Nothing { 1.05 } else { 1.3 } + 1., "{name}: {was} -> {is}");
        } } }
    }
    /// Somebody else copies over the same line, and takes what we leave: that helps no key, and the copy still has to get its part.
    #[test]
    fn next_to_another() {
        for (name, l, bytes) in LINES { for bytes in [bytes / 8., bytes] { for (other, pieces, soft) in [(4e6, false, false), (4e6, false, true), (2.5e6, true, false), (2.5e6, true, true), (1e6, true, false), (1e6, true, true), (3e5, true, false), (3e5, true, true)] {
            let l = Line { other, pieces, soft, ..l };
            let (was, old) = copy(l, bytes, false, Said::True, &mut Dice(7));
            let (is, new) = copy(l, bytes, true, Said::True, &mut Dice(7));
            let m = |w: &[f64]| if w.len() > 7000 { middle(&w[6000..]) } else { f64::NAN };
            println!("{name:10} {:5.1} MB next to {}, {:.1} MB on its way, soft {soft}: a key waits {:4.0} -> {:3.0} ms, the copy {was:3.0} -> {is:3.0} s", bytes / 1e6, if pieces { "the folder" } else { "a download" }, other / 1e6, m(&old), m(&new));
            assert!(is < was * 1.8 + 2., "{name}: {was} -> {is}");
        } } }
    }
    /// It began next to somebody else's, got little, and took that for the speed of the line. Only a copy that fills the queue for a while gets its part. While our
    /// own pictures move, the queue may be theirs: then it takes longer to ask.
    #[test]
    fn took_little_for_all() {
        for moves in [false, true] {
            let (mut s, mut sent, mut came, mut long, mut most) = (Slow::default(), 0f64, 0f64, 0, 0f64);
            let took = (1..200_000u64).find(|ms| {
                long = if sent - came > 3e5 { long + 1 } else { 0 };
                came = (came + if long > 1500 { 1500. } else if sent - came > 6e4 { 200. } else { 100. }).min(sent);
                while sent < 15e6 {
                    let n = s.next(ms * 1000, false, Some((sent - came) as u64), Some((60., 50., ms / 1000, moves)), 65536.min((15e6 - sent) as usize));
                    if n == 0 { break; }
                    sent += n as f64;
                }
                if (5000..15_000).contains(ms) { most = most.max(sent - came); }
                came >= 15e6
            }).unwrap() as f64 / 1000.;
            println!("took little for all, pictures {moves}: {took:.0} s, {:.0} KB on their way at most from 5 to 15 s", most / 1e3);
            assert!(took < if moves { 45. } else { 25. } && (most < 2e5) == moves, "{took}, {most}");
        }
    }
    /// A radio that is never as fast as before: less than it had is no reason to fill the queue again.
    #[test]
    fn another_speed() {
        for (name, l, bytes) in LINES { for wave in [0.5, 0.8] {
            let (l, mut all, mut took) = (Line { wave, ..l }, [vec![], vec![]], [0., 0.]);
            for i in 0..6 { for gives in [false, true] { let (s, w) = copy(l, bytes, gives, Said::True, &mut Dice(70 + i)); took[gives as usize] += s; all[gives as usize].extend_from_slice(&w[6000..]); } }
            let (old, new) = (middle(&all[0]), middle(&all[1]));
            println!("{name:10} always another speed, down to {:.1}: a key waits {old:4.0} -> {new:3.0} ms, six copies {:3.0} -> {:3.0} s", 1. - wave, took[0], took[1]);
            assert!(new < old * if wave < 0.6 { 0.6 } else { 1. } && took[1] < took[0] * 1.1, "{name}: {old} -> {new}, {took:?}");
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
    /// three took longer, 3.6 times at most: next to pictures that never stop and want more than half of the line.
    #[test]
    fn never_much_slower() {
        let (n, seed) = (std::env::var("RUNS").ok().and_then(|v| v.parse().ok()).unwrap_or(150u64), std::env::var("SEED").ok().and_then(|v| v.parse().ok()).unwrap_or(1u64));
        let mut worst = [(0., 0); 2];
        for i in seed..seed + n {
            let d = &mut Dice(i * 7919 + 1); for _ in 0..9 { d.roll(); }
            let mbit = 0.3 * 1000f64.powf(d.roll());
            let l = Line { mbit, way: 1. * 300f64.powf(d.roll()), room: mbit * 125. * (20. + 1500. * d.roll()), jitter: 100. * d.roll() * (d.roll() > 0.5) as u32 as f64, after: 1. + 20. * d.roll(), times: 10f64.powf(2. * d.roll() - 1.), gap: 0., others: 0., little: 0., video: 0., stop: 1e9, other: 0., pieces: false, beside: 0., wave: 0., soft: d.roll() < 0.5 };
            let l = Line { gap: if d.roll() < 0.3 { 6. * d.roll() } else { 0. }, others: if d.roll() < 0.3 { 300. * d.roll() } else { 0. }, ..l };
            let (bytes, said) = ((mbit * 125e3 * (2. + 40. * d.roll())).floor(), if d.roll() < 0.5 { Said::True } else { Said::Nonsense });
            let l = Line { little: if d.roll() < 0.3 { 12. * d.roll() } else { 0. }, video: if d.roll() < 0.3 { 0.8 * d.roll() } else { 0. }, ..l };
            let l = Line { other: if d.roll() < 0.3 { 4e6 * d.roll() } else { 0. }, pieces: d.roll() < 0.5, ..l };
            let l = Line { beside: if d.roll() < 0.2 { mbit * 125e3 * 3. * d.roll() } else { 0. }, wave: if d.roll() < 0.2 { 0.8 * d.roll() } else { 0. }, ..l };
            let (was, is) = (copy(l, bytes, false, said, &mut Dice(i)).0, copy(l, bytes, true, said, &mut Dice(i)).0);
            // Compared with today's copy on the line at its slowest: what comes later may meet a slower one, and a faster one cannot be seen behind a queue
            // that is not there.
            let slow = was.max(copy(Line { mbit: mbit * l.times.min(1.), times: 1., ..l }, bytes, false, said, &mut Dice(i)).0);
            let w = &mut worst[(said == Said::True) as usize];
            if slow > 10. && is / slow > w.0 { *w = (is / slow, i); }
            assert!(is < slow * if said == Said::True { 2.5 } else { 4.5 } + 10., "seed {i}: {was:.1} -> {is:.1} s, {l:?} {said:?}");
        }
        println!("the worst of {n}, copies over 10 s: what was said is true {:?}, nonsense {:?}", worst[1], worst[0]);
    }
}
