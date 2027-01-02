# Tuxlight

**Your Linux PC, melted into your Mac.** Every window of the PC is a real Mac window, every program has its icon in the Dock, and files, clipboard, sound, notifications and drag and drop go both ways. The PC can stay in a corner, in another room or in another country.

![Three GNOME windows of a Linux PC as Mac windows](docs/tuxlight.png)

Tux is the penguin of Linux, and the light runs in the family: Moonlight, and [Frostlight](https://github.com/bgub/frostlight), which shows Mac windows on Wayland. This is the other way round.

It is not remote desktop software: there is no picture of a desktop to look at (unless you want one). It is closer to Parallels' Coherence mode, for a real PC over the network, on GNOME Wayland.

## What it does

- **Windows**: title bar, traffic lights, shadow, full screen, tiling: all macOS. The buttons GNOME would draw are hidden while a Mac is there.
- **Menus and dialogs**: read through the accessibility interface of Linux and shown as Mac menus and sheets. What a program does not describe is shown as its own picture. What GNOME programs hide behind their ☰ button and in their list of shortcuts is in the menu bar of the Mac, each command where Apple’s guidelines want it.
- **Dock and launcher**: ⌃⌥L opens a launcher with the open windows and all the programs of the PC. Each program has its own small Mac app, with a penguin on its icon. Spotlight only sees those you choose.
- **Actions in Spotlight** (macOS 26 or later), Shortcuts and Siri: “Open Linux App”, “Go to Linux Window”, “Open Linux File”, which finds any file of the PC by its name, “Open Mac File on Linux” and “Change Linux Mode”. Type the action, then a few letters of what you want. They need a build signed with an Apple certificate, see below.
- **Files**: the home folder of the PC is in the Finder. A PDF opened on the PC opens in Preview, and saving it saves it on the PC. You choose per type and per program.
- **Drag and drop**, both ways, between Mac apps, Linux apps and the Finder.
- **Clipboard**: text, formatting, pictures and files. What a password manager marks as secret stays where it is.
- **Sound** of the PC on the Mac, program by program, and the **microphone** of the Mac for the PC, open only while something records.
- **Notifications** of the PC in the Notification Center.
- **Passwords** the PC asks for appear in a Mac dialog, and can be kept in the keychain behind Touch ID.
- **Mac shortcuts**: ⌘C, ⌘←, ⌥⌫ and the others do what they do on a Mac. Scrolling follows the trackpad.
- **Three modes**: windows; the whole desktop in one window or in full screen, on a virtual screen of exactly that size; or both, the desktop with its programs in the Dock.
- **Cuts** close nothing. The windows keep their last picture and go on when the network is back, even if it is another one.

## How fast

SSH only introduces the two machines. Then everything goes over an encrypted UDP transport of its own: repair packets instead of round trips, a rate that is measured, pictures that get coarser rather than late, and sharp again when nothing moves.

| Network | Key to picture | Scrolling | Age of a picture while scrolling |
|---|---|---|---|
| Home Wi-Fi | 41 ms | 47 pictures/s | 27 ms |
| Busy Wi-Fi, losses | 50 ms | 44 pictures/s | 32 ms |
| Server 30 ms away | 74 ms | 43 pictures/s | 45 ms |
| Server 80 ms away | 124 ms | 48 pictures/s | 68 ms |
| Server 150 ms away | 195 ms | 33 pictures/s | 136 ms |
| Average 4G | 108 ms | 45 pictures/s | 76 ms |
| 3 Mbit/s, heavy losses | 202 ms | 37 pictures/s | 92 ms |

Medians in Edge, a browser on the PC. Only the first line is a real network; the others are simulated between the two machines (`tests/net.sh`), on top of that Wi-Fi. "Away" is a round trip.

## What it needs

- **Mac**: Apple silicon, macOS 15 or later.
- **PC**: x86-64, GNOME 46 to 49 on Wayland with a session open, PipeWire, and a GPU that encodes HEVC through VA-API. A machine without a graphical session or without such a GPU, like most rented servers, will not do. A PC with no monitor plugged in has not been tried.
- **Between them**: SSH. For a PC that is not on the same network, open UDP 47800 to 47899 as well; without them everything goes through SSH, which is fine until packets are lost.
- **To build from the sources**: [Rust](https://rustup.rs) 1.88 or later on both sides, and the Xcode command line tools.
- **The same keyboard layout** on both sides: keys are sent by their place.

It was written for, and has only been tried on, **one pair of machines**: an M3 Pro on macOS 27 and a PC with Intel graphics on Ubuntu 24.04 (GNOME 46). Other GPUs and newer versions of GNOME are untested. The app speaks English and French; it follows the Mac, or Settings > General > Language.

## Install

Everything is done from the Mac. In its Terminal:

    curl -L https://github.com/qberal/tuxlight/releases/latest/download/tuxlight.tar.gz | tar xz
    ./tuxlight/install.sh

The app opens and shows the PCs of the network and those of your `~/.ssh/config`. Pick one, or type an address, a name and a password. It then puts its own SSH key there, sends the PC side, asks for the administrator's password only if a library is missing, and starts. There is nothing to type on the PC, which only needs an SSH server (`sudo apt install openssh-server`) and an open GNOME session. The passwords are used once and written nowhere. The signature of a PC seen for the first time is accepted as it is, like answering yes to `ssh`: do it on a network you trust.

Later versions of the app bring the PC up to date by themselves. “Remove…” in the settings gives the PC back as it was; `./tuxlight/install.sh --uninstall` does the same and removes the app from the Mac.

- Take the archive with `curl` rather than with a browser: the app is signed locally, not notarized, and macOS blocks what a browser brought.
- What is installed: `Tuxlight.app` in `~/Applications`, opened at login if you want; on the PC one program in `~/.local/bin`, one GNOME extension and one line in `~/.ssh/authorized_keys`. The extension is loaded without logging out, as soon as nobody touches the keyboard and the mouse of the PC for 4 s. Nothing runs as root on either side.
- macOS asks for the local network, the microphone and notifications the first time.

The program for the PC that comes with the app is made for Ubuntu 24.04. For another distribution, build from the sources. On the PC (Ubuntu, Debian):

    sudo apt install build-essential pkg-config libclang-dev libpipewire-0.3-dev libva-dev \
      libavcodec-dev libavutil-dev libgbm-dev libegl-dev libgles-dev libopus-dev

and on the Mac:

    git clone https://github.com/qberal/tuxlight && cd tuxlight
    ./install.sh <pc>        # the name you give to ssh, with a key

macOS only runs the actions of Spotlight for an app that a team of Apple signed, which the archive is not. A build from the sources has them when the keychain holds an “Apple Development” certificate. The free one will do: Xcode > Settings > Accounts, your Apple account, Manage Certificates, +. It is good for a year.

## Good to know

- While a Mac is connected, **the screen of the PC is off**: GNOME draws on a virtual one with the density of the Mac's, so that text is sharp. It comes back 10 minutes after the Mac has left. “Retina sharpness” in Settings > Windows and Desktop turns this off.
- Launchers of Chromium browsers and of a few Electron apps get a flag on the PC so that they describe their menus. Uninstalling removes it.
- ⌘Q closes a program on the Mac only; ⌥⌘Q closes it on the PC too.
- The camera stays the PC's.
- Small hiccups on Wi-Fi often come from the Mac itself: for AirDrop and Universal Control its radio leaves the channel for 0.1 s, twice a second. An access point on channel 44 avoids it.
- The journal, `~/Library/Logs/Tuxlight.log`, holds sizes and names of programs, never titles or contents.

## Inside

| | |
|---|---|
| [`net/`](net) | the UDP transport, Rust, built into both sides |
| [`linux/`](linux) | the PC side, one Rust program started through SSH, and the GNOME extension |
| [`mac/`](mac) | the Mac app, Swift, no Xcode project |
| [`tests/`](tests) | suites that run in a throwaway GNOME, never in the open session |

[docs/NOTES.md](docs/NOTES.md) explains how it is put together and lists what was learnt the hard way about Mutter, PipeWire, VA-API and AppKit. [docs/TESTS.md](docs/TESTS.md) explains the tests.

## License

[MIT](LICENSE)
