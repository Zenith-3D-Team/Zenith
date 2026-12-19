"""Check a Foundry review against the exported assets and actual client shader bindings.

Requires Pillow, ffprobe and ffmpeg. Frame differences flag cuts or frozen video for
human inspection. These measurements alone cannot prove clearance or joint contact.
"""
import argparse
import json
from fractions import Fraction
from pathlib import Path
import struct
import subprocess

from PIL import Image, ImageChops
from capture import MODELS, ROOT

STILLS = "before before-wire after wire rear top gameplay mechanism detail".split()
VIDEOS = "before working turntable mechanism comparison".split()
STATIC_OR_TRIGGERED = {
    "small-lamp", "asteroid-collector", "thruster", "train-stop",
    "space-platform-hub", "cargo-bay", "rail-signal", "rail-chain-signal", "heat-pipe",
    "wooden-chest", "iron-chest", "steel-chest", "small-electric-pole", "stone-furnace",
    "active-provider-chest", "passive-provider-chest", "storage-chest", "buffer-chest", "requester-chest",
    "steel-furnace", "heating-tower", "lightning-rod", "lightning-collector", "display-panel",
}


def import_check(path, report):
    """Guard against stale or fallback model captures and missing PBR shader inputs."""
    with path.open("rb") as f:
        head = f.read(20)
        doc = json.loads(f.read(struct.unpack_from("<I", head, 12)[0]))
    triangles = sum(doc["accessors"][p["indices"]]["count"] // 3
                    for n in doc["nodes"] if "mesh" in n
                    for p in doc["meshes"][n["mesh"]]["primitives"])
    rows = report["surfaces"]
    assert (report["source"] == path.stem + "@arg"
            and (report["playing"] or path.stem in STATIC_OR_TRIGGERED))
    assert triangles == sum(row["triangles"] for row in rows), (path, "triangle count")
    for row in rows:
        assert row["modeller_tex"] and row["use_albedo_tex"], (path, "albedo")
        assert row["use_orm_tex"] and row["occlusion_mode"] == 1, (path, "ORM")
        assert row["use_normal_tex"] and row["tangent"], (path, "normal")
    emission = any(any(m.get("emissiveFactor", [])) for m in doc["materials"])
    assert emission == any(row["activity_glow"] for row in rows), (path, "emission")
    clips = report["parts"]
    if path.stem not in STATIC_OR_TRIGGERED:
        assert clips and all(p["kind"] == "baked" and p["motion"] == 8
                             and p["frames"] > 1 and p["duration"] > 0 for p in clips)
    return {"triangles": triangles, "vertices": sum(r["vertices"] for r in rows),
            "surfaces": len(rows), "parts": len(clips),
            "frames": clips[0]["frames"] if clips else 0}


def frame_deltas(path):
    """Decode all frames, downsample luma and check adjacent-frame changes."""
    size = 240, 135
    w, h = size
    command = ["ffmpeg", "-v", "error", "-i", str(path), "-vf", f"scale={w}:{h}",
               "-pix_fmt", "gray", "-f", "rawvideo", "pipe:1"]
    prev = None
    changes = []
    edge = 0
    with subprocess.Popen(command, stdout=subprocess.PIPE) as decoder:
        while data := decoder.stdout.read(w * h):
            frame = Image.frombytes("L", size, data)
            if prev is not None:
                hist = ImageChops.difference(frame, prev).histogram()
                changes.append(sum(i * n for i, n in enumerate(hist)) / (w * h))
            prev = frame
            edge = max(edge, *(frame.crop(r).getextrema()[1] for r in [
                (0, 0, w, 1), (0, h - 1, w, h), (0, 0, 1, h), (w - 1, 0, w, h)]))
    assert decoder.returncode == 0, (path, "decode")
    return changes, edge


def check_video(path, fps, static_model=False):
    command = ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
               "stream=width,height,r_frame_rate,duration,nb_frames", "-of", "json", str(path)]
    stream = json.loads(subprocess.check_output(command))["streams"][0]
    assert (stream["width"], stream["height"]) == (1920, 1080)
    assert Fraction(stream["r_frame_rate"]) == fps and float(stream["duration"]) >= 10.
    delta, edge = frame_deltas(path)
    assert len(delta) + 1 == int(stream["nb_frames"]), (path, "decoded length")
    active = delta[2 * fps:]
    if not (static_model and path.stem != "turntable"):
        assert path.stem == "before" or max(active) > 0.005, (path, "no visible change")
    p95 = sorted(active)[int(len(active) * .95)]
    return {"frames": len(delta) + 1, "fps": fps, "max_border_luma": edge,
            "max_step": round(max(active), 4), "p95_step": round(p95, 4),
            "peak_frame": active.index(max(active)) + 2 * fps + 1}


def run(args):
    for name in args.models or MODELS:
        folder = args.out / name
        info = json.loads((folder / "after-import.json").read_text(encoding="utf-8"))
        result = import_check(args.pack / (name + ".glb"), info)
        print(name, result, flush=True)
        for key in STILLS:
            with Image.open(folder / (key + ".png")) as img:
                assert img.size == (1920, 1080), (name, key, img.size)
                img.verify()
        if args.factory:
            with Image.open(folder / "factory.png") as img:
                assert img.size == (1920, 1080), (name, "factory", img.size)
                img.verify()
        if args.stills:
            continue
        result["clips"] = {}
        for key in VIDEOS + (["factory"] if args.factory else []):
            data = check_video(folder / (key + ".mp4"), args.fps, static_model=name in STATIC_OR_TRIGGERED)
            result["clips"][key] = data
            print(" ", key, data, flush=True)
        (folder / "capture-check.json").write_text(json.dumps(result, indent=2), encoding="utf-8")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("models", nargs="*")
    p.add_argument("--out", type=Path, default=ROOT / "art-src/model-review/batch-001")
    p.add_argument("--pack", type=Path, default=ROOT / "model-packs/foundry")
    p.add_argument("--fps", type=int, default=60)
    p.add_argument("--factory", action="store_true")
    p.add_argument("--stills", action="store_true")
    run(p.parse_args())
