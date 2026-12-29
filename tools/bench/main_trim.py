"""The client's main thread, every system and part per frame (lt-main-trim): a headless client on a scratch server.

    python tools/bench/main_trim.py --save <copy of a save> --at -62,-26 [--secs 60] [--settle 40] [--out <dir>]
        [--port-base 37900] [--client-arg=<switch> ...] [--label <name>]

A scratch headless Factorio 2.1 (tools/scratch_server.py: its own data folder, the worktree's bridge linked, ports
base, base+1, base+2) loads a COPY of the save; the worktree's client joins headless and muted (its own settings
file, belt_truth's low look, 60 fps cap, the test profile's Zenith pack, `--belt-engine=v1`, belt_truth's camera
straight down), the character is moved to --at, and the client sums every mark and timed part of every frame
(`--spike-log-all`, debug_overlay.gd) after --settle seconds, then quits (`--quit-probe`). The table is
<out>/spikes-all.txt; headless frame times are not the window's, so read shares.
"""

import argparse
import pathlib
import shutil
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "tools"))

PUPPET = "package.loaded['__factorio-3d-bridge__/scripts/puppet.lua'].get()"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--save", required=True)
    ap.add_argument("--at", default="-62,-26")
    ap.add_argument("--secs", type=float, default=60.0, help="seconds summed after --settle")
    ap.add_argument("--settle", type=float, default=40.0, help="seconds after the join before the sums start")
    ap.add_argument("--size", type=float, default=36.0, help="the camera's view in tiles (belt_truth's --size)")
    ap.add_argument("--port-base", type=int, default=37900)
    ap.add_argument("--out", default=str(ROOT / "art-src" / "lt-trim" / "run"))
    ap.add_argument("--label", default="")
    ap.add_argument("--godot", default="")
    ap.add_argument("--client-arg", action="append", default=[])
    ap.add_argument("--spike-ms", type=float, default=10000, help="the spike log's threshold (default: no lines)")
    ap.add_argument("--engine", default="v1", help="the client's --belt-engine (v1 or v2)")
    ap.add_argument("--bridge", action="append", default=[], help="\"<key> <value>\" sent as /f3d-bs after the join (repeatable)")
    import test_telemetry
    test_telemetry.add_turn_arguments(ap)
    a = ap.parse_args()
    test_telemetry.refuse_if_locked()
    test_telemetry.perf_turn("Main thread time by part", "main_trim", now=a.now, turn_wait=a.turn_wait)
    import belt_truth_run as R
    import scratch_server as ss
    import test_profile
    out = pathlib.Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    save = out / "save_copy.zip"
    shutil.copyfile(a.save, save)
    at = [float(v) for v in a.at.split(",")]
    base = a.port_base
    server = ss.ScratchServer(udp_port=base, game_port=base + 1, rcon_port=base + 2, save_path=save,
                              mod_dir=ROOT / "mod" / "factorio-3d-bridge")
    client = None
    try:
        t0 = time.time()
        server.start(wait_timeout=240)
        print("server up in %.0f s" % (time.time() - t0), flush=True)
        cfg = out / "settings.cfg"
        R.settings(cfg, "1920x1080", True, 60, False)
        profile = test_profile.for_tool("bare", ROOT)
        exe = R.godot_path(a.godot)
        summary = out / "spikes-all.txt"
        if summary.exists():
            summary.unlink()
        args = [exe, "--headless", "--audio-driver", "Dummy", "--path", str(ROOT / "client"),
                "--log-file", str(out / "godot.log"), "--",
                "--factorio-port=%d" % base, "--port=%d" % (base + 2), "--settings-file=%s" % cfg,
                *profile["args"], "--camera=0,85,%.2f,ortho" % (a.size / 0.65), "--sky=@0", "--server-first=off",
                "--belt-engine=%s" % a.engine, "--spike-log=%g" % a.spike_ms, "--spike-log-path=%s" % (out / "spikes.log").as_posix(),
                "--spike-log-all=%s" % summary.as_posix(), "--spike-log-all-skip=%g" % a.settle, *a.client_arg]
        (out / "client_cmd_line.txt").write_text(" ".join(args), encoding="utf-8")
        client = subprocess.Popen(args, cwd=str(ROOT), stdout=open(out / "client.out", "w", encoding="utf-8", errors="replace"),
                                  stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        t1 = time.time()
        while "client on port %d" % (base + 2) not in server.rcon("/f3d-status", timeout=10):
            if client.poll() is not None:
                raise SystemExit("FAIL: the client stopped before joining (see %s)" % (out / "client.out"))
            if time.time() - t1 > 240:
                raise SystemExit("FAIL: no join in 240 s")
            time.sleep(1)
        joined = time.time() - t1
        print("joined after %.0f s; moving to %s" % (joined, a.at), flush=True)
        server.rcon("/c __factorio-3d-bridge__ local p = %s; if p then p.teleport({%f, %f}) end" % (PUPPET, at[0], at[1]))
        for kv in a.bridge:
            print("bridge %s: %s" % (kv, server.rcon("/f3d-bs " + kv, timeout=10).strip()), flush=True)
        # The spike log opens a moment after the join: the skip counts from there.
        total = a.settle + a.secs
        print("settling %.0f s, then summing %.0f s" % (a.settle, a.secs), flush=True)
        deadline = time.time() + total + 15
        while time.time() < deadline and client.poll() is None:
            time.sleep(2)
        ups = server.rcon("/f3d-status", timeout=10).strip().splitlines()
        print("status: " + " / ".join(ups[:3]), flush=True)
    finally:
        if client is not None and client.poll() is None:
            client.terminate()
            try:
                client.wait(timeout=20)
            except subprocess.TimeoutExpired:
                client.kill()
        server.cleanup()
    print("summary: %s" % (out / "spikes-all.txt"), flush=True)


if __name__ == "__main__":
    import test_telemetry
    test_telemetry.run_main(main)
