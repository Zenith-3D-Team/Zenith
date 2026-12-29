"""tools/belt_truth.py's window run: real Factorio and the windowed client, what is drawn against the game.

    python tools/belt_truth.py [--size 36] [--window 1920x1080] [--fps-cap 120] [--priority below] [--record-s 25] [--settle 12] [--stations A,B]
        [--client-arg=<switch> ...] [--bridge "<name> <value>" ...] [--out <dir>] [--keep-data]
        [--parallel-import on|off] [--client-early on|off]
    python tools/belt_truth.py --compare "<client switches A>" "<client switches B>"   (two runs, side by side)
    python tools/belt_truth.py --save <copy of a save> --at x,y [--surface nauvis] [--size 36]
    python tools/belt_truth.py --analyze <run dir>     (the report of a kept run again, no window)
    python tools/belt_truth.py --release               (the belts' release test, belt_truth_release.py: red means no release)
    python tools/belt_truth.py --judge <run dir>       (a kept run judged as the release test judges it)

A scratch headless Factorio 2.1 (its own data folder, the worktree's bridge linked, ports 36900 UDP, 36901 game,
36902 RCON; the client's UDP port is 36902 too, UDP beside RCON's TCP) builds the test track
(tools/belt_truth_track.py) on a fresh flat map; the worktree's client runs in a window (muted, its own settings
file, the run's log file, the camera straight down over the station, noon held), joins, and logs every frame what
it draws (--belt-truth-log). At each station the character stands still, the view settles, the game records every
item on every lane in the station's regions every tick, and the client is told to save screenshots every few
seconds (and a burst of frames when a packed row shows a gap). Then both stop, and the comparison
(tools/belt_truth_compare.py) prints a table per region with a PASS/FAIL; the exit code is 1 on FAIL.

Start-up (each run prints `[phases]` and keeps them in run.json as `phases_s`; measured: the map and track take
about 4 s, a fresh worktree's import 43 s, the client's boot to its join 14 s, the first view's load 18 s):
  --parallel-import on (default; off = the client's import after the track is built): a fresh worktree's `godot
    --import` runs while the scratch server starts and the track builds.
  --fast-analysis auto (default; on / off): the comparison with numpy (the main checkout's venv), 7-10x faster than pure
    Python (a 5-station track run: 23 s against 161 s, longer than the run itself); auto = on for the track, off for
    --save runs, whose rows differ a little with numpy.
  --lock-hold run (default; each = per run, as before): a --repeat/--compare command keeps the window lock across its runs.
  --client-early on (off is the default: the client starts after the server and the track are up; on saves 2-6 s but was not shown harmless to packed-row holes): the client starts as
    the server process does and its boot overlaps the server's start/load (a --save base loads for a while); it joins
    when it is up. Not used with --bridge options (they must be set before the join) or for --compare/--repeat runs
    that change nothing of this. Every run still starts a new server and a new client, so each starts cold from the
    same state: a built track is not kept (it cost 0.2 s) and nothing is reused between runs.

Before any server or window it takes art-src/alt/runs/window.lock (exclusive create, the branch inside; another
owner's lock is waited for while its processes live, up to --lock-wait s), and deletes it at the end.
"""

import argparse
import collections
import copy
import json
import math
import os
import pathlib
import re
import shlex
import shutil
import subprocess
import sys
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import belt_truth_compare as C  # noqa: E402
import belt_truth_session as S  # noqa: E402
import belt_truth_track as T  # noqa: E402
import frame_cap  # noqa: E402
import owner_game  # noqa: E402
import run_folder  # noqa: E402

C.LONE_REGIONS.update(T.LONE)  # (the Z-drop loop: gated on lone items vanishing)

PORTS = (36900, 36901, 36902)  # UDP (bridge), game, RCON (TCP); the client's UDP is PORTS[2]
CLIENT_PORT = 36902


def set_ports(base):
    """The scratch ports from a base: UDP (bridge) base, game base+1, RCON and the client's UDP base+2."""
    global PORTS, CLIENT_PORT
    PORTS = (base, base + 1, base + 2)
    CLIENT_PORT = base + 2


PUPPET = "package.loaded['__factorio-3d-bridge__/scripts/puppet.lua'].get()"
BRANCH = "tools/belt-truth"


def main_checkout():
    try:
        common = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                capture_output=True, text=True).stdout.strip()
        return pathlib.Path(common).parent if common else ROOT
    except OSError:
        return ROOT


LOCK = main_checkout() / "art-src" / "alt" / "runs" / "window.lock"


# --- the shared window lock ------------------------------------------------------------------------------

if os.name == "nt":
    import ctypes
    from ctypes import wintypes

    _K32 = ctypes.WinDLL("kernel32", use_last_error=True)
    _K32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    _K32.OpenProcess.restype = wintypes.HANDLE
    _K32.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    _K32.WaitForSingleObject.restype = wintypes.DWORD
    _K32.GetExitCodeProcess.argtypes = [wintypes.HANDLE, ctypes.POINTER(wintypes.DWORD)]
    _K32.GetExitCodeProcess.restype = wintypes.BOOL
    _K32.CloseHandle.argtypes = [wintypes.HANDLE]
    _K32.CloseHandle.restype = wintypes.BOOL
    _WIN_SYNC_QUERY = 0x00101000  # SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION
    _WIN_QUERY_LIMITED = 0x1000
    _WIN_WAIT_TIMEOUT = 0x00000102
    _WIN_STILL_ACTIVE = 259
    _WIN_ACCESS_DENIED = 5


def pid_alive(pid):
    """Fast check whether process `pid` is currently running."""
    if pid <= 0:
        return False
    if os.name == "nt":
        h = _K32.OpenProcess(_WIN_SYNC_QUERY, False, pid)
        if h:
            try:
                return _K32.WaitForSingleObject(h, 0) == _WIN_WAIT_TIMEOUT
            finally:
                _K32.CloseHandle(h)
        if ctypes.get_last_error() == _WIN_ACCESS_DENIED:
            return True
        h = _K32.OpenProcess(_WIN_QUERY_LIMITED, False, pid)
        if h:
            try:
                code = wintypes.DWORD()
                return bool(_K32.GetExitCodeProcess(h, ctypes.byref(code))) and code.value == _WIN_STILL_ACTIVE
            finally:
                _K32.CloseHandle(h)
        return ctypes.get_last_error() == _WIN_ACCESS_DENIED
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False


def log_line_with(line, key):
    """The parsed draw-log line when it has `key` (Godot writes the keys sorted, so `key` is not at the line's start:
    {"f":0,"restart":true}), else None."""
    if ('"%s"' % key) not in line:
        return None
    try:
        d = json.loads(line)
    except ValueError:
        return None
    return d if isinstance(d, dict) and key in d else None


class WindowLock:
    """art-src/alt/runs/window.lock: created exclusively, "<branch> pid <n>" inside; a lock whose pid is gone is
    stale and removed; a live one is waited for (polling 10 s), up to `wait` s."""

    def __init__(self, path=LOCK, owner=BRANCH, wait=600.0, poll=10.0):
        self.path, self.owner, self.wait, self.poll, self.held = pathlib.Path(path), owner, wait, poll, False

    def _create_lock(self, payload: bytes, tmp: pathlib.Path) -> bool:
        """Atomically creates `self.path` with `payload` if absent; returns True when created."""
        try:
            os.link(str(tmp), str(self.path))
            return True
        except FileExistsError:
            return False
        except OSError:
            pass
        try:
            fd = os.open(str(self.path), os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        except FileExistsError:
            return False
        try:
            os.write(fd, payload)
        finally:
            os.close(fd)
        return True

    def _take_stale(self, text=""):
        """Removes the lock if it still names only dead pids. The file is first RENAMED to a name of our own, which
        only one waiter can win (the others get FileNotFoundError); what we hold is then re-read, so a fresh lock that
        another waiter created in between is put back instead of deleted. True when a stale lock was removed."""
        mine = self.path.with_name("%s.stale.%d.%s" % (self.path.name, os.getpid(), os.urandom(4).hex()))
        try:
            os.replace(str(self.path), str(mine))
        except OSError:
            return False  # gone (someone else removed it) or not movable: look again
        try:
            moved = mine.read_text(errors="replace")
        except OSError:
            moved = ""
        pids = [int(w) for w in moved.replace("\n", " ").split() if w.isdigit()]
        if pids and not any(pid_alive(p) for p in pids):
            mine.unlink(missing_ok=True)
            print("window lock: stale (%s), removed" % moved.strip(), flush=True)
            return True
        try:  # a live (or just-written, still empty) lock: give it back; never overwrite a newer one
            os.rename(str(mine), str(self.path))
        except OSError:
            mine.unlink(missing_ok=True)
        return False

    def acquire(self):
        t0 = time.time()
        self.path.parent.mkdir(parents=True, exist_ok=True)
        payload = ("%s pid %d\n" % (self.owner, os.getpid())).encode()
        tmp = self.path.with_name(".%s.tmp.%d.%s" % (self.path.name, os.getpid(), os.urandom(4).hex()))
        tmp.write_bytes(payload)
        try:
            while True:
                if self._create_lock(payload, tmp):
                    self.held = True
                    return
                try:
                    text = self.path.read_text(errors="replace")
                except FileNotFoundError:
                    continue  # lock was just released or moved by another waiter
                except OSError:
                    if time.time() - t0 > self.wait:
                        raise SystemExit("window lock unreadable for over %.0f s: try again later" % self.wait)
                    time.sleep(min(0.002, self.poll))
                    continue
                if not text.strip():
                    if time.time() - t0 > self.wait:
                        raise SystemExit("window lock held by %r for over %.0f s: try again later" % (text.strip(), self.wait))
                    time.sleep(min(0.002, self.poll))
                    continue
                pids = [int(w) for w in text.replace("\n", " ").split() if w.isdigit()]
                if pids and not any(pid_alive(p) for p in pids):
                    if not self._take_stale(text):
                        time.sleep(min(0.001, self.poll))
                    continue
                if time.time() - t0 > self.wait:
                    raise SystemExit("window lock held by %r for over %.0f s: try again later" % (text.strip(), self.wait))
                print("window lock held by %r; waiting" % text.strip(), flush=True)
                time.sleep(self.poll)
        finally:
            tmp.unlink(missing_ok=True)

    def release(self):
        if self.held:
            self.path.unlink(missing_ok=True)
            self.held = False


# --- clips (--clip-s): a short mp4 of the client's window at each station -------------------------------------

def window_hwnd(pid):
    """The client's window handle, from the process or one of its children (the console build starts the real one);
    0 when it has none."""
    ps = ("$ids = @(%d) + @((Get-CimInstance Win32_Process -Filter 'ParentProcessId=%d').ProcessId); "
          "Get-Process -Id $ids -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | "
          "Select-Object -First 1 -ExpandProperty MainWindowHandle" % (pid, pid))
    try:
        r = subprocess.run(["powershell", "-NoProfile", "-Command", ps], capture_output=True, text=True, timeout=60)
        return int(r.stdout.split()[-1]) if r.stdout.split() else 0
    except (OSError, subprocess.TimeoutExpired, ValueError):
        return 0


def start_clip(hwnd, path, secs, fps):
    """ffmpeg's gfxcapture (Windows Graphics Capture, ffmpeg 8) of the client's window by its handle for `secs` s at
    `fps` (x264 ultrafast, no cursor), in the background at below-normal priority; None when there is no ffmpeg or no
    window. Only that window is captured, also behind others (gdigrab of the window by title gave a blank grey picture,
    Godot draws through the GPU's own path, and a screen region would take in whatever window is over it)."""
    exe = shutil.which("ffmpeg")
    if not exe or not hwnd:
        return None
    src = "gfxcapture=hwnd=%d:capture_cursor=0:max_framerate=%d,hwdownload,format=bgra,fps=%d,scale=trunc(iw/2)*2:trunc(ih/2)*2" % (
        hwnd, fps, fps)
    args = [exe, "-loglevel", "error", "-y", "-f", "lavfi", "-i", src, "-t", "%g" % secs, "-c:v", "libx264",
            "-preset", "ultrafast", "-crf", "26", "-pix_fmt", "yuv420p", str(path)]
    return subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                            stderr=open(str(path) + ".log", "w"), creationflags=BELOW_NORMAL)


def side_by_side(a_clip, b_clip, out):
    """A|B of two station clips (A left, B right; the shorter sets the length)."""
    exe = shutil.which("ffmpeg")
    if not exe or not (pathlib.Path(a_clip).exists() and pathlib.Path(b_clip).exists()):
        return None
    r = subprocess.run([exe, "-loglevel", "error", "-y", "-i", str(a_clip), "-i", str(b_clip), "-filter_complex",
                        "[0:v]scale=-2:720[a];[1:v]scale=-2:720[b];[a][b]hstack=inputs=2:shortest=1", "-c:v", "libx264",
                        "-preset", "veryfast", "-crf", "24", "-pix_fmt", "yuv420p", str(out)],
                       capture_output=True, text=True)
    return str(out) if r.returncode == 0 else None


# --- presets (--preset): a known client switch set and bridge options as one name ------------------------------

def owner_try_args():
    """art-src/launch/zenith-main-try.cmd's client switches (after the start line's `--`) and its `--bridge-bs`
    options as /f3d-bs pairs; add-ons and the saves folder left out (the test's profile picks add-ons)."""
    path = main_checkout() / "art-src" / "launch" / "zenith-main-try.cmd"
    text = path.read_text(errors="replace")
    line = next((l for l in text.splitlines() if l.lower().startswith("start ") and " -- " in l), "")
    if not line:
        raise SystemExit("--preset owner-try: no start line with ` -- ` in %s" % path)
    words = shlex.split(line.split(" -- ", 1)[1], posix=True)
    client, bridge = [], []
    for w in words:
        if not w.startswith("--") or w.startswith("--addons=") or w.startswith("--saves-dir="):
            continue
        if w.startswith("--bridge-bs="):
            for kv in w.split("=", 1)[1].split(","):
                k, _, v = kv.partition("=")
                if k:
                    bridge.append("%s %s" % (k, v or "on"))
            continue
        client.append(w)
    return client, bridge, str(path)


PRESETS = {
    # name: (what, its client switches and bridge options, the window and profile it runs at unless given)
    "owner-try": ("the owner's launcher (art-src/launch/zenith-main-try.cmd): its client switches and --bridge-bs "
                  "options, at 1920x1080 and the shipped look (the release's pack, add-ons and default graphics)",
                  owner_try_args, "1920x1080", "shipped"),
}


def apply_client_preset(a, ap):
    """--preset: its switches before the command line's own --client-arg / --bridge (theirs win where they clash)."""
    if not a.preset:
        return
    if a.preset not in PRESETS:
        ap.error("--preset: one of %s" % ", ".join(PRESETS))
    what, fn, window, profile = PRESETS[a.preset]
    client, bridge, src = fn()
    a.client_arg = client + a.client_arg
    a.bridge = bridge + a.bridge
    if a.window is None:
        a.window = window
    if getattr(a, "profile", None) is None:
        a.profile = profile
    a.preset_text = "%s: %s; client %s; bridge %s (from %s)" % (a.preset, what, " ".join(client), bridge, src)
    print("preset " + a.preset_text, flush=True)


# --- repeated live runs (--repeat n): median and range per metric -------------------------------------------------

REPEAT_KEYS = ("drawn_pct", "phantom_pct", "holes", "holes_any", "group_vanish", "split_motion", "backward",
               "setbacks", "frozen_pct", "untouched_rewrites", "big_drops", "vanish", "first_late", "lag_median",
               "rewrites_s", "rewrites_changed_s", "ups_avg", "fps_avg", "fps_low1")
LOWER_BETTER = {"phantom_pct", "holes", "holes_any", "group_vanish", "split_motion", "backward", "setbacks",
                "frozen_pct", "untouched_rewrites", "big_drops", "vanish", "first_late", "rewrites_s",
                "rewrites_changed_s"}


def repeat_stats(results):
    """[report] -> {(segment, region): {metric: (median, min, max, n)}} and each row's verdicts."""
    acc = collections.OrderedDict()
    for res in results:
        for r in res["rows"]:
            k = (r["segment"].split(" ")[0], r["region"])
            d = acc.setdefault(k, {"verdicts": []})
            d["verdicts"].append(r["verdict"].split(":")[0])
            for m in REPEAT_KEYS:
                v = r.get(m)
                if v is not None:
                    d.setdefault(m, []).append(float(v))
    out = collections.OrderedDict()
    for k, d in acc.items():
        o = {"verdicts": d.pop("verdicts")}
        for m, vs in d.items():
            vs = sorted(vs)
            n = len(vs)
            med = vs[n // 2] if n % 2 else 0.5 * (vs[n // 2 - 1] + vs[n // 2])
            o[m] = (med, vs[0], vs[-1], n)
        out[k] = o
    return out


def format_repeat(stats, title, other=None):
    """median [min..max] per metric; with `other` (A's stats), B's median inside A's range is "no change", else
    better / worse (by the metric's direction)."""
    lines = [title]
    for k, d in stats.items():
        parts = []
        for m in REPEAT_KEYS:
            if m not in d:
                continue
            med, lo, hi, n = d[m]
            f = "%.2f" if m.endswith("pct") or m in ("lag_median", "rewrites_changed_s") else "%.0f"
            t = "%s %s [%s..%s]" % (m, f % med, f % lo, f % hi)
            if other is not None and k in other and m in other[k]:
                amed, alo, ahi, _ = other[k][m]
                if alo <= med <= ahi:
                    t += " no change"
                elif m in ("ups_avg", "fps_avg", "fps_low1"):
                    t += " (A %s)" % (f % amed)
                else:
                    worse = (med > ahi) if m in LOWER_BETTER else (med < alo)
                    t += " WORSE" if worse else " better"
            parts.append(t)
        lines.append("  %s %s (%s): %s" % (k[0], k[1], "/".join(d["verdicts"]), "; ".join(parts)))
    return "\n".join(lines)


# --- the run ---------------------------------------------------------------------------------------------

# Wall seconds of each start-up phase of the run in progress (printed and kept in run.json as `phases_s`).
PHASES = {}


def godot_path(given=""):
    import belt_view_check as bvc
    return bvc.godot_exe(given)


def godot_exe(given=""):
    import belt_view_check as bvc
    exe = bvc.godot_exe(given)
    ensure_import(exe)
    return exe


def ensure_import(exe, client=None):
    """A fresh worktree has no client/.godot (the imported resources): the client won't run until Godot's --import
    has (headless, muted, its own log file). Run once when it is missing."""
    client = pathlib.Path(client or ROOT / "client")
    if (client / ".godot" / "imported").exists():
        return False
    log = main_checkout() / "art-src" / "alt" / "runs" / "belt-truth" / "import.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    print("client/.godot is missing: importing the client first (headless, muted; log %s)" % log, flush=True)
    t0 = time.time()
    r = subprocess.run([exe, "--headless", "--audio-driver", "Dummy", "--path", str(client), "--log-file",
                        str(log.resolve()), "--import"], capture_output=True, text=True, errors="replace")
    print("import done in %.0f s (exit %d)" % (time.time() - t0, r.returncode), flush=True)
    PHASES["import"] = round(time.time() - t0, 1)
    return True


# The test's own look (owner): the Low preset's graphics, no decoratives or grass, no add-ons (the bare profile), so
# the window keeps its frame rate on a busy PC; belts, items and the belt item distance as the defaults (High), so
# what is under test is unchanged. `--profile shipped` runs the release's look (pack, add-ons, the default settings).
LOW_LOOK = ['shadows="low"', "ssao=false", "view_radius=5", "entity_radius=96", "clouds=false", "god_rays=0.0",
            "decoratives=false", "decorative_density=0.1", "decorative_distance=32", 'grass_3d="off"',
            "pack_decoratives=false", "decor_models=false",
            # (kept at full over the Low preset: the thing under test)
            "belt_distance=128", 'lod_quality="medium"', "item_models_max=20500"]
LOW_OVERRIDES = "belt item distance 128, model quality medium, Items in 3D 20,500 (not the Low preset's)"


def settings(path, window, low=True, fps_cap=0, vsync=False):
    """The run's settings file. vsync off (--vsync on = before): with V-Sync and the 60 fps cap together the frames
    came in pairs of about 5 and 28 ms (27% of them over 20.8 ms, 1% low 30 fps) even with no recorder and no log."""
    import belt_view_check as bvc
    bvc.settings_file(path, "automatic", "on", ['window_mode="windowed"', 'resolution="%s"' % window] + (LOW_LOOK if low else [])
                      + (["fps_cap=%d" % fps_cap] if fps_cap else []) + ([] if vsync else ["vsync=false"]))


def frame_cap_choice(a):
    """The run's cap as tools/frame_cap.py has it (its line in the output and run.json)."""
    auto = bool(getattr(a, "fps_auto", False))
    c = frame_cap.choose("belts", "auto" if auto else getattr(a, "fps_cap", 0) or 0, getattr(a, "belt_speeds", None))
    c.vsync = getattr(a, "vsync", "off") == "on"
    return c


def profile_choice(a):
    """The test_profile profile: bare (the test's low look) unless --profile shipped is asked for."""
    return "shipped" if getattr(a, "profile", None) == "shipped" else "bare"


RECORD_FPS_CAP = 60  # (--record; live runs: --fps-cap auto, tools/frame_cap.py "belts")
RECORD_MARGIN = 1.0  # tiles round the camera's view the game's recorder reads
BELOW_NORMAL = 0x4000  # (Windows' BELOW_NORMAL_PRIORITY_CLASS)


def low_priority(a):
    """Popen keywords for the test's own processes (client) at below-normal priority, so a game the owner plays on the
    PC keeps the CPU (--priority normal = before)."""
    if getattr(a, "priority", "normal") == "below" and os.name == "nt":
        return {"creationflags": BELOW_NORMAL}
    return {}


def lower_process(proc, a):
    """An already started process (the scratch server) to below-normal priority."""
    if proc is None or getattr(a, "priority", "normal") != "below" or os.name != "nt":
        return
    try:
        import ctypes
        ctypes.windll.kernel32.SetPriorityClass(int(proc._handle), BELOW_NORMAL)
    except Exception as e:  # noqa: BLE001
        print("could not lower the server's priority: %s" % e, flush=True)


def limit_cpus(proc, n):
    """(--affinity n) The process on the first n logical CPUs: a stand-in for a smaller PC (the Second PC has 4)."""
    if not n or proc is None or os.name != "nt":
        return
    try:
        import ctypes
        ctypes.windll.kernel32.SetProcessAffinityMask(int(proc._handle), (1 << n) - 1)
    except Exception as e:  # noqa: BLE001
        print("could not limit %s to %d CPUs: %s" % (proc, n, e), flush=True)


def exit_code_text(rc):
    """A process's exit code as Windows names it: 0xC0000005 an access violation, 0xC00000FD a stack overflow,
    0xC0000409 a fail-fast (stack buffer overrun / abort), else the number."""
    if rc is None:
        return "none"
    u = rc & 0xFFFFFFFF
    names = {0xC0000005: "access violation", 0xC00000FD: "stack overflow", 0xC0000409: "fail-fast",
             0xC0000374: "heap corruption", 0x80000003: "breakpoint", 0xC000001D: "illegal instruction"}
    return "%d = 0x%08X%s" % (rc, u, (" " + names[u]) if u in names else "")


def split_masks(classes, mode):
    """(--core-split) {logical CPU: efficiency class} -> (server mask, client mask) or None. On a CPU with cores of
    more than one class (this laptop: 4 big cores, logical 0-7, class 1; 8 small ones, 8-23, class 0) Windows put
    Factorio's main thread on a small core beside the client's load: its tick 16.6 ms vs 12.6 ms on the big cores
    (bus copy, client attached). auto: the server on the highest class's CPUs, the client on the rest; share: the
    server on the highest class's, the client anywhere; off (or one class only): None, as before."""
    if mode == "off" or not classes or len(set(classes.values())) < 2:
        return None
    top = max(classes.values())
    big = sum(1 << lp for lp, c in classes.items() if c == top)
    every = sum(1 << lp for lp in classes)
    if mode == "share":
        return big, every
    return big, every & ~big


_CPU_CLASSES = None


def cpu_classes():
    """{logical CPU: efficiency class} from GetSystemCpuSetInformation (Windows, group 0), {} elsewhere or on error."""
    global _CPU_CLASSES
    if _CPU_CLASSES is not None:
        return _CPU_CLASSES
    _CPU_CLASSES = {}
    if os.name != "nt":
        return _CPU_CLASSES
    try:
        import ctypes
        k32 = ctypes.windll.kernel32
        n = ctypes.c_ulong(0)
        k32.GetSystemCpuSetInformation(None, 0, ctypes.byref(n), None, 0)
        buf = ctypes.create_string_buffer(n.value)
        if not k32.GetSystemCpuSetInformation(buf, n, ctypes.byref(n), None, 0):
            return _CPU_CLASSES
        raw, off = buf.raw, 0
        while off + 19 <= n.value:
            size = int.from_bytes(raw[off:off + 4], "little")
            group = int.from_bytes(raw[off + 12:off + 14], "little")
            lp, eff = raw[off + 14], raw[off + 18]
            if group == 0 and lp < 64:
                _CPU_CLASSES[lp] = eff
            off += max(size, 1)
    except Exception as e:  # noqa: BLE001
        print("could not read the CPU sets: %s" % e, flush=True)
        _CPU_CLASSES = {}
    return _CPU_CLASSES


def split_cpus(proc, a, role):
    """(--core-split, unless --affinity is given) the server or the client on its share of the cores."""
    if proc is None or os.name != "nt" or getattr(a, "affinity", 0):
        return
    masks = split_masks(cpu_classes(), getattr(a, "core_split", "share"))
    if not masks:
        return
    try:
        import ctypes
        ctypes.windll.kernel32.SetProcessAffinityMask(int(proc._handle), masks[0 if role == "server" else 1])
        print("core split (%s): the %s on CPUs %#x" % (getattr(a, "core_split", "share"), role, masks[0 if role == "server" else 1]), flush=True)
    except Exception as e:  # noqa: BLE001
        print("could not split the cores for the %s: %s" % (role, e), flush=True)


def with_spike_log_args(client_args, out, spike_opt="on"):
    """Ensure per-run --spike-log / --spike-log-path=<out>/spikes.log in client_args.
    If caller already passed --spike-log or --spike-log=..., preserve caller's threshold and only add
    --spike-log-path if not already provided. Otherwise if spike_opt != 'off', add --spike-log (or
    --spike-log=<ms> if numeric) and --spike-log-path=<resolved out/spikes.log posix>."""
    args = list(client_args)
    has_spike = any(a == "--spike-log" or a.startswith("--spike-log=") for a in args)
    has_path = any(a.startswith("--spike-log-path=") for a in args)
    opt = str(spike_opt if spike_opt is not None else "on").strip().lower()
    spike_path = (pathlib.Path(out).resolve() / "spikes.log").as_posix()
    if has_spike:
        if not has_path:
            args.append("--spike-log-path=%s" % spike_path)
        return args
    if opt == "off":
        return args
    if opt in ("", "on"):
        args.append("--spike-log")
    else:
        try:
            float(opt)
            args.append("--spike-log=%s" % opt)
        except ValueError:
            args.append("--spike-log")
    if not has_path:
        args.append("--spike-log-path=%s" % spike_path)
    return args


class Run:
    def __init__(self, a, out, client_args, bridge_cmds, label=""):
        self.a, self.out, self.client_args, self.bridge_cmds, self.label = a, pathlib.Path(out), client_args, bridge_cmds, label
        self.out.mkdir(parents=True, exist_ok=True)
        self.client = None
        self.server = None
        self.cmd_file = self.out / "client_cmd.txt"
        self.log_file = self.out / "client_draw.jsonl"
        self.rec_t0 = None
        self.info = {"label": label, "segments": [["s0 (start)", -1]], "client_args": client_args, "bridge": bridge_cmds, "window": a.window, "size": a.size}
        self.shared = False  # (--session shared: this run goes on through several passes, begin_pass)
        self.base_info = None
        self.first_out = self.out
        self.tree = pathlib.Path(getattr(a, "tree", "") or ROOT)  # (--tree: the client and the bridge of another checkout)
        self.live_judge = None  # (--release: belt_full_lanes.Watch, which ends a recording at its first certain hole)

    def rc(self, cmd, timeout=60.0):
        return self.server.rcon(cmd, timeout=timeout)

    def say(self, text):
        print(("[%s] " % self.label if self.label else "") + text, flush=True)

    def stations(self):
        if self.a.save:
            return ["save"]
        return [s for s in self.a.stations.split(",") if s]

    def regions(self, st):
        if st == "save":
            return ["save"]
        return T.regions_of(st)

    def rects(self):
        if self.a.save:
            if getattr(self.a, "rect_xy", None):
                return {"save": tuple(self.a.rect_xy)}
            fbox = self.follow_box("save")
            if getattr(self.a, "walk_v", None) and fbox:
                return {"save": T.tight_walk_rect(self.a.at_xy, self.a.walk_v, fbox[0], fbox[1])}
            return {"save": T.save_case_rect(self.a.at_xy, self.a.size)}
        return {n: r[1] for n, r in T.REGIONS.items()}

    def cmd(self, *words):
        with open(self.cmd_file, "a", encoding="utf-8") as f:
            f.write("\t".join(str(w) for w in words) + "\n")

    def start(self):
        import scratch_server as ss
        save = None
        imp = None
        if self.tree == ROOT and getattr(self.a, "parallel_import", "on") == "on" and not (ROOT / "client" / ".godot" / "imported").exists():
            # (a fresh worktree: the import runs beside the server's start and the track's build, not after them)
            exe0 = godot_path(self.a.godot)
            imp = threading.Thread(target=ensure_import, args=(exe0,), daemon=True)
            imp.start()
        self.import_thread = imp
        if self.a.save:
            save = self.out / "save_copy.zip"
            shutil.copyfile(self.a.save, save)
        self.server = ss.ScratchServer(udp_port=PORTS[0], game_port=PORTS[1], rcon_port=PORTS[2], save_path=save,
                                       mod_dir=self.tree / "mod" / "factorio-3d-bridge", keep_data=self.a.keep_data)
        t0 = time.time()
        # (--client-early: the client boots while the server loads; only with nothing to wait for before its join:
        # no --bridge options, no import still running)
        early = getattr(self.a, "client_early", "on") == "on" and not self.bridge_cmds and imp is None
        if early:
            self.server.start(wait_timeout=0)
            lower_process(self.server.proc, self.a)
            limit_cpus(self.server.proc, getattr(self.a, "affinity", 0))
            split_cpus(self.server.proc, self.a, "server")
            self._launch_client()
            t_ready = time.time()
            if not self.server.wait_ready(timeout=180):
                raise SystemExit("FAIL: the scratch server's RCON didn't come up in 180 s")
            self.server.timings["rcon_ready_s"] = round(time.time() - t_ready, 1)
        else:
            self.server.start(wait_timeout=180)
        PHASES["server"] = round(time.time() - t0, 1)
        PHASES.update({"server_" + k: v for k, v in self.server.timings.items()})
        if not early:
            lower_process(self.server.proc, self.a)
            limit_cpus(self.server.proc, getattr(self.a, "affinity", 0))
            split_cpus(self.server.proc, self.a, "server")
        self.info["server_data"] = "scratch (temp)"
        self.say("server up in %.0f s (Factorio %s)" % (time.time() - t0, self.server.factorio_bin.parent.parent.parent.name))
        self.rc("/sc rcon.print(1)")
        self.rc("/sc rcon.print(1)")
        t_track = time.time()
        if early and not self.a.save and "client on port %d" % CLIENT_PORT in self._status():
            raise SystemExit("FAIL: the client joined before the track was built (--client-early on): run with --client-early off")
        if not self.a.save:
            for c in T.build_commands():
                self.say("track: " + self.rc(c).strip())
        PHASES["track"] = round(time.time() - t_track, 1)
        for b in self.bridge_cmds:
            self.say("/f3d-bs %s: %s" % (b, self.rc("/f3d-bs %s" % b).strip()[:200]))
        for b in getattr(self.a, "bridge_perf", None) or []:
            self.say("/f3d-perf %s: %s" % (b, self.rc("/f3d-perf %s" % b).strip()[:200]))
        # (a fixture keeps them: what the bridge sent was made under these)
        self.info["bridge_state"] = {"f3d-bs": self.rc("/f3d-bs").strip(), "f3d-perf": self.rc("/f3d-perf").strip()}
        self.info["rects"] = {k: list(v) for k, v in self.rects().items()}
        self._pick_cap(early)
        self.info["fps_cap"] = getattr(self.a, "fps_cap", 0) or 0
        self.info["fps_cap_choice"] = frame_cap_choice(self.a).text()
        self.info["harness"] = {"recorder": getattr(self.a, "recorder", "on"), "client_log": getattr(self.a, "client_log", "full"),
                                "priority": getattr(self.a, "priority", "normal"), "truth": "full" if self.delta() == 0 else "delta",
                                "truth_every": self.every(), "recorder_mode": "lean" if self.lean() else "full",
                                "recorder_verify": self.verify()}
        if self.a.save:
            self.info["save"] = {"name": pathlib.Path(self.a.save).name, "bytes": pathlib.Path(self.a.save).stat().st_size}
        if not early:
            self._launch_client()
        t1 = self.t_client or time.time()
        while "client on port %d" % CLIENT_PORT not in self._status():
            if self.client.poll() is not None:
                raise SystemExit("FAIL: the client stopped before joining (exit code %s): see %s" % (exit_code_text(self.client.returncode), self.out / "client.out"))
            if time.time() - t1 > self.a.join_timeout:
                raise SystemExit("FAIL: the client didn't join in %.0f s" % self.a.join_timeout)
            time.sleep(1)
        self.info["joined_s"] = round(time.time() - t1, 1)
        PHASES["client_join"] = self.info["joined_s"]
        # (a shared session's later passes: where the session's one udp trace and Godot log are)
        self.info["udp_trace"] = str(self.out / "udp.jsonl")
        self.info["godot_log"] = str(self.out / "godot.log")
        self.base_info = copy.deepcopy(self.info)
        if getattr(self.a, "bridge_stats", False):
            # (--bridge-stats: the bridge's module timings on, for /f3d-status after each station.)
            self.say("bridge stats: %s" % self.rc("/f3d-profile").strip()[:120])
        if getattr(self.a, "level", None) is not None:
            self.say(self.rc("/f3d-rate %d hold" % self.a.level).strip()[:160])
            self.info["level_held"] = self.a.level
        self.say("client joined after %.0f s" % (time.time() - t1))

    t_client = None

    def _pick_cap(self, early):
        """--fps-cap auto: the cap follows the fastest belt in this run's regions (every tier when the client has started)."""
        if getattr(self.a, "fps_auto", False) and not early:
            self.a.belt_speeds = self.belt_speeds()
            self.a.fps_cap = frame_cap.choose("belts", "auto", self.a.belt_speeds).cap
        self.say("%s%s" % (frame_cap_choice(self.a).text(), " (before, the default was 60)"
                           if getattr(self.a, "fps_auto", False) and self.a.fps_cap != 60 else ""))

    def belt_speeds(self):
        """The speeds (tiles a tick) of the belts in the run's regions, as the game has them; None when it doesn't say."""
        areas = ",".join("{{%g,%g},{%g,%g}}" % tuple(r) for r in self.rects().values())
        surface = getattr(self.a, "surface", "") if self.a.save else ""
        said = self.rc("/sc local seen,out={},{} for _,s in pairs(game.surfaces) do if %s then for _,b in ipairs({%s}) do "
                       "for _,e in ipairs(s.find_entities_filtered({area=b,type={'transport-belt','underground-belt','splitter','loader',"
                       "'loader-1x1','linked-belt','lane-splitter'}})) do local v=e.prototype.belt_speed if v and not seen[v] then seen[v]=true "
                       "out[#out+1]=string.format('%%.5f',v) end end end end end rcon.print('speeds '..table.concat(out,','))" % (
                           "s.name==%s" % json.dumps(surface) if surface else "true", areas))
        m = re.search(r"speeds ([\d.,]+)", said or "")
        return sorted({float(x) for x in m.group(1).split(",") if x}) if m else None

    def begin_pass(self, out, label, client_args):
        """(--session shared) The next pass in this client and server: its own folder, report info and draw log (the
        client's `newlog`: its frame count starts again, the way a new client's does), the recording clock started again."""
        self.out = pathlib.Path(out)
        self.out.mkdir(parents=True, exist_ok=True)
        self.label = label
        self.info = copy.deepcopy(self.base_info)
        self.info.update({"label": label, "segments": [["s0 (start)", -1]], "client_args": client_args})
        self.rec_t0 = None
        self.log_file = self.out / "client_draw.jsonl"
        self.cmd("newlog", self.log_file.as_posix())

    def _log_lines(self, pos):
        """(new position, the complete lines the draw log has past `pos`)."""
        try:
            with open(self.log_file, "rb") as f:
                f.seek(pos)
                chunk = f.read()
        except OSError:
            return pos, []
        nl = chunk.rfind(b"\n")
        if nl < 0:
            return pos, []
        return pos + nl + 1, chunk[:nl].decode("utf-8", "replace").splitlines()

    def apply_live(self, live):
        """(--session shared) A pass's live switches `<id>=on|off|default` sent to the client; says what each answered."""
        if not live:
            return
        pos = self.log_file.stat().st_size if self.log_file.exists() else 0
        for ident, val in live:
            self.cmd("switch", "%s=%s" % (ident, val))
        want, got, t0 = len(live), [], time.time()
        while len(got) < want and time.time() - t0 < 20.0:
            time.sleep(0.5)
            pos, lines = self._log_lines(pos)
            for line in lines:
                d = log_line_with(line, "switch")
                if d is not None:
                    got.append(d)
        for d in got:
            self.say("live switch %s: %s" % (d.get("switch"), d.get("did")))
            if "unknown switch" in str(d.get("did")):
                raise SystemExit("FAIL: the client doesn't know the live switch %s (belt_items.gd LIVE)" % d.get("switch"))
        if len(got) < want:
            self.say("WARNING: %d of %d live switches answered in 20 s" % (len(got), want))
        self.info["live_switches"] = [list(s) for s in live]

    def rejoin(self):
        """(--session shared) The client leaves the server and joins it again in this process (the truth command `rejoin`): for
        switches that change the hello. Waits for the bridge to have dropped and taken the client again and the client to
        be world-ready (its `ready` answer), then goes on to the station's own wait for the view."""
        time.sleep(2.0)  # (the switches are taken at the client's next belt job, which a hello built now must have seen)
        pos = self.log_file.stat().st_size if self.log_file.exists() else 0
        self.cmd("rejoin")
        t0, ok = time.time(), None
        while time.time() - t0 < 30 and ok is None:
            time.sleep(0.5)
            pos, lines = self._log_lines(pos)
            for line in lines:
                d = log_line_with(line, "rejoin")
                if d is not None:
                    ok = bool(d.get("rejoin"))
        if not ok:
            raise SystemExit("FAIL: the client couldn't rejoin (%s): run with --session per-run" % ("no answer" if ok is None else "refused"))
        time.sleep(1.5)
        t1 = time.time()
        while "client on port %d" % CLIENT_PORT not in self._status():
            if time.time() - t1 > 60:
                raise SystemExit("FAIL: the client didn't join again in 60 s")
            time.sleep(1)
        self.say("rejoined the server in %.0f s (same client process)" % (time.time() - t0))
        self.info["rejoined_s"] = round(time.time() - t0, 1)

    def quiet_gate(self, st):
        """(--session shared) Before a station's measured window: the client's last 120 frames all inside the validity gate's
        frame time, twice in a row a second apart, so a switch flip's or a teleport's own stutter isn't in what is measured.
        Waits at most --quiet-max s, then goes on (the validity gate judges the window itself) and says so."""
        most = float(getattr(self.a, "quiet_max", 0) or 0)
        if not self.shared or most <= 0:
            return None
        cap = getattr(self.a, "fps_cap", 0) or 0
        slow_ms = 1000.0 / (cap if cap else 60) * SLOW_FRAME
        pos = self.log_file.stat().st_size if self.log_file.exists() else 0
        t0, ok, last = time.time(), 0, None
        while time.time() - t0 < most:
            self.cmd("quiet", "%.2f" % slow_ms)
            time.sleep(1.0)
            pos, lines = self._log_lines(pos)
            for line in lines:
                d = log_line_with(line, "quiet")
                if d is not None:
                    last = d.get("quiet")
            if last and last[0] >= 100 and last[1] == 0:
                ok += 1
            else:
                ok = 0
            if ok >= 2:
                self.say("station %s: quiet after %.0f s (no frame over %.1f ms in the last %d; slowest %.1f ms)" % (
                    st, time.time() - t0, slow_ms, last[0], last[2]))
                self.info.setdefault("quiet_s", {})[st] = round(time.time() - t0, 1)
                return True
        self.say("station %s: not quiet in %.0f s (last: %s); going on, the gate judges the window" % (st, most, last))
        self.info.setdefault("quiet_s", {})[st] = None
        return False

    def _launch_client(self):
        """Settings, profile and the client's process (muted, in a window, its own settings file and logs)."""
        cfg = self.out / "settings.cfg"
        low = profile_choice(self.a) == "bare"
        settings(cfg, self.a.window, low, getattr(self.a, "fps_cap", 0), getattr(self.a, "vsync", "off") == "on")
        import test_profile
        profile = test_profile.for_tool(profile_choice(self.a), ROOT,
                                        allow_no_zenith_pack=getattr(self.a, "allow_no_zenith_pack", False))
        self.info["profile"] = profile["line"]
        self.info["look"] = ("low: Low preset graphics, no decoratives/grass, no add-ons, the Zenith pack with the shipped "
                             "model choices; kept at full: " + LOW_OVERRIDES) if low             else "shipped (the release's pack, add-ons and default settings)"
        self.say("look: %s; profile: %s" % (self.info["look"], profile["line"]))
        self.cmd_file.write_text("")
        t_exe = time.time()
        if self.import_thread is not None:
            self.import_thread.join()
            exe = godot_path(self.a.godot)
        else:
            exe = godot_path(self.a.godot)
            ensure_import(exe, self.tree / "client")
        PHASES["import_wait"] = round(time.time() - t_exe, 1)
        rect_arg = ";".join("%g,%g,%g,%g" % r for r in self.rects().values())
        args = [exe, *getattr(self.a, "godot_arg", []), "--path", str(self.tree / "client"), "--audio-driver", "Dummy",
                "--log-file", str((self.out / "godot.log").resolve()), "--",
                "--factorio-port=%d" % PORTS[0], "--port=%d" % CLIENT_PORT, "--settings-file=%s" % cfg,
                *profile["args"], # (own: the player's camera)
                *([] if getattr(self.a, "camera", "") == "own" else ["--camera=0,85,%.2f,ortho" % (self.a.size / 0.65)]), "--sky=@0",
                # (a client at BelowNormal beside the scratch server starves while the PC is in use: 6-8 fps)
                "--server-first=off",
                "--belt-truth-log=%s" % self.log_file.as_posix(), "--belt-truth-rect=%s" % rect_arg,
                "--belt-truth-cmd=%s" % self.cmd_file.as_posix(), "--udp-trace=%s" % (self.out / "udp.jsonl").as_posix(),
                *(["--belt-record=%s" % (self.out / "stream.bin").as_posix()] if self.a.keep_stream else []),
                *(["--belt-truth-log-items=off"] if getattr(self.a, "client_log", "full") == "frames" else []),
                *with_spike_log_args(self.client_args, self.out, getattr(self.a, "spike_log", "on"))]
        (self.out / "client_cmd_line.txt").write_text(" ".join(args), encoding="utf-8")
        self.client = owner_game.open_window(args, cwd=str(self.tree), stdout=open(self.out / "client.out", "w", encoding="utf-8", errors="replace"),
                                       stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, **low_priority(self.a))
        limit_cpus(self.client, getattr(self.a, "affinity", 0))
        split_cpus(self.client, self.a, "client")
        self.t_client = time.time()

    def _status(self):
        try:
            return self.rc("/f3d-status", timeout=10)
        except Exception:
            return ""

    def teleport(self, xy):
        to = ", %s" % json.dumps(self.a.surface) if self.a.surface else ""
        self.rc("/c __factorio-3d-bridge__ local p = %s; if p then p.teleport({%f, %f}%s) end" % (PUPPET, xy[0], xy[1], to))

    def delta(self):
        """The recorder's truth format: 1 lists only the lines that changed each tick (cheaper; --truth-format)."""
        return 0 if getattr(self.a, "truth_format", "") == "full" else 1

    def lean(self):
        """--recorder-mode: 1 = the lean recorder (delta format only: lines that by their count and end items stood or
        moved by one step are not read, every line read whole every --recorder-verify ticks), 0 = full (every line read
        every tick, as before)."""
        return 1 if (getattr(self.a, "recorder_mode", "lean") == "lean" and self.delta()) else 0

    def verify(self):
        return max(1, int(getattr(self.a, "recorder_verify", T.LEAN_VERIFY) or T.LEAN_VERIFY))

    def every(self):
        """--truth-every n: the game's recorder reads the lines every n-th tick (the analysis fills the ticks between,
        compare.fill_ticks): its cost on a packed station is reading every item, every tick."""
        return max(1, int(getattr(self.a, "truth_every", 1) or 1))

    def follow_box(self, st="save"):
        """Lean 2D (fx, fy) follow half-extents when --walk-tight or --walk-follow-radius is set, else None."""
        axis = "x" if st in T.WALK else (self.a.walk_v[0] if getattr(self.a, "walk_v", None) else None)
        if not (self.delta() and axis) or getattr(self.a, "walk_follow", "on") == "off":
            return None
        rad = getattr(self.a, "walk_follow_radius", None)
        if rad is not None and rad > 0:
            r = round(float(rad), 1)
            return (r, r)
        if getattr(self.a, "walk_tight", False):
            return T.tight_follow_box(self.a.size, self.a.window, RECORD_MARGIN + 1.0)
        return None

    def follow(self, st="save"):
        """(delta truth, a walk: a save's, or the track's station W) Lines within this many tiles of the walking
        character along the walk are read: the item view rect's half width (about 18.2 tiles at the 16-tile camera,
        16:9) and 5 for the drawn clock's lag. (Station W read the whole walk's lines every tick: 36 UPS.)"""
        axis = "x" if st in T.WALK else (self.a.walk_v[0] if getattr(self.a, "walk_v", None) else None)
        if not (self.delta() and axis) or getattr(self.a, "walk_follow", "on") == "off":
            return 0.0
        fbox = self.follow_box(st)
        if fbox is not None:
            return max(fbox)
        w, h = (float(v) for v in self.a.window.split("x"))
        half = self.a.size * w / h / 2.0
        # (the view's half width and RECORD_MARGIN + 1 for the drawn clock's lag; was x1.28 + 5: station W read
        # 23 tiles each side a tick, 46.5 UPS)
        return round(half + RECORD_MARGIN + 1.0, 1) if axis == "x" else round(self.a.size / 2.0 + RECORD_MARGIN + 1.0, 1)

    def station(self, st, first, again=False):
        """again: the first station of a later pass of a shared session (the character comes back from the last station
        of the one before: as long a wait for the view as the first load's, over as soon as it has loaded)."""
        at = self.a.at_xy if st == "save" else T.STATIONS[st]
        self.teleport(at)
        settle = self.a.settle + (self.a.first_load if first else 0.0)
        if getattr(self.a, "settle_mode", "loaded") == "fixed":
            self.say("station %s at %s: settling %.0f s" % (st, at, settle))
            time.sleep(settle)
        else:
            self.wait_loaded(st, at, self.a.settle_min, settle if not (first or again) else max(settle, self.a.first_load_max))
        self.teleport(at)
        self.quiet_gate(st)
        st_lua = getattr(T, "STATION_LUA", {}).get(st)
        if st_lua:
            # (station H: the hands' capacity bonuses while it records; a second to take before the recording)
            self.say(self.rc(T.sc(st_lua[0])).strip())
            time.sleep(1.0)
        name = "bt_%s" % st
        rec_s = self.a.record_s
        zd = T.ZDROP.get(st)
        if zd:
            # (station Z: longer, the client Z-dropping through its own Z path; the character given the items)
            rec_s = max(rec_s, zd.get("record_s", rec_s))
            for it in zd["items"]:
                self.rc("/c __factorio-3d-bridge__ local p = %s; if p then p.get_main_inventory().insert({name = %s, "
                        "count = %d}) end" % (PUPPET, json.dumps(it), zd["max"] + 10))
            if zd.get("pick"):
                # (station F, v2-own-actions) the character's pickup reach raised so F reaches the loop's right run
                self.rc("/c __factorio-3d-bridge__ local p = %s; if p then p.character_item_pickup_distance_bonus = %g end"
                        % (PUPPET, zd.get("pick_bonus", 0.0)))
        todo = [tg for tg in self.a.toggles if not tg.get("done")]
        if todo and first:
            rec_s = max(rec_s, max(tg["t"] for tg in todo) + self.a.after_toggle)
        fbox = self.follow_box(st)
        fscalar = self.follow(st)
        if st == "save":
            rects = "{%g, %g, %g, %g}" % self.rects()["save"]
            c = T.sc(T.RECORD_LUA % {"rects": rects, "name": name, "ticks": int(rec_s * 60), "delta": self.delta(), "flush": max(1, 30 // self.every()), "lead": T.RECORD_LEAD, "every": self.every(),
                                                     "follow": fscalar, "lean": self.lean(), "verify": self.verify()})
            if self.a.save:
                self.rc(T.sc(T.HELPERS_LUA))
                self.rc(T.sc(T.TICK_LUA))
            if self.a.truth_upstream:
                # (bus round 21) lanes upstream of the region along the belt graph too (belt_truth_track RECORD_LUA)
                up = [int(v) for v in (self.a.truth_upstream.split(",") + ["1500", "6"])[:3]]
                self.rc(T.sc("BT.truth_up = {%d, %d, %d}" % tuple(up)))
        else:
            # (the camera's view and a tile round it: every line read each tick costs the game; with +3/+2 station A
            # read 1008 lines a tick and ran at 58.3 UPS, under the validity gate)
            hw, hh = self.a.size * 16.0 / 9.0 / 2.0 + RECORD_MARGIN, self.a.size / 2.0 + RECORD_MARGIN
            xs = (T.WALK[st][0], T.WALK[st][1]) if st in T.WALK else (at[0], at[0])
            cut = (xs[0] - hw, at[1] - hh, xs[1] + hw, at[1] + hh)
            c = T.record_command(st, rec_s * 60, name, (xs[0] - hw, at[1] - hh, xs[1] + hw, at[1] + hh), self.delta(), 30,
                                 fscalar, self.every(), self.lean(), self.verify())
        rects = self.rects()
        if st != "save":
            # (the game's lines are read only round the camera's view: the analysis counts game and drawn items only
            # inside that rectangle, a tile in; the view rect of each frame is cut to it)
            self.info.setdefault("station_cut", {})[st] = list(cut)
            if fbox:
                self.info.setdefault("station_follow", {})[st] = list(fbox)
            elif st in T.WALK and fscalar:
                self.info.setdefault("station_follow", {})[st] = fscalar
        elif fbox:
            self.info.setdefault("station_cut", {})[st] = list(rects["save"])
            self.info.setdefault("station_follow", {})[st] = list(fbox)
        self.cmd("rects", ";".join("%g,%g,%g,%g" % rects[n] for n in self.regions(st)))
        walking = st in T.WALK or bool(st == "save" and getattr(self.a, "walk_v", None))
        fx, fy = fbox if fbox else (None, None)
        if walking:
            wrect = rects["save"] if st == "save" else cut
            self.say("walk recorder: rect=%s, follow=%s" % (list(wrect), list(fbox) if fbox else fscalar))
        if st in T.WALK:
            self.say(self.rc(T.walk_command(st, at[1], fx=fx, fy=fy)).strip())
            time.sleep(1.0)
        elif walking:
            ax, a0, a1, v = self.a.walk_v
            self.say(self.rc(T.walk_save_command(ax, a0, a1, at[1] if ax == "x" else at[0], v,
                                                 at[0] if ax == "x" else at[1], fx=fx, fy=fy)).strip())
            time.sleep(1.0)
            found = self.rc(T.sc("rcon.print(BT.walk and BT.walk.char and 'walker found' or 'no walker')")).strip()
            if "walker found" not in found:
                raise SystemExit("FAIL: the walk found no character within 6 tiles of its start (%s)" % found)
        ups_before = None
        if getattr(self.a, "ups_probe", False):
            # (the game's own UPS just before the recorder starts, so the recorder's cost is known)
            k0, w0 = self.game_tick(), time.time()
            time.sleep(4.0)
            k1, w1 = self.game_tick(), time.time()
            ups_before = round((k1 - k0) / max(1e-3, w1 - w0), 1) if k0 >= 0 and k1 >= 0 else None
            self.say("UPS before the recorder: %s" % ups_before)
        self.cmd("log", "on")
        time.sleep(0.3)
        if getattr(self.a, "bridge_stats", False):
            (self.out / ("bridge_%s_start.txt" % st)).write_text(self.rc("/f3d-bs counts"), encoding="utf-8")
        recorder = getattr(self.a, "recorder", "on") != "off"
        if recorder:
            rec_msg = self.rc(c).strip()
            self.say(rec_msg)
            if st in getattr(T, "HAND_TRACE", {}):
                # (the bridge's per-tick hand trace over the recording: tools/inserter_check.py --picks)
                try:
                    (self.server.data_dir / "script-output" / "f3d-ih-trace.jsonl").unlink()
                except OSError:
                    pass
                self.say(self.rc("/f3d-ih trace %d %d" % (int(rec_s * 60) + T.RECORD_LEAD + 60, T.HAND_TRACE[st])).strip())
            max_lanes = getattr(self.a, "walk_max_lanes", 0) or 0
            if walking and max_lanes > 0:
                m = re.search(r"(\d+) active\)", rec_msg) or re.search(r"recording (\d+) lines", rec_msg)
                if m and int(m.group(1)) > max_lanes:
                    self.rc(T.sc("BT.rec = nil"))
                    raise SystemExit("FAIL: active lanes %d > --walk-max-lanes %d (tighten --rect or --walk-follow-radius)"
                                     % (int(m.group(1)), max_lanes))
        else:
            self.say("game recorder OFF (--recorder off): the game's UPS and the client's frames only, no table")
        so = self.server.data_dir / "script-output"
        truth = so / ("%s_truth.jsonl" % name)
        shots_dir = self.out / "shots"
        clip, clip_path = None, None
        if getattr(self.a, "clip_s", 0) > 0:
            hwnd = window_hwnd(self.client.pid)
            clip_path = self.out / ("clip_%s.mp4" % st)
            clip = start_clip(hwnd, clip_path, self.a.clip_s, self.a.clip_fps)
            self.say("clip: %s" % (clip_path if clip else "not made (no ffmpeg or no window)"))
        stop = {"stop": False}
        det = threading.Thread(target=self._detector, args=(st, stop, shots_dir), daemon=True)
        det.start()
        watch = None
        if self.live_judge and recorder:
            watch = self.live_judge(so / ("%s_lanes.json" % name), truth, self.log_file, self.rects()[self.regions(st)[0]], self.regions(st),
                                    follow=min(fbox) if fbox else (fscalar or None))
            watch.start()
        t0 = time.time()
        if self.rec_t0 is None:
            self.rec_t0 = t0
        k = 0
        drops, next_drop = 0, t0
        picking, next_pick = False, t0 + (zd.get("pick_every", 0.0) if zd else 0.0)
        # (the validity gate) the game's tick about every second over the measured window: its UPS, average and lowest
        levels = []
        samples = [self._sample(levels)]
        t_from = samples[0][1] + T.RECORD_LEAD  # (the recorder's first tick: its set-up stall and catch-up left out)
        tick_end = t_from + int(rec_s * 60)
        while True:
            if time.time() - samples[-1][0] >= getattr(self.a, "tick_poll_s", 1.0):
                samples.append(self._sample(levels))
                if not recorder and samples[-1][1] >= tick_end:
                    break
            for tg in self.a.toggles:
                if not tg.get("done") and time.time() - self.rec_t0 >= tg["t"]:
                    self._toggle(tg, st, shots_dir)
            if time.time() - t0 >= k * self.a.shot_every:
                self.cmd("shot", (shots_dir / ("%s_%s_%03d.png" % (self.label or "run", st, k))).as_posix())
                k += 1
            if zd and drops < zd["max"] and time.time() >= next_drop:
                at = zd["at"][drops % len(zd["at"])]
                self.cmd("zdrop", zd["items"][drops % len(zd["items"])], at[0], at[1])
                drops += 1
                next_drop += zd["every"]
            if zd and zd.get("pick"):
                # (station F) F held for `pick` s every `pick_every` s through the client's own F path
                if not picking and time.time() >= next_pick:
                    self.cmd("fpick", "on")
                    picking = True
                elif picking and time.time() >= next_pick + zd["pick"]:
                    self.cmd("fpick", "off")
                    picking = False
                    next_pick += zd["pick_every"]
            if watch is not None and watch.hit is not None:
                # (the picture of the moment, the recorder's last ticks, then the end: a hole is a hole after one second or thirty)
                h = watch.hit
                self.cmd("shot", (shots_dir / ("%s_%s_hole.png" % (self.label or "run", st))).as_posix())
                self.info["stopped_at"] = {k: float(h[k]) for k in ("t0", "t1", "most", "frames")}
                self.say("stopped %.0f s into the recording: a hole of %.2f tiles on a lane that is full in Factorio, seen in %d frames" % (
                    time.time() - t0, h["most"], h["frames"]))
                time.sleep(1.5)
                self.rc(T.sc("BT.rec = nil"))
                break
            if watch is not None and watch.error:
                self.say("the live judge stopped (%s): the kept files are judged after the recording" % watch.error)
                self.info["live_judge_error"] = watch.error
                watch = None
            try:
                if recorder and truth_done(truth, getattr(self.a, "truth_done_check", "tail")):
                    break
            except OSError:
                pass
            if self.client.poll() is not None:
                raise SystemExit("FAIL: the client stopped during the recording (exit code %s): see %s" % (exit_code_text(self.client.returncode), self.out / "client.out"))
            if time.time() - t0 > rec_s * 4 + 60:
                raise SystemExit("FAIL: the recording didn't finish (the game far below 60 UPS?)")
            time.sleep(0.5)
        samples.append(self._sample(levels))
        if watch is not None:
            watch.stop = True
        if zd and zd.get("pick"):
            if picking:
                self.cmd("fpick", "off")
            self.rc("/c __factorio-3d-bridge__ local p = %s; if p then p.character_item_pickup_distance_bonus = 0 end" % PUPPET)
        stop["stop"] = True
        if clip is not None:
            try:
                clip.wait(timeout=self.a.clip_s + 30)
            except subprocess.TimeoutExpired:
                clip.kill()
        if getattr(self.a, "bridge_stats", False):
            # (/f3d-status: the bridge's ms a tick by module; /f3d-bs counts before and after: what it did.)
            stats = self.rc("/f3d-status", timeout=10) + "\n" + self.rc("/f3d-bs counts")
            (self.out / ("bridge_%s_end.txt" % st)).write_text(stats, encoding="utf-8")
        self.cmd("log", "off")
        if walking:
            self.rc(T.sc("BT.walk = nil rcon.print('stood')"))
        if st in getattr(T, "HAND_TRACE", {}):
            self.say(self.rc("/f3d-ih off").strip())
            try:
                shutil.copyfile(so / "f3d-ih-trace.jsonl", self.out / ("ih_trace_%s.jsonl" % st))
            except OSError as e:
                self.say("hand trace not kept: %s" % e)
        if st_lua:
            self.say(self.rc(T.sc(st_lua[1])).strip())
        self.info.setdefault("stations", {})[st] = {"wall_s": round(time.time() - t0, 1), "at": list(at),
                                                    "regions": self.regions(st),
                                                    "game_ups": round(rec_s * 60.0 / max(1e-3, time.time() - t0), 1),
                                                    "ups_before": ups_before, "record_s": rec_s,
                                                    "walk": list(self.a.walk_v) if walking and st == "save" else
                                                    (list(T.WALK[st]) if st in T.WALK else None)}
        self.info["stations"][st]["ups_samples"] = [s for s in samples if s[1] >= t_from - 30]
        self.info["stations"][st]["recorder"] = recorder
        if levels:
            self.info["stations"][st]["rate_levels"] = levels
        if clip_path is not None and clip_path.exists():
            self.info["stations"][st]["clip"] = str(clip_path)
        u = ups_stats(self.info["stations"][st]["ups_samples"])
        if u:
            # (the game's own ticks over the measured window; wall time over the recorded ticks counted the
            # recorder's 2 s lead too)
            self.info["stations"][st]["game_ups"] = u["avg"]
        self.say("station %s: UPS %s" % (st, "avg %.1f, lowest second %.1f" % (u["avg"], u["min"]) if u else "unmeasured"))
        if not recorder:
            return
        for f in ("%s_lanes.json" % name, "%s_truth.jsonl" % name):
            shutil.copyfile(so / f, self.out / f)
        self.say("station %s recorded in %.0f s (%.1f MB)" % (st, time.time() - t0, (self.out / ("%s_truth.jsonl" % name)).stat().st_size / 1e6))

    def wait_loaded(self, st, at, least, most):
        """Waits at a station until the client's view has loaded (its truth log's `ready` answer: the bridge's belt
        load over, no chunk in view undrawn, a draw job applied, twice in a row a second apart), at least `least` s,
        at most `most` (then it goes on and says so). A slow PC's first load took ~35 s, past a fixed settle."""
        t0 = time.time()
        self.say("station %s at %s: waiting for the client's view to load (%.0f..%.0f s)" % (st, at, least, most))
        pos = self.log_file.stat().st_size if self.log_file.exists() else 0
        ok_in_row, last = 0, None
        while time.time() - t0 < most:
            self.cmd("ready")
            time.sleep(1.0)
            try:
                with open(self.log_file, "rb") as f:
                    f.seek(pos)
                    chunk = f.read()
            except OSError:
                chunk = b""
            nl = chunk.rfind(b"\n")
            if nl >= 0:
                pos += nl + 1
                for line in chunk[:nl].decode("utf-8", "replace").splitlines():
                    if line.startswith('{"f"') and '"ready"' in line:
                        try:
                            last = json.loads(line).get("ready")
                        except ValueError:
                            pass
            ok = bool(last) and bool(last.get("belts")) and int(last.get("undrawn", 1)) == 0 and bool(last.get("applied"))
            ok_in_row = ok_in_row + 1 if ok else 0
            if ok_in_row >= 2 and time.time() - t0 >= least:
                self.say("station %s: view loaded after %.0f s" % (st, time.time() - t0))
                self.info.setdefault("loaded_s", {})[st] = round(time.time() - t0, 1)
                return True
        self.say("station %s: the view didn't report loaded in %.0f s (last: %s); going on" % (st, most, last))
        self.info.setdefault("loaded_s", {})[st] = None
        return False

    def game_tick(self):
        try:
            return int(self.rc("/sc rcon.print(game.tick)").strip().splitlines()[-1])
        except (ValueError, IndexError):
            return -1

    level_lua = ""  # (belt_truth_release: Lua for the bridge's rate level, read with every UPS sample)

    def _sample(self, levels):
        """[now, the game's tick]; with `level_lua` the bridge's rate level at that tick goes to `levels` ([tick, level]; None: no answer)."""
        if not self.level_lua:
            return [time.time(), self.game_tick()]
        said = self.rc("/sc __factorio-3d-bridge__ rcon.print('at '..game.tick..' level '..tostring(%s))" % self.level_lua) or ""
        m = re.search(r"at (\d+) level (\d+)?", said)
        tick = int(m[1]) if m else -1
        levels.append([tick, int(m[2]) if m and m[2] else None])
        return [time.time(), tick]

    def _toggle(self, tg, st, shots_dir):
        """A live switch at its time: the bridge's over RCON (/f3d-bs), the client's through the command file (the
        debug menu's switch); a new segment from the game tick it went in on, a screenshot 4 s into it."""
        tg["done"] = True
        tick = self.game_tick()
        if tg["target"] == "bridge":
            did = self.rc("/f3d-bs %s %s" % (tg["name"], tg["value"])).strip()[:200]
        elif tg["target"] == "rcon":
            # (v2-build-flicker) "<t>:rcon:<label>=<lua>": Lua in the scratch map's level state (the track's BT helpers),
            # e.g. a belt mined or built mid-line; its segment is labelled <label>
            did = self.rc("/sc " + tg["value"]).strip()[:200] or "ran"
        else:
            self.cmd("switch", "%s=%s" % (tg["name"], tg["value"]))
            did = "sent to the client (its answer is in the draw log)"
        n = len(self.info["segments"])
        label = "s%d %s=%s" % (n, tg["name"], tg["value"])
        self.info["segments"].append([label, tick])
        self.say("toggle at %.0f s, tick %d: %s %s=%s: %s" % (time.time() - self.rec_t0, tick, tg["target"], tg["name"], tg["value"], did))
        shot = (shots_dir / ("%s_%s_seg%d.png" % (self.label or "run", st, n))).as_posix()
        threading.Timer(4.0, lambda: self.cmd("shot", shot)).start()

    def _detector(self, st, stop, shots_dir):
        """Live: a packed-straight row drawn with a gap over 0.45 tile away from its ends: a burst of frames, at most
        three a station, 5 s apart."""
        if st not in ("A", "W"):
            return
        rows = [-25, -24, -23, -22, -21, -20, -18, -17, -16, -15, -14, -13, -12, -11]
        bursts, last = 0, 0.0
        try:
            f = open(self.log_file, encoding="utf-8")
        except OSError:
            return
        f.seek(0, 2)
        buf = ""
        while not stop["stop"] and bursts < 3:
            chunk = f.read()
            if not chunk:
                time.sleep(0.05)
                continue
            buf += chunk
            lines = buf.split("\n")
            buf = lines.pop()
            for line in lines[-3:]:
                if "\"k\"" not in line[:300]:
                    continue
                try:
                    d = json.loads(line)
                except ValueError:
                    continue
                if "k" not in d:
                    continue
                lanes = {}
                vr = d.get("vr") or [-27, -1e9, 27, 1e9]
                xlo, xhi = max(-27.0, vr[0] + 1.0), min(27.0, vr[2] - 1.0)
                for name, lat, shown, xs in d["k"]:
                    if not shown:
                        continue
                    xs = C.points(xs)
                    for i in range(0, len(xs) - 1, 2):
                        x, y = xs[i] / 256.0, xs[i + 1] / 256.0
                        if xlo <= x <= xhi:
                            for r in rows:
                                if r <= y < r + 1:
                                    lanes.setdefault((r, y >= r + 0.5), []).append(x)
                gap = None
                for key, v in lanes.items():
                    v.sort()
                    for p, q in zip(v, v[1:]):
                        if 0.45 < q - p < 2.2:  # (the racetracks' own 3-tile gap goes round: not a hole)
                            gap = (key, p, q)
                            break
                if gap and time.time() - last > 5:
                    bursts += 1
                    last = time.time()
                    bd = shots_dir / ("%s_burst%d" % (self.label or "run", bursts))
                    self.cmd("burst", bd.as_posix(), 8)
                    self.info.setdefault("bursts", []).append({"frame": d["f"], "t": d["t"], "row": gap[0][0],
                                                               "x": [gap[1], gap[2]], "dir": str(bd)})
                    self.say("live: a gap on row y=%d x %.2f..%.2f at frame %d: burst to %s" % (gap[0][0], gap[1], gap[2], d["f"], bd))

    def stop(self):
        if self.client is not None and self.client.poll() is None:
            subprocess.run(["taskkill", "/F", "/T", "/PID", str(self.client.pid)], capture_output=True)
            try:
                self.client.wait(timeout=20)
            except subprocess.TimeoutExpired:
                pass
        if self.server is not None:
            try:
                self.server.cleanup()
            except Exception as e:  # noqa: BLE001
                self.say("server cleanup: %s" % e)
        gone = []
        for p in ([self.client.pid] if self.client else []) + ([] if self.server is None or self.server.proc is None else [self.server.proc.pid]):
            if pid_alive(p):
                gone.append(p)
        if (self.out / "stream.bin").exists():
            (self.out / "stream.bin.json").write_text(json.dumps({"rects": self.rects(), "window": self.a.window}))
        if (self.out / "spikes.log").exists():
            self.info["spike_log"] = str((self.out / "spikes.log").resolve())
        self.info["left_running"] = gone
        (self.out / "run.json").write_text(json.dumps(self.info, indent=1))
        self.say("client and server stopped%s" % (" (still running: %s)" % gone if gone else ""))


HELD_LOCK = [None]  # the lock a --repeat / --compare command holds across its runs (--lock-hold run)


_TELEMETRY = [None]


def _bt_telemetry_start(a):
    try:
        if str(ROOT / "tools") not in sys.path:
            sys.path.insert(0, str(ROOT / "tools"))
        import test_telemetry  # noqa: E402
        if getattr(a, "fixture", None):
            fx = pathlib.Path(str(a.fixture)).name
            suite = f"belt_truth.py --fixture {fx}"
            suite_key = f"belt_truth:fixture:{fx}"
            steps = [fx]
        elif getattr(a, "save", None):
            sv = pathlib.Path(str(a.save)).name
            suite = f"belt_truth.py --save {sv}"
            suite_key = "belt_truth:save"
            n_sides = (2 if getattr(a, "compare", None) else 1) * max(1, int(getattr(a, "repeat", 1) or 1))
            steps = [f"save:{i + 1}" for i in range(n_sides)]
        else:
            sts = [s for s in str(getattr(a, "stations", "") or "").split(",") if s]
            suite = f"belt_truth.py --stations {','.join(sts)}" if sts else "belt_truth.py"
            suite_key = "belt_truth:track"
            n_sides = (2 if getattr(a, "compare", None) else 1) * max(1, int(getattr(a, "repeat", 1) or 1))
            steps = [f"station:{st}" for _ in range(n_sides) for st in sts] if sts else ["track"]
        exe = "fixture" if getattr(a, "fixture", None) else ("replay" if getattr(a, "replay", None) else "window")
        prof = str(getattr(a, "profile", "") or ("bare" if getattr(a, "bare", False) else "shipped"))
        t = test_telemetry.start_telemetry(suite, suite_key, checks=steps, repo=ROOT, profile=prof, execution=exe)
        _TELEMETRY[0] = t
        return t
    except Exception:
        return None


def _bt_telemetry_step(action, name):
    t = _TELEMETRY[0]
    if t is None:
        return
    try:
        if action == "start":
            t.set_current(name)
        elif action == "done":
            t.mark_done(name)
    except Exception:
        pass


def live(a, out, client_args, bridge_cmds, label=""):
    held = HELD_LOCK[0] is not None and HELD_LOCK[0].held
    lock = HELD_LOCK[0] if held else WindowLock(owner=getattr(a, "lock_id", "") or BRANCH, wait=a.lock_wait)
    r = Run(a, out, client_args, bridge_cmds, label)
    PHASES.clear()
    t_lock = time.time()
    if not held:
        lock.acquire()
    PHASES["lock_wait"] = round(time.time() - t_lock, 1)
    t_run = time.time()
    try:
        t_start = time.time()
        r.start()
        PHASES["start_total"] = round(time.time() - t_start, 1)
        for i, st in enumerate(r.stations()):
            step_name = "save" if getattr(a, "save", None) else f"station:{st}"
            _bt_telemetry_step("start", step_name)
            t_st = time.time()
            r.station(st, i == 0)
            PHASES["station_" + st] = round(time.time() - t_st, 1)
            PHASES["settle_" + st] = (r.info.get("loaded_s") or {}).get(st)
            _bt_telemetry_step("done", step_name)
        time.sleep(1.5)
    finally:
        t_stop = time.time()
        r.stop()
        PHASES["stop"] = round(time.time() - t_stop, 1)
        PHASES["run_total"] = round(time.time() - t_run, 1)
        r.info["phases_s"] = dict(PHASES)
        (r.out / "run.json").write_text(json.dumps(r.info, indent=1))
        print("[phases] %s" % json.dumps(PHASES), flush=True)
        if not held:
            lock.release()
    import test_profile
    test_profile.require_zenith_in_log(pathlib.Path(out) / "godot.log", getattr(a, "allow_no_zenith_pack", False))
    return out


def live_session(a, base, passes, args, bridge_cmds, plan_text=""):
    """--session shared: the passes [{"name", "label", "live", "args"}] (in order) in ONE scratch server and ONE client: the
    first pass launches the client with `args`; each pass applies its live switches (`switch <id>=on|off|default`), the character
    goes back to the first station and the view settles (a quiet gate before each measured window), then the stations are
    recorded as in a single run, into the pass's own folder. Returns the pass folders in order."""
    held = HELD_LOCK[0] is not None and HELD_LOCK[0].held
    lock = HELD_LOCK[0] if held else WindowLock(owner=getattr(a, "lock_id", "") or BRANCH, wait=a.lock_wait)
    first = passes[0]
    r = Run(a, base / first["name"], args, bridge_cmds, first["label"])
    r.shared = True
    PHASES.clear()
    t_lock = time.time()
    if not held:
        lock.acquire()
    PHASES["lock_wait"] = round(time.time() - t_lock, 1)
    t_run = time.time()
    outs = []
    try:
        t_start = time.time()
        r.start()
        PHASES["start_total"] = round(time.time() - t_start, 1)
        for k, p in enumerate(passes):
            t_pass = time.time()
            if k > 0:
                r.begin_pass(base / p["name"], p["label"], p["args"])
            r.info["client_args"] = p["args"]
            r.info["session"] = {"mode": "shared", "pass": k + 1, "of": len(passes), "first_pass": first["name"],
                                 "launch_args": list(args), "live": [list(s) for s in p["live"]],
                                 "client_started_once": True, "plan": plan_text}
            r.say("pass %d of %d (shared session)%s" % (k + 1, len(passes), (": live " + " ".join("%s=%s" % s for s in p["live"])) if p["live"] else ""))
            r.apply_live(p["live"])
            if p.get("rejoin"):
                r.rejoin()
            for i, st in enumerate(r.stations()):
                step_name = "save" if getattr(a, "save", None) else f"station:{st}"
                _bt_telemetry_step("start", step_name)
                t_st = time.time()
                r.station(st, k == 0 and i == 0, again=(k > 0 and i == 0))
                PHASES["station_%s_%d" % (st, k + 1)] = round(time.time() - t_st, 1)
                _bt_telemetry_step("done", step_name)
            time.sleep(1.5)
            PHASES["pass_%d" % (k + 1)] = round(time.time() - t_pass, 1)
            r.info["phases_s"] = dict(PHASES)
            (r.out / "run.json").write_text(json.dumps(r.info, indent=1))
            outs.append(r.out)
    finally:
        t_stop = time.time()
        r.stop()
        PHASES["stop"] = round(time.time() - t_stop, 1)
        PHASES["run_total"] = round(time.time() - t_run, 1)
        print("[phases] %s" % json.dumps(PHASES), flush=True)
        if not held:
            lock.release()
    import test_profile
    test_profile.require_zenith_in_log(base / first["name"] / "godot.log", getattr(a, "allow_no_zenith_pack", False))
    return outs


# --- replay: a recorded stream (--belt-record) into a windowed client, no server ---------------------------

def read_stream(path):
    """[(arrival usec, frame, datagram bytes)] of a --belt-record file."""
    import struct
    out = []
    data = pathlib.Path(path).read_bytes()
    o = 0
    while o + 16 <= len(data):
        n, us, fr = struct.unpack_from("<IqI", data, o)
        o += 16
        if o + n > len(data):
            break
        out.append((us, fr, data[o:o + n]))
        o += n
    return out


def replay(a, out):
    """Sends the recording's datagrams to a windowed client at their recorded pace (from its first datagram on,
    once the client has said hello), answering nothing; the client logs what it draws. No game truth: the report
    is from the draw log alone."""
    import socket
    out = pathlib.Path(out)
    out.mkdir(parents=True, exist_ok=True)
    dgs = read_stream(a.replay)
    if not dgs:
        raise SystemExit("no datagrams in %s" % a.replay)
    side = pathlib.Path(str(a.replay) + ".json")
    meta = json.loads(side.read_text()) if side.exists() else {}
    rects = meta.get("rects") or {n: r[1] for n, r in T.REGIONS.items()}
    lock = WindowLock(owner=getattr(a, "lock_id", "") or BRANCH, wait=a.lock_wait)
    lock.acquire()
    client = None
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 8 << 20)
    sock.bind(("127.0.0.1", PORTS[0]))
    sock.settimeout(1.0)
    log_file = out / "client_draw.jsonl"
    cmd_file = out / "client_cmd.txt"
    cmd_file.write_text("log\ton\n")
    try:
        cfg = out / "settings.cfg"
        settings(cfg, a.window, profile_choice(a) == "bare", a.fps_cap or 0)
        import test_profile
        profile = test_profile.for_tool(profile_choice(a), ROOT, allow_no_zenith_pack=getattr(a, "allow_no_zenith_pack", False))
        args = [godot_exe(a.godot), *getattr(a, "godot_arg", []), "--path", str(ROOT / "client"), "--audio-driver", "Dummy",
                "--log-file", str((out / "godot.log").resolve()), "--",
                "--factorio-port=%d" % PORTS[0], "--port=%d" % CLIENT_PORT, "--settings-file=%s" % cfg,
                *profile["args"], "--camera=0,85,%.2f,ortho" % (a.size / 0.65), "--sky=@0", "--server-first=off",
                "--belt-truth-log=%s" % log_file.as_posix(),
                "--belt-truth-rect=%s" % ";".join("%g,%g,%g,%g" % tuple(r) for r in rects.values()),
                "--belt-truth-cmd=%s" % cmd_file.as_posix(),
                *with_spike_log_args(a.client_arg, out, getattr(a, "spike_log", "on"))]
        client = owner_game.open_window(args, cwd=str(ROOT), stdout=open(out / "client.out", "w", encoding="utf-8", errors="replace"),
                                  stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, **low_priority(a))
        print("replay: %d datagrams, %.0f s; waiting for the client's hello" % (len(dgs), (dgs[-1][0] - dgs[0][0]) / 1e6), flush=True)
        t0 = time.time()
        while True:
            try:
                _, addr = sock.recvfrom(65536)
                break
            except socket.timeout:
                if client.poll() is not None or time.time() - t0 > a.join_timeout:
                    raise SystemExit("FAIL: the client never said hello")
        dest = ("127.0.0.1", CLIENT_PORT)
        start, us0 = time.perf_counter(), dgs[0][0]
        shots = 0
        for k, (us, fr, data) in enumerate(dgs):
            wait = (us - us0) / 1e6 - (time.perf_counter() - start)
            if wait > 0:
                time.sleep(wait)
            sock.sendto(data, dest)
            el = time.perf_counter() - start
            if el >= shots * a.shot_every:
                with open(cmd_file, "a", encoding="utf-8") as f:
                    f.write("shot\t%s\n" % (out / "shots" / ("replay_%03d.png" % shots)).as_posix())
                shots += 1
            if client.poll() is not None:
                raise SystemExit("FAIL: the client stopped during the replay")
        time.sleep(2.0)
    finally:
        if client is not None and client.poll() is None:
            subprocess.run(["taskkill", "/F", "/T", "/PID", str(client.pid)], capture_output=True)
        sock.close()
        lock.release()
    frames, rws, shots_l, _ = C.read_client(log_file)
    d = C.drawn_only(frames, {k: tuple(v) for k, v in rects.items()}, every=max(10, a.every))
    print("\nREPLAY of %s (window; NO GAME TRUTH in a replay: these numbers are from the draw log alone, so a hole here"
          " is a gap between drawn neighbours on a row, not a game item missing)" % a.replay)
    print("(every %d-th frame and the one after it of %d frames)" % (max(10, a.every), len(frames)))
    print("%-16s %8s %8s %8s %8s" % ("region", "frames", "items", "gaps", "backward"))
    for reg, c in sorted(d.items()):
        print("%-16s %8d %8d %8d %8d" % (reg, len(frames), c["items"], c["gaps"], c["backward"]))
    by = collections.Counter("%s / %s" % (C.CAUSES.get(e["cause"], e["cause"]), C.RESULTS.get(e["result"], e["result"])) for e in rws)
    secs = max(1e-3, (frames[-1][4] - frames[0][4]) / 1000.0) if len(frames) > 1 else 1.0
    print("rewrites a second: %s" % ", ".join("%s %.1f" % (k, v / secs) for k, v in by.most_common()))
    print("screenshots: %d in %s" % (len(shots_l), out / "shots"))
    return 0


# --- the report ------------------------------------------------------------------------------------------

# (v2-own-actions) stations whose puts and takes are timed against the client's game clock (belt_truth_actions.py):
# F the client's own Z drops and F picks, Z its Z drops, M inserters' puts and takes, D drills' puts
ACTION_STATIONS = ("F", "Z", "M", "D")


def analyze(out, a=None, quiet=False):
    out = pathlib.Path(out)
    info = json.loads((out / "run.json").read_text()) if (out / "run.json").exists() else {}
    saved = "save" in (info.get("stations") or {})
    frames, rws, shots, switches = C.read_client(out / "client_draw.jsonl", compact=True)
    clocks = {}
    if (out / "client_draw.jsonl").exists():
        try:
            import belt_truth_actions as BA
            clocks = BA.read_frame_clocks(out / "client_draw.jsonl")
        except (OSError, ValueError):
            clocks = {}
    rects = {"save": T.save_case_rect(tuple(info["stations"]["save"]["at"]), info.get("size", 36))} if saved else \
        {n: r[1] for n, r in T.REGIONS.items()}
    if info.get("rects"):
        rects = {k: tuple(v) for k, v in info["rects"].items()}
    data = pathlib.Path(info["truth_dir"]) if info.get("truth_dir") else out  # (a fixture's replay: the recorded truth)
    result = {"stations": {}, "rows": [], "frame_cap": info.get("fps_cap_choice") or "purpose belts; cap %s" % (info.get("fps_cap") or "none")}
    every = getattr(a, "every", 1) if a else 1
    cap = info.get("fps_cap", 0) or 0
    for st in (info.get("stations") or {}):
        name = "bt_%s" % st
        v = station_validity(info, st, frames, cap)
        every = int((info.get("harness") or {}).get("truth_every", 1) or 1)
        if every > 1:
            # (measured on station A, 4 CPUs: holes 8 -> 47 -> 127, backward steps 4 -> 26,948 -> 71,576 at every
            # 1 / 2 / 4 ticks: items change lines every tile, and the filled ticks place them a tick off there)
            v = dict(v, why=list(v["why"]) + ["the game's truth sampled every %d ticks (an experiment: holes and "
                                                "backward steps come out far higher than measured every tick)" % every])
        if not info["stations"][st].get("recorder", True) or (info.get("harness") or {}).get("client_log") == "frames":
            # (--recorder off: the harness's cost measured, nothing to compare)
            result["stations"][st] = {"frames": len(frames), "validity": v, "evidence": {"validity": validity_text(v)}}
            if not quiet:
                print("station %s: %s" % (st, validity_text(v)))
            continue
        lanes_meta = json.loads(C.read_text(C.existing(data / ("%s_lanes.json" % name))))
        regions = info["stations"][st].get("regions") or (["save"] if st == "save" else T.regions_of(st))
        lanes = C.Lanes(lanes_meta, regions)
        ticks, items, names = C.read_truth(C.existing(data / ("%s_truth.jsonl" % name)), compact=True)
        segs = [(lab, (-1e18 if tk < 0 else tk)) for lab, tk in info.get("segments", [["all", -1]])]
        st_frames = frames
        cut = (info.get("station_cut") or {}).get(st)
        if cut:
            st_frames = [(f[0], f[1], view_cut(f[2], cut, (info.get("station_follow") or {}).get(st)), f[3], f[4])
                         for f in frames]
        an = C.Analysis(lanes, ticks, items, st_frames, rws, rects, regions,
                        packed=(T.PACKED if st != "save" else ()), settle_s=0.0, every=every, segments=segs).run()
        rows = an.table()
        more = not_judged(rows, an.frames, ticks, info["stations"][st].get("record_s"), info.get("recorded_validity") is not None)
        v = dict(v, why=list(v["why"]) + more[0], drawn=more[1])
        if st in T.WALK or info["stations"][st].get("walk"):
            for r in rows:
                r["region"] += " (walking)"
        kbs = bs_rates(pathlib.Path(info.get("udp_trace") or (out / "udp.jsonl")), an.frames, segs, an.t_lo, an.t_hi,
                       per_tick=info.get("recorded_validity") is not None)
        for r in rows:
            r["bs_kb_s"] = kbs.get(r["segment"])
        result["rows"].extend(rows)
        ev = evidence(out, an, shots, st)
        for r in rows:
            if r.get("vanish_events"):
                ev["vanished_%s" % r["region"]] = "; ".join(
                    "tick %d +%d %s at (%.1f, %.1f) on %s" % (e["t0"], e["ticks"], e["how"], e["x"], e["y"], e["line_type"])
                    for e in r["vanish_events"][:12])
        if info["stations"][st].get("game_ups"):
            ev["game_ups"] = "%.0f while recorded (wall time of the recording; under about 55 the recorder slowed the game)" %                 info["stations"][st]["game_ups"]
        if len(an.frames) > 1:
            secs = max(1e-3, (an.frames[-1][4] - an.frames[0][4]) / 1000.0)
            fps = len(an.frames) / secs
            # What the motion measures see is frames a GAME second (the drawn ticks between frames), not the wall's:
            # the same for a live run, and a replay's (recorded deltas) is the recording's whatever its window ran at.
            steps = sorted(b[1] - a[1] for a, b in zip(an.frames, an.frames[1:]) if b[1] > a[1])
            gfps = 60.0 / steps[len(steps) // 2] if steps else fps
            if info.get("recorded_validity") is not None:
                fps, secs = gfps, len(an.frames) / max(1e-3, gfps)  # (a replay's wall clock measures nothing)
                ev["frame_rate"] = "%.0f frames a game second (what motion is measured at; a replay's own wall rate not used)" % gfps
            else:
                ev["frame_rate"] = "%.0f fps over %.0f s (wall), %.0f frames a game second (what motion is measured at)" % (
                    fps, secs, gfps)
            notes = []
            for r in rows:
                r["fps"] = round(fps, 1)
                r["game_fps"] = round(gfps, 1)
                reg = r["region"].replace(" (walking)", "")
                um = C.unmeasured([l["speed"] for l in lanes.lines.values() if l["region"] == reg], gfps, steps)
                r["unmeasured"] = um
                if um["all_motion"]:
                    r["backward"] = r["setbacks"] = r["spread_max"] = None
                if um["all_frozen"]:
                    r["frozen_pct"] = None
                if um["motion"] or um["frozen"]:
                    notes.append("%s: backs/setbk/spread %s%s" % (
                        r["region"], ("UNMEASURED (shown '-')" if um["all_motion"] else "unmeasured on %s lanes (the numbers are "
                                      "the slower lanes' only)" % "/".join(um["motion"])) if um["motion"] else "measured",
                        ("; frz%% unmeasured on %s lanes" % "/".join(um["frozen"])) if um["frozen"] else ""))
            if notes:
                ev["unmeasured"] = ("at %.0f frames a game second (every tier needs a cap of %d: %s); " % (
                    gfps, frame_cap.belt_cap(None), "--fps-cap auto, or run when the PC is quiet")) + "; ".join(notes)
        ev["validity"] = validity_text(v)
        ev["judged"] = C.drawn_text(v["drawn"], (v.get("ups") or {}).get("avg"), (v.get("fps") or {}).get("avg"))
        dc = C.draw_clock_offset_stats(an.frames, clocks) if clocks else None
        if dc is not None:
            ev["v2_draw_clock"] = "t - t2[0] median %.2f ticks, p95 %.2f (v2 %s clock t; + = behind, informational)" % (
                dc["lag_med"], dc["lag_p95"], "behind" if dc["lag_med"] > 0.05 else "at")
            for r in rows:
                r["v2_draw_clock_lag_med"] = dc["lag_med"]
                r["v2_draw_clock_lag_p95"] = dc["lag_p95"]
        if info["stations"][st].get("clip"):
            ev["clip"] = info["stations"][st]["clip"]
        for r in rows:
            u, f = v.get("ups") or {}, v.get("fps") or {}
            r["ups_avg"], r["ups_min"] = u.get("avg"), u.get("min")
            r["fps_avg"], r["fps_low1"], r["slow_pct"] = f.get("avg"), f.get("low1"), f.get("slow_pct")
            r["valid"] = not v["why"]
            if v["why"]:
                r["verdict_gates"] = r["verdict"]
                r["verdict"] = "INVALID: " + "; ".join(v["why"])
        st_entry = {"frames": len(an.frames), "ticks": [an.t_lo, an.t_hi], "evidence": ev,
                    "holes": sorted(an.holes, key=lambda h: -h["items"])[:10], "validity": v}
        if dc is not None:
            st_entry["v2_draw_clock"] = dc
            # Kept stationary saves only. Three extra passes are offline diagnostics, never gates.
            if getattr(a, "analyze", "") and st == "save" and not info["stations"][st].get("walk"):
                matched = C.matched_bus_diagnostic(an, ticks, clocks)
                if matched:
                    st_entry["matched_bus"] = matched
                    ev["matched_bus"] = ("%d frames, %d item-frames outside the rectangle. "
                                         "View / rectangle / rectangle at v2 draw tick, gaps %s, holes (2+) %s" % (
                                             matched["frames"], matched["outside_item_frames"],
                                             " / ".join(str(matched[k]["gaps"]) for k in ("view", "inner", "draw")),
                                             " / ".join(str(matched[k]["holes_any"]) for k in ("view", "inner", "draw"))))
        result["stations"][st] = st_entry
        if st in ACTION_STATIONS:
            # (v2-own-actions) how late puts and takes are drawn against the client's game clock, not the drawn tick
            try:
                import belt_truth_actions as BA
                acts = BA.action_lags(lanes, an.ticks, items, an.frames, regions,
                                      BA.read_frame_clocks(out / "client_draw.jsonl"))
                result["stations"][st]["actions"] = acts
                for k, line in enumerate(BA.text(acts)):
                    ev["actions_%d" % k] = line
            except (OSError, ValueError, KeyError) as e:
                ev["actions"] = "not measured: %s" % e
        if not quiet:
            print("\nstation %s: %d frames against ticks %d-%d" % (st, len(an.frames), an.t_lo, an.t_hi))
            print(C.format_table(rows))
            for k, v in ev.items():
                print("  %s: %s" % (k, v))
    try:
        prof = [l for l in pathlib.Path(info.get("godot_log") or (out / "godot.log")).read_text(errors="replace").splitlines()
                if l.startswith("[profile]")]
    except OSError:
        prof = []
    result["client_profile"] = prof[-1] if prof else info.get("profile", "")
    result["look"] = info.get("look", "")
    result["session"] = info.get("session") or {"mode": "per-run"}
    fails = [r for r in result["rows"] if r["verdict"].startswith("FAIL")]
    result["valid"] = all(not s.get("validity", {}).get("why") for s in result["stations"].values()) and bool(
        result["stations"])
    # (an invalid run gets no PASS or FAIL: None)
    result["pass"] = (not fails and bool(result["rows"])) if result["valid"] else None
    if (out / "spikes.log").exists():
        result["spike_log"] = str((out / "spikes.log").resolve())
    (out / "report.json").write_text(json.dumps(result, indent=1, default=str))
    _record_metrics(out, info, result, saved, a)
    return result


METRIC_ROW_KEYS = ("drawn_pct", "strict_pct", "phantom_pct", "holes", "holes_any", "hole_items_max",
                   "group_vanish", "backward", "setbacks", "frozen_pct", "split_motion", "untouched_rewrites",
                   "rewrites_s", "big_drops", "gaps", "gaps_min", "gaps_ticks_max", "joint", "bs_kb_s")
METRIC_GATE_KEYS = ("slow_pct", "ups_avg", "fps_low1")


def _record_metrics(out, info, result, saved, a=None):
    """Publish row verdicts and station timing gates separately. Replays use diagnostic keys only."""
    try:
        # A rescore is not another capture. Its checkout may differ from the one that ran the game.
        if getattr(a, "analyze", None) or getattr(a, "from_run", None):
            return
        import test_telemetry
        args = info.get("client_args") or []
        eng = "v1" if "--belt-engine=v1" in args else "v2" if "--belt-engine=v2" in args else "default"
        scene = "save" if saved else "track"
        fixture = (getattr(a, "fixture", None) or (info.get("session") or {}).get("fixture")
                   or info.get("truth_dir") or info.get("recorded_validity") is not None)
        mode = "fixture" if fixture else ("replay" if getattr(a, "replay", None) else "window")
        live = mode == "window"
        prefix = "belt_truth." + ("" if live else "diag.%s." % mode) + "%s.%s." % (scene, eng)
        try:
            at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime((out / "run.json").stat().st_mtime))
        except OSError:
            at = None
        prov = test_telemetry.git_provenance(ROOT)
        env = {"server": "factorio" if live else mode, "execution": mode, "scene": scene, "engine": eng}
        how = "belt_truth, %s, %s, %s" % (mode, scene, pathlib.Path(out).name)

        def emit(key, values, status):
            # The sidecar excludes FAIL from passing metrics even on a well-timed capture.
            test_telemetry.record_metrics(
                prefix + key, values, valid=status == "PASS", status=status,
                qualifies_production=live and status == "PASS", env=env,
                commit=str(prov.get("commit") or ""), dirty=prov.get("dirty"),
                branch=str(prov.get("branch") or ""), how=how, at=at,
            )

        def slug(s):
            return re.sub(r"[^a-z0-9]+", "_", str(s).lower()).strip("_")

        for r in result.get("rows") or []:
            if not r.get("game_items"):
                continue
            seg = slug(str(r.get("segment") or "").split(" ")[0])
            key = slug(r.get("region")) + ("." + seg if seg and seg not in ("all", "whole") else "")
            verdict = str(r.get("verdict") or "")
            status = "INVALID"
            if r.get("valid") and verdict.startswith("PASS"):
                status = "PASS"
            elif r.get("valid") and verdict.startswith("FAIL"):
                status = "FAIL"
            emit(key, {k: r.get(k) for k in METRIC_ROW_KEYS}, status)
        for st, s in (result.get("stations") or {}).items():
            v = s.get("validity") or {}
            u, f = v.get("ups") or {}, v.get("fps") or {}
            emit("station_" + slug(st),
                 {"slow_pct": f.get("slow_pct"), "ups_avg": u.get("avg"), "fps_low1": f.get("low1")},
                 "PASS" if v.get("why") == [] else "INVALID")
    except Exception:
        pass


# --- the validity gate: a run that lags measures the harness, not the client -------------------------------
# A run is valid only if the game held 59.5 UPS on average over the measured window and the client drew 58 frames a second
# on average and 50 in every second, whatever its cap (one under 60 can't be judged), at most 1% of its frames slower than 1.25x the cap's frame time.
# Whatever slows a run, a heavy log of its own too, shows there. An invalid run gets no PASS or FAIL: its late
# updates desync the client and count holes the harness made (owner: "like 40 UPS and 20 FPS ... desync every time").
UPS_MIN = 59.5
FPS_MIN, FPS_WORST, CAP_MIN = 58.0, 50.0, 60  # frames a second on average, in the worst whole second; the lowest cap that can be judged
SLOW_FRAME = frame_cap.SLOW_FRAME  # (1.25 x the cap's frame time: a frame "under the cap")
SLOW_SHARE_MAX = 1.0  # % of frames


def analyze_timed(out, a):
    """analyze() with its wall time printed: the comparison between runs is not free (the window lock is released)."""
    t0 = time.time()
    res = analyze(out, a, quiet=True)
    print("[phases] analyze %s: %.1f s" % (pathlib.Path(out).name, time.time() - t0), flush=True)
    return res


def clip_rect(r, cut, inset=0.0):
    """Rectangle r (x0, y0, x1, y1) cut to `cut` shrunk by `inset` on each side; None when nothing is left."""
    x0, y0 = max(r[0], cut[0] + inset), max(r[1], cut[1] + inset)
    x1, y1 = min(r[2], cut[2] - inset), min(r[3], cut[3] - inset)
    return (x0, y0, x1, y1) if x0 < x1 and y0 < y1 else None


def view_cut(vr, cut, follow=None):
    """A frame's view rect cut to where the game's lines were read: the recorder's rectangle a tile in and, on a walk
    (follow: scalar along x, or [fx, fy] 2D box around the view's centre), shrunk by 1.5 tiles."""
    r = clip_rect(tuple(vr) if vr else (-1e9, -1e9, 1e9, 1e9), cut, 1.0)
    if r and follow and vr:
        cx = (vr[0] + vr[2]) / 2.0
        if isinstance(follow, (list, tuple)):
            cy = (vr[1] + vr[3]) / 2.0
            r = clip_rect(r, (cx - float(follow[0]), cy - float(follow[1]), cx + float(follow[0]), cy + float(follow[1])), 1.5)
        else:
            r = clip_rect(r, (cx - follow, -1e9, cx + follow, 1e9), 1.5)
    return list(r) if r else [0.0, 0.0, 0.0, 0.0]


def truth_done(truth, how="tail"):
    """Whether the recorder's truth file ends with its `done` line. tail: only its last 1 MB is read (the
    file reaches tens of MB and was read whole every 0.5 s, the harness's own load beside the game and client);
    whole: the whole file read, as before."""
    if how == "whole":
        return '"done"' in truth.read_text(errors="replace")[-(1 << 20):]
    with open(truth, "rb") as f:
        f.seek(0, 2)
        f.seek(max(0, f.tell() - (1 << 20)))  # (the done line carries the names table: well past 200 bytes)
        return b'"done"' in f.read()


def ups_stats(samples):
    """[[wall s, game tick], ...] about a second apart -> {avg, min (the slowest stretch of about a second), n}."""
    s = [x for x in samples or [] if x[1] is not None and x[1] >= 0]
    if len(s) < 2 or s[-1][0] - s[0][0] <= 0:
        return None
    avg = (s[-1][1] - s[0][1]) / (s[-1][0] - s[0][0])
    lows = [(b[1] - a[1]) / (b[0] - a[0]) for a, b in zip(s, s[1:]) if b[0] - a[0] >= 0.5]
    return {"avg": round(avg, 1), "exact": avg, "min": round(min(lows), 1) if lows else round(avg, 1), "n": len(s)}


def fps_stats(ms, cap):
    """Frame wall times (ms, one a frame) -> {avg, low1 (fps of the 99th percentile frame), slow_pct (frames over
    SLOW_FRAME x the cap's frame time), over2x (frames over twice it), target_ms}; cap 0 (uncapped): one game tick (1000/60 ms) is the target."""
    ft = [b - a for a, b in zip(ms, ms[1:]) if b >= a]
    if len(ft) < 10:
        return None
    srt = sorted(ft)
    target = 1000.0 / (cap if cap else 60)  # uncapped: a frame is slow over 1.25 game ticks (20.8 ms)
    p99 = srt[min(len(srt) - 1, int(len(srt) * 0.99))]
    slow = sum(1 for x in ft if x > target * SLOW_FRAME)
    secs, at = [0] * int(sum(ft) / 1000.0 + 1e-6), 0.0  # (frames that ended in each whole second)
    for x in ft:
        at += x
        k = math.ceil(at / 1000.0 - 1e-6) - 1
        if 0 <= k < len(secs):
            secs[k] += 1
    return {"avg": round(1000.0 * len(ft) / max(1e-3, sum(ft)), 1), "worst_s": min(secs) if secs else None, "worst_at": secs.index(min(secs)) if secs else None, "low1": round(1000.0 / max(1e-3, p99), 1),
            "slow_pct": round(100.0 * slow / len(ft), 2), "over2x": sum(1 for x in ft if x > 2 * target),
            "frames": len(ft), "target_ms": round(target, 2)}


CAP_LOW = "a cap of %.0f frames a second: belts are judged at 60 or more"


def held(ups, fps):
    """Whether the game and the client kept their speed: [] or the reasons. What every live run of belts is held to."""
    why = []
    if ups is None:
        why.append("UPS unmeasured")
    elif ups.get("exact", ups["avg"]) < UPS_MIN:
        why.append("UPS %.2f on average < %g (its worst second %s)" % (ups.get("exact", ups["avg"]), UPS_MIN, C.fmt(ups.get("min"), "%.1f")))
    if fps is None:
        return why + ["fps unmeasured"]
    cap = 1000.0 / fps["target_ms"]
    if cap < CAP_MIN - 0.5:
        return why + [CAP_LOW % cap]
    if fps.get("avg") is not None and fps["avg"] < FPS_MIN:
        why.append("%.1f fps on average < %.0f" % (fps["avg"], FPS_MIN))
    if fps.get("worst_s") is not None and fps["worst_s"] < FPS_WORST:
        why.append("%d fps in the worst second (no. %d) < %.0f" % (fps["worst_s"], fps["worst_at"] + 1, FPS_WORST))
    return why


def validity(ups, fps):
    """The gate: [] when valid, else the reasons."""
    why = held(ups, fps)
    if fps is not None and fps["slow_pct"] > SLOW_SHARE_MAX:
        why.append("%.1f%% of frames under the cap (over %.1f ms; at most %g%%)" % (
            fps["slow_pct"], fps["target_ms"] * SLOW_FRAME, SLOW_SHARE_MAX))
    return why


def not_judged(rows, frames, ticks, record_s=None, replay=False):
    """([why the station's run is no verdict], its DrawnGate numbers): an area the game had nothing for was not compared
    ("NO DATA"), a picture that stopped or jumped, or too little of the recording compared. frames: (.., drawn tick, ..,
    .., wall ms); ticks: the game's record."""
    areas = collections.defaultdict(int)
    for r in rows:
        areas[r["region"]] += r.get("game_items") or 0
    why = ["no data of the game for %s: not compared" % name for name, n in areas.items() if not n]
    first, last = (min(ticks), max(ticks)) if ticks else (0, 0)
    gate = C.DrawnGate()
    for f in frames:
        if ticks and first <= f[1] <= last:
            gate.add(f[1], None if replay or not f[4] else f[4] / 1000.0)
    nums = gate.numbers(record_s or (last - first) / 60.0)
    return why + C.drawn_why(nums), nums


def station_validity(info, st, frames, cap):
    """A station's gate from its UPS samples and the client's frames inside its tick window (frames: (.., drawn tick,
    .., .., wall ms)). A replay carries the recording's (recorded_validity): its own wall time measures nothing."""
    rec = (info.get("recorded_validity") or {}).get(st)
    if rec is not None:
        return dict(rec, replay=True)
    s = info["stations"][st]
    samples = s.get("ups_samples") or []
    ups = ups_stats(samples)
    if ups is None and s.get("game_ups"):
        ups = {"avg": s["game_ups"], "min": None, "n": 0}
    lo, hi = (samples[0][1], samples[-1][1]) if len(samples) >= 2 else (None, None)
    ms = [f[4] for f in frames if lo is None or lo <= f[1] <= hi]
    fps = fps_stats(ms, cap)
    return {"ups": ups, "fps": fps, "why": validity(ups, fps), "cap": cap}


def too_slow_for_the_cap(v) -> str:
    """For a PC that couldn't hold the cap while the game kept its speed: which belts the run was fast enough for ("": it
    held it, or the game was slow, which lowers the frames too)."""
    u, f, cap = (v or {}).get("ups"), (v or {}).get("fps"), (v or {}).get("cap")
    if not (u and f and cap) or v.get("replay") or u["avg"] < UPS_MIN or f["slow_pct"] <= SLOW_SHARE_MAX:
        return ""
    return frame_cap.choose("belts", cap).belts_short(f["avg"])


def validity_text(v):
    u, f = v.get("ups"), v.get("fps")
    us = "UPS %s avg, %s lowest second" % (C.fmt(u and u.get("avg"), "%.1f"), C.fmt(u and u.get("min"), "%.1f"))
    fs = ("fps %.0f avg, %s worst second, %.0f 1%% low, %.2f%% frames under the cap, %d over 2x (cap %s)" % (
        f["avg"], C.fmt(f.get("worst_s"), "%d"), f["low1"], f["slow_pct"], f["over2x"], v.get("cap") or "none")) if f else "fps unmeasured"
    if v.get("note"):
        return v["note"]
    return "%s; %s; %s%s" % (us, fs, "VALID" if not v["why"] else "INVALID: " + "; ".join(v["why"]),
                             " (the recording's)" if v.get("replay") else "")


def bs_rates(path, frames, segs, t_lo, t_hi, per_tick=False):
    """KB/s of datagrams carrying `bs` (the client's --udp-trace) per segment, the segments' ticks put on the
    client's clock by its frames (drawn tick -> msec). per_tick (a replay): the seconds are the segment's game ticks
    / 60 (the recording's pace), not the replay's wall clock, so the rate doesn't move with --replay-pace."""
    if not path.exists() or not frames:
        return {}
    pts = [(f[1], f[4]) for f in frames if f[4]]
    if not pts:
        return {}

    def ms_of(t):
        return min(pts, key=lambda p: abs(p[0] - t))[1]
    bounds = []
    for i, (lab, t0) in enumerate(segs):
        a = max(t0, t_lo)
        b = segs[i + 1][1] if i + 1 < len(segs) else t_hi
        bounds.append((lab, ms_of(a) * 1000, ms_of(b) * 1000))
    tot = {lab: 0 for lab, _, _ in bounds}
    with open(path, encoding="utf-8") as f:
        for line in f:
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if "bs" not in (d.get("m") or {}):
                continue
            us = d.get("us", 0)
            for lab, a, b in bounds:
                if a <= us < b:
                    tot[lab] += d.get("b", 0)
    if per_tick:
        spans = []
        for i, (lab, t0) in enumerate(segs):
            spans.append((lab, (segs[i + 1][1] if i + 1 < len(segs) else t_hi) - max(t0, t_lo)))
        return {lab: tot[lab] / 1024.0 / max(1e-3, n / 60.0) for lab, n in spans}
    return {lab: (tot[lab] / 1024.0 / max(1e-3, (b - a) / 1e6)) for lab, a, b in bounds}


def evidence(out, an, shots, st):
    """The worst hole's tick plotted (game dots against drawn dots), the screenshot nearest it, bursts."""
    ev = {}
    near = [p for f, p in shots if ("_%s_" % st) in pathlib.Path(p).name]
    if near:
        ev["screenshots"] = "%d, first %s" % (len(near), near[0])
    if an.worst is None:
        return ev
    n, frame, t, reg, run = an.worst
    cx = sum(r[2] for r in run) / len(run)
    cy = sum(r[3] for r in run) / len(run)
    ev["worst_hole"] = "%d items on %s at (%.1f, %.1f), tick %.1f, frame %d" % (n, reg, cx, cy, t, frame)
    sh = [(abs(f - frame), p) for f, p in shots]
    if sh:
        ev["nearest_screenshot"] = "%s (%d frames away)" % (min(sh)[1], min(sh)[0])
    try:
        ev["plot"] = str(plot_hole(out, an, frame, t, cx, cy, st))
    except Exception as e:  # noqa: BLE001
        ev["plot"] = "not made: %s" % e
    return ev


def plot_hole(out, an, frame, t, cx, cy, st):
    from PIL import Image, ImageDraw
    W, H, half_w, half_h = 1400, 700, 8.0, 4.0
    img = Image.new("RGB", (W, H), (24, 24, 28))
    dr = ImageDraw.Draw(img)

    def px(x, y):
        return ((x - cx + half_w) / (2 * half_w) * W, (y - cy + half_h) / (2 * half_h) * H)
    for gx in range(int(cx - half_w) - 1, int(cx + half_w) + 2):
        a = px(gx, 0)[0]
        dr.line([(a, 0), (a, H)], fill=(50, 50, 56))
    for gy in range(int(cy - half_h) - 1, int(cy + half_h) + 2):
        b = px(0, gy)[1]
        dr.line([(0, b), (W, b)], fill=(50, 50, 56))
    game = C.game_at(an.ticks, t, an.lanes) or []
    for j, uid, p in game:
        if j not in an.lanes.lines:
            continue
        x, y, _, _ = an.lanes.at(j, p)
        if abs(x - cx) < half_w and abs(y - cy) < half_h:
            u, v = px(x, y)
            dr.ellipse([u - 7, v - 7, u + 7, v + 7], outline=(80, 160, 255), width=2)
    fr = next((f for f in an.frames if f[0] == frame), None)
    if fr:
        for d in fr[3]:
            if abs(d[0] - cx) < half_w and abs(d[1] - cy) < half_h:
                u, v = px(d[0], d[1])
                col = (255, 180, 60) if d[3] else (255, 80, 80)
                dr.ellipse([u - 4, v - 4, u + 4, v + 4], fill=col)
    dr.text((10, 10), "tick %.1f frame %d  blue rings: the game's items   red dots: drawn (records)   orange: drawn (lattice)"
            % (t, frame), fill=(230, 230, 230))
    path = out / ("worst_hole_%s.png" % st)
    img.save(path)
    return path


# --- entry -----------------------------------------------------------------------------------------------

def parse(argv):
    import test_profile
    ap = argparse.ArgumentParser(prog="belt_truth.py", description=__doc__.split("\n\n")[0])
    ap.add_argument("--size", type=float, default=16.0, help="tiles the camera frames top to bottom (16: about the owner's "
                    "zoom; 36 shows whole regions, items far smaller)")
    ap.add_argument("--window", default=None, help="the client's window (default 1920x1080, the owner's standard for all testing; "
                    "1280x720 before)")
    ap.add_argument("--preset", default="", help="a named switch set: owner-try = the owner's launcher "
                    "(art-src/launch/zenith-main-try.cmd: its client switches and --bridge-bs options as --bridge), at "
                    "1920x1080 and --profile shipped unless given")
    ap.add_argument("--gate", default="new", choices=("new", "old"), help="new (default): the coherent-motion gate on "
                    "full-lane regions too (split-motion, group vanishes, backward steps, frozen, untouched rewrites "
                    "FAIL them); old: the gates as before")
    ap.add_argument("--clip-s", type=float, default=15.0, help="seconds of mp4 of the client's window at each station "
                    "(ffmpeg 8's gfxcapture of the window alone, below-normal priority; 0 = none); --compare also writes an A|B clip per station")
    ap.add_argument("--clip-fps", type=int, default=30, help="the clip's frame rate")
    ap.add_argument("--priority", default="normal", choices=("below", "normal"), help="the client's and the scratch "
                    "server's process priority while measured: normal (default: below normal stuttered the game, the "
                    "run measured its own lag) or below (a game on the PC first; runs may come out INVALID)")
    ap.add_argument("--vsync", default="off", choices=("on", "off"), help="the client's V-Sync (off: with it on and "
                    "the cap the frames alternated about 5 / 28 ms; on = before)")
    ap.add_argument("--recorder", default="on", choices=("on", "off"), help="the game-side truth recorder (off: the "
                    "harness's own cost measured, UPS and frames only, no table)")
    ap.add_argument("--recorder-mode", default="lean", choices=("lean", "full"), help="the game-side recorder (delta "
                    "truth format): lean (default) reads a line only when its item count or its end items say it did more "
                    "than stand or move by one step (a standing chain of lines on one get_item_position), every line read "
                    "whole every --recorder-verify ticks; the same truth at about a third of the game's time on the bus; "
                    "full = every line read every tick, as before. --truth-format full always reads every line")
    ap.add_argument("--recorder-verify", type=int, default=T.LEAN_VERIFY, help="--recorder-mode lean: ticks between "
                    "whole reads of each line (staggered), the check that nothing was missed (default %(default)s)")
    ap.add_argument("--client-log", default="full", choices=("full", "frames"), help="the client's truth log: every "
                    "drawn item each frame (full) or frame times only (frames: the log's own cost measured, no table)")
    ap.add_argument("--record-s", type=float, default=12.0, help="game seconds recorded at each station")
    ap.add_argument("--settle", type=float, default=10.0, help="s at a station before recording")
    ap.add_argument("--first-load", type=float, default=15.0, help="s more at the first station (the first load; "
                    "--settle-mode fixed)")
    ap.add_argument("--settle-mode", default="loaded", choices=("loaded", "fixed"), help="loaded: wait at each station "
                    "until the client says its view has loaded (at least --settle-min, at most --settle, or "
                    "--first-load-max at the first); fixed: --settle (+ --first-load) seconds, as before")
    ap.add_argument("--settle-min", type=float, default=6.0, help="s at least at a station (settle-mode loaded)")
    ap.add_argument("--first-load-max", type=float, default=90.0, help="s at most for the first station's load")
    ap.add_argument("--stations", default="A,W,L,S,U", help="A packed rows, W the same with the character walking along "
                    "them, L loops, S splitter + side-loads, U underground, sparse, stop-go, loader line; more on request: "
                    "D drills, M machines, H hand takes, E lanes leading out, I inserters putting where others pick, Z, F, R")
    ap.add_argument("--shot-every", type=float, default=4.0)
    ap.add_argument("--client-arg", action="append", default=[], help="a client switch (repeatable)")
    ap.add_argument("--godot-arg", action="append", default=[], help="an option for Godot itself, before --path "
                    "(e.g. --godot-arg=--gpu-profile: the render stages' GPU times in the spike log); repeatable")
    ap.add_argument("--spike-log", default="on", help="per-run client spike log (<out>/spikes.log, 8 MB cap): "
                    "on (default, 33 ms), off (disabled), or <ms> threshold")
    ap.add_argument("--bridge", action="append", default=[], help='"<name> <value>": /f3d-bs before the client joins')
    ap.add_argument("--bridge-perf", action="append", default=[], help='"<name> <on|off>": /f3d-perf before the client joins')
    ap.add_argument("--compare", nargs=2, metavar=("A", "B"), help="two runs: client switches A, then B")
    ap.add_argument("--save", default="", help="a COPY of a save instead of the track (copied again); `standard`: the "
                    "standard save, server/saves/Zenith Test Nauvis.zip (Zenith Test.zip where it is missing)")
    ap.add_argument("--at", default="0,0", help="--save: where the character stands (the camera follows it)")
    ap.add_argument("--surface", default="", help="--save: the surface to put the character on (e.g. nauvis)")
    ap.add_argument("--analyze", default="", help="the report of a kept run folder")
    ap.add_argument("--every", type=int, default=1, help="compare every n-th frame (backward steps need 1)")
    ap.add_argument("--frozen-slack", type=float, default=None, metavar="TICKS", help="also report frz_slack%%: frozen only "
                    "when the drawn lane stood within TICKS either side (a lane drawn out of step is not frozen there; "
                    "frz%% and the gate unchanged)")
    ap.add_argument("--gap-reset", action="store_true", help="a frame without game data breaks the frame-to-frame "
                    "chain (backward steps, set-backs, frozen, spread); off: as before, comparable with earlier runs")
    ap.add_argument("--toggle", action="append", default=[], help='"<t s>:<bridge|client>:<name>=<value>": a live switch '
                    "t s after the first recording starts (repeatable); the report gives a segment each; "
                    '"<t s>:rcon:<label>=<lua>" runs /sc <lua> instead (the track BT helpers: a belt mined or built)')
    ap.add_argument("--after-toggle", type=float, default=15.0, help="s recorded after the last toggle")
    ap.add_argument("--out", default="")
    ap.add_argument("--godot", default="")
    ap.add_argument("--join-timeout", type=float, default=300.0)
    ap.add_argument("--lock-wait", type=float, default=600.0)
    ap.add_argument("--lock-id", default="", help="the id written into art-src/alt/runs/window.lock (default "
                    "tools/belt-truth; belt-fixture for --record/--fixture)")
    ap.add_argument("--port-base", type=int, default=None, help="the scratch ports: UDP (bridge) at the base, game +1, "
                    "RCON and the client's UDP +2 (default 36900; 37600 for --record/--fixture)")
    ap.add_argument("--session", default="shared", choices=("shared", "per-run"), help="shared (default): the runs of a "
                    "--compare / --repeat command whose client switches differ only in live switches (belt_items.gd LIVE: the "
                    "debug menu's Simulation switches) share ONE client and, live, one scratch server: each pass flips its "
                    "switches live, the character goes back to the first station and the view settles, a quiet gate (--quiet-max) "
                    "holds the measured window back until the frames are inside the validity gate again; --fixture: the "
                    "recording is played again from its first frame in the same client. Switches that aren't live keep their "
                    "own session (the reason is printed). per-run = a new client (and server) for every side and repeat, "
                    "as before. Every report says which was used. Not with --toggle, --keep-stream or --bridge-stats")
    ap.add_argument("--quiet-max", type=float, default=20.0, help="--session shared, live: s at most to wait after a switch flip "
                    "or a teleport for the client's last 120 frames to be inside the validity gate's frame time, twice a "
                    "second apart (0 = no gate); then it goes on and says so")
    ap.add_argument("--keep-data", action="store_true", help="keep the scratch server's data folder")
    ap.add_argument("--parallel-import", default="on", choices=("on", "off"), help="on: a fresh worktree's client import "
                    "runs while the scratch server starts and the track builds; off = after them")
    ap.add_argument("--fast-analysis", default="auto", choices=("auto", "on", "off"), help="the comparison with numpy "
                    "(the main checkout's venv when this Python has none), 7-10x faster (a 5-station track run: 23 s "
                    "against 161 s). auto (default): on for the track, off for --save runs (a bus region's frozen %%, "
                    "holes counted from 1 item and set-backs differ a little there); on = always; off = pure Python as "
                    "before. The track's rows were equal in 9 of 9 regions but two frozen shares 0.1 apart. Compare only "
                    "like with like; fixtures always use numpy")
    ap.add_argument("--lock-hold", default="run", choices=("run", "each"), help="run: a --repeat / --compare command holds "
                    "the window lock across all its runs; each = takes and releases it per run (another worker's run "
                    "can slip in between)")
    ap.add_argument("--client-early", default="off", choices=("on", "off"), help="on: the client starts as the scratch "
                    "server process does and boots while it loads (not with --bridge options); off = after the server "
                    "and the track are up")
    ap.add_argument("--bridge-stats", action="store_true", help="/f3d-profile on at the join; /f3d-bs counts at each "
                    "station's start and /f3d-status + counts at its end, to bridge_<station>_*.txt")
    ap.add_argument("--keep-stream", action="store_true", help="the client records every datagram it gets "
                    "(--belt-record) to <run>/stream.bin, for --replay")
    ap.add_argument("--replay", default="", help="a --belt-record file: replayed into a windowed client, no server")
    # fixtures (tools/belt_truth_fixture.py)
    ap.add_argument("--record", default="", help="record a fixture <name> (art-src/belt-fixtures/<name>): one live run "
                    "kept for replays; presets: bus-stand, bus-walk, bus-splitters, track")
    ap.add_argument("--replay-pace", choices=("fast", "recorded"), default="fast", help="--fixture: fast (default) = the replay "
                    "window uncapped and not held to the recording's wall pace, so it ends when the PC has drawn it (needs the "
                    "job lockstep; without it, recorded); recorded = capped at 30 fps and held to the recorded pace as before. "
                    "The score doesn't depend on it")
    ap.add_argument("--fixture", default="", help="replay fixture <name> (or folder) into a windowed client with no "
                    "Factorio, scored against its recorded truth. Client changes only: it can't judge a bridge change "
                    "(--bridge refused, a changed mod warned about) or a client change that asks the bridge for another "
                    "stream (hello capabilities, bfar: INVALID, exit 2) or relies on answers to new requests (bre...: "
                    "warned); judge those live")
    ap.add_argument("--no-focus", action="store_true", help="--fixture: the replay's window opens without taking the "
                    "focus from what is in front")
    ap.add_argument("--fixtures", action="store_true", help="list the fixtures kept")
    ap.add_argument("--repeat", type=int, default=1, help="--fixture: replays (and each --compare side) n times; the "
                    "spread is printed")
    ap.add_argument("--seconds", type=float, default=None, help="--record: game seconds recorded (default 90, or the "
                    "preset's; a track station each)")
    ap.add_argument("--force", action="store_true", help="--record: replace a fixture of that name")
    ap.add_argument("--allow-invalid", action="store_true", help="--record: keep the fixture even when its live run "
                    "was INVALID (lagged; marked, every replay INVALID)")
    ap.add_argument("--fps-cap", type=frame_cap.asked, default=None, metavar="auto|N|0",
                    help="the client's frame cap (Settings > Graphics fps_cap; 0 = none). auto, the default for live runs, "
                    "follows the fastest belt in the test, as motion is measured under %.4f tile a frame: yellow %d, red %d, "
                    "blue %d, turbo %d. Default for --record: %d, where only yellow belts' motion is measured. "
                    "--fixture: 30, or more where 30 would take a replay over 8 minutes (a replay is measured at the "
                    "recording's frames, not its own)" % ((C.STEP_MAX_MOTION,) + tuple(
                        frame_cap.belt_cap([s]) for s in sorted(C.TIERS)) + (RECORD_FPS_CAP,)))
    ap.add_argument("--from-run", default="", help="--record: make the fixture from this kept run (--keep-stream) "
                    "instead of running again")
    ap.add_argument("--walk", default="", help="--save: the character walks x:<from>,<to>[,<tiles/s>] (or y:...) and "
                    "back while recorded")
    ap.add_argument("--walk-follow", default="on", choices=("on", "off"), help="filter the game's delta walk truth "
                    "recorder to lines near the walking character (on; off = record the whole walk rect)")
    ap.add_argument("--walk-tight", action="store_true", help="lean 2D walk recorder: clip the walk rect (when --rect "
                    "is omitted) and 2D follow box around the walking camera so a live bus walk holds >= 59 UPS")
    ap.add_argument("--walk-follow-radius", type=float, default=None, help="explicit 2D half-box radius (tiles in X and "
                    "Y) around the walking character for the delta walk truth recorder")
    ap.add_argument("--walk-max-lanes", type=int, default=0, help="fail fast if the walk recorder's active lines at "
                    "start exceed this count (0 = unlimited)")
    ap.add_argument("--truth-format", default="", choices=("", "full", "delta"), help="the game's recorder: full (every "
                    "line every tick) or delta (only lines that changed; the same truth read back, cheaper for the game); "
                    "default full, delta for --record")
    ap.add_argument("--truth-every", type=int, default=1, help="EXPERIMENT, its runs are INVALID: the game's recorder "
                    "reads every n-th tick, the ticks between filled in by item (the game's UPS on 4 CPUs: 57.9 -> 60.1 "
                    "at 2, but station A's holes 8 -> 47 -> 127 and backward steps 4 -> 26,948 -> 71,576 at 1/2/4: "
                    "items change lines every tile and are placed a tick off there); 1 = every tick")
    ap.add_argument("--tick-poll-s", type=float, default=1.0, help="seconds between the game-tick reads over RCON "
                    "during a recording (the UPS gate's samples; 1.0 as before). Larger: fewer /sc commands into the game, "
                    "the gate's 'lowest second' then over that stretch")
    ap.add_argument("--truth-done-check", default="tail", choices=("tail", "whole"), help="how the recording's end is "
                    "found in the truth file: tail (its last 200 bytes) or whole (the whole file read each 0.5 s, as before)")
    ap.add_argument("--core-split", default="share", choices=("auto", "share", "off"), help="a CPU with big and small "
                    "cores: share (default) = the scratch server on the big cores, the client anywhere; auto = the server on the "
                    "big cores, the client on the rest; off = Windows places both (before). Nothing on a PC with one kind of "
                    "core or with --affinity")
    ap.add_argument("--affinity", type=int, default=0, help="run the scratch server and the client on this many "
                    "logical CPUs (e.g. 4: the Second PC's threads, on this desktop); 0 = all")
    ap.add_argument("--truth-upstream", default="", help="--save: also record the lanes upstream of the region along "
                    "the belt graph: <splitters back>[,<max lines in all, 1500>[,<belts after a reached splitter's outputs, 6>]] "
                    "(breadth first, nearest first; the region's lines count towards the max)")
    ap.add_argument("--rect", default="", help="--save: the region x0,y0,x1,y1 (default: round --at, --size tall; "
                    "--record: what the camera shows, along the walk)")
    ap.add_argument("--level", type=int, default=None, choices=(0, 1, 2, 3), help="the bridge's rate level held from the join on "
                    "(/f3d-rate <n> hold), as Hold 60 sets it on a slow PC: what the belts look like at level 1 to 3 at 60 UPS")
    ap.add_argument("--release", action="store_true", help="the belts' release test (belt_truth_release.py): the real client in a "
                    "16:9 window with its default settings on the owner's bus, in every state of --states; one hole on a lane that "
                    "is full in Factorio is FAIL and ends it. Red means no release")
    ap.add_argument("--states", default="", help="--release: only these states, in this order (fresh,level3,level2,level1,rejoin,surface,walk,aged; "
                    "after_slow only when named)")
    ap.add_argument("--all-numbers", action="store_true", help="--release: every state recorded to its end although one failed")
    ap.add_argument("--aged-s", type=float, default=1200.0, help="--release: how long after the join the state `aged` is recorded")
    ap.add_argument("--tree", default="", help="--release: the checkout whose client and bridge are tested (default: this one)")
    ap.add_argument("--judge", default="", help="a kept run folder judged as the release test judges it (no window)")
    test_profile.add_arguments(ap)
    a = ap.parse_args(argv)
    apply_client_preset(a, ap)
    if a.window is None:
        a.window = "1920x1080"
    C.GATE_MODE = a.gate
    C.GAP_RESET = bool(a.gap_reset)
    C.FROZEN_SLACK = a.frozen_slack
    fixture_work = bool(a.record or a.fixture)
    set_ports(a.port_base if a.port_base is not None else (37600 if fixture_work else 36900))
    a.cap_asked = a.fps_cap if isinstance(a.fps_cap, int) else None  # (--release: a player's settings unless a cap was named)
    a.lock_id = a.lock_id or ("belt-fixture" if fixture_work else BRANCH)
    if a.fps_cap is None and not a.fixture:
        a.fps_cap = RECORD_FPS_CAP if a.record else "auto"
    a.fps_auto, a.belt_speeds = a.fps_cap == "auto" and not a.fixture, None
    if a.fps_cap == "auto":  # (a live run: every tier until the game has told its belts, Run._pick_cap; a replay picks its own)
        a.fps_cap = None if a.fixture else frame_cap.belt_cap(None)
    a.at_xy = tuple(float(v) for v in a.at.split(","))
    if a.release and not a.save:
        a.save = "standard"
    if a.save == "standard":
        import belt_truth_fixture as F
        found = F.standard_save()
        if found is None:
            ap.error("--save standard: no server/saves/Zenith Test Nauvis.zip (or Zenith Test.zip)")
        a.save = str(found)
    a.rect_xy = tuple(float(v) for v in a.rect.split(",")) if a.rect else None
    if a.walk:
        import belt_truth_fixture as F
        a.walk_v = F.parse_walk(a.walk)
    a.toggles = []
    for tg in a.toggle:
        t, target, nv = tg.split(":", 2)
        if target not in ("bridge", "client", "rcon"):
            ap.error("--toggle: the target is bridge, client or rcon: %r" % tg)
        name, _, value = nv.partition("=")
        a.toggles.append({"t": float(t), "target": target, "name": name, "value": value})
    if a.release:
        import belt_truth_release
        if "--record-s" not in [str(x).split("=")[0] for x in argv]:
            a.record_s = 30.0
        belt_truth_release.defaults(a)
    return a


def invalid_reasons(res):
    """Human-readable validity failure reasons across all stations in a run report."""
    reasons = []
    for st, s in (res.get("stations") or {}).items():
        for w in (s.get("validity") or {}).get("why") or ():
            reasons.append("station %s: %s" % (st, w))
    return reasons


def word(res):
    """PASS, FAIL or INVALID (a run that lagged: no verdict); MEASURED for a --recorder off / --client-log frames run."""
    if not res.get("rows") and res.get("stations") and all("validity" in s for s in res["stations"].values()):
        return "MEASURED (harness cost only, no table: %s)" % ("valid" if res.get("valid") else "INVALID")
    if res.get("valid") is False or res.get("pass") is None:
        # (a lagging run is no pass; what its gates found red stays in the word: it was lost here, and four red runs of one
        # night were read as "no result")
        red = sum(str(r.get("verdict_gates") or r.get("verdict") or "").startswith("FAIL") for r in res.get("rows") or [])
        return "INVALID (and FAIL by its gates: %d of %d regions red)" % (red, len(res["rows"])) if red else "INVALID"
    return "PASS" if res["pass"] else "FAIL"


def exit_code(res):
    if res.get("valid") is False or res.get("pass") is None:
        return 2
    return 0 if res["pass"] else 1


def print_result(res, title=""):
    print("\n" + "=" * 100)
    if title:
        print(title)
    print("look: %s" % res.get("look", ""))
    print("client: %s" % res.get("client_profile", ""))
    ses = res.get("session") or {"mode": "per-run"}
    print("session: %s" % (("shared (pass %s of %s, one client and server started once for the command)" % (
        ses.get("pass"), ses.get("of"))) if ses.get("mode") == "shared" else "per-run (this run started its own client%s)" % (
            "" if not ses.get("fixture") else " and the fixture's replay")))
    for st, s in res["stations"].items():
        print("[frame-cap] %s; station %s: %s" % (res.get("frame_cap", ""), st, validity_text(s["validity"]) if s.get("validity") else "not measured"))
        if too_slow_for_the_cap(s.get("validity")):
            print("[frame-cap] " + too_slow_for_the_cap(s["validity"]))
    print(C.gates_text())
    print("Validity: the game's UPS >= %g on average over the measured window, the client's fps >= %.0f on average and >= %.0f "
          "in every second, at most %g%% of its frames slower than %gx the cap's frame time; otherwise INVALID (no PASS/FAIL)" % (
              UPS_MIN, FPS_MIN, FPS_WORST, SLOW_SHARE_MAX, SLOW_FRAME))
    if res["rows"]:
        print(C.format_table(res["rows"]))
    for st, s in res["stations"].items():
        for k, v in s["evidence"].items():
            print("  %s %s: %s" % (st, k, v))
    w = word(res)
    if w.startswith("INVALID"):
        reasons = invalid_reasons(res)
        print("*** INVALID RUN — DO NOT TREAT AS PASS (%s) ***" % ("; ".join(reasons) or "validity gate failed"))
    print("RESULT: %s" % w)


def clips_ab(base, a_dirs, b_dirs):
    """--compare: an A|B clip per station of the first run of each side (clip_<station>_AB.mp4 in the base folder)."""
    made = []
    a0, b0 = pathlib.Path(base) / a_dirs[0], pathlib.Path(base) / b_dirs[0]
    for clip in sorted(a0.glob("clip_*.mp4")):
        st = clip.stem[len("clip_"):]
        got = side_by_side(clip, b0 / clip.name, pathlib.Path(base) / ("clip_%s_AB.mp4" % st))
        if got:
            made.append(got)
    for m in made:
        print("A|B clip: %s" % m)
    return made


def session_mode(a, n_passes):
    """The session mode this command runs in and why (shared only for several passes and none of what a session can't keep)."""
    if getattr(a, "session", "shared") == "per-run":
        return "per-run", "--session per-run"
    if n_passes < 2:
        return "per-run", "one run"
    for why, bad in (("--toggle (a toggled switch would carry into the next pass)", a.toggles),
                     ("--keep-stream (one recording per client)", a.keep_stream),
                     ("--bridge-stats (the bridge's counters are per run)", getattr(a, "bridge_stats", False)),
                     ("--client-early on (the client starts before the server's track)", getattr(a, "client_early", "off") == "on")):
        if bad:
            return "per-run", why
    return "shared", ""


def run_sides(a, base, jobs):
    """jobs: [(folder name, label, client switches of that side as one string)] in the order they run. Returns
    ({name: run folder}, plan): the passes whose switches differ only in live ones share one client and server (a session),
    the others (and every pass with --session per-run) start their own, as live() always did."""
    sides = [(n, shlex.split(sw)) for n, _, sw in jobs]
    mode, why = session_mode(a, len(jobs))
    pl = S.plan(sides, mode, extra=a.client_arg)
    pl["why_per_run"] = why
    text = S.describe(pl)
    if why and mode == "per-run" and getattr(a, "session", "shared") != "per-run":
        text.append("  (%s: every run starts its own client)" % why)
    print("\n".join(text), flush=True)
    pl["text"] = "\n".join(text)
    outs = {}
    for g in pl["groups"]:
        names = [jobs[i][0] for i in g]
        if len(g) == 1 or mode == "per-run":
            for i in g:
                n, lab, sw = jobs[i]
                outs[n] = live(a, base / n, shlex.split(sw) + a.client_arg, a.bridge, lab)
            continue
        sub = S.plan([sides[i] for i in g], "shared", extra=a.client_arg)
        passes = []
        for i, p in zip(g, sub["passes"]):
            passes.append({"name": jobs[i][0], "label": jobs[i][1], "live": p["live"], "rejoin": p.get("rejoin", False),
                           "args": shlex.split(jobs[i][2]) + a.client_arg})
        got = live_session(a, base, passes, sub["common"], a.bridge, pl["text"])
        for n, o in zip(names, got):
            outs[n] = o
    return outs, pl


def _median_rows(stats, valid=True):
    rows = []
    for (seg, reg), d in stats.items():
        verdicts = d.get("verdicts") or []
        if not valid:
            v = "INVALID"
        elif any(str(x).startswith("FAIL") for x in verdicts):
            v = next(str(x) for x in verdicts if str(x).startswith("FAIL"))
        else:
            v = str(verdicts[-1]) if verdicts else "NO DATA"
        rows.append({
            "segment": seg,
            "region": reg,
            "drawn_pct": d["drawn_pct"][0] if "drawn_pct" in d else None,
            "frozen_pct": d["frozen_pct"][0] if "frozen_pct" in d else None,
            "rewrites_s": d["rewrites_s"][0] if "rewrites_s" in d else 0.0,
            "rewrites_changed_s": d["rewrites_changed_s"][0] if "rewrites_changed_s" in d else 0.0,
            "big_drops": int(round(d["big_drops"][0])) if "big_drops" in d else 0,
            "verdict": v,
            "valid": valid,
        })
    return rows


def compare_repeated(a, base):
    """--compare with --repeat n: A and B run alternately n times each; per row and metric, median [min..max], B
    marked "no change" where its median is inside A's range."""
    reps = {"A": [], "B": []}
    dirs = {"A": [], "B": []}
    jobs = [("%s%d" % (lab, i + 1), "%s%d" % (lab, i + 1), sw) for i in range(a.repeat) for lab, sw in zip(("A", "B"), a.compare)]
    outs, pl = run_sides(a, base, jobs)
    for n, lab, sw in jobs:
        dirs[n[0]].append(n)
        reps[n[0]].append(analyze_timed(outs[n], a))
    clips_ab(base, dirs["A"], dirs["B"])
    print("\n" + pl["text"])
    print("\n" + C.gates_text())
    for lab, sw in zip(("A", "B"), a.compare):
        for i, res in enumerate(reps[lab]):
            print("\n%s run %d: %s (window)" % (lab, i + 1, sw or "(no switches)"))
            if res["rows"]:
                print(C.format_table(res["rows"]))
    sa, sb = repeat_stats(reps["A"]), repeat_stats(reps["B"])
    print("\n" + format_repeat(sa, "A, %d live runs: median [min..max]" % a.repeat))
    print("\n" + format_repeat(sb, "B, %d live runs: median [min..max]; against A's range" % a.repeat, other=sa))
    valid_a = all(r["valid"] for r in reps["A"])
    valid_b = all(r["valid"] for r in reps["B"])
    valid = valid_a and valid_b
    cmp_res = C.compare_regressions(_median_rows(sa, valid_a), _median_rows(sb, valid_b),
                                    valid_a=valid_a, valid_b=valid_b)
    print("\n" + C.format_compare_summary(cmp_res, "A", "B"))
    print("\nA %s, B %s" % ("/".join(word(r) for r in reps["A"]), "/".join(word(r) for r in reps["B"])))
    if not valid:
        print("*** INVALID comparison: a run lagged (its UPS or frames); run again on a quiet PC or the Second PC ***")
        return 2
    return max(cmp_res["exit_code"], max(exit_code(r) for r in reps["B"]))


def main(argv=None):
    a = parse(argv if argv is not None else sys.argv[1:])
    if (a.release or a.judge) and not C.USE_NP:  # (the judge needs numpy: the same command with the main checkout's venv)
        import belt_truth_fixture as F
        return F.with_numpy(argv if argv is not None else sys.argv[1:])
    if a.judge:
        import belt_full_lanes as J
        info = json.loads((pathlib.Path(a.judge) / "run.json").read_text())
        st = next(iter(info.get("stations") or {"save": 0}))
        got = J.judge_run(a.judge, "bt_%s" % st, regions=T.regions_of(st) if st != "save" else ("save",)).result()
        print("\n".join(J.text(got)))
        return {"PASS": 0, "FAIL": 1}.get(got["verdict"], 2)
    if not (a.fixtures or a.analyze):  # (a list, and a kept run's report)
        import test_telemetry
        test_telemetry.refuse_if_locked()
        owner_game.refuse()
    fast = getattr(a, "fast_analysis", "auto")
    if fast != "off" and not C.USE_NP and not a.fixtures and not a.replay:
        # (this Python has no numpy: the same command again with the main checkout's venv, as a fixture does; auto:
        # not for --save runs, whose rows differ a little, and not where there is no venv)
        venv = [main_checkout().joinpath(*r) for r in ((".venv", "Scripts", "python.exe"), (".venv", "bin", "python"))]
        if fast == "on" or (not a.save and any(v.exists() for v in venv)):
            import belt_truth_fixture as F
            return F.with_numpy(argv if argv is not None else sys.argv[1:])
    if a.record or a.fixture or a.fixtures:
        import belt_truth_fixture as F
        if not a.fixtures and not C.USE_NP:
            return F.with_numpy(argv if argv is not None else sys.argv[1:])
        if a.fixtures:
            return F.list_fixtures()
        if a.record:
            return F.record(a, {"at": "0,0", "stations": "A,W,L,S,U"})
        tel = _bt_telemetry_start(a)
        rc = 1
        try:
            rc = F.fixture_main(a)
            return rc
        finally:
            if tel is not None:
                try:
                    tel.mark_done()
                    tel.finish(ok=(rc == 0))
                except Exception:
                    pass
                _TELEMETRY[0] = None
    if a.replay:
        base = pathlib.Path(a.out) if a.out else main_checkout() / "art-src" / "alt" / "runs" / "belt-truth" / time.strftime("replay-%Y%m%d-%H%M%S")
        return replay(a, base)
    if a.analyze:
        res = analyze(a.analyze, a, quiet=True)
        print_result(res, "run %s (window)" % a.analyze)
        return exit_code(res)
    base = pathlib.Path(a.out).resolve() if a.out else main_checkout() / "art-src" / "alt" / "runs" / "belt-truth" / time.strftime("run-%Y%m%d-%H%M%S")
    tel = _bt_telemetry_start(a)
    rc = 1
    try:
        if a.release:
            import belt_truth_release
            with run_folder.fast(base) as out:
                rc = belt_truth_release.main(a, out)
        elif (a.compare or a.repeat > 1) and getattr(a, "lock_hold", "run") == "run":
            # (the window lock held across all the runs of the command: released between runs, another worker's run took
            # it for 2 minutes at a time; --lock-hold each = as before)
            lock = WindowLock(owner=getattr(a, "lock_id", "") or BRANCH, wait=a.lock_wait)
            t_lock = time.time()
            lock.acquire()
            print("[phases] lock wait for the whole command: %.1f s" % (time.time() - t_lock), flush=True)
            HELD_LOCK[0] = lock
            try:
                with run_folder.fast(base) as out:
                    rc = live_main(a, out)
            finally:
                HELD_LOCK[0] = None
                lock.release()
        else:
            with run_folder.fast(base) as out:
                rc = live_main(a, out)
        return rc
    finally:
        if tel is not None:
            try:
                tel.finish(ok=(rc == 0))
            except Exception:
                pass
            _TELEMETRY[0] = None


def live_main(a, base):
    if a.compare and a.repeat > 1:
        return compare_repeated(a, base)
    if a.repeat > 1:
        reps = []
        jobs = [("r%d" % (i + 1), "r%d" % (i + 1), "") for i in range(a.repeat)]
        outs, pl = run_sides(a, base, jobs)
        for i in range(a.repeat):
            o = outs["r%d" % (i + 1)]
            reps.append(analyze_timed(o, a))
            print_result(reps[-1], "run %s (window, real Factorio), %d of %d" % (o, i + 1, a.repeat))
        print("\n" + pl["text"])
        print("\n" + format_repeat(repeat_stats(reps), "%d live runs (window, real Factorio): median [min..max]" % a.repeat))
        valid = all(r["valid"] for r in reps)
        print("RESULT: %s" % ("INVALID (a run lagged)" if not valid else "/".join(word(r) for r in reps)))
        return 2 if not valid else max(exit_code(r) for r in reps)
    if a.compare:
        got, pl = run_sides(a, base, [("A", "A", a.compare[0]), ("B", "B", a.compare[1])])
        outs = [analyze_timed(got[n], a) for n in ("A", "B")]
        clips_ab(base, ["A"], ["B"])
        print("\n" + pl["text"])
        print("\n" + C.gates_text())
        for lab, sw, res in zip(("A", "B"), a.compare, outs):
            print("\n%s: %s (window)" % (lab, sw or "(no switches)"))
            if res["rows"]:
                print(C.format_table(res["rows"]))
            for st, s in res["stations"].items():
                for k, v in s["evidence"].items():
                    print("  %s %s: %s" % (st, k, v))
        cmp_res = C.compare_regressions(outs[0]["rows"], outs[1]["rows"],
                                        valid_a=outs[0]["valid"], valid_b=outs[1]["valid"])
        print("\n" + C.format_compare_summary(cmp_res, "A", "B"))
        print("\nA %s, B %s" % (word(outs[0]), word(outs[1])))
        if not (outs[0]["valid"] and outs[1]["valid"]):
            print("*** INVALID comparison: a side lagged (its UPS or frames, in the validity lines above): its numbers "
                  "measure the harness, not the change; run again on a quiet PC or the Second PC ***")
            return 2
        return cmp_res["exit_code"]
    out = live(a, base, a.client_arg, a.bridge)
    res = analyze_timed(out, a)
    print_result(res, "run %s (window, real Factorio)" % out)
    return exit_code(res)
