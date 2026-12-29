#!/usr/bin/env python3
"""Which bridge_world slices run which of the mod's functions, so that a small change runs only the slices it can reach.

    python tools/mod_tests/bridge_cover.py            record it again into bridge_cover.json: every slice (plain: the binary run
                                                      calls the same functions but for the frames), with a hook on every call
                                                      (12 shards, 3 at once, 5 to 10 minutes; one by one: --record <0 to 11>
                                                      <file>, then --write <the 12 files>)
    python tools/mod_tests/bridge_cover.py --changed  the slices the changes since main can reach, and why

check.py asks parts_for() for a run that isn't --done or --all; those run every slice, so a map that has grown old can hide
nothing from a finished change. A changed line counts for the slices that ran the innermost recorded function round it; a
file's own constant (`local X = 5`) for those that ran a function naming it; a whole new function for none, because what
calls it changed too. Everything runs (None) when that can't be told: another line outside every recorded function (a table
of options), a file the map doesn't have, the fake Factorio, the harness or the protocol. Recorded with the map: each mod
file's git blob, to find a changed line's old place, and each slice's, because a slice changed since then always runs.
"""
from __future__ import annotations

import concurrent.futures
import difflib
import hashlib
import json
import pathlib
import re
import subprocess
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
MAP = HERE / "bridge_cover.json"
MOD = "mod/factorio-3d-bridge/"
SLICES = "tools/mod_tests/bridge_world/"
NOT_LOADED = {"data.lua", "data-final-fixes.lua", "settings.lua"}  # other stages' files: only a slice that names one reads it
EVERYTHING = {"tools/mod_tests/fake_factorio.lua", "tools/mod_tests/bridge_harness.py", "tools/mod_tests/test_bridge.py", "tools/protocol.py"}
SHARDS, AT_ONCE = 12, 3

# (Weak: the hook must not keep the closures it saw, nor this process the worlds they are from.)
HOOK = """
local add = ...
local info = debug.getinfo
local seen = setmetatable({}, { __mode = "k" })
debug.sethook(function()
  local f = info(2, "f").func
  if not seen[f] then
    seen[f] = true
    local s = info(f, "S")
    if s.what == "Lua" and s.source:find("factorio-3d-bridge", 1, true) then
      add(s.source:match("[^/\\\\]*$") .. "|" .. s.linedefined .. "|" .. s.lastlinedefined)
    end
  end
end, "c")
function F_cover_again() -- (the next slice goes on in this world: what it calls counts for it too)
  for f in next, seen do
    seen[f] = nil
  end
end
"""


def text_of(path: pathlib.Path) -> str:
    return path.read_bytes().decode("utf-8", "replace").replace("\r\n", "\n")


def blob_of(text: str) -> str:
    data = text.encode("utf-8")
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()


def old_text(blob: str) -> str | None:
    got = subprocess.run(["git", "cat-file", "blob", blob], cwd=ROOT, capture_output=True)
    return got.stdout.decode("utf-8", "replace") if got.returncode == 0 else None


# --- which slices ---------------------------------------------------------------------------------------------------

def _hunks(old: list[str], new: list[str]) -> list[tuple[int, int, int, int]]:
    """The changed ranges (old from, old to, new from, new to), 0-based, ends not included."""
    a = 0
    while a < min(len(old), len(new)) and old[a] == new[a]:
        a += 1
    b = 0
    while b < min(len(old), len(new)) - a and old[-1 - b] == new[-1 - b]:
        b += 1
    match = difflib.SequenceMatcher(None, old[a:len(old) - b], new[a:len(new) - b], autojunk=False)
    return [(i1 + a, i2 + a, j1 + a, j2 + a) for tag, i1, i2, j1, j2 in match.get_opcodes() if tag != "equal"]


def _says_nothing(lines: list[str]) -> bool:
    return all(re.match(r"\s*(--(?!\[=*\[).*)?$", line) for line in lines)


def _reach(functions: list[list], first: int, last: int) -> int | None:
    """The slices (a bit each) that ran the innermost recorded function round lines first..last (1-based); None: outside all."""
    best = None
    for a, b, bits in functions:
        if a <= first and last <= b and (best is None or b - a < best[1] - best[0]):
            best = (a, b, int(bits, 16))
    return best and best[2]


def _new_function(base: list[str], now: list[str], at: int, first: int, last: int) -> bool:
    """Whether lines first..last of now (its end not included), put in before line `at` of base, are whole new functions."""
    text = "\n".join(base)
    size = last - first
    for up in range(size):  # (a diff may begin the same insertion some lines later: at the `end` of the function before it)
        lines = now[first - up:last - up]
        if up and (first - up < 0 or now[first - up] != now[last - up]):
            return False
        code = [line for line in lines if not _says_nothing([line])]
        outer = [line.rstrip() for line in code if not line[:1].isspace()]
        names = [m and m.group(1) for m in (re.match(r"(?:local )?function ([\w.:]+)\(", line) for line in outer[::2])]
        if outer and code[0].rstrip() == outer[0] and len(outer) % 2 == 0 and all(names) and set(outer[1::2]) == {"end"}:
            return not any(re.search(r"\bfunction " + re.escape(n) + r"\(|\b" + re.escape(n) + r"\s*=[^=]", text) for n in names)
    return False


def _constants(lines: list[str]) -> set[str] | None:
    """The names, when these lines only set a file's own constants, one a line."""
    names = [re.match(r"local ([A-Za-z_]\w*) = [^({]+$", line) for line in lines if not _says_nothing([line])]
    return {m.group(1) for m in names} if all(names) else None


def _file_reach(kept: dict, base: str, now: str, old: str) -> int | None:
    """The slices a mod file's changes from `base` to `now` can reach, by the functions recorded in `old`."""
    base_lines, now_lines, old_lines = base.split("\n"), now.split("\n"), old.split("\n")
    moved = _hunks(old_lines, base_lines)

    def old_place(line: int) -> tuple[int, int]:
        """Where a line of base (0-based) is in old, as first and last 1-based line: itself, or the changed lines round it."""
        shift = 0
        for i1, i2, j1, j2 in moved:
            if line < j1:
                break
            if line < j2:
                return i1, i2 + 1
            shift = i2 - j2
        return line + shift + 1, line + shift + 1

    bits = 0
    for i1, i2, j1, j2 in _hunks(base_lines, now_lines):
        if _says_nothing(base_lines[i1:i2]) and _says_nothing(now_lines[j1:j2]):
            continue
        if i1 == i2 and _new_function(base_lines, now_lines, i1, j1, j2):
            continue
        constants = _constants(base_lines[i1:i2] + now_lines[j1:j2])
        if constants:
            uses = re.compile(r"\b(" + "|".join(constants) + r")\b")
            at = [i for i, line in enumerate(base_lines) if not i1 <= i < i2 and uses.search(line.split("--")[0])]
            for first, last in map(old_place, at):
                reached = _reach(kept["functions"], first, last)
                if reached is None:
                    return None
                bits |= reached
            continue
        # A place between two lines belongs to the function that has both.
        lines = range(i1, i2) if i2 > i1 else (max(i1 - 1, 0), min(i1, len(base_lines) - 1))
        places = [old_place(line) for line in lines if i2 == i1 or not _says_nothing([base_lines[line]])] or [old_place(i1)]
        spans = [(min(p[0] for p in places), max(p[1] for p in places))] if i2 == i1 else places
        for first, last in spans:
            reached = _reach(kept["functions"], first, last)
            if reached is None:
                return None
            bits |= reached
    return bits


def parts_for(files: list[str], base: str, kept: dict | None = None) -> tuple[list[str] | None, str]:
    """(the parts of the bridge suite these changed files can reach, or None for all; why)."""
    import test_bridge
    if kept is None:
        if not MAP.exists():
            return None, "no map"
        kept = json.loads(MAP.read_text(encoding="utf-8"))
    now = {p.stem: text_of(p) for p in test_bridge.slice_files()}
    parts = [*sorted(now), test_bridge.UPS_TESTS]
    known: list[str] = kept["parts"]
    chosen: set[str] = set()
    for f in files:
        if f in EVERYTHING:
            return None, f"{f} is part of every slice"
        if f.startswith(SLICES):
            stem = pathlib.PurePosixPath(f).stem
            if stem not in now:
                return None, f"{f} is gone or no slice"
            # Itself, what goes on in its world, and what uses its helpers or reads its text.
            chosen |= {s for g in test_bridge.shard_units(test_bridge.slice_files()) if stem in g for s in g[g.index(stem):]}
            chosen |= {s for s in parts if stem in test_bridge._helpers([s])} | {s for s, text in now.items() if stem + ".py" in text}
            continue
        if not (f.startswith(MOD) and f.endswith(".lua")):
            continue
        name = pathlib.PurePosixPath(f).name
        named = {s for s, text in now.items() if re.search(r"(?<![\w-])" + re.escape(name), text)}
        if name in text_of(HERE / "test_bridge.py"):
            named.add(test_bridge.UPS_TESTS)
        if name in NOT_LOADED:
            chosen |= named
            continue
        entry = kept["files"].get(name)
        path = ROOT / f
        if entry is None or not path.exists():
            return None, f"{name} isn't in the map"
        old = old_text(entry["blob"])
        before = subprocess.run(["git", "show", f"{base}:{f}"], cwd=ROOT, capture_output=True)
        if old is None or before.returncode != 0:
            return None, f"{name}'s earlier text isn't here"
        bits = _file_reach(entry, before.stdout.decode("utf-8", "replace").replace("\r\n", "\n"), text_of(path), old)
        if bits is None:
            return None, f"{name} changed outside every function a slice runs"
        chosen |= {s for i, s in enumerate(known) if bits >> i & 1}
        chosen |= named
    if not chosen:
        return [], "nothing a slice runs changed"
    chosen |= {s for s, text in now.items() if kept["slices"].get(s) != blob_of(text)}
    return [s for s in parts if s in chosen], f"{len(chosen & set(parts))} of {len(parts)} parts run what changed"


# --- recording ------------------------------------------------------------------------------------------------------

def _record(shard: int, out: str) -> int:
    """One shard's slices with the hook in every Lua runtime they make."""
    import contextlib
    import io

    from lupa import lua52
    sys.argv = ["test_bridge.py"]
    make = lua52.LuaRuntime
    got: set[str] = set()

    def runtime(*args, **kwargs):
        lua = make(*args, **kwargs)
        if kwargs.get("encoding", "utf-8") is not None:  # (not the harness's compiler)
            lua.execute(HOOK, got.add)
        return lua

    lua52.LuaRuntime = runtime
    import bridge_harness
    import test_bridge
    all_slices = test_bridge.slice_files()
    own, helpers = test_bridge.shards(all_slices, SHARDS)[shard]
    ns = vars(bridge_harness)
    ran: dict[str, list[str]] = {}
    for part in [p.stem for p in all_slices if p.stem in own or p.stem in helpers] + [s for s in own if s == test_bridge.UPS_TESTS]:
        got.clear()
        bridge_harness.lua.globals().F_cover_again()
        with contextlib.redirect_stdout(io.StringIO()):
            if part == test_bridge.UPS_TESTS:
                test_bridge.run_bridge_ups_tests(ns)
            else:
                path = HERE / "bridge_world" / (part + ".py")
                exec(compile(path.read_text(encoding="utf-8"), str(path), "exec"), ns)
        if part in own:
            ran[part] = sorted(got)
    pathlib.Path(out).write_text(json.dumps(ran), encoding="utf-8")
    return 0


def record() -> int:
    with tempfile.TemporaryDirectory() as tmp:
        def one(shard: int) -> pathlib.Path:
            out = pathlib.Path(tmp) / f"{shard}.json"
            subprocess.run([sys.executable, __file__, "--record", str(shard), str(out)], check=True)
            print(f"shard {shard + 1}/{SHARDS}", flush=True)
            return out
        with concurrent.futures.ThreadPoolExecutor(max_workers=AT_ONCE) as pool:
            return write_map(list(pool.map(one, range(SHARDS))))


def write_map(recorded: list[pathlib.Path]) -> int:
    import test_bridge
    ran: dict[str, list[str]] = {}
    for out in recorded:
        ran.update(json.loads(out.read_text(encoding="utf-8")))
    parts = sorted(ran)
    by_file: dict[str, dict[tuple[int, int], int]] = {}
    for i, part in enumerate(parts):
        for name, first, last in (x.split("|") for x in ran[part]):
            functions = by_file.setdefault(name, {})
            functions[int(first), int(last)] = functions.get((int(first), int(last)), 0) | 1 << i
    files = {p.name: p for p in [ROOT / MOD / "control.lua", *(ROOT / MOD / "scripts").glob("*.lua")]}
    lines = ['{"parts": ' + json.dumps(parts) + ',', ' "slices": ' + json.dumps(
        {p.stem: blob_of(text_of(p)) for p in test_bridge.slice_files()}) + ',', ' "files": {']
    rows = [f'  {json.dumps(name)}: {{"blob": "{blob_of(text_of(files[name]))}", "functions": '
            + json.dumps([[a, b, f"{bits:x}"] for (a, b), bits in sorted(by_file[name].items())], separators=(",", ":")) + "}"
            for name in sorted(by_file) if name in files]
    MAP.write_text("\n".join([*lines, ",\n".join(rows), " }}"]) + "\n", encoding="utf-8", newline="\n")
    print(f"{MAP.name}: {len(parts)} parts, {sum(map(len, by_file.values()))} functions of {len(rows)} files")
    return 0


def main(argv: list[str]) -> int:
    if argv[:1] == ["--record"]:
        return _record(int(argv[1]), argv[2])
    if argv[:1] == ["--write"]:
        return write_map([pathlib.Path(a) for a in argv[1:]])
    if argv == ["--changed"]:
        sys.path.insert(0, str(ROOT / "tools"))
        import check
        base = check.default_base()
        parts, why = parts_for(check.changed_files(base), base)
        print(why + (": every slice" if parts is None else ": " + ", ".join(parts)))
        return 0
    if argv:
        print(__doc__)
        return 2
    return record()


if __name__ == "__main__":
    sys.path.insert(0, str(HERE))
    sys.exit(main(sys.argv[1:]))
