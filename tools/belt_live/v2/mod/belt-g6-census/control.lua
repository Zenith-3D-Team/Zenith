-- Zenith Belt v2 G6 measurement mod (tools/belt_live/v2). Measurement only.
-- Published Factorio 2.1 Lua API only.

local BELT_TYPES = {
  "transport-belt",
  "underground-belt",
  "splitter",
  "loader",
  "loader-1x1",
  "linked-belt",
  "lane-splitter",
}

local function safe_get(obj, key)
  local ok, val = pcall(function() return obj[key] end)
  if ok then return val end
  return nil
end

local function probe_surface(surface_name)
  local s = game.get_surface(surface_name or "nauvis")
  local info = {
    tick = game.tick,
    active_mods = script.active_mods,
    surfaces = {},
    belt_counts = {},
    inserter_count = 0,
    api_probe = {},
  }
  for _, surf in pairs(game.surfaces) do
    local b_cnt = surf.count_entities_filtered({type = BELT_TYPES})
    local i_cnt = surf.count_entities_filtered({type = "inserter"})
    info.surfaces[#info.surfaces + 1] = {
      name = surf.name,
      index = surf.index,
      belts = b_cnt,
      inserters = i_cnt,
    }
  end
  if not s then return info end
  for _, t in ipairs(BELT_TYPES) do
    info.belt_counts[t] = s.count_entities_filtered({type = t})
  end
  info.inserter_count = s.count_entities_filtered({type = "inserter"})

  -- Probe one transport-belt and one splitter for 2.1 API fields
  local belts = s.find_entities_filtered({type = "transport-belt", limit = 1})
  if #belts > 0 then
    local b = belts[1]
    local l1 = b.get_transport_line(1)
    local l1_b = b.get_transport_line(1)
    local out_lines = safe_get(l1, "output_lines")
    local in_lines = safe_get(l1, "input_lines")
    info.api_probe.belt = {
      name = b.name,
      belt_shape = safe_get(b, "belt_shape"),
      line_eq = (l1 == l1_b),
      line_length = safe_get(l1, "line_length"),
      total_segment_length = safe_get(l1, "total_segment_length"),
      has_output_lines = out_lines ~= nil,
      output_lines_count = out_lines and #out_lines or 0,
      has_input_lines = in_lines ~= nil,
      input_lines_count = in_lines and #in_lines or 0,
      has_owner = safe_get(l1, "owner") ~= nil,
      belt_speed = b.prototype.belt_speed,
      has_neighbours = safe_get(b, "belt_neighbours") ~= nil,
    }
    if out_lines and #out_lines > 0 then
      local ol = out_lines[1]
      info.api_probe.belt.out_line_owner_unit = safe_get(ol, "owner") and ol.owner.unit_number or nil
      info.api_probe.belt.out_line_owner_type = safe_get(ol, "owner") and ol.owner.type or nil
    end
  end

  local splitters = s.find_entities_filtered({type = "splitter", limit = 1})
  if #splitters > 0 then
    local sp = splitters[1]
    local l1 = sp.get_transport_line(1)
    local l5 = sp.get_transport_line(5)
    local o1 = safe_get(l1, "output_lines")
    local i5 = safe_get(l5, "input_lines")
    info.api_probe.splitter = {
      name = sp.name,
      max_lines = sp.get_max_transport_line_index(),
      in_prio = sp.splitter_input_priority,
      out_prio = sp.splitter_output_priority,
      filter = sp.splitter_filter and (type(sp.splitter_filter) == "table" and sp.splitter_filter.name or sp.splitter_filter.name) or nil,
      l1_out_count = o1 and #o1 or -1,
      l5_in_count = i5 and #i5 or -1,
      l1_len = l1.line_length,
      l5_len = l5.line_length,
      l1_seg = l1.total_segment_length,
      l5_seg = l5.total_segment_length,
    }
  end

  local ins = s.find_entities_filtered({type = "inserter", limit = 5})
  info.api_probe.inserters = {}
  for _, e in ipairs(ins) do
    info.api_probe.inserters[#info.api_probe.inserters + 1] = {
      name = e.name,
      pickup_target_type = e.pickup_target and e.pickup_target.type or nil,
      drop_target_type = e.drop_target and e.drop_target.type or nil,
      pickup_pos = e.pickup_position,
      drop_pos = e.drop_position,
    }
  end

  return info
end

local function dump_census(surface_name, out_filename)
  local s = game.get_surface(surface_name or "nauvis")
  if not s then error("Surface not found: " .. tostring(surface_name)) end
  out_filename = out_filename or "g6_census.json"

  local ents = s.find_entities_filtered({type = BELT_TYPES})
  table.sort(ents, function(a, b) return (a.unit_number or 0) < (b.unit_number or 0) end)

  -- Map unit_number -> {idx_for_line} by checking LuaTransportLine equality per owner
  -- Note: on each entity, lines 1..max_idx are distinct. If output_lines gives a LuaTransportLine,
  -- we can find which index of ol.owner it equals!
  local function line_id_of(l)
    local owner = safe_get(l, "owner")
    if not (owner and owner.valid and owner.unit_number) then return nil end
    local n = owner.get_max_transport_line_index()
    for i = 1, n do
      if owner.get_transport_line(i) == l then
        return owner.unit_number .. ":" .. i
      end
    end
    return nil
  end

  local belt_rows = {}
  for _, e in ipairs(ents) do
    local u = e.unit_number
    if u then
      local t = e.type
      local bn = e.belt_neighbours
      local in_u, out_u = {}, {}
      if bn then
        for _, ne in ipairs(bn.inputs) do
          if ne.unit_number then in_u[#in_u + 1] = ne.unit_number end
        end
        for _, ne in ipairs(bn.outputs) do
          if ne.unit_number then out_u[#out_u + 1] = ne.unit_number end
        end
      end

      local row = {
        u = u,
        t = t,
        name = e.name,
        x = e.position.x,
        y = e.position.y,
        dir = e.direction,
        spd = e.prototype.belt_speed,
        in_u = in_u,
        out_u = out_u,
      }

      if t == "transport-belt" then
        row.shape = safe_get(e, "belt_shape")
      elseif t == "underground-belt" then
        row.ug_type = e.belt_to_ground_type
        local nb = safe_get(e, "neighbours") or safe_get(e, "underground_belt_neighbour")
        if nb and nb.valid and nb.unit_number then
          row.ug_partner = nb.unit_number
        end
      elseif t == "splitter" then
        row.in_prio = e.splitter_input_priority
        row.out_prio = e.splitter_output_priority
        local flt = e.splitter_filter
        if flt then
          row.filter = flt.name
        end
      elseif t == "loader" or t == "loader-1x1" then
        row.loader_type = e.loader_type
      elseif t == "linked-belt" then
        row.linked_type = safe_get(e, "linked_belt_type")
        local nb = safe_get(e, "linked_belt_neighbour")
        if nb and nb.valid and nb.unit_number then
          row.linked_partner = nb.unit_number
        end
      end

      local lines = {}
      local max_i = e.get_max_transport_line_index()
      for i = 1, max_i do
        local l = e.get_transport_line(i)
        local ol_ids = {}
        local ols = safe_get(l, "output_lines")
        if ols then
          for _, ol in ipairs(ols) do
            local lid = line_id_of(ol)
            if lid then ol_ids[#ol_ids + 1] = lid end
          end
        end
        local il_ids = {}
        local ils = safe_get(l, "input_lines")
        if ils then
          for _, il in ipairs(ils) do
            local lid = line_id_of(il)
            if lid then il_ids[#il_ids + 1] = lid end
          end
        end
        lines[i] = {
          i = i,
          len = l.line_length,
          seg = l.total_segment_length,
          cnt = #l,
          items = l.get_item_count(),
          outs = ol_ids,
          ins = il_ids,
        }
      end
      row.lines = lines
      belt_rows[#belt_rows + 1] = row
    end
  end

  local ins_ents = s.find_entities_filtered({type = "inserter"})
  table.sort(ins_ents, function(a, b) return (a.unit_number or 0) < (b.unit_number or 0) end)
  local ins_rows = {}
  local belt_set = {}
  for _, b in ipairs(belt_rows) do belt_set[b.u] = true end

  for _, e in ipairs(ins_ents) do
    local u = e.unit_number
    if u then
      local pt = e.pickup_target
      local dt = e.drop_target
      local pt_u = (pt and pt.valid and belt_set[pt.unit_number]) and pt.unit_number or nil
      local dt_u = (dt and dt.valid and belt_set[dt.unit_number]) and dt.unit_number or nil

      -- Also check position-based lookup in case pickup_target/drop_target is nil on an idle inserter
      local pt_pos_u, dt_pos_u = nil, nil
      if not pt_u and e.pickup_position then
        local found = s.find_entities_filtered({position = e.pickup_position, type = BELT_TYPES, limit = 1})
        if #found > 0 then pt_pos_u = found[1].unit_number end
      end
      if not dt_u and e.drop_position then
        local found = s.find_entities_filtered({position = e.drop_position, type = BELT_TYPES, limit = 1})
        if #found > 0 then dt_pos_u = found[1].unit_number end
      end

      ins_rows[#ins_rows + 1] = {
        u = u,
        name = e.name,
        x = e.position.x,
        y = e.position.y,
        dir = e.direction,
        px = e.pickup_position.x,
        py = e.pickup_position.y,
        dx = e.drop_position.x,
        dy = e.drop_position.y,
        pt_u = pt_u,
        dt_u = dt_u,
        pt_pos_u = pt_pos_u,
        dt_pos_u = dt_pos_u,
        pt_type = pt and pt.valid and pt.type or nil,
        dt_type = dt and dt.valid and dt.type or nil,
      }
    end
  end

  local payload = {
    tick = game.tick,
    surface = s.name,
    active_mods = script.active_mods,
    belts = belt_rows,
    inserters = ins_rows,
  }
  helpers.write_file(out_filename, helpers.table_to_json(payload), false)
  return {belts = #belt_rows, inserters = #ins_rows, file = out_filename}
end

-- Monitor output-priority splitters in a list of unit_numbers for N ticks
local function start_op_monitor(surface_name, unit_list, ticks, out_filename)
  local s = game.get_surface(surface_name or "nauvis")
  if not s then error("Surface not found") end
  local splitters = {}
  local want = {}
  for _, u in ipairs(unit_list) do want[u] = true end
  for _, e in ipairs(s.find_entities_filtered({type = "splitter"})) do
    if e.unit_number and want[e.unit_number] then
      splitters[#splitters + 1] = e
    end
  end
  table.sort(splitters, function(a, b) return a.unit_number < b.unit_number end)

  local mon = {
    start_tick = game.tick,
    target_ticks = ticks,
    end_tick = game.tick + ticks,
    ticks_run = 0,
    out_file = out_filename or "g6_op_splitters.json",
    done = false,
    entries = {},
  }

  for _, sp in ipairs(splitters) do
    local op = sp.splitter_output_priority
    local flt = sp.splitter_filter
    local is_left = (op == "left")
    -- Left half: inputs 1,2 -> outputs 5,6; Right half: inputs 3,4 -> outputs 7,8
    -- Side 1 (left lane): in 1,3 -> out 5,7
    -- Side 2 (right lane): in 2,4 -> out 6,8
    local sides = {
      {
        side = 1,
        in_l = 1, in_r = 3,
        prio_out = is_left and 5 or 7,
        other_out = is_left and 7 or 5,
      },
      {
        side = 2,
        in_l = 2, in_r = 4,
        prio_out = is_left and 6 or 8,
        other_out = is_left and 8 or 6,
      },
    }
    local prev_in = {}
    local prev_out = {}
    for idx = 1, 4 do
      local set = {}
      for _, it in ipairs(sp.get_transport_line(idx).get_detailed_contents()) do
        if it.unique_id then set[it.unique_id] = true end
      end
      prev_in[idx] = set
    end
    for idx = 5, 8 do
      local set = {}
      for _, it in ipairs(sp.get_transport_line(idx).get_detailed_contents()) do
        if it.unique_id then set[it.unique_id] = true end
      end
      prev_out[idx] = set
    end

    local side_stats = {}
    for si = 1, 2 do
      local po = sides[si].prio_out
      side_stats[si] = {
        ticks_prio_cannot_insert = 0,
        ticks_prio_blocked = 0,
        ticks_prio_full_all_tick = 0,
        ticks_prio_cnt_ge2 = 0,
        ticks_prio_back_ge025 = 0,
        ticks_other_cannot_insert = 0,
        ticks_input_present = 0,
        ticks_input_waiting_while_prio_full = 0,
        cross_prio = 0,
        cross_other = 0,
        cross_prio_while_cur_cannot = 0,
        cross_prio_while_prev_cannot = 0,
        cross_other_while_cur_cannot = 0,
        cross_other_while_prev_cannot = 0,
        cross_other_while_prio_can_insert = 0,
        cross_untracked_prio = 0,
        cross_untracked_other = 0,
        cross_prio_back_min_on_spill = 999,
        cross_prio_back_max_on_spill = -1,
      }
    end

    local prev_prio_cannot = {
      [1] = not sp.get_transport_line(sides[1].prio_out).can_insert_at_back(),
      [2] = not sp.get_transport_line(sides[2].prio_out).can_insert_at_back(),
    }

    mon.entries[#mon.entries + 1] = {
      entity = sp,
      u = sp.unit_number,
      name = sp.name,
      x = sp.position.x,
      y = sp.position.y,
      dir = sp.direction,
      in_prio = sp.splitter_input_priority,
      out_prio = op,
      has_filter = (flt ~= nil),
      filter = flt and flt.name or nil,
      sides = sides,
      prev_in = prev_in,
      prev_out = prev_out,
      prev_prio_cannot = prev_prio_cannot,
      side_stats = side_stats,
    }
  end

  storage.g6_mon = mon
  return {monitored = #mon.entries, start_tick = mon.start_tick, end_tick = mon.end_tick}
end

local function finish_op_monitor(mon)
  local out = {
    start_tick = mon.start_tick,
    end_tick = game.tick,
    ticks_run = mon.ticks_run,
    splitters = {},
  }
  for _, ent in ipairs(mon.entries) do
    out.splitters[#out.splitters + 1] = {
      u = ent.u,
      name = ent.name,
      x = ent.x,
      y = ent.y,
      dir = ent.dir,
      in_prio = ent.in_prio,
      out_prio = ent.out_prio,
      has_filter = ent.has_filter,
      filter = ent.filter,
      sides = ent.side_stats,
    }
  end
  helpers.write_file(mon.out_file, helpers.table_to_json(out), false)
  mon.done = true
end

script.on_event(defines.events.on_tick, function(event)
  local mon = storage.g6_mon
  if not mon or mon.done then return end
  if mon.ticks_run >= mon.target_ticks then
    finish_op_monitor(mon)
    return
  end

  mon.ticks_run = mon.ticks_run + 1
  for _, ent in ipairs(mon.entries) do
    local sp = ent.entity
    if sp.valid then
      local cur_in = {}
      local in_has_any = {}
      for idx = 1, 4 do
        local l = sp.get_transport_line(idx)
        local c = l.get_detailed_contents()
        local set = {}
        for _, it in ipairs(c) do
          if it.unique_id then set[it.unique_id] = true end
        end
        cur_in[idx] = set
        in_has_any[idx] = (#c > 0)
      end

      local cur_out = {}
      local out_details = {}
      local out_can_insert = {}
      for idx = 5, 8 do
        local l = sp.get_transport_line(idx)
        local c = l.get_detailed_contents()
        local set = {}
        local max_pos = -1
        for _, it in ipairs(c) do
          if it.unique_id then set[it.unique_id] = true end
          if it.position and it.position > max_pos then max_pos = it.position end
        end
        cur_out[idx] = set
        out_details[idx] = {cnt = #c, max_pos = max_pos}
        out_can_insert[idx] = l.can_insert_at_back()
      end

      for si = 1, 2 do
        local sd = ent.sides[si]
        local st = ent.side_stats[si]
        local po = sd.prio_out
        local oo = sd.other_out

        -- Measure priority output fullness at end of tick
        local prio_cannot = not out_can_insert[po]
        local prev_cannot = ent.prev_prio_cannot[si]
        local prio_cnt2 = (out_details[po].cnt >= 2)
        local prio_back025 = (out_details[po].max_pos >= 0.25)
        local other_cannot = not out_can_insert[oo]
        local has_in = in_has_any[sd.in_l] or in_has_any[sd.in_r]

        if prio_cannot then st.ticks_prio_cannot_insert = st.ticks_prio_cannot_insert + 1 end
        if prio_cannot and prev_cannot then st.ticks_prio_full_all_tick = st.ticks_prio_full_all_tick + 1 end
        if prio_cnt2 then st.ticks_prio_cnt_ge2 = st.ticks_prio_cnt_ge2 + 1 end
        if prio_back025 then st.ticks_prio_back_ge025 = st.ticks_prio_back_ge025 + 1 end
        if other_cannot then st.ticks_other_cannot_insert = st.ticks_other_cannot_insert + 1 end
        if has_in then st.ticks_input_present = st.ticks_input_present + 1 end
        if has_in and prio_cannot then
          st.ticks_input_waiting_while_prio_full = st.ticks_input_waiting_while_prio_full + 1
        end

        -- Detect crossings from prev_in[in_l/in_r] (or new items appearing on outputs not in prev_out)
        local p_in_l = ent.prev_in[sd.in_l]
        local p_in_r = ent.prev_in[sd.in_r]
        local p_out_p = ent.prev_out[po]
        local p_out_o = ent.prev_out[oo]
        local any_new_prio = false

        for uid, _ in pairs(cur_out[po]) do
          if not p_out_p[uid] then
            any_new_prio = true
            if p_in_l[uid] or p_in_r[uid] then
              st.cross_prio = st.cross_prio + 1
              if prio_cannot then
                st.cross_prio_while_cur_cannot = st.cross_prio_while_cur_cannot + 1
              end
              if prev_cannot then
                st.cross_prio_while_prev_cannot = st.cross_prio_while_prev_cannot + 1
              end
            else
              st.cross_untracked_prio = st.cross_untracked_prio + 1
            end
          end
        end
        if prio_cannot and not any_new_prio then
          st.ticks_prio_blocked = st.ticks_prio_blocked + 1
        end

        for uid, _ in pairs(cur_out[oo]) do
          if not p_out_o[uid] then
            if p_in_l[uid] or p_in_r[uid] then
              st.cross_other = st.cross_other + 1
              if prio_cannot then
                st.cross_other_while_cur_cannot = st.cross_other_while_cur_cannot + 1
              else
                st.cross_other_while_prio_can_insert = st.cross_other_while_prio_can_insert + 1
              end
              if prev_cannot then
                st.cross_other_while_prev_cannot = st.cross_other_while_prev_cannot + 1
              end
              local mp = out_details[po].max_pos
              if mp >= 0 then
                if mp < st.cross_prio_back_min_on_spill then st.cross_prio_back_min_on_spill = mp end
                if mp > st.cross_prio_back_max_on_spill then st.cross_prio_back_max_on_spill = mp end
              end
            else
              st.cross_untracked_other = st.cross_untracked_other + 1
            end
          end
        end

        ent.prev_prio_cannot[si] = prio_cannot
      end

      ent.prev_in = cur_in
      ent.prev_out = cur_out
    end
  end

  if mon.ticks_run >= mon.target_ticks then
    finish_op_monitor(mon)
  end
end)

remote.add_interface("g6", {
  probe = probe_surface,
  dump = dump_census,
  start_op_monitor = start_op_monitor,
  op_status = function()
    local m = storage.g6_mon
    if not m then return {active = false} end
    return {active = true, done = m.done, tick = game.tick, end_tick = m.end_tick, ticks_run = m.ticks_run}
  end,
})
