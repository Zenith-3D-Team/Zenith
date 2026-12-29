extends Node
## QOL batch 2's HUD and camera items: the music keys (H4: Factorio's play-next-track,
## play-previous-track and pause-resume-music, unbound, read from config.ini, in Settings → Controls;
## fx/ambience.gd plays, goes back, pauses), Tab completing players' names in the chat (H5), recipe
## notifications on a research's new recipes in the crafting panel and its tabs until hovered (H2),
## zooming towards the cursor (M8: the 3D view round the character, which comes back onto it once it
## moves, the remote view's point, the map view; the setting and the switches), and Shift+wheel over a
## scroll pane scrolling it sideways before the game's Shift+wheel gets it (H3, Godot's ScrollContainer).
## The messages are the bridge's own shapes (docs/PROTOCOL.md `pl`, `techs`, `rdet`, `rdone`).
##   godot --headless --audio-driver Dummy --path client res://tests/hud_qol_test.tscn

const Ambience := preload("res://scripts/fx/ambience.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const Controls := preload("res://scripts/player/controls.gd")
const ControlsInfo := preload("res://scripts/menu/controls_info.gd")
const FactorioKeys := preload("res://scripts/player/factorio_keys.gd")
const FactorioSettings := preload("res://scripts/menu/factorio_settings.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const ConsoleCommands := preload("res://scripts/ui/factorio/console_commands.gd")
const ChatWindow := preload("res://scripts/ui/factorio/chat_window.gd")
const CraftingPanel := preload("res://scripts/ui/factorio/crafting_panel.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const CameraRig := preload("res://scripts/player/camera_rig.gd")
const MapView := preload("res://scripts/ui/factorio/map_view.gd")
const ProductionPanels := preload("res://scripts/ui/factorio/production_panels.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const Hud := preload("res://scripts/ui/hud.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const TestEnv := preload("res://tests/test_env.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _ready() -> void:
	TestEnv.isolate("hud-qol-test")
	_run.call_deferred()


func _run() -> void:
	Controls.define()
	_settings()
	await _music()
	_chat()
	await _recipe_notes()
	await _zoom()
	_map_zoom()
	await _shift_wheel()
	await _refusals()
	_refusal_words()
	await get_tree().process_frame
	await get_tree().process_frame
	print("HUD QOL FAILS: %d" % fails)
	TestEnv.clean()
	get_tree().quit(1 if fails > 0 else 0)


## Refusals are one flying text at the pointer, however quickly they repeat; the setting off: at the top.
func _refusals() -> void:
	get_tree().root.size = Vector2i(1280, 720)  # (64 by 64 without a window)
	var hud := Hud.new()
	add_child(hud)
	await get_tree().process_frame
	hud.pointer = func() -> Vector2: return Vector2(400, 300)
	var top: int = hud._messages.get_child_count()
	for i in 8:
		hud.show_refusal("Refusal test")
	var label: Label = hud._refusal
	var same: int = hud._messages.get_parent().get_children().filter(
		func(n: Node) -> bool: return n is Label and (n as Label).text == "Refusal test").size()
	check(label != null and label.visible and same == 1 and hud._messages.get_child_count() == top,
		"refusals: eight repeats are one text, none at the top")
	check(label != null and absf(label.position.x + label.size.x * 0.5 - 400.0) < 1.0 and label.position.y + label.size.y < 300.0,
		"refusals: centred just above the pointer")
	Settings.set_value("interface", "refusal_at_pointer", false)
	hud.reset()
	hud.show_refusal("Refusal test")
	check(not label.visible and hud._messages.get_child_count() == top + 1, "refusals: setting off writes it at the top")
	Settings.set_value("interface", "refusal_at_pointer", true)
	hud.queue_free()


## The client's own refusals have Factorio's keys; what it has no text for stays ours.
func _refusal_words() -> void:
	check(LocaleNames.refusal_ls("Out of reach") == ["cant-reach"], "refusal words: Out of reach is cant-reach")
	var none: Array = LocaleNames.refusal_ls("You have no Iron plate")
	check(none.size() == 2 and none[0] == "missing-item", "refusal words: You have no X is missing-item")
	check(LocaleNames.refusal_ls("The clipboard is empty").is_empty()
		and LocaleNames.refusal("The clipboard is empty") == "The clipboard is empty", "refusal words: others stay ours")


func _settings() -> void:
	check(bool(Settings.get_value("interface", "zoom_to_cursor")) and bool(Settings.get_value("interface", "recipe_notifications")),
		"Factorio's defaults: zoom towards the cursor and recipe notifications on")
	var got := FactorioSettings.values_from("[interface]\nzoom-towards-cursor=false\n; enable-recipe-notifications=true\nenable-recipe-notifications=false\n")
	check(got.get("interface", {}) == {"zoom_to_cursor": false, "recipe_notifications": false},
		"config.ini's zoom-towards-cursor and enable-recipe-notifications become Zenith's: %s" % [got])


## H4: the controls, their keys from config.ini, and what they do.
func _music() -> void:
	for action in ["play_next_track", "play_previous_track", "pause_resume_music"]:
		check(InputMap.has_action(action) and InputMap.action_get_events(action).is_empty(), "%s exists, unbound as in Factorio" % action)
		check(ControlsInfo.group_of(action) == "Miscellaneous", "%s is listed under Miscellaneous" % action)
	check(ControlsInfo.name_of("play_next_track") == "Play the next music track" and ControlsInfo.name_of("pause_resume_music") == "Pause/Resume music",
		"Factorio's names for them")
	var keys := FactorioKeys.keys_from("[controls]\nplay-next-track=N\n; play-previous-track=\npause-resume-music=CONTROL + M\n")
	check(keys.get("play_next_track", []) == [KEY_N, FactorioKeys.SKIP] and keys.get("pause_resume_music", []) == [KEY_M | KEY_MASK_CTRL, FactorioKeys.SKIP]
		and keys.get("play_previous_track", []) == [0, FactorioKeys.SKIP],
		"the keys set for them in Factorio's config.ini are taken: %s" % [keys])

	var amb := Ambience.new()
	add_child(amb)
	amb.set_process(false)
	var was_volume: float = FxSettings.volumes["music"]
	FxSettings.volumes["music"] = 1.0
	amb._planet = "nauvis"
	amb._pending = false
	var tracks: Array = []
	for i in 8:
		tracks.append(["__base__/sound/music/track-%d.ogg" % i, 0.5, [], 1.0])
	amb.tracks_for = func(planet: String) -> Array: return tracks if planet == "nauvis" else []
	var streams := {}
	amb.stream_for = func(path: String) -> AudioStream:
		if not streams.has(path):
			var w := AudioStreamWAV.new()
			w.format = AudioStreamWAV.FORMAT_16_BITS
			w.mix_rate = 22050
			var data := PackedByteArray()
			data.resize(22050 * 2 * 4)
			w.data = data
			streams[path] = w
		return streams[path]
	check(amb.next_track() and amb._last_track != "", "next track: one of the planet's plays at once")
	var first: String = amb._last_track
	check(amb.next_track() and amb._last_track != first, "next again: another one")
	var second: String = amb._last_track
	check(amb.previous_track() and amb._last_track == first, "previous: the one before")
	check(amb.next_track() and amb._played.back()[0] == first, "the one went back to is remembered again")
	for i in 10:
		amb.next_track()
	check(amb._played.size() == Ambience.MUSIC_HISTORY, "up to %d tracks back are remembered: %d" % [Ambience.MUSIC_HISTORY, amb._played.size()])
	var playing: String = amb._last_track
	amb.pause_resume_music()
	check(amb.music_paused and amb._music.stream_paused, "pause holds the track")
	amb._music.stop()
	amb._music_wait = 0.0
	amb._update_music(1.0)
	check(amb._last_track == playing and not amb._music.playing, "no new track starts while paused")
	amb.pause_resume_music()
	check(not amb.music_paused and not amb._music.stream_paused, "pressed again: it plays on")

	InputMap.action_add_event("play_next_track", Controls.key_event(KEY_N))
	var before: String = amb._last_track
	_press(KEY_N)
	await get_tree().process_frame
	check(amb._last_track != before, "the bound key plays the next track")
	Ambience.music_keys = false
	before = amb._last_track
	_press(KEY_N)
	await get_tree().process_frame
	check(amb._last_track == before, "--music-keys=off: the key does nothing")
	Ambience.music_keys = true
	FxSettings.volumes["music"] = 0.0
	check(not amb.next_track(), "with the music volume at 0 there is no music to skip to")
	FxSettings.volumes["music"] = was_volume
	InputMap.action_erase_events("play_next_track")
	amb.queue_free()


func _press(code: int) -> void:
	var ev := InputEventKey.new()
	ev.physical_keycode = code
	ev.keycode = code
	ev.pressed = true
	get_viewport().push_input(ev)
	var up := ev.duplicate() as InputEventKey
	up.pressed = false
	get_viewport().push_input(up)


## H5: Tab on a player's name.
func _chat() -> void:
	var names := ["Bob", "alice", "Alfred"]
	check(ConsoleCommands.complete_name("hello bo", names) == ["hello Bob ", []], "a unique name: completed, case as the player's, a space after")
	var two: Array = ConsoleCommands.complete_name("/whisper al", names)
	check(two[0] == "/whisper al" and two[1] == ["Alfred", "alice"], "several: what they share, and the choices: %s" % [two])
	check(ConsoleCommands.complete_name("/whisper alf", names)[0] == "/whisper Alfred ", "one more letter picks one")
	check(ConsoleCommands.complete_name("/whi", names) == ["/whi", []] and ConsoleCommands.complete_name("hi zed", names) == ["hi zed", []]
		and ConsoleCommands.complete_name("hi ", names) == ["hi ", []], "a command's name, no match, nothing typed: unchanged")

	var model := UiModel.new()
	# The bridge's `pl`: [index, name, connected, r, g, b, character unit, surface, admin, afk ticks, tag, armour].
	model.handle({"t": "pl", "me": 1.0, "u": 5.0, "l": [[1.0, "Bob", 1.0, 255.0, 128.0, 0.0, 5.0, "nauvis", 1.0, 0.0, "", "light-armor"],
		[2.0, "alice", 0.0, 0.0, 200.0, 255.0, 0.0, "nauvis", 0.0, 3600.0, "", ""], [3.0, "Alfred", 1.0, 9.0, 9.0, 9.0, 9.0, "nauvis", 0.0, 0.0, "", ""]]})
	var chat := ChatWindow.new()
	chat.model = model
	add_child(chat)
	chat.open()
	chat._input.text = "/whisper ali"
	var tab := InputEventKey.new()
	tab.physical_keycode = KEY_TAB
	tab.keycode = KEY_TAB
	tab.pressed = true
	chat._on_input_key(tab)
	check(chat._input.text == "/whisper alice ", "Tab in the chat completes a player's name from the game's players: %s" % chat._input.text)
	chat._input.text = "gg al"
	chat.complete()
	var said: Array = chat._local.back() if not chat._local.is_empty() else []
	check(chat._input.text == "gg al" and not said.is_empty() and str(said[1]) == "Alfred, alice", "several names: listed in the console: %s" % [said])
	chat._input.text = "/evo"
	chat.complete()
	check(chat._input.text == "/evolution ", "a command's name still completes first")
	ChatWindow.complete_names = false
	chat._input.text = "/whisper ali"
	chat.complete()
	check(chat._input.text == "/whisper ali", "--chat-names=off: only commands, as before")
	ChatWindow.complete_names = true
	chat.queue_free()


## H2: a research's new recipes are marked in the crafting panel and on their tab until hovered.
func _recipe_notes() -> void:
	var model := UiModel.new()
	# `techs`: [name, order, prerequisites, ingredients, count, seconds, state, trigger, effects, level, max level,
	# trigger detail, saved, formula, essential].
	model.handle({"t": "techs", "part": 1.0, "parts": 1.0, "l": [["fast-inserter", "a", [], [["automation-science-pack", 1.0]], 30.0, 15.0,
		1.0, "", [["unlock-recipe", "fast-inserter"], ["unlock-recipe", "steel-chest"]], 1.0, 1.0, [], 0.0, "", 1.0]]})
	var rdet := {"t": "rdet", "part": 1.0, "parts": 1.0, "hc": ["crafting"], "l": [
		["iron-gear-wheel", 0.5, ["crafting"], "intermediate-products", "c", "intermediate-product", "b", "a",
			[["item", "iron-plate", 2.0]], [["item", "iron-gear-wheel", 1.0]]],
		["inserter", 0.5, ["crafting"], "logistics", "b", "inserter", "c", "a", [["item", "iron-gear-wheel", 1.0]], [["item", "inserter", 1.0]]],
		["fast-inserter", 0.5, ["crafting"], "logistics", "b", "inserter", "c", "b", [["item", "inserter", 1.0]], [["item", "fast-inserter", 1.0]]],
		["steel-chest", 0.5, ["crafting"], "logistics", "b", "storage", "a", "c", [["item", "steel-plate", 8.0]], [["item", "steel-chest", 1.0]]],
	]}
	model.handle(rdet)
	var holder := Control.new()
	add_child(holder)
	var panel := CraftingPanel.new()
	panel.model = model
	holder.add_child(panel)
	await get_tree().process_frame
	check(model.groups.size() == 2 and _tab(panel, "logistics") != null, "the panel has its groups' tabs: %s" % [model.groups])
	check(_marked_slots(panel).is_empty() and not _tab_marked(panel, "logistics"), "nothing is marked before a research")
	model.handle({"t": "rdone", "l": [["fast-inserter", 0.0]], "tick": 1234.0})
	check(_marked_slots(panel) == ["fast-inserter", "steel-chest"], "the research's recipes carry the notification: %s" % [_marked_slots(panel)])
	var mark: TextureRect = _slot(panel, "fast-inserter").get_node_or_null(CraftingPanel.NOTE_NAME)
	check(mark != null and mark.mouse_filter == Control.MOUSE_FILTER_IGNORE, "a mark the mouse goes through")
	check(_tab_marked(panel, "logistics") and not _tab_marked(panel, "intermediate-products"), "so does their group's tab, and only theirs")
	model.handle(rdet)  # the bridge's list again after the research: the grid is built anew
	await get_tree().process_frame
	check(_marked_slots(panel) == ["fast-inserter", "steel-chest"], "the marks stay when the grid is built again")
	_slot(panel, "steel-chest").mouse_entered.emit()
	check(_marked_slots(panel) == ["fast-inserter"] and _tab_marked(panel, "logistics"), "the mouse over one clears that one; the tab keeps it for the other")
	# A machine's recipe chooser marks them too, and hovering there clears them (Factorio's assembler grid does).
	var screen := FakeScreen.new()
	screen.model = model
	add_child(screen)
	var noop := func(_x: String) -> void: pass
	var done := func() -> void: pass
	var chooser: Control = ProductionPanels.recipe_chooser(screen, ["inserter", "fast-inserter", "iron-gear-wheel"],
		[["logistics", "b", "inserter", "a"], ["logistics", "b", "inserter", "b"], ["intermediate-products", "c", "intermediate-product", "a"]],
		"", "", noop, noop, "normal", noop, done)
	screen.add_child(chooser)
	await get_tree().process_frame
	var fast := _chooser_slot(chooser, "fast-inserter")
	check(fast != null and fast.get_node_or_null(CraftingPanel.NOTE_NAME) != null
		and _chooser_slot(chooser, "inserter").get_node_or_null(CraftingPanel.NOTE_NAME) == null, "a machine's recipe chooser marks the new recipe too")
	check(_group_tab_marked(chooser, "logistics") and not _group_tab_marked(chooser, "intermediate-products"), "and its group's tab there")
	fast.mouse_entered.emit()
	check(not model.recipe_notes.has("fast-inserter") and fast.get_node_or_null(CraftingPanel.NOTE_NAME) == null
		and not _group_tab_marked(chooser, "logistics"), "the mouse over it in the chooser clears it")
	screen.queue_free()
	holder.visible = false
	await get_tree().process_frame
	holder.visible = true
	await get_tree().process_frame
	check(_marked_slots(panel).is_empty() and not _tab_marked(panel, "logistics"), "the crafting panel shown again has it cleared too, and its tab")
	model.handle({"t": "rdone", "l": [["fast-inserter", 0.0]], "tick": 1250.0})
	_slot(panel, "steel-chest").mouse_entered.emit()
	_slot(panel, "fast-inserter").mouse_entered.emit()
	check(_marked_slots(panel).is_empty() and not _tab_marked(panel, "logistics"), "and the last one clears the tab")
	Settings.set_value("interface", "recipe_notifications", false)
	model.handle({"t": "rdone", "l": [["fast-inserter", 0.0]], "tick": 1300.0})
	check(_marked_slots(panel).is_empty(), "Enable recipe notifications off: none")
	Settings.set_value("interface", "recipe_notifications", true)
	CraftingPanel.notes_on = false
	model.handle({"t": "rdone", "l": [["fast-inserter", 0.0]], "tick": 1400.0})
	check(_marked_slots(panel).is_empty(), "--recipe-notifications=off: none, as before")
	CraftingPanel.notes_on = true
	holder.queue_free()


class FakeScreen extends Node:
	var model = null
	var _last := {}


func _chooser_slot(chooser: Node, recipe: String) -> Control:
	for c in chooser.find_children("*", "Button", true, false):
		if c is Slot and (c as Slot).item == recipe:
			return c
	return null


func _group_tab_marked(chooser: Node, group: String) -> bool:
	for c in chooser.find_children("*", "Button", true, false):
		if str(c.get_meta("group", "")) == group:
			return c.get_node_or_null(CraftingPanel.NOTE_NAME) != null
	return false


func _slot(panel: Node, recipe: String) -> Control:
	for c in panel._grid.get_children():
		if c.has_meta("recipe") and str(c.get_meta("recipe")) == recipe:
			return c
	return null


func _marked_slots(panel: Node) -> Array:
	var out: Array = []
	for c in panel._grid.get_children():
		if c.has_meta("recipe") and c.get_node_or_null(CraftingPanel.NOTE_NAME) != null:
			out.append(str(c.get_meta("recipe")))
	out.sort()
	return out


func _tab(panel: Node, group: String) -> Control:
	for t in panel._tabs.get_children():
		if str(t.get_meta("group", "")) == group:
			return t
	return null


func _tab_marked(panel: Node, group: String) -> bool:
	var t := _tab(panel, group)
	return t != null and t.get_node_or_null(CraftingPanel.NOTE_NAME) != null


## M8: the 3D view zooms about the point under the mouse.
func _zoom() -> void:
	var world := Node3D.new()
	add_child(world)
	var body := Node3D.new()
	world.add_child(body)
	var rig := CameraRig.new()
	rig.target = body
	world.add_child(rig)
	rig.set_process(false)
	_settle(rig, 40)
	var was_zoom_mode: String = CameraRig.zoom_cursor_mode
	check(was_zoom_mode == "remote" and not rig.zooms_to_cursor(), "default --zoom-to-cursor=remote keeps zooming on the character")
	CameraRig.zoom_cursor_mode = "on"
	var view := get_viewport().get_visible_rect().size
	var at := view * Vector2(0.75, 0.4)
	var start_distance: float = rig.distance
	var c0: Vector3 = rig.global_position
	var p0 := _under(rig, at)
	check(p0 != Vector3.INF and rig.zooms_to_cursor(), "the mouse is over the ground and the view zooms to it")
	rig.zoom(0.9, at)
	var drift := 0.0
	for i in 4:
		rig._process(0.05)
		drift = maxf(drift, _under(rig, at).distance_to(p0))
	rig.zoom(0.9, at)
	for i in 3:
		rig._process(0.05)
		drift = maxf(drift, _under(rig, at).distance_to(p0))
	rig.zoom(0.9, at)
	_settle(rig, 60)
	drift = maxf(drift, _under(rig, at).distance_to(p0))
	check(rig.distance < start_distance * 0.75, "it zoomed in: %.1f -> %.1f" % [start_distance, rig.distance])
	check(drift < 0.05, "the point under the mouse stays under it, while it eases in too (%.3f tiles at most)" % drift)
	check((rig.global_position - c0).dot(p0 - c0) > 0.0, "the view moved towards it")
	for i in 3:
		rig.zoom(1.0 / 0.9, at)
	_settle(rig, 60)
	check(_under(rig, at).distance_to(p0) < 0.05 and absf(rig.distance - start_distance) < 0.5 and rig.global_position.distance_to(c0) < 0.05,
		"zoomed back out there, the view is where it was: %s" % [rig.global_position - c0])
	rig.zoom(0.9, at)
	_settle(rig, 60)
	check(rig._zoom_shift.length() > 0.1, "off the character after zooming in")
	body.position += Vector3(1.0, 0.0, 0.0)
	_settle(rig, 80)
	check(rig._zoom_shift.length() < 0.01 and absf(rig.global_position.x - body.position.x) < 0.01 and absf(rig.global_position.z - body.position.z) < 0.01,
		"the character moved: the view is back on it")
	for i in 20:
		rig.zoom(0.9, Vector2(view.x - 2.0, 2.0))
	_settle(rig, 60)
	check(rig._zoom_shift_goal.length() <= CameraRig.ZOOM_SHIFT_MAX * rig._distance_goal + 0.001,
		"round the character the shift keeps it in view: %.2f of %.2f" % [rig._zoom_shift_goal.length(), rig._distance_goal])
	for i in 20:
		rig.zoom(1.1)
	body.position += Vector3(0.0, 0.0, 1.0)
	_settle(rig, 80)

	Settings.set_value("interface", "zoom_to_cursor", false)
	var c1: Vector3 = rig.global_position
	rig.zoom(0.9, at)
	_settle(rig, 40)
	check(rig.global_position.distance_to(c1) < 0.001 and not rig.zooms_to_cursor(), "the setting off: about the middle, as before")
	Settings.set_value("interface", "zoom_to_cursor", true)
	CameraRig.zoom_cursor_mode = "off"
	rig.zoom(1.1, at)
	_settle(rig, 40)
	check(rig.global_position.distance_to(c1) < 0.001, "--zoom-to-cursor=off: about the middle")
	CameraRig.zoom_cursor_mode = "remote"
	rig.zoom(0.9, at)
	_settle(rig, 40)
	check(rig.global_position.distance_to(c1) < 0.001, "--zoom-to-cursor=remote: the view round the character stays on it")

	# The remote view: its point (factorio_ui.gd's anchor) moves.
	var anchor := Node3D.new()
	anchor.position = Vector3(60.0, 0.0, 40.0)
	world.add_child(anchor)
	rig.target = anchor
	rig.in_remote = true
	_settle(rig, 80)
	var a0 := anchor.position
	var r0 := _under(rig, at)
	rig.zoom(0.9, at)
	rig._process(0.05)
	var r_drift := _under(rig, at).distance_to(r0)
	rig.zoom(0.9, at)
	_settle(rig, 60)
	r_drift = maxf(r_drift, _under(rig, at).distance_to(r0))
	check(anchor.position.distance_to(a0) > 0.5 and (anchor.position - a0).dot(r0 - a0) > 0.0, "the remote view's point moved towards the mouse")
	check(r_drift < 0.05 and rig._zoom_shift.length() < 0.001 and Vector2(anchor.position.x, anchor.position.z).distance_to(rig.focus_point()) < 0.01,
		"the point under the mouse stays (%.3f) and the view is on the remote point" % r_drift)
	CameraRig.zoom_cursor_mode = was_zoom_mode
	rig.in_remote = false
	rig.target = body
	rig.first_person = true
	check(not rig.zooms_to_cursor(), "not in first person")
	rig.first_person = false
	world.queue_free()


func _settle(rig: Node, frames: int) -> void:
	for i in frames:
		rig._process(0.05)


## The point under `at` on the level of the view's centre (what stays under the mouse), INF over the sky.
func _under(rig: Node, at: Vector2) -> Vector3:
	var cam: Camera3D = rig.camera
	var hit = Plane(Vector3.UP, rig.global_position.y).intersects_ray(cam.project_ray_origin(at), cam.project_ray_normal(at))
	return hit if hit is Vector3 else Vector3.INF


## M8 on the map view: the setting off zooms about the middle.
func _map_zoom() -> void:
	var map := MapView.new()
	map.size = Vector2(800.0, 600.0)
	map.centre = Vector2(10.0, 10.0)
	map.zoom = 1.0
	var at := Vector2(700.0, 150.0)
	var under: Vector2 = map.screen_to_tiles(at)
	map.zoom_by(1.25, at)
	check(map.screen_to_tiles(at).distance_to(under) < 0.001 and map.centre != Vector2(10.0, 10.0), "the map zooms about the mouse")
	Settings.set_value("interface", "zoom_to_cursor", false)
	var centre: Vector2 = map.centre
	map.zoom_by(1.25, at)
	check(map.centre.distance_to(centre) < 0.001, "the setting off: the map zooms about its middle")
	Settings.set_value("interface", "zoom_to_cursor", true)
	map.free()


## H3: Shift+wheel over a pane that scrolls sideways scrolls it, before the game's Shift+wheel (the
## book's pages, player_input.gd's _unhandled_input) gets it; elsewhere the game still gets it.
class WheelSeen extends Node:
	var seen := 0

	func _unhandled_input(event: InputEvent) -> void:
		var mb := event as InputEventMouseButton
		if mb != null and mb.pressed and mb.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			seen += 1


func _shift_wheel() -> void:
	var seen := WheelSeen.new()
	add_child(seen)
	var window := PanelContainer.new()
	window.position = Vector2(10.0, 10.0)
	window.size = Vector2(300.0, 300.0)
	add_child(window)
	var pane := ScrollContainer.new()
	pane.custom_minimum_size = Vector2(280.0, 280.0)
	window.add_child(pane)
	var wide := Control.new()
	wide.custom_minimum_size = Vector2(1200.0, 1200.0)
	pane.add_child(wide)
	await get_tree().process_frame
	await get_tree().process_frame
	_wheel(Vector2(100.0, 100.0))
	await get_tree().process_frame
	check(pane.scroll_horizontal > 0 and pane.scroll_vertical == 0 and seen.seen == 0,
		"Shift+wheel over a scroll pane scrolls it sideways and the game doesn't get it (h %d, v %d, game %d)" % [pane.scroll_horizontal, pane.scroll_vertical, seen.seen])
	_wheel(Vector2(600.0, 600.0))  # past the window (the headless window is 64 pixels: GUI picking isn't clipped to it)
	await get_tree().process_frame
	check(seen.seen == 1, "Shift+wheel away from the windows is still the game's")
	window.queue_free()
	seen.queue_free()


func _wheel(at: Vector2) -> void:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_WHEEL_DOWN
	ev.pressed = true
	ev.shift_pressed = true
	ev.factor = 1.0
	ev.position = at
	ev.global_position = at
	get_viewport().push_input(ev)
	var up := ev.duplicate() as InputEventMouseButton
	up.pressed = false
	get_viewport().push_input(up)
