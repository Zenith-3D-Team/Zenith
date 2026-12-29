-- The scenes and mouse steps the build cards of "Closer to Factorio" still owe a look, where the other files had none
-- (tools/look/closer_points.py says which question each answers). The same names run in Factorio alone (tools/ui_reference/look_run.py)
-- and, by tools/look/closer_looks.py, in Zenith on a server.

return function(api)
	local red, green = defines.wire_connector_id.circuit_red, defines.wire_connector_id.circuit_green
	local copper = defines.wire_connector_id.pole_copper
	local east, west, north, south = defines.direction.east, defines.direction.west, defines.direction.north, defines.direction.south
	local add, press, drag, move = api.keys.add, api.keys.press, api.keys.drag, api.keys.move
	local flat, watch, listing = api.flat, api.watch, api.listing

	local function put(s, name, x, y, more)
		local spec = {name = name, position = {x, y}, force = "player"}
		for k, v in pairs(more or {}) do spec[k] = v end
		return s.create_entity(spec) or error("could not place " .. name .. " at " .. x .. "," .. y)
	end
	local function tiles(s, name, x1, y1, x2, y2)
		local t = {}
		for x = x1, x2 do for y = y1, y2 do t[#t + 1] = {name = name, position = {x, y}} end end
		s.set_tiles(t)
	end
	local function clear(s, r)
		for _, e in pairs(s.find_entities_filtered{area = {{-r, -r}, {r, r}}}) do
			if e.valid and e.type ~= "character" then e.destroy() end
		end
	end
	local function join(a, ida, b, idb) return a.get_wire_connector(ida, true).connect_to(b.get_wire_connector(idb, true), false) end
	local function counted(s)
		local out = {}
		for _, e in pairs(s.find_entities()) do if e.type ~= "character" then out[e.name] = (out[e.name] or 0) + 1 end end
		return out
	end
	local function count_facts(ctx) return counted(ctx.surface) end

	-- --- paste, flips, the pipette on ground ---------------------------------------------------

	-- Three belts copied, then pasted over trees plain and with Shift, over a chest with Ctrl+Shift, and where one of the
	-- three places is taken by a tree.
	api.hover("owed_paste_over", 300, function(p)
		local ctx = flat(p, "paste_over", function(s)
			for x = -8.5, -6.5 do put(s, "transport-belt", x, -1.5, {direction = east}) end
			for _, x in pairs({-0.5, 0.5, 1.5, 5.5, 6.5, 7.5}) do put(s, "tree-01", x, -5.5, {force = "neutral"}) end
			put(s, "iron-chest", 0.5, 5.5)
			put(s, "tree-01", 7.5, 5.5, {force = "neutral"})
			return {}
		end)
		p.character.insert{name = "transport-belt", count = 20}
		watch("paste_over", p, function() return listing(ctx.surface) end)
		local a = {}
		press(a, "ctrl", "c")
		drag(a, p, -8.9, -1.9, -6.1, -1.1)
		press(a, nil, "q")
		press(a, "ctrl", "v")
		for _, t in ipairs({{"plain", 0.5, -5.5}, {"shift", 6.5, -5.5, "shift"}, {"ctrl_shift", 0.5, 5.5, "ctrl", "shift"}, {"one_blocked", 7.5, 5.5}}) do
			move(a, p, t[2], t[3])
			add(a, {"grab", "acc_owed_paste_" .. t[1] .. "_over"})
			for i = 4, 5 do if t[i] then add(a, {"hold", t[i]}) end end
			add(a, {"wait", 0.3}, {"grab", "acc_owed_paste_" .. t[1] .. "_held"}, {"click", "left"})
			for i = 5, 4, -1 do if t[i] then add(a, {"release", t[i]}) end end
			add(a, {"wait", 0.8}, {"grab", "acc_owed_paste_" .. t[1] .. "_after"})
		end
		press(a, nil, "q")
		return a
	end)

	-- An L of belts copied, pasted flipped with H, then with V as well.
	api.hover("owed_paste_flip", 300, function(p)
		local ctx = flat(p, "paste_flip", function(s)
			for x = -8.5, -7.5 do put(s, "transport-belt", x, -2.5, {direction = east}) end
			for y = -2.5, -0.5 do put(s, "transport-belt", -6.5, y, {direction = south}) end
			return {}
		end)
		p.character.insert{name = "transport-belt", count = 20}
		watch("paste_flip", p, function() return listing(ctx.surface) end)
		local a = {}
		press(a, "ctrl", "c")
		drag(a, p, -8.9, -2.9, -6.1, -0.1)
		press(a, nil, "q")
		press(a, "ctrl", "v")
		for i, k in ipairs({"h", "v"}) do
			move(a, p, -6.5 + i * 6, -4.5)
			press(a, nil, k)
			add(a, {"grab", "acc_owed_flip_" .. k .. "_over"}, {"click", "left"}, {"wait", 0.8}, {"grab", "acc_owed_flip_" .. k .. "_after"})
		end
		press(a, nil, "q")
		return a
	end)

	local GROUND = {{"stone_path", "stone-path", -8}, {"concrete", "concrete", -4}, {"hazard_left", "hazard-concrete-left", 0},
		{"hazard_right", "hazard-concrete-right", 4}, {"water", "water", 8}, {"lava", "lava", 12}, {"oil", "oil-ocean-deep", -12}}
	local function grounds(s)
		for _, g in ipairs(GROUND) do if prototypes.tile[g[2]] then tiles(s, g[2], g[3] - 1, -5, g[3] + 1, -3) end end
		return {}
	end
	api.scene("owed_grounds", {power = false, build = function(s) return grounds(s) end, facts = function(ctx)
		local out = {}
		for _, g in ipairs(GROUND) do out[g[1]] = ctx.surface.get_tile(g[3], -4).name end
		return out
	end})
	api.hover("owed_q_ground", 300, function(p)
		flat(p, "q_ground", grounds)
		for _, n in pairs({"stone-brick", "concrete", "hazard-concrete", "landfill", "transport-belt"}) do p.character.insert{name = n, count = 20} end
		watch("q_ground", p, function() return "at " .. tostring(p.selected and p.selected.name) end)
		local a = {}
		for _, g in ipairs(GROUND) do
			if prototypes.tile[g[2]] then
				move(a, p, g[3] + 0.5, -3.5)
				add(a, {"key", "q"}, {"wait", 0.7}, {"grab", "acc_owed_q_" .. g[1]})
				press(a, nil, "q")
			end
		end
		return a
	end)
	-- a belt in the hand, then Q over concrete: is the hand emptied, or does the concrete come?
	api.hover("owed_q_ground_hand", 200, function(p)
		flat(p, "q_ground_hand", grounds)
		p.character.insert{name = "concrete", count = 20}
		p.cursor_stack.set_stack{name = "transport-belt", count = 20}
		watch("q_ground_hand", p, function() return "" end)
		local a = {}
		move(a, p, -3.5, -3.5)
		add(a, {"grab", "acc_owed_q_hand_before"}, {"key", "q"}, {"wait", 0.8}, {"grab", "acc_owed_q_hand_after"})
		press(a, nil, "q")
		return a
	end)

	-- Keys whose windows can be told from a picture.
	-- (one step a key: a new step closes what is open, Escape would open the game's menu where nothing is)
	for _, k in ipairs({"o", "f1", "f2", "f3"}) do
		api.hover("owed_key_" .. k, 200, function(p)
			flat(p, "keys")
			watch("key_" .. k, p, function() return "" end)
			return {{"move", 960, 300}, {"wait", 0.3}, {"key", k}, {"wait", 0.8}, {"grab", "acc_owed_key_" .. k}, {"key", k}, {"wait", 0.8},
				{"grab", "acc_owed_key_" .. k .. "_again"}}
		end)
	end

	-- A third technology that needs the first, dragged before it: the refusal's words.
	api.hover("owed_queue_prereq", 300, function(p)
		api.character_of(p)
		local f = p.force
		f.research_queue = {}
		local function known(t)
			for _, pre in pairs(t.prerequisites) do known(pre) pre.researched = true end
		end
		for _, n in ipairs({"logistics", "logistics-2"}) do
			known(f.technologies[n])
			f.technologies[n].researched = false
		end
		f.technologies["logistics"].researched = false
		for _, n in ipairs({"logistics", "logistics-2"}) do f.add_research(n) end
		p.open_technology_gui("logistics")
		local a = {{"move", 960, 1050}, {"wait", 1.2}, {"grab", "acc_owed_prereq_before"}}
		for i, y in ipairs({48, 132}) do
			add(a, {"move", 140, y}, {"wait", 0.5}, {"down", "left"}, {"wait", 0.2}, {"move", 100, y}, {"wait", 0.1}, {"move", 56, y}, {"wait", 0.8},
				{"grab", "acc_owed_prereq_drag" .. i}, {"up", "left"}, {"wait", 0.5}, {"grab", "acc_owed_prereq_after" .. i})
		end
		add(a, {"key", "escape"})
		return a
	end)

	-- --- boarding, the remote past the explored ground, a platform's end ------------------------------

	-- Enter is pressed again and again while the character stands ever further from a vehicle's box, half a tile more each time it
	-- got in; 1.2 seconds without getting in ends that side. What is noted: the last distance that boarded.
	local BOARD = {{"car side", "car", 1, 0}, {"car end", "car", 0, -1}, {"tank side", "tank", 1, 0}, {"locomotive side", "locomotive", 0, 1},
		{"locomotive end", "locomotive", 1, 0}, {"wagon side", "cargo-wagon", 0, 1}, {"spidertron", "spidertron", 0, 1}}
	local board
	local function stand(who, at) if who.player then who.player.teleport(at) else who.teleport(at) end end
	script.on_nth_tick(3, function()
		if not board then return end
		local b = board
		if not b.surface.valid then board = nil return end
		local case = BOARD[b.i]
		if not case then
			if not b.pair then
				-- between a locomotive's end and a car, nearer to the locomotive's box (1.4 tiles against 2.3) and to the car's middle (3
				-- against 4.1): the locomotive means Factorio measures to the box, the car to the middle
				b.pair = true
				b.from = game.tick
				local me = b.surface.find_entities_filtered{type = "character", limit = 1}[1]
				if me then stand(me, {-1, 60}) end
			end
			for _, v in pairs(b.two) do
				if v.valid and v.get_driver() then b.said[#b.said + 1] = "between: " .. v.name v.set_driver(nil) board = nil b.done = true return end
			end
			if game.tick - b.from > 90 then b.said[#b.said + 1] = "between: neither" b.done = true board = nil end
			return
		end
		local v = b.vehicles[b.i]
		local driver = v.valid and v.get_driver()
		if driver then
			b.best, b.any = b.d, true
			v.set_driver(nil)
			b.d, b.placed = b.d + 0.5, false
		elseif b.placed and game.tick - b.placed > 72 and not b.any then
			b.placed = false  -- nobody has pressed Enter yet: put there again, whoever plays now
		elseif b.placed and game.tick - b.placed > 72 then
			b.said[#b.said + 1] = case[1] .. ": " .. (b.best and string.format("%.1f", b.best) or "never")
			b.i, b.d, b.best, b.placed = b.i + 1, 0.5, nil, false
			return
		end
		if not b.placed and v.valid then
			local me = b.surface.find_entities_filtered{type = "character", limit = 1}[1]
			if not me then return end
			-- the box is unturned: rolling stock lying east to west and the character's own half width
			local box = v.prototype.collision_box
			local half_x, half_y = box.right_bottom.x, box.right_bottom.y
			if case[2] == "locomotive" or case[2] == "cargo-wagon" then half_x, half_y = half_y, half_x end
			stand(me, {v.position.x + case[3] * (half_x + 0.2 + b.d), v.position.y + case[4] * (half_y + 0.2 + b.d)})
			b.placed = game.tick
		end
	end)
	api.hover("owed_board", 3000, function(p)
		local ctx = flat(p, "board", function(s)
			local list = {}
			for i, case in ipairs(BOARD) do
				local x, y = (i - 4) * 40, -60
				if case[2] == "locomotive" or case[2] == "cargo-wagon" then
					x = x + (x % 2 == 0 and 1 or 0)
					for k = -6, 6, 2 do put(s, "straight-rail", x + k, y + 1, {direction = east}) end
					y = y + 1
				end
				list[i] = put(s, case[2], x, y, {direction = case[2] == "car" and north or case[2] == "tank" and north or east})
			end
			for k = -13, -1, 2 do put(s, "straight-rail", k, 59, {direction = east}) end
			local two = {put(s, "locomotive", -5, 59, {direction = east}), put(s, "car", 2, 60, {direction = north})}
			return {list = list, two = two}
		end)
		board = {surface = ctx.surface, vehicles = ctx.list, two = ctx.two, i = 1, d = 0.5, placed = false, said = {}}
		local b = board
		watch("board", p, function() return table.concat(b.said, "; ") .. (b.done and "; done" or "") end)
		local a = {{"move", 960, 200}, {"wait", 0.3}}
		for _ = 1, 130 do add(a, {"key", "enter"}, {"wait", 0.25}) end
		add(a, {"grab", "acc_owed_board"})
		return a
	end)

	-- The artillery remote on the map: first on charted ground, then 200 tiles off, where nobody has been.
	api.hover("owed_artillery_unexplored", 300, function(p)
		local turret
		local ctx = flat(p, "artillery_unexplored", function(s)
			turret = put(s, "artillery-turret", -1.5, -4.5)
			turret.insert{name = "artillery-shell", count = 5}
			return {}
		end)
		p.cursor_stack.set_stack{name = "artillery-targeting-remote"}
		p.set_controller{type = defines.controllers.remote, position = {0, 0}, surface = ctx.surface}
		p.zoom = 0.1
		watch("unexplored", p, function()
			local near, far = 0, 0
			for _, f in pairs(ctx.surface.find_entities_filtered{type = "artillery-flare"}) do
				if f.position.x > 160 then far = far + 1 else near = near + 1 end
			end
			return "near=" .. near .. " far=" .. far .. " charted=" .. tostring(p.force.is_chunk_charted(ctx.surface, {6, 0}))
		end)
		return {{"wait", 2.5}, {"move", 1200, 540}, {"wait", 0.8}, {"click", "left"}, {"wait", 1.2}, {"move", 1600, 540}, {"wait", 1.2},
			{"grab", "acc_owed_unexplored_aim"}, {"click", "left"}, {"wait", 1.5}, {"grab", "acc_owed_unexplored_clicked"}}
	end)

	-- Deleting a platform from the Surfaces panel: the bin at the right end of its row (the rows' places are guesses: every one is
	-- pointed at and clicked), the question that comes, and E.
	api.hover("owed_platform_delete", 600, function(p)
		api.character_of(p)
		local pl = api.ref_platform(p)
		p.set_controller{type = defines.controllers.remote, position = pl.hub.position, surface = pl.surface}
		watch("platform_delete", p, function() return "doomed=" .. tostring(pl.valid and pl.scheduled_for_deletion) end)
		local a = {{"move", 700, 700}, {"wait", 1.5}, {"grab", "acc_owed_delete_list"}}
		for i, y in ipairs({122, 150, 178, 206, 234, 262}) do
			add(a, {"move", 140, y}, {"wait", 0.4}, {"move", 252, y}, {"wait", 0.4}, {"click", "left"}, {"wait", 0.7}, {"grab", "acc_owed_delete_" .. i},
				{"wait", 0.4}, {"key", "e"}, {"wait", 0.6},
				{"grab", "acc_owed_delete_" .. i .. "_e"}, {"key", "e"}, {"wait", 0.3})  -- (where E opened the character's window it closes it again)
		end
		return a
	end)

	-- --- wires and tanks --------------------------------------------------------------------------

	-- Left: a decider feeding itself in four directions, over it one with red and green on the same end. Right: chest, inserter,
	-- belt, rail signal and lamp in a chain; a power switch between two poles; two radars wired to each other.
	api.scene("owed_wire_ends", {
		build = function(s)
			for i, d in ipairs({north, east, south, west}) do
				local flat_one = d == east or d == west
				local x = -21 + i * 4
				local e = put(s, "decider-combinator", flat_one and x or x + 0.5, flat_one and 0.5 or 0, {direction = d})
				join(e, defines.wire_connector_id.combinator_output_red, e, defines.wire_connector_id.combinator_input_red)
				local a = put(s, "arithmetic-combinator", flat_one and x or x + 0.5, flat_one and 5.5 or 5, {direction = d})
				local chest = put(s, "iron-chest", x + 0.5, 8.5)
				join(a, defines.wire_connector_id.combinator_output_red, chest, red)
				join(a, defines.wire_connector_id.combinator_output_green, chest, green)
			end
			local last
			put(s, "straight-rail", 11, -5, {direction = east})
			for i, name in ipairs({"iron-chest", "inserter", "transport-belt", "small-lamp", "rail-signal"}) do
				local e = put(s, name, i * 2 + 0.5, name == "rail-signal" and -3.5 or -2.5, {direction = east})
				if last then join(last, red, e, red) join(last, green, e, green) end
				last = e
			end
			local a = put(s, "medium-electric-pole", 2.5, 2.5, {auto_connect = false})
			local sw = put(s, "power-switch", 6, 3)
			local b = put(s, "medium-electric-pole", 9.5, 2.5, {auto_connect = false})
			join(a, copper, sw, defines.wire_connector_id.power_switch_left_copper)
			join(b, copper, sw, defines.wire_connector_id.power_switch_right_copper)
			local r1, r2 = put(s, "radar", 14.5, 2.5), put(s, "radar", 20.5, 2.5)
			join(r1, red, r2, red)
			return {}
		end,
		facts = count_facts,
		shots = {
			{name = "left", at = {-11, 3}, zoom = 2.5, daytime = 0, wait = 60},
			{name = "right", at = {10, 0}, zoom = 2.5, daytime = 0, wait = 10},
			{name = "night", at = {-11, 3}, zoom = 2.5, daytime = 0.5, wait = 10},
		},
	})
	-- Walls at a gate's end and at its long side: which of them Factorio lets a wire take (read: after `sides`).
	api.scene("owed_gate_wall", {
		power = false,
		build = function(s)
			put(s, "gate", 0.5, 0.5, {direction = east})
			return {["end"] = put(s, "stone-wall", 1.5, 0.5), long_side = put(s, "stone-wall", 0.5, 1.5), alone = put(s, "stone-wall", 4.5, 0.5)}
		end,
		facts = function(ctx)
			local out = {}
			for _, k in ipairs({"end", "long_side", "alone"}) do
				local ok, c = pcall(ctx[k].get_wire_connector, red, true)
				out[k] = ok and c ~= nil
			end
			return out
		end,
		shots = {{name = "sides", at = {1.5, 0.5}, zoom = 6, daytime = 0, wait = 30}},
	})
	api.hover("owed_wires_combinators", 300, function(p)
		local ctx = flat(p, "wires_combinators", function(s)
			local d = put(s, "decider-combinator", -5, -2.5, {direction = east})
			local own = put(s, "decider-combinator", 1, -2.5, {direction = east})
			local chest = put(s, "iron-chest", 5.5, -2.5)
			local pole = put(s, "medium-electric-pole", -1.5, -4.5)
			join(d, defines.wire_connector_id.combinator_output_red, pole, red)
			join(own, defines.wire_connector_id.combinator_output_red, own, defines.wire_connector_id.combinator_input_red)
			join(own, defines.wire_connector_id.combinator_input_green, pole, green)
			join(chest, red, pole, red)
			return {}
		end)
		local a = {}
		for _, t in ipairs({{"input", -5.6, -2.5}, {"output", -4.4, -2.5}, {"self", 1, -2.5}, {"chest", 5.5, -2.5}}) do
			move(a, p, t[2], t[3])
			add(a, {"wait", 1.0}, {"grab", "acc_owed_wires_" .. t[1]})
		end
		return a
	end)
	-- a tank held beside pipes, as it is, turned and flipped: the marks at the corners that connect
	api.hover("owed_tank_marks", 300, function(p)
		flat(p, "tank_marks", function(s)
			for _, at in pairs({{-7.5, -5.5}, {-3.5, -1.5}, {2.5, -1.5}, {6.5, -5.5}}) do put(s, "pipe", at[1], at[2]) end
			return {}
		end)
		p.cursor_stack.set_stack{name = "storage-tank", count = 5}
		local a = {}
		move(a, p, -5.5, -3.5)
		add(a, {"wait", 0.8}, {"grab", "acc_owed_tank_plain"}, {"key", "r"}, {"wait", 0.6}, {"grab", "acc_owed_tank_turned"}, {"key", "r"}, {"key", "h"})
		move(a, p, 4.5, -3.5)
		add(a, {"wait", 0.8}, {"grab", "acc_owed_tank_flipped"})
		press(a, nil, "q")
		return a
	end)

	-- --- machines, mines, puffs -----------------------------------------------------------------

	-- Over: a bare assembler 3, one with four speed modules, one of these under beacons as well. Under: normal and legendary, and one on a
	-- grid with half the power it needs. Below: a steam engine that gets its load after two seconds.
	api.scene("owed_speed", {
		power = false,
		build = function(s)
			local ctx = {made = {}}
			local function source(x, y, watts)
				local e = put(s, "electric-energy-interface", x, y)
				e.power_production, e.electric_buffer_size, e.energy = watts / 60, watts / 30, 0
				put(s, "substation", x + 3, y, {auto_connect = false})  -- each its own network
			end
			local function machine(key, x, y, quality, modules, beacons)
				local e = put(s, "assembling-machine-3", x, y, {quality = quality})
				e.set_recipe("iron-gear-wheel")
				e.insert{name = "iron-plate", count = 100}
				for _ = 1, modules or 0 do e.get_module_inventory().insert{name = "speed-module-3", count = 1} end
				for i = 1, beacons or 0 do
					local b = put(s, "beacon", x + (i % 2 == 0 and 3 or -3), y + (i > 2 and 3 or 0))
					b.get_module_inventory().insert{name = "speed-module-3", count = 2}
				end
				ctx.made[key] = e
			end
			source(-22, -8, 1e8)
			source(-8, -14, 1e8)
			source(8, -14, 1e8)
			machine("bare", -14.5, -8.5)
			machine("modules", -6.5, -8.5, nil, 4)
			machine("beacons", 4.5, -8.5, nil, 4, 4)
			source(-22, 1, 1e8)
			machine("normal", -14.5, 1.5)
			if prototypes.quality.legendary then machine("legendary", -10.5, 1.5, "legendary") end
			source(18, 8, 2e5)  -- no other machine in its substation's reach
			machine("half_power", 17.5, 11.5)
			local engine = put(s, "steam-engine", -10.5, 12.5, {direction = east})
			engine.insert_fluid{name = "steam", amount = 200, temperature = 165}
			ctx.engine, ctx.pole = engine, put(s, "medium-electric-pole", -10.5, 9.5, {auto_connect = false})
			ctx.load = put(s, "electric-energy-interface", -4, 10)
			ctx.load.power_production, ctx.load.power_usage, ctx.load.electric_buffer_size = 0, 100, 2e4
			join(ctx.pole, copper, put(s, "medium-electric-pole", -6.5, 9.5, {auto_connect = false}), copper)
			return ctx
		end,
		facts = function(ctx)
			local out = {}
			for k, e in pairs(ctx.made) do out[k] = {speed = e.crafting_speed, energy = e.energy} end
			out.engine = ctx.engine.energy_generated_last_tick
			return out
		end,
		shots = {
			{name = "turn", at = {-1, -1}, zoom = 1.1, daytime = 0, wait = 60, run = function(ctx)
				for _, e in pairs(ctx.made) do e.insert{name = "iron-plate", count = 100} end
			end, series = {count = 8, every = 6, size = {1920, 1080}}},
			{name = "engine", at = {-8, 11}, zoom = 3, daytime = 0, run = function(ctx)
				ctx.engine.insert_fluid{name = "steam", amount = 200, temperature = 165}
				ctx.load.power_usage = 14000
			end, series = {count = 10, every = 9, size = {1920, 1080}}},
		},
	})

	api.scene("owed_mines", {
		power = false,
		build = function(s)
			put(s, "land-mine", -2, 0)
			put(s, "land-mine", 2, 0, {force = "enemy"})
			return {}
		end,
		facts = count_facts,
		shots = {{name = "sunk", at = {0, 0}, zoom = 6, daytime = 0, wait = 240}, {name = "sink", at = {0, 0}, zoom = 6, daytime = 0, run = function(ctx)
			put(ctx.surface, "land-mine", -2, 3)
			put(ctx.surface, "land-mine", 2, 3, {force = "enemy"})
		end, series = {count = 8, every = 25, size = {1920, 1080}}}},
	})

	api.scene("owed_puffs", {
		power = false,
		build = function() return {} end,
		facts = count_facts,
		shots = {{name = "place", at = {1, 0}, zoom = 3, daytime = 0, run = function(ctx)
			local smoke = {create_build_effect_smoke = true}
			put(ctx.surface, "steel-chest", -7.5, 0.5, smoke)
			put(ctx.surface, "assembling-machine-1", -3.5, 0.5, smoke)
			put(ctx.surface, "straight-rail", 1, 1, {direction = east, create_build_effect_smoke = true})
			if prototypes.entity["rail-ramp"] then put(ctx.surface, "rail-ramp", 9, 1, {direction = east, create_build_effect_smoke = true}) end
		end, series = {count = 8, every = 7, size = {1920, 1080}}}},
	})

	api.scene("owed_puffs_vehicles", {
		power = false,
		build = function(s)
			for x = 5, 17, 2 do put(s, "straight-rail", x, 1, {direction = east}) end
			return {}
		end,
		facts = count_facts,
		shots = {{name = "place", at = {1, 0}, zoom = 2, daytime = 0, wait = 10, run = function(ctx)
			for name, x in pairs({car = -10, tank = -5, spidertron = 0}) do put(ctx.surface, name, x, 0, {create_build_effect_smoke = true}) end
			put(ctx.surface, "cargo-wagon", 11, 1, {direction = east, create_build_effect_smoke = true})
		end, series = {count = 8, every = 7, size = {1920, 1080}}}},
	})

	-- Both drills at work in the four directions: where the lamp sits.
	api.scene("owed_drills", {
		build = function(s)
			for i, d in ipairs({north, east, south, west}) do
				for _, drill in ipairs({{"electric-mining-drill", -6, 1}, {prototypes.entity["big-mining-drill"] and "big-mining-drill" or "electric-mining-drill", 4, 2}}) do
					local x, y = -18 + i * 8 + 0.5 - 2, drill[2] + 0.5
					for dx = -drill[3], drill[3] do for dy = -drill[3], drill[3] do
						put(s, "iron-ore", x + dx, y + dy, {amount = 100000, force = "neutral"})
					end end
					put(s, drill[1], x, y, {direction = d})
				end
			end
			return {}
		end,
		facts = count_facts,
		shots = {{name = "night", at = {0, 0}, zoom = 1.5, daytime = 0.5, wait = 60}, {name = "day", at = {0, 0}, zoom = 1.5, daytime = 0, wait = 10}},
	})

	-- --- the other planets -----------------------------------------------------------------------

	api.scene("owed_gleba", {
		planet = "gleba", power = false,
		build = function(s, force)
			clear(s, 24)
			tiles(s, "natural-yumako-soil", -20, -10, -4, 8)
			tiles(s, "natural-jellynut-soil", -3, -10, 14, 8)
			for i = 0, 4 do
				for j, name in ipairs({"yumako-tree", "jellystem"}) do
					local e = put(s, name, -18 + (j - 1) * 17 + i * 3, -6, {force = "neutral"})
					e.tick_grown = game.tick + math.floor(prototypes.entity[name].growth_ticks * (1 - i / 4))
				end
			end
			local t = put(s, "agricultural-tower", -10.5, 2.5)
			t.insert{name = "yumako-seed", count = 20}
			put(s, "substation", -6, 5)
			local eei = put(s, "electric-energy-interface", -4, 5)
			eei.power_production, eei.electric_buffer_size = 1e7, 1e8
			return {}
		end,
		facts = count_facts,
		shots = {{name = "plants", at = {-2, -2}, zoom = 1.3, daytime = 0, wait = 60}, {name = "tower", at = {-10, 1}, zoom = 2.5, daytime = 0, wait = 60}},
	})

	-- Aquilo: cold machines with a heat pipe among them. Does Factorio mark anything for a held or hovered heat pipe or heating tower?
	local function cold(s)
		clear(s, 26)
		s.always_day = true
		tiles(s, "snow-flat", -24, -14, 24, 14)
		for x = -8, 8, 4 do put(s, "assembling-machine-2", x + 0.5, -3.5) end  -- (heat reaches the next tile only)
		for x = -10, 6 do put(s, "heat-pipe", x + 0.5, -1.5) end
		put(s, "heating-tower", 11.5, -1.5)
		return {}
	end
	api.scene("owed_cold", {planet = "aquilo", power = false, build = function(s)
		local ctx = cold(s)
		ctx.pipes = s.find_entities_filtered{name = "heat-pipe"}
		return ctx
	end, facts = count_facts, shots = {
		{name = "cold", at = {0, -2}, zoom = 1, daytime = 0, wait = 90},
		{name = "warm", at = {0, -2}, zoom = 1, daytime = 0, wait = 240, run = function(ctx) for _, e in pairs(ctx.pipes) do e.temperature = 500 end end},
		{name = "far", at = {0, -2}, zoom = 0.4, daytime = 0, wait = 20},
	}})
	api.hover("owed_heat_range", 300, function(p)
		flat(p, "heat_range", cold, "aquilo")
		p.character.insert{name = "heat-pipe", count = 20}
		local a = {}
		for _, t in ipairs({{"nothing", -14, 6}, {"pipe", -1.5, -1.5}, {"tower", 11.5, -1.5}}) do
			move(a, p, t[2], t[3])
			add(a, {"wait", 1.0}, {"grab", "acc_owed_heat_" .. t[1]})
		end
		return a
	end)
	api.hover("owed_heat_range_held", 300, function(p)
		flat(p, "heat_range", cold, "aquilo")
		p.cursor_stack.set_stack{name = "heat-pipe", count = 20}
		local a = {}
		move(a, p, 2.5, 3.5)
		add(a, {"wait", 1.0}, {"grab", "acc_owed_heat_held"})
		press(a, nil, "q")
		return a
	end)

	-- --- windows and pages ------------------------------------------------------------------------

	-- the recipe chooser of an empty assembler: which recipes are greyed on Nauvis
	api.step("acc_owed_recipes_nauvis", function(p)
		p.force.research_all_technologies()
		return api.open_entity(p, "assembling-machine-3", nil, {fresh = true})
	end, {}, true)
	local function page(label, kind, name)
		api.step("acc_owed_page_" .. label, function(p)
			api.character_of(p)
			p.open_factoriopedia_gui(prototypes[kind][name] or error("no " .. kind .. " " .. name))
			return {}
		end, {}, true)
	end
	page("crusher", "entity", "crusher")
	page("thruster_fuel", "recipe", "thruster-fuel")
	page("lightning_rod", "entity", "lightning-rod")
	page("vulcanus", "space_location", "vulcanus")
	page("aquilo", "space_location", "aquilo")

	-- each rich text tag in the console, and a long text on a display panel
	local TAGS = {"[item=iron-plate]", "[item=iron-plate,quality=rare]", "[fluid=water]", "[entity=lab]", "[recipe=iron-gear-wheel]", "[technology=logistics]",
		"[virtual-signal=signal-A]", "[item-group=logistics]", "[tile=concrete]", "[planet=nauvis]", "[quality=rare]", "[color=red]red[/color]",
		"[font=default-bold]bold[/font]", "[gps=10,20]", "[img=item/iron-plate]"}
	api.step("acc_owed_rich_text", function(p)
		api.character_of(p)
		for _, t in ipairs(TAGS) do p.print(t:gsub("[%[%]]", "") .. ": " .. t) end
		return {}
	end, {}, true)
	api.scene("owed_long_text", {
		build = function(s)
			local e = put(s, "display-panel", 0.5, 0.5)
			e.display_panel_text = "A long text on a display panel, with [item=iron-plate] a picture in it, that goes on for longer than one line holds"
			e.display_panel_always_show = true
			e.display_panel_icon = {type = "item", name = "iron-plate"}
			return {panel = e}
		end,
		facts = count_facts,
		shots = {{name = "panel", at = {0, 0}, zoom = 2, daytime = 0, wait = 20}},
	})
end
