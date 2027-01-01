"""Drops when the PC is slow: the program or GNOME stands still for a while (see run-headless.sh)."""
import os, sys, signal
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); exec(src[:src.index('\nopen(OUT')])
T = os.environ["T"]; HOME = os.path.expanduser("~")
mine = HOME + f"/.cache/tuxlight/dépôt lent {os.getpid()}.txt"; open(mine, "w").write("x" * 1234); rel = os.path.relpath(mine, HOME); os.environ["TL_GIVE"] = mine
LOG = OUT + f"/slow-{os.getpid()}.log"; open(LOG, "w").close(); src = src.replace("/host.log", f"/slow-{os.getpid()}.log"); exec(src[src.index("class Host"):src.index("fails = 0")]); h = Host(TL_TRACE="1"); h.wait(lambda: h.hello)
win = lambda word: next((w for w in h.windows if word in w["title"] and not w["popup"]), None)
def told(key, since, sec=2, only=None): return h.wait(lambda: next(((t, o["drag"][key]) for t, o in h.said if t >= since and "drag" in o and key in o["drag"] and only in (None, o["drag"][key])), None), sec)
app = subprocess.Popen(["gjs", ROOT + "/tests/drops.js"])
w = h.wait(lambda: win("Depots"), 8); check("fenetre", bool(w)); time.sleep(.5); h.send("O", 1, struct.pack("<Q", w["id"])); h.wait(lambda: h.frames.get(1)); h.send("F", 1); time.sleep(.3)
gnome = next(int(p) for p in subprocess.run(["pgrep", "-f", "^gnome-shell --headless"], capture_output=True, text=True).stdout.split() if T in open(f"/proc/{p}/environ", "rb").read().decode(errors="replace"))   # ours, never the real one
def go(name, pid, before, still, hold, x=.75, want=True, run=0):
    """`pid` stands still from `before` s after the start of the drag, for `still` s; the mouse lets go after `hold` s."""
    time.sleep(.4); mark = os.path.getsize(LOG); X, Y = w["w"] * x, w["h"] * .5
    ev = sorted([(before, "stop"), (before + still, "cont"), (hold, "drop")] if pid else [(hold, "drop")])
    h.send("M", 1, struct.pack("<ff", X, Y)); t = time.monotonic(); t2 = None; k = 0
    if pid and before == 0: os.kill(pid, signal.SIGSTOP); ev.remove((0, "stop"))
    h.send("d", 1, b"\1" + json.dumps(dict(paths=[rel])).encode())
    while ev:
        if time.monotonic() - t >= ev[0][0]:
            e = ev.pop(0)[1]
            if e == "drop": t2 = time.monotonic(); h.send("d", 1, b"\2")
            else: os.kill(pid, signal.SIGSTOP if e == "stop" else signal.SIGCONT)
        elif not t2: k += 1; h.send("M", 1, struct.pack("<ff", X + (k * run or k % 3), Y)); time.sleep(.016)
        else: time.sleep(.005)
    o = told("over", t2, 8); time.sleep(.3); s = told("started", t, .01); a = told("wanted", t, .01, True)
    check(name, bool(o) and o[1] == want, (win("Depots")["title"][:50], "parti", s and round((s[0] - t) * 1000), "voulu", a and round((a[0] - t) * 1000), "lache", round((t2 - t) * 1000), "fini", o and (o[1], round((o[0] - t) * 1000))))
    if s and pid != app.pid and s[0] - t > before + still + .2: check(name + " : parti trop tard", False)
    if bool(o) and o[1] == want and not os.environ.get("TL_MORE"): return
    print("".join("      " + l for l in open(LOG).read()[mark:].splitlines(True) if "drag" in l))
go("normal", None, 0, 0, .3)
go("ou l'app n'en veut pas", None, 0, 0, .3, x=.2, want=False)
go("app figee 0,7 s", app.pid, 0, .7, .2)
go("app figee 1,5 s", app.pid, 0, 1.5, .2)
go("app figee 3 s", app.pid, 0, 3, .2)
go("GNOME fige 0,7 s", gnome, 0, .7, .2)
go("GNOME fige 1,5 s", gnome, 0, 1.5, .2)
go("GNOME fige 3 s", gnome, 0, 3, .2)
go("GNOME fige au milieu", gnome, .1, 1.5, .3)
go("GNOME fige 0,12 s, la souris court", gnome, 0, .12, .2, x=.95, run=-6)
go("GNOME fige 0,3 s, la souris court", gnome, 0, .3, .4, x=.95, run=-6)
go("normal apres", None, 0, 0, .3)
# Through an SSH that stands still, windows full of movement are closed while their pictures wait. Like the Mac, no answer for a window it has let go.
noise = subprocess.Popen([sys.executable, "-c", """import gi, os; gi.require_version("Gtk", "4.0"); from gi.repository import Gdk, GLib, Gtk
def up(a):
    for i in range(5):
        p = Gtk.Picture(); Gtk.ApplicationWindow(application=a, title=f"Neige {i}", default_width=400, default_height=300, child=p).present()
        GLib.timeout_add(33, lambda p=p: (p.set_paintable(Gdk.MemoryTexture.new(400, 300, Gdk.MemoryFormat.B8G8R8X8, GLib.Bytes.new(os.urandom(480000)), 1600)), True)[1])
a = Gtk.Application(); a.connect("activate", up); a.run()"""], stderr=subprocess.DEVNULL)
class Mac(Host):
    gone, takes = set(), threading.Event()
    def send(s, t, sid=0, d=b""):
        if t == "X": s.gone.add(sid)
        if t != "a" or s.takes.wait() and sid not in s.gone: super().send(t, sid, d)
h.close(); h = Mac(TL_NET="0"); h.takes.set(); ids = h.wait(lambda: len(w := [w["id"] for w in h.windows if w["title"].startswith("Neige")]) == 5 and w, 10); h.send("O", 1, struct.pack("<Q", ids[0]))
for n in range(2, 26, 4):
    for i in range(4): h.send("O", n + i, struct.pack("<Q", ids[1 + i]))
    h.wait(lambda: all(h.frames.get(n + i) for i in range(4))); time.sleep(.1); h.takes.clear(); time.sleep(.2); [h.send("X", n + i) for i in range(4)]; time.sleep(.05); h.takes.set()
time.sleep(.5); a = len(h.frames[1]); time.sleep(1); check("SSH lent, fenetres fermees : les images continuent", len(h.frames[1]) - a > 5, f"{len(h.frames[1]) - a} images en 1 s"); h.close(); noise.terminate()
app.terminate(); os.remove(mine); os.remove(LOG); print("echecs", fails); sys.exit(1 if fails else 0)
