-- The in-game checks of docs/tracker/plans/factorio-accuracy.json: scenes and mouse steps that
-- show what Factorio really does. One file an area under checks/, each `return function(api)`.
-- Pictures (capture.py) and mouse steps (hover.py) run only when --only names them, so the
-- ordinary UI reference run is unchanged. tools/ui_reference/probe.py builds the same scenes on a
-- headless server and reads their facts, without a window.

local M = {}
local FILES = {"building", "networks", "trains", "windows_a", "windows_b", "world", "space", "servers", "owed"}
local scenes, order = {}, {}
local live = {}   -- scene name -> what its build returned (functions allowed: the game is never saved)
local series = {} -- pictures still to be taken: {tick, options}
local due         -- the tick a step waits for
local shot_of = {} -- step name -> {scene name, shot}
local ok_cfg, config = pcall(require, "config")
if not ok_cfg then config = {} end

local function surface_for(name, spec)
	local sname = "f3d-check-" .. name
	local s = game.surfaces[sname]
	if s then return s end
	local size = spec.size or 128
	if spec.planet then
		s = game.planets[spec.planet].surface or game.planets[spec.planet].create_surface()
	else
		s = game.create_surface(sname, {
			width = size, height = size, seed = 1, peaceful_mode = true,
			default_enable_all_autoplace_controls = false,
			autoplace_settings = {
				tile = {treat_missing_as_default = false, settings = {["grass-1"] = {}}},
				entity = {treat_missing_as_default = false, settings = {}},
				decorative = {treat_missing_as_default = false, settings = {}},
			},
		})
		s.always_day = true
	end
	s.request_to_generate_chunks({0, 0}, math.ceil(size / 64))
	s.force_generate_chunk_requests()
	if spec.power ~= false then
		if not s.has_global_electric_network then s.create_global_electric_network() end
		local eei = s.create_entity{name = "electric-energy-interface", position = {-size / 2 + 4, -size / 2 + 4}, force = "player"}
		if eei then
			eei.electric_buffer_size = 1e12
			eei.power_production = 1e10
			eei.energy = 1e12
		end
	end
	return s
end

local function build(name)
	if live[name] then return live[name] end
	local spec = scenes[name] or error("no scene " .. name)
	local s = surface_for(name, spec)
	local ctx = spec.build and spec.build(s, game.forces.player) or {}
	ctx.surface = ctx.surface or s
	if config.look and spec.chart ~= false then
		local r = (spec.size or 128) / 2
		game.forces.player.chart(ctx.surface, {{-r, -r}, {r, r}})
	end
	ctx.built = game.tick
	live[name] = ctx
	return ctx
end

local function shot_options(ctx, shot)
	local o = {surface = ctx.surface, position = shot.at or {0, 0}, zoom = shot.zoom or 2, show_gui = false,
		show_entity_info = shot.alt == true, daytime = shot.daytime, hide_clouds = true, force_render = true}
	if type(o.position) == "function" then o.position = o.position(ctx) end
	return o
end

-- look_run.py's runs are short: a long wait goes FAST times as quickly, except its last ticks.
local FAST, SLOW_TICKS = 5, 30
local function wait_seconds(ticks)
	return ticks <= SLOW_TICKS and ticks / 60 or (ticks - SLOW_TICKS) / (60 * FAST) + SLOW_TICKS / 60
end
local function shot_seconds(shot)
	local t = 0.7 + wait_seconds(shot.wait or 0)
	if shot.series then t = t + shot.series.count * (wait_seconds(shot.series.every) + 0.15) end
	return t
end
local function pace()
	local to = due
	for _, s in pairs(series) do if not to or s[1] < to then to = s[1] end end
	local speed = to and to - game.tick > SLOW_TICKS and FAST or 1
	if game.speed ~= speed then game.speed = speed end
end

-- Where a step's pictures are taken, its scene built but nothing started yet (for a second game that has to get there first).
function M.where(label)
	local of = shot_of[label]
	if not of then return nil end
	local o = shot_options(build(of[1]), of[2])
	local at = o.position
	return {scene = of[1], surface = o.surface.index, surface_name = o.surface.name, platform = o.surface.platform ~= nil, x = at.x or at[1], y = at.y or at[2],
		zoom = o.zoom, alt = o.show_entity_info, daytime = o.daytime}
end

function M.setup(api)
	-- api.scene("trains_stop", {build = function(surface, force) return ctx end, shots = {...}, facts = function(ctx) end})
	function api.scene(name, spec)
		scenes[name] = spec
		order[#order + 1] = name
		for _, shot in ipairs(spec.shots or {}) do
			local opts = {}
			local label = "acc_" .. name .. (shot.name and ("_" .. shot.name) or "")
			shot_of[label] = {name, shot}
			api.step(label, function()
				local ctx = build(name)
				-- the surface itself, not only the picture: lamps and lights follow the surface
				if shot.daytime and not ctx.surface.platform then
					ctx.surface.always_day, ctx.surface.freeze_daytime = false, true
					ctx.surface.daytime = shot.daytime
				end
				if shot.run then shot.run(ctx) end
				local from = game.tick
				due = from + (shot.wait or 0)
				local pictures = {label .. ".png"}
				local ticks = {(shot.wait or 0) + (shot.series and shot.series.count * shot.series.every or 0)}  -- when each is taken, from now
				for k, v in pairs(shot_options(ctx, shot)) do opts[k] = v end
				if shot.series then
					for i = 1, shot.series.count do
						local o = shot_options(ctx, shot)
						o.resolution = shot.series.size or {960, 540}
						o.path = api.out .. label .. string.format("_%02d.png", i)
						pictures[#pictures + 1] = label .. string.format("_%02d.png", i)
						ticks[#ticks + 1] = (shot.wait or 0) + i * shot.series.every
						series[#series + 1] = {from + (shot.wait or 0) + i * shot.series.every, o}
					end
				end
				return {
					ready = function()
						if game.tick < from + (shot.wait or 0) or #series > 0 then return false end
						due = nil
						return not shot.ready or shot.ready(ctx)
					end,
					timeout = shot.timeout or 3600,
					after = function() return shot.note and shot.note(ctx) or nil end,
					pictures = pictures,
					ticks = ticks,
					seconds = shot_seconds(shot),
					-- `read` where the scene's facts function changes something
					read = (spec.read or spec.facts) and function() return (spec.read or spec.facts)(ctx) end or nil,
				}
			end, opts, true)
		end
	end

	for _, file in ipairs(FILES) do
		local ok, area = pcall(require, "checks." .. file)
		if ok then ok, area = pcall(area, api) end
		if not ok and not tostring(area):find("not found", 1, true) then
			log("[f3d-ui-capture] checks/" .. file .. ".lua: " .. tostring(area))
			scenes["load_error_" .. file] = {error = tostring(area)}
			order[#order + 1] = "load_error_" .. file
		end
	end

	script.on_nth_tick(1, function()
		for i = #series, 1, -1 do
			if game.tick >= series[i][1] then
				game.take_screenshot(series[i][2])
				table.remove(series, i)
			end
		end
		if config.look then pace() end
	end)

	-- for probe.py: the scenes on a headless server
	remote.add_interface("f3d-checks", {
		list = function()
			local out = {}
			for _, n in ipairs(order) do out[#out + 1] = {name = n, error = scenes[n].error, shots = #(scenes[n].shots or {})} end
			return out
		end,
		build = function(name)
			local ok, res = xpcall(build, debug.traceback, name)
			if not ok then return {ok = false, error = tostring(res)} end
			return {ok = true, surface = res.surface.name, built = res.built}
		end,
		facts = function(name)
			local spec = scenes[name]
			if not (spec and spec.facts) then return {ok = false, error = "no facts function"} end
			local ok, res = xpcall(spec.facts, debug.traceback, build(name))
			return ok and {ok = true, facts = res} or {ok = false, error = tostring(res)}
		end,
	})
end

return M
