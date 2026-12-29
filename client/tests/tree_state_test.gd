extends SceneTree
## Trees as the game has them, past the near view, and fire on them: the far merge (LodMesherNative.merge) gives a tree
## its own colour, makes a greyed one grey (with the leaves' real colours, which are far from white), a smaller crown as
## it loses its leaves and none when it is bare, a dark trunk when it is charred, and keeps the pollution's guess
## off it; a kept copy's folder tells the looks apart; a tree's fire has flames, then smoke, whether the game takes the
## fire away with its flames or not, chars the tree nearest to it and takes its leaves, any number of fires at once; the fires'
## trees are looked for in one call a look, and a burning chunk is drawn again every two seconds at most.
##   godot --headless --path client -s res://tests/tree_state_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const NatureLooks := preload("res://scripts/world/nature_looks.gd")
const TreeFire := preload("res://scripts/fx/tree_fire.gd")
const TreeBurns := preload("res://scripts/world/tree_burns.gd")
const ChunkDiskCache := preload("res://scripts/world/chunk_disk_cache.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")

## tree-09-red's leaves: the mean of its model's own colours (linear), and its first two tints (nature_looks.json).
const RED_LEAF := Vector3(0.1143, 0.0197, 0.0088)

var fails := 0


class TreeRec:
	var key: Variant
	var fixed := Vector2i.ZERO
	var pos := Vector2.ZERO
	var extra := {}


class FakeChunk:
	var entities := {}


class FakeWorld:
	extends Node
	var entities := {}
	var chunks := {}
	var store: Object = ClassDB.instantiate(&"WorldStoreNative")  # world.gd's own way of finding them
	var searches := 0
	var drawn := []  # [chunk, records] each time one is drawn again
	var clock := 0.0
	var drawn_at := {}  # chunk -> [clock, ...]

	func trees_near(places: PackedInt32Array, reach: float) -> Array:
		searches += 1
		var out: Array = []
		var found: PackedInt32Array = store.call("nearest_things", places, PackedInt32Array([1]), roundi(reach * 256.0))
		for i in places.size() / 2:
			out.append(entities.get("1:%d:%d" % [found[i * 3 + 1], found[i * 3 + 2]]) if found[i * 3] != 0 else null)
		return out

	func trees_changed(c: Vector2i, recs: Array) -> void:
		drawn.append([c, recs])
		if not drawn_at.has(c):
			drawn_at[c] = []
		(drawn_at[c] as Array).append(clock)

	func plant(at: Vector2, tv: int) -> TreeRec:
		var r := TreeRec.new()
		r.fixed = Vector2i(at * 256.0)
		r.pos = at
		r.key = "1:%d:%d" % [r.fixed.x, r.fixed.y]
		r.extra = {"tv": tv}
		entities[r.key] = r
		store.call("upsert_entity", entities.size(), 1, r.fixed.x, r.fixed.y, 0)
		var c := Vector2i(floori(at.x / 32.0), floori(at.y / 32.0))
		if not chunks.has(c):
			chunks[c] = FakeChunk.new()
		(chunks[c] as FakeChunk).entities[r.key] = r
		return r


class FakeFx:
	extends Node
	var world: Node = null
	var data := {}  # (no pictures: puffs are counted by the rate, not drawn)

	func _trail_scale(_at: Vector3) -> float:
		return 1.0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestWatchdog.watch(self)
	NativeLibrary.ensure()
	_far()
	_copies()
	_fire()
	_burns()
	_forest()
	_shaders()
	print("tree_state_test: %s" % ("PASS" if fails == 0 else "FAILS %d" % fails))
	quit(1 if fails > 0 else 0)


## One tree merged with `tv`: [trunk colour, crown vertices, crown colour, crown uv, crown's box].
func _merged(nat: Object, tv: int, leaf_colour := Color(1, 1, 1), tints := PackedVector3Array([Vector3(0.25, 0.25, 0.25), Vector3(1, 0, 0), Vector3(0, 1, 0)])) -> Array:
	var at := NatureLooks.stamp(Transform3D(Basis.IDENTITY, Vector3(100.5, 0.0, 20.5)), tv)
	var crown := PackedVector3Array([Vector3(-1, 2, -1), Vector3(1, 4, -1), Vector3(0, 3, 1)])
	var wood := PackedColorArray([Color(0.5, 0.4, 0.3), Color(0.5, 0.4, 0.3), Color(0.5, 0.4, 0.3)])
	var leaf := PackedColorArray([leaf_colour, leaf_colour, leaf_colour])
	var i := PackedInt32Array([0, 1, 2])
	var r: Dictionary = nat.call("merge", [[crown, wood, i, crown, leaf, i, tints, 1, [at], null]])
	var made: PackedVector3Array = r["cv"]
	if made.is_empty():
		return [(r["nc"] as PackedColorArray)[0], 0, Color(), Vector2(), AABB()]
	var box := AABB(made[0], Vector3.ZERO)
	for v in made:
		box = box.expand(v)
	return [(r["nc"] as PackedColorArray)[0], made.size(), (r["cc"] as PackedColorArray)[0], (r["cu"] as PackedVector2Array)[0], box]


func _far() -> void:
	if not ClassDB.class_exists("LodMesherNative"):
		check(false, "no native library")
		return
	var nat: Object = ClassDB.instantiate("LodMesherNative")
	var plain := _merged(nat, -1)
	check(plain[1] == 3 and (plain[3] as Vector2).is_equal_approx(Vector2(100.5, 20.5)), "an unknown tree as before")
	var red := _merged(nat, 1 << 5)
	check((red[2] as Color).is_equal_approx(Color(1, 0, 0)), "its own colour (%s)" % red[2])
	check((red[3] as Vector2).x > 3.0e6, "and out of the pollution's square")
	# A real kind: far colours are square roots of linear light.
	var entry := NatureLooks.tree("tree-09-red")
	var first: Array = (entry["tints"] as Array)[1]
	var tints := PackedVector3Array([Vector3.ONE, Vector3(float(first[0]), float(first[1]), float(first[2]))])
	var leaf := Color(sqrt(RED_LEAF.x), sqrt(RED_LEAF.y), sqrt(RED_LEAF.z))
	var healthy: Color = _merged(nat, 1 << 5, leaf, tints)[2]
	check(healthy.r > 2.0 * healthy.g, "a red tree is red (%s)" % healthy)
	var grey: Color = _merged(nat, 1 << 5 | 15 << 17, leaf, tints)[2]
	check(absf(grey.r - grey.g) < 1e-3 and absf(grey.g - grey.b) < 1e-3, "greyed all the way it is grey (%s)" % grey)
	var lum := RED_LEAF.x * float(first[0]) * 0.3 + RED_LEAF.y * float(first[1]) * 0.59 + RED_LEAF.z * float(first[2]) * 0.11
	check(absf(grey.r * grey.r - lum) < 1e-3, "as bright as it was (%.4f, %.4f)" % [grey.r * grey.r, lum])
	var half: Color = _merged(nat, 1 << 5 | 5 << 17, leaf, tints)[2]
	check(half.r < healthy.r and half.r > grey.r and half.g > healthy.g, "a third of the way in between")
	var whole: AABB = red[4]
	var thin: AABB = _merged(nat, 5 << 13)[4]
	var thinner: AABB = _merged(nat, 10 << 13)[4]
	check(absf(thin.size.x / whole.size.x - sqrt(0.58)) < 1e-3 and absf(thinner.size.x / whole.size.x - sqrt(0.22)) < 1e-3
			and thinner.get_center().is_equal_approx(whole.get_center()), "its crown as much smaller as it has fewer leaves, in its place")
	check(_merged(nat, 15 << 13)[1] == 0, "bare: no crown")
	check(absf((red[0] as Color).r - 0.5) < 1e-4, "the trunk as it was")
	check(absf((_merged(nat, 1 << 21)[0] as Color).r - 0.5 * 0.4626) < 1e-3, "a charred trunk is dark")


func _copies() -> void:
	var protos := ProtoDB.new()
	protos.add_entities([[1, "tree-01", "tree", -0.5, -0.5, 0.5, 0.5, 200, 100, 50, 1, 1]])
	var plain := ChunkDiskCache.compute_proto_hash(protos)
	check(plain != 0 and plain == ChunkDiskCache.compute_proto_hash(protos, false), "copies without looks where they were")
	check(ChunkDiskCache.compute_proto_hash(protos, true) != plain, "copies with looks apart from them")


func _fire() -> void:
	check(TreeFire.flames(1.0) == 0.5 and TreeFire.flames(3.0) == 1.0 and TreeFire.flames(5.8) < 0.6 and TreeFire.flames(7.0) == 0.0, "flames for five seconds, then out")
	check(TreeFire.flames(2.5, 2.0) < 1.0 and TreeFire.flames(4.0, 2.0) == 0.0, "flames go when the fire is taken away")
	_smoke(TreeBurns.native())
	_drift()
	check(TreeFire.light(0.0) == 0.0 and TreeFire.light(1.0) == 1.0, "light only in the dark")
	var text := FileAccess.get_file_as_string("res://data/weapon_fx.json")
	var data: Dictionary = JSON.parse_string(text)
	check(data["ts"].has(TreeFire.SMOKE) and data["fi"].has(TreeFire.FIRE), "both are in the effects' data")


func _smoke(nat: RefCounted) -> void:
	check(nat != null, "the library has TreeSmokeNative")
	if nat == null:
		return
	check(nat.rate(4.0, -1.0) == 0.0 and nat.rate(8.0, -1.0) == TreeFire.PUFFS and nat.rate(60.0, -1.0) == TreeFire.PUFFS,
		"smoke once the flames go, for as long as the fire is there")
	check(nat.rate(20.0, 5.0) == TreeFire.PUFFS and nat.rate(34.0, 5.0) > 0.0 and nat.rate(38.0, 5.0) == 0.0,
		"a fire taken away with its flames still leaves the smoke of a burnt patch, 30 s")
	check(nat.rate(6.0, 2.0) == TreeFire.PUFFS, "one put out early the same, from then on")
	check(nat.rate(24.0, 25.0) == TreeFire.PUFFS and nat.rate(28.0, 25.0) == 0.0, "one that stayed on smokes until it goes")
	nat.clear()
	for fires: int in [300, 600]:
		while nat.count() < fires:
			nat.add(0.0)
		var puffs := 0
		for k in 600:
			puffs += (nat.step(20.0 + k / 60.0, 1.0 / 60.0) as PackedInt32Array).size()
		check(puffs > 2700 and puffs < 3300, "%d fires, 10 s: about 3,000 puffs, no more than fit in the air (%d)" % [fires, puffs])
	for k in 600:
		nat.set_fire(k, 0.0, 5.0)
	nat.step(40.0, 0.01)
	check((nat.take_over() as PackedInt32Array).size() == 600 and nat.count() == 0, "fires that are over are given back")
	nat.clear()


## The smoke goes with Factorio's wind and is as dark as the scene, from the same places as the machines' smoke.
func _drift() -> void:
	var store := TreeFire.SmokeStore.new()
	TreeFire.blow(store, 0.1)
	check(TreeFire.drift(store) == TreeFire.WIND, "a bridge that doesn't say the wind: as before")
	if not TreeFire.SmokeStore.enabled:
		return
	store.wind = Vector2(0.0, -1.0)
	store.wind_speed = 1.2
	TreeFire.blow(store, 0.1)
	check(TreeFire.drift(store).is_equal_approx(Vector3(0.0, 0.0, -1.2)), "Factorio's wind, its way and its speed (%s)" % TreeFire.drift(store))
	store.wind = Vector2(1.0, 0.0)
	TreeFire.blow(store, 0.1)
	check(TreeFire.drift(store).z < -1.0 and TreeFire.drift(store).x > 0.0, "it turns slowly")
	check(TreeFire.shade(1.0).is_equal_approx(Color(1.0, 1.0, 1.0, TreeFire.OPACITY)), "its night and lamps are the shader's, not fixed when it rises")
	TreeFire.blow(null, 0.1)


func _burns() -> void:
	var world := FakeWorld.new()
	var fx := FakeFx.new()
	fx.world = world
	TreeBurns.reset()
	TreeBurns.looks = true
	# 600 trees, a tile apart (a dense wood), a fire a little beside each second one: all of them char, none of the others.
	var burning: Array = []
	var others: Array = []
	for i in 600:
		var r := world.plant(Vector2(0.5 + i % 60, 0.5 + floori(i / 60.0)), 3 | 2 << 5)
		if i % 2 == 0:
			burning.append(r)
		else:
			others.append(r)
	var fires: Array = []
	for r: TreeRec in burning:
		fires.append(TreeBurns.lit(r.fixed + Vector2i(60, 0), false))
	for k in 4:
		TreeBurns.step(fx, 0.25)
	var charred := func(r: TreeRec) -> bool: return (int(r.extra["tv"]) >> 21) & 1 == 1
	check(burning.all(charred), "every burning tree is charred within a second, however many burn")
	check(not others.any(charred), "and not the one next to it")
	for k in 24:
		TreeBurns.step(fx, 0.25)
	check(burning.all(func(r: TreeRec) -> bool: return (int(r.extra["tv"]) >> 13) & 15 == 15 and int(r.extra["tv"]) & 8191 == (3 | 2 << 5)),
		"bare when the flames are over, still its own picture and colour")
	check(world.drawn.size() <= 2 * 4, "its two chunks drawn again four times each at most (%d)" % world.drawn.size())
	check(world.searches == 1, "every tree found at the first look, in one search (%d)" % world.searches)
	# A turret firing in a preview (preview_turret.gd): its effects have no world, and the game's fires go on as they were.
	var preview := FakeFx.new()
	var was := TreeBurns.now
	var pace := TreeBurns._look
	for k in 10:
		TreeBurns.step(preview, 0.25)
	check(TreeBurns.now == was and TreeBurns._look == pace, "a preview's effects don't drive the fires: %f, %f" % [TreeBurns.now, was])
	preview.free()
	# Its chunk comes again from a kept copy: dressed as it was, the copy's own record untouched.
	var sent := {"tv": 3 | 2 << 5}
	var again := TreeBurns.dressed(sent, TreeBurns.trees[(burning[0] as TreeRec).fixed])
	check((int(again["tv"]) >> 13) & 15 == 15 and int(sent["tv"]) == (3 | 2 << 5), "a record that comes again is dressed, not changed")
	# The game takes a fire away, the list leaves one out for a moment.
	TreeBurns.gone(fires[0])
	check(TreeBurns.lit((fires[0] as TreeBurns.Burn).at, true) == fires[0] and (fires[0] as TreeBurns.Burn).left < 0.0, "back on the list it is the same fire")
	TreeBurns.gone(fires[0])
	TreeBurns.step(fx, 3.0)
	var fresh := TreeBurns.lit((fires[0] as TreeBurns.Burn).at, false)
	check(fresh != fires[0] and TreeBurns.age(fresh) == 0.0, "lit again later it is a new one, with flames")
	# The game's word after the fire: its leaves are what the game says, only the charring stays.
	var place: Vector2i = (burning[1] as TreeRec).fixed
	TreeBurns.settle(place)
	check(not (TreeBurns.trees[place] as TreeBurns.Burn).settled, "a word from before the fire doesn't end it")
	TreeBurns.gone(TreeBurns.trees[place])
	TreeBurns.settle(place)
	var told := TreeBurns.look(3 | 2 << 5 | 5 << 13, TreeBurns.trees[place])
	check((told >> 13) & 15 == 5 and (told >> 21) & 1 == 1, "a tree that lived keeps the leaves the game leaves it")
	for b0: TreeBurns.Burn in fires:
		TreeBurns.gone(b0)
	TreeBurns.gone(fresh)
	for k in 5:
		TreeBurns.step(fx, 10.0)
	check(TreeBurns.fires.is_empty() and TreeBurns._slots.is_empty() and TreeBurns._young.is_empty(),
		"nothing goes on once they are over (%d, %d, %d)" % [TreeBurns.fires.size(), TreeBurns._slots.size(), TreeBurns._young.size()])
	# One put out after a second takes a second's leaves; one without a tree is looked for three times; an add-on's gets no smoke.
	TreeBurns.reset()
	var short := world.plant(Vector2(220.5, 0.5), 0)
	var brief := TreeBurns.lit(short.fixed, false)
	TreeBurns.step(fx, 0.6)
	TreeBurns.step(fx, 0.6)
	TreeBurns.gone(brief)
	for k in 20:
		TreeBurns.step(fx, 0.6)
	check((int(short.extra["tv"]) >> 13) & 15 == 0 and (int(short.extra["tv"]) >> 21) & 1 == 1, "put out early the tree is charred and keeps its leaves")
	var alone := TreeBurns.lit(Vector2i(300 * 256, 0), false, false)
	for k in 5:
		TreeBurns.step(fx, 0.6)
	check(alone.tries == TreeBurns.TRIES and TreeBurns._young.is_empty() and alone.slot < 0, "no tree there: looked for three times; no smoke for an add-on's fire")
	TreeBurns.looks = false
	TreeBurns.lit(Vector2i(301 * 256, 0), false)
	check(TreeBurns._young.is_empty(), "a bridge that doesn't say how trees look: none looked for")
	TreeBurns.looks = true
	# One come upon that had burnt before: the game's own stage says bare.
	TreeBurns.reset()
	var old := world.plant(Vector2(200.5, 0.5), 15 << 13)
	var b := TreeBurns.lit(old.fixed, true)
	TreeBurns.step(fx, 0.6)
	check(TreeBurns.flames(b) == 0.0 and TreeBurns.age(b) > TreeFire.FLAMES + TreeFire.SMOKE_IN, "smoke and no fresh flames over a tree burnt before we came")
	var sick := world.plant(Vector2(210.5, 0.5), 15 << 13)
	var c := TreeBurns.lit(sick.fixed, false)
	TreeBurns.step(fx, 1.0)
	check(TreeBurns.flames(c) > 0.4, "a bare tree that catches fire before our eyes has flames")
	TreeBurns.reset()
	TreeBurns.looks = false
	world.free()
	fx.free()


## A front going through nine chunks of 600 trees, two trees catching fire a frame: how often is a tree looked for, a chunk drawn?
func _forest() -> void:
	var world := FakeWorld.new()
	var fx := FakeFx.new()
	fx.world = world
	TreeBurns.reset()
	TreeBurns.looks = true
	var wood: Array = []
	for i in 9 * 600:
		var c := Vector2i(i / 600 % 3, i / 1800)
		wood.append(world.plant(Vector2(c * 32) + Vector2(0.5 + i % 600 % 30, 0.5 + floori(i % 600 / 30.0)), 3))
	seed(5)
	wood.shuffle()
	var lit := 0
	var frames := 20 * 60
	for k in frames:
		for j in 2:
			var r: TreeRec = wood[lit]
			TreeBurns.lit(r.fixed + Vector2i(40, -30), false)
			lit += 1
		world.clock += 1.0 / 60.0
		TreeBurns.step(fx, 1.0 / 60.0)
	check(world.searches <= 20 * 2 + 1, "one search a look, twice a second, whatever burns: %d in 20 s" % world.searches)
	var closest := INF
	for times: Array in world.drawn_at.values():
		for i in range(1, times.size()):
			closest = minf(closest, times[i] - times[i - 1])
	check(world.drawn_at.size() == 9 and closest >= TreeBurns.REBUILD_EVERY - 0.02, "each chunk drawn again every two seconds at most: %.2f s" % closest)
	check(world.drawn.size() <= 9 * 11, "%d chunks drawn again in 20 s" % world.drawn.size())
	for k in 60 * 12:
		world.clock += 1.0 / 60.0
		TreeBurns.step(fx, 1.0 / 60.0)
	var told := {}
	for one: Array in world.drawn:
		for r: TreeRec in one[1]:
			told[r.key] = true
	check(TreeBurns._changed.is_empty() and told.size() == lit and wood.slice(0, lit).all(func(r: TreeRec) -> bool: return int(r.extra["tv"]) >> 13 == 15 | 1 << 8),
		"and all %d are drawn bare and charred in the end (%d)" % [lit, told.size()])
	TreeBurns.reset()
	TreeBurns.looks = false
	world.free()
	fx.free()


func _shaders() -> void:
	for path: String in ["res://shaders/factorio_material_leaf.gdshader", "res://shaders/factorio_material.gdshader",
			"res://shaders/shadow_stand_in_leaf.gdshader", "res://shaders/factorio_material_mover.gdshader"]:
		# (One input more: a shader with none but the shared ones lists none, as a broken one does.)
		var probe := Shader.new()
		probe.code = (load(path) as Shader).code + "\nuniform float compiled_probe = 1.0;\n"
		check(probe.get_shader_uniform_list().any(func(u: Dictionary) -> bool: return u["name"] == "compiled_probe"), "%s compiled" % path)
