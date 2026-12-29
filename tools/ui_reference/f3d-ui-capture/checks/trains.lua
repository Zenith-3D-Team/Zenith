-- Checks 8-14 of factorio-accuracy.json (rows 39-45): train stop lights, train lights at night,
-- wagon doors, beacon colours, heat glow, stop names and tank windows, rail planner with Shift.

return function(api)
	local east, west, north = defines.direction.east, defines.direction.west, defines.direction.north

	local function make(s, name, x, y, direction, extra)
		local args = {name = name, position = {x, y}, direction = direction, force = "player"}
		for k, v in pairs(extra or {}) do args[k] = v end
		local e = s.create_entity(args)
		if not e then error("could not create " .. name .. " at " .. x .. "," .. y) end
		return e
	end

	local function label(s, x, y, text)
		rendering.draw_text{text = text, surface = s, target = {x, y}, color = {1, 1, 1}, scale = 1.5,
			alignment = "center", use_rich_text = false}
	end

	-- straight rails from x0 to x1 (both odd), y odd
	local function track(s, x0, x1, y)
		for x = x0, x1, 2 do make(s, "straight-rail", x, y, east) end
	end

	-- a stop for eastbound trains: on their right, the south side
	local function stop(s, x, y, name)
		local e = make(s, "train-stop", x, y + 2, east)
		e.backer_name = name
		return e
	end

	local function stock(s, name, x, y, direction)
		return make(s, name, x, y, direction or east)
	end

	local function go(loco, to, wait_ticks, fuel)
		if fuel ~= false then loco.insert{name = "nuclear-fuel", count = 1} end
		local records = {}
		for _, n in ipairs(type(to) == "table" and to or {to}) do
			records[#records + 1] = {station = n, wait_conditions = {{type = "time", ticks = wait_ticks or 36000}}}
		end
		loco.train.schedule = {current = 1, records = records}
		loco.train.manual_mode = false
	end

	local state_names = {}
	for k, v in pairs(defines.train_state) do state_names[v] = k end

	local function train_fact(loco)
		if not (loco and loco.valid) then return nil end
		local t = loco.train
		return {state = state_names[t.state], speed = t.speed, x = loco.position.x, y = loco.position.y,
			to = t.path_end_stop and t.path_end_stop.backer_name or nil}
	end

	local function stop_fact(st)
		local status
		for k, v in pairs(defines.entity_status) do if st.status == v then status = k end end
		local stopped = st.get_stopped_train()
		return {rail = st.connected_rail ~= nil, trains_count = st.trains_count, limit = st.trains_limit,
			stopped = stopped ~= nil, status = status}
	end

	local function disable_by_circuit(s, st, x, y, comparator)
		local c = make(s, "constant-combinator", x, y)
		api.wire(c, st)
		local cb = st.get_or_create_control_behavior()
		cb.circuit_enable_disable = true
		cb.circuit_condition = {first_signal = {type = "virtual", name = "signal-A"}, comparator = comparator, constant = 0}
		return cb
	end

	local function night(s)
		s.always_day = false
		s.daytime = 0.5
		s.freeze_daytime = true
	end

	-- Row 39: one lane per state. Pictures: a night still, then 24 frames 5 ticks apart.
	api.scene("trains_stop_lights", {
		power = false,
		size = 128,
		build = function(s)
			local ctx = {stops = {}, trains = {}, order = {"free", "on_way", "passing", "stopped", "disabled",
				"limit_0", "no_rail", "disabled_stopped"}}
			for i, key in ipairs(ctx.order) do
				local x0 = (i <= 4) and -25 or 3
				local y = -13 + ((i - 1) % 4) * 8
				local sx = x0 + 18
				label(s, x0 + 8, y + 3, key)
				if key ~= "no_rail" then track(s, x0, x0 + 22, y) end
				if key == "passing" then
					ctx.stops[key] = stop(s, x0 + 12, y, key)
					stop(s, x0 + 22, y, key .. "_end")
					ctx.trains[key] = stock(s, "locomotive", x0 + 4, y)
				else
					ctx.stops[key] = stop(s, sx, y, key)
				end
				local st = ctx.stops[key]
				if key == "on_way" then
					-- no fuel: the train heads for the stop and never moves
					ctx.trains[key] = stock(s, "locomotive", x0 + 5, y)
					go(ctx.trains[key], key, nil, false)
				elseif key == "stopped" or key == "disabled_stopped" then
					ctx.trains[key] = stock(s, "locomotive", sx - 7, y)
					go(ctx.trains[key], key)
					if key == "disabled_stopped" then ctx.later = disable_by_circuit(s, st, sx + 2.5, y + 2.5, "=") end
				elseif key == "disabled" then
					disable_by_circuit(s, st, sx + 2.5, y + 2.5, ">")
				elseif key == "limit_0" then
					st.trains_limit = 0
				end
			end
			return ctx
		end,
		facts = function(ctx)
			local out = {}
			for _, key in ipairs(ctx.order) do
				out[key] = stop_fact(ctx.stops[key])
				out[key].train = train_fact(ctx.trains[key])
			end
			return out
		end,
		shots = {
			{name = "night", at = {0, -1}, zoom = 1.1, daytime = 0.5, wait = 600},
			{name = "blink", at = {0, -1}, zoom = 1.1, daytime = 0, run = function(ctx)
				-- the stopped train is in by now: disable its stop, and start the passing train
				ctx.later.circuit_condition = {first_signal = {type = "virtual", name = "signal-A"}, comparator = ">",
					constant = 0}
				go(ctx.trains.passing, "passing_end")
			end, series = {count = 24, every = 5, size = {1920, 1080}}},
		},
	})

	-- Row 40: trains at night.
	api.scene("trains_night_lights", {
		power = false,
		size = 128,
		build = function(s)
			night(s)
			local ctx = {trains = {}, order = {"moving", "at_signal", "at_stop", "manual", "both_ends"}}
			for i, key in ipairs(ctx.order) do
				local y = -17 + (i - 1) * 8
				track(s, -41, 41, y)
				label(s, -36, y + 3, key)
				local loco = stock(s, "locomotive", -10, y)
				stock(s, "cargo-wagon", -17, y)
				ctx.trains[key] = loco
				if key == "moving" then
					stop(s, 39, y, key)
				elseif key == "at_signal" then
					stop(s, 39, y, key)
					local sig = make(s, "rail-signal", 0.5, y + 1.5, west)
					local c = make(s, "constant-combinator", 0.5, y + 3.5)
					api.wire(c, sig)
					local cb = sig.get_or_create_control_behavior()
					cb.close_signal = true
					cb.circuit_condition = {first_signal = {type = "virtual", name = "signal-A"}, comparator = "=", constant = 0}
					go(loco, key)
				elseif key == "at_stop" then
					stop(s, -3, y, key)
					go(loco, key)
				elseif key == "both_ends" then
					stock(s, "locomotive", -24, y, west)
					stop(s, -3, y, key)
					go(loco, key)
				else
					loco.insert{name = "nuclear-fuel", count = 1}
					loco.train.manual_mode = true
				end
			end
			return ctx
		end,
		facts = function(ctx)
			local out = {}
			for _, key in ipairs(ctx.order) do out[key] = train_fact(ctx.trains[key]) end
			return out
		end,
		shots = {
			{name = "all", at = {-4, -1}, zoom = 0.9, daytime = 0.5, wait = 600},
			{name = "moving", at = {-4, -1}, zoom = 0.9, daytime = 0.5, run = function(ctx)
				go(ctx.trains.moving, "moving")
			end, series = {count = 3, every = 45, size = {1920, 1080}}},
		},
	})

	-- Row 41: cargo and fluid wagons arriving, waiting 240 ticks and leaving.
	api.scene("trains_doors", {
		size = 128,
		build = function(s)
			local ctx = {trains = {}, wagons = {}, order = {"inserters_one_side", "inserters_idle", "no_inserters", "fluid_pump"}}
			for i, key in ipairs(ctx.order) do
				local y = -13 + (i - 1) * 8
				track(s, -41, 41, y)
				label(s, -24, y - 2, key)
				stop(s, 1, y, key)
				stop(s, 39, y, key .. "_away")
				ctx.trains[key] = stock(s, "locomotive", -18, y)
				local fluid = key == "fluid_pump"
				ctx.wagons[key] = stock(s, fluid and "fluid-wagon" or "cargo-wagon", -25, y)
				if key == "inserters_one_side" or key == "inserters_idle" then
					for x = -11, -7 do
						make(s, "fast-inserter", x + 0.5, y + 1.5, defines.direction.south)
						local chest = make(s, "steel-chest", x + 0.5, y + 2.5)
						if key == "inserters_one_side" then chest.insert{name = "iron-plate", count = 800} end
					end
				elseif fluid then
					make(s, "pump", -9.5, y + 2, north)
					local tank = make(s, "storage-tank", -8.5, y + 4.5, north)
					tank.insert_fluid{name = "water", amount = 25000}
				end
			end
			return ctx
		end,
		facts = function(ctx)
			local out = {}
			for _, key in ipairs(ctx.order) do
				local w = ctx.wagons[key]
				out[key] = {train = train_fact(ctx.trains[key]), wagon_x = w.position.x}
				if w.type == "cargo-wagon" then
					out[key].items = w.get_inventory(defines.inventory.cargo_wagon).get_item_count()
				else
					out[key].fluid = w.get_fluid_count()
				end
			end
			return out
		end,
		shots = {
			{name = "run", at = {-8, -1}, zoom = 1.1, wait = 0, run = function(ctx)
				for _, key in ipairs(ctx.order) do go(ctx.trains[key], {key, key .. "_away"}, 300) end
			end, series = {count = 40, every = 15, size = {1920, 1080}}},
			{name = "alt", at = {-8, -1}, zoom = 1.25, alt = true, wait = 30, run = function(ctx)
				-- fresh wagons where the trains stood, for the Alt-mode picture
				for i, key in ipairs(ctx.order) do
					local y = -13 + (i - 1) * 8
					for _, e in pairs(ctx.surface.find_entities_filtered{area = {{-20, y - 0.5}, {4, y + 0.5}},
						type = {"locomotive", "cargo-wagon", "fluid-wagon"}}) do e.destroy() end
					local w = stock(ctx.surface, key == "fluid_pump" and "fluid-wagon" or "cargo-wagon", -9, y)
					if w.type == "cargo-wagon" then w.insert{name = "iron-plate", count = 50}
					else w.insert_fluid{name = "water", amount = 10000} end
				end
			end},
		},
	})

	-- Row 42: beacons, top row powered, bottom row not.
	api.scene("trains_beacons", {
		power = false,
		size = 96,
		build = function(s)
			local kinds = {
				{"none"}, {"speed x2", "speed-module", "speed-module"},
				{"efficiency x2", "efficiency-module", "efficiency-module"},
				{"speed+efficiency", "speed-module", "efficiency-module"},
				{"speed x1", "speed-module"}, {"efficiency x1", "efficiency-module"},
			}
			local ctx = {beacons = {}}
			local eei = make(s, "electric-energy-interface", -22, -8)
			eei.electric_buffer_size = 1e12
			eei.power_production = 1e10
			eei.energy = 1e12
			for x = -18, 18, 12 do make(s, "substation", x, -9) end
			make(s, "substation", -21, -9)
			for row, y in ipairs({-4, 8}) do
				for i, kind in ipairs(kinds) do
					local x = -17.5 + (i - 1) * 7
					local b = make(s, "beacon", x, y)
					for slot = 2, #kind do b.get_module_inventory().insert{name = kind[slot], count = 1} end
					local key = (row == 1 and "powered: " or "unpowered: ") .. kind[1]
					label(s, x, y + 2, key)
					ctx.beacons[key] = b
				end
			end
			return ctx
		end,
		facts = function(ctx)
			local out = {}
			for key, b in pairs(ctx.beacons) do
				out[key] = {energy = b.energy, modules = b.get_module_inventory().get_item_count()}
			end
			return out
		end,
		shots = {
			{name = "alt_off", at = {0, 2}, zoom = 1.6, daytime = 0, wait = 60},
			{name = "anim", at = {0, 2}, zoom = 1.6, daytime = 0, series = {count = 4, every = 23, size = {1920, 1080}}},
			{name = "night", at = {0, 2}, zoom = 1.6, daytime = 0.5},
		},
	})

	-- Row 43: reactor, exchanger and pipe held at set temperatures.
	api.scene("trains_heat", {
		power = false,
		size = 96,
		build = function(s)
			local ctx = {things = {}}
			for i, t in ipairs({300, 360, 400, 600, 900, 1000}) do
				local x = -20 + (i - 1) * 8
				local list = {make(s, "nuclear-reactor", x + 0.5, -6.5), make(s, "heat-exchanger", x + 0.5, 1, north)}
				for j = 0, 3 do list[#list + 1] = make(s, "heat-pipe", x + 0.5, 5.5 + j) end
				for _, e in ipairs(list) do e.temperature = t end
				label(s, x + 0.5, 10, t .. " C")
				ctx.things[tostring(t)] = list
			end
			return ctx
		end,
		facts = function(ctx)
			local out = {}
			for t, list in pairs(ctx.things) do
				out[t] = {reactor = list[1].temperature, exchanger = list[2].temperature, pipe = list[3].temperature}
			end
			return out
		end,
		shots = {
			{name = "day", at = {0, 1}, zoom = 1.25, daytime = 0, wait = 60},
			{name = "night", at = {0, 1}, zoom = 1.25, daytime = 0.5},
		},
	})

	-- the lab has a grid of substations: take away what is under a hover scene
	local function clear(s, ox, oy, w, h)
		s.request_to_generate_chunks({ox, oy}, 3)
		s.force_generate_chunk_requests()
		for _, e in pairs(s.find_entities_filtered{area = {{ox - w, oy - h}, {ox + w, oy + h}}}) do
			if e.type ~= "character" then e.destroy() end
		end
	end

	-- Row 44: three named stops (free, full, disabled) and tanks at set levels.
	local function names_build(s, ox, oy)
		local ctx = {stops = {}, tanks = {}}
		for i, key in ipairs({"Free station", "Full station", "Disabled station"}) do
			local x = ox - 15 + (i - 1) * 14
			track(s, x - 5, x + 5, oy - 5)
			ctx.stops[key] = stop(s, x + 3, oy - 5, key)
		end
		ctx.stops["Full station"].trains_limit = 0
		disable_by_circuit(s, ctx.stops["Disabled station"], ox + 18.5, oy - 2.5, ">")
		for i, fill in ipairs({{"water", 0}, {"water", 2500}, {"water", 12500}, {"crude-oil", 12500}, {"water", 25000}}) do
			local x = ox - 12.5 + (i - 1) * 6
			local t = make(s, "storage-tank", x, oy + 4.5, north)
			if fill[2] > 0 then t.insert_fluid{name = fill[1], amount = fill[2]} end
			label(s, x, oy + 7, fill[1] .. " " .. fill[2] / 250 .. "%")
			ctx.tanks[i] = t
		end
		return ctx
	end

	api.scene("trains_names", {
		size = 96,
		build = function(s) return names_build(s, 1, 0) end,
		facts = function(ctx)
			local out = {tanks = {}}
			for key, st in pairs(ctx.stops) do out[key] = stop_fact(st) end
			for i, t in ipairs(ctx.tanks) do out.tanks[i] = t.get_fluid_count() end
			return out
		end,
		shots = {
			{name = "alt_off", at = {1, 0}, zoom = 1.5, daytime = 0, wait = 60},
			{name = "alt_on", at = {1, 0}, zoom = 1.5, daytime = 0, alt = true},
		},
	})

	-- The tank's window, and the stop names on the map (white, red disabled, blue full).
	api.hover("trains_names_windows", 1200, function(p)
		local s = api.lab()
		local ox, oy = -99, -100    -- an empty corner of the lab
		clear(s, ox, oy, 24, 10)
		local ctx = names_build(s, ox, oy)
		api.move_next_to(p, ctx.tanks[3])
		p.opened = ctx.tanks[3]
		p.force.chart(s, {{ox - 40, oy - 30}, {ox + 40, oy + 30}})
		local actions = {{"move", 300, 900}, {"wait", 1.0}, {"grab", "acc_trains_names_tank_gui"}, {"key", "escape"},
			{"wait", 4.0}}
		pcall(function()
			local m = p.map_view_settings
			m["show-train-station-names"] = true
			p.map_view_settings = m
		end)
		-- the map is shown by the second hover step; keep where to look
		storage.trains_map = {s.index, ox, oy - 5}
		return actions
	end)
	api.hover("trains_names_map", 600, function(p)
		local at = storage.trains_map or error("run trains_names_windows first")
		api.character_of(p)
		p.set_controller{type = defines.controllers.remote, surface = game.surfaces[at[1]], position = {at[2], at[3]}}
		p.zoom = 0.12
		log("[f3d-ui-capture] station names on map: " .. serpent.line(p.map_view_settings["show-train-station-names"]))
		return {{"move", 300, 900}, {"wait", 3.0}, {"grab", "acc_trains_names_map"}}
	end)

	-- Row 45: a ground rail to the west, an elevated rail to the east, on one line.
	local function rail_build(s, ox, oy)
		clear(s, ox, oy, 34, 12)
		track(s, ox - 26, ox - 16, oy)
		local high = {}
		for x = ox + 12, ox + 28, 2 do high[#high + 1] = make(s, "elevated-straight-rail", x, oy, east) end
		return {high = high}
	end

	api.scene("trains_rail_build", {
		power = false,
		size = 96,
		build = function(s) return rail_build(s, 1, 1) end,
		facts = function(ctx) return {elevated_pieces = #ctx.high} end,
	})

	-- anchor the planner on the ground rail, then point at the elevated rail with and without Shift
	api.hover("trains_rail_shift", 900, function(p)
		local s = api.lab()
		local ox, oy = -99, -59
		rail_build(s, ox, oy)
		local c = api.character_of(p)
		p.teleport({ox, oy + 6}, s)
		c = p.character
		c.insert{name = "rail-ramp", count = 4}
		c.insert{name = "rail-support", count = 20}
		p.cursor_stack.set_stack{name = "rail", count = 100}
		p.zoom = 1
		local function at(dx, dy) return api.screen_of(p, {x = ox + dx, y = oy + dy}) end
		local ax, ay = at(-14.5, 0)       -- the arrow past the ground rail's east end
		local ex, ey = at(16, -3)         -- the elevated rail is drawn about 3 tiles up
		return {
			{"move", ax, ay}, {"wait", 1.0}, {"grab", "acc_trains_rail_shift_arrows"}, {"click", "left"}, {"wait", 0.6},
			{"move", ex, ey}, {"wait", 1.4}, {"grab", "acc_trains_rail_shift_plain"},
			{"hold", "shift"}, {"wait", 1.4}, {"grab", "acc_trains_rail_shift_held"},
			{"move", ex, ey + 96}, {"wait", 1.4}, {"grab", "acc_trains_rail_shift_held_low"},
			{"move", ex, ey}, {"wait", 0.6}, {"click", "left"}, {"wait", 1.0}, {"grab", "acc_trains_rail_shift_clicked"},
			{"release", "shift"}, {"key", "q"}, {"wait", 0.4},
		}
	end)
end
