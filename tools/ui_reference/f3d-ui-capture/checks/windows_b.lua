-- Checks 7-12 of U9: warning icons, the icon selector, the editor entities' windows, mod settings,
-- mining refusals. Player management needs a second real player: no step here.

local status_names = {}
for k, v in pairs(defines.entity_status) do status_names[v] = k end

local function status_of(e)
	if not (e and e.valid) then return "gone" end
	return status_names[e.status] or tostring(e.status)
end

local function facts_of(ctx)
	local out = {}
	for label, e in pairs(ctx.made or {}) do
		out[label] = {name = e.valid and e.name, status = status_of(e), at = e.valid and {e.position.x, e.position.y}}
		if e.valid and e.prototype.electric_energy_source_prototype then
			out[label].plugged = e.is_connected_to_electric_network()
		end
	end
	out.failed = ctx.failed
	return out
end

local function maker(surface, force, ctx)
	ctx.made, ctx.failed = {}, {}
	return function(label, name, x, y, extra)
		local spec = {name = name, position = {x, y}, force = force, raise_built = false}
		for k, v in pairs(extra or {}) do spec[k] = v end
		local ok, e = pcall(surface.create_entity, spec)
		if ok and e then
			ctx.made[label] = e
			return e
		end
		ctx.failed[#ctx.failed + 1] = label .. ": " .. tostring(e)
	end
end

local function tiles(surface, name, x1, y1, x2, y2)
	for _, e in pairs(surface.find_entities_filtered{area = {{x1, y1}, {x2, y2}}}) do
		if e.type ~= "character" then e.destroy() end
	end
	local t = {}
	for x = x1, x2 - 1 do
		for y = y1, y2 - 1 do t[#t + 1] = {name = name, position = {x, y}} end
	end
	surface.set_tiles(t)
end

-- A power source and poles along a row (power = false scenes have no global network).
local function grid(surface, force, x1, x2, y, production)
	local e = surface.create_entity{name = "electric-energy-interface", position = {x1 - 3, y}, force = force}
	if production then
		e.power_production, e.electric_buffer_size, e.energy = production, 1000, 0
	else
		e.power_production, e.electric_buffer_size, e.energy = 1e9, 1e10, 1e10
	end
	for x = x1, x2, 14 do surface.create_entity{name = "substation", position = {x, y}, force = force} end
end

-- the alert icons blink: a short series catches them shown and hidden
local function blink(name, at, zoom, wait, run)
	return {name = name, at = at, zoom = zoom, alt = true, wait = wait, run = run,
		series = {count = 3, every = 13, size = {1920, 1080}}}
end

return function(api)
	-- Row 54. Top row: fuel and ammo kinds. Middle: power. Bottom: fluids, ore, roboport.
	api.scene("windows_b_icons", {
		power = false,
		build = function(surface, force)
			local ctx = {}
			local make = maker(surface, force, ctx)
			tiles(surface, "grass-1", -32, -20, 32, 32)
			grid(surface, force, -14, 14, -2)
			for _, r in pairs({"nutrients-from-spoilage", "sulfur"}) do force.recipes[r].enabled = true end
			make("no_ammo", "gun-turret", -15, -8)
			make("no_fuel", "stone-furnace", -10, -8)
			make("no_nutrients", "biochamber", -4, -8, {recipe = "nutrients-from-spoilage"})
			make("no_food", "captive-biter-spawner", 3, -8)
			surface.create_entity{name = "iron-ore", position = {10.5, -7.5}, amount = 1000}
			make("burner_drill_no_fuel", "burner-mining-drill", 10, -8)
			make("no_minable", "electric-mining-drill", -13.5, 2.5)
			make("missing_fluid", "chemical-plant", -7.5, 2.5, {recipe = "sulfur"})
			make("turret_no_fluid", "flamethrower-turret", -2, 2)
			make("roboport", "roboport", 5, 3)
			for x = 12, 13 do
				for y = 2, 3 do surface.create_entity{name = "uranium-ore", position = {x + 0.5, y + 0.5}, amount = 1000} end
			end
			make("drill_no_acid", "electric-mining-drill", 12.5, 2.5)
			-- outside every pole, and on a starved network of its own
			make("unplugged", "assembling-machine-2", -0.5, 11.5, {recipe = "iron-gear-wheel"})
			grid(surface, force, 14, 14, 22, 100)
			local low = make("low_power", "assembling-machine-2", 16.5, 18.5, {recipe = "iron-gear-wheel"})
			if low then low.insert{name = "iron-plate", count = 50} end
			return ctx
		end,
		facts = facts_of,
		shots = {
			blink("all", {0, 5}, 1.1, 120, function(ctx)
				local r = ctx.made.roboport
				if r and r.valid then r.energy = 0 end
			end),
		},
	})

	-- A pipeline longer than the extent limit. Which piece gets the icon: see the picture.
	api.scene("windows_b_pipeline", {
		power = false, size = 448,
		build = function(surface, force)
			local ctx = {}
			local make = maker(surface, force, ctx)
			tiles(surface, "grass-1", -200, -4, 180, 4)
			for x = -180, 160 do make("p" .. x, "pipe", x + 0.5, 0.5) end
			return ctx
		end,
		facts = function(ctx)
			local out, n = {}, 0
			for _, label in ipairs({"p-180", "p-10", "p160"}) do out[label] = status_of(ctx.made[label]) end
			for _, e in pairs(ctx.made) do
				if status_of(e) == "pipeline_overextended" then n = n + 1 end
			end
			out.overextended = n
			return out
		end,
		shots = {blink("over", {-10, 0.5}, 2, 90)},
	})

	api.scene("windows_b_frozen", {
		power = false, planet = "aquilo",
		build = function(surface, force)
			local ctx = {}
			local make = maker(surface, force, ctx)
			tiles(surface, "snow-flat", -24, -14, 24, 14)
			grid(surface, force, -14, 14, -2)
			make("assembler", "assembling-machine-2", -8.5, 2.5, {recipe = "iron-gear-wheel"})
			local furnace = make("furnace", "stone-furnace", -3, 2)
			if furnace then
				-- a burner does not freeze: this one stays working
				furnace.insert{name = "coal", count = 5}
				furnace.insert{name = "iron-ore", count = 5}
			end
			make("inserter", "inserter", 1.5, 2.5)
			make("belt", "transport-belt", 4.5, 2.5)
			make("chemical", "chemical-plant", 8.5, 2.5)
			return ctx
		end,
		facts = facts_of,
		shots = {blink("frozen", {0, 1}, 2, 120)},
	})

	-- Two lightning pictures exist (endangered-by-lightning and -red); neither has a status. A rod
	-- covers the left machines only. Day and night, in case the icon follows the storm.
	api.scene("windows_b_lightning", {
		power = false, planet = "fulgora",
		build = function(surface, force)
			local ctx = {}
			local make = maker(surface, force, ctx)
			tiles(surface, "fulgoran-rock", -48, -18, 48, 18)
			grid(surface, force, -14, 28, -2)
			make("rod", "lightning-rod", -16, 3)
			make("covered", "assembling-machine-2", -11.5, 3.5, {recipe = "iron-gear-wheel"})
			make("bare_assembler", "assembling-machine-2", 8.5, 3.5, {recipe = "iron-gear-wheel"})
			make("bare_chest", "steel-chest", 13.5, 3.5)
			make("bare_accumulator", "accumulator", 17, 3)
			return ctx
		end,
		facts = facts_of,
		shots = {
			{name = "day", at = {0, 1}, zoom = 1.4, alt = true, daytime = 0, wait = 120},
			blink("night", {0, 1}, 1.4, 240, function(ctx) ctx.surface.freeze_daytime, ctx.surface.daytime = true, 0.5 end),
		},
	})

	-- Row 55. The game's own selector, opened on a text field at a known spot (frame at 600,300,
	-- field 400 wide). The built-in windows themselves are control.lua's entity_programmable_speaker,
	-- entity_display_panel, entity_arithmetic_combinator, entity_train_stop, entity_locomotive,
	-- blueprint and chat_open steps: run those names with --only as well.
	api.hover("windows_b_selector", 300, function(p)
		api.character_of(p)
		if p.gui.screen.f3d_b_box then p.gui.screen.f3d_b_box.destroy() end
		local frame = p.gui.screen.add{type = "frame", name = "f3d_b_box"}
		frame.style.padding = 0
		local field = frame.add{type = "textfield", icon_selector = true}
		field.style.width = 400
		frame.location = {600, 300}
		p.opened = frame
		-- Esc only unselects the frame; this takes it away before the next step's pictures
		script.on_event(defines.events.on_gui_closed, function(ev)
			if ev.element and ev.element.valid and ev.element.name == "f3d_b_box" then ev.element.destroy() end
		end)
		return {{"wait", 0.5}, {"move", 800, 314}, {"click", "left"}, {"wait", 0.6}, {"grab", "acc_windows_b_selector_field"},
			{"move", 986, 314}, {"wait", 0.8}, {"grab", "acc_windows_b_selector_button"}, {"click", "left"}, {"wait", 1.2},
			{"grab", "acc_windows_b_selector_open"}, {"key", "escape"}, {"wait", 0.4}, {"key", "escape"}, {"wait", 0.4}}
	end)

	api.step("acc_windows_b_speaker", function(p)
		local res = api.open_entity(p, "programmable-speaker", function(e)
			e.alert_parameters = {show_alert = true, show_on_map = true, alert_message = "Alert text",
				icon_signal_id = {type = "item", name = "iron-plate"}}
		end, {fresh = true})
		return res
	end, {}, true)

	-- Row 56. Each window as Factorio opens it.
	local function open(label, name, prep)
		api.step("acc_windows_b_open_" .. label, function(p)
			return api.open_entity(p, name, prep, {fresh = true})
		end, {}, true)
	end
	open("loader", "loader", function(e) e.set_filter(1, "iron-plate") end)
	open("infinity_chest", "infinity-chest", function(e)
		e.set_infinity_container_filter(1, {index = 1, name = "iron-plate", count = 100, mode = "exactly"})
		e.remove_unfiltered_items = true
	end)
	open("infinity_pipe", "infinity-pipe", function(e)
		e.set_infinity_pipe_filter{name = "water", percentage = 0.5, mode = "at-least"}
	end)
	open("linked_chest", "linked-chest", function(e) e.link_id = 7 end)
	open("energy_interface", "electric-energy-interface", function(e)
		e.power_production, e.power_usage, e.electric_buffer_size = 500000, 100000, 1e7
	end)

	-- Row 57. Needs a mod with all three kinds of setting in the window run: the bridge mod has them,
	-- and capture.py's mod list must include it. The /sc runs twice (the first one only warns).
	api.hover("windows_b_mod_settings", 600, function(p)
		if not prototypes.mod_setting["f3d-surface"] then error("load factorio-3d-bridge for this step") end
		api.character_of(p)
		local a = {{"move", 960, 300}, {"wait", 0.5}}
		local function add(...) for _, x in ipairs({...}) do a[#a + 1] = x end end
		for _ = 1, 2 do
			add({"key", "grave"}, {"wait", 0.4}, {"type", "/sc settings.global['f3d-mover-interval']="},
				{"hold", "shift"}, {"type", "["}, {"release", "shift"}, {"type", "value=7"},
				{"hold", "shift"}, {"type", "]"}, {"release", "shift"}, {"key", "enter"}, {"wait", 0.8})
		end
		add({"grab", "acc_windows_b_mod_settings_console"}, {"key", "escape"}, {"wait", 1.0}, {"move", 959, 640}, {"wait", 0.5},
			{"click", "left"}, {"wait", 1.2}, {"grab", "acc_windows_b_mod_settings_list"}, {"move", 959, 667}, {"wait", 0.3},
			{"click", "left"}, {"wait", 1.5}, {"grab", "acc_windows_b_mod_settings_first"},
			{"key", "escape"}, {"wait", 0.6}, {"key", "escape"}, {"wait", 0.6}, {"key", "escape"}, {"wait", 0.6})
		return a
	end)

	-- Row 58. Out of reach: a reactor up and to the right of the character, the mouse held on it, so
	-- text at the mouse, at the entity and at the top centre are all apart.
	api.hover("windows_b_mining_reach", 300, function(p)
		local c = api.character_of(p)
		local lab = api.lab()
		local at = lab.find_non_colliding_position("character", {200, 200}, 30, 1)
		p.teleport(at, lab)
		c = p.character
		local e = lab.create_entity{name = "nuclear-reactor", position = {c.position.x + 12, c.position.y - 8}, force = p.force}
		p.zoom = 1
		local x, y = api.screen_of(p, e.position)
		log("[f3d-ui-capture] reach: character " .. serpent.line(c.position) .. " target " .. serpent.line(e.position))
		return {{"move", x + 20, y + 20}, {"wait", 0.6}, {"down", "right"}, {"wait", 0.35},
			{"grab", "acc_windows_b_mining_reach"}, {"up", "right"}, {"wait", 0.5}}
	end)

	-- Inventory full: every slot holds a full stack of something else, then a chest next to the
	-- character is mined.
	api.hover("windows_b_mining_full", 400, function(p)
		api.character_of(p)
		local lab = api.lab()
		local at = lab.find_non_colliding_position("character", {232, 200}, 30, 1)
		p.teleport(at, lab)
		local c = p.character
		local inv = c.get_main_inventory()
		inv.clear()
		for i = 1, #inv do inv[i].set_stack{name = "iron-plate", count = 100} end
		local e = lab.create_entity{name = "wooden-chest", position = {c.position.x + 2, c.position.y}, force = p.force}
		p.zoom = 1
		local x, y = api.screen_of(p, e.position)
		return {{"move", x, y}, {"wait", 0.6}, {"down", "right"}, {"wait", 0.7}, {"grab", "acc_windows_b_mining_full"},
			{"wait", 0.5}, {"grab", "acc_windows_b_mining_full_later"}, {"up", "right"}, {"wait", 0.5}}
	end)

	-- Row 56 without a window: the five build, and what the loader's filters are.
	api.scene("windows_b_editor", {
		build = function(surface, force)
			local ctx = {}
			local make = maker(surface, force, ctx)
			make("loader", "loader", 0.5, 0)
			make("infinity_chest", "infinity-chest", 3.5, 0.5)
			make("infinity_pipe", "infinity-pipe", 6.5, 0.5)
			make("linked_chest", "linked-chest", 9.5, 0.5)
			make("energy_interface", "electric-energy-interface", 13, 1)
			return ctx
		end,
		facts = function(ctx)
			local out = facts_of(ctx)
			local l = ctx.made.loader
			if l then out.loader.filter_slots, out.loader.filter_mode = l.filter_slot_count, l.loader_filter_mode end
			return out
		end,
	})
end
