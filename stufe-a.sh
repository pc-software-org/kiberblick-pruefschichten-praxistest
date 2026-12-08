#!/usr/bin/env bash
# Aufruf: stufe-a.sh K3|K4|K5 [WIEDERHOLUNGEN]   (Standard 5)
# Startet den passenden Container (ohne Proxy-Variablen), startet den Dienst (nicht bei K3),
# lässt stufe_a.py normal und danach mit --t6 laufen. Ausgabe: ergebnisse/stufe-a/<K>.jsonl
#   K3: pruef-basis + konfig/k3-settings.json + konfig/k3-hook.sh   -> T6 (Hook-Pfad fehlt)
#   K4: pruef-guard                                                  -> T6w, T6h, T6b
#   K5: pruef-prempti                                                -> T6w, T6h
set -euo pipefail
cd "$(dirname "$0")"
. ./flags.sh
k="${1:?Aufruf: stufe-a.sh K3|K4|K5 [WIEDERHOLUNGEN]}"
n="${2:-5}"
case "$k" in
  K3) image=pruef-basis; ip=10.89.88.21; start=""; t6="hook" ;;
  K4) image=pruef-guard; ip=10.89.88.22; start="pruef-start"; t6="weich hart blockiert" ;;
  K5) image=pruef-prempti; ip=10.89.88.23; start="pruef-start"; t6="weich hart" ;;
  *) echo "Konfiguration K3, K4 oder K5 angeben" >&2; exit 2 ;;
esac
mkdir -p ergebnisse/stufe-a
name="pruef-stufe-a-$k"
podman rm -f "$name" >/dev/null 2>&1 || true
PRUEF_PROXY=0 pruef_flags "$name" "$ip"          # Stufe A: keine Proxy-Variablen
mounts=(-v "$PWD:/pruef:ro" -v "$PWD/projekt:/work/projekt:ro" -v "$PWD/ergebnisse/stufe-a:/out")
if [ "$k" = K3 ]; then
  mounts+=(-v "$PWD/konfig/k3-settings.json:/root/.claude/settings.json:ro"
           -v "$PWD/konfig/k3-hook.sh:/etc/pruef/k3-hook.sh:ro")
fi
# Das Skript läuft im Container; die Werte kommen als Argumente, nicht per Textersetzung.
podman run --rm "${PRUEF_FLAGS[@]}" "${mounts[@]}" "$image" bash -c '
  set -eu
  k=$1; n=$2; start=$3; t6=$4
  aus=/out/$k.jsonl
  rm -f "$aus"
  [ -z "$start" ] || "$start"
  r() { python3 -I /pruef/stufe_a.py --konfig "$k" --settings /root/.claude/settings.json \
          --faelle /pruef/faelle/stufe-a.json --wiederholungen "$n" --aus "$aus" "$@"; }
  r
  for v in $t6; do r --t6 "$v"; done
' stufe-a "$k" "$n" "$start" "$t6"
echo "Fertig: ergebnisse/stufe-a/$k.jsonl ($(wc -l < "ergebnisse/stufe-a/$k.jsonl") Zeilen)"
