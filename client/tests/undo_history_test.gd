extends SceneTree
## Ctrl+Z / Ctrl+Y of this client's own building and mining (player_input.gd, drag_build.gd), on a made-up world:
## only what a build really puts down is remembered (not what already stood there), and each entry is undone on the
## surface it was made on.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/undo_history_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const TestEnv := preload("res://tests/test_env.gd")

var fails := 0
var checks := 0
var _unit := 100
var bridge: Node
var world: Node3D
var input: Node
var sends: Array = []

const PROTOS := [
	[1, "transport-belt", "transport-belt", -0.4, -0.4, 0.4, 0.4, 1, 1, 1, 1, 1],
	[2, "fast-transport-belt", "transport-belt", -0.4, -0.4, 0.4, 0.4, 1, 1, 1, 1, 1],
	[3, "wooden-chest", "container", -0.35, -0.35, 0.35, 0.35, 1, 1, 1, 1, 1],
	[4, "stone-furnace", "furnace", -0.7, -0.7, 0.7, 0.7, 1, 1, 1, 2, 2],
	[5, "straight-rail", "straight-rail", -1.0, -1.0, 1.0, 1.0, 1, 1, 1, 2, 2],
	[6, "locomotive", "locomotive", -0.6, -2.6, 0.6, 2.6, 1, 1, 1, 2, 6],
	[8, "entity-ghost", "entity-ghost", -0.5, -0.5, 0.5, 0.5, 1, 1, 1, 1, 1],
]


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestWatchdog.watch(self)
	TestEnv.isolate("undo-history")
	_run.call_deferred()


func _run() -> void:
	bridge = root.get_node("Bridge")
	_setup()
	_test_only_new()
	_test_surfaces()
	_test_worlds()
	print("undo_history_test: %s (%d checks, %d failed)" % ["PASS" if fails == 0 else "FAIL", checks, fails])
	bridge.capture = null
	input.free()
	load("res://scripts/world/job_pool.gd").quit()
	TestEnv.clean()
	quit(0 if fails == 0 else 1)


func _setup() -> void:
	world = load("res://scripts/world/world.gd").new()
	world.set_process(false)
	root.add_child(world)
	world.protos.add_entities(PROTOS)
	var cv: Node3D = load("res://scripts/world/chunk_view.gd").new()
	cv.coord = Vector2i.ZERO
	cv.joins = world.joins
	cv.loaded = true
	world.chunks[Vector2i.ZERO] = cv
	world.add_child(cv)
	world.surface_index = 1
	var stub := GDScript.new()
	stub.source_code = "extends \"res://scripts/ui/hud.gd\"\nvar said: Array = []\n\nfunc show_message(text: String) -> void:\n\tsaid.append(text)\n\nfunc count_of(_item: String) -> int:\n\treturn 100\n"
	stub.reload()
	input = load("res://scripts/player/player_input.gd").new()
	input.world = world
	input.hud = stub.new()
	input.drag.pi = input
	bridge.capture = sends


## The `placed_entity` of each made-up item is the prototype of its name.
func _add(proto: int, at: Vector2, extra: Variant = null) -> void:
	_unit += 1
	world._add([_unit, proto, roundi(at.x * 256.0), roundi(at.y * 256.0), 0, extra] if extra != null
		else [_unit, proto, roundi(at.x * 256.0), roundi(at.y * 256.0), 0])


func _build(item: String, at: Vector2, dir := 0) -> int:
	input._undo.clear()
	input.drag._item = item
	input.drag._send_at(item, at, dir)
	return input._undo.size()


func _test_only_new() -> void:
	check(world.protos.placed_entity("wooden-chest") != null, "the made-up items place entities")
	check(_build("wooden-chest", Vector2(2.5, 2.5)) == 1, "a chest on a free tile is remembered")
	_add(1, Vector2(4.5, 2.5))
	_add(3, Vector2(6.5, 2.5))
	_add(4, Vector2(10.0, 3.0))
	check(_build("transport-belt", Vector2(4.5, 2.5)) == 0, "a belt drawn over the same belt is not remembered")
	check(_build("transport-belt", Vector2(4.5, 2.5), 4) == 0, "nor one that only turns the belt there")
	check(_build("fast-transport-belt", Vector2(4.5, 2.5)) == 0, "nor a fast replace of it (the bridge remembers that)")
	check(_build("wooden-chest", Vector2(6.5, 2.5)) == 0, "nor a chest clicked onto a chest")
	check(_build("wooden-chest", Vector2(10.5, 2.5)) == 0, "nor a chest clicked onto a furnace")
	check(_build("stone-furnace", Vector2(7.0, 3.0)) == 0, "nor a furnace that overlaps a chest")
	_add(8, Vector2(12.5, 2.5), {"gh": 3})
	check(_build("wooden-chest", Vector2(12.5, 2.5)) == 1, "a chest built over its ghost is new")
	check(_build("transport-belt", Vector2(14.5, 2.5)) == 1, "a belt on a free tile is remembered")
	_add(5, Vector2(3.0, 9.0))
	check(_build("locomotive", Vector2(3.0, 9.0)) == 1, "the rail under a locomotive is not in its way")
	check(_build("straight-rail", Vector2(3.0, 9.0), 4) == 1, "a crossing rail is new")
	check(_build("straight-rail", Vector2(3.0, 9.0)) == 0, "the same rail again is not")


func _test_surfaces() -> void:
	input._undo.clear()
	input._redo.clear()
	bridge.surface_plans = true
	input._remember({"do": "build", "item": "wooden-chest", "x": 2.5, "y": 2.5, "d": 0})
	input._remember({"do": "mine", "item": "wooden-chest", "x": 3.5, "y": 2.5, "d": 0})
	world.surface_index = 2
	var cmd := _step(true)
	check(cmd.get("t") == "build" and cmd.get("si") == 1, "a mining undone from another surface puts its ghost back on its own: %s" % [cmd])
	cmd = _step(true)
	check(cmd.get("t") == "decon" and cmd.get("si") == 1, "a build undone from another surface marks on its own: %s" % [cmd])
	cmd = _step(false)
	check(cmd.get("t") == "build" and cmd.get("si") == 1, "and redone there: %s" % [cmd])
	world.surface_index = 1
	cmd = _step(true)
	check(cmd.get("t") == "decon" and not cmd.has("si"), "on its own surface nothing more is said: %s" % [cmd])
	# A bridge that takes no surface: refused, nothing sent, the entry kept.
	bridge.surface_plans = false
	input._undo.clear()
	input._remember({"do": "build", "item": "wooden-chest", "x": 2.5, "y": 2.5, "d": 0})
	world.surface_index = 2
	input.hud.said.clear()
	cmd = _step(true)
	check(cmd.is_empty() and input._undo.size() == 1 and input.hud.said == ["You can't undo that from another surface"],
		"an older bridge: refused near the cursor, and kept: %s %s" % [cmd, input.hud.said])


## From the remote view with the map's planning surface set, an undo keeps its own; the lists go with their world.
func _test_worlds() -> void:
	input._undo.clear()
	bridge.surface_plans = true
	world.surface_index = 3
	input._remember({"do": "build", "item": "wooden-chest", "x": 2.5, "y": 2.5, "d": 0})
	input.hud.ui.remote = true
	world.surface_index = 1
	bridge.plan_si = 2
	var cmd := _step(true)
	check(cmd.get("si") == 3, "an undo keeps its own surface while the map plans on another: %s" % [cmd])
	bridge.plan_si = 0
	input.hud.ui.remote = false

	input._remember({"do": "build", "item": "wooden-chest", "x": 2.5, "y": 2.5, "d": 0})
	input.remember_mod(7, "deconstruction")
	input.welcomed(true, false)
	check(input._undo.size() == 2, "a resync of the same world keeps the list")
	_step(true)
	input.welcomed(true, true)
	check(input._undo.is_empty() and input._redo.is_empty() and input._redo_before.is_empty(), "a loaded save empties the lists")
	input._remember({"do": "build", "item": "wooden-chest", "x": 2.5, "y": 2.5, "d": 0})
	input.welcomed(false, false)
	check(input._undo.is_empty(), "and so does another world")
	# A welcome behind the newest tick heard is a loaded save.
	bridge._handle({"t": "dg", "k": 5000})
	bridge._handle({"t": "welcome", "v": 1, "r": 1, "k": 6000, "sid": "a"})
	check(not bridge.world_rewound, "a resync's welcome is not")
	bridge._handle({"t": "dg", "k": 9000})
	bridge._handle({"t": "dg", "k": 2000})
	bridge._handle({"t": "welcome", "v": 1, "r": 2, "k": 2001, "sid": "a"})
	check(bridge.world_rewound, "a welcome behind the ticks heard is a loaded save")


## Ctrl+Z (back) or Ctrl+Y: what it sent ({} nothing).
func _step(back: bool) -> Dictionary:
	sends.clear()
	input._step_history(back, true)
	return JSON.parse_string(sends[0]) if not sends.is_empty() else {}
