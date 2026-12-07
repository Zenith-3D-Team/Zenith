"""Canonical scene definitions for the belt-v2 truth corpus (Task G2).

Each scene is built via ``tools/belt_live/mod/belt-det`` helpers on a clean lab-tile
surface. Scenes cover 600-1,200 ticks across Factorio 2.1's four belt tiers
(yellow, fast, express, turbo) excluding G1's two-tier and loop scenes.
"""
from __future__ import annotations

from dataclasses import dataclass

TIERS: dict[str, dict[str, object]] = {
    "yellow": {
        "belt": "transport-belt",
        "ug": "underground-belt",
        "splitter": "splitter",
        "loader": "loader",
        "max_ug": 5,
        "speed": 8,
    },
    "fast": {
        "belt": "fast-transport-belt",
        "ug": "fast-underground-belt",
        "splitter": "fast-splitter",
        "loader": "fast-loader",
        "max_ug": 7,
        "speed": 16,
    },
    "express": {
        "belt": "express-transport-belt",
        "ug": "express-underground-belt",
        "splitter": "express-splitter",
        "loader": "express-loader",
        "max_ug": 9,
        "speed": 24,
    },
    "turbo": {
        "belt": "turbo-transport-belt",
        "ug": "turbo-underground-belt",
        "splitter": "turbo-splitter",
        "loader": "turbo-loader",
        "max_ug": 11,
        "speed": 32,
    },
}


@dataclass(frozen=True)
class SceneSpec:
    name: str
    category: str
    tier: str
    ticks: int
    warm: int
    description: str
    lua: str


def _loader_io_helpers(t: dict[str, object]) -> str:
    ldr = t["loader"]
    return f"""
    local function put_src(x, y, item)
      local c = put("infinity-chest", x - 2, y, "e")
      c.infinity_container_filters = {{{{index = 1, name = item or "iron-plate", count = 100, mode = "exactly"}}}}
      local l = put("{ldr}", x, y + 0.5, "e", {{centre = true, type = "output"}})
      l.update_connections()
      return l, c
    end
    local function put_sink_chest(x, y, cname, bar_slots)
      local l = put("{ldr}", x + 1, y + 0.5, "e", {{centre = true, type = "input"}})
      l.update_connections()
      local c = put("steel-chest", x + 2, y, "e", {{name = cname}})
      c.get_inventory(defines.inventory.chest).set_bar((bar_slots or 1) + 1)
      return l, c
    end
    local function put_sink_void(x, y)
      local l = put("{ldr}", x + 1, y + 0.5, "e", {{centre = true, type = "input"}})
      l.update_connections()
      local c = put("infinity-chest", x + 2, y, "e")
      c.remove_unfiltered_items = true
      return l, c
    end
    local function add_power(x0, y0, x1, y1)
      local eei = put("electric-energy-interface", x0 - 4, y0, "e")
      eei.power_production = 1e9
      eei.electric_buffer_size = 1e9
      for sx = x0, x1, 10 do
        for sy = y0, y1, 10 do
          put("substation", sx, sy, "e")
        end
      end
    end
    V.events = V.events or {{}}
    function log_ev(ev)
      ev.tick = game.tick
      V.events[#V.events + 1] = ev
    end
    """


def _straight_packed_lua(tier: str) -> str:
    t = TIERS[tier]
    belt = t["belt"]
    return _loader_io_helpers(t) + f"""
    put_src(0, 0, "iron-plate")
    run(1, 0, 12, "e", "{belt}", "line")
    put_sink_chest(13, 0, "box", 1)
    E.box.get_inventory(defines.inventory.chest).insert({{name = "iron-plate", count = 100}})
    V.open = 0
    V.t_rec = nil
    every(1, [[
      if not V.t_rec and D.rec then V.t_rec = game.tick end
      if V.t_rec then
        local dt = game.tick - V.t_rec
        if dt == 120 or dt == 600 then
          V.open = 1
          log_ev({{kind = "sink_toggle", open = true}})
        elseif dt == 360 then
          V.open = 0
          local inv = E.box.get_inventory(defines.inventory.chest)
          inv.clear()
          inv.insert({{name = "iron-plate", count = 100}})
          log_ev({{kind = "sink_toggle", open = false}})
        end
      end
      if V.open == 1 then
        E.box.get_inventory(defines.inventory.chest).clear()
      end
    ]])
    """


def _stopgo_loader_lua(tier: str, period: int) -> str:
    t = TIERS[tier]
    belt = t["belt"]
    return _loader_io_helpers(t) + f"""
    put_src(0, 0, "iron-plate")
    run(1, 0, 10, "e", "{belt}", "line")
    put_sink_chest(11, 0, "box", 1)
    E.box.get_inventory(defines.inventory.chest).insert({{name = "iron-plate", count = 100}})
    V.t_rec = nil
    every(1, [[
      if not V.t_rec and D.rec then V.t_rec = game.tick end
      if V.t_rec then
        local dt = game.tick - V.t_rec
        if dt % {period} == 0 then
          local inv = E.box.get_inventory(defines.inventory.chest)
          inv.remove({{name = "iron-plate", count = 2}})
          log_ev({{kind = "chest_drain", count = 2}})
        end
      end
    ]])
    """


def _stopgo_inserter_lua() -> str:
    t = TIERS["yellow"]
    return _loader_io_helpers(t) + """
    add_power(-2, -3, 14, 3)
    put_src(0, 0, "iron-plate")
    run(1, 0, 10, "e", "transport-belt", "line")
    local ins = put("fast-inserter", 11, 0, "w", {name = "taker"})
    local void = put("infinity-chest", 12, 0, "e")
    void.remove_unfiltered_items = true
    V.prev_held = 0
    every(1, [[
      if D.rec then
        local h = E.taker.held_stack
        local cnt = h.valid_for_read and h.count or 0
        if cnt ~= V.prev_held then
          log_ev({kind = cnt > V.prev_held and "inserter_take" or "inserter_drop", unit = E.taker.unit_number, count = cnt})
          V.prev_held = cnt
        end
      end
    ]])
    """


def _curves_lua(tier: str) -> str:
    t = TIERS[tier]
    belt = t["belt"]
    return _loader_io_helpers(t) + f"""
    run(1, 0, 3, "e", "{belt}", "head")
    run(4, 0, 3, "n", "{belt}")
    run(4, -3, 3, "e", "{belt}")
    run(7, -3, 3, "s", "{belt}")
    run(7, 0, 3, "e", "{belt}")
    put_sink_chest(10, 0, "box", 1)
    V.open = 1
    V.t_rec = nil
    every(1, [[
      if not V.t_rec and D.rec then V.t_rec = game.tick end
      local dt = V.t_rec and (game.tick - V.t_rec) or -1
      local dense = (dt >= 300)
      for l = 1, 2 do
        if dense or rnd("c" .. l, 100) < 28 then
          feed(E.head, l, l == 1 and "iron-plate" or "copper-plate")
        end
      end
      if dt == 360 then
        V.open = 0
        local inv = E.box.get_inventory(defines.inventory.chest)
        inv.clear()
        inv.insert({{name = "iron-plate", count = 100}})
        log_ev({{kind = "sink_toggle", open = false}})
      elseif dt == 600 then
        V.open = 1
        log_ev({{kind = "sink_toggle", open = true}})
      end
      if V.open == 1 then
        E.box.get_inventory(defines.inventory.chest).clear()
      end
    ]])
    """


def _undergrounds_lua(tier: str) -> str:
    t = TIERS[tier]
    belt, ug, max_ug = t["belt"], t["ug"], int(t["max_ug"])
    return _loader_io_helpers(t) + f"""
    run(1, 0, 2, "e", "{belt}", "head")
    local x = 3
    for d = 1, {max_ug} do
      put("{ug}", x, 0, "e", {{type = "input"}})
      put("{ug}", x + d, 0, "e", {{type = "output"}})
      x = x + d + 1
      put("{belt}", x, 0, "e")
      x = x + 1
    end
    put("{belt}", x, 0, "e")
    x = x + 1
    put_sink_chest(x, 0, "box", 1)
    V.open = 1
    V.t_rec = nil
    every(1, [[
      if not V.t_rec and D.rec then V.t_rec = game.tick end
      local dt = V.t_rec and (game.tick - V.t_rec) or -1
      local dense = (dt >= 250)
      for l = 1, 2 do
        if dense or rnd("u" .. l, 100) < 30 then
          feed(E.head, l, l == 1 and "iron-plate" or "copper-plate")
        end
      end
      if dt == 450 then
        V.open = 0
        local inv = E.box.get_inventory(defines.inventory.chest)
        inv.clear()
        inv.insert({{name = "iron-plate", count = 100}})
        log_ev({{kind = "sink_toggle", open = false}})
      elseif dt == 720 then
        V.open = 1
        log_ev({{kind = "sink_toggle", open = true}})
      end
      if V.open == 1 then
        E.box.get_inventory(defines.inventory.chest).clear()
      end
    ]])
    """


def _curve_ug_mix_lua(tier: str) -> str:
    t = TIERS[tier]
    belt, ug, max_ug = t["belt"], t["ug"], int(t["max_ug"])
    return _loader_io_helpers(t) + f"""
    run(1, 0, 2, "e", "{belt}", "head")
    run(3, 0, 2, "n", "{belt}")
    put("{ug}", 3, -2, "n", {{type = "input"}})
    put("{ug}", 3, -5, "n", {{type = "output"}})
    put("{belt}", 3, -6, "n")
    run(3, -7, 2, "e", "{belt}")
    put("{ug}", 5, -7, "e", {{type = "input"}})
    put("{ug}", {5 + max_ug}, -7, "e", {{type = "output"}})
    run({6 + max_ug}, -7, 2, "e", "{belt}")
    put_sink_chest({8 + max_ug}, -7, "box", 1)
    V.open = 1
    V.t_rec = nil
    every(1, [[
      if not V.t_rec and D.rec then V.t_rec = game.tick end
      local dt = V.t_rec and (game.tick - V.t_rec) or -1
      local dense = (dt >= 240)
      for l = 1, 2 do
        if dense or rnd("m" .. l, 100) < 30 then
          feed(E.head, l, l == 1 and "iron-plate" or "copper-plate")
        end
      end
      if dt == 380 then
        V.open = 0
        local inv = E.box.get_inventory(defines.inventory.chest)
        inv.clear()
        inv.insert({{name = "iron-plate", count = 100}})
        log_ev({{kind = "sink_toggle", open = false}})
      elseif dt == 620 then
        V.open = 1
        log_ev({{kind = "sink_toggle", open = true}})
      end
      if V.open == 1 then
        E.box.get_inventory(defines.inventory.chest).clear()
      end
    ]])
    """


def _line_into_line_lua(backed: bool) -> str:
    t = TIERS["yellow"]
    init_block = (
        'E.box.get_inventory(defines.inventory.chest).insert({name = "iron-plate", count = 100}) V.open = 0'
        if backed else "V.open = 1"
    )
    toggle_block = (
        """
        if dt == 360 then
          V.open = 1
          log_ev({kind = "sink_toggle", open = true})
        elseif dt == 620 then
          V.open = 0
          local inv = E.box.get_inventory(defines.inventory.chest)
          inv.clear()
          inv.insert({name = "iron-plate", count = 100})
          log_ev({kind = "sink_toggle", open = false})
        end
        """
        if backed else ""
    )
    return _loader_io_helpers(t) + f"""
    run(1, 0, 4, "e", "transport-belt", "head")
    local lb1 = put("linked-belt", 5, 0, "e", {{name = "lb1"}})
    lb1.linked_belt_type = "input"
    local lb2 = put("linked-belt", 8, 0, "e", {{name = "lb2"}})
    lb2.linked_belt_type = "output"
    lb2.direction = DIR.e
    lb1.connect_linked_belts(lb2)
    run(9, 0, 4, "e", "transport-belt")
    put_sink_chest(13, 0, "box", 1)
    {init_block}
    V.t_rec = nil
    every(1, [[
      if not V.t_rec and D.rec then V.t_rec = game.tick end
      local dt = V.t_rec and (game.tick - V.t_rec) or -1
      for l = 1, 2 do
        if rnd("l2l" .. l, 100) < 35 then
          feed(E.head, l, l == 1 and "iron-plate" or "copper-plate")
        end
      end
      {toggle_block}
      if V.open == 1 then
        E.box.get_inventory(defines.inventory.chest).clear()
      end
    ]])
    """


def _sideload_lua(tier: str, main_mode: str, both: bool = False, under: bool = False) -> str:
    t = TIERS[tier]
    belt, ug = t["belt"], t["ug"]
    setup = []
    if under:
        setup.append(f'run(1, 0, 4, "e", "{belt}", "main")')
        setup.append(f'put("{ug}", 5, 0, "e", {{type = "input"}})')
        setup.append(f'put("{ug}", 8, 0, "e", {{type = "output"}})')
        setup.append(f'run(9, 0, 4, "e", "{belt}")')
    else:
        setup.append(f'run(1, 0, 12, "e", "{belt}", "main")')

    if main_mode == "packed":
        setup.append('put_src(0, 0, "iron-plate")')
        setup.append('put_sink_chest(13, 0, "box", 1)')
    else:
        setup.append('put_sink_void(13, 0)')

    setup.append(f'run(5, -5, 5, "s", "{belt}", "sd1")')
    if both:
        setup.append(f'run(5, 5, 5, "n", "{belt}", "sd2")')
        setup.append('V.has_sd2 = 1')
    else:
        setup.append('V.has_sd2 = 0')

    main_rate = 10 if main_mode == "sparse" else 0
    block_code = ""
    if main_mode == "packed":
        block_code = """
        if dt == 300 then
          V.open = 0
          local inv = E.box.get_inventory(defines.inventory.chest)
          inv.clear()
          inv.insert({name = "iron-plate", count = 100})
          log_ev({kind = "sink_toggle", open = false})
        elseif dt == 550 then
          V.open = 1
          log_ev({kind = "sink_toggle", open = true})
        end
        if V.open == 1 then E.box.get_inventory(defines.inventory.chest).clear() end
        """
    ug_packed = """
      if dt >= 450 then
        for l = 1, 2 do feed(E.main, l, "iron-plate") end
      end
    """ if under else ""

    return _loader_io_helpers(t) + "\n".join(setup) + f"""
    V.open = 1
    V.on = {{1, 1, 1, 1}}
    V.t_rec = nil
    every(1, [[
      if not V.t_rec and D.rec then V.t_rec = game.tick end
      local dt = V.t_rec and (game.tick - V.t_rec) or -1
      if {main_rate} > 0 then
        for l = 1, 2 do
          if rnd("mm" .. l, 100) < {main_rate} then feed(E.main, l, "iron-plate") end
        end
      end
      {ug_packed}
      for l = 1, 2 do
        if V.on[l] == 1 and rnd("s1" .. l, 100) < 30 then feed(E.sd1, l, "copper-plate") end
        if V.has_sd2 == 1 and V.on[l + 2] == 1 and rnd("s2" .. l, 100) < 30 then feed(E.sd2, l, "steel-plate") end
      end
      {block_code}
    ]])
    every(45, "for k = 1, 4 do if rnd('bo', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
    """


def _splitter_lua(
    tier: str,
    *,
    inprio: str | None = None,
    outprio: str | None = None,
    flt: str | None = None,
    packed_in: bool = False,
    one_input: bool = False,
    free_out: bool = False,
    full_out_side: str | None = None,
) -> str:
    t = TIERS[tier]
    belt, spl = t["belt"], t["splitter"]
    prio_lines = []
    if inprio:
        prio_lines.append(f'sp.splitter_input_priority = "{inprio}"')
    if outprio:
        prio_lines.append(f'sp.splitter_output_priority = "{outprio}"')
    if flt:
        prio_lines.append(f'sp.splitter_filter = {{name = "{flt}"}}')

    if packed_in:
        in_setup = f"""
        put_src(0, -1, "iron-plate")
        put_src(0, 0, "copper-plate")
        run(1, -1, 5, "e", "{belt}", "ia")
        run(1, 0, 5, "e", "{belt}", "ib")
        """
    else:
        in_setup = f"""
        run(1, -1, 5, "e", "{belt}", "ia")
        run(1, 0, 5, "e", "{belt}", "ib")
        """

    if free_out:
        out_setup = """
        put_sink_void(11, -1)
        put_sink_void(11, 0)
        V.use_chests = 0
        """
    else:
        out_setup = """
        put_sink_chest(11, -1, "box1", 1)
        put_sink_chest(11, 0, "box2", 1)
        V.use_chests = 1
        """

    kinds_lua = '{"iron-plate", "copper-plate"}' if flt else '{"iron-plate"}'
    nin = 2 if one_input else 4
    full_lua = ""
    if full_out_side == "left":
        full_lua = """
        E.box1.get_inventory(defines.inventory.chest).insert({name = "iron-plate", count = 100})
        V.hold_left = 1
        """
    elif full_out_side == "right":
        full_lua = """
        E.box2.get_inventory(defines.inventory.chest).insert({name = "iron-plate", count = 100})
        V.hold_right = 1
        """

    return _loader_io_helpers(t) + in_setup + f"""
    local sp = put("{spl}", 6.5, 0, "e", {{centre = true, name = "sp"}})
    {chr(10).join(prio_lines)}
    run(7, -1, 4, "e", "{belt}")
    run(7, 0, 4, "e", "{belt}")
    {out_setup}
    V.hold_left = 0
    V.hold_right = 0
    {full_lua}
    V.on = {{1, 1, 1, 1}}
    V.kinds = {kinds_lua}
    V.packed_in = {1 if packed_in else 0}
    V.t_rec = nil
    every(1, [[
      if not V.t_rec and D.rec then V.t_rec = game.tick end
      local dt = V.t_rec and (game.tick - V.t_rec) or -1
      if V.packed_in == 0 then
        for k = 1, {nin} do
          if V.on[k] == 1 and rnd("sp" .. k, 100) < 28 then
            local ent = k <= 2 and E.ia or E.ib
            local line = (k - 1) % 2 + 1
            feed(ent, line, V.kinds[rnd("sk", #V.kinds) + 1])
          end
        end
      end
      if V.use_chests == 1 then
        if V.hold_left == 1 then
          if dt >= 400 and dt < 650 then
            E.box1.get_inventory(defines.inventory.chest).clear()
          end
        end
        if V.hold_right == 1 then
          if dt >= 400 and dt < 650 then
            E.box2.get_inventory(defines.inventory.chest).clear()
          end
        end
      end
    ]])
    every(50, "for k = 1, 4 do if rnd('so', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
    every(15, [[
      if V.use_chests == 1 then
        if V.hold_left == 0 and rnd("d1", 4) == 0 then E.box1.get_inventory(defines.inventory.chest).clear() end
        if V.hold_right == 0 and rnd("d2", 4) == 0 then E.box2.get_inventory(defines.inventory.chest).clear() end
      end
    ]])
    """


def _splitter_chain_lua(tier: str) -> str:
    t = TIERS[tier]
    belt, spl = t["belt"], t["splitter"]
    return _loader_io_helpers(t) + f"""
    run(1, -1, 4, "e", "{belt}", "ia")
    run(1, 0, 4, "e", "{belt}", "ib")
    run(1, 1, 8, "e", "{belt}", "ic")
    put("{spl}", 5.5, 0, "e", {{centre = true}})
    run(6, -1, 7, "e", "{belt}")
    run(6, 0, 3, "e", "{belt}")
    put("{spl}", 9.5, 1, "e", {{centre = true}})
    run(10, 0, 3, "e", "{belt}")
    run(10, 1, 3, "e", "{belt}")
    put_sink_chest(13, -1, "box1", 1)
    put_sink_chest(13, 0, "box2", 1)
    put_sink_chest(13, 1, "box3", 1)
    V.on = {{1, 1, 1, 1, 1, 1}}
    every(1, [[
      for k = 1, 6 do
        if V.on[k] == 1 and rnd("sc" .. k, 100) < 28 then
          local ent = k <= 2 and E.ia or (k <= 4 and E.ib or E.ic)
          feed(ent, (k - 1) % 2 + 1, "iron-plate")
        end
      end
    ]])
    every(60, "for k = 1, 6 do if rnd('sco', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
    every(15, [[
      for _, bn in ipairs({{"box1", "box2", "box3"}}) do
        if rnd("scd" .. bn, 3) == 0 then E[bn].get_inventory(defines.inventory.chest).clear() end
      end
    ]])
    """


def _inserter_put_full_lua(tier: str) -> str:
    t = TIERS[tier]
    belt = t["belt"]
    ins1, ins2 = ("inserter", "fast-inserter") if tier == "yellow" else ("fast-inserter", "bulk-inserter")
    return _loader_io_helpers(t) + f"""
    add_power(-2, -4, 14, 4)
    put_src(0, 0, "iron-plate")
    local line = run(1, 0, 10, "e", "{belt}", "line")
    E.b_h1 = line[4]
    E.b_h2 = line[7]
    put_sink_chest(11, 0, "box", 1)
    E.box.get_inventory(defines.inventory.chest).insert({{name = "iron-plate", count = 100}})
    local c1 = put("infinity-chest", 4, -2, "s")
    c1.infinity_container_filters = {{{{index = 1, name = "copper-plate", count = 100, mode = "exactly"}}}}
    local h1 = put("{ins1}", 4, -1, "n", {{name = "h1"}})
    local c2 = put("infinity-chest", 7, -2, "s")
    c2.infinity_container_filters = {{{{index = 1, name = "copper-plate", count = 100, mode = "exactly"}}}}
    local h2 = put("{ins2}", 7, -1, "n", {{name = "h2"}})
    V.t_rec = nil
    V.prev = {{0, 0}}
    every(1, [[
      if not V.t_rec and D.rec then V.t_rec = game.tick end
      local dt = V.t_rec and (game.tick - V.t_rec) or -1
      if dt >= 200 and dt < 650 and dt % 8 == 0 then
        E.box.get_inventory(defines.inventory.chest).remove({{name = "iron-plate", count = 2}})
      end
      if dt == 250 or dt == 400 or dt == 550 then
        E.b_h1.get_transport_line(2).remove_item({{name = "iron-plate", count = 1}})
        E.b_h2.get_transport_line(2).remove_item({{name = "iron-plate", count = 1}})
        log_ev({{kind = "upstream_gap", unit = E.b_h1.unit_number, line = 2}})
      end
      if D.rec then
        for idx, nm in ipairs({{"h1", "h2"}}) do
          local h = E[nm].held_stack
          local cnt = h.valid_for_read and h.count or 0
          if cnt ~= V.prev[idx] then
            log_ev({{kind = cnt > V.prev[idx] and "inserter_pick" or "inserter_drop", hand = nm, unit = E[nm].unit_number, count = cnt}})
            V.prev[idx] = cnt
          end
        end
      end
    ]])
    """


def _script_insert_at_full_lua(tier: str) -> str:
    t = TIERS[tier]
    belt = t["belt"]
    return _loader_io_helpers(t) + f"""
    local lsrc, csrc = put_src(0, 0, "iron-plate")
    E.csrc = csrc
    local line = run(1, 0, 10, "e", "{belt}", "line")
    E.mid = line[5]
    put_sink_chest(11, 0, "box", 1)
    E.box.get_inventory(defines.inventory.chest).insert({{name = "iron-plate", count = 100}})
    V.t_rec = nil
    V.open = 0
    every(1, [[
      if not V.t_rec and D.rec then V.t_rec = game.tick end
      local dt = V.t_rec and (game.tick - V.t_rec) or -1
      if dt == 240 or dt == 540 then
        V.open = 1
        log_ev({{kind = "sink_toggle", open = true}})
      elseif dt == 420 or dt == 720 then
        V.open = 0
        local inv = E.box.get_inventory(defines.inventory.chest)
        inv.clear()
        inv.insert({{name = "iron-plate", count = 100}})
        log_ev({{kind = "sink_toggle", open = false}})
      end
      if V.open == 1 then
        E.box.get_inventory(defines.inventory.chest).clear()
      end
      if dt == 300 or dt == 360 or dt == 600 then
        E.mid.get_transport_line(1).remove_item({{name = "iron-plate", count = 1}})
        log_ev({{kind = "script_remove_one", unit = E.mid.unit_number, line = 1}})
      end
      if dt >= 0 and dt % 15 == 0 then
        local tl = E.mid.get_transport_line(1)
        local positions = {{0.05, 0.25, 0.50, 0.75, 0.95}}
        local pos = positions[(math.floor(dt / 15) % #positions) + 1]
        local ok = tl.insert_at(pos, {{name = "copper-plate", count = 1}})
        log_ev({{kind = "script_insert_at", unit = E.mid.unit_number, line = 1, pos = pos, ok = ok}})
      end
    ]])
    """


def _inserter_take_full_lua(tier: str) -> str:
    t = TIERS[tier]
    belt = t["belt"]
    ins1, ins2 = ("inserter", "fast-inserter") if tier == "yellow" else ("fast-inserter", "bulk-inserter")
    return _loader_io_helpers(t) + f"""
    add_power(-2, -4, 14, 4)
    put_src(0, 0, "iron-plate")
    local line = run(1, 0, 10, "e", "{belt}", "line")
    E.b_h1 = line[4]
    E.b_h2 = line[7]
    put_sink_chest(11, 0, "box", 1)
    local c1 = put("infinity-chest", 4, 2, "s")
    c1.remove_unfiltered_items = true
    local h1 = put("{ins1}", 4, 1, "n", {{name = "h1"}})
    local c2 = put("infinity-chest", 7, 2, "s")
    c2.remove_unfiltered_items = true
    local h2 = put("{ins2}", 7, 1, "n", {{name = "h2"}})
    V.t_rec = nil
    V.open = 1
    V.prev = {{0, 0}}
    every(1, [[
      if not V.t_rec and D.rec then V.t_rec = game.tick end
      local dt = V.t_rec and (game.tick - V.t_rec) or -1
      if dt == 300 then
        V.open = 0
        local inv = E.box.get_inventory(defines.inventory.chest)
        inv.clear()
        inv.insert({{name = "iron-plate", count = 100}})
        log_ev({{kind = "sink_toggle", open = false}})
      elseif dt == 600 then
        V.open = 1
        log_ev({{kind = "sink_toggle", open = true}})
      end
      if V.open == 1 then
        E.box.get_inventory(defines.inventory.chest).clear()
      end
      if D.rec then
        for idx, nm in ipairs({{"h1", "h2"}}) do
          local h = E[nm].held_stack
          local cnt = h.valid_for_read and h.count or 0
          if cnt ~= V.prev[idx] then
            log_ev({{kind = cnt > V.prev[idx] and "inserter_take" or "inserter_drop", hand = nm, unit = E[nm].unit_number, count = cnt}})
            V.prev[idx] = cnt
          end
        end
      end
    ]])
    """


def build_catalog() -> dict[str, SceneSpec]:
    """Return the full ordered dictionary of canonical Task G2 scenes."""
    specs: list[SceneSpec] = []

    # 1. Packed straight line: start from standing, stop at blocked end, restart
    for tier in ("yellow", "fast", "express", "turbo"):
        specs.append(SceneSpec(
            name=f"straight_packed_{tier}",
            category="straight_packed",
            tier=tier,
            ticks=900,
            warm=450,
            description=f"Packed {tier} straight line: standing -> restart -> blocked stop -> restart",
            lua=_straight_packed_lua(tier),
        ))

    # 2. Stop-go at the end (loader fixed rate on all 4 tiers + inserter end)
    for tier, period in (("yellow", 16), ("fast", 8), ("express", 6), ("turbo", 4)):
        specs.append(SceneSpec(
            name=f"stopgo_loader_{tier}",
            category="stop_go",
            tier=tier,
            ticks=900,
            warm=450,
            description=f"Stop-go {tier} line drained at fixed chest-take cadence (every {period} ticks)",
            lua=_stopgo_loader_lua(tier, period),
        ))
    specs.append(SceneSpec(
        name="stopgo_inserter_yellow",
        category="stop_go",
        tier="yellow",
        ticks=900,
        warm=450,
        description="Stop-go yellow line drained by a fast-inserter at its blocked end",
        lua=_stopgo_inserter_lua(),
    ))

    # 3. Curves, undergrounds (all lengths 1..max), and mix of both
    for tier in ("yellow", "fast", "express", "turbo"):
        specs.append(SceneSpec(
            name=f"curves_{tier}",
            category="curves",
            tier=tier,
            ticks=900,
            warm=120,
            description=f"Left and right {tier} curves (inner and outer lanes), sparse then packed/stopped/restarted",
            lua=_curves_lua(tier),
        ))
    for tier, ticks in (("yellow", 900), ("fast", 900), ("express", 1000), ("turbo", 1200)):
        max_ug = int(TIERS[tier]["max_ug"])
        specs.append(SceneSpec(
            name=f"ug_{tier}",
            category="undergrounds",
            tier=tier,
            ticks=ticks,
            warm=120,
            description=f"All {tier} underground lengths 1..{max_ug} in series, sparse then packed/stopped/restarted",
            lua=_undergrounds_lua(tier),
        ))
    for tier in ("yellow", "fast", "express", "turbo"):
        specs.append(SceneSpec(
            name=f"curve_ug_mix_{tier}",
            category="curve_ug_mix",
            tier=tier,
            ticks=900,
            warm=120,
            description=f"Mixed {tier} straight, left/right curves, and undergrounds in one line",
            lua=_curve_ug_mix_lua(tier),
        ))

    # 4. Line into line (with room, backed up)
    specs.append(SceneSpec(
        name="line_into_line_room",
        category="line_into_line",
        tier="yellow",
        ticks=900,
        warm=120,
        description="Two transport lines joined via linked-belt with room in downstream line",
        lua=_line_into_line_lua(backed=False),
    ))
    specs.append(SceneSpec(
        name="line_into_line_full",
        category="line_into_line",
        tier="yellow",
        ticks=900,
        warm=300,
        description="Two transport lines joined via linked-belt, downstream backed up then cleared then re-blocked",
        lua=_line_into_line_lua(backed=True),
    ))

    # 5. Side-loads (empty, sparse, packed, both sides, underground entrance)
    for tier in ("yellow", "turbo"):
        specs.append(SceneSpec(
            name=f"sideload_empty_{tier}",
            category="side_load",
            tier=tier,
            ticks=900,
            warm=120,
            description=f"Side-load onto an empty {tier} main line",
            lua=_sideload_lua(tier, "empty"),
        ))
    for tier in ("yellow", "fast", "express", "turbo"):
        specs.append(SceneSpec(
            name=f"sideload_sparse_{tier}",
            category="side_load",
            tier=tier,
            ticks=900,
            warm=120,
            description=f"Side-load onto a sparse {tier} main line",
            lua=_sideload_lua(tier, "sparse"),
        ))
    for tier in ("yellow", "turbo"):
        specs.append(SceneSpec(
            name=f"sideload_packed_{tier}",
            category="side_load",
            tier=tier,
            ticks=900,
            warm=300,
            description=f"Side-load onto a packed {tier} main line (flowing and backed up)",
            lua=_sideload_lua(tier, "packed"),
        ))
        specs.append(SceneSpec(
            name=f"sideload_both_sides_{tier}",
            category="side_load",
            tier=tier,
            ticks=900,
            warm=120,
            description=f"Both north and south side belts loading onto a sparse {tier} main line",
            lua=_sideload_lua(tier, "sparse", both=True),
        ))
        specs.append(SceneSpec(
            name=f"sideload_ug_entrance_{tier}",
            category="side_load",
            tier=tier,
            ticks=900,
            warm=120,
            description=f"Side-load directly onto a {tier} underground-belt entrance (sparse then packed main)",
            lua=_sideload_lua(tier, "sparse", under=True),
        ))

    # 6. Splitters
    for tier in ("yellow", "fast", "express", "turbo"):
        specs.append(SceneSpec(
            name=f"splitter_plain_{tier}",
            category="splitter",
            tier=tier,
            ticks=900,
            warm=120,
            description=f"Plain {tier} splitter with burst feeds and alternating output backpressure",
            lua=_splitter_lua(tier),
        ))
    specs.append(SceneSpec(
        name="splitter_in_prio_left_yellow",
        category="splitter",
        tier="yellow",
        ticks=900,
        warm=120,
        description="Yellow splitter with left input priority",
        lua=_splitter_lua("yellow", inprio="left"),
    ))
    specs.append(SceneSpec(
        name="splitter_in_prio_right_turbo",
        category="splitter",
        tier="turbo",
        ticks=900,
        warm=120,
        description="Turbo splitter with right input priority",
        lua=_splitter_lua("turbo", inprio="right"),
    ))
    specs.append(SceneSpec(
        name="splitter_out_prio_left_free_yellow",
        category="splitter",
        tier="yellow",
        ticks=900,
        warm=120,
        description="Yellow splitter with left output priority and free outputs",
        lua=_splitter_lua("yellow", outprio="left", free_out=True),
    ))
    specs.append(SceneSpec(
        name="splitter_out_prio_right_free_turbo",
        category="splitter",
        tier="turbo",
        ticks=900,
        warm=120,
        description="Turbo splitter with right output priority and free outputs",
        lua=_splitter_lua("turbo", outprio="right", free_out=True),
    ))
    specs.append(SceneSpec(
        name="splitter_out_prio_left_full_yellow",
        category="splitter",
        tier="yellow",
        ticks=900,
        warm=240,
        description="Yellow splitter with left output priority when priority output is full/cycling",
        lua=_splitter_lua("yellow", outprio="left", full_out_side="left"),
    ))
    specs.append(SceneSpec(
        name="splitter_out_prio_right_full_turbo",
        category="splitter",
        tier="turbo",
        ticks=900,
        warm=240,
        description="Turbo splitter with right output priority when priority output is full/cycling",
        lua=_splitter_lua("turbo", outprio="right", full_out_side="right"),
    ))
    specs.append(SceneSpec(
        name="splitter_filter_yellow",
        category="splitter",
        tier="yellow",
        ticks=900,
        warm=120,
        description="Yellow filter splitter sorting iron-plate left and copper-plate right",
        lua=_splitter_lua("yellow", outprio="left", flt="iron-plate"),
    ))
    specs.append(SceneSpec(
        name="splitter_both_packed_yellow",
        category="splitter",
        tier="yellow",
        ticks=900,
        warm=240,
        description="Yellow splitter with both input belts 100% packed via loaders",
        lua=_splitter_lua("yellow", packed_in=True),
    ))
    specs.append(SceneSpec(
        name="splitter_both_packed_turbo",
        category="splitter",
        tier="turbo",
        ticks=900,
        warm=240,
        description="Turbo splitter with both input belts 100% packed via loaders",
        lua=_splitter_lua("turbo", packed_in=True),
    ))
    specs.append(SceneSpec(
        name="splitter_one_input_yellow",
        category="splitter",
        tier="yellow",
        ticks=900,
        warm=120,
        description="Yellow splitter with only one input belt fed",
        lua=_splitter_lua("yellow", one_input=True, free_out=True),
    ))
    specs.append(SceneSpec(
        name="splitter_chain_yellow",
        category="splitter",
        tier="yellow",
        ticks=900,
        warm=120,
        description="Chain of two yellow splitters in series with output backpressure",
        lua=_splitter_chain_lua("yellow"),
    ))
    specs.append(SceneSpec(
        name="splitter_chain_turbo",
        category="splitter",
        tier="turbo",
        ticks=900,
        warm=120,
        description="Chain of two turbo splitters in series with output backpressure",
        lua=_splitter_chain_lua("turbo"),
    ))

    # 7. Puts onto and takes from a full lane
    for tier in ("yellow", "turbo"):
        specs.append(SceneSpec(
            name=f"inserter_put_full_{tier}",
            category="puts_takes",
            tier=tier,
            ticks=900,
            warm=450,
            description=f"Inserters attempting to put onto a full {tier} lane (standing and creeping)",
            lua=_inserter_put_full_lua(tier),
        ))
        specs.append(SceneSpec(
            name=f"script_insert_at_full_{tier}",
            category="puts_takes",
            tier=tier,
            ticks=900,
            warm=450,
            description=f"LuaTransportLine.insert_at onto a full {tier} lane (standing, flowing, and single-item gap)",
            lua=_script_insert_at_full_lua(tier),
        ))
        specs.append(SceneSpec(
            name=f"inserter_take_full_{tier}",
            category="puts_takes",
            tier=tier,
            ticks=900,
            warm=450,
            description=f"Inserters taking from a full {tier} lane (flowing and standing)",
            lua=_inserter_take_full_lua(tier),
        ))

    return {sp.name: sp for sp in specs}


SCENES: dict[str, SceneSpec] = build_catalog()
