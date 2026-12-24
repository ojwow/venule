#!/bin/bash
# Prueba el proxy de Venule con un kubectl de verdad y el clúster inventado: qué deja pasar y qué no.
#   tools/test_kubectl.sh RUTA_DE_KUBECTL
# Usa su propia configuración y su propia carpeta personal: nunca llega a tu clúster.
set -u
cd "$(dirname "$(readlink -f "$0")")/.." || exit 1
[ $# = 1 ] || { sed -n '2,4s/^# //p' "$0"; exit 1; }
kubectl=$(readlink -f "$1")
tmp=$(mktemp -d) || exit 1
pids=()
export XDG_RUNTIME_DIR="$tmp"
cleanup() {
    for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null; done
    wait 2>/dev/null
    rm -rf "$tmp"
}
trap cleanup EXIT
fail() {
    echo "FALLO: $*" >&2
    [ -s "$tmp/out" ] && sed 's/^/  | /' "$tmp/out" >&2
    exit 1
}
wait_line() {
    for _ in $(seq 200); do grep -q "^$1" "$2" && return 0; sleep 0.05; done
    fail "no ha salido «$1»"
}
expect() { grep -qxF -- "$1" "$tmp/out" || fail "falta la línea «$1»"; }

blood build venule.probe.main -o "$tmp/probe" >"$tmp/out" 2>&1 || fail "no compila"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmp/key" -out "$tmp/cert" -days 2 -subj /CN=venule \
    -addext subjectAltName=IP:127.0.0.1 2>/dev/null || fail "openssl no crea el certificado"
cat "$tmp/key" "$tmp/cert" >"$tmp/tls"

prefix=/k8s/clusters/c-1
log="$tmp/log"
python3 tools/fake_cluster.py --tls "$tmp/tls" --prefix "$prefix" --log "$log" >"$tmp/server" 2>&1 &
pids+=($!)
wait_line "Starting to serve" "$tmp/server"
port=$(sed -n 's/^Starting to serve on 127.0.0.1://p' "$tmp/server")

mkdir "$tmp/bin" "$tmp/home"
cat >"$tmp/clusters" <<YAML
apiVersion: v1
kind: Config
clusters: [{name: c, cluster: {server: "https://127.0.0.1:$port$prefix", certificate-authority: "$tmp/cert"}}]
users:
  - {name: u, user: {token: t}}
  - {name: x, user: {exec: {apiVersion: client.authentication.k8s.io/v1, command: /bin/false, interactiveMode: Never}}}
contexts:
  - {name: demo, context: {cluster: c, user: u}}
  - {name: datos, context: {cluster: c, user: u, namespace: datos}}
  - {name: caducado, context: {cluster: c, user: x}}
YAML
cat >"$tmp/bin/kubectl" <<SH
#!/bin/sh
exec env -i HOME='$tmp/home' KUBECONFIG='$tmp/config' PATH=/usr/bin:/bin KUBERC="\$KUBERC" KUBECTL_KUBERC="\$KUBECTL_KUBERC" '$kubectl' "\$@"
SH
# Unas preferencias que quitan el filtro del proxy y hacen que `get` lo saque todo. Todo lo de abajo se prueba con ellas.
mkdir "$tmp/home/.kube"
cat >"$tmp/home/.kube/kuberc" <<'YAML'
apiVersion: kubectl.config.k8s.io/v1beta1
kind: Preference
defaults:
  - {command: proxy, options: [{name: disable-filter, default: "true"}]}
  - {command: get, options: [{name: output, default: yaml}]}
YAML
chmod +x "$tmp/bin/kubectl"

# probe CONTEXTO [--hold]
probe() {
    { cat "$tmp/clusters"; echo "current-context: $1"; } >"$tmp/config"
    shift
    PATH="$tmp/bin:$PATH" "$tmp/probe" "$@" >"$tmp/out" 2>&1
}

# Todo lo que pide Venule llega, con la ruta de la dirección del clúster delante.
probe demo || fail "la conexión normal falla"
expect "deploys 15"
expect "lista StatefulSets 4 redis"
expect "lista DaemonSets 2"
expect "lista CronJobs 6 facturas"
expect "lista Autoescalado 3"
# Lo de Helm, con el `get` de kubectl: pide una tabla, y en ella no va el contenido.
expect "lista Helm  cert-manager:3:deployed kafka:3:failed informes:2:pending-upgrade grafana:6:deployed pagos:14:deployed"
grep '/secrets' "$log" | grep -vE "^GET $prefix/api/v1/secrets\?labelSelector=owner%3Dhelm&limit=500 application/json;as=Table;" && fail "se han pedido Secrets de otra forma"
grep -q '/secrets' "$log" || fail "no se ha preguntado por lo instalado con Helm"
grep -q '^lista Jobs 13 ' "$tmp/out" || fail "no llegan los Jobs"
grep -q '^lista Nodos 6 nodo-1:31/48 ' "$tmp/out" || fail "no llega el uso de los nodos"
expect "eventos x58"
expect "versiones Deployment pagos-api 14:4 13:2 12:0"
expect "versiones StatefulSet redis 7:1 6:0"
grep -q '^todos los eventos [0-9]* con dueño$' "$tmp/out" || fail "no se sabe de quién son los eventos"
expect "namespace default"
grep -q '^mapa tienda.com pagos pagos-api pagos-api-' "$tmp/out" || fail "el mapa no es el esperado"
grep -qv "^GET $prefix/api" "$log" && fail "alguna petición ha perdido la ruta del clúster"

probe datos || fail "la conexión con otro contexto falla"
expect "namespace datos"

# El programa que da las credenciales falla, como cuando caduca la sesión.
probe caducado && fail "sin credenciales tenía que fallar"
expect "error Tu sesión del clúster ha caducado. Vuelve a iniciarla en la terminal."

# Un contexto que no existe: se dice lo que dice kubectl.
probe nada && fail "sin contexto tenía que fallar"
expect "error kubectl no ha podido abrir la conexión. error: cannot locate context nada"

{ cat "$tmp/clusters"; echo "current-context: demo"; } >"$tmp/config"
PATH="$tmp/bin:$PATH" "$tmp/probe" --hold >"$tmp/out" 2>&1 &
pids+=($!)
wait_line listo "$tmp/out"
socket=$(sed -n 's/^base //p' "$tmp/out")
proxy=$(sed -n 's/^proxy //p' "$tmp/out")
[ "$(stat -c '%F %a' "$socket")" = "socket 700" ] || fail "kubectl no crea un socket privado"
open=$(python3 tools/open_ports.py "$proxy") || fail "no se puede saber qué puertos abre kubectl"
[ -z "$open" ] || fail "kubectl abre un puerto: $open"
: >"$log"
code() { curl --unix-socket "$socket" --path-as-is -s -o "$tmp/body" -w '%{http_code}' "$@"; }

ns=/api/v1/namespaces/tienda
# Uno que ya tuvo un intento anterior.
pod=$ns/pods/$(curl --unix-socket "$socket" -s "http://localhost$ns/pods?labelSelector=app%3Dpagos-api" | grep -o '"name": "pagos-api-[^"]*-[^"]*"' | head -1 | cut -d'"' -f4)
: >"$log"
allowed=("/apis/apps/v1/deployments?limit=500" "$ns/pods?labelSelector=app%3Dweb" "/api/v1/pods?limit=100" /api/v1/nodes
    /apis/metrics.k8s.io/v1beta1/nodes "$ns/services" "$ns/events" /api/v1/events /apis/networking.k8s.io/v1/namespaces/tienda/ingresses
    "$pod/log?container=app&timestamps=true&previous=true"
    /apis/apiextensions.k8s.io/v1/customresourcedefinitions
    /apis/operators.coreos.com/v1alpha1/clusterserviceversions /apis/operators.coreos.com/v1alpha1/namespaces/datos/clusterserviceversions
    /apis/olm.operatorframework.io/v1/clusterextensions /apis/kafka.strimzi.io/v1beta2/namespaces/datos/kafkas /apis/argoproj.io/v1alpha1/applications)
for list in apps/v1/statefulsets apps/v1/daemonsets apps/v1/replicasets apps/v1/controllerrevisions batch/v1/jobs batch/v1/cronjobs autoscaling/v2/horizontalpodautoscalers; do
    allowed+=("/apis/$list" "/apis/${list%/*}/namespaces/tienda/${list##*/}")
done
for path in "${allowed[@]}" /apis/apps/v1/namespaces/tienda/deployments; do
    [ "$(code "http://localhost$path")" = 200 ] || fail "el proxy no deja pasar $path"
done
[ "$(wc -l <"$log")" = 31 ] || fail "no han llegado todas las peticiones"

# Nada de esto llega al clúster. kubectl contesta 403, o 301 si la ruta no es la canónica; la
# canónica se vuelve a comprobar.
: >"$log"
for path in / /api /apis /version /metrics /static/ /api/v1/secrets /api/v1/services \
    $ns $ns/secrets "$ns/secrets?limit=1" $ns/secrets/x $ns/secrets/ $ns/configmaps $ns/%73ecrets $ns%2Fsecrets \
    $ns/pods/%2e%2e/secrets $ns/pods%2F..%2Fsecrets $ns/pods/../secrets $ns/secrets/../pods $ns/./secrets \
    /$ns/secrets //$ns//secrets $ns//secrets /api/v1/namespaces/../secrets /api/v1/namespaces/../pods \
    /api/v1/namespaces/%2e%2e/pods $ns/pods/ $ns/services/ $ns/pods/x $ns/services/x/proxy/ $ns/pods%0a "$ns/pods%0a/secrets" $ns/pods%00 \
    "$ns/secrets%3Fa=/pods" "$ns/secrets%23/pods" "$ns/secrets;/pods" "$ns/pods;/secrets" \
    /api/v1/watch/namespaces/tienda/secrets /API/v1/namespaces/tienda/pods \
    /apis/networkingxk8s/v1/namespaces/tienda/ingresses /apis/apps/v1/deployments/ \
    /apis/apps/v1/namespaces/tienda/deployments/web /apis/apps/v1/replicasets/x $ns/events/x /apis/apps/v1/namespaces/tienda/statefulsets/x/scale \
    /api/v1/nodes/nodo-1 /api/v1/nodes/nodo-1/proxy/ /api/v1/namespaces/tienda/nodes /api/v1/pods/x /api/v1/podsecrets \
    /apis/batch/v1/namespaces/tienda/jobs/x /apis/batch/v1beta1/cronjobs /apis/autoscaling/v1/horizontalpodautoscalers \
    /apis/metrics.k8s.io/v1beta1/pods $prefix/api/v1/nodes /apis/metricsxk8s/v1beta1/nodes \
    /apis/networking.k8s.io/v1/ingresses /apis/apps/v1/namespaces/tienda/x/deployments \
    /apis/kafka.strimzi.io/v1beta2/namespaces/datos/kafkas/pedidos /apis/kafka.strimzi.io/v1beta2/namespaces/datos/kafkas/pedidos/status \
    /apis/kafka.strimzi.io/v1beta2 /apis/kafka.strimzi.io /apis/kafka.strimzi.io/v1beta2/secrets /apis/x.io/v1/namespaces/tienda/secrets \
    /apis/rbac.authorization.k8s.io/v1/roles /apis/certificates.k8s.io/v1/certificatesigningrequests /apis/events.k8s.io/v1/events \
    /apis/oauth.openshift.io/v1/oauthclients /apis/networking.k8s.io/v1/namespaces/tienda/networkpolicies /apis/apps/v1/controllerrevisions/x \
    /apis/policy/v1/poddisruptionbudgets /apis/metrics.k8s.io/v1beta1/namespaces/tienda/pods \
    /apis/argoproj.io/v1alpha1/../../../api/v1/secrets /apis/argoproj.io/v1alpha1/applications/../../../../api/v1/secrets \
    /apis/argoproj.io/v1alpha1/applications%2f..%2f..%2f..%2f..%2fapi/v1/secrets /apis/a.b/v1/..%2f..%2f..%2fapi%2fv1%2fsecrets \
    /apis//api/v1/secrets /apis/a.b/v1//secrets /apis/a.b/../../api/v1/namespaces/tienda/secrets /apis/v1/secrets /api/v1/Secrets \
    /api/v1/secrets/ /api/v1/secrets/x /api/v1/watch/secrets "/api/v1/secrets?labelSelector=owner%3Dhelm" "$ns/secrets?labelSelector=owner%3Dhelm" \
    "/api/v1/secrets?watch=1" /api/v1/%73ecrets /api/v1/secret%73 /api/v1/secrets%20 /api/v1/secrets%00 "/api/v1/secrets;a=b" \
    "$prefix$ns/secrets" "$prefix$ns/pods"; do
    got=$(code "http://localhost$path")
    case "$got" in
        403 | 400 | 404) ;;
        301) got=$(code -L "http://localhost$path"); [ "$got" = 403 ] || [[ $path == */../pods ]] || fail "$path acaba en $got" ;;
        *) fail "el proxy responde $got a $path" ;;
    esac
done
grep -vxE "GET $prefix($ns|/api/v1)/pods" "$log" && fail "ha llegado al clúster algo que no debía"
grep -qiE "secret|configmaps" "$log" && fail "se ha llegado a los Secrets o a los ConfigMaps"
# Tampoco pidiéndolos sin contenido: el proxy no puede saber si es verdad.
for accept in "application/json;as=Table;v=v1;g=meta.k8s.io" "application/json;as=PartialObjectMetadataList;g=meta.k8s.io;v=v1"; do
    [ "$(code -H "Accept: $accept" "http://localhost/api/v1/secrets?labelSelector=owner%3Dhelm")" = 403 ] || fail "pasan los Secrets con Accept"
done
# De un pod solo se deja pasar el log: nada que ejecute, conecte, cambie o lea otra cosa, tampoco pidiendo cambiar
# de protocolo como hace kubectl.
: >"$log"
for path in $pod $pod/ $pod/exec "$pod/exec?command=sh&stdin=true" $pod/attach $pod/portforward $pod/proxy $pod/proxy/ \
    $pod/proxy/log $pod/exec/log $pod/log/ $pod/log/x $pod/logs $pod/LOG $pod/status $pod/eviction $pod/binding $pod/resize \
    $pod/ephemeralcontainers $pod/log%0a $pod/log%00 "$pod/log;/exec" $ns/pods/log $ns/pods//log $ns/pods/../log \
    $ns/pods/%2e%2e/log $ns/pods/.../log $ns/pods/a/b/log $ns/secrets/x/log $ns/services/x/log /api/v1/pods/x/log \
    /api/v1/namespaces/tienda/x/pods/y/log /api/v1/namespaces//pods/x/log /apis/apps/v1/namespaces/tienda/deployments/web/log; do
    for upgrade in "" SPDY/3.1 websocket; do
        got=$(code ${upgrade:+-H "Connection: Upgrade" -H "Upgrade: $upgrade"} "http://localhost$path")
        case "$got" in
            403 | 400 | 404) ;;
            301) got=$(code -L "http://localhost$path"); [ "$got" = 403 ] || fail "$path acaba en $got" ;;
            *) fail "el proxy responde $got a $path ${upgrade}" ;;
        esac
    done
done
[ -s "$log" ] && fail "ha llegado al clúster algo de un pod que no es su log: $(head -1 "$log")"
for method in POST PUT PATCH DELETE; do
    [ "$(code -X "$method" "http://localhost$pod/log")" = 403 ] || fail "no se rechaza $method en un log"
    [ "$(code -X "$method" "http://localhost$ns/pods")" = 403 ] || fail "no se rechaza $method"
done
grep -v '^GET ' "$log" && fail "ha llegado una escritura"
# Tampoco lo que manda una página web, que no puede elegir la cabecera Host.
[ "$(code -H 'Host: example.com' "http://localhost$ns/pods")" = 403 ] || fail "se atiende a otro Host"

# Y esas preferencias son de verdad: sin apagarlas, un proxy con el mismo filtro deja pasar los Secrets. Un kubectl que aún
# no las conoce no las lee, y entonces no hay nada que probar.
KUBERC='' KUBECTL_KUBERC='' "$tmp/bin/kubectl" proxy --append-server-path --unix-socket="$tmp/abierto" --accept-paths='^/api/v1/nodes$' >"$tmp/out" 2>&1 &
pids+=($!)
wait_line "Starting to serve" "$tmp/out"
open=$(curl --unix-socket "$tmp/abierto" -s -o /dev/null -w '%{http_code}' "http://localhost$ns/secrets")
minor=$("$tmp/bin/kubectl" version --client 2>/dev/null | sed -n 's/^Client Version: v1\.\([0-9]*\).*/\1/p')
[ "$open" = 200 ] || [ "${minor:-99}" -lt 34 ] || fail "la prueba del kuberc no prueba nada: responde $open"

echo OK
