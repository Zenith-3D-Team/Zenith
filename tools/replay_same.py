"""Whether a replay gives one answer: the same recording through the same client under different conditions (quick_belts.py client's
replays, headless), every frame compared, and the first frame that isn't the same named with what differs in it.

    python tools/replay_same.py [--tree <checkout>] [--beside <another checkout>] [--state 3/walk] [--only plain,slow] [--flag <switch>]
    python tools/replay_same.py diff <run folder> <run folder>      two kept runs (--out <folder>)

Conditions: plain; again; left (the client's user folder holds wrong chunk copies of the same save, as another run leaves them); slow (the client on two
CPUs); beside (another checkout's replay starts with it, or the same one's); load (every CPU busy with something else).
Exit 0 all the same, 1 not, 2 INVALID / NOT RUN. Ten minutes of replays at most, about 300 MB each while it runs."""
import argparse
import concurrent.futures
import hashlib
import json
import os
import pathlib
import re
import struct
import subprocess
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_truth_release  # noqa: E402
import belt_truth_run  # noqa: E402
import protocol  # noqa: E402
import quick_belts_client as Q  # noqa: E402

CONDITIONS = ("plain", "again", "left", "slow", "beside", "load")
WALL = ("ms", "us", "us_t", "st", "p", "fps", "ub", "f")  # (a drawn frame's fields that say how fast it was made; f is the process's own count)


def frames(folder):
    """[(name of the frame, {field: hash})] of a run: a line a replayed frame, then a line a drawn one."""
    out, folder = [], pathlib.Path(folder)
    inputs = folder / "hash.jsonl"
    if inputs.is_file():
        for line in open(inputs, encoding="utf-8"):
            if line.endswith("\n"):
                m = json.loads(line)
                out.append((("in", int(m.pop("f"))), {k: str(v) for k, v in m.items()}))
    jobs = folder / "jobs.log"
    if jobs.is_file():  # (--belt-v2-hash-log: the engine after each of its worker's jobs)
        for line in open(jobs, encoding="utf-8"):
            w = line.split()
            if len(w) == 7 and line.endswith("\n"):
                out.append((("job", int(w[0])), dict(zip(("kind", "until", "tick", "engine", "said", "tables"), w[1:]))))
    for line in open(folder / "draw.jsonl", encoding="utf-8"):
        if line.endswith("\n") and '"k"' in line:
            m = json.loads(line)
            out.append((("drawn", round(float(m["t"]), 3)), {k: hashlib.md5(json.dumps(v, sort_keys=True).encode()).hexdigest()[:12] if k == "k" else str(v)
                                                             for k, v in m.items() if k not in WALL}))
    return out


def first_diff(a, b):
    """[text]: for the replayed frames, the engine's jobs and the drawn frames, where each field first differs. Empty: the same."""
    say = []
    for part in ("in", "job", "drawn"):
        x, y = ([f for f in side if f[0][0] == part] for side in (a, b))
        n, seen = min(len(x), len(y)), {}
        if part == "job" and not (x or y):
            continue
        for i in range(n):
            if x[i][0] != y[i][0]:
                seen.setdefault("which frame", (i, x[i][0][1], y[i][0][1], x[i][0][1]))
                break
            for k in x[i][1].keys() | y[i][1].keys():
                if k not in seen and x[i][1].get(k) != y[i][1].get(k):
                    seen[k] = (i, x[i][1].get(k), y[i][1].get(k), x[i][0][1])
        for k, (i, va, vb, at) in sorted(seen.items(), key=lambda s: s[1][0]):
            say.append("%s frame %s (no. %d of %d): %s  %s  |  %s" % (part, at, i, n, k, str(va)[:160], str(vb)[:160]))
        if not n:
            say.append("%s: nothing to compare (%d and %d frames)" % (part, len(x), len(y)))
    return say


def worker_counts(folder):
    """How often a replay's frames found the engine's worker busy, and the engine behind (then the frame steps it itself)."""
    busy = idle = behind = 0
    for (part, _), v in frames(folder):
        if part == "in":
            busy, idle = busy + (v["b"].startswith("busy") or ",busy" in v["b"]), idle + (v["b"].startswith("idle") or ",idle" in v["b"])
            behind += ",behind" in v["b"]
    return "worker busy in %d frames, done in %d (of those %d with the engine behind)" % (busy, idle, behind)


def save_of(rec):
    """(save, surface) as a recording's welcome names them."""
    with Q.reading("stream.bin"):
        data, at = (pathlib.Path(rec) / "stream.bin").read_bytes(), 0
    while at + 16 <= len(data):
        n = struct.unpack_from("<I", data, at)[0]
        try:
            msgs = protocol.split_datagram(data[at + 16:at + 16 + n])
        except ValueError:
            msgs = []
        at += 16 + n
        for m in msgs:
            if m.get("t") == "welcome" and m.get("sid"):
                return str(m["sid"]), int(m.get("si", 1))
    raise Q.Bad("the recording never names its save")


def emptied(copy, version):
    """A .zchk (chunk_disk_cache.gd) with every chunk's entities gone, all else as it was but the copy version: one a client of that version takes for its own."""
    import zstandard
    _, _, block, size = struct.unpack_from("<4I", copy)
    n = size // block + 1
    at, d = 16 + 4 * n, b""
    for part in struct.unpack_from("<%dI" % n, copy, 16):
        if len(d) < size:
            d += zstandard.ZstdDecompressor().decompress(copy[at:at + part], max_output_size=block)
        at += part
    out, p = d[:4] + struct.pack("<H", version) + d[6:26], 26
    for _ in range(struct.unpack_from("<H", d, 22)[0]):
        head = list(struct.unpack_from("<iiIIIHBIII", d, p))
        tiles, width, ents, xi, xt = head[5:]
        head[7:] = [0, 0, 0]
        out += struct.pack("<iiIIIHBIII", *head) + d[p + 35:p + 35 + tiles * 4]
        p += 35 + tiles * 4 + ents * width + xi * 4 + xt
    parts = [zstandard.ZstdCompressor().compress(out[i:i + block]) for i in range(0, len(out) // block * block + 1, block)]
    return copy[:8] + struct.pack("<II", block, len(out)) + struct.pack("<%dI" % len(parts), *map(len, parts)) + b"".join(parts) + b"GCPF"


def wrong_chunks(rec, home, tree):
    """Puts wrong copies of a recording's chunks where the client looks for the copies of an earlier run (user://chunk-cache). Their number."""
    version = int(re.search(r"^const VERSION := (\d+)", (pathlib.Path(tree) / "client/scripts/world/chunk_disk_cache.gd").read_text(encoding="utf-8"), re.M)[1])
    save, surface = save_of(rec)
    to = pathlib.Path(home) / "chunk-cache" / save / ("s%d" % surface)
    to.mkdir(parents=True)
    all_of = sorted((pathlib.Path(rec) / "chunks" / to.name).glob("*.zchk"))
    for f in all_of:
        with Q.reading(f):
            (to / f.name).write_bytes(emptied(f.read_bytes(), version))
    return len(all_of)


def run(job):
    """One replay under a condition: (result of the state, its folder)."""
    how, tree, rec, name, out, flags, profile, step = job
    Q.LOG_LEAD = 10 ** 9  # (drawn frames from the first one on)
    out, left, begun = pathlib.Path(out), None, None
    out.mkdir(parents=True, exist_ok=True)
    if how == "left":
        def left(home):
            if not wrong_chunks(rec, home, tree):
                raise Q.Bad("no chunk copies to make wrong ones of")
    elif how == "slow":
        def begun(p):
            belt_truth_run.limit_cpus(p, 2)
    start = Q.OneStart()
    try:
        for _ in range(3):
            if not start.file:
                start.take()
            got = Q.replay(tree, rec, [name], out, [*flags, "--belt-replay-hash=%s" % (out / "hash.jsonl").as_posix(), "--belt-v2-hash-log=%s" % (out / "jobs.log").as_posix()], True, profile, True, None, start, begun, left=left, step=step)[0]
            if got["why"] not in (Q.LOST, Q.CHECKED):
                break
        return got, str(out)
    except (Q.Bad, *Q.BROKEN) as e:
        return {"verdict": "INVALID", "why": str(e)}, str(out)
    finally:
        start.let_go()


def with_neighbour(mine, other):
    """A replay's (result, folder) that another one ran beside: nothing was tried if that one never ran."""
    r, folder = mine
    if other[0]["verdict"] in ("INVALID", "NOT RUN"):
        r = dict(r, verdict="INVALID", why="the replay beside it didn't run: %s" % (other[0].get("why") or other[0]["verdict"]))
    return r, folder


def main():
    try:
        return _main()
    except (Q.Bad, concurrent.futures.BrokenExecutor) as e:
        print("INVALID: %s" % (e if isinstance(e, Q.Bad) else "a replay's process ended by itself (%s)" % e))
        return 2


def _main():
    if sys.argv[1:2] == ["diff"]:
        with Q.reading("a run folder"):
            said = first_diff(frames(sys.argv[2]), frames(sys.argv[3]))
        print("\n".join(said) or "the same, frame for frame")
        return 1 if said else 0
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    root = pathlib.Path(__file__).resolve().parent.parent
    ap.add_argument("--tree", default=str(root))
    ap.add_argument("--beside", default="", help="the checkout replayed beside it (default: the same)")
    ap.add_argument("--state", default="3/walk")
    ap.add_argument("--only", default=",".join(CONDITIONS))
    ap.add_argument("--flag", action="append", default=[])
    ap.add_argument("--fixtures", default=os.environ.get("F3D_FIXTURES") or str(root / "art-src" / "belt-fixtures"))
    ap.add_argument("--profile", default="")
    ap.add_argument("--step", type=Q.step_of, default=Q.STEP, help="game ticks a drawn frame, or `recorded` (quick_belts.py client)")
    ap.add_argument("--out", default="", help="keep the runs here")
    a = ap.parse_args()
    fixtures, (rec, _, name) = pathlib.Path(a.fixtures), a.state.partition("/")
    profile = pathlib.Path(a.profile or fixtures.parent / "test-profile")
    todo = [x for x in a.only.split(",") if x]
    if not set(todo) <= set(CONDITIONS) or not (fixtures / ("window-" + rec) / "states" / name).is_dir():
        print("NOT RUN: no such condition, or no recording %s in %s" % (a.state, fixtures))
        return 2
    for tree in dict.fromkeys([a.tree] + ([a.beside] if a.beside else [])):
        old = belt_truth_release.stale_library(tree)
        if old:
            print("INVALID: %s: %s" % (tree, old))
            return 2
    out = pathlib.Path(a.out) if a.out else Q.temp_folder("replay-same-")

    def job(how, tree=a.tree, to=""):
        return how, tree, fixtures / ("window-" + rec), name, out / (to or how), a.flag, profile, a.step

    got = {}
    try:
        with concurrent.futures.ProcessPoolExecutor(3) as ex:  # (one condition at a time, so that each is what its name says)
            for how in todo:
                busy = [subprocess.Popen([sys.executable, "-c", "while True: pass"], creationflags=Q.NOWIN) for _ in range(os.cpu_count() or 8)] if how == "load" else []
                try:
                    more = ex.submit(run, job("plain", a.beside or a.tree, "beside-other")) if how == "beside" else None
                    got[how] = ex.submit(run, job(how)).result()
                    if more:
                        got[how] = with_neighbour(got[how], more.result())
                finally:
                    for p in busy:
                        p.kill()
                r = got[how][0]
                print("%-7s %s %s missing item-seconds a minute, %s s" % (how, r["verdict"], r.get("item_s_min"), r.get("s")) + (": %s" % r["why"] if r.get("why") else ""), flush=True)
                if r.get("made"):
                    print("        %s; %s" % (Q.step_text(a.step), Q.made_text(r["made"])), flush=True)
                if r.get("item_s_min") is not None:
                    print("        " + worker_counts(got[how][1]), flush=True)
        ok = [h for h in got if got[h][0]["verdict"] not in ("INVALID", "NOT RUN")]
        code = 0 if len(ok) == len(todo) and len(ok) > 1 else 2
        base = frames(got[ok[0]][1]) if ok else []
        for how in ok[1:]:
            said = first_diff(base, frames(got[how][1]))
            print("%s against %s: %s" % (ok[0], how, "the same, frame for frame" if not said else "NOT THE SAME\n  " + "\n  ".join(said)), flush=True)
            code = 1 if said else code
        print("replay_same: %s" % ("ONE ANSWER", "NOT THE SAME", "INVALID / NOT RUN")[code])
        return code
    finally:
        if not a.out:
            Q.end_temp(out)


if __name__ == "__main__":
    sys.exit(main())
