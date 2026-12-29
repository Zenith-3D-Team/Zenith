-- Section S10 checks 1-6: platform tiles hit, items overboard, a big asteroid splitting, each
-- planet's air, the newer Space Age machines, the hub panel's numbers.

return function(api)
	local FOUNDATION = "space-platform-foundation"

	local function must(e, what)
		if not e then error("could not place " .. what) end
		return e
	end

	-- A paused platform over Nauvis with foundation from -12 to 11 round the hub, powered if asked.
	local function platform(name, power)
		local pl = game.forces.player.create_space_platform{name = name, planet = "nauvis", starter_pack = "space-platform-starter-pack"}
		pl.apply_starter_pack()
		pl.paused = true
		local s = pl.surface
		local tiles = {}
		for x = -12, 11 do for y = -12, 11 do tiles[#tiles + 1] = {name = FOUNDATION, position = {x, y}} end end
		s.set_tiles(tiles)
		if power then
			local eei = must(s.create_entity{name = "electric-energy-interface", position = {-6, 8}, force = "player"}, "power")
			eei.power_production = 1e9
			eei.electric_buffer_size = 1e10
			s.create_entity{name = "substation", position = {-9, 2}, force = "player"}
		end
		return pl
	end

	local function damaged(pl)
		local out = {}
		for _, t in pairs(pl.damaged_tiles) do out[#out + 1] = {t.position.x, t.position.y, t.damage} end
		return out
	end

	local function holes(pl)
		local n = 0
		for x = -12, 11 do for y = -12, 11 do if pl.surface.get_tile(x, y).name == "empty-space" then n = n + 1 end end end
		return n
	end

	local function asteroids(s)
		local out = {}
		for _, e in pairs(s.find_entities_filtered{type = "asteroid"}) do
			out[#out + 1] = {e.name, e.position.x, e.position.y}
		end
		return out
	end

	-- Row 68. Tiles with 10, 25, 40 and 49 of their 50 health gone on the east edge; then tiles
	-- destroyed (a strip cut off falls with them); then a medium asteroid flying into the north edge.
	local function lose(ctx)
		local pl = ctx.pl
		for y = -3, -1 do pl.damage_tile{position = {11, y}, damage = 100} end
		for y = -12, 11 do pl.damage_tile{position = {-9, y}, damage = 100} end
	end
	local function hit(ctx)
		must(ctx.surface.create_entity{name = "medium-metallic-asteroid", position = {3, -22}, velocity = {0, 0.2}}, "asteroid")
	end
	api.scene("space_tiles", {power = false, size = 32,
		build = function()
			local pl = platform("check tiles")
			local marks = {{2, 10}, {4, 25}, {6, 40}, {8, 49}}
			for _, m in ipairs(marks) do pl.damage_tile{position = {11, m[1]}, damage = m[2]} end
			return {pl = pl, surface = pl.surface}
		end,
		facts = function(ctx)
			if not ctx.ran then
				local out = {damaged = damaged(ctx.pl)}
				lose(ctx)
				hit(ctx)
				ctx.ran = true
				return out
			end
			return {damaged = damaged(ctx.pl), holes = holes(ctx.pl), cut_strip = ctx.surface.get_tile(-12, 0).name, asteroids = asteroids(ctx.surface)}
		end,
		read = function(ctx)
			return {damaged = damaged(ctx.pl), holes = holes(ctx.pl), cut_strip = ctx.surface.get_tile(-12, 0).name, asteroids = asteroids(ctx.surface)}
		end,
		shots = {
			{name = "damaged", at = {8, 5}, zoom = 3, wait = 30},
			{name = "lost", at = {4, -2}, zoom = 1.5, run = lose, series = {count = 6, every = 5}},
			{name = "hit", at = {3, -11}, zoom = 2, run = hit, series = {count = 10, every = 8}},
		},
	})

	-- Row 69. An inserter putting stone off the west edge and one iron plate thrown from the east.
	-- Hub trash is not thrown: over a planet it goes down in a cargo pod, in flight it stays.
	local function ejected(pl)
		local out = {}
		for _, i in pairs(pl.ejected_items) do
			out[#out + 1] = {item = i.item.name.name or i.item.name, position = i.position, movement = i.movement,
				born = i.creation_tick, dies = i.expiration_tick}
		end
		return out
	end
	api.scene("space_overboard", {power = false, size = 32,
		build = function()
			local pl = platform("check overboard", true)
			local s = pl.surface
			must(s.create_entity{name = "inserter", position = {-11.5, 0.5}, direction = defines.direction.east, force = "player"}, "inserter")
			must(s.create_entity{name = "steel-chest", position = {-10.5, 0.5}, force = "player"}, "chest").insert{name = "stone", count = 200}
			pl.eject_item({name = "iron-plate", count = 1}, {13, 0}, {1, 0})
			return {pl = pl, surface = s}
		end,
		facts = function(ctx)
			local e = ejected(ctx.pl)
			return {count = #e, first = e[1], last = e[#e], tick = game.tick}
		end,
		shots = {
			{name = "drift", at = {-15, 0}, zoom = 2, wait = 400, series = {count = 4, every = 30}},
			-- one plate from its throw to past its 1500 ticks
			{name = "plate", at = {17, 0}, zoom = 2, run = function(ctx)
				ctx.pl.eject_item({name = "iron-plate", count = 1}, {13, 0}, {1, 0})
			end, series = {count = 9, every = 190}},
		},
	})

	-- Row 70. One big asteroid in open space, killed: three medium ones appear round its place.
	local function kill(ctx)
		if ctx.big.valid then ctx.big.die() end
	end
	api.scene("space_split", {power = false, size = 32,
		build = function()
			local pl = platform("check split")
			local big = must(pl.surface.create_entity{name = "big-metallic-asteroid", position = {28, 0}}, "asteroid")
			return {pl = pl, surface = pl.surface, big = big}
		end,
		facts = function(ctx)
			kill(ctx)
			return {big_left = ctx.big.valid, pieces = asteroids(ctx.surface)}
		end,
		read = function(ctx) return {big_left = ctx.big.valid, pieces = asteroids(ctx.surface)} end,
		shots = {
			{name = "whole", at = {28, 0}, zoom = 2, wait = 30},
			{name = "split", at = {28, 0}, zoom = 2, run = kill, series = {count = 6, every = 6}},
		},
	})

	-- Row 71. The same few things on each planet, the character beside them, at noon and midnight.
	-- Mouse steps, not scenes: Gleba's rain and Aquilo's snow are made round a player only.
	local function air(planet)
		local p = game.planets[planet]
		local s = p.surface or p.create_surface()
		s.request_to_generate_chunks({0, 0}, 3)
		s.force_generate_chunk_requests()
		s.peaceful_mode = true
		game.forces.player.chart(s, {{-64, -64}, {64, 64}})
		local at = s.find_non_colliding_position("character", {0, 0}, 80, 1) or {x = 0, y = 0}
		if s.count_entities_filtered{name = "steel-chest", position = at, radius = 12} == 0 then
			for i, name in ipairs({"steel-chest", "substation", "small-lamp", "assembling-machine-2"}) do
				local spot = s.find_non_colliding_position(name, {at.x - 10 + i * 4, at.y - 4}, 20, 1)
				if spot then s.create_entity{name = name, position = spot, force = "player"} end
			end
		end
		return s, at
	end
	local PLANETS = {"vulcanus", "gleba", "fulgora", "aquilo"}
	api.scene("space_air", {power = false, size = 32,
		facts = function()
			local out = {}
			for _, n in ipairs(PLANETS) do
				local s, at = air(n)
				out[n] = {at = at, tile = s.get_tile(at.x, at.y).name, things = s.count_entities_filtered{position = at, radius = 14, force = "player"}}
			end
			return out
		end,
	})
	for _, planet in ipairs(PLANETS) do
		for _, time in ipairs({{"noon", 0}, {"night", 0.5}}) do
			local name = "space_air_" .. planet .. "_" .. time[1]
			api.hover(name, 600, function(p)
				api.character_of(p)
				local s, at = air(planet)
				p.teleport(at, s)
				s.always_day = false
				s.daytime = time[2]
				s.freeze_daytime = true
				p.zoom = 1
				return {{"move", 1500, 300}, {"wait", 8}, {"grab", "acc_" .. name}}
			end)
		end
	end

	-- Row 72. A stack inserter loading a belt with stacks of four.
	api.scene("space_stack", {
		build = function(s, force)
			force.bulk_inserter_capacity_bonus = 12
			force.belt_stack_size_bonus = 3
			for x = -5, 5 do
				s.create_entity{name = "turbo-transport-belt", position = {x + 0.5, -1.5}, direction = defines.direction.east, force = force}
			end
			local ins = must(s.create_entity{name = "stack-inserter", position = {0.5, -0.5}, direction = defines.direction.south, force = force}, "stack inserter")
			must(s.create_entity{name = "steel-chest", position = {0.5, 0.5}, force = force}, "chest").insert{name = "iron-plate", count = 800}
			s.create_entity{name = "substation", position = {-3, 2}, force = force}
			return {ins = ins}
		end,
		facts = function(ctx)
			local stacks = {}
			for i = 1, 2 do
				for _, it in pairs(ctx.ins.surface.find_entities_filtered{name = "turbo-transport-belt", position = {3.5, -1.5}}[1].get_transport_line(i).get_detailed_contents()) do
					stacks[#stacks + 1] = it.stack.count
				end
			end
			local h = ctx.ins.held_stack
			return {held = h.valid_for_read and h.count or 0, belt_stacks = stacks}
		end,
		shots = {{name = "arm", at = {0.5, -0.5}, zoom = 4, wait = 120, series = {count = 6, every = 4}}},
	})

	-- Row 72. A tesla turret and five behemoth biters in a line, each within a chain jump of the next.
	local function foes(ctx)
		for i = 1, 5 do
			ctx.surface.create_entity{name = "behemoth-biter", position = {i * 4 - 8, -14 - i}, force = "enemy"}
		end
	end
	api.scene("space_tesla", {
		build = function(s, force)
			local t = must(s.create_entity{name = "tesla-turret", position = {0, 0}, force = force}, "tesla turret")
			t.energy = 1e9
			s.create_entity{name = "substation", position = {4, 2}, force = force}
			return {turret = t}
		end,
		facts = function(ctx)
			if not ctx.ran then foes(ctx) ctx.ran = true end
			local hp = {}
			for _, e in pairs(ctx.surface.find_entities_filtered{force = "enemy"}) do hp[#hp + 1] = math.floor(e.health) end
			local beams = ctx.surface.count_entities_filtered{type = "beam"}
			return {enemy_health = hp, beams = beams, energy = ctx.turret.energy}
		end,
		read = function(ctx)
			local hp = {}
			for _, e in pairs(ctx.surface.find_entities_filtered{force = "enemy"}) do hp[#hp + 1] = math.floor(e.health) end
			return {enemy_health = hp, beams = ctx.surface.count_entities_filtered{type = "beam"}, energy = ctx.turret.energy}
		end,
		shots = {{name = "chain", at = {0, -9}, zoom = 1.5, wait = 0, run = foes, series = {count = 12, every = 5}}},
	})

	-- Row 72. A railgun turret facing north at three worms one behind the other.
	local function worms(ctx)
		for i = 1, 3 do
			ctx.surface.create_entity{name = "behemoth-worm-turret", position = {0, -10 - i * 7}, force = "enemy"}
		end
	end
	api.scene("space_railgun", {
		build = function(s, force)
			local t = must(s.create_entity{name = "railgun-turret", position = {0.5, 0.5}, direction = defines.direction.north, force = force}, "railgun turret")
			t.insert{name = "railgun-ammo", count = 10}
			t.energy = 1e9
			s.create_entity{name = "substation", position = {5, 2}, force = force}
			return {turret = t}
		end,
		facts = function(ctx)
			if not ctx.ran then worms(ctx) ctx.ran = game.tick end
			return {ticks = game.tick - ctx.ran, ammo = ctx.turret.get_inventory(defines.inventory.turret_ammo).get_item_count(),
				magazine = ctx.turret.get_inventory(defines.inventory.turret_ammo)[1].valid_for_read and ctx.turret.get_inventory(defines.inventory.turret_ammo)[1].ammo,
				worms = ctx.surface.count_entities_filtered{force = "enemy", type = "turret"}}
		end,
		read = function(ctx)
			local m = ctx.turret.get_inventory(defines.inventory.turret_ammo)[1]
			return {magazine = m.valid_for_read and m.ammo or 0, worms = ctx.surface.count_entities_filtered{force = "enemy", type = "turret"}}
		end,
		shots = {
			{name = "shot", at = {0, -22}, zoom = 0.75, run = worms, wait = 40, series = {count = 14, every = 6}},
		},
	})

	-- Row 72. A fusion reactor feeding a generator: plasma passes between their own connections
	-- only (no pipe carries it).
	api.scene("space_fusion", {
		build = function(s, force)
			local r = must(s.create_entity{name = "fusion-reactor", position = {0, 0}, force = force}, "reactor")
			local g = must(s.create_entity{name = "fusion-generator", position = {-0.5, -5.5}, force = force}, "generator")
			r.insert{name = "fusion-power-cell", count = 50}
			r.insert_fluid{name = "fluoroketone-cold", amount = 1000}
			s.create_entity{name = "substation", position = {6, 0}, force = force}
			-- a load, so the generator has something to feed
			local load = s.create_entity{name = "electric-energy-interface", position = {8, 4}, force = force}
			if load then load.power_production = 0 load.power_usage = 1e8 load.electric_buffer_size = 1e8 end
			return {r = r, g = g}
		end,
		facts = function(ctx)
			return {reactor = ctx.r.status, generator = ctx.g.status, plasma = ctx.g.get_fluid_count("fusion-plasma")}
		end,
		shots = {
			{name = "run", at = {0, -3}, zoom = 2, wait = 180, series = {count = 3, every = 10}},
			{name = "night", at = {0, -3}, zoom = 2, daytime = 0.5, wait = 10},
		},
	})

	-- Row 73. A platform in flight with two thrusters fed and a medium asteroid on the way, so the
	-- panel's Speed, Mass, Thrust and Damage taken lines all have something to show.
	local function flight(pl)
		local s = pl.surface
		for _, x in ipairs({-7, 7}) do
			local t = must(s.create_entity{name = "thruster", position = {x, 16}, force = "player"}, "thruster")
			t.insert_fluid{name = "thruster-fuel", amount = 1000}
			t.insert_fluid{name = "thruster-oxidizer", amount = 1000}
		end
		pl.force.unlock_space_location("vulcanus")
		pl.schedule = {current = 1, records = {{station = "vulcanus"}}}
		pl.paused = false
		pl.space_connection = "nauvis-vulcanus"
		pl.distance = 0.3
		s.create_entity{name = "medium-metallic-asteroid", position = {3, -30}, velocity = {0, 0.1}}
	end
	api.scene("space_hub", {power = false, size = 32,
		build = function()
			local pl = platform("check hub")
			flight(pl)
			return {pl = pl, surface = pl.surface}
		end,
		facts = function(ctx)
			return {speed = ctx.pl.speed, weight = ctx.pl.weight, holes = holes(ctx.pl), tick = game.tick}
		end,
	})
	api.hover("space_hub_panel", 700, function(p)
		api.character_of(p)
		local pl = platform("check hub panel")
		flight(pl)
		p.set_controller{type = defines.controllers.remote, position = pl.hub.position, surface = pl.surface}
		p.opened = pl.hub
		return {{"move", 1500, 900}, {"wait", 6}, {"grab", "acc_space_hub_window"}, {"key", "escape"}, {"wait", 1},
			{"grab", "acc_space_hub_panel"}}
	end)
end
