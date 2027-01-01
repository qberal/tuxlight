//! Copies to the Mac give way to keys and pictures, as those to the PC do there (mac/Copies.swift): net/src/slow.rs says how much may leave.

use std::{fs, io::{self, Write}, net::IpAddr, os::fd::{AsRawFd, FromRawFd, OwnedFd}, path::PathBuf, thread::sleep, time::Duration};
use tuxlight_net::{now_us, slow::{Queue, Slow}};

fn place() -> PathBuf { PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR").unwrap_or("/tmp".into())).join("tuxlight.queue") }
/// The Mac sees a queue while somebody works, and says it each second: "ms that wait, ms the way takes without it, 1 if pictures move". "0 0 0" when it connects,
/// nothing if copies are not to give way. The copies are other processes.
pub fn told(p: &[u8]) { let _ = if p.is_empty() { fs::remove_file(place()) } else { fs::write(place(), p) }; }
/// None: no Mac wants it, or it is an older one.
fn queue(now: u64) -> Option<Option<Queue>> {
    let (t, age) = (fs::read_to_string(place()).ok()?, fs::metadata(place()).ok()?.modified().ok()?.elapsed().ok()?);
    let n: Vec<f64> = t.split(' ').map(str::parse).collect::<Result<_, _>>().ok()?;
    let (&[late, way, moves], at) = (n.as_slice(), now.saturating_sub(age.as_micros() as u64) / 100_000) else { return None };   // the same number until it is said again
    Some((way > 0. && age.as_millis() < 2500).then_some((late, way, at, moves > 0.)))
}

/// What is written to it goes through the SSH connection that started us, as slowly as it has to.
pub struct Gentle<W> { to: W, slow: Slow, line: Option<Line>, queue: Option<Option<Queue>>, looked: u64, sent: u64, arrived: u64 }   // `arrived`: on that connection before us
impl<W: Write> Gentle<W> {
    pub fn new(to: W) -> Self { let line = Line::ours(); let arrived = line.as_ref().and_then(Line::ask).map_or(0, |a| a.arrived); Gentle { to, slow: Slow::default(), line, queue: None, looked: 0, sent: 0, arrived } }
    fn next(&mut self, wish: usize) -> usize {
        loop {
            let now = now_us();
            if now - self.looked > 200_000 { (self.looked, self.queue) = (now, queue(now)); }
            let (Some(queue), Some(Said { arrived, waits, way })) = (self.queue, self.line.as_ref().and_then(Line::ask)) else { self.sent += wish as u64; return wish };
            // It ends before the Mac (ProxyJump): what has arrived there says nothing.
            if queue.is_some_and(|q| q.1 * 1000. > way * 2. + 10e3) { self.sent += wish as u64; return wish; }
            // sshd keeps some of it too. Others may use the same connection: what the kernel still has is never less.
            let away = self.sent.saturating_sub(arrived - self.arrived).max(waits);
            self.arrived = arrived - (self.sent.max(away) - away);
            let n = self.slow.next(now, way < 10e3, Some(away), queue, wish);
            if n > 0 { self.sent += n as u64; return n; }
            sleep(Duration::from_millis(2));
        }
    }
}
impl<W: Write> Write for Gentle<W> {
    fn write(&mut self, b: &[u8]) -> io::Result<usize> {
        let n = if b.len() < 4096 { self.sent += b.len() as u64; b.len() } else { self.next(b.len()) };   // small ones never wait
        self.to.write_all(&b[..n])?;
        Ok(n)
    }
    fn flush(&mut self) -> io::Result<()> { self.to.flush() }
}

/// That connection, and where the kernel tells about it, as ss does (sock_diag(7)).
struct Line { asks: OwnedFd, question: Vec<u8> }
impl Line {
    fn ours() -> Option<Line> {
        let t = std::env::var("SSH_CONNECTION").ok()?;
        let mut f = t.split(' ');
        let (mac, its, pc, ours): (IpAddr, u16, IpAddr, u16) = (f.next()?.parse().ok()?, f.next()?.parse().ok()?, f.next()?.parse().ok()?, f.next()?.parse().ok()?);
        let bytes = |a: IpAddr| match a { IpAddr::V4(a) => [&a.octets()[..], &[0; 12]].concat(), IpAddr::V6(a) => a.octets().to_vec() };
        // nlmsghdr: SOCK_DIAG_BY_FAMILY; inet_diag_req_v2: TCP, with tcp_info, in any state.
        let mut q = [&72u32.to_ne_bytes()[..], &20u16.to_ne_bytes(), &1u16.to_ne_bytes(), &[0; 8], &[if pc.is_ipv4() { libc::AF_INET } else { libc::AF_INET6 } as u8, 6, 2, 0], &[255; 4]].concat();
        q.extend([&ours.to_be_bytes()[..], &its.to_be_bytes(), &bytes(pc), &bytes(mac), &[0; 4], &[255; 8]].concat());
        let s = unsafe { libc::socket(libc::AF_NETLINK, libc::SOCK_DGRAM | libc::SOCK_CLOEXEC, libc::NETLINK_SOCK_DIAG) };
        (s >= 0).then(|| Line { asks: unsafe { OwnedFd::from_raw_fd(s) }, question: q })
    }
    fn ask(&self) -> Option<Said> {
        let (s, mut b) = (self.asks.as_raw_fd(), [0u8; 1024]);
        if unsafe { libc::send(s, self.question.as_ptr().cast(), self.question.len(), 0) } < 0 { return None; }
        let n = unsafe { libc::recv(s, b.as_mut_ptr().cast(), b.len(), libc::MSG_DONTWAIT) };
        let b = b.get(..n.max(0) as usize)?;
        let (four, eight) = (|at: usize| Some(u32::from_ne_bytes(b.get(at..at + 4)?.try_into().ok()?)), |at: usize| Some(u64::from_ne_bytes(b.get(at..at + 8)?.try_into().ok()?)));
        if four(4)? & 0xffff != 20 || b.get(17) == Some(&10) { return None; }   // there is none (a proxy), or only the one that listens
        let mut at = 88;
        while four(at)? >> 16 != 2 { at += (four(at)? as usize & 0xffff).max(4).next_multiple_of(4); }
        let i = at + 4;   // tcp_info: tcpi_bytes_acked, tcpi_min_rtt; idiag_wqueue
        Some(Said { arrived: eight(i + 120)?, way: four(i + 148)? as f64, waits: four(76)? as u64 })
    }
}
/// Bytes that have arrived at the other end since it was opened, those the kernel still has; the shortest way there and back, in us.
struct Said { arrived: u64, waits: u64, way: f64 }

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn said() {
        let d = std::env::temp_dir().join(format!("tuxlight-slow-{}", std::process::id()));
        fs::create_dir_all(&d).unwrap();
        unsafe { std::env::set_var("XDG_RUNTIME_DIR", &d) };
        let now = now_us();
        assert!(queue(now).is_none(), "an older Mac says nothing: nothing changes");
        told(b"0 0 0");
        assert_eq!(queue(now), Some(None));
        told(b"120 51 1");
        let q = queue(now).unwrap().unwrap();
        assert_eq!((q.0, q.1, q.3), (120., 51., true));
        told(b"what");
        assert!(queue(now).is_none());
        told(b"");
        assert!(queue(now).is_none(), "the setting is off");
        fs::remove_dir_all(&d).unwrap();
    }
}
