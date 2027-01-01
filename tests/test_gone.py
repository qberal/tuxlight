"""A Mac that vanishes without hanging up: SSH still looks open, nothing comes any more. The PC side has to leave by itself, and only then."""
import os
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); src = src.replace('"/host.log"', '"/gone.log"'); exec(src[:src.index('\nopen(OUT')])
open(OUT + "/gone.log", "w").close()
a, b = Host(TL_QUIET="4"), Host(TL_QUIET="4", TL_NET="0"); a.wait(lambda: a.hello, 8); b.wait(lambda: b.hello, 8); t = time.monotonic()
while time.monotonic() - t < 8: b.send("P", 0, struct.pack("<Q", 1)); time.sleep(1)
check("sans nouvelles : partie d'elle-meme", a.p.poll() == 0, a.p.poll()); check("un mot par seconde : toujours la", b.p.poll() is None, b.p.poll())
b.p.stdin.close(); b.wait(lambda: b.p.poll() is not None, 3); check("raccroche : partie aussitot", b.p.poll() == 0, b.p.poll())
# A share that ends late does not take the place of the one that came after it.
s = os.environ["T"] + "/files"; share = lambda: subprocess.Popen([ROOT + "/linux/target/release/tuxlight", "share", s, os.environ["T"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
old = share(); old.stdout.readline(); new = share(); new.stdout.readline(); old.stdin.close(); old.wait(3); check("partage : le nouveau garde sa place", os.path.exists(s)); new.stdin.close(); new.wait(3); check("partage : range en partant", not os.path.exists(s))
sys.exit(1 if fails else 0)
