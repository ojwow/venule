#!/usr/bin/env python3
"""Mide Venule mirando los píxeles de su ventana. Lo llama tools/bench.sh, que pone la pantalla.

    bench_window.py BINARIO [mapa|operadores]

Con `mapa`, mide solo el de una carga. Sale con 1 si se pasa algún límite. Las posiciones son las de la ventana recién abierta, de
1280x800, en una pantalla sin gestor de ventanas.
"""
import contextlib
import ctypes
import os
import statistics
import subprocess
import sys
import time

OPEN_LIMIT = 1000  # ms, desde que se lanza el programa hasta que hay datos del clúster
SECTION_LIMIT = 100  # ms de mediana en cambiar de sección
MAP_LIMIT = 1000  # ms, desde que se pide el mapa
CLICK_LIMIT = 150  # ms de mediana hasta que la ventana reacciona a un clic
CPU_LIMIT = 8  # tanto por ciento de un núcleo, sin tocar nada
MEMORY_LIMIT = 300  # MB
MOVE_LIMIT = 150  # ms, lo peor que tarda en moverse la lista de 3.000 pods con la rueda o una tecla
FREEZE_LIMIT = 250  # ms, lo peor que tarda en responder con el clúster parado

# x, y, ancho, alto
TRACE = (592, 184, 60, 8)  # el principio del trazo de la primera fila de Latido: solo sale con el historial
TRACES = (590, 176, 534, 600)
STRIPS = (252, 176, 180, 600)  # los nombres de las filas de Latido
COUNTER = (180, 130, 40, 22)  # las que fallan, en el menú: solo sale con datos
FIRST_ROW = (252, 160, 100, 22)
HEADER = (288, 70, 200, 30)
SECOND_POD = (731, 296, 44, 20)  # el icono y el nombre de su caja; en la lista cae entre el estado y los listos
SEARCH = (1042, 72, 214, 26)
INSTALLED_SEARCH = (1042, 108, 214, 26)
ROWS = (252, 160, 180, 600)  # los nombres de las filas
# Dónde pinchar.
LATIDO = ("70", "71")
PERIODS = [("1070", "85"), ("1231", "85")]  # 15 min y 24 h
DEPLOYMENTS = ("90", "141")
PODS = ("90", "237")
INSTALLED = ("90", "403")
OWN_RESOURCES = ("90", "467")
ROW = ("420", "170")
BACK = ("270", "78")
FILTER = ("1150", "85")
# En Instalados, el aviso de lo que hay además en Helm baja la pantalla.
INSTALLED_FILTER = ("1150", "121")
NAME_TITLE = ("280", "132")

TOOLS = os.path.dirname(os.path.realpath(__file__))
x11 = ctypes.CDLL("libX11.so.6")
x11.XOpenDisplay.restype = ctypes.c_void_p
x11.XDefaultRootWindow.argtypes = [ctypes.c_void_p]
x11.XDefaultRootWindow.restype = ctypes.c_ulong
x11.XGetImage.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_int, ctypes.c_int,
                          ctypes.c_uint, ctypes.c_uint, ctypes.c_ulong, ctypes.c_int]
x11.XGetImage.restype = ctypes.c_void_p


class XImage(ctypes.Structure):
    _fields_ = [("width", ctypes.c_int), ("height", ctypes.c_int), ("xoffset", ctypes.c_int),
                ("format", ctypes.c_int), ("data", ctypes.c_void_p), ("byte_order", ctypes.c_int),
                ("unit", ctypes.c_int), ("bit_order", ctypes.c_int), ("pad", ctypes.c_int),
                ("depth", ctypes.c_int), ("bytes_per_line", ctypes.c_int)]


x11.XDestroyImage.argtypes = [ctypes.c_void_p]
display = x11.XOpenDisplay(None)
if not display:
    sys.exit("No hay pantalla X.")
root = x11.XDefaultRootWindow(display)


def pixels(area):
    x, y, w, h = area
    image = x11.XGetImage(display, root, x, y, w, h, 0xFFFFFFFF, 2)
    info = ctypes.cast(image, ctypes.POINTER(XImage)).contents
    data = ctypes.string_at(info.data, info.bytes_per_line * h)
    x11.XDestroyImage(image)
    return data


def has_text(area):
    """Hay algo dibujado: bastantes colores distintos."""
    data = pixels(area)
    return len({data[i:i + 4] for i in range(0, len(data), 4)}) > 8


def is_drawn(area):
    """Hay algo dibujado, aunque sea de un solo color."""
    data = pixels(area)
    return any(data[i:i + 4] != data[:4] for i in range(0, len(data), 4))


def memory(pid):
    """Los MB que ocupa."""
    with open(f"/proc/{pid}/status", encoding="utf-8") as status:
        return next(int(line.split()[1]) for line in status if line.startswith("VmRSS")) / 1024


def wait(condition, since, limit=5.0):
    """Milisegundos desde `since` hasta que se cumple."""
    while not condition():
        if time.monotonic() - since > limit:
            sys.exit("FALLO: la ventana no cambia como se esperaba")
        time.sleep(0.002)
    return (time.monotonic() - since) * 1000


def click(place):
    send("mousemove", *place)
    time.sleep(0.2)
    return press("mousedown", "1", "mouseup", "1")  # `click` espera 100 ms


def press(*args):
    """Lo manda y devuelve cuándo ha empezado."""
    start = time.monotonic()
    send(*args)
    return start


def send(*args):
    subprocess.run(["xdotool", *args], check=True)


def enter(place):
    """Pincha en una sección y espera a ver su primera fila. Devuelve cuánto ha tardado."""
    before = pixels(HEADER)
    start = click(place)
    return wait(lambda: pixels(HEADER) != before and has_text(FIRST_ROW), start)


@contextlib.contextmanager
def venule(binary, options):
    env = dict(os.environ, PATH=f"{TOOLS}/fake:{os.environ['PATH']}", VENULE_FAKE_ARGS=options)
    env.pop("WAYLAND_DISPLAY", None)
    app = subprocess.Popen([binary], env=env)
    try:
        yield app
    finally:
        app.kill()
        app.wait()
        time.sleep(0.3)  # que la ventana desaparezca antes de la siguiente


def cpu(pid, seconds=10):
    """Tanto por ciento de un núcleo que gasta el proceso."""
    def used():
        with open(f"/proc/{pid}/stat", encoding="utf-8") as stat:
            fields = stat.read().rsplit(")", 1)[1].split()
        return int(fields[11]) + int(fields[12])
    before = used()
    time.sleep(seconds)
    return (used() - before) / os.sysconf("SC_CLK_TCK") / seconds * 100


def operators(binary, options, report):
    """Los operadores y los recursos propios de un clúster con 300 CRD de 60 KB cada uno."""
    for name, place in (("Instalados", INSTALLED), ("Recursos propios", OWN_RESOURCES)):
        opened = []
        for _ in range(3):
            with venule(binary, options):
                wait(lambda: has_text(COUNTER), time.monotonic())
                time.sleep(1)
                opened.append(enter(place))
        report(f"300 CRD, entrar en {name} y ver los primeros, lo peor de 3", max(opened), OPEN_LIMIT, f", mediana {statistics.median(opened):.0f}")
        with venule(binary, options) as app:
            wait(lambda: has_text(COUNTER), time.monotonic())
            enter(place)
            # Desde ya, mientras se sigue leyendo lo demás.
            send("mousemove", *ROW)
            moves = []
            for i in range(30):
                before = pixels(ROWS)
                start = press("mousedown", "5" if i % 10 < 5 else "4", "mouseup", "5" if i % 10 < 5 else "4")
                moves.append(wait(lambda: pixels(ROWS) != before, start))
                time.sleep(0.05)
            report(f"300 CRD, {name}, rueda, lo peor de 30", max(moves), MOVE_LIMIT, f", mediana {statistics.median(moves):.0f}")
            click(INSTALLED_FILTER if place == INSTALLED else FILTER)
            time.sleep(0.3)
            keys = []
            box = INSTALLED_SEARCH if place == INSTALLED else SEARCH
            for letter in "operador":
                before = pixels(box)
                start = press("key", letter)
                keys.append(wait(lambda: pixels(box) != before, start))
                time.sleep(0.1)
            report(f"300 CRD, {name}, escribir en el filtro, lo peor de 8", max(keys), MOVE_LIMIT, f", mediana {statistics.median(keys):.0f}")
            send("mousemove", "1200", "30")
            time.sleep(5)  # que acabe la primera lectura
            # Con una lectura entera en medio, que es cada 30 s.
            report(f"300 CRD, {name} sin tocar nada, CPU", cpu(app.pid, 32), CPU_LIMIT, unit="% de un núcleo")
            report(f"300 CRD, {name}, memoria", memory(app.pid), MEMORY_LIMIT, unit="MB")


def measure_maps(binary, big, report):
    """Abrir una carga desde su lista, y lo que gasta su mapa sin tocar nada."""
    for options, name in ((big, ""), (f"{big} --delay 0.2", ", con 0,2 s por respuesta")):
        with venule(binary, options) as app:
            wait(lambda: has_text(COUNTER), time.monotonic())
            enter(DEPLOYMENTS)
            clicks, maps = [], []
            if not name:
                idle_list = cpu(app.pid)
            for _ in range(10):
                before = pixels(HEADER)
                start = click(ROW)
                clicks.append(wait(lambda: pixels(HEADER) != before, start))
                maps.append(wait(lambda: has_text(SECOND_POD), start))
                time.sleep(0.3)
                click(BACK)
                wait(lambda: has_text(FIRST_ROW) and not has_text(SECOND_POD), time.monotonic())
                time.sleep(0.4)
            report(f"clic y la ventana reacciona{name}, mediana de 10", statistics.median(clicks), CLICK_LIMIT,
                   f", lo peor {max(clicks):.0f}")
            report(f"clic y mapa entero{name}, lo peor de 10", max(maps), MAP_LIMIT,
                   f", mediana {statistics.median(maps):.0f}")
            if not name:
                click(ROW)
                time.sleep(1)
                print(f"       CPU en reposo: lista {idle_list:.1f} %, mapa {cpu(app.pid):.1f} % de un núcleo", flush=True)


def main():
    binary = sys.argv[1]
    failed = False

    def report(what, value, limit, detail="", unit="ms"):
        nonlocal failed
        failed |= value >= limit
        print(f"{'FALLO' if value >= limit else 'ok':5}  {what}: {value:.0f} {unit} (límite {limit}){detail}", flush=True)

    big = "--workloads 500 --pods 3000"
    if sys.argv[2:] == ["mapa"]:
        measure_maps(binary, big, report)
        sys.exit(failed)
    operators(binary, f"{big} --crds 300", report)
    if "operadores" in sys.argv[2:]:
        sys.exit(failed)
    times = []
    for _ in range(5):
        start = time.monotonic()
        with venule(binary, big):
            wait(lambda: has_text(COUNTER), start)
            times.append(wait(lambda: is_drawn(TRACE), start))
    report("abrir y ver Latido con sus siete días, lo peor de 5", max(times), OPEN_LIMIT, f", mediana {statistics.median(times):.0f}")

    with venule(binary, big) as app:
        wait(lambda: is_drawn(TRACE), time.monotonic())
        time.sleep(2)

        def reacts(what, area, acts):
            """Hace cada cosa y mide cuánto tarda en cambiar esa parte de la ventana."""
            times = []
            for act in acts:
                before = pixels(area)
                start = act()
                times.append(wait(lambda: pixels(area) != before, start))
                time.sleep(0.05)
            report(f"Latido, {what}, lo peor de {len(acts)}", max(times), MOVE_LIMIT, f", mediana {statistics.median(times):.0f}")

        reacts("señalar un instante", TRACES, [lambda x=x: press("mousemove", str(x), "300") for x in range(600, 1100, 12)])
        reacts("cambiar el periodo", TRACES, [lambda i=i: click(PERIODS[i % 2]) for i in range(10)])
        reacts("ver un día", TRACES, [lambda: click(PERIODS[0]), lambda: click(PERIODS[1])])
        send("mousemove", "420", "400")
        reacts("rueda", STRIPS, [lambda: press("mousedown", "5", "mouseup", "5") for _ in range(20)])
        send("mousemove", "1200", "30")
        report("Latido sin tocar nada, CPU", cpu(app.pid, 20), CPU_LIMIT, unit="% de un núcleo")
        report("Latido, memoria", memory(app.pid), MEMORY_LIMIT, unit="MB")

    with venule(binary, big) as app:
        wait(lambda: has_text(COUNTER), time.monotonic())
        changes = []
        for _ in range(10):
            for place in (DEPLOYMENTS, LATIDO):
                before = pixels(HEADER)
                start = click(place)
                changes.append(wait(lambda: pixels(HEADER) != before, start))
                time.sleep(0.2)
    report("cambiar de sección, mediana de 20", statistics.median(changes), SECTION_LIMIT, f", lo peor {max(changes):.0f}")

    with venule(binary, big) as app:
        wait(lambda: has_text(COUNTER), time.monotonic())
        report("entrar en Pods y ver los primeros", enter(PODS), OPEN_LIMIT)
        time.sleep(3)  # que lleguen todas las páginas

        def moves(what, act, count):
            """Hace algo `count` veces y mide cuánto tardan en cambiar las filas."""
            times = []
            for _ in range(count):
                before = pixels(ROWS)
                start = act()
                times.append(wait(lambda: pixels(ROWS) != before, start))
                time.sleep(0.05)
            report(f"3.000 pods, {what}, lo peor de {count}", max(times), MOVE_LIMIT, f", mediana {statistics.median(times):.0f}")

        send("mousemove", *ROW)
        moves("rueda", lambda: press("mousedown", "5", "mouseup", "5"), 40)
        moves("ordenar", lambda: click(NAME_TITLE), 10)
        press("key", "Down")
        time.sleep(0.3)
        moves("avanzar página", lambda: press("key", "Page_Down"), 40)
        moves("ir al final", lambda: press("key", "End"), 1)
        print(f"       CPU en reposo: 3.000 pods {cpu(app.pid):.1f} % de un núcleo", flush=True)
        print(f"       Memoria: {memory(app.pid):.0f} MB", flush=True)

    measure_maps(binary, big, report)

    # Con el clúster parado 5 s, escribir en la búsqueda se tiene que ver enseguida.
    with venule(binary, f"{big} --delay 5"):
        opened = time.monotonic()
        wait(lambda: has_text(HEADER), opened)
        click(DEPLOYMENTS)
        time.sleep(0.2)
        click(FILTER)
        time.sleep(0.3)
        waits = []
        while time.monotonic() - opened < 4.5:
            before = pixels(SEARCH)
            start = time.monotonic()
            send("key", "mi"[len(waits) % 2])
            waits.append(wait(lambda: pixels(SEARCH) != before, start))
            time.sleep(0.07)
        if has_text(FIRST_ROW):
            sys.exit("FALLO: la lista ha llegado antes de tiempo")
    report(f"respuesta con el clúster parado, lo peor de {len(waits)}", max(waits), FREEZE_LIMIT)
    sys.exit(failed)


if __name__ == "__main__":
    main()
