extends RefCounted
## P1: Factorio's train visualization while a train stop is held: a box where each stock of a train
## stopping there will stand, along the rails behind the stop (curves and ramps followed), as many as
## Interface → "Train visualization length" says (Factorio's train-visualization-length, 5 by default).
## White, the last one yellow (utility-constants `train_visualization`: not_last_box_color,
## last_box_color), 6 x 1.6 tiles (box_length, box_width), one stock every 7 tiles (joint_distance 4
## + connection_distance 3), the first box 1 tile behind the stopping point (final_margin): a train
## stops with its front stock's centre 4 tiles behind the end of the stop's rail (checked in 2.1.24:
## a stop's rail ending at x 46, the front stock stood at 42, the next at 35 and 28). Each box lies
## between its stock's two bogies, 4 tiles apart on the rails, as the game puts a stock on a curve.
## Factorio's grey reverse boxes and stock numbers are its debug options (show-stock-positions-reverse,
## show-stock-numbers), so they are left out. Where the rails fork the straighter way is taken; where
## they end, the boxes that don't fit aren't drawn. --train-vis=off: none.
##
## Worked out only when the snapped stop spot, the length or a chunk the path crossed changes
## (marks() keeps the last), from the client's world mirror (rail_blocks.gd's rail ends, Factorio's own
## geometry in rail_extensions.json); drawn as cursor_overlay.gd lines, over the rails.

const RailBlocks := preload("res://scripts/player/rail_blocks.gd")
const CursorOverlay := preload("res://scripts/player/cursor_overlay.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Switches := preload("res://scripts/switches.gd")

static var enabled := not Switches.has("--train-vis=off")

## utility-constants train_visualization (Factorio 2.1.24).
const BOX_LENGTH := 6.0
const BOX_WIDTH := 1.6
const PITCH := 7.0  # a locomotive's or wagon's joint_distance 4 + connection_distance 3
const JOINTS := 4.0  # joint_distance: the bogies' spacing
const FRONT := 2.0  # the stopping point to the front stock's front bogie (its centre 4 behind)
const NOT_LAST := Color(1.0, 1.0, 1.0, 0.95)
const LAST := Color(1.0, 1.0, 0.0, 0.95)
const LINE_WIDTH := 0.1
## Factorio's setting goes up to 12 (forum report; the game's own range isn't published).
const MAX_LENGTH := 12
## A rail's position lies at most this far from its ends (a ramp's: 8 tiles).
const LOOK := 8.5
const CURVE_STEPS := 6
const MAX_RAILS := 400

## The boxes drawn last ({"c": centre, "a": unit axis forward, "y": height, "last": bool}), for tests.
var shown: Array = []
## Incremented each time the boxes are worked out again.
var version := 0
var _key: Array = []
var _chunks: Array = []
var _revs: Array = []
var _marks: Array = []
static var _tools_nat: RefCounted = null


static func _nat() -> RefCounted:
	if _tools_nat == null and ClassDB.class_exists(&"PlayerToolsNative"):
		_tools_nat = ClassDB.instantiate(&"PlayerToolsNative")
	return _tools_nat


## The marks for a stop held at `stop_pos` facing `stop_dir` (the way trains stop there), `count` stocks.
func marks(world, stop_pos: Vector2, stop_dir: int, count: int) -> Array:
	if not enabled or world == null or count <= 0:
		shown = []
		_key = []
		return []
	var key := [stop_pos, stop_dir, mini(count, MAX_LENGTH)]
	if key == _key and _revs_of(world, _chunks) == _revs:
		return _marks
	var used := {}
	shown = boxes(world, stop_pos, stop_dir, mini(count, MAX_LENGTH), used)
	_key = key
	_chunks = used.keys()
	_revs = _revs_of(world, _chunks)
	_marks = marks_of(shown)
	version += 1
	return _marks


## The content revisions of the chunks the boxes shown were worked out from (the highlight cache's key:
## rails changed far along the path draw them again).
func chunk_revs(world) -> Array:
	return _revs_of(world, _chunks) if not _key.is_empty() else []


static func _revs_of(world, chunks: Array) -> Array:
	var out: Array = []
	for c: Vector2i in chunks:
		var cv = world.chunks.get(c)
		out.append(int(cv.content_rev) if cv != null else -1)
	return out


## Four lines round each box, white, the last one yellow.
static func marks_of(list: Array) -> Array:
	var out: Array = []
	for b: Dictionary in list:
		var c: Vector2 = b["c"]
		var a: Vector2 = b["a"]
		var side := Vector2(-a.y, a.x) * (BOX_WIDTH * 0.5)
		var along := a * (BOX_LENGTH * 0.5)
		var y := float(b["y"])
		var col := LAST if bool(b["last"]) else NOT_LAST
		var p := [c + along + side, c + along - side, c - along - side, c - along + side]
		for i in 4:
			out.append(CursorOverlay.line(p[i], p[(i + 1) % 4], col, LINE_WIDTH, y))
	return out


## The unit vector along a 16-way rail direction as Factorio's rails run: straight, half-diagonal
## (1:2), diagonal (north is (0, -1)).
static func rail_vec(dir: int) -> Vector2:
	var nat := _nat()
	if nat != null:
		return nat.call(&"train_vis_rail_vec", dir)
	const STEPS := [Vector2(0, -1), Vector2(1, -2), Vector2(1, -1), Vector2(2, -1)]
	var d := posmod(dir, 16)
	var v: Vector2 = STEPS[d % 4]
	for _q in d / 4:
		v = Vector2(-v.y, v.x)
	return v.normalized()


## The stocks' boxes of a train stopping at the stop: walks the rails back from the stop's rail end.
## `used` gets every chunk looked in (the cache's key).
static func boxes(world, stop_pos: Vector2, stop_dir: int, count: int, used: Dictionary = {}) -> Array:
	if count <= 0:
		return []
	var el_y := RailBlocks._elevated_y()
	var nat := _nat()
	if nat != null:
		var ea_pos := PackedVector2Array()
		var ea_dir := PackedInt32Array()
		var ea_layer := PackedInt32Array()
		var eb_pos := PackedVector2Array()
		var eb_dir := PackedInt32Array()
		var eb_layer := PackedInt32Array()
		var r_pos := PackedVector2Array()
		var r_keys := PackedInt64Array()
		var rad := ceili((PITCH * count + LOOK + 16.0) / 32.0)
		var c_mid := WorldMirror.chunk_of(stop_pos)
		for cy in range(c_mid.y - rad, c_mid.y + rad + 1):
			for cx in range(c_mid.x - rad, c_mid.x + rad + 1):
				var cv = world.chunks.get(Vector2i(cx, cy))
				if cv == null:
					continue
				for r in cv.entities.values():
					var rec: WorldMirror.Rec = r
					var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
					if proto == null or not RailBlocks.ALL_RAILS.has(proto.type):
						continue
					var ends := RailBlocks._ends_for(proto.type, rec.dir, rec.pos)
					if ends.size() != 2:
						continue
					ea_pos.append(ends[0][0])
					ea_dir.append(int(ends[0][1]))
					ea_layer.append(int(ends[0][2]))
					eb_pos.append(ends[1][0])
					eb_dir.append(int(ends[1][1]))
					eb_layer.append(int(ends[1][2]))
					r_pos.append(rec.pos)
					r_keys.append(rec.get_instance_id())
		var res: Dictionary = nat.call(&"train_vis_boxes", ea_pos, ea_dir, ea_layer, eb_pos, eb_dir, eb_layer,
			r_pos, r_keys, stop_pos, stop_dir, count, el_y)
		var uc: PackedInt32Array = res.get("used_chunks", PackedInt32Array())
		for i in range(0, uc.size(), 2):
			used[Vector2i(uc[i], uc[i + 1])] = true
		var centres: PackedVector2Array = res.get("centres", PackedVector2Array())
		var axes: PackedVector2Array = res.get("axes", PackedVector2Array())
		var ys: PackedFloat32Array = res.get("ys", PackedFloat32Array())
		var lasts: PackedByteArray = res.get("last", PackedByteArray())
		var out_nat: Array = []
		for i in centres.size():
			out_nat.append({"c": centres[i], "a": axes[i], "y": ys[i], "last": lasts[i] != 0})
		return out_nat
	var cache := {}
	# The stop's rail, beside it, and its end the stop's way: where the train's front stops.
	var rail_at := stop_pos + CursorOverlay.turn(Vector2(-2.0, 0.0), stop_dir)
	var front := rail_at + CursorOverlay.dir_vector(stop_dir)
	var cur_in: Array = []
	var cur_out: Array = []
	var cur_key: Variant = null
	for j: Array in _joined(world, front, 0, cache, used):
		if int(j[1][1]) == posmod(stop_dir, 16) and (j[3] as Vector2).distance_squared_to(rail_at) < 0.01:
			cur_key = j[0]
			cur_in = j[1]
			cur_out = j[2]
			break
	if cur_key == null:
		return []
	var pts := PackedVector2Array([cur_in[0]])
	var ys := PackedFloat32Array([el_y if int(cur_in[2]) == 1 else 0.0])
	var need := PITCH * count
	var length := 0.0
	var seen := {cur_key: true}
	for _n in MAX_RAILS:
		length += _append_piece(pts, ys, cur_in, cur_out, el_y)
		if length >= need:
			break
		var nxt := _next(world, cur_out, cur_key, cache, used)
		if nxt.is_empty() or seen.has(nxt[0]):
			break
		cur_key = nxt[0]
		seen[cur_key] = true
		cur_in = nxt[1]
		cur_out = nxt[2]
	var out: Array = []
	var s := _Walker.new(pts, ys)
	for i in count:
		var s_front := FRONT + PITCH * i
		var s_back := s_front + JOINTS
		if s_back > length + 0.001:
			break
		var f := s.at(s_front)
		var b := s.at(s_back)
		var fp: Vector2 = f[0]
		var bp: Vector2 = b[0]
		out.append({"c": (fp + bp) * 0.5, "a": (fp - bp).normalized(), "y": (float(f[1]) + float(b[1])) * 0.5,
			"last": i == count - 1})
	return out


## Points along a polyline by the distance from its start.
class _Walker:
	var pts: PackedVector2Array
	var ys: PackedFloat32Array
	var _i := 0
	var _s0 := 0.0

	func _init(p: PackedVector2Array, y: PackedFloat32Array) -> void:
		pts = p
		ys = y

	## [point, height] `s` tiles along (asked in increasing `s`).
	func at(s: float) -> Array:
		while _i < pts.size() - 1:
			var seg := pts[_i].distance_to(pts[_i + 1])
			if s <= _s0 + seg or _i == pts.size() - 2:
				var t := clampf((s - _s0) / seg, 0.0, 1.0) if seg > 0.0 else 0.0
				return [pts[_i].lerp(pts[_i + 1], t), lerpf(ys[_i], ys[_i + 1], t)]
			_s0 += seg
			_i += 1
		return [pts[pts.size() - 1], ys[ys.size() - 1]]


## Adds a rail's centre line from end `a` to end `b` ([pos, outward dir, layer]) after `a`; its length.
static func _append_piece(pts: PackedVector2Array, ys: PackedFloat32Array, a: Array, b: Array, el_y: float) -> float:
	var pa: Vector2 = a[0]
	var pb: Vector2 = b[0]
	var ya := el_y if int(a[2]) == 1 else 0.0
	var yb := el_y if int(b[2]) == 1 else 0.0
	var da := int(a[1])
	var db := int(b[1])
	if posmod(da + 8, 16) == posmod(db, 16):
		pts.append(pb)
		ys.append(yb)
		return pa.distance_to(pb)
	# A curve: the circular arc's cubic between the ends' tangents.
	var ta := -rail_vec(da)
	var tb := rail_vec(db)
	var chord := pa.distance_to(pb)
	var turn := absf(ta.angle_to(tb))
	var k := chord / 3.0
	if turn > 0.01:
		k = chord * (4.0 / 3.0) * tan(turn / 4.0) / (2.0 * sin(turn / 2.0))
	var c1 := pa + ta * k
	var c2 := pb - tb * k
	var prev := pa
	var length := 0.0
	for i in range(1, CURVE_STEPS + 1):
		var t := float(i) / CURVE_STEPS
		var u := 1.0 - t
		var p := pa * (u * u * u) + c1 * (3.0 * u * u * t) + c2 * (3.0 * u * t * t) + pb * (t * t * t)
		pts.append(p)
		ys.append(lerpf(ya, yb, t))
		length += prev.distance_to(p)
		prev = p
	return length


## The rail joined at end `out` ([pos, outward dir, layer]) of rail `from`: [key, its end there, its
## other end], or []. Where several are, the one going on the most nearly straight.
static func _next(world, out: Array, from: Variant, cache: Dictionary, used: Dictionary) -> Array:
	var back := posmod(int(out[1]) + 8, 16)
	var best: Array = []
	var best_turn := INF
	for j: Array in _joined(world, out[0], int(out[2]), cache, used):
		if j[0] == from or int(j[1][1]) != back:
			continue
		var turn := absf(rail_vec(int(out[1])).angle_to(rail_vec(int(j[2][1]))))
		if turn < best_turn - 0.001:
			best_turn = turn
			best = [j[0], j[1], j[2]]
	return best


static func _joint_key(at: Vector2, layer: int) -> String:
	return "%d,%d,%d" % [roundi(at.x * 2.0), roundi(at.y * 2.0), layer]


## The real rails with an end at `at` on `layer`: [[key, that end, its other end, its position], ...].
## The chunks round it (LOOK) are read once each into `cache`'s joints; `used` gets them.
static func _joined(world, at: Vector2, layer: int, cache: Dictionary, used: Dictionary) -> Array:
	if not cache.has("joints"):
		cache["joints"] = {}
		cache["read"] = {}
	var joints: Dictionary = cache["joints"]
	var read: Dictionary = cache["read"]
	var c0 := WorldMirror.chunk_of(at - Vector2(LOOK, LOOK))
	var c1 := WorldMirror.chunk_of(at + Vector2(LOOK, LOOK))
	for cy in range(c0.y, c1.y + 1):
		for cx in range(c0.x, c1.x + 1):
			var c := Vector2i(cx, cy)
			used[c] = true
			if not read.has(c):
				read[c] = true
				_read_chunk(world, c, joints)
	return joints.get(_joint_key(at, layer), [])


static func _read_chunk(world, c: Vector2i, joints: Dictionary) -> void:
	var cv = world.chunks.get(c)
	if cv == null:
		return
	for r in cv.entities.values():
		var rec: WorldMirror.Rec = r
		var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
		if proto == null or not RailBlocks.ALL_RAILS.has(proto.type):
			continue
		var ends := RailBlocks._ends_for(proto.type, rec.dir, rec.pos)
		if ends.size() != 2:
			continue
		for i in 2:
			var k := _joint_key(ends[i][0], int(ends[i][2]))
			if not joints.has(k):
				joints[k] = []
			(joints[k] as Array).append([rec.key, ends[i], ends[1 - i], rec.pos])
