extends SceneTree
## Audit F001: an inserter rotated while its arm is live swings between its new pickup and drop ends, as an arm that
## first saw it rotated does: with events (`ie`) and with hand samples (`ih`), on InserterPoseNative and without.
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/inserter_rotate_test.gd

const Arms := preload("res://scripts/world/inserter_arms.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Swing := preload("res://scripts/world/inserter_swing.gd")
const Wire := preload("res://scripts/util/wire.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const UNIT := 7
const BASE := Vector2(10.5, 10.5)
const CYCLE := 40  # ticks: picked at 0, dropped at 20
const TURNED_AT := 200
const END := 480

var passes := 0
var fails := 0


class Rec:
	var unit := 0
	var pos := Vector2.ZERO
	var proto_id := 0
	var dir := 0
	var extra := {}
	var chunk := Vector2i.ZERO


class Chunk:
	var entities := {}
	var content_rev := 0


class StubWorld extends Node3D:
	signal entities_changed(chunk: Vector2i)
	var entities := {}
	var chunks := {}


class StubBelts extends Node3D:
	var tick := -1.0

	func drawn_tick() -> float:
		return tick


class TestArms extends "res://scripts/world/inserter_arms.gd":
	func _decide_mode(arm: Arm) -> bool:
		arm.mode = Arm.Mode.BASIC
		arm.mode_cards = {}
		arm.mode_rig = {}
		arm.mode_pack_ver = ModelLibrary.ModelPacks.version
		arm.mode_model_ver = _model_ver()
		return true


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _init() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _run() -> void:
	var native := NativeLibrary.ensure() and ClassDB.class_exists("InserterPoseNative")
	for events: bool in [true, false]:
		for pose: bool in ([true, false] if native else [false]):
			_scenario(events, pose)
	print("inserter_rotate_test: %s (%d passed, %d failed)" % ["PASS" if fails == 0 else "FAIL", passes, fails])
	quit(1 if fails > 0 else 0)


func _put(world: StubWorld, dir: int) -> void:
	var r := Rec.new()
	r.unit = UNIT
	r.pos = BASE
	r.proto_id = 1
	r.dir = dir
	world.entities[UNIT] = r
	if not world.chunks.has(r.chunk):
		world.chunks[r.chunk] = Chunk.new()
	(world.chunks[r.chunk] as Chunk).entities["i"] = r
	(world.chunks[r.chunk] as Chunk).content_rev += 1
	world.entities_changed.emit(r.chunk)


func _layer(world: StubWorld, belts: StubBelts, protos: ProtoDB) -> Node3D:
	var a: Node3D = TestArms.new()
	a.protos = protos
	a.world = world
	a.belts = belts
	a.eprops = {1: {"x": {"ip": [0, -1.0], "id": [0, 1.0], "rs": 0.04, "es": 0.1}}}
	root.add_child(a)
	a.set_process(false)
	a._pose_native()
	return a


## The hand's position and count at tick `t`: picked every CYCLE ticks, swung over in 14 ticks, dropped half a cycle
## later and swung back; turned at TURNED_AT.
func _hand(t: int) -> Array:
	var turned := t >= TURNED_AT
	var pick := PI * 0.5 if turned else -PI * 0.5
	var p := t % CYCLE
	var f := clampf(float(p if p < CYCLE / 2 else p - CYCLE / 2) / 14.0, 0.0, 1.0)
	# (Out over one side and back over the same.)
	var angle := pick + PI * f if p < CYCLE / 2 else pick + PI - PI * f
	return [BASE + Vector2(cos(angle), sin(angle)), 1 if p < CYCLE / 2 else 0]


func _feed(layers: Array, t: int, events: bool) -> void:
	var h := _hand(t)
	var at: Vector2 = h[0]
	var x := roundi(at.x * 256.0)
	var y := roundi(at.y * 256.0)
	var msg := {}
	if events:
		var l: Array = []
		if t % CYCLE == 0:
			l = [Swing.Ev.PICKED, UNIT, t, 1, 5, 0, x, y, 0]
		elif t % CYCLE == CYCLE / 2:
			l = [Swing.Ev.DROPPED, UNIT, t, 0, 5, 0, x, y, 0]
		elif t % CYCLE == 7:
			l = [Swing.Ev.SYNC, UNIT, t, 1, 5, 0, x, y, 1]  # (read mid-swing: the sweep's side)
		else:
			return
		msg = {"t": "ie", "k": t, "n": 1, "p": 2, "l": l}
	else:
		if t % 6 != 0:
			return
		msg = {"t": "ih", "k": t, "p": 6, "l": [UNIT, x, y, 5 if int(h[1]) > 0 else 0]}
	for a: Node in layers:
		if events:
			a.handle_events(msg.duplicate(true))
		else:
			a.handle(msg.duplicate(true))


func _scenario(events: bool, pose: bool) -> void:
	var what := "%s, %s pose" % ["events" if events else "samples", "native" if pose else "GDScript"]
	Arms.belt_clock = true
	Arms.handoff = true
	Arms.events = true
	Arms.events_items = true
	Arms.rest_arms = false
	Arms.native_pose = pose
	var protos := ProtoDB.new()
	var p := ProtoDB.EntityProto.new()
	p.id = 1
	p.name = "fast-inserter"
	p.type = "inserter"
	protos.entities[1] = p
	protos.entities_by_name[p.name] = p
	var world := StubWorld.new()
	root.add_child(world)
	var belts := StubBelts.new()
	root.add_child(belts)
	_put(world, 0)
	var live := _layer(world, belts, protos)
	var fresh: Node3D = null
	var worst := 0.0
	var at_worst := 0
	for t in range(1, END):
		if t == TURNED_AT:
			_put(world, 8)
			fresh = _layer(world, belts, protos)
		_feed([live] if fresh == null else [live, fresh], t, events)
		belts.tick = float(t - 24)
		var layers: Array = [live] if fresh == null else [live, fresh]
		for a: Node in layers:
			a._process(1.0 / 60.0)
			if a._pn_loop:
				a.sync_arms()
		if t >= TURNED_AT + 3 * CYCLE:
			var la = live._arms.get(UNIT)
			var fa = fresh._arms.get(UNIT)
			if la == null or fa == null:
				worst = INF
				continue
			var d := Vector2.from_angle(la.angle).distance_to(Vector2.from_angle(fa.angle)) + absf(la.reach - fa.reach)
			if d > worst:
				worst = d
				at_worst = t
	var arm = live._arms.get(UNIT)
	var pick: Array = arm.pick if arm != null else []
	check(arm != null and arm.dir == 8, "%s: the arm is bound to the new direction" % what)
	check(pick.size() == 2 and absf(angle_difference(pick[0], PI * 0.5)) < 0.01, "%s: it learnt the new pickup end (%s)" % [what, pick])
	check(worst < 0.01, "%s: it swings as an arm that saw it turned (off by %.3f at tick %d)" % [what, worst, at_worst])
	for n: Node in [live, fresh, belts, world]:
		root.remove_child(n)
		n.free()
