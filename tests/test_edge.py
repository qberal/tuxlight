"""A key in Edge until its picture is filmed and sent, on the Retina screen. TL_HZ: how fast that screen is."""
import os, sys
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_screen.py")).read(); sys.argv = [sys.argv[0], "edge" + os.environ.get("TL_HZ", "")]; exec(src[:src.index("h = Host(); h.wait(lambda: editor(h), 8)")].replace('app = subprocess.Popen(["gnome-text-editor", "--standalone"], stderr=subprocess.DEVNULL)', "app = None"))
h = Host(); h.wait(lambda: h.hello); screen(h); h.wait(retina, 6); print('     frequence', hz())
page = "data:text/html,<body style='margin:0;font:16px sans-serif'><textarea autofocus style='width:98vw;height:300px'></textarea>" + "<p>Une ligne de texte pour defiler, avec quelques mots de plus.</p>" * 400
page = os.environ.get("TL_PAGE") or page
app = subprocess.Popen(["microsoft-edge", f"--user-data-dir={os.environ['T']}/edge", "--no-first-run", "--no-default-browser-check", "--password-store=basic", *os.environ.get("TL_EDGE", "").split(), "--ozone-platform=wayland", page], stderr=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
w = h.wait(lambda: next((x for x in h.windows if "edge" in x["appId"].lower() and not x["popup"] and x["w"] > 600), None), 15); check("Edge", bool(w), w and (w["w"], w["h"]))
time.sleep(1.5); film(h, 2, w); h.send("F", 2); h.send("R", 2, struct.pack("<HH", 2400, 1600)); time.sleep(1.5); h.click(2, 700, 400); time.sleep(.5); random.seed(1); d = []
for i in range(60):
    time.sleep(.09 + random.random() * .05); a = len(h.frames[2]); t = now(); h.key(30 + i % 8); f = h.wait(lambda: next((f for f in h.frames[2][a:] if f["cap"] > t), None), 1)
    if f: d.append(((f["cap"] - t) / 1000, (f["rx"] - t) / 1000))
c, r = sorted(x[0] for x in d), sorted(x[1] for x in d)
if d: print(f"     Edge, TL_HZ={os.environ.get('TL_HZ')} : {len(d)} touches, filmee med {c[len(c)//2]:.1f} ms p95 {c[int(len(c)*.95)]:.1f} ; envoyee med {r[len(r)//2]:.1f} ms p95 {r[int(len(r)*.95)]:.1f}")
h.send("M", 2, struct.pack("<ff", 1200, 1300)); time.sleep(.2); a = len(h.frames[2]); t = time.monotonic()
for i in range(150): h.send("A", 2, struct.pack("<ffB", 0, 14 * (1 if i < 100 else -1), 4)); time.sleep(.0083)
e = time.monotonic() - t; time.sleep(.2); fr = [f for f in h.frames[2][a:] if f["cap"]]; g = sorted((y["cap"] - x["cap"]) / 1000 for x, y in zip(fr, fr[1:]))
print(f"     defilement : {len(fr) / e:.0f} images/s, ecart med {g[len(g)//2]:.1f} p95 {g[int(len(g)*.95)]:.1f} max {g[-1]:.1f} ms"); stats(fr, "defilement")
app.terminate(); time.sleep(.5); app.kill()
