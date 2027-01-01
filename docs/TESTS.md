# Tests

They run on the PC in a throwaway GNOME (`tests/run-headless.sh`) with its own bus and settings, never in the open session, except `live.sh`. Pictures and sound do go through the real PipeWire: `tests/player.py` plays a file one can hardly hear. What they print is in French, and some expect a French PC with the `fr+mac` keyboard layout.

`tests/sync.sh` first copies the sources to `~/src/tuxlight` on the PC and builds both sides. The name of the PC comes from the file `host`, written by `install.sh`. `tests/pc.sh '…'` runs a command on the PC.

    (cd net; cargo test --release -- --nocapture)       # the transport, and what a hand would feel on eleven invented networks
    tests/pause.sh                                      # on the Mac alone, without a sound: how late the sound is after a pause of the program
    tests/pc.sh 'tests/all.sh'                          # every suite of the PC, two at a time
    tests/pc.sh 'tests/run-headless.sh python3 tests/test_host.py'      # one of them
    tests/pc.sh 'tests/run-headless.sh python3 tests/test_speed.py'     # delays, step by step; also test_edge, test_path
    tests/pc.sh 'tests/crashes.sh 5 6'                  # three Macs leaving brutally at once: GNOME has to stand
    tests/again.sh                                      # on the Mac alone, without a sound: it is heard again at once after the output stopped

The Mac's end of the clipboard, alone and on a pasteboard of its own:

    swiftc tests/copies.swift mac/Clipboard.swift -o out/copies && out/copies

With the Mac app, against a session that lasts:

    tests/pc.sh 'tests/lasting.sh'
    tests/keys.sh ; tests/window.sh ; tests/ask.sh ; tests/system.sh ; tests/perapp.sh ; tests/scenario.sh ; tests/chain.sh
    tests/sound.sh ; tests/voice.sh ; tests/clip.sh ; tests/desktop.sh ; tests/desktop-input.sh ; tests/modes.sh ; tests/allinone.sh ; tests/prepare.sh
    tests/pull.sh Edge                                  # drags the edges as a hand does: delay of the edge and of the picture, final size
    tests/share.sh                                      # the folder of the PC in the Finder, on a scratch folder

Through a bad network, made by a container on the PC (`tests/net.sh`, needs Docker):

    tests/pc.sh 'tests/net.sh start' ; tests/pc.sh "TLT_PAGE=long tests/lasting.sh 3000 EDGE Longue"
    tests/bad.sh Edge none wifi 30 80 150 4g awful      # keys and scrolling through each (TL_UDP=off: through SSH)
    tests/sharp.sh 4g awful                             # sharpness during and after scrolling
    tests/cut.sh                                        # UDP cut, then given back

On the real session: `tests/live.sh [restart] [modes]` starts the installed app again, then goes through the modes.

- `tests/play.sh "rclick Edge 500 400" 1 "pick Inspecter" 1` replays gestures in the test app (list in `Controller.replay`).
- `--channel <name>` gives a copy of the app its own settings, small apps and connection. Always use it, or `--quiet`, next to the installed app.
- `TLT_EXTRA="uuid uuid"` also loads other extensions of the PC.
- No more than three GNOMEs at once, or the delays the tests expect do not hold. Some suites fail on a busy PC and pass alone.
- `test_open` fails when the account has no inotify watches left (128 by default): stop the lasting session. For the same reason the buttons of a GNOME program may stay on the right: the settings of the isolated GNOME are a file that programs watch.
- `tests/dots.sh`: files dragged from the PC with a `._name` beside them, through the app's own code; needs no PC and opens no window.

## Making a release

`./release.sh` builds the last commit, the PC side in a bare Ubuntu 24.04 (Docker), and writes `out/release/tuxlight.tar.gz`. It stops if a path of this Mac or the name of the PC is left in a file.
