extends SceneTree
## Factorio's utility sound table (utility_sounds.gd) and Sfx.play_utility() (sfx.gd), on a stand-in install
## whose `core/prototypes/utility-sounds.lua` is made up here in both of the real file's forms (the prototype
## table's keys and the add_utility_sound helpers' calls); every sound is the test's own tone
## (sound_fixtures.gd), never Factorio's. Checks each name's files, volume, priority, aggregation and
## category/bus, a name whose file is missing left out, names with `-` or `_`, an unknown name silent (said
## once), GUI sounds on the UI bus at the table's volume, a game effect positional on Effects, aggregation
## (max_count with remove), and that copy / paste settings (and the bridge's `ui_sfx` name) play their
## table's files.
##   godot --headless --audio-driver Dummy --path client -s res://tests/utility_sounds_test.gd
## Prints "UTILITY SOUNDS FAILS: 0" when all pass; quits with 1 otherwise.

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const UtilitySounds := preload("res://scripts/fx/utility_sounds.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const Tones := preload("res://tests/sound_fixtures.gd")
const TestEnv := preload("res://tests/test_env.gd")

## The made-up file: the real one's shapes (helpers, a table with nested vibration data, sound_variations
## calls, an InterruptibleSound), Zenith's own file names.
const LUA := [
	"require(\"sound-util\")",
	"local function add_utility_sound(name, filename, volume, priority, modifiers)",
	"  data.raw[\"utility-sounds\"][\"default\"][name] =",
	"  {",
	"    filename = filename,",
	"    volume = volume,",
	"    aggregation = {max_count = 3, remove = true},",
	"    priority = priority,",
	"    modifiers = modifiers",
	"  }",
	"end",
	"",
	"local function add_utility_sound_with_vibration(name, filename, volume, priority, modifiers, vibration_file, vibration_gain)",
	"  data.raw[\"utility-sounds\"][\"default\"][name] =",
	"  {",
	"    switch_vibration_data = {gain = vibration_gain, filename = vibration_file},",
	"    filename = filename,",
	"    volume = volume,",
	"    aggregation = {max_count = 2, remove = true},",
	"    priority = priority",
	"  }",
	"end",
	"",
	"data:extend(",
	"{",
	"  {",
	"    type = \"utility-sounds\",",
	"    name = \"default\",",
	"    axe_mining_ore =",
	"    {",
	"      switch_vibration_data =",
	"      {",
	"        filename = \"__core__/sound/zt-axe.bnvib\"",
	"      },",
	"      variations = sound_variations(\"__core__/sound/zt-axe\", 2, 0.4),",
	"      priority = 64",
	"    },",
	"    metal_walking_sound = sound_variations(\"__core__/sound/zt-step\", 2, 0.6),",
	"    new_objective = {filename = \"__core__/sound/zt-objective.ogg\", volume = 0.9},",
	"    inventory_move =",
	"    {",
	"      filename = \"__core__/sound/zt-move.ogg\",",
	"      aggregation = {max_count = 1, remove = true}",
	"    },",
	"    default_driving_sound =",
	"    {",
	"      sound =",
	"      {",
	"        filename = \"__core__/sound/zt-drive.ogg\", volume = 0.6",
	"      },",
	"      fade_ticks = 6",
	"    },",
	"    machine_gui_close = {filename = \"__core__/sound/zt-not-there.ogg\", volume = 0.29},",
	"  }",
	"})",
	"add_utility_sound_with_vibration(\"build_small\", \"__core__/sound/zt-build.ogg\", 0.7, 64, {volume_multiplier(\"main-menu\", 0.64)}, \"__core__/sound/zt-build.bnvib\", 0.2)",
	"add_utility_sound(\"gui_click\", \"__core__/sound/zt-click.ogg\")",
	"add_utility_sound(\"gui_toggle\", \"__core__/sound/zt-toggle.ogg\", 0.3)",
	"add_utility_sound(\"cannot_build\", \"__core__/sound/zt-cannot.ogg\")",
	"add_utility_sound(\"alert_destroyed\", \"__core__/sound/zt-alert.ogg\", 0.5)",
	"add_utility_sound(\"deconstruct_robot\", \"__core__/sound/zt-robot.ogg\", 0.25, 64)",
	"add_utility_sound(\"paste_activated\", \"__core__/sound/zt-paste.ogg\")",
	"add_utility_sound(\"entity_settings_pasted\", \"__core__/sound/zt-paste.ogg\")",
	"add_utility_sound(\"entity_settings_copied\", \"__core__/sound/zt-copy.ogg\", nil, 64)",
]
const FILES := ["zt-axe-1", "zt-axe-2", "zt-step-1", "zt-step-2", "zt-objective", "zt-move", "zt-drive", "zt-build",
	"zt-click", "zt-toggle", "zt-cannot", "zt-alert", "zt-robot", "zt-paste", "zt-copy"]

var fails := 0
var _sfx = null
var _started := false


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("utility-sounds-test")
	var install := ProjectSettings.globalize_path("user://utility-sounds/install")
	var tone := Tones.bytes(Tones.SHORT)
	var long := Tones.bytes(Tones.LONG)
	_write(install.path_join("base/sound/zt-base.ogg"), tone)  # SoundBank.available() looks for base/sound
	_write(install.path_join("base/info.json"), '{"name": "base", "version": "2.1.0"}'.to_utf8_buffer())
	for f: String in FILES:
		_write(install.path_join("core/sound/%s.ogg" % f), long)
	var text := "\n".join(PackedStringArray(LUA))
	_write(install.path_join(UtilitySounds.FILE), text.to_utf8_buffer())
	ItemIcons.data_dir = install
	ItemIcons._searched = true
	ModelPacks.PackCheck.test_install = ""
	ModelPacks.configure("", [], [])
	UtilitySounds.reset()

	_table(text)
	_sfx = Sfx.new()
	root.add_child(_sfx)
	_sfx.set_listener(Vector2.ZERO, null)


func _process(_delta: float) -> bool:
	if _started:
		return false
	_started = true
	_play()
	print("UTILITY SOUNDS FAILS: %d" % fails)
	_sfx.stop_all()
	quit(1 if fails > 0 else 0)
	return false


## The table as read: both forms, volumes, priorities, aggregation, categories.
func _table(text: String) -> void:
	var parsed := UtilitySounds.parse(text)
	var want := ["axe_mining_ore", "metal_walking_sound", "new_objective", "inventory_move", "default_driving_sound",
		"machine_gui_close", "build_small", "gui_click", "gui_toggle", "cannot_build", "alert_destroyed", "deconstruct_robot",
		"paste_activated", "entity_settings_pasted", "entity_settings_copied"]
	for n: String in want:
		check(parsed.has(n), "parsed has %s (%s)" % [n, parsed.keys()])
	check(parsed.size() == want.size(), "only the table's names: %s" % [parsed.keys()])
	# The table's keys.
	var axe: SoundBank.SoundDef = parsed.get("axe_mining_ore")
	check(axe != null and axe.files == PackedStringArray(["core/sound/zt-axe-1.ogg", "core/sound/zt-axe-2.ogg"])
		and is_equal_approx(axe.min_volumes[0], 0.4) and axe.priority == 64 and axe.max_count == 0,
		"axe_mining_ore: two variations at 0.4, priority 64, no aggregation, not the .bnvib")
	var walk: SoundBank.SoundDef = parsed.get("metal_walking_sound")
	check(walk != null and walk.files.size() == 2 and is_equal_approx(walk.max_volumes[1], 0.6), "metal_walking_sound = sound_variations(...): 2 at 0.6")
	var obj: SoundBank.SoundDef = parsed.get("new_objective")
	check(obj != null and obj.files == PackedStringArray(["core/sound/zt-objective.ogg"]) and is_equal_approx(obj.min_volumes[0], 0.9), "new_objective at 0.9")
	var move: SoundBank.SoundDef = parsed.get("inventory_move")
	check(move != null and move.max_count == 1 and move.remove and is_equal_approx(move.min_volumes[0], 1.0), "inventory_move: own aggregation max_count 1, remove; volume 1")
	var drive: SoundBank.SoundDef = parsed.get("default_driving_sound")
	check(drive != null and drive.files == PackedStringArray(["core/sound/zt-drive.ogg"]) and is_equal_approx(drive.min_volumes[0], 0.6),
		"default_driving_sound: the InterruptibleSound's sound")
	# The helpers' calls, each with its helper's aggregation.
	var build: SoundBank.SoundDef = parsed.get("build_small")
	check(build != null and build.files == PackedStringArray(["core/sound/zt-build.ogg"]) and is_equal_approx(build.min_volumes[0], 0.7)
		and build.priority == 64 and build.max_count == 2 and build.remove, "build_small: with_vibration helper, 0.7, priority 64, its helper's max_count 2")
	var click: SoundBank.SoundDef = parsed.get("gui_click")
	check(click != null and is_equal_approx(click.min_volumes[0], 1.0) and click.priority == 127 and click.max_count == 3 and click.remove,
		"gui_click: no volume given = 1.0, default priority, the helper's max_count 3 remove")
	check(is_equal_approx((parsed["gui_toggle"] as SoundBank.SoundDef).min_volumes[0], 0.3), "gui_toggle at 0.3")
	check(is_equal_approx((parsed["deconstruct_robot"] as SoundBank.SoundDef).min_volumes[0], 0.25), "deconstruct_robot at 0.25")
	var copied: SoundBank.SoundDef = parsed.get("entity_settings_copied")
	check(copied != null and is_equal_approx(copied.min_volumes[0], 1.0) and copied.priority == 64, "entity_settings_copied: volume nil = 1.0, priority 64")
	var pasted: SoundBank.SoundDef = parsed.get("entity_settings_pasted")
	var activated: SoundBank.SoundDef = parsed.get("paste_activated")
	check(pasted != null and activated != null and pasted.files == activated.files and pasted.key != activated.key,
		"two names on one file aggregate apart (keys %s, %s)" % [pasted.key if pasted else "", activated.key if activated else ""])
	# From the install: a missing file's name is left out; `-` or `_`.
	check(UtilitySounds.def("machine_gui_close") == null, "machine_gui_close's file isn't there: no sound")
	check(UtilitySounds.def("entity-settings-pasted") != null and UtilitySounds.def("entity-settings-pasted") == UtilitySounds.def("entity_settings_pasted"),
		"a name with '-' is the same sound")
	check(UtilitySounds.names().size() == want.size() - 1, "names(): every present one: %s" % [UtilitySounds.names()])
	# Categories (the prototype docs') and buses.
	for c: Array in [["gui_click", "gui-effect", "UI"], ["entity_settings_copied", "gui-effect", "UI"], ["cannot-build", "gui-effect", "UI"],
			["build_small", "game-effect", "Effects"], ["deconstruct_robot", "game-effect", "Effects"], ["alert_destroyed", "alert", "Alerts"],
			["metal_walking_sound", "walking", "Walking"], ["segment_dying_sound", "enemy", "Enemies"], ["a_mods_own_sound", "game-effect", "Effects"]]:
		check(UtilitySounds.category(c[0]) == c[1] and UtilitySounds.bus(c[0]) == c[2],
			"%s: %s on %s (got %s on %s)" % [c[0], c[1], c[2], UtilitySounds.category(c[0]), UtilitySounds.bus(c[0])])
	check(UtilitySounds.flat("gui_click") and UtilitySounds.flat("alert_destroyed") and not UtilitySounds.flat("build_small"), "flat: GUI and alerts")


## Played through Sfx.
func _play() -> void:
	# A GUI sound: on the UI bus, the table's volume, its file.
	_stop_ui()
	check(Sfx.play_utility("gui_toggle"), "gui_toggle plays")
	var v := _ui_voice("utility:gui_toggle")
	check(v != null and v.bus == "UI" and is_equal_approx(db_to_linear(v.volume_db), 0.3)
		and v.stream == SoundBank.stream("core/sound/zt-toggle.ogg"), "gui_toggle on UI at 0.3: %s" % [_voice_info(v)])
	# Copy and paste settings: their table's files (copy was silent, paste a file no prototype uses).
	_stop_ui()
	check(Sfx.play_utility("entity_settings_copied"), "entity_settings_copied plays")
	v = _ui_voice("utility:entity_settings_copied")
	check(v != null and v.stream == SoundBank.stream("core/sound/zt-copy.ogg") and v.bus == "UI", "copy settings plays its table file: %s" % [_voice_info(v)])
	_stop_ui()
	check(Sfx.play_utility("entity-settings-pasted"), "the bridge's ui_sfx name entity-settings-pasted plays")
	v = _ui_voice("utility:entity_settings_pasted")
	check(v != null and v.stream == SoundBank.stream("core/sound/zt-paste.ogg"), "paste settings plays its table file: %s" % [_voice_info(v)])
	_stop_ui()
	check(Sfx.play_utility("cannot-build") and _ui_voice("utility:cannot_build") != null, "the bridge's ui_sfx cannot-build plays")
	# An alert: on Alerts at its volume, not positional even when given a place.
	_stop_ui()
	check(Sfx.play_utility("alert_destroyed", Vector3(5, 0, 5)), "alert_destroyed plays")
	v = _ui_voice("utility:alert_destroyed")
	check(v != null and v.bus == "Alerts" and is_equal_approx(db_to_linear(v.volume_db), 0.5), "alert on Alerts at 0.5: %s" % [_voice_info(v)])
	# Aggregation: inventory_move max_count 1 (remove), gui_click the helper's 3, in one tick.
	_stop_ui()
	check(Sfx.play_utility("inventory_move") and not Sfx.play_utility("inventory_move"), "inventory_move: a second at once is dropped (max_count 1)")
	_stop_ui()
	var clicks := 0
	for i in 4:
		clicks += 1 if Sfx.play_utility("gui_click") else 0
	check(clicks == 3, "gui_click: 3 of 4 at once (max_count 3, remove): %d" % clicks)
	# A game effect at a place: positional on Effects, the table's volume (heard by distance).
	SoundBank.stream("core/sound/zt-robot.ogg")  # decoded, so it starts at once (play_def's first-ask wait)
	check(Sfx.play_utility("deconstruct_robot", Vector3(1, 0.5, 1)), "deconstruct_robot at a place plays")
	var shot = _shot("utility:deconstruct_robot")
	check(shot != null and shot.bus == "Effects" and is_equal_approx(shot.volume, 0.25) and shot.player.global_position.distance_to(Vector3(1, 0.5, 1)) < 0.01,
		"deconstruct_robot positional on Effects at 0.25")
	# A Vector2 place is tiles; without a place a game effect is not positional.
	SoundBank.stream("core/sound/zt-build.ogg")
	check(Sfx.play_utility("build_small", Vector2(3, 4)) and _shot("utility:build_small") != null
		and _shot("utility:build_small").player.global_position.distance_to(Vector3(3, 0.5, 4)) < 0.01, "build_small at a Vector2 tile")
	_stop_ui()
	check(Sfx.play_utility("build_small") and _ui_voice("utility:build_small") != null and _ui_voice("utility:build_small").bus == "Effects",
		"build_small without a place: not positional, on Effects")
	# Unknown names: nothing, said once.
	_stop_ui()
	check(not Sfx.play_utility("no_such_sound") and not Sfx.play_utility("no-such-sound"), "an unknown name plays nothing")
	check(_sfx._utility_unknown.size() == 1, "an unknown name is said once: %s" % [_sfx._utility_unknown])
	check(not Sfx.play_utility("machine_gui_close"), "a name whose file is missing plays nothing")
	check(_ui_playing() == 0, "nothing played for them")


func _stop_ui() -> void:
	for p: AudioStreamPlayer in _sfx._ui:
		p.stop()
	for j in _sfx._ui_key.size():
		_sfx._ui_key[j] = ""


func _ui_voice(key: String) -> AudioStreamPlayer:
	for j in _sfx._ui.size():
		if _sfx._ui_key[j] == key and (_sfx._ui[j] as AudioStreamPlayer).playing:
			return _sfx._ui[j]
	return null


func _ui_playing() -> int:
	var n := 0
	for p: AudioStreamPlayer in _sfx._ui:
		n += 1 if p.playing else 0
	return n


func _shot(key: String):
	for s in _sfx._shots:
		if s.key == key and s.player.playing:
			return s
	return null


func _voice_info(v: AudioStreamPlayer) -> String:
	if v == null:
		return "no voice"
	return "bus %s, volume %.2f" % [v.bus, db_to_linear(v.volume_db)]


func _write(path: String, data: PackedByteArray) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(data)
	f.close()
