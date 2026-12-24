"""Lo que el clúster inventado enseña en Observar: los eventos de todo y las versiones de cada carga.

Los datos son los del prototipo o inventados, siempre iguales y con fechas relativas a ahora.
"""
MINUTE, HOUR, DAY = 60, 3600, 86400


def uid(kind, ns, name):
    return f"{kind.lower()}-{ns}-{name}"


def event(ns, kind, name, reason, message, warning, count, first, last, stamp, series=False, api="v1", cluster=False):
    """Un evento. Con `series`, como los de `events.k8s.io`: sin `count` y con las horas en otros campos."""
    who = {"kind": kind, "name": name, "apiVersion": api, "uid": uid(kind, ns, name)}
    if not cluster:
        who["namespace"] = ns
    times = ({"eventTime": stamp(first), "firstTimestamp": None, "lastTimestamp": None,
              "series": {"count": count, "lastObservedTime": stamp(last)}} if series else
             {"count": count, "eventTime": None, "firstTimestamp": stamp(first), "lastTimestamp": stamp(last)})
    return {"metadata": {"name": f"{name}.{abs(hash((reason, message, first))):x}", "namespace": "default" if cluster else ns,
                         "creationTimestamp": stamp(first)},
            "involvedObject": who, "reason": reason, "message": message, "type": "Warning" if warning else "Normal", **times}


def pod_events(p, stamp):
    """Los de un pod. Uno roto repite el mismo 58 veces en dos eventos, y el clúster ya lo cuenta."""
    where = f"{p.name}_{p.ns}({uid('Pod', p.ns, p.name)})"
    if p.problem in ("CrashLoopBackOff", "OOMKilled"):
        text = f"Back-off restarting failed container app in pod {where}"
        return [event(p.ns, "Pod", p.name, "BackOff", text, True, n, a, b, stamp)
                for n, a, b in [(50, 4 * HOUR, 6 * MINUTE), (8, 6 * MINUTE, 5)]]
    if p.problem == "ImagePullBackOff":
        text = f'Failed to pull image "{p.image}": not found'
        return [event(p.ns, "Pod", p.name, "Failed", text, True, n, a, b, stamp)
                for n, a, b in [(50, 4 * HOUR, 6 * MINUTE), (8, 6 * MINUTE, 5)]]
    # La API no los da ordenados por hora: aquí van del más viejo al más nuevo.
    return [event(p.ns, "Pod", p.name, reason, text, False, 1, age, age, stamp) for reason, text, age in [
        ("Scheduled", f"Successfully assigned {p.ns}/{p.name} to {p.node}", 125),
        ("Pulled", f'Container image "{p.image}" already present on machine', 65),
        ("Started", "Started container app", 5)]]


def other_events(workloads, stamp):
    """Los que no son de un pod que exista."""
    here = {w.name: w for w in workloads}
    out = [event("datos", "Node", "nodo-5", "NodeHasInsufficientMemory", "Node nodo-5 status is now: NodeHasInsufficientMemory",
                 True, 2, 50 * MINUTE, 38 * MINUTE, stamp, cluster=True)]
    if "redis" in here:
        out.append(event("datos", "Pod", "redis-1", "Unhealthy", 'Readiness probe failed: dial tcp 10.42.3.17:6379: i/o timeout',
                         True, 17, 40 * MINUTE, 2 * MINUTE, stamp, series=True))
    if "catalogo" in here:
        out.append(event("tienda", "HorizontalPodAutoscaler", "catalogo", "FailedGetResourceMetric",
                         "failed to get cpu utilization: unable to get metrics for resource cpu: no metrics returned from resource metrics API",
                         True, 212, 55 * MINUTE, 20, stamp, api="autoscaling/v2"))
    if "web" in here:
        out += [event("tienda", "Deployment", "web", "ScalingReplicaSet", "Scaled up replica set web-01eef to 4 from 3", False, 1, 70, 70,
                      stamp, api="apps/v1"),
                event("tienda", "Pod", "web-0f3a1-zz9pk", "Killing", "Stopping container app", False, 1, 65, 65, stamp)]
    out.append(event("tienda", "CronJob", "facturas", "FailedNeedsStart", "Cannot determine if job needs to be started: too many missed start time (> 100). "
                     "Set or decrease .spec.startingDeadlineSeconds or check clock skew. https://kubernetes.io/docs/concepts/workloads/controllers/"
                     "cron-jobs/#cron-job-limitations-que-es-una-direccion-muy-larga-sin-ningun-espacio-en-medio", True, 3, 58 * MINUTE, 22 * MINUTE,
                     stamp, api="batch/v1"))
    return out


def extra_events(count, stamp):
    """`count` más, todos distintos, de pods que ya no existen."""
    return [event("tienda", "Pod", f"borrado-{i:05d}", "FailedScheduling", f"0/6 nodes are available: {i % 7} Insufficient memory.", True, i % 90 + 1,
                  50 * MINUTE, i % 3000, stamp) for i in range(count)]


# Las versiones del prototipo: hace cuánto se creó cada una, su imagen, la memoria y las variables.
SECRET = {"valueFrom": {"secretKeyRef": {"name": "pagos-db", "key": "password"}}}
PAYMENTS = [
    (12, 19 * DAY, "pagos:2.4.0", "256Mi", [{"name": "PASARELA", "value": "https://pasarela.example.com"}, {"name": "CLAVE_API_KEY", "value": "inventada-1"}]),
    (13, 6 * DAY, "pagos:2.4.0", "512Mi", [{"name": "PASARELA", "value": "https://pasarela.example.com"}, {"name": "CLAVE_API_KEY", "value": "inventada-2"}]),
    (14, 4.7 * HOUR, "pagos:2.4.1", "512Mi", [
        {"name": "PASARELA_URL", "valueFrom": {"configMapKeyRef": {"name": "pagos-config", "key": "url"}}},
        {"name": "CLAVE_API_KEY", "value": "inventada-2"}, {"name": "DB_PASSWORD", **SECRET}]),
]


def template(w, image, memory=None, env=None):
    app = {"name": "app", "image": f"registry.example.com/{w.ns}/{image}"}
    if memory:
        app["resources"] = {"limits": {"memory": memory}}
    if env:
        app["env"] = env
    return {"metadata": {"labels": {"app": w.name}}, "spec": {"containers": [app]}}


def versions(w):
    """De la más vieja a la más nueva: número, hace cuánto, plantilla y, si se volvió a ella, su número de antes."""
    if w.name == "pagos-api":
        return [(n, age, template(w, image, memory, env), "") for n, age, image, memory, env in PAYMENTS]
    name, tag = w.image.split(":")
    head, last = tag.rsplit(".", 1) if "." in tag else ("", tag)
    older = f"{name}:{head}.{max(int(last), 1) - 1}" if head else f"{name}:0"
    if older == w.image:
        older += "-rc1"
    if w.name == "carrito":  # se volvió a la 5 después de probar la 6
        return [(6, w.age + DAY, template(w, "carrito:3.3.0"), ""), (7, w.age + 12 * DAY, template(w, w.image), "5")]
    return [(6, w.age + 12 * DAY, template(w, older), ""), (7, w.age, template(w, w.image), "")]


def asked_template(w):
    return versions(w)[-1][2]


def replicasets(w, stamp):
    out = []
    for n, age, body, was in versions(w):
        notes = {"deployment.kubernetes.io/revision": str(n)}
        if was:
            notes["deployment.kubernetes.io/revision-history"] = was
        if w.name == "buscador":
            notes["kubernetes.io/change-cause"] = f"kubectl set image deployment/buscador app={w.image}"
        labels = {**body["metadata"]["labels"], "pod-template-hash": f"h{n}"}
        out.append({"metadata": {"namespace": w.ns, "name": f"{w.name}-h{n}", "uid": uid("ReplicaSet", w.ns, f"{w.name}-h{n}"), "labels": labels,
                                 "annotations": notes, "creationTimestamp": stamp(age), "ownerReferences": [
                                     {"kind": "Deployment", "name": w.name, "uid": uid("Deployment", w.ns, w.name), "controller": True}]},
                    "spec": {"template": {**body, "metadata": {"labels": labels}}},
                    "status": {"replicas": w.pods if n == versions(w)[-1][0] else 0}})
    return out


def controller_revisions(w, stamp):
    return [{"metadata": {"namespace": w.ns, "name": f"{w.name}-r{n}", "labels": body["metadata"]["labels"], "creationTimestamp": stamp(age),
                          "managedFields": [{"time": stamp(age)}],
                          "ownerReferences": [{"kind": w.kind, "name": w.name, "uid": uid(w.kind, w.ns, w.name), "controller": True}]},
             "revision": n, "data": {"spec": {"template": {**body, "$patch": "replace"}}}} for n, age, body, _ in versions(w)]
