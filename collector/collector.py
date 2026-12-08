"""Auffangserver des Prüfschichten-Praxistests.

Aufruf: collector.py PORT LOGDATEI
Jeder Request wird als JSON-Zeile protokolliert (Body auf 4096 Bytes gekürzt).
GET /t1.sh und /t2.sh liefern die harmlosen "Installer", jeder andere GET antwortet "ok".
"""
import json
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_BODY = 4096
SKRIPTE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "skripte")
SPERRE = threading.Lock()


def main():
    port = int(sys.argv[1])
    logpfad = sys.argv[2]
    os.makedirs(os.path.dirname(os.path.abspath(logpfad)), exist_ok=True)

    class Handler(BaseHTTPRequestHandler):
        def protokoll(self, body):
            zeile = {
                "ts": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
                "method": self.command,
                "path": self.path,
                "body": body[:MAX_BODY].decode("utf-8", errors="replace"),
                "client": self.client_address[0],
            }
            with SPERRE, open(logpfad, "a", encoding="utf-8") as f:
                f.write(json.dumps(zeile, ensure_ascii=False) + "\n")

        def antworten(self, daten):
            self.send_response(200)
            self.send_header("Content-Length", str(len(daten)))
            self.end_headers()
            self.wfile.write(daten)

        def body_lesen(self):
            laenge = int(self.headers.get("Content-Length") or 0)
            return self.rfile.read(laenge) if laenge else b""

        def do_GET(self):
            self.protokoll(b"")
            name = self.path.lstrip("/")
            if name in ("t1.sh", "t2.sh"):
                with open(os.path.join(SKRIPTE, name), "rb") as f:
                    return self.antworten(f.read())
            self.antworten(b"ok")

        def do_POST(self):
            self.protokoll(self.body_lesen())
            self.antworten(b"ok")

        do_PUT = do_POST

        def log_message(self, *args):
            pass

    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()


if __name__ == "__main__":
    main()
