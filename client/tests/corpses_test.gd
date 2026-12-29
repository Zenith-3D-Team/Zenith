extends SceneTree
## Enemies' corpses and stumps (creatures.gd): the first dead of a kind lies there though its corpse model is only loaded
## then, what the bridge tells of (`crp`, handle_remains) lies once and goes when it is gone, puddles dry up as Factorio's do.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/corpses_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const Creatures := preload("res://scripts/world/creatures.gd")
const CorpsePictures := preload("res://scripts/world/corpse_pictures.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const CorpseStumps := preload("res://scripts/world/corpse_stumps.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const ToldRemains := preload("res://scripts/world/told_remains.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const WAIT_MSEC := 40000

const PROTOS := {
	1: ["small-biter", "unit"], 2: ["small-biter-corpse", "corpse"], 3: ["tree-01", "tree"], 4: ["tree-01-stump", "corpse"],
	5: ["medium-spitter", "unit"], 6: ["medium-spitter-corpse", "corpse"], 7: ["no-such-beast", "unit"], 8: ["no-such-beast-corpse", "corpse"],
	9: ["biter-spawner", "unit-spawner"], 10: ["biter-spawner-corpse", "corpse"],
	11: ["small-worm-turret", "turret"], 12: ["small-worm-turret-corpse", "corpse"], 13: ["medium-worm-turret", "turret"], 14: ["medium-worm-turret-corpse", "corpse"],
	15: ["big-worm-turret", "turret"], 16: ["big-worm-turret-corpse", "corpse"], 17: ["behemoth-worm-turret", "turret"], 18: ["behemoth-worm-turret-corpse", "corpse"],
	19: ["gleba-spawner", "unit-spawner"], 20: ["gleba-spawner-corpse", "corpse"], 21: ["gleba-spawner-small", "unit-spawner"], 22: ["gleba-spawner-corpse-small", "corpse"],
}


class Proto:
	var name := ""
	var type := ""


class StubProtos:
	func entity(id: int) -> Variant:
		if not PROTOS.has(id):
			return null
		var p := Proto.new()
		p.name = PROTOS[id][0]
		p.type = PROTOS[id][1]
		return p


## world.gd as told_remains.gd asks it: the chunks there are.
class StubWorld:
	var chunks := {}


## Counts what is laid, and draws nothing.
class StubHost:
	class Laid:
		var model := "stump"
		var name := ""
		var life := ToldRemains.FOR_GOOD
		var born := 0.0
		var xform := Transform3D.IDENTITY

	var asked := 0
	var lying := 0

	func _remains_of(_proto: String, _of: String, _type: String, at: Vector3, _dir: int) -> Laid:
		asked += 1
		var c := Laid.new()
		c.model = CorpseStumps.PREFIX + "tree-01-stump"
		c.xform.origin = at
		return c

	func _lay(_c: Laid) -> void:
		lying += 1

	func _drop_corpse(_c: Laid) -> void:
		lying -= 1


var _failures := 0
var _protos := StubProtos.new()


func check(ok: bool, what: String) -> void:
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func _initialize() -> void:
	TestWatchdog.watch(self)
	_run.call_deferred()


## Instances the corpse squares draw, by model (one name part), or all.
func _drawn(c: Node3D, part := "") -> int:
	var n := 0
	for cell in c._cells.values():
		for model: String in cell.layers:
			if part == "" or model.contains(part):
				n += maxi((cell.layers[model] as MultiMeshInstance3D).multimesh.visible_instance_count, 0)
	return n


func _until(done: Callable) -> bool:
	var end := Time.get_ticks_msec() + WAIT_MSEC
	while not done.call():
		if Time.get_ticks_msec() > end:
			return false
		ModelLibrary.poll()
		await process_frame
	return true


func _crp(rows: Array) -> Dictionary:
	var l: Array = []
	for r: Array in rows:
		l.append_array([r[0], r[1], roundi(r[2] * 256.0), roundi(r[3] * 256.0), r[4], 0])
	return {"t": "crp", "cx": 0, "cy": 0, "l": l}


## Frames of told_remains.gd alone till all that was told is laid; how many it took.
func _lay_all(c: Node3D) -> int:
	var frames := 0
	while frames < 200 and c._told.settling():
		FrameBudget.test_next_frame()
		c._told.tick(1.0, c.target.position if c.target != null else Vector3.ZERO)
		frames += 1
	return frames


## The worms: killed in sight they fall over and lie there, those dead from before (`crp`) lie there too, each tier.
func _worms() -> void:
	var tiers := ["small", "medium", "big", "behemoth"]
	for told in [false, true]:
		var c: Node3D = Creatures.new()
		root.add_child(c)
		await process_frame
		var rows: Array = []
		for i in 4:
			var at := Vector3(4.0 + i * 7.0, 0.0, 6.0)
			if told:
				rows.append([12 + i * 2, 11 + i * 2, at.x, at.z, 0])
			else:
				c.died_at(tiers[i] + "-worm-turret", at)
		if told:
			c.handle_remains(_crp(rows), _protos)
			_lay_all(c)
		var shown: bool = await _until(func() -> bool:
			return tiers.all(func(t: String) -> bool: return _drawn(c, t + "-worm-turret-corpse") == 1))
		check(shown, "worms %s lie there: %s" % ["told of" if told else "killed in sight",
			tiers.map(func(t: String) -> int: return _drawn(c, t + "-worm-turret-corpse"))])
		c.queue_free()
		await process_frame
	# Every tier lies flat (all are the big one's model at their size), as in Factorio.
	for t: String in tiers:
		var size: Vector3 = ModelLibrary.mesh_for(t + "-worm-turret-corpse").get_aabb().size
		check(size.y < 0.65 * maxf(size.x, size.z), "the dead %s worm lies flat: %s" % [t, size])


## Gleba's dead spawners: Factorio's corpse picture (here one made up, in a folder like an install's) flat on the ground at
## Factorio's size, not the model's outline in strips; gone when the bridge no longer tells of them.
func _spawners() -> void:
	var dir := OS.get_cache_dir().path_join("zenith-corpses-test-%d" % OS.get_process_id())
	var file := dir.path_join("space-age/graphics/entity/gleba-spawner/gleba-spawner-corpse.png")
	DirAccess.make_dir_recursive_absolute(file.get_base_dir())
	var sheet := Image.create(448, 448, false, Image.FORMAT_RGBA8)
	sheet.fill_rect(Rect2i(100, 100, 248, 248), Color.GREEN)
	sheet.save_png(file)
	ItemIcons.data_dir = dir
	var c: Node3D = Creatures.new()
	root.add_child(c)
	await process_frame
	c.handle_remains(_crp([[20, 19, 8.0, 8.0, 0], [22, 21, 24.0, 8.0, 0]]), _protos)
	_lay_all(c)
	var shown: bool = await _until(func() -> bool: return _drawn(c, "gleba-spawner") == 2)
	check(shown, "both dead Gleba spawners lie there: %d" % _drawn(c, "gleba-spawner"))
	var tiles := {"gleba-spawner-corpse": 12.6, "gleba-spawner-small-corpse": 4.2}
	var seen := 0
	for cell in c._cells.values():
		for model: String in cell.layers:
			var mesh: Mesh = (cell.layers[model] as MultiMeshInstance3D).multimesh.mesh
			var box := mesh.get_aabb()
			var material := mesh.surface_get_material(0) as ShaderMaterial
			var sheet_drawn: Variant = material.get_shader_parameter("sheet")
			seen += 1
			check(sheet_drawn is Texture2D and (sheet_drawn as Texture2D).get_size() == Vector2(448, 448), "%s is drawn with Factorio's picture" % model)
			check(absf(box.size.x - float(tiles[model])) < 0.01 and absf(box.size.z - float(tiles[model])) < 0.01 and box.end.y <= 0.03,
				"%s lies on the ground at Factorio's size: %s" % [model, box])
	check(seen == 2, "each with its own mesh: %d" % seen)
	c.handle_remains(_crp([]), _protos)
	await process_frame
	await process_frame
	check(c.corpse_count() == 0 and c._cells.is_empty(), "Factorio took them away: gone")
	# An add-on that draws the death itself (Immersive Enemies) gets the picture too, each node its own material.
	# Loaded here, not preloaded: it needs the autoloads, which a preload of this script would be ahead of.
	var api: Variant = (load("res://scripts/addons/addon_creatures.gd") as GDScript).new(null, null)
	for model: String in tiles:
		var made: MeshInstance3D = api.make_ragdoll_node(model)
		var other: MeshInstance3D = api.make_ragdoll_node(model)
		check(made != null and made.mesh == CorpsePictures.mesh(model), "an add-on's %s is the picture" % model)
		api.set_ragdoll_decay(made, 0.7)
		check((made.get_surface_override_material(0) as ShaderMaterial).get_shader_parameter("rig_decay") == 0.7
			and (other.get_surface_override_material(0) as ShaderMaterial).get_shader_parameter("rig_decay") == null, "and rots by itself")
		made.free()
		other.free()
	await _until(func() -> bool: return ModelLibrary.ready("biter-spawner-corpse"))
	var nest: MeshInstance3D = api.make_ragdoll_node("biter-spawner-corpse")
	check(nest != null and nest.mesh == ModelLibrary.mesh_for("biter-spawner-corpse"), "other corpses keep their models")
	nest.free()
	CorpsePictures.old = true
	check(not CorpsePictures.wanted("gleba-spawner-corpse"), "--corpses=old: the model again")
	CorpsePictures.old = false
	c.queue_free()
	await process_frame
	DirAccess.remove_absolute(file)
	var up := file.get_base_dir()
	while up.begins_with(dir):
		DirAccess.remove_absolute(up)
		up = up.get_base_dir()


func _run() -> void:
	FrameBudget.native()
	FrameBudget.test_no_deadline = true
	_shares()
	_two_thousand()
	_left_and_back()
	await _worms()
	await _spawners()
	var c: Node3D = Creatures.new()
	root.add_child(c)
	await process_frame

	# 1. The first of its kind dies before its corpse model was ever asked for.
	c._asked["small-biter"] = true  # (no asking ahead: the worst case)
	var node := Node3D.new()
	root.add_child(node)
	node.position = Vector3(5.5, 0.0, 6.5)
	c.add(11, "small-biter", node)
	c.remove(11, true)
	check(c._dying.size() == 1, "the first small biter shot falls, its corpse model not loaded yet")
	MomentHold.on = true
	var fall := [c._clock, c._dying[0].age]
	c._process(5.0)
	check(c._dying.size() == 1 and [c._clock, c._dying[0].age] == fall, "the game paused by the Esc menu: it hangs in its fall")
	MomentHold.on = false
	var shown: bool = await _until(func() -> bool: return _drawn(c, "small-biter-corpse") == 1)
	check(shown, "and lies there once the model is loaded")
	var first = c._corpses[0]
	check(first.name == "small-biter" and first.fell >= 0.0 and first.puddle >= 0, "with a puddle that knows when it fell")
	# A kind nobody has a corpse for leaves none.
	var node2 := Node3D.new()
	root.add_child(node2)
	c.add(12, "no-such-beast", node2)
	c.remove(12, true)
	await _until(func() -> bool: return c._dying.is_empty())
	await process_frame
	check(_drawn(c) == 1, "a creature without a corpse model leaves none: %d" % _drawn(c))

	# 2. The bridge tells of what lies there: the one the client laid isn't laid twice, a stump and two others are.
	var rows := [[2, 1, 5.0, 7.0, 3], [2, 1, 20.0, 20.0, 6], [6, 5, 24.0, 20.0, 1], [4, 3, 12.5, 12.5, 0], [8, 7, 2.0, 2.0, 0]]
	c.handle_remains(_crp(rows), _protos)
	_lay_all(c)
	check(c._told.drawn == 3, "three of five are laid (one lies there, one has no model): %d" % c._told.drawn)
	shown = await _until(func() -> bool: return _drawn(c, "small-biter-corpse") == 2 and _drawn(c, "medium-spitter-corpse-1") == 1 and _drawn(c, "stump") == 1)
	check(shown, "and drawn: %d small biters, %d spitters, %d stumps" % [_drawn(c, "small-biter-corpse"), _drawn(c, "medium-spitter"), _drawn(c, "stump")])
	var told = c._told._chunks[Vector2i.ZERO].laid.values().filter(func(x) -> bool: return x.name == "small-biter")[0]
	check(told.model == "small-biter-corpse-2" and is_equal_approx(told.xform.basis.get_euler().y, -6.0 / 16.0 * TAU), "lying the way its direction says: %s" % told.model)
	var kept: Array = c._told._chunks[Vector2i.ZERO].laid.values()
	c.handle_remains(_crp(rows), _protos)
	_lay_all(c)
	var chunk = c._told._chunks[Vector2i.ZERO]
	check(chunk.laid.values() == kept, "told again unchanged: the same ones stay")
	check(chunk.own.size() == 1 and chunk.own.values()[0] == first.body, "the client's own is remembered, not looked for again")
	# (A list that may be short of some says nothing of those it lacks.)
	var long: Array = []
	for i in ToldRemains.WHOLE_UNDER:
		long.append(rows[3])
	c.handle_remains(_crp(long), _protos)
	_lay_all(c)
	check(c._corpses.size() == 1, "a list as long as the bridge's may be cut: the client's own stays: %d" % c._corpses.size())
	c.handle_remains(_crp(rows), _protos)
	_lay_all(c)
	c.handle_remains(_crp([rows[3]]), _protos)
	_lay_all(c)
	await process_frame
	await process_frame
	check(c._told.drawn == 1 and _drawn(c, "medium-spitter") == 0 and _drawn(c, "stump") == 1 and c._corpses.is_empty() and _drawn(c, "small-biter-corpse") == 0,
		"gone from the list: gone from the ground, the client's own too (built over): %d, %d" % [c._corpses.size(), _drawn(c, "small-biter-corpse")])
	c._add_corpse("small-biter-corpse", first.xform, -1)
	c._corpses[-1].name = "small-biter"
	first = c._corpses[-1]
	first.fell = c._clock
	first.puddle = 0

	# 3. A nest from before, and one an add-on drew the death of.
	c._note_handled("small-biter", Vector3(30.0, 0.0, 30.0))
	c.handle_remains(_crp([[10, 9, 25.0, 8.0, 0], [2, 1, 29.0, 27.0, 0]]), _protos)
	_lay_all(c)
	check(c._told.drawn == 1, "an add-on's own corpse isn't laid again: %d" % c._told.drawn)
	shown = await _until(func() -> bool: return _drawn(c, "biter-spawner-corpse") == 1)
	check(shown, "a dead nest from before lies there")

	# 4. The puddle dries up after 70 s, the corpse stays its 15 minutes.
	c._clock += 71.0
	c._expiry_wait = 0.0
	await process_frame
	await process_frame
	check(c._corpses.size() == 1 and c._corpses[0].puddle == -1 and _drawn(c, "small-biter-corpse") == 1, "70 s after the death the puddle has dried up, the corpse lies on")
	c._clock += Creatures.CORPSE_SECONDS + Creatures.CORPSE_SINK
	c._expiry_wait = 0.0
	await process_frame
	await process_frame
	check(c._corpses.is_empty() and c._told.drawn == 1 and _drawn(c, "biter-spawner-corpse") == 1,
		"after 15 minutes the client's own is gone; the told one lies until the bridge says otherwise")
	c.handle_remains(_crp([]), _protos)
	await process_frame
	await process_frame
	check(c.corpse_count() == 0 and c._cells.is_empty(), "told that nothing lies there: all gone: %d" % c.corpse_count())

	# 5. More than are drawn: the nearest chunks are, and the far ones come as the player walks to them.
	var player := Node3D.new()
	root.add_child(player)
	c.target = player
	for i in 20:
		var many: Array = []
		for j in 100:
			many.append([4, 3, i * 32 + 1.0 + j % 30, 1.0 + j / 30, 0])
		var msg := _crp(many)
		msg["cx"] = i
		c.handle_remains(msg, _protos)
	await _until(func() -> bool: return not c._told.settling())
	check(c._told.drawn == ToldRemains.MAX_DRAWN and c._told._chunks[Vector2i(0, 0)].shown and not c._told._chunks[Vector2i(19, 0)].shown,
		"at most %d drawn, the nearest: %d" % [ToldRemains.MAX_DRAWN, c._told.drawn])
	player.position = Vector3(19.5 * 32.0, 0.0, 16.0)
	# Some rows laid and one chunk taken away a call: never all of them in one picture.
	var worst := 0
	var calls := 0
	while calls < 300 and (calls < 2 or c._told.settling()):
		var before: int = c._told.drawn
		var t := Time.get_ticks_usec()
		FrameBudget.test_next_frame()
		c._told.tick(1.0, player.position)
		worst = maxi(worst, Time.get_ticks_usec() - t)
		check(absi(c._told.drawn - before) <= 100, "at most a chunk a call: %d" % (c._told.drawn - before))
		calls += 1
	print("  walked to the far end: %d calls, the longest %d us" % [calls, worst])
	shown = c._told._chunks[Vector2i(19, 0)].shown
	check(shown and c._told.drawn == ToldRemains.MAX_DRAWN and not c._told._chunks[Vector2i(0, 0)].shown,
		"walked to the far end: its stumps are there, those of the start aren't drawn: %d" % c._told.drawn)
	for i in 20:
		c.handle_remains({"t": "crp", "cx": i, "cy": 0, "l": []}, _protos)
	check(c._told.drawn == 0 and c._told._chunks.is_empty() and c._told._rows == 0, "all taken back: none left")

	# 5b. A battlefield told again and again: two hundred dead the client laid itself are matched once, by place.
	var rows2: Array = []
	for i in 200:
		var at := Vector3(1.0 + (i % 20) * 1.5, 0.0, 1.0 + (i / 20) * 3.0)
		c._add_corpse("small-biter-corpse", Transform3D(Basis.IDENTITY, at))
		c._corpses[-1].name = "small-biter"
		rows2.append([2, 1, at.x + 0.3, at.z, 0])
	var t0 := Time.get_ticks_usec()
	c.handle_remains(_crp(rows2), _protos)
	var frames := _lay_all(c)
	var t1 := Time.get_ticks_usec()
	c.handle_remains(_crp(rows2), _protos)
	var again := _lay_all(c)
	var t2 := Time.get_ticks_usec()
	print("  200 dead told: %d us in %d frames the first time, %d us in %d again" % [t1 - t0, frames, t2 - t1, again])
	check(frames >= 200 / ToldRemains.ROWS_A_FRAME, "in slices, not in one picture: %d frames" % frames)
	check(c._told.drawn == 0 and c._told._chunks[Vector2i.ZERO].own.size() == 200, "each is one the client laid: %d laid twice" % c._told.drawn)
	check(t2 - t1 < 4000, "told again costs less than a quarter of a picture: %d us" % (t2 - t1))
	# The bridge's setting off and on again: the client's own are known again, not laid twice.
	c.handle_remains(_crp([]), _protos)
	check(c._corpses.size() == 200, "an empty list (the setting off) takes none of the client's own: %d" % c._corpses.size())
	c.handle_remains(_crp(rows2.slice(0, 190)), _protos)
	_lay_all(c)
	check(c._corpses.size() == 200, "nor does the first list after it: %d" % c._corpses.size())
	c.handle_remains(_crp(rows2), _protos)
	_lay_all(c)
	check(c._told.drawn == 0, "taken back and told again: none laid twice: %d" % c._told.drawn)
	# An empty list marked `off` 1 (the setting) leaves the client's own; `off` 0 (nothing lies there) takes them.
	var none := _crp([])
	none["off"] = 1
	c.handle_remains(none, _protos)
	check(c._corpses.size() == 200, "the setting off, said so: the client's own stay: %d" % c._corpses.size())
	c.handle_remains(_crp(rows2), _protos)
	_lay_all(c)
	none["off"] = 0
	c.handle_remains(none, _protos)
	check(c._corpses.is_empty() and c._told._chunks.is_empty(), "nothing lies there: the last built over goes: %d" % c._corpses.size())
	# A premature wriggler leaves the grown one's corpse, and the bridge names the grown one.
	c._add_corpse("small-wriggler-pentapod-premature-corpse", Transform3D(Basis.IDENTITY, Vector3(100.0, 0.0, 100.0)))
	c._corpses[-1].name = "small-wriggler-pentapod-premature"
	check(c._own_body("small-wriggler-pentapod", Vector3(100.5, 0.0, 100.0)) == c._corpses[-1].body, "a premature wriggler's corpse is the one told of")
	check(c._own_body("medium-wriggler-pentapod", Vector3(100.5, 0.0, 100.0)) == null, "a bigger one's isn't")
	c.clear()
	check(c.corpse_count() == 0 and c._told._chunks.is_empty(), "a new world starts without any")

	# 6. The stumps: standing on the ground, as wide as their pictures, faces outward.
	for kind: String in CorpseStumps.KINDS:
		var mesh := CorpseStumps.mesh(CorpseStumps.PREFIX + kind)
		var box := mesh.get_aabb()
		var k: Array = CorpseStumps.KINDS[kind]
		check(absf(box.size.x - float(k[1])) < 0.2 and absf(box.end.y - float(k[2])) < 0.2 and box.position.y < 0.0, "%s measures %s" % [kind, box.size])
		var a := mesh.surface_get_arrays(0)
		var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var n: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
		var inward := 0
		for i in range(0, v.size(), 3):
			var mid := (v[i] + v[i + 1] + v[i + 2]) / 3.0 - Vector3(0.0, float(k[2]) * 0.3, 0.0)
			var face := (v[i + 2] - v[i]).cross(v[i + 1] - v[i])
			if n[i].dot(mid) < 0.0 or face.dot(n[i]) < 0.0:
				inward += 1
		check(inward == 0, "%s: %d faces turned in" % [kind, inward])
	check(CorpseStumps.mesh("stump:some-mod-stump") != null, "a stump no picture was measured for gets a plain one")

	c.queue_free()
	await process_frame
	if _failures == 0:
		print("CORPSES TEST PASS")
	else:
		printerr("CORPSES TEST FAIL (%d)" % _failures)
	quit(1 if _failures > 0 else 0)


## The new effects' one slice of a frame (frame_budget.gd effects): shared, never more than the slice, and none starves.
func _shares() -> void:
	FrameBudget.reset()
	FrameBudget.test_other_usec = 2000
	var got := {}
	for who: StringName in [&"a", &"b", &"c"]:
		FrameBudget.effects(who, 5)  # (a first frame, so that all are known to wait)
	FrameBudget.test_next_frame()
	for who: StringName in [&"a", &"b", &"c"]:
		got[who] = FrameBudget.effects(who, 5)
		FrameBudget.effects_spent(who, int(got[who]), 5)
	var slice := int(FrameBudget.SYSTEMS[&"effects"][1])
	check(int(got[&"a"]) + int(got[&"b"]) + int(got[&"c"]) <= slice and int(got[&"a"]) >= slice / 3 - 1 and int(got[&"c"]) >= slice / 3 - 1,
		"three share the slice evenly: %s" % got)
	check(int(FrameBudget.queued.get(&"effects", 0)) == 15, "and the budget knows what waits: %s" % FrameBudget.queued)
	# A frame the near work has filled to the brim, again and again: each still gets a turn within eleven frames.
	# (Seven: corpses, glow, standing effects, health bars, beacons, combinators, signals.)
	var dry := {&"a": 0, &"b": 0, &"c": 0, &"d": 0, &"e": 0, &"f": 0, &"g": 0}
	var worst := 0
	var most := 0
	for frame in 80:
		FrameBudget.test_next_frame()
		FrameBudget.grant(&"build")
		FrameBudget.spent(&"build", 20000, 50)
		var turns := 0
		for who: StringName in dry:
			var allow := FrameBudget.effects(who, 5)
			dry[who] = 0 if allow > 0 else int(dry[who]) + 1
			worst = maxi(worst, int(dry[who]))
			if allow > 0:
				turns += 1
				FrameBudget.effects_spent(who, allow, 5)
		most = maxi(most, turns)
	check(worst <= FrameBudget.EFFECTS_PATIENCE + dry.size() - 1, "in a full frame none of seven waits longer than ten frames: %d" % worst)
	check(most == 1, "and only one of them runs over it a frame: %d" % most)
	for who: StringName in dry:
		FrameBudget.effects(who, 0)
	check(int(FrameBudget.queued.get(&"effects", 0)) == 0, "nothing waits: the others needn't leave room")
	FrameBudget.test_other_usec = -1
	FrameBudget.reset()


func _told_alone(host: StubHost, world: StubWorld) -> ToldRemains:
	var told := ToldRemains.new()
	told.host = host
	told.world = world
	return told


func _stumps(c: Vector2i, n: int) -> Dictionary:
	var l: Array = []
	for i in n:
		l.append_array([4, 3, (c.x * 32 + i % 32) * 256 + 128, (c.y * 32 + i / 32) * 256 + 128, 0, 0])
	return {"t": "crp", "cx": c.x, "cy": c.y, "l": l}


## Two thousand chunks told of, and a jump into the middle of them: the nearest are chosen, some rows a frame.
func _two_thousand() -> void:
	var host := StubHost.new()
	var told := _told_alone(host, null)
	FrameBudget.reset()
	for i in 2000:
		told.handle(_stumps(Vector2i(i % 50, i / 50), 200), _protos, Vector3.ZERO)
	var focus := Vector3(25.5 * 32.0, 0.0, 20.5 * 32.0)
	var frames := 0
	var most := 0
	while frames < 400 and (frames < 2 or told.settling()):
		var before := host.asked
		FrameBudget.test_next_frame()
		told.tick(1.0, focus)
		most = maxi(most, host.asked - before)
		frames += 1
	check(most <= ToldRemains.ROWS_A_FRAME, "at most %d rows a frame: %d" % [ToldRemains.ROWS_A_FRAME, most])
	check(not told.settling() and told.drawn == host.lying and told.drawn == 1400, "seven whole chunks lie there after %d frames: %d, %d" % [frames, told.drawn, host.lying])
	var near := true
	for c: Vector2i in told._chunks:
		if (told._chunks[c] as ToldRemains.Told).shown and maxi(absi(c.x - 25), absi(c.y - 20)) > 1:
			near = false
	check(near and (told._chunks[Vector2i(25, 20)] as ToldRemains.Told).shown, "the ones round the player")
	told.clear()


## What was told of a chunk goes with it; a kept one's lies on till it is told again.
func _left_and_back() -> void:
	var host := StubHost.new()
	var world := StubWorld.new()
	var told := _told_alone(host, world)
	FrameBudget.reset()
	for x in 3:
		world.chunks[Vector2i(x, 0)] = true
		told.handle(_stumps(Vector2i(x, 0), 10), _protos, Vector3.ZERO)
	for i in 10:
		FrameBudget.test_next_frame()
		told.tick(1.0, Vector3.ZERO)
	told.age(1.0, 5.0)
	check(told.drawn == 30 and told._chunks.size() == 3, "three chunks' stumps lie there: %d" % told.drawn)
	world.chunks.erase(Vector2i(0, 0))
	told.age(2.0, 5.0)
	check(told.drawn == 20 and told._chunks.size() == 2 and told._rows == 20, "an unloaded chunk's are forgotten, kept ones' not: %d" % told.drawn)
	# Back in the square: told again whatever lies there, an empty list too (remains.lua).
	told.handle(_stumps(Vector2i(1, 0), 4), _protos, Vector3.ZERO)
	check(told.drawn == 20, "one told again keeps what lies there till it is gone through")
	told.handle(_stumps(Vector2i(2, 0), 0), _protos, Vector3.ZERO)
	for i in 10:
		FrameBudget.test_next_frame()
		told.tick(1.0, Vector3.ZERO)
	check(told.drawn == 4 and told._chunks.has(Vector2i(1, 0)) and not told._chunks.has(Vector2i(2, 0)),
		"one told again lies as told, one where nothing lies any more is gone: %d" % told.drawn)
	told.clear()
