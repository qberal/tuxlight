//! Turning the GNOME extension on, or another version of it, even in a session that is already open.

use crate::{EXTENSION, SHELL, apps};
use std::{collections::HashMap, path::{Path, PathBuf}, process::Command, thread::sleep, time::{Duration, Instant}};
use zbus::{blocking::{Connection, connection}, zvariant::{OwnedObjectPath, OwnedValue}};

type Error = Box<dyn std::error::Error>;
const RD: &str = "org.gnome.Mutter.RemoteDesktop";
const ACC: &str = "org.a11y.atspi.Accessible";
type Ref = (String, OwnedObjectPath);

pub fn enable(on: bool) -> Result<(), Error> {
    let now = apps::setting("org.gnome.shell", "enabled-extensions").ok_or("no GNOME settings")?;
    let mut list: Vec<String> = now.trim_start_matches("@as ").trim_matches(['[', ']']).split(',').map(|s| s.trim().trim_matches('\'').to_string()).filter(|s| !s.is_empty()).collect();
    if list.iter().any(|u| u == EXTENSION) == on { return Ok(()); }
    if on { list.push(EXTENSION.into()) } else { list.retain(|u| u != EXTENSION) }
    let text = format!("[{}]", list.iter().map(|u| format!("'{u}'")).collect::<Vec<_>>().join(", "));
    let ok = Command::new("gsettings").args(["set", "org.gnome.shell", "enabled-extensions", &text]).status()?.success();
    println!("extension {} in settings", if on { "enabled" } else { "disabled" });
    if ok { Ok(()) } else { Err("gsettings refused".into()) }
}

struct Session { bus: Connection, a11y: Connection }

/// Through GNOME's own console (Alt+F2, lg): it only looks for new extensions at login.
/// Every text is read back before Enter; anything unexpected is cancelled with Escape.
pub fn load() -> Result<(), Error> {
    let bus = Connection::session()?;
    let addr: String = bus.call_method(Some("org.a11y.Bus"), "/org/a11y/bus", Some("org.a11y.Bus"), "GetAddress", &())?.body().deserialize()?;
    let s = Session { a11y: connection::Builder::address(addr.as_str())?.build()?, bus };
    let from = std::env::var_os("TL_EXTENSION").map_or_else(|| apps::home().join(".local/share/gnome-shell/extensions").join(EXTENSION), Into::into);
    let wanted = checksum(&from.join("extension.js"))?;
    if s.state() == Some(1.) && s.source().as_deref() == Some(&wanted) { println!("extension already running"); return Ok(()); }
    if s.state().is_some_and(|n| n != 1.) { return Err("GNOME knows this extension but does not run it: log out and back in".into()); }
    if s.bus.call_method(Some("org.gnome.ScreenSaver"), "/org/gnome/ScreenSaver", Some("org.gnome.ScreenSaver"), "GetActive", &())?.body().deserialize::<bool>()? { return Err("the PC is locked".into()); }
    let start = Instant::now();
    while s.idle()? < 4000 {
        if start.elapsed() > Duration::from_secs(300) { return Err("someone is using the PC without a pause".into()); }
        sleep(Duration::from_millis(500));
    }
    let rd: OwnedObjectPath = s.bus.call_method(Some(RD), "/org/gnome/Mutter/RemoteDesktop", Some(RD), "CreateSession", &())?.body().deserialize()?;
    let session = format!("{RD}.Session");
    s.bus.call_method(Some(RD), &rd, Some(session.as_str()), "Start", &())?;
    sleep(Duration::from_millis(300));
    let send = |sym: u32, down: bool| s.bus.call_method(Some(RD), &rd, Some(session.as_str()), "NotifyKeyboardKeysym", &(sym, down)).map(drop);
    let key = |sym: u32| -> zbus::Result<()> { send(sym, true)?; send(sym, false)?; sleep(Duration::from_millis(6)); Ok(()) };
    let (esc, f2, enter, alt) = (0xff1b, 0xffbf, 0xff0d, 0xffe9);
    let (path, m) = (copy(&from, &wanted)?, "Main.extensionManager");
    let line = format!("Promise.resolve({m}.lookup('{EXTENSION}') && {m}.unloadExtension({m}.lookup('{EXTENSION}'))).then(() => {m}.loadExtension({m}.createExtensionObject('{EXTENSION}', Gio.File.new_for_path('{}'), 2)))", path.display());
    let typed = (|| -> Result<(), Error> {
        send(alt, true)?; key(f2)?; send(alt, false)?;
        s.expect("", "the Run box did not open")?;
        for c in "lg".bytes() { key(c as u32)?; }
        s.expect("lg", "unexpected text")?;
        key(enter)?;
        sleep(Duration::from_millis(800));
        s.expect("", "the console did not open")?;
        for c in line.bytes() { key(c as u32)?; }
        s.expect(&line, "the line was not typed properly")?;
        key(enter)?;
        for _ in 0..50 { if s.state() == Some(1.) && s.source().as_deref() == Some(&wanted) { break } sleep(Duration::from_millis(100)); }
        Ok(())
    })();
    for _ in 0..if typed.is_ok() { 1 } else { 3 } { key(esc)?; sleep(Duration::from_millis(300)); }
    s.bus.call_method(Some(RD), &rd, Some(session.as_str()), "Stop", &())?;
    typed?;
    if s.state() == Some(1.) && s.source().as_deref() == Some(&wanted) { println!("extension running"); Ok(()) } else { Err("the extension did not start".into()) }
}

fn checksum(file: &Path) -> Result<String, Error> {
    let out = Command::new("sha256sum").arg(file).output()?;
    Ok(String::from_utf8(out.stdout)?.split_whitespace().next().ok_or("no extension on the disk")?.into())
}
/// GNOME reads the code of a given file only once: an update has to come from a file it has never seen.
/// At the next login it takes the usual one again, which is the same by then.
fn copy(from: &Path, sum: &str) -> Result<PathBuf, Error> {
    let all = apps::home().join(".local/share/tuxlight");
    let to = all.join(format!("extension-{}", &sum[..12]));
    std::fs::create_dir_all(&to)?;
    for f in ["extension.js", "metadata.json"] { std::fs::copy(from.join(f), to.join(f))?; }
    for old in std::fs::read_dir(&all)?.flatten().filter(|d| d.path() != to && d.file_name().to_string_lossy().starts_with("extension-")) {
        for f in ["extension.js", "metadata.json"] { let _ = std::fs::remove_file(old.path().join(f)); }
        let _ = std::fs::remove_dir(old.path());
    }
    Ok(to)
}

impl Session {
    /// The code GNOME has in memory. None: a version from before this question.
    fn source(&self) -> Option<String> {
        let m = self.bus.call_method(Some(SHELL.0), SHELL.1, Some("org.freedesktop.DBus.Properties"), "Get", &(SHELL.2, "Source")).ok()?;
        String::try_from(m.body().deserialize::<OwnedValue>().ok()?).ok()
    }
    fn state(&self) -> Option<f64> {
        let m = self.bus.call_method(Some(SHELL.0), "/org/gnome/Shell", Some("org.gnome.Shell.Extensions"), "GetExtensionInfo", &(EXTENSION,)).ok()?;
        m.body().deserialize::<HashMap<String, OwnedValue>>().ok()?.get("state").and_then(|v| f64::try_from(v).ok())
    }
    fn idle(&self) -> zbus::Result<u64> {
        self.bus.call_method(Some("org.gnome.Mutter.IdleMonitor"), "/org/gnome/Mutter/IdleMonitor/Core", Some("org.gnome.Mutter.IdleMonitor"), "GetIdletime", &())?.body().deserialize()
    }
    /// Waits for the focused field of GNOME Shell itself to hold exactly this text.
    fn expect(&self, want: &str, why: &str) -> Result<(), Error> {
        let start = Instant::now();
        while start.elapsed() < Duration::from_secs(4) {
            if self.focused() == [want] { return Ok(()); }
            sleep(Duration::from_millis(50));
        }
        Err(why.into())
    }
    fn ask<R: serde::de::DeserializeOwned + zbus::zvariant::Type>(&self, r: &Ref, iface: &str, method: &str) -> Option<R> {
        self.a11y.call_method(Some(r.0.as_str()), &r.1, Some(iface), method, &()).ok()?.body().deserialize().ok()
    }
    fn focused(&self) -> Vec<String> {
        let root = ("org.a11y.atspi.Registry".to_string(), OwnedObjectPath::try_from("/org/a11y/atspi/accessible/root").unwrap());
        let name = |r: &Ref| self.a11y.call_method(Some(r.0.as_str()), &r.1, Some("org.freedesktop.DBus.Properties"), "Get", &(ACC, "Name")).ok().and_then(|m| m.body().deserialize::<OwnedValue>().ok()).and_then(|v| String::try_from(v).ok());
        let shell = self.ask::<Vec<Ref>>(&root, ACC, "GetChildren").unwrap_or_default().into_iter().find(|a| name(a).as_deref() == Some("gnome-shell"));
        let (mut out, mut todo) = (vec![], shell.map(|s| (s, 0)).into_iter().collect::<Vec<_>>());
        while let Some((n, depth)) = todo.pop() {
            let st = self.ask::<Vec<u32>>(&n, ACC, "GetState").filter(|s| s.len() > 1).map_or(0, |s| s[0] as u64 | (s[1] as u64) << 32);
            let has = |b: u32| st >> b & 1 == 1;
            if depth > 25 || depth > 0 && !has(30) { continue; } // visible
            if has(7) && has(12) && has(25) { // editable, focused, showing
                if let Ok(m) = self.a11y.call_method(Some(n.0.as_str()), &n.1, Some("org.a11y.atspi.Text"), "GetText", &(0i32, -1i32)) && let Ok(t) = m.body().deserialize() { out.push(t); }
            }
            todo.extend(self.ask::<Vec<Ref>>(&n, ACC, "GetChildren").unwrap_or_default().into_iter().map(|c| (c, depth + 1)));
        }
        out
    }
}
