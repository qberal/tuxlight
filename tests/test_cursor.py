"""The cursor is followed in one window, the one in use, and told there even when the mouse rests (see run-headless.sh)."""
import os, sys
if sys.argv[1:] == ["app"]:   # on stdin: which window, and its new cursor, or what its menu or its dialog does; a number that is new opens one
    import gi, threading; gi.require_version("Gtk", "4.0"); from gi.repository import Gtk, GLib
    W = {}
    def up(i, **o): w = Gtk.Window(application=a, title=f"Curseur {i}", default_width=420, default_height=300, **o); m = Gtk.MenuButton(popover=Gtk.Popover(child=Gtk.Label(label="un\nmenu\nici")), valign=Gtk.Align.START); w.set_child(m); w.present(); W[i] = w, m
    def do(i, c): w, m = W[i]; m.popup() if c == "ouvre" else m.popdown() if c == "ferme" else up(i + "d", transient_for=w) if c == "dialogue" else w.destroy() if c == "detruit" else w.set_cursor_from_name(c)
    a = Gtk.Application(); a.connect("activate", lambda _: a.hold()); threading.Thread(target=lambda: [GLib.idle_add(lambda i, c=None: (do(i, c) if c else up(i), False)[1], *l.split()) for l in sys.stdin], daemon=True).start(); sys.exit(a.run())
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); exec(src[:src.index('\nopen(OUT')])
app = subprocess.Popen([sys.executable, __file__, "app"], stdin=subprocess.PIPE, text=True, bufsize=1); do = lambda i, what="": app.stdin.write(f"{i} {what}\n")
h, g = Host(), Host(); h.wait(lambda: h.hello and g.hello)   # the PC sides of two programs
def film(host, sid, i): w = host.wait(lambda: next((w for w in host.windows if w["title"] == f"Curseur {i}"), None), 8); host.send("O", sid, struct.pack("<Q", w["id"])); host.wait(lambda: host.frames.get(sid))
over = lambda sid, x=200, host=h: host.send("M", sid, struct.pack("<ff", x, 200))
def films(n, m):
    """The captures of the first one, and of both: one for each window, and that of the cursor (pw-dump prints more lists when something changes or goes meanwhile, before or after)."""
    def count():
        all = {}; [all.update((o["id"], o) for o in l) for l in json.loads("[" + subprocess.run(["pw-dump"], capture_output=True, text=True).stdout.replace("\n]\n[", "\n],\n[") + "]")]; d = [o for o in all.values() if o.get("info")]; of = {o["id"]: o["info"]["props"].get("application.process.id") for o in d if o["type"].endswith(":Client")}
        mine = [of.get(o["info"]["props"].get("client.id")) for o in d if o["type"].endswith(":Node")]; return mine.count(h.p.pid), mine.count(h.p.pid) + mine.count(g.p.pid)
    time.sleep(.8); return h.wait(lambda: count() == (n, m), 3), count()
def tells(name, sid, i, cursor, host=h): do(i, cursor); ok = host.wait(lambda: host.cursor.get(sid) == cursor, 1.5); check(name, bool(ok), host.cursor.get(sid))
def counted(name, n, m): ok, k = films(n, m); check(name, bool(ok), k)
for i in 1, 2: do(i); film(h, i, i)
counted("curseur suivi avant la souris, dans la seule fenetre active", 3, 3)
over(2); tells("la souris entre", 2, 2, "pointer"); h.send("F", 1); over(1); tells("la souris change de fenetre", 1, 1, "text"); counted("toujours dans une seule", 3, 3)
h.send("l"); counted("la souris est partie", 3, 3)
h.send("F", 2); time.sleep(.5); over(1); tells("la souris revient", 1, 1, "wait"); time.sleep(21); tells("il change apres 21 s de repos, fenetre pas active", 1, 1, "help")
h.send("F", 1); time.sleep(.3); tells("puis active au clavier", 1, 1, "text")
over(1, 210); do(1, "ouvre"); p = h.wait(lambda: next((w for w in h.windows if w["popup"]), None)); check("menu", bool(p))
if p: h.send("O", 3, struct.pack("<Q", p["id"])); h.wait(lambda: h.frames.get(3)); h.send("M", 3, struct.pack("<ff", 15, 15)); time.sleep(11); do(1, "ferme"); h.wait(lambda: not any(w["popup"] for w in h.windows)); h.send("X", 3); time.sleep(.3)
tells("il change apres un menu reste ouvert 11 s", 1, 1, "wait")
do(1, "dialogue"); film(h, 4, "1d"); over(4, 150); tells("dialogue", 4, "1d", "text"); do("1d", "detruit"); h.wait(lambda: not any(w["title"] == "Curseur 1d" for w in h.windows)); h.send("X", 4); time.sleep(.5)
tells("dialogue ferme sous la souris au repos", 1, 1, "help")
h.send("X", 1); film(h, 5, 1); time.sleep(.5); tells("fenetre filmee a nouveau sous la souris au repos", 5, 1, "text")
over(5); do(3); film(g, 1, 3); counted("un autre programme est actif : le premier n'est plus suivi", 2, 4)
h.send("F", 5); counted("le premier a nouveau, au clavier", 3, 4)
app.terminate(); h.close(); g.close(); sys.exit(1 if fails else 0)
