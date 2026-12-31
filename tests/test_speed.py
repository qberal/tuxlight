"""Where the time goes on the Retina screen: slow pictures one by one, then what a resize and a scroll cost."""
import os, sys
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_screen.py")).read(); sys.argv = [sys.argv[0], "speed"] + sys.argv[1:]; exec(src[:src.index('\nif part == "first"')])
screen(h); h.wait(retina, 6); time.sleep(1); w = editor(h); film(h, 2, w); time.sleep(.3)
def slow(a, label):
    fr = h.frames[2][a:]; t0 = fr[0]["cap"] if fr else 0
    print("       lentes:", [(round((f["cap"] - t0) / 1000), round((f["enc"] - f["cap"]) / 1000), f["key"], len(f["data"]) // 1024) for f in fr if f["cap"] and f["enc"] - f["cap"] > 18000][:14])
for size in ((1400, 1040), (2400, 1600), (3024, 1964)):
    a = len(h.frames[2]); t = now(); h.send("R", 2, struct.pack("<HH", *size)); h.wait(lambda: last(h, 2) == size, 3); print(f"     taille {size} en {(now() - t) / 1000:.0f} ms"); slow(a, "")
    time.sleep(1.2); a = len(h.frames[2]); typing(h, 2, f"frappe {size}", 45); slow(a, "")
time.sleep(.8); h.send("r", 2); time.sleep(.25); a = len(h.frames[2]); t = time.monotonic()
for i in range(40): h.send("R", 2, struct.pack("<HH", 1200 + i * 30, 900 + i * 18)); time.sleep(.033)
time.sleep(.3); fr = h.frames[2][a:]; print(f"     bord tire pendant {time.monotonic() - t:.1f} s : {len(set((f['w'], f['h']) for f in fr))} tailles, {len(fr)} images"); stats(fr, "bord tire"); slow(a, "")
print(open(OUT + "/screen-speed.log").read().count(": encoder "), "encodeurs crees"); print("     ", [l.split("encoder ")[1] for l in open(OUT + "/screen-speed.log") if ": encoder " in l])
h.send("R", 2, struct.pack("<HH", 2400, 1600)); time.sleep(1.5); random.seed(1); d = []
for i in range(60):   # a key at any moment, then the first picture filmed after it
    time.sleep(.09 + random.random() * .05); a = len(h.frames[2]); t = now(); h.key(30 + i % 8); f = h.wait(lambda: next((f for f in h.frames[2][a:] if f["cap"] > t), None), 1)
    if f: d.append(((f["cap"] - t) / 1000, (f["rx"] - t) / 1000))
c, r = sorted(x[0] for x in d), sorted(x[1] for x in d); print(f"     touche -> filmee : med {c[len(c)//2]:.1f} ms p95 {c[int(len(c)*.95)]:.1f} ; touche -> envoyee : med {r[len(r)//2]:.1f} ms p95 {r[int(len(r)*.95)]:.1f}   ({monitors()[0][:3]}, TL_HZ={os.environ.get('TL_HZ')})")
app.terminate()
