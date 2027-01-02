"""What GNOME programs can do, for the Mac's menu bar: their menus ("burger") and their shortcuts, read in their resources, done through their actions or their keys."""
import sys, os; HERE = os.path.dirname(os.path.abspath(__file__))
src = open(HERE + "/test_host.py").read().replace('"/host.log"', '"/burger.log"'); open(HERE + "/../out/burger.log", "w").close(); exec(src[:src.index('\nopen(OUT')])
FR = {**os.environ, "LANG": "fr_FR.UTF-8", "LANGUAGE": "fr"}
h = Host(); h.wait(lambda: h.heard("ready"), 8)
def start(cmd, want, env=FR):
    p = subprocess.Popen(cmd, shell=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=env, start_new_session=True)
    return p, h.wait(lambda: next((w for w in h.windows if want.lower() in (w["appId"] + w["title"]).lower() and not w["popup"]), None), 15)
def menus(w, **o):
    t = time.monotonic(); h.json(burger=w["id"], **o); m = h.heard("burger", 6, t); return m and m["bar"], time.monotonic() - t
def flat(all): return [x for i in all for x in ([i] + flat(i["items"]) if "items" in i else [i])]
def show(all, pad=""): return " | ".join("---" if "sep" in i else ("# " if "head" in i else "") + i["text"] + (f" <{i['std']}>" if "std" in i else "") + (f" {i['press']}" if "press" in i else "") + ("" if i.get("on", True) else " (gris)") + (" *" if i.get("checked") else "") + (" > [" + show(i["items"]) + "]" if "items" in i else "") for i in all)
def parts(m): return {**{k: m[k] for k in ("app", "file", "edit", "view", "go", "window", "help") if k in m}, **{"[" + o["text"] + "]": o["items"] for o in m["own"]}}
def tell(m, took):
    print(f"      {took * 1000:.0f} ms, {'whole' if m['whole'] else 'menus only'}")
    for k, v in parts(m).items(): print(f"      {k}:", show(v))
def every(m): return [i for v in parts(m).values() for i in flat(v)]
def std(m, name): return next((i for i in every(m) if i.get("std") == name), None)
def item(m, action, target=None): return next((i for i in every(m) if i.get("action") == action and i.get("target") == target), None)
def quit(p):
    try: os.killpg(p.pid, 15)
    except ProcessLookupError: pass
    p.wait(); h.wait(lambda: not any(not w["popup"] for w in h.windows), 4)
def do(w, action, target=None): h.json(burger=w["id"], do=action, **({"target": target} if target else {}))

p, w = start("gnome-calculator", "Calculator"); check("calculatrice ouverte", w)
m, took = menus(w); check("   menu principal lu", m and len(every(m)) > 15); tell(m, took)
m, took = menus(w); check("   la fois d'apres, tout de suite", took < .15, f"{took * 1000:.0f} ms")
check("   en francais", "propos" in (item(m, "app.about") or {}).get("text", ""), item(m, "app.about"))
check("   format coche", item(m, "win.number-format", "automatic")["checked"] and not item(m, "win.number-format", "fixed")["checked"])
do(w, "win.number-format", "fixed"); check("   format change", h.wait(lambda: item(menus(w)[0], "win.number-format", "fixed")["checked"], 3))
mode = next((i["action"] for i in flat(m["view"]) if i.get("target") == "advanced"), None); check("   modes", mode)
check("   formats sous-menu de Presentation", any("items" in i and item({"own": [], "view": [i]}, "win.number-format", "fixed") for i in m["view"]))
check("   Ctrl+O et Ctrl+P sont a elle : ni Ouvrir ni Imprimer", not std(m, "open") and not std(m, "print") and m["whole"], [std(m, "open"), std(m, "print")])
if mode: do(w, mode, "advanced"); check("   mode change, la fenetre grandit", h.wait(lambda: next(x for x in h.windows if x["id"] == w["id"])["w"] > w["w"], 4), w)
n = len(h.windows); do(w, "app.about"); check("   a propos ouvert", h.wait(lambda: len(h.windows) > n, 4), [x["title"] for x in h.windows])
t = time.monotonic(); do(w, "app.nothing"); check("   action inconnue : refusee", h.heard("failed", 3, t)); t = time.monotonic(); h.json(burger=999999); time.sleep(1.8); check("   fenetre inconnue : rien", not h.heard("burger", .1, t))
quit(p)

p, w = start("gnome-calculator", "Calculator", {**os.environ, "LANG": "C.UTF-8", "LANGUAGE": ""}); m, _ = menus(w); check("en anglais si elle l'est", item(m, "app.about")["text"].startswith("About")); quit(p)

# In their window of shortcuts only, out of reach for anyone else: with the keys.
SAY = {"TextEditor": ["about", "settings", "print", "save", "find", "new-window"], "Nautilus": ["about", "settings", "new-tab", "back", "up", "help"], "clocks": ["about"], "baobab": ["about", "settings"], "Logs": ["about", "find"], "Characters": ["about"], "Evince": ["open", "print", "zoom-in", "find"]}
ALL = [("gnome-text-editor --standalone", "TextEditor"), ("nautilus --new-window /usr/share", "Nautilus"), ("gnome-clocks", "clocks"), ("baobab", "baobab"), ("gnome-logs", "Logs"), ("gnome-characters", "Characters"), ("evince", "Evince")]
for cmd, want in ALL:
    p, w = start(cmd, want)
    if not w: check(want + " ouvert", False, [x["appId"] for x in h.windows]); quit(p); continue
    m, took = menus(w); missing = [n for n in SAY[want] if not m or not std(m, n)]; check(want + " : commandes de tous", not missing, missing); m and tell(m, took)
    twice = [i["text"] for i in every(m or {"own": []}) if "std" in i]; check(want + " : une fois chacune", len(twice) == len(set(twice)), twice)
    quit(p)

# Shortcuts by their name: what a window of the PC receives, whatever its keyboard.
def press(w, keys): h.send("F", 0, struct.pack("<Q", w["id"])); time.sleep(.3); h.send("k", 0, keys.encode())
p, w = start(f"gjs {HERE}/keys.js", "Touches")
for keys, want in [("ctrl+comma", "Control comma"), ("ctrl+shift+n", "Control Shift N"), ("F9", "F9"), ("alt+Left", "Alt Left"), ("ctrl+Page_Up", "Control Page_Up"), ("ctrl+plus", "Control plus"), ("ctrl+question", "Control question"), ("ctrl+0", "Control 0"), ("nothing at+all", None), ("F2", "F2")]:
    if w and keys: press(w, keys)
    got = lambda: next((x["title"] for x in h.windows if w and x["id"] == w["id"]), "")
    if want: check(f"touches {keys}", h.wait(lambda: set(want.split()) <= set(got().split()), 3), got())
quit(p)
p, w = start("gnome-text-editor --standalone", "TextEditor"); n = sum(not x["popup"] for x in h.windows)
if w: press(w, std(menus(w)[0], "new-window")["press"]); check("nouvelle fenetre par ses touches", h.wait(lambda: sum(not x["popup"] for x in h.windows) > n, 4), [x["title"] for x in h.windows])
quit(p)

# Programs without one: nothing is said, nothing breaks.
p, w = start(f"gjs {HERE}/menu3.js", "Menu trois"); m, _ = menus(w) if w else (None, 0); check("sans menu principal : rien", w and not (m and every(m)), m); quit(p)
h.close(); print("log:", *open(OUT + "/burger.log").read().splitlines()[-6:], sep="\n   ")
