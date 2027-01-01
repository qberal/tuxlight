//! « Ouvrir sur le Mac »: what a program of the PC opens, a PDF or a picture, may open on the Mac instead, from the disk that
//! shows the files of the PC there. The Mac decides, by kind of file and by program, and says which kinds it wants to be asked about.
//!
//! For those GNOME opens files with this program, `tuxlight open`, which asks the session of the Mac through a socket and
//! starts the usual program when the answer is the PC, or when there is no answer. The user's own choices (mimeapps.list) are never
//! written: GNOME reads the list of a desktop, ubuntu-mimeapps.list, before it, and that one only exists while a Mac is there.

use crate::{SHELL, apps, files, log};
use serde_json::{Value as Json, json};
use std::{
    collections::{BTreeMap, HashMap},
    env, fs,
    io::{self, BufRead, BufReader, Write},
    os::unix::{fs::{MetadataExt, PermissionsExt}, net::{UnixListener, UnixStream}},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::{Mutex, mpsc},
    thread,
    time::Duration,
};

const LAUNCHER: &str = "tuxlight-open.desktop";
const MARK: &str = "# Tuxlight: here while a Mac is connected.";

/// The program in front, which asks for whatever is opened now.
static FRONT: Mutex<String> = Mutex::new(String::new());
static ASKED: Mutex<Option<HashMap<u64, mpsc::Sender<Json>>>> = Mutex::new(None);
/// The socket of this session: another one may have put its own at the same place since.
static MINE: Mutex<Option<(u64, u64)>> = Mutex::new(None);

pub fn front(app: &str) { let mut f = FRONT.lock().unwrap(); if *f != app { *f = app.into(); } }

fn dir(var: &str, or: &str) -> PathBuf { env::var_os(var).map(PathBuf::from).filter(|p| p.is_absolute()).unwrap_or_else(|| apps::home().join(or)) }
fn socket() -> PathBuf { dir("XDG_RUNTIME_DIR", ".cache").join("tuxlight.open") }
fn launcher() -> PathBuf { dir("XDG_DATA_HOME", ".local/share").join("applications").join(LAUNCHER) }

/// The names GNOME goes by, "ubuntu:GNOME" for instance. An SSH session does not know them.
fn desktops() -> Vec<String> {
    let of = |s: String| s.split(':').filter(|n| !n.is_empty()).map(str::to_string).collect::<Vec<_>>();
    if let Ok(d) = env::var("XDG_CURRENT_DESKTOP") && !d.is_empty() { return of(d); }
    let o = Command::new("systemctl").args(["--user", "show-environment"]).stdin(Stdio::null()).output().map(|o| String::from_utf8_lossy(&o.stdout).into_owned()).unwrap_or_default();
    of(o.lines().find_map(|l| l.strip_prefix("XDG_CURRENT_DESKTOP=")).unwrap_or("GNOME").to_string())
}
fn list() -> PathBuf { dir("XDG_CONFIG_HOME", ".config").join(format!("{}-mimeapps.list", desktops().first().map_or("gnome".into(), |d| d.to_lowercase()))) }

/// Only when it changes: every program that opens files reads it again. Never half written either.
fn write(p: &Path, text: &str) -> io::Result<()> {
    if fs::read_to_string(p).is_ok_and(|t| t == text) { return Ok(()); }
    if let Some(d) = p.parent() { fs::create_dir_all(d)?; }
    let new = p.with_extension("new");
    fs::write(&new, text)?;
    fs::rename(new, p)
}

/// The kinds the Mac wants to be asked about; `on`: « Ouvrir avec » offers the Mac for all the others. Neither: as without a Mac.
pub fn offer(asked: &[String], on: bool) {
    static ONE: Mutex<()> = Mutex::new(());
    let _one = ONE.lock().unwrap();
    let r = (|| -> io::Result<()> {
        let to = list();
        if fs::read_to_string(&to).is_ok_and(|t| !t.starts_with(MARK)) { return Err(io::Error::other(format!("{} belongs to someone else", to.display()))); }
        if asked.is_empty() && !on { end(); return Ok(()); }
        serve()?;
        // Not NoDisplay: « Ouvrir avec » would not show it either.
        write(&launcher(), &format!("[Desktop Entry]\nType=Application\nName=Mac\nComment=Opens the file with the app of the Mac\nComment[fr]=Ouvre le fichier avec l’app du Mac\nIcon=video-display\nExec=\"{}\" open %U\nStartupNotify=false\n", env::current_exe()?.display()))?;
        write(&to, &format!("{MARK}\n[Default Applications]\n{}", asked.iter().map(|t| format!("{t}={LAUNCHER}\n")).collect::<String>()))
    })();
    match r { Ok(()) => log!("the Mac is asked about {} kinds of files", asked.len()), Err(e) => log!("files for the Mac: {e}") }
}

/// The Mac leaves: files open here again. Unless another session has taken over.
pub fn end() {
    let Some(mine) = MINE.lock().unwrap().take() else { return };
    if fs::metadata(socket()).is_ok_and(|m| (m.dev(), m.ino()) != mine) { return; }
    for p in [list(), launcher(), socket()] { let _ = fs::remove_file(p); }
}

fn serve() -> io::Result<()> {
    let mut mine = MINE.lock().unwrap();
    if mine.is_some() { return Ok(()); }
    let at = socket();
    let _ = fs::remove_file(&at);
    let l = UnixListener::bind(&at)?;
    fs::set_permissions(&at, fs::Permissions::from_mode(0o600))?;
    let m = fs::metadata(&at)?;
    *mine = Some((m.dev(), m.ino()));
    thread::Builder::new().name("open".into()).spawn(move || for c in l.incoming().flatten() { thread::spawn(move || if let Err(e) = asks(c) { log!("open: {e}") }); })?;
    Ok(())
}

/// One request of `tuxlight open`: {"files": [path], "types": [kind], "urls": []}. The answer: {"pc": [those to open here]}.
fn asks(mut c: UnixStream) -> io::Result<()> {
    static LAST: Mutex<u64> = Mutex::new(0);
    let mut line = String::new();
    BufReader::new(c.try_clone()?).read_line(&mut line)?;
    let o: Json = serde_json::from_str(&line)?;
    let strings = |k: &str| o[k].as_array().into_iter().flatten().filter_map(|s| s.as_str().map(str::to_string)).collect::<Vec<_>>();
    let (paths, types, urls) = (strings("files"), strings("types"), strings("urls"));
    let seen: Vec<Json> = paths.iter().zip(&types).map(|(p, t)| {
        let there = files::lent(Path::new(p));
        // A copy, not the file: nobody should think that what is written in it is kept.
        if let Some(r) = &there && !Path::new(p).starts_with(apps::home()) { let _ = fs::set_permissions(apps::home().join(r), fs::Permissions::from_mode(0o444)); }
        json!({"path": there, "type": t})
    }).collect();
    let key = { let mut k = LAST.lock().unwrap(); *k += 1; *k };
    let (tx, rx) = mpsc::channel();
    ASKED.lock().unwrap().get_or_insert_default().insert(key, tx);
    crate::proto::send(b'J', 0, &[json!({"open": {"key": key, "files": seen, "urls": urls, "from": *FRONT.lock().unwrap()}}).to_string().as_bytes()]);
    // A Mac that is there answers at once, if only that its user has to choose.
    let mut wait = Duration::from_secs(5);
    let pc = loop {
        match rx.recv_timeout(wait) {
            Ok(a) if a["wait"] == true => wait = Duration::from_secs(900),
            Ok(a) => break a["pc"].clone(),
            Err(_) => { log!("open: no answer from the Mac"); break json!((0..paths.len() + urls.len()).collect::<Vec<_>>()); }
        }
    };
    ASKED.lock().unwrap().get_or_insert_default().remove(&key);
    writeln!(c, "{}", json!({"pc": pc}))
}
pub fn answer(key: u64, a: Json) { if let Some(t) = ASKED.lock().unwrap().get_or_insert_default().get(&key) { let _ = t.send(a); } }

// ---------------------------------------------------------------- the program GNOME opens files with

/// What GNOME says these are, "application/pdf" for instance.
fn types(paths: &[PathBuf]) -> Vec<String> {
    paths.iter().map(|p| {
        let o = Command::new("gio").args(["info", "-a", "standard::content-type"]).arg(p).env("LC_ALL", "C").stdin(Stdio::null()).output().map(|o| String::from_utf8_lossy(&o.stdout).into_owned()).unwrap_or_default();
        o.lines().find_map(|l| l.trim().strip_prefix("standard::content-type: ")).unwrap_or("application/octet-stream").to_string()
    }).collect()
}

/// The program of the PC for a kind of file: what GNOME says without the list of the Mac.
fn usual(kind: &str) -> Option<String> {
    let rest = desktops().into_iter().skip(1).collect::<Vec<_>>().join(":");
    let o = Command::new("gio").args(["mime", kind]).env("XDG_CURRENT_DESKTOP", if rest.is_empty() { "none" } else { &rest }).env("LC_ALL", "C").stdin(Stdio::null()).output().ok()?;
    let text = String::from_utf8_lossy(&o.stdout).into_owned();
    // The default one is on the first line, then those that can.
    text.split_whitespace().map(|w| w.trim_matches(|c: char| !c.is_ascii_alphanumeric())).find(|w| w.ends_with(".desktop") && *w != LAUNCHER).map(Into::into)
}

/// Opens files and addresses here, each with its usual program.
pub fn here(what: &[(String, String)]) {
    let mut by: BTreeMap<String, Vec<&str>> = BTreeMap::new();
    for (uri, kind) in what { match usual(kind) { Some(a) => by.entry(a).or_default().push(uri), None => log!("nothing here opens {kind}") } }
    let bus = zbus::blocking::Connection::session().ok();
    for (app, uris) in by {
        // Started by GNOME its window comes to the front.
        if bus.as_ref().is_some_and(|b| b.call_method(Some(SHELL.0), SHELL.1, Some(SHELL.2), "Open", &(&app, &uris)).is_ok_and(|m| m.body().deserialize().unwrap_or(false))) { continue; }
        let Some(file) = apps::launcher(&app) else { log!("{app} is not there"); continue };
        if let Err(e) = Command::new("gio").arg("launch").arg(file).args(&uris).stdin(Stdio::null()).status() { log!("{app}: {e}"); }
    }
}
/// The same for paths from the home folder, chosen on the Mac.
pub fn there(paths: &[String]) {
    let all: Vec<PathBuf> = paths.iter().map(|p| files::real(p)).collect();
    here(&all.iter().map(|p| files::uri(p)).zip(types(&all)).collect::<Vec<_>>());
}

/// tuxlight open <file or address>...
pub fn run(args: &[&str]) -> Result<(), Box<dyn std::error::Error>> {
    let web = |a: &str| a.split_once(':').filter(|(s, _)| s.len() > 1 && *s != "file" && s.chars().all(|c| c.is_ascii_alphanumeric() || "+-.".contains(c))).map(|(s, _)| s.to_lowercase());
    let (urls, rest): (Vec<&str>, Vec<&str>) = args.iter().partition(|a| web(a).is_some() && !Path::new(a).exists());
    let paths: Vec<PathBuf> = rest.iter().filter_map(|a| files::path_of(a).or_else(|| std::path::absolute(a).ok())).collect();
    // A name in an old encoding cannot be told to the Mac: that file opens here.
    let (paths, odd): (Vec<_>, Vec<_>) = paths.into_iter().partition(|p| p.to_str().is_some());
    let kinds = types(&paths);
    let all: Vec<(String, String)> = paths.iter().map(|p| files::uri(p)).zip(kinds.clone()).chain(urls.iter().map(|u| (u.to_string(), format!("x-scheme-handler/{}", web(u).unwrap_or_default())))).collect();
    let ask = || -> io::Result<Vec<usize>> {
        let mut s = UnixStream::connect(socket())?;
        writeln!(s, "{}", json!({"files": paths, "types": kinds, "urls": urls}))?;
        let mut line = String::new();
        BufReader::new(s).read_line(&mut line)?;
        let o: Json = serde_json::from_str(&line)?;
        Ok(o["pc"].as_array().into_iter().flatten().filter_map(|i| Some(i.as_u64()? as usize)).collect())
    };
    let left = if all.is_empty() { vec![] } else { ask().unwrap_or_else(|_| (0..all.len()).collect()) };
    here(&left.into_iter().filter_map(|i| all.get(i).cloned()).chain(odd.iter().map(|p| files::uri(p)).zip(types(&odd))).collect::<Vec<_>>());
    Ok(())
}
