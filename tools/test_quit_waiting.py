"""The client ends when it is closed while work still waits for one of Godot's worker threads, on a computer with four
(client/scripts/world/workers.gd says what could hang; client/tests/quit_waiting_case.tscn starts one way per run).
Needs Godot (GODOT, PATH or check.py's search); skipped without it. Run: python tools/test_quit_waiting.py
"""
import os
import pathlib
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import check  # noqa: E402
import safe_delete  # noqa: E402

WAYS = ("open", "godots", "loads", "ours", "model", "quit-after", "chunks", "chunks-read", "tidy", "asks", "slow")
SLOW_DISK_MS = 100  # for "chunks" and "tidy": 200 old files or a 60 MB model take 20 s and 6 s of it
LIMIT_S = 60  # from the start: a cold start is slow, a hang lasts for ever
OURS_S = 5.0  # 40 waiting tasks of 0.3 s would take 12 s if they weren't left out


def own_user_dir(tmp: pathlib.Path) -> dict:
    """An environment whose user:// is new and holds the four threads (project.godot config/project_settings_override)."""
    name = next(l.split('"')[1] for l in (ROOT / "client/project.godot").read_text(encoding="utf-8").splitlines()
                if l.startswith("config/name="))
    base = {"win32": "Godot/app_userdata", "darwin": "Library/Application Support/Godot/app_userdata"}.get(
        sys.platform, "godot/app_userdata")
    user = tmp / base / name
    user.mkdir(parents=True, exist_ok=True)
    (user / "engine.cfg").write_text("[threading]\n\nworker_pool/max_threads=4\n", encoding="utf-8")
    env = dict(os.environ)
    env.update({"APPDATA": str(tmp), "LOCALAPPDATA": str(tmp / "local")} if sys.platform == "win32" else
               {"HOME": str(tmp)} if sys.platform == "darwin" else {"XDG_DATA_HOME": str(tmp)})
    return env


def run_way(godot: str, way: str, tmp: pathlib.Path, user: pathlib.Path | None = None) -> tuple[bool, float, str, bool]:
    """(ended, seconds from "quitting" to the end, the output, whether the file was written)."""
    tmp.mkdir()
    written = tmp / "written.txt"
    cmd = [godot, "--headless", "--audio-driver", "Dummy", "--path", str(ROOT / "client"), "--log-file", str(tmp / "godot.log")]
    cmd += ["--quit-after", "3"] if way == "quit-after" else []
    cmd += ["res://tests/quit_waiting_case.tscn", "--", way, str(written)]
    cmd += ["--slow-disk=%d" % SLOW_DISK_MS] if way in ("chunks", "tidy") else []
    out = tmp / "out.txt"
    quitting, ended = None, False
    with open(out, "wb") as f:
        p = subprocess.Popen(cmd, stdout=f, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, env=own_user_dir(user or tmp / "user"),
                             creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        until = time.monotonic() + LIMIT_S
        while time.monotonic() < until and not ended:
            ended = p.poll() is not None
            if quitting is None and b"quitting" in out.read_bytes():
                quitting = time.monotonic()
                until = quitting + 20
            time.sleep(0.05)
        if not ended:
            if sys.platform == "win32":  # the console program's child too
                subprocess.run(["taskkill", "/T", "/F", "/PID", str(p.pid)], capture_output=True)
            p.kill()
            p.wait()
    text = out.read_text(encoding="utf-8", errors="replace")
    return ended, time.monotonic() - (quitting or time.monotonic()), text, written.is_file() and written.read_text() == "whole"


def main() -> int:
    godot = check.godot_path()
    if not godot:
        print("skip: no Godot found")
        return 0
    failures = []
    tmp = pathlib.Path(tempfile.mkdtemp())

    def verdict(ok: bool, what: str, more: str = "") -> None:
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else "\n" + more[-600:]), flush=True)
        if not ok:
            failures.append(what)

    for way in WAYS:
        ended, took, out, written = run_way(godot, way, tmp / way, tmp / "chunks" / "user" if way == "chunks-read" else None)
        verdict(ended and "threads 4" in out and "SCRIPT ERROR" not in out, "%s: the program ends (%.1f s)" % (way, took), out)
        if way == "ours":
            verdict(took < OURS_S, "ours: what is of no use any more is left out", out)
            verdict(written, "ours: the file is written all the same", out)
            verdict("in flight: tasks of ours: model 40, a file 1" in out, "ours: what is in flight is named", out)
        if way == "model":
            verdict("open: read true, pictures written true" in out and "closing: read false, pictures written false" in out,
                    "model: a read under way gives up when the program closes", out)
        if way in ("chunks", "tidy"):
            verdict(took < OURS_S, "%s: closing waits for no tidying and no model read" % way, out)
        if way == "chunks-read":
            verdict("chunk 1: rv 7, tiles 1024" in out and "chunk 2: rv 9, tiles 1024" in out,
                    "chunks-read: the chunk saved at closing is whole, the earlier one beside it", out)
            verdict("old saves' files: 200" in out, "chunks-read: the other saves' chunks are all there", out)
        if way == "asks":
            verdict("the first is done" in out, "asks: the main thread answers the job it waits for", out)
        if way == "slow":
            verdict('[quit]   thread' in out and '"a slow job" for' in out and "at: its long step for" in out
                    and "waiting for a thread: never started 1" in out,
                    "slow: the log names the job, its step and what waits", out)
    safe_delete.remove_tree(tmp)
    print("all passed" if not failures else "%d failed: %s" % (len(failures), ", ".join(failures)))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
