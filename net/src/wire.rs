//! Sockets and threads around `Core`. The PC waits on a port it told the Mac through SSH, together with the keys; the Mac speaks first, to
//! every address the PC may have, and goes on with the one that answers. When one of them falls silent the others are tried again, and the
//! PC answers wherever the last packet came from: changing networks does not close anything.

use crate::{Us, core::{Core, Counts, Event, SOUND}, now_us};
use std::{
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, UdpSocket},
    os::{fd::{AsRawFd, FromRawFd, OwnedFd, RawFd}, unix::net::UnixStream},
    sync::{Arc, Mutex, MutexGuard, atomic::{AtomicBool, AtomicU64, Ordering::{Acquire, Release}}},
};

/// The ports of the PC: to be opened in its firewall if it has one.
pub const PORTS: std::ops::Range<u16> = 47800..47900;
/// Silent for that long, the other addresses are tried again.
const QUIET: Us = 1_200_000;
/// To every address at once.
const ALL: u8 = 255;

/// Where packets go in and out.
enum Way {
    /// `peer`: who answers. The PC only knows its Mac by this.
    Direct { sock: Mutex<Arc<UdpSocket>>, known: Vec<SocketAddr> },
    /// Through Tuxlight (see `relay`): datagrams of u8 which address, packet. `_theirs`: its end, open here too.
    Relayed { fd: OwnedFd, _theirs: OwnedFd, line: UnixStream },
}

pub struct Wire {
    core: Mutex<Core>,
    way: Way,
    more: Mutex<Vec<SocketAddr>>,
    peer: Mutex<Option<SocketAddr>>,
    chosen: Mutex<Option<u8>>,
    wake: (OwnedFd, OwnedFd),
    planned: AtomicU64,
    stop: AtomicBool,
    refused: Mutex<std::collections::BTreeMap<SocketAddr, String>>,
}

#[derive(Default, Clone, Copy, Debug)]
#[repr(C)]
pub struct State { pub rtt: f64, pub best_rtt: f64, pub rate: f64, pub budget: f64, pub loss: f64, pub queue: f64, pub waiting: f64, pub unsent: f64, pub silent: f64, pub up: bool, pub sure: bool }

fn plain(a: SocketAddr) -> SocketAddr { SocketAddr::new(a.ip().to_canonical(), a.port()) }
/// As a socket for IPv4 and IPv6 writes it.
fn wide(a: SocketAddr) -> SocketAddr { SocketAddr::new(match a.ip() { IpAddr::V4(v) => IpAddr::V6(v.to_ipv6_mapped()), v => v }, a.port()) }

/// One socket for IPv4 and IPv6, or for IPv4 alone where there is no IPv6.
fn socket(port: u16) -> std::io::Result<UdpSocket> {
    let six = || unsafe {
        let fd = libc::socket(libc::AF_INET6, libc::SOCK_DGRAM, 0);
        if fd < 0 { return Err(std::io::Error::last_os_error()); }
        let s = UdpSocket::from_raw_fd(fd);
        let mut a: libc::sockaddr_in6 = std::mem::zeroed();
        #[cfg(target_os = "macos")]
        { a.sin6_len = size_of_val(&a) as u8; }
        a.sin6_family = libc::AF_INET6 as _;
        a.sin6_port = port.to_be();
        set(fd, libc::IPPROTO_IPV6, libc::IPV6_V6ONLY, 0);
        libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
        if libc::bind(fd, (&raw const a).cast(), size_of_val(&a) as u32) != 0 { return Err(std::io::Error::last_os_error()); }
        Ok(s)
    };
    let s = match six() { Ok(s) => s, Err(e) if e.kind() == std::io::ErrorKind::AddrInUse => return Err(e), Err(_) => UdpSocket::bind((Ipv4Addr::UNSPECIFIED, port))? };
    s.set_nonblocking(true)?;
    let fd = s.as_raw_fd();
    for b in [8 << 20, 4 << 20, 1 << 20] { if set(fd, libc::SOL_SOCKET, libc::SO_RCVBUF, b) { break; } }
    set(fd, libc::SOL_SOCKET, libc::SO_SNDBUF, 2 << 20);
    // Ahead of downloads in the queues of the Wi-Fi, as SSH was asked to be.
    set(fd, libc::IPPROTO_IP, libc::IP_TOS, 0xb8);
    set(fd, libc::IPPROTO_IPV6, libc::IPV6_TCLASS, 0xb8);
    #[cfg(target_os = "macos")]
    set(fd, libc::SOL_SOCKET, 0x1116 /* SO_NET_SERVICE_TYPE */, 3 /* interactive video */);
    Ok(s)
}
pub(crate) fn set(fd: RawFd, level: i32, name: i32, value: i32) -> bool { unsafe { libc::setsockopt(fd, level, name, (&raw const value).cast(), 4) == 0 } }

fn pipe() -> std::io::Result<(OwnedFd, OwnedFd)> {
    let mut f = [0; 2];
    unsafe {
        if libc::pipe(f.as_mut_ptr()) != 0 { return Err(std::io::Error::last_os_error()); }
        for x in f { libc::fcntl(x, libc::F_SETFL, libc::O_NONBLOCK); libc::fcntl(x, libc::F_SETFD, libc::FD_CLOEXEC); }
        Ok((OwnedFd::from_raw_fd(f[0]), OwnedFd::from_raw_fd(f[1])))
    }
}

/// Until one of them can be read, or that many microseconds are over.
fn wait(fds: &[RawFd], us: Us) {
    let mut p: Vec<libc::pollfd> = fds.iter().map(|f| libc::pollfd { fd: *f, events: libc::POLLIN, revents: 0 }).collect();
    unsafe {
        #[cfg(target_os = "linux")]
        { let t = libc::timespec { tv_sec: (us / 1_000_000) as _, tv_nsec: (us % 1_000_000 * 1000) as _ }; libc::ppoll(p.as_mut_ptr(), p.len() as _, &t, std::ptr::null()); }
        #[cfg(not(target_os = "linux"))]
        {
            // poll counts in milliseconds here; select does not.
            if us < 20_000 && fds.iter().all(|f| *f < 1024) {
                let mut s: libc::fd_set = std::mem::zeroed();
                for f in fds { libc::FD_SET(*f, &mut s); }
                let mut t = libc::timeval { tv_sec: 0, tv_usec: us as _ };
                libc::select(fds.iter().max().unwrap() + 1, &mut s, std::ptr::null_mut(), std::ptr::null_mut(), &mut t);
            } else { libc::poll(p.as_mut_ptr(), p.len() as _, us.div_ceil(1000) as i32); }
        }
    }
    let _ = &mut p;
}

/// Every address this machine can be reached at, the most likely first. Not those of its virtual machines and containers.
pub fn addresses() -> Vec<IpAddr> {
    let mut out: Vec<(u8, IpAddr)> = vec![];
    unsafe {
        let mut l = std::ptr::null_mut();
        if libc::getifaddrs(&mut l) != 0 { return vec![]; }
        let mut p = l;
        while let Some(i) = p.as_ref() {
            p = i.ifa_next;
            let name = std::ffi::CStr::from_ptr(i.ifa_name).to_string_lossy();
            if i.ifa_addr.is_null() || i.ifa_flags as i32 & (libc::IFF_UP | libc::IFF_LOOPBACK) != libc::IFF_UP || ["docker", "br-", "veth", "virbr", "vmnet", "vnet"].iter().any(|n| name.starts_with(n)) { continue; }
            match (*i.ifa_addr).sa_family as i32 {
                libc::AF_INET => { let a = Ipv4Addr::from(u32::from_be((*i.ifa_addr.cast::<libc::sockaddr_in>()).sin_addr.s_addr)); if !a.is_link_local() { out.push((0, a.into())); } }
                libc::AF_INET6 => { let a = Ipv6Addr::from((*i.ifa_addr.cast::<libc::sockaddr_in6>()).sin6_addr.s6_addr); if !a.is_unicast_link_local() { out.push((1, a.into())); } }
                _ => {}
            }
        }
        libc::freeifaddrs(l);
    }
    out.sort_by_key(|a| a.0);
    out.into_iter().map(|a| a.1).take(12).collect()
}

/// 64 bytes nobody can guess.
pub fn keys() -> [u8; 64] { let mut k = [0; 64]; ring::rand::SecureRandom::fill(&ring::rand::SystemRandom::new(), &mut k).expect("no random numbers"); k }
pub fn to_hex(k: &[u8]) -> String { k.iter().map(|b| format!("{b:02x}")).collect() }
pub fn from_hex(s: &str) -> Option<[u8; 64]> { let b = s.as_bytes(); if b.len() != 128 { return None; } let mut k = [0; 64]; for (i, k) in k.iter_mut().enumerate() { *k = u8::from_str_radix(std::str::from_utf8(&b[2 * i..2 * i + 2]).ok()?, 16).ok()?; } Some(k) }

impl Wire {
    fn new(way: Way, keys: &[u8; 64], first: bool, heard: impl Fn(Event) + Send + 'static) -> std::io::Result<Arc<Wire>> {
        let w = Arc::new(Wire { core: Mutex::new(Core::new(keys, first, now_us())), way, more: Default::default(), peer: Mutex::new(None), chosen: Mutex::new(None), wake: pipe()?, planned: AtomicU64::new(0), stop: AtomicBool::new(false), refused: Default::default() });
        std::thread::Builder::new().name("network".into()).spawn({ let w = w.clone(); move || w.run(heard) })?;
        Ok(w)
    }
    /// The PC: on the first free port of `PORTS`. `heard` is called on the network's own thread and must not keep it.
    pub fn serve(keys: &[u8; 64], heard: impl Fn(Event) + Send + 'static) -> std::io::Result<(Arc<Wire>, u16)> {
        let mut last = std::io::Error::other("no free port");
        for port in PORTS { match socket(port) { Ok(sock) => return Ok((Self::new(Way::Direct { sock: Mutex::new(Arc::new(sock)), known: vec![] }, keys, false, heard)?, port)), Err(e) => last = e } }
        Err(last)
    }
    /// The Mac.
    pub fn call(known: Vec<SocketAddr>, keys: &[u8; 64], relay: Option<&str>, heard: impl Fn(Event) + Send + 'static) -> std::io::Result<Arc<Wire>> {
        // Nobody at the other end of the relay any more: straight there.
        let way = match relay.and_then(|path| relay::ask(path, &known).ok()) {
            Some((fd, _theirs, line)) => Way::Relayed { fd, _theirs, line },
            None => Way::Direct { sock: Mutex::new(Arc::new(socket(0)?)), known: known.into_iter().map(wide).collect() },
        };
        Self::new(way, keys, true, heard)
    }
    /// The PC may be there as well: a name that took its time.
    pub fn also(&self, found: Vec<SocketAddr>) {
        match &self.way {
            Way::Direct { known, .. } => { let mut more = self.more.lock().unwrap(); for a in found.into_iter().map(wide) { if !known.contains(&a) && !more.contains(&a) && known.len() + more.len() < 24 { more.push(a); } } }
            Way::Relayed { line, .. } => { let _ = relay::tell(line, &found); }
        }
    }

    fn core(&self) -> MutexGuard<'_, Core> { self.core.lock().unwrap_or_else(|e| e.into_inner()) }
    /// Something to say, then everything that may leave leaves, on this very thread.
    pub fn with<R>(&self, f: impl FnOnce(&mut Core) -> R) -> R {
        let mut c = self.core();
        let r = f(&mut c);
        let next = self.drain(&mut c);
        if next < self.planned.load(Acquire) { self.planned.store(next, Release); self.nudge(); }
        r
    }
    fn nudge(&self) { unsafe { libc::write(self.wake.1.as_raw_fd(), [0u8].as_ptr().cast(), 1); } }
    pub fn say(&self, kind: u8, sid: u32, parts: &[&[u8]]) { self.with(|c| c.say(kind, sid, parts)) }
    pub fn say_later(&self, kind: u8, sid: u32, parts: &[&[u8]]) { self.with(|c| c.say_later(kind, sid, parts)) }
    pub fn show(&self, sid: u32, key: bool, parts: &[&[u8]]) { self.with(|c| c.show(now_us(), sid, key, parts)) }
    pub fn play(&self, kind: u8, sid: u32, body: &[u8]) { self.with(|c| for b in body.chunks(SOUND) { c.play(now_us(), kind, sid, b.to_vec()) }) }
    pub fn state(&self) -> State {
        let c = self.core();
        let p = &c.pace;
        State { rtt: p.srtt as f64, best_rtt: p.min_rtt() as f64, rate: p.rate(), budget: p.budget(), loss: p.loss(), queue: p.queue() as f64, waiting: p.waiting() as f64, unsent: c.unsent() as f64, silent: now_us().saturating_sub(c.heard) as f64, up: c.is_up(), sure: p.sure() }
    }
    pub fn counts(&self) -> Counts { self.core().counts }
    pub fn peer(&self) -> Option<SocketAddr> { self.peer.lock().unwrap().map(plain) }
    /// For the journal: where this machine itself does not let packets go, and why.
    pub fn trouble(&self) -> String { self.refused.lock().unwrap().iter().map(|(a, e)| format!("{a}: {e}")).collect::<Vec<_>>().join(", ") }
    /// Says goodbye and stops.
    pub fn close(&self) { self.with(|c| c.goodbye()); self.stop.store(true, Release); self.nudge(); }

    /// Sends what may leave; when to look again.
    fn drain(&self, c: &mut Core) -> Us {
        let now = now_us();
        let silent = now.saturating_sub(c.heard) > QUIET;
        while let Some(p) = c.transmit(now) { self.send(&p, silent || !c.is_up()); }
        c.timeout(now)
    }
    fn send(&self, p: &[u8], everywhere: bool) {
        match &self.way {
            Way::Direct { sock, known } => {
                let sock = sock.lock().unwrap().clone();
                let peer = *self.peer.lock().unwrap();
                // Lost if the socket is full: it is sent again like any other.
                let to = |a: &SocketAddr| if let Err(e) = sock.send_to(p, a) && e.kind() != std::io::ErrorKind::WouldBlock && everywhere { self.refused.lock().unwrap().insert(plain(*a), e.to_string()); };
                if let Some(a) = &peer { to(a); }
                if everywhere || peer.is_none() { known.iter().chain(self.more.lock().unwrap().iter()).filter(|a| Some(**a) != peer).for_each(to); }
            }
            Way::Relayed { fd, .. } => {
                let mut b = Vec::with_capacity(p.len() + 1);
                b.push(if everywhere { ALL } else { self.chosen.lock().unwrap().unwrap_or(ALL) });
                b.extend(p);
                unsafe { libc::send(fd.as_raw_fd(), b.as_ptr().cast(), b.len(), 0) };
            }
        }
    }

    fn run(self: Arc<Self>, heard: impl Fn(Event)) {
        hurry();
        let mut again = Again::default();
        let mut buf = vec![0u8; 2048];
        let mut out = std::collections::VecDeque::new();
        let mut next = 0;
        while !self.stop.load(Acquire) {
            let now = now_us();
            let mut most = 1_000_000;
            let sock = match &self.way {
                Way::Direct { sock, known } => {
                    if !known.is_empty() && !self.core().is_up() {
                        if again.now() && let Ok(s) = socket(0) { *sock.lock().unwrap() = Arc::new(s); }
                        most = again.left().min(most);
                    }
                    Some(sock.lock().unwrap().clone())
                }
                Way::Relayed { .. } => None,
            };
            let fd = match &self.way { Way::Relayed { fd, .. } => fd.as_raw_fd(), _ => sock.as_ref().unwrap().as_raw_fd() };
            if next > now { wait(&[fd, self.wake.0.as_raw_fd()], (next - now).min(most)); }
            while unsafe { libc::read(self.wake.0.as_raw_fd(), buf.as_mut_ptr().cast(), buf.len()) } > 0 {}
            let mut c = self.core();
            // Not for ever: what is received has to be answered too.
            for _ in 0..256 {
                let (n, from, who) = match &self.way {
                    Way::Direct { .. } => match sock.as_ref().unwrap().recv_from(&mut buf) { Ok((n, a)) => (n, Some(a), 0), Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => break, Err(_) => continue },
                    Way::Relayed { fd, .. } => { let n = unsafe { libc::recv(fd.as_raw_fd(), buf.as_mut_ptr().cast(), buf.len(), 0) }; if n < 1 { break; } (n as usize, None, buf[0]) }
                };
                let at = from.is_none() as usize;
                if c.receive(now_us(), &mut buf[at..n]) && c.newest {
                    // It is where the last packet came from.
                    if let Some(a) = from { *self.peer.lock().unwrap() = Some(a); } else { *self.chosen.lock().unwrap() = Some(who); }
                }
            }
            next = self.drain(&mut c);
            self.planned.store(next, Release);
            std::mem::swap(&mut out, &mut c.events);
            drop(c);
            for e in out.drain(..) { heard(e); }
        }
    }
}

/// macOS asks its user whether we may talk to the local network, and what was opened before the answer can stay blocked:
/// as long as nobody answers, another socket now and then.
struct Again { at: std::time::Instant, wait: u64 }
impl Default for Again { fn default() -> Again { Again { at: std::time::Instant::now(), wait: 3 } } }
impl Again {
    fn now(&mut self) -> bool {
        if self.at.elapsed().as_secs() < self.wait { return false; }
        *self = Again { at: std::time::Instant::now(), wait: (self.wait * 2).min(60) };
        true
    }
    /// Until `now` says yes.
    fn left(&self) -> Us { (self.wait * 1_000_000).saturating_sub(self.at.elapsed().as_micros() as Us) }
}

/// These threads carry the mouse and the pictures.
fn hurry() {
    #[cfg(target_os = "macos")]
    unsafe { libc::pthread_set_qos_class_self_np(libc::qos_class_t::QOS_CLASS_USER_INTERACTIVE, 0); }
}

/// Packets of the small apps of the Mac, sent by Tuxlight itself: macOS asks once for every program that talks to the local network,
/// and there is one for each program of the PC. It cannot read them, and only talks to ports of ours.
pub mod relay {
    use super::*;
    use std::{io::{Read, Write}, os::unix::net::UnixListener};

    /// A pair of sockets, one end of which goes to the relay with the addresses. It stays open here as well: until the relay takes it, macOS
    /// believes that nobody wants it, and shuts it as soon as any program closes a socket of that kind.
    pub(super) fn ask(path: &str, known: &[SocketAddr]) -> std::io::Result<(OwnedFd, OwnedFd, UnixStream)> {
        let line = UnixStream::connect(path)?;
        let mut f = [0; 2];
        if unsafe { libc::socketpair(libc::AF_UNIX, libc::SOCK_DGRAM, 0, f.as_mut_ptr()) } != 0 { return Err(std::io::Error::last_os_error()); }
        let (mine, theirs) = unsafe { (OwnedFd::from_raw_fd(f[0]), OwnedFd::from_raw_fd(f[1])) };
        for x in f { room(x); }
        give(&line, theirs.as_raw_fd())?;
        tell(&line, known)?;
        Ok((mine, theirs, line))
    }
    pub(super) fn tell(mut line: &UnixStream, known: &[SocketAddr]) -> std::io::Result<()> { line.write_all((known.iter().map(|a| a.to_string()).collect::<Vec<_>>().join(" ") + "\n").as_bytes()) }
    fn room(fd: RawFd) { unsafe { libc::fcntl(fd, libc::F_SETFL, libc::O_NONBLOCK); libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC); } for n in [libc::SO_SNDBUF, libc::SO_RCVBUF] { for b in [4 << 20, 1 << 20, 1 << 18] { if set(fd, libc::SOL_SOCKET, n, b) { break; } } } }

    #[repr(C)]
    struct Parcel { head: libc::cmsghdr, fd: RawFd }
    fn message(b: &mut [u8; 1], v: &mut libc::iovec, p: &mut Parcel) -> libc::msghdr {
        *v = libc::iovec { iov_base: b.as_mut_ptr().cast(), iov_len: 1 };
        let mut m: libc::msghdr = unsafe { std::mem::zeroed() };
        (m.msg_iov, m.msg_iovlen, m.msg_control, m.msg_controllen) = (v, 1, (p as *mut Parcel).cast(), size_of::<Parcel>() as _);
        m
    }
    fn give(s: &UnixStream, fd: RawFd) -> std::io::Result<()> {
        unsafe {
            let (mut b, mut v, mut p) = ([1], std::mem::zeroed(), std::mem::zeroed::<Parcel>());
            (p.head.cmsg_len, p.head.cmsg_level, p.head.cmsg_type, p.fd) = (libc::CMSG_LEN(4) as _, libc::SOL_SOCKET, libc::SCM_RIGHTS, fd);
            let m = message(&mut b, &mut v, &mut p);
            if libc::sendmsg(s.as_raw_fd(), &m, 0) == 1 { Ok(()) } else { Err(std::io::Error::last_os_error()) }
        }
    }
    fn take(s: &UnixStream) -> Option<OwnedFd> {
        unsafe {
            let (mut b, mut v, mut p) = ([0], std::mem::zeroed(), std::mem::zeroed::<Parcel>());
            let mut m = message(&mut b, &mut v, &mut p);
            let ok = libc::recvmsg(s.as_raw_fd(), &mut m, 0) == 1 && m.msg_controllen as usize >= libc::CMSG_LEN(4) as usize && p.head.cmsg_type == libc::SCM_RIGHTS;
            ok.then(|| OwnedFd::from_raw_fd(p.fd))
        }
    }

    /// Tuxlight: from now on, at this path.
    pub fn start(path: &str) -> std::io::Result<()> {
        let _ = std::fs::remove_file(path);
        let l = UnixListener::bind(path)?;
        std::thread::Builder::new().name("relay".into()).spawn(move || for s in l.incoming().flatten() { std::thread::spawn(move || serve(s)); })?;
        Ok(())
    }
    pub(super) fn serve(mut line: UnixStream) -> Option<()> {
        hurry();
        let _ = line.set_read_timeout(Some(std::time::Duration::from_secs(5)));
        let fd = take(&line)?;
        let (mut known, mut text) = (vec![], vec![]);
        let (mut sock, mut again, mut answered) = (socket(0).ok()?, Again::default(), false);
        room(fd.as_raw_fd());
        line.set_nonblocking(true).ok()?;
        let mut b = vec![0u8; 2048];
        loop {
            wait(&[sock.as_raw_fd(), fd.as_raw_fd(), line.as_raw_fd()], 5_000_000);
            match line.read(&mut b) {
                Ok(0) => return None,   // the app is gone
                Ok(n) if text.len() < 4096 => text.extend(&b[..n]),
                _ => {}
            }
            // Its addresses, and later perhaps some more.
            if text.ends_with(b"\n") {
                for a in String::from_utf8_lossy(&text).split_whitespace().filter_map(|a| a.parse().ok()).filter(|a: &SocketAddr| (47800..48900).contains(&a.port())).map(wide) { if !known.contains(&a) && known.len() < 24 { known.push(a); } }
                text.clear();
            }
            if !answered && again.now() && let Ok(s) = socket(0) { sock = s; }
            for _ in 0..256 {
                match sock.recv_from(&mut b[1..]) {
                    Ok((n, a)) => if let Some(i) = known.iter().position(|k| *k == a) { answered = true; b[0] = i as u8; unsafe { libc::send(fd.as_raw_fd(), b.as_ptr().cast(), n + 1, 0) }; },
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => break,
                    Err(_) => {}   // an address that nobody listens to
                }
            }
            for _ in 0..256 {
                let n = unsafe { libc::recv(fd.as_raw_fd(), b.as_mut_ptr().cast(), b.len(), 0) };
                if n < 1 { break; }
                let p = &b[1..n as usize];
                if b[0] == ALL { for a in &known { let _ = sock.send_to(p, a); } } else if let Some(a) = known.get(b[0] as usize) { let _ = sock.send_to(p, a); }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{sync::mpsc, time::{Duration, Instant}};

    fn talk(relayed: bool) {
        let (tx, rx) = mpsc::channel();
        let (tx2, rx2) = mpsc::channel();
        let k = keys();
        assert_eq!(from_hex(&to_hex(&k)), Some(k));
        let (pc, port) = Wire::serve(&k, move |e| { let _ = tx.send(e); }).unwrap();
        let path = format!("{}/tl-relay-{}", std::env::temp_dir().display(), std::process::id());
        if relayed { relay::start(&path).unwrap(); }
        let known = vec!["127.0.0.1:47899".parse().unwrap(), SocketAddr::new("127.0.0.1".parse().unwrap(), port)];
        let mac = Wire::call(known, &k, relayed.then_some(path.as_str()), move |e| { let _ = tx2.send(e); }).unwrap();
        let get = |r: &mpsc::Receiver<Event>| r.recv_timeout(Duration::from_secs(5)).unwrap();
        assert_eq!(get(&rx2), Event::Up);
        assert_eq!(get(&rx), Event::Up);
        let big = vec![3u8; 3_000_000];
        pc.show(9, true, &[&big]);
        assert_eq!(get(&rx2), Event::Message { kind: b'V', sid: 9, body: big });
        let mut trips = vec![];
        for i in 0..300u32 {
            let t = Instant::now();
            mac.say(b'K', i, &[b"key"]);
            assert_eq!(get(&rx), Event::Message { kind: b'K', sid: i, body: b"key".to_vec() });
            pc.show(9, false, &[&[1; 3000]]);
            assert!(matches!(get(&rx2), Event::Message { kind: b'V', .. }));
            trips.push(t.elapsed().as_micros());
            std::thread::sleep(Duration::from_millis(2));
        }
        trips.sort();
        println!("relayed {relayed}: there and back med {} µs, p99 {} µs", trips[150], trips[297]);
        mac.close();
        assert_eq!(get(&rx), Event::Goodbye);
        pc.close();
        let _ = std::fs::remove_file(path);
    }
    /// Nobody answers at first.
    #[test]
    fn late() {
        for relayed in [false, true] {
            let k = keys();
            let port = 47890 + relayed as u16;
            let path = format!("{}/tl-late-{}", std::env::temp_dir().display(), std::process::id());
            if relayed { relay::start(&path).unwrap(); }
            let (tx, rx) = mpsc::channel();
            let mac = Wire::call(vec![SocketAddr::new("127.0.0.1".parse().unwrap(), port)], &k, relayed.then_some(path.as_str()), move |e| { let _ = tx.send(e); }).unwrap();
            assert!(rx.recv_timeout(Duration::from_millis(4500)).is_err());
            let pc = Wire::new(Way::Direct { sock: Mutex::new(Arc::new(socket(port).unwrap())), known: vec![] }, &k, false, |_| {}).unwrap();
            assert_eq!(rx.recv_timeout(Duration::from_secs(2)).unwrap(), Event::Up);
            mac.close(); pc.close();
            let _ = std::fs::remove_file(path);
        }
    }
    /// The relay is slow to take the socket, and meanwhile somebody closes another.
    #[test]
    fn on_its_way() {
        let path = format!("{}/tl-way-{}", std::env::temp_dir().display(), std::process::id());
        let door = std::os::unix::net::UnixListener::bind(&path).unwrap();
        let k = keys();
        let (pc, port) = Wire::serve(&k, |_| {}).unwrap();
        let (tx, rx) = mpsc::channel();
        let mac = Wire::call(vec![SocketAddr::from(([127, 0, 0, 1], port))], &k, Some(&path), move |e| { let _ = tx.send(e); }).unwrap();
        drop(UnixStream::pair().unwrap());
        std::thread::sleep(Duration::from_millis(50));
        let line = door.accept().unwrap().0;
        std::thread::spawn(move || relay::serve(line));
        assert_eq!(rx.recv_timeout(Duration::from_secs(5)), Ok(Event::Up));
        mac.close(); pc.close();
        let _ = std::fs::remove_file(path);
    }
    #[test]
    fn direct() { talk(false) }
    #[test]
    fn relayed() { talk(true) }
    /// The Mac goes from one network to another: its packets come from elsewhere all of a sudden. Nobody notices.
    #[test]
    fn elsewhere() {
        let (tx, rx) = mpsc::channel();
        let (tx2, rx2) = mpsc::channel();
        let k = keys();
        let (pc, port) = Wire::serve(&k, move |e| { let _ = tx.send(e); }).unwrap();
        let front = Arc::new(UdpSocket::bind("127.0.0.1:0").unwrap());
        let door = front.local_addr().unwrap();
        // Packets of the Mac leave through `back`, answers come through it; nothing goes through the ones before any more.
        let last = Arc::new(AtomicU64::new(0));
        let open = |front: Arc<UdpSocket>, mac: Arc<Mutex<Option<SocketAddr>>>| {
            let (last, me) = (last.clone(), last.fetch_add(1, Release) + 1);
            let back = Arc::new(UdpSocket::bind("127.0.0.1:0").unwrap());
            back.connect(("127.0.0.1", port)).unwrap();
            let b = back.clone();
            std::thread::spawn(move || { let mut p = [0; 2000]; while let Ok(n) = b.recv(&mut p) { if last.load(Acquire) != me { return; } if let Some(m) = *mac.lock().unwrap() { let _ = front.send_to(&p[..n], m); } } });
            back
        };
        let mac_at = Arc::new(Mutex::new(None));
        let back = Arc::new(Mutex::new(open(front.clone(), mac_at.clone())));
        { let (front, back, mac_at) = (front.clone(), back.clone(), mac_at.clone()); std::thread::spawn(move || { let mut p = [0; 2000]; while let Ok((n, a)) = front.recv_from(&mut p) { *mac_at.lock().unwrap() = Some(a); let _ = back.lock().unwrap().send(&p[..n]); } }); }
        let mac = Wire::call(vec![door], &k, None, move |e| { let _ = tx2.send(e); }).unwrap();
        let get = |r: &mpsc::Receiver<Event>| r.recv_timeout(Duration::from_secs(5)).unwrap();
        assert_eq!((get(&rx2), get(&rx)), (Event::Up, Event::Up));
        for round in 0..4u32 {
            let from = pc.peer();
            for i in 0..50 { mac.say(b'K', i, &[b"key"]); assert_eq!(get(&rx), Event::Message { kind: b'K', sid: i, body: b"key".to_vec() }); pc.show(9, false, &[&[1; 30000]]); assert!(matches!(get(&rx2), Event::Message { kind: b'V', .. })); }
            *back.lock().unwrap() = open(front.clone(), mac_at.clone());
            // Even when it is the PC that has something to say first: the Mac is heard within a second.
            let t = Instant::now();
            pc.show(9, false, &[&[2; 30000]]);
            assert!(matches!(get(&rx2), Event::Message { kind: b'V', .. }));
            println!("elsewhere {round}: {} ms, the PC speaks first; {from:?} -> {:?}", t.elapsed().as_millis(), pc.peer());
            assert_ne!(from, pc.peer());
        }
        mac.close();
        pc.close();
    }
}
