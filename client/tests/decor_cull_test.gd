extends SceneTree
## (--decor-cull, walk-t6b) The decoratives' cull looking only at the chunks whose band may have changed against
## the old way (every chunk each CULL_STEP): two decorative layers with the same 33x33 chunks (two MultiMeshes each,
## some with a sheet) walked along the same recorded route (a run at 0.15 tiles a frame with turns, a stand, a
## teleport, a shorter draw distance, full detail on and off, chunks rebuilt, dropped, a sheet baked, the behind-view
## cull hiding and showing chunks and turning off); after every frame each chunk's shown state, its MultiMeshes'
## visible counts, the shares and the sheets waiting to be baked again must be the same both ways. Prints the chunks
## looked at and the time of _cull both ways.
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/decor_cull_test.gd

const Decoratives := preload("res://scripts/world/decoratives.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")

const SPAN := 16  # chunks -SPAN..SPAN each way
const COUNTS := [120, 37]

var passes := 0
var fails := 0
var _first_fail := ""


class FakeRig:
	extends Node
	var target: Node3D


class FakeBehind:
	extends Node
	signal chunk_visibility_changed(c: Vector2i, drawn: bool)
	var on := true
	var hide := {}
	var pending := {}  # queued to hide (behind_cull.gd's _to_hide): hidden already, no signal yet

	func is_active() -> bool:
		return on

	func hidden(c: Vector2i) -> bool:
		return hide.has(c) or pending.has(c)

	func pending_hide(c: Vector2i) -> bool:
		return pending.has(c)


class FakeWorld:
	extends Node
	var chunks := {}
	var behind_cull: Node = null


class Run:
	var d: Node3D
	var rig: FakeRig
	var focus: Node3D
	var world: FakeWorld
	var behind: FakeBehind
	var changed := false
	var looked := 0
	var usec := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		if fails <= 10:
			print("FAIL: %s" % msg)


func _chunk_node(c: Vector2i) -> Node3D:
	var node := Node3D.new()
	node.name = "Decor %d,%d" % [c.x, c.y]
	for n: int in COUNTS:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.instance_count = n + absi(c.x * 7 + c.y * 3) % 50
		var inst := MultiMeshInstance3D.new()
		inst.multimesh = mm
		node.add_child(inst)
	return node


func _side(changed: bool) -> Run:
	var s := Run.new()
	s.changed = changed
	s.world = FakeWorld.new()
	s.behind = FakeBehind.new()
	s.world.add_child(s.behind)
	s.world.behind_cull = s.behind
	root.add_child(s.world)
	s.focus = Node3D.new()
	root.add_child(s.focus)
	s.rig = FakeRig.new()
	s.rig.target = s.focus
	root.add_child(s.rig)
	Decoratives.cull_changed = changed
	s.d = Decoratives.new()
	s.d.world = s.world
	s.d.rig = s.rig
	root.add_child(s.d)
	s.d.set_process(false)
	for x in range(-SPAN, SPAN + 1):
		for y in range(-SPAN, SPAN + 1):
			var c := Vector2i(x, y)
			s.world.chunks[c] = true
			var node := _chunk_node(c)
			s.d.add_child(node)
			s.d._chunks[c] = node
			if (x + y * 3) % 4 == 0:
				s.d._sheet_size[c] = [1024, 512, 256][absi(x * 5 + y) % 3]
	return s


func _cull(s: Run) -> void:
	Decoratives.cull_changed = s.changed
	var t0 := Time.get_ticks_usec()
	s.d._cull()
	s.usec += Time.get_ticks_usec() - t0
	s.looked += s.d.cull_looked


func _compare(a: Run, b: Run, frame: int) -> void:
	var same: bool = a.d._chunks.size() == b.d._chunks.size()
	var what := "chunks %d vs %d" % [a.d._chunks.size(), b.d._chunks.size()]
	if same:
		for c: Vector2i in a.d._chunks:
			var na: Node3D = a.d._chunks[c]
			var nb: Node3D = b.d._chunks.get(c)
			if nb == null or na.visible != nb.visible:
				same = false
				what = "chunk %s shown %s vs %s" % [c, na.visible, nb.visible if nb != null else null]
				break
			var ka := na.get_children()
			var kb := nb.get_children()
			for i in ka.size():
				if ka[i] is MultiMeshInstance3D:
					var va: int = (ka[i] as MultiMeshInstance3D).multimesh.visible_instance_count
					var vb: int = (kb[i] as MultiMeshInstance3D).multimesh.visible_instance_count
					if va != vb:
						same = false
						what = "chunk %s MultiMesh %d visible %d vs %d" % [c, i, va, vb]
						break
			if not same:
				break
	if same and a.d._shares.size() != b.d._shares.size():
		same = false
		what = "shares %d vs %d" % [a.d._shares.size(), b.d._shares.size()]
	if same:
		for c: Vector2i in a.d._shares:
			if b.d._shares.get(c, -2.0) != a.d._shares[c]:
				same = false
				what = "chunk %s share %s vs %s" % [c, a.d._shares[c], b.d._shares.get(c)]
				break
	if same:
		var ka: Array = a.d._bake_dirty.keys()
		var kb: Array = b.d._bake_dirty.keys()
		ka.sort()
		kb.sort()
		if ka != kb:
			same = false
			what = "sheets to bake again %d vs %d" % [ka.size(), kb.size()]
	check(same, "frame %d: %s" % [frame, what])


## The recorded route: [x, y] the focus a frame, plus events at some frames.
func _route() -> Array:
	var out: Array = []
	var p := Vector2(3.0, -5.0)
	var heading := 0.0
	var rng := RandomNumberGenerator.new()
	rng.seed = 6
	for f in 3600:
		if f % 240 == 0:
			heading += rng.randf_range(-1.6, 1.6)
		if f >= 900 and f < 1000:
			pass  # standing still
		elif f == 1500:
			p += Vector2(300.0, -120.0)  # a teleport (the remote view's jump)
		else:
			p += Vector2(cos(heading), sin(heading)) * 0.15
		p = p.clamp(Vector2(-SPAN * 32.0, -SPAN * 32.0), Vector2(SPAN * 32.0, SPAN * 32.0))
		out.append(p)
	return out


func _event(s: Run, f: int) -> void:
	Decoratives.cull_changed = s.changed
	match f:
		600:
			s.d.distance = 128.0
		1200:
			s.d.distance = Decoratives.DRAW_DISTANCE
		1800:
			s.d.full_detail = true
		2100:
			s.d.full_detail = false
		2400:
			# A rebuilt chunk near the focus, one dropped, one new beyond the grid's edge, a sheet baked.
			var at: Vector2 = s.d._culled_at
			var c := Vector2i(floori(at.x / 32.0), floori(at.y / 32.0))
			s.d._replace(c, _chunk_node(c))
			s.d._drop(c + Vector2i(2, 0))
			var far := Vector2i(SPAN + 1, 0)
			s.world.chunks[far] = true
			s.d._replace(far, _chunk_node(far))
			var sc := c + Vector2i(-1, 1)
			var node: Node3D = s.d._chunks.get(sc)
			if node != null:
				s.d._finish_sheet(sc, node, 256)
		2700:
			# The behind-view cull hides a band of chunks round the focus, then shows half of them.
			var at: Vector2 = s.d._culled_at
			var c := Vector2i(floori(at.x / 32.0), floori(at.y / 32.0))
			for dx in range(-3, 4):
				var h := c + Vector2i(dx, 2)
				s.behind.hide[h] = true
				s.behind.chunk_visibility_changed.emit(h, false)
		2800:
			for h: Vector2i in s.behind.hide.keys():
				if h.x % 2 == 0:
					s.behind.hide.erase(h)
					s.behind.chunk_visibility_changed.emit(h, true)
		3000:
			s.behind.on = false
			for h: Vector2i in s.behind.hide.keys():
				s.behind.hide.erase(h)
				s.behind.chunk_visibility_changed.emit(h, true)


var _ran := false


func _initialize() -> void:
	print("--- Running decor_cull_test ---")


## (Run from the first frame: the nodes are in the tree by then.)
func _process(_delta: float) -> bool:
	if _ran:
		return false
	_ran = true
	_walk()
	return false


func _walk() -> void:
	var was_tight := ViewPriority.tight_cull
	var was_changed := Decoratives.cull_changed
	ViewPriority.tight_cull = true
	var s_old := _side(false)
	var s_new := _side(true)
	var route := _route()
	var most_dirty := 0
	for f in route.size():
		var p: Vector2 = route[f]
		for s: Run in [s_old, s_new]:
			_event(s, f)
			s.focus.position = Vector3(p.x, 0.0, p.y)
			_cull(s)
		_compare(s_old, s_new, f)
		most_dirty = maxi(most_dirty, s_old.d._bake_dirty.size())
	check(not Decoratives.sheet_enabled or most_dirty > 0, "sheets' sizes came up for baking again on the way (at most %d at once)" % most_dirty)
	_test_cancelled_hide(s_old, s_new)
	var shown := 0
	for node: Node3D in s_new.d._chunks.values():
		if node.visible:
			shown += 1
	check(shown > 50 and shown < s_new.d._chunks.size() - 50, "the walk ends with chunks both shown and not (%d of %d)" % [shown, s_new.d._chunks.size()])
	check(s_new.looked * 5 < s_old.looked, "far fewer chunks culled (%d vs %d)" % [s_new.looked, s_old.looked])
	print("decor cull over %d frames, %d chunks: old %d chunks culled, %.2f ms; changed only %d chunks culled, %.2f ms (%.3f vs %.3f ms a frame)" % [
		route.size(), s_old.d._chunks.size(), s_old.looked, s_old.usec / 1000.0, s_new.looked, s_new.usec / 1000.0,
		s_old.usec / 1000.0 / route.size(), s_new.usec / 1000.0 / route.size()])
	ViewPriority.tight_cull = was_tight
	Decoratives.cull_changed = was_changed
	print("decor_cull_test: %d passed, %d failed" % [passes, fails])
	quit(0 if fails == 0 else 1)


## (review fix) A chunk culled while only queued to hide, whose hide the behind cull then cancels (no signal): its
## decoratives come back on the next cull step both ways, not at its next band crossing.
func _test_cancelled_hide(a: Run, b: Run) -> void:
	for s: Run in [a, b]:
		Decoratives.cull_changed = s.changed
		s.behind.on = true
		s.focus.position += Vector3(0.0, 0.0, 0.6)
		_cull(s)  # (the behind cull on again: every chunk culled once)
	var at: Vector2 = b.d._culled_at
	var c := Vector2i(floori(at.x / 32.0), floori(at.y / 32.0))
	for s: Run in [a, b]:
		Decoratives.cull_changed = s.changed
		var node: Node3D = s.d._chunks.get(c)
		check(node != null and node.visible, "%s: the focus's chunk %s shown before" % ["changed" if s.changed else "old", c])
		if node == null:
			return
		s.behind.pending[c] = true
		s.d._cull_one(c, node, s.d._culled_at)
		check(not node.visible, "%s: hidden while queued to hide" % ["changed" if s.changed else "old"])
		s.behind.pending.erase(c)  # the hide cancelled, no signal
		s.focus.position += Vector3(0.6, 0.0, 0.0)
		_cull(s)
		check(node.visible, "%s: shown again on the next cull step after the cancelled hide" % ["changed" if s.changed else "old"])
	_compare(a, b, -1)
