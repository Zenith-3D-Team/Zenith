extends Node
## Audit F126: an inserter's and a splitter's filter slots show a filter's quality and comparison and send a quality:
## the held item's, or the one picked in the chooser's quality row.
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs> res://tests/filter_quality_test.tscn

const TestEnv := preload("res://tests/test_env.gd")
const LogicWindows := preload("res://scripts/ui/factorio/logic_windows.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const ItemPicker := preload("res://scripts/ui/factorio/item_picker.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")

var fails := 0
var held := ""


class Screen extends RefCounted:
	var unit := 900
	var model
	var picker
	var held_item := Callable()
	var held_quality := Callable()
	var protos = null
	var _last := {}


func check(cond: bool, msg: String) -> void:
	if not cond:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


func _slots(node: Node) -> Array:
	return node.find_children("*", "", true, false).filter(func(n: Node) -> bool: return is_instance_of(n, Slot))


func _sent(type: String) -> Dictionary:
	var out := {}
	for text: String in Bridge.capture:
		var m: Dictionary = JSON.parse_string(text)
		if m.get("t") == type:
			out = m
	Bridge.capture.clear()
	return out


func _click(slot, button := MOUSE_BUTTON_LEFT) -> void:
	slot.clicked.emit(button, false)


func _run() -> void:
	TestEnv.isolate("filter_quality_test")
	var cap_was = Bridge.capture
	Bridge.capture = []
	var screen := Screen.new()
	screen.model = UiModel.new()
	screen.picker = ItemPicker.new()
	screen.picker.qualities = func() -> Array: return ["normal", "uncommon", "rare"]
	add_child(screen.picker)
	screen.held_item = func() -> String: return held
	screen.held_quality = func() -> String: return "rare"

	var box := LogicWindows.inserter(screen, {"n": 3, "f": ["iron-plate", "copper-plate", ""], "q": ["rare", "normal", "uncommon"],
		"qc": ["=", "=", ">"], "m": "whitelist", "use": 1, "st": 0, "max": 3})
	add_child(box)
	var slots := _slots(box)
	check(slots.size() == 3, "three filter slots (%d)" % slots.size())
	check(slots[0].quality == "rare", "a filter for rare plates shows its quality ('%s')" % slots[0].quality)
	check(slots[1].quality in ["", "normal"] and slots[1].quality_comparator == "", "a plain filter has no mark")
	check(">" in str(slots[2].tip_lines), "a filter for a quality alone says it (%s)" % [slots[2].tip_lines])

	held = "coal"
	_click(slots[1])
	var sent := _sent("set_inserter")
	check(sent.get("f") == ["iron-plate", "coal", ""] and sent.get("q") == ["rare", "rare", "uncommon"]
		and sent.get("qc") == ["=", "=", ">"], "a held rare item sets a rare filter, the others as they were (%s)" % [sent])
	held = ""
	_click(slots[0], MOUSE_BUTTON_RIGHT)
	sent = _sent("set_inserter")
	check(sent.get("f", [""])[0] == "" and sent.get("q", ["-"])[0] == "", "right click clears item and quality (%s)" % [sent])

	_click(slots[1])
	check(screen.picker.offers_quality(), "the chooser has a quality row")
	screen.picker._quality = "uncommon"
	screen.picker._callback.call("item", "steel-plate")
	screen.picker.close()
	sent = _sent("set_inserter")
	check(sent.get("f", ["", ""])[1] == "steel-plate" and sent.get("q", ["", ""])[1] == "uncommon", "the picked quality is sent (%s)" % [sent])

	var split := LogicWindows.splitter(screen, {"i": "none", "o": "left", "f": "iron-plate", "q": "rare", "qc": "="})
	add_child(split)
	slots = _slots(split)
	check(slots.size() == 1 and slots[0].quality == "rare", "a splitter's rare filter shows its quality")
	held = "coal"
	_click(slots[0])
	sent = _sent("set_splitter")
	check(sent.get("f") == "coal" and sent.get("q") == "rare", "and takes the held item's (%s)" % [sent])

	Bridge.capture = cap_was
	print("FILTER QUALITY FAILS: %d" % fails)
	get_tree().quit(1 if fails > 0 else 0)
