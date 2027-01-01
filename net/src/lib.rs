//! What goes between the PC and the Mac when SSH is only there to introduce them to each other.
//!
//! SSH is TCP: one lost packet holds back everything behind it, windows, sound and keyboard alike, for a whole round trip, and TCP
//! takes every loss for a traffic jam. Here every packet stands for itself (UDP, AES-GCM, keys handed over through SSH, as mosh does):
//!   - what must arrive in order (keys, mouse, menus, lists) travels ahead of everything else, and again without waiting to be asked;
//!   - each picture of each window is on its own, with spare pieces (Reed-Solomon) that replace the lost ones without a round trip;
//!   - sound is never waited for: each packet also carries the one before;
//!   - large things (clipboard, icons) take what is left.
//! The speed follows what arrives and how long it takes, not what gets lost.
//!
//!   core.rs   one end, without a socket or a clock: packets and times in, packets and messages out
//!   pace.rs   how fast
//!   slow.rs   copies through SSH, which give way to all this
//!   wire.rs   sockets, threads, and the packets of the small apps of the Mac that go through Tuxlight itself
//!   ffi.rs    the same for Swift
//!   files.rs  between macOS and the folder of the PC, which SSH carries: nothing to do with the rest
//!   sim.rs    networks that do not exist, for the tests

pub mod core;
#[cfg(target_os = "macos")]
pub mod ffi;
pub mod files;
pub mod pace;
#[cfg(test)]
mod sim;
pub mod slow;
pub mod wire;

/// Microseconds of a clock that never goes back.
pub type Us = u64;

pub fn now_us() -> Us {
    let mut t = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    // The one that stops while the Mac sleeps: what was on its way then is not late.
    #[cfg(target_os = "macos")]
    let clock = libc::CLOCK_UPTIME_RAW;
    #[cfg(not(target_os = "macos"))]
    let clock = libc::CLOCK_MONOTONIC;
    unsafe { libc::clock_gettime(clock, &mut t) };
    t.tv_sec as u64 * 1_000_000 + t.tv_nsec as u64 / 1000
}
