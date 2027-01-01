//! Networks that do not exist: two ends, a clock of our own, and a way between them that delays, loses, slows down and goes deaf.
//! `cargo test --release -- --nocapture table` shows what a hand would feel on each of them.

use crate::{Us, core::{Core, Event}};
use std::{cmp::Reverse, collections::BinaryHeap};

const MS: Us = 1000;

struct Dice(u64);
impl Dice {
    fn roll(&mut self) -> f64 { self.0 ^= self.0 << 13; self.0 ^= self.0 >> 7; self.0 ^= self.0 << 17; (self.0 >> 11) as f64 / (1u64 << 53) as f64 }
    fn below(&mut self, n: usize) -> usize { (self.roll() * n as f64) as usize }
}

#[derive(Clone, Copy)]
struct Way { delay: Us, jitter: Us, lose: f64, burst: f64, rate: f64, room: usize, deaf: (Us, Us) }
/// one way delay, jitter, part lost, chance that the next one is lost too, Mbit/s, bytes that may wait, (every, for) deaf
const fn way(ms: f64, jitter: f64, lose: f64, burst: f64, mbit: f64, room: usize) -> Way { Way { delay: (ms * 1000.) as Us, jitter: (jitter * 1000.) as Us, lose, burst, rate: mbit / 8., room, deaf: (0, 0) } }
const fn deaf(mut w: Way) -> Way { w.deaf = (524 * MS, 93 * MS); w }

struct Net { way: [Way; 2], free: [Us; 2], last: [Us; 2], bad: [Us; 2], dice: Dice, mail: BinaryHeap<Reverse<(Us, u64, usize)>>, bags: Vec<Vec<u8>>, n: u64, dropped: u64 }
impl Net {
    fn send(&mut self, now: Us, to: usize, p: Vec<u8>) {
        let w = self.way[to];
        let lost = self.dice.roll() < if self.bad[to] > now { w.burst } else { w.lose };
        self.bad[to] = if lost { now + 6 * MS } else { 0 };
        let waiting = self.free[to].saturating_sub(now) as f64 * w.rate;
        if lost || waiting > w.room as f64 { self.dropped += 1; return; }
        self.free[to] = self.free[to].max(now) + (p.len() as f64 / w.rate) as Us;
        let mut at = self.free[to] + w.delay + (self.dice.roll() * w.jitter as f64) as Us;
        if w.deaf.0 > 0 { let x = at % w.deaf.0; if x < w.deaf.1 { at += w.deaf.1 - x; } }
        at = at.max(self.last[to]);   // in order, as nearly everywhere
        self.last[to] = at;
        self.n += 1;
        self.bags.push(p);
        self.mail.push(Reverse((at, self.n, (self.bags.len() - 1) << 1 | to)));
    }
}

struct World { now: Us, ends: [Core; 2], net: Net, looks: u64 }
impl World {
    fn new(down: Way, up: Way, seed: u64) -> World {
        let mut keys = [0; 64]; for (i, k) in keys.iter_mut().enumerate() { *k = i as u8; }
        World { now: 1_000_000, ends: [Core::new(&keys, false, 1_000_000), Core::new(&keys, true, 1_000_000)], net: Net { way: [up, down], free: [0; 2], last: [0; 2], bad: [0; 2], dice: Dice(seed * 7919 + 1), mail: BinaryHeap::new(), bags: vec![], n: 0, dropped: 0 }, looks: 0 }
    }
    fn flush(&mut self, e: usize) { while let Some(p) = self.ends[e].transmit(self.now) { self.net.send(self.now, 1 - e, p); } }
    /// Until `until`, or something came: (which end, what).
    fn step(&mut self, until: Us) -> Vec<(usize, Event)> {
        loop {
            for e in 0..2 { self.flush(e); }
            let mail = self.net.mail.peek().map_or(Us::MAX, |m| m.0.0);
            let again = [0, 1].map(|e| { let t = self.ends[e].timeout(self.now); assert!(t > self.now, "end {e} has nothing to send and looks again at once: its thread never sleeps"); t.max(self.now + 50) });
            self.looks += 1;
            let next = mail.min(again[0]).min(again[1]).min(until);
            self.now = self.now.max(next);
            while let Some(Reverse((_, _, b))) = self.net.mail.peek().filter(|m| m.0.0 <= self.now).copied() {
                self.net.mail.pop();
                let mut p = std::mem::take(&mut self.net.bags[b >> 1]);
                assert!(self.ends[b & 1].receive(self.now, &mut p));
            }
            let got: Vec<_> = (0..2).flat_map(|e| self.ends[e].events.drain(..).map(|x| (e, x)).collect::<Vec<_>>()).collect();
            if !got.is_empty() || self.now >= until { return got; }
        }
    }
}

const NETS: [(&str, Way, Way); 11] = [
    ("cable", way(0.3, 0., 0., 0., 940., 1 << 20), way(0.3, 0., 0., 0., 940., 1 << 20)),
    ("Wi-Fi", way(2., 2., 0., 0., 600., 1 << 20), way(2., 2., 0., 0., 600., 1 << 20)),
    ("Wi-Fi + AirDrop", deaf(way(2., 2., 0., 0., 600., 4 << 20)), deaf(way(2., 2., 0., 0., 600., 1 << 20))),
    ("Wi-Fi charge", way(3., 4., 0.004, 0.5, 60., 400_000), way(3., 4., 0.004, 0.5, 60., 400_000)),
    ("loin 30 ms", way(15., 0.5, 0.0002, 0., 200., 1 << 20), way(15., 0.5, 0.0002, 0., 50., 1 << 20)),
    ("loin 80 ms", way(40., 0.5, 0.001, 0., 100., 1 << 20), way(40., 0.5, 0.001, 0., 50., 1 << 20)),
    ("loin 150 ms", way(75., 1., 0.001, 0., 100., 2 << 20), way(75., 1., 0.001, 0., 50., 2 << 20)),
    ("4G", way(25., 12., 0.005, 0.2, 15., 560_000), way(25., 12., 0.005, 0.2, 5., 190_000)),
    ("4G qui tremble", way(25., 60., 0.005, 0.2, 15., 560_000), way(25., 60., 0.005, 0.2, 5., 190_000)),
    ("pourri", way(60., 40., 0.02, 0.4, 3., 110_000), way(60., 40., 0.03, 0.2, 1., 40_000)),
    ("pourri, tremble", way(30., 60., 0.02, 0.4, 3., 110_000), way(30., 60., 0.03, 0.2, 1., 40_000)),
];

fn q(l: &[f64], p: f64) -> f64 { let mut l = l.to_vec(); l.sort_by(f64::total_cmp); if l.is_empty() { f64::NAN } else { l[((l.len() - 1) as f64 * p) as usize] } }

/// The line takes less than the sound alone for a while. Once it is as before, the pictures are back soon too: what the sound took meanwhile is not theirs to pay.
#[test]
fn sound_on_a_line_too_slow() {
    for (slow, long) in [(0.25, 20), (0.1, 20), (0.3, 60), (0.25, 120)] {
        let mut back = vec![];
        for seed in 1..=10 {
            let good = way(40., 10., 0.01, 0.2, 2., 60_000);
            let mut w = World::new(good, way(40., 10., 0.01, 0.2, 0.4, 20_000), seed);
            w.ends[1].say(b'K', 0, &[]);
            let from = w.now + 5_000 * MS; let over = from + long * 1_000 * MS; let end = over + 60_000 * MS;
            let (mut beat, mut next, mut key) = (w.now, w.now, w.now); let mut seen = None;
            while w.now < end && seen.is_none() {
                w.net.way[1].rate = if w.now >= from && w.now < over { slow / 8. } else { good.rate };
                if w.now >= beat { w.ends[0].play(w.now, b'S', 0, vec![0; 200]); beat += 10 * MS; }
                if w.now >= key { w.ends[1].say(b'K', 1, &[&[0; 5]]); key += 200 * MS; }
                if w.now >= next { if w.ends[0].unsent() == 0 { let (now, n) = (w.now, (w.ends[0].pace.budget() * 50_000.).clamp(1500., 12_000.) as usize); w.ends[0].show(now, 1, false, &[&now.to_le_bytes(), &vec![1; n]]); } next += 50 * MS; }
                for (_, x) in w.step(beat.min(next).min(key).max(w.now + 1)) { if let Event::Message { kind: b'V', body, .. } = x && Us::from_le_bytes(body[..8].try_into().unwrap()) > over { seen = Some(w.now); } }
            }
            back.push(seen.map_or(f64::INFINITY, |s| (s - over) as f64 / 1e6));
        }
        println!("{slow} Mbit/s for {long} s : a new picture after {:.1} s, max {:.1}", q(&back, 0.5), q(&back, 1.));
        assert!(q(&back, 1.) < 10., "{slow} Mbit/s for {long} s");
    }
}

/// Everything arrives once, whole and in order, whatever the network does to it.
#[test]
fn nothing_missing() {
    for seed in 1..=24u64 {
        let mut d = Dice(seed);
        let bad = way(5. + d.roll() * 80., d.roll() * 30., d.roll() * 0.2, d.roll() * 0.5, 2. + d.roll() * 100., 20_000 + d.below(300_000));
        let mut w = World::new(bad, bad, seed);
        let (mut said, mut later, mut shown) = ([0u32; 2], [0u32; 2], [0u32; 3]);
        let (mut heard, mut heard_later, mut seen, mut told) = ([0u32; 2], [0u32; 2], [0i64; 3], 0);
        let mut after = std::collections::HashMap::new();
        let end = w.now + 12_000 * MS;
        let mut sent_all = 0;
        while w.now < end + 60_000 * MS {
            if w.now < end {
                for e in 0..2 {
                    for _ in 0..d.below(4) { said[e] += 1; let n = if d.roll() < 0.05 { 9000 } else { 60 }; let n = d.below(n); let b = vec![said[e] as u8; n]; w.ends[e].say(b'K', said[e], &[&b]); }
                    if d.roll() < 0.05 { later[e] += 1; let b = vec![later[e] as u8; d.below(40_000)]; w.ends[e].say_later(b'T', later[e], &[&b]); if d.roll() < 0.3 { w.ends[e].after_all(); after.insert((e, said[e] + 1), later[e]); } }
                }
                let s = d.below(3);
                if w.ends[0].unsent() < 60_000 {
                    let key = shown[s] == 0 || d.roll() < 0.02;
                    let n = if d.roll() < 0.1 { 90_000 } else { 4000 }; let n = d.below(n).max(12);
                    let mut b = vec![shown[s] as u8; n]; b[..4].copy_from_slice(&shown[s].to_le_bytes()); b[4..8].copy_from_slice(&said[0].to_le_bytes()); b[8] = key as u8;
                    shown[s] += 1;
                    w.ends[0].show(w.now, s as u32, key, &[&b[..5], &b[5..]]);
                }
            }
            let until = w.now + 1 + (d.roll() * 30_000.) as Us;
            for (e, x) in w.step(until) {
                match x {
                    Event::Message { kind: b'K', sid, body } => { assert_eq!(sid, heard[e] + 1, "seed {seed}"); assert!(body.iter().all(|b| *b == sid as u8)); heard[e] = sid;
                        if let Some(l) = after.get(&(1 - e, sid)) { assert!(heard_later[e] >= *l, "seed {seed}: before what it had to wait for"); } }
                    Event::Message { kind: b'T', sid, body } => { assert_eq!(sid, heard_later[e] + 1); assert!(body.iter().all(|b| *b == sid as u8)); heard_later[e] = sid; }
                    Event::Message { kind: b'V', sid, body } => {
                        let (n, t, key) = (u32::from_le_bytes(body[..4].try_into().unwrap()) as i64, u32::from_le_bytes(body[4..8].try_into().unwrap()), body[8] == 1);
                        let s = sid as usize;
                        assert!(n == seen[s] || key && n > seen[s], "seed {seed}: picture {n} after {}", seen[s] - 1);
                        assert!(body[9..].iter().all(|b| *b == n as u8));
                        assert!(heard[1] >= t, "seed {seed}: a picture before what was said before it");
                        (seen[s], told) = (n + 1, told + 1);
                    }
                    Event::Up => {}
                    x => panic!("{x:?}"),
                }
            }
            if w.now > end && sent_all == 0 { sent_all = w.now; }
            if w.now > end && heard == [said[1], said[0]] && heard_later == [later[1], later[0]] && (0..3).all(|s| seen[s] == shown[s] as i64) { break; }
        }
        assert_eq!((heard, heard_later), ([said[1], said[0]], [later[1], later[0]]), "seed {seed}");
        assert_eq!(seen, shown.map(|s| s as i64), "seed {seed}");
        assert!(told > 100);
    }
}

/// Copies of 1 byte to 2 MB, several behind each other so that they go round the end of the rings, with losses and a second without a network:
/// every byte is the right one, and the memory is given back.
#[test]
fn large() {
    let text = |no: u32, n: usize| -> Vec<u8> { (0..n as u32).map(|i| ((i + no).wrapping_mul(0x9e37_79b1) >> 24) as u8).collect() };
    let (mut round, mut most) = ([0; 4], 0);
    for seed in 1..=6u64 {
        let mut d = Dice(seed);
        let net = way(1. + d.roll() * 20., 2., d.roll() * 0.03, 0.2, 400., 1 << 20);
        let mut w = World::new(net, net, seed);
        let mut said = [vec![], vec![]];
        let (mut heard, mut next, start) = ([0; 2], w.now, w.now);
        while heard != [40; 2] {
            assert!(w.now < start + 60_000 * MS, "seed {seed}: {heard:?}");
            if w.now >= next && said[0].len() < 40 {
                for (e, said) in said.iter_mut().enumerate() { for _ in 0..4 {
                    let (no, n) = (said.len() as u32, 2e6f64.powf(d.roll()) as usize);
                    w.ends[e].say_later(b'T', no, &[&text(no, n)]);
                    said.push(n);
                } }
                next += 50 * MS;
            }
            let lose = if (200 * MS..1200 * MS).contains(&(w.now - start)) { 1. } else { net.lose };
            for l in &mut w.net.way { l.lose = lose; }
            let until = w.now + MS;
            for (e, x) in w.step(until) { if let Event::Message { sid, body, .. } = x {
                assert_eq!((sid, body.len()), (heard[e], said[1 - e][sid as usize]), "seed {seed}");
                assert!(body == text(sid, body.len()), "seed {seed}: {sid} is damaged");
                heard[e] += 1;
            } }
            for e in &w.ends { for (n, r) in round.iter_mut().zip(e.rings()) { *n += !r.as_slices().1.is_empty() as u32; most = most.max(r.capacity()); } }
        }
        let until = w.now + 1000 * MS;
        while w.now < until { w.step(until); }
        let kept: Vec<_> = w.ends.iter().flat_map(|e| e.rings()).map(|r| r.capacity()).collect();
        assert!(kept.iter().all(|k| *k <= 1 << 20), "seed {seed}: still {kept:?}");
    }
    assert!(most > 2 << 20 && round[1] > 100 && round[3] > 100, "never large, or never round the end: {most} {round:?}");
}

/// Nobody at the other end, or packets that go through one way only, or not any more: it is tried again and again, and the thread sleeps in between.
#[test]
fn rests() {
    let (open, shut) = (NETS[0].1, way(0.3, 0., 1., 1., 940., 1 << 20));
    for (name, down, up) in [("nobody", shut, shut), ("the Mac is not answered", shut, open), ("gone", open, open)] {
        let mut w = World::new(down, up, 1);
        if name == "gone" { let t = w.now + 2000 * MS; while w.now < t { w.step(t); } assert!(w.ends.iter().all(Core::is_up)); w.net.way = [shut; 2]; }
        let (looks, sent, t) = (w.looks, w.ends[1].counts.sent, w.now + 60_000 * MS);
        while w.now < t { w.step(t); }
        let (looks, sent) = (w.looks - looks, w.ends[1].counts.sent - sent);
        println!("{name}: 60 s, both ends together looked {looks} times, the Mac spoke {sent} times");
        assert!(looks < 600, "{name}: {looks}");
        assert!(sent >= 40, "{name}: {sent}");
    }
}

/// Not from the other end, changed on the way, or twice: nothing happens.
#[test]
fn strangers() {
    let mut w = World::new(NETS[1].1, NETS[1].2, 1);
    w.ends[1].say(b'K', 1, &[b"hello"]);
    let p = w.ends[1].transmit(w.now).unwrap();
    for i in 0..p.len() { let mut x = p.clone(); x[i] ^= 1; assert!(!w.ends[0].receive(w.now, &mut x)); }
    assert!(!w.ends[1].receive(w.now, &mut p.clone()), "its own packet sent back");
    assert!(w.ends[0].receive(w.now, &mut p.clone()));
    assert!(!w.ends[0].receive(w.now, &mut p.clone()), "twice");
    assert_eq!(w.ends[0].events.len(), 1);
}

/// Nothing gets through for a second; somebody typed meanwhile, sees nothing and waits. As soon as one end hears the other again the rest does not wait for a
/// timer: from that word to the picture of the last key, twice there and back at most. And if only the way to the Mac is dead, what the PC hears does not make
/// it send a handful of packets each time.
#[test]
fn back_after_a_cut() {
    let dead = |w: Way| Way { lose: 1., burst: 1., ..w };
    for (name, down, up) in NETS {
        let mut late = vec![];
        for seed in 1..=15u64 {
            let mut w = World::new(down, up, seed);
            let from = w.now + 2000 * MS + seed * 37 * MS; let over = from + 1000 * MS;
            let (mut next, mut said, mut pcs, mut words, mut heard) = (w.now, 0u32, vec![], 0, None);
            'w: loop {
                assert!(w.now < over + 10_000 * MS, "{name}, seed {seed}");
                w.net.way = if w.now >= from && w.now < over { [dead(up), dead(down)] } else { [up, down] };
                if w.now >= next && w.now < from + 300 * MS { said += 1; w.ends[1].say(b'K', said, &[&[0; 5]]); next += 100 * MS; }
                while pcs.first().is_some_and(|p: &(Us, u32)| p.0 <= w.now) { let n = pcs.remove(0).1; w.ends[0].show(w.now, 1, false, &[&n.to_le_bytes(), &[1; 2500]]); }
                let until = (w.now + MS).min(if w.now < from { from } else if w.now < over { over } else { Us::MAX });
                let got = w.step(until);
                let n = w.ends[0].counts.received + w.ends[1].counts.received;
                if w.now < over + down.delay.max(up.delay) { words = n; } else if n > words { heard.get_or_insert(w.now); }
                for (_, x) in got { match x {
                    Event::Message { kind: b'K', sid, .. } => pcs.push((w.now + 12 * MS, sid)),
                    Event::Message { kind: b'V', body, .. } if body[..4] == said.to_le_bytes() && let Some(h) = heard => { late.push((w.now - h) as f64 / 1000. - 12.); break 'w; }
                    _ => {}
                } }
            }
        }
        let most = (2 * (down.delay + up.delay) + down.jitter + up.jitter) as f64 / 1000. + 20.;

        let mut w = World::new(down, up, 1);
        w.ends[1].say(b'K', 0, &[]);
        let wait = |w: &mut World, ms: Us| { let t = w.now + ms * MS; while w.now < t { w.step(t); } };
        wait(&mut w, 1000);
        w.net.way[1] = dead(down);
        w.ends[0].show(w.now, 1, true, &[&[1; 900]]);
        let before = [w.ends[0].counts.sent, w.ends[0].counts.received];
        for i in 1..=20 { w.ends[1].say(b'K', i, &[&[0; 5]]); wait(&mut w, 100); }
        let [sent, words] = [w.ends[0].counts.sent - before[0], w.ends[0].counts.received - before[1]];
        println!("{name:16} : {:5.1} ms, max {:5.1}, limit {most:3.0}; one way: {words} words heard, {sent} packets sent", q(&late, 0.5), q(&late, 1.));
        assert!(q(&late, 0.5) < most, "{name}");
        assert!(sent <= 2 * words + 8, "{name}");
    }
}

/// Typed while nothing got through, and forgotten since: only what lets go arrives, and what is not a hand. Whatever part of it was there already.
#[test]
fn forgotten() {
    for seed in 0..200 {
        let mut w = World::new(NETS[1].1, NETS[1].2, seed);
        let start = w.now; while w.now < start + 50 * MS { w.step(start + 50 * MS); }
        let (ways, t) = (w.net.way, w.now);
        let mut got: Vec<u8> = vec![];
        let press = |w: &mut World, k: u8| { w.ends[1].press(b'K', 1, &[&[k, 0, 0, 0, 1]]); w.ends[1].say(b'K', 1, &[&[k, 0, 0, 0, 0]]); };
        let cut = |w: &mut World, e: usize| (w.net.way[e].lose, w.net.way[e].burst) = (1., 1.);
        let mut hear = |w: &mut World, until: Us| while w.now < until { for (e, x) in w.step(until) { if e == 0 && let Event::Message { kind: b'K', body, .. } = x { got.push(body[0] + body[4]); } } };
        // The way there or the way back goes first, a moment before the other.
        cut(&mut w, (seed % 2) as usize); press(&mut w, 10); hear(&mut w, t + (seed % 7) * MS);
        cut(&mut w, 0); cut(&mut w, 1); press(&mut w, 20); hear(&mut w, t + 6000 * MS);
        w.ends[1].forget(); w.net.way = ways; press(&mut w, 30); hear(&mut w, t + 12_000 * MS);
        let there = got.contains(&11) as usize;
        assert_eq!(got, [11, 10, 20, 31, 30][1 - there..], "{seed}");
    }
}

/// What a hand feels. A key goes to the PC, its picture is there 12 ms later; then a scroll, 60 pictures a second if there is room.
/// Pictures made small for a speed that was guessed wrong: how long until it is right?
#[test]
fn climbs() {
    for (name, down, up) in NETS {
        let mut w = World::new(down, up, 3);
        w.ends[1].say(b'K', 0, &[]);
        let t0 = w.now; let (mut next, mut there) = (t0, None);
        let real = down.rate.min(5.);
        while w.now < t0 + 8000 * MS {
            if w.now >= next { next += 16_667; let now = w.now; w.ends[0].pace.want(now, 6.); let rate = w.ends[0].pace.budget().min(0.4); w.ends[0].show(now, 1, false, &[&vec![1; (rate * 12_000.).max(1500.) as usize]]); }
            w.step(next);
            if w.now > t0 + 1000 * MS && w.ends[0].pace.rate() >= real * 0.7 && w.ends[0].pace.sure() && there.is_none() { there = Some((w.now - t0) / 1000); }
        }
        let c = w.ends[0].counts;
        println!("{name:16} : {:5.1} Mbit/s sur {:5.1}, juste apres {there:?} ms, {} ko envoyes en 8 s, {} perdus", w.ends[0].pace.rate() * 8., down.rate * 8., c.bytes_out / 1000, c.lost);
        assert!(w.ends[0].pace.rate() >= real * 0.5, "{name}");
    }
}

/// Something copied on the Mac after 5 s of typing, with a radio that is away now and then or somebody else's download: next door it does not leave at the speed of the keys, and nowhere it holds them back.
#[test]
fn copy_after_typing() {
    let slow = way(2., 3., 0., 0., 30., 3 << 20);
    let mut bad = vec![];
    // what the download makes everything wait, kB copied; ms for that, ms a key waits meanwhile
    for ((name, down, up), download, size, most, late) in [(NETS[2], 0, 500, 100., 110.), (("Wi-Fi, 30 Mbit/s", deaf(slow), deaf(slow)), 0, 4000, 1500., 120.), (("... telechargement", slow, slow), 30 * MS, 4000, 8000., 90.), (NETS[10], 0, 100, 60_000., 120.)] {
        let (mut took, mut waits) = (vec![], vec![]);
        for seed in 1..=9u64 {
            let mut w = World::new(down, up, seed);
            let copy = w.now + 5000 * MS + seed * 58 * MS;   // now here, now there between two absences
            let (mut next, mut said, mut clip, mut done) = (w.now, vec![], Some(vec![7; size * 1000]), None);
            while done.is_none_or(|d| w.now < d + 300 * MS) && w.now < copy + 60_000 * MS {
                if w.now >= copy && let Some(b) = clip.take() { w.ends[1].say_later(b'T', 0, &[&b]); }
                if w.now + 3000 * MS >= copy { w.net.way = [up, down].map(|x| Way { delay: x.delay + download, ..x }); }
                if w.now >= next { w.ends[1].say(b'K', said.len() as u32, &[&[0; 12]]); said.push(w.now); next += if w.now < copy { 130 } else { 17 } * MS; }
                let until = if w.now < copy { next.min(copy) } else { next };
                for (e, x) in w.step(until) { match x {
                    Event::Message { kind: b'K', sid, .. } if e == 0 => {
                        if w.now > copy { waits.push((w.now - said[sid as usize] - up.delay - download) as f64 / 1000.); }
                        let now = w.now; w.ends[0].show(now, 1, false, &[&[1; 2500]]);
                    }
                    Event::Message { kind: b'T', .. } => done = Some(w.now),
                    _ => {}
                } }
            }
            took.push((done.unwrap_or(w.now) - copy) as f64 / 1000.);
        }
        println!("{name:18} : {size:4} ko copies en {:5.0} ms (max {:.0}), touches pendant ce temps p95 {:4.0} max {:4.0} ms", q(&took, 0.5), q(&took, 1.), q(&waits, 0.95), q(&waits, 1.));
        if !(q(&took, 0.5) < most && q(&waits, 0.95) < late) { bad.push(name); }
    }
    assert!(bad.is_empty(), "{bad:?}");
}

#[test]
fn table() {
    println!("\n{:16} | touche -> image, en plus du trajet | defilement 6 s                                | sons perdus | image cle 400 ko", "");
    for (name, down, up) in NETS {
        let (mut extra, mut age, mut shown, mut gaps, mut keyt, mut lost_sound, mut sizes) = (vec![], vec![], 0, vec![], vec![], (0, 0), vec![]);
        for seed in 1..=6u64 {
            let mut w = World::new(down, up, seed);
            let trip = down.delay + up.delay + (down.jitter + up.jitter) / 2;
            // The window opens.
            let t0 = w.now; let big = vec![7u8; 400_000]; w.ends[0].show(w.now, 1, true, &[&big]);
            w.ends[1].say(b'K', 0, &[]);
            'k: loop { for (_, x) in w.step(t0 + 20_000 * MS) { if let Event::Message { kind: b'V', .. } = x { keyt.push((w.now - t0) as f64 / 1000.); break 'k; } } if w.now >= t0 + 20_000 * MS { keyt.push(f64::NAN); break; } }
            // Keys.
            let (mut keys, mut pcs) = (vec![], vec![]);
            let t0 = w.now + 300 * MS;
            let mut next = t0;
            while w.now < t0 + 9000 * MS {
                if w.now >= next && keys.len() < 60 { w.ends[1].say(b'K', keys.len() as u32 + 1, &[&[0; 5]]); w.ends[1].say(b'K', 0, &[&[0; 5]]); keys.push(w.now); next += 110 * MS + w.net.dice.below(50) as Us * MS; }
                while pcs.first().is_some_and(|p: &(Us, u32)| p.0 <= w.now) { let (_, n) = pcs.remove(0); let b = vec![1u8; 2500]; w.ends[0].show(w.now, 1, false, &[&n.to_le_bytes(), &b]); }
                let until = next.min(pcs.first().map_or(Us::MAX, |p| p.0)).max(w.now + 1).min(t0 + 9000 * MS);
                let until = if keys.len() >= 60 { pcs.first().map_or(t0 + 9000 * MS, |p| p.0).max(w.now + 1) } else { until };
                for (e, x) in w.step(until) { match x {
                    Event::Message { kind: b'K', sid, .. } if e == 0 && sid > 0 => pcs.push((w.now + 12 * MS, sid)),
                    Event::Message { kind: b'V', body, .. } => { let n = u32::from_le_bytes(body[..4].try_into().unwrap()) as usize; let x = (w.now - keys[n - 1]) as f64 / 1000. - 12. - trip as f64 / 1000.; if x > 60. && std::env::var("WORST").is_ok() { eprintln!("   {name} graine {seed} touche {n} : +{x:.0} ms, {:?} {:?}", w.ends[0].counts, w.ends[1].counts); } extra.push(x); }
                    _ => {}
                } }
            }
            let x_debug = seed == 1 && std::env::var("SERIES").is_ok_and(|n| n == name);
            // Scrolling, with sound.
            let t0 = w.now; let (mut next, mut last, mut beat, mut sounds, mut captured) = (t0, None::<Us>, t0, 0u32, None::<Us>);
            let mut heard = 0;
            while w.now < t0 + 6000 * MS {
                if w.now >= beat { sounds += 1; w.ends[0].play(w.now, b'S', 0, vec![0; 200]); beat += 10 * MS; }
                if w.now >= next { captured = Some(next); next += 16_667; }
                let rate = w.ends[0].pace.budget();
                if let Some(c) = captured && (w.ends[0].unsent() as f64) < rate * 4000. {
                    if rate * 16_000. < 45_000. { let now = w.now; w.ends[0].pace.want(now, 4.); }
                    let size = 45_000f64.min(rate * 16_000.).max(4000.) as usize; sizes.push(size as f64 / 1024.);
                    let b = vec![1u8; size]; w.ends[0].show(w.now, 1, false, &[&c.to_le_bytes(), &b]); captured = None;
                }
                let until = next.min(beat).min(w.now + 2 * MS).max(w.now + 1);
                for (_, x) in w.step(until) { match x {
                    Event::Message { kind: b'V', body, .. } if body.len() > 3000 => { let c = Us::from_le_bytes(body[..8].try_into().unwrap()); if c >= t0 { age.push((w.now - c) as f64 / 1000. - down.delay as f64 / 1000.); shown += 1; if x_debug && shown % 20 == 0 { let p = &w.ends[0].pace; eprintln!("   {name} t {:5} age {:4.0} file {:3.0} debit {:4.1} vol {:4} ko a partir {:4} ko", (w.now - t0) / 1000, *age.last().unwrap(), p.queue() as f64 / 1e3, p.rate() * 8., p.inflight / 1024, w.ends[0].unsent() / 1024); } if let Some(l) = last { gaps.push((w.now - l) as f64 / 1000.); } last = Some(w.now); } }
                    Event::Message { kind: b'S', .. } => heard += 1,
                    _ => {}
                } }
            }
            lost_sound = (lost_sound.0 + sounds.saturating_sub(heard), lost_sound.1 + sounds);
            if seed == 1 { let mut c = w.ends[0].counts; c.repaired = w.ends[1].counts.repaired; let p = &w.ends[0].pace; eprintln!("   {name}: rtt min {:.1} s {:.1} file {:.1} debit {:.0} Mbit/s perte {:.2} % {c:?}", p.min_rtt() as f64 / 1e3, p.srtt as f64 / 1e3, p.queue() as f64 / 1e3, p.rate() * 8., p.loss() * 100.); }
        }
        println!("{name:16} | med {:5.1} p95 {:5.1} max {:6.1} ms    | {:3.0} img/s, age med {:5.1} p95 {:5.1} max {:6.1}, {:3.0} ko | {:4.1} %      | {:5.0} ms (max {:.0})", q(&extra, 0.5), q(&extra, 0.95), q(&extra, 1.), shown as f64 / 36., q(&age, 0.5), q(&age, 0.95), q(&age, 1.), q(&sizes, 0.5), lost_sound.0 as f64 * 100. / lost_sound.1 as f64, q(&keyt, 0.5), q(&keyt, 1.));
    }
}

/// More is on its way than keys may follow, just when the first one is to be said again with the second; then it turns out to have arrived.
#[test]
fn held_back() {
    let mut w = World::new(NETS[0].1, NETS[0].2, 1);
    let press = |w: &mut World, n: u32| w.ends[1].say(b'K', n, &[&[n as u8; 30]]);
    press(&mut w, 1);
    let mut p = w.ends[1].transmit(w.now).unwrap();
    assert!(w.ends[0].receive(w.now, &mut p));
    w.now += 30 * MS;
    let mut answer = w.ends[0].transmit(w.now).unwrap();
    press(&mut w, 2);
    w.ends[1].pace.inflight += 4 << 20;
    while w.ends[1].transmit(w.now).is_some() {}
    assert!(w.ends[1].receive(w.now, &mut answer));
    w.ends[1].pace.inflight -= 4 << 20;
    let mut heard = vec![];
    for n in 3..=5 {
        press(&mut w, n);
        let until = w.now + 300 * MS;
        while w.now < until { for (e, x) in w.step(until) { if let Event::Message { kind: b'K', sid, body } = x { assert!(e == 0 && body == [sid as u8; 30]); heard.push(sid); } } }
    }
    assert_eq!(heard, [1, 2, 3, 4, 5]);
}

/// Large copies both ways while both ends keep talking, on fast networks that go deaf: everything is there afterwards, once, whole and in order.
#[test]
fn talk_during_copies() {
    let copy: Vec<u8> = (0..16_000_000u32).map(|i| (i ^ i >> 8 ^ i >> 16) as u8).collect();
    let mut most = 0;
    for seed in 1..=6u64 {
        let mut d = Dice(seed * 31);
        let mut net = way(1. + d.roll() * 20., d.roll() * 4., d.roll() * 0.004, d.roll() * 0.5, 300. + d.roll() * 600., 4 << 20);
        net.deaf = ((300. + d.roll() * 400.) as Us * MS, (60. + d.roll() * 80.) as Us * MS);
        let mut w = World::new(net, net, seed);
        let (mut said, mut heard, mut copied) = ([0u32; 2], [0u32; 2], [0; 2]);
        let start = w.now + 1000 * MS;
        let (end, mut next, mut began) = (start + 2000 * MS, [w.now; 2], false);
        while w.now < end + 20_000 * MS && (w.now < end || heard != [said[1], said[0]] || copied != [1; 2]) {
            for e in 0..2 { if w.now >= next[e] && w.now < end {
                said[e] += 1; next[e] = w.now + (d.roll() * 40_000.) as Us;
                let b = vec![said[e] as u8; d.below(60)]; w.ends[e].say(b'K', said[e], &[&b]);
            } }
            if w.now >= start && !began { began = true; for e in 0..2 { w.ends[e].say_later(b'T', 1, &[&copy]); } }
            let until = if w.now < end { next[0].min(next[1]).max(w.now + 1) } else { w.now + 100 * MS };
            for (e, x) in w.step(until) { match x {
                Event::Message { kind: b'K', sid, body } => { assert_eq!(sid, heard[e] + 1, "seed {seed}"); assert!(body.iter().all(|b| *b == sid as u8), "seed {seed}"); heard[e] = sid; }
                Event::Message { kind: b'T', body, .. } => { assert!(body == copy, "seed {seed}"); copied[e] += 1; }
                Event::Up => {}
                x => panic!("{x:?}"),
            } }
            most = most.max(w.ends[0].pace.inflight).max(w.ends[1].pace.inflight);
        }
        assert_eq!((heard, copied), ([said[1], said[0]], [1; 2]), "seed {seed}");
    }
    assert!(most > 4 << 20, "never more on its way than lane 0 may follow: {most}");
}
