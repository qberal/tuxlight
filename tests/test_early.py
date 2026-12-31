"""Opening a window the instant it is created must still give a complete, live picture."""
import sys, os; sys.argv = [sys.argv[0]]
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); exec(src[:src.index('open(OUT + "/host.log", "w")')])
h = Host(); h.wait(lambda: h.hello)
for n in range(3):
    seen = {w["id"] for w in h.windows}
    app = subprocess.Popen(["gnome-text-editor", "--standalone"], stderr=subprocess.DEVNULL)
    w = h.wait(lambda: next((w for w in h.windows if w["id"] not in seen and not w["popup"]), None), 8); sid = 10 + n
    print("     au depart:", (w["x"], w["y"], w["w"], w["h"])); h.send("O", sid, struct.pack("<Q", w["id"])); h.send("F", sid); time.sleep(2)
    fr = h.frames.get(sid, []); cur = next(x for x in h.windows if x["id"] == w["id"])
    print("     tailles:", [(f["w"], f["h"], f["cw"], f["ch"]) for f in fr][:12], "fenetre:", (cur["w"], cur["h"]))
    check(f"ouverture immediate {n}", len(fr) >= 1 and (fr[-1]["w"], fr[-1]["h"]) == (cur["w"], cur["h"]), f"{len(fr)} images"); dump(f"tot{n}", fr)
    h.send("O", sid + 50, struct.pack("<Q", w["id"])); h.wait(lambda: h.frames.get(sid + 50)); time.sleep(.5); dump(f"ref{n}", h.frames.get(sid + 50, [])); h.send("X", sid + 50)
    h.send("X", sid); app.terminate(); h.wait(lambda: not any(x["id"] == w["id"] for x in h.windows))
a = len(h.frames[sid]); h.close(); sys.exit(1 if fails else 0)
