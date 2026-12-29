extends "res://tests/ui_test_base.gd"
## UI test sections: backdrop.

func _menu_backdrop() -> void:
	var cam_was := get_viewport().get_camera_3d()
	var file := "user://ui-test-backdrop.json.gz"
	var list_was := _backdrop_list_folder("user://ui-test-backdrops")
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(MOCK_MENU_WORLD))
	var source: Array = parsed["messages"]
	var view := Transform3D(Basis(Vector3.UP, 0.6) * Basis(Vector3.RIGHT, -0.8), Vector3(20.0, 30.0, 40.0))
	var cam := Camera3D.new()
	cam.fov = 40.0
	add_child(cam)
	cam.global_transform = view
	var camera: Dictionary = BackdropRecorderScript.camera_dict(cam)
	cam.queue_free()
	var rec: Node = BackdropRecorderScript.new()
	rec.path = file
	add_child(rec)
	rec.set_process(false)
	var outcome: Array = []
	rec.done.connect(func(p: String) -> void: outcome.append(p))
	rec.failed.connect(func(r: String) -> void: outcome.append("failed: " + r))
	check(not rec.record(Vector2(16, 16), camera), "backdrop: nothing to record before the handshake's prototypes")
	DirAccess.remove_absolute(file)
	_feed_backdrop(rec, source, true)
	Bridge.capture.clear()
	check(rec.record(Vector2(16, 16), camera, {"save": "ui-test-save", "puppet": 900}), "backdrop: a recording starts")
	var asked: Array = Bridge.capture.map(func(t: String) -> Variant: return JSON.parse_string(t)).filter(func(m: Variant) -> bool: return m is Dictionary and m.get("t") == "resync")
	check(asked.size() == 1 and int(asked[0].get("full", 1)) == 0 and not asked[0].has("c"),
		"backdrop: it asks for every chunk again (resync full 0): %s" % [Bridge.capture])
	# A chunk out of the square, and its entities, come too.
	rec.on_message({"t": "chunk", "cx": 6, "cy": 6, "parts": 1, "tiles": [], "k": 1})
	rec.on_message({"t": "ents", "cx": 6, "cy": 6, "part": 1, "parts": 1, "e": [], "k": 1})
	_feed_backdrop(rec, source, false)
	check(outcome == [file], "backdrop: recorded once the square's chunks are in and its seconds are up: %s" % [outcome])
	var snap: Dictionary = BackdropRecorderScript.read(file)
	var messages: Array = snap.get("messages", [])
	var kinds := {}
	var chunks: Array = []
	var puppet_seen := false
	var dts: Array = []
	for m: Dictionary in messages:
		var t := str(m.get("t"))
		kinds[t] = int(kinds.get(t, 0)) + 1
		if t == "chunk":
			chunks.append(Vector2i(int(m["cx"]), int(m["cy"])))
		if t == "mv":
			for r in m.get("l", []):
				puppet_seen = puppet_seen or int(r[0]) == 900
		dts.append(float(m.get("dt", -1.0)))
	var sorted := dts.duplicate()
	sorted.sort()
	var raw := JSON.stringify(snap).length()
	print("backdrop: the mock's snapshot: %d messages, %d KB raw, %d KB in the file, kinds %s" % [messages.size(), raw / 1024,
		FileAccess.open(file, FileAccess.READ).get_length() / 1024, kinds])
	check(int(snap.get("v", 0)) == 1 and str(snap.get("save")) == "ui-test-save" and int(snap.get("puppet", 0)) == 900
		and snap.get("center") == [16.0, 16.0] and (snap.get("camera", {}) as Dictionary).get("fov") == 40.0,
		"backdrop: the file has its version, save, puppet, centre and camera")
	var in_square: bool = chunks.all(func(c: Vector2i) -> bool: return absi(c.x) <= 2 and absi(c.y) <= 2)
	check(chunks.size() == 25 and in_square and int(kinds.get("ents", 0)) == 36, "backdrop: only the square's 25 chunks and their entities are kept: %d chunks" % chunks.size())
	check(int(kinds.get("protos", 0)) == 3 and int(kinds.get("iprotos", 0)) == 2 and kinds.has("tprotos") and kinds.has("fprotos"),
		"backdrop: the handshake's prototypes are in it")
	check(int(kinds.get("mv", 0)) > 100 and not puppet_seen and kinds.has("bs") and kinds.has("ih") and not kinds.has("fl"),
		"backdrop: the live updates are kept, the player's own character left out of the movers")
	check(dts == sorted and float(dts[-1]) > 5.0 and float(dts[-1]) <= BackdropRecorderScript.LIVE_SECONDS + 0.01,
		"backdrop: the messages' dt rises over the recorded seconds: last %.2f" % float(dts[-1]))
	var again := "user://ui-test-backdrop-2.json.gz"
	check(BackdropRecorderScript.write(again, snap) and JSON.stringify(BackdropRecorderScript.read(again)) == JSON.stringify(snap)
		and not FileAccess.file_exists(again + ".tmp"), "backdrop: write and read give the snapshot back the same")
	# Written again over the file with a .tmp left from an earlier run (an old client killed mid-write), the JSON
	# given made already (_finish's way): the new snapshot read back, the old .tmp gone (testing agent, the second recording).
	var stale := FileAccess.open(again + ".tmp", FileAccess.WRITE)
	stale.store_string("not gzip: left over")
	stale.close()
	var snap2 := snap.duplicate()
	snap2["save"] = "second"
	check(BackdropRecorderScript.write(again, snap2, JSON.stringify(snap2)) and str(BackdropRecorderScript.read(again).get("save")) == "second"
		and not FileAccess.file_exists(again + ".tmp"), "backdrop: a second write over the file and a stale .tmp gives the new snapshot, no .tmp left")
	DirAccess.remove_absolute(again)
	var dm: Dictionary = BackdropRecorderScript.without_unit({"t": "mv", "z": 1, "l": [[5, 1, 100, 100], [895, 0, 10, 10], [1, 2, 0, 0, 7]]}, 900)
	check(dm.get("l") == [[5, 1, 100, 100], [901, 3, 110, 110, 7]] and not dm.has("z"),
		"backdrop: a delta-coded mv without the character is written out plain: %s" % [dm.get("l")])
	# The menu draws it, the camera at the saved view.
	var path_was: String = MenuBackgroundScript.snapshot_path
	MenuBackgroundScript.snapshot_path = file
	Settings.set_value("interface", "backdrop", "snapshot")
	var bg: Node = MenuBackgroundScript.new()
	add_child(bg)
	check(bg.source == "snapshot" and bg.world.entities.size() > 50 and bg.camera.global_transform.is_equal_approx(view)
		and bg._movers.puppet_unit == 900 and is_equal_approx(bg.camera.fov, 40.0),
		"backdrop: the menu draws the snapshot (%d entities) from the saved view" % bg.world.entities.size())
	# lighting-fixes step 6: lit as a game at noon under the Factorio look (looks.gd noon_rig), not its own light.
	var bg_suns: Array = bg.find_children("*", "DirectionalLight3D", false, false)
	var bg_rig := LooksScript.noon_rig()
	var bg_env: Environment = bg._env
	var bg_fill: DirectionalLight3D = bg._fill
	check(bg_suns.size() == 2 and (bg_suns[0] as DirectionalLight3D).rotation_degrees.is_equal_approx(bg_rig["sun_rotation"])
		and bg_fill != null and is_equal_approx(bg_fill.light_energy, float(bg_rig["fill_light"])) and (bg_fill.light_cull_mask & Visuals.GROUND_LAYER) == 0
		and bg_env.ambient_light_source == Environment.AMBIENT_SOURCE_SKY and bg_env.tonemap_mode == int(bg_rig["tonemap"])
		and bg_env.sky != null and float((bg_env.sky.sky_material as ShaderMaterial).get_shader_parameter("env_on")) > 0.5,
		"backdrop: lit as a game at noon (the Factorio look's sun and fill light, the sky cubemap's environment, its tonemapping)")
	remove_child(bg)
	bg.queue_free()
	# The built-in world (the owner's snapshot, from its saved view): the setting, --menu-backdrop=default,
	# a missing file, a broken file.
	var shipped: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(MenuBackgroundScript.DATA))
	var shipped_view = BackdropRecorderScript.camera_transform(shipped.get("camera"))
	var builtin := func(why: String) -> void:
		var b: Node = MenuBackgroundScript.new()
		add_child(b)
		check(b.source == "default" and b.world.entities.size() > 50 and shipped_view != null and b._view == shipped_view
			and b.camera.global_transform.is_equal_approx(shipped_view), "backdrop: the built-in world with %s, from its saved view" % why)
		remove_child(b)
		b.queue_free()
	Settings.set_value("interface", "backdrop", "default")
	builtin.call("backdrop = default")
	Settings.set_value("interface", "backdrop", "snapshot")
	MenuBackgroundScript.forced = "default"
	builtin.call("--menu-backdrop=default")
	MenuBackgroundScript.forced = ""
	# The one built in before 0.3.4: by the setting and by --menu-backdrop=aquilo.
	var older: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(BackdropListScript.BUILT_IN["default-aquilo"][0]))
	for by_switch in [false, true]:
		Settings.set_value("interface", "backdrop", "snapshot" if by_switch else "default-aquilo")
		MenuBackgroundScript.forced = "default-aquilo" if by_switch else ""
		var b: Node = MenuBackgroundScript.new()
		add_child(b)
		check(b.source == "default" and b._view == BackdropRecorderScript.camera_transform(older.get("camera")) and b._view != shipped_view,
			"backdrop: the built-in one before 0.3.4 is still there (%s)" % ("--menu-backdrop=aquilo" if by_switch else "the list"))
		remove_child(b)
		b.queue_free()
	MenuBackgroundScript.forced = ""
	Settings.set_value("interface", "backdrop", "snapshot")
	MenuBackgroundScript.snapshot_path = "user://ui-test-no-backdrop.json.gz"
	builtin.call("the file missing")
	MenuBackgroundScript.snapshot_path = "user://ui-test-broken-backdrop.json.gz"
	_write(MenuBackgroundScript.snapshot_path, "not a snapshot")
	builtin.call("a broken file")
	DirAccess.remove_absolute(MenuBackgroundScript.snapshot_path)
	MenuBackgroundScript.snapshot_path = file
	# The default as shipped (0.2.2: the owner's snapshot): its entities, its 5 x 5 chunks' ground made, no
	# text the owner typed (tools/make_menu_backdrop.py), and the old drift behind --menu-backdrop-camera=drift.
	Settings.set_value("interface", "backdrop", "default")
	var shown_default: Node = MenuBackgroundScript.new()
	add_child(shown_default)
	var grounds := 0
	for i in 300:
		await get_tree().process_frame
		grounds = 0
		for c in shown_default.world.chunks:
			if shown_default.world.chunks[c].has_ground() and not shown_default.world.chunks[c].tile_ids.is_empty():
				grounds += 1
		if grounds >= 25 and shown_default.world.terrain_queue_size() == 0:
			break
	var stops: Array = []
	for m in shipped["messages"]:
		if m is Dictionary and m.get("t") == "ents":
			for e in m["e"]:
				if e is Array and e.size() > 5 and e[5] is Dictionary and e[5].has("n"):
					stops.append(e[5]["n"])
	check(shown_default.source == "default" and shown_default.world.entities.size() > 300 and grounds == 25
		and not shipped.has("save") and not shipped.has("taken") and stops.all(func(n: Variant) -> bool: return n == "Train stop"),
		"backdrop: the shipped default draws %d entities on %d chunks of ground; no save name, stop names %s" % [shown_default.world.entities.size(), grounds, stops])
	remove_child(shown_default)
	shown_default.queue_free()
	MenuBackgroundScript.camera_drift = true
	var drifting: Node = MenuBackgroundScript.new()
	add_child(drifting)
	check(drifting.source == "default" and drifting._view == null, "backdrop: --menu-backdrop-camera=drift: the default's camera drifts as before 0.2.2")
	MenuBackgroundScript.camera_drift = false
	remove_child(drifting)
	drifting.queue_free()
	Settings.set_value("interface", "backdrop", "snapshot")

	# The menus: Menu backdrop's window on the main menu, its choices, the Esc menu's button.
	var fe: Node = FrontEndScript.new()
	add_child(fe)
	await get_tree().process_frame
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar hud = null\nvar addons = null\nvar world = null\nvar rig = null\nvar avatar = null\nvar backdrop_recorder = null\nfunc set_game_input(_on: bool) -> void:\n\tpass\n"
	stand.reload()
	var fake_main: Node = stand.new()
	fe.add_child(fake_main)
	fe.main = fake_main
	fe._show_background(true)
	var bg_was: Node = fe._background
	check(bg_was != null and bg_was.source == "snapshot", "backdrop: the main menu shows the snapshot")
	fe._show_main_menu()
	var names: Array = fe._page.find_child("Buttons", true, false).get_children().map(func(b: Node) -> String: return b.name)
	check(names.find("Menubackdrop") == names.find("Modelpacks") + 1, "backdrop: the main menu has Menu backdrop after Model packs: %s" % [names])
	var open := fe._page.find_child("Menubackdrop", true, false) as Button
	if open != null:
		open.pressed.emit()
	var window: Node = fe._overlays.back() if not fe._overlays.is_empty() else null
	var shown: String = (window.find_child("Shown", true, false) as Label).text if window != null and window.name == "MenuBackdrop" else ""
	check(shown.contains("Shown now: \"ui-test-save, ") and shown.contains("Esc > Use this view as the menu backdrop")
		and window.find_child("ChooseFromAWorld", true, false) != null, "backdrop: its window says what is shown and how to record one: %s" % shown)
	var reset := _backdrop_use(window, "Default")
	if reset != null:
		reset.pressed.emit()
	window = fe._overlays.back() if not fe._overlays.is_empty() else null
	check(Settings.get_value("interface", "backdrop") == "default" and fe._background != bg_was and fe._background.source == "default"
		and window != null and (window.find_child("Shown", true, false) as Label).text.begins_with("Shown now: Zenith's own space platform"),
		"backdrop: Default backdrop resets the setting and the background is made again")
	# The snapshot put into the list: its Use shows it.
	var listed_id: String = BackdropListScript.new_id(1700000000)
	DirAccess.copy_absolute(file, BackdropListScript.path_of(listed_id))
	BackdropListScript.add(listed_id, "Listed one", 1700000000)
	fe._pop_overlay()
	fe._show_backdrop_window()
	window = fe._overlays.back()
	var mine := _backdrop_use(window, listed_id)
	if mine != null:
		mine.pressed.emit()
	check(Settings.get_value("interface", "backdrop") == listed_id and fe._background.source == "snapshot", "backdrop: a listed one's Use brings it back")
	var choose := fe._overlays.back().find_child("ChooseFromAWorld", true, false) as Button
	choose.pressed.emit()
	check(fe._overlays.is_empty() and fe._page.name == "Worlds", "backdrop: Choose from a world opens Load game")
	# A Model packs change: the background made again; no change: the same.
	bg_was = fe._background
	fe._show_model_packs()
	var packs: Node = fe._overlays.back().find_child("ModelPacksWindow", true, false)
	packs.closed.emit()
	check(fe._background == bg_was, "backdrop: the Model packs window closed with nothing changed keeps the background")
	await get_tree().process_frame
	fe._show_model_packs()
	packs = fe._overlays.back().find_child("ModelPacksWindow", true, false)
	ModelPacksScript.version += 1
	packs.closed.emit()
	ModelPacksScript.version -= 1
	check(fe._background != bg_was and fe._background != null and fe._overlays.is_empty(), "backdrop: a Model packs change makes the background again")
	fe._show_background(false)
	await get_tree().process_frame
	# The Esc menu's button and its recording, with stand-ins for the game's camera rig and character.
	var rig_script := GDScript.new()
	rig_script.source_code = "extends Node3D\nvar camera := Camera3D.new()\nfunc _ready() -> void:\n\tadd_child(camera)\nfunc focus_point() -> Vector2:\n\treturn Vector2(16, 16)\n"
	rig_script.reload()
	var rig: Node3D = rig_script.new()
	fake_main.add_child(rig)
	rig.camera.global_transform = view
	var rec2: Node = BackdropRecorderScript.new()
	rec2.path = file
	fake_main.add_child(rec2)
	rec2.set_process(false)
	fake_main.rig = rig
	fake_main.backdrop_recorder = rec2
	fe.state = FrontEndScript.State.PLAYING
	Settings.set_value("interface", "backdrop", "default")
	_feed_backdrop(rec2, source, true)
	fe._toggle_esc_menu()
	var use := fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button
	var names_esc: Array = use.get_parent().get_children().map(func(b: Node) -> String: return b.name) if use != null else []
	check(use != null and use.text == "Use this view as the menu backdrop" and not use.disabled and names_esc.find("UseAsBackdrop") == names_esc.find("ModelPacks") + 1,
		"backdrop: the Esc menu has Use this view as the menu backdrop, beside Model packs")
	await _backdrop_in_every_build(fe, fake_main)
	fe._toggle_esc_menu()
	use = fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button
	if use != null:
		use.pressed.emit()
	check(fe._esc_menu == null and fe._recording_backdrop and rec2.recording() and not fe._progress.is_empty()
		and (fe._progress["label"] as Label).text == "Recording the view…", "backdrop: it records behind a progress box")
	_feed_backdrop(rec2, source, false)
	var said: Node = fe._overlays.back() if not fe._overlays.is_empty() else null
	var recorded_id := str(Settings.get_value("interface", "backdrop"))
	check(not fe._recording_backdrop and fe._progress.is_empty() and said != null and _texts(said).has("Saved. It shows at the main menu.")
		and BackdropListScript.valid_id(recorded_id) and recorded_id != listed_id and FileAccess.file_exists(BackdropListScript.path_of(recorded_id))
		and not BackdropRecorderScript.read(BackdropListScript.path_of(recorded_id)).is_empty(),
		"backdrop: then says it is saved, adds it to the list and shows it at the main menu (%s)" % recorded_id)
	fe._clear_overlays()
	fe.state = FrontEndScript.State.MENU
	fe.main = null
	fe.queue_free()
	rec.queue_free()
	MenuBackgroundScript.snapshot_path = path_was
	Settings.reset_value("interface", "backdrop")
	DirAccess.remove_absolute(file)
	_backdrop_list_folder("", list_was)
	TerrainTextures.forget_surfaces()  # the menu worlds' ground, noted under surface -1 (_terrain's trim checks after)
	if cam_was != null:
		cam_was.make_current()
	await get_tree().process_frame


## The recorded messages to a backdrop recorder: the handshake's prototypes (`protos`), or the rest
## with the clock moved on as they came, then on until it is done.


## The backdrop's settings are everyone's, in a public build as in one with the testing tools, at the main menu and in a
## game: the list, the turn and the sounds in Menu backdrop, and the Esc menu's button, greyed only with the reason.
func _backdrop_in_every_build(fe: Node, fake_main: Node) -> void:
	var dev_was: int = Settings.dev_tools_override
	var state_was: int = fe.state
	fe._close_esc_menu()
	for dev in [0, 1]:
		Settings.dev_tools_override = dev
		var build := "with the testing tools" if dev == 1 else "public build"
		fe.state = FrontEndScript.State.PLAYING
		fe._toggle_esc_menu()
		var use := fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button
		var open := fe._esc_menu.find_child("MenuBackdrop", true, false) as Button
		check(use != null and use.visible and not use.disabled and open != null and open.visible and not open.disabled,
			"backdrop, %s: the Esc menu takes the view and opens Menu backdrop" % build)
		open.pressed.emit()
		var window: Node = fe._overlays.back() if not fe._overlays.is_empty() else null
		check(window != null and window.find_child("Turn", true, false) != null and window.find_child("Sounds", true, false) != null
			and _backdrop_use(window, "Default") != null and _backdrop_use(window, "default-aquilo") != null
			and not (window.find_child("ChooseFromAWorld", true, false) as Button).visible,
			"backdrop, %s: in a game it has the list, the turn and the sounds" % build)
		(window.find_child("Sounds", true, false) as CheckBox).button_pressed = false
		check(Settings.get_value("interface", "backdrop_sounds") == false, "backdrop, %s: the sounds' tick is kept" % build)
		Settings.reset_value("interface", "backdrop_sounds")
		fe._pop_overlay()
		if fe._esc_menu != null:
			fe._close_esc_menu()
		var rec: Variant = fake_main.backdrop_recorder
		fake_main.backdrop_recorder = null
		fe._toggle_esc_menu()
		use = fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button
		check(use.disabled and use.tooltip_text.contains("isn't ready"), "backdrop, %s: greyed it says why: %s" % [build, use.tooltip_text])
		fe._close_esc_menu()
		fake_main.backdrop_recorder = rec
		fe.state = FrontEndScript.State.MENU
		fe._show_main_menu()
		var entry := fe._page.find_child("Menubackdrop", true, false) as Button
		check(entry != null and entry.visible and not entry.disabled, "backdrop, %s: the main menu has it" % build)
	Settings.dev_tools_override = dev_was
	fe.state = state_was
	await get_tree().process_frame


func _feed_backdrop(rec: Node, source: Array, protos: bool) -> void:
	var last := 0.0
	for m: Dictionary in source:
		var proto: bool = BackdropRecorderScript.PROTO_KINDS.has(str(m.get("t")))
		if proto != protos:
			continue
		if not protos:
			rec.advance(maxf(0.0, float(m.get("dt", 0.0)) - last))
			last = maxf(last, float(m.get("dt", 0.0)))
		rec.on_message(m)
	if not protos:
		for i in 40:
			if not rec.recording():
				break
			rec.advance(0.25)
		rec.wait_written()

## Feeds the mock's updates as _feed_backdrop() does, `extras` once the square's first chunk is in,
## then runs the recording to its end and waits for the write: [the longest advance() in µs, the wait
## for the write after the last one in µs, all on_message() calls in µs, the longest one in µs].


func _backdrop_feed_with(rec: Node, source: Array, extras: Array) -> Array:
	var last := 0.0
	var injected := false
	var longest := 0
	var fed_total := 0
	var fed_worst := 0
	for m: Dictionary in source:
		if BackdropRecorderScript.PROTO_KINDS.has(str(m.get("t"))):
			continue
		var t0 := Time.get_ticks_usec()
		rec.advance(maxf(0.0, float(m.get("dt", 0.0)) - last))
		longest = maxi(longest, Time.get_ticks_usec() - t0)
		last = maxf(last, float(m.get("dt", 0.0)))
		var f0 := Time.get_ticks_usec()
		rec.on_message(m)
		var f1 := Time.get_ticks_usec() - f0
		fed_total += f1
		fed_worst = maxi(fed_worst, f1)
		if not injected and float(rec._started) >= 0.0:
			injected = true
			for x: Dictionary in extras:
				var x0 := Time.get_ticks_usec()
				rec.on_message(x)
				var x1 := Time.get_ticks_usec() - x0
				fed_total += x1
				fed_worst = maxi(fed_worst, x1)
	for i in 40:
		if not rec.recording() or rec.writing():
			break
		var t0 := Time.get_ticks_usec()
		rec.advance(0.25)
		longest = maxi(longest, Time.get_ticks_usec() - t0)
	var t1 := Time.get_ticks_usec()
	rec.wait_written()
	return [longest, Time.get_ticks_usec() - t1, fed_total, fed_worst]


## Feeds the mock's updates and runs the recording till its file is being written (not waited for):
## whether the write is under way.


func _backdrop_feed_to_write(rec: Node, source: Array) -> bool:
	var last := 0.0
	for m: Dictionary in source:
		if BackdropRecorderScript.PROTO_KINDS.has(str(m.get("t"))):
			continue
		rec.advance(maxf(0.0, float(m.get("dt", 0.0)) - last))
		last = maxf(last, float(m.get("dt", 0.0)))
		rec.on_message(m)
	for i in 40:
		if rec.writing() or not rec.recording():
			break
		rec.advance(0.25)
	return rec.writing()


## `bs` messages of `count` straight lanes at (x, y) (1/256 tile), `n` items each, 500 lanes a message.


func _backdrop_lanes(x: int, y: int, count: int, n: int, k: int, base: int) -> Array:
	var out: Array = []
	var uid := base * 100
	for start in range(0, count, 500):
		var lm: Array = []
		var sl: Array = []
		for j in range(start, mini(count, start + 500)):
			var key := (base + j) * 8 + 1
			lm.append_array([key, 1, 256, 8, x + 256, y, x + 128, y, x, y, 0, 0])
			sl.append_array([key, k, n])
			for q in n:
				uid += 1
				sl.append_array([uid, 3, q * 7, 1])
		out.append({"t": "bs", "k": k, "p": 4, "lm": lm, "sl": sl})
	return out


## The JSON text's length in a gzip file (as written: its numbers as ints).


func _raw_len(file: String) -> int:
	var f := FileAccess.open_compressed(file, FileAccess.READ, FileAccess.COMPRESSION_GZIP)
	return f.get_as_text().length() if f != null else -1


## A JSON list with its numbers as ints (nested lists too), for comparing with ints.


func _ints(v: Variant) -> Variant:
	if v is Array:
		return (v as Array).map(func(e: Variant) -> Variant: return _ints(e))
	if v is float:
		return int(v)
	return v


## The backdrop's harder cases (testing pass): another spot and an ortho camera, a file of another
## version, no camera, an empty or chunk-less messages list, an entity its prototypes lack, the 8 MB
## cap, cancel, twice, a game started over, the resync sent again, the 30 s timeout, leaving the game
## while recording, and the setting kept in settings.cfg.


func _menu_backdrop_cases() -> void:
	var cam_was := get_viewport().get_camera_3d()
	# The Esc menu's recordings here all go to one listed file, `file` (--menu-backdrop-save=overwrite, with
	# it in use): the cases below were written for one file, overwritten (the list: _menu_backdrop_list).
	var list_was := _backdrop_list_folder("user://ui-test-backdrops-cases")
	BackdropListScript.overwrite = true
	var cases_id := "ui-test-cases"
	var file := BackdropListScript.path_of(cases_id)
	var path_was: String = MenuBackgroundScript.snapshot_path
	MenuBackgroundScript.snapshot_path = file
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(MOCK_MENU_WORLD))
	var source: Array = parsed["messages"]
	var draw := func() -> Node:
		var b: Node = MenuBackgroundScript.new()
		add_child(b)
		return b
	var drop := func(b: Node) -> void:
		remove_child(b)
		b.queue_free()
	var outcome: Array = []
	var rec: Node = BackdropRecorderScript.new()
	rec.path = file
	add_child(rec)
	rec.set_process(false)
	rec.done.connect(func(p: String) -> void: outcome.append(p))
	rec.failed.connect(func(r: String) -> void: outcome.append("failed: " + r))
	_feed_backdrop(rec, source, true)

	# Another spot (negative chunks) with an ortho camera: the mock's square moved by (-4, 2) chunks.
	var shift := Vector2i(-4, 2)
	var moved := _backdrop_moved(source, shift)
	var spot := Vector2(16 - 128, 16 + 64)
	check(BackdropRecorderScript.chunk_of(spot) == shift and BackdropRecorderScript.chunk_of(Vector2(-0.5, -32.5)) == Vector2i(-1, -2),
		"backdrop cases: chunk_of rounds down for negative tiles")
	var ortho := Camera3D.new()
	add_child(ortho)
	ortho.projection = Camera3D.PROJECTION_ORTHOGONAL
	ortho.size = 40.0
	var view := Transform3D(Basis(Vector3.UP, -2.2) * Basis(Vector3.RIGHT, -1.1), Vector3(spot.x + 10.0, 50.0, spot.y - 20.0))
	ortho.global_transform = view
	var camera: Dictionary = BackdropRecorderScript.camera_dict(ortho)
	ortho.queue_free()
	check(rec.record(spot, camera, {"save": "far-spot", "puppet": 0}), "backdrop cases: a recording at another spot starts")
	check(not rec.record(spot, camera, {}), "backdrop cases: a second record while one runs is refused")
	for m: Dictionary in moved:
		rec.on_message(m)
	for i in 40:
		if not rec.recording():
			break
		rec.advance(0.25)
	rec.wait_written()
	check(outcome == [file], "backdrop cases: the far spot is recorded: %s" % [outcome])
	var snap: Dictionary = BackdropRecorderScript.read(file)
	var chunks: Array = (snap.get("messages", []) as Array).filter(func(m: Dictionary) -> bool: return m.get("t") == "chunk")
	var all_moved: bool = chunks.all(func(m: Dictionary) -> bool: return absi(int(m["cx"]) - shift.x) <= 2 and absi(int(m["cy"]) - shift.y) <= 2)
	check(chunks.size() == 25 and all_moved and (snap.get("camera", {}) as Dictionary).get("proj") == "orthogonal"
		and is_equal_approx(float((snap.get("camera", {}) as Dictionary).get("size", 0.0)), 40.0),
		"backdrop cases: its 25 chunks round (-4, 2) and the ortho camera are in the file (%d chunks)" % chunks.size())
	Settings.set_value("interface", "backdrop", "snapshot")
	var bg: Node = draw.call()
	var near := 0
	for key in bg.world.entities:
		if (bg.world.entities[key].pos as Vector2).distance_to(spot) < 120.0:
			near += 1
	check(bg.source == "snapshot" and bg.camera.projection == Camera3D.PROJECTION_ORTHOGONAL and is_equal_approx(bg.camera.size, 40.0)
		and bg.camera.global_transform.is_equal_approx(view) and bg._center == spot and near > 50 and near == bg.world.entities.size(),
		"backdrop cases: the menu draws the far spot (%d of %d entities round it) from the ortho view" % [near, bg.world.entities.size()])
	# The sway: a quarter period on, the view turned SWAY_DEGREES about the upright through the spot.
	Settings.set_value("interface", "backdrop_turn", false)
	bg._turned = 0.0
	bg._sway = 1.0
	bg._time = (PI / 2.0) / MenuBackgroundScript.SWAY_SPEED
	bg._place_camera()
	Settings.reset_value("interface", "backdrop_turn")
	var pivot := Vector3(spot.x, 0.0, spot.y)
	var a := Vector2(view.basis.z.x, view.basis.z.z).angle_to(Vector2(bg.camera.transform.basis.z.x, bg.camera.transform.basis.z.z))
	var flat := func(v: Vector3) -> float: return Vector2(v.x - pivot.x, v.z - pivot.z).length()
	check(absf(absf(rad_to_deg(a)) - MenuBackgroundScript.SWAY_DEGREES) < 0.01 and absf(float(flat.call(bg.camera.transform.origin)) - float(flat.call(view.origin))) < 0.001
		and is_equal_approx(bg.camera.transform.origin.y, view.origin.y), "backdrop cases: the sway turns %.2f° about the spot, same height and distance" % rad_to_deg(a))
	drop.call(bg)

	# A file of another version: the built-in world. One with no camera: drawn with the drift.
	var later := snap.duplicate()
	later["v"] = BackdropRecorderScript.VERSION + 1
	BackdropRecorderScript.write(file, later)
	check(BackdropRecorderScript.read(file).is_empty(), "backdrop cases: a file of another version doesn't read")
	_backdrop_wrong_types(file, parsed, draw, drop)
	bg = draw.call()
	check(bg.source == "default" and bg._view != null and bg.world.entities.size() > 50, "backdrop cases: the built-in world (from its saved view) for a file of another version")
	drop.call(bg)
	var no_cam := snap.duplicate()
	no_cam.erase("camera")
	BackdropRecorderScript.write(file, no_cam)
	bg = draw.call()
	check(bg.source == "snapshot" and bg._view == null and bg.world.entities.size() > 50, "backdrop cases: a snapshot without a camera is drawn with the drift")
	drop.call(bg)
	# An empty messages list, or one without a chunk (hand-edited files): unreadable, the built-in world.
	var only_protos: Array = (snap["messages"] as Array).filter(func(m: Dictionary) -> bool: return m.get("t") != "chunk")
	for messages: Array in [[], only_protos]:
		BackdropRecorderScript.write(file, {"v": 1, "center": [0, 0], "messages": messages})
		check(BackdropRecorderScript.read(file).is_empty(), "backdrop cases: a snapshot of %d messages, no chunk, doesn't read" % messages.size())
		bg = draw.call()
		await get_tree().process_frame
		check(bg.source == "default" and bg.world.entities.size() > 50 and is_instance_valid(bg),
			"backdrop cases: the built-in world for a snapshot of %d messages, no chunk (source %s, %d entities)" % [messages.size(), bg.source, bg.world.entities.size()])
		drop.call(bg)
	# An entity the prototypes lack (a modded save's): a record, drawn as a box, no error.
	var modded := snap.duplicate(true)
	var px := int((spot.x + 3.5) * 256.0)
	var py := int((spot.y + 3.5) * 256.0)
	(modded["messages"] as Array).append({"t": "ents", "cx": shift.x, "cy": shift.y, "part": 1, "parts": 1, "k": 1, "dt": 0.5, "e": [[77777, 9999, px, py, 4]]})
	BackdropRecorderScript.write(file, modded)
	bg = draw.call()
	await get_tree().process_frame
	await get_tree().process_frame
	check(bg.source == "snapshot" and bg.world.entities.has(77777), "backdrop cases: an entity of a prototype the file lacks is kept (drawn as a box)")
	drop.call(bg)

	# The cap: a square over 8 MB of JSON is kept to 3 x 3 chunks.
	outcome.clear()
	check(rec.record(Vector2(16, 16), camera, {}), "backdrop cases: a recording for the cap starts")
	var pad := "x".repeat(BackdropRecorderScript.MAX_BYTES + 1024)
	for m: Dictionary in source:
		if BackdropRecorderScript.PROTO_KINDS.has(str(m.get("t"))):
			continue
		var copy := m
		if m.get("t") == "ents" and int(m["cx"]) == 2 and int(m["cy"]) == 2:
			copy = m.duplicate()
			copy["pad"] = pad
		rec.on_message(copy)
	for i in 40:
		if not rec.recording():
			break
		rec.advance(0.25)
	rec.wait_written()
	snap = BackdropRecorderScript.read(file)
	chunks = (snap.get("messages", []) as Array).filter(func(m: Dictionary) -> bool: return m.get("t") == "chunk")
	var size := FileAccess.open(file, FileAccess.READ).get_length() if FileAccess.file_exists(file) else -1
	var raw := _raw_len(file)
	var in3: bool = chunks.all(func(m: Dictionary) -> bool: return absi(int(m["cx"])) <= 1 and absi(int(m["cy"])) <= 1)
	check(outcome == [file] and chunks.size() == 9 and in3 and raw < BackdropRecorderScript.MAX_BYTES,
		"backdrop cases: over 8 MB the square is kept to 3 x 3 (%d chunks, %d KB raw, %d KB file)" % [chunks.size(), raw / 1024, size / 1024])
	var tiles_ok := true
	for m: Dictionary in snap.get("messages", []):
		if m.get("t") == "tiles":
			var l: Array = m["l"]
			for i in range(0, l.size() - 2, 3):
				var d := BackdropRecorderScript.chunk_of(Vector2(float(l[i]), float(l[i + 1])))
				tiles_ok = tiles_ok and absi(d.x) <= 1 and absi(d.y) <= 1
	check(tiles_ok, "backdrop cases: the capped file's tiles are within 3 x 3 too")
	# (Stability pass) and its live updates: movers and belt lanes within 3 x 3 as well.
	var live_in3 := true
	var lanes_in3 := 0
	for m: Dictionary in snap.get("messages", []):
		if m.get("t") == "mv":
			for r: Array in m["l"]:
				var d := BackdropRecorderScript._chunk_256(int(r[2]), int(r[3]))
				live_in3 = live_in3 and absi(d.x) <= 1 and absi(d.y) <= 1
		elif m.get("t") == "bs" and m.has("lm"):
			var lm3: Array = m["lm"]
			for i in range(0, lm3.size() - 11, 12):
				var d := BackdropRecorderScript._chunk_256(int(lm3[i + 6]), int(lm3[i + 7]))
				live_in3 = live_in3 and absi(d.x) <= 1 and absi(d.y) <= 1
				lanes_in3 += 1
	check(live_in3 and lanes_in3 > 0, "backdrop cases: the capped file's movers and belt lanes are within 3 x 3 too (%d lanes)" % lanes_in3)

	# The live kinds cut to the square as they come (stability pass): the mock's updates with the same
	# kinds 10 chunks off mixed in; only the square's are kept, a lane leading out is marked so, and the
	# menu still runs the belts from the file.
	var k0 := 0
	var unit_in := 0
	for m: Dictionary in source:
		if k0 == 0 and m.get("t") == "bs":
			k0 = int(m.get("k", 0))
		if unit_in == 0 and m.get("t") == "ents" and int(m["cx"]) == 0 and int(m["cy"]) == 0:
			for e: Array in m["e"]:
				if unit_in == 0 and int(e[0]) != 0:
					unit_in = int(e[0])
	var far := 10 * 32 * 256
	var t16 := 16 * 256
	var key_a := 70001 * 8 + 1
	var key_b := 70003 * 8 + 1
	var key_c := 70005 * 8 + 1
	var key_e := 70007 * 8 + 1
	# A: inside; B: 10 chunks off; C: inside, going on into B; E: at the square's east edge (tile 95.5).
	var lm := [key_a, 1, 256, 8, t16 + 256, t16, t16 + 128, t16, t16, t16, 0, 0,
		key_b, 1, 256, 8, far + t16 + 256, t16, far + t16 + 128, t16, far + t16, t16, 0, 0,
		key_c, 1, 256, 8, t16, t16 + 512, t16 - 128, t16 + 512, t16 - 256, t16 + 512, 0, key_b,
		key_e, 1, 256, 8, 96 * 256, t16, 96 * 256 - 128, t16, 95 * 256, t16, 0, 0]
	var extras: Array = [
		{"t": "mv", "k": k0, "z": 1, "l": [[11, 1, t16, t16], [1, 0, far, 0]]},
		{"t": "ih", "k": k0, "z": 1, "l": [21, t16, t16, 3, 1, far, 0, 0]},
		{"t": "gi", "k": k0, "l": [5, t16, t16, 6, t16 + far, t16]},
		{"t": "st", "l": [unit_in, 1, 999999, 1], "lc": [unit_in, 255, 999999, 255]},
		{"t": "bs", "k": k0, "p": 4, "lm": lm, "sl": [key_a, k0, 1, 501, 3, 64, 1, key_b, k0, 1, 502, 3, 64, 1],
			"qu": [501, "rare", 502, "rare"], "pc": [key_a, k0, 1, 64, 64, key_b, k0, 1, 64, 64], "of": [70001, 1, 70003, 1],
			"ew": [key_b, k0, 502, 64], "dl": [key_b]},
	]
	outcome.clear()
	DirAccess.remove_absolute(file)
	var cut_cam_node := Camera3D.new()
	add_child(cut_cam_node)
	cut_cam_node.projection = Camera3D.PROJECTION_ORTHOGONAL
	cut_cam_node.size = 64.0
	cut_cam_node.look_at_from_position(Vector3(16.0, 50.0, 36.0), Vector3(16.0, 0.0, 16.0), Vector3.UP)
	var cut_camera: Dictionary = BackdropRecorderScript.camera_dict(cut_cam_node)
	cut_cam_node.queue_free()
	check(rec.record(Vector2(16, 16), cut_camera, {}), "backdrop cut: a recording starts")
	_backdrop_feed_with(rec, source, extras)
	snap = BackdropRecorderScript.read(file)
	var by_kind := {}
	for m: Dictionary in snap.get("messages", []):
		var t := str(m.get("t"))
		if not by_kind.has(t):
			by_kind[t] = []
		(by_kind[t] as Array).append(m)
	var has_rec := func(t: String, want: Callable) -> bool:
		return (by_kind.get(t, []) as Array).any(want)
	var mv_ok: bool = has_rec.call("mv", func(m: Dictionary) -> bool: return _ints(m["l"]).has([11, 1, t16, t16])) \
		and not has_rec.call("mv", func(m: Dictionary) -> bool: return m.has("z") or (m["l"] as Array).any(func(r: Array) -> bool: return int(r[2]) >= far))
	var ih_ok: bool = has_rec.call("ih", func(m: Dictionary) -> bool: return _ints(m["l"]) == [21, t16, t16, 3]) \
		and not has_rec.call("ih", func(m: Dictionary) -> bool: return m.has("z") or _ints(m["l"]).has(22))
	var gi_ok: bool = has_rec.call("gi", func(m: Dictionary) -> bool: return _ints(m["l"]) == [5, t16, t16]) \
		and not has_rec.call("gi", func(m: Dictionary) -> bool: return _ints(m["l"]).has(6))
	var st_ok: bool = has_rec.call("st", func(m: Dictionary) -> bool: return _ints(m["l"]) == [unit_in, 1] and _ints(m["lc"]) == [unit_in, 255])
	var mine: Array = (by_kind.get("bs", []) as Array).filter(func(m: Dictionary) -> bool: return m.has("qu"))
	var bs_ok := mine.size() == 1
	if bs_ok:
		var b: Dictionary = mine[0]
		var want_lm: Array = lm.slice(0, 12) + lm.slice(24, 36) + lm.slice(36, 48)
		want_lm[23] = -key_b  # C goes on into B, outside: leads out into it
		want_lm[35] = -1  # E's exit end is at the square's edge
		bs_ok = _ints(b["lm"]) == want_lm and _ints(b["sl"]) == [key_a, k0, 1, 501, 3, 64, 1] and _ints(b["qu"]) == [501, "rare"] \
			and _ints(b["pc"]) == [key_a, k0, 1, 64, 64] and _ints(b["of"]) == [70001, 1] and _ints(b["ew"]) == [] and _ints(b["dl"]) == []
		if not bs_ok:
			print("backdrop cut: bs kept as %s" % [b])
	check(outcome == [file] and mv_ok and ih_ok and gi_ok and st_ok and bs_ok,
		"backdrop cut: only the square's live updates are kept (mv %s, ih %s, gi %s, st %s, bs %s; %s)" % [mv_ok, ih_ok, gi_ok, st_ok, bs_ok, outcome])
	# The menu runs the file's belts: items on them, and the drawn tick moving on.
	bg = draw.call()
	var items := 0
	var tick0 := -1.0
	var tick1 := -1.0
	var t_start := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t_start < 4000:
		await get_tree().process_frame
		items = maxi(items, bg._belt_items.count())
		if tick0 < 0.0 and bg._belt_items.drawn_tick() >= 0.0:
			tick0 = bg._belt_items.drawn_tick()
		tick1 = bg._belt_items.drawn_tick()
	check(bg.source == "snapshot" and items > 0 and tick0 >= 0.0 and tick1 > tick0 + 10.0,
		"backdrop cut: the menu runs the cut file's belts (%d items, ticks %.0f -> %.0f)" % [items, tick0, tick1])
	drop.call(bg)

	# A busy base's belt state, 10 chunks off (about 10 MB of JSON as it comes): cut as it comes, the
	# square kept whole at 5 x 5 well under the cap.
	var lanes_far: Array = _backdrop_lanes(far + t16, t16, 13000, 36, k0, 900000)
	var fed := 0
	for m: Dictionary in lanes_far:
		fed += JSON.stringify(m).length()
	outcome.clear()
	check(rec.record(Vector2(16, 16), camera, {}), "backdrop cap: a recording with a far busy belt state starts")
	var far_timing: Array = _backdrop_feed_with(rec, source, lanes_far)
	# (Review item 3) the cut on the main thread as the messages come: all on_message() calls and the worst one.
	print("backdrop cap: on_message over %d KB of far belt state: %.1f ms in all, the worst call %.2f ms" % [fed / 1024, int(far_timing[2]) / 1000.0, int(far_timing[3]) / 1000.0])
	snap = BackdropRecorderScript.read(file)
	chunks = (snap.get("messages", []) as Array).filter(func(m: Dictionary) -> bool: return m.get("t") == "chunk")
	raw = _raw_len(file)
	size = FileAccess.open(file, FileAccess.READ).get_length() if FileAccess.file_exists(file) else -1
	check(fed > BackdropRecorderScript.MAX_BYTES and outcome == [file] and chunks.size() == 25 and raw < 1024 * 1024,
		"backdrop cap: %d KB of far belt state fed, the 5 x 5 file %d KB raw, %d KB gzip (%d chunks)" % [fed / 1024, raw / 1024, size / 1024, chunks.size()])

	# The same inside the 3 x 3: over the cap at 5 x 5 and at 3 x 3, so a still picture (no live
	# updates); made on the worker: no advance() that ended the recording took long, `done` came once.
	var lanes_in: Array = _backdrop_lanes(t16, t16, 13000, 36, k0, 1900000)
	outcome.clear()
	check(rec.record(Vector2(16, 16), camera, {}), "backdrop cap: a recording with a busy belt state in the square starts")
	var timing: Array = _backdrop_feed_with(rec, source, lanes_in)
	for i in 5:
		rec.advance(0.25)
	snap = BackdropRecorderScript.read(file)
	chunks = (snap.get("messages", []) as Array).filter(func(m: Dictionary) -> bool: return m.get("t") == "chunk")
	var live_left := (snap.get("messages", []) as Array).filter(func(m: Dictionary) -> bool: return BackdropRecorderScript.LIVE.has(str(m.get("t"))))
	raw = _raw_len(file)
	check(outcome == [file] and chunks.size() == 9 and live_left.is_empty() and raw < BackdropRecorderScript.MAX_BYTES,
		"backdrop cap: over the cap at 3 x 3 too, a still picture (%d chunks, %d live updates, %d KB raw; %s)" % [chunks.size(), live_left.size(), raw / 1024, outcome])
	check(int(timing[0]) < 50000 and int(timing[1]) > int(timing[0]),
		"backdrop worker: the frame that ended the recording took %.1f ms, the write %.0f ms after it on the worker" % [int(timing[0]) / 1000.0, int(timing[1]) / 1000.0])

	# Cancel halfway: nothing written, no signal; then a new recording works.
	DirAccess.remove_absolute(file)
	outcome.clear()
	rec.record(Vector2(16, 16), camera, {})
	var half := source.size() / 2
	for i in half:
		if not BackdropRecorderScript.PROTO_KINDS.has(str(source[i].get("t"))):
			rec.on_message(source[i])
	rec.advance(3.0)
	rec.cancel()
	for i in range(half, source.size()):
		rec.on_message(source[i])
	for i in 200:
		rec.advance(0.25)
	check(not rec.recording() and outcome.is_empty() and not FileAccess.file_exists(file) and not FileAccess.file_exists(file + ".tmp"),
		"backdrop cases: cancelled halfway, nothing written and nothing said: %s" % [outcome])
	# (Review item 1) cancelled while the file is written: the flag stays on the recorder (the worker's
	# Dictionary has all its keys from the start and isn't touched), no signal, `_job` emptied; the
	# progress reaches 1.0 only once the write is under way.
	var fractions: Array = []
	var on_progress := func(f: float) -> void: fractions.append([f, rec.writing()])
	rec.progress.connect(on_progress)
	rec.record(Vector2(16, 16), camera, {})
	var mid_write: bool = _backdrop_feed_to_write(rec, source)
	var job_keys: Array = (rec._job as Dictionary).keys()
	rec.cancel()
	var flagged: bool = rec._write_cancelled and not (rec._job as Dictionary).has("cancelled")
	rec.wait_written()
	rec.progress.disconnect(on_progress)
	var full_only_writing: bool = not fractions.is_empty() and fractions.back() == [1.0, true] \
		and fractions.all(func(p: Array) -> bool: return float(p[0]) < 1.0 or p[1] == true)
	check(mid_write and flagged and outcome.is_empty() and (rec._job as Dictionary).is_empty() and not rec._write_cancelled and not rec.writing()
		and job_keys.has("raw") and job_keys.has("count") and job_keys.has("ok") and job_keys.has("kept") and full_only_writing,
		"backdrop cases: cancelled during the write: no signal, the job let go, its keys there up front (%s): %s" % [job_keys, outcome])
	rec.record(Vector2(16, 16), camera, {})
	_feed_backdrop(rec, source, false)
	check(outcome == [file], "backdrop cases: and the next recording after it is done as usual: %s" % [outcome])
	DirAccess.remove_absolute(file)
	outcome.clear()
	# Twice in a row: the second replaces the first.
	rec.record(Vector2(16, 16), camera, {"save": "first"})
	_feed_backdrop(rec, source, false)
	rec.record(spot, camera, {"save": "second"})
	for m: Dictionary in moved:
		rec.on_message(m)
	for i in 40:
		if not rec.recording():
			break
		rec.advance(0.25)
	rec.wait_written()
	snap = BackdropRecorderScript.read(file)
	check(outcome == [file, file] and snap.get("save") == "second" and snap.get("center") == [spot.x, spot.y],
		"backdrop cases: recorded twice, the second replaces the first: %s" % [outcome])
	# The game started over (a new handshake) while recording: it fails, says why.
	outcome.clear()
	rec.record(Vector2(16, 16), camera, {})
	Bridge.welcomed.emit({})
	check(not rec.recording() and outcome.size() == 1 and str(outcome[0]).contains("started over"),
		"backdrop cases: a new handshake while recording fails it: %s" % [outcome])
	check(not rec.record(Vector2(16, 16), camera, {}), "backdrop cases: and the next waits for the new prototypes")
	_feed_backdrop(rec, source, true)
	# The bridge ignores a resync within 2 s of the last one: with no chunk of the square by
	# RETRY_AFTER, record()'s resync is sent once more, and the recording then completes.
	var capture_was = Bridge.capture
	Bridge.capture = []
	var resyncs := func() -> int:
		var n := 0
		for text in Bridge.capture:
			var c = JSON.parse_string(text)
			if c is Dictionary and c.get("t") == "resync" and int(c.get("full", -1)) == 0:
				n += 1
		return n
	outcome.clear()
	rec.record(Vector2(16, 16), camera, {})
	var first: int = resyncs.call()
	for i in 9:
		rec.advance(0.25)
	var before: int = resyncs.call()
	rec.advance(0.25)
	var at: int = resyncs.call()
	for i in 4:
		rec.advance(0.25)
	check(first == 1 and before == 1 and at == 2 and resyncs.call() == 2,
		"backdrop cases: the first resync unanswered, a second goes at %.1f s, once (%d, %d, %d, %d)" % [BackdropRecorderScript.RETRY_AFTER, first, before, at, resyncs.call()])
	_feed_backdrop(rec, source, false)
	check(outcome == [file] and resyncs.call() == 2, "backdrop cases: answered after the retry, the recording completes: %s" % [outcome])
	# The 30 s timeout when the chunks never come at all: one retry only, then fails.
	Bridge.capture.clear()
	outcome.clear()
	rec.record(Vector2(16, 16), camera, {})
	for i in 130:
		if not rec.recording():
			break
		rec.advance(0.25)
	check(outcome.size() == 1 and str(outcome[0]).contains("30 s") and resyncs.call() == 2,
		"backdrop cases: no chunks in 30 s: fails after one retry (%d resyncs): %s" % [resyncs.call(), outcome])
	Bridge.capture = capture_was

	# The front end: Cancel in the progress box, then leaving the game while recording.
	var fe: Node = FrontEndScript.new()
	add_child(fe)
	await get_tree().process_frame
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar hud = null\nvar addons = null\nvar world = null\nvar rig = null\nvar avatar = null\nvar backdrop_recorder = null\nvar input_calls: Array = []\nfunc set_game_input(on: bool) -> void:\n\tinput_calls.append(on)\nfunc end_game() -> void:\n\tbackdrop_recorder.cancel()\n"
	stand.reload()
	var fake_main: Node = stand.new()
	fe.add_child(fake_main)
	fe.main = fake_main
	var rig_script := GDScript.new()
	rig_script.source_code = "extends Node3D\nvar camera := Camera3D.new()\nfunc _ready() -> void:\n\tadd_child(camera)\nfunc focus_point() -> Vector2:\n\treturn Vector2(16, 16)\n"
	rig_script.reload()
	var rig: Node3D = rig_script.new()
	fake_main.add_child(rig)
	remove_child(rec)
	fake_main.add_child(rec)
	fake_main.rig = rig
	fake_main.backdrop_recorder = rec
	Settings.set_value("interface", "backdrop", cases_id)
	DirAccess.remove_absolute(file)
	outcome.clear()
	fe.state = FrontEndScript.State.PLAYING
	fe._toggle_esc_menu()
	(fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button).pressed.emit()
	var cancel: Button = null
	if not fe._progress.is_empty():
		for b: Node in (fe._progress["root"] as Node).find_children("*", "Button", true, false):
			if (b as Button).text.to_lower().contains("cancel"):
				cancel = b
	check(cancel != null and fe._recording_backdrop and fake_main.input_calls.back() == false, "backdrop cases: the progress box has Cancel, game input off: %s" % [fake_main.input_calls])
	if cancel != null:
		cancel.pressed.emit()
	_feed_backdrop(rec, source, false)
	check(not fe._recording_backdrop and not rec.recording() and fe._progress.is_empty() and outcome.is_empty() and not FileAccess.file_exists(file)
		and fake_main.input_calls.back() == true and Settings.get_value("interface", "backdrop") == cases_id,
		"backdrop cases: Cancel stops it, nothing saved, game input back: %s" % [fake_main.input_calls])
	fe._clear_overlays()
	# Once the file is being written Cancel is greyed (it couldn't stop the file being replaced).
	fe._toggle_esc_menu()
	(fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button).pressed.emit()
	var box_cancel: Button = fe._progress.get("cancel") as Button
	var cancel_on_recording: bool = box_cancel != null and not box_cancel.disabled
	var writing_now: bool = _backdrop_feed_to_write(rec, source)
	var cancel_greyed: bool = box_cancel != null and box_cancel.disabled and not fe._progress.is_empty()
	rec.wait_written()
	check(cancel_on_recording and writing_now and cancel_greyed and outcome == [file] and not fe._recording_backdrop,
		"backdrop cases: Cancel works while recording, greyed while the file is written: %s" % [outcome])
	fe._clear_overlays()
	DirAccess.remove_absolute(file)
	Settings.set_value("interface", "backdrop", cases_id)
	outcome.clear()
	# Leaving the game halfway: nothing saved, nothing said after, the main menu shown.
	fe._toggle_esc_menu()
	(fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button).pressed.emit()
	for i in 30:
		if not BackdropRecorderScript.PROTO_KINDS.has(str(source[i].get("t"))):
			rec.on_message(source[i])
	await fe._leave_game(false)
	_feed_backdrop(rec, source, false)
	var said: Array = fe._overlays.map(func(o: Node) -> Array: return _texts(o))
	check(not rec.recording() and not fe._recording_backdrop and outcome.is_empty() and not FileAccess.file_exists(file) and fe.state == FrontEndScript.State.MENU
		and str(said).find("Saved") < 0 and str(said).find("recorded") < 0, "backdrop cases: leaving the game while recording stops it, nothing saved or said: %s" % [said])
	# The owner's freeze (a second recording in one game, a snapshot already there): a file from
	# before (a restart) read by the Menu backdrop window, then two recordings in a row, each done,
	# the second replacing the first; a press while one records does nothing (the button greyed, no
	# second resync); a recording that stops without a word gives the game's input back. (On the old
	# code the button wasn't greyed and the front end waited on, input off: those two fail there.)
	fe._clear_overlays()
	fe.main = fake_main
	fe.state = FrontEndScript.State.PLAYING
	Bridge.capture = []
	BackdropListScript.entries()  # (the earlier recordings' name dropped from the list: their file was deleted above)
	BackdropRecorderScript.write(file, {"v": 1, "center": [0.0, 0.0], "taken": 1, "save": "before",
		"messages": [{"t": "chunk", "cx": 0, "cy": 0, "dt": 0.0}]})
	fe._show_backdrop_window()
	var window_said := str(_texts(fe._overlays.back()))
	fe._clear_overlays()
	var saves: Array = []
	var greyed: Array = []
	var told := ""
	for name in ["first", "play.example.org:34200"]:
		outcome.clear()
		fe.session_address = name
		fe._toggle_esc_menu()
		(fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button).pressed.emit()
		# Pressed again while it records: greyed, and nothing happens if it fires anyway.
		fe._toggle_esc_menu()
		var again := fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button
		greyed.append(again.disabled)
		again.pressed.emit()
		fe._close_esc_menu()
		_feed_backdrop(rec, source, false)
		var snap_now: Dictionary = BackdropRecorderScript.read(file)
		told = str(snap_now.get("name", "")) + str(snap_now)
		saves.append([outcome.duplicate(), str(snap_now.get("save", "")), fe._recording_backdrop])
	check(window_said.contains("before") and saves == [[[file], "first", false], [[file], "Multiplayer", false]] and resyncs.call() == 2
		and not FileAccess.file_exists(file + ".tmp") and Settings.get_value("interface", "backdrop") == cases_id and BackdropListScript.entries().map(func(e: Dictionary) -> String: return str(e["id"])) == [cases_id],
		"backdrop cases: a snapshot there before, then two recordings in one game (--menu-backdrop-save=overwrite): both done, the second replaces the first: %s, %d resyncs, listed %s" % [saves, resyncs.call(), BackdropListScript.entries().map(func(e: Dictionary) -> String: return str(e["id"]))])
	check(told.begins_with("Multiplayer, ") and not told.contains("example.org") and BackdropListScript.game_name("[2001:db8::1]:34200") == "Multiplayer"
		and BackdropListScript.game_name("127.0.0.1:34200") == "Multiplayer" and BackdropListScript.game_name("My base: 2") == "My base: 2" and BackdropListScript.game_name("Base") == "Base",
		"backdrop cases: a joined game's recording names no server address, a save's name stays: %s" % told.left(60))
	check(greyed == [true, true], "backdrop cases: the button is greyed while a recording runs, a press then sends nothing: %s" % [greyed])
	# Stopped without a word (as a script error in its end would): the box goes, the input comes back.
	fe._clear_overlays()
	fe._toggle_esc_menu()
	(fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button).pressed.emit()
	var was_on: bool = fe._recording_backdrop
	rec._recording = false
	await get_tree().process_frame
	await get_tree().process_frame
	check(was_on and not fe._recording_backdrop and fe._progress.is_empty() and fake_main.input_calls.back() == true,
		"backdrop cases: a recording that stops without done or failed gives the game back: %s" % [fake_main.input_calls.slice(-3)])
	# The owner's freeze: a second recording in one game, the first's file there, at the owner's size
	# (about 700 messages): each time the done path runs to its end (Saved shown, the input back).
	fe._clear_overlays()
	var big: Array = []
	for m: Dictionary in source:
		if str(m.get("t")) == "mv" and big.size() < 260:
			var copy: Dictionary = m.duplicate(true)
			var l: Array = []
			for i in 60:
				l.append_array(copy["l"])
			copy["l"] = l
			big.append(copy)
	var big_saves: Array = []
	for name in ["third", "fourth"]:
		fe._clear_overlays()
		fe.session_address = name
		fe._toggle_esc_menu()
		(fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button).pressed.emit()
		_backdrop_feed_with(rec, source, big)
		var snap_big := BackdropRecorderScript.read(file)
		var said_big: Node = fe._overlays.back() if not fe._overlays.is_empty() else null
		big_saves.append([str(snap_big.get("save", "")), (snap_big.get("messages", []) as Array).size(), FileAccess.open(file, FileAccess.READ).get_length() / 1024,
			said_big != null and _texts(said_big).has("Saved. It shows at the main menu."), fe._recording_backdrop, fake_main.input_calls.back()])
	print("backdrop cases: the owner's size twice: %s" % [big_saves])
	check(big_saves.size() == 2 and big_saves.all(func(b: Array) -> bool: return int(b[1]) >= 500 and b[3] == true and b[4] == false and b[5] == true)
		and big_saves[0][0] == "third" and big_saves[1][0] == "fourth",
		"backdrop cases: two recordings of the owner's size in one game, the first's file there: each saved, Saved shown, the input back: %s" % [big_saves])
	check(((load("res://scripts/main.gd") as GDScript).get_script_constant_map().get("MENU_ONLY_SETTINGS", []) as Array).has("backdrop"), "backdrop cases: the game's settings listener leaves interface/backdrop to the menu")
	# The join still loading (the view's square not drawn yet): the button greyed, a press refused.
	fe._clear_overlays()
	var world_script := GDScript.new()
	world_script.source_code = "extends Node\nvar drawn := false\nfunc square_drawn(_r: int) -> bool:\n\treturn drawn\n"
	world_script.reload()
	var stub_world: Node = world_script.new()
	fake_main.add_child(stub_world)
	fake_main.world = stub_world
	fe._played_seconds = 0.0
	Bridge.capture = []
	fe._toggle_esc_menu()
	var loading_button := fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button
	var greyed_loading := loading_button.disabled
	fe._record_backdrop()
	var refused_said: Node = fe._overlays.back() if not fe._overlays.is_empty() else null
	check(greyed_loading and not fe._recording_backdrop and not rec.recording() and Bridge.capture.is_empty() and refused_said != null
		and str(_texts(refused_said)).contains("still loading"), "backdrop cases: while the join loads the button is greyed and a press is refused")
	fe._clear_overlays()
	# (Review item 2) the Esc menu left open: greyed while loading, enabled within a check of the square drawn.
	fe._toggle_esc_menu()
	var open_button := fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button
	fe._process(0.3)
	var still_grey := open_button.disabled
	stub_world.drawn = true
	fe._process(0.3)
	check(still_grey and not open_button.disabled and open_button.tooltip_text == FrontEndScript.BACKDROP_RECORD_TIP and fe._esc_menu != null,
		"backdrop cases: with the Esc menu left open the button is enabled once the square is drawn (%s)" % open_button.tooltip_text)
	fe._close_esc_menu()
	stub_world.drawn = false
	fe._played_seconds = 0.0
	stub_world.drawn = true
	fe._toggle_esc_menu()
	var loaded_button := fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button
	check(not loaded_button.disabled, "backdrop cases: once the view's chunks are drawn it can be recorded")
	fe._close_esc_menu()
	stub_world.drawn = false
	fe._played_seconds = 25.0
	fe._toggle_esc_menu()
	check(not (fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button).disabled, "backdrop cases: and 20 s into the game whatever (a view at the map's edge)")
	fe._close_esc_menu()
	fake_main.world = null
	stub_world.queue_free()
	Bridge.capture = capture_was
	DirAccess.remove_absolute(file)
	fe._show_background(false)
	fe._clear_overlays()
	fe.main = null
	fe.queue_free()

	# The setting kept in settings.cfg (a restart reads it back).
	Settings.set_value("interface", "backdrop", "snapshot")
	var cfg := ConfigFile.new()
	cfg.load(Settings.path)
	var kept = cfg.get_value("interface", "backdrop", "")
	Settings.use_file(Settings.path)
	check(kept == "snapshot" and Settings.get_value("interface", "backdrop") == "snapshot" and MenuBackgroundScript.wants_snapshot(),
		"backdrop cases: the choice is in %s and read back after a restart" % Settings.path.get_file())
	MenuBackgroundScript.forced = "default"
	check(not MenuBackgroundScript.wants_snapshot(), "backdrop cases: --menu-backdrop=default overrules it")
	MenuBackgroundScript.forced = ""

	rec.queue_free()
	Settings.reset_value("interface", "backdrop")
	MenuBackgroundScript.snapshot_path = path_was
	DirAccess.remove_absolute(file)
	_backdrop_list_folder("", list_was)
	# The menu worlds drawn here (and in _menu_backdrop) noted their ground under surface -1; a game's
	# handshake forgets it (world.gd clear), so the later sections start as after one (_terrain's trim).
	print("backdrop cases: ground noted on surfaces %s: forgotten" % [TerrainTextures._seen_on.keys()])
	TerrainTextures.forget_surfaces()
	if cam_was != null:
		cam_was.make_current()
	await get_tree().process_frame


## The mock's chunks and entities (no prototypes, no live updates) moved by `d` chunks.


## A file that is JSON, but with another kind of value where the menu needs a number or a list: the built-in world is drawn,
## as for any other bad file, not an empty one.
func _backdrop_wrong_types(file: String, good: Dictionary, draw: Callable, drop: Callable) -> void:
	var was := FileAccess.get_file_as_bytes(file)
	var whole := good.duplicate()
	whole["messages"] = [(good["messages"] as Array).filter(func(m: Dictionary) -> bool: return m.get("t") == "chunk")[0]]
	whole["v"] = BackdropRecorderScript.VERSION
	whole["camera"] = {"xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 20, 0], "fov": 60, "proj": "perspective"}
	var write := func(data: Dictionary) -> void:
		check(BackdropRecorderScript.write(file, data), "backdrop types: the test's file is written")
	write.call(whole)
	check(not BackdropRecorderScript.read(file).is_empty(), "backdrop types: the file as it should be reads")
	for shipped: String in ["res://data/menu_world.json", "res://data/menu_world_aquilo.json"]:
		write.call((JSON.parse_string(FileAccess.get_file_as_string(shipped)) as Dictionary).merged({"v": BackdropRecorderScript.VERSION}, true))
		check(not BackdropRecorderScript.read(file).is_empty(), "backdrop types: what the recorder wrote passes: %s" % shipped.get_file())
	var wrong := {"center": [5, [1], ["a", 2], {"x": 1}], "camera": [{"xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, [], 0]}, whole["camera"].merged({"fov": []}, true),
		whole["camera"].merged({"size": {}, "proj": "orthogonal"}, true)], "puppet": [[1]], "space": [[], {}], "taken": [[]]}
	for key: String in wrong:
		for value: Variant in wrong[key]:
			write.call(whole.merged({key: value}, true))
			check(BackdropRecorderScript.read(file).is_empty(), "backdrop types: %s as %s doesn't read" % [key, JSON.stringify(value)])
	for part: Dictionary in [{"dt": [0]}, {"k": {}}, {"dt": "soon"}]:
		var data := whole.duplicate(true)
		(data["messages"] as Array).append({"t": "mv", "k": 5, "dt": 0.5, "l": []}.merged(part, true))
		write.call(data)
		check(BackdropRecorderScript.read(file).is_empty(), "backdrop types: a message with %s doesn't read" % JSON.stringify(part))
	write.call(whole.merged({"center": 5}, true))
	var bg: Node = draw.call()
	check(bg.source == "default" and not bg.world.entities.is_empty(), "backdrop types: the menu has the built-in world then: %s, %d buildings" % [bg.source, bg.world.entities.size()])
	drop.call(bg)
	FileAccess.open(file, FileAccess.WRITE).store_buffer(was)


func _backdrop_moved(source: Array, d: Vector2i) -> Array:
	var out: Array = []
	for m: Dictionary in source:
		var t := str(m.get("t"))
		if t != "chunk" and t != "ents":
			continue
		var c: Dictionary = m.duplicate(true)
		c["cx"] = int(c["cx"]) + d.x
		c["cy"] = int(c["cy"]) + d.y
		if t == "ents":
			for e in c.get("e", []):
				e[2] = int(e[2]) + d.x * 32 * 256
				e[3] = int(e[3]) + d.y * 32 * 256
		out.append(c)
	return out


## M5: a save loads with its own mods and those turned on in the Mods window, kept apart from the
## server's mod-list.json (each load's --sync-mods rewrote that file to the save's mods, so the
## window's choices were lost); Load game's Sync mods with save loads exactly the save's. The parts
## after Factorio's --sync-mods, on a list shaped as it writes one; a stand-in for the launcher's
## start (the real server's load paths: the session log's M5 line).


func _menu_backdrop_list() -> void:
	var cam_was := get_viewport().get_camera_3d()
	var list_was := _backdrop_list_folder("user://ui-test-backdrops-list")
	var dir: String = BackdropListScript.dir
	var opened: Array = []
	var stand_in := func(p: String) -> int:
		opened.append(p)
		return OK
	BackdropListScript.shell_open = stand_in
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(MOCK_MENU_WORLD))
	var source: Array = parsed["messages"]

	# The default as shipped (the owner's space platform at the solar system's edge since 0.3.4, tools/make_menu_backdrop.py):
	# a busy platform with its camera, space and its planet, nothing typed (no save, time, name or stop names),
	# and the two cuts that change nothing drawn: no chunk's decoded `_tiles`, every inserter hands' list
	# delta-coded. (0.2.2's Nauvis factory had over 40 `ents` and 4000 entities; 0.3.1's platform over Aquilo 25 and 787; this one 25 and 1220.)
	var shipped: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(MenuBackgroundScript.DATA))
	var kinds := {}
	var tiles_left := 0
	var plain_ih := 0
	var typed: Array = []
	for m in shipped["messages"]:
		var t := str(m.get("t"))
		kinds[t] = int(kinds.get(t, 0)) + 1
		if m.has("_tiles"):
			tiles_left += 1
		if t == "ih" and int(m.get("z", 0)) != 1:
			plain_ih += 1
		if t == "ents":
			for e in m["e"]:
				if e is Array and e.size() > 5 and e[5] is Dictionary:
					for key in ["n", "label", "tag", "txt"]:
						if (e[5] as Dictionary).has(key):
							typed.append([key, e[5][key]])
	check(not shipped.has("save") and not shipped.has("taken") and not shipped.has("name") and typed.is_empty()
		and BackdropRecorderScript.camera_transform(shipped.get("camera")) != null and int(kinds.get("chunk", 0)) == 25
		and int(kinds.get("ents", 0)) >= 25 and int(kinds.get("bs", 0)) > 50 and int(kinds.get("ih", 0)) > 50 and tiles_left == 0 and plain_ih == 0
		and shipped.get("space") == true and str(shipped.get("planet")) == "solar-system-edge",
		"backdrop list: the shipped default: 25 chunks, its camera, live belts and hands, space at the system's edge, no typed text %s, no _tiles (%d), ih delta-coded (%d plain): %s" % [typed, tiles_left, plain_ih, kinds])
	Settings.set_value("interface", "backdrop", "default")
	var shown_default: Node = MenuBackgroundScript.new()
	add_child(shown_default)
	var arms := 0
	for i in 120:
		await get_tree().process_frame
		arms = shown_default._arms.count()
		if arms > 0 and shown_default._belt_items.count() > 0:
			break
	check(shown_default.source == "default" and shown_default.world.entities.size() >= 700 and arms > 0 and shown_default._belt_items.count() > 0,
		"backdrop list: the shipped default draws %d entities, %d inserter arms (their delta-coded hands read), %d belt items" % [shown_default.world.entities.size(), arms, shown_default._belt_items.count()])
	remove_child(shown_default)
	shown_default.queue_free()

	# Two recordings from the Esc menu, of two games: two entries, newest first.
	var fe: Node = FrontEndScript.new()
	add_child(fe)
	await get_tree().process_frame
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar hud = null\nvar addons = null\nvar world = null\nvar rig = null\nvar avatar = null\nvar backdrop_recorder = null\nfunc set_game_input(_on: bool) -> void:\n\tpass\n"
	stand.reload()
	var fake_main: Node = stand.new()
	fe.add_child(fake_main)
	fe.main = fake_main
	var rig_script := GDScript.new()
	rig_script.source_code = "extends Node3D\nvar camera := Camera3D.new()\nfunc _ready() -> void:\n\tadd_child(camera)\nfunc focus_point() -> Vector2:\n\treturn Vector2(16, 16)\n"
	rig_script.reload()
	var rig: Node3D = rig_script.new()
	fake_main.add_child(rig)
	var rec: Node = BackdropRecorderScript.new()
	fake_main.add_child(rec)
	rec.set_process(false)
	fake_main.rig = rig
	fake_main.backdrop_recorder = rec
	_feed_backdrop(rec, source, true)
	fe.state = FrontEndScript.State.PLAYING
	var ids: Array = []
	for game in ["Alpha game", "Beta game"]:
		fe._clear_overlays()
		fe.session_address = game
		fe._toggle_esc_menu()
		(fe._esc_menu.find_child("UseAsBackdrop", true, false) as Button).pressed.emit()
		_feed_backdrop(rec, source, false)
		ids.append(str(Settings.get_value("interface", "backdrop")))
	fe._clear_overlays()
	fe.state = FrontEndScript.State.MENU
	var entries: Array = BackdropListScript.entries()
	var names: Array = entries.map(func(e: Dictionary) -> String: return str(e["name"]))
	var files: Array = entries.map(func(e: Dictionary) -> String: return str(e["path"]).get_file())
	check(entries.size() == 2 and ids[0] != ids[1] and str(entries[0]["id"]) == ids[1] and str(entries[1]["id"]) == ids[0]
		and str(names[0]).begins_with("Beta game, ") and str(names[1]).begins_with("Alpha game, ")
		and files.all(func(f: String) -> bool: return f.begins_with("backdrop-") and not f.to_lower().contains("game"))
		and str(BackdropRecorderScript.read(str(entries[0]["path"])).get("name", "")) == names[0],
		"backdrop list: two recordings give two entries, newest first, named from their saves and the time (in the file, not its name): %s %s" % [names, files])

	# The window: Default, then the two; the one in use (the newest) marked.
	fe._show_main_menu()
	fe._show_background(true)
	fe._show_backdrop_window()
	var window: Node = fe._overlays.back()
	var rows: Array = (window.find_child("Buttons", true, false) as Node).get_children()
	var row_names: Array = rows.map(func(r: Node) -> String: return str(r.name))
	var marked: Array = rows.filter(func(r: Node) -> bool: return r.get_meta("in_use", false)).map(func(r: Node) -> String: return str(r.name))
	var use_b := _backdrop_use(window, ids[1])
	var other_b := _backdrop_use(window, ids[0])
	check(row_names == ["Default", "default-aquilo", ids[1], ids[0]] and marked == [ids[1]] and use_b != null and use_b.disabled and use_b.text == "In use"
		and other_b != null and not other_b.disabled and other_b.text == "Use"
		and window.find_child("OpenFolder", true, false) != null and (window.find_child("Shown", true, false) as Label).text.contains("Beta game, ")
		and fe._background.source == "snapshot",
		"backdrop list: the window lists Default and both, the one in use marked: %s, marked %s" % [row_names, marked])
	# Rename: Enter in the name's box; an empty name keeps the old one.
	var name_box := (window.find_child("Buttons", true, false) as Node).get_node(ids[0]).get_node("Name") as LineEdit
	name_box.text = "  My base  "
	name_box.text_submitted.emit(name_box.text)
	var renamed: String = BackdropListScript.name_of(ids[0])
	name_box.text = ""
	name_box.text_submitted.emit("")
	check(renamed == "My base" and BackdropListScript.name_of(ids[0]) == "My base" and BackdropListScript.rename("nope", "x") == false,
		"backdrop list: a name changed in its box is kept, an empty one isn't: %s" % renamed)
	# Use: the other one shown, marked in the window made again.
	var bg_was: Node = fe._background
	other_b.pressed.emit()
	window = fe._overlays.back()
	check(Settings.get_value("interface", "backdrop") == ids[0] and fe._background != bg_was and fe._background.source == "snapshot"
		and _backdrop_use(window, ids[0]).disabled and not _backdrop_use(window, ids[1]).disabled
		and (window.find_child("Shown", true, false) as Label).text.contains("\"My base\""),
		"backdrop list: Use shows it behind the menu and marks it")
	# Delete asks first: Cancel keeps it; Delete deletes it, and the one in use goes back to Default.
	var del := (window.find_child("Buttons", true, false) as Node).get_node(ids[0]).get_node("Delete") as Button
	del.pressed.emit()
	var ask: Node = fe._overlays.back()
	var asked := " ".join(PackedStringArray(_texts(ask)))
	var cancel_b: Button = null
	var confirm_b: Button = null
	for b: Node in ask.find_children("*", "Button", true, false):
		if (b as Button).text == "Cancel":
			cancel_b = b
		elif (b as Button).text == "Delete":
			confirm_b = b
	check(asked.contains("Delete \"My base\"?") and cancel_b != null and confirm_b != null and confirm_b.theme_type_variation == "FRedButton"
		and FileAccess.file_exists(BackdropListScript.path_of(ids[0])), "backdrop list: Delete asks first (Factorio's red confirm): %s" % asked)
	cancel_b.pressed.emit()
	check(FileAccess.file_exists(BackdropListScript.path_of(ids[0])) and BackdropListScript.entries().size() == 2, "backdrop list: Cancel keeps it")
	window = fe._overlays.back()
	((window.find_child("Buttons", true, false) as Node).get_node(ids[0]).get_node("Delete") as Button).pressed.emit()
	ask = fe._overlays.back()
	for b: Node in ask.find_children("*", "Button", true, false):
		if (b as Button).text == "Delete":
			(b as Button).pressed.emit()
			break
	window = fe._overlays.back()
	rows = (window.find_child("Buttons", true, false) as Node).get_children()
	check(not FileAccess.file_exists(BackdropListScript.path_of(ids[0])) and BackdropListScript.entries().size() == 1
		and Settings.get_value("interface", "backdrop") == "default" and fe._background.source == "default"
		and rows.map(func(r: Node) -> String: return str(r.name)) == ["Default", "default-aquilo", ids[1]] and (rows[0] as Node).get_meta("in_use", false),
		"backdrop list: Delete deletes the file and its entry; the one in use was it, so Default shows and is marked")
	# Use on the other, then Default.
	_backdrop_use(window, ids[1]).pressed.emit()
	window = fe._overlays.back()
	var after_use := str(Settings.get_value("interface", "backdrop"))
	_backdrop_use(window, "Default").pressed.emit()
	window = fe._overlays.back()
	check(after_use == ids[1] and Settings.get_value("interface", "backdrop") == "default" and fe._background.source == "default"
		and _backdrop_use(window, "Default").disabled and (window.find_child("Shown", true, false) as Label).text.begins_with("Shown now: Zenith's own space platform"),
		"backdrop list: Default's Use puts Zenith's own back, marked")
	# A broken file in the list: the menu falls back to Default, which the window marks, and says so.
	var broken := "backdrop-20000101-000000"
	_write(BackdropListScript.path_of(broken), "not a snapshot")
	BackdropListScript.add(broken, "Broken one", 946684800)
	fe._pop_overlay()
	fe._show_backdrop_window()
	window = fe._overlays.back()
	_backdrop_use(window, broken).pressed.emit()
	window = fe._overlays.back()
	check(Settings.get_value("interface", "backdrop") == broken and fe._background.source == "default" and _backdrop_use(window, "Default").disabled
		and not _backdrop_use(window, broken).disabled and (window.find_child("Shown", true, false) as Label).text.contains("\"Broken one\" can't be read"),
		"backdrop list: a broken file falls back to Default (marked), the window says it can't be read")
	# A setting naming a file that isn't there (deleted by hand), or no id at all: Default.
	for v in ["backdrop-19990101-000000", "../escape", "snapshot"]:
		Settings.set_value("interface", "backdrop", v)
		var b: Node = MenuBackgroundScript.new()
		add_child(b)
		check(b.source == "default", "backdrop list: the setting %s with no file: Default" % v)
		remove_child(b)
		b.queue_free()
	# Open folder: the folder handed to the file manager (a stand-in here).
	DirAccess.remove_absolute(BackdropListScript.path_of(broken))
	fe._pop_overlay()
	fe._show_backdrop_window()
	window = fe._overlays.back()
	(window.find_child("OpenFolder", true, false) as Button).pressed.emit()
	check(opened == [ProjectSettings.globalize_path(dir)] and DirAccess.dir_exists_absolute(dir), "backdrop list: Open folder opens %s in the file manager: %s" % [dir, opened])
	fe._clear_overlays()
	fe._show_background(false)

	# The one file from before 0.2.2, in use ("snapshot"): moved into the list once, named from its save.
	var snap := {"v": 1, "center": [0.0, 0.0], "taken": 1700000000, "save": "Old save", "messages": [{"t": "chunk", "cx": 0, "cy": 0, "dt": 0.0}]}
	BackdropRecorderScript.write(BackdropListScript.old_path, snap)
	Settings.set_value("interface", "backdrop", "snapshot")
	var b0: Node = MenuBackgroundScript.new()
	add_child(b0)
	var moved: Array = BackdropListScript.entries()
	var moved_id := str(Settings.get_value("interface", "backdrop"))
	check(b0.source == "snapshot" and not FileAccess.file_exists(BackdropListScript.old_path) and moved.size() == 2 and moved_id == str(moved[1]["id"])
		and str(moved[1]["name"]).begins_with("Old save, 2023-11-1") and BackdropListScript.valid_id(moved_id)
		and str(BackdropRecorderScript.read(str(moved[1]["path"])).get("save", "")) == "Old save",
		"backdrop list: the old file moved into the list, named from its save, in use as it was: %s" % [moved.map(func(e: Dictionary) -> String: return str(e["name"]))])
	remove_child(b0)
	b0.queue_free()
	check(BackdropListScript.migrate() == "" and BackdropListScript.entries().size() == 2, "backdrop list: moved once only")
	# One without a save, not in use: "Saved backdrop", the setting left as it was; a copy that couldn't
	# remove the old file (held open) isn't made again.
	BackdropRecorderScript.write(BackdropListScript.old_path, {"v": 1, "center": [0.0, 0.0], "messages": []})
	Settings.set_value("interface", "backdrop", "default")
	var second := BackdropListScript.migrate()
	check(second != "" and BackdropListScript.name_of(second) == "Saved backdrop" and Settings.get_value("interface", "backdrop") == "default"
		and BackdropListScript.entries().size() == 3, "backdrop list: an old file without a save is named \"Saved backdrop\"; not in use, it isn't put in use")
	BackdropRecorderScript.write(BackdropListScript.old_path, {"v": 1, "center": [0.0, 0.0], "messages": []})
	var cfg := ConfigFile.new()
	cfg.load(dir.path_join(BackdropListScript.INDEX))
	cfg.set_value(BackdropListScript.MIGRATED, "stamp", BackdropListScript._stamp(BackdropListScript.old_path))
	cfg.save(dir.path_join(BackdropListScript.INDEX))
	check(BackdropListScript.migrate() == "" and BackdropListScript.entries().size() == 3, "backdrop list: an old file already copied (its time noted) isn't copied again")
	DirAccess.remove_absolute(BackdropListScript.old_path)
	# A file dropped into the folder by hand: listed, named from inside it.
	BackdropRecorderScript.write(dir.path_join("backdrop-friend.json.gz"), {"v": 1, "center": [0.0, 0.0], "name": "A friend's base", "taken": 1600000000, "messages": [{"t": "chunk", "cx": 0, "cy": 0, "dt": 0.0}]})
	check(BackdropListScript.name_of("backdrop-friend") == "A friend's base" and BackdropListScript.entries().size() == 4, "backdrop list: a file dropped into the folder is listed by the name inside it")

	fe.main = null
	fe.queue_free()
	Settings.reset_value("interface", "backdrop")
	_backdrop_list_folder("", list_was)
	TerrainTextures.forget_surfaces()
	if cam_was != null:
		cam_was.make_current()
	await get_tree().process_frame


## The backdrop list (backdrop_list.gd) in a folder of the test's own, emptied: its old file's place
## beside it, overwrite off. With "" and what it returned: that folder emptied and all put back.


func _backdrop_list_folder(dir: String, was := []) -> Array:
	if dir == "":
		_backdrop_empty_folder(BackdropListScript.dir)
		DirAccess.remove_absolute(BackdropListScript.old_path)
		BackdropListScript.dir = was[0]
		BackdropListScript.old_path = was[1]
		BackdropListScript.overwrite = was[2]
		BackdropListScript.shell_open = was[3]
		return []
	var out := [BackdropListScript.dir, BackdropListScript.old_path, BackdropListScript.overwrite, BackdropListScript.shell_open]
	BackdropListScript.dir = dir
	BackdropListScript.old_path = dir + "-old.json.gz"
	BackdropListScript.overwrite = false
	_backdrop_empty_folder(dir)
	DirAccess.remove_absolute(BackdropListScript.old_path)
	DirAccess.make_dir_recursive_absolute(dir)
	return out


func _backdrop_empty_folder(dir: String) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for f in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(f))
	DirAccess.remove_absolute(dir)


## A row's Use button in the Menu backdrop window ("Default", or a backdrop's id).


func _backdrop_use(window: Node, row: String) -> Button:
	var list: Node = window.find_child("Buttons", true, false) if window != null else null
	var r: Node = list.get_node_or_null(row) if list != null else null
	return r.get_node_or_null("Use") as Button if r != null else null


## After the menu drew a snapshot backdrop, a new game's ground has its textures: the game's tile ids
## differ from the snapshot's (the owner's "never loaded any ground texture", every tile flat).


func _menu_backdrop_ground() -> void:
	var cam_was := get_viewport().get_camera_3d()
	var file := "user://ui-test-backdrop-ground.json.gz"
	var path_was: String = MenuBackgroundScript.snapshot_path
	MenuBackgroundScript.snapshot_path = file
	var parsed: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(MOCK_MENU_WORLD))
	var source: Array = parsed["messages"]
	parsed["v"] = 1
	parsed["camera"] = {"xf": [1, 0, 0, 0, 0.7, 0.7, 0, -0.7, 0.7, 16.0, 30.0, 40.0], "fov": 40.0, "proj": "perspective", "size": 10.0}
	check(BackdropRecorderScript.write(file, parsed), "backdrop ground: a snapshot file to draw")
	Settings.hold("interface", {"backdrop": "snapshot"})
	var menu: Node = MenuBackgroundScript.new()
	add_child(menu)
	for i in 120:
		await get_tree().process_frame
		if menu.world.terrain_queue_size() == 0 and TerrainTextures._pending.is_empty() and TerrainTextures._upload.is_empty() and i > 10:
			break
	check(str(menu.source) == "snapshot", "backdrop ground: the menu draws the snapshot")
	var menu_layers := TerrainTextures.layer_count()
	# The game starts (front_end _enter_game): the menu's background goes.
	remove_child(menu)
	menu.queue_free()
	Settings.release("interface")
	# Game 2: the same ground under other prototype ids (its tprotos in reverse order).
	var tiles: Array = []
	for m: Dictionary in source:
		if m["t"] == "tprotos":
			tiles = m["l"]
	var n := tiles.size()
	var remap := {}
	var game_tiles: Array = []
	for row: Array in tiles:
		var new_id := n + 1 - int(row[0])
		remap[int(row[0])] = new_id
		var r := row.duplicate()
		r[0] = new_id
		game_tiles.append(r)
	var world: Node = WorldMirror.new()
	world.name = "GameWorld"
	world.view_radius = 2
	add_child(world)
	world.reset()
	world.set_focus(Vector2(16, 16))
	world._update_subscription(0.0)
	var used := {}
	for m: Dictionary in source:
		var t := str(m["t"])
		if t in ["mv", "bs", "ih", "gi"]:
			continue
		var msg := m.duplicate(true)
		if t == "tprotos":
			msg["l"] = game_tiles
		elif t == "chunk":
			var ids: Array = msg.get("tiles", [])
			for i in range(0, ids.size(), 2):  # (id, count) pairs
				ids[i] = int(remap.get(int(ids[i]), int(ids[i])))
				if remap.has(n + 1 - int(ids[i])):
					used[int(ids[i])] = true
		world.handle(msg)
	for i in 300:
		await get_tree().process_frame
		world._rebuild_dirty()  # (world.gd builds by itself only once Bridge.world_ready)
		if world.terrain_queue_size() == 0 and TerrainTextures._pending.is_empty() and TerrainTextures._upload.is_empty() and world._waiting_gfx.is_empty() and i > 10:
			break
	var flat: Array = []
	var textured := ItemIcons.find_data_dir() != "" and not TerrainTextures.disabled
	for id: int in used:
		var name: String = world.protos.tile_names[id]
		var g = TerrainTextures.peek(name)
		if textured and not world.protos.is_void(id) and (g == null or g.layer < 0) and TerrainTextures.lookup(name) == null:
			flat.append(name)
	print("backdrop ground: the menu's %d layers, the game's %d; data %s; waiting %s; generation %d" % [menu_layers,
		TerrainTextures.layer_count(), textured, world._waiting_gfx.keys(), TerrainTextures.generation])
	check(world._waiting_gfx.is_empty(), "backdrop ground: no chunk of the game left waiting for a picture: %s" % [world._waiting_gfx])
	check(flat.is_empty(), "backdrop ground: every kind of the game's ground has its picture: %s" % [flat])
	if textured:
		check(TerrainTextures.active() and Visuals.terrain_material().get_shader_parameter("textured") == true
			and Visuals.terrain_material().get_shader_parameter("tiles") != null, "backdrop ground: the terrain material has the tile layers")
		var gfx_ok := true
		for id: int in used:
			if not world.protos.is_void(id):
				var g = world._gfx_table[id] if id < world._gfx_table.size() else null
				gfx_ok = gfx_ok and g != null and g.name == world.protos.tile_names[id]
		check(gfx_ok, "backdrop ground: the game's tile ids point at their own pictures, not the snapshot's")
	else:
		print("skip backdrop ground's pictures: no Factorio install (or terrain textures off)")
	remove_child(world)
	world.queue_free()
	await get_tree().process_frame
	TerrainTextures.forget_surfaces()  # (as the next game's handshake does: _terrain's trim reads them)
	MenuBackgroundScript.snapshot_path = path_was
	DirAccess.remove_absolute(file)
	if cam_was != null:
		cam_was.make_current()


## The debug menu's Lighting tab: moving a slider changes Looks' global, Reset puts the default back, a public build
## changes nothing, Copy values gives the numbers.


## The square's edge as a bridge would tell it, for _menu_backdrop_live(): straight belts along x (1 item a 64/256 of a
## tile, `speed` 1/256 tile a tick, 0 standing), line `n` on row `y`, its belts from tile x0 to x1. The game's truth at a
## tick: item j of the line lies at j * 64 + speed * (tick - k0) (1/256 tile) from the line's start.
class EdgeLine:
	var unit := 0
	var y := 0
	var x0 := 0
	var x1 := 0
	var speed := 0
	var k0 := 0

	func _init(unit_: int, y_: int, x0_: int, x1_: int, speed_: int, k0_: int) -> void:
		unit = unit_
		y = y_
		x0 = x0_
		x1 = x1_
		speed = speed_
		k0 = k0_

	func key(x: int) -> int:
		return (unit + x - x0) * 8 + 1

	func lm(x: int) -> Array:
		var at := x * 256
		var row := y * 256 + 72
		return [key(x), 1, 256, maxi(speed, 8), at + 256, row, at + 128, row, at, row, 0, 0]

	func sl(x: int, tick: int) -> Array:
		var from := (x - x0) * 256
		var items: Array = []
		var j := floori((from + 255 - speed * (tick - k0)) / 64.0)
		while j * 64 + speed * (tick - k0) >= from:
			items.append_array([unit * 1000 + 500 + j, 1, from + 255 - (j * 64 + speed * (tick - k0)), 1])
			j -= 1
		return [key(x), tick, items.size() / 4] + items


## A recording of `lines` with the mock's square, by a stand-in bridge that tells each lane once and after that only
## what it is asked for (`answers` false: not even that, as before the recorder asked). `extras`: [seconds, message].
func _backdrop_edge_recording(file: String, source: Array, lines: Array, k0: int, answers: bool, extras := []) -> Dictionary:
	var rec: Node = BackdropRecorderScript.new()
	rec.path = file
	add_child(rec)
	rec.set_process(false)
	_feed_backdrop(rec, source, true)
	var capture_was = Bridge.capture
	Bridge.capture = []
	rec.record(Vector2(16, 16), {})
	for e: Array in extras:
		if float(e[0]) < 0.0:
			rec.on_message(e[1])
	for m: Dictionary in source:
		if m["t"] == "chunk" or m["t"] == "ents":
			rec.on_message(m)
	for update in 90:
		var k := k0 + update * 6
		var lm: Array = []
		var sl: Array = []
		for text: String in Bridge.capture:
			var asked = JSON.parse_string(text)
			if asked is Dictionary and asked.get("t") == "bre" and answers:
				for key in asked["l"]:
					for line: EdgeLine in lines:
						var x: int = (int(key) - 1) / 8 - line.unit + line.x0
						if x >= line.x0 and x <= line.x1:
							lm.append_array(line.lm(x))
							sl.append_array(line.sl(x, k))
		Bridge.capture.clear()
		if update == 0:
			for line: EdgeLine in lines:
				for x in range(line.x0, line.x1 + 1):
					lm.append_array(line.lm(x))
					sl.append_array(line.sl(x, k))
		rec.on_message({"t": "bs", "k": k, "p": 6, "part": 1, "parts": 1, "fx": 4096, "fy": 4096, "fr": 160, "lm": lm, "sl": sl})
		for e: Array in extras:
			if floori(float(e[0]) * 10.0) == update:
				rec.on_message(e[1])
		rec.advance(0.1)
		if rec.writing():
			break
	rec.wait_written()
	Bridge.capture = capture_was
	remove_child(rec)
	rec.queue_free()
	return BackdropRecorderScript.read(file)


## What of a line's belts moves in the menu: its lanes with items, those of them whose items moved on or left over the
## last second of `seconds` drawn, and its items at the end.
func _backdrop_edge_played(line: EdgeLine, bg: Node, was: Dictionary) -> Array:
	var now := _backdrop_items(bg)
	var with := 0
	var moved := 0
	var items := 0
	for x in range(line.x0, line.x1 + 1):
		var key := line.key(x)
		items += (now.get(key, {}) as Dictionary).size()
		var before: Dictionary = was.get(key, {})
		if before.is_empty():
			continue
		with += 1
		var after: Dictionary = now.get(key, {})
		for uid: int in before:
			if not after.has(uid) or after[uid] != before[uid]:
				moved += 1
				break
	return [with, moved, items]


## The belt engine's items: lane key -> {uid: place}.
func _backdrop_items(bg: Node) -> Dictionary:
	var out := {}
	var adapter: RefCounted = bg._belt_items.v2_adapter()
	if adapter == null:
		return out
	var flat: PackedInt64Array = adapter.eng.call("items")
	for i in range(0, flat.size() - 4, 5):
		if not out.has(flat[i + 1]):
			out[flat[i + 1]] = {}
		out[flat[i + 1]][flat[i]] = flat[i + 2]
	return out


## What moves in a backdrop (backdrop-pass): every tick a message carries moves on with the loop; the robots, the hands'
## records, the drills' schedules and the crossings are kept, cut to the square; the belts at the square's edge go on as
## they did in the game; the layers have what main.gd gives them; a view on another planet is lit as there.
func _menu_backdrop_live() -> void:
	var cam_was := get_viewport().get_camera_3d()
	var file := "user://ui-test-backdrop-live.json.gz"
	var path_was: String = MenuBackgroundScript.snapshot_path
	MenuBackgroundScript.snapshot_path = file
	Settings.hold("interface", {"backdrop": "snapshot"})
	var parsed: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(MOCK_MENU_WORLD))
	var source: Array = parsed["messages"]

	# Every list's ticks move on, nothing else does (a tick of 0 means none).
	var bs := {"t": "bs", "k": 100, "sl": [9, 101, 2, 7, 1, 0, 1, 8, 1, 64, 1, 17, 102, 0], "pc": [9, 103, 2, 0, 64], "sx": [5, 0, 104, 11, 12, 13, 14, 5, 1, 105, -1, 95, 21, 22],
		"sh": [9, 106], "ew": [9, 107, 7, 3], "pf": [9, 108, 2, -1, 55], "ss": [41, 1, 9, 60, 1, 1, 500, 5, 90, 1, 0, 49, 1, 0, -1, 0, 1, 0, 0, 0, 1, 3],
		"sv": [41, 1, 109, 1, 2, 0, 7, 0, 0, 5, 92, 500], "sb": [41, 1], "sp": [7, 900], "pu": [9, 7, 8], "lm": [9, 1, 256, 8, 0, 0, 0, 0, 0, 0, 0, 0]}
	var want := bs.duplicate(true)
	want.merge({"k": 1100, "sl": [9, 1101, 2, 7, 1, 0, 1, 8, 1, 64, 1, 17, 1102, 0], "pc": [9, 1103, 2, 0, 64], "sx": [5, 0, 1104, 11, 12, 13, 14, 5, 1, 1105, -1, 1095, 21, 22],
		"sh": [9, 1106], "ew": [9, 1107, 7, 3], "pf": [9, 1108, 2, -1, 55], "ss": [41, 1, 9, 60, 1, 1, 500, 5, 1090, 1, 0, 49, 1, 0, -1, 0, 1, 0, 0, 0, 1, 3],
		"sv": [41, 1, 1109, 1, 2, 0, 7, 0, 0, 5, 1092, 500], "sp": [7, 1900]}, true)
	var pairs := [[bs, want],
		[{"t": "rb", "k": 100, "u": [3, 55, 98, 0, 0, 9, 9, 0, 0, 0, 0]}, {"t": "rb", "k": 1100, "u": [3, 55, 1098, 0, 0, 9, 9, 0, 0, 0, 0]}],
		[{"t": "hsw", "k": 100, "l": [1, 3, 99, 1, 1, 0, 9, 5, 1, 2, 3]}, {"t": "hsw", "k": 1100, "l": [1, 3, 1099, 1, 1, 0, 9, 5, 1, 2, 3]}],
		[{"t": "ie", "k": 100, "l": [1, 3, 99, 1, 1, 0, 9, 5, 0]}, {"t": "ie", "k": 1100, "l": [1, 3, 1099, 1, 1, 0, 9, 5, 0]}],
		[{"t": "ef", "k": 100, "l": [9, 97, 64, 8]}, {"t": "ef", "k": 1100, "l": [9, 1097, 64, 8]}]]
	var wrong: Array = []
	for pair: Array in pairs:
		var msg: Dictionary = MenuBackgroundScript._packed(pair[0])
		var got: Dictionary = MenuBackgroundScript._moved_on(msg, MenuBackgroundScript._tick_places(pair[0]), 1000)
		for key: String in pair[1]:
			if var_to_str(Array(got[key]) if got[key] is PackedInt64Array else got[key]) != var_to_str(pair[1][key]):
				wrong.append([pair[0]["t"], key, got[key]])
	check(wrong.is_empty(), "backdrop live: a loop later every tick of `bs`, `rb`, `hsw`, `ie` and `ef` is a loop later, all else the same: %s" % [wrong])

	# The belts at the square's edge (its tiles go from -64 to 95): a line that runs out of it, one that stands there,
	# one that comes in on one side and leaves on the other. And what else a bridge sends now, of the square and of its surroundings.
	var k0 := 5000
	var out_line := EdgeLine.new(70000, 10, 76, 110, 8, k0)
	var standing := EdgeLine.new(71000, 12, 76, 110, 0, k0)
	var in_line := EdgeLine.new(72000, 14, -80, 110, 8, k0)
	var lines := [out_line, standing, in_line]
	var arm := 0
	for m: Dictionary in source:
		if m["t"] == "ents":
			for e in m["e"]:
				if arm == 0 and e is Array and int(e[0]) != 0:
					arm = int(e[0])
	var here := out_line.key(80)
	var away := out_line.key(108)
	var robot := func(unit: int, x: int, to: int, t0: int) -> Array:
		return [unit, 55, t0, x * 256, 2560, to * 256, 2560, 0, 0, 0, 0]
	var extras := [
		[-1.0, {"t": "rb", "k": k0 - 4, "p": 60, "sm": 1000, "part": 1, "parts": 1, "snap": 1, "u": robot.call(901, 10, 20, k0 - 4) + robot.call(902, 200, 220, k0 - 4)}],
		[0.2, {"t": "rb", "k": k0 + 12, "p": 60, "sm": 1000, "part": 1, "parts": 1, "u": robot.call(903, 30, 40, k0 + 12)}],
		[3.0, {"t": "rb", "k": k0 + 180, "p": 60, "sm": 1000, "part": 1, "parts": 1, "u": robot.call(901, 20, 20, k0 + 180) + robot.call(904, 120, 60, k0 + 180), "g": [902, 903]}],
		[5.0, {"t": "rb", "k": k0 + 300, "p": 60, "sm": 1000, "part": 1, "parts": 1, "u": robot.call(904, 150, 160, k0 + 300)}],
		[1.0, {"t": "hsw", "k": k0 + 60, "part": 1, "parts": 1, "z": 1, "l": [1, arm, k0 + 58, 1, 1, 0, 9, 5, 1, 2, 3, 1, 500000, 1, 0, 0, 0, 0, 0, 0, 0, 0]}],
		[1.0, {"t": "bs", "k": k0 + 60, "p": 6, "part": 1, "parts": 1,
			"ss": [8 * 600 + 1, 1, here, 60, 1, 1, 9, 5, k0, 1, 0, 8 * 601 + 1, 1, away, 60, 1, 1, 9, 5, k0, 1, 0],
			"sv": [8 * 600 + 1, 1, k0 + 58, 1, 2, 0, 7, 0, 0, 5, k0, 9, 8 * 601 + 1, 1, k0 + 58, 1, 2, 0, 7, 0, 0, 5, k0, 9],
			"sb": [8 * 600 + 1, 1, 8 * 601 + 1, 1], "sx": [70004, 0, k0 + 58, 1, 2, 3, 4, 70032, 0, k0 + 58, 1, 2, 3, 4],
			"pf": [here, k0 + 58, 4, -1, 9, away, k0 + 58, 4, -1, 9]}],
	]
	var snap := _backdrop_edge_recording(file, source, lines, k0, true, extras)
	var by := {}
	for m: Dictionary in snap.get("messages", []):
		if not by.has(m["t"]):
			by[m["t"]] = []
		by[m["t"]].append(m)
	var told: Dictionary = {}
	for m: Dictionary in by.get("bs", []):
		if m.has("ss"):
			told = m
	check(arm != 0 and _ints(told.get("ss", [])) == [8 * 600 + 1, 1, here, 60, 1, 1, 9, 5, k0, 1, 0] and (told.get("sv", []) as Array).size() == 12
		and _ints(told.get("sb", [])) == [8 * 600 + 1, 1] and _ints(told.get("sx", [])) == [70004, 0, k0 + 58, 1, 2, 3, 4] and _ints(told.get("pf", [])) == [here, k0 + 58, 4, -1, 9],
		"backdrop live: the drills' schedules, crossings and fingerprints of the square's lanes are kept, no others: %s" % [told])
	var hands: Array = by.get("hsw", [])
	check(hands.size() == 1 and not hands[0].has("z") and _ints(hands[0]["l"]) == [1, arm, k0 + 58, 1, 1, 0, 9, 5, 1, 2, 3],
		"backdrop live: the square's inserters' hand records are kept, written out plain: %s" % [hands])
	var robots: Array = by.get("rb", [])
	var starts: Array = robots.filter(func(m: Dictionary) -> bool: return m.has("snap"))
	var start_units: Array = []
	if starts.size() == 1:
		for i in range(0, starts[0]["u"].size(), 11):
			start_units.append(int(starts[0]["u"][i]))
	check(starts.size() == 1 and start_units == [901, 903] and starts[0] == robots[0] and float(robots[0]["dt"]) == 0.0
		and robots.size() == 4 and _ints(robots[2]["g"]) == [903] and _ints(robots[3]["g"]) == [904] and (robots[3]["u"] as Array).is_empty(),
		"backdrop live: the robots of the square at the start are one snap, later ones come and go: %s" % [robots])
	# The runs of the lane that leads out: the whole recording at the belt's speed; of the standing one: none.
	var far := {out_line.key(95): [0, 0, 1 << 40, 0], in_line.key(95): [0, 0, 1 << 40, 0], standing.key(95): [0, 0, 1 << 40, 0]}
	var others := 0
	for m: Dictionary in by.get("ef", []):
		var l: Array = _ints(m["l"])
		for i in range(0, l.size(), 4):
			if not far.has(l[i]):
				others += 1
				continue
			var f: Array = far[l[i]]
			f[0] += l[i + 2]
			f[1] += l[i + 3]
			f[2] = mini(f[2], l[i + 1])
			f[3] = maxi(f[3], l[i + 1] + l[i + 3])
	var f_out: Array = far[out_line.key(95)]
	var f_stand: Array = far[standing.key(95)]
	check(others == 0 and f_out[2] <= k0 + 1 and f_out[3] >= k0 + 470 and f_out[1] == f_out[3] - f_out[2] and absi(f_out[0] - f_out[1] * 8) <= 8
		and f_stand[0] == 0 and f_stand[1] >= 400,
		"backdrop live: the edge lanes' runs [distance, ticks, first, last]: one that runs %s, one that stands %s" % [f_out, f_stand])

	# Played: the three lines over the second second, with the edge asked for and without (as before).
	var results := {}
	for answers: bool in [false, true]:
		var played := _backdrop_edge_recording(file, source, lines, k0, answers, extras)
		var bg: Node = MenuBackgroundScript.new()
		add_child(bg)
		if bg._belt_items.v2_adapter() == null:
			print("NOT RUN: the backdrop's live belts (no native belt library)")
			bg.queue_free()
			break
		var was := {}
		var t0 := Time.get_ticks_msec()
		while Time.get_ticks_msec() - t0 < 6000:
			await get_tree().process_frame
			if was.is_empty() and Time.get_ticks_msec() - t0 >= 5000:
				was = _backdrop_items(bg)
		results[answers] = lines.map(func(line: EdgeLine) -> Array: return _backdrop_edge_played(line, bg, was))
		if answers:
			var units: Array = bg._movers._sim_movers.keys()
			units.sort()
			check(units.has(901) and not units.has(902) and not units.has(903), "backdrop live: the robots drawn after 5 s: %s" % [units])
			# The loop's end, robot 904 still there: the next loop starts with the start's robots only.
			bg._clock = bg._length
			for i in 4:
				await get_tree().process_frame
			units = bg._movers._sim_movers.keys()
			units.sort()
			check(bg._loop == 1 and units == [901, 903], "backdrop live: the next loop starts with the robots of the start: %s" % [units])
			check(bg._movers.world == bg.world and bg._belt_items.world == bg.world, "backdrop live: the movers and the belts have the menu's world")
		remove_child(bg)
		bg.queue_free()
		check(not played.is_empty(), "backdrop live: recorded (%s)" % answers)
	if results.size() == 2:
		print("backdrop live: [lanes with items, moving, items] of the lines out, standing, through: before %s, now %s" % [results[false], results[true]])
		var o: Array = results[true][0]
		var o_was: Array = results[false][0]
		# (Its first belts run empty meanwhile: nothing feeds the line there.)
		check(o[0] >= 10 and o[1] == o[0] and o_was[1] <= 2, "backdrop live: a line that runs out of the square runs on (%s; held at the edge before: %s)" % [o, o_was])
		check(results[true][1][1] == 0 and results[true][1][2] == 80, "backdrop live: a line that stands at the edge stands: %s" % [results[true][1]])
		var i_now: Array = results[true][2]
		check(i_now[1] >= 155 and i_now[2] >= 620 and results[false][2][1] <= 2, "backdrop live: a line through the square runs on, fed at its edge (%s of 160 belts and 640 items; before: %s)" % [i_now, results[false][2]])

	# What main.gd gives the layers from `eprops`; the light of the planet the view was on.
	var other := parsed.duplicate(true)
	other["v"] = 1
	(other["messages"] as Array).append({"t": "eprops", "l": [[8, 0, 0, 0, {"ip": [0, -1], "id": [0, 1.2], "fb": [[-1, -1, 0, "i"]]}]], "dt": 0.0})
	for planet: String in ["", "vulcanus", "unheard-of"]:
		other["planet"] = planet
		BackdropRecorderScript.write(file, other)
		var bg: Node = MenuBackgroundScript.new()
		add_child(bg)
		var sun: DirectionalLight3D = bg.find_children("*", "DirectionalLight3D", false, false)[0]
		var rig: Dictionary = LooksScript.noon_rig("factorio", "vulcanus" if planet == "vulcanus" else "nauvis")
		check(sun.light_color.is_equal_approx(rig["sun_color"]) and is_equal_approx(sun.light_energy, float(rig["sun_energy"])),
			"backdrop live: a view on the ground of \"%s\" is lit as there: %s" % [planet, sun.light_color])
		if planet == "":
			check(bg._arms.eprops.has(8) and is_same(bg._arms.eprops, bg._belt_items.eprops) and is_same(bg._arms.eprops, bg._movers.eprops),
				"backdrop live: the arms, belts and movers have the file's eprops: %s" % [bg._arms.eprops])
			check(bg.world._fluid_ports.has(8), "backdrop live: the world has the machines' pipe connections from them (pipe covers): %s" % [bg.world._fluid_ports])
		remove_child(bg)
		bg.queue_free()
	check(LooksScript.noon_rig("factorio", "vulcanus")["sun_color"] != LooksScript.noon_rig()["sun_color"], "backdrop live: (Vulcanus's sun isn't Nauvis's)")
	# Robots that nothing is told of while it records (they stand, or fly on): the start's snap all the same.
	var still := _backdrop_edge_recording(file, source, lines, k0, true, [[-1.0, {"t": "rb", "k": k0 - 4, "p": 60, "sm": 1400, "part": 1, "parts": 1,
		"snap": 1, "u": robot.call(901, 10, 20, k0 - 4) + robot.call(902, 200, 220, k0 - 4)}]])
	robots = still["messages"].filter(func(m: Dictionary) -> bool: return m["t"] == "rb")
	check(robots.size() == 1 and robots[0].get("snap") == 1.0 and robots[0]["sm"] == 1400.0 and robots[0]["u"].size() == 11 and int(robots[0]["u"][0]) == 901,
		"backdrop live: robots with no `rb` while it records are in the start's snap: %s" % [robots])
	await _backdrop_loops(file, parsed)
	_backdrop_cut_lists()
	_backdrop_named()
	_backdrop_told_again()
	await _backdrop_lead(file, source)
	await _backdrop_silo(file)
	await _backdrop_again_and_again(file, source)
	await _backdrop_cut_down(file, source)
	MenuBackgroundScript.snapshot_path = path_was
	DirAccess.remove_absolute(file)
	Settings.release("interface")
	TerrainTextures.forget_surfaces()
	if cam_was != null:
		cam_was.make_current()
	await get_tree().process_frame


## A file of 2 seconds by hand, played three times: a line of belts told at the start, one told only after 1.2 s (the square
## said to be nothing until then), a thing that moves 4 tiles. Every loop has all belts from its start and is as the first:
## told by the recording's tick the belts are at, as a slow frame sees them later (and Godot counts one short).
func _backdrop_loops(file: String, parsed: Dictionary) -> void:
	var data := parsed.duplicate(true)
	data["v"] = 1
	var car: Array = []
	for m: Dictionary in data["messages"]:
		if car.is_empty() and m["t"] == "mv" and not (m["l"] as Array).is_empty():
			car = [990001, m["l"][0][1]]
	data["messages"] = data["messages"].filter(func(m: Dictionary) -> bool: return not MenuBackgroundScript.LIVE.has(m["t"]))
	var k0 := 9000
	var early := EdgeLine.new(80000, 10, 0, 39, 8, k0)
	var late := EdgeLine.new(81000, 12, 0, 39, 8, k0)
	for update in 20:
		var m := {"t": "bs", "k": k0 + update * 6, "p": 6, "part": 1, "parts": 1, "fx": 0, "fy": 0, "fr": 0 if update < 12 else 160, "dt": update * 0.1}
		var line: EdgeLine = early if update == 0 else (late if update == 12 else null)
		if line != null:
			# (Items on its middle 20 belts, 3 a belt: they run on 4 tiles in a loop, none in, none out.)
			m["lm"] = []
			m["sl"] = []
			for x in range(line.x0, line.x1 + 1):
				var lane := line.lm(x)
				if line == late and x == 39:
					lane[11] = -1
				m["lm"].append_array(lane)
				m["sl"].append_array([line.key(x), m["k"], 3 if x >= 10 and x < 30 else 0])
				if x >= 10 and x < 30:
					for j in 3:
						m["sl"].append_array([line.unit * 100 + x * 3 + j, 1, 40 + j * 80, 1])
		if update == 6:  # (a front of the late line's, from before it was read: an item that its first read has further on)
			m["ew"] = [late.key(20), m["k"], late.unit * 100 + 26 * 3, 40]
			m["pc"] = [late.key(22), m["k"], 1, 0, 64]
		if update == 14:  # (and one of a belt that leads on inside the square, as the file's belts told late have them)
			m["ew"] = [late.key(20), m["k"], late.unit * 100 + 26 * 3, 40]
		data["messages"].append(m)
		data["messages"].append({"t": "mv", "k": m["k"], "p": 6, "l": [[car[0], car[1], 5 * 256 + update * 51, 2560]], "dt": m["dt"]})
	BackdropRecorderScript.write(file, data)
	var bg: Node = MenuBackgroundScript.new()
	add_child(bg)
	if bg._belt_items.v2_adapter() == null:
		print("NOT RUN: the backdrop's loops (no native belt library)")
		bg.queue_free()
		return
	var by_tick: Array = []  # of each look: item -> how far along its line, less what it runs in the ticks gone by
	var ticks: Array = []
	var seen: Array = []  # [loop, second, each line's [first belt with items, last, items]]
	var bare := 0  # frames of loops 2 and 3 with no items drawn
	var engines := {}  # the belt engines and drawings the loops had
	var drawings := {}
	var jumps: Array = []
	var t0 := Time.get_ticks_msec()
	for at: Vector2 in [Vector2(0, 0.6), Vector2(0, 1.7), Vector2(1, 0.6), Vector2(1, 1.7), Vector2(2, 0.6), Vector2(2, 1.7)]:
		while (bg._loop < int(at.x) or bg._clock < at.y or bg._maker != null) and Time.get_ticks_msec() - t0 < 60000:
			var loop_was: int = bg._loop
			await get_tree().process_frame
			if bg._loop > 0:
				bare += int(bg._belt_items.count() <= 0)
			engines[bg._belt_items.v2_adapter().get_instance_id()] = true
			drawings[bg._belt_items._v2_draw.get_instance_id() if bg._belt_items._v2_draw != null else 0] = true
			if bg._loop > loop_was:
				await get_tree().process_frame
				await get_tree().process_frame
				jumps.append([snappedf(bg._movers._movers[car[0]].node.position.x, 0.1), snappedf(bg._clock, 0.01)])
		var items := _backdrop_items(bg)
		var row: Array = []
		var tick: int = int(bg._belt_items.v2_adapter().eng.call("tick")) - bg._loop * bg._tick_span - k0
		ticks.append([bg._loop, tick])
		var at_start := {}
		for line: EdgeLine in [early, late]:
			for x in 40:
				var on_belt: Dictionary = items.get(line.key(x), {})
				for id: int in on_belt:
					at_start[id] = x * 256 - int(on_belt[id]) - line.speed * tick
		by_tick.append(at_start)
		for line: EdgeLine in [early, late]:
			var with: Array = range(40).filter(func(x: int) -> bool: return not (items.get(line.key(x), {}) as Dictionary).is_empty())
			row.append([with.min() if not with.is_empty() else -1, with.max() if not with.is_empty() else -1, with.reduce(func(n: int, x: int) -> int: return n + items[line.key(x)].size(), 0)])
		seen.append(row)
	var looks_in: Array = ticks.map(func(t: Array) -> int: return t[0])
	var same: bool = looks_in == [0, 0, 1, 1, 2, 2] and by_tick[0].size() == 120 and by_tick.all(func(d: Dictionary) -> bool: return d == by_tick[0])
	var left: Array = []  # what is still told of the lanes after the opening
	for entry: Array in bg._live:
		for key: String in ["lm", "sl", "ew", "pc"]:
			if entry[1].has(key) and not entry[1][key].is_empty():
				left.append([key, entry[1][key]])
	check(left.is_empty() and bg._opening[0]["lm"].size() == 80 * 12, "backdrop loops: the first reads are the opening's, fronts and checks from before them are not played: %s" % [left])
	check(seen[0][1][2] == 60 and absi(seen[0][1][0] - seen[0][0][0]) <= 1, "backdrop loops: a belt told late is there from the start: %s" % [seen[0]])
	check(same, "backdrop loops: loops 2 and 3 have every item where loop 1 has it, by the recording's tick ([loop, tick]: %s; [first belt, last, items] of two lines: %s)" % [ticks, seen])
	drawings.erase(0)  # (none yet, in the first frames)
	check(bare == 0 and engines.size() == 3 and drawings.size() == 1 and bg._last_engine.is_empty(),
		"backdrop loops: no frame without items at a new loop's start (%d): an engine for each loop (%d), one drawing (%d), the last engine let go" % [bare, engines.size(), drawings.size()])
	check(jumps.size() == 2 and jumps.all(func(j: Array) -> bool: return j[0] > 4.4 and j[0] < 5.6 + 2.0 * float(j[1])), "backdrop loops: what moved is back at its start at once, not gliding there ([place, second]): %s" % [jumps])
	remove_child(bg)
	bg.queue_free()


## The qualities' names of the belts' items stay names, in a live message and in the opening.
func _backdrop_named() -> void:
	var named: Dictionary = MenuBackgroundScript._packed({"t": "bs", "k": 100, "qu": [501, "rare"], "lm": [81, 1, 256, 8, 0, 0, 0, 0, 0, 0, 0, 0], "sl": [81, 100, 1, 501, 1, 40, 1]})
	check(named["qu"] is Array and named["qu"] == [501, "rare"] and named["lm"] is PackedInt64Array, "backdrop names: `qu` keeps its names, the rest is packed: %s" % [named])
	var opening: Dictionary = MenuBackgroundScript._opening_of([[0.0, named]], 99)
	check(opening["qu"] is Array and opening["qu"] == [501, "rare"] and opening["sl"].size() == 7, "backdrop names: the opening has them too: %s" % [opening])


## A belt told again as it was: nothing new, unless it was taken away or told otherwise in between. And a front told of a lane
## that leads out only later stays, one told before the belt it feeds was known goes.
func _backdrop_told_again() -> void:
	var row := func(key: int, next: int) -> Array: return [key, 1, 256, 8, 0, 0, 0, 0, 0, 0, 0, next]
	var play := func(updates: Array) -> Array:
		var live: Array = []
		for u: Dictionary in updates:
			var msg := {"t": "bs", "k": 100 + live.size() * 6}
			msg.merge(u)
			live.append([live.size() * 0.1, MenuBackgroundScript._packed(msg)])
		var opening: Dictionary = MenuBackgroundScript._opening_of(live, 99)
		return [Array(opening["lm"]), live.map(func(e: Array) -> Array: return Array(e[1].get("lm", []))), live.map(func(e: Array) -> Array: return Array(e[1].get("ew", [])))]
	var a: Array = row.call(81, 91)
	var out: Array = row.call(81, -1)
	var wall := [81, 100, 7, 40]
	var same: Array = play.call([{"lm": a}, {"lm": a}])
	check(same[0] == a and same[1] == [[], []], "backdrop told again: as it was, nothing: %s" % [same])
	var back: Array = play.call([{"lm": a}, {"dl": [81]}, {"lm": a}])
	check(back[0] == a and back[1] == [[], [], a], "backdrop told again: after it was taken away it is told: %s" % [back])
	var there_and_back: Array = play.call([{"lm": a}, {"lm": out, "ew": wall}, {"lm": a}])
	check(there_and_back[0] == a and there_and_back[1] == [[], out, a], "backdrop told again: led elsewhere and back, both are told: %s" % [there_and_back])
	var read := [81, 100, 0]
	var later: Array = play.call([{"lm": a, "sl": read}, {"lm": out, "ew": wall}])
	check(later[2] == [[], wall], "backdrop told again: the front of a lane that leads out from then on stays: %s" % [later])
	var known: Array = play.call([{"lm": out, "sl": read}, {"ew": wall}, {"lm": a}])
	check(known[0] == a and known[1] == [[], [], []] and known[2] == [[], [], []], "backdrop told again: one told before the belt it feeds was known goes: %s" % [known])


## The game's belt engine, as the recorder asks it (_backdrop_lead()): an EdgeLine's belts on one tick.
class LeadEngine:
	var line: EdgeLine
	var at := 0
	var clock := -1  # (the tick it says it is at, when that isn't `at`)
	const MADE_UP := (1 << 51) | (1 << 49)  # (an item the engine made up itself: it counts these from 1)

	func snapshot() -> PackedInt64Array:
		var out := PackedInt64Array()
		for x in range(line.x1, line.x0 - 1, -1):
			var told := line.sl(x, at)
			for i in range(3, told.size(), 4):
				var id: int = told[i] if told[i] % 50 != 0 else MADE_UP | (told[i] / 50 % 1000)
				out.append_array(PackedInt64Array([told[0], told[i + 2], id, told[i + 1], told[i + 3]]))
		return out

	func tick() -> int:
		return at if clock < 0 else clock

	func idle() -> bool:
		return true


class LeadAdapter:
	var eng := LeadEngine.new()
	var _held: Array = []
	var keys := PackedInt64Array()

	func v2_keys() -> PackedInt64Array:
		return keys


class LeadBelts:
	var v2: LeadAdapter = LeadAdapter.new()

	func v2_adapter() -> LeadAdapter:
		return v2


## A line of belts that runs out of the square, which the bridge tells lane by lane over 3 s, as a busy square's. `lead`: with the game's
## belt engine at hand (12 ticks behind the bridge), else as without one. `whole_at`: the update from which `ld` is gone; `fr_at`:
## from which `fr` covers the square. `late`: the seconds before the first chunk. `more`: other lanes the engine has, empty.
## Returns [the file, the `bre`s sent, how it ended, the tick the engine was at when the seconds started].
func _backdrop_lead_recording(file: String, source: Array, line: EdgeLine, opts := {}) -> Array:
	var o := {"lead": true, "whole_at": 34, "fr_at": 1000, "step": 0.1, "late": 0.0, "extras": [], "leave_out": [], "more": [], "gone_at": -1, "clock": -1, "info": {}, "world": null, "standing": Callable()}
	o.merge(opts, true)
	var rec: Node = BackdropRecorderScript.new()
	rec.path = file
	DirAccess.remove_absolute(file)
	add_child(rec)
	rec.set_process(false)
	_feed_backdrop(rec, source, true)
	var ended: Array = []
	rec.done.connect(func(_path: String) -> void: ended.append("done"))
	rec.failed.connect(func(reason: String) -> void: ended.append(reason))
	var belts := LeadBelts.new()
	belts.v2.eng.line = line
	belts.v2.eng.clock = o["clock"]
	var lanes := range(line.x0, line.x1 + 1)
	belts.v2.keys = PackedInt64Array(lanes.map(line.key).filter(func(key: int) -> bool: return not o["leave_out"].has(key)) + o["more"])
	if o["lead"]:
		rec.belts = belts
	rec.world = o["world"]
	rec.standing = o["standing"]
	var capture_was = Bridge.capture
	Bridge.capture = []
	rec.record(Vector2(16, 16), {}, o["info"])
	while rec._elapsed < o["late"]:
		rec.advance(0.5)
	for m: Dictionary in source:
		if m["t"] == "chunk" or m["t"] == "ents":
			rec.on_message(m)
	var began := -1
	var answered := 0
	for update in 200:
		var k := line.k0 + update * 6
		var lm: Array = []
		var sl: Array = []
		for i in range(update * 5, mini(lanes.size(), update * 5 + 5)):
			lm.append_array(line.lm(lanes[-1 - i]))
			sl.append_array(line.sl(lanes[-1 - i], k))
		while answered < Bridge.capture.size():
			var asks: Variant = JSON.parse_string(Bridge.capture[answered])
			answered += 1
			if asks is Dictionary and asks.get("t") == "bre":
				for key in asks["l"]:
					lm.append_array(line.lm(line.x0 + int(key) / 8 - line.unit))
					sl.append_array(line.sl(line.x0 + int(key) / 8 - line.unit, k))
		var msg := {"t": "bs", "k": k, "p": 6, "part": 1, "parts": 1, "w": 1, "fx": 4096, "fy": 4096, "fr": 200 if update >= o["fr_at"] else 20, "lm": lm, "sl": sl}
		if update < o["whole_at"]:
			msg["ld"] = 1
		rec.on_message(msg)
		for e: Array in o["extras"]:
			if int(e[0]) == update:
				rec.on_message(e[1])
		if update == o["gone_at"]:
			belts.v2 = null
		if belts.v2 != null:
			belts.v2.eng.at = k - 12
		rec.advance(o["step"])
		if began < 0 and rec._started >= 0.0:
			began = k - 12
		if not rec._recording:
			break
	rec.wait_written()
	var asked: Array = Bridge.capture.map(func(text: String) -> Variant: return JSON.parse_string(text)).filter(func(m: Variant) -> bool: return m is Dictionary and m.get("t") == "bre")
	Bridge.capture = capture_was
	remove_child(rec)
	rec.queue_free()
	return [BackdropRecorderScript.read(file), asked, ended, began]


## A busy square's belts come lane by lane over some seconds: the recording's seconds start when all are there, with every
## lane's items from the game's belt engine on one tick, and what else stood then; so in the menu the whole line runs.
func _backdrop_lead(file: String, source: Array) -> void:
	var line := EdgeLine.new(73000, 16, -60, 110, 8, 5000)
	var units: Array = []
	for m: Dictionary in source:
		if m["t"] == "ents":
			for e in m["e"]:
				if e is Array and int(e[0]) != 0:
					units.append(int(e[0]))
	var unit: int = units[0]
	var far := 500000  # (an inserter outside the square)
	var here := line.key(0)
	var swing := func(of: int, tick: int, ticks: int) -> Array: return [1, of, tick, 1, 1, 0, ticks, 5, 1, 2, 3]
	# Two drills on an empty belt, a put every 40 ticks, the next one announced (flag 4): for 5262, and for 5250.
	var ore := EdgeLine.new(74000, 20, 4, 4, 8, 5000)
	var drill := func(of: int, t0: int, flags: int) -> Array: return [8 * of + 1, 1, t0 + 2, flags, 0, 0, 0, -1, 0, 0, t0, 419431]
	var drills: Array = []
	for row: Array in [[610, 5220], [611, 5208]]:
		drills.append_array([8 * row[0] + 1, 1, ore.key(4), 128, 1, 1, 419431, 0, row[1], 1, 0])
	var mining := [
		[2, {"t": "bs", "k": 5012, "p": 6, "part": 2, "parts": 2, "lm": ore.lm(4), "sl": [ore.key(4), 5012, 0], "ss": drills}],
		[38, {"t": "bs", "k": 5228, "p": 6, "part": 2, "parts": 2, "sv": drill.call(610, 5220, 5) + drill.call(611, 5208, 5)}],
	]
	# (The seconds start with update 44, k 5264, the engine at 5252.)
	var extras := [
		[2, {"t": "mv", "k": 5012, "part": 1, "parts": 1, "l": [[801, 7, 2560, 2560, 0], [802, 7, 2560, 5120, 0]]}],
		[43, {"t": "mv", "k": 5258, "part": 1, "parts": 1, "l": [[801, 7, 2816, 2560, 0], [803, 7, 90000, 2560, 0]]}],
		[3, {"t": "ie", "k": 5018, "part": 1, "parts": 1, "l": [1, unit, 5017, 1, 3, 0, 9, 9, 0, 6, unit, 5017, here, 5, 77, 1, 1, 0]}],
		[20, {"t": "ie", "k": 5120, "part": 1, "parts": 1, "l": [2, unit, 5119, 0, 3, 0, 11, 11, 0]}],
		[41, {"t": "hsw", "k": 5246, "part": 1, "parts": 1, "l": swing.call(unit, 5230, 30) + swing.call(far, 5230, 30), "bs": [unit, 4]}],
		[42, {"t": "hsw", "k": 5250, "part": 1, "parts": 1, "l": [1, units[1], 5230, 1, 12, 0, 5, 5, 1, 2, 3, 1, units[2], 5230, 1, 2, 0, 10, 5, 1, 2, 3]}],
		[43, {"t": "bs", "k": 5258, "p": 6, "part": 2, "parts": 2, "sx": [73004, 0, 5258, -1, 5257, 0, 0]}],
		[44, {"t": "hsw", "k": 5264, "part": 1, "parts": 1, "l": swing.call(unit, 5263, 40)}],
		[5, {"t": "gi", "k": 5030, "part": 1, "parts": 1, "l": [3, 256, 256]}],
		[30, {"t": "gi", "k": 5180, "part": 1, "parts": 1, "l": [4, 512, 512, 4, 90000, 512]}],
		[4, {"t": "bs", "k": 5024, "p": 6, "part": 2, "parts": 2, "ss": [8 * 600 + 1, 1, here, 60, 1, 1, 9, 5, 5000, 1, 0, 8 * 602 + 1, 1, here, 60, 1, 1, 9, 5, 5000, 1, 0], "of": [73010, 1],
			"sx": [73004, 0, 5020, -1, 4000, 21, 22, 73004, 1, 5020, -1, 4000, 31, 0, 73005, 0, 5020, -1, 4000, 41, 0]}],
		[9, {"t": "bs", "k": 5054, "p": 6, "part": 2, "parts": 2, "ss": [8 * 602 + 1, 1, here, 60, 1, 1, 9, 5, 5000, 2, 4], "of": [73010, 0],
			"sx": [73004, 1, 5050, -1, 5048, 0, 0, 73005, 0, 5050, 41, 42, 43, 44]}],
	]
	var run := _backdrop_lead_recording(file, source, line, {"extras": extras})
	var live: Array = (run[0].get("messages", []) as Array).filter(func(m: Dictionary) -> bool: return BackdropRecorderScript.LIVE.has(m["t"]))
	var belts: Array = live.filter(func(m: Dictionary) -> bool: return m["t"] == "bs")
	var at: int = run[3]
	check(run[2] == ["done"] and at == 5252 and not belts.is_empty() and belts[0].get("whole") == 1.0 and int(belts[0]["k"]) == at and float(belts[0]["dt"]) == 0.0
		and belts[0] == live[0] and float(belts[-1]["dt"]) >= 7.8,
		"backdrop lead: the seconds start when the square is told whole: at tick %s, ended %s, the last at %s s" % [at, run[2], belts[-1]["dt"] if not belts.is_empty() else "-"])
	if belts.is_empty():
		return
	var want := {}
	for x in range(line.x0, 96):
		want[line.key(x)] = line.sl(x, at)
	var got := {}
	var sl: Array = _ints(belts[0]["sl"])
	var i := 0
	while i + 2 < sl.size():
		got[sl[i]] = sl.slice(i, i + 3 + sl[i + 2] * 4)
		i += 3 + sl[i + 2] * 4
	# (An item the game's engine made up has a new number, none the menu's engine comes to: it counts from 1 again.)
	var made_up := {}
	for key: int in got:
		for j in range(3, mini(got[key].size(), want.get(key, []).size()), 4):
			if got[key][j] & LeadEngine.MADE_UP != 0:
				made_up[got[key][j]] = want[key][j]
				got[key][j] = want[key][j]
	check(made_up.size() > 5 and made_up.values().all(func(id: int) -> bool: return id % 50 == 0) and made_up.keys().all(func(id: int) -> bool: return id & ((1 << 40) - 1) <= made_up.size() and id & (1 << 40) != 0),
		"backdrop lead: the items the engine made up have numbers of their own: %s" % [made_up.keys().slice(0, 3)])
	var wrong := want.keys().filter(func(key: int) -> bool: return got.get(key) != want[key])
	check(wrong.is_empty() and got.size() == want.size() and (belts[0]["lm"] as Array).size() == want.size() * 12,
		"backdrop lead: the file begins with every lane's items on that one tick (%d lanes, wrong %s)" % [got.size(), wrong.slice(0, 3).map(func(key: int) -> Array: return [want[key], got.get(key)])])
	check(_ints(belts[0]["ss"]) == [8 * 600 + 1, 1, here, 60, 1, 1, 9, 5, 5000, 1, 0] and _ints(belts[0]["of"]) == [73010, 0]
		and belts.size() >= 4 and int(belts[1]["k"]) == 5258 and int(belts[2]["k"]) == 5258 and int(belts[3]["k"]) == 5264 and float(belts[3]["dt"]) == 0.0,
		"backdrop lead: the drills' schedules and stopped belts as last told, and the updates the engine hadn't come to: %s" % [belts.slice(1, 4)])
	check(_ints(belts[0]["sx"]) == [73004, 0, at, -1, 4000, 21, 22],
		"backdrop lead: the splitters whose queues stand, as standing at the start (the bridge says so every 300 ticks): %s" % [belts[0]["sx"]])
	var by := func(t: String) -> Array: return live.filter(func(m: Dictionary) -> bool: return m["t"] == t and float(m["dt"]) == 0.0).map(func(m: Dictionary) -> Array: return _ints(m["l"]))
	check(by.call("mv") == [[[801, 7, 2816, 2560, 0]]] and by.call("ie") == [[2, unit, 5119, 0, 3, 0, 11, 11, 0]] and by.call("gi") == [[4, 512, 512]],
		"backdrop lead: what moves, the hands and the ground's items as last told: %s, %s, %s" % [by.call("mv"), by.call("ie"), by.call("gi")])
	var swings: Array = live.filter(func(m: Dictionary) -> bool: return m["t"] == "hsw")
	check(swings.size() == 2 and _ints(swings[0]["l"]) == swing.call(unit, 5230, 30) + [1, units[1], 5230, 1, 9, 0, 29, 5, 1, 2, 3] and _ints(swings[0]["bs"]) == [unit, 4] and int(swings[0]["k"]) == at,
		"backdrop lead: a swing that lands after the start goes with it, one half put down (3 of 12, 8 ticks apart) with the rest: %s" % [swings])

	# In the menu: the line's belts over a second, begun so and begun with each lane as it was told (as before).
	var moving := {}
	for lead: bool in [false, true]:
		var made := _backdrop_lead_recording(file, source, line, {"lead": lead, "extras": mining, "more": [ore.key(4)]})
		if lead:
			var whole: Dictionary = made[0]["messages"].filter(func(m: Dictionary) -> bool: return m["t"] == "bs")[0]
			check(_ints(whole["sv"]) == drill.call(610, 5220, 5) + drill.call(611, 5208, 1), "backdrop lead: the drills' puts announced, but for one that has come: %s" % [whole["sv"]])
		var bg: Node = MenuBackgroundScript.new()
		add_child(bg)
		if bg._belt_items.v2_adapter() == null:
			print("NOT RUN: the backdrop's belts from one tick, played (no native belt library)")
			bg.queue_free()
			break
		while bg._maker != null or bg._clock < 0.5:
			await get_tree().process_frame
		if lead:
			check(int(bg._opening[0]["k"]) == at, "backdrop lead: the loops open on the tick the belts were taken at: %s" % [bg._opening[0]["k"]])
		var was := _backdrop_items(bg)
		while bg._clock < 1.5:
			await get_tree().process_frame
		moving[lead] = _backdrop_edge_played(line, bg, was)
		if lead:
			var snap: PackedInt64Array = bg._belt_items.v2_adapter().eng.call("snapshot")
			var ores := range(0, snap.size(), 5).filter(func(j: int) -> bool: return snap[j] == ore.key(4)).size()
			check(ores == 1, "backdrop lead: the announced put comes in the menu, the one before the start not again: %d" % ores)
		remove_child(bg)
		bg.queue_free()
	if moving.size() == 2:
		print("backdrop lead: [lanes with items, moving, items] begun lane by lane %s, on one tick %s" % [moving[false], moving[true]])
		check(moving[true][0] >= 140 and moving[true][1] >= moving[true][0] - 1, "backdrop lead: the whole line runs in the menu: %s" % [moving])

	# A lane the engine doesn't have is asked for; a square never told whole starts all the same; an engine gone ends it.
	var asked := _backdrop_lead_recording(file, source, line, {"leave_out": [here]})
	var first: Dictionary = asked[0]["messages"].filter(func(m: Dictionary) -> bool: return m["t"] == "bs")[0]
	check(asked[1].size() > run[1].size() and asked[1].any(func(m: Dictionary) -> bool: return _ints(m["l"]) == [here]) and not _ints(first["sl"]).has(here) and _ints(first["lm"]).has(here),
		"backdrop lead: a lane the engine doesn't have is asked for: %s" % [asked[1].slice(0, 2)])
	var never := _backdrop_lead_recording(file, source, line, {"whole_at": 1000, "step": 0.5})
	check(never[2] == ["done"] and never[3] == 5000 + 29 * 6 - 12, "backdrop lead: a square never told whole starts after 15 s: %s at %s" % [never[2], never[3]])
	var late := _backdrop_lead_recording(file, source, line, {"whole_at": 1000, "step": 0.5, "late": 12.0})
	check(late[2] == ["done"], "backdrop lead: with the first chunk after 12 s too (35 s in all): %s" % [late[2]])
	var covered := _backdrop_lead_recording(file, source, line, {"whole_at": 1000, "fr_at": 34})
	check(covered[2] == ["done"] and covered[3] == at, "backdrop lead: the square told whole though lanes past it are not: %s at %s" % [covered[2], covered[3]])
	var gone := _backdrop_lead_recording(file, source, line, {"gone_at": 38})
	check(gone[2].size() == 1 and gone[2] != ["done"] and gone[0].is_empty(), "backdrop lead: the belts started over meanwhile: not recorded (%s)" % [gone[2]])


## A rocket silo in the view has its shaft under the opening, as in a game (the sky showed through); a view without one no such
## layer. Its rocket up (state 4) is told among many states, as on a busy square: these waited for a frame that never came.
func _backdrop_silo(file: String) -> void:
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(MOCK_MENU_WORLD))
	data["v"] = 1
	var silo := -1  # the prototype's id
	for m: Dictionary in data["messages"]:
		if m["t"] == "protos":
			for row: Array in m["l"]:
				if row[2] == "rocket-silo":
					silo = int(row[0])
	var unit := 0
	for m: Dictionary in data["messages"]:
		if m["t"] == "ents":
			for e: Array in m["e"]:
				if int(e[1]) == silo:
					unit = int(e[0])
	var states: Array = []
	for i in 100:
		states.append_array([880000 + i, 1])
	data["messages"].append({"t": "st", "l": states + [unit, 4]})
	var found: Array = []
	for there in [true, false]:
		if not there:
			for m: Dictionary in data["messages"]:
				if m["t"] == "ents":
					m["e"] = (m["e"] as Array).filter(func(e: Array) -> bool: return int(e[1]) != silo)
		BackdropRecorderScript.write(file, data)
		var bg: Node = MenuBackgroundScript.new()
		add_child(bg)
		for i in 10:
			await get_tree().process_frame
		var layer: Node = bg._layers.rockets
		found.append([bg.world.silo_positions.size(), layer != null, layer._vfx.shaft_count() if layer != null and layer._vfx != null else 0, int(bg.world.working.get(unit, -1))])
		remove_child(bg)
		bg.queue_free()
	check(found == [[1, true, 1, 4], [0, true, 0, 4]], "backdrop silo: [silos, the rockets' layer, shafts, the silo's state] with a silo and without: %s" % [found])


## The rarer lists cut to the square (testing pass): a delta-coded `hsw` whose middle record goes out, `ie` with its items
## put on lanes and their spoil ticks, a `bs`'s `gh`, `qu` and `sp`; and a file without the new keys as it always played.
func _backdrop_cut_lists() -> void:
	var here := Vector2i(0, 0)
	var lanes := {81: [here, here, here, 0], 91: [Vector2i(9, 0), Vector2i(9, 0), Vector2i(9, 0), 0]}
	var units := {5: here, 6: Vector2i(9, 0), 7: Vector2i(-2, 2)}
	var cut := func(msg: Dictionary, radius: int) -> Dictionary:
		return _ints_of(BackdropRecorderScript.cut_live(msg, radius, here, lanes, units))
	var hands := {"t": "hsw", "k": 100, "z": 1, "l": [1, 5, 90, 1, 1, 0, 9, 5, 1, 2, 3, 0, 1, 2, 0, 0, 0, 1, 1, 0, 0, 0, 1, 1, 3, 1, 1, 0, 1, 1, 0, 0, 0]}
	var first := [1, 5, 90, 1, 1, 0, 9, 5, 1, 2, 3]
	var third := [2, 7, 95, 2, 2, 0, 11, 7, 1, 2, 3]
	var wide: Dictionary = cut.call(hands, 2)
	var narrow: Dictionary = cut.call(wide, 1)
	check(wide["l"] == first + third and not wide.has("z") and narrow["l"] == first and hands.has("z"),
		"backdrop cut lists: `hsw` cut to the square, the records after a dropped one still right, again at 3 x 3: %s, %s" % [wide, narrow])
	var events := {"t": "ie", "k": 100, "l": [1, 5, 90, 1, 1, 0, 9, 5, 0, 1, 6, 90, 1, 1, 0, 9, 5, 0, 6, 0, 91, 81, 0, 501, 3, 1, 0, 6, 0, 91, 91, 0, 502, 3, 1, 0],
		"sp": [501, 900, 502, 900], "bs": [5, 1, 6, 1]}
	var ie: Dictionary = cut.call(events, 2)
	check(ie["l"] == [1, 5, 90, 1, 1, 0, 9, 5, 0, 6, 0, 91, 81, 0, 501, 3, 1, 0] and ie["sp"] == [501, 900] and ie["bs"] == [5, 1],
		"backdrop cut lists: `ie` by its inserter or the lane put on, `sp` and `bs` with it: %s" % [ie])
	var belts := {"t": "bs", "k": 100, "sl": [81, 100, 1, 501, 3, 64, 1, 91, 100, 1, 502, 3, 64, 1], "gh": [81, 100, 1, 2, 3, 4, 5, 6, 91, 100, 1, 2, 3, 4, 5, 6],
		"qu": [501, "rare", 502, "rare"], "sp": [501, 900, 502, 900]}
	var bs: Dictionary = cut.call(belts, 2)
	check(bs["sl"] == [81, 100, 1, 501, 3, 64, 1] and bs["gh"] == [81, 100, 1, 2, 3, 4, 5, 6] and bs["qu"] == [501, "rare"] and bs["sp"] == [501, 900],
		"backdrop cut lists: a `bs`'s `gh`, `qu` and `sp` are the square's lanes' and items' only: %s" % [bs])
	# An old file (version 1, none of the new keys): in its first loop every live update is handed on as it is in the file.
	var old: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(MOCK_MENU_WORLD))
	var others: Array = []
	var live := 0
	for m: Dictionary in old["messages"]:
		if not BackdropRecorderScript.LIVE.has(str(m["t"])):
			continue
		live += 1
		var on: Dictionary = MenuBackgroundScript._moved_on(MenuBackgroundScript._packed(m), MenuBackgroundScript._tick_places(m), 0)
		if JSON.stringify(_ints_of(on)) != JSON.stringify(_ints_of(m)):
			others.append(m["t"])
	check(live > 50 and others.is_empty(), "backdrop cut lists: packing an old file's %d updates and moving them on by nothing changes none: %s" % [live, others])


## A message with its lists as plain lists of ints.
func _ints_of(msg: Dictionary) -> Dictionary:
	var out := {}
	for key: String in msg:
		out[key] = _ints(Array(msg[key]) if msg[key] is PackedInt64Array else msg[key])
	return out


## Cancelled halfway, then recorded again elsewhere: nothing of the first is in the second (its lanes at the edge, its
## robots, its drills). And the front end's planet for a view on the ground.
func _backdrop_again_and_again(file: String, source: Array) -> void:
	var rec: Node = BackdropRecorderScript.new()
	rec.path = file
	add_child(rec)
	rec.set_process(false)
	_feed_backdrop(rec, source, true)
	var capture_was = Bridge.capture
	Bridge.capture = []
	var line := EdgeLine.new(70000, 10, 90, 100, 8, 5000)
	var lm: Array = []
	for x in range(line.x0, line.x1 + 1):
		lm.append_array(line.lm(x))
	rec.record(Vector2(16, 16), {})
	rec.on_message({"t": "rb", "k": 4990, "p": 60, "sm": 1000, "part": 1, "parts": 1, "snap": 1, "u": [901, 55, 4990, 2560, 2560, 5120, 2560, 0, 0, 0, 0]})
	for m: Dictionary in source:
		if m["t"] == "chunk" or m["t"] == "ents":
			rec.on_message(m)
	rec.on_message({"t": "bs", "k": 5000, "p": 6, "part": 1, "parts": 1, "lm": lm, "ss": [4801, 1, line.key(90), 60, 1, 1, 9, 5, 5000, 1, 0]})
	rec.advance(1.0)
	var had: Array = [rec._edge.size(), rec._robots.size(), rec._sources.size(), rec._lanes.size(), rec._edge_asked]
	rec.cancel()
	Bridge.capture.clear()
	check(had[0] > 0 and had[1] == 1 and had[2] == 1 and rec.record(Vector2(16, 16), {}) and rec._edge.is_empty() and rec._robots.is_empty()
		and rec._sources.is_empty() and rec._lanes.is_empty() and rec._units.is_empty() and rec._edge_asked < 0,
		"backdrop again: a recording after a cancelled one starts with nothing of it (it had %s)" % [had])
	_feed_backdrop(rec, source, false)
	var keys := lm.filter(func(v: int) -> bool: return v > 500000)
	var asked: Array = Bridge.capture.filter(func(t: String) -> bool: return t.contains("\"bre\"") and keys.any(func(k: int) -> bool: return t.contains(str(k))))
	var robots := (BackdropRecorderScript.read(file).get("messages", []) as Array).filter(func(m: Dictionary) -> bool: return m["t"] == "rb")
	check(asked.is_empty() and robots.is_empty() and FileAccess.file_exists(file),
		"backdrop again: its file has none of the cancelled one's robots, nor were its lanes asked for: %s, %s" % [robots, asked])

	# The planet of a view on the ground, as the front end stores it; on a platform the one it is stopped at.
	var fe: Node = FrontEndScript.new()
	add_child(fe)
	await get_tree().process_frame
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar hud = null\nvar addons = null\nvar world = null\nvar rig = null\nvar avatar = null\nvar backdrop_recorder = null\nvar _space = false\nvar _sky_planet = \"aquilo\"\nvar _planet_sky = null\nvar space_sky = null\nvar passing_asteroids = null\nfunc set_game_input(_on: bool) -> void:\n\tpass\n"
	stand.reload()
	var sky := GDScript.new()
	sky.source_code = "extends Node\nvar planet = \"gleba\"\nvar spin = self\nfunc told() -> Dictionary:\n\treturn {\"of\": name}\n"
	sky.reload()
	var rig_script := GDScript.new()
	rig_script.source_code = "extends Node3D\nvar camera := Camera3D.new()\nfunc _ready() -> void:\n\tadd_child(camera)\nfunc focus_point() -> Vector2:\n\treturn Vector2(16, 16)\n"
	rig_script.reload()
	var fake_main: Node = stand.new()
	fe.add_child(fake_main)
	fe.main = fake_main
	var rig: Node3D = rig_script.new()
	fake_main.add_child(rig)
	fake_main.rig = rig
	fake_main.backdrop_recorder = rec
	fake_main._planet_sky = sky.new()
	fake_main.add_child(fake_main._planet_sky)
	for part: String in ["space_sky", "passing_asteroids"]:
		var told: Node = sky.new()
		told.name = part
		fake_main.set(part, told)
		fake_main.add_child(told)
	fe.state = FrontEndScript.State.PLAYING
	fe._played_seconds = 25.0
	var stored: Array = []
	var moving: Array = []
	for space: bool in [false, true]:
		fake_main._space = space
		fe._record_backdrop()
		stored.append([rec._info.get("planet"), rec._info.get("space", false)])
		rec._note_standing()  # (the seconds start)
		moving.append(["spin", "passing"].map(func(key: String) -> String: return str(rec._info.get(key, {}).get("of", ""))))
		rec.cancel()
		fe._end_backdrop_recording()
	check(stored == [["gleba", false], ["aquilo", true]], "backdrop again: the planet is stored on the ground too: %s" % [stored])
	check(moving == [["", ""], ["space_sky", "passing_asteroids"]], "backdrop again: on a platform, how the planets and the rocks it passes stand: %s" % [moving])
	fe._clear_overlays()
	fe.main = null
	remove_child(fe)
	fe.queue_free()
	Bridge.capture = capture_was
	remove_child(rec)
	rec.queue_free()


## A busy square kept to 3 x 3 chunks, and to a still picture, with robots, hands' records and lanes at the edge in it:
## what is outside is out, and the menu opens and loops both.
func _backdrop_cut_down(file: String, source: Array) -> void:
	var lines := [EdgeLine.new(70000, 10, 40, 110, 8, 5000)]
	var rec: Node = BackdropRecorderScript.new()
	add_child(rec)
	rec.set_process(false)
	_feed_backdrop(rec, source, true)
	var capture_was = Bridge.capture
	Bridge.capture = []
	rec.record(Vector2(16, 16), {})
	rec.on_message({"t": "rb", "k": 4996, "p": 60, "sm": 1000, "part": 1, "parts": 1, "snap": 1,
		"u": [901, 55, 4996, 2560, 2560, 5120, 2560, 0, 0, 0, 0, 902, 55, 4996, 80 * 256, 2560, 90 * 256, 2560, 0, 0, 0, 0]})
	for m: Dictionary in source:
		if m["t"] == "chunk" or m["t"] == "ents":
			rec.on_message(m)
	for update in 20:
		var lm: Array = []
		var sl: Array = []
		for x in range(lines[0].x0, lines[0].x1 + 1):
			lm.append_array(lines[0].lm(x))
			sl.append_array(lines[0].sl(x, 5000 + update * 6))
		rec.on_message({"t": "bs", "k": 5000 + update * 6, "p": 6, "part": 1, "parts": 1, "fx": 4096, "fy": 4096, "fr": 160, "lm": lm, "sl": sl})
		if update == 9:
			rec.on_message({"t": "rb", "k": 5054, "p": 60, "sm": 1000, "part": 1, "parts": 1, "u": [901, 55, 5054, 5120, 2560, 2560, 2560, 0, 0, 0, 0]})
		rec.advance(0.1)
	for live: bool in [true, false]:
		var data: Dictionary = rec.snapshot(1, live)
		var far := 0
		var live_kinds := {}
		var start: Array = []
		for m: Dictionary in data["messages"]:
			if BackdropRecorderScript.LIVE.has(str(m["t"])):
				live_kinds[m["t"]] = true
			if m["t"] == "chunk" or m["t"] == "ents":
				far += 1 if maxi(absi(int(m["cx"])), absi(int(m["cy"]))) > 1 else 0
			elif m["t"] == "bs":
				for i in range(0, (m["lm"] as Array).size(), 12):
					far += 1 if int(m["lm"][i + 6]) >= 64 * 256 else 0
			elif m["t"] == "rb" and m.has("snap"):
				start = m["u"].slice(0, 1) if (m["u"] as Array).size() == 11 else m["u"]
		check(far == 0 and (live_kinds.has("bs") and live_kinds.has("ef") and start == [901] if live else live_kinds.is_empty()),
			"backdrop cut down: 3 x 3 %s: nothing from outside (%d), its live kinds %s, robots at the start %s" % ["live" if live else "still", far, live_kinds.keys(), start])
		check(BackdropRecorderScript.write(file, data), "backdrop cut down: written")
		var bg: Node = MenuBackgroundScript.new()
		add_child(bg)
		for i in 3:
			bg._clock = bg._length
			await get_tree().process_frame
			await get_tree().process_frame
		check(bg.source == "snapshot" and bg.world.entities.size() > 20 and bg._loop >= 3,
			"backdrop cut down: the menu opens and loops it (%s, %d entities, loop %d)" % [bg.source, bg.world.entities.size(), bg._loop])
		remove_child(bg)
		bg.queue_free()
	rec.cancel()
	Bridge.capture = capture_was
	remove_child(rec)
	rec.queue_free()


## The Menu backdrop window and the menu's own background (backdrop-pass): the default's name, a rename told at once, a
## file parsed once, and the background made again when the model packs changed while a window was open.
## The menu draws as sparingly as a game (the default's full models in four shadow maps cost a GTX 1070 its 60 fps):
## one shadow map fitted to the view, shadows from the stand-ins, lighter levels; Settings' changes reach it, and
## --menu-backdrop-detail=full is as before.
## Turrets' heads have levels like their bodies: a switch leaves each head turned as it was, and they cast their own shadow.
func _turret_heads(world: Node) -> void:
	var heads := 0
	var turned := 0
	var shadowless := 0
	for cv: Node in world.chunks.values():
		for mmi: MultiMeshInstance3D in cv._lods:
			var st: Object = cv._lods[mmi]
			if st.group == null or st.group.part == null or st.group.part.kind != "turret_head":
				continue
			heads += 1
			if mmi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
				shadowless += 1
			var levels: Array = ModelLods.levels(st.model)
			if levels.is_empty():
				continue
			var mm := mmi.multimesh
			var was: Array = range(mm.instance_count).map(func(i: int) -> Transform3D: return mm.get_instance_transform(i))
			var level: int = st.level
			for to: int in [0 if level > 0 else 1, level]:
				cv._switch_level(mmi, st, to, levels)
				for i in mm.instance_count:
					turned += int(not mm.get_instance_transform(i).is_equal_approx(was[i]))
	check(heads > 0 and turned == 0 and shadowless == 0, "backdrop detail: turrets' heads take levels (%d groups), %d turned by a switch, %d without a shadow" % [heads, turned, shadowless])


func _menu_backdrop_detail() -> void:
	var cam_was := get_viewport().get_camera_3d()
	var threshold_was := get_viewport().mesh_lod_threshold
	Settings.hold("interface", {"backdrop": "default", "backdrop_sounds": false})
	Settings.hold("graphics", {"shadows": "high", "shadow_distance": 0, "lod_quality": "medium", "lod_distance": 0})
	var full_was: bool = MenuBackgroundScript.full_detail
	for full: bool in [false, true]:
		MenuBackgroundScript.full_detail = full
		var burns: Script = MenuBackgroundScript.BackdropLayers.TreeBurns
		burns.trees[Vector2i(128, 128)] = burns.lit(Vector2i(128, 128), false, false)  # (as a game just left leaves them)
		var bg: Node = MenuBackgroundScript.new()
		add_child(bg)
		check(burns.trees.is_empty() and burns.fires.is_empty(), "backdrop: no tree is charred and no fire smokes from the game just left")
		if not full and bg._shadows == null:
			print("NOT RUN: the backdrop's detail (no native library)")
			remove_child(bg)
			bg.queue_free()
			break
		var stood := 0  # shadow stand-ins drawn
		var lighter := 0  # models at a lighter level
		var painted := {}  # turrets (in their force's colour) whose stand-in casts
		var bare: Array = []  # models whose stand-in is drawn while they cast too
		var t0 := Time.get_ticks_msec()
		while Time.get_ticks_msec() - t0 < (4000 if full else 60000) and (stood < 20 or lighter < 5 or painted.size() < 3):
			await get_tree().process_frame
			stood = 0
			lighter = 0
			bare.clear()
			painted.clear()
			for cv: Node in bg.world.chunks.values():
				for key: Variant in cv._shadows:
					if key is Array and key[1] is Color and (cv._shadows[key] as Node3D).visible:
						painted[key[0]] = true
				for pair: Array in cv._shadow_pairs:
					if (pair[1] as Node3D).visible:
						stood += 1
						if pair[0].cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
							bare.append(pair[0])
				for level: int in cv.lod_levels().values():
					lighter += int(level > 0)
		var flashes: Script = MenuBackgroundScript.BackdropLayers.WeaponFx.CombatLights
		var items: Script = MenuBackgroundScript.BeltItemLayer
		check((items.shadows_within < 0.0) != full and items.ItemCards.near_look and not (bg._belt_items._cards.casts_shadow and not full),
			"backdrop detail: items on belts are as near the player, and cast no shadows only not with =full")
		check((bg._layers.passing.lighter == 0.0) == full, "backdrop detail: the passing asteroids are whole only with =full")
		check(flashes.wanted == full, "backdrop detail: shots' lights cast shadows only with =full")
		check((is_equal_approx(ChunkView.levels_lighter, 1.0) and ChunkView.shadows_share == 0.0) == full, "backdrop detail: machines and their shadows are lighter, only not with =full")
		var sun: DirectionalLight3D = bg._sun
		if full:
			# (Stand-ins made by an earlier world are used, as they were.)
			check(bg._shadows == null and lighter == 0 and sun.directional_shadow_mode == DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS and is_equal_approx(sun.directional_shadow_max_distance, 120.0),
				"backdrop detail: --menu-backdrop-detail=full is as before: %d lighter, mode %d, %.0f tiles" % [lighter, sun.directional_shadow_mode, sun.directional_shadow_max_distance])
		else:
			check(stood >= 20 and lighter >= 5 and bare.is_empty(), "backdrop detail: %d stand-ins cast for their models (%d of which cast too), %d models at a lighter level" % [stood, bare.size(), lighter])
			check(painted.size() >= 3, "backdrop detail: turrets in their colour cast by a stand-in too: %d kinds" % painted.size())
			_turret_heads(bg.world)
			var modes := {}
			for at in 12:  # (all the way round)
				bg._turned = TAU * at / 12.0
				await get_tree().process_frame
				await get_tree().process_frame
				modes[int(sun.directional_shadow_mode)] = true
				modes[sun.directional_shadow_max_distance > 120.01] = true
			check(modes.size() == 2 and modes.has(int(DirectionalLight3D.SHADOW_ORTHOGONAL)) and modes.has(false), "backdrop detail: one shadow map, within 120 tiles, all the way round: %s" % [modes])
			check(is_equal_approx(get_viewport().mesh_lod_threshold, ModelLods.lod_threshold * maxf(get_window().size.y, 1.0) / ModelLods.counted_lines(get_window().size.y)), "backdrop detail: Level of detail is the setting's")
			Settings.hold("graphics", {"shadows": "off"})
			bg._on_setting("graphics", "shadows")
			await get_tree().process_frame
			check(not sun.shadow_enabled, "backdrop detail: shadows switched off in Settings go")
			Settings.hold("graphics", {"shadows": "low", "shadow_distance": 50})
			bg._on_setting("graphics", "shadows")
			await get_tree().process_frame
			check(sun.shadow_enabled and sun.directional_shadow_max_distance <= 50.01, "backdrop detail: and come back, as near as Settings' distance: %.0f" % sun.directional_shadow_max_distance)
			Settings.hold("graphics", {"shadows": "high", "shadow_distance": 0})
		remove_child(bg)
		check(ChunkView.levels_lighter == 1.0 and ChunkView.shadows_share == 0.0, "backdrop detail: a game's machines are as they were once the menu is gone")
		check(ChunkView.fade_budget == -1, "backdrop detail: chunks cross-fade their levels again once the menu is gone")
		check(is_equal_approx(items.shadows_within, 45.0) and not items.ItemCards.near_look, "backdrop detail: a game's items are as they were once the menu is gone")
		check(flashes.wanted, "backdrop detail: a game's shots' lights cast again once the menu is gone")
		bg.queue_free()
		await get_tree().process_frame
	MenuBackgroundScript.full_detail = full_was
	Settings.release("graphics")
	Settings.release("interface")
	ModelLods.apply_quality(str(Settings.get_value("graphics", "lod_quality")), get_viewport(), float(Settings.get_value("graphics", "lod_distance")))
	TerrainTextures.forget_surfaces()  # (as the next game's handshake does)
	get_viewport().mesh_lod_threshold = threshold_was
	if cam_was != null:
		cam_was.make_current()


func _menu_backdrop_pace() -> void:
	var Pace: Script = MenuBackgroundScript.BackdropPace
	var step_was: int = Pace.step
	# [what, the card's ms, a frame's ms, the steps it has taken after a minute]
	for case: Array in [["a card that keeps up", 9.0, 16.7, 0], ["one held up by something else", 9.0, 30.0, 0],
			["a fast one resting at a low clock", 16.0, 16.7, 0], ["one that isn't measured", 0.0, 40.0, 0],
			["one that is too slow whatever is done", 40.0, 40.0, Pace.STEPS.size() - 1]]:
		var pace: RefCounted = Pace.new()
		pace.start_over()
		var first := -1.0
		var t := 0.0
		while t < 60.0:
			t += case[2] / 1000.0
			if pace.frame(case[2] / 1000.0, case[1], 1.0 / 60.0, t > 5.0) and first < 0.0:
				first = t
		check(Pace.step == int(case[3]), "backdrop pace: %s takes %d steps: %d" % [case[0], case[3], Pace.step])
		check(first < 0.0 or first > 7.0, "backdrop pace: nothing is judged while its models are being made: %.1f s" % first)
	var pace: RefCounted = Pace.new()
	pace.start_over()
	for i in 6000:  # (the card takes 24 ms for the whole picture, and less with its size)
		var share: float = Pace.STEPS[Pace.step][0]
		var ms := 6.0 + 18.0 * share * share
		pace.frame(maxf(ms, 16.7) / 1000.0, ms, 1.0 / 60.0, true)
	check(Pace.step == 2, "backdrop pace: it stops at the first step that is enough: %d" % Pace.step)
	pace.start_over()
	for i in 6000:
		pace.frame(0.0333, 20.0, 1.0 / 30.0, true)
	check(Pace.step == 0, "backdrop pace: a frame limit of 30 is kept to, not 60")
	# The step in the menu's own picture, and none of it in a game's.
	var cam_was := get_viewport().get_camera_3d()
	var threshold_was := get_viewport().mesh_lod_threshold
	Settings.hold("interface", {"backdrop": "default", "backdrop_sounds": false})
	Settings.hold("graphics", {"shadows": "high", "shadow_distance": 0})
	Pace.step = 3
	var bg: Node = MenuBackgroundScript.new()
	add_child(bg)
	await get_tree().process_frame
	check(is_equal_approx(Settings.picture_share, 0.65), "backdrop pace: a later visit starts at the step found: %.2f" % Settings.picture_share)
	if bg._shadows != null:
		check(bg._shadows.quality == "low" and bg._sun.directional_shadow_max_distance <= 60.01, "backdrop pace: small shadows, %.0f tiles" % bg._sun.directional_shadow_max_distance)
	bg._on_setting("graphics", "render_scale")
	check(Pace.step == 0 and Settings.picture_share == 1.0 and (bg._shadows == null or bg._shadows.quality == "high"), "backdrop pace: a graphics setting changed: whole again, and looked at anew")
	Pace.step = 2
	bg._take_step()
	remove_child(bg)
	check(Settings.picture_share == 1.0, "backdrop pace: a game's picture has its whole size")
	bg.queue_free()
	TerrainTextures.forget_surfaces()
	Pace.step = step_was
	Settings.release("graphics")
	Settings.release("interface")
	get_viewport().mesh_lod_threshold = threshold_was
	if cam_was != null:
		cam_was.make_current()
	await get_tree().process_frame


func _menu_backdrop_window() -> void:
	var cam_was := get_viewport().get_camera_3d()
	var list_was := _backdrop_list_folder("user://ui-test-backdrops-window")
	var parsed: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(MOCK_MENU_WORLD))
	parsed["v"] = 1
	parsed["save"] = "world"
	var cam := Camera3D.new()
	add_child(cam)
	cam.look_at_from_position(Vector3(40, 50, 60), Vector3(16, 0, 16))
	parsed["camera"] = BackdropRecorderScript.camera_dict(cam)
	parsed["center"] = [16.0, 16.0]
	cam.free()
	var id: String = BackdropListScript.new_id(1700000000)
	DirAccess.make_dir_recursive_absolute(BackdropListScript.dir)
	BackdropRecorderScript.write(BackdropListScript.path_of(id), parsed)
	BackdropListScript.add(id, "First name", 1700000000)
	Settings.set_value("interface", "backdrop", "default")
	var fe: Node = FrontEndScript.new()
	add_child(fe)
	await get_tree().process_frame
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar hud = null\nvar addons = null\nvar world = null\nvar rig = null\nvar avatar = null\nvar backdrop_recorder = null\nvar _planet_sky = null\nfunc set_game_input(_on: bool) -> void:\n\tpass\n"
	stand.reload()
	var fake_main: Node = stand.new()
	fe.add_child(fake_main)
	fe.main = fake_main
	fe._show_background(true)
	fe._show_backdrop_window()
	var window: Node = fe._overlays.back()
	var row: Node = window.find_child("Buttons", true, false).get_node("Default")
	check((row.get_node("Name") as Label).text == "Default: Zenith's own space platform"
		and (window.find_child("Shown", true, false) as Label).text.begins_with("Shown now: Zenith's own space platform (the default)."),
		"backdrop window: the default is called what it is, a space platform")
	var before: int = BackdropRecorderScript.parses
	_backdrop_use(window, id).pressed.emit()
	window = fe._overlays.back()
	var once: int = BackdropRecorderScript.parses - before
	fe._pop_overlay()
	fe._show_backdrop_window()
	window = fe._overlays.back()
	check(once == 1 and BackdropRecorderScript.parses - before == 1 and fe._background.source == "snapshot",
		"backdrop window: Use reads the file once, opening the window again not at all (%d, %d)" % [once, BackdropRecorderScript.parses - before])
	var shown := window.find_child("Shown", true, false) as Label
	var edit := window.find_child("Buttons", true, false).get_node(id).get_node("Name") as LineEdit
	var texts: Array = [shown.text.get_slice("\n", 0)]
	for to: String in ["Second name", "First name"]:
		edit.text = to
		edit.text_submitted.emit(to)
		texts.append(shown.text.get_slice("\n", 0))
	check(texts == ["Shown now: \"First name\".", "Shown now: \"Second name\".", "Shown now: \"First name\"."] and BackdropListScript.name_of(id) == "First name",
		"backdrop window: a rename shows in Shown now, back again too: %s" % [texts])
	# The camera's turn: on unless switched off, off and on at once behind the window, kept for the next start.
	var bg: Node = fe._background
	var box := window.find_child("Turn", true, false) as CheckBox
	check(box.button_pressed and bg._turning, "backdrop window: the camera turns unless told not to")
	box.button_pressed = false
	check(not bg._turning and Settings.get_value("interface", "backdrop_turn") == false, "backdrop window: unticked it is kept off")
	bg._turned = 0.0
	var from_spot := func() -> Vector2: return Vector2(bg.camera.position.x, bg.camera.position.z) - bg._center
	bg._process(4.0)
	var still: Array = [bg._turned, bg.camera.position.y, from_spot.call().length()]
	box.button_pressed = true
	bg._process(4.0)
	var was: Vector2 = from_spot.call()
	bg._process(10.0)
	var by := rad_to_deg(absf(was.angle_to(from_spot.call())))
	check(bool(Settings.get_value("interface", "backdrop_turn")) and still[0] == 0.0 and absf(by - 30.0) < 0.5,
		"backdrop window: ticked, the camera goes round the view, 30 degrees in 10 s: %.1f" % by)
	check(absf(bg.camera.position.y - still[1]) < 0.01 and absf(from_spot.call().length() - still[2]) < 0.01,
		"backdrop window: at its height and distance")
	var again: Node = MenuBackgroundScript.new()
	add_child(again)
	check(again._turning, "backdrop window: another backdrop turns too, and so it does after a start")
	again.free()
	fe._pop_overlay()
	fe._show_backdrop_window()
	window = fe._overlays.back()
	box = window.find_child("Turn", true, false) as CheckBox
	check(box.button_pressed, "backdrop window: opened again it is still ticked")
	box.button_pressed = false
	for i in 200:
		bg._process(0.1)
	check(not bg._turning and bg._turned == 0.0, "backdrop window: unticked, the camera comes back to where it was")
	# Another file under the same name (written again): read again.
	parsed["save"] = "another world"
	BackdropRecorderScript.write(BackdropListScript.path_of(id), parsed)
	check(BackdropRecorderScript.head(BackdropListScript.path_of(id))["save"] == "another world", "backdrop window: a file written again is read again")
	fe._pop_overlay()

	# The model packs changed in Settings (a look with its own packs): made again once, when Settings closes.
	fe._process(0.0)
	var bg_was: Node = fe._background
	var settings := Control.new()
	fe._settings = settings
	fe._process(0.0)
	fe._settings = null
	fe._process(0.0)
	check(fe._background == bg_was, "backdrop window: Settings closed with the packs unchanged keeps the background")
	fe._settings = settings
	fe._process(0.0)
	ModelPacksScript.version += 2
	fe._process(0.0)
	var during: Node = fe._background
	fe._settings = null
	fe._process(0.0)
	var made: Node = fe._background
	fe._process(0.0)
	check(during == bg_was and made != bg_was and made != null and fe._background == made,
		"backdrop window: the packs changed by a look: the background is made again once, when Settings closes")
	ModelPacksScript.version -= 2
	settings.free()
	fe._show_background(false)
	check(not made.is_inside_tree(), "backdrop window: left for a game, the background is out of the tree before the game is made")
	fe.main = null
	fe.queue_free()
	Settings.reset_value("interface", "backdrop")
	Settings.reset_value("interface", "backdrop_turn")
	_backdrop_list_folder("", list_was)
	TerrainTextures.forget_surfaces()
	if cam_was != null:
		cam_was.make_current()
	await get_tree().process_frame
