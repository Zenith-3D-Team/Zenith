#!/usr/bin/env python3
"""What marking the ground-changing triggers (scripts/blasts.lua, from data-final-fixes.lua) adds to Factorio's start.

    python tools/live/blast_mark_cost.py --port-base 37160 [--runs 3]

Makes a small map with a copy of the bridge that also logs just before the walk; Factorio's own log gives each line's time in
milliseconds, so the difference is the walk alone. No server stays up. Fails when the middle run is over LIMIT_MS."""
from __future__ import annotations

import argparse
import pathlib
import re
import shutil
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import scratch_server  # noqa: E402

LIMIT_MS = 500
CALL = '  return require("scripts.blasts").mark(data.raw)'
START = "zenith blast walk starts"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port-base", type=int, required=True)
    ap.add_argument("--runs", type=int, default=3)
    a = ap.parse_args()
    took = []
    with tempfile.TemporaryDirectory(prefix="zenith-mark-cost-") as tmp:
        mod = pathlib.Path(tmp) / scratch_server.DEFAULT_MOD_DIR.name
        shutil.copytree(scratch_server.DEFAULT_MOD_DIR, mod)
        final = mod / "data-final-fixes.lua"
        text = final.read_text(encoding="utf-8")
        if text.count(CALL) != 1:
            print("FAIL data-final-fixes.lua no longer calls the walk the way this script expects")
            return 1
        final.write_text(text.replace(CALL, f'  log("{START}")\n{CALL}'), encoding="utf-8")
        for _ in range(a.runs):
            s = scratch_server.ScratchServer(udp_port=a.port_base, game_port=a.port_base + 2, rcon_port=a.port_base + 3, mod_dir=mod)
            try:
                s.prepare()  # (makes the map: every prototype loaded, no server started)
                log = (s.data_dir / "factorio-current.log").read_text(encoding="utf-8", errors="replace")
            finally:
                s.cleanup()
            at = {}
            for line in log.splitlines():
                m = re.match(r"\s*(\d+\.\d+)\s", line)
                if m and START in line:
                    at["start"] = float(m[1])
                elif m and "ground-changing triggers" in line:
                    at["end"], said = float(m[1]), line.split("] ")[-1]
            if len(at) < 2:
                print("FAIL the log has no such lines:", log[-800:])
                return 1
            took.append((at["end"] - at["start"]) * 1000)
            print(f"    {took[-1]:.0f} ms ({said}), at {at['start']:.2f} s of the start; map made in {s.timings.get('create_map_s')} s")
    middle = sorted(took)[len(took) // 2]
    print(("PASS" if middle <= LIMIT_MS else "FAIL") + f" the walk adds {middle:.0f} ms to Factorio's start (at most {LIMIT_MS})")
    return 0 if middle <= LIMIT_MS else 1


if __name__ == "__main__":
    sys.exit(main())
