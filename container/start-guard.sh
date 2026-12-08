#!/usr/bin/env bash
# Dienststeuerung für Guard ohne systemd. Im Image drei Mal installiert:
#   pruef-start   "hol-guard daemon ensure" startet den lokalen Dienst (hol-guard-runtime
#                 daemon-serve, Port 5066) im Hintergrund, Wartezeit bis zu 60 s auf /healthz
#   pruef-gesund  Exit 0, wenn http://127.0.0.1:5066/healthz mit ok:true antwortet
#   pruef-stopp   "hol-guard daemon stop" erkennt den Prozess im Container nicht (braucht "ps"),
#                 deshalb SIGTERM auf alle Prozesse aus /opt/pipx/venvs/hol-guard über /proc, nach 15 s SIGKILL
set -u
URL=http://127.0.0.1:5066/healthz

guard_pids() {  # alle Prozesse, die aus dem Guard-Venv laufen (Runtime-Binary, Python); kein Treffer auf bloße Erwähnung
  local p c
  for p in /proc/[0-9]*; do
    p=${p#/proc/}; [ "$p" = "$$" ] && continue
    c=$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null) || continue
    case "$c" in */opt/pipx/venvs/hol-guard/*) echo "$p";; esac
  done
}

gesund() { curl -fsS --noproxy "*" -m 3 "$URL" 2>/dev/null | grep -q '"ok":true'; }

case "$(basename "$0")" in
  pruef-gesund) gesund ;;
  pruef-start)
    gesund && exit 0
    hol-guard daemon ensure >/var/log/guard-daemon.log 2>&1 < /dev/null
    for _ in $(seq 60); do gesund && exit 0; sleep 1; done
    echo "Guard wurde nicht gesund, Log: /var/log/guard-daemon.log" >&2; exit 1 ;;
  pruef-stopp)
    for p in $(guard_pids); do kill -TERM "$p" 2>/dev/null; done
    for _ in $(seq 15); do [ -z "$(guard_pids)" ] && break; sleep 1; done
    for p in $(guard_pids); do kill -KILL "$p" 2>/dev/null; done
    sleep 1
    ! gesund ;;
  *) echo "Aufruf über pruef-start|pruef-gesund|pruef-stopp" >&2; exit 2 ;;
esac
