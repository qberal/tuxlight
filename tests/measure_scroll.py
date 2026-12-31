"""How many pixels a page scrolls per unit sent. Joins the lasting session (session.sh) with page.html open."""
import os, sys, re
HERE = os.path.dirname(os.path.abspath(__file__))
for l in open(HERE + "/../out/session.env"): k, v = l.strip().split("=", 1); os.environ[k] = v
src = open(HERE + "/test_host.py").read().replace('"/host.log"', '"/scroll.log"'); exec(src[:src.index('\nopen(OUT')])
h = Host(**({"TL_RAW_SCROLL": "1"} if "--raw" in sys.argv else {}))   # without --raw every ratio should be close to 1
for sid, name in enumerate(("gtk4", "gtk3", "Edge"), 1):
    w = h.wait(lambda: next((w for w in h.windows if name in w["title"]), None), 3)
    if not w: print(name, "absent"); continue
    h.send("O", sid, struct.pack("<Q", w["id"])); h.wait(lambda: h.frames.get(sid)); h.send("F", sid); time.sleep(.4); h.send("M", sid, struct.pack("<ff", 300, 400)); time.sleep(.2)
    pos = lambda: int((re.search(r"defile (\d+)", next(x["title"] for x in h.windows if x["id"] == w["id"])) or [0, 0])[1])
    def go(dy, n, src, label):
        a = pos()
        for _ in range(n): h.send("A", sid, struct.pack("<ffB", 0, dy, src)); time.sleep(.012)
        if src == 4: time.sleep(.1); h.send("A", sid, struct.pack("<ffB", 0, 0, 5))
        time.sleep(1.2); print(f"{name} {label}: envoye {dy*n:g}, defile {pos()-a} px, rapport {(pos()-a)/(dy*n):.2f}", flush=True)
    go(-5000, 6, 2, "retour en haut"); go(40, 3, 2, "molette"); go(4, 50, 4, "trackpad"); go(20, 15, 4, "trackpad vif")
h.close()
