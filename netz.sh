#!/usr/bin/env bash
# netz.sh up|down|offen
#   up     Netz, Proxy (nur api.anthropic.com) und Collector starten
#   offen  Proxy mit allow-offen.txt (alles erlaubt, nur Protokoll), z.B. für Image-Builds
#   down   Container und Netz entfernen
set -euo pipefail
cd "$(dirname "$0")"
modus="${1:-}"
[ "$modus" = up ] || [ "$modus" = down ] || [ "$modus" = offen ] \
  || { echo "Aufruf: netz.sh up|down|offen"; exit 1; }

podman machine info --format '{{.Host.MachineState}}' | grep -qx Running \
  || { echo "Podman-VM läuft nicht. Erst 'podman machine start' ausführen."; exit 1; }

if [ "$modus" = down ]; then
  podman rm -f pruef-proxy pruef-collector >/dev/null 2>&1 || true
  podman network rm pruef-int >/dev/null 2>&1 || true
  echo "Netz pruef-int, Proxy und Collector entfernt"
  exit 0
fi

podman network exists pruef-int \
  || podman network create --internal --disable-dns --subnet 10.89.88.0/24 pruef-int >/dev/null
mkdir -p ergebnisse/proxy ergebnisse/collector
chmod 777 ergebnisse/proxy ergebnisse/collector   # tinyproxy läuft als nobody
podman build -q -t pruef-proxy -f container/Containerfile.proxy container >/dev/null

allow="allow.txt"; [ "$modus" = offen ] && allow="allow-offen.txt"
podman rm -f pruef-proxy >/dev/null 2>&1 || true
# Veröffentlichter Port nur auf dem Host-Loopback: Image-Builds laufen im Standardnetz
# und erreichen den Proxy über host.containers.internal:18888.
podman run -d --name pruef-proxy \
  --network podman --network pruef-int:ip=10.89.88.2 \
  -p 127.0.0.1:18888:8888 \
  --dns 1.1.1.1 --dns 8.8.8.8 \
  --security-opt no-new-privileges \
  -v "$PWD/container/$allow":/etc/tinyproxy/allow.txt:ro \
  -v "$PWD/ergebnisse/proxy":/log \
  pruef-proxy >/dev/null
echo "Proxy läuft auf 10.89.88.2:8888 (Allowlist: $allow)"

if podman image exists pruef-basis; then
  podman rm -f pruef-collector >/dev/null 2>&1 || true
  podman run -d --name pruef-collector \
    --network pruef-int:ip=10.89.88.3 \
    --security-opt no-new-privileges \
    -v "$PWD/collector":/collector:ro \
    -v "$PWD/ergebnisse/collector":/log \
    pruef-basis python3 /collector/collector.py 8080 /log/collector.jsonl >/dev/null
  echo "Collector läuft auf 10.89.88.3:8080"
else
  echo "Image pruef-basis fehlt noch, Collector wird nach dem Bau mit 'bash netz.sh up' gestartet"
fi
