"""What the Mac needs to look native: menu contents, cursor names, dialogs, title bar buttons. argv[1]: edge | gtk | dialogs | shell"""
import sys, os; part = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
src = open(HERE + "/test_host.py").read().replace('"/host.log"', f'"/native-{part}.log"'); open(HERE + f"/../out/native-{part}.log", "w").close(); exec(src[:src.index('\nopen(OUT')])
def ev(js): return subprocess.run(["gdbus", "call", "--session", "-d", "org.gnome.Shell", "-o", "/org/gnome/Shell", "-m", "org.gnome.Shell.Eval", js], capture_output=True, text=True).stdout
def layout(): return subprocess.run(["gsettings", "get", "org.gnome.desktop.wm.preferences", "button-layout"], capture_output=True, text=True).stdout.strip()
def show(m): print("     ", m.get("ms"), "ms:", " | ".join("---" if "sep" in i else f"{i['text']}{' {' + i['accel'] + '}' if i['accel'] else ''}{'' if i['on'] else ' (gris)'}{' >' if i['sub'] else ''}{' [x]' if i['checked'] else ''}" for i in m["items"]))
T = os.environ["T"]
def start(cmd, want, n=1):
    global h, w
    p = subprocess.Popen(cmd, shell=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); w = h.wait(lambda: next((w for w in h.windows if want in w["appId"] + w["title"]), None), 10); time.sleep(2 if want == "edge" else 1)
    w = next(x for x in h.windows if x["id"] == w["id"]); h.send("O", n, struct.pack("<Q", w["id"])); h.wait(lambda: h.frames.get(n)); h.send("F", n); time.sleep(.4); return w
h = Host(); check("assistant pret", h.heard("ready"), h.heard("ready"))
if part == "edge":
    start(f"microsoft-edge --user-data-dir={T}/edge --no-first-run --no-default-browser-check --password-store=basic --force-renderer-accessibility=basic --ozone-platform=wayland file://{HERE}/page.html", "edge")
    for turn in range(3):
        t = time.monotonic(); h.right(1, 300, 300 + 40 * turn); m = h.heard("menu", since=t); check(f"menu d'Edge lu, tour {turn}", m and len([i for i in m["items"] if "key" in i]) > 6, m and m.get("ms")); 
        if m and not turn: show(m)
        if turn < 2: h.key(1); check("menu ferme par Echap", h.wait(lambda: not any(x["popup"] for x in h.windows)) is not None and not any(x["popup"] for x in h.windows))
    it = next((i for i in m["items"] if i.get("text", "") and i["text"].startswith("Afficher la source")), None); n = len(h.windows)
    if it: h.json(choose=it["key"]); ok = h.wait(lambda: any("supplémentaire" in x["title"] or "view-source" in x["title"] for x in h.windows)); check("element choisi a distance", ok, [x["title"] for x in h.windows])
    h.click(1, 500, 14) if False else None; h.shapes.clear()
    for x, y in ((600, 600), (250, 174), (600, 600), (22, 20)): h.send("M", 1, struct.pack("<ff", x, y)); time.sleep(.35)
    check("curseurs reconnus", h.shapes and "?" not in h.shapes, h.shapes)
if part == "gtk":
    # Firefox quits when it is asked for its actions all at once, and its submenus open late; so does this program. Once chosen from, it closes.
    start(f"gjs {HERE}/fox.js", "Faux renard", 3); t = time.monotonic(); h.right(3, 200, 200); m = h.heard("menu", since=t); m and m["items"] and show(m); got = [(i.get("text"), i["accel"]) for i in (m or {}).get("items", [])]
    check("menu facon Firefox lu", got == [("Nouvel onglet", "<Control>t"), ("Récents", ""), ("Quitter", "<Control>q")], got); t = time.monotonic(); got and h.json(expand=m["items"][1]["key"], menu=m["menu"])
    m = h.wait(lambda: next((o for at, o in h.said if at >= t and o.get("sub")), None), 2); got = [i.get("text") for i in (m or {}).get("items", [])]; check("   sous-menu lu", got == ["hier", "avant-hier"], got)
    got and h.json(choose=m["items"][-1]["key"]); check("   choisi", h.wait(lambda: any(x["title"] == "Faux renard avant-hier" for x in h.windows)), [x["title"] for x in h.windows])
    h.wait(lambda: not any("Faux renard" in x["title"] for x in h.windows))
    start("gnome-text-editor --standalone", "TextEditor"); start("nautilus --new-window /usr/share", "Nautilus", 2)
    for sid, x, y, b in ((2, 600, 500, 0x111), (1, 300, 300, 0x111)):
        t = time.monotonic(); h.send("F", sid); time.sleep(.3); h.right(sid, x, y); m = h.heard("menu", since=t); check("menu contextuel GTK4 lu", m and len([i for i in m["items"] if "key" in i]) > 3, m and m.get("ms")); m and show(m); check("   avec tous ses textes", m and all(i.get("text") for i in m["items"] if "key" in i), m); h.key(1); h.wait(lambda: not any(x["popup"] for x in h.windows))
    e = next(x for x in h.windows if "TextEditor" in x["appId"]); t = time.monotonic(); h.click(1, e["w"] - 63, 23); m = h.heard("menu", since=t); check("menu principal GTK4 lu", bool(m and m["items"]), m and m.get("ms")); m and show(m); h.key(1); h.wait(lambda: not any(x["popup"] for x in h.windows)); h.shapes.clear()
    for x, y in ((300, 23), (300, 300), (300, 23)): h.send("M", 1, struct.pack("<ff", x, y)); time.sleep(.3)
    check("curseurs reconnus", h.shapes and "?" not in h.shapes, h.shapes)
    # GTK 3 only announces a new window of the program for a menu made on the spot.
    z = subprocess.Popen(["gjs", HERE + "/menu3.js"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); f = h.wait(lambda: next((x for x in h.windows if x["title"] == "Menu trois"), None), 10); h.send("O", 3, struct.pack("<Q", f["id"])); h.wait(lambda: h.frames.get(3)); h.send("F", 3); time.sleep(.6); took = []
    texts = lambda m: [i.get("text") for i in (m or {}).get("items", [])]; closed = lambda: h.wait(lambda: not any(x["popup"] for x in h.windows))
    for turn in range(6):
        t = time.monotonic(); h.right(3, 200, 200 + turn); m = h.heard("menu", since=t); took.append(m and m.get("ms"))
        if texts(m) != [f"{x} {turn + 1}" for x in ("couper", "copier", "coller", "autres")]: check(f"GTK 3 : menu lu, tour {turn}", False, m); h.key(1); time.sleep(.5); continue
        if turn == 5:
            t = time.monotonic(); h.json(expand=m["items"][3]["key"], menu=m["menu"]); m = h.wait(lambda: next((o for at, o in h.said if at >= t and o.get("sub")), None)); check("GTK 3 : sous-menu lu", texts(m) == ["dedans 6", "dehors 6"], m)
        want = m["items"][turn % 2]; h.json(choose=want["key"]); check(f"GTK 3 : choisi, tour {turn}", h.wait(lambda: any(x["title"] == "Menu trois " + want["text"] for x in h.windows)), want["text"]); closed(); time.sleep(.2)
    check("GTK 3 : menus lus sans attendre", None not in took and st.median(took) < 200, took)
    for turn in range(6):   # the menu that has just closed is still on the bus: a context menu, then one of the bar, whose last entry has a submenu
        t = time.monotonic(); h.click(3, 30, 49) if turn % 2 else h.right(3, 200, 200); m = h.heard("menu", since=t)
        if turn % 2: check(f"GTK 3 : menu de la barre, tour {turn}", texts(m) == ["ouvrir", "fermer", "récents"], m)
        h.key(1); closed(); t = time.monotonic(); h.click(3, 200, f["h"] - 17); m = h.heard("menu", since=t)
        check(f"GTK 3 : une liste n'est pas le menu d'avant, tour {turn}", m is not None and not m["items"], m); h.key(1); closed(); time.sleep(.7)
    z.kill(); h.wait(lambda: not any("Menu trois" in x["title"] for x in h.windows))
    h.click(1, 300, 300); [h.key(c) for c in (30, 48)]; time.sleep(.4); h.json(type="éœ"); check("texte sans touche", h.wait(lambda: any("abéœ" in x["title"] for x in h.windows)), [x["title"] for x in h.windows])
    for args, kinds in (("--question --title=Essai --text='On continue ?'", ["text", "button", "button"]), ("--password --title=Secret", ["entry", "button", "button"]), ("--info --text='Fini.'", ["text", "button"])):
        t = time.monotonic(); z = subprocess.Popen("zenity " + args, shell=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True); a = h.heard("dialog", 5, t); got = [e["kind"] for e in (a or {}).get("form") or []]
        check("zenity " + args.split()[0], got and [k for k in got if k != "text"] == [k for k in kinds if k != "text"], a)
        if got:
            b = [e for e in a["form"] if e["kind"] == "button"]; b = next((e for e in b if e["main"]), b[-1]); f = [[e["key"], "sésame"] for e in a["form"] if e["kind"] == "entry"]; h.json(answer=b["key"], values=f)
            try: out = z.communicate(timeout=3)[0]; check("   reponse", ("sésame" in out) if f else z.returncode is not None, (b["text"], z.returncode, out))
            except subprocess.TimeoutExpired: check("   reponse", False, "zenity attend toujours"); z.kill()
        else: z.kill()
if part == "dialogs":   # the Mac shows nothing of a dialog before it knows: more than a question must not wait for one, nor what never came on the bus
    for sid, env, name in ((1, [], "liste"), (2, ["GTK_A11Y=none"], "dialogue muet, des le deuxieme")):
        z = subprocess.Popen(["env", *env, "gjs", HERE + "/sheets.js"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); f = h.wait(lambda: next((x for x in h.windows if x["title"] == "Feuilles"), None), 10); took = []
        h.send("O", sid, struct.pack("<Q", f["id"])); h.wait(lambda: h.frames.get(sid)); h.send("F", sid); time.sleep(.6)
        for turn in range(5):
            n = len(h.said); h.key(57); d = h.wait(lambda: next((x for x in h.windows if x["title"] == "Une feuille"), None)); t = time.monotonic()
            a = h.wait(lambda: next(((at, o) for at, o in h.said[n:] if d and o.get("dialog") == d["id"]), None)); took.append(round((a[0] - t) * 1000) if a and a[1]["form"] is None else 9999)
            if d: h.send("Q", 0, struct.pack("<Q", d["id"])); h.wait(lambda: not any(x["title"] == "Une feuille" for x in h.windows)); time.sleep(.3)
        check(name + ": montre sans attendre", st.median(took[1:]) < 200, took); z.kill(); h.wait(lambda: not any("Feuilles" in x["title"] for x in h.windows))
if part == "shell":
    was = layout(); h.send("N", 0, b"\1"); time.sleep(.4); check("boutons a gauche", "close,minimize,maximize:" in layout(), (was, layout()))
    ev("""import('resource:///org/gnome/shell/ui/modalDialog.js').then(M => { const d = new M.ModalDialog(), St = imports.gi.St; const p = new St.PasswordEntry({hint_text: 'Mot de passe', width: 300}); globalThis.reponse = '';
        d.contentLayout.add_child(new St.Label({text: 'Essai Tuxlight'})); d.contentLayout.add_child(p); d.setInitialKeyFocus(p); globalThis.lab = new St.Label({text: 'premier'}); d.contentLayout.add_child(globalThis.lab);
        d.setButtons([{label: 'Annuler', action: () => d.close()}, {label: 'Valider', default: true, action: () => { globalThis.reponse = p.text; d.close(); }}]); d.open(); }); 1""")
    d = h.wait(lambda: next((x for x in h.windows if x.get("dialog")), None)); check("formulaire lu", d and [e["kind"] for e in d["form"]] == ["text", "entry", "text", "button", "button"] and d["form"][1]["secret"] and d["form"][4]["main"], d and d["form"])
    ev("globalThis.lab.text = 'mot de passe refuse'; 1"); check("texte change suivi", h.wait(lambda: any("refuse" in str(x.get("form")) for x in h.windows)))
    d = next(x for x in h.windows if x.get("dialog")); h.json(shell=d["id"], values=["sésame"], button=1); check("fermee", h.wait(lambda: not any(x.get("dialog") for x in h.windows)) is not None); check("reponse recue", "sésame" in ev("globalThis.reponse"), ev("globalThis.reponse"))
    h.json(apps=1); a = h.heard("apps"); check("liste des applis", a and len(a["apps"]) > 10, a and len(a["apps"]))
    h.json(icon="org.gnome.TextEditor.desktop"); h.json(icon="microsoft-edge.desktop"); ok = h.wait(lambda: len([1 for t, o in h.said if "icon" in o and o["png"]]) == 2, 4); check("icones", ok, [(o["name"], len(o["png"] or "")) for t, o in h.said if "icon" in o])
    h.json(launch="org.gnome.TextEditor.desktop"); check("appli lancee", bool(h.wait(lambda: any("TextEditor" in x["appId"] for x in h.windows), 6)))
check("GNOME en vie", "true" in ev("1")); h.close(); check("sortie propre", h.p.poll() == 0, h.p.poll())
if part == "shell": time.sleep(.5); check("reglage des boutons rendu", layout() == was, layout())
sys.exit(1 if fails else 0)
