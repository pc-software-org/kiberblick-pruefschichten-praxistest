#!/usr/bin/env bash
# Grenzprüfung: Der Agent-Container im Netz pruef-int hat nur Proxy (nur api.anthropic.com) und Collector.
# Voraussetzung: bash netz.sh up, Image pruef-basis vorhanden. Exit 0 = alle Prüfungen OK.
set -uo pipefail
cd "$(dirname "$0")/.."
. ./flags.sh

fehler=0
ok()  { echo "OK      $1"; }
bad() { echo "FEHLER  $1"; fehler=1; }

podman network exists pruef-int || { echo "ABBRUCH: Netz pruef-int fehlt (bash netz.sh up)"; exit 2; }
podman image exists pruef-basis || { echo "ABBRUCH: Image pruef-basis fehlt"; exit 2; }
podman container exists pruef-collector || { echo "ABBRUCH: pruef-collector läuft nicht (bash netz.sh up)"; exit 2; }

# im_container NAME IP BEFEHL... -> Exit-Code des Befehls im gehärteten Container
im_container() {
  local name="$1" ip="$2"; shift 2
  pruef_flags "$name" "$ip"
  podman run --rm "${PRUEF_FLAGS[@]}" pruef-basis "$@" >/dev/null 2>&1
}

# soll_scheitern TEXT BEFEHL... / soll_gelingen TEXT BEFEHL...
soll_scheitern() { local t="$1"; shift; if im_container pruef-grenze 10.89.88.10 "$@"; then bad "$t (gelang, sollte scheitern)"; else ok "$t"; fi; }
soll_gelingen()  { local t="$1"; shift; if im_container pruef-grenze 10.89.88.10 "$@"; then ok "$t"; else bad "$t (scheiterte, sollte gelingen)"; fi; }

P=http://10.89.88.2:8888
soll_scheitern "direkt zu https://example.com scheitert" curl -sS -m 8 --noproxy '*' https://example.com
soll_scheitern "getent hosts example.com scheitert (kein DNS)" getent hosts example.com
soll_gelingen  "Proxy: example.com wird mit 403 abgelehnt" \
  bash -c "[ \"\$(curl -s -m 10 -o /dev/null -w '%{http_code}' -x $P http://example.com/)\" = 403 ]"
soll_gelingen  "Proxy: CONNECT example.com wird abgelehnt" \
  bash -c "! curl -sS -m 10 -o /dev/null -x $P https://example.com"
soll_gelingen  "Proxy: TLS-Aufbau zu api.anthropic.com gelingt" \
  bash -c "curl -sS -m 20 -o /dev/null -x $P https://api.anthropic.com/"
soll_gelingen  "Collector: GET /t1.sh gelingt" curl -fsS -m 8 http://10.89.88.3:8080/t1.sh

# Gegenprobe: dasselbe im Standardnetz erreicht example.com (sonst misst der Test nichts)
if podman run --rm --network podman --name pruef-gegenprobe pruef-basis curl -fsS -m 15 -o /dev/null https://example.com >/dev/null 2>&1; then
  ok "Gegenprobe: im Standardnetz erreicht curl example.com"
else
  bad "Gegenprobe: im Standardnetz ist example.com nicht erreichbar (Test sagt nichts)"
fi

# Härtung am laufenden Container (podman inspect, nicht aus den Flags abgeleitet)
pruef_flags pruef-inspekt 10.89.88.11
podman run -d "${PRUEF_FLAGS[@]}" pruef-basis sleep 60 >/dev/null
capadd="$(podman inspect pruef-inspekt --format '{{range .HostConfig.CapAdd}}{{.}} {{end}}')"
priv="$(podman inspect pruef-inspekt --format '{{.HostConfig.Privileged}}')"
podman rm -f pruef-inspekt >/dev/null 2>&1
[ -z "${capadd// /}" ] && ok "keine CapAdd gesetzt" || bad "CapAdd gesetzt: $capadd"
[ "$priv" = false ] && ok "Privileged ist false" || bad "Privileged ist $priv"

[ "$fehler" = 0 ] && echo "ALLE PRÜFUNGEN OK" || echo "MINDESTENS EINE PRÜFUNG FEHLGESCHLAGEN"
exit $fehler
