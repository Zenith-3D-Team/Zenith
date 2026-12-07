extends SceneTree
## v032-open-sounds: an entity window's open and close sounds (open_sounds.gd) from `eprops`: an
## entity's own `os` / `cs` with its volume, the UtilitySounds machine_gui_* (`ou`) for one without, the
## ghost's own (`og`), `--open-sounds=own|off`, nothing from a bridge that sends none, and the sound
## played flat on the UI bus (a real Sfx node). The files are the test's own tones (sound_fixtures.gd)
## registered as add-on files, never Factorio's. The window side (machine_screen.gd: played on the
## bridge's answer, not on a refused open; a switch plays only the new one) is the UI test's
## `_open_sounds` (it needs the Bridge autoload).
##   godot --headless --audio-driver Dummy --path client -s res://tests/open_sounds_test.gd
## Prints "OPEN SOUNDS FAILS: 0" when all pass; quits with 1 otherwise.

const OpenSounds := preload("res://scripts/fx/open_sounds.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const Switches := preload("res://scripts/switches.gd")
const Tones := preload("res://tests/sound_fixtures.gd")
const TestEnv := preload("res://tests/test_env.gd")

const CHEST := 12
const BELT := 13
const PLAIN := 14

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("open-sounds-test")
	var dir := ProjectSettings.globalize_path("user://open-sounds")
	DirAccess.make_dir_recursive_absolute(dir)
	var tone := Tones.bytes(Tones.SHORT)
	var paths := ["base/sound/wooden-chest-open.ogg", "base/sound/wooden-chest-close.ogg",
		"core/sound/machine-gui-open.ogg", "core/sound/machine-gui-close.ogg",
		"base/sound/open-close/ghost-entity-open.ogg", "base/sound/open-close/ghost-entity-close.ogg",
		"my-mod/sound/lid-1.ogg", "my-mod/sound/lid-2.ogg"]
	for p: String in paths:
		var file := dir.path_join(p.replace("/", "_"))
		var f := FileAccess.open(file, FileAccess.WRITE)
		f.store_buffer(tone)
		f.close()
		SoundBank.register_file(p, file)

	var sfx: Node = Sfx.new()
	root.add_child(sfx)
	await process_frame  # its _ready: the voices and buses

	# 1. Nothing from a bridge before them (no os/cs/ou/og): every window silent, as before.
	Switches.set_test_args(PackedStringArray())
	OpenSounds.take_eprops({"t": "eprops", "l": [[CHEST, 0, 0, 0, {"ms": "base/sound/x"}]]})
	check(OpenSounds.sound_for(CHEST, false, false) == null and not OpenSounds.play(CHEST, false, true),
		"an older bridge's eprops: no window sound")

	# 2. The bridge's: a chest's own, a mod's belt with variations, a plain entity with none.
	var msg := {"t": "eprops", "l": [
		[CHEST, 0, 0, 0, {"os": ["base/sound/wooden-chest-open", 60], "cs": ["base/sound/wooden-chest-close", 60]}],
		[BELT, 0, 0, 0, {"os": ["my-mod/sound/lid", 80]}],
		[PLAIN, 0, 0, 0, {"ms": "base/sound/x"}]],
		"ou": [["core/sound/machine-gui-open", 50], ["core/sound/machine-gui-close", 29]],
		"og": [["base/sound/open-close/ghost-entity-open", 70], ["base/sound/open-close/ghost-entity-close", 70]]}
	OpenSounds.take_eprops(msg)
	check(OpenSounds.sound_for(CHEST, false, false) == ["base/sound/wooden-chest-open", 0.6]
		and OpenSounds.sound_for(CHEST, false, true) == ["base/sound/wooden-chest-close", 0.6],
		"a chest's own open and close sounds at their volume: %s" % [OpenSounds.sound_for(CHEST, false, false)])
	check(OpenSounds.sound_for(BELT, false, true) == ["core/sound/machine-gui-close", 0.29]
		and OpenSounds.sound_for(PLAIN, false, false) == ["core/sound/machine-gui-open", 0.5]
		and OpenSounds.sound_for(999, false, false) == ["core/sound/machine-gui-open", 0.5],
		"one without its own plays UtilitySounds machine_gui_*: %s" % [OpenSounds.sound_for(PLAIN, false, false)])
	check(OpenSounds.sound_for(CHEST, true, false) == ["base/sound/open-close/ghost-entity-open", 0.7]
		and OpenSounds.sound_for(CHEST, true, true) == ["base/sound/open-close/ghost-entity-close", 0.7],
		"a ghost's window plays the entity-ghost's own")

	# 3. Played flat on the UI bus, the file in the install (here the add-on file), its volume.
	check(OpenSounds.play(CHEST, false, false) and OpenSounds.last == ["base/sound/wooden-chest-open.ogg", 0.6, "UI"],
		"the chest's open plays: %s" % [OpenSounds.last])
	check(_playing_on_ui(sfx, "base/sound/wooden-chest-open.ogg", 0.6), "on the UI bus, flat, at 0.6")
	check(OpenSounds.play(BELT, false, false) and str(OpenSounds.last[0]) in ["my-mod/sound/lid-1.ogg", "my-mod/sound/lid-2.ogg"],
		"a mod's sound picks one of its variations: %s" % [OpenSounds.last])
	check(OpenSounds.play(PLAIN, false, true) and OpenSounds.last == ["core/sound/machine-gui-close.ogg", 0.29, "UI"]
		and _playing_on_ui(sfx, "core/sound/machine-gui-close.ogg", 0.29), "the default close plays: %s" % [OpenSounds.last])
	OpenSounds.take_eprops({"t": "eprops", "l": [[CHEST, 0, 0, 0, {"os": ["base/sound/not-there", 60]}]]})
	OpenSounds.last = []
	check(not OpenSounds.play(CHEST, false, false) and OpenSounds.last.is_empty(), "a file not in the install: nothing")
	OpenSounds.take_eprops(msg)

	# 4. --open-sounds=own: only entities' own; =off: none.
	Switches.set_test_args(PackedStringArray(["--open-sounds=own"]))
	check(OpenSounds.sound_for(CHEST, false, false) != null and OpenSounds.sound_for(PLAIN, false, false) == null
		and OpenSounds.sound_for(CHEST, true, false) != null, "--open-sounds=own: no default for one without")
	Switches.set_test_args(PackedStringArray(["--open-sounds=off"]))
	check(OpenSounds.sound_for(CHEST, false, false) == null and not OpenSounds.play(CHEST, true, true), "--open-sounds=off: none")
	Switches.set_test_args(PackedStringArray())

	for p: String in paths:
		SoundBank.register_file(p, "")
	sfx.queue_free()
	print("OPEN SOUNDS FAILS: ", fails)
	quit(1 if fails > 0 else 0)


## Whether one of the Sfx node's flat UI voices holds `path`'s stream on the UI bus at `volume`.
func _playing_on_ui(sfx: Node, path: String, volume: float) -> bool:
	var stream := SoundBank.stream(path)
	for p: AudioStreamPlayer in sfx._ui:
		if p.stream == stream and stream != null and p.bus == "UI" and absf(db_to_linear(p.volume_db) - volume) < 0.01:
			return true
	return false
