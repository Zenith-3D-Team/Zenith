#!/usr/bin/env python3
"""zoom_lod_census.py: what a zoomed-out view of a busy base draws, with and without --zoom-lod (headless).

For each variant (default: `--zoom-lod=off`, then the default on) it starts the mock server's `--busy` factory
on scratch ports, runs the checkout's client headless and muted at 1920x1080 with the stutter probe's
`busystand` route (8 s south into the factory, then 25 s standing) and the camera at the furthest default zoom
(`--camera=0,50,140`), and counts with the probe's census walk (`--probe-unload --probe-unload-walk`) what is
drawn in the camera's view: surfaces (an estimate of draw calls: each visible MultiMesh or mesh's surfaces) and
triangles (instances x their mesh's triangles), and the far chunks merged. Headless there is no GPU, so these are
the scene's counts, not the renderer's; the GPU check is for a window (the docstring's end).

    python tools/bench/zoom_lod_census.py [--camera 0,50,140] [--variant "--zoom-lod=off" --variant ""]
        [--profile shipped|bare | --bare] [--godot <console exe>] [--ports 36610,36611] [--out <dir>]

Prints, per variant, the standing frames' median of surfaces and triangles in view (and the top owners), and
writes `census.json` in the run folder (art-src/bench/zoom-lod/<time> by default).

The second PC's GPU check (a window, muted; tell the owner first), the same stand and the walk, each with and
without the switch, using walk_bench.py on the bus save:

    python tools/bench/walk_bench.py --route stand --camera 0,50,140 --client-arg=--zoom-lod=off --out <dir>/stand-off
    python tools/bench/walk_bench.py --route stand --camera 0,50,140 --out <dir>/stand-on
    python tools/bench/walk_bench.py --route fast --camera free --client-arg=--zoom-lod=off --out <dir>/walk-off
    python tools/bench/walk_bench.py --route fast --camera free --out <dir>/walk-on

(add `--engine-arg=--gpu-profile` for the GPU's stages, as the second PC's report measured them.)
"""
from __future__ import annotations

import argparse
import json
import pathlib
import statistics
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import check  # noqa: E402  (godot_path, main_checkout)
import test_profile  # noqa: E402


def run_variant(a, godot: str, variant: str, run_dir: pathlib.Path, ports: list[int]) -> dict:
    name = variant.strip() or "default"
    tag = name.replace("--", "").replace("=", "-").replace(" ", "_") or "default"
    out_json = (run_dir / f"probe-{tag}.json").resolve()
    settings = test_profile.fresh_settings((run_dir / f"settings-{tag}.cfg").resolve())
    prof = test_profile.for_tool(test_profile.chosen(a), ROOT)
    mock = subprocess.Popen([sys.executable, str(ROOT / "tools" / "mock_server.py"), "--busy", "--port", str(ports[0])],
                            stdout=open(run_dir / f"mock-{tag}.log", "w"), stderr=subprocess.STDOUT)
    try:
        time.sleep(3.0)
        cmd = [godot, "--headless", "--audio-driver", "Dummy", "--resolution", "1920x1080", "--path", str(ROOT / "client"),
               "--log-file", str((run_dir / f"godot-{tag}.log").resolve()), "--",
               f"--factorio-port={ports[0]}", f"--port={ports[1]}", f"--settings-file={settings.as_posix()}",
               f"--stutter-probe={out_json.as_posix()}@busystand", "--probe-warmup=20", "--probe-lines=1080", "--probe-unload",
               "--probe-unload-walk", f"--camera={a.camera}"] + prof["args"] + ([v for v in variant.split() if v])
        (run_dir / f"cmd-{tag}.txt").write_text(" ".join(cmd), encoding="utf-8")
        client = subprocess.Popen(cmd, stdout=open(run_dir / f"client-{tag}.out", "w"), stderr=subprocess.STDOUT)
        try:
            client.wait(timeout=a.timeout)
        except subprocess.TimeoutExpired:
            client.kill()
            return {"variant": name, "error": "timeout"}
    finally:
        mock.terminate()
        try:
            mock.wait(timeout=10)
        except subprocess.TimeoutExpired:
            mock.kill()
    if not out_json.exists():
        return {"variant": name, "error": "no probe output"}
    data = json.loads(out_json.read_text(encoding="utf-8"))
    # A frame is an array; its census and counters are in the dictionaries in it.
    frames = []
    for fr in data.get("frames", []):
        merged = {}
        for part in (fr if isinstance(fr, list) else [fr]):
            if isinstance(part, dict):
                merged.update(part)
        if "c_in_tris" in merged:
            frames.append(merged)
    # The standing part: the route's second half (8 s walking, 25 s standing).
    stand = frames[len(frames) // 2:] if frames else []
    def med(key):
        vals = [float(f[key]) for f in stand if key in f]
        return statistics.median(vals) if vals else None
    last = stand[-1] if stand else {}
    return {"variant": name, "profile": prof["line"], "frames": len(stand), "lines": last.get("c_lines"),
            "surfaces_in_view": med("c_in_dc"), "triangles_in_view": med("c_in_tris"), "instances_in_view": med("c_in"),
            "shadow_triangles": med("c_cast_tris"), "far_merged": med("merged"), "far_merged_triangles": med("merged_tris"),
            "top_surfaces": last.get("c_in_dc_by"), "top_triangles": last.get("c_in_tris_by")}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    ap.add_argument("--camera", default="0,50,140", help="<yaw>,<pitch>,<distance>[,ortho] (default the furthest default zoom)")
    ap.add_argument("--variant", action="append", default=None, help="client switches for one run ('' = defaults)")
    ap.add_argument("--godot", default="")
    ap.add_argument("--ports", default="36610,36611")
    ap.add_argument("--timeout", type=float, default=420.0)
    ap.add_argument("--out", default="")
    test_profile.add_arguments(ap)
    a = ap.parse_args()
    godot = a.godot or check.godot_path()
    if not godot:
        print("no Godot found: set $GODOT or --godot")
        return 2
    variants = a.variant if a.variant is not None else ["--zoom-lod=off", ""]
    run_dir = pathlib.Path(a.out) if a.out else check.main_checkout() / "art-src" / "bench" / "zoom-lod" / time.strftime("%Y%m%d-%H%M%S")
    run_dir.mkdir(parents=True, exist_ok=True)
    ports = [int(p) for p in a.ports.split(",")]
    results = [run_variant(a, godot, v, run_dir, ports) for v in variants]
    (run_dir / "census.json").write_text(json.dumps(results, indent=1), encoding="utf-8")
    for r in results:
        if "error" in r:
            print(f"{r['variant']}: {r['error']}")
            continue
        print(f"{r['variant']}: surfaces {r['surfaces_in_view']}, triangles {r['triangles_in_view']}, instances "
              f"{r['instances_in_view']}, shadow triangles {r['shadow_triangles']}, far merged {r['far_merged']} "
              f"({r['far_merged_triangles']} triangles) ({r['frames']} frames, {r['lines']} lines)")
        print(f"   top surfaces: {r['top_surfaces']}")
        print(f"   top triangles: {r['top_triangles']}")
    print(f"run folder: {run_dir}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
