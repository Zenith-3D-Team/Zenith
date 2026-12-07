-- The hand recorder (tools/belt_live/hand.py): every inserter in V.h_area of surface V.h_surface with a belt at its
-- pickup or drop end, watched every tick; events go to script-output/<V.h_file>. Published Lua API only.
--   I unit name x y ppx ppy dpx dpy rs es quality pickup_unit drop_unit pickup_type drop_type   (once, at the start)
--   U tick unit count item quality hx hy rem full status      the first read with an item in the hand (rem: the leg
--                                                              left from where the hand is, by the bridge's sum;
--                                                              full: the whole leg)
--   C tick unit count hx hy status n (line uid pos count)*      the hand's count changed while it held (fewer: the items
--                                                              new on its drop belt)
--   D tick unit status n (line uid pos count)*                 the first read with the hand empty again: the items new
--                                                              on its drop belt since the read before (n -1: its drop
--                                                              end is not a belt now)
--   M tick unit count hx hy rem status                         the first read on which the holding hand has left its
--                                                              pickup end
--   G tick unit                                                the inserter is gone
-- V.h_full (the scene): also every tick  T tick unit count hx hy status  and, for an inserter taking from a belt,
--   K tick unit line n (uid pos)*   its pickup belt's lanes the read before a pickup (written with the U).
local BELT = {["transport-belt"] = true, ["underground-belt"] = true, ["splitter"] = true}
local function part(way, speed)
  return math.max(1, math.ceil(way / speed - 1 - 1e-6))
end
local function turns(dx, dy) return math.atan2(dy, dx) / (2 * math.pi) end
local function wrap(t) return t - math.floor(t + 0.5) end
local function leg(h, hx, hy)
  local dx, dy = hx - h.x, hy - h.y
  local a, r = turns(dx, dy), math.sqrt(dx * dx + dy * dy)
  return math.max(part(math.abs(wrap(h.da - a)), h.rs), part(math.abs(h.dr - r), h.es))
end
local function lanes_of(e)
  local out = {}
  for i = 1, e.get_max_transport_line_index() do
    local t = {}
    for _, it in ipairs(e.get_transport_line(i).get_detailed_contents()) do
      t[it.unique_id] = {math.floor(it.position * 256 + 0.5), it.stack.count}
    end
    out[i] = t
  end
  return out
end
if not V.h_list then
  local s = game.get_surface(V.h_surface or "det")
  local list, lines = {}, {}
  for _, e in ipairs(s.find_entities_filtered({type = "inserter", area = V.h_area})) do
    local pt, dt = e.pickup_target, e.drop_target
    local pb, db = pt and BELT[pt.type], dt and BELT[dt.type]
    if pb or db then
      local p, pp, dp = e.position, e.pickup_position, e.drop_position
      local pr = e.prototype
      local h = {e = e, u = e.unit_number, x = p.x, y = p.y, c = 0, pb = pb or false, db = db or false, ppx = pp.x, ppy = pp.y,
        rs = pr.get_inserter_rotation_speed(e.quality), es = pr.get_inserter_extension_speed(e.quality)}
      h.da, h.dr = turns(dp.x - p.x, dp.y - p.y), math.sqrt((dp.x - p.x) ^ 2 + (dp.y - p.y) ^ 2)
      h.full = leg(h, pp.x, pp.y)
      list[#list + 1] = h
      lines[#lines + 1] = string.format("I %d %s %.3f %.3f %.3f %.3f %.3f %.3f %.6g %.6g %s %d %d %s %s", h.u, e.name, p.x, p.y, pp.x, pp.y,
        dp.x, dp.y, h.rs, h.es, e.quality and e.quality.name or "normal", pt and pt.unit_number or 0, dt and dt.unit_number or 0,
        pt and pt.type or "-", dt and dt.type or "-")
    end
  end
  V.h_list = list
  helpers.write_file(V.h_file, table.concat(lines, "\n") .. "\n", false)
  return #list
end
local out = {}
local now = game.tick
local full = V.h_full
for _, h in ipairs(V.h_list) do
  local e = h.e
  if not e.valid then
    if not h.gone then h.gone = true out[#out + 1] = string.format("G %d %d", now, h.u) end
  else
    local hs = e.held_stack
    local c = hs.valid_for_read and hs.count or 0
    local p
    if full or c ~= h.c then p = e.held_stack_position end
    if full then out[#out + 1] = string.format("T %d %d %d %.4f %.4f %d", now, h.u, c, p.x, p.y, e.status) end
    if c > 0 and h.c == 0 then
      out[#out + 1] = string.format("U %d %d %d %s %s %.4f %.4f %d %d %d", now, h.u, c, hs.name, hs.quality and hs.quality.name or "normal",
        p.x, p.y, leg(h, p.x, p.y), h.full, e.status)
      if full and h.pb and h.pk then
        for i, t in pairs(h.pk) do
          local parts = {}
          local n = 0
          for uid, v in pairs(t) do n = n + 1 parts[#parts + 1] = uid .. " " .. v[1] end
          out[#out + 1] = string.format("K %d %d %d %d %s", now, h.u, i, n, table.concat(parts, " "))
        end
      end
    elseif c > 0 and c ~= h.c then
      -- (fewer: some of the hand's items went onto the belt; the new ones there are named as in a D)
      local parts, n = {}, 0
      local dt = e.drop_target
      if c < h.c and dt and BELT[dt.type] and h.snap then
        for i, t in pairs(lanes_of(dt)) do
          local old = h.snap[i] or {}
          for uid, v in pairs(t) do
            if not old[uid] or old[uid][2] ~= v[2] then
              n = n + 1
              parts[#parts + 1] = string.format("%d %d %d %d", i, uid, v[1], v[2])
            end
          end
        end
      end
      local p2 = e.held_stack_position
      out[#out + 1] = string.format("C %d %d %d %.4f %.4f %d %d %s", now, h.u, c, p2.x, p2.y, e.status, n, table.concat(parts, " "))
    elseif c == 0 and h.c > 0 then
      local dt = e.drop_target
      if dt and BELT[dt.type] and h.snap then
        local cur = lanes_of(dt)
        local parts, n = {}, 0
        for i, t in pairs(cur) do
          local old = h.snap[i] or {}
          for uid, v in pairs(t) do
            if not old[uid] or old[uid][2] ~= v[2] then
              n = n + 1
              parts[#parts + 1] = string.format("%d %d %d %d", i, uid, v[1], v[2])
            end
          end
        end
        out[#out + 1] = string.format("D %d %d %d %d %s", now, h.u, e.status, n, table.concat(parts, " "))
      else
        out[#out + 1] = string.format("D %d %d %d -1", now, h.u, e.status)
      end
      h.snap = nil
    end
    -- (M: the first read on which a holding hand has left its pickup end: the swing has begun.)
    if c > 0 and not h.moved then
      local p3 = p or e.held_stack_position
      if (p3.x - h.ppx) ^ 2 + (p3.y - h.ppy) ^ 2 > 0.0004 then
        h.moved = true
        out[#out + 1] = string.format("M %d %d %d %.4f %.4f %d %d", now, h.u, c, p3.x, p3.y, leg(h, p3.x, p3.y), e.status)
      end
    elseif c == 0 then
      h.moved = nil
    end
    if c > 0 then
      local dt = e.drop_target
      h.snap = dt and BELT[dt.type] and lanes_of(dt) or nil
    end
    if full and h.pb and c == 0 then
      local pt = e.pickup_target
      h.pk = pt and BELT[pt.type] and lanes_of(pt) or nil
    end
    h.c = c
  end
end
if #out > 0 then helpers.write_file(V.h_file, table.concat(out, "\n") .. "\n", true) end
