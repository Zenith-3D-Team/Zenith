"""The same test batch on two builds of Zenith, for a before and after table on every update.

    python tools/bench/compare_builds.py --before v0.1.2 --after v0.1.3
    python tools/bench/compare_builds.py --before v0.1.3 --after .        # this checkout against a release

A build is a release tag (its Windows download is fetched from GitHub with `gh`, from --repo), a download's zip,
an unpacked download, or a checkout (`.`: the editor runs its client, its server script its mod).
Each build plays its own client against its own bridge mod on a headless server.

The batch, run on a fresh copy of the save each time, the builds taking turns (before, after,
before, after...) so a busy moment of the PC lands on both:

  - laps: the windowed client runs laps round the busy belts (the stutter probe's `fast` route),
    the bridge traced for TRACE_TICKS ticks from TRACE_AT seconds in;
  - stand: it stands where it joined (`stand`), traced the same way.

Measured: the client's frames (p50, p99, worst, frames over 16.7 and 33 ms, GPU p50), the bridge
per tick (average, p99, worst, ticks over 16.7 ms), belt items' share, and the game's speed (UPS,
from the trace's ticks against the log's clock). The table gives each figure's median over the
runs that count (3 a side unless --runs says otherwise). A run doesn't count when the game held under 59.5 UPS, the
probe wrote nothing, or the client ran past its time or ended with an error: the table says how many counted and why
the others didn't, and the exit code is 1.

A checkout build runs "as shipped" by default (tools/test_profile.py: the Zenith pack, the release's add-ons;
--profile bare or --bare: built-in packs, no add-ons); a release build runs as downloaded (its own pack and
add-ons). Both start each run on a fresh settings file in the run's folder (a new player's settings, the same
for both); --settings owner uses the client's own user://settings.cfg instead, as before. The profile's line is
printed and kept in results.json ("profiles").

Ports: UDP 36146, game 36147, RCON 36148, client 36149 by default (--port moves all four); never
the owner's own games' ports. Only the server this starts is stopped. Results go to
art-src/bench/<before>-vs-<after>/ (results.json, table.md, each run's files).
"""
import argparse
import json
import os
import pathlib
import re
import shutil
import socket
import statistics
import subprocess
import sys
import time
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "bench"))
import governor_log  # noqa: E402
import rcon  # noqa: E402
import frame_cap  # noqa: E402
import owner_game  # noqa: E402
import own_server  # noqa: E402
import run_folder  # noqa: E402
import test_profile  # noqa: E402
from percentile import pct  # noqa: E402

REPO = os.environ.get("ZENITH_RELEASES", "Zenith-3D-Team/Zenith")  # --repo, or this, for a tag's download
import check  # noqa: E402
GODOT = check.godot_path() or "godot"  # for a checkout: Godot 4.8 ($GODOT, else our 4.8 build: check.py godot_path)
SAVE = pathlib.Path(os.environ.get("APPDATA", "")) / "Factorio" / "saves" / "Zenith Test.zip"
UPS_HELD = 59.5      # a run under it doesn't count
TRACE_AT = 35.0      # seconds after the client starts: joined, the route under way
TRACE_TICKS = {"laps": 3600, "stand": 1500}
ROUTE = {"laps": "fast", "stand": "stand"}
CLIENT_TIMEOUT = 480
TRACE = ("/c __factorio-3d-bridge__ local p = package.loaded['__factorio-3d-bridge__/scripts/profile.lua'] "
         "or require('scripts.profile') rcon.print(p.trace(%d))")


def log(*a):
    print(*a, flush=True)


# --- builds ---------------------------------------------------------------------------------------

class Build:
    def __init__(self, label, folder):
        self.label = label
        self.folder = folder
        self.exe = next(iter(folder.glob("Zenith.exe")), None)
        self.server_dir = folder / "server"
        self.data = self.server_dir / "data"
        self.profile = None  # a checkout's tools/test_profile.py profile (set_profile); a release: its own
        self.settings = "fresh"

    def set_profile(self, name=None, settings="fresh"):
        """A checkout's profile (shipped/bare, None: the default); a release build keeps what it ships."""
        self.settings = settings
        if not self.exe:
            self.profile = test_profile.for_tool(name, self.folder)
        return self

    def profile_line(self):
        if self.profile is not None:
            return self.profile["line"]
        return "profile: release build as downloaded (its own pack and add-ons)"

    def client_cmd(self, args, log, settings_file=None):
        """settings_file: the run's fresh settings (--settings fresh); None: the client's own."""
        own = list(self.profile["args"]) if self.profile is not None else []
        if settings_file is not None and self.settings == "fresh":
            own.insert(0, "--settings-file=%s" % pathlib.Path(settings_file).as_posix())
        # --log-file: the run folder's own log, not the player's user://logs/ (a release's Zenith.exe too)
        if self.exe:
            return [str(self.exe), "--audio-driver", "Dummy", "--log-file", str(log), "--"] + own + args
        return [GODOT, "--audio-driver", "Dummy", "--path", str(self.folder / "client"), "--log-file", str(log), "--"] + own + args


def resolve(spec, work, repo):
    """A tag, a zip, a download folder or a checkout -> a Build in a folder of its own."""
    p = pathlib.Path(spec)
    if p.is_dir() and ((p / "Zenith.exe").exists() or (p / "client" / "project.godot").exists()):
        return Build(p.resolve().name if spec != "." else "checkout", p.resolve())
    if p.suffix == ".zip" and p.exists():
        zip_path, label = p, p.stem
    else:
        label = spec
        dl = work / "downloads"
        dl.mkdir(parents=True, exist_ok=True)
        version = spec.lstrip("v")
        zip_path = dl / f"Zenith-{version}-windows.zip"
        if not zip_path.exists():
            log(f"fetching {spec}'s Windows download")
            subprocess.run(["gh", "release", "download", spec, "-R", repo, "-p", zip_path.name, "-D", str(dl), "--clobber"], check=True)
    dest = work / "builds" / slug(label)
    if not dest.exists():
        with zipfile.ZipFile(zip_path) as z:
            z.extractall(dest)
    inner = next((d for d in dest.iterdir() if (d / "Zenith.exe").exists()), dest)
    return Build(label, inner)


def slug(text):
    """A label as one safe folder name: a path's drive, slashes and colons can't make it absolute."""
    s = re.sub(r"[^A-Za-z0-9._-]+", "_", str(text)).strip("._")
    return s[-60:] or "build"


# --- one run --------------------------------------------------------------------------------------

def port_free(port):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        try:
            s.bind(("127.0.0.1", port))
            return True
        except OSError:
            return False


def stop_server(build, ports):
    """/quit over RCON, then the server this tool noted it started (tools/own_server.py), never one picked by its folder.
    No noted server: nothing is sent anywhere."""
    note = own_server.note_path(build.data)
    if not own_server.pids(note):
        return
    try:
        rcon.run("/quit", port=ports[2], password=(build.data / "rcon-password.txt").read_text().strip(), timeout=3)
    except Exception:
        pass
    own_server.wait_gone(note, 4)
    own_server.stop(note)
    time.sleep(2)


def start_server(build, save, ports):
    log_file = build.data / "factorio-current.log"
    if log_file.exists():
        log_file.unlink()
    cmd = ["powershell", "-ExecutionPolicy", "Bypass", "-File", str(build.server_dir / "run-server.ps1"), "-Save", str(save),
           "-UdpPort", str(ports[0]), "-GamePort", str(ports[1]), "-RconPort", str(ports[2])]
    proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    deadline = time.time() + 180
    while time.time() < deadline:
        own_server.record_children(own_server.note_path(build.data), proc.pid)
        if log_file.exists() and "Opening socket" in log_file.read_text(errors="ignore") \
                and "Starting RCON" in log_file.read_text(errors="ignore"):
            time.sleep(3)
            return proc
        time.sleep(2)
    raise RuntimeError(f"{build.label}: the server didn't start (see {log_file})")


def run_once(build, scenario, run_dir, ports, extra=(), fps_cap="auto"):
    """extra: more client arguments, after the bench's own (a variant's switches). fps_cap: tools/frame_cap.py's."""
    run_dir.mkdir(parents=True, exist_ok=True)
    save = run_dir / "save.zip"
    shutil.copyfile(SAVE, save)
    stop_server(build, ports)
    start_server(build, save, ports)
    # Absolute: an exported game reads a relative path as res://, which it can't write.
    probe = (run_dir / "probe.json").resolve()
    args = [f"--factorio-port={ports[0]}", f"--port={ports[3]}", "--gpu-profile", f"--stutter-probe={probe}@{ROUTE[scenario]}"] + list(extra)
    started = time.time()
    settings = test_profile.fresh_settings((run_dir / "settings.cfg").resolve())
    cmd = build.client_cmd(args, (run_dir / "godot.log").resolve(), settings)
    cap = frame_cap.choose("frames", fps_cap)
    if build.settings == "fresh" or not cap.auto:  # (the owner's own settings stay as they are, unless a cap is asked for: then a copy)
        cmd = cap.apply(cmd, copy_to=run_dir / "settings.cfg")
    (run_dir / "profile.txt").write_text(build.profile_line() + "\n", encoding="utf-8")
    with open(run_dir / "client.log", "w", encoding="utf-8", errors="ignore") as out:
        client = owner_game.open_window(cmd, stdout=out, stderr=subprocess.STDOUT)
        time.sleep(TRACE_AT)
        try:
            password = (build.data / "rcon-password.txt").read_text().strip()
            # A save's first /c only gets Factorio's achievements warning and doesn't run.
            rcon.run("/c rcon.print('')", port=ports[2], password=password)
            log("   trace:", rcon.run(TRACE % TRACE_TICKS[scenario], port=ports[2], password=password).strip())
        except Exception as e:
            log("   trace failed:", e)
        timed_out = False
        try:
            client.wait(timeout=CLIENT_TIMEOUT)
        except subprocess.TimeoutExpired:
            timed_out = True
            client.kill()
            log("   the client ran past its time and was stopped")
    # The trace's last ticks are written as they happen (at 50 UPS or better): time for it to end.
    time.sleep(max(0.0, started + TRACE_AT + TRACE_TICKS[scenario] / 50.0 + 5 - time.time()))
    stop_server(build, ports)
    shutil.copyfile(build.data / "factorio-current.log", run_dir / "factorio.log")
    save.unlink()
    r = measure(run_dir)
    log("  ", cap_line(cap, run_dir, r.get("ups")))
    why = invalid_reasons(r, client.returncode, timed_out)
    if why:
        r["invalid"] = why
        log("   NOT COUNTED:", "; ".join(why))
    return r


def cap_line(cap, run_dir, ups):
    """The run's cap line, from the probe's frames when it wrote them."""
    probe = run_dir / "probe.json"
    ms = [f[0] for f in json.loads(probe.read_text())["frames"]] if probe.exists() else None
    return cap.result(frames_ms=ms, log=run_dir / "godot.log", ups=ups)


# --- measuring ------------------------------------------------------------------------------------

def measure(run_dir):
    out = {}
    probe = run_dir / "probe.json"
    if probe.exists():
        data = json.loads(probe.read_text())
        out["governor"] = governor_log.measured(data, [run_dir / "godot.log", run_dir / "client.log"])
        walk = data["summary"]["walk"]
        out.update({"frame_p50": walk["p50"], "frame_p99": walk["p99"], "frame_worst": walk["worst"],
                    "frames_over_16": walk["over16"], "frames_over_33": walk["over33"], "frames": walk["frames"],
                    "gpu_p50": walk["gpu_p50"]})
    elif (run_dir / "client.log").exists():
        # No probe file (a run before the path was absolute): the probe prints the same summary.
        text = (run_dir / "client.log").read_text(errors="ignore")
        m = re.search(r"STUTTER walk: frames (\d+) \| p50 ([\d.]+) p99 ([\d.]+) worst ([\d.]+) ms \| "
                      r"over 16.7 ms (\d+), over 33 ms (\d+)", text)
        g = re.search(r"STUTTER walk: _process .*?\| gpu p50 ([\d.]+)", text)
        if m:
            out.update({"frames": int(m.group(1)), "frame_p50": float(m.group(2)), "frame_p99": float(m.group(3)),
                        "frame_worst": float(m.group(4)), "frames_over_16": int(m.group(5)),
                        "frames_over_33": int(m.group(6)), "gpu_p50": float(g.group(1)) if g else None})
    ticks, stamps = {}, {}
    for line in (run_dir / "factorio.log").read_text(errors="ignore").splitlines():
        m = re.match(r"\s*([\d.]+) .*f3dtrace (\d+) (\S+) Duration: ([\d.]+) ?ms", line)
        if m:
            t = int(m.group(2))
            ticks.setdefault(t, {})[m.group(3)] = float(m.group(4))
            stamps[t] = float(m.group(1))
    # Only the ticks the client was connected for (the bridge ran its modules).
    served = [t for t, v in ticks.items() if "belt_items" in v or "movers" in v]
    if served:
        bridge = [ticks[t].get("bridge", 0.0) for t in served]
        belts = [ticks[t].get("belt_items", 0.0) for t in served]
        span = stamps[max(served)] - stamps[min(served)]
        out.update({"bridge_avg": statistics.fmean(bridge), "bridge_p99": pct(bridge, 0.99), "bridge_worst": max(bridge),
                    "bridge_over_16": sum(b > 16.7 for b in bridge), "bridge_ticks": len(bridge),
                    "belts_avg": statistics.fmean(belts), "belts_p99": pct(belts, 0.99),
                    "ups": (max(served) - min(served)) / span if span > 0 else None})
    return out


def governor_warning(results) -> str:
    """A line for each scenario whose runs Hold 60 UPS didn't hold back alike ("": they were the same)."""
    out = []
    for scenario, by_build in results.items():
        w = governor_log.warning({"%s run %d" % (label, i + 1): r["governor"] for label, runs in by_build.items()
                                  for i, r in enumerate(runs) if "governor" in r})
        if w:
            out.append("%s: %s" % (scenario, w))
    return "\n".join(out)


FIGURES = [
    ("frame_p50", "Frame time, middle", "ms", False), ("frame_p99", "Frame time, slowest 1%", "ms", False),
    ("frame_worst", "Worst frame", "ms", False), ("frames_over_16", "Frames over 16.7 ms", "", False),
    ("frames_over_33", "Frames over 33 ms", "", False),
    ("ups", "Game speed", "UPS", True),
    ("bridge_avg", "Zenith's bridge, per tick", "ms", False), ("bridge_p99", "Bridge, slowest 1% of ticks", "ms", False),
    ("bridge_worst", "Bridge, worst tick", "ms", False), ("bridge_over_16", "Bridge ticks over 16.7 ms", "", False),
    ("belts_avg", "Reading belt items, per tick", "ms", False),
]


def invalid_reasons(r: dict, client_exit=0, timed_out=False) -> list[str]:
    """Why a run's figures don't count ([]: they do)."""
    why = []
    if timed_out:
        why.append("the client ran past its time")
    elif client_exit not in (0, None):
        why.append("the client ended with exit code %s" % client_exit)
    if r.get("frame_p99") is None:
        why.append("no frame figures (the probe wrote nothing)")
    ups = r.get("ups")
    if ups is None:
        why.append("game speed not measured")
    elif ups < UPS_HELD:
        why.append("UPS %.1f under %g" % (ups, UPS_HELD))
    return why


def table(results, before, after):
    lines = []
    for scenario in results:
        lines += [f"### {'Running laps round the busy belts' if scenario == 'laps' else 'Standing at the busy belts'}", "",
                  f"| | {before} | {after} | Change |", "|---|---:|---:|---:|"]
        good = {side: [r for r in results[scenario][side] if not r.get("invalid")] for side in (before, after)}
        for key, name, unit, more_is_better in FIGURES:
            a = [r[key] for r in good[before] if r.get(key) is not None]
            b = [r[key] for r in good[after] if r.get(key) is not None]
            if not a or not b:
                continue
            ma, mb = statistics.median(a), statistics.median(b)
            fmt = (lambda v: f"{v:.1f} {unit}".strip()) if unit else (lambda v: f"{v:.0f}")
            if ma == 0:
                change = "the same" if mb == 0 else "new"
            else:
                d = (mb - ma) / ma * 100
                better = d > 0 if more_is_better else d < 0
                change = "the same" if abs(d) < 2 else f"{'**' if abs(d) >= 10 and better else ''}{abs(d):.0f}% {'more' if d > 0 else 'less'}{'**' if abs(d) >= 10 and better else ''}"
            lines.append(f"| {name} | {fmt(ma)} | {fmt(mb)} | {change} |")
        counted = ", ".join("%s %d of %d" % (side, len(good[side]), len(results[scenario][side])) for side in (before, after))
        lines += ["", f"Median of the runs that count ({counted}), the builds taking turns."]
        if not good[before] or not good[after]:
            lines.append("NO COMPARISON: a side has no run that counts.")
        lines += ["%s run %d not counted: %s" % (side, i + 1, "; ".join(r["invalid"]))
                  for side in (before, after) for i, r in enumerate(results[scenario][side]) if r.get("invalid")]
        lines.append("")
    return "\n".join(lines)


def main():
    global SAVE
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--before", required=True)
    ap.add_argument("--after", required=True)
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--scenarios", default="laps,stand")
    ap.add_argument("--port", type=int, default=36146, help="UDP; the game, RCON and client ports follow it")
    ap.add_argument("--out", default=None)
    ap.add_argument("--repo", default=REPO, help="the GitHub repository a tag's download comes from")
    ap.add_argument("--save", default=str(SAVE), help="the save each run plays a fresh copy of (default: Zenith Test)")
    ap.add_argument("--settings", choices=["fresh", "owner"], default="fresh",
                    help="fresh: a new settings file each run (the default); owner: the client's own user://settings.cfg (as before)")
    frame_cap.add_argument(ap, "frames")
    test_profile.add_arguments(ap)
    import test_telemetry
    test_telemetry.add_turn_arguments(ap)
    a = ap.parse_args()
    test_telemetry.refuse_if_locked()
    owner_game.refuse()
    SAVE = pathlib.Path(a.save)
    ports = (a.port, a.port + 1, a.port + 2, a.port + 3)
    for p in (ports[0], ports[3]):  # (before the turn: it can take hours to come)
        if not port_free(p):
            sys.exit(f"port {p} is in use")
    test_telemetry.perf_turn("Two builds compared", "compare_builds", now=a.now, turn_wait=a.turn_wait)
    keep = pathlib.Path(a.out) if a.out else ROOT / "art-src" / "bench" / f"{slug(a.before)}-vs-{slug(a.after)}"
    keep.mkdir(parents=True, exist_ok=True)
    with run_folder.fast(keep) as out:
        compare(a, keep, out, ports)


def compare(a, keep, out, ports):
    """keep: where the downloaded builds stay from one comparison to the next; out: this one's runs and results."""
    builds = [resolve(a.before, keep, a.repo).set_profile(test_profile.chosen(a), a.settings),
              resolve(a.after, keep, a.repo).set_profile(test_profile.chosen(a), a.settings)]
    labels = [a.before, a.after]
    profiles = {}
    for build, label in zip(builds, labels):
        profiles[label] = test_profile.record(build.profile) if build.profile is not None else {"line": build.profile_line()}
        log(f"{label}: {build.profile_line()}; settings {a.settings}")
    results = {}
    for scenario in a.scenarios.split(","):
        results[scenario] = {labels[0]: [], labels[1]: []}
        for i in range(a.runs):
            for bi, (build, label) in enumerate(zip(builds, labels)):
                log(f"{scenario} run {i + 1}: {label}")
                # Each build + scenario + run its own folder under out (a label that is a path stays a name).
                run_dir = out / "runs" / f"{bi + 1}-{slug(build.label)}" / f"{scenario}-{i + 1}"
                r = run_once(build, scenario, run_dir, ports, fps_cap=a.fps_cap)
                log("  ", json.dumps({k: round(v, 2) if isinstance(v, float) else v for k, v in r.items()}))
                results[scenario][label].append(r)
                (out / "results.json").write_text(json.dumps(dict(results, profiles=profiles, settings=a.settings), indent=1))
    md = table(results, labels[0], labels[1]) + "\n" + "\n".join(
        f"- {label}: {b.profile_line()}" for b, label in zip(builds, labels)) + f"\n- settings: {a.settings}\n- {frame_cap.choose('frames', a.fps_cap).text()}\n"
    warn = governor_warning(results)
    if warn:
        md += "\n" + warn + "\n"
    (out / "table.md").write_text(md, encoding="utf-8")
    print(md)
    if any(r.get("invalid") for by_build in results.values() for runs in by_build.values() for r in runs):
        sys.exit(1)


if __name__ == "__main__":
    import test_telemetry
    test_telemetry.run_main(main)
