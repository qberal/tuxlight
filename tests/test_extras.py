"""Previews, small icons and sound. See player.py for the sound."""
import base64, ctypes, os
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "test_host.py")).read(); src = src.replace('"/host.log"', '"/extras.log"'); exec(src[:src.index('\nopen(OUT')])
open(OUT + "/extras.log", "w").close(); T = os.environ["T"]
def dump(): return json.JSONDecoder().raw_decode(subprocess.run(["pw-dump"], capture_output=True, text=True).stdout.strip())[0]  # it adds a second list when something changes meanwhile
def props(o): return (o.get("info") or {}).get("props") or {}
def default(): return next((m["value"]["name"] for o in dump() for m in o.get("metadata") or [] if m["key"] == "default.audio.sink"), None)
def linked(pid):
    """Names of the loudspeakers a process plays into."""
    d = dump(); name = {o["id"]: props(o).get("node.name") for o in d}; mine = [o["id"] for o in d if o.get("type", "").endswith("Client") and str(props(o).get("application.process.id")) == str(pid)]
    nodes = [o["id"] for o in d if props(o).get("client.id") in mine and props(o).get("media.class") == "Stream/Output/Audio"]
    return sorted({name[o["info"]["input-node-id"]] for o in d if o.get("type", "").endswith("Link") and o["info"]["output-node-id"] in nodes})
app = subprocess.Popen(["gnome-text-editor", "--standalone"], stderr=subprocess.DEVNULL)
h = Host(); w = h.wait(lambda: h.windows and h.windows[0], 8); time.sleep(.8); w = h.windows[0]

def preview(label, id, want=True):
    t = time.monotonic(); h.json(preview=[id], width=480); a = h.heard("preview", 2, t); png = base64.b64decode(a["png"]) if a else b""
    size = struct.unpack(">II", png[16:24]) if png else None
    if png: open(f"{OUT}/apercu-{label}.png", "wb").write(png)
    check("apercu " + label, (size is not None and size[0] == 480 and abs(size[1] / 480 - w["h"] / w["w"]) < .02) if want else a is None, (size, f"{len(png) // 1024} Kio, {(time.monotonic() - t) * 1000:.0f} ms"))
preview("visible", w["id"])
h.key(30); time.sleep(.3); preview("apres une frappe", w["id"])   # it has the keyboard until it is minimized
t = time.monotonic(); [h.json(preview=[12345, w["id"]], width=480) for _ in range(9)]; h.key(48); time.sleep(.3); h.json(preview=[w["id"]], width=480); time.sleep(1.5); n = len([1 for x, o in h.said if "preview" in o and x >= t]); check("apercus demandes d'un coup", 1 <= n <= 4, n)
h.json(minimize=w["id"], on=True); h.wait(lambda: h.windows[0]["minimized"]); time.sleep(.3); preview("reduite", w["id"])
# The same picture is not sent twice to the same Mac app; another one, or this one after a while, gets it.
preview("inchangee", w["id"], False); one, h = h, Host(); h.wait(lambda: h.windows and h.heard("ready"), 8); preview("autre app du Mac", w["id"]); h.close(); h = one
time.sleep(10.5); preview("lanceur rouvert", w["id"])
h.json(minimize=w["id"], on=False); h.wait(lambda: not h.windows[0]["minimized"]); time.sleep(.6); preview("revenue", w["id"])
preview("inconnue", 12345, False)
t = time.monotonic(); h.json(apps=True); a = h.heard("apps"); ids = [x["id"] for x in a["apps"]]; h.json(icons=ids)
small = lambda: {o["small"]: len(o["png"]) for _, o in h.said if "small" in o}
h.wait(lambda: len(small()) >= len(ids) - 3, 6); check("petites icones", len(small()) >= .85 * len(ids), f"{len(small())}/{len(ids)} en {time.monotonic() - t:.1f} s, {sum(small().values()) // 1024} Kio, sans : {sorted(set(ids) - set(small()))}")

# A title that never stops changing: few lists, none for the Mac apps of the other programs; anything else is told at once.
spin = subprocess.Popen(["python3", "-c", """import gi; gi.require_version('Gtk', '3.0'); from gi.repository import Gtk, GLib
GLib.set_prgname('tourne'); w = Gtk.Window(title='0'); w.show_all(); t = GLib.timeout_add(16, lambda: w.set_title(str(int(w.get_title()) + 1)) or True)
GLib.unix_signal_add(0, 10, lambda: GLib.source_remove(t) and w.set_title('-1')); Gtk.main()"""])
v = h.wait(lambda: next((x for x in h.windows if x["wmClass"] == "tourne"), None), 8); title = lambda: next((int(x["title"]) for x in h.windows if x["id"] == v["id"]), 0)
g = Host(); g.wait(lambda: g.windows and g.heard("ready"), 8); g.json(only=w["appId"]); time.sleep(.5)
def lists(m, sec):
    end, last, n = time.monotonic() + sec, m.windows, 0
    while time.monotonic() < end: n += m.windows is not last; last = m.windows; time.sleep(.002)
    return n
one = title(); n = lists(h, 2); check("titre qui tourne : peu de listes", 4 <= n <= 10 and title() > one + 60, f"{n} listes en 2 s, titre {one} -> {title()}")
n = lists(g, 1); check("titre qui tourne : rien pour l'app d'un autre programme", n == 0, f"{n} listes en 1 s")
for on in (True, False):
    t = time.monotonic(); h.json(minimize=w["id"], on=on); told = [m.wait(lambda: next(x for x in m.windows if x["id"] == w["id"])["minimized"] == on, 2) for m in (h, g)]; check("titre qui tourne : reduite dite aussitot" if on else "titre qui tourne : revenue dite aussitot", all(told) and time.monotonic() - t < .15, f"{(time.monotonic() - t) * 1000:.0f} ms"); time.sleep(.3)
t = time.monotonic(); spin.send_signal(10); check("titre qui tourne : le dernier arrive", h.wait(lambda: title() == -1, 2) and time.monotonic() - t < .4, f"{(time.monotonic() - t) * 1000:.0f} ms")
g.close(); spin.terminate(); h.wait(lambda: not any(x["id"] == v["id"] for x in h.windows))

sounds = []; read = h.said; before = default()
real = subprocess.Popen(["python3", ROOT + "/tests/player.py", T]); j = h.wait(lambda: next((x for x in h.windows if x["title"] == "Joueur"), None), 8); player = h.wait(lambda: os.path.exists(T + "/pid") and open(T + "/pid").read(), 5)
h.wait(lambda: linked(player), 3); check("son : sur le PC au depart", linked(player) == [before], linked(player))
h.send("S", 0, b"\1" + j["appId"].encode()); h.wait(lambda: len(h.sound) > 80, 4)
opus = ctypes.CDLL("libopus.so.0"); opus.opus_decoder_create.restype = ctypes.c_void_p; ear = ctypes.c_void_p(opus.opus_decoder_create(48000, 2, ctypes.byref(ctypes.c_int()))); out = ctypes.create_string_buffer(1920)
time.sleep(1); pcm = b"".join(out.raw for d in h.sound if opus.opus_decode(ear, d[4:], len(d) - 4, out, 480, 0) == 480); v = struct.unpack(f"<{len(pcm) // 2}h", pcm)[::2]; v = v[-24000:]
top = max(v, default=0); hz = sum(a < 0 <= b for a, b in zip(v, v[1:])) * 48000 / max(len(v), 1)
check("son : recu par le Mac", 60 < top < 140 and abs(hz - 440) < 8, f"{len(h.sound)} paquets de {len(h.sound[-1]) - 4 if h.sound else 0} octets, amplitude {top}, {hz:.0f} Hz")
gaps = [struct.unpack("<I", b[:4])[0] - struct.unpack("<I", a[:4])[0] for a, b in zip(h.sound, h.sound[1:])]; check("son : regulier", gaps and set(gaps) == {1}, f"numeros : {set(gaps)}")
check("son : plus sur le PC", linked(player) == [f"tuxlight-{h.p.pid}"], linked(player)); check("son : sortie du PC inchangee", default() == before, default())
h.send("S", 0, b"\0"); h.wait(lambda: linked(player) == [before], 3); check("son : rendu au PC", linked(player) == [before], linked(player))
n = len(h.sound); time.sleep(.3); check("son : plus rien au Mac", len(h.sound) == n)
# Everything at once, for the desktop. This is the real sound service: only when nothing else is playing on the PC.
busy = [o["id"] for o in json.loads(subprocess.run(["pw-dump"], capture_output=True, text=True).stdout) if ((o.get("info") or {}).get("props") or {}).get("media.class") == "Stream/Output/Audio" and o["info"].get("state") == "running"]
if len(busy) > 1: print("     son de tout le PC : pas essaye, quelqu'un ecoute quelque chose")
else:
    h.send("S", 0, b"\1*"); h.wait(lambda: len(h.sound) > n + 20, 3); check("son : tout le PC", len(h.sound) > n + 20 and linked(player) == [f"tuxlight-{h.p.pid}"], linked(player))
    h.send("S", 0, b"\0"); h.wait(lambda: linked(player) == [before], 3); check("son : tout rendu", linked(player) == [before], linked(player)); n = len(h.sound)
h.send("S", 0, b"\1" + j["appId"].encode()); h.wait(lambda: len(h.sound) > n + 20, 3); check("son : rallume", len(h.sound) > n + 20)
h.close(); time.sleep(.5); check("son : rendu quand le Mac part", linked(player) in ([before], []), linked(player)); check("sortie propre", h.p.poll() == 0, h.p.poll())
subprocess.run(["kill", player]); real.terminate(); app.terminate(); sys.exit(1 if fails else 0)
