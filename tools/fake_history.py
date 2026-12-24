#!/usr/bin/env python3
"""Escribe un historial INVENTADO de Latido, para capturas y pruebas. Son los datos del prototipo
y los del clúster inventado (tools/fake_cluster.py): nada de esto ha pasado.

    tools/fake_history.py ESTADO [--workloads N] [--pods N] [--days D] [--minutes M] [--dips N]

ESTADO es lo que luego se le da a Venule en XDG_STATE_HOME. Venule tiene que abrirse enseguida: si pasan más de
unos segundos, lo que falte sale como hueco.
"""
import argparse
import hashlib
import math
import os
import random
import sys
import time

sys.dont_write_bytecode = True  # que no deje un __pycache__ en el repositorio
import fake_cluster as fake  # noqa: E402

HEAD = "venule-latido 1"
LETTER = {"Deployment": "D", "StatefulSet": "S", "DaemonSet": "A"}
PACE = {"D": 5, "S": 5, "A": 5, "J": 15, "N": 30, "U": 30}
M, H, DAY = 60, 3600, 86400
EVER = 1e12

# Las caídas del prototipo: hace cuánto empezó cada una, cuánto duró y cuántas réplicas faltaban.
DIPS = {
    # Un pod no tiene imagen y otro se cierra una y otra vez: el que queda cae un momento de vez en cuando.
    "pagos-api": [(4.65 * H, EVER, 1), (4.6 * H, EVER, 1), (20 * H, 50, 1)]
    + [(4.3 * H - i * 15 * M - (5 * M if i % 2 else 0), 25, 1) for i in range(17)],
    "catalogo": [(3 * H, EVER, 1), (3.02 * H, 400, 3), (52 * M, EVER, 1), (14 * H, 120, 2)],
    "redis": [(38 * M, EVER, 1), (2 * H, 240, 1), (3.4 * H, 300, 1), (5.2 * H, 260, 1), (9 * H, 200, 1)],
    "web": [(70, EVER, 1), (5 * H, 160, 1)],
    "puerta": [(45, EVER, 1), (11 * H, 90, 1)],
    "carrito": [(44 * M, 50, 1), (2.2 * H, 80, 1)],
    "buscador": [(9 * H, 300, 2)],
    "kafka": [(17 * H, 420, 1)],
    "etl": [(31 * M, 40, 1), (1.3 * H, 45, 1), (2.4 * H, 45, 1), (3.6 * H, 40, 1), (4.9 * H, 40, 1)],
    "correo": [(13 * H, 100, 1)],
    "imagenes": [(14 * H, 260, 2)],
    "grafana": [(21 * H, 80, 1)],
    "agente": [(3 * H, 70, 1)],
}
# Los CronJobs: cada cuánto, hace cuánto acabó la última y cuáles fallaron (0 es la última).
RUNS = [("plataforma", "limpieza", 30 * M, 12 * M, 20, ()), ("tienda", "facturas", H, 22 * M, 40, (0, 1)),
        ("tienda", "sitemap", 2 * H, 50 * M, 15, (2,)), ("datos", "copia", 6 * H, 5 * H, 252, ())]
# Con Venule cerrada, entre hace tantas horas y tantas; y así cada día.
CLOSED = (19 * H, 15.2 * H)


def open_spells(now, since):
    """Los ratos en los que Venule estaba abierta, del más viejo al más nuevo."""
    edges, end = [], now
    for day in range(9):
        edges.append((now - day * DAY - CLOSED[1], end))
        end = now - day * DAY - CLOSED[0]
    return [(int(max(a, since)), int(b)) for a, b in reversed(edges) if b > since]


def workload_lines(w, now, since, rng, dips_a_day):
    dips = DIPS.get(w.name, [])
    if w not in fake.SPECIAL:
        dips = [(rng.uniform(60, now - since), rng.uniform(10, 400), 1) for _ in range(int(dips_a_day * (now - since) / DAY))]
        dips += [(w.age, EVER, len(w.problems))] if w.problems else []
    changes = {}
    for ago, length, missing in dips:
        start, end = now - ago, now - ago + length
        changes[start] = changes.get(start, 0) - missing
        if end < now:
            changes[end] = changes.get(end, 0) + missing
    ready, key = w.pods, f"{LETTER[w.kind]} {w.ns} {w.name}"
    yield since, f"{since} {key} {ready} {w.pods} v"
    for at in sorted(changes):
        ready += changes[at]
        shown = max(min(ready, w.pods), 0)
        # Venule lo ve en la lectura siguiente.
        seen = math.ceil(at / 5) * 5
        if since < seen < now:
            yield seen, f"{seen} {key} {shown} {w.pods} {'v' if shown == w.pods else 'x'}"


def node_lines(i, n, now, since):
    slope, seed, old = 5 if n.memory > 85 else 0, i * 1.7, None
    for at in range(since, now, 30):
        used = n.memory - slope * (now - at) / H + math.sin(at / 900 + seed) * 2.2 + math.sin(at / 211 + seed * 3) * 1.1
        used = round(max(40, min(99, used)))
        if old is None or abs(used - old) >= 2:
            old = used
            yield at, f"{at} N - {n.name} {used} {n.cpu} v"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("state")
    parser.add_argument("--workloads", type=int, default=20)
    parser.add_argument("--pods", type=int, default=74)
    parser.add_argument("--days", type=float, default=7)
    parser.add_argument("--minutes", type=float, help="en vez de --days, y sin haber cerrado nunca Venule")
    parser.add_argument("--dips", type=float, default=2, help="caídas al día de cada carga que no es del prototipo")
    parser.add_argument("--server", default="https://demo.example:6443")
    parser.add_argument("--context", default="venule-demo")
    options = parser.parse_args()

    rng = random.Random(7)
    now = int(time.time())
    since = now - int((options.minutes * M) if options.minutes else options.days * DAY)
    spells = [(since, now)] if options.minutes else open_spells(now, since)
    lines = []
    for w in fake.make_workloads(options.workloads, options.pods):
        lines += workload_lines(w, now, since, rng, options.dips)
    for i, n in enumerate(fake.NODES):
        lines += node_lines(i, n, now, since)
    for ns, name, every, off, took, failed in RUNS:
        for i in range(int((now - since - off) // every) + 1):
            end = now - off - i * every
            lines.append((end, f"{end} J {ns} {name} {end - took} {'x' if i in failed else 'v'}"))
    # Que se ha leído cada lista, una línea por minuto.
    for letter in PACE:
        for start, end in spells:
            for at in range(start, end, 60):
                to = min(at + 60, end)
                lines.append((to, f"{to} + {at} {letter}"))
    lines.sort(key=lambda line: line[0])

    folder = os.path.join(options.state, "venule")
    os.makedirs(folder, mode=0o700, exist_ok=True)
    name = hashlib.sha256(f"{options.server}\n{options.context}".encode()).hexdigest()[:32]
    path = os.path.join(folder, f"latido-{name}")
    with open(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as out:
        out.write("\n".join([HEAD, *(text for _, text in lines)]) + "\n")
    print(f"{path}: {len(lines)} líneas inventadas, {os.path.getsize(path) / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
