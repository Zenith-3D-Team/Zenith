"""quick_belts.py client: a kept recording of a window run played through the whole client, headless, and judged by the strict test's
own judge (belt_full_lanes.py), in its words. No window, no Factorio; the client gets, frame for frame, what the bridge sent then.

A recording (art-src/belt-fixtures/<name>): stream.bin with .frames and .jobs (the client's --belt-record), settings.cfg, and for each state
chunks/ with the chunk copies its client had at the start (the bridge answers those with `same` only), and for each state
judged a folder states/<state> with the game's items (bt_save_lanes.json, bt_save_truth.jsonl.gz) and window.json: the rectangle judged and
what the window showed. record() makes one from a run of `belt_truth.py --release --all-numbers` with --client-arg=--belt-record=<file>.

    python tools/quick_belts.py client [--tree <checkout>] [--flag <client switch>] [--states 3/walk,1/fresh]   exit 0 PASS, 1 FAIL, 2 INVALID / NOT RUN
    python tools/quick_belts.py client compare "<checkout> [switches]" "<checkout> [switches]"                   exit 0 B no worse, 1 worse, 2 neither
    python tools/quick_belts.py client chunks <recording folder> ...   whether it holds every chunk its stream names, 0 or 2 (right after recording)

The first says PASS or, at a state's first certain hole, FAIL; --numbers plays to the end. The states of one recording are one replay: what
comes before a state has to be played too (1/walk: 150 s, 3/walk: a minute). A `.` as the checkout is this one.

--step says how many game ticks a drawn frame is: 1 (the default, 60 frames a second), 1.5, 2, ... or `recorded`, the recording's own frames
(its window drew 100 to 140 a second uncapped, so about half a tick). The figures depend on it: an item that goes more than half the way to the
next one in a frame reads as a step back. --step 1,1.5,2 plays the recording once for each, as a replay's frames read with gaps are not what a
slower client draws. Every result names its step; two results of different steps can't be compared.

What it can't show: a change of the bridge (the stream is the recording's), the GPU, and what depends on the frame rate of another PC."""
import argparse
import contextlib
import concurrent.futures
import gzip
import itertools
import json
import math
import os
import pathlib
import re
import shlex
import shutil
import socket
import struct
import subprocess
import tempfile
import threading
import time
import zlib

import belt_full_lanes as F
import belt_truth_compare as C
import belt_truth_release
import check
import owner_game
import protocol
import safe_delete
import stop_on
try:
    import zstandard
except ImportError:
    zstandard = None

NOWIN = getattr(subprocess, "CREATE_NO_WINDOW", 0) | getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0)
LEAD = 170       # ticks before the game's record from which drawn frames are judged, as in the window's log
LOG_LEAD = 900   # ticks before it at which the client starts writing its log (it says its tick every 300)
WHOLE = 0.98     # of a state's record must have been compared
LOST = "the client stood still for so long that it gave its connection up (too much runs beside it)"  # (it never takes the recording up again)
CHECKED = "the model packs were being checked during the replay (their models come in late, and the belts come out differently)"
NO_CHUNKS = "%d times the client asked for chunks again, more often than the recorded one: it lacks some that one had (often its own copies, chunks/)"
LIMIT = 600.0    # s for one replay
MOST = 1 << 30   # bytes one replay may write, for one or two states; each state more half of it
LOOSE = "replayed without all the chunks its client had (--without-chunks), no result: %s"
REFUSED = "REFUSED: %s (--without-chunks replays it all the same, and calls every result INVALID)"
KNOWN_PACKS = "pack-check"  # (of the user folder: which model packs are known to be clean)
STEP = 1.0       # game ticks a drawn frame, without --step
STEP_OFF = 0.03  # share of it by which the drawn moments may go on at another pace on average
STEPS_MIN = 60   # frames without which that average says nothing
NO_STREAM = 30   # s without a datagram after which a replay's client ends itself (--belt-replay-end)
SHELLS = {"python.exe", "pythonw.exe", "bash.exe", "sh.exe", "cmd.exe", "powershell.exe", "pwsh.exe"}


class Bad(Exception):
    """a replay that could not be judged"""


# What reading a damaged recording raises: a file that is missing, cut off or not what its name says.
BROKEN = (OSError, ValueError, KeyError, IndexError, TypeError, EOFError, struct.error, zlib.error) + ((zstandard.ZstdError,) if zstandard else ())


@contextlib.contextmanager
def reading(what):
    """Turns whatever a damaged file raises into Bad, naming it: INVALID, never a verdict on the belts."""
    try:
        yield
    except BROKEN as e:
        raise Bad("the recording is damaged: %s: %s: %s" % (what, type(e).__name__, e)) from e


def drop(path, tries=40):
    """Deletes a folder of a tool's own, and never through a link in it. Whether it is gone (Windows lets go of an ended program's files a moment later)."""
    for i in range(tries):
        try:
            safe_delete.remove_tree(path)
            return True
        except OSError:
            if i < tries - 1:
                time.sleep(0.25)
    return False


IN_USE, FORGOTTEN_S = "in-use.lock", 6 * 3600
_held = {}  # {folder: its open lock file}


def locked(f):
    """Whether this program now holds the lock on an open file."""
    try:
        if os.name == "nt":
            import msvcrt
            msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
        else:
            import fcntl
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except OSError:
        return False


def temp_folder(prefix):
    """A temp folder for a run's files (up to 1 GB), after the ones have gone that runs left whose program was ended: those nobody holds the lock
    of, and those without one that nothing has touched for hours."""
    for old in pathlib.Path(tempfile.gettempdir()).glob(prefix + "*"):
        try:
            if (old / IN_USE).is_file():
                with open(old / IN_USE, "a+b") as f:
                    f.seek(0)
                    free = locked(f)
            else:
                free = time.time() - max([old.stat().st_mtime] + [x.stat().st_mtime for x in old.iterdir()]) > FORGOTTEN_S
        except OSError:
            continue
        if free:
            drop(old, 1)
    new = pathlib.Path(tempfile.mkdtemp(prefix=prefix))
    f = open(new / IN_USE, "a+b")
    f.seek(0)
    locked(f)
    _held[new] = f
    return new


def end_temp(folder):
    if folder in _held:
        _held.pop(folder).close()
    if not drop(folder):
        print("left behind, still in use: %s" % folder, flush=True)


class State:
    """One state's record and its judge, fed with the client's log lines as they come."""

    def __init__(self, folder):
        self.name = folder.name
        with reading(folder):
            self.window = json.loads((folder / "window.json").read_text(encoding="utf-8"))
            meta = json.loads(C.read_text(C.existing(folder / "bt_save_lanes.json")))
            self.t0, self.t1 = int(meta["from"]), int(meta["to"])
            self.judge = F.Judge(meta, self.window["rect"], ("save",), self.window.get("follow"))
            self.truth = C.open_text(C.existing(folder / "bt_save_truth.jsonl"))
        self.judge.record_s, self.judge.clock_key = (self.t1 - self.t0) / 60.0, "g"  # (a replay: no wall clock)
        self.over = False
        self.curve = [0.0]  # missing item-seconds after each second compared

    def line(self, t, text):
        if self.over or t < self.t0 - LEAD:
            return
        if t > self.t1 + 4:
            self.end()
            return
        j = self.judge
        j.frame(json.loads(text))
        while j.wait and j.game.newest < j.wait[-1][0] + F.FULL_TICKS + 1:
            with reading("%s, the game's record" % self.name):
                more = next(self.truth, None)
            if more is None:
                break
            j.game.line(more)
        j.step()
        while j.secs >= len(self.curve):
            self.curve.append(round(sum(h["item_s"] for h in j.holes), 3))

    def end(self):
        if not self.over:
            self.over = True
            self.judge.step(finish=True)
            self.truth.close()

    def result(self, why="", stopped=False):
        """The judge's result; one that isn't of the whole record is INVALID, but for a hole that ended the replay."""
        self.end()
        r, want = self.judge.result(), (self.t1 - self.t0) / 60.0
        short = "" if stopped or r["seconds"] >= WHOLE * want else "only %.1f of %.1f s were compared" % (r["seconds"], want)
        if why or short:
            r["verdict"] = "INVALID"
        r.update(state=self.name, why=why or short or None, stopped=stopped, curve=self.curve, window=self.window.get("result"))
        return r


def step_of(text):
    """--step's value: None for the recording's own frames, else game ticks a drawn frame."""
    if text is None or str(text).strip() == "recorded":
        return None
    try:
        v = float(text)
    except ValueError:
        v = 0.0
    if not 0.1 <= v <= 3.0:
        raise argparse.ArgumentTypeError("recorded, or 0.1 to 3 game ticks a frame, not %r" % text)
    return v


def step_text(step):
    return "the recording's own frames" if step is None else "%g tick%s a frame (%.0f fps)" % (step, "" if step == 1 else "s", 60.0 / step)


def in_steps(frames, jobs, step):
    """A recording's .frames and .jobs as a client had them that draws a frame every `step` game ticks: each new frame hands over what had
    arrived by its time, never earlier; a job that ran from one recorded frame to another runs between the new frames of these moments."""
    if frames[:4] != b"F3DF" or len(frames) < 24:
        raise Bad("the recording's .frames is broken")
    rows = [struct.unpack_from("<Idi", frames, at) for at in range(8, len(frames) - 15, 16)]
    first = next((i for i, r in enumerate(rows) if r[2] > 0), None)
    if first is None or min(r[2] for r in rows) < 0:
        raise Bad("the recording's .frames is broken" if first is not None else "the recording handed nothing over")
    dt, t, new, routed = step / 60.0, 0.0, [], []
    for i, (_, delta, n) in enumerate(rows):
        if i > first:
            t += delta
        k = 0 if i <= first else max(0, math.ceil(t / dt - 1e-6))
        new.append(k)
        routed += [0] * (k + 1 - len(routed))
        routed[k] += n
    out = [frames[:8]] + [struct.pack("<Idi", k, dt, n) for k, n in enumerate(routed)]
    lines = []
    for line in jobs.splitlines():
        w = line.split()
        if len(w) >= 3 and 0 <= int(w[0]) < len(new):
            lines.append("%d %d %s" % (new[int(w[0])], new[min(int(w[1]), len(new) - 1)], w[2]))
    return b"".join(out), "\n".join(lines) + "\n"


def stream_for(rec, out, step):
    """The stream a replay plays at a step: the recording's own, or one in `out` with its frames made anew (the datagrams are the same)."""
    if step is None:
        return rec / "stream.bin"
    with reading(".frames, .jobs"):
        frames, jobs = in_steps((rec / "stream.bin.frames").read_bytes(), (rec / "stream.bin.jobs").read_text(encoding="utf-8"), step)
    to = out / "stream.bin"
    remove(to, str(to) + ".frames", str(to) + ".jobs")
    try:
        os.link(rec / "stream.bin", to)
    except OSError:  # (another drive)
        shutil.copy(rec / "stream.bin", to)
    (out / "stream.bin.frames").write_bytes(frames)
    (out / "stream.bin.jobs").write_text(jobs, newline="\n")
    return to


def off_step(r, step):
    """Why a result isn't one of the step asked for, or "" (too few frames, as after an early end at a certain hole, tell no mean)."""
    drawn = (r.get("step") or {}).get("mean")
    if step is None or drawn is None or r.get("frames", STEPS_MIN) < STEPS_MIN or abs(drawn - step) <= STEP_OFF * step:
        return ""
    return "the drawn moments went on by %.3f ticks a frame, not by the %g asked for" % (drawn, step)


def remove(*files):
    for f in files:
        for i in range(40):
            try:
                pathlib.Path(f).unlink(missing_ok=True)
                break
            except PermissionError:  # (Windows lets go of an ended program's files a moment later)
                if i == 39:
                    raise
                time.sleep(0.25)


def ports(n=2):
    s = [socket.socket(socket.AF_INET, socket.SOCK_DGRAM) for _ in range(n)]
    for x in s:
        x.bind(("127.0.0.1", 0))
    got = [x.getsockname()[1] for x in s]
    for x in s:
        x.close()
    return got


def asked(path):
    """What the client's hello asks the bridge for (the first of a sends log), without the names of player and session."""
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                for m in json.loads(line).get("c") or []:
                    if m.get("t") == "hello":
                        return {k: v for k, v in m.items() if k not in ("sid", "pn")}
    except (OSError, ValueError):
        pass
    return None


def asked_again(path):
    """How often the client of a sends log asked for chunks (or everything) again; None without a log."""
    try:
        with open(path, encoding="utf-8") as f:
            return sum((json.loads(line).get("s") or {}).get("resync", 0) for line in f if line.endswith("\n"))
    except (OSError, ValueError):
        return None


def copies(folder):
    """{(cx, cy): change count} of a folder of chunk copies (chunk_disk_cache.gd, .zchk); None where this Python can't unpack them."""
    if zstandard is None:
        return None
    have = {}
    for f in sorted(pathlib.Path(folder).glob("*.zchk")):
        with reading(f):
            have.update(_copies_in(f.read_bytes()))
    return have


def _copies_in(b):
    _, _, block, size = struct.unpack_from("<4I", b)
    if not block:
        raise ValueError("no block size")
    n, have = size // block + 1, {}  # (Godot's compressed file: the blocks' sizes, then the blocks)
    at, d = 16 + 4 * n, b""
    for part in struct.unpack_from("<%dI" % n, b, 16):
        if len(d) >= size:
            break
        d += zstandard.ZstdDecompressor().decompress(b[at:at + part], max_output_size=block)
        at += part
    p = 26
    for _ in range(struct.unpack_from("<H", d, 22)[0]):
        cx, cy, rv, _, _, tiles, width, ents, xi, xt = struct.unpack_from("<iiIIIHBIII", d, p)
        have[(cx, cy)] = rv
        p += 35 + tiles * 4 + ents * width + xi * 4 + xt
    if p > len(d):
        raise ValueError("cut off")
    return have


def chunks_of(rec):
    """What a recording says of its chunks: {whole: came with their contents, same: only named unchanged, held: of those, in chunks/ with that
    change count or whole earlier in the stream, missing: [[cx, cy, count]], copies: chunks in chunks/}. held, missing and copies are None where the copies can't be unpacked."""
    rec, have, whole, same, lost = pathlib.Path(rec), copies(pathlib.Path(rec) / "chunks" / "s1"), {}, {}, {}
    with reading("stream.bin"):
        data, at = (rec / "stream.bin").read_bytes(), 0
    while at + 16 <= len(data):
        n = struct.unpack_from("<I", data, at)[0]
        try:
            msgs = protocol.split_datagram(data[at + 16:at + 16 + n])
        except ValueError:
            msgs = []
        at += 16 + n
        for m in msgs:
            if m.get("t") != "chunk":
                continue
            c = (m["cx"], m["cy"])
            if "same" not in m:
                whole[c] = m.get("rv")
                continue
            same[c] = m["same"]
            if c not in whole and have is not None and have.get(c) != m["same"]:
                lost[c] = m["same"]
    return {"whole": len(whole), "same": len(same), "copies": None if have is None else len(have), "held": None if have is None else len(same) - len(lost),
            "missing": None if have is None else sorted([*c, v] for c, v in lost.items())}


def user_folder(out):
    """(folder for APPDATA, Zenith's user folder in it) of a replay's client, emptied: what an earlier run left there (chunk copies, map, far
    views) would be drawn as this one's. Only the packs an earlier try found clean stay known, as a replay that checks them is none."""
    root = pathlib.Path(out) / "user"
    home, aside = root / "Godot" / "app_userdata" / "Zenith", pathlib.Path(out) / KNOWN_PACKS
    safe_delete.remove_tree(aside)
    if (home / KNOWN_PACKS).is_dir():
        shutil.copytree(home / KNOWN_PACKS, aside)
    if not drop(root):
        raise Bad("the user folder of an earlier run is still in use: %s" % root)
    home.mkdir(parents=True)
    if aside.is_dir():
        shutil.copytree(aside, home / KNOWN_PACKS)
        safe_delete.remove_tree(aside)
    return root, home


def commit(tree):
    """The commit a checkout stands on, "+changes" behind it if its files aren't that commit's; "unknown" where git can't say."""
    try:
        at, changed = (subprocess.run(["git", "-C", str(tree), *a], capture_output=True, text=True, timeout=60, creationflags=NOWIN)
                       for a in (("rev-parse", "HEAD"), ("status", "--porcelain", "--untracked-files=no")))
    except (OSError, subprocess.SubprocessError):
        return "unknown"
    return "unknown" if at.returncode or changed.returncode else at.stdout.strip() + ("+changes" if changed.stdout.strip() else "")


class OneStart:
    """Lets one client of this PC's replays start at a time, until it is past its model packs: several checking and unpacking them at once
    (they share the unpacked ones, --pack-cache) hold each other up."""

    def __init__(self):
        self.file = None

    def take(self, limit=600.0):
        t0, f = time.time(), open(pathlib.Path(tempfile.gettempdir()) / "zenith-quick-belts-start.lock", "a+b")
        while True:
            try:
                if os.name == "nt":
                    import msvcrt
                    f.seek(0)
                    msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
                else:
                    import fcntl
                    fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                self.file = f
                return
            except OSError:
                if time.time() - t0 > limit:
                    f.close()
                    raise Bad("another replay's start held this one up for %.0f s" % limit)
                time.sleep(0.2)

    def let_go(self):
        if self.file:
            self.file.close()  # (which ends the lock)
            self.file = None


def packs_open(lines, was=(0, 0)):
    """(packs whose check or unpacking began, that ended) in a client's lines, added to `was`."""
    began = sum(line.startswith("[models]") and (": being checked for" in line or ", being unpacked into" in line) for line in lines)
    ended = sum(line.startswith("[models]") and ("): checked" in line or ") unpacked: " in line or " left out: " in line) for line in lines)
    return was[0] + began, was[1] + ended


def starters():
    """[process id] of the shells and Pythons this one was started from, nearest first, up to the first program of another kind."""
    table, out, pid = {p: (parent, exe.lower()) for p, parent, exe in owner_game.processes()}, [], os.getpid()
    while pid in table:
        pid = table[pid][0]
        if pid in out or table.get(pid, (0, ""))[1] not in SHELLS:
            break
        out.append(pid)
    return out


def end_with_starter():
    """This program ends as soon as one of those it was started from does (a batch cancelled: Windows leaves the rest of it running), and its
    clients with it (their job ends when this one does)."""
    if os.name != "nt":
        return
    import ctypes
    from ctypes import wintypes as wt
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.OpenProcess.restype = wt.HANDLE
    k.GetProcessTimes.argtypes = [wt.HANDLE] + [ctypes.POINTER(ctypes.c_uint64)] * 4
    k.WaitForMultipleObjects.argtypes = [wt.DWORD, ctypes.POINTER(wt.HANDLE), wt.BOOL, wt.DWORD]
    k.GetCurrentProcess.restype = wt.HANDLE

    def born(h):
        t = [ctypes.c_uint64() for _ in range(4)]
        return t[0].value if k.GetProcessTimes(h, *map(ctypes.byref, t)) else 0
    held, last = [], born(k.GetCurrentProcess())
    for pid in starters()[:16]:
        h = k.OpenProcess(0x101000, False, pid)  # (wait for it, limited information)
        if not h or born(h) > last:
            break  # (gone before, its number another program's now)
        held.append(h)
        last = born(h)
    if not held:
        return

    def wait():
        k.WaitForMultipleObjects(len(held), (wt.HANDLE * len(held))(*held), False, 0xFFFFFFFF)
        print("the program that started this replay has ended: the replay ends too", flush=True)
        os._exit(2)
    threading.Thread(target=wait, daemon=True).start()


def too_big(out, states, most=None):
    """Why a replay has written too much, naming its largest file; "" while it hasn't."""
    most = (MOST * max(2, states) // 2) if most is None else most
    size = {f.name: f.stat().st_size for f in pathlib.Path(out).iterdir() if f.is_file()}
    if sum(size.values()) <= most:
        return ""
    name = max(size, key=size.get)
    return "it wrote more than %.1f GB: %s has %.1f GB" % (most / 2 ** 30, name, size[name] / 2 ** 30)


def replay(tree, recording, names, out, flags=(), numbers=True, profile=None, keep=False, stop=None, start=None, begun=None, loose=False, left=None, step=STEP):
    """[result of each state] of one replay of `recording` by the client in `tree`, a frame every `step` game ticks (None: the recording's own). numbers: to the end of the records, else a state is
    over at its first certain hole. begun(process): called as it starts. flags: client switches. stop(states): asked twice a second, true ends the replay there.
    The client gets the recording's own chunk copies and a user folder of its own with nothing in it. loose: replay a recording that lacks
    chunks too, every result INVALID. left(folder): puts files into that user folder first (for a test: they must not matter)."""
    rec, out, tree = pathlib.Path(recording), pathlib.Path(out), pathlib.Path(tree).resolve()
    states = sorted((State(rec / "states" / n) for n in names), key=lambda s: s.t0)
    godot = check.godot_path()
    if not godot:
        raise Bad("no Godot 4.8")
    plain = pathlib.Path(str(godot).replace("_console.exe", ".exe"))
    godot = plain if plain.is_file() else godot  # (the console one starts the other as a child, which a kill leaves running)
    if not (tree / "client" / ".godot" / "global_script_class_cache.cfg").exists():
        raise Bad("%s was never imported: godot --headless --audio-driver Dummy --log-file <file> --path %s --import" % (tree, tree / "client"))
    for f in ("stream.bin", "stream.bin.frames", "stream.bin.jobs", "settings.cfg"):
        if not (rec / f).is_file():
            raise Bad("the recording has no %s" % f)
    held = chunks_of(rec)
    words, lacking = whole_or_not(rec, held)
    if lacking and not loose:
        raise Bad(REFUSED % words)
    if "--belt-replay-chunks" not in (tree / "client" / "scripts" / "switches.gd").read_text(encoding="utf-8"):
        raise Bad("%s doesn't know --belt-replay-chunks: it would take the chunk copies another run left in the user folder" % tree.name)
    out.mkdir(parents=True, exist_ok=True)
    out = out.resolve()
    chunks = rec / "chunks"
    if not chunks.is_dir():
        chunks = out / "no-chunks"  # (an empty one: without the switch the client would read the user folder's)
        chunks.mkdir(exist_ok=True)
    appdata, home = user_folder(out)
    if left:
        left(home)
    made = {"recording": str(rec), "chunk_folder": str(chunks), "chunk_files": len(list(chunks.glob("s*/*.zchk"))), "chunk_copies": held["copies"], "chunks": words, "commit": commit(tree), "step": step or "recorded",
            "library": library_text(tree)}
    stream = stream_for(rec, out, step)
    shutil.copy(rec / "settings.cfg", out / "settings.cfg")
    cmdfile, log, said = out / "cmd.txt", out / "draw.jsonl", out / "client.txt"
    remove(log, str(log) + ".rw.bin", said, out / "sends.jsonl", out / "judged.json")  # (an earlier run's lines would be judged as this one's)
    cmdfile.write_text("log\ton\n", newline="\n")  # (on until the client has said a tick: the first state may begin a second later)
    r = [s.window["rect"] for s in states]
    box = "%d,%d,%d,%d" % (min(v[0] for v in r), min(v[1] for v in r), max(v[2] for v in r), max(v[3] for v in r))
    a, b = ports()
    where = [] if profile is None else ["--models-dir=%s" % (profile / "models-zenith").as_posix(), "--pack-cache=%s" % (profile / "model-packs").as_posix()]
    cmd = [godot, "--headless", "--fixed-fps", "60", "--path", tree / "client", "--audio-driver", "Dummy", "--log-file", out / "godot.log", "--",
           "--factorio-port=%d" % a, "--port=%d" % b, "--settings-file=%s" % (out / "settings.cfg").as_posix(), *where, "--addons=", "--sky=@0", "--server-first=off",
           "--belt-truth-log=%s" % log.as_posix(), "--belt-truth-rect=%s" % box, "--belt-truth-cmd=%s" % cmdfile.as_posix(),
           "--belt-replay=%s" % stream.as_posix(), "--belt-replay-log=%s" % (out / "sends.jsonl").as_posix(),
           "--belt-replay-chunks=%s" % chunks.as_posix(),
           "--belt-replay-fps=60", "--belt-replay-pace=fast", *flags]
    if "--belt-replay-end" in (tree / "client" / "scripts" / "switches.gd").read_text(encoding="utf-8"):
        cmd.insert(cmd.index("--belt-replay-pace=fast"), "--belt-replay-end=%d" % NO_STREAM)
    t0, on, tick, why, cut, played, packs = time.time(), True, 0, "", False, None, (0, 0)
    drawn, told = F.Tail(log), F.Tail(said)
    job, sized = stop_on.Tree(kill_on_close=True), 0.0
    with open(said, "wb") as f:
        p = subprocess.Popen([str(c) for c in cmd], stdin=subprocess.DEVNULL, stdout=f, stderr=subprocess.STDOUT, env=dict(os.environ, APPDATA=str(appdata), XDG_DATA_HOME=str(appdata)), **job.popen_args(NOWIN))
    job.add(p)
    job.resume()
    if begun:
        begun(p)
    try:
        while True:
            ended = p.poll() is not None
            fresh = 0
            news = list(told.lines())
            packs = packs_open(news, packs)
            if packs[0]:  # (no replay to judge; but the client has to live until the answers are stored, then the next start has them)
                if packs[1] >= packs[0] or ended or time.time() - t0 > 120:
                    why = CHECKED
                    break
                time.sleep(0.3)
                continue
            if start and (tick or ended):  # (the game's first tick comes long after the packs)
                start.let_go()
            for line in news:
                m = re.match(r"tick (\d+)", line)
                tick = max(tick, int(m[1])) if m else tick
                if "[belt-replay] done" in line:
                    played = time.time()  # (every datagram handed over: what is drawn after this has no game behind it)
                if tick and not played and not why and line.startswith("Waiting for Factorio"):
                    why = LOST
                if "SCRIPT ERROR" in line and not why:
                    why = "the client had a script error: " + line.strip()[:160]
            for line in drawn.lines():
                i = line.rfind('"t":')
                if i < 0 or '"k"' not in line:
                    continue
                at = re.match(r"[-\d.]+", line[i + 4:])
                if not at:
                    why = "a broken line in %s (is its drive full?)" % log.name
                    break
                t = float(at[0])
                tick, fresh = max(tick, int(t)), fresh + 1
                for s in states:
                    s.line(t, line)
                    if not numbers and s.judge.sure is not None:
                        s.end()
            left = [s for s in states if not s.over]
            if not left or tick > left[-1].t1 + 4 or why or (cut := bool(stop and stop(states))):
                break
            want = any(s.t0 - LOG_LEAD <= tick for s in left)
            if tick and want != on:  # (between two states it is off: the log is 0.1 MB a tick)
                on = want
                with open(cmdfile, "a", newline="\n") as f:
                    f.write("log\t%s\n" % ("on" if on else "off"))
            if ended and not fresh or played and time.time() - played > 5.0:
                break  # (a record that isn't whole then is INVALID)
            if time.time() - sized > 2.0:
                sized, why = time.time(), too_big(out, len(states))
                if why:
                    break
            if time.time() - t0 > LIMIT:
                why = "no end within %.0f s" % LIMIT
                break
            time.sleep(0.05 if fresh else 0.3)
    finally:
        if p.poll() is None:
            p.kill()
            p.wait(20)
        job.close()
    if not why and any(s.judge.last_t is None and tick > s.t1 for s in states):
        why = "a state was over before the client wrote its log"
    asks = [asked_again(out / "sends.jsonl"), asked_again(rec / "stream.bin.sends.jsonl")]
    why = why or never_came(asks, lacking)
    res = [s.result(why, stopped=cut or not numbers and s.judge.sure is not None) for s in states]
    for x in res:
        x["step_asked"], x["chunk_asks"] = made["step"], asks
        if not why and not x["why"] and off_step(x, step):
            x["verdict"], x["why"] = "INVALID", off_step(x, step)
    if any(x["verdict"] == "INVALID" for x in res) and not why:
        err = [x for x in said.read_text(encoding="utf-8", errors="replace").splitlines() if "ERROR" in x or "aborting" in x][:1]
        for x in res:
            x["why"] = (x["why"] or "") + (" (%s)" % err[0][:200] if err else "")
    then, now = asked(rec / "stream.bin.sends.jsonl"), asked(out / "sends.jsonl")
    other = sorted(k for k in set(then or {}) | set(now or {}) if (then or {}).get(k) != (now or {}).get(k)) if then and now else []
    for x in res:
        x["asks"], x["s"], x["made"] = other, round(time.time() - t0, 1), made
        if lacking:
            x["loose"], x["verdict"], x["why"] = x["verdict"], "INVALID", LOOSE % words + (": " + x["why"] if x["why"] else "")
    (out / "judged.json").write_text(json.dumps(res, indent=1, default=str))
    if not keep:  # (0.4 GB a state)
        remove(log)
    return res


def never_came(asks, lacking):
    """Why a replay lacks a chunk, or "". asks: how often its client asked for chunks again, and the recorded one (None: no log of it)."""
    if asks[0] is None:
        return "no log of what the client asked for"
    return NO_CHUNKS % asks[0] if not lacking and asks[0] > (asks[1] or 0) else ""


def library_text(tree):
    """The belt library a checkout's client loads, in a few words."""
    facts = belt_truth_release.library_facts(tree)
    return "none" if facts is None else "%s, %s" % (facts["sha256"][:16], "the committed one" if facts["committed"] else "built here")


def whole_or_not(rec, c=None):
    """(sentence, whether it can't be replayed): whether a recording holds every chunk its stream names. c: chunks_of(rec), if it was asked."""
    if not (pathlib.Path(rec) / "chunks").is_dir():
        return "the recording has no chunk copies (chunks/): what its client had already isn't in the stream", True
    c = c or chunks_of(rec)
    if c["held"] is None:
        return "SKIPPED: %d chunks whole, %d named unchanged, not checked against its copies (this Python has no zstandard)" % (c["whole"], c["same"]), True
    text = "%d chunks whole, %d named unchanged, %d of these held" % (c["whole"], c["same"], c["held"])
    return text + ("; missing (chunk x, y, change count): %s" % c["missing"] if c["missing"] else ""), bool(c["missing"])


def record(run, stream, to, names=None, chunks=None):
    """A recording from a kept release run (`run`) and the stream its client wrote; the states judged there, the window's own numbers beside them.
    chunks: a folder with the chunks/ that client had at its start; without one it had none. Bad if the stream names chunks that aren't there."""
    run, stream, to = pathlib.Path(run), pathlib.Path(stream), pathlib.Path(to)
    done = {s["state"]: s for s in json.loads((run / "release.json").read_text(encoding="utf-8"))["states"]}
    to.mkdir(parents=True)
    for end in ("", ".frames", ".jobs", ".sends.jsonl"):
        shutil.copy(str(stream) + end, to / ("stream.bin" + end))
    shutil.copy(run / "start" / "settings.cfg", to / "settings.cfg")
    if chunks:
        shutil.copytree(pathlib.Path(chunks) / "chunks", to / "chunks")
    else:
        (to / "chunks" / "s1").mkdir(parents=True)
    for n in names or done:
        d, info = to / "states" / n, json.loads((run / n / "run.json").read_text(encoding="utf-8"))
        d.mkdir(parents=True)
        shutil.copy(run / n / "bt_save_lanes.json", d / "bt_save_lanes.json")
        with open(run / n / "bt_save_truth.jsonl", "rb") as f, gzip.open(d / "bt_save_truth.jsonl.gz", "wb", 6) as g:
            shutil.copyfileobj(f, g)
        box = (info.get("station_follow") or {}).get("save")
        r = done[n]
        (d / "window.json").write_text(json.dumps({
            "rect": info["rects"]["save"], "follow": min(box) if isinstance(box, list) else box or None, "level": r.get("level"), "ups": r.get("ups"),
            "result": {k: r[k] for k in ("verdict", "item_s_min", "holes_min", "largest", "full_tiles", "frames", "seconds")}}, indent=1) + "\n")
    said, bad = whole_or_not(to)
    if bad:
        raise Bad("%s: %s" % (to.name, said))
    return to


def without(data, units):
    """A recorded stream with nothing in its belt updates about the belts `units`: the same datagrams, the same frames."""
    out, at, dropped = [], 0, 0

    def rest(field, flat):
        if field == "sl":
            kept, i = [], 0
            while i + 2 < len(flat):
                n = 3 + 4 * flat[i + 2]
                if protocol.lane_pair(flat[i])[0] not in units:
                    kept += flat[i:i + n]
                i += n
            return kept
        n = protocol.PF_STRIDE if field == "pf" else protocol.BS_STRIDE[field]
        return [v for i in range(0, len(flat), n) if protocol.lane_pair(flat[i])[0] not in units for v in flat[i:i + n]]
    while at + 16 <= len(data):
        size = struct.unpack_from("<I", data, at)[0]
        if at + 16 + size > len(data):  # (the recording ended in the middle of its last datagram)
            break
        head, packet, at = data[at + 4:at + 16], data[at + 16:at + 16 + size], at + 16 + size
        if packet[:1] == bytes((protocol.WIRE_MAGIC,)):
            new, p = [packet[:2]], 2
            while p < len(packet):
                kind, flags, n = struct.unpack_from("<BBI", packet, p)
                frame, p = packet[p:p + 6 + n], p + 6 + n
                if kind == protocol.KIND_BS and not flags & protocol.FLAG_RELIABLE:
                    msg = protocol._decode_bs(frame, 6, len(frame), flags, packet[1])
                    for f in ("lm", "sl", "ew", "sh", "pc", "pu", "dl", "pf"):
                        kept = rest(f, msg.get(f) or [])
                        dropped += len(msg.get(f) or []) != len(kept)
                        msg[f] = kept
                    frame = protocol.encode_frame(kind, protocol._bs_body(msg, version=packet[1]), flags)
                new.append(frame)
            packet = b"".join(new)
        out += [struct.pack("<I", len(packet)), head, packet]
    return b"".join(out) + data[at:], dropped


STATES = ("1/fresh", "3/walk")  # without --states: about a minute, side by side
SAME = 0.10                      # of the larger: what two clients may differ by and still be called the same (repeats differed by up to 5 %)
BACK_SAME = 0.10                 # the same for the backward steps of drawn items
CLEAR = 12                       # s compared of both sides before a comparison may end early, with one at least 1.5 times the other


def clear(a, b):
    """Whether two curves of missing item-seconds already say who is worse: far apart now and 5 s ago, the same way round."""
    def apart(n):
        lo, hi = sorted((a[n], b[n]))
        return 0 if hi < 1.5 * lo + n / 6.0 else (1 if a[n] > b[n] else -1)  # (n / 6: 10 item-seconds a minute)
    n = min(len(a), len(b)) - 1
    return n >= CLEAR and apart(n) != 0 and apart(n) == apart(n - 5)


def together(mine, other):
    """stop() for replay(): both sides write their curves, and end when every state is over or clear."""
    def stop(states):
        part = pathlib.Path(str(mine) + ".part")
        part.write_text(json.dumps({s.name: s.curve for s in states}))
        try:
            part.replace(mine)
            theirs = json.loads(pathlib.Path(other).read_text())
        except (OSError, ValueError):  # (being replaced, or not begun)
            return False
        return all(clear(s.curve, theirs.get(s.name, [])) for s in states)
    return stop


def one(job):
    tree, rec, names, out, flags, numbers, profile, keep, curves, loose, step = job
    start = OneStart()
    try:
        for _ in range(3):  # (a client that gave up, or one that had its model packs to check first, is no result: once more)
            if not start.file:
                start.take()
            got = replay(tree, rec, names, out, flags, numbers, profile, keep, together(*curves) if curves else None, start, loose=loose, step=step)
            if got[0]["why"] not in (LOST, CHECKED):
                break
        return got
    except (Bad, *BROKEN) as e:
        return [{"state": n, "verdict": "INVALID", "why": str(e), "stopped": False, "curve": [0.0], "s": 0.0, "asks": []} for n in names]
    finally:
        start.let_go()


def said(r, what):
    if r["verdict"] == "INVALID":
        head = ["%s: INVALID: %s" % (what, r["why"])]
        if r.get("loose") in ("PASS", "FAIL"):  # (asked for: something to look at, never a result)
            head += ["  not a result: " + line.strip() for line in F.text(dict(r, verdict=r["loose"]))]
        return head
    lines = F.text(r, what)
    if r["stopped"]:
        lines[0] += " (stopped early)"
    if (r.get("chunk_asks") or [0])[0]:
        lines.append("  this client asked for chunks again %d times, the recorded one %s: what it draws may lack them" % (
            r["chunk_asks"][0], "?" if r["chunk_asks"][1] is None else r["chunk_asks"][1]))
    if r["asks"]:
        lines.append("  this client asks the bridge for other things than the recorded one (%s): the recording can't answer that" % ", ".join(r["asks"]))
    return lines


def against(a, b):
    """(words, code) for one state on two sides."""
    if a.get("step_asked") != b.get("step_asked"):
        return "INVALID: A was drawn at %s ticks a frame, B at %s" % (a.get("step_asked"), b.get("step_asked")), 2
    bad = [x for x in (a, b) if x["verdict"] in ("INVALID", "NOT RUN")]
    if bad:
        return "%s: %s" % (bad[0]["verdict"], bad[0]["why"] or "no full lane in view"), 2
    # (a hole stays FAIL in a run that didn't show the belts; such a side must not win. A side ended early on purpose is never whole.)
    part = [x["invalid"] for x in (a, b) if x.get("invalid") and not x["stopped"]]
    if part:
        return "INVALID: %s" % part[0], 2
    n = min(len(a["curve"]), len(b["curve"])) - 1
    if n < 1:
        return "NOT RUN: 0 compared", 2
    va, vb = (60.0 * x["curve"][n] / n if a["stopped"] or b["stopped"] else x["item_s_min"] for x in (a, b))
    if abs(va - vb) <= max(SAME * max(va, vb), 1.0):
        how, code = "no difference", 0
    else:
        how, code = ("B worse", 1) if vb > va else ("B better", 0)
    words = "missing item-seconds a minute A %.0f, B %.0f%s: %s" % (va, vb, " (stopped early, after %d s)" % n if a["stopped"] or b["stopped"] else "", how)
    ja, jb = a.get("back_min"), b.get("back_min")
    if ja is None or jb is None:
        return words + "; backward steps NOT RUN", 2
    if jb > ja * (1.0 + BACK_SAME) + 60:  # (holes filled by items that jump about are no better belt)
        jumps, code = "B WORSE", 1
    else:
        jumps = "B better" if jb < ja * (1.0 - BACK_SAME) - 60 else "no difference"
    return words + "; backward steps a minute A %d, B %d: %s" % (ja, jb, jumps), code


# A piece of 1/fresh with full lanes and no hole, and a belt in it: what --prove is played with.
PROOF = ("1/fresh", (-70.0, -40.0, -46.0, -32.0), 2691)


def made_text(made):
    return "commit %s, belt library %s, %s chunk copies of %s" % (made["commit"], made["library"], made["chunk_copies"], made["chunk_folder"])


def prove(tree, fixtures, profile, jobs):
    """Whether the tool says PASS, FAIL and INVALID when it should: a piece without holes as it is, with one belt left out of the stream, and
    with a recording that ends too soon."""
    (rec, _, state), box, unit = PROOF[0].partition("/"), PROOF[1], PROOF[2]
    source = fixtures / ("window-" + rec)
    words, lacking = whole_or_not(source)
    if lacking:
        print("INVALID: %s: %s" % (source.name, words))
        return 2
    tmp, bad = temp_folder("quick-belts-proof-"), 0
    whole = (source / "stream.bin").read_bytes()
    lacking, dropped = without(whole, {unit})
    cases = [("nothing changed", whole, "PASS"), ("belt %d left out of %d updates" % (unit, dropped), lacking, "FAIL"),
             ("the recording ends in the middle", whole[:len(whole) // 8], "INVALID")]
    try:
        todo = []
        for i, (_, data, _) in enumerate(cases):
            to = tmp / str(i)
            shutil.copytree(source / "states" / state, to / "states" / state)
            for f in ("stream.bin.frames", "stream.bin.jobs", "settings.cfg"):
                shutil.copy(source / f, to / f)
            shutil.copytree(source / "chunks", to / "chunks")
            (to / "stream.bin").write_bytes(data)
            (to / "states" / state / "window.json").write_text(json.dumps({"rect": box}))
            todo.append((tree, to, [state], tmp / ("out%d" % i), [], True, profile, False, None, False, STEP))
        with concurrent.futures.ProcessPoolExecutor(max(1, jobs)) as ex:
            for (what, _, want), got in zip(cases, ex.map(one, todo)):
                ok = got[0]["verdict"] == want and (want != "FAIL" or dropped)
                bad += not ok
                print("%s %s\n       %s" % ("seen  " if ok else "MISSED", what, said(got[0], state)[0]), flush=True)
    finally:
        if bad:
            print("the runs' files, until the next --prove: %s" % tmp)
        else:
            end_temp(tmp)
    print("quick_belts client --prove: %s" % ("everything seen" if not bad else "%d MISSED" % bad))
    return 1 if bad else 0


def main(argv, root, fixtures):
    try:
        return _main(argv, root, fixtures)
    except (Bad, concurrent.futures.BrokenExecutor) as e:
        print("INVALID: %s" % (e if isinstance(e, Bad) else "a replay's process ended by itself (%s)" % e))
        return 2


def checked(rec):
    """whole_or_not() of a recording to be replayed or checked; a damaged one is a no as well."""
    try:
        return whole_or_not(rec)
    except Bad as e:
        return str(e), True


def _main(argv, root, fixtures):
    ap = argparse.ArgumentParser(prog="quick_belts.py client", description=__doc__.split("\n\n")[0])
    ap.add_argument("compare", nargs="*", help="compare <A> <B>, each a checkout and client switches in one word; or chunks <recording folder> ...: whether they hold every chunk")
    ap.add_argument("--tree", default=str(root))
    ap.add_argument("--flag", action="append", default=[], help="a client switch (compare: for both)")
    ap.add_argument("--states", default=",".join(STATES), help="<recording>/<state>, commas between; the recordings are belt-fixtures/window-<n>")
    ap.add_argument("--numbers", action="store_true", help="play every state to its end")
    ap.add_argument("--step", type=lambda t: [step_of(x) for x in t.split(",")], default=[STEP],
                    help="game ticks a drawn frame: 1 (default, 60 fps), or several with commas between (a replay for each), or `recorded`")
    ap.add_argument("--jobs", type=int, default=6, help="replays at a time")
    ap.add_argument("--profile", default="", help="folder with models-zenith and model-packs (default: art-src/test-profile beside the recordings)")
    ap.add_argument("--out", default="", help="keep the runs' files here, without what the client drew frame for frame (draw.jsonl, 0.4 GB a state)")
    ap.add_argument("--keep", action="store_true", help="with --out: keep draw.jsonl too")
    ap.add_argument("--without-chunks", action="store_true", help="replay a recording that lacks chunk copies all the same: figures to look at, every result INVALID")
    ap.add_argument("--prove", action="store_true", help="checks the tool itself: it must say PASS, FAIL and INVALID when it should")
    a = ap.parse_args(argv)
    end_with_starter()
    if a.compare and a.compare[0] == "chunks":
        got = [(x, *checked(x)) for x in a.compare[1:]]
        print("\n".join("%s %s: %s" % ("SKIPPED" if text.startswith("SKIPPED") else "INVALID" if bad else "OK", x, text) for x, text, bad in got))
        return 2 if not got or any(g[2] for g in got) else 0
    if a.compare and (a.compare[0] != "compare" or len(a.compare) != 3):
        ap.error("compare takes two sides: compare \"<checkout> [switches]\" \"<checkout> [switches]\"")
    sides = [shlex.split(x) for x in a.compare[1:]] or [[a.tree]]
    sides = [(pathlib.Path(root if x[0] == "." else x[0]).resolve(), [*a.flag, *x[1:]]) for x in sides]
    for tree, _ in sides:
        old = belt_truth_release.stale_library(tree)
        if old:
            print("INVALID: %s: %s" % (tree.name, old))
            return 2
    profile = pathlib.Path(a.profile or fixtures.parent / "test-profile")
    if not (profile / "models-zenith").is_dir():
        print("INVALID: no Zenith model pack in %s" % profile)
        return 2
    if a.prove:
        return prove(sides[0][0], fixtures, profile, a.jobs)
    byrec = {}
    for x in a.states.split(","):
        n, _, name = x.strip().partition("/")
        rec = fixtures / ("window-" + n)
        if not (rec / "states" / name / "window.json").is_file():
            print("INVALID: no recording %s with a state %s" % (rec, name))
            return 2
        byrec.setdefault(rec, []).append(name)
    for rec in byrec:
        words, lacking = checked(rec)
        print("%s: %s" % (rec, words), flush=True)
        if lacking and not a.without_chunks:
            print("INVALID: %s" % REFUSED % words)
            return 2
    out, t0, code, jobs = pathlib.Path(a.out) if a.out else temp_folder("quick-belts-client-"), time.time(), 0, []
    out.mkdir(parents=True, exist_ok=True)
    for (rec, names), step in itertools.product(byrec.items(), a.step):
        called = rec.name + ("" if len(a.step) == 1 else "-step-%s" % (step or "recorded"))
        curves = [out / ("%s-%s.json" % (x, called)) for x in "AB"]
        for f in curves:
            f.unlink(missing_ok=True)
        for i, (tree, flags) in enumerate(sides):
            jobs.append((tree, rec, names, out / ("%s-%s" % ("AB"[i], called)), flags, a.numbers or len(sides) == 2, profile, bool(a.out and a.keep),
                         (curves[i], curves[1 - i]) if len(sides) == 2 and not a.numbers else None, a.without_chunks, step))
    try:
        with concurrent.futures.ProcessPoolExecutor(max(1, a.jobs), initializer=end_with_starter) as ex:
            got = list(ex.map(one, jobs))
    finally:
        if not a.out:
            end_temp(out)
    for i in range(0, len(jobs), len(sides)):
        for r in got[i]:
            what = "%s/%s at %s" % (jobs[i][1].name[7:], r["state"], step_text(jobs[i][-1]))
            if len(sides) == 2:
                other = next(x for x in got[i + 1] if x["state"] == r["state"])
                words, c = against(r, other)
                print("%s: %s" % (what, words), flush=True)
                for side, x in (("A", r), ("B", other)):
                    print("  " + "\n  ".join(said(x, side)[:3]))
            else:
                c = {"PASS": 0, "FAIL": 1}.get(r["verdict"], 2)
                print("\n".join(said(r, what)), flush=True)
            for x in {id(g): g for g in ([r, other] if len(sides) == 2 else [r])}.values():
                if x.get("made"):
                    print("  " + made_text(x["made"]))
            code = 2 if 2 in (code, c) else max(code, c)
    print("quick_belts client: %s in %.0f s" % ((("B NO WORSE", "B WORSE", "COULD NOT TELL") if len(sides) == 2 else ("PASS", "FAIL", "INVALID"))[code], time.time() - t0))
    return code
