"""Does a player who joins in the middle stay in step? The shared part for tools/mod_tests/bridge_world slices.

Factorio plays the same ticks on every peer, and compares them. A peer that joined, or loaded the save, has `storage` and
none of the mod's module-locals: whatever these decide in storage or in the game is a desync, and Factorio throws the
player out. This plays one course twice, each time in a Lua runtime of its own with the same packets and events:

  the host    was there from the start (its module-locals kept)
  the joiner  at each tick in `joins` its storage is copied as a save does and every module of the mod is loaded anew;
              and Lua's collector goes through it every SWEEP ticks (it empties weak tables whenever it likes)

and compares after EVERY tick the whole of storage and of the fake world (entities, inventories, what was printed,
charted, spilled ...: what the mod did in the game). The two worlds are apart, so what one peer does is not seen by the
other. What was sent isn't compared: that may differ.

    from join_check import compare
    diffs, known_seen, host = compare(globals(), course, joins=(40, 200), known=KNOWN)

`course(w)` plays the game: w.send(msg, port=), w.tick(n), w.load() (the game saved and loaded: everybody's modules),
w.g, w.F, w.spawn(...), w.of_type(t, port=) (what a client was sent this tick). It is run once a peer and must do the same each time.
`known`: {name: regex}: paths left out of the comparison, of a fault known and being repaired elsewhere. Take a mark out
with its repair. A path reads "storage/f3d/map/job/step = 3" or "world/entities/car#101/position/x = 7".
"""
from __future__ import annotations

import json
import re
import zlib

SWEEP = 25
LUA = r"""
J = { base = F.next_event_id }
local raw_next = next

-- An object's name, the same in both runtimes (an address isn't).
local function field(t, k)
  local ok, v = pcall(rawget, t, k)
  if ok and (type(v) == "string" or type(v) == "number") then
    return v
  end
end
local names = setmetatable({}, { __mode = "k" })
function J.name(o)
  local n = names[o]
  if n then
    return n
  end
  local d = F.datas and rawget(F.datas, o)
  if d then
    n = tostring(d.name) .. "#" .. tostring(d.unit_number or "")
    if not d.unit_number and d.position then
      n = n .. "@" .. tostring(d.position.x) .. "," .. tostring(d.position.y)
    end
  else
    local td = F.train_data and rawget(F.train_data, o)
    n = "object " .. tostring(td and td.id or field(o, "name") or "") .. "/" .. tostring(field(o, "index") or field(o, "tag_number") or field(o, "id") or "")
  end
  names[o] = n
  return n
end
-- Prototypes are plain tables in the fake: named, not written out.
local protos = {}
for _, kind in ipairs({ "entity", "item", "recipe", "fluid", "tile", "quality", "technology" }) do
  local ok, list = pcall(function() return prototypes[kind] end)
  for name, proto in raw_next, ok and list or {} do
    if type(proto) == "table" then
      protos[proto], names[proto] = true, kind .. " " .. tostring(name)
    end
  end
end
local function is_object(v)
  return type(v) == "table" and (getmetatable(v) ~= nil or protos[v] == true)
end
local function less(a, b)
  local ta, tb = type(a), type(b)
  if ta ~= tb then
    return ta < tb
  elseif ta == "number" or ta == "string" then
    return a < b
  elseif ta == "boolean" then
    return (not a) and b
  elseif ta == "table" then
    return J.name(a) < J.name(b)
  end
  return tostring(a) < tostring(b)
end
local function keys(t)
  local ks, n, kind = {}, 0, nil
  for k in raw_next, t do
    n = n + 1
    ks[n] = k
    local tk = type(k)
    kind = (kind == nil or kind == tk) and tk or "mixed"
  end
  if n > 1 then
    if kind == "number" or kind == "string" then
      table.sort(ks)
    else
      table.sort(ks, less)
    end
  end
  return ks
end

-- Factorio's pairs goes through a table in the same order on every peer; stock Lua's order hangs on the table's past.
function next(t, k)
  local ks = keys(t)
  local i = 0
  if k ~= nil then
    for j = 1, #ks do
      if rawequal(ks[j], k) then
        i = j
        break
      end
    end
  end
  local nk = ks[i + 1]
  if nk ~= nil then
    return nk, rawget(t, nk)
  end
  return nil
end
function pairs(t)
  local mt = getmetatable(t)
  if mt and mt.__pairs then
    return mt.__pairs(t)
  end
  local ks, i = keys(t), 0
  return function()
    while true do
      i = i + 1
      local k = ks[i]
      if k == nil then
        return nil
      end
      local v = rawget(t, k)
      if v ~= nil then
        return k, v
      end
    end
  end, t, nil
end

local function copy(v, memo)
  if type(v) ~= "table" or is_object(v) then
    return v
  end
  if memo[v] then
    return memo[v]
  end
  local out = {}
  memo[v] = out
  for k, x in raw_next, v do
    out[copy(k, memo)] = copy(x, memo)
  end
  return out
end

local function text_of(v)
  if type(v) == "number" then
    return string.format("%.17g", v)
  elseif is_object(v) then
    return "<" .. J.name(v) .. ">"
  end
  v = tostring(v)
  if v:find("[^\32-\126]") then  -- (binary frames wait in storage)
    v = v:gsub("[^\32-\126]", function(c) return "\\" .. c:byte() end)
  end
  return v
end

-- Every leaf as "path = value", in the keys' order. Functions are left out (storage can hold none).
local function flatten(root, path, lines)
  local on = {}
  local function walk(t, at)
    if on[t] then
      lines[#lines + 1] = at .. " = <itself>"
      return
    end
    on[t] = true
    local ks = keys(t)
    if #ks == 0 then
      lines[#lines + 1] = at .. " = {}"
    end
    for i = 1, #ks do
      local k = ks[i]
      local v = rawget(t, k)
      local p = at .. "/" .. text_of(k)
      if type(v) == "table" and not is_object(v) then
        walk(v, p)
      elseif type(v) ~= "function" then
        lines[#lines + 1] = p .. " = " .. text_of(v)
      end
    end
    on[t] = nil
  end
  walk(root, path)
end

local function stacks(inv)
  local out = {}
  local ok, n = pcall(function() return #inv end)
  for i = 1, ok and n or 0 do
    local s = inv[i]
    if s and s.valid_for_read then
      out[#out + 1] = i .. "=" .. tostring(s.name) .. "*" .. tostring(s.count)
    end
  end
  return table.concat(out, " ")
end

-- What the mod can do in the fake game: its entities with what they hold, the forces' queue and tags, and the lists
-- the fake keeps of what was asked of it.
local DONE = { "spilled", "printed", "chart_requests", "saves", "capsules", "player_events", "written", "tags", "charted",
  "decon_marks", "upgrade_marks", "blueprint", "path_requests", "section_writes", "next_unit", "next_registration" }
local function world(lines)
  local seen = {}
  for e, d in raw_next, F.datas do
    if d.valid ~= false then
      seen[#seen + 1] = e
    end
  end
  table.sort(seen, function(a, b) return J.name(a) < J.name(b) end)
  for _, e in ipairs(seen) do
    local d = F.datas[e]
    local at = "world/entities/" .. J.name(e)
    local plain = {}
    for k, v in raw_next, d do
      if k ~= "self" and k ~= "prototype" and type(v) ~= "function" and not (is_object(k)) then
        plain[k] = v
      end
    end
    flatten(plain, at, lines)
    for role, inv in pairs(F.inventories[e] or {}) do
      lines[#lines + 1] = at .. "/inventory " .. tostring(role) .. " = " .. stacks(inv)
    end
  end
  for _, k in ipairs(DONE) do
    local v = F[k]
    if type(v) == "table" then
      flatten(v, "world/" .. k, lines)
    else
      lines[#lines + 1] = "world/" .. k .. " = " .. tostring(v)
    end
  end
  local force = game.forces.player
  lines[#lines + 1] = "world/research = " .. tostring(force.current_research and force.current_research.name)
end

function J.text()
  local lines = {}
  flatten(storage, "storage", lines)
  world(lines)
  return table.concat(lines, "\n")
end

-- Every module of the mod loaded anew over the storage a save would hold, as on a peer that joins.
function J.load(control)
  storage = copy(storage, {})
  local here = {}
  for k in raw_next, package.loaded do
    if type(k) == "string" and k:sub(1, 8) == "scripts." then
      here[#here + 1] = k
    end
  end
  for _, k in ipairs(here) do
    package.loaded[k] = nil
  end
  local closed = require
  require = function(name)
    if package.loaded[name] == nil then
      for _, searcher in ipairs(package.searchers) do
        local loader, extra = searcher(name)
        if type(loader) == "function" then
          local r = loader(name, extra)
          if package.loaded[name] == nil then
            package.loaded[name] = r == nil and true or r
          end
          break
        end
      end
    end
    return package.loaded[name]
  end
  F.handlers, F.commands, F.remote.zenith = {}, {}, nil
  F.next_event_id = J.base  -- (generate_event_name gives a loaded game the same numbers)
  assert(load(control, "@control.lua"))()
  require = closed
  package.loaded["scripts.barrier"].rethrow = true
  local lines = {}
  flatten(storage, "", lines)
  local before = table.concat(lines, "\n")
  F.on_load()
  lines = {}
  flatten(storage, "", lines)
  assert(before == table.concat(lines, "\n"), "on_load changed storage: the game doesn't allow it")
end
"""


class World:
    """One peer's game: the course is played on it (see the module's text)."""

    def __init__(self, ns, joins=(), host=None, known=None, first_only=True):
        ns["fresh_world"]()
        self.ns, self.joins, self.host = ns, set(joins), host
        self.known = {name: re.compile(rx) for name, rx in (known or {}).items()}
        self.known_seen: dict[str, str] = {}
        self.first_only = first_only
        self.t, self.log, self.diffs, self.msgs, self.heard = 0, [], [], [], []
        self.marks: dict[str, int] = {}  # (the course's own: moments worth a join, name -> tick)
        self.lua, self.g, self.F = ns["lua"], ns["g"], ns["F"]
        # (The event numbers the mod was given at its first load are given again.)
        self.lua.execute("F.next_event_id = 100000")
        self.lua.execute(LUA)
        self.control = (ns["MOD"] / "control.lua").read_text()
        # (gc_pace.lua: how much memory a runtime holds is its own affair, and here the collector is left alone.)
        self.sweep = self.lua.eval("collectgarbage")
        self.lua.execute("collectgarbage = function(what) if what == 'count' then return 1000 end return what == 'step' end")
        self.load()

    def load(self):
        self.g.J.load(self.control)

    def send(self, msg, port=None):
        ns = self.ns
        if ns["BINARY"] and msg["t"] == "hello":
            msg = {**msg, "bin": ns["protocol"].WIRE_VERSION}
        self.F.packet(json.dumps(msg), port or ns["CLIENT_PORT"])

    def spawn(self, name, x, y, built=False, **extra):
        e = self.F.spawn(name, x, y, self.lua.table_from(extra, recursive=True))
        if built:
            self.F["raise"]("script_raised_built", self.lua.table_from({"entity": e}))
        return e

    def of_type(self, t, port=None):
        """What one client (the first by default) was sent this tick: by the host, on both peers. A client talks to one
        peer, and what it answers goes to all of them."""
        return [m for p, m in self.msgs if p == (port or self.ns["CLIENT_PORT"]) and m.get("t") == t]

    def tick(self, n=1):
        ns = self.ns
        for _ in range(n):
            self.F.tick()
            self.t += 1
            sent = self.F.take_sent()
            if self.host is None:
                self.msgs = [(item[1], m) for item in sent.values() for m in ns["protocol"].split_datagram(ns["sent_data"](item))]
                self.heard.append(self.msgs)
            else:
                self.msgs = self.host.heard[self.t - 1] if self.t <= self.host.t else []
            text = self.g.J.text()
            if self.host is None:
                self.log.append(zlib.compress(text.encode(), 1))
            else:
                self._compare(text)
                if self.t % SWEEP == 0:
                    self.sweep()
                if self.diffs and self.first_only:
                    raise Different
            if self.t in self.joins:
                self.load()

    def _compare(self, text):
        want = zlib.decompress(self.host.log[self.t - 1]).decode()
        if text == want:
            return
        a, b = want.split("\n"), text.split("\n")
        sa, sb = set(a), set(b)
        left = {"the host": [], "the joiner": []}
        for who, lines, other in (("the host", a, sb), ("the joiner", b, sa)):
            for line in lines:
                if line not in other:
                    mark = next((name for name, rx in self.known.items() if rx.search(line)), None)
                    if mark:
                        self.known_seen.setdefault(mark, f"tick {self.t}: {line}")
                    else:
                        left[who].append(line)
        if any(left.values()):
            last = max([j for j in self.joins if j < self.t], default=0)
            self.diffs.append(f"tick {self.t} (joined at {last}): " + "; ".join(f"only {who} {lines[:5]}" for who, lines in left.items()))


class Different(Exception):
    pass


def compare(ns, course, joins, known=None, host=None):
    """(the first difference as text or None, {mark: where a known fault showed first}, the host's World). Pass the
    host's World to compare another set of joins with the same course."""
    if host is None:
        host = World(ns)
        course(host)
    joiner = World(ns, joins, host, known)
    try:
        course(joiner)
    except Different:
        pass
    except Exception as e:  # the mod stopped on the joiner alone (the barrier would hide it in the game)
        joiner.diffs.append(f"tick {joiner.t + 1}: the joiner alone stops with {type(e).__name__}: {str(e)[:600]}")
    if not joiner.diffs and joiner.t != host.t:
        joiner.diffs.append(f"the course took {host.t} ticks on the host and {joiner.t} on the joiner")
    return (joiner.diffs or [None])[0], joiner.known_seen, host
