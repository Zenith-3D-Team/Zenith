-- Checks of rows 77 and 78 (docs/tracker/plans/factorio-accuracy.json): what radars and other
-- things reveal with a connected player, and how the map shows other forces' buildings.
-- A headless server charts nothing without a player, so these answer only in the window.

return function(api)
	-- what stands where; 320 tiles (10 chunks) apart, so their squares of 5 chunks do not meet
	local PLACES = {
		radar = {-320, -160}, unpowered = {0, -160}, spidertron = {320, -160},
		car = {-320, 160}, roboport = {0, 160}, landing_pad = {320, 160},
	}

	local function power(surface, force, x, y)
		surface.create_entity{name = "substation", position = {x, y + 9}, force = force}
		local eei = surface.create_entity{name = "electric-energy-interface", position = {x + 4, y + 9}, force = force}
		eei.electric_buffer_size = 1e9
		eei.power_production = 1e8
		eei.energy = 1e9
	end

	local function count(force, surface, x, y, r)
		local cx, cy = math.floor(x / 32), math.floor(y / 32)
		local charted, visible = 0, 0
		for i = cx - r, cx + r do
			for j = cy - r, cy + r do
				if force.is_chunk_charted(surface, {i, j}) then charted = charted + 1 end
				if force.is_chunk_visible(surface, {i, j}) then visible = visible + 1 end
			end
		end
		return {charted = charted, visible = visible, of = (2 * r + 1) ^ 2}
	end

	local function facts(ctx)
		local out = {tick = game.tick, after_build = game.tick - ctx.built}
		for name, at in pairs(PLACES) do
			out[name] = count(game.forces.player, ctx.surface, at[1], at[2], 4)
			local e = ctx.made[name]
			out[name].made = e ~= nil and e.valid
		end
		out.radar_status_working = ctx.made.radar.status == defines.entity_status.working
		out.unpowered_status_working = ctx.made.unpowered.status == defines.entity_status.working
		return out
	end

	api.scene("servers_radar", {
		size = 1024, power = false, chart = false,
		build = function(surface, force)
			local made = {}
			local names = {radar = "radar", unpowered = "radar", spidertron = "spidertron", car = "car",
				roboport = "roboport", landing_pad = "cargo-landing-pad"}
			for key, at in pairs(PLACES) do
				made[key] = surface.create_entity{name = names[key], position = at, force = force}
			end
			power(surface, force, PLACES.radar[1], PLACES.radar[2])
			power(surface, force, PLACES.roboport[1], PLACES.roboport[2])
			return {made = made}
		end,
		facts = facts,
		-- 75 s: the radar's first far sector or two (33 s each) as well as its near squares
		shots = {{name = "radar", at = {-320, -160}, zoom = 1, wait = 4500, note = facts}},
	})

	api.hover("servers_forces", 400, function(p)
		local c = api.character_of(p)
		local s, at = c.surface, c.position
		if not game.forces.f3d_enemy then game.create_force("f3d_enemy") end
		if not game.forces.f3d_ally then game.create_force("f3d_ally") end
		p.force.set_friend("f3d_ally", true)
		game.forces.f3d_ally.set_friend(p.force, true)
		local made = {}
		-- the same three things for each force: enemy east, friend west, own south
		for force, off in pairs({f3d_enemy = {24, -6}, f3d_ally = {-30, -6}, [p.force.name] = {-4, 14}}) do
			for i, name in ipairs({"assembling-machine-1", "steel-chest", "car"}) do
				local want = {at.x + off[1] + (i - 1) * 4, at.y + off[2]}
				local spot = s.find_non_colliding_position(name, want, 6, 0.5)
				local e = spot and s.create_entity{name = name, position = spot, force = force}
				made[#made + 1] = force .. " " .. name .. " " .. tostring(e ~= nil)
			end
		end
		p.force.chart(s, {{at.x - 96, at.y - 96}, {at.x + 96, at.y + 96}})
		log("[f3d-ui-capture] servers_forces: " .. table.concat(made, "; "))
		return {{"wait", 2}, {"key", "m"}, {"wait", 1.5}, {"grab", "acc_servers_forces_map"}, {"key", "escape"}}
	end)
end
