"""Several streams opening, closing and drawing at once for 20 s. argv[1]: log name."""
import sys, os; name = sys.argv[1]; sys.argv = [sys.argv[0]]
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); src = src.replace('"/host.log"', f'"/{name}.log"')
open(os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "out", name + ".log"), "w").close(); exec(src[:src.index('\nopen(OUT')])
apps = [subprocess.Popen(["gnome-text-editor", "--standalone"], stderr=subprocess.DEVNULL) for _ in range(2)]
h = Host(); h.wait(lambda: len(h.windows) >= 2, 8); time.sleep(.8); ids = [w["id"] for w in h.windows]; sid = 0; live = []; end = time.monotonic() + 20; rounds = 0
while time.monotonic() < end and h.p.poll() is None:
    for i in range(4): sid += 1; live.append(sid); h.send("O", sid, struct.pack("<Q", ids[i % len(ids)]))
    for i in range(12):   # typing while the pointer crosses every edge, so its shape changes
        h.key(30 + i % 8); h.send("M", live[-1 - i % 3], struct.pack("<ff", (rounds * 53 + i * 97) % 760 - 20, (rounds * 31 + i * 61) % 600 - 20)); time.sleep(.02)
    h.send("R", live[-1], struct.pack("<HH", 700 + (rounds % 5) * 90, 520 + (rounds % 3) * 80)); h.send("I", live[-1])
    while len(live) > 3: h.send("X", live.pop(0))
    rounds += 1
got = sum(1 for s in range(1, sid + 1) if h.frames.get(s))
check(name, h.p.poll() is None, f"{rounds} tours, {got}/{sid} flux avec image, code {h.p.poll()}"); h.close() if h.p.poll() is None else None
check(name + " sortie propre", h.p.poll() == 0, h.p.poll()); [a.terminate() for a in apps]; sys.exit(1 if fails else 0)
