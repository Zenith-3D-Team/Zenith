extends SceneTree
## Headless checks of what hovering and holding shows on the ground and the build preview's fluid check:
## 1. a beacon's effect area, hovered and held (pole_coverage.gd with type "beacon", --beacon-area);
## 2. a hovered logistic chest's network coverage, the same as its roboport's (--chest-coverage);
## 3. a held pipe, pipe to ground or storage tank that would join two fluids (fluid_mix.gd, --mix-preview);
## 4. where held rolling stock would couple to a train (stock_couple.gd, --stock-couple-mark);
## 5. none of it worked out again while the cursor stays on one tile.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/area_marks_test.gd

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const TestEnv := preload("res://tests/test_env.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const CursorOverlay := preload("res://scripts/player/cursor_overlay.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")

const BEACON := 1
const PORT := 2
const CHEST := 3
const PIPE := 4
const UNDER := 5
const TANK := 6
const RAIL := 7
const WAGON := 8

# Loaded in _run() after SceneTree adds autoloads (Bridge).
var WorldMirror: Script
var Hud: Script
var PlayerInput: Script
var FluidMix: Script
var StockCouple: Script
var PoleCoverage: Script
var RoboportLinks: Script

var passes := 0
var fails := 0
var holder: Node3D
var world: Node3D
var input: Node
var model: Object
var power: Node3D
var trains: Node3D
var next_unit := 100


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("area-marks-test")
	_run.call_deferred()


func _run() -> void:
	WorldMirror = load("res://scripts/world/world.gd")
	Hud = load("res://scripts/ui/hud.gd")
	PlayerInput = load("res://scripts/player/player_input.gd")
	FluidMix = load("res://scripts/player/fluid_mix.gd")
	StockCouple = load("res://scripts/player/stock_couple.gd")
	PoleCoverage = load("res://scripts/player/pole_coverage.gd")
	RoboportLinks = load("res://scripts/world/roboport_links.gd")
	await _scene()
	await _test_beacon()
	_test_chest()
	await _test_mix()
	await _test_stock()
	holder.queue_free()
	await process_frame
	await process_frame
	print("area_marks_test: %d passed, %d failed (%s)" % [passes, fails, "PASS" if fails == 0 else "FAIL"])
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


func _scene() -> void:
	FxSettings.load_settings()
	holder = Node3D.new()
	root.add_child(holder)
	var hud: CanvasLayer = Hud.new()
	holder.add_child(hud)
	await process_frame
	world = WorldMirror.new()
	world.pick_build_usec = 1 << 40
	holder.add_child(world)
	world.set_process(false)
	world.protos.add_tiles([[0, "grass-1", 80, 120, 60]])
	world.protos.add_entities([
		[BEACON, "beacon", "beacon", -1.5, -1.5, 1.5, 1.5, 100, 100, 200, 3, 3],
		[PORT, "roboport", "roboport", -2, -2, 2, 2, 100, 100, 100, 4, 4],
		[CHEST, "passive-provider-chest", "logistic-container", -0.5, -0.5, 0.5, 0.5, 100, 20, 20, 1, 1],
		[PIPE, "pipe", "pipe", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[UNDER, "pipe-to-ground", "pipe-to-ground", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[TANK, "storage-tank", "storage-tank", -1.5, -1.5, 1.5, 1.5, 120, 120, 120, 3, 3],
		[RAIL, "straight-rail", "straight-rail", -1, -1, 1, 1, 130, 120, 110, 2, 2],
		[WAGON, "cargo-wagon", "cargo-wagon", -1, -3, 1, 3, 130, 120, 110, 2, 6],
	])
	model = hud.ui.model
	model.handle({"t": "eprops", "l": [[BEACON, 0, 0, 3], [PORT, 0, 0, 0, {"lr": 25, "cr": 55}], [UNDER, 10, 0, 0],
		[TANK, 0, 0, 0, {"fj": [[-1, -1, 0, "b"], [1, 1, 4, "b"], [1, 1, 8, "b"], [-1, -1, 12, "b"]]}]]})
	hud.set_inventory([["beacon", 5], ["pipe", 50], ["pipe-to-ground", 10], ["storage-tank", 5], ["cargo-wagon", 5]])
	for cx in 3:
		world.chunks[Vector2i(cx, 0)] = ChunkView.new()
	input = PlayerInput.new()
	input.world = world
	input.hud = hud
	holder.add_child(input)
	input.set_process(false)
	input.set_process_unhandled_input(false)
	power = load("res://scripts/world/fluids_power.gd").new()
	power.world = world
	holder.add_child(power)
	input.pipeline_vis.fluids_power = power
	trains = load("res://scripts/world/movers.gd").new()
	trains.protos = world.protos
	holder.add_child(trains)
	input.movers = trains
	input.has_ground = true


## Adds an entity (tiles) and gives its record.
func _add(proto: int, at: Vector2, dir := 0, extra := {}) -> Object:
	next_unit += 1
	world._add([next_unit, proto, roundi(at.x * 256), roundi(at.y * 256), dir, extra])
	world.entities_changed.emit(Vector2i((at / 32.0).floor()))  # (as when the chunk is drawn again, which no frame does here)
	return world.entities[next_unit]


## The area covered by the marks tinted `c` that overlap nothing (union_rects' own test checks that).
func _tiles(marks: Array, c: Color) -> float:
	var sum := 0.0
	for m: Dictionary in marks:
		if str(m["k"]) == "cover" and m["c"] == c:
			for r: Rect2 in m["rects"]:
				sum += r.get_area()
	return sum


## What the overlay last drew on the ground, for telling two pictures apart.
func _ground_shape() -> PackedVector3Array:
	var mesh: Mesh = input._overlay._areas.mesh
	if not input._overlay._areas.visible or mesh == null or mesh.get_surface_count() == 0:
		return PackedVector3Array()
	return mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]


func _hover(rec: Object) -> PackedVector3Array:
	input.hovered = rec
	input._update_highlights()
	return _ground_shape()


func _hold(item: String, at: Vector2) -> void:
	input.hovered = null
	input.hold(item)
	input.ground = at
	for i in 600:  # (its model is read on a worker: until it shows, the marks are worked out every frame)
		input._update_highlights()
		if input._ghost.visible or input._ghost_model.visible:
			return
		await process_frame
		ModelLibrary.poll()
	check(false, "the held %s shows" % item)


func _bounds(points: PackedVector3Array) -> Rect2:
	if points.is_empty():
		return Rect2()
	var r := Rect2(points[0].x, points[0].z, 0, 0)
	for p in points:
		r = r.expand(Vector2(p.x, p.z))
	return r


func _test_beacon() -> void:
	var rec := _add(BEACON, Vector2(10.5, 10.5))
	check(input.beacon_cover.type == "beacon" and _bounds(_hover(rec)).is_equal_approx(Rect2(6, 6, 9, 9)),
		"a hovered beacon shows its 9x9 area: %s" % [_bounds(_ground_shape())])
	# Held 6 tiles east: its own 9x9 and the other's, 3 columns of 9 shared.
	var held: Array = input.beacon_cover.held_marks(BEACON, "normal", Vector2(16.5, 10.5), model.eprops)
	check(is_equal_approx(_tiles(held, CursorOverlay.BEACON), 2 * 81.0 - 27.0), "a held beacon shows its own area and its neighbours': %s" % [held])
	check(input.beacon_cover.held_marks(BEACON, "legendary", Vector2(16.5, 10.5), model.eprops) == held,
		"a beacon's area doesn't grow with quality")
	await _hold("beacon", Vector2(16.4, 10.4))
	check(_bounds(_ground_shape()).is_equal_approx(Rect2(6, 6, 15, 9)), "a beacon held draws both areas: %s" % [_bounds(_ground_shape())])
	var made: int = input.highlight_rebuilds
	input.ground = Vector2(16.7, 10.6)
	input._update_highlights()
	check(input.highlight_rebuilds == made, "nothing is worked out again while the cursor stays on one tile")
	input.hold("")
	PoleCoverage.beacon_area = false
	check(not input.beacon_cover.area_of(rec, model.eprops).has_area(), "--beacon-area=off: no area")
	PoleCoverage.beacon_area = true
	world._remove(rec.unit)


func _test_chest() -> void:
	var port := _add(PORT, Vector2(20, 16))
	var far := _add(PORT, Vector2(60, 16))
	var chest := _add(CHEST, Vector2(30.5, 16.5))
	check(_hover(chest).is_empty(), "a hovered chest shows nothing before the mod has answered")
	model.hover_info = {"u": chest.unit, "rn": [port.pos, far.pos]}
	var by_chest := _hover(chest)
	model.hover_info = {"u": port.unit, "rn": [far.pos]}
	var by_port := _hover(port)
	check(not by_chest.is_empty() and by_chest == by_port, "a hovered logistic chest shows what its roboport does (%d, %d points)"
		% [by_chest.size(), by_port.size()])
	model.hover_info = {"u": chest.unit, "rn": [port.pos, far.pos]}
	_hover(chest)
	var made: int = input.highlight_rebuilds
	input._update_highlights()
	check(input.highlight_rebuilds == made, "a steady hover over a chest works nothing out again")
	model.hover_info = {"u": chest.unit}
	check(_hover(chest).is_empty(), "a chest outside any network shows nothing")
	model.hover_info = {"u": chest.unit, "rn": [port.pos]}
	RoboportLinks.chest_coverage = false
	input._hl_cache_valid = false
	input._nat().call(&"highlight_hash_invalidate")
	check(_hover(chest).is_empty(), "--chest-coverage=off: nothing")
	RoboportLinks.chest_coverage = true
	model.hover_info = {}
	for r in [port, far, chest]:
		world._remove(r.unit)


## The refusal of `proto` held at `pos`, asked directly.
func _refusal(proto: int, pos: Vector2, dir := 0, mirrored := false) -> String:
	return input.fluid_mix.refusal(world, power.fluids, model.eprops, world.protos.entity(proto), pos, dir, mirrored, 10, [])


func _box(fluid: String) -> Array:
	return [{"box": 1, "fluid": fluid, "amount": 100, "capacity": 100, "temperature": 15}]


func _test_mix() -> void:
	var said: String = FluidMix.message()
	check(said != "" and not said.begins_with("Unknown key"), "the refusal has a text: '%s'" % said)
	var water := _add(PIPE, Vector2(10.5, 20.5))
	var oil := _add(PIPE, Vector2(12.5, 20.5))
	await _hold("pipe", Vector2(11.5, 20.5))
	check(input._build_refusal == "", "two pipes with unknown fluids: not refused")
	power.fluids = {water.unit: _box("water")}
	input._update_highlights()
	check(input._build_refusal == "", "one known fluid beside an unknown one: not refused")
	power.fluids = {water.unit: _box("water"), oil.unit: _box("crude-oil")}
	input._update_highlights()
	check(input._build_refusal == said, "a pipe held between water and oil is refused, with the text: '%s'" % input._build_refusal)
	var made: int = input.highlight_rebuilds
	var scanned: int = input.fluid_mix.scans
	input._update_highlights()
	check(input.highlight_rebuilds == made and input.fluid_mix.scans == scanned, "a still cursor neither scans nor draws again")
	power.fluids = {water.unit: _box("water"), oil.unit: _box("crude-oil")}
	input._update_highlights()
	check(input.highlight_rebuilds == made and input.fluid_mix.scans == scanned + 1, "the next fluid report with the same fluids draws nothing again")
	await _hold("pipe", Vector2(11.5, 21.5))
	check(input._build_refusal == "", "a pipe beside neither: not refused")
	await _hold("pipe", Vector2(9.5, 20.5))
	check(input._build_refusal == "", "a pipe beside one fluid only: not refused")
	power.fluids = {water.unit: _box("water"), oil.unit: _box("water")}
	check(_refusal(PIPE, Vector2(11.5, 20.5)) == "", "the same fluid on both sides: not refused")
	power.fluids = {water.unit: _box("water"), oil.unit: _box("crude-oil")}
	FluidMix.on = false
	check(_refusal(PIPE, Vector2(11.5, 20.5)) == "", "--mix-preview=off: not refused")
	FluidMix.on = true
	input.hold("")
	# A pipe to ground joins by its open end and its partner only.
	check(_refusal(UNDER, Vector2(11.5, 20.5), 4) == "", "a pipe to ground opening on the oil with no partner: not refused")
	var partner := _add(UNDER, Vector2(6.5, 20.5), 12)
	power.fluids = {water.unit: _box("water"), oil.unit: _box("crude-oil"), partner.unit: _box("water")}
	check(_refusal(UNDER, Vector2(11.5, 20.5), 4) == said, "one opening on the oil whose partner holds water: refused")
	check(_refusal(UNDER, Vector2(11.5, 20.5), 0) == "", "turned away from both: not refused")
	# A pipe to ground beside the held pipe joins it only with its open end.
	var by_open := _add(PIPE, Vector2(5.5, 19.5))
	var by_closed := _add(PIPE, Vector2(7.5, 19.5))
	power.fluids = {by_open.unit: _box("water"), by_closed.unit: _box("water"), partner.unit: _box("crude-oil")}
	check(_refusal(PIPE, Vector2(5.5, 20.5)) == said and _refusal(PIPE, Vector2(7.5, 20.5)) == "",
		"a pipe at a pipe to ground's open end joins it, one at its closed side doesn't")
	for r in [water, oil, partner, by_open, by_closed]:
		world._remove(r.unit)
	# A tank at (20.5, 20.5) facing north joins at its north-west and south-east corners.
	var nw := _add(PIPE, Vector2(19.5, 18.5))
	var se := _add(PIPE, Vector2(22.5, 21.5))
	var ne := _add(PIPE, Vector2(21.5, 18.5))
	power.fluids = {nw.unit: _box("water"), se.unit: _box("crude-oil"), ne.unit: _box("steam")}
	check(_refusal(TANK, Vector2(20.5, 20.5)) == said, "a tank whose corners meet water and oil: refused")
	check(_refusal(TANK, Vector2(20.5, 20.5), 4) == "", "turned, only one pipe is on a corner: not refused")
	check(_refusal(TANK, Vector2(20.5, 20.5), 0, true) == "", "flipped, the same: not refused")
	world._remove(se.unit)
	# A built tank flipped (`mi`) joins at its north-east corner, not its north-west one.
	var flipped := _add(TANK, Vector2(20.5, 20.5), 0, {"mi": 1})
	var corner := _add(PIPE, Vector2(22.5, 18.5))
	power.fluids = {nw.unit: _box("water"), flipped.unit: _box("water"), corner.unit: _box("crude-oil")}
	world._remove(ne.unit)
	check(_refusal(PIPE, Vector2(21.5, 18.5)) == said, "a pipe on a flipped tank's north-east connection joins it")
	world._remove(corner.unit)
	world._remove(nw.unit)
	corner = _add(PIPE, Vector2(18.5, 18.5))
	power.fluids = {flipped.unit: _box("water"), corner.unit: _box("crude-oil")}
	check(_refusal(PIPE, Vector2(19.5, 18.5)) == "", "one over its north-west corner doesn't")
	world._remove(corner.unit)
	world._remove(flipped.unit)
	nw = _add(PIPE, Vector2(19.5, 18.5))
	ne = _add(PIPE, Vector2(21.5, 18.5))
	var tank := _add(TANK, Vector2(20.5, 20.5))
	power.fluids = {nw.unit: _box("water"), tank.unit: _box("water"), ne.unit: _box("crude-oil")}
	check(_refusal(PIPE, Vector2(20.5, 18.5)) == said, "a pipe over a tank's side, between water and oil: refused")
	world._remove(nw.unit)
	check(_refusal(PIPE, Vector2(20.5, 18.5)) == "", "a pipe over a tank's side that has no connection doesn't join the tank")
	power.fluids = {tank.unit: _box("water"), ne.unit: _box("crude-oil")}
	world._remove(ne.unit)
	var west := _add(PIPE, Vector2(18.5, 18.5))
	power.fluids = {tank.unit: _box("water"), west.unit: _box("crude-oil")}
	check(_refusal(PIPE, Vector2(19.5, 18.5)) == said, "a pipe on a tank's connection joins the tank")
	for r in [tank, west]:
		world._remove(r.unit)
	power.fluids = {}


func _train(k: int, at: Vector2, orient := 0) -> void:
	trains.handle({"t": "mv", "k": k, "l": [[900, WAGON, roundi(at.x * 256), roundi(at.y * 256), orient]]})
	for i in 120:
		trains._process(1.0 / 60.0)


func _test_stock() -> void:
	var rails: Array = []
	for i in 14:
		rails.append(_add(RAIL, Vector2(41, 1 + i * 2)))
	_train(1, Vector2(41, 4))
	var gap: Array = input.stock_couple.marks(trains, Vector2(41, 11), 0)
	check(gap.size() == 1 and (gap[0]["a"] as Vector2).is_equal_approx(Vector2(41, 9)) and (gap[0]["b"] as Vector2).is_equal_approx(Vector2(41, 6)),
		"a wagon held one gap behind a train: from its joint to the train's: %s" % [gap])
	for d: Array in [[5.0, 1], [7.5, 1], [8.0, 0], [10.0, 0], [3.0, 0]]:
		check(input.stock_couple.marks(trains, Vector2(41, 4.0 + float(d[0])), 0).size() == int(d[1]), "%.1f tiles between the centres: %d mark(s)" % d)
	check(input.stock_couple.marks(trains, Vector2(43, 11), 0).is_empty(), "a train on the next track isn't coupled to")
	check(input.stock_couple.marks(trains, Vector2(41, 11), 4).is_empty(), "nor one along another axis")
	await _hold("cargo-wagon", Vector2(41, 11))
	check(input._build_refusal == "" and not input.stock_couple._pairs.is_empty(), "held over the rail the preview marks it")
	var made: int = input.highlight_rebuilds
	input._update_highlights()
	check(input.highlight_rebuilds == made, "a still cursor beside a parked train works nothing out again")
	_train(2, Vector2(41, 1))
	input.stock_couple._polled = -StockCouple.POLL_MSEC
	input._update_highlights()
	check(input.highlight_rebuilds == made + 1 and input.stock_couple._pairs.is_empty(), "the train drives off: the mark goes")
	_train(3, Vector2(41, 4))
	StockCouple.on = false
	check(input.stock_couple.marks(trains, Vector2(41, 11), 0).is_empty(), "--stock-couple-mark=off: none")
	StockCouple.on = true
	input.hold("")
	for r in rails:
		world._remove(r.unit)
