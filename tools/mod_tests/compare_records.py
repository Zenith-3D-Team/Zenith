#!/usr/bin/env python3
"""Whether some runs of test_bridge.py together checked exactly what one run did.

    python tools/mod_tests/test_bridge.py --record whole.rec
    python tools/mod_tests/test_bridge.py --shard 1/8 --record part1.rec     (and 2/8 ... 8/8; --binary on all of them or none)
    python tools/mod_tests/compare_records.py whole.rec part1.rec part2.rec ...

Compared, slice by slice and in order: each check's place (file and line), result and text. Lua gives a table's keys in
another order in every process, so of a text only its words and numbers count, not their order, a time in ms or an address
not at all; a text that still differs is listed but is no difference. The harness's own checks of each datagram and
message (its port, size, numbering) aren't counted, only that the same ones ran and failed: how the mod packs messages into
datagrams follows that key order too, so two whole runs differ in it. Exit code 0: the same; 1: not.
"""
from __future__ import annotations

import json
import pathlib
import re
import sys

HARNESS = "bridge_harness.py:"
NOTHING = re.compile(r"\d+(?:\.\d+)?(?= ms)|\(all: \[[^\]]*\]\)|0x[0-9A-Fa-f]+")


def words(text: str) -> list[str]:
    return sorted(re.findall(r"[\w.-]+", NOTHING.sub("", text)))


def read(paths: list[str]) -> tuple[dict[str, list[tuple[str, bool, str]]], dict[str, set[tuple[str, bool]]]]:
    checks: dict[str, list[tuple[str, bool, str]]] = {}
    harness: dict[str, set[tuple[str, bool]]] = {}
    for path in paths:
        for line in pathlib.Path(path).read_text(encoding="utf-8").splitlines():
            part, at, ok, what = json.loads(line)
            checks.setdefault(part, [])
            harness.setdefault(part, set())
            if at.startswith(HARNESS):
                harness[part].add((at, ok))
            else:
                checks[part].append((at, ok, what))
    return checks, harness


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(__doc__)
        return 2
    (whole, whole_harness), (parts, parts_harness) = read(argv[:1]), read(argv[1:])
    different = texts = 0
    for name in sorted(set(whole) | set(parts)):
        a, b = whole.get(name, []), parts.get(name, [])
        if whole_harness.get(name) != parts_harness.get(name):
            different += 1
            print(f"{name}: other checks of the harness: {sorted(whole_harness.get(name, set()) ^ parts_harness.get(name, set()))}")
        first = next((i for i, (x, y) in enumerate(zip(a, b)) if x[:2] != y[:2]), None if len(a) == len(b) else min(len(a), len(b)))
        if first is not None:
            different += 1
            print(f"{name}: {len(a)} checks in the one run, {len(b)} in the others; the first difference is check {first + 1}:")
            for rows in (a, b):
                print("    " + (f"{rows[first][0]} {'ok  ' if rows[first][1] else 'FAIL'} {rows[first][2][:200]}" if first < len(rows) else "(none)"))
            continue
        for x, y in zip(a, b):
            if x[2] != y[2] and words(x[2]) != words(y[2]):
                texts += 1
                print(f"{x[0]}: the same check and result, another text:\n    {x[2][:200]}\n    {y[2][:200]}")
    for title, run in (("one run", whole), ("the others", parts)):
        rows = [r for checks in run.values() for r in checks]
        print(f"{title}: {len(run)} slices, {len(rows)} checks, {sum(not r[1] for r in rows)} failed")
    print(f"{different} difference(s)" if different else f"the same checks with the same results ({texts} with another text)")
    return 1 if different else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
