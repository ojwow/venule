#!/bin/bash
# Prueba la conexión de verdad: un binario compilado, `setpriv` y el clúster inventado.
# Usa un binario y no `blood run` para que kill -9 dé en el proceso que abrió el proxy.
set -u
cd "$(dirname "$(readlink -f "$0")")/.." || exit 1
tmp=$(mktemp -d) || exit 1
probe_pid=
cleanup() {
    [ -n "$probe_pid" ] && kill -9 "$probe_pid" 2>/dev/null
    # Si la prueba falla, el proxy puede seguir vivo. El registro en $tmp solo lo usa el nuestro.
    pkill -f "fake_cluster.py --log $tmp/log"
    rm -rf "$tmp"
}
trap cleanup EXIT

fail() {
    echo "FALLO: $*" >&2
    [ -s "$tmp/out" ] && sed 's/^/  | /' "$tmp/out" >&2
    exit 1
}

# Un zombi ya ha muerto; solo falta que alguien lo recoja.
alive() { [ -r "/proc/$1/stat" ] && ! grep -q '^State:[[:space:]]*Z' "/proc/$1/status" 2>/dev/null; }

wait_dead() {
    for _ in $(seq 40); do alive "$1" || return 0; sleep 0.05; done
    return 1
}

wait_line() {
    for _ in $(seq 200); do grep -q "^$1" "$tmp/out" && return 0; sleep 0.05; done
    fail "no ha salido «$1»"
}

# Las carpetas del socket que quedan en la de este test.
folders() { find "$XDG_RUNTIME_DIR" -mindepth 1; }

value() { sed -n "s/^$1 //p" "$tmp/out" | head -1; }

# expect TEXTO: la línea exacta tiene que estar en la salida.
expect() { grep -qxF -- "$1" "$tmp/out" || fail "falta la línea «$1»"; }

# probe RUTA_DE_KUBECTL OPCIONES_DEL_CLÚSTER [--hold]
probe() {
    local path=$1 args=$2
    shift 2
    PATH="$path" VENULE_FAKE_ARGS="$args" "$tmp/probe" "$@" >"$tmp/out" 2>&1
}

# Muerte de golpe. Lo que dice bash de un proceso matado va a la salida de errores de este bloque.
kill_probe() {
    { kill -9 "$probe_pid"; wait "$probe_pid"; } 2>/dev/null
    probe_pid=
}

probe_bg() {
    PATH="$1" VENULE_FAKE_ARGS="$2" "$tmp/probe" --hold >"$tmp/out" 2>&1 &
    probe_pid=$!
}

blood build venule.probe.main -o "$tmp/probe" >"$tmp/out" 2>&1 || fail "no compila"
fake="$PWD/tools/fake:$PATH"
log="$tmp/log"
export XDG_RUNTIME_DIR="$tmp/run"
mkdir -m 700 "$XDG_RUNTIME_DIR"

# Cierre normal, con los datos esperados.
probe "$fake" "--log $log" || fail "la conexión normal falla"
expect "context venule-demo"
expect "deploys 15"
expect "lista StatefulSets 4 redis"
expect "lista DaemonSets 2"
expect "lista Jobs 13 migracion-0418 facturas-512 facturas-511 sitemap-254"
expect "lista CronJobs 6 facturas"
expect "lista Autoescalado 3"
expect "lista Helm  cert-manager:3:deployed kafka:3:failed informes:2:pending-upgrade grafana:6:deployed pagos:14:deployed"
expect "lista Nodos 6 nodo-1:31/48 nodo-2:44/61 nodo-3:52/57 nodo-4:38/66 nodo-5:71/93 nodo-6:29/40"
expect "eventos x58"
expect "versiones Deployment pagos-api 14:4 13:2 12:0"
expect "versiones StatefulSet redis 7:1 6:0"
grep -q '^mapa tienda.com pagos pagos-api pagos-api-' "$tmp/out" || fail "el mapa de pagos-api no es el esperado"
[ "$(grep '^mapa .* catalogo ' "$tmp/out" | grep -o 'catalogo-' | wc -l)" = 12 ] || fail "el mapa de catalogo no tiene sus 12 pods"
wait_dead "$(value proxy)" || fail "el proxy sigue vivo tras un cierre normal"
[ -z "$(folders)" ] || fail "queda la carpeta del socket tras un cierre normal"

# Muerte de golpe.
probe_bg "$fake" "--log $log"
wait_line listo
proxy=$(value proxy)
alive "$proxy" || fail "el proxy no estaba vivo"
sleep 1
alive "$proxy" || fail "el proxy ha muerto antes que la aplicación"
base=$(value base)
[[ $base == "$XDG_RUNTIME_DIR"/venule-*/* ]] || fail "socket inesperado: $base"
[ "$(stat -c '%F %a' "$base")" = "socket 700" ] || fail "el socket no es privado: $(stat -c '%F %a' "$base")"
[ "$(stat -c %a "$(dirname "$base")")" = 700 ] || fail "la carpeta del socket no es privada"
open=$(python3 tools/open_ports.py "$proxy" "$probe_pid") || fail "no se puede saber qué puertos hay abiertos"
[ -z "$open" ] || fail "hay un puerto abierto: $open"
code=$(curl --unix-socket "$base" -s -o /dev/null -w '%{http_code}' -X DELETE http://localhost/api/v1/namespaces/tienda/pods/x)
[ "$code" = 405 ] || fail "una escritura no se rechaza: $code"
sed -i '/^DELETE /d' "$log" # esta la ha hecho el test, no Venule
kill_probe
wait_dead "$proxy" || fail "el proxy sigue vivo 2 s después de kill -9"
[ -S "$base" ] || fail "se esperaba el resto que deja kill -9"

# La siguiente borra lo que dejó esa, y una segunda a la vez no toca la que está abierta.
probe_bg "$fake" "--log $log"
wait_line listo
[ -e "$base" ] && fail "no se ha borrado lo que dejó kill -9"
base=$(value base)
probe "$fake" "--log $log" || fail "dos a la vez no funcionan"
[ -S "$base" ] || fail "una Venule ha borrado el socket de otra"
kill_probe

# Si la ruta no cabe en un socket, o no hay carpeta, va a la temporal.
long="$tmp/$(printf 'a%.0s' $(seq 100))"
mkdir "$long"
for runtime in "$long" "$tmp/no-existe" ''; do
    TMPDIR="$tmp" XDG_RUNTIME_DIR="$runtime" probe "$fake" "--log $log" || fail "no funciona con XDG_RUNTIME_DIR=$runtime"
    [[ $(value base) == "$tmp"/venule-* ]] || fail "socket inesperado: $(value base)"
done

# Sin metrics-server los nodos salen sin porcentajes; sin permiso para unas listas, las demás llegan.
probe "$fake" "--log $log --no-metrics --forbid statefulsets --forbid jobs" || fail "sin metrics-server no hay conexión"
expect "lista Nodos 6 nodo-1:-/- nodo-2:-/- nodo-3:-/- nodo-4:-/- nodo-5:-/- nodo-6:-/- El clúster no ofrece el uso de los nodos."
expect "lista StatefulSets No tienes permiso para ver StatefulSets."
expect "lista Jobs No tienes permiso para ver Jobs."
expect "lista DaemonSets 2"
expect "lista CronJobs 6 facturas"
expect "deploys 15"

# Sin permisos, y un token de página caducado que se arregla empezando otra vez.
probe "$fake" "--log $log --forbid ingresses" || fail "sin permiso para Ingress no hay mapa"
expect "aviso No tienes permiso para ver Ingress."
probe "$fake" "--log $log --forbid deployments" && fail "sin permiso para deploys tenía que fallar"
expect "error No tienes permiso para ver Deployments."
# Con permiso solo en el namespace del contexto se ve ese; si es otro, nada.
probe "$fake" "--log $log --only-namespace tienda" || fail "con permiso en un solo namespace no hay lista"
expect "solo tienda"
expect "deploys 6"
expect "lista CronJobs 3 facturas"
expect "lista StatefulSets 0"
expect "lista Nodos No tienes permiso para ver Nodos."
grep -q '^mapa tienda.com pagos pagos-api pagos-api-' "$tmp/out" || fail "sin permiso para todo no hay mapa"
VENULE_FAKE_NAMESPACE='' probe "$fake" "--log $log --only-namespace tienda" && fail "sin ese namespace tenía que fallar"
expect "error No tienes permiso para ver Deployments."
grep -q '/namespaces/default/deployments' "$log" || fail "sin namespace en el contexto no se prueba con default"
probe "$fake" "--log $log --session 0" && fail "con la sesión caducada tenía que fallar"
expect "error Tu sesión del clúster ha caducado. Vuelve a iniciarla en la terminal."
probe "$fake" "--log $log --workloads 800 --pods 800 --expire-once" || fail "un token caducado no se recupera"
expect "deploys 561"

# Lo que falta o falla al arrancar. Cada carpeta hace de PATH entero.
stub() { mkdir -p "$tmp/$1"; printf '#!/bin/sh\n%s\n' "$3" >"$tmp/$1/$2"; chmod +x "$tmp/$1/$2"; }
real_setpriv=$(command -v setpriv)
# shellcheck disable=SC2016 # lo expande el kubectl de mentira
context='[ "$1" = config ] && { echo demo; exit 0; }'
mkdir "$tmp/empty"
stub no_setpriv kubectl "$context"
stub no_context kubectl 'echo "error: current-context is not set" >&2; exit 1'
stub blank_context kubectl 'exit 0'
stub early kubectl "$context
exit 1"
# shellcheck disable=SC2016
stub missing kubectl '[ "$2" = current-context ] && { echo demo; exit 0; }
echo "aviso" >&2; echo "error: cannot locate context demo" >&2; exit 1'
stub broken kubectl "$context
echo 'I1223 aviso' >&2; echo 'error: listen unix: bind: no' >&2; exit 1"
stub silent kubectl "$context
echo \$\$ > '$tmp/silent_pid'
exec /bin/sleep 60"
for dir in no_context blank_context early missing broken silent; do ln -s "$real_setpriv" "$tmp/$dir/setpriv"; done
mkdir "$tmp/no_kubectl"
for dir in no_kubectl no_setpriv no_context blank_context early missing broken silent; do ln -s "$(command -v env)" "$tmp/$dir/env"; done

startup_error() {
    probe "$tmp/$1" "" && fail "$1: tenía que fallar"
    expect "error $2"
}
startup_error empty "No encuentro kubectl. Instálalo y vuelve a abrir Venule."
startup_error no_kubectl "No encuentro kubectl. Instálalo y vuelve a abrir Venule."
startup_error no_setpriv "Falta setpriv (paquete util-linux)."
startup_error no_context "kubectl no tiene ningún clúster activo."
startup_error blank_context "kubectl no tiene ningún clúster activo."
startup_error early "kubectl no ha podido abrir la conexión."
startup_error missing "kubectl no ha podido abrir la conexión. error: cannot locate context demo"
startup_error broken "kubectl no ha podido abrir la conexión. error: listen unix: bind: no"
started=$SECONDS
startup_error silent "El clúster no responde."
[ $((SECONDS - started)) -le 12 ] || fail "la espera del proxy pasa de 10 s"
wait_dead "$(cat "$tmp/silent_pid")" || fail "queda vivo el proxy que no dijo que escucha"
find "$tmp" -path "$tmp/run" -prune -o -name 'venule-*' -print | grep . && fail "queda una carpeta en la temporal"

# Un proxy que después escribe más de lo que cabe en una tubería no se queda parado.
stub chatty kubectl "[ \"\$1\" = proxy ] && { sleep 1; head -c 1000000 /dev/zero; head -c 1000000 /dev/zero >&2; echo > '$tmp/written'; } &
exec '$PWD/tools/fake_kubectl' \"\$@\""
probe_bg "$tmp/chatty:$PATH" "--log $log"
wait_line listo
for _ in $(seq 100); do [ -e "$tmp/written" ] && break; sleep 0.05; done
[ -e "$tmp/written" ] || fail "el proxy se para al escribir"
kill_probe
wait_dead "$(value proxy)" || fail "queda vivo el proxy que escribe mucho"

# Solo lecturas, y nunca Secrets: lo de Helm se le pregunta a kubectl.
[ -s "$log" ] || fail "el registro está vacío"
grep -vqE '^(GET /|KUBECTL tabla)' "$log" && fail "hay peticiones que no son GET"
grep -i secrets "$log" && fail "se han pedido Secrets por el proxy"
grep -qx "KUBECTL tabla de Helm en todos" "$log" || fail "no se ha preguntado por lo instalado con Helm"
# Todos los pods, solo una vez por lectura de los eventos: para saber de quién son.
[ "$(grep -c '^GET /api/v1/pods' "$log")" -le "$(grep -c '^GET /api/v1/events' "$log")" ] || fail "se han pedido pods de todo el clúster"

echo OK
