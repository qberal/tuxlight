"""The extension: another version taken by an open GNOME, and a window that forgot to say its size (Teams back from the tray).
usage: TLT_EXT=<folder of an older version> run-headless.sh python3 tests/test_reload.py"""
import json, os, subprocess, sys, time
from gi.repository import Gio, GLib
here = os.path.dirname(os.path.abspath(__file__)); new = os.path.join(here, "../linux/tuxlight@qberal.github.io"); bus = Gio.bus_get_sync(Gio.BusType.SESSION); fails = 0
def check(n, ok, got=""):
    global fails; fails += not ok; print("ok   " if ok else "ECHEC", n, got, flush=True)
def js(code): return json.loads(bus.call_sync("org.gnome.Shell", "/org/gnome/Shell", "org.gnome.Shell", "Eval", GLib.Variant("(s)", (code,)), None, 0, 5000, None).unpack()[1] or "null")
def ours(iface, m, args=None): return bus.call_sync("org.gnome.Shell", "/io/github/qberal/Tuxlight", iface, m, args, None, 0, 3000, None).unpack()
def source():
    try: return ours("org.freedesktop.DBus.Properties", "Get", GLib.Variant("(ss)", ("io.github.qberal.Tuxlight", "Source")))[0]
    except GLib.GError: return None
def windows(): return {w["title"]: w for w in json.loads(ours("io.github.qberal.Tuxlight", "List")[0])}
def wait(f, t):
    e = time.monotonic() + t
    while time.monotonic() < e:
        if r := f(): return r
        time.sleep(.1)
want = subprocess.check_output(["sha256sum", new + "/extension.js"], text=True).split()[0]
app = subprocess.Popen(["gnome-text-editor", "--standalone"], stderr=subprocess.DEVNULL); name = wait(lambda: next((t for t in windows() if "diteur" in t), None), 10)
print("      au depart", str(source())[:12], "voulue", want[:12])
def load():
    t = time.monotonic(); r = subprocess.run([here + "/../linux/target/release/tuxlight", "load"], env={**os.environ, "TL_EXTENSION": new}, capture_output=True, text=True, timeout=60); return (r.stdout + r.stderr).strip(), f"{time.monotonic() - t:.1f} s"
if source() != want: r = load(); check("nouvelle version prise sans fermer la session", source() == want, r)
r = load(); check("deja la bonne : rien a faire", "already" in r[0], r); check("GNOME tient, les fenetres sont la", js("1 + 1") == 2 and name in windows(), list(windows()))
js("""const P = imports.gi.Meta.Window.prototype, frame = P.get_frame_rect, move = P.move_resize_frame; global._z = new Set([%d]);
P.get_frame_rect = function () { const r = frame.call(this); if (global._z.has(this.get_id())) r.width = r.height = 0; return r; };
P.move_resize_frame = function (...a) { global._z.delete(this.get_id()); return move.apply(this, a); }; 1""" % windows()[name]["id"])
w = windows().get(name); check("sans taille : listee quand meme", w and w["w"] > 100, w and (w["w"], w["h"])); check("  et remise d'aplomb", wait(lambda: js("global._z.size") == 0, 3)); check("GNOME tient", js("1 + 1") == 2)
app.terminate(); sys.exit(1 if fails else 0)
