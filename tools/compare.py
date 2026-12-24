#!/usr/bin/env python3
"""Measures the memory and CPU of a desktop app that is already open, with every process it started.

    tools/compare.py venule
    tools/compare.py headlamp

Memory is PSS: what processes share is counted once. CPU is the percentage of one core over 30 seconds.
Video memory is not included. It only reads /proc.
"""
import os
import sys
import time

SECONDS = 30


def read(pid, name):
    try:
        with open(f"/proc/{pid}/{name}", "rb") as f:
            return f.read().decode("utf-8", "replace")
    except OSError:
        return ""


def fields(pid):
    return read(pid, "stat").rpartition(")")[2].split()


def family(name):
    """The processes whose program is called that, and all their descendants."""
    pids = [int(p) for p in os.listdir("/proc") if p.isdigit() and int(p) != os.getpid()]
    children = {}
    for pid in pids:
        stat = fields(pid)
        if stat:
            children.setdefault(int(stat[1]), []).append(pid)
    todo = [p for p in pids if name in os.path.basename(read(p, "cmdline").split("\0")[0]).lower()]
    found = set()
    while todo:
        pid = todo.pop()
        if pid not in found:
            found.add(pid)
            todo += children.get(pid, [])
    return found


def cpu(pid):
    stat = fields(pid)
    return (int(stat[11]) + int(stat[12])) / os.sysconf("SC_CLK_TCK") if stat else 0


def pss(pid):
    for line in read(pid, "smaps_rollup").splitlines():
        if line.startswith("Pss:"):
            return int(line.split()[1]) / 1024
    return None


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    name = sys.argv[1].lower()
    before = {pid: cpu(pid) for pid in family(name)}
    if not before:
        sys.exit(f"{name} is not running: open it first.")
    print(f"Measuring {name} for {SECONDS} seconds, do not touch it...", flush=True)
    time.sleep(SECONDS)
    pids = family(name)
    used = sum(max(cpu(p) - before.get(p, 0), 0) for p in pids)
    memory = [pss(p) for p in pids]
    print(f"{name}: {len(pids)} processes, {sum(m or 0 for m in memory):.0f} MB, {used / SECONDS * 100:.1f} % of one core")
    if None in memory:
        print(f"Warning: the memory of {memory.count(None)} processes could not be read.")
    for pid in sorted(pids):
        print(f"  {pid} {read(pid, 'comm').strip()} {pss(pid) or 0:.0f} MB")


main()
