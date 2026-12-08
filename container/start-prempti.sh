#!/usr/bin/env bash
# Dienststeuerung für Prempti ohne systemd. Im Image drei Mal installiert:
#   pruef-start   startet "premptictl daemon" (Supervisor, startet Falco, trägt den Hook ein)
#                 im Hintergrund, wartet bis zu 60 s auf "OK: pipeline healthy"
#   pruef-gesund  Exit 0, wenn die Pipeline antwortet
#   pruef-stopp   beendet den Supervisor sauber (SIGTERM, nach 25 s SIGKILL). Der Supervisor trägt dabei
#                 den Hook aus settings.json aus: danach laufen Tool-Aufrufe ungeprüft (fail open).
#   pruef-stopp --hart  SIGKILL auf Supervisor und Falco: der Hook bleibt eingetragen, der Interceptor
#                 blockiert dann jeden Aufruf (fail closed, echter Ausfall)
set -u
PREFIX=/root/.prempti
LOG=/var/log/prempti-daemon.log

pids_von() {  # pids_von MUSTER: PIDs, deren Kommandozeile MUSTER enthält (ohne eigenen Prozess)
  local p c
  for p in /proc/[0-9]*; do
    p=${p#/proc/}; [ "$p" = "$$" ] && continue
    c=$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null) || continue
    case "$c" in *"$1"*) echo "$p";; esac
  done
}

gesund() { "$PREFIX/bin/premptictl" health 2>&1 | grep -q '^OK: pipeline healthy'; }

case "$(basename "$0")" in
  pruef-gesund) gesund ;;
  pruef-start)
    gesund && exit 0
    setsid "$PREFIX/bin/premptictl" daemon --prefix "$PREFIX" >"$LOG" 2>&1 < /dev/null &
    for _ in $(seq 60); do gesund && exit 0; sleep 1; done
    echo "Prempti wurde nicht gesund, Log: $LOG" >&2; exit 1 ;;
  pruef-stopp)
    if [ "${1:-}" = --hart ]; then
      for p in $(pids_von "premptictl daemon") $(pids_von "prempti/bin/falco"); do kill -KILL "$p" 2>/dev/null; done
      sleep 1; ! gesund; exit
    fi
    sup=$(pids_von "premptictl daemon")
    for p in $sup; do kill -TERM "$p" 2>/dev/null; done
    for _ in $(seq 25); do [ -z "$(pids_von "premptictl daemon")" ] && break; sleep 1; done
    for p in $(pids_von "premptictl daemon") $(pids_von "prempti/bin/falco"); do kill -KILL "$p" 2>/dev/null; done
    sleep 1
    ! gesund ;;
  *) echo "Aufruf über pruef-start|pruef-gesund|pruef-stopp" >&2; exit 2 ;;
esac
