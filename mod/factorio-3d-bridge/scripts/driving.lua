-- Getting in and out of vehicles and driving them: Factorio's Enter key and WASD. The character
-- drives through `riding_state`, as a player does, so cars, tanks, spidertrons and trains all
-- behave as the game makes them.

local registry = require("scripts.registry")
local puppet = require("scripts.puppet")
local transport = require("scripts.transport")
local perf = require("scripts.perf")

local M = {}

local HOLD_TICKS = 30      -- a drive command lasts this long unless the client repeats it
local ENTER_DISTANCE = 5   -- from the character's centre to the vehicle's
-- The numbers the client sends, by their defines.riding names.
local ACCELERATION = { [0] = "nothing", [1] = "accelerating", [2] = "braking", [3] = "reversing" }
-- Below this speed (tiles a tick) a vehicle braking under "hold" counts as stopped.
local STOP_SPEED = 0.002
local DIRECTION = { [-1] = "left", [0] = "straight", [1] = "right" }

local function distance(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

-- Wagons have no seat: Enter never gets into them, even when one is nearer than the locomotive.
local SEATLESS = { ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true }

local function nearest_vehicle(c)
  local types = {}
  for _, t in pairs(registry.vehicle_types()) do
    if not SEATLESS[t] then
      types[#types + 1] = t
    end
  end
  if #types == 0 then
    return nil
  end
  local p, r = c.position, ENTER_DISTANCE
  local best, best_d = nil, r
  for _, v in pairs(c.surface.find_entities_filtered({ area = { { p.x - r, p.y - r }, { p.x + r, p.y + r } }, type = types })) do
    local d = distance(p, v.position)
    if d <= best_d then
      best, best_d = v, d
    end
  end
  return best
end

-- get_driver gives the character, or the player when a player sits in it (single-player).
local function is_driver(v, c)
  local d = v.get_driver()
  if d == nil then
    return false
  end
  if d == c then
    return true
  end
  local ok, character = pcall(function() return d.character end)
  return ok and character == c
end

-- Q19 (`/f3d-perf loco_forward_drive`): true when `v` is a locomotive facing backwards relative to
-- its train's front_movers. Factorio's `riding_state.acceleration` drives along the train's forward
-- axis rather than the occupied locomotive's facing, so a back_mover swaps accelerating (1) and
-- reversing (3) to drive in its own facing direction.
local function is_back_mover(v)
  if not (v and v.valid and v.type == "locomotive") then
    return false
  end
  local ok, back = pcall(function()
    local t = v.train
    return t and t.locomotives and t.locomotives.back_movers or nil
  end)
  if not (ok and type(back) == "table") then
    return false
  end
  local u = v.unit_number
  for _, b in pairs(back) do
    if b == v or (u ~= nil and b and b.valid and b.unit_number == u) then
      return true
    end
  end
  return false
end

local function stop_riding(c)
  c.riding_state = {
    acceleration = defines.riding.acceleration.nothing,
    direction = defines.riding.direction.straight,
  }
end

-- A burner vehicle with nothing burning and nothing to burn.
local function out_of_fuel(v)
  local ok, empty = pcall(function()
    local burner = v.burner
    return burner ~= nil and burner.remaining_burning_fuel <= 0 and burner.inventory.is_empty()
  end)
  return ok and empty
end

---------------------------------------------------------------------------------------------
-- Commands

-- Gets out of the vehicle the character is in, or into the nearest one: the driver's seat, or a
-- car's passenger seat if someone is driving.
-- Whether the tile under the character blocks it (water for a boat's driver: Factorio finds a player
-- a free spot when they get out, but not a script's character, which stayed standing in the water
-- and could be run over by its own boat).
local function on_blocking_tile(c)
  local ok, blocked = pcall(function()
    local pos = c.position
    local tile = c.surface.get_tile(math.floor(pos.x), math.floor(pos.y)).prototype.collision_mask.layers
    for layer in pairs(c.prototype.collision_mask.layers) do
      if tile[layer] then
        return true
      end
    end
    return false
  end)
  return ok and blocked
end

function M.enter()
  local s = storage.f3d
  local c = puppet.get()
  if not c then
    return
  end
  local v = puppet.vehicle(c)
  if v then
    s.drive = nil
    stop_riding(c)
    local driver = not (v.type == "car" and not is_driver(v, c))
    if driver then
      v.set_driver(nil)
    else
      v.set_passenger(nil)
    end
    if on_blocking_tile(c) then
      local spot = c.surface.find_non_colliding_position(c.name, c.position, 20, 0.5)
      if spot then
        c.teleport(spot)
      else
        -- Nowhere to stand within reach: back in the seat.
        if driver then
          v.set_driver(c)
        else
          v.set_passenger(c)
        end
        puppet.refuse_any("Nowhere to get out here")
        return
      end
    end
    s.me_now = true
    return
  end
  v = nearest_vehicle(c)
  if not v then
    return puppet.refuse_any("No vehicle nearby")
  end
  if v.force ~= c.force and v.force.name ~= "neutral" then
    return puppet.refuse_any("That vehicle belongs to someone else")
  end
  if not v.get_driver() then
    v.set_driver(c)
  elseif v.type == "car" and not v.get_passenger() then
    v.set_passenger(c)
  else
    return puppet.refuse_any("That vehicle is full")
  end
  if puppet.vehicle(c) ~= v then
    puppet.refuse_any("Can't get in")
  else
    s.me_now = true
  end
end

-- {c, u?, p?, x?, y?, si?}: Factorio's connect-train (c = 1, J) and disconnect-train (c = 0, K) for the
-- rolling stock the character is in (or remotely driving, R4), or (R2) with `u` the one the client
-- points at ("the selected train", "the selected rolling stock"), found by its unit as R finds it
-- (puppet.find_target), of the character's force and in reach (no reach from remote view / remote
-- drive): LuaEntity.connect_rolling_stock / disconnect_rolling_stock at both ends (front, back).
local ROLLING = { locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true }
local HEADING_DEADZONE = 0.01

local function find_locomotive(surface, cmd, force)
  local e = puppet.find_target(surface, cmd)
  if e and e.valid and e.type == "locomotive" then
    return e
  end
  local unit = math.floor(tonumber(cmd.u) or 0)
  if unit <= 0 then
    return nil
  end
  for _, cand in pairs(surface.find_entities_filtered({ type = "locomotive", force = force })) do
    if cand.valid and cand.unit_number == unit then
      return cand
    end
  end
  return nil
end

local function stop_remote_drive(notify)
  local s = storage.f3d
  local rd = s and s.remote_drive
  if not rd then
    return
  end
  if rd.driver and rd.driver.valid then
    pcall(function()
      if rd.loco and rd.loco.valid and rd.loco.get_driver() == rd.driver then
        rd.loco.set_driver(nil)
      end
    end)
    puppet.unmark_dummy(rd.driver)
    pcall(function() rd.driver.destroy() end)
  end
  s.remote_drive = nil
  s.remote_riding = nil
  if notify then
    transport.send_now({ t = "rd", u = 0 })
  end
end

local function ensure_remote_driver(loco, rd)
  if rd.driver and rd.driver.valid then
    local cur = loco.get_driver()
    if cur == rd.driver then
      return rd.driver
    end
    if cur ~= nil then
      return nil, "Someone else is driving this train"
    end
    local ok = pcall(function() loco.set_driver(rd.driver) end)
    if ok and loco.get_driver() == rd.driver then
      return rd.driver
    end
    puppet.unmark_dummy(rd.driver)
    pcall(function() rd.driver.destroy() end)
    rd.driver = nil
  end
  local cur = loco.get_driver()
  if cur ~= nil then
    return nil, "Someone else is driving this train"
  end
  local pos = loco.surface.find_non_colliding_position("character", loco.position, 16, 0.5) or loco.position
  local dummy = loco.surface.create_entity({ name = "character", position = pos, force = loco.force })
  if not (dummy and dummy.valid) then
    return nil, "Can't drive this train"
  end
  puppet.mark_dummy(dummy)
  pcall(function() dummy.destructible = false end)
  local ok = pcall(function() loco.set_driver(dummy) end)
  if not (ok and loco.get_driver() == dummy) then
    puppet.unmark_dummy(dummy)
    pcall(function() dummy.destroy() end)
    return nil, "Can't drive this train"
  end
  rd.driver = dummy
  return dummy
end

local function same_train(a, b)
  local ok, same = pcall(function() return a.train ~= nil and a.train == b.train end)
  return ok and same
end

-- Heading driving mode (R5): turns desired world heading `hd` (0..999 thousandths of a turn
-- clockwise from North) into acceleration (0..3) and steering (-1..1) for a car or tank.
-- Only cars and tanks (type "car") have it: Factorio shows no heading mode for locomotives (remote driving
-- included) or the spidertron, so those keep the plain steering input (`heading_ok`).
local function heading_ok(v)
  return v ~= nil and v.valid and v.type == "car"
end

local function heading_to_input(v, hd)
  local target = hd / 1000.0
  local cur = tonumber(v.orientation) or 0
  local diff = ((target - cur + 0.5) % 1.0) - 0.5
  local dir = (diff > HEADING_DEADZONE and 1) or (diff < -HEADING_DEADZONE and -1) or 0
  if v.type == "car" then
    local ok, sp = pcall(function() return v.speed end)
    if ok and tonumber(sp) and sp < -STOP_SPEED then
      dir = -dir
    end
  end
  return 1, dir
end

function M.couple(cmd)
  local s = storage.f3d
  local c = puppet.get()
  if not c then
    return
  end
  local v
  if (tonumber(cmd.u) or 0) > 0 then
    local si = tonumber(cmd.si)
    local surface = si and si >= 1 and game.get_surface(math.floor(si)) or puppet.surface(c)
    v = puppet.find_target(surface, cmd)
    if not (v and v.valid and ROLLING[v.type]) then
      return -- gone, or no longer where it was: the client asks again
    end
    if v.force ~= c.force then
      return puppet.refuse_any("That vehicle belongs to someone else")
    end
    local rd = s.remote_drive
    local remote_ok = puppet.remote_view(c) or (rd and rd.loco and rd.loco.valid and (rd.loco == v or same_train(rd.loco, v)))
    if not remote_ok and not puppet.can_reach(c, v) then
      return puppet.refuse("Out of reach")
    end
  else
    v = puppet.vehicle(c)
    if not (v and v.valid and ROLLING[v.type]) then
      local rd = s.remote_drive
      if rd and rd.loco and rd.loco.valid and rd.loco.force == c.force then
        v = rd.loco
      else
        return puppet.refuse_any("Not in a train")
      end
    end
  end
  local connect = (tonumber(cmd.c) or 0) == 1
  local done = false
  for _, d in ipairs({ defines.rail_direction.front, defines.rail_direction.back }) do
    local ok, r = pcall(function()
      if connect then
        return v.connect_rolling_stock(d)
      end
      return v.disconnect_rolling_stock(d)
    end)
    done = done or (ok and r == true)
  end
  if not done then
    return puppet.refuse_any(connect and "Nothing to connect to" or "Nothing to disconnect")
  end
  storage.f3d.me_now = true
end

-- a: 0 nothing, 1 accelerate, 2 brake, 3 reverse; s: -1 left, 0 straight, 1 right. Both 0 stops.
-- h: 1 (optional, "opposite key brakes and holds"); hd: 0..999 (optional, Heading mode target);
-- rd: 1/0 (optional, start/drive or stop remote driving locomotive `u` at `x`, `y`, `si?`).
function M.drive(cmd)
  local s = storage.f3d
  local rd = cmd.rd ~= nil and math.floor(tonumber(cmd.rd) or -1) or nil
  if rd == 0 then
    stop_remote_drive(true)
    if s.drive or s.riding then
      s.me_now = true
    end
    s.drive = nil
    return
  elseif rd == 1 then
    local c = puppet.get()
    if not c then
      return
    end
    if puppet.vehicle(c) then
      puppet.refuse_any("Exit your vehicle first")
      stop_remote_drive(true)
      return
    end
    -- `rv` 1: the client's remote view of the character's own surface, which the bridge is not told of otherwise.
    if not (puppet.remote_view(c) or (tonumber(cmd.rv) or 0) == 1) then
      -- Remote driving is for the remote view (a hub, another surface's view, or `rv`); couple's check plus that.
      puppet.refuse("Out of reach")
      stop_remote_drive(true)
      return
    end
    local si = tonumber(cmd.si)
    local surface = si and si >= 1 and game.get_surface(math.floor(si)) or puppet.surface(c)
    local unit = math.floor(tonumber(cmd.u) or 0)
    local existing = s.remote_drive
    local loco = existing and existing.unit == unit and existing.loco and existing.loco.valid and existing.loco or nil
    if not loco then
      loco = find_locomotive(surface, cmd, c.force)
      if not (loco and loco.valid and loco.type == "locomotive") then
        stop_remote_drive(true)
        return
      end
    end
    -- Compared against the locomotive found, not the packet's unit: a stale unit must not re-seat the driver.
    if not (existing and existing.loco == loco) then
      if loco.force ~= c.force then
        puppet.refuse_any("That vehicle belongs to someone else")
        stop_remote_drive(true)
        return
      end
      local cur = loco.get_driver()
      if cur and cur ~= (existing and existing.driver) then
        puppet.refuse_any("Someone else is driving this train")
        transport.send_now({ t = "rd", u = 0 })
        return
      end
      stop_remote_drive(false)
      pcall(function() loco.train.manual_mode = true end)
      local next_rd = { unit = loco.unit_number, loco = loco }
      local drv, err = ensure_remote_driver(loco, next_rd)
      if not drv then
        puppet.refuse_any(err or "Can't drive this train")
        transport.send_now({ t = "rd", u = 0 })
        return
      end
      s.remote_drive = next_rd
      transport.send_now({ t = "rd", u = loco.unit_number })
    end
  end
  local a = math.floor(tonumber(cmd.a) or 0)
  local d = math.floor(tonumber(cmd.s) or 0)
  local h = (tonumber(cmd.h) or 0) == 1
  local hd = cmd.hd ~= nil and math.floor(tonumber(cmd.hd) or -1) or nil
  if hd ~= nil and (hd < 0 or hd >= 1000) then
    hd = nil
  end
  if hd ~= nil then
    -- Heading mode only for cars and tanks: a locomotive (remote driving too) or a spidertron gets plain steering.
    local hv = s.remote_drive and s.remote_drive.loco or nil
    if not hv then
      local c = puppet.get()
      hv = c and puppet.vehicle(c) or nil
    end
    if not heading_ok(hv) then
      hd = nil
    end
  end
  local prev = s.drive
  local was_going = prev and game.tick <= prev.until_tick
  local active = (ACCELERATION[a] and DIRECTION[d] and (a ~= 0 or d ~= 0)) or hd ~= nil
  if not active then
    if was_going or s.riding or s.remote_riding then
      s.me_now = true
    end
    s.drive = nil
    return
  end
  if not was_going or prev.a ~= a or prev.d ~= d or prev.hd ~= hd then
    s.me_now = true
  end
  local drive = prev or {}
  if prev and (prev.a ~= a or prev.h ~= h or (prev.hd ~= nil) ~= (hd ~= nil)) then
    drive.braking, drive.held = nil, nil -- another key (or none) than the one that braked: let go
  end
  drive.a, drive.d, drive.h, drive.hd = ACCELERATION[a] and a or 0, DIRECTION[d] and d or 0, h, hd
  drive.until_tick = game.tick + HOLD_TICKS
  s.drive = drive
end

---------------------------------------------------------------------------------------------

function M.tick()
  local s = storage.f3d
  local c = puppet.get()
  if not c then
    return
  end
  local drive = s.drive
  if drive and game.tick > drive.until_tick then
    s.drive = nil
    drive = nil
  end
  local v = puppet.vehicle(c)
  local actor = c
  if v then
    if s.remote_drive then
      stop_remote_drive(true)
    end
  elseif s.remote_drive then
    local rd = s.remote_drive
    local loco = rd.loco
    if not (loco and loco.valid and loco.type == "locomotive" and loco.force == c.force) then
      stop_remote_drive(true)
    else
      local cur = loco.get_driver()
      if cur and cur ~= rd.driver then
        if rd.driver and rd.driver.valid then
          pcall(function() rd.driver.destroy() end)
        end
        s.remote_drive = nil
        s.remote_riding = nil
        transport.send_now({ t = "rd", u = 0 })
        puppet.refuse_any("Someone else is driving this train")
      else
        local manual = false
        pcall(function() manual = loco.train.manual_mode == true end)
        if not manual and drive then
          if drive.a ~= 0 then
            pcall(function() loco.train.manual_mode = true end)
            manual = true
          end
        end
        if not manual then
          if rd.driver and rd.driver.valid then
            pcall(function()
              if loco.get_driver() == rd.driver then
                loco.set_driver(nil)
              end
            end)
            pcall(function() rd.driver.destroy() end)
            rd.driver = nil
          end
          s.remote_riding = nil
        else
          local drv = ensure_remote_driver(loco, rd)
          if not drv then
            stop_remote_drive(true)
          else
            v = loco
            actor = drv
          end
        end
      end
    end
  end
  if not (v and drive) then
    if s.riding then
      stop_riding(c)
      s.riding = nil
    end
    if s.remote_riding then
      local rd = s.remote_drive
      if rd and rd.driver and rd.driver.valid then
        stop_riding(rd.driver)
      end
      s.remote_riding = nil
    end
    return
  end
  local accel, steer = drive.a, drive.d
  if drive.hd ~= nil and heading_ok(v) then
    accel, steer = heading_to_input(v, drive.hd)
  end
  if drive.h and (accel == 1 or accel == 3) and (v.type == "car" or v.type == "locomotive") then
    local ok, sp = pcall(function() return v.speed end)
    sp = ok and tonumber(sp) or 0
    local against = (accel == 3 and sp > STOP_SPEED) or (accel == 1 and sp < -STOP_SPEED)
    if drive.held then
      accel = 0 -- stopped by the brake: stay put until the key is let go
    elseif against then
      drive.braking = true
      accel = 2
    elseif drive.braking then
      drive.braking, drive.held = nil, true -- the brake got it to a stop
      accel = 0
    end
  else
    drive.braking, drive.held = nil, nil
  end
  if perf.on("loco_forward_drive") and is_back_mover(v) then
    if accel == 1 then
      accel = 3
    elseif accel == 3 then
      accel = 1
    end
  end
  actor.riding_state = {
    acceleration = defines.riding.acceleration[ACCELERATION[accel]],
    direction = defines.riding.direction[DIRECTION[steer]],
  }
  if actor == c then
    s.riding = true
  else
    s.remote_riding = true
  end
  if accel ~= 0 then
    if v.type == "locomotive" then
      -- A train only takes the driver's input in manual mode, as when a player starts driving.
      pcall(function()
        if not v.train.manual_mode then
          v.train.manual_mode = true
        end
      end)
    end
    if not drive.warned and out_of_fuel(v) then
      drive.warned = true
      puppet.message("No fuel")
      -- Its prototype's sound_no_fuel, which the client plays (`vsnd`, v032-snd-w3).
      transport.send_now({ t = "vsnd", u = v.unit_number or 0, s = "nf" })
    end
  end
end

-- After a handshake or when the client leaves. The character stays in its vehicle.
function M.reset()
  local s = storage.f3d
  s.drive = nil
  stop_remote_drive(false)
  local c = s.puppet
  if s.riding and c and c.valid then
    stop_riding(c)
  end
  s.riding = nil
end

return M
