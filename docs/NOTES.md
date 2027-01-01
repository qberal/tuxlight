# Notes for whoever changes something

What the README does not say: how it is put together, and what cost hours to find out. Sources: Mutter and GNOME Shell 46.2, PipeWire 1.0.5, FFmpeg 6.1, Intel's iHD driver, macOS 27.

## Pieces

- `net/`: the UDP transport, in Rust, built into both programs. `core`: one end, without socket nor clock. `pace`: how fast to send. `wire`: the sockets, and the relay for the small apps. `sim`: invented networks, for the tests.
- `linux/`: one Rust program, `tuxlight`. SSH starts `tuxlight host`; `receive`, `send`, `share`, `launchers`, `extension` and `load` serve files and the installation.
  - `proto`: the protocol, described at the top of the file. `host`: the session, the mouse, the keyboard.
  - `capture`, `gpu`, `cursor`: each window (Mutter's ScreenCast, PipeWire) encoded in HEVC 4:4:4 on the GPU.
  - `screen`: the Retina screen, in a process of its own (`tuxlight screen`) that outlives cuts. `desktop` and it take turns: one virtual screen at a time.
  - `clipboard`: through the RemoteDesktop session of Mutter, without the extension. `desktop`: the virtual screen of the desktop mode.
  - `drag`: drops from the Mac. An invisible window of a real Wayland client, slipped under the pointer, starts a real drag.
  - `open`: "open on the Mac". `files`: what goes from one machine to the other.
  - `share`: an NFS 3 server for the home folder, on a private socket that SSH carries and that the `mount_nfs` of macOS mounts without special rights. `mic`: virtual microphone. `notify`: notifications read on the bus.
  - `reader`: menus and dialogs through AT-SPI. `sound`: virtual speaker. `apps`: icons and launchers.
- `linux/tuxlight@qberal.github.io`: the GNOME extension, in JavaScript because GNOME takes nothing else. It lists, activates, closes, resizes and photographs windows; it stops their animations and puts their buttons on the left during a connection.
- `mac/*.swift`: `Controller` (messages, keyboard, menu bar), `Launcher`, `View` (picture, mouse, files: the common base), `Mirror` (a window), `Veil` (what it says without a picture), `Desktop`, `Modes` (the three modes, the icons of the hybrid one), `Drags` (both ways, copies), `Openers` (where files open), `Clipboard`, `Files`, `Microphone`, `Notes` (notifications), `Menus`, `Dialogs`, `Sound`, `Bundles` (an app per program), `Art` (penguin and icons), `Link` (SSH and UDP).

## The network

SSH makes the connection and gives each end an address and two new keys (AES-256-GCM, one per direction). The Mac calls the PC over UDP, and as soon as packets go both ways everything moves there. SSH stays beside it: when UDP says nothing for 5 s (3.5 s if SSH is dead as well) the session goes on through SSH, and back to UDP as soon as that works.

- **Pictures** are cut into packets of 1,200 bytes with repair packets (Reed-Solomon) according to the losses measured. A loss is repaired without waiting for a round trip; otherwise only the missing piece is sent again. A picture only waits for those it depends on.
- **Keys and mouse** always go first, are never held back, and are repeated on their own when the PC is far.
- **Sound and microphone**: Opus, 10 ms at a time, the packet before repeated when the network loses some. The reserve of the Mac follows the worst delay of the last 20 s.
- **Dragged and pasted files** go through the shared SSH connection, and give way to keys and pictures: while somebody works and the line has a queue, whoever sends them (`Copies`, `linux/src/slow.rs`) has no more on its way than the line takes in one round trip (`net/src/slow.rs`), but never less than 0.6 of the speed before. Each five seconds it tries with more: if more arrives and nothing waits longer, the queue is not ours, or the speed was that of a slow disk. Too little arrives, or the queue stays: then somebody else may take what it leaves (the mounted folder, a download), and no key gains anything. Five seconds like any other copy tell: if 1.7 times as much arrives, it stays one for a minute, otherwise it does not ask again for a minute. Our own pictures fill the queue too: the Mac says whether they move though nobody types, and then that takes four times as long. A queue that is there before the first byte is somebody else's too: then the first five seconds. What has not arrived yet, the system says: on the Mac the send buffer of the ssh that holds the connection (`proc_pidfdinfo`, as lsof), on the PC `tcpi_bytes_acked` (`sock_diag`, as ss). ssh keeps up to 2 MB itself: while its socket is full nobody can tell, and nothing more leaves. A copy alone soon leaves it room; if it stays full, another copy fills it, and for a minute this one is like any other.
- The queue is the shortest round trip of a whole second (`State.waiting`); the smoothed one is always late on a radio that trembles. Each second the Mac says it to the copies of its apps (`Signal.giveWay`) and to the PC (message `g`: ms that wait, ms the way takes, 1 if pictures move; kept for 2.5 s in `tuxlight.queue`). A round trip does not tell which way the queue is: copies both ways give way, by 40 % at most. `defaults write io.github.qberal.tuxlight copies -bool false`: never, on both sides.
- Tried instead: a connection of their own in the background class of macOS (`SO_TRAFFIC_CLASS`). As good for the keys, but half the speed on 4G and far lines, a fifth or less on a radio that trembles, and a login more.
- **Large things** (copied pictures, icons, previews) take the room that is left.
- **Rate**: measured on what arrives, as BBR does. A lost or a late packet says nothing, a radio makes some all the time. A queue that stays although less is sent is not ours (`Pace::calm`): without that the rate fell to nothing on a network that trembles.
- **Probes** (`Pace::probing`): coarser pictures do not fill the line, so what is measured on them stays low. As long as finer pictures are wished for, one round trip is filled up to twice the known rate; after a failure, 4 to 60 s of patience.
- **Quality** (`capture::Fine`): the quality step of FFmpeg is changed before each picture, in its private fields (`gpu::quality`, found by their values; a fixed quality otherwise). 9 steps are half the bytes, without a key picture nor a new encoder. Very slow networks get the picture at half its size, in a corner of the same encoder. Do not use regions of interest: with a fixed quality Intel's driver does not write them in the stream and the Mac decodes garbage.
- macOS asks once per app for the local network: the packets of the small apps go through Tuxlight itself (`relay`).
- `defaults write io.github.qberal.tuxlight udp -bool false`: SSH alone.

**The radio of the Mac.** Every 524 ms it can go deaf for 93 ms: AirDrop, Universal Control or an iPhone nearby make it change channel (AWDL). No protocol can help, the picture just catches up at once. `tests/wifi.c` measures it. Remedies: the access point on channel 44, where AWDL lives, or no Universal Control while working.

## Mutter and GNOME

- Never ask for the cursor (`cursor-mode` 2) on `RecordArea`: Mutter 46.2 swaps two arguments and gnome-shell crashes, which closes the whole session. `RecordWindow` is fine.
- Mutter 46.2 crashes, and the session with it, if a virtual screen changes size or goes away while it is being filmed. The three rules are at the top of `desktop.rs`: another size is another capture, one at a time (a lock between processes, `Turn`), never a layout change during a removal. `tests/crashes.sh` tries hard.
- Mutter 46 gives at most 60 pictures/s per window, and a mere move of the cursor counts as one: the cursor has its own stream (`capture::Use::Cursor`). Asking for both together costs 14 ms per key.
- A window is filmed at the density of the screen it is on. At scale 2, the pointer coordinates of a filmed Wayland window are multiplied by the scale, those of an X11 window are not (`Host::pointer_scale`).
- A capture is never larger than the screen of the PC, shadow included. For a large window, `Resize` maximizes it (no shadow) in a work area reduced to the wanted size. Two large windows of different sizes therefore share that area.
- Mutter sometimes films a window just before its new content, then nothing more: `_refilm` asks for another picture after each change of size.
- Mutter closes a stream when its PipeWire reader disconnects: one reader per stream, from beginning to end.
- `allows_resize()` says no for a maximized window: use `resizeable`.
- The minimize animation leaves the picture of the window where the icon is: `Preview` puts it back before the photo.
- Virtual screen: ask for a fixed refresh rate. Out of a range, GNOME takes 60.
- An `Arc<Stream>` kept somewhere keeps its virtual screen: `Host::place` is a `Weak`.
- `DisableClipboard` has no way back ("Already enabled" afterwards): keep the clipboard of the session and ignore what goes by when it is off.
- GNOME reads the code of an extension file only once: `load` copies each version into a new folder (`~/.local/share/tuxlight`).
- DING (the desktop icons of Ubuntu) replaces `global.get_window_actors` to hide its window.
- Locked PC: GNOME stops every capture. The host waits, the Mac opens the windows again afterwards.
- `BecomeMonitor`: filter by `destination`, GNOME passes notifications on to itself.
- Opening files: GNOME reads `~/.config/<desktop>-mimeapps.list` before `mimeapps.list`. Only the first is written, and it only exists during a connection; the user's own choices are never touched. If it stays after a crash, `tuxlight open` finds nobody and starts the usual program.
- Each filmed window takes 27 open files in PipeWire and 23 in the host, whose limit is 1024 at first. Beyond that PipeWire gives an invalid descriptor and gnome-shell crashes (`pw_mempool_import`, 1.0.5). The host raises both limits when it starts (`many_files`).
- GNOME and the host are kept out of the swap (`stay_in_memory`, until the next restart): on a PC short of memory a click could otherwise take seconds.
- During the desktop mode or with Retina sharpness the PC's own screen is off: anything else that films it (Sunshine, for instance) has no picture any more.
- Mutter leaves the pointer in the picture of the desktop when nothing moves around. The Mac shows the PC's cursor at the same place, and sends it to an edge when the mouse leaves.

## Programs of the PC

- A program back from the tray may forget to say its size (Teams): GNOME then gives it an empty frame. The extension lists it anyway and gives it its size back (`_heal`).
- Title bars drawn by Qt (VLC, OBS) are replaced by ours. A program that draws its own bar with buttons on the right (Obsidian) keeps it, without its buttons, under a Mac bar. Nothing changes in the programs themselves.
- A Qt 5 program under Wayland (VLC) crashes when a screen disappears, so when the virtual screen changes. That is a defect of Qt.
- GTK 4 does not say the text of its menus (the Mac reads it in the picture with Vision) and only announces its built-in questions through `ChildrenChanged`.
- Edge and GTK enlarge their window before drawing in it: the new part is transparent, hence black in the video. `Mirror.unfinished` puts these pictures aside.
- A native PipeWire player only tells its process through its connection (`pipewire.sec.pid`), not through its stream.
- Scrolling: the Mac sends pixels, the host converts by toolkit (Chromium 12, GTK 3 7, GTK 4 2.5).

## Drag and drop

- A drop needs the pointer of the PC on the invisible window until it has started: nothing else may move it ("the mouse has left" is ignored), and if it has not started after 0.5 s it begins again from where the mouse is.
- At the start of a drag GNOME itself announces "no type, no action, no type": that is not the program refusing. A program coming out of the swap can take seconds to answer; as long as it said nothing we wait 4 s, and 1.6 s if it said no. A yes must hold for 100 ms: a browser gives it before its page does.
- A program only says it wants something after the pointer moved; the host moves it by one pixel meanwhile. File managers are only offered "move" for what was just sent, otherwise a copy stays behind.
- From the PC to a Mac app: the small apps do not have the right to network volumes, so macOS silently removes the address of a file of the mounted folder from a drag. The file is fetched (`Fetch`) or promised (`Promise`). Offer `.copy` only: with `.link` the Finder makes an alias.
- Reading a file the user drops is only allowed to the app itself: a `tar` it starts brings up a permission question and blocks. Hence `Archive`.
- An app started from the terminal has the rights of the terminal and hides these two defects: try with the installed app and the real mouse.

## GPU

- `vaGetImage` on an imported surface: Intel's driver ignores the rectangle and corrupts memory. Transparency is read through OpenGL.
- The "fast" pipeline of the colour conversion (VPP) is 8 times slower on the GPU this was written on. Above 2.2 Mpx the picture goes 4:2:0 (`gpu::FULL_COLOUR`), which nobody sees at that density and is twice as fast.
- Changing encoder costs 40 to 140 ms. While an edge is dragged the picture is encoded in a frame one and a half times larger (`Coder`), prepared in another thread, then to size. The coded size changes without the window changing.

## macOS

- `NSMenu.popUp` and `runModal` must not start from a `DispatchQueue.main` block, the queue stays blocked. Use `RunLoop.main.perform`.
- macOS 27 hides the pictures of menus without `preferredImageVisibility = .visible`.
- AppKit puts the traffic lights back when it likes: `Mirror.barMoved` adjusts them.
- The lights only depend on the picture for their place: once found in a window they never leave. The PC never sees the mouse in their corner, or the Linux buttons light up below. The kind of bar of each program is remembered (`Bars`). `Mirror.besideLights` makes that area a Mac title bar, since the Linux buttons still answer clicks under the cover.
- Size: the Mac window follows the hand and the picture catches up (70 to 100 ms with Edge). Meanwhile its last column and row are extended (`Mirror.paint`). Three sizes at most on their way, or the program falls behind.
- Refused size: GNOME says it passed it on (`Resized`); without a picture of that size soon after, the window goes back to the program's own, which becomes its minimum.
- The name of a file can lie (`invoice.command` with a PDF inside): the Mac chooses the app by the type and never lets macOS decide alone (`Kind.app`).
- An empty `T` from the Mac means "I copied something that I keep": without it, copying the same thing again on the PC would not leave.
- The mounted folder: the kernel of the Mac asks questions as root; always answer the same owner, otherwise every extended attribute is refused. sshfs over fuse-t loses accented names and misses deletions.
- `rm -rf` on a folder that contains a mount would erase the files of the PC: always `rm -x`, and `rmdir` for the mount point.
- An SSH key kept in the Secure Enclave may refuse to sign while the Mac is locked: `Files` tries again less and less often.
- Signed locally, the app may be asked for the microphone again after an update.
- Do not start a second copy without `--channel`: both would fight for the same connection.
