"""quick_belts.py client: what it says of two sides and of a replay that wasn't whole, when a comparison may end early, and the planted
fault itself. No Godot, no recording (the tool against real recordings: quick_belts.py client --prove)."""
import contextlib
import gzip
import io
import json
import os
import pathlib
import struct
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
try:
    import numpy  # noqa: F401
except ImportError:
    print("SKIP: no numpy in this Python (the main checkout's venv has it)")
    sys.exit(0)
import protocol  # noqa: E402
import quick_belts_client as Q  # noqa: E402

failed = 0


def check(ok, what):
    global failed
    if not ok:
        failed += 1
        print("FAIL: " + what)


def side(per_second, secs=30, verdict="FAIL", stopped=False, why=None, back=1000):
    return {"verdict": verdict, "why": why, "stopped": stopped, "curve": [per_second * i for i in range(secs + 1)], "item_s_min": 60.0 * per_second, "back_min": back}


# Two sides.
check(Q.against(side(10), side(10.3))[1] == 0 and "no difference" in Q.against(side(10), side(10.3))[0], "3 % apart is no difference")
check(Q.against(side(10), side(20))[1] == 1, "twice as much missing is worse")
check("B better" in Q.against(side(20), side(10))[0], "half as much is better")
check(Q.against(side(0, verdict="PASS"), side(5))[1] == 1, "PASS against holes is worse")
check(Q.against(side(10), side(0, verdict="INVALID", why="cut"))[1] == 2, "an INVALID side is no answer")
check(Q.against(side(10), side(0, verdict="NOT RUN"))[1] == 2, "a side without full lanes is no answer")
half = dict(side(1), invalid="only 12.0 of 30.0 recorded seconds were judged")
check(Q.against(side(10), half) == ("INVALID: only 12.0 of 30.0 recorded seconds were judged", 2), "a half-judged side with holes doesn't win")
check(Q.against(half, side(10))[1] == 2, "nor lose, as the first side")
check(Q.against(dict(side(10, stopped=True), invalid="x"), side(20, stopped=True))[1] == 1, "a side ended early on purpose still counts")
check(Q.against(side(10, stopped=True), side(20, secs=0, stopped=True)) == ("NOT RUN: 0 compared", 2), "0 compared is NOT RUN")
check("after 15 s" in Q.against(side(10, stopped=True), side(20, 15, stopped=True))[0], "an early end is said, and compared over the same seconds")

check(Q.against(side(20), side(10, back=1400))[1] == 1, "half the holes for 40 % more backward steps is worse")
check(Q.against(side(20), side(10, back=1050))[1] == 0, "5 % more backward steps is no difference")
check("backward steps a minute A 1000, B 500: B better" in Q.against(side(10), side(10, back=500))[0], "half the backward steps is better")

# Model packs checked during a replay.
began = "[models] Placeholders (built in): being checked for copies of Factorio's files, used once it is clean"
check(Q.packs_open([began, "tick 5"]) == (1, 0), "a check that began is seen")
check(Q.packs_open(["[models] Placeholders (built in): checked in 1.7 s, in use"], (1, 0)) == (1, 1), "and its end")
check(Q.packs_open(["[models] 517 model(s) from 4 packs, the higher winning: Zenith (Zenith.zip, 113)"]) == (0, 0), "a start with stored answers has none")
starts = []


def scripted(*whys):
    def replay(*_a, **_k):
        starts.append(1)
        return [side(1, why=whys[min(len(starts), len(whys)) - 1])]
    return replay


real, job = Q.replay, (ROOT, ROOT, ["walk"], ROOT, [], True, None, False, None, False, 1.0)
for whys, n, end in (((Q.CHECKED, None), 2, None), ((None,), 1, None), ((Q.CHECKED,), 3, Q.CHECKED)):
    del starts[:]
    Q.replay = scripted(*whys)
    check(Q.one(job)[0]["why"] == end and len(starts) == n, "%d start(s) for %s" % (n, whys))
Q.replay = real
first, second = Q.OneStart(), Q.OneStart()
first.take()
try:
    second.take(0.3)
    check(False, "two clients start one after the other")
except Q.Bad:
    pass
first.let_go()
second.take(5)
second.let_go()

# The frame step: the recording's frames made anew at one pace, everything handed over on the frame its time falls in, never before.
def frames_of(rows):
    return b"F3DF" + struct.pack("<I", 1) + b"".join(struct.pack("<Idi", 100 + i, d, n) for i, (d, n) in enumerate(rows))


def rows_of(b):
    return [struct.unpack_from("<Idi", b, at) for at in range(8, len(b), 16)]


rows = [(0.5, 0), (0.5, 0), (0.005, 2)] + [(1 / 180, 1)] * 180
new, jobs = Q.in_steps(frames_of(rows), "2 4 1.5\n5 6 2.25\n8 14 3\n", 1.0)
got = rows_of(new)
check(len(got) == 61 and all(abs(d - 1 / 60) < 1e-12 for _, d, _ in got) and sum(n for *_, n in got) == 182, "a second at 180 fps is 60 frames of a tick, nothing lost: %d" % len(got))
check([n for *_, n in got[:3]] == [2, 3, 3], "what came within a tick comes with the frame that ends it: %s" % got[:3])
check(jobs == "0 1 1.5\n1 2 2.25\n2 4 3\n", "the jobs run between the same moments: %r" % jobs)
for step, n in ((2.0, 31), (1.5, 41), (0.5, 121)):
    got = rows_of(Q.in_steps(frames_of(rows), "", step)[0])
    check(len(got) == n and abs(got[0][1] - step / 60) < 1e-12 and sum(r[2] for r in got) == 182, "%g ticks a frame: %d frames" % (step, len(got)))
for broken in (b"", b"F3DF", frames_of([(0.1, 0)] * 3)):
    try:
        Q.in_steps(broken, "", 1.0)
        check(False, "a broken .frames is refused")
    except Q.Bad:
        pass
check(Q.STEP == 1.0 and Q.step_of("recorded") is None and Q.step_of("1.5") == 1.5, "60 fps without --step")
for text in ("0", "fast", "60", "3.1"):
    try:
        Q.step_of(text)
        check(False, "--step %s is refused" % text)
    except Q.argparse.ArgumentTypeError:
        pass
at = lambda mean: {"step": {"mean": mean}}  # noqa: E731
check(not Q.off_step(at(1.01), 1.0) and "0.670" in Q.off_step(at(0.67), 1.0) and not Q.off_step(at(0.67), None), "a replay drawn at another pace than asked for isn't one of it")
check(not Q.off_step(dict(at(0.67), frames=59), 1.0) and Q.off_step(dict(at(0.67), frames=60), 1.0), "a replay that ended early at a certain hole stays what it is")
check(Q.against(dict(side(10), step_asked=1.0), dict(side(10), step_asked=2.0))[1] == 2, "two steps are not compared")
check("1 tick a frame (60 fps)" in Q.step_text(1.0) and "30 fps" in Q.step_text(2.0), "a step is named")

# When a comparison may end early.
check(not Q.clear(side(10, 8)["curve"], side(30, 8)["curve"]), "8 s are too few")
check(Q.clear(side(10, 14)["curve"], side(30, 20)["curve"]), "three times as much after 14 s is clear")
check(not Q.clear(side(10)["curve"], side(12)["curve"]), "a fifth more isn't clear")
check(not Q.clear(side(0.01)["curve"], side(0.1)["curve"]), "ten times next to nothing isn't clear")

# The planted fault: one belt out of the updates, everything else byte for byte.
msg = {"t": "bs", "k": 7, "part": 1, "parts": 1, "p": 3, "w": 9, "fx": 0, "fy": 0, "fr": 64, "sl": [81, 7, 2, 5, 1, 0, 64, 6, 1, 0, 128, 89, 7, 1, 8, 1, 0, 32],
       "dl": [89], "pf": [81, 7, 2, 64, 3, 89, 7, 1, 32, 4]}
other = protocol.encode_frame(protocol.KIND_JSON, b'{"t":"me","k":7}')


def recorded(m):
    packet = protocol.encode_datagram([other, protocol.encode_frame(protocol.KIND_BS, protocol._bs_body(m))])
    return struct.pack("<I", len(packet)) + b"\x01" * 12 + packet


cut = b"\x40\x00\x00\x00" + b"\x02" * 20  # (a recording's last datagram, cut short)
data = recorded(msg) * 2 + cut
check(Q.without(data, set()) == (data, 0), "nothing asked for, nothing changed")
less, dropped = Q.without(data, {11})
check(dropped == 6 and less == recorded({**msg, "sl": msg["sl"][:11], "dl": [], "pf": msg["pf"][:5]}) * 2 + cut, "belt 11 gone from sl, dl and pf, belt 10 as it was")

# The chunks a recording names: whole ones, ones only named unchanged, and its copies of those.
with tempfile.TemporaryDirectory() as tmp:
    rec = pathlib.Path(tmp)

    def told(*msgs):
        packet = protocol.encode_datagram([protocol.encode_frame(protocol.KIND_JSON, json.dumps(m).encode()) for m in msgs])
        return struct.pack("<I", len(packet)) + b"\x01" * 12 + packet

    def copy(*chunks):
        """A .zchk as chunk_disk_cache.gd writes it, of chunks (cx, cy, change count)."""
        d = b"ZCHK" + struct.pack("<HiiqHH", 4, 0, 0, 5, len(chunks), 0)
        for cx, cy, rv in chunks:
            d += struct.pack("<iiIIIHBIII", cx, cy, rv, 3, 0, 1024, 4, 6, 1, 2) + bytes(4096 + 24 + 4 + 2)
        parts = [zstandard.ZstdCompressor().compress(d[i:i + 4096]) for i in range(0, len(d) // 4096 * 4096 + 1, 4096)]
        return b"GCPF" + struct.pack("<III", 2, 4096, len(d)) + struct.pack("<%dI" % len(parts), *map(len, parts)) + b"".join(parts) + b"GCPF"

    (rec / "stream.bin").write_bytes(told({"t": "chunk", "cx": 1, "cy": 1, "rv": 0, "n": 3}, {"t": "chunk", "cx": 2, "cy": -1, "same": 4})
                                     + told({"t": "chunk", "cx": 1, "cy": 1, "same": 9}, {"t": "chunk", "cx": 5, "cy": 0, "same": 0}))
    text, bad = Q.whole_or_not(rec)
    check(bad and "no chunk copies" in text, "a recording without chunks/ can't be replayed")
    (rec / "chunks" / "s1").mkdir(parents=True)
    zstandard = Q.zstandard
    if not zstandard:
        check(Q.whole_or_not(rec)[1] and Q.whole_or_not(rec)[0].startswith("SKIPPED"), "copies this Python can't unpack are not taken for whole ones")
    if zstandard:
        (rec / "chunks" / "s1" / "r_0_0.zchk").write_bytes(copy((2, -1, 4), (5, 0, 7)))
        c = Q.chunks_of(rec)
        check(c == {"whole": 1, "same": 3, "copies": 2, "held": 2, "missing": [[5, 0, 0]]}, "a copy with another change count is missing, a chunk sent whole before is not: %s" % c)
        check(Q.whole_or_not(rec)[1], "and the recording is refused")
        (rec / "chunks" / "s1" / "r_0_0.zchk").write_bytes(copy((2, -1, 4), (5, 0, 0)))
        check(not Q.whole_or_not(rec)[1], "with all of them it is taken")
        # Damaged recordings: always Bad, so INVALID and exit code 2, from the tool and from `chunks`.
        zchk, stream = (rec / "chunks" / "s1" / "r_0_0.zchk"), rec / "stream.bin"
        whole, sent = zchk.read_bytes(), stream.read_bytes()

        def ends(what, *argv):
            words = io.StringIO()
            ends_with, Q.end_with_starter = Q.end_with_starter, lambda: None
            try:
                with contextlib.redirect_stdout(words):
                    code = Q.main(list(argv), ROOT, rec)
            except Exception as e:  # noqa: BLE001
                code = repr(e)
            finally:
                Q.end_with_starter = ends_with
            check(code == 2 and "INVALID" in words.getvalue(), "%s: exit code 2 and INVALID, not %s: %s" % (what, code, words.getvalue()))
        for what, b in (("cut in its head", whole[:9]), ("cut in a block", whole[:60]), ("empty", b""), ("another block", whole[:24] + b"\x00" * 30 + whole[54:])):
            zchk.write_bytes(b)
            ends("a chunk copy " + what, "chunks", str(rec))
        zchk.write_bytes(whole)
        stream.unlink()
        ends("no stream.bin", "chunks", str(rec))
        stream.write_bytes(sent)
        game = rec / "damaged"
        game.mkdir()
        (game / "window.json").write_text('{"rect": [0, 0, 9, 9]}')
        lane = {"j": 1, "unit": 10, "i": 1, "type": "transport-belt", "len": 1.0, "speed": 0.03125, "pts": [[0, 0], [1, 0]]}
        (game / "bt_save_lanes.json").write_text(json.dumps({"from": 0, "to": 600, "lines": [lane]}))
        packed = gzip.compress(b'{"t": 1, "l": []}\n' * 4000 + os.urandom(3000).hex().encode() + b"\n")
        (game / "bt_save_truth.jsonl.gz").write_bytes(packed[:len(packed) // 2])
        real_judge = Q.F.Judge

        class AnyJudge:
            def __init__(self, *_a):
                self.wait, self.game, self.secs, self.holes = [(10 ** 9,)], type("G", (), {"newest": 0, "line": lambda *_: None})(), 0, []

            def frame(self, _d):
                pass

            def step(self, finish=False):
                pass
        Q.F.Judge = AnyJudge
        try:
            state = Q.State(game)
            state.line(1.0, "{}")
            check(False, "a cut-off record of the game is refused")
        except Q.Bad as e:
            check("damaged" in str(e) and "EOFError" in str(e), "and named: %s" % e)
        finally:
            Q.F.Judge = real_judge
            state.truth.close()
        (game / "window.json").unlink()
        try:
            Q.State(game)
            check(False, "a state without window.json is refused")
        except Q.Bad:
            pass

        def broken_off(*_a, **_k):
            raise EOFError("cut")
        Q.replay = broken_off
        check(Q.one(job)[0]["verdict"] == "INVALID", "whatever a replay meets in its files, it is INVALID")
        Q.replay = real
    # What a replay's client is given: the recording's chunks or a refusal, and a user folder with nothing in it.
    tree, godot, popen, usual = rec / "tree", Q.check.godot_path, Q.subprocess.Popen, os.environ.get("APPDATA")
    (tree / "client" / ".godot").mkdir(parents=True)
    (tree / "client" / "scripts").mkdir()
    (tree / "client" / ".godot" / "global_script_class_cache.cfg").write_text("")
    (tree / "client" / "scripts" / "switches.gd").write_text("--belt-replay-chunks")
    for f in ("stream.bin.frames", "stream.bin.jobs", "settings.cfg"):
        (rec / f).write_bytes(frames_of([(1 / 60, 1)] * 5) if f.endswith(".frames") else b"")
    (rec / "usual" / "Godot" / "app_userdata" / "Zenith" / "chunk-cache" / "7").mkdir(parents=True)
    asked = []

    class Started(Exception):
        pass

    class NoState:
        t0, t1, window = 0, 600, {"rect": [0, 0, 1, 1]}

        def __init__(self, _folder):
            pass

    def started(cmd, env=None, **_k):
        if env is None:
            return popen(cmd, **_k)
        home = pathlib.Path(env["APPDATA"]) / "Godot" / "app_userdata" / "Zenith"
        asked.append(([c for c in cmd if c.startswith("--belt-replay-chunks=")], sorted(x.name for x in home.iterdir()), str(home)))
        raise Started()

    def given(**how):
        try:
            Q.replay(tree, rec, ["walk"], rec / "out", **how)
        except (Q.Bad, Started) as e:
            return str(e)
    state, Q.State = Q.State, NoState
    Q.check.godot_path, Q.subprocess.Popen, os.environ["APPDATA"] = lambda: sys.executable, started, str(rec / "usual")
    try:
        if zstandard:
            home = rec / "out" / "user" / "Godot" / "app_userdata" / "Zenith"
            for junk in ("chunk-cache", "map-cache", "pack-check"):
                (home / junk).mkdir(parents=True)
            check(given() == "" and asked[-1] == (["--belt-replay-chunks=%s" % (rec / "chunks").as_posix()], ["pack-check"], str(home.resolve())),
                  "the client gets the recording's chunks and a user folder of its own, emptied but for the packs known to be clean: %s" % asked[-1:])
            given(left=lambda to: (to / "chunk-cache").mkdir())
            check(asked[-1][1] == ["chunk-cache", "pack-check"], "a test can put files there")
            n = len(asked)
            (rec / "chunks" / "s1" / "r_0_0.zchk").write_bytes(copy((2, -1, 4)))
            check(given().startswith("REFUSED: ") and "missing" in given() and len(asked) == n, "a recording that lacks a chunk is refused, no client started")
        for f in (rec / "chunks" / "s1").iterdir():
            f.unlink()
        (rec / "chunks" / "s1").rmdir()
        (rec / "chunks").rmdir()
        n = len(asked)
        check(given().startswith("REFUSED: the recording has no chunk copies") and len(asked) == n, "one without copies too")
        given(loose=True)
        check(len(asked) == n + 1 and asked[-1][0][0].endswith("/no-chunks") and asked[-1][1] == (["pack-check"] if zstandard else []), "--without-chunks replays it with none, never with the user folder's: %s" % asked[-1:])
        (rec / "window-1" / "states" / "walk").mkdir(parents=True)
        (rec / "window-1" / "states" / "walk" / "window.json").write_text("{}")
        (rec / "window-1" / "stream.bin").write_bytes(b"")
        (rec / "profile" / "models-zenith").mkdir(parents=True)
        words = io.StringIO()
        stale, Q.belt_truth_release.stale_library, ends = Q.belt_truth_release.stale_library, lambda _t: "", Q.end_with_starter
        Q.end_with_starter = lambda: None
        try:
            with contextlib.redirect_stdout(words):
                code = Q.main(["--states", "1/walk", "--profile", str(rec / "profile")], tree, rec)
        finally:
            Q.belt_truth_release.stale_library, Q.end_with_starter = stale, ends
        check(code == 2 and "INVALID: REFUSED: " in words.getvalue(), "and the tool ends with 2 and says so: %s" % words.getvalue())
    finally:
        Q.check.godot_path, Q.subprocess.Popen, Q.State = godot, popen, state
        os.environ.pop("APPDATA") if usual is None else os.environ.update(APPDATA=usual)
    r = dict(side(3, verdict="INVALID", why=Q.LOOSE % "no copies"), loose="FAIL", asks=[], holes=1, seconds=5.0, holes_min=12.0, largest=0.5, full_tiles=9, lanes=[])
    lines = Q.said(r, "1/walk")
    check(lines[0].startswith("1/walk: INVALID: replayed without all the chunks") and all("not a result: " in x for x in lines[1:]) and len(lines) > 1 and Q.against(side(1), r)[1] == 2,
          "its figures are shown as no result: %s" % lines)
    check(Q.commit(ROOT)[:7].isalnum() and Q.commit(rec) == "unknown", "a checkout's commit is named: %s" % Q.commit(ROOT))
    sends = rec / "sends.jsonl"
    sends.write_text('{"f":3,"s":{"resync":2,"sub":1}}\n{"f":9,"s":{"sub":1}}\n{"f":12,"s":{"resync":1}}\n{"f":13,"s":{"res', newline="\n")
    check(Q.asked_again(sends) == 3, "chunks asked for again are counted")
    check(Q.asked_again(rec / "none") is None, "no log, no count")
    check(Q.never_came([3, 1], False) == Q.NO_CHUNKS % 3 and Q.never_came([1, None], False) and Q.never_came([None, 1], False), "a chunk asked for again makes a replay INVALID")
    check(not Q.never_came([1, 1], False) and not Q.never_came([0, None], False) and not Q.never_came([5, 0], True), "as often as the recorded client is no fault")
    r = dict(side(3), chunk_asks=[1, 1], asks=[], holes=1, seconds=5.0, holes_min=12.0, largest=0.5, full_tiles=9, lanes=[])
    check(any("chunks again 1 times, the recorded one 1" in x for x in Q.said(r, "x")), "but it is said: %s" % Q.said(r, "x"))

# Temp folders: an ended program's is cleared at the next start, one in use and somebody else's are not.
with tempfile.TemporaryDirectory() as tmp:
    usual, tempfile.tempdir = tempfile.tempdir, tmp
    try:
        mine = Q.temp_folder("quick-belts-test-")
        code = "import sys, os, tempfile; sys.path.insert(0, %r); import quick_belts_client as Q; tempfile.tempdir = %r; print(Q.temp_folder('quick-belts-test-'), flush=True); os._exit(2)" % (str(ROOT / "tools"), tmp)
        left = pathlib.Path(subprocess.run([sys.executable, "-c", code], capture_output=True, text=True, creationflags=Q.NOWIN).stdout.strip())
        fresh, old = pathlib.Path(tmp) / "quick-belts-test-fresh", pathlib.Path(tmp) / "quick-belts-test-old"
        for d in (fresh, old):
            d.mkdir()
            (d / "x").write_text("")
        for p in (old / "x", old):
            os.utime(p, (1, 1))
        check(left.is_dir() and mine.is_dir() and left != mine, "a program that ended at once left its folder")
        other = Q.temp_folder("quick-belts-test-")
        check(not left.exists() and not old.exists() and mine.is_dir() and fresh.is_dir(), "it is cleared at the next start, one in use is not")
        for d in (mine, other):
            Q.end_temp(d)
        check(not mine.exists() and not other.exists(), "and one's own at the end")
    finally:
        tempfile.tempdir = usual

# A batch cancelled in the middle: what a replay started is gone within 10 s, whichever program of the chain was ended. And a replay's size.
if sys.platform == "win32":
    HERE = str(pathlib.Path(__file__).resolve().parent)
    CLIENT = "import time; time.sleep(120)"
    REPLAY = ("import subprocess, sys, time; sys.path.insert(0, %r); import quick_belts_client as Q, stop_on; Q.end_with_starter(); j = stop_on.Tree(kill_on_close=True); "
              "p = subprocess.Popen([sys.executable, '-c', %r], **j.popen_args(Q.NOWIN)); j.add(p); j.resume(); print(p.pid, flush=True); time.sleep(120)" % (HERE, CLIENT))
    LOCK = "import subprocess, sys; subprocess.run([sys.executable, '-c', %r])" % REPLAY

    def alive(pid):
        return any(p == pid for p, _, _ in Q.owner_game.processes())
    for name, chain in (("the replay itself", REPLAY), ("the program before it", LOCK)):
        batch = subprocess.Popen([sys.executable, "-c", chain], stdout=subprocess.PIPE, text=True, creationflags=Q.NOWIN)
        client = int(batch.stdout.readline())
        was = alive(client)
        time.sleep(1.0)
        batch.kill()
        t0 = time.time()
        while alive(client) and time.time() - t0 < 10:
            time.sleep(0.1)
        check(was and not alive(client), "%s ended: its client is gone within 10 s (%.1f s)" % (name, time.time() - t0))
        batch.stdout.close()
with tempfile.TemporaryDirectory() as tmp:
    (pathlib.Path(tmp) / "draw.jsonl").write_bytes(bytes(3000))
    (pathlib.Path(tmp) / "godot.log").write_bytes(bytes(100))
    check(Q.too_big(tmp, 1) == "" and Q.too_big(tmp, 1, 3100) == "", "a small replay goes on")
    check("draw.jsonl" in Q.too_big(tmp, 1, 3099), "one that wrote too much names its largest file")

if not Q.zstandard:
    print("SKIPPED: the chunk copies and the refusals (no zstandard in this Python)")
print("test_quick_belts_client: %s" % (("OK" if Q.zstandard else "OK but for what was SKIPPED") if not failed else "%d FAILED" % failed))
sys.exit(1 if failed else 0)
