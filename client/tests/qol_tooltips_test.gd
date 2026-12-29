extends Node
## QOL batch 2, the tooltip items: Factorio's "Activate tooltip" key (tooltip_keys.gd) and the entity tooltip's
## scrolling (entity_info.gd scroll, E3); the ghost tooltip's pending deliveries and what robots bring
## (`hinfo` rq, pu, ow, E4); Interface → "Show total raw in recipe tooltips" (crafting_panel.gd) and "Show
## missing logistic network icon" (alert_icons.gd's `no_network`), both on as in a fresh 2.1.24 config.ini.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> res://tests/qol_tooltips_test.tscn

const TestEnv := preload("res://tests/test_env.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const FactorioSettings := preload("res://scripts/menu/factorio_settings.gd")
const Controls := preload("res://scripts/player/controls.gd")
const ControlsInfo := preload("res://scripts/menu/controls_info.gd")
const FactorioKeys := preload("res://scripts/player/factorio_keys.gd")
const CraftingPanel := preload("res://scripts/ui/factorio/crafting_panel.gd")
const AlertIcons := preload("res://scripts/ui/factorio/alert_icons.gd")
const Alerts := preload("res://scripts/ui/factorio/alerts.gd")
const EntityInfo := preload("res://scripts/ui/factorio/entity_info.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const TooltipKeys := preload("res://scripts/ui/tooltip_keys.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


## A recipe's Total raw as ui_model.gd total_raw gives one that broke something down.
class RawModel:
	func total_raw(_name: String, _r: Dictionary) -> Dictionary:
		return {"too_complex": false, "expanded": true, "time": 1.5, "items": {"iron-plate": 3.0, "copper-plate": 1.5}}

	func short_ingredients(_r: Dictionary) -> Dictionary:
		return {}

	func conditions_of(_name: String) -> Array:
		return []

	func craft_props(_by_hand: bool) -> Dictionary:
		return {}


## What entity_info.gd asks of ui_model.gd.
class HoverModel:
	var hover_info := {}
	var map_patch := {}
	var asked: Array = []

	func pedia_data(_kind: String, _name: String) -> Dictionary:
		return {}

	func ask_hover_info(unit: int, _proto: int, _fixed: Vector2i) -> void:
		asked.append(unit)

	func count_of(_item: String) -> int:
		return 0


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	TestEnv.isolate("qol-tooltips-test")
	Controls.define()
	_settings()
	_total_raw()
	_network_icon()
	_signal_kinds()
	await _ghost_lines()
	await _activate_tooltip()
	print("QOL TOOLTIPS FAILS: %d" % fails)
	TestEnv.clean()
	get_tree().quit(1 if fails > 0 else 0)


func _settings() -> void:
	check(Settings.get_value("interface", "show_total_raw") == true and Settings.get_value("interface", "missing_network_icon") == true,
		"both Interface settings on by default, as a fresh 2.1.24 config.ini has them")
	var got := FactorioSettings.values_from("\n".join(["[interface]", "show-total-raw-in-recipe-tooltips=false",
		"show-missing-logistic-network-icon=false"]))
	check(got.get("interface", {}).get("show_total_raw") == false and got.get("interface", {}).get("missing_network_icon") == false,
		"Factorio's config.ini lines for both are taken: %s" % [got])
	got = FactorioSettings.values_from("\n".join(["[interface]", "; show-total-raw-in-recipe-tooltips=true",
		"; show-missing-logistic-network-icon=true"]))
	check(not got.get("interface", {}).has("show_total_raw"), "Factorio's default lines (\"; \") aren't")
	var row: Array = ControlsInfo.ACTIONS.get("activate_tooltip", [])
	check(Controls.default_pair("activate_tooltip") == [KEY_SHIFT, 0] and row == ["Miscellaneous", "Activate tooltip"],
		"E3: Activate tooltip is Shift by default, under Factorio's name: %s %s" % [Controls.default_pair("activate_tooltip"), row])
	check(FactorioKeys.ACTIONS.get("activate-tooltip") == "activate_tooltip", "E3: Factorio's activate-tooltip binding is read for it")
	check(ControlsInfo.FIXED.any(func(f: Array) -> bool: return str(f[2]) == "Shift + Mouse wheel up / down" and str(f[1]).begins_with("Scroll tooltip")),
		"E3: Settings → Controls lists Factorio's scroll-tooltip keys (Shift + wheel)")


func _total_raw() -> void:
	var m := RawModel.new()
	var r := {"name": "gear", "ingredients": [["iron-plate", 2]], "energy": 0.5, "products": [["iron-gear-wheel", 1]]}
	var texts := func() -> Array: return CraftingPanel.recipe_tip_lines(m, r, false).map(func(l: Array) -> String: return str(l[0]))
	check((texts.call() as Array).has("Total raw:"), "a recipe tooltip has Total raw with the setting on: %s" % [texts.call()])
	Settings.set_value("interface", "show_total_raw", false, false)
	check(not (texts.call() as Array).has("Total raw:") and (texts.call() as Array).has("Ingredients:"),
		"... and none with it off, the rest as it was: %s" % [texts.call()])
	Settings.set_value("interface", "show_total_raw", true, false)


## `hinfo` `sg`: the signals' types and qualities reach hover_info with the summary; an older bridge's has none.
func _signal_kinds() -> void:
	var model := UiModel.new()
	model.handle({"t": "hinfo", "q": 0, "u": 5, "cb": {"k": "d", "c": {"s1": "iron-plate", "cmp": ">", "c": 5, "sg": {"s1": ["item", "rare"]}},
		"o": "water", "sg": {"o": ["fluid"]}}})
	var cb: Dictionary = model.hover_info.get("cb", {})
	check(cb.get("sg") == {"o": ["fluid"]} and (cb.get("c", {}) as Dictionary).get("sg") == {"s1": ["item", "rare"]},
		"a hovered combinator's signals come with their types and qualities: %s" % [cb])
	model.handle({"t": "hinfo", "q": 0, "u": 5, "cb": {"k": "a", "out": "water"}})
	check(model.hover_info.get("cb") == {"k": "a", "out": "water"}, "and an older bridge's without: %s" % [model.hover_info])


func _network_icon() -> void:
	check(Alerts.STATUS_ONLY.has("no_network"), "the no-network icon is over the chest only, never in the alert bar")
	var icons := AlertIcons.new()
	get_tree().root.add_child(icons)
	var lists := {"no_network": [{"position": Vector2(3.5, 4.5), "si": 1, "unit": 0, "name": "requester-chest"}]}
	icons.show_alerts(lists, 1)
	check(int(icons.shown.get("no_network", 0)) == 1, "a chest out of every logistic network gets Factorio's icon: %s" % [icons.shown])
	Settings.set_value("interface", "missing_network_icon", false, false)
	icons.show_alerts(lists, 1)
	check(int(icons.shown.get("no_network", -1)) == 0, "Show missing logistic network icon off: none")
	Settings.set_value("interface", "missing_network_icon", true, false)
	AlertIcons.network_icon_on = false
	icons.show_alerts(lists, 1)
	check(int(icons.shown.get("no_network", -1)) == 0, "--network-icon=off: none, as before")
	AlertIcons.network_icon_on = true
	icons.queue_free()


func _ghost_lines() -> void:
	EntityInfo.show_pack = false
	var w := WorldMirror.new()
	get_tree().root.add_child(w)
	w.protos = ProtoDB.new()
	w.protos.add_entities([[1, "entity-ghost", "entity-ghost", -0.5, -0.5, 0.5, 0.5, 120, 160, 220, 1, 1],
		[2, "assembling-machine-1", "assembling-machine", -1.4, -1.4, 1.4, 1.4, 160, 160, 160, 3, 3]])
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar world\nvar combat\n"
	stand.reload()
	var p: Node = stand.new()
	p.world = w
	get_tree().root.add_child(p)
	var model := HoverModel.new()
	var info := EntityInfo.new()
	info.model = model
	info.player = p
	get_tree().root.add_child(info)
	await get_tree().process_frame
	var ghost := WorldMirror.Rec.new()
	ghost.key = 77
	ghost.unit = 77
	ghost.proto_id = 1
	ghost.fixed = Vector2i(5 * 256, 5 * 256)
	ghost.extra = {"gh": 2}
	# As modules.lua answers for a ghost of an assembler with two speed modules asked for, its robot coming.
	model.hover_info = {"t": "hinfo", "q": 1, "u": 77, "rq": [["speed-module", 2]], "ow": [["assembling-machine-1", 1]]}
	info.show_entity(ghost)
	check(model.asked.has(77), "E4: the ghost is asked about (hinfo)")
	var heads := _texts(info).filter(func(t: String) -> bool: return t.ends_with(":"))
	check(heads.has("Pending deliveries:") and heads.has("On the way:") and not heads.has("Pending pickups:"),
		"E4: the ghost's pending deliveries and what is on the way, in Factorio's words: %s" % [heads])
	var counts := _slots(info).map(func(s) -> String: return "%s %d" % [s.item, s.count])
	check(counts.has("speed-module 2") and counts.has("assembling-machine-1 1"), "E4: as slots with their counts: %s" % [counts])

	# E3: a tooltip longer than the room under the minimap scrolls in it.
	var many: Array = []
	for i in 60:
		many.append(["item-%d" % i, i + 1])
	model.hover_info = {"t": "hinfo", "q": 2, "u": 77, "rq": many}
	info.max_height = 0.0
	info.show_entity(ghost)
	await get_tree().process_frame
	var full := info.get_combined_minimum_size().y
	check(not info.overflows() and not info.scroll(1), "E3: with no room given, the whole tooltip shows and the wheel isn't taken")
	info.max_height = 300.0
	await get_tree().process_frame
	check(info.get_combined_minimum_size().y <= 300.5 and full > 300.0 and info.overflows(),
		"E3: as tall as the room (300), not %d: its lines scroll" % [int(full)])
	check(info.scroll(2) and info._scroll.scroll_vertical > 0, "E3: Shift + wheel down scrolls it: %d" % info._scroll.scroll_vertical)
	info.scroll(-100)
	check(info._scroll.scroll_vertical == 0, "E3: and back up to the top")
	info.scroll(2)
	var other := WorldMirror.Rec.new()
	other.key = 78
	other.unit = 78
	other.proto_id = 1
	other.fixed = Vector2i(9 * 256, 5 * 256)
	other.extra = {"gh": 2}
	model.hover_info = {"t": "hinfo", "q": 3, "u": 78, "rq": many}
	info.show_entity(other)
	check(info._scroll.scroll_vertical == 0, "E3: another entity starts at the top")
	EntityInfo.scrolls = false
	info.max_height = 120.0
	info._fit_height()
	check(not info.overflows() and info.get_combined_minimum_size().y > 300.0, "E3: --tooltip-keys=off: as tall as its lines, as before")
	EntityInfo.scrolls = true

	EntityInfo.ghost_requests = false
	model.hover_info = {"t": "hinfo", "q": 4, "u": 78, "rq": [["speed-module", 1]]}
	info.show_entity(other)
	check(not _texts(info).has("Pending deliveries:"), "E4: --ghost-tooltip=off: Needs alone, as before")
	EntityInfo.ghost_requests = true
	info.queue_free()
	p.queue_free()
	w.queue_free()


func _activate_tooltip() -> void:
	get_tree().root.gui_embed_subwindows = true
	var keys := TooltipKeys.new()
	get_tree().root.add_child(keys)
	var b := Button.new()
	b.text = "x"
	b.tooltip_text = "Iron gear wheel"
	b.position = Vector2(2, 2)
	b.size = Vector2(40, 40)
	get_tree().root.add_child(b)
	var custom := GDScript.new()
	custom.source_code = "extends Panel\nfunc _make_custom_tooltip(t):\n\tvar l := Label.new()\n\tl.text = 'custom ' + t\n\treturn l\n"
	custom.reload()
	var c: Panel = custom.new()
	c.tooltip_text = "slot"
	c.position = Vector2(44, 2)
	c.size = Vector2(18, 40)
	get_tree().root.add_child(c)
	await get_tree().process_frame
	_mouse(Vector2(10, 10))
	await get_tree().process_frame
	check(keys.panel == null, "E3: no tooltip before the key")
	_key(true)
	check(keys.panel != null and keys.owner_control == b and _label_text(keys.panel) == "Iron gear wheel"
		and keys.panel.get_parent() == b and keys.panel.theme_type_variation == &"TooltipPanel",
		"E3: Shift shows the tooltip under the mouse at once, Godot's way (a TooltipPanel under its owner): %s" % [_label_text(keys.panel)])
	check(b.get_child_count() == 0, "E3: as an internal child, which the button's own children don't count")
	_mouse(Vector2(50, 10))
	await get_tree().process_frame
	await get_tree().process_frame
	check(keys.panel != null and keys.owner_control == c and _label_text(keys.panel) == "custom slot",
		"E3: moving onto another while held shows that one's, its own custom tooltip: %s" % [_label_text(keys.panel)])
	_key(false)
	check(keys.panel == null and not keys.held, "E3: letting go takes it away")
	_mouse(Vector2(10, 10))
	await get_tree().process_frame
	await get_tree().process_frame
	check(keys.panel == null, "E3: and the mouse moving on shows nothing")
	TooltipKeys.enabled = false
	_key(true)
	check(keys.panel == null, "E3: --tooltip-keys=off: nothing, as before")
	_key(false)
	TooltipKeys.enabled = true
	keys.queue_free()


func _mouse(at: Vector2) -> void:
	var mm := InputEventMouseMotion.new()
	mm.position = at
	mm.global_position = at
	Input.parse_input_event(mm)
	Input.flush_buffered_events()


func _key(down: bool) -> void:
	var k := InputEventKey.new()
	k.keycode = KEY_SHIFT
	k.physical_keycode = KEY_SHIFT
	k.pressed = down
	k.shift_pressed = down
	Input.parse_input_event(k)
	Input.flush_buffered_events()


static func _label_text(n: Node) -> String:
	if n == null:
		return ""
	if n is Label:
		return (n as Label).text
	for ch in n.get_children():
		var t := _label_text(ch)
		if t != "":
			return t
	return ""


## The texts of the panel's lines (labels anywhere in them).
static func _texts(info) -> Array:
	var out: Array = []
	var stack: Array = [info._lines]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is Label:
			out.append((n as Label).text)
		for ch in n.get_children():
			stack.append(ch)
	return out


static func _slots(info) -> Array:
	var out: Array = []
	var stack: Array = [info._lines]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n.get_script() == preload("res://scripts/ui/factorio/slot.gd"):
			out.append(n)
		for ch in n.get_children():
			stack.append(ch)
	return out
