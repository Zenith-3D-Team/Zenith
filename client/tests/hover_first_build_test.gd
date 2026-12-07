extends SceneTree
## Headless check for walk-t10, the hover panel's first build (entity_info.gd `--hover-prebuild`):
## 1. while nothing is hovered after the welcome, the panel does its first-time work one step a frame: hidden all
##    along, nothing rebuilt or asked of the mod, every active pack's picture read, then done;
## 2. the first hover then reads no pack picture and costs about what a later hover does;
## 3. a hovered entity shows the same lines, title, status and pack symbol as with `--hover-prebuild=off`;
## 4. new packs (ModelPacks.version) have their pictures read again while hidden.
## Run with `-- --hover-prebuild=off` it fails (1 and 2), as the first hover does it all.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/hover_first_build_test.gd

const TestEnv := preload("res://tests/test_env.gd")
# Loaded once the autoloads exist: preloads would compile before them.
var EntityInfo: Script
var Kit: Script
var WorldMirror: Script
var ProtoDB: Script
var ModelPacks: Script

var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
		print("PASS: ", what)
	else:
		fails += 1
		print("FAIL: ", what)


## What entity_info.gd asks of ui_model.gd: Factoriopedia's lines of an electric crafting machine.
class HoverModel:
	var hover_info := {}
	var map_patch := {}
	var asked: Array = []

	func pedia_data(_kind: String, _name: String) -> Dictionary:
		return {"hp": 300, "etype": "electric", "speed": 0.75, "energy": 150000, "drain": 5000, "pollution": 3,
			"size": [3, 3], "res": {"fire": [0, 70]}}

	func ask_hover_info(unit: int, _proto: int, _fixed: Vector2i) -> void:
		asked.append(unit)

	func count_of(_item: String) -> int:
		return 0


func _initialize() -> void:
	TestEnv.isolate("hover_first_build_test")
	EntityInfo = load("res://scripts/ui/factorio/entity_info.gd")
	Kit = load("res://scripts/ui/factorio/kit.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	ProtoDB = load("res://scripts/world/protos.gd")
	ModelPacks = load("res://scripts/world/model_packs.gd")
	var give_up := func() -> void:
		print("FAIL: timed out (a script error in _run?)")
		quit(1)
	create_timer(120.0).timeout.connect(give_up)
	_run.call_deferred()


var _world: Node
var _player: Node
var _next_unit := 100


func _rec(proto: int):
	_next_unit += 1
	var r = WorldMirror.Rec.new()
	r.key = _next_unit
	r.unit = _next_unit
	r.proto_id = proto
	r.fixed = Vector2i(_next_unit * 256, 0)
	r.extra = {}
	_world.entities[_next_unit] = r
	_world.working[_next_unit] = 1
	return r


func _panel(model):
	var info = EntityInfo.new()
	info.model = model
	info.player = _player
	root.add_child(info)
	return info


## The panel as shown: its title, status, every line's text in order, the pack symbol and its tooltip.
func _snapshot(info) -> Array:
	var out: Array = [info._title.text, info._status.text, info._status.get_parent().visible, info.pack_id,
		info._pack_button.visible, info._pack_button.tooltip_text]
	var stack: Array = [info._lines]
	while not stack.is_empty():
		var n: Node = stack.pop_front()
		if n is Label:
			out.append((n as Label).text)
		elif n is RichTextLabel:
			out.append((n as RichTextLabel).get_parsed_text())
		var kids := n.get_children()
		kids.reverse()
		for c in kids:
			stack.push_front(c)
	return out


func _hover_msec(info, r) -> float:
	var t := Time.get_ticks_usec()
	info.show_entity(r)
	return (Time.get_ticks_usec() - t) / 1000.0


func _run() -> void:
	_world = WorldMirror.new()
	root.add_child(_world)
	_world.protos = ProtoDB.new()
	var stand := GDScript.new()
	stand.source_code = "extends Node\nvar world\nvar combat\n"
	stand.reload()
	_player = stand.new()
	_player.world = _world
	root.add_child(_player)
	# As in the game by the first hover: the item icons' tables made (the quickbar's), the packs read.
	Kit.icon_into(TextureRect.new(), "iron-plate")
	ModelPacks.active()
	for i in 20:
		Kit.poll_icons()
		await process_frame
	var model := HoverModel.new()
	var info = _panel(model)
	await process_frame
	# 1. Before the welcome nothing is planned; after it, one step a frame while nothing is hovered.
	for i in 3:
		info.show_entity(null)
		await process_frame
	check(info.prebuild_steps == 0 and info.prebuilding(), "nothing done before the welcome's prototypes (%d steps)" % info.prebuild_steps)
	_world.protos.add_entities([[2, "assembling-machine-2", "assembling-machine", -1.4, -1.4, 1.4, 1.4, 160, 160, 160, 3, 3],
		[3, "assembling-machine-1", "assembling-machine", -1.4, -1.4, 1.4, 1.4, 160, 160, 160, 3, 3],
		[4, "wooden-chest", "container", -0.35, -0.35, 0.35, 0.35, 200, 180, 0, 1, 1],
		[5, "stone-furnace", "furnace", -0.9, -0.9, 0.9, 0.9, 160, 160, 160, 2, 2]])
	var frames := 0
	var hidden := true
	var worst := 0.0
	while info.prebuilding() and frames < 200:
		var t := Time.get_ticks_usec()
		info.show_entity(null)
		worst = maxf(worst, (Time.get_ticks_usec() - t) / 1000.0)
		hidden = hidden and not info.visible
		frames += 1
		await process_frame
	print("hidden build: %d frames, %d steps, worst step %.2f ms" % [frames, info.prebuild_steps, worst])
	check(not info.prebuilding() and info.prebuild_steps >= 4 and frames == info.prebuild_steps,
		"the hidden build ends, one step a frame (%d steps in %d frames)" % [info.prebuild_steps, frames])
	check(hidden and info.rebuilds == 0 and info._key == "" and info._seen_rec == null, "hidden all along, no rebuild counted, nothing shown")
	check(model.asked.is_empty(), "the hidden build asks the mod nothing (hinfo): %s" % [model.asked])
	var packs: int = ModelPacks.active().size()
	check(not EntityInfo.show_pack or info._pack_pictures.size() >= packs,
		"every active pack's picture read ahead (%d read, %d packs)" % [info._pack_pictures.size(), packs])
	# 2. The first hover: no picture read, about what a later one costs.
	var read_before: int = info._pack_pictures.size()
	var first := _hover_msec(info, _rec(3))
	check(info.visible and info.rebuilds == 1 and model.asked.size() == 1, "the first hover shows its entity and asks for it")
	check(info._pack_pictures.size() == read_before, "the first hover reads no pack picture (%d -> %d)" % [read_before, info._pack_pictures.size()])
	info.show_entity(null)
	await process_frame
	var later: Array = []
	for i in 5:
		later.append(_hover_msec(info, _rec(2 if i % 2 == 0 else 3)))
		info.show_entity(null)
		await process_frame
	later.sort()
	var typical: float = later[2]
	print("first hover %.2f ms, later hovers %s ms" % [first, later])
	check(first <= typical * 1.6 + 0.6, "the first hover costs about what a later one does (%.2f vs %.2f ms)" % [first, typical])
	# 3. The same content as with --hover-prebuild=off.
	var r = _rec(2)
	info.show_entity(r)
	var on_shot := _snapshot(info)
	EntityInfo.prebuild = false
	var plain_model := HoverModel.new()
	var plain = _panel(plain_model)
	await process_frame
	for i in 3:
		plain.show_entity(null)
		await process_frame
	check(plain.prebuild_steps == 0 and plain._pack_pictures.is_empty(), "--hover-prebuild=off: nothing done while hidden")
	plain.show_entity(r)
	var off_shot := _snapshot(plain)
	check(on_shot == off_shot and on_shot.size() > 6, "the same panel both ways: %s / %s" % [on_shot, off_shot])
	var chest = _rec(4)
	info.show_entity(chest)
	plain.show_entity(chest)
	check(_snapshot(info) == _snapshot(plain), "a chest the same both ways too: %s" % [_snapshot(info)])
	EntityInfo.prebuild = true
	# 4. New packs: their pictures read again while hidden.
	info.show_entity(null)
	await process_frame
	var steps: int = info.prebuild_steps
	ModelPacks.version += 1
	frames = 0
	info.show_entity(null)
	while info.prebuilding() and frames < 50:
		frames += 1
		await process_frame
		info.show_entity(null)
	check(not EntityInfo.show_pack or (info.prebuild_steps > steps and not info.prebuilding()),
		"new packs: their pictures read again while hidden (%d -> %d steps)" % [steps, info.prebuild_steps])
	info.queue_free()
	plain.queue_free()
	_player.queue_free()
	_world.queue_free()
	await process_frame
	print("HOVER FIRST BUILD: %d passed, %d failed" % [passes, fails])
	TestEnv.clean()
	quit(1 if fails > 0 else 0)
