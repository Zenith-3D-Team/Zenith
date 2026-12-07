"""tools/belt_truth.py's window run: real Factorio and the windowed client, what is drawn against the game.

    python tools/belt_truth.py [--size 36] [--window 1920x1080] [--fps-cap 120] [--priority below] [--record-s 25] [--settle 12] [--stations A,B]
        [--client-arg=<switch> ...] [--bridge "<name> <value>" ...] [--out <dir>] [--keep-data]
    python tools/belt_truth.py --compare "<client switches A>" "<client switches B>"   (two runs, side by side)
    python tools/belt_truth.py --save <copy of a save> --at x,y [--surface nauvis] [--size 36]
    python tools/belt_truth.py --analyze <run dir>     (the report of a kept run again, no window)

A scratch headless Factorio 2.1 (its own data folder, the worktree's bridge linked, ports 36900 UDP, 36901 game,
36902 RCON; the client's UDP port is 36902 too, UDP beside RCON's TCP) builds the test track
(tools/belt_truth_track.py) on a fresh flat map; the worktree's client runs in a window (muted, its own settings
file, the run's log file, the camera straight down over the station, noon held), joins, and logs every frame what
it draws (--belt-truth-log). At each station the character stands still, the view settles, the game records every
item on every lane in the station's regions every tick, and the client is told to save screenshots every few
seconds (and a burst of frames when a packed row shows a gap). Then both stop, and the comparison
(tools/belt_truth_compare.py) prints a table per region with a PASS/FAIL; the exit code is 1 on FAIL.

Before any server or window it takes art-src/alt/runs/window.lock (exclusive create, the branch inside; another
owner's lock is waited for while its processes live, up to --lock-wait s), and deletes it at the end.
"""

import argparse
import collections
import json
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
import belt_truth_track as T  # noqa: E402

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

def pid_alive(pid):
    r = subprocess.run(["tasklist", "/FI", "PID eq %d" % pid, "/NH"], capture_output=True, text=True)
    return str(pid) in r.stdout


class WindowLock:
    """art-src/alt/runs/window.lock: created exclusively, "<branch> pid <n>" inside; a lock whose pid is gone is
    stale and removed; a live one is waited for (polling 10 s), up to `wait` s."""

    def __init__(self, path=LOCK, owner=BRANCH, wait=600.0):
        self.path, self.owner, self.wait, self.held = pathlib.Path(path), owner, wait, False

    def acquire(self):
        t0 = time.time()
        self.path.parent.mkdir(parents=True, exist_ok=True)
        while True:
            try:
                fd = os.open(str(self.path), os.O_CREAT | os.O_EXCL | os.O_WRONLY)
                os.write(fd, ("%s pid %d\n" % (self.owner, os.getpid())).encode())
                os.close(fd)
                self.held = True
                return
            except FileExistsError:
                text = ""
                try:
                    text = self.path.read_text(errors="replace")
                except OSError:
                    pass
                pids = [int(w) for w in text.replace("\n", " ").split() if w.isdigit()]
                if pids and not any(pid_alive(p) for p in pids):
                    print("window lock: stale (%s), removed" % text.strip(), flush=True)
                    self.path.unlink(missing_ok=True)
                    continue
                if time.time() - t0 > self.wait:
                    raise SystemExit("window lock held by %r for over %.0f s: try again later" % (text.strip(), self.wait))
                print("window lock held by %r; waiting" % text.strip(), flush=True)
                time.sleep(10)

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
               "setbacks", "frozen_pct", "untouched_rewrites", "vanish", "first_late", "lag_median", "rewrites_changed_s",
               "ups_avg", "fps_avg", "fps_low1")
LOWER_BETTER = {"phantom_pct", "holes", "holes_any", "group_vanish", "split_motion", "backward", "setbacks",
                "frozen_pct", "untouched_rewrites", "vanish", "first_late", "rewrites_changed_s"}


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


def profile_choice(a):
    """The test_profile profile: bare (the test's low look) unless --profile shipped is asked for."""
    return "shipped" if getattr(a, "profile", None) == "shipped" else "bare"


DEFAULT_FPS_CAP = 60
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
        if self.a.save:
            save = self.out / "save_copy.zip"
            shutil.copyfile(self.a.save, save)
        self.server = ss.ScratchServer(udp_port=PORTS[0], game_port=PORTS[1], rcon_port=PORTS[2], save_path=save,
                                       mod_dir=ROOT / "mod" / "factorio-3d-bridge", keep_data=self.a.keep_data)
        t0 = time.time()
        self.server.start(wait_timeout=180)
        lower_process(self.server.proc, self.a)
        limit_cpus(self.server.proc, getattr(self.a, "affinity", 0))
        self.info["server_data"] = "scratch (temp)"
        self.say("server up in %.0f s (Factorio %s)" % (time.time() - t0, self.server.factorio_bin.parent.parent.parent.name))
        self.rc("/sc rcon.print(1)")
        self.rc("/sc rcon.print(1)")
        if not self.a.save:
            for c in T.build_commands():
                self.say("track: " + self.rc(c).strip())
        for b in self.bridge_cmds:
            self.say("/f3d-bs %s: %s" % (b, self.rc("/f3d-bs %s" % b).strip()[:200]))
        # (a fixture keeps them: what the bridge sent was made under these)
        self.info["bridge_state"] = {"f3d-bs": self.rc("/f3d-bs").strip(), "f3d-perf": self.rc("/f3d-perf").strip()}
        self.info["rects"] = {k: list(v) for k, v in self.rects().items()}
        self.info["fps_cap"] = getattr(self.a, "fps_cap", 0) or 0
        self.info["harness"] = {"recorder": getattr(self.a, "recorder", "on"), "client_log": getattr(self.a, "client_log", "full"),
                                "priority": getattr(self.a, "priority", "normal"), "truth": "full" if self.delta() == 0 else "delta",
                                "truth_every": self.every()}
        if self.a.save:
            self.info["save"] = {"name": pathlib.Path(self.a.save).name, "bytes": pathlib.Path(self.a.save).stat().st_size}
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
        rect_arg = ";".join("%g,%g,%g,%g" % r for r in self.rects().values())
        args = [godot_exe(self.a.godot), "--path", str(ROOT / "client"), "--audio-driver", "Dummy",
                "--log-file", str((self.out / "godot.log").resolve()), "--",
                "--factorio-port=%d" % PORTS[0], "--port=%d" % CLIENT_PORT, "--settings-file=%s" % cfg,
                *profile["args"], "--camera=0,85,%.2f,ortho" % (self.a.size / 0.65), "--sky=@0",
                # (a client at BelowNormal beside the scratch server starves while the PC is in use: 6-8 fps)
                "--server-first=off",
                "--belt-truth-log=%s" % self.log_file.as_posix(), "--belt-truth-rect=%s" % rect_arg,
                "--belt-truth-cmd=%s" % self.cmd_file.as_posix(), "--udp-trace=%s" % (self.out / "udp.jsonl").as_posix(),
                *(["--belt-record=%s" % (self.out / "stream.bin").as_posix()] if self.a.keep_stream else []),
                *(["--belt-truth-log-items=off"] if getattr(self.a, "client_log", "full") == "frames" else []),
                *self.client_args]
        (self.out / "client_cmd_line.txt").write_text(" ".join(args), encoding="utf-8")
        self.client = subprocess.Popen(args, cwd=str(ROOT), stdout=open(self.out / "client.out", "w", encoding="utf-8", errors="replace"),
                                       stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, **low_priority(self.a))
        limit_cpus(self.client, getattr(self.a, "affinity", 0))
        t1 = time.time()
        while "client on port %d" % CLIENT_PORT not in self._status():
            if self.client.poll() is not None:
                raise SystemExit("FAIL: the client stopped before joining: see %s" % (self.out / "client.out"))
            if time.time() - t1 > self.a.join_timeout:
                raise SystemExit("FAIL: the client didn't join in %.0f s" % self.a.join_timeout)
            time.sleep(1)
        self.info["joined_s"] = round(time.time() - t1, 1)
        if getattr(self.a, "bridge_stats", False):
            # (--bridge-stats: the bridge's module timings on, for /f3d-status after each station.)
            self.say("bridge stats: %s" % self.rc("/f3d-profile").strip()[:120])
        self.say("client joined after %.0f s" % (time.time() - t1))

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

    def station(self, st, first):
        at = self.a.at_xy if st == "save" else T.STATIONS[st]
        self.teleport(at)
        settle = self.a.settle + (self.a.first_load if first else 0.0)
        if getattr(self.a, "settle_mode", "loaded") == "fixed":
            self.say("station %s at %s: settling %.0f s" % (st, at, settle))
            time.sleep(settle)
        else:
            self.wait_loaded(st, at, self.a.settle_min, settle if not first else max(settle, self.a.first_load_max))
        self.teleport(at)
        name = "bt_%s" % st
        rec_s = self.a.record_s
        zd = T.ZDROP.get(st)
        if zd:
            # (station Z: longer, the client Z-dropping through its own Z path; the character given the items)
            rec_s = max(rec_s, zd.get("record_s", rec_s))
            for it in zd["items"]:
                self.rc("/c __factorio-3d-bridge__ local p = %s; if p then p.get_main_inventory().insert({name = %s, "
                        "count = %d}) end" % (PUPPET, json.dumps(it), zd["max"] + 10))
        todo = [tg for tg in self.a.toggles if not tg.get("done")]
        if todo and first:
            rec_s = max(rec_s, max(tg["t"] for tg in todo) + self.a.after_toggle)
        fbox = self.follow_box(st)
        fscalar = self.follow(st)
        if st == "save":
            rects = "{%g, %g, %g, %g}" % self.rects()["save"]
            c = T.sc(T.RECORD_LUA % {"rects": rects, "name": name, "ticks": int(rec_s * 60), "delta": self.delta(), "flush": max(1, 60 // self.every()), "lead": T.RECORD_LEAD, "every": self.every(),
                                                     "follow": fscalar})
            if self.a.save:
                self.rc(T.sc(T.HELPERS_LUA))
                self.rc(T.sc(T.TICK_LUA))
        else:
            # (the camera's view and a tile round it: every line read each tick costs the game; with +3/+2 station A
            # read 1008 lines a tick and ran at 58.3 UPS, under the validity gate)
            hw, hh = self.a.size * 16.0 / 9.0 / 2.0 + RECORD_MARGIN, self.a.size / 2.0 + RECORD_MARGIN
            xs = (T.WALK[st][0], T.WALK[st][1]) if st in T.WALK else (at[0], at[0])
            cut = (xs[0] - hw, at[1] - hh, xs[1] + hw, at[1] + hh)
            c = T.record_command(st, rec_s * 60, name, (xs[0] - hw, at[1] - hh, xs[1] + hw, at[1] + hh), self.delta(), 60,
                                 fscalar, self.every())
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
        t0 = time.time()
        if self.rec_t0 is None:
            self.rec_t0 = t0
        k = 0
        drops, next_drop = 0, t0
        # (the validity gate) the game's tick about every second over the measured window: its UPS, average and lowest
        samples = [[time.time(), self.game_tick()]]
        t_from = samples[0][1] + T.RECORD_LEAD  # (the recorder's first tick: its set-up stall and catch-up left out)
        tick_end = t_from + int(rec_s * 60)
        while True:
            if time.time() - samples[-1][0] >= 1.0:
                samples.append([time.time(), self.game_tick()])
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
            try:
                if recorder and '"done"' in truth.read_text(errors="replace")[-200:]:
                    break
            except OSError:
                pass
            if self.client.poll() is not None:
                raise SystemExit("FAIL: the client stopped during the recording: see %s" % (self.out / "client.out"))
            if time.time() - t0 > rec_s * 4 + 60:
                raise SystemExit("FAIL: the recording didn't finish (the game far below 60 UPS?)")
            time.sleep(0.5)
        samples.append([time.time(), self.game_tick()])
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
        self.info.setdefault("stations", {})[st] = {"wall_s": round(time.time() - t0, 1), "at": list(at),
                                                    "regions": self.regions(st),
                                                    "game_ups": round(rec_s * 60.0 / max(1e-3, time.time() - t0), 1),
                                                    "ups_before": ups_before, "record_s": rec_s,
                                                    "walk": list(self.a.walk_v) if walking and st == "save" else
                                                    (list(T.WALK[st]) if st in T.WALK else None)}
        self.info["stations"][st]["ups_samples"] = [s for s in samples if s[1] >= t_from - 30]
        self.info["stations"][st]["recorder"] = recorder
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

    def _toggle(self, tg, st, shots_dir):
        """A live switch at its time: the bridge's over RCON (/f3d-bs), the client's through the command file (the
        debug menu's switch); a new segment from the game tick it went in on, a screenshot 4 s into it."""
        tg["done"] = True
        tick = self.game_tick()
        if tg["target"] == "bridge":
            did = self.rc("/f3d-bs %s %s" % (tg["name"], tg["value"])).strip()[:200]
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
        self.info["left_running"] = gone
        (self.out / "run.json").write_text(json.dumps(self.info, indent=1))
        self.say("client and server stopped%s" % (" (still running: %s)" % gone if gone else ""))


def live(a, out, client_args, bridge_cmds, label=""):
    lock = WindowLock(owner=getattr(a, "lock_id", "") or BRANCH, wait=a.lock_wait)
    r = Run(a, out, client_args, bridge_cmds, label)
    lock.acquire()
    try:
        r.start()
        for i, st in enumerate(r.stations()):
            r.station(st, i == 0)
        time.sleep(1.5)
    finally:
        r.stop()
        lock.release()
    import test_profile
    test_profile.require_zenith_in_log(pathlib.Path(out) / "godot.log", getattr(a, "allow_no_zenith_pack", False))
    return out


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
        args = [godot_exe(a.godot), "--path", str(ROOT / "client"), "--audio-driver", "Dummy",
                "--log-file", str((out / "godot.log").resolve()), "--",
                "--factorio-port=%d" % PORTS[0], "--port=%d" % CLIENT_PORT, "--settings-file=%s" % cfg,
                *profile["args"], "--camera=0,85,%.2f,ortho" % (a.size / 0.65), "--sky=@0", "--server-first=off",
                "--belt-truth-log=%s" % log_file.as_posix(),
                "--belt-truth-rect=%s" % ";".join("%g,%g,%g,%g" % tuple(r) for r in rects.values()),
                "--belt-truth-cmd=%s" % cmd_file.as_posix(), *a.client_arg]
        client = subprocess.Popen(args, cwd=str(ROOT), stdout=open(out / "client.out", "w", encoding="utf-8", errors="replace"),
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

def analyze(out, a=None, quiet=False):
    out = pathlib.Path(out)
    info = json.loads((out / "run.json").read_text()) if (out / "run.json").exists() else {}
    saved = "save" in (info.get("stations") or {})
    frames, rws, shots, switches = C.read_client(out / "client_draw.jsonl", compact=True)
    rects = {"save": T.save_case_rect(tuple(info["stations"]["save"]["at"]), info.get("size", 36))} if saved else \
        {n: r[1] for n, r in T.REGIONS.items()}
    if info.get("rects"):
        rects = {k: tuple(v) for k, v in info["rects"].items()}
    data = pathlib.Path(info["truth_dir"]) if info.get("truth_dir") else out  # (a fixture's replay: the recorded truth)
    result = {"stations": {}, "rows": []}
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
        if st in T.WALK or info["stations"][st].get("walk"):
            for r in rows:
                r["region"] += " (walking)"
        kbs = bs_rates(out / "udp.jsonl", an.frames, segs, an.t_lo, an.t_hi)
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
            ev["frame_rate"] = "%.0f fps over %.0f s (wall), %.0f frames a game second (what motion is measured at)" % (
                fps, secs, gfps)
            notes = []
            for r in rows:
                r["fps"] = round(fps, 1)
                r["game_fps"] = round(gfps, 1)
                reg = r["region"].replace(" (walking)", "")
                um = C.unmeasured([l["speed"] for l in lanes.lines.values() if l["region"] == reg], gfps)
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
                ev["unmeasured"] = ("at %.0f frames a game second (every tier needs %d: %s); " % (
                    gfps, C.ALL_TIERS_FPS, "raise --fps-cap or run when the PC is quiet")) + "; ".join(notes)
        ev["validity"] = validity_text(v)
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
        result["stations"][st] = {"frames": len(an.frames), "ticks": [an.t_lo, an.t_hi], "evidence": ev,
                                  "holes": sorted(an.holes, key=lambda h: -h["items"])[:10], "validity": v}
        if not quiet:
            print("\nstation %s: %d frames against ticks %d-%d" % (st, len(an.frames), an.t_lo, an.t_hi))
            print(C.format_table(rows))
            for k, v in ev.items():
                print("  %s: %s" % (k, v))
    try:
        prof = [l for l in (out / "godot.log").read_text(errors="replace").splitlines() if l.startswith("[profile]")]
    except OSError:
        prof = []
    result["client_profile"] = prof[-1] if prof else info.get("profile", "")
    result["look"] = info.get("look", "")
    fails = [r for r in result["rows"] if r["verdict"].startswith("FAIL")]
    result["valid"] = all(not s.get("validity", {}).get("why") for s in result["stations"].values()) and bool(
        result["stations"])
    # (an invalid run gets no PASS or FAIL: None)
    result["pass"] = (not fails and bool(result["rows"])) if result["valid"] else None
    (out / "report.json").write_text(json.dumps(result, indent=1, default=str))
    return result


# --- the validity gate: a run that lags measures the harness, not the client -------------------------------
# A run is valid only if the game held 59 UPS on average over the measured window and the client stayed at its cap:
# at most 1% of its frames slower than 1.25x the cap's frame time. An invalid run gets no PASS or FAIL: its late
# updates desync the client and count holes the harness made (owner: "like 40 UPS and 20 FPS ... desync every time").
UPS_MIN = 59.0
SLOW_FRAME = 1.25  # (x the cap's frame time: a frame "under the cap")
SLOW_SHARE_MAX = 1.0  # % of frames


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


def ups_stats(samples):
    """[[wall s, game tick], ...] about a second apart -> {avg, min (the slowest stretch of about a second), n}."""
    s = [x for x in samples or [] if x[1] is not None and x[1] >= 0]
    if len(s) < 2 or s[-1][0] - s[0][0] <= 0:
        return None
    avg = (s[-1][1] - s[0][1]) / (s[-1][0] - s[0][0])
    lows = [(b[1] - a[1]) / (b[0] - a[0]) for a, b in zip(s, s[1:]) if b[0] - a[0] >= 0.5]
    return {"avg": round(avg, 1), "min": round(min(lows), 1) if lows else round(avg, 1), "n": len(s)}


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
    return {"avg": round(1000.0 * len(ft) / max(1e-3, sum(ft)), 1), "low1": round(1000.0 / max(1e-3, p99), 1),
            "slow_pct": round(100.0 * slow / len(ft), 2), "over2x": sum(1 for x in ft if x > 2 * target),
            "frames": len(ft), "target_ms": round(target, 2)}


def validity(ups, fps):
    """The gate: [] when valid, else the reasons."""
    why = []
    if ups is None:
        why.append("UPS unmeasured")
    elif ups["avg"] < UPS_MIN:
        why.append("UPS %.1f < %g" % (ups["avg"], UPS_MIN))
    if fps is None:
        why.append("fps unmeasured")
    elif fps["slow_pct"] > SLOW_SHARE_MAX:
        why.append("%.1f%% of frames under the cap (over %.1f ms; at most %g%%)" % (
            fps["slow_pct"], fps["target_ms"] * SLOW_FRAME, SLOW_SHARE_MAX))
    return why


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


def validity_text(v):
    u, f = v.get("ups"), v.get("fps")
    us = "UPS %s avg, %s lowest second" % (C.fmt(u and u.get("avg"), "%.1f"), C.fmt(u and u.get("min"), "%.1f"))
    fs = ("fps %.0f avg, %.0f 1%% low, %.2f%% frames under the cap, %d over 2x (cap %s)" % (
        f["avg"], f["low1"], f["slow_pct"], f["over2x"], v.get("cap") or "none")) if f else "fps unmeasured"
    if v.get("note"):
        return v["note"]
    return "%s; %s; %s%s" % (us, fs, "VALID" if not v["why"] else "INVALID: " + "; ".join(v["why"]),
                             " (the recording's)" if v.get("replay") else "")


def bs_rates(path, frames, segs, t_lo, t_hi):
    """KB/s of datagrams carrying `bs` (the client's --udp-trace) per segment, the segments' ticks put on the
    client's clock by its frames (drawn tick -> msec)."""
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
                    "them, L loops, S splitter + side-loads, U underground, sparse, stop-go, loader line")
    ap.add_argument("--shot-every", type=float, default=4.0)
    ap.add_argument("--client-arg", action="append", default=[], help="a client switch (repeatable)")
    ap.add_argument("--bridge", action="append", default=[], help='"<name> <value>": /f3d-bs before the client joins')
    ap.add_argument("--compare", nargs=2, metavar=("A", "B"), help="two runs: client switches A, then B")
    ap.add_argument("--save", default="", help="a COPY of a save instead of the track (copied again); `standard`: the "
                    "standard save, server/saves/Zenith Test Nauvis.zip (Zenith Test.zip where it is missing)")
    ap.add_argument("--at", default="0,0", help="--save: where the character stands (the camera follows it)")
    ap.add_argument("--surface", default="", help="--save: the surface to put the character on (e.g. nauvis)")
    ap.add_argument("--analyze", default="", help="the report of a kept run folder")
    ap.add_argument("--every", type=int, default=1, help="compare every n-th frame (backward steps need 1)")
    ap.add_argument("--gap-reset", action="store_true", help="a frame without game data breaks the frame-to-frame "
                    "chain (backward steps, set-backs, frozen, spread); off: as before, comparable with earlier runs")
    ap.add_argument("--toggle", action="append", default=[], help='"<t s>:<bridge|client>:<name>=<value>": a live switch '
                    "t s after the first recording starts (repeatable); the report gives a segment each")
    ap.add_argument("--after-toggle", type=float, default=15.0, help="s recorded after the last toggle")
    ap.add_argument("--out", default="")
    ap.add_argument("--godot", default="")
    ap.add_argument("--join-timeout", type=float, default=300.0)
    ap.add_argument("--lock-wait", type=float, default=600.0)
    ap.add_argument("--lock-id", default="", help="the id written into art-src/alt/runs/window.lock (default "
                    "tools/belt-truth; belt-fixture for --record/--fixture)")
    ap.add_argument("--port-base", type=int, default=None, help="the scratch ports: UDP (bridge) at the base, game +1, "
                    "RCON and the client's UDP +2 (default 36900; 37600 for --record/--fixture)")
    ap.add_argument("--keep-data", action="store_true", help="keep the scratch server's data folder")
    ap.add_argument("--bridge-stats", action="store_true", help="/f3d-profile on at the join; /f3d-bs counts at each "
                    "station's start and /f3d-status + counts at its end, to bridge_<station>_*.txt")
    ap.add_argument("--keep-stream", action="store_true", help="the client records every datagram it gets "
                    "(--belt-record) to <run>/stream.bin, for --replay")
    ap.add_argument("--replay", default="", help="a --belt-record file: replayed into a windowed client, no server")
    # fixtures (tools/belt_truth_fixture.py)
    ap.add_argument("--record", default="", help="record a fixture <name> (art-src/belt-fixtures/<name>): one live run "
                    "kept for replays; presets: bus-stand, bus-walk, bus-splitters, track")
    ap.add_argument("--fixture", default="", help="replay fixture <name> (or folder) into a windowed client with no "
                    "Factorio, scored against its recorded truth. Client changes only: it can't judge a bridge change "
                    "(--bridge refused, a changed mod warned about) or a client change that asks the bridge for another "
                    "stream (hello capabilities, bfar: INVALID, exit 2) or relies on answers to new requests (bre...: "
                    "warned); judge those live")
    ap.add_argument("--fixtures", action="store_true", help="list the fixtures kept")
    ap.add_argument("--repeat", type=int, default=1, help="--fixture: replays (and each --compare side) n times; the "
                    "spread is printed")
    ap.add_argument("--seconds", type=float, default=None, help="--record: game seconds recorded (default 90, or the "
                    "preset's; a track station each)")
    ap.add_argument("--force", action="store_true", help="--record: replace a fixture of that name")
    ap.add_argument("--allow-invalid", action="store_true", help="--record: keep the fixture even when its live run "
                    "was INVALID (lagged; marked, every replay INVALID)")
    ap.add_argument("--fps-cap", type=int, default=None, help="the client's frame cap (Settings > Graphics fps_cap; 0 = "
                    "none). Default %d for live runs and --record (the owner uses the PC; at 60 frames a game second "
                    "yellow and red belts' backs/setbk/spread are measured, blue and turbo shown unmeasured: --fps-cap "
                    "%d measures every tier, motion needing under %.4f tile a frame); --fixture: 30, or more where 30 "
                    "would take a replay over 8 minutes (a replay is measured at the recording's frames, not its own)"
                    % (DEFAULT_FPS_CAP, C.ALL_TIERS_FPS, C.STEP_MAX_MOTION))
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
    ap.add_argument("--affinity", type=int, default=0, help="run the scratch server and the client on this many "
                    "logical CPUs (e.g. 4: the Second PC's threads, on this desktop); 0 = all")
    ap.add_argument("--rect", default="", help="--save: the region x0,y0,x1,y1 (default: round --at, --size tall; "
                    "--record: what the camera shows, along the walk)")
    test_profile.add_arguments(ap)
    a = ap.parse_args(argv)
    apply_client_preset(a, ap)
    if a.window is None:
        a.window = "1920x1080"
    C.GATE_MODE = a.gate
    C.GAP_RESET = bool(a.gap_reset)
    fixture_work = bool(a.record or a.fixture)
    set_ports(a.port_base if a.port_base is not None else (37600 if fixture_work else 36900))
    a.lock_id = a.lock_id or ("belt-fixture" if fixture_work else BRANCH)
    if a.fps_cap is None and not a.fixture:
        a.fps_cap = DEFAULT_FPS_CAP
    a.at_xy = tuple(float(v) for v in a.at.split(","))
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
        if target not in ("bridge", "client"):
            ap.error("--toggle: the target is bridge or client: %r" % tg)
        name, _, value = nv.partition("=")
        a.toggles.append({"t": float(t), "target": target, "name": name, "value": value})
    return a


def word(res):
    """PASS, FAIL or INVALID (a run that lagged: no verdict); MEASURED for a --recorder off / --client-log frames run."""
    if not res.get("rows") and res.get("stations") and all("validity" in s for s in res["stations"].values()):
        return "MEASURED (harness cost only, no table: %s)" % ("valid" if res.get("valid") else "INVALID")
    return "INVALID" if res.get("pass") is None else ("PASS" if res["pass"] else "FAIL")


def exit_code(res):
    return 2 if res.get("pass") is None else (0 if res["pass"] else 1)


def print_result(res, title=""):
    print("\n" + "=" * 100)
    if title:
        print(title)
    print("look: %s" % res.get("look", ""))
    print("client: %s" % res.get("client_profile", ""))
    print(C.gates_text())
    print("Validity: the game's UPS >= %g on average over the measured window and at most %g%% of the client's frames "
          "slower than %gx the cap's frame time; otherwise INVALID (no PASS/FAIL)" % (UPS_MIN, SLOW_SHARE_MAX, SLOW_FRAME))
    if res["rows"]:
        print(C.format_table(res["rows"]))
    for st, s in res["stations"].items():
        for k, v in s["evidence"].items():
            print("  %s %s: %s" % (st, k, v))
    print("RESULT: %s" % word(res))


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


def compare_repeated(a, base):
    """--compare with --repeat n: A and B run alternately n times each; per row and metric, median [min..max], B
    marked "no change" where its median is inside A's range."""
    reps = {"A": [], "B": []}
    dirs = {"A": [], "B": []}
    for i in range(a.repeat):
        for lab, sw in zip(("A", "B"), a.compare):
            name = "%s%d" % (lab, i + 1)
            o = live(a, base / name, shlex.split(sw) + a.client_arg, a.bridge, name)
            dirs[lab].append(name)
            reps[lab].append(analyze(o, a, quiet=True))
    clips_ab(base, dirs["A"], dirs["B"])
    print("\n" + C.gates_text())
    for lab, sw in zip(("A", "B"), a.compare):
        for i, res in enumerate(reps[lab]):
            print("\n%s run %d: %s (window)" % (lab, i + 1, sw or "(no switches)"))
            if res["rows"]:
                print(C.format_table(res["rows"]))
    sa, sb = repeat_stats(reps["A"]), repeat_stats(reps["B"])
    print("\n" + format_repeat(sa, "A, %d live runs: median [min..max]" % a.repeat))
    print("\n" + format_repeat(sb, "B, %d live runs: median [min..max]; against A's range" % a.repeat, other=sa))
    valid = all(r["valid"] for v in reps.values() for r in v)
    print("\nA %s, B %s" % ("/".join(word(r) for r in reps["A"]), "/".join(word(r) for r in reps["B"])))
    if not valid:
        print("INVALID comparison: a run lagged (its UPS or frames): run again on a quiet PC or the Second PC")
        return 2
    return max(exit_code(r) for r in reps["B"])


def main(argv=None):
    a = parse(argv if argv is not None else sys.argv[1:])
    if a.record or a.fixture or a.fixtures:
        import belt_truth_fixture as F
        if not a.fixtures and not C.USE_NP:
            return F.with_numpy(argv if argv is not None else sys.argv[1:])
        if a.fixtures:
            return F.list_fixtures()
        if a.record:
            return F.record(a, {"at": "0,0", "stations": "A,W,L,S,U"})
        return F.fixture_main(a)
    if a.replay:
        base = pathlib.Path(a.out) if a.out else main_checkout() / "art-src" / "alt" / "runs" / "belt-truth" / time.strftime("replay-%Y%m%d-%H%M%S")
        return replay(a, base)
    if a.analyze:
        res = analyze(a.analyze, a, quiet=True)
        print_result(res, "run %s (window)" % a.analyze)
        return exit_code(res)
    base = pathlib.Path(a.out) if a.out else main_checkout() / "art-src" / "alt" / "runs" / "belt-truth" / time.strftime("run-%Y%m%d-%H%M%S")
    if a.compare and a.repeat > 1:
        return compare_repeated(a, base)
    if a.repeat > 1:
        reps = []
        for i in range(a.repeat):
            o = live(a, base / ("r%d" % (i + 1)), a.client_arg, a.bridge)
            reps.append(analyze(o, a, quiet=True))
            print_result(reps[-1], "run %s (window, real Factorio), %d of %d" % (o, i + 1, a.repeat))
        print("\n" + format_repeat(repeat_stats(reps), "%d live runs (window, real Factorio): median [min..max]" % a.repeat))
        valid = all(r["valid"] for r in reps)
        print("RESULT: %s" % ("INVALID (a run lagged)" if not valid else "/".join(word(r) for r in reps)))
        return 2 if not valid else max(exit_code(r) for r in reps)
    if a.compare:
        outs = []
        for lab, sw in zip(("A", "B"), a.compare):
            o = live(a, base / lab, shlex.split(sw) + a.client_arg, a.bridge, lab)
            outs.append(analyze(o, a, quiet=True))
        clips_ab(base, ["A"], ["B"])
        print("\n" + C.gates_text())
        for lab, sw, res in zip(("A", "B"), a.compare, outs):
            print("\n%s: %s (window)" % (lab, sw or "(no switches)"))
            if res["rows"]:
                print(C.format_table(res["rows"]))
            for st, s in res["stations"].items():
                for k, v in s["evidence"].items():
                    print("  %s %s: %s" % (st, k, v))
        print("\nA %s, B %s" % (word(outs[0]), word(outs[1])))
        if not (outs[0]["valid"] and outs[1]["valid"]):
            print("INVALID comparison: a side lagged (its UPS or frames, in the validity lines above): its numbers "
                  "measure the harness, not the change; run again on a quiet PC or the Second PC")
            return 2
        return exit_code(outs[1])
    out = live(a, base, a.client_arg, a.bridge)
    res = analyze(out, a, quiet=True)
    print_result(res, "run %s (window, real Factorio)" % out)
    return exit_code(res)
