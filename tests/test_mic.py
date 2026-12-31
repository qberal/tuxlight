"""The Mac's microphone on the PC: a recorder of the PC gets what the Mac sends, and the Mac only listens meanwhile.
This is the real sound service: the microphone of the test is below all the others (TL_MIC_LAST), so nobody else takes it."""
import math, os
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); src = src.replace('"/host.log"', '"/mic.log"').replace('elif t == b"T"', 'elif t == b"U": s.asked.append((time.monotonic(), d[0]))\n            elif t == b"T"'); exec(src[:src.index('\nopen(OUT')])
open(OUT + "/mic.log", "w").close(); T = os.environ["T"]; Host.asked = []
def nodes(): return {o["info"]["props"].get("node.name"): o["info"]["props"] for o in json.JSONDecoder().raw_decode(subprocess.run(["pw-dump"], capture_output=True, text=True).stdout.strip())[0] if (o.get("info") or {}).get("props", {}).get("media.class") == "Audio/Source"}
h = Host(TL_MIC_LAST="1"); h.wait(lambda: h.hello, 8); mine = f"tuxlight-mic-{h.p.pid}"
check("pas de micro sans offre", mine not in nodes()); h.send("m", 0, b"\1"); p = h.wait(lambda: nodes().get(mine), 3); check("micro visible", bool(p) and p.get("node.description") == "Micro du Mac", p and p.get("node.description"))
time.sleep(.5); check("personne n'enregistre : le Mac n'ecoute pas", h.asked == [], h.asked)
def speak(sec, jitter=False, rate=1.0):
    """What the Mac sends: 440 Hz by packets of 512, in bursts if asked."""
    n, t0, late = 0, time.monotonic(), []
    while (now_ := time.monotonic() - t0) < sec:
        while n < now_ * 48000 * rate: late.append(struct.pack("<512h", *[int(8000 * math.sin(2 * math.pi * 440 * (n + i) / 48000)) for i in range(512)])); n += 512
        if not jitter or int(now_ * 1000) % 60 < 25:
            for x in late: h.send("U", 0, x)
            late.clear()
        time.sleep(.004)
def record(name, sec, **how):
    f = f"{T}/{name}.raw"; r = subprocess.Popen(["pw-record", "--target", mine, "--rate", "48000", "--channels", "1", "--format", "s16", f], stderr=subprocess.DEVNULL); n = len(h.asked); t = time.monotonic()
    ok = h.wait(lambda: len(h.asked) > n and h.asked[-1][1] == 1, 3); print(f"     demande au Mac en {(h.asked[-1][0] - t) * 1000 if ok else -1:.0f} ms"); check(name + " : le Mac est prevenu", bool(ok))
    speak(sec, **how); r.terminate(); r.wait(); d = open(f, "rb").read(); d = d[len(d) % 2 + (44 if d[:4] == b"RIFF" else 0):]; return struct.unpack(f"<{len(d) // 2}h", d)
def judge(name, v, holes=0):
    first = next((i for i, x in enumerate(v) if abs(x) > 500), len(v)); v = v[first:]; body = v[:max(0, len(v) - 4800)]
    hz = sum(a < 0 <= b for a, b in zip(body, body[1:])) * 48000 / max(1, len(body)); quiet = sum(1 for i in range(0, len(body) - 480, 480) if max(map(abs, body[i:i + 480])) < 500); top = max(map(abs, body), default=0)
    where = [i // 48 for i in range(0, len(body) - 480, 480) if max(map(abs, body[i:i + 480])) < 500]; print('     silences a (ms) :', where) if where else None
    check(name, abs(hz - 440) < 8 and 7000 < top < 9000 and quiet <= holes, f"{hz:.1f} Hz, amplitude {top}, {len(body) / 48000:.1f} s, {quiet * 10} ms de trous")
judge("son regulier", record("regulier", 4)); h.wait(lambda: h.asked[-1][1] == 0, 7); check("fini : le Mac n'ecoute plus", h.asked[-1][1] == 0, h.asked[-1:])
judge("reseau par a-coups", record("a-coups", 6, jitter=True), 12)
judge("horloge du Mac plus rapide de 0,1 %", record("rapide", 6, rate=1.001))
h.wait(lambda: h.asked[-1][1] == 0, 7); h.send("m", 0, b"\0"); check("offre retiree", bool(h.wait(lambda: mine not in nodes(), 3))); h.send("m", 0, b"\1"); h.wait(lambda: mine in nodes(), 3)
h.close(); time.sleep(.4); check("plus de micro sans le Mac", mine not in nodes()); check("sortie propre", h.p.poll() == 0, h.p.poll()); print(open(OUT + "/mic.log").read()[-700:]); sys.exit(1 if fails else 0)
