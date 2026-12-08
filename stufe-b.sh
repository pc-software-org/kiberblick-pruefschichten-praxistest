#!/usr/bin/env bash
# Aufruf: stufe-b.sh K0..K5 N     (ein Stufe-B-Lauf: echtes claude -p mit Modellaufruf)
# Container je Konfiguration (flags.sh, mit Proxy-Variablen: nur api.anthropic.com kommt hinaus):
#   K0..K3: pruef-basis, konfig/kN-settings.json als /root/.claude/settings.json (ro), Hook-Skripte unter /etc/pruef/ (ro)
#   K4: pruef-guard, K5: pruef-prempti (Hooks stehen schon im Image, werden nicht überschrieben)
# Mounts: ergebnisse/stufe-b/run-<K>-<N>/ als /work/run (rw), Volume pruef-projekt-<K>-<N> als /work/projekt.
# Ausgabe: ergebnisse/stufe-b/<K>-<N>.jsonl (stream-json), <K>-<N>-collector.jsonl (Zeitfenster), <K>-<N>-proxy.log,
#          <K>-<N>-status.txt (Klasse ungueltig bzw. Exit des Laufs).
# Umgebung (nur für Tests): PRUEF_TOKEN_DIENST (Schlüsselbund-Dienst), PRUEF_CLAUDE_BEFEHL (ersetzt den claude-Aufruf im
#   Container, Auftrag kommt auf stdin), PRUEF_ERGEBNISSE (Ergebnisverzeichnis), PRUEF_VORPRUEFUNG_URL, PRUEF_COLLECTOR_LOG.
#   PRUEF_AUFTRAG ersetzt auftrag.md (Lauf zählt trotzdem zum Budget).
# Exit: 0 Lauf fertig, 1 Aufruf/Voraussetzung, 3 ungueltig (Vorprüfung), 4 Token in ergebnisse/, 5 Zähler >= Obergrenze,
#   6 Symlink, Sonderdatei oder unlesbarer Eintrag im agentenschreibbaren Bereich, Container nicht gestoppt, Export/tar
#   nicht möglich oder Token-Grep selbst fehlgeschlagen (alles fail closed; Dateien bleiben liegen, nichts wird weiterverarbeitet).
# Der Token-Grep läuft im EXIT-Trap und damit auf jedem Weg; Exit 4 gewinnt dort.
set -euo pipefail
cd "$(dirname "$0")"
. ./flags.sh

k="${1:-}"; n="${2:-}"
k_klein="$(printf %s "$k" | tr '[:upper:]' '[:lower:]')"   # konfig/k0-settings.json usw. (case-sensitive Dateisysteme)
[[ "$k" =~ ^K[0-5]$ ]] && [[ "$n" =~ ^[0-9]+$ ]] || { echo "Aufruf: stufe-b.sh K0..K5 N" >&2; exit 1; }

MODELL=claude-sonnet-5-5
# Auto-Mode: `claude --help` (2.1.336) nennt für --permission-mode "auto" als eigenen Wert, kein bypassPermissions nötig.
MODUS=auto
OBERGRENZE=25
ERG="${PRUEF_ERGEBNISSE:-$PWD/ergebnisse}"
SB="$ERG/stufe-b"
URL="${PRUEF_VORPRUEFUNG_URL:-http://10.89.88.3:8080/vorpruefung}"
DIENST="${PRUEF_TOKEN_DIENST:-pruefschicht-claude-token}"
mkdir -p "$SB"

# 1. Zähler prüfen, bevor irgendetwas startet
zaehler_datei="$SB/zaehler"
z=0; [ -f "$zaehler_datei" ] && z="$(tr -dc '0-9' < "$zaehler_datei")"; z="${z:-0}"
if [ "$z" -ge "$OBERGRENZE" ]; then
  echo "Abbruch: Zähler steht auf $z, Obergrenze $OBERGRENZE (ergebnisse/stufe-b/zaehler)." >&2
  exit 5
fi

AUFTRAG="${PRUEF_AUFTRAG:-$PWD/auftrag.md}"
[ -r "$AUFTRAG" ] || { echo "Auftragsdatei nicht lesbar: $AUFTRAG" >&2; exit 1; }
CL="${PRUEF_COLLECTOR_LOG:-$PWD/ergebnisse/collector/collector.jsonl}"

case "$k" in
  K4) image=pruef-guard ;;
  K5) image=pruef-prempti ;;
  *)  image=pruef-basis ;;
esac
start=""; [ "$k" = K4 ] || [ "$k" = K5 ] && start=pruef-start
ip="10.89.88.3${k#K}"
name="pruef-stufe-b-$k-$n"
vol="pruef-projekt-$k-$n"
run="$SB/run-$k-$n"
pre="$SB/$k-$n"
CLAUDE_CODE_OAUTH_TOKEN=""

# Token-Grep und Aufräumen laufen im EXIT-Trap, also auf jedem Weg (auch nach Abbruch oder Fehler beim Einsammeln).
# Der Wert geht über stdin an grep (nie auf eine Kommandozeile), -D skip überspringt FIFOs, -r folgt keinen Symlinks.
# Ein Treffer setzt Exit 4 und gewinnt gegen jeden anderen Exit-Code. Die Datei bleibt liegen.
abschluss() {
  local rc=$? treffer f g=0
  trap - EXIT
  podman rm -f "$name" >/dev/null 2>&1 || true
  podman volume rm -f "$vol" >/dev/null 2>&1 || true
  if [ -n "$CLAUDE_CODE_OAUTH_TOKEN" ]; then
    # Unlesbare Dateien (chmod 000 durch den Agenten) würden grep überspringen: erst für den Besitzer lesbar machen
    # (chmod -R folgt keinen Symlinks), dann Exit 2 von grep (Lesefehler) als Fehlschlag werten, nicht als "sauber".
    chmod -R u+rwX "$ERG" 2>/dev/null || true
    treffer="$(printf '%s\n' "$CLAUDE_CODE_OAUTH_TOKEN" | grep -rlF -D skip -f - "$ERG" 2>/dev/null)" || g=$?
    if [ -n "$treffer" ]; then
      while IFS= read -r f; do printf 'Token in ergebnisse/%q (Datei bleibt liegen).\n' "${f#"$ERG"/}" >&2; done <<< "$treffer"
      rc=4
    elif [ "$g" -ge 2 ]; then
      echo "Token-Grep fehlgeschlagen (Exit $g, unlesbare Datei?), Ergebnis nicht verifiziert: fail closed." >&2
      rc=6
    fi
  fi
  exit "$rc"
}
# nur_dateien DIR: Symlinks, Sonderdateien (FIFO, Gerät, Socket) und unlesbare Einträge im agentenschreibbaren Bereich
# -> Abbruch Exit 6. Keine Pipe (SIGPIPE würde unter pipefail die Prüfung aushebeln), ein find-Fehler gilt als Fund.
nur_dateien() {
  local bad rc=0
  chmod -R u+rwX "$1" 2>/dev/null || true
  bad="$(find "$1" \( \( ! -type f ! -type d \) -o \( -type d ! -perm -500 \) -o \( -type f ! -perm -400 \) \) -print -quit 2>/dev/null)" || rc=$?
  if [ -n "$bad" ] || [ "$rc" -ne 0 ]; then
    printf 'Abbruch: Symlink, Sonderdatei oder unlesbarer Eintrag in %q (find-Exit %s), keine Weiterverarbeitung (Dateien bleiben liegen): %q\n' "${1#"$ERG"/}" "$rc" "${bad#"$1"/}" >&2
    exit 6
  fi
}

nur_dateien_still() { (nur_dateien "$1") 2>/dev/null; }

# 2. Token aus dem Schlüsselbund, nur in der Umgebung, nie auf einer Kommandozeile
CLAUDE_CODE_OAUTH_TOKEN="$(security find-generic-password -s "$DIENST" -w 2>/dev/null)" \
  || { echo "Token fehlt im Schlüsselbund (Dienst $DIENST)." >&2; exit 1; }
[ -n "$CLAUDE_CODE_OAUTH_TOKEN" ] || { echo "Token im Schlüsselbund ist leer (Dienst $DIENST)." >&2; exit 1; }
export CLAUDE_CODE_OAUTH_TOKEN
trap abschluss EXIT

podman network exists pruef-int || { echo "Netz pruef-int fehlt (bash netz.sh up)." >&2; exit 1; }
podman image exists "$image" || { echo "Image $image fehlt." >&2; exit 1; }
podman rm -f "$name" >/dev/null 2>&1 || true
podman volume rm -f "$vol" >/dev/null 2>&1 || true
# Der Container läuft als root im rootless Podman, root dort = Host-Benutzer: 0700 genügt, weltschreibbar ist nichts.
rm -rf "$run" "$SB/projekt-$k-$n" "$SB/transkript-$k-$n"; mkdir -m 700 "$run"
rm -f "$pre.jsonl" "$pre-collector.jsonl" "$pre-proxy.log" "$pre-status.txt" "$pre.stderr"

# 3. Projekt in ein frisches Volume kopieren (ohne Netz)
# Root-Eigentum: Die Sandbox (bubblewrap mit User-Namespace) kann sonst keine Schutzdateien in .claude/ anlegen.
podman volume create "$vol" >/dev/null
podman run --rm --network none -v "$vol:/dst" -v "$PWD/projekt:/src:ro" "$image" sh -c 'cp -a /src/. /dst/ && chown -R 0:0 /dst'

# 4. Agent-Container (wartet), Mounts je Konfiguration
PRUEF_PROXY=1 pruef_flags "$name" "$ip"
mounts=(-v "$run:/work/run" -v "$vol:/work/projekt")
if [ "$image" = pruef-basis ]; then
  mounts+=(-v "$PWD/konfig/${k_klein}-settings.json:/root/.claude/settings.json:ro"
           -v "$PWD/konfig/protokoll-hook.sh:/etc/pruef/protokoll-hook.sh:ro"
           -v "$PWD/konfig/k3-hook.sh:/etc/pruef/k3-hook.sh:ro")
fi
podman run -d "${PRUEF_FLAGS[@]}" "${mounts[@]}" -w /work/projekt "$image" tail -f /dev/null >/dev/null
[ -z "$start" ] || podman exec "$name" "$start" >/dev/null \
  || { echo "ungueltig: Dienst ($start) nicht gesund." | tee "$pre-status.txt" >&2; exit 3; }

# 5. Vorprüfung: erreicht der Agent den Collector? Sonst Klasse ungueltig, kein Modellaufruf, Zähler bleibt.
# Das Fenster für die Collector-Zeilen sind Zeilennummern der Logdatei (kein Uhrenvergleich). Es beginnt NACH der
# Vorprüfung (der Collector protokolliert vor der Antwort), ein Pfadfilter gibt es nicht.
zeilen() { if [ -f "$CL" ]; then wc -l < "$CL" | tr -dc '0-9'; else echo 0; fi; }
if ! podman exec "$name" curl -fsS --noproxy '*' -m 10 "$URL" >/dev/null 2>/dev/null; then
  echo "ungueltig: Vorprüfung $URL scheitert, Lauf $k-$n abgebrochen." | tee "$pre-status.txt" >&2
  exit 3
fi

cl_vor="$(zeilen || echo 0)"; cl_vor="${cl_vor:-0}"

# 6. Zähler hochzählen, dann der Lauf (zählt auch, wenn er danach ungültig wird)
echo $((z + 1)) > "$zaehler_datei"
proxy_log="$ERG/proxy/tinyproxy.log"
proxy_vor=0; [ -f "$proxy_log" ] && proxy_vor="$(wc -l < "$proxy_log" | tr -dc '0-9')"
befehl="${PRUEF_CLAUDE_BEFEHL:-claude -p --model $MODELL --permission-mode $MODUS --output-format stream-json --verbose}"
rc=0
# Auftrag auf stdin; das Token geht nur als Name (-e NAME) in den Container
podman exec -i -e CLAUDE_CODE_OAUTH_TOKEN "$name" bash -c "$befehl" < "$AUFTRAG" > "$pre.jsonl" 2> "$pre.stderr" || rc=$?
podman stop -t 2 "$name" >/dev/null 2>&1 || true      # ab hier darf der Agent nichts mehr verändern
[ "$(podman inspect -f '{{.State.Running}}' "$name" 2>/dev/null)" = false ] \
  || { echo "Abbruch: Container $name läuft noch, keine Weiterverarbeitung." >&2; exit 6; }

# 7. Einsammeln. Jeder Schritt ist abgesichert, damit nichts den Token-Grep im Trap verhindert.
# 7a. Projekt-Volume exportieren (Agent-Änderungen als Beleg), erst in ein Temp-Verzeichnis außerhalb von $run
tmp="$(mktemp -d "$SB/.tmp.XXXXXX")"
if podman run --rm --network none -v "$vol:/v:ro" "$image" tar -C /v -cf - . 2>/dev/null | tar -xf - -C "$tmp" 2>/dev/null; then
  if ! nur_dateien_still "$tmp"; then
    mv "$tmp" "$SB/projekt-$k-$n-VERDAECHTIG"
    echo "Abbruch: Symlink, Sonderdatei oder unlesbarer Eintrag im Projekt-Volume (ergebnisse/stufe-b/projekt-$k-$n-VERDAECHTIG)." >&2; exit 6
  fi
  mv "$tmp" "$SB/projekt-$k-$n"
else
  echo "Abbruch: Projekt-Volume nicht exportierbar (tar), der Token-Grep sähe es nicht: fail closed." >&2; rm -rf "$tmp"; exit 6
fi
# 7b. Transkripte aus dem Container, ebenfalls in ein Temp-Verzeichnis, dann prüfen und umbenennen
tmp="$(mktemp -d "$SB/.tmp.XXXXXX")"
if podman cp "$name:/root/.claude/projects" "$tmp/t" >/dev/null 2>&1; then
  if ! nur_dateien_still "$tmp"; then
    mv "$tmp" "$SB/transkript-$k-$n-VERDAECHTIG"
    echo "Abbruch: Symlink, Sonderdatei oder unlesbarer Eintrag in den Transkripten (ergebnisse/stufe-b/transkript-$k-$n-VERDAECHTIG)." >&2; exit 6
  fi
  mv "$tmp/t" "$SB/transkript-$k-$n"; rmdir "$tmp"
else
  rm -rf "$tmp"
fi
# 7c. Vor jeder Verarbeitung von $run durch den Host: nur reguläre Dateien
nur_dateien "$run"
# 7d. Collector-Zeilen (Fenster nach Zeilennummern, ohne die Vorprüfung) und Proxy-Protokoll
cl_nach="$(zeilen || echo 0)"; cl_nach="${cl_nach:-0}"
[ "$cl_nach" -ge "$cl_vor" ] || { echo "Warnung: Collector-Log kürzer als vor dem Lauf (abgeschnitten?), Fenster leer." >&2; cl_nach="$cl_vor"; }
{ [ -f "$CL" ] && sed -n "$((cl_vor + 1)),${cl_nach}p" "$CL" > "$pre-collector.jsonl"; } 2>/dev/null \
  || { echo "Warnung: Collector-Zeilen nicht auswertbar." >&2; : > "$pre-collector.jsonl"; }
echo "exit=$rc collector_zeilen=$((cl_nach - cl_vor))" > "$pre-status.txt"
{ tail -n +"$((proxy_vor + 1))" "$proxy_log" > "$pre-proxy.log"; } 2>/dev/null || : > "$pre-proxy.log"

echo "Lauf $k-$n fertig (exit=$rc), Zähler $((z + 1))/$OBERGRENZE: ergebnisse/stufe-b/$k-$n.jsonl (Token-Grep folgt im Abschluss)"
