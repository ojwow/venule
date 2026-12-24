#!/usr/bin/env python3
"""Mide los logs de Venule mirando los píxeles de su ventana, como bench_window.py. Lo llama tools/bench.sh.

    bench_logs.py BINARIO

Sale con 1 si se pasa algún límite. Guarda un archivo en la carpeta personal, que tiene que ser de mentira.
"""
import datetime
import glob
import os
import statistics
import sys
import time

sys.dont_write_bytecode = True
from bench_window import (CLICK_LIMIT, COUNTER, CPU_LIMIT, MEMORY_LIMIT, MOVE_LIMIT, click, cpu, has_text, venule, memory,  # noqa: E402
                          pixels, press, send, wait)

os.environ["LC_ALL"] = "es_ES.UTF-8"  # las posiciones son las de los textos en español
RATE = 5000  # líneas por segundo, entre los cuatro pods de carrito
FIRST_LIMIT = 1000  # ms, desde que se elige una carga hasta ver sus líneas
LATE_LIMIT = 1500  # ms que puede llevar escrita la última línea que se tiene

LOGS = ("90", "537")
LINES = (270, 560, 500, 190)
FIELD = (490, 118, 200, 26)
FOLLOW = (253, 163, 16, 16)
CHOOSE = ("500", "161")
SEARCH = ("560", "131")
SAVE = ("790", "171")
FOOT = (252, 768, 700, 24)


def open_logs(name):
    """Abre los logs de una carga y devuelve cuánto tardan en verse sus líneas."""
    click(LOGS)
    time.sleep(0.5)
    click(CHOOSE)
    send("type", "--delay", "20", name)
    time.sleep(0.4)
    start = press("key", "Return")
    # La barra solo está con los logs abiertos.
    return wait(lambda: has_text(FOLLOW) and has_text(LINES), start)


def saved_lines():
    """Guarda lo que hay y devuelve sus líneas y cuándo se pidió."""
    before = set(glob.glob(os.path.expanduser("~/carrito-*.log")))
    asked = time.time()
    click(SAVE)
    while not (new := set(glob.glob(os.path.expanduser("~/carrito-*.log"))) - before):
        if time.time() - asked > 5:
            sys.exit("FALLO: no se guarda el archivo")
        time.sleep(0.02)
    time.sleep(0.5)
    with open(new.pop(), encoding="utf-8") as file:
        return file.read().splitlines(), asked


def at(line):
    return datetime.datetime.fromisoformat(line.split(" ", 1)[0].replace("Z", "+00:00")).timestamp()


def main():
    binary = sys.argv[1]
    failed = False

    def report(what, value, limit, detail="", unit="ms"):
        nonlocal failed
        failed |= value >= limit
        print(f"{'FALLO' if value >= limit else 'ok':5}  {what}: {value:.0f} {unit} (límite {limit}){detail}", flush=True)

    with venule(binary, f"--log-rate {RATE / 4}") as app:
        wait(lambda: has_text(COUNTER), time.monotonic())
        report("logs, elegir una carga y ver sus líneas", open_logs("carrito"), FIRST_LIMIT)
        time.sleep(12)  # el búfer se llena y empieza a tirar

        click(SEARCH)
        time.sleep(0.3)
        times = []
        for letter in "getcarrito" * 2 + "zq" * 5:
            before = pixels(FIELD)
            start = press("key", letter)
            times.append(wait(lambda: pixels(FIELD) != before, start))
            time.sleep(0.05)
        report(f"logs a {RATE} líneas/s, escribir en la búsqueda, lo peor de {len(times)}", max(times), MOVE_LIMIT,
               f", mediana {statistics.median(times):.0f}")
        press("key", "Escape")
        time.sleep(0.2)
        press("key", "Escape")  # al log
        time.sleep(0.2)

        times = []
        for _ in range(10):
            for act in (lambda: press("mousedown", "4", "mouseup", "4"), lambda: press("key", "End")):
                send("mousemove", "700", "500")
                before = pixels(FOLLOW)
                start = act()
                times.append(wait(lambda: pixels(FOLLOW) != before, start))
                time.sleep(0.1)
            press("key", "Escape")
        report("lo mismo, parar con la rueda y seguir con Fin, lo peor de 20", max(times), CLICK_LIMIT,
               f", mediana {statistics.median(times):.0f}")

        lines, asked = saved_lines()
        report("lo mismo, lo que tarda en llegar una línea", (asked - at(lines[-1])) * 1000, LATE_LIMIT)
        seconds = at(lines[-1]) - at(lines[0])
        got = len(lines) / seconds
        failed |= abs(got - RATE) > RATE * 0.02
        print(f"       {len(lines)} líneas guardadas de los últimos {seconds:.1f} s: {got:.0f} por segundo", flush=True)
        failed |= sorted(map(at, lines)) != list(map(at, lines))
        print(f"       CPU: {cpu(app.pid, 5):.0f} % de un núcleo", flush=True)
        report("lo mismo, memoria", memory(app.pid), MEMORY_LIMIT, unit="MB")

    with venule(binary, "--log-rate 0.02") as app:
        wait(lambda: has_text(COUNTER), time.monotonic())
        open_logs("carrito")
        time.sleep(4)
        report("logs que casi no escriben, CPU", cpu(app.pid, 15), CPU_LIMIT, unit="% de un núcleo")
    sys.exit(failed)


main()
