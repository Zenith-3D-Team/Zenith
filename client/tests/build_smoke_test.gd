extends SceneTree
## The smoke round what is built (build_smoke.gd): which entities have it, how many puffs and where, their size,
## length and fade, the range, the cap a frame, none for a chunk coming into view, vehicles by the bridge's word
## that one was placed, and --build-smoke=off.
##   godot --headless --audio-driver Dummy --path client -s res://tests/build_smoke_test.gd
## Prints "BUILD SMOKE FAILS: 0" when all pass; quits with 1 otherwise.

const TestEnv := preload("res://tests/test_env.gd")
## (Loaded at run time: they name the Bridge autoload, there by then.)
var FxScript: Script
var WorldMirror: Script
var BuildSmoke: Script

const ASM := 10
const CHEST := 11
const RAIL := 12
const GHOST := 13
const TILE_GHOST := 14
const TREE := 15
const REMNANT := 16
const SPLITTER := 17
const DECK := 18
const NEST := 19
const RAMP := 20
const CAR := 21
const WAGON := 22

var fails := 0
var fx: Node


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("build-smoke-test")
	create_timer(60.0).timeout.connect(func() -> void:
		print("FAIL build_smoke_test: timed out")
		quit(1))
	_run.call_deferred()


func _pool(name := "build-smoke") -> Object:
	return fx.sprites._pools.get(name)


func _count(name := "build-smoke") -> int:
	var pool := _pool(name)
	return pool.cards.size() if pool != null else -1


## Sends an `add` in a frame of its own; returns how many cards it made.
func _add(id: int, at: Vector2, dir := 0, extra := {}) -> int:
	await process_frame
	fx.sprites.clear()
	fx._on_add([1, id, int(at.x * 256.0), int(at.y * 256.0), dir, extra])
	return _count()


func _run() -> void:
	FxScript = load("res://scripts/fx/fx.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	BuildSmoke = load("res://scripts/fx/build_smoke.gd")
	var FxSettings: Script = load("res://scripts/fx/fx_settings.gd")
	FxSettings.effects_enabled = true
	var w: Node = WorldMirror.new()
	w.protos.add_entities([
		[ASM, "assembling-machine-1", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 0, 0, 0, 3, 3],
		[CHEST, "wooden-chest", "container", -0.5, -0.5, 0.5, 0.5, 0, 0, 0, 1, 1],
		[RAIL, "straight-rail", "straight-rail", -1.7, -0.8, 1.7, 0.8, 0, 0, 0, 2, 2],
		[GHOST, "entity-ghost", "entity-ghost", -0.5, -0.5, 0.5, 0.5, 0, 0, 0, 1, 1],
		[TILE_GHOST, "tile-ghost", "tile-ghost", -0.5, -0.5, 0.5, 0.5, 0, 0, 0, 1, 1],
		[TREE, "tree-plant", "plant", -0.5, -0.5, 0.5, 0.5, 0, 0, 0, 1, 1],
		[REMNANT, "assembling-machine-1-remnants", "corpse", -1.5, -1.5, 1.5, 1.5, 0, 0, 0, 3, 3],
		[SPLITTER, "splitter", "splitter", -1, -0.5, 1, 0.5, 0, 0, 0, 2, 1],
		[DECK, "elevated-straight-rail", "elevated-straight-rail", -1.7, -0.8, 1.7, 0.8, 0, 0, 0, 2, 2],
		[RAMP, "rail-ramp", "rail-ramp", -1.7, -0.8, 1.7, 0.8, 0, 0, 0, 4, 16],
		[NEST, "biter-spawner", "unit-spawner", -2, -2, 2, 2, 0, 0, 0, 4, 4],
		[CAR, "car", "car", -0.7, -1.0, 0.7, 1.0, 0, 0, 0, 2, 2],
		[WAGON, "cargo-wagon", "cargo-wagon", -1.0, -2.7, 1.0, 3.3, 0, 0, 0, 2, 6],
	])
	fx = FxScript.new()
	fx.world = w
	fx.avatar = load("res://scripts/player/avatar.gd").new()
	fx.sfx.silent = true
	root.add_child(fx.sfx)
	root.add_child(fx.sprites)
	await process_frame

	# Who has it.
	check(await _add(ASM, Vector2(5, 5)) == 12, "a 3x3 machine: 12 puffs, one a tile of its edge: %d" % _count())
	check(_count("dust") == 0, "and none of the old brown ones: %d" % _count("dust"))
	check(await _add(CHEST, Vector2(5, 5)) == 4 and await _add(RAIL, Vector2(5, 5)) == 8, "a chest 4, a rail 8")
	check(await _add(GHOST, Vector2(5, 5), 0, {"gh": ASM}) == 0 and await _add(TILE_GHOST, Vector2(5, 5)) == 0
		and await _add(TREE, Vector2(5, 5)) == 0 and await _add(REMNANT, Vector2(5, 5)) == 0 and await _add(NEST, Vector2(5, 5)) == 0,
		"none for a ghost, a tile ghost, a plant, remnants or a nest")
	check(BuildSmoke.puffs_for(Vector2(9, 9)) == BuildSmoke.MAX_PUFFS, "a rocket silo has no more than the most")

	# Round the edge of the box as it is turned, on the ground or the deck.
	await _add(SPLITTER, Vector2(5, 5), 4)
	var box := Rect2(4.5, 4.0, 1.0, 2.0)
	check(_on_edge(box, 0.25), "a splitter facing east: round its turned box")
	await _add(DECK, Vector2(5, 5))
	check(_on_edge(Rect2(4, 4, 2, 2), 4.7), "an elevated rail: at its deck")
	await _add(RAMP, Vector2(10, 5), 4)
	check(_on_edge(Rect2(2.2, 3.2, 15.6, 3.6), 0.25), "a ramp facing east: round all of it, not its small selection box")

	# smoke-building's data: 50 px at scale 0.5, 45 ticks, the last 20 fading; gone after them.
	await _add(CHEST, Vector2(5, 5))
	var pool := _pool()
	check(absf(BuildSmoke.WIDTH - 0.78125) < 0.0001 and absf(BuildSmoke.LIFE - 0.75) < 0.0001 and absf(float(pool.fade_out) - 20.0 / 45.0) < 0.001,
		"0.78 tiles, 45 ticks, the last 20 fading")
	var nat: Object = pool.nat
	nat.step_pool(pool.id, 0.3, pool.mm_rid, false, true)
	var buf: PackedFloat32Array = nat.pool_buffer(pool.id)
	check(is_equal_approx(buf[0], 0.78125) and is_equal_approx(buf[15], 1.0)
		and (int(pool.frames) == 1 or floori(buf[16]) == 9),
		"18 ticks in: its size and opacity unchanged, the 10th frame (half a frame a tick): %s" % [[buf[0], buf[15], buf[16]]])
	nat.step_pool(pool.id, 0.3, pool.mm_rid, false, true)
	buf = nat.pool_buffer(pool.id)
	check(absf(buf[15] - 0.45) < 0.02, "36 ticks in it is fading: %.2f" % buf[15])
	nat.step_pool(pool.id, 0.2, pool.mm_rid, false, true)
	check(_count() == 0, "gone after 45 ticks")

	# Where it is looked for: round the point looked at, past the old 16 tiles, not beyond the view.
	check(await _add(ASM, Vector2(40, 0)) == 12 and await _add(ASM, Vector2(60, 0)) == 0, "shown 40 tiles off, not 60")

	# A frame's cap: a blueprint many robots build at once.
	await process_frame
	fx.sprites.clear()
	for i in 60:
		fx._on_add([i + 1, ASM, i * 128, 0, 0])
	check(_count() == BuildSmoke.MAX_FRAME, "60 machines in one frame: %d cards at most, got %d" % [BuildSmoke.MAX_FRAME, _count()])

	# Only an `add` is a build: a chunk's `ents` come into view without one.
	var bridge: Node = root.get_node("Bridge")
	var was_ready: bool = bridge.world_ready
	bridge.world_ready = true
	await process_frame
	fx.sprites.clear()
	fx.handle({"t": "ents", "cx": 0, "cy": 0, "part": 1, "parts": 1, "e": [[1, ASM, 1280, 1280, 0]]})
	check(_count() == 0, "a chunk coming into view: none")
	fx.handle({"t": "add", "e": [1, ASM, 1280, 1280, 0]})
	check(_count() == 12, "the same machine built: its puff")

	# A vehicle is a mover: coming into view it has none, only as the bridge says it was placed, round its box as it stands.
	await process_frame
	fx.sprites.clear()
	fx.handle({"t": "mv", "k": 100, "part": 1, "parts": 1, "p": 2, "l": [[7, CAR, 1280, 1280, 125]]})
	check(_count() == 0, "a car driving into view: none")
	fx.handle({"t": "esnd", "p": CAR, "c": "bt", "x": 1280, "y": 1280, "o": 125})
	check(_count() == BuildSmoke.puffs_for(Vector2(1.4, 2.0)) and _on_edge(Rect2(4.3, 4.0, 1.4, 2.0), 0.25, TAU / 8.0),
		"a car placed facing north-east: round its turned box: %d" % _count())
	await process_frame
	fx.sprites.clear()
	fx.handle({"t": "esnd", "p": WAGON, "c": "bt", "x": 1280, "y": 1280, "o": 250})
	check(_count() == BuildSmoke.puffs_for(Vector2(2.0, 6.0)) and _on_edge(Rect2(1.7, 4.0, 6.0, 2.0), 0.25), "a wagon facing east: %d" % _count())
	BuildSmoke.on = false
	await process_frame
	fx.sprites.clear()
	fx.handle({"t": "esnd", "p": CAR, "c": "bt", "x": 1280, "y": 1280, "o": 0})
	check(_count() == 0, "--build-smoke=off: none for vehicles, as before")
	BuildSmoke.on = true
	bridge.world_ready = was_ready

	# The switches.
	FxSettings.effects_enabled = false
	check(await _add(ASM, Vector2(5, 5)) == 0, "smoke and particles off: none")
	FxSettings.effects_enabled = true
	BuildSmoke.on = false
	check(await _add(ASM, Vector2(5, 5)) == 0 and _count("dust") == 8, "--build-smoke=off: the 8 brown puffs, as before: %d" % _count("dust"))
	BuildSmoke.on = true

	print("BUILD SMOKE FAILS: ", fails)
	var av: Node = fx.avatar
	fx.avatar = null
	fx.world = null
	_free_tree(fx)
	_free_tree(av)
	_free_tree(w)
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


## Frees a node never added to the tree, with the member nodes its vars made (they aren't its children).
func _free_tree(n: Node) -> void:
	for p in n.get_property_list():
		if int(p["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE:
			var v: Variant = n.get(str(p["name"]))
			if typeof(v) == TYPE_OBJECT and is_instance_valid(v) and v is Node and v != n \
					and not (v as Node).is_inside_tree() and (v as Node).get_parent() == null:
				_free_tree(v as Node)
	n.free()


## Every live card stands on the edge of the box (turned by `turn` round its middle), at height `y`.
func _on_edge(box: Rect2, y: float, turn := 0.0) -> bool:
	var cards := 0
	var pool := _pool()
	var nat: Object = pool.nat
	nat.step_pool(pool.id, 0.0, pool.mm_rid, false, true)
	var buf: PackedFloat32Array = nat.pool_buffer(pool.id)
	for i in _count():
		var at := box.get_center() + (Vector2(buf[i * 20 + 3], buf[i * 20 + 11]) - box.get_center()).rotated(-turn)
		var gap := minf(minf(absf(at.x - box.position.x), absf(at.x - box.end.x)), minf(absf(at.y - box.position.y), absf(at.y - box.end.y)))
		if gap > 0.01 or not box.grow(0.01).has_point(at) or absf(buf[i * 20 + 7] - y) > 0.01:
			print("  a card off the edge: %s y %.2f" % [at, buf[i * 20 + 7]])
			return false
		cards += 1
	return cards == BuildSmoke.puffs_for(box.size)
