-- In-game checks of "Closer to Factorio 1" section W8 (world and sound): status lamps, ore
-- stages, fish, rising worms and turrets, Alt-mode icons, the build puff and the artillery flare.
-- Sounds are not here: they need ears.

local STATES = {"working", "full_output", "missing_fluid", "no_power", "low_power", "disabled", "no_ore", "deconstruct"}

return function(api)
	local function make(s, name, x, y, extra)
		local t = {name = name, position = {x, y}, force = "player"}
		for k, v in pairs(extra or {}) do t[k] = v end
		local e = s.create_entity(t)
		if not e then error("could not create " .. name .. " at " .. x .. "," .. y) end
		return e
	end

	local function status_name(e)
		for k, v in pairs(defines.entity_status) do
			if v == e.status then return k end
		end
		return tostring(e.status)
	end

	-- one drill in one state, on its own little power network
	local function drill(s, force, name, state, x, y)
		local half = name == "big-mining-drill" and 2 or 1
		if state ~= "no_ore" then
			local ore = state == "missing_fluid" and "uranium-ore" or "iron-ore"
			for dx = -half, half do
				for dy = -half, half do make(s, ore, x + dx, y + dy, {amount = 100000, force = "neutral"}) end
			end
		end
		local d = make(s, name, x, y, {direction = defines.direction.north})
		if state ~= "no_power" then
			make(s, "medium-electric-pole", x - half - 1.5, y + 0.5)
			local eei = make(s, "electric-energy-interface", x - half - 3.5, y + 0.5)
			local low = state == "low_power"
			eei.power_production = low and (half == 2 and 1500 or 450) or 1e7
			eei.electric_buffer_size = low and eei.power_production or 1e8
			eei.energy = low and 0 or 1e8
		end
		local drop = d.drop_position
		if state ~= "no_ore" then
			local chest = make(s, "steel-chest", math.floor(drop.x) + 0.5, math.floor(drop.y) + 0.5)
			if state == "full_output" then
				chest.get_inventory(defines.inventory.chest).insert{name = "copper-plate", count = 100000}
			end
		end
		if state == "disabled" then
			local c = make(s, "constant-combinator", x + half + 1.5, y + 0.5)
			d.get_wire_connector(defines.wire_connector_id.circuit_red, true)
				.connect_to(c.get_wire_connector(defines.wire_connector_id.circuit_red, true))
			local cb = d.get_or_create_control_behavior()
			cb.circuit_enable_disable = true
			cb.circuit_condition = {comparator = ">", first_signal = {type = "virtual", name = "signal-A"}, constant = 0}
		end
		if state == "deconstruct" then d.order_deconstruction(force) end
		return d
	end

	-- two rows of four, in STATES order, left to right then down
	local function drill_grid(s, force, name, ox, oy, out)
		for i, state in ipairs(STATES) do
			local x = ox + ((i - 1) % 4) * 16
			local y = oy + math.floor((i - 1) / 4) * 14
			out[#out + 1] = {state = state, drill = drill(s, force, name, state, x + 0.5, y + 0.5)}
		end
	end

	local function drill_facts(list)
		local out = {}
		for _, r in ipairs(list) do
			out[#out + 1] = r.drill.name .. " " .. r.state .. " = " .. status_name(r.drill)
		end
		return out
	end

	api.scene("world_lamps", {
		power = false, size = 192,
		build = function(s, force)
			local e, b = {}, {}
			drill_grid(s, force, "electric-mining-drill", -26, -38, e)
			drill_grid(s, force, "big-mining-drill", -26, 18, b)
			return {electric = e, big = b}
		end,
		facts = function(ctx) return {electric = drill_facts(ctx.electric), big = drill_facts(ctx.big)} end,
		shots = {
			-- night, so the lamps stand out; 3 pictures half a second apart show any blinking
			{name = "electric", at = {-3, -31}, zoom = 1.5, daytime = 0.5, wait = 240, series = {count = 3, every = 17, size = {1920, 1080}}},
			{name = "big", at = {-3, 25}, zoom = 1.5, daytime = 0.5, series = {count = 3, every = 17, size = {1920, 1080}}},
			{name = "electric_day", at = {-3, -31}, zoom = 1.5, daytime = 0},
		},
	})

	-- ore amounts across the eight stage_counts, then one tile emptied step by step
	local AMOUNTS = {20000, 9000, 5000, 2000, 1000, 300, 100, 1}
	local function set_one(n)
		return function(ctx) ctx.one.amount = n end
	end
	api.scene("world_ore", {
		build = function(s)
			local row = {}
			for i, n in ipairs(AMOUNTS) do
				row[i] = make(s, "iron-ore", -8 + i * 2 + 0.5, 0.5, {amount = n, force = "neutral"})
			end
			local one = make(s, "iron-ore", 0.5, 4.5, {amount = 20000, force = "neutral"})
			return {row = row, one = one}
		end,
		facts = function(ctx)
			local out = {}
			for i, e in ipairs(ctx.row) do out[i] = {amount = e.amount, variation = e.graphics_variation} end
			return {row = out, one = {amount = ctx.one.amount, variation = ctx.one.graphics_variation}}
		end,
		shots = {
			{name = "full", at = {1.5, 2.5}, zoom = 3, daytime = 0, wait = 10},
			{name = "one_at_100", at = {1.5, 2.5}, zoom = 3, daytime = 0, wait = 10, run = set_one(100)},
			{name = "one_at_1", at = {1.5, 2.5}, zoom = 3, daytime = 0, wait = 10, run = set_one(1)},
		},
	})

	local function fish_at(ctx)
		local out = {}
		for i, f in ipairs(ctx.fish) do
			out[i] = f.valid and string.format("%.2f,%.2f", f.position.x, f.position.y) or "gone"
		end
		return table.concat(out, " ")
	end
	api.scene("world_fish", {
		build = function(s)
			local water = {}
			for x = -10, 9 do
				for y = -7, 6 do water[#water + 1] = {name = "water", position = {x, y}} end
			end
			s.set_tiles(water)
			local fish = {}
			for i = 1, 6 do fish[i] = make(s, "fish", -8 + ((i - 1) % 3) * 7, -3 + math.floor((i - 1) / 3) * 6, {force = "neutral"}) end
			return {fish = fish}
		end,
		facts = function(ctx) return {tick = game.tick, built = ctx.built, fish = fish_at(ctx)} end,
		shots = {
			{name = "lake", at = {0, 0}, zoom = 2, daytime = 0, series = {count = 4, every = 600},
				note = function(ctx) return "fish at the end: " .. fish_at(ctx) end},
		},
	})

	-- Small worm: range 25, prepare_range 33. Each thing stands 29 tiles away, far from the other worms.
	local APPROACHERS = {"nothing", "character", "tank", "spidertron", "construction-robot"}
	local worm_shots = {}
	for i, name in ipairs(APPROACHERS) do
		worm_shots[i] = {name = name:gsub("%-", "_"), at = {(i - 3) * 100, 0}, zoom = 3, daytime = 0, wait = i == 1 and 300 or 0}
	end
	api.scene("world_worms", {
		size = 576, power = false,
		build = function(s)
			s.peaceful_mode = false
			local worms = {}
			for i, name in ipairs(APPROACHERS) do
				local x = (i - 3) * 100
				local worm = make(s, "small-worm-turret", x, 0, {force = "enemy"})
				if name ~= "nothing" then
					local a = make(s, name, x, 29)
					a.destructible = false
				end
				worms[i] = worm
			end
			return {worms = worms}
		end,
		facts = function(ctx)
			local out = {}
			for i, w in ipairs(ctx.worms) do out[i] = APPROACHERS[i] .. (w.valid and " worm alive" or " worm gone") end
			return out
		end,
		shots = worm_shots,
	})

	-- Gun turret: range 18. A held biter outside it, one inside it, and none.
	local TURRETS = {{name = "no_biter"}, {name = "biter_at_22", d = 22}, {name = "biter_at_15", d = 15}}
	local turret_shots = {}
	for i, t in ipairs(TURRETS) do
		turret_shots[i] = {name = t.name, at = {(i - 2) * 80, 0}, zoom = 4, daytime = 0, wait = i == 1 and 180 or 0}
	end
	api.scene("world_turrets", {
		size = 256, power = false,
		build = function(s)
			s.peaceful_mode = false
			local out = {}
			for i, t in ipairs(TURRETS) do
				local x = (i - 2) * 80
				local gun = make(s, "gun-turret", x, 0)
				gun.insert{name = "firearm-magazine", count = 100}
				if t.d then
					local b = make(s, "small-biter", x, -t.d, {force = "enemy"})
					b.disabled_by_script = true
					b.destructible = false
				end
				out[i] = gun
			end
			return {guns = out}
		end,
		facts = function(ctx)
			local out = {}
			for i, g in ipairs(ctx.guns) do
				out[i] = TURRETS[i].name .. " = " .. status_name(g) .. (g.shooting_target and " has a target" or "")
			end
			return out
		end,
		shots = turret_shots,
	})

	-- Alt-mode: what gets icons. Left to right, see the facts for the names.
	local function load_up(e, items, fluid)
		for _, it in ipairs(items or {}) do
			local stack = {name = it[1], count = it[2]}
			if e.insert(stack) == 0 and e.get_fuel_inventory() then e.get_fuel_inventory().insert(stack) end
		end
		if fluid then e.insert_fluid{name = fluid, amount = 1000} end
		return e
	end
	api.scene("world_alt", {
		size = 192,
		build = function(s)
			local things = {}
			local function add(name, x, y, items, fluid)
				things[#things + 1] = load_up(make(s, name, x, y), items, fluid)
			end
			-- machines and ground vehicles
			add("artillery-turret", -18.5, -8.5, {{"artillery-shell", 5}})
			add("nuclear-reactor", -12.5, -8.5, {{"uranium-fuel-cell", 5}})
			-- it burns 40 MW, so long-lasting fuel
			add("heating-tower", -7.5, -8.5, {{"rocket-fuel", 20}})
			add("boiler", -2.5, -8, {{"coal", 5}}, "water")
			add("heat-exchanger", 2.5, -8, nil, "water")
			add("car", 7.5, -8, {{"coal", 5}, {"firearm-magazine", 5}, {"iron-plate", 50}})
			add("tank", 11.5, -8, {{"coal", 5}, {"cannon-shell", 5}, {"iron-plate", 50}})
			add("spidertron", 16.5, -8, {{"rocket", 5}, {"iron-plate", 50}})
			-- rolling stock on one straight track
			for x = -23, 23, 2 do make(s, "straight-rail", x, 5, {direction = defines.direction.east}) end
			local function wagon(name, x, items, fluid)
				things[#things + 1] = load_up(make(s, name, x, 5, {orientation = 0.25}), items, fluid)
			end
			wagon("artillery-wagon", -14, {{"artillery-shell", 5}})
			wagon("fluid-wagon", -5, nil, "crude-oil")
			wagon("cargo-wagon", 4, {{"iron-plate", 100}})
			wagon("locomotive", 13, {{"coal", 20}})
			return {things = things}
		end,
		facts = function(ctx)
			local out = {}
			for i, e in ipairs(ctx.things) do
				local items = 0
				for k = 1, e.get_max_inventory_index() do
					local inv = e.get_inventory(k)
					if inv then items = items + inv.get_item_count() end
				end
				local fluid = {}
				for n in pairs(e.get_fluid_contents()) do fluid[#fluid + 1] = n end
				local fuel = e.get_fuel_inventory()
				out[i] = e.name .. ": fuel " .. (fuel and fuel.get_item_count() or 0) .. " items " .. items .. " " .. table.concat(fluid, ",")
			end
			return out
		end,
		shots = {
			{name = "machines", at = {-1, -8}, zoom = 1.5, alt = true, daytime = 0, wait = 30},
			{name = "wagons", at = {0, 5}, zoom = 1.8, alt = true, daytime = 0},
		},
	})

	-- The puff when something is placed (smoke-building lives 45 ticks).
	api.scene("world_puff", {
		build = function() return {} end,
		facts = function(ctx) return {machines = ctx.surface.count_entities_filtered{name = "assembling-machine-1"}} end,
		shots = {
			{name = "place", at = {0.5, 0.5}, zoom = 4, daytime = 0, series = {count = 4, every = 8},
				run = function(ctx)
					ctx.surface.create_entity{name = "assembling-machine-1", position = {0.5, 0.5}, force = "player",
						create_build_effect_smoke = true}
				end},
		},
	})

	local function flare(s, x, y)
		return s.create_entity{name = "artillery-flare", position = {x, y}, force = "player",
			movement = {0, 0}, height = 0, vertical_speed = 0, frame_speed = 1}
	end
	api.scene("world_flare", {
		build = function() return {} end,
		facts = function(ctx) return {flares = ctx.surface.count_entities_filtered{name = "artillery-flare"}} end,
		shots = {
			{name = "ground", at = {0, 0}, zoom = 2, daytime = 0, wait = 60, run = function(ctx) flare(ctx.surface, 0, 0) end},
		},
	})

	-- The flare on the map: a map view over one, a long way from the character.
	api.hover("world_flare_map", 300, function(p)
		local c = api.character_of(p)
		local s = c.surface
		local at = {x = c.position.x + 40, y = c.position.y}
		p.force.chart(s, {{at.x - 100, at.y - 100}, {at.x + 100, at.y + 100}})
		local f = flare(s, at.x, at.y)
		log("[world_flare_map] flare " .. (f and "made" or "not made"))
		p.set_controller{type = defines.controllers.remote, position = at, surface = s}
		p.zoom = 0.1
		return {{"wait", 3}, {"grab", "acc_world_flare_map"}, {"wheel", -6}, {"wait", 1.5},
			{"grab", "acc_world_flare_map_far"}}
	end)
end
