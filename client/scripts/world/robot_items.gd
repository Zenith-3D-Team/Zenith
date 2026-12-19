extends Node3D
## 3D carried items held by flying worker robots (`logistic-robot`, `construction-robot`), plus
## transient drop-and-shrink animations when cargo is delivered to a chest, machine, or player.
##
## Uses one batched ItemCards node (`belt_base = -3` in item shaders), writing each batch via
## `MoverRecords.native().write_xforms(..., 0)` (with GDScript fallback) so per-frame bob,
## thruster swing, arm reach, and claw grip follow the robot GPU record directly without nodes.

const ProtoDB := preload("res://scripts/world/protos.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const MoverRecords := preload("res://scripts/world/mover_records.gd")
const RobotSwarm := preload("res://scripts/world/robot_swarm.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const Switches := preload("res://scripts/switches.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const WORKER_TYPES := {"logistic-robot": true, "construction-robot": true}
const STRIDE := ItemCards.STRIDE
const MAX_ITEMS := 1500
const BATCH_SLACK := 8
const AABB_EXPAND := 64.0
const LOD_COUNT_1_ENTER := 3500
const LOD_COUNT_1_EXIT := 2800
const LOD_COUNT_1_MAX_PX := 95.0
const DROP_DURATION := 0.28
const DROP_END_Y := 0.45
const MAX_DROPS := 128
## `--robot-items-cull` (off = before: every kind one box over all robots +64, kinds kept for good):
## each kind's MultiMesh box fits its own instances (padded by KIND_PAD, refreshed every
## BOUNDS_REFRESH frames and every frame a drop is shrinking), and a kind unused for FREE_AFTER frames is freed.
const KIND_PAD := 12.0
const BOUNDS_REFRESH := 12
const FREE_AFTER := 1800
const DROP_SPIN_RAD := 1.2


class Batch:
	var slots := PackedInt32Array()
	var yz := PackedFloat32Array()
	var kp := PackedFloat32Array()
	var buf := PackedFloat32Array()
	var count := 0
	var cap := 0
	var uploaded := false
	var bounds := AABB()
	var bounds_age := 0
	var idle := 0


class Drop:
	var item_id := 0
	var start_pos := Vector3.ZERO
	var end_y := DROP_END_Y
	var yaw := 0.0
	var base_scale := 1.0
	var age := 0.0


var protos: ProtoDB:
	set(value):
		protos = value
		if _cards != null:
			_cards.protos = value
var records: MoverRecords
var ui_model = null
var view_led: bool = false
var char_focus := Vector2.ZERO
var mv_skip_idle: bool = Switches.on("--mv-skip-idle")
var cull: bool = Switches.on("--robot-items-cull")
## --robot-items-dress-async=off: dress newly seen carried item kinds synchronously during _rebuild_batches.
static var dress_async := Switches.on("--robot-items-dress-async")
var free_after: int = FREE_AFTER
var enabled: bool = true:
	set(value):
		if enabled == value:
			return
		enabled = value
		_dirty = true
		if not enabled:
			_hide_all_batches()

var _cards: ItemCards = null
var _anchors: Dictionary = {}
var _lib_gen: int = -1
var _batches: Dictionary = {}
var _active_ids: Array[int] = []
var _drop_active_ids: Array[int] = []
var _dressed_seen: Dictionary = {}
var _all_slots := PackedInt32Array()
var _all_count: int = 0
var _mv_settle: int = 0
var _dirty: bool = true
var _seen_cargo_rev: int = -1
var _custom_cargo: Dictionary = {}
var _use_custom_cargo: bool = false
var _lod_count_tier: int = 0
var _lod_active_count: int = -1
var _lod_quality_seen: String = ""
var _epoch: int = -1
var _bounds := AABB(Vector3(-64.0, -32.0, -64.0), Vector3(128.0, 256.0, 128.0))
var _drops: Array[Drop] = []
var _tracked_cargo: Dictionary = {}
var _dropped_units: Dictionary = {}
## _tracked_cargo's units and record slots in its order, and 1 for each not let go yet (MoversNative checks them every frame).
var _tracked_units := PackedInt64Array()
var _tracked_slots := PackedInt32Array()
var _tracked_live := PackedByteArray()
var _movers_native: RefCounted = null


func _ready() -> void:
	_ensure_cards()


func _ensure_cards() -> ItemCards:
	if _cards != null:
		return _cards
	_cards = ItemCards.new()
	_cards.name = "Cards"
	_cards.protos = protos
	_cards.allow_lod = true
	_cards.split_bands = false
	_cards.contact = false
	_cards.casts_shadow = false
	_cards.defer_dress_budget_usec = 1500 if dress_async else 0
	add_child(_cards)
	return _cards


func mark_dirty() -> void:
	_dirty = true


## Overrides the cargo source (used by isolated headless tests).
func set_cargo_map(cargo: Dictionary, rev: int = -1) -> void:
	_custom_cargo = cargo
	_use_custom_cargo = true
	_seen_cargo_rev = rev - 1 if rev >= 0 else -1
	_dirty = true


func clear_cargo_override() -> void:
	_use_custom_cargo = false
	_custom_cargo = {}
	_seen_cargo_rev = -1
	_dirty = true


## Spawns a transient shrinking drop animation from a robot's claw down to destination height.
func spawn_drop(item_id: int, start_pos: Vector3, base_scale: float, start_yaw := 0.0, end_y := DROP_END_Y) -> void:
	if not enabled or item_id <= 0 or protos == null or protos.item_name(item_id) == "":
		return
	while _drops.size() >= MAX_DROPS:
		_drops.pop_front()
	var d := Drop.new()
	d.item_id = item_id
	d.start_pos = start_pos
	d.end_y = end_y
	d.yaw = start_yaw
	d.base_scale = maxf(base_scale, 0.05)
	d.age = 0.0
	_drops.append(d)


func apply_debug_item_settings(rebuild_kinds := false) -> void:
	var cards := _ensure_cards()
	if rebuild_kinds:
		cards.reset()
		_epoch = cards.epoch
		_dressed_seen.clear()
		_lod_quality_seen = ""
		_dirty = true
	_update_lods(cards)


func count() -> int:
	return _all_count


func drop_count() -> int:
	return _drops.size()


func reset() -> void:
	_dirty = true
	_seen_cargo_rev = -1
	_all_count = 0
	_mv_settle = 0
	_all_slots.resize(0)
	_active_ids.clear()
	_drop_active_ids.clear()
	_batches.clear()
	_anchors.clear()
	_dressed_seen.clear()
	_drops.clear()
	_tracked_cargo.clear()
	_dropped_units.clear()
	_clear_tracked_packed()
	_lib_gen = -1
	_lod_count_tier = 0
	_lod_active_count = -1
	_lod_quality_seen = ""
	if _cards != null:
		_cards.reset()
		_epoch = _cards.epoch


func draw(delta: float, movers_dict: Dictionary) -> void:
	if not enabled:
		return
	if records == null or protos == null:
		return
	var tp := Time.get_ticks_usec()
	var cards := _ensure_cards()
	cards.protos = protos
	cards.begin()
	Probing.add("ri_begin", tp)
	tp = Time.get_ticks_usec()
	if _epoch != cards.epoch:
		_epoch = cards.epoch
		_dressed_seen.clear()
		_lod_quality_seen = ""
		_lod_count_tier = 0
		_lod_active_count = -1
		_dirty = true
	if _lib_gen != ModelLibrary.generation:
		_lib_gen = ModelLibrary.generation
		_anchors.clear()
		_dirty = true
	if not _dirty:
		for item_id in _active_ids:
			if cards.dressed(item_id) != bool(_dressed_seen.get(item_id, false)):
				_dirty = true
				break
	_step_drops(delta)
	var cur_rev := _current_cargo_rev()
	if cur_rev != _seen_cargo_rev:
		_dirty = true
	var drops_by_id := _group_drops()
	var updated_ids: Dictionary = {}
	Probing.add("ri_pre", tp)
	tp = Time.get_ticks_usec()
	if _dirty:
		_rebuild_batches(movers_dict, cur_rev, cards, drops_by_id, updated_ids)
		Probing.add("ri_rebuild", tp)
	elif not _active_ids.is_empty():
		_update_active_batches(cards, drops_by_id, updated_ids)
		Probing.add("ri_update", tp)
	tp = Time.get_ticks_usec()
	_sync_drops(cards, drops_by_id, updated_ids)
	if not _active_ids.is_empty() or not _drop_active_ids.is_empty():
		_update_lods(cards)
	_sweep_idle(cards)
	Probing.add("ri_lods", tp)


func _hide_all_batches() -> void:
	if _cards != null:
		for item_id in _active_ids:
			_cards.hide_robot_kind(item_id)
		for item_id in _drop_active_ids:
			if not _active_ids.has(item_id):
				_cards.hide_robot_kind(item_id)
	_active_ids.clear()
	_drop_active_ids.clear()
	_drops.clear()
	_tracked_cargo.clear()
	_dropped_units.clear()
	_clear_tracked_packed()
	_all_count = 0
	_mv_settle = 0
	_lod_active_count = 0


func _current_cargo_rev() -> int:
	if _use_custom_cargo:
		return _seen_cargo_rev if not _dirty else _seen_cargo_rev + 1
	if ui_model != null:
		var rev_v: Variant = ui_model.get("robot_cargo_rev")
		if rev_v != null:
			return int(rev_v)
	return 0


func _current_cargo_map() -> Dictionary:
	if _use_custom_cargo:
		return _custom_cargo
	if ui_model != null:
		var rc_v: Variant = ui_model.get("robot_cargo")
		if rc_v is Dictionary:
			return rc_v as Dictionary
	return {}


## Packs robot arm/claw anchor parameters into (pack_yz, pack_kp) floats for shader `robot_item_place`.
static func pack_anchor(grip_y: float, grip_z: float, pivot_y: float, item_scale: float, is_con: bool) -> Dictionary:
	var qi_y := clampi(roundi((grip_y + 2.0) * 256.0), 0, 1023)
	var qi_z := clampi(roundi((grip_z + 2.0) * 256.0), 0, 2047)
	var qi_piv := clampi(roundi((pivot_y + 1.0) * 256.0), 0, 1023)
	var qi_scale := clampi(roundi(item_scale * 512.0), 1, 2047)
	var kind_bit := 1 if is_con else 0
	return {
		"pack_yz": float(qi_y * 2048 + qi_z),
		"pack_kp": float(kind_bit * 2097152 + qi_piv * 2048 + qi_scale),
		"grip_y": grip_y,
		"grip_z": grip_z,
		"pivot_y": pivot_y,
		"scale": item_scale,
		"is_con": is_con,
	}


static func _pack_yz(grip_y: float, grip_z: float) -> float:
	var qi_y := clampi(roundi((grip_y + 2.0) * 256.0), 0, 1023)
	var qi_z := clampi(roundi((grip_z + 2.0) * 256.0), 0, 2047)
	return float(qi_y * 2048 + qi_z)


## Computes local held-item anchor from the active model pack's robot mesh + animated limb bounds.
static func compute_anchor_for(proto_name: String) -> Dictionary:
	var is_con := proto_name.find("construction") >= 0
	var want_part := "arms" if is_con else "thrusters"
	var body_mesh := ModelLibrary.mesh_for(proto_name)
	var body_box := body_mesh.get_aabb() if body_mesh != null else AABB()
	var part_box := AABB()
	var pivot_y := 0.35 if not is_con else 0.30
	var found_part := false
	for part: ModelLibrary.AnimPart in ModelLibrary.parts_for(proto_name):
		if part.kind == want_part:
			pivot_y = part.pivot.origin.y
			if part.mesh != null:
				part_box = part.mesh.get_aabb()
			found_part = true
			break
	if not found_part and body_box.has_volume():
		pivot_y = body_box.position.y + body_box.size.y * 0.45
	var grip_y := 0.04
	var grip_z := 0.0
	if is_con:
		if part_box.has_volume():
			grip_y = clampf(part_box.position.y + minf(part_box.size.y * 0.14, 0.06), -0.05, pivot_y - 0.12)
			var z_far := part_box.position.z if absf(part_box.position.z) >= absf(part_box.end.z) else part_box.end.z
			grip_z = clampf(z_far * 0.75, -0.45, 0.45)
		elif body_box.has_volume():
			grip_y = clampf(body_box.position.y - 0.05, 0.0, pivot_y - 0.10)
			grip_z = clampf(body_box.position.z * 0.65, -0.35, 0.35)
	else:
		if part_box.has_volume():
			var body_low := body_box.position.y if body_box.has_volume() else pivot_y
			grip_y = clampf(part_box.position.y + clampf((body_low - part_box.position.y) * 0.12, 0.0, 0.03), -0.05, pivot_y - 0.12)
		elif body_box.has_volume():
			grip_y = clampf(body_box.position.y - 0.10, 0.0, pivot_y - 0.12)
		if body_box.has_volume():
			grip_z = clampf(body_box.get_center().z * 0.25, -0.12, 0.12)
	var item_scale := 1.05
	if body_box.has_volume():
		item_scale = clampf(body_box.size.x * 1.45, 0.95, 1.20)
	return pack_anchor(grip_y, grip_z, pivot_y, item_scale, is_con)


func _anchor_for(proto_name: String) -> Dictionary:
	var cached: Variant = _anchors.get(proto_name)
	if cached is Dictionary:
		return cached as Dictionary
	var a := compute_anchor_for(proto_name)
	_anchors[proto_name] = a
	return a


func _any_active(c_even: float, c_odd: float, inv_rate: float) -> bool:
	return records.batch_any_active(_all_slots, _all_count, c_even, c_odd, inv_rate)


func _write_batch_xforms(slots_arr: PackedInt32Array, cnt: int, buf: PackedFloat32Array,
		c_even: float, c_odd: float, inv_rate: float) -> PackedFloat32Array:
	return records.batch_write_xforms(slots_arr, cnt, buf, c_even, c_odd, inv_rate, 0)


## (lt-main-trim) _tracked_cargo's packed copies emptied.
func _clear_tracked_packed() -> void:
	_tracked_units.resize(0)
	_tracked_slots.resize(0)
	_tracked_live.resize(0)


func _step_drops(delta: float) -> void:
	if _drops.is_empty():
		return
	var kept: Array[Drop] = []
	for d: Drop in _drops:
		d.age += delta
		if d.age < DROP_DURATION:
			kept.append(d)
	_drops = kept


func _group_drops() -> Dictionary:
	var by_id: Dictionary = {}
	for d: Drop in _drops:
		var list_v: Variant = by_id.get(d.item_id)
		var list: Array
		if list_v is Array:
			list = list_v as Array
		else:
			list = []
			by_id[d.item_id] = list
		list.append(d)
	return by_id


func _batch_for(item_id: int) -> Batch:
	if _batches.has(item_id):
		return _batches[item_id] as Batch
	var b := Batch.new()
	_batches[item_id] = b
	return b


func _pack_drops_args(drop_list: Array) -> Array:
	var n := drop_list.size()
	var ages := PackedFloat32Array()
	var starts := PackedVector3Array()
	var end_ys := PackedFloat32Array()
	var yaws := PackedFloat32Array()
	var scales := PackedFloat32Array()
	if n > 0:
		ages.resize(n)
		starts.resize(n)
		end_ys.resize(n)
		yaws.resize(n)
		scales.resize(n)
		for i in n:
			var d: Drop = drop_list[i] as Drop
			ages[i] = d.age
			starts[i] = d.start_pos
			end_ys[i] = d.end_y
			yaws[i] = d.yaw
			scales[i] = d.base_scale
	return [ages, starts, end_ys, yaws, scales]


func _write_drops_into_batch(b: Batch, drop_list: Array) -> void:
	var drop_cnt := drop_list.size()
	var total := b.count + drop_cnt
	if total > b.cap:
		b.cap = maxi(total + BATCH_SLACK, 8)
		b.slots.resize(b.cap)
		b.yz.resize(b.cap)
		b.kp.resize(b.cap)
		b.buf.resize(b.cap * STRIDE)
	if drop_cnt <= 0:
		return
	var nat := MoverRecords.native()
	var args := _pack_drops_args(drop_list)
	if nat != null:
		b.buf = nat.pack_robot_item_drops(b.buf, b.count, args[0], args[1], args[2], args[3], args[4], DROP_DURATION, DROP_SPIN_RAD)
		return
	for i in drop_cnt:
		var d: Drop = drop_list[i] as Drop
		var t := clampf(d.age / DROP_DURATION, 0.0, 1.0)
		var fall := t * t
		var y := lerpf(d.start_pos.y, d.end_y, fall)
		var sc := d.base_scale * maxf(1.0 - fall, 0.001)
		var yaw := d.yaw + t * DROP_SPIN_RAD
		var c := cos(yaw)
		var s := sin(yaw)
		var o := (b.count + i) * STRIDE
		b.buf[o + 0] = c * sc
		b.buf[o + 1] = 0.0
		b.buf[o + 2] = s * sc
		b.buf[o + 3] = d.start_pos.x
		b.buf[o + 4] = 0.0
		b.buf[o + 5] = sc
		b.buf[o + 6] = 0.0
		b.buf[o + 7] = y
		b.buf[o + 8] = -s * sc
		b.buf[o + 9] = 0.0
		b.buf[o + 10] = c * sc
		b.buf[o + 11] = d.start_pos.z
		b.buf[o + 12] = -2.0
		b.buf[o + 13] = 0.0
		b.buf[o + 14] = 0.0
		b.buf[o + 15] = 0.0


func _rebuild_batches(movers_dict: Dictionary, cur_rev: int, cards: ItemCards, drops_by_id: Dictionary, updated_ids: Dictionary) -> void:
	_dirty = false
	_seen_cargo_rev = cur_rev
	var cargo_map := _current_cargo_map()
	var prev_tracked := _tracked_cargo.duplicate()
	var new_tracked: Dictionary = {}
	_clear_tracked_packed()
	for b_v in _batches.values():
		(b_v as Batch).count = 0
	_all_count = 0
	var min_p := Vector3(INF, INF, INF)
	var max_p := Vector3(-INF, -INF, -INF)
	var added := 0
	if not cargo_map.is_empty() and not movers_dict.is_empty():
		for m_v in movers_dict.values():
			if added >= MAX_ITEMS:
				break
			var m = m_v
			if not bool(m.robot) or not WORKER_TYPES.has(m.type) or int(m.slot) < 0:
				continue
			var cargo_v: Variant = cargo_map.get(m.unit)
			if not (cargo_v is Dictionary):
				continue
			var cargo := cargo_v as Dictionary
			var raw_id: Variant = cargo.get("item_id", cargo.get("item", 0))
			var item_id := int(raw_id)
			if item_id <= 0 or protos.item_name(item_id) == "":
				continue
			var ep: ProtoDB.EntityProto = protos.entity(int(m.proto_id))
			var proto_name: String = ep.name if ep != null else str(m.type)
			var anchor := _anchor_for(proto_name)
			var is_dressed := cards.dressed(item_id)
			_dressed_seen[item_id] = is_dressed
			var grip_y := float(anchor["grip_y"])
			var item_scale := float(anchor["scale"])
			if is_dressed and cards.turns(item_id):
				var item_h := minf(cards.pile_step(item_id), 0.45) * item_scale
				grip_y = clampf(grip_y - maxf(item_h - 0.14, 0.0) * 0.55, -0.30, float(anchor["pivot_y"]) - 0.10)
			var yz_val := float(anchor["pack_yz"]) if grip_y == float(anchor["grip_y"]) else _pack_yz(grip_y, float(anchor["grip_z"]))
			var b := _batch_for(item_id)
			var idx := b.count
			if idx >= b.cap:
				b.cap = maxi(idx + BATCH_SLACK, 8)
				b.slots.resize(b.cap)
				b.yz.resize(b.cap)
				b.kp.resize(b.cap)
				b.buf.resize(b.cap * STRIDE)
			b.slots[idx] = int(m.slot)
			b.yz[idx] = yz_val
			b.kp[idx] = float(anchor["pack_kp"])
			b.count = idx + 1
			if _all_count >= _all_slots.size():
				_all_slots.resize(maxi(_all_count + 32, _all_slots.size() * 2))
			_all_slots[_all_count] = int(m.slot)
			_all_count += 1
			added += 1
			var slot_i := int(m.slot)
			if not new_tracked.has(m.unit):
				_tracked_units.push_back(int(m.unit))
				_tracked_slots.push_back(slot_i)
			new_tracked[m.unit] = {"item_id": item_id, "slot": slot_i, "grip_y": grip_y, "scale": item_scale}
			var rpos := records.position(slot_i)
			min_p = min_p.min(rpos)
			max_p = max_p.max(rpos)
	for prev_u in prev_tracked:
		if not movers_dict.has(prev_u):
			continue
		var old_t := prev_tracked[prev_u] as Dictionary
		var old_id := int(old_t["item_id"])
		var new_v: Variant = new_tracked.get(prev_u)
		var new_id := int((new_v as Dictionary)["item_id"]) if new_v is Dictionary else 0
		if old_id > 0 and new_id != old_id:
			if not _dropped_units.has(prev_u):
				var old_slot := int(old_t["slot"])
				var sp := records.position(old_slot) + Vector3(0.0, float(old_t["grip_y"]), 0.0)
				var sy := records.yaw_at(old_slot, records.tick)
				spawn_drop(old_id, sp, float(old_t["scale"]), sy)
			_dropped_units.erase(prev_u)
	for du in _dropped_units.keys():
		if not new_tracked.has(du):
			_dropped_units.erase(du)
	_tracked_cargo = new_tracked
	_tracked_live.resize(_tracked_units.size())
	_tracked_live.fill(1)
	if not _dropped_units.is_empty():
		for i in _tracked_units.size():
			if _dropped_units.has(_tracked_units[i]):
				_tracked_live[i] = 0
	if not _drops.is_empty():
		drops_by_id.clear()
		for d: Drop in _drops:
			var list_v: Variant = drops_by_id.get(d.item_id)
			var list: Array = (list_v as Array) if list_v is Array else []
			list.append(d)
			drops_by_id[d.item_id] = list
			min_p = min_p.min(d.start_pos)
			max_p = max_p.max(d.start_pos)
	if (added > 0 or not _drops.is_empty()) and min_p.x < max_p.x + 1.0:
		_bounds = AABB(
			Vector3(min_p.x - AABB_EXPAND, -32.0, min_p.z - AABB_EXPAND),
			Vector3(max_p.x - min_p.x + AABB_EXPAND * 2.0, 256.0, max_p.z - min_p.z + AABB_EXPAND * 2.0)
		)
	var prev_active := _active_ids.duplicate()
	_active_ids.clear()
	var clk := records.clocks()
	var c_even := MoverRecords._f32(clk.x)
	var c_odd := MoverRecords._f32(clk.y)
	var inv_rate := 1.0 / maxf(records.rate, 1.0)
	_mv_settle = 2 if _all_count > 0 else 0
	for id_v in _batches.keys():
		var item_id := int(id_v)
		var b := _batches[id_v] as Batch
		var cnt := b.count
		if cnt <= 0:
			continue
		_active_ids.append(item_id)
		cards.prepare(item_id)
		var drop_list: Array = drops_by_id.get(item_id, [])
		var total_vis := cnt + drop_list.size()
		if total_vis > b.cap:
			b.cap = maxi(total_vis + BATCH_SLACK, 8)
			b.slots.resize(b.cap)
			b.yz.resize(b.cap)
			b.kp.resize(b.cap)
			b.buf.resize(b.cap * STRIDE)
		var nat := MoverRecords.native()
		var store := records.store()
		if nat != null:
			var dargs := _pack_drops_args(drop_list)
			var fallback_data := PackedFloat32Array() if store != null else records.data
			b.buf = nat.pack_robot_items_batch(store, fallback_data, b.slots, cnt, b.yz, b.kp, true, b.buf,
				c_even, c_odd, inv_rate, dargs[0], dargs[1], dargs[2], dargs[3], dargs[4], DROP_DURATION, DROP_SPIN_RAD)
		else:
			b.buf = _write_batch_xforms(b.slots, cnt, b.buf, c_even, c_odd, inv_rate)
			for i in cnt:
				var o := i * STRIDE
				b.buf[o + 14] = b.yz[i]
				b.buf[o + 15] = b.kp[i]
			if not drop_list.is_empty():
				_write_drops_into_batch(b, drop_list)
		b.uploaded = true
		cards.put_robot_items(item_id, b.buf, total_vis, b.cap, _kind_bounds(b, total_vis, true), true)
		updated_ids[item_id] = true
	for old_id in prev_active:
		if not _active_ids.has(old_id) and not drops_by_id.has(old_id):
			cards.hide_robot_kind(old_id)


func _update_active_batches(cards: ItemCards, drops_by_id: Dictionary, updated_ids: Dictionary) -> void:
	var clk := records.clocks()
	var c_even := MoverRecords._f32(clk.x)
	var c_odd := MoverRecords._f32(clk.y)
	var inv_rate := 1.0 / maxf(records.rate, 1.0)
	var any_new_drop := false
	var store := records.store()
	var let_go := PackedInt32Array()
	if not _tracked_slots.is_empty():
		if store != null:
			let_go = store.store_find_sim_leg2_dropped(_tracked_slots, _tracked_slots.size(), c_even, c_odd)
		else:
			if _movers_native == null:
				_movers_native = ClassDB.instantiate(&"MoversNative") if NativeLibrary.ensure() else null
			if _movers_native != null:
				let_go = _movers_native.cargo_dropped(records.data, _tracked_slots, _tracked_live, c_even, c_odd)
	for i in let_go:
		if _tracked_live[i] == 0:
			continue
		_tracked_live[i] = 0
		var u_v: int = _tracked_units[i]
		if _dropped_units.has(u_v):
			continue
		var entry := _tracked_cargo[u_v] as Dictionary
		var e_slot := int(entry["slot"])
		_dropped_units[u_v] = true
		var sp := records.position(e_slot) + Vector3(0.0, float(entry["grip_y"]), 0.0)
		var sy := records.yaw_at(e_slot, records.tick)
		var iid := int(entry["item_id"])
		spawn_drop(iid, sp, float(entry["scale"]), sy)
		any_new_drop = true
	if any_new_drop:
		drops_by_id.clear()
		for d: Drop in _drops:
			var list_v: Variant = drops_by_id.get(d.item_id)
			var list: Array = (list_v as Array) if list_v is Array else []
			list.append(d)
			drops_by_id[d.item_id] = list
	var active_now := true
	if mv_skip_idle and _all_count > 0:
		active_now = _any_active(c_even, c_odd, inv_rate)
	if not active_now:
		if _mv_settle <= 0:
			return
		_mv_settle -= 1
	else:
		_mv_settle = 2
	for item_id in _active_ids:
		var b := _batches[item_id] as Batch
		var cnt := b.count
		if cnt <= 0:
			continue
		var drop_list: Array = drops_by_id.get(item_id, [])
		var total_vis := cnt + drop_list.size()
		if total_vis > b.cap:
			b.cap = maxi(total_vis + BATCH_SLACK, 8)
			b.slots.resize(b.cap)
			b.yz.resize(b.cap)
			b.kp.resize(b.cap)
			b.buf.resize(b.cap * STRIDE)
		var nat := MoverRecords.native()
		if nat != null:
			var dargs := _pack_drops_args(drop_list)
			var fallback_data := PackedFloat32Array() if store != null else records.data
			b.buf = nat.pack_robot_items_batch(store, fallback_data, b.slots, cnt, b.yz, b.kp, false, b.buf,
				c_even, c_odd, inv_rate, dargs[0], dargs[1], dargs[2], dargs[3], dargs[4], DROP_DURATION, DROP_SPIN_RAD)
		else:
			b.buf = _write_batch_xforms(b.slots, cnt, b.buf, c_even, c_odd, inv_rate)
			if not drop_list.is_empty():
				_write_drops_into_batch(b, drop_list)
		cards.put_robot_items(item_id, b.buf, total_vis, b.cap, _kind_bounds(b, total_vis, not drop_list.is_empty()), true)
		updated_ids[item_id] = true


## The box a kind's MultiMesh is culled by: with `cull`, fitted to its instances' positions in `b.buf`
## (padded, recomputed every BOUNDS_REFRESH frames or when `force`), so a kind off screen is not drawn;
## without it the one box over every robot.
func _kind_bounds(b: Batch, total: int, force: bool) -> AABB:
	if not cull:
		return _bounds
	b.bounds_age += 1
	if not force and b.bounds_age < BOUNDS_REFRESH and b.bounds.has_volume():
		return b.bounds
	b.bounds_age = 0
	if total <= 0:
		return b.bounds if b.bounds.has_volume() else _bounds
	var nat := MoverRecords.native()
	if nat != null and nat.has_method(&"robot_batch_bounds"):
		var ab: AABB = nat.robot_batch_bounds(b.buf, total, KIND_PAD)
		if ab.has_volume():
			b.bounds = ab
			return b.bounds
		return b.bounds if b.bounds.has_volume() else _bounds
	var buf := b.buf
	var lo := Vector3(INF, INF, INF)
	var hi := Vector3(-INF, -INF, -INF)
	for i in mini(total, buf.size() / STRIDE):
		var o := i * STRIDE
		var x := buf[o + 3]
		var y := buf[o + 7]
		var z := buf[o + 11]
		lo = Vector3(minf(lo.x, x), minf(lo.y, y), minf(lo.z, z))
		hi = Vector3(maxf(hi.x, x), maxf(hi.y, y), maxf(hi.z, z))
	if lo.x > hi.x:
		return b.bounds if b.bounds.has_volume() else _bounds
	b.bounds = AABB(Vector3(lo.x - KIND_PAD, lo.y - 4.0, lo.z - KIND_PAD),
		Vector3(hi.x - lo.x + KIND_PAD * 2.0, hi.y - lo.y + 12.0, hi.z - lo.z + KIND_PAD * 2.0))
	return b.bounds


## Frees kinds nothing has carried for `free_after` frames (their MultiMeshInstance3Ds), when `cull`.
func _sweep_idle(cards: ItemCards) -> void:
	if not cull:
		return
	var gone: Array[int] = []
	for id_v in _batches.keys():
		var item_id := int(id_v)
		var b := _batches[id_v] as Batch
		if b.count > 0 or _drop_active_ids.has(item_id):
			b.idle = 0
			continue
		b.idle += 1
		if b.idle >= free_after:
			gone.append(item_id)
	for item_id in gone:
		cards.free_robot_kind(item_id)
		_batches.erase(item_id)
		_dressed_seen.erase(item_id)


func _sync_drops(cards: ItemCards, drops_by_id: Dictionary, updated_ids: Dictionary) -> void:
	var prev_drops := _drop_active_ids.duplicate()
	_drop_active_ids.clear()
	for id_v in drops_by_id.keys():
		var item_id := int(id_v)
		_drop_active_ids.append(item_id)
		var drop_list := drops_by_id[id_v] as Array
		if not updated_ids.has(item_id):
			var b := _batch_for(item_id)
			cards.prepare(item_id)
			_write_drops_into_batch(b, drop_list)
			cards.put_robot_items(item_id, b.buf, b.count + drop_list.size(), b.cap, _kind_bounds(b, b.count + drop_list.size(), true), true)
	for old_id in prev_drops:
		if not drops_by_id.has(old_id) and not updated_ids.has(old_id):
			var b := _batches.get(old_id) as Batch
			if b != null and b.count > 0:
				cards.put_robot_items(old_id, b.buf, b.count, b.cap, _kind_bounds(b, b.count, true), true)
			else:
				cards.hide_robot_kind(old_id)


func _update_lods(cards: ItemCards) -> void:
	var vp := get_viewport() if is_inside_tree() else null
	var cam := vp.get_camera_3d() if vp != null else null
	var vp_h := vp.get_visible_rect().size.y if vp != null else 1080.0
	var use_anchor := ViewPriority.char_lod_anchor and not view_led
	var anchor := Vector3(char_focus.x, 0.0, char_focus.y) if use_anchor else (cam.global_position if cam != null else _bounds.get_center())
	if ItemCards.lod_mode == "distance":
		cards.update_distance_lod(cam, vp_h, _bounds, anchor, use_anchor)
		return
	if not ItemCards.use_models or not ItemModels.item_geom_lod:
		if cards.lod_tier != 0:
			cards.set_lod_tier(0)
		_lod_quality_seen = ItemCards.lod_quality
		return
	if ItemCards.forced_lod_tier >= 0:
		cards.set_lod_tier(clampi(ItemCards.forced_lod_tier, 0, 2))
		return
	var quality := ItemCards.lod_quality
	if quality != _lod_quality_seen:
		_lod_quality_seen = quality
		_lod_count_tier = 0
		_lod_active_count = -1
	if quality == "low":
		cards.set_lod_tier(2)
	elif quality == "high":
		cards.set_lod_tier(0)
	else:
		var ref_pos := _bounds.get_center()
		var px := ItemCards.tile_pixels(cam, ref_pos, vp_h) if cam != null else 999.0
		var tier := cards.lod_tier
		if px < ItemCards.LOD2_BELOW_PX:
			tier = 2
		elif px < ItemCards.LOD1_BELOW_PX:
			if tier == 2 and px > ItemCards.LOD1_ABOVE_PX:
				tier = 1
			elif tier == 0:
				tier = 1
		elif px <= ItemCards.LOD0_ABOVE_PX:
			if tier == 2:
				tier = 1
		else:
			tier = 0
		if _all_count > LOD_COUNT_1_ENTER or (_lod_count_tier >= 1 and _all_count > LOD_COUNT_1_EXIT):
			_lod_count_tier = 1
		else:
			_lod_count_tier = 0
		if _lod_count_tier >= 1 and px <= LOD_COUNT_1_MAX_PX:
			tier = maxi(tier, 1)
		cards.set_lod_tier(tier)
