#!/usr/bin/env python3
"""Los puertos TCP en los que escuchan estos procesos, uno por línea: open_ports.py PID..."""
import glob
import os
import sys

mine = {os.readlink(f) for pid in sys.argv[1:] for f in [f"/proc/{pid}/fd/{n}" for n in os.listdir(f"/proc/{pid}/fd")]}
for table in glob.glob("/proc/net/tcp*"):
    with open(table, encoding="ascii") as lines:
        for field in map(str.split, list(lines)[1:]):
            if field[3] == "0A" and f"socket:[{field[9]}]" in mine:
                print(int(field[1].rsplit(":", 1)[1], 16))
