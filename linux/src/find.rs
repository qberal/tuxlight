//! The files of the home folder by their name, for Spotlight on the Mac: the last ones used, then those that hold the words being typed.
//! GNOME has an index of its own (Tracker), but not on every PC, and it only knows a few folders.

use serde_json::{Value as Json, json};
use memchr::memmem;
use std::{cmp::Reverse, collections::{BTreeSet, HashSet}, fs, iter, path::{Path, PathBuf}, sync::{Arc, Condvar, Mutex, atomic::{AtomicUsize, Ordering::Relaxed}, mpsc}, thread, time::{Duration, Instant, UNIX_EPOCH}};
use unicode_normalization::{UnicodeNormalization, char::is_combining_mark};

/// The names one after the other, so that a word is looked for in all of them at once. `keys`: the same in small letters without accents.
/// `all`: the folder that each is in, where its name begins, and its key.
#[derive(Default)]
struct Names { names: String, keys: String, all: Vec<(u32, u32, u32)> }
impl Names {
    fn push(&mut self, parent: u32, name: &str) {
        let k = self.keys.len(); self.all.push((parent, self.names.len() as u32, k as u32));
        if name.is_ascii() { self.keys.push_str(name); self.keys[k..].make_ascii_lowercase(); } else { self.keys.push_str(&plain(name)); }
        self.names.push_str(name); self.names.push('\0'); self.keys.push('\0');
    }
    fn append(&mut self, o: &Names) {
        let (n, k) = (self.names.len() as u32, self.keys.len() as u32);
        self.names.push_str(&o.names); self.keys.push_str(&o.keys); self.all.extend(o.all.iter().map(|e| (e.0, e.1 + n, e.2 + k)));
    }
    fn name(&self, i: usize) -> &str { &self.names[self.all[i].1 as usize..self.all.get(i + 1).map_or(self.names.len(), |e| e.1 as usize) - 1] }
    fn key(&self, i: usize) -> &str { &self.keys[self.all[i].2 as usize..self.all.get(i + 1).map_or(self.keys.len(), |e| e.2 as usize) - 1] }
}
/// `whole`: since when all the files are known.
struct Index { all: Names, walking: bool, whole: Option<Instant>, used: Instant }
static INDEX: Mutex<Option<Index>> = Mutex::new(None);
static MORE: Condvar = Condvar::new();

const MOST: usize = 600_000;
/// A folder with more files than this holds data, not documents: it is found, what is in it is not.
const CROWD: usize = 4_000;
const HOME: u32 = u32::MAX;
const HANDS: usize = 8;
const BEST: usize = 300;

fn plain(s: &str) -> String { s.nfd().filter(|c| !is_combining_mark(*c)).flat_map(char::to_lowercase).collect() }

/// What programs make for themselves.
fn machinery(name: &str, at: &Path) -> bool {
    match name { "node_modules" | "__pycache__" | "site-packages" | "snap" => true, "target" => at.join("Cargo.toml").exists(), _ => false }
}

fn mounted() -> HashSet<PathBuf> { fs::read_to_string("/proc/self/mounts").unwrap_or_default().lines().filter_map(|l| l.split(' ').nth(1)).map(|p| p.replace("\\040", " ").into()).collect() }

/// One folder: what is in it, and the folders among that. Nothing if it is not one of the user's.
fn look(at: &Path, parent: u32, deep: usize, mounted: &HashSet<PathBuf>) -> (Names, Vec<(PathBuf, u32)>) {
    let (mut here, mut inside) = (Names::default(), vec![]);
    for e in fs::read_dir(at).into_iter().flatten().flatten() {
        let (Ok(name), Ok(t)) = (e.file_name().into_string(), e.file_type()) else { continue };
        if name == "pyvenv.cfg" || here.all.len() > CROWD && deep > 1 { return Default::default(); }
        if name.starts_with('.') || t.is_dir() && machinery(&name, at) { continue; }
        if t.is_dir() && !mounted.contains(&e.path()) { inside.push((e.path(), here.all.len() as u32)); }
        here.push(parent, &name);
    }
    (here, inside)
}

/// The nearest folders come first. The mounted ones are left alone: a server may not answer. Several at a time: it is the disk that takes long.
fn walk(home: &Path, mut found: impl FnMut(&Names)) -> usize {
    let (mounted, mut todo, mut n) = (mounted(), vec![(home.to_path_buf(), HOME)], 0);
    for deep in 0.. {
        let mut next = vec![];
        for some in todo.chunks(512) {
            let next_one = AtomicUsize::new(0);
            let work = || iter::from_fn(|| { let k = next_one.fetch_add(1, Relaxed); some.get(k).map(|(at, i)| (k, look(at, *i, deep, &mounted))) }).collect::<Vec<_>>();
            let mut seen: Vec<_> = thread::scope(|s| {
                let l: Vec<_> = (1..HANDS.min(some.len().div_ceil(4))).map(|_| s.spawn(work)).collect();
                let mut seen = work(); seen.extend(l.into_iter().flat_map(|h| h.join().unwrap_or_default())); seen
            });
            seen.sort_unstable_by_key(|s| s.0);
            for (_, (here, inside)) in seen {
                if n >= MOST { crate::log!("find: only the first {n} files"); return n; }
                next.extend(inside.into_iter().map(|(p, i)| (p, n as u32 + i))); n += here.all.len(); found(&here);
            }
        }
        if next.is_empty() { break; }
        todo = next;
    }
    n
}

/// Starts to look at the files, unless that was done a moment ago. The old list serves until the new one is whole.
fn refresh() {
    let mut l = INDEX.lock().unwrap();
    let i = l.get_or_insert_with(|| Index { all: Names::default(), walking: false, whole: None, used: Instant::now() });
    i.used = Instant::now();
    if i.walking || i.whole.is_some_and(|t| t.elapsed() < Duration::from_secs(60)) { return; }
    i.walking = true; let first = i.whole.is_none(); drop(l);
    thread::spawn(move || {
        unsafe { libc::setpriority(libc::PRIO_PROCESS, 0, 10); } // this thread only
        let (t, mut all) = (Instant::now(), Names::default());
        let n = walk(&crate::apps::home(), |here| if first { if let Some(i) = INDEX.lock().unwrap().as_mut() { i.all.append(here); } } else { all.append(here) });
        if let Some(i) = INDEX.lock().unwrap().as_mut() { if !first { i.all = all; } i.whole = Some(Instant::now()); i.walking = false; }
        MORE.notify_all(); crate::log!("find: {n} files in {} ms", t.elapsed().as_millis());
        if first { forget(); }
    });
}
/// The list goes away when nobody searches any more.
fn forget() {
    loop {
        thread::sleep(Duration::from_secs(60));
        let mut l = INDEX.lock().unwrap();
        if l.as_ref().is_none_or(|i| !i.walking && i.used.elapsed() > Duration::from_secs(600)) { *l = None; return; }
    }
}

/// How well a name answers a word: 0 the name itself, 1 its start, 2 the start of a word in it, 3 somewhere.
fn fits(name: &str, word: &str) -> Option<u32> {
    let at = name.find(word)?;
    if at == 0 { return Some(if name.len() == word.len() || name.as_bytes()[word.len()] == b'.' { 0 } else { 1 }); }
    Some(if name.match_indices(word).any(|(i, _)| !name[..i].ends_with(char::is_alphanumeric)) { 2 } else { 3 })
}

/// The best `BEST`, the nearest to the home folder first among equals. Every word is in the name, or in one of the folders around it for all but one.
fn best(l: &Names, words: &[&str]) -> Vec<(u32, usize)> {
    let (words, n) = (&words[..words.len().min(32)], l.all.len());
    let (mut own, all) = (vec![0u32; n], u32::MAX >> (32 - words.len()));
    for (k, w) in words.iter().enumerate() {
        let (f, keys, mut i, mut at) = (memmem::Finder::new(w), l.keys.as_bytes(), 0, 0);
        while let Some(p) = f.find(&keys[at..]) {
            while i + 1 < n && l.all[i + 1].2 as usize <= at + p { i += 1; }
            own[i] |= 1 << k; i += 1;
            let Some(e) = l.all.get(i) else { break }; at = e.2 as usize;
        }
    }
    // By score, in the order of the walk: once there are enough below it, a score is of no use any more.
    let (mut by, mut enough) = (vec![vec![]; 4 * words.len() + 1], u32::MAX);
    for i in 0..n {
        if own[i] == 0 { continue; }
        let mut left = all & !own[i]; let (far, key) = (4 * left.count_ones(), l.key(i));
        let mine = || words.iter().enumerate().filter(|(k, _)| own[i] >> k & 1 == 1).map(|(_, w)| *w);
        if far + mine().map(|w| if key.starts_with(w) { 0 } else { 2 }).sum::<u32>() >= enough { continue; }
        let mut at = l.all[i].0;
        while at != HOME && left != 0 { left &= !own[at as usize]; at = l.all[at as usize].0; }
        if left != 0 { continue; }
        let s = far + mine().filter_map(|w| fits(key, w)).sum::<u32>();
        if s >= enough { continue; }
        by[s as usize].push((s, i));
        let mut sum = 0; if let Some(s) = by.iter().position(|b| { sum += b.len(); sum >= BEST }) { enough = s as u32; }
    }
    by.into_iter().flatten().take(BEST).collect()
}

fn path(l: &Names, i: usize) -> String {
    let (mut names, mut at) = (vec![], i as u32);
    while at != HOME { names.push(l.name(at as usize)); at = l.all[at as usize].0; }
    names.reverse(); names.join("/")
}

fn told(home: &Path, p: &str) -> Option<(u64, Json)> {
    let m = fs::metadata(home.join(p)).ok()?;
    let t = m.modified().ok()?.duration_since(UNIX_EPOCH).ok()?.as_secs();
    Some((t, json!({"path": p, "dir": m.is_dir()})))
}
/// Files that never said anything: on a server that went away, or a link to it.
static LOST: Mutex<BTreeSet<String>> = Mutex::new(BTreeSet::new());
/// Asked side by side; after half a second the others will do, and the silent ones are left alone until they speak.
fn all_told(home: &Path, all: Vec<String>) -> Vec<Option<(u64, Json)>> {
    let mut said = vec![None; all.len()];
    let todo: Vec<(usize, String)> = { let lost = LOST.lock().unwrap(); all.into_iter().enumerate().filter(|f| !lost.contains(&f.1)).collect() };
    let (hands, work, (tx, rx)) = (if todo.len() > 60 { 8 } else { todo.len() }, Arc::new((home.to_path_buf(), todo, AtomicUsize::new(0))), mpsc::channel());
    for _ in 0..hands {
        let (work, tx) = (work.clone(), tx.clone());
        std::thread::spawn(move || while let Some((i, p)) = work.1.get(work.2.fetch_add(1, Relaxed)) {
            let heard = tx.send((*i, told(&work.0, p))).is_ok();
            if !LOST.lock().unwrap().remove(p) && !heard { break; }
        });
    }
    drop(tx);
    let (end, mut left) = (Instant::now() + Duration::from_millis(500), work.1.len());
    while left > 0 && let Ok((i, f)) = rx.recv_timeout(end.saturating_duration_since(Instant::now())) { said[i] = Some(f); left -= 1; }
    if left > 0 {
        let mut lost = LOST.lock().unwrap();
        for (i, f) in rx.try_iter() { said[i] = Some(f); }
        lost.extend(work.1.iter().take(work.2.load(Relaxed)).filter(|f| said[f.0].is_none()).map(|f| f.1.clone()));
    }
    said.into_iter().map(Option::flatten).collect()
}

/// The best files for what is typed; without a word, the last ones that programs opened.
pub fn find(text: &str) -> Vec<Json> {
    refresh();
    let (home, text) = (crate::apps::home(), plain(text)); let words: Vec<&str> = text.split_whitespace().collect();
    if words.is_empty() { return all_told(&home, recent(&home)).into_iter().flatten().map(|f| f.1).take(20).collect(); }
    let (t, mut l) = (Instant::now(), INDEX.lock().unwrap());
    let some: Vec<(u32, String)> = loop {
        let Some(i) = l.as_ref() else { return vec![] };
        let b = best(&i.all, &words);
        // While the files are looked at: a moment for the others, longer when there is nothing yet. With an old list, twenty will do.
        let wait = if b.is_empty() { 3000 } else if i.whole.is_some() && b.len() >= 20 { 0 } else { 700 };
        match Duration::from_millis(wait).checked_sub(t.elapsed()) {
            Some(d) if i.walking => l = MORE.wait_timeout_while(l, d.min(Duration::from_millis(250)), |i| i.as_ref().is_some_and(|i| i.walking)).unwrap().0,
            _ => break b.into_iter().map(|(s, n)| (s, path(&i.all, n))).collect(),
        }
    };
    drop(l);
    let (scores, paths): (Vec<_>, Vec<_>) = some.into_iter().unzip();
    let mut some: Vec<_> = scores.into_iter().zip(all_told(&home, paths)).filter_map(|(s, f)| f.map(|(t, f)| ((s, Reverse(t)), f))).collect();
    some.sort_by_key(|f| f.0);
    some.into_iter().map(|f| f.1).take(20).collect()
}

/// The list that GTK and Qt programs share, the last one first.
fn recent(home: &Path) -> Vec<String> {
    let list = fs::read_to_string(home.join(".local/share/recently-used.xbel")).unwrap_or_default();
    let mut all: Vec<(&str, String)> = list.split("<bookmark ").skip(1).filter_map(|b| {
        let b = &b[..b.find('>')?];
        let get = |k: &str| { let s = &b[b.find(k)? + k.len()..]; Some(&s[..s.find('"')?]) };
        let uri = get("href=\"")?.replace("&apos;", "'").replace("&quot;", "\"").replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&");
        let p = crate::files::path_of(&uri)?.strip_prefix(home).ok()?.to_str()?.to_string();
        if p.is_empty() || p.split('/').any(|n| n.starts_with('.')) { return None; }
        Some((get("modified=\"").max(get("visited=\""))?, p))
    }).collect();
    all.sort_by(|a, b| b.cmp(a)); all.truncate(60);
    all.into_iter().map(|a| a.1).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn names() {
        let d = std::env::temp_dir().join(format!("tuxlight-find-{}", std::process::id()));
        for f in ["Documents/Été 2026/facture EDF.pdf", "Documents/factures/janvier.pdf", "Documents/refacture.txt", "facture.pdf", "projet/node_modules/facture.js", ".cache/facture", "projet/venv/pyvenv.cfg", "projet/venv/facture.py"] {
            let f = d.join(f); fs::create_dir_all(f.parent().unwrap()).unwrap(); fs::write(f, "").unwrap();
        }
        let mut all = Names::default(); walk(&d, |h| all.append(h));
        let find = |t: &str| { let t = plain(t); let w: Vec<&str> = t.split_whitespace().collect(); let mut b: Vec<_> = best(&all, &w).into_iter().map(|(s, i)| (s, path(&all, i))).collect(); b.sort(); b.into_iter().map(|b| b.1).collect::<Vec<_>>() };
        assert_eq!(find("Facture"), ["facture.pdf", "Documents/factures", "Documents/Été 2026/facture EDF.pdf", "Documents/refacture.txt"]);
        assert_eq!(find("ete facture"), ["Documents/Été 2026/facture EDF.pdf"]);
        assert_eq!(find("factures janv"), ["Documents/factures/janvier.pdf"]);
        assert!(find("pyvenv").is_empty() && find("absent").is_empty());
        fs::remove_dir_all(d).unwrap();
    }
}
