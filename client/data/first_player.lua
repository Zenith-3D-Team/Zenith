-- Lines Zenith adds to the script of a free play world made in Zenith that nobody has joined yet
-- (client/scripts/menu/save_files.gd, first_player; docs/SAVES-IN-PLACE.md). Such a world has a character but no
-- player. Opened in Factorio, the first player gets that character with its things, where it stands or in the vehicle
-- it sits in, not a new one beside it. On a platform it stands beside the hub in the file (save_back.lua) and gets into
-- it, as Factorio has a player there. On a server with the bridge, the bridge does this itself.
-- zenith:begin (added by Zenith: its character goes to the first player)
do
  local zenith = { unit = $UNIT, x = $X, y = $Y, surface = $SURFACE }
  -- Somebody in a vehicle isn't among a surface's entities; the vehicle knows them.
  local vehicles = { "car", "spider-vehicle", "locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon" }

  local function its_character(surface)
    for _, c in pairs(surface.find_entities_filtered({ type = "character", position = { zenith.x, zenith.y }, radius = 3 })) do
      if c.unit_number == zenith.unit then
        return c
      end
    end
    for _, v in pairs(surface.find_entities_filtered({ type = vehicles })) do
      for _, seat in pairs({ "get_driver", "get_passenger" }) do
        local ok, c = pcall(function() return v[seat]() end)
        if ok and c and c.object_name == "LuaEntity" and c.unit_number == zenith.unit then
          return c
        end
      end
    end
  end

  local function into_hub(c, surface)
    local pod
    pcall(function()
      local hub = surface.platform and surface.platform.hub
      if not hub or c.hub then
        return
      end
      pod = hub.create_cargo_pod()
      pod.set_passenger(c)
      pod.cargo_pod_destination = { type = defines.cargo_destination.station, station = hub }
      pod.force_finish_ascending()
      pod.force_finish_descending()
    end)
    if pod and pod.valid and not (c.hub or c.cargo_pod) then
      pod.destroy()
    end
  end

  -- True once the player is that character; only then is the new one they came with taken away.
  local function give(player, c, surface)
    local fresh, from, at = player.character, player.physical_surface, player.physical_position
    local ok, err = pcall(function()
      if from.index ~= surface.index then
        assert(player.teleport(c.position, surface), "the player couldn't be moved to " .. surface.name)
      end
      player.set_controller({ type = defines.controllers.character, character = c })
    end)
    if player.character == c then
      if fresh and fresh.valid and fresh ~= c then
        fresh.destroy()
      end
      return true
    end
    log("Zenith: the world's character wasn't given to its first player: " .. (ok and "they have another" or tostring(err)))
    if player.physical_surface_index ~= from.index then
      pcall(player.teleport, at, from)
    end
    return false
  end

  -- Once a world: whoever joins later has nothing to do with it.
  local function say(player, what)
    if not storage.zenith_said then
      storage.zenith_said = true
      player.print("Zenith: the character this world was played with " .. what .. ", so you start with a new one. To get its things, open the world in Zenith before you save over it here.")
    end
  end

  require("event_handler").add_lib({
    events = {
      [defines.events.on_player_created] = function(event)
        if storage.zenith_given or (script.active_mods["factorio-3d-bridge"] and game.is_multiplayer()) then
          return
        end
        local player, surface = game.get_player(event.player_index), game.get_surface(zenith.surface)
        if not player then
          return
        end
        local c = surface and its_character(surface)
        if not c then
          say(player, "wasn't found")
          return
        end
        if c.player then
          return
        end
        if player.controller_type == defines.controllers.cutscene then
          player.exit_cutscene()
        end
        if give(player, c, surface) then
          storage.zenith_given = true
          into_hub(c, surface)
        else
          say(player, "couldn't be given to you")
        end
      end,
    },
  })
end
-- zenith:end
