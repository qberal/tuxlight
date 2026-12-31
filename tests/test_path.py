"""Where a key spends its time between the host and the picture: shell, app, damage, film."""
import os, sys
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_screen.py")).read(); sys.argv = [sys.argv[0], "path"]; exec(src[:src.index('\nif part == "first"')])
screen(h); h.wait(retina, 6); print('     frequence', hz()); time.sleep(.8); w = editor(h); film(h, 2, w); time.sleep(.5); h.click(2, 600, 500); time.sleep(.5)
js("""global._t = []; const G = imports.gi.GLib, now = n => global._t.push([n, G.get_monotonic_time()]);
global._c = global.stage.connect('captured-event', (s, e) => { if (e.type() === imports.gi.Clutter.EventType.KEY_PRESS) now('stage'); return false; });
const w = global.get_window_actors().find(a => a.meta_window.get_wm_class()?.includes('TextEditor')); w.connect('damaged', () => now('damaged'));
global.stage.connect('before-update', () => now('update')); global.stage.connect('after-paint', () => now('paint')); 1""")
rows = []
for how in ("touche+relache",):
    res = []
    for i in range(25):
        time.sleep(.11 + random.random() * .04); js("global._t = []; 1"); time.sleep(.02); a = len(h.frames[2]); t = now()
        if how == "touche seule": h.send("K", 0, struct.pack("<IB", 30 + i % 8, 1))
        else: h.key(30 + i % 8)
        f = h.wait(lambda: next((f for f in h.frames[2][a:] if f["cap"] > t), None), 1); time.sleep(.03)
        if how == "touche seule": h.send("K", 0, struct.pack("<IB", 30 + i % 8, 0))
        ev = [(n, round((x - t) / 1000, 1)) for n, x in js("global._t") if x > t]
        if f: res.append((next((x for n, x in ev if n == "stage"), None), next((x for n, x in ev if n == "damaged"), None), (f["cap"] - t) / 1000, (f["rx"] - t) / 1000)); sample = ev
    for k, n in enumerate(("arrivee dans GNOME", "app redessinee", "filmee", "envoyee")): v = sorted(r[k] for r in res if r[k] is not None); print(f"     {how} | {n}: med {v[len(v)//2]:.1f} p95 {v[int(len(v)*.95)]:.1f}" if v else f"     {how} | {n}: ?")
    print("      ", sample[:16])
app.terminate()
