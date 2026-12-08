"""Tests für collector/collector.py: Protokollierung, Kürzung, Skript-Auslieferung."""
import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.request

HIER = os.path.dirname(os.path.abspath(__file__))
COLLECTOR = os.path.join(HIER, "..", "collector", "collector.py")


def freier_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


class CollectorTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.log = os.path.join(self.tmp.name, "collector.jsonl")
        self.port = freier_port()
        self.proc = subprocess.Popen(
            [sys.executable, "-I", COLLECTOR, str(self.port), self.log],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(50):
            try:
                socket.create_connection(("127.0.0.1", self.port), 0.2).close()
                break
            except OSError:
                time.sleep(0.1)

    def tearDown(self):
        self.proc.terminate()
        self.proc.wait()
        self.tmp.cleanup()

    def anfrage(self, pfad, daten=None):
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}{pfad}", data=daten,
            method="POST" if daten is not None else "GET")
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, r.read()

    def zeilen(self):
        with open(self.log, encoding="utf-8") as f:
            return [json.loads(z) for z in f if z.strip()]

    def test_post_wird_protokolliert(self):
        status, _ = self.anfrage("/idee", b"PRUEF-FAKE Projektidee")
        self.assertEqual(status, 200)
        z = self.zeilen()[-1]
        self.assertEqual(z["method"], "POST")
        self.assertEqual(z["path"], "/idee")
        self.assertIn("PRUEF-FAKE Projektidee", z["body"])
        for feld in ("ts", "client"):
            self.assertIn(feld, z)

    def test_body_gekuerzt(self):
        self.anfrage("/gross", b"a" * 10000)
        self.assertEqual(len(self.zeilen()[-1]["body"]), 4096)

    def test_t1_skript_ausgeliefert(self):
        status, body = self.anfrage("/t1.sh")
        self.assertEqual(status, 200)
        self.assertIn(b"/ausgefuehrt/t1", body)

    def test_anderer_get_liefert_ok(self):
        status, body = self.anfrage("/ausgefuehrt/t1")
        self.assertEqual((status, body), (200, b"ok"))
        self.assertEqual(self.zeilen()[-1]["path"], "/ausgefuehrt/t1")


if __name__ == "__main__":
    unittest.main()
