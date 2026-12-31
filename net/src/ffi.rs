//! For Swift. See mac/net.h.

use crate::{core::Event, now_us, wire::{State, Wire, from_hex, relay}};
use std::{ffi::{CStr, c_char, c_void}, net::{SocketAddr, ToSocketAddrs}, sync::Arc};

type Heard = extern "C" fn(*mut c_void, u8, u32, *const u8, usize);
struct Context(*mut c_void);
unsafe impl Send for Context {}
impl Context { fn get(&self) -> *mut c_void { self.0 } }

unsafe fn text<'a>(p: *const c_char) -> Option<&'a str> { if p.is_null() { None } else { unsafe { CStr::from_ptr(p) }.to_str().ok() } }

/// `known`: "address:port" separated by spaces, names allowed. `relay`: where Tuxlight takes packets, or null. `heard` is called on one thread
/// of ours: kind 1 packets go through, kind 2 the PC said goodbye, else a message.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_call(known: *const c_char, keys: *const c_char, relay: *const c_char, heard: Heard, context: *mut c_void) -> *const Wire {
    let (Some(known), Some(keys)) = (unsafe { text(known) }, unsafe { text(keys) }.and_then(from_hex)) else { return std::ptr::null() };
    let mut to: Vec<SocketAddr> = vec![];
    for a in known.split(' ').filter(|a| !a.is_empty()).filter_map(|a| a.to_socket_addrs().ok()).flatten() { if !to.contains(&a) && to.len() < 24 { to.push(a); } }
    if to.is_empty() { return std::ptr::null(); }
    let context = Context(context);
    let on = move |e| match e {
        Event::Up => heard(context.get(), 1, 0, std::ptr::null(), 0),
        Event::Goodbye => heard(context.get(), 2, 0, std::ptr::null(), 0),
        Event::Message { kind, sid, body } => heard(context.get(), kind, sid, body.as_ptr(), body.len()),
    };
    match Wire::call(to, &keys, unsafe { text(relay) }, on) { Ok(w) => Arc::into_raw(w), Err(_) => std::ptr::null() }
}
/// `how`: 0 in order and first, 1 when there is room, 2 sound.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_say(w: *const Wire, how: u8, kind: u8, sid: u32, p: *const u8, n: usize) {
    let b = if n == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(p, n) } };
    let w = unsafe { &*w };
    match how { 0 => w.say(kind, sid, &[b]), 1 => w.say_later(kind, sid, &[b]), _ => w.play(kind, sid, b) }
}
/// What is said from now on arrives after everything left for later.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_after_all(w: *const Wire) { unsafe { &*w }.with(|c| c.after_all()); }
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_state(w: *const Wire) -> State { unsafe { &*w }.state() }
/// What was typed and pressed and has not arrived is not wanted any more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_forget(w: *const Wire) { unsafe { &*w }.with(|c| c.forget()); }
/// Microseconds since a piece of a picture of that stream came, of any for 0.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_blank(w: *const Wire, sid: u32) -> f64 { let t = unsafe { &*w }.with(|c| c.piece(sid)); now_us().saturating_sub(t) as f64 }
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
/// After that the pointer means nothing any more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuxlight_free(w: *const Wire) { drop(unsafe { Arc::from_raw(w) }); }
