#!/usr/bin/env python3
"""The soak driver (tools/bench/soak/driver) costs the same each frame whatever the world holds: the client
headless with the render thread on its own, a made-up world of 400,000 entities and 1,600 chunks. Counted, not
timed: the driver's turn never waits for the renderer's work (a renderer read on the main thread would), the
world's entities fetched only for the memory lines and the chunks not listed every frame. Also: the lines the
soak's readers use are still written.

    python tools/test_soak_driver.py [--godot <console exe>] [--driver <main.gd>] [--out <dir>]

--driver runs another copy of the driver (an older one fails). No window, no sound."""

import argparse
import json
import pathlib
import re
import subprocess
import sys
import tempfile

REPO = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "tools"))

FRAMES = 120
MEM_KEYS = {"static_mb", "video_mb", "tex_mb", "buf_mb", "objects", "nodes", "orphans", "resources", "draws", "prims",
            "objs_drawn", "fps", "entities"}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--godot")
    ap.add_argument("--driver")
    ap.add_argument("--out")
    a = ap.parse_args()
    from check import godot_path  # noqa: E402
    godot = a.godot or godot_path()
    if not godot:
        print("test_soak_driver: Godot not found (--godot or GODOT)")
        return 2
    out = pathlib.Path(a.out or tempfile.mkdtemp(prefix="zenith-soak-driver-")).resolve()
    out.mkdir(parents=True, exist_ok=True)
    steps = out / "steps.json"
    steps.write_text(json.dumps([{"do": "wait", "s": 1}, {"do": "mem"}, {"do": "wait", "s": 600}]), encoding="utf-8")
    frames = out / "frames.jsonl"
    cmd = [godot, "--headless", "--audio-driver", "Dummy", "--render-thread", "separate", "--path", str(REPO / "client"),
           "--log-file", str(out / "godot.log"), "-s", "res://tests/soak_driver_probe.gd", "--",
           "--soak=" + str(steps), "--soak-out=" + str(frames)]
    if a.driver:
        cmd.append("--driver=" + str(pathlib.Path(a.driver).resolve()))
    run = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=240)
    text = run.stdout + run.stderr
    bad = []

    def check(ok, what):
        print(("PASS: " if ok else "FAIL: ") + what)
        if not ok:
            bad.append(what)

    check(run.returncode == 0 and "SCRIPT ERROR" not in text, "the probe ran with no script error (exit %s)" % run.returncode)
    m = re.search(r"\[probe\] threaded (\w+) frames (\d+) main_thread_reads (\d+) entity_fetches (\d+) chunk_lists (\d+) waited (\d+) of (\d+)", text)
    check(m is not None and m.group(1) == "true", "the probe reached its end with the render thread on its own")
    rows = [json.loads(ln) for ln in frames.read_text(encoding="utf-8").splitlines()] if frames.exists() else []
    mems = [r for r in rows if r.get("k") == "mem"]
    if m:
        reads, fetches, lists = int(m.group(3)), int(m.group(4)), int(m.group(5))
        waited, turns = int(m.group(6)), int(m.group(7))
        # (A turn or two may find the work done: the driver's first memory lines, or a stalled PC.)
        check(turns >= FRAMES - 2 and waited <= turns // 10,
              "the driver's turn doesn't wait for the renderer (it did in %d of %d frames)" % (waited, turns))
        check(reads == 0, "render_stats.gd read the renderer off the main thread (%d main-thread reads)" % reads)
        check(fetches <= len(mems), "the entities fetched only for memory lines (%d fetches, %d lines)" % (fetches, len(mems)))
        check(lists <= len(mems), "the chunks listed only for memory lines (%d lists, %d lines)" % (lists, len(mems)))
    sums = [r for r in rows if r.get("k") == "sum"]
    check(sum(r["frames_n"] for r in sums) >= FRAMES - 2, "every frame recorded (%d)" % sum(r["frames_n"] for r in sums))
    check(all(k in sums[-1] for k in ("gpu_p50", "gpu_p95", "cpu_p50", "cpu_p95", "frames")) if sums else False,
          "a phase's summary holds the renderer's figures")
    # (The first line comes before the render thread has answered; the steps ask for one a second in.)
    check(bool(mems) and mems[0].get("entities") == 400000 and mems[0].get("chunks") == 1600,
          "a memory line holds the world's entities and chunks")
    check(len(mems) >= 2 and MEM_KEYS <= set(mems[-1]), "a later memory line holds every figure")
    print("test_soak_driver: %s (%s)" % ("FAILED" if bad else "OK", out))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
