"""Multiplayer bridge load: N simulated players on one headless server, and how far the bridge holds.

    python tools/bench/bridge_load.py --players 1,2,4,8 --step-seconds 60            # own server, Zenith Test.zip
    python tools/bench/bridge_load.py --players 1,2,4,8,9 --binary --save my-base.zip # binary frames; 9 = past the limit
    python tools/bench/bridge_load.py --port 34200 --rcon-port 34198 --players 1,2   # a server already running
    python tools/bench/bridge_load.py --mock --players 1,2 --step-seconds 10          # tools/mock_server.py (smoke)
    python tools/bench/bridge_load.py --dry-run --players 1,2,4,8                     # the plan and commands only
    python tools/bench/bridge_load.py --relay --players 1,2,4 --save my-base.zip      # every player through server/relay.py
    python tools/bench/bridge_load.py --relay --relay-arg=--no-mux --players 1,2,4    # ... with the relay's mux socket off
    python tools/bench/bridge_load.py --port 36920 --rcon-port 36922 --home 0.5,77 --spread 8 --roam 24 \
        --hello-extra '{"ss": 1}' --step-begin "/f3d-bs bytes on" --step-end "/f3d-bs bytes"   # a scene of one's own

--home X,Y: the first player is moved there once it has joined and the others start round it (--spread); --roam N:
the profile's roam_tiles (how far a player strays from its start). --hello-extra JSON: keys added to every player's
hello. --step-begin CMD / --step-end CMD (repeatable): RCON commands sent as a step's measured time starts and ends;
the replies are kept in the step (summary.json `rcon_begin`, `rcon_end`), for counters the tool does not know.

--chart-gate off|on (own server; off): whether ground nobody explored is sent and generated as well (/f3d-perf chart_gate; players have it
on). The output, summary.json and summary.md say how it stood; a running server is left as it is.

--relay: the tool starts server/relay.py on a free TCP port in front of the server's bridge port (its log is
<out>/relay.out) and each player connects to it over TCP as Zenith does (frames, docs/PROTOCOL.md "Over the
network"), not from a UDP socket of its own; the relay's own UDP port per player is what the bridge sees. It is stopped at
the end. --relay-arg=ARG (repeatable; use the `=`) passes ARG to the relay. Without --relay nothing changes.

A server of its own: a copy of the save in the run folder, scratch ports (--ports, 36500-36502), started with
server/run-server.ps1 (Windows) or server/run-headless.sh (Linux; FACTORIO or --factorio names the binary, e.g.
from server/download-headless.sh), a lock file so two runs can't share a machine's server folder, stopped with
RCON /quit (and killed if it doesn't go). Then players join one by one, each from its own UDP socket and session
id as a real Zenith does (the bridge's first client, then up to 7 more: session.lua MAX_EXTRA), and act out a
player profile (tools/bench/player_profiles/<name>.json: walking, hovering, building, windows, the map, research,
crafting, blueprints, chat; every rate in the file, taken from the client's code). Each step of the ramp adds
players up to its count, warms up, then measures for --step-seconds:

  server   UPS (game.tick over wall time by RCON, every 2 s; or the messages' tick `k` with --mock), the bridge's
           time a tick by module (/f3d-profile on, the 10 s averages /f3d-status shows), the work budget and its
           queues, each client's chunks queued, messages waiting and rate level (/f3d-status)
  players  request -> answer latency (hinfo, open -> gui, sub -> the chunk's first chunk/ents, map -> first chart,
           minimap, build -> add, pick, copy -> clip), bytes and packets a second both ways, messages by type,
           reliable gaps NACKed / recovered / lost, datagrams lost (the bridge numbers every datagram it sends,
           across clients: `dg` with `dq`), refusals, players never welcomed (past the limit) or starved

Results: <out>/summary.json and summary.md (a table per step, and the knee: the first step whose UPS median is
under --ups-floor or whose latency p99 passes --p99-ms), in art-src/bench/bridge-load/<time> of the main
checkout unless --out says. Nothing per packet is kept. Standard library only (plus the repo's tools/).
"""

from __future__ import annotations

import argparse
import json
import math
import os
import pathlib
import random
import re
import shutil
import socket
import subprocess
import sys
import threading
import time

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import protocol  # noqa: E402
import rcon  # noqa: E402
import own_server  # noqa: E402

sys.path.insert(0, str(ROOT / "server"))
import relay as relay_mod  # noqa: E402  (its framing and the greeting bytes)

PROFILES = HERE / "player_profiles"
ACTIVITIES = ("walk", "stand", "build", "window", "drive", "map", "research")
ACTIONS = ("hinfo", "build", "craft", "copy_paste", "pick", "chat")
BRIDGE_LIMIT = 8  # the first client + session.lua's MAX_EXTRA (7)
DEFAULT_PORTS = (36500, 36501, 36502)  # UDP (bridge), game, RCON
LATENCY_KINDS = ("join", "hinfo", "open", "sub", "map", "minimap", "build", "pick", "copy")
# /f3d-profile's modules timed straight from on_tick (control.lua); the rest run inside `bridge` or `poll`.
TOP_MODULES = ("warm", "poll", "bridge", "transport", "gc")
# --report-ups mirrors client/scripts/world/ups_governor.gd (feed / _measure): a [seconds, tick] sample every 0.25 s,
# UPS = ticks advanced / seconds over a 3 s and a 10 s window, 0 while a window is not yet 90% full or the game stalled.
UPS_WINDOW = 3.0
UPS_LONG_WINDOW = 10.0
UPS_SAMPLE_EVERY = 0.25
UPS_STALL_GAP = 0.6  # a single no-tick gap over this is a pause or save (governor v2)
UPS_STALL_CONSEC = 0.25  # or two stalled intervals in a row of at least this
UPS_REPORT_EVERY = 1.0


def ups_feed(samples, now, tick):
    """The client's feed(): keep a [seconds, tick] sample every 0.25 s, drop the ones older than the long window."""
    if not samples or now - samples[-1][0] >= UPS_SAMPLE_EVERY:
        samples.append([now, tick])
    while len(samples) > 2 and now - samples[1][0] >= UPS_LONG_WINDOW:
        samples.pop(0)


def ups_measure(samples, now, window):
    """The client's _measure(): ticks advanced a second over the newest sample at least `window` old; 0 while the
    samples do not span 90% of the window or the game stalled in it."""
    if not samples:
        return 0.0
    first = len(samples) - 1
    while first > 0 and now - samples[first][0] < window:
        first -= 1
    secs = samples[-1][0] - samples[first][0]
    if secs < window * 0.9:
        return 0.0
    prev_stalled = False
    for i in range(first + 1, len(samples)):
        dt = samples[i][0] - samples[i - 1][0]
        if samples[i][1] <= samples[i - 1][1]:
            if dt > UPS_STALL_GAP or (prev_stalled and dt >= UPS_STALL_CONSEC):
                return 0.0
            prev_stalled = dt >= UPS_STALL_CONSEC
        else:
            prev_stalled = False
    return (samples[-1][1] - samples[first][1]) / secs
KNEE_KINDS = ("hinfo", "open", "sub", "map", "build")  # whose p99 can be the knee
TIMEOUT_S = {"hinfo": 3.0, "open": 3.0, "map": 6.0, "minimap": 6.0, "build": 3.0, "pick": 3.0, "copy": 3.0}
# Machine windows to open (prototype types from `protos`); a window activity with none near opens nothing.
OPEN_TYPES = {"assembling-machine", "furnace", "container", "logistic-container", "mining-drill", "lab", "boiler",
              "inserter", "chest", "rocket-silo", "radar", "roboport", "beacon", "storage-tank", "reactor", "generator"}

PROFILE_DEFAULTS = {
    "hello_every_s": 1.0, "hello": {}, "view_radius": 4, "sub_refresh_s": 5.0,
    "focus": {"every_s": 0.25, "r": 96}, "minimap": None, "roam_tiles": 160, "activities": {}, "actions": {},
}
ACTIVITY_DEFAULTS = {
    "walk": {"speed": 8.9, "repeat_s": 0.15, "turn_every_s": [2, 6]},
    "stand": {}, "build": {},
    "window": {"hold_s": [2, 8], "reach": 8},
    "drive": {"speed": 25.0},
    "map": {"chunks": 64, "res": 8, "refresh_s": 6.0, "block": 32, "quiet_s": 1.5, "pan_tiles_s": 40},
    "research": {"start_chance": 0.25},
}
ACTION_DEFAULTS = {
    "hinfo": {"same_every_s": 1.0}, "build": {"reach": 6, "rotate_chance": 0.3, "mine_after_s": [1, 6],
                                             "mine_repeat_s": 0.15, "items": ["transport-belt"]},
    "craft": {"n": [1, 5], "recipes": ["iron-gear-wheel"]}, "copy_paste": {"size": 6}, "pick": {},
    "chat": {"texts": ["hello"]},
}


# ---------------------------------------------------------------- profiles and the seeded schedule

def load_profile(name):
    """A profile by name (tools/bench/player_profiles/<name>.json) or path, defaults filled in, checked:
    ValueError says what is wrong."""
    path = pathlib.Path(name)
    if not path.is_file():
        path = PROFILES / (name + ".json")
    if not path.is_file():
        raise ValueError(f"no profile {name!r} (in {PROFILES.name}/: "
                         f"{', '.join(sorted(p.stem for p in PROFILES.glob('*.json')))})")
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except ValueError as e:
        raise ValueError(f"{path.name}: not JSON: {e}") from None
    return check_profile(raw, path.stem)


def _span(v, what):
    if not (isinstance(v, list) and len(v) == 2 and all(isinstance(x, (int, float)) for x in v) and 0 <= v[0] <= v[1]):
        raise ValueError(f"{what} must be [low, high] with 0 <= low <= high: {v!r}")
    return [float(v[0]), float(v[1])]


def _positive(v, what):
    if not (isinstance(v, (int, float)) and not isinstance(v, bool) and v > 0):
        raise ValueError(f"{what} must be a number above 0: {v!r}")
    return float(v)


def check_profile(raw, name="profile"):
    if not isinstance(raw, dict):
        raise ValueError(f"{name}: a profile is a JSON object")
    p = {k: (dict(v) if isinstance(v, dict) else v) for k, v in PROFILE_DEFAULTS.items()}
    p.update(raw)
    p.setdefault("name", name)
    _positive(p["hello_every_s"], "hello_every_s")
    _positive(p["sub_refresh_s"], "sub_refresh_s")
    if not (isinstance(p["view_radius"], int) and 0 <= p["view_radius"] <= 50):
        raise ValueError(f"view_radius is whole chunks 0-50: {p['view_radius']!r}")
    if not isinstance(p["hello"], dict):
        raise ValueError("hello is an object of hello fields")
    p["focus"] = {**PROFILE_DEFAULTS["focus"], **(p["focus"] or {})}
    _positive(p["focus"]["every_s"], "focus.every_s")
    if p["minimap"] is not None:
        p["minimap"] = {"chunks": 5, "res": 2, **p["minimap"]}
        _positive(p["minimap"]["every_s"], "minimap.every_s")
    acts = p["activities"]
    if not isinstance(acts, dict) or not acts:
        raise ValueError("activities: at least one of " + ", ".join(ACTIVITIES))
    for a, spec in list(acts.items()):
        if a not in ACTIVITIES:
            raise ValueError(f"unknown activity {a!r} (known: {', '.join(ACTIVITIES)})")
        spec = {**ACTIVITY_DEFAULTS[a], **spec}
        _positive(spec.get("weight"), f"activities.{a}.weight")
        spec["seconds"] = _span(spec.get("seconds"), f"activities.{a}.seconds")
        if spec["seconds"][1] <= 0:
            raise ValueError(f"activities.{a}.seconds must reach above 0")
        acts[a] = spec
    for k, spec in list(p["actions"].items()):
        if k not in ACTIONS:
            raise ValueError(f"unknown action {k!r} (known: {', '.join(ACTIONS)})")
        spec = {**ACTION_DEFAULTS[k], **spec}
        _positive(spec.get("every_s"), f"actions.{k}.every_s")
        during = spec.get("during", "any")
        if during != "any" and not (isinstance(during, list) and all(d in ACTIVITIES for d in during)):
            raise ValueError(f"actions.{k}.during is \"any\" or a list of activities: {during!r}")
        spec["during"] = during
        p["actions"][k] = spec
    return p


def player_rng(seed, index):
    """Player `index`'s own generator: the same run seed gives every player the same choices again."""
    return random.Random(f"bridge-load:{seed}:{index}")


def segments(profile, rng, seconds):
    """The player's activities for `seconds`: [(start_s, length_s, activity), ...], each drawn by weight
    with a length in its `seconds` span."""
    names = list(profile["activities"])
    weights = [profile["activities"][n]["weight"] for n in names]
    out, t = [], 0.0
    while t < seconds:
        a = rng.choices(names, weights)[0]
        lo, hi = profile["activities"][a]["seconds"]
        d = max(0.25, rng.uniform(lo, hi))
        out.append((round(t, 3), round(d, 3), a))
        t += d
    return out


def home_spots(seed, n, spread, origin=(0.0, 0.0)):
    """Where each player starts (tiles): player 0 at the origin, the rest round it up to `spread` tiles."""
    rng = random.Random(f"bridge-load-spots:{seed}")
    out = [origin]
    for _ in range(1, n):
        a = rng.uniform(0, math.tau)
        r = spread * (0.3 + 0.7 * rng.random())
        out.append((round(origin[0] + r * math.cos(a), 1), round(origin[1] + r * math.sin(a), 1)))
    return out


def ramp(text):
    """`--players 1,2,4,8` as a rising list."""
    try:
        steps = [int(v) for v in str(text).split(",") if v.strip()]
    except ValueError:
        raise argparse.ArgumentTypeError(f"--players is counts like 1,2,4,8: {text!r}") from None
    if not steps or any(n < 1 for n in steps) or steps != sorted(set(steps)):
        raise argparse.ArgumentTypeError(f"--players rises from 1 with no repeats: {text!r}")
    return steps


# ---------------------------------------------------------------- the maths

def percentile(values, p):
    """Nearest-rank percentile (p in 0-100) of a list, None when empty."""
    if not values:
        return None
    s = sorted(values)
    return s[max(0, min(len(s) - 1, math.ceil(p / 100.0 * len(s)) - 1))]


def lat_stats(values):
    if not values:
        return {"n": 0}
    return {"n": len(values), "p50": round(percentile(values, 50), 1), "p95": round(percentile(values, 95), 1),
            "p99": round(percentile(values, 99), 1), "max": round(max(values), 1)}


def ups_of(samples):
    """UPS readings from (wall s, game tick) samples: each pair's ticks over its time. {median, p10, min, n}."""
    s = sorted((t, k) for t, k in samples if k is not None)
    in_time = [(b[1] - a[1]) / (b[0] - a[0]) for a, b in zip(s, s[1:]) if b[0] > a[0]]
    ups = sorted(in_time)
    if not ups:
        return None
    # (series: the readings in time order, so a dip can be placed: the join's climb, or later.)
    # (mean: all the ticks over all the time; low5: the slowest stretch of at least 5 s.)
    mean = (s[-1][1] - s[0][1]) / (s[-1][0] - s[0][0]) if s[-1][0] > s[0][0] else None
    low5 = None
    j = 0
    for i in range(len(s)):
        while j < len(s) and s[j][0] - s[i][0] < 5.0:
            j += 1
        if j >= len(s):
            break
        v = (s[j][1] - s[i][1]) / (s[j][0] - s[i][0])
        low5 = v if low5 is None else min(low5, v)
    return {"median": round(percentile(ups, 50), 1), "p10": round(percentile(ups, 10), 1), "min": round(ups[0], 1),
            "mean": None if mean is None else round(mean, 1), "low5": None if low5 is None else round(low5, 1),
            "n": len(ups), "series": [round(u, 1) for u in in_time]}


def datagram_loss(numbers):
    """The bridge's datagram numbers (`dg` n, one count across all its clients) every player got: (received,
    missing) between the lowest and the highest, so what reached none of them."""
    got = set(numbers)
    if not got:
        return 0, 0
    span = max(got) - min(got) + 1
    return len(got), span - len(got)


def find_knee(steps, ups_floor=59.0, p99_ms=500.0, kinds=KNEE_KINDS):
    """The first step where the game slowed (UPS median under ups_floor) or a request's p99 passed p99_ms:
    {"players", "why"}, or None when every step held."""
    for st in steps:
        why = []
        ups = (st.get("server") or {}).get("ups") or {}
        if ups.get("median") is not None and ups["median"] < ups_floor:
            why.append(f"UPS {ups['median']} < {ups_floor:g}")
        for k in kinds:
            p99 = (st.get("latency") or {}).get(k, {}).get("p99")
            if p99 is not None and p99 > p99_ms:
                why.append(f"{k} p99 {p99:g} ms > {p99_ms:g}")
        if why:
            return {"players": st["players"], "why": "; ".join(why)}
    return None


STATUS_FIRST = re.compile(r"\[Zenith\] client on port (\d+), last seen (\d+) ticks ago; (\d+) chunks subscribed, "
                          r"(\d+) queued, (\d+) messages waiting")
STATUS_OTHER = re.compile(r"\[Zenith\] another client on port (\d+), its character at [^;]*; last seen (\d+) ticks ago; "
                          r"(\d+) chunks subscribed, (\d+) queued, (\d+) messages waiting, rate level (\d+)")
STATUS_RATE = re.compile(r"\[Zenith\] slowed down to rate level (\d+)")
STATUS_BUDGET = re.compile(r"\[Zenith\] work budget (\d+) units a tick; queues: ([^\n(]*)")
STATUS_GOV = re.compile(r"\[Zenith\] governor: pressure (\d+) of (\d+) \(level (\d+), entity (\d+), items (\d+), updates (\d+)\); "
                        r"lowest ([\d.]+|-) UPS of (\d+) reports; held (\d+) raised (\d+) lowered (\d+)")
STATUS_MODULE = re.compile(r"\[Zenith\] ([\w:.\-]+): Duration: ([\d.]+) ?ms per tick")


def parse_status(text):
    """/f3d-status as numbers: {"clients": {port: {seen, subs, queued, waiting, rate}}, "budget", "queues": {name: n},
    "modules": {name: ms a tick}, and "gov" (the governor line's numbers) when the line is there}."""
    out = {"clients": {}, "budget": None, "queues": {}, "modules": {}}
    m = STATUS_FIRST.search(text)
    if m:
        r = STATUS_RATE.search(text)
        out["clients"][int(m.group(1))] = {"seen": int(m.group(2)), "subs": int(m.group(3)), "queued": int(m.group(4)),
                                           "waiting": int(m.group(5)), "rate": int(r.group(1)) if r else 0}
    for m in STATUS_OTHER.finditer(text):
        out["clients"][int(m.group(1))] = {"seen": int(m.group(2)), "subs": int(m.group(3)), "queued": int(m.group(4)),
                                           "waiting": int(m.group(5)), "rate": int(m.group(6))}
    m = STATUS_BUDGET.search(text)
    if m:
        out["budget"] = int(m.group(1))
        for part in m.group(2).split(","):
            bits = part.strip().rsplit(" ", 1)
            if len(bits) == 2 and bits[1].isdigit():
                out["queues"][bits[0]] = int(bits[1])
    for name, ms in STATUS_MODULE.findall(text):
        out["modules"][name] = float(ms)
    m = STATUS_GOV.search(text)
    if m:
        # ("-": no report counted yet, a joiner's first ticks.)
        g = [None if m.group(7) == "-" else float(m.group(7))] + [int(m.group(i)) for i in (1, 2, 3, 4, 5, 6, 8, 9, 10, 11)]
        out["gov"] = {"p": g[1], "p_max": g[2], "level": g[3], "entity": g[4], "items": g[5], "updates": g[6],
                      "lowest": g[0], "reports": g[7], "held": g[8], "raised": g[9], "lowered": g[10]}
    return out


def server_step(polls, statuses):
    """One step's server side from its tick polls [(t, tick)] and parsed statuses."""
    out = {"ups": ups_of(polls)}
    if statuses:
        clients = {}
        for st in statuses:
            for port, c in st["clients"].items():
                agg = clients.setdefault(port, {"queued_max": 0, "waiting_max": 0, "rate_max": 0, "seen_max": 0})
                agg["queued_max"] = max(agg["queued_max"], c["queued"])
                agg["waiting_max"] = max(agg["waiting_max"], c["waiting"])
                agg["rate_max"] = max(agg["rate_max"], c["rate"])
                agg["seen_max"] = max(agg["seen_max"], c["seen"])
        out["clients"] = clients
        queues = {}
        for st in statuses:
            for q, n in st["queues"].items():
                queues[q] = max(queues.get(q, 0), n)
        out["queues_max"] = queues
        out["budget"] = statuses[-1]["budget"]
        mods = next((st["modules"] for st in reversed(statuses) if st["modules"]), {})
        if mods:
            # The timers nest (control.lua's on_tick): `bridge` wraps serve(), whose steps (inserters, belt_items,
            # world, ...) are timed too, and `poll` wraps the pkt:* handlers. So the tick's total is the top-level
            # ones only; `transport` also runs inside serve (flush, flush_priority), so its share there counts twice
            # (a small overstatement). Without `bridge` (an older mod) fall back to the plain sum.
            top = [mods[k] for k in TOP_MODULES if k in mods]
            out["bridge_ms"] = round(sum(top) if "bridge" in mods else sum(mods.values()), 3)
            out["bridge_ms_flat_sum"] = round(sum(mods.values()), 3)
            out["modules_top"] = dict(sorted(mods.items(), key=lambda kv: -kv[1])[:6])
            out["modules"] = mods
        govs = [st["gov"] for st in statuses if st.get("gov")]
        if govs:
            ps = [g["p"] for g in govs]
            out["gov"] = {"p_min": min(ps), "p_median": percentile(ps, 50), "p_max": max(ps), "p_last": ps[-1],
                          "raised": govs[-1]["raised"], "lowered": govs[-1]["lowered"],  # (the bridge's running counts)
                          "lowest_min": min((g["lowest"] for g in govs if g["lowest"] is not None), default=None),
                          "p_series": ps}  # (in time order, one every third poll)
    return out


# ---------------------------------------------------------------- one simulated player

class Stats:
    """What a player saw in one measured window."""

    def __init__(self, now):
        self.t0 = now
        self.bytes_in = self.pkts_in = self.bytes_out = self.pkts_out = 0
        self.types = {}  # t -> [messages, bytes (JSON lines only)]
        self.sent = {}   # t -> messages sent
        self.lat = {k: [] for k in LATENCY_KINDS}
        self.timeouts = {}
        self.nacks = self.recovered = self.lost_reliable = 0
        self.refusals = self.errors = 0
        self.dg = []
        self.ticks = []  # (wall, newest k) about every 0.5 s
        self.longest_quiet = 0.0
        self.last_packet = now
        self.chunks_full = 0
        self.chunks_same = 0
        self.problems = []


class Player:
    def __init__(self, index, server_addr, profile, seed, binary=False, check=False, sid_prefix="load",
                 report_ups=False, report_hold=1, relay=False, send_have=False, chunk_cache=None):
        self.i = index
        self.profile = profile
        self.rng = player_rng(seed, index)
        self.binary = binary
        self.check = check
        self.report_ups = report_ups
        self.report_hold = 1 if report_hold else 0
        self.send_have = bool(send_have)
        self.surface_index = 1
        self.chunk_cache = dict(chunk_cache) if chunk_cache else {}
        self.ups_samples = []
        self.next_ups = 0.0
        self.gv_last = None
        self.sid = f"{sid_prefix}-{seed}-{index}"
        self.server = server_addr
        self.relay = relay  # server_addr is a relay's TCP address: datagrams are frames on one connection
        self.inbuf = bytearray()
        self.dead = False
        if relay:
            self.sock = socket.create_connection(server_addr, timeout=5.0)
            self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            try:
                self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 * 1024 * 1024)
            except OSError:
                pass
            self.sock.sendall(relay_mod.GAME)
            greeting = b""
            while len(greeting) < 4:
                chunk = self.sock.recv(4 - len(greeting))
                if not chunk:
                    break
                greeting += chunk
            if greeting != relay_mod.GAME:
                self.dead = True  # refused (--max-clients) or closed: never welcomed
            self.sock.setblocking(False)
        else:
            self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            try:
                self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 * 1024 * 1024)
            except OSError:
                pass
            self.sock.bind(("127.0.0.1", 0))
            self.sock.setblocking(False)
            if hasattr(socket, "SIO_UDP_CONNRESET"):
                self.sock.ioctl(socket.SIO_UDP_CONNRESET, False)  # Windows: a lost send isn't a recv error
        # The port the bridge sees this player on: its own socket's, or (with the relay) the relay's, set once known.
        self.port = self.sock.getsockname()[1]
        self.stats = Stats(time.perf_counter())
        self.started = None
        self.welcomed = None
        self.ready = None
        self.refused = False
        self.home = None
        self.pos = None
        self.unit = None
        self.last_me = None
        self.newest_k = None
        self.last_tick_sample = 0.0
        self.next_hello = 0.0
        # the world as far as this player needs it
        self.protos = {}
        self.inv = {}
        self.recipes = []
        self.techs = {}  # name -> state (0 locked, 1 available, 2 researched)
        self.units = {}  # unit -> (proto id, x, y) of the chunks subscribed (fixed positions)
        self.chunk_units = {}
        # subscription and focus
        self.view = None  # the centre that moves on its own while driving (tiles), else None: the character
        self.sub_center = None
        self.subs = set()
        self.sub_wait = {}
        self.last_sub = -1e9
        self.focus_sent = None
        self.next_focus = 0.0
        # the reliable sequence
        self.max_r = 0
        self.missing = {}  # r -> [first seen missing, nacked at or None]
        # activities
        self.plan = []
        self.seg = None
        self.seg_end = 0.0
        self.heading = self.rng.uniform(0, math.tau)
        self.next_walk = self.next_turn = 0.0
        self.window = None  # {"u", "asked", "opened", "until"}
        self.map = None  # {"center", "queue", "flight", "pass_start", "last_arrival"}
        self.map_stamps = {}
        self.next_minimap = self.rng.uniform(0, 2.0)
        self.next_action = {k: self.rng.expovariate(1.0 / spec["every_s"]) for k, spec in profile["actions"].items()}
        self.hover = None  # (unit, proto, x, y)
        self.hover_sent = -1e9
        self.q = 0
        self.pending = {}  # (kind, key) -> sent at
        self.builds = []  # [x, y, sent at] waiting for their add
        self.own = []  # [unit, proto, x, y, rotate at or None, mine at]
        self.mining = None  # [unit, proto, x, y, started, next repeat]
        self.clip_wait = None  # sent at, for copy -> clip -> paste

    # -- sending

    def send(self, msg, now):
        if self.check:
            for p in protocol.client_problems(msg):
                if len(self.stats.problems) < 20:
                    self.stats.problems.append("sent " + p)
        data = json.dumps(msg, separators=(",", ":")).encode()
        try:
            if self.relay:
                if self.dead:
                    return
                self.sock.sendall(relay_mod.frame(data))
            else:
                self.sock.sendto(data, self.server)
        except (BlockingIOError, InterruptedError):
            return  # (a full TCP buffer: the command is lost, as a UDP datagram would be)
        except OSError:
            return
        self.stats.bytes_out += len(data)
        self.stats.pkts_out += 1
        t = msg.get("t", "?")
        self.stats.sent[t] = self.stats.sent.get(t, 0) + 1

    def hello(self, now):
        msg = {"t": "hello", "v": 1, "sid": self.sid, "w": 1 if self.welcomed else 0, **self.profile["hello"]}
        if self.binary:
            msg["bin"] = protocol.WIRE_VERSION
        self.send(msg, now)

    def bye(self, now):
        if self.mining:
            self.send({"t": "mine_stop"}, now)
        self.send({"t": "walk", "d": -1}, now)
        self.send({"t": "bye"}, now)

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass

    # -- receiving

    def _arrived(self):
        """The datagrams that came: from the UDP socket, or the frames of the relay's connection."""
        if not self.relay:
            while True:
                try:
                    data, _ = self.sock.recvfrom(65536)
                except (BlockingIOError, InterruptedError, ConnectionResetError, OSError):
                    return
                yield data
        if self.dead:
            return
        while True:
            try:
                chunk = self.sock.recv(1 << 18)
            except (BlockingIOError, InterruptedError):
                break
            except OSError:
                self.dead = True
                break
            if not chunk:
                self.dead = True
                break
            self.inbuf += chunk
        buf, at = self.inbuf, 0
        while len(buf) - at >= 4:
            (n,) = relay_mod.HEADER.unpack_from(buf, at)
            if len(buf) - at - 4 < n:
                break
            if n:
                yield bytes(buf[at + 4:at + 4 + n])
            at += 4 + n
        del buf[:at]

    def poll(self, now):
        for data in self._arrived():
            st = self.stats
            st.bytes_in += len(data)
            st.pkts_in += 1
            st.longest_quiet = max(st.longest_quiet, now - st.last_packet)
            st.last_packet = now
            try:
                if data[:1] == bytes((protocol.WIRE_MAGIC,)):
                    msgs = [(m, 0) for m in protocol.decode_frames(data)]
                else:
                    msgs = [(json.loads(line), len(line)) for line in data.decode("utf-8").split("\n") if line]
            except ValueError as e:
                if len(st.problems) < 20:
                    st.problems.append(f"bad datagram: {e}")
                continue
            for msg, size in msgs:
                if isinstance(msg, dict):
                    self.handle(msg, size, now)

    def handle(self, msg, size, now):
        st = self.stats
        t = msg.get("t", "?")
        rec = st.types.setdefault(t, [0, 0])
        rec[0] += 1
        rec[1] += size
        if self.check and len(st.problems) < 20:
            st.problems.extend(protocol.problems(msg)[:20 - len(st.problems)])
        k = msg.get("k")
        if isinstance(k, int) and (self.newest_k is None or k > self.newest_k):
            self.newest_k = k
            if now - self.last_tick_sample >= 0.5:
                st.ticks.append((now, k))
                self.last_tick_sample = now
        if t == "welcome":
            self.max_r, self.missing = 0, {}
        r = msg.get("r")
        if isinstance(r, int) and not isinstance(r, bool):
            self.reliable(r, now)
        fn = getattr(self, "on_" + t, None)
        if fn is not None:
            fn(msg, now)

    def reliable(self, r, now):
        if r in self.missing:
            del self.missing[r]
            self.stats.recovered += 1
        elif r > self.max_r + 1 and self.max_r > 0:
            for m in range(max(self.max_r + 1, r - 256), r):
                self.missing.setdefault(m, [now, None])
        self.max_r = max(self.max_r, r)

    def on_dg(self, msg, now):
        if isinstance(msg.get("n"), int):
            self.stats.dg.append(msg["n"])

    def on_welcome(self, msg, now):
        if self.welcomed is None:
            self.welcomed = now
            self.stats.lat["join"].append((now - self.started) * 1000)
        if isinstance(msg.get("x"), (int, float)):
            self.pos = (msg["x"] / 256, msg["y"] / 256)
        if isinstance(msg.get("si"), int):
            self.surface_index = msg["si"]
        self.unit = msg.get("u")
        self.subs, self.sub_wait, self.sub_center = set(), {}, None

    def on_ready(self, msg, now):
        if self.ready is None:
            self.ready = now
            self.next_ups = now + UPS_REPORT_EVERY
        bfar = self.profile.get("bfar")
        if bfar:
            # (--bfar: the belt distances a real client sends, belt_lanes.gd: n the Belt item distance, r far icons.)
            self.send({"t": "bfar", "n": bfar[0], "r": bfar[1], "m": bfar[2], "u": 0}, now)

    def on_wb(self, msg, now):
        gv = msg.get("gv")
        if isinstance(gv, list):
            self.gv_last = gv

    def _ups(self, now):
        """--report-ups: sample the game's tick as the client does, and report once a second (u / ul times 10)."""
        if self.newest_k is not None:
            ups_feed(self.ups_samples, now, self.newest_k)
        if self.ready is None or now < self.next_ups:
            return
        self.next_ups = now + UPS_REPORT_EVERY
        self.send({"t": "ups", "u": int(round(ups_measure(self.ups_samples, now, UPS_WINDOW) * 10)),
                   "ul": int(round(ups_measure(self.ups_samples, now, UPS_LONG_WINDOW) * 10)), "ld": 0,
                   "h": self.report_hold}, now)

    def on_surface(self, msg, now):
        if isinstance(msg.get("si"), int):
            self.surface_index = msg["si"]
        self.subs, self.sub_wait, self.sub_center = set(), {}, None
        self.units, self.chunk_units = {}, {}

    def on_protos(self, msg, now):
        for row in msg.get("l") or []:
            if isinstance(row, list) and len(row) >= 3:
                self.protos[row[0]] = (row[1], row[2])

    def on_inv(self, msg, now):
        self.inv = {row[0]: row[1] for row in msg.get("l") or [] if isinstance(row, list) and len(row) >= 2}

    def on_recipes(self, msg, now):
        self.recipes = [r for r in msg.get("l") or [] if isinstance(r, str)]

    def on_techs(self, msg, now):
        for row in msg.get("l") or []:
            if isinstance(row, list) and len(row) > 6 and isinstance(row[0], str):
                self.techs[row[0]] = row[6]

    def on_me(self, msg, now):
        if isinstance(msg.get("x"), (int, float)) and isinstance(msg.get("y"), (int, float)):
            self.pos = (msg["x"] / 256, msg["y"] / 256)
        self.last_me = now

    def _chunk_arrived(self, msg, now):
        c = (msg.get("cx"), msg.get("cy"))
        at = self.sub_wait.pop(c, None)
        if at is not None:
            self.stats.lat["sub"].append((now - at) * 1000)
        return c

    def on_chunk(self, msg, now):
        c = self._chunk_arrived(msg, now)
        if "same" in msg:
            self.stats.chunks_same += 1
            si = msg.get("rs", self.surface_index)
            prev = self.chunk_cache.get((si, c[0], c[1]))
            if prev is not None and isinstance(msg.get("same"), int):
                self.chunk_cache[(si, c[0], c[1])] = (msg["same"], prev[1])
        elif msg.get("none") is not True:
            self.stats.chunks_full += 1
            if all(isinstance(msg.get(k), int) for k in ("rs", "cx", "cy", "rv", "n")):
                self.chunk_cache[(msg["rs"], msg["cx"], msg["cy"])] = (msg["rv"], msg["n"])

    def on_kept(self, msg, now):
        rs = msg.get("rs")
        items = msg.get("l") or []
        if isinstance(rs, int) and isinstance(items, list):
            for i in range(0, len(items) - 3, 4):
                cx, cy, rv, n = items[i], items[i + 1], items[i + 2], items[i + 3]
                if all(isinstance(v, int) for v in (cx, cy, rv, n)):
                    self.chunk_cache[(rs, cx, cy)] = (rv, n)

    def on_ents(self, msg, now):
        c = self._chunk_arrived(msg, now)
        if msg.get("part", 1) == 1:
            for u in self.chunk_units.pop(c, ()):
                self.units.pop(u, None)
        for rec in msg.get("e") or []:
            self._record(rec, c)

    def _record(self, rec, c=None):
        if not (isinstance(rec, list) and len(rec) >= 5 and isinstance(rec[0], int) and rec[0] > 0):
            return None
        if c is None:
            c = (math.floor(rec[2] / 256 / 32), math.floor(rec[3] / 256 / 32))
        self.units[rec[0]] = (rec[1], rec[2], rec[3])
        self.chunk_units.setdefault(c, set()).add(rec[0])
        return rec

    def on_add(self, msg, now):
        rec = self._record(msg.get("e"))
        if rec is None:
            return
        for b in self.builds:
            if abs(rec[2] - b[0]) <= 384 and abs(rec[3] - b[1]) <= 384:
                self.builds.remove(b)
                self.stats.lat["build"].append((now - b[2]) * 1000)
                spec = self.profile["actions"]["build"]
                rot = now + 0.5 if self.rng.random() < spec["rotate_chance"] else None
                self.own.append([rec[0], rec[1], rec[2], rec[3], rot, now + self.rng.uniform(*spec["mine_after_s"])])
                break

    def on_del(self, msg, now):
        u = msg.get("u")
        self.units.pop(u, None)
        self.own = [o for o in self.own if o[0] != u]
        if self.mining and self.mining[0] == u:
            self.mining = None
            self.send({"t": "mine_stop"}, now)

    def _answer(self, kind, key, now):
        at = self.pending.pop((kind, key), None)
        if at is not None:
            self.stats.lat[kind].append((now - at) * 1000)
        return at is not None

    def on_hinfo(self, msg, now):
        self._answer("hinfo", msg.get("q"), now)

    def on_pick(self, msg, now):
        self._answer("pick", msg.get("q"), now)

    def on_gui(self, msg, now):
        w = self.window
        if w and w["opened"] is None and msg.get("u") == w["u"]:
            self._answer("open", w["u"], now)
            w["opened"] = now
            w["until"] = now + self.rng.uniform(*self.profile["activities"]["window"]["hold_s"])

    def on_chart(self, msg, now):
        c = (msg.get("cx"), msg.get("cy"))
        if isinstance(msg.get("st"), int):
            self.map_stamps[c] = msg["st"]
        for kind in ("map", "minimap"):
            self._answer(kind, "req", now)
        if self.map is not None:
            self.map["last_arrival"] = now
            f = self.map["flight"]
            if f is not None:
                f["left"].discard(c)

    def on_clip(self, msg, now):
        if self.clip_wait is not None:
            self.stats.lat["copy"].append((now - self.clip_wait) * 1000)
            self.clip_wait = None
            if msg.get("l") and self.pos:
                size = self.profile["actions"]["copy_paste"]["size"]
                a = self.rng.uniform(0, math.tau)
                x, y = self.pos[0] + math.cos(a) * size * 2, self.pos[1] + math.sin(a) * size * 2
                self.send({"t": "paste", "x": int(x * 256), "y": int(y * 256), "d": 0}, now)

    def on_msg(self, msg, now):
        if msg.get("rf") or msg.get("s") == "cannot_build":
            self.stats.refusals += 1
        if str(msg.get("text", "")).startswith("Bridge error"):
            self.stats.errors += 1
            if len(self.stats.problems) < 20:
                self.stats.problems.append("bridge said: " + str(msg.get("text"))[:200])

    # -- acting

    def centre(self):
        return self.view or self.pos

    def act(self, now):
        if self.started is None:
            self.started = now
        if now >= self.next_hello:
            self.hello(now)
            self.next_hello = now + self.profile["hello_every_s"]
        if self.welcomed is None:
            return
        if self.report_ups:
            self._ups(now)
        if self.pos is None:
            return
        self._segment(now)
        self._activity(now)
        self._subscribe(now)
        self._focus(now)
        self._minimap(now)
        self._actions(now)
        self._own(now)
        self._nack(now)
        self._timeouts(now)

    def _segment(self, now):
        if self.seg is not None and now < self.seg_end:
            return
        if self.seg is not None:
            self._leave(self.seg, now)
        if not self.plan:
            self.plan = segments(self.profile, self.rng, 600)
        _, length, a = self.plan.pop(0)
        self.seg = a
        self.seg_end = now + length
        self._enter(a, now)

    def _enter(self, a, now):
        spec = self.profile["activities"][a]
        if a == "walk":
            self.next_walk = now
            self.next_turn = now + self.rng.uniform(*spec["turn_every_s"])
        elif a == "drive":
            self.view = self.pos
        elif a == "map":
            self.map = {"center": self.pos, "queue": [], "flight": None, "pass_start": -1e9, "last_arrival": now,
                        "pan": self.rng.uniform(0, math.tau)}
        elif a == "research":
            if self.rng.random() < spec["start_chance"]:
                avail = sorted(n for n, s in self.techs.items() if s == 1)
                if avail:
                    self.send({"t": "research", "name": self.rng.choice(avail)}, now)

    def _leave(self, a, now):
        if a == "walk":
            self.send({"t": "walk", "d": -1}, now)
        elif a == "drive":
            self.view = None
        elif a == "map":
            self.map = None
        elif a == "window" and self.window:
            if self.window["opened"] is not None:
                self.send({"t": "close"}, now)
            self.pending.pop(("open", self.window["u"]), None)
            self.window = None

    def _steer(self, at):
        """Turns the heading home once the player is further than roam_tiles from it."""
        roam = self.profile["roam_tiles"]
        if self.home and roam and math.dist(at, self.home) > roam:
            self.heading = math.atan2(self.home[0] - at[0], -(self.home[1] - at[1]))

    def _activity(self, now):
        a = self.seg
        spec = self.profile["activities"][a]
        if a == "walk":
            if now >= self.next_turn:
                self.heading += self.rng.uniform(-math.pi / 2, math.pi / 2)
                self.next_turn = now + self.rng.uniform(*spec["turn_every_s"])
                self._steer(self.pos)
            if now >= self.next_walk:
                turn = int(round((self.heading % math.tau) / math.tau * 1000)) % 1000
                d = (int(round(turn / 125.0)) % 8) * 2
                self.send({"t": "walk", "d": d, "a": turn}, now)
                self.next_walk = now + spec["repeat_s"]
        elif a == "drive":
            dt = now - getattr(self, "_drive_t", now)
            self._drive_t = now
            if self.rng.random() < 0.01:
                self.heading += self.rng.uniform(-math.pi / 4, math.pi / 4)
            self._steer(self.view)
            step = spec["speed"] * min(dt, 0.25)
            self.view = (self.view[0] + math.sin(self.heading) * step, self.view[1] - math.cos(self.heading) * step)
        elif a == "window":
            self._window(now, spec)
        elif a == "map":
            self._map(now, spec)

    def _window(self, now, spec):
        w = self.window
        if w and w["opened"] is not None and now >= w["until"]:
            self.send({"t": "close"}, now)
            self.window = w = None
        if w and w["opened"] is None and now - w["asked"] > TIMEOUT_S["open"]:
            self.window = w = None  # (_timeouts counts it)
        if w is None:
            target = self._near(spec["reach"], OPEN_TYPES)
            if target is not None:
                u, p, x, y = target
                self.window = {"u": u, "asked": now, "opened": None, "until": 0.0}
                self.pending[("open", u)] = now
                self.send({"t": "open", "u": u, "p": p, "x": x, "y": y}, now)

    def _near(self, reach, types=None):
        """A random known entity within `reach` tiles of the view's centre (of these prototype types), or None."""
        cx, cy = self.centre()
        r2 = (reach * 256) ** 2
        fx, fy = cx * 256, cy * 256
        found = [(u, p, x, y) for u, (p, x, y) in self.units.items()
                 if (x - fx) ** 2 + (y - fy) ** 2 <= r2 and (types is None or self.protos.get(p, ("", ""))[1] in types)]
        if not found:
            return None
        found.sort()
        return self.rng.choice(found)

    def _map(self, now, spec):
        m = self.map
        step = spec["pan_tiles_s"] * min(now - m.get("t", now), 0.25)
        m["t"] = now
        m["center"] = (m["center"][0] + math.cos(m["pan"]) * step, m["center"][1] + math.sin(m["pan"]) * step)
        f = m["flight"]
        if f is not None and (not f["left"] or now - max(f["sent"], m["last_arrival"]) >= spec["quiet_s"]):
            m["flight"] = f = None
        if f is None and not m["queue"] and now - m["pass_start"] >= spec["refresh_s"]:
            m["queue"] = map_blocks(m["center"], spec["chunks"], spec["block"])
            m["pass_start"] = now
        if f is None and m["queue"]:
            x1, y1, x2, y2 = m["queue"].pop(0)
            self._ask_map(x1, y1, x2, y2, spec["res"], "map", now)
            m["flight"] = {"sent": now, "left": {(x, y) for x in range(x1, x2 + 1) for y in range(y1, y2 + 1)}}

    def _ask_map(self, x1, y1, x2, y2, res, kind, now):
        msg = {"t": "map", "cx1": x1, "cy1": y1, "cx2": x2, "cy2": y2, "res": res}
        h = [[x, y, self.map_stamps[(x, y)]] for y in range(y1, y2 + 1) for x in range(x1, x2 + 1) if (x, y) in self.map_stamps]
        if h:
            msg["h"] = h
        self.pending.setdefault((kind, "req"), now)
        self.send(msg, now)

    def _minimap(self, now):
        mm = self.profile["minimap"]
        if mm is None or self.map is not None or now < self.next_minimap:
            return
        self.next_minimap = now + mm["every_s"]
        cx, cy = math.floor(self.pos[0] / 32), math.floor(self.pos[1] / 32)
        h = mm["chunks"] // 2
        self._ask_map(cx - h, cy - h, cx + h, cy + h, mm["res"], "minimap", now)

    def _subscribe(self, now):
        r = self.profile["view_radius"]
        x, y = self.centre()
        c = (math.floor(x / 32), math.floor(y / 32))
        if c == self.sub_center and now - self.last_sub < self.profile["sub_refresh_s"]:
            return
        self.sub_center, self.last_sub = c, now
        want = {(c[0] + dx, c[1] + dy) for dx in range(-r, r + 1) for dy in range(-r, r + 1)}
        new_chunks = want - self.subs
        for chunk in new_chunks:
            self.sub_wait[chunk] = now
        for chunk in self.subs - want:
            self.sub_wait.pop(chunk, None)
            for u in self.chunk_units.pop(chunk, ()):
                self.units.pop(u, None)
        self.subs = want
        msg = {"t": "sub", "o": [c[0], c[1]], "r": r, "w": [[c[1] + dy, c[0] - r, 2 * r + 1] for dy in range(-r, r + 1)]}
        if self.send_have and new_chunks:
            si = self.surface_index
            h = []
            for cx, cy in sorted(new_chunks):
                entry = self.chunk_cache.get((si, cx, cy))
                if entry is not None:
                    h.append([si, cx, cy, entry[0], entry[1]])
                    if len(h) >= 512:
                        break
            if h:
                msg["h"] = h
        self.send(msg, now)

    def _focus(self, now):
        if now < self.next_focus:
            return
        self.next_focus = now + self.profile["focus"]["every_s"]
        at = self.centre()
        if self.focus_sent is not None and math.dist(at, self.focus_sent) < 1.0:
            return
        self.focus_sent = at
        f = self.profile["focus"]
        msg = {"t": "focus", "x": int(at[0] * 256), "y": int(at[1] * 256), "r": f["r"]}
        for k in ("vr", "ir"):
            if k in f:
                msg[k] = f[k]
        self.send(msg, now)

    def _actions(self, now):
        for kind, spec in self.profile["actions"].items():
            if now < self.next_action[kind]:
                continue
            self.next_action[kind] = now + self.rng.expovariate(1.0 / spec["every_s"])
            if spec["during"] != "any" and self.seg not in spec["during"]:
                continue
            getattr(self, "do_" + kind)(spec, now)
        # A hover that stays is asked about again about once a second (ui_model.gd ask_hover_info).
        hi = self.profile["actions"].get("hinfo")
        if hi and self.hover and now - self.hover_sent >= hi["same_every_s"] and (hi["during"] == "any" or self.seg in hi["during"]):
            self._ask_hinfo(now)

    def _ask_hinfo(self, now):
        u, p, x, y = self.hover
        self.q += 1
        self.pending = {k: v for k, v in self.pending.items() if k[0] != "hinfo"}  # one in flight, as the client
        self.pending[("hinfo", self.q)] = now
        self.hover_sent = now
        self.send({"t": "hinfo", "q": self.q, "u": u, "p": p, "x": x, "y": y}, now)

    def do_hinfo(self, spec, now):
        if any(k[0] == "hinfo" and now - t < 0.12 for k, t in self.pending.items()):
            return  # HINFO_PENDING_MSEC
        target = self._near(12)
        if target is not None:
            self.hover = target
            self._ask_hinfo(now)

    def do_build(self, spec, now):
        if self.mining or self.view is not None:
            return
        have = [i for i in spec["items"] if self.inv.get(i, 0) > 0]
        item = self.rng.choice(have) if have else spec["items"][0]
        a = self.rng.uniform(0, math.tau)
        d = self.rng.uniform(2.0, spec["reach"])
        x, y = int((self.pos[0] + math.cos(a) * d) * 256), int((self.pos[1] + math.sin(a) * d) * 256)
        self.builds.append([x, y, now])
        self.send({"t": "build", "item": item, "x": x, "y": y, "d": self.rng.choice((0, 4, 8, 12))}, now)

    def do_craft(self, spec, now):
        can = [r for r in spec["recipes"] if r in self.recipes] or spec["recipes"]
        self.send({"t": "craft", "recipe": self.rng.choice(can), "n": self.rng.randint(int(spec["n"][0]), int(spec["n"][1]))}, now)

    def do_copy_paste(self, spec, now):
        if self.clip_wait is not None:
            return
        h = spec["size"] / 2
        x, y = self.pos
        self.clip_wait = now
        self.send({"t": "copy", "x1": int((x - h) * 256), "y1": int((y - h) * 256), "x2": int((x + h) * 256),
                   "y2": int((y + h) * 256), "cut": 0, "bp": 0}, now)

    def do_pick(self, spec, now):
        if self.map is None:
            return
        cx, cy = self.map["center"]
        self.q += 1
        self.pending[("pick", self.q)] = now
        self.send({"t": "pick", "q": self.q, "x": int((cx + self.rng.uniform(-200, 200)) * 256),
                   "y": int((cy + self.rng.uniform(-200, 200)) * 256), "r": 512}, now)

    def do_chat(self, spec, now):
        self.send({"t": "chat", "text": f"[load {self.i}] " + self.rng.choice(spec["texts"])}, now)

    def _own(self, now):
        """The player's own buildings: turned once, then mined (held, repeated as the client does)."""
        spec = self.profile["actions"].get("build")
        if spec is None:
            return
        if self.mining:
            m = self.mining
            if now - m[4] > 4.0:
                self.send({"t": "mine_stop"}, now)
                self.own = [o for o in self.own if o[0] != m[0]]
                self.mining = None
            elif now >= m[5]:
                self.send({"t": "mine", "u": m[0], "p": m[1], "x": m[2], "y": m[3]}, now)
                m[5] = now + spec["mine_repeat_s"]
            return
        for o in self.own:
            if o[4] is not None and now >= o[4]:
                o[4] = None
                self.send({"t": "rotate", "u": o[0], "p": o[1], "x": o[2], "y": o[3], "rev": 0}, now)
            elif now >= o[5] and self.view is None:
                self.mining = [o[0], o[1], o[2], o[3], now, now]
                return

    def _nack(self, now):
        if not self.missing:
            return
        ask = sorted(r for r, (seen, nacked) in self.missing.items() if nacked is None and now - seen >= 0.05)[:64]
        if ask:
            for r in ask:
                self.missing[r][1] = now
            self.stats.nacks += 1
            self.send({"t": "nack", "r": ask}, now)
        for r, (seen, _) in list(self.missing.items()):
            if now - seen > 2.0:
                del self.missing[r]
                self.stats.lost_reliable += 1

    def _timeouts(self, now):
        for key, at in list(self.pending.items()):
            if now - at > TIMEOUT_S.get(key[0], 3.0):
                del self.pending[key]
                self.stats.timeouts[key[0]] = self.stats.timeouts.get(key[0], 0) + 1
        self.builds = [b for b in self.builds if now - b[2] <= TIMEOUT_S["build"]]
        if self.clip_wait is not None and now - self.clip_wait > TIMEOUT_S["copy"]:
            self.clip_wait = None
            self.stats.timeouts["copy"] = self.stats.timeouts.get("copy", 0) + 1

    # -- the window's numbers

    def report(self, now):
        st = self.stats
        secs = max(1e-6, now - st.t0)
        quiet = max(st.longest_quiet, now - st.last_packet)
        ups = None
        if len(st.ticks) >= 2:
            (t0, k0), (t1, k1) = st.ticks[0], st.ticks[-1]
            ups = round((k1 - k0) / (t1 - t0), 1) if t1 > t0 else None
        return {
            "player": self.i, "port": self.port, "welcomed": self.welcomed is not None, "refused": self.refused,
            "kb_in_s": round(st.bytes_in / 1024 / secs, 2), "pkts_in_s": round(st.pkts_in / secs, 1),
            "b_out_s": round(st.bytes_out / secs, 1), "pkts_out_s": round(st.pkts_out / secs, 1),
            "types_in": {t: v[0] for t, v in sorted(st.types.items(), key=lambda kv: -kv[1][0])},
            "kb_by_type": {t: round(v[1] / 1024, 1) for t, v in sorted(st.types.items(), key=lambda kv: -kv[1][1]) if v[1]},
            "sent": dict(sorted(st.sent.items(), key=lambda kv: -kv[1])),
            "nacks": st.nacks, "recovered": st.recovered, "lost_reliable": st.lost_reliable,
            "refusals": st.refusals, "errors": st.errors, "timeouts": dict(st.timeouts),
            "longest_quiet_s": round(quiet, 2), "me_age_s": round(now - self.last_me, 2) if self.last_me else None,
            "chunks_waiting": len(self.sub_wait), "chunks_full": st.chunks_full, "chunks_same": st.chunks_same,
            "ups_from_k": ups, "problems": st.problems[:5],
            **({"gv_last": self.gv_last} if self.gv_last is not None else {}),
        }


def map_blocks(center, chunks, block):
    """The map view's area round `center` (tiles) as requests of at most block x block chunks, nearest the
    middle first (map_cache.gd)."""
    cx, cy = math.floor(center[0] / 32), math.floor(center[1] / 32)
    h = chunks // 2
    x0, y0 = cx - h, cy - h
    out = []
    for by in range(y0, y0 + chunks, block):
        for bx in range(x0, x0 + chunks, block):
            out.append((bx, by, min(bx + block, x0 + chunks) - 1, min(by + block, y0 + chunks) - 1))
    out.sort(key=lambda b: ((b[0] + b[2]) / 2 - cx) ** 2 + ((b[1] + b[3]) / 2 - cy) ** 2)
    return out


# ---------------------------------------------------------------- the step's numbers

def step_summary(players_wanted, reports, latencies, dg_numbers, server, seconds):
    lat = {k: lat_stats(v) for k, v in latencies.items() if v}
    joined = [r for r in reports if r["welcomed"]]
    received, missing = datagram_loss(dg_numbers)
    starved = [r["player"] for r in joined if r["kb_in_s"] < 0.05 or (r["me_age_s"] is not None and r["me_age_s"] > 3.0)
               or r["longest_quiet_s"] > 3.0]
    n = max(1, len(joined))
    sums = {k: round(sum(r[k] for r in joined), 2) for k in ("kb_in_s", "pkts_in_s", "b_out_s", "pkts_out_s")}
    types = {}
    for r in joined:
        for t, c in r["types_in"].items():
            if t != "dg":  # (the datagram counter: one a datagram, not a message)
                types[t] = types.get(t, 0) + c
    if not (server or {}).get("ups"):
        ks = [r["ups_from_k"] for r in joined if r["ups_from_k"] is not None]
        if ks:
            server = dict(server or {}, ups={"median": round(percentile(ks, 50), 1), "min": min(ks), "n": len(ks),
                                             "from": "messages' k"})
    return {
        "players": players_wanted, "joined": len(joined), "refused": [r["player"] for r in reports if not r["welcomed"]],
        "starved": starved, "seconds": round(seconds, 1), "server": server or {}, "latency": lat,
        "timeouts": _sum_dicts(r["timeouts"] for r in joined),
        "traffic": {"total": sums, "per_player": {k: round(v / n, 2) for k, v in sums.items()},
                    "types_in_s": {t: round(c / max(seconds, 1e-6), 1) for t, c in sorted(types.items(), key=lambda kv: -kv[1])[:12]}},
        "reliable": {k: sum(r[k] for r in joined) for k in ("nacks", "recovered", "lost_reliable")},
        "chunks": {"full": sum(r.get("chunks_full", 0) for r in joined), "same": sum(r.get("chunks_same", 0) for r in joined)},
        "datagrams": {"received": received, "lost": missing},
        "refusals": sum(r["refusals"] for r in joined), "errors": sum(r["errors"] for r in joined),
        "problems": [p for r in reports for p in r["problems"]][:10],
        "per_player": reports,
    }


def _sum_dicts(ds):
    out = {}
    for d in ds:
        for k, v in d.items():
            out[k] = out.get(k, 0) + v
    return out


def markdown(summary):
    s = summary
    has_gov = any((st["server"] or {}).get("gov") for st in s["steps"])  # (the governor column only when there is one)
    lines = [f"# Bridge load: {s['profile']} profile, {s['wire']}, {s['target']}"
             + (" through the relay" + (f" ({' '.join(s['relay_args'])})" if s.get("relay_args") else "") if s.get("relay") else ""), "",
             f"Seed {s['seed']}, {s['step_seconds']:g} s a step after {s['warmup']:g} s warm-up; knee: "
             + (f"**{s['knee']['players']} players** ({s['knee']['why']})" if s.get("knee") else "none (every step held)"), "",
             f"Ground: chart_gate {s.get('chart_gate', 'not noted')} (on: only explored ground is sent and generated).", "",
             *([f"RCON before the players: {'; '.join(c for c, _ in s['rcon'])}", ""] if s.get("rcon") else []),
             "| players | joined | UPS med / min | bridge ms/tick | hinfo p50/p99 | open p50/p99 | sub p50/p99 | map p50/p99 "
             "| build p50/p99 | KB/s in a player | pkts/s in | B/s out | waiting max | rate max | dg lost | NACKs | refused | starved |"
             + (" gov p (med / last) |" if has_gov else ""),
             "|" + "---|" * (19 if has_gov else 18)]

    def lp(st, k):
        v = st["latency"].get(k)
        return f"{v['p50']:g} / {v['p99']:g}" if v and v.get("n") else "-"

    for st in s["steps"]:
        srv = st["server"]
        ups = srv.get("ups") or {}
        clients = (srv.get("clients") or {}).values()
        lines.append("| " + " | ".join(str(v) for v in (
            st["players"], st["joined"], f"{ups.get('median', '-')} / {ups.get('min', '-')}", srv.get("bridge_ms", "-"),
            lp(st, "hinfo"), lp(st, "open"), lp(st, "sub"), lp(st, "map"), lp(st, "build"),
            st["traffic"]["per_player"]["kb_in_s"], st["traffic"]["per_player"]["pkts_in_s"], st["traffic"]["per_player"]["b_out_s"],
            max((c["waiting_max"] for c in clients), default="-"),
            max((c["rate_max"] for c in (srv.get("clients") or {}).values()), default="-"),
            st["datagrams"]["lost"], st["reliable"]["nacks"], len(st["refused"]), len(st["starved"])))
            + ((" | " + (f"{srv['gov']['p_median']:g} / {srv['gov']['p_last']}" if srv.get("gov") else "-")) if has_gov else "") + " |")
    lines += ["", "Latency in ms (request to its answer, all players together). UPS from RCON's game.tick"
              " (or the messages' `k` against the mock); bridge ms/tick the sum of /f3d-profile's top-level module averages (poll, bridge, transport, gc, warm; the others run inside them);"
              " waiting = messages queued in the bridge for a client; rate = the bridge's slow-down level (0-3);"
              " dg lost = the bridge's datagrams no player got.", ""]
    for st in s["steps"]:
        srv = st["server"]
        lines.append(f"## {st['players']} players")
        if srv.get("modules_top"):
            lines.append("- bridge modules (ms a tick): " + ", ".join(f"{k} {v:g}" for k, v in srv["modules_top"].items()))
        if srv.get("gov"):
            g = srv["gov"]
            lines.append(f"- governor: pressure {g['p_min']} to {g['p_max']} (median {g['p_median']:g}, last {g['p_last']}); "
                         f"raised {g['raised']} lowered {g['lowered']} so far; lowest reported {g['lowest_min'] if g['lowest_min'] is not None else '-'} UPS")
        gvs = {r["player"]: r["gv_last"] for r in st["per_player"] if r.get("gv_last") is not None}
        if gvs:
            lines.append("- last `gv` a player saw (p, p_max, level, entity, items, updates): "
                         + "; ".join(f"player {k} {v}" for k, v in gvs.items()))
        if srv.get("queues_max"):
            lines.append(f"- work budget {srv.get('budget')} units; queues at most: "
                         + ", ".join(f"{k} {v}" for k, v in srv["queues_max"].items()))
        lines.append("- messages in a second (all players): " + ", ".join(f"{k} {v:g}" for k, v in st["traffic"]["types_in_s"].items()))
        if st["timeouts"]:
            lines.append("- unanswered: " + ", ".join(f"{k} {v}" for k, v in st["timeouts"].items()))
        if st["refused"]:
            lines.append(f"- never welcomed (past the bridge's {BRIDGE_LIMIT}?): players {st['refused']}")
        if st["problems"]:
            lines.append("- problems: " + "; ".join(st["problems"][:3]))
        lines.append("")
    if s.get("rejoin"):
        rj = s["rejoin"]
        lines.append(f"## Rejoin (player {rj['player']})")
        lines.append(f"- welcomed: {rj['welcomed']}; cached {rj['cached_chunks']} chunks; "
                     f"{rj['chunks_same']} same, {rj['chunks_full']} full ({rj['full_pct']}% full reads)"
                     + (f"; sub p99 {rj['sub_p99_ms']} ms" if rj.get("sub_p99_ms") is not None else ""))
        lines.append("")
    return "\n".join(lines)


# ---------------------------------------------------------------- servers

def chart_gate_of(perf_list):
    """on: only explored ground is sent and generated; off: the view distance alone decides. From `/f3d-perf`'s list."""
    found = re.search(r"\bchart_gate (on|off)\b", perf_list)
    return found.group(1) if found else "not known to this bridge"


class MockServer:
    """tools/mock_server.py in a process of its own on a free port."""

    def __init__(self, out, extra_args=()):
        probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        probe.bind(("127.0.0.1", 0))
        self.port = probe.getsockname()[1]
        probe.close()
        self.cmd = [sys.executable, str(ROOT / "tools" / "mock_server.py"), "--port", str(self.port), *extra_args]
        self.out = out
        self.proc = None

    def start(self):
        self.proc = subprocess.Popen(self.cmd, stdout=open(pathlib.Path(self.out) / "mock.out", "w"),
                                     stderr=subprocess.STDOUT, cwd=str(ROOT))
        time.sleep(0.5)
        return ("127.0.0.1", self.port)

    def poll_now(self):
        return None

    def teleport(self, port, at):
        return None

    def stop(self):
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(10)
            except subprocess.TimeoutExpired:
                self.proc.kill()

    def describe(self):
        return "the mock (" + " ".join(self.cmd[1:]) + ")"


class RelayProc:
    """server/relay.py in a process of its own on a free TCP port, in front of the server's bridge port (--relay)."""

    def __init__(self, bridge_port, out, extra_args=()):
        probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        probe.bind(("127.0.0.1", 0))
        self.port = probe.getsockname()[1]
        probe.close()
        self.args = list(extra_args)
        self.cmd = [sys.executable, str(ROOT / "server" / "relay.py"), "--host", "127.0.0.1", "--port", str(self.port),
                    "--bridge-port", str(bridge_port), "--allow", "127.0.0.1", "--max-clients", str(BRIDGE_LIMIT), *self.args]
        self.log = pathlib.Path(out) / "relay.out"
        self.proc = None
        self._fh = None

    def start(self):
        self._fh = open(self.log, "w", encoding="utf-8")
        self.proc = subprocess.Popen(self.cmd, stdout=self._fh, stderr=subprocess.STDOUT, cwd=str(ROOT))
        end = time.monotonic() + 10.0
        while time.monotonic() < end:
            if self.proc.poll() is not None:
                raise RuntimeError(f"the relay stopped at once: see {self.log}")
            try:
                socket.create_connection(("127.0.0.1", self.port), timeout=0.5).close()
                return ("127.0.0.1", self.port)
            except OSError:
                time.sleep(0.1)
        raise RuntimeError(f"the relay didn't listen on {self.port} in 10 s: see {self.log}")

    def link_port(self, sid, timeout=5.0):
        """The UDP port the relay gave this session's link to the bridge (what the bridge calls the client's port),
        from the relay's log line "<name>: Zenith connected (session <sid>), to the bridge from 127.0.0.1:<port>"."""
        pattern = re.compile(r"session %s\), to the bridge from 127\.0\.0\.1:(\d+)" % re.escape(sid))
        end = time.monotonic() + timeout
        while True:
            try:
                m = pattern.search(self.log.read_text(encoding="utf-8", errors="replace"))
            except OSError:
                m = None
            if m:
                return int(m.group(1))
            if time.monotonic() >= end:
                return None
            time.sleep(0.05)

    def stop(self):
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(10)
            except subprocess.TimeoutExpired:
                self.proc.kill()
        if self._fh:
            self._fh.close()

    def describe(self):
        return "server/relay.py (" + " ".join(self.cmd[2:]) + ")"


class FactorioServer:
    """A headless Factorio 2.1 with the bridge: started here on a copy of the save, or one already running."""

    def __init__(self, args, out):
        self.args = args
        self.out = pathlib.Path(out)
        self.own = args.port is None
        self.udp, self.game_port, self.rcon_port = (args.ports if self.own else (args.port, None, args.rcon_port))
        self.proc = None
        self.lock = None
        self.save_copy = None
        self.password = args.rcon_password
        self.polls = []  # (wall, tick)
        self.statuses = []  # (wall, parsed)
        self._stop = threading.Event()
        self._thread = None
        self.profiled = False
        self.rcon_said = []  # (--rcon: each command and the start of its reply)

    def command(self):
        save = self.save_copy or self.args.save
        if os.name == "nt":
            cmd = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(ROOT / "server" / "run-server.ps1"),
                   "-Save", str(save), "-UdpPort", str(self.udp), "-GamePort", str(self.game_port), "-RconPort", str(self.rcon_port)]
            if self.args.factorio:
                cmd += ["-Factorio", self.args.factorio]
            return cmd, {}
        env = {"F3D_UDP_PORT": str(self.udp), "F3D_GAME_PORT": str(self.game_port), "F3D_RCON_PORT": str(self.rcon_port)}
        if self.args.factorio:
            env["FACTORIO"] = self.args.factorio
        return ["bash", str(ROOT / "server" / "run-headless.sh"), str(save)], env

    def rc(self, cmd, timeout=10.0):
        return rcon.run(cmd, port=self.rcon_port, password=self._password(), timeout=timeout)

    def _password(self):
        if self.password is None:
            self.password = (ROOT / "server" / "data" / "rcon-password.txt").read_text().strip()
        return self.password

    def start(self):
        if self.own:
            import belt_view_check  # the live runs' lock (and the process list, to stop a server that won't quit)
            lock = self.args.lock
            self.lock = belt_view_check.Lock(lock, f"bridge_load {self.out.name}").acquire() if lock else None
            self.save_copy = self.out / ("save-" + pathlib.Path(self.args.save).name)
            shutil.copy2(self.args.save, self.save_copy)
            cmd, env = self.command()
            self.proc = subprocess.Popen(cmd, cwd=str(ROOT), env={**os.environ, **env},
                                         stdout=open(self.out / "server.out", "w"), stderr=subprocess.STDOUT,
                                         creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        deadline = time.time() + (300 if self.own else 15)
        while True:
            self.note_server()
            try:
                if self.rc("/sc rcon.print(game.tick)", 5).strip():
                    break
            except (OSError, ValueError):
                pass
            if time.time() > deadline:
                raise SystemExit(f"no RCON answer on port {self.rcon_port}: is the server up? (see {self.out / 'server.out'})")
            if self.proc is not None and self.proc.poll() not in (None, 0):
                raise SystemExit(f"the server stopped: see {self.out / 'server.out'}")
            time.sleep(1)
        self.rc("/sc rcon.print(game.tick)")  # (the first /sc only warns about achievements)
        if self.args.mod_profile:
            reply = self.rc("/f3d-profile")
            if "profiling off" in reply:
                reply = self.rc("/f3d-profile")
            self.profiled = "profiling on" in reply
        if self.own:
            # A copy of the save, so it may be set for good (the `launch` form is put back when a Zenith joins).
            self.rc("/f3d-perf chart_gate " + self.args.chart_gate)
        self.chart_gate = chart_gate_of(self.rc("/f3d-perf"))
        print(f"chart_gate {self.chart_gate}" + ("" if self.own else " (as the running server has it)"), flush=True)
        for cmd in self.args.rcon:
            # (--rcon: the switches for an A/B inside one build, e.g. "/f3d-perf ins_per_client off".)
            reply = self.rc(cmd)
            self.rcon_said.append([cmd, reply.strip()[:400]])
            print(f"rcon {cmd}: {reply.strip()[:200]}", flush=True)
        self.chart_gate = chart_gate_of(self.rc("/f3d-perf")) if self.args.rcon else self.chart_gate  # (one of them may set it)
        self._thread = threading.Thread(target=self._poll, daemon=True)
        self._thread.start()
        return ("127.0.0.1", self.udp)

    def server_note(self):
        return own_server.note_path(ROOT / "server" / "data")

    def note_server(self):
        """Windows: notes the factorio.exe that the launch script this tool started has started."""
        if self.own and self.proc is not None and os.name == "nt":
            own_server.record_children(self.server_note(), self.proc.pid)

    def _poll(self):
        n = 0
        while not self._stop.wait(self.args.poll_seconds):
            try:
                t = self.rc("/sc rcon.print(game.tick)", 5).strip().splitlines()
                if t and t[-1].strip().isdigit():
                    self.polls.append((time.perf_counter(), int(t[-1].strip())))
                if n % 3 == 0:
                    self.statuses.append((time.perf_counter(), parse_status(self.rc("/f3d-status", 5))))
            except (OSError, ValueError):
                pass
            n += 1

    def window(self, t0, t1):
        return ([p for p in self.polls if t0 <= p[0] <= t1], [s for w, s in self.statuses if t0 <= w <= t1])

    def teleport(self, port, at):
        lua = ("/c __factorio-3d-bridge__ local st = storage.f3d_extra and storage.f3d_extra[{p}] "
               "if not st and storage.f3d.client and storage.f3d.client.port == {p} then st = storage.f3d end "
               "local c = st and st.puppet "
               "if c and c.valid then local to = c.surface.find_non_colliding_position(c.name, {{{x}, {y}}}, 40, 0.5) "
               "if to then c.teleport(to) end rcon.print(c.position.x .. ',' .. c.position.y) else rcon.print('none') end"
               ).format(p=int(port), x=round(at[0], 1), y=round(at[1], 1))
        try:
            return self.rc(lua, 10).strip().splitlines()[-1]
        except (OSError, ValueError, IndexError):
            return None

    def stop(self):
        self._stop.set()
        if self._thread:
            self._thread.join(self.args.poll_seconds * 3)
        if self.profiled and not self.own:
            try:
                self.rc("/f3d-profile")  # (back off on a server that was running before)
            except (OSError, ValueError):
                pass
        if self.own:
            # Only a server this tool started (tools/own_server.py on Windows): nothing is sent to any other.
            if os.name != "nt" or own_server.pids(self.server_note()):
                try:
                    self.rc("/quit", 5)
                except (OSError, ValueError):
                    pass
            if os.name == "nt":
                own_server.wait_gone(self.server_note(), 60)
                own_server.stop(self.server_note())
            else:
                deadline = time.time() + 60
                while time.time() < deadline and self.proc.poll() is None:
                    time.sleep(1)
                if self.proc.poll() is None:
                    self.proc.kill()
            if self.lock:
                self.lock.release()

    def describe(self):
        if self.own:
            return f"a headless server of its own on {pathlib.Path(self.args.save).name}, UDP {self.udp}, RCON {self.rcon_port}"
        return f"a running server, UDP {self.udp}, RCON {self.rcon_port}"


# ---------------------------------------------------------------- the run

def default_save():
    import test_profile
    for base in (ROOT, test_profile.main_checkout(ROOT)):
        p = base / "server" / "saves" / "Zenith Test.zip"
        if p.is_file():
            return str(p)
    return None


def parse_args(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0], formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--players", type=ramp, default=[1, 2, 4, 8], help="the ramp, players at each step (default 1,2,4,8)")
    ap.add_argument("--profile", default="average", help="player profile: a name in tools/bench/player_profiles or a path")
    ap.add_argument("--step-seconds", type=float, default=60.0, help="measured seconds a step (default 60)")
    ap.add_argument("--warmup", type=float, default=15.0, help="seconds after a step's last join before measuring (default 15)")
    ap.add_argument("--join-gap", type=float, default=2.0, help="seconds between two players joining (default 2)")
    ap.add_argument("--join-timeout", type=float, default=20.0, help="a player not welcomed by then counts as refused")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--spread", type=float, default=96.0, help="tiles round the first character the others start at "
                    "(teleported by RCON; 0 = all at the spawn)")
    # Binary frames by default: the wire the shipped client uses, so the numbers are what players get.
    ap.add_argument("--binary", action="store_true", default=True, help="binary frames (hello bin), as the shipped "
                    "client: the default")
    ap.add_argument("--json", dest="binary", action="store_false", help="JSON text, the old wire (the default before; "
                    "for comparing with older runs)")
    ap.add_argument("--mock", action="store_true", help="against tools/mock_server.py (no Factorio; for smoke tests)")
    ap.add_argument("--mock-arg", action="append", default=[], help="an argument for the mock (repeatable, e.g. --mock-arg=--busy)")
    ap.add_argument("--port", type=int, help="attach to a running server's bridge UDP port instead of starting one")
    ap.add_argument("--rcon-port", type=int, default=34198, help="with --port: its RCON port")
    ap.add_argument("--rcon-password", help="with --port: its RCON password (default server/data/rcon-password.txt)")
    ap.add_argument("--ports", type=lambda s: tuple(int(v) for v in s.split(",")), default=DEFAULT_PORTS,
                    help="own server's UDP,game,RCON ports (default 36500,36501,36502)")
    ap.add_argument("--chart-gate", choices=("off", "on"), default="off", help="own server: off (default) sends all ground in view, explored or "
                    "not, so that every run has the same work; on: as players have it. The result says which")
    ap.add_argument("--save", help="own server's save (copied into the run folder; default server/saves/Zenith Test.zip)")
    ap.add_argument("--factorio", help="the Factorio binary (default: run-server.ps1's search, or FACTORIO / "
                    "server/factorio on Linux)")
    ap.add_argument("--lock", default=None, help="lock file held while the own server runs (default "
                    "art-src/bench/bridge-load/server.lock in the main checkout; \"\" for none)")
    ap.add_argument("--bfar", type=lambda s: [int(v) for v in s.split(",")], default=None,
                    help="n,r,m: each player sends `bfar` once ready, as a real client (e.g. 64,144,6000: Belt item "
                    "distance 64, far icons 144, 6000 items); none by default (the bridge's 24-tile detail radius)")
    ap.add_argument("--report-ups", action="store_true", help="act as a client of the bridge governor: each player "
                    "measures the game's UPS as the real client does and sends `ups` once a second once ready; the "
                    "governor's /f3d-status line is recorded per step (needs long steps, e.g. --step-seconds 180)")
    ap.add_argument("--report-hold", type=int, choices=(0, 1), default=1, help="with --report-ups: `h` in the report "
                    "(1 = the player's Hold 60 UPS is on, the default; 0 = off, a reading the bridge never acts on)")
    ap.add_argument("--home", type=lambda v: tuple(float(x) for x in v.split(",")), default=None,
                    help="X,Y: where the first player is moved once joined; the others start round it")
    ap.add_argument("--roam", type=float, default=None, help="the profile's roam_tiles (how far a player strays)")
    ap.add_argument("--hello-extra", default="", help="JSON object: keys added to every player's hello")
    ap.add_argument("--step-begin", action="append", default=[], help="an RCON command as a step's measured time starts (repeatable)")
    ap.add_argument("--step-end", action="append", default=[], help="an RCON command as it ends; the reply is kept in the step (repeatable)")
    ap.add_argument("--rcon", action="append", default=[], help="an RCON command sent once the server is up, before "
                    "anyone joins (repeatable; e.g. --rcon \"/f3d-perf ins_per_client off\")")
    ap.add_argument("--no-mod-profile", dest="mod_profile", action="store_false",
                    help="don't turn /f3d-profile on (no per-module times)")
    ap.add_argument("--poll-seconds", type=float, default=2.0, help="RCON tick poll interval (status every third)")
    ap.add_argument("--ups-floor", type=float, default=59.0, help="the knee: UPS median under this")
    ap.add_argument("--p99-ms", type=float, default=500.0, help="the knee: a request's p99 latency over this (ms)")
    ap.add_argument("--out", help="run folder (default art-src/bench/bridge-load/<time> in the main checkout)")
    ap.add_argument("--check", action="store_true", help="check every message both ways with tools/protocol.py")
    ap.add_argument("--relay", action="store_true", help="start server/relay.py in front of the server's bridge port and "
                    "have every player connect to it over TCP, as a Zenith on another PC does (<out>/relay.out is its log)")
    ap.add_argument("--relay-arg", action="append", default=[], metavar="ARG",
                    help="an argument for the relay (repeatable; write it with an equals sign, --relay-arg=--no-mux)")
    ap.add_argument("--rejoin", action="store_true",
                    help="remember chunk revisions (rs, rv, n), send sub.h for cached chunks, and run a final rejoin "
                         "check where the newest player disconnects and reconnects with its remembered chunks")
    ap.add_argument("--dry-run", action="store_true", help="print the plan and commands, run nothing")
    import test_telemetry
    test_telemetry.add_turn_arguments(ap)
    a = ap.parse_args(argv)
    if a.port is not None and a.mock:
        ap.error("--port and --mock are two different servers: pick one")
    if len(a.ports) != 3:
        ap.error("--ports is UDP,game,RCON")
    if a.relay_arg and not a.relay:
        ap.error("--relay-arg goes with --relay")
    try:
        a.profile_data = load_profile(a.profile)
        if a.bfar:
            a.profile_data["bfar"] = (a.bfar + [24, 160, 6000][len(a.bfar):])[:3]
        if a.roam is not None:
            a.profile_data["roam_tiles"] = a.roam
        if a.hello_extra:
            extra = json.loads(a.hello_extra)
            if not isinstance(extra, dict):
                raise ValueError("--hello-extra is a JSON object")
            a.profile_data["hello"] = {**a.profile_data["hello"], **extra}
    except ValueError as e:
        ap.error(str(e))
    if not a.mock and a.port is None:
        a.save = a.save or default_save()
        if not a.save or not pathlib.Path(a.save).is_file():
            ap.error("no save: --save <file.zip> (server/saves/Zenith Test.zip isn't there)")
    import test_profile
    base = test_profile.main_checkout(ROOT) / "art-src" / "bench" / "bridge-load"
    if a.lock is None:
        a.lock = str(base / "server.lock")
    if not a.out:
        a.out = str(base / (time.strftime("%Y%m%d-%H%M%S") + f"-{a.profile_data['name']}-{'binary' if a.binary else 'json'}"))
    return a


def plan_text(a, server):
    p = a.profile_data
    lines = [f"Bridge load: profile {p['name']}, {'binary frames' if a.binary else 'JSON'}, seed {a.seed}",
             f"  server: {server.describe()}"]
    if isinstance(server, FactorioServer) and server.own:
        cmd, env = server.command()
        lines.append("  starts: " + " ".join(f"{k}={v}" for k, v in env.items()) + (" " if env else "") + " ".join(
            f'"{c}"' if " " in c else c for c in cmd))
        lines.append(f"  lock:   {a.lock or '(none)'}")
    if a.relay:
        lines.append("  relay:  server/relay.py on a free TCP port, every player over TCP" + (
            " (" + " ".join(a.relay_arg) + ")" if a.relay_arg else ""))
    if a.rejoin:
        lines.append("  rejoin: send sub.h from remembered chunk revisions and rejoin the newest player after the last step")
    lines.append(f"  out:    {a.out}")
    t = 0.0
    prev = 0
    for n in a.players:
        joins = (n - prev) * a.join_gap
        lines.append(f"  step {n} players: +{n - prev} joining {a.join_gap:g} s apart, {a.warmup:g} s warm-up, "
                     f"{a.step_seconds:g} s measured" + (f"  (past the bridge's {BRIDGE_LIMIT}: expect refusals)" if n > BRIDGE_LIMIT else ""))
        t += joins + a.warmup + a.step_seconds
        prev = n
    lines.append(f"  about {t / 60:.1f} minutes of players, plus the server's start")
    seg = segments(p, player_rng(a.seed, 0), 60)
    lines.append("  player 0's first minute: " + ", ".join(f"{s[2]} {s[1]:.0f}s" for s in seg))
    return "\n".join(lines)


def run(a):
    out = pathlib.Path(a.out)
    server = MockServer(out, a.mock_arg) if a.mock else FactorioServer(a, out)
    if a.dry_run:
        print(plan_text(a, server))
        return None
    out.mkdir(parents=True, exist_ok=True)
    print(plan_text(a, server), flush=True)
    addr = server.start()
    relay = None
    players = []
    steps = []
    spots = None
    rejoin_report = None
    try:
        if a.relay:
            relay = RelayProc(addr[1], out, a.relay_arg)
            print("  " + relay.describe(), flush=True)
            addr = relay.start()
        def pump(seconds, until=None):
            end = time.perf_counter() + seconds
            while True:
                now = time.perf_counter()
                if now >= end or (until and until()):
                    return
                for p in players:
                    p.poll(now)
                    p.act(now)
                time.sleep(0.004)

        for n in a.players:
            while len(players) < n:
                p = Player(len(players), addr, a.profile_data, a.seed, binary=a.binary, check=a.check,
                           report_ups=a.report_ups, report_hold=a.report_hold, relay=a.relay, send_have=a.rejoin)
                players.append(p)
                pump(0.05)
                pump(a.join_timeout, until=lambda: p.welcomed is not None)
                if relay is not None and p.welcomed is not None:
                    p.port = relay.link_port(p.sid) or p.port  # what the bridge calls this player's port
                if p.welcomed is None:
                    p.refused = True
                    print(f"  player {p.i} not welcomed in {a.join_timeout:g} s (refused?)", flush=True)
                else:
                    if spots is None:
                        spots = home_spots(a.seed, max(a.players), a.spread, a.home or p.pos)
                    p.home = spots[p.i]
                    if (p.i > 0 and a.spread > 0) or (p.i == 0 and a.home):
                        server.teleport(p.port, p.home)
                    print(f"  player {p.i} joined (port {p.port}) in {(p.welcomed - p.started) * 1000:.0f} ms", flush=True)
                pump(a.join_gap)
            pump(a.warmup)
            said = {"begin": [], "end": []}

            def say(which, cmds):
                # (RCON from the pump's thread: a command's round trip is a few ms, the players wait that long.)
                for c in cmds:
                    try:
                        said[which].append([c, server.rc(c, 30).strip()])
                    except (OSError, ValueError, AttributeError) as e:
                        said[which].append([c, "failed: %s" % e])

            say("begin", a.step_begin)
            t0 = time.perf_counter()
            for p in players:
                p.stats = Stats(t0)
            pump(a.step_seconds)
            t1 = time.perf_counter()
            say("end", a.step_end)
            reports = [p.report(t1) for p in players]
            latencies = {k: [v for p in players for v in p.stats.lat[k]] for k in LATENCY_KINDS}
            dg = [v for p in players for v in p.stats.dg]
            if isinstance(server, FactorioServer):
                polls, statuses = server.window(t0, t1)
                srv = server_step(polls, statuses)
            else:
                srv = {}
            st = step_summary(n, reports, latencies, dg, srv, t1 - t0)
            if a.step_begin or a.step_end:
                st["rcon_begin"] = said["begin"]
                st["rcon_end"] = said["end"]
            steps.append(st)
            ups = (st["server"].get("ups") or {}).get("median")
            print(f"  step {n}: {st['joined']} joined, UPS {ups}, hinfo p99 {st['latency'].get('hinfo', {}).get('p99')}, "
                  f"sub p99 {st['latency'].get('sub', {}).get('p99')} ms, {st['traffic']['per_player']['kb_in_s']} KB/s a player",
                  flush=True)
        if a.rejoin and players:
            old = players.pop()
            saved_cache = dict(old.chunk_cache)
            old.bye(time.perf_counter())
            pump(0.5)
            old.close()
            rp = Player(old.i, addr, a.profile_data, a.seed, binary=a.binary, check=a.check,
                        report_ups=a.report_ups, report_hold=a.report_hold, relay=a.relay,
                        send_have=True, chunk_cache=saved_cache)
            rp.home = old.home
            players.append(rp)
            pump(0.05)
            pump(a.join_timeout, until=lambda: rp.welcomed is not None)
            if relay is not None and rp.welcomed is not None:
                rp.port = relay.link_port(rp.sid) or rp.port
            if rp.welcomed is not None:
                pump(max(a.warmup, 5.0), until=lambda: rp.ready is not None and bool(rp.subs) and not rp.sub_wait)
            total_chunks = rp.stats.chunks_full + rp.stats.chunks_same
            full_pct = round(100.0 * rp.stats.chunks_full / max(1, total_chunks), 1)
            rejoin_report = {
                "player": rp.i,
                "welcomed": rp.welcomed is not None,
                "cached_chunks": len(saved_cache),
                "chunks_full": rp.stats.chunks_full,
                "chunks_same": rp.stats.chunks_same,
                "full_pct": full_pct,
                "sub_p99_ms": (lat_stats(rp.stats.lat["sub"]) or {}).get("p99"),
                "problems": rp.stats.problems[:5],
            }
            print(f"  rejoin player {rp.i}: {rp.stats.chunks_same} same, {rp.stats.chunks_full} full "
                  f"({full_pct}% full reads; {len(saved_cache)} cached)", flush=True)
    finally:
        now = time.perf_counter()
        for p in players:
            p.bye(now)
        time.sleep(0.2)
        for p in players:
            p.close()
        if relay is not None:
            relay.stop()
        server.stop()
    summary = {"profile": a.profile_data["name"], "wire": "binary" if a.binary else "JSON", "seed": a.seed,
               "target": "mock" if a.mock else ("attached" if a.port else "own server"),
               "step_seconds": a.step_seconds, "warmup": a.warmup, "ups_floor": a.ups_floor, "p99_ms": a.p99_ms,
               "relay": a.relay, "relay_args": a.relay_arg, "rejoin": rejoin_report,
               "bridge_limit": BRIDGE_LIMIT, "bfar": a.bfar, "report_ups": a.report_ups, "chart_gate": getattr(server, "chart_gate", "no bridge"), "rcon": getattr(server, "rcon_said", []), "steps": steps,
               "knee": find_knee(steps, a.ups_floor, a.p99_ms)}
    (out / "summary.json").write_text(json.dumps(summary, indent=1))
    (out / "summary.md").write_text(markdown(summary), encoding="utf-8")
    print(f"knee: {summary['knee'] or 'none'}; chart_gate {summary['chart_gate']}; results in {out}", flush=True)
    return summary


def main(argv=None):
    import test_telemetry
    a = parse_args(argv)
    if not a.dry_run:
        test_telemetry.refuse_if_locked()
        test_telemetry.perf_turn("Multiplayer bridge load", "bridge_load", now=a.now, turn_wait=a.turn_wait)
    run(a)
    return 0


if __name__ == "__main__":
    import test_telemetry
    raise SystemExit(test_telemetry.run_main(main))
