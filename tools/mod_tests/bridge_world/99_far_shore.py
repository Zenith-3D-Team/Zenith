# Bridge test slice 99_far_shore.py
# The far cells the bridge makes for chunks a client never visited (`lod`) keep narrow strips of land and rivers whole:
# the strips of client/tests/shore_line_test.gd _test_far, in every place on the cells' grid, at every size of cell.
# Before, each cell was the tile in its middle, and a strip came and went from cell to cell.

fresh_world()

fs_mod = g.package.loaded["scripts.far_shore"]

# F_far(res, shape, inside, wide, off, keep): the cells of the strip's kind in an area of 8 x 8 cells or one chunk
# (the larger), as "x,z" -> true, their number a side, and the most tiles one chunk looked at.
lua.execute("""
local far = package.loaded["scripts.far_shore"]
local registry = package.loaded["scripts.registry"]
local LAND, WATER = "grass-1", "water"

local function over(shape, x, z, side)
  if shape == "lying" then return z - 12 end
  if shape == "standing" then return x - 12 end
  if shape == "slant" then return x - z end
  if shape == "slant up" then return x + z - (side - 1) end
  return x - math.floor(z / 2) - 6
end

function F_ground(at)
  local s = { reads = 0, counts = 0 }
  s.get_tile = function(x, z)
    s.reads = s.reads + 1
    local name = at(x, z)
    return name and { valid = true, name = name } or { valid = false }
  end
  s.count_tiles_filtered = function(f)
    s.counts = s.counts + 1
    local a, n = f.area, 0
    for z = a[1][2], a[2][2] - 1 do
      for x = a[1][1], a[2][1] - 1 do
        local name = at(x, z)
        for _, wanted in ipairs(f.name) do
          if name == wanted then n = n + 1 end
        end
      end
    end
    return n
  end
  return s
end

function F_far_cells(ground, cx, cz, res, keep)
  local n, half = 32 / res, math.floor(res / 2)
  local ids = {}
  for j = 0, n - 1 do
    for i = 0, n - 1 do
      local t = ground.get_tile(cx * 32 + i * res + half, cz * 32 + j * res + half)
      ids[#ids + 1] = t.valid and registry.tile_id(t.name) or 1
    end
  end
  if keep then
    far.keep(ground, cx * 32, cz * 32, res, ids)
  end
  return ids, n
end

function F_far(res, shape, inside, wide, off, keep)
  local chunks = math.max(1, res * 8 / 32)
  local side = chunks * 32
  local outside = inside == LAND and WATER or LAND
  local ground = F_ground(function(x, z)
    local v = over(shape, x, z, side) - off
    return v >= 0 and v < wide and inside or outside
  end)
  local want, cells, most = registry.tile_id(inside), {}, 0
  local per
  for cz = 0, chunks - 1 do
    for cx = 0, chunks - 1 do
      ground.reads = 0
      local ids, n = F_far_cells(ground, cx, cz, res, keep)
      most = math.max(most, ground.reads)
      per = n
      for i = 1, n * n do
        if ids[i] == want then
          cells[(cx * n + (i - 1) % n) .. "," .. (cz * n + math.floor((i - 1) / n))] = true
        end
      end
    end
  end
  return cells, chunks * per, most
end

-- Every row (column) of cells the strip crosses has one, and they hang together, at the corners at least.
function F_far_held(cells, shape, n)
  local lines, first, count = {}, nil, 0
  for k in pairs(cells) do
    local x, z = k:match("(%d+),(%d+)")
    lines[tonumber(shape == "lying" and x or z)] = true
    first = first or k
    count = count + 1
  end
  local straight = shape == "lying" or shape == "standing"
  for i = straight and 0 or 1, straight and n - 1 or n - 3 do
    if not lines[i] then return false end
  end
  if not first then return false end
  local todo, seen, met = { first }, { [first] = true }, 1
  while #todo > 0 do
    local x, z = table.remove(todo):match("(%d+),(%d+)")
    for dz = -1, 1 do
      for dx = -1, 1 do
        local k = (tonumber(x) + dx) .. "," .. (tonumber(z) + dz)
        if cells[k] and not seen[k] then
          seen[k] = true
          met = met + 1
          todo[#todo + 1] = k
        end
      end
    end
  end
  return met == count
end

-- All strips of one size of cell: the lost ones, how many were tried and lost before, the most tiles a chunk read.
function F_far_all(res)
  local lost, tried, before, most = {}, 0, 0, 0
  local widths, seen = {}, {}
  for _, w in ipairs(res < 16 and { 1, 2, 3, res - 1, res, res + 3 } or { 2, res - 1, res }) do
    if w > 0 and not seen[w] then seen[w] = true; widths[#widths + 1] = w end
  end
  local step = res < 16 and 1 or res / 16 * res / 8 -- (at 16 every second place, at 32 every eighth)
  for _, shape in ipairs({ "lying", "standing", "slant", "slant up", "gentle" }) do
    for _, inside in ipairs({ LAND, WATER }) do
      for _, wide in ipairs(widths) do
        for off = 0, res - 1, step do
          tried = tried + 1
          local cells, n, reads = F_far(res, shape, inside, wide, off, true)
          most = math.max(most, reads)
          if not F_far_held(cells, shape, n) then
            lost[#lost + 1] = string.format("%s of %s, %d wide, at %d", shape, inside, wide, off)
          end
          local old, m = F_far(res, shape, inside, wide, off, false)
          if not F_far_held(old, shape, m) then before = before + 1 end
        end
      end
    end
  end
  return lost, tried, before, most
end
""")

for res in (2, 4, 8, 16, 32):
    fs_lost, fs_tried, fs_before, fs_most = g.F_far_all(res)
    fs_lost = list(fs_lost.values())
    check(not fs_lost, f"far cells of {res}: {len(fs_lost)} of {fs_tried} strips lost: {fs_lost[:5]}")
    check(fs_before > 0, f"far cells of {res}: before, some went ({fs_before} of {fs_tried})")
    check(fs_most <= 1100 + (32 // res) ** 2, f"far cells of {res}: at most {fs_most} tiles read")

fs_grass = g.package.loaded["scripts.registry"].tile_id("grass-1")
fs_water = g.package.loaded["scripts.registry"].tile_id("water")


def fs_cells(at, cx, cz, res):
    """The chunk's cells on a made-up ground (`at`: Lua, x and z to a tile's name or nil)."""
    ids, n = g.F_far_cells(g.F_ground(lua.eval(at)), cx, cz, res, True)
    return list(ids.values())


# Neither a rock in a lake nor a puddle turns its cell (at (18, 21): on a cell's middle line, not in its middle).
check(fs_grass not in fs_cells('function(x, z) return x == 17 and z == 22 and "grass-1" or "water" end', 0, 0, 4),
      "a single tile in a lake turns no cell to land")
check(fs_water not in fs_cells('function(x, z) return x == 17 and z == 22 and "water" or "grass-1" end', 0, 0, 4),
      "nor one of water in a field")
# An ordinary coast, land 13 tiles and more across: every cell as before.
fs_coast = 'function(x, z) return z < 14 and "grass-1" or "water" end'
check(fs_cells(fs_coast, 0, 0, 4) == [fs_grass if (i // 8) * 4 + 2 < 14 else fs_water for i in range(64)],
      "an ordinary coast stays where it was")
# Of a line that crosses one shore or none no tile is read but the first: along an ordinary coast that is every line.
fs_ground, fs_ids = g.F_ground(lua.eval(fs_coast)), lua.table_from([fs_grass] * 64)
fs_mod.keep(fs_ground, 0, 0, 4, fs_ids)
check(fs_ground.counts == 16 + 8 and fs_ground.reads == 8, f"a straight coast: {fs_ground.reads} tiles read, {fs_ground.counts} lines counted")
# In pieces, a few lines a tick, a chunk comes out as at once, and each piece says what it read (a counted line as 6 tiles):
# along coasts of every kind, one as ragged as can be too. No piece is much dearer than asked for.
FS_COAST = """
function F_coast(kind)
  local function ragged(x, z) return (x * 7919 + z * 104729 + x * z * 31) % 97 end
  return function(x, z)
    if kind == "noise" then return ragged(x, z) < 48 and "water" or "grass-1" end
    if kind == "wavy" then return z > 16 + 6 * math.sin(x / 5) + ragged(x, 3) % 3 and "water" or "grass-1" end
    if kind == "slant" then return x + z > 30 and "water" or "grass-1" end
    if kind == "river" then return math.abs(z - x / 2 - 6 + ragged(x, 1) % 2) < 2 and "water" or "grass-1" end
    return (math.floor(x / 5) + math.floor(z / 7)) % 3 == 0 and "water" or "grass-1"
  end
end
"""
lua.execute(FS_COAST + """
function F_pieces(kind, res, most)
  local far = package.loaded["scripts.far_shore"]
  local ground = F_ground(F_coast(kind))
  local whole, n = F_far_cells(ground, 0, 0, res, true)
  local ids, job = F_far_cells(ground, 0, 0, res, false), {}
  far.begin(job)
  local pieces, dearest, honest = 0, 0, true
  local beside, other = {}, F_ground(F_coast("noise")) -- (another peer, or the same one after another client's chunk)
  far.begin(beside)
  while not job.done do
    ground.reads, ground.counts = 0, 0
    local read = far.step(ground, 0, 0, res, job, most)
    far.keep(other, 0, 0, 32, {})
    local reads, counts = ground.reads, ground.counts
    honest = honest and far.step(ground, 0, 0, res, beside, most) == read and beside.at == job.at
    ground.reads, ground.counts = reads, counts
    pieces, dearest = pieces + 1, math.max(dearest, read)
    -- (Beside those paid for one tile's name is read again for each cell that changes.)
    honest = honest and read >= ground.counts * 6 and ground.reads - (read - ground.counts * 6) <= n * 2
  end
  far.apply(job, ids)
  for i = 1, n * n do
    if ids[i] ~= whole[i] then return false, pieces, dearest, honest end
  end
  return true, pieces, dearest, honest
end""")
for fs_kind in ("noise", "wavy", "slant", "river", "patches"):
    for res in (2, 4, 8, 16, 32):
        for fs_piece in (1, 40, 240):
            fs_same, fs_pieces, fs_dearest, fs_honest = g.F_pieces(fs_kind, res, fs_piece)
            check(fs_same and fs_honest, f"{fs_kind}, cells of {res}, {fs_piece} tiles a piece: as at once ({fs_same}), what was read is said, the same whatever was read before ({fs_honest})")
            check(fs_dearest <= fs_piece + (260 if fs_kind == "noise" else 200), f"{fs_kind}, cells of {res}: the dearest of {fs_pieces} pieces of {fs_piece} read {fs_dearest}")
# On the line between two chunks both know which of them draws the strip.
fs_edge = 'function(x, z) return (z == 31 or z == 32) and "grass-1" or "water" end'
for res in (4, 8, 16, 32):
    fs_n = sum(fs_cells(fs_edge, 0, cz, res).count(fs_grass) for cz in (0, 1))
    check(fs_n == 32 // res, f"a strip on the line between two chunks is drawn once at {res}: {fs_n} cells")
# A strip of land between two rivers where the river lies in the cell's middle: the land has the cell.
fs_dam = 'function(x, z) return (z == 12 or z == 13 or z == 16 or z == 17) and "water" or "grass-1" end'
check(fs_cells(fs_dam, 0, 0, 8)[4:12] == [fs_grass] * 4 + [fs_water] * 4, f"land and river side by side: {fs_cells(fs_dam, 0, 0, 8)}")
# Lava is ground as on the client, empty space bounds nothing.
check(fs_mod.mixed(g.F_ground(lua.eval('function(x, z) return x == 5 and "water" or "grass-1" end')), 0, 0) == True
      and fs_mod.mixed(g.F_ground(lua.eval('function() return "water" end')), 0, 0) == False, "only a chunk with both is read closer")
check(fs_mod.mixed(g.F_ground(lua.eval('function(x, z) return x < 9 and "lava" or "grass-1" end')), 0, 0) == False
      and fs_mod.mixed(g.F_ground(lua.eval('function(x, z) return x < 9 and "empty-space" or "grass-1" end')), 0, 0) == False
      and fs_mod.mixed(g.F_ground(lua.eval('function(x, z) return x < 9 and "empty-space" or "water" end')), 0, 0) == False,
      "neither a lava field nor a platform's edge is one, though both carry the water layer")
check(fs_water not in fs_cells('function(x, z) return (x == 8 or x == 9) and "lava" or "grass-1" end', 0, 0, 8), "lava is no water")
# Nothing known past the chunk (not made yet): no error, and what is bounded inside stays.
fs_alone = 'function(x, z) if x < 0 or z < 0 or x > 31 or z > 31 then return nil end return (x == 8 or x == 9) and "grass-1" or "water" end'
check(fs_cells(fs_alone, 0, 0, 8).count(fs_grass) == 4, "a chunk with no neighbours keeps its strip")

# --- in the messages, both ways of making them, with and without the switch ----------------------------------------
send({"t": "hello", "v": 1, "sid": "fs", "w": 1, "lod": 1})
send({"t": "budget", "u": 600})
tick(4)
take()
for fs_z in range(-32, 64):
    for fs_x in (40, 41):
        F.surface.set_tile(fs_x, fs_z, "water")  # a river down chunk (1, 0), off the cells' middles (38, 42; 36, 44; 48)
F.charted["1,0"] = True


def fs_perf(param):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param}))


def fs_lod(res):
    """The chunk's cells made afresh, and the units spent on the way."""
    g.package.loaded["scripts.lod"].on_chunk_charted(lua.table_from({"surface_index": 1, "position": {"x": 1, "y": 0}}, recursive=True))
    send({"t": "lod_sub", "si": 1, "res": res, "act": "want", "c": [[1, 0]]})
    units = 0
    for _ in range(40):
        tick(1)
        units += int(g.storage.f3d.bud.jobs.lod or 0)
        for m in of_type(take(), "lod"):
            if (m["cx"], m["cy"], m["res"]) == (1, 0, res) and "none" not in m:
                out = []
                for i in range(0, len(m["tl"]), 2):
                    out += [m["tl"][i]] * m["tl"][i + 1]
                return out, units
    return [], units


lua.execute("""
local far = package.loaded["scripts.far_shore"]
local mixed = far.mixed
F_asked = 0
far.mixed = function(...) F_asked = F_asked + 1 return mixed(...) end
""")
for fs_way in ("on", "off"):  # the bridge's two ways of making a row
    fs_perf(f"lod_opt_034 {fs_way}")
    for res in (4, 8, 32):
        fs_n = 32 // res
        fs_perf("lod_shores off")
        fs_plain, fs_cost0 = fs_lod(res)
        check(len(fs_plain) == fs_n * fs_n and fs_water not in fs_plain, f"lod_shores off, cells of {res}: no river: {fs_plain}")
        fs_perf("lod_shores default")
        fs_asked = g.F_asked
        fs_kept, fs_cost1 = fs_lod(res)
        check(g.F_asked - fs_asked == 1, f"the ground of the chunk is counted once for a row, not {g.F_asked - fs_asked} times")
        check([i % fs_n for i, t in enumerate(fs_kept) if t == fs_water] == [8 // res] * fs_n,
              f"cells of {res}, lod_opt_034 {fs_way}: the river runs down column {8 // res}: {fs_kept}")
        check(fs_cost1 > fs_cost0, f"and what it cost is paid for: {fs_cost0} units, then {fs_cost1}")
fs_perf("lod_opt_034 default")

# --- a change just past a chunk's edge ------------------------------------------------------------------------------
fs_world = g.package.loaded["scripts.world"]


def fs_kept(cx, cz):
    """Whether the bridge still counts the chunk's cells of 8 as told."""
    return bool(lua.eval(f'storage.f3d_lod ~= nil and storage.f3d_lod["1,{cx},{cz},8"] ~= nil'))


def fs_laid(name, tiles, old="grass-1"):
    for x, z in tiles:
        F.surface.set_tile(x, z, name)
    F["raise"]("on_player_built_tile", lua.table_from({"surface_index": 1, "player_index": 1, "tiles": [
        {"position": {"x": x, "y": z}, "old_tile": {"name": old}} for x, z in tiles]}, recursive=True))


fs_lod(8)
check(fs_kept(1, 0), "the river's chunk is told")
fs_laid("stone-path", [(44, 36)])
check(fs_kept(1, 0), "ground laid on ground across its edge changes nothing in it")
fs_laid("grass-1", [(50, 50)], "water")
check(fs_kept(1, 0), "nor does a landfill well inside the next chunk")
fs_laid("grass-1", [(40, 36), (41, 36)], "water")
check(not fs_kept(1, 0), "landfill four tiles past its edge has its cells made again")
fs_lod(8)
F.surface.set_tile(5, 5, "water")  # chunk (0, 0), beside chunk (-1, 0) of another region
fs_before = fs_world.region_rev(1, 0, 0)
fs_laid("water", [(-5, 20)])
check(fs_world.region_rev(1, 0, 0) > fs_before, "a neighbour in another region: its count goes up, so that the client asks")
# How far goes by the largest cells asked for on the surface: 32 above, whose rows depend on 32 tiles past their edge.
fs_before = fs_world.region_rev(1, 0, 0)
fs_laid("water", [(-20, 20)])
check(fs_world.region_rev(1, 0, 0) > fs_before, "a change 20 tiles away is within reach of cells of 32")
g.storage.f3d_lod_top[1] = 8
fs_before = fs_world.region_rev(1, 0, 0)
fs_laid("water", [(-20, 24)])
check(fs_world.region_rev(1, 0, 0) == fs_before, "but not where nobody asked for more than cells of 8")
fs_lod(8)
for fs_res in (32, 8):
    send({"t": "lod_sub", "si": 1, "res": fs_res, "act": "want", "c": [[1, 0]]})
    tick(20)
    take()
check(int(g.storage.f3d_lod_top[1]) == 32 and fs_kept(1, 0) and lua.eval('storage.f3d_lod["1,1,0,32"] ~= nil'), "asked for 32 and then 8 again: 32 still counts, both rows are kept")
fs_laid("water", [(50, 50)])
check(fs_kept(1, 0) and not lua.eval('storage.f3d_lod["1,1,0,32"] ~= nil'), "18 tiles off: the row of 32 is made again, that of 8 stays")
# A chunk made after its neighbour was told.
F["raise"]("on_chunk_generated", lua.table_from({"surface": F.surface, "position": lua.table_from({"x": 1, "y": 1})}))
check(not fs_kept(1, 0), "a chunk made beside one that is told has that one's cells made again")

# --- several clients, blasts, unseen changes, the price ------------------------------------------------------------
FS_PORTS = [CLIENT_PORT + 20 * i for i in range(8)]


def fs_game(n):
    """A new game with n clients that use far cells; a lake with a sandbar in chunks (0, 1) and (0, 2), grass elsewhere."""
    fresh_world()
    F.multiplayer = n > 1
    if n > 1:
        g.storage.f3d_extra = lua.table()
    for w in (0, 1):
        for i, port in enumerate(FS_PORTS[:n]):
            send({"t": "hello", "v": 1, "sid": f"fs-{i}", "w": w, "lod": 1}, port=port)
        tick(6)
    for x in range(-3, 4):
        for z in range(-3, 4):
            F.charted[f"{x},{z}"] = True
    for z in range(32, 96):
        for x in range(0, 30):
            F.surface.set_tile(x, z, "water")
    for port in FS_PORTS[:n]:
        send({"t": "lod_sub", "si": 1, "res": 8, "act": "want", "c": [[0, 1], [0, 2]]}, port=port)
    tick(40)
    F.take_sent()
    lua.execute("""
F_calls = 0
local s, inside = F.surface, false -- (the stand-in's count asks its own get_tile: one call of the game's)
for _, name in ipairs({ "get_tile", "count_tiles_filtered", "is_chunk_generated" }) do
  local raw = s[name]
  s[name] = function(...)
    if inside then return raw(...) end
    F_calls, inside = F_calls + 1, true
    local got = raw(...)
    inside = false
    return got
  end
end""")


def fs_revs(rx, ry):
    """The region's count as each client has it."""
    return [int(v) for v in lua.eval("""(function(k)
  local out = { storage.f3d.lod_revs and storage.f3d.lod_revs[1] and storage.f3d.lod_revs[1][k] or 0 }
  local ports = {}
  for port in pairs(storage.f3d_extra or {}) do ports[#ports + 1] = port end
  table.sort(ports)
  for _, port in ipairs(ports) do
    local r = storage.f3d_extra[port].lod_revs
    out[#out + 1] = r and r[1] and r[1][k] or 0
  end
  return out
end)('%d,%d')""" % (rx, ry)).values()]


# A chunk made at the edge of a region, beside a coast of the next: every client hears of it, not only the first.
fs_game(2)
fs_was = fs_revs(0, 0)
F["raise"]("on_chunk_generated", lua.table_from({"surface": F.surface, "position": lua.table_from({"x": -1, "y": 1})}))
fs_now = fs_revs(0, 0)
check(len(fs_now) == 2 and all(b > a for a, b in zip(fs_was, fs_now)), f"a new chunk beside a region's edge: both clients' counts go up: {fs_was} {fs_now}")
check(not fs_kept(0, 1), "and the row is made again")
fs_was = fs_revs(0, 0)
fs_laid("water", [(-3, 40)])
fs_now = fs_revs(0, 0)
check(all(b > a for a, b in zip(fs_was, fs_now)), f"so with a tile across the edge: {fs_was} {fs_now}")

# A blueprint of 1,000 landfill tiles: looked at once, whoever is there.
fs_field = [(x, z) for z in range(40, 80) for x in range(0, 25)]
fs_cost = {}
for fs_n in (1, 8):
    fs_game(fs_n)
    fs_was = fs_revs(-1, 0)
    g.F_calls = 0
    for x, z in fs_field:
        F.surface.set_tile(x, z, "grass-1")
    F["raise"]("on_player_built_tile", lua.table_from({"surface_index": 1, "player_index": 1, "tiles": [
        {"position": {"x": x, "y": z}, "old_tile": {"name": "water"}} for x, z in fs_field]}, recursive=True))
    fs_cost[fs_n] = int(g.F_calls)
    check(not fs_kept(0, 1) and not fs_kept(0, 2), f"{fs_n} clients, 1,000 landfill tiles: the coasts' rows are made again")
check(fs_cost[8] == fs_cost[1] and fs_cost[1] <= 1000 + 64 * 3, f"1,000 landfill tiles cost as many calls for eight clients as for one: {fs_cost}")
# Nobody uses far cells here: nothing is looked at.
g.storage.f3d_lod_top = None
g.F_calls = 0
fs_laid("water", fs_field[:100])
check(int(g.F_calls) == 0, f"without far cells nothing is looked at: {g.F_calls} calls")

# A bomb that makes water (Aquilo's makes ammonia), with no event for its tiles: the chunk beside hears of it.
for fs_watching in (True, False):
    fs_game(1)
    if fs_watching:
        send({"t": "focus", "x": fixed(48), "y": fixed(48), "r": 32})
        send({"t": "sub", "c": [[1, 1]]})
        tick(30)
    check(fs_kept(0, 1), "(the coast's row is kept)")
    fs_was = fs_revs(0, 0)
    F["raise"]("on_script_trigger_effect", lua.table_from({
        "effect_id": "zenith-blast/t/-/400", "surface_index": 1, "target_position": lua.table_from({"x": 38.5, "y": 44.5})}))
    for x in range(36, 41):
        for z in range(42, 47):
            F.surface.set_tile(x, z, "water")
    tick(4)
    check(not fs_kept(0, 1) and fs_revs(0, 0)[0] > fs_was[0], f"a blast that turns land into water ({'in' if fs_watching else 'out of'} view): the coast beside is made again")
fs_game(1)
send({"t": "focus", "x": fixed(48), "y": fixed(48), "r": 32})
send({"t": "sub", "c": [[1, 1]]})
tick(30)
for x in range(36, 41):
    for z in range(42, 47):
        F.surface.set_tile(x, z, "water")
tick(320)
check(not fs_kept(0, 1), "and so with tiles a script changed, once the slow look finds them")

# Along a long ragged coast: a tick reads no more than SHORE_A_TICK (240) tiles closer and the last line of each client
# whose turn it is, for one who goes fast (a tile a tick, new chunks all the time) as for eight, each at a coast of
# their own; and every chunk that is asked for comes.
FS_LINE = 100


def fs_walk(clients, res, ticks):
    """(the most tiles a tick read closer, the ticks that read any, chunks asked for, chunks that came, the most ticks one took)"""
    fs_game(clients)
    lua.execute(FS_COAST + """
local coast = F_coast("wavy")
local s = F.surface
local function at(x, z)
  if z < 0 then return "grass-1" end
  return coast(x, z % 64)
end
s.get_tile = function(x, z) return { valid = true, name = at(math.floor(x), math.floor(z)) } end
s.count_tiles_filtered = function(f)
  local a, n, names = f.area, 0, {}
  for _, name in ipairs(f.name) do names[name] = true end
  for z = a[1][2], a[2][2] - 1 do
    for x = a[1][1], a[2][1] - 1 do
      if names[at(x, z)] then n = n + 1 end
    end
  end
  return n
end
s.is_chunk_generated = function() return true end
F_tick = 0
local far = package.loaded["scripts.far_shore"]
local step = far.step
far.step = function(...)
  local read = step(...)
  F_tick = F_tick + read
  return read
end""")
    for cx in range(0, ticks // 32 + 8):
        for i in range(clients):
            F.charted[f"{cx},{i * 2}"] = True
    F.take_sent()
    asked, came, most, some, slowest = {}, set(), 0, 0, 0
    for t in range(ticks + 700):
        if t % 120 == 0:
            for i, port in enumerate(FS_PORTS[:clients]):
                send({"t": "hello", "v": 1, "sid": f"fs-{i}", "w": 1, "lod": 1}, port=port)
        if t % 10 == 0:
            first = min(t, ticks) // 32
            seen = range(max(0, first - 6), first + 8)  # (the view reaches back too)
            for i, port in enumerate(FS_PORTS[:clients]):
                want = [[cx, i * 2] for cx in seen if (port, cx) not in came]
                send({"t": "lod_sub", "si": 1, "res": res, "act": "want", "c": want}, port=port)
                for cx, _ in want:
                    asked.setdefault((port, cx), t)
            if t >= ticks and not any((port, cx) not in came for port in FS_PORTS[:clients] for cx in seen):
                break
        g.F_tick = 0
        tick(1)
        most, some = max(most, int(g.F_tick)), some + (int(g.F_tick) > 0)
        for item in F.take_sent().values():
            for m in protocol.split_datagram(sent_data(item)):
                if m.get("t") == "lod" and m.get("res") == res and "none" not in m:
                    key = (int(item[1]), m["cx"])
                    if key not in came:
                        came.add(key)
                        slowest = max(slowest, t - asked.get(key, t))
    return most, some, asked, came, slowest


for fs_n in (1, 8):
    for fs_res in (2, 8):
        fs_most, fs_some, fs_asked_for, fs_came, fs_slowest = fs_walk(fs_n, fs_res, 320)
        check(0 < fs_most <= 240 + min(fs_n, 4) * FS_LINE, f"{fs_n} along a coast, cells of {fs_res}: at most {fs_most} tiles a tick, in {fs_some} ticks")
        check(set(fs_asked_for) == fs_came, f"and all {len(fs_asked_for)} chunks come: {len(fs_came)}")
        print(f"  coast: {fs_n} client(s), cells of {fs_res}: most {fs_most} tiles a tick, {fs_some} ticks, {len(fs_came)}/{len(fs_asked_for)} chunks, slowest {fs_slowest} ticks")

# A chunk whose row is kept is asked for again: its shore is not read again. One whose ground changes while its shore is
# half read is read from the start.
fs_game(1)
lua.execute("""
local far = package.loaded["scripts.far_shore"]
F_steps, F_begun = 0, 0
local step, begin = far.step, far.begin
far.step = function(...) F_steps = F_steps + 1 return step(...) end
far.begin = function(...) F_begun = F_begun + 1 return begin(...) end""")
for fs_res in (2, 8):
    send({"t": "lod_sub", "si": 1, "res": fs_res, "act": "want", "c": [[0, 1]]})
    tick(30)
    g.F_steps = 0
    send({"t": "lod_sub", "si": 1, "res": fs_res, "act": "want", "c": [[0, 1]]})
    tick(30)
    check(int(g.F_steps) == 0 and g.storage.f3d.lod.shore is None, f"cells of {fs_res}: a kept row's shore is not read again ({g.F_steps} pieces)")
F.take_sent()
g.package.loaded["scripts.lod"].on_chunk_charted(lua.table_from({"surface_index": 1, "position": {"x": 0, "y": 1}}, recursive=True))
send({"t": "lod_sub", "si": 1, "res": 2, "act": "want", "c": [[0, 1]]})
for _ in range(20):
    tick(1)
    if g.storage.f3d.lod.shore is not None and g.storage.f3d.lod.shore.w is not None:
        break
fs_begun = int(g.F_begun)
check(g.storage.f3d.lod.shore is not None and g.storage.f3d.lod.shore.w is not None, "a coast of cells of 2 takes more than a tick")
fs_laid("water", [(12, 33), (13, 33)])
check(g.storage.f3d.lod.shore is None, "a change of its ground takes back what was read")
tick(30)
fs_rows = [m for item in F.take_sent().values() for m in protocol.split_datagram(sent_data(item)) if m.get("t") == "lod" and m.get("res") == 2]
check(int(g.F_begun) == fs_begun + 1 and len(fs_rows) == 1, f"and it is read again and sent once: {g.F_begun} {fs_begun} {len(fs_rows)}")
# The map's list spends a little of the same share first, tick after tick: a coast of the finest cells comes all the same.
fs_game(1)
lua.execute("""
local budget = package.loaded["scripts.budget"]
local begin = budget.begin
budget.begin = function() begin() budget.spend(5, "lod") end""")
send({"t": "lod_sub", "si": 1, "res": 2, "act": "want", "c": [[0, 1]]})
tick(60)
fs_came = [m for item in F.take_sent().values() for m in protocol.split_datagram(sent_data(item)) if m.get("t") == "lod" and m.get("res") == 2]
check(len(fs_came) == 1 and "none" not in fs_came[0], f"a coast dearer than a tick's room for far cells doesn't wait for good: {len(fs_came)}")
F.multiplayer = False
