"""On the PC, inside the lasting session: prints every accessibility event for N seconds. usage: spy.py [seconds]"""
import sys
from gi.repository import Gio, GLib
s = Gio.bus_get_sync(Gio.BusType.SESSION); a = s.call_sync("org.a11y.Bus", "/org/a11y/bus", "org.a11y.Bus", "GetAddress", None, None, 0, 3000, None).unpack()[0]
b = Gio.DBusConnection.new_for_address_sync(a, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
R = "org.a11y.atspi.Registry"
for e in ("object:", "window:", "focus:"): b.call(R, "/org/a11y/atspi/registry", R, "RegisterEvent", GLib.Variant("(sass)", (e, [], "")), None, 0, 2000, None, None)
def role(n, p):
    try: return b.call_sync(n, p, "org.a11y.atspi.Accessible", "GetRole", None, None, 0, 300, None).unpack()[0]
    except GLib.Error: return "?"
def climb(n, p):
    for _ in range(14):
        try: q = b.call_sync(n, "" + p, "org.freedesktop.DBus.Properties", "Get", GLib.Variant("(ss)", ("org.a11y.atspi.Accessible", "Parent")), None, 0, 300, None).unpack()[0]
        except GLib.Error: break
        n, p = q; print(role(n, p), end=" ")
        if p.endswith("null"): break
    print()
def got(c, sender, path, iface, sig, v):
    d = v.unpack()[3] if len(v.unpack()) > 3 else None
    if isinstance(d, tuple) and len(d) == 2 and str(d[1]).startswith("/"): print("   child", d[1][-12:], "role", role(*d), "parent", end=" "); climb(*d)
    print(sender, path[-12:], iface.split(".")[-1], sig, *v.unpack()[:3], "role", role(sender, path), flush=True)
b.signal_subscribe(None, None, None, None, None, 0, lambda c, n, p, i, s, v: got(c, n, p, i, s, v) if i.startswith("org.a11y.atspi.Event") else None)
l = GLib.MainLoop(); GLib.timeout_add(int(float(sys.argv[1] if len(sys.argv) > 1 else 5) * 1000), l.quit); l.run()
