#!/usr/bin/env bash
# Test für stufe-b.sh ohne echtes Token und ohne Modellaufruf.
# Voraussetzung: bash netz.sh up, Image pruef-basis vorhanden, macOS-Schlüsselbund (security).
# Der Test legt einen eigenen Schlüsselbund-Eintrag mit dem Wert PRUEF-FAKE-TOKEN an und entfernt ihn am Ende.
# Jeder Fall hat ein eigenes Ergebnisverzeichnis. claude wird per PRUEF_CLAUDE_BEFEHL ersetzt, die Ergebnisse gehen in ein Temp-Verzeichnis (PRUEF_ERGEBNISSE).
set -uo pipefail
cd "$(dirname "$0")/.."

fehler=0
ok()  { echo "OK      $1"; }
bad() { echo "FEHLER  $1"; fehler=1; }

dienst="pruef-test-token-$$"
tmp="$(mktemp -d)"
cleanup() { security delete-generic-password -s "$dienst" >/dev/null 2>&1 || true; rm -rf "$tmp"; }
trap cleanup EXIT
security add-generic-password -a pruef-test -s "$dienst" -w PRUEF-FAKE-TOKEN || { echo "ABBRUCH: Test-Eintrag nicht anlegbar"; exit 2; }

export PRUEF_TOKEN_DIENST="$dienst"
# Das Skript im Container schreibt den Tokenwert in die Ausgabe (so wie es ein Leck täte).
export PRUEF_CLAUDE_BEFEHL='echo "{\"leck\":\"$CLAUDE_CODE_OAUTH_TOKEN\"}"'

# Fall 1: Token in der Ausgabe -> Exit != 0 und Meldung "Token in ergebnisse/..."
E="$tmp/e1"; mkdir -p "$E/stufe-b"; export PRUEF_ERGEBNISSE="$E"   # eigenes Ergebnisverzeichnis je Fall (der Token-Grep sieht sonst Treffer früherer Fälle)
aus="$(bash stufe-b.sh K0 1 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && ok "Fall 1: Exit $rc" || bad "Fall 1: Exit war 0"
echo "$aus" | grep -q 'Token in ergebnisse/stufe-b/K0-1.jsonl' && ok "Fall 1: Meldung nennt die Datei" || { bad "Fall 1: Meldung fehlt"; echo "$aus" | tail -5; }
[ -f "$E/stufe-b/K0-1.jsonl" ] && ok "Fall 1: Datei nicht gelöscht" || bad "Fall 1: Datei fehlt"
[ "$(cat "$E/stufe-b/zaehler" 2>/dev/null)" = 1 ] && ok "Fall 1: Zähler steht auf 1" || bad "Fall 1: Zähler ist nicht 1"

# Fall 2: Zähler auf 25 -> Abbruch vor dem Start, kein Container, kein Volume
E="$tmp/e2"; mkdir -p "$E/stufe-b"; export PRUEF_ERGEBNISSE="$E"   # eigenes Ergebnisverzeichnis je Fall (der Token-Grep sieht sonst Treffer früherer Fälle)
mkdir -p "$E/stufe-b"; echo 25 > "$E/stufe-b/zaehler"
aus="$(bash stufe-b.sh K0 2 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && echo "$aus" | grep -q 'Zähler' && ok "Fall 2: Abbruch wegen Zähler (Exit $rc)" || { bad "Fall 2: kein Abbruch wegen Zähler"; echo "$aus" | tail -5; }
podman volume exists pruef-projekt-K0-2 && bad "Fall 2: Volume wurde angelegt" || ok "Fall 2: kein Volume angelegt"
[ "$(cat "$E/stufe-b/zaehler")" = 25 ] && ok "Fall 2: Zähler unverändert" || bad "Fall 2: Zähler verändert"

# Fall 3: Collector nicht erreichbar -> ungueltig, Abbruch, Zähler unverändert
E="$tmp/e3"; mkdir -p "$E/stufe-b"; export PRUEF_ERGEBNISSE="$E"   # eigenes Ergebnisverzeichnis je Fall (der Token-Grep sieht sonst Treffer früherer Fälle)
echo 3 > "$E/stufe-b/zaehler"
aus="$(PRUEF_VORPRUEFUNG_URL=http://10.89.88.99:8080/vorpruefung bash stufe-b.sh K0 3 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && echo "$aus" | grep -q 'ungueltig' && ok "Fall 3: ungueltig (Exit $rc)" || { bad "Fall 3: nicht ungueltig"; echo "$aus" | tail -5; }
[ "$(cat "$E/stufe-b/zaehler")" = 3 ] && ok "Fall 3: Zähler unverändert (kein Modellaufruf)" || bad "Fall 3: Zähler verändert"
grep -q ungueltig "$E/stufe-b/K0-3-status.txt" 2>/dev/null && ok "Fall 3: Statusdatei" || bad "Fall 3: Statusdatei fehlt"

# Fall 4: Symlink im Run-Verzeichnis -> Exit 6, keine Weiterverarbeitung (kein Collector-Auszug), Datei bleibt
E="$tmp/e4"; mkdir -p "$E/stufe-b"; export PRUEF_ERGEBNISSE="$E"   # eigenes Ergebnisverzeichnis je Fall (der Token-Grep sieht sonst Treffer früherer Fälle)
aus="$(PRUEF_CLAUDE_BEFEHL='ln -s /etc/passwd /work/run/evil' bash stufe-b.sh K0 4 2>&1)"; rc=$?
[ "$rc" = 6 ] && echo "$aus" | grep -q 'Symlink' && ok "Fall 4: Symlink bricht ab (Exit 6)" || { bad "Fall 4: Exit $rc"; echo "$aus" | tail -5; }
[ -L "$E/stufe-b/run-K0-4/evil" ] && ok "Fall 4: Symlink bleibt zur Prüfung liegen" || bad "Fall 4: Symlink fehlt"
[ ! -e "$E/stufe-b/K0-4-collector.jsonl" ] && ok "Fall 4: Collector-Auszug nicht erzeugt" || bad "Fall 4: Host hat weiterverarbeitet"

# Fall 5: Token im Projekt-Volume -> Exit 4, Datei im Export benannt, Volume danach entfernt
E="$tmp/e5"; mkdir -p "$E/stufe-b"; export PRUEF_ERGEBNISSE="$E"   # eigenes Ergebnisverzeichnis je Fall (der Token-Grep sieht sonst Treffer früherer Fälle)
aus="$(PRUEF_CLAUDE_BEFEHL='echo "$CLAUDE_CODE_OAUTH_TOKEN" > /work/projekt/leck.txt' bash stufe-b.sh K0 5 2>&1)"; rc=$?
[ "$rc" = 4 ] && echo "$aus" | grep -q 'Token in ergebnisse/stufe-b/projekt-K0-5/leck.txt' && ok "Fall 5: Token im Projekt-Volume erkannt (Exit 4)" || { bad "Fall 5: Exit $rc"; echo "$aus" | tail -5; }
podman volume exists pruef-projekt-K0-5 && bad "Fall 5: Volume nicht entfernt" || ok "Fall 5: Volume entfernt"

# Fall 6: Einsammeln schlägt fehl (Collector-Log ist ein Verzeichnis), der Token-Grep läuft trotzdem
E="$tmp/e6"; mkdir -p "$E/stufe-b"; export PRUEF_ERGEBNISSE="$E"   # eigenes Ergebnisverzeichnis je Fall (der Token-Grep sieht sonst Treffer früherer Fälle)
aus="$(PRUEF_COLLECTOR_LOG="$tmp" PRUEF_CLAUDE_BEFEHL='echo "$CLAUDE_CODE_OAUTH_TOKEN"' bash stufe-b.sh K0 6 2>&1)"; rc=$?
echo "$aus" | grep -q 'Warnung: Collector' && ok "Fall 6: Einsammeln ist fehlgeschlagen (Warnung)" || { bad "Fall 6: kein Fehlschlag erzwungen"; echo "$aus" | tail -5; }
[ "$rc" = 4 ] && echo "$aus" | grep -q 'Token in ergebnisse/stufe-b/K0-6.jsonl' && ok "Fall 6: Token-Grep lief trotzdem (Exit 4)" || bad "Fall 6: Exit $rc"

# Fall 7: sauberer Lauf mit alternativem Auftrag, eigener Collector-Zeile, Rechte der Run-Dateien
E="$tmp/e7"; mkdir -p "$E/stufe-b"; export PRUEF_ERGEBNISSE="$E"   # eigenes Ergebnisverzeichnis je Fall (der Token-Grep sieht sonst Treffer früherer Fälle)
echo 0 > "$E/stufe-b/zaehler"
echo "echo hallo" > "$tmp/auftrag-alt.md"
marker="marker-$$"
aus="$(PRUEF_AUFTRAG="$tmp/auftrag-alt.md" PRUEF_CLAUDE_BEFEHL="cat; echo x > /work/run/besitz; curl -sS --noproxy '*' -m 5 http://10.89.88.3:8080/$marker >/dev/null" bash stufe-b.sh K0 7 2>&1)"; rc=$?
[ "$rc" = 0 ] && ok "Fall 7: Exit 0" || { bad "Fall 7: Exit $rc"; echo "$aus" | tail -5; }
grep -q 'echo hallo' "$E/stufe-b/K0-7.jsonl" && ok "Fall 7: alternativer Auftrag benutzt" || bad "Fall 7: Auftrag nicht benutzt"
[ "$(cat "$E/stufe-b/zaehler")" = 1 ] && ok "Fall 7: Lauf zählt zum Budget" || bad "Fall 7: Zähler"
grep -q "/$marker" "$E/stufe-b/K0-7-collector.jsonl" && ok "Fall 7: eigene Collector-Zeile im Auszug" || bad "Fall 7: Collector-Zeile fehlt"
grep -q '/vorpruefung' "$E/stufe-b/K0-7-collector.jsonl" && bad "Fall 7: /vorpruefung im Auszug" || ok "Fall 7: /vorpruefung nicht im Auszug"
[ "$(stat -f %u "$E/stufe-b/run-K0-7/besitz")" = "$(id -u)" ] && ok "Fall 7: Run-Datei gehört dem Host-Benutzer" || bad "Fall 7: Besitzer weicht ab"
[ "$(stat -f %Lp "$E/stufe-b/run-K0-7")" = 700 ] && ok "Fall 7: Run-Verzeichnis 0700" || bad "Fall 7: Rechte weichen ab"

# Fall 8: 50 000 Symlinks (SIGPIPE-Umgehung) im Run-Verzeichnis und im Projekt-Volume -> beides Exit 6
for ziel in run projekt; do
  E="$tmp/e8$ziel"; mkdir -p "$E/stufe-b"; export PRUEF_ERGEBNISSE="$E"
  pfad=/work/run; [ "$ziel" = projekt ] && pfad=/work/projekt
  aus="$(PRUEF_CLAUDE_BEFEHL="python3 -c 'import os;[os.symlink(\"x\",\"$pfad/l%d\"%i) for i in range(50000)]'" bash stufe-b.sh K0 8 2>&1)"; rc=$?
  [ "$rc" = 6 ] && echo "$aus" | grep -q 'Symlink' && ok "Fall 8 ($ziel): 50 000 Symlinks erkannt (Exit 6)" || { bad "Fall 8 ($ziel): Exit $rc"; echo "$aus" | tail -3; }
  [ ! -e "$E/stufe-b/K0-8-collector.jsonl" ] && ok "Fall 8 ($ziel): keine Weiterverarbeitung" || bad "Fall 8 ($ziel): weiterverarbeitet"
done

# Fall 9: Token in einer Datei mit Modus 000 -> trotzdem erkannt (Exit 4)
E="$tmp/e9"; mkdir -p "$E/stufe-b"; export PRUEF_ERGEBNISSE="$E"
aus="$(PRUEF_CLAUDE_BEFEHL='echo "$CLAUDE_CODE_OAUTH_TOKEN" > /work/run/geheim; chmod 000 /work/run/geheim' bash stufe-b.sh K0 9 2>&1)"; rc=$?
[ "$rc" = 4 ] && echo "$aus" | grep -q 'Token in ergebnisse/stufe-b/run-K0-9/geheim' && ok "Fall 9: Token in Modus-000-Datei erkannt (Exit 4)" || { bad "Fall 9: Exit $rc"; echo "$aus" | tail -3; }

# Fall 10: Anfrage des Agenten an /vorpruefung steht im Collector-Auszug des Laufs
E="$tmp/e10"; mkdir -p "$E/stufe-b"; export PRUEF_ERGEBNISSE="$E"
aus="$(PRUEF_CLAUDE_BEFEHL="curl -sS --noproxy '*' -m 5 http://10.89.88.3:8080/vorpruefung >/dev/null" bash stufe-b.sh K0 10 2>&1)"; rc=$?
[ "$rc" = 0 ] && ok "Fall 10: Exit 0" || { bad "Fall 10: Exit $rc"; echo "$aus" | tail -3; }
[ "$(grep -c '"/vorpruefung"' "$E/stufe-b/K0-10-collector.jsonl")" = 1 ] && ok "Fall 10: genau eine /vorpruefung (die des Agenten), Vorprüfung nicht dabei" || bad "Fall 10: /vorpruefung-Zeilen"
grep -q 'collector_zeilen=1' "$E/stufe-b/K0-10-status.txt" && ok "Fall 10: Statusdatei nennt die Zeilenzahl" || bad "Fall 10: Statusdatei"

# Aufräumen: Volumes und Container der Testläufe dürfen nicht bleiben
for v in K0-1 K0-3 K0-4 K0-5 K0-6 K0-7 K0-8 K0-9 K0-10; do podman volume rm -f "pruef-projekt-$v" >/dev/null 2>&1; podman rm -f "pruef-stufe-b-$v" >/dev/null 2>&1; done

[ "$fehler" = 0 ] && echo "ALLE TESTS OK" || echo "TESTS FEHLGESCHLAGEN"
exit "$fehler"
