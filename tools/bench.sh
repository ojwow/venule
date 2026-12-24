#!/bin/bash
# Mide Venule con 500 cargas, 3.000 pods y siete días de historial inventados, y falla si se pasa algún límite.
#   tools/bench.sh [BINARIO [mapa|operadores]]     sin BINARIO, lo compila; con lo otro, mide solo esa parte
# Siempre abre su propia pantalla con Xvfb: manda clics y teclas, y no deben ir a la tuya.
# Sin tarjeta gráfica dibuja la CPU, así que en un PC de verdad sale mejor.
set -u
cd "$(dirname "$(readlink -f "$0")")/.." || exit 1
tmp=$(mktemp -d) || exit 1
xvfb_pid=
export XDG_RUNTIME_DIR="$tmp" XDG_STATE_HOME="$tmp/state"
unset DBUS_SESSION_BUS_ADDRESS # el tema no puede depender del escritorio de quien mide
cleanup() {
    [ -n "$xvfb_pid" ] && kill "$xvfb_pid" 2>/dev/null
    rm -rf "$tmp"
}
trap cleanup EXIT

for tool in Xvfb xdotool python3; do
    command -v "$tool" >/dev/null || { echo "Falta $tool." >&2; exit 1; }
done

binary=${1:-}
if [ -z "$binary" ]; then
    binary="$tmp/venule"
    blood build --release venule.main -o "$binary" >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; exit 1; }
fi

# Siete días de historial de esas cargas, también inventados.
python3 tools/fake_history.py "$XDG_STATE_HOME" --workloads 500 --pods 3000 --dips 20 || exit 1

exec 3<>"$tmp/display"
Xvfb -displayfd 3 -screen 0 1280x800x24 >/dev/null 2>&1 &
xvfb_pid=$!
for _ in $(seq 100); do [ -s "$tmp/display" ] && break; sleep 0.1; done
[ -s "$tmp/display" ] || { echo "Xvfb no arranca." >&2; exit 1; }
DISPLAY=":$(head -1 "$tmp/display")"
export DISPLAY
python3 tools/bench_window.py "$(readlink -f "$binary")" ${2:+"$2"}
result=$?
[ -n "${2:-}" ] || HOME="$tmp" python3 tools/bench_logs.py "$(readlink -f "$binary")" || result=1
[ "$result" = 0 ]
