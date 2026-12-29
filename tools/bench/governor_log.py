"""Reads the client's `[governor]` lines (ups_governor.gd): what Hold 60 UPS held back while a run was measured. Two runs of
one build where it stood at another level drew another amount of detail, so their frame times don't compare."""
from __future__ import annotations

import pathlib
import re

# [governor] 83.4 s: step 1 -> 3 of 19 (...): why      the client's own steps
# [governor] 91.0 s: server step 0 -> 2 of 16 (...): why   the bridge's (docs/multiplayer/bridge-governor.md)
LINE = re.compile(r"^\[governor\] ([\d.]+) s: (server )?step (\d+) -> (\d+) of \d+ ")


def parse(text: str) -> list[dict]:
    out = []
    for raw in text.splitlines():
        m = LINE.match(raw)
        if m:
            out.append({"at_s": float(m[1]), "who": "server" if m[2] else "client", "from": int(m[3]), "to": int(m[4]), "line": raw.strip()})
    return out


def measured(probe, logs) -> dict | None:
    """The levels at the start and end of the measured time, and the steps in it. None: not known (a client older than the
    lines: its probe doesn't say when the measured time began)."""
    clock = probe.get("clock") if isinstance(probe, dict) else None
    if not isinstance(clock, dict) or clock.get("walk_from_s", -1) < 0:
        return None
    start, end = float(clock["walk_from_s"]), float(clock["walk_to_s"])
    steps: list[dict] = []
    for path in logs:  # (client.out and godot.log hold the same lines: the first with any)
        try:
            steps = parse(pathlib.Path(path).read_text(encoding="utf-8", errors="replace"))
        except OSError:
            continue
        if steps:
            break
    rec: dict = {}
    for who in ("client", "server"):
        mine = [s for s in steps if s["who"] == who]
        before = [s for s in mine if s["at_s"] < start]
        until = [s for s in mine if s["at_s"] <= end]
        rec[who] = {"start": before[-1]["to"] if before else 0, "end": until[-1]["to"] if until else 0}
    inside = [s["line"] for s in steps if start <= s["at_s"] <= end]
    return {**rec, "steps": len(inside), "lines": inside[:20]}


def text(rec: dict | None) -> str:
    if rec is None:
        return "not known (this client is older than the [governor] lines)"
    c, s = rec["client"], rec["server"]
    return "client level %d -> %d, server level %d -> %d, %d step(s) while measured" % (c["start"], c["end"], s["start"], s["end"], rec["steps"])


def warning(runs: dict) -> str:
    """runs: name -> measured()'s record. A line when they differ, or when only some are known; "" when all are the same."""
    said = {name: text(rec) for name, rec in runs.items()}
    if len(set(said.values())) < 2:
        return ""
    return ("WARNING: Hold 60 UPS didn't hold back the same in these runs, so the detail drawn, and with it the frame times, may differ: "
            + "; ".join("%s: %s" % x for x in said.items()))
