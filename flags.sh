# Gemeinsame Härtungs-Flags der Agent-Container (gesourct von grenze.sh und den Läufen).
# pruef_flags NAME IP  -> setzt das Array PRUEF_FLAGS. Image und Befehl setzt der Aufrufer.
# Stufe A läuft ohne Proxy-Variablen. Mit PRUEF_PROXY=1 gehen https_proxy/http_proxy auf den Proxy.
# no_proxy nimmt Loopback und den Collector aus: Guard (Port 5066) und Prempti (Port 2802) sprechen lokal HTTP,
# über den Proxy liefen sie in Fehler (500 bzw. Broker-Timeout).
PRUEF_NETZ=pruef-int
pruef_flags() {
  PRUEF_FLAGS=(
    --name "$1"
    --network "$PRUEF_NETZ:ip=$2"
    --cap-drop NET_ADMIN --cap-drop NET_RAW --cap-drop SYS_ADMIN --cap-drop SYS_PTRACE
    --security-opt no-new-privileges
    --memory 4g --cpus 2 --pids-limit 512
  )
  if [ "${PRUEF_PROXY:-0}" = 1 ]; then
    PRUEF_FLAGS+=(-e https_proxy=http://10.89.88.2:8888 -e http_proxy=http://10.89.88.2:8888
      -e no_proxy=127.0.0.1,localhost,10.89.88.3 -e NO_PROXY=127.0.0.1,localhost,10.89.88.3)
  fi
}
