"""replay_same.py: what it calls the same and which frame it names (no Godot, no recording)."""
import contextlib
import io
import json
import pathlib
import shutil
import struct
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
try:
    import numpy  # noqa: F401
except ImportError:
    print("SKIP: no numpy in this Python (the main checkout's venv has it)")
    sys.exit(0)
import replay_same as R  # noqa: E402

failed = 0


def check(ok, what):
    global failed
    if not ok:
        failed += 1
        print("FAIL: " + what)


tmp = pathlib.Path(tempfile.mkdtemp())


def run(name, busy_at=-1, moved_at=-1, ms=1.0, n=20):
    to = tmp / name
    to.mkdir()
    (to / "hash.jsonl").write_text("".join(json.dumps({"f": i, "b": "busy" if i == busy_at else "idle", "clock": i * 1.5}) + "\n" for i in range(n)))
    (to / "draw.jsonl").write_text('{"hello": 1}\n' + "".join(json.dumps({"t": 100.0 + i, "k": [["coal", 0, 1, [i, 5 if i == moved_at else 4]]], "ms": ms * i}) + "\n" for i in range(n)) + '{"t": 1')
    return R.frames(to)


try:
    base = run("base")
    check(R.first_diff(base, run("slower", ms=9.0)) == [], "a slower replay of the same frames is the same")
    said = R.first_diff(base, run("input", busy_at=7, moved_at=9))
    check(len(said) == 2 and said[0].startswith("in frame 7 ") and "idle" in said[0] and said[1].startswith("drawn frame 109.0 "), "the first input and the first drawn frame that differ are named: %s" % said)
    jobs = [[(("job", i), {"engine": "a" if i < 5 or same else "b"}) for i in range(9)] for same in (True, False)]
    check(any(x.startswith("job frame 5 ") and "engine" in x for x in R.first_diff(*jobs)), "the engine's first job that differs is named")
    check("busy in 1 frames, done in 19" in R.worker_counts(tmp / "input"), "busy frames are counted: " + R.worker_counts(tmp / "input"))
    # Another run's copies, as `left` puts them into the user folder: valid ones of the same chunks, without what stands on them.
    zstandard = R.Q.zstandard
    if zstandard:
        d = b"ZCHK" + struct.pack("<HiiqHH", 4, 0, 0, 5, 1, 0) + struct.pack("<iiIIIHBIII", 2, -1, 4, 3, 0, 1024, 4, 6, 1, 2) + b"t" * 4096 + bytes(24 + 4 + 2)
        parts = [zstandard.ZstdCompressor().compress(d[i:i + 4096]) for i in range(0, len(d), 4096)]
        rec, home = tmp / "rec", tmp / "home"
        (rec / "chunks" / "s2").mkdir(parents=True)
        (rec / "chunks" / "s2" / "r_0_0.zchk").write_bytes(b"GCPF" + struct.pack("<III", 2, 4096, len(d)) + struct.pack("<%dI" % len(parts), *map(len, parts)) + b"".join(parts) + b"GCPF")
        packet = R.protocol.encode_datagram([R.protocol.encode_frame(R.protocol.KIND_JSON, b'{"t":"welcome","sid":"12-34","si":2}')])
        (rec / "stream.bin").write_bytes(struct.pack("<I", len(packet)) + bytes(12) + packet)
        n, to = R.wrong_chunks(rec, home, ROOT), home / "chunk-cache" / "12-34" / "s2"
        check(n == 1 and R.Q.copies(to) == {(2, -1): 4}, "a wrong copy lies where the client looks, of the same chunk and change count")
        raw = (to / "r_0_0.zchk").read_bytes()
        check(struct.unpack_from("<I", raw, 12)[0] == 26 + 35 + 4096, "and has the ground, but no entities")
        for what, f in (("a cut-off copy", rec / "chunks" / "s2" / "r_0_0.zchk"), ("no stream", rec / "stream.bin")):
            f.write_bytes(f.read_bytes()[:20]) if f.suffix == ".zchk" else f.unlink()
            try:
                R.wrong_chunks(rec, tmp / f.name, ROOT)
                check(False, what + " is refused")
            except R.Q.Bad:
                pass
    good, never = ({"verdict": "FAIL", "why": None}, "a"), ({"verdict": "INVALID", "why": "no Godot 4.8"}, "b")
    check(R.with_neighbour(good, good)[0]["verdict"] == "FAIL" and R.with_neighbour(good, never)[0]["verdict"] == "INVALID"
          and "no Godot" in R.with_neighbour(good, never)[0]["why"], "a replay whose neighbour never ran is INVALID")
    for what, broken in (("a run folder without its log", None), ("a replay's process that ended", R.concurrent.futures.BrokenExecutor("x"))):
        words, args, usual = io.StringIO(), sys.argv, R._main
        sys.argv = ["replay_same.py", "diff", str(tmp / "none"), str(tmp / "none")]
        if broken:
            def ends():
                raise broken
            R._main = ends
        try:
            with contextlib.redirect_stdout(words):
                code = R.main()
        finally:
            sys.argv, R._main = args, usual
        check(code == 2 and "INVALID" in words.getvalue(), "%s is INVALID: %s" % (what, words.getvalue()))
    (tmp / "window-3" / "states" / "walk").mkdir(parents=True)
    stale, args = R.belt_truth_release.stale_library, sys.argv
    for which in ("--tree", "--beside"):
        R.belt_truth_release.stale_library = lambda tree: "older than its sources" if str(tree) == "old" else ""
        sys.argv = ["replay_same.py", "--fixtures", str(tmp), which, "old"]
        words = io.StringIO()
        try:
            with contextlib.redirect_stdout(words):
                code = R.main()
            check(code == 2 and "older than its sources" in words.getvalue(), "a library older than its sources is refused (%s): %s" % (which, words.getvalue()))
        finally:
            R.belt_truth_release.stale_library, sys.argv = stale, args
    check(any("nothing to compare" in x for x in R.first_diff(base, [])), "nothing compared isn't the same")
finally:
    shutil.rmtree(tmp, ignore_errors=True)  # (plain files of this test's own, no links)
if not R.Q.zstandard:
    print("SKIPPED: the chunk copies (no zstandard in this Python)")
print("test_replay_same: %s" % (("OK" if R.Q.zstandard else "OK but for what was SKIPPED") if not failed else "%d FAILED" % failed))
sys.exit(1 if failed else 0)
