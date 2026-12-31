"""Notifications of the PC's programs, as the Mac gets them; and the sort of programs that get their own Mac app."""
import base64, os
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); src = src.replace('"/host.log"', '"/notify.log"'); exec(src[:src.index('\nopen(OUT')])
open(OUT + "/notify.log", "w").close(); import gi; gi.require_version("GdkPixbuf", "2.0"); from gi.repository import Gio, GLib, GdkPixbuf
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
def notify(title, body, **hints): return bus.call_sync("org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "Notify", GLib.Variant("(susssasa{sv}i)", ("Essai", 0, "", title, body, [], {k.replace("_", "-"): v for k, v in hints.items()}, -1)), None, 0, 3000, None).unpack()[0]
h = Host(); h.wait(lambda: h.hello, 8); S = lambda s: GLib.Variant("s", s)
notes = lambda: [o["note"] for _, o in h.said if "note" in o]
def fresh(sec=1.5, n=[0]): h.wait(lambda: len(notes()) > n[0], sec); g = notes()[n[0]:]; n[0] = len(notes()); return g
time.sleep(.8); notify("trop tot", ""); check("rien tant que le Mac ne demande pas", fresh(.6) == []); h.json(notifications=1); time.sleep(.6)
t = time.monotonic(); i = notify("Été 日本", "Salut &amp; <b>bravo</b>", desktop_entry=S("org.gnome.TextEditor")); g = fresh(); check("texte", len(g) == 1 and (g[0]["app"], g[0]["title"], g[0]["body"], g[0]["site"], g[0]["urgency"]) == ("org.gnome.TextEditor", "Été 日本", "Salut & bravo", "", 1), (g, f"{(time.monotonic() - t) * 1000:.0f} ms")); check("GNOME la recoit aussi", i > 0, i)
notify("Camille", '<a href="https://teams.microsoft.com/">teams.microsoft.com</a>\n\nOn mange ?', desktop_entry=S("microsoft-edge"), urgency=GLib.Variant("y", 2)); g = fresh(); check("page web", len(g) == 1 and (g[0]["site"], g[0]["body"], g[0]["urgency"]) == ("teams.microsoft.com", "On mange ?", 2), g)
for alpha in (False, True):
    p = GdkPixbuf.Pixbuf.new(GdkPixbuf.Colorspace.RGB, alpha, 8, 33, 21); p.fill(0xE0301080 if alpha else 0xE03010FF); n = 4 if alpha else 3
    notify("image", "", **{"image_data": GLib.Variant("(iiibiiay)", (33, 21, p.get_rowstride(), alpha, 8, n, p.get_pixels()))}); g = fresh(); l = GdkPixbuf.PixbufLoader(); l.write(base64.b64decode(g[0]["png"])) if g and g[0].get("png") else None; l.close(); q = l.get_pixbuf()
    check(f"image {'transparente' if alpha else 'pleine'}", q and (q.get_width(), q.get_height()) == (33, 21) and all(abs(a - b) < 3 for a, b in zip(q.get_pixels()[:3], (0xE0, 0x30, 0x10))), q and tuple(q.get_pixels()[:4]))
notify("volume", "", value=GLib.Variant("i", 40)); check("niveau de volume : ignore", fresh(.6) == [])
bus.call_sync("org.gtk.Notifications", "/org/gtk/Notifications", "org.gtk.Notifications", "AddNotification", GLib.Variant("(ssa{sv})", ("org.gnome.TextEditor", "1", {"title": S("GTK"), "body": S("corps"), "priority": S("low")})), None, 0, 3000, None); g = fresh(); check("programme GTK", len(g) == 1 and (g[0]["app"], g[0]["title"], g[0]["body"], g[0]["urgency"]) == ("org.gnome.TextEditor", "GTK", "corps", 0), g)
Gio.Settings.new_with_path("org.gnome.desktop.notifications.application", "/org/gnome/desktop/notifications/application/org-gnome-calculator/").set_boolean("enable", False); Gio.Settings.sync(); time.sleep(.3)
notify("muet", "", desktop_entry=S("org.gnome.Calculator")); check("programme rendu muet dans GNOME : muet", fresh(.8) == [])
h.json(apps=True); a = [x["id"] for x in h.heard("apps")["apps"]]; check("liste des apps", "org.gnome.TextEditor.desktop" in a and len(a) > 20, len(a))
h.close(); check("sortie propre", h.p.poll() == 0, h.p.poll()); print(open(OUT + "/notify.log").read()[-500:]); sys.exit(1 if fails else 0)
