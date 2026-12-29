extends Node3D
## Audit F131: a ghost Factorio still has stays when something that may share its tiles arrives (a tree, a rock or
## cliff, something marked for deconstruction, a rail on a rail ghost's line, a signal or gate beside one); a building
## built over a ghost still takes it.

const TestEnv := preload("res://tests/test_env.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")

const CHEST := 1
const ASSEMBLER := 2
const TREE := 3
const ROCK := 4
const CLIFF := 5
const RAIL := 6
const CURVE := 7
const SIGNAL := 8
const GATE := 9
const GHOST := 10

var passes := 0
var fails := 0
var w: WorldMirror
var cv: ChunkView
var unit := 100


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


static func _proto(id: int, name: String, type: String, size: int) -> Array:
	var h := size * 0.5 - 0.1
	return [id, name, type, -h, -h, h, h, 100, 100, 100, size, size]


## A fresh world with one chunk.
func _fresh() -> void:
	if w != null:
		remove_child(w)
		w.free()
	w = WorldMirror.new()
	add_child(w)
	w.set_process(false)
	w.surface_index = 1
	w.protos.add_entities([_proto(CHEST, "wooden-chest", "container", 1), _proto(ASSEMBLER, "assembling-machine-1", "assembling-machine", 3),
		_proto(TREE, "tree-01", "tree", 2), _proto(ROCK, "big-rock", "simple-entity", 3), _proto(CLIFF, "cliff", "cliff", 4),
		_proto(RAIL, "straight-rail", "straight-rail", 2), _proto(CURVE, "curved-rail-a", "curved-rail-a", 4),
		_proto(SIGNAL, "rail-signal", "rail-signal", 1), _proto(GATE, "gate", "gate", 1), _proto(GHOST, "entity-ghost", "entity-ghost", 1)])
	cv = ChunkView.new()
	cv.coord = Vector2i.ZERO
	w.add_child(cv)
	w.chunks[Vector2i.ZERO] = cv


## A record at tile point (x, y); returns its key.
func _put(proto: int, x: float, y: float, dir := 0, extra := {}) -> int:
	unit += 1
	w._add_fields(unit, proto, int(x * 256.0), int(y * 256.0), dir, extra.duplicate())
	return unit


func _ghost(of: int, x: float, y: float, dir := 0) -> int:
	return _put(GHOST, x, y, dir, {"gh": of})


## Ghost first, then the entity: whether the ghost is still there.
func _stays(ghost_of: int, gx: float, gy: float, gdir: int, proto: int, x: float, y: float, dir := 0, extra := {}) -> bool:
	_fresh()
	var g := _ghost(ghost_of, gx, gy, gdir)
	_put(proto, x, y, dir, extra)
	return w.entities.has(g)


func _run() -> void:
	TestEnv.isolate("ghost_coexist_test")
	# What Factorio keeps both of.
	check(_stays(ASSEMBLER, 10.5, 10.5, 0, TREE, 11.0, 11.0), "a tree arriving leaves the ghost over it")
	check(_stays(ASSEMBLER, 10.5, 10.5, 0, TREE, 10.5, 10.5), "a tree exactly on a ghost's centre leaves it")
	check(_stays(ASSEMBLER, 10.5, 10.5, 0, ROCK, 11.5, 10.5), "a rock leaves the ghost over it")
	check(_stays(ASSEMBLER, 10.5, 10.5, 0, CLIFF, 12.0, 10.0), "a cliff leaves the ghost over it")
	check(_stays(ASSEMBLER, 10.5, 10.5, 0, CHEST, 9.5, 9.5, 0, {"d": 1}), "a chest marked for deconstruction leaves the ghost over it")
	check(_stays(ASSEMBLER, 10.5, 10.5, 0, ASSEMBLER, 10.5, 10.5, 0, {"d": 1}), "a marked machine on the ghost's centre leaves it")
	check(_stays(CURVE, 12.0, 12.0, 0, RAIL, 11.0, 11.0), "a rail leaves a crossing rail ghost")
	check(_stays(RAIL, 11.0, 11.0, 4, RAIL, 11.0, 11.0, 0), "a rail leaves the other line's ghost at the same place")
	check(_stays(SIGNAL, 12.5, 10.5, 0, CURVE, 12.0, 12.0), "a curved rail leaves a signal ghost beside it")
	check(_stays(CURVE, 12.0, 12.0, 0, SIGNAL, 12.5, 10.5), "a signal leaves the rail ghost beside it")
	check(_stays(RAIL, 11.0, 11.0, 4, GATE, 10.5, 10.5), "a gate leaves the rail ghost under it")
	check(_stays(GATE, 10.5, 10.5, 0, RAIL, 11.0, 11.0, 4), "a rail leaves the gate ghost over it")
	check(_stays(SIGNAL, 12.5, 10.5, 0, RAIL, 11.0, 11.0, 0), "a straight rail leaves a signal ghost beside it")
	check(_stays(SIGNAL, 9.5, 10.5, 0, RAIL, 11.0, 11.0, 8), "and one on its other side")
	# What takes a ghost away, as before.
	check(not _stays(SIGNAL, 11.5, 10.5, 0, RAIL, 11.0, 11.0, 0), "a straight rail through a signal's ghost takes it")
	check(not _stays(CHEST, 10.5, 10.5, 0, CHEST, 10.5, 10.5), "the ghost's own entity built takes it")
	check(not _stays(ASSEMBLER, 10.5, 10.5, 0, CHEST, 9.5, 9.5), "a chest built over a machine's ghost takes it")
	check(not _stays(CHEST, 10.5, 10.5, 0, ASSEMBLER, 11.5, 10.5), "a machine built over a chest's ghost takes it")
	check(not _stays(RAIL, 11.0, 11.0, 4, RAIL, 11.0, 11.0, 4), "a rail ghost's own rail takes it")
	check(not _stays(ASSEMBLER, 10.5, 10.5, 0, RAIL, 11.0, 11.0), "a rail over a machine's ghost takes it")
	print("ghost_coexist_test: %s (%d passed, %d failed)" % ["PASS" if fails == 0 else "FAIL", passes, fails])
	get_tree().quit(1 if fails > 0 else 0)
