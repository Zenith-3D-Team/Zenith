extends SceneTree
## The bridge's long lists (tools/mod_tests/bridge_world/96_long_lists.py writes the parts it really sends) through
## list_join.gd: in order, out of order, with a part lost, with a part twice. A half list never comes out, and the
## bridge's next sending gives the whole one.

const ListJoin := preload("res://scripts/ui/factorio/list_join.gd")

var _failed := 0


func _initialize() -> void:
	await process_frame  # (the autoloads, which the scripts below name)
	var fixture: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://tests/data/long_lists.json"))
	_check(fixture is Dictionary and not fixture.is_empty(), "the fixture is read")
	for key: String in (fixture if fixture is Dictionary else {}):
		var parts: Array = fixture[key]
		var whole: Array = []
		for p in parts:
			whole.append_array(p["l"])
		var n := parts.size()
		var store := {}
		_check(n > 1 and _feed(store, parts) == [whole], key + ": in order")
		var backwards := parts.duplicate()
		backwards.reverse()
		_check(_feed(store, backwards) == [], key + ": backwards gives nothing")
		_check(_feed(store, parts) == [whole], key + ": and the next sending is whole")
		for lost in n:
			var short := parts.duplicate()
			short.remove_at(lost)
			_check(_feed(store, short) == [], key + ": part %d lost gives nothing" % (lost + 1))
			_check(_feed(store, parts) == [whole], key + ": part %d lost, the next sending is whole" % (lost + 1))
		for twice in n:
			var long := parts.duplicate()
			long.insert(twice, parts[twice])
			var got := _feed(store, long)
			# (The last one twice is over before its copy; a one-part start again is a new sending.)
			_check(got == [whole], key + ": part %d twice" % (twice + 1))
	_wiring()
	_section_delete()
	print("long_lists_test: %s" % ("PASS" if _failed == 0 else "FAIL (%d)" % _failed))
	quit(0 if _failed == 0 else 1)


## The three that gather lists go through list_join.gd: a part lost leaves them without one, not with half.
func _wiring() -> void:
	var first := {"t": "techs", "part": 1, "parts": 3, "l": [1]}
	var last := {"t": "techs", "part": 3, "parts": 3, "l": [3]}
	var model: Variant = load("res://scripts/ui/factorio/ui_model.gd").new()
	_check(model._gather(first) == null and model._gather(last) == null, "ui_model: a part lost gives nothing")
	var screen: Variant = load("res://scripts/ui/factorio/machine_screen.gd").new()
	for p: Dictionary in [first, last]:
		screen.handle_list(p.merged({"t": "gl", "lk": "rl", "u": 7}, true))
	_check(screen._long_lists.is_empty(), "machine_screen: a part lost gives nothing")
	screen.free()
	var planner: Variant = load("res://scripts/ui/factorio/planner_model.gd").new()
	planner.player_name = "before"
	for p: Dictionary in [first, last]:
		planner.handle(p.merged({"t": "bpl", "src": "player", "who": "after", "l": [[1, "blueprint", "P", []]]}, true))
	_check(planner.player_name == "before", "planner_model: a part lost leaves the library as it was")


## A section's delete says which section was drawn (the bridge: 126_section_delete_shifted.py).
func _section_delete() -> void:
	var panels: Variant = load("res://scripts/ui/factorio/production_panels.gd")
	var iron := ["iron-plate", "normal", 10, -1, "", -1]
	var msg: Dictionary = panels.section_delete(4, {"i": 2, "g": "Main", "n": 3, "f": [iron]})
	_check(msg == {"t": "set_section", "u": 4, "i": 2, "del": 1, "was_g": "Main", "was_n": 3, "was_1": iron}, "delete names the section: %s" % [msg])
	msg = panels.section_delete(0, {"i": 1, "f": {}})
	_check(msg == {"t": "set_section", "u": 0, "i": 1, "del": 1, "was_g": ""}, "delete of an empty one, an older bridge's: %s" % [msg])


## Every list that came out while `parts` went in.
func _feed(store: Dictionary, parts: Array) -> Array:
	var out: Array = []
	for p: Dictionary in parts:
		var list: Variant = ListJoin.take(store, "k", p)
		if list != null:
			out.append(list)
	return out


func _check(cond: bool, what: String) -> void:
	if not cond:
		_failed += 1
		printerr("FAIL: " + what)
