//! The home folder of the PC in the Finder: a small NFS version 3 server (RFC 1813), which macOS mounts by itself.
//! It listens on a private socket that only this user can open; the Mac reaches it through SSH and nothing else.
//!   tuxlight share <socket> [folder]     serves until its standard input closes
//!
//! What macOS scatters beside files (._name, .DS_Store) is kept in memory, never written on the PC. Accents: macOS may send
//! them as two characters, Linux programs write one; both are found, one is written. Every write is on the disk side of the
//! kernel before it is answered, so nothing waits here when the connection drops.

use crate::log;
use std::{
    collections::{HashMap, VecDeque},
    ffi::{CString, OsStr, OsString},
    fs, io,
    io::{Read, Write},
    os::unix::{ffi::{OsStrExt, OsStringExt}, fs::{DirBuilderExt, FileExt, FileTypeExt, MetadataExt, OpenOptionsExt, PermissionsExt, symlink}, net::{UnixListener, UnixStream}},
    path::{Path, PathBuf},
    sync::{Arc, Mutex, MutexGuard, atomic::{AtomicBool, Ordering::Relaxed}},
    thread,
};
use unicode_normalization::UnicodeNormalization;

const MOST: usize = 256 << 10; // bytes in one read or write
const LITTER: usize = 64 << 20; // memory for what macOS scatters; the oldest leave when there is no more

/// NFS status codes.
type Code = u32;
type Answer = Result<(), Code>;
const PERM: Code = 1; const NOENT: Code = 2; const IO: Code = 5; const ACCES: Code = 13; const EXIST: Code = 17; const NOTDIR: Code = 20; const ISDIR: Code = 21; const INVAL: Code = 22;
const NOSPC: Code = 28; const NAMETOOLONG: Code = 63; const STALE: Code = 70; const NOTSUPP: Code = 10004; const BAD_COOKIE: Code = 10003;

fn code(e: io::Error) -> Code {
    match e.raw_os_error() {
        Some(libc::ENOENT) => NOENT, Some(libc::EPERM) => PERM, Some(libc::EACCES) => ACCES, Some(libc::EEXIST) => EXIST, Some(libc::ENOTDIR) => NOTDIR, Some(libc::EISDIR) => ISDIR,
        Some(libc::EINVAL) => INVAL, Some(libc::EFBIG) => 27, Some(libc::ENOSPC) => NOSPC, Some(libc::EROFS) => 30, Some(libc::ENAMETOOLONG) => NAMETOOLONG, Some(libc::ENOTEMPTY) => 66, Some(libc::EDQUOT) => 69,
        Some(libc::EXDEV) => 18, _ => IO,
    }
}

// ---------------------------------------------------------------- XDR

#[derive(Default)]
struct Out(Vec<u8>);
impl Out {
    fn u32(&mut self, v: u32) { self.0.extend(v.to_be_bytes()); }
    fn u64(&mut self, v: u64) { self.0.extend(v.to_be_bytes()); }
    fn bytes(&mut self, b: &[u8]) { self.u32(b.len() as u32); self.0.extend(b); self.0.resize(self.0.len().next_multiple_of(4), 0); }
}
struct In<'a>(&'a [u8]);
impl<'a> In<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8], Code> { let (a, b) = self.0.split_at_checked(n).ok_or(INVAL)?; self.0 = b; Ok(a) }
    fn u32(&mut self) -> Result<u32, Code> { Ok(u32::from_be_bytes(self.take(4)?.try_into().unwrap())) }
    fn u64(&mut self) -> Result<u64, Code> { Ok(u64::from_be_bytes(self.take(8)?.try_into().unwrap())) }
    fn bytes(&mut self) -> Result<&'a [u8], Code> { let n = self.u32()? as usize; let b = self.take(n)?; self.take(n.next_multiple_of(4) - n)?; Ok(b) }
    fn handle(&mut self) -> Result<u64, Code> { Ok(u64::from_be_bytes(self.bytes()?.try_into().map_err(|_| STALE)?)) }
    fn name(&mut self) -> Result<OsString, Code> {
        let b = self.bytes()?;
        if b.is_empty() || b.contains(&b'/') || b.contains(&0) { return Err(INVAL); }
        if b.len() > 255 { return Err(NAMETOOLONG); }
        Ok(OsString::from_vec(b.to_vec()))
    }
}

// ---------------------------------------------------------------- the tree

#[derive(Clone, Copy, PartialEq)]
struct Time(i64, u32);
/// Size, last change of the content, last change of anything.
type Was = Option<(u64, Time, Time)>;
/// A file macOS leaves beside another. `used`: the last number given when it was last asked for.
struct Litter { id: u64, data: Vec<u8>, mode: u32, time: Time, used: u64 }

/// Every file the Mac has heard of has a number, its handle. It stays when a folder above is renamed.
struct Tree {
    root: PathBuf,
    nodes: HashMap<u64, (u64, OsString)>, // -> folder, name
    ids: HashMap<(u64, OsString), u64>,
    litter: HashMap<(u64, OsString), Litter>,
    last: u64,
    lists: VecDeque<(u64, u64, Arc<Vec<OsString>>)>, // folders being read (folder, reading), so that a list stays the same from one page to the next
}
const ROOT: u64 = 1;

fn is_litter(n: &OsStr) -> bool { n.as_bytes().starts_with(b"._") || n == ".DS_Store" }

impl Tree {
    fn path(&self, mut id: u64) -> Result<PathBuf, Code> {
        let mut names = vec![];
        while id != ROOT { let (up, n) = self.nodes.get(&id).ok_or(STALE)?; names.push(n); id = *up; if names.len() > 512 { return Err(STALE); } }
        Ok(names.iter().rev().fold(self.root.clone(), |p, n| p.join(n)))
    }
    fn id(&mut self, folder: u64, name: &OsStr) -> u64 {
        if let Some(i) = self.ids.get(&(folder, name.to_owned())) { return *i; }
        self.last += 1;
        self.nodes.insert(self.last, (folder, name.to_owned()));
        self.ids.insert((folder, name.to_owned()), self.last);
        self.last
    }
    fn forget(&mut self, folder: u64, name: &OsStr) { if let Some(i) = self.ids.remove(&(folder, name.to_owned())) { self.nodes.remove(&i); } }
    fn litter(&mut self, id: u64) -> Option<&mut Litter> { let k = self.nodes.get(&id)?.clone(); let l = self.litter.get_mut(&k).filter(|l| l.id == id)?; self.last += 1; l.used = self.last; Some(l) }
    /// The name as it is written in this folder: as asked, or with its accents the other way.
    fn real(&self, folder: u64, name: &OsStr) -> Result<(PathBuf, OsString), Code> {
        let dir = self.path(folder)?;
        let there = |n: &OsStr| fs::symlink_metadata(dir.join(n)).is_ok();
        let name = match name.to_str() {
            Some(s) if !s.is_ascii() && !there(name) => {
                let (one, two): (String, String) = (s.nfc().collect(), s.nfd().collect());
                if !there(OsStr::new(&one)) && there(OsStr::new(&two)) { two.into() } else { one.into() }
            }
            _ => name.to_owned(),
        };
        Ok((dir.join(&name), name))
    }
    fn renamed(&mut self, from: (u64, OsString), to: (u64, OsString)) {
        self.forget(to.0, &to.1);
        if let Some(i) = self.ids.remove(&from) { self.nodes.insert(i, to.clone()); self.ids.insert(to, i); }
    }
    /// Room for `more` bytes in this one: those not used for longest leave, down to three quarters. The folder views of the Finder go last.
    fn make_room(&mut self, id: u64, more: usize) {
        let mut used = more + self.litter.values().map(|l| l.data.len()).sum::<usize>();
        if used <= LITTER { return; }
        let mut old: Vec<_> = self.litter.iter().filter(|(_, l)| l.id != id).map(|(k, l)| (k.1 == ".DS_Store", l.used, l.data.len(), k.clone())).collect();
        old.sort_unstable();
        for (_, _, n, k) in old { if used <= LITTER / 4 * 3 { break; } used -= n; self.litter.remove(&k); self.forget(k.0, &k.1); }
    }
}

struct Share { tree: Mutex<Tree>, boot: u64, owner: Mutex<(u32, u32)> }

/// What a call wants done with a file's attributes.
#[derive(Default)]
struct Set { mode: Option<u32>, size: Option<u64>, atime: Option<libc::timespec>, mtime: Option<libc::timespec> }
fn set(i: &mut In) -> Result<Set, Code> {
    let mut s = Set::default();
    if i.u32()? != 0 { s.mode = Some(i.u32()? & 0o7777); }
    for _ in 0..2 { if i.u32()? != 0 { i.u32()?; } } // owner and group: always this user
    if i.u32()? != 0 { s.size = Some(i.u64()?); }
    let mut time = || -> Result<Option<libc::timespec>, Code> { Ok(match i.u32()? { 0 => None, 1 => Some(libc::timespec { tv_sec: 0, tv_nsec: libc::UTIME_NOW }), _ => Some(libc::timespec { tv_sec: i.u32()? as i32 as i64, tv_nsec: i.u32()? as i64 }) }) };
    s.atime = time()?;
    s.mtime = time()?;
    Ok(s)
}
fn c(p: &Path) -> Result<CString, Code> { CString::new(p.as_os_str().as_bytes()).map_err(|_| INVAL) }
fn check(r: i32) -> Answer { if r < 0 { Err(code(io::Error::last_os_error())) } else { Ok(()) } }

fn apply(p: &Path, s: &Set) -> Answer {
    let m = fs::symlink_metadata(p).map_err(code)?;
    if let Some(n) = s.size {
        if !m.is_file() { return Err(if m.is_dir() { ISDIR } else { INVAL }); }
        if n != m.len() { file(p, true)?.set_len(n).map_err(code)?; }
    }
    if s.atime.is_some() || s.mtime.is_some() {
        let keep = libc::timespec { tv_sec: 0, tv_nsec: libc::UTIME_OMIT };
        check(unsafe { libc::utimensat(libc::AT_FDCWD, c(p)?.as_ptr(), [s.atime.unwrap_or(keep), s.mtime.unwrap_or(keep)].as_ptr(), libc::AT_SYMLINK_NOFOLLOW) })?;
    }
    if let Some(mode) = s.mode && !m.is_symlink() && m.mode() & 0o7777 != mode { fs::set_permissions(p, fs::Permissions::from_mode(mode)).map_err(code)?; }
    Ok(())
}

static TRACE: AtomicBool = AtomicBool::new(false);
fn hex(b: &[u8]) -> String { b.iter().take(140).map(|b| if b.is_ascii_graphic() { (*b as char).to_string() } else { format!("\\{b:x}") }).collect() }

fn now() -> Time { let t = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default(); Time(t.as_secs() as i64, t.subsec_nanos()) }

impl Share {
    fn tree(&self) -> MutexGuard<'_, Tree> { self.tree.lock().unwrap_or_else(|e| e.into_inner()) }

    // ------------------------------------------------------------ attributes

    fn attributes(&self, o: &mut Out, id: u64, who: (u32, u32)) -> Answer {
        let mut t = self.tree();
        if let Some(l) = t.litter(id) { let (n, mode, time) = (l.data.len() as u64, l.mode, l.time); fattr(o, 1, mode, 1, who, n, n, 0, 1 << 63 | id, [time; 3]); return Ok(()); }
        let p = t.path(id)?;
        drop(t);
        let m = fs::symlink_metadata(&p).map_err(|e| if code(e) == NOENT { STALE } else { IO })?;
        self.known(o, &m, who);
        Ok(())
    }
    fn known(&self, o: &mut Out, m: &fs::Metadata, who: (u32, u32)) {
        let k = m.file_type();
        let kind = if k.is_file() { 1 } else if k.is_dir() { 2 } else if k.is_block_device() { 3 } else if k.is_char_device() { 4 } else if k.is_symlink() { 5 } else if k.is_socket() { 6 } else { 7 };
        let dev = m.rdev();
        fattr(o, kind, m.mode() & 0o7777, m.nlink() as u32, who, m.len(), m.blocks() * 512, (libc::major(dev) as u64) << 32 | libc::minor(dev) as u64, m.ino() ^ m.dev().rotate_left(40),
              [Time(m.atime(), m.atime_nsec() as u32), Time(m.mtime(), m.mtime_nsec() as u32), Time(m.ctime(), m.ctime_nsec() as u32)]);
    }
    /// post_op_attr
    fn after(&self, o: &mut Out, id: u64, who: (u32, u32)) {
        let at = o.0.len();
        o.u32(1);
        if self.attributes(o, id, who).is_err() { o.0.truncate(at); o.u32(0); }
    }
    /// wcc_data: with what it was before, the Mac knows that the change is its own and keeps what it remembers.
    fn changed(&self, o: &mut Out, id: u64, was: Was, who: (u32, u32)) {
        match was { Some((size, m, c)) => { o.u32(1); o.u64(size); for t in [m, c] { o.u32(t.0 as u32); o.u32(t.1); } } None => o.u32(0) }
        self.after(o, id, who);
    }
    fn before(&self, id: u64) -> Was {
        match self.place(id, 0, |l| Ok((l.data.len() as u64, l.time, l.time))).ok()? {
            Place::Memory(w) => Some(w),
            Place::Disk(p) => fs::symlink_metadata(p).ok().map(|m| (m.len(), Time(m.mtime(), m.mtime_nsec() as u32), Time(m.ctime(), m.ctime_nsec() as u32))),
        }
    }

    // ------------------------------------------------------------ the calls of NFS

    /// The answer of one call after its status; Err: only a status, then what the RFC wants after a failure.
    fn nfs(&self, call: u32, i: &mut In, who: (u32, u32)) -> Option<Vec<u8>> {
        let mut o = Out::default();
        let mut tail = Tail::None;
        let asked = i.0;
        let r = self.run(call, i, who, &mut o, &mut tail)?;
        if TRACE.load(Relaxed) { log!("nfs {call} {r:?} {} -> {}", hex(asked), hex(&o.0)); }
        let mut out = Out::default();
        match r {
            Ok(()) => { out.u32(0); out.0.extend(o.0); }
            Err(e) => {
                out.u32(e);
                match tail { Tail::None => {} Tail::After(id) => self.after(&mut out, id, who), Tail::Changed(id) => self.changed(&mut out, id, None, who), Tail::Two(a, b) => { self.changed(&mut out, a, None, who); self.changed(&mut out, b, None, who) } Tail::Linked(a, b) => { self.after(&mut out, a, who); self.changed(&mut out, b, None, who) } }
            }
        }
        Some(out.0)
    }

    fn run(&self, call: u32, i: &mut In, who: (u32, u32), o: &mut Out, tail: &mut Tail) -> Option<Answer> {
        Some((|| match call {
            1 => self.attributes(o, i.handle()?, who), // GETATTR
            2 => { // SETATTR
                let id = i.handle()?;
                *tail = Tail::Changed(id);
                let (s, was) = (set(i)?, self.before(id));
                self.set(id, &s)?;
                self.changed(o, id, was, who);
                Ok(())
            }
            3 => { // LOOKUP
                let (folder, name) = (i.handle()?, i.name()?);
                *tail = Tail::After(folder);
                let id = self.look(folder, &name)?;
                o.bytes(&id.to_be_bytes());
                self.after(o, id, who);
                self.after(o, folder, who);
                Ok(())
            }
            4 => { // ACCESS: 1 read, 2 look up, 4 modify, 8 extend, 16 delete, 32 execute
                let (id, asked) = (i.handle()?, i.u32()?);
                *tail = Tail::After(id);
                let mut t = self.tree();
                let may = if t.litter(id).is_some() { 63 } else {
                    let p = c(&t.path(id)?)?;
                    let can = |m| unsafe { libc::access(p.as_ptr(), m) } == 0;
                    (if can(libc::R_OK) { 1 } else { 0 }) | if can(libc::W_OK) { 4 | 8 | 16 } else { 0 } | if can(libc::X_OK) { 2 | 32 } else { 0 }
                };
                drop(t);
                self.after(o, id, who);
                o.u32(may & asked);
                Ok(())
            }
            5 => { // READLINK
                let id = i.handle()?;
                *tail = Tail::After(id);
                let (p, root) = { let t = self.tree(); (t.path(id)?, t.root.clone()) };
                let to = fs::read_link(&p).map_err(code)?;
                // A full path of the PC means nothing on the Mac: from here to there instead.
                let to = match to.strip_prefix(&root) { Ok(inside) if to.is_absolute() => p.parent().and_then(|d| d.strip_prefix(&root).ok()).map(|d| d.components().map(|_| "..").collect::<PathBuf>().join(inside)).unwrap_or(to), _ => to };
                self.after(o, id, who);
                o.bytes(to.as_os_str().as_bytes());
                Ok(())
            }
            6 => { // READ
                let (id, at, n) = (i.handle()?, i.u64()?, (i.u32()? as usize).min(MOST));
                *tail = Tail::After(id);
                let mut b = vec![0; n];
                // Not a lock kept while answering: attributes take it again.
                let p = self.place(id, 0, |l| {
                    let d = l.data.get(at as usize..).unwrap_or(&[]);
                    let k = d.len().min(n);
                    b[..k].copy_from_slice(&d[..k]);
                    Ok((k, k == d.len()))
                })?;
                let (got, end) = match p { Place::Memory(r) => r, Place::Disk(p) => {
                    let f = file(&p, false)?;
                    let mut got = 0;
                    while got < n { match f.read_at(&mut b[got..], at + got as u64) { Ok(0) => break, Ok(k) => got += k, Err(e) if e.kind() == io::ErrorKind::Interrupted => {} Err(e) => return Err(code(e)) } }
                    (got, at + got as u64 >= f.metadata().map_err(code)?.len())
                } };
                self.after(o, id, who);
                o.u32(got as u32);
                o.u32(end as u32);
                o.bytes(&b[..got]);
                Ok(())
            }
            7 => { // WRITE
                let (id, at, _, _) = (i.handle()?, i.u64()?, i.u32()?, i.u32()?);
                *tail = Tail::Changed(id);
                let (d, was) = (i.bytes()?, self.before(id));
                let end = (at as usize).saturating_add(d.len());
                let p = self.place(id, end, |l| {
                    if end > l.data.len() { l.data.resize(end, 0); }
                    l.data[at as usize..end].copy_from_slice(d);
                    l.time = now();
                    Ok(())
                })?;
                if let Place::Disk(p) = p { file(&p, true)?.write_all_at(d, at).map_err(code)?; }
                self.changed(o, id, was, who);
                o.u32(d.len() as u32);
                o.u32(2); // done, nothing to confirm later
                o.u64(self.boot);
                Ok(())
            }
            8 => { // CREATE
                let (folder, name, how) = (i.handle()?, i.name()?, i.u32()?);
                *tail = Tail::Changed(folder);
                let s = if how == 2 { i.u64()?; Set { mode: Some(0o600), ..Default::default() } } else { set(i)? };
                self.create(o, folder, &name, who, |p| {
                    let mut f = fs::OpenOptions::new();
                    f.write(true).mode(s.mode.unwrap_or(0o644)).custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
                    if how == 0 { f.create(true) } else { f.create_new(true) };
                    f.open(p).map_err(code)?;
                    apply(p, &s)
                }, how, s.mode)
            }
            9 => { // MKDIR
                let (folder, name, s) = (i.handle()?, i.name()?, set(i)?);
                *tail = Tail::Changed(folder);
                if is_litter(&name) { return Err(ACCES); }
                self.create(o, folder, &name, who, |p| fs::DirBuilder::new().mode(s.mode.unwrap_or(0o755)).create(p).map_err(code), 1, None)
            }
            10 => { // SYMLINK
                let (folder, name, _, to) = (i.handle()?, i.name()?, set(i)?, i.bytes()?);
                *tail = Tail::Changed(folder);
                if is_litter(&name) { return Err(ACCES); }
                self.create(o, folder, &name, who, |p| symlink(OsStr::from_bytes(to), p).map_err(code), 1, None)
            }
            11 => { *tail = Tail::Changed(i.handle()?); Err(NOTSUPP) } // MKNOD
            12 | 13 => { // REMOVE, RMDIR
                let (folder, name) = (i.handle()?, i.name()?);
                *tail = Tail::Changed(folder);
                let was = self.before(folder);
                let mut t = self.tree();
                if t.litter.remove(&(folder, name.clone())).is_some() { t.forget(folder, &name); }
                else {
                    let (p, name) = t.real(folder, &name)?;
                    if call == 12 { if fs::symlink_metadata(&p).map_err(code)?.is_dir() { return Err(ISDIR); } fs::remove_file(&p) } else { fs::remove_dir(&p) }.map_err(code)?;
                    if call == 13 && let Some(i) = t.ids.get(&(folder, name.clone())).copied() { t.litter.retain(|(f, _), _| *f != i); }
                    t.forget(folder, &name);
                }
                drop(t);
                self.changed(o, folder, was, who);
                Ok(())
            }
            14 => { // RENAME
                let (a, from, b, to) = (i.handle()?, i.name()?, i.handle()?, i.name()?);
                *tail = Tail::Two(a, b);
                let was = (self.before(a), self.before(b));
                self.rename(a, from, b, to)?;
                self.changed(o, a, was.0, who);
                self.changed(o, b, was.1, who);
                Ok(())
            }
            15 => { // LINK
                let (id, folder, name) = (i.handle()?, i.handle()?, i.name()?);
                *tail = Tail::Linked(id, folder);
                let mut t = self.tree();
                if is_litter(&name) || t.litter(id).is_some() { return Err(NOTSUPP); }
                let (p, _) = t.real(folder, &name)?;
                fs::hard_link(t.path(id)?, p).map_err(code)?;
                drop(t);
                self.after(o, id, who);
                self.changed(o, folder, None, who);
                Ok(())
            }
            16 | 17 => { // READDIR, READDIRPLUS
                let (folder, from, reading) = (i.handle()?, i.u64()?, i.u64()?);
                *tail = Tail::After(folder);
                let (names, all) = (i.u32()? as usize, if call == 17 { i.u32()? as usize } else { 0 });
                self.list(o, folder, from, reading, if call == 17 { all } else { names }.min(MOST), call == 17, who)
            }
            18 => { // FSSTAT
                let id = i.handle()?;
                *tail = Tail::After(id);
                let p = c(&self.tree().root)?;
                let mut s: libc::statvfs = unsafe { std::mem::zeroed() };
                check(unsafe { libc::statvfs(p.as_ptr(), &mut s) })?;
                self.after(o, id, who);
                for v in [s.f_blocks * s.f_frsize, s.f_bfree * s.f_frsize, s.f_bavail * s.f_frsize, s.f_files, s.f_ffree, s.f_favail] { o.u64(v); }
                o.u32(0);
                Ok(())
            }
            19 => { // FSINFO
                let id = i.handle()?;
                *tail = Tail::After(id);
                self.after(o, id, who);
                for v in [MOST as u32, MOST as u32, 4096, MOST as u32, MOST as u32, 4096, MOST as u32] { o.u32(v); }
                o.u64(i64::MAX as u64);
                o.u32(0); o.u32(1); // times to the nanosecond
                o.u32(1 | 2 | 8 | 16); // hard links, symbolic links, same rules everywhere, times can be set
                Ok(())
            }
            20 => { // PATHCONF
                let id = i.handle()?;
                *tail = Tail::After(id);
                self.after(o, id, who);
                for v in [32000, 255, 1, 1, 0, 1] { o.u32(v); } // links, length of a name, no cut names, no giving away, case matters and is kept
                Ok(())
            }
            21 => { let id = i.handle()?; *tail = Tail::Changed(id); self.changed(o, id, None, who); o.u64(self.boot); Ok(()) } // COMMIT
            _ => Err(u32::MAX),
        })()).filter(|r| *r != Err(u32::MAX))
    }

    fn set(&self, id: u64, s: &Set) -> Answer {
        let p = self.place(id, s.size.unwrap_or(0) as usize, |l| {
            if let Some(n) = s.size { l.data.resize(n as usize, 0); }
            if let Some(m) = s.mode { l.mode = m; }
            l.time = now();
            Ok(())
        })?;
        if let Place::Disk(p) = p { apply(&p, s) } else { Ok(()) }
    }
    /// Something done at once with a file kept in memory, which may grow up to `end`, or where the file is on the disk. Holds the lock only meanwhile.
    fn place<T>(&self, id: u64, end: usize, f: impl FnOnce(&mut Litter) -> Result<T, Code>) -> Result<Place<T>, Code> {
        let mut t = self.tree();
        if let Some(had) = t.litter(id).map(|l| l.data.len()) && end > had { if end > LITTER { return Err(NOSPC); } t.make_room(id, end - had); }
        match t.litter(id) { Some(l) => f(l).map(Place::Memory), None => t.path(id).map(Place::Disk) }
    }

    fn look(&self, folder: u64, name: &OsStr) -> Result<u64, Code> {
        let mut t = self.tree();
        if name == "." { return Ok(folder); }
        if name == ".." { return Ok(t.nodes.get(&folder).map_or(ROOT, |n| n.0)); }
        if let Some(l) = t.litter.get(&(folder, name.to_owned())) { return Ok(l.id); }
        let (p, name) = t.real(folder, name)?;
        match fs::symlink_metadata(&p) { Ok(_) => Ok(t.id(folder, &name)), Err(e) => { t.forget(folder, &name); Err(code(e)) } }
    }

    fn create(&self, o: &mut Out, folder: u64, name: &OsStr, who: (u32, u32), make: impl Fn(&Path) -> Answer, how: u32, mode: Option<u32>) -> Answer {
        let was = self.before(folder);
        let mut t = self.tree();
        let (p, real) = t.real(folder, name)?;
        // One that a Mac left there before us, and that is really on the disk, is a file like any other.
        let id = if is_litter(name) && fs::symlink_metadata(&p).is_err() {
            let k = (folder, name.to_owned());
            if let Some(l) = t.litter.get_mut(&k) { if how != 0 { return Err(EXIST); } l.data.clear(); l.id }
            else { let id = t.id(folder, name); t.litter.insert(k, Litter { id, data: vec![], mode: mode.unwrap_or(0o644), time: now(), used: id }); id }
        } else {
            make(&p)?;
            t.id(folder, &real)
        };
        drop(t);
        o.u32(1);
        o.bytes(&id.to_be_bytes());
        self.after(o, id, who);
        self.changed(o, folder, was, who);
        Ok(())
    }

    fn rename(&self, a: u64, from: OsString, b: u64, to: OsString) -> Answer {
        let mut t = self.tree();
        let (old, new) = ((a, from), (b, to));
        if let Some(mut l) = t.litter.remove(&old) {
            if is_litter(&new.1) { t.litter.remove(&new); t.renamed(old, new.clone()); l.id = t.id(new.0, &new.1); t.litter.insert(new, l); return Ok(()); }
            // Some programs write aside, then put the result in place: now it is a real file.
            let (p, name) = t.real(new.0, &new.1)?;
            if let Err(e) = fs::write(&p, &l.data) { t.litter.insert(old, l); return Err(code(e)); }
            t.litter.remove(&(new.0, name.clone()));
            t.renamed(old, (new.0, name));
            return Ok(());
        }
        let ((p, from), (q, to)) = (t.real(old.0, &old.1)?, t.real(new.0, &new.1)?);
        fs::rename(&p, &q).map_err(code)?;
        t.litter.remove(&(b, to.clone()));
        if (a, &from) != (b, &to) { t.renamed((a, from), (b, to)); }
        Ok(())
    }

    #[allow(clippy::too_many_arguments)]
    fn list(&self, o: &mut Out, folder: u64, from: u64, mut reading: u64, most: usize, plus: bool, who: (u32, u32)) -> Answer {
        let mut t = self.tree();
        let dir = t.path(folder)?;
        if from == 0 {
            let mut names = vec![OsString::from("."), OsString::from("..")];
            for e in fs::read_dir(&dir).map_err(code)? { let n = e.map_err(code)?.file_name(); if n != ".DS_Store" { names.push(n); } }
            if t.lists.len() > 64 { t.lists.pop_front(); }
            t.last += 1;
            reading = t.last;
            t.lists.push_back((folder, reading, Arc::new(names)));
        }
        let names = t.lists.iter().find(|l| (l.0, l.1) == (folder, reading)).ok_or(BAD_COOKIE)?.2.clone();
        drop(t);
        self.after(o, folder, who);
        o.u64(reading);
        let mut at = from as usize;
        while at < names.len() {
            let (name, before) = (&names[at], o.0.len());
            let mut t = self.tree();
            let id = match name.to_str() { Some(".") => folder, Some("..") => t.nodes.get(&folder).map_or(ROOT, |n| n.0), _ => t.id(folder, name) };
            drop(t);
            at += 1;
            let Ok(m) = fs::symlink_metadata(dir.join(name)) else { continue }; // gone meanwhile
            o.u32(1);
            o.u64(m.ino() ^ m.dev().rotate_left(40));
            o.bytes(name.as_bytes());
            o.u64(at as u64);
            if plus { o.u32(1); self.known(o, &m, who); o.u32(1); o.bytes(&id.to_be_bytes()); }
            if o.0.len() + 128 > most { // the page is full: this one goes on the next
                o.0.truncate(before);
                if at == from as usize + 1 { return Err(10005); }
                o.u32(0); o.u32(0);
                return Ok(());
            }
        }
        o.u32(0); o.u32(1);
        Ok(())
    }

    // ------------------------------------------------------------ the calls of MOUNT, and RPC around everything

    fn mount(&self, call: u32) -> Option<Vec<u8>> {
        let mut o = Out::default();
        match call {
            0 | 3 | 4 => {}
            1 => { o.u32(0); o.bytes(&ROOT.to_be_bytes()); o.u32(1); o.u32(1); } // any path is the shared folder; AUTH_SYS
            2 | 5 => o.u32(0),
            _ => return None,
        }
        Some(o.0)
    }

    fn answer(&self, m: &[u8]) -> Option<Vec<u8>> {
        let mut i = In(m);
        let (id, kind, _, program, version, call) = (i.u32().ok()?, i.u32().ok()?, i.u32().ok()?, i.u32().ok()?, i.u32().ok()?, i.u32().ok()?);
        if kind != 0 { return None; }
        let (flavor, who) = (i.u32().ok()?, i.bytes().ok()?);
        i.u32().ok()?; i.bytes().ok()?;
        // Everything belongs to the user of the Mac, as here it belongs to the user of the PC. The Mac's own system asks too, as
        // root: the owner must not change with who asks.
        let mut w = In(who);
        let asks = (flavor == 1).then(|| { w.u32()?; w.bytes()?; Ok::<_, Code>((w.u32()?, w.u32()?)) }).and_then(Result::ok);
        let who = { let mut o = self.owner.lock().unwrap(); if let Some(a) = asks && a.0 != 0 { *o = a; } *o };
        let mut o = Out::default();
        for v in [id, 1, 0, 0, 0] { o.u32(v); }
        let r = match (program, version, call) {
            (100003, 3, 0) => Some(vec![]),
            (100003, 3, c) => self.nfs(c, &mut i, who),
            (100005, 3, c) => self.mount(c),
            (100003 | 100005, ..) => { o.u32(2); o.u32(3); o.u32(3); return Some(o.0); } // only version 3
            _ => { o.u32(1); return Some(o.0); }
        };
        match r { Some(r) => { o.u32(0); o.0.extend(r); } None => o.u32(3) }
        Some(o.0)
    }

    fn talk(&self, mut s: UnixStream) -> io::Result<()> {
        loop {
            let mut m = vec![];
            loop { // a message may come in several pieces
                let mut h = [0; 4];
                s.read_exact(&mut h)?;
                let n = u32::from_be_bytes(h);
                let (last, n) = (n >> 31 != 0, (n & 0x7fff_ffff) as usize);
                if m.len() + n > MOST + 65536 { return Err(io::ErrorKind::InvalidData.into()); }
                let at = m.len();
                m.resize(at + n, 0);
                s.read_exact(&mut m[at..])?;
                if last { break; }
            }
            if let Some(a) = self.answer(&m) {
                let mut out = Vec::with_capacity(a.len() + 4);
                out.extend((a.len() as u32 | 1 << 31).to_be_bytes());
                out.extend(a);
                s.write_all(&out)?;
            }
        }
    }
}

enum Place<T> { Memory(T), Disk(PathBuf) }
enum Tail { None, After(u64), Changed(u64), Two(u64, u64), Linked(u64, u64) }

#[allow(clippy::too_many_arguments)]
fn fattr(o: &mut Out, kind: u32, mode: u32, links: u32, who: (u32, u32), size: u64, used: u64, dev: u64, number: u64, times: [Time; 3]) {
    for v in [kind, mode, links, who.0, who.1] { o.u32(v); }
    for v in [size, used, dev, 1, number] { o.u64(v); }
    for t in times { o.u32(t.0 as u32); o.u32(t.1); }
}

/// Never waits: a pipe or a device is not read. Whoever makes a read-only file still fills it, one call after the other:
/// the Mac has checked the permission when it opened the file.
fn file(p: &Path, write: bool) -> Result<fs::File, Code> {
    let open = || fs::OpenOptions::new().read(!write).write(write).custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK).open(p);
    let f = match open() {
        Err(e) if e.kind() == io::ErrorKind::PermissionDenied => {
            let m = fs::symlink_metadata(p).map_err(code)?;
            if !m.is_file() || m.uid() != unsafe { libc::getuid() } { return Err(ACCES); }
            fs::set_permissions(p, fs::Permissions::from_mode(m.mode() & 0o7777 | 0o600)).map_err(code)?;
            let f = open();
            let _ = fs::set_permissions(p, m.permissions());
            f
        }
        f => f,
    }.map_err(code)?;
    let m = f.metadata().map_err(code)?;
    if m.is_file() { Ok(f) } else { Err(if m.is_dir() { ISDIR } else { INVAL }) }
}

pub fn serve(socket: &str, folder: Option<&str>) -> io::Result<()> {
    TRACE.store(std::env::var_os("TL_TRACE").is_some(), Relaxed);
    let root = fs::canonicalize(folder.map(PathBuf::from).unwrap_or_else(crate::apps::home))?;
    unsafe { libc::umask(0o022); libc::signal(libc::SIGPIPE, libc::SIG_IGN); }
    if fs::symlink_metadata(socket).is_ok_and(|m| m.file_type().is_socket()) { fs::remove_file(socket)?; } // left by a previous run
    let l = UnixListener::bind(socket)?;
    fs::set_permissions(socket, fs::Permissions::from_mode(0o600))?;
    let tree = Tree { root, nodes: HashMap::new(), ids: HashMap::new(), litter: HashMap::new(), last: ROOT, lists: VecDeque::new() };
    let share: &'static Share = Box::leak(Box::new(Share { tree: Mutex::new(tree), boot: crate::proto::now_us(), owner: Mutex::new((501, 20)) }));
    thread::spawn(move || for s in l.incoming().flatten() {
        thread::spawn(move || if let Err(e) = share.talk(s) && e.kind() != io::ErrorKind::UnexpectedEof { log!("files: {e}") });
    });
    println!("ready");
    let _ = io::copy(&mut io::stdin(), &mut io::sink()); // the Mac hung up
    let _ = fs::remove_file(socket);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Files kept in memory, written, cut, renamed and removed at random: nothing is refused, what was just touched is whole,
    /// those not used for longest leave first, and all of them fit.
    #[test]
    fn what_macos_scatters_fits() {
        let root = std::env::temp_dir().join(format!("tl-litter-{}", std::process::id()));
        fs::create_dir_all(root.join("full/x")).unwrap();
        let tree = Tree { root: root.clone(), nodes: HashMap::new(), ids: HashMap::new(), litter: HashMap::new(), last: ROOT, lists: VecDeque::new() };
        let share = Share { tree: Mutex::new(tree), boot: 0, owner: Mutex::new((501, 20)) };
        let place = |folder: u64, name: &str| { let mut o = Out::default(); o.bytes(&folder.to_be_bytes()); o.bytes(name.as_bytes()); o };
        let call = |n, o: Out| { let r = share.nfs(n, &mut In(&o.0), (501, 20)).unwrap(); (u32::from_be_bytes(r[..4].try_into().unwrap()), r) };
        let mut seed = 1u64;
        let mut dice = |n: usize| { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; (seed >> 20) as usize % n };
        let mut known: HashMap<String, (usize, Vec<u8>)> = HashMap::new(); // -> when, content
        let mut left = 0;
        for now in 0..1500 {
            let name = match dice(100) { 0 => ".DS_Store".into(), n => format!("._{n}") };
            match dice(10) {
                0 => assert_eq!(call(12, place(ROOT, &name)).0, if known.remove(&name).is_some() { 0 } else { NOENT }),
                1 if known.contains_key(&name) => { // onto another, onto a folder that refuses, or in place
                    let to = ["._1", "full", "real"][dice(3)];
                    let mut o = place(ROOT, &name); o.0.extend(place(ROOT, to).0);
                    assert_eq!(call(14, o).0, if to == "full" { ISDIR } else { 0 });
                    if to != "full" { let f = known.remove(&name).unwrap(); if to == "real" { assert!(fs::read(root.join(to)).unwrap() == f.1); } else { known.insert(to.into(), f); } }
                }
                n => {
                    let again = n > 5 && known.contains_key(&name); // not made anew
                    let mut o = place(ROOT, &name); if !again { for _ in 0..7 { o.u32(0); } }
                    let (e, r) = call(if again { 3 } else { 8 }, o);
                    assert_eq!(e, 0);
                    let mut whole = if again { known[&name].1.clone() } else { vec![] };
                    let mut o = Out::default(); o.0.extend(if again { &r[4..16] } else { &r[8..20] }); // its handle
                    let (at, d) = (dice(3 << 20), vec![now as u8; 1 + dice(MOST)]);
                    match n {
                        2 => { for v in [0, 0, 0, 1] { o.u32(v); } o.u64(at as u64); for _ in 0..3 { o.u32(0); } assert_eq!(call(2, o).0, 0); whole.resize(at, 0); }
                        3 => {} // empty
                        9 if again => {} // only looked at
                        _ => {
                            o.u64(at as u64); o.u32(d.len() as u32); o.u32(2); o.bytes(&d);
                            assert_eq!(call(7, o).0, 0);
                            whole.resize(whole.len().max(at + d.len()), 0); whole[at..at + d.len()].copy_from_slice(&d);
                        }
                    }
                    known.insert(name.clone(), (now, whole));
                }
            }
            let t = share.tree();
            let of = |n: &str| t.litter.get(&(ROOT, n.into()));
            assert!(t.litter.values().map(|l| l.data.len()).sum::<usize>() <= LITTER);
            let gone: Vec<_> = known.iter().filter(|(n, _)| of(n).is_none()).map(|(n, f)| (n.clone(), f.0)).collect();
            for (n, _) in &gone { known.remove(n); }
            for (n, when) in &gone { assert!(known.iter().all(|(k, f)| if n == ".DS_Store" { *k == name } else { k == ".DS_Store" || f.0 > *when })); }
            left += gone.len();
            assert_eq!((t.litter.len(), t.ids.len(), t.nodes.len()), (known.len(), t.nodes.len(), known.len() + t.ids.contains_key(&(ROOT, "real".into())) as usize));
            for (n, f) in &known { if n == &name || now % 100 == 0 { assert!(of(n).unwrap().data == f.1); } }
        }
        assert!(left > 100);
        // One alone may take everything, not more.
        let mut o = place(ROOT, "._alone"); for _ in 0..7 { o.u32(0); }
        call(8, o);
        let id = share.look(ROOT, OsStr::new("._alone")).unwrap();
        let size = |n| share.set(id, &Set { size: Some(n), ..Default::default() });
        assert_eq!((size(LITTER as u64), size(LITTER as u64 + 1), size(u64::MAX), share.tree().litter.len()), (Ok(()), Err(NOSPC), Err(NOSPC), 1));
        fs::remove_dir_all(root).unwrap();
    }
}
