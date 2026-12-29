-- Wires, combinators, beacons, fluid mixing and wagon coupling (checks 1-7 of N9).
-- Scenes take pictures without a mouse. The hover steps need the window: each has a layout that
-- is also a scene, so probe.py can prove it builds.

return function(api)
	local dirs = {defines.direction.north, defines.direction.east, defines.direction.south, defines.direction.west}
	local red, green = defines.wire_connector_id.circuit_red, defines.wire_connector_id.circuit_green

	local function make(s, name, pos, extra)
		local a = {name = name, position = pos, force = "player"}
		for k, v in pairs(extra or {}) do a[k] = v end
		local e = s.create_entity(a)
		if not e then error("could not create " .. name .. " at " .. serpent.line(pos)) end
		return e
	end

	local function join(a, b, id)
		return a.get_wire_connector(id, true).connect_to(b.get_wire_connector(id, true), false)
	end

	local function sig(name) return {type = "virtual", name = name} end

	local function set_signals(cc, list)
		local section = cc.get_control_behavior().get_section(1)
		for i, it in ipairs(list) do
			section.set_slot(i, {value = {type = it[1], name = it[2], quality = "normal"}, min = it[3]})
		end
	end

	local function count_links(e, id)
		local c = e.get_wire_connector(id, false)
		return c and c.connection_count or 0
	end

	-- 1. Constant combinator: 1, 3 and 8 signals, and one switched off. ----------------------

	local signals = {
		{"item", "iron-plate", 100}, {"fluid", "water", 5}, {"virtual", "signal-A", 1},
		{"item", "copper-plate", 2}, {"item", "coal", 3}, {"item", "stone", 4},
		{"virtual", "signal-B", 6}, {"virtual", "signal-C", 7},
	}

	api.scene("networks_constant", {
		build = function(s)
			local out = {}
			for i, n in ipairs({1, 3, 8, 3}) do
				local cc = make(s, "constant-combinator", {i * 3 - 7.5, 0.5}, {direction = defines.direction.south})
				local part = {}
				for k = 1, n do part[k] = signals[k] end
				set_signals(cc, part)
				if i == 4 then cc.get_control_behavior().enabled = false end
				out[i] = cc
			end
			return {list = out}
		end,
		facts = function(ctx)
			local out = {}
			for i, cc in ipairs(ctx.list) do
				out[i] = {on = cc.get_control_behavior().enabled, signals = #cc.get_control_behavior().get_section(1).filters}
			end
			return out
		end,
		shots = {
			{name = "plain", at = {0, 0}, zoom = 3, alt = false, daytime = 0, wait = 30},
			{name = "alt", at = {0, 0}, zoom = 3, alt = true, daytime = 0, wait = 30},
		},
	})

	-- 2. Arithmetic (+ * AND), decider (< =) and selector combinators in four rotations. -----
	-- A row a kind, a column a rotation (north, east, south, west from the left).

	local kinds = {
		{"arithmetic-combinator", {operation = "+"}}, {"arithmetic-combinator", {operation = "*"}},
		{"arithmetic-combinator", {operation = "AND"}}, {"decider-combinator", "<"},
		{"decider-combinator", "="}, {"selector-combinator", "select"},
	}

	local function combinators(s)
		local list = {}
		for row, kind in ipairs(kinds) do
			local y = row * 3 - 10
			local feed = make(s, "constant-combinator", {-9.5, y + 0.5}, {direction = defines.direction.east})
			set_signals(feed, {{"virtual", "signal-A", 3}, {"virtual", "signal-B", 2}})
			local last = feed
			for col, dir in ipairs(dirs) do
				local x = col * 4 - 10
				local flat = dir == defines.direction.east or dir == defines.direction.west
				local pos = flat and {x, y + 0.5} or {x + 0.5, y}
				local e = make(s, kind[1], pos, {direction = dir})
				local cb = e.get_control_behavior()
				if kind[1] == "arithmetic-combinator" then
					cb.parameters = {first_signal = sig("signal-A"), second_signal = sig("signal-B"),
						operation = kind[2].operation, output_signal = sig("signal-C")}
				elseif kind[1] == "decider-combinator" then
					cb.parameters = {conditions = {{first_signal = sig("signal-A"), constant = 3, comparator = kind[2]}},
						outputs = {{signal = sig("signal-C"), copy_count_from_input = false}}}
				else
					cb.parameters = {operation = kind[2], select_max = true, index_constant = 0}
				end
				join(last, e, red)
				last = e
				list[#list + 1] = e
			end
		end
		return {list = list}
	end

	local function combinator_facts(ctx)
		local names = {}
		for k, v in pairs(defines.entity_status) do names[v] = k end
		local out = {}
		for i, e in ipairs(ctx.list) do out[i] = e.name .. " " .. e.direction .. " " .. tostring(names[e.status]) end
		return out
	end

	api.scene("networks_combinators", {
		build = combinators,
		facts = combinator_facts,
		shots = {
			{name = "plain", at = {0, 0}, zoom = 2, alt = false, daytime = 0, wait = 90},
			{name = "alt", at = {0, 0}, zoom = 2, alt = true, daytime = 0, wait = 90},
			{name = "night", at = {0, 0}, zoom = 2, alt = false, daytime = 0.5, wait = 90},
		},
	})
	api.scene("networks_unpowered", {
		power = false,
		build = combinators,
		facts = combinator_facts,
		shots = {{name = "plain", at = {0, 0}, zoom = 2, alt = false, daytime = 0, wait = 90}},
	})

	-- 3. Connector boxes before and after wiring, and walls beside a gate. -------------------
	-- Top row unwired, the row under it the same things wired in a chain with red wire.

	api.scene("networks_wired", {
		build = function(s, force)
			local names = {"iron-chest", "inserter", "transport-belt", "small-lamp"} -- a wall takes wires only beside a gate
			for row = 1, 2 do
				local last
				for i, name in ipairs(names) do
					local e = make(s, name, {i * 2 - 5.5, row * 3 - 5.5}, {direction = defines.direction.east})
					if row == 2 then
						if last then join(last, e, red) end
						last = e
					end
				end
			end
			-- two gates, each between two walls: the left one's wall is wired, the right one's isn't
			local gates, walls = {}, {}
			for i, x in ipairs({-4.5, 3.5}) do
				for _, dx in ipairs({-2, -1, 1, 2}) do walls[#walls + 1] = make(s, "stone-wall", {x + dx, 4.5}) end
				gates[i] = make(s, "gate", {x, 4.5}, {direction = defines.direction.east})
			end
			local pole = make(s, "medium-electric-pole", {-7.5, 6.5})
			join(walls[2], pole, red)
			return {gates = gates, walls = walls, pole = pole}
		end,
		facts = function(ctx)
			return {wired_wall = count_links(ctx.walls[2], red), plain_wall = count_links(ctx.walls[6], red),
				open = {ctx.gates[1].is_opened(), ctx.gates[2].is_opened()}}
		end,
		shots = {
			{name = "boxes", at = {-0.5, -1}, zoom = 5, alt = false, daytime = 0, wait = 60},
			{name = "gate_shut", at = {-0.5, 4.5}, zoom = 4, alt = false, daytime = 0, wait = 60},
			{name = "gate_night", at = {-0.5, 4.5}, zoom = 4, alt = false, daytime = 0.5, wait = 60},
			{name = "gate_open", at = {-0.5, 4.5}, zoom = 4, alt = false, daytime = 0.5, wait = 40,
				run = function(ctx) for _, g in pairs(ctx.gates) do g.request_to_open(g.force, 600) end end},
		},
	})

	-- The hover layouts ----------------------------------------------------------------------

	local layouts = {}

	-- 4. Poles A-B-C joined by copper, red and green; a fed arithmetic combinator on pole A;
	-- a separate red pair on the same network, far from A, to tell "own" from "whole network".
	function layouts.wires(s)
		local a = make(s, "medium-electric-pole", {-3.5, -1.5})
		local b = make(s, "medium-electric-pole", {2.5, -1.5})
		local c = make(s, "medium-electric-pole", {8.5, -1.5})
		for _, pair in ipairs({{a, b}, {b, c}}) do
			join(pair[1], pair[2], defines.wire_connector_id.pole_copper)
			join(pair[1], pair[2], red)
			join(pair[1], pair[2], green)
		end
		local comb = make(s, "arithmetic-combinator", {-6, 2.5}, {direction = defines.direction.east})
		local cc = make(s, "constant-combinator", {-9.5, 2.5}, {direction = defines.direction.east})
		set_signals(cc, {{"virtual", "signal-A", 3}})
		join(cc, comb, red)
		join(comb, a, green)
		return {a = a, b = b, c = c, comb = comb}
	end

	-- 5. A beacon alone, an assembler under 1 beacon and one under 4.
	function layouts.beacons(s)
		local lone = make(s, "beacon", {-12.5, -3.5})
		local one = make(s, "assembling-machine-3", {-4.5, -3.5})
		make(s, "beacon", {-4.5, -6.5})
		local four = make(s, "assembling-machine-3", {5.5, -3.5})
		for _, d in ipairs({{-3, -3}, {0, -3}, {3, -3}, {-3, 0}}) do
			make(s, "beacon", {5.5 + d[1], -3.5 + d[2]})
		end
		for _, m in pairs(s.find_entities_filtered{name = "beacon"}) do
			m.get_module_inventory().insert{name = "speed-module-3", count = 2}
		end
		for _, m in pairs({one, four}) do m.set_recipe("iron-gear-wheel") end
		return {lone = lone, one = one, four = four}
	end

	-- 6. Water on the left, crude oil on the right, one free tile between; the same for a tank and
	-- for a pipe-to-ground pair; a passive provider chest inside a roboport's area.
	function layouts.fluids(s)
		local function source(pos, fluid)
			make(s, "infinity-pipe", pos).set_infinity_pipe_filter{name = fluid, percentage = 1}
		end
		source({-7.5, -5.5}, "water")
		make(s, "pipe", {-6.5, -5.5})
		make(s, "pipe", {-4.5, -5.5})
		source({-3.5, -5.5}, "crude-oil")
		-- tank, 3x3 round {2.5, -4.5}: it connects at its top left and bottom right
		source({0.5, -5.5}, "water")
		source({4.5, -3.5}, "crude-oil")
		-- underground: entrance fed with water, the exit's open side on an oil pipe
		source({-8.5, -1.5}, "water")
		make(s, "pipe-to-ground", {-7.5, -1.5}, {direction = defines.direction.west})
		source({-2.5, -1.5}, "crude-oil")
		make(s, "roboport", {8, 4})
		local chest = make(s, "passive-provider-chest", {3.5, 2.5})
		return {gap = {x = -5.5, y = -5.5}, tank = {x = 2.5, y = -4.5}, under = {x = -3.5, y = -1.5}, chest = chest}
	end

	-- 7. A parked cargo wagon on a straight east-west rail, open rail to its right.
	function layouts.wagon(s)
		for x = -21, 21, 2 do make(s, "straight-rail", {x, -3}, {direction = defines.direction.east}) end
		local w = make(s, "cargo-wagon", {-8, -3}, {orientation = 0.25})
		return {wagon = w}
	end

	for name, layout in pairs(layouts) do
		api.scene("networks_layout_" .. name, {
			build = function(s) layout(s) return {} end,
			facts = function(ctx)
				local out = {}
				for _, e in pairs(ctx.surface.find_entities_filtered{force = "player"}) do
					out[e.name] = (out[e.name] or 0) + 1
				end
				return out
			end,
		})
	end

	-- The layout on its own surface with the character in the middle, zoom 1. Kept between steps.
	local stages = {}
	local function stage(p, name)
		local c = api.character_of(p)
		local st = stages[name]
		if not (st and st.surface.valid) then
			local s = game.create_surface("f3d-hover-networks-" .. name, {
				width = 128, height = 128, seed = 1, peaceful_mode = true,
				default_enable_all_autoplace_controls = false,
				autoplace_settings = {
					tile = {treat_missing_as_default = false, settings = {["grass-1"] = {}}},
					entity = {treat_missing_as_default = false, settings = {}},
					decorative = {treat_missing_as_default = false, settings = {}},
				},
			})
			s.always_day = true
			s.request_to_generate_chunks({0, 0}, 2)
			s.force_generate_chunk_requests()
			s.create_global_electric_network()
			make(s, "electric-energy-interface", {-30, -30})
			st = {surface = s, ctx = layouts[name](s)}
			stages[name] = st
		end
		p.teleport({0.5, 1.5}, st.surface)
		c = p.character
		p.zoom = 1
		return st.ctx, c
	end

	local function at(p, pos)
		local x, y = api.screen_of(p, pos)
		return x, y
	end

	-- appends a move to a map position and a grab after the tooltip has had time
	local function look(actions, p, pos, name)
		local x, y = at(p, pos)
		actions[#actions + 1] = {"move", x, y}
		actions[#actions + 1] = {"wait", 1.4}
		actions[#actions + 1] = {"grab", "acc_networks_" .. name}
	end

	local function add(actions, ...)
		for _, a in ipairs({...}) do actions[#actions + 1] = a end
	end

	local function hold_item(p, name)
		p.clear_cursor()
		p.cursor_stack.set_stack{name = name, count = 20}
	end

	local empty = {x = 0.5, y = 8.5}  -- ground with nothing on it in every layout

	api.hover("networks_wires_look", 400, function(p)
		local ctx = stage(p, "wires")
		local a = {}
		look(a, p, empty, "wires_none")
		look(a, p, ctx.a.position, "wires_hover_pole")
		look(a, p, ctx.comb.position, "wires_hover_combinator")
		return a
	end)

	local function wire_counts(ctx)
		return "pole A copper=" .. count_links(ctx.a, defines.wire_connector_id.pole_copper) ..
			" red=" .. count_links(ctx.a, red) .. " green=" .. count_links(ctx.a, green)
	end

	-- two Shift+clicks on pole A; what each took away is in the log and the pictures
	for i = 1, 3 do
		api.hover("networks_wires_shift" .. i, 300, function(p)
			local ctx = stage(p, "wires")
			log("[networks] after " .. (i - 1) .. " shift+clicks: " .. wire_counts(ctx))
			local a = {}
			if i < 3 then
				local x, y = at(p, ctx.a.position)
				add(a, {"move", x, y}, {"wait", 0.6}, {"hold", "shift"}, {"click", "left"}, {"release", "shift"}, {"wait", 0.6})
				look(a, p, empty, "wires_shift" .. i)
			end
			return a
		end)
	end

	api.hover("networks_beacon_hover", 500, function(p)
		local ctx = stage(p, "beacons")
		local a = {}
		look(a, p, ctx.lone.position, "beacon_hover")
		look(a, p, ctx.one.position, "beacon_machine_1")
		look(a, p, ctx.four.position, "beacon_machine_4")
		return a
	end)

	api.hover("networks_beacon_held", 500, function(p)
		local ctx = stage(p, "beacons")
		hold_item(p, "beacon")
		local a = {}
		look(a, p, {x = 0.5, y = 3.5}, "beacon_held")
		return a
	end)

	api.hover("networks_beacon_held_machine", 400, function(p)
		stage(p, "beacons")
		hold_item(p, "assembling-machine-3")
		local a = {}
		look(a, p, {x = 5.5, y = 0.5}, "beacon_held_machine")
		return a
	end)

	-- preview over the gap, then a click: the refusal's words float there
	local function try(name, item, spot, turns)
		api.hover("networks_mix_" .. name, 400, function(p)
			local ctx = stage(p, "fluids")
			hold_item(p, item)
			local pos = ctx[spot]
			local a = {}
			for _ = 1, turns or 0 do add(a, {"key", "r"}, {"wait", 0.2}) end
			look(a, p, pos, "mix_" .. name .. "_preview")
			add(a, {"click", "left"}, {"wait", 0.4}, {"grab", "acc_networks_mix_" .. name .. "_message"})
			-- undo the turns, so the next one starts facing north
			for _ = 1, (4 - (turns or 0)) % 4 do add(a, {"key", "r"}, {"wait", 0.2}) end
			return a
		end)
	end
	try("pipe", "pipe", "gap")
	try("tank", "storage-tank", "tank")
	try("underground", "pipe-to-ground", "under", 1)

	api.hover("networks_chest_hover", 300, function(p)
		local ctx = stage(p, "fluids")
		local a = {}
		look(a, p, ctx.chest.position, "chest_hover")
		return a
	end)

	-- The held wagon's middle at 12, 10, 9, 8 and 7 tiles from the parked one's (7 is coupled).
	api.hover("networks_wagon_attach", 900, function(p)
		local ctx = stage(p, "wagon")
		hold_item(p, "cargo-wagon")
		local a = {}
		for _, d in ipairs({12, 10, 9, 8, 7}) do
			look(a, p, {x = ctx.wagon.position.x + d, y = ctx.wagon.position.y}, "wagon_" .. d)
		end
		return a
	end)
end
