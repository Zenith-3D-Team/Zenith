extends RefCounted
## Rail signal & train stop attachment snapping, tile outlines, and hybrid signal block overlays
## (C1): straight/simple rail runs compute blocks client-side with zero bridge traffic; junctions
## and crossings query the bridge (`rblk`) and cache results per rail chunk revision.

const RailPlanner := preload("res://scripts/player/rail_planner.gd")
const CursorOverlay := preload("res://scripts/player/cursor_overlay.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

## --rail-signal-blocks=off: disable signal-block segment overlays and bridge `rblk` queries.
static var enabled := not (Switches.has("--rail-signal-blocks=off"))
## (rel-031-fix3) Each query starts with one already-answered rail of every cached block id in view
## (an anchor); a reply giving an anchor another id renames every cached rail of the old id, so one
## block asked about in two queries stays one id. --rblk-anchors=off: no anchors, ids as replied.
static var anchors_on := not (Switches.has("--rblk-anchors=off"))
## At most this many anchors a batch (the rest is the rails still to ask).
const MAX_ANCHORS := 32

const SIGNAL_TYPES := ["rail-signal", "rail-chain-signal"]
const ATTACHMENT_TYPES := ["rail-signal", "rail-chain-signal", "train-stop"]
const ALL_RAILS := [
	"straight-rail", "half-diagonal-rail", "curved-rail-a", "curved-rail-b",
	"legacy-straight-rail", "legacy-curved-rail",
	"elevated-straight-rail", "elevated-half-diagonal-rail", "elevated-curved-rail-a", "elevated-curved-rail-b",
	"rail-ramp",
]
const STRAIGHT_RAILS := {
	"straight-rail": true,
	"elevated-straight-rail": true,
	"legacy-straight-rail": true,
}
const NON_BLOCKING_TYPES := {
	"resource": true,
	"tile-ghost": true,
	"corpse": true,
	"rail-remnants": true,
	"item-entity": true,
}

const SNAP_RADIUS_SIGNAL := 3.5
const SNAP_RADIUS_STOP := 4.0
const OUTLINE_RADIUS := 16.0
const MAX_OUTLINES := 64
const BLOCK_RADIUS := 24.0
const MAX_QUERY_UNITS := 128
const QUERY_COOLDOWN_MSEC := 300

const SPOT_FILL := Color(0.25, 0.9, 0.35, 0.18)
const SPOT_EDGE := Color(0.25, 0.9, 0.35, 0.85)
const SPOT_ACTIVE_EDGE := Color(0.45, 1.0, 0.55, 0.98)

const BLOCK_COLORS := [
	Color(0.15, 0.92, 0.95, 0.85),
	Color(0.95, 0.88, 0.15, 0.85),
	Color(0.95, 0.25, 0.85, 0.85),
	Color(0.25, 0.55, 1.0, 0.85),
	Color(1.0, 0.55, 0.12, 0.85),
	Color(0.65, 0.35, 1.0, 0.85),
	Color(0.30, 0.95, 0.45, 0.85),
	Color(1.0, 0.45, 0.65, 0.85),
]

## Incremented whenever a bridge `rblk` reply arrives, invalidating highlight cache.
var version := 0
## G2: Interface → "Show rail block visualization" (Factorio's show-rail-block-visualization, on by
## default; player_input.gd sets it from `interface/rail_block_vis`): off, a held signal or stop shows
## no block colours (its spots still do) and no `rblk` is asked. Factorio's always-on block view is
## a script's (LuaPlayer.game_view_settings.show_rail_block_visualisation), not this setting.
var show_blocks := true
var _bridge_cache := {}  # unit -> [block_id, rev_sig]
var _pending_rev := {}  # unit -> rev_sig sent with the query
var _last_query_units: Array = []
var _last_query_rev: Array = []
var _last_query_msec := 0
static var _bp_native: Object = null


static func _native() -> Object:
	if _bp_native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"BlueprintPreviewNative"):
		_bp_native = ClassDB.instantiate(&"BlueprintPreviewNative")
	if _bp_native != null and not bool(_bp_native.call("rail_has_data")):
		_bp_native.call("rail_set_data", RailPlanner.data())
	return _bp_native


func _init() -> void:
	Bridge.message_received.connect(_on_message)


static func is_rail_attachment(proto_type: String) -> bool:
	return ATTACHMENT_TYPES.has(proto_type)


func clear() -> void:
	_bridge_cache.clear()
	_pending_rev.clear()
	_last_query_units = []
	_last_query_rev = []
	_last_query_msec = 0
	version += 1


func _on_message(msg: Dictionary) -> void:
	var t := str(msg.get("t", ""))
	if t == "welcome" or t == "surface":
		clear()
		return
	if t != "rblk":
		return
	var rows: Variant = msg.get("b")
	if not (rows is Array):
		return
	var changed := false
	# (anchors_on) old id -> new id, from rails already answered at this same chunk revision whose
	# reply gives them another id: the same block both times (the bridge's reply is consistent), so
	# every cached rail of the old id takes the new one.
	var rename := {}
	for row in (rows as Array):
		if row is Array and (row as Array).size() >= 2:
			var r_arr: Array = row
			var u := int(r_arr[0])
			var bid := int(r_arr[1])
			var sig: Variant = _pending_rev.get(u, _last_query_rev)
			if anchors_on:
				var had: Variant = _bridge_cache.get(u)
				if had != null and (had as Array)[1] == sig and int((had as Array)[0]) != bid:
					rename[int((had as Array)[0])] = bid
			_bridge_cache[u] = [bid, sig]
			changed = true
	if not rename.is_empty():
		for cu in _bridge_cache:
			var entry: Array = _bridge_cache[cu]
			var old_id := int(entry[0])
			if rename.has(old_id):
				entry[0] = int(rename[old_id])
	if changed:
		version += 1


static func _elevated_y() -> float:
	return 3.0 if ModelLibrary.elevated_old else ModelLibrary.ELEVATED_TRACK


## Lightweight attachment snap without block overlay computation (for drag_build).
func snap_spot(world: WorldMirror, placed: ProtoDB.EntityProto, at: Vector2, build_dir: int, ghost_mode: bool, eprops: Dictionary = {}) -> Dictionary:
	return _compute(world, placed, at, build_dir, ghost_mode, false, eprops)


## Full snap + attachment tile outlines + hybrid signal block overlays (for player_input highlights).
func snap_and_marks(world: WorldMirror, placed: ProtoDB.EntityProto, at: Vector2, build_dir: int, ghost_mode: bool, eprops: Dictionary = {}) -> Dictionary:
	return _compute(world, placed, at, build_dir, ghost_mode, true, eprops)


func _compute(world: WorldMirror, placed: ProtoDB.EntityProto, at: Vector2, build_dir: int, ghost_mode: bool, with_marks: bool, eprops: Dictionary = {}) -> Dictionary:
	if world == null or placed == null or not is_rail_attachment(placed.type):
		return {"snapped": false, "pos": at, "dir": build_dir, "el": 0, "valid": false, "refusal": "", "marks": []}
	var is_stop := placed.type == "train-stop"
	var blocks := with_marks and enabled and show_blocks
	var scan_radius := maxf(OUTLINE_RADIUS, BLOCK_RADIUS if blocks else OUTLINE_RADIUS) + 8.0
	var gathered := _gather_rails_and_signals(world, at, scan_radius, ghost_mode)
	var all_rails: Array = gathered[0]
	var real_rails: Array = gathered[1]
	var real_signals: Array = gathered[2]

	var spots := _collect_spots(world, all_rails, is_stop, ghost_mode, eprops)
	var snap_r := SNAP_RADIUS_STOP if is_stop else SNAP_RADIUS_SIGNAL
	var snap_r_sq := snap_r * snap_r

	var best_free: Dictionary = {}
	var best_free_d := snap_r_sq
	var best_occ: Dictionary = {}
	var best_occ_d := snap_r_sq

	for sp: Dictionary in spots:
		var spos: Vector2 = sp["pos"]
		var d2 := spos.distance_squared_to(at)
		if d2 > snap_r_sq:
			continue
		var status := int(sp["status"])
		if status == 0:
			if best_free.is_empty() or d2 < best_free_d - 0.0001 or (absf(d2 - best_free_d) <= 0.0001 and int(sp["dir"]) == build_dir):
				best_free = sp
				best_free_d = d2
		elif status == 1:
			if best_occ.is_empty() or d2 < best_occ_d:
				best_occ = sp
				best_occ_d = d2

	var snapped := false
	var out_pos := at
	var out_dir := build_dir
	var out_el := 0
	var valid := false
	var refusal := ""
	if not best_occ.is_empty() and (best_free.is_empty() or best_occ_d < best_free_d - 0.0001):
		snapped = true
		out_pos = best_occ["pos"]
		out_dir = int(best_occ["dir"])
		out_el = int(best_occ["el"])
		valid = false
		refusal = "Spot is occupied"
	elif not best_free.is_empty():
		snapped = true
		out_pos = best_free["pos"]
		out_dir = int(best_free["dir"])
		out_el = int(best_free["el"])
		valid = true
	else:
		refusal = "Must be placed next to a rail"

	var marks: Array = []
	if with_marks:
		if blocks:
			marks.append_array(_block_marks(world, real_rails, real_signals, at))
		marks.append_array(_outline_marks(spots, at, is_stop, snapped and valid, out_pos, out_el))

	return {
		"snapped": snapped,
		"pos": out_pos,
		"dir": out_dir,
		"el": out_el,
		"valid": valid,
		"refusal": refusal,
		"marks": marks,
	}


func _gather_rails_and_signals(world: WorldMirror, at: Vector2, radius: float, include_ghosts: bool) -> Array:
	var all_rails: Array = []
	var real_rails: Array = []
	var real_signals: Array = []
	var c_min := WorldMirror.chunk_of(at - Vector2(radius, radius))
	var c_max := WorldMirror.chunk_of(at + Vector2(radius, radius))
	var r_sq := radius * radius
	for cy in range(c_min.y, c_max.y + 1):
		for cx in range(c_min.x, c_max.x + 1):
			var cv = world.chunks.get(Vector2i(cx, cy))
			if cv == null:
				continue
			for r in cv.entities.values():
				var rec: WorldMirror.Rec = r
				if rec.pos.distance_squared_to(at) > r_sq:
					continue
				var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
				if proto == null:
					continue
				var is_ghost := proto.type == "entity-ghost"
				var eff_proto: ProtoDB.EntityProto = proto
				if is_ghost:
					if not rec.extra.has("gh"):
						continue
					eff_proto = world.protos.entity(int(rec.extra["gh"]))
					if eff_proto == null:
						continue
				if ALL_RAILS.has(eff_proto.type):
					if not is_ghost:
						real_rails.append([rec, eff_proto])
						all_rails.append([rec, eff_proto])
					elif include_ghosts:
						all_rails.append([rec, eff_proto])
				elif not is_ghost and SIGNAL_TYPES.has(eff_proto.type):
					real_signals.append(rec)
	return [all_rails, real_rails, real_signals]


func _collect_spots(world: WorldMirror, rails: Array, is_stop: bool, ghost_mode: bool, eprops: Dictionary = {}) -> Array:
	var nat := _native()
	if nat == null:
		return []
	var cands: Array = nat.call("rail_collect_spot_candidates", rails, is_stop)
	var out: Array = []
	for cand in cands:
		var ca: Array = cand
		var spos: Vector2 = ca[0]
		var sdir := int(ca[1])
		var el := int(ca[2])
		var st := _spot_status(world, spos, is_stop, el, ghost_mode, eprops)
		out.append({"pos": spos, "dir": sdir, "el": el, "status": st})
	return out


## Returns [[end_pos: Vector2, end_dir: int, layer: int (0 ground, 1 elevated)], ...].
static func _ends_for(rail_type: String, dir: int, pos: Vector2) -> Array:
	var nat := _native()
	return nat.call("rail_ends_for", rail_type, dir, pos) if nat != null else []


static func _solid_rect(proto: ProtoDB.EntityProto, pos: Vector2, dir: int, eprops: Dictionary) -> Rect2:
	var ep: Variant = eprops.get(proto.id)
	if ep is Dictionary:
		var x: Variant = (ep as Dictionary).get("x")
		if x is Dictionary:
			var cb: Variant = (x as Dictionary).get("cb")
			if cb is Array and (cb as Array).size() == 4:
				var cba: Array = cb
				return WorldMirror.box_rect(Vector2(float(cba[0]), float(cba[1])), Vector2(float(cba[2]), float(cba[3])), pos, dir)
	return WorldMirror.selection_rect(proto, pos, dir)


static func _ramp_blocks_spot(r: WorldMirror.Rec, spos: Vector2, half: Vector2) -> bool:
	var nat := _native()
	return bool(nat.call("rail_ramp_blocks_spot", r.pos, r.dir, spos, half)) if nat != null else false


func _spot_status(world: WorldMirror, spos: Vector2, is_stop: bool, el: int, ghost_mode: bool, eprops: Dictionary = {}) -> int:
	var half := Vector2(0.95, 0.95) if is_stop else Vector2(0.45, 0.45)
	var box := Rect2(spos - half, half * 2.0)
	if el == 0:
		for ty in range(floori(box.position.y), floori(box.end.y - 0.0001) + 1):
			for tx in range(floori(box.position.x), floori(box.end.x - 0.0001) + 1):
				var tid := world.tile_at(tx, ty)
				if tid >= 0 and (world.protos.is_water(tid) or world.protos.is_void(tid)):
					return 2
	for r: WorldMirror.Rec in world.entities_overlapping(box):
		var op: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
		if op == null or NON_BLOCKING_TYPES.has(op.type):
			continue
		if op.type == "entity-ghost":
			if not ghost_mode or not r.extra.has("gh"):
				continue
			var gp: ProtoDB.EntityProto = world.protos.entity(int(r.extra["gh"]))
			if gp == null:
				continue
			var g_el := 1 if r.extra.has("el") or gp.type.begins_with("elevated-") else 0
			if g_el == el:
				if (not is_stop and SIGNAL_TYPES.has(gp.type)) or (is_stop and gp.type == "train-stop"):
					if r.pos.distance_squared_to(spos) < 0.04:
						return 1
					if _solid_rect(gp, r.pos, r.dir, eprops).intersects(box):
						return 2
			continue
		if op.type == "rail-ramp":
			if _ramp_blocks_spot(r, spos, half):
				return 2
			continue
		var other_el := 1 if r.extra.has("el") or op.type.begins_with("elevated-") else 0
		if other_el != el:
			continue
		if ALL_RAILS.has(op.type):
			# Factorio 2.1 rails have a 3.4 x 1.6 selection_rect that overhangs adjacent signal/stop tiles.
			# Only block if the rail's actual track footprint overlaps the spot (never its adjacent spots).
			if STRAIGHT_RAILS.has(op.type) and posmod(r.dir, 4) == 0:
				if WorldMirror.box_rect(Vector2(-0.7, -0.99), Vector2(0.7, 0.99), r.pos, r.dir).intersects(box):
					return 2
			elif r.pos.distance_squared_to(spos) < 0.81:
				return 2
			continue
		if (not is_stop and SIGNAL_TYPES.has(op.type)) or (is_stop and op.type == "train-stop"):
			if r.pos.distance_squared_to(spos) < 0.04:
				return 1
			if _solid_rect(op, r.pos, r.dir, eprops).intersects(box):
				return 2
			continue
		if _solid_rect(op, r.pos, r.dir, eprops).intersects(box):
			return 2
	return 0


func _outline_marks(spots: Array, at: Vector2, is_stop: bool, has_active: bool, active_pos: Vector2, active_el: int) -> Array:
	var nat := _native()
	return nat.call("rail_outline_marks", spots, at, is_stop, has_active, active_pos, active_el, _elevated_y()) if nat != null else []


func _block_marks(world: WorldMirror, real_rails: Array, real_signals: Array, at: Vector2) -> Array:
	if real_rails.is_empty():
		return []
	var nat := _native()
	if nat == null:
		return []
	var now := Time.get_ticks_msec()
	var res: Dictionary = nat.call("rail_solve_blocks", world, real_rails, real_signals, at, _elevated_y(),
		anchors_on, _bridge_cache, _last_query_units, _last_query_rev, _last_query_msec, now)
	var batch: Array = res.get("send_batch", [])
	if not batch.is_empty():
		var sig: Array = res.get("chunk_rev_sig", [])
		for u in batch:
			_pending_rev[int(u)] = sig
		_last_query_units = batch
		_last_query_rev = sig
		_last_query_msec = now
		Bridge.send({"t": "rblk", "u": batch})
	return res.get("marks", [])
