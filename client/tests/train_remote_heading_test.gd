extends Node
## R4 (remote train driving) and R5 (Vehicle driving mode: Steering / Heading) switch and
## settings/UI checks:
##   godot --headless --audio-driver Dummy --path client res://tests/train_remote_heading_test.tscn
##   godot --headless --audio-driver Dummy --path client res://tests/train_remote_heading_test.tscn -- --remote-drive=off --vehicle-driving-mode=steering

const Settings := preload("res://scripts/menu/settings.gd")
const FactorioSettings := preload("res://scripts/menu/factorio_settings.gd")
const SettingsWindow := preload("res://scripts/menu/settings_window.gd")
const Switches := preload("res://scripts/switches.gd")
const TrainWindow := preload("res://scripts/ui/factorio/train_window.gd")
const MachineScreen := preload("res://scripts/ui/factorio/machine_screen.gd")
const Controls := preload("res://scripts/player/controls.gd")
const FactorioKeys := preload("res://scripts/player/factorio_keys.gd")
const ControlsInfo := preload("res://scripts/menu/controls_info.gd")
const TestEnv := preload("res://tests/test_env.gd")
const PlayerInput := preload("res://scripts/player/player_input.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _ready() -> void:
	TestEnv.isolate("train-remote-heading-test")
	_run.call_deferred()


func _run() -> void:
	var off_mode: bool = Switches.has("--remote-drive=off")
	var forced_dm: String = Settings.vehicle_driving_mode_forced()

	# R5: setting defaults, Factorio config.ini sync, and CLI override.
	check(Settings.DEFAULTS["interface"].get("vehicle_driving_mode") == "steering",
		"R5: vehicle_driving_mode defaults to steering")
	var parsed := FactorioSettings.values_from("[input]\nvehicle-driving-mode=heading\n")
	check(parsed.get("interface", {}).get("vehicle_driving_mode") == "heading",
		"R5: FactorioSettings parses input/vehicle-driving-mode=heading: %s" % [parsed])
	var parsed_s := FactorioSettings.values_from("[interface]\nvehicle-driving-mode=steering\n")
	check(parsed_s.get("interface", {}).get("vehicle_driving_mode") == "steering",
		"R5: FactorioSettings parses interface/vehicle-driving-mode=steering: %s" % [parsed_s])

	var was: Variant = Settings.get_value("interface", "vehicle_driving_mode")
	Settings.set_value("interface", "vehicle_driving_mode", "heading", false)
	if forced_dm == "steering":
		check(Settings.vehicle_driving_mode() == "steering",
			"R5: --vehicle-driving-mode=steering forces steering even when setting is heading")
	else:
		check(Settings.vehicle_driving_mode() == "heading",
			"R5: vehicle_driving_mode returns heading when setting is heading")
	Settings.set_value("interface", "vehicle_driving_mode", "steering", false)
	if forced_dm == "heading":
		check(Settings.vehicle_driving_mode() == "heading",
			"R5: --vehicle-driving-mode=heading forces heading")
	else:
		check(Settings.vehicle_driving_mode() == "steering",
			"R5: vehicle_driving_mode returns steering when setting is steering")
	Settings.set_value("interface", "vehicle_driving_mode", was, false)

	# R5: Settings > Controls shows the Vehicle driving mode dropdown.
	var sw := SettingsWindow.new()
	get_tree().root.add_child(sw)
	await get_tree().process_frame
	sw._open_tab(2)
	await get_tree().process_frame
	var dm := sw.find_child("interface-vehicle_driving_mode", true, false) as OptionButton
	check(dm != null and dm.item_count == 2
		and dm.get_item_text(0) == "Steering" and str(dm.get_item_metadata(0)) == "steering"
		and dm.get_item_text(1) == "Heading" and str(dm.get_item_metadata(1)) == "heading",
		"R5: Settings > Controls exposes Vehicle driving mode (Steering / Heading)")
	if forced_dm != "" and dm != null:
		check(dm.disabled, "R5: Vehicle driving mode dropdown is disabled when forced by CLI switch")
	# A binding waiting for its key is dropped when another page opens.
	sw._capturing = "first_person/0"
	sw._open_tab(0)
	check(sw._capturing == "", "another settings page cancels the key capture")
	sw.queue_free()

	# The polled camera tilt keys ask for a text field first, as the walk keys do.
	check(FileAccess.get_file_as_string("res://scripts/player/player_input.gd").contains("tilt != 0.0 and not hud.ui.typing()"),
		"camera tilt is not polled while typing")

	# Keys read as the keyboard labels them; bindings and saved names stay physical.
	Controls.test_labels = {KEY_Z: KEY_Y}
	check(Settings.key_text(KEY_Z | KEY_MASK_CTRL) == "Ctrl + Y" and FactorioKeys.key_label(KEY_Z) == "Y",
		"a German layout's physical Z is shown as Y")
	Controls.define()
	check(Controls.keys_text("drop_item") == "Y", "keys_text shows the label: %s" % Controls.keys_text("drop_item"))
	Controls.test_labels = {}
	check(Settings.key_text(KEY_Z) == "Z", "no layout given: the key's own name")

	# Shift, Ctrl or Alt alone is bound when let go; with another key it is that key's modifier.
	var ctrl := InputEventKey.new()
	ctrl.physical_keycode = KEY_CTRL
	ctrl.pressed = true
	var ctrl_up := ctrl.duplicate() as InputEventKey
	ctrl_up.pressed = false
	var z := InputEventKey.new()
	z.physical_keycode = KEY_Z
	z.ctrl_pressed = true
	z.pressed = true
	check(not Controls.captures(ctrl) and Controls.captures(ctrl_up) and Settings.event_code(ctrl_up) == KEY_CTRL,
		"Ctrl let go alone is captured as Ctrl")
	check(not Controls.captures(ctrl) and Controls.captures(z) and not Controls.captures(ctrl_up),
		"Ctrl+Z is captured once, as Ctrl+Z")

	check(Controls.LIST.any(func(e: Array) -> bool: return e[0] == "zoom_in" and e[1].is_empty())
		and ControlsInfo.ACTIONS.has("zoom_in") and FactorioKeys.ACTIONS.get("zoom-in") == "zoom_in",
		"Zoom in: a control without a key by default, set from Factorio's when it has one")

	check(Controls.LIST.any(func(e: Array) -> bool: return e[0] == "zoom_out" and e[1].is_empty())
		and ControlsInfo.ACTIONS.has("zoom_out") and FactorioKeys.ACTIONS.get("zoom-out") == "zoom_out",
		"Zoom out: a control without a key by default, set from Factorio's when it has one")

	check(Controls.LIST.any(func(e: Array) -> bool: return e[0] == "confirm_window" and e[1].is_empty())
		and ControlsInfo.ACTIONS.has("confirm_window") and FactorioKeys.ACTIONS.get("confirm-gui") == "confirm_window",
		"Confirm window: a control without a key by default, set from Factorio's when it has one")

	# R4: TrainWindow.remote_drive_on and DriveRemotely button state under default vs --remote-drive=off.
	check(TrainWindow.remote_drive_on == (not off_mode),
		"R4: TrainWindow.remote_drive_on matches --remote-drive switch")
	var scr := MachineScreen.new()
	scr.unit = 900
	scr.proto_name = "locomotive"
	var body := VBoxContainer.new()
	get_tree().root.add_child(scr)
	get_tree().root.add_child(body)
	var tr := {"id": 1, "state": "manual_control_stop", "manual": 1, "pos": [2560, 512], "sched": {"current": 1, "records": []}}
	TrainWindow.locomotive(scr, {"col": [242, 120, 0], "tr": tr}, body)
	var btn := body.find_child("DriveRemotely", true, false) as Button
	check(btn != null, "R4: DriveRemotely button is created")
	if off_mode:
		check(btn != null and btn.disabled and btn.text == "Drive remotely",
			"R4: --remote-drive=off restores the disabled Drive remotely button")
	else:
		check(btn != null and not btn.disabled and btn.text == "Drive remotely",
			"R4: Drive remotely button is enabled by default")
		scr.remote_drive_unit = 900
		var body2 := VBoxContainer.new()
		get_tree().root.add_child(body2)
		TrainWindow.locomotive(scr, {"col": [242, 120, 0], "tr": tr}, body2)
		var btn2 := body2.find_child("DriveRemotely", true, false) as Button
		check(btn2 != null and not btn2.disabled and btn2.text == "Stop driving",
			"R4: DriveRemotely shows 'Stop driving' while driving this locomotive")
		body2.queue_free()
	body.queue_free()
	scr.queue_free()

	# R5: heading mode is for cars and tanks: never while remote driving a locomotive, nor with no vehicle.
	var pin := PlayerInput.new()
	check(not pin._heading_vehicle(900) and not pin._heading_vehicle(0),
		"R5: no heading mode while remote driving a locomotive or on foot")
	pin.free()

	await get_tree().process_frame
	print("train_remote_heading_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	get_tree().quit(1 if fails > 0 else 0)
