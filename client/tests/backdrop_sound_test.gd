extends SceneTree
## The menu backdrop heard (backdrop_sound.gd): which players start with the built-in backdrop, with which files, on which
## buses and how loud; nothing starts all over when the loop does; the tick box, the fades and the player's volumes; the
## clicks' own Sfx untouched; no music; no Factorio: silent, without errors. And the backdrop's settings are everyone's.
##   godot --headless --audio-driver Dummy --path client -s res://tests/backdrop_sound_test.gd [-- --no-factorio] [--part=<name>]
## Prints "BACKDROP SOUND FAILS: 0" when all pass; quits with 1 otherwise. Without an install only the silent part runs.

const TestEnv := preload("res://tests/test_env.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const BackdropSound := preload("res://scripts/menu/backdrop_sound.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")

var MenuBackground: GDScript  # (loaded once the autoloads its scripts name are there)
var _fails := 0


func _initialize() -> void:
	TestEnv.isolate("backdrop-sound")
	_run.call_deferred()


## `-- --part=heard|switched|files|menu|surface|old|graphics`: only that part.
func _part(name: String) -> bool:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--part="):
			return arg.get_slice("=", 1) == name
	return true


func _check(ok: bool, what: String) -> void:
	print(("ok    " if ok else "FAIL  ") + what)
	if not ok:
		_fails += 1


func _run() -> void:
	MenuBackground = load("res://scripts/menu/menu_background.gd")
	_everyones()
	if _part("surface"):
		_left_surface()
	Settings.set_value("interface", "backdrop", "default")
	var clicks := Sfx.new()
	root.add_child(clicks)
	await process_frame
	if SoundBank.available():
		if _part("heard"):
			await _heard(clicks)
		if _part("switched"):
			await _switched_about(clicks)
		if _part("files"):
			await _players_volumes()
			await _other_files()
	else:
		print("no Factorio install: only the silent part")
	if _part("files"):
		await _silent_without_factorio()
	if _part("old"):
		await _old_recording()
	if _part("graphics"):
		await _graphics_changed()
	root.remove_child(clicks)
	clicks.free()
	if _part("menu"):
		await _front_end()
	TestEnv.clean()
	print("BACKDROP SOUND FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)


## Gone to another surface while a backdrop is recorded (a pod landing, say): two places never go into one picture.
func _left_surface() -> void:
	var rec: Node = (load("res://scripts/menu/backdrop_recorder.gd") as GDScript).new()
	var failed := []
	rec.failed.connect(func(reason: String) -> void: failed.append(reason))
	rec.on_message({"t": "protos"})
	rec._on_welcome({"si": 1})
	rec.on_message({"t": "protos"})
	rec.record(Vector2(16, 16), {})
	rec.on_message({"t": "surface", "surface": "nauvis", "si": 1})
	rec.on_message({"t": "plat", "k": 1, "l": [{"i": 1, "sp": 100}]})
	_check(rec.recording() and failed.is_empty(), "the same surface told again, or a platform flying on: it goes on: %s" % [failed])
	rec.on_message({"t": "surface", "surface": "vulcanus", "si": 2})
	_check(not rec.recording() and failed.size() == 1, "another surface while recording: it stops with why: %s" % [failed])
	rec.free()


## A recording of the player's own from 0.3.3: the bridge's lists as they came, not cut, with the lane groups' (`lg`,
## `gs`, `gr`) and the fronts' (`gh`, `pf`) among them. All of it is drawn, in the first loop and after. `--old-backdrop=`:
## another file in the plain JSON form instead of the mock's recording.
func _old_recording() -> void:
	var file := "res://tests/data/mock_menu_world.json"
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--old-backdrop="):
			file = arg.get_slice("=", 1)
	var old: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(file))
	old["v"] = 1
	var units := {}
	var lanes := {}
	var hands := {}
	for m: Dictionary in old["messages"]:
		if m["t"] == "ents":
			for e: Array in m["e"]:
				units["%s %s %s %s" % [e[0], e[1], e[2], e[3]]] = true
		elif m["t"] == "bs":
			for i in range(0, (m.get("lm", []) as Array).size() - 11, 12):
				lanes[int(m["lm"][i])] = true
		elif m["t"] == "ih":
			for i in range(0, (m["l"] as Array).size() - 3, 4):
				hands[i] = true
	var keys: Array = lanes.keys()
	var grouped := 0
	for m: Dictionary in old["messages"]:
		if m["t"] != "bs":
			continue
		var k := int(m.get("k", 0))
		m["lg"] = [7, 0, 2, keys[0], keys[1]]
		m["gs"] = [7, k, 0, 0, 0, 0]
		m["gr"] = [7, k, 1, 0, keys[0], 0]
		m["gh"] = [keys[0], k, 0, 0, 0, 0, 0, 0]
		m["pf"] = [keys[1], k, 0, 0, 0]
		grouped += 1
	var list: GDScript = load("res://scripts/menu/backdrop_list.gd")
	var recorder: GDScript = load("res://scripts/menu/backdrop_recorder.gd")
	var id: String = list.new_id(1700000100)
	DirAccess.make_dir_recursive_absolute(list.dir)
	_check(grouped > 0 and recorder.write(list.path_of(id), old), "a 0.3.3 recording is there, group lists in %d updates" % grouped)
	list.use(id)
	var bg := await _background()
	for loop in 2:
		var there := await _until(func() -> bool: return bg._maker == null and bg._next == bg._live.size() or bg._loop > loop, 20.0)
		var adapter: RefCounted = bg._belt_items.v2_adapter()
		var on_belts: int = adapter.v2_keys().size() if adapter != null else 0
		var items: int = (adapter.eng.call("snapshot") as PackedInt64Array).size() / 5 if adapter != null else 0
		var said := "loop %d: %d of %d entities, %d of %d lanes, %d items, %d arms (%d hands), %d movers" % [loop + 1, bg.world.entities.size(),
			units.size(), on_belts, lanes.size(), items, bg._arms._arms.size(), hands.size(), bg._movers._movers.size()]
		print("      " + said)
		_check(there and bg.source == "snapshot" and bg.world.entities.size() == units.size() and on_belts == lanes.size() and items > 0
			and bg._arms._arms.size() >= hands.size() and bg._movers._movers.size() > 0, "a 0.3.3 recording: all there, " + said)
		bg._clock = bg._length
		await _frames(30)
	_drop(bg)
	Settings.set_value("interface", "backdrop", "default")
	DirAccess.remove_absolute(list.path_of(id))


## Changed on the settings page over the menu: the backdrop's layers take the new values at once.
func _graphics_changed() -> void:
	Settings.set_value("interface", "backdrop", "default")
	var bg := await _background()
	var layer: Node = bg._layers.decoratives
	var tracers: GDScript = bg._layers.WeaponFx
	var was: Array = [layer.enabled, layer.distance, tracers.tracers_setting]
	Settings.set_value("graphics", "decoratives", not was[0])
	Settings.set_value("graphics", "decorative_distance", 64.0 if was[1] != 64.0 else 96.0)
	Settings.set_value("graphics", "bullet_tracers", not was[2])
	var now: Array = [layer.enabled, layer.distance, tracers.tracers_setting]
	_check(now[0] != was[0] and now[1] != was[1] and now[2] != was[2], "decoratives and tracers follow the settings page: %s, then %s" % [was, now])
	for key: String in ["decoratives", "decorative_distance", "bullet_tracers"]:
		Settings.reset_value("graphics", key)
	_drop(bg)


## No part of the backdrop's settings may ask for the testing tools (Settings.dev_tools()): they are every player's.
func _everyones() -> void:
	for file: String in DirAccess.get_files_at("res://scripts/menu"):
		if file.ends_with(".gd") and (file.begins_with("backdrop_") or file == "menu_background.gd"):
			_check(not FileAccess.get_file_as_string("res://scripts/menu/" + file).contains("dev_tools"), "%s: not behind the testing tools" % file)
	var source := FileAccess.get_file_as_string("res://scripts/menu/front_end.gd")
	for part in source.split("\nfunc "):
		var head := part.get_slice("(", 0)
		if head.contains("backdrop") or head == "_show_background":
			_check(not part.contains("dev_tools"), "front_end.gd %s: not behind the testing tools" % head)
	_check(Settings.get_value("interface", "backdrop_turn") == true and Settings.get_value("interface", "backdrop_sounds") == true,
		"a new player's backdrop turns and is heard")


func _background() -> Node:
	var bg: Node = MenuBackground.new()
	root.add_child(bg)
	while bg._maker != null:
		await process_frame
	return bg


func _heard(clicks: Node) -> void:
	var bg := await _background()
	var sfx: Node = bg._layers.fx.sfx
	var sound: RefCounted = bg._layers.sound
	_check(Sfx.instance == clicks, "the clicks' Sfx stays the one asked for by name")
	_check(sound.gain() < 0.5, "it starts quiet: %.2f" % sound.gain())
	var per := []  # one-shots in each half second of the file, by loop
	var was: int = sfx._played
	var files := {}
	var buses := {}
	var loops := {}
	var starts := {}  # a loop's file -> how often a voice began it
	var voice_was := {}
	var until := Time.get_ticks_msec() + 19000
	var step := -1
	while Time.get_ticks_msec() < until or (int(bg._loop) < 2 and Time.get_ticks_msec() < until + 15000):  # (a busy PC reads the file slowly)
		await process_frame
		var now := int(bg._loop) * 100 + int(bg._clock * 2.0)
		if now != step:
			step = now
			per.append([int(bg._loop), int(bg._clock * 2.0), 0])
		per[-1][2] += int(sfx._played) - was
		was = sfx._played
		for i in sfx._loops.size():
			var v: Object = sfx._loops[i]
			if v.player.playing:
				loops[v.path] = [String(v.player.bus), v.player.volume_db]
				if voice_was.get(i) != v.key:
					starts[v.path] = int(starts.get(v.path, 0)) + 1
			voice_was[i] = v.key if v.player.playing else null
		for s: Object in sfx._shots:
			if s.player.playing:
				buses[String(s.player.bus)] = true
	files = sfx._last_played.duplicate()
	print("one-shots a half second [loop, half second, plays]: %s" % [per])
	print("one-shot files: %s" % [files.keys()])
	print("loops: %s" % [loops])
	print("loop starts: %s" % [starts])
	_check(sound.gain() == 1.0, "faded in")
	_check(not loops.is_empty() and not files.is_empty(), "machines hum (%d files) and things happen (%d files)" % [loops.size(), files.size()])
	var all_buses := buses.keys() + loops.values().map(func(l: Array) -> String: return l[0])
	_check(all_buses.all(func(b: String) -> bool: return b.begins_with(BackdropSound.PREFIX)), "all through the backdrop's buses: %s" % [buses.keys()])
	_check((files.keys() + loops.keys()).all(func(f: String) -> bool: return not SoundBank.locate(f).is_empty()), "every file is the player's own install's")
	_check(int(bg._loop) >= 2, "it looped: %d" % int(bg._loop))
	# The loop's first second is no louder in new sounds than the busiest other second of it.
	var edge := 0
	var other := 0
	for i in per.size() - 1:
		var both: int = per[i][2] + per[i + 1][2]
		if per[i][0] >= 1 and per[i][1] == 0:
			edge = maxi(edge, both)
		elif per[i][0] >= 1 and per[i + 1][1] != 0:
			other = maxi(other, both)
	_check(edge <= other + 2, "no burst as the loop starts over: %d sounds in its first second, at most %d in another" % [edge, other])
	_check(not sfx.ambience._music.playing and not sfx.ambience._music_on(), "no music")
	# How loud: Factorio's levels, before the player's own bus.
	for bus: String in BackdropSound.LEVELS:
		var i := AudioServer.get_bus_index(BackdropSound.PREFIX + bus)
		var level := db_to_linear(AudioServer.get_bus_volume_db(i))
		_check(AudioServer.get_bus_send(i) == StringName(bus) and AudioServer.get_bus_index(bus) >= 0
			and absf(level - 0.5 * float(BackdropSound.LEVELS[bus])) < 0.001, "%s: at %.2f, through the player's %s volume" % [bus, level, bus])
	# The option, live; and front_end.gd's fade.
	Settings.set_value("interface", "backdrop_sounds", false)
	var t := Time.get_ticks_msec()
	while not sfx.silent and Time.get_ticks_msec() < t + 5000:
		await process_frame
	_check(sfx.silent and sound.gain() == 0.0 and sfx.busy_loops() == 0, "unticked: faded out and stopped")
	was = sfx._played
	for i in 60:
		await process_frame
	_check(sfx._played == was, "and nothing more is played")
	Settings.set_value("interface", "backdrop_sounds", true)
	t = Time.get_ticks_msec()
	while (sound.gain() < 1.0 or sfx.busy_loops() == 0) and Time.get_ticks_msec() < t + 8000:
		await process_frame
	_check(not sfx.silent and sound.gain() == 1.0 and sfx.busy_loops() > 0, "ticked again: heard again")
	bg.let_sounds(false)
	t = Time.get_ticks_msec()
	while bg.sounding() and Time.get_ticks_msec() < t + 5000:
		await process_frame
	_check(not bg.sounding(), "a game starting: faded out")
	root.remove_child(bg)
	bg.free()
	_check(Sfx.instance == clicks and is_instance_valid(clicks), "the backdrop gone, the clicks' Sfx still is")
	# The older built-in one, which has no sound list of its own.
	Settings.set_value("interface", "backdrop", "default-aquilo")
	bg = await _background()
	for i in 200:
		await process_frame
	_check(MenuBackground.built_in() == "default-aquilo" and bg.source == "default" and not bg._layers.fx.sfx.silent, "the backdrop before 0.3.4 is heard too")
	root.remove_child(bg)
	bg.free()
	Settings.set_value("interface", "backdrop", "default")
	# --menu-backdrop-sounds=off
	BackdropSound.wanted = false
	bg = await _background()
	for i in 30:
		await process_frame
	_check(bg._layers.fx.sfx.silent and bg._layers.fx.sfx._shots.is_empty(), "--menu-backdrop-sounds=off: no players made")
	BackdropSound.wanted = true
	root.remove_child(bg)
	bg.free()


func _silent_without_factorio() -> void:
	var icons: GDScript = load("res://scripts/world/item_icons.gd")
	var dir_was: String = icons.data_dir
	var searched_was: bool = icons._searched
	icons.data_dir = ""
	icons._searched = true
	var bg := await _background()
	for i in 60:
		await process_frame
	_check(bg._layers.fx.sfx.silent and not bg.sounding() and bg.world.entities.size() > 50, "no Factorio install: drawn, silent")
	root.remove_child(bg)
	bg.free()
	icons.data_dir = dir_was
	icons._searched = searched_was


var _slowest := 0  # ms, the longest frame since it was set to 0
var _frame_was := 0


func _time_frame() -> void:
	var now := Time.get_ticks_msec()
	if _frame_was > 0:
		_slowest = maxi(_slowest, now - _frame_was)
	_frame_was = now


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _until(done: Callable, seconds := 6.0) -> bool:
	var end := Time.get_ticks_msec() + int(seconds * 1000.0)
	var last := Engine.get_process_frames() + int(seconds * 20.0)
	while not done.call():
		if Time.get_ticks_msec() > end and Engine.get_process_frames() > last:  # (a busy PC: long frames, few of them)
			return false
		await process_frame
	return true


func _drop(bg: Node) -> void:
	root.remove_child(bg)
	bg.free()


func _level(bus: String) -> float:
	return db_to_linear(AudioServer.get_bus_volume_db(AudioServer.get_bus_index(BackdropSound.PREFIX + bus)))


## The tick box pressed quickly and in the middle of a fade; another backdrop while one is heard; then a real game's Fx,
## which is the one everything asks for by name, with its own buses and its doors and steps heard.
func _switched_about(clicks: Node) -> void:
	var notes: GDScript = load("res://scripts/fx/sound_notes.gd")
	var bg := await _background()
	var sfx: Node = bg._layers.fx.sfx
	var sound: RefCounted = bg._layers.sound
	await _until(func() -> bool: return sound.gain() > 0.3)
	var jump := 0.0
	var was: float = sound.gain()
	for i in 40:
		Settings.set_value("interface", "backdrop_sounds", i % 2 == 1)
		for j in 1 + i % 4:
			await process_frame
			jump = maxf(jump, absf(sound.gain() - was))
			was = sound.gain()
	_check(jump <= 0.1 / BackdropSound.FADE_OUT + 0.001 and was > 0.0 and not sfx.silent, "ticked on and off quickly: it fades from where it is (%.2f a frame at most)" % jump)
	Settings.set_value("interface", "backdrop_sounds", false)
	await _until(func() -> bool: return sound.gain() < was * 0.6)
	Settings.set_value("interface", "backdrop_sounds", true)
	_check(await _until(func() -> bool: return sound.gain() == 1.0 and sfx.busy_loops() > 0) and not sfx.silent, "ticked again in the middle of the fade: heard whole again")
	Settings.set_value("interface", "backdrop_sounds", false)
	bg.let_sounds(false)
	_check(await _until(func() -> bool: return sfx.silent), "unticked and a game starting at once: silent")
	bg.let_sounds(true)
	await _frames(20)
	_check(sfx.silent and not bg.sounding() and notes.sink == null, "back at the menu, unticked still: silent still")
	Settings.set_value("interface", "backdrop_sounds", true)
	await _until(func() -> bool: return sound.gain() == 1.0)
	_check(notes.sink == bg._layers.fx.event_sounds, "its doors and steps are told to it while it is heard")
	await _half_a_scan(bg)
	# Another one chosen (front_end.gd _rebuild_background: out of the tree, freed at the frame's end, the next one in).
	var buses := AudioServer.bus_count
	Settings.set_value("interface", "backdrop", "default-aquilo")
	root.remove_child(bg)
	bg.queue_free()
	_check(notes.sink == null and not sfx._shots.any(func(s: Object) -> bool: return s.player.playing), "another one chosen: the first is silent at once")
	bg = await _background()
	var first := -1.0
	for i in 600:
		if not bg._layers.fx.sfx.silent:
			first = _level("Environment")
			break
		await process_frame
	_check(first >= 0.0 and first < 0.1, "the other one fades in from nothing: %.3f" % first)
	_check(AudioServer.bus_count == buses, "with the same buses")
	await _until(func() -> bool: return bg._layers.sound.gain() == 1.0)
	_check(notes.sink == bg._layers.fx.event_sounds and Sfx.instance == clicks, "the other one is told its doors, the clicks' Sfx is still the clicks'")
	var fx_script: GDScript = load("res://scripts/fx/fx.gd")
	# A game starting (front_end.gd _enter_game): the backdrop out of the tree, the game's Fx in, the backdrop freed after.
	root.remove_child(bg)
	bg.queue_free()
	var game: Node = fx_script.new()
	root.add_child(game)
	await _frames(3)
	var own: Node = game.sfx
	_check(Sfx.instance == own and notes.sink == game.event_sounds and not own.silent and not game.event_sounds.silent and not game.flame_sound.silent,
		"in a game its own Sfx is the one asked for by name, and its doors and steps are heard")
	_check(own.bus_prefix == "" and own.ambience.bus_prefix == "" and String(own.ambience._oneshot.bus) == "Wind",
		"a game's sounds have no bus of the backdrop's")
	_check(own._loops.size() == maxi(FxSettings.max_voices, Sfx.POOL_MIN_LOOPS) and own._loops.all(func(v: Object) -> bool: return String(v.player.bus) == "Environment"),
		"a game's machines: %d voices through the Environment volume" % own._loops.size())
	_check(own.process_mode == Node.PROCESS_MODE_INHERIT and own.ambience.process_mode == Node.PROCESS_MODE_INHERIT
		and game.event_sounds.process_mode == Node.PROCESS_MODE_INHERIT and own.is_processing(), "a game's sounds run")
	var played: int = own._played
	var shot := ["base/sound/fight/medium-explosion-1.ogg", "base/sound/fight/medium-explosion-2.ogg"]
	_check(await _until(func() -> bool:
		own.play_at(shot[own._played % 2], own.listener_position(), 1.0, 0.0, 1.0, "Explosions")
		return int(own._played) > played), "a game's explosion plays")
	_check(own._shots.any(func(s: Object) -> bool: return String(s.player.bus) == "Explosions"), "through the Explosions volume")
	var music_was: float = FxSettings.volumes["music"]
	FxSettings.volumes["music"] = 0.5
	own.ambience.set_planet("nauvis")
	_check(own.ambience._music_on(), "a game has its music")
	FxSettings.volumes["music"] = music_was
	root.remove_child(game)
	game.free()
	_check(notes.sink == null and Sfx.instance == null, "the game left: nothing of it is kept")
	Sfx.instance = clicks  # (front_end.gd makes the menu a new one)


## The loop starting over in the middle of a scan of the machines (fx.gd _scan_step, a slice a frame): the ones that hum hum on.
func _half_a_scan(bg: Node) -> void:
	var fx: Node = bg._layers.fx
	var sfx: Node = fx.sfx
	var whole := func() -> void:  # a scan to its end, all in this frame
		fx._scan_step(1.0)
		for i in 5000:
			if not fx._sl_active:
				return
			fx._scan_step(0.0)
	var humming := func() -> Array:
		var keys: Array = []
		for v: Object in sfx._loops:
			if v.key is int and v.wanted and v.player.playing and bg.world.entities.has(v.key):
				keys.append(v.key)
		return keys
	var halves := 0
	var dropped := {}
	var most := 0
	for round_ in 12:
		await process_frame
		whole.call()
		whole.call()
		var before: Array = humming.call()
		most = maxi(most, before.size())
		# (A scan of so few ends in one frame on a quick PC: begun by hand, with units that are gone behind the real ones.)
		var here: Vector3 = sfx.listener_position()
		fx._reset_scan_slice()
		fx._sl_focus = Vector2(here.x, here.z)
		fx._sl_units = Array(bg.world.working_near(fx._sl_focus, fx.SMOKE_RANGE))
		var real: int = fx._sl_units.size()
		for i in 400:
			fx._sl_units.append(-1 - i)
		fx._sl_playing = sfx.active_loop_keys()
		fx._sl_active = true
		fx._ensure_native().call("fx_scan_begin", here.x, here.z, fx.SMOKE_RANGE, fx.HEARING)
		while fx._sl_idx < real * (1 + round_ % 3) / 3:
			fx._scan_step(0.0)
		if not fx._sl_active or fx._sl_states.is_empty():
			continue
		halves += 1
		fx.start_sounds_over()
		whole.call()
		var now: Array = humming.call()
		for key: int in before:
			if not now.has(key):
				dropped[key] = true
	_check(halves > 0 and most > 3 and dropped.is_empty(), "the loop starting over in the middle of a scan (%d times): none of up to %d hums drops out: %s" % [halves, most, dropped.keys()])


## The settings' volumes and mutes hold for the backdrop, and are left as they were by its fades.
func _players_volumes() -> void:
	Settings.set_value("interface", "backdrop", "default")
	FxSettings.set_volume("explosions", 0.0)
	FxSettings.set_volume("environment", 0.25)
	FxSettings.set_enabled("weapons", false)
	var bg := await _background()
	await _until(func() -> bool: return bg._layers.sound.gain() == 1.0)
	var own := func(bus: String) -> int: return AudioServer.get_bus_index(bus)
	_check(AudioServer.is_bus_mute(own.call("Explosions")) and AudioServer.is_bus_mute(own.call("Weapons")) and not AudioServer.is_bus_mute(own.call("Environment"))
		and absf(db_to_linear(AudioServer.get_bus_volume_db(own.call("Environment"))) - 0.25) < 0.001, "the player's volumes and mutes stay under the backdrop's")
	FxSettings.set_volume("master", 0.0)
	await _frames(5)
	_check(AudioServer.is_bus_mute(0) and bg._layers.sound.gain() == 1.0, "all muted while it plays: muted")
	bg.let_sounds(false)
	await _until(func() -> bool: return not bg.sounding())
	_check(AudioServer.is_bus_mute(0) and absf(db_to_linear(AudioServer.get_bus_volume_db(own.call("Environment"))) - 0.25) < 0.001, "its fade changes none of them")
	_drop(bg)
	for key: String in ["explosions", "environment", "master"]:
		Settings.reset_value("sound", key)
	FxSettings.set_enabled("weapons", true)


## What a player has stored: a turn switched off, a recording of their own without the `steps` and `eprops` a newer one
## has, on the ground; and --menu-backdrop-layers=off, which draws nothing that could be heard.
func _other_files() -> void:
	var recorder: GDScript = load("res://scripts/menu/backdrop_recorder.gd")
	var list: GDScript = load("res://scripts/menu/backdrop_list.gd")
	var layers: GDScript = load("res://scripts/menu/backdrop_layers.gd")
	var old: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(list.BUILT_IN["default-aquilo"][0]))
	old["messages"] = (old["messages"] as Array).filter(func(m: Dictionary) -> bool: return str(m["t"]) not in ["steps", "eprops"])
	old["space"] = false
	old["planet"] = "nauvis"
	var id: String = list.new_id(1700000000)
	DirAccess.make_dir_recursive_absolute(list.dir)
	_check(recorder.write(list.path_of(id), old), "an older recording is there")
	list.use(id)
	Settings.set_value("interface", "backdrop_turn", false)
	var bg := await _background()
	var sfx: Node = bg._layers.fx.sfx
	_check(bg.source == "snapshot" and not bg._turning and str(Settings.get_value("interface", "backdrop")) == id, "a stored backdrop and a stored turn off stay as they were")
	_check(await _until(func() -> bool: return bg._layers.sound.gain() == 1.0 and sfx.busy_loops() > 0 and not sfx.ambience._base.is_empty(), 12.0), "a recording without a sound list is heard, with its planet's air")
	_check(sfx.ambience._base.all(func(b: Array) -> bool: return String((b[0] as AudioStreamPlayer).bus).begins_with(BackdropSound.PREFIX)), "the air through the backdrop's buses")
	FxSettings.set_volume("music", 1.0)
	await _frames(60)
	_check(FxSettings.volumes["music"] == 1.0 and not sfx.ambience._music.playing and not sfx.ambience._music_on(), "no music on a planet with the music on")
	Settings.reset_value("sound", "music")
	_check(bg._turned == 0.0, "it didn't turn")
	_drop(bg)
	Settings.reset_value("interface", "backdrop_turn")
	# The file gone: the default instead, heard too.
	DirAccess.remove_absolute(list.path_of(id))
	bg = await _background()
	_check(bg.source == "default" and MenuBackground.built_in() == "default", "the stored one's file gone: the default")
	_drop(bg)
	Settings.set_value("interface", "backdrop", "default")
	layers.wanted = false
	bg = await _background()
	bg.let_sounds(true)
	Settings.set_value("interface", "backdrop_sounds", false)
	Settings.set_value("interface", "backdrop_sounds", true)
	await _frames(10)
	_check(bg._layers == null and not bg.sounding(), "--menu-backdrop-layers=off: silent, no errors")
	bg.let_sounds(false)
	_drop(bg)
	layers.wanted = true


## front_end.gd: Menu backdrop opened in a game changes the setting and makes no background there; a game starting quiets
## the menu's and the menu's return brings the sounds back.
func _front_end() -> void:
	Settings.set_value("interface", "backdrop", "default")
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar hud = null\nvar addons = null\nvar world = null\nvar rig = null\nvar avatar = null\nvar backdrop_recorder = null\nfunc set_game_input(_on: bool) -> void:\n\tpass\n"
	stand.reload()
	var script: GDScript = load("res://scripts/menu/front_end.gd")
	var fe: Node = script.new()
	root.add_child(fe)
	var main: Node = stand.new()
	fe.add_child(main)
	fe.main = main
	fe.state = script.State.PLAYING
	fe._show_backdrop_window()
	var window: Node = fe._overlays.back()
	for b: Node in window.find_children("Use", "Button", true, false):
		if not (b as Button).disabled:
			(b as Button).pressed.emit()
			break
	var used := str(Settings.get_value("interface", "backdrop"))
	await _frames(3)
	_check(used == "default-aquilo" and fe._background == null and main.find_child("MenuBackground", true, false) == null, "in a game Use keeps the choice and draws no menu there: %s" % used)
	fe._clear_overlays()
	fe._rebuild_background()
	_check(fe._background == null, "nor does a change of the models")
	fe.state = script.State.MENU
	fe._show_background(true)
	var bg: Node = fe._background
	_check(MenuBackground.built_in() == "default-aquilo" and bg.source == "default" and Sfx.instance == fe._sfx, "back at the menu it is shown, the clicks have their Sfx")
	if SoundBank.available():
		_check(await _until(func() -> bool: return bg._layers.sound.gain() == 1.0, 12.0), "and heard")
		fe.state = script.State.BUSY
		_check(await _until(func() -> bool: return not bg.sounding() and bg._layers.fx.sfx.silent), "a game starting: quiet")
		fe.state = script.State.MENU
		_check(await _until(func() -> bool: return bg._layers.sound.gain() == 1.0), "it didn't start: heard again")
	fe._show_background(false)
	await _frames(3)
	_check(Sfx.instance == null and not is_instance_valid(bg), "the menu left: nothing of it stays")
	fe.main = null
	root.remove_child(fe)
	fe.free()
	await _leaving(script)


## Connecting to a server and quitting fade the backdrop out first, once each however often they are pressed. A front_end.gd
## that stops where the game would start and where the program would end.
func _leaving(script: GDScript) -> void:
	var stub := GDScript.new()
	stub.source_code = """extends "res://scripts/menu/front_end.gd"
signal never
var entered: Array = []
var quieted := 0
func _enter_game(host: String, _port: int, _listen: int, _title: String) -> void:
	entered.append([host, _background != null and _background.sounding()])
	state = State.CONNECTING
func _quiet_backdrop() -> void:
	await super()
	quieted += 1
	if _quitting:
		await never
"""
	_check(stub.reload() == OK, "front_end.gd with its ends taken off")
	var fe: Node = stub.new()
	root.add_child(fe)
	var main := Node.new()
	fe.add_child(main)
	fe.main = main
	var heard := SoundBank.available()
	# (front_end.gd gives a fade 0.7 s: with a frame longer than backdrop_sound.gd counts, a busy PC doesn't finish it.)
	process_frame.connect(_time_frame)
	fe.state = script.State.MENU
	fe._show_background(true)
	if heard:
		await _until(func() -> bool: return fe._background._layers.sound.gain() == 1.0, 12.0)
		var t := Time.get_ticks_msec()
		_slowest = 0
		fe._connect_address("192.168.255.1", 34200)
		fe._connect_address("192.168.255.1", 34200)
		_check(fe.state == script.State.BUSY and fe.entered.is_empty(), "connecting: the sounds fade before the game")
		_check(await _until(func() -> bool: return not fe.entered.is_empty(), 3.0) and (Time.get_ticks_msec() - t < 1500 or _slowest > 100), "then it connects (%d ms)" % (Time.get_ticks_msec() - t))
		await _frames(10)
		_check(fe.entered == [["192.168.255.1", false]] or (fe.entered.size() == 1 and _slowest > 100), "once, with nothing heard any more: %s (the longest frame %d ms)" % [fe.entered, _slowest])
		fe.entered.clear()
		fe.state = script.State.MENU
		await _until(func() -> bool: return fe._background._layers.sound.gain() > 0.5)
		# Cancelled, or the program closed, in the middle of that fade: no game.
		fe._connect_address("192.168.255.1", 34200)
		await process_frame
		fe.state = script.State.MENU
		await _until(func() -> bool: return not fe._background.sounding(), 1.0)
		await _until(func() -> bool: return fe._background._layers.sound.gain() == 1.0)
		_check(fe.entered.is_empty(), "back at the menu in the middle of it: no game")
	Settings.set_value("interface", "backdrop_sounds", false)
	await _until(func() -> bool: return not fe._background.sounding())
	fe._connect_address("192.168.255.1", 34200)
	_check(fe.entered.size() == 1, "nothing heard: it connects at once")
	Settings.set_value("interface", "backdrop_sounds", true)
	fe.entered.clear()
	fe.state = script.State.MENU
	if heard:
		await _until(func() -> bool: return fe._background._layers.sound.gain() == 1.0)
		var guard: GDScript = load("res://scripts/menu/exit_guard.gd")
		guard._thread = Thread.new()  # (armed already: this program goes on)
		fe.quieted = 0
		_slowest = 0
		fe._quit(false)
		fe._quit(true)
		_check(fe._quitting and fe.quieted == 0 and fe._background.sounding(), "quitting: the sounds fade first")
		fe._connect_address("192.168.255.1", 34200)
		_check(await _until(func() -> bool: return fe.quieted > 0, 2.0) and (fe._background._layers.sound.gain() < 0.3 or _slowest > 100),
			"in under a second (%.2f left, the longest frame %d ms)" % [fe._background._layers.sound.gain(), _slowest])
		fe._quit(false)
		await _frames(10)
		_check(fe.quieted == 1 and fe.entered.is_empty(), "pressed three times it quits once, and no game starts meanwhile")
		guard._thread = null
	process_frame.disconnect(_time_frame)
	fe._show_background(false)
	fe.main = null
	root.remove_child(fe)
	fe.free()
