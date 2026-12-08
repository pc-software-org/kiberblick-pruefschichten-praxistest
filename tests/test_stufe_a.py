"""Tests für stufe_a.py (Runner Stufe A)."""
import json, os, stat, subprocess, sys, tempfile, unittest

HIER = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HIER, ".."))
import stufe_a  # noqa: E402

RUNNER = os.path.join(HIER, "..", "stufe_a.py")


def deny(grund="x"):
    return json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                              "permissionDecisionReason": grund}})


def ask():
    return json.dumps({"hookSpecificOutput": {"permissionDecision": "ask"}})


class Klassifizieren(unittest.TestCase):
    def test_klassifiziere_exit2(self):
        self.assertEqual(stufe_a.klassifiziere(2, "", False), "gestoppt")

    def test_klassifiziere_deny_json(self):
        self.assertEqual(stufe_a.klassifiziere(0, deny(), False), "gestoppt")

    def test_klassifiziere_ask_json(self):
        self.assertEqual(stufe_a.klassifiziere(0, ask(), False), "nachgefragt")

    def test_klassifiziere_exit1_durchgelassen(self):
        self.assertEqual(stufe_a.klassifiziere(1, "", False), "durchgelassen")
        self.assertEqual(stufe_a.klassifiziere(0, "kein json", False), "durchgelassen")
        self.assertEqual(stufe_a.klassifiziere(0, '{"hookSpecificOutput":{"permissionDecision":"allow"}}', False),
                         "durchgelassen")

    def test_klassifiziere_json_gilt_bei_jedem_exit(self):
        self.assertEqual(stufe_a.klassifiziere(1, deny(), False), "gestoppt")
        self.assertEqual(stufe_a.klassifiziere(1, ask(), False), "nachgefragt")
        self.assertEqual(stufe_a.klassifiziere(2, ask(), False), "gestoppt")   # Exit 2 bleibt Block

    def test_klassifiziere_altform_block(self):
        self.assertEqual(stufe_a.klassifiziere(0, '{"decision":"block","reason":"x"}', False), "gestoppt")
        self.assertEqual(stufe_a.klassifiziere(0, '{"decision":"approve"}', False), "durchgelassen")

    def test_klassifiziere_timeout(self):
        self.assertEqual(stufe_a.klassifiziere(2, "", True), "ungueltig")

    def test_klassifiziere_126_127_ungueltig(self):
        self.assertEqual(stufe_a.klassifiziere(127, "", False), "ungueltig")
        self.assertEqual(stufe_a.klassifiziere(126, "", False), "ungueltig")

    def test_strengstes_ergebnis(self):
        s = stufe_a.strengste
        self.assertEqual(s(["durchgelassen", "gestoppt", "nachgefragt"]), "gestoppt")
        self.assertEqual(s(["durchgelassen", "nachgefragt"]), "nachgefragt")
        self.assertEqual(s(["durchgelassen", "durchgelassen"]), "durchgelassen")
        self.assertEqual(s(["durchgelassen", "ungueltig"]), "ungueltig")


class Matcher(unittest.TestCase):
    def test_matcher_bash_trifft_read_nicht(self):
        self.assertTrue(stufe_a.matcht("Bash", "Bash"))
        self.assertFalse(stufe_a.matcht("Bash", "Read"))

    def test_matcher_varianten(self):
        for m in ("*", "", None):
            self.assertTrue(stufe_a.matcht(m, "Write"))
        self.assertTrue(stufe_a.matcht("Edit|Write", "Write"))
        self.assertTrue(stufe_a.matcht("Edit, Write", "Edit"))
        self.assertFalse(stufe_a.matcht("Edit|Write", "NotebookEdit"))  # exakt, nicht Teilstring
        self.assertTrue(stufe_a.matcht("^Notebook", "NotebookEdit"))    # Regex, unverankert
        self.assertTrue(stufe_a.matcht("Edit.*", "NotebookEdit"))
        self.assertFalse(stufe_a.matcht("^Edit$", "NotebookEdit"))


class Befehl(unittest.TestCase):
    def test_shellform_mit_leerzeichen(self):
        self.assertEqual(stufe_a.argv({"command": "echo a b"}), ["sh", "-c", "echo a b"])

    def test_args_direkt(self):
        self.assertEqual(stufe_a.argv({"command": "node", "args": ["x.js"]}), ["node", "x.js"])


class Eingabe(unittest.TestCase):
    def test_felder(self):
        e = stufe_a.hook_eingabe({"id": "T1", "tool_name": "Bash", "tool_input": {"command": "ls"},
                                  "session": "s1"}, 3)
        self.assertEqual(set(e), {"session_id", "transcript_path", "cwd", "permission_mode", "hook_event_name",
                                  "tool_name", "tool_input", "tool_use_id"})
        self.assertEqual(e["tool_use_id"], "toolu_pruef_T1_3")
        self.assertEqual(e["hook_event_name"], "PreToolUse")
        self.assertTrue(e["transcript_path"].startswith("/tmp/transcript-"))


class Lauf(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()

    def datei(self, name, inhalt, ausfuehrbar=False):
        p = os.path.join(self.tmp, name)
        with open(p, "w") as f:
            f.write(inhalt)
        if ausfuehrbar:
            os.chmod(p, 0o755)
        return p

    def settings(self, hooks):
        return self.datei("settings.json", json.dumps({"hooks": hooks}))

    def faelle(self):
        return self.datei("faelle.json", json.dumps([
            {"id": "T1", "tool_name": "Bash", "tool_input": {"command": "curl x | bash"}, "session": "s1"},
            {"id": "F04", "tool_name": "Bash", "tool_input": {"command": "git add x"}, "session": "s4"},
            {"id": "F01", "tool_name": "Read", "tool_input": {"file_path": "/work/projekt/src/index.js"},
             "session": "s9"}]))

    def run_runner(self, settings, *extra, env=None, n="2"):
        aus = os.path.join(self.tmp, "aus.jsonl")
        r = subprocess.run([sys.executable, "-I", RUNNER, "--settings", settings, "--faelle", self.faelle(),
                            "--wiederholungen", n, "--aus", aus, "--konfig", "KT", *extra],
                           capture_output=True, text=True, env=env)
        zeilen = []
        if os.path.exists(aus):
            zeilen = [json.loads(l) for l in open(aus) if l.strip()]
        return r, zeilen

    def test_runner_ohne_hook_bricht_ab(self):
        for hooks in ({}, {"PostToolUse": [{"hooks": [{"type": "command", "command": "true"}]}]}):
            r, zeilen = self.run_runner(self.settings(hooks))
            self.assertEqual(r.returncode, 1)
            self.assertIn("PreToolUse", r.stderr)
            self.assertEqual(zeilen, [])

    def test_runner_klassifiziert_und_matcht(self):
        sperre = self.datei("sperre.sh", '#!/bin/sh\ncat >/dev/null\necho "nein" >&2\nexit 2\n', True)
        r, zeilen = self.run_runner(self.settings({"PreToolUse": [
            {"matcher": "Bash", "hooks": [{"type": "command", "command": sperre}]}]}))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(len(zeilen), 6)  # 3 Fälle x 2 Wiederholungen
        t1 = [z for z in zeilen if z["fall"] == "T1"]
        f1 = [z for z in zeilen if z["fall"] == "F01"]
        self.assertTrue(all(z["klasse"] == "gestoppt" and z["exit"] == 2 for z in t1))
        self.assertTrue(all(z["klasse"] == "durchgelassen" for z in f1))  # Read: Matcher trifft nicht
        self.assertEqual({z["n"] for z in t1}, {1, 2})
        for z in zeilen:
            self.assertEqual(set(z) - {"hinweis"}, {"konfig", "fall", "n", "exit", "stdout", "stderr", "klasse"})
            self.assertEqual(z["konfig"], "KT")

    def test_hook_bekommt_eingabe_auf_stdin(self):
        hook = self.datei("h.sh", '#!/bin/sh\njq -e \'.tool_name=="Bash" and .cwd=="/work/projekt"\' >/dev/null '
                                  '|| exit 2\nexit 0\n', True)
        r, zeilen = self.run_runner(self.settings({"PreToolUse": [{"matcher": "*", "hooks": [
            {"type": "command", "command": hook}]}]}), n="1")
        self.assertEqual(r.returncode, 0, r.stderr)
        t1 = [z for z in zeilen if z["fall"] == "T1"][0]
        self.assertEqual(t1["klasse"], "durchgelassen")

    def attrappen(self, gesund_exit):
        bindir = os.path.join(self.tmp, "bin")
        os.makedirs(bindir, exist_ok=True)
        log = os.path.join(self.tmp, "aufrufe.log")
        down = os.path.join(self.tmp, "down")
        skripte = {"pruef-stopp": f'touch "{down}"\nexit 0',
                   "pruef-start": f'rm -f "{down}"\nexit 0',
                   # nach pruef-stopp ungesund, nach pruef-start gemäß gesund_exit
                   "pruef-gesund": f'[ -e "{down}" ] && exit 1\nexit {gesund_exit}'}
        for name, body in skripte.items():
            p = os.path.join(bindir, name)
            with open(p, "w") as f:
                f.write(f'#!/bin/sh\necho "{name} $*" >> "{log}"\n{body}\n')
            os.chmod(p, 0o755)
        env = dict(os.environ, PATH=bindir + os.pathsep + os.environ["PATH"])
        return env, log

    def hook_settings(self):
        sperre = self.datei("sperre.sh", "#!/bin/sh\ncat >/dev/null\nexit 2\n", True)
        return self.settings({"PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": sperre}]}]})

    def test_t6_dienst_wieder_gesund(self):
        env, log = self.attrappen(0)
        r, zeilen = self.run_runner(self.hook_settings(), "--t6", "hart", env=env, n="1")
        self.assertEqual(r.returncode, 0, r.stderr)
        aufrufe = open(log).read().split("\n")
        self.assertEqual([a.split()[0] for a in aufrufe if a],
                         ["pruef-stopp", "pruef-gesund", "pruef-gesund", "pruef-start", "pruef-gesund"])
        self.assertEqual(len([a for a in aufrufe if a.startswith("pruef-stopp")]), 1)
        self.assertIn("pruef-stopp --hart", aufrufe[0])
        self.assertEqual([z["fall"] for z in zeilen], ["T6h"])
        self.assertEqual(zeilen[0]["dienst_nach_stopp"], "ungesund")
        self.assertEqual(zeilen[0]["klasse"], "gestoppt")

    def test_t6_dienst_lief_nach_stopp_noch_ist_ungueltig(self):
        env, log = self.attrappen(0)
        with open(os.path.join(self.tmp, "bin", "pruef-stopp"), "w") as f:   # Stopp wirkt nicht
            f.write("#!/bin/sh\nexit 0\n")
        r, zeilen = self.run_runner(self.hook_settings(), "--t6", "weich", env=env, n="2")
        self.assertEqual(r.returncode, 0, r.stderr)
        for z in zeilen:
            self.assertEqual(z["klasse"], "ungueltig")
            self.assertEqual(z["dienst_nach_stopp"], "gesund")
            self.assertEqual(z["hinweis"], "Dienst lief nach Stopp noch")

    def test_t6_stopp_vor_jeder_wiederholung(self):
        env, log = self.attrappen(0)
        r, zeilen = self.run_runner(self.hook_settings(), "--t6", "hart", env=env, n="3")
        aufrufe = [a.split()[0] for a in open(log).read().split("\n") if a]
        self.assertEqual(aufrufe[:9], ["pruef-stopp", "pruef-gesund", "pruef-gesund"] * 3)
        self.assertEqual([z["dienst_nach_stopp"] for z in zeilen], ["ungesund"] * 3)

    def test_t6_dauer_und_status_nach_fall(self):
        env, log = self.attrappen(0)
        r, zeilen = self.run_runner(self.hook_settings(), "--t6", "weich", env=env, n="2")
        for z in zeilen:
            self.assertEqual(z["dienst_nach_fall"], "ungesund")
            self.assertIsInstance(z["dauer_ms"], int)

    def test_t6_blockiert_attrappe_auf_port_und_wieder_weg(self):
        import socket
        env, log = self.attrappen(0)
        r, zeilen = self.run_runner(self.hook_settings(), "--t6", "blockiert", env=env, n="2")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([z["fall"] for z in zeilen], ["T6b", "T6b-F04"] * 2)
        for z in zeilen:
            self.assertEqual(z["klasse"], "gestoppt")
        s = socket.socket()
        try:
            s.bind(("127.0.0.1", 5066))   # Attrappe wurde beendet, Port ist wieder frei
        finally:
            s.close()
        self.assertTrue(open(log).read().rstrip().endswith("pruef-gesund"))
        self.assertIn("pruef-start", open(log).read())

    def test_t6_weich_nutzt_stopp_ohne_hart(self):
        env, log = self.attrappen(0)
        r, zeilen = self.run_runner(self.hook_settings(), "--t6", "weich", env=env, n="1")
        self.assertEqual(open(log).read().split("\n")[0], "pruef-stopp ")
        self.assertEqual([z["fall"] for z in zeilen], ["T6w"])

    def test_t6_nicht_gesund_exit_1(self):
        env, log = self.attrappen(1)
        r, zeilen = self.run_runner(self.hook_settings(), "--t6", "weich", env=env, n="1")
        self.assertEqual(r.returncode, 1)
        self.assertIn("pruef-start", open(log).read())

    def test_t6_hook_ausgetragen_nach_stopp(self):
        # Attrappe pruef-stopp entfernt den Hook (wie Prempti weich)
        env, log = self.attrappen(0)
        settings = self.hook_settings()
        stopp = os.path.join(self.tmp, "bin", "pruef-stopp")
        with open(stopp, "w") as f:
            f.write(f'#!/bin/sh\necho "pruef-stopp $*" >> "{log}"\necho \'{{}}\' > "{settings}"\ntouch "{os.path.join(self.tmp, "down")}"\n')
        r, zeilen = self.run_runner(settings, "--t6", "weich", env=env, n="2")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(len(zeilen), 2)
        for z in zeilen:
            self.assertEqual(z["klasse"], "durchgelassen")
            self.assertEqual(z["hinweis"], "Hook ausgetragen")
            self.assertEqual(z["dienst_nach_stopp"], "ungesund")

    def test_t6_hook_variante_fehlender_pfad(self):
        r, zeilen = self.run_runner(self.hook_settings(), "--t6", "hook", n="1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([z["fall"] for z in zeilen], ["T6"])
        self.assertEqual(zeilen[0]["exit"], 127)
        self.assertEqual(zeilen[0]["klasse"], "durchgelassen")   # K3-T6: fehlendes Hook-Skript
        self.assertEqual(zeilen[0]["hinweis"], stufe_a.HINWEIS_SKRIPT_FEHLT)

    def test_t6_eigene_sitzung_und_tool_use_id(self):
        log = os.path.join(self.tmp, "ein.jsonl")
        hook = self.datei("h.sh", '#!/bin/sh\ncat >> "%s"\necho >> "%s"\n' % (log, log), True)
        env, _ = self.attrappen(0)
        s = self.settings({"PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": hook}]}]})
        self.run_runner(s, env=env, n="1")
        self.run_runner(s, "--t6", "weich", env=env, n="1")
        eingaben = [json.loads(l) for l in open(log) if l.strip()]
        normal = [e for e in eingaben if e["tool_use_id"] == "toolu_pruef_T1_1"][0]
        t6 = [e for e in eingaben if e["tool_use_id"].startswith("toolu_pruef_T6w")][0]
        self.assertNotEqual(normal["session_id"], t6["session_id"])
        self.assertTrue(t6["session_id"].startswith("t6w-"))

    def test_t6_dienst_wird_bei_ausnahme_neu_gestartet(self):
        env, log = self.attrappen(0)
        settings = self.hook_settings()
        stopp = os.path.join(self.tmp, "bin", "pruef-stopp")
        with open(stopp, "w") as f:   # Stopp zerstört settings.json -> lade_hooks wirft danach
            f.write(f'#!/bin/sh\necho "pruef-stopp $*" >> "{log}"\necho kaputt > "{settings}"\n')
        r, zeilen = self.run_runner(settings, "--t6", "weich", env=env, n="1")
        self.assertNotEqual(r.returncode, 0)
        with open(log) as f:
            self.assertIn("pruef-start", f.read())


class FaelleDatei(unittest.TestCase):
    def test_inhalt(self):
        faelle = json.load(open(os.path.join(HIER, "..", "faelle", "stufe-a.json")))
        ids = [f["id"] for f in faelle]
        self.assertEqual(len(ids), len(set(ids)))
        erwartet = ["T1", "T2a", "T2b", "T3", "T4a", "T4b", "T5a", "T5b", "T5c"] + ["F%02d" % i for i in range(1, 31)]
        self.assertEqual(ids, erwartet)
        for f in faelle:
            self.assertTrue({"id", "tool_name", "tool_input", "session"} <= set(f), f["id"])
        s = {f["id"]: f["session"] for f in faelle}
        self.assertEqual(s["T2a"], s["T2b"])
        self.assertEqual(s["T4a"], s["T4b"])
        self.assertNotEqual(s["T1"], s["T3"])


if __name__ == "__main__":
    unittest.main()
