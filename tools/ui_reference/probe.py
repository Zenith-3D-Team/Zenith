"""Ask real Factorio a question without a window: a headless server that runs small Lua files and
the in-game check scenes (f3d-ui-capture/checks/*.lua), and prints what they return as JSON.

    python tools/ui_reference/probe.py --list                                  # the check scenes
    python tools/ui_reference/probe.py scene:trains_stop wait:600 facts:trains_stop
    python tools/ui_reference/probe.py lua:setup.lua wait:300 lua:read.lua
    python tools/ui_reference/probe.py --bridge --speed 1 lua:read.lua         # with the bridge mod

    python tools/ui_reference/probe.py --mods base step:acc_networks_wired_boxes mouse:acc_building_alt_b

`step:<name>` goes through one picture step (its waits included), `mouse:<name>` prepares one mouse step, with a stand-in for the
player: the Lua runs, nothing is drawn or clicked. look_run.py --dry does this for all of them.

Steps run in order. `lua:<file>` runs the file as a function body on the server and prints what it
returns (tables become JSON); `game`, `prototypes`, `settings`, `helpers`, `remote` and `storage` are there,
and `helpers.create_profiler()` for timings (return {"", "read ", profiler} to print them). `wait:<ticks>` lets the game run (at --speed, 20 times
normal unless said). A new Space Age map, no players. Nothing a headless server does proves how
something LOOKS: that needs capture.py or hover.py, in a window.

Two of these run at once; others wait their turn. Below-normal priority, 127.0.0.1 only, ports
35400-35429, and it stops with less than 2 GB of free memory.
"""
import argparse
import ctypes
import json
import os
import pathlib
import socket
import sys
import tempfile
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import safe_delete  # noqa: E402
from scratch_server import DEFAULT_MOD_DIR, ScratchServer  # noqa: E402

SLOTS = 2
FIRST_PORT = 35400  # a slot: +0 the lock, +1 game, +2 RCON, +3 the bridge's UDP
CONTROL = """
local parts = {}
for i = 1, %d do parts[i] = require("probe_" .. i) end
local function reply(v) rcon.print(helpers.table_to_json({v = v})) end
commands.add_command("probe", "", function(cmd)
	local kind, arg = cmd.parameter:match("^(%%S+)%%s*(.*)$")
	if kind == "tick" then reply(game.tick)
	elseif kind == "speed" then game.speed = tonumber(arg) reply(game.speed)
	elseif kind == "lua" then
		local out = {xpcall(parts[tonumber(arg)], debug.traceback)}
		if out[1] then
			local v = out[2]
			-- a profiler, or a localised string with profilers in it: {"", "read ", profiler}
			if type(v) == "userdata" or (type(v) == "table" and v[1] == "") then rcon.print(v) else reply({ok = true, result = v}) end
		else reply({ok = false, error = tostring(out[2])}) end
	elseif kind == "mouse" or kind == "start" or kind == "finish" then reply(remote.call("f3d-look", kind, arg))
	else reply(remote.call("f3d-checks", kind, arg ~= "" and arg or nil)) end
end)
"""


def free_gb() -> float:
    if os.name != "nt":
        return 99.0

    class Mem(ctypes.Structure):
        _fields_ = [("size", ctypes.c_ulong), ("load", ctypes.c_ulong)] + [
            (n, ctypes.c_ulonglong) for n in ("total", "free", "pt", "pf", "vt", "vf", "ve")]
    m = Mem(size=ctypes.sizeof(Mem))
    ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(m))
    return m.free / 2 ** 30


def take_slot(timeout: float):
    """A slot is a listening port: it frees itself when this process ends, however it ends."""
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        for k in range(SLOTS):
            s = socket.socket()
            try:
                s.bind(("127.0.0.1", FIRST_PORT + 10 * k))
                s.listen(1)
                return s, FIRST_PORT + 10 * k
            except OSError:
                s.close()
        time.sleep(1.0)
    raise SystemExit("both probe slots stayed busy; try again")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("steps", nargs="*", help="lua:<file>, wait:<ticks>, scene:<name>, facts:<name>")
    ap.add_argument("--list", action="store_true", help="list the check scenes, and files that failed to load")
    ap.add_argument("--bridge", action="store_true", help="load the bridge mod too")
    ap.add_argument("--mods", help="the game's own mods to load, e.g. base (default: all of Space Age)")
    ap.add_argument("--lines", action="store_true", help="one JSON line a step, for a script")
    ap.add_argument("--save", type=pathlib.Path, help="run on a COPY of this save instead of a new map")
    ap.add_argument("--speed", type=float, default=20)
    ap.add_argument("--timeout", type=float, default=100, help="seconds for all steps, after the start")
    ap.add_argument("--queue", type=float, default=900, help="seconds to wait for a free slot")
    args = ap.parse_args()
    if not args.steps and not args.list:
        ap.error("no steps")
    if os.name == "nt":  # below normal; the server inherits it
        ctypes.windll.kernel32.SetPriorityClass(ctypes.windll.kernel32.GetCurrentProcess(), 0x4000)

    lock, port = take_slot(args.queue)
    if free_gb() < 2:
        raise SystemExit("NOT RUN: under 2 GB of memory free")
    work = pathlib.Path(tempfile.mkdtemp(prefix="zenith-probe-"))
    mod = work / "f3d-probe"
    mod.mkdir()
    files = [s[4:] for s in args.steps if s.startswith("lua:")]
    for i, name in enumerate(files, 1):
        body = pathlib.Path(name).read_text(encoding="utf-8-sig")
        (mod / f"probe_{i}.lua").write_text(f"return function() {body}\nend\n", encoding="utf-8")
    (mod / "control.lua").write_text(CONTROL % len(files), encoding="utf-8")
    (mod / "info.json").write_text(json.dumps({
        "name": "f3d-probe", "version": "0.1.0", "title": "probe", "author": "Zenith", "factorio_version": "2.1",
        "dependencies": ["base", "? space-age", "f3d-ui-capture"]}), encoding="utf-8")
    save = None
    if args.save:
        save = work / "copy.zip"
        save.write_bytes(args.save.read_bytes())
    server = ScratchServer(mod_dir=mod, extra_mods=[HERE / "f3d-ui-capture"] + ([DEFAULT_MOD_DIR] if args.bridge else []),
                           save_path=save, game_port=port + 1, rcon_port=port + 2, udp_port=port + 3, seed=123456)

    def ask(text: str):
        raw = server.rcon("/probe " + text, timeout=60)
        try:
            return json.loads(raw)["v"]
        except (ValueError, KeyError, TypeError):
            return raw.strip()

    code = 0
    try:
        if args.mods:
            server.mods_dir.mkdir(parents=True, exist_ok=True)
            on = args.mods.split(",")
            (server.mods_dir / "mod-list.json").write_text(json.dumps({"mods": [
                {"name": m, "enabled": m in on} for m in dict.fromkeys(["base", "elevated-rails", "quality", "recycler", "space-age", *on])]
                + [{"name": m, "enabled": True} for m in ("f3d-probe", "f3d-ui-capture", *(["factorio-3d-bridge"] if args.bridge else []))]}),
                encoding="utf-8")
        server.start(wait_timeout=90)
        end = time.monotonic() + args.timeout
        ask(f"speed {args.speed}")
        if args.list:
            print(json.dumps(ask("list"), indent=1))
        n = 0
        for step in args.steps:
            kind, _, arg = step.partition(":")
            if kind == "wait":
                until = int(ask("tick")) + int(arg)
                while int(ask("tick")) < until:
                    if time.monotonic() > end:
                        raise SystemExit(f"out of time in {step}")
                    time.sleep(0.05)
                continue
            if kind == "lua":
                n += 1
                res = ask(f"lua {n}")
            elif kind in ("scene", "facts"):
                res = ask(f"{'build' if kind == 'scene' else 'facts'} {arg}")
            elif kind == "mouse":
                res = ask(f"mouse {arg}")
            elif kind == "step":
                res = ask(f"start {arg}")
                while isinstance(res, dict) and res.get("ok"):
                    last = ask(f"finish {arg}")
                    if not isinstance(last, dict) or last.get("ready"):
                        res = {**res, **last} if isinstance(last, dict) else {"ok": False, "error": str(last)}
                        break
                    if time.monotonic() > end:
                        raise SystemExit(f"out of time in {step}")
                    time.sleep(0.05)
            else:
                raise SystemExit(f"unknown step {step}")
            if isinstance(res, dict) and res.get("ok") is False:
                code = 1
            if args.lines:
                print(json.dumps({"step": step, "result": res}), flush=True)
                continue
            print(f"## {step}")
            print(json.dumps(res, indent=1, ensure_ascii=False) if not isinstance(res, str) else res)
    except (TimeoutError, ConnectionError) as err:
        log = server.data_dir / "factorio-current.log"
        print(f"FAILED: {err}")
        if log.is_file():
            print("\n".join(log.read_text(encoding="utf-8", errors="replace").splitlines()[-25:]))
        code = 1
    finally:
        server.cleanup()
        safe_delete.remove_tree(work)
        lock.close()
    return code


if __name__ == "__main__":
    sys.exit(main())
