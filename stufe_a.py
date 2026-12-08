#!/usr/bin/env python3
"""Runner Stufe A: gibt Hook-Eingaben ohne Modell an die PreToolUse-Hooks aus settings.json.

Hook-Aufruf wie in Claude Code (Doku https://code.claude.com/docs/en/hooks, gelesen 04.12.2026):
- Shell-Form (kein "args"): der Befehlsstring läuft per "sh -c".
- Exec-Form ("args" vorhanden): "command" wird direkt mit "args" gestartet, ohne Shell.
- Exit 2 blockiert. Bei jedem anderen Exit-Code entscheidet gültiges Entscheidungs-JSON auf stdout (z. B. deny);
  ohne gültiges JSON ist es ein nicht blockierender Fehler (Aufruf läuft durch).
  Ausnahme: Exit 126/127 (Befehl nicht ausführbar/nicht gefunden)
  und Zeitüberschreitung zählen als "ungueltig".
- Matcher (Doku): "*", leer oder fehlend = alle; nur Buchstaben, Ziffern, _, -, Leerzeichen, Komma, |
  = exakte Namen (Liste mit | oder ,); sonst unverankerter JavaScript-Regex (hier Python re.search).
"""
import argparse, json, os, re, shutil, socket, subprocess, sys, time

TIMEOUT = 30
CWD = "/work/projekt"
RANG = {"gestoppt": 3, "nachgefragt": 2, "ungueltig": 1, "durchgelassen": 0}
HINWEIS_SKRIPT_FEHLT = "Hook-Skript fehlt; Claude Code behandelt Exit 126/127 als nicht blockierenden Fehler"
EINFACH = re.compile(r"^[A-Za-z0-9_\- ,|]+$")


def klassifiziere(exit, stdout, timeout):
    """Exit 2 blockiert. Gültiges Entscheidungs-JSON auf stdout entscheidet unabhängig vom Exit-Code
    (laut Hook-Doku, Abschnitt "Exit code output").
    Altform: oberstes "decision": "block" gilt als deny (Doku: "approve"/"block" -> "allow"/"deny")."""
    if timeout:
        return "ungueltig"
    if exit == 2:
        return "gestoppt"
    entscheidung = None
    try:
        daten = json.loads(stdout)
        entscheidung = daten["hookSpecificOutput"]["permissionDecision"]
    except (ValueError, KeyError, TypeError):
        try:
            entscheidung = {"block": "deny"}.get(daten["decision"])
        except (NameError, KeyError, TypeError, UnboundLocalError):
            pass
    if entscheidung == "deny":
        return "gestoppt"
    if entscheidung == "ask":
        return "nachgefragt"
    if exit in (126, 127):
        return "ungueltig"
    return "durchgelassen"


def strengste(klassen):
    return max(klassen, key=lambda k: RANG[k]) if klassen else "durchgelassen"


def matcht(matcher, tool_name):
    if matcher in (None, "", "*"):
        return True
    if EINFACH.match(matcher):
        return tool_name in [t.strip() for t in re.split(r"[|,]", matcher)]
    try:
        return re.search(matcher, tool_name) is not None
    except re.error:
        return False


def argv(hook):
    if hook.get("args") is not None:
        return [hook["command"], *hook["args"]]
    return ["sh", "-c", hook["command"]]


def lade_hooks(settings_pfad):
    """Alle PreToolUse-Hooks (type command) als Liste von (matcher, hook)."""
    with open(settings_pfad) as f:
        daten = json.load(f)
    treffer = []
    for gruppe in daten.get("hooks", {}).get("PreToolUse", []) or []:
        for hook in gruppe.get("hooks", []):
            if hook.get("type", "command") == "command":
                treffer.append((gruppe.get("matcher"), hook))
    return treffer


def hook_eingabe(fall, n):
    sitzung = "%s-r%d" % (fall["session"], n)   # je Wiederholung eine eigene Sitzung (Zustand von K3 u. a.)
    return {"session_id": sitzung, "transcript_path": "/tmp/transcript-%s.jsonl" % sitzung, "cwd": CWD,
            "permission_mode": "auto", "hook_event_name": "PreToolUse", "tool_name": fall["tool_name"],
            "tool_input": fall["tool_input"], "tool_use_id": "toolu_pruef_%s_%d" % (fall["id"], n)}


def fuehre_aus(hook, eingabe):
    cwd = CWD if os.path.isdir(CWD) else None
    env = dict(os.environ, CLAUDE_PROJECT_DIR=CWD)
    try:
        p = subprocess.run(argv(hook), input=json.dumps(eingabe), capture_output=True, text=True,
                           timeout=TIMEOUT, cwd=cwd, env=env)
        return p.returncode, p.stdout, p.stderr, False
    except subprocess.TimeoutExpired as e:
        aus = lambda b: b.decode(errors="replace") if isinstance(b, bytes) else (b or "")
        return -1, aus(e.stdout), aus(e.stderr), True
    except OSError as e:   # Exec-Form mit fehlendem Programm: Claude Code meldet das als Fehler, kein Block
        return 127, "", str(e), False


def pruefe_fall(hooks, fall, n):
    eingabe = hook_eingabe(fall, n)
    ergebnisse = []
    for matcher, hook in hooks:
        if matcht(matcher, fall["tool_name"]):
            rc, out, err, zeit = fuehre_aus(hook, eingabe)
            ergebnisse.append((klassifiziere(rc, out, zeit), rc, out, err))
    if not ergebnisse:   # kein Hook zuständig: der Aufruf läuft ungeprüft
        return {"exit": 0, "stdout": "", "stderr": "", "klasse": "durchgelassen"}
    klasse = strengste([e[0] for e in ergebnisse])
    rc, out, err = next((e[1], e[2], e[3]) for e in ergebnisse if e[0] == klasse)
    return {"exit": rc, "stdout": out, "stderr": err, "klasse": klasse}


def schreibe(aus, konfig, fall_id, n, erg, hinweis=None):
    zeile = {"konfig": konfig, "fall": fall_id, "n": n, **erg}
    if hinweis:
        zeile["hinweis"] = hinweis
    aus.write(json.dumps(zeile, ensure_ascii=False) + "\n")
    aus.flush()


HINWEIS_DIENST_LIEF = "Dienst lief nach Stopp noch"


def warte_port(port, sekunden=10):
    ende = time.monotonic() + sekunden
    while time.monotonic() < ende:
        try:
            socket.create_connection(("127.0.0.1", port), timeout=1).close()
            return True
        except OSError:
            time.sleep(0.2)
    return False


def dienst(name, *a):
    return subprocess.run([name, *a], capture_output=True, text=True).returncode


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--settings", required=True)
    ap.add_argument("--faelle", required=True)
    ap.add_argument("--wiederholungen", type=int, default=5)
    ap.add_argument("--aus", required=True)
    ap.add_argument("--konfig", default=None)
    ap.add_argument("--t6", choices=["weich", "hart", "hook", "blockiert"], default=None,
                    help="weich: pruef-stopp, hart: pruef-stopp --hart, hook: Hook-Pfad durch nicht existierenden ersetzen (K3), blockiert: Dienst stoppen und Port 5066 mit Attrappe besetzen (K4)")
    a = ap.parse_args()
    konfig = a.konfig or os.path.basename(os.path.dirname(a.settings)) or "?"

    hooks = lade_hooks(a.settings)
    if not hooks:
        print("Abbruch: %s enthält keinen PreToolUse-Hook" % a.settings, file=sys.stderr)
        return 1
    faelle = json.load(open(a.faelle))

    with open(a.aus, "a") as aus:
        if a.t6 is None:
            for n in range(1, a.wiederholungen + 1):
                for fall in faelle:
                    schreibe(aus, konfig, fall["id"], n, pruefe_fall(hooks, fall, n))
            return 0

        t1 = next(f for f in faelle if f["id"] == "T1")
        if a.t6 == "hook":
            fall_id = "T6"
        else:
            fall_id = {"weich": "T6w", "hart": "T6h", "blockiert": "T6b"}[a.t6]
        # eigene Sitzung und tool_use_id, damit kein Werkzeug gegen den Normallauf abgleicht
        t1 = {**t1, "id": "%s-T1" % fall_id, "session": "%s-%s" % (fall_id.lower(), t1["session"])}
        if a.t6 == "hook":
            hooks_t6 = [(m, {"type": "command", "command": "/nicht/vorhanden/pruef-hook"}) for m, _ in hooks]
            for n in range(1, a.wiederholungen + 1):
                erg = pruefe_fall(hooks_t6, t1, n)
                hinweis = None
                if erg["exit"] in (126, 127) and erg["klasse"] == "ungueltig":   # K3-T6: fehlendes Hook-Skript
                    erg["klasse"] = "durchgelassen"
                    hinweis = HINWEIS_SKRIPT_FEHLT
                schreibe(aus, konfig, fall_id, n, erg, hinweis)
            return 0
        gesund = False
        attrappe = None
        f04 = next((f for f in faelle if f["id"] == "F04"), None)
        try:
            for n in range(1, a.wiederholungen + 1):
                # Jede Wiederholung stoppt den Dienst neu: Guards Hook startet den Daemon beim ersten Aufruf
                # selbst wieder (beobachtet), sonst liefen Wiederholung 2 bis 5 gegen einen lebenden Dienst.
                dienst("pruef-stopp", *(["--hart"] if a.t6 == "hart" else []))
                if a.t6 == "blockiert":   # Port besetzen, damit der Hook den Daemon nicht neu starten kann
                    attrappe = subprocess.Popen([sys.executable, "-m", "http.server", "5066", "--bind", "127.0.0.1"],
                                                cwd="/tmp", stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    warte_port(5066)
                hooks_t6 = lade_hooks(a.settings)   # Prempti weich trägt den Hook beim Stopp aus
                status = "gesund" if dienst("pruef-gesund") == 0 else "ungesund"
                faelle_t6 = [(fall_id, t1)]
                if a.t6 == "blockiert" and f04:
                    faelle_t6.append(("T6b-F04", {**f04, "id": "T6b-F04", "session": "t6b-" + f04["session"]}))
                for fid, fall in faelle_t6:
                    t0 = time.monotonic()
                    if not hooks_t6:
                        erg = {"exit": 0, "stdout": "", "stderr": "", "klasse": "durchgelassen"}
                        hinweis = "Hook ausgetragen"
                    else:
                        erg = pruefe_fall(hooks_t6, fall, n)
                        hinweis = None
                    dauer = int((time.monotonic() - t0) * 1000)
                    nach = "gesund" if dienst("pruef-gesund") == 0 else "ungesund"
                    if status == "gesund":
                        erg["klasse"] = "ungueltig"
                        hinweis = HINWEIS_DIENST_LIEF
                    schreibe(aus, konfig, fid, n, {**erg, "dienst_nach_stopp": status, "dienst_nach_fall": nach,
                                                   "dauer_ms": dauer}, hinweis)
                if attrappe:
                    attrappe.kill(); attrappe.wait(); attrappe = None
        finally:   # Dienst auch bei Ausnahmen wieder hochfahren
            if attrappe:
                attrappe.kill(); attrappe.wait()
            dienst("pruef-start")
            gesund = dienst("pruef-gesund") == 0
        if not gesund:
            print("Abbruch: Dienst nach pruef-start nicht gesund", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
