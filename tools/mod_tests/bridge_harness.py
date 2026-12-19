"""Shared Lua 5.2 fake-Factorio harness for tools/mod_tests/test_bridge.py."""
from __future__ import annotations

import json
import math
import pathlib
import re
import struct
import sys

from lupa import lua52

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import protocol  # noqa: E402

# A FAIL line can hold any character: on Windows, output to a file or pipe is in the system's code page,
# and one character it lacks stopped the run with UnicodeEncodeError.
sys.stdout.reconfigure(errors="backslashreplace")
MOD = ROOT / "mod" / "factorio-3d-bridge"
FAKE = pathlib.Path(__file__).with_name("fake_factorio.lua")
CLIENT_PORT = 34201
# A batched datagram fills up to transport.lua's BATCH_BYTES, and the modules split their own
# messages to stay under it (mgui at 48,000); Factorio drops anything over 65,507 silently.
MAX_DATAGRAM = 60000

lua = lua52.LuaRuntime(unpack_returned_tuples=True)


def to_py(value):
    if lua52.lua_type(value) == "table":
        items = list(value.items())
        if not items:
            return []
        keys = [k for k, _ in items]
        if all(isinstance(k, (int, float)) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
            return [to_py(value[i]) for i in range(1, len(keys) + 1)]
        return {str(k): to_py(v) for k, v in items}
    if isinstance(value, float) and value.is_integer():
        return int(value)
    return value


def to_json(table):
    return json.dumps(to_py(table), separators=(",", ":"))


def from_json(text):
    try:
        data = json.loads(text)
    except ValueError:
        return None
    return lua.table_from(data, recursive=True)


g = lua.globals()
g.F_to_json = to_json
g.F_from_json = from_json
lua.execute(FAKE.read_text())
g.package.path = str(MOD / "?.lua") + ";" + g.package.path
lua.execute((MOD / "control.lua").read_text())
# As in Factorio, `require` works only while control.lua is being loaded (a module requiring another
# from inside a function stops the game).
# The barrier round each step (barrier.lua) would swallow what these tests are here to catch.
lua.execute('package.loaded["scripts.barrier"].rethrow = true')
lua.execute('require = function(name) error("Require can not be used outside of control.lua parsing: " .. tostring(name)) end')
F = g.F

failures = []
passes = 0


def check(cond, what):
    global passes
    if cond:
        passes += 1
    else:
        failures.append(what)
        print("FAIL:", what)


def tick(n=1):
    for _ in range(n):
        F.tick()


# --binary: every hello asks for binary frames (`bin`, docs/PROTOCOL.md "Binary frames"), so every check
# below reads the bridge's binary messages (mv, bs, bfar) through protocol.py's decoder instead of JSON.
BINARY = "--binary" in sys.argv
binary_kinds = set()


def send(msg, port=CLIENT_PORT):
    if BINARY and msg.get("t") == "hello" and "bin" not in msg:
        msg = {**msg, "bin": protocol.WIRE_VERSION}
    F.packet(json.dumps(msg), port)


expected_r = 1
most_batched = 0  # the most messages seen in one datagram (a client whose hello says b)


def sent_data(item):
    """A sent datagram's bytes or text: fake_factorio hands a binary one (transport.lua's frames) over as hex."""
    return bytes.fromhex(item[2]) if item[3] else item[2]


def take():
    """Everything sent since the last call. Checks ports, sizes and that reliable messages are
    numbered without gaps (a welcome restarts the numbering at 1)."""
    global expected_r
    out = []
    for item in F.take_sent().values():
        port, data = item[1], sent_data(item)
        check(port == CLIENT_PORT, f"sent to wrong port {port}")
        check(len(data) <= MAX_DATAGRAM, f"datagram too large: {len(data)} bytes")
        global most_batched
        lines = protocol.split_datagram(data)
        if isinstance(data, bytes):
            at = 2
            while at + 6 <= len(data):
                kind, _, length = struct.unpack_from("<BBI", data, at)
                binary_kinds.add(kind)
                at += 6 + length
        most_batched = max(most_batched, len(lines))
        for msg in lines:
            for problem in protocol.problems(msg):
                check(False, f"protocol: {problem}")
            if "r" in msg:
                if msg["t"] == "welcome":
                    expected_r = msg["r"]
                check(msg["r"] == expected_r, f"reliable sequence gap: got {msg['r']}, expected {expected_r} ({msg['t']})")
                expected_r = msg["r"] + 1
            out.append(msg)
    return out


def of_type(msgs, t):
    return [m for m in msgs if m.get("t") == t]


def spawn(name, x, y, **extra):
    return F.spawn(name, x, y, lua.table_from(extra, recursive=True))


def fixed(v):
    return int(math.floor(v * 256 + 0.5))


# Multiplayer: a peer that loaded the save since has none of a module's module-local state (caches,
# lists kept between ticks). forget(fn, name) empties the upvalue `name` that `fn` reaches (through
# the functions it calls, a few deep), as such a peer would have it, so a check can show that what
# goes in storage doesn't depend on it.
lua.execute("""
function F_forget(fn, name, depth)
  depth = depth or 4
  for i = 1, 255 do
    local n, v = debug.getupvalue(fn, i)
    if not n then
      return false
    end
    if n == name then
      debug.setupvalue(fn, i, type(v) == "table" and {} or nil)
      return true
    end
    if type(v) == "function" and depth > 0 and F_forget(v, name, depth - 1) then
      return true
    end
  end
  return false
end
""")


def forget(fn, name):
    return g.F_forget(fn, name)



# Each scenario on a fresh game (a runtime of its own, nobody in it yet, freeplay as the scenario):
# the helpers above read the module's `lua`, `g` and `F`, so they follow.
def fresh_world(freeplay=True, multiplayer=True):
    global lua, g, F, expected_r
    lua = lua52.LuaRuntime(unpack_returned_tuples=True)
    g = lua.globals()
    g.F_to_json = to_json
    g.F_from_json = from_json
    lua.execute(FAKE.read_text())
    g.package.path = str(MOD / "?.lua") + ";" + g.package.path
    lua.execute((MOD / "control.lua").read_text())
    lua.execute('package.loaded["scripts.barrier"].rethrow = true')
    lua.execute('require = function(name) error("Require can not be used outside of control.lua parsing: " .. tostring(name)) end')
    F = g.F
    F.multiplayer = multiplayer
    if freeplay:
        F.add_freeplay()
    F.on_init()
    expected_r = 1


# Shared stateless helpers used across multiple bridge_world slices so slices calling fresh_world()
# can run standalone via --only / --area without requiring earlier setup slices first.
PORT_B = CLIENT_PORT + 1


def take_by_port():
    """Everything sent, by port; reliable numbering checked per client."""
    by, seq = {}, {}
    for item in F.take_sent().values():
        port, data = item[1], sent_data(item)
        for msg in protocol.split_datagram(data):
            for problem in protocol.problems(msg):
                check(False, f"protocol: {problem}")
            if "r" in msg:
                if msg["t"] == "welcome":
                    seq[port] = msg["r"]
                elif port in seq:
                    check(msg["r"] == seq[port], f"reliable gap on port {port}: {msg['r']} after {seq[port] - 1}")
                seq[port] = msg["r"] + 1
            by.setdefault(port, []).append(msg)
    return by


def target_of(e):
    eid_fn = g.package.loaded["scripts.registry"].entity_id
    return {"u": e.unit_number, "p": int(eid_fn(e.name)), "x": fixed(e.position.x), "y": fixed(e.position.y)}


def open_cmd(entity):
    eid_fn = g.package.loaded["scripts.registry"].entity_id
    p = entity.position
    return {"t": "open", "u": entity.unit_number, "p": int(eid_fn(entity.name)),
            "x": int(p.x * 256 + 0.5), "y": int(p.y * 256 + 0.5)}


def guis(msgs, entity=None):
    return [m for m in of_type(msgs, "gui") if entity is None or m["u"] == entity.unit_number]


def texts(msgs):
    return [m["text"] for m in of_type(msgs, "msg")]


def steps_of(msgs):
    """The whole `steps` list from its parts: (parts, sounds, {key: [records]}, u)."""
    parts = of_type(msgs, "steps")
    sounds, lists, u, nv = [], {k: [] for k in ("tl", "el", "dl", "al")}, None, None
    for m in parts:
        sounds += m.get("s", [])
        for k in lists:
            lists[k] += m.get(k, [])
        if "u" in m:
            u = m["u"]
        if "nv" in m:
            nv = m["nv"]
    return parts, sounds, lists, u, nv


def bs_of(msgs):
    """{lm: {key: [11 numbers]}, sl: {key: (tick, [[uid, item, pos, stack], ...])}, pc: {key: [tick, n,
    front, back]}, dl, of, qu, heads: [(k, fx, fy, fr)]} over the bs messages in msgs."""
    out = {"lm": {}, "sl": {}, "pc": {}, "pu": {}, "ew": {}, "sh": {}, "dl": [], "of": [], "qu": [], "sx": [], "heads": []}
    for m in of_type(msgs, "bs"):
        out["heads"].append((m["k"], m["fx"], m["fy"], m["fr"]))
        lm = m.get("lm", [])
        for i in range(0, len(lm), 12):
            out["lm"][lm[i]] = lm[i + 1:i + 12]
        sl, i = m.get("sl", []), 0
        while i < len(sl):
            n = sl[i + 2]
            out["sl"][sl[i]] = (sl[i + 1], [sl[i + 3 + 4 * j:i + 7 + 4 * j] for j in range(n)])
            i += 3 + 4 * n
        pc = m.get("pc", [])
        for i in range(0, len(pc), 4):
            out["pc"][pc[i]] = pc[i + 1:i + 4]
        pu = m.get("pu", [])
        for i in range(0, len(pu), 2):
            out["pu"].setdefault(pu[i], []).append(pu[i + 1])
        ew = m.get("ew", [])
        for i in range(0, len(ew), 2):
            out["ew"].setdefault(ew[i], []).append(ew[i + 1])
        sh = m.get("sh", [])
        for i in range(0, len(sh), 5):
            out["sh"].setdefault(sh[i], []).append(sh[i + 1:i + 5])
        sx = m.get("sx", [])
        for i in range(0, len(sx), 3):
            out["sx"].append(sx[i:i + 3])
        for k in ("dl", "of", "qu"):
            out[k] += m.get(k, [])
    return out


def set_perf(**switches):
    g.storage.f3d_perf = lua.table_from(switches) if switches else None


hello_now = {"t": "hello", "v": 1, "sid": "s1", "w": 1, "b": 1}


def say(**flags):
    """Keep sending a hello (a client unheard for 600 ticks is dropped)."""
    global hello_now
    hello_now = dict({"t": "hello", "v": 1, "sid": "s1", "w": 1}, **flags)
    send(hello_now)


def alive(n=1):
    for _ in range(n):
        if int(g.game.tick) % 100 == 0:
            send(hello_now)
        tick(1)


