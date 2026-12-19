"""Belt v2 worker-cost parity on a recorded fixture (v2-worker-cost, testing; headless, muted, no Factorio).

Replays a belt fixture's stream (`art-src/belt-fixtures/<name>/stream.bin`, recorded by tools/belt_truth.py --record)
into a headless client twice with belt v2 synchronous (`--belt-v2-async=off`, job lockstep on, so every update and
capture runs in the same order each time), once with each side's client switches, with `--belt-v2-hash-log`: one line a
synchronous update (its results' hash and the engine's canon_hash) and one a capture (the engine's canon_hash and the
drawing's tables_hash). The updates' lines ("o") must be equal line for line; the first difference is printed and the exit
code is 1. Captures ("c") follow the frames' timing (which ticks a frame captures), so they are compared only with
--captures; their parity is belt_v2_worker_cost_test's (a seeded workload, one capture an update).

    python tools/belt_live/v2/v2_cost_parity.py --fixture art-src/belt-fixtures/bus-v2 \
        --a "--belt-v2-group-uids=off --belt-v2-line-at-index=off" --b "" [--frames 3000] [--same-twice]

--same-twice runs side A twice first (a check that the replay itself is deterministic on this PC). Runs go through the
caller's window queue (art-src/alt/winq.py) when one is used; this tool only starts Godot headless.
"""
import argparse
import os
import pathlib
import shlex
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools"))


def godot_exe(given):
    if given:
        return given
    try:
        import belt_truth_run as R  # noqa: E402
        return R.godot_exe("")
    except Exception:
        return shutil.which("godot") or "godot"


def run_side(name, extra, a, out_dir):
    import test_profile  # noqa: E402
    out = (out_dir / name).resolve()
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    fx = pathlib.Path(a.fixture).resolve()
    shutil.copy(fx / "settings.cfg", out / "settings.cfg")
    prof = test_profile.for_tool("bare", ROOT)
    hlog = out / "hash.txt"
    args = [godot_exe(a.godot), "--headless", "--fixed-fps", "60", "--quit-after", str(a.frames), "--path", str(ROOT / "client"),
            "--audio-driver", "Dummy", "--log-file", str((out / "godot.log").resolve()), "--",
            "--factorio-port=%d" % a.port, "--port=%d" % (a.port + 2), "--settings-file=%s" % (out / "settings.cfg"),
            *prof["args"], "--server-first=off",
            "--belt-replay=%s" % (fx / "stream.bin").as_posix(), "--belt-replay-fps=60", "--belt-replay-lockstep=on",
            "--belt-engine=v2", "--belt-v2-async=off", "--belt-v2-hash-log=%s" % hlog.as_posix(), *shlex.split(extra)]
    (out / "cmd.txt").write_text(" ".join(args), encoding="utf-8")
    with open(out / "client.out", "w", encoding="utf-8", errors="replace") as f:
        r = subprocess.run(args, cwd=str(ROOT), stdout=f, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, timeout=a.timeout)
    lines = hlog.read_text(encoding="utf-8").splitlines() if hlog.exists() else []
    if not a.captures:
        lines = [x for x in lines if x.startswith("o ")]
    print("[%s] exit %d, %d hash lines (%s)" % (name, r.returncode, len(lines), extra or "defaults"), flush=True)
    return lines


def compare(x, y, nx, ny):
    n = min(len(x), len(y))
    for i in range(n):
        if x[i] != y[i]:
            print("DIFFER at line %d:\n  %s: %s\n  %s: %s" % (i, nx, x[i], ny, y[i]))
            return False
    if len(x) != len(y):
        # (a run cut by --quit-after a frame earlier or later: only the common part is compared)
        print("equal over the %d common lines (%s %d, %s %d)" % (n, nx, len(x), ny, len(y)))
    else:
        print("equal: %d lines" % n)
    return n > 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--fixture", required=True)
    ap.add_argument("--a", default="--belt-v2-group-uids=off --belt-v2-line-at-index=off")
    ap.add_argument("--b", default="")
    ap.add_argument("--frames", type=int, default=3000)
    ap.add_argument("--godot", default=os.environ.get("GODOT", ""))
    ap.add_argument("--port", type=int, default=37710)
    ap.add_argument("--timeout", type=int, default=1800)
    ap.add_argument("--out", default=str(ROOT / "art-src" / "v2-cost-parity"))
    ap.add_argument("--same-twice", action="store_true")
    ap.add_argument("--captures", action="store_true", help="compare the capture lines too")
    a = ap.parse_args()
    out_dir = pathlib.Path(a.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    ok = True
    xa = run_side("a", a.a, a, out_dir)
    if a.same_twice:
        xa2 = run_side("a2", a.a, a, out_dir)
        print("A against A (determinism):", end=" ")
        ok = compare(xa, xa2, "a", "a2") and ok
    xb = run_side("b", a.b, a, out_dir)
    print("A against B:", end=" ")
    ok = compare(xa, xb, "a", "b") and ok
    print("PARITY " + ("PASS" if ok else "FAIL"))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
