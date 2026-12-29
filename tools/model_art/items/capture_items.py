"""Capture 3D item before/after renders in hidden embedded Godot 4.8 Vulkan window."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import time
import tkinter as tk

ROOT = Path(__file__).resolve().parents[3]
sys.path.append(str(ROOT / "tools"))
import frame_cap  # noqa: E402
import owner_game  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("items", nargs="+")
    ap.add_argument("--out", type=Path, default=Path(r"I:\Factorio 3D\art-src\model-review\items"))
    ap.add_argument("--new-dir", type=Path, default=ROOT / "model-packs" / "foundry" / "items")
    ap.add_argument("--godot", type=Path, default=Path(os.environ.get("GODOT", r"I:\Factorio 3D\art-src\godot-build\out\4.8-clang\godot_editor_x86_64.exe")))
    ap.add_argument("--shots", default="before,after")
    ap.add_argument("--timeout", type=int, default=300)
    frame_cap.add_argument(ap, "replay")
    args = ap.parse_args()

    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    logs = out / "capture-logs"
    logs.mkdir(exist_ok=True)
    log = logs / f"items-{os.getpid()}.log"

    host = tk.Tk()
    host.withdraw()
    host.update()

    cmd = [
        str(args.godot.resolve()),
        "--wid", str(host.winfo_id()),
        "--windowed",
        "--resolution", "320x180",
        "--rendering-driver", "vulkan",
        "--audio-driver", "Dummy",
        "--log-file", str(log),
        "--path", str(ROOT / "client"),
        "-s", "res://tests/item_art_capture.gd",
        "--",
        "--out=" + out.as_posix(),
        "--new-dir=" + args.new_dir.resolve().as_posix(),
        "--items=" + ",".join(args.items),
        "--shots=" + args.shots,
    ]
    cmd[1:1] = frame_cap.choose("replay", args.fps_cap).engine_args()
    env = dict(os.environ, APPDATA=str(logs / "capture-data"))
    with log.with_suffix(".txt").open("wb") as f:
        child = owner_game.open_window(cmd, stdout=f, stderr=f, env=env, creationflags=subprocess.CREATE_NO_WINDOW)
        start = time.monotonic()
        while child.poll() is None:
            host.update()
            time.sleep(0.01)
            if time.monotonic() - start > args.timeout:
                child.terminate()
                child.wait(12)
                host.destroy()
                raise SystemExit("item capture timed out")
    host.destroy()
    txt = log.read_text(encoding="utf-8", errors="replace") if log.exists() else ""
    print((txt[-1200:] or "No log").encode(sys.stdout.encoding or "utf-8", "replace").decode(sys.stdout.encoding or "utf-8"))
    if child.returncode or "SCRIPT ERROR:" in txt or "FAIL " in txt:
        raise SystemExit(child.returncode or 1)


if __name__ == "__main__":
    main()
