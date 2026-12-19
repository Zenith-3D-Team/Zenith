# Bridge test slice 65_scan_chunk_idx.py
# Verifies /f3d-bs scan_chunk_idx (Permanent, default on):
#   - Switch registration, /f3d-bs toggling (on/off/default), and storage cleanup when off.
#   - 32x32 chunk-indexed tracking across belts, splitters, loaders, inserters, drills,
#     furnaces, assembling machines, and chests.
#   - Exact on vs off scan equivalence at r=320 across initial scan, incremental walking
#     (adding/dropping only newly entered/exited chunks without redundant bs.load churn on
#     already-loaded stationary belts), build, mine, die, rotate, fast-replace/upgrade,
#     chunk generation/deletion, and lazy rebuild on save/load migration.
#   - Unhandled mutation fallback and two-peer determinism (F_flatten(storage)).

fresh_world()

BX65, BY65 = 8200.5, 8200.5
H65 = {"t": "hello", "v": 1, "sid": "idx-65", "w": 1, "z": 1, "bl": 1, "bs": 1}


def opt65(param):
    return g.package.loaded["scripts.belt_sim"].option_command(param)


def ck65(x, y):
    cx, cy = int(x // 32), int(y // 32)
    return (cx + 32768) * 65536 + (cy + 32768)


# 0. /f3d-bs switch registration and toggling
bs65 = g.package.loaded["scripts.belt_sim"]
check(bool(bs65.OPTIONS.scan_chunk_idx) is True, "scan_chunk_idx defaults to true in belt_sim.OPTIONS")
check("scan_chunk_idx" in list(bs65.OPTION_ORDER.values()), "scan_chunk_idx listed in OPTION_ORDER")
check("scan_chunk_idx on" in str(opt65("")[1]), "/f3d-bs lists scan_chunk_idx on")
opt65("scan_chunk_idx off")
check("scan_chunk_idx off" in str(opt65("")[1]), "/f3d-bs scan_chunk_idx off disables switch")
opt65("scan_chunk_idx default")
check("scan_chunk_idx on" in str(opt65("")[1]), "/f3d-bs scan_chunk_idx default restores on")


def setup_factory_65(base_x, base_y):
    ents = []
    coords = []
    # Stationary core belts + splitters + loader + machines + chests + inserters + drills across multiple chunks
    for dx in (-40, -8, 0, 16, 40, 80, 128, 224, 304):
        for dy in (-32, 0, 32, 160):
            b = spawn("transport-belt", base_x + dx, base_y + dy, force="player", direction=4)
            F.put_on_belt(b, 1, "iron-plate", 0.25, 65000 + len(ents))
            F["raise"]("script_raised_built", lua.table_from({"entity": b}))
            ents.append(("belt", b))
            coords.append((dx, dy))
    sp = spawn("splitter", base_x + 4, base_y + 1, force="player", direction=4)
    ld = spawn("loader", base_x + 8, base_y + 1, force="player", direction=4)
    ins = spawn("inserter", base_x + 1, base_y + 1, force="player", direction=4)
    dr = spawn("electric-mining-drill", base_x + 12, base_y + 4, force="player", direction=4)
    fur = spawn("stone-furnace", base_x + 14, base_y + 4, force="player")
    asm = spawn("assembling-machine-1", base_x + 18, base_y + 4, force="player")
    ch = spawn("wooden-chest", base_x + 2, base_y + 1, force="player")
    lch = spawn("requester-chest", base_x + 2, base_y + 3, force="player")
    ug_in = spawn("underground-belt", base_x + 34, base_y + 2, force="player", direction=4, type="input")
    ug_out = spawn("underground-belt", base_x + 37, base_y + 2, force="player", direction=4, type="output")
    F.pair_undergrounds(ug_in, ug_out)
    for tag, e in (("splitter", sp), ("loader", ld), ("inserter", ins), ("drill", dr),
                   ("furnace", fur), ("assembler", asm), ("chest", ch), ("lchest", lch),
                   ("ug_in", ug_in), ("ug_out", ug_out)):
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
        ents.append((tag, e))
    return ents


def run_equiv_65(idx_on):
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 320})
    opt65("scan_chunk_idx " + ("on" if idx_on else "off"))
    hello = {**H65, **({"bin": protocol.WIRE_VERSION} if BINARY else {})}
    send(hello)
    send({"t": "budget", "u": 4000})
    send({"t": "focus", "x": fixed(BX65), "y": fixed(BY65), "r": 320})
    send({"t": "bfar", "r": 320, "n": 320, "m": 0})
    ents = setup_factory_65(BX65, BY65)

    def step_and_collect(ticks):
        msgs = []
        for _ in range(ticks):
            if (int(g.game.tick) + 1) % 100 == 0:
                send(hello)
            tick(1)
            msgs.extend(take())
        return msgs

    # Count find_entities_filtered calls from belt_sim_scan.lua
    lua.execute("""
    local s = game.surfaces[1]
    F._idx65_orig_find = s.find_entities_filtered
    F._idx65_scan_finds = 0
    s.find_entities_filtered = function(f)
      local info = debug.getinfo(2, "S")
      if info and info.short_src and info.short_src:find("belt_sim_scan.lua", 1, true) then
        F._idx65_scan_finds = F._idx65_scan_finds + 1
      end
      return F._idx65_orig_find(f)
    end
    """)
    try:
        # Initial load at r=320 (441 chunks): finishes in a few ticks
        init_msgs = step_and_collect(40)
        bs_mod = g.package.loaded["scripts.belt_sim"]
        sc_init = lua.eval("""(function()
          local b = storage.f3d.bs
          local sc = b and b.scan
          local out = {}
          if sc then
            for i = 1, sc.n do
              local p = sc.ents[i].position
              out[string.format("%.2f,%.2f", p.x, p.y)] = sc.rings[i]
            end
          end
          local heads = {}
          return { n = sc and sc.n or 0, rings = out, fr = b and b.sq and b.sq[3] }
        end)()""")
        loaded_after_init = int(bs_mod.counts.loaded)
        finds_after_init = int(g.F._idx65_scan_finds)

        # Walk incrementally across chunk boundaries (+20, +20, +20, -20) at r=320
        walk_loaded_deltas = []
        walk_frs = []
        walk_scan_sets = []
        for step_idx, wx in enumerate((BX65 + 20.0, BX65 + 40.0, BX65 + 60.0, BX65 + 40.0)):
            l0 = int(bs_mod.counts.loaded)
            send({"t": "focus", "x": fixed(wx), "y": fixed(BY65), "r": 320})
            w_msgs = step_and_collect(30)
            walk_loaded_deltas.append(int(bs_mod.counts.loaded) - l0)
            heads = [m["fr"] for m in of_type(w_msgs, "bs") if "fr" in m]
            if heads:
                walk_frs.append(int(heads[-1]))
            snap = lua.eval("""(function()
              local b = storage.f3d.bs
              local sc = b and b.scan
              local out = {}
              if sc then
                for i = 1, sc.n do
                  local p = sc.ents[i].position
                  out[string.format("%.2f,%.2f", p.x, p.y)] = sc.rings[i]
                end
              end
              return out
            end)()""")
            walk_scan_sets.append(dict(snap))

        finds_after_walk = int(g.F._idx65_scan_finds) - finds_after_init

        # Mutations while at BX65+40, BY65:
        # 1) Build via on_built_entity & on_robot_built_entity
        b_new1 = spawn("transport-belt", BX65 + 44.0, BY65 + 1.0, force="player", direction=4)
        F["raise"]("on_built_entity", lua.table_from({"entity": b_new1, "player_index": 1}))
        b_new2 = spawn("transport-belt", BX65 + 45.0, BY65 + 1.0, force="player", direction=4)
        F["raise"]("on_robot_built_entity", lua.table_from({"entity": b_new2}))
        step_and_collect(18)

        # 2) Rotate underground belt & plain belt
        ug_in = [e for tag, e in ents if tag == "ug_in"][0]
        ug_in.direction = 12
        F["raise"]("on_player_rotated_entity", lua.table_from({"entity": ug_in}))
        b_new1.direction = 8
        F["raise"]("on_player_rotated_entity", lua.table_from({"entity": b_new1}))
        step_and_collect(18)

        # 3) Fast-replace / upgrade belt without mined event
        b_new1.destroy()
        b_up = spawn("fast-transport-belt", BX65 + 44.0, BY65 + 1.0, force="player", direction=8)
        F["raise"]("on_built_entity", lua.table_from({"entity": b_up, "player_index": 1}))
        step_and_collect(18)

        # 4) Mine (player + robot) and die (combat / entity_died)
        F["raise"]("on_player_mined_entity", lua.table_from({"entity": b_up, "player_index": 1}))
        b_up.destroy()
        F["raise"]("on_entity_died", lua.table_from({"entity": b_new2}))
        b_new2.destroy()
        step_and_collect(18)

        snap_after_muts = lua.eval("""(function()
          local b = storage.f3d.bs
          local sc = b and b.scan
          local out = {}
          if sc then
            for i = 1, sc.n do
              local p = sc.ents[i].position
              out[string.format("%.2f,%.2f", p.x, p.y)] = sc.rings[i]
            end
          end
          local loaded = {}
          for u, rec in pairs(b and b.belts or {}) do
            loaded[string.format("%.2f,%.2f", rec[2], rec[3])] = true
          end
          return { rings = out, loaded = loaded }
        end)()""")

        return {
            "init_rings": dict(sc_init["rings"]),
            "init_fr": int(sc_init["fr"]),
            "loaded_after_init": loaded_after_init,
            "finds_after_init": finds_after_init,
            "finds_after_walk": finds_after_walk,
            "walk_loaded_deltas": walk_loaded_deltas,
            "walk_frs": walk_frs,
            "walk_scan_sets": walk_scan_sets,
            "after_muts_rings": dict(snap_after_muts["rings"]),
            "after_muts_loaded": dict(snap_after_muts["loaded"]),
            "idx_added": int(bs_mod.counts.idx_added or 0),
            "idx_dropped": int(bs_mod.counts.idx_dropped or 0),
            "idx_hits": int(bs_mod.counts.idx_hits or 0),
        }
    finally:
        lua.execute("""
        local s = game.surfaces[1]
        if F._idx65_orig_find then s.find_entities_filtered = F._idx65_orig_find; F._idx65_orig_find = nil end
        """)


res_on = run_equiv_65(True)
res_off = run_equiv_65(False)

check(res_on["init_rings"] == res_off["init_rings"] and len(res_on["init_rings"]) >= 38,
      f"scan_chunk_idx: initial scan exact equivalence ON vs OFF ({len(res_on['init_rings'])} belts)")
check(res_on["init_fr"] == 320 and res_off["init_fr"] == 320,
      f"scan_chunk_idx: published == 320 on initial scan (on={res_on['init_fr']}, off={res_off['init_fr']})")
check(all(fr == 320 for fr in res_on["walk_frs"]) and len(res_on["walk_frs"]) == 4,
      f"scan_chunk_idx: published == 320 stays responsive while walking: {res_on['walk_frs']}")
check(res_on["walk_scan_sets"] == res_off["walk_scan_sets"],
      f"scan_chunk_idx: walking scan_sets match OFF identically across all 4 steps")
check(res_on["walk_loaded_deltas"] == [0, 0, 0, 0],
      f"scan_chunk_idx: walking without entering new belts causes 0 redundant bs.load churn: {res_on['walk_loaded_deltas']}")
check(res_on["after_muts_rings"] == res_off["after_muts_rings"]
      and res_on["after_muts_loaded"] == res_off["after_muts_loaded"],
      f"scan_chunk_idx: build/rotate/fast-replace/mine/die equivalence ON vs OFF")
check(res_on["idx_added"] > 0 and res_on["idx_dropped"] > 0 and res_on["idx_hits"] > 0,
      f"scan_chunk_idx: incremental chunk add/drop/hits recorded: added={res_on['idx_added']}, dropped={res_on['idx_dropped']}, hits={res_on['idx_hits']}")
check(res_on["finds_after_walk"] < 400,
      f"scan_chunk_idx: walking uses far fewer find_entities_filtered calls than full-square scan ({res_on['finds_after_walk']} vs off={res_off['finds_after_walk']})")


# 2. Direct per-chunk category verification (belts, splitters, loaders, inserters, drills, furnaces, assemblers, chests),
#    fast-replace non-belt, chunk generation/deletion, lazy migration rebuild, and unhandled mutation fallback.
fresh_world()
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
opt65("scan_chunk_idx on")
hello65 = {**H65, **({"bin": protocol.WIRE_VERSION} if BINARY else {})}
send(hello65)
send({"t": "budget", "u": 4000})
send({"t": "focus", "x": fixed(BX65), "y": fixed(BY65), "r": 96})
send({"t": "bfar", "r": 96, "n": 96, "m": 0})
ents2 = setup_factory_65(BX65, BY65)
for _ in range(18):
    tick(1)
    take()

chunk0_key = ck65(BX65, BY65)
cat_counts = lua.eval(f"""(function()
  local idx = storage.f3d.scan_chunk_idx
  local c = idx and idx.chunks and idx.chunks[{chunk0_key}]
  if not c then return nil end
  local function cnt(t)
    local n = 0
    for _ in pairs(t or {{}}) do n = n + 1 end
    return n
  end
  return {{
    belts = cnt(c.belts),
    actors = cnt(c.actors),
    machines = cnt(c.machines),
    chests = cnt(c.chests),
  }}
end)()""")
check(cat_counts is not None and int(cat_counts["belts"]) >= 4 and int(cat_counts["actors"]) >= 2
      and int(cat_counts["machines"]) >= 2 and int(cat_counts["chests"]) >= 2,
      f"scan_chunk_idx: all 4 entity categories indexed in chunk: {dict(cat_counts) if cat_counts else None}")

# Fast-replace chest & inserter without mined event -> old invalid removed, new present
ch_old = [e for tag, e in ents2 if tag == "chest"][0]
ch_old_u = int(ch_old.unit_number)
ch_old.destroy()
ch_new = spawn("storage-chest", BX65 + 2, BY65 + 1, force="player")
F["raise"]("on_built_entity", lua.table_from({"entity": ch_new, "player_index": 1}))
ch_new_u = int(ch_new.unit_number)
has_old_ch, has_new_ch = lua.eval(f"""(function()
  local idx = storage.f3d.scan_chunk_idx
  local c = idx.chunks[{chunk0_key}]
  return c.chests[{ch_old_u}] ~= nil, c.chests[{ch_new_u}] ~= nil and idx.ent_chunk[{ch_old_u}] == nil
end)()""")
check(not has_old_ch and has_new_ch, "scan_chunk_idx: fast-replace chest drops invalid old and adds new")

# Chunk generation & deletion invalidation
far_cx, far_cy = int((BX65 + 64) // 32), int(BY65 // 32)
far_ck = (far_cx + 32768) * 65536 + (far_cy + 32768)
F["raise"]("on_chunk_deleted", lua.table_from({"surface_index": 1, "positions": lua.table_from([{"x": far_cx, "y": far_cy}])}))
del_ok = lua.eval(f"(function() local idx = storage.f3d.scan_chunk_idx; return idx.chunks[{far_ck}] == nil and idx.active_chunks[{far_ck}] == nil end)()")
check(bool(del_ok), "scan_chunk_idx: on_chunk_deleted removes chunk from idx.chunks and active_chunks")

F["raise"]("on_chunk_generated", lua.table_from({"surface": g.game.surfaces[1], "position": lua.table_from({"x": far_cx, "y": far_cy})}))
for _ in range(12):
    tick(1)
    take()
gen_ok = lua.eval(f"(function() local idx = storage.f3d.scan_chunk_idx; return idx.chunks[{far_ck}] ~= nil end)()")
check(bool(gen_ok), "scan_chunk_idx: on_chunk_generated triggers clean re-index when inside active square")

# Save/load migration: clear storage.f3d.scan_chunk_idx = nil and verify lazy rebuild without redundant bs.load
bs2 = g.package.loaded["scripts.belt_sim"]
rebuilds0 = int(bs2.counts.idx_rebuilds or 0)
loaded0 = int(bs2.counts.loaded)
lua.execute("storage.f3d.scan_chunk_idx = nil")
for _ in range(14):
    tick(1)
    take()
rebuilds1 = int(bs2.counts.idx_rebuilds or 0)
loaded1 = int(bs2.counts.loaded)
mig_ok = lua.eval(f"(function() local idx = storage.f3d.scan_chunk_idx; return idx ~= nil and idx.chunks[{chunk0_key}] ~= nil end)()")
check(bool(mig_ok) and rebuilds1 > rebuilds0 and loaded1 == loaded0,
      f"scan_chunk_idx: lazy migration rebuilds nil storage.f3d.scan_chunk_idx without redundant bs.load ({rebuilds0}->{rebuilds1}, loaded {loaded0}->{loaded1})")

# Unhandled mutation fallback: spawn belt WITHOUT any event inside an indexed chunk + actor pointing to it
empty_cx, empty_cy = int((BX65 - 64) // 32), int((BY65 - 64) // 32)
empty_ck = (empty_cx + 32768) * 65536 + (empty_cy + 32768)
ex, ey = empty_cx * 32 + 4.5, empty_cy * 32 + 4.5
unhandled_belt = spawn("transport-belt", ex, ey, force="player", direction=4)
unhandled_u = int(unhandled_belt.unit_number)
ins_fb = spawn("inserter", ex - 1, ey, force="player", direction=4)
ins_fb.drop_target = unhandled_belt
F["raise"]("script_raised_built", lua.table_from({"entity": ins_fb}))
for _ in range(12):
    tick(1)
    take()
fb_ok = lua.eval(f"(function() local idx = storage.f3d.scan_chunk_idx; local c = idx.chunks[{empty_ck}]; return c ~= nil and c.belts[{unhandled_u}] ~= nil and (package.loaded['scripts.belt_sim'].counts.idx_fallbacks or 0) >= 1 end)()")
check(bool(fb_ok), "scan_chunk_idx: unhandled mutation detected and recovered cleanly via chunk re-index fallback")

# Toggle off clears storage.f3d.scan_chunk_idx; toggle back on lazily rebuilds
opt65("scan_chunk_idx off")
for _ in range(8):
    tick(1)
    take()
cleared_ok = lua.eval("storage.f3d.scan_chunk_idx == nil")
check(bool(cleared_ok), "scan_chunk_idx off clears storage.f3d.scan_chunk_idx cleanly")
opt65("scan_chunk_idx default")
for _ in range(12):
    tick(1)
    take()
restored_ok = lua.eval(f"(function() local idx = storage.f3d.scan_chunk_idx; return idx ~= nil and idx.chunks[{chunk0_key}] ~= nil end)()")
check(bool(restored_ok), "scan_chunk_idx back on lazily rebuilds index")


# 3. Two-peer determinism (F_load_peer + F_flatten(storage))
fresh_world()
tp_raw_next, tp_raw_pairs = g.next, g.pairs
lua.execute("""
local raw_next = next
local function kcmp(a, b)
  local ta, tb = type(a), type(b)
  if ta ~= tb then return ta < tb end
  if ta == "number" or ta == "string" then return a < b end
  if ta == "boolean" then return (not a) and b end
  return tostring(a) < tostring(b)
end
local function sorted_keys(t)
  local ks = {}
  for k in raw_next, t do ks[#ks + 1] = k end
  table.sort(ks, kcmp)
  return ks
end
function next(t, k)
  if raw_next(t) == nil then return nil end
  local ks = sorted_keys(t)
  local i = 0
  if k ~= nil then
    for j = 1, #ks do
      if rawequal(ks[j], k) then i = j; break end
    end
  end
  local nk = ks[i + 1]
  if nk == nil then return nil end
  return nk, rawget(t, nk)
end
function pairs(t)
  local mt = getmetatable(t)
  if mt and mt.__pairs then return mt.__pairs(t) end
  local ks = sorted_keys(t)
  local i = 0
  return function()
    i = i + 1
    local k = ks[i]
    if k == nil then return nil end
    return k, rawget(t, k)
  end, t, nil
end
if not F_load_peer then
  function F_load_peer(control_path)
    local saved = {}
    for k, v in pairs(package.loaded) do
      if type(k) == "string" and k:sub(1, 8) == "scripts." then saved[k] = v end
    end
    for k in pairs(saved) do package.loaded[k] = nil end
    local function req(name)
      local v = package.loaded[name]
      if v ~= nil then return v end
      for _, searcher in ipairs(package.searchers) do
        local loader, extra = searcher(name)
        if type(loader) == "function" then
          local r = loader(name, extra)
          if package.loaded[name] == nil then package.loaded[name] = r == nil and true or r end
          return package.loaded[name]
        end
      end
      error("F_load_peer: no module " .. tostring(name))
    end
    local old_require = require
    local old_handlers, old_on_init, old_on_load, old_on_config = F.handlers, F.on_init, F.on_load, F.on_config
    local old_commands, old_command, old_zenith = F.commands, F.command, F.remote.zenith
    F.handlers, F.commands, F.remote.zenith = {}, {}, nil
    require = req
    assert(loadfile(control_path))()
    require = old_require
    local peer = { handlers = F.handlers, on_load = F.on_load, loaded = {} }
    for k, v in pairs(package.loaded) do
      if type(k) == "string" and k:sub(1, 8) == "scripts." then peer.loaded[k] = v end
    end
    peer.loaded["scripts.barrier"].rethrow = true
    for k in pairs(peer.loaded) do package.loaded[k] = saved[k] end
    F.handlers, F.on_init, F.on_load, F.on_config = old_handlers, old_on_init, old_on_load, old_on_config
    F.commands, F.command, F.remote.zenith = old_commands, old_command, old_zenith
    return peer
  end
  local function is_object(v) return type(v) == "table" and getmetatable(v) ~= nil end
  function F_deep_copy(v, memo)
    memo = memo or {}
    if type(v) ~= "table" or is_object(v) then return v end
    if memo[v] then return memo[v] end
    local out = {}
    memo[v] = out
    for k, x in pairs(v) do out[F_deep_copy(k, memo)] = F_deep_copy(x, memo) end
    return out
  end
  local function key_str(k)
    if is_object(k) then return "<obj " .. tostring(k) .. ">"
    elseif type(k) == "number" then return string.format("%.17g", k) end
    return type(k) .. ":" .. tostring(k)
  end
  local function val_str(v)
    if is_object(v) then return "<obj " .. tostring(v) .. ">"
    elseif type(v) == "number" then return string.format("%.17g", v) end
    return type(v) .. ":" .. tostring(v)
  end
  function F_flatten(root)
    local lines, stack = {}, {}
    local function walk(t, path)
      if stack[t] then lines[#lines + 1] = path .. " = <cycle>"; return end
      stack[t] = true
      local any = false
      for k, v in pairs(t) do
        any = true
        local p = path .. "/" .. key_str(k)
        if type(v) == "table" and not is_object(v) then walk(v, p) else lines[#lines + 1] = p .. " = " .. val_str(v) end
      end
      if not any then lines[#lines + 1] = path .. " = {}" end
      stack[t] = nil
    end
    walk(root, "")
    table.sort(lines)
    return table.concat(lines, "\\n")
  end
  local function raise_on(handlers, id, data)
    local f = handlers[id]
    if f then data.name = id; data.tick = game.tick; f(data) end
  end
  function F_two_tick(peer_a, peer_b)
    game.tick = game.tick + 1
    local queue = F.destroyed_queue
    F.destroyed_queue = {}
    for _, p in ipairs({ peer_a, peer_b }) do
      storage = p.storage
      for _, n in ipairs(queue) do
        raise_on(p.handlers, defines.events.on_object_destroyed, { registration_number = n, useful_id = 0, type = 1 })
      end
      raise_on(p.handlers, defines.events.on_tick, {})
      p.storage = storage
    end
    storage = peer_a.storage
  end
  function F_two_packet(peer_a, peer_b, payload, port)
    for _, p in ipairs({ peer_a, peer_b }) do
      storage = p.storage
      raise_on(p.handlers, defines.events.on_udp_packet_received, { payload = payload, source_port = port, player_index = 0 })
      p.storage = storage
    end
    storage = peer_a.storage
  end
end
""")

try:
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
    peer_a = g.F_load_peer(str(MOD / "control.lua"))
    h0 = F.handlers
    F.handlers = peer_a.handlers
    peer_a.on_load()

    import json as _json
    h_tp = {"t": "hello", "v": 1, "sid": "tp-65", "w": 1, "z": 1, "bl": 1, "bs": 1,
            **({"bin": protocol.WIRE_VERSION} if BINARY else {})}
    send(h_tp)
    send({"t": "focus", "x": fixed(BX65), "y": fixed(BY65), "r": 96})
    send({"t": "bfar", "r": 96, "n": 96, "m": 0})
    tick(10)
    F.take_sent()

    peer_b = g.F_load_peer(str(MOD / "control.lua"))
    peer_a["storage"] = g.storage
    peer_b["storage"] = g.F_deep_copy(g.storage)
    g.storage = peer_b["storage"]
    if peer_b["on_load"]:
        peer_b["on_load"]()
    g.storage = peer_a["storage"]
    # A loading peer reads its switch caches in on_load (control.lua), not at its first on_tick: an event before
    # that tick took the 0.3.3 paths off on that peer only (f3d_cd_sigs diverged with circuit_ev_034 on).
    pb_perf = peer_b["loaded"]["scripts.perf"]
    pb_opts = peer_b["loaded"]["scripts.belt_sim_options"]
    check(pb_perf.F.circuit_ev_034 == pb_perf.OPTIONS.circuit_ev_034 and pb_perf.F.opt_034_master is not None
          and pb_opts.O.scan_retain_034 == pb_opts.OPTIONS.scan_retain_034,
          "scan_chunk_idx: a loading peer has /f3d-perf and /f3d-bs switches read in on_load (before any tick)")

    tp_b1 = spawn("transport-belt", BX65 + 3, BY65 + 3, force="player", direction=4)
    tp_b2 = spawn("transport-belt", BX65 + 4, BY65 + 3, force="player", direction=4)
    tp_ch = spawn("wooden-chest", BX65 + 5, BY65 + 3, force="player")
    for e in (tp_b1, tp_b2, tp_ch):
        for p_ in (peer_a, peer_b):
            g.storage = p_["storage"]
            h = p_["handlers"][g.defines.events.script_raised_built]
            h(lua.table_from({"name": g.defines.events.script_raised_built, "tick": g.game.tick, "entity": e}))
            p_["storage"] = g.storage
        g.storage = peer_a["storage"]

    for _ in range(16):
        g.F_two_tick(peer_a, peer_b)

    # Walk + delete chunk across both peers
    g.F_two_packet(peer_a, peer_b, _json.dumps({"t": "focus", "x": fixed(BX65 + 24), "y": fixed(BY65), "r": 96}), CLIENT_PORT)
    for _ in range(12):
        g.F_two_tick(peer_a, peer_b)

    del_cx, del_cy = int((BX65 + 64) // 32), int(BY65 // 32)
    for p_ in (peer_a, peer_b):
        g.storage = p_["storage"]
        h = p_["handlers"][g.defines.events.on_chunk_deleted]
        h(lua.table_from({"name": g.defines.events.on_chunk_deleted, "tick": g.game.tick, "surface_index": 1, "positions": lua.table_from([{"x": del_cx, "y": del_cy}])}))
        p_["storage"] = g.storage
    g.storage = peer_a["storage"]

    for _ in range(12):
        g.F_two_tick(peer_a, peer_b)

    flat_a = g.F_flatten(peer_a["storage"])
    flat_b = g.F_flatten(peer_b["storage"])
    if flat_a != flat_b:
        la, lb = set(str(flat_a).splitlines()), set(str(flat_b).splitlines())
        print("ONLY IN A:", sorted(la - lb)[:20])
        print("ONLY IN B:", sorted(lb - la)[:20])
    check(flat_a == flat_b, "scan_chunk_idx: two-peer storage determinism holds across build, walk, and chunk delete")
    F.handlers = h0
finally:
    g.next, g.pairs = tp_raw_next, tp_raw_pairs
