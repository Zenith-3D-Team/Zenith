"""Starts and quits the windowed client many times and times each shutdown (exit hangs).

    python tools/quit_soak.py --godot <godot.exe> --factorio-port 34200 --port 34201 --runs 30 [--safe]

Each run starts the client connected to a running server (or the mock), lets it play for a random
number of seconds (--min/--max), and quits through `--quit-probe`, which leaves the exit guard out,
so a shutdown that never ends shows: a run still alive --hang seconds after it began quitting is
counted as hung and killed. `--safe` runs Godot's renderer on the main thread (`--render-thread
safe`) to compare with the separate render thread. Also counts script errors and the engine's
errors while playing (not the leak reports Godot prints at exit). Prints a summary and writes every
run to --out (JSON).

--fresh gives every run an empty user folder of its own (no shader or pipeline cache: every start is cold, but for what
the graphics driver keeps itself), with the thread settings a second start of Zenith would have. --settle off quits as
before `client/scripts/world/workers.gd`. A run that hangs leaves, beside --out, `hang-<n>/`: the whole output, the
threads by name with what each waits for and the processor time it used in a second, and with --dump a small
memory dump (every thread's stack; it holds that PC's paths, so it stays on that PC).

The client (`client` under the current folder, as --path client) runs "as shipped" by default
(tools/test_profile.py: the Zenith pack, the release's add-ons; --profile bare or --bare: built-in packs, no
add-ons); the profile's line is printed and kept in --out ("profile").
"""

import argparse
import ctypes
import json
import os
import pathlib
import random
import re
import subprocess
import sys
import tempfile
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import frame_cap  # noqa: E402
import owner_game  # noqa: E402
import safe_delete  # noqa: E402
import test_profile  # noqa: E402
import test_telemetry  # noqa: E402

EXIT_NOISE = re.compile(r"Unreferenced static string|were leaked|leaked at exit|still in use at exit|Pages in use exist|"
                        r"ObjectDB instances|RID allocations|^\s+at: ")


def fresh_env(args, n):
    """An environment with an empty user folder; Zenith's own engine settings in it, as its first start writes them."""
    home = pathlib.Path(tempfile.gettempdir(), "zenith-quit-soak", "fresh")
    if home.exists():
        safe_delete.remove_tree(home)
    user = home / "Godot" / "app_userdata" / "Zenith"
    user.mkdir(parents=True)
    (home / "local").mkdir()
    cores = os.cpu_count() or 4
    threads = args.worker_threads or (1 if cores <= 2 else min(max(cores - max(2, cores // 3), 1), 16))
    (user / "engine.cfg").write_text("[rendering]\n\ndriver/threads/thread_model=%d\n\n[threading]\n\nworker_pool/max_threads=%d\n"
                                     % (1 if args.safe else 2, threads), encoding="utf-8")
    return {**os.environ, "APPDATA": str(home), "LOCALAPPDATA": str(home / "local")}


def threads_of(pid):
    """The threads of a Windows process: id, name, state, what it waits for, processor time in ms."""
    ask = ("(Get-Process -Id %d).Threads | ForEach-Object { '{0}|{1}|{2}|{3}' -f $_.Id, $_.ThreadState, "
           "$(if ($_.ThreadState -eq 'Wait') { $_.WaitReason }), [int]$_.TotalProcessorTime.TotalMilliseconds }" % pid)
    got = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", ask], capture_output=True, text=True,
                         creationflags=0x08000000).stdout
    k = ctypes.windll.kernel32
    k.OpenThread.restype = ctypes.c_void_p
    out = {}
    for line in got.splitlines():
        tid, state, why, ms = line.strip().split("|")
        name = ctypes.c_wchar_p()
        handle = k.OpenThread(0x0800, False, int(tid))  # THREAD_QUERY_LIMITED_INFORMATION
        if handle:
            k.GetThreadDescription(ctypes.c_void_p(handle), ctypes.byref(name))
            k.CloseHandle(ctypes.c_void_p(handle))
        out[int(tid)] = (name.value or "", state, why, int(ms))
    return out


def dump(pid, path):
    """A memory dump of our own hung client, with every thread's stack."""
    k, d = ctypes.windll.kernel32, ctypes.windll.dbghelp
    k.OpenProcess.restype = ctypes.c_void_p
    handle = ctypes.c_void_p(k.OpenProcess(0x0410, False, pid))  # query, read
    import msvcrt
    with open(path, "wb") as f:
        ok = d.MiniDumpWriteDump(handle, pid, ctypes.c_void_p(msvcrt.get_osfhandle(f.fileno())), 0x1000, None, None, None)
    k.CloseHandle(handle)
    return bool(ok)


def godot_child(pid):
    """The client itself: the console program (…_console.exe) only starts it."""
    got = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command",
                          "(Get-CimInstance Win32_Process -Filter 'ParentProcessId=%d' | Where-Object Name -like '*godot*').ProcessId" % pid],
                         capture_output=True, text=True, creationflags=0x08000000).stdout.split()
    return int(got[0]) if got else pid


def look_at_hang(args, pid, lines, n):
    """What can be seen of a client that doesn't end, in hang-<n>/ beside --out."""
    folder = pathlib.Path(args.out).resolve().parent / ("hang-%d" % n) if args.out else pathlib.Path(tempfile.gettempdir(), "zenith-quit-soak", "hang-%d" % n)
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "output.txt").write_text("\n".join(l for _, l in lines), encoding="utf-8")
    for _, l in lines[-12:]:
        print("     | " + l, flush=True)
    if sys.platform != "win32":
        return
    try:
        pid = godot_child(pid)
        before = threads_of(pid)
        time.sleep(1.0)
        rows = ["%6d  %-28s %-10s %-18s %5d ms, %4d ms in the last second" % (t, name, state, why, ms, ms - before.get(t, (0, 0, 0, ms))[3])
                for t, (name, state, why, ms) in sorted(threads_of(pid).items())]
        (folder / "threads.txt").write_text("\n".join(rows), encoding="utf-8")
        if args.dump:
            print("     dump written" if dump(pid, folder / "client.dmp") else "     no dump: error %d" % ctypes.GetLastError(), flush=True)
    except Exception as e:  # looking never ends the soak
        print("     couldn't look at the threads: %r" % e, flush=True)
    print("     what it looked like: %s" % folder, flush=True)


def build_cmd(args, seconds, profile):
    cmd = [args.godot] + (["--headless", "--audio-driver", "Dummy"] if args.headless else [])
    if args.safe:
        cmd += ["--render-thread", "safe"]
    # its own log (the temp folder), not the player's user://logs/, which these quick runs would rotate away
    cmd += ["--path", "client", "--log-file", os.path.join(tempfile.gettempdir(), "zenith-quit-soak", "godot.log"), "--", f"--factorio-port={args.factorio_port}", f"--port={args.port}",
            f"--settings-file={args.settings_file}"] + list(profile["args"]) + [f"--quit-probe={seconds:.1f}", f"--quit-settle={args.settle}"] + args.client_arg
    return cmd


def run_once(args, seconds, profile, n=1):
    cmd = args.cap.apply(build_cmd(args, seconds, profile))
    start = time.monotonic()
    proc = owner_game.open_window(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
                                  env=fresh_env(args, n) if args.fresh else None)
    lines = []
    quit_at = [None]

    def read():
        for line in proc.stdout:
            lines.append((time.monotonic(), line.rstrip("\n")))
            if line.startswith("QUITPROBE quitting") and quit_at[0] is None:
                quit_at[0] = time.monotonic()

    reader = threading.Thread(target=read, daemon=True)
    reader.start()
    hung = False
    while proc.poll() is None:
        now = time.monotonic()
        if quit_at[0] is not None and now - quit_at[0] > args.hang:
            hung = True
            look_at_hang(args, proc.pid, list(lines), n)
            break
        if quit_at[0] is None and now - start > seconds + args.startup_limit:
            break  # never got to quitting (once it quits, only --hang counts)
        time.sleep(0.1)
    killed = proc.poll() is None  # by this tool: its exit code (1) then says nothing
    if killed:
        subprocess.run(["taskkill", "/F", "/T", "/PID", str(proc.pid)], capture_output=True)
        proc.wait()
    reader.join(timeout=5)
    end = time.monotonic()
    quitting = [t for t, l in lines if l.startswith("QUITPROBE quitting")]
    errors = []
    in_shutdown = False
    for i, (t, l) in enumerate(lines):
        if l.startswith("QUITPROBE quitting"):
            in_shutdown = True
        if ("ERROR" in l or "SCRIPT ERROR" in l) and not EXIT_NOISE.search(l):
            # with where it came from: Godot's "at:" line and the script backtrace's first frame
            where = " | ".join(x.strip() for _, x in lines[i + 1:i + 4] if x.strip().startswith(("at:", "[0]", "GDScript")))
            errors.append(("exit " if in_shutdown else "") + l.strip()[:300] + (" @ " + where if where else ""))
    return {
        "seconds": seconds,
        "quit_line": next((l for t, l in lines if l.startswith("QUITPROBE quitting")), ""),
        "queue_line": next((l for t, l in lines if l.startswith("QUITPROBE pipelines")), ""),
        "settle_line": next((l for t, l in lines if l.startswith("[quit]") and "worker threads" in l), ""),
        "reached_quit": bool(quitting),
        "exit_s": round(end - quitting[0], 2) if quitting else None,
        "hung": hung,
        "killed": killed,
        "code": proc.returncode,
        "errors": errors,
    }


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--godot", required=True)
    p.add_argument("--factorio-port", type=int, default=34200)
    p.add_argument("--port", type=int, default=34201)
    p.add_argument("--settings-file", default="user://quit-soak.cfg")
    p.add_argument("--runs", type=int, default=20)
    p.add_argument("--min", type=float, default=8.0, help="shortest play before quitting, seconds")
    p.add_argument("--max", type=float, default=40.0)
    p.add_argument("--hang", type=float, default=15.0, help="seconds after quitting that count as a hang")
    p.add_argument("--startup-limit", type=float, default=90.0, help="seconds a start may take, on top of the play")
    p.add_argument("--safe", action="store_true", help="the renderer on the main thread (--render-thread safe)")
    p.add_argument("--fresh", action="store_true", help="an empty user folder for every run (cold)")
    p.add_argument("--worker-threads", type=int, default=0, help="with --fresh: Godot's worker threads (default: Zenith's own rule)")
    p.add_argument("--settle", choices=("on", "off"), default="on", help="off: quit as before workers.gd")
    p.add_argument("--dump", action="store_true", help="a memory dump of a client that hangs (Windows)")
    p.add_argument("--client-arg", action="append", default=[], help="one more argument for the client")
    p.add_argument("--headless", action="store_true", help="no window (compiles no pipelines)")
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--out")
    test_profile.add_arguments(p)
    frame_cap.add_argument(p, "logic")
    args = p.parse_args()
    args.cap = frame_cap.choose("logic", args.fps_cap)
    test_telemetry.refuse_if_locked()
    owner_game.refuse()
    profile = test_profile.for_tool(test_profile.chosen(args), os.getcwd())
    print(profile["line"], flush=True)
    rnd = random.Random(args.seed)
    runs = []
    for i in range(args.runs):
        r = run_once(args, rnd.uniform(args.min, args.max), profile, i + 1)
        runs.append(r)
        print(f"run {i + 1}/{args.runs}: play {r['seconds']:.1f} s, exit {r['exit_s']} s, hung {r['hung']}, "
              f"code {'none, killed by this tool' if r['killed'] else r['code']}, errors {len(r['errors'])} | {r['quit_line']} | {r['queue_line']} | {r['settle_line']}", flush=True)
        for e in r["errors"][:5]:
            print("    ", e, flush=True)
    exits = sorted(r["exit_s"] for r in runs if r["exit_s"] is not None and not r["hung"])
    summary = {
        "mode": "safe" if args.safe else "separate",
        "fresh": args.fresh,
        "settle": args.settle,
        "queue_waiting": sum("queue: WAITING" in r["queue_line"] for r in runs),
        "hung_and_queue_waiting": sum(r["hung"] and "queue: WAITING" in r["queue_line"] for r in runs),
        "runs": len(runs),
        "hung": sum(r["hung"] for r in runs),
        "never_quit": sum(not r["reached_quit"] for r in runs),
        "with_errors": sum(bool(r["errors"]) for r in runs),
        "exit_s_median": exits[len(exits) // 2] if exits else None,
        "exit_s_max": exits[-1] if exits else None,
        "profile": profile["line"],
        "frame_cap": args.cap.text(),
    }
    print(args.cap.result(log=os.path.join(tempfile.gettempdir(), "zenith-quit-soak", "godot.log"), no_ups="no game"), flush=True)
    print("QUIT SOAK", json.dumps(summary), flush=True)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as f:
            json.dump({"summary": summary, "runs": runs}, f, indent=1)
    return 1 if summary["hung"] else 0


if __name__ == "__main__":
    sys.exit(main())
