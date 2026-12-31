"""The whole desktop on a screen of the Mac's size. usage: test_desktop.py first | stress | sizes | reopen (parts of stress) | kill"""
import os, random, sys
part = sys.argv[1]; src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); src = src.replace('"/host.log"', f'"/desktop-{part}.log"'); exec(src[:src.index('\nopen(OUT')])
from gi.repository import Gio, GLib
open(OUT + f"/desktop-{part}.log", "w").close(); D = 2 ** 64 - 1; bus = Gio.bus_get_sync(Gio.BusType.SESSION)
def monitors():
    s = bus.call_sync("org.gnome.Mutter.DisplayConfig", "/org/gnome/Mutter/DisplayConfig", "org.gnome.Mutter.DisplayConfig", "GetCurrentState", None, None, 0, 5000, None).unpack()
    size = {m[0][0]: next((x[1:3] for x in m[1] if x[6].get("is-current")), None) for m in s[1]}
    return [(*size[l[5][0][0]], l[2], l[5][0][0]) for l in s[2]]
def js(code): return json.loads(bus.call_sync("org.gnome.Shell", "/org/gnome/Shell", "org.gnome.Shell", "Eval", GLib.Variant("(s)", (code,)), None, 0, 5000, None).unpack()[1] or "null")
def start(host, sid, w, h_, scale=1): host.send("O", sid, struct.pack("<QHHB", D, w, h_, scale))
def resize(host, sid, w, h_, scale=1, wait=True):
    start(host, sid + 1, w, h_, scale)
    if wait: host.wait(lambda: host.frames.get(sid + 1), 5)
    return sid + 1
def last(host, sid): f = host.frames.get(sid); return f and (f[-1]["w"], f[-1]["h"])
def pointer(host, sid, x, y): host.send("M", sid, struct.pack("<ff", x, y)); time.sleep(.12); return js("global.get_pointer().slice(0, 2)")
app = subprocess.Popen(["gnome-text-editor", "--standalone"], stderr=subprocess.DEVNULL)
h = Host(); h.wait(lambda: h.windows, 8); time.sleep(.6); before = monitors(); print("     depart", before)
if part == "first":
    t = now(); start(h, 1, 1280, 800); f = h.wait(lambda: h.frames.get(1), 5); check("bureau : premiere image", bool(f), f and f"{(f[0]['rx'] - t) / 1000:.0f} ms, {f[0]['w']}x{f[0]['h']}")
    ok = h.wait(lambda: [m[:3] for m in monitors()] == [(1280, 800, 1.0)], 3); check("bureau : seul ecran, a la taille demandee", ok, monitors())
    time.sleep(.5); check("bureau : taille des images", last(h, 1) == (1280, 800), last(h, 1))
    for p in ((10, 10), (640, 400), (1279, 799)): g = pointer(h, 1, *p); check(f"pointeur {p}", max(abs(a - b) for a, b in zip(p, g)) <= 1, g)
    w = next(x for x in h.windows if "TextEditor" in x["appId"]); check("la fenetre est dessus", w["x"] >= 0 and w["x"] + w["w"] <= 1280 + 30, (w["x"], w["y"], w["w"], w["h"]))
    h.click(1, w["x"] + w["w"] // 2, w["y"] + w["h"] // 2); time.sleep(.4); check("curseur : l'image du PC", h.shapes and h.shapes[-1] != "none" and "text" not in h.shapes, h.shapes[-4:])
    a = len(h.frames[1])
    for i in range(60): h.key([30, 31, 32, 33, 34, 35, 36, 37][i % 8]); time.sleep(.033)
    time.sleep(.3); check("frappe -> images", len(h.frames[1]) - a > 20, len(h.frames[1]) - a); stats(h.frames[1][a:], "frappe sur le bureau")
    x0 = w["x"]; h.send("M", 1, struct.pack("<ff", w["x"] + 300, w["y"] + 15)); time.sleep(.05); h.send("B", 0, struct.pack("<IB", 0x110, 1)); time.sleep(.05)
    for i in range(20): h.send("M", 1, struct.pack("<ff", w["x"] + 300 - i * 4, w["y"] + 15 + i * 3)); time.sleep(.016)
    h.send("B", 0, struct.pack("<IB", 0x110, 0)); time.sleep(.4); n = next(x for x in h.windows if x["id"] == w["id"]); check("glisser une fenetre sur le bureau", n["x"] != x0 or n["y"] != w["y"], ((x0, w["y"]), (n["x"], n["y"])))
    dump("bureau", h.frames[1])
    sid = 1
    for size in ((1600, 1000, 1), (3600, 2262, 2), (1920, 1080, 1)):
        t = now(); sid = resize(h, sid, *size); ok = h.wait(lambda: last(h, sid) == size[:2] and [m[:3] for m in monitors()] == [(size[0], size[1], float(size[2]))], 4)
        check(f"nouvelle taille {size}", bool(ok), (last(h, sid), monitors(), f"{(now() - t) / 1000:.0f} ms")); time.sleep(.5)
        g = pointer(h, sid, size[0] - 50, size[1] - 60); check("  pointeur", max(abs(a - b) for a, b in zip((size[0] - 50, size[1] - 60), g)) <= 2, g)
        a = len(h.frames[sid])
        for i in range(45): h.key([30, 31, 32, 33, 34, 35, 36, 37][i % 8]); time.sleep(.033)
        time.sleep(.3); stats(h.frames[sid][a:], f"frappe {size}"); dump(f"bureau-{size[0]}", h.frames[sid][next(i for i, f in enumerate(h.frames[sid]) if (f["w"], f["h"]) == size[:2]):])
    a = len(h.frames[sid]); t = time.monotonic(); js("Main.overview.show(); 1"); time.sleep(1); js("Main.overview.hide(); 1"); time.sleep(1); n = len(h.frames[sid]) - a; stats(h.frames[sid][a:], f"vue d'ensemble, {n / 2:.0f} images/s")
    for on in (True, False): h.send("J", 0, b'{"overview": 1}'); time.sleep(.7); check(f"vue d'ensemble demandee par le Mac : {on}", js("Main.overview.visible") == on)
    h.send("X", sid); ok = h.wait(lambda: monitors() == before, 4); check("ferme : l'ecran du PC revient", ok, monitors()); time.sleep(.4); check("la fenetre aussi", any(x["id"] == w["id"] for x in h.windows))
    h.send("O", 20, struct.pack("<QHHB", D, 0, 0, 1)); f = h.wait(lambda: h.frames.get(20), 4); time.sleep(.4); check("ecran du PC tel quel", last(h, 20) == (1920, 1200) and monitors() == before, last(h, 20))
    g = pointer(h, 20, 1500, 1100); check("  pointeur", max(abs(a - b) for a, b in zip((1500, 1100), g)) <= 1, g); h.send("X", 20); time.sleep(.2)
    start(h, 30, 1500, 900); h.wait(lambda: last(h, 30) == (1500, 900) and len(monitors()) == 1, 4); h.p.kill(); ok = h.wait(lambda: monitors() == before, 5); check("coupure brutale : l'ecran du PC revient", ok, monitors())
elif part == "kill":
    h.close(); e = time.monotonic() + 45; n = 0
    while time.monotonic() < e:
        h = Host(); start(h, 1, random.randrange(900, 2000), random.randrange(700, 1200)); n += 1
        if not h.wait(lambda: h.frames.get(1), 6): break
        if n % 2: resize(h, 1, 1300 + n, 900, 1, n % 4 == 1)
        time.sleep(random.choice([0, .03, .3])); h.p.kill(); time.sleep(random.choice([.3, .6, 1]))
    check(f"{n} coupures brutales", js("1 + 1") == 2 and h.wait(lambda: monitors() == before, 5), monitors())
else:
    random.seed(4); e = time.monotonic() + 40; n = 0; sid = 1; start(h, sid, 1280, 800); h.wait(lambda: h.frames.get(sid), 5)
    while time.monotonic() < e and h.p.poll() is None:
        size = (random.randrange(700, 2600), random.randrange(500, 1600), random.choice([1, 1, 2])); n += 1
        sid = resize(h, sid, *size, random.random() < .7); time.sleep(random.choice([.02, .1, .5]))
        if part == "stress": h.send("M", sid, struct.pack("<ff", random.random() * size[0], random.random() * size[1])); h.key(30)
        if n % (3 if part == "reopen" else 12) == 0 and part != "sizes": h.send("X", sid); time.sleep(random.choice([0, .05, .4])); sid += 1; start(h, sid, *size)
        if n % 25 == 0 and part == 'stress': js("Main.overview.toggle(); 1")
    sid = resize(h, sid, 1444, 890); ok = h.wait(lambda: last(h, sid) == (1444, 890) and [m[:3] for m in monitors()] == [(1444, 890, 1.0)], 6); check(f"{n} tailles au hasard, {sid} ouvertures : la derniere gagne", ok, (last(h, sid), monitors()))
    check("GNOME et l'hote tiennent", h.p.poll() is None and js("1 + 1") == 2); h.close(); check("l'ecran du PC revient", h.wait(lambda: monitors() == before, 5), monitors())
app.terminate(); print(open(OUT + f"/desktop-{part}.log").read()[-1500:]); sys.exit(1 if fails else 0)
