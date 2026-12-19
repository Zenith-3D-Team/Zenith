extends RefCounted
## Belt simulation constants, CLI switches, and thin delegation wrapper to the canonical C++
## `BeltSimNative` implementation.
##
## All simulation stepping, line walking, prediction, loader, and group verification run in C++
## (`client/native/belt_sim/src/belt_sim_native.*`). Legacy callers that still call `BeltSim.new()`
## forward directly to an underlying `BeltSimNative` instance.

const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")

const GAP := 64
const SPLIT_BUFFER := 51  # a splitter input's end lies this far into its outputs
const FAR := -1000000000
const WALK := 4096  # how far ahead (1/256) a line looks for the item in front
const NEVER := 1 << 40
## (handoff) What an inserter's take or put did (out_hand_why).
const HAND_TAKEN := 0
const HAND_READ := 1
const HAND_NONE := 2
const HAND_PUT := 3
const HAND_HAD := 4
const HAND_NO_LANE := 5
const TAKE_REACH := 160
const TAKE_REACH_SYNC := 192
const TAKE_LEAD := 3
const TAKE_LEAD_SYNC := 5
const RESCUE_WINDOW := 60
## (--belt-take-sync=old) Bug #18 fixes. Off: old behavior.
static var take_sync := not Switches.has("--belt-take-sync=old")
## (--belt-sim-splitter-fix=off)
static var splitter_fix := Switches.on("--belt-sim-splitter-fix")
## (--belt-sim-same-line-swap=off)
static var same_line_swap := Switches.on("--belt-sim-same-line-swap")
## (--belt-sim-pc-splitter-only=off)
static var pc_splitter_only := Switches.on("--belt-sim-pc-splitter-only")
## (--belt-sim-split-wake-held=off)
static var split_wake_held := Switches.on("--belt-sim-split-wake-held")
## (--belt-sim-drop-hold=off)
static var drop_hold := Switches.on("--belt-sim-drop-hold")
## (--belt-sim-side-cut=off)
static var side_cut := Switches.on("--belt-sim-side-cut")
## (--belt-sim-walk=on; off by default)
static var gap_walk := Switches.on("--belt-sim-walk", false)
## (--belt-sim-side-rule=on; off by default)
static var side_rule := Switches.on("--belt-sim-side-rule", false)
## (--belt-sim-side-limit=on; off by default)
static var side_limit := Switches.on("--belt-sim-side-limit", false)
## (gap_walk, side_rule; testing: tests/belt_sim_replay.gd --walk-age=off)
static var walk_age := true
## (--belt-sim-walk-fix=on; off by default)
static var walk_fix := Switches.on("--belt-sim-walk-fix", false)
## (--belt-sim-split-state=on; off: as before)
static var split_state := Switches.on("--belt-sim-split-state", false)
## (--belt-sim-side-ask=off)
static var side_ask := Switches.on("--belt-sim-side-ask")
static var side_cut_margin := 1
## (--belt-sim-load-hold=off)
static var load_hold := true
const FRONTIER_HOLD_TICKS := 30

## Lane kinds (`lm`).
const STRAIGHT := 1
const CURVE := 2
const UG_VISIBLE := 3
const UG_HIDDEN := 4
const SPLIT_IN := 5
const SPLIT_OUT := 6
const LOADER := 7
const OTHER := 8

## What a lane leading nowhere does with its front item.
const EDGE_RUN_OFF := 0
const EDGE_STOP := 1
const EDGE_ORACLE := 2

const HAND_DEDUP_TTL := 600
const CARRY_HOPS := 8
const MAX_SHIFT_PACKED := 256
const CARRY_HOPS_CONSERVE := 32
const SIDE_ALL := true
const TAKE_EVIDENCE := 12
const RESCUE_STRIKES := 3
const EMPTY_SEEN_TICKS := 120
const TURN_FOLLOW := 8
const NUMS := 1 << 20
const DEAD_KEEP := 4
const DROP_HOLD_MAX := 600
const DROP_OWN_UID0 := 1 << 40
const PRED_UID0 := 1 << 36
const PRED_GAP := 64
static var pred_sv_place := Switches.on("--belt-verify-predict-sv-place")
const PRED_SV_NONE := -2
const PRED_HOLD_MAX := 600
const PRED_TOL := 16
const PRED_FAR := 128
const PE_PUT := 1
const PE_SAME := 2
const PE_MOVED := 3
const PE_LATE := 4
const PE_GONE := 5
const PE_ABSENT := 6
const PE_LEFT := 7
const PG_ABSENT := 1
const PG_DOUBLE := 2
const PG_NO_LANE := 3
const PG_NO_ROOM := 4
const PE_TAKEN := 8
const PE_TAKE_NONE := 9
const PE_UNTAKE := 10
const TN_EMPTY := 1
const TN_READ := 2
const TN_NO_LANE := 3
const TN_CANCEL := 4
const TN_UNSURE := 5
const UT_NONE := 0
const UT_IN_PLACE := 1
const UT_MOVED := 2
const UT_BACK := 3
const TAKE_SLACK := 4
const TAKE_DEEP := 4
const HOLD_TTL := 16
const SX_STRIDE := 5
const SX_SWEEP := 600
const UNPRED_PRIO := 1
const UNPRED_WAITED := 2
const UNPRED_EMPTY := 4
const UNPRED_ASSUMED := 8
const UNPRED_TTL := 16
const SXP_TTL := 1800
const SXP_RETRY := 60
const SXP_OPEN := 1 << 60
const PACK_SLACK := 8
const LDR_UID0 := PRED_UID0 + (1 << 35)
const LDR_PACK := 64
const LDR_TOP_GAP := 8
const LDR_TAKE := 40
const LDR_RING := 32
const LDR_NONE := -(1 << 30)
const HSW_UID0 := PRED_UID0 + (1 << 34)
const HAND_HOLD_MAX := 600
const FAR_ICONS := 4
const FAR_PILE := 4
const VERIFY_PENDING := 6
const VERIFY_UNTOUCHED := 60
const V_NAMES := ["agree_light", "agree_full", "mismatch", "late", "pending", "unknown", "by_count", "by_hash", "by_pos",
	"skip_read", "skip_old", "skip_check", "skip_hold", "group_applied", "group_lanes", "group_changed", "rw_untouched",
	"rw_all", "read_applied", "remap", "remap_conflict", "verify_exact_ok", "verify_exact_mismatch",
	"verify_exact_partial_fb", "verify_exact_waited", "verify_exact_released", "verify_exact_release_dropped"]
const MOD31 := 2147483648

var _nat: Object = null
var _sx := {}
var _sx_sweep := -1
var _kinds_dbg := {}


func _init() -> void:
	NativeLibrary.ensure()
	_nat = ClassDB.instantiate(&"BeltSimNative")
	_sync_statics()


func _sync_statics() -> void:
	if _nat == null:
		return
	_nat.set("take_sync", take_sync)
	_nat.set("splitter_fix", splitter_fix)
	_nat.set("same_line_swap", same_line_swap)
	_nat.set("pc_splitter_only", pc_splitter_only)
	_nat.set("split_wake_held", split_wake_held)
	_nat.set("drop_hold", drop_hold)
	_nat.set("pred_sv_place", pred_sv_place)
	_nat.set("side_cut", side_cut)
	_nat.set("gap_walk", gap_walk)
	_nat.set("side_rule", side_rule)
	_nat.set("side_limit", side_limit)
	_nat.set("walk_age", walk_age)
	_nat.set("walk_fix", walk_fix)
	_nat.set("split_state", split_state)
	_nat.set("side_ask", side_ask)
	_nat.set("side_cut_margin", side_cut_margin)
	_nat.set("load_hold", load_hold)


func _get(property: StringName) -> Variant:
	if _nat == null:
		return null
	for p: Dictionary in _nat.get_property_list():
		if p.get("name", "") == String(property):
			return _nat.get(property)
	return null


func _set(property: StringName, value: Variant) -> bool:
	if _nat == null:
		return false
	for p: Dictionary in _nat.get_property_list():
		if p.get("name", "") == String(property):
			_nat.set(property, value)
			return true
	return false


func _get_property_list() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if _nat != null:
		for p: Dictionary in _nat.get_property_list():
			out.append(p)
	return out


static func _unit(key: int) -> int:
	return (key - 1) >> 3


func set_lane(key: int, kind: int, length: int, step: int, p0: Vector2i, pm: Vector2i, p1: Vector2i,
		extra: int, next_key: int = 0) -> void:
	_kinds_dbg[key] = kind
	_nat.set_lane(key, kind, length, step, p0, pm, p1, extra, next_key)


func set_lane_at(at_tick: int, key: int, kind: int, length: int, step: int, p0: Vector2i, pm: Vector2i, p1: Vector2i,
		extra: int, next_key: int, out_edge: bool) -> void:
	_kinds_dbg[key] = kind
	_nat.set_lane_at(at_tick, key, kind, length, step, p0, pm, p1, extra, next_key, out_edge)


func drop_lane(key: int) -> void:
	_kinds_dbg.erase(key)
	_nat.drop_lane(key)


func load_lane(key: int, at_tick: int, items: PackedInt64Array) -> void:
	_nat.load_lane(key, at_tick, items)


func check_lane(key: int, at_tick: int, count: int, front: int, back: int, front_uid := 0, back_uid := 0) -> void:
	_nat.check_lane(key, at_tick, count, front, back, front_uid, back_uid)


func set_out_edge(key: int, on: bool) -> void:
	_nat.set_out_edge(key, on)


func set_wall(key: int, at_tick: int, uid: int, pos: int) -> void:
	_nat.set_wall(key, at_tick, uid, pos)


func set_off(unit: int, off: bool, at_tick: int = -1) -> void:
	_nat.set_off(unit, off, at_tick)


func set_load_state(hold_all: bool, wave: bool) -> void:
	_nat.set_load_state(hold_all, wave)


func hold_input(key: int, at_tick: int, items := PackedInt64Array()) -> void:
	_nat.hold_input(key, at_tick, items)


func step_to(to_tick: int) -> void:
	_sync_statics()
	_nat.step_to(to_tick)


func skip_to(to_tick: int) -> void:
	_sync_statics()
	_nat.skip_to(to_tick)


func run_of(key: int) -> int:
	return int(_nat.run_of(key))


func put_item(key: int, uid: int, item: int, stack: int, pos: int) -> void:
	_nat.put_item(key, uid, item, stack, pos)


func take_item(uid: int, gone := true) -> void:
	_nat.take_item(uid, gone)


func take_at(at_tick: int, unit: int, item: int, n: int, hx: int, hy: int, inserter: int, unc := 0) -> void:
	_nat.take_at(at_tick, unit, item, n, hx, hy, inserter, unc)


func put_at(at_tick: int, key: int, uid: int, item: int, stack: int, pos: int, inserter: int) -> void:
	_nat.put_at(at_tick, key, uid, item, stack, pos, inserter)


func take_uid_at(at_tick: int, uid: int) -> void:
	_nat.take_uid_at(at_tick, uid)


func pred_put_at(at_tick: int, key: int, uid: int, item: int, stack: int, pos: int) -> void:
	_nat.pred_put_at(at_tick, key, uid, item, stack, pos)


func pred_sv_at(at_tick: int, uid: int, guid: int, gpos: int) -> void:
	_nat.pred_sv_at(at_tick, uid, guid, gpos)


func pred_take_events() -> PackedInt64Array:
	return _nat.pred_take_events()


func pred_count() -> int:
	return int(_nat.pred_count())


func pred_take_at(at_tick: int, key: int, tag: int, item: int) -> void:
	_nat.pred_take_at(at_tick, key, tag, item)


func pred_take_cancel(tag: int) -> void:
	_nat.pred_take_cancel(tag)


func pred_untake_at(at_tick: int, tag: int, guid: int) -> void:
	_nat.pred_untake_at(at_tick, tag, guid)


func pred_take_sure(uid: int) -> void:
	_nat.pred_take_sure(uid)


func pred_took_count() -> int:
	return int(_nat.pred_took_count())


func loader_set(key: int, kind: int, item: int, run: bool) -> void:
	_nat.loader_set(key, kind, item, run)


func loader_clear(key: int) -> void:
	_nat.loader_clear(key)


func loader_sv_at(at_tick: int, key: int, n: int, guid1: int, guid2: int) -> void:
	_nat.loader_sv_at(at_tick, key, n, guid1, guid2)


func loader_stats() -> PackedInt64Array:
	return _nat.loader_stats()


func loader_count() -> int:
	return int(_nat.loader_count())


func peek_take(at_tick: int, unit: int, item: int, n: int, hx: int, hy: int, unc := 0) -> PackedInt64Array:
	return _nat.peek_take(at_tick, unit, item, n, hx, hy, unc)


func get_n_hand() -> PackedInt64Array:
	return _nat.get_n_hand()


func set_n_hand(a: PackedInt64Array) -> void:
	_nat.set_n_hand(a)


func take_changes() -> Dictionary:
	return _nat.take_changes()


func next_of(key: int) -> int:
	return int(_nat.next_of(key))


func leads_on(key: int) -> bool:
	return bool(_nat.leads_on(key))


func items_state() -> Array:
	return _nat.items_state()


func lane_summary(key: int) -> PackedInt32Array:
	return _nat.lane_summary(key)


func lane_count_front(key: int) -> PackedInt32Array:
	return _nat.lane_count_front(key)


func lane_items(key: int) -> PackedInt64Array:
	return _nat.lane_items(key)


func set_lane_group(key: int, gid: int, flags: int) -> void:
	_nat.set_lane_group(key, gid, flags)


func exact_waiting() -> int:
	return int(_nat.exact_waiting())


func take_exact_gre() -> PackedInt64Array:
	return _nat.take_exact_gre()


func set_lanes_unsettled(keys: PackedInt64Array, on: bool) -> void:
	_nat.set_lanes_unsettled(keys, on)


func take_verify_agrees() -> PackedInt64Array:
	return _nat.take_verify_agrees()


func lane_verify_counts(reset := false) -> PackedInt64Array:
	return _nat.lane_verify_counts(reset)


func add_claim(at_tick: int, gid: int, count: int, fpos: int, h: int, keys: PackedInt64Array, id_hash: int = -1) -> void:
	_nat.add_claim(at_tick, gid, count, fpos, h, keys, id_hash)


func load_group(at_tick: int, gid: int, lanes: PackedInt64Array) -> void:
	_nat.load_group(at_tick, gid, lanes)


func group_summary(keys: PackedInt64Array, light: bool) -> PackedInt64Array:
	return _nat.group_summary(keys, light)


func take_verify_mismatches() -> PackedInt64Array:
	return _nat.take_verify_mismatches()


func verify_stats(reset := false) -> Dictionary:
	return _nat.verify_stats(reset)


func verified_at(key: int) -> int:
	return int(_nat.verified_at(key))


func line_lanes(key: int) -> PackedInt64Array:
	return _nat.line_lanes(key)


func lane_fronts(keys: PackedInt64Array, speed_of: int = 0) -> PackedInt32Array:
	return _nat.lane_fronts(keys, speed_of)


func lane_tails(keys: PackedInt64Array, need: int) -> PackedInt32Array:
	return _nat.lane_tails(keys, need)


func apply_bs_body(sl: Variant, sh: Variant, ew: Variant, pc: Variant, pu: Variant, of: Variant,
		msg_tick: int, lattice: Variant, removed_keys: Dictionary,
		ask_unknown: bool, hold: bool, oracle_max: int) -> Dictionary:
	return _nat.apply_bs_body(sl, sh, ew, pc, pu, of, msg_tick, lattice, removed_keys, ask_unknown, hold, oracle_max)


func stats() -> Dictionary:
	return _nat.stats()


func set_draw_window(cx: float, cy: float, r: float, margin := 4.0) -> void:
	_nat.set_draw_window(cx, cy, r, margin)


func get_draw_window() -> Dictionary:
	return _nat.get_draw_window()


func lane_in_window(key: int) -> bool:
	return bool(_nat.lane_in_window(key))


func lanes_in_window(keys: PackedInt64Array) -> PackedByteArray:
	return _nat.lanes_in_window(keys)


func is_lane_packed_one_kind(key: int) -> bool:
	return bool(_nat.is_lane_packed_one_kind(key))


func lanes_packed_one_kind(keys: PackedInt64Array) -> PackedByteArray:
	return _nat.lanes_packed_one_kind(keys)


func line_emits(key: int) -> PackedInt32Array:
	return _nat.line_emits(key)


func lane_window(key: int) -> bool:
	return bool(_nat.lane_window(key))


func window_on() -> bool:
	return bool(_nat.window_on())


func correction_stats(reset := false) -> Dictionary:
	return _nat.correction_stats(reset)


func set_far_load_quantum(v: int) -> void:
	_nat.set_far_load_quantum(v)


func get_far_load_quantum() -> int:
	return int(_nat.get_far_load_quantum())


func set_walk_handover(v: bool) -> void:
	_nat.set_walk_handover(v)


func get_walk_handover() -> bool:
	return bool(_nat.get_walk_handover())


func has_snapshot(key: int) -> bool:
	return bool(_nat.has_snapshot(key))


func take_loaded_lanes() -> PackedInt64Array:
	return _nat.take_loaded_lanes()


func set_correction_stats_on(v: bool) -> void:
	_nat.set_correction_stats_on(v)


func set_rewrite_log_on(v: bool) -> void:
	_nat.set_rewrite_log_on(v)


func get_rewrite_log_on() -> bool:
	return bool(_nat.get_rewrite_log_on())


func take_rewrites() -> PackedInt64Array:
	return _nat.take_rewrites()


func get_correction_stats_on() -> bool:
	return bool(_nat.get_correction_stats_on())


func mark_split_holds() -> void:
	_nat.mark_split_holds()


func debug_links() -> Dictionary:
	return _nat.debug_links()


func debug_item(uid: int) -> Dictionary:
	return _nat.debug_item(uid)


func debug_read_sets() -> Dictionary:
	var split := PackedInt64Array()
	var split_in := PackedInt64Array()
	var split_lead := PackedInt64Array()
	for k in _kinds_dbg:
		var key := int(k)
		var kind := int(_kinds_dbg[key])
		if kind == SPLIT_IN:
			split.append(key)
			split_in.append(key)
		else:
			var nx := next_of(key)
			if nx != 0 and int(_kinds_dbg.get(nx, 0)) == SPLIT_IN:
				split.append(key)
				split_lead.append(key)
	return {"side": PackedInt64Array(), "split": split, "splitin": split_in, "splitlead": split_lead}


func add_split_hint(unit: int, side: int, at_tick: int, out0: int, out1: int, in0: int, in1: int) -> void:
	_nat.add_split_hint(unit, side, at_tick, out0, out1, in0, in1)
	if not bool(_nat.get("split_hints")):
		return
	var hk := unit * 2 + side
	var t := int(_nat.get("tick"))
	var a := PackedInt64Array()
	if _sx.has(hk):
		a = _sx[hk]
		var j := 0
		while j < a.size() and a[j] < t:
			j += SX_STRIDE
		if j > 0:
			a = a.slice(j)
	a.append(at_tick)
	a.append(out0)
	a.append(out1)
	a.append(in0)
	a.append(in1)
	_sx[hk] = a
	if t - _sx_sweep >= SX_SWEEP:
		_sx_sweep = t
		for k2: int in _sx.keys():
			var b: PackedInt64Array = _sx[k2]
			if b.size() == 0 or b[b.size() - SX_STRIDE] < t:
				_sx.erase(k2)


func add_split_packed(unit: int, side: int, at_tick: int, since: int, in0: int, in1: int) -> void:
	_nat.add_split_packed(unit, side, at_tick, since, in0, in1)


func set_inserter(unit: int, px: int, py: int, dx: int, dy: int, belt_stack: int = 1) -> void:
	_nat.set_inserter(unit, px, py, dx, dy, belt_stack)


func drop_inserter(unit: int) -> void:
	_nat.drop_inserter(unit)


func hsw_swing(at_tick: int, unit: int, item: int, cnt: int, qual: int, ticks: int, belt: int, line: int, place: int, since: int) -> void:
	_nat.hsw_swing(at_tick, unit, item, cnt, qual, ticks, belt, line, place, since)


func hsw_take(at_tick: int, unit: int, item: int, cnt: int, belt: int, line: int, place: int, ticks: int) -> void:
	_nat.hsw_take(at_tick, unit, item, cnt, belt, line, place, ticks)


func hsw_blocked(at_tick: int, unit: int) -> void:
	_nat.hsw_blocked(at_tick, unit)


func hsw_landed(at_tick: int, unit: int, item: int, cnt: int, belt: int) -> void:
	_nat.hsw_landed(at_tick, unit, item, cnt, belt)


func hsw_gone(at_tick: int, unit: int) -> void:
	_nat.hsw_gone(at_tick, unit)


func hsw_note_ie(unit: int, at_tick: int, gone: bool, key: int, duid: int, item: int) -> void:
	_nat.hsw_note_ie(unit, at_tick, gone, key, duid, item)


func hsw_stats() -> Dictionary:
	return _nat.hsw_stats()


func split_unpredicted(unit: int, side: int) -> int:
	return int(_nat.split_unpredicted(unit, side))


func split_unpredicted_counts() -> Dictionary:
	return _nat.split_unpredicted_counts()


func split_unpredicted_lane(key: int) -> int:
	return int(_nat.split_unpredicted_lane(key))


func links_pending() -> bool:
	return bool(_nat.links_pending())
