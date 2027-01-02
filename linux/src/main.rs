//! Tuxlight, PC side: the windows of this GNOME session, one by one, for a Mac.
//!   tuxlight host             started by the Mac through SSH, talks on stdin/stdout (see proto.rs)
//!   tuxlight screen           the screen the windows are on while a Mac shows them (see screen.rs)
//!   tuxlight receive          files from the Mac: a tar on stdin
//!   tuxlight share <socket> [folder]   the files of the PC for the Finder (see share.rs)
//!   tuxlight open <file or address>...   on the Mac or here, as the Mac says (see open.rs)
//!   tuxlight launchers add|remove
//!   tuxlight extension on|off
//!   tuxlight load             loads the GNOME extension, or its new version, in the open session, without logging out

mod apps;
mod burger;
mod capture;
mod clipboard;
mod cursor;
mod desktop;
mod drag;
#[allow(clippy::all, warnings)]
mod ffi;
mod files;
mod find;
mod gpu;
mod hig;
mod host;
mod load;
mod mic;
mod notify;
mod open;
mod opus;
mod proto;
mod reader;
mod screen;
mod share;
mod slow;
mod sound;

pub const EXTENSION: &str = "tuxlight@qberal.github.io";
/// Where the GNOME extension answers: bus name, path, interface.
pub const SHELL: (&str, &str, &str) = ("org.gnome.Shell", "/io/github/qberal/Tuxlight", "io.github.qberal.Tuxlight");

fn main() {
    // An SSH login has no session address in its environment; GNOME's is always here.
    unsafe {
        let run = format!("/run/user/{}", libc::getuid());
        if std::env::var_os("XDG_RUNTIME_DIR").is_none() { std::env::set_var("XDG_RUNTIME_DIR", &run); }
        if std::env::var_os("DBUS_SESSION_BUS_ADDRESS").is_none() { std::env::set_var("DBUS_SESSION_BUS_ADDRESS", format!("unix:path={run}/bus")); }
    }
    // A file name in an old encoding is no text: as an address it can be written.
    let a: Vec<String> = std::env::args_os().skip(1).map(|a| a.into_string().unwrap_or_else(|a| files::uri(&std::path::absolute(&a).unwrap_or(a.into())))).collect();
    let a: Vec<&str> = a.iter().map(String::as_str).collect();
    let r: Result<(), Box<dyn std::error::Error>> = match a[..] {
        ["host"] => host::run(),
        ["screen"] => screen::hold(),
        ["receive"] => files::receive().map_err(Into::into),
        ["send"] => files::send().map_err(Into::into),
        ["share", socket] => share::serve(socket, None).map_err(Into::into),
        ["share", socket, folder] => share::serve(socket, Some(folder)).map_err(Into::into),
        ["open", ref what @ ..] => open::run(what),
        ["launchers", how @ ("add" | "remove")] => apps::launchers(how == "add").map_err(Into::into),
        ["extension", how @ ("on" | "off")] => load::enable(how == "on"),
        ["load"] => load::load(),
        _ => Err("usage: tuxlight host | screen | receive | send | share <socket> [folder] | open <file>... | launchers add|remove | extension on|off | load".into()),
    };
    if let Err(e) = r {
        eprintln!("[pc] {e}");
        std::process::exit(1);
    }
}
