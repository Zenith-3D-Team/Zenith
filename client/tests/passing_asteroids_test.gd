extends SceneTree
## Asteroids drawn past a travelling platform (passing_asteroids.gd): where the three layers' rocks are,
## which are see-through, that going round is never seen, stopping, the switch, and what a frame costs.
const TestEnv := preload("res://tests/test_env.gd")
const Packs := preload("res://scripts/world/model_packs.gd")
const Library := preload("res://scripts/world/model_library.gd")
const Passing := preload("res://scripts/world/passing_asteroids.gd")
const ALPHA := "res://shaders/factorio_material_alpha.gdshader"
const DECK := Rect2i(-20, -30, 45, 70)  # tiles; x -20 to 25, y -30 to 40
var failures := 0


class FakeChunk extends RefCounted:
	var tile_ids := PackedInt32Array()
	var content_rev := 1


class FakeProtos extends RefCounted:
	var tile_is_water := PackedByteArray([2, 0])  # empty space, foundation


class FakeWorld extends Node:
	var protos := FakeProtos.new()
	var chunks := {}

	func lay(deck: Rect2i) -> void:
		for cy in range(-3, 4):
			for cx in range(-3, 4):
				var cv := FakeChunk.new()
				cv.tile_ids.resize(32 * 32)
				for y in 32:
					for x in 32:
						cv.tile_ids[y * 32 + x] = 1 if deck.has_point(Vector2i(cx * 32 + x, cy * 32 + y)) else 0
				if chunks.has(Vector2i(cx, cy)):
					cv.content_rev = chunks[Vector2i(cx, cy)].content_rev + 1
				chunks[Vector2i(cx, cy)] = cv


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, description: String) -> void:
	if not ok:
		failures += 1
		printerr("FAIL ", description)


func _rec(sp: float, more := {}) -> Dictionary:
	var rec := {"i": 3, "sp": sp, "from": "nauvis", "to": "vulcanus", "d": 300, "len": 15000, "pa": 0}
	rec.merge(more, true)
	return rec


## A menu backdrop's rocks stand where the game's did, whatever way the game's came (told(), through a file's JSON).
func _stand_again(world: FakeWorld) -> void:
	var game := Passing.new()
	game.world = world
	root.add_child(game)
	_run_for(game, _rec(200.0, {"d": 100}), 40.0)
	_run_for(game, _rec(200.0, {"d": 700}), 10.0)  # (on its way, what is about has changed: those there stay as they are)
	var menu := Passing.new()
	menu.world = world
	menu.at_once = true
	menu.stood = JSON.parse_string(JSON.stringify(game.told()))
	root.add_child(menu)
	menu.update(_rec(200.0, {"d": 700}), 0.0)
	var a := _rocks(game)
	for late: bool in [false, true]:
		if late:  # a model pack that is ready only now: they are built again
			Library.layout_generation += 1
			menu.update(_rec(200.0, {"d": 700}), 0.0)
		var b := _rocks(menu)
		var apart := 0.0
		for i in mini(a.size(), b.size()):
			apart = maxf(apart, (a[i][2] as Vector3).distance_to(b[i][2]) if a[i][0] == b[i][0] and a[i][1] == b[i][1] else 1000.0)
		_check(a.size() > 100 and a.size() == b.size() and apart < 0.05,
			"the backdrop's rocks stand as the game's (built again: %s): %d and %d, %.3f tiles apart" % [late, a.size(), b.size(), apart])
	menu.reset()
	menu.stood = {"at": 3, "spin": 0, "length": 400, "middle": [0, 0], "sides": [0, 0], "rocks": [[1], [2], [3]]}
	menu.update(_rec(200.0), 0.0)
	_check(menu.stood == null and menu.layers.size() == Passing.COUNTS.size() and is_equal_approx(menu.length, game.length), "a file's rocks that don't fit are left aside")
	game.queue_free()
	menu.queue_free()


## Every rock drawn: [layer, index, place, size (1: full)].
func _rocks(p: Passing) -> Array:
	var out := []
	for layer in p.layers:
		var seen := PackedInt32Array()
		seen.resize(layer.nodes.size())
		for i in layer.slot.size():
			var slot := layer.slot[i]
			if slot < 0:
				continue
			var b: PackedFloat32Array = layer.packed[slot + 1]  # (headless keeps no MultiMesh's buffer)
			var at := seen[slot] * 12
			seen[slot] += 1
			out.append([layer.which, i, Vector3(b[at + 3], b[at + 7], b[at + 11]),
				Vector3(b[at], b[at + 4], b[at + 8]).length() / layer.size[i]])
	return out


func _run_for(p: Passing, rec: Dictionary, seconds: float, dt := 0.1) -> void:
	for _k in ceili(seconds / dt):
		p.update(rec, dt)


func _places(p: Passing) -> void:
	var counts := [0, 0, 0]
	for r: Array in _rocks(p):
		var at: Vector3 = r[2]
		counts[r[0]] += 1
		match int(r[0]):
			Passing.FAR:
				_check(at.x <= DECK.position.x - 48.0 or at.x >= DECK.end.x + 48.0, "far lane rock at %s is where real asteroids come" % at)
			Passing.BELOW:
				_check(at.y <= -Passing.BELOW_NEAR and at.y >= -Passing.BELOW_FAR, "rock below at %s" % at)
			Passing.ABOVE:
				_check(at.y >= Passing.ABOVE_NEAR and at.y <= Passing.ABOVE_FAR, "rock above at %s" % at)
	_check(counts == Passing.COUNTS, "all layers filled: %s" % [counts])


func _materials(p: Passing, want: float) -> void:
	for layer in p.layers:
		for node in layer.nodes:
			_check(node.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "no shadow")
			if layer.which == Passing.FAR:
				_check(node.material_override == null, "far lanes keep the model's solid material")
				continue
			var m := node.material_override as ShaderMaterial
			_check(m != null and m.shader.resource_path == ALPHA, "see-through material")
			_check(m != null and is_equal_approx((m.get_shader_parameter("albedo") as Color).a, want), "opacity %s" % want)
			_check(m != null and m.get_shader_parameter("albedo_tex") is Texture2D and m.get_shader_parameter("normal_tex") is Texture2D,
				"see-through rocks keep the model's pictures")


## Steps the layer and checks every rock at any size moves on by the pace; one that jumps must be gone from sight.
func _moves(p: Passing, sp: float) -> void:
	var before := {}
	var rounds := 0
	for step in 1500:
		p.update(_rec(sp), 0.05)
		var now := {}
		for r: Array in _rocks(p):
			now[[r[0], r[1]]] = r
		for key: Array in now:
			if not before.has(key):
				continue
			var a: Array = before[key]
			var b: Array = now[key]
			var moved: float = (b[2] as Vector3).z - (a[2] as Vector3).z
			if absf(moved - p.speed * 0.05) > 0.02 or absf((b[2] as Vector3).x - (a[2] as Vector3).x) > 0.02:
				rounds += 1
				_check(float(a[3]) < 0.02 and float(b[3]) < 0.02, "rock %s jumps at size %.3f -> %.3f" % [key, a[3], b[3]])
		before = now
	_check(rounds > 20, "rocks go round (%d)" % rounds)


## Rocks far from the camera are drawn at a lighter level, near ones and with the switch off whole, all where they were.
func _levels(p: Passing) -> void:
	var cam := Camera3D.new()
	cam.fov = 35.0
	root.add_child(cam)
	cam.make_current()
	var rec := _rec(200.0)
	var made := func() -> bool: return p.layers.any(func(l: Passing.Layer) -> bool:
		return l.whole.any(func(m: Mesh) -> bool: return not Passing.ModelLods.levels(m).is_empty()))
	var sum := func() -> int:
		var n := 0
		for l in p.layers:
			for k in l.levels:
				n += k
		return n
	Passing.levels_on = true
	p.reset()
	_run_for(p, rec, 5.0)
	var until := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < until and not made.call():
		Passing.ModelLods.poll()
		await process_frame
	_check(made.call(), "the rocks' levels of detail are made")
	cam.look_at_from_position(Vector3(0, 900, 900), Vector3.ZERO)
	_run_for(p, rec, 0.5)
	_check(sum.call() > 0, "far rocks are drawn at a lighter level")
	for l in p.layers:
		for slot in l.nodes.size():
			var want: Mesh = l.whole[slot] if l.levels[slot] == 0 else Passing.ModelLods.levels(l.whole[slot])[l.levels[slot] - 1][0]
			_check(l.nodes[slot].multimesh.mesh == want, "each node draws its level")
			var mm: MultiMesh = l.nodes[slot].multimesh
			var had := [mm.instance_count, mm.visible_instance_count]
			Passing._swap_mesh(mm, l.whole[slot], l.packed[slot + 1])
			_check([mm.instance_count, mm.visible_instance_count] == had and mm.mesh == l.whole[slot], "a swapped mesh keeps its rocks")
			_check(mm.buffer == l.packed[slot + 1], "and they stay where they are")
			Passing._swap_mesh(mm, want, l.packed[slot + 1])
	cam.position = _rocks(p)[0][2] + Vector3(0.0, 0.0, 12.0)
	p._levels_wait = 0.0
	p.update(rec, 0.0)
	var l0: Passing.Layer = p.layers[_rocks(p)[0][0]]
	_check(l0.levels[l0.slot[0]] == 0, "a rock beside the camera is whole")
	var src := FileAccess.get_file_as_string("res://scripts/world/passing_asteroids.gd")
	_check(not src.contains("multimesh.mesh = "), "no mesh is swapped under a filled buffer (a wait for the card)")
	Passing.levels_on = false
	p.reset()
	cam.look_at_from_position(Vector3(0, 900, 900), Vector3.ZERO)
	_run_for(p, rec, 5.0)
	_check(not p.layers.is_empty() and sum.call() == 0, "--space-asteroid-levels=off: all whole")
	Passing.levels_on = true
	cam.free()
	p.reset()
	await process_frame


func _run() -> void:
	TestEnv.isolate("passing-asteroids")
	Packs.configure("", [], [])
	Packs.wait()
	var world := FakeWorld.new()
	world.lay(DECK)
	root.add_child(world)
	var p := Passing.new()
	p.world = world
	root.add_child(p)
	var until := Time.get_ticks_msec() + 30000
	p.update(_rec(200.0), 0.1)
	_check(p.layers.is_empty(), "nothing before the deck has come")
	_run_for(p, _rec(200.0), 1.0)
	while Time.get_ticks_msec() < until and (p.layers.is_empty() or p.layers.any(func(l: Passing.Layer) -> bool: return l.waiting)):
		p.update(_rec(200.0), 0.02)
		Library.poll()
		await process_frame
	_check(p.deck == Rect2(DECK), "the deck's bounds: %s" % p.deck)
	_run_for(p, _rec(200.0), 6.0)
	_check(p.shown == 1.0 and is_equal_approx(snappedf(p.speed, 0.01), 4.44), "at pace: %s" % p.speed)
	_places(p)
	_materials(p, Passing.OPACITY)
	Passing.opacity = 0.3
	p.update(_rec(200.0), 0.1)
	_materials(p, 0.3)
	Passing.opacity = Passing.OPACITY
	_moves(p, 400.0)
	_moves(p, -400.0)
	_check(p.speed < -6.0, "backwards")
	_places(p)
	_stand_again(world)
	# A deck that grows pushes the lanes out, never leaving a rock where real ones come.
	var wider := DECK.grow_individual(0, 0, 30, 0)
	world.lay(wider)
	for _k in 40:
		_run_for(p, _rec(200.0), 0.5)
		for r: Array in _rocks(p):
			var at: Vector3 = r[2]
			if r[0] == Passing.FAR and p.deck.end.x > 50.0:
				_check(at.x <= wider.position.x - 48.0 or at.x >= wider.end.x + 48.0, "grown deck: rock at %s" % at)
	_check(p.east > 54.0, "the lanes follow a wider deck")
	# A chunk sent again is another view, whose count may stand where the old one's did.
	var held := {}
	for c: Vector2i in world.chunks:
		held[c] = world.chunks[c].content_rev
	world.lay(DECK)
	for c: Vector2i in held:
		world.chunks[c].content_rev = held[c]
	_run_for(p, _rec(200.0), 1.0)
	_check(p.deck == Rect2(DECK), "a chunk sent again is looked at again: %s" % p.deck)
	world.lay(wider)
	_run_for(p, _rec(200.0), 1.0)
	# Other model packs in flight: made anew, with their models.
	var old: Array = p.layers.duplicate()
	Library.layout_generation += 1
	p.update(_rec(200.0), 0.02)
	_check(p.layers.size() == 3 and not p.layers.has(old[0]), "other model packs: the rocks are made anew")
	old.clear()
	# Below: after the looks' screen passes (up to -101), or those would draw over them; above: under labels (10).
	for layer in p.layers:
		for mmi in layer.nodes:
			if layer.which != Passing.FAR:
				var first_drawn: int = mmi.material_override.next_pass.render_priority
				var then: int = mmi.material_override.render_priority
				_check(first_drawn < then and first_drawn > -101 and then < 10, "draw order %d, %d" % [first_drawn, then])
				_check((then < -50) == (layer.which == Passing.BELOW), "below first, above last: %d" % then)
	# The same platform, the same rocks after a trip elsewhere.
	p.reset()
	_run_for(p, _rec(200.0), 1.3)
	var first := _rocks(p)
	p.reset()
	_run_for(p, _rec(200.0), 1.3)
	_check(not first.is_empty() and first == _rocks(p), "the same platform looks the same again")
	# What a frame costs.
	_run_for(p, _rec(200.0), 4.0)
	var t0 := Time.get_ticks_usec()
	for _k in 1000:
		p.update(_rec(200.0), 0.016)
	print("a frame costs %.3f ms (%d nodes)" % [(Time.get_ticks_usec() - t0) / 1e6, p.get_child_count()])
	var worst := _rec(200.0, {"from": "solar-system-edge", "to": "shattered-planet", "d": 600})
	p.reset()
	_run_for(p, worst, 1.5)
	until = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < until and p.layers.any(func(l: Passing.Layer) -> bool: return l.waiting):
		p.update(worst, 0.001)
		Library.poll()
		await process_frame
	t0 = Time.get_ticks_usec()
	for _k in 1000:
		p.update(worst, 0.016)
	print("every kind and size: %.3f ms (%d nodes)" % [(Time.get_ticks_usec() - t0) / 1e6, p.get_child_count()])
	# Stopping, paused, no destination, a planet: gone in about two seconds.
	for halt: Dictionary in [_rec(0.0), _rec(200.0, {"pa": 1}), _rec(200.0, {"to": null}), {}]:
		p.reset()
		_run_for(p, _rec(200.0), 5.0)
		_check(not p.layers.is_empty(), "there while travelling")
		_run_for(p, halt, 1.0)
		_check(not p.layers.is_empty() and p.shown < 0.6, "going")
		_run_for(p, halt, 1.2)
		await process_frame
		_check(p.layers.is_empty() and p.get_child_count() == 0, "gone when it stops: %s" % halt)
	# As measured in Factorio (tiles a second, a chunk at rest).
	for pair: Array in [[10.0, 0.457], [60.0, 2.09], [100.0, 2.961], [200.0, 4.418], [300.0, 5.395]]:
		_check(absf(Passing.pace_of(pair[0]) - pair[1]) < 0.04, "the pace at %s km/s" % pair[0])
	# Promethium only past the solar system's edge.
	_check(Passing.mix_for("aquilo", "solar-system-edge", 1.0)[0][3] == 0.0, "no promethium up to the edge")
	_check(Passing.mix_for("solar-system-edge", "shattered-planet", 0.5)[0][3] > 0.2, "promethium past it")
	_check(is_equal_approx(Passing.mix_for("somewhere", "else", 0.4)[0][0], 1.0 / 3.0), "an even mix at unknown places")
	await _levels(p)
	Passing.enabled = false
	p.reset()
	_run_for(p, _rec(200.0), 6.0)
	_check(p.layers.is_empty() and p.get_child_count() == 0, "switched off: nothing is made")
	Passing.enabled = true
	p.free()
	world.free()
	print("PASSED" if failures == 0 else "%d FAILED" % failures)
	quit(1 if failures else 0)
