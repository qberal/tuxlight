"""A window is given the keyboard, or the mouse of the Mac leaves another one, just while a drag starts over it (see run-headless.sh)."""
import os, sys
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); exec(src[:src.index('\nopen(OUT')])
T = os.environ["T"]; HOME = os.path.expanduser("~")
mine = HOME + f"/.cache/tuxlight/dépôt {os.getpid()}.txt"; open(mine, "w").write("x" * 1234); rel = os.path.relpath(mine, HOME); os.environ["TL_GIVE"] = mine
LOG = OUT + f"/race-{os.getpid()}.log"; open(LOG, "w").close(); src = src.replace("/host.log", f"/race-{os.getpid()}.log"); exec(src[src.index("class Host"):src.index("fails = 0")]); h = Host(TL_TRACE="1"); h.wait(lambda: h.hello)
win = lambda word: next((w for w in h.windows if word in w["title"] and not w["popup"]), None)
def told(key, since, sec=2): return h.wait(lambda: next(((t, o["drag"][key]) for t, o in h.said if t >= since and "drag" in o and key in o["drag"]), None), sec)
other = subprocess.Popen(["gnome-text-editor", "--standalone"], stderr=subprocess.DEVNULL); o0 = h.wait(lambda: next((w for w in h.windows if "TextEditor" in w["appId"]), None), 10); check("autre fenetre", bool(o0))
app = subprocess.Popen(["gjs", ROOT + "/tests/drops.js"], stderr=subprocess.DEVNULL); w = h.wait(lambda: win("Depots"), 10); check("fenetre", bool(w)); time.sleep(.5)
for sid, x in ((1, w), (2, o0)): h.send("O", sid, struct.pack("<Q", x["id"])); h.wait(lambda: h.frames.get(sid))
X, Y = w["w"] * .75, w["h"] * .5; bad = 0; slow = []
for order in ("F", "l", "Fl"):
    for ms in (-60, -30, -10, -3, 0, 3, 8, 14, 20, 30, 45, 70, 120):
        h.send("F", 2); time.sleep(.25); mark = os.path.getsize(LOG)
        def push(): [h.send(c, 1) if c == "F" else h.send(c, 0) for c in order]
        if ms < 0: push(); time.sleep(-ms / 1000)
        h.send("M", 1, struct.pack("<ff", X, Y)); t = time.monotonic(); h.send("d", 1, b"\1" + json.dumps(dict(paths=[rel])).encode()); done = ms < 0; k = 0
        while time.monotonic() - t < .35:
            if not done and time.monotonic() - t >= ms / 1000: push(); done = True
            k += 1; h.send("M", 1, struct.pack("<ff", X + k % 3, Y)); time.sleep(.004)
        t2 = time.monotonic(); h.send("d", 1, b"\2"); o = told("over", t2, 7); s = told("started", t, .01); good = bool(o and o[1]); bad += not good
        if not good or not s or s[0] - t > .2:
            check(f"{order} a {ms} ms", good, ("parti", s and round((s[0] - t) * 1000), "fini", o and (o[1], round((o[0] - t) * 1000)))); print("".join("      " + l for l in open(LOG).read()[mark:].splitlines(True) if "drag" in l and "dragged" not in l))
        slow.append(round((s[0] - t) * 1000) if s else None); time.sleep(.1)
    check(f"{order} pendant le depart", not bad)
app.terminate(); other.terminate(); os.remove(mine); os.remove(LOG); print("departs en ms :", slow); print("echecs", fails); sys.exit(1 if fails else 0)
