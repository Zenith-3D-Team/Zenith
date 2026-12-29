#!/usr/bin/env python3
"""Did this belt or bridge change break or slow something? One command, one to two minutes, no window, no Factorio:

    python tools/quick_belts.py [--tree <worktree>]     exit 0 no worse than main, 1 worse (the first case that is), 2 could not tell
    python tools/quick_belts.py --prove                 puts a fault in for each thing it checks and must be red on every one
    python tools/quick_belts.py --set-base              after a merge into main: main's numbers, kept in quick_belts.json
    python tools/quick_belts.py client ...              what players see: the whole client, judged as the strict test in a window does
                                                        (quick_belts_client.py; about a minute; `client compare A B` for two checkouts or switch sets)

Two kinds of cases, from recordings of real games (art-src/belt-fixtures: every item on every belt, tick by tick):
  bridge   the tree's mod is played over the recorded belts (lupa, tools/quick_belt_bridge.py), what it sends goes into the tree's
           belt simulation, and that is compared with the game's own items. It also gives each tick's cost.
  client   what a real bridge sent then goes into the tree's belt simulation, the same way compared.

It says "worse than main", not "good": belts are judged by tools/belt_truth.py against real Factorio in a window. Not in here: the
hands' forecasts (`hsw`: the simulation never gets them here, while they made the widest gaps players saw; each case that has any says
BLIND), the client's frames and clock (`client` has all of these), the drawing (GPU), Factorio's own cost of the calls the mod makes (a fake game answers them), inserters, drills and splitters'
settings in the bridge cases other than "hands and priorities" (tools/belt_works_track.py's recording, the only one that holds them). A call the fake game lacks ends the play: nothing is switched off quietly.
Cost is counted in thousand Lua instructions a tick, the same in every run beside whatever else runs on the PC, and besides timed in turns with
main's mod, each tick's shortest of its four to twelve plays, so that the garbage collector's long steps show. Judged: mean, p99, worst tick, slow ticks."""
import argparse
import concurrent.futures
import io
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import check  # noqa: E402

BASE = ROOT / "tools" / "quick_belts.json"
NOWIN = getattr(subprocess, "CREATE_NO_WINDOW", 0) | getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0)
JOIN = 30  # the first ticks: the client joins, everything is read at once
# name, kind, fixture, station, first tick (or several), ticks, options; the ones that have failed for players first
STARTS = tuple(range(0, 901, 50))  # (more than one first tick: each played by itself, holes and costs added up, the widest and the longest hole kept)
CASES = [
    ("steel at rate level 3", "bridge", "st250213-l3k0", "save", 200, 420, ["--rate", "3"]),
    ("steel, bus", "bridge", "st250213-l3k0", "save", 200, 420, []),
    ("steel, bus, recorded", "client", "st250211-l3k128", "save", 0, 360, []),
    ("walking, recorded", "client", "bus-walk", "save", 0, 200, []),
    ("backed-up splitters", "bridge", "bus-splitters", "save", 200, 300, []),
    ("side-loads", "bridge", "track", "S", 60, 300, []),
    ("undergrounds", "bridge", "track", "U", 60, 300, []),
    ("lines", "bridge", "track", "L", 60, 300, []),
    ("mixed", "bridge", "track", "M", 60, 300, []),
    ("drills", "bridge", "track", "D", 60, 300, []),
    ("hands and priorities", "bridge", "works", "K", 60, 600, []),
    ("hands and priorities at rate level 3", "bridge", "works", "K", STARTS, 600, ["--rate", "3"]),
    ("hands and priorities, recorded", "client", "works", "K", 0, 600, []),
]
TIMED = "steel, bus"  # the case also timed in turns with main's mod


class Bad(Exception):
    """a case that could not be judged"""


def fixtures():
    for r in (os.environ.get("F3D_FIXTURES"), ROOT / "art-src" / "belt-fixtures", main_checkout() / "art-src" / "belt-fixtures"):
        if r and pathlib.Path(r).is_dir():
            return pathlib.Path(r)
    raise Bad("no recordings (art-src/belt-fixtures, or $F3D_FIXTURES)")


def main_checkout():
    r = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--path-format=absolute", "--git-common-dir"], capture_output=True, text=True, creationflags=NOWIN)
    return pathlib.Path(r.stdout.strip()).parent


def pct(v, p):
    v = sorted(v)
    return v[min(len(v) - 1, int(p * len(v)))]


def cost_of(each, median=None):
    v = each[JOIN:]
    m = median or pct(v, 0.5)
    return {"mean": round(sum(v) / len(v), 2), "p99": round(pct(v, 0.99), 2), "worst": round(max(v), 2), "slow": sum(x > 3 * m for x in v),
            "median": round(pct(v, 0.5), 2)}


class Runner:
    def __init__(self, a, out):
        self.a, self.out, self.procs, self.lock, self.stop = a, out, set(), threading.Lock(), False
        self.fx = fixtures()
        self.mod = pathlib.Path(a.mod or pathlib.Path(a.tree) / "mod" / "factorio-3d-bridge").resolve()
        self.client = (pathlib.Path(a.tree) / "client").resolve()
        self.godot = check.godot_path()

    def run(self, cmd, log, limit):
        with self.lock:
            if self.stop:
                raise Bad("stopped")
            with open(log, "w", encoding="utf-8") as f:
                p = subprocess.Popen([str(c) for c in cmd], stdin=subprocess.DEVNULL, stdout=f, stderr=subprocess.STDOUT, creationflags=NOWIN)
            self.procs.add(p)
        try:
            rc = p.wait(limit)
        except subprocess.TimeoutExpired:
            p.kill()
            raise Bad("no end within %d s: %s" % (limit, log))
        finally:
            with self.lock:
                self.procs.discard(p)
        if self.stop:
            raise Bad("stopped")
        return rc, pathlib.Path(log).read_text(encoding="utf-8", errors="replace")

    def end(self):
        with self.lock:
            self.stop = True
            for p in self.procs:
                p.kill()

    def play(self, case, mod, out, plays):
        name, _, fx, st, skip, ticks, opts = case
        rc, text = self.run([sys.executable, ROOT / "tools" / "quick_belt_bridge.py", self.fx / fx, st, skip, ticks, mod, out, plays, *opts],
                            str(out) + ".txt", 120)
        if rc:
            last = [x for x in text.splitlines() if x.strip()][-1:] or ["exit %d" % rc]
            return None, "the mod failed: " + last[0][:300]
        return json.loads((out / "play.json").read_text(encoding="utf-8")), ""

    def score(self, folder, station, out, cut=0):
        """the tree's belt simulation fed with a stream and compared with the game (client/tests/belt_quick_test.gd)"""
        if not self.godot:
            raise Bad("no Godot 4.8")
        if not (self.client / ".godot" / "global_script_class_cache.cfg").exists():
            raise Bad("%s was never imported: godot --headless --audio-driver Dummy --log-file <file> --path %s --import" % (self.client, self.client))
        cmd = [self.godot, "--headless", "--audio-driver", "Dummy", "--log-file", str(out) + ".godot.log", "--path", self.client,
               "-s", ROOT / "client" / "tests" / "belt_quick_test.gd", "--", folder, "--stations=" + station]
        rc, text = self.run(cmd + (["--max-ticks=%d" % cut] if cut else []) + ["--flag=" + f for f in self.a.flag], str(out) + ".client.txt", 120)
        m = re.search(r"^QUICK (\{.*\})", text, re.M)
        if not m or "SCRIPT ERROR" in text:
            err = [x for x in text.splitlines() if "ERROR" in x or "SKIP" in x][:1] or ["exit %d, %s.client.txt" % (rc, out)]
            return None, "the client failed: " + err[0][:300]
        q = json.loads(m[1])
        q["wrong_kind"], q["kinds"] = wrong_kinds(q["kinds"])
        return q, ""

    def starts(self, case):
        """the case from each of its first ticks: one start alone says little where a hole more or less hangs on when the belts are read"""
        with concurrent.futures.ThreadPoolExecutor(max(1, self.a.jobs // 2)) as ex:
            parts = list(ex.map(lambda s: self.case((*case[:4], s, *case[5:]), "-%d" % s), case[4]))
        got = parts[0]
        for g in [p for p in parts if p.get("error")]:
            return g
        for g in parts[1:]:
            for k, v in g["belts"].items():
                if isinstance(v, (int, float)):
                    got["belts"][k] = max(got["belts"].get(k, 0), v) if k in ("widest", "longest") else got["belts"].get(k, 0) + v
            got["each"] += g["each"][JOIN:]
            got["bytes"] += g["bytes"]
        got["cost"] = cost_of(got["each"])
        return got

    def case(self, case, part=""):
        name, kind, fx, st, skip, ticks, opts = case
        if isinstance(skip, tuple):
            return self.starts(case)
        if not (self.fx / fx / "stream.bin").exists():
            raise Bad("no recording %s" % fx)
        out = self.out / (re.sub(r"\W+", "-", name) + part)
        got, t0 = {}, time.time()
        if kind == "bridge":
            d, why = self.play(case, self.mod, out, 1)
            if why:
                return {"error": why}
            got = {"cost": cost_of(d["ki"]), "bytes": d["bytes"], "each": d["ki"]}
            folder, cut = out / "fixture", 0
        else:
            folder, cut = self.fx / fx, ticks
        q, why = self.score(folder, st, out, cut)
        got.update({"error": why} if why else {"belts": q}, s=round(time.time() - t0, 1))
        return got

    def timed(self, base_mod):
        """each tick's shortest time of four plays or more, the tree's mod and main's in turns"""
        case = next(c for c in CASES if c[0] == TIMED)
        ms = [[], []]
        for i in range(3):  # (worse: looked at again, twice at most, all plays together; another program's burst goes away, a fault stays)
            d, why = self.play(case, "%s;%s" % (self.mod, base_mod), self.out / ("timed-%d" % i), 4)
            if why:
                return {"error": why}
            ms = [x + y for x, y in zip(ms, d["ms"])]
            low = [[min(x) for x in zip(*v)] for v in ms]
            b = cost_of(low[1])
            got = {"ms": cost_of(low[0], b["median"]), "ms_base": b}
            if not worse(got, None):
                break
        return got


def wrong_kinds(pairs):
    """Of the items the engine and the game both have (by id): how many are of a kind that isn't the one the engine shows that kind of the
    game's as, or that it shows another kind of the game's as too."""
    seen, all_ = {}, 0
    for pair, n in pairs.items():
        game, ours = pair.split(":")
        seen.setdefault(game, {})[ours] = n
        all_ += n
    taken, right = {}, 0
    for by in sorted(seen.values(), key=lambda x: -max(x.values())):
        ours = max(by, key=by.get)
        if ours not in taken:
            taken[ours] = 1
            right += by[ours]
    return all_ - right, all_


def worse(got, base):
    """what is worse than main's numbers, in words"""
    bad = []

    def over(what, v, b, share, least, unit=""):
        if v > b * (1 + share) + least:
            bad.append("%s %s%s, main %s%s" % (what, v, unit, b, unit))
    if got.get("error"):
        return [got["error"]]
    if "ms" in got:
        m, b = got["ms"], got["ms_base"]
        over("mean", m["mean"], b["mean"], 0.08, 0.05, " ms")
        over("p99", m["p99"], b["p99"], 0.15, 0.2, " ms")
        over("worst tick", m["worst"], b["worst"], 0.35, 1.0, " ms")
        over("ticks over 3 times main's middle tick:", m["slow"], b["slow"], 0.15, 2)
        return bad
    q, b = got["belts"], base["belts"]
    if q["ticks"] == 0 or q["items"] == 0:
        return ["nothing was compared"]
    if q["ticks"] < b["ticks"] or q["items"] < b["items"] * 0.97 or q["lanes_v2"] < b["lanes_v2"] * 0.97:
        bad.append("less compared: %d items on %d lanes, main %d on %d" % (q["items"], q["lanes_v2"], b["items"], b["lanes_v2"]))
    if q["kinds"] < b.get("kinds", 0) * 0.9:
        bad.append("less compared: the kinds of %d items, main %d" % (q["kinds"], b["kinds"]))
    over("items of the wrong kind", q["wrong_kind"], b.get("wrong_kind", 0), 0.0, 0)
    if q["breaks"]:
        bad.append("%d ledger breaks" % q["breaks"])
    over("missing items", q["missing"], b["missing"], 0.01, 5)
    over("holes", q["holes"], b["holes"], 0.02, 2)
    over("widest hole", q["widest"], b["widest"], 0.0, 0, " items")
    over("longest", q["longest"], b["longest"], 0.05, 4, " ticks")
    over("extra items", q["extra"], b["extra"], 0.01, 5)
    if "cost" in got:
        c, d = got["cost"], base["cost"]
        slow = sum(x > 3 * d["median"] for x in got["each"][JOIN:])
        over("cost, mean", c["mean"], d["mean"], 0.02, 0.2, " k instructions a tick")
        over("cost, p99", c["p99"], d["p99"], 0.05, 1, " k instructions")
        over("cost, worst tick", c["worst"], d["worst"], 0.05, 2, " k instructions")
        over("cost, ticks over 3 times main's middle tick:", slow, d["slow"], 0.15, 3)
        over("sent", got["bytes"], base["bytes"], 0.03, 200, " bytes")
    return bad


def said(got, base=None):
    if "ms" in got:
        return "%(mean).2f ms a tick, p99 %(p99).2f, worst %(worst).1f, slow ticks %(slow)d" % got["ms"] + " (main %(mean).2f, %(p99).2f, %(worst).1f, %(slow)d)" % got["ms_base"]
    q = got["belts"]
    s = "missing %.2f %% of %d items, %d holes, widest %d, longest %d ticks" % (100.0 * q["missing"] / max(1, q["items"]), q["items"], q["holes"], q["widest"], q["longest"])
    if base:
        s += " (main %.2f %%, %d, %d, %d)" % (100.0 * base["belts"]["missing"] / max(1, base["belts"]["items"]), base["belts"]["holes"], base["belts"]["widest"], base["belts"]["longest"])
    if q.get("hsw_left_out"):
        s += "; BLIND to the %d hand forecasts sent (hsw): `client` shows those" % q["hsw_left_out"]
    s += ("; %(mean).0f k instructions a tick, p99 %(p99).0f, worst %(worst).0f" % got["cost"] if "cost" in got else "")
    return s + (" (main %(mean).0f, %(p99).0f, %(worst).0f)" % base["cost"] if base and "cost" in got else "")


def set_base(a):
    """four runs of the tree as it is; the highest of each number (Lua walks its tables in another order each run: p99 moves by some %)"""
    kept, only = {}, {x.strip() for x in a.only.split(";")} if a.only else {c[0] for c in CASES}
    for _ in range(4):
        code, first, got, _s = go(a, only, quiet=True)
        if code or len(got) < len(only):
            print("quick_belts: nothing kept: %s" % first)
            return 2
        for c in [c for c in CASES if c[0] in only]:
            g = {k: v for k, v in got[c[0]].items() if k in ("cost", "bytes", "belts")}
            old = kept.setdefault(c[0], g)
            for part in ("cost", "belts"):
                for k, v in g.get(part, {}).items():
                    if k in ("ticks", "items", "lanes_v2", "kinds"):
                        old[part][k] = min(old[part][k], v)
                    elif not isinstance(v, str):
                        old[part][k] = max(old[part].get(k, v), v)
    rev = subprocess.run(["git", "-C", str(a.tree), "rev-parse", "--short", "HEAD"], capture_output=True, text=True, creationflags=NOWIN).stdout.strip()
    if a.only:
        old = json.loads(BASE.read_text(encoding="utf-8"))["cases"]
        kept = {c[0]: kept.get(c[0], old.get(c[0])) for c in CASES}
    BASE.write_text(json.dumps({"of": rev, "cases": kept}, indent=1) + "\n", encoding="utf-8", newline="\n")
    print("quick_belts: the numbers of %s kept" % rev)
    return 0


def base_mod(rev, to):
    r = subprocess.run(["git", "-C", str(ROOT), "archive", rev, "mod/factorio-3d-bridge", "tools/mod_tests/fake_factorio.lua"], capture_output=True, creationflags=NOWIN)
    if r.returncode:
        raise Bad("no %s to compare with: %s" % (rev, r.stderr.decode(errors="replace")[:200]))
    tarfile.open(fileobj=io.BytesIO(r.stdout)).extractall(to, filter="data")
    return to / "mod" / "factorio-3d-bridge"


def go(a, only=None, quiet=False):
    """(exit code, the first thing worse or why it could not tell, results)"""
    t0 = time.time()
    tmp = pathlib.Path(tempfile.mkdtemp(prefix="quick-belts-"))
    got, first, code = {}, "", 0
    try:
        base = json.loads(BASE.read_text(encoding="utf-8"))["cases"] if BASE.exists() else {}
        run = Runner(a, tmp)
        jobs = [(c[0], run.case, c) for c in CASES if not only or c[0] in only]
        if not a.set_base and (not only or "time" in only):
            jobs.insert(2, ("time", run.timed, base_mod(a.base, tmp / "base")))
        with concurrent.futures.ThreadPoolExecutor(a.jobs) as ex:
            ran = {ex.submit(f, x): n for n, f, x in jobs}
            for f in concurrent.futures.as_completed(ran):
                n = ran[f]
                try:
                    g = got[n] = f.result()
                    if a.set_base:
                        bad = [g["error"]] if g.get("error") else []
                    elif n != "time" and n not in base:
                        raise Bad("no numbers of main for it (--set-base)")
                    else:
                        bad = worse(g, base.get(n))
                    rc = 1 if bad else 0
                except Bad as e:
                    if run.stop:
                        continue
                    bad, rc, g = [str(e)], 2, None
                if not quiet:
                    print("%s %-24s %s" % (("ok   ", "WORSE", "?    ")[rc], n, "; ".join(bad) or said(g, base.get(n))), flush=True)
                if rc and not code:
                    code, first = rc, "%s: %s" % (n, "; ".join(bad))
                    if not a.keep_going:
                        run.end()
    except Bad as e:
        code, first = 2, str(e)
    finally:
        if a.keep:
            print("kept: %s" % tmp)
        else:
            shutil.rmtree(tmp, ignore_errors=True)  # (plain files of this run's own, no links)
    return code, first, got, time.time() - t0


# What it says it sees, and a fault that is only that: what, the case that must see it, the file, the text, what stands there instead,
# what the answer must say.
TICK = "script.on_event(defines.events.on_tick, function()"
FAULTS = [
    ("edge reports not sent (belts at the view's edge guessed)", "steel, bus", "scripts/belt_sim_options.lua", "  edge_flow = true,", "  edge_flow = false,",
     "missing|holes|longest"),
    ("one belt read in 8 stamped 6 ticks early", "side-loads", "scripts/belt_sim_read.lua", "= S(key), S(now), n", "= S(key), S(now - (key % 8 == 1 and 6 or 0)), n",
     "missing|holes|longest"),
    ("the mod stops with an error", "side-loads", "control.lua", TICK, TICK + " error('planted')", "the mod failed"),
    ("a call the stand-in for Factorio lacks, in a pcall", "side-loads", "scripts/belt_sim_read.lua", "line_gc = function(l) return l.get_contents end",
     "line_gc = function(l) return l.get_contents_of_kind end", "refuses what a belt file asks for.*get_contents_of_kind"),
    ("a kept hand that no longer follows what the inserter holds", "hands and priorities", "scripts/belt_sim.lua", "  local stack = e.held_stack",
     "  local s = e.held_stack FS_MISS_KEY[e] = FS_MISS_KEY[e] or { valid_for_read = s.valid_for_read, count = s.valid_for_read and s.count }"
     " local stack = FS_MISS_KEY[e]", "extra|missing|holes|longest"),
    ("splitters' priorities on the wrong side", "hands and priorities", "scripts/belt_sim_read.lua", "left = 1, right = 2", "left = 2, right = 1",
     "missing|holes|longest"),
    ("two kinds of items get one id", "mixed", "scripts/registry.lua", "return get().item_ids[name] or 0",
     "return get().item_ids[name == \"copper-cable\" and \"copper-plate\" or name] or 0", "wrong kind"),
    ("no belt update is sent", "side-loads", "scripts/belt_sim.lua", 'transport.send_text_at("bs", item[4], text)', "", "nothing was compared|less compared"),
    ("5 % more work in every tick", "steel, bus", "control.lua", TICK, TICK + " for _ = 1, 7000 do end", "cost, mean"),
    ("one tick in 90 with a long loop, the mean moves under 2 %", "steel, bus", "control.lua", TICK, TICK + " if game.tick % 90 == 7 then for _ = 1, 170000 do end end",
     "cost, (p99|worst|ticks)"),
    ("one tick in 90 with a whole garbage collection", "time", "control.lua", TICK, TICK + " if game.tick % 90 == 7 then collectgarbage() end", "p99|worst|ticks over"),
]


def prove(a):
    """every fault in turn, in a copy of the mod; then the client's own side, and the mod as it is"""
    tmp, bad, t0 = pathlib.Path(tempfile.mkdtemp(prefix="quick-belts-faults-")), 0, time.time()

    def one(what, case, want, code_wanted=1):
        code, first, _, s = go(a, {case}, quiet=True)
        ok = code == code_wanted and re.search(want, first)
        print("%s %-62s %3.0f s  %s" % ("seen  " if ok else "MISSED", what, s, first or "no worse than main"), flush=True)
        return 0 if ok else 1
    try:
        flags = a.flag
        for i, (what, case, name, old, new, want) in enumerate(FAULTS):
            a.mod = str(tmp / str(i) / "mod" / "factorio-3d-bridge")
            shutil.copytree(ROOT / "mod" / "factorio-3d-bridge", a.mod)
            f = pathlib.Path(a.mod) / name
            text = f.read_bytes().decode("utf-8")
            if text.count(old) != 1:
                print("MISSED %s: %r stands %d times in %s, not once: change the fault" % (what, old, text.count(old), name))
                bad += 1
                continue
            f.write_bytes(text.replace(old, new).encode("utf-8"))
            bad += one(what, case, want)
        a.mod = ""
        a.flag = flags + ["--belt-v2-edge-flow=off"]
        bad += one("the client leaves the edge reports out", "steel, bus, recorded", "missing|holes|longest")
        a.flag = flags
        for case in sorted({f[1] for f in FAULTS} | {"steel, bus, recorded"}):
            bad += one("no fault, " + case, case, "^$", 0)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)  # (copies of this run's own, no links)
    print("quick_belts --prove: %s in %.0f s" % ("every fault seen" if not bad else "%d MISSED" % bad, time.time() - t0))
    return 1 if bad else 0


def main():
    if sys.argv[1:2] == ["client"]:
        import quick_belts_client
        return quick_belts_client.main(sys.argv[2:], ROOT, fixtures())
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--tree", default=str(ROOT), help="the worktree whose mod and client are checked (default: this one)")
    ap.add_argument("--mod", default="", help="a mod folder instead of the tree's")
    ap.add_argument("--flag", action="append", default=[], help="a client belt switch, --belt-v2-...=...")
    ap.add_argument("--base", default="main", help="what the times are compared with")
    ap.add_argument("--only", default="", help="cases, with ; between them (names have commas); `time` for the timing in turns")
    ap.add_argument("--keep-going", action="store_true", help="all cases, not only up to the first that is worse")
    ap.add_argument("--jobs", type=int, default=8)
    ap.add_argument("--keep", action="store_true", help="leave the run's files")
    ap.add_argument("--set-base", action="store_true")
    ap.add_argument("--prove", action="store_true")
    a = ap.parse_args()
    if a.prove:
        return prove(a)
    if a.set_base:
        return set_base(a)
    code, first, got, s = go(a, {x.strip() for x in a.only.split(";")} if a.only else None)
    print("quick_belts: %s in %.0f s%s" % (("no worse than main", "WORSE THAN MAIN", "COULD NOT TELL")[code], s,
                                           ": " + first if first else ""))
    return code


if __name__ == "__main__":
    sys.exit(main())
