#!/usr/bin/env python3
"""What an attack costs on screen: a scratch map with a turret wall, a block of machines behind it and waves of
enemies, watched by the client in a muted window, once with Immersive Enemies and once without.

    python tools/bench/fight_scene.py                      # both runs, 1080p, about 10 minutes
    python tools/bench/fight_scene.py --only with          # with the add-on only
    python tools/bench/fight_scene.py --light              # small to big enemies, 2 flamethrower turrets, no corpses
    python tools/bench/fight_scene.py --only with --name main --checkout <a checkout of main>   # another version, same fight
    python tools/bench/fight_scene.py --only with --name no-fires --no-flamethrowers            # one suspect left out
    python tools/bench/fight_scene.py --only with --name no-corpses --no-corpses
    python tools/bench/fight_scene.py --only with --name no-fight-shadows --client-arg=--combat-shadows=off
    python tools/bench/fight_scene.py --only with --name no-shadows --shadows off
    python tools/bench/fight_scene.py --only with --name default-look --look default       # without Cinematic's effects
    python tools/bench/fight_scene.py --report <run folder>   # a kept run again, no window

By default a late game's fight: big and behemoth enemies, 12 flamethrower turrets with fuel, 200 corpses by the wall.
The map is made here (fixed seed, no save needed); the wall, turrets and enemies are tools/attack_wave.py's, the
window, server and frame record tools/bench/walk_bench.py's (route "fight"). It ends with one table a run: calm, the
first wave and the second wave (median, 99%, longest, frames over 33 and 50 ms, wait for the renderer, pipelines
compiled, draw calls), the GPU's passes, and every frame over 50 ms with its parts. A first wave that is worse than
the second points at things made for the first time; both alike at the steady cost. The run folder also keeps
spikes.log (--spike-log=50). A run below 60 UPS doesn't count.
"""
import argparse
import collections
import json
import os
import pathlib
import subprocess
import sys
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import attack_wave  # noqa: E402
import rcon  # noqa: E402

SEED = 4711
WAVE_S = 15  # what counts as a wave: from its start until the turrets are done with it
SPIKE_MS = 50.0

PREPARE = """
local s = game.surfaces.nauvis
s.request_to_generate_chunks({ 0, 0 }, 7) s.force_generate_chunk_requests()
for _, e in pairs(s.find_entities_filtered({ force = "enemy" })) do e.destroy() end
local area = { { -110, -80 }, { 110, 80 } }
for _, e in pairs(s.find_entities_filtered({ area = area, type = { "tree", "simple-entity", "cliff", "resource", "fish" } })) do e.destroy() end
local tiles = {}
for x = -110, 109 do for y = -80, 79 do tiles[#tiles + 1] = { name = "grass-1", position = { x, y } } end end
s.set_tiles(tiles)
storage.f3d.puppet.teleport({ 0, 0 }, s)
rcon.print("ground ready")
"""
# Machines behind the wall (it stands at x = 20): lights that cast shadows draw what stands round them again.
BLOCK = """
local s, f, n = game.surfaces.nauvis, game.forces.player, 0
for i = 0, 15 do for j = -8, 8 do
  local x, y = -46 + i * 3.5, j * 4
  local name = (i + j) % 3 == 0 and "stone-furnace" or (i + j) % 3 == 1 and "assembling-machine-2" or "chemical-plant"
  if s.can_place_entity({ name = name, position = { x, y }, force = f }) and s.create_entity({ name = name, position = { x, y }, force = f, raise_built = true }) then n = n + 1 end
end end
rcon.print("machines " .. n)
"""

# A late game's fight (not --light): ten more flamethrower turrets, corpses in front of the wall, and the enemies an
# evolution of 0.97 sends.
HEAVY = attack_wave.PRELUDE + """
local n, dead = 0, 0
for i = 0, 9 do
  if mk({ name = "flamethrower-turret", position = { ox - 6, oy - 23 + i * 5 }, direction = defines.direction.east }) then n = n + 1 end
end
local kinds = { "big-biter-corpse", "big-spitter-corpse", "behemoth-biter-corpse", "behemoth-spitter-corpse" }
for i = 0, 199 do
  local at = { ox + 4 + (i % 10) * 2.2, oy - 22 + math.floor(i / 10) * 2.2 }
  if s.create_entity({ name = kinds[i % 4 + 1], position = at, force = "neutral" }) then dead = dead + 1 end
end
rcon.print("more flamethrower turrets " .. n .. ", corpses " .. dead)
"""
LIGHT_KINDS = """{ "small-biter", "small-biter", "medium-biter", "medium-biter", "big-biter",
  "small-spitter", "medium-spitter", "big-spitter" }"""
HEAVY_KINDS = """{ "big-biter", "big-biter", "behemoth-biter", "medium-biter",
  "big-spitter", "big-spitter", "behemoth-spitter", "medium-spitter" }"""

NO_FLAMERS = attack_wave.PRELUDE + """
local n = 0
for _, e in pairs(s.find_entities_filtered({ name = "flamethrower-turret" })) do e.destroy() n = n + 1 end
rcon.print("flamethrower turrets taken away " .. n)
"""
# (The first wave leaves its own, so these go again before the second.)
NO_CORPSES = attack_wave.PRELUDE + """
local n = 0
for _, e in pairs(s.find_entities_filtered({ type = "corpse" })) do e.destroy() n = n + 1 end
rcon.print("corpses taken away " .. n)
"""


def wave_code(n: int, light: bool) -> str:
    code = attack_wave.WAVE
    if not light:
        if LIGHT_KINDS not in code:
            raise RuntimeError("attack_wave.py's list of enemies changed: only --light can use it")
        code = code.replace(LIGHT_KINDS, HEAVY_KINDS)
    return code % {"n": n}


def say(*x) -> None:
    print("[fight_scene]", *x, flush=True)


def make_map(folder: pathlib.Path) -> pathlib.Path:
    import scratch_server
    save = folder / "fight.zip"
    if not save.is_file():
        maker = scratch_server.ScratchServer(save_path=save, seed=SEED)
        try:
            maker.prepare()
        finally:
            maker.cleanup()
    return save


def drive(bench: subprocess.Popen, a, ports: list, log: dict) -> None:
    """Beside the bench: once the client has joined, the ground, the wall and the waves; their ticks go into `log`."""
    password = a.checkout / "server" / "data" / "rcon-password.txt"
    os.environ["FACTORIO_RCON_PASSWORD_FILE"] = str(password)
    attack_wave.PORT = ports[2]
    joined = "client on port %d" % (ports[0] + 3)
    while bench.poll() is None:
        try:
            if joined in rcon.run("/f3d-status", port=ports[2], timeout=10.0):
                break
        except (OSError, ValueError):
            pass
        time.sleep(1)
    try:
        time.sleep(5)  # (walk_bench puts the character at the start again once the client is in)
        scene = [PREPARE, BLOCK, attack_wave.BUILD] + ([] if a.light else [HEAVY])
        scene += ([NO_FLAMERS] if a.no_flamethrowers else []) + ([NO_CORPSES] if a.no_corpses else []) + [attack_wave.REFILL]
        for code in scene:
            say(attack_wave.lua(code).strip())
        end = time.time() + a.warm + 20
        while time.time() < end and bench.poll() is None:
            time.sleep(1)
        for n in a.waves:
            attack_wave.lua(attack_wave.REFILL)
            if a.no_corpses:
                attack_wave.lua(NO_CORPSES)
            tick = int(attack_wave.lua("rcon.print(game.tick)"))
            say(attack_wave.lua(wave_code(n, a.light)).strip(), "at tick", tick)
            log["waves"].append([n, tick])
            time.sleep(a.gap)
            log["left"].append(attack_wave.lua(attack_wave.COUNT).split()[0])
    except Exception as e:  # (the run goes on and is reported as failed)
        log["failed"] = repr(e)[:300]
        say("the scene failed:", log["failed"])


def pct(values: list, q: float) -> float:
    values = sorted(values)
    return values[min(len(values) - 1, int(q * len(values)))] if values else 0.0


def sections(frames: list, waves: list) -> list:
    """[(name, frames)]: the 15 s before the first wave, then each wave's first WAVE_S seconds (by the server's ticks)."""
    out = []
    if waves:
        t = waves[0][1]
        out.append(("calm", [f for f in frames if t - WAVE_S * 60 <= f[11] < t]))
    for i, (_n, t) in enumerate(waves):
        out.append(("wave %d" % (i + 1), [f for f in frames if t <= f[11] < t + WAVE_S * 60]))
    return out


def gpu_steps(frames: list) -> dict:
    total = collections.Counter()
    for f in frames:
        if len(f) > 21 and isinstance(f[21], dict):
            total.update(f[21])
    return {k: round(v / max(1, len(frames)), 2) for k, v in total.most_common(7)}


def slowest_second(frames: list) -> str:
    """The second with the highest mean frame: its frame time, the GPU's passes, draw calls and what was alive in it."""
    by_second = collections.defaultdict(list)
    for f in frames:
        by_second[f[11] // 60].append(f)
    if not by_second:
        return "no frames"
    rows = max(by_second.values(), key=lambda v: sum(f[0] for f in v) / len(v))
    n = len(rows)
    alive = collections.Counter()
    for f in rows:
        alive.update({k: v for k, v in f[18].items() if not k.startswith("ms_") and k not in ("merged_tris", "merged")})
    gpu = gpu_steps(rows)
    return "%.1f ms a frame, scripts %.1f, draw calls %d, GPU %s; alive %s" % (
        sum(f[0] for f in rows) / n, sum(f[12] for f in rows) / n, sum(f[16] for f in rows) / n,
        ("(ms) %s" % gpu) if gpu else "not timed", {k: round(v / n) for k, v in alive.items() if v})


def weapon_parts(frames: list) -> str:
    """The weapon effects' parts (weapon_fx.gd's own stamps): the mean ms a frame in the slowest tenth, and the most in one."""
    slow = sorted(frames, key=lambda f: -f[0])[:max(1, len(frames) // 10)]
    total, most = collections.Counter(), collections.Counter()
    for f in slow:
        for k, v in f[19].items():
            if k.startswith("w_wfx_"):
                total[k[6:]] += v
                most[k[6:]] = max(most[k[6:]], v)
    return ", ".join("%s %.1f (%.1f)" % (k, v / len(slow), most[k]) for k, v in total.most_common()) or "not timed"


def report(out: pathlib.Path) -> str:
    frames = json.loads((out / "probe.json").read_text(encoding="utf-8"))["frames"]
    log = json.loads((out / "waves.json").read_text(encoding="utf-8"))
    lines = ["%-8s %6s %7s %7s %8s %6s %6s %9s %10s %7s" % (
        "", "frames", "median", "99%", "longest", ">33ms", ">50ms", "max wait", "pipelines", "draws")]
    parts = sections(frames, log["waves"])
    for name, rows in parts:
        ms = [f[0] for f in rows]
        lines.append("%-8s %6d %7.1f %7.1f %8.1f %6d %6d %9.1f %10d %7d" % (
            name, len(rows), pct(ms, 0.5), pct(ms, 0.99), max(ms, default=0.0), sum(v > 33 for v in ms), sum(v > 50 for v in ms),
            max((f[19].get("rt_lag", 0.0) for f in rows), default=0.0), sum(f[15] for f in rows), pct([f[16] for f in rows], 0.5)))
    for name, rows in parts:
        lines.append("%s, its slowest second: %s" % (name, slowest_second(rows)))
        lines.append("  weapon effects in its slowest tenth, mean (most) ms: %s" % weapon_parts(rows))
    if not any(f[18].get("creatures") for _name, rows in parts[1:] for f in rows):
        lines.append("INVALID: no enemy was ever in view")
    if log["waves"]:
        t0 = log["waves"][0][1]
        long = [f for f in frames if f[0] > SPIKE_MS]
        lines.append("frames over %d ms: %d" % (SPIKE_MS, len(long)))
        for f in sorted(long, key=lambda f: -f[0])[:20]:
            nodes = sorted(f[14].items(), key=lambda kv: -kv[1])[:4]
            lines.append("  %7.1f ms at %6.1f s: scripts %.1f %s, renderer %.1f behind, pipelines %d %s" % (
                f[0], (f[11] - t0) / 60.0, f[12], dict(nodes), f[19].get("rt_lag", 0.0), f[15],
                {k: v for k, v in f[19].items() if k.startswith("pl_")}))
        compiled = [f for f in frames if f[15] > 0]
        lines.append("frames that compiled pipelines: %s" % ([("%.1f s" % ((f[11] - t0) / 60.0), f[15], "%.0f ms" % f[0]) for f in compiled[:20]] or "none"))
    if log.get("failed"):
        lines.append("INVALID: " + log["failed"])
    return "\n".join(lines)


def run(a, name: str, extra: list, save: pathlib.Path) -> int:
    out = a.out / name
    out.mkdir(parents=True, exist_ok=True)
    ports = [int(p) for p in a.ports.split(",")]
    log: dict = {"waves": [], "left": []}
    cmd = [sys.executable, str(ROOT / "tools" / "bench" / "walk_bench.py"), "--worktree", str(a.checkout), "--route", "fight",
           "--save", str(save), "--surface", "nauvis", "--at=0,0", "--camera", a.camera, "--warmup", str(int(a.warm)),
           "--join-timeout", str(a.join_timeout),
           "--ports", a.ports, "--out", str(out), "--diagnostic", "--engine-arg=--gpu-profile",
           "--client-arg=--spike-log=%d" % SPIKE_MS, "--client-arg=--spike-log-path=" + (out / "spikes.log").as_posix()]
    for line in ('look="cinematic-shaders/cinematic"', 'shadows="%s"' % a.shadows, 'lod_quality="ultra"') if a.look == "cinematic" else ():
        cmd += ["--client-setting", line]
    say("run", name)
    bench = subprocess.Popen(cmd + extra + a.rest)
    scene = threading.Thread(target=drive, args=(bench, a, ports, log), daemon=True)
    scene.start()
    rc = bench.wait()
    scene.join(20)
    (out / "waves.json").write_text(json.dumps(log), encoding="utf-8")
    if not (out / "probe.json").is_file():
        say(name, "NOT RUN to its end (exit %d)" % rc)
        return rc or 1
    print("\n== %s\n%s\n" % (name, report(out)), flush=True)
    return rc


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", type=pathlib.Path, default=ROOT / "art-src" / "bench" / "fight", help="the runs' folder")
    ap.add_argument("--only", choices=("with", "without"), help="one of the two runs")
    ap.add_argument("--waves", default="100,100", help="enemies in each wave")
    ap.add_argument("--join-timeout", type=float, default=900.0, help="s the client may take to join (a PC's first start makes its shaders)")
    ap.add_argument("--light", action="store_true", help="small to big enemies, 2 flamethrower turrets, no corpses")
    ap.add_argument("--no-flamethrowers", action="store_true", help="the same fight without their fire")
    ap.add_argument("--no-corpses", action="store_true", help="no corpses at the start of either wave")
    ap.add_argument("--shadows", default="ultra", help="the setting's value (with the cinematic look)")
    ap.add_argument("--name", default="", help="a run's folder name in place of with / without")
    ap.add_argument("--checkout", type=pathlib.Path, default=ROOT, help="the checkout whose client and bridge run")
    ap.add_argument("--gap", type=float, default=55.0, help="seconds from one wave to the next")
    ap.add_argument("--warm", type=float, default=45.0, help="seconds the client settles first")
    ap.add_argument("--camera", default="20,42,30", help="yaw,pitch,distance")
    ap.add_argument("--look", choices=("cinematic", "default"), default="cinematic")
    ap.add_argument("--ports", default="35830,35831,35832")
    ap.add_argument("--report", type=pathlib.Path, help="print a kept run's table again")
    a, a.rest = ap.parse_known_args()
    if a.report:
        print(report(a.report))
        return 0
    a.waves = [int(n) for n in a.waves.split(",")]
    a.out, a.checkout = a.out.resolve(), a.checkout.resolve()
    a.out.mkdir(parents=True, exist_ok=True)
    save = make_map(a.out)
    rc = 0
    if a.only != "without":
        rc |= run(a, a.name or "with", [], save)
    if a.only != "with":
        rc |= run(a, a.name + "-without" if a.name else "without", ["--without-addon", "immersive-enemies"], save)
    return rc


if __name__ == "__main__":
    raise SystemExit(main())
