//! The whole desktop on a screen of its own, as large as the Mac's window: GNOME adds a virtual monitor when its
//! capture starts and removes it with it. Meanwhile it is the only one in use, so every window is there.
//! Nothing is saved: once the capture is over GNOME goes back to its own arrangement.
//!
//! Mutter 46 crashes, and the session with it, when the monitors are configured between the removal of a virtual one and
//! the moment it notices (freed CRTC, meta_renderer_native_create_view), or when a virtual one that is still captured is
//! turned off. Hence three rules:
//!   - a virtual monitor never changes size: that queues such a configuration (rebuild_virtual_idle_cb), and the
//!     connection may be cut right then. Another size is another capture;
//!   - only one at a time, whichever process asks: the old one is gone before the next one is asked for (`Turn`);
//!   - `arrange` never runs during `remove`.

use crate::log;
use std::{collections::{HashMap, HashSet}, sync::{Mutex, atomic::{AtomicU32, Ordering::Relaxed}}, thread::sleep, time::Duration};
use zbus::{blocking::Connection, zvariant::{OwnedValue, Value}};

const DC: (&str, &str) = ("org.gnome.Mutter.DisplayConfig", "/org/gnome/Mutter/DisplayConfig");

type Spec = (String, String, String, String); // connector, vendor, product, serial
type Mode = (String, i32, i32, f64, f64, Vec<f64>, HashMap<String, OwnedValue>);
type Monitor = (Spec, Vec<Mode>, HashMap<String, OwnedValue>);
type Logical = (i32, i32, f64, u32, bool, Vec<Spec>, HashMap<String, OwnedValue>);
type State = (u32, Vec<Monitor>, Vec<Logical>, HashMap<String, OwnedValue>);

/// The size and scale wanted, and the monitors that were there before that one.
struct Wanted { w: i32, h: i32, scale: f64, before: HashSet<String>, tries: u32 }
static WANTED: Mutex<Option<Wanted>> = Mutex::new(None);

fn state(bus: &Connection) -> Option<State> {
    bus.call_method(Some(DC.0), DC.1, Some(DC.0), "GetCurrentState", &()).map_err(|e| log!("monitors: {e}")).ok()?.body().deserialize().map_err(|e| log!("monitors: {e}")).ok()
}

/// How many pixels of the main monitor make one unit of GNOME. Without GNOME's fractional scaling everything it says is in pixels.
pub fn scale(bus: &Connection) -> f64 { state(bus).and_then(|s| s.2.iter().find(|l| l.4).map(|l| l.2)).unwrap_or(1.) }

/// The right to add a virtual monitor, one process at a time: two of them that both saw none would both add one, `arrange`
/// would turn off the one that is still filmed, and GNOME would crash.
pub struct Turn(#[allow(dead_code)] std::fs::File);

/// Waits until no virtual monitor is left, ours or of another session: there is only one at a time. None: another one stays.
pub fn alone(bus: &Connection) -> Option<Turn> {
    use std::os::fd::AsRawFd;
    let file = std::fs::File::create(std::env::var("XDG_RUNTIME_DIR").unwrap_or("/tmp".into()) + "/tuxlight-screen.lock").map_err(|e| log!("monitors: {e}")).ok()?;
    let mut mine = false;
    for _ in 0..240 {
        mine = mine || unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0;
        if mine && virtuals(bus) == Some(0) { return Some(Turn(file)); }
        sleep(Duration::from_millis(25));
    }
    log!("monitors: another virtual one stays");
    None
}
fn virtuals(bus: &Connection) -> Option<usize> { state(bus).map(|s| s.1.iter().filter(|m| m.0.2 == "Virtual remote monitor").count()) }
/// Its capture has started: the next process may look for it once GNOME has added it, or once `remove` has ended a capture that is over already.
pub fn added(bus: &Connection, turn: Turn) {
    let (bus, over) = (bus.clone(), OVER.load(Relaxed));
    std::thread::spawn(move || { for _ in 0..150 { if OVER.load(Relaxed) != over || virtuals(&bus).is_some_and(|n| n > 0) { break; } sleep(Duration::from_millis(20)); } drop(turn); });
}
static OVER: AtomicU32 = AtomicU32::new(0);

fn names(bus: &Connection) -> HashSet<String> { state(bus).map(|s| s.1.into_iter().map(|m| m.0.0).collect()).unwrap_or_default() }

/// Before a capture starts.
pub fn want(bus: &Connection, w: u32, h: u32, scale: u8) {
    let mut g = WANTED.lock().unwrap();
    *g = Some(Wanted { w: w as i32, h: h as i32, scale: scale.max(1) as f64, before: names(bus), tries: 0 });
}

/// Ends a capture with `stop` and waits until GNOME has forgotten its monitor.
pub fn remove(bus: &Connection, stop: impl FnOnce()) {
    let mut g = WANTED.lock().unwrap();
    *g = None;
    stop();   // GNOME has seen it when it answers the next question: a monitor that was not there yet will not come
    for _ in 0..100 {
        if virtuals(bus) == Some(0) { break; }
        sleep(Duration::from_millis(20));
    }
    sleep(Duration::from_millis(60));
    OVER.fetch_add(1, Relaxed);
}

/// After every change of monitors: ours alone, at the right scale.
pub fn arrange(bus: &Connection) {
    let mut g = WANTED.lock().unwrap();
    let Some(want) = g.as_mut() else { return };
    let Some((serial, monitors, logical, _)) = state(bus) else { return };
    let Some((name, mode)) = monitors.iter().filter(|m| !want.before.contains(&m.0.0)).find_map(|m| m.1.iter().find(|x| x.1 == want.w && x.2 == want.h).map(|x| (m.0.0.clone(), x.clone()))) else { return };
    // 2 is for the Retina screens of the Mac; GNOME refuses it on a screen that would become too small.
    let scale = if mode.5.contains(&want.scale) { want.scale } else { 1. };
    if let [l] = &logical[..] && l.5.len() == 1 && l.5[0].0 == name && l.2 == scale { want.tries = 0; return; }
    want.tries += 1;
    if want.tries > 5 { return; }
    let none = HashMap::<&str, Value>::new;
    let one = vec![(0i32, 0i32, scale, 0u32, true, vec![(name.as_str(), mode.0.as_str(), none())])];
    match bus.call_method(Some(DC.0), DC.1, Some(DC.0), "ApplyMonitorsConfig", &(serial, 1u32, one, none())) {
        Ok(_) => log!("desktop: {}x{} scale {scale} on {name}", want.w, want.h),
        Err(e) => log!("desktop: {e}"),   // the monitors changed meanwhile: there will be another signal
    }
}
