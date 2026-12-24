#!/usr/bin/env python3
"""Clúster inventado para probar Venule: la parte de la API de Kubernetes que usa, con
datos siempre iguales y fechas relativas a ahora. Solo escucha en 127.0.0.1 o en un socket Unix, y
solo admite GET.

Arranca con la misma línea que `kubectl proxy`: "Starting to serve on 127.0.0.1:PUERTO", o la ruta
del socket.
"""
import argparse
import base64
import json
import os
import re
import socket
import ssl
import sys
import threading
import time
from collections import namedtuple
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlsplit

sys.dont_write_bytecode = True  # nada de restos dentro del repositorio
import fake_observe as observe  # noqa: E402
import fake_operators  # noqa: E402
from fake_logs import LogServer  # noqa: E402

MINUTE = 60
HOUR = 3600
DAY = 24 * HOUR
NAMESPACES = ["tienda", "datos", "plataforma", "monitorizacion", "interno"]
WAITING = {
    "CrashLoopBackOff": "back-off 5m0s restarting failed container=app",
    "ImagePullBackOff": "Back-off pulling image",
    "ContainerCreating": None,
    "OOMKilled": "back-off 5m0s restarting failed container=app",
}
RESTARTS = {"CrashLoopBackOff": 58, "OOMKilled": 3}
# Hace cuánto fue el último.
RESTARTED = {"CrashLoopBackOff": 40, "OOMKilled": 25 * MINUTE}

# `problems` son los motivos de los pods que no están listos.
Workload = namedtuple("Workload", "kind ns name image pods problems state age")
# `owner` es el tipo y el nombre de su dueño, y `hash`, el del ReplicaSet si es de un Deployment.
# `restarted`: su contenedor se ha reiniciado una vez, hace poco.
Pod = namedtuple("Pod", "ns name app image problem age node owner hash restarted", defaults=(None, None, False))
Job = namedtuple("Job", "ns name cron ended seconds failed")
Cron = namedtuple("Cron", "ns name schedule every offset suspended failed zone")
Hpa = namedtuple("Hpa", "ns name low high now cpu target")
Node = namedtuple("Node", "name control cpu memory")

# Los nombres y los números son los del prototipo.
SPECIAL = [
    Workload("Deployment", "tienda", "pagos-api", "pagos:2.4.1", 3,
             ["CrashLoopBackOff", "ImagePullBackOff"], "broken", 4.7 * HOUR),
    Workload("Deployment", "tienda", "catalogo", "catalogo:1.9.0", 12, ["OOMKilled", "OOMKilled"], "broken", 3 * HOUR),
    Workload("StatefulSet", "datos", "redis", "redis:7.4", 3, ["OOMKilled"], "broken", 26 * HOUR),
    Workload("Deployment", "tienda", "web", "web:8.0.0", 4, ["ContainerCreating"], "rolling", 70),
    Workload("Deployment", "plataforma", "puerta", "puerta:5.2.0", 3, ["ContainerCreating"], "rolling", 45),
    Workload("Deployment", "tienda", "carrito", "carrito:3.2.0", 4, [], "healthy", 2 * DAY),
    Workload("Deployment", "tienda", "buscador", "buscador:4.0.7", 6, [], "healthy", 9 * HOUR),
    Workload("Deployment", "tienda", "ofertas", "ofertas:1.0.3", 2, [], "healthy", 9 * DAY),
    Workload("StatefulSet", "datos", "postgres", "postgres:17.2", 2, [], "healthy", 30 * DAY),
    Workload("StatefulSet", "datos", "kafka", "kafka:4.1", 3, [], "healthy", 12 * DAY),
    Workload("Deployment", "datos", "etl", "etl:0.18.2", 2, [], "healthy", 6 * HOUR),
    Workload("Deployment", "plataforma", "login", "login:1.9.4", 3, [], "healthy", 3 * DAY),
    Workload("Deployment", "plataforma", "correo", "correo:2.1.0", 2, [], "healthy", 20 * DAY),
    Workload("Deployment", "plataforma", "imagenes", "imagenes:6.3.1", 5, [], "healthy", 14 * HOUR),
    Workload("Deployment", "plataforma", "sesiones", "sesiones:3.3.0", 3, [], "healthy", 5 * DAY),
    Workload("StatefulSet", "monitorizacion", "prometheus", "prometheus:3.1", 2, [], "healthy", 40 * DAY),
    Workload("Deployment", "monitorizacion", "grafana", "grafana:12.0", 1, [], "healthy", 40 * DAY),
    Workload("DaemonSet", "monitorizacion", "agente", "agente:1.27", 6, [], "healthy", 15 * DAY),
    Workload("Deployment", "interno", "informes", "informes:0.9.9", 2, [], "healthy", 11 * DAY),
    Workload("DaemonSet", "interno", "registro", "fluent-bit:4.0", 6, [], "healthy", 60 * DAY),
]
# El tipo de los que se inventan de más, por turnos.
KINDS = ["Deployment"] * 7 + ["StatefulSet"] * 2 + ["DaemonSet"]

# `cron` es el CronJob que lo creó; `ended`, hace cuánto acabó, y `failed`, cuántos pods le fallaron.
JOBS = [
    Job("datos", "copia-29411", "copia", 5 * HOUR, 252, 0),
    Job("interno", "informe-mensual", "informe-mensual", 22 * HOUR, 38, 0),
    Job("tienda", "migracion-0418", None, 2 * DAY, 65, 3),
    *[Job("plataforma", f"limpieza-{903 - i}", "limpieza", 12 * MINUTE + i * 30 * MINUTE, 20, 0) for i in range(3)],
    *[Job("tienda", f"facturas-{512 - i}", "facturas", 22 * MINUTE + i * HOUR, 40, 1 if i < 2 else 0) for i in range(4)],
    *[Job("tienda", f"sitemap-{256 - i}", "sitemap", 50 * MINUTE + i * 2 * HOUR, 15, 1 if i == 2 else 0)
      for i in range(3)],
]
# Toca cada `every` segundos desde las 0:00 UTC más `offset`; `failed`, cuántas veces seguidas ha fallado.
# De los que no dicen su zona no se puede saber la próxima vez.
CRONS = [
    Cron("datos", "copia", "0 3 * * *", DAY, 3 * HOUR, False, 0, "Etc/UTC"),
    Cron("plataforma", "limpieza", "*/30 * * * *", 30 * MINUTE, 0, False, 0, None),
    Cron("interno", "informe-mensual", "0 7 1 * *", None, 7 * HOUR, False, 0, "Etc/UTC"),
    Cron("tienda", "cierre-caja", "0 0 * * *", DAY, 0, True, 0, None),
    Cron("tienda", "facturas", "0 * * * *", HOUR, 0, False, 2, "Etc/UTC"),
    Cron("tienda", "sitemap", "0 */2 * * *", 2 * HOUR, 0, False, 0, "Etc/UTC"),
]
HPAS = [
    Hpa("tienda", "catalogo", 4, 12, 12, 84, 70),
    Hpa("tienda", "web", 3, 8, 4, 41, 60),
    Hpa("plataforma", "imagenes", 2, 10, 5, 58, 60),
]
# Pods que no son de una carga: uno suelto y los de dos Jobs. Salen al final.
LOOSE = [
    Pod("tienda", "depurar", "depurar", "busybox:1.37", None, 3 * HOUR, "nodo-2"),
    Pod("datos", "copia-29411-x7k2p", "copia", "copia:2.0", "Completed", 5 * HOUR, "nodo-3", ("Job", "copia-29411")),
    Pod("tienda", "migracion-0418-q9wzl", "migracion", "migracion:0418", "Error", 2 * DAY, "nodo-6",
        ("Job", "migracion-0418")),
]
# CPU y memoria en uso, en tanto por ciento.
NODES = [Node("nodo-1", True, 31, 48), Node("nodo-2", False, 44, 61), Node("nodo-3", False, 52, 57),
         Node("nodo-4", False, 38, 66), Node("nodo-5", False, 71, 93), Node("nodo-6", False, 29, 40)]
NODE_CPU = 7800  # milésimas de núcleo
NODE_MEMORY = 32_000_000  # KiB


def make_workloads(count, pod_total):
    """Las fijas y, hasta `count`, otras sanas con alguna rota o subiendo."""
    workloads = SPECIAL[:count]
    fillers = count - len(workloads)
    spare = max(pod_total - sum(w.pods for w in workloads), 0)
    for i in range(fillers):
        pods = spare // fillers + (1 if i < spare % fillers else 0)
        problems, state = [], "healthy"
        if pods and i % 15 == 4:
            problems, state = [["CrashLoopBackOff", "ImagePullBackOff"][i // 15 % 2]], "broken"
        elif pods and i % 15 == 11:
            problems, state = ["ContainerCreating"], "rolling"
        age = 30 if state == "rolling" else (i % 40 + 1) * 5 * HOUR
        workloads.append(Workload(KINDS[i % len(KINDS)], NAMESPACES[i % len(NAMESPACES)], f"servicio-{i:03d}",
                                  f"servicio-{i:03d}:1.{i % 10}.0", pods, problems, state, age))
    return workloads


def tail(n):
    """Cinco letras como las que Kubernetes pone al final del nombre de un pod, distintas para cada número."""
    letters, n = "bcdfghjklmnpqrstvwxz2456789", (n + 1) * 7368787 % 27**5
    return "".join(letters[n // 27**i % 27] for i in range(5))


def make_pods(workloads):
    """Los pods de cada namespace. Los que tienen un problema van los primeros."""
    by_ns = {}
    for n, w in enumerate(workloads):
        for i in range(w.pods):
            problem = w.problems[i] if i < len(w.problems) else None
            code = f"{n * 7919 % 0xFFFFF:05x}"
            name = f"{w.name}-{i}" if w.kind == "StatefulSet" else f"{w.name}-{code}-{tail(n * 1000 + i)}"
            owner = ("ReplicaSet", f"{w.name}-{code}") if w.kind == "Deployment" else (w.kind, w.name)
            node = i % 6 if w.kind == "DaemonSet" else 4 if problem else (i * 3 + len(w.name)) % 6
            by_ns.setdefault(w.ns, []).append(Pod(w.ns, name, w.name, w.image, problem, w.age, NODES[node].name,
                                               owner, code if w.kind == "Deployment" else None))
    for p in LOOSE:
        by_ns.setdefault(p.ns, []).append(p)
    return by_ns


def stamp(age):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - age))


def meta(ns, name, age, **more):
    return {"namespace": ns, "name": name, "creationTimestamp": stamp(age), **more}


def with_uid(kind, item):
    """El mismo objeto con el `uid` que dicen de él sus eventos y lo que es suyo."""
    item["metadata"]["uid"] = observe.uid(kind, item["metadata"]["namespace"], item["metadata"]["name"])
    return item


def workload_json(w):
    item = {
        "metadata": meta(w.ns, w.name, w.age + 30 * DAY, generation=2, managedFields=[
            {"manager": "helm", "operation": "Update", "time": stamp(w.age)},
            {"manager": "kube-controller-manager", "operation": "Update", "subresource": "status",
             "time": stamp(min(w.age, 38 * MINUTE))}]),
        "spec": {
            "selector": {"matchLabels": {"app": w.name}},
            "template": observe.asked_template(w),
        },
    }
    ready = w.pods - len(w.problems)
    if w.kind == "DaemonSet":
        item["status"] = {"observedGeneration": 2, "desiredNumberScheduled": w.pods, "currentNumberScheduled": w.pods,
                          "numberMisscheduled": 0, "updatedNumberScheduled": w.pods, "numberReady": ready}
        return item
    item["spec"]["replicas"] = w.pods
    if w.kind == "StatefulSet":
        item["spec"]["serviceName"] = w.name
    item["status"] = {"observedGeneration": 2, "replicas": w.pods, "updatedReplicas": w.pods, "readyReplicas": ready}
    if w.kind == "StatefulSet":
        item["status"].update(currentRevision=f"{w.name}-r7", updateRevision=f"{w.name}-r7", currentReplicas=w.pods)
    else:
        reason = "ReplicaSetUpdated" if w.state == "rolling" else "NewReplicaSetAvailable"
        item["status"]["conditions"] = [{"type": "Progressing", "status": "True", "reason": reason,
                                         "lastUpdateTime": stamp(w.age)}]
    return item


def without_quota(d, item):
    """El mismo Deployment, pero la cuota no deja crear ninguno de sus pods."""
    item["status"]["readyReplicas"] = 0
    item["status"]["conditions"].append({
        "type": "ReplicaFailure", "status": "True", "reason": "FailedCreate",
        "message": f'pods "{d.name}-7d4b9c8f6d-x2k9p" is forbidden: exceeded quota: cuota-{d.ns}, '
                   "requested: limits.memory=2Gi,pods=1, used: limits.memory=63Gi,pods=40, "
                   "limited: limits.memory=64Gi,pods=40"})
    return item


# Contenedores además del principal: uno que acompaña y uno que solo arranca.
SIDECAR = {"login", "sesiones"}
STARTER = {"pagos-api"}


def containers_of(p):
    return ["app"] + (["malla"] if p.app in SIDECAR else []) + (["migrar"] if p.app in STARTER else [])


def pod_json(p):
    container = {"name": "app", "restartCount": 1 if p.restarted else RESTARTS.get(p.problem, 0)}
    if p.problem in ("Completed", "Error"):
        phase = "Succeeded" if p.problem == "Completed" else "Failed"
        ended = {"reason": p.problem, "exitCode": 0 if p.problem == "Completed" else 1, "finishedAt": stamp(p.age - 60)}
        container.update(ready=False, state={"terminated": ended})
    elif p.problem is None:
        phase = "Running"
        container.update(ready=True, state={"running": {"startedAt": stamp(p.age)}})
    else:
        phase = "Running" if p.problem in RESTARTS else "Pending"
        waiting = {"reason": "CrashLoopBackOff" if p.problem == "OOMKilled" else p.problem}
        if WAITING[p.problem]:
            waiting["message"] = WAITING[p.problem]
        container.update(ready=False, state={"waiting": waiting})
        if p.problem in RESTARTS:
            why = {"reason": "OOMKilled", "exitCode": 137} if p.problem == "OOMKilled" else {"reason": "Error", "exitCode": 1}
            container["lastState"] = {"terminated": {**why, "finishedAt": stamp(RESTARTED[p.problem])}}
    owner = {"ownerReferences": [{"kind": p.owner[0], "name": p.owner[1], "controller": True}]} if p.owner else {}
    if p.restarted:
        container["lastState"] = {"terminated": {"reason": "Error", "exitCode": 1, "finishedAt": stamp(5)}}
    labels = {"app": p.app, **({"pod-template-hash": p.hash} if p.hash else {})}
    starters, started = [], []
    if p.app in SIDECAR:
        starters.append({"name": "malla", "image": "malla:1.24", "restartPolicy": "Always"})
        started.append({"name": "malla", "ready": True, "restartCount": 0, "state": {"running": {"startedAt": stamp(p.age)}}})
    if p.app in STARTER:
        starters.append({"name": "migrar", "image": p.image})
        ended = {"reason": "Completed", "exitCode": 0, "finishedAt": stamp(p.age)}
        started.append({"name": "migrar", "ready": True, "restartCount": 0, "state": {"terminated": ended}})
    # Los de Job no dicen condiciones aquí: ninguna pantalla las enseña.
    lost = stamp(RESTARTED.get(p.problem, p.age))
    ready = "True" if p.problem is None else "False"
    why = {} if p.problem is None else {"reason": "ContainersNotReady", "message": "containers with unready status: [app]"}
    conditions = [{"type": "PodScheduled", "status": "True", "lastTransitionTime": stamp(p.age)},
                  {"type": "Initialized", "status": "True", "lastTransitionTime": stamp(p.age)},
                  {"type": "ContainersReady", "status": ready, "lastTransitionTime": lost, **why},
                  {"type": "Ready", "status": ready, "lastTransitionTime": lost, **why}]
    return {
        "metadata": meta(p.ns, p.name, p.age, labels=labels, **owner),
        "spec": {"nodeName": p.node, "containers": [{"name": "app", "image": p.image, "resources": {
            "requests": {"cpu": "100m", "memory": "256Mi"}, "limits": {"memory": "512Mi"}}}], "initContainers": starters},
        "status": {"phase": phase, "containerStatuses": [container], "initContainerStatuses": started,
                   "conditions": conditions},
    }


def job_template(name):
    return {"template": {"spec": {"containers": [{"name": "app", "image": f"registry.example.com/tareas/{name}:1.4"}]}}}


def job_json(j):
    ended = stamp(j.ended)
    status = {"startTime": stamp(j.ended + j.seconds)}
    if j.failed:
        status.update(failed=j.failed, conditions=[{
            "type": "Failed", "status": "True", "reason": "BackoffLimitExceeded",
            "message": "Job has reached the specified backoff limit", "lastTransitionTime": ended}])
    else:
        status.update(succeeded=1, completionTime=ended,
                      conditions=[{"type": "Complete", "status": "True", "lastTransitionTime": ended}])
    owner = {"ownerReferences": [{"kind": "CronJob", "name": j.cron, "controller": True}]} if j.cron else {}
    return {"metadata": meta(j.ns, j.name, j.ended + j.seconds, **owner),
            "spec": {"completions": 1, "parallelism": 1, **job_template(j.cron or j.name)}, "status": status}


def cron_json(c):
    now = time.time()
    if c.every:
        last = (now - c.offset) // c.every * c.every + c.offset
    else:  # el día 1 de cada mes
        today = time.gmtime(now - c.offset)
        last = (now - c.offset) // DAY * DAY - (today.tm_mday - 1) * DAY + c.offset
    last_ok = last - c.failed * (c.every or DAY) + min(20, now - last)
    return {"metadata": meta(c.ns, c.name, 90 * DAY),
            "spec": {"schedule": c.schedule, "suspend": c.suspended, "jobTemplate": {"spec": job_template(c.name)},
                     **({"timeZone": c.zone} if c.zone else {})},
            "status": {"lastScheduleTime": stamp(now - last), "lastSuccessfulTime": stamp(now - last_ok)}}


def hpa_json(h):
    def metric(kind, use):
        return {"type": "Resource", "resource": {"name": "cpu", kind: use}}
    return {
        "metadata": meta(h.ns, h.name, 60 * DAY),
        "spec": {"scaleTargetRef": {"apiVersion": "apps/v1", "kind": "Deployment", "name": h.name},
                 "minReplicas": h.low, "maxReplicas": h.high,
                 "metrics": [metric("target", {"type": "Utilization", "averageUtilization": h.target})]},
        "status": {"currentReplicas": h.now, "desiredReplicas": h.now,
                   "currentMetrics": [metric("current", {"averageUtilization": h.cpu, "averageValue": "120m"})],
                   "conditions": [{"type": "AbleToScale", "status": "True"}, {"type": "ScalingActive", "status": "True"}]},
    }


def node_json(n):
    role = {"node-role.kubernetes.io/control-plane": ""} if n.control else {}
    size = {"cpu": f"{NODE_CPU}m", "memory": f"{NODE_MEMORY}Ki", "pods": "110"}
    return {
        "metadata": {"name": n.name, "creationTimestamp": stamp(90 * DAY),
                     "labels": {"kubernetes.io/hostname": n.name, **role}},
        "spec": {},
        "status": {"capacity": {**size, "cpu": "8"}, "allocatable": size,
                   "conditions": [{"type": "MemoryPressure", "status": "False"},
                                  {"type": "Ready", "status": "True", "reason": "KubeletReady"}]},
    }


def usage_json(n):
    return {"metadata": {"name": n.name}, "timestamp": stamp(10), "window": "20s",
            "usage": {"cpu": f"{NODE_CPU * n.cpu * 10_000}n", "memory": f"{NODE_MEMORY * n.memory // 100}Ki"}}


def service_name(d):
    return "pagos" if d.name == "pagos-api" else d.name


def service_json(d):
    """El de un StatefulSet es headless, y el de `ofertas` lleva una letra de menos: no elige ningún pod."""
    app = "oferta" if d.name == "ofertas" else d.name
    return {"metadata": meta(d.ns, service_name(d), d.age + 30 * DAY),
            "spec": {"type": "ClusterIP", "clusterIP": "None" if d.kind == "StatefulSet" else "10.96.0.10",
                     "selector": {"app": app}, "ports": [{"port": 80, "targetPort": 8080, "protocol": "TCP"}]}}


def ingress_json(ns, name, host, services):
    paths = [{"path": f"/{s}", "pathType": "Prefix", "backend": {"service": {"name": s, "port": {"number": 80}}}}
             for s in services]
    return {"metadata": meta(ns, name, 60 * DAY), "spec": {"rules": [{"host": host, "http": {"paths": paths}}]}}


def matches(selector, labels):
    """`labelSelector`: a=b, a==b, a!=b, a, !a, a in (x,y), a notin (x,y), unidos con comas."""
    for term in re.findall(r"(?:[^,(]|\([^)]*\))+", selector):
        term = term.strip()
        sets = re.fullmatch(r"(\S+)\s+(in|notin)\s+\((.*)\)", term)
        if sets:
            key, op, values = sets.groups()
            ok = (labels.get(key) in [v.strip() for v in values.split(",")]) == (op == "in")
        elif "!=" in term:
            key, value = term.split("!=")
            ok = labels.get(key) != value
        elif "=" in term:
            key, value = re.split("==?", term)
            ok = labels.get(key) == value
        elif term.startswith("!"):
            ok = term[1:] not in labels
        else:
            ok = term in labels
        if not ok:
            return False
    return True


class Cluster:
    def __init__(self, workloads, pods, full=None, no_operators=False, crds=0, shake=None, logs=None, events=0):
        self.workloads = make_workloads(workloads, pods)
        self.full = full
        self.events = events
        self.operators = fake_operators.Operators(meta, stamp, empty=no_operators, crds=crds)
        self.pods = {ns: [p for p in pods if p.app != full] for ns, pods in make_pods(self.workloads).items()}
        self.shake, self.logs, self.start = shake, logs, time.time()

    def pods_now(self, ns):
        """Los pods de un namespace. Con `--shake S`, a los S segundos se reinicia el contenedor del primero de
        `carrito`, y a los 2S otro nuevo ocupa el sitio del segundo."""
        pods = self.pods.get(ns, [])
        if not self.shake or ns != "tienda":
            return pods
        out = []
        first, second = [p.name for p in pods if p.app == "carrito"][:2]
        for p in pods:
            if p.name == first:
                self.logs.until[p.name, "app"] = self.start + self.shake
                if time.time() > self.start + self.shake:
                    p = p._replace(restarted=True)
                    del self.logs.until[p.name, "app"]
                    self.logs.born[p.name, "app"] = self.start + self.shake + 1
            if p.name == second:
                self.logs.until[p.name, "app"] = self.start + 2 * self.shake
                if time.time() > self.start + 2 * self.shake:
                    p = p._replace(name=p.name.rsplit("-", 1)[0] + "-nu3v0", age=time.time() - self.start - 2 * self.shake)
                    self.logs.born[p.name, "app"] = self.start + 2 * self.shake
            out.append(p)
        return out

    def select(self, resource, ns, query):
        """Los elementos de una lista y la función que pasa cada uno a JSON."""
        here = [w for w in self.workloads if ns in (None, w.ns)]
        pods = self.pods_now(ns) if ns else [p for name in self.pods for p in self.pods_now(name)]
        if resource in WORKLOADS:
            only = query.get("fieldSelector", "").removeprefix("metadata.name=")
            found = [with_uid(w.kind, without_quota(w, workload_json(w)) if w.name == self.full else workload_json(w))
                     for w in here if w.kind == WORKLOADS[resource]]
            return [w for w in found + self.operators.workloads(resource, ns) if only in ("", w["metadata"]["name"])], lambda w: w
        if resource in ("replicasets", "controllerrevisions"):
            sets = resource == "replicasets"
            make = observe.replicasets if sets else observe.controller_revisions
            chosen = [w for w in here if (w.kind == "Deployment") == sets and matches(query.get("labelSelector", ""), {"app": w.name})]
            return [v for w in chosen for v in make(w, stamp)], lambda v: v
        if resource in FIXED:
            items, to_json = FIXED[resource]
            return [i for i in items if ns in (None, i.ns)], to_json
        if resource in ("nodes", "metrics"):
            return NODES, node_json if resource == "nodes" else usage_json
        if resource == "pods":
            selector = query.get("labelSelector", "")
            name = query.get("fieldSelector", "").removeprefix("metadata.name=")
            return ([p for p in pods if matches(selector, {"app": p.app}) and name in ("", p.name)],
                    lambda p: with_uid("Pod", pod_json(p)))
        if resource in fake_operators.LISTS:
            return self.operators.select(resource, ns, query), lambda x: x
        if resource == "events":
            fields = dict(t.split("=", 1) for t in query.get("fieldSelector", "").split(",") if t)
            if fields.get("involvedObject.kind", "Pod") != "Pod":
                return [], None
            name = fields.get("involvedObject.name")
            found = [e for p in pods if name in (None, p.name) for e in observe.pod_events(p, stamp)]
            if not fields:
                found += [e for e in observe.other_events(self.workloads, stamp) + observe.extra_events(self.events, stamp)
                          if ns in (None, e["metadata"]["namespace"])]
            return found, lambda e: e
        if resource == "services":
            items = [service_json(w) for w in here if w.kind != "DaemonSet"] + self.operators.services(ns)
            if ns in (None, "tienda"):
                items.append({"metadata": meta("tienda", "externo", 60 * DAY), "spec": {"ports": [{"port": 443}]}})
            return items, lambda s: s
        items = [ingress_json(w.ns, w.name, f"{w.name}.example.com", [w.name])
                 for w in here if w.name.startswith("servicio-") and int(w.name[-3:]) % 3 == 0]
        for name, host, names in INGRESSES:
            behind = [w for w in here if w.name in names]
            if behind:
                items.insert(0, ingress_json(behind[0].ns, name, host, [service_name(w) for w in behind]))
        return items + self.operators.ingresses(ns), lambda i: i


WORKLOADS = {"deployments": "Deployment", "statefulsets": "StatefulSet", "daemonsets": "DaemonSet"}
FIXED = {"jobs": (JOBS, job_json), "cronjobs": (CRONS, cron_json), "horizontalpodautoscalers": (HPAS, hpa_json)}
INGRESSES = [("tienda", "tienda.com", ("pagos-api", "catalogo", "web")), ("login", "login.tienda.com", ("login",)),
             ("api", "api.tienda.com", ("informes",))]
# Qué listas hay en cada grupo de la API. `metrics` es el uso de los nodos, que da metrics-server.
RESOURCES = {
    ("api/v1", "pods"), ("api/v1", "services"), ("api/v1", "events"), ("api/v1", "nodes"),
    ("apis/apps/v1", "deployments"), ("apis/apps/v1", "statefulsets"), ("apis/apps/v1", "daemonsets"),
    ("apis/apps/v1", "replicasets"), ("apis/apps/v1", "controllerrevisions"),
    ("apis/batch/v1", "jobs"), ("apis/batch/v1", "cronjobs"),
    ("apis/autoscaling/v2", "horizontalpodautoscalers"),
    ("apis/networking.k8s.io/v1", "ingresses"),
    ("apis/metrics.k8s.io/v1beta1", "nodes"),
}
# `log` es el de los pods.
NAMES = sorted({name for _, name in RESOURCES} | {"metrics", "log"} | set(fake_operators.LISTS))
ROUTE = re.compile(r"/(?P<group>api/v1|apis/[^/]+/[^/]+)/(?:namespaces/(?P<ns>[^/]+)/)?(?P<name>[a-z0-9-]+)")
LOG_ROUTE = re.compile(r"/api/v1/namespaces/(?P<ns>[^/]+)/pods/(?P<name>[^/]+)/log")

DISCOVERY = {
    "/api": {"kind": "APIVersions", "versions": ["v1"]},
    "/apis": {"kind": "APIGroupList", "apiVersion": "v1", "groups": []},
    "/api/v1": {"kind": "APIResourceList", "groupVersion": "v1", "resources": [
        {"name": "secrets", "singularName": "secret", "namespaced": True, "kind": "Secret", "verbs": ["get", "list"]}]},
}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    disable_nagle_algorithm = True

    def handle_any(self):
        server = self.server
        if server.log:
            with server.lock:
                # De los Secrets se anota también cómo se piden.
                how = f" {self.headers.get('Accept', '')}" if "/secrets" in self.path else ""
                server.log.write(f"{self.command} {self.path}{how}\n")
                server.log.flush()
        time.sleep(server.options.delay)
        if self.command != "GET":
            self.close_connection = True  # el cuerpo se queda sin leer
            return self.fail(405, "MethodNotAllowed")
        if time.monotonic() > server.session_end:
            return self.fail(401, "Unauthorized")
        url = urlsplit(self.path)
        if not url.path.startswith(server.options.prefix):
            return self.fail(404, "NotFound")
        url = url._replace(path=url.path[len(server.options.prefix):])
        # Lo que pregunta `kubectl get` antes de pedir los Secrets.
        if url.path in DISCOVERY:
            return self.reply(200, DISCOVERY[url.path])
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        log = LOG_ROUTE.fullmatch(url.path)
        if log:
            return self.pod_log(log["ns"], log["name"], query)
        route = ROUTE.fullmatch(url.path)
        known = route and ((route["group"], route["name"]) in RESOURCES or server.cluster.operators.serves(route["group"], route["name"]))
        if not known:
            return self.fail(404, "NotFound")
        ns = route["ns"]
        operators = server.cluster.operators
        resource = "metrics" if "metrics" in route["group"] else "objects" if operators.owns(route["group"], route["name"]) else route["name"]
        if ns and resource in ("nodes", "metrics") or resource == "metrics" and server.options.no_metrics:
            return self.fail(404, "NotFound")
        only = server.options.only_namespace
        if resource in server.options.down:
            return self.fail(503, "ServiceUnavailable")
        if resource in server.options.forbid or only not in (None, ns):
            return self.fail(403, "Forbidden")
        if resource == "objects":
            items, to_json = operators.objects(route["group"], route["name"], ns), lambda x: x
        else:
            items, to_json = server.cluster.select(resource, unquote(ns) if ns else None, query)

        start = 0
        if "continue" in query:
            with server.lock:
                expired, server.expire = server.expire, False
            if expired:
                return self.fail(410, "Expired")
            try:
                start = int(base64.b64decode(query["continue"]))
            except ValueError:
                return self.fail(400, "BadRequest")
        limit = int(query.get("limit", 0)) or len(items)
        info = {"resourceVersion": "1"}
        if start + limit < len(items):
            info["continue"] = base64.b64encode(b"%d" % (start + limit)).decode()
            info["remainingItemCount"] = len(items) - start - limit
        found = [to_json(i) for i in items[start:start + limit]]
        accept = self.headers.get("Accept", "")
        if "as=PartialObjectMetadataList" in accept:
            # Como la API de verdad: sin la versión de `meta.k8s.io` no sabe qué se le pide.
            if "g=meta.k8s.io" not in accept or "v=v1" not in accept:
                return self.fail(406, "NotAcceptable")
            found = [{"kind": "PartialObjectMetadata", "metadata": i["metadata"]} for i in found]
        if resource == "secrets" and "as=Table" in accept:
            return self.reply(200, fake_operators.api_table(items))
        self.reply(200, {"kind": "List", "metadata": info, "items": found})

    def pod_log(self, ns, name, query):
        server = self.server
        if "log" in server.options.forbid or server.options.only_namespace not in (None, ns):
            return self.fail(403, "Forbidden", f'pods "{name}" is forbidden: User "u" cannot get resource "pods/log"')
        found = [p for p in server.cluster.pods_now(ns) if p.name == name]
        if not found:
            return self.fail(404, "NotFound", f'pods "{name}" not found')
        refused = server.logs.refusal(found[0], containers_of(found[0]), query)
        if refused:
            return self.fail(refused[0], "BadRequest", refused[1])
        server.logs.serve(self, found[0], containers_of(found[0]), query)

    do_GET = do_HEAD = do_POST = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = handle_any

    def fail(self, code, reason, message=""):
        self.reply(code, {"kind": "Status", "status": "Failure", "message": message, "reason": reason, "code": code})

    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def log_message(self, *_):
        pass


class Server(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 64

    def handle_error(self, *_):
        pass  # el cliente ha cortado


class UnixHandler(Handler):
    disable_nagle_algorithm = False  # es una opción de TCP


class UnixServer(Server):
    address_family = socket.AF_UNIX

    def server_bind(self):
        before = os.umask(0o077)  # como kubectl
        try:
            self.socket.bind(self.server_address)
        finally:
            os.umask(before)
        self.server_name, self.server_port = "localhost", 0


def print_helm_table(options):
    """Lo que imprime `kubectl get secrets` con esas opciones, o por qué no puede."""
    ns = options.helm_table
    if options.log:
        with open(options.log, "a", encoding="utf-8") as log:
            log.write(f"KUBECTL tabla de Helm en {ns or 'todos'}\n")
    time.sleep(options.delay)
    if "secrets" in options.forbid or options.only_namespace not in (None, ns):
        where = f'in the namespace "{ns}"' if ns else "at the cluster scope"
        sys.exit(f'Error from server (Forbidden): secrets is forbidden: User "u" cannot list resource "secrets" in API group "" {where}')
    operators = fake_operators.Operators(meta, stamp, empty=options.no_operators)
    secrets = operators.select("secrets", ns or None, {"labelSelector": "owner=helm"})
    if not secrets:
        print("No resources found", file=sys.stderr)
    for cells in fake_operators.table(secrets, not ns):
        print(cells)
    return None


def main():
    parser = argparse.ArgumentParser(description="Clúster inventado para probar Venule.")
    parser.add_argument("--port", type=int, default=0, help="0 elige uno libre")
    parser.add_argument("--unix-socket", metavar="RUTA", help="escucha aquí y no en un puerto")
    parser.add_argument("--workloads", type=int, default=len(SPECIAL), help="Deployments, StatefulSets y DaemonSets")
    parser.add_argument("--pods", type=int, default=120, help="total aproximado; los de las cargas fijas suman 74")
    parser.add_argument("--events", type=int, default=0, help="eventos de más, todos distintos")
    parser.add_argument("--delay", type=float, default=0, help="segundos antes de cada respuesta")
    parser.add_argument("--forbid", action="append", default=[], metavar="RECURSO", choices=NAMES,
                        help="responde 403; se puede repetir")
    parser.add_argument("--down", action="append", default=[], metavar="RECURSO", choices=NAMES,
                        help="responde 503; se puede repetir")
    parser.add_argument("--only-namespace", metavar="NS", help="responde 403 a todo lo que no sea de este namespace")
    parser.add_argument("--expire-once", action="store_true",
                        help="el primer token de página ha caducado (410)")
    parser.add_argument("--no-metrics", action="store_true", help="el clúster no tiene metrics-server (404)")
    parser.add_argument("--helm-table", metavar="NS", help="no sirve nada: imprime la tabla de `kubectl get secrets` y acaba; vacío, en todos")
    parser.add_argument("--crds", type=int, default=0, metavar="N", help="hasta N recursos propios, con esquemas de verdad de grandes")
    parser.add_argument("--no-operators", action="store_true", help="sin OLM, sin OLM v1, sin nada de Helm y sin recursos propios")
    parser.add_argument("--no-quota", metavar="DEPLOY", help="la cuota no deja crear los pods de este deploy")
    parser.add_argument("--session", type=float, metavar="S", help="la sesión caduca a los S segundos (401)")
    parser.add_argument("--prefix", default="", metavar="RUTA", help="la API cuelga de esta ruta, como en Rancher")
    parser.add_argument("--tls", metavar="ARCHIVO", help="sirve por HTTPS con este certificado y su clave")
    parser.add_argument("--log-rate", type=float, default=0.5, metavar="N", help="líneas por segundo de cada contenedor")
    parser.add_argument("--log-cut", type=float, metavar="S", help="corta cada log a los S segundos")
    parser.add_argument("--log-odd", action="store_true", help="cada log empieza con una línea de 1 MB, bytes sueltos y colores")
    parser.add_argument("--shake", type=float, metavar="S",
                        help="a los S segundos se reinicia un contenedor de carrito, y a los 2S cambia uno de sus pods")
    parser.add_argument("--log", metavar="ARCHIVO", help="anota MÉTODO RUTA de cada petición")
    options = parser.parse_args()
    if options.helm_table is not None:
        return print_helm_table(options)

    if options.unix_socket:
        server = UnixServer(options.unix_socket, UnixHandler)
        address = options.unix_socket
    else:
        server = Server(("127.0.0.1", options.port), Handler)
        address = f"127.0.0.1:{server.server_port}"
    if options.tls:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(options.tls)
        server.socket = context.wrap_socket(server.socket, server_side=True)
    server.options = options
    server.logs = LogServer(options)
    server.cluster = Cluster(options.workloads, options.pods, options.no_quota, options.no_operators, options.crds, options.shake, server.logs,
                             options.events)
    server.lock = threading.Lock()
    server.session_end = float("inf") if options.session is None else time.monotonic() + options.session
    server.expire = options.expire_once
    server.log = open(options.log, "a", encoding="utf-8") if options.log else None
    print(f"Starting to serve on {address}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
