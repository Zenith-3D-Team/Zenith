-- Plan section A6, rows 24 to 31: the mouse and key checks. All are hover steps (hover.py
-- --only acc_building). Each logs the game's state whenever it changes, to the log and to
-- script-output/ui_reference/acc_building.txt, so the answer does not rest on a picture.
-- The scenes below only let probe.py prove the builders work on a headless server.

return function(api)
	local watch -- {name, fn, last, till}
	local said  -- its last text, also after its end
	script.on_nth_tick(17, function()
		if not watch then return end
		if game.tick > watch.till then watch = nil return end
		local ok, text = pcall(watch.fn)
		text = tostring(text)
		if text == watch.last then return end
		watch.last, said = text, text
		local line = "[acc_building] " .. watch.name .. " @" .. game.tick .. " " .. text
		log(line)
		helpers.write_file(api.out .. "acc_building.txt", line .. "\n", true)
	end)

	-- --- builders: entities round {0, 0}, no player needed ------------------------------
	local function put(s, name, x, y, more)
		local spec = {name = name, position = {x, y}, force = "player"}
		for k, v in pairs(more or {}) do spec[k] = v end
		return s.create_entity(spec) or error("could not place " .. name .. " at " .. x .. "," .. y)
	end

	local B = {}
	function B.paste(s)
		for _, at in pairs({{-7.5, -1.5}, {-6.5, -1.5}, {-7.5, -0.5}, {-6.5, -0.5}}) do put(s, "iron-chest", at[1], at[2]) end
		return {}
	end
	function B.resource(s)
		for x = -6, -4 do for y = -3, -1 do
			s.create_entity{name = "iron-ore", position = {x + 0.5, y + 0.5}, amount = 1000}
		end end
		s.create_entity{name = "crude-oil", position = {5.5, -1.5}, amount = 300000}
		return {}
	end
	function B.ground(s)
		for _, it in pairs({{"iron-plate", -4}, {"transport-belt", 4}}) do
			put(s, "item-on-ground", it[2] + 0.5, -1.5, {stack = {name = it[1], count = 1}})
		end
		return {}
	end
	function B.machines(s)
		put(s, "assembling-machine-2", -5.5, -2.5)
		put(s, "inserter", -3.5, -2.5)
		put(s, "iron-chest", -2.5, -2.5)
		return {}
	end
	function B.windows(s)
		for y = -5, -5 do for x = -7, 7, 2 do put(s, "straight-rail", x, y, {direction = defines.direction.east}) end end
		local stop = put(s, "train-stop", 1, -3, {direction = defines.direction.east})
		stop.backer_name = "Before"
		return {stop = stop}
	end
	function B.decon(s)
		local tiles = {}
		for x = -5, 4 do for y = -4, -2 do tiles[#tiles + 1] = {name = "concrete", position = {x, y}} end end
		s.set_tiles(tiles)
		for _, t in pairs(tiles) do s.set_hidden_tile(t.position, "landfill") end
		put(s, "tree-01", -3.5, -2.5, {force = "neutral"})
		put(s, "tree-01", -1.5, -3.5, {force = "neutral"})
		put(s, "transport-belt", 0.5, -2.5)
		put(s, "transport-belt", 1.5, -2.5)
		put(s, "entity-ghost", 3.5, -2.5, {inner_name = "iron-chest"})
		return {}
	end
	function B.upgrade(s)
		for x = -4, -1 do put(s, "transport-belt", x + 0.5, -2.5, {direction = defines.direction.east}) end
		return {}
	end
	function B.tank(s)
		local tank = put(s, "tank", 0, -3)
		tank.insert{name = "nuclear-fuel", count = 1}
		local ammo = tank.get_inventory(defines.inventory.car_ammo)
		ammo[1].set_stack{name = "cannon-shell", count = 50}
		ammo[2].set_stack{name = "firearm-magazine", count = 50}
		ammo[3].set_stack{name = "flamethrower-ammo", count = 50}
		return {tank = tank}
	end
	function B.wire(s)
		local poles = {}
		for i, x in pairs({-5.5, -0.5, 4.5}) do poles[i] = put(s, "medium-electric-pole", x, -2.5, {auto_connect = false}) end
		return {poles = poles}
	end
	function B.artillery(s)
		local turret = put(s, "artillery-turret", -1.5, -4.5)
		turret.insert{name = "artillery-shell", count = 5}
		return {turret = turret}
	end

	for name, build in pairs(B) do
		api.scene("building_" .. name, {power = false, size = 128, build = function(s) return build(s) end,
			facts = function(ctx)
				local out = {}
				for _, e in pairs(ctx.surface.find_entities()) do out[e.name] = (out[e.name] or 0) + 1 end
				return out
			end})
	end

	-- --- the player's side --------------------------------------------------------------
	-- A new flat grass surface with the builder's things, the character in the middle, an empty
	-- hand and an empty inventory, zoom 1.
	local function stage(p, name, build, planet)
		api.character_of(p)
		local s
		if planet then
			s = game.planets[planet].surface or game.planets[planet].create_surface()
		else
			s = game.surfaces["f3d-acc-" .. name] or game.create_surface("f3d-acc-" .. name, {
				width = 512, height = 512, seed = 1, peaceful_mode = true, default_enable_all_autoplace_controls = false,
				autoplace_settings = {
					tile = {treat_missing_as_default = false, settings = {["grass-1"] = {}}},
					entity = {treat_missing_as_default = false, settings = {}},
					decorative = {treat_missing_as_default = false, settings = {}},
				},
			})
			s.always_day = true
		end
		s.request_to_generate_chunks({0, 0}, 4)
		s.force_generate_chunk_requests()
		local ctx = build and build(s) or {}
		p.teleport({0, 1.5}, s)
		p.clear_cursor()
		p.character.get_main_inventory().clear()
		p.zoom = 1
		p.force.chart(s, {{-128, -128}, {128, 128}})
		ctx.surface = s
		return ctx
	end

	local function hand(p)
		local c = p.cursor_stack
		local out = "empty"
		if c and c.valid_for_read then
			out = c.name .. "x" .. c.count
			if c.is_blueprint and c.is_blueprint_setup() then out = out .. " setup(" .. #(c.get_blueprint_entities() or {}) .. ")" end
		end
		local g = p.cursor_ghost
		if g then out = out .. " ghost:" .. (type(g.name) == "string" and g.name or g.name.name) end
		return "hand=" .. out
	end

	local function listing(s)
		local out = {}
		for _, e in pairs(s.find_entities_filtered{area = {{-20, -20}, {20, 20}}}) do
			if e.type ~= "character" then
				local t = e.name
				if e.type == "entity-ghost" or e.type == "tile-ghost" then t = t .. "(" .. e.ghost_name .. ")" end
				if e.to_be_deconstructed() then t = t .. "!decon" end
				if e.to_be_upgraded() then t = t .. "!up>" .. e.get_upgrade_target().name end
				out[#out + 1] = t .. "@" .. e.position.x .. "," .. e.position.y
			end
		end
		table.sort(out)
		return table.concat(out, " ")
	end

	local function start(name, p, fn)
		said = nil
		watch = {name = name, till = game.tick + 4200, fn = function()
			return hand(p) .. " opened=" .. tostring(p.opened_gui_type) .. " " .. fn()
		end}
	end

	-- GUI pixels of a map position (zoom 1)
	local function at(p, x, y) return api.screen_of(p, {x = x, y = y}) end
	local function add(a, ...) for _, v in pairs({...}) do a[#a + 1] = v end end
	local function move(a, p, x, y) local sx, sy = at(p, x, y) add(a, {"move", sx, sy}, {"wait", 0.4}) end
	local function press(a, ctrl, key)
		if ctrl then add(a, {"hold", ctrl}) end
		add(a, {"key", key})
		if ctrl then add(a, {"release", ctrl}) end
		add(a, {"wait", 0.8})
	end
	local function drag(a, p, x1, y1, x2, y2, grab)
		move(a, p, x1, y1)
		add(a, {"down", "left"}, {"wait", 0.2})
		for i = 1, 4 do move(a, p, x1 + (x2 - x1) * i / 4, y1 + (y2 - y1) * i / 4) end
		if grab then add(a, {"wait", 0.8}, {"grab", grab}) end
		add(a, {"up", "left"}, {"wait", 0.8})
	end

	api.said = function() return said end
	-- for the areas after this one (owed.lua)
	api.flat, api.watch, api.listing = stage, start, listing
	api.keys = {add = add, move = move, press = press, drag = drag}

	-- Row 24: Ctrl+C a 2x2 of chests, Ctrl+V, drag three widths to the right, then Ctrl+Z twice.
	api.hover("building_paste_drag", 300, function(p)
		local ctx = stage(p, "paste", B.paste)
		start("paste_drag", p, function() return listing(ctx.surface) end)
		local a = {}
		press(a, "ctrl", "c")
		drag(a, p, -7.9, -1.9, -6.1, -0.1)
		press(a, nil, "q")
		press(a, "ctrl", "v")
		drag(a, p, -2, -1, 4, -1, "acc_building_paste_drag_held")
		add(a, {"grab", "acc_building_paste_drag_done"})
		press(a, nil, "q")
		press(a, "ctrl", "z")
		add(a, {"grab", "acc_building_paste_undo1"})
		press(a, "ctrl", "z")
		return a
	end)

	-- Rows 25 and 26: Q over ore, crude oil and items on the ground, with and without stock.
	local function pipette_step(name, build, spots, stock)
		api.hover("building_" .. name, 250, function(p)
			local ctx = stage(p, name, build)
			for _, n in pairs(stock) do p.character.insert{name = n, count = 5} end
			start(name, p, function() return "selected=" .. tostring(p.selected and p.selected.name) end)
			local a = {}
			for i, spot in ipairs(spots) do
				move(a, p, spot[1], spot[2])
				add(a, {"wait", 0.5}, {"key", "q"}, {"wait", 1.0}, {"grab", "acc_building_" .. name .. "_" .. i})
				press(a, nil, "q")
			end
			return a
		end)
	end
	local DRILLS = {"burner-mining-drill", "electric-mining-drill", "pumpjack"}
	pipette_step("q_resource_none", B.resource, {{-4.5, -1.5}, {5.5, -1.5}}, {})
	pipette_step("q_resource_owned", B.resource, {{-4.5, -1.5}, {5.5, -1.5}}, DRILLS)
	pipette_step("q_resource_burner", B.resource, {{-4.5, -1.5}}, {"burner-mining-drill"})
	pipette_step("q_ground_none", B.ground, {{-3.5, -1.5}, {4.5, -1.5}}, {})
	pipette_step("q_ground_owned", B.ground, {{-3.5, -1.5}, {4.5, -1.5}}, {"iron-plate", "transport-belt"})

	-- Row 28: Alt+B, drag over machines, confirm with E, then Q.
	api.hover("building_alt_b", 300, function(p)
		local ctx = stage(p, "altb", B.machines)
		start("alt_b", p, function()
			local inv = p.character.get_main_inventory()
			return "inventory_blueprints=" .. inv.get_item_count("blueprint")
		end)
		local a = {}
		press(a, "alt", "b")
		drag(a, p, -7.2, -4.2, -1.8, -1.2)
		add(a, {"wait", 0.8}, {"grab", "acc_building_alt_b_window"}, {"key", "e"}, {"wait", 1.2},
			{"grab", "acc_building_alt_b_confirmed"}, {"key", "q"}, {"wait", 1.0}, {"grab", "acc_building_alt_b_after_q"})
		return a
	end)

	-- Row 29: E in a text field and on a changed window. The click positions of the stop's rename
	-- pencil and of the field are estimates: look at the *_open picture if the name never changes.
	api.hover("building_e_train_stop", 300, function(p)
		local ctx = stage(p, "windows", B.windows)
		p.opened = ctx.stop
		start("e_train_stop", p, function() return "name=" .. ctx.stop.backer_name end)
		return {{"wait", 1.0}, {"grab", "acc_building_e_stop_open"}, {"move", 1075, 252}, {"wait", 0.8},
			{"grab", "acc_building_e_stop_pencil"}, {"click", "left"}, {"wait", 0.8}, {"type", "zz"},
			{"grab", "acc_building_e_stop_typed"}, {"key", "e"}, {"wait", 1.0}, {"grab", "acc_building_e_stop_after_e"},
			{"key", "escape"}, {"wait", 0.5}}
	end)
	-- A map tag clicked in the remote view: type, then E twice (the second with the field left).
	api.hover("building_e_map_tag", 300, function(p)
		local ctx = stage(p, "tag")
		local s = ctx.surface
		p.set_controller{type = defines.controllers.remote, position = {0, 0}, surface = s}
		p.zoom = 0.5
		start("e_map_tag", p, function()
			local t = p.force.find_chart_tags(s)[1]
			if not t then
				t = p.force.add_chart_tag(s, {position = {0, 0}, text = "Before", icon = {type = "item", name = "iron-plate"}})
			end
			return "tag=" .. tostring(t and t.text)
		end)
		return {{"wait", 2.5}, {"move", 960, 540}, {"wait", 0.8}, {"click", "left"}, {"wait", 1.0},
			{"grab", "acc_building_e_tag_open"}, {"type", "zz"}, {"wait", 0.4}, {"key", "e"}, {"wait", 1.0},
			{"grab", "acc_building_e_tag_after_e"}, {"move", 300, 300}, {"click", "left"}, {"wait", 0.5}, {"key", "e"},
			{"wait", 1.0}, {"grab", "acc_building_e_tag_after_e2"}, {"key", "escape"}, {"wait", 0.5}}
	end)

	-- Row 30: a trees-only planner dragged plain, with Shift and with Ctrl+Shift; then an unfiltered
	-- one with Ctrl+Shift (tiles and the tile under them). Grabbed with the button still down.
	local function planner_step(name, filtered, passes)
		api.hover("building_" .. name, 350, function(p)
			local ctx = stage(p, name, B.decon)
			local inv = p.character.get_main_inventory()
			inv[1].set_stack{name = "deconstruction-planner"}
			if filtered then inv[1].trees_and_rocks_only = true end
			p.cursor_stack.swap_stack(inv[1])
			start(name, p, function() return listing(ctx.surface) end)
			local a = {}
			for _, pass in ipairs(passes) do
				for _, k in ipairs(pass[2]) do add(a, {"hold", k}) end
				drag(a, p, -5.8, -4.8, 4.8, -1.2, "acc_building_" .. name .. "_" .. pass[1])
				for _, k in ipairs(pass[2]) do add(a, {"release", k}) end
				add(a, {"wait", 0.8}, {"grab", "acc_building_" .. name .. "_" .. pass[1] .. "_after"})
			end
			return a
		end)
	end
	planner_step("decon_trees", true, {{"plain", {}}, {"shift", {"shift"}}, {"ctrl_shift", {"ctrl", "shift"}}})
	planner_step("decon_all_super", false, {{"ctrl_shift", {"ctrl", "shift"}}})
	planner_step("decon_all_plain", false, {{"plain", {}}})

	-- Row 31a: Shift+click a held fast belt over a yellow one (owned, then not owned).
	local function upgrade_step(name, owned)
		api.hover("building_" .. name, 250, function(p)
			local ctx = stage(p, name, B.upgrade)
			if owned then
				p.cursor_stack.set_stack{name = "fast-transport-belt", count = 20}
			else
				p.cursor_ghost = "fast-transport-belt"
			end
			start(name, p, function() return listing(ctx.surface) end)
			local a = {}
			move(a, p, -2.5, -2.5)
			add(a, {"grab", "acc_building_" .. name .. "_over"}, {"hold", "shift"}, {"click", "left"},
				{"release", "shift"}, {"wait", 1.0}, {"grab", "acc_building_" .. name .. "_after"})
			return a
		end)
	end
	upgrade_step("shift_belt_owned", true)
	upgrade_step("shift_belt_ghost", false)

	-- Row 31b: in a tank with all three guns loaded, press C three times.
	api.hover("building_tank_c", 250, function(p)
		local ctx = stage(p, "tank", B.tank)
		ctx.tank.set_driver(p.character)
		start("tank_c", p, function() return "gun=" .. tostring(ctx.tank.selected_gun_index) end)
		local a = {{"wait", 1.0}, {"grab", "acc_building_tank_0"}}
		for i = 1, 3 do add(a, {"key", "c"}, {"wait", 0.8}, {"grab", "acc_building_tank_" .. i}) end
		return a
	end)

	-- Row 31d: red wire, click pole A, B, C.
	api.hover("building_wire_chain", 250, function(p)
		local ctx = stage(p, "wire", B.wire)
		p.cursor_stack.set_stack{name = "red-wire"}
		start("wire_chain", p, function()
			local out = {}
			for i, e in ipairs(ctx.poles) do
				local c = e.get_wire_connector(defines.wire_connector_id.circuit_red, true)
				local to = {}
				for _, w in pairs(c.connections) do
					for j, o in ipairs(ctx.poles) do if w.target.owner == o then to[#to + 1] = j end end
				end
				table.sort(to)
				out[#out + 1] = i .. "->" .. table.concat(to, "+")
			end
			return "red " .. table.concat(out, " ")
		end)
		local a = {}
		for i, x in ipairs({-5.5, -0.5, 4.5}) do
			move(a, p, x, -2.5)
			add(a, {"click", "left"}, {"wait", 0.8}, {"grab", "acc_building_wire_" .. i})
		end
		press(a, nil, "q")
		return a
	end)

	-- Row 27: the artillery remote clicked in the zoomed-out remote view, on a surface the
	-- character stands on and on another planet. A flare in the list means the click fired.
	local function artillery_step(name, planet)
		api.hover("building_" .. name, 300, function(p)
			local ctx = stage(p, name, B.artillery)
			local target = ctx
			if planet then
				local s = game.planets[planet].surface or game.planets[planet].create_surface()
				s.request_to_generate_chunks({0, 0}, 4)
				s.force_generate_chunk_requests()
				p.force.chart(s, {{-128, -128}, {128, 128}})
				for _, e in pairs(s.find_entities_filtered{area = {{-8, -10}, {6, 0}}}) do
					if e.type ~= "character" then e.destroy() end
				end
				target = B.artillery(s)
				target.surface = s
			end
			p.cursor_stack.set_stack{name = "artillery-targeting-remote"}
			p.set_controller{type = defines.controllers.remote, position = {0, 0}, surface = target.surface}
			p.zoom = 0.1
			start(name, p, function()
				local out = {}
				for _, f in pairs(target.surface.find_entities_filtered{type = "artillery-flare"}) do
					out[#out + 1] = f.position.x .. "," .. f.position.y
				end
				return "on=" .. p.surface.name .. " flares=" .. table.concat(out, " ") .. " shells=" ..
					target.turret.get_item_count("artillery-shell")
			end)
			return {{"wait", 3.0}, {"move", 1200, 540}, {"wait", 1.4}, {"grab", "acc_building_" .. name .. "_aim"},
				{"click", "left"}, {"wait", 2.0}, {"grab", "acc_building_" .. name .. "_clicked"}}
		end)
	end
	artillery_step("artillery_map")
	artillery_step("artillery_other", "vulcanus")
end
