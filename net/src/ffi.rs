//! For Swift. See mac/net.h.

use crate::{core::Event, files, wire::{State, Wire, from_hex, relay}};
use std::{ffi::{CStr, c_char, c_void}, net::{SocketAddr, ToSocketAddrs}, sync::{Arc, mpsc}, time::Duration};

type Heard = extern "C" fn(*mut c_void, u8, u32, *const u8, usize);
struct Context(*mut c_void);
unsafe impl Send for Context {}
impl Context { fn get(&self) -> *mut c_void { self.0 } }

unsafe fn text<'a>(p: *const c_char) -> Option<&'a str> { if p.is_null() { None } else { unsafe { CStr::from_ptr(p) }.to_str().ok() } }

/// What names stand for comes first, SSH goes there too. But macOS can take 5 s to say it (a .local without IPv6): if the PC told
/// addresses as well, a name has 0.1 s, and is added when it comes.
fn call(known: &str, look: impl Fn(&str) -> Vec<SocketAddr> + Send + 'static, keys: &[u8; 64], relay: Option<&str>, heard: impl Fn(Event) + Send + 'static) -> Option<Arc<Wire>> {
    let (mut told, mut names) = (vec![], vec![]);
    for a in known.split_whitespace() { match a.parse::<SocketAddr>() { Ok(a) => told.push(a), Err(_) => names.push(a.to_string()) } }
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || tx.send(names.iter().flat_map(|n| look(n)).collect::<Vec<_>>()));
    let found = if told.is_empty() { rx.recv().ok() } else { rx.recv_timeout(Duration::from_millis(100)).ok() };
    let late = found.is_none();
    let mut to = vec![];
    for a in found.into_iter().flatten().chain(told) { if !to.contains(&a) && to.len() < 24 { to.push(a); } }
    if to.is_empty() { return None; }
    let w = Wire::call(to, keys, relay, heard).ok()?;
    if late { let w = Arc::downgrade(&w); std::thread::spawn(move || if let Ok(more) = rx.recv() && let Some(w) = w.upgrade() { w.also(more); }); }
    Some(w)
}
/// `known`: "address:port" separated by spaces, names allowed. `relay`: where Tuxlight takes packets, or null. `heard` is called on one thread
/// of ours: kind 1 packets go through, kind 2 the PC said goodbye, else a message.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_call(known: *const c_char, keys: *const c_char, relay: *const c_char, heard: Heard, context: *mut c_void) -> *const Wire {
    let (Some(known), Some(keys)) = (unsafe { text(known) }, unsafe { text(keys) }.and_then(from_hex)) else { return std::ptr::null() };
    let context = Context(context);
    let on = move |e| match e {
        Event::Up => heard(context.get(), 1, 0, std::ptr::null(), 0),
        Event::Goodbye => heard(context.get(), 2, 0, std::ptr::null(), 0),
        Event::Message { kind, sid, body } => heard(context.get(), kind, sid, body.as_ptr(), body.len()),
    };
    call(known, |n| n.to_socket_addrs().map(Vec::from_iter).unwrap_or_default(), &keys, unsafe { text(relay) }, on).map_or(std::ptr::null(), Arc::into_raw)
}
/// `how`: 0 in order and first, 1 when there is room, 2 sound, 3 as 0 and what a hand does (`tuxlight_forget`).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_say(w: *const Wire, how: u8, kind: u8, sid: u32, p: *const u8, n: usize) {
    let b = if n == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(p, n) } };
    let w = unsafe { &*w };
    match how { 0 => w.say(kind, sid, &[b]), 1 => w.say_later(kind, sid, &[b]), 3 => w.with(|c| c.press(kind, sid, &[b])), _ => w.play(kind, sid, b) }
}
/// What is said from now on arrives after everything left for later.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_after_all(w: *const Wire) { unsafe { &*w }.with(|c| c.after_all()); }
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_state(w: *const Wire) -> State { unsafe { &*w }.state() }
/// What was typed and pressed and has not arrived is not wanted any more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_forget(w: *const Wire) { unsafe { &*w }.with(|c| c.forget()); }
/// Text of at most n - 1 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_trouble(w: *const Wire, out: *mut u8, n: usize) {
    let t = unsafe { &*w }.trouble();
    let k = t.len().min(n - 1);
    unsafe { std::ptr::copy_nonoverlapping(t.as_ptr(), out, k); *out.add(k) = 0; }
}
/// `heard` may still be called for a moment, not later than a second.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_close(w: *const Wire) { unsafe { &*w }.close(); }
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_relay(path: *const c_char) -> bool { unsafe { text(path) }.is_some_and(|p| relay::start(p).is_ok()) }
/// See files.rs. False: `to` has to do without.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_files(path: *const c_char, to: *const c_char) -> bool { unsafe { text(path).zip(text(to)) }.is_some_and(|(p, t)| files::start(p, t).is_ok()) }
/// After that the pointer means nothing any more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_free(w: *const Wire) { drop(unsafe { Arc::from_raw(w) }); }

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wire::keys;
    use std::time::Instant;

    /// A name that takes its time: nothing waits for it, and it is still used where nothing else leads to the PC.
    #[test]
    fn slow_name() {
        for relayed in [false, true] {
            let path = format!("{}/tl-name-{}", std::env::temp_dir().display(), std::process::id());
            if relayed { relay::start(&path).unwrap(); }
            for told_right in [true, false] {
                let k = keys();
                let (pc, port) = Wire::serve(&k, |_| {}).unwrap();
                let (tx, rx) = mpsc::channel();
                let (found, wait) = mpsc::channel();
                // Ours, and it never answers.
                let silent = (47900..48900).find_map(|p| std::net::UdpSocket::bind(("127.0.0.1", p)).ok()).unwrap();
                let known = format!("pc.local:{port} 127.0.0.1:{}", if told_right { port } else { silent.local_addr().unwrap().port() });
                let t = Instant::now();
                let mac = call(&known, move |_| wait.recv_timeout(Duration::from_secs(20)).into_iter().collect(), &k, relayed.then_some(path.as_str()), move |e| { let _ = tx.send(e); }).unwrap();
                assert!(t.elapsed() < Duration::from_secs(5));
                if !told_right {
                    assert!(rx.recv_timeout(Duration::from_millis(300)).is_err());
                    found.send(SocketAddr::from(([127, 0, 0, 1], port))).unwrap();
                }
                assert_eq!(rx.recv_timeout(Duration::from_secs(5)), Ok(Event::Up));
                mac.close(); pc.close();
            }
            let _ = std::fs::remove_file(path);
        }
    }
    /// Known at once it comes first, SSH goes there too. Alone it is waited for.
    #[test]
    fn quick_name() {
        let way = |told: bool, ms| {
            let k = keys();
            let (pc, port) = Wire::serve(&k, |_| {}).unwrap();
            let (tx, rx) = mpsc::channel();
            let known = format!("pc.local:{port}") + &if told { format!(" 127.0.0.1:{port}") } else { String::new() };
            let look = move |_: &str| { std::thread::sleep(Duration::from_millis(ms)); vec![SocketAddr::from((std::net::Ipv6Addr::LOCALHOST, port))] };
            let mac = call(&known, look, &k, None, move |e| { let _ = tx.send(e); }).unwrap();
            assert_eq!(rx.recv_timeout(Duration::from_secs(5)), Ok(Event::Up));
            let by_name = mac.peer().unwrap().is_ipv6();
            mac.close(); pc.close();
            by_name
        };
        // More than once: on a busy Mac even that may take 0.1 s.
        assert!((0..5).any(|_| way(true, 0)));
        assert!(way(false, 300));
        assert!(call("pc.local:1", |_| vec![], &keys(), None, |_| {}).is_none());
    }
}
