"""The first drop in a window that has just appeared, behind another one, in a program that has been running for a while (see run-headless.sh)."""
import os, sys
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); exec(src[:src.index('\nopen(OUT')])
T = os.environ["T"]; HOME = os.path.expanduser("~"); N = int((sys.argv[1:] or ["4"])[0])
mine = HOME + f"/.cache/tuxlight/premier dépôt {os.getpid()}.txt"; open(mine, "w").write("x" * 1234); rel = os.path.relpath(mine, HOME)
LOG = OUT + f"/first-{os.getpid()}.log"; open(LOG, "w").close(); src = src.replace("/host.log", f"/first-{os.getpid()}.log"); exec(src[src.index("class Host"):src.index("fails = 0")]); h = Host(TL_TRACE="1"); h.wait(lambda: h.hello)
page = lambda n: f"""<!doctype html><meta charset=utf-8><title>Zone{n} prete</title><body style="height:100vh;margin:0"><script>let k=0,d=0;ondragover=e=>{{e.preventDefault();if(!d)document.title="Zone{n} survol "+ ++k}};ondragleave=e=>{{if(!d)document.title="Zone{n} partie "+k}};ondrop=e=>{{d=1;e.preventDefault();document.title="Zone{n} recu "+[...e.dataTransfer.files].map(f=>f.name+" "+f.size)}}</script>"""
for n in range(N + 1): open(f"{T}/{n}.html", "w").write(page(n))
edge = lambda n, *a: subprocess.Popen(["microsoft-edge", f"--user-data-dir={T}/edge", "--no-first-run", "--no-default-browser-check", "--password-store=basic", "--ozone-platform=wayland", *a, f"file://{T}/{n}.html"], stderr=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
win = lambda word: next((w for w in h.windows if word in w["title"] and not w["popup"]), None)
app = edge(0); w0 = h.wait(lambda: win("Zone0"), 15); check("Edge", bool(w0)); time.sleep(1.5); h.send("O", 1, struct.pack("<Q", w0["id"])); h.wait(lambda: h.frames.get(1)); h.send("F", 1); time.sleep(.5)
def told(key, since, sec=2, only=None): return h.wait(lambda: next(((t, o["drag"][key]) for t, o in h.said if t >= since and "drag" in o and key in o["drag"] and only in (None, o["drag"][key])), None), sec)
for n in range(1, N + 1):
    edge(n, "--new-window"); w = h.wait(lambda: win(f"Zone{n}"), 10)
    if not w: check(f"fenetre {n}", False); continue
    sid = n + 1; time.sleep(1.2); h.send("O", sid, struct.pack("<Q", w["id"])); h.wait(lambda: h.frames.get(sid))
    if n % 2: h.send("F", sid); time.sleep(.2); h.send("F", 1)          # used once, then behind again
    h.send("R", sid, struct.pack("<HH", 1080, 700)); time.sleep(1.5); x, y = 450, 300; hold = (.9, .25)[n // 2 % 2]
    t = time.monotonic(); mark = os.path.getsize(LOG); h.send("M", sid, struct.pack("<ff", x, y)); h.send("d", sid, b"\1" + json.dumps(dict(paths=[rel])).encode())
    k = 0
    while time.monotonic() - t < hold: k += 1; h.send("M", sid, struct.pack("<ff", x + k % 5, y + k % 3)); time.sleep(.016)
    t2 = time.monotonic(); h.send("d", sid, b"\2"); o = told("over", t2, 4); h.wait(lambda: win(f"Zone{n} recu"), 8); late = time.monotonic() - t2; r = win(f"Zone{n}"); a = told("wanted", t, .01, True); s = told("started", t, .01)
    check(f"fenetre {n}, survol {hold}", bool(o and o[1] and "recu" in r["title"]), (r["title"][:20], "parti", s and round((s[0] - t) * 1000), "affiche", round(late * 1000), "a", time.strftime("%H:%M:%S"), "voulu", a and round((a[0] - t) * 1000), "fini", o and (o[1], round((o[0] - t2) * 1000))))
    if "recu" not in r["title"] or not s or s[0] - t > .25: print("".join("      " + l for l in open(LOG).read()[mark:].splitlines(True) if "encode" not in l and "sent" not in l and "capture" not in l)[-2500:])
app.terminate(); os.remove(mine); print("echecs", fails)
if not fails: os.remove(LOG)
sys.exit(1 if fails else 0)
