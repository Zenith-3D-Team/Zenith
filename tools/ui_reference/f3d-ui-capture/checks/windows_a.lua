-- Section U9, checks 1-6 (rows 48-53): the research queue's hover and reorder gestures, the win
-- screen and on_pre_scenario_finished, the signal chooser, hovering an alert.
-- Run: hover.py --fresh --only acc_windows_a   (pictures acc_windows_a_*.png)
--      hover.py --fresh --timeout 90 --only acc_windows_a_victory   (on its own: the win screen may
--      pause the game, and then no later step can start)
-- What was done is logged as "[acc] ..." lines in the run's factorio-current.log.
-- The GUI positions come from the client's 1:1 layout, not from a Factorio picture: if a grab
-- shows a click missed, move that one number.

return function(api)
	local steps = {} -- for the dry run at the end

	local function say(text) log("[acc] " .. text) end

	local function hover(name, fn, gated)
		local function run(p)
			local ui = p.gui.screen.acc_windows_a_chooser
			if ui then ui.destroy() end
			return fn(p)
		end
		steps[#steps + 1] = {name = name, fn = run}
		if not gated then api.hover(name, 400, run) end
		return run
	end

	local function add(a, ...)
		for _, act in ipairs({...}) do a[#a + 1] = act end
		return a
	end

	-- --- research queue (rows 48, 49) ---------------------------------------------------------

	local function queue_text(force)
		local names = {}
		for _, t in pairs(force.research_queue) do names[#names + 1] = type(t) == "string" and t or t.name end
		return table.concat(names, ", ")
	end

	local function watch_queue()
		for _, ev in ipairs({"on_research_queued", "on_research_moved", "on_research_cancelled"}) do
			script.on_event(defines.events[ev], function(e)
				say(ev .. " tick=" .. e.tick .. " queue=" .. queue_text(e.force))
			end)
		end
	end

	-- Three technologies that don't need each other, so any order of them is allowed.
	local function three_queued(force)
		local function research_prerequisites(t)
			for _, pre in pairs(t.prerequisites) do
				research_prerequisites(pre)
				pre.researched = true
			end
		end
		force.research_queue = {}
		local names = {"logistics", "gun-turret", "stone-wall"}
		for _, n in ipairs(names) do
			local t = force.technologies[n]
			t.researched = false
			research_prerequisites(t)
		end
		for _, n in ipairs(names) do force.add_research(n) end
		watch_queue()
		say("queue set up: " .. queue_text(force))
	end

	local function research_screen(p)
		api.character_of(p)
		three_queued(p.force)
		p.open_technology_gui("logistics")
		return {{"move", 960, 1050}, {"wait", 1.5}}
	end

	-- queue slots 1-3 are about x = 56, 140, 212 at y = 90 (72 x 100 each)
	hover("windows_a_queue_hover", function(p)
		local a = research_screen(p)
		add(a, {"grab", "acc_windows_a_queue"},
			{"move", 140, 90}, {"wait", 1.6}, {"grab", "acc_windows_a_queue_hover_2"},
			{"move", 56, 90}, {"wait", 1.6}, {"grab", "acc_windows_a_queue_hover_1"},
			{"key", "escape"})
		return a
	end)

	hover("windows_a_queue_move", function(p)
		local a = research_screen(p)
		local function drag(from_x, from_y, to_x, picture)
			add(a, {"move", from_x, from_y}, {"wait", 0.5}, {"down", "left"}, {"wait", 0.2},
				{"move", from_x - 30, from_y}, {"wait", 0.1}, {"move", to_x, from_y}, {"wait", 0.6})
			if picture then add(a, {"grab", picture}) end
			add(a, {"up", "left"}, {"wait", 0.6})
		end
		-- last to the front: by the middle of the slot, then its top and bottom edge (a drag handle)
		drag(212, 90, 56, "acc_windows_a_queue_dragging")
		add(a, {"grab", "acc_windows_a_queue_dragged_middle"})
		drag(212, 48, 56)
		drag(212, 132, 56)
		add(a, {"grab", "acc_windows_a_queue_dragged_edges"})
		-- the current research moved back
		drag(56, 48, 212)
		drag(56, 132, 212)
		add(a, {"grab", "acc_windows_a_queue_dragged_current"}, {"key", "escape"})
		return a
	end)

	hover("windows_a_queue_clicks", function(p)
		local a = research_screen(p)
		p.force.research_queue = {}
		say("clicks: queue emptied")
		-- the list's first two technologies, then the tree's top node
		add(a, {"grab", "acc_windows_a_list"},
			{"move", 56, 540}, {"wait", 0.4}, {"hold", "shift"}, {"click", "left"}, {"release", "shift"}, {"wait", 0.8},
			{"grab", "acc_windows_a_list_shift_click"},
			{"move", 128, 540}, {"wait", 0.4}, {"click", "left"}, {"wait", 0.08}, {"click", "left"}, {"wait", 0.8},
			{"grab", "acc_windows_a_list_double_click"},
			{"move", 1230, 150}, {"wait", 0.4}, {"click", "left"}, {"wait", 0.08}, {"click", "left"}, {"wait", 0.8},
			{"grab", "acc_windows_a_tree_double_click"},
			{"key", "escape"})
		return a
	end)

	-- --- signal chooser (row 52) ---------------------------------------------------------------

	-- With the chooser open: its search (Ctrl+F) greys the tabs that hold no match, so each word
	-- says where a kind sits without knowing where the tabs are.
	local function searches(a, prefix, words)
		add(a, {"hold", "ctrl"}, {"key", "f"}, {"release", "ctrl"}, {"wait", 0.3})
		for _, w in ipairs(words) do
			add(a, {"hold", "ctrl"}, {"key", "a"}, {"release", "ctrl"}, {"type", w[2]}, {"wait", 0.8},
				{"grab", prefix .. "_" .. w[1]})
		end
		return a
	end
	-- planet, asteroid chunk, recipe only, entity only, quality
	local ALL_WORDS = {{"planet", "nauvis"}, {"chunk", "chunk"}, {"recipe", "crushing"}, {"entity", "biter"}, {"quality", "rare"}}
	local FEW_WORDS = {{"chunk", "chunk"}, {"recipe", "crushing"}, {"entity", "biter"}}

	-- Factorio's own signal chooser from a mod's button: a fixed place, every tab a script gets.
	hover("windows_a_chooser_api", function(p)
		api.character_of(p)
		local b = p.gui.screen.add{type = "choose-elem-button", name = "acc_windows_a_chooser", elem_type = "signal"}
		b.location = {900, 100}
		local s = p.display_scale or 1
		local a = {{"move", 900 + math.floor(20 * s), 100 + math.floor(20 * s)}, {"wait", 0.5}, {"click", "left"},
			{"wait", 1.0}, {"grab", "acc_windows_a_chooser_api"}}
		searches(a, "acc_windows_a_chooser_api", ALL_WORDS)
		add(a, {"key", "escape"}, {"wait", 0.3}, {"key", "escape"})
		return a
	end)

	local function chooser(name, p, x, y, words)
		local a = {{"move", 960, 1050}, {"wait", 1.0}, {"grab", "acc_" .. name .. "_window"},
			{"move", x, y}, {"wait", 0.4}, {"click", "left"}, {"wait", 1.0}, {"grab", "acc_" .. name}}
		searches(a, "acc_" .. name, words)
		add(a, {"key", "escape"}, {"wait", 0.3}, {"key", "escape"}, {"wait", 0.3}, {"key", "escape"})
		return a
	end

	-- a decider with one empty condition: its first signal slot, left of the constant (848, 560)
	hover("windows_a_chooser_decider", function(p)
		api.open_entity(p, "decider-combinator", function(e)
			e.get_or_create_control_behavior().parameters = {conditions = {{comparator = ">", constant = 0}}, outputs = {}}
		end, {fresh = true})
		return chooser("windows_a_chooser_decider", p, 748, 560, ALL_WORDS)
	end)

	-- an empty constant combinator: its first slot
	hover("windows_a_chooser_constant", function(p)
		api.open_entity(p, "constant-combinator", nil, {fresh = true})
		return chooser("windows_a_chooser_constant", p, 785, 625, FEW_WORDS)
	end)

	-- a train whose one stop waits on a circuit condition. The slot's place is a guess: read it off
	-- acc_windows_a_chooser_train_window.png if the chooser did not open.
	hover("windows_a_chooser_train", function(p)
		local s = api.lab()
		local at = api.next_slot()
		local x, y = at[1] + 1, at[2] + 1
		for k = -3, 3 do
			s.create_entity{name = "straight-rail", position = {x, y + 2 * k}, force = p.force}
		end
		local e = s.create_entity{name = "locomotive", position = {x, y}, force = p.force}
		if not e then error("no locomotive") end
		e.train.schedule = {current = 1, records = {{station = "A", wait_conditions = {
			{type = "circuit", compare_type = "and", condition = {comparator = ">", constant = 0}}}}}}
		api.move_next_to(p, e)
		p.opened = e
		return chooser("windows_a_chooser_train", p, 120, 300, FEW_WORDS)
	end)

	-- --- hovering an alert (row 53) ------------------------------------------------------------

	local ORIGIN = {x = 96, y = 96}

	-- three chests destroyed off screen (east, west, north), so each arrow can be told apart
	local function destroyed_off_screen(p)
		api.character_of(p)
		local s = api.lab()
		p.teleport(ORIGIN, s)
		for _, o in ipairs({{45, 0}, {-45, 6}, {3, -28}}) do
			local e = s.create_entity{name = "steel-chest", position = {ORIGIN.x + o[1], ORIGIN.y + o[2]}, force = p.force}
			say("alert: destroying a chest at " .. e.position.x .. "," .. e.position.y)
			e.die("enemy")
		end
		return s
	end

	-- the alert bar ends at the shortcut bar's right end, above it: about (1540, 966)
	local function hover_alert(a, prefix)
		for i, x in ipairs({1535, 1495, 1455}) do
			add(a, {"move", x, 966}, {"wait", 1.4}, {"grab", prefix .. "_hover_" .. i})
		end
		return a
	end

	hover("windows_a_alert", function(p)
		destroyed_off_screen(p)
		local a = {{"move", 960, 300}, {"wait", 2.5}, {"grab", "acc_windows_a_alert_idle"}}
		return hover_alert(a, "acc_windows_a_alert")
	end)

	-- the same on the map: compare an icon's size in _idle and _hover_* for the growth
	hover("windows_a_alert_map", function(p)
		local s = destroyed_off_screen(p)
		p.force.chart(s, {{ORIGIN.x - 80, ORIGIN.y - 60}, {ORIGIN.x + 80, ORIGIN.y + 60}})
		p.set_controller{type = defines.controllers.remote, position = ORIGIN, surface = s}
		p.zoom = 0.2
		local a = {{"move", 960, 300}, {"wait", 4.0}, {"grab", "acc_windows_a_alert_map_idle"}}
		return hover_alert(a, "acc_windows_a_alert_map")
	end)

	-- --- the win screen (rows 50, 51) ----------------------------------------------------------

	local function state()
		return "tick=" .. game.tick .. " finished=" .. tostring(game.finished)
			.. " continuing=" .. tostring(game.finished_but_continuing)
	end

	-- Only when --only names it (see the top): what core/lualib/silo-script.lua does on the first
	-- rocket, with freeplay.lua's ending information for a game without Space Age.
	local ok, config = pcall(require, "config")
	local named = false
	for _, n in pairs(ok and config.only or {}) do
		if n:find("windows_a_victory", 1, true) then named = true end
	end
	hover("windows_a_victory", function(p)
		api.character_of(p)
		script.on_event(defines.events.on_pre_scenario_finished, function(e)
			say("on_pre_scenario_finished won=" .. tostring(e.player_won) .. " " .. state())
		end)
		-- the log's own time stamps against these ticks show whether the game paused
		script.on_nth_tick(30, function() say("victory " .. state()) end)
		game.set_win_ending_info{
			image_path = "__base__/script/freeplay/victory.png",
			title = {"gui-game-finished.victory"},
			message = {"victory-message"},
			bullet_points = {{"victory-bullet-point-1"}, {"victory-bullet-point-2"}, {"victory-bullet-point-3"},
				{"victory-bullet-point-4"}},
			final_message = {"victory-final-message"},
		}
		say("before " .. state())
		game.reset_game_state()
		game.set_game_state{game_finished = true, player_won = true, can_continue = true,
			victorious_force = p.force}
		say("after set_game_state " .. state())
		-- E is Factorio's confirm key; if the screen stays, a watcher may click Continue in the wait
		return {{"move", 960, 1050}, {"wait", 3.0}, {"grab", "acc_windows_a_victory"}, {"wait", 5.0},
			{"key", "e"}, {"wait", 8.0}, {"grab", "acc_windows_a_victory_after_e"}}
	end, not named)

	-- --- dry run on a headless server ----------------------------------------------------------

	-- probe.py scene:windows_a_dry facts:windows_a_dry runs every step's script with a stand-in
	-- player (no window, no GUI): it shows the Lua of each step runs, and what it set up.
	api.scene("windows_a_dry", {
		power = false,
		facts = function(ctx)
			local force = game.forces.player
			local character = ctx.surface.create_entity{name = "character", position = {0, 0}, force = force}
			local gui_button = {destroy = function() end}
			local p = {force = force, surface = ctx.surface, character = character, display_scale = 1,
				controller_type = defines.controllers.character, position = character.position,
				gui = {screen = {add = function() return gui_button end}}}
			p.teleport = function(at, surface) character.teleport(at, surface) p.surface = character.surface end
			p.open_technology_gui = function() end
			p.set_controller = function() end
			local out = {}
			for _, s in ipairs(steps) do
				local good, res = pcall(s.fn, p)
				out[#out + 1] = {name = s.name, ok = good, actions = good and #res or nil, queue = queue_text(force),
					error = not good and tostring(res) or nil}
			end
			return {steps = out, queue = queue_text(force), finished = game.finished}
		end,
	})
end
