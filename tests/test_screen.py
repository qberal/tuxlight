"""The Retina screen the windows are on while a Mac shows them. usage: test_screen.py first | speed | stress | kill"""
import os, random, sys
part = sys.argv[1]; os.environ["TL_GRACE"] = "3"
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_desktop.py")).read(); exec(src[:src.index("\nh = Host()")].replace("desktop-{part}", "screen-{part}"))
W, H = 3344, 2364
def screen(host, w=W, h_=H, k=2): host.send("D", 0, struct.pack("<HHB", w, h_, k))
def retina(): return [m[:3] for m in monitors()] == [(W, H, 2.0)]
def hz(): return [round(x[3]) for m in bus.call_sync("org.gnome.Mutter.DisplayConfig", "/org/gnome/Mutter/DisplayConfig", "org.gnome.Mutter.DisplayConfig", "GetCurrentState", None, None, 0, 5000, None).unpack()[1] for x in m[1] if x[6].get("is-current")]
def alive(): return js("1 + 1") == 2
def holder(): return bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner", GLib.Variant("(s)", ("io.github.qberal.Tuxlight.Screen",)), None, 0, 3000, None).unpack()[0]
def editor(host): return next((x for x in host.windows if "TextEditor" in x["appId"] and not x["popup"]), None)
def film(host, sid, w): host.send("O", sid, struct.pack("<Q", w["id"])); return host.wait(lambda: host.frames.get(sid), 4)
def typing(host, sid, label, n=60):
    a = len(host.frames[sid])
    for i in range(n): host.key([30, 31, 32, 33, 34, 35, 36, 37][i % 8]); time.sleep(.033)
    time.sleep(.2); stats(host.frames[sid][a:], label); return len(host.frames[sid]) - a
h = Host(); h.wait(lambda: editor(h), 8); time.sleep(.6); before = monitors(); w0 = editor(h); print("     depart", before, h.scales, (w0["w"], w0["h"]))
if part == "first":
    check("echelle annoncee d'abord", h.scales == [1.0], h.scales); film(h, 1, w0)
    t = now(); screen(h); ok = h.wait(retina, 6); check("ecran Retina", ok, (monitors(), f"{(now() - t) / 1000:.0f} ms")); check("echelle annoncee", h.wait(lambda: h.scales[-1] == 2.0, 2), h.scales)
    ok = h.wait(lambda: editor(h)["w"] >= 2 * w0["w"] - 4, 3); w = editor(h); check("la fenetre a deux fois plus de pixels", ok, ((w0["w"], w0["h"]), (w["w"], w["h"])))
    h.send("X", 1); f = film(h, 2, w); time.sleep(.5); check("filmee en Retina", f and (last(h, 2)) == (w["w"], w["h"]), last(h, 2)); dump("retina", h.frames[2])
    f0 = js("global.get_window_actors().map(a => a.meta_window).filter(w => w.get_wm_class()?.includes('TextEditor')).map(w => { const f = w.get_frame_rect(); return [f.x, f.y]; })[0]")
    for p in ((20, 60), (w["w"] // 2, w["h"] // 2), (w["w"] - 9, w["h"] - 9)): g = pointer(h, 2, *p); check(f"pointeur {p}", max(abs(f0[i] + p[i] - g[i]) for i in (0, 1)) <= 2, (f0, g))
    h.click(2, w["w"] // 2, w["h"] // 2); time.sleep(.3); check("curseur reconnu", h.shapes and h.shapes[-1] in ("text", "xterm"), h.shapes[-4:]); check("frappe -> images", typing(h, 2, "frappe") > 20)
    h.send("R", 2, struct.pack("<HH", 2400, 1600)); check("redimensionner", h.wait(lambda: last(h, 2) == (2400, 1600), 3), last(h, 2)); typing(h, 2, "frappe 2400x1600")
    h.send("R", 2, struct.pack("<HH", 3024, 1964)); ok = h.wait(lambda: last(h, 2) == (3024, 1964), 3); w = editor(h); check("aussi grande que l'ecran du Mac, sans astuce", ok and not w["big"] and not w["maximized"], (last(h, 2), w["big"], w["maximized"])); typing(h, 2, "frappe 3024x1964")
    h2 = Host(); h2.wait(lambda: h2.windows); screen(h2); time.sleep(.5); check("une seconde app : meme ecran", retina() and h2.scales == [2.0], h2.scales)
    h.p.kill(); time.sleep(1); check("coupure brutale : l'ecran reste", retina()); h2.p.kill(); time.sleep(1.5); check("les deux : il reste encore", retina())
    h = Host(); h.wait(lambda: h.windows); check("reconnexion : deja en Retina", h.scales == [2.0], h.scales); screen(h); time.sleep(3.5); check("  il est garde", retina())
    start(h, 9, 1600, 1000, 1); check("mode Bureau : il laisse la place", h.wait(lambda: h.frames.get(9), 8) and h.wait(lambda: [m[:3] for m in monitors()] == [(1600, 1000, 1.0)], 4), monitors())
    h.send("X", 9); screen(h); check("retour aux fenetres", h.wait(retina, 8), monitors())
    screen(h, 0, 0, 0); check("reglage coupe : l'ecran du PC revient", h.wait(lambda: monitors() == before, 6), monitors())
    screen(h); h.wait(retina, 6); h.close(); time.sleep(1); check("apres le depart du Mac", retina()); check("  puis l'ecran du PC revient", Host.wait(h, lambda: monitors() == before, 8), monitors()); time.sleep(1.3); check("  et le gardien s'en va", not holder(), holder())
else:
    random.seed(int(sys.argv[2]) if len(sys.argv) > 2 else 5); e = time.monotonic() + 42; n = 0; hosts = [h]
    while time.monotonic() < e and alive():
        n += 1; x = random.choice(hosts)
        if x.p.poll() is not None: hosts.remove(x); hosts = hosts or [Host()]; continue
        a = random.random(); w = editor(x)
        if a < .3: screen(x, random.choice([W, W, W + 200]), random.choice([H, H, H + 100]), random.choice([2, 2, 2, 1]))
        elif a < .4: screen(x, 0, 0, 0)
        elif a < .55 and w: x.send("O", n + 10, struct.pack("<Q", w["id"]))
        elif a < .65 and w: x.send("R", n, struct.pack("<HH", random.randrange(500, 2600), random.randrange(400, 1900)))
        elif a < .72: start(x, n + 10, random.randrange(900, 2600), random.randrange(700, 1600), random.choice([1, 2])); time.sleep(random.choice([.05, .6])); x.send("X", n + 10)
        elif a < (.9 if part == "kill" else .78): x.p.kill(); hosts.remove(x); hosts.append(Host())
        elif a < .95 and len(hosts) < 3: hosts.append(Host())
        time.sleep(random.choice([0, .03, .15, .5]))
    check(f"{n} evenements", alive(), monitors())
    for x in hosts: x.p.kill()
    check("l'ecran du PC revient", alive() and Host.wait(h, lambda: monitors() == before, 14), monitors())
app.terminate(); print(open(OUT + f"/screen-{part}.log").read()[-900:]); sys.exit(1 if fails else 0)
