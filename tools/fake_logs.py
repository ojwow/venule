"""Los logs del clúster inventado: qué escribe cada contenedor y cómo los sirve `pods/NOMBRE/log`.

Siempre iguales para el mismo pod y la misma hora: pedir otra vez desde un instante da las mismas líneas.
"""
import datetime
import json
import math
import random
import time

# Lo que escribe cada carga del prototipo. {n} y {ms} cambian con cada línea.
WEB = ["GET /api/estado 200 en {ms} ms", "GET /{app}/{n} 200 en {ms} ms", "Conexión con postgres reutilizada",
       "POST /{app} 201 en {ms} ms", "GET /{app}?pagina={n} 200 en {ms} ms", "WARN la respuesta ha tardado {ms}0 ms",
       "GET /{app}/{n} 404 en {ms} ms"]
BROKEN = {
    "CrashLoopBackOff": ["Arrancando {image}", "Leyendo la configuración de /etc/{app}",
                         "ERROR falta la clave PASARELA_URL", "ERROR no se puede iniciar, saliendo con código 1"],
    "OOMKilled": ["Arrancando {image}", "Cargando el índice completo en memoria", "WARN memoria al 91 % del límite",
                  "WARN memoria al 98 % del límite"],
}
LINES = {
    "postgres": ["LOG:  checkpoint starting: time", "LOG:  checkpoint complete: wrote {n} buffers (0.3%)",
                 "ERROR:  duplicate key value violates unique constraint \"pedidos_pkey\"",
                 "DETAIL:  Key (id)=({n}) already exists.", "LOG:  automatic vacuum of table \"tienda.public.pedidos\""],
    "redis": ["1:M * {n} changes in 60 seconds. Saving...", "1:M * Background saving terminated with success",
              "1:M # WARNING: 32 bit instance detected but no memory limit set"],
    "kafka": ["[2026-12-24 10:00:00,000] INFO [Partition pedidos-{d} broker={d}] Log loaded (kafka.log.UnifiedLog)",
              "[2026-12-24 10:00:00,000] WARN [ReplicaFetcher] Connection to node {d} could not be established"],
}
# Estas escriben JSON y estas otras, con los colores de una terminal.
JSON_APPS = {"login", "sesiones", "puerta", "imagenes"}
COLOUR_APPS = {"web", "buscador", "informes"}


def line(p, container, i):
    """La línea número `i` de un contenedor, sin su hora."""
    rnd = random.Random(f"{p.name}/{container}/{i}")
    values = {"app": p.app, "image": p.image.replace(":", " "), "n": rnd.randrange(100, 99999), "d": rnd.randrange(3),
              "ms": rnd.randrange(2, 98)}
    if container == "malla":
        return f'[malla] "GET /{p.app} HTTP/1.1" 200 - via_upstream {values["ms"]}ms 10.42.{values["d"]}.17:8080'
    if container == "migrar":
        return f"Migración {i + 1:04d} aplicada en {values['ms']} ms"
    if p.problem in BROKEN:
        words = BROKEN[p.problem]
        return words[i % len(words)].format(**values)
    text = rnd.choice(LINES.get(p.app, WEB)).format(**values)
    bad = text.startswith(("WARN", "ERROR"))
    if p.app in JSON_APPS:
        fields = {"level": "warn" if bad else "info", "msg": text, "traza": f"{rnd.getrandbits(64):016x}",
                  "usuario": {"id": values["n"], "roles": ["cliente"]}, "ms": values["ms"]}
        return json.dumps(fields, ensure_ascii=False, separators=(",", ":"))
    if p.app in COLOUR_APPS:
        return f"\033[{33 if bad else 32}m{'aviso' if bad else 'info '}\033[0m \033[90m{p.app}:{values['d']}\033[0m {text}"
    return text


def odd_lines(p, container):
    """Lo que cuesta enseñar bien: una línea enorme, un JSON largo, bytes sueltos y controles."""
    yield b"x" * 1_000_000
    yield json.dumps({"level": "error", "msg": "No se puede cobrar", "pedido": {"id": 8841, "total": 59.9, "lineas": [
        {"ref": f"A-{i}", "unidades": i} for i in range(1, 4)]}, "error": "pasarela sin respuesta"}, ensure_ascii=False).encode()
    yield b"bytes que no son UTF-8: \xff\xfe y \xc3( sigue"
    yield "campana \a, borrar \b, al revés \u202eabc y una orden \033[2J\033]0;otro título\a escondida".encode()
    yield b"\033[31mrojo\033[0m \033[92mverde\033[0m \033[33mamarillo\033[0m \033[94mazul\033[0m \033[35mmagenta\033[0m \033[36mcian\033[0m \033[38;5;200mnada\033[0m"
    yield "日本語のログ, ñandú y emoji 🚀".encode()


def stamp(at):
    base = datetime.datetime.fromtimestamp(int(at), datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S")
    return f"{base}.{int(at * 1e9) % 10**9:09d}Z".encode()


class LogServer:
    """Contesta a `pods/NOMBRE/log`. `rate` son las líneas por segundo de cada contenedor."""

    def __init__(self, options):
        self.rate = options.log_rate
        self.cut = options.log_cut
        self.odd = options.log_odd
        # Desde cuándo escribe el intento de ahora de un contenedor, y cuándo acaba. Solo con `--shake`.
        self.born, self.until = {}, {}

    def refusal(self, p, containers, query):
        """El código y el mensaje si no hay log, como los da kubelet."""
        name = query.get("container") or (containers[0] if len(containers) == 1 else "")
        if not name:
            return 400, f"a container name must be specified for pod {p.name}, choose one of: [{' '.join(containers)}]"
        if name not in containers:
            return 400, f"container {name} is not valid for pod {p.name}"
        if name == "app" and p.problem in ("ContainerCreating", "ImagePullBackOff"):
            why = "trying and failing to pull image" if p.problem == "ImagePullBackOff" else p.problem
            return 400, f'container "{name}" in pod "{p.name}" is waiting to start: {why}'
        if query.get("previous") == "true" and not (name == "app" and (p.problem in BROKEN or p.restarted)):
            return 400, f'previous terminated container "{name}" in pod "{p.name}" not found'
        return None

    def serve(self, handler, p, containers, query):
        container = query.get("container") or containers[0]
        ended = p.problem in ("Completed", "Error", *BROKEN) and container == "app" or container == "migrar"
        previous = query.get("previous") == "true"
        follow = query.get("follow") == "true" and not ended and not previous
        handler.send_response(200)
        handler.send_header("Content-Type", "text/plain")
        handler.send_header("Transfer-Encoding", "chunked")
        handler.end_headers()

        now = time.time()
        # Los que ya acabaron escribieron unas pocas líneas; los demás, una cada 1/rate segundos desde siempre, y la
        # número i es siempre de la misma hora.
        crashed = p.problem in BROKEN and container == "app"
        if crashed or ended:
            began, step, count = now // 60 * 60 - (460 if previous else 60), 0.8, 4 if crashed else 12
        else:
            began, step, count = random.Random(p.name + container).random() / self.rate, 1 / self.rate, int(now * self.rate)
        first = max(0, count - min(int(query.get("tailLines", 200_000)), 200_000))
        since = query.get("sinceTime")
        if since:
            floor = datetime.datetime.fromisoformat(since.replace("Z", "+00:00")).timestamp()
            first = max(first, math.ceil((floor - began) / step - 1e-6))
        born = self.born.get((p.name, container))
        if born and previous:
            count = min(count, int((born - 1 - began) / step))
        elif born:
            first = max(first, math.ceil((born - began) / step))
        until = self.until.get((p.name, container))

        def text(i):
            return stamp(began + i * step) + b" " + line(p, container, i).encode()

        batch = []
        if self.odd and not since:
            batch += [stamp(now - 3600) + b" " + text for text in odd_lines(p, container)]
        batch += [text(i) for i in range(first, count)]
        self.send(handler, batch)
        i, opened = max(first, count), time.monotonic()
        while follow and not (until and time.time() > until):
            if self.cut and time.monotonic() - opened > self.cut:
                handler.close_connection = True
                handler.wfile.flush()
                return  # sin el último trozo: es un corte
            due = int((time.time() - began) / step)
            if due >= i:
                self.send(handler, [text(n) for n in range(i, due + 1)])
                i = due + 1
            time.sleep(min(0.02 if self.rate > 20 else 0.1, 1 / self.rate))
        handler.wfile.write(b"0\r\n\r\n")

    @staticmethod
    def send(handler, lines):
        for at in range(0, len(lines), 500):
            data = b"".join(text + b"\n" for text in lines[at:at + 500])
            handler.wfile.write(b"%x\r\n%s\r\n" % (len(data), data))
