//! Files between the two machines. Those of the Mac: a tar on stdin, unpacked in Downloads/From the Mac, never over an existing file.

use crate::log;
use serde_json::{Value as Json, json};
use std::{collections::BTreeSet, ffi::OsString, fs, io::{self, Write}, os::unix::ffi::OsStringExt, path::{Component, Path, PathBuf}, process::Command, time::{Duration, Instant}};
use unicode_normalization::UnicodeNormalization;

fn folder() -> PathBuf {
    let downloads = Command::new("xdg-user-dir").arg("DOWNLOAD").output().ok().map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string()).filter(|d| !d.is_empty());
    let to = downloads.map(PathBuf::from).unwrap_or_else(crate::apps::home);
    // One folder, even if the language changes.
    let names = ["From the Mac", "Depuis le Mac"].map(|n| to.join(n));
    names.iter().find(|p| p.is_dir()).cloned().unwrap_or_else(|| to.join(crate::apps::say("From the Mac", "Depuis le Mac")))
}

/// Where files with these names will be once they are here: apps want to know it while the mouse is still over them.
pub fn landing(names: &[String]) -> Vec<PathBuf> { let to = folder(); names.iter().map(|n| free(&to, &n.nfc().collect::<String>())).collect() }

/// As programs write it in a list of files.
pub fn uri(p: &Path) -> String {
    std::os::unix::ffi::OsStrExt::as_bytes(p.as_os_str()).iter().fold("file://".to_string(), |mut s, &b| { if b.is_ascii_alphanumeric() || b"/-._~!$&'()*+,;=:@".contains(&b) { s.push(b as char) } else { s += &format!("%{b:02X}") } s })
}

/// What a program gets when files are dropped on it or pasted.
pub fn list<'a>(files: impl Iterator<Item = &'a Path>) -> String { files.map(|p| uri(p) + "\r\n").collect() }

/// A file of the home folder as the Mac names it: its accents may be written in two characters there.
pub fn real(p: &str) -> PathBuf {
    let home = crate::apps::home();
    let same = |a: &str, b: &str| a.nfc().eq(b.nfc());
    if home.join(p).exists() { return home.join(p); }
    let at = p.split('/').filter(|n| !n.is_empty()).fold(if p.starts_with('/') { "/".into() } else { home }, |at, n| {
        if at.join(n).exists() { return at.join(n); }
        let known = fs::read_dir(&at).ok().and_then(|d| d.flatten().find(|e| e.file_name().to_str().is_some_and(|m| same(m, n))));
        known.map_or(at.join(n), |e| e.path())
    });
    elsewhere(&crate::apps::home(), &at).unwrap_or(at)
}

pub fn path_of(uri: &str) -> Option<PathBuf> {
    let r = uri.strip_prefix("file://")?;
    let b = r[r.find('/')?..].as_bytes();
    let (mut out, mut i) = (vec![], 0);
    while i < b.len() {
        match (b[i], b.get(i + 1..i + 3).and_then(|h| u8::from_str_radix(std::str::from_utf8(h).ok()?, 16).ok())) { (b'%', Some(c)) => { out.push(c); i += 3; } (c, _) => { out.push(c); i += 1; } }
    }
    Some(OsString::from_vec(out).into())
}

/// A file as the Mac sees it: its path from the home folder, with / after a folder. One from elsewhere is copied there, unless it is huge.
pub fn seen(p: &Path) -> Option<String> {
    let home = crate::apps::home();
    if let Ok(r) = p.strip_prefix(&home) { return Some(r.to_str()?.to_string() + if p.is_dir() { "/" } else { "" }); }
    let m = fs::metadata(p).ok()?;
    if !m.is_file() || m.len() > 2 << 30 { return None; }
    let to = passing().ok()?.join(p.file_name()?);
    fs::copy(p, &to).map_err(|e| log!("a file could not be kept: {e}")).ok()?;
    Some(to.strip_prefix(&home).ok()?.to_str()?.to_string())
}

/// Something dragged, by its whole path when it is not in the home folder: `send` takes it from where it is. A program may have made
/// a file in /tmp for this drag, and remove it before the Mac asks: that one is copied.
fn held(p: &Path) -> Option<String> {
    if (p.starts_with(crate::apps::home()) || p.starts_with(std::env::temp_dir())) && let Some(s) = seen(p) { return Some(s); }
    let m = fs::metadata(p).ok().filter(|m| m.is_file() || m.is_dir() && p.file_name().is_some())?;
    fs::File::open(p).map_err(|e| log!("a file cannot be read: {e}")).ok()?;   // the others would not come either
    Some(p.to_str()?.to_string() + if m.is_dir() { "/" } else { "" })
}

/// A new folder for files that only pass by here on their way to the Mac. Those of the day before go away.
pub fn passing() -> io::Result<PathBuf> {
    let all = crate::apps::home().join(PASSING);
    fs::create_dir_all(&all)?;
    for e in fs::read_dir(&all)?.flatten() { if e.metadata().and_then(|m| m.modified()).is_ok_and(|t| t.elapsed().is_ok_and(|a| a.as_secs() > 86400)) { let _ = fs::remove_dir_all(e.path()); } }
    let d = all.join(format!("{:x}", crate::proto::now_us()));
    fs::create_dir(&d)?;
    Ok(d)
}

/// As `seen`, for a file to open there. A large one from elsewhere, another disk, stays where it is: the link left in its place only means
/// something to us (`elsewhere`), and share.rs reads the file itself. Still copied: small ones, those of /tmp, which may go away before the
/// Mac is done with them, and those that GNOME shows in /run/user (an archive, a network), which may only be read from end to end.
pub fn lent(p: &Path) -> Option<String> {
    let home = crate::apps::home();
    let copied = [&home, &std::env::temp_dir(), Path::new("/run/user")].iter().any(|d| p.starts_with(d));
    if copied || !fs::metadata(p).is_ok_and(|m| m.is_file() && m.len() >= LARGE) { return seen(p); }
    let (_, mut mark) = (fs::File::open(p).ok()?, OsString::from(MARK));
    mark.push(fs::canonicalize(p).ok()?);
    let to = passing().ok()?.join(p.file_name()?);
    std::os::unix::fs::symlink(mark, &to).map_err(|e| log!("a file could not be shown: {e}")).ok()?;
    Some(to.strip_prefix(&home).ok()?.to_str()?.to_string())
}
const LARGE: u64 = 16 << 20;
const MARK: &str = "tuxlight:";
pub const PASSING: &str = ".cache/tuxlight/vers-le-mac";
pub fn lends(link: &[u8]) -> bool { link.starts_with(MARK.as_bytes()) }
/// Where the file is that `lent` left there, in this home folder and nowhere else: an archive may bring links that look the same.
pub fn elsewhere(home: &Path, p: &Path) -> Option<PathBuf> {
    if p.strip_prefix(home).ok()?.parent()?.parent()? != Path::new(PASSING) { return None; }
    let to = fs::read_link(p).ok()?.into_os_string().into_vec();
    Some(PathBuf::from(OsString::from_vec(to.strip_prefix(MARK.as_bytes())?.to_vec()))).filter(|p| p.is_absolute())
}

/// What the extension read of a drag in GNOME, for the Mac: files, addresses, text. Nothing when the drag is over, or only means something to its app.
pub fn dragged(told: &str) -> Json {
    let Ok(o) = serde_json::from_str::<Json>(told) else { return json!({}) };
    let get = |k: &str| o[k].as_str().unwrap_or("").to_string();
    let (mut files, mut urls) = (vec![], vec![]);
    if let Some(f) = o["file"].as_str() { files.extend(seen(Path::new(f))); }   // a picture of a web page
    for l in get("text/uri-list").lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#')) {
        if l.starts_with("file:") { files.extend(path_of(l).and_then(|p| held(&p))) } else { urls.push(l.to_string()) }
    }
    if urls.is_empty() && let Some(u) = get("text/x-moz-url").lines().next() && u.contains("://") && !u.starts_with("file:") { urls.push(u.trim_matches('\0').to_string()); }
    let text = Some(get("text/plain;charset=utf-8")).filter(|t| !t.is_empty()).unwrap_or_else(|| get("text/plain"));
    let until = Instant::now() + Duration::from_millis(500);
    let size: Option<u64> = files.iter().map(|f| weight(&real(f), &mut 5000, until)).sum();
    if files.is_empty() && urls.is_empty() && text.is_empty() { json!({}) } else { json!({"files": files, "urls": urls, "text": text, "size": size}) }
}

/// None: too many files, or too slow a disk, to tell while the mouse is moving.
fn weight(p: &Path, left: &mut u32, until: Instant) -> Option<u64> {
    *left = left.checked_sub(1).filter(|_| Instant::now() < until)?;
    let Ok(m) = fs::metadata(p) else { return Some(0) };
    if !m.is_dir() { return Some(m.len()); }
    fs::read_dir(p).into_iter().flatten().flatten().filter(|e| !e.path().is_symlink()).map(|e| weight(&e.path(), left, until)).sum()
}

/// Files for the Mac, as an archive: <place in the list>/<name>. The list of their paths comes in as JSON.
pub fn send() -> io::Result<()> {
    let paths: Vec<String> = serde_json::from_reader(io::stdin().lock())?;
    let mut t = tar::Builder::new(io::BufWriter::with_capacity(1 << 18, crate::slow::Gentle::new(io::stdout().lock())));
    t.follow_symlinks(false);
    for (i, p) in paths.iter().enumerate() {
        let p = real(p);
        let Some(name) = p.file_name() else { continue };
        let (name, p) = (Path::new(&i.to_string()).join(name), fs::canonicalize(&p)?);
        if p.is_dir() { t.append_dir_all(name, p)?; } else { t.append_path_with_name(p, name)?; }
    }
    t.into_inner()?.flush()
}

/// Prints where they went, as a JSON list.
pub fn receive() -> io::Result<()> {
    let to = folder();
    let work = to.join(format!(".{}", std::process::id()));
    fs::create_dir_all(&work)?;
    let done = unpack(&work).and_then(|names| names.into_iter().map(|n| place(&work, &to, &n)).collect::<io::Result<Vec<_>>>());
    let _ = fs::remove_dir_all(&work);
    println!("{}", serde_json::to_string(&done?)?);
    Ok(())
}

fn unpack(work: &Path) -> io::Result<BTreeSet<String>> {
    let mut top = BTreeSet::new();
    for e in tar::Archive::new(io::stdin().lock()).entries()? {
        let mut e = e?;
        // Accents the Linux way (one character), and nothing outside of the folder.
        let name: PathBuf = e.path()?.to_string_lossy().nfc().collect::<String>().into();
        let kind = e.header().entry_type();
        if name.components().any(|c| !matches!(c, Component::Normal(_) | Component::CurDir)) || !(kind.is_file() || kind.is_dir()) { continue; }
        if let Some(Component::Normal(n)) = name.components().find(|c| matches!(c, Component::Normal(_))) { top.insert(n.to_string_lossy().into_owned()); }
        let path = work.join(&name);
        if let Some(d) = path.parent() { fs::create_dir_all(d)?; }
        e.set_preserve_mtime(true);
        e.unpack(&path)?;
    }
    Ok(top)
}

/// Never over an existing file.
fn free(to: &Path, name: &str) -> PathBuf {
    let (base, ext) = match name.rfind('.') { Some(i) if i > 0 => name.split_at(i), _ => (name, "") };
    (1..).map(|i| to.join(if i == 1 { name.to_string() } else { format!("{base} {i}{ext}") })).find(|p| fs::symlink_metadata(p).is_err()).unwrap()
}

fn place(work: &Path, to: &Path, name: &str) -> io::Result<PathBuf> {
    let free = free(to, name);
    fs::rename(work.join(name), &free)?;
    Ok(free)
}
