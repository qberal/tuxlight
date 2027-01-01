"""End-to-end check of tuxlight inside the isolated GNOME (see run-headless.sh)."""
import json, os, queue, statistics as st, struct, subprocess, sys, threading, time
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); OUT = os.path.join(ROOT, "out"); os.makedirs(OUT, exist_ok=True)
now = lambda: time.clock_gettime_ns(time.CLOCK_MONOTONIC) // 1000

def pieces(d):
    out = {}
    while d: k, n = struct.unpack_from("<BI", d); out[k] = d[5:5 + n]; d = d[5 + n:]
    return out

class Host:
    def __init__(s, **env):
        s.p = subprocess.Popen([ROOT + "/linux/target/release/tuxlight", "host"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=open(OUT + "/host.log", "a"), env={**os.environ, **env})
        s.shapes, s.said, s.sound, s.copied, s.scales = [], [], [], [], []; s.windows, s.frames, s.masks, s.cursor, s.ended, s.cursors, s.grabs, s.q, s.hello = [], {}, {}, {}, set(), 0, [], queue.Queue(), None
        threading.Thread(target=s.read, daemon=True).start()
    def read(s):
        f = s.p.stdout
        s.coming = []
        while len(h := f.read(9)) == 9:
            n, t, sid = struct.unpack("<IcI", h); d = f.read(n)
            if t == b"H": s.hello = json.loads(d)
            elif t == b"W": s.windows = json.loads(d)
            elif t in b"Cc": s.cursors += 1; s.shapes.append(d.decode() if t == b"c" else "?"); s.cursor[sid] = s.shapes[-1]
            elif t == b"J": s.said.append((time.monotonic(), json.loads(d)))
            elif t == b"s": s.sound.append(d)
            elif t == b"T": s.copied.append(pieces(d))
            elif t == b"i": s.coming.append((len(s.copied), d))
            elif t == b"L": s.masks[sid] = d
            elif t == b"D": s.scales.append(struct.unpack("<f", d)[0])
            elif t == b"E": s.ended.add(sid)
            elif t == b"G": s.grabs.append(struct.unpack("<QB", d))
            elif t == b"V":
                key, w, h_, cw, ch, seq, cap, enc = struct.unpack_from("<BHHHHIQQ", d)
                s.frames.setdefault(sid, []).append(dict(key=key, w=w, h=h_, cw=cw, ch=ch, cap=cap, enc=enc, rx=now(), data=d[29:]))
                s.send("a", sid, struct.pack("<I", seq))
    def send(s, t, sid=0, d=b""):
        try: s.p.stdin.write(struct.pack("<IcI", len(d), t.encode(), sid) + d); s.p.stdin.flush()
        except (ValueError, BrokenPipeError): pass  # closing
    def wait(s, cond, sec=4):
        e = time.monotonic() + sec
        while time.monotonic() < e:
            if (v := cond()): return v
            time.sleep(0.002)
    def click(s, sid, x, y):
        s.send("M", sid, struct.pack("<ff", x, y)); time.sleep(.04)
        for d in (1, 0): s.send("B", 0, struct.pack("<IB", 0x110, d)); time.sleep(.03)
    def json(s, **o): s.send("J", 0, json.dumps(o).encode())
    def heard(s, key, sec=3, since=0): return s.wait(lambda: next((o for t, o in s.said if key in o and t >= since), None), sec)
    def right(s, sid, x, y):
        s.send("M", sid, struct.pack("<ff", x, y)); time.sleep(.04)
        for d in (1, 0): s.send("B", 0, struct.pack("<IB", 0x111, d)); time.sleep(.02)
    def key(s, c):
        for d in (1, 0): s.send("K", 0, struct.pack("<IB", c, d))
    def close(s):
        s.p.stdin.close()
        try: s.p.wait(3)
        except subprocess.TimeoutExpired:
            print("!! host did not exit by itself"); print(subprocess.run(["gdb", "-p", str(s.p.pid), "-batch", "-ex", "thread apply all bt 9"], capture_output=True, text=True).stdout[-5000:]); s.p.kill()

fails = 0
def check(name, ok, info=""):
    global fails; fails += not ok; print(("ok   " if ok else "ECHEC"), name, info)
def stats(fr, label):
    lat = sorted((f["enc"] - f["cap"]) / 1000 for f in fr)
    if lat: print(f"     {label}: {len(lat)} images, capture->encodee ms med={st.median(lat):.1f} p95={lat[int(.95*(len(lat)-1))]:.1f} max={lat[-1]:.1f}, {sum(len(f['data']) for f in fr)/len(fr)/1024:.1f} Kio/image")
def dump(name, fr): open(f"{OUT}/{name}.h265", "wb").write(b"".join(f["data"] for f in fr))

open(OUT + "/host.log", "w").close()
app = subprocess.Popen(["gnome-text-editor", "--standalone"], stderr=subprocess.DEVNULL)
h = Host(); check("bonjour + extension", h.wait(lambda: h.hello) == {"protocol": 2, "extension": True}, h.hello)
w = h.wait(lambda: next((w for w in h.windows if "TextEditor" in w["appId"]), None), 8); check("fenetre listee", bool(w), w)
time.sleep(.6); t = now(); h.send("O", 1, struct.pack("<Q", w["id"])); f = h.wait(lambda: h.frames.get(1))
check("premiere image", bool(f), f and f"{(f[0]['rx']-t)/1000:.0f} ms, key={f[0]['key']}, {f[0]['w']}x{f[0]['h']}")
check("ombre retiree", f and (f[0]["w"], f[0]["h"]) == (w["w"], w["h"]), (w["w"], w["h"]))
def outline(sid, w):
    m, px = h.masks.get(sid), []
    if m:
        for i in range(4, len(m), 3): n, v = struct.unpack_from("<HB", m, i); px += [v] * n
    W, H = w["w"], w["h"]; check("contour du menu", len(px) == W * H and px[0] == 0 and px[-1] == 0 and px[W * (H // 2) + W // 2] == 255, m and f"{len(m)} octets, {W}x{H}, coin {px[:8]}")
def typing(host, sid, label, n=60):
    a = len(host.frames[sid]); 
    for i in range(n): host.key([30, 31, 32, 33, 34, 35, 36, 37][i % 8]); time.sleep(.033)
    time.sleep(.2); stats(host.frames[sid][a:], label); return len(host.frames[sid]) - a
check("frappe -> images", typing(h, 1, "frappe") > 20)
t = now(); h.click(1, w["w"] - 63, 23); p = h.wait(lambda: next((x for x in h.windows if x["popup"]), None)); check("menu liste", bool(p), p and (p["parent"] == w["id"], p["w"], p["h"]))
if p:
    t = now(); h.send("O", 2, struct.pack("<Q", p["id"])); f = h.wait(lambda: h.frames.get(2)); check("image du menu", bool(f), f and f"{(f[0]['rx']-t)/1000:.0f} ms, {f[0]['w']}x{f[0]['h']}")
    time.sleep(.4); dump("menu", h.frames.get(2, [])); outline(2, p); check("pas de contour pour une fenetre", 1 not in h.masks); h.key(1); check("menu ferme", bool(h.wait(lambda: not any(x["popup"] for x in h.windows)))); h.send("X", 2)
a = len(h.frames[1]); h.send("R", 1, struct.pack("<HH", 1100, 800)); check("redimensionner", bool(h.wait(lambda: h.frames[1][-1]["w"] == 1100 and h.frames[1][-1]["h"] == 800)), [(f["w"], f["h"]) for f in h.frames[1][a:]][-3:])
h.click(1, 300, 300); h.send("n", 1, b"\1"); time.sleep(1.1); n = typing(h, 1, "cachee"); check("cachee : cinq images par seconde", 8 <= n <= 14, n)
t = now(); h.send("R", 1, struct.pack("<HH", 1000, 700)); check("cachee, une autre taille : sans attendre", bool(h.wait(lambda: h.frames[1][-1]["w"] == 1000 and h.frames[1][-1]["h"] == 700, .7)), f"{(now()-t)/1000:.0f} ms")
a = len(h.frames[1]); t = now(); h.send("n", 1, b"\0"); n = typing(h, 1, "regardee"); check("regardee de nouveau : tout de suite, et toutes", n > 20 and h.frames[1][a]["rx"] - t < 300_000, n and f"{n}, la premiere apres {(h.frames[1][a]['rx']-t)/1000:.0f} ms")
h.key(48); time.sleep(.4); dump("fenetre", h.frames[1]); check("curseur recu", h.cursors > 0, h.cursors)
a = len(h.grabs); h.send("M", 1, struct.pack("<ff", 550, 20)); time.sleep(.05); h.send("B", 0, struct.pack("<IB", 0x110, 1)); time.sleep(.05)
for i in range(12): h.send("M", 1, struct.pack("<ff", 550 + i * 3, 20)); time.sleep(.01)
check("glisser la barre de titre signale", bool(h.wait(lambda: len(h.grabs) > a, 1)), h.grabs[a:]); h.send("B", 0, struct.pack("<IB", 0x110, 0))
h.close(); time.sleep(.2)
for label, env in (("4:2:0 dmabuf", {"TL_420": "1"}), ("4:4:4 memoire CPU", {"TL_SHM": "1"})):
    g = Host(**env); g.wait(lambda: g.windows); g.send("O", 1, struct.pack("<Q", w["id"])); ok = g.wait(lambda: g.frames.get(1)); check(label, bool(ok))
    if ok: time.sleep(.3); g.click(1, 300, 300); check(label + " frappe", typing(g, 1, label, 45) > 15)
    g.close(); time.sleep(.2)
# A Mac that answers late gets coarse pictures; then it says nothing, as when it sleeps: the PC waits, and does not turn round and round meanwhile.
g = Host(TL_TRACE="1"); g.wait(lambda: g.windows); g.send("O", 1, struct.pack("<Q", w["id"])); g.wait(lambda: g.frames.get(1)); g.click(1, 300, 300)
say, kept = g.send, []; g.send = lambda t, *a: kept.append((time.monotonic(), a)) if t == "a" else say(t, *a)
def coarse(): l = [l for l in open(OUT + "/host.log") if " coarser" in l][-1:]; return l and ", 0 coarser" not in l[0]
for i in range(300):
    g.key(30 + i % 8); time.sleep(.033)
    if coarse(): break
    while kept and time.monotonic() - kept[0][0] > .3: say("a", *kept.pop(0)[1])
def turns(): return sum(int(s.split("\nvoluntary_ctxt_switches:")[1].split()[0]) for s in (open(t.path + "/status").read() for t in os.scandir(f"/proc/{g.p.pid}/task")) if s.startswith("Name:\tencode"))
time.sleep(1.5); n = turns(); time.sleep(1); n = turns() - n; check("Mac muet : le PC attend sans tourner", n < 3000, f"{n} reveils en 1 s, " + (f"grossiere apres {i} touches" if coarse() else "RIEN DE PROUVE : jamais grossiere")); g.close()
app.terminate(); print("--- journal"); print(open(OUT + "/host.log").read()[-2500:]); sys.exit(1 if fails else 0)
