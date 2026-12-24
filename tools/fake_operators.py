"""Los operadores del clúster inventado: los del prototipo, uno con direcciones tramposas y otro de OLM v1. Lo usa
fake_cluster.py. Las direcciones de los proyectos son las suyas; las demás no existen."""
import base64
import calendar
import time
from urllib.parse import unquote

DAY = 24 * 3600
OLM = "apis/operators.coreos.com/v1alpha1"
OLM_V1 = "apis/olm.operatorframework.io/v1"
CRDS = "apis/apiextensions.k8s.io/v1"
LISTS = ("clusterserviceversions", "clusterextensions", "customresourcedefinitions", "secrets", "objects")
# Lo que lleva dentro cada Secret de Helm. No tiene que salir de aquí.
FORBIDDEN = base64.b64encode(b"CONTENIDO-QUE-VENULE-NO-PIDE").decode()

READY = {"name": "Ready", "type": "string", "jsonPath": '.status.conditions[?(@.type=="Ready")].status'}
AGE = {"name": "Age", "type": "date", "jsonPath": ".metadata.creationTimestamp"}


def column(name, path, kind="string", **more):
    return {"name": name, "type": kind, "jsonPath": path, **more}


# plural, grupo, versiones (la primera es la que se guarda), tipo, de todo el clúster, cuántos, en qué namespace, columnas
RESOURCES = [
    ("applications", "argoproj.io", ["v1alpha1"], "Application", False, 14, "argocd",
     [column("Sync Status", ".status.sync.status"), column("Health Status", ".status.health.status"),
      column("Revision", ".status.sync.revision", priority=10)]),
    ("appprojects", "argoproj.io", ["v1alpha1"], "AppProject", False, 3, "argocd", []),
    ("argocds", "argoproj.io", ["v1beta1"], "ArgoCD", False, 1, "argocd", [column("Phase", ".status.phase")]),
    ("clusters", "postgresql.cnpg.io", ["v1"], "Cluster", False, 2, "datos",
     [column("Instances", ".status.instances", "integer"), column("Ready", ".status.readyInstances", "integer"),
      column("Status", ".status.phase"), column("Primary", ".status.currentPrimary")]),
    ("kafkas", "kafka.strimzi.io", ["v1beta2"], "Kafka", False, 1, "datos", [READY, column("Warnings", ".status..warnings")]),
    ("kafkatopics", "kafka.strimzi.io", ["v1beta2", "v1beta1"], "KafkaTopic", False, 12, "datos",
     [column("Partitions", ".spec.partitions", "integer"), READY]),
    ("certificates", "cert-manager.io", ["v1"], "Certificate", False, 9, "tienda",
     [READY, column("Secret", ".spec.secretName"), column("Expires", ".status.notAfter", "date")]),
    ("clusterissuers", "cert-manager.io", ["v1"], "ClusterIssuer", True, 2, None, [READY]),
    ("prometheuses", "monitoring.coreos.com", ["v1"], "Prometheus", False, 2, "monitorizacion",
     [column("Desired", ".spec.replicas", "integer"), READY]),
    ("prometheusrules", "monitoring.coreos.com", ["v1"], "PrometheusRule", False, 22, "monitorizacion", []),
    ("externalsecrets", "external-secrets.io", ["v1"], "ExternalSecret", False, 18, "tienda", [READY]),
    ("clustersecretstores", "external-secrets.io", ["v1"], "ClusterSecretStore", True, 1, None, [READY]),
    ("sleepinfos", "kube-green.com", ["v1alpha1"], "SleepInfo", False, 4, "interno", [column("Weekdays", ".spec.weekdays")]),
    # De quién es este no lo dice nada.
    ("nodepools", "karpenter.sh", ["v1"], "NodePool", True, 2, None, [column("NodeClass", ".spec.template.spec.nodeClassRef.name")]),
]
HELM_MARKS = {
    "labels": {"app.kubernetes.io/managed-by": "Helm", "app.kubernetes.io/version": "1.17.0", "helm.sh/chart": "cert-manager-1.17.0"},
    "annotations": {"meta.helm.sh/release-name": "cert-manager", "meta.helm.sh/release-namespace": "cert-manager"},
}
V1_MARKS = {"labels": {"olm.operatorframework.io/owner-kind": "ClusterExtension", "olm.operatorframework.io/owner-name": "kube-green"}}

# nombre, el que se enseña, namespace, versión, proveedor, estado, motivo, a cuál sustituye, grupos, direcciones
CSVS = [
    ("argocd-operator.v2.14.3", "Argo CD", "argocd", "2.14.3", "Argo CD Community", "Succeeded", "InstallSucceeded", None, ["argoproj.io"],
     [("Documentación", "https://argo-cd.readthedocs.io/en/stable/"), ("Web", "https://argoproj.github.io/cd/"),
      ("Código", "https://github.com/argoproj/argo-cd")]),
    ("cloudnative-pg.v1.25.1", "CloudNativePG", "cnpg-system", "1.25.1", "The CloudNativePG Contributors", "Succeeded", "InstallSucceeded", None,
     ["postgresql.cnpg.io"], [("CloudNativePG", "https://cloudnative-pg.io/")]),
    ("strimzi-cluster-operator.v0.45.0", "Strimzi", "datos", "0.45.0", "Strimzi", "Failed", "ComponentUnhealthy", None, ["kafka.strimzi.io"],
     [("Website", "https://strimzi.io/")]),
    ("prometheusoperator.v0.80.0", "Prometheus Operator", "monitorizacion", "0.80.0", "Red Hat", "Succeeded", "InstallSucceeded", None,
     ["monitoring.coreos.com"], [("Web", "https://prometheus-operator.dev/")]),
    ("external-secrets-operator.v0.14.2", "External Secrets", "external-secrets", "0.14.2", "External Secrets", "Replacing", "BeingReplaced", None,
     ["external-secrets.io"], [("Web", "https://external-secrets.io/")]),
    ("external-secrets-operator.v0.15.0", "External Secrets", "external-secrets", "0.15.0", "External Secrets", "Installing", "InstallWaiting",
     "external-secrets-operator.v0.14.2", ["external-secrets.io"], [("Web", "https://external-secrets.io/")]),
    # Direcciones que quieren pasar por otras, o hacer algo que no es abrir una web.
    ("panel-gratis.v9.9.9", "Panel gratis\u202e\n", "interno", "9.9.9", "nadie", "Succeeded", "InstallSucceeded", None, [],
     [("Web oficial de Argo CD", "https://argo-cd.readthedocs.io@evil.example/"), ("Ayuda", "javascript:alert(document.cookie)"),
      ("Local", "file:///etc/passwd"), ("argo-cd.readthedocs.io", "https://\u0430rgo-cd.readthedocs.io/en/"),
      ("Orden", "https://example.com/$(touch${IFS}/tmp/venule-pwned);id"), ("Dos", "https://example.com/\nhttps://evil.example/")]),
]
MESSAGES = {"ComponentUnhealthy": "installing: waiting for deployment strimzi-cluster-operator to become ready: deployment "
                                  "\"strimzi-cluster-operator\" not available: Deployment does not have minimum availability."}
# namespace, nombre, revisión, estado, hace cuánto
RELEASES = [("tienda", "pagos", 14, "deployed", 4 * 3600), ("monitorizacion", "grafana", 6, "deployed", 40 * DAY),
            ("datos", "kafka", 3, "failed", 12 * DAY), ("cert-manager", "cert-manager", 3, "deployed", 21 * DAY),
            ("interno", "informes", 2, "pending-upgrade", 90)]
# Lo que se ve desde fuera: namespace, Service, sus pods, host.
# El de Argo CD no lleva al operador sino a lo que crea para su ArgoCD.
DOORS = [("argocd", "argocd-server", "argocd-server", "argocd.tienda.com"),
         ("monitorizacion", "prometheus-web", "prometheusoperator", "prometheus.tienda.com")]


class Operators:
    def __init__(self, meta, stamp, empty=False, crds=0):
        self.meta, self.stamp, self.empty = meta, stamp, empty
        more = max(crds - len(RESOURCES), 0)
        self.resources = RESOURCES + [(f"cosas{i:03d}", f"grupo{i // 15:02d}.example.com", ["v1"], f"Cosas{i:03d}", False, i % 7, "datos", [READY])
                                      for i in range(more)]
        # Cada quince, de un operador.
        self.csv_list = CSVS + [(f"operador-{g:02d}.v1.0.0", f"Operador {g:02d}", "plataforma", "1.0.0", "nadie", "Succeeded", "InstallSucceeded", None,
                                 [f"grupo{g:02d}.example.com"], [("Web", f"https://grupo{g:02d}.example.com/")]) for g in range((more + 14) // 15)]
        # Lo que pesa de verdad el esquema de un CRD mediano.
        text = {"type": "string", "description": "Un campo como los de cualquier esquema, con su explicación entera. " * 3}
        self.schema = {"type": "object", "properties": {f"campo{i}": text for i in range(250)}} if crds else {"type": "object"}
        self.crd_items = None

    def serves(self, group, name):
        """Si la API tiene esa lista. Los Secrets están siempre: son de Kubernetes."""
        if (group, name) in (("api/v1", "secrets"), (CRDS, "customresourcedefinitions")):
            return True
        if self.empty:
            return False
        if (group, name) in ((OLM, "clusterserviceversions"), (OLM_V1, "clusterextensions")):
            return True
        return self.owns(group, name)

    def owns(self, group, name):
        """Si es la lista de los objetos de un recurso propio."""
        return not self.empty and any(group in [f"apis/{r[1]}/{v}" for v in r[2]] and name == r[0] for r in self.resources)

    def select(self, resource, ns, query):
        if self.empty and resource != "secrets":
            return []
        items = {"clusterserviceversions": self.csvs, "clusterextensions": self.extensions,
                 "customresourcedefinitions": self.crds, "secrets": self.secrets}[resource]()
        fields = dict(t.split("=", 1) for t in unquote(query.get("fieldSelector", "")).split(",") if t)
        if "metadata.name" in fields:
            items = [i for i in items if i["metadata"]["name"] == fields["metadata.name"]]
        selector = query.get("labelSelector", "")
        labels = [i["metadata"].get("labels", {}) for i in items]
        if selector == "!olm.copiedFrom":
            items = [i for i, have in zip(items, labels) if "olm.copiedFrom" not in have]
        elif selector == "owner=helm":
            items = [i for i, have in zip(items, labels) if have.get("owner") == "helm"]
        return [i for i in items if ns in (None, i["metadata"].get("namespace"))]

    def csvs(self):
        out = []
        for name, title, ns, version, provider, phase, reason, replaces, groups, links in self.csv_list:
            owned = [{"name": f"{r[0]}.{r[1]}", "kind": r[3], "version": r[2][0]} for r in self.resources if r[1] in groups]
            deployments = [{"name": name.split(".")[0], "spec": {"template": {"metadata": {"labels": {"app": name.split(".")[0]}}}}}]
            item = {
                "metadata": self.meta(ns, name, 30 * DAY),
                "spec": {"displayName": title, "version": version, "provider": {"name": provider},
                         "icon": [{"base64data": "bm8gZXMgdW5hIGltYWdlbg==", "mediatype": "image/svg+xml"}],
                         "links": [{"name": n, "url": u} for n, u in links], "install": {"spec": {"deployments": deployments}},
                         "customresourcedefinitions": {"owned": owned}, **({"replaces": replaces} if replaces else {})},
                "status": {"phase": phase, "reason": reason, "message": MESSAGES.get(reason, "")},
            }
            out.append(item)
            if name.startswith("cloudnative-pg"):  # de todo el clúster: OLM lo copia en los demás
                out += [{**item, "metadata": self.meta(other, name, 30 * DAY, labels={"olm.copiedFrom": ns})}
                        for other in ("tienda", "datos", "plataforma")]
        return out

    def extensions(self):
        done = [{"type": "Installed", "status": "True", "reason": "Succeeded"}, {"type": "Progressing", "status": "True", "reason": "Succeeded"}]
        return [{"metadata": {"name": "kube-green", "creationTimestamp": self.stamp(9 * DAY)},
                 "spec": {"namespace": "interno", "source": {"sourceType": "Catalog", "catalog": {"packageName": "kube-green"}}},
                 "status": {"install": {"bundle": {"name": "kube-green.v0.7.0", "version": "0.7.0"}}, "conditions": done}}]

    def crds(self):
        if self.crd_items:
            return self.crd_items
        out = []
        for plural, group, versions, kind, cluster, _, _, columns in self.resources:
            marks = HELM_MARKS if group == "cert-manager.io" else V1_MARKS if group == "kube-green.com" else {}
            out.append({
                "metadata": {"name": f"{plural}.{group}", "resourceVersion": "1", "creationTimestamp": self.stamp(30 * DAY), **marks},
                "spec": {"group": group, "scope": "Cluster" if cluster else "Namespaced", "names": {"plural": plural, "kind": kind},
                         "versions": [{"name": v, "served": True, "storage": v == versions[0], "schema": {"openAPIV3Schema": self.schema},
                                       "additionalPrinterColumns": columns + [AGE]} for v in versions]},
            })
        self.crd_items = out
        return out

    def secrets(self):
        out = [{"metadata": self.meta("tienda", "clave-de-pagos", DAY), "type": "Opaque", "data": {"clave": FORBIDDEN}}]
        for ns, name, last, status, age in [] if self.empty else RELEASES:
            for n in range(max(1, last - 9), last + 1):  # Helm guarda las diez últimas
                word, when = (status, age) if n == last else ("superseded", age + (last - n) * DAY)
                stamp = self.stamp(when)
                labels = {"owner": "helm", "name": name, "version": str(n), "status": word, "modifiedAt": str(seconds(stamp))}
                out.append({"metadata": self.meta(ns, f"sh.helm.release.v1.{name}.v{n}", when, labels=labels),
                            "type": "helm.sh/release.v1", "data": {"release": FORBIDDEN}})
        return out

    def objects(self, group, plural, ns):
        for r in self.resources:
            if r[0] == plural and group.split("/")[1] == r[1]:
                return [self.one(r, i) for i in range(r[5]) if ns in (None, r[6])]
        return []

    def one(self, r, i):
        """Un objeto con todo lo que pide alguna columna."""
        name = {"kafkas": "pedidos", "prometheuses": ["principal", "largo-plazo"][i % 2]}.get(r[0], f"{r[3].lower()}-{i + 1}")
        bad = r[0] == "kafkas"
        when = (i + 1) * DAY
        meta = {"name": name, "creationTimestamp": self.stamp(when), **({"namespace": r[6]} if r[6] else {})}
        ready = {"type": "Ready", "status": "False" if bad else "True"}
        return {"apiVersion": f"{r[1]}/{r[2][0]}", "kind": r[3], "metadata": meta,
                "spec": {"partitions": 3 * (i % 4 + 1), "replicas": 2, "secretName": f"{name}-tls", "weekdays": "1-5",
                         "template": {"spec": {"nodeClassRef": {"name": "general"}}}},
                "status": {"conditions": [{"type": "Reconciling", "status": "False"}, ready], "instances": 3, "readyInstances": 3,
                           "phase": "Cluster in healthy state", "currentPrimary": f"{name}-1", "notAfter": self.stamp(-(60 + i) * DAY),
                           "sync": {"status": "OutOfSync" if i == 3 else "Synced", "revision": "4f1c2a9"},
                           "health": {"status": "Degraded" if i == 5 else "Healthy"}}}

    def workloads(self, resource, ns):
        """Lo que ha creado Argo CD para su ArgoCD, que está en el mismo namespace."""
        if self.empty or resource != "deployments" or ns not in (None, "argocd"):
            return []
        labels = {"app": "argocd-server"}
        owner = {"apiVersion": "argoproj.io/v1beta1", "kind": "ArgoCD", "name": "argocd-1", "controller": True}
        return [{"metadata": self.meta("argocd", "argocd-server", 30 * DAY, generation=1, ownerReferences=[owner]),
                 "spec": {"replicas": 1, "selector": {"matchLabels": labels},
                          "template": {"metadata": {"labels": labels}, "spec": {"containers": [{"name": "app", "image": "argocd:2.14.3"}]}}},
                 "status": {"observedGeneration": 1, "replicas": 1, "updatedReplicas": 1, "readyReplicas": 1,
                            "conditions": [{"type": "Progressing", "status": "True", "reason": "NewReplicaSetAvailable"}]}}]

    def services(self, ns):
        return [] if self.empty else [{"metadata": self.meta(n, name, 30 * DAY), "spec": {"selector": {"app": app}, "ports": [{"port": 443}]}}
                                      for n, name, app, _ in DOORS if ns in (None, n)]

    def ingresses(self, ns):
        return [] if self.empty else [
            {"metadata": self.meta(n, name, 30 * DAY),
             "spec": {"tls": [{"hosts": [host]}],
                      "rules": [{"host": host, "http": {"paths": [{"path": "/", "pathType": "Prefix", "backend": {"service": {"name": name}}}]}}]}}
            for n, name, _, host in DOORS if ns in (None, n)]


COLUMNS = ("name", "version", "status", "modifiedAt")


def table(secrets, with_namespace):
    """Las líneas de `kubectl get secrets -L ... --no-headers`: columnas separadas con espacios, y en blanco lo que falta."""
    rows = [([i["metadata"]["namespace"]] if with_namespace else []) +
            [i["metadata"]["name"], i["type"], str(len(i["data"])), "3d"] + [i["metadata"]["labels"].get(c, "") for c in COLUMNS]
            for i in secrets]
    widths = [max(len(r[c]) for r in rows) for c in range(len(rows[0]))] if rows else []
    return ["".join(cell.ljust(w + 3) for cell, w in zip(r[:-1], widths)) + r[-1] for r in rows]


def api_table(secrets):
    """Lo mismo como lo da la API, que es como lo pide el `kubectl` de verdad: sin el contenido."""
    return {"kind": "Table", "apiVersion": "meta.k8s.io/v1", "metadata": {},
            "columnDefinitions": [{"name": n, "type": t, "format": "", "description": "", "priority": 0}
                                  for n, t in (("Name", "string"), ("Type", "string"), ("Data", "string"), ("Age", "string"))],
            "rows": [{"cells": [i["metadata"]["name"], i["type"], str(len(i["data"])), "3d"],
                      "object": {"kind": "PartialObjectMetadata", "apiVersion": "meta.k8s.io/v1", "metadata": i["metadata"]}} for i in secrets]}


def seconds(stamp):
    return calendar.timegm(time.strptime(stamp, "%Y-%m-%dT%H:%M:%SZ"))
