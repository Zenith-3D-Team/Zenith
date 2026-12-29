# Bridge test slice 16_two_peer_determinism.py
# Multiplayer determinism (rel-031-fix2, M1 + N3): every peer replays the same ticks and packets, so
# what the bridge writes in `storage` must depend only on storage and events. A peer that joins
# mid-game loads storage from the save but none of the modules' local state (caches, lists).
#
# Here peer A plays with Alt-mode on; at tick k a second module set (peer B: control.lua and every
# script loaded anew, so all module locals are fresh) starts from a deep copy of A's storage. Both
# then run the same ticks and packets in lockstep over the same fake world, and their storage must
# stay identical (deep compare, LuaObjects by identity). Before the fix, alt_mode's gc_lean cache
# wiped `altc.lc_meta` on B only (and B's repopulated list was in another order), and
# fluids_power/movers set a storage `dirty` flag from a module-local list holding a destroyed entity.
# (rel-031-fix3) Entities made with no event after B starts (a mod's create_entity without raise_built):
# movers' and fluids_power's scan lists were module state that B searched afresh (finding them) while
# A kept its older list until the next rescan; those lists are now in storage too.
#
# Limits: both peers get pairs/next in key order (below), so module-local keyed tables iterate the same
# on both: an order-dependent storage write from one of those would be hidden here (none known:
# inv_cache is only pruned, the others are arrays or single-key). Both peers share one fake world, and
# A ticks first each tick.

fresh_world()

# Kept to put back at the end, so the slices after this one tick the modules they read (package.loaded)
# with stock Lua's pairs/next (merge-032-fix: left swapped, every later slice's checks read 0).
tp_raw_next, tp_raw_pairs = g.next, g.pairs

# (Many slices take this text out of this file by these very marks: the call here and the line that ends it.)
lua.execute(r"""
-- Factorio's Lua iterates tables in an order every peer shares, a loaded save's too; stock Lua's
-- depends on each table's history, so a copy iterates otherwise. Both peers here get pairs/next in
-- key order (loaded before either peer's modules, which may keep them as locals).
local raw_next = next
local function kcmp(a, b)
  local ta, tb = type(a), type(b)
  if ta ~= tb then
    return ta < tb
  end
  if ta == "number" or ta == "string" then
    return a < b
  end
  if ta == "boolean" then
    return (not a) and b
  end
  return tostring(a) < tostring(b)
end
local function sorted_keys(t)
  local ks, n, kind = {}, 0, nil
  for k in raw_next, t do
    n = n + 1
    ks[n] = k
    local tk = type(k)
    kind = (kind == nil or kind == tk) and tk or "mixed"
  end
  if kind == "number" or kind == "string" then
    table.sort(ks) -- (the same order without a call for every comparison: nearly every table)
  elseif n > 1 then
    table.sort(ks, kcmp)
  end
  return ks
end
function next(t, k)
  if raw_next(t) == nil then
    return nil
  end
  local ks = sorted_keys(t)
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
  if nk == nil then
    return nil
  end
  return nk, rawget(t, nk)
end
function pairs(t)
  local mt = getmetatable(t)
  if mt and mt.__pairs then
    return mt.__pairs(t)
  end
  local ks = sorted_keys(t)
  local i = 0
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

-- A second set of the bridge's modules, as a joining peer has them: control.lua run again with every
-- scripts.* module loaded fresh. Returns its handlers and modules; peer A's are put back.
function F_load_peer(control_path)
  local saved = {}
  for k, v in pairs(package.loaded) do
    if type(k) == "string" and k:sub(1, 8) == "scripts." then
      saved[k] = v
    end
  end
  for k in pairs(saved) do
    package.loaded[k] = nil
  end
  local function req(name)
    local v = package.loaded[name]
    if v ~= nil then
      return v
    end
    for _, searcher in ipairs(package.searchers) do
      local loader, extra = searcher(name)
      if type(loader) == "function" then
        local r = loader(name, extra)
        if package.loaded[name] == nil then
          package.loaded[name] = r == nil and true or r
        end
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
    if type(k) == "string" and k:sub(1, 8) == "scripts." then
      peer.loaded[k] = v
    end
  end
  peer.loaded["scripts.barrier"].rethrow = true
  for k in pairs(peer.loaded) do
    package.loaded[k] = saved[k]
  end
  F.handlers, F.on_init, F.on_load, F.on_config = old_handlers, old_on_init, old_on_load, old_on_config
  F.commands, F.command, F.remote.zenith = old_commands, old_command, old_zenith
  return peer
end

-- Storage copied as a save/load would: plain tables anew (shared ones stay shared), LuaObjects kept.
local function is_object(v)
  return type(v) == "table" and getmetatable(v) ~= nil
end
function F_deep_copy(v, memo)
  memo = memo or {}
  if type(v) ~= "table" or is_object(v) then
    return v
  end
  if memo[v] then
    return memo[v]
  end
  local out = {}
  memo[v] = out
  for k, x in pairs(v) do
    out[F_deep_copy(k, memo)] = F_deep_copy(x, memo)
  end
  return out
end

-- Every leaf of storage as "path = value" lines, sorted (LuaObjects by identity).
local function key_str(k)
  if is_object(k) then
    return "<obj " .. tostring(k) .. ">"
  elseif type(k) == "number" then
    return string.format("%.17g", k)
  end
  return type(k) .. ":" .. tostring(k)
end
local function val_str(v)
  if is_object(v) then
    return "<obj " .. tostring(v) .. ">"
  elseif type(v) == "number" then
    return string.format("%.17g", v)
  end
  return type(v) .. ":" .. tostring(v)
end
function F_flatten(root)
  local lines = {}
  local stack = {}
  local function walk(t, path)
    if stack[t] then
      lines[#lines + 1] = path .. " = <cycle>"
      return
    end
    stack[t] = true
    local any = false
    for k, v in pairs(t) do
      any = true
      local p = path .. "/" .. key_str(k)
      if type(v) == "table" and not is_object(v) then
        walk(v, p)
      else
        lines[#lines + 1] = p .. " = " .. val_str(v)
      end
    end
    if not any then
      lines[#lines + 1] = path .. " = {}"
    end
    stack[t] = nil
  end
  walk(root, "")
  table.sort(lines)
  return table.concat(lines, "\n")
end

-- Both peers: one game tick of the shared world, then A's and B's on_tick, each with its own storage.
local function raise_on(handlers, id, data)
  local f = handlers[id]
  if f then
    data.name = id
    data.tick = game.tick
    f(data)
  end
end
-- (Every peer gives a drawing the same id; the fake's counter is one for both.)
function F_each_peer(peer_a, peer_b, fn)
  local id = F.render_id
  for _, p in ipairs({ peer_a, peer_b }) do
    F.render_id = id
    storage = p.storage
    fn(p)
    p.storage = storage
  end
  storage = peer_a.storage
end
function F_two_tick(peer_a, peer_b)
  game.tick = game.tick + 1
  local queue = F.destroyed_queue
  F.destroyed_queue = {}
  F_each_peer(peer_a, peer_b, function(p)
    for _, n in ipairs(queue) do
      raise_on(p.handlers, defines.events.on_object_destroyed, { registration_number = n, useful_id = 0, type = 1 })
    end
    raise_on(p.handlers, defines.events.on_tick, {})
  end)
end
function F_two_event(peer_a, peer_b, name, data)
  for _, p in ipairs({ peer_a, peer_b }) do
    storage = p.storage
    raise_on(p.handlers, defines.events[name], F_deep_copy(data))
    p.storage = storage
  end
  storage = peer_a.storage
end
function F_two_packet(peer_a, peer_b, payload, port)
  F_each_peer(peer_a, peer_b, function(p)
    raise_on(p.handlers, defines.events.on_udp_packet_received, { payload = payload, source_port = port, player_index = 0 })
  end)
end
""")

# Peer A: the bridge's modules loaded anew after the ordered pairs/next, playing from on_init's storage.
control_path = str(MOD / "control.lua")
peer_a = g.F_load_peer(control_path)
tp_handlers0 = F.handlers
F.handlers = peer_a.handlers
peer_a.on_load()

tp_x, tp_y = 4000.5, 4000.5
tp_cx, tp_cy = math.floor(tp_x / 32), math.floor(tp_y / 32)
tp_hello = {"t": "hello", "v": 1, "sid": "two-peer", "w": 0, "b": 1, "ie": 2, "ho": 1, "mst": 1}
tp_keepalive = {**tp_hello, "w": 1}
send(tp_hello)
send({"t": "budget", "u": 2000})
send({"t": "focus", "x": fixed(tp_x), "y": fixed(tp_y), "r": 64})
send({"t": "sub", "c": [[tp_cx + dx, tp_cy + dy] for dx in (-1, 0, 1) for dy in (-1, 0, 1)]})
tick(4)
take()

tp_chests = []
for i in range(12):
    c = spawn("wooden-chest", tp_x - 20.0 + 3.0 * i, tp_y - 6.0, force="player")
    F.inventories[c]["chest"].insert(lua.table_from({"name": "iron-plate" if i % 2 else "copper-plate", "count": 5 + i}))
    tp_chests.append(c)
tp_asm = spawn("assembling-machine-1", tp_x + 6.0, tp_y + 4.0, force="player")
tp_asm.status = g.defines.entity_status.working
F.inventories[tp_asm]["modules"].insert(lua.table_from({"name": "speed-module", "count": 1}))
tp_lab = spawn("lab", tp_x - 6.0, tp_y + 4.0, force="player")
F.inventories[tp_lab]["input"].insert(lua.table_from({"name": "automation-science-pack", "count": 3}))
tp_tanks = []
for i in range(3):
    t = spawn("storage-tank", tp_x - 12.0 + 5.0 * i, tp_y + 10.0, force="player")
    F.set_fluid(t, 1, lua.table_from({"name": "water", "amount": 400 + 100 * i, "temperature": 25}), 25000)
    tp_tanks.append(t)
tp_lamps = []
for i in range(3):
    lp = spawn("small-lamp", tp_x + 10.0 + 2.0 * i, tp_y - 10.0, force="player")
    lp.status = g.defines.entity_status.working
    lp.always_on = True
    lp.color = lua.table_from({"r": 0.2, "g": 0.6, "b": 1.0, "a": 1.0})
    tp_lamps.append(lp)
for i in range(3):  # (worms: which are raised is said by reliable messages)
    spawn("small-worm-turret", tp_x + 14.0 + 2.0 * i, tp_y + 14.0, force="enemy")
send({"t": "altc", "on": 1, "g": 1, "lf": 1})


def tp_run_a(n):
    for _ in range(n):
        if int(g.game.tick) % 200 == 0:
            send(tp_keepalive)
        tick(1)
    take()


tp_run_a(400)
lc_meta = g.storage.f3d.altc and g.storage.f3d.altc.lc_meta
check(lc_meta is not None, "two peers: peer A has Alt-mode's cached list (altc.lc_meta) before B joins")

# Gone without an event (a script's destroy, no raise_destroy): A's module-local lists still hold them.
tp_chests[3].destroy()
tp_tanks[1].destroy()
tp_lamps[1].destroy()

peer_b = g.F_load_peer(control_path)
peer_a.storage = g.storage
peer_b.storage = g.F_deep_copy(g.storage)
peer_b.on_load()
check(g.F_flatten(peer_a.storage) == g.F_flatten(peer_b.storage), "two peers: B starts from an exact copy of A's storage")

# (rel-031-fix3) Made with no event after B starts (create_entity without raise_built): the tracker never
# marks a list dirty, so both peers must keep walking the list storage remembers until the next rescan.
tp_new_lamp = spawn("small-lamp", tp_x + 16.0, tp_y - 10.0, force="player")
tp_new_lamp.status = g.defines.entity_status.working
tp_new_asm = spawn("assembling-machine-1", tp_x + 14.0, tp_y + 4.0, force="player")
tp_new_asm.status = g.defines.entity_status.working
tp_new_tank = spawn("storage-tank", tp_x + 8.0, tp_y + 10.0, force="player")
F.set_fluid(tp_new_tank, 1, lua.table_from({"name": "water", "amount": 900, "temperature": 25}), 25000)


def tp_diff(a_text, b_text, at):
    a_lines, b_lines = set(a_text.split("\n")), set(b_text.split("\n"))
    only_a = sorted(a_lines - b_lines)[:6]
    only_b = sorted(b_lines - a_lines)[:6]
    return f"tick {at}: only in A {only_a}; only in B {only_b}"


tp_first_diff = None
tp_moved = False
for step in range(600):
    if int(g.game.tick) % 200 == 0:
        g.F_two_packet(peer_a, peer_b, json.dumps(tp_keepalive), CLIENT_PORT)
    if step == 300 and not tp_moved:
        # The player walks a little (inside the reuse distance) and Alt-mode is still on.
        tp_moved = True
        g.F_two_packet(peer_a, peer_b, json.dumps({"t": "focus", "x": fixed(tp_x + 3), "y": fixed(tp_y), "r": 64}), CLIENT_PORT)
    if step == 450:
        # Another chest's contents change (no event): both read the same world.
        F.inventories[tp_chests[5]]["chest"].insert(lua.table_from({"name": "coal", "count": 50}))
    if step in (100, 200):
        # (permissions.lua) The Default group changes while both run: refusals are counted in storage, the group never is.
        F.default_group.set_allows_action(g.defines.input_action.start_walking, step == 200)
    if step in (101, 110, 150):
        g.F_two_packet(peer_a, peer_b, json.dumps({"t": "walk", "d": 4}), CLIENT_PORT)
    if step == 151:
        tp_said = [(int(p.storage.f3d.perm_said.walk), p.storage.f3d.walk is None) for p in (peer_a, peer_b)]
        check(tp_said == [(int(g.game.tick) - 1, True)] * 2, f"two peers: a locked action is refused on both: {tp_said}")
    g.F_two_tick(peer_a, peer_b)
    if step % 10 == 9 or step == 599:
        a_text, b_text = g.F_flatten(peer_a.storage), g.F_flatten(peer_b.storage)
        if a_text != b_text:
            tp_first_diff = tp_diff(a_text, b_text, int(g.game.tick))
            break
F.take_sent()
check(tp_first_diff is None,
      f"two peers: a joiner's storage stays identical to the host's over 600 ticks with Alt-mode on (M1, N3): {tp_first_diff}")
tp_altc = peer_b.storage.f3d.altc
check(tp_altc is not None and tp_altc.lc_meta is not None and tp_altc.lc_meta.list is not None,
      "two peers: the joiner keeps Alt-mode's cached list, kept in storage (altc.lc_meta.list)")

# Two clients on the host (multiplayer), each with inserters and belts in view: inserters.lua's hands (ins_per_client)
# and belt_sim's spool (spool_clients) are kept per client in module state. A joiner (peer C, fresh modules) that
# starts from a copy of A's storage has none of it and must still write the same storage.
tp_mp_was = F.multiplayer
F.multiplayer = True
tp_port2 = CLIENT_PORT + 13
tp_hello2 = {"t": "hello", "v": 1, "sid": "two-peer-b", "w": 0, "b": 1, "ie": 2, "ho": 1, "z": 1, "bl": 1, "bs": 1, "mst": 1}
tp_ins = []
for i in range(8):
    e = spawn("inserter", tp_x - 8.0 + 2.0 * i, tp_y + 16.0, force="player", direction=4)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    F.set_hand(e, tp_x - 8.0 + 2.0 * i + 0.4, tp_y + 15.6, "iron-plate")
    tp_ins.append(e)
tp_belts = []
for i in range(16):
    b = spawn("transport-belt", tp_x - 8.0 + i, tp_y + 18.0, force="player", direction=4)
    F["raise"]("script_raised_built", lua.table_from({"entity": b}))
    tp_belts.append(b)
send(tp_hello2, port=tp_port2)
send({"t": "focus", "x": fixed(tp_x + 2), "y": fixed(tp_y + 16), "r": 48}, port=tp_port2)
for _ in range(240):
    if int(g.game.tick) % 200 == 0:
        send(tp_keepalive)
        send({**tp_hello2, "w": 1}, port=tp_port2)
    tick(1)
F.take_sent()
peer_c = g.F_load_peer(control_path)
peer_a.storage = g.storage
peer_c.storage = g.F_deep_copy(g.storage)
peer_c.on_load()
tp_mp_diff = None
F.make_offline_player(7, "talker", tp_x, tp_y)
F.prints = lua.table()
for step in range(300):
    if int(g.game.tick) % 200 == 0:
        g.F_two_packet(peer_a, peer_c, json.dumps(tp_keepalive), CLIENT_PORT)
        g.F_two_packet(peer_a, peer_c, json.dumps({**tp_hello2, "w": 1}), tp_port2)
    if step == 150:
        g.F_two_packet(peer_a, peer_c, json.dumps({"t": "focus", "x": fixed(tp_x - 2), "y": fixed(tp_y + 16), "r": 48}), tp_port2)
    if step % 30 == 5:
        # (gov.lua) Both clients report a low UPS (real `ups` packets, held at 60): the pressure rises on both peers.
        g.F_two_packet(peer_a, peer_c, json.dumps({"t": "ups", "u": 300, "ul": 300, "ld": 0, "h": 1}), CLIENT_PORT)
        g.F_two_packet(peer_a, peer_c, json.dumps({"t": "ups", "u": 310, "ul": 310, "ld": 0, "h": 1}), tp_port2)
    # (mp.lua) A third client joins and leaves while both peers run: slots, rate floors and budget shares in storage.
    # (chat_lines.lua) A line, a mute, more lines than allowed and a death: the same prints and the same storage.
    if step in (20, 40):
        g.F_two_packet(peer_a, peer_c, json.dumps({"t": "chat", "text": "on my way"}), CLIENT_PORT)
    if step == 30:
        g.F_two_event(peer_a, peer_c, "on_player_muted", lua.table_from({"player_index": 7}))
        g.F_two_packet(peer_a, peer_c, json.dumps({"t": "mux", "p": 40000}), tp_port2)
    if step == 50:
        for _ in range(12):
            g.F_two_packet(peer_a, peer_c, json.dumps({"t": "chat", "text": "spam", "to": "*"}), tp_port2)
        g.F_two_event(peer_a, peer_c, "on_player_died", lua.table_from({"player_index": 7}))
    if step == 60:
        g.F_two_packet(peer_a, peer_c, json.dumps({"t": "hello", "v": 1, "sid": "two-peer-c", "w": 0}), tp_port2 + 2)
    if step == 120:
        g.F_two_packet(peer_a, peer_c, json.dumps({"t": "walk", "d": 4}), tp_port2 + 2)
    if step == 220:
        g.F_two_packet(peer_a, peer_c, json.dumps({"t": "bye"}), tp_port2 + 2)
    g.F_two_tick(peer_a, peer_c)
    if step % 10 == 9 or step == 299:
        a_text, c_text = g.F_flatten(peer_a.storage), g.F_flatten(peer_c.storage)
        if a_text != c_text:
            tp_mp_diff = tp_diff(a_text, c_text, int(g.game.tick))
            break
F.take_sent()
tp_prints = [p.to for p in F.prints.values()]
check(tp_prints == ["force player"] * 4 + ["*"] * 20 and peer_c.storage.f3d_muted[7] is True and peer_c.storage.f3d_extra[tp_port2].client.rl is True,
      f"two peers: both say the same lines: {tp_prints}")
F.players[7], F.players_by[7], F.players_by["talker"] = None, None, None
check(int(peer_c.storage.f3d_mp.n) == 2 and peer_c.storage.f3d_extra[tp_port2].mp_slot is not None,
      "two peers: mp.lua counted the clients on the joiner too (two left after the third's bye)")
check(int(peer_a.storage.f3d_gov.p) >= 1 and int(peer_c.storage.f3d_gov.p) == int(peer_a.storage.f3d_gov.p),
      f"two peers: the governor's pressure rose on both from the clients' ups reports "
      f"(A {peer_a.storage.f3d_gov.p}, joiner {peer_c.storage.f3d_gov.p})")
check(tp_mp_diff is None,
      f"two peers, two clients with inserters and belts (ins_per_client, spool_clients), a third joining and leaving "
      f"(mp.lua's slots, floors and shares): a joiner's storage stays "
      f"identical to the host's over 300 ticks: {tp_mp_diff}")
g.F_two_packet(peer_a, peer_c, json.dumps({"t": "bye"}), tp_port2)
g.F_two_tick(peer_a, peer_c)
F.take_sent()

# Row 1.5 + 1.7 (shared_revs=true + rev_extra_events=true): two peers stay identical across
# multi-client events, rotation, late join, area/brush clones, chunk deletion, and surface clear.
g.storage = peer_a.storage
F.handlers = peer_a.handlers
peer_a.loaded["scripts.session"].perf_command(lua.table_from({"name": "f3d-perf", "parameter": "shared_revs on"}))
peer_a.loaded["scripts.session"].perf_command(lua.table_from({"name": "f3d-perf", "parameter": "rev_extra_events on"}))
tp_sr_belt = spawn("transport-belt", tp_x + 2.0, tp_y + 18.0, force="player", direction=0)
F["raise"]("script_raised_built", lua.table_from({"entity": tp_sr_belt}))
send(tp_hello2, port=tp_port2)
tick(10)
F.take_sent()
peer_sr = g.F_load_peer(control_path)
peer_a.storage = g.storage
peer_sr.storage = g.F_deep_copy(g.storage)
peer_sr.on_load()
tp_sr_diff = None
tp_sr_port3 = tp_port2 + 4
for step in range(40):
    if step == 5:
        tp_sr_belt.direction = 4
        for p_ in (peer_a, peer_sr):
            g.storage = p_.storage
            h_rot = p_.handlers[g.defines.events.on_player_rotated_entity]
            h_rot(lua.table_from({"name": g.defines.events.on_player_rotated_entity, "tick": g.game.tick,
                                  "entity": tp_sr_belt, "previous_direction": 0}))
            p_.storage = g.storage
        g.storage = peer_a.storage
    if step == 10:
        g.F_two_packet(peer_a, peer_sr, json.dumps({"t": "hello", "v": 1, "sid": "two-peer-sr-late", "w": 0}), tp_sr_port3)
    if step == 15:
        for p_ in (peer_a, peer_sr):
            g.storage = p_.storage
            p_.handlers[g.defines.events.on_area_cloned](lua.table_from({
                "name": g.defines.events.on_area_cloned, "tick": g.game.tick,
                "source_surface": g.game.surfaces[1], "destination_surface": g.game.surfaces[1],
                "source_area": {"left_top": {"x": 0, "y": 0}, "right_bottom": {"x": 8, "y": 8}},
                "destination_area": {"left_top": {"x": 40, "y": 40}, "right_bottom": {"x": 48, "y": 48}},
            }, recursive=True))
            p_.handlers[g.defines.events.on_brush_cloned](lua.table_from({
                "name": g.defines.events.on_brush_cloned, "tick": g.game.tick,
                "source_surface": g.game.surfaces[1], "destination_surface": g.game.surfaces[1],
                "source_positions": [{"x": 2, "y": 2}],
                "source_offset": {"x": 0, "y": 0}, "destination_offset": {"x": 64, "y": 64},
            }, recursive=True))
            p_.handlers[g.defines.events.on_chunk_deleted](lua.table_from({
                "name": g.defines.events.on_chunk_deleted, "tick": g.game.tick,
                "surface_index": 1, "positions": [{"x": 4, "y": 4}],
            }, recursive=True))
            p_.handlers[g.defines.events.on_surface_cleared](lua.table_from({
                "name": g.defines.events.on_surface_cleared, "tick": g.game.tick,
                "surface_index": 9,
            }, recursive=True))
            p_.storage = g.storage
        g.storage = peer_a.storage
    if step == 20:
        g.F_two_packet(peer_a, peer_sr, json.dumps({"t": "sub", "c": [[tp_cx, tp_cy]], "h": [[1, tp_cx, tp_cy, 0, 1]]}), tp_sr_port3)
    if step == 35:
        g.F_two_packet(peer_a, peer_sr, json.dumps({"t": "bye"}), tp_sr_port3)
        g.F_two_packet(peer_a, peer_sr, json.dumps({"t": "bye"}), tp_port2)
    g.F_two_tick(peer_a, peer_sr)
    if step % 10 == 9 or step == 39:
        a_text, sr_text = g.F_flatten(peer_a.storage), g.F_flatten(peer_sr.storage)
        if a_text != sr_text:
            tp_sr_diff = tp_diff(a_text, sr_text, int(g.game.tick))
            break
F.take_sent()
check(tp_sr_diff is None and peer_a.storage.f3d_revs is not None and peer_a.storage.f3d_revs_floor is not None,
      f"two peers (shared_revs + rev_extra_events): storage stays identical across rotation, extra events, and late join: {tp_sr_diff}")
tp_sr_belt.destroy()
g.storage = peer_a.storage
peer_a.loaded["scripts.session"].perf_command(lua.table_from({"name": "f3d-perf", "parameter": "shared_revs default"}))
peer_a.loaded["scripts.session"].perf_command(lua.table_from({"name": "f3d-perf", "parameter": "rev_extra_events default"}))

for e in tp_ins + tp_belts:
    e.destroy()
F.multiplayer = tp_mp_was

# Back to this world's own modules (as after a save's load: their on_load over the storage A played) and
# stock pairs/next, so a later slice's switches and module reads reach what on_tick runs.
g.storage = peer_a.storage
F.handlers = tp_handlers0
g.next, g.pairs = tp_raw_next, tp_raw_pairs
F.on_load()
# (gov.lua) The pressure the ups reports raised is cleared (gov off, one tick, back on): later slices start at 0.
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "gov off"}))
tick(2)
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "gov default"}))
lua.execute("for _, s in ipairs(package.loaded['scripts.mp'].states()) do s.gov_rep, s.gov_seen = nil, nil end")
F.take_sent()
