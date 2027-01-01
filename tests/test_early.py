"""Opening a window the instant it is created must still give a complete, live picture."""
import sys, os; sys.argv = [sys.argv[0]]
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); exec(src[:src.index('open(OUT + "/host.log", "w")')])
# PipeWire loses the first picture of a window when our thread that talks to it is late. Here it is at every turn, by 20 ms, and nothing moves in the windows.
late = OUT + "/late.so"; subprocess.run(["cc", "-shared", "-fPIC", "-xc", "-", "-o", late, "-ldl"], check=True, text=True, input="""#define _GNU_SOURCE
#include <dlfcn.h>
#include <pthread.h>
#include <string.h>
#include <sys/epoll.h>
#include <unistd.h>
int epoll_wait(int fd, struct epoll_event *e, int n, int t) {
  static __thread int turns; char name[16] = ""; pthread_getname_np(pthread_self(), name, 16);   // the thread of PipeWire's own has the same name, until its first turn
  if (turns++ && !strcmp(name, "pipewire")) usleep(20000);
  return ((int (*)(int, struct epoll_event *, int, int))dlsym(RTLD_NEXT, "epoll_wait"))(fd, e, n, t); }""")
still = subprocess.Popen([sys.executable, "-c", """import gi; gi.require_version("Gtk", "4.0"); from gi.repository import Gtk
a = Gtk.Application(); a.connect("activate", lambda a: [Gtk.ApplicationWindow(application=a, title=f"Calme {i}", default_width=400).present() for i in range(5)]); a.run()"""])
h = Host(LD_PRELOAD=late); h.send("N", 0, b"\1"); ids = h.wait(lambda: len(w := [w["id"] for w in h.windows if w["title"].startswith("Calme")]) == 5 and w, 8); time.sleep(1); t = now()
for s, w in enumerate(ids): h.send("O", s + 1, struct.pack("<Q", w))
h.wait(lambda: len(h.frames) == 5); check("fenetres ou rien ne bouge, PC en retard", len(h.frames) == 5, f"{len(h.frames)} images sur 5, {(now() - t) / 1e6:.1f} s"); h.close(); still.terminate(); still.wait()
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
