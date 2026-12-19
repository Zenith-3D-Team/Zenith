# Bridge test slice 75_bridge_budgets.py
# Regression tests for Item 4 bridge budget guards:
#   (a) catch_up_fn maintains `seen` unconditionally (even when lane_wake_034=false and force=true)
#       so cascading splitter diamond DAGs visit each (unit, side) at most once, enforces
#       H.CATCH_MAX_VISITS per call, and respects M.extra_units on read_cause == "tail".
#   (b) load_chain() bounds its DFS expansion loop by math.max(8, floor(limit / H.TARGET_UNITS))
#       so tight limits do not sweep long horizontal bus chains only to discard order/pre_map.

fresh_world()

BX75, BY75 = 10420.5, 10420.5
H75 = {"t": "hello", "v": 1, "sid": "b75-budgets", "w": 1, "z": 0, "b": 1, "bl": 1, "bs": 1}


def b75_opt(param):
    out = g.package.loaded["scripts.belt_sim"].option_command(param)
    return [str(x) for x in to_py(out)]


def b75_step(n=1):
    for _ in range(n):
        tick(1)
        F.take_sent()


# Establish a client session centered near (BX75, BY75) and turn lane_wake_034 OFF (tail_opt dead under force=true).
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 128})
send(H75, port=CLIENT_PORT)
send({"t": "focus", "x": fixed(BX75 + 40), "y": fixed(BY75), "r": 128}, port=CLIENT_PORT)
send({"t": "bfar", "r": 0, "n": 128, "m": 0}, port=CLIENT_PORT)
b75_opt("lane_wake_034 off")
b75_opt("det_tail_opt on")
b75_step(3)

# (a1) Diamond DAG of 4 chained diamonds (depth 0..8, 13 nodes total: 1->2->1->2->1->2->1->2->1).
# Without unconditional `seen`, recursive calls fan out to 61 entries (exponential in depth).
dag_layers = []
for li in range(9):
    width = 2 if (li % 2 == 1) else 1
    layer = []
    for wi in range(width):
        e = spawn("splitter", BX75 + li * 2, BY75 + wi * 3, force="player", direction=4, lines=8)
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
        layer.append(e)
    dag_layers.append(layer)
b75_step(15)

dag_units = [[int(e.unit_number) for e in layer] for layer in dag_layers]
dag_res = to_py(lua.eval("""function(layers)
  local bsm = package.loaded["scripts.belt_sim"]
  local read_mod = package.loaded["scripts.belt_sim_read"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 60 do
        local name, val = debug.getupvalue(fn, i)
        if not name then break end
        if name == "H" and type(val) == "table" and val.new_payload then
          H = val
          break
        end
      end
    end
    if H then break end
  end
  local b = storage.f3d.bs
  local now = game.tick
  local all_u = {}
  for li = 1, #layers do
    for wi = 1, #layers[li] do
      local u = layers[li][wi]
      all_u[#all_u + 1] = u
      local rec = b.belts[u]
      assert(rec, "missing belt record for unit " .. tostring(u))
      rec[7] = (li < #layers) and layers[li + 1] or {}
      for k = 1, 8 do
        local lr = b.lanes[u * 8 + k]
        if lr then lr[5] = now - 10; lr[6] = now - 10 end
      end
    end
  end
  local target_fn = read_mod.catch_up
  local calls = 0
  local pair_counts = {}
  local max_pair = 0
  local function hook()
    local info = debug.getinfo(2, "f")
    if info and info.func == target_fn then
      calls = calls + 1
      local _, u = debug.getlocal(2, 2)
      local _, d = debug.getlocal(2, 5)
      local _, s = debug.getlocal(2, 6)
      if u ~= nil and d ~= nil and d <= H.CATCH_DEPTH then
        local pk = tostring(u) .. ":" .. tostring(s)
        pair_counts[pk] = (pair_counts[pk] or 0) + 1
        if pair_counts[pk] > max_pair then max_pair = pair_counts[pk] end
      end
    end
  end
  local p = H.new_payload(1)
  local prev_c = H.set_cause("catch")
  debug.sethook(hook, "c")
  local ok, err = pcall(target_fn, b, layers[1][1], 300, p, 0, nil, true)
  debug.sethook()
  H.set_cause(prev_c)
  assert(ok, err)
  local read_now = 0
  for _, u in ipairs(all_u) do
    for k = 1, 8 do
      local lr = b.lanes[u * 8 + k]
      if lr and lr[5] == now then read_now = read_now + 1; break end
    end
  end
  return { calls = calls, read_now = read_now, unique = #all_u, max_pair = max_pair,
           max_cap = H.CATCH_MAX_VISITS }
end""")(lua.table_from([lua.table_from(layer) for layer in dag_units])))

check(dag_res["max_cap"] == 64, f"H.CATCH_MAX_VISITS defaults to 64 (got {dag_res['max_cap']})")
check(dag_res["read_now"] == 13, f"diamond DAG visits all 13 unique nodes with force=true & lane_wake_034=off: {dag_res}")
# Root + at most 1 edge check per incoming edge (24 edges total -> <= 1 + 24 = 25 entries, vs 61 without seen).
check(dag_res["calls"] <= 25, f"diamond DAG avoids exponential fan-out (calls={dag_res['calls']} <= 25): {dag_res}")

# (a1b) Also verify per-side diamond DAG (only_side=0) visits each (unit, side) at most once for reads.
side_res = to_py(lua.eval("""function(layers)
  local bsm = package.loaded["scripts.belt_sim"]
  local read_mod = package.loaded["scripts.belt_sim_read"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 60 do
        local name, val = debug.getupvalue(fn, i)
        if not name then break end
        if name == "H" and type(val) == "table" and val.new_payload then
          H = val
          break
        end
      end
    end
    if H then break end
  end
  local b = storage.f3d.bs
  local now = game.tick
  for li = 1, #layers do
    for wi = 1, #layers[li] do
      local u = layers[li][wi]
      local rec = b.belts[u]
      rec[7] = (li < #layers) and layers[li + 1] or {}
      rec[14] = "splitter"
      -- Force both outputs on side 0 so next_catch_side keeps only_side=0 across the diamond.
      rec[15] = { 0, 0, 0, 0, layers[li + 1] and layers[li + 1][1] or 0, 0, layers[li + 1] and layers[li + 1][2] or 0, 0 }
      for k = 1, 8 do
        local lr = b.lanes[u * 8 + k]
        if lr then lr[5] = now - 10; lr[6] = now - 10 end
      end
    end
  end
  local target_fn = read_mod.catch_up
  local seen_arg = {}
  local executed = {}
  local function hook()
    local info = debug.getinfo(2, "f")
    if info and info.func == target_fn then
      local _, u = debug.getlocal(2, 2)
      local _, d = debug.getlocal(2, 5)
      local _, s = debug.getlocal(2, 6)
      if u ~= nil and d ~= nil and d <= H.CATCH_DEPTH then
        local sk = u * 4 + (s or 2)
        if not seen_arg[sk] and not seen_arg[u * 4 + 2] then
          seen_arg[sk] = true
          executed[sk] = (executed[sk] or 0) + 1
        end
      end
    end
  end
  local p = H.new_payload(1)
  local prev_c = H.set_cause("catch")
  local ext_seen = {}
  debug.sethook(hook, "c")
  local ok, err = pcall(target_fn, b, layers[1][1], 300, p, 0, 0, true, ext_seen)
  debug.sethook()
  H.set_cause(prev_c)
  assert(ok, err)
  local max_exec = 0
  for _, c in pairs(executed) do
    if c > max_exec then max_exec = c end
  end
  local dup_ok = true
  for _, c in pairs(executed) do
    if c > 1 then dup_ok = false end
  end
  return { dup_ok = dup_ok, max_exec = max_exec, visits = ext_seen._visits or 0 }
end""")(lua.table_from([lua.table_from(layer) for layer in dag_units])))

check(side_res["dup_ok"] and side_res["max_exec"] == 1 and side_res["visits"] == 13,
      f"per-side diamond DAG visits each (unit, side) exactly once with force=true & lane_wake_034=off: {side_res}")

# (a2) Binary tree of 127 belts (depth 0..6, all <= CATCH_DEPTH=8) exceeds H.CATCH_MAX_VISITS=64.
tree_ents = []
for i in range(127):
    e = spawn("transport-belt", BX75 + 40 + (i % 16), BY75 + (i // 16), force="player", direction=4)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    tree_ents.append(e)
b75_step(25)

tree_units = [int(e.unit_number) for e in tree_ents]
tree_res = to_py(lua.eval("""function(units)
  local bsm = package.loaded["scripts.belt_sim"]
  local read_mod = package.loaded["scripts.belt_sim_read"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 60 do
        local name, val = debug.getupvalue(fn, i)
        if not name then break end
        if name == "H" and type(val) == "table" and val.new_payload then
          H = val
          break
        end
      end
    end
    if H then break end
  end
  local b = storage.f3d.bs
  local now = game.tick
  b.wake = {}
  for i = 1, #units do
    local u = units[i]
    local rec = b.belts[u]
    assert(rec, "missing tree belt " .. tostring(u))
    local left_i, right_i = i * 2, i * 2 + 1
    if left_i <= #units then
      rec[7] = { units[left_i], units[right_i] }
    else
      rec[7] = {}
    end
    for k = 1, 8 do
      local lr = b.lanes[u * 8 + k]
      if lr then lr[5] = now - 10; lr[6] = now - 10 end
    end
  end
  local p = H.new_payload(1)
  local ext_seen = {}
  local prev_c = H.set_cause("catch")
  read_mod.catch_up(b, units[1], 300, p, 0, nil, true, ext_seen)
  H.set_cause(prev_c)
  local read_nodes = 0
  local woke_nodes = 0
  for i = 1, #units do
    local u = units[i]
    for k = 1, 8 do
      local lr = b.lanes[u * 8 + k]
      if lr and lr[5] == now then read_nodes = read_nodes + 1; break end
    end
    if b.wake[u] then woke_nodes = woke_nodes + 1 end
  end
  return { visits = ext_seen._visits or 0, read_nodes = read_nodes, woke_nodes = woke_nodes,
           cap = H.CATCH_MAX_VISITS }
end""")(lua.table_from(tree_units)))

check(tree_res["visits"] == 64 and tree_res["read_nodes"] == 64,
      f"binary splitter tree with force=true & lane_wake_034=off respects CATCH_MAX_VISITS=64: {tree_res}")
check(tree_res["woke_nodes"] > 0,
      f"capped nodes beyond CATCH_MAX_VISITS are marked in b.wake: {tree_res}")

# (a3) Tail budget check fires even when lane_wake_034=false and force=true.
bud_ents = []
for i in range(3):
    e = spawn("transport-belt", BX75 + 70 + i, BY75, force="player", direction=4)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    bud_ents.append(e)
b75_step(10)
bud_units = [int(e.unit_number) for e in bud_ents]
bud_res = to_py(lua.eval("""function(units)
  local bsm = package.loaded["scripts.belt_sim"]
  local read_mod = package.loaded["scripts.belt_sim_read"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 60 do
        local name, val = debug.getupvalue(fn, i)
        if not name then break end
        if name == "H" and type(val) == "table" and val.new_payload then
          H = val
          break
        end
      end
    end
    if H then break end
  end
  local b = storage.f3d.bs
  local now = game.tick
  b.wake = {}
  for i = 1, #units do
    local u = units[i]
    local rec = b.belts[u]
    rec[7] = (i < #units) and { units[i + 1] } or {}
    for k = 1, 8 do
      local lr = b.lanes[u * 8 + k]
      if lr then lr[5] = now - 10; lr[6] = now - 10 end
    end
  end
  local prev_round = b.round
  local prev_x_ok = H.x_ok
  b.round = { x = bsm.extra_units - 1 }
  H.x_ok = true
  local p = H.new_payload(1)
  local prev_c = H.set_cause("tail")
  read_mod.catch_up(b, units[1], 300, p, 0, nil, true)
  H.set_cause(prev_c)
  b.round = prev_round
  H.x_ok = prev_x_ok
  local read_u1, read_u2 = false, false
  for k = 1, 8 do
    local lr1 = b.lanes[units[1] * 8 + k]
    local lr2 = b.lanes[units[2] * 8 + k]
    if lr1 and lr1[5] == now then read_u1 = true end
    if lr2 and lr2[5] == now then read_u2 = true end
  end
  return { read_u1 = read_u1, read_u2 = read_u2, woke_u2 = b.wake[units[2]] == true }
end""")(lua.table_from(bud_units)))

check(bud_res["read_u1"] and not bud_res["read_u2"] and bud_res["woke_u2"],
      f"tail catch_up_fn checks M.extra_units even when lane_wake_034=false & force=true: {bud_res}")

# (b) load_chain() bounds DFS expansions cleanly under tight limit.
bus_ents = []
for i in range(60):
    e = spawn("transport-belt", BX75 + 100 + i, BY75 + 20, force="player", direction=4)
    bus_ents.append(e)
for i in range(59):
    F.link_belts(bus_ents[i], bus_ents[i + 1])

# Build a synthetic scan table covering the 60 unloaded horizontal bus belts in the same ring.
bus_res = to_py(lua.eval("""function(ents)
  local bsm = package.loaded["scripts.belt_sim"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 60 do
        local name, val = debug.getupvalue(fn, i)
        if not name then break end
        if name == "H" and type(val) == "table" and val.new_payload and val.load_chain then
          H = val
          break
        end
      end
    end
    if H then break end
  end
  local b = storage.f3d.bs
  local sc = { ents = {}, units = {}, xs = {}, ys = {}, rings = {}, idx = {}, n = #ents, r = 10 }
  for i = 1, #ents do
    local e = ents[i]
    local u = e.unit_number
    b.belts[u] = nil
    sc.ents[i] = e
    sc.units[i] = u
    sc.xs[i] = e.position.x
    sc.ys[i] = e.position.y
    sc.rings[i] = 1
    sc.idx[u] = i
  end
  local function run_once(limit)
    local out_calls = 0
    local out_fn = H.outputs_of
    local function hook()
      local info = debug.getinfo(2, "f")
      if info and info.func == out_fn then
        out_calls = out_calls + 1
      end
    end
    local p = H.new_payload(1)
    debug.sethook(hook, "c")
    local ok, spent, done = pcall(H.load_chain, b, sc, 1, 5, limit, p)
    debug.sethook()
    assert(ok, spent)
    local loaded = {}
    for i = 1, #ents do
      if b.belts[sc.units[i]] then loaded[#loaded + 1] = i end
    end
    return { out_calls = out_calls, spent = spent, done = done, loaded = loaded }
  end
  local r1 = run_once(16)  -- node_cap = max(8, floor(16 / 2)) = 8
  local r2 = run_once(16)  -- next call loads belt #7 (forward progress)
  local r3 = run_once(24)  -- node_cap = max(8, floor(24 / 2)) = 12 (only 6 remain unloaded ahead -> 6)
  local r4 = run_once(4)   -- limit below 8*TARGET_UNITS still caps at floor of 8
  return { r1 = r1, r2 = r2, r3 = r3, r4 = r4, target_units = H.TARGET_UNITS }
end""")(lua.table_from(bus_ents)))

r1, r2, r3, r4 = bus_res["r1"], bus_res["r2"], bus_res["r3"], bus_res["r4"]
check(bus_res["target_units"] == 2, f"H.TARGET_UNITS is 2 (got {bus_res['target_units']})")
check(r1["out_calls"] == 8 and r1["done"] is False,
      f"load_chain(limit=16) bounds DFS to 8 nodes (not 60) and returns done=false: {r1}")
check(r1["loaded"] == [8],
      f"load_chain(limit=16) loads belt #8 first (downstream-before-upstream): {r1}")
check(r2["out_calls"] == 7 and r2["done"] is False,
      f"load_chain(limit=16) retry stops at newly loaded belt #8 (7 DFS calls): {r2}")
check(sorted(r2["loaded"]) == [7, 8],
      f"load_chain(limit=16) retry loads belt #7 (forward progress): {r2}")
check(r3["out_calls"] == 6 and r3["done"] is False and sorted(r3["loaded"]) == [6, 7, 8],
      f"load_chain(limit=24) stops at loaded belt #7 and loads belt #6 before hitting limit: {r3}")
check(r4["out_calls"] == 5 and r4["done"] is False and sorted(r4["loaded"]) == [5, 6, 7, 8],
      f"load_chain(limit=4) stops at loaded belt #6 and makes forward progress loading belt #5: {r4}")

# Also check a fresh 40-belt bus with limit=24 (node_cap=12) and limit=4 (node_cap=8).
bus2_ents = []
for i in range(40):
    e = spawn("transport-belt", BX75 + 100 + i, BY75 + 24, force="player", direction=4)
    bus2_ents.append(e)
for i in range(39):
    F.link_belts(bus2_ents[i], bus2_ents[i + 1])

bus2_res = to_py(lua.eval("""function(ents)
  local bsm = package.loaded["scripts.belt_sim"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 60 do
        local name, val = debug.getupvalue(fn, i)
        if not name then break end
        if name == "H" and type(val) == "table" and val.new_payload and val.load_chain then
          H = val
          break
        end
      end
    end
    if H then break end
  end
  local b = storage.f3d.bs
  local sc = { ents = {}, units = {}, xs = {}, ys = {}, rings = {}, idx = {}, n = #ents, r = 10 }
  for i = 1, #ents do
    local e = ents[i]
    local u = e.unit_number
    b.belts[u] = nil
    sc.ents[i] = e
    sc.units[i] = u
    sc.xs[i] = e.position.x
    sc.ys[i] = e.position.y
    sc.rings[i] = 1
    sc.idx[u] = i
  end
  local function run_once(limit)
    local out_calls = 0
    local out_fn = H.outputs_of
    local function hook()
      local info = debug.getinfo(2, "f")
      if info and info.func == out_fn then
        out_calls = out_calls + 1
      end
    end
    local p = H.new_payload(1)
    debug.sethook(hook, "c")
    local ok, spent, done = pcall(H.load_chain, b, sc, 1, 5, limit, p)
    debug.sethook()
    assert(ok, spent)
    return { out_calls = out_calls, spent = spent, done = done }
  end
  return { r24 = run_once(24), r4 = run_once(4) }
end""")(lua.table_from(bus2_ents)))

check(bus2_res["r24"]["out_calls"] == 12 and bus2_res["r24"]["done"] is False,
      f"load_chain(limit=24) caps DFS at 12 nodes on 40-belt bus: {bus2_res['r24']}")
check(bus2_res["r4"]["out_calls"] == 8 and bus2_res["r4"]["done"] is False,
      f"load_chain(limit=4) caps DFS at minimum 8 nodes on 40-belt bus: {bus2_res['r4']}")
