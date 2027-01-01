"""The cursor is followed in one window, the one the Mac's mouse is on, and told there even when the mouse rests (see run-headless.sh)."""
import os, sys
if sys.argv[1:] == ["app"]:   # two windows; on stdin: which one, and its new cursor or what its menu does
    import gi, threading; gi.require_version("Gtk", "4.0"); from gi.repository import Gtk, GLib
    W = []
    def up(a):
        for i in range(2): w = Gtk.ApplicationWindow(application=a, title=f"Curseur {i}", default_width=420, default_height=300); m = Gtk.MenuButton(popover=Gtk.Popover(child=Gtk.Label(label="un\nmenu\nici")), valign=Gtk.Align.START); w.set_child(m); w.present(); W.append((w, m))
    def do(i, c): w, m = W[int(i)]; m.popup() if c == "ouvre" else m.popdown() if c == "ferme" else w.set_cursor_from_name(c)
    a = Gtk.Application(); a.connect("activate", up); threading.Thread(target=lambda: [GLib.idle_add(do, *l.split()) for l in sys.stdin], daemon=True).start(); sys.exit(a.run())
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); exec(src[:src.index('\nopen(OUT')])
app = subprocess.Popen([sys.executable, __file__, "app"], stdin=subprocess.PIPE, text=True, bufsize=1); do = lambda sid, what: app.stdin.write(f"{sid - 1} {what}\n")
h = Host(); h.wait(lambda: h.hello)
for sid in 1, 2: w = h.wait(lambda: next((w for w in h.windows if w["title"] == f"Curseur {sid - 1}"), None), 8); h.send("O", sid, struct.pack("<Q", w["id"])); h.wait(lambda: h.frames.get(sid))
over = lambda sid, x=200: h.send("M", sid, struct.pack("<ff", x, 200))
def films(n):
    """Its captures: one for each window, and that of the cursor."""
    def count():
        d = json.loads(subprocess.run(["pw-dump"], capture_output=True, text=True).stdout); mine = {o["id"] for o in d if o["type"].endswith(":Client") and o["info"]["props"].get("application.process.id") == h.p.pid}
        return sum(o["type"].endswith(":Node") and o["info"]["props"].get("client.id") in mine for o in d)
    time.sleep(.5); return h.wait(lambda: count() == n, 3), count()
def tells(name, sid, cursor): do(sid, cursor); ok = h.wait(lambda: h.cursor.get(sid) == cursor, 1.5); check(name, bool(ok), h.cursor.get(sid))
def counted(name, n): ok, k = films(n); check(name, bool(ok), k)
counted("curseur suivi dans aucune fenetre avant la souris", 2)
over(1); tells("la souris entre", 1, "pointer"); counted("suivi dans une seule", 3)
over(2); tells("la souris change de fenetre", 2, "text"); counted("toujours dans une seule", 3)
h.send("l"); counted("la souris est partie", 2)
h.send("F", 2); over(1); tells("la souris revient", 1, "wait"); time.sleep(21); tells("il change apres 21 s de repos, fenetre pas active", 1, "help")
h.send("F", 1); time.sleep(.3); tells("puis active au clavier", 1, "text")
over(1, 210); do(1, "ouvre"); p = h.wait(lambda: next((w for w in h.windows if w["popup"]), None)); check("menu", bool(p))
if p: h.send("O", 3, struct.pack("<Q", p["id"])); h.wait(lambda: h.frames.get(3)); h.send("M", 3, struct.pack("<ff", 15, 15)); time.sleep(11); do(1, "ferme"); h.wait(lambda: not any(w["popup"] for w in h.windows)); h.send("X", 3); time.sleep(.3)
tells("il change apres un menu reste ouvert 11 s", 1, "wait")
app.terminate(); h.close(); sys.exit(1 if fails else 0)
