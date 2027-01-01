"""PipeWire restarted while a window is open: the host has to leave, since nothing comes any more, and the next one has to give pictures. With a PipeWire of its own, without devices: not the one of the PC."""
import sys, os; sys.argv = [sys.argv[0]]
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); exec(src[:src.index('open(OUT + "/host.log", "w")')])
D = os.environ["T"] + "/run"; own = {"PIPEWIRE_RUNTIME_DIR": D}; env = {**os.environ, **own}; running = []
subprocess.run(["gdbus", "call", "--session", "-d", "org.gnome.Shell", "-o", "/org/gnome/Shell", "-m", "org.gnome.Shell.Eval", f'imports.gi.GLib.setenv("PIPEWIRE_RUNTIME_DIR", "{D}", true)'], capture_output=True)
def start():
    running.append(subprocess.Popen(["pipewire"], env=env)); e = time.monotonic() + 5
    while not os.path.exists(D + "/pipewire-0") and time.monotonic() < e: time.sleep(.02)
    running.append(subprocess.Popen(["wireplumber", *(["-p", "policy"] if not os.path.exists("/usr/share/wireplumber/policy.conf") else ["-c", "policy.conf"])], env=env)); time.sleep(.5)
def stop():
    for p in reversed(running): p.terminate(); p.wait()
    running.clear()
def moving(h, sid):
    """Something typed gives pictures."""
    n = len(h.frames.get(sid, []))
    for i in range(120):
        h.key(30 + i % 8); time.sleep(.05)
        if len(h.frames.get(sid, [])) > n + 5: return True
    return False

start(); app = subprocess.Popen(["gnome-text-editor", "--standalone"], stderr=subprocess.DEVNULL)
h = Host(**own); w = h.wait(lambda: next((w for w in h.windows if "TextEditor" in w["appId"]), None), 8); h.send("O", 1, struct.pack("<Q", w["id"])); h.wait(lambda: h.frames.get(1)); h.send("F", 1); time.sleep(.5)
check("images avant", moving(h, 1))
stop(); start(); t = time.monotonic()
try: h.p.wait(5)
except subprocess.TimeoutExpired: pass
check("l'hote s'en va", h.p.poll() is not None, f"{time.monotonic() - t:.1f} s apres le retour de PipeWire" if h.p.poll() is not None else f"images ensuite : {bool(moving(h, 1))}")
if h.p.poll() is None: h.p.kill()
g = Host(**own); g.wait(lambda: g.windows); g.send("O", 1, struct.pack("<Q", w["id"])); g.wait(lambda: g.frames.get(1)); g.send("F", 1); time.sleep(.5)
check("images apres, avec le suivant", moving(g, 1)); a = time.monotonic(); g.close(); check("un hote normal ne s'en va que quand on le lui dit", g.p.returncode == 0 and time.monotonic() - a < 3)
stop(); app.terminate(); sys.exit(1 if fails else 0)
