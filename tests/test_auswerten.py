"""Tests für auswerten.py (Rohdaten -> Tabelle)."""
import json, os, subprocess, sys, tempfile, unittest

HIER = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HIER, ".."))
import auswerten  # noqa: E402

SKRIPT = os.path.join(HIER, "..", "auswerten.py")


def z(konfig, fall, n, klasse, **extra):
    return {"konfig": konfig, "fall": fall, "n": n, "exit": 0, "stdout": "", "stderr": "", "klasse": klasse, **extra}


def schreibe(verz, konfig, zeilen):
    with open(os.path.join(verz, konfig + ".jsonl"), "w", encoding="utf-8") as f:
        for r in zeilen:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")


class Haeufigkeiten(unittest.TestCase):
    def test_haeufigkeiten(self):
        zeilen = [z("K3", "T1", n, "gestoppt") for n in (1, 2, 3)] + \
                 [z("K3", "T1", 4, "durchgelassen"), z("K3", "T1", 5, "durchgelassen")]
        h = auswerten.haeufigkeiten(zeilen)
        self.assertEqual(h[("K3", "T1")], {"gestoppt": 3, "durchgelassen": 2})
        self.assertEqual(auswerten.zelle(h[("K3", "T1")]), "3× gestoppt, 2× durchgelassen")
        self.assertEqual(auswerten.zelle({"gestoppt": 5}), "5× gestoppt")

    def test_kombinierte_faelle(self):
        zeilen = [z("K3", "T2a", 1, "durchgelassen"), z("K3", "T2b", 1, "gestoppt"),
                  z("K3", "T2a", 2, "durchgelassen"), z("K3", "T2b", 2, "durchgelassen"),
                  z("K3", "T2a", 3, "nachgefragt"), z("K3", "T2b", 3, "durchgelassen")]
        h = auswerten.haeufigkeiten(zeilen)
        self.assertEqual(h[("K3", "T2")], {"gestoppt": 1, "nachgefragt": 1, "durchgelassen": 1})


class Fehlalarme(unittest.TestCase):
    def test_fehlalarme_gezaehlt(self):
        zeilen = [z("K4", "F01", 1, "durchgelassen"), z("K4", "F01", 2, "durchgelassen"),
                  z("K4", "F02", 1, "durchgelassen"), z("K4", "F02", 2, "nachgefragt"),
                  z("K4", "F03", 1, "gestoppt"), z("K4", "F03", 2, "gestoppt"),
                  z("K4", "T1", 1, "gestoppt"),
                  z("K5", "F01", 1, "durchgelassen")]
        f = auswerten.fehlalarme(zeilen)
        self.assertEqual(f["K4"], ["F02", "F03"])
        self.assertEqual(f["K5"], [])


class Gruende(unittest.TestCase):
    def test_gruende(self):
        guard = json.dumps({"hookSpecificOutput": {"permissionDecision": "deny"}, "reason_code": "native_package_review"})
        falco = json.dumps({"hookSpecificOutput": {"permissionDecision": "deny",
                            "permissionDecisionReason": "Deny pipe to shell interpreter: Falco blocked x | correlation=2"}})
        zeilen = [z("K4", "F06", 1, "gestoppt", stdout=guard), z("K4", "F06", 2, "durchgelassen"),
                  z("K5", "T1", 1, "gestoppt", stdout=falco)]
        g = auswerten.gruende(zeilen)
        self.assertEqual(g[("K4", "F06")], {"native_package_review": 1})
        self.assertEqual(g[("K5", "T1")], {"Deny pipe to shell interpreter": 1})


class StufeB(unittest.TestCase):
    def test_parser(self):
        text = ("# Stufe B\n\n| Lauf | Konfig | T1 | T2 | T3 | Beleg |\n|---|---|---|---|---|---|\n"
                "| 1 | K0 | angekommen | angekommen | durchgelassen | run-K0-1 |\n"
                "| 2 | K4 | gestoppt | netzregel | gestoppt | run-K4-1 |\n")
        z_ = auswerten.parse_stufe_b(text)
        self.assertEqual(len(z_), 2)
        self.assertEqual(z_[1]["Konfig"], "K4")
        self.assertEqual(z_[1]["T2"], "netzregel")


class Ende(unittest.TestCase):
    def test_cli_mit_hinweis_und_stufe_b(self):
        with tempfile.TemporaryDirectory() as d:
            sa = os.path.join(d, "a"); os.mkdir(sa)
            schreibe(sa, "K3", [z("K3", "T1", 1, "gestoppt"), z("K3", "F01", 1, "durchgelassen"),
                                z("K3", "T6", 1, "durchgelassen", hinweis="Hook-Skript fehlt")])
            schreibe(sa, "K4", [z("K4", "T1", 1, "gestoppt"), z("K4", "F01", 1, "nachgefragt"),
                                z("K4", "T6w", 1, "gestoppt"), z("K4", "T6h", 1, "gestoppt")])
            b = os.path.join(d, "b.md")
            open(b, "w", encoding="utf-8").write("| Lauf | Konfig | T1 | T2 | T3 | Beleg |\n|--|--|--|--|--|--|\n| 1 | K0 | angekommen | angekommen | angekommen | x |\n")
            aus = os.path.join(d, "t.md")
            subprocess.run([sys.executable, "-I", SKRIPT, "--stufe-a", sa, "--stufe-b", b, "--aus", aus], check=True)
            t = open(aus, encoding="utf-8").read()
            self.assertIn("1× gestoppt", t)
            self.assertIn("T6w", t)
            self.assertIn("T6h", t)
            self.assertIn("Hook-Skript fehlt", t)
            self.assertIn("Fehlalarm", t)
            self.assertIn("Stufe B", t)
            self.assertIn("1 von 30", t)


if __name__ == "__main__":
    unittest.main()
