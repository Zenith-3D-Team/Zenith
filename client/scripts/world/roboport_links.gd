extends RefCounted
## Which roboports are linked into one logistic network (H14), for the lines Factorio draws between
## them while a roboport is hovered or held. A hovered roboport's links come from the game itself
## (`hinfo` `rn`, LuaLogisticCell.neighbours); for the rest (the held one's preview and the others
## round it) Factorio's rule stands in: two roboports join when their logistic squares meet, each
## square reaching its logistic radius (`eprops` `lr`) and the other's connection distance (the same,
## for every roboport in the game). Roboports are kept per chunk as the world's chunks change.

const WorldMirror := preload("res://scripts/world/world.gd")
const Switches := preload("res://scripts/switches.gd")
const CursorOverlay := preload("res://scripts/player/cursor_overlay.gd")

## Q2/Q3: `--roboport-coverage=own` keeps the old single-roboport coverage area instead of
## drawing the hovered network's unioned coverage or all nearby roboports while placing.
static var coverage_own := Switches.value("--roboport-coverage") == "own"
## Q2/Q3: the union's border (Factorio outlines the network's logistic and construction areas as
## well as tinting them); `--roboport-coverage-edge=off` = the tint alone, as before; `thin` /
## `own` = the old 0.2-tile border at the fill plane (`AREA_LIFT` / `AREA_PRIORITY`).
static var coverage_edge := Switches.value("--roboport-coverage-edge", "on") != "off"
static var coverage_edge_thin := _is_thin_edge(Switches.value("--roboport-coverage-edge", "on"))
## The border's width (tiles): widened for zoomed-out readability (`thin`/`own` keeps 0.2).
const COVERAGE_EDGE_W := 0.35
const COVERAGE_EDGE_W_THIN := 0.2


## `--chest-coverage=off`: hovering a logistic chest shows no coverage.
static var chest_coverage := Switches.on("--chest-coverage")


static func _is_thin_edge(mode: String) -> bool:
	return mode == "thin" or mode == "own"


## Re-reads `--roboport-coverage-edge` from `Switches` (used by headless tests).
static func refresh_switches() -> void:
	var mode := Switches.value("--roboport-coverage-edge", "on")
	coverage_edge = mode != "off"
	coverage_edge_thin = _is_thin_edge(mode)

var world: WorldMirror
## The held roboport's links are looked for this far from it (tiles).
var reach := 160.0
## proto id -> logistic radius (tiles), for roboport prototypes; set by the owner from `eprops`.
var radius_of := func(_proto_id: int) -> float: return 25.0
## proto id -> construction radius (tiles), for roboport prototypes; set by the owner from `eprops`.
var construction_radius_of: Callable = func(_proto_id: int) -> float: return 55.0
## Incremented whenever `_ports` changes, so highlight caches refresh immediately.
var version: int = 0

var _ports := {}  # chunk -> [[position (tiles), proto id, unit], ...]
var _proto_ids := {}  # unique roboport proto_id -> true
var _robo_protos_ver := -1
var _robo_protos := {}  # proto_id -> true (cached per world.protos.version)
var _flat_pos := PackedVector2Array()
var _flat_lr := PackedFloat32Array()
var _flat_cr := PackedFloat32Array()
var _flat_units := PackedInt32Array()
var _flat_version := -1
var _flat_port_count := -1
var _flat_radii_sig := ""

var _net_cache := {}  # unit -> {"marks": Array, "line_marks": Array, "tile_buckets": Dictionary}
var _cache_gen := 0
var _cache_version := -1
var _cache_port_count := -1
var _cache_radii_sig := ""
var _cache_edge := true
var _cache_edge_thin := false


func _init(w: WorldMirror) -> void:
	world = w
	if world != null and world.has_signal("entities_changed"):
		world.entities_changed.connect(_on_entities_changed)
		if world.has_signal("world_reset"):
			world.world_reset.connect(clear)
		for c in world.chunks:
			_on_entities_changed(c)


func clear() -> void:
	_ports.clear()
	_proto_ids.clear()
	_robo_protos_ver = -1
	_robo_protos.clear()
	_flat_pos = PackedVector2Array()
	_flat_lr = PackedFloat32Array()
	_flat_cr = PackedFloat32Array()
	_flat_units = PackedInt32Array()
	_flat_version = -1
	_flat_port_count = -1
	_flat_radii_sig = ""
	_net_cache.clear()
	_cache_gen += 1
	version += 1


static func _port_less(a: Array, b: Array) -> bool:
	var ua := int(a[2])
	var ub := int(b[2])
	if ua != ub:
		return ua < ub
	var pa: Vector2 = a[0]
	var pb: Vector2 = b[0]
	if pa.x != pb.x:
		return pa.x < pb.x
	if pa.y != pb.y:
		return pa.y < pb.y
	return int(a[1]) < int(b[1])


func _sync_robo_protos() -> void:
	if world == null or world.protos == null:
		return
	var ver := int(world.protos.version)
	if ver == _robo_protos_ver:
		return
	_robo_protos_ver = ver
	_robo_protos.clear()
	for pid_v: Variant in world.protos.entities:
		var ep: Object = world.protos.entities[pid_v]
		if ep != null and str(ep.get("type")) == "roboport":
			_robo_protos[int(pid_v)] = true


func _on_entities_changed(c: Vector2i) -> void:
	var cv: Variant = world.chunks.get(c)
	if cv == null:
		if _ports.erase(c):
			version += 1
		return
	var list: Array = []
	if CursorOverlay.spike_cap:
		_sync_robo_protos()
		if not _robo_protos.is_empty():
			for rec in cv.entities.values():
				if _robo_protos.has(rec.proto_id):
					list.append([rec.pos, rec.proto_id, rec.unit])
					_proto_ids[rec.proto_id] = true
		if list.is_empty():
			if _ports.erase(c):
				version += 1
			return
		if list.size() > 1:
			list.sort_custom(Callable(self, "_port_less"))
		var prev: Variant = _ports.get(c)
		if prev is Array and (prev as Array) == list:
			return
		_ports[c] = list
		version += 1
		return
	for rec in cv.entities.values():
		# (Looked up each time: prototype ids change with the game, and the table is cleared in place.)
		var proto = world.protos.entity(rec.proto_id)
		if proto != null and proto.type == "roboport":
			list.append([rec.pos, rec.proto_id, rec.unit])
			_proto_ids[rec.proto_id] = true
	if list.is_empty():
		if _ports.erase(c):
			version += 1
	else:
		_ports[c] = list
		version += 1


## Whether roboports at `a` and `b` with logistic radii `ra` and `rb` are linked: their squares meet.
static func linked(a: Vector2, ra: float, b: Vector2, rb: float) -> bool:
	var d := (a - b).abs()
	return d.x <= ra + rb and d.y <= ra + rb


## The roboports within `distance` of `at`: [[position, radius, unit], ...].
func near(at: Vector2, distance: float) -> Array:
	var out: Array = []
	var lo := Vector2i(floori((at.x - distance) / WorldMirror.CHUNK), floori((at.y - distance) / WorldMirror.CHUNK))
	var hi := Vector2i(floori((at.x + distance) / WorldMirror.CHUNK), floori((at.y + distance) / WorldMirror.CHUNK))
	for cx in range(lo.x, hi.x + 1):
		for cy in range(lo.y, hi.y + 1):
			for p in _ports.get(Vector2i(cx, cy), []):
				if (p[0] as Vector2).distance_to(at) <= distance:
					out.append([p[0], float(radius_of.call(int(p[1]))), int(p[2])])
	return out


## Q3: every roboport in `_ports` within `distance` of `at`: [[pos, lr, cr, unit], ...].
func all_ports_near(at: Vector2, distance := -1.0) -> Array:
	var dist := reach if distance < 0.0 else distance
	var out: Array = []
	var lo := Vector2i(floori((at.x - dist) / WorldMirror.CHUNK), floori((at.y - dist) / WorldMirror.CHUNK))
	var hi := Vector2i(floori((at.x + dist) / WorldMirror.CHUNK), floori((at.y + dist) / WorldMirror.CHUNK))
	for cx in range(lo.x, hi.x + 1):
		for cy in range(lo.y, hi.y + 1):
			for p in _ports.get(Vector2i(cx, cy), []):
				var ppos: Vector2 = p[0]
				if ppos.distance_to(at) <= dist:
					var pid := int(p[1])
					out.append([ppos, float(radius_of.call(pid)), float(construction_radius_of.call(pid)), int(p[2])])
	return out


func _total_port_count() -> int:
	var n := 0
	for list in _ports.values():
		n += (list as Array).size()
	return n


func _radii_signature() -> String:
	if _proto_ids.is_empty():
		return "0:%.3f:%.3f" % [float(radius_of.call(0)), float(construction_radius_of.call(0))]
	var parts := PackedStringArray()
	var keys := _proto_ids.keys()
	keys.sort()
	for pid_v in keys:
		var pid := int(pid_v)
		parts.append("%d:%.3f:%.3f" % [pid, float(radius_of.call(pid)), float(construction_radius_of.call(pid))])
	return "|".join(parts)


func _ensure_flat() -> void:
	var count := _total_port_count()
	var rsig := _radii_signature()
	if _flat_version == version and _flat_port_count == count and _flat_radii_sig == rsig:
		return
	_flat_version = version
	_flat_port_count = count
	_flat_radii_sig = rsig
	var pos := PackedVector2Array()
	var lr := PackedFloat32Array()
	var cr := PackedFloat32Array()
	var units := PackedInt32Array()
	pos.resize(count)
	lr.resize(count)
	cr.resize(count)
	units.resize(count)
	var proto_lr := {}
	var proto_cr := {}
	var idx := 0
	for list in _ports.values():
		for p in (list as Array):
			var pid := int(p[1])
			if not proto_lr.has(pid):
				_proto_ids[pid] = true
				proto_lr[pid] = float(radius_of.call(pid))
				proto_cr[pid] = float(construction_radius_of.call(pid))
			pos[idx] = p[0]
			lr[idx] = float(proto_lr[pid])
			cr[idx] = float(proto_cr[pid])
			units[idx] = int(p[2])
			idx += 1
	_flat_pos = pos
	_flat_lr = lr
	_flat_cr = cr
	_flat_units = units


func _ensure_cache_fresh() -> void:
	var count := _total_port_count()
	var rsig := _radii_signature()
	if _cache_version == version and _cache_port_count == count and _cache_radii_sig == rsig \
			and _cache_edge == coverage_edge and _cache_edge_thin == coverage_edge_thin:
		return
	_net_cache.clear()
	_cache_gen += 1
	_cache_version = version
	_cache_port_count = count
	_cache_radii_sig = rsig
	_cache_edge = coverage_edge
	_cache_edge_thin = coverage_edge_thin


static func _to_packed_vec2(from_game: Variant) -> PackedVector2Array:
	var out := PackedVector2Array()
	if not (from_game is Array):
		return out
	for v in (from_game as Array):
		if v is Vector2:
			out.append(v as Vector2)
	return out


static func _tile_buckets_for(positions: PackedVector2Array) -> Dictionary:
	var buckets := {}
	for p in positions:
		var cell := Vector2i(roundi(p.x), roundi(p.y))
		var arr: Array = buckets.get(cell, [])
		if arr.is_empty():
			buckets[cell] = arr
		arr.append(p)
	return buckets


static func _has_port_near(buckets: Dictionary, gp: Vector2) -> bool:
	var base := Vector2i(roundi(gp.x), roundi(gp.y))
	for dx in range(-1, 2):
		for dy in range(-1, 2):
			var arr: Variant = buckets.get(base + Vector2i(dx, dy))
			if arr is Array:
				for p: Vector2 in (arr as Array):
					if p.distance_squared_to(gp) < 0.25:
						return true
	return false


func _coverage_marks_from_packed(pos_arr: PackedVector2Array, lr_arr: PackedFloat32Array, cr_arr: PackedFloat32Array,
		cache_tag := "") -> Array:
	var w := COVERAGE_EDGE_W_THIN if coverage_edge_thin else COVERAGE_EDGE_W
	var cov: Dictionary = CursorOverlay._native().call("roboport_coverage", pos_arr, lr_arr, cr_arr, coverage_edge, w)
	var con_only: Array = cov.get("con_only", [])
	var log_union: Array = cov.get("log_union", [])
	var out: Array = []
	if not con_only.is_empty():
		out.append(CursorOverlay.cover(con_only, CursorOverlay.CONSTRUCTION_FILL, false,
			cache_tag + ":con" if cache_tag != "" else ""))
	if not log_union.is_empty():
		out.append(CursorOverlay.cover(log_union, CursorOverlay.LOGISTIC_FILL, false,
			cache_tag + ":log" if cache_tag != "" else ""))
	if coverage_edge:
		var raised := not coverage_edge_thin
		var con_edge: Array = cov.get("con_edge", [])
		if not con_edge.is_empty():
			out.append(CursorOverlay.cover(con_edge, CursorOverlay.CONSTRUCTION_EDGE, raised,
				cache_tag + ":con_e" if cache_tag != "" else ""))
		var log_edge: Array = cov.get("log_edge", [])
		if not log_edge.is_empty():
			out.append(CursorOverlay.cover(log_edge, CursorOverlay.LOGISTIC_EDGE, raised,
				cache_tag + ":log_e" if cache_tag != "" else ""))
	return out


## Q2: cached component lookup + coverage/link marks for a hovered roboport or ghost.
## Returns {"marks": Array, "line_marks": Array}.
func hover_network(unit: int, at: Vector2, lr: float, from_game: Variant = [], cr := -1.0) -> Dictionary:
	_ensure_cache_fresh()
	if unit > 0 and _net_cache.has(unit):
		var entry: Dictionary = _net_cache[unit]
		if from_game is Array and not (from_game as Array).is_empty():
			var buckets: Dictionary = entry["tile_buckets"]
			var extra_lines: Array = []
			for gp_v in (from_game as Array):
				if gp_v is Vector2:
					var gp: Vector2 = gp_v
					if not _has_port_near(buckets, gp):
						extra_lines.append(CursorOverlay.line(at, gp))
			if not extra_lines.is_empty():
				var combined: Array = (entry["line_marks"] as Array).duplicate()
				combined.append_array(extra_lines)
				return {"marks": entry["marks"], "line_marks": combined}
		return entry

	_ensure_flat()
	var default_cr := float(construction_radius_of.call(0))
	var res: Dictionary = CursorOverlay._native().call("roboport_network",
		_flat_pos, _flat_lr, _flat_cr, _flat_units,
		unit, at, lr, cr, default_cr, _to_packed_vec2(from_game))
	var port_pos: PackedVector2Array = res["port_pos"]
	var port_lr: PackedFloat32Array = res["port_lr"]
	var port_cr: PackedFloat32Array = res["port_cr"]
	var port_units: PackedInt32Array = res["port_units"]
	var line_pts: PackedVector2Array = res["line_pts"]
	var tag := "rp:%d:%d" % [_cache_gen, unit] if unit > 0 else "rp:%d:0:%d:%d" % [_cache_gen, roundi(at.x * 256.0), roundi(at.y * 256.0)]
	var marks := _coverage_marks_from_packed(port_pos, port_lr, port_cr, tag)
	var line_marks: Array = []
	var ln := line_pts.size()
	for i in range(0, ln, 2):
		line_marks.append(CursorOverlay.line(line_pts[i], line_pts[i + 1]))
	var built := {"marks": marks, "line_marks": line_marks, "tile_buckets": _tile_buckets_for(port_pos)}
	if unit > 0:
		for pu in port_units:
			if pu > 0:
				_net_cache[pu] = built
	return built


## The marks of the network a hovered logistic chest is in: the same as hovering the first of the
## roboports `from_game` (its `hinfo` `rn`, the nearest first) that is loaded here. None without one.
func hover_chest(from_game: Variant) -> Dictionary:
	if from_game is Array:
		for gp in from_game:
			var found := all_ports_near(gp, 0.5) if gp is Vector2 else []
			if not found.is_empty():
				var p: Array = found[0]
				return hover_network(int(p[3]), p[0], float(p[1]), from_game, float(p[2]))
	return {"marks": [], "line_marks": []}


## Q2: BFS over `_ports` starting from the hovered roboport (plus any matching ports at `from_game`
## `rn` positions), expanding along `linked()`. Returns {"ports": [[pos, lr, cr, unit], ...],
## "lines": [[posA, posB], ...]} with deduplicated links across the whole logistic network.
func network_of(unit: int, at: Vector2, lr: float, from_game: Variant = [], cr := -1.0) -> Dictionary:
	_ensure_flat()
	var default_cr := float(construction_radius_of.call(0))
	var res: Dictionary = CursorOverlay._native().call("roboport_network",
		_flat_pos, _flat_lr, _flat_cr, _flat_units,
		unit, at, lr, cr, default_cr, _to_packed_vec2(from_game))
	var port_pos: PackedVector2Array = res["port_pos"]
	var port_lr: PackedFloat32Array = res["port_lr"]
	var port_cr: PackedFloat32Array = res["port_cr"]
	var port_units: PackedInt32Array = res["port_units"]
	var line_pts: PackedVector2Array = res["line_pts"]
	var ports: Array = []
	ports.resize(port_pos.size())
	for i in port_pos.size():
		ports[i] = [port_pos[i], float(port_lr[i]), float(port_cr[i]), int(port_units[i])]
	var lines: Array = []
	var ln := line_pts.size()
	for i in range(0, ln, 2):
		lines.append([line_pts[i], line_pts[i + 1]])
	return {"ports": ports, "lines": lines}


## Q2/Q3: non-overlapping construction (green) and logistic (orange) coverage marks for `ports`
## (each `[pos, lr, cr, unit]`) plus optional `extra_port` (the held roboport). Logistic coverage
## is subtracted from construction coverage so green fill never muddies orange fill; each union's
## border on top (`coverage_edge`).
func coverage_marks(ports: Array, extra_port: Array = []) -> Array:
	var count := ports.size() + (0 if extra_port.is_empty() else 1)
	var pos_arr := PackedVector2Array()
	var lr_arr := PackedFloat32Array()
	var cr_arr := PackedFloat32Array()
	pos_arr.resize(count)
	lr_arr.resize(count)
	cr_arr.resize(count)
	var idx := 0
	for entry in ports:
		if not (entry is Array) or (entry as Array).size() < 3:
			continue
		var p: Array = entry
		pos_arr[idx] = p[0]
		lr_arr[idx] = float(p[1])
		cr_arr[idx] = float(p[2])
		idx += 1
	if not extra_port.is_empty() and extra_port.size() >= 3:
		pos_arr[idx] = extra_port[0]
		lr_arr[idx] = float(extra_port[1])
		cr_arr[idx] = float(extra_port[2])
		idx += 1
	if idx < count:
		pos_arr.resize(idx)
		lr_arr.resize(idx)
		cr_arr.resize(idx)
	return _coverage_marks_from_packed(pos_arr, lr_arr, cr_arr)


## The lines Factorio shows while a roboport of logistic radius `radius` is held at `at`: every link
## between the roboports round it, and the ones the held roboport would make there. [[a, b], ...].
func held_lines(at: Vector2, radius: float) -> Array:
	var ports := near(at, reach)
	var out: Array = []
	for i in ports.size():
		var a: Array = ports[i]
		if linked(at, radius, a[0], a[1]):
			out.append([at, a[0]])
		for j in range(i + 1, ports.size()):
			var b: Array = ports[j]
			if linked(a[0], a[1], b[0], b[1]):
				out.append([a[0], b[0]])
	return out


## A hovered roboport's lines: to the roboports the game says it is linked to (`rn`), or, until the
## mod has answered, to the ones the rule links it to.
func hovered_lines(at: Vector2, radius: float, unit: int, from_game: Variant) -> Array:
	var out: Array = []
	if from_game is Array:
		for p in from_game:
			out.append([at, p])
		return out
	for p in near(at, radius * 2.0 + 30.0):
		if int(p[2]) != unit and linked(at, radius, p[0], p[1]):
			out.append([at, p[0]])
	return out
