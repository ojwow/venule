#!/bin/bash
# Prueba Venule contra un servidor de Kubernetes de verdad, creado para la prueba con k3s y sin nodos.
#   tools/test_real.sh RUTA_DE_K3S [CAPTURA.png]
# Nunca usa otro clúster: la configuración de kubectl y la carpeta personal son temporales, y
# sigue solo si esa configuración apunta al k3s que acaba de arrancar aquí.
set -u
cd "$(dirname "$(readlink -f "$0")")/.." || exit 1
[ $# -ge 1 ] || { sed -n '2,3s/^# //p' "$0"; exit 1; }
[ "$(id -u)" != 0 ] || { echo "Ejecútalo sin root." >&2; exit 1; }
k3s=$(readlink -f "$1")
shot=${2:-}
port=16443
tmp=$(mktemp -d) || exit 1
pids=()
cleanup() {
    for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null; done
    wait 2>/dev/null
    rm -rf "$tmp"
}
trap cleanup EXIT
fail() {
    echo "FALLO: $*" >&2
    [ -s "$tmp/out" ] && tail -20 "$tmp/out" | sed 's/^/  | /' >&2
    exit 1
}
within() { # SEGUNDOS ORDEN...
    local end=$((SECONDS + $1))
    shift
    until "$@"; do [ "$SECONDS" -lt "$end" ] || return 1; sleep 0.1; done
}
expect() { grep -q -- "$1" "$tmp/out" || fail "falta «$1»"; }

blood build venule.probe.main -o "$tmp/probe" >"$tmp/out" 2>&1 || fail "no compila"
blood build --release venule.main -o "$tmp/venule" >"$tmp/out" 2>&1 || fail "no compila"

mkdir "$tmp/bin" "$tmp/home"
# Las variables K3S_* de quien lo ejecuta (K3S_URL, K3S_TOKEN...) podrían unir este k3s a un
# clúster de verdad: ni el servidor ni kubectl heredan nada.
clean_env=(env -i "HOME=$tmp/home" "KUBECONFIG=$tmp/kubeconfig" PATH=/usr/bin:/bin:/usr/sbin:/sbin)
{
    echo '#!/bin/sh'
    printf 'exec'
    printf " '%s'" "${clean_env[@]}" "$k3s" kubectl
    echo ' "$@"'
} >"$tmp/bin/kubectl"
chmod +x "$tmp/bin/kubectl"
export HOME="$tmp/home" XDG_RUNTIME_DIR="$tmp" KUBECONFIG="$tmp/kubeconfig" PATH="$tmp/bin:$PATH"
unset WAYLAND_DISPLAY
(exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && fail "el puerto $port está ocupado"

# El registro de auditoría dice quién pide qué.
cat >"$tmp/audit.yaml" <<'YAML'
apiVersion: audit.k8s.io/v1
kind: Policy
omitStages: [RequestReceived]
rules: [{level: Metadata}]
YAML
# k3s escribe en /etc/rancher, que puede ser el de un clúster de verdad: aquí ve otro /etc, solo
# suyo, con enlaces a lo que hay en el de siempre.
mkdir "$tmp/etc"
# shellcheck disable=SC2016
"${clean_env[@]}" unshare --map-root-user --mount sh -ec '
    mount --rbind /etc "$1"; mount -t tmpfs tmpfs /etc
    for f in "$1"/*; do [ "$f" = "$1/rancher" ] || ln -s "$f" /etc/; done
    shift; exec "$@"' - "$tmp/etc" \
    "$k3s" server --disable-agent --data-dir "$tmp/data" --write-kubeconfig "$KUBECONFIG" \
    --bind-address 127.0.0.1 --advertise-address 127.0.0.1 --https-listen-port "$port" \
    --disable traefik,servicelb,metrics-server,coredns,local-storage --disable-helm-controller \
    --disable-network-policy --disable-cloud-controller --egress-selector-mode disabled \
    --kube-apiserver-arg "audit-policy-file=$tmp/audit.yaml" --kube-apiserver-arg "audit-log-path=$tmp/audit" \
    >"$tmp/k3s.log" 2>&1 &
pids+=($!)
ready() { kubectl get serviceaccount default >/dev/null 2>&1; }
within 90 ready || { tail -5 "$tmp/k3s.log" >&2; fail "k3s no arranca"; }
server=$(kubectl config view --minify -o 'jsonpath={.clusters[0].cluster.server}')
[ "$server" = "https://127.0.0.1:$port" ] || fail "la configuración apunta a $server"

(
    set -e
    kubectl create namespace tienda
    kubectl create namespace masa
    # Un namespace en el que no cabe ningún pod.
    kubectl create namespace lleno
    kubectl create quota -n lleno cuota --hard=pods=0
    kubectl create deployment -n lleno sin-sitio --image=nginx:1.27
    kubectl apply -n tienda -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: catalogo}
spec:
  replicas: 2
  selector: {matchExpressions: [{key: app, operator: In, values: [catalogo, catalogo-viejo]}]}
  template: {metadata: {labels: {app: catalogo}}, spec: {containers: [{name: app, image: "nginx:1.27"}]}}
YAML
    kubectl create deployment -n tienda pagos-api --image=registry.example.invalid/no-existe:1 --replicas=3
    kubectl create deployment -n tienda ofertas --image=nginx:1.27 --replicas=0
    kubectl create service clusterip -n tienda pagos-api --tcp=80
    kubectl create service clusterip -n tienda catalogo --tcp=80
    kubectl create service externalname -n tienda externo --external-name=example.com
    kubectl create ingress -n tienda tienda --rule='tienda.example/pagos*=pagos-api:80' --rule='tienda.example/*=catalogo:80'
    # El primer host no lleva a pagos-api: no puede salir en su mapa.
    kubectl create ingress -n tienda dos --rule='catalogo.example/*=catalogo:80' --rule='pagos.example/*=pagos-api:80'
    # Las demás cargas. Sin nodos no arranca ninguna, y sin metrics-server el autoescalado no puede medir.
    kubectl create namespace varios
    kubectl apply -n varios -f - <<'YAML'
apiVersion: apps/v1
kind: StatefulSet
metadata: {name: redis}
spec:
  replicas: 2
  serviceName: redis
  selector: {matchLabels: {app: redis}}
  template: {metadata: {labels: {app: redis}}, spec: {containers: [{name: app, image: "redis:7.4"}]}}
---
apiVersion: apps/v1
kind: DaemonSet
metadata: {name: agente}
spec:
  selector: {matchLabels: {app: agente}}
  template: {metadata: {labels: {app: agente}}, spec: {containers: [{name: app, image: "agente:1"}]}}
YAML
    kubectl create job -n varios migracion --image=migracion:1
    kubectl create cronjob -n varios copia --image=copia:1 --schedule='0 3 * * *'
    # Lo que deja Helm: una versión, con su contenido, que Venule no puede pedir. Y un Secret cualquiera.
    kubectl create secret generic -n tienda sh.helm.release.v1.pagos.v2 --type=helm.sh/release.v1 --from-literal=release=NO-PEDIR
    kubectl label secret -n tienda sh.helm.release.v1.pagos.v2 owner=helm name=pagos version=2 status=deployed modifiedAt=1767225600
    kubectl create secret generic -n tienda clave --from-literal=clave=NO-PEDIR
    kubectl autoscale deployment -n tienda catalogo --min=2 --max=4 --cpu=70%
    # Tres versiones de un Deployment y vuelta a la primera, y lo mismo con dos de un StatefulSet.
    kubectl create deployment -n varios vueltas --image=vueltas:1
    sleep 2
    kubectl set image -n varios deployment/vueltas vueltas=vueltas:2
    sleep 2
    kubectl set env -n varios deployment/vueltas NIVEL=info
    sleep 2
    kubectl rollout undo -n varios deployment/vueltas --to-revision=1
    kubectl set image -n varios statefulset/redis app=redis:7.5
    sleep 2
    kubectl rollout undo -n varios statefulset/redis
    # Más de una página de 500.
    for i in $(seq 510); do
        printf -- '---\n{apiVersion: apps/v1, kind: Deployment, metadata: {name: masa-%d}, spec: {replicas: 0, selector: {matchLabels: {app: m}}, template: {metadata: {labels: {app: m}}, spec: {containers: [{name: a, image: a}]}}}}\n' "$i"
    done | kubectl create -n masa -f -
    # Venule entra con dos usuarios propios: uno lo ve todo y otro no ve los Ingress.
    kubectl create clusterrole limitado --verb=list --resource=deployments.apps,pods,services,events
    for user in "todo cluster-admin" "limitado limitado"; do
        read -r name role <<<"$user"
        kubectl create serviceaccount "$name"
        kubectl create clusterrolebinding "$name" --clusterrole="$role" --serviceaccount="default:$name"
        kubectl config set-credentials "$name" --token="$(kubectl create token "$name")"
        kubectl config set-context "venule-$name" --cluster=default --user="$name"
    done
    # Y con un tercero, que solo ve el namespace tienda.
    kubectl create serviceaccount solo
    kubectl create rolebinding -n tienda solo --clusterrole=view --serviceaccount=default:solo
    token=$(kubectl create token solo)
    kubectl config set-credentials solo --token="$token"
    kubectl config set-context venule-solo --cluster=default --user=solo --namespace=tienda
) >"$tmp/out" 2>&1
created=$?
[ "$created" = 0 ] || fail "no se han podido crear los datos"
pods() { [ "$(kubectl get pods -n tienda --no-headers 2>/dev/null | wc -l)" = 5 ]; }
within 30 pods || fail "no salen los 5 pods"
# El controlador ha terminado con todos: a partir de aquí el clúster está quieto.
settled() {
    [ "$(kubectl get deployments -A -o 'jsonpath={range .items[*]}{.status.conditions[-1:].reason}{"\n"}{end}' |
        grep -cxE 'NewReplicaSetAvailable|ReplicaSetUpdated|FoundNewReplicaSet|FailedCreate')" = 515 ]
}
within 120 settled || fail "el clúster no se queda quieto"
# Sin `lleno`: ahí Kubernetes lo sigue intentando y el mensaje cambia solo.
state() { for ns in tienda masa default; do kubectl get deployments,services,ingresses,pods -n "$ns" -o json; done | sha256sum; }
sleep 3
before=$(state)

kubectl config use-context "venule-todo" >/dev/null
"$tmp/probe" >"$tmp/out" 2>&1 || fail "la conexión falla"
expect '^deploys 515$'
expect '^lista StatefulSets 1 redis$'
expect '^lista DaemonSets 1$'
expect '^lista Jobs 1 migracion$'
expect '^lista CronJobs 1$'
expect '^lista Autoescalado 1'
expect '^versiones Deployment vueltas 4:2 3:1 2:1$'
expect '^versiones StatefulSet redis 3:1 2:0$'
expect '^versiones DaemonSet agente 1:0$'
expect '^todos los eventos [0-9]* con dueño$'
expect '^lista Helm  pagos:2:deployed$'
expect '^lista Nodos 0 El clúster no ofrece el uso de los nodos.$'
expect '^fallo sin-sitio pods .* is forbidden: exceeded quota: cuota'
expect '^mapa pagos.example tienda.example pagos-api pagos-api pagos-api-[^ ]* pagos-api-[^ ]* pagos-api-[^ ]*$'
# Los dos Ingress, el Service, el autoescalado, el Deployment y sus pods.
expect '^mapa catalogo.example tienda.example catalogo catalogo catalogo catalogo-[^ ]* catalogo-[^ ]*$'
grep -q '^aviso' "$tmp/out" && fail "avisa sin motivo"

kubectl config use-context "venule-limitado" >/dev/null
"$tmp/probe" >"$tmp/out" 2>&1 || fail "sin permiso para Ingress no hay mapa"
expect '^aviso No tienes permiso para ver Ingress.$'
expect '^mapa pagos-api pagos-api pagos-api-'

kubectl config use-context "venule-solo" >/dev/null
"$tmp/probe" >"$tmp/out" 2>&1 || fail "con permiso en un solo namespace no hay lista"
expect '^solo tienda$'
expect '^deploys 3$'
# El papel `view` no deja ver Secrets, tampoco sus etiquetas.
expect '^lista Helm No tienes permiso para ver los Secrets'
expect '^mapa pagos.example tienda.example pagos-api pagos-api'

# La ventana: abre el mapa de pagos-api, el tercero de la lista, y luego muere de golpe.
kubectl config use-context "venule-todo" >/dev/null
if [ -z "${DISPLAY:-}" ]; then
    exec 3<>"$tmp/display"
    Xvfb -displayfd 3 -screen 0 1280x800x24 >/dev/null 2>&1 &
    pids+=($!)
    within 10 test -s "$tmp/display" || fail "Xvfb no arranca"
    DISPLAY=":$(head -1 "$tmp/display")"
    export DISPLAY
fi
"$tmp/venule" >"$tmp/out" 2>&1 &
app=$!
pids+=("$app")
window() { win=$(xdotool search --onlyvisible --pid "$app" --name '^Venule$' 2>/dev/null | head -1); [ -n "$win" ]; }
within 5 window || fail "la ventana no sale"
sleep 2
# El buscador lleva a la lista: la ventana se abre en Latido.
xdotool windowfocus "$win" key ctrl+k
sleep 0.5
xdotool type --delay 30 deployments
sleep 0.5
xdotool key --delay 200 Return Down Down Down Return
sleep 1.5
[ -z "$shot" ] || import -window "$win" "$shot"
proxy=$(pgrep -P "$app" -x kubectl) || fail "el proxy no estaba vivo"
pids+=("$proxy")
# Un zombi ya ha muerto; solo falta que alguien lo recoja.
no_proxy() { ! [ -r "/proc/$proxy/stat" ] || grep -q '^State:[[:space:]]*Z' "/proc/$proxy/status" 2>/dev/null; }
kill -9 "$app"
wait "$app" 2>/dev/null
within 2 no_proxy || fail "queda un proxy vivo después de kill -9"

# Nada ha cambiado, y Venule solo ha pedido listas; de los Secrets, solo los de Helm.
[ "$(state)" = "$before" ] || fail "algo ha cambiado en el clúster"
python3 - "$tmp/audit" >"$tmp/out" 2>&1 <<'PY' || fail "Venule ha pedido algo que no debe"
import collections, json, sys
seen = collections.Counter()
with open(sys.argv[1], encoding="utf-8") as log:
    for e in map(json.loads, log):
        if e["user"]["username"] in ("system:serviceaccount:default:todo", "system:serviceaccount:default:limitado",
                                     "system:serviceaccount:default:solo"):
            ref = e.get("objectRef", {})
            resource = ref.get("resource")
            if resource == "secrets" and e["requestURI"].endswith("/secrets?labelSelector=owner%3Dhelm&limit=500"):
                resource = "secrets de Helm"
            seen[e["verb"], resource, e["responseStatus"]["code"]] += 1
for (verb, resource, code), n in sorted(seen.items(), key=str):
    print(verb, resource, code, n)
allowed = {"deployments", "statefulsets", "daemonsets", "jobs", "cronjobs", "horizontalpodautoscalers", "nodes",
           "pods", "services", "ingresses", "events", "replicasets", "controllerrevisions", "secrets de Helm"}
sys.exit(not seen or any(v != "list" or r not in allowed for v, r, _ in seen))
PY
cat "$tmp/out"
echo OK
