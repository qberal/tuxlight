//! Between macOS and the folder of the PC (linux/src/share.rs), on the Mac's side of SSH. Everything goes through as it is, but one question.
//!
//! For each file it shows, macOS wants to know whether there is a `._name` beside it. In a small folder it sees that in the list; beyond
//! about 1,375 files it asks for each of them, one after the other: 20,000 files at 30 ms from the PC take 20 minutes. Whoever has just seen the
//! whole list go by knows that there is none. Only that is answered here, and only without a doubt:
//!   - the list went by from its beginning to its end and the folder is still the same, for as long as macOS itself would believe it;
//!   - no `._name` of that name was in the list nor in anything asked through here: the PC keeps those of the Mac in memory, and does not list them.
//! When the list is long, macOS asks about its beginning before reading its end: the names that follow are then asked for here, with each question.

use std::{
    collections::HashMap,
    fs, hash::{DefaultHasher, Hash, Hasher},
    io::{self, Read, Write},
    os::{fd::AsRawFd, unix::{fs::PermissionsExt, net::{UnixListener, UnixStream}}},
    sync::{Arc, Mutex, MutexGuard, atomic::{AtomicU64, Ordering::Relaxed}},
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

/// `acdirmin` and `acdirmax` of mac/Files.swift: macOS believes what it knows of a folder for a tenth of its age, within these seconds.
const BELIEVED: (u64, u64) = (1, 5);
/// Linux dates changes in steps, of 10 ms at most: two in the same one look like one. A list read later than that after the last change misses none.
const STEP: u64 = 20_000;
/// Folders remembered, questions on their way, bytes in a message (macOS and the PC stop at 256 KB of content).
const FOLDERS: usize = 1024;
const ASKED: usize = 4096;
const LONGEST: usize = 1 << 20;
const LAST: u32 = 1 << 31;

/// Of a folder: kind, mode, links, owner, group, size, used, device, disk, number, then when it was read, changed, changed in any way.
type Attr = [u8; 84];
fn same(a: &Attr, b: &Attr) -> bool { a[..60] == b[..60] && a[68..] == b[68..] }

struct In<'a>(&'a [u8]);
impl<'a> In<'a> {
    fn take(&mut self, n: usize) -> Option<&'a [u8]> { let (a, b) = self.0.split_at_checked(n)?; self.0 = b; Some(a) }
    fn u32(&mut self) -> Option<u32> { Some(u32::from_be_bytes(self.take(4)?.try_into().ok()?)) }
    fn u64(&mut self) -> Option<u64> { Some(u64::from_be_bytes(self.take(8)?.try_into().ok()?)) }
    fn bytes(&mut self) -> Option<&'a [u8]> { let n = self.u32()? as usize; let b = self.take(n)?; self.take(n.next_multiple_of(4) - n)?; Some(b) }
    fn handle(&mut self) -> Option<u64> { Some(u64::from_be_bytes(self.bytes()?.try_into().ok()?)) }
    /// Some(None): the PC did not say.
    fn attr(&mut self) -> Option<Option<Attr>> { Some(if self.u32()? != 0 { Some(self.take(84)?.try_into().ok()?) } else { None }) }
}

/// The `._` names that ever went by, a bit for each. Two names may share one: the PC is then asked once too often, that is all.
struct Seen(Vec<AtomicU64>);
impl Seen {
    fn new() -> Seen { Seen((0..1 << 17).map(|_| AtomicU64::new(0)).collect()) }
    fn add(&self, bit: Option<usize>) { if let Some(b) = bit { self.0[b / 64].fetch_or(1 << (b % 64), Relaxed); } }
    fn has(&self, bit: usize) -> bool { self.0[bit / 64].load(Relaxed) >> (bit % 64) & 1 != 0 }
    fn all(&self) { for w in &self.0 { w.store(u64::MAX, Relaxed); } }
    /// None: not a `._` name, or one the PC has something else to say about. Accents have two spellings for one file: all these names count as one.
    fn bit(&self, folder: u64, name: &[u8]) -> Option<usize> {
        if !name.starts_with(b"._") || name.len() > 255 || name.iter().any(|c| matches!(c, 0 | b'/')) { return None; }
        let mut h = DefaultHasher::new();
        (folder, if name.is_ascii() { name } else { &[] }).hash(&mut h);
        Some((h.finish() % (self.0.len() as u64 * 64)) as usize)
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum List {
    Unknown,
    /// As far as this place in this reading (0: to be read again, here); or the PC was already asked for what follows.
    Until(u64, u64), Asked(u64, u64),
    Whole,
}
/// `since`: when it was first heard of as it is, which also tells one state from another.
struct Folder { attr: Attr, since: u64, heard: u64, list: List }
impl Folder {
    /// A list asked for now would miss nothing.
    fn settled(&self, now: u64) -> Option<u64> { now.checked_sub(self.since).is_some_and(|t| t >= STEP).then_some(self.since) }
    /// macOS would still believe it.
    fn current(&self, now: u64) -> bool {
        let changed = u32::from_be_bytes([self.attr[68], self.attr[69], self.attr[70], self.attr[71]]) as u64;
        now.checked_sub(self.heard).is_some_and(|t| t < ((now / 1_000_000).saturating_sub(changed) / 10).clamp(BELIEVED.0, BELIEVED.1) * 1_000_000)
    }
}

/// A question on its way to the PC. `settled`: see `Folder`, when its list was asked for.
#[derive(Default)]
struct Question { call: u32, ours: bool, folder: u64, other: u64, bit: Option<usize>, from: u64, reading: u64, settled: Option<u64> }

#[derive(PartialEq, Debug)]
enum Then { Pass, Answer(Vec<u8>), AskFirst(Vec<u8>) }

/// What one connection knows. Times in µs since 1970.
struct Known { seen: Arc<Seen>, folders: HashMap<u64, Folder>, asked: HashMap<u32, Question> }
impl Known {
    fn new(seen: Arc<Seen>) -> Known { Known { seen, folders: HashMap::new(), asked: HashMap::new() } }

    /// A question of the Mac, before it leaves. One that is not understood could name anything.
    fn question(&mut self, m: &[u8], now: u64) -> Then { self.read_question(m, now).unwrap_or_else(|| { self.seen.all(); Then::Pass }) }
    fn read_question(&mut self, m: &[u8], now: u64) -> Option<Then> {
        let mut i = In(m);
        let (id, kind, _, program, version, call) = (i.u32()?, i.u32()?, i.u32()?, i.u32()?, i.u32()?, i.u32()?);
        if kind != 0 { return None; }
        for _ in 0..2 { i.u32()?; i.bytes()?; }
        // Not about files, or about what is in them.
        if (program, version) != (100003, 3) || matches!(call, 0 | 5..=7 | 21) { return Some(Then::Pass); }
        let (head, args) = (m.len() - i.0.len(), i.0);
        let mut q = Question { call, folder: i.handle()?, ..Default::default() };
        let mut then = Then::Pass;
        match call {
            3 => {
                q.bit = self.seen.bit(q.folder, i.bytes()?);
                if let Some(b) = q.bit && !self.seen.has(b) && let Some(f) = self.folders.get_mut(&q.folder) && f.current(now) {
                    match f.list {
                        // Accepted, done, no such file, nothing about the folder: macOS will ask how it is when it wants to know.
                        List::Whole => return Some(Then::Answer([id, 1, 0, 0, 0, 0, 2, 0].iter().flat_map(|v| v.to_be_bytes()).collect())),
                        List::Until(from, reading) if from != 0 || f.settled(now).is_some() => {
                            f.list = List::Asked(from, reading);
                            let mine = id ^ LAST; // macOS counts one by one, it is far from there
                            let mut a = [&mine.to_be_bytes(), &m[4..20], &16u32.to_be_bytes(), &m[24..head], &args[..12]].concat();
                            for v in [from, reading] { a.extend(v.to_be_bytes()); }
                            a.extend((256u32 << 10).to_be_bytes());
                            self.asked.insert(mine, Question { call: 16, ours: true, folder: q.folder, from, reading, settled: f.settled(now), ..Default::default() });
                            then = Then::AskFirst(a);
                        }
                        _ => {}
                    }
                }
            }
            8..=11 => self.seen.add(self.seen.bit(q.folder, i.bytes()?)),
            14 => { i.bytes()?; q.other = i.handle()?; self.seen.add(self.seen.bit(q.other, i.bytes()?)); }
            15 => { q.other = i.handle()?; self.seen.add(self.seen.bit(q.other, i.bytes()?)); }
            16 | 17 => { (q.from, q.reading) = (i.u64()?, i.u64()?); q.settled = self.folders.get(&q.folder).and_then(|f| f.settled(now)); }
            1 | 2 | 4 | 12 | 13 | 18..=20 => {}
            _ => return None,
        }
        if self.asked.len() >= ASKED { self.asked.clear(); self.folders.clear(); } // a PC that never answers
        self.asked.insert(id, q);
        Some(then)
    }

    /// An answer of the PC, before the Mac hears it. False: it was for us.
    fn answer(&mut self, m: &[u8], now: u64) -> bool {
        let Some(q) = In(m).u32().and_then(|id| self.asked.remove(&id)) else { return true };
        if self.read_answer(&q, m, now).is_none() { self.folders.clear(); }
        !q.ours
    }
    fn read_answer(&mut self, q: &Question, m: &[u8], now: u64) -> Option<()> {
        let mut i = In(m);
        if (i.u64()? as u32, i.u32()?) != (1, 0) { return None; }
        i.u32()?; i.bytes()?;
        if i.u32()? != 0 { return None; }
        let (ok, i) = (i.u32()? == 0, &mut i);
        match q.call {
            1 => { let a = if ok { Some(i.take(84)?.try_into().ok()?) } else { None }; self.folder(q.folder, a, now, true); }
            3 => {
                if ok { self.seen.add(q.bit); let (h, a) = (i.handle()?, i.attr()?); self.folder(h, a, now, true); }
                self.folder(q.folder, i.attr()?, now, true);
            }
            8..=11 => {
                if ok { let h = if i.u32()? != 0 { i.handle()? } else { 0 }; let a = i.attr()?; self.folder(h, a, now, true); }
                self.changed(q.folder, i, now)?;
            }
            2 | 12 | 13 => self.changed(q.folder, i, now)?,
            14 => { self.changed(q.folder, i, now)?; self.changed(q.other, i, now)?; }
            15 => { i.attr()?; self.changed(q.other, i, now)?; }
            16 | 17 => return self.page(q, ok, i, now),
            _ => self.folder(q.folder, i.attr()?, now, true),
        }
        Some(())
    }
    /// How a folder is, in any answer. `new`: worth remembering if it was not known.
    fn folder(&mut self, id: u64, a: Option<Attr>, now: u64, new: bool) {
        match (self.folders.get_mut(&id), a) {
            (_, None) => { self.folders.remove(&id); }
            (Some(f), Some(a)) => { if !same(&f.attr, &a) { (f.since, f.list) = (now, List::Unknown); } (f.attr, f.heard) = (a, now); }
            (None, Some(a)) if new && a[..4] == [0, 0, 0, 2] => {
                if self.folders.len() >= FOLDERS && let Some(old) = self.folders.iter().min_by_key(|f| f.1.heard).map(|f| *f.0) { self.folders.remove(&old); }
                self.folders.insert(id, Folder { attr: a, since: now, heard: now, list: List::Unknown });
            }
            _ => {}
        }
    }
    /// The same after something was done in it: how it was, how it is.
    fn changed(&mut self, id: u64, i: &mut In, now: u64) -> Option<()> { if i.u32()? != 0 { i.take(24)?; } let a = i.attr()?; self.folder(id, a, now, true); Some(()) }

    fn page(&mut self, q: &Question, ok: bool, i: &mut In, now: u64) -> Option<()> {
        self.folder(q.folder, i.attr()?, now, true);
        if !ok { self.folders.remove(&q.folder); return Some(()); }
        let (reading, mut last) = (i.u64()?, q.from);
        while i.u32()? != 0 {
            i.u64()?;
            self.seen.add(self.seen.bit(q.folder, i.bytes()?));
            last = i.u64()?;
            if q.call == 17 { let a = i.attr()?; if i.u32()? != 0 { let h = i.handle()?; if a.is_some() { self.folder(h, a, now, false); } } }
        }
        let end = i.u32()? != 0;
        let Some(f) = self.folders.get_mut(&q.folder) else { return Some(()) };
        let place = match f.list { List::Whole => return Some(()), List::Unknown => (0, 0), List::Until(a, b) | List::Asked(a, b) => (a, b) };
        // Not what was missing; or nothing at all, not even `.`: the PC may not look inside.
        if (q.from, q.reading) != place || last == 0 { return Some(()); }
        f.list = if q.from == 0 && q.settled != Some(f.since) { List::Until(0, 0) } else if end { List::Whole } else { List::Until(last, reading) };
        Some(())
    }
}

/// One message with its length before it, as it travels. The room is kept from one to the next.
fn read(s: &mut UnixStream, b: &mut Vec<u8>) -> io::Result<usize> {
    let mut n = 4;
    loop { // a message may come in several pieces
        let mut h = [0; 4];
        s.read_exact(&mut h)?;
        let (last, more) = (u32::from_be_bytes(h) & LAST != 0, (u32::from_be_bytes(h) & !LAST) as usize);
        if n + more > LONGEST { return Err(io::ErrorKind::InvalidData.into()); }
        if b.len() < n + more { b.resize(n + more, 0); }
        s.read_exact(&mut b[n..n + more])?;
        n += more;
        if last { b[..4].copy_from_slice(&((n - 4) as u32 | LAST).to_be_bytes()); return Ok(n); }
    }
}
fn now() -> u64 { SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_micros() as u64 }
fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> { m.lock().unwrap_or_else(|e| e.into_inner()) }
fn hang_up(a: &UnixStream, b: &UnixStream) { for s in [a, b] { let _ = s.shutdown(std::net::Shutdown::Both); } }

/// One connection of macOS, until one of the two ends it.
fn serve(mut mac: UnixStream, to: &str, seen: Arc<Seen>) -> io::Result<()> {
    let mut pc = UnixStream::connect(to)?;
    crate::wire::set(pc.as_raw_fd(), libc::SOL_SOCKET, libc::SO_SNDBUF, 512 << 10); // macOS gives 8 KB: SSH would be woken 32 times for one write
    let known = Arc::new(Mutex::new(Known::new(seen)));
    let back = Arc::new(Mutex::new(mac.try_clone()?)); // answers of the PC and ours, one at a time
    let (mut from, mac2, known2, back2) = (pc.try_clone()?, mac.try_clone()?, known.clone(), back.clone());
    thread::Builder::new().name("files".into()).spawn(move || {
        let mut b = vec![];
        let mut one = || { let n = read(&mut from, &mut b)?; if lock(&known2).answer(&b[4..n], now()) { lock(&back2).write_all(&b[..n])?; } io::Result::Ok(()) };
        while one().is_ok() {}
        hang_up(&from, &mac2);
    })?;
    let mut b = vec![];
    let mut one = || {
        let n = read(&mut mac, &mut b)?;
        let then = lock(&known).question(&b[4..n], now());
        match then {
            Then::Answer(a) => return send(&mut lock(&back), &a),
            Then::AskFirst(a) => send(&mut pc, &a)?,
            Then::Pass => {}
        }
        pc.write_all(&b[..n])
    };
    while one().is_ok() {}
    hang_up(&mac, &pc);
    Ok(())
}
fn send(s: &mut UnixStream, m: &[u8]) -> io::Result<()> { s.write_all(&[&(m.len() as u32 | LAST).to_be_bytes(), m].concat()) }

/// From now on at `path`, instead of `to`. A new PC, or the same one again: the one before stops listening.
pub fn start(path: &str, to: &str) -> io::Result<()> {
    static TURN: AtomicU64 = AtomicU64::new(0);
    let turn = TURN.fetch_add(1, Relaxed) + 1;
    let _ = UnixStream::connect(path); // it looks up, and sees that it is over
    let _ = fs::remove_file(path);
    let l = UnixListener::bind(path)?;
    fs::set_permissions(path, fs::Permissions::from_mode(0o600))?;
    let (to, seen) = (Arc::<str>::from(to), Arc::new(Seen::new()));
    thread::Builder::new().name("files".into()).spawn(move || for s in l.incoming() {
        if TURN.load(Relaxed) != turn { return; }
        let Ok(s) = s else { thread::sleep(Duration::from_secs(1)); continue };
        let (to, seen) = (to.clone(), seen.clone());
        let _ = thread::Builder::new().name("files".into()).spawn(move || serve(s, &to, seen));
    })?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const START: u64 = 2_000_000_000; // seconds
    fn words(v: &[u32]) -> Vec<u8> { v.iter().flat_map(|v| v.to_be_bytes()).collect() }
    fn text(s: &str) -> Vec<u8> { let mut o = words(&[s.len() as u32]); o.extend(s.as_bytes()); o.resize(o.len().next_multiple_of(4), 0); o }
    fn handle(h: u64) -> Vec<u8> { [&words(&[8])[..], &h.to_be_bytes()].concat() }
    /// A folder last changed at this second.
    fn attr(changed: u64) -> Vec<u8> { let mut a = words(&[1, 2, 0o755]); a.resize(4 + 68, 0); a.extend(words(&[changed as u32, 0, changed as u32, 0])); a }
    fn same_after(changed: u64) -> Vec<u8> { [words(&[0]), attr(changed)].concat() }

    /// Both ends, and what goes by between them.
    struct Line { known: Known, now: u64, id: u32 }
    impl Line {
        fn new() -> Line { Line { known: Known::new(Arc::new(Seen::new())), now: START * 1_000_000, id: 7 } }
        fn ask(&mut self, call: u32, args: &[Vec<u8>]) -> Then { self.id += 1; let m = [words(&[self.id, 0, 2, 100003, 3, call, 1]), text("whoever"), words(&[0, 0]), args.concat()].concat(); self.known.question(&m, self.now) }
        fn answered(&mut self, id: u32, status: u32, rest: &[Vec<u8>]) -> bool { let m = [words(&[id, 1, 0, 0, 0, 0, status]), rest.concat()].concat(); self.known.answer(&m, self.now) }
        fn both(&mut self, call: u32, args: &[Vec<u8>], status: u32, rest: &[Vec<u8>]) { assert_eq!(self.ask(call, args), Then::Pass); assert!(self.answered(self.id, status, rest)); }
        /// The Mac asks how the folder is, and goes on a little later.
        fn look_at(&mut self, folder: u64, changed: u64) { self.both(1, &[handle(folder)], 0, &[attr(changed)[4..].to_vec()]); self.now += STEP; }
        fn page(from: u64, names: &[&str], end: bool, plus: bool) -> Vec<u8> {
            let mut o = 77u64.to_be_bytes().to_vec();
            for (i, n) in names.iter().enumerate() { o.extend([words(&[1, 0, 5]), text(n), (from + i as u64 + 1).to_be_bytes().to_vec()].concat()); if plus { o.extend(words(&[0, 0])); } }
            o.extend(words(&[0, end as u32])); o
        }
        fn list(&mut self, folder: u64, from: u64, names: &[&str], end: bool, changed: u64) {
            let reading = if from == 0 { 0 } else { 77u64 };
            self.both(17, &[handle(folder), from.to_be_bytes().to_vec(), reading.to_be_bytes().to_vec(), words(&[1000, 1000])], 0, &[attr(changed), Line::page(from, names, end, true)]);
        }
        fn opened(&mut self, folder: u64, names: &[&str]) { self.look_at(folder, 1000); self.list(folder, 0, names, true, 1000); }
        /// Answered here: there is none.
        fn none(&mut self, folder: u64, name: &str) -> bool {
            let t = self.ask(3, &[handle(folder), text(name)]);
            if let Then::Answer(a) = &t { assert_eq!(*a, words(&[self.id, 1, 0, 0, 0, 0, 2, 0])); }
            matches!(t, Then::Answer(_))
        }
    }

    #[test]
    fn only_what_a_whole_list_says() {
        let mut l = Line::new();
        assert!(!l.none(5, "._a"));
        l.opened(5, &[".", "..", "a", "._b", "b"]);
        assert!(l.none(5, "._a"));
        for n in ["._b", "a", "c", ".DS_Store", "._", "._/", &format!("._{}", "x".repeat(254))] { assert_eq!(l.none(5, n), n == "._", "{n}"); }
        assert!(!l.none(6, "._a"));
        // A list that begins in the middle, one of a folder nobody had looked at, one that cannot even see itself.
        let mut l = Line::new(); l.look_at(5, 1000); l.list(5, 3, &["c"], true, 1000); assert!(!l.none(5, "._a"));
        let mut l = Line::new(); l.list(5, 0, &[".", "a"], true, 1000); assert!(!l.none(5, "._a"));
        let mut l = Line::new(); l.opened(5, &[]); assert!(!l.none(5, "._a"));
        // It changed while it was read.
        let mut l = Line::new(); l.look_at(5, 1000); l.list(5, 0, &[".", "a"], true, 1001); assert!(!l.none(5, "._a"));
        let mut l = Line::new(); l.look_at(5, 1000); l.list(5, 0, &[".", "a"], false, 1000); l.list(5, 2, &["b"], true, 1001); assert!(!l.none(5, "._a"));
    }
    /// The PC does not list the `._` files of the Mac: every way to make one counts, from the moment it is asked for.
    #[test]
    fn never_one_that_was_made() {
        let set = || words(&[0; 7]);
        let mut l = Line::new(); l.opened(5, &[".", "a"]); l.opened(6, &[".", "z"]);
        for (n, call, args) in [
            ("._made", 8, vec![handle(5), text("._made"), set()]), ("._folder", 9, vec![handle(5), text("._folder"), set()]), ("._link", 10, vec![handle(5), text("._link"), set(), text("a")]),
            ("._renamed", 14, vec![handle(5), text("._a"), handle(5), text("._renamed")]), ("._real", 14, vec![handle(6), text("z"), handle(5), text("._real")]), ("._hard", 15, vec![handle(9), handle(5), text("._hard")]),
        ] {
            assert!(l.none(5, n), "{n}");
            assert_eq!(l.ask(call, &args), Then::Pass);
            assert!(!l.none(5, n), "{n}");
        }
        assert!(l.none(6, "._renamed") && l.none(5, "._other"));
        // Still so after a new connection and a new list.
        let mut again = Line::new(); again.known = Known::new(l.known.seen.clone()); assert!(!again.none(5, "._other"));
        again.opened(5, &[".", "a"]); assert!(again.none(5, "._other") && !again.none(5, "._made"));
        // One the PC knows about although no list had it.
        l.look_at(5, 1001); assert_eq!(l.ask(3, &[handle(5), text("._late")]), Then::Pass); let id = l.id;
        assert!(l.answered(id, 0, &[handle(40), attr(1), attr(1001)])); l.list(5, 0, &[".", "a"], true, 1001); assert!(l.none(5, "._other") && !l.none(5, "._late"));
    }
    #[test]
    fn accents_have_two_spellings() {
        let mut l = Line::new(); l.opened(5, &[".", "été"]);
        assert!(l.none(5, "._été") && l.none(5, "._e\u{301}te\u{301}"));
        l.ask(8, &[handle(5), text("._é"), words(&[0; 7])]);
        assert!(!l.none(5, "._e\u{301}") && l.none(5, "._e"));
    }
    #[test]
    fn as_long_as_macos_would() {
        let mut l = Line::new(); l.opened(5, &[".", "a"]);
        l.now += 4_900_000 - STEP; assert!(l.none(5, "._a"));
        l.now += 200_000; assert!(!l.none(5, "._a")); // 5 s, although the folder is old
        l.look_at(5, 1000); assert!(l.none(5, "._a")); // unchanged: good for 5 more
        l.now -= 60_000_000; assert!(!l.none(5, "._a")); // the clock was set
        let mut l = Line::new(); l.look_at(5, START - 1); l.list(5, 0, &[".", "a"], true, START - 1);
        l.now += 900_000 - STEP; assert!(l.none(5, "._a"));
        l.now += 200_000; assert!(!l.none(5, "._a")); // 1 s for one that has just changed
    }
    /// Whatever the answer it is in, a folder that is not the same any more has to be listed again.
    #[test]
    fn a_change_is_seen_everywhere() {
        let new = || attr(1500); let after = || same_after(1500);
        for (call, args, status, rest) in [
            (1, vec![handle(5)], 0, vec![new()[4..].to_vec()]), (1, vec![handle(5)], 70, vec![]), (2, vec![handle(5)], 0, vec![after()]), (3, vec![handle(5), text("x")], 2, vec![new()]), (3, vec![handle(5), text("x")], 2, vec![words(&[0])]),
            (3, vec![handle(1), text("five")], 0, vec![handle(5), new(), attr(1)]), (4, vec![handle(5), words(&[63])], 0, vec![new(), words(&[63])]), (8, vec![handle(5), text("x")], 0, vec![words(&[1]), handle(9), attr(1), after()]),
            (12, vec![handle(5), text("x")], 0, vec![after()]), (13, vec![handle(5), text("x")], 66, vec![after()]), (14, vec![handle(1), text("x"), handle(5), text("x")], 0, vec![same_after(1), after()]),
            (14, vec![handle(5), text("x"), handle(1), text("x")], 0, vec![after(), same_after(1)]), (15, vec![handle(9), handle(5), text("x")], 0, vec![attr(1), after()]), (18, vec![handle(5)], 0, vec![new()]),
            (16, vec![handle(5), vec![0; 16], words(&[1000])], 0, vec![new(), Line::page(0, &["."], false, false)]),
            (17, vec![handle(1), vec![0; 16], words(&[1000, 1000])], 0, vec![attr(1), 77u64.to_be_bytes().to_vec(), words(&[1, 0, 5]), text("five"), vec![0; 8], new(), words(&[1]), handle(5), words(&[0, 1])]),
        ] {
            let mut l = Line::new(); l.opened(5, &[".", "a"]); assert!(l.none(5, "._a"));
            l.both(call, &args, status, &rest);
            assert!(!l.none(5, "._a"), "call {call}");
        }
    }
    #[test]
    fn reads_on_when_the_list_is_long() {
        let mut l = Line::new(); l.look_at(5, 1000); l.list(5, 0, &[".", "a"], false, 1000);
        let Then::AskFirst(m) = l.ask(3, &[handle(5), text("._a")]) else { panic!() };
        let mine = l.id ^ LAST; let asked = l.id;
        assert_eq!(m, [words(&[mine, 0, 2, 100003, 3, 16, 1]), text("whoever"), words(&[0, 0]), handle(5), 2u64.to_be_bytes().to_vec(), 77u64.to_be_bytes().to_vec(), words(&[262144])].concat());
        assert_eq!(l.ask(3, &[handle(5), text("._b")]), Then::Pass); // once is enough
        assert!(!l.answered(mine, 0, &[attr(1000), Line::page(2, &["b", "._c"], false, false)])); // not for the Mac
        assert!(l.answered(asked, 2, &[attr(1000)]));
        let Then::AskFirst(_) = l.ask(3, &[handle(5), text("._b")]) else { panic!() };
        assert!(!l.answered(l.id ^ LAST, 0, &[attr(1000), Line::page(4, &["d"], true, false)]));
        assert!(l.none(5, "._a") && l.none(5, "._d") && !l.none(5, "._c"));
        // Listed so soon after a change that another could look the same: the names are read again, when that is over.
        let mut l = Line::new(); l.look_at(5, 1000); l.now -= STEP / 2; l.list(5, 0, &[".", "a"], true, 1000);
        assert_eq!(l.ask(3, &[handle(5), text("._a")]), Then::Pass); l.now += STEP;
        let Then::AskFirst(m) = l.ask(3, &[handle(5), text("._a")]) else { panic!() }; assert_eq!(m[m.len() - 20..m.len() - 4], [0; 16]);
        assert!(!l.answered(l.id ^ LAST, 0, &[attr(1000), Line::page(0, &[".", "a", "._b"], true, false)])); assert!(l.none(5, "._a") && !l.none(5, "._b"));
        // The PC has forgotten this reading.
        let mut l = Line::new(); l.look_at(5, 1000); l.list(5, 0, &[".", "a"], false, 1000); l.ask(3, &[handle(5), text("._a")]);
        assert!(!l.answered(l.id ^ LAST, 10003, &[attr(1000)])); assert_eq!(l.ask(3, &[handle(5), text("._a")]), Then::Pass);
    }
    /// Cut anywhere, or changed: never a panic (it would take the app with it), and nothing is said after what was not understood.
    #[test]
    fn what_is_not_understood() {
        let mut l = Line::new(); l.opened(5, &[".", "a"]);
        l.known.question(&words(&[1, 0, 2, 100003, 3, 8]), l.now); assert!(!l.none(5, "._a"));
        let mut l = Line::new(); l.opened(5, &[".", "a"]); l.ask(1, &[handle(1)]); l.answered(l.id, 0, &[vec![1, 2]]); assert!(!l.none(5, "._a"));
        let mut x = 1u64;
        for call in 0..24 { for n in 0..200 {
            let mut l = Line::new(); l.opened(5, &[".", "a"]);
            let mut m = [words(&[9, 0, 2, 100003, 3, call, 1]), text("whoever"), words(&[0, 0]), handle(5), text("._a"), handle(5), text("._b"), words(&[1; 9])].concat(); m.truncate(n);
            let mut a = [words(&[9, 1, 0, 0, 0, 0, n as u32 % 2]), attr(1000), handle(5), attr(1000), Line::page(0, &["a", "._b"], true, true), attr(1000)].concat();
            for _ in 0..n % 4 { x = x.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407); let at = 28 + (x >> 33) as usize % (a.len() - 28); a[at] = (x >> 25) as u8; }
            l.known.question(&m, l.now); l.known.question(&[words(&[9, 0, 2, 100003, 3, call, 1]), text("w"), words(&[0, 0]), handle(5), text("x"), handle(5), text("y"), vec![0; 40]].concat(), l.now);
            if n % 5 == 0 { a.truncate(n); }
            l.known.answer(&a, l.now);
        } }
    }
    #[test]
    fn never_more_than_so_much() {
        let mut l = Line::new();
        for i in 0..5000 { l.now += 1; l.look_at(i, 1000); }
        assert!(l.known.folders.len() <= FOLDERS && l.known.folders.contains_key(&4999));
        for i in 0..5000 { l.ask(1, &[handle(i)]); }
        assert!(l.known.asked.len() <= ASKED);
    }

    /// Through sockets: all goes by unchanged, in order, long or in pieces; who hangs up on one side does on the other; twice in a row.
    #[test]
    fn through() {
        let at = |n: &str| format!("{}/tl-files-{n}-{}", std::env::temp_dir().display(), std::process::id());
        let (near, far) = (at("a"), at("b"));
        let pc = UnixListener::bind(&far).unwrap();
        for _ in 0..2 {
            start(&near, &far).unwrap();
            let mut mac = UnixStream::connect(&near).unwrap();
            let mut there = pc.incoming().flatten().find(|s| { s.set_read_timeout(Some(Duration::from_secs(5))).unwrap(); true }).unwrap();
            mac.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
            let (mut b, long) = (vec![], [words(&[3, 0, 2, 100003, 3, 7]), vec![9; 300_000]].concat());
            send(&mut mac, b"anything").unwrap();
            mac.write_all(&[words(&[2]), b"in".to_vec(), words(&[LAST | 7]), b" pieces".to_vec()].concat()).unwrap();
            let l = long.clone(); let mut m = mac.try_clone().unwrap(); let t = thread::spawn(move || send(&mut m, &l).unwrap());
            for expected in [&b"anything"[..], b"in pieces", &long] { let n = read(&mut there, &mut b).unwrap(); assert!(&b[4..n] == expected); }
            t.join().unwrap();
            let l = long.clone(); let mut p = there.try_clone().unwrap(); let t = thread::spawn(move || { send(&mut p, &l).unwrap(); send(&mut p, b"end").unwrap() });
            for expected in [&long[..], b"end"] { let n = read(&mut mac, &mut b).unwrap(); assert!(&b[4..n] == expected); }
            t.join().unwrap();
            there.shutdown(std::net::Shutdown::Both).unwrap();
            assert!(read(&mut mac, &mut b).is_err());
            let _ = (send(&mut mac, b"too late"), send(&mut mac, b"too late")); // no signal for that
        }
        assert!(start(&"x".repeat(200), &far).is_err());
        for p in [near, far] { let _ = fs::remove_file(p); }
    }
}
