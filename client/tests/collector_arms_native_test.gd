extends Node
## CollectorArmsNative (collectors.gd) against collector_arms_script.gd, the arms as the script worked them out before:
## sixteen collectors, 1 to 4 arms in each of the four directions, in two world chunks, catch drifting asteroid chunks
## for half a minute of game time. Every arm must do what the script's does in every frame, and in every third, and those
## right after a change, every part of it must be where the script has it, the further arms' and the held chunks' too. Along the way chunks are caught that no arm was after, the collectors stand without power, are
## switched off, get filters, go and come back, and anim.gd stops handing them over for a while.
## Then: arms that stand still, or whose collectors aren't handed over, write nothing.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> res://tests/collector_arms_native_test.tscn

const Anim := preload("res://scripts/world/anim.gd")
const Collectors := preload("res://scripts/world/collectors.gd")
const Script_ := preload("res://tests/collector_arms_script.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const TestEnv := preload("res://tests/test_env.gd")

const DT := 1.0 / 60.0
const FRAMES := 1800
const CATCH_OFFSET := 5.0
const TOLERANCE := 1e-4  # tiles, and per number of a basis
const NAMES := ["metallic-asteroid-chunk", "carbonic-asteroid-chunk", "oxide-asteroid-chunk"]


class Chunks:
	signal asteroid_chunks_changed
	var asteroid_chunks: Array = []
	var asteroid_chunks_msec := 0

	func take(rocks: Array, msec: int) -> void:
		asteroid_chunks.clear()
		for r: Array in rocks:
			asteroid_chunks.append({"name": r[0], "position": r[1], "velocity": r[2]})
		asteroid_chunks_msec = msec
		asteroid_chunks_changed.emit()
		for i in rocks.size():  # as rockets.gd does after the arms had their look
			asteroid_chunks[i]["velocity"] = rocks[i][2] * 1.05
			asteroid_chunks[i]["phase"] = float(i) * 0.1


var _fails := 0
var _msec := 5000
var _worst := 0.0
var _compared := 0
var _widest := 0.0  # between two links of an arm, in link lengths


func _ready() -> void:
	TestEnv.isolate("collector_arms_native_test")
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if not ok:
		_fails += 1
		if _fails <= 20:
			print("FAIL: ", what)


func _run() -> void:
	if not ClassDB.class_exists(&"CollectorArmsNative") and Collectors.new()._ensure_native() == null:
		print("collector_arms_native_test: FAIL, no CollectorArmsNative (library not rebuilt)")
		get_tree().quit(1)
		return
	for cache: bool in [true, false]:
		Collectors.cache_on = cache
		await _against_the_script(FRAMES if cache else FRAMES / 3, cache)
	Collectors.cache_on = true
	_links_touch()
	await _still_arms_cost_nothing()
	print("collector_arms_native_test: %s (%d part places compared, worst difference %.7f)" % [
		"OK" if _fails == 0 else "%d FAILED" % _fails, _compared, _worst])
	TestEnv.clean()
	get_tree().quit(0 if _fails == 0 else 1)


func _parts() -> Array:
	return ModelLibrary.parts_for("asteroid-collector").filter(func(p) -> bool: return p.kind.begins_with(Anim.COLLECTOR_PREFIX))


func _group(part: ModelLibrary.AnimPart, units: Array, bases: Array) -> Anim.Group:
	var g := Anim.Group.new()
	g.part = part
	g.mm = MultiMesh.new()
	g.mm.transform_format = MultiMesh.TRANSFORM_3D
	g.mm.use_custom_data = true
	g.mm.mesh = part.mesh
	g.mm.instance_count = units.size()
	for i in units.size():
		g.keys.append(units[i])
		g.units.append(units[i])
		g.bases.append(bases[i])
		g.stateful.append(Anim.STATE_REPORTED)
		g.customs.append(Color(units[i], i, 0.5, 1.0))
	return g


## Collectors 1..16 (unit u: arms (u - 1) % 4 + 1, facing (u - 1) / 4 quarter turns) in two world chunks.
func _groups(leave_out := 0) -> Array:
	var out: Array = []
	for half in 2:
		var units: Array = []
		var bases: Array = []
		for u in range(1 + half * 8, 9 + half * 8):
			if u == leave_out:
				continue
			units.append(u)
			bases.append(Transform3D(Basis(Vector3.UP, -((u - 1) / 4) * PI / 2.0),
				Vector3(((u - 1) % 8) * 7.0 - 24.5, 0.0, half * 34.0 - 17.0)))
		for part: ModelLibrary.AnimPart in _parts():
			out.append(_group(part, units, bases))
	return out


func _rows(mode: int, filters: Array = [], leave_out := 0) -> Dictionary:
	var l: Array = []
	for u in range(1, 17):
		if u != leave_out:
			l.append([u, (u - 1) % 4 + 1, 200 + 50 * ((u - 1) % 4), mode, filters])
	return {"t": "acol", "l": l}


func _against_the_script(frames: int, cache: bool) -> void:
	seed(11)
	_check(_parts().size() == 27, "the model's arm has 27 parts (%d)" % _parts().size())
	var models := [Chunks.new(), Chunks.new()]
	var nat := Collectors.new()
	var old := Script_.new()
	nat.model = models[0]
	old.model = models[1]
	for layer: Node3D in [nat, old]:
		add_child(layer)
		layer.set_process(false)
	var groups := [_groups(), _groups()]
	var both := func(msg: Dictionary) -> void:
		nat.handle(msg)
		old.handle(msg)
	both.call(_rows(1))
	var rocks: Array = []
	for i in 150:
		rocks.append([NAMES[i % 3], Vector2(randf_range(-34, 34), randf_range(-34, 34)), Vector2(randf_range(-1, 1), randf_range(0.5, 2.5))])
	var seen := {}  # [direction, arm, state, whether it holds a chunk] -> true
	for f in frames:
		await get_tree().process_frame
		_msec += 17
		nat.test_msec = _msec
		old.now_msec = _msec
		nat._process(DT)
		old._process(DT)
		if f % 10 == 0:
			var back: Array = rocks.filter(func(r: Array) -> bool: return r[1].y > 36.0)
			for r: Array in rocks:
				r[1] += r[2] * 0.17
			for r: Array in back:
				r[1] = Vector2(randf_range(-34, 34), -36.0)
			# What an arm brought home is gone from the list.
			for held: Dictionary in models[1].asteroid_chunks:
				if held.get("held", false) and randf() < 0.7:
					for r: Array in rocks:
						if r[1].distance_to(held["position"]) < 1.5:
							r[1] = Vector2(randf_range(-34, 34), -36.0)
			for m: Chunks in models:
				m.take(rocks, _msec)
		if f == 250:  # a catch told for every arm there is, so that each goes out and back
			for u in range(1, 17):
				var row: Anim.Group = groups[0][0 if u < 9 else 27]
				for a in (u - 1) % 4 + 1:
					var spot: Vector3 = row.bases[(u - 1) % 8] * Vector3(a * 2.0 - 3.0, 0, -6.0 - a)
					both.call({"t": "acol", "g": [[u, NAMES[a % 3], int(spot.x * 256), int(spot.z * 256)]]})
		if f % 97 == 5:
			var u := randi_range(1, 16)
			var from: Vector3 = groups[0][0 if u < 9 else 27].bases[(u - 1) % 8] * Vector3(0, 0, -5)
			var near: Array = rocks.filter(func(r: Array) -> bool: return r[1].distance_to(Vector2(from.x, from.z)) < 6.0)
			var hit: Array = near[0] if not near.is_empty() else [NAMES[f % 3], Vector2(from.x, from.z), Vector2.ZERO]
			both.call({"t": "acol", "g": [[u, hit[0], int(hit[1].x * 256), int(hit[1].y * 256)]]})
		match f % 900:
			300: both.call(_rows(0))  # no power: they stand where they are
			330: both.call(_rows(1))
			420: both.call(_rows(2))  # switched off: home
			500: both.call(_rows(1, ["oxide-asteroid-chunk"]))
			600:
				both.call(_rows(1, [], 7))  # one is mined, its world chunk made again
				groups = [_groups(7), _groups(7)]
			700:
				both.call(_rows(1))
				groups = [_groups(), _groups()]
		if f % 900 < 850 or f % 900 > 870:  # (else out of range)
			nat.step_groups(groups[0], DT)
			for g: Anim.Group in groups[1]:
				old.step_group(g, DT)
		# (The one difference: the further arms of a collector that is gone went one frame after it in the script.)
		_compare(f, nat, old, groups, f % 3 == 0 or f % 100 < 4, f % 900 != 600)
		for u in range(1, 17):
			for a in (u - 1) % 4 + 1:
				var st: Array = old.arm_state(u, a)
				if st[0] != "":
					seen[[(u - 1) / 4, a, st[0], st[1] != ""]] = true
	if cache:
		for direction in 4:
			for a in 4:
				for want: Array in [["idle", false], ["reach", false], ["back", true]]:
					_check(seen.has([direction, a, want[0], want[1]]), "arm %d of a collector facing %d was seen %s" % [a + 1, direction, want])
	print("collector arms, --collector-cache=%s: %d frames, worst difference %.7f, %d kinds of moments" % ["on" if cache else "off", frames, _worst, seen.size()])
	nat.queue_free()
	old.queue_free()
	await get_tree().process_frame


func _compare(f: int, nat: Collectors, old: Script_, groups: Array, places: bool, further: bool) -> void:
	for u in range(1, 17):
		for a in (u - 1) % 4 + 1:
			if nat.arm_state(u, a) != old.arm_state(u, a):
				_check(false, "frame %d: collector %d's arm %d is %s, the script's %s" % [f, u, a + 1, nat.arm_state(u, a), old.arm_state(u, a)])
				return
	if not places:
		return
	for k in (groups[0] as Array).size():
		var g: Anim.Group = groups[0][k]
		var o: Anim.Group = groups[1][k]
		var buf := g.mm.buffer
		for i in g.keys.size():
			_same(g.drawn[i], o.drawn[i], "frame %d: %s of collector %d" % [f, g.part.kind, g.units[i]])
			if not buf.is_empty():
				_same(_from(buf, i), o.drawn[i], "frame %d: %s of collector %d as sent to the renderer" % [f, g.part.kind, g.units[i]])
				_check(_custom(buf, i) == g.customs[i], "frame %d: %s keeps its custom data" % [f, g.part.kind])
	for part: ModelLibrary.AnimPart in nat._extra if further else {}:
		var mm: MultiMesh = nat._extra[part][1]
		var e: Dictionary = old._extra.get(part.kind, {})
		var want: Array = e.get("last", [])
		var shown := mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
		_check(shown == want.size(), "frame %d: %d further %s drawn, the script's %d" % [f, shown, part.kind, want.size()])
		var buf := mm.buffer
		for i in mini(shown, want.size()):
			_same(_from(buf, i), want[i], "frame %d: further %s number %d" % [f, part.kind, i])
			_check(_custom(buf, i) == e["last_custom"][i], "frame %d: further %s keeps its custom data" % [f, part.kind])
	for u: int in old._collectors:
		var held: Array = old._collectors[u].held
		var mine: Array = nat._collectors.get(u, [])
		_check(mine.size() == held.size(), "frame %d: a node for each arm of %d" % [f, u])
		for a in mini(mine.size(), held.size()):
			_check(mine[a].visible == held[a].visible, "frame %d: collector %d's arm %d shows its chunk" % [f, u, a + 1])
			if held[a].visible:
				_check(mine[a].mesh == held[a].mesh, "frame %d: the same chunk" % f)
				_same(mine[a].global_transform, held[a].global_transform, "frame %d: the chunk held by %d's arm %d" % [f, u, a + 1])


func _same(a: Transform3D, b: Transform3D, what: String) -> void:
	var d := (a.origin - b.origin).abs()
	var worst := maxf(d.x, maxf(d.y, d.z))
	for k in 3:
		var e := (a.basis[k] - b.basis[k]).abs()
		worst = maxf(worst, maxf(e.x, maxf(e.y, e.z)))
	_worst = maxf(_worst, worst)
	_compared += 1
	if worst > TOLERANCE:
		_check(false, "%s: %.6f off (%s, the script's %s)" % [what, worst, a, b])


static func _from(b: PackedFloat32Array, i: int) -> Transform3D:
	var o := i * 16
	return Transform3D(Vector3(b[o], b[o + 4], b[o + 8]), Vector3(b[o + 1], b[o + 5], b[o + 9]),
		Vector3(b[o + 2], b[o + 6], b[o + 10]), Vector3(b[o + 3], b[o + 7], b[o + 11]))


static func _custom(b: PackedFloat32Array, i: int) -> Color:
	return Color(b[i * 16 + 12], b[i * 16 + 13], b[i * 16 + 14], b[i * 16 + 15])


## An arm is one chain wherever its head is: each link reaches the next (they are 0.4575 tiles long and stretch), and
## none is pushed into it. Reaching far to the side, links once stood apart.
func _links_touch() -> void:
	var nat := Collectors.new()
	nat.model = Chunks.new()
	add_child(nat)
	nat.set_process(false)
	var links: Array[ModelLibrary.AnimPart] = []
	links.resize(24)
	for part: ModelLibrary.AnimPart in _parts():
		if Collectors.slot_of(part.kind) >= 3:
			links[Collectors.slot_of(part.kind) - 3] = part
	nat.handle({"t": "acol", "l": [[1, 1, 400, 1, []]]})
	var seen := 0
	for angle in range(-80, 81, 10):
		var to := Vector2(0.0, -CATCH_OFFSET) + Vector2.from_angle(deg_to_rad(angle - 90.0)) * 7.0
		nat.advance(1, Transform3D.IDENTITY, 0.0)
		nat.handle({"t": "acol", "g": [[1, NAMES[0], int(to.x * 256.0), int(to.y * 256.0)]]})
		for f in 90:
			nat.advance(1, Transform3D.IDENTITY, DT)
			var before := Vector3.INF
			for i in links.size():
				var xf := nat.part_of_arm(1, 0, links[i])
				if xf == Transform3D.IDENTITY:
					break
				var at: Vector3 = xf * links[i].pivot.origin
				var shown_next := i + 1 < links.size() and nat.part_of_arm(1, 0, links[i + 1]) != Transform3D.IDENTITY
				if i > 0:
					var apart := at.distance_to(before) / (0.4575 * xf.basis.z.length())
					_widest = maxf(_widest, apart)
					seen += 1
					_check(apart < 1.01 and (apart > 0.7 or not shown_next), "towards %d degrees, frame %d: links %d and %d are %.2f link lengths apart" % [angle, f, i, i + 1, apart])
				before = at
	_check(seen > 5000, "links were seen (%d)" % seen)
	print("collector arms, links: %d neighbours, at most %.3f link lengths apart" % [seen, _widest])
	nat.queue_free()


## A resting arm's parts aren't sent again: what is put into their MultiMeshes by hand stays.
func _still_arms_cost_nothing() -> void:
	var nat := Collectors.new()
	nat.model = Chunks.new()
	add_child(nat)
	nat.set_process(false)
	var groups := _groups()
	nat.handle(_rows(1))
	for i in 5:
		await get_tree().process_frame
		nat._process(DT)
		nat.step_groups(groups, DT)
	var mark := PackedFloat32Array()
	mark.resize((groups[0] as Anim.Group).mm.instance_count * 16)
	mark.fill(3.0)
	(groups[0] as Anim.Group).mm.buffer = mark
	var extra: MultiMesh = nat._extra.values()[0][1]
	var further := PackedFloat32Array()
	further.resize(extra.instance_count * 16)
	further.fill(3.0)
	extra.buffer = further
	for i in 5:
		await get_tree().process_frame
		nat._process(DT)
		nat.step_groups(groups, DT)
	_check((groups[0] as Anim.Group).mm.buffer == mark and extra.buffer == further, "arms at rest are not written again")
	nat.handle({"t": "acol", "g": [[2, NAMES[0], int(groups[0].bases[1].origin.x * 256), int((groups[0].bases[1].origin.z - 6.0) * 256)]]})
	for i in 3:
		await get_tree().process_frame
		nat._process(DT)
		nat.step_groups(groups, DT)
	_check((groups[0] as Anim.Group).mm.buffer != mark or extra.buffer != further, "an arm that moves is")
	nat.queue_free()
