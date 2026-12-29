#!/usr/bin/env python3
"""Cozy's detailed models: which module makes which, and building them side by side.

    python tools/models/stylized/cozy_detail.py OUT_DIR [--only "*-chest,lab"] [--jobs 4]

Every module in MODULES has `models()`: {model name: a function that writes it to a path}. The first module that
lists a name makes it, so a shape made by hand goes before the storybook repaint (cozy_looks) of the shipped one.
build_cozy_pack.py calls build_all() and leaves out of its quick pass every name listed here.
"""

import argparse
import fnmatch
import importlib
import os
import sys
import time
from concurrent.futures import ProcessPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

MODULES = ("cozy_belts", "cozy_logistics", "cozy_pipes", "cozy_drills", "cozy_machines", "cozy_walls", "cozy_defence",
           "cozy_creatures", "cozy_nests", "cozy_beasts", "cozy_engineer", "cozy_asteroids", "cozy_stones", "cozy_ores", "cozy_cliffs", "cozy_plants", "cozy_nature", "cozy_ground", "cozy_items", "cozy_item_buildings", "cozy_item_looks", "cozy_looks")


def plan(only=None):
    """{model name: the module that makes it}, for the names that match one of the patterns in `only`."""
    out = {}
    for module in MODULES:
        for name in importlib.import_module(module).models():
            if only is None or any(fnmatch.fnmatchcase(name, p) for p in only):
                out.setdefault(name, module)
    return out


def _make(job):
    out, name, module = job
    start = time.time()
    triangles = importlib.import_module(module).models()[name](f"{out}/{name}.glb")
    return name, triangles, time.time() - start


def build_all(out, jobs=4, only=None):
    """Writes the models into `out`; returns {name: triangles}."""
    os.makedirs(os.path.join(out, "items"), exist_ok=True)
    work = [(out, name, module) for name, module in plan(only).items()]
    if jobs < 2 or len(work) < 3:
        return {name: n for name, n, _s in map(_make, work)}
    with ProcessPoolExecutor(min(jobs, len(work))) as pool:
        return {name: n for name, n, _s in pool.map(_make, work)}


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("out")
    ap.add_argument("--only", help="names or patterns, with commas between them")
    ap.add_argument("--jobs", type=int, default=4)
    args = ap.parse_args()
    start = time.time()
    done = build_all(args.out, args.jobs, args.only.split(",") if args.only else None)
    print(f"{len(done)} models in {time.time() - start:.1f} s")
    return 0


if __name__ == "__main__":
    sys.exit(main())
