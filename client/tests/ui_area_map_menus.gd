extends "res://tests/ui_test_base.gd"
## UI test sections: map_menus.

class _SettingsShotHolder:
	var _vals := {}
	func _init(v: Dictionary) -> void: _vals = v
	func value(id: String): return _vals.get(id, 1.0)
	func is_default(_id: String) -> bool: return true
	func set_value(id: String, v, _d := false) -> void: _vals[id] = v
	func reset(_id: String) -> void: pass

class _SettingsShotApi:
	var settings: _SettingsShotHolder

func _map_layers_cache(ui) -> void:
	var lm := UiModel.new()
	var settings = UiSettings.shared()
	var layers := MapLayersScript.new()
	layers.model = lm
	layers.size = Vector2(300, 300)
	add_child(layers)
	var chart := func(ov: Array) -> void:
		lm.handle({"t": "chart", "cx": 0, "cy": 0, "n": 1, "pal": [[20, 220, 40]], "px": [0], "ov": ov})
	var rows := [["e", 5 * 256, 5 * 256, 2.5], ["w", 5 * 256, 5 * 256, 12 * 256, 5 * 256], ["l", 20 * 256, 20 * 256, 25, 55],
		["b", 8 * 256, 8 * 256], ["s", 10 * 256, 12 * 256, "Iron"]]
	chart.call(rows)
	lm.handle({"t": "mtr", "si": lm.shown_surface(), "part": 1, "parts": 1, "l": [], "cov": []})
	layers.redraw(Vector2(16, 16), 2.0)
	await get_tree().process_frame
	# (Lambdas keep a copy of a local: `before` is one Dictionary, refilled.)
	var before: Dictionary = layers.drawn.duplicate()
	var renders: int = layers.renders
	# Turret coverage is off by default: a hidden layer isn't drawn.
	check(MapLayersScript.LAYERS.all(func(l): return l == "turret" or int(before.get(l, 0)) >= 1) and layers.cached.texture == layers._vp.get_texture(),
		"the map's layers are drawn into a SubViewport shown as one texture: %s" % [before])
	var since := func(layer: String) -> int: return int(layers.drawn.get(layer, 0)) - int(before.get(layer, 0))
	var settle := func() -> void:
		layers._drawn_msec -= MapLayersScript.DATA_REDRAW_MSEC + 1
		layers.follow(Vector2(16, 16), 2.0, false)
	# Trains come once a second: only their layer.
	lm.handle({"t": "mtr", "si": lm.shown_surface(), "part": 1, "parts": 1, "l": [256, 512, 250, 1485, 460, 0xEB1200]})
	settle.call()
	var armed: bool = layers._vp.render_target_update_mode == SubViewport.UPDATE_ONCE
	await get_tree().process_frame
	check(since.call("trains") == 1 and since.call("electric") == 0 and since.call("logistic") == 0 and since.call("construction") == 0
		and since.call("shade") == 0 and since.call("wires") == 0 and since.call("marks") == 0 and layers.renders == renders + 1 and armed,
		"new trains draw the trains layer again and not the coverage layers, and the texture renders once: %s" % [layers.drawn])
	# The same chart again (the views ask every few seconds): nothing.
	before.clear()
	before.merge(layers.drawn)
	renders = layers.renders
	chart.call(rows)
	settle.call()
	await get_tree().process_frame
	check(layers.drawn == before and layers.renders == renders, "a chart that comes again unchanged draws nothing again")
	# A pole's area changed: the electric layer, and the texture is armed again.
	var poles: Array = rows.duplicate(true)
	poles[0][3] = 3.5
	chart.call(poles)
	settle.call()
	armed = layers._vp.render_target_update_mode == SubViewport.UPDATE_ONCE
	await get_tree().process_frame
	check(since.call("electric") == 1 and since.call("trains") == 0 and since.call("logistic") == 0 and since.call("marks") == 0
		and layers.renders == renders + 1 and armed,
		"a changed supply area draws the electric layer again and re-arms the texture (UPDATE_ONCE): %s" % [layers.drawn])
	# A robot moved: only the markers; new data waits DATA_REDRAW_MSEC.
	before.clear()
	before.merge(layers.drawn)
	poles[3][1] = 9 * 256
	chart.call(poles)
	layers.follow(Vector2(16, 16), 2.0, false)
	await get_tree().process_frame
	var waited: bool = layers.drawn == before
	settle.call()
	await get_tree().process_frame
	check(waited and since.call("marks") == 1 and since.call("electric") == 0 and since.call("wires") == 0,
		"a moved robot draws only the markers, after a moment: %s" % [layers.drawn])
	# The roboports' list: the logistic and construction layers (and what counts as seen).
	before.clear()
	before.merge(layers.drawn)
	lm.roboports_changed.emit()
	settle.call()
	await get_tree().process_frame
	check(since.call("logistic") == 1 and since.call("construction") == 1 and since.call("electric") == 0 and since.call("trains") == 0,
		"new roboports draw the logistic and construction layers again")
	# Moving a little only moves the texture; past shift_px everything is drawn again there.
	before.clear()
	before.merge(layers.drawn)
	renders = layers.renders
	layers.follow(Vector2(20, 16), 2.0, false)
	var moved: Vector2 = layers.shift_now()
	var cached_at: Vector2 = layers.cached.position
	layers.follow(Vector2(40, 16), 2.0, false)
	await get_tree().process_frame
	check(moved == Vector2(-8, 0) and cached_at == Vector2(-8 - MapLayersScript.SHIFT_PX, -MapLayersScript.SHIFT_PX) and layers.renders == renders + 1
		and since.call("electric") == 1 and since.call("trains") == 1,
		"moving 4 tiles moves the texture 8 px; 24 tiles on everything is drawn again: %s %s" % [moved, cached_at])
	# A map switch shows at once (no wait).
	before.clear()
	before.merge(layers.drawn)
	settings.set_value("map/show_turrets", not bool(settings.get_value("map/show_turrets")))
	layers.follow(Vector2(40, 16), 2.0, false)
	await get_tree().process_frame
	settings.set_value("map/show_turrets", not bool(settings.get_value("map/show_turrets")))
	check(since.call("turret") == 1, "a map switch draws the layers again at once")
	layers.queue_free()
	# The map view (M) still draws its layers, in its own SubViewport, and moves them while panning.
	var view = ui.map_view
	ui.open_map(true)
	await get_tree().process_frame
	await get_tree().process_frame
	var vl = view.layers
	var vbefore: Dictionary = vl.drawn.duplicate()
	check(view.is_open() and vl.cached.visible and vl.cached.texture == vl._vp.get_texture() and vl.shift_px == view.LAYERS_SHIFT_PX
		and vl.centre == view.centre and Vector2(vl._vp.size) == vl.size + Vector2.ONE * 2.0 * vl.shift_px * vl._screen_scale(),
		"the map view draws its layers into a SubViewport the size of the window and its margins: %s" % [vl._vp.size])
	view.following = false
	view.centre += Vector2(10, 0) / view.scale_now()
	await get_tree().process_frame
	var panned: Vector2 = vl.shift_now()
	var still_drawn: bool = vl.drawn == vbefore
	view.centre += Vector2(200, 0) / view.scale_now()
	await get_tree().process_frame
	check(still_drawn and panned == Vector2(-10, 0) and vl.centre == view.centre and int(vl.drawn.get("electric", 0)) > int(vbefore.get("electric", 0)),
		"panning the map moves its layers and draws them again past %d px: %s" % [view.LAYERS_SHIFT_PX, panned])
	ui.open_map(false)
	await get_tree().process_frame


## The minimap, the map view (M, Esc), the tag dialog's commands, and how charts are asked for.
## The alert bar's alerts on the minimap and the map view (alerts.gd map_marks, map_cache.gd draw_alerts):
## at their spots, the shown surface's only, the bar's kinds only, the important ones drawn last, none
## outside the square, none with --minimap-alerts=off, drawn again only when the blink flips.


## QOL M1 and M2: Factorio's place-ping (Ctrl+Alt+click) and place-in-chat (Shift+click with the
## chat open) in the world and on the map, through the chat; the other players on the minimap and map.
func _map_pings_players(ui, hud) -> void:
	var m = ui.model
	var mini = ui.minimap
	var view = ui.map_view
	const PlayerGps := preload("res://scripts/ui/factorio/player_gps.gd")
	const FactorioKeys := preload("res://scripts/player/factorio_keys.gd")
	ui.close_all()
	m.map_si = 0
	m.set_character_surface(1)
	var had_surfaces: Array = m.map_surfaces
	m.map_surfaces = [{"si": 1, "name": "nauvis", "planet": "nauvis", "platform": "", "pf": 0}]
	var click := func(ctrl: bool, alt: bool, shift: bool, at := Vector2.ZERO) -> InputEventMouseButton:
		var mb := InputEventMouseButton.new()
		mb.button_index = MOUSE_BUTTON_LEFT
		mb.pressed = true
		mb.ctrl_pressed = ctrl
		mb.alt_pressed = alt
		mb.shift_pressed = shift
		mb.position = at
		return mb
	check(PlayerGps.click_kind(click.call(true, true, false), false) == "ping" and PlayerGps.click_kind(click.call(false, false, true), true) == "chat"
		and PlayerGps.click_kind(click.call(false, false, true), false) == "" and PlayerGps.click_kind(click.call(true, false, false), true) == ""
		and PlayerGps.click_kind(click.call(false, true, false), true) == "",
		"Ctrl+Alt+click pings; Shift+click places in the chat only while it is open; Ctrl+click and Alt+click stay theirs")
	check(PlayerGps.tag(Vector2(12.7, -29.2), "nauvis") == "[gps=12,-30,nauvis]" and PlayerGps.tag(Vector2(3, 4), "") == "[gps=3,4]",
		"Factorio's gps tag: the tile's whole coordinates and the surface")
	check(InputMap.has_action("place_ping") and InputMap.has_action("place_in_chat") and FactorioKeys.ACTIONS.get("place-ping") == "place_ping"
		and FactorioKeys.ACTIONS.get("place-in-chat") == "place_in_chat" and ControlsInfo.name_of("place_ping") == "Ping a map location",
		"place-ping and place-in-chat are actions (Factorio's controls by those names), for a key to be bound")
	# In the world: Ctrl+Alt+click on the ground says the place's gps tag in the chat.
	var player := PlayerInput.new()  # not in the tree: only its clicks
	player.hud = hud
	player.has_ground = true
	player.ground = Vector2(5.5, -6.5)
	sent()
	player._mouse_button(click.call(true, true, false))
	check(sent_one("chat").get("text") == "[gps=5,-7,nauvis]" and sent_one("fast").is_empty(),
		"Ctrl+Alt+click in the world pings there for everyone (the gps tag in the chat), not a fast transfer: %s" % [sent_one("chat")])
	var pings: int = m.live_pings().size()
	m.handle({"t": "chat", "from": "Zenith", "text": "[gps=5,-7,nauvis]"})
	await get_tree().process_frame
	check(m.live_pings().size() == pings + 1, "the line coming back pings the map and minimap (as every player's)")
	var kept_surfaces: Array = m.map_surfaces
	m.map_surfaces = [{"si": 1, "name": "nauvis", "planet": "nauvis", "platform": "", "pf": 0}, {"si": 7, "name": "vulcanus", "planet": "vulcanus", "platform": "", "pf": 0}]
	m.pings.clear()
	m.handle({"t": "chat", "from": "", "ev": "died", "pi": 2, "ls": ["x.y"], "text": "Ann has died at [gps=5,-7,vulcanus]"})
	m.handle({"t": "chat", "from": "Ann", "text": "[gps=5,-7,nowhere]"})
	check(m.pings.size() == 1 and int(m.pings[0][2]) == 7, "a place on another surface pings that one's map, one the map doesn't know none: %s" % [m.pings])
	m.map_surfaces = kept_surfaces
	# Shift+click with the chat open: the tag goes into the line, nothing is sent.
	ui.chat.open()
	await get_tree().process_frame
	sent()
	player._mouse_button(click.call(false, false, true))
	check(ui.chat._input.text == "[gps=5,-7,nauvis]" and nothing_sent(), "Shift+click with the chat open puts the place in the chat's line: %s" % ui.chat._input.text)
	ui.chat.close()
	player.free()
	# On the map: the place under the mouse.
	ui.open_map(true)
	view.centre = Vector2(100, 200)
	view.following = false
	await get_tree().process_frame
	var spot: Vector2 = view.tiles_to_screen(Vector2(110.5, 190.5))
	sent()
	check(view.gps_click(click.call(true, true, false, spot)) and sent_one("chat").get("text") == "[gps=110,190,nauvis]",
		"Ctrl+Alt+click on the map pings the place under the mouse: %s" % [sent_one("chat")])
	check(not view.gps_click(click.call(false, false, true, spot)), "Shift+click on the map with the chat closed is the map's own")
	ui.chat.open()
	check(view.gps_click(click.call(false, false, true, spot)) and ui.chat._input.text == "[gps=110,190,nauvis]",
		"Shift+click on the map with the chat open puts the place in the chat: %s" % ui.chat._input.text)
	ui.chat.close()
	view.following = true
	ui.open_map(false)
	await get_tree().process_frame
	sent()
	# M2: the other players, in their colours, on the minimap and the map.
	m.handle({"t": "pl", "me": 1, "u": 77, "l": [[1, "engineer", 1, 0, 55, 255, 77, "nauvis", 1, 0, ""],
		[2, "friend", 1, 255, 120, 0, 900, "nauvis", 0, 0, ""]]})
	await get_tree().process_frame
	var c: Vector2 = mini._drawn_at
	m.handle({"t": "plp", "si": 1, "l": [[2, roundi((c.x + 3) * 256.0), roundi(c.y * 256.0), 4], [1, 0, 0, 0]]})
	var others: Array = m.others_on(1)
	check(others.size() == 1 and others[0][3] == "friend" and others[0][2] == Color8(255, 120, 0) and is_equal_approx(float(others[0][1]), TAU / 4.0)
		and (others[0][0] as Vector2).distance_to(c + Vector2(3, 0)) < 0.01 and m.others_on(2).is_empty(),
		"plp: the other players where they are, with the players list's name and colour, not your own; only on their surface: %s" % [others])
	for i in 3:
		await get_tree().process_frame
	check(mini.others_drawn == 1, "the minimap draws the other player: %d" % mini.others_drawn)
	ui.open_map(true)
	view.centre = c
	view.zoom = 2.0  # (the window is 64 x 64 without a screen: the marks must be in it)
	view.following = false
	view._redraw = true
	for i in 3:
		await get_tree().process_frame
	check(view.others_drawn == 1, "the map view draws them too, with their name: %d" % view.others_drawn)
	var players_btn: Button = view.panel.find_child("map-show_players", true, false)
	check(players_btn != null and players_btn.toggle_mode and players_btn.button_pressed and players_btn.tooltip_text == "Player names"
		and view.player_names_drawn == 2,
		"Player names map layer toggle is on by default and draws both other and local player names: %d" % view.player_names_drawn)
	players_btn.button_pressed = false
	for i in 3:
		await get_tree().process_frame
	check(not bool(view.settings.get_value("map/show_players")) and view.others_drawn == 1 and view.player_names_drawn == 0,
		"turning Player names off keeps player arrows but hides names: others=%d names=%d" % [view.others_drawn, view.player_names_drawn])
	players_btn.button_pressed = true
	for i in 2:
		await get_tree().process_frame
	# The force's artillery flares, however far, on both; gone with an empty `fl`.
	m.handle({"t": "gf", "l": [], "si": 1, "fl": [40, roundi((c.x - 4) * 256.0), roundi(c.y * 256.0), 41, 9000 * 256, 0]})
	check(m.flares_on(1).size() == 2 and m.flares_on(1)[0].distance_to(c - Vector2(4, 0)) < 0.01 and m.flares_on(2).is_empty(),
		"gf.fl: the flares, only on their surface: %s" % [m.flares_on(1)])
	for i in 3:
		await get_tree().process_frame
	check(view.flares_drawn == 1, "the map view marks the flare in view: %d" % view.flares_drawn)
	m.handle({"t": "gf", "l": [5, "fire-flame", 0, 0, -1]})
	check(m.flares_on(1).size() == 2, "a gf without fl leaves them")
	UiModel.map_flares = false
	check(m.flares_on(1).is_empty(), "--artillery-flares=off: none on the map")
	UiModel.map_flares = true
	m.handle({"t": "gf", "l": [], "si": 1, "fl": []})
	check(m.flares_on(1).is_empty(), "an empty fl: none left")
	UiModel.map_players = false
	check(m.others_on(1).is_empty(), "--map-players=off: only your own character, as before")
	UiModel.map_players = true
	m.handle({"t": "plp", "si": 1, "l": []})
	check(m.others_on(1).is_empty(), "an empty plp: nobody else to draw")
	view.following = true
	ui.open_map(false)
	m.handle({"t": "pl", "me": 0, "u": 0, "l": []})
	m.map_surfaces = had_surfaces
	await get_tree().process_frame


## QOL M3 and T3: Factorio's pins (pins.gd, pins_hud.gd: Alt+right click in the world and on the map,
## kept per save, pinned movers asked after, the markers and the arrows at the screen's edge, the list
## under the minimap and Pin settings) and the spidertron remote's right click, follow, patrol, lines
## and pins (spider_remote.gd).
func _pins_spiders(ui, hud) -> void:
	const Pins := preload("res://scripts/ui/factorio/pins.gd")
	const PinsHud := preload("res://scripts/ui/factorio/pins_hud.gd")
	const SpiderRemote := preload("res://scripts/player/spider_remote.gd")
	const FactorioKeys := preload("res://scripts/player/factorio_keys.gd")
	var m = ui.model
	var hp = ui.pins_hud
	var view = ui.map_view
	ui.close_all()
	m.map_si = 0
	m.set_character_surface(1)
	var had_path: String = Pins.save_path
	Pins.save_path = "user://pins-test.cfg"
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Pins.save_path))
	var pins = hp.pins
	# The HUD loads the save the bridge's welcome named (Bridge.save_id) every frame.
	var had_sid: String = Bridge.save_id
	Bridge.save_id = "pins-test-a"
	pins.use_save()
	sent()
	check(InputMap.has_action("pin") and FactorioKeys.ACTIONS.get("pin") == "pin" and ControlsInfo.name_of("pin") == "Pin",
		"pin is an action (Factorio's control by that name), for a key to be bound beside Alt+right click")
	# The pins: a place and a vehicle (asked after at once); pinning either again takes its pin away.
	var place: Dictionary = pins.add(Vector2(10.5, -3.5), 1)
	var car: Dictionary = pins.add(Vector2(40, 2), 1, 777, "car", true, 1.2)
	var q := sent_one("pin_q")
	check(pins.list.size() == 2 and bool(place["av"]) and int(place["pd"]) == 16 and str(place["lbl"]) == ""
		and q.get("l", []).map(func(v): return int(v)) == [777],
		"a new pin is always visible with Factorio's preview distance 16; a pinned vehicle is asked after at once: %s" % [q])
	check(pins.toggle(Vector2(10.9, -3.2), 1) == "removed" and pins.list.size() == 1 and pins.toggle(Vector2(10.5, -3.5), 1) == "added"
		and pins.toggle(Vector2(10.5, -3.5), 2) == "added",
		"pinning a place again (within a tile) takes its pin away, then pins it again; another surface's place is another pin")
	pins.remove(int(pins.place_near(Vector2(10.5, -3.5), 2)["i"]))
	check(pins.toggle(Vector2.ZERO, 1, 777, "car", true) == "removed" and pins.of_unit(777).is_empty(), "the same for a pinned vehicle")
	car = pins.add(Vector2(40, 2), 1, 777, "car", true, 1.2)
	pins._on_message({"t": "pinp", "l": [[777, 50 * 256, 6 * 256, 1]], "g": []})
	check(pins.where(car) == Vector2(50, 6), "pinp: the pinned vehicle's pin is where the bridge says it is now: %s" % [pins.where(car)])
	pins.edit(int(car["i"]), "  My car ", false, 40)
	var again := Pins.new()
	again.use_save("pins-test-a")
	var kept: Dictionary = again.of_unit(777)
	check(again.list.size() == 2 and str(kept.get("lbl")) == "My car" and not bool(kept.get("av")) and int(kept.get("pd")) == 40
		and kept.get("at") == Vector2(50, 6) and bool(kept.get("m")),
		"pins are kept per save, with their settings: %s" % [kept])
	again.use_save("pins-test-b")
	check(again.list.is_empty(), "another save has pins of its own")
	pins._on_message({"t": "pinp", "l": [], "g": [777]})
	check(pins.of_unit(777).is_empty() and pins.list.size() == 1, "the bridge says the vehicle is gone: its pin goes")
	# The list under the minimap: a row per pin, the entity info under it.
	await get_tree().process_frame
	await get_tree().process_frame
	var row: Control = hp._rows.get_child(0) if hp._rows.get_child_count() > 0 else null
	check(hp.list.visible and hp._rows.get_child_count() == 1 and row != null and (row.get_node("Name") as Label).text == "10, -4",
		"the list shows the pins, a place by its tile")
	check(hp.list.get_global_rect().position.y >= ui.side_menu.get_global_rect().end.y - 1.0
		and ui.entity_info.global_position.y >= hp.list.get_global_rect().end.y - 1.0
		and hp.list.get_global_rect().end.x >= ui.size.x - 1.0,
		"the list is right under the minimap (flush right), the entity info under it: %s" % [hp.list.get_global_rect()])
	# Pin settings: the pencil opens it, Confirm keeps the label, Always visible and the preview distance.
	(row.get_node("Edit") as Button).pressed.emit()
	check(hp.dialog.visible and hp._always.button_pressed and int(hp._preview.value) == 16, "the pencil opens Pin settings with the pin's own")
	hp._label_field.text = "Iron"
	hp._always.button_pressed = false
	hp._preview.value = 30
	(hp.dialog.find_child("Confirm", true, false) as Button).pressed.emit()
	place = pins.list[0]
	check(not hp.dialog.visible and str(place["lbl"]) == "Iron" and not bool(place["av"]) and int(place["pd"]) == 30,
		"Confirm keeps the label, Always visible and the preview distance: %s" % [place])
	await get_tree().process_frame
	row = hp._rows.get_child(0)
	check((row.get_node("Name") as Label).text == "Iron", "the row says the label")
	pins.edit(int(place["i"]), "Iron", true, 30)
	# On the map: Alt+right click pins the place under the mouse; its marker is drawn there, an
	# off-screen one gets an arrow at the edge unless it isn't always visible.
	ui.open_map(true)
	view.centre = Vector2(100, 200)
	view.following = false
	var had_zoom: float = view.zoom
	view.zoom = 2.0  # the pin's spot well inside the view whatever an earlier section left
	await get_tree().process_frame
	var spot: Vector2 = view.tiles_to_screen(Vector2(101.5, 198.5))
	var alt_right := InputEventMouseButton.new()
	alt_right.button_index = MOUSE_BUTTON_RIGHT
	alt_right.pressed = true
	alt_right.alt_pressed = true
	alt_right.position = spot
	view._gui_input(alt_right)
	var on_map: Dictionary = pins.place_near(Vector2(101.5, 198.5), 1)
	check(not on_map.is_empty() and not view.dialog.is_open(), "Alt+right click on the map pins the place (no tag dialog)")
	await get_tree().process_frame
	await get_tree().process_frame
	var expect: Vector2 = hp.get_global_transform_with_canvas().affine_inverse() * (view.get_global_transform_with_canvas() * spot)
	var s: Array = hp.screen_of(Vector2(101.5, 198.5))
	var hit_of := func(i: int) -> Rect2:
		for h in hp.hits:
			if int(h[0]) == i:
				return h[1]
		return Rect2()
	check(not s.is_empty() and (s[0] as Vector2).distance_to(expect) < 0.5 and hp.pin_at(expect + Vector2(0, -Kit.px(20))).get("i") == on_map["i"],
		"the marker stands on the pin's place on the map, its body above the point: %s vs %s" % [s, expect])
	var far: Dictionary = pins.add(view.centre + Vector2(100000, 0), 1)
	await get_tree().process_frame
	await get_tree().process_frame
	var arrow: Rect2 = hit_of.call(int(far["i"]))
	check(arrow.has_area() and arrow.get_center().x > hp.size.x * 0.5 + 1.0 and absf(arrow.get_center().y - hp.size.y * 0.5) < 1.0
		and Rect2(Vector2.ZERO, hp.size).encloses(arrow),
		"a pin far off to the east gets an arrow at the screen's right edge: %s in %s" % [arrow, hp.size])
	pins.edit(int(far["i"]), "", false, 16)
	await get_tree().process_frame
	await get_tree().process_frame
	check(not hit_of.call(int(far["i"])).has_area(), "not always visible: no arrow")
	check(PinsHud.edge_point(Rect2(0, 0, 1000, 500), Vector2(5000, 250), 50) == Vector2(950, 250)
		and PinsHud.edge_point(Rect2(0, 0, 1000, 500), Vector2(500, -9000), 50) == Vector2(500, 50),
		"the arrow stands inside the screen's edge on the line from the middle")
	view._gui_input(alt_right)
	check(pins.place_near(Vector2(101.5, 198.5), 1).is_empty(), "Alt+right click there again takes the pin away")
	pins.remove(int(far["i"]))
	view.zoom = had_zoom
	view.following = true
	ui.open_map(false)
	await get_tree().process_frame
	# Over the 3D world: through the camera; a place behind it is only a direction (south: down).
	var cam := Camera3D.new()
	add_child(cam)
	cam.position = Vector3(0, 20, 10)
	cam.look_at(Vector3.ZERO)
	cam.make_current()
	var middle: Array = hp.screen_of(Vector2.ZERO)
	var behind: Array = hp.screen_of(Vector2(0, 200))
	check(not middle.is_empty() and bool(middle[1]) and (middle[0] as Vector2).distance_to(hp.size * 0.5) < 2.0
		and not behind.is_empty() and not bool(behind[1]) and (behind[0] as Vector2).y > hp.size.y,
		"in the world a pin is where the camera shows it; one behind the camera points the way it is: %s %s" % [middle, behind])
	cam.queue_free()
	await get_tree().process_frame
	# In the world: Alt+right click pins the place under the mouse instead of mining; --pins=off mines.
	var player := PlayerInput.new()  # not in the tree: only its clicks
	player.hud = hud
	player.has_ground = true
	player.ground = Vector2(3.5, 4.5)
	var press := alt_right.duplicate() as InputEventMouseButton
	press.position = Vector2(-1000, -1000)
	player._mouse_button(press)
	check(not pins.place_near(Vector2(3.5, 4.5), 1).is_empty() and not player._rmb_down,
		"Alt+right click in the world pins the place under the mouse, and doesn't mine")
	player._mouse_button(press)
	check(pins.place_near(Vector2(3.5, 4.5), 1).is_empty(), "again there takes it away")
	Pins.on = false
	player._mouse_button(press)
	check(pins.place_near(Vector2(3.5, 4.5), 1).is_empty() and player._rmb_down, "--pins=off: Alt+right click mines, as before")
	Pins.on = true
	player._rmb_down = false
	# T3: spd's patrol, follow and colour; the lines in the spidertron's colour.
	var remote := SpiderRemote.new()
	remote.selected = [610, 611]
	remote._on_message({"t": "spd", "l": [[610, [[256, 256], [2560, 256], [2560, 2560]], 2, 0, 0, 0, [255, 0, 0]],
		[611, {}, 0, 900, 20 * 256, 30 * 256, [0, 0, 255]]]})
	check(int(remote.patrols.get(610)) == 2 and remote.colors.get(610) == Color8(255, 0, 0) and remote.follows.get(611) == [900, Vector2(20, 30)]
		and remote.waypoints.get(611) == [], "spd: a patrol's size, what one follows and their colours")
	var lines: Array = remote.lines(610, Vector2.ZERO)
	check(lines.size() == 4 and lines[0]["a"] == Vector2.ZERO and lines[0]["b"] == Vector2(1, 1) and lines[2]["b"] == Vector2(10, 10)
		and lines[3]["a"] == Vector2(10, 10) and lines[3]["b"] == Vector2(10, 1) and (lines[0]["c"] as Color).r > 0.99 and (lines[0]["c"] as Color).b < 0.01,
		"lines from the spidertron along its waypoints in its colour, the patrol's last back to where its loop starts: %s" % [lines])
	var follow_lines: Array = remote.lines(611, Vector2(5, 5))
	check(follow_lines.size() == 1 and follow_lines[0]["b"] == Vector2(20, 30), "a follower's line goes to what it follows")
	remote._on_message({"t": "spd", "l": [[612, [[256, 256]]]]})
	check(int(remote.patrols.get(612)) == 0 and not remote.follows.has(612), "an older bridge's spd (two fields) still reads")
	sent()
	remote.right(null, Vector2(5, 5), Vector2(5.1, 5))
	var go := sent_one("spider_go")
	check(go.get("l", []).map(func(v): return int(v)) == [610, 611] and int(go.get("q", -1)) == 0 and not go.has("f") and not go.has("pk"),
		"a right click (not a drag) sends the selection there, Factorio's use of the remote: %s" % [go])
	remote.right(null, Vector2(10, 1.3), Vector2(10, 1.3), true)
	go = sent_one("spider_go")
	check(int(go.get("q", 0)) == 1 and int(go.get("pk", 0)) == 2, "Shift+right click on its second waypoint starts a patrol from there: %s" % [go])
	remote.right(null, Vector2(10, 10), Vector2(10, 10), true)
	go = sent_one("spider_go")
	check(int(go.get("q", 0)) == 1 and not go.has("pk"), "on the last waypoint there is nothing to loop: a queued point")
	remote.right(null, Vector2(3, 3), Vector2(3, 3), false, 900)
	check(int(sent_one("spider_go").get("f", 0)) == 900, "on a vehicle: they follow it")
	remote.right(null, Vector2(3, 3), Vector2(3, 3), true, 900)
	check(not sent_one("spider_go").has("f"), "Shift on a vehicle queues its place instead")
	remote.right(null, Vector2(3, 3), Vector2(3, 3), false, 610)
	check(not sent_one("spider_go").has("f"), "one of the selection isn't followed by them")
	remote.right(null, Vector2(3, 3), Vector2(3, 3), false, 900, Vector2(70, 80))
	go = sent_one("spider_go")
	check(int(go.get("x", 0)) == 70 * 256 and int(go.get("y", 0)) == 80 * 256 and not go.has("f"), "on a pin: to the pin's place (2.1.7)")
	remote.left(null, Vector2(5, 5), Vector2(5, 5), false, 900)
	check(int(sent_one("spider_go").get("f", 0)) == 900, "a left click on a vehicle has them follow it too")
	SpiderRemote.orders = false
	remote.right(null, Vector2(5, 5), Vector2(5, 5))
	check(sent_one("spider_go").is_empty(), "--spider-orders=off: a right click only takes spidertrons out of the selection")
	SpiderRemote.orders = true
	# A right click on a pin's row with the remote held sends the selection there.
	var stub := PlayerInput.new()
	stub.cursor_tool = "spidertron"
	stub.spider_remote.selected = [610]
	var real_player = ui.player
	ui.player = stub
	var target: Dictionary = pins.add(Vector2(-20, 15), 1)
	sent()
	var sent_to: bool = hp.send_spiders(int(target["i"]))
	go = sent_one("spider_go")
	stub.cursor_tool = ""
	var without: bool = hp.send_spiders(int(target["i"]))
	ui.player = real_player
	check(sent_to and int(go.get("x", 0)) == -20 * 256 and int(go.get("y", 0)) == 15 * 256 and not without,
		"with the remote held a right click on a pin's row sends the spidertrons to it; without, it doesn't: %s" % [go])
	stub.free()
	player.free()
	for pin in pins.list.duplicate():
		pins.remove(int(pin["i"]))
	Bridge.save_id = had_sid
	pins.use_save()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Pins.save_path))
	Pins.save_path = had_path
	await get_tree().process_frame
	sent()

func _minimap_alerts(ui) -> void:
	var m = ui.model
	var mini = ui.minimap
	var view = ui.map_view
	ui.close_all()
	await get_tree().process_frame
	m.map_si = 0
	m.set_character_surface(1)
	MapCache.alerts_clock_msec = 500  # the blink's on half: every kind drawn
	await get_tree().process_frame
	var c: Vector2 = mini._drawn_at
	var e := func(kind: String, t: Vector2, si: int, unit: int) -> Array:
		return [kind, 1, [[roundi(t.x * 256.0), roundi(t.y * 256.0), si, "gun-turret", unit]]]
	m.handle({"t": "al", "l": [
		e.call("destroyed", c + Vector2(4, 0), 1, 901), e.call("attack", c + Vector2(4, 0), 1, 902),
		e.call("no_ammo", c + Vector2(-4, 2), 1, 903), e.call("fire", c + Vector2(2, -3), 3, 904),
		e.call("no_power", c + Vector2(1, 1), 1, 905), e.call("output_full", c + Vector2(-1, -1), 1, 906),
		e.call("no_material", c + Vector2(0, 3), 1, 907), e.call("train_path", c + Vector2(100000, 0), 1, 908)]})
	for i in 3:
		await get_tree().process_frame
	var kinds_of := func(placed: Array) -> Array: return placed.map(func(p: Array) -> String: return str(p[0]))
	var spot_of := func(placed: Array, kind: String) -> Vector2:
		for p in placed:
			if p[0] == kind:
				return p[1]
		return Vector2.INF
	var placed: Array = mini.alerts_placed
	var kinds: Array = kinds_of.call(placed)
	var scale: float = mini.scale_now()
	var middle: Vector2 = mini._area.size / 2.0
	var ammo_at: Vector2 = spot_of.call(placed, "no_ammo")
	check(kinds.size() == 4 and kinds.has("no_ammo") and kinds.has("attack") and kinds.has("destroyed") and kinds.has("no_material")
		and ammo_at.distance_to(middle + (c + Vector2(-4, 2) - mini._drawn_at) * scale) < 1.0,
		"the minimap draws the bar's alerts at their spots; another surface's, status-only, hidden and far ones not: %s" % [placed])
	check(kinds.find("destroyed") > kinds.find("attack") and kinds.find("attack") > kinds.find("no_ammo"),
		"destroyed is drawn over attack over the rest (Factorio's 0.9.7 order): %s" % [kinds])
	# The map view: the same, at its own scale; another surface's once the map shows that surface.
	ui.open_map(true)
	view.centre = c
	view.following = false
	view.zoom = 4.0
	view._redraw = true
	for i in 3:
		await get_tree().process_frame
	var vk: Array = kinds_of.call(view.alerts_placed)
	var vat: Vector2 = spot_of.call(view.alerts_placed, "no_ammo")
	check(vk.size() == 4 and not vk.has("fire") and vat.distance_to(view.tiles_to_screen(c + Vector2(-4, 2))) < 1.0,
		"the map view draws them at their spots too: %s" % [view.alerts_placed])
	# The mouse on an alert's button: its icons larger on both maps, the others as they were.
	var sides_of := func(placed_now: Array) -> Dictionary:
		var out := {}
		for p in placed_now:
			out[p[0]] = p[2]
		return out
	var view_before: Dictionary = sides_of.call(view.alerts_placed)
	var mini_before: Dictionary = sides_of.call(mini.alerts_placed)
	for on: bool in [true, false]:
		Alerts.hover_on = on
		ui.alerts._buttons["no_ammo"].mouse_entered.emit()
		for i in 3:
			await get_tree().process_frame
		var view_now: Dictionary = sides_of.call(view.alerts_placed)
		var mini_now: Dictionary = sides_of.call(mini.alerts_placed)
		var grow := Alerts.HOVER_GROW if on else 1.0
		check(view_now.size() == 4 and view_now.keys().all(func(k: String) -> bool:
			return is_equal_approx(view_now[k], view_before[k] * (grow if k == "no_ammo" else 1.0))),
			"hover %s: the map view's icons of the hovered alert grow, no others: %s" % [on, view_now])
		check(mini_now.size() == 4 and is_equal_approx(mini_now["no_ammo"], mini_before["no_ammo"] * grow)
			and is_equal_approx(mini_now["attack"], mini_before["attack"]), "hover %s: the minimap's too: %s" % [on, mini_now])
		ui.alerts._buttons["no_ammo"].mouse_exited.emit()
		for i in 3:
			await get_tree().process_frame
		check(sides_of.call(view.alerts_placed) == view_before, "the button left: the icons as before")
	Alerts.hover_on = true
	ui.alerts._buttons["train_path"].mouse_entered.emit()
	for i in 2:
		await get_tree().process_frame
	var arrows: Array = ui.alert_arrows.arrows
	check(arrows.size() == 1 and arrows[0]["at"].x > ui.alert_arrows.size.x * 0.5 and is_equal_approx(arrows[0]["angle"], PI / 2.0),
		"over the map too: an arrow on the right to the entity far to the east: %s" % [arrows])
	ui.alerts._buttons["train_path"].mouse_exited.emit()
	m.map_si = 3  # as show_surface(3) leaves it, without asking for that surface's tags and pad
	view._redraw = true
	for i in 3:
		await get_tree().process_frame
	vk = kinds_of.call(view.alerts_placed)
	check(vk == ["fire"], "on the other surface's map only that surface's alert: %s" % [vk])
	m.map_si = 0
	view.following = true
	ui.open_map(false)
	await get_tree().process_frame
	# Blinking: a redraw when the phase flips while there are alerts, not every frame.
	var flips := false
	for attempt in 3:
		mini._blink_was = not MapCache.alerts_blink_on(Time.get_ticks_msec())
		if mini._alerts_blinked() and not mini._alerts_blinked():
			flips = true
			break
	check(flips, "the minimap is drawn again when the blink flips, not on the next frame")
	check(not MapCache.alerts_blink_on(0) and not MapCache.alerts_blink_on(449) and MapCache.alerts_blink_on(450)
		and MapCache.alerts_blink_on(999) and not MapCache.alerts_blink_on(1000), "the blink: off 45% of each second, on 55%, as over the entities")
	MapCache.alerts_clock_msec = 0  # the off half: the blinking kinds hide, the steady ones (as over the entities) stay
	mini._redraw = true
	for i in 3:
		await get_tree().process_frame
	check(kinds_of.call(mini.alerts_placed) == ["no_material"], "in the blink's off half only the steady kinds show: %s" % [mini.alerts_placed])
	MapCache.alerts_clock_msec = 500
	# (Testing) Muted in the Alerts configuration silences the beep only, so the maps still show the kind; a
	# disabled kind leaves the bar and the maps.
	var ac = ui.alerts_config
	ac.set_flag("Turret out of ammunition", "muted", true)
	ac.set_flag("Entity destroyed", "disabled", true)
	m.alerts_changed.emit()
	mini._redraw = true
	for i in 3:
		await get_tree().process_frame
	kinds = kinds_of.call(mini.alerts_placed)
	check(kinds.has("no_ammo") and kinds.has("attack") and not kinds.has("destroyed"),
		"a muted kind stays on the minimap, a disabled one leaves it: %s" % [kinds])
	ac.set_flag("Turret out of ammunition", "muted", false)
	ac.set_flag("Entity destroyed", "disabled", false)
	m.alerts_changed.emit()
	await get_tree().process_frame
	check(ui.alerts.map_marks().any(func(d: Dictionary) -> bool: return d["kind"] == "destroyed"), "and back when enabled again")
	# (Testing) The minimap following another surface's map shows that surface's alert only.
	m.map_si = 3
	mini._redraw = true
	for i in 3:
		await get_tree().process_frame
	check(not kinds_of.call(mini.alerts_placed).has("no_ammo") and not kinds_of.call(mini.alerts_placed).has("destroyed"),
		"the minimap on another surface leaves the character's surface's alerts out: %s" % [mini.alerts_placed])
	m.map_si = 0
	# (Testing) The map view zoomed far in and far out: each alert at its tile's spot, the far one never.
	ui.open_map(true)
	view.centre = c
	view.following = false
	for z in [0.05, 0.5, 16.0]:
		view.zoom = z
		view._redraw = true
		for i in 3:
			await get_tree().process_frame
		var zk: Array = kinds_of.call(view.alerts_placed)
		print("TESTER map view zoom %s: size %s scale %.2f placed %s" % [z, view.size, view.scale_now(), view.alerts_placed])
		# Every alert placed at its own tile's spot; every one whose spot is on screen placed (those just off
		# the edge may still show, by the icon's size); never the far one, never another surface's.
		var want := {"destroyed": Vector2(4, 0), "attack": Vector2(4, 0), "no_ammo": Vector2(-4, 2), "no_material": Vector2(0, 3)}
		var ok := not zk.has("train_path") and not zk.has("fire")
		for p in view.alerts_placed:
			ok = ok and want.has(p[0]) and (p[1] as Vector2).distance_to(view.tiles_to_screen(c + want[p[0]])) < 1.0
		for k in want:
			if Rect2(Vector2.ZERO, view.size).has_point(view.tiles_to_screen(c + want[k])):
				ok = ok and zk.has(k)
		check(ok and not zk.is_empty(), "the map view at zoom %s: the alerts on it at their spots, the far one never: %s" % [z, view.alerts_placed])
	view.following = true
	ui.open_map(false)
	await get_tree().process_frame
	# (Testing) A big list (40 of each of 7 kinds, the bridge's PER_KIND; 5 of them on the maps): the cost of one minimap draw of them.
	var big: Array = []
	var n_big := 0
	for kind in ["destroyed", "attack", "no_ammo", "no_fuel", "unplugged", "no_material", "train_path"]:
		var ents: Array = []
		for j in 40:
			var t := c + Vector2(float(j % 8) * 3.0 - 12.0, float(j / 8) * 3.0 - 7.0) + Vector2(0.5, 0.5) * float(n_big % 3)
			ents.append([roundi(t.x * 256.0), roundi(t.y * 256.0), 1, "gun-turret", 2000 + n_big * 40 + j])
		big.append([kind, 40, ents])
		n_big += 1
	m.handle({"t": "al", "l": big})
	await get_tree().process_frame
	var marks: Array = ui.alerts.map_marks()
	var probe := Control.new()
	probe.size = mini._area.size
	var cost := [0, 0, 0]  # usec for 20 draws, placed, usec for 20 map_marks()
	var probe_draw := func() -> void:
		var t0 := Time.get_ticks_usec()
		var placed_n := 0
		for r in 20:
			placed_n = MapCache.draw_alerts(probe, marks, func(t: Vector2) -> Vector2: return probe.size / 2.0 + (t - c) * scale,
				float(Kit.px(16)), Rect2(Vector2.ZERO, probe.size), 1).size()
		cost[0] = Time.get_ticks_usec() - t0
		cost[1] = placed_n
		t0 = Time.get_ticks_usec()
		for r in 20:
			ui.alerts.map_marks()
		cost[2] = Time.get_ticks_usec() - t0
	probe.draw.connect(probe_draw)
	add_child(probe)
	await get_tree().process_frame
	await get_tree().process_frame
	probe.queue_free()
	print("TESTER minimap alerts cost: %d marks, %d placed, draw_alerts %.1f us each, map_marks %.1f us each"
		% [marks.size(), cost[1], cost[0] / 20.0, cost[2] / 20.0])
	check(marks.size() == 200 and cost[1] > 0 and cost[0] / 20.0 < 2000.0,
		"280 alerts sent, 200 on the maps (no_fuel and unplugged are status-only): one draw of them under 2 ms (%.1f us, %d placed)" % [cost[0] / 20.0, cost[1]])
	# (Testing) Redraws on the real clock over 120 frames, with the same `al` again every second as the bridge
	# sends it: the minimap is drawn again on the blink's flips and on `al`, not every frame.
	MapCache.alerts_clock_msec = -1
	var draws := [0]
	var count_draw := func() -> void: draws[0] += 1
	mini._area.draw.connect(count_draw)
	var t_start := Time.get_ticks_msec()
	var als := 0
	var next_al := 0
	for f in 120:
		if Time.get_ticks_msec() - t_start >= next_al:
			m.handle({"t": "al", "l": big})
			als += 1
			next_al += 1000
		await get_tree().process_frame
	var span := Time.get_ticks_msec() - t_start
	var flips_due := int(span / 500) + 2
	print("TESTER minimap redraws, alerts: %d draws in 120 frames over %d ms, %d al messages" % [draws[0], span, als])
	check(draws[0] < 120 and draws[0] <= flips_due + als + 1,
		"with alerts the minimap is drawn on blink flips and updates only: %d draws, 120 frames, %d ms, %d al" % [draws[0], span, als])
	# The same with no alerts (for the report: an unchanged `al` still asks for a redraw).
	m.handle({"t": "al", "l": []})
	await get_tree().process_frame
	draws[0] = 0
	t_start = Time.get_ticks_msec()
	als = 0
	next_al = 0
	for f in 120:
		if Time.get_ticks_msec() - t_start >= next_al:
			m.handle({"t": "al", "l": []})
			als += 1
			next_al += 1000
		await get_tree().process_frame
	span = Time.get_ticks_msec() - t_start
	print("TESTER minimap redraws, no alerts: %d draws in 120 frames over %d ms, %d al messages" % [draws[0], span, als])
	check(draws[0] == 0, "with no alerts an unchanged `al` draws nothing: %d draws, %d al" % [draws[0], als])
	mini._area.draw.disconnect(count_draw)
	# shown_changed (the maps' redraw) fires only when the marks change, never with the switch off.
	var fired := [0]
	var count_fired := func() -> void: fired[0] += 1
	ui.alerts.shown_changed.connect(count_fired)
	var one := [e.call("destroyed", c + Vector2(4, 0), 1, 901)]
	m.handle({"t": "al", "l": one})
	m.handle({"t": "al", "l": one})
	m.handle({"t": "al", "l": one})
	check(fired[0] == 1, "one change, then the same `al` twice: the maps told once (%d)" % fired[0])
	m.handle({"t": "al", "l": [e.call("destroyed", c + Vector2(5, 0), 1, 901)]})
	check(fired[0] == 2, "an alert that moved: the maps told again (%d)" % fired[0])
	# Steady kinds alone: the blink's flips draw nothing.
	m.handle({"t": "al", "l": [["no_material", 1, [[roundi(c.x * 256.0), roundi(c.y * 256.0), 1, "inserter", 905, "iron-plate"]]]]})
	var steady_flip := false
	for half in [0, 500, 1000]:
		MapCache.alerts_clock_msec = half
		steady_flip = steady_flip or mini._alerts_blinked() or view._alerts_blinked()
	check(not ui.alerts.map_marks().is_empty() and not steady_flip, "only steady kinds shown: no redraw on the blink's flips")
	MapCache.alerts_clock_msec = -1
	Alerts.map_marks_on = false
	m.handle({"t": "al", "l": []})
	var off_from := int(fired[0])
	m.handle({"t": "al", "l": one})
	m.handle({"t": "al", "l": [e.call("attack", c + Vector2(4, 0), 1, 902)]})
	m.handle({"t": "al", "l": []})
	check(fired[0] == off_from, "--minimap-alerts=off: alerts coming and going never ask the maps to redraw (%d)" % (fired[0] - off_from))
	Alerts.map_marks_on = true
	ui.alerts.shown_changed.disconnect(count_fired)
	# (Testing) No bridge traffic of its own: nothing about alerts was sent.
	var asked: Array = sent().filter(func(msg: Dictionary) -> bool: return str(msg.get("t", "")).begins_with("al"))
	check(asked.is_empty(), "the maps' alerts send nothing to the bridge: %s" % [asked])
	m.handle({"t": "al", "l": [
		e.call("destroyed", c + Vector2(4, 0), 1, 901), e.call("no_ammo", c + Vector2(-4, 2), 1, 903)]})
	await get_tree().process_frame
	# The switch off: nothing on either view.
	MapCache.alerts_clock_msec = 500
	Alerts.map_marks_on = false
	mini._redraw = true
	for i in 3:
		await get_tree().process_frame
	check(mini.alerts_placed.is_empty() and ui.alerts.map_marks().is_empty() and not mini._alerts_blinked() and not mini._alerts_blinked(),
		"--minimap-alerts=off: no alerts on the maps, no blink redraws")
	Alerts.map_marks_on = true
	MapCache.alerts_clock_msec = -1
	m.handle({"t": "al", "l": []})
	await get_tree().process_frame
	check(ui.alerts.map_marks().is_empty(), "no alerts: nothing to draw")


func _map(ui) -> void:
	ui.map_cache.flush()
	check(ui.map_cache.is_charted(Vector2i(1, -2)) and not ui.map_cache.is_charted(Vector2i(5, 0)), "charts reach the map's pages")
	check(ui.minimap.visible, "minimap shows")
	sent()
	key(KEY_M)
	await get_tree().process_frame
	check(ui.map_open() and ui.minimap.visible, "M opens the map; the minimap stays (H22)")
	var view = ui.map_view
	view.centre = Vector2(300, -200)
	view.following = false
	view.zoom = 2.0
	await get_tree().process_frame
	await get_tree().process_frame
	check(ui.minimap.look_at == Vector2(300, -200) and ui.minimap._drawn_at == Vector2(300, -200) and ui.minimap.map_asks,
		"in the map view the minimap follows the map's view, which does the asking (H22): %s" % [ui.minimap._drawn_at])
	view.centre = Vector2.ZERO
	await get_tree().process_frame
	# Right click on empty ground: create a tag there.
	var spot: Vector2 = view.tiles_to_screen(Vector2(-20, 12))
	view.edit_tag_at(spot)
	check(view.dialog.is_open() and not view.dialog.editing, "right click opens the create-tag dialog")
	view.dialog.text_field.text = "Copper"
	view.dialog._pick("copper-ore")
	view.dialog.confirm()
	var add := sent_one("tag_add")
	check(add.get("text") == "Copper" and add.get("icon") == ["item", "copper-ore"]
		and absf(float(add.get("x", 0)) / 256.0 + 20.0) < 0.5 and absf(float(add.get("y", 0)) / 256.0 - 12.0) < 0.5
		and not view.dialog.is_open(), "confirm sends tag_add at the clicked spot")
	# A tag made in the game with a signal icon: editing its text keeps the icon's type (it was sent back as an
	# item, which the game refuses, and the edit lost the tag).
	ui.model.map_tags.append({"id": 77, "position": Vector2(40, 40), "text": "sig", "icon_type": "virtual", "icon_name": "signal-A"})
	view.edit_tag_at(view.tiles_to_screen(Vector2(40, 40)))
	view.dialog.text_field.text = "sig2"
	view.dialog.confirm()
	var sig := sent_one("tag_add")
	check(sig.get("text") == "sig2" and sig.get("icon") == ["virtual", "signal-A"], "editing a signal-icon tag keeps its icon type: %s" % [sig])
	ui.model.map_tags.pop_back()
	# A left click (no drag) on a tag opens its properties; the dialog can pick any signal (Factorio's titles).
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = view.tiles_to_screen(Vector2(5, -2))
	view._gui_input(press)
	var release := press.duplicate() as InputEventMouseButton
	release.pressed = false
	view._gui_input(release)
	check(view.dialog.is_open() and view.dialog.editing and view.dialog._title.text == "Tag properties", "a left click on a tag opens Tag properties")
	var press2 := press.duplicate() as InputEventMouseButton
	press2.double_click = true
	view._gui_input(press2)
	check(view.dialog.is_open(), "the second press of a double click on a tag keeps its dialog open")
	view.dialog.close()
	view.settings.set_value("map/show_tags", false)
	check(view.tag_at(view.tiles_to_screen(Vector2(5, -2))).is_empty(), "a hidden tag (Tags layer off) can't be clicked")
	view.settings.set_value("map/show_tags", true)
	view.edit_tag_at(spot)
	check(view.dialog._title.text == "New tag", "an empty spot opens New tag")
	var asked := []
	view.dialog.choose_icon = func(cb: Callable) -> void: asked.append(cb)
	view.dialog._pick_custom()
	check(asked.size() == 1, "the last slot asks for the signal chooser")
	asked[0].call("fluid", "crude-oil")
	view.dialog.text_field.text = "Oil"
	view.dialog.confirm()
	check(sent_one("tag_add").get("icon") == ["fluid", "crude-oil"], "a tag takes any signal: %s" % [sent_one("tag_add")])
	# A4: with the artillery remote held a click fires there (here on a tag) and opens nothing; a drag moves the map.
	var shooter := PlayerInput.new()
	shooter.cursor_tool = "artillery"
	var player_was: Node = view.player
	view.player = shooter
	sent()
	view._gui_input(press)
	view._gui_input(release)
	view._gui_input(press2)
	view._gui_input(release)
	var shots := sent()
	var fired: Vector2 = view.screen_to_tiles(press.position)
	check(shots.size() == 1 and shots.all(func(c: Dictionary) -> bool: return (c.get("t") == "throw" and c.get("item") == "artillery-targeting-remote"
			and int(c.get("x", 0)) == int(fired.x * 256.0) and int(c.get("y", 0)) == int(fired.y * 256.0))),
		"A4: a click on the map with the artillery remote fires there, a double click once: %s" % [shots])
	check(not view.dialog.is_open() and shooter.cursor_tool == "artillery", "A4: no tag dialog, and the remote stays in the hand")
	var away := InputEventMouseButton.new()  # on the same tag
	away.button_index = MOUSE_BUTTON_RIGHT
	away.pressed = true
	away.position = press.position
	view._gui_input(away)
	check(shooter.cursor_tool == "" and not view.dialog.is_open() and sent().is_empty(), "A4: a right click on the map puts the remote away and touches nothing there")
	shooter.cursor_tool = "artillery"
	view._gui_input(press)
	view._gui_input(away)
	view._gui_input(release)
	check(shooter.cursor_tool == "" and not view.dialog.is_open() and sent().is_empty(), "A4: put away with the left button down, letting that go opens nothing")
	away.position = spot
	shooter.cursor_tool = "artillery"
	view._gui_input(away)
	check(shooter.cursor_tool == "" and not view.dialog.is_open() and sent().is_empty(), "A4: nor does it ask for a ghost on an empty spot")
	shooter.cursor_tool = "artillery"
	view._gui_input(press)
	var pull := InputEventMouseMotion.new()
	pull.button_mask = MOUSE_BUTTON_MASK_LEFT
	pull.position = press.position + Vector2(60, 0)
	pull.relative = Vector2(60, 0)
	view._gui_input(pull)
	var pulled := release.duplicate() as InputEventMouseButton
	pulled.position = pull.position
	view._gui_input(pulled)
	check(sent().is_empty() and view.centre.x < 0.0, "A4: a drag with it moves the map and fires nothing: %s" % [view.centre])
	view._gui_input(press)
	view._gui_input(pull)
	var back := pull.duplicate() as InputEventMouseMotion
	back.position = press.position + Vector2(1, 0)
	back.relative = Vector2(-59, 0)
	view._gui_input(back)
	view._gui_input(release)
	check(sent().is_empty(), "A4: nor does a drag out and back to where it began")
	view.centre = Vector2.ZERO
	var si_was: int = ui.model.map_si
	ui.model.map_si = 99
	view._gui_input(press)
	view._gui_input(release)
	check(sent().is_empty(), "A4: on another surface's map it fires nothing")
	Bridge.remote_artillery = true
	view._gui_input(press)
	view._gui_input(release)
	Bridge.remote_artillery = false
	var afar := sent_one("throw")
	check(afar.get("si") == 99 and afar.get("item") == "artillery-targeting-remote", "A4: with a bridge that takes it, on the surface shown: %s" % [afar])
	ui.model.map_si = si_was
	# The remote held: the force's artillery ranges as rings, whatever the turret layer's switch; let go: gone.
	var turrets_were: bool = bool(view.settings.get_value("map/show_turrets"))
	ui.model.handle({"t": "chart", "cx": 9, "cy": 9, "n": 1, "pal": [[1, 2, 3]], "px": [0],
		"ov": [["a", 304 * 256, 304 * 256, 20]]})
	view.centre = Vector2(304, 304)
	var window_before := get_window().size
	get_window().size = Vector2i(1920, 1080)  # (64 x 64 without a screen: a view all inside the ring shows none)
	await get_tree().process_frame
	view._process(0.0)
	await get_tree().process_frame
	var rings_held: Array = [view.layers.artillery_held, view.layers.rings_drawn]
	shooter.cursor_tool = ""
	view._process(0.0)
	await get_tree().process_frame
	check(rings_held == [true, 1] and view.layers.artillery_held == false and view.layers.rings_drawn == 0
		and bool(view.settings.get_value("map/show_turrets")) == turrets_were,
		"A4: the artillery ranges show while the remote is held: %s, then %d" % [rings_held, view.layers.rings_drawn])
	ui.model.handle({"t": "chart", "cx": 9, "cy": 9, "n": 0})
	view.centre = Vector2.ZERO
	view.player = player_was
	shooter.free()
	get_window().size = window_before
	await get_tree().process_frame
	# E with the dialog open: an e while its field is typed in, the confirm button once a click beside it ended that.
	view.edit_tag_at(spot)
	view.dialog.text_field.text = "Cok"
	view.dialog.text_field.caret_column = 3
	sent()
	var e_key := InputEventKey.new()
	e_key.physical_keycode = KEY_E
	e_key.keycode = KEY_E
	e_key.unicode = 101
	e_key.pressed = true
	get_viewport().push_input(e_key)
	check(view.dialog.text_field.text == "Coke" and view.dialog.is_open() and view.dialog.text_field.has_focus(),
		"A5: E while typing a tag's name types an e: %s" % view.dialog.text_field.text)
	for i in 2:
		await get_tree().process_frame  # (its rows have their places a frame after it opened)
	var beside := InputEventMouseButton.new()
	beside.button_index = MOUSE_BUTTON_LEFT
	beside.pressed = true
	beside.position = view.dialog.get_global_transform_with_canvas() * Vector2(3, 3)
	ui._input(beside)
	check(not view.dialog.text_field.has_focus() and view.dialog.is_open(), "A5: a click beside the field ends the typing")
	ui.open_research(true)
	check(not ui.confirm_top() and view.dialog.is_open(), "A5: under another window the tag isn't confirmed")
	ui.open_research(false)
	sent()
	var e_took: bool = ui.confirm_top()
	check(e_took and sent_one("tag_add").get("text") == "Coke" and not view.dialog.is_open(), "A5: E then confirms: the tag is added")
	view.edit_tag_at(spot)
	Settings.set_value("interface", "e_confirms", false, false)
	check(not ui.confirm_top() and view.dialog.is_open(), "A5: interface/e_confirms off: E confirms nothing")
	Settings.set_value("interface", "e_confirms", true, false)
	view.dialog.close()
	check(not ui.confirm_top(), "A5: with nothing to confirm E goes on")
	# Deleting a platform asks first; E puts the question away and deletes nothing.
	var panel_was = ui.platform_windows.panel
	var platforms := PlatformPanel.new()
	add_child(platforms)
	platforms.handle({"t": "plat", "on": 0, "here": "nauvis", "dest": [], "k": 6000, "dl": [], "dt": 18000,
		"l": [{"i": 2, "n": "Orbiter", "loc": "nauvis", "st": "paused", "sp": 0.0, "pa": 1, "hub": 9}]})
	ui.platform_windows.panel = platforms
	ui.platform_windows.ask(2, "Orbiter")
	var platform_asked: bool = ui.platform_windows.asks()
	sent()
	var e_put_away: bool = ui.confirm_top()
	check(platform_asked and e_put_away and not ui.platform_windows.is_open() and sent_one("plat_del").is_empty(),
		"E doesn't delete a platform: it puts the question away")
	ui.platform_windows.panel = panel_was
	platforms.free()
	# Esc closes what lies over the map before the map: a window, a building's screen.
	ui.open_research(true)
	check(ui.escape() and not ui.research.is_open() and ui.map_open(), "Esc closes a window over the map and leaves the map")
	ui.screen.unit = 42
	check(ui.escape() and ui.screen.unit == 0 and ui.map_open(), "and so a building's window opened from the map")
	ui.open_research(true)
	view.edit_tag_at(spot)
	check(ui.escape() and not view.dialog.is_open() and ui.research.is_open() and ui.map_open(), "a tag's window goes before it")
	ui.open_research(false)
	# The title bar's Search finds tags by name and a click looks at one.
	ui.remote_frame.search_requested.emit()
	view.search_field.text = "base"
	view.refresh_search()
	check(view.search_panel.visible and view.search_matches().size() == 1 and view.search_matches()[0]["id"] == 3, "Search finds the tag named base")
	view._ask_search()  # M4: at once (typing waits a moment)
	view.centre = Vector2(900, 900)
	(view._search_list.get_child(0) as Button).pressed.emit()
	check(view.centre == Vector2(5, -2) and view.search_panel.visible, "a search result centres the map on the tag (M4: the list stays)")
	view.close_search()
	view.centre = Vector2.ZERO
	# On the existing tag (id 3 at 5, -2): edit, then delete.
	view.edit_tag_at(view.tiles_to_screen(Vector2(5, -2)))
	check(view.dialog.editing and view.dialog.text_field.text == "base" and view.dialog.icon_name == "iron-plate", "right click on a tag edits it")
	view.dialog.deleted.emit()
	view.dialog.close()
	check(sent_one("tag_del").get("id") == 3, "delete sends tag_del")
	view.edit_tag_at(view.tiles_to_screen(Vector2(5, -2)))
	key(KEY_ESCAPE)
	await get_tree().process_frame
	check(not view.dialog.is_open() and ui.map_open(), "Esc closes the tag dialog first")
	var before: Vector2 = view.centre
	view.zoom_by(2.0, Vector2(10, 10))
	check(view.zoom == 4.0 and view.centre != before, "wheel zoom keeps the point under the mouse")
	key(KEY_ESCAPE)
	await get_tree().process_frame
	check(not ui.map_open() and ui.minimap.visible, "Esc closes the map")
	await get_tree().process_frame
	check(ui.minimap.look_at == Vector2.INF and not ui.minimap.map_asks, "and the minimap follows the character again")
	key(KEY_M)
	await get_tree().process_frame
	key(KEY_M)
	await get_tree().process_frame
	check(not ui.map_open(), "M again closes it")
	# Owner's #1: the game menu (front_end.gd) gets Esc before the HUD and asks ui.escape(), so
	# everything the HUD can have open must say yes there, not only the windows in is_open().
	check(not ui.escape(), "with nothing open Esc is left to the game menu")
	var esc_cases := {
		"the map view": [func() -> void: ui.open_map(true), func() -> bool: return ui.map_open()],
		"the quickbar's page chooser": [func() -> void: ui.quickbar.open_chooser(0, true), func() -> bool: return ui.quickbar.chooser_open()],
		"the remote view": [func() -> void: ui.remote = true, func() -> bool: return ui.remote],
		"the blueprint library": [func() -> void: ui.planners.toggle_library(), func() -> bool: return ui.planners.library_window.is_open()],
		"the inventory": [func() -> void: ui.toggle_inventory(), func() -> bool: return ui.is_open()],
	}
	for what in esc_cases:
		esc_cases[what][0].call()
		await get_tree().process_frame
		var was_open: bool = esc_cases[what][1].call()
		var took := bool(ui.escape())
		check(was_open and took and not esc_cases[what][1].call(), "Esc closes %s instead of opening the game menu" % what)
		ui.close_all()
	check(not ui.escape(), "and then nothing is left open")
	# Requests: a 40 x 10 chunk area goes out as two blocks (the mod takes 32 x 32 at most), one at
	# a time; asking for the same area again sends nothing until the refresh.
	var cache = ui.map_cache
	sent()
	var n0: int = cache.requests_sent
	cache.want(Rect2i(0, 0, 40, 10), 4, 60.0)
	var req := sent_one("map")
	check(req.get("res") == 4 and int(req.get("cx2", 99)) - int(req.get("cx1", 0)) < 32 and cache.requests_sent == n0 + 1, "map request in blocks of 32 chunks")
	cache.want(Rect2i(0, 0, 40, 10), 4, 60.0)
	check(cache.requests_sent == n0 + 1, "same area: no new request while the first block is coming")
	# Settings: the minimap's switch and size.
	var settings = UiSettings.shared()
	settings.set_value("map/minimap", false)
	check(not ui.minimap.visible, "minimap setting hides it")
	settings.set_value("map/minimap", true)
	settings.set_value("map/minimap_size", 9999)
	check(settings.get_value("map/minimap_size") == 480 and ui.minimap.size.x == ui.minimap.side_px(), "minimap size is clamped and applied (as far as the window has room)")
	ui.minimap.set_max_side(INF)
	check(ui.minimap.size.x == Kit.px(480), "with room it is the full size")
	settings.set_value("map/minimap_size", 240)
	var cfg := ConfigFile.new()
	check(cfg.load(TEST_SETTINGS) == OK and cfg.get_value("map", "minimap_size") == 240, "UI settings are saved in the one settings file")
	Settings.set_value("map", "minimap", false)
	check(not ui.minimap.visible, "a change through settings.gd reaches the minimap too")
	Settings.set_value("map", "minimap", true)

	# The map view's layers: they come with the charts and follow the map view's switches.
	var m = ui.model
	m.handle({"t": "chart", "cx": 0, "cy": 0, "n": 1, "pal": [[10, 20, 30]], "px": [0], "ov": [
		["e", 2560, 2560, 2.5], ["t", 2816, 2560, 18], ["l", 3072, 3072, 25, 55], ["s", 2048, 2048, "Iron"],
		["g", 1536, 1536, 1], ["c", 3584, 2048, "iron-gear-wheel"], ["b", 1024, 1024]]})
	var ov: Array = m.map_overlays.get(Vector2i(0, 0), [])
	check(ov.size() == 7 and ov[0][0] == "e" and ov[0][1] == 10.0 and ov[3][3] == "Iron", "chart overlays reach the model in tiles")
	# P3: stop names in Factorio's map colours (utility constants): white, red disabled, blue full.
	check(MapLayersScript.stop_text_color(["s", 0, 0, "Iron"]) == Color(1, 1, 1) and MapLayersScript.stop_text_color(["s", 0, 0, "Iron", 0]) == Color(1, 1, 1)
		and MapLayersScript.stop_text_color(["s", 0, 0, "Iron", 1]) == Color(0.9, 0.2, 0.2)
		and MapLayersScript.stop_text_color(["s", 0, 0, "Iron", 2]) == Color(0.5, 0.5, 0.9),
		"a stop's name on the map: white, red while disabled, blue while full")
	# G1: rail signals in the chart's signal colours; a chain signal by its chain state (red when closed by circuit).
	var sig_cols := []
	for r in [["g", 0, 0, 0], ["g", 0, 0, 1], ["g", 0, 0, 2], ["g", 0, 0, 3], ["g", 0, 0, 0, 2], ["g", 0, 0, 1, 2], ["g", 0, 0, 0, 3],
			["g", 0, 0, 1, 1], ["g", 0, 0, 2, 2], ["g", 0, 0, 3, 1]]:
		sig_cols.append(MapLayersScript.signal_color(r))
	check(sig_cols == [Color(0, 1, 0), Color(1, 0, 0), Color(1, 1, 0), Color(1, 0, 0), Color(0, 0, 1), Color(0, 0, 1), Color(1, 0, 0),
		Color(0, 1, 0), Color(1, 1, 0), Color(1, 0, 0)],
		"signals: open green, closed red, reserved yellow, closed by the circuit red; a chain signal partially open blue, none open red, all open green, circuit-closed red: %s" % [sig_cols])
	key(KEY_M)
	await get_tree().process_frame
	view.centre = Vector2(10, 10)
	view.following = false
	view.zoom = 4.0
	view._redraw = true
	await get_tree().process_frame
	var turrets: Button = view.panel.find_child("map-show_turrets", true, false)
	check(turrets != null and not turrets.button_pressed and not view.layers._groups["turret"][0].visible, "turret coverage is off by default")
	check(turrets.toggle_mode and turrets.theme_type_variation == "FSideButton" and turrets.tooltip_text == "Turret coverage"
		and view.panel.find_child("TrainsOverview", true, false) == null,
		"Factorio's map view settings: an icon toggle per layer with its name as the tooltip, no extra Trains button (C5)")
	turrets.button_pressed = true
	await get_tree().process_frame
	await get_tree().process_frame
	check(bool(settings.get_value("map/show_turrets")) and view.layers._groups["turret"][0].visible, "the map view's switch turns turret coverage on")
	check(view.layers._visible_entries(0).size() == 7, "the layers find the chunk's entries in view")
	settings.set_value("map/show_electric", false)
	var electric: Button = view.panel.find_child("map-show_electric", true, false)
	await get_tree().process_frame
	await get_tree().process_frame
	check(not electric.button_pressed and not view.layers._groups["electric"][0].visible, "a switch changed in Settings shows on the map view")
	settings.set_value("map/show_electric", true)
	settings.set_value("map/show_turrets", false)

	# The surface switcher: a button per planet and platform; another surface's map is asked for
	# with its `si`, its charts are kept apart, and closing the map goes back to the character's.
	m.set_character_surface(1)
	m.handle({"t": "surfs", "l": [[1, "nauvis", "nauvis", "", 0], [3, "vulcanus", "vulcanus", "", 0], [5, "platform-1", "", "Orbiter", 1]]})
	await get_tree().process_frame
	var vulcanus: Button = view.surfaces_panel.find_child("Surface3", true, false)
	check(view.surfaces_panel.visible and vulcanus != null and view.surfaces_panel.find_child("Surface5", true, false) != null,
		"the map lists the planets and platforms to switch to")
	# H13: the map's logistic layer shows every roboport of the surface (`mrp`), not only those in the
	# charts loaded, and their construction areas count as seen (not dimmed).
	var was_ready: bool = Bridge.world_ready
	Bridge.world_ready = true
	sent()
	m.ask_roboports(1)
	var mrp_ask := sent_one("mrp")
	m.ask_roboports(1)
	var mrp_again := sent_one("mrp")
	Bridge.world_ready = was_ready
	check(int(mrp_ask.get("si", 0)) == 1 and mrp_again.is_empty(), "a map asks for its surface's roboports (mrp), not again for 10 s: %s" % [mrp_ask])
	var mq := int(mrp_ask.get("q", 0))
	m.handle({"t": "mrp", "si": 1, "q": mq, "part": 1, "last": 0, "l": [1000 * 256, 1000 * 256, 25 * 256, 55 * 256]})
	check(m.roboports_of(1).is_empty(), "a list in parts counts once its last part is in")
	m.handle({"t": "mrp", "si": 1, "q": mq, "part": 2, "last": 1, "l": [3072, 3072, 25 * 256, 55 * 256]})
	check(m.roboports_of(1).size() == 8 and m.roboport_covers(1, Vector2i(31, 31)) and m.roboport_covers(1, Vector2i(30, 32))
		and not m.roboport_covers(1, Vector2i(34, 31)) and not m.roboport_covers(3, Vector2i(31, 31)),
		"the roboports arrive, and the chunks whose middle a construction area holds count as seen")
	m.handle({"t": "mtr", "si": 1, "part": 1, "parts": 1, "l": [], "cov": []})
	check(m.map_coverage_known and m.chunk_covered(Vector2i(31, 31), Vector2(-5000, 0)) and not m.chunk_covered(Vector2i(40, 40), Vector2(-5000, 0)),
		"the map dims what no radar sees but not a roboport's construction area (H13)")
	view.centre = Vector2(1000, 1000)
	view.zoom = 1.0
	view.layers.redraw(view.centre, view.scale_now())
	var far_squares: Array = view.layers.roboport_squares("construction")
	check(far_squares.size() == 1 and is_equal_approx(far_squares[0].size.x, 110.0 * view.scale_now()),
		"the map view draws a roboport far from every chart loaded: %s" % [far_squares])
	view.centre = Vector2(12, 12)
	view.layers.redraw(view.centre, view.scale_now())
	check(view.layers.roboport_squares("logistic").size() == 1, "one in a chart's rows and the list is drawn once")
	m.handle({"t": "mrp", "si": 1, "q": mq, "part": 1, "last": 1, "l": []})
	check(view.layers.roboport_squares("logistic").size() == 1 and not m.roboport_covers(1, Vector2i(31, 31)),
		"the list empties; a roboport the charts show is still drawn from them")
	view.centre = Vector2.ZERO
	view.zoom = 4.0
	var plain: Array = view._plain_name("[item=space-science-pack] run [planet=vulcanus]")
	check(not str(plain[0]).contains("[") and str(plain[0]).contains("run") and plain[1] == "space-science-pack",
		"a platform's rich-text name shows as words, its first item as the icon: %s" % [plain])
	sent()
	vulcanus.pressed.emit()
	await get_tree().process_frame
	var lpad_ask := {}
	for msg in sent():
		if msg.get("t", "") == "lpad":
			lpad_ask = msg
	check(int(lpad_ask.get("si", 0)) == 3 and view.centre == Vector2.ZERO, "switching to a planet asks where its landing pad is (H23): %s" % [lpad_ask])
	m.handle({"t": "lpad", "si": 3, "q": int(lpad_ask.get("q", 0)), "x": 40 * 256, "y": -30 * 256})
	check(view.centre == Vector2(40, -30), "and the map centres on it: %s" % [view.centre])
	view.show_surface(3)
	lpad_ask = sent_one("lpad")
	view.zoom_by(1.0 / view.ZOOM_STEP, Vector2(10, 10))
	var moved: Vector2 = view.centre
	m.handle({"t": "lpad", "si": 3, "q": int(lpad_ask.get("q", 0)), "x": 400 * 256, "y": 0})
	check(view.centre == moved, "an answer after the view was moved leaves it where it is")
	view.zoom = 4.0
	cache._last_send = -1e9
	cache.want(Rect2i(-2, -2, 4, 4), 4, 60.0)
	var vreq := sent_one("map")
	check(m.map_si == 3 and int(vreq.get("si", 0)) == 3 and not cache.is_charted(Vector2i(1, -2)), "switching asks for that surface's map")
	m.handle({"t": "chart", "cx": 0, "cy": 0, "n": 1, "pal": [[200, 80, 20]], "px": [0], "si": 3})
	m.handle({"t": "chart", "cx": 7, "cy": 7, "n": 1, "pal": [[1, 2, 3]], "px": [0], "si": 1})
	m.handle({"t": "tags", "l": [[9, 0, 0, "Lava", "", ""]], "si": 3})
	check(cache.is_charted(Vector2i(0, 0)) and not cache.is_charted(Vector2i(7, 7)) and m.map_tags.size() == 1,
		"charts and tags of the shown surface are kept, a late chart of the other is dropped")
	view.edit_tag_at(view.tiles_to_screen(Vector2(30, 30)))
	view.dialog.text_field.text = "Here"
	view.dialog.confirm()
	check(int(sent_one("tag_add").get("si", 0)) == 3, "a tag goes on the shown surface")
	# Factorio's Remote view frame: title bar and Surfaces; no Add tag / Add ping panel (the owner's call).
	await get_tree().process_frame
	var frame = ui.remote_frame
	check(frame.visible and frame.mode == "map" and view.surfaces_panel.get_parent() == frame and _texts(frame).has("Remote view")
		and _texts(frame).has("Surfaces") and frame.find_child("SpaceMap", true, false) != null and frame.find_child("AddPlatform", true, false) != null,
		"the map is framed as Factorio's Remote view: title bar, Surfaces (Space map, Planets, Platforms, + Add space platform)")
	check(frame.find_child("AddTag", true, false) == null and frame.find_child("AddPing", true, false) == null
		and frame.find_child("Quick_coal", true, false) == null and not _texts(frame).has("Add tag"),
		"no Add tag / Add ping panel or quick tag icons on the map")
	check(view.panel.visible and ui.minimap.visible and view.panel.get_global_rect().position.y >= ui.minimap.get_global_rect().end.y,
		"the map view settings go under the minimap, which the map view keeps (H22)")
	sent()
	var right := InputEventMouseButton.new()
	right.button_index = MOUSE_BUTTON_RIGHT
	right.pressed = true
	right.position = view.tiles_to_screen(Vector2(3, 3))
	view._gui_input(right)
	right = right.duplicate()
	right.pressed = false
	view._gui_input(right)
	var ask := sent_one("unghost")
	check(not view.dialog.is_open() and ask.get("x") == 3 * 256 and ask.get("y") == 3 * 256,
		"a right-click on the map first asks the mod to remove a ghost there (owner's #22): %s" % [ask])
	m.handle({"t": "unghost", "q": int(ask.get("q", 0)), "n": 1})
	check(not view.dialog.is_open(), "a ghost was removed: no tag dialog")
	right = right.duplicate()
	right.pressed = true
	view._gui_input(right)
	ask = sent_one("unghost")
	m.handle({"t": "unghost", "q": int(ask.get("q", 0)), "n": 0})
	check(view.dialog.is_open(), "no ghost there: the right-click opens the tag dialog, as before")
	view.dialog.close()
	# A left click on a building opens its window, as the remote view's: the mod picks it, then opens it with `rv`.
	var picks: Array = []
	for _i in 2:
		sent()
		var left := InputEventMouseButton.new()
		left.button_index = MOUSE_BUTTON_LEFT
		left.pressed = true
		left.position = view.tiles_to_screen(Vector2(5, 6))
		view._gui_input(left)
		left = left.duplicate()
		left.pressed = false
		view._gui_input(left)
		picks = sent()
		var ask_pick: Dictionary = picks[0] if picks.size() == 1 else {}
		if _i == 0:
			check(ask_pick.get("t") == "pick" and ask_pick.get("x") == 5 * 256 and ask_pick.get("y") == 6 * 256 and int(ask_pick.get("r", 0)) > 0,
				"a left click on the map asks the mod for the building there (and opens nothing yet): %s" % [picks])
			m.handle({"t": "pick", "q": int(ask_pick.get("q", 0)), "u": 0})
			check(sent_one("open").is_empty(), "nothing there: no window")
		else:
			m.handle({"t": "pick", "q": int(ask_pick.get("q", 0)), "u": 42, "p": 3, "x": 5 * 256 + 100, "y": 6 * 256 + 100})
			var opened := sent_one("open")
			check(int(opened.get("u", 0)) == 42 and int(opened.get("rv", 0)) == 1 and int(opened.get("x", 0)) == 5 * 256 + 100,
				"the picked building is opened from afar (rv), for the radar and roboport coverage rule: %s" % [opened])
	view.dialog.close()
	await _map_train_paths(ui, view, m)
	key(KEY_ESCAPE)  # the window asked for goes first, it lies over the map
	await get_tree().process_frame
	check(ui.screen.unit == 0 and ui.map_open(), "Esc closes the building's window over the map first")
	key(KEY_ESCAPE)
	await get_tree().process_frame
	check(m.map_si == 0 and cache.is_charted(Vector2i(1, -2)) and cache._stash.has(3),
		"closing the map goes back to the character's surface and its charts")
	key(KEY_M)
	await get_tree().process_frame
	key(KEY_ESCAPE)
	await get_tree().process_frame
	settings.set_value("map/minimap_tags", false)
	check(not bool(Settings.get_value("map", "minimap_tags")), "tags on the minimap can be switched off")
	settings.set_value("map/minimap_tags", true)

	# The older ui.cfg and audio.cfg are read into the one file, once.
	var legacy_ui := ConfigFile.new()
	legacy_ui.set_value("map", "minimap_size", 300)
	legacy_ui.set_value("map", "minimap", false)
	legacy_ui.save("user://ui-test-legacy-ui.cfg")
	var legacy_audio := ConfigFile.new()
	legacy_audio.set_value("audio", "music", 0.4)
	legacy_audio.set_value("effects", "enabled", false)
	legacy_audio.save("user://ui-test-legacy-audio.cfg")
	Settings.legacy = {"user://ui-test-legacy-ui.cfg": {"map": "map"}, "user://ui-test-legacy-audio.cfg": {"audio": "sound"}}
	DirAccess.remove_absolute("user://ui-test-migrated.cfg")
	Settings.use_file("user://ui-test-migrated.cfg")
	check(Settings.get_value("map", "minimap_size") == 300 and Settings.get_value("map", "minimap") == false
		and is_equal_approx(float(Settings.get_value("sound", "music")), 0.4) and Settings.get_value("graphics", "effects") == false,
		"ui.cfg and audio.cfg values are migrated into settings.cfg")
	Settings.set_value("map", "minimap_size", 200)
	Settings.use_file("user://ui-test-migrated.cfg")
	check(Settings.get_value("map", "minimap_size") == 200, "and only once")
	Settings.legacy = {}
	Settings.use_file(TEST_SETTINGS)

	# UI scale changes live: Ctrl+= / Ctrl+- step through Factorio's scales, Ctrl+0 is automatic.
	Settings.set_value("interface", "ui_scale", "1.5")
	check(is_equal_approx(Settings.wanted_ui_scale(), 1.5), "a chosen UI scale is the one wanted")
	Settings.step_ui_scale(1)
	check(Settings.get_value("interface", "ui_scale") == "1.75", "Ctrl+= steps up to the next scale")
	Settings.step_ui_scale(-2)
	check(Settings.get_value("interface", "ui_scale") == "1.25", "Ctrl+- steps down, as the dropdown stores it")
	Settings.set_value("interface", "ui_scale", "2.0")
	Settings.step_ui_scale(1)
	check(Settings.get_value("interface", "ui_scale") == "2.0", "and stops at 200%")
	check(InputMap.has_action("increase_ui_scale") and InputMap.has_action("reset_ui_scale"), "the UI scale keys are controls")
	Settings.set_value("interface", "ui_scale", "auto")
	for f in ["user://ui-test-legacy-ui.cfg", "user://ui-test-legacy-audio.cfg", "user://ui-test-migrated.cfg"]:
		DirAccess.remove_absolute(f)


## The Settings window's tabs, key bindings, the map generator and the mods list, with the server
## folders pointed at a test folder.
## Under a look that draws its own passes (the Cinematic shaders) MSAA is greyed out and a saved MSAA
## is switched to SMAA in the settings (Settings.MSAA_UNDER_LOOK), at the start and when such a look
## comes on mid-run; Zenith's own looks keep it. SMAA is the default.


func _menus() -> void:
	# A modded save whose mod is missing (or at another version): Factorio 2.1.24's --sync-mods tries
	# to download it, fails without a login and says only "unknown error"; its log names the mod.
	var sync_out := "   4.689 Info ModPortal.cpp:612: Downloading /download/space-exploration-graphics/6a762ff78fa6a8630ec108e9?username=<private>&token=<private> to C:\\Users\\x\\Temp\\data\\temp\\space-exploration-graphics_0.7.7.zip\n   4.890 Info HttpSharedState.cpp:187: Status code: 403\nFailed to sync mods with save: Failed to sync mods, unknown error - check the log file."
	var missing := ServerLauncher.missing_from_sync(sync_out)
	check(missing.size() == 1 and missing[0].contains("space-exploration-graphics_0.7.7.zip"),
		"a modded save's mod missing from the mods folder is named with its version, not \"unknown error\": %s" % [missing])
	var data := OS.get_user_data_dir().path_join("ui-test-server")
	DirAccess.make_dir_recursive_absolute(data.path_join("mods/factorio-3d-bridge"))
	DirAccess.make_dir_recursive_absolute(data.path_join("mods/some-mod"))
	_write(data.path_join("mods/factorio-3d-bridge/info.json"), JSON.stringify({"name": "factorio-3d-bridge", "version": "0.2.0", "title": "Zenith bridge"}))
	_write(data.path_join("mods/some-mod/info.json"), JSON.stringify({"name": "some-mod", "version": "1.0.0", "title": "Some mod"}))
	DirAccess.remove_absolute(data.path_join("mods/mod-list.json"))
	Settings.set_value("factorio", "server_data", data)

	var w: Node = SettingsWindow.new()
	add_child(w)
	await get_tree().process_frame
	var find := func(n: String) -> Node: return w.find_child(n, true, false)
	check(w.current_tab() == "Graphics" and find.call("graphics-effects") != null, "the settings window opens on Graphics")
	(find.call("graphics-effects") as CheckBox).button_pressed = false
	check(not FxSettings.effects_enabled, "Show smoke and particles turns the effects off")
	(find.call("graphics-effects") as CheckBox).button_pressed = true
	# The owner's belt step-up: on by default, its box turns the character's step onto belts off and on.
	var step_box := find.call("graphics-belt_step") as CheckBox
	var step_on := Avatar.belt_step()
	if step_box != null:
		step_box.button_pressed = false
	var step_off := Avatar.belt_step()
	if step_box != null:
		step_box.button_pressed = true
	check(step_box != null and step_on and not step_off and Avatar.belt_step() and bool(Settings.DEFAULTS["graphics"]["belt_step"]),
		"Graphics > Step onto belts: on by default, off turns the belt step-up off, on again back")
	(find.call("graphics-brightness") as HSlider).value = 1.2
	check(is_equal_approx(float(Settings.get_value("graphics", "brightness")), 1.2), "brightness applies while dragged")
	var env := Environment.new()
	Settings.apply_environment(env)
	check(env.adjustment_enabled and is_equal_approx(env.adjustment_brightness, 1.2), "and adjusts the 3D environment")
	(find.call("graphics-brightness") as HSlider).value = 1.0
	var filter: Node = ColorFilter.new()
	add_child(filter)
	var filters := find.call("graphics-color_filter") as OptionButton
	filters.select(2)
	filters.item_selected.emit(2)
	check(Settings.get_value("graphics", "color_filter") == "deuteranopia" and filter.visible, "a colour filter covers the screen")
	filters.select(0)
	filters.item_selected.emit(0)
	check(not filter.visible, "and None takes it away")
	filter.queue_free()
	# Render distance: the default is the dual split (View distance (full) 2..50 and Distant horizon 0..512, each its
	# own slider); Manual horizon split off gives one Render distance 2..512 auto-balanced by the 4-tier Level of
	# detail. Far lamp lighting is a setting again.
	var view := find.call("graphics-view_radius") as HSlider
	var view_value := find.call("graphics-view_radius-value") as Button
	var lod_dd := find.call("graphics-lod_quality") as OptionButton
	var view_was := view.value
	var lod_was := lod_dd.selected if lod_dd != null else 1
	var manual_chk := find.call("graphics-distant_horizon_manual") as CheckBox
	var far_lamps := find.call("graphics-far_lights") as CheckBox
	var tints: Array = []
	for v in [10, 11, 20, 21, 50]:
		tints.append(SettingsWindow.view_distance_tint(float(v)))
	var dh_slider := find.call("graphics-distant_horizon") as HSlider
	var dh_value := find.call("graphics-distant_horizon-value") as Button
	var dh_quality := find.call("graphics-distant_horizon_quality") as OptionButton
	var dh_dropoff := find.call("graphics-distant_horizon_dropoff") as OptionButton
	var dh_off_ok: bool = int(Settings.DEFAULTS["graphics"]["distant_horizon"]) == 96 and dh_slider != null and int(dh_slider.value) == 96 and dh_value != null and dh_value.text == "96 chunks (3072 tiles)"
	var dh_on_text := ""
	if dh_slider != null and dh_value != null:
		dh_slider.value = 128
		dh_on_text = dh_value.text
		dh_slider.value = 96
	var dh_q_ok: bool = dh_quality != null and dh_quality.item_count == 5 and dh_quality.get_item_text(dh_quality.selected) == "Medium"
	var dh_d_ok: bool = dh_dropoff != null and dh_dropoff.item_count == 3 and str(Settings.DEFAULTS["graphics"]["distant_horizon_dropoff"]) == "balanced" and dh_dropoff.get_item_text(dh_dropoff.selected) == "Balanced"
	check(RenderDistance.is_manual_split(PackedStringArray()) and manual_chk != null and manual_chk.button_pressed
		and view != null and int(view.max_value) == Settings.VIEW_RADIUS_SLIDER_MAX and Settings.VIEW_RADIUS_MAX == WorldMirror.MAX_VIEW_RADIUS
		and tints == [Color(0, 0, 0, 0), Kit.RED_TEXT, Kit.RED_TEXT, Kit.RED_TEXT, Kit.RED_TEXT]
		and dh_off_ok and dh_slider != null and int(dh_slider.max_value) == Settings.DISTANT_HORIZON_SLIDER_MAX and int(dh_slider.step) == 16
		and dh_on_text == "128 chunks (4096 tiles)" and dh_q_ok and dh_d_ok,
		"Graphics > Render distance: the default is the dual split, View distance (full) + Distant horizon 0..512 (%s) [%s]" % [dh_on_text, [manual_chk != null and manual_chk.button_pressed, view != null and int(view.max_value), tints, dh_off_ok, dh_slider != null and int(dh_slider.max_value), dh_q_ok, dh_d_ok]])
	# How far the ground round the character is explored: Factorio's 5 x 5 unless asked for more.
	var reveal := find.call("graphics-reveal_radius") as HSlider
	var reveal_value := find.call("graphics-reveal_radius-value") as Button
	var reveal_was := reveal_value.text if reveal_value != null else ""
	if reveal != null:
		reveal.value = 5
		reveal.drag_ended.emit(true)
	check(reveal != null and [int(reveal.min_value), int(reveal.max_value), int(reveal.step)] == [2, 5, 1]
		and int(Settings.DEFAULTS["graphics"]["reveal_radius"]) == 2 and reveal_was == "2 chunks (5 × 5), as Factorio"
		and reveal_value.text == "5 chunks (11 × 11)" and int(Settings.get_value("graphics", "reveal_radius")) == 5,
		"Graphics > Explored around you: 5 x 5 chunks as Factorio, up to 11 x 11 (%s)" % reveal_was)
	if reveal != null:
		reveal.value = 2
		reveal.drag_ended.emit(true)
	# Far lamp lighting drives main.gd's far lights (the control is back, the key is read).
	var far_was: bool = bool(Settings.get_value("graphics", "far_lights"))
	check(far_lamps != null and far_lamps.button_pressed == far_was and bool(Settings.DEFAULTS["graphics"]["far_lights"]),
		"Graphics > Far lamp lighting: the checkbox is there and on by default")
	# Manual horizon split off: the one unified Render distance slider and Level of detail.
	if manual_chk != null:
		manual_chk.button_pressed = false
		await get_tree().process_frame
		await get_tree().process_frame
		view = find.call("graphics-view_radius") as HSlider
		view_value = find.call("graphics-view_radius-value") as Button
		lod_dd = find.call("graphics-lod_quality") as OptionButton
		view_was = view.value
		view.value = 500
		var text_500_med := view_value.text if view_value != null else ""
		var text_500_ultra := ""
		var text_500_low := ""
		if lod_dd != null and lod_dd.item_count == 4:
			lod_was = lod_dd.selected
			lod_dd.select(3)
			lod_dd.item_selected.emit(3)
			text_500_ultra = view_value.text
			lod_dd.select(0)
			lod_dd.item_selected.emit(0)
			text_500_low = view_value.text
			lod_dd.select(lod_was)
			lod_dd.item_selected.emit(lod_was)
		view.value = view_was
		var dh_glow := find.call("graphics-distant_horizon_glow") as CheckBox
		var dh_shots := find.call("graphics-distant_horizon_shots") as CheckBox
		var split_off := find.call("graphics-distant_horizon_manual") as CheckBox
		check(not RenderDistance.is_manual_split(PackedStringArray()) and view != null and int(view.max_value) == Settings.RENDER_DISTANCE_MAX
			and lod_dd != null and lod_dd.item_count == 4
			and text_500_med == "500 chunks (8 full + LOD)" and text_500_ultra == "500 chunks (16 full + LOD)" and text_500_low == "500 chunks (5 full + LOD)"
			and find.call("graphics-distant_horizon") == null and find.call("graphics-distant_horizon_quality") == null
			and find.call("graphics-distant_horizon_dropoff") == null and dh_glow != null and dh_glow.button_pressed
			and dh_shots != null and dh_shots.button_pressed and split_off != null and not split_off.button_pressed,
			"Graphics > Manual horizon split off: unified Render distance 2..512 auto-balanced by 4-tier LOD (%s / %s / %s)" % [text_500_low, text_500_med, text_500_ultra])
		if split_off != null:
			split_off.button_pressed = true
		await get_tree().process_frame
		await get_tree().process_frame
		check(RenderDistance.is_manual_split(PackedStringArray()) and find.call("graphics-distant_horizon") != null,
			"and back on, the dual split's two sliders return")
	# Graphics presets: High is today's defaults; a preset sets its settings together and the
	# individual settings stay; changing one by hand shows Custom.
	for key in Settings.PRESETS["high"]:
		check(Settings.PRESETS["high"][key] == Settings.DEFAULTS["graphics"][key], "the High preset keeps the default %s" % key)
	for preset in Settings.PRESETS:
		check((Settings.PRESETS[preset] as Dictionary).keys() == (Settings.PRESETS["high"] as Dictionary).keys(), "the %s preset sets the same settings as High" % preset)
	# The Graphics cards show each control's description as its tooltip (the Moving belt items row has one).
	var belt_box: Control = find.call("graphics-belt_updates")
	check(belt_box != null and belt_box.tooltip_text.begins_with("Has no effect by default"),
		"settings: the Graphics cards give each control its description as a tooltip")
	var preset_box := find.call("graphics-preset") as OptionButton
	check(preset_box != null and str(preset_box.get_item_metadata(preset_box.selected)) == Settings.preset_now(), "the Graphics tab shows the preset in use")
	for i in preset_box.item_count:
		if preset_box.get_item_metadata(i) == "low":
			preset_box.select(i)
			preset_box.item_selected.emit(i)
	await get_tree().process_frame
	check(Settings.get_value("graphics", "shadows") == "low" and Settings.get_value("graphics", "ssao") == false
		and int(Settings.get_value("graphics", "view_radius")) == 5 and Settings.preset_now() == "low", "the Low preset sets shadows, SSAO and view distance together")
	check(str((find.call("graphics-shadows") as OptionButton).get_item_metadata((find.call("graphics-shadows") as OptionButton).selected)) == "low",
		"and the tab's controls show the new values")
	check(bool(Settings.DEFAULTS["graphics"]["ssao"]) and ["high", "ultra"].all(func(p: String) -> bool: return Settings.PRESETS[p]["ssao"] == true)
		and ["low", "medium"].all(func(p: String) -> bool: return Settings.PRESETS[p]["ssao"] == false),
		"ambient occlusion is on by default and in High and Ultra, off in Low and Medium (ao_zoom.gd switches it off zoomed out)")
	check(bool(Settings.DEFAULTS["graphics"]["contact_shading"]) and Settings.PRESETS.values().all(func(p: Dictionary) -> bool: return p["contact_shading"] == true),
		"contact shading is on by default and in every preset")
	check(is_equal_approx(float(Settings.DEFAULTS["graphics"]["god_rays"]), 0.5)
		and is_equal_approx(float(Settings.PRESETS["low"]["god_rays"]), 0.0)
		and is_equal_approx(float(Settings.PRESETS["medium"]["god_rays"]), 0.25)
		and is_equal_approx(float(Settings.PRESETS["high"]["god_rays"]), 0.5)
		and is_equal_approx(float(Settings.PRESETS["ultra"]["god_rays"]), 0.5)
		and find.call("graphics-god_rays") != null,
		"god_rays defaults to 0.5, matches preset progression (0/0.25/0.5/0.5), and exposes Settings slider")
	var keep_path := Settings.path
	var before_cfg := ConfigFile.new()
	before_cfg.set_value("graphics", "ssao", true)
	before_cfg.save("user://ssao-once-test.cfg")
	Settings.use_file("user://ssao-once-test.cfg")
	var turned_off: bool = Settings.get_value("graphics", "ssao") == false
	Settings.set_value("graphics", "ssao", true)
	Settings.use_file("user://ssao-once-test.cfg")
	check(turned_off and Settings.get_value("graphics", "ssao") == true,
		"a settings file saved before has SSAO turned off once; turned on again, it stays on")
	Settings.use_file(keep_path)
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://ssao-once-test.cfg"))
	# An older save of the unified Render distance (view_radius past View distance's 50) is split into View distance
	# (full) + Distant horizon once, and later changes are kept.
	var ud_cfg := ConfigFile.new()
	ud_cfg.set_value("graphics", "view_radius", 256)
	ud_cfg.set_value("graphics", "distant_horizon", 0)
	ud_cfg.set_value("graphics", "distant_horizon_manual", false)
	ud_cfg.save("user://unified-dist-test.cfg")
	Settings.use_file("user://unified-dist-test.cfg")
	var migrated_256: bool = int(Settings.get_value("graphics", "distant_horizon")) == 256 and int(Settings.get_value("graphics", "view_radius")) <= Settings.VIEW_RADIUS_MAX 		and bool(Settings.get_value("graphics", "distant_horizon_manual"))
	Settings.set_value("graphics", "view_radius", 10)
	Settings.use_file("user://unified-dist-test.cfg")
	check(migrated_256 and int(Settings.get_value("graphics", "view_radius")) == 10 and int(Settings.get_value("graphics", "distant_horizon")) == 256,
		"a saved unified view_radius past 50 migrates once into View distance (full) + Distant horizon and respects later changes")
	Settings.use_file(keep_path)
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://unified-dist-test.cfg"))
	# The Model look's projected sprite is gone (owner): no row for it, and a file that chose it
	# reads and saves "colours".
	check(find.call("graphics-model_look") == null and not _texts(w).has("Model look"), "Settings has no Model look any more")
	var sprite_cfg := ConfigFile.new()
	sprite_cfg.set_value("graphics", "model_look", "sprite")
	sprite_cfg.save("user://model-look-test.cfg")
	Settings.use_file("user://model-look-test.cfg")
	sprite_cfg.load("user://model-look-test.cfg")
	check(str(sprite_cfg.get_value("graphics", "model_look", "")) == "colours" and ModelLibrary.look == "colours",
		"a saved sprite look is saved as colours, and models wear the colours")
	Settings.use_file(keep_path)
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://model-look-test.cfg"))
	# A look that sets SSAO and its own clouds itself (the Cinematic look): those rows grey out and say so.
	LooksScript.register("ui-test-own-ao", {"name": "Own AO", "environment": {"ssao_enabled": true}, "own_clouds": false}, "ui-test")
	var look_was: Variant = Settings.get_value("graphics", "look")
	Settings.set_value("graphics", "look", "ui-test-own-ao")
	w.open_tab("Graphics")
	await get_tree().process_frame
	var options := find.call("graphics-look") as OptionButton
	var split := 3 if LooksScript.looks.has(Settings.ZENITH_LOOK) else 2
	check(options.is_item_separator(0) and options.get_item_text(0) == "Official"
		and options.get_item_metadata(split - 1) == "factorio" and options.is_item_separator(split)
		and options.get_item_text(split) == "Add-ons" and options.selected > split
		and options.get_selected_metadata() == "ui-test-own-ao",
		"the Look menu groups official choices first and retains the selected add-on across separators")
	var ssao_box := find.call("graphics-ssao") as CheckBox
	var clouds_box := find.call("graphics-clouds") as CheckBox
	check(Settings.look_overrides("ssao") == "Own AO" and ssao_box.disabled and clouds_box.disabled
		and ssao_box.tooltip_text.begins_with("Set by the Own AO look"),
		"under a look with its own ambient occlusion and clouds, those rows are greyed out and say where they are set")
	var look_args := Switches.args()
	Switches.set_test_args(PackedStringArray(["--look=factorio"]))
	w.open_tab("Graphics")
	await get_tree().process_frame
	var forced_look := find.call("graphics-look") as OptionButton
	check(forced_look.disabled and forced_look.get_selected_metadata() == "factorio"
		and not (find.call("graphics-ssao") as CheckBox).disabled
		and Settings.get_value("graphics", "look") == "ui-test-own-ao",
		"a forced Factorio launch shows the effective look and retains the saved choice")
	Switches.set_test_args(look_args)
	Settings.set_value("graphics", "look", look_was)
	LooksScript.remove_owner("ui-test")
	w.open_tab("Graphics")
	await get_tree().process_frame
	check(not (find.call("graphics-ssao") as CheckBox).disabled and Settings.look_overrides("ssao") == "", "and back under Zenith's own look")
	check(Settings.resolution_choices(Vector2i(2560, 1440), false)[0][0] == "%d × %d (default)" % [Settings.default_window_size().x, Settings.default_window_size().y]
		and Settings.resolution_choices(Vector2i(2560, 1440), true) == [["2560 × 1440", "2560x1440"]]
		and Settings.default_window_size() == Vector2i(1600, 900), "Resolution's default names the window's own size windowed (project.godot's 1600 × 900); full screen is the monitor's own")
	# The Resolution row's list and note follow the window mode.
	var res_box := find.call("graphics-resolution") as OptionButton
	check(Settings.get_value("graphics", "window_mode") == "borderless" and res_box.item_count == 1 and res_box.disabled
		and _tip_has(res_box, "monitor's resolution"),
		"in full screen it is the monitor's own, greyed, and the row's tooltip says so")
	var mode_box := find.call("graphics-window_mode") as OptionButton
	mode_box.select(0)
	mode_box.item_selected.emit(0)
	await get_tree().process_frame
	res_box = find.call("graphics-resolution") as OptionButton
	check(res_box.get_item_text(0).begins_with("1600") and res_box.get_item_text(0).ends_with("(default)") and _tip_has(res_box, "Window size")
		and not res_box.disabled, "windowed, Resolution is the window's size")
	mode_box = find.call("graphics-window_mode") as OptionButton
	mode_box.select(1)
	mode_box.item_selected.emit(1)
	await get_tree().process_frame
	Settings.set_value("graphics", "view_radius", 6)
	preset_box = find.call("graphics-preset") as OptionButton
	check(Settings.preset_now() == "custom" and str(preset_box.get_item_metadata(preset_box.selected)) == "custom", "a setting changed by hand makes it Custom")
	Settings.apply_preset("high")
	check(Settings.preset_now() == "high" and Settings.get_value("graphics", "shadows") == "high" and int(Settings.get_value("graphics", "view_radius")) == 4,
		"High puts the defaults back")
	var project := ConfigFile.new()
	project.load("res://project.godot")
	check(int(project.get_value("rendering", "driver/threads/thread_model", 0)) == Settings.THREAD_SAFE
		and bool(Settings.DEFAULTS["graphics"]["render_thread"])
		and str(project.get_value("application", "config/project_settings_override", "")) == Settings.ENGINE_OVERRIDES,
		"the setting puts the renderer on its own thread by default (written to the overrides at start), project.godot's main thread the fallback")
	var engine_before := FileAccess.get_file_as_string(Settings.ENGINE_OVERRIDES) if FileAccess.file_exists(Settings.ENGINE_OVERRIDES) else ""
	var render_thread := find.call("graphics-render_thread") as CheckBox
	# Off first: a test settings file kept from an earlier run may have it on already.
	render_thread.button_pressed = false
	render_thread.button_pressed = true
	var engine := ConfigFile.new()
	engine.load(Settings.ENGINE_OVERRIDES)
	check(int(engine.get_value("rendering", "driver/threads/thread_model", 0)) == Settings.THREAD_SEPARATE, "turning it on writes the separate render thread for the next start")
	render_thread.button_pressed = false
	engine.load(Settings.ENGINE_OVERRIDES)
	check(int(engine.get_value("rendering", "driver/threads/thread_model", 0)) == Settings.THREAD_SAFE, "and off, the main-thread renderer")
	check(str(project.get_value("rendering", "rendering_device/driver.windows", "")) == "d3d12"
		and bool(project.get_value("rendering", "rendering_device/fallback_to_vulkan", false))
		and str(Settings.DEFAULTS["graphics"]["renderer"]) == "d3d12",
		"Windows draws with Direct3D 12 by default (project.godot and the setting), falling back to Vulkan")
	if OS.get_name() == "Windows":
		var renderer_box := find.call("graphics-renderer") as OptionButton
		check(renderer_box != null and renderer_box.item_count == 2, "Settings > Graphics has the Renderer choice on Windows")
		if renderer_box != null:
			for want in ["vulkan", "d3d12"]:
				for i in renderer_box.item_count:
					if str(renderer_box.get_item_metadata(i)) == want:
						renderer_box.select(i)
						renderer_box.item_selected.emit(i)
				engine.load(Settings.ENGINE_OVERRIDES)
				check(str(engine.get_value("rendering", "rendering_device/driver.windows", "")) == want and Settings.renderer() == want,
					"choosing %s writes it as the next start's Windows driver" % want)
	if engine_before == "":
		DirAccess.remove_absolute(Settings.ENGINE_OVERRIDES)
	else:
		var restore := FileAccess.open(Settings.ENGINE_OVERRIDES, FileAccess.WRITE)
		restore.store_string(engine_before)
		restore.close()

	var pack_tiles := find.call("graphics-pack_tiles") as CheckBox
	var packs_mp: GDScript = load("res://scripts/world/model_packs.gd")
	check(pack_tiles != null and not pack_tiles.button_pressed and not packs_mp.tiles_on, "Ground textures from model packs: a tick box, off by default")
	if pack_tiles != null:
		pack_tiles.button_pressed = true
		check(packs_mp.tiles_on and Settings.get_value("graphics", "pack_tiles") == true, "on: packs' tiles used (model_packs.gd tiles_on)")
		pack_tiles.button_pressed = false
		check(not packs_mp.tiles_on and Settings.get_value("graphics", "pack_tiles") == false, "and back off")
	var pack_decor := find.call("graphics-pack_decoratives") as CheckBox
	check(pack_decor != null and pack_decor.button_pressed and packs_mp.decor_on, "Decoratives from model packs: a tick box, on")
	if pack_decor != null:
		pack_decor.button_pressed = false
		check(not packs_mp.decor_on and Settings.get_value("graphics", "pack_decoratives") == false, "off: packs' decoratives left out (model_packs.gd decor_on)")
		pack_decor.button_pressed = true
		check(packs_mp.decor_on, "and back on")
	var decor_models_box := find.call("graphics-decor_models") as CheckBox
	# (Off by default since the placeholder 3D decoratives were removed, 2a52be70: a pack's own still work;
	# the box shows the setting as saved.)
	var dm_was := decor_models_box != null and decor_models_box.button_pressed
	check(decor_models_box != null and dm_was == bool(Settings.get_value("graphics", "decor_models"))
		and Settings.DEFAULTS["graphics"]["decor_models"] == false,
		"3D decorative models: a tick box showing the setting, off by default (%s)" % dm_was)
	if decor_models_box != null:
		decor_models_box.button_pressed = not dm_was
		check(packs_mp.decor_models_on == (not dm_was) and Settings.get_value("graphics", "decor_models") == (not dm_was),
			"switched: packs' 3D decorative models %s" % ("used" if not dm_was else "left out"))
		decor_models_box.button_pressed = dm_was
		check(packs_mp.decor_models_on == dm_was, "and back")

	w.open_tab("Sound")
	await get_tree().process_frame
	(find.call("sound-walking") as HSlider).value = 0.5
	var bus := AudioServer.get_bus_index("Walking")
	check(bus >= 0 and absf(AudioServer.get_bus_volume_db(bus) - linear_to_db(0.5)) < 0.01 and AudioServer.get_bus_send(bus) == "Effects",
		"the walking slider sets its bus, part of the game effects")
	(find.call("sound-walking_on") as CheckBox).button_pressed = false
	check(AudioServer.is_bus_mute(bus) and Settings.get_value("sound", "walking_on") == false, "its box mutes it")
	(find.call("sound-walking_on") as CheckBox).button_pressed = true
	check(not AudioServer.is_bus_mute(bus), "and unmutes it")
	for key: String in ["alerts", "wind"]:
		var sl := find.call("sound-" + key) as HSlider
		var kb := AudioServer.get_bus_index(key.capitalize())
		check(sl != null and kb >= 0, "Sound tab: a %s slider with its own bus (Factorio's Alerts and Wind volumes)" % key)
		if sl != null and kb >= 0:
			sl.value = 0.25
			check(absf(AudioServer.get_bus_volume_db(kb) - linear_to_db(0.25)) < 0.01 and Settings.get_value("sound", key) == 0.25,
				"the %s slider sets its bus and is saved" % key)
			sl.value = 1.0
	var pack_sounds := find.call("sound-pack_sounds") as CheckBox
	check(pack_sounds != null and pack_sounds.button_pressed and packs_mp.sounds_on, "Sounds from model packs: a tick box, on")
	if pack_sounds != null:
		pack_sounds.button_pressed = false
		check(not packs_mp.sounds_on and Settings.get_value("sound", "pack_sounds") == false, "off: packs' sounds left out (model_packs.gd sounds_on)")
		pack_sounds.button_pressed = true
		check(packs_mp.sounds_on, "and back on")

	w.open_tab("Interface")
	await get_tree().process_frame
	var delay := find.call("interface-tooltip_delay") as HSlider
	delay.value = 1.25
	delay.drag_ended.emit(true)
	check(is_equal_approx(float(ProjectSettings.get_setting("gui/timers/tooltip_delay_sec")), 1.25), "tooltip delay goes to Godot's tooltips")
	(find.call("map-show_robots") as CheckBox).button_pressed = false
	check(UiSettings.shared().get_value("map/show_robots") == false, "the map view switches are in Interface too")
	(find.call("map-show_robots") as CheckBox).button_pressed = true
	# The minimap's sliders save on release (they called a save() ui_settings.gd doesn't have).
	var mm_size := find.call("map-minimap_size") as HSlider
	var mm_was := mm_size.value
	mm_size.value = 320.0
	mm_size.drag_ended.emit(true)
	var mm_cfg := ConfigFile.new()
	mm_cfg.load(Settings.path)
	check(is_equal_approx(float(mm_cfg.get_value("map", "minimap_size", 0.0)), 320.0), "the minimap size slider is saved when let go")
	mm_size.value = mm_was
	mm_size.drag_ended.emit(true)

	# Camera > Add-ons' camera motion (bob and shake make some players ill): 100% by default, a
	# change scales the add-ons' summed modifier on the rig at once.
	var cm_holder := Node3D.new()
	add_child(cm_holder)
	var cm_rig := CameraRig.new()
	cm_holder.add_child(cm_rig)
	var cm_stand_gs := GDScript.new()
	cm_stand_gs.source_code = "extends Node\nvar rig\n"
	cm_stand_gs.reload()
	var cm_stand: Node = cm_stand_gs.new()
	cm_stand.rig = cm_rig
	cm_holder.add_child(cm_stand)
	var cm_host := AddonHostScript.new()
	cm_host.autoload = false
	cm_host.main = cm_stand
	cm_holder.add_child(cm_host)
	cm_host._game_on = true
	cm_host.camera_modifier("menus-test", Vector3(1, 0, 0), Vector3(0, 0.2, 0), 10.0)
	var cm_full := [cm_rig._mod_offset, cm_rig._mod_turn, cm_rig._mod_fov]
	w.open_tab("Camera")
	await get_tree().process_frame
	var motion := find.call("camera-addon_motion") as HSlider
	var motion_default := motion != null and is_equal_approx(motion.value, 100.0) and int(Settings.get_value("camera", "addon_motion")) == 100
	if motion != null:
		motion.value = 50.0
	var cm_half := [cm_rig._mod_offset, cm_rig._mod_turn, cm_rig._mod_fov]
	if motion != null:
		motion.value = 0.0
		motion.drag_ended.emit(true)
	var cm_none := [cm_rig._mod_offset, cm_rig._mod_on]
	var cm_cfg := ConfigFile.new()
	cm_cfg.load(Settings.path)
	var cm_saved := int(cm_cfg.get_value("camera", "addon_motion", -1))
	if motion != null:
		motion.value = 100.0
		motion.drag_ended.emit(true)
	var cm_back: Vector3 = cm_rig._mod_offset
	check(motion_default and cm_full == [Vector3(1, 0, 0), Vector3(0, 0.2, 0), 10.0], "Camera has Add-ons' camera motion at 100%%, the modifier drawn whole: %s" % [cm_full])
	check((cm_half[0] as Vector3).is_equal_approx(Vector3(0.5, 0, 0)) and (cm_half[1] as Vector3).is_equal_approx(Vector3(0, 0.1, 0)) and is_equal_approx(float(cm_half[2]), 5.0),
		"add-ons' camera motion at 50%% halves the rig's modifier at once: %s" % [cm_half])
	check(cm_none == [Vector3.ZERO, false] and cm_saved == 0 and cm_back == Vector3(1, 0, 0),
		"at 0%% no modifier is drawn, saved when let go; 100%% gives it back: %s %s %s" % [cm_none, cm_saved, cm_back])
	cm_host.camera_modifier("menus-test", Vector3.ZERO, Vector3.ZERO, 0.0)
	cm_holder.queue_free()

	w.open_tab("Other")
	await get_tree().process_frame
	var autosave := find.call("factorio-autosave_interval") as OptionButton
	for i in autosave.item_count:
		if autosave.get_item_metadata(i) == 5:
			autosave.select(i)
			autosave.item_selected.emit(i)
	var launcher := ServerLauncher.new()
	launcher._data = data
	var server_settings = JSON.parse_string(FileAccess.get_file_as_string(launcher._server_settings({"name": "Test host", "port": 34999, "lan": true, "max_players": 4})))
	check(server_settings is Dictionary and int(server_settings["autosave_interval"]) == 5 and server_settings["name"] == "Test host"
		and server_settings["visibility"]["lan"] == true and int(server_settings["max_players"]) == 4, "autosave and host settings reach the server's settings file")
	launcher.free()
	# Hunt: hosting on a port inside the range the bridge's ports come from gave two of them the same port.
	for host_port in [34200, 34198, 34199, 34201, 34197]:
		var picked: Array = ServerLauncher.pick_ports(34200, host_port)
		var distinct := {}
		for q in [picked[0], picked[1], picked[3]]:
			distinct[q] = true
		check(picked[1] == host_port and picked[0] > 0 and picked[2] > 0 and distinct.size() == 3,
			"hosting on %d: the bridge, game and client UDP ports differ: %s" % [host_port, picked])
	var plain: Array = ServerLauncher.pick_ports(34200)
	check(plain[0] >= 34200 and plain[1] > plain[0] and plain[2] > plain[1] and plain[3] > plain[2], "without hosting the ports follow each other from the base: %s" % [plain])
	# Hunt: an interval Factorio's own settings gave (3 min) showed as "Never" while the server used it.
	Settings.set_value("factorio", "autosave_interval", 3)
	w.open_tab("Graphics")
	w.open_tab("Other")
	await get_tree().process_frame
	autosave = find.call("factorio-autosave_interval") as OptionButton
	check(autosave.get_item_text(autosave.selected) == "3 min", "an autosave interval that isn't in the list is shown, not \"Never\": %s" % autosave.get_item_text(autosave.selected))
	Settings.set_value("factorio", "autosave_interval", 5)

	w.open_tab("Mod settings")
	await get_tree().process_frame
	check(w.current_tab() == "Mod settings" and _texts(w).any(func(s: String) -> bool: return s.contains("type them in the server's console")),
		"mod settings explain where to change them without a launched server")

	# Hunt: the Mod settings page listed 10 of the bridge's 14 runtime-global settings with a wrong default
	# for bytes-per-tick, and a text setting only applied on Enter. Against a fake RCON:
	var fake := GDScript.new()
	fake.source_code = "extends RefCounted\nvar sent: Array = []\nfunc is_open() -> bool:\n\treturn true\nfunc run(_t, cmd: String) -> String:\n\tsent.append(cmd)\n\tif cmd == \"/f3d-setting\":\n\t\treturn \"{}\"\n\treturn \"\"\n"
	fake.reload()
	var rc = fake.new()
	var ms: Node = SettingsWindow.new()
	ms.rcon = rc
	ms.start_tab = "Mod settings"
	add_child(ms)
	for _i in 4:
		await get_tree().process_frame
	var lua_names := ["f3d-surface", "f3d-chunks-per-tick", "f3d-bytes-per-tick", "f3d-max-focus-radius", "f3d-mover-interval",
		"f3d-mover-rescan", "f3d-detail-radius", "f3d-detail-interval", "f3d-spread-jobs", "f3d-binary-messages", "f3d-starter-kit",
		"f3d-character-corpses", "f3d-player", "f3d-act-as-player", "f3d-enforce-permissions", "f3d-chat-as-player"]
	var absent: Array = lua_names.filter(func(n: String) -> bool: return ms.find_child("mod-" + n, true, false) == null)
	check(absent.is_empty(), "every runtime-global setting of the bridge is on the Mod settings page; missing: %s" % [absent])
	var bytes := ms.find_child("mod-f3d-bytes-per-tick", true, false) as SpinBox
	check(bytes != null and int(bytes.value) == 131072, "bytes per tick shows settings.lua's default 131072 when the server sends no value")
	var player := ms.find_child("mod-f3d-player", true, false) as LineEdit
	if player != null:
		player.text = "Alice"
		player.focus_exited.emit()
		player.focus_exited.emit()
		await get_tree().process_frame
		var sets: Array = rc.sent.filter(func(c: String) -> bool: return c.begins_with("/f3d-setting f3d-player"))
		check(sets == ["/f3d-setting f3d-player \"Alice\""], "a text setting applies when the box loses focus, once: %s" % [sets])
		check(not rc.sent.any(func(c: String) -> bool: return c.begins_with("/sc") or c.begins_with("/c")), "without a Lua command, which would end the save's achievements: %s" % [rc.sent])
	ms.queue_free()
	# A bridge from before 0.3.4 has no /f3d-setting: read with Lua. A save's first Lua command isn't run and answers nothing: the
	# page asks before it reads again.
	var holding := GDScript.new()
	holding.source_code = "extends RefCounted\nvar last_ok := true\nvar error := \"RCON timed out\"\nvar sent := 0\nfunc is_open() -> bool:\n\treturn true\nfunc run(_t, cmd: String) -> String:\n\tif cmd.begins_with(\"/f3d-setting\"):\n\t\treturn \"Unknown command: f3d-setting\"\n\tif cmd.contains(\"settings.global[\\\"\"):\n\t\treturn \"Cannot execute command.\"\n\tsent += 1\n\treturn \"{}\" if sent > 1 else \"\"\n"
	holding.reload()
	var was_layout: int = SettingsWindow.old_settings_layout_override
	for layout in 2:
		SettingsWindow.old_settings_layout_override = layout
		var held: Node = SettingsWindow.new()
		held.rcon = holding.new()
		held.start_tab = "Mod settings"
		add_child(held)
		for _i in 4:
			await get_tree().process_frame
		var read := held.find_child("ReadModSettings", true, false) as Button
		check(read != null and held.rcon.sent == 1 and held.find_child("mod-f3d-surface", true, false) == null
			and _texts(held).any(func(s: String) -> bool: return s.contains("achievements")),
			"mod settings, layout %d: a read Factorio held back asks before it runs Lua in the save" % layout)
		if read != null:
			read.pressed.emit()
			for _i in 4:
				await get_tree().process_frame
		check(held.rcon.sent == 2 and held.find_child("mod-f3d-surface", true, false) != null and held.find_child("ReadModSettings", true, false) == null,
			"mod settings, layout %d: the button reads them" % layout)
		var chunks := held.find_child("mod-f3d-chunks-per-tick", true, false) as SpinBox
		if chunks != null:
			chunks.value += 1
			await get_tree().process_frame
		check(_texts(held).any(func(s: String) -> bool: return s.contains("Cannot execute command.")), "mod settings, layout %d: a change the server refuses is said" % layout)
		held.rcon = holding.new()
		held.rcon.last_ok = false
		held.refresh_current_tab()
		for _i in 4:
			await get_tree().process_frame
		check(held.find_child("ReadModSettings", true, false) == null and _texts(held).any(func(s: String) -> bool: return s.contains("RCON timed out")),
			"mod settings, layout %d: a server that didn't answer is said, not asked about" % layout)
		held.queue_free()
	SettingsWindow.old_settings_layout_override = was_layout
	await _mod_setting_answers()
	await _other_mod_settings()

	# Factorio's way in the game: one page at a time from the Settings list, titled "<Page> settings"
	var page: Node = SettingsWindow.new()
	page.page_mode = true
	page.start_tab = "Sound"
	add_child(page)
	await get_tree().process_frame
	var page_labels: Array = page.find_children("*", "Label", true, false).map(func(l: Label) -> String: return l.text)
	check(page.current_tab() == "Sound" and page_labels.has("Sound settings") and not page.find_child("TabGraphics", true, false).is_visible_in_tree(),
		"a settings page alone: its title, no tab row")
	var confirmed := [false]
	page.confirmed.connect(func() -> void: confirmed[0] = true)
	(page.find_child("Confirm", true, false) as Button).pressed.emit()
	check(confirmed[0], "Confirm closes the settings")
	page.queue_free()

	PlayerInput.define_actions()
	Settings.apply_bindings()
	# Issue #14: the keys changed in Factorio's own controls (config.ini's [controls], the rest
	# written as comments) are the defaults; a key Zenith can't take (a mouse button) leaves its own.
	var fk = load("res://scripts/player/factorio_keys.gd")
	var ini := char(10).join(["[path]", "read-data=__PATH__executable__/../../data", "[controls]", "; toggle-driving=RETURN",
		"toggle-driving=TAB", "next-weapon=", "next-weapon-alternative=CONTROL + SHIFT + N", "pipette=mouse-button-3",
		"open-factoriopedia-alternative=KP_PLUS", "made-up-control=K", "[other]", "rotate=Y"])
	var theirs: Dictionary = fk.keys_from(ini)
	check(theirs == {"enter_vehicle": [KEY_TAB, -1], "next_gun": [0, KEY_N | KEY_MASK_CTRL | KEY_MASK_SHIFT],
		"toggle_factoriopedia": [-1, KEY_KP_ADD]}, "#14: config.ini's [controls] is read as Zenith's actions: %s" % [theirs])
	check(fk.key_code("ALT + B") == (KEY_B | KEY_MASK_ALT) and fk.key_code("RETURN") == KEY_ENTER and fk.key_code("F5") == KEY_F5
		and fk.key_code("KP_ENTER") == KEY_KP_ENTER and fk.key_code("GRAVE") == KEY_QUOTELEFT and fk.key_code("mouse-wheel-up") == -1
		and fk.key_code("") == 0, "#14: Factorio's key sequences become Godot keys")
	Settings.apply_factorio_keys(theirs)
	var tab := InputEventKey.new()
	tab.physical_keycode = KEY_TAB
	tab.pressed = true
	var enter := InputEventKey.new()
	enter.physical_keycode = KEY_ENTER
	enter.pressed = true
	check(Controls.pressed(tab, "enter_vehicle") and not Controls.pressed(enter, "enter_vehicle") and not Controls.pressed(tab, "next_gun")
		and Settings.keys_for("enter_vehicle") == [KEY_TAB, KEY_KP_ENTER] and Settings.keys_for("pipette") == [KEY_Q, 0],
		"#14: with TAB for Enter/leave vehicle in Factorio, TAB gets in and out and Enter doesn't: %s" % [Settings.keys_for("enter_vehicle")])
	Settings.bind_slot("enter_vehicle", 0, KEY_G)
	check(Settings.keys_for("enter_vehicle")[0] == KEY_G, "#14: a key changed in Zenith's Settings still wins over Factorio's")
	Settings.bind("enter_vehicle", [])
	check(Settings.keys_for("enter_vehicle")[0] == KEY_TAB, "#14: and Default puts Factorio's back")
	Settings.apply_factorio_keys({})
	check(Settings.keys_for("enter_vehicle") == [KEY_ENTER, KEY_KP_ENTER] and Settings.keys_for("next_gun")[0] == KEY_C
		and Settings.keys_for("toggle_map") == [KEY_TAB, KEY_M] and Settings.keys_for("shoot_cursor")[0] == (KEY_SPACE | KEY_MASK_SHIFT),
		"#14: with the setting off, Zenith's own defaults are back (#26: 2.0's Map Tab or M, Next weapon C, Shoot selected Shift+Space)")
	# Factorio's own settings (config.ini's set lines, factorio_settings.gd) are the defaults too:
	# in config version 12's form, a comment and a [controls] line with a setting's name left alone.
	var fs = load("res://scripts/menu/factorio_settings.gd")
	var settings_ini := char(10).join(["; version=12", "[path]", "read-data=x", "[general]", "locale=de", "[other]", "autosave-interval=0",
		"[interface]", "ui-scale-mode=custom", "custom-ui-scale=1.3", "; smart-belt-building=false", "show-minimap=false",
		"[controls]", "show-minimap=true", "[sound]", "master-volume=0.300000", "music-volume=0.000000", "; game-effects-volume=0.9",
		"walking-sound-volume=loud", "[graphics]", "show-clouds=false", "show-smoke=false", "full-screen=true",
		"color-filter=deuteranopia", "brightness=0.2"])
	var got: Dictionary = fs.values_from(settings_ini)
	check(got == {"general": {"locale": "de"}, "factorio": {"autosave_interval": 0}, "interface": {"ui_scale": "1.25"},
		"map": {"minimap": false}, "sound": {"master": 0.3, "music": 0.0},
		"graphics": {"clouds": false, "effects": false, "window_mode": "fullscreen", "color_filter": "deuteranopia"}},
		"Factorio's settings: config.ini's set lines become Zenith's, comments and unknown values left out: %s" % [got])
	var older: Dictionary = fs.values_from(char(10).join(["; version=9", "[interface]", "automatic-ui-scale=true", "ui-scale=1.5",
		"[general]", "locale=auto", "[graphics]", "full-screen=false", "color-filter="]))
	check(older == {"interface": {"ui_scale": "auto"}, "graphics": {"window_mode": "windowed", "color_filter": "none"}},
		"Factorio's settings: an older config.ini's UI scale, and an automatic language left to Zenith: %s" % [older])
	Settings.factorio_values = {"sound": {"master": 0.3}, "map": {"minimap": false}}
	var theirs_now: bool = is_equal_approx(float(Settings.get_value("sound", "master")), 0.3) and Settings.factorio_default("map", "minimap") == false
	Settings.set_value("sound", "master", 0.6)
	var own_wins := is_equal_approx(float(Settings.get_value("sound", "master")), 0.6)
	Settings.reset_value("sound", "master")
	var back := is_equal_approx(float(Settings.get_value("sound", "master")), 0.3)
	Settings.reload_factorio_settings()  # the test's own settings file: the machine's Factorio isn't read
	var off: bool = Settings.factorio_values.is_empty() and is_equal_approx(float(Settings.get_value("sound", "master")), float(Settings.DEFAULTS["sound"]["master"]))
	check(theirs_now and own_wins and back and off,
		"Factorio's settings are the defaults: Zenith's own change wins, Default puts Factorio's back, a test's settings file reads none (%s %s %s %s)" % [theirs_now, own_wins, back, off])
	w.open_tab("Factorio")
	await get_tree().process_frame
	check(find.call("factorio-use_factorio_settings") != null and _texts(w).has("Use the settings set in Factorio"),
		"Settings → Factorio install has the switch for Factorio's settings")
	var root := "user://fake-factorio"
	DirAccess.make_dir_recursive_absolute(root + "/bin/x64")
	var cfg_file := FileAccess.open(root + "/config-path.cfg", FileAccess.WRITE)
	cfg_file.store_string(char(10).join(["config-path=__PATH__executable__/../../config", "use-system-read-write-data-directories=false"]))
	cfg_file.close()
	var places: Array = fk.candidates(ProjectSettings.globalize_path(root + "/bin/x64/factorio.exe"))
	check(not places.is_empty() and str(places[0]).ends_with("fake-factorio/config/config.ini"),
		"#14: a zip install's config.ini is in its own config folder: %s" % [places])
	w.open_tab("Controls")
	await get_tree().process_frame
	check(find.call("controls-rotate-1") != null and _texts(w).has("Basic interaction") and _texts(w).has("Movement"), "controls are grouped like Factorio's")
	check(find.call("factorio-use_factorio_keys") != null and _texts(w).has("Use the keys set in Factorio"),
		"#14: Settings → Controls has the switch for Factorio's keys")
	# The game's mods' hotkeys: a greyed row each, its note saying where it works.
	const ModShortcuts := preload("res://scripts/ui/factorio/mod_shortcuts.gd")
	ModShortcuts.handle({"t": "mshort", "part": 1, "parts": 1, "s": {}, "hk": [["m-key", "CONTROL + G", "", ["", "Show the overlay"]]]})
	w.open_tab("Controls")
	await get_tree().process_frame
	var mod_key: Array = w.find_children("*", "Label", true, false).filter(func(l: Label) -> bool: return l.text == "Default: Control + G")
	check(_texts(w).has("Show the overlay") and mod_key.size() == 1 and mod_key[0].get_theme_color("font_color") == Kit.DISABLED_TEXT
		and mod_key[0].tooltip_text.contains("Works in Factorio only"), "Settings → Controls lists a mod's hotkey, greyed, with the note")
	ModShortcuts.clear()
	w.open_tab("Controls")
	await get_tree().process_frame
	# Issue #26: the switch back to Zenith 0.2.2's keys, saved (Factorio's keys are off here: this test reads no
	# config.ini of the machine's; factorio_keys_test.gd has the rest, the copy's message in both modes too).
	var old_box := find.call("factorio-" + Controls.OLD_KEYS_SETTING) as CheckBox
	check(old_box != null and _texts(w).has("Zenith 0.2.2's keys") and not old_box.button_pressed and not old_box.disabled,
		"#26: Settings → Controls has the switch for Zenith 0.2.2's keys, off")
	if old_box != null:
		old_box.button_pressed = true
		var on_keys := [bool(Settings.get_value("factorio", Controls.OLD_KEYS_SETTING)), Settings.keys_for("next_gun")[0] == KEY_TAB,
			Settings.keys_for("toggle_map")[0] == KEY_M]
		Settings.set_value("factorio", Controls.OLD_KEYS_SETTING, false)
		check(on_keys == [true, true, true] and Settings.keys_for("next_gun")[0] == KEY_C and Settings.keys_for("toggle_map")[0] == KEY_TAB,
			"#26: ticked, it saves and gives 0.2.2's Tab for Next weapon and M for Map; unticked, 2.1's C and Tab (%s)" % [on_keys])
		await get_tree().process_frame
		w.open_tab("Controls")
		await get_tree().process_frame
	(find.call("controls-rotate-1") as Button).pressed.emit()
	var ev := InputEventKey.new()
	ev.physical_keycode = KEY_H
	ev.keycode = KEY_H
	ev.shift_pressed = true
	ev.pressed = true
	get_viewport().push_input(ev)
	await get_tree().process_frame
	check(Settings.keys_for("rotate") == [KEY_R, KEY_H | KEY_MASK_SHIFT], "a key with Shift becomes the alternative binding")
	var shift_h := false
	for e in InputMap.action_get_events("rotate"):
		if e is InputEventKey and (e as InputEventKey).physical_keycode == KEY_H and (e as InputEventKey).shift_pressed:
			shift_h = true
	check(shift_h, "and is in the input map with its modifier")
	var plain_h := InputEventKey.new()
	plain_h.physical_keycode = KEY_H
	plain_h.pressed = true
	var with_shift := plain_h.duplicate()
	with_shift.shift_pressed = true
	check(not plain_h.is_action_pressed("rotate") and with_shift.is_action_pressed("rotate"), "Shift + H fires it, H alone doesn't")
	Settings.bind_slot("pick_up", 1, KEY_R)
	check(Settings.conflicts("pick_up", KEY_R).has("rotate"), "a key used twice is a conflict")
	check(Settings.conflicts("pipette", KEY_Q).is_empty() and Settings.conflicts("clear_cursor", KEY_Q).is_empty()
		and Settings.conflicts("give_red_wire", KEY_R | KEY_MASK_ALT).is_empty() and Settings.conflicts("toggle_rail_layer", KEY_R | KEY_MASK_ALT).is_empty(),
		"Q (clear cursor, pipette) and Alt+R (red wire, rail layer) share their key by design: no clash out of the box")
	w.open_tab("Controls")
	await get_tree().process_frame
	check((find.call("controls-pick_up-1") as Button).tooltip_text.contains("Rotate"), "and the binding says what else uses it")
	(find.call("ResetControls") as Button).pressed.emit()
	# A page's "Reset to defaults" puts its settings back, the other pages' stay.
	Settings.set_value("interface", "show_total_raw", not bool(Settings.DEFAULTS["interface"]["show_total_raw"]))
	Settings.set_value("camera", "invert_y", true)
	w.open_tab("Interface")
	await get_tree().process_frame
	check(find.call("ResetPage") != null, "Interface settings has Reset to defaults")
	if find.call("ResetPage") != null:
		(find.call("ResetPage") as Button).pressed.emit()
		await get_tree().process_frame
	check(not Settings.has_value("interface", "show_total_raw") and Settings.has_value("camera", "invert_y"),
		"reset puts this page's settings back and leaves the Camera's")
	Settings.reset_value("camera", "invert_y")
	w.open_tab("Controls")
	await get_tree().process_frame
	check(find.call("ResetPage") == null, "Controls keeps only its keys' own reset")
	check(Settings.keys_for("rotate") == Settings.default_keys("rotate") and not Settings.has_value("controls", "rotate"), "reset puts the defaults back")
	# Issue #26: Copy keys from Factorio, against a fixture config.ini (factorio_keys_test.gd has the rest).
	var ini_file := ProjectSettings.globalize_path("user://copy-keys/config.ini")
	DirAccess.make_dir_recursive_absolute(ini_file.get_base_dir())
	var ini_out := FileAccess.open(ini_file, FileAccess.WRITE)
	ini_out.store_string(char(10).join(["; version=13", "[controls]", "; toggle-driving=RETURN", "toggle-driving=TAB",
		"pipette=mouse-button-3", "zoom-out=J", "[sound]"]))
	ini_out.close()
	fk.test_config = ini_file
	Settings.bind_slot("enter_vehicle", 0, KEY_G)
	check(find.call("CopyFactorioKeys") != null, "#26: Settings → Controls has Copy keys from Factorio")
	(find.call("CopyFactorioKeys") as Button).pressed.emit()
	await get_tree().process_frame
	var said := ""
	for t in _texts(w):
		if str(t).contains("Read from:"):
			said = str(t)
	check(Settings.keys_for("enter_vehicle")[0] == KEY_TAB and said.contains("Enter/leave vehicle: Tab") and said.contains("Pipette tool: Middle-click (a mouse button")
		and said.contains("Zoom out: J") and said.contains(ini_file) and w.find_child("Message", true, false) != null,
		"#26: the copy takes Factorio's TAB over Zenith's saved G and says what it copied, skipped and read: %s" % said)
	# A config.ini with nothing changed in Factorio: its "; " default lines are the keys, and the copy says so.
	(w.find_child("Message", true, false) as Node).free()
	ini_out = FileAccess.open(ini_file, FileAccess.WRITE)
	ini_out.store_string(char(10).join(["; version=13", "[controls]", "; toggle-driving=RETURN", "; toggle-driving-alternative=G",
		"; toggle-rail-layer=G", "; shoot-selected=SHIFT + SPACE", "; shoot-enemy=SPACE", "; redo-alternative=CONTROL + SHIFT + Z", "[sound]"]))
	ini_out.close()
	Settings.bind_slot("shoot_cursor", 0, KEY_K)
	(find.call("CopyFactorioKeys") as Button).pressed.emit()
	await get_tree().process_frame
	said = ""
	for t in _texts(w):
		if str(t).contains("Read from:"):
			said = str(t)
	check(Settings.keys_for("enter_vehicle") == [KEY_ENTER, KEY_G] and Settings.keys_for("toggle_rail_layer")[0] == KEY_G
		and Settings.keys_for("shoot_cursor")[0] == (KEY_SPACE | KEY_MASK_SHIFT) and Settings.keys_for("redo")[1] == (KEY_Z | KEY_MASK_CTRL | KEY_MASK_SHIFT)
		and said.contains("None of Factorio's controls were changed there. Its defaults are used here.")
		and said.contains("Factorio's defaults taken for the rest: 6.") and said.contains("put back to Factorio's: 1."),
		"#26: Factorio's default lines are copied too (Zenith's saved K for Shoot selected gives way to Shift+Space): %s" % said)
	check(Settings.conflicts("enter_vehicle", KEY_G).is_empty() and Settings.conflicts("toggle_rail_layer", KEY_G).is_empty()
		and (find.call("controls-enter_vehicle-1") as Button).tooltip_text.find("Also bound to") == -1,
		"#26: G for getting in and the rail layer, as 2.1 has them, isn't shown as a clash")
	var shift_space := Controls.key_event(KEY_SPACE | KEY_MASK_SHIFT)
	shift_space.pressed = true
	check(Controls.pressed(shift_space, "shoot_cursor") and not Controls.pressed(shift_space, "shoot_enemies"),
		"#26: Shift+Space shoots at the cursor, not at enemies")
	fk.test_config = ""
	Settings.set_value("factorio", "use_factorio_keys", false)
	Settings.reload_factorio_keys()
	w.queue_free()

	# The map generator. It starts from the last settings played (Settings [new_game]), which a
	# later step of this test stores in the test's settings file: clear them, or every other run
	# starts from that run's changes.
	Settings.set_value("new_game", "settings", null)
	Settings.set_value("new_game", "seed", null)
	var gen: Node = MapGeneratorWindow.new()
	add_child(gen)
	await get_tree().process_frame
	check(gen.settings["gen"]["autoplace_controls"].has("iron-ore") and gen.settings["gen"]["autoplace_controls"].has("tungsten_ore"), "the map generator has every resource, Space Age's too")
	var rich := gen.find_child("gen-autoplace_controls-iron-ore-richness", true, false) as HSlider
	rich.value = 8
	check(is_equal_approx(float(gen.settings["gen"]["autoplace_controls"]["iron-ore"]["richness"]), 2.0) and MapGen.changed_count(gen.settings) == 1, "a resource slider changes its richness")
	var preset := gen.find_child("Preset", true, false) as OptionButton
	for i in preset.item_count:
		if preset.get_item_metadata(i) == "rich-resources":
			preset.select(i)
			preset.item_selected.emit(i)
	check(gen.settings["preset"] == "rich-resources" and MapGen.changed_count(gen.settings) == 0, "a preset sets its values")
	gen.open_tab("Terrain")
	await get_tree().process_frame
	(gen.find_child("gen-autoplace_controls-water-frequency", true, false) as HSlider).value = 8
	check(is_equal_approx(float(gen.settings["gen"]["autoplace_controls"]["water"]["frequency"]), 0.5), "water scale 200% is frequency 0.5")
	check(gen.find_child("gen-autoplace_controls-starting_area_moisture-size", true, false) != null
		and gen.settings["gen"]["autoplace_controls"].has("starting_area_moisture"), "Terrain has base's Starting area moisture control")
	gen.open_tab("Enemy")
	await get_tree().process_frame
	(gen.find_child("gen-peaceful_mode", true, false) as CheckBox).button_pressed = true
	(gen.find_child("map-enemy_expansion-max_expansion_cooldown", true, false) as SpinBox).value = 30
	check(gen.settings["gen"]["peaceful_mode"] == true and int(gen.settings["map"]["enemy_expansion"]["max_expansion_cooldown"]) == 30 * 3600, "peaceful mode and expansion cooldown in minutes")
	var played := []
	gen.play.connect(func(n: String, st: Dictionary, sd: String, _ex: String) -> void: played.append([n, st, sd]))
	(gen.find_child("Seed", true, false) as LineEdit).text = "123"
	(gen.find_child("Seed", true, false) as LineEdit).text_changed.emit("123")
	(gen.find_child("Play", true, false) as Button).pressed.emit()
	check(played.size() == 1 and played[0][2] == "123" and played[0][1]["gen"]["peaceful_mode"] == true, "Play hands the settings and seed on")
	check(Settings.has_value("new_game", "settings") and str(Settings.get_value("new_game", "seed")) == "123", "and they are remembered for next time")
	gen.queue_free()
	var again: Node = MapGeneratorWindow.new()
	add_child(again)
	await get_tree().process_frame
	check(again.settings["gen"]["peaceful_mode"] == true and again.seed_text == "123", "the next new game starts from them")
	again.queue_free()

	# Hunt: the technology price box showed 1.001 (a SpinBox rounds to its step from its minimum) and typing 4 stored 4.001;
	# the seed box took any text, which --map-gen-seed ignored; the wheel changed a slider without saving or applying it.
	Settings.set_value("new_game", "settings", null)
	Settings.set_value("new_game", "seed", null)
	var hunt: Node = MapGeneratorWindow.new()
	add_child(hunt)
	await get_tree().process_frame
	hunt.open_tab("Advanced")
	await get_tree().process_frame
	var tech := hunt.find_child("map-difficulty_settings-technology_price_multiplier", true, false) as SpinBox
	# Its 1 is Factorio's map-settings.example.json's: without an install (CI's runners) there is no default to show.
	if MapGen.get_value(MapGen.defaults(), "map/difficulty_settings/technology_price_multiplier") != null:
		check(tech != null and is_equal_approx(tech.value, 1.0), "the technology price box shows 1, not 1.001: %s" % [tech.value if tech != null else null])
	else:
		print("skip the technology price box shows 1: no Factorio install (its map-settings.example.json)")
	tech.value = 4
	check(is_equal_approx(tech.value, 4.0) and is_equal_approx(float(hunt.settings["map"]["difficulty_settings"]["technology_price_multiplier"]), 4.0),
		"and 4 stays 4: %s" % [tech.value])
	var hunt_seed := hunt.find_child("Seed", true, false) as LineEdit
	hunt_seed.text = "ab12c3"
	hunt_seed.text_changed.emit("ab12c3")
	check(hunt_seed.text == "123" and hunt.seed_text == "123", "the seed box keeps digits only: %s" % [hunt_seed.text])
	hunt.open_tab("Resources")
	await get_tree().process_frame
	var hunt_rich := hunt.find_child("gen-autoplace_controls-iron-ore-richness", true, false) as HSlider
	check(not hunt_rich.scrollable, "the wheel doesn't move a menu slider (it would change without saving)")
	hunt.open_tab("Advanced")
	await get_tree().process_frame
	var hunt_width := hunt.find_child("gen-width", true, false) as SpinBox
	hunt_width.get_line_edit().text = "256"
	var hunt_played := []
	hunt.play.connect(func(_n: String, st: Dictionary, _sd: String, _ex: String) -> void: hunt_played.append(int(st["gen"]["width"])))
	(hunt.find_child("Play", true, false) as Button).pressed.emit()
	check(hunt_played == [256], "a width typed and not confirmed still reaches the map: %s" % [hunt_played])
	hunt.queue_free()

	# The mods list keeps the player's choices (mod_choices.gd), with the DLC's dependencies.
	DirAccess.remove_absolute(ModChoices.path(data))
	var mods: Node = ModsWindow.new()
	add_child(mods)
	await get_tree().process_frame
	var names: Array = mods._mods.map(func(x: Dictionary) -> String: return x["name"])
	check(names.has("factorio-3d-bridge") and names.has("some-mod") and (mods.find_child("factorio-3d-bridge", true, false) as CheckBox).disabled, "the mods list shows the server's mods, the bridge always on")
	mods.set_enabled("some-mod", false)
	if names.has("space-age"):
		mods.set_enabled("quality", false)
		var states := ModChoices.states()
		check(states.get("quality") == false and states.get("space-age") == false and states.get("some-mod") == false, "turning Quality off turns Space Age off too")
		mods.set_enabled("space-age", true)
		states = ModChoices.states()
		check(states.get("quality") == true and states.get("elevated-rails") == true and states.get("space-age") == true, "and Space Age brings its DLC back")
		mods.set_enabled("space-age", false)
		check(not MapGen.controls_for(MapGen.enabled_mods()).any(func(c: Array) -> bool: return c[0] == "tungsten_ore"), "without Space Age the map generator leaves its planets out")
		mods.set_enabled("space-age", true)
	else:
		check(ModChoices.states().get("some-mod") == false, "a mod can be turned off")
	mods.queue_free()
	Settings.reset_value("factorio", "server_data")
	await _issue_folders_and_install()
	_two_saves_folders_up()
	_bug_report()
	_user_data_layout()
	await _addons_and_packs_out_of_settings()
	await _graphics_settings_layout()
	await _settings_tabs_layout()
	await _view_distance_limits()
	await _settings_search_tests()


## U7: every mod's settings on the Mod settings page, against a fake server that lists two mods' (two rows a page), takes a
## write only as a Lua command, and holds back the save's first one as Factorio does.
func _other_mod_settings() -> void:
	var OtherMods = SettingsWindow.OtherModSettings
	var fake := GDScript.new()
	fake.source_code = """extends RefCounted
var sent: Array = []
var last_ok := true
var error := ""
var held := true
var rows := [
	{"n": "aa-fast", "m": "aa-mod", "k": "map", "t": "bool", "d": true, "v": true},
	{"n": "aa-tag", "m": "aa-mod", "k": "map", "t": "string", "d": "x", "v": "x"},
	{"n": "f3d-player", "m": "factorio-3d-bridge", "k": "map", "t": "string", "d": "", "v": ""},
	{"n": "zz-count", "m": "zz-mod", "k": "map", "t": "int", "d": 5, "v": 5, "min": 1, "max": 9, "ln": ["", "How many"]},
	{"n": "zz-mode", "m": "zz-mod", "k": "map", "t": "string", "d": "slow", "v": "slow", "a": ["slow", "fast"]},
	{"n": "zz-mine", "m": "zz-mod", "k": "player", "t": "double", "d": 0.5, "v": 0.5},
	{"n": "zz-start", "m": "zz-mod", "k": "startup", "t": "bool", "d": false, "v": false},
]
var player := 3
func is_open() -> bool:
	return true
func lua() -> Array:
	return sent.filter(func(c: String) -> bool: return c.begins_with("/sc"))
func run(_t, cmd: String) -> String:
	sent.append(cmd)
	if cmd == "/f3d-setting":
		return "{}"
	if cmd.begins_with("/f3d-setting list "):
		var from := int(cmd.get_slice(" ", 2)) - 1
		return JSON.stringify({"n": rows.size(), "l": rows.slice(from, from + 2), "p": "Alice", "pi": player} if player > 0 else {"n": rows.size(), "l": rows.slice(from, from + 2)})
	if cmd.begins_with("/f3d-setting get "):
		for r in rows:
			if r["n"] == cmd.get_slice(" ", 2):
				return JSON.stringify(r)
	if cmd.begins_with("/sc"):
		if held:
			held = false
			return ""
		if cmd.contains("zz-mode"):
			return "Not that one"
		for r in rows:
			if cmd.contains(r["n"]):
				var from := cmd.find("json_to_table(") + 14
				r["v"] = JSON.parse_string(JSON.parse_string(cmd.substr(from, cmd.find(")[1]") - from)))[0]
				if r["n"] == "zz-count":
					r["v"] = mini(int(r["v"]), 8)
		return "__zran"
	return ""
"""
	fake.reload()
	var was_layout: int = SettingsWindow.old_settings_layout_override
	for layout in 2:
		SettingsWindow.old_settings_layout_override = layout
		OtherMods.new_game()
		var rc = fake.new()
		var w: Node = SettingsWindow.new()
		w.rcon = rc
		w.start_tab = "Mod settings"
		add_child(w)
		for _i in 6:
			await get_tree().process_frame
		var at := "other mods' settings, layout %d: " % layout
		var get_control := func(name: String) -> Control: return w.find_child("mod-" + name, true, false) as Control
		var fast := get_control.call("aa-fast") as CheckBox
		var count := get_control.call("zz-count") as SpinBox
		var mode := get_control.call("zz-mode") as OptionButton
		var mine := get_control.call("zz-mine") as LineEdit
		var start := get_control.call("zz-start") as CheckBox
		check(fast != null and count != null and int(count.max_value) == 9 and mode != null and mode.item_count == 2 and mine != null and start != null,
			at + "a checkbox, a number box, a dropdown and a text box from pages of two")
		if fast == null or count == null or mode == null or mine == null or start == null:
			w.queue_free()
			continue
		# Factorio's three tabs: Startup, Map, Per player, opened on Map.
		var tabs := w.find_child("ModTabs", true, false) as Control
		var order: Array = tabs.get_children().map(func(b: Node) -> String: return str(b.name)) if tabs != null else []
		check(order == ["ModTab_startup", "ModTab_map", "ModTab_player"] and fast.is_visible_in_tree() and not mine.is_visible_in_tree()
			and not start.is_visible_in_tree(), at + "three tabs, Map open: %s" % [order])
		if tabs != null:
			(tabs.get_node("ModTab_startup") as Button).pressed.emit()
			check(start.is_visible_in_tree() and not fast.is_visible_in_tree(), at + "the Startup tab shows only Startup")
			(tabs.get_node("ModTab_map") as Button).pressed.emit()
		check(start.disabled and not fast.disabled and _texts(w).any(func(s: String) -> bool: return s.contains("Change them in Factorio's main menu")),
			at + "Startup is only shown, with where to change it")
		check(_texts(w).has("How many") and w.find_children("mod-f3d-player*", "LineEdit", true, false).size() == 1, at + "the mod's own name; the bridge's map settings once")
		# The first change asks, and sends nothing before the yes.
		fast.button_pressed = false
		var warning := w.find_child("ModSettingWarning", true, false)
		check(warning != null and rc.lua().is_empty() and _texts(warning).any(func(s: String) -> bool: return s.contains("achievements off in this save for good")),
			at + "the first change warns, nothing is sent yet: %s" % [rc.lua()])
		var plain: Array = load("res://tests/menu_look.gd").call("missing", warning) if warning != null else ["no warning"]
		check(plain.is_empty(), at + "the warning has the menus' frame, buttons and text: %s" % [plain])
		(w.find_child("Cancel", true, false) as Button).pressed.emit()
		await get_tree().process_frame
		check(fast.button_pressed and rc.lua().is_empty() and w.find_child("ModSettingWarning", true, false) == null, at + "Cancel puts the control back and sends nothing")
		fast.button_pressed = false
		(w.find_child("ChangeAnyway", true, false) as Button).pressed.emit()
		await get_tree().process_frame
		check(rc.lua().size() == 2 and rc.lua()[0] == rc.lua()[1] and str(rc.lua()[0]).contains("settings.global[\"aa-fast\"]") and rc.rows[0]["v"] == false
			and not fast.button_pressed, at + "after the yes the held back command is sent again: %s" % [rc.lua()])
		# No second question; what the mod made of the value is shown.
		count.value = 9
		await get_tree().process_frame
		check(w.find_child("ModSettingWarning", true, false) == null and rc.lua().size() == 3 and int(count.value) == 8, at + "the next change goes at once, the value the mod corrected shows: %s" % count.value)
		var tag := get_control.call("aa-tag") as LineEdit
		tag.text = "a\"b\\c]] end"
		tag.text_submitted.emit(tag.text)
		tag.focus_exited.emit()
		await get_tree().process_frame
		check(rc.rows[1]["v"] == "a\"b\\c]] end" and rc.lua().size() == 4, at + "quotes, backslashes and brackets arrive as typed, once: %s" % rc.rows[1]["v"])
		mine.text = "0.25"
		mine.focus_exited.emit()
		await get_tree().process_frame
		check(str(rc.lua()[-1]).contains("settings.get_player_settings(3)[\"zz-mine\"]") and rc.rows[5]["v"] == 0.25, at + "a per-player one is the player's: %s" % rc.lua()[-1])
		mode.select(1)
		mode.item_selected.emit(1)
		await get_tree().process_frame
		check(mode.selected == 0 and _texts(w).has("Not that one"), at + "a refused change is said and the control goes back")
		# A whole number typed outside the limits; the arrows stop at them.
		var lua_before: int = rc.lua().size()
		count.get_line_edit().text = "500"
		count.get_line_edit().text_changed.emit("500")
		count.apply()
		await get_tree().process_frame
		check(rc.lua().size() == lua_before and int(count.value) == 8 and count.get_line_edit().text == "8" and _texts(w).has("500 isn't a number from 1 to 9."),
			at + "500 isn't made 9 and written: %s %s" % [count.value, rc.lua().slice(lua_before)])
		rc.rows[3]["v"] = 5
		count.value = 0  # (as an arrow would)
		await get_tree().process_frame
		check(rc.lua().size() == lua_before + 1 and int(rc.rows[3]["v"]) == 1 and int(count.value) == 1, at + "an arrow stops at the limit: %s" % count.value)
		# Lua held back again without a question just answered: another save. It asks again.
		rc.held = true
		var before: int = rc.lua().size()
		fast.button_pressed = true
		await get_tree().process_frame
		check(rc.lua().size() == before + 1 and w.find_child("ModSettingWarning", true, false) != null, at + "a save the yes wasn't for is asked about")
		w.queue_free()
		await get_tree().process_frame
		# A save without a player: one line.
		var lone = fake.new()
		lone.player = 0
		var w2: Node = SettingsWindow.new()
		w2.rcon = lone
		w2.start_tab = "Mod settings"
		add_child(w2)
		for _i in 6:
			await get_tree().process_frame
		check(w2.find_child("mod-zz-mine", true, false) == null and _texts(w2).any(func(s: String) -> bool: return s.contains("no player of this save")), at + "Per player without a player is one line")
		# Text still being typed when the page is left asks first; the page stays for the answer.
		var left := [0]
		w2.closed.connect(func() -> void: left[0] += 1)
		var typing := w2.find_child("mod-aa-tag", true, false) as LineEdit
		typing.grab_focus()
		typing.text = "half"
		w2._close()
		check(left[0] == 0 and w2.find_child("ModSettingWarning", true, false) != null, at + "Back with a changed text box asks before the page closes")
		w2._other_mods.answer(false)
		var number := w2.find_child("mod-zz-count", true, false) as SpinBox
		number.get_line_edit().grab_focus()
		number.get_line_edit().text = "70"
		number.get_line_edit().text_changed.emit("70")
		w2._close()
		check(left[0] == 0 and not w2._other_mods.prompt_open() and int(number.value) == 5 and _texts(w2).has("70 isn't a number from 1 to 9."),
			at + "a number outside the limits keeps the page open and is said: %s" % number.value)
		await get_tree().process_frame
		number.get_line_edit().grab_focus()
		number.get_line_edit().text = "7"
		w2._close()
		check(left[0] == 0 and w2._other_mods.prompt_open(), at + "so does a changed number box")
		await get_tree().process_frame
		w2._other_mods.answer(false)
		await get_tree().process_frame
		w2._close()
		check(left[0] == 1 and typing.text == "x" and lone.lua().is_empty(), at + "after Cancel Back closes, nothing was sent")
		w2.queue_free()
		# The page is closed while a change is under way: a refusal is said in the game.
		var late := GDScript.new()
		late.source_code = """extends RefCounted
var of
var last_ok := true
var error := ""
func run(t, cmd: String) -> String:
	await t.process_frame
	return of.run(t, cmd)
"""
		late.reload()
		for held_back: bool in [false, true]:
			var told: Array = []
			var w5: Node = SettingsWindow.new()
			w5.rcon = fake.new()
			w5.tell = func(text: String) -> void: told.append(text)
			w5.start_tab = "Mod settings"
			add_child(w5)
			for _i in 6:
				await get_tree().process_frame
			var slow = late.new()
			slow.of = w5.rcon
			slow.of.held = held_back
			w5._other_mods.rcon = slow
			OtherMods.lua_allowed = true
			var mode5 := w5.find_child("mod-zz-mode", true, false) as OptionButton
			mode5.select(1)
			mode5.item_selected.emit(1)
			w5.queue_free()
			for _i in 6:
				await get_tree().process_frame
			check(told == ["The setting wasn't changed (zz-mode): %s" % ("Factorio didn't run the command." if held_back else "Not that one")],
				at + "refused after the page was closed (held back: %s): %s" % [held_back, told])
			check(OtherMods._under_way.is_empty() and not OtherMods._writing, at + "and nothing is left under way")
		# Another PC's RCON answers for that PC's player: this client's own are shown instead, read only.
		var host = fake.new()
		var here = fake.new()
		here.player = 4
		here.rows[5]["v"] = 0.75
		var w4: Node = SettingsWindow.new()
		w4.rcon = host
		w4.rcon_shared = true
		w4.ask_bridge = func(command: String) -> Array: return [true, here.run(null, command)]
		w4.start_tab = "Mod settings"
		add_child(w4)
		for _i in 6:
			await get_tree().process_frame
		var theirs := w4.find_child("mod-zz-mine", true, false) as LineEdit
		var shared_map := w4.find_child("mod-aa-fast", true, false) as CheckBox
		check(theirs != null and theirs.text == "0.75" and not theirs.editable and shared_map != null and not shared_map.disabled,
			at + "over another PC's RCON this client's own per-player values show, read only")
		w4.queue_free()
		# Without RCON the bridge still lists them: all greyed.
		var bridge = fake.new()
		var w3: Node = SettingsWindow.new()
		w3.ask_bridge = func(command: String) -> Array: return [true, bridge.run(null, command)]
		w3.start_tab = "Mod settings"
		add_child(w3)
		for _i in 6:
			await get_tree().process_frame
		var greyed := w3.find_child("mod-aa-fast", true, false) as CheckBox
		var own := w3.find_child("mod-f3d-player", true, false) as LineEdit
		check(greyed != null and greyed.disabled and own != null and not own.editable and bridge.lua().is_empty(), at + "without RCON they are shown greyed")
		w3.queue_free()
		await get_tree().process_frame
	var index: Array = SettingsWindow.collect_search_index()
	check(index.any(func(e: Dictionary) -> bool: return e["title"] == "How many" and e["tab"] == "Mod settings"), "other mods' settings: the settings search finds them once listed")
	Switches.set_test_args(PackedStringArray(["--mod-settings=own"]))
	var plain: Node = SettingsWindow.new()
	plain.rcon = fake.new()
	plain.start_tab = "Mod settings"
	add_child(plain)
	for _i in 6:
		await get_tree().process_frame
	check(plain.find_child("mod-aa-fast", true, false) == null and plain.find_child("mod-f3d-player", true, false) != null, "--mod-settings=own: only the bridge's own")
	Switches.reset_cache()
	plain.queue_free()
	OtherMods.new_game()
	SettingsWindow.old_settings_layout_override = was_layout
	await get_tree().process_frame


func _tip_has(c: Control, word: String) -> bool:
	return c.tooltip_text.contains(word) or (c.get_parent() is Control and (c.get_parent() as Control).tooltip_text.contains(word))


func _check_grass_options(w: Node) -> void:
	var menu := w.find_child("graphics-grass_3d", true, false) as OptionButton
	check(menu != null and menu.is_visible_in_tree(), "graphics layout: 3D grass is visible")
	if menu == null:
		return
	var had := Settings.has_value("graphics", "grass_3d")
	var before := str(Settings.get_value("graphics", "grass_3d"))
	var previous := menu.selected
	var choices := {}
	for i in menu.item_count:
		choices[menu.get_item_metadata(i)] = i
	var ranges := {"extended": 96, "horizon": 160}
	for mode: String in ranges:
		var index := int(choices.get(mode, -1))
		if index >= 0:
			menu.select(index)
			menu.item_selected.emit(index)
		check(index >= 0 and menu.get_item_text(index) == "%d tiles, with wind" % ranges[mode]
			and Settings.get_value("graphics", "grass_3d") == mode,
			"graphics layout: 3D grass saves the %d tile option" % ranges[mode])
	menu.select(previous)
	if had:
		Settings.set_value("graphics", "grass_3d", before)
	else:
		Settings.reset_value("graphics", "grass_3d")


func _check_graphics_pages(w: Node) -> void:
	var nav := w.find_child("GraphicsNav", true, false) as HBoxContainer
	var top := w.find_child("GraphicsTopBar", true, false) as Control
	var pages := [
		["display", "Display", "Graphics", ["display", "frames", "scaling", "accessibility"]],
		["world", "World & models", "GraphicsWorld", ["distances", "world", "packs"]],
		["effects", "Lighting & effects", "GraphicsEffects", ["lighting", "atmosphere", "smoke", "pollution", "combat"]],
		["performance", "Performance", "GraphicsPerformance", ["detail", "items", "performance"]],
	]
	var visible_tabs := 0
	if nav != null:
		for tab: Button in nav.get_children():
			if tab.is_visible_in_tree():
				visible_tabs += 1
	check(visible_tabs == 4 and top != null and top.is_visible_in_tree(),
		"graphics layout: top bar and four tabs without a shader add-on")
	for page: Array in pages:
		var button := w.find_child("graphics-page-" + str(page[0]), true, false) as Button
		check(button != null and button.is_visible_in_tree() and button.text == page[1],
			"graphics layout: tab for " + str(page[1]))
		if button == null:
			continue
		if page[0] != "display":
			button.pressed.emit()
		var prefix := str(page[2])
		var cols := w.find_child(prefix + "Columns", true, false) as HBoxContainer
		var correct := button.button_pressed and cols != null and cols.is_visible_in_tree() and cols.get_child_count() == 3
		for i in 3:
			correct = correct and cols.find_child(prefix + "Col%d" % i, false, false) is VBoxContainer
		for id: String in page[3]:
			var card: Control = cols.find_child("graphics-cat-" + id, true, false) as Control if cols != null else null
			var more := w.find_child("graphics-more-" + id, true, false) as Button
			correct = correct and card != null and card.is_visible_in_tree() and more != null \
				and more.visible == (id in ["distances", "performance"])
		for other: Array in pages:
			if other[0] != page[0]:
				var other_cols := w.find_child(str(other[2]) + "Columns", true, false) as Control
				correct = correct and other_cols != null and not other_cols.is_visible_in_tree()
		check(correct, "graphics layout: only %s is shown with its three columns, cards and expected drawers" % page[1])
		if page[0] == "world":
			_check_grass_options(w)
			var terrain := w.find_child("graphics-primary-world", true, false) as Control
			var models := w.find_child("graphics-decor_models", true, false) as CheckBox
			check(terrain != null and models != null and terrain.is_ancestor_of(models) and models.is_visible_in_tree(),
				"graphics layout: World & models exposes 3D decorative models without opening More")


func _graphics_settings_layout() -> void:
	var prev_override: int = SettingsWindow.old_graphics_layout_override
	SettingsWindow.old_graphics_layout_override = 0
	# Sound on its old single-column page: the narrow pane the Graphics pane is measured against.
	var prev_settings_layout: int = SettingsWindow.old_settings_layout_override
	SettingsWindow.old_settings_layout_override = 1
	var w: Node = SettingsWindow.new()
	add_child(w)
	await get_tree().process_frame
	await get_tree().process_frame

	_check_graphics_pages(w)

	var gfx_pane: Vector2 = w._pane_frame.custom_minimum_size
	w.open_tab("Sound")
	await get_tree().process_frame
	check(not (w.find_child("GraphicsNav", true, false) as Control).visible, "graphics layout: navigation stays off Sound")
	var sound_pane: Vector2 = w._pane_frame.custom_minimum_size
	w.open_tab("Graphics")
	await get_tree().process_frame
	var restored_pane: Vector2 = w._pane_frame.custom_minimum_size
	check(gfx_pane.x > sound_pane.x and restored_pane.is_equal_approx(gfx_pane),
		"graphics layout: returning from Sound restores the wider Graphics pane (%.0f x %.0f vs %.0f x %.0f)" % [
			gfx_pane.x, gfx_pane.y, sound_pane.x, sound_pane.y])

	var vp_fhd := SubViewport.new()
	vp_fhd.size = Vector2i(Kit.px(1920), Kit.px(1080))
	vp_fhd.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(vp_fhd)
	var wf := SettingsWindow.new()
	vp_fhd.add_child(wf)
	await get_tree().process_frame
	await get_tree().process_frame
	var fhd_pane: Vector2 = wf._pane_frame.custom_minimum_size
	var fhd_size: Vector2 = (wf as Control).size
	check(fhd_pane.is_equal_approx(Kit.pxv(1080, 468))
		and fhd_size.x <= float(vp_fhd.size.x) + 1.0 and fhd_size.y <= float(vp_fhd.size.y) + 1.0,
		"graphics layout: at 1920x1080 the compact pane (%.0f x %.0f) and window (%.0f x %.0f) fit" % [
			fhd_pane.x, fhd_pane.y, fhd_size.x, fhd_size.y])
	vp_fhd.queue_free()

	var vp_hd := SubViewport.new()
	vp_hd.size = Vector2i(Kit.px(1280), Kit.px(720))
	vp_hd.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(vp_hd)
	var wh := SettingsWindow.new()
	vp_hd.add_child(wh)
	await get_tree().process_frame
	await get_tree().process_frame
	var hd_pane: Vector2 = wh._pane_frame.custom_minimum_size
	var hd_size: Vector2 = (wh as Control).size
	check(hd_size.x <= float(vp_hd.size.x) + 1.0 and hd_size.y <= float(vp_hd.size.y) + 1.0 and hd_pane.y <= float(Kit.px(468)),
		"graphics layout: at 1280x720 the pane (%.0f x %.0f) and window (%.0f x %.0f) fit" % [
			hd_pane.x, hd_pane.y, hd_size.x, hd_size.y])
	vp_hd.size = Vector2i(Kit.px(1280), Kit.px(640))
	await get_tree().process_frame
	await get_tree().process_frame
	check(wh._pane_frame.custom_minimum_size.y < Kit.px(468), "graphics layout: a shorter viewport clamps the pane height")
	vp_hd.queue_free()

	var more_cats := ["performance", "distances"]
	var collapsed_ok := true
	for id in more_cats:
		var mbtn := w.find_child("graphics-more-" + id, true, false) as Button
		var mwrap := w.find_child("graphics-advanced-" + id, true, false) as Control
		collapsed_ok = collapsed_ok and mbtn != null and mbtn.visible and mbtn.text.begins_with("More (") and mwrap != null and not mwrap.visible
	check(collapsed_ok, "graphics layout: distance and performance drawers start collapsed")

	var required_keys := [
		"screen", "upscaler_sharpness", "minimize_on_focus_loss",
		"lod_distance", "server_first", "merge_far", "merged_materials", "animate_mod_buildings", "chunk_disk_cache", "render_thread",
		"distant_horizon_quality", "distant_horizon_dropoff", "distant_horizon_glow", "distant_horizon_shots",
		"decorative_density", "decorative_distance", "belt_step",
		"shadow_distance", "pack_shading", "pack_tiles", "pack_decoratives", "decor_models",
	]
	var missing_keys: Array = []
	for k in required_keys:
		if w.find_child("graphics-" + k, true, false) == null:
			missing_keys.append(k)
	check(missing_keys.is_empty(), "graphics layout: all controls remain discoverable across pages (%s)" % [missing_keys])
	check(w.find_child("graphics-texture_metal", true, false) == null and not Settings.DEFAULTS["graphics"].has("texture_metal"),
		"graphics layout: Metal on textured models (texture_metal) setting removed")

	var dist_btn := w.find_child("graphics-more-distances", true, false) as Button
	var perf_btn := w.find_child("graphics-more-performance", true, false) as Button
	(w.find_child("graphics-page-world", true, false) as Button).pressed.emit()
	dist_btn.button_pressed = true
	(w.find_child("graphics-page-performance", true, false) as Button).pressed.emit()
	perf_btn.button_pressed = true
	await get_tree().process_frame
	var dist_wrap := w.find_child("graphics-advanced-distances", true, false) as Control
	var perf_wrap := w.find_child("graphics-advanced-performance", true, false) as Control
	var opened_ok := dist_wrap.visible and perf_wrap.visible and dist_btn.text == "Less" and perf_btn.text == "Less"
	w.open_tab("Graphics")
	await get_tree().process_frame
	dist_btn = w.find_child("graphics-more-distances", true, false) as Button
	perf_btn = w.find_child("graphics-more-performance", true, false) as Button
	dist_wrap = w.find_child("graphics-advanced-distances", true, false) as Control
	perf_wrap = w.find_child("graphics-advanced-performance", true, false) as Control
	var persisted_ok := dist_wrap.visible and perf_wrap.is_visible_in_tree() and dist_btn.text == "Less" and perf_btn.text == "Less"

	var cache_was: Variant = Settings.get_value("graphics", "chunk_disk_cache")
	var cache_had: bool = Settings.has_value("graphics", "chunk_disk_cache")
	var cache_box := w.find_child("graphics-chunk_disk_cache", true, false) as CheckBox
	cache_box.button_pressed = not bool(cache_was)
	var cache_changed: bool = bool(Settings.get_value("graphics", "chunk_disk_cache")) != bool(cache_was)
	cache_box.button_pressed = bool(cache_was)
	if not cache_had:
		Settings.reset_value("graphics", "chunk_disk_cache")

	(w.find_child("graphics-page-world", true, false) as Button).pressed.emit()
	check(dist_wrap.is_visible_in_tree() and not perf_wrap.is_visible_in_tree(),
		"graphics layout: returning to World & models restores the open distance drawer")
	var pack_tiles_box := w.find_child("graphics-pack_tiles", true, false) as CheckBox
	var packs_mp: GDScript = load("res://scripts/world/model_packs.gd")
	var pt_was := bool(Settings.get_value("graphics", "pack_tiles"))
	var pt_had := Settings.has_value("graphics", "pack_tiles")
	var pt_note := w.find_child("PackTilesNote", true, false) as Label
	if not pt_had:
		# Nobody has chosen: the box and a line under it follow the look's own pack (Placeholders stands in for one).
		check(not pack_tiles_box.button_pressed and pt_note != null and not pt_note.visible, "pack ground by the look: off, no line, with a look that brings none")
		packs_mp.set_look_pack_ids(["builtin:placeholders"] as Array[String])
		w._show_pack_tiles()
		check(packs_mp.tiles_on and pack_tiles_box.button_pressed and pt_note.visible and pt_note.text.begins_with("On because of the ") and pt_note.text.ends_with(" look"),
			"pack ground by the look: ticked, \"%s\"" % pt_note.text)
		pack_tiles_box.button_pressed = false
		w._show_pack_tiles()
		check(not packs_mp.tiles_on and not pack_tiles_box.button_pressed and not pt_note.visible and Settings.pack_tiles_chosen(), "pack ground unticked by hand: a choice, the line goes")
		Settings.reset_value("graphics", "pack_tiles")
		check(packs_mp.tiles_on, "pack ground: no choice again, the look's")
		packs_mp.set_look_pack_ids([] as Array[String])
		w._show_pack_tiles()
		check(not packs_mp.tiles_on and not pack_tiles_box.button_pressed and not pt_note.visible, "pack ground by the look: off again with another look")
	pack_tiles_box.button_pressed = false
	var pt_off: bool = (not bool(packs_mp.tiles_on) and Settings.get_value("graphics", "pack_tiles") == false)
	pack_tiles_box.button_pressed = true
	var pt_on: bool = (bool(packs_mp.tiles_on) and Settings.get_value("graphics", "pack_tiles") == true)
	pack_tiles_box.button_pressed = pt_was
	if not pt_had:
		Settings.reset_value("graphics", "pack_tiles")
	check(pack_tiles_box != null and pt_off and pt_on,
		"graphics layout: Ground textures from model packs toggles ModelPacks.tiles_on (%s %s)" % [pt_off, pt_on])

	var pack_decor_box := w.find_child("graphics-pack_decoratives", true, false) as CheckBox
	var pd_was := bool(Settings.get_value("graphics", "pack_decoratives"))
	var pd_had := Settings.has_value("graphics", "pack_decoratives")
	pack_decor_box.button_pressed = false
	var pd_off: bool = (not bool(packs_mp.decor_on) and Settings.get_value("graphics", "pack_decoratives") == false)
	pack_decor_box.button_pressed = true
	var pd_on: bool = (bool(packs_mp.decor_on) and Settings.get_value("graphics", "pack_decoratives") == true)
	pack_decor_box.button_pressed = pd_was
	if not pd_had:
		Settings.reset_value("graphics", "pack_decoratives")
	check(pack_decor_box != null and pd_off and pd_on,
		"graphics layout: Decoratives from model packs toggles ModelPacks.decor_on (%s %s)" % [pd_off, pd_on])

	var decor_mdl_box := w.find_child("graphics-decor_models", true, false) as CheckBox
	var dm_was := bool(Settings.get_value("graphics", "decor_models"))
	var dm_had := Settings.has_value("graphics", "decor_models")
	# (Off by default: unticking an unticked box says nothing, so it is ticked first.)
	decor_mdl_box.button_pressed = true
	decor_mdl_box.button_pressed = false
	var dm_off: bool = (not bool(packs_mp.decor_models_on) and Settings.get_value("graphics", "decor_models") == false)
	decor_mdl_box.button_pressed = true
	var dm_on: bool = (bool(packs_mp.decor_models_on) and Settings.get_value("graphics", "decor_models") == true)
	decor_mdl_box.button_pressed = dm_was
	if not dm_had:
		Settings.reset_value("graphics", "decor_models")
	check(decor_mdl_box != null and dm_off and dm_on,
		"graphics layout: 3D decorative models toggles ModelPacks.decor_models_on (%s %s)" % [dm_off, dm_on])

	dist_btn.button_pressed = false
	(w.find_child("graphics-page-performance", true, false) as Button).pressed.emit()
	perf_btn.button_pressed = false
	await get_tree().process_frame
	var closed_ok := not dist_wrap.visible and not perf_wrap.visible and dist_btn.text == "More (5)" and perf_btn.text == ("More (2)" if OS.get_name() == "Windows" else "More (1)")
	check(opened_ok and persisted_ok and closed_ok and cache_changed,
		"graphics layout: More buttons toggle and persist across rebuilds, chunk_disk_cache updates Setting (%s %s %s %s, buttons %s/%s)" % [
			opened_ok, persisted_ok, closed_ok, cache_changed, dist_btn.text, perf_btn.text])

	(w.find_child("graphics-page-effects", true, false) as Button).pressed.emit()
	var PlumeStyleScript: GDScript = load("res://scripts/fx/plume_style.gd")
	var base_smoke_keys := ["smoke_plumes", "smoke_amount", "smoke_rise_speed", "smoke_distance"]
	var extra_fx_keys := ["vehicle_exhaust", "smog_particles"]
	var row_vis := func(k: String) -> bool:
		var ctrl := w.find_child("graphics-" + k, true, false) as Control
		return ctrl != null and ctrl.is_visible_in_tree()
	PlumeStyleScript.clear("grim-industrial")
	w._refresh_look_overrides()
	await get_tree().process_frame
	var base_shown := true
	for k in base_smoke_keys:
		base_shown = base_shown and bool(row_vis.call(k))
	for k in extra_fx_keys:
		base_shown = base_shown and bool(row_vis.call(k))
	check(base_shown, "graphics layout: Lighting & effects shows base smoke, vehicle exhaust, and smog particle controls")

	var shot_dir := OS.get_environment("ZENITH_SETTINGS_SHOT_DIR")
	if shot_dir != "" and DisplayServer.get_name() != "headless":
		DisplayServer.window_set_size(Vector2i(1920, 1080))
		await get_tree().process_frame
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(shot_dir.path_join("verify_settings_base.png"))

	PlumeStyleScript.set_plumes("grim-industrial", {"enabled": true})
	w._refresh_look_overrides()
	await get_tree().process_frame
	var addon_hides := true
	for k in base_smoke_keys:
		addon_hides = addon_hides and not bool(row_vis.call(k))
	for k in extra_fx_keys:
		addon_hides = addon_hides and bool(row_vis.call(k))
	check(addon_hides, "graphics layout: fx add-on hides base smoke rows while keeping vehicle exhaust & smog particles")

	if shot_dir != "" and DisplayServer.get_name() != "headless":
		if w.find_child("GraphicsShadersSectionBreak", true, false) == null and w._pane != null:
			var pane := w._pane as VBoxContainer
			var hb := HBoxContainer.new()
			hb.name = "GraphicsShadersSectionBreak"
			hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			var s1 := HSeparator.new()
			s1.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			s1.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			var bl := Label.new()
			bl.text = "Shaders settings"
			bl.add_theme_font_size_override("font_size", Kit.px(14))
			bl.add_theme_color_override("font_color", Color(0.95, 0.80, 0.42))
			var s2 := HSeparator.new()
			s2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			s2.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			hb.add_child(s1)
			hb.add_child(bl)
			hb.add_child(s2)
			pane.add_child(hb)
			var sc := HBoxContainer.new()
			sc.name = "GraphicsShaderColumns"
			sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			sc.add_theme_constant_override("separation", Kit.px(10))
			pane.add_child(sc)
			var rcols: Array[VBoxContainer] = []
			var ch := [0, 0, 0]
			for ci in 3:
				var col := VBoxContainer.new()
				col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				col.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
				col.add_theme_constant_override("separation", Kit.px(10))
				sc.add_child(col)
				rcols.append(col)
			var sample_vals := {"clouds": 0.6, "haze": 0.4, "sa": true, "sb": true, "sc": true, "sd": 1.05, "se": 1.1, "sf": 1.0, "sg": 220, "ssao": true, "ember": 0.75, "grime": 1.1}
			var sample_groups := [
				{"name": "Building Smoke", "defs": [
					{"id": "sa", "type": "bool", "label": "Smoke: Furnaces & boilers"},
					{"id": "sb", "type": "bool", "label": "Smoke: Steam engines"},
					{"id": "sc", "type": "bool", "label": "Smoke: Mining drills"},
					{"id": "sd", "type": "number", "label": "Plume height", "min": 0.5, "max": 2.0, "step": 0.05},
					{"id": "se", "type": "number", "label": "Plume width", "min": 0.5, "max": 2.0, "step": 0.05},
					{"id": "sf", "type": "number", "label": "Smoke rise speed", "min": 0.3, "max": 2.0, "step": 0.05},
					{"id": "sg", "type": "number", "label": "Smoke draw distance", "min": 40, "max": 320, "step": 10},
				]},
				{"name": "Atmosphere", "defs": [
					{"id": "clouds", "type": "number", "label": "Clouds", "min": 0.0, "max": 1.0, "step": 0.05},
					{"id": "haze", "type": "number", "label": "Haze", "min": 0.0, "max": 1.0, "step": 0.05},
				]},
				{"name": "Lighting", "defs": [
					{"id": "ssao", "type": "bool", "label": "Ambient occlusion"},
					{"id": "ember", "type": "number", "label": "Ember glow", "min": 0.0, "max": 1.0, "step": 0.05},
				]},
				{"name": "Grade", "defs": [
					{"id": "grime", "type": "number", "label": "Grime & contrast", "min": 0.5, "max": 1.5, "step": 0.05},
				]},
			]
			var api_obj := _SettingsShotApi.new()
			api_obj.settings = _SettingsShotHolder.new(sample_vals)
			for g: Dictionary in sample_groups:
				var best := 0
				for ci in range(1, 3):
					if ch[ci] < ch[best]:
						best = ci
				w._build_shader_card(rcols[best], "grim-industrial", "Grim Industrial", api_obj, g)
				ch[best] += 3 + (g["defs"] as Array).size()
		await get_tree().process_frame
		await get_tree().process_frame
		w._scroll.scroll_vertical = 260
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(shot_dir.path_join("verify_settings_grim.png"))

	PlumeStyleScript.clear("grim-industrial")
	w._refresh_look_overrides()
	await get_tree().process_frame
	w.queue_free()
	await get_tree().process_frame

	SettingsWindow.old_graphics_layout_override = 1
	var legacy_w: Node = SettingsWindow.new()
	add_child(legacy_w)
	await get_tree().process_frame
	var legacy_texts: Array = _texts(legacy_w)
	_check_grass_options(legacy_w)
	check(legacy_w.find_child("GraphicsColumns", true, false) == null
		and not (legacy_w.find_child("GraphicsNav", true, false) as Control).visible
		and legacy_texts.has("General") and legacy_texts.has("Advanced")
		and legacy_w._pane_frame.custom_minimum_size.x <= sound_pane.x + 1.0,
		"graphics layout: old layout fallback restores single-column General/Advanced view")
	legacy_w.queue_free()
	SettingsWindow.old_graphics_layout_override = prev_override
	SettingsWindow.old_settings_layout_override = prev_settings_layout
	await get_tree().process_frame


## The owner: the other tabs "restructured the same way we did the graphics menu". Every tab but
## Graphics builds in both layouts (--settings-layout=old the single column), the card layout in
## columns of category cards on the wide pane, and every control the old page had (by its
## section-key name) is on the new one, More drawers included.
func _settings_tabs_layout() -> void:
	var prev_layout: int = SettingsWindow.old_settings_layout_override
	var prev_more: int = SettingsWindow.old_settings_more_override
	SettingsWindow.old_settings_layout_override = -1
	SettingsWindow.old_settings_more_override = -1
	check(not SettingsWindow.use_old_settings_layout(), "settings layout: the card layout by default (no --settings-layout=old)")
	check(not SettingsWindow.use_old_settings_more(), "Q16/Q17: Sound and Interface unfold all settings by default (no --settings-more=old)")
	var fake := GDScript.new()
	fake.source_code = "extends RefCounted\nfunc is_open() -> bool:\n\treturn true\nfunc run(_t, cmd: String) -> String:\n\tif cmd == \"/f3d-setting\":\n\t\treturn \"{}\"\n\treturn \"\"\n"
	fake.reload()
	var tabs: Array = SettingsWindow.TABS.filter(func(t: String) -> bool: return t != "Graphics")
	var names: Array = [{}, {}]  # [old, new]: tab -> {control name: true}
	for layout in 2:
		SettingsWindow.old_settings_layout_override = 1 if layout == 0 else 0
		var w: Node = SettingsWindow.new()
		w.rcon = fake.new()
		add_child(w)
		await get_tree().process_frame
		for tab: String in tabs:
			w.open_tab(tab)
			for _i in 3:
				await get_tree().process_frame
			var pane: Control = w._pane
			(names[layout] as Dictionary)[tab] = _setting_control_names(pane)
			var cols := pane.find_child(tab.capitalize().replace(" ", "") + "Columns", true, false)
			var cards := pane.find_children("graphics-cat-*", "", true, false).size()
			var width: float = w._pane_frame.custom_minimum_size.x
			if layout == 0:
				check(w.current_tab() == tab and cols == null and cards == 0 and width <= Kit.px(SettingsWindow.DEFAULT_PANE_SIZE.x) + 1.0,
					"settings layout: %s builds its old single-column page with --settings-layout=old (%d cards, pane %.0f)" % [tab, cards, width])
			else:
				check(w.current_tab() == tab and cols is HBoxContainer and (cols as HBoxContainer).get_child_count() >= 2 and cards >= 2
					and width > Kit.px(SettingsWindow.DEFAULT_PANE_SIZE.x) + 1.0,
					"settings layout: %s builds in columns of category cards on the wide pane (%d columns, %d cards, pane %.0f)" % [
						tab, (cols as HBoxContainer).get_child_count() if cols is HBoxContainer else 0, cards, width])
		if layout == 1:
			# Two columns, as Factorio's pages.
			for two_tab: String in ["Sound", "Controls", "Interface", "Camera", "Mod settings"]:
				w.open_tab(two_tab)
				for _i in 3:
					await get_tree().process_frame
				var box := w._pane.find_child(two_tab.capitalize().replace(" ", "") + "Columns", true, false) as HBoxContainer
				check(box != null and box.get_child_count() == 2, "settings layout: %s is in two columns (%d)" % [two_tab, box.get_child_count() if box != null else 0])
			# Q16/Q17: Sound and Interface show all controls with no visible More buttons by default.
			for flat_tab: String in ["Sound", "Interface"]:
				w.open_tab(flat_tab)
				await get_tree().process_frame
				var visible_more := 0
				for btn: Node in w._pane.find_children("graphics-more-*", "Button", true, false):
					if (btn as Button).visible:
						visible_more += 1
				check(visible_more == 0, "Q16/Q17: %s has no visible More buttons by default (%d)" % [flat_tab, visible_more])
			# A card's More drawer on Other opens, keeps open across a rebuild, and closes.
			w.open_tab("Other")
			await get_tree().process_frame
			var more := w.find_child("graphics-more-other-server", true, false) as Button
			var wrap := w.find_child("graphics-advanced-other-server", true, false) as Control
			var shut := more != null and wrap != null and more.visible and not wrap.visible and more.text.begins_with("More (")
			if more != null:
				more.button_pressed = true
			var opened := wrap != null and wrap.visible and more.text == "Less"
			w.open_tab("Other")
			await get_tree().process_frame
			more = w.find_child("graphics-more-other-server", true, false) as Button
			wrap = w.find_child("graphics-advanced-other-server", true, false) as Control
			var kept := more != null and wrap != null and wrap.visible
			if more != null:
				more.button_pressed = false
			var closed := wrap != null and not wrap.visible
			# A setting in a More drawer still sets its key.
			var verbose := w.find_child("factorio-verbose_logging", true, false) as CheckBox
			var was: Variant = Settings.get_value("factorio", "verbose_logging")
			var had: bool = Settings.has_value("factorio", "verbose_logging")
			var sets := false
			if verbose != null:
				verbose.button_pressed = not bool(was)
				sets = bool(Settings.get_value("factorio", "verbose_logging")) != bool(was)
				verbose.set_pressed_no_signal(bool(was))
				Settings.set_value("factorio", "verbose_logging", was, false)
				if not had:
					Settings.reset_value("factorio", "verbose_logging")
			check(shut and opened and kept and closed and sets,
				"settings layout: Other's More opens, stays open across a rebuild, closes, and its setting saves (%s %s %s %s %s)" % [shut, opened, kept, closed, sets])
			# --settings-more=old restores More drawers on Sound and Interface.
			SettingsWindow.old_settings_more_override = 1
			w.open_tab("Sound")
			await get_tree().process_frame
			var sound_more := w.find_child("graphics-more-sound-volume", true, false) as Button
			var sound_old := sound_more != null and sound_more.visible and sound_more.text.begins_with("More (")
			w.open_tab("Interface")
			await get_tree().process_frame
			var iface_more := w.find_child("graphics-more-interface-interaction", true, false) as Button
			var iface_old := iface_more != null and iface_more.visible and iface_more.text.begins_with("More (")
			SettingsWindow.old_settings_more_override = -1
			check(sound_old and iface_old, "Q16/Q17: --settings-more=old restores More buttons on Sound (%s) and Interface (%s)" % [sound_old, iface_old])
		w.queue_free()
		await get_tree().process_frame
	for tab: String in tabs:
		var old_names: Dictionary = (names[0] as Dictionary)[tab]
		var new_names: Dictionary = (names[1] as Dictionary)[tab]
		var missing: Array = old_names.keys().filter(func(n: String) -> bool: return not new_names.has(n))
		check(not old_names.is_empty() and missing.is_empty(),
			"settings layout: every control of the old %s page is on the new one (%d old, %d new; missing %s)" % [tab, old_names.size(), new_names.size(), missing])
	check(((names[1] as Dictionary)["Mod settings"] as Dictionary).keys().filter(func(n: String) -> bool: return n.begins_with("mod-")).size() == SettingsWindow.MOD_SETTINGS.size(),
		"settings layout: every runtime-global setting of the bridge is in a Mod settings card")
	SettingsWindow.old_settings_layout_override = prev_layout
	SettingsWindow.old_settings_more_override = prev_more
	await get_tree().process_frame


## The named setting controls under a settings pane (buttons, sliders, spin boxes, text boxes; a
## setting's control is named <section>-<key>), engine-named parts left out.
func _setting_control_names(root: Node) -> Dictionary:
	var out := {}
	for n: Node in root.find_children("*", "Control", true, false):
		var nm := str(n.name)
		if nm.begins_with("@") or not (n is BaseButton or n is Range or n is LineEdit):
			continue
		out[nm] = true
	return out


## Decorative distance and Smoke draw distance end at View distance too, in the cards and in the old list.
func _distances_that_follow(legacy: int) -> void:
	SettingsWindow.old_graphics_layout_override = legacy
	for key: String in ["decorative_distance", "smoke_distance"] if legacy == 0 else ["decorative_distance"]:
		Settings.set_value("graphics", "view_radius", 4, false)
		Settings.reset_value("graphics", key)
		var w: Node = SettingsWindow.new()
		add_child(w)
		await get_tree().process_frame
		await get_tree().process_frame
		var btn := w.find_child("graphics-view_radius-value", true, false) as Button
		var edit := w.find_child("graphics-view_radius-value-edit", true, false) as LineEdit
		var view := func(chunks: int) -> void:
			btn.pressed.emit()
			edit.text = str(chunks)
			edit.text_submitted.emit(edit.text)
		var default_value := int(Settings.get_value("graphics", key))
		var s := w.find_child("graphics-" + key, true, false) as HSlider
		var shown := w.find_child("graphics-%s-value" % key, true, false) as Button
		var least := 64 if key == "decorative_distance" else 60
		check(s != null and int(s.max_value) == 128 and int(s.min_value) == least and shown.text == "128 tiles" and int(Settings.get_value("graphics", key)) == default_value,
			"%s ends at View distance (4 chunks), opening Settings changes nothing (%s, saved %d)" % [key, shown.text, int(Settings.get_value("graphics", key))])
		view.call(6)
		check(int(s.max_value) == 192 and shown.text == "%d tiles" % default_value and int(Settings.get_value("graphics", key)) == default_value, "%s at 6 chunks: %s" % [key, shown.text])
		view.call(2)
		check(int(s.max_value) == 64 and int(Settings.get_value("graphics", key)) == 64 and shown.text == "64 tiles", "%s at 2 chunks is cut to 64: %s" % [key, shown.text])
		view.call(14)
		check(int(s.max_value) == 320 and int(Settings.get_value("graphics", key)) == 64, "%s at 14 chunks ends at its own most, 320, and keeps the value: %d" % [key, int(s.max_value)])
		w.queue_free()
		await get_tree().process_frame
	for key: String in ["decorative_distance", "smoke_distance"]:
		Settings.reset_value("graphics", key)
	if legacy == 0:
		var was := {}
		for key: String in Settings.PRESETS["high"]:
			was[key] = Settings.get_value("graphics", key)
		for preset: String in Settings.PRESETS:
			Settings.apply_preset(preset)
			var cut := {}
			for key: String in Settings.FOLLOWS_VIEW:
				var cap := Settings.distance_cap(key, float(Settings.get_value("graphics", "view_radius")))
				if float(Settings.get_value("graphics", key)) > cap:
					Settings.set_value("graphics", key, int(cap))
					cut[key] = int(cap)
			check(Settings.preset_now() == preset and (preset != "high" or int(cut.get("decorative_distance", 0)) == 128), "the preset %s is still that with its distances cut to View distance %s: %s" % [preset, cut, Settings.preset_now()])
		Settings.apply_preset("high")
		Settings.set_value("graphics", "decorative_distance", 96)
		check(Settings.preset_now() == "custom", "a distance the player lowered is their own")
		for key: String in was:
			Settings.set_value("graphics", key, was[key], false)


func _view_distance_limits() -> void:
	var prev_override: int = SettingsWindow.old_graphics_layout_override
	var prev_mode: String = BeltLanesScript.belt_radius_mode
	var prev_vr: Variant = Settings.get_value("graphics", "view_radius")
	var prev_dh: Variant = Settings.get_value("graphics", "distant_horizon")
	var prev_er: Variant = Settings.get_value("graphics", "entity_radius")
	var prev_bd: Variant = Settings.get_value("graphics", "belt_distance")
	var prev_auto: Variant = Settings.get_value("graphics", "belt_camera")
	Settings.set_value("graphics", "belt_camera", true, false)
	SettingsWindow.old_graphics_layout_override = 0
	BeltLanesScript.belt_radius_mode = "view"
	Settings.set_value("graphics", "view_radius", 4, false)
	Settings.set_value("graphics", "distant_horizon", 96, false)
	Settings.set_value("graphics", "entity_radius", 128, false)
	Settings.set_value("graphics", "belt_distance", 128, false)

	var w: Node = SettingsWindow.new()
	add_child(w)
	await get_tree().process_frame
	await get_tree().process_frame

	var view_slider := w.find_child("graphics-view_radius", true, false) as HSlider
	var view_btn := w.find_child("graphics-view_radius-value", true, false) as Button
	var view_edit := w.find_child("graphics-view_radius-value-edit", true, false) as LineEdit
	var dh_slider := w.find_child("graphics-distant_horizon", true, false) as HSlider
	var dh_btn := w.find_child("graphics-distant_horizon-value", true, false) as Button
	var dh_edit := w.find_child("graphics-distant_horizon-value-edit", true, false) as LineEdit
	var ent_slider := w.find_child("graphics-entity_radius", true, false) as HSlider
	var ent_btn := w.find_child("graphics-entity_radius-value", true, false) as Button
	var ent_edit := w.find_child("graphics-entity_radius-value-edit", true, false) as LineEdit
	var belt_slider := w.find_child("graphics-belt_distance", true, false) as HSlider
	var belt_btn := w.find_child("graphics-belt_distance-value", true, false) as Button
	var belt_edit := w.find_child("graphics-belt_distance-value-edit", true, false) as LineEdit
	var belt_title := belt_slider.get_meta(&"row_title", null) as Label if belt_slider != null else null

	check(view_slider != null and int(view_slider.max_value) == 10
		and dh_slider != null and int(dh_slider.max_value) == 256
		and ent_slider != null and int(ent_slider.max_value) == 128 and int(ent_slider.value) == 128
		and belt_slider != null and int(belt_slider.max_value) == 128 and int(belt_slider.value) == 128,
		"view distance limits: view max 10, distant horizon max 256, entity/belt default to view distance (128) at right end")
	var auto_box := w.find_child("graphics-belt_camera", true, false) as CheckBox
	check(belt_slider != null and belt_slider.editable and belt_btn != null and not belt_btn.disabled
		and belt_title != null and auto_box != null and auto_box.button_pressed, "belt distance editable in auto mode")

	var type_commit := func(btn: Button, edit: LineEdit, text: String) -> void:
		btn.pressed.emit()
		edit.text = text
		edit.text_submitted.emit(text)

	type_commit.call(view_btn, view_edit, "25")
	check(int(Settings.get_value("graphics", "view_radius")) == 25
		and int(view_slider.value) == 10
		and view_btn.text == "25 chunks (51 × 51)"
		and view_btn.get_theme_color("font_color") == Kit.RED_TEXT,
		"view distance: typing 25 stores 25, keeps bar at 10, and turns label red")

	type_commit.call(view_btn, view_edit, "80")
	check(int(Settings.get_value("graphics", "view_radius")) == 50
		and view_btn.get_theme_color("font_color") == Kit.RED_TEXT,
		"view distance: typing above 50 clamps to 50 and stays red")

	type_commit.call(view_btn, view_edit, "4")
	check(int(Settings.get_value("graphics", "view_radius")) == 4
		and int(view_slider.value) == 4
		and view_btn.get_theme_color("font_color") == Kit.WHITE,
		"view distance: typing 4 restores normal colour")

	type_commit.call(dh_btn, dh_edit, "400")
	check(int(Settings.get_value("graphics", "distant_horizon")) == 400
		and int(dh_slider.value) == 256
		and dh_btn.text == "400 chunks (12800 tiles)"
		and dh_btn.get_theme_color("font_color") == Kit.RED_TEXT,
		"distant horizon: typing 400 stores 400, keeps bar at 256, and turns label red")

	type_commit.call(dh_btn, dh_edit, "900")
	check(int(Settings.get_value("graphics", "distant_horizon")) == 512
		and dh_btn.get_theme_color("font_color") == Kit.RED_TEXT,
		"distant horizon: typing above 512 clamps to 512 and stays red")

	type_commit.call(dh_btn, dh_edit, "96")
	check(int(Settings.get_value("graphics", "distant_horizon")) == 96
		and dh_btn.get_theme_color("font_color") == Kit.WHITE,
		"distant horizon: typing 96 restores normal colour")

	type_commit.call(view_btn, view_edit, "3")
	check(int(Settings.get_value("graphics", "entity_radius")) == 96
		and int(Settings.get_value("graphics", "belt_distance")) == 128,
		"view distance limits: lowering view distance skips overwriting saved belt_distance in view mode")
	type_commit.call(belt_btn, belt_edit, "64")
	check(not auto_box.button_pressed and not Settings.get_value("graphics", "belt_camera") and int(Settings.get_value("graphics", "belt_distance")) == 64, "typed distance takes control")
	auto_box.button_pressed = true
	check(Settings.get_value("graphics", "belt_camera"), "camera control restored")

	w.queue_free()
	await get_tree().process_frame

	# Manual mode (--belt-radius=manual): slider enabled and view distance clamps belt_distance as before.
	BeltLanesScript.belt_radius_mode = "manual"
	Settings.set_value("graphics", "view_radius", 4, false)
	Settings.set_value("graphics", "entity_radius", 128, false)
	Settings.set_value("graphics", "belt_distance", 128, false)
	var wm: Node = SettingsWindow.new()
	add_child(wm)
	await get_tree().process_frame
	await get_tree().process_frame

	view_btn = wm.find_child("graphics-view_radius-value", true, false) as Button
	view_edit = wm.find_child("graphics-view_radius-value-edit", true, false) as LineEdit
	ent_slider = wm.find_child("graphics-entity_radius", true, false) as HSlider
	ent_btn = wm.find_child("graphics-entity_radius-value", true, false) as Button
	ent_edit = wm.find_child("graphics-entity_radius-value-edit", true, false) as LineEdit
	belt_slider = wm.find_child("graphics-belt_distance", true, false) as HSlider
	belt_btn = wm.find_child("graphics-belt_distance-value", true, false) as Button
	belt_edit = wm.find_child("graphics-belt_distance-value-edit", true, false) as LineEdit

	check(belt_slider != null and belt_slider.editable and is_equal_approx(belt_slider.modulate.a, 1.0)
		and belt_btn != null and not belt_btn.disabled,
		"view distance limits: Belt item distance is editable in manual mode")

	type_commit.call(ent_btn, ent_edit, "256")
	type_commit.call(belt_btn, belt_edit, "256")
	check(int(Settings.get_value("graphics", "entity_radius")) == 128
		and int(Settings.get_value("graphics", "belt_distance")) == 128
		and ent_btn.text == "128 tiles" and belt_btn.text == "128 tiles",
		"entity and belt distance: typing above view distance (128) clamps down to 128")

	type_commit.call(view_btn, view_edit, "3")
	check(int(ent_slider.max_value) == 96 and int(belt_slider.max_value) == 96
		and int(Settings.get_value("graphics", "entity_radius")) == 96
		and int(Settings.get_value("graphics", "belt_distance")) == 96
		and int(ent_slider.value) == 96 and int(belt_slider.value) == 96,
		"entity and belt distance: lowering view distance to 3 (96 tiles) steps maxes and values down to 96")
	for legacy in [0, 1]:
		await _distances_that_follow(legacy)

	wm.queue_free()
	await get_tree().process_frame
	SettingsWindow.old_graphics_layout_override = prev_override
	Settings.set_value("graphics", "belt_camera", prev_auto, false)
	BeltLanesScript.belt_radius_mode = prev_mode
	Settings.set_value("graphics", "view_radius", prev_vr, false)
	Settings.set_value("graphics", "distant_horizon", prev_dh, false)
	Settings.set_value("graphics", "entity_radius", prev_er, false)
	Settings.set_value("graphics", "belt_distance", prev_bd, false)


func _settings_search_tests() -> void:
	var prev_g := SettingsWindow.old_graphics_layout_override
	var prev_s := SettingsWindow.old_settings_layout_override
	var prev_more := SettingsWindow.old_settings_more_override
	SettingsWindow.old_graphics_layout_override = 0
	SettingsWindow.old_settings_layout_override = 0
	SettingsWindow.old_settings_more_override = 0

	var w: Node = SettingsWindow.new()
	add_child(w)
	await get_tree().process_frame
	var perf_tab := w.find_child("graphics-page-performance", true, false) as Button
	var perf_more := w.find_child("graphics-more-performance", true, false) as Button
	var perf_wrap := w.find_child("graphics-advanced-performance", true, false) as Control
	perf_tab.pressed.emit()
	perf_more.button_pressed = true
	check(perf_tab.button_pressed and perf_wrap.is_visible_in_tree(), "settings search: selected Performance with More open")
	var search_btn := w.find_child("SearchButton", true, false) as Button
	var search_box := w.find_child("SearchBox", true, false) as LineEdit
	check(search_btn != null and search_btn.tooltip_text == "Search (Ctrl+F)" and search_box != null and not search_box.visible,
		"settings search: top-right magnifier button with Ctrl+F tooltip and collapsed LineEdit")
	var ctrl_f := InputEventKey.new()
	ctrl_f.ctrl_pressed = true
	ctrl_f.keycode = KEY_F
	ctrl_f.physical_keycode = KEY_F
	ctrl_f.pressed = true
	w._unhandled_input(ctrl_f)
	check(search_box.visible, "settings search: Ctrl+F opens the search box")
	search_box.text = "ssao"
	search_box.text_changed.emit("ssao")
	var c_light := w.find_child("graphics-cat-lighting", true, false) as Control
	var c_disp := w.find_child("graphics-cat-display", true, false) as Control
	var empty_lbl := w.find_child("SettingsSearchEmpty", true, false) as Label
	var ssao := w.find_child("graphics-ssao", true, false) as CheckBox
	check(c_light != null and c_light.is_visible_in_tree() and c_disp != null and not c_disp.visible
		and ssao != null and ssao.is_visible_in_tree() and not perf_wrap.is_visible_in_tree()
		and empty_lbl != null and not empty_lbl.visible,
		"settings search: searching from Performance finds ambient occlusion on Lighting & effects")
	var adv_dist := w.find_child("graphics-advanced-distances", true, false) as Control
	var more_dist := w.find_child("graphics-more-distances", true, false) as Button
	var night_glow := w.find_child("graphics-distant_horizon_glow", true, false) as CheckBox
	check(adv_dist != null and not adv_dist.visible, "settings search: distance More starts collapsed")
	search_box.text = "Distant horizon night glow"
	search_box.text_changed.emit(search_box.text)
	check(adv_dist.is_visible_in_tree() and more_dist != null and more_dist.text == "Less"
		and night_glow != null and night_glow.is_visible_in_tree() and not ssao.is_visible_in_tree(),
		"settings search: matching a World & models row inside More temporarily expands its drawer")
	var esc_ev := InputEventKey.new()
	esc_ev.keycode = KEY_ESCAPE
	esc_ev.physical_keycode = KEY_ESCAPE
	esc_ev.pressed = true
	var closed_count := [0]
	var on_closed := func() -> void: closed_count[0] = int(closed_count[0]) + 1
	w.closed.connect(on_closed)
	w._unhandled_input(esc_ev)
	check(search_box.text == "" and not adv_dist.visible and not night_glow.is_visible_in_tree()
		and perf_tab.button_pressed and perf_wrap.is_visible_in_tree() and not c_disp.is_visible_in_tree()
		and not c_light.is_visible_in_tree() and int(closed_count[0]) == 0,
		"settings search: first Esc clears the query and restores Performance with its original drawer state")
	search_box.text = "xyznonexistent_setting"
	search_box.text_changed.emit(search_box.text)
	check(empty_lbl.visible and not c_light.visible, "settings search: 0 matches shows empty-state message")
	search_box.text = ""
	search_box.text_changed.emit("")
	w._unhandled_input(esc_ev)
	check(not search_box.visible and int(closed_count[0]) == 0,
		"settings search: Esc on empty open search collapses search box before closing window")
	w._unhandled_input(esc_ev)
	check(int(closed_count[0]) == 1, "settings search: Esc after collapsing search closes window")

	# Controls key search + _capturing guard (Ctrl+F & Esc must go to key capture, not search).
	w.open_tab("Controls")
	await get_tree().process_frame
	search_box.visible = true
	search_box.text = "move up"
	search_box.text_changed.emit("move up")
	var move_btn := w.find_child("controls-move_up-0", true, false) as Button
	var group_move := w.find_child("graphics-cat-controls-group-movement", true, false) as Control
	var group_combat := w.find_child("graphics-cat-controls-group-combat", true, false) as Control
	check(move_btn != null and move_btn.is_visible_in_tree() and group_move != null and group_move.visible
		and (group_combat == null or not group_combat.visible),
		"settings search: Controls tab filters matching action card and hides others")
	var orig_keys: Array = Settings.keys_for("move_up")
	move_btn.pressed.emit()
	check(w._capturing == "move_up/0", "settings search: clicking binding enters capture mode")
	w._input(esc_ev)
	check(w._capturing == "" and search_box.text == "move up",
		"settings search: Esc during keybind capture cancels capture without clearing active search")
	move_btn = w.find_child("controls-move_up-0", true, false) as Button
	check(move_btn != null and move_btn.is_visible_in_tree(),
		"settings search: search filter survives Controls tab rebuild after capture")
	move_btn.pressed.emit()
	w._input(ctrl_f)
	check(w._capturing == "" and not search_box.has_focus(),
		"settings search: Ctrl+F during keybind capture is consumed by capture, not search")
	Settings.bind("move_up", orig_keys)
	w.queue_free()
	await get_tree().process_frame

	# Root search in SettingsList (FrontEnd._show_settings) + index + click-to-jump.
	var idx: Array[Dictionary] = SettingsWindow.collect_search_index()
	var has_graphics := false
	var has_mod_setting := false
	for item in idx:
		var t := str(item.get("tab", ""))
		if t == "Graphics":
			has_graphics = true
		if t == "Mod settings" and str(item.get("control_name", "")) == "mod-f3d-chunks-per-tick":
			has_mod_setting = true
	check(has_graphics and has_mod_setting,
		"settings search: collect_search_index gathers all categories including static Mod settings without RCON")

	var theme_before: Theme = get_tree().root.theme
	var quit_before := get_tree().auto_accept_quit
	var fe: Node = FrontEndScript.new()
	add_child(fe)
	await get_tree().process_frame
	fe._show_main_menu()
	fe._show_settings("")
	await get_tree().process_frame
	var slist := fe._settings as Control
	var rbtn := slist.find_child("SearchButton", true, false) as Button
	var rbox := slist.find_child("SearchBox", true, false) as LineEdit
	var rres := slist.find_child("SettingsRootSearchResults", true, false) as ScrollContainer
	check(rbtn != null and rbox != null and not rbox.visible and rres != null and not rres.visible,
		"settings search: SettingsList has magnifier button and hidden root search results")
	fe._unhandled_input(ctrl_f)
	check(rbox.visible, "settings search: Ctrl+F opens SettingsList root search")
	rbox.text = "ambient occlusion"
	rbox.text_changed.emit("ambient occlusion")
	var hits := rres.find_children("SearchHit_*", "Button", true, false)
	check(rres.visible and not hits.is_empty(),
		"settings search: root search populates grouped results (%d hits)" % hits.size())
	# Preset also mentions ambient occlusion in its tooltip. Select the actual control.
	var occlusion_hit: Button = null
	for hit: Button in hits:
		if hit.text.ends_with("Ambient occlusion"):
			occlusion_hit = hit
			break
	var jumped_page := false
	if occlusion_hit != null:
		occlusion_hit.pressed.emit()
		for _frame in 5:
			await get_tree().process_frame
		var spage := fe._root.find_child("SettingsPage", true, false) as Control
		if spage != null:
			var effects_tab := spage.find_child("graphics-page-effects", true, false) as Button
			var target := spage.find_child("graphics-ssao", true, false) as CheckBox
			jumped_page = not slist.visible and effects_tab != null and effects_tab.button_pressed \
				and target != null and target.is_visible_in_tree()
			var sp_confirm := spage.find_child("Confirm", true, false) as Button
			if sp_confirm != null:
				sp_confirm.pressed.emit()
			else:
				spage.queue_free()
	check(jumped_page, "settings search: root hit opens Lighting & effects with Ambient occlusion visible")
	if fe._settings != null and fe._settings_close.is_valid():
		fe._settings_close.call()
	fe.queue_free()
	await get_tree().process_frame
	await get_tree().process_frame
	get_tree().root.theme = theme_before
	get_tree().auto_accept_quit = quit_before

	# --settings-search=off restores old title bar without magnifier/SearchBox.
	Switches.set_test_args(PackedStringArray(["--settings-search=off"]))
	check(not SettingsWindow.search_enabled(), "settings search: --settings-search=off disables search")
	var w_off: Node = SettingsWindow.new()
	add_child(w_off)
	await get_tree().process_frame
	check(w_off.find_child("SearchButton", true, false) == null and w_off.find_child("SearchBox", true, false) == null,
		"settings search: --settings-search=off omits search button and box")
	w_off.queue_free()
	await get_tree().process_frame
	Switches.reset_cache()

	SettingsWindow.old_graphics_layout_override = prev_g
	SettingsWindow.old_settings_layout_override = prev_s
	SettingsWindow.old_settings_more_override = prev_more


## N7 (owner): add-ons and model packs aren't in Settings: the Settings list has no Add-ons or Model
## packs page and Graphics no Model packs rows; both open from the main menu and the Esc menu, each
## its own window (addons_window.gd keeps every add-on's settings and keys).


func _addons_and_packs_out_of_settings() -> void:
	var w: Node = SettingsWindow.new()
	add_child(w)
	await get_tree().process_frame
	var texts: Array = _texts(w)
	check(w.current_tab() == "Graphics" and w.find_child("graphics-model-packs", true, false) == null
		and w.find_child("graphics-open-models", true, false) == null and not texts.has("Model packs") and not w.has_signal("model_packs_requested"),
		"N7: Settings > Graphics has no Model packs heading or button")
	w.queue_free()
	var fe: Node = FrontEndScript.new()
	add_child(fe)
	await get_tree().process_frame
	fe._show_settings("")
	await get_tree().process_frame
	var list: Node = fe._settings
	var pages: Array = list.find_children("Page*", "Button", true, false).map(func(b: Button) -> String: return b.text) if list != null else []
	check(list != null and pages.has("Graphics") and pages.has("Factorio install") and not pages.has("Add-ons") and not pages.has("Model packs"),
		"N7: the Settings list has no Add-ons or Model packs page: %s" % [pages])
	list.queue_free()
	fe._settings = null
	fe._show_main_menu()
	var addons_main := fe._page.find_child("Add-ons", true, false) as Button
	var packs_main := fe._page.find_child("Modelpacks", true, false) as Button
	check(addons_main != null and packs_main != null, "N7: the main menu has Add-ons and Model packs")
	if addons_main != null and packs_main != null:
		addons_main.pressed.emit()
		check(not fe._overlays.is_empty() and fe._overlays.back().name == "Addons", "the main menu's Add-ons opens the Add-ons window")
		fe._clear_overlays()
		await get_tree().process_frame  # the window gone, so the next takes its name
		packs_main.pressed.emit()
		check(not fe._overlays.is_empty() and fe._overlays.back().name == "ModelPacks", "the main menu's Model packs opens the Model packs window")
		fe._clear_overlays()
		await get_tree().process_frame  # the window gone, so the next takes its name
	# The Esc menu, with a stand-in for main.gd (the game's input switched off while it is open).
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar hud = null\nvar addons = null\nvar world = null\nfunc set_game_input(_on: bool) -> void:\n\tpass\n"
	stand.reload()
	var fake_main: Node = stand.new()
	fe.add_child(fake_main)
	fe.main = fake_main
	fe._toggle_esc_menu()
	var esc: Node = fe._esc_menu
	var addons_esc := esc.find_child("Addons", true, false) as Button if esc != null else null
	var packs_esc := esc.find_child("ModelPacks", true, false) as Button if esc != null else null
	check(addons_esc != null and packs_esc != null and addons_esc.text == "Add-ons" and packs_esc.text == "Model packs",
		"N7: the Esc menu has Add-ons and Model packs")
	if addons_esc != null and packs_esc != null:
		addons_esc.pressed.emit()
		check(not fe._overlays.is_empty() and fe._overlays.back().name == "Addons", "the Esc menu's Add-ons opens the Add-ons window")
		fe._clear_overlays()
		await get_tree().process_frame  # the window gone, so the next takes its name
		packs_esc.pressed.emit()
		check(not fe._overlays.is_empty() and fe._overlays.back().name == "ModelPacks", "the Esc menu's Model packs opens the Model packs window")
		fe._clear_overlays()
		await get_tree().process_frame  # the window gone, so the next takes its name
	fe._close_esc_menu()
	fe.main = null
	fe.queue_free()
	await get_tree().process_frame


## The main menu's backdrop chooser (backdrop_recorder.gd, menu_background.gd, front_end.gd): a
## snapshot recorded from the mock's own messages (MOCK_MENU_WORLD is a recording of them)
## and drawn behind the menu with the camera where it was; the ways back to the built-in world; the
## menus' buttons; the background made again after a Model packs change.


func _load_mods() -> void:
	var root := OS.get_user_data_dir().path_join("ui-test-load-mods")
	_remove_tree(root)
	var data := root.path_join("server-data")
	var mods_dir := data.path_join("mods")
	var mod := func(dir: String, info: Dictionary) -> void:
		DirAccess.make_dir_recursive_absolute(mods_dir.path_join(dir))
		_write(mods_dir.path_join(dir).path_join("info.json"), JSON.stringify(info))
	mod.call("factorio-3d-bridge", {"name": "factorio-3d-bridge", "version": "0.2.2"})
	mod.call("alpha_1.0.0", {"name": "alpha", "version": "1.0.0", "dependencies": ["base >= 2.1", "beta >= 1.0", "+ gamma", "? delta", "(?) space-age"]})
	mod.call("beta_1.0.0", {"name": "beta", "version": "1.0.0"})
	mod.call("beta_1.2.0", {"name": "beta", "version": "1.2.0", "title": "Beta"})
	mod.call("delta_1.0.0", {"name": "delta", "version": "1.0.0"})
	mod.call("clash_1.0.0", {"name": "clash", "version": "1.0.0", "dependencies": ["! space-age"]})
	mod.call("needs-missing_1.0.0", {"name": "needs-missing", "version": "1.0.0", "dependencies": ["nowhere"]})
	mod.call("needs-sa_1.0.0", {"name": "needs-sa", "version": "1.0.0", "dependencies": ["~ space-age >= 2.1"]})
	mod.call("saved_2.0.0", {"name": "saved", "version": "2.0.0", "dependencies": ["! hater"]})
	mod.call("hater_1.0.0", {"name": "hater", "version": "1.0.0"})
	var packer := ZIPPacker.new()
	packer.open(mods_dir.path_join("gamma_0.1.0.zip"))
	packer.start_file("gamma_0.1.0/info.json")
	packer.write_file(JSON.stringify({"name": "gamma", "version": "0.1.0"}).to_utf8_buffer())
	packer.close_file()
	packer.close()
	Settings.set_value("factorio", "server_data", data)

	# A folder from before: its mod-list.json is the last load's --sync-mods (a version on every mod it
	# turned on), so only what was ticked since counts as the player's.
	var list_file := mods_dir.path_join("mod-list.json")
	_write(list_file, JSON.stringify({"mods": [{"name": "base", "enabled": true, "version": "2.1.24"}, {"name": "space-age", "enabled": false},
		{"name": "saved", "enabled": true, "version": "2.0.0"}, {"name": "alpha", "enabled": true}, {"name": "beta", "enabled": false}]}))
	var migrated := ModChoices.states()
	check(migrated == {"alpha": true} and ModChoices.is_on("space-age", migrated) and not ModChoices.is_on("saved", migrated)
		and ModChoices.is_on("base", migrated) and ModChoices.is_on("factorio-3d-bridge", migrated),
		"M5: from a list a load wrote, only the mod ticked since is the player's; the last save's mods and DLC aren't: %s" % [migrated])
	_write(list_file, JSON.stringify({"mods": [{"name": "space-age", "enabled": false}, {"name": "alpha", "enabled": true}, {"name": "beta", "enabled": false}]}))
	check(ModChoices.states() == {"space-age": false, "alpha": true}, "M5: a list only the Mods window wrote is taken as it is: %s" % [ModChoices.states()])
	check(ModChoices.dependencies({"dependencies": ["! Squeak Through", "? x >= 1.0", "(?) y", "~ z", "+ w = 2.0.0", "base"]})
		== [["!", "Squeak Through"], ["?", "x"], ["(?)", "y"], ["~", "z"], ["+", "w"], ["", "base"]] and ModChoices.newer("1.10.0", "1.9.3")
		and ModChoices.highest(["1.0.0", "1.2.0", "0.9.9"]) == "1.2.0", "M5: Factorio's dependency prefixes (2.1's + too) and versions read")

	# The Mods window: one row per mod at its highest version; a change goes to the choices, not to
	# the server's list.
	var list_before := FileAccess.get_file_as_string(list_file)
	var window: Node = ModsWindow.new()
	add_child(window)
	await get_tree().process_frame
	var rows: Array = window._mods.filter(func(m: Dictionary) -> bool: return m["name"] == "beta")
	window.set_enabled("clash", true)
	window.set_enabled("needs-missing", true)
	window.set_enabled("needs-sa", true)
	window.set_enabled("hater", true)
	var chosen := ModChoices.added(ModChoices.states())
	check(rows.size() == 1 and rows[0]["version"] == "1.2.0" and rows[0]["title"] == "Beta" and window._mods.filter(func(m: Dictionary) -> bool: return m["name"] == "alpha")[0]["enabled"] == true
		and chosen == ["alpha", "clash", "hater", "needs-missing", "needs-sa"] and FileAccess.get_file_as_string(list_file) == list_before
		and FileAccess.file_exists(ModChoices.path(data)),
		"M5: the Mods window shows a mod once (its highest version) and keeps its changes as the player's choices, the server's mod-list.json untouched: %s" % [chosen])
	# Hunt: turning a mod on left the mods it needs off (and off, the mods that need it on), unlike Factorio's window.
	var kept_choices := ModChoices.states()
	window._mods = [{"name": "lib", "title": "Lib", "version": "1.0.0", "source": "zip", "enabled": false, "deps": [["", "base"]]},
		{"name": "app", "title": "App", "version": "1.0.0", "source": "zip", "enabled": false, "deps": [["", "base"], ["", "lib"], ["+", "extra"], ["?", "opt"]]},
		{"name": "extra", "title": "Extra", "version": "1.0.0", "source": "zip", "enabled": false, "deps": []},
		{"name": "opt", "title": "Opt", "version": "1.0.0", "source": "zip", "enabled": false, "deps": []},
		{"name": "addon", "title": "Addon", "version": "1.0.0", "source": "zip", "enabled": false, "deps": [["~", "app"]]}]
	window.set_enabled("addon", true)
	var on_now: Array = window._mods.filter(func(m: Dictionary) -> bool: return m["enabled"]).map(func(m: Dictionary) -> String: return m["name"])
	on_now.sort()
	check(on_now == ["addon", "app", "extra", "lib"], "the Mods window: a mod turned on turns on the mods it needs and recommends (not optional ones): %s" % [on_now])
	window.set_enabled("lib", false)
	on_now = window._mods.filter(func(m: Dictionary) -> bool: return m["enabled"]).map(func(m: Dictionary) -> String: return m["name"])
	on_now.sort()
	check(on_now == ["extra"], "the Mods window: a mod turned off turns off the mods that need it, and theirs: %s" % [on_now])
	ModChoices.write(kept_choices)
	window.queue_free()
	var in_game: Node = ModsWindow.new()
	in_game.read_only = true
	add_child(in_game)
	await get_tree().process_frame
	var running_rows: Dictionary = {}
	for m in in_game._mods:
		running_rows[m["name"]] = m["enabled"]
	check(running_rows.get("alpha") == true and running_rows.get("beta") == false and running_rows.get("gamma") == true,
		"M5: in a game the window shows what the server runs (its mod-list.json, a mod it leaves out on): %s" % [running_rows])
	in_game.queue_free()

	# After --sync-mods (the save's mods at their versions): the chosen ones are added, with what they
	# need and recommend; those that would stop the server are left out, named.
	_write(list_file, JSON.stringify({"mods": [{"name": "base", "enabled": true, "version": "2.1.24"}, {"name": "space-age", "enabled": true, "version": "2.1.24"},
		{"name": "saved", "enabled": true, "version": "2.0.0"}, {"name": "alpha", "enabled": false}, {"name": "beta", "enabled": false}, {"name": "factorio-3d-bridge", "enabled": false}]}))
	var launcher := ServerLauncher.new()
	launcher._data = data
	launcher.add_chosen_mods(list_file)
	var after: Dictionary = {}
	for m in JSON.parse_string(FileAccess.get_file_as_string(list_file))["mods"]:
		after[m["name"]] = [m["enabled"], m.get("version", "")]
	check(launcher.added_mods == ["alpha", "beta", "gamma", "needs-sa"]
		and after["alpha"] == [true, ""] and after["beta"] == [true, ""] and after["gamma"] == [true, ""] and after["saved"] == [true, "2.0.0"]
		and after["space-age"] == [true, "2.1.24"] and not after.has("delta") and not after.has("clash") and not after.has("hater"),
		"M5: a loaded save keeps its mods at its versions, and gets the chosen ones with what they need and recommend (not the optional): %s %s" % [launcher.added_mods, after])
	check(launcher.left_out_mods == ["clash: clash can't run with space-age", "hater: saved can't run with hater", "needs-missing: needs nowhere, which isn't in the mods folder"],
		"M5: one that clashes with the save's mods either way, or needs a mod the folder hasn't, is left out and named: %s" % [launcher.left_out_mods])
	# A save without Space Age: a chosen mod that needs it is left out, as Wube's mods follow the save.
	_write(list_file, JSON.stringify({"mods": [{"name": "base", "enabled": true, "version": "2.1.24"}, {"name": "space-age", "enabled": false}]}))
	launcher.add_chosen_mods(list_file)
	check(launcher.left_out_mods.has("needs-sa: needs space-age, which isn't on") and launcher.added_mods.has("clash"),
		"M5: without Space Age in the save, the mod needing it is left out and the one refusing it is added: %s %s" % [launcher.added_mods, launcher.left_out_mods])
	# A new game: Wube's mods and the rest as the Mods window has them, every mod listed.
	var choices := ModChoices.states()
	choices["space-age"] = false
	choices["hater"] = false
	ModChoices.write(choices)
	launcher.write_new_game_mods()
	var fresh: Dictionary = {}
	for m in JSON.parse_string(FileAccess.get_file_as_string(list_file))["mods"]:
		fresh[m["name"]] = m["enabled"]
	check(fresh.get("base") == true and fresh.get("space-age") == false and fresh.get("quality") == true and fresh.get("alpha") == true
		and fresh.get("beta") == true and fresh.get("gamma") == true and fresh.get("clash") == true and fresh.get("delta") == false
		and fresh.get("hater") == false and fresh.get("needs-sa") == false and fresh.get("saved") == false and fresh.get("factorio-3d-bridge") == true
		and MapGen.enabled_mods().get("space-age") == false,
		"M5: a new game gets the Mods window's mods (with what they need) and its Space Age choice; the map generator follows: %s" % [fresh])
	launcher.free()

	# Load game: Sync mods with save (Factorio's words) is a choice beside the save, off each time the
	# page opens, and reaches the launcher; the note says which mods the save gets.
	var saves := root.path_join("saves")
	DirAccess.make_dir_recursive_absolute(saves)
	_write(saves.path_join("world.zip"), "x")
	Settings.set_value("factorio", "saves", saves)
	var stand_in := GDScript.new()
	stand_in.source_code = "extends \"res://scripts/menu/server_launcher.gd\"\nvar calls: Array = []\n" \
		+ "func start(path: String, host := {}, exact_mods := false) -> bool:\n\tcalls.append([path.get_file(), exact_mods])\n\terror = \"stand-in\"\n\treturn false\n"
	stand_in.reload()
	var fe: Node = FrontEndScript.new()
	add_child(fe)
	await get_tree().process_frame
	var fake: Node = stand_in.new()
	fe.add_child(fake)
	fe.launcher = fake
	var notes: Array = []
	for sync in [false, true, false]:
		fe._show_main_menu()  # back out first, as a player does (a second "Worlds" page beside the first would be renamed)
		await get_tree().process_frame
		fe._show_worlds("load")
		var box := fe._page.find_child("SyncMods", true, false) as CheckBox
		var started_off := box != null and not box.button_pressed
		if box != null and sync:
			box.button_pressed = true  # its toggled lays the details out again
			await get_tree().process_frame
		var note := fe._page.find_child("ModsNote", true, false) as Label
		notes.append([started_off, note.text if note != null else ""])
		(fe._page.find_child("Load", true, false) as Button).pressed.emit()
		await get_tree().process_frame
		fe._clear_overlays()
	check(fake.calls == [["world.zip", false], ["world.zip", true], ["world.zip", false]] and notes.all(func(n: Array) -> bool: return n[0])
		and notes[0][1].contains("Mods window: alpha, clash, needs-missing, needs-sa") and notes[1][1].contains("exactly the save's mods"),
		"M5: Load game's Sync mods with save starts off, loads the save with exactly its mods when ticked, and the note names the Mods window's mods otherwise: %s %s" % [fake.calls, notes])
	fe.queue_free()
	Settings.reset_value("factorio", "saves")
	Settings.reset_value("factorio", "server_data")
	_remove_tree(root)


## A downloaded build keeps its saves and server data in Zenith's user folder, so they outlive an
## update (paths.gd); an older build's server/saves and server mods beside the exe come over once.


func _user_data_layout() -> void:
	var root := OS.get_user_data_dir().path_join("ui-test-user-layout")
	_remove_tree(root)
	var install := root.path_join("old-install")
	var user := root.path_join("user")
	for f in ["server/saves/base.zip", "server/saves/Space Age/run.zip", "server/saves/notes.txt",
			"server/data/mods/some-mod_1.0.0.zip", "server/data/mods/mod-list.json", "server/data/zenith-mods.json", "server/data/factorio-current.log"]:
		DirAccess.make_dir_recursive_absolute(install.path_join(f).get_base_dir())
		_write(install.path_join(f), "x")
	var was: Array = [Paths.keep_in_user_data, Paths.user_data_dir, Paths._moved]
	Paths._moved = true  # not this checkout's own server/ folder
	Paths.keep_in_user_data = true
	Paths.user_data_dir = user
	var saves := Paths.saves_dir()
	var data := Paths.server_data_dir()
	Paths.move_from_install(install)
	var copied := FileAccess.file_exists(user.path_join("saves/base.zip")) and FileAccess.file_exists(user.path_join("saves/Space Age/run.zip"))
	var mods := FileAccess.file_exists(user.path_join("server-data/mods/some-mod_1.0.0.zip")) and FileAccess.file_exists(user.path_join("server-data/mods/mod-list.json")) \
		and FileAccess.file_exists(user.path_join("server-data/zenith-mods.json"))
	var left_out := not FileAccess.file_exists(user.path_join("saves/notes.txt")) and not FileAccess.file_exists(user.path_join("server-data/factorio-current.log"))
	# Once there: a newer world in the user folder isn't replaced by the old one again.
	_write(user.path_join("saves/base.zip"), "newer")
	Paths.move_from_install(install)
	var kept := FileAccess.get_file_as_string(user.path_join("saves/base.zip")) == "newer"
	Settings.set_value("factorio", "saves", root.path_join("chosen"))
	var setting_wins := Paths.saves_dir() == root.path_join("chosen")
	Settings.reset_value("factorio", "saves")
	Paths.keep_in_user_data = false
	var checkout := Paths.saves_dir() == Paths.repo_dir().path_join("server/saves") and Paths.server_data_dir() == Paths.repo_dir().path_join("server/data")
	Paths.keep_in_user_data = was[0]
	Paths.user_data_dir = was[1]
	Paths._moved = was[2]
	_remove_tree(root)
	check(saves == user.path_join("saves") and data == user.path_join("server-data") and copied and mods and left_out and kept and setting_wins and checkout,
		"a download keeps saves and server data in the user folder, brings an old install's over once, a setting still wins (%s, %s; copied %s, mods %s, left out %s, kept %s)" % [saves, data, copied, mods, left_out, kept])
	_download_saves_in_checkout()


## A checkout lists a download's saves (the user folder's) beside its own server/saves, loads one
## as a copy, and uses that copy again while it is unchanged (the owner's world from a dev build
## wasn't in the source build's list).


func _download_saves_in_checkout() -> void:
	var root := OS.get_user_data_dir().path_join("ui-test-download-saves")
	_remove_tree(root)
	var user := root.path_join("user")
	var server := root.path_join("server-saves")
	DirAccess.make_dir_recursive_absolute(user.path_join("saves"))
	DirAccess.make_dir_recursive_absolute(server)
	_write(user.path_join("saves/playtest.zip"), "the dev build's world")
	_write(server.path_join("old.zip"), "x")
	var was: Array = [Paths.keep_in_user_data, Paths.user_data_dir]
	Paths.keep_in_user_data = false
	Paths.user_data_dir = user
	Settings.set_value("factorio", "saves", server)
	var sources: Array = Saves.roots().map(func(r: Array) -> String: return str(r[0]))
	var listed := Saves.list().filter(func(s: Dictionary) -> bool: return s["source"] == "zenith").map(func(s: Dictionary) -> String: return str(s["name"]))
	var fe: Node = FrontEndScript.new()
	fe._list_worlds()
	var picked := -1
	for i in fe._saves.size():
		if fe._saves[i]["name"] == "playtest":
			picked = i
	var heading: String = fe._source_heading("zenith")
	fe.free()
	var first := Saves.copy_to_server(user.path_join("saves/playtest.zip"))
	var again := Saves.copy_to_server(user.path_join("saves/playtest.zip"))
	_write(server.path_join("playtest.zip"), "played on since")
	var after_play := Saves.copy_to_server(user.path_join("saves/playtest.zip"))
	var original := FileAccess.get_file_as_string(user.path_join("saves/playtest.zip")) == "the dev build's world"
	# A download itself has no second list, and a checkout whose saves are the user folder's neither.
	Settings.set_value("factorio", "saves", user.path_join("saves"))
	var same_folder := Paths.download_saves_dir()
	Paths.keep_in_user_data = true
	var in_download := Paths.download_saves_dir()
	Settings.reset_value("factorio", "saves")
	Paths.keep_in_user_data = was[0]
	Paths.user_data_dir = was[1]
	_remove_tree(root)
	check(sources.slice(0, 2) == ["server", "zenith"] and listed == ["playtest"] and picked >= 0 and heading.contains("copy")
		and first == server.path_join("playtest.zip") and again == first and after_play == server.path_join("playtest (2).zip")
		and original and same_folder == "" and in_download == "",
		"a checkout lists a download's saves and loads one as a copy, used again while unchanged (%s, %s; %s, %s, %s)" % [sources, listed, first.get_file(), again.get_file(), after_play.get_file()])


## With two Factorio saves folders (a zip install's beside the system's), ".." in a folder of the first goes back to
## the top, not on above the saves folder.
func _two_saves_folders_up() -> void:
	var tmp := OS.get_user_data_dir().path_join("ui-test-two-saves")
	var appdata := tmp.path_join("a-long-name-so-the-main-folder-is-the-longer-one")
	var install := tmp.path_join("i")
	DirAccess.make_dir_recursive_absolute(appdata.path_join("Factorio/saves/Old"))
	DirAccess.make_dir_recursive_absolute(install.path_join("bin/x64"))
	DirAccess.make_dir_recursive_absolute(install.path_join("saves"))
	_write(appdata.path_join("Factorio/saves/Old/beta.zip"), "x")
	_write(install.path_join("bin/x64/factorio.exe"), "")
	_write(install.path_join("config-path.cfg"), "config-path=__PATH__executable__/../../config\nuse-system-read-write-data-directories=false\n")
	Settings.set_value("factorio", "executable", install.path_join("bin/x64/factorio.exe"))
	var was := OS.get_environment("APPDATA")
	OS.set_environment("APPDATA", appdata)
	var fe: Node = FrontEndScript.new()
	fe._list_worlds()
	var folders: Array = fe._saves.filter(func(e: Dictionary) -> bool: return e["source"] == "factorio" and e["name"] == "Old")
	var at_top := false
	if not folders.is_empty():
		fe._open_worlds_folder(folders[0])
		fe._open_worlds_folder(fe._saves[0])  # [..]
		at_top = fe._worlds_dir.is_empty()
	fe.free()
	OS.set_environment("APPDATA", was)
	Settings.reset_value("factorio", "executable")
	check(at_top, "two saves folders: [..] from a folder of the first goes back to the top")


func _issue_folders_and_install() -> void:
	var saves := OS.get_user_data_dir().path_join("ui-test-saves")
	DirAccess.make_dir_recursive_absolute(saves.path_join("Space Age/Older"))
	_write(saves.path_join("top.zip"), "x")
	_write(saves.path_join("Space Age/run.zip"), "x")
	_write(saves.path_join("Space Age/Older/old.zip"), "x")
	Settings.set_value("factorio", "saves", saves)
	var fe: Node = FrontEndScript.new()
	fe._list_worlds()
	var names := func() -> Array: return fe._saves.filter(func(e: Dictionary) -> bool: return e["source"] == "server").map(func(e: Dictionary) -> String: return ("[%s]" if e.get("folder", false) else "%s") % e["name"])
	var top: Array = names.call()
	var folder: Dictionary = fe._saves.filter(func(e: Dictionary) -> bool: return e["name"] == "Space Age")[0]
	fe._open_worlds_folder(folder)
	var inside: Array = names.call()
	var selected_inside: String = str(fe._saves[fe._selected]["name"]) if fe._selected >= 0 else ""
	fe._open_worlds_folder(fe._saves.filter(func(e: Dictionary) -> bool: return e["name"] == "Older")[0])
	var deeper: Array = names.call()
	fe._open_worlds_folder(fe._saves[0])  # [..]
	var up_once: Array = names.call()
	fe._open_worlds_folder(fe._saves[0])
	var at_top: bool = fe._worlds_dir.is_empty()
	fe.free()
	check(top.slice(0, 2) == ["[Space Age]", "top"] and inside == ["[..]", "[Older]", "run"] and selected_inside == "run"
		and deeper == ["[..]", "old"] and up_once == inside and at_top,
		"issue #3: the load screen shows folders, opens them at any depth and goes back up (%s / %s / %s)" % [top, inside, deeper])
	Settings.reset_value("factorio", "saves")
	# #6: a standalone install anywhere (D:/Factorio_2.1 in the report), found from the exe set.
	var install := OS.get_user_data_dir().path_join("ui-test-factorio")
	DirAccess.make_dir_recursive_absolute(install.path_join("bin/x64"))
	DirAccess.make_dir_recursive_absolute(install.path_join("data/base/graphics/icons"))
	_write(install.path_join("bin/x64/factorio.exe"), "")
	Settings.set_value("factorio", "executable", install.path_join("bin/x64/factorio.exe"))
	var found: String = ItemIcons._find_data_dir()
	var folder_ok: bool = Paths.configured_exe() == install.path_join("bin/x64/factorio.exe")
	Settings.set_value("factorio", "executable", install)
	var by_folder: String = ItemIcons._find_data_dir()
	var w: Node = SettingsWindow.new()
	add_child(w)
	await get_tree().process_frame
	w.open_tab("Factorio")
	await get_tree().process_frame
	var graphics := w.find_child("factorio-graphics", true, false) as Label
	var says: String = graphics.text if graphics != null else ""
	w.queue_free()
	Settings.reset_value("factorio", "executable")
	check(found == install.path_join("data") and by_folder == found and folder_ok and Paths.configured_exe() == ""
		and says.begins_with("Restart Zenith"),
		"issue #6: the data folder comes from the factorio.exe (or folder) set in Settings, which says to restart (%s)" % says)
	check(Paths.read_data_dir("/Applications/factorio.app/Contents/MacOS/factorio") == "/Applications/factorio.app/Contents/data"
		and Paths.read_data_dir("D:/Factorio_2.1/bin/x64/factorio.exe") == "D:/Factorio_2.1/data",
		"the install's data folder on macOS (factorio.app/Contents/data) and elsewhere (bin/x64/../../data)")


## A server that doesn't answer in time isn't one without the command: no Lua is sent then, which would end the save's
## achievements. And with a bridge that has no command, not without asking first.
func _mod_setting_answers() -> void:
	var source := GDScript.new()
	source.source_code = "extends RefCounted\nvar last_ok := true\nvar error := \"RCON timed out\"\nvar sent: Array = []\nvar known := \"{}\"\nvar silent := false\nvar held_back := 1\n" \
		+ "func is_open() -> bool:\n\treturn true\nfunc run(_t, cmd: String) -> String:\n\tsent.append(cmd)\n\tlast_ok = not silent\n\tif silent:\n\t\treturn \"\"\n" \
		+ "\tif cmd.begins_with(\"/f3d-setting\"):\n\t\treturn known if cmd == \"/f3d-setting\" or known != \"{}\" else \"\"\n" \
		+ "\tif held_back > 0:\n\t\theld_back -= 1\n\t\treturn \"\"\n\treturn \"changed\" if cmd.contains(\"= {value\") else \"{}\"\n"
	source.reload()
	var lua := func(rc) -> int: return rc.sent.filter(func(c: String) -> bool: return c.begins_with("/sc") or c.begins_with("/c")).size()
	var says := func(w: Node, what: String) -> bool: return _texts(w).any(func(s: String) -> bool: return s.contains(what))
	var wait := func() -> void:
		for _i in 4:
			await get_tree().process_frame
	var w: Node = SettingsWindow.new()
	var rc = source.new()
	w.rcon = rc
	w.start_tab = "Mod settings"
	add_child(w)
	await wait.call()
	rc.silent = true
	w._set_mod_setting("f3d-chunks-per-tick", "3")
	await wait.call()
	check(lua.call(rc) == 0 and says.call(w, "The server didn't answer; the setting wasn't changed."), "a change without an answer: no Lua, and it is said: %s" % [rc.sent])
	w.refresh_current_tab()
	await wait.call()
	check(lua.call(rc) == 0 and says.call(w, "RCON timed out"), "reading without an answer: no Lua either: %s" % [rc.sent])
	w.free()
	# A bridge without the command, in a save that has run no Lua yet.
	w = SettingsWindow.new()
	rc = source.new()
	rc.known = "Unknown command: f3d-setting"
	w.rcon = rc
	w.start_tab = "Mod settings"
	add_child(w)
	await wait.call()
	check(lua.call(rc) == 1 and w.find_child("ReadModSettings", true, false) != null, "no command: reading asks")
	w.refresh_current_tab()
	await wait.call()
	check(lua.call(rc) == 1 and w.find_child("ReadModSettings", true, false) != null, "the page opened again asks again, it doesn't run the Lua that Factorio held back: %s" % [rc.sent])
	w._set_mod_setting("f3d-chunks-per-tick", "3")
	await wait.call()
	var ask := w.find_child("LuaQuestion", true, false)
	check(lua.call(rc) == 1 and ask != null and says.call(ask, "achievements"), "a change asks the same before any Lua: %s" % [rc.sent])
	if ask != null:
		(ask.find_child("No", true, false) as Button).pressed.emit()
		await wait.call()
		check(lua.call(rc) == 1 and w.find_child("LuaQuestion", true, false) == null, "No: nothing is sent")
		w._set_mod_setting("f3d-chunks-per-tick", "3")
		await wait.call()
		rc.held_back = 1
		(w.find_child("LuaQuestion", true, false).find_child("Yes", true, false) as Button).pressed.emit()
		await wait.call()
		check(lua.call(rc) == 3 and str(rc.sent[-1]).contains("f3d-chunks-per-tick") and not says.call(w, "wasn't changed"), "Yes: sent, and once more when Factorio held the first back: %s" % [rc.sent])
		w._set_mod_setting("f3d-chunks-per-tick", "4")
		await wait.call()
		check(lua.call(rc) == 4 and w.find_child("LuaQuestion", true, false) == null, "once Lua has run in the save, it isn't asked again")
	w.free()


## Report a bug: the zip holds system.txt and this run's log, and GitHub's page has the versions and
## the zip's name in its text.


func _bug_report() -> void:
	var path := BugReport.make_bundle()
	var names := PackedStringArray()
	var reader := ZIPReader.new()
	if path != "" and reader.open(path) == OK:
		names = reader.get_files()
		reader.close()
	var url := BugReport.issue_url(path.get_file())
	var body := url.get_slice("body=", 1).uri_decode()
	if path != "":
		DirAccess.remove_absolute(path)
	check("system.txt" in names and "zenith/godot.log" in names and url.begins_with(BugReport.ISSUES + "?labels=bug")
		and body.contains("Zenith " + str(ProjectSettings.get_setting("application/config/version"))) and body.contains(path.get_file()),
		"report a bug: the logs' zip (%s) and GitHub's page with the versions and the zip's name" % ", ".join(names))
	var kept_mod: String = Bridge.mod_version
	Bridge.mod_version = "9.8.7"
	var with_mod := BugReport.system_text(true)
	Bridge.mod_version = ""
	var without_mod := BugReport.system_text(true)
	Bridge.mod_version = kept_mod
	check(with_mod.contains("\nZenith Bridge mod 9.8.7\n") and not without_mod.contains("Bridge mod"),
		"a bug report lists the bridge mod's version once a game has said it")


func _perf_test() -> void:
	var theme_before: Theme = get_tree().root.theme
	var quit_before := get_tree().auto_accept_quit
	var fe: Node = FrontEndScript.new()
	add_child(fe)
	await get_tree().process_frame
	fe._show_main_menu()
	check(fe._page.find_child("Performancetest", true, false) is Button, "the main menu has a Performance test entry")
	fe._show_perf_test()
	var choice: Control = fe._overlays.back() if not fe._overlays.is_empty() else null
	var texts: Array = _texts(choice) if choice != null else []
	check(choice != null and choice.name == "PerfTestChoice" and texts.has("Quick, about 3 minutes")
		and texts.has("Default, about 6 minutes (an estimate)") and texts.has("Extensive, about 17 minutes (an estimate)"),
		"it asks Quick, Default or Extensive, with their times (Default's and Extensive's estimates): %s" % [texts])
	var fake_script := GDScript.new()
	fake_script.source_code = "extends Node\nvar error := \"\"\nvar info := {\"factorio\": \"2.1.24\", \"space_age\": true, \"buildings\": \"2603\"}\nvar tests: Array = []\nvar settings: Array = []\nvar stopped := 0\n" \
		+ "func prepare(say: Callable) -> bool:\n\tsay.call(\"fake\", 0.1)\n\treturn true\n" \
		+ "func run_test(n: int, test: Array, child_settings: Dictionary) -> Dictionary:\n\ttests.append(test.duplicate())\n\tsettings.append(child_settings)\n\tawait get_tree().process_frame\n" \
		+ "\treturn {\"frames\": 1800.0, \"p50\": 8.0 + n, \"p99\": 15.0, \"worst\": 30.0, \"over16\": 3.0, \"over33\": 0.0, \"over50\": 0.0, \"gpu_p50\": 5.0, \"gpu_p99\": 9.0, \"render_cpu_p50\": 2.0, \"process_p50\": 3.0, \"process_p99\": 6.0, \"draw_calls_p50\": 900.0, \"primitives_p50\": 1000000.0, \"bridge_avg\": 3.3, \"bridge_p99\": 4.8, \"bridge_worst\": 6.0, \"ups\": 60.0, \"seconds\": 55.0}\n" \
		+ "func cancel() -> void:\n\tpass\nfunc stop() -> void:\n\tstopped += 1\n"
	fake_script.reload()
	var file := ProjectSettings.globalize_path(PerfTestScript.RESULTS_DIR).path_join("Zenith-perf-%s-%%s.txt" % PerfTestScript.version())
	for mode in ["quick", "default"]:
		var fake := Node.new()
		fake.set_script(fake_script)
		fe.perf_runner = fake
		if fe._overlays.is_empty():
			fe._show_perf_test()
		var button := fe._overlays.back().find_child("Perf" + str(PerfTestScript.MODES[mode][0]), true, false) as Button
		button.pressed.emit()
		var waited := 0
		while fe._perf != null and waited < 600:
			await get_tree().process_frame
			waited += 1
		check(fake.tests == PerfTestScript.PLANS[mode] and fake.stopped == 1,
			"%s runs its tests (%d) and stops the server after: %s" % [mode, PerfTestScript.PLANS[mode].size(), fake.tests])
		var cinematic: Array = fake.settings.map(func(s: Dictionary) -> bool: return s["addons"]["cinematic-shaders"])
		var own := func(s: Dictionary) -> bool:
			var g: Dictionary = s["graphics"]
			return g["shadows"] == "high" and g["vsync"] == false and g["window_mode"] == "borderless" and g["hold_ups"] == false and s["sound"]["master"] == 0.0
		check(fake.settings.all(own) and cinematic == fake.tests.map(func(t: Array) -> bool: return t[0] == "cinematic"),
			"each test gets its own settings: High, full screen, vsync and sound off, the Cinematic shaders only for the Cinematic look")
		var text := FileAccess.get_file_as_string(file % mode)
		var lines := text.split("\n")
		var csv_at := lines.find(",".join(PerfTestScript.CSV_KEYS))
		check(text.begins_with("Zenith performance test\n") and text.contains("Zenith %s, %s mode, run " % [PerfTestScript.version(), mode])
			and text.contains("\nThis PC\n  CPU:      ") and text.contains("\n  RAM:      ") and text.contains("\n  GPU:      ")
			and text.contains("\n  Screen:   ") and text.contains("\n  System:   ") and text.contains("\n  Factorio: 2.1.24 with Space Age\n")
			and text.contains("\nHow it was run\n") and text.contains("base of 2603 buildings") and text.contains("\n| # | Test | Frames | Middle frame |")
			and text.contains("| 1 | Factorio look, High, standing still | 1800 | 8.0 ms | 125 | 15.0 ms |") and text.contains("For the project's tools")
			and csv_at > 0 and lines[csv_at + 1].begins_with("1,factorio,high,stand,1800,8,15,30,")
			and Array(lines.slice(csv_at + 1)).filter(func(l: String) -> bool: return l != "").size() == PerfTestScript.PLANS[mode].size(),
			"the %s results file has the version, mode, the PC, how it ran, a table row and a CSV line per test" % mode)
		var results: Control = fe._overlays.back() if not fe._overlays.is_empty() else null
		var details: Array = results.find_children("*", "Button", true, false).filter(func(b: Button) -> bool: return b.text == "Details") if results != null else []
		check(results != null and results.name == "PerfResults" and details.size() == PerfTestScript.PLANS[mode].size(),
			"the results show in the menu, a line per test")
		if not details.is_empty():
			(details[0] as Button).pressed.emit()
			check(results.find_child("PerfReport", true, false).report_open(), "and Details opens the debug menu's report window for that test")
		fe._clear_overlays()
		DirAccess.remove_absolute(file % mode)
	var last: Dictionary = PerfTestScript._lasts()
	check(last.has("quick") and last.has("default"), "each mode's reports are kept for the next run to compare against")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PerfTestScript.RESULTS_DIR).path_join("last.json"))
	fe.queue_free()
	await get_tree().process_frame
	get_tree().root.theme = theme_before
	get_tree().auto_accept_quit = quit_before


## Plays the windows the way a player would.


## O3: the map view draws the open locomotive's train path and, hovering a train stop, the paths of
## the trains heading there (FFF-403); the minimap the open train's too; `--train-paths=off` none.
func _map_train_paths(ui, view, m) -> void:
	const MapViewScript := preload("res://scripts/ui/factorio/map_view.gd")
	var old_train: Callable = view.open_train
	var old_name: Callable = view.proto_name
	var train_seven := func() -> int: return 7
	var was_ready: bool = Bridge.world_ready
	Bridge.world_ready = true  # the asks wait for the world, as the map's others do
	view.open_train = train_seven
	ui.minimap.open_train = train_seven
	m._train_path_asked = -1000000
	sent()
	view._ask_train_paths()
	var ask := sent_one("train_path")
	check(int(ask.get("id", 0)) == 7 and not ask.has("u"), "O3: a map open with a locomotive's window asks for its train's path: %s" % [ask])
	var si: int = m.shown_surface()
	m.handle({"t": "tpath", "id": 7, "u": 0, "si": si, "l": [[7, 0, 0, 10 * 256, 0, 10 * 256, 10 * 256]]})
	var shown: Array = m.shown_train_paths(7, 0)
	var first_path: PackedVector2Array = shown[0] if shown.size() == 1 else PackedVector2Array()
	check(first_path == PackedVector2Array([Vector2(0, 0), Vector2(10, 0), Vector2(10, 10)]),
		"O3: tpath's points arrive in tiles")
	check(m.shown_train_paths(8, 0).is_empty(), "O3: another train's window: not that path")
	view.centre = Vector2(5, 5)
	view.following = false
	await get_tree().process_frame
	await get_tree().process_frame
	check(view.paths_drawn == 1 and ui.minimap.paths_drawn == 1, "O3: the map view and the minimap draw the path: %d %d" % [view.paths_drawn, ui.minimap.paths_drawn])
	# A hovered train stop: the paths of the trains heading there.
	view.proto_name = func(_id: int) -> String: return "train-stop"
	view._hover_q = 991
	view._on_picked(991, 55, 3, Vector2i(5 * 256, 6 * 256))
	check(view.hover_stop == 55, "O3: the hovered building is a train stop")
	m._stop_paths_asked = -1000000
	sent()
	view._ask_train_paths()
	var stop_ask := sent_one("train_path")
	check(int(stop_ask.get("u", 0)) == 55 and stop_ask.get("x") == 5 * 256 and stop_ask.get("y") == 6 * 256,
		"O3: and asks for the paths of the trains heading there, where it stands: %s" % [stop_ask])
	m.handle({"t": "tpath", "id": 0, "u": 55, "si": si, "l": [[3, 0, 256, 2560, 256], [4, 0, 512, 2560, 512]]})
	check(m.shown_train_paths(7, 55).size() == 3 and m.shown_train_paths(0, 55).size() == 2, "O3: the stop's incoming trains' paths with the open train's")
	view.proto_name = old_name
	view.hover_stop = 0
	MapViewScript.train_paths_on = false
	sent()
	view._ask_train_paths()
	await get_tree().process_frame
	await get_tree().process_frame
	check(sent_one("train_path").is_empty() and view.paths_drawn == 0, "--train-paths=off: no path asked for or drawn on the map")
	MapViewScript.train_paths_on = true
	Bridge.world_ready = was_ready
	view.open_train = old_train
	ui.minimap.open_train = old_train
	await get_tree().process_frame
	await get_tree().process_frame
	check(ui.minimap.paths_drawn == 0, "O3: no locomotive window: no path on the minimap")


## QOL-GAPS M4, M5, M6: the map search (`msearch`: recipe production, resources, tags and train stops, each
## highlighted; a tag on the found machines merged into their row; the list stays open, a result picked turns
## teal), a tag dragged (`tag_move`, the map staying put), the next / previous surface keys (Down / Up) and the
## title bar's back / forward (Alt+Left / Alt+Right, mouse buttons 4 / 5) through the places the map jumped to.
## The owner's ask: wheeling out at the 3D view's farthest zoom does what wheeling in at the map's
## closest zoom does, mirrored (--zoom-out-map): the same orange bar, then the map.
func _zoom_out_map(ui) -> void:
	var args_were := Switches.args()
	Switches.set_test_args(PackedStringArray())
	var auto_was = Settings.get_value("camera", "map_auto_swap")
	Settings.set_value("camera", "map_auto_swap", false)
	var holder := Node3D.new()
	add_child(holder)
	var rig := CameraRig.new()
	holder.add_child(rig)
	var walker := Node3D.new()
	holder.add_child(walker)
	walker.position = Vector3(30, 0, -20)
	rig.target = walker
	var vgs := GDScript.new()
	vgs.source_code = "extends Node\nvar rig\nvar avatar\nvar cursor_item := \"\"\nvar cursor_slot := 0\nvar cursor_tool := \"\"\n"
	vgs.reload()
	var viewer: Node = vgs.new()
	viewer.rig = rig
	viewer.avatar = walker
	var player_was = ui.player
	ui.player = viewer
	if ui.map_view.is_open():
		ui.open_map(false)
	await get_tree().process_frame  # the UI finds the player's rig
	rig.global_position = Vector3(30, 0, -20)
	var bar = ui.get("to_map_bar")
	var bar_value := func() -> float:
		return float(bar.bar.value) if bar != null and bar.bar != null else -1.0
	var bar_shown := func() -> bool:
		return bar != null and bar.visible
	# The character's view at its farthest zoom: one scroll out fills a fifth of the bar, the map stays shut.
	rig._distance_goal = rig.max_distance
	rig.zoom(1.1)
	var one_fifth: bool = not ui.map_view.is_open() and bar_shown.call() and is_equal_approx(bar_value.call(), 100.0 / ui.to_map_bar.scrolls)
	var same_bar: bool = bar != null and bar.get_script() == ui.map_view._enter_3d_panel.get_script() \
		and bar.offset_top == ui.map_view._enter_3d_panel.offset_top
	# Zooming in empties it.
	rig.zoom(0.9)
	var emptied: bool = not bar_shown.call() and is_zero_approx(bar_value.call())
	# Left alone it drains, as the map's does.
	rig._distance_goal = rig.max_distance
	rig.zoom(1.1)
	rig.zoom(1.1)
	if bar != null:
		bar._process(0.5)
		var held := is_equal_approx(bar_value.call(), 200.0 / ui.to_map_bar.scrolls)
		bar._process(1.0)
		emptied = emptied and held and not bar_shown.call()
	check(one_fifth and same_bar and emptied,
		"zoom out at the 3D view's farthest zoom fills the map's orange bar (same bar, place and count), zooming in or waiting empties it: %s %s %s (%.1f)" % [one_fifth, same_bar, emptied, bar_value.call()])
	# Twice the scrolls of the map's zoom-in (owner: "2x as many scrolls"), which keeps its own count.
	var twice: bool = ui.to_map_bar.scrolls == 2 * ui.map_view.ENTER_3D_SCROLLS and ui.map_view._enter_3d_panel.scrolls == ui.map_view.ENTER_3D_SCROLLS
	check(twice, "the zoom-out bar takes %d scrolls, twice the map's %d (the map's zoom-in unchanged)" % [ui.to_map_bar.scrolls, ui.map_view._enter_3d_panel.scrolls])
	# Full after as many scrolls: the map opens on the view at its closest zoom.
	for i in ui.to_map_bar.scrolls - 1:
		rig.zoom(1.1)
	var not_yet: bool = not ui.map_view.is_open()
	rig.zoom(1.1)
	var opened: bool = not_yet and ui.map_view.is_open() and not ui.remote and is_equal_approx(ui.map_view.zoom, ui.map_view.MAX_ZOOM) \
		and ui.map_view.centre.distance_to(Vector2(30, -20)) < 0.6 and not bar_shown.call()
	check(opened, "%d scrolls out at the farthest zoom open the map on the view at its closest zoom (centre %s, zoom %.2f)" % [
		ui.to_map_bar.scrolls, ui.map_view.centre, ui.map_view.zoom])
	ui.open_map(false)
	# The map's remote view (auto-swap off: no hand-off distance) goes back to the map where the view is.
	ui.open_map(true)
	ui.map_view.centre = Vector2(40, 12)
	ui._zoom_into_world(Vector2(40, 12))
	var in_remote: bool = ui.remote and rig.map_handoff_distance == INF
	rig._distance_goal = rig.max_distance
	for i in ui.to_map_bar.scrolls - 1:
		rig.zoom(1.1)
	var still_3d: bool = ui.remote and not ui.map_view.is_open()
	rig.zoom(1.1)
	var back: bool = not ui.remote and ui.map_view.is_open() and ui.map_view.centre.distance_to(Vector2(40, 12)) < 0.01 \
		and is_equal_approx(ui.map_view.zoom, ui.map_view.MAX_ZOOM)
	check(in_remote and still_3d and back, "the map's 3D view zoomed out past its farthest zoom fills the bar, then the map comes back where the view was: %s %s %s" % [in_remote, still_3d, back])
	ui.open_map(false)
	# Auto-swap on: the map at once, as zooming in on the map goes to 3D at once.
	Settings.set_value("camera", "map_auto_swap", true)
	rig._distance_goal = rig.max_distance
	rig.zoom(1.1)
	var at_once: bool = ui.map_view.is_open() and not bar_shown.call()
	ui.open_map(false)
	Settings.set_value("camera", "map_auto_swap", false)
	# Short of the farthest zoom the wheel zooms as before.
	rig._distance_goal = rig.max_distance * 0.5
	rig.zoom(1.1)
	var not_far: bool = not ui.map_view.is_open() and not bar_shown.call() and is_equal_approx(rig._distance_goal, rig.max_distance * 0.55)
	# First person: no bar.
	Switches.set_test_args(PackedStringArray(["--zoom-in-first-person=off"]))
	rig.first_person = true
	rig._distance_goal = rig.max_distance
	for i in ui.to_map_bar.scrolls:
		rig.zoom(1.1)
	var fp_none: bool = not ui.map_view.is_open() and not bar_shown.call()
	rig.first_person = false
	Switches.set_test_args(PackedStringArray())
	# --zoom-out-map=off: the wheel stops at the farthest zoom, as before.
	Switches.set_test_args(PackedStringArray(["--zoom-out-map=off"]))
	rig._distance_goal = rig.max_distance
	for i in ui.to_map_bar.scrolls * 2:
		rig.zoom(1.1)
	var off_stays: bool = not ui.map_view.is_open() and not bar_shown.call() and is_equal_approx(rig._distance_goal, rig.max_distance)
	check(at_once and not_far and fp_none and off_stays,
		"auto-swap on opens the map at once; short of the farthest zoom, first person and --zoom-out-map=off as before: %s %s %s %s" % [at_once, not_far, fp_none, off_stays])
	# --zoom-out-map-scrolls=5 = before (the map's own count).
	var old_bar = ui.to_map_bar.get_script().new()
	check(old_bar.scrolls == 5 and ui.zoom_out_map_scrolls() == 10, "the bar's own count is 5 by default, the zoom-out's 10")
	old_bar.free()
	Switches.set_test_args(PackedStringArray(["--zoom-out-map-scrolls=5"]))
	check(ui.zoom_out_map_scrolls() == 5, "--zoom-out-map-scrolls=5 gives the old count")
	Switches.set_test_args(PackedStringArray())
	# The owner's ask: scrolling in at the closest zoom enters first person the same way, scrolling out leaves it.
	var fp_bar = ui.get("to_fp_bar")
	var fp_value := func() -> float:
		return float(fp_bar.bar.value) if fp_bar != null and fp_bar.bar != null else -1.0
	rig.first_person = false
	rig._distance_goal = rig.MIN_DISTANCE
	rig.zoom(0.9)
	var fp_fifth: bool = fp_bar != null and fp_bar.visible and is_equal_approx(fp_value.call(), 100.0 / fp_bar.scrolls) and not rig.first_person
	rig.zoom(1.1)  # zooming out empties it
	var fp_emptied: bool = not fp_bar.visible and is_zero_approx(fp_value.call())
	check(fp_fifth and fp_emptied, "zooming in at the closest zoom fills the same bar (%d scrolls), zooming out empties it: %s %s" % [fp_bar.scrolls, fp_fifth, fp_emptied])
	rig._distance_goal = rig.MIN_DISTANCE
	for i in fp_bar.scrolls - 1:
		rig.zoom(0.9)
	var fp_not_yet: bool = not rig.first_person
	rig.zoom(0.9)
	var fp_in: bool = rig.first_person and not fp_bar.visible
	check(fp_not_yet and fp_in, "%d scrolls in at the closest zoom enter first person: %s %s" % [fp_bar.scrolls, fp_not_yet, fp_in])
	# In first person the wheel out leaves it the same way, back to the view it came from.
	var dist_before: float = rig._distance_goal
	for i in fp_bar.scrolls - 1:
		rig.zoom(1.1)
	var still_fp: bool = rig.first_person
	rig.zoom(1.1)
	var left: bool = not rig.first_person and is_equal_approx(rig._distance_goal, dist_before)
	check(still_fp and left, "%d scrolls out in first person go back to the view before: %s %s" % [fp_bar.scrolls, still_fp, left])
	# Not in the cinematic view, with an add-on's camera, or the map's remote view; the switch off stays as before.
	rig._distance_goal = rig.MIN_DISTANCE
	rig.in_remote = true
	for i in fp_bar.scrolls:
		rig.zoom(0.9)
	var none_remote: bool = not rig.first_person and not fp_bar.visible
	rig.in_remote = false
	Switches.set_test_args(PackedStringArray(["--zoom-in-first-person=off"]))
	for i in fp_bar.scrolls:
		rig.zoom(0.9)
	var none_off: bool = not rig.first_person and not fp_bar.visible
	Switches.set_test_args(PackedStringArray())
	check(none_remote and none_off, "no first-person bar in the map's remote view or with --zoom-in-first-person=off: %s %s" % [none_remote, none_off])
	Switches.set_test_args(args_were)
	Settings.set_value("camera", "map_auto_swap", auto_was)
	if ui.map_view.is_open():
		ui.open_map(false)
	if ui.remote:
		ui.end_remote_view()
	ui.player = player_was
	if ui._remote_anchor != null and ui._remote_anchor.get_parent() == holder:
		ui._remote_anchor = null  # made under this section's rig: freed with it
	await get_tree().process_frame
	holder.queue_free()


func _map_search_browse(ui) -> void:
	const MapSearchScript := preload("res://scripts/ui/factorio/map_search.gd")
	const MapViewScript := preload("res://scripts/ui/factorio/map_view.gd")
	var m = ui.model
	var view = ui.map_view
	var frame = ui.remote_frame
	ui.close_all()
	m.map_si = 0
	m.set_character_surface(1)
	if not ui.map_open():
		ui.open_map(true)
	await get_tree().process_frame
	var had_surfaces: Array = m.map_surfaces
	var had_tags: Array = m.map_tags
	m.map_surfaces = [{"si": 1, "name": "nauvis", "planet": "nauvis", "platform": "", "pf": 0},
		{"si": 3, "name": "vulcanus", "planet": "vulcanus", "platform": "", "pf": 0},
		{"si": 5, "name": "platform-1", "planet": "", "platform": "Alpha", "pf": 1}]
	m.map_surfaces_changed.emit()
	m.map_tags = [{"id": 11, "position": Vector2(10.5, 10.5), "text": "Gears", "icon_type": "item", "icon_name": "iron-gear-wheel"},
		{"id": 12, "position": Vector2(-40, 30), "text": "iron mine", "icon_type": "", "icon_name": ""}]
	view.following = false
	view.centre = Vector2.ZERO
	view.zoom = 2.0
	view.settings.set_value("map/show_tags", true)
	sent()
	check(MapSearchScript.on and MapViewScript.move_tag_on and MapViewScript.browse_on, "M4, M5, M6 are on by default")

	# M4: the text goes to the bridge with the names it holds in the player's language; the tags are matched at once.
	view.toggle_search()
	view.search_field.text = "Iron"
	view._ask_search()
	var ask := sent_one("msearch")
	check(ask.get("s") == "iron" and ask.get("n") is Array and not ask.has("si") and view.search.searching,
		"M4: the search sends its text (lower case) and the prototype names holding it, on the shown surface: %s" % [ask])
	check(view.search.results.size() == 2 and view.search.results.all(func(r: Dictionary) -> bool: return r["kind"] == "tag"),
		"M4: the tags matching are listed before the bridge answers: %s" % [view.search.results.map(func(r: Dictionary) -> String: return r["label"])])
	m.handle({"t": "msearch", "q": int(ask.get("q", 0)) - 1, "si": 1, "p": [], "res": [], "st": []})
	check(view.search.searching, "M4: an earlier search's answer is ignored")
	m.handle({"t": "msearch", "q": int(ask.get("q", 0)), "si": 1,
		"p": [["iron-gear-wheel", 3712, 2688, 3, [21, 21, 3, 29, 21, 3, 37, 21, 3]], ["iron-plate", 7680, 7680, 1, [60, 60, 2]]],
		"res": [["iron-ore", 13312, 13312, 9, [6, 6, 1, 7, 6, 2]]],
		"st": [["Iron drop", 10240, -5120]]})
	var kinds: Array = view.search.results.map(func(r: Dictionary) -> String: return r["kind"])
	var labels: Array = view.search.results.map(func(r: Dictionary) -> String: return r["label"])
	check(kinds == ["p", "p", "res", "tag", "st"] and labels[0] == "Gears" and labels[3] == "iron mine" and labels[4] == "Iron drop",
		"M4: production, resources, tags, then train stops last; the Gears tag on the gear machines is their row: %s %s" % [kinds, labels])
	check(view.search.results[0]["n"] == 3 and (view.search.results[0]["boxes"] as PackedVector3Array)[1] == Vector3(14.5, 10.5, 3)
		and view.search.results[0]["at"] == Vector2(14.5, 10.5) and MapSearchScript.row_text(view.search.results[0]).contains("3"),
		"M4: a production row: its machines (middles, widths) and how many: %s" % [view.search.results[0]])
	check((view.search.results[2]["cells"] as Array).size() == 2 and (view.search.results[2]["edges"] as PackedVector2Array).size() == 2 * 8,
		"M4: a patch's cells (8 tiles) and its outline round them: %s" % [view.search.results[2]["edges"]])
	check(view._search_list.get_child_count() == 5 and view._search_list.get_child(0) is Button, "M4: a row per result")
	view.zoom = MapViewScript.MIN_ZOOM  # all of them in the test's small window
	view.queue_redraw()
	await get_tree().process_frame
	check(view.search_drawn == 8, "M4: each machine, each cell run, the stop and the tag highlighted on the map: %d" % view.search_drawn)
	view.zoom = 2.0
	view.pick_result(2)
	check(view.centre == Vector2(52, 52) and view.search.selected == 2 and view.search_panel.visible
		and (view._search_list.get_child(2) as Button).theme_type_variation == "FListItemSelected",
		"M4: a result clicked: the map looks at it, it is the teal one, the list stays")
	view.centre = Vector2.ZERO
	m.map_tags.append({"id": 13, "position": Vector2(1, 1), "text": "iron belt", "icon_type": "", "icon_name": ""})
	m.tags_changed.emit()
	check(view.search.results.size() == 6 and view.search.results[3]["label"] == "iron belt",
		"M4: the tags changing list the search again, the bridge's answer kept: %s" % [view.search.results.map(func(r: Dictionary) -> String: return r["label"])])
	m.map_tags.pop_back()
	check(view.escape() and not view.search_panel.visible and view.search.results.is_empty(), "M4: Esc closes the search and its highlights")
	view.queue_redraw()
	await get_tree().process_frame
	check(view.search_drawn == 0, "M4: nothing highlighted once closed")
	key(KEY_F, false, true)
	await get_tree().process_frame
	check(view.search_panel.visible and view.search_field.has_focus(), "M4: Ctrl+F in the remote view opens the map's search")
	view.close_search()

	# M5: a left drag that starts on a tag moves the tag (tag_move), not the map; a click still opens it.
	sent()
	var from: Vector2 = view.tiles_to_screen(Vector2(-40, 30))
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = from
	view._gui_input(press)
	for step in 3:
		var motion := InputEventMouseMotion.new()
		motion.button_mask = MOUSE_BUTTON_MASK_LEFT
		motion.position = from + Vector2(20, 10) * (step + 1)
		motion.relative = Vector2(20, 10)
		view._gui_input(motion)
	var release := press.duplicate() as InputEventMouseButton
	release.pressed = false
	release.position = from + Vector2(60, 30)
	view._gui_input(release)
	var moved := sent_one("tag_move")
	var to: Vector2 = view.screen_to_tiles(from + Vector2(60, 30))
	check(int(moved.get("id", 0)) == 12 and absf(float(moved.get("x", 0)) / 256.0 - to.x) < 0.1 and absf(float(moved.get("y", 0)) / 256.0 - to.y) < 0.1
		and view.centre == Vector2.ZERO and not view.dialog.is_open(),
		"M5: a tag dragged goes where it was let go (tag_move), the map stays, no dialog: %s" % [moved])
	check((m.map_tags[1]["position"] as Vector2).distance_to(to) < 0.1, "M5: it is drawn there until the bridge's tags come")
	MapViewScript.move_tag_on = false
	sent()
	var press_again := press.duplicate() as InputEventMouseButton
	press_again.position = view.tiles_to_screen(m.map_tags[1]["position"])
	view._gui_input(press_again)
	var pan := InputEventMouseMotion.new()
	pan.button_mask = MOUSE_BUTTON_MASK_LEFT
	pan.position = press_again.position + Vector2(40, 0)
	pan.relative = Vector2(40, 0)
	view._gui_input(pan)
	var release_again := press_again.duplicate() as InputEventMouseButton
	release_again.pressed = false
	release_again.position = pan.position
	view._gui_input(release_again)
	check(sent_one("tag_move").is_empty() and view.centre != Vector2.ZERO, "--move-tag=off: a drag from a tag moves the map, as before")
	MapViewScript.move_tag_on = true
	view.centre = Vector2.ZERO

	# M6: Down / Up pick the next / previous surface of the Surfaces panel (round at the ends).
	check(view.surface_order() == [1, 3, 5] and view._browse_key(KEY_DOWN) and view._browse_key(KEY_UP) and not view._browse_key(KEY_S),
		"M6: the surfaces in the panel's order; Down and Up are the surface keys, so they don't move the map")
	view.history.entries.clear()
	view.history.at = -1
	view.history.push(view.place())
	view.centre = Vector2(100, 50)
	key(KEY_DOWN)
	await get_tree().process_frame
	check(m.map_si == 3, "M6: Down shows the next surface (Vulcanus)")
	view._pad_q = -1
	view.centre = Vector2(7, 8)
	view.zoom = 4.0
	key(KEY_UP)
	await get_tree().process_frame
	key(KEY_UP)
	await get_tree().process_frame
	check(m.map_si == 5, "M6: Up the previous, round from the first to the last (the platform)")
	key(KEY_DOWN)
	await get_tree().process_frame
	check(m.map_si == 0 and view.history.entries.size() == 5, "M6: and Down round to the first (the character's): %d places" % view.history.entries.size())
	# Back and forward: the title bar's arrows, Alt+Left / Alt+Right, the mouse's buttons 4 and 5.
	frame._process(0.0)
	var back := frame.title_bar.find_child("Back", true, false) as Button
	var forward := frame.title_bar.find_child("Forward", true, false) as Button
	check(not back.disabled and forward.disabled, "M6: back is on after a jump, forward greyed")
	back.pressed.emit()
	check(m.map_si == 5, "M6: back goes to the surface shown before")
	back.pressed.emit()
	back.pressed.emit()
	check(m.map_si == 3 and view.centre == Vector2(7, 8) and view.zoom == 4.0, "M6: back again to Vulcanus, where the view was left there and its zoom")
	back.pressed.emit()
	check(m.map_si == 0 and view.centre == Vector2(100, 50) and view.zoom == 2.0, "M6: and to the start, where the map had been moved")
	frame._process(0.0)
	check(back.disabled and not forward.disabled, "M6: nothing further back: back greyed, forward on")
	var alt_right := InputEventKey.new()
	alt_right.physical_keycode = KEY_RIGHT
	alt_right.keycode = KEY_RIGHT
	alt_right.alt_pressed = true
	alt_right.pressed = true
	get_viewport().push_input(alt_right)
	await get_tree().process_frame
	check(m.map_si == 3 and view.centre == Vector2(7, 8), "M6: Alt+Right goes forward")
	var x1 := InputEventMouseButton.new()
	x1.button_index = MOUSE_BUTTON_XBUTTON1
	x1.pressed = true
	view._gui_input(x1)
	check(m.map_si == 0, "M6: the mouse's back button goes back")
	view.show_surface(5)
	check(not view.can_browse(1) and view.can_browse(-1), "M6: a new jump drops what was ahead")
	MapViewScript.browse_on = false
	frame._process(0.0)
	sent()
	key(KEY_DOWN)
	await get_tree().process_frame
	check(m.map_si == 5 and not view.browse(-1), "--remote-browse=off: no surface keys, no back")
	MapViewScript.browse_on = true

	view.show_surface(0)
	m.map_surfaces = had_surfaces
	m.map_surfaces_changed.emit()
	m.map_tags = had_tags
	m.tags_changed.emit()
	ui.open_map(false)
	await get_tree().process_frame
	sent()


func _map_disk_cache_resources(ui) -> void:
	const MapDiskCacheScript := preload("res://scripts/ui/factorio/map_disk_cache.gd")
	const SwitchesScript := preload("res://scripts/switches.gd")
	const SafeDeleteScript := preload("res://scripts/safe_delete.gd")
	var test_root := "user://map-cache-ui-test"
	var abs_root := ProjectSettings.globalize_path(test_root)
	if DirAccess.dir_exists_absolute(abs_root) and not SafeDeleteScript.is_link(abs_root):
		SafeDeleteScript.remove_tree(abs_root)

	# 1. Zoom non-degradation: receiving 16x16 (`res=2`) preserves crisp pixels when a coarser (`res=8`)
	# response arrives for the same stamp, and `request_map` sends `h` on zoom-out (`res <= wanted_res`)
	# while omitting `h` on zoom-in (`res > wanted_res`) so coarse tiles upgrade cleanly.
	var m1 := UiModel.new()
	m1.character_si = 1
	var c1 := MapCache.new(m1)
	c1.configure_disk("save-alpha", 1, "gf1", test_root)
	var hi_px: Array = []
	for py in range(16):
		for px in range(16):
			hi_px.append(1 if px == 0 and py == 0 else 0)
	m1.handle({
		"t": "chart", "cx": 0, "cy": 0, "si": 1, "n": 16, "st": 4242,
		"pal": [[20, 40, 60], [240, 200, 40]], "px": hi_px,
		"rc": [
			["iron-ore", 0, 0, 120000, 10, 3, 1024, 1024],
			["iron-ore", 1, 0, 80000, 6, 3, 2560, 1024],
			["crude-oil", 2, 2, 450000, 2, 12, 4608, 4608, 150],
		],
	})
	m1.handle({"t": "chart", "cx": 1, "cy": 0, "si": 1, "n": 4, "st": 9001,
		"pal": [[30, 50, 70]], "px": [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]})
	c1.flush()
	check(int(m1.map_stamp_res.get(1, {}).get(Vector2i(0, 0), 0)) == 2
		and int(m1.map_stamp_res.get(1, {}).get(Vector2i(1, 0), 0)) == 8,
		"stamp resolution stored per chunk: res=2 for (0,0), res=8 for (1,0)")

	# Coarse response matching same stamp must NOT overwrite finer 16x16 pixels.
	m1.handle({"t": "chart", "cx": 0, "cy": 0, "si": 1, "n": 4, "st": 4242,
		"pal": [[99, 99, 99]], "px": [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]})
	c1.flush()
	var p0: Array = c1._pages.get(Vector2i(0, 0), [])
	var page_img: Image = p0[0] if not p0.is_empty() else null
	check(m1.map_chart_preserved and page_img != null and page_img.get_pixel(0, 0).to_rgba32() == Color8(240, 200, 40).to_rgba32()
		and page_img.get_pixel(1, 0).to_rgba32() == Color8(20, 40, 60).to_rgba32(),
		"zoom-out preserves 16x16 cached page pixels without blurring: preserved=%s" % m1.map_chart_preserved)

	# request_map sends `h` at wanted res >= cached res, omits `h` when zooming in past cached res.
	sent()
	m1.request_map(Vector2i(0, 0), Vector2i(1, 0), 8)
	var req_out := sent_one("map")
	var h_out: Array = req_out.get("h", [])
	check(h_out.size() == 2, "zoom-out sends stamps for both res=2 and res=8 chunks: %s" % [h_out])
	sent()
	m1.request_map(Vector2i(0, 0), Vector2i(1, 0), 2)
	var req_in := sent_one("map")
	var h_in: Array = req_in.get("h", [])
	check(h_in.size() == 1 and int(h_in[0][0]) == 0 and int(h_in[0][1]) == 0,
		"zoom-in omits res=8 chunk from h so it upgrades to 16x16: %s" % [h_in])

	# 2. Resource clustering from chart.rc & MapDiskCache flush/reload round-trip.
	var patches1: Array = m1.get_map_resource_patches(1)
	check(patches1.size() == 2, "clustered two resource patches (adjacent iron-ore cells merged + crude-oil): %s" % [patches1])
	var oil_p: Dictionary = patches1[0] if str(patches1[0]["n"]) == "crude-oil" else patches1[1]
	var iron_p: Dictionary = patches1[0] if str(patches1[0]["n"]) == "iron-ore" else patches1[1]
	check(int(iron_p["a"]) == 200000 and int(iron_p["c"]) == 16 and is_equal_approx(float(iron_p["at"].x), 6.25)
		and int(oil_p.get("y", 0)) == 150,
		"clustered patch sums amount/yield and computes weighted centroid: iron=%s oil=%s" % [iron_p, oil_p])

	c1.flush_disk(true)
	check(FileAccess.file_exists(abs_root.path_join("save-alpha/s1/index.bin"))
		and FileAccess.file_exists(abs_root.path_join("save-alpha/s1/p_0_0.bin")),
		"MapDiskCache writes index.bin and page zstd bins to user://map-cache")

	# Simulate fresh join in a brand-new UiModel + MapCache.
	var m2 := UiModel.new()
	m2.character_si = 1
	var c2 := MapCache.new(m2)
	c2.configure_disk("save-alpha", 1, "gf1", test_root)
	var p2: Array = c2._pages.get(Vector2i(0, 0), [])
	var reloaded_img: Image = p2[0] if not p2.is_empty() else null
	var patches2: Array = m2.get_map_resource_patches(1)
	check(c2.is_charted(Vector2i(0, 0)) and reloaded_img != null and p2[1] != null
		and reloaded_img.get_pixel(0, 0).to_rgba32() == Color8(240, 200, 40).to_rgba32()
		and int(m2.map_stamps.get(1, {}).get(Vector2i(0, 0), 0)) == 4242
		and patches2.size() == 2,
		"fresh join immediately loads cached map pixels, texture, stamps, and clustered resource patches from disk")

	# 3. MapView resource labels drawing + hover tooltip + --map-resource-labels=off + --map-disk-cache=off.
	var view = ui.map_view
	var orig_model = view.model
	var orig_cache = view.cache
	view.model = m2
	view.cache = c2
	view.centre = Vector2(10, 10)
	view.following = false
	view.zoom = 2.0
	var was_open: bool = ui.map_open()
	ui.open_map(true)
	view._redraw = true
	view.queue_redraw()
	await get_tree().process_frame
	await get_tree().process_frame
	check(view.resource_labels_drawn == 2, "MapView draws cached resource ore icon+quantity labels: %d" % view.resource_labels_drawn)
	var tip_screen: Vector2 = view.tiles_to_screen(Vector2(4, 4))
	view._hover_name = ""
	view.update_hover_tip_at(tip_screen)
	check(view._tip.visible and view._tip_icon.visible and view._tip_label.text.contains("Iron ore")
		and view._tip_label.text.contains("200k"),
		"hovering a cached patch shows icon + formatted quantity tooltip near cursor: %s" % view._tip_label.text)

	# Switch gate: --map-resource-labels=off hides overlay labels.
	SwitchesScript.set_test_args(PackedStringArray(["--map-resource-labels=off", "--map-disk-cache=off"]))
	check(not MapDiskCacheScript.is_enabled(), "--map-disk-cache=off disables MapDiskCache")
	view._redraw = true
	view.queue_redraw()
	await get_tree().process_frame
	await get_tree().process_frame
	check(view.resource_labels_drawn == 0, "--map-resource-labels=off suppresses map resource labels")
	SwitchesScript.reset_cache()

	# Clean up test cache and restore view state.
	var m_off := UiModel.new()
	m_off.character_si = 1
	var c_off := MapCache.new(m_off)
	SwitchesScript.set_test_args(PackedStringArray(["--map-disk-cache=off"]))
	c_off.configure_disk("save-alpha", 1, "gf1", test_root)
	check(not c_off.is_charted(Vector2i(0, 0)), "configure_disk loads nothing when --map-disk-cache=off")
	SwitchesScript.reset_cache()
	c2._disk_cache.configure("", 0, "", "")
	c1._disk_cache.configure("", 0, "", "")
	view._tip.visible = false
	view.model = orig_model
	view.cache = orig_cache
	ui.open_map(was_open)
	if DirAccess.dir_exists_absolute(abs_root) and not SafeDeleteScript.is_link(abs_root):
		SafeDeleteScript.remove_tree(abs_root)
	await get_tree().process_frame
	sent()


const MapPlannerScript := preload("res://scripts/ui/factorio/map_planner.gd")


## Planning on the map (map_planner.gd): what is held builds and marks where the mouse is on the map, on the surface it
## shows, with the world's own messages; what is drawn of it; and what stays the map's.
func _map_planning(ui, hud) -> void:
	var m = ui.model
	var view = ui.map_view
	var planner = view.planner
	ui.close_all()
	ui.viewing_si = 0
	m.map_si = 0
	m.set_character_surface(1)
	var was := {"surfaces": m.map_surfaces, "eprops": m.eprops, "clipboard": m.clipboard, "player": ui.player, "map_player": view.player,
		"slots": m.main_slots, "had_slots": m.has_slots, "psi": planner.surfaces_ok, "zoom": view.zoom}
	m.map_surfaces = [{"si": 1, "name": "nauvis", "planet": "nauvis", "platform": "", "pf": 0},
		{"si": 2, "name": "vulcanus", "planet": "vulcanus", "platform": "", "pf": 0}]
	m.eprops = {}
	var world := WorldMirror.new()
	world.protos.add_entities([
		[1, "wooden-chest", "container", -0.35, -0.35, 0.35, 0.35, 120, 90, 60, 1, 1],
		[2, "stone-furnace", "furnace", -0.9, -0.9, 0.9, 0.9, 120, 120, 120, 2, 2],
	])
	world.protos.item_places = {"wooden-chest": "wooden-chest", "stone-furnace": "stone-furnace"}
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([70, 2, 10 * 256, 10 * 256, 0])  # a furnace on the tiles 9 and 10, both ways
	var input := PlayerInput.new()
	input.world = world
	input.hud = hud
	add_child(input)  # (its _ready makes it the map's player)
	input.rail_planner._ready()  # (its colours: the world here is in no tree)
	input.set_process(false)
	input.set_process_input(false)
	input.set_process_unhandled_input(false)
	planner._on_welcome({"psi": 1})
	ui.open_map(true)
	view.zoom = 2.0
	var look := func(at: Vector2) -> void:
		view.following = false
		view.centre = at
	var button := func(which: MouseButton, down: bool, at: Vector2, shift := false, ctrl := false) -> void:
		var mb := InputEventMouseButton.new()
		mb.button_index = which
		mb.pressed = down
		mb.shift_pressed = shift
		mb.ctrl_pressed = ctrl
		mb.position = view.tiles_to_screen(at)
		planner.mouse_for_test = at
		if down:
			view._gui_input(mb)
		else:
			input._input(mb)
			view._gui_input(mb)
	var planned := func(t: String) -> Array:
		planner.flush()
		return sent().filter(func(c: Dictionary) -> bool: return c.get("t") == t)
	var near := func(c: Dictionary, key: String, tiles: float) -> bool:
		return c.has(key) and absf(float(c[key]) - tiles * 256.0) <= 2.0

	# The deconstruction tool over land the client never had: an area for the bridge, no entities named.
	look.call(Vector2(1000, -2000))
	var centre: Vector2 = view.centre
	input.hold_tool("decon")
	sent()
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(1000.5, -2000.5))
	planner.mouse_for_test = Vector2(1200.5, -1900.5)
	planner.update(0.016)
	var box = planner._box
	var box_color: Color = planner._box_color
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(1200.5, -1900.5))
	var marks: Array = planned.call("decon")
	check(marks.size() == 1 and int(marks[0].get("i", -1)) == 0 and int(marks[0].get("cancel", -1)) == 0 and int(marks[0].get("si", 0)) == 1
		and near.call(marks[0], "x1", 1000.5) and near.call(marks[0], "y1", -2000.5) and near.call(marks[0], "x2", 1200.5) and near.call(marks[0], "y2", -1900.5),
		"map planning: Alt+D and a drag on the map marks that area on the map's surface: %s" % [marks])
	check(box is Rect2 and (box as Rect2).size.is_equal_approx(Vector2(200, 100)) and box_color == PlayerInput.SELECT_COLORS["decon"],
		"map planning: the box is drawn in the tool's colour: %s %s" % [box, box_color])
	check(view.centre == centre and not view.dialog.is_open() and planner.pressing == MOUSE_BUTTON_NONE and not input._lmb_down
		and input.ground == Vector2.ZERO and not input.has_ground and not ui.remote and Bridge.plan_si == 0,
		"map planning: the map stays put under the drag, and the world's own cursor is as it was")
	# Begun with Ctrl+Shift, Ctrl let go first: still super-forced, and the box in the marking colour, as in the world.
	var shift_key := func(down: bool) -> void:
		var key := InputEventKey.new()
		key.keycode = KEY_SHIFT
		key.physical_keycode = KEY_SHIFT
		key.pressed = down
		Input.parse_input_event(key)
		Input.flush_buffered_events()
	shift_key.call(true)
	var shift_boxes: Array = []
	var shift_marks: Array = []
	for ctrl: bool in [true, false]:
		button.call(MOUSE_BUTTON_LEFT, true, Vector2(1000.5, -2000.5), true, ctrl)
		planner.mouse_for_test = Vector2(1010.5, -1990.5)
		planner.update(0.016)
		shift_boxes.append(planner._box_color)
		button.call(MOUSE_BUTTON_LEFT, false, Vector2(1010.5, -1990.5))
		shift_marks.append_array(planned.call("decon").map(func(c: Dictionary) -> Array: return [int(c.get("cancel", -1)), int(c.get("sf", 0))]))
	shift_key.call(false)
	check(shift_boxes == [PlayerInput.SELECT_COLORS["decon"], PlayerInput.SELECT_COLORS["decon_alt"]] and shift_marks == [[0, 1], [1, 0]],
		"map planning: a drag begun with Ctrl+Shift marks super-forced in its colour, with Shift alone cancels: %s %s" % [shift_boxes, shift_marks])
	# Another surface: its index goes along; a bridge without `psi` is never asked to mark the wrong one.
	view.show_surface(2)
	look.call(Vector2.ZERO)
	sent()
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(3, 3))
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(8, 9))
	var there: Array = planned.call("decon")
	planner._on_welcome({})
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(3, 3))
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(8, 9))
	var old_there: Array = planned.call("decon")
	view.show_surface(1)
	look.call(Vector2.ZERO)
	sent()
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(3, 3))
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(8, 9))
	var old_here: Array = planned.call("decon")
	planner._on_welcome({"psi": 1})
	check(there.size() == 1 and int(there[0].get("si", 0)) == 2 and old_there.is_empty() and old_here.size() == 1 and not old_here[0].has("si"),
		"map planning: another surface by its index, refused with an older bridge, whose own surface still works: %s %s %s" % [there, old_there, old_here])
	# The map closed in the middle of a drag: nothing is marked when the button comes up.
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(3, 3))
	ui.open_map(false)
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(8, 9))
	check(planned.call("decon").is_empty() and not input._lmb_down, "map planning: closing the map drops the drag")
	ui.open_map(true)
	view.zoom = 2.0
	look.call(Vector2.ZERO)
	# A right click puts the tool away; then the map is the map's again.
	button.call(MOUSE_BUTTON_RIGHT, true, Vector2(3, 3))
	button.call(MOUSE_BUTTON_RIGHT, false, Vector2(3, 3))
	check(input.cursor_tool == "" and input.cursor_item == "" and planned.call("unghost").is_empty() and not planner.holds(),
		"map planning: a right click puts the tool away and is not the map's")
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(3, 3))
	check(view._dragging, "map planning: with nothing held the left button moves the map")
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(3, 3))
	# An item that builds: ghosts only, whatever the character holds and wherever it stands.
	look.call(Vector2(-500, 500))
	input.hold("wooden-chest")
	sent()
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(-500.5, 500.5))
	planner.update(0.016)
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(-500.5, 500.5))
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(-498.5, 500.5), true)
	planner.update(0.016)
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(-498.5, 500.5))
	var built: Array = planned.call("build")
	check(built.size() == 2 and built.all(func(c: Dictionary) -> bool: return int(c.get("ghost", 0)) == 1 and int(c.get("si", 0)) == 1)
		and near.call(built[0], "x", -500.5) and near.call(built[0], "y", 500.5) and not built[0].has("bm") and int(built[1].get("bm", 0)) == 1,
		"map planning: a click places a ghost there, Shift+click a forced one: %s" % [built])
	check(built[0].has("st") and built[1].has("st") and int(built[0]["st"]) != int(built[1]["st"]), "map planning: each drag of ghosts has its number, for one undo")
	# A long line drawn in one pull: sent a few a frame, to its end also when the map closes meanwhile.
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(-500.5, 500.5))
	planner.update(0.016)
	planner.mouse_for_test = Vector2(-460.5, 500.5)
	planner.update(0.016)
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(-460.5, 500.5))
	var at_once: int = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "build").size()
	ui.open_map(false)
	for i in 12:
		await get_tree().process_frame
	var line: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "build")
	check(at_once <= planner.SENDS_PER_FRAME and at_once + line.size() == 41 and line.all(func(c: Dictionary) -> bool:
			return int(c.get("si", 0)) == 1 and int(c.get("st", 0)) == int(line[0]["st"])),
		"map planning: a line of 41 goes out a few a frame, all of it though the map was closed, one number: %d then %d" % [at_once, line.size()])
	ui.open_map(true)
	view.zoom = 2.0
	look.call(Vector2(-500, 500))
	# A second button in the middle of a drag is nothing; the first one's release still ends it.
	input.hold_tool("decon")
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(-500.5, 500.5))
	button.call(MOUSE_BUTTON_RIGHT, true, Vector2(-490.5, 500.5))
	button.call(MOUSE_BUTTON_RIGHT, false, Vector2(-490.5, 500.5))
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(-480.5, 510.5))
	check(planned.call("decon").size() == 1 and planner.pressing == MOUSE_BUTTON_NONE, "map planning: a right click in the middle of a drag changes nothing")
	# Rails where no world is loaded: refused, not a lone rail beside a track nobody knows of here.
	var had_rail = m.item_uses.get("rail")
	m.item_uses["rail"] = {"r": ["rail-support", 1]}
	input.hold("rail")
	sent()
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(-500.5, 500.5))
	planner.update(0.016)
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(-500.5, 500.5))
	check(planned.call("build").is_empty() and planner.pressing == MOUSE_BUTTON_NONE, "map planning: no rail path where the rails aren't known")
	# With Shift the path joins the elevated rail under the mouse, over a ramp, as in the world; without it it stays below.
	world.protos.add_entities([[8, "elevated-straight-rail", "elevated-straight-rail", -1, -1, 1, 1, 0, 0, 0, 2, 2]])
	world._add([71, 8, 25 * 256, 9 * 256, 0])  # its southern end at (25, 10)
	look.call(Vector2(25, 30))
	input.rail_planner.anchor = {"pos": Vector2i(25, 60), "dir": 0, "layer": 0}
	planner.mouse_for_test = Vector2(25.3, 10.2)
	planner.update(0.016)
	var below: Dictionary = input.rail_planner.path_end.duplicate()
	shift_key.call(true)
	planner.update(0.016)
	var above: Dictionary = input.rail_planner.path_end.duplicate()
	var drawn_rails: int = planner._rails.size()
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(25.3, 10.2), true)
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(25.3, 10.2))
	shift_key.call(false)
	var laid: Array = planned.call("rails")
	check(int(below.get("layer", -1)) == 0 and above == {"pos": Vector2i(25, 10), "dir": 0, "layer": 1} and drawn_rails > 0,
		"map planning: Shift leads a rail path up onto the elevated rail there: %s, without %s" % [above, below])
	check(laid.size() == 1 and int(laid[0].get("ghost", 0)) == 1 and int(laid[0].get("si", 0)) == 1
		and (laid[0]["l"] as Array).filter(func(p: Array) -> bool: return str(p[0]) == "rail-ramp").size() == 1,
		"map planning: and a click plans it, its ramp too: %s" % [laid])
	input.rail_planner.clear()
	look.call(Vector2(-500, 500))
	if had_rail == null:
		m.item_uses.erase("rail")
	else:
		m.item_uses["rail"] = had_rail
	# A blueprint: two chests, drawn where they go, red over the furnace the client knows of, turned with R.
	var pl = ui.planners
	m.set_inventory_slots([["blueprint", 1]], 80)
	input.hold("blueprint", 1)
	pl.held_slot = 1
	pl.held_record = {"blueprint": {"item": "blueprint", "version": 562954249961473, "entities": [
		{"entity_number": 1, "name": "wooden-chest", "position": {"x": 0.5, "y": 0.5}},
		{"entity_number": 2, "name": "wooden-chest", "position": {"x": 2.5, "y": 0.5}}]}}
	input.build_dir = 0
	look.call(Vector2.ZERO)
	planner.mouse_for_test = Vector2(10.3, 10.7)
	var settle := func() -> Array:
		for i in 60:
			planner.update(0.016)
			if planner._preview != null and planner._preview.settled() and not planner.drawn_items().is_empty():
				break
			await get_tree().process_frame
		return planner.drawn_items()
	var flat: Array = await settle.call()
	check(flat == [[Vector2(9.5, 10.5), Vector2.ONE, true], [Vector2(11.5, 10.5), Vector2.ONE, false]],
		"map planning: a held blueprint's entities on their tiles, red over the furnace: %s" % [flat])
	check(planner._preview.multimesh_of(null) == null and planner._preview.get_child_count() == 0, "map planning: without reading a model")
	await get_tree().process_frame
	await get_tree().process_frame
	check(int(planner.shown.get("items", 0)) == 2, "map planning: and drawn on the map: %s" % [planner.shown])
	input._rotate(false)
	var turned: Array = await settle.call()
	check(turned.map(func(e: Array) -> Vector2: return e[0]) == [Vector2(10.5, 9.5), Vector2(10.5, 11.5)],
		"map planning: R turns it: %s" % [turned])
	sent()
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(10.3, 10.7), true)
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(10.3, 10.7))
	var placed: Array = planned.call("blueprint")
	check(placed.size() == 1 and int(placed[0].get("bm", -1)) == 1 and int(placed[0].get("d", -1)) == 4 and int(placed[0].get("si", 0)) == 1
		and int(placed[0].get("x", 0)) == 2688 and int(placed[0].get("y", 0)) == 2688,
		"map planning: Shift+click places it forced, turned, where it is drawn: %s" % [placed])
	# Dragged, it is placed again each length (3 x 1 here, turned back), all under one number.
	input.build_dir = 0
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(10.3, 20.5))
	planner.mouse_for_test = Vector2(16.4, 20.5)
	planner.update(0.016)
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(16.4, 20.5))
	var row: Array = planned.call("blueprint")
	check(row.size() == 3 and row.all(func(c: Dictionary) -> bool: return int(c.get("st", 0)) == int(row[0]["st"])) and int(row[0]["st"]) != int(placed[0]["st"]),
		"map planning: a blueprint's drag is one undo entry: %s" % [row])
	# On another surface nothing of the world here is in the way.
	view.show_surface(2)
	look.call(Vector2.ZERO)
	input.build_dir = 0
	planner.mouse_for_test = Vector2(10.3, 10.7)
	var other: Array = await settle.call()
	check(other.size() == 2 and not bool(other[0][2]) and world.chunks.size() == 1, "map planning: another surface's ground isn't this one's: %s" % [other])
	view.show_surface(1)
	# In first person the crosshair aims at nothing while the map covers the world: a press on the map builds only there.
	var vp := SubViewport.new()
	vp.size = Vector2i(640, 360)
	add_child(vp)
	var rig := CameraRig.new()
	vp.add_child(rig)
	await get_tree().process_frame  # (its default view's deferred toggles)
	rig.set_process(false)
	if not rig.first_person:
		rig.toggle_first_person()
	rig.global_position = Vector3(16, 0, 16)
	rig._look_yaw = 0.0
	rig._look_pitch = 30.0  # degrees down, at the ground
	rig._process(0.0)
	input.rig = rig
	sent()
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(100.3, 100.7))
	planner.flush()
	sent()
	input._update_ground()
	var aimed: bool = input.has_ground
	input._update_building(0.016)
	input._update_blueprint_drag()
	var strays: Array = sent()
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(100.3, 100.7))
	ui.open_map(false)
	input._update_ground()
	var aims_again: bool = input.has_ground
	ui.open_map(true)
	view.zoom = 2.0
	input.rig = null
	input.has_ground = false
	vp.queue_free()
	check(not aimed and strays.is_empty() and aims_again, "map planning: in first person nothing of a press on the map lands in the world: %s %s %s" % [aimed, aims_again, strays])
	# The clipboard.
	m.clipboard = [{"p": 1, "at": Vector2.ZERO, "d": 0}]
	input.hold_tool("paste")
	look.call(Vector2(300, 300))
	sent()
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(300.5, 301.5))
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(300.5, 301.5))
	var pasted: Array = planned.call("paste")
	check(pasted.size() == 1 and near.call(pasted[0], "x", 300.5) and near.call(pasted[0], "y", 301.5) and int(pasted[0].get("si", 0)) == 1,
		"map planning: a click pastes the clipboard there: %s" % [pasted])
	# Undo: what was mined comes back and can be mined again; a big area's entry is told again when it is done.
	input._undo.clear()
	input._redo.clear()
	input._remember({"do": "build", "item": "wooden-chest", "x": 1.5, "y": 1.5, "d": 0})
	input._remember({"do": "mine", "item": "wooden-chest", "x": 3.5, "y": 3.5, "d": 0})
	sent()
	input.undo()
	var put_back := sent_one("build")
	check(int(put_back.get("ghost", 0)) == 1 and not put_back.has("st") and input._redo.size() == 1 and input._undo.size() == 1,
		"Ctrl+Z after mining puts a ghost back that is no undo entry of its own, so the redo stays: %s" % [put_back])
	input.redo()
	check(input._redo.is_empty() and input._undo.size() == 2 and sent_one("decon").get("nh") == 1.0, "Ctrl+Y mines it again")
	input._undo.clear()
	var kept := func() -> Array: return input._undo.map(func(a: Dictionary) -> int: return int(a.get("h", 0)))
	m.handle({"t": "hist", "h": 7001, "what": "deconstruction", "n": 0})
	m.handle({"t": "hist", "h": 7002, "what": "blueprint", "n": 1})
	m.handle({"t": "hist", "h": 7002, "what": "blueprint", "n": 2, "again": 1})
	m.handle({"t": "hist", "h": 7001, "what": "deconstruction", "n": 400, "again": 1})
	check(kept.call() == [7001, 7002] and int(m.planners.history_info[7001]["n"]) == 400, "a drag that ends after something newer stays where it was in the undo list: %s" % [kept.call()])
	m.handle({"t": "hist", "h": 7003, "what": "deconstruction", "n": 0})
	m.handle({"t": "hist", "h": 7003, "what": "deconstruction", "n": 0, "again": 1})
	check(kept.call() == [7001, 7002], "and one that held nothing goes again: %s" % [kept.call()])
	input.undo()
	m.handle({"t": "hist", "h": 7004, "what": "deconstruction", "n": 0})
	var redo_gone: bool = input._redo.is_empty()
	m.handle({"t": "hist", "h": 7004, "what": "deconstruction", "n": 0, "again": 1})
	check(redo_gone and input._redo.size() == 1 and kept.call() == [7001], "with what could be redone before it back in its place: %s" % [input._redo])
	# Another save counts its entries from 1 again.
	var save_was: String = Bridge.save_id
	Bridge.save_id = "another save"
	input._undo.clear()
	m.handle({"t": "hist", "h": 1, "what": "deconstruction", "n": 1})
	Bridge.save_id = save_was
	check(kept.call() == [1], "another save's first entry is new, though its number is lower: %s" % [kept.call()])
	input._undo.clear()
	input._redo.clear()
	check(PlayerInput.alt_select("decon", true, false) and not PlayerInput.alt_select("decon", true, true) and PlayerInput.alt_select("copy", true, true),
		"Shift+drag cancels marks, Ctrl+Shift+drag with a deconstruction planner marks")
	# --map-planning=old.
	MapPlannerScript.on = false
	input.hold_tool("decon")
	sent()
	button.call(MOUSE_BUTTON_LEFT, true, Vector2(300, 300))
	var moves: bool = view._dragging
	button.call(MOUSE_BUTTON_LEFT, false, Vector2(300, 300))
	check(moves and planned.call("decon").is_empty(), "--map-planning=old: the left button moves the map whatever is held")
	MapPlannerScript.on = true

	input.hold("")
	planner.mouse_for_test = Vector2.INF
	planner.surfaces_ok = was["psi"]
	planner._preview.free()  # (it listens to this test's world)
	planner._preview = null
	view.show_surface(1)
	view.zoom = was["zoom"]
	view.following = true
	ui.open_map(false)
	ui.player = was["player"]
	view.player = was["map_player"]
	m.map_surfaces = was["surfaces"]
	m.eprops = was["eprops"]
	m.clipboard = was["clipboard"]
	m.main_slots = was["slots"]
	m.has_slots = was["had_slots"]
	input.free()
	world.free()
	await get_tree().process_frame
	sent()
