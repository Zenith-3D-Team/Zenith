"""Capture Zenith in an invisible, embedded Windows window (muted, GPU rendered).

Requires the custom Godot editor (GODOT or --godot), Python Tk, and for video
ffmpeg with h264_nvenc on PATH. Run from the checkout root, optionally listing
prototypes as positional arguments. Keep output under a git-ignored art-src.

python tools/model_art/capture.py --shots before,original,after,clips,compare
python tools/model_art/capture.py --script res://tests/art_memory.gd --shots memory
python tools/model_art/capture.py --script res://tests/art_factory.gd --shots factory,bench
python tools/model_art/capture_check.py --factory
"""
import argparse
import os
import re
import shutil
import socket
from pathlib import Path
import subprocess
import sys
import threading
import time
import tkinter as tk

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / "tools"))
import frame_cap  # noqa: E402
import owner_game  # noqa: E402
MODELS = ["assembling-machine-1", "pumpjack", "electric-furnace", "steam-engine", "centrifuge"]


def _start_video_server():
    """Accept raw RGBA frames over localhost TCP and encode via Python-managed ffmpeg."""
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.bind(("127.0.0.1", 0))
    srv.listen(4)
    port = srv.getsockname()[1]
    ffmpeg_bin = shutil.which("ffmpeg") or "ffmpeg"

    def handle():
        while True:
            try:
                conn, _ = srv.accept()
            except OSError:
                break
            proc = None
            try:
                conn.settimeout(60.0)
                conn.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 * 1024 * 1024)
                buf = bytearray()
                while b"\n" not in buf:
                    chunk = conn.recv(4096)
                    if not chunk:
                        break
                    buf.extend(chunk)
                if b"\n" not in buf:
                    continue
                nl = buf.index(b"\n")
                header = buf[:nl].decode("utf-8")
                fps_s, count_s, out_path = header.split(" ", 2)
                remaining = int(count_s) * 1920 * 1080 * 4
                proc = subprocess.Popen(
                    [
                        ffmpeg_bin, "-hide_banner", "-loglevel", "error", "-y",
                        "-f", "rawvideo", "-pixel_format", "rgba",
                        "-video_size", "1920x1080", "-framerate", fps_s,
                        "-i", "pipe:0", "-c:v", "h264_nvenc", "-preset", "p5",
                        "-cq", "17", "-b:v", "0", "-pix_fmt", "yuv420p",
                        "-movflags", "+faststart", out_path,
                    ],
                    stdin=subprocess.PIPE,
                    creationflags=subprocess.CREATE_NO_WINDOW,
                )
                extra = bytes(buf[nl + 1:])
                if extra:
                    proc.stdin.write(extra[:remaining])
                    remaining -= min(len(extra), remaining)
                view = memoryview(bytearray(1024 * 1024))
                while remaining > 0:
                    want = min(len(view), remaining)
                    n = conn.recv_into(view[:want])
                    if n <= 0:
                        break
                    proc.stdin.write(view[:n])
                    remaining -= n
                proc.stdin.close()
                rc = proc.wait(timeout=120)
                conn.sendall(b"OK\n" if (rc == 0 and remaining == 0) else b"ERR\n")
            except Exception as exc:
                print(f"Video server error: {exc}", flush=True)
                try:
                    conn.sendall(b"ERR\n")
                except OSError:
                    pass
                if proc is not None and proc.poll() is None:
                    proc.kill()
            finally:
                try:
                    conn.close()
                except OSError:
                    pass

    threading.Thread(target=handle, daemon=True).start()
    return srv, port


def run(args):
    out = args.out.resolve()
    out.mkdir(exist_ok=True, parents=True)
    if any(not re.fullmatch(r"[a-zA-Z0-9_-]+", n) for n in args.models):
        raise SystemExit("Use prototype names only.")
    if args.shots == "compare":
        compare(args, out)
        return
    host = tk.Tk()
    host.withdraw()
    host.update()
    logs = out.parent / "capture-logs"
    logs.mkdir(exist_ok=True)
    log = logs / ("capture-%d.log" % os.getpid())
    video_srv, video_port = _start_video_server()
    game = [str(args.godot.resolve()), "--wid", str(host.winfo_id()), "--windowed",
            "--resolution", "320x180", "--rendering-driver", "vulkan",
            "--audio-driver", "Dummy", "--log-file", str(log), "--path", str(ROOT / "client"),
            "-s", args.script, "--",
            "--out=" + out.as_posix(), "--pack=" + args.pack.resolve().as_posix(),
            "--models-set=" + ",".join(args.models or MODELS), "--shots=" + args.shots,
            "--fps=" + str(args.fps), "--video-port=" + str(video_port)]
    if args.pipe_library:
        game.append("--pipe-library=" + args.pipe_library.resolve().as_posix())
    if args.pipe_pack:
        game.append("--pipe-pack=" + args.pipe_pack)
    print(log, flush=True)
    # (a scene of its own that writes a clip picture by picture: engine switches, not Zenith's settings)
    game[1:1] = frame_cap.choose("replay", args.fps_cap).engine_args()
    env = dict(os.environ, APPDATA=str(logs / "capture-data"))
    try:
        with log.with_suffix(".txt").open("wb") as f:
            child = owner_game.open_window(game, stdout=f, stderr=f, env=env,
                                     creationflags=subprocess.CREATE_NO_WINDOW)
            start = time.monotonic()
            while child.poll() is None:
                host.update()
                time.sleep(.01)
                if time.monotonic() - start > args.timeout:
                    child.terminate()
                    child.wait(12)
                    raise SystemExit("Capture timed out")
    finally:
        video_srv.close()
    host.destroy()
    transcript = log.read_text(encoding="utf-8", errors="replace") if log.exists() else ""
    # The local pack scanner can log a replacement character on Windows.
    # Preserve the full log without aborting a valid capture on cp1252.
    print((transcript[-1500:] or "No log").encode(sys.stdout.encoding, "replace").decode(sys.stdout.encoding))
    if child.returncode or not transcript or "SCRIPT ERROR:" in transcript:
        raise SystemExit(child.returncode or 1)
    if "compare" in args.shots.split(","):
        compare(args, out)


def compare(args, out):
    """Center-crop to the central 960 pixels for a 1:1 side-by-side at 1080p."""
    for name in args.models or MODELS:
        folder = out / name
        subprocess.run([
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
            "-i", str(folder / "before.mp4"), "-i", str(folder / "working.mp4"),
            "-filter_complex", "[0:v]crop=960:1080[l];[1:v]crop=960:1080[r];"
            "[l][r]hstack=shortest=1,drawbox=x=959:y=0:w=2:h=ih:color=0x524c45:t=fill",
            "-c:v", "h264_nvenc", "-preset", "p5", "-cq", "17", "-b:v", "0",
            "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(folder / "comparison.mp4")
        ], check=True, creationflags=subprocess.CREATE_NO_WINDOW)
        print("Compared", name, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("models", nargs="*")
    parser.add_argument("--out", type=Path, default=ROOT / "art-src/model-review/batch-001")
    parser.add_argument("--pack", type=Path, default=ROOT / "model-packs/foundry")
    parser.add_argument("--godot", type=Path, default=os.environ.get("GODOT") or shutil.which("godot") or "godot.exe")
    parser.add_argument("--pipe-library", type=Path, help="Local pipe packs directory for port fixtures")
    parser.add_argument("--pipe-pack", help="Pipe pack ID, e.g. zip:Zenith.zip or builtin:fue5")
    parser.add_argument("--script", default="res://tests/art_capture.gd")
    parser.add_argument("--shots", default="before")
    parser.add_argument("--timeout", type=int, default=900)
    parser.add_argument("--fps", type=int, default=60)
    frame_cap.add_argument(parser, "replay")
    run(parser.parse_args())
