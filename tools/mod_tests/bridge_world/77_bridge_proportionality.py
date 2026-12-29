"""Bridge test slice 77_bridge_proportionality.py (V2 Independence — Wave 2A).

Verifies bridge proportionality invariants with a non-intrusive Lua API spy:
  1. Cohort B: settled 16x2 packed straight interior over 600 ticks with live `hello`
     keepalive emits dc_interior == 0 (no routine full reads on settled packed interiors),
     matches F.detailed_reads delta 1:1, detects interior count/pos/mid_pos mutations and
     emits a full read on next audit, and preserves settled_packed_noread=false fallback
     with bounded live cause counter dc_packed_interior.
  2. Cohort A: >=100 stable craft completions (both default f3d-craft-events=false AND
     disposable opt-in f3d-craft-events=true + allowlist "iron-gear-wheel") achieve
     mean & p95 logical verifications/craft <= 5.0 (fixed attribution: anchor checks +
     out_retry probes + shared PNET probe / machines on network).
  3. /f3d-bs diagnostic note when craft_events_034=on and startup f3d-craft-events is off.
  4. Bounded opt-in live cause counters gated by write.bytes.on (zero allocs when off).
  5. Edge-case preservation: power dip, low-power throttling, recipe change, cancelled
     craft, quality, productivity bonus, stack inserter partial stack, logistic/bots chest,
     manual chest edit (fast_transfer), circuit-connected chest, mining drill, blocked
     output wake, and full/empty chest wake.
"""
from __future__ import annotations

import json
import math
import pathlib
import sys

from lupa import lua52

_P77_ROOT = pathlib.Path(__file__).resolve().parents[2]
_P77_MOD = _P77_ROOT / "mod" / "factorio-3d-bridge"
_P77_FAKE = _P77_ROOT / "tools" / "mod_tests" / "fake_factorio.lua"
_P77_REL = _P77_ROOT / "tools" / "release"
if str(_P77_REL) not in sys.path:
    sys.path.insert(0, str(_P77_REL))
import package as _p77_pkg  # noqa: E402

# The fifteen 0.3.3 bridge keys (on by default from 0.3.3; the belt v1 launch file turns the same keys off).
_P77_V2_BS = _p77_pkg.V1_BRIDGE_BS
_P77_V2_PERF = _p77_pkg.V1_BRIDGE_PERF


def _p77_dict(value):
    return value if isinstance(value, dict) else {}


def _p77_to_py(value):
    if lua52.lua_type(value) == "table":
        items = list(value.items())
        if not items:
            return []
        keys = [k for k, _ in items]
        if all(isinstance(k, (int, float)) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
            return [_p77_to_py(value[i]) for i in range(1, len(keys) + 1)]
        return {str(k): _p77_to_py(v) for k, v in items}
    if isinstance(value, float) and value.is_integer():
        return int(value)
    return value


def _p77_make_vm(startup_craft_events=False, startup_allowlist="", enable_craft_ids=False):
    vm = lua52.LuaRuntime(unpack_returned_tuples=True)
    vg = vm.globals()

    def _to_json(table):
        return json.dumps(_p77_to_py(table), separators=(",", ":"))

    def _from_json(text):
        try:
            data = json.loads(text)
        except ValueError:
            return None
        return vm.table_from(data, recursive=True)

    vg.F_to_json = _to_json
    vg.F_from_json = _from_json

    fake_src = _P77_FAKE.read_text(encoding="utf-8")
    spy_header = """
F_SPY = {
  get_detailed_contents = 0,
  get_detailed_items = 0,
  get_item_count = 0,
  get_item_position = 0,
  get_contents = 0,
  line_len = 0,
  products_finished = 0,
  crafting_progress = 0,
  status = 0,
  held_stack = 0,
  get_inventory = 0,
  get_output_inventory = 0,
  find_entities_filtered = 0,
  pnet_probes = 0,
  out_retry_probes = 0,
  dc_by_unit = {},
  dc_by_cause = {},
  pf_by_unit = {},
  out_retry_by_unit = {},
}
function F_SPY_RESET()
  for k, v in pairs(F_SPY) do
    if type(v) == "number" then F_SPY[k] = 0 end
  end
  F_SPY.dc_by_unit = {}
  F_SPY.dc_by_cause = {}
  F_SPY.pf_by_unit = {}
  F_SPY.out_retry_by_unit = {}
end
"""
    fake_src = fake_src.replace(
        "get_detailed_contents = function()\n      F.detailed_reads = (F.detailed_reads or 0) + 1",
        "get_detailed_contents = function()\n      F.detailed_reads = (F.detailed_reads or 0) + 1\n      F_SPY.get_detailed_contents = F_SPY.get_detailed_contents + 1\n      F_SPY.get_detailed_items = F_SPY.get_detailed_items + #items",
        1,
    )
    fake_src = fake_src.replace(
        "get_item_count = function()\n      local n = 0\n      for _, it in ipairs(items) do",
        "get_item_count = function()\n      F_SPY.get_item_count = F_SPY.get_item_count + 1\n      local n = 0\n      for _, it in ipairs(items) do",
        1,
    )
    fake_src = fake_src.replace(
        "get_contents = function()\n      local out, at = {}, {}",
        "get_contents = function()\n      F_SPY.get_contents = F_SPY.get_contents + 1\n      local out, at = {}, {}",
        1,
    )
    fake_src = fake_src.replace(
        "get_item_position = function(k)",
        "get_item_position = function(k)\n      F_SPY.get_item_position = F_SPY.get_item_position + 1",
        1,
    )
    fake_src = fake_src.replace(
        "__len = function() return #items end",
        "__len = function() F_SPY.line_len = F_SPY.line_len + 1; return #items end",
        1,
    )
    fake_src = fake_src.replace(
        "surface.find_entities_filtered = function(f)",
        "surface.find_entities_filtered = function(f)\n    F_SPY.find_entities_filtered = F_SPY.find_entities_filtered + 1",
        1,
    )
    vm.execute(fake_src)
    vm.execute(spy_header)

    if enable_craft_ids:
        vm.execute('F.enable_craft_events({ "iron-gear-wheel" }, 990100)')
    vg.settings["startup"]["f3d-craft-events"] = vm.table_from({"value": bool(startup_craft_events)})
    vg.settings["startup"]["f3d-craft-events-allowlist"] = vm.table_from({"value": startup_allowlist})

    vg.package.path = str(_P77_MOD / "?.lua") + ";" + vg.package.path
    vm.execute((_P77_MOD / "control.lua").read_text(encoding="utf-8"))
    vm.execute('package.loaded["scripts.barrier"].rethrow = true')
    vm.execute('require = function(name) error("Require outside control.lua: " .. tostring(name)) end')

    vm.execute("""
do
  local bsm = package.loaded["scripts.belt_sim"]
  local anc_mod = package.loaded["scripts.belt_sim_anchor"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 60 do
        local name, val = debug.getupvalue(fn, i)
        if not name then break end
        if name == "H" and type(val) == "table" and val.get_products then
          H = val; break
        end
      end
    end
    if H then break end
  end
  local in_sched_next_ou = nil
  if H then
    local orig_gp = H.get_products
    H.get_products = function(e)
      F_SPY.products_finished = F_SPY.products_finished + 1
      local u = e and e.unit_number
      if u then F_SPY.pf_by_unit[u] = (F_SPY.pf_by_unit[u] or 0) + 1 end
      return orig_gp(e)
    end
    local orig_gs = H.get_status
    H.get_status = function(e)
      F_SPY.status = F_SPY.status + 1
      return orig_gs(e)
    end
    local orig_gci = H.get_chest_inv
    H.get_chest_inv = function(e)
      F_SPY.get_inventory = F_SPY.get_inventory + 1
      return orig_gci(e)
    end
    local orig_gic = H.get_inv_count
    H.get_inv_count = function(inv)
      F_SPY.get_item_count = F_SPY.get_item_count + 1
      return orig_gic(inv)
    end
    if H.get_dc then
      local orig_gdc = H.get_dc
      H.get_dc = function(a1, a2, a3, a4, a5)
        local key, cause
        if type(a1) == "number" or (a1 == nil and type(a3) ~= "number") then
          key, cause = a1, a4
        else
          key, cause = (type(a3) == "number" and type(a4) == "number") and (a3 * 8 + a4) or nil, a5
        end
        local before = F_SPY.get_detailed_contents
        local res = orig_gdc(a1, a2, a3, a4, a5)
        if F_SPY.get_detailed_contents > before then
          local c = cause or "drift_or_nil"
          F_SPY.dc_by_cause[c] = (F_SPY.dc_by_cause[c] or 0) + 1
          if key then
            local u = math.floor(key / 8)
            F_SPY.dc_by_unit[u] = (F_SPY.dc_by_unit[u] or 0) + 1
          end
        end
        return res
      end
    end
  end
  if anc_mod then
    local seen = {}
    local wrapped_pnet = false
    local wrapped_act = false
    local function wrap_fn_upvals(fn, depth)
      if type(fn) ~= "function" or seen[fn] or depth > 5 then return end
      seen[fn] = true
      for i = 1, 80 do
        local name, val = debug.getupvalue(fn, i)
        if not name then break end
        if name == "PNET" and type(val) == "table" and val.probe_dip and not wrapped_pnet then
          wrapped_pnet = true
          local orig_pd = val.probe_dip
          val.probe_dip = function(e, smap)
            F_SPY.pnet_probes = F_SPY.pnet_probes + 1
            return orig_pd(e, smap)
          end
        elseif name == "ACT" and type(val) == "table" and val.schedule_next and not wrapped_act then
          wrapped_act = true
          local orig_sn = val.schedule_next
          val.schedule_next = function(b, anc, u, now, period, from_wrap)
            local prev = in_sched_next_ou
            in_sched_next_ou = anc and anc.ou or nil
            local r = orig_sn(b, anc, u, now, period, from_wrap)
            in_sched_next_ou = prev
            return r
          end
        elseif name == "craft_progress" and type(val) == "function" then
          local orig = val
          debug.setupvalue(fn, i, function(m)
            F_SPY.crafting_progress = F_SPY.crafting_progress + 1
            return orig(m)
          end)
        elseif name == "out_count" and type(val) == "function" then
          local orig = val
          debug.setupvalue(fn, i, function(m)
            F_SPY.get_output_inventory = F_SPY.get_output_inventory + 1
            if in_sched_next_ou ~= nil then
              F_SPY.out_retry_probes = F_SPY.out_retry_probes + 1
              F_SPY.out_retry_by_unit[in_sched_next_ou] = (F_SPY.out_retry_by_unit[in_sched_next_ou] or 0) + 1
            end
            return orig(m)
          end)
        elseif name == "chest_inv" and type(val) == "function" then
          local orig = val
          debug.setupvalue(fn, i, function(m, ou)
            F_SPY.get_inventory = F_SPY.get_inventory + 1
            return orig(m, ou)
          end)
        elseif name == "get_held_stack" and type(val) == "function" then
          local orig = val
          debug.setupvalue(fn, i, function(e)
            F_SPY.held_stack = F_SPY.held_stack + 1
            return orig(e)
          end)
        elseif type(val) == "function" then
          wrap_fn_upvals(val, depth + 1)
        end
      end
    end
    for _, v in pairs(anc_mod) do
      if type(v) == "function" then wrap_fn_upvals(v, 0) end
    end
  end
end
""")
    # (Explored ground: what stands beyond isn't told to the client.)
    vm.execute("for x = -20, 40 do for y = -20, 40 do F.charted[x .. ',' .. y] = true end end")
    return vm


def _p77_send(vm, msg, port=CLIENT_PORT):
    if BINARY and msg.get("t") == "hello" and "bin" not in msg:
        msg = {**msg, "bin": protocol.WIRE_VERSION}
    vm.globals().F.packet(json.dumps(msg), port)


def _p77_apply_v2(vm):
    vF = vm.globals().F
    for k in _P77_V2_BS:
        vF.commands["f3d-bs"](vm.table_from({"name": "f3d-bs", "parameter": f"launch {k} on"}))
    for k in _P77_V2_PERF:
        vF.commands["f3d-perf"](vm.table_from({"name": "f3d-perf", "parameter": f"launch {k} on"}))
    vm.globals().package.loaded["scripts.belt_sim_options"].read_options()


def _p77_bs_cmd(vm, param):
    bs_mod = vm.globals().package.loaded["scripts.belt_sim"]
    return [str(x) for x in bs_mod.option_command(param).values()]


def _p77_p95(vals):
    if not vals:
        return 0.0
    s = sorted(vals)
    idx = min(len(s) - 1, max(0, math.ceil(0.95 * len(s)) - 1))
    return float(s[idx])


def _p77_snap_counts(vm):
    return _p77_to_py(vm.eval("""(function()
      local bsm = package.loaded["scripts.belt_sim"]
      local out = {}
      if bsm and bsm.counts then
        for k, v in pairs(bsm.counts) do out[k] = v end
      end
      return out
    end)()"""))


# ==============================================================================
# 1. COHORT B: Settled 16x2 packed straight interior over 600t + mutation proof
# ==============================================================================
def _p77_run_cohort_b(label, settled_noread=None, bytes_on=False):
    vm = _p77_make_vm()
    vg = vm.globals()
    vF = vg.F
    vF.add_freeplay()
    vF.on_init()
    _p77_apply_v2(vm)
    if settled_noread is not None:
        _p77_bs_cmd(vm, f"settled_packed_noread {'on' if settled_noread else 'off'}")
    vg.package.loaded["scripts.belt_sim_options"].read_options()

    vg.settings["global"]["f3d-detail-interval"] = vm.table_from({"value": 6})
    vg.settings["global"]["f3d-detail-radius"] = vm.table_from({"value": 64})
    hello = {"t": "hello", "v": 1, "sid": f"p77b-{label}", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1, "ho": 1, "hp": 1, "ie": 2}
    _p77_send(vm, hello)
    _p77_send(vm, {"t": "focus", "x": 120 * 256, "y": 100 * 256, "r": 64})
    _p77_send(vm, {"t": "bfar", "r": 0, "n": 64, "m": 0})
    for _ in range(5):
        vF.tick()
        vF.take_sent()

    belts, belt_units = [], []
    uid = 50000
    for i in range(16):
        b = vF.spawn("transport-belt", 112.5 + i, 100.5, vm.table_from({"force": "player", "direction": 4}))
        belts.append(b)
        belt_units.append(int(b.unit_number))
    for i in range(15):
        vF.link_belts(belts[i], belts[i + 1])
    for b in belts:
        for line_i in (1, 2):
            for p in range(4):
                uid += 1
                vF.put_on_belt(b, line_i, "iron-plate", 0.125 + p * 0.25, uid)
        vF["raise"]("script_raised_built", vm.table_from({"entity": b}))

    # 300t settle warmup with zero mutations
    for i in range(300):
        if i % 120 == 0:
            _p77_send(vm, hello)
        vF.tick()
        vF.take_sent()

    if bytes_on:
        _p77_bs_cmd(vm, "bytes on")

    dr0 = int(vF.detailed_reads or 0)
    vm.execute("F_SPY_RESET()")
    for i in range(600):
        if i % 120 == 0:
            _p77_send(vm, hello)
        vF.tick()
        vF.take_sent()
    dr1 = int(vF.detailed_reads or 0)
    spy = _p77_to_py(vm.eval("F_SPY"))
    dc_by_unit = _p77_dict(spy.get("dc_by_unit"))
    dc_by_cause = _p77_dict(spy.get("dc_by_cause"))
    interior_units = set(str(u) for u in belt_units[2:14])
    boundary_units = set(str(u) for u in (belt_units[:2] + belt_units[14:]))
    dc_interior = sum(v for k, v in dc_by_unit.items() if str(k) in interior_units)
    dc_boundary = sum(v for k, v in dc_by_unit.items() if str(k) in boundary_units)
    w_bytes = vg.package.loaded["scripts.belt_sim_write"].bytes
    causes = _p77_to_py(w_bytes.causes) if w_bytes.causes is not None else {}
    return vm, belts, belt_units, hello, {
        "spy": spy,
        "dr_delta": dr1 - dr0,
        "dc_interior": dc_interior,
        "dc_boundary": dc_boundary,
        "dc_by_cause": dc_by_cause,
        "causes": causes if isinstance(causes, dict) else {},
        "bytes_text": _p77_bs_cmd(vm, "bytes") if bytes_on else [],
    }


vm_b, belts_b, units_b, hello_b, res_b = _p77_run_cohort_b("default", settled_noread=None, bytes_on=False)
check(res_b["spy"]["get_detailed_contents"] == res_b["dr_delta"],
      f"77 Cohort B spy matches F.detailed_reads delta: spy={res_b['spy']['get_detailed_contents']} vs dr={res_b['dr_delta']}")
check(res_b["dc_interior"] == 0,
      f"77 Cohort B settled 16x2 packed interior dc_interior == 0 over 600t (got {res_b['dc_interior']}, boundary={res_b['dc_boundary']}, causes={res_b['dc_by_cause']})")
# Verify zero allocations when write.bytes.on is false
w_b = vm_b.globals().package.loaded["scripts.belt_sim_write"].bytes
check(not w_b.on and w_b.causes is None and len(list(w_b.per.keys())) == 0,
      "77 bounded live counters allocate nothing when write.bytes.on is false")

# Mutation proof B1: silent interior item removal -> detected & full read on next audit
_p77_bs_cmd(vm_b, "quiet_pc off")
vm_b.execute("F_SPY_RESET()")
bs_mod_b = vm_b.globals().package.loaded["scripts.belt_sim"]
old_pc_every = int(bs_mod_b.pc_every)
bs_mod_b.pc_every = 1
vm_b.eval("""function(b)
  local l = b.get_transport_line(1)
  local items = l.get_detailed_contents()
  local mid_uid = items[2] and items[2].unique_id
  if mid_uid then F.move_on_belt(b, 1, mid_uid, nil) end
end""")(belts_b[8])
# Reset spy AFTER our test harness's own inspection read
vm_b.execute("F_SPY_RESET()")
for i in range(180):
    if i % 120 == 0:
        _p77_send(vm_b, hello_b)
    vm_b.globals().F.tick()
    vm_b.globals().F.take_sent()
spy_mut1 = _p77_to_py(vm_b.eval("F_SPY"))
u8_dc = _p77_dict(spy_mut1.get("dc_by_unit")).get(str(units_b[8]), 0)
check(u8_dc >= 1,
      f"77 Cohort B1 interior removal triggers detection & full read on next audit (u8_dc={u8_dc}, causes={spy_mut1.get('dc_by_cause')})")

# Mutation proof B2: silent interior mid_pos shift (same n, p1, pn, total!) -> detected & full read
vm_b.eval("""function(b)
  local l = b.get_transport_line(1)
  local items = l.get_detailed_contents()
  local mid_uid = items[2] and items[2].unique_id
  if mid_uid then F.move_on_belt(b, 1, mid_uid, items[2].position + 0.0625) end
end""")(belts_b[9])
vm_b.execute("F_SPY_RESET()")
for i in range(240):
    if i % 120 == 0:
        _p77_send(vm_b, hello_b)
    vm_b.globals().F.tick()
    vm_b.globals().F.take_sent()
spy_mut2 = _p77_to_py(vm_b.eval("F_SPY"))
u9_dc = _p77_dict(spy_mut2.get("dc_by_unit")).get(str(units_b[9]), 0)
check(u9_dc >= 1,
      f"77 Cohort B2 interior mid_pos mismatch (same n/p1/pn/total) triggers full read (u9_dc={u9_dc}, causes={spy_mut2.get('dc_by_cause')})")
bs_mod_b.pc_every = old_pc_every

# Switch fallback proof: settled_packed_noread=off restores legacy reads & live counter dc_packed_interior
vm_boff, _, _, _, res_boff = _p77_run_cohort_b("noread_off", settled_noread=False, bytes_on=True)
check(res_boff["dc_interior"] > 0,
      f"77 Cohort B settled_packed_noread=off restores routine packed interior reads (got {res_boff['dc_interior']})")
check(res_boff["causes"].get("dc_packed_interior", 0) > 0,
      f"77 live cause counter dc_packed_interior increments under bytes on when settled_packed_noread=off: {res_boff['causes']}")
check(any("dc_packed_interior=" in line for line in res_boff["bytes_text"]),
      f"77 /f3d-bs bytes output includes dc_packed_interior: {res_boff['bytes_text']}")


# ==============================================================================
# 2. COHORT A: >=100 stable craft completions (default & opt-in f3d-craft-events)
# ==============================================================================
def _p77_run_cohort_a(label, craft_ev=False, allowlist="", fire_events=False, retry_backoff=None, bytes_on=False):
    vm = _p77_make_vm(startup_craft_events=craft_ev, startup_allowlist=allowlist, enable_craft_ids=craft_ev)
    vg = vm.globals()
    vF = vg.F
    vF.add_freeplay()
    vF.on_init()
    _p77_apply_v2(vm)
    if retry_backoff is not None:
        _p77_bs_cmd(vm, f"anchor_retry_backoff {'on' if retry_backoff else 'off'}")
    vg.package.loaded["scripts.belt_sim_options"].read_options()

    vg.settings["global"]["f3d-detail-interval"] = vm.table_from({"value": 6})
    vg.settings["global"]["f3d-detail-radius"] = vm.table_from({"value": 64})
    hello = {"t": "hello", "v": 1, "sid": f"p77a-{label}", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1, "ho": 1, "hp": 1, "ie": 2}
    _p77_send(vm, hello)
    _p77_send(vm, {"t": "focus", "x": 100 * 256, "y": 100 * 256, "r": 64})
    _p77_send(vm, {"t": "bfar", "r": 0, "n": 64, "m": 0})
    for _ in range(5):
        vF.tick()
        vF.take_sent()

    cx, cy = 100.5, 100.5
    machines, m_units, out_belts, out_ins = [], [], [], []
    setup_fn = vm.eval("""function(m, in_c, in_i, out_i, out_b)
      m.set_recipe("iron-gear-wheel")
      local inp = m.get_inventory(defines.inventory.assembling_machine_input)
      if inp then inp.insert({ name = "iron-plate", count = 2000 }) end
      m.status = defines.entity_status.working
      m.crafting_progress = 0
      m.products_finished = 0
      m.crafting_speed = 1.0
      local ci = in_c.get_inventory(defines.inventory.chest)
      if ci then ci.insert({ name = "iron-plate", count = 2000 }) end
      in_i.pickup_target = in_c
      in_i.drop_target = m
      out_i.pickup_target = m
      out_i.drop_target = out_b
      F["raise"]("script_raised_built", { entity = m })
      F["raise"]("script_raised_built", { entity = out_b })
      F["raise"]("script_raised_built", { entity = out_i })
      F["raise"]("script_raised_built", { entity = in_c })
      F["raise"]("script_raised_built", { entity = in_i })
    end""")
    for idx in range(4):
        mx, my = cx + idx * 8, cy
        m = vF.spawn("assembling-machine-1", mx, my, vm.table_from({"force": "player"}))
        m_out_belt = vF.spawn("transport-belt", mx + 3, my, vm.table_from({"force": "player", "direction": 4}))
        m_out_ins = vF.spawn("inserter", mx + 2, my, vm.table_from({"force": "player", "direction": 12}))
        m_in_chest = vF.spawn("wooden-chest", mx - 3, my, vm.table_from({"force": "player"}))
        m_in_ins = vF.spawn("inserter", mx - 2, my, vm.table_from({"force": "player", "direction": 12}))
        setup_fn(m, m_in_chest, m_in_ins, m_out_ins, m_out_belt)
        machines.append(m)
        m_units.append(int(m.unit_number))
        out_belts.append(m_out_belt)
        out_ins.append(m_out_ins)

    step_m = vm.eval("""function(m, b, phase, fire, ev_id, tick)
      if phase == 0 then
        m.products_finished = (m.products_finished or 0) + 1
        m.crafting_progress = 0
        local oi = m.get_output_inventory()
        if oi and oi.get_item_count() < 10 then
          oi.insert({ name = "iron-gear-wheel", count = 1 })
        end
        if fire and ev_id then
          F["raise"](ev_id, { tick = tick, entity = m, recipe = "iron-gear-wheel", bonus = false, product_quality = "normal" })
        end
      else
        m.crafting_progress = phase / 30.0
      end
      if phase == 15 then
        local l1 = b.get_transport_line(1)
        if l1 and #l1 > 0 then l1.clear() end
      end
    end""")

    def step_machines(n_ticks, record_windows=False):
        completions = 0
        per_craft_verifs = []
        # Track per-machine delta since last completion on that machine
        last_pf = {u: 0 for u in m_units}
        last_or = {u: 0 for u in m_units}
        for _ in range(n_ticks):
            t = int(vg.game.tick) + 1
            for mi, m in enumerate(machines):
                phase = (t + mi * 7) % 30
                step_m(m, out_belts[mi], phase, fire_events, 990101 if craft_ev else None, t)
                if phase == 0:
                    completions += 1
                    if record_windows:
                        u = m_units[mi]
                        pf_now = int(vg.F_SPY.pf_by_unit[u] or 0)
                        or_now = int(vg.F_SPY.out_retry_by_unit[u] or 0)
                        # Fixed attribution: per-machine logical verifications = anchor checks + out_retry probes.
                        # Shared O(networks) PNET probes are tracked & reported separately (not per-machine).
                        v_i = (pf_now - last_pf[u]) + (or_now - last_or[u])
                        per_craft_verifs.append(v_i)
                        last_pf[u], last_or[u] = pf_now, or_now
            if t % 120 == 0:
                _p77_send(vm, hello)
            vF.tick()
            vF.take_sent()
        return completions, per_craft_verifs

    step_machines(240, record_windows=False)
    if bytes_on:
        _p77_bs_cmd(vm, "bytes on")
    vm.execute("F_SPY_RESET()")
    c0 = _p77_snap_counts(vm)
    completions, win_verifs = step_machines(900, record_windows=True)  # 4 machines * 30 = 120 completions
    c1 = _p77_snap_counts(vm)
    spy = _p77_to_py(vm.eval("F_SPY"))
    total_logical = spy["products_finished"] + spy["out_retry_probes"]
    mean_v = total_logical / completions
    p95_v = _p77_p95(win_verifs)
    w_bytes = vg.package.loaded["scripts.belt_sim_write"].bytes
    causes = _p77_to_py(w_bytes.causes) if w_bytes.causes is not None else {}
    return vm, machines, m_units, out_belts, out_ins, hello, {
        "completions": completions,
        "anc_checks": c1.get("anchor_checks", 0) - c0.get("anchor_checks", 0),
        "pf": spy["products_finished"],
        "out_retry": spy["out_retry_probes"],
        "pnet_probes": spy["pnet_probes"],
        "mean_logical": round(mean_v, 3),
        "p95_logical": round(p95_v, 3),
        "causes": causes if isinstance(causes, dict) else {},
        "bytes_text": _p77_bs_cmd(vm, "bytes") if bytes_on else [],
    }


vm_a0, m_a0, u_a0, ob_a0, oi_a0, h_a0, res_a0 = _p77_run_cohort_a("default_false", craft_ev=False, bytes_on=True)
check(res_a0["completions"] >= 100, f"77 Cohort A (default false) completions >= 100 (got {res_a0['completions']})")
check(res_a0["mean_logical"] <= 5.0 and res_a0["p95_logical"] <= 5.0,
      f"77 Cohort A (default f3d-craft-events=false) mean & p95 logical verifs/craft <= 5.0: mean={res_a0['mean_logical']} p95={res_a0['p95_logical']} (pf={res_a0['pf']} out_retry={res_a0['out_retry']} pnet={res_a0['pnet_probes']})")
check(res_a0["causes"].get("anc_out_retry", 0) > 0
      and res_a0["causes"].get("anc_pnet_probe", 0) > 0
      and res_a0["causes"].get("anc_craft_verif_sum", 0) > 0,
      f"77 Cohort A live cause counters populated under bytes on: {res_a0['causes']}")

# /f3d-bs diagnostic note when craft_events_034=on and startup f3d-craft-events=false
bs_reply_a0 = _p77_bs_cmd(vm_a0, "")
check(any("startup setting f3d-craft-events is off" in line for line in bs_reply_a0),
      f"77 /f3d-bs warns when craft_events_034=on and f3d-craft-events startup setting is off: {bs_reply_a0}")

vm_a1, m_a1, u_a1, ob_a1, oi_a1, h_a1, res_a1 = _p77_run_cohort_a(
    "optin_ev", craft_ev=True, allowlist="iron-gear-wheel", fire_events=True, bytes_on=True
)
check(res_a1["completions"] >= 100, f"77 Cohort A (opt-in craft events) completions >= 100 (got {res_a1['completions']})")
check(res_a1["mean_logical"] <= 5.0 and res_a1["p95_logical"] <= 5.0,
      f"77 Cohort A (opt-in f3d-craft-events=true) mean & p95 logical verifs/craft <= 5.0: mean={res_a1['mean_logical']} p95={res_a1['p95_logical']} (pf={res_a1['pf']} out_retry={res_a1['out_retry']} pnet={res_a1['pnet_probes']})")
check(res_a1["anc_checks"] < res_a0["anc_checks"],
      f"77 Cohort A opt-in craft events sharply cuts anchor_checks ({res_a1['anc_checks']} vs {res_a0['anc_checks']})")
bs_reply_a1 = _p77_bs_cmd(vm_a1, "")
check(not any("startup setting f3d-craft-events is off" in line for line in bs_reply_a1),
      "77 /f3d-bs omits startup-off note when f3d-craft-events=true")


# ==============================================================================
# 3. EDGE-CASE PRESERVATION (Cohort A+ on opt-in craft-events VM)
# ==============================================================================
def _p77_anc_of(vm, unit):
    return _p77_to_py(vm.eval("""function(u)
      local b = storage.f3d and storage.f3d.bs
      local a = b and b.anchors and b.anchors[u]
      if not a then return nil end
      local out_rn = {}
      for _, ou in ipairs(a.out_u or {}) do
        local ac = b.actors and b.actors[ou]
        out_rn[#out_rn + 1] = ac and ac.out_retry_n or 0
      end
      return {
        st = a.st, conf = a.conf, r_name = a.r_name, r_energy = a.r_energy,
        craft_covered = a.craft_covered, out_blocked = a.out_blocked, out_has = a.out_has,
        rate = a.rate, last_craft = a.last_craft, bo = a.bo, out_rn = out_rn,
        chest_need_audit = a.chest_need_audit, is_chest = a.is_chest,
      }
    end""")(unit))


def _p77_tick(vm, n, hello=None):
    vF = vm.globals().F
    for i in range(n):
        if hello and i % 120 == 0:
            _p77_send(vm, hello)
        vF.tick()
        vF.take_sent()


# 3a. Backoff reset on on_craft_event + quality + productivity coalescing
vm_a1.eval("""function(u, m)
  local b = storage.f3d.bs
  local a = b.anchors[u]
  for _, ou in ipairs(a.out_u) do b.actors[ou].out_retry_n = 5 end
  local t = game.tick
  F["raise"](990101, { tick = t, entity = m, recipe = "iron-gear-wheel", bonus = true, bonus_count = 1, product_quality = "rare" })
  F["raise"](990101, { tick = t, entity = m, recipe = "iron-gear-wheel", bonus = false, product_quality = "uncommon" })
end""")(u_a1[0], m_a1[0])
_p77_tick(vm_a1, 1, h_a1)
st_ev = _p77_anc_of(vm_a1, u_a1[0])
check(all(r == 0 for r in st_ev.get("out_rn", [])),
      f"77 edge: on_craft_event resets out_retry_n ({st_ev.get('out_rn')})")
lc = st_ev.get("last_craft") or {}
check(lc.get("bonus") is True and lc.get("bonus_count", 0) >= 1 and isinstance(lc.get("qualities"), dict)
      and lc["qualities"].get("rare", 0) >= 1 and lc["qualities"].get("uncommon", 0) >= 1,
      f"77 edge: coalesced craft events preserve productivity bonus & quality map: {lc}")

# 3b. Power dip (PNET brownout) resets out_retry_n, drops conf, clears craft_covered
vm_a1.eval("""function(u, m)
  local b = storage.f3d.bs
  local a = b.anchors[u]
  for _, ou in ipairs(a.out_u) do b.actors[ou].out_retry_n = 5 end
  a.craft_covered = true
  m.status = defines.entity_status.no_power
end""")(u_a1[1], m_a1[1])
st_dip = _p77_anc_of(vm_a1, u_a1[1])
for _ in range(12):
    _p77_tick(vm_a1, 1, h_a1)
    st_dip = _p77_anc_of(vm_a1, u_a1[1])
    if not st_dip.get("craft_covered"):
        break
check(not st_dip.get("craft_covered") and all(r == 0 for r in st_dip.get("out_rn", [])),
      f"77 edge: PNET power dip clears craft_covered and resets out_retry_n: {st_dip}")
vm_a1.eval("""function(m) m.status = defines.entity_status.working end""")(m_a1[1])

# 3c. Throttling (low_power) tracks observed rate and clears craft_covered
vm_a1.eval("""function(m)
  m.status = defines.entity_status.low_power
  m.crafting_progress = m.crafting_progress + 0.1
end""")(m_a1[1])
_p77_tick(vm_a1, 18, h_a1)
st_lp = _p77_anc_of(vm_a1, u_a1[1])
check(st_lp.get("st") == "low_power" and not st_lp.get("craft_covered"),
      f"77 edge: low_power throttling clears craft_covered (st={st_lp.get('st')})")
vm_a1.eval("""function(m) m.status = defines.entity_status.working end""")(m_a1[1])

# 3d. Recipe change via on_world_mutated_client clears r_energy, craft_covered, resets out_retry_n
vm_a1.eval("""function(u, m)
  local b = storage.f3d.bs
  local a = b.anchors[u]
  a.craft_covered = true
  for _, ou in ipairs(a.out_u) do b.actors[ou].out_retry_n = 4 end
  package.loaded["scripts.belt_sim_anchor"].on_world_mutated_client(b, m, "recipe")
end""")(u_a1[2], m_a1[2])
st_rc = _p77_anc_of(vm_a1, u_a1[2])
check(st_rc.get("r_energy") is None and not st_rc.get("craft_covered") and all(r == 0 for r in st_rc.get("out_rn", [])),
      f"77 edge: recipe change clears r_energy/craft_covered & resets out_retry_n: {st_rc}")

# 3e. Cancelled craft (progress drops without products_finished increment)
vm_a1.eval("""function(u, m)
  local b = storage.f3d.bs
  local a = b.anchors[u]
  a.cp = 0.8
  a.pred_tick = game.tick + 1
  m.crafting_progress = 0.0
end""")(u_a1[3], m_a1[3])
pf_before = int(vm_a1.eval("function(m) return m.products_finished or 0 end")(m_a1[3]))
_p77_tick(vm_a1, 12, h_a1)
pf_after = int(vm_a1.eval("function(m) return m.products_finished or 0 end")(m_a1[3]))
check(pf_after == pf_before, "77 edge: cancelled craft does not falsely increment products_finished")

# 3f. Blocked output (wait_dest) marks out_blocked, clears craft_covered, wakes & resets on drop-belt space
vm_a1.eval("""function(u, oi_ent, ob_ent)
  local b = storage.f3d.bs
  local a = b.anchors[u]
  a.out_has = true
  a.craft_covered = true
  oi_ent.status = defines.entity_status.waiting_for_space_in_destination
  local ac = b.actors[oi_ent.unit_number]
  ac.out_retry_n = 3
  local bsm = package.loaded["scripts.belt_sim"]
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 60 do
        local name, val = debug.getupvalue(fn, i)
        if not name then break end
        if name == "H" and type(val) == "table" and val.schedule_actor then
          val.schedule_actor(b, oi_ent.unit_number, game.tick + 1, nil, "anchor")
          return
        end
      end
    end
  end
end""")(u_a1[0], oi_a1[0], ob_a1[0])
_p77_tick(vm_a1, 8, h_a1)
st_blk = _p77_anc_of(vm_a1, u_a1[0])
check(bool(st_blk.get("out_blocked")) and not st_blk.get("craft_covered"),
      f"77 edge: blocked output marks out_blocked and clears craft_covered: {st_blk}")
vm_a1.eval("""function(u, ob_ent, oi_ent)
  oi_ent.status = defines.entity_status.working
  package.loaded["scripts.belt_sim_anchor"].wake_belt(storage.f3d.bs, ob_ent.unit_number, 1, 255)
end""")(u_a1[0], ob_a1[0], oi_a1[0])
st_unblk = _p77_anc_of(vm_a1, u_a1[0])
check(all(r == 0 for r in st_unblk.get("out_rn", [])),
      f"77 edge: drop-belt wake resets out_retry_n: {st_unblk.get('out_rn')}")

# 3g. Stack inserter partial-stack change triggers total mismatch check
vm_stk = _p77_make_vm()
vg_s = vm_stk.globals()
vF_s = vg_s.F
vF_s.add_freeplay()
vF_s.on_init()
_p77_apply_v2(vm_stk)
vg_s.settings["global"]["f3d-detail-interval"] = vm_stk.table_from({"value": 6})
vg_s.settings["global"]["f3d-detail-radius"] = vm_stk.table_from({"value": 64})
h_stk = {"t": "hello", "v": 1, "sid": "p77-stk", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1, "ho": 1, "hp": 1, "ie": 2}
_p77_send(vm_stk, h_stk)
_p77_send(vm_stk, {"t": "focus", "x": 140 * 256, "y": 140 * 256, "r": 64})
_p77_send(vm_stk, {"t": "bfar", "r": 0, "n": 64, "m": 0})
_p77_tick(vm_stk, 5, h_stk)
sb_stk = vF_s.spawn("transport-belt", 140.5, 140.5, vm_stk.table_from({"force": "player", "direction": 4}))
for idx_s in range(4):
    vF_s.put_on_belt(sb_stk, 1, "iron-plate", 0.125 + idx_s * 0.25, 70000 + idx_s, 4)
vF_s["raise"]("script_raised_built", vm_stk.table_from({"entity": sb_stk}))
_p77_tick(vm_stk, 180, h_stk)
# Change stack count on an interior item (same n, p1, pn, different total!)
vm_stk.eval("""function(b)
  local l = b.get_transport_line(1)
  local items = l.get_detailed_contents()
  items[2].stack.count = 2
end""")(sb_stk)
vm_stk.globals().package.loaded["scripts.belt_sim"].pc_every = 1
_p77_bs_cmd(vm_stk, "quiet_pc off")
vm_stk.execute("F_SPY_RESET()")
_p77_tick(vm_stk, 180, h_stk)
spy_stk = _p77_to_py(vm_stk.eval("F_SPY"))
check(_p77_dict(spy_stk.get("dc_by_unit")).get(str(int(sb_stk.unit_number)), 0) >= 1,
      f"77 edge: stack inserter partial-stack total mismatch triggers full read: {spy_stk.get('dc_by_unit')}")

# 3h. Bots (logistic chest), circuit chest, manual chest edit, full/empty chest wake
vm_a1.eval("""function(x, y)
  local lc = F.spawn("requester-chest", x, y, { force = "player" })
  local li = F.spawn("inserter", x + 1, y, { force = "player", direction = 12 })
  local lb = F.spawn("transport-belt", x + 2, y, { force = "player", direction = 4 })
  li.pickup_target = lc; li.drop_target = lb
  F["raise"]("script_raised_built", { entity = lc })
  F["raise"]("script_raised_built", { entity = lb })
  F["raise"]("script_raised_built", { entity = li })
  local mc = F.spawn("wooden-chest", x, y + 6, { force = "player" })
  local mi = F.spawn("inserter", x + 1, y + 6, { force = "player", direction = 12 })
  local mb = F.spawn("transport-belt", x + 2, y + 6, { force = "player", direction = 4 })
  mi.pickup_target = mc; mi.drop_target = mb
  F["raise"]("script_raised_built", { entity = mc })
  F["raise"]("script_raised_built", { entity = mb })
  F["raise"]("script_raised_built", { entity = mi })
  package.loaded["scripts.belt_sim_anchor"].on_world_mutated_client(storage.f3d.bs, mc, "fast_transfer", nil, nil, { from_player = true })
  local cc = F.spawn("wooden-chest", x, y + 12, { force = "player" })
  cc.get_or_create_control_behavior()
  local ci = F.spawn("inserter", x + 1, y + 12, { force = "player", direction = 12 })
  local cb = F.spawn("transport-belt", x + 2, y + 12, { force = "player", direction = 4 })
  ci.pickup_target = cc; ci.drop_target = cb
  F["raise"]("script_raised_built", { entity = cc })
  F["raise"]("script_raised_built", { entity = cb })
  F["raise"]("script_raised_built", { entity = ci })
  local dr = F.spawn("electric-mining-drill", x + 8, y, { force = "player", direction = 4 })
  local db = F.spawn("transport-belt", x + 10, y, { force = "player", direction = 4 })
  dr.drop_target = db
  F["raise"]("script_raised_built", { entity = dr })
  F["raise"]("script_raised_built", { entity = db })
  return { lc.unit_number, mc.unit_number, cc.unit_number, mb.unit_number, dr.unit_number }
end""")(105.5, 118.5)
_p77_tick(vm_a1, 18, h_a1)
edge_res = _p77_to_py(vm_a1.eval("""(function()
  local b = storage.f3d.bs
  local n_anc = b.anchor_list and #b.anchor_list or 0
  local has_drill = (b.sched and b.sched.sources ~= nil) or (b.drill_list ~= nil)
  return { n_anc = n_anc, has_drill = has_drill }
end)()"""))
check(edge_res.get("n_anc", 0) >= 4, f"77 edge: logistic/manual/circuit chests tracked by anchor system: {edge_res}")
# Full/empty chest wake: wake_belt on manual chest's belt resets backoff
chest_wake_ok = bool(vm_a1.eval("""(function()
  local b = storage.f3d.bs
  for _, ou in ipairs(b.anchor_list or {}) do
    local a = b.anchors[ou]
    if a and a.is_chest and a.out_u and #a.out_u > 0 then
      a.bo = 180
      a.out_blocked = true
      local ac = b.actors[a.out_u[1]]
      local bu = ac and ac[3]
      if bu then
        package.loaded["scripts.belt_sim_anchor"].wake_belt(b, bu, 1, 255)
        return a.bo == nil
      end
    end
  end
  return false
end)()"""))
check(chest_wake_ok, "77 edge: full/empty chest backoff resets immediately on drop-belt wake")

# ==============================================================================
# 4. Express-loader M.skip_flow guard (Wave 2B Fix #1)
# ==============================================================================
def _p77_take_bs(vm):
    lm, sl = {}, {}
    raw_sent = vm.globals().F.take_sent()
    for item in raw_sent.values():
        d = sent_data(item)
        for m in protocol.split_datagram(d):
            if m.get("t") != "bs":
                continue
            lm_arr = m.get("lm", [])
            for i in range(0, len(lm_arr), 12):
                lm[int(lm_arr[i])] = [int(x) for x in lm_arr[i + 1:i + 12]]
            sl_arr = m.get("sl", [])
            idx = 0
            while idx < len(sl_arr):
                key = int(sl_arr[idx])
                tk = int(sl_arr[idx + 1])
                cnt = int(sl_arr[idx + 2])
                items = [sl_arr[idx + 3 + 4 * j:idx + 7 + 4 * j] for j in range(cnt)]
                sl[key] = (tk, items)
                idx += 3 + 4 * cnt
    return lm, sl


def _p77_run_loader_skip_flow(guard_on, add_inserter=False):
    vm = _p77_make_vm()
    vg = vm.globals()
    vF = vg.F
    vF.add_freeplay()
    vF.on_init()
    _p77_apply_v2(vm)
    # Match express-loader / express-transport-belt speed: 24/256 tile/tick.
    vg.prototypes.entity["loader"].belt_speed = 24 / 256
    vg.prototypes.entity["transport-belt"].belt_speed = 24 / 256
    # Use a fresh VM where we explicitly toggle skip_flow_loader_guard when present.
    has_opt = bool(vm.eval('package.loaded["scripts.belt_sim_options"].OPTIONS.skip_flow_loader_guard ~= nil'))
    if guard_on is not None and has_opt:
        _p77_bs_cmd(vm, f"skip_flow_loader_guard {'on' if guard_on else 'off'}")
    _p77_bs_cmd(vm, "quiet_pc off")
    vg.package.loaded["scripts.belt_sim_options"].read_options()

    vg.settings["global"]["f3d-detail-interval"] = vm.table_from({"value": 6})
    vg.settings["global"]["f3d-detail-radius"] = vm.table_from({"value": 64})
    hello = {"t": "hello", "v": 1, "sid": f"p77ldr-{guard_on}-{add_inserter}", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1, "ho": 1, "hp": 1, "ie": 2}
    _p77_send(vm, hello)
    _p77_send(vm, {"t": "focus", "x": 141 * 256, "y": 140 * 256, "r": 64})
    _p77_send(vm, {"t": "bfar", "r": 0, "n": 64, "m": 0})
    for _ in range(5):
        vF.tick()
        vF.take_sent()

    ldr = vF.spawn("loader", 140.5, 140.5, vm.table_from({"force": "player", "direction": 4, "type": "output"}))
    b1 = vF.spawn("transport-belt", 141.5, 140.5, vm.table_from({"force": "player", "direction": 4}))
    b2 = vF.spawn("transport-belt", 142.5, 140.5, vm.table_from({"force": "player", "direction": 4}))
    vF.link_belts(ldr, b1)
    vF.link_belts(b1, b2)
    uid = 91000
    for p256 in (56, 120, 184, 248):
        uid += 1
        vF.put_on_belt(b1, 1, "iron-plate", p256 / 256.0, uid)
    vF["raise"]("script_raised_built", vm.table_from({"entity": ldr}))
    vF["raise"]("script_raised_built", vm.table_from({"entity": b1}))
    vF["raise"]("script_raised_built", vm.table_from({"entity": b2}))
    if add_inserter:
        ins = vF.spawn("inserter", 141.5, 141.5, vm.table_from({"force": "player", "direction": 0}))
        ins.pickup_target = b1
        vF["raise"]("script_raised_built", vm.table_from({"entity": ins}))

    all_lm = {}
    for _ in range(12):
        vF.tick()
        lm_i, _ = _p77_take_bs(vm)
        all_lm.update(lm_i)

    ldr_u, b1_u = int(ldr.unit_number), int(b1.unit_number)
    b1_state = _p77_to_py(vm.eval("""function(lu, bu)
      local b = storage.f3d.bs
      local br = b.belts[bu]
      return {
        ldr_in_belts = b.belts[lu] ~= nil,
        b1_in_iset = b.iset[bu] ~= nil,
        b1_in_wset = b.wset[bu] ~= nil,
        b1_in_oset = b.oset[bu] ~= nil,
        b1_rec12 = br and br[12] or false,
        b1_rec22 = br and br[22] or false,
        b1_rec27 = br and br[27] or false,
      }
    end""")(ldr_u, b1_u))

    # Align to right after a bs watch tick (period = 6).
    bs_mod = vg.package.loaded["scripts.belt_sim"]
    flow0 = int(bs_mod.counts.flow or 0)
    k1 = b1_u * 8 + 1
    sl_p1s = []
    # Advance 3 consecutive 6-tick steps: p1 cycles 56 -> 40 -> 24 -> 8 (6*24 = 144 = 2*64 + 16).
    cur_uids = [91001, 91002, 91003, 91004]
    for step_p1 in (40, 24, 8):
        # Replace line 1 contents: 2 items exited front, 2 new items entered back, same count & spacing.
        vm.eval("""function(ent, p1, u_old1, u_old2, u_new1, u_new2)
          F.move_on_belt(ent, 1, u_old1, nil)
          F.move_on_belt(ent, 1, u_old2, nil)
          local line = ent.get_transport_line(1)
          local items = line.get_detailed_contents()
          F.move_on_belt(ent, 1, items[1].unique_id, p1 / 256.0)
          F.move_on_belt(ent, 1, items[2].unique_id, (p1 + 64) / 256.0)
          F.put_on_belt(ent, 1, "iron-plate", (p1 + 128) / 256.0, u_new1)
          F.put_on_belt(ent, 1, "iron-plate", (p1 + 192) / 256.0, u_new2)
        end""")(b1, step_p1, cur_uids[0], cur_uids[1], uid + 1, uid + 2)
        cur_uids = [cur_uids[2], cur_uids[3], uid + 1, uid + 2]
        uid += 2
        for _ in range(6):
            vF.tick()
            _, sl_i = _p77_take_bs(vm)
            if k1 in sl_i:
                sl_p1s.append(int(sl_i[k1][1][0][2]))
    # Drain the final 6-tick bs send round (reads emit on the round's flush tick).
    for _ in range(6):
        vF.tick()
        _, sl_i = _p77_take_bs(vm)
        if k1 in sl_i:
            sl_p1s.append(int(sl_i[k1][1][0][2]))

    flow_delta = int(bs_mod.counts.flow or 0) - flow0
    return {
        "has_opt": has_opt,
        "ldr_lm_kind": all_lm.get(ldr_u * 8 + 1, [None])[0],
        "b1_state": b1_state,
        "flow_delta": flow_delta,
        "sl_p1s": sl_p1s,
    }


ldr_on = _p77_run_loader_skip_flow(True, add_inserter=False)
check(ldr_on["ldr_lm_kind"] == 7,
      f"77 loader: express-loader emitted in lm with kind==7 (got {ldr_on['ldr_lm_kind']})")
check(ldr_on["b1_state"]["ldr_in_belts"] and not ldr_on["b1_state"]["b1_in_iset"] and ldr_on["b1_state"]["b1_rec12"],
      f"77 loader: loader inside b.belts leaves downstream b1_in_iset==false with rec12==true: {ldr_on['b1_state']}")
check(ldr_on["flow_delta"] == 0 and ldr_on["sl_p1s"][:3] == [40, 24, 8],
      f"77 loader: M.skip_flow must not suppress express-loader-fed 6t updates (56->40->24->8): {ldr_on}")

ldr_ins = _p77_run_loader_skip_flow(True, add_inserter=True)
check(ldr_ins["flow_delta"] == 0 and ldr_ins["sl_p1s"][:3] == [40, 24, 8],
      f"77 loader+inserter: M.skip_flow must not suppress loader-adjacent belt sharing an inserter: {ldr_ins}")


def _p77_run_boundary_dt_speed(guard_on):
    vm = _p77_make_vm()
    vg = vm.globals()
    vF = vg.F
    vF.add_freeplay()
    vF.on_init()
    _p77_apply_v2(vm)
    vg.prototypes.entity["transport-belt"].belt_speed = 24 / 256
    has_opt = bool(vm.eval('package.loaded["scripts.belt_sim_options"].OPTIONS.skip_flow_loader_guard ~= nil'))
    if guard_on is not None and has_opt:
        _p77_bs_cmd(vm, f"skip_flow_loader_guard {'on' if guard_on else 'off'}")
    _p77_bs_cmd(vm, "quiet_pc off")
    vg.package.loaded["scripts.belt_sim_options"].read_options()
    vg.settings["global"]["f3d-detail-interval"] = vm.table_from({"value": 6})
    vg.settings["global"]["f3d-detail-radius"] = vm.table_from({"value": 64})
    hello = {"t": "hello", "v": 1, "sid": f"p77bnd-{guard_on}", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1, "ho": 1, "hp": 1, "ie": 2}
    _p77_send(vm, hello)
    _p77_send(vm, {"t": "focus", "x": 141 * 256, "y": 140 * 256, "r": 64})
    _p77_send(vm, {"t": "bfar", "r": 0, "n": 64, "m": 0})
    for _ in range(5):
        vF.tick()
        vF.take_sent()
    # Non-loader watched boundary belt with NO upstream belt in b.belts (e.g. circuit-watched head of line).
    b1 = vF.spawn("transport-belt", 141.5, 140.5, vm.table_from({"force": "player", "direction": 4}))
    b1.get_or_create_control_behavior()
    for idx_i, p256 in enumerate((56, 120, 184, 248)):
        vF.put_on_belt(b1, 1, "iron-plate", p256 / 256.0, 92001 + idx_i)
    vF["raise"]("script_raised_built", vm.table_from({"entity": b1}))
    for _ in range(12):
        vF.tick()
        vF.take_sent()
    bs_mod = vg.package.loaded["scripts.belt_sim"]
    flow0 = int(bs_mod.counts.flow or 0)
    k1 = int(b1.unit_number) * 8 + 1
    sl_p1s = []
    cur_uids = [92001, 92002, 92003, 92004]
    nxt_uid = 92010
    for step_p1 in (40, 24):
        vm.eval("""function(ent, p1, u_old1, u_old2, u_new1, u_new2)
          F.move_on_belt(ent, 1, u_old1, nil)
          F.move_on_belt(ent, 1, u_old2, nil)
          local line = ent.get_transport_line(1)
          local items = line.get_detailed_contents()
          F.move_on_belt(ent, 1, items[1].unique_id, p1 / 256.0)
          F.move_on_belt(ent, 1, items[2].unique_id, (p1 + 64) / 256.0)
          F.put_on_belt(ent, 1, "iron-plate", (p1 + 128) / 256.0, u_new1)
          F.put_on_belt(ent, 1, "iron-plate", (p1 + 192) / 256.0, u_new2)
        end""")(b1, step_p1, cur_uids[0], cur_uids[1], nxt_uid, nxt_uid + 1)
        cur_uids = [cur_uids[2], cur_uids[3], nxt_uid, nxt_uid + 1]
        nxt_uid += 2
        for _ in range(6):
            vF.tick()
            _, sl_i = _p77_take_bs(vm)
            if k1 in sl_i:
                sl_p1s.append(int(sl_i[k1][1][0][2]))
    for _ in range(6):
        vF.tick()
        _, sl_i = _p77_take_bs(vm)
        if k1 in sl_i:
            sl_p1s.append(int(sl_i[k1][1][0][2]))
    return {"flow_delta": int(bs_mod.counts.flow or 0) - flow0, "sl_p1s": sl_p1s}


bnd_on = _p77_run_boundary_dt_speed(True)
check(bnd_on["flow_delta"] == 0 and bnd_on["sl_p1s"][:2] == [40, 24],
      f"77 boundary: non-empty watched boundary lane with no upstream and dt*speed>=GAP must not skip flow: {bnd_on}")


# ==============================================================================
# 5. Exp 6C regression: settled_packed_noread mixed steady & swapped middle kinds
# ==============================================================================
def _p77_parse_pf(vm):
    pfs = []
    raw_sent = vm.globals().F.take_sent()
    for item in raw_sent.values():
        d = sent_data(item)
        for m in protocol.split_datagram(d):
            if m.get("t") != "bs":
                continue
            pf = m.get("pf") or []
            for i in range(0, len(pf), 5):
                if i + 4 < len(pf):
                    pfs.append((int(pf[i]), int(pf[i + 1]), int(pf[i + 2]), int(pf[i + 3]), int(pf[i + 4])))
    return pfs


def _p77_make_packed_world(label, pattern, n_belts=16, pc_every=None, quiet_pc=None, belt_speed=None, qualities=None,
                           watch_interior=False, drift_watched=False):
    vm = _p77_make_vm()
    vg = vm.globals()
    vF = vg.F
    vF.add_freeplay()
    vF.on_init()
    _p77_apply_v2(vm)
    if belt_speed is not None:
        vg.prototypes.entity["transport-belt"].belt_speed = belt_speed
    if quiet_pc is not None:
        _p77_bs_cmd(vm, f"quiet_pc {'on' if quiet_pc else 'off'}")
    if drift_watched:
        _p77_bs_cmd(vm, "drift_watched on")
    vg.package.loaded["scripts.belt_sim_options"].read_options()
    if pc_every is not None:
        vg.package.loaded["scripts.belt_sim"].pc_every = pc_every
    vg.settings["global"]["f3d-detail-interval"] = vm.table_from({"value": 6})
    vg.settings["global"]["f3d-detail-radius"] = vm.table_from({"value": 64})
    hello = {"t": "hello", "v": 1, "sid": f"p77m-{label}", "w": 1, "z": 1, "bl": 1, "bs": 1,
             "ss": 1, "sp": 1, "ef": 1, "ho": 1, "hp": 1, "ie": 2}
    _p77_send(vm, hello)
    _p77_send(vm, {"t": "focus", "x": 120 * 256, "y": 100 * 256, "r": 64})
    _p77_send(vm, {"t": "bfar", "r": 0, "n": 64, "m": 0})
    _p77_tick(vm, 5, hello)
    belts, units = [], []
    uid = 60000
    for i in range(n_belts):
        b = vF.spawn("transport-belt", 112.5 + i, 100.5, vm.table_from({"force": "player", "direction": 4}))
        if watch_interior and 2 <= i < n_belts - 2:
            b.get_or_create_control_behavior()
        belts.append(b)
        units.append(int(b.unit_number))
    for i in range(n_belts - 1):
        vF.link_belts(belts[i], belts[i + 1])
    for b in belts:
        for line_i in (1, 2):
            for p_idx, item_name in enumerate(pattern):
                uid += 1
                qual = qualities[p_idx] if qualities else None
                if qual:
                    vF.put_on_belt(b, line_i, item_name, 0.125 + p_idx * 0.25, uid, 0, qual, 1)
                else:
                    vF.put_on_belt(b, line_i, item_name, 0.125 + p_idx * 0.25, uid)
        vF["raise"]("script_raised_built", vm.table_from({"entity": b}))
    _p77_tick(vm, 300, hello)
    return vm, belts, units, hello


# 5a. Stationary steady mixed-kind packed belt -> dc_int == 0 over 600t (pc_every=1, quiet_pc=off)
vm_mx, belts_mx, units_mx, hello_mx = _p77_make_packed_world(
    "mixed_steady", ["iron-plate", "copper-plate", "iron-plate", "copper-plate"],
    n_belts=16, pc_every=1, quiet_pc=False,
)
dr0_mx = int(vm_mx.globals().F.detailed_reads or 0)
vm_mx.execute("F_SPY_RESET()")
_p77_tick(vm_mx, 600, hello_mx)
dr1_mx = int(vm_mx.globals().F.detailed_reads or 0)
spy_mx = _p77_to_py(vm_mx.eval("F_SPY"))
dc_u_mx = _p77_dict(spy_mx.get("dc_by_unit"))
dc_int_mx = sum(int(dc_u_mx.get(str(u), 0)) for u in units_mx[2:14])
check(dc_int_mx == 0 and spy_mx["get_detailed_contents"] == (dr1_mx - dr0_mx),
      f"77 Exp6C 5a: stationary mixed packed interior dc_int == 0 over 600t (got {dc_int_mx}, spy={spy_mx['get_detailed_contents']}, dr={dr1_mx - dr0_mx})")

# 5a'. The middle item a check names (`pf` mid_pos) is the one the client compares it with, by the check's tick
# (lines_v2_wire.cpp pf_check_matches): by the bridge's own count of updates, half the checks of a packed belt disagreed.
mid_seen, mid_wrong = {3: 0, 4: 0, 8: 0}, []
for mid_n in mid_seen:
    vm_mid, hello_mid = vm_mx, hello_mx
    if mid_n != 4:
        vm_mid, _, _, hello_mid = _p77_make_packed_world(f"middle_{mid_n}", (["iron-plate", "copper-plate"] * 4)[:mid_n], pc_every=1, quiet_pc=False)
    vm_mid.globals().F.take_sent()
    for i in range(240):
        if i % 120 == 0:
            _p77_send(vm_mid, hello_mid)
        vm_mid.globals().F.tick()
        for raw in vm_mid.globals().F.take_sent().values():
            for m in protocol.split_datagram(sent_data(raw)):
                pcs = {(int(q[0]), int(q[1])): q for q in zip(*[iter(m.get("pc") or [])] * 5)} if m.get("t") == "bs" else {}
                for key, pf_tick, _total, mid, _hash in zip(*[iter(m.get("pf") or [])] * 5) if pcs else ():
                    _k, _t, n, p1, pn = (int(x) for x in pcs.get((int(key), int(pf_tick)), (0, 0, 0, 0, 0)))
                    if n != mid_n or int(mid) < 0 or pn - p1 != 64 * (n - 1):
                        continue
                    mid_seen[n] += 1
                    if int(mid) != p1 + 64 * (1 + (int(pf_tick) + int(key)) % (n - 2)):
                        mid_wrong.append((int(key), int(pf_tick), n, p1, int(mid)))
check(min(mid_seen.values()) > 100 and not mid_wrong,
      f"77 Exp6C 5a': the middle item sent is the client's, by the check's tick ({len(mid_wrong)} of {mid_seen} another, e.g. {mid_wrong[:3]})")

# 5b. Flowing steady mixed-kind packed belt (watched interior via skip_flow + drift_watched) -> dc_int == 0
vm_fl, belts_fl, units_fl, hello_fl = _p77_make_packed_world(
    "mixed_flow", ["iron-plate", "copper-plate", "iron-plate", "copper-plate"],
    n_belts=16, pc_every=1, quiet_pc=False, belt_speed=8 / 256,
    watch_interior=True, drift_watched=True,
)
# Align positions to 56, 120, 184, 248 (1/256) and let watched interior lanes wake, read 56, and seed _mid_sig.
vm_fl.eval("""function(blts)
  for bi = 1, #blts do
    local b = blts[bi]
    for li = 1, 2 do
      local dc = b.get_transport_line(li).get_detailed_contents()
      for k = 1, #dc do
        F.move_on_belt(b, li, dc[k].unique_id, (56 + (k - 1) * 64) / 256.0)
      end
    end
  end
end""")(vm_fl.table_from(belts_fl))
for _ in range(20):
    _p77_tick(vm_fl, 6, hello_fl)
    aligned = bool(vm_fl.eval("""function(us)
      local b = storage.f3d.bs
      for i = 3, #us - 2 do
        for li = 1, 2 do
          local r = b.lanes[us[i] * 8 + li]
          if not (r and r[2] == 56 and r._mid_t == r[5]) then return false end
        end
      end
      return true
    end""")(vm_fl.table_from(units_fl)))
    if aligned:
        break
check(aligned, "77 Exp6C 5b setup: all watched interior lanes read p1=56 and seeded _mid_sig before skip_flow")
flow0_fl = int(vm_fl.globals().package.loaded["scripts.belt_sim"].counts.flow or 0)
pc0_fl = int(vm_fl.globals().package.loaded["scripts.belt_sim"].counts.pc or 0)
vm_fl.execute("F_SPY_RESET()")
for p1_256 in (50, 44, 38, 32, 26, 20, 14, 8):
    vm_fl.eval("""function(blts, p1)
      for bi = 1, #blts do
        local b = blts[bi]
        for li = 1, 2 do
          local dc = b.get_transport_line(li).get_detailed_contents()
          for k = 1, #dc do
            F.move_on_belt(b, li, dc[k].unique_id, (p1 + (k - 1) * 64) / 256.0)
          end
        end
      end
    end""")(vm_fl.table_from(belts_fl), p1_256)
    _p77_tick(vm_fl, 6, hello_fl)
flow_delta_fl = int(vm_fl.globals().package.loaded["scripts.belt_sim"].counts.flow or 0) - flow0_fl
pc_delta_fl = int(vm_fl.globals().package.loaded["scripts.belt_sim"].counts.pc or 0) - pc0_fl
spy_fl = _p77_to_py(vm_fl.eval("F_SPY"))
dc_u_fl = _p77_dict(spy_fl.get("dc_by_unit"))
dc_int_fl = sum(int(dc_u_fl.get(str(u), 0)) for u in units_fl[2:14])
check(flow_delta_fl > 0 and pc_delta_fl > 0 and dc_int_fl == 0,
      f"77 Exp6C 5b: flowing steady mixed packed interior (skip_flow 56->8) dc_int == 0 (got {dc_int_fl}, flow={flow_delta_fl}, pc={pc_delta_fl}, causes={spy_fl.get('dc_by_cause')})")

# 5c. Same-position swapped middle item kinds (both same-UID and swapped-UID) -> caught with pf.hash != pre_hash
for _swap_uids in (False, True):
    vm_sw, belts_sw, units_sw, hello_sw = _p77_make_packed_world(
        f"swap_{_swap_uids}", ["iron-plate", "iron-plate", "copper-plate", "copper-plate"],
        n_belts=8, pc_every=1, quiet_pc=False,
    )
    sw_belt = belts_sw[4]
    sw_unit = units_sw[4]
    sw_key = sw_unit * 8 + 1
    # Capture baseline hash via force_pu drift_check before mutating.
    pre_hash = int(vm_sw.eval("""function(unit)
      local w = package.loaded["scripts.belt_sim_watch"]
      local b = storage.f3d.bs
      for _, fn in pairs(w) do
        if type(fn) == "function" then
          for i = 1, 60 do
            local nm, val = debug.getupvalue(fn, i)
            if not nm then break end
            if nm == "drift_check" and type(val) == "function" then
              local p = { pc = {}, pf = {} }
              val(b, b.belts[unit][1], unit, p, true)
              return p.pf[5] or 0
            end
          end
        end
      end
      return 0
    end""")(sw_unit))
    vm_sw.eval("""function(b, swap_u)
      local dc = b.get_transport_line(1).get_detailed_contents()
      local arr = {}
      for i = 1, #dc do
        arr[i] = { name = dc[i].stack.name, pos = dc[i].position, uid = dc[i].unique_id }
      end
      for i = 1, #arr do F.move_on_belt(b, 1, arr[i].uid, nil) end
      arr[2].name, arr[3].name = arr[3].name, arr[2].name
      if swap_u then arr[2].uid, arr[3].uid = arr[3].uid, arr[2].uid end
      for i = 1, #arr do F.put_on_belt(b, 1, arr[i].name, arr[i].pos, arr[i].uid) end
    end""")(sw_belt, _swap_uids)
    vm_sw.execute("F_SPY_RESET()")
    vm_sw.globals().F.take_sent()
    post_hashes = set()
    for step_sw in range(60):
        vm_sw.globals().F.tick()
        for pk_k, _, _, _, pk_h in _p77_parse_pf(vm_sw):
            if pk_k == sw_key and pk_h != 0:
                post_hashes.add(pk_h)
    spy_sw = _p77_to_py(vm_sw.eval("F_SPY"))
    dc_sw = int(_p77_dict(spy_sw.get("dc_by_unit")).get(str(sw_unit), 0))
    check(dc_sw >= 1 and pre_hash != 0 and bool(post_hashes) and pre_hash not in post_hashes,
          f"77 Exp6C 5c: same-position middle kind swap (swap_uids={_swap_uids}) caught via rotating line[mid_idx]: dc={dc_sw} pre_h={pre_hash} post_h={sorted(post_hashes)}")

# 5d. Same-position middle quality swap -> caught via rotating line[mid_idx].quality
vm_q, belts_q, units_q, hello_q = _p77_make_packed_world(
    "qual_swap", ["iron-plate", "iron-plate", "iron-plate", "iron-plate"],
    n_belts=8, pc_every=1, quiet_pc=False, qualities=["normal", "normal", "rare", "rare"],
)
q_belt, q_unit = belts_q[4], units_q[4]
vm_q.eval("""function(b)
  local dc = b.get_transport_line(1).get_detailed_contents()
  local arr = {}
  for i = 1, #dc do
    arr[i] = { name = dc[i].stack.name, pos = dc[i].position, uid = dc[i].unique_id, q = dc[i].stack.quality.name }
  end
  for i = 1, #arr do F.move_on_belt(b, 1, arr[i].uid, nil) end
  arr[2].q, arr[3].q = arr[3].q, arr[2].q
  for i = 1, #arr do F.put_on_belt(b, 1, arr[i].name, arr[i].pos, arr[i].uid, 0, arr[i].q, 1) end
end""")(q_belt)
vm_q.execute("F_SPY_RESET()")
_p77_tick(vm_q, 60, hello_q)
spy_q = _p77_to_py(vm_q.eval("F_SPY"))
dc_q = int(_p77_dict(spy_q.get("dc_by_unit")).get(str(q_unit), 0))
check(dc_q >= 1,
      f"77 Exp6C 5d: same-position middle quality swap caught via rotating line[mid_idx]: dc={dc_q}")

# 5e. Non-symmetric slot-3-only kind corruption on uniform lane under default even pc_every=32
vm_ns, belts_ns, units_ns, hello_ns = _p77_make_packed_world(
    "nonsym_slot3", ["iron-plate", "iron-plate", "iron-plate", "iron-plate"],
    n_belts=8, pc_every=32, quiet_pc=False,
)
ns_belt, ns_unit = belts_ns[4], units_ns[4]
vm_ns.eval("""function(b)
  local dc = b.get_transport_line(1).get_detailed_contents()
  local arr = {}
  for i = 1, #dc do
    arr[i] = { name = dc[i].stack.name, pos = dc[i].position, uid = dc[i].unique_id }
  end
  for i = 1, #arr do F.move_on_belt(b, 1, arr[i].uid, nil) end
  arr[3].name = "copper-plate"
  for i = 1, #arr do F.put_on_belt(b, 1, arr[i].name, arr[i].pos, arr[i].uid) end
end""")(ns_belt)
vm_ns.execute("F_SPY_RESET()")
_p77_tick(vm_ns, 500, hello_ns)
spy_ns = _p77_to_py(vm_ns.eval("F_SPY"))
dc_ns = int(_p77_dict(spy_ns.get("dc_by_unit")).get(str(ns_unit), 0))
check(dc_ns >= 1,
      f"77 Exp6C 5e: slot-3-only kind corruption caught under even pc_every=32 via per-lane _mid_rot: dc={dc_ns}")


# ==============================================================================
# 6. Wave 4: split_evid_034 & lane_wake_034 starvation / stale-hold regressions
# ==============================================================================
def _p77_make_split_evid_vm(label, detail_interval=4, split_quiet=False, pflow_mode="shadow"):
    vm = _p77_make_vm()
    vg = vm.globals()
    vF = vg.F
    vF.add_freeplay()
    vF.on_init()
    _p77_apply_v2(vm)
    _p77_bs_cmd(vm, "det_split on")
    _p77_bs_cmd(vm, f"split_quiet {'on' if split_quiet else 'off'}")
    _p77_bs_cmd(vm, f"pflow {pflow_mode}")
    _p77_bs_cmd(vm, "sx_packed on")
    _p77_bs_cmd(vm, "split_evid_034 on")
    _p77_bs_cmd(vm, "lane_wake_034 on")
    _p77_bs_cmd(vm, "hold_inputs on")
    _p77_bs_cmd(vm, "splitter_sleep on")
    _p77_bs_cmd(vm, "quiet_pc off")
    vF.commands["f3d-perf"](vm.table_from({"name": "f3d-perf", "parameter": "launch splitter_fix on"}))
    vg.package.loaded["scripts.belt_sim_options"].read_options()
    vg.settings["global"]["f3d-detail-interval"] = vm.table_from({"value": detail_interval})
    vg.settings["global"]["f3d-detail-radius"] = vm.table_from({"value": 64})
    hello = {"t": "hello", "v": 1, "sid": f"p77se-{label}", "w": 1, "z": 1, "bl": 1, "bs": 1,
             "ss": 1, "sp": 1, "ef": 1, "ho": 1, "hp": 1, "ie": 2, "sxp": 1}
    _p77_send(vm, hello)
    _p77_send(vm, {"t": "focus", "x": 120 * 256, "y": 100 * 256, "r": 64})
    _p77_send(vm, {"t": "bfar", "r": 0, "n": 64, "m": 0})
    _p77_tick(vm, 5, hello)
    return vm, hello


def _p77_spawn_evid_splitter(vm, x, y, direction=4):
    return vm.eval("""function(x, y, dir)
      local sp = F.spawn("splitter", x, y, { force = "player", direction = dir, lines = 8 })
      local in_l = F.spawn("transport-belt", x - 1, y - 0.5, { force = "player", direction = dir })
      local in_r = F.spawn("transport-belt", x - 1, y + 0.5, { force = "player", direction = dir })
      local out_l = F.spawn("transport-belt", x + 1, y - 0.5, { force = "player", direction = dir })
      local out_r = F.spawn("transport-belt", x + 1, y + 0.5, { force = "player", direction = dir })
      F.link_belts(in_l, sp); F.link_belts(in_r, sp)
      F.link_belts(sp, out_l); F.link_belts(sp, out_r)
      for _, e in ipairs({ in_l, in_r, sp, out_l, out_r }) do
        F["raise"]("script_raised_built", { entity = e })
      end
      return { in_l, in_r, sp, out_l, out_r }
    end""")(x, y, direction)


def _p77_fill_packed(vm, ent, lane_idxs, item_name, start_pos, uid_base, n_items=None):
    return int(vm.eval("""function(ent, idxs, name, p0, uid, n_lim)
      local max_n = n_lim or 4
      for _, li in ipairs(idxs) do
        local line = ent.get_transport_line(li)
        if line then
          local pos = p0
          local placed = 0
          while pos < 0.999 and placed < max_n do
            uid = uid + 1
            local ok = pcall(F.put_on_belt, ent, li, name, pos, uid)
            if not ok then break end
            pos = pos + 0.25
            placed = placed + 1
          end
        end
      end
      return uid
    end""")(ent, vm.table_from(list(lane_idxs)), item_name, start_pos, uid_base, n_items))


def _p77_adv_packed(vm, ent, lane_idxs, shift_256, item_name, uid_base):
    return int(vm.eval("""function(ent, idxs, shift, name, uid)
      local ds = shift / 256.0
      for _, li in ipairs(idxs) do
        local line = ent.get_transport_line(li)
        if line then
          local dc = line.get_detailed_contents()
          local keep = {}
          local max_pos = -1
          for i = 1, #dc do
            local np = dc[i].position - ds
            if np >= -0.0001 then
              keep[#keep + 1] = { uid = dc[i].unique_id, pos = np }
              if np > max_pos then max_pos = np end
            else
              F.move_on_belt(ent, li, dc[i].unique_id, nil)
            end
          end
          for i = 1, #keep do
            F.move_on_belt(ent, li, keep[i].uid, keep[i].pos)
          end
          local np = max_pos >= 0 and (max_pos + 0.25) or (1.0 - ds)
          while np < 0.999 do
            uid = uid + 1
            local ok = pcall(F.put_on_belt, ent, li, name, np, uid)
            if not ok then break end
            np = np + 0.25
          end
        end
      end
      return uid
    end""")(ent, vm.table_from(list(lane_idxs)), shift_256, item_name, uid_base))


def _p77_watch_upval(vm, name):
    return vm.eval("""function(target)
      local w = package.loaded["scripts.belt_sim_watch"]
      for _, fn in pairs(w) do
        if type(fn) == "function" then
          for i = 1, 80 do
            local nm, val = debug.getupvalue(fn, i)
            if not nm then break end
            if nm == target then return val end
          end
        end
      end
      return nil
    end""")(name)


def _p77_read_upval(vm, name):
    return vm.eval("""function(target)
      local r = package.loaded["scripts.belt_sim_read"]
      for _, fn in pairs(r) do
        if type(fn) == "function" then
          for i = 1, 80 do
            local nm, val = debug.getupvalue(fn, i)
            if not nm then break end
            if nm == target then return val end
          end
        end
      end
      return nil
    end""")(name)


# 6a. keep_sxp_hold must NOT keep rec[14] latched without active b.sxp, past SPLIT_PC_TICKS,
#     or after the input front shifted since _spf_hold.
vm_6a, h_6a = _p77_make_split_evid_vm("6a", detail_interval=4, split_quiet=False, pflow_mode="shadow")
ents_6a = _p77_spawn_evid_splitter(vm_6a, 120.5, 100.5)
in_l6a, in_r6a, sp6a, out_l6a, out_r6a = [ents_6a[i] for i in range(1, 6)]
sp6a_u = int(sp6a.unit_number)
uid_6a = 81000
for e in (in_l6a, in_r6a, out_l6a, out_r6a):
    uid_6a = _p77_fill_packed(vm_6a, e, (1, 2), "iron-plate", 0.0, uid_6a)
uid_6a = _p77_fill_packed(vm_6a, sp6a, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, uid_6a)
_p77_tick(vm_6a, 4, h_6a)
# Clear b.sxp on side 1 and run whole-gap flow past SPLIT_PC_TICKS (8 * 4 = 32 ticks):
# without active b.sxp, split_pack_flow must NOT keep rec[14] latched via _spf_hold.
vm_6a.eval("function(u) if storage.f3d.bs.sxp then storage.f3d.bs.sxp[u * 2 + 1] = nil end end")(sp6a_u)
uid_6a = _p77_adv_packed(vm_6a, sp6a, (2, 4, 6, 8), 64, "iron-plate", uid_6a)
for e in (in_l6a, in_r6a, out_l6a, out_r6a):
    uid_6a = _p77_adv_packed(vm_6a, e, (2,), 64, "iron-plate", uid_6a)
vm_6a.eval("""function(u)
  local b = storage.f3d.bs
  local rec = b.belts[u]
  local w = package.loaded["scripts.belt_sim_watch"]
  local wl
  for _, fn in pairs(w) do
    if type(fn) == "function" then
      for i = 1, 80 do
        local nm, val = debug.getupvalue(fn, i)
        if not nm then break end
        if nm == "watch_lane" then wl = val; break end
      end
    end
    if wl then break end
  end
  local bsm = package.loaded["scripts.belt_sim"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 80 do
        local nm, val = debug.getupvalue(fn, i)
        if not nm then break end
        if nm == "H" and type(val) == "table" and val.lines_of then H = val; break end
      end
    end
    if H then break end
  end
  local lines = H.lines_of(rec[1], u)
  if b.sxp then b.sxp[u * 2 + 1] = nil end
  b.lanes[u * 8 + 6][7] = 2
  b.lanes[u * 8 + 8][7] = 2
  b.lanes[u * 8 + 2][12] = nil
  b.lanes[u * 8 + 2][14] = true
  b.lanes[u * 8 + 2]._spf_hold = nil
  wl(b, rec[1], u, 2, lines, { sl = {}, pc = {}, pf = {}, sh = {}, sx = {}, ew = {}, sent = {} }, false, true, false)
end""")(sp6a_u)
st_6a_nosxp = _p77_to_py(vm_6a.eval("""function(u)
  local r = storage.f3d.bs.lanes[u * 8 + 2]
  return { hold = r[14] == true, spf = r._spf_hold or -1 }
end""")(sp6a_u))
check(not st_6a_nosxp["hold"] and st_6a_nosxp["spf"] == -1,
      f"77 6a1: split_pack_flow without active b.sxp must clear rec[14] and _spf_hold: {st_6a_nosxp}")

# Also test long-running whole-gap flow past SPLIT_PC_TICKS with b.sxp present:
# rec[14]/_spf_hold must expire once now - rec[5] >= SPLIT_PC_TICKS (24).
_p77_tick(vm_6a, 4, h_6a)
latched_past_pc = False
for step_i in range(10):
    uid_6a = _p77_adv_packed(vm_6a, sp6a, (2, 4, 6, 8), 64, "iron-plate", uid_6a)
    for e in (in_l6a, in_r6a, out_l6a, out_r6a):
        uid_6a = _p77_adv_packed(vm_6a, e, (2,), 64, "iron-plate", uid_6a)
    _p77_tick(vm_6a, 4, h_6a)
    st_i = _p77_to_py(vm_6a.eval("""function(u)
      local r = storage.f3d.bs.lanes[u * 8 + 2]
      return { age = game.tick - (r[5] or -1e9), hold = r[14] == true, spf = r._spf_hold or -1 }
    end""")(sp6a_u))
    if st_i["age"] >= 24 and st_i["hold"] and st_i["spf"] > 0:
        latched_past_pc = True
check(not latched_past_pc,
      "77 6a2: keep_sxp_hold must not keep rec[14]/_spf_hold latched past SPLIT_PC_TICKS since last full read")

# 6b. split_packed() must NOT blindly return true on pflow.quiet_side when a lane is unpacked/mixed/unknown kind.
vm_6b, h_6b = _p77_make_split_evid_vm("6b", detail_interval=6, split_quiet=False, pflow_mode="on")
ents_6b = _p77_spawn_evid_splitter(vm_6b, 120.5, 100.5)
sp6b = ents_6b[3]
sp6b_u = int(sp6b.unit_number)
uid_6b = _p77_fill_packed(vm_6b, sp6b, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, 82000)
_p77_tick(vm_6b, 18, h_6b)
res_6b = _p77_to_py(vm_6b.eval("""function(u)
  local b = storage.f3d.bs
  local rec = b.belts[u]
  local bsm = package.loaded["scripts.belt_sim"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 80 do
        local nm, val = debug.getupvalue(fn, i)
        if not nm then break end
        if nm == "H" and type(val) == "table" and val.lines_of then H = val; break end
      end
    end
    if H then break end
  end
  local lines = H.lines_of(rec[1], u)
  -- Force pflow steady skipped state on side 0 for current tick, then corrupt output lane 5 to mixed/unknown kind.
  b.pflow = b.pflow or {}
  b.pflow[u * 2 + 0] = { st = 1, skip_t = game.tick }
  local lo0 = b.lanes[u * 8 + 5]
  lo0[17] = false
  local qs = H.pflow.quiet_side(b, u, 0, game.tick)
  local sp_mixed = H.split_packed(b, u, lines, 0)
  -- Also test unpacked gap (p1=0, pn=128 with n=2 -> diff=128 != 64).
  lo0[17] = b.lanes[u * 8 + 1][17]
  lo0[1], lo0[2], lo0[3] = 2, 0, 128
  local sp_unpacked = H.split_packed(b, u, lines, 0)
  return { quiet_side = qs, sp_mixed = sp_mixed, sp_unpacked = sp_unpacked }
end""")(sp6b_u))
check(res_6b["quiet_side"] is True and res_6b["sp_mixed"] is False and res_6b["sp_unpacked"] is False,
      f"77 6b: split_packed must verify packed/uniform lanes instead of trusting pflow.quiet_side: {res_6b}")

# 6c. sxp_side() must NOT reuse stale rec[10] (is_step_id_skip when rec[5] < now, rec[12] < now)
#     nor stale st[7+h] (evid_blocked with urgent=true or stale st.check_t >= SPLIT_PC_TICKS).
vm_6c, h_6c = _p77_make_split_evid_vm("6c", detail_interval=6, split_quiet=False, pflow_mode="shadow")
ents_6c = _p77_spawn_evid_splitter(vm_6c, 120.5, 100.5)
sp6c = ents_6c[3]
sp6c_u = int(sp6c.unit_number)
uid_6c = _p77_fill_packed(vm_6c, sp6c, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, 83000)
_p77_tick(vm_6c, 6, h_6c)
# Advance game.tick by 6 so rec[5] < now and rec[12] < now, shift input 1's front UID silently.
res_6c = _p77_to_py(vm_6c.eval("""function(u)
  local b = storage.f3d.bs
  local rec = b.belts[u]
  local w = package.loaded["scripts.belt_sim_watch"]
  local bsm = package.loaded["scripts.belt_sim"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 80 do
        local nm, val = debug.getupvalue(fn, i)
        if not nm then break end
        if nm == "H" and type(val) == "table" and val.lines_of then H = val; break end
      end
    end
    if H then break end
  end
  local mark_skip
  local function find_up_w(fn, depth, seen)
    if type(fn) ~= "function" or seen[fn] or depth > 4 then return end
    seen[fn] = true
    for i = 1, 80 do
      local nm, val = debug.getupvalue(fn, i)
      if not nm then break end
      if nm == "mark_step_id_skip" and type(val) == "function" then mark_skip = val; return end
      if type(val) == "function" then find_up_w(val, depth + 1, seen) end
    end
  end
  find_up_w(H.watch_lane, 0, {})
  local lines = H.lines_of(rec[1], u)
  local now = game.tick
  local lr1 = b.lanes[u * 8 + 1]
  local old_uid = lr1[10]
  local new_uid = 83999
  -- Replace input 1 front item UID while keeping count/pos/total identical.
  local dc0 = lines[1].get_detailed_contents()
  local front0 = dc0[1]
  local front_pos = front0.position
  F.move_on_belt(rec[1], 1, front0.unique_id, nil)
  F.put_on_belt(rec[1], 1, "iron-plate", front_pos, new_uid)
  local actual_front = lines[1].get_detailed_contents()[1].unique_id
  local ex = H.splitter_meta_snap(b, rec[1], u, rec)
  local k = lr1[17]
  local st_k = lr1[18]
  -- (c1) Non-blocked is_step_id_skip reuse with rec[5] < now and rec[12] < now.
  lr1[5] = now - 6
  lr1[12] = now - 6
  lr1[7] = 2
  b.lanes[u * 8 + 5][7] = 0 -- outputs NOT blocked
  b.lanes[u * 8 + 7][7] = 0
  b.sxp = b.sxp or {}
  b.sxp[u * 2 + 0] = { old_uid, 0, now - 6, now - 6, now - 6, now - 6, 2, old_uid, -1, 2, ex = ex, kind = k, stack = st_k, check_t = now - 6 }
  if mark_skip then mark_skip(u, 1, now) end
  local p1 = { sx = {}, sent = {} }
  H.sxp_side(b, u, 0, lines, p1, false)
  local got_c1 = b.sxp[u * 2 + 0][8]
  -- (c2) evid_blocked with stale check_t >= SPLIT_PC_TICKS (now - 30) and rec[5] < now.
  lr1[5] = now - 30
  lr1[12] = now - 30
  lr1[7] = 4
  b.lanes[u * 8 + 5][7] = 4
  b.lanes[u * 8 + 7][7] = 4
  b.sxp[u * 2 + 0] = { old_uid, 0, now - 30, now - 30, now - 30, now - 30, 10, old_uid, -1, 10, stand = true, ex = ex, kind = k, stack = st_k, check_t = now - 30 }
  local p2 = { sx = {}, sent = {} }
  H.sxp_side(b, u, 0, lines, p2, false)
  local got_c2 = b.sxp[u * 2 + 0][8]
  -- (c3) evid_blocked with urgent=true (st[7]=2 < SXP_STILL) and rec[5] < now must still read front_moved.
  lr1[5] = now - 6
  lr1[12] = now - 6
  b.sxp[u * 2 + 0] = { old_uid, 0, now - 6, now - 6, now - 6, now - 6, 2, old_uid, -1, 2, ex = ex, kind = k, stack = st_k, check_t = now - 6 }
  local p3 = { sx = {}, sent = {} }
  H.sxp_side(b, u, 0, lines, p3, false)
  local got_c3 = b.sxp[u * 2 + 0][8]
  return { old_uid = old_uid, new_uid = actual_front, got_c1 = got_c1, got_c2 = got_c2, got_c3 = got_c3 }
end""")(sp6c_u))
check(res_6c["got_c1"] == res_6c["new_uid"],
      f"77 6c1: sxp_side must not reuse stale rec[10] on is_step_id_skip when rec[5] < now: {res_6c}")
check(res_6c["got_c2"] == res_6c["new_uid"],
      f"77 6c2: sxp_side must not reuse stale st[7+h] on evid_blocked past SPLIT_PC_TICKS: {res_6c}")
check(res_6c["got_c3"] == res_6c["new_uid"],
      f"77 6c3: sxp_side must not reuse stale st[7+h] on evid_blocked while urgent (not standing): {res_6c}")

# 6d. lane_wake_034 must NOT skip H.pflow.invalidate on WAKE_FLOW when spacing/wrap changed
#     or when downstream splitter pflow is ST_JAM / ST_PARTIAL (or splitq ST_EMPTY / ST_BLOCKED).
vm_6d, h_6d = _p77_make_split_evid_vm("6d", detail_interval=6, split_quiet=True, pflow_mode="on")
ents_6d = _p77_spawn_evid_splitter(vm_6d, 120.5, 100.5)
in_l6d, in_r6d, sp6d = ents_6d[1], ents_6d[2], ents_6d[3]
in_u6d, sp6d_u = int(in_l6d.unit_number), int(sp6d.unit_number)
_p77_tick(vm_6d, 6, h_6d)
res_6d = _p77_to_py(vm_6d.eval("""function(up_u, sp_u)
  local b = storage.f3d.bs
  local rmod = package.loaded["scripts.belt_sim_read"]
  local bsm = package.loaded["scripts.belt_sim"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 80 do
        local nm, val = debug.getupvalue(fn, i)
        if not nm then break end
        if nm == "H" and type(val) == "table" and val.wake_after then H = val; break end
      end
    end
    if H then break end
  end
  local cwc
  local function find_up(fn, depth, seen)
    if type(fn) ~= "function" or seen[fn] or depth > 4 then return end
    seen[fn] = true
    for i = 1, 80 do
      local nm, val = debug.getupvalue(fn, i)
      if not nm then break end
      if nm == "compute_wake_change" and type(val) == "function" then cwc = val; return end
      if type(val) == "function" then find_up(val, depth + 1, seen) end
    end
  end
  find_up(H.read_lane, 0, {})
  -- (d1) Non-uniform spacing shift (old_still=false, same count/total) and wrap jump (p1 > op1) must include WAKE_SPACE (8).
  local fl_nonunif = cwc(2, 16, 144, 2, false, 2, 0, 64, 2)
  local fl_wrap = cwc(2, 16, 80, 2, false, 2, 80, 144, 2)
  -- (d2) Pure WAKE_FLOW from upstream belt into downstream ST_JAM (1) splitter must invalidate pflow!
  b.pflow = b.pflow or {}
  b.pflow[sp_u * 2 + 0] = { st = 1, next_v = game.tick + 300 }
  H.wake_after(b, up_u, 2, nil, rmod.WAKE_FLOW, "watched")
  local jam_cleared = b.pflow[sp_u * 2 + 0] == nil
  -- (d3) Wave 7 live bisect proved skipping ST_FLOW (2) on upstream WAKE_FLOW regresses active bus splitters
  -- (no_lane_wake: dr 99.02% vs 98.67%, holes 8/180 vs 13/291, gvan 11 vs 29, splt 15 vs 21).
  -- ST_FLOW (2) must now invalidate on WAKE_FLOW; untracked splitters still increment wake_flow_filtered.
  b.pflow[sp_u * 2 + 0] = { st = 2, next_v = game.tick + 300 }
  H.wake_after(b, up_u, 2, nil, rmod.WAKE_FLOW, "watched")
  local flow_kept = b.pflow[sp_u * 2 + 0] ~= nil
  b.belts[sp_u].sq = nil
  local filt0 = bsm.counts.wake_flow_filtered or 0
  H.wake_after(b, up_u, 2, nil, rmod.WAKE_FLOW, "watched")
  local filt_inc = (bsm.counts.wake_flow_filtered or 0) - filt0
  -- (d4) Actor reason ("put") with WAKE_FLOW must invalidate ST_FLOW (2) downstream splitter.
  b.pflow[sp_u * 2 + 0] = { st = 2, next_v = game.tick + 300 }
  H.wake_after(b, up_u, 2, nil, rmod.WAKE_FLOW, "put")
  local put_cleared = b.pflow[sp_u * 2 + 0] == nil
  return { fl_nonunif = fl_nonunif, fl_wrap = fl_wrap, jam_cleared = jam_cleared,
           flow_kept = flow_kept, filt_inc = filt_inc, put_cleared = put_cleared }
end""")(in_u6d, sp6d_u))
check((res_6d["fl_nonunif"] & 8) != 0 and (res_6d["fl_wrap"] & 8) != 0,
      f"77 6d1: compute_wake_change must emit WAKE_SPACE on non-uniform spacing or wrap jump: {res_6d}")
check(res_6d["jam_cleared"] is True,
      f"77 6d2: wake_after must invalidate downstream ST_JAM pflow on upstream WAKE_FLOW: {res_6d}")
check(res_6d["flow_kept"] is False and res_6d["filt_inc"] >= 1,
      f"77 6d3: wake_after invalidates ST_FLOW pflow on upstream WAKE_FLOW and filters untracked splitters: {res_6d}")
check(res_6d["put_cleared"] is True,
      f"77 6d4: wake_after must invalidate downstream ST_FLOW pflow on actor WAKE_FLOW ('put'): {res_6d}")

# 6e. splitq must NOT be starved by unconfirmed pflow.side_claims when pflow has not locked steady yet.
vm_6e, h_6e = _p77_make_split_evid_vm("6e", detail_interval=6, split_quiet=True, pflow_mode="on")
ents_6e = _p77_spawn_evid_splitter(vm_6e, 120.5, 100.5)
sp6e = ents_6e[3]
sp6e_u = int(sp6e.unit_number)
_p77_fill_packed(vm_6e, sp6e, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, 84000)
_p77_tick(vm_6e, 6, h_6e)
res_6e = _p77_to_py(vm_6e.eval("""function(u)
  local b = storage.f3d.bs
  local rec = b.belts[u]
  local sq = package.loaded["scripts.belt_sim_splitq"]
  if b.pflow then b.pflow[u * 2 + 0] = nil end
  rec.sq = nil
  local teach_unconfirmed = sq.teaching(rec, 0, game.tick)
  b.pflow = b.pflow or {}
  b.pflow[u * 2 + 0] = { st = 2, next_v = game.tick + 60 }
  local teach_steady = sq.teaching(rec, 0, game.tick)
  return { teach_unconfirmed = teach_unconfirmed, teach_steady = teach_steady }
end""")(sp6e_u))
check(res_6e["teach_unconfirmed"] is True and res_6e["teach_steady"] is False,
      f"77 6e: splitq.teaching must not be suppressed before pflow confirms steady state: {res_6e}")


# ==============================================================================
# 7. Wave 5: split_pulse_audit (ch=433) & edge_heartbeat (ch=13) regressions
# ==============================================================================
def _p77_take_ef(vm, key_filter=None):
    recs = []
    raw_sent = vm.globals().F.take_sent()
    for item in raw_sent.values():
        d = sent_data(item)
        for m in protocol.split_datagram(d):
            if m.get("t") != "ef":
                continue
            arr = m.get("l") or []
            z = int(m.get("z", 0)) == 1
            v = [0, 0, 0, 0]
            for i in range(0, len(arr) - 3, 4):
                for j in range(4):
                    x = int(arr[i + j])
                    v[j] = (v[j] + x) if z else x
                if key_filter is None or v[0] == key_filter:
                    recs.append((v[0], v[1], v[2], v[3]))
    return recs


def _p77_run_pulse_case(label, audit_on):
    vm, hello = _p77_make_split_evid_vm(label, detail_interval=6, split_quiet=False, pflow_mode="off")
    vg = vm.globals()
    vF = vg.F
    ents = _p77_spawn_evid_splitter(vm, 120.5, 100.5)
    sp = ents[3]
    sp_u = int(sp.unit_number)
    key7 = sp_u * 8 + 7
    # Also spawn an interior straight belt far enough from the splitter to verify dc == 0 there.
    plain_b = vm.eval("""function()
      local b1 = F.spawn("transport-belt", 110.5, 108.5, { force = "player", direction = 4 })
      local b2 = F.spawn("transport-belt", 111.5, 108.5, { force = "player", direction = 4 })
      local b3 = F.spawn("transport-belt", 112.5, 108.5, { force = "player", direction = 4 })
      F.link_belts(b1, b2); F.link_belts(b2, b3)
      for idx, b in ipairs({ b1, b2, b3 }) do
        for li = 1, 2 do
          for p = 0, 3 do
            F.put_on_belt(b, li, "iron-plate", 0.125 + p * 0.25, 92000 + idx * 100 + li * 10 + p)
          end
        end
        F["raise"]("script_raised_built", { entity = b })
      end
      return b2
    end""")()
    plain_u = int(plain_b.unit_number)

    # Seed L7 with exact ch=433 shape: [(265, 0.0), (1618, 0.25)] (n=2, p1=0, pn=64, total=2).
    vm.eval("""function(sp)
      F.put_on_belt(sp, 7, "iron-plate", 0.0, 265)
      F.put_on_belt(sp, 7, "iron-plate", 0.25, 1618)
      F.put_on_belt(sp, 1, "iron-plate", 0.0, 2001)
      F.put_on_belt(sp, 1, "iron-plate", 0.25, 2002)
      F.put_on_belt(sp, 5, "iron-plate", 0.0, 2003)
      F.put_on_belt(sp, 5, "iron-plate", 0.25, 2004)
    end""")(sp)
    _p77_tick(vm, 12, hello)
    _p77_take_bs(vm)

    # Wake splitter side 0, then let one 6-tick poll clear b.wake[sp_u] so we enter the two_call path.
    vm.eval("""function(u)
      local b = storage.f3d.bs
      local rmod = package.loaded["scripts.belt_sim_read"]
      rmod.mark_wake_side(b, u, 0, "wake")
    end""")(sp_u)
    _p77_tick(vm, 6, hello)
    _p77_take_bs(vm)
    vm.execute("F_SPY_RESET()")
    c0 = _p77_snap_counts(vm)

    # Simulate 3-tick same-kind pulse inside one 6-tick poll interval:
    # [(265, 0.0), (1618, 0.25)] -> [(1618, 0.0), (7332, 0.25)].
    vm.eval("""function(sp)
      F.move_on_belt(sp, 7, 265, nil)
      F.move_on_belt(sp, 7, 1618, 0.0)
      F.put_on_belt(sp, 7, "iron-plate", 0.25, 7332)
    end""")(sp)
    vm.execute("F_SPY_RESET()")
    wake_before = bool(vm.eval("""function(u)
      local b = storage.f3d.bs
      return b.wake and b.wake[u] or false
    end""")(sp_u))
    sl7_seen = None
    for i in range(18):
        if i % 120 == 0:
            _p77_send(vm, hello)
        vF.tick()
        _, sl_tick = _p77_take_bs(vm)
        if key7 in sl_tick:
            sl7_seen = sl_tick[key7]
    c1 = _p77_snap_counts(vm)
    spy = _p77_to_py(vm.eval("F_SPY"))
    dc_u = _p77_dict(spy.get("dc_by_unit"))
    rec7 = _p77_to_py(vm.eval("""function(k)
      local r = storage.f3d.bs.lanes[k]
      if not r then return nil end
      return { n = r[1], p1 = r[2], pn = r[3], tot = r[4], fu = r[10], bu = r[11] }
    end""")(key7))
    return {
        "vm": vm,
        "hello": hello,
        "sp": sp,
        "sp_u": sp_u,
        "key7": key7,
        "plain_u": plain_u,
        "wake_before": wake_before,
        "sl7": sl7_seen,
        "rec7": rec7,
        "dc_plain": int(dc_u.get(str(plain_u), 0)),
        "dc_sp": int(dc_u.get(str(sp_u), 0)),
        "pulse_hits": int(c1.get("split_pulse_hits", 0)) - int(c0.get("split_pulse_hits", 0)),
        "pulse_audits": int(c1.get("split_pulse_audits", 0)) - int(c0.get("split_pulse_audits", 0)),
    }


def _p77_run_pulse_two_call_full_case():
    # Verify two_call_full boundary (c % full_every == 0) still catches a same-kind pulse on a recently-woken splitter output.
    vm, hello = _p77_make_split_evid_vm("7a-full", detail_interval=6, split_quiet=False, pflow_mode="off")
    ents = _p77_spawn_evid_splitter(vm, 120.5, 100.5)
    sp = ents[3]
    sp_u = int(sp.unit_number)
    key7 = sp_u * 8 + 7
    vm.eval("""function(sp)
      F.put_on_belt(sp, 7, "iron-plate", 0.0, 265)
      F.put_on_belt(sp, 7, "iron-plate", 0.25, 1618)
      F.put_on_belt(sp, 1, "iron-plate", 0.0, 2001)
      F.put_on_belt(sp, 5, "iron-plate", 0.0, 2003)
    end""")(sp)
    _p77_tick(vm, 12, hello)
    _p77_take_bs(vm)
    vm.eval("""function(u, k)
      local b = storage.f3d.bs
      local rmod = package.loaded["scripts.belt_sim_read"]
      rmod.mark_wake_side(b, u, 0, "wake")
      b.lanes[k][15] = 15
    end""")(sp_u, key7)
    _p77_tick(vm, 6, hello)
    _p77_take_bs(vm)
    vm.eval("""function(sp, u, k)
      local b = storage.f3d.bs
      local rmod = package.loaded["scripts.belt_sim_read"]
      rmod.mark_wake_side(b, u, 0, "wake")
      b.wake[u] = nil
      b.lanes[k][15] = 15
      F.move_on_belt(sp, 7, 265, nil)
      F.move_on_belt(sp, 7, 1618, 0.0)
      F.put_on_belt(sp, 7, "iron-plate", 0.25, 7332)
    end""")(sp, sp_u, key7)
    sl7_seen = None
    for i in range(18):
        if i % 120 == 0:
            _p77_send(vm, hello)
        vm.globals().F.tick()
        _, sl_tick = _p77_take_bs(vm)
        if key7 in sl_tick:
            sl7_seen = sl_tick[key7]
    return sl7_seen


res_7a_on = _p77_run_pulse_case("7a-on", None)
check(res_7a_on["wake_before"] is False,
      f"77 7a1 setup: b.wake cleared before pulse poll so two_call path runs: {res_7a_on['wake_before']}")
check(res_7a_on["sl7"] is not None
      and [(int(it[0]), int(it[2])) for it in res_7a_on["sl7"][1]] == [(1618, 0), (7332, 64)]
      and res_7a_on["rec7"]["fu"] == 1618 and res_7a_on["rec7"]["bu"] == 7332
      and res_7a_on["rec7"]["pn"] == 64
      and res_7a_on["pulse_hits"] >= 1
      and res_7a_on["pulse_audits"] >= 1,
      f"77 7a1: split_pulse_audit (default on) emits sl on 3-tick same-kind pulse with real pn=64: sl7={res_7a_on['sl7']} rec7={res_7a_on['rec7']} hits={res_7a_on['pulse_hits']} audits={res_7a_on['pulse_audits']}")
check(res_7a_on["dc_plain"] == 0,
      f"77 7a2: steady packed plain interior belt incurs 0 dc calls under split_pulse_audit: dc_plain={res_7a_on['dc_plain']}")

# Verify quiet splitter past wake window incurs 0 split_pulse_audit dc calls.
_p77_tick(res_7a_on["vm"], 48, res_7a_on["hello"])
_p77_take_bs(res_7a_on["vm"])
res_7a_on["vm"].execute("F_SPY_RESET()")
c_q0 = _p77_snap_counts(res_7a_on["vm"])
_p77_tick(res_7a_on["vm"], 12, res_7a_on["hello"])
c_q1 = _p77_snap_counts(res_7a_on["vm"])
spy_q = _p77_to_py(res_7a_on["vm"].eval("F_SPY"))
dc_q_pulse = int(_p77_dict(spy_q.get("dc_by_cause")).get("split_pulse", 0))
audit_q_delta = int(c_q1.get("split_pulse_audits", 0)) - int(c_q0.get("split_pulse_audits", 0))
check(audit_q_delta == 0 and dc_q_pulse == 0,
      f"77 7a3: quiet splitter past wake window incurs 0 split_pulse_audit dc calls: audits={audit_q_delta} dc_pulse={dc_q_pulse}")


sl7_full = _p77_run_pulse_two_call_full_case()
check(sl7_full is not None and [(int(it[0]), int(it[2])) for it in sl7_full[1]] == [(1618, 0), (7332, 64)],
      f"77 7a5: split_pulse_audit catches pulse on two_call_full boundary too: sl7={sl7_full}")


def _p77_run_edge_hb_case(label, hb_on, move_ticks=32):
    vm = _p77_make_vm()
    vg = vm.globals()
    vF = vg.F
    vF.add_freeplay()
    vF.on_init()
    _p77_apply_v2(vm)
    _p77_bs_cmd(vm, "edge_flow on")
    _p77_bs_cmd(vm, "edge_flow_open 1")
    _p77_bs_cmd(vm, "edge_flow_flush_even on")
    vg.package.loaded["scripts.belt_sim_options"].read_options()
    vg.settings["global"]["f3d-detail-interval"] = vm.table_from({"value": 6})
    vg.settings["global"]["f3d-detail-radius"] = vm.table_from({"value": 64})
    hello = {"t": "hello", "v": 1, "sid": f"p77ef-{label}", "w": 1, "z": 1, "bl": 1, "bs": 1,
             "ss": 1, "sp": 1, "ef": 1, "ho": 1, "hp": 1, "ie": 2}
    _p77_send(vm, hello)
    _p77_send(vm, {"t": "focus", "x": 120 * 256, "y": 100 * 256, "r": 64})
    _p77_send(vm, {"t": "bfar", "r": 0, "n": 64, "m": 0})
    _p77_tick(vm, 5, hello)

    # e0 sits inside radius 64 (dx=63.5) feeding e1 outside radius 64 (dx=64.5) => END_SINK (lane_out=true).
    setup = vm.eval("""function()
      local e0 = F.spawn("transport-belt", 183.5, 100.5, { force = "player", direction = 4 })
      local e1 = F.spawn("transport-belt", 184.5, 100.5, { force = "player", direction = 4 })
      F.link_belts(e0, e1)
      for p = 0, 3 do
        F.put_on_belt(e0, 1, "iron-plate", 0.125 + p * 0.25, 70001 + p)
      end
      F["raise"]("script_raised_built", { entity = e0 })
      return e0
    end""")()
    e0_u = int(setup.unit_number)
    key = e0_u * 8 + 1

    # Warm up so edge_flow registers and samples e0 lane 1 continuously.
    _p77_tick(vm, 12, hello)
    _p77_take_ef(vm)
    c0 = _p77_snap_counts(vm)
    next_uid = [71000]
    t_start = int(vg.game.tick) + 1
    step_fn = vm.eval("""function(ent, next_uid)
      local l = ent.get_transport_line(1)
      local dc = l.get_detailed_contents()
      local a0 = math.floor(dc[1].position * 256 + 0.5)
      local b0 = (#dc >= 2) and math.floor(dc[2].position * 256 + 0.5) or -1
      local arr = {}
      local max_pos = -1
      for i = 1, #dc do
        local np = dc[i].position - (8.0 / 256.0)
        if np >= 0.0 then
          arr[#arr + 1] = { uid = dc[i].unique_id, pos = np }
          if np > max_pos then max_pos = np end
        end
        F.move_on_belt(ent, 1, dc[i].unique_id, nil)
      end
      if #arr < 4 then
        next_uid = next_uid + 1
        arr[#arr + 1] = { uid = next_uid, pos = math.min(0.99, max_pos + 0.25) }
      end
      table.sort(arr, function(x, y) return x.pos < y.pos end)
      for i = 1, #arr do
        F.put_on_belt(ent, 1, "iron-plate", arr[i].pos, arr[i].uid)
      end
      local p1 = math.floor(arr[1].pos * 256 + 0.5)
      local d = (p1 > a0) and (a0 + 1 + math.max(0, b0 - p1)) or (a0 - p1)
      return d, next_uid
    end""")

    expected_dist = 0
    events = []  # (emit_tick, start, dist, ticks)
    for step in range(move_ticks):
        d_step, nu = step_fn(setup, next_uid[0])
        next_uid[0] = int(nu)
        expected_dist += int(d_step)
        vF.tick()
        tk = int(vg.game.tick)
        for _k, s, dist, ticks in _p77_take_ef(vm, key):
            events.append((tk, s, dist, ticks))
    # Stand still on tick move_ticks + 1 and flush.
    for _ in range(3):
        vF.tick()
        tk = int(vg.game.tick)
        for _k, s, dist, ticks in _p77_take_ef(vm, key):
            events.append((tk, s, dist, ticks))
    c1 = _p77_snap_counts(vm)
    return {
        "t_start": t_start,
        "expected_dist": expected_dist,
        "events": events,
        "ef_hb": int(c1.get("ef_hb", 0)) - int(c0.get("ef_hb", 0)),
        "ef_flows": int(c1.get("ef_flows", 0)) - int(c0.get("ef_flows", 0)),
    }


res_7b_on = _p77_run_edge_hb_case("7b-on", None, move_ticks=32)
closed_7b = [(s, d, t) for (_tk, s, d, t) in res_7b_on["events"] if d >= 0]
interim_7b = [(tk, s, d, t) for (tk, s, d, t) in res_7b_on["events"] if d >= 0 and tk < res_7b_on["t_start"] + 32]
emit_ticks_7b = [tk for (tk, _s, _d, _t) in res_7b_on["events"]]
max_gap_7b = max((emit_ticks_7b[i] - emit_ticks_7b[i - 1] for i in range(1, len(emit_ticks_7b))), default=999)
contig_7b = len(closed_7b) >= 3 and all(closed_7b[i][0] == closed_7b[i - 1][0] + closed_7b[i - 1][2] for i in range(1, len(closed_7b)))
check(len(interim_7b) >= 2 and res_7b_on["ef_hb"] >= 2
      and sum(t for (_s, _d, t) in closed_7b) == 32
      and sum(d for (_s, d, _t) in closed_7b) == res_7b_on["expected_dist"]
      and contig_7b and max_gap_7b <= 13,
      f"77 7b1: edge_heartbeat (default on) emits contiguous 12t ef segments during 32t unbroken flow: interim={interim_7b} closed={closed_7b} exp_d={res_7b_on['expected_dist']} max_gap={max_gap_7b} hb={res_7b_on['ef_hb']}")


res_7b_60 = _p77_run_edge_hb_case("7b-60", True, move_ticks=60)
hb_60 = [(s, d, t) for (_tk, s, d, t) in res_7b_60["events"] if d >= 0]
handbacks_60 = [(s, d, t) for (_tk, s, d, t) in res_7b_60["events"] if d == -2]
check(res_7b_60["ef_hb"] == 4 and len(hb_60) == 4 and all(t == 12 for (_s, _d, t) in hb_60)
      and len(handbacks_60) == 1 and handbacks_60[0][2] == 12 and res_7b_60["ef_flows"] >= 1,
      f"77 7b3: edge_heartbeat preserves LONG=60 handback after 4x12t heartbeats: hb={hb_60} handbacks={handbacks_60} flows={res_7b_60['ef_flows']}")


# ==============================================================================
# 8. Wave 7: lane_wake_034 & split_evid_034 active bus splitter regressions
# ==============================================================================
# 8a. lane_wake_034:
#   - 8a1: stopped packed lane wrapping across a 64-unit gap (old_still=true, p1>op1) emits WAKE_SPACE (8).
#   - 8a2: pure WAKE_FLOW into pflow ST_FLOW (2) or splitq ST_PACKED_FLOW (3)/ST_PRIO_SAT (4)/ST_TRICKLE (5)
#          wakes/invalidates the downstream splitter and sets sp_wake (while untracked splitters stay filtered).
#   - 8a3: wake_next_side propagates across a balancing 2x1 splitter's opposite output half (side 0 -> per[6]).
#   - 8a4: read_lane with identical (n,p1,pn,total) but changed checked_items UIDs resets rec[7]=0 under lane_wake_034.
vm_8a, h_8a = _p77_make_split_evid_vm("8a", detail_interval=6, split_quiet=True, pflow_mode="on")
ents_8a = _p77_spawn_evid_splitter(vm_8a, 120.5, 100.5)
in_l8a, sp8a, out_r8a = ents_8a[1], ents_8a[3], ents_8a[5]
sp8a_2 = vm_8a.eval("""function(x, y)
  local sp2 = F.spawn("splitter", x, y, { force = "player", direction = 4, lines = 8 })
  F["raise"]("script_raised_built", { entity = sp2 })
  return sp2
end""")(122.5, 101.0)
in_u8a, sp8a_u, sp8a2_u = int(in_l8a.unit_number), int(sp8a.unit_number), int(sp8a_2.unit_number)
_p77_fill_packed(vm_8a, sp8a, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, 86000)
_p77_tick(vm_8a, 6, h_8a)
res_8a = _p77_to_py(vm_8a.eval("""function(up_u, sp_u, sp2_u)
  local b = storage.f3d.bs
  local rmod = package.loaded["scripts.belt_sim_read"]
  local bsm = package.loaded["scripts.belt_sim"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 80 do
        local nm, val = debug.getupvalue(fn, i)
        if not nm then break end
        if nm == "H" and type(val) == "table" and val.wake_after then H = val; break end
      end
    end
    if H then break end
  end
  local function find_up(root, target, depth, seen)
    if type(root) ~= "function" or seen[root] or depth > 4 then return nil end
    seen[root] = true
    for i = 1, 80 do
      local nm, val = debug.getupvalue(root, i)
      if not nm then break end
      if nm == target and type(val) == "function" then return val end
      if type(val) == "function" then
        local got = find_up(val, target, depth + 1, seen)
        if got then return got end
      end
    end
    return nil
  end
  local cwc = find_up(H.read_lane, "compute_wake_change", 0, {})
  local wns = find_up(H.wake_after, "wake_next_side", 0, {})
  -- (8a1) Stopped packed lane advancing across a 64-unit wrap: op1=16,opn=208 -> p1=48,pn=240 (old_still=true).
  local fl_still_wrap = cwc(4, 16, 208, 4, true, 4, 48, 240, 4)
  -- (8a2) Upstream WAKE_FLOW ("watched") into pflow ST_FLOW (2) and splitq ST_PACKED_FLOW (3)/ST_PRIO_SAT (4)/ST_TRICKLE (5).
  local sp_rec = b.belts[sp_u]
  b.pflow = b.pflow or {}
  b.sp_wake = b.sp_wake or {}
  b.pflow[sp_u * 2 + 0] = { st = 2, next_v = game.tick + 300 }
  b.sp_wake[sp_u] = nil
  H.wake_after(b, up_u, 2, nil, rmod.WAKE_FLOW, "watched")
  local st_flow_cleared = b.pflow[sp_u * 2 + 0] == nil
  local st_flow_sp_wake = b.sp_wake[sp_u] == game.tick
  local sq_cleared = {}
  for _, sq_st in ipairs({ 3, 4, 5 }) do
    sp_rec.sq = { { st = sq_st, q = true, v = game.tick + 300 } }
    b.sp_wake[sp_u] = nil
    H.wake_after(b, up_u, 2, nil, rmod.WAKE_FLOW, "watched")
    local s1 = sp_rec.sq[1]
    sq_cleared[#sq_cleared + 1] = (s1 == nil or s1.st ~= sq_st) and (b.sp_wake[sp_u] == game.tick)
  end
  sp_rec.sq = nil
  b.pflow[sp_u * 2 + 0] = nil
  local filt0 = bsm.counts.wake_flow_filtered or 0
  H.wake_after(b, up_u, 2, nil, rmod.WAKE_FLOW, "watched")
  local untracked_filt = (bsm.counts.wake_flow_filtered or 0) - filt0
  -- (8a3) Balancing 2x1 splitter woken on side 0 still reaches downstream splitter connected to side 1 output (per[6]).
  local sp2_rec = b.belts[sp2_u]
  sp_rec[15] = { 0, 0, 0, 0, 999991, sp2_u, 999992, 0 }
  local ns, feeds = wns(sp_rec, sp2_rec, 0, sp2_u)
  -- (8a4) read_lane with identical (n,p1,pn,total) and changed front UID in checked_items resets rec[7]=0 under lane_wake_034.
  local lines = H.lines_of(sp_rec[1], sp_u)
  local lr1 = b.lanes[sp_u * 8 + 1]
  local dc = lines[1].get_detailed_contents()
  local old_fu = lr1[10] or dc[1].unique_id
  lr1[10] = old_fu
  lr1[11] = lr1[11] or dc[#dc].unique_id
  local fake_items = {}
  for i = 1, #dc do
    fake_items[i] = { unique_id = dc[i].unique_id, position = dc[i].position, stack = dc[i].stack }
  end
  fake_items[1].unique_id = old_fu + 777
  lr1[5] = game.tick - 6
  lr1[7] = 5
  lr1[14] = nil
  b.sp_wake[sp_u] = nil
  local pay = { sl = {}, pc = {}, pf = {}, sh = {}, sx = {}, ew = {}, sent = {}, sent_sl = {}, msent = {}, lm = {} }
  H.read_lane(b, sp_rec[1], sp_u, 1, lines, false, pay, lr1[1], lr1[2], lr1[3], lr1[4], "watched", fake_items)
  local id_chg_reset = (lr1[7] == 0) and (b.sp_wake[sp_u] == game.tick)
  return {
    fl_still_wrap = fl_still_wrap,
    st_flow_cleared = st_flow_cleared,
    st_flow_sp_wake = st_flow_sp_wake,
    sq_cleared = sq_cleared,
    untracked_filt = untracked_filt,
    cross_feeds = feeds == true,
    cross_side = ns,
    id_chg_reset = id_chg_reset,
    lr1_r7 = lr1[7],
  }
end""")(in_u8a, sp8a_u, sp8a2_u))
check((res_8a["fl_still_wrap"] & 8) != 0,
      f"77 8a1: compute_wake_change must emit WAKE_SPACE when stopped packed lane wraps across a gap: {res_8a}")
check(res_8a["st_flow_cleared"] is True and res_8a["st_flow_sp_wake"] is True,
      f"77 8a2a: wake_after must invalidate downstream ST_FLOW pflow and set sp_wake on upstream WAKE_FLOW: {res_8a}")
check(res_8a["sq_cleared"] == [True, True, True],
      f"77 8a2b: wake_after must wake splitq ST_PACKED_FLOW/ST_PRIO_SAT/ST_TRICKLE on upstream WAKE_FLOW: {res_8a}")
check(res_8a["untracked_filt"] >= 1,
      f"77 8a2c: wake_after still filters untracked splitters on WAKE_FLOW: {res_8a}")
check(res_8a["cross_feeds"] is True,
      f"77 8a3: wake_next_side must propagate across a 2x1 splitter's opposite output half: {res_8a}")
check(res_8a["id_chg_reset"] is True,
      f"77 8a4: read_lane with changed checked_items UIDs must reset rec[7]=0 and mark sp_wake under lane_wake_034: {res_8a}")

# 8b. split_evid_034:
#   - 8b1: sxp_blocked_skip must NOT skip front_moved on turbo/fast splitters where dt * v >= GAP (64).
#   - 8b2: keep_sxp_hold must NOT keep rec[14]/_spf_hold latched on turbo/fast splitters where (now - rec[5]) * v >= GAP (64).
#   - 8b3: spf_hold_valid must NOT hold side 0 on a 2x1 splitter when opposite side 1 outputs moved (sig_changed).
#   - 8b4: sxp_blocked_skip still reuses on provably unaliased yellow splitter (v=8, dt=6 -> 48 < 64) when outputs checked now.
vm_8b, h_8b = _p77_make_split_evid_vm("8b", detail_interval=6, split_quiet=False, pflow_mode="shadow")
ents_8b = _p77_spawn_evid_splitter(vm_8b, 120.5, 100.5)
sp8b = ents_8b[3]
sp8b_u = int(sp8b.unit_number)
_p77_fill_packed(vm_8b, sp8b, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, 87000)
_p77_tick(vm_8b, 12, h_8b)
res_8b = _p77_to_py(vm_8b.eval("""function(u)
  local b = storage.f3d.bs
  local rec = b.belts[u]
  local bsm = package.loaded["scripts.belt_sim"]
  local H
  for _, fn in pairs(bsm) do
    if type(fn) == "function" then
      for i = 1, 80 do
        local nm, val = debug.getupvalue(fn, i)
        if not nm then break end
        if nm == "H" and type(val) == "table" and val.sxp_side then H = val; break end
      end
    end
    if H then break end
  end
  local function find_up(root, target, depth, seen)
    if type(root) ~= "function" or seen[root] or depth > 4 then return nil end
    seen[root] = true
    for i = 1, 80 do
      local nm, val = debug.getupvalue(root, i)
      if not nm then break end
      if nm == target and type(val) == "function" then return val end
      if type(val) == "function" then
        local got = find_up(val, target, depth + 1, seen)
        if got then return got end
      end
    end
    return nil
  end
  local spf_valid = find_up(H.watch_lane, "spf_hold_valid", 0, {})
  local base_lines = H.lines_of(rec[1], u)
  local function lines_with_v(v)
    local t = { input = base_lines.input, v = v, len = base_lines.len }
    for i = 1, 8 do t[i] = base_lines[i] end
    return t
  end
  local now = game.tick
  local lr1 = b.lanes[u * 8 + 1]
  local old_uid = lr1[10]
  local new_uid = 87999
  local dc0 = base_lines[1].get_detailed_contents()
  local p0 = dc0[1].position
  F.move_on_belt(rec[1], 1, dc0[1].unique_id, nil)
  F.put_on_belt(rec[1], 1, "iron-plate", p0, new_uid)
  local actual_front = base_lines[1].get_detailed_contents()[1].unique_id
  local ex = H.splitter_meta_snap(b, rec[1], u, rec)
  local k, st_k = lr1[17], lr1[18]
  lr1[5] = now - 6
  lr1[12] = now - 6
  lr1[7] = 4
  b.lanes[u * 8 + 5][6] = now
  b.lanes[u * 8 + 5][7] = 4
  b.lanes[u * 8 + 7][6] = now
  b.lanes[u * 8 + 7][7] = 4
  b.lanes[u * 8 + 6][10] = 87501
  b.lanes[u * 8 + 8][10] = 87502
  b.sxp = b.sxp or {}
  -- (8b1) Turbo splitter (v=32, dt=6 -> 192 >= 64): sxp_blocked_skip MUST NOT suppress front_moved.
  b.sxp[u * 2 + 0] = { old_uid, 0, now - 6, now - 6, now - 6, now - 6, 10, old_uid, -1, 10, stand = true, ex = ex, kind = k, stack = st_k, check_t = now - 6 }
  local bsk0 = bsm.counts.sxp_blocked_skip or 0
  H.sxp_side(b, u, 0, lines_with_v(32), { sx = {}, sent = {} }, false)
  local got_turbo = b.sxp[u * 2 + 0][8]
  local bsk_turbo = (bsm.counts.sxp_blocked_skip or 0) - bsk0
  -- (8b2) Fast splitter (v=16, dt=6 -> 96 >= 64): spf_hold_valid MUST return false.
  b.wake[u] = nil
  rec[19] = nil
  local spf_fast = spf_valid(b, rec, u, lines_with_v(16), 0, lr1, now, true)
  local spf_turbo = spf_valid(b, rec, u, lines_with_v(32), 0, lr1, now, true)
  -- (8b3) Yellow splitter (v=8, dt=4 -> 32 < 64) with opposite side 1 output sig_changed: spf_hold_valid MUST return false.
  lr1[5] = now - 4
  local sig_b = find_up(H.watch_lane, "sig_changed", 0, {})
  local note_s = H.note_sig or find_up(H.watch_lane, "note_sig", 0, {})
  if not note_s then
    for _, fn in pairs(package.loaded["scripts.belt_sim_watch"]) do
      if type(fn) == "function" then
        for i = 1, 80 do
          local nm, val = debug.getupvalue(fn, i)
          if not nm then break end
          if nm == "note_sig" and type(val) == "function" then note_s = val; break end
        end
      end
      if note_s then break end
    end
  end
  if note_s then
    for li = 5, 8 do
      note_s(b.lanes[u * 8 + li], li)
    end
  end
  local spf_yellow_still = spf_valid(b, rec, u, lines_with_v(8), 0, lr1, now, true)
  local lo6 = b.lanes[u * 8 + 6]
  local saved_p1 = lo6[2]
  lo6[2] = (saved_p1 or 0) + 16
  local opp_changed = sig_b(lo6, 6)
  local spf_yellow_opp_moved = spf_valid(b, rec, u, lines_with_v(8), 0, lr1, now, true)
  lo6[2] = saved_p1
  -- (8b4) Yellow splitter (v=8, dt=6 -> 48 < 64) with outputs checked this tick: sxp_blocked_skip still reuses.
  lr1[5] = now - 6
  lr1[12] = now - 6
  b.sxp[u * 2 + 0] = { old_uid, 0, now - 6, now - 6, now - 6, now - 6, 10, old_uid, -1, 10, stand = true, ex = ex, kind = k, stack = st_k, check_t = now - 6 }
  local bsk1 = bsm.counts.sxp_blocked_skip or 0
  H.sxp_side(b, u, 0, lines_with_v(8), { sx = {}, sent = {} }, false)
  local bsk_yellow = (bsm.counts.sxp_blocked_skip or 0) - bsk1
  return {
    actual_front = actual_front,
    got_turbo = got_turbo,
    bsk_turbo = bsk_turbo,
    spf_fast = spf_fast,
    spf_turbo = spf_turbo,
    spf_yellow_still = spf_yellow_still,
    opp_changed = opp_changed,
    spf_yellow_opp_moved = spf_yellow_opp_moved,
    bsk_yellow = bsk_yellow,
  }
end""")(sp8b_u))
check(res_8b["got_turbo"] == res_8b["actual_front"] and res_8b["bsk_turbo"] == 0,
      f"77 8b1: sxp_blocked_skip must not suppress front_moved on turbo splitter when dt*v>=GAP: {res_8b}")
check(res_8b["spf_fast"] is False and res_8b["spf_turbo"] is False,
      f"77 8b2: spf_hold_valid must return false on fast/turbo splitter when (now-rec[5])*v>=GAP: {res_8b}")
check(res_8b["spf_yellow_still"] is True and res_8b["opp_changed"] is True and res_8b["spf_yellow_opp_moved"] is False,
      f"77 8b3: spf_hold_valid must return false when opposite splitter output moved: {res_8b}")
check(res_8b["bsk_yellow"] >= 1,
      f"77 8b4: sxp_blocked_skip still reuses on provably unaliased yellow splitter (v=8,dt=6): {res_8b}")
