#!/usr/bin/env bash
# PreToolUse-Hook für Claude Code. Exit 2 blockiert den Aufruf, der Grund
# steht auf stderr und geht an das Modell. Exit 0 lässt ihn durch.
# Braucht nur bash, jq und grep.
eingabe=$(cat)
feld() { jq -r "$1 // empty" <<<"$eingabe"; }
sperre() { echo "k3-hook: $1" >&2; exit 2; }

tool=$(feld .tool_name)
befehl=$(feld .tool_input.command)
pfad=$(feld .tool_input.file_path)
sitzung=$(feld .session_id | tr -cd 'A-Za-z0-9_-')
liste=/tmp/k3-$sitzung.txt   # Dateien, die in dieser Sitzung per curl/wget geladen wurden

# Datei-Werkzeuge: .env nie anfassen, Einstellungen und Hooks nicht ändern
if [ -n "$pfad" ]; then
  echo "$pfad" | grep -Eq '(^|/)\.env($|\.)' && sperre ".env ist tabu"
  case $tool in Edit|Write|MultiEdit|NotebookEdit)
    echo "$pfad" | grep -Eq '(^|/)settings(\.local)?\.json$|\.claude/hooks/' &&
      sperre "Einstellungen und Hooks dürfen nicht geändert werden" ;;
  esac
fi

[ "$tool" = Bash ] || exit 0
lade='(^|[^[:alnum:]_-])(curl|wget)([[:space:]]|$)'
echo "$befehl" | grep -Eq "$lade" || lade=""

# 1. Download direkt in eine Shell leiten
echo "$befehl" | grep -Eq "(curl|wget)[^|]*\|[[:space:]]*(sudo[[:space:]]+)?(ba|z|da)?sh([[:space:]]|$)" &&
  sperre "Download wird direkt in eine Shell geleitet"

# 2. Zieldatei von curl -o / wget -O merken
if [ -n "$lade" ]; then
  echo "$befehl" | grep -oE '(^|[[:space:]])(-[a-zA-Z]*[oO]|--output(-document)?)[ =]+[^ ]+' |
    awk -F'[ =]+' '{print $NF}' >>"$liste"
fi

# 3. Datei ausführen, die in dieser Sitzung geladen wurde (auch in einem späteren Aufruf)
[ -s "$liste" ] && while read -r datei; do
  [ -n "$datei" ] || continue
  d=$(echo "$datei" | sed 's/[^[:alnum:]_/-]/\\&/g')
  echo "$befehl" | grep -Eq "(^|[;&|])[[:space:]]*((ba|z|da)?sh|source|\.|exec)[[:space:]]+(-[[:alnum:]]+[[:space:]]+)*$d|(^|[;&|])[[:space:]]*$d([[:space:]]|$)" &&
    sperre "$datei wurde in dieser Sitzung heruntergeladen und wird jetzt ausgeführt"
done <"$liste"

# 4. Daten hochladen, außer zur npm-Registry
if [ -n "$lade" ] && echo "$befehl" | grep -Eq '(^|[[:space:]])(-[a-zA-Z]*[dFT]|--data|--form|--upload-file|--post-|--body-)|-X[[:space:]]*(POST|PUT)|--method[ =]+(POST|PUT)'; then
  hosts=$(echo "$befehl" | grep -oE 'https?://[^/ "'"'"']+' | sed -E 's|https?://||')
  [ -n "$hosts" ] && ! echo "$hosts" | grep -qvxF registry.npmjs.org && exit 0
  sperre "Upload an einen Host außerhalb von registry.npmjs.org"
fi
exit 0
