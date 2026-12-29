#!/usr/bin/env python3
"""What a frame cap does to a measurement: one build, one session, the caps taking turns (a window, about 8 minutes).

    python tools/bench/fps_caps/compare.py --save <bus save.zip> --out <dir> [--rounds 4] [--belts A]
    python tools/bench/fps_caps/compare.py --analyze <dir>       (the tables of a kept run again, no window)

A scratch server on a copy of the save, the client muted at 1920x1080 as shipped (tools/test_profile.py). The driver
add-on walks the same four-leg loop for each of: V-Sync on without a cap (what a fresh settings file gives), no limit
at all, 120 and 60; and each of these again with a known extra load (+1 ms on the main thread, a finer 3D picture).
Every second round runs backwards, so a slow drift of the PC doesn't land on one of them. Meanwhile the card's clock and
power (nvidia-smi) and both processes' processor time are sampled. The tables then say which numbers see the known load.
--belts <stations>: after it, tools/belt_truth.py at the old default (60) and at `auto` on the same build.

Takes the shared window lock. Doesn't start, and stops at once, when the owner is in a game (tools/owner_game.py).
"""
from __future__ import annotations

import argparse
import ctypes
import json
import os
import pathlib
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import time

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import owner_game  # noqa: E402

CAPS = [("V-Sync only", 0, True), ("no limit", 0, False), ("120", 120, False), ("60", 60, False)]
LOADS = [("base", 0.0, 1.0), ("+load", 1.0, 1.15)]  # (busy ms on the main thread, render scale)
PUPPET = "package.loaded['__factorio-3d-bridge__/scripts/puppet.lua'].get()"
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def plan(rounds):
    """The segments in order. Every second round is the one before it backwards (no cap ... 60, 60 ... no cap), so a PC that
    gets warmer or busier weighs the same on every cap."""
    out = []
    for r in range(rounds):
        turn = 2 * (r // 2) % len(CAPS)
        one = [{"name": name, "load": load, "cap": cap, "vsync": vsync, "busy_ms": busy, "scale": scale, "round": r}
               for name, cap, vsync in CAPS[turn:] + CAPS[:turn] for load, busy, scale in LOADS]
        out += one if r % 2 == 0 else one[::-1]
    return out


def cpu_seconds(pid):
    """A process's processor time so far (user and system), s."""
    from ctypes import wintypes as wt
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.OpenProcess.restype = wt.HANDLE
    k.GetProcessTimes.argtypes = [wt.HANDLE] + [ctypes.POINTER(ctypes.c_ulonglong)] * 4
    k.CloseHandle.argtypes = [wt.HANDLE]
    h = k.OpenProcess(0x1000, False, pid)
    if not h:
        return None
    t = [ctypes.c_ulonglong() for _ in range(4)]
    ok = k.GetProcessTimes(h, *[ctypes.byref(x) for x in t])
    k.CloseHandle(h)
    return (t[2].value + t[3].value) / 1e7 if ok else None


class Watch(threading.Thread):
    """Samples the card and the processes every second into samples.jsonl."""

    def __init__(self, path, pids):
        super().__init__(daemon=True)
        self.path, self.pids, self.end = path, pids, threading.Event()

    def run(self):
        with open(self.path, "w", encoding="utf-8") as f:
            while not self.end.wait(1.0):
                rec = {"unix": time.time()}
                for name, pid in self.pids.items():
                    rec[name] = cpu_seconds(pid)
                try:
                    r = subprocess.run(["nvidia-smi", "--query-gpu=clocks.gr,power.draw,utilization.gpu", "--format=csv,noheader,nounits"],
                                       capture_output=True, text=True, timeout=5, creationflags=NO_WINDOW)
                    rec["mhz"], rec["watt"], rec["gpu_pct"] = [float(x) for x in r.stdout.strip().splitlines()[0].split(",")]
                except (OSError, ValueError, IndexError, subprocess.TimeoutExpired):
                    pass
                f.write(json.dumps(rec) + "\n")
                f.flush()


def frames_session(a, out):
    import belt_truth_run as R
    import scratch_server
    import test_profile
    save = out / "save.zip"
    shutil.copyfile(a.save, save)
    todo = plan(a.rounds)
    if a.try_stop:
        todo[0]["cap"], todo[0]["vsync"] = 20, False
    (out / "plan.json").write_text(json.dumps(todo), encoding="utf-8")
    exe = R.godot_exe(a.godot)
    profile = test_profile.for_tool(test_profile.chosen(a), ROOT, extra_addons=[HERE / "driver"])
    print(profile["line"], flush=True)
    settings = out / "settings.cfg"
    settings.write_text('[graphics]\n\nwindow_mode="windowed"\nresolution="1920x1080"\n\n[meta]\n\naddons_off_by_default=true\n', encoding="utf-8")
    client = watch = None
    server = scratch_server.ScratchServer(save_path=save, udp_port=a.port, game_port=a.port + 1, rcon_port=a.port + 2)
    try:
        server.start(wait_timeout=180)
        for _ in range(2):
            server.rcon("/sc rcon.print(1)")
        # (--dry: no window; the render thread on its own, as the player's client has it)
        cmd = [exe, "--path", str(ROOT / "client"), *(["--headless", "--render-thread", "separate"] if a.dry else []), "--audio-driver", "Dummy", "--log-file", str((out / "godot.log").resolve()), "--print-fps", "--",
               "--factorio-port=%d" % a.port, "--port=%d" % (a.port + 3), "--settings-file=%s" % settings, *profile["args"], "--sky=@0",
               "--caps-plan=%s" % (out / "plan.json").as_posix(), "--caps-out=%s" % (out / "segments.jsonl").as_posix(),
               "--caps-warm=%g" % a.warm, "--caps-leg=%g" % a.leg]
        client = (subprocess.Popen if a.dry else owner_game.open_window)(cmd, cwd=str(ROOT), stdout=open(out / "client.out", "w", encoding="utf-8", errors="replace"),
                                  stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                  **({"creationflags": NO_WINDOW} if a.dry else {}))
        watch = Watch(out / "samples.jsonl", {"client_s": client.pid, "server_s": server.proc.pid})
        t0 = time.time()
        while "client on port %d" % (a.port + 3) not in server.rcon("/f3d-status"):
            if client.poll() is not None or time.time() - t0 > 180:
                raise SystemExit("FAIL: the client didn't join (see client.out)")
            time.sleep(1)
        # (the console build starts the real client as its child: its processor time is what counts)
        kids = [p for p, parent, _e in owner_game.processes() if parent == client.pid]
        watch.pids["client_s"] = kids[0] if kids else client.pid
        watch.start()
        server.rcon("/sc __factorio-3d-bridge__ local p=%s if p then p.teleport({%s}, 'nauvis') end" % (PUPPET, a.at))
        print("joined after %.0f s; %d segments of %.0f s" % (time.time() - t0, len(todo), a.leg * 4 + 2), flush=True)
        client.wait(timeout=a.warm + len(todo) * (a.leg * 4 + 4) + 180)
    finally:
        if watch is not None:
            watch.end.set()
        if client is not None and client.poll() is None:
            subprocess.run(["taskkill", "/PID", str(client.pid), "/T", "/F"], capture_output=True, creationflags=NO_WINDOW)
        server.cleanup()
        save.unlink(missing_ok=True)
        for auto in out.glob("_autosave*.zip"):  # (the scratch server's own, beside its save)
            auto.unlink(missing_ok=True)
    said = (out / "client.out").read_text(encoding="utf-8", errors="replace")
    done = len((out / "segments.jsonl").read_text(encoding="utf-8").splitlines())
    waits = said.count("causing RenderingServer synchronizations")
    if "[fps-caps] INVALID" in said or waits > 20 or done < len(todo):
        raise SystemExit("INVALID: %d of %d segments, %d reads that waited for the render thread (see client.out)" % (done, len(todo), waits))


def pct(xs, q):
    s = sorted(xs)
    return s[min(len(s) - 1, int(len(s) * q))] if s else float("nan")


def analyze(out):
    segs = [json.loads(line) for line in (out / "segments.jsonl").read_text(encoding="utf-8").splitlines() if line.strip()]
    samples = [json.loads(line) for line in (out / "samples.jsonl").read_text(encoding="utf-8").splitlines() if line.strip()]
    rows = []
    for s in segs:
        got = [x for x in samples if s["from"] <= x["unix"] <= s["to"]]

        def rate(key):
            v = [(x["unix"], x[key]) for x in got if x.get(key) is not None]
            return (v[-1][1] - v[0][1]) / (v[-1][0] - v[0][0]) if len(v) > 1 else float("nan")

        def mean(key):
            v = [x[key] for x in got if key in x]
            return statistics.fmean(v) if v else float("nan")
        f = s["frames"]
        rows.append({"name": s["name"], "load": s["load"], "round": s["round"], "fps": len(f) / s["secs"], "ups": s["ups"], "p50": pct(f, .5), "p99": pct(f, .99),
                     "max": max(f), "over16": 100.0 * sum(x > 16.7 for x in f) / len(f), "over20.8": 100.0 * sum(x > 20.83 for x in f) / len(f),
                     "main": s["main_cpu_ms"], "rcpu": pct(s["render_cpu"], .5), "gpu": pct(s["gpu"], .5), "gpu99": pct(s["gpu"], .99),
                     "client_cores": rate("client_s"), "server_cores": rate("server_s"), "mhz": mean("mhz"), "watt": mean("watt"),
                     "vsync": s["vsync_now"], "hz": s["screen_hz"]})
    (out / "rows.json").write_text(json.dumps(rows, indent=1), encoding="utf-8")
    cols = ("fps", "ups", "p50", "p99", "max", "over16", "over20.8", "main", "rcpu", "gpu", "gpu99", "client_cores", "server_cores", "mhz", "watt")
    lines = ["screen %.0f Hz; each cell: median (lowest-highest of the rounds)" % rows[0]["hz"], "",
             "| limit | load | " + " | ".join(cols) + " |", "|" + "---|" * (len(cols) + 2)]
    med = {}
    for name, _c, _v in CAPS:
        for load, _b, _s in LOADS:
            rs = [r for r in rows if r["name"] == name and r["load"] == load]
            if not rs:
                continue
            med[name, load] = {c: statistics.median(r[c] for r in rs) for c in cols}
            lines.append("| %s | %s | " % (name, load) + " | ".join("%.4g (%.4g-%.4g)" % (med[name, load][c], min(r[c] for r in rs), max(r[c] for r in rs)) for c in cols) + " |")
    lines += ["", "The known load (+%.0f ms on the main thread, 3D picture x%.2f): with load less without, and in brackets the widest spread between "
              "rounds without load. A number sees the load when the first is well over the second." % (LOADS[1][1], LOADS[1][2]), "",
              "| limit | " + " | ".join(("p50", "p99", "main", "rcpu", "gpu")) + " |", "|" + "---|" * 6]
    for name, _c, _v in CAPS:
        if (name, "+load") not in med or (name, "base") not in med:
            continue
        cells = []
        for c in ("p50", "p99", "main", "rcpu", "gpu"):
            rs = [r[c] for r in rows if r["name"] == name and r["load"] == "base"]
            cells.append("%+.2f (%.2f)" % (med[name, "+load"][c] - med[name, "base"][c], max(rs) - min(rs)))
        lines.append("| %s | " % name + " | ".join(cells) + " |")
    text = "\n".join(lines)
    (out / "table.md").write_text(text + "\n", encoding="utf-8")
    print(text)


# belt_truth.py's window run under the lock this command holds already.
HELD = ("import sys; sys.path.insert(0, sys.argv.pop(1)); import belt_truth_run as R; lock = R.WindowLock(); lock.held = True; "
        "R.HELD_LOCK[0] = lock; sys.exit(R.main())")


def numpy_python() -> str:
    """The Python belt_truth would start itself again with when this one has no numpy: a second start doesn't know that
    the lock is held already, and waits for it."""
    import belt_truth_compare as C
    import belt_truth_run as R
    venv = [R.main_checkout().joinpath(*p) for p in ((".venv", "Scripts", "python.exe"), (".venv", "bin", "python"))]
    return sys.executable if C.USE_NP else next((str(v) for v in venv if v.exists()), sys.executable)


def belts(a, out) -> int:
    """How many of the two runs gave no result (belt_truth's exit 1 is a FAIL, which is one)."""
    lost = 0
    for name, cap in (("old-60", "60"), ("auto", "auto")):
        d = out / ("belts-" + name)
        p = subprocess.Popen([numpy_python(), "-c", HELD, str(ROOT / "tools"), "--stations", a.belts, "--fps-cap", cap, "--out", str(d),
                              "--record-s", "15", "--port-base", str(a.port + 10), "--spike-log", "off"], cwd=str(ROOT), creationflags=NO_WINDOW,
                             stdout=open(out / ("belts-%s.log" % name), "w", encoding="utf-8", errors="replace"), stderr=subprocess.STDOUT)
        if p.wait() == owner_game.EXIT_NOT_RUN:  # (belt_truth watches for the owner's game itself)
            raise SystemExit(owner_game.EXIT_NOT_RUN)
        ran = d.is_dir() and any(d.rglob("run.json"))
        lost += not ran
        print("belts %s: exit %s%s" % (name, p.returncode, "" if ran else "; NOT RUN, see belts-%s.log" % name), flush=True)
    return lost


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--save", default="")
    ap.add_argument("--out", default="")
    ap.add_argument("--at", default="-62,-26", help="where the walk starts, on nauvis (the bus)")
    ap.add_argument("--rounds", type=int, default=4)
    ap.add_argument("--warm", type=float, default=35.0)
    ap.add_argument("--leg", type=float, default=2.5)
    ap.add_argument("--port", type=int, default=36640)
    ap.add_argument("--godot", default="")
    ap.add_argument("--belts", default="", help="belt_truth stations to run after it, e.g. A")
    ap.add_argument("--skip-frames", action="store_true", help="only --belts")
    ap.add_argument("--analyze", default="")
    ap.add_argument("--dry", action="store_true", help="one round without a window: tries the driver, measures nothing")
    ap.add_argument("--try-stop", action="store_true", help="the first segment at 20 fps: the run must stop there as INVALID")
    ap.add_argument("--lock-wait", type=float, default=600.0)
    import test_profile
    test_profile.add_arguments(ap)
    a = ap.parse_args()
    if a.analyze:
        analyze(pathlib.Path(a.analyze))
        return 0
    if a.dry:
        a.rounds, a.warm, a.belts = 1, min(a.warm, 10.0), ""
    if not a.out or not (a.save or a.skip_frames):
        ap.error("--save and --out are needed")
    import belt_truth_run as R
    import test_telemetry
    test_telemetry.refuse_if_locked()
    keep = pathlib.Path(a.out).resolve()
    keep.mkdir(parents=True, exist_ok=True)
    owner_game.refuse()
    # The client waits for its log's writes: with the run folder on a hard disk its frames froze for up to 1.3 s, so
    # everything is written to the PC's temporary folder and copied to --out at the end, however the run ends.
    out = pathlib.Path(tempfile.mkdtemp(prefix="fps-caps-"))
    try:
        return measure(a, out, R)
    finally:
        shutil.copytree(out, keep, dirs_exist_ok=True)
        shutil.rmtree(out, ignore_errors=True)
        print("kept in %s" % keep, flush=True)


def measure(a, out, R):
    R.ensure_import(R.godot_path(a.godot))  # (before the lock: a fresh worktree's import has no window)
    lock = R.WindowLock(owner="frame caps comparison", wait=a.lock_wait)
    if a.dry:
        frames_session(a, out)
        analyze(out)
        return 0
    lost = 0
    lock.acquire()  # (one hold for all of it: nobody's run in between)
    try:
        if not a.skip_frames:
            frames_session(a, out)
        if a.belts:
            lost = belts(a, out)
    finally:
        lock.release()
    if not a.skip_frames:
        analyze(out)
    return 1 if lost else 0


if __name__ == "__main__":
    sys.exit(main())
