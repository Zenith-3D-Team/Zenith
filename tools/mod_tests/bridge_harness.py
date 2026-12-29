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

# The mod asks for much inside a pcall: a call the fake lacks is then an error nobody sees, and that path is off in the test and on in the
# game. swallowed: (file, line, message) -> times, of every error a pcall of the mod caught; after each slice check_swallowed fails for a
# lacking call or key that is neither in KNOWN_REFUSED nor in SWALLOWED_YET (the other files' old ones, not looked at yet; none of a belt file).
swallowed: dict[tuple[str, int, str], int] = {}
LACKING = re.compile(r"doesn't contain key|attempt to (call|index)")
KNOWN_REFUSED = {
    ("belt_sim_scan.lua", "defines.events doesn't contain key on_entity_upgraded"): "2.1 has no such event either",
    ("belt_sim_scan.lua", "LuaEntity (mining-drill) doesn't contain key pickup_target"): "2.1 has it on inserters only",
    ("belt_playback.lua", "attempt to index field '?' (a nil value)"): "a lane of a belt that is gone: the read stops and the belt is forgotten",
    ("spoilage.lua", "attempt to index field '?' (a nil value)"): "a slice's made-up item name: no such prototype",
    ("alerts.lua", "attempt to index field 'burner_prototype' (a nil value)"): "a machine that burns nothing: its word is no_fuel",
    ("build_refusal.lua", "attempt to index field 'filter' (a nil value)"): "a pipe connection without a filter",
    ("circuits.lua", "attempt to index field 'conditions' (a number value)"): "a slice's made-up settings of a combinator",
    ("machine_state.lua", "attempt to index local 'net' (a nil value)"): "a machine on no electric network: taken as fully supplied",
    ("map.lua", "attempt to index field 'attack_parameters' (a nil value)"): "a turret without them (artillery): the next getter is asked",
    ("name_tag.lua", "attempt to index upvalue 'c' (a nil value)"): "a client with no character: no tag",
    ("puppet.lua", "attempt to index upvalue 'c' (a nil value)"): "a client with no character rides nothing",
    ("permissions.lua", "attempt to index local 'point' (a nil value)"): "a character without a requester point: no switch to compare with",
    ("permissions.lua", "defines.input_action doesn't contain key bild"): "a slice's misspelt action",
    ("permissions.lua", "defines.input_action doesn't contain key no_such_action"): "a slice's made-up action",
    ("pedia.lua", "LuaQualityPrototype doesn't contain key hide_from_signal_gui"): "2.1 has it on other prototypes only",
    ("pedia.lua", "LuaSpaceLocationPrototype doesn't contain key hide_from_signal_gui"): "2.1 has it on other prototypes only",
    ("pedia.lua", "LuaVirtualSignalPrototype doesn't contain key hide_from_signal_gui"): "2.1 has it on other prototypes only",
    ("pedia.lua", "LuaSpaceLocationPrototype doesn't contain key map_gen_settings"): "2.1 has it of planets only",
    ('[string "<python>"]', "LuaRenderObject doesn't contain key unit_number"): "a slice's own look whether two things are one entity",
}
# What an entity has of these types alone (2.1.28's runtime-api.json: its `subclasses`, else what its text names). Asked about any other type,
# as copying settings and the info card do of every building, the game refuses it too or says nil; the fake lacking it on one of these is told.
_LOGISTIC = {"logistic-container", "character", "spider-vehicle", "car", "tank", "locomotive", "cargo-wagon", "rocket-silo", "roboport",
             "constant-combinator", "cargo-landing-pad", "space-platform-hub", "entity-ghost"}
_MACHINES = {"assembling-machine", "furnace", "rocket-silo"}
_LOADERS = {"loader", "loader-1x1"}
ONLY_OF = {
    "always_on": {"lamp"}, "backer_name": {"lab", "locomotive", "radar", "roboport", "train-stop"},
    "color": {"character", "character-corpse", "corpse", "locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon", "infinity-cargo-wagon",
              "train-stop", "simple-entity-with-owner", "car", "spider-vehicle", "lamp"},
    "combinator_description": {"arithmetic-combinator", "decider-combinator", "selector-combinator", "constant-combinator"},
    "effects": _MACHINES | {"lab", "mining-drill", "beacon", "agricultural-tower"},
    "filter_slot_count": _LOADERS | {"inserter", "mining-drill", "asteroid-collector", "logistic-container"},
    "get_infinity_pipe_filter": {"infinity-pipe"}, "get_logistic_sections": _LOGISTIC, "get_recipe": _MACHINES,
    "infinity_container_filters": {"infinity-container", "infinity-cargo-wagon"}, "insert_plan": {"entity-ghost", "item-request-proxy"},
    "link_id": {"linked-container"}, "loader_filter_mode": _LOADERS, "loader_type": _LOADERS, "request_from_buffers": _LOGISTIC,
    "splitter_input_priority": {"splitter", "lane-splitter"}, "splitter_output_priority": {"splitter", "lane-splitter"},
    "storage_filter": {"logistic-container"}, "temperature": {"reactor", "heat-pipe", "heat-interface", "boiler"},
    "train_stop_priority": {"train-stop"}, "use_filters": {"inserter"},
}
OF_ENTITY = re.compile(r"^LuaEntity \((.+)\) doesn't contain key (\w+)$")


def games_own_answer(message, only_of=ONLY_OF, of_entity=OF_ENTITY):
    asked = of_entity.match(message)
    return bool(asked) and asked[2] in only_of and asked[1] not in only_of[asked[2]]


assert games_own_answer("LuaEntity (loader) doesn't contain key always_on") and not games_own_answer("LuaEntity (lamp) doesn't contain key always_on")
assert not games_own_answer("LuaEntity (loader) doesn't contain key made_up")

SWALLOWED_YET = {tuple(x) for x in json.loads(pathlib.Path(__file__).with_name("bridge_swallowed.json").read_text(encoding="utf-8"))["yet"]}
WATCH = """
local tell = ...
local plain, info = pcall, debug.getinfo
local function look(ok, ...)
  if not ok then
    local at = info(2, "Sl")  -- (look is called last: the pcall is no level of its own)
    if at then
      tell(at.short_src:match("[^/\\\\]+$") or "?", at.currentline, tostring((...)))
    end
  end
  return ok, ...
end
pcall = function(f, ...)
  return look(plain(f, ...))
end
"""


def _swallow(file, line, message, swallowed=swallowed, sub=re.sub):  # (slices share these globals and may name something `re`)
    key = (file, line, sub(r"^.*?\.lua:\d+: ", "", message))
    swallowed[key] = swallowed.get(key, 0) + 1


def lacking(swallowed=swallowed, pattern=LACKING, sub=re.sub):
    """The swallowed errors that look like the fake lacking something: (file, message) -> the lines."""
    out: dict[tuple[str, str], set[int]] = {}
    for (file, line, message) in swallowed:
        first = sub(r'^\[string ".*?"\]:\d+: ', "", message.split("\n")[0])
        if pattern.search(first):
            out.setdefault((file, first), set()).add(line)
    return out


_told_lacking: set[tuple[str, str]] = set()


def check_swallowed(slice_name, known=KNOWN_REFUSED, yet=SWALLOWED_YET, told=_told_lacking, lacking=lacking, own=games_own_answer):
    for (file, message), lines in sorted(lacking().items()):
        if own(message):
            continue
        if (file, message) not in known and (file, message) not in yet and (file, message) not in told:
            told.add((file, message))
            check(False, f"{slice_name}: the fake lacks something the mod asks for in a pcall ({file}:{min(lines)}): {message}. Give fake_factorio.lua what "
                         "Factorio's API says, or name it in KNOWN_REFUSED (bridge_harness.py) with the reason why the game refuses it too")


# The mod's files compiled once in this process: reading and compiling them all was two thirds of every fresh_world().
# Compiled with their names and lines, so errors and debug.getinfo say the same as for the files themselves.
_compiler = lua52.LuaRuntime(encoding=None)
_dump = _compiler.eval("function(text, name) return string.dump(assert(load(text, name, 't'))) end")
_compiled: dict[str, bytes] = {}


def _compiled_file(path: str) -> bytes:
    if path not in _compiled:
        _compiled[path] = _dump(pathlib.Path(path).read_bytes(), b"@" + path.encode())
    return _compiled[path]


FROM_COMPILED = """
local compiled = ...
table.insert(package.searchers, 2, function(name)
  local file = package.searchpath(name, package.path)
  if file then
    local make = assert(load(compiled(file), "@" .. file, "b"))
    if name == "scripts.perf" then
      -- `/f3d-perf chart_gate` starts off here: most slices build on ground nobody explored. 109_chart_gate turns it on.
      return function(...)
        local perf = make(...)
        perf.OPTIONS.chart_gate = false
        return perf
      end, file
    end
    return make, file
  end
end)
"""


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
lua.execute(WATCH, _swallow)
lua.execute(FAKE.read_text())
g.package.path = str(MOD / "?.lua") + ";" + g.package.path
lua.execute(FROM_COMPILED, _compiled_file)
lua.execute((MOD / "control.lua").read_text())
# As in Factorio, `require` works only while control.lua is being loaded (a module requiring another
# from inside a function stops the game).
# The barrier round each step (barrier.lua) would swallow what these tests are here to catch.
lua.execute('package.loaded["scripts.barrier"].rethrow = true')
lua.execute('require = function(name) error("Require can not be used outside of control.lua parsing: " .. tostring(name)) end')
F = g.F

failures = []
passes = 0
record = None  # test_bridge.py --record: called with every check's result and text


def check(cond, what):
    global passes
    if record:
        record(bool(cond), what)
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
FORGET = """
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
"""
lua.execute(FORGET)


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
    lua.execute(WATCH, _swallow)
    lua.execute(FAKE.read_text())
    lua.execute(FORGET)
    g.package.path = str(MOD / "?.lua") + ";" + g.package.path
    lua.execute(FROM_COMPILED, _compiled_file)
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
    """Everything sent, by port; reliable numbering checked per client. take() goes on after the first client's last."""
    global expected_r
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
    expected_r = seq.get(CLIENT_PORT, expected_r)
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
    sounds, lists, u, nv = [], {k: [] for k in ("tl", "el", "dl", "al", "xl", "nl", "tm", "af", "ac", "ap", "at")}, None, None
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
    front, back], ...}, ew: {key: [3]}, pu: {key: [2]}, sh: {key: n}, sx: [[7]], dl, of, qu, heads: [(k, fx, fy, fr)]} over the bs messages in msgs."""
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
        for i in range(0, len(pc), 5):
            out["pc"][pc[i]] = pc[i + 1:i + 5]
        ew = m.get("ew", [])
        for i in range(0, len(ew), 4):
            out["ew"][ew[i]] = ew[i + 1:i + 4]
        pu = m.get("pu", [])
        for i in range(0, len(pu), 3):
            out["pu"][pu[i]] = pu[i + 1:i + 3]
        sh = m.get("sh", [])
        for i in range(0, len(sh), 2):
            out["sh"][sh[i]] = sh[i + 1]
        out["dl"] += m.get("dl", [])
        out["of"] += m.get("of", [])
        out["qu"] += m.get("qu", [])
        sx = m.get("sx", [])
        out["sx"] += [sx[i:i + 7] for i in range(0, len(sx), 7)]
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


# Slices 80 and 81 (map_teams.lua): a world with other teams. "red" is hostile, "blue" a friend. The character stands
# at 0, 0 and sees 5 x 5 chunks: chunk TEAM_NEAR is in its sight, TEAM_FAR out of it.
TEAM_FAR = (3, 3)
TEAM_NEAR = (1, 1)


def team_world(teams=True, switch=None):
    fresh_world()
    if switch:
        F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": f"team_sight {switch}"}))
    if teams:
        F.add_team("red")
        F.add_team("blue")
        F.friends["blue"] = True
    for x in range(-3, 4):
        for y in range(-3, 4):
            F.charted[f"{x},{y}"] = True
    send({"t": "hello", "v": 1, "sid": "team-80", "w": 0})
    send({"t": "budget", "u": 2000})
    tick(4)
    take()


def team_event(event, **data):
    F["raise"](event, lua.table_from(data))


def team_build(name, x, y, **extra):
    e = spawn(name, x, y, **extra)
    team_event("script_raised_built", entity=e)
    return e


def team_remove(e):
    team_event("script_raised_destroy", entity=e)
    e.destroy()


def team_stand(x, y):
    """The client's character goes there (sight is worked out once a tick)."""
    g.storage.f3d.puppet.teleport(lua.table_from({"x": x, "y": y}))
    tick(1)


def team_shown(force, on):
    """Factorio itself shows chunk 3, 3 to that force, or no longer."""
    F.visible[f"{force} 1,3,3"] = on or None
    tick(1)


def team_pos(x, y):
    return lua.table_from({"x": x, "y": y})


def team_at(c, x, y):
    return c[0] * 32 + x, c[1] * 32 + y


TEAM_TEXT = """
function F_team_text(t, depth)
  if type(t) ~= "table" then -- (a binary message that waits a tick is no text)
    return (tostring(t):gsub("[\\128-\\255]", function(c) return "\\\\" .. c:byte() end))
  end
  if depth > 8 or rawget(t, "valid") ~= nil or getmetatable(t) then return "object" end
  local keys, out = {}, {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  for _, k in ipairs(keys) do out[#out + 1] = tostring(k) .. "=" .. F_team_text(t[k], depth + 1) end
  return "{" .. table.concat(out, ",") .. "}"
end
"""


def team_text(what):
    """A table of the mod's storage as text, to compare what two peers have in it."""
    lua.execute(TEAM_TEXT)
    return lua.eval(f"F_team_text({what}, 0)")
