//! Drops of the Mac on a window of the PC, as the real thing: the app under the pointer sees something dragged over it, says
//! whether it wants it, and gets it at that place. Wayland only lets a program start a drag when the mouse is pressed on one
//! of its windows. So: a window nobody sees comes under the pointer (the extension puts it there), the host presses the button,
//! the drag starts, and that window lets the pointer through to what is below.

use crate::log;
use std::{
    fs::File,
    io::{Seek, Write},
    os::fd::{AsFd, AsRawFd, FromRawFd},
    sync::{Arc, atomic::{AtomicBool, Ordering::Relaxed}, mpsc::Sender},
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use wayland_client::{
    Connection, Dispatch, EventQueue, QueueHandle, WEnum, delegate_noop,
    protocol::{wl_buffer, wl_compositor, wl_data_device, wl_data_device_manager::{self, DndAction}, wl_data_offer, wl_data_source, wl_pointer, wl_region, wl_registry, wl_seat, wl_shm, wl_shm_pool, wl_surface},
};
use wayland_protocols::xdg::shell::client::{xdg_surface, xdg_toplevel, xdg_wm_base};

/// Known to the extension, which keeps it out of the list.
const APP: &str = "io.github.qberal.Tuxlight.Drag";
const SIDE: i32 = 48;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Said {
    /// The pointer is on our window: press.
    Under,
    Started,
    /// The app below said something: until then, « not wanted » only comes from GNOME.
    Answered,
    /// The app below wants it, or not.
    Wanted(bool),
    /// The app has it. false: nobody wanted it.
    Over(bool),
}

#[derive(Clone)]
pub struct Load { pub uris: String, pub text: String, pub way: Way }
#[derive(Clone, Copy)]
pub enum Way { Copy, Move, Either }

struct Drag {
    load: Arc<Load>,
    said: Sender<Said>,
    compositor: Option<wl_compositor::WlCompositor>,
    shm: Option<wl_shm::WlShm>,
    base: Option<xdg_wm_base::XdgWmBase>,
    seat: Option<wl_seat::WlSeat>,
    manager: Option<wl_data_device_manager::WlDataDeviceManager>,
    device: Option<wl_data_device::WlDataDevice>,
    surface: Option<wl_surface::WlSurface>,
    source: Option<wl_data_source::WlDataSource>,
    blank: Option<wl_buffer::WlBuffer>,
    drawn: bool,
    /// How often a type and an action were announced.
    said_of: (u32, u32),
    answered: bool,
    wanted: Option<bool>,
    over: bool,
}

/// Dropped: the drag goes on, until the app has read what it got.
pub struct Handle(Arc<AtomicBool>, JoinHandle<()>);
impl Handle {
    /// Nothing is offered any more once this returns.
    pub fn stop(self) { self.0.store(true, Relaxed); let _ = self.1.join(); }
}

pub fn start(display: &str, load: Load, said: Sender<Said>) -> Result<Handle, Box<dyn std::error::Error>> {
    let path = std::path::Path::new(&std::env::var("XDG_RUNTIME_DIR")?).join(display);
    let c = Connection::from_socket(std::os::unix::net::UnixStream::connect(path)?)?;
    let mut queue = c.new_event_queue();
    let q = queue.handle();
    c.display().get_registry(&q, ());
    let mut d = Drag { load: Arc::new(load), said, compositor: None, shm: None, base: None, seat: None, manager: None, device: None, surface: None, source: None, blank: None, drawn: false, said_of: (0, 0), answered: false, wanted: None, over: false };
    queue.roundtrip(&mut d)?;
    let (Some(compositor), Some(base), Some(seat), Some(manager)) = (&d.compositor, &d.base, &d.seat, &d.manager) else { return Err("this GNOME lacks something for drags".into()) };
    seat.get_pointer(&q, ());
    let surface = compositor.create_surface(&q, ());
    let top = base.get_xdg_surface(&surface, &q, ()).get_toplevel(&q, ());
    top.set_app_id(APP.into());
    top.set_title(APP.into());
    surface.commit();
    d.device = Some(manager.get_data_device(seat, &q, ()));
    d.surface = Some(surface);
    let stop = Arc::new(AtomicBool::new(false));
    let t = thread::Builder::new().name("drag".into()).spawn({ let stop = stop.clone(); move || {
        if let Err(e) = turn(&c, &mut queue, &mut d, &stop) { log!("drag: {e}"); }
        if !d.over {
            if let Some(s) = &d.source { s.destroy(); }
            let _ = queue.roundtrip(&mut d);
            let _ = d.said.send(Said::Over(false));
        }
    } })?;
    Ok(Handle(stop, t))
}

fn turn(c: &Connection, queue: &mut EventQueue<Drag>, d: &mut Drag, stop: &AtomicBool) -> Result<(), Box<dyn std::error::Error>> {
    let end = Instant::now() + Duration::from_secs(600);   // some apps never say that they are done
    while !d.over && !stop.load(Relaxed) && Instant::now() < end {
        queue.dispatch_pending(d)?;
        c.flush()?;
        let Some(g) = queue.prepare_read() else { continue };
        let mut p = libc::pollfd { fd: g.connection_fd().as_raw_fd(), events: libc::POLLIN, revents: 0 };
        if unsafe { libc::poll(&mut p, 1, 15) } > 0 { g.read()?; }
    }
    Ok(())
}

impl Drag {
    fn draw(&mut self, q: &QueueHandle<Drag>) -> Option<()> {
        let (shm, surface) = (self.shm.as_ref()?, self.surface.as_ref()?);
        let fd = unsafe { libc::memfd_create(c"drag".as_ptr(), libc::MFD_CLOEXEC) };
        if fd < 0 { return None; }
        let mut f = unsafe { File::from_raw_fd(fd) };
        let size = SIDE * SIDE * 4;
        f.write_all(&vec![0; size as usize]).ok()?;   // nothing to see
        f.rewind().ok()?;
        let pool = shm.create_pool(f.as_fd(), size, q, ());
        let b = pool.create_buffer(0, SIDE, SIDE, SIDE * 4, wl_shm::Format::Argb8888, q, ());
        surface.attach(Some(&b), 0, 0);
        self.blank = Some(b);
        surface.damage_buffer(0, 0, SIDE, SIDE);
        surface.commit();
        self.drawn = true;
        Some(())
    }

    fn begin(&mut self, serial: u32, q: &QueueHandle<Drag>) -> Option<()> {
        let (manager, device, surface) = (self.manager.as_ref()?, self.device.as_ref()?, self.surface.as_ref()?);
        if self.source.is_some() { return None; }
        let s = manager.create_data_source(q, ());
        if !self.load.uris.is_empty() { s.offer("text/uri-list".into()); }
        if !self.load.text.is_empty() { for m in ["text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "STRING", "TEXT"] { s.offer(m.into()); } }
        s.set_actions(match self.load.way { Way::Copy => DndAction::Copy, Way::Move => DndAction::Move, Way::Either => DndAction::Copy | DndAction::Move });
        // Without a picture under the pointer, GNOME complains in its journal at every drop.
        let icon = self.compositor.as_ref()?.create_surface(q, ());
        device.start_drag(Some(&s), surface, Some(&icon), serial);
        icon.attach(self.blank.as_ref(), 0, 0);
        icon.commit();
        // The pointer goes through from now on.
        let none = self.compositor.as_ref()?.create_region(q, ());
        surface.set_input_region(Some(&none));
        surface.commit();
        self.source = Some(s);
        let _ = self.said.send(Said::Started);
        Some(())
    }
}

impl Dispatch<wl_registry::WlRegistry, ()> for Drag {
    fn event(d: &mut Self, r: &wl_registry::WlRegistry, e: wl_registry::Event, _: &(), _: &Connection, q: &QueueHandle<Self>) {
        let wl_registry::Event::Global { name, interface, version } = e else { return };
        match interface.as_str() {
            "wl_compositor" => d.compositor = Some(r.bind(name, version.min(4), q, ())),
            "wl_shm" => d.shm = Some(r.bind(name, 1, q, ())),
            "xdg_wm_base" => d.base = Some(r.bind(name, 1, q, ())),
            "wl_seat" if d.seat.is_none() => d.seat = Some(r.bind(name, version.min(5), q, ())),
            "wl_data_device_manager" => d.manager = Some(r.bind(name, version.min(3), q, ())),
            _ => {}
        }
    }
}
impl Dispatch<xdg_wm_base::XdgWmBase, ()> for Drag {
    fn event(_: &mut Self, b: &xdg_wm_base::XdgWmBase, e: xdg_wm_base::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) { if let xdg_wm_base::Event::Ping { serial } = e { b.pong(serial); } }
}
impl Dispatch<xdg_surface::XdgSurface, ()> for Drag {
    fn event(d: &mut Self, s: &xdg_surface::XdgSurface, e: xdg_surface::Event, _: &(), _: &Connection, q: &QueueHandle<Self>) {
        let xdg_surface::Event::Configure { serial } = e else { return };
        s.ack_configure(serial);
        if !d.drawn { d.draw(q); }
    }
}
impl Dispatch<wl_pointer::WlPointer, ()> for Drag {
    fn event(d: &mut Self, _: &wl_pointer::WlPointer, e: wl_pointer::Event, _: &(), _: &Connection, q: &QueueHandle<Self>) {
        match e {
            wl_pointer::Event::Enter { .. } if d.source.is_none() => { let _ = d.said.send(Said::Under); }
            wl_pointer::Event::Button { serial, state: WEnum::Value(wl_pointer::ButtonState::Pressed), .. } => { d.begin(serial, q); }
            _ => {}
        }
    }
}
impl Dispatch<wl_data_source::WlDataSource, ()> for Drag {
    fn event(d: &mut Self, _: &wl_data_source::WlDataSource, e: wl_data_source::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        use wl_data_source::Event::*;
        // GNOME begins with « no type, no action, no type » of its own, even when the app stands still.
        match e { Target { .. } => d.said_of.0 += 1, Action { .. } => d.said_of.1 += 1, _ => {} }
        if !d.answered && (d.said_of.0 > 2 || d.said_of.1 > 1) { d.answered = true; let _ = d.said.send(Said::Answered); }
        // Apps say it by the type they take, or by what they would do with it.
        let mut wanted = |on: bool| if d.wanted != Some(on) { d.wanted = Some(on); let _ = d.said.send(Said::Wanted(on)); };
        match e {
            Send { mime_type, fd } => {
                let (load, mut f) = (d.load.clone(), File::from(fd));
                thread::spawn(move || { let _ = f.write_all(if mime_type == "text/uri-list" { load.uris.as_bytes() } else { load.text.as_bytes() }); });
            }
            Action { dnd_action } => wanted(!matches!(dnd_action, WEnum::Value(a) if a.is_empty())),
            Target { mime_type: None } => wanted(false),
            DndFinished => { d.over = true; let _ = d.said.send(Said::Over(true)); }
            Cancelled => { d.over = true; let _ = d.said.send(Said::Over(false)); }
            _ => {}
        }
    }
}
impl Dispatch<wl_data_device::WlDataDevice, ()> for Drag {
    fn event(_: &mut Self, _: &wl_data_device::WlDataDevice, _: wl_data_device::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {}
    wayland_client::event_created_child!(Drag, wl_data_device::WlDataDevice, [wl_data_device::EVT_DATA_OFFER_OPCODE => (wl_data_offer::WlDataOffer, ())]);
}
delegate_noop!(Drag: wl_compositor::WlCompositor);
delegate_noop!(Drag: wl_data_device_manager::WlDataDeviceManager);
delegate_noop!(Drag: wl_region::WlRegion);
delegate_noop!(Drag: wl_shm_pool::WlShmPool);
delegate_noop!(Drag: ignore wl_shm::WlShm);
delegate_noop!(Drag: ignore wl_seat::WlSeat);
delegate_noop!(Drag: ignore wl_surface::WlSurface);
delegate_noop!(Drag: ignore wl_buffer::WlBuffer);
delegate_noop!(Drag: ignore wl_data_offer::WlDataOffer);
delegate_noop!(Drag: ignore xdg_toplevel::XdgToplevel);
