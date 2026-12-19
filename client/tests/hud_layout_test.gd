extends Node
## lt-main-trim: factorio_ui.gd lays the HUD out only when something layout() reads changed
## (FactorioUi.layout_on_change, `--hud-layout=always` = every frame as before). The same changes (window
## sizes, the minimap hidden and shown, the inventory opened and closed, alerts, the crafting queue, the debug
## line, help text) are made to a HUD laid out every frame and to one laid out on change, and every placed
## piece's visibility and rect is taken every frame: both must give the same, frame for frame; the second
## must skip most frames.
##   godot --headless --audio-driver Dummy --path client res://tests/hud_layout_test.tscn

const Hud := preload("res://scripts/ui/hud.gd")
const FactorioUi := preload("res://scripts/ui/factorio/factorio_ui.gd")
const TestEnv := preload("res://tests/test_env.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _ready() -> void:
	TestEnv.isolate("hud-layout-test")
	_run.call_deferred()


func _run() -> void:
	var was: bool = FactorioUi.layout_on_change
	FactorioUi.layout_on_change = false
	var every: Array = await _play()
	FactorioUi.layout_on_change = true
	var changed: Array = await _play()
	FactorioUi.layout_on_change = was
	check(every.size() == changed.size() and every.size() > 100, "both runs took %d / %d frames" % [every.size(), changed.size()])
	var first_diff := -1
	for i in mini(every.size(), changed.size()):
		if every[i] != changed[i]:
			first_diff = i
			break
	check(first_diff < 0, "every placed piece where the every-frame layout puts it, frame for frame%s" % (
		"" if first_diff < 0 else " (first differs at frame %d: %s vs %s)" % [first_diff, str(every[first_diff]), str(changed[first_diff])]))
	check(_skipped > every.size() / 2, "the on-change run laid out %d of %d frames" % [changed.size() - _skipped, changed.size()])
	print("HUD LAYOUT FAILS: %d" % fails)
	TestEnv.clean()
	get_tree().quit(1 if fails > 0 else 0)


var _skipped := 0


## One run of the changes on a new HUD; every frame's placed pieces.
func _play() -> Array:
	get_tree().root.size = Vector2i(1920, 1080)
	var hud: Hud = Hud.new()
	add_child(hud)
	await get_tree().process_frame
	var ui = hud.ui
	ui.auto_sort = false
	hud.set_inventory([["iron-plate", 60], ["transport-belt", 50]])
	hud.set_recipes(["iron-gear-wheel", "transport-belt"])
	var frames: Array = []
	_skipped = 0
	await _frames(ui, frames, 20)
	ui.minimap.visible = false
	await _frames(ui, frames, 10)
	ui.minimap.visible = true
	await _frames(ui, frames, 10)
	ui.toggle_inventory()
	await _frames(ui, frames, 10)
	ui.toggle_inventory()
	await _frames(ui, frames, 10)
	ui.model.alerts_known = true
	ui.model.alerts = [{"kind": "no_material", "count": 3, "entities": []}, {"kind": "train_path", "count": 1, "entities": []}]
	ui.alerts._refresh()
	await _frames(ui, frames, 10)
	ui.model.craft_queue = [{"recipe": "iron-gear-wheel", "count": 3}, {"recipe": "transport-belt", "count": 2},
		{"recipe": "iron-gear-wheel", "count": 1}, {"recipe": "transport-belt", "count": 5}]
	ui.craft_queue.refresh()
	await _frames(ui, frames, 10)
	ui.debug_overlay = true
	await _frames(ui, frames, 10)
	ui.debug_overlay = false
	await _frames(ui, frames, 10)
	if ui.help_label != null:
		ui.help_label.set_meta("full_bbcode", "[b]Help[/b]\n" + "A long line of help to fit. ".repeat(12))
		ui.help_label.text = ui.help_label.get_meta("full_bbcode")
		await _frames(ui, frames, 10)
	for s: Vector2i in [Vector2i(1280, 720), Vector2i(900, 600), Vector2i(2560, 1440), Vector2i(1920, 1080)]:
		get_tree().root.size = s
		await _frames(ui, frames, 10)
	await _frames(ui, frames, 30)
	hud.queue_free()
	await get_tree().process_frame
	return frames


func _frames(ui: Node, out: Array, n: int) -> void:
	for i in n:
		await get_tree().process_frame
		out.append(_placed(ui))
		if FactorioUi.layout_on_change and ui.layouts_done == _last_count:
			_skipped += 1
		_last_count = ui.layouts_done


var _last_count := 0


func _placed(ui: Node) -> Array:
	var out: Array = []
	for c: Control in [ui.weapons, ui.quickbar, ui.side_menu, ui.minimap, ui.remote_frame, ui.factorio_button, ui.perf_warning,
			ui.shortcuts, ui.alerts, ui.night_icon, ui.entity_info, ui.craft_queue, ui.cursor_label, ui.status_label,
			ui.help_label, ui.pins_hud.list, ui.chat]:
		if c == null:
			out.append(null)
			continue
		out.append([c.visible, c.get_global_rect(), c.scale])
	out.append([ui.remote_frame.left_bottom, ui.remote_frame.left_top, ui.entity_info.max_height, ui.chat.right_edge,
		ui.minimap.max_side, ui.remote_frame.right_column])
	return out
