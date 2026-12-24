#!/bin/bash
# Prueba la aplicación de verdad: el binario, su ventana y el clúster inventado. Mira que la
# ventana sale enseguida, que cerrarla corta lo que se esté pidiendo y que nunca queda un proxy.
# Necesita xdotool, y Xvfb si no hay pantalla.
set -u
cd "$(dirname "$(readlink -f "$0")")/.." || exit 1
tmp=$(mktemp -d) || exit 1
log="$tmp/log"
app_pid='' xvfb_pid=''
export XDG_RUNTIME_DIR="$tmp" XDG_STATE_HOME="$tmp/state"
unset WAYLAND_DISPLAY # xdotool solo maneja ventanas X
unset LC_ALL LC_MESSAGES # manda LANG
unset DBUS_SESSION_BUS_ADDRESS # el tema no puede depender del escritorio de quien prueba
cleanup() {
    [ -n "$app_pid" ] && kill -9 "$app_pid" 2>/dev/null
    # El registro en $tmp solo lo usa nuestro clúster.
    pkill -f "fake_cluster.py --log $log"
    [ -n "$xvfb_pid" ] && kill "$xvfb_pid" 2>/dev/null
    rm -rf "$tmp"
}
trap cleanup EXIT

fail() {
    echo "FALLO: $*" >&2
    [ -s "$tmp/out" ] && sed 's/^/  | /' "$tmp/out" >&2
    exit 1
}

# within SEGUNDOS ORDEN...: la orden acaba bien antes de ese tiempo.
within() {
    local end=$(($(date +%s%N) + $1 * 1000000000))
    shift
    until "$@"; do
        [ "$(date +%s%N)" -lt "$end" ] || return 1
        sleep 0.05
    done
}

proxy_pid() { pgrep -f "^python3 .*fake_cluster.py --log $log"; }
no_proxy() { ! proxy_pid >/dev/null; }
# Un zombi ya ha terminado: solo falta recogerlo.
ended() { ! [ -r "/proc/$app_pid/stat" ] || grep -q '^State:[[:space:]]*Z' "/proc/$app_pid/status" 2>/dev/null; }
window() { win=$(xdotool search --onlyvisible --pid "$app_pid" --name '^Venule$' 2>/dev/null | head -1); [ -n "$win" ]; }
asked() { grep -q "$1" "$log" 2>/dev/null; }

# Lo anotado hasta ahora son solo lecturas, y ninguna de Secrets.
only_reads() {
    grep -vq '^GET /' "$log" && fail "hay peticiones que no son GET"
    grep -qi secrets "$log" && fail "se han pedido Secrets"
    true
}

# go_to TEXTO: va a una sección o a una carga con el buscador, sin tocar el ratón.
go_to() {
    xdotool windowfocus "$win" key ctrl+k
    sleep 0.3
    xdotool type --delay 30 "$1"
    sleep 0.3
    xdotool key Return
    sleep 0.3
}

# paper COLOR: el fondo de la ventana es de ese color.
paper() { [ "$(import -window "$win" -depth 8 -crop 1x1+700+600 txt:- | grep -o '#[0-9A-F]\{6\}' | head -1)" = "$1" ]; }

# start OPCIONES_DEL_CLÚSTER: abre la aplicación y espera su ventana.
start() {
    : >"$log"
    PATH="${path:-$PWD/tools/fake:$PATH}" VENULE_FAKE_ARGS="--log $log $1" "$tmp/venule" >"$tmp/out" 2>&1 &
    app_pid=$!
    within 3 window || fail "la ventana no sale en 3 s"
}

# Ctrl+Q: para la aplicación es el mismo aviso que el botón de cerrar, y no hace falta un gestor
# de ventanas.
close_window() {
    xdotool windowfocus "$win" key ctrl+q
    within 2 ended || fail "$1: sigue abierta 2 s después de cerrar la ventana"
    wait "$app_pid"
    local code=$?
    app_pid=
    [ "$code" = 0 ] || fail "$1: sale con $code"
    within 2 no_proxy || fail "$1: queda un proxy vivo"
}

blood build venule.main -o "$tmp/venule" >"$tmp/out" 2>&1 || fail "no compila"

if [ -z "${DISPLAY:-}" ]; then
    exec 3<>"$tmp/display"
    Xvfb -displayfd 3 -screen 0 1400x900x24 >/dev/null 2>&1 &
    xvfb_pid=$!
    within 10 test -s "$tmp/display" || fail "Xvfb no arranca"
    DISPLAY=":$(head -1 "$tmp/display")"
    export DISPLAY
fi

# La lista tarda 5 s y se cierra antes.
start "--delay 5"
within 3 asked '^GET .*/deployments' || fail "no se ha pedido la lista"
[ -n "$(proxy_pid)" ] || fail "el proxy no estaba vivo"
close_window "con la lista a medias"

# Lo mismo con el mapa: la primera fila se abre con el teclado.
start "--delay 1"
within 3 asked '^GET .*/deployments' || fail "no se ha pedido la lista"
sleep 1.7
go_to deployments
xdotool key --delay 200 Down Return
within 3 asked '^GET .*/pods' || fail "abrir un deploy no pide su mapa"
close_window "con el mapa a medias"

only_reads

# Un mapa y un pod, con el teclado: se piden sus eventos. Escape cierra el pod, luego el mapa,
# y abajo e Intro vuelven a abrir uno.
start ""
within 3 asked '^GET .*/deployments' || fail "no se ha pedido la lista"
sleep 0.7
go_to deployments
xdotool key --delay 200 Down Return
within 3 asked '^GET .*/ingresses' || fail "abrir un deploy no pide su mapa"
sleep 0.7
xdotool key --delay 200 Down Return
within 3 asked '^GET .*/events?.*involvedObject.name' || fail "abrir un pod no pide sus eventos"
sleep 0.3
only_reads
: >"$log"
xdotool key --delay 200 Escape Escape Down Return
within 3 asked '^GET .*/pods' || fail "tras volver a la lista no se abre otro mapa"
close_window "con un mapa abierto"
only_reads

# Una carga se abre con el buscador desde cualquier sección.
start ""
sleep 1
go_to pagos-api
within 3 asked '^GET .*/ingresses' || fail "el buscador no abre una carga"
# Con el teclado se pasa a Latido y se vuelve; Escape lleva a donde se abrió el buscador.
xdotool key --delay 200 Right Left Escape
: >"$log"
go_to redis
within 3 asked '^GET .*/datos/pods.*app%3Dredis' || fail "el mapa de un StatefulSet no pide sus pods"
: >"$log"
within 9 asked '^GET .*/datos/pods.*app%3Dredis' || fail "el mapa de un StatefulSet no se refresca"
close_window "tras usar el buscador"

# Los pods se piden solo con su pantalla abierta. La barra va al filtro, j y k mueven por la lista, y un pod
# lleva al mapa de su carga, con su panel abierto, y Escape lo cierra y luego vuelve a él.
start ""
sleep 1
asked '^GET /api/v1/pods' && fail "se piden los pods sin abrir su pantalla"
go_to pods
within 3 asked '^GET /api/v1/pods?limit=500' || fail "la pantalla de Pods no los pide"
sleep 0.5
xdotool type --delay 60 /ofertas
xdotool key --delay 200 Down
xdotool type --delay 200 jk
xdotool key --delay 200 Return
within 3 asked '^GET .*/tienda/pods.*app%3Dofertas' || fail "un pod no abre su carga con el teclado"
sleep 0.5
: >"$log"
xdotool key --delay 200 Escape Escape Return
within 3 asked '^GET .*/tienda/pods.*app%3Dofertas' || fail "al volver de la carga, el teclado no está en su pod"
sleep 0.3
xdotool key --delay 200 Escape Escape
sleep 0.3
go_to jobs
sleep 1
: >"$log"
sleep 6
asked '^GET /api/v1/pods' && fail "se siguen pidiendo los pods después de salir"
close_window "tras ver los pods"
only_reads

# Los eventos se piden solo con su pantalla abierta, y de quién es cada pod, una vez y solo con sus metadatos. Una versión
# de la sección lleva a la pestaña de su carga.
start ""
sleep 1
asked '^GET /api/v1/events' && fail "se piden los eventos sin abrir su pantalla"
go_to event
within 3 asked '^GET /api/v1/events?limit=500' || fail "la pantalla de Eventos no los pide"
within 3 asked '^GET /api/v1/pods?limit=500' || fail "no se pregunta de quién son los pods"
go_to histor
within 3 asked '^GET /apis/apps/v1/replicasets?limit=500' || fail "la sección de versiones no las pide"
within 3 asked '^GET /apis/apps/v1/controllerrevisions?limit=500' || fail "faltan las de los StatefulSets"
sleep 1.5
xdotool type --delay 60 /buscador
xdotool key --delay 200 Down Return
within 3 asked '^GET .*/tienda/replicasets.*app%3Dbuscador' || fail "una versión no abre su pestaña"
: >"$log"
sleep 11
asked '^GET /api/v1/events' && fail "se siguen pidiendo los eventos después de salir"
close_window "tras ver los eventos y las versiones"
only_reads
# Los operadores se piden solo con su pantalla abierta, y nunca Secrets: lo de Helm se le pregunta a kubectl. Una
# dirección se enseña antes de abrirse: el primer Intro saca el menú y el segundo la abre, entera y como único argumento.
mkdir "$tmp/bin"
cat >"$tmp/bin/xdg-open" <<EOF
#!/bin/sh
for a; do echo "[\$a]"; done >>"$tmp/opened"
EOF
chmod +x "$tmp/bin/xdg-open"
path="$tmp/bin:$PWD/tools/fake:$PATH" start ""
sleep 1
grep -qE 'coreos|KUBECTL|customresource' "$log" && fail "se piden los operadores sin abrir su pantalla"
go_to oper # el grupo, en los dos idiomas: la primera es Instalados
within 3 asked '^GET .*/clusterserviceversions' || fail "la pantalla de operadores no los pide"
within 5 asked '^GET .*/namespaces/argocd/ingresses' || fail "no se busca el panel de los operadores"
sleep 1
asked '^KUBECTL tabla de Helm en todos$' || fail "no se pregunta por lo instalado con Helm"
grep '/secrets' "$log" && fail "se han pedido Secrets por el proxy"
grep -vE '^(GET /|KUBECTL tabla)' "$log" && fail "hay peticiones que no son GET"
xdotool key --delay 300 Down Tab Return
sleep 0.5
[ -e "$tmp/opened" ] && fail "se abre una dirección sin enseñarla antes"
xdotool key Return
within 3 grep -sqxF '[https://strimzi.io/]' "$tmp/opened" || fail "no se abre la web del proyecto"
[ "$(wc -l <"$tmp/opened")" = 1 ] || fail "el navegador recibe algo más que la dirección"
close_window "tras ver los operadores"

# Los logs: se elige una carga con el teclado y se abre uno por pod; al salir se cortan todos. Solo van al disco si se
# guardan, en un archivo privado y sin pisar otro.
connections() { find "/proc/$(proxy_pid)/fd" -lname 'socket:*' 2>/dev/null | wc -l; }
few_connections() { [ "$(connections)" -le 3 ]; }
open_logs() {
    HOME="$tmp/home" LANG=es_ES.UTF-8 start "--log-rate 5"
    sleep 1
    go_to logs
    xdotool type --delay 30 carrito
    sleep 0.3
    xdotool key Return
    within 3 asked '^GET .*/tienda/pods/carrito-[^/]*/log?.*&follow=true' || fail "no se piden los logs"
}
mkdir -p "$tmp/home/Descargas"
open_logs
sleep 1.5
[ "$(grep -c '/log?' "$log")" = 4 ] || fail "se esperaba un log por pod: $(grep '/log?' "$log")"
[ "$(connections)" -ge 5 ] || fail "los logs no siguen abiertos"
xdotool mousemove --window "$win" 790 171 click 1
sleep 0.4
xdotool click 1
two_files() { [ "$(find "$tmp/home/Descargas" -name 'carrito-*.log' | wc -l)" = 2 ]; }
within 3 two_files || fail "no se guardan los logs, o uno pisa al otro"
[ "$(stat -c %a "$tmp"/home/Descargas/*.log | sort -u)" = 600 ] || fail "los logs guardados no son privados"
grep -q '^20.*Z carrito-.* app .*postgres reutilizada$' "$tmp"/home/Descargas/*.log || fail "falta algo en los logs guardados"
grep -rl 'postgres reutilizada' "$tmp" | grep -v "^$tmp/home/Descargas/" && fail "hay logs fuera del archivo que se ha pedido"
: >"$log"
go_to latido
within 2 few_connections || fail "al salir de los logs siguen abiertos"
sleep 2.5
asked '/log?' && fail "se siguen pidiendo logs después de salir"
close_window "tras ver los logs"
only_reads
open_logs
close_window "con los logs abiertos"

# Latido apunta lo que ve en un archivo privado, también con la ventana oculta, y recuerda cómo se dejó.
rm -rf "$XDG_STATE_HOME"
history() { ls "$XDG_STATE_HOME"/venule/latido-????????????????????????????????; }
opened=$(date +%s)
start ""
sleep 1.5
xdotool mousemove --window "$win" 1231 85 click 1
within 2 grep -sqx 'rango 86400' "$XDG_STATE_HOME/venule/latido-vista" || fail "no recuerda el periodo elegido"
[ "$(stat -c %a "$XDG_STATE_HOME/venule" "$(history)" | tr '\n' ' ')" = "700 600 " ] || fail "el historial no es privado"
grep -q '^[0-9]* D tienda pagos-api 1 3 x$' "$(history)" || fail "no se apuntan las cargas"
xdotool windowunmap "$win"
sleep 12
xdotool windowmap "$win"
within 3 window || fail "la ventana no vuelve"
close_window "tras estar oculta"
# Una sola lectura seguida, del principio al final.
[ "$(grep -c ' + .* D$' "$(history)")" = 2 ] || fail "con la ventana oculta hay huecos: $(grep ' D$' "$(history)")"
last=$(grep ' + .* D$' "$(history)" | tail -1 | cut -d' ' -f1)
[ "$last" -ge $((opened + 9)) ] || fail "con la ventana oculta deja de apuntar"
grep -qE 'demo|example|registry|:[0-9]' "$(history)" && fail "en el historial hay algo más que nombres"

# Dos a la vez con el mismo clúster: escribe una, y al cerrarse sigue la otra.
rm -rf "$XDG_STATE_HOME"
start ""
sleep 1.5
first=$app_pid
start ""
sleep 1.5
[ "$(grep -c ' \* D$' "$(history)")" = 1 ] || fail "dos Venules escriben a la vez el mismo historial"
kill -9 "$first"
wait "$first" 2>/dev/null
# Dice cómo está todo al tomar el relevo y otra vez en su lectura siguiente.
within 12 sh -c "[ \$(grep -c ' \* D\$' '$(history)') -ge 2 ]" || fail "la segunda Venule no sigue con el historial"
win=$(xdotool search --onlyvisible --pid "$app_pid" --name '^Venule$' | head -1)
close_window "la segunda de dos"
grep -vqE '^(venule-latido 1|[0-9]+ (\+ [0-9]+ [DSAJNU]|\* [DSAJNU]|[DSA] [^ ]+ [^ ]+ ([0-9]+ [0-9]+ [x~v]|!)|N - [^ ]+ ([0-9]+|-) ([0-9]+|-) [x~v]|J [^ ]+ [^ ]+ [0-9]+ [xv]))?$' "$(history)" && fail "hay líneas estropeadas en el historial"

# El tema sigue al sistema con la ventana abierta, hasta que se elige uno a mano. El portal de mentira
# tarda lo que diga "$tmp/slow".
cat >"$tmp/gdbus" <<EOF
#!/bin/sh
sleep "\$(cat "$tmp/slow")"
echo "(<<uint32 \$(cat "$tmp/scheme")>>,)"
EOF
chmod +x "$tmp/gdbus"
export DBUS_SESSION_BUS_ADDRESS=unix:path=/dev/null
dark='#1D1C1E' light='#FFFFFF'
# never COLOR: durante un segundo, el fondo no es de ese color ni una vez.
never() {
    local end=$(($(date +%s%N) + 1000000000))
    while [ "$(date +%s%N)" -lt "$end" ]; do
        paper "$1" && return 1
    done
    true
}
rm -rf "$XDG_STATE_HOME"
echo 0 >"$tmp/slow"
echo 2 >"$tmp/scheme"
path="$tmp:$PWD/tools/fake:$PATH" start ""
never "$dark" || fail "la primera vez, con el sistema en claro, se ve oscura un momento"
paper "$light" || fail "con el sistema en claro no sale clara"
[ "$(cat "$XDG_STATE_HOME/venule/tema")" = claro ] || fail "no recuerda el tema del sistema"
echo 1 >"$tmp/scheme"
within 15 paper "$dark" || fail "no sigue al sistema cuando pasa a oscuro"
xdotool mousemove --window "$win" 170 762 click 1
within 2 paper "$light" || fail "el botón no cambia el tema"
close_window "tras cambiar de tema"

# Con un portal lento abre como la última vez, sin esperarlo ni enseñar el otro tema.
echo 1.2 >"$tmp/slow"
path="$tmp:$PWD/tools/fake:$PATH" start ""
never "$light" || fail "con el portal lento se ve clara un momento"
paper "$dark" || fail "con el portal lento no abre como la última vez"
close_window "con el portal lento"
unset DBUS_SESSION_BUS_ADDRESS

# El proxy muere con la aplicación abierta: sigue abierta, deja de pedir y no abre otro.
start ""
within 3 asked '^GET .*/deployments' || fail "no se ha pedido la lista"
kill -9 "$(proxy_pid)"
sleep 1.5
ended && fail "sin proxy se cierra la ventana"
no_proxy || fail "se ha abierto otro proxy"
close_window "sin proxy"

# Muerte de golpe.
start "--delay 5"
within 3 asked '^GET .*/deployments' || fail "no se ha pedido la lista"
[ -n "$(proxy_pid)" ] || fail "el proxy no estaba vivo"
kill -9 "$app_pid"
wait "$app_pid" 2>/dev/null
app_pid=
within 2 no_proxy || fail "queda un proxy vivo después de kill -9"

# Sin kubectl la ventana sale igual.
mkdir "$tmp/empty"
path="$tmp/empty" start ""
no_proxy || fail "hay un proxy sin kubectl"
close_window "sin kubectl"

# Sin pantalla no hay ventana, pero tampoco se queda el proxy.
env -u DISPLAY -u WAYLAND_DISPLAY PATH="$PWD/tools/fake:$PATH" VENULE_FAKE_ARGS="--log $log" "$tmp/venule" >"$tmp/out" 2>&1
[ $? = 2 ] || fail "sin pantalla tenía que salir con 2"
within 2 no_proxy || fail "sin pantalla queda un proxy vivo"

echo OK
