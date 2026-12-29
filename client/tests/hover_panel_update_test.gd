extends SceneTree
## Headless check for lt-hover, the hover panel's update in place (entity_info.gd `--hover-panel`):
## a hovered machine's `hinfo` answer comes once a second with its electricity, contents and rates moved, and each
## made every line's nodes anew (10-17 ms frames in the laptop's window run, `in_panel`). With the update in place:
## 1. the panel shows the same as `--hover-panel=old` after every answer (lines, colours, icons, slots, bars), through
##    a line put in and taken out (marked for deconstruction), contents growing, another entity and back;
## 2. an answer makes only its changed lines (old: every line), and an unchanged line keeps its nodes;
## 3. the craft bar the panel moves every frame is the one shown;
## 4. an answer costs less than half what it did (time printed; median of 19).
## Run with `-- --hover-panel=old` it fails (2 and 4): the first panel is then the old one too.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/hover_panel_update_test.gd

const TestEnv := preload("res://tests/test_env.gd")
# Loaded once the autoloads exist: preloads would compile before them.
var EntityInfo: Script
var Kit: Script
var GuiAssets: Script
var WorldMirror: Script
var ProtoDB: Script
var ModelPacks: Script
var Slot: Script

var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
		print("PASS: ", what)
	else:
		fails += 1
		print("FAIL: ", what)


## What entity_info.gd asks of ui_model.gd: Factoriopedia's lines (an electric machine, a chest).
class HoverModel:
	var hover_info := {}
	var map_patch := {}
	var frozen := {}

	func pedia_data(_kind: String, name: String) -> Dictionary:
		if name == "wooden-chest":
			return {"hp": 100, "size": [1, 1]}
		return {"hp": 300, "etype": "electric", "speed": 0.75, "energy": 150000, "drain": 5000, "pollution": 3,
			"size": [3, 3], "res": {"fire": [0, 70]}}

	func ask_hover_info(_unit: int, _proto: int, _fixed: Vector2i) -> void:
		pass

	func count_of(_item: String) -> int:
		return 0


func _initialize() -> void:
	TestEnv.isolate("hover_panel_update_test")
	EntityInfo = load("res://scripts/ui/factorio/entity_info.gd")
	Kit = load("res://scripts/ui/factorio/kit.gd")
	GuiAssets = load("res://scripts/ui/factorio/gui_assets.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	ProtoDB = load("res://scripts/world/protos.gd")
	ModelPacks = load("res://scripts/world/model_packs.gd")
	Slot = load("res://scripts/ui/factorio/slot.gd")
	var give_up := func() -> void:
		print("FAIL: timed out (a script error in _run?)")
		quit(1)
	create_timer(180.0).timeout.connect(give_up)
	_run.call_deferred()


var _world: Node


func _rec(unit: int, proto: int):
	var r = WorldMirror.Rec.new()
	r.key = unit
	r.unit = unit
	r.proto_id = proto
	r.fixed = Vector2i(unit * 256, 0)
	r.extra = {}
	_world.entities[unit] = r
	_world.working[unit] = 1
	return r


## An assembler's answer, as the bridge's modules.lua hover() sends it: electricity, rates, contents, progress.
func _machine_answer(unit: int, i: int) -> Dictionary:
	var output: Array = [["copper-cable", 10 + i % 7]]
	if i >= 6:
		output.append(["copper-cable", 1 + i % 3, "uncommon"])
	return {"t": "hinfo", "u": unit, "at": 1000 + i * 60, "pr": (i * 137) % 1000, "ps": 20,
		"el": {"mx": 155000 + (i % 3) * 1000, "mn": 5000, "e": 2000 + (i * 31) % 500, "b": 2600},
		"io": {"i": [["item", "copper-plate", 1500 + (i % 2) * 250]], "o": [["item", "copper-cable", 3000]]},
		"inv": [["input", [["copper-plate", 3 + i % 5]]], ["output", output]], "eff": {"sp": 0}}


func _chest_answer(unit: int, i: int) -> Dictionary:
	var items: Array = [["iron-plate", 100 + i], ["copper-plate", 50]]
	if i % 2 == 1:
		items.append(["iron-gear-wheel", 7])
	return {"t": "hinfo", "u": unit, "inv": [["chest", items]]}


## The panel's lines as shown: every node's kind and children, labels' text and colour, icons, slots, bars
## (the craft bar's value left out: it moves with the clock).
func _snapshot(info) -> Array:
	var out: Array = [info._title.text, info._status.text, info._status.get_parent().visible]
	_walk(info._lines, out)
	return out


func _walk(n: Node, out: Array) -> void:
	for c in n.get_children():
		if c.is_queued_for_deletion():
			continue
		var entry: Array = [c.get_class(), c.get_child_count()]
		if c is Label:
			entry.append((c as Label).text)
			entry.append((c as Label).get_theme_color("font_color") if (c as Label).has_theme_color_override("font_color") else null)
			entry.append((c as Label).has_theme_font_override("font"))
		elif c is RichTextLabel:
			entry.append((c as RichTextLabel).get_parsed_text())
		elif c is TextureRect:
			entry.append(str(c.get_meta(Kit.ICON_META, "")))
			entry.append((c as TextureRect).tooltip_text)
		elif c.get_script() == Slot:
			entry.append_array([c.item, c.count, c.quality])
		elif c is ProgressBar:
			entry.append(str(c.name))
			if str(c.name) != "Progress":
				entry.append((c as ProgressBar).value)
		elif c is ColorRect:
			entry.append((c as ColorRect).color)
		out.append(entry)
		if not (c is ProgressBar and str(c.name) == "Progress"):  # its "47%" moves with the clock too
			_walk(c, out)


func _panel(model, player: Node):
	var info = EntityInfo.new()
	info.model = model
	info.player = player
	root.add_child(info)
	return info


## The first node in `info`'s lines whose label reads `text`.
func _label_node(info, text: String) -> Node:
	for l in info._lines.find_children("*", "Label", true, false):
		if (l as Label).text == text and not l.is_queued_for_deletion():
			return l
	return null


func _run() -> void:
	_world = WorldMirror.new()
	root.add_child(_world)
	_world.protos = ProtoDB.new()
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar world\nvar combat\nvar cursor_item := \"\"\nvar cursor_quality := \"normal\"\n"
	stand.reload()
	var player: Node = stand.new()
	player.world = _world
	root.add_child(player)
	Kit.icon_into(TextureRect.new(), "iron-plate")
	ModelPacks.active()
	for i in 20:
		Kit.poll_icons()
		await process_frame
	_world.protos.add_entities([[2, "assembling-machine-2", "assembling-machine", -1.4, -1.4, 1.4, 1.4, 160, 160, 160, 3, 3],
		[4, "wooden-chest", "container", -0.35, -0.35, 0.35, 0.35, 200, 180, 0, 1, 1]])
	var model := HoverModel.new()
	var info = _panel(model, player)  # as the switch says (in place by default)
	var plain = _panel(model, player)  # --hover-panel=old
	var mode: bool = EntityInfo.in_place
	# A building in the hand, nothing hovered: its stats (--held-info); nothing for an item that builds nothing.
	var held = _panel(model, player)
	player.cursor_item = "assembling-machine-2"
	held.show_entity(null)
	check(held.visible and held._title.text != "" and held._lines.get_child_count() > 0,
		"the held building's stats show with nothing hovered")
	player.cursor_quality = "rare"
	held.show_entity(null)
	check(held._lines.find_child("QualityMark", true, false) != null, "a held building above normal quality has its marker")
	player.cursor_quality = "normal"
	player.cursor_item = "iron-plate"
	held.show_entity(null)
	check(not held.visible, "nothing for a held item that builds nothing")
	player.cursor_item = ""
	held.queue_free()
	# The hidden first build (--hover-prebuild) runs as in the game.
	for i in 30:
		EntityInfo.in_place = mode
		info.show_entity(null)
		EntityInfo.in_place = false
		plain.show_entity(null)
		await process_frame
	var machine = _rec(101, 2)
	machine.extra = {"r": "copper-cable"}
	var chest = _rec(102, 4)
	var differ: Array = []
	var new_ms: Array = []
	var old_ms: Array = []
	var new_made := 0
	var old_made := 0
	var head_first: Node = null
	var head_same := true
	var bar_ok := true
	var steps: Array = []
	for i in 20:
		steps.append([machine, i])
	for i in 4:
		steps.append([chest, i])
	for i in 4:
		steps.append([machine, 20 + i])
	for s: Array in steps:
		var r = s[0]
		var i: int = s[1]
		if r == machine:
			if i == 10:
				r.extra = {"r": "copper-cable", "d": 1}  # a line put in mid-panel
			elif i == 14:
				r.extra = {"r": "copper-cable"}
		model.hover_info = _machine_answer(r.unit, i) if r == machine else _chest_answer(r.unit, i)
		var made0: int = info.lines_made
		var plain0: int = plain.lines_made
		EntityInfo.in_place = mode
		var t := Time.get_ticks_usec()
		info.show_entity(r)
		var dt_new := (Time.get_ticks_usec() - t) / 1000.0
		EntityInfo.in_place = false
		t = Time.get_ticks_usec()
		plain.show_entity(r)
		var dt_old := (Time.get_ticks_usec() - t) / 1000.0
		if _snapshot(info) != _snapshot(plain):
			differ.append("%s answer %d" % [str(r.key), i])
			if differ.size() == 1:
				var sa := _snapshot(info)
				var sb := _snapshot(plain)
				for k in maxi(sa.size(), sb.size()):
					if k >= sa.size() or k >= sb.size() or sa[k] != sb[k]:
						print("first difference at %d: %s / %s" % [k, sa.slice(k, k + 3), sb.slice(k, k + 3)])
						break
		if r == machine and i >= 1 and i < 20:
			new_ms.append(dt_new)
			old_ms.append(dt_old)
			new_made += info.lines_made - made0
			old_made += plain.lines_made - plain0
			var head := _label_node(info, "Ingredients:")
			if head_first == null:
				head_first = head
			head_same = head_same and head != null and head == head_first
			bar_ok = bar_ok and info._craft_bar != null and is_instance_valid(info._craft_bar) and info._craft_bar.is_inside_tree() \
				and info._lines.is_ancestor_of(info._craft_bar)
		await process_frame
	EntityInfo.in_place = mode
	check(differ.is_empty(), "the panel shows the same as --hover-panel=old after every answer (%d differ: %s)" % [differ.size(), differ])
	print("lines made over 19 answers: this panel %d, old %d" % [new_made, old_made])
	check(new_made * 4 <= old_made and new_made <= 19 * 4, "an answer makes only its changed lines (%d vs %d)" % [new_made, old_made])
	check(head_same, "an unchanged line keeps its nodes (the Ingredients heading)")
	check(bar_ok, "the craft bar moved every frame is the one shown")
	new_ms.sort()
	old_ms.sort()
	var mid := new_ms.size() / 2
	print("an answer's show_entity: this panel median %.2f ms (max %.2f), old median %.2f ms (max %.2f)" % [new_ms[mid], new_ms[-1],
		old_ms[mid], old_ms[-1]])
	check(new_ms[mid] < old_ms[mid] * 0.5, "an answer costs less than half (%.2f vs %.2f ms)" % [new_ms[mid], old_ms[mid]])
	# Frozen: the state the bridge answers with (`reason`), also for what has no working state of its own (a pipe, an
	# inserter). Until that answer comes the panel doesn't say so.
	_world.working.erase(chest.unit)
	var frozen_word: String = load("res://scripts/ui/factorio/machine_screen.gd").status_text("frozen")
	for r in [machine, chest]:
		var answer: Dictionary = _machine_answer(r.unit, 0) if r == machine else _chest_answer(r.unit, 0)
		model.hover_info = answer
		info.show_entity(r)
		var before: String = info._status.text
		var shown: bool = info._status.get_parent().visible
		model.frozen = {r.unit: true}
		info.show_entity(r)
		check(info._status.text != frozen_word, "a frozen %s waits for the bridge's answer: %s" % [r.key, info._status.text])
		model.hover_info = answer.merged({"reason": "frozen"})
		info.show_entity(r)
		check(info._status.get_parent().visible and info._status.text == frozen_word and frozen_word != before
			and info._dot.texture == GuiAssets.status_dot("red"), "and says so with it: %s" % info._status.text)
		model.frozen = {}
		model.hover_info = answer
		info.show_entity(r)
		check(info._status.get_parent().visible == shown and (not shown or info._status.text == before), "thawed: as before")
	info.queue_free()
	plain.queue_free()
	player.queue_free()
	_world.queue_free()
	await process_frame
	print("HOVER PANEL UPDATE: %d passed, %d failed" % [passes, fails])
	TestEnv.clean()
	quit(1 if fails > 0 else 0)
