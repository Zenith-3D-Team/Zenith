extends SceneTree
## P1's train visualization (train_vis.gd): behind a held train stop, a box for each stock of a train
## stopping there, 7 tiles apart, the front one's centre 4 behind the stop's rail end (2.1.24), along
## straight rails, round a curve, up a ramp onto elevated rails, the straighter way at a fork, none
## past the rails' end; white, the last yellow; worked out again only when the spot, the length or a
## chunk it crossed changes. Also G2 and P1's settings read from Factorio's config.ini.
##   godot --headless --audio-driver Dummy --path client -s res://tests/train_vis_test.gd
## Prints "TRAIN VIS FAILS: 0" when all pass; quits with 1 otherwise.

const ProtoDB := preload("res://scripts/world/protos.gd")
const FactorioSettings := preload("res://scripts/menu/factorio_settings.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const TestEnv := preload("res://tests/test_env.gd")

## Loaded once the autoloads are up (they name Bridge): train_vis.gd, rail_blocks.gd, rail_planner.gd, world.gd.
var TrainVis: Script
var RailBlocks: Script
var RailPlanner: Script
var WorldMirror: Script


## What train_vis.gd reads of world.gd: its chunks' records and content revisions, and the prototypes.
class FakeChunk:
	var entities := {}
	var content_rev := 0


class FakeWorld:
	var chunks := {}
	var protos := ProtoDB.new()
	var rec_class: Variant  # world.gd's Rec
	var _next := 1

	func add(name: String, pos: Vector2, dir: int) -> void:
		var r: Object = rec_class.new()
		r.unit = _next
		r.key = _next
		_next += 1
		r.proto_id = protos.entities_by_name[name].id
		r.pos = pos
		r.dir = dir
		var c := Vector2i(floori(pos.x / 32.0), floori(pos.y / 32.0))
		r.chunk = c
		if not chunks.has(c):
			chunks[c] = FakeChunk.new()
		(chunks[c] as FakeChunk).entities[r.key] = r


var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _world() -> FakeWorld:
	var w := FakeWorld.new()
	w.rec_class = WorldMirror.get("Rec")
	w.protos.add_entities([
		[1, "straight-rail", "straight-rail", -1, -1, 1, 1, 0, 0, 0, 2, 2],
		[2, "curved-rail-a", "curved-rail-a", -1, -2.5, 1, 2.5, 0, 0, 0, 2, 5],
		[3, "half-diagonal-rail", "half-diagonal-rail", -1, -1, 1, 1, 0, 0, 0, 2, 2],
		[4, "rail-ramp", "rail-ramp", -2, -8, 2, 8, 0, 0, 0, 4, 16],
		[5, "elevated-straight-rail", "elevated-straight-rail", -1, -1, 1, 1, 0, 0, 0, 2, 2],
		[6, "train-stop", "train-stop", -1, -1, 1, 1, 0, 0, 0, 2, 2],
	])
	return w


## Lays pieces on from the end `at` (pointing along `dir`) by rail_extensions.json's `ext`, each of
## `names` the first extension of that name; returns the last end [pos, dir].
func _lay(w: FakeWorld, at: Vector2i, dir: int, names: Array, prefix := "") -> Array:
	var ext: Dictionary = RailPlanner.data()["ext"]
	for name: String in names:
		var picked: Array = []
		for e: Array in ext[str(dir)]:
			if str(e[0]) == name:
				picked = e
				break
		check(not picked.is_empty(), "rail_extensions has a %s from direction %d" % [name, dir])
		if picked.is_empty():
			return [at, dir]
		w.add(prefix + name, Vector2(at + Vector2i(int(picked[2]), int(picked[3]))), int(picked[1]))
		at = at + Vector2i(int(picked[5]), int(picked[6]))
		dir = int(picked[4])
	return [at, dir]


func _initialize() -> void:
	TestEnv.isolate("train_vis_test")
	_run.call_deferred()


func _run() -> void:
	TrainVis = load("res://scripts/player/train_vis.gd")
	RailBlocks = load("res://scripts/player/rail_blocks.gd")
	RailPlanner = load("res://scripts/player/rail_planner.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	var straight: Array = []
	for _i in 30:
		straight.append("straight-rail")

	# A north-south line: the stop east of the rail at (15, 11), trains stopping northwards there.
	var w := _world()
	w.add("straight-rail", Vector2(15, 11), 0)
	_lay(w, Vector2i(15, 12), 8, straight)
	var boxes: Array = TrainVis.boxes(w, Vector2(17, 11), 0, 5)
	var centres: Array = boxes.map(func(b: Dictionary) -> Vector2: return b["c"])
	check(centres == [Vector2(15, 14), Vector2(15, 21), Vector2(15, 28), Vector2(15, 35), Vector2(15, 42)],
		"5 boxes 7 apart, the first one's centre 4 behind the rail end at y 10: %s" % [centres])
	check(boxes.size() == 5 and (boxes[0]["a"] as Vector2).is_equal_approx(Vector2(0, -1))
		and boxes.filter(func(b: Dictionary) -> bool: return bool(b["last"])).size() == 1 and bool(boxes[4]["last"]),
		"facing the stop's way, only the last one marked last")
	var vis: RefCounted = TrainVis.new()
	var marks: Array = vis.marks(w, Vector2(17, 11), 0, 5)
	var yellow := marks.filter(func(m: Dictionary) -> bool: return m["c"] == TrainVis.LAST)
	var white := marks.filter(func(m: Dictionary) -> bool: return m["c"] == TrainVis.NOT_LAST)
	check(marks.size() == 20 and yellow.size() == 4 and white.size() == 16 and str(marks[0]["k"]) == "line",
		"four lines a box, 16 white and 4 yellow: %d %d %d" % [marks.size(), white.size(), yellow.size()])
	var a: Vector2 = marks[0]["a"]
	var b: Vector2 = marks[0]["b"]
	check(is_equal_approx(a.distance_to(b), TrainVis.BOX_WIDTH) or is_equal_approx(a.distance_to(b), TrainVis.BOX_LENGTH),
		"a box is 6 x 1.6 tiles: %f" % a.distance_to(b))
	# Facing east (a stop south of an east-west rail): the boxes go west.
	var we := _world()
	we.add("straight-rail", Vector2(45, 1), 4)
	_lay(we, Vector2i(44, 1), 12, straight)
	var east: Array = TrainVis.boxes(we, Vector2(45, 3), 4, 3)
	check(east.map(func(e: Dictionary) -> Vector2: return e["c"]) == [Vector2(42, 1), Vector2(35, 1), Vector2(28, 1)],
		"facing east, as 2.1.24 stopped a train at a stop at (45, 3): centres 42, 35, 28: %s" % [east.map(func(e: Dictionary) -> Vector2: return e["c"])])

	# Cached: the same spot asks nothing again; a chunk it crossed changing, or another length, does.
	var v0: int = vis.version
	vis.marks(w, Vector2(17, 11), 0, 5)
	var same: bool = vis.version == v0
	(w.chunks[Vector2i(0, 1)] as FakeChunk).content_rev += 1
	vis.marks(w, Vector2(17, 11), 0, 5)
	var rev_again: bool = vis.version == v0 + 1
	vis.marks(w, Vector2(17, 11), 0, 3)
	var len_again: bool = vis.version == v0 + 2 and vis.shown.size() == 3
	vis.marks(w, Vector2(17, 11), 0, 0)
	check(same and rev_again and len_again and vis.shown.is_empty(),
		"kept for the same spot (%s), again for a changed chunk (%s) or length (%s), none at 0" % [same, rev_again, len_again])
	TrainVis.enabled = false
	check(vis.marks(w, Vector2(17, 11), 0, 5).is_empty(), "--train-vis=off: none")
	TrainVis.enabled = true

	# The rails end: only the boxes that fit (both bogies on rails), none of them the last.
	var short := _world()
	short.add("straight-rail", Vector2(15, 11), 0)
	_lay(short, Vector2i(15, 12), 8, ["straight-rail", "straight-rail", "straight-rail", "straight-rail", "straight-rail"])
	var cut: Array = TrainVis.boxes(short, Vector2(17, 11), 0, 5)
	check(cut.size() == 1 and not bool(cut[0]["last"]), "12 tiles of rails: one box, white: %s" % [cut])
	check(TrainVis.boxes(short, Vector2(30, 11), 0, 5).is_empty(), "no rail at the stop: none")

	# Round a curve: the stocks follow it, turned as the rails turn, each 7 tiles on along them.
	var cw := _world()
	cw.add("straight-rail", Vector2(15, 11), 0)
	var after: Array = _lay(cw, Vector2i(15, 12), 8, ["straight-rail", "curved-rail-a"])
	var diag: Array = []
	for _i in 12:
		diag.append("half-diagonal-rail")
	_lay(cw, after[0], int(after[1]), diag)
	var curve: Array = TrainVis.boxes(cw, Vector2(17, 11), 0, 5)
	var gaps_ok := curve.size() == 5
	for i in range(1, curve.size()):
		var gap := (curve[i]["c"] as Vector2).distance_to(curve[i - 1]["c"])
		gaps_ok = gaps_ok and gap > 6.6 and gap < 7.01
	var last_axis: Vector2 = curve[curve.size() - 1]["a"] if not curve.is_empty() else Vector2.ZERO
	check(gaps_ok and (curve[0]["a"] as Vector2).y < -0.99 and last_axis.x < -0.3 and last_axis.y < -0.7,
		"round a curve: 5 boxes about 7 apart, the last one turned along the half-diagonal: %s" % [curve.map(func(e: Dictionary) -> Array: return [e["c"], e["a"]])])

	# A fork behind the stop: the straight way.
	var fw := _world()
	fw.add("straight-rail", Vector2(15, 11), 0)
	_lay(fw, Vector2i(15, 12), 8, straight)
	_lay(fw, Vector2i(15, 14), 8, ["curved-rail-a"])
	var fork: Array = TrainVis.boxes(fw, Vector2(17, 11), 0, 5)
	check(fork.size() == 5 and fork.all(func(e: Dictionary) -> bool: return is_equal_approx((e["c"] as Vector2).x, 15.0)),
		"at a fork the straight way: %s" % [fork.map(func(e: Dictionary) -> Vector2: return e["c"])])

	# Up a ramp onto elevated rails: the boxes rise with the rails.
	var rw := _world()
	rw.add("straight-rail", Vector2(15, 11), 0)
	rw.add("rail-ramp", Vector2(15, 20), 8)
	var elev: Array = []
	for _i in 10:
		elev.append("straight-rail")
	_lay(rw, Vector2i(15, 28), 8, elev, "elevated-")
	var ramp: Array = TrainVis.boxes(rw, Vector2(17, 11), 0, 5)
	var el_y: float = RailBlocks._elevated_y()
	check(ramp.size() == 5 and float(ramp[0]["y"]) > 0.0 and float(ramp[0]["y"]) < el_y and is_equal_approx(float(ramp[4]["y"]), el_y),
		"up a ramp: the first box on it, part way up, the last on the elevated rails (%f): %s" % [el_y, ramp.map(func(e: Dictionary) -> float: return e["y"])])

	# G2, P1: Factorio's config.ini lines for the two settings; Zenith's defaults are Factorio's.
	var got: Dictionary = FactorioSettings.values_from(char(10).join(["; version=13", "[interface]",
		"show-rail-block-visualization=false", "train-visualization-length=8"]))
	check(got == {"interface": {"rail_block_vis": false, "train_vis_length": 8}},
		"config.ini's show-rail-block-visualization and train-visualization-length: %s" % [got])
	var clamped: Dictionary = FactorioSettings.values_from(char(10).join(["[interface]", "train-visualization-length=40",
		"; show-rail-block-visualization=true"]))
	check(clamped == {"interface": {"train_vis_length": FactorioSettings.WAGONS_MAX}}, "a length past 12 is 12, a comment left out: %s" % [clamped])
	check(Settings.DEFAULTS["interface"]["rail_block_vis"] == true and Settings.DEFAULTS["interface"]["train_vis_length"] == 5,
		"defaults as Factorio's config.ini: show-rail-block-visualization=true, train-visualization-length=5")

	print("TRAIN VIS FAILS: ", fails)
	TestEnv.clean()
	quit(1 if fails > 0 else 0)
