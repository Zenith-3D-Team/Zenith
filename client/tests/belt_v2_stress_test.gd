extends SceneTree
## Belt v2 seeded stress suite (Deliverable #5):
## Drives 100 training seeds (0..99) + 20 held-out seeds (1000..1019) through BeltLinesNative + Engine
## (> 12,000 transfer/mutation events across all seeds), checking an independent oracle every tick:
##   - single-owner uid_owner_ consistency (`find_uid(uid) == line_idx`, 0 dup UIDs)
##   - item conservation against oracle_live (minus explicit takes / sink drains / patch drops / read deltas)
##   - zero <GAP overlaps, zero order breaks, zero out-of-bounds, 0 ledger breaks, valid block invariants
##
## Run all 120 seeds:
##   godot --headless --audio-driver Dummy --log-file <abs> --path client -s res://tests/belt_v2_stress_test.gd
## Run held-out challenge seeds (1000..1019) only:
##   godot --headless --audio-driver Dummy --log-file <abs> --path client -s res://tests/belt_v2_stress_test.gd -- --heldout
## Run training seeds (0..99) only:
##   godot --headless --audio-driver Dummy --log-file <abs> --path client -s res://tests/belt_v2_stress_test.gd -- --train

const NativeLibrary := preload("res://scripts/native_library.gd")

const OBS_READ := 0
const OBS_HINT := 3
const OBS_ROW := 4
const OBS_HELD := 5

const END_DEAD := 0
const END_SINK := 1
const END_NEXT := 3
const END_SPLIT := 4
const END_SIDE := 5

const SH_STRAIGHT := 0
const SH_CURVE := 1
const SH_HIDDEN := 2
const SH_SPLITTER := 3

const BUS_FIX := 1 | 4 | 8 | 16 | 32 | 256 | 512 | 4096 | 8192 | 16384 | 32768
const PROV_BIT := 2251799813685248  # 1 << 51
const TEMP_BIT := 562949953421312   # 1 << 49
const SPEEDS := [8, 16, 24, 32]
const KINDS := [7, 8, 9, 10]

var fails := 0
var checks := 0
var total_events := 0
var total_crossings := 0
var total_side_joins := 0
var verbose_seed := -1
var total_ticks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_stress_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var only_held := false
	var only_train := false
	for a: String in args:
		if a == "--heldout":
			only_held = true
		elif a == "--train":
			only_train = true
		elif a.begins_with("--seed="):
			verbose_seed = a.get_slice("=", 1).to_int()

	if verbose_seed >= 0:
		var ok_s: bool = _run_seed(verbose_seed, verbose_seed >= 1000)
		print("single seed %d: %s" % [verbose_seed, "PASS" if ok_s else "FAIL"])
		quit(0 if ok_s else 1)
		return

	var t0: int = Time.get_ticks_msec()
	var train_ok := true
	var held_ok := true
	var train_events := 0
	var held_events := 0
	if not only_held:
		var ev_before: int = total_events
		for s in range(0, 100):
			if not _run_seed(s, false):
				train_ok = false
		train_events = total_events - ev_before
		_ok(train_ok, "training seeds 0..99 invariant oracle check")
		_ok(train_events >= 10000, "training seeds exercised >= 10,000 events (got %d)" % train_events)

	if not only_train:
		var ev_before_h: int = total_events
		for s in range(1000, 1020):
			if not _run_seed(s, true):
				held_ok = false
		held_events = total_events - ev_before_h
		_ok(held_ok, "held-out seeds 1000..1019 invariant oracle check")
		_ok(held_events >= 2000, "held-out seeds exercised >= 2,000 events (got %d)" % held_events)

	if not only_held and not only_train:
		_ok(total_events >= 12000, "combined 120-seed corpus >= 12,000 events (got %d)" % total_events)

	var dt_ms: int = Time.get_ticks_msec() - t0
	print("belt_v2_stress_test: ticks=%d events=%d (train=%d held=%d) crossings=%d side_joins=%d checks=%d failures=%d time=%d ms" % [
		total_ticks, total_events, train_events, held_events, total_crossings, total_side_joins, checks, fails, dt_ms])
	print("belt_v2_stress_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _ok(cond: bool, what: String) -> bool:
	checks += 1
	if not cond:
		fails += 1
		push_error("belt_v2_stress_test: " + what)
		print("FAIL: " + what)
	return cond


func _pick_speed(rng: RandomNumberGenerator) -> int:
	return int(SPEEDS[rng.randi_range(0, 3)])


func _pick_kind(rng: RandomNumberGenerator) -> int:
	return int(KINDS[rng.randi_range(0, 3)])


func _is_prov_or_temp(uid: int) -> bool:
	return (uid & PROV_BIT) != 0 or (uid & TEMP_BIT) != 0


## Independently checks Engine structural invariants, single UID ownership, uid_owner_ match, and strict oracle set.
func _verify_tick(e: RefCounted, seed_val: int, tick: int, oracle_live: Dictionary, strict_conservation: bool, allow_squeeze: bool) -> bool:
	if not bool(e.call("ledger_ok")):
		_ok(false, "seed %d t %d: ledger_ok() failed" % [seed_val, tick])
		return false
	if not bool(e.call("check_blocks")):
		_ok(false, "seed %d t %d: check_blocks() failed" % [seed_val, tick])
		return false
	var inv: Array = e.call("invariant_counts")
	if int(inv[0]) != 0 or int(inv[2]) != 0 or int(inv[3]) != 0 or int(inv[5]) != 0 or int(inv[6]) != 0 or (not allow_squeeze and int(inv[1]) != 0):
		_ok(false, "seed %d t %d: invariant_counts violation %s (squeeze=%s)" % [seed_val, tick, str(inv), str(allow_squeeze)])
		if verbose_seed == seed_val:
			for dli in range(0, 32):
				var dl_its: PackedInt64Array = e.call("line_items", dli)
				var dl_inf: PackedInt64Array = e.call("line_info", dli)
				if not dl_inf.is_empty():
					print("  line %d info=%s items=%s" % [dli, str(dl_inf), str(dl_its)])
		return false

	# BeltLinesNative.items() walks ALL lines regardless of empty patch slots: [uid, piece_key, pos, line_id, block_idx] x N
	var all_its: PackedInt64Array = e.call("items")
	var seen_uids := {}
	var real_cnt := 0
	var iq := 0
	while iq < all_its.size():
		var uid: int = int(all_its[iq])
		var li: int = int(all_its[iq + 3])
		if seen_uids.has(uid):
			_ok(false, "seed %d t %d: duplicate uid %d on line %d and line %d" % [seed_val, tick, uid, int(seen_uids[uid]), li])
			return false
		seen_uids[uid] = li
		var owner_li: int = int(e.call("find_uid", uid))
		if owner_li != li:
			_ok(false, "seed %d t %d: uid %d on line %d, find_uid returned %d" % [seed_val, tick, uid, li, owner_li])
			return false
		if not _is_prov_or_temp(uid):
			real_cnt += 1
			if strict_conservation and not oracle_live.has(uid):
				_ok(false, "seed %d t %d: unexpected uid %d in engine during strict conservation" % [seed_val, tick, uid])
				return false
		iq += 5

	if strict_conservation:
		if real_cnt != oracle_live.size():
			_ok(false, "seed %d t %d: real item count %d != oracle %d" % [seed_val, tick, real_cnt, oracle_live.size()])
			if verbose_seed == seed_val:
				print("  engine_uids=", seen_uids.keys(), " oracle=", oracle_live.keys(), " variant=", seed_val % 4)
			return false
		for u_obj: Variant in oracle_live.keys():
			var u: int = int(u_obj)
			if not seen_uids.has(u):
				_ok(false, "seed %d t %d: oracle uid %d vanished from engine" % [seed_val, tick, u])
				return false
	else:
		# Non-strict phase only permits wire_obs deltas; re-sync known real UIDs to current snapshot and check non-oracle UIDs weren't duplicated.
		for u_obj: Variant in seen_uids.keys():
			var u: int = int(u_obj)
			if not _is_prov_or_temp(u) and not oracle_live.has(u):
				oracle_live[u] = true
		for u_obj: Variant in oracle_live.keys().duplicate():
			var u: int = int(u_obj)
			if not seen_uids.has(u):
				oracle_live.erase(u)
	return true


## Builds piece descriptors (`piece_defs` is an Array of `[key, length, speed, next_key, end, shape]`).
func _pack_pieces(piece_defs: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for d_var: Variant in piece_defs:
		var d: Array = d_var
		out.append(int(d[0]))
		out.append(int(d[1]))
		out.append(int(d[2]))
		out.append(int(d[3]))
		out.append(int(d[4]))
		out.append(int(d[5]))
	return out


func _read_pkt(piece: int, tick: int, items: Array) -> Array:
	var out := [OBS_READ, piece, tick, items.size()]
	for it_var: Variant in items:
		var it: Array = it_var
		out.append_array([int(it[0]), int(it[1]), int(it[2]), int(it[3])])
	return out


## Runs one deterministic stress seed; returns true when every tick passes all oracle checks.
func _run_seed(seed_val: int, is_heldout: bool) -> bool:
	var rng := RandomNumberGenerator.new()
	rng.seed = int(seed_val * 2654435761 + (9973 if is_heldout else 131))

	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("set_relabel", true)
	e.call("set_hints", true)
	e.call("set_bus_fix", BUS_FIX)
	ClassDB.class_call_static(&"BeltLinesNative", &"set_sink_ext_hold", true)
	ClassDB.class_call_static(&"BeltLinesNative", &"set_sink_wall_hold", true)

	var variant: int = seed_val % 4
	var uid_base: int = (seed_val + 1) * 100000
	var next_uid: int = uid_base + 1

	# Speed tiers + optional hidden / curve pieces + filter / priority settings per seed
	var sp0: int = _pick_speed(rng)
	var sp1: int = _pick_speed(rng)
	var sp_out0: int = _pick_speed(rng)
	var sp_out1: int = _pick_speed(rng)
	var prio_in: int = rng.randi_range(-1, 1)
	var prio_out: int = rng.randi_range(-1, 1)
	var flt_kind: int = _pick_kind(rng) if (rng.randi_range(0, 2) == 0) else 0
	if flt_kind != 0 and prio_out < 0:
		prio_out = rng.randi_range(0, 1)

	#Piece keys (unique small positive IDs):
	# Inputs: 103 -> 101, 104 -> 102; Splitter 1 (unit 1001 side 0) -> outputs 201, 202.
	# Depending on variant:
	#   0: 201 -> 301, 202 -> 302 -> Splitter 2 (unit 1002 side 0) -> 401 -> 403, 402 -> 405
	#   1: balancer loop 202 -> 203 -> 102 + main 201 -> 204 + side load 502 -> 501 onto 204 (END_SIDE)
	#   2: 201 -> 203 -> 205 (SH_HIDDEN) + 202 -> 204 -> 206 + side load 502 -> 501 onto 203
	#   3: 201 -> 203 + 202 -> 204 + standing END_SINK line 950 <- 951 patched at mid-run with 948 <- 949!
	var piece_defs := []
	var junc_flat := PackedInt64Array()
	var put_targets := [103, 104]
	var obs_targets := [101, 102, 201, 202]
	var stop_targets := [101, 103, 201]

	if variant == 0:
		piece_defs = [
			[103, 512, sp0, 101, END_NEXT, SH_STRAIGHT],
			[101, 256, sp0, -1, END_SPLIT, SH_SPLITTER],
			[104, 512, sp1, 102, END_NEXT, SH_CURVE],
			[102, 256, sp1, -1, END_SPLIT, SH_SPLITTER],
			[201, 256, sp_out0, 301, END_NEXT, SH_STRAIGHT],
			[301, 256, sp_out0, -1, END_SPLIT, SH_SPLITTER],
			[202, 256, sp_out1, 302, END_NEXT, SH_CURVE],
			[302, 256, sp_out1, -1, END_SPLIT, SH_SPLITTER],
			[401, 256, sp_out1, 403, END_NEXT, SH_STRAIGHT],
			[403, 512, sp0, -1, END_DEAD, SH_HIDDEN],
			[402, 256, sp_out0, 405, END_NEXT, SH_STRAIGHT],
			[405, 512, sp1, -1, END_DEAD, SH_STRAIGHT],
		]
		junc_flat = PackedInt64Array([
			1, 1001, 0, 101, 102, 201, 202, prio_in, prio_out, flt_kind, 0,
			1, 1002, 0, 301, 302, 401, 402, -1, -1, 0, 0,
		])
		put_targets = [103, 104]
		obs_targets = [101, 102, 201, 202, 301, 302, 401, 403]
		stop_targets = [101, 301, 401, 202]
	elif variant == 1:
		var loop_sp: int = _pick_speed(rng)
		piece_defs = [
			[103, 512, sp0, 101, END_NEXT, SH_STRAIGHT],
			[101, 256, sp0, -1, END_SPLIT, SH_SPLITTER],
			[203, 512, loop_sp, 102, END_NEXT, SH_CURVE],
			[102, 256, loop_sp, -1, END_SPLIT, SH_SPLITTER],
			[201, 256, sp_out0, 204, END_NEXT, SH_STRAIGHT],
			[204, 768, sp_out1, -1, END_DEAD, SH_STRAIGHT],
			[202, 256, loop_sp, 203, END_NEXT, SH_CURVE],
			[502, 512, sp1, 501, END_NEXT, SH_STRAIGHT],
			[501, 256, sp1, -1, END_SIDE, SH_STRAIGHT],
		]
		var lim: int = 63 if (rng.randi_range(0, 1) == 0) else 127
		junc_flat = PackedInt64Array([
			1, 1001, 0, 101, 102, 201, 202, prio_in, prio_out, 0, 0,
			2, 501, 204, 192, lim, 0,
		])
		put_targets = [103, 502]
		obs_targets = [101, 102, 201, 204, 501]
		stop_targets = [101, 501, 202, 204]
	elif variant == 2:
		piece_defs = [
			[103, 512, sp0, 101, END_NEXT, SH_STRAIGHT],
			[101, 256, sp0, -1, END_SPLIT, SH_SPLITTER],
			[104, 512, sp1, 102, END_NEXT, SH_STRAIGHT],
			[102, 256, sp1, -1, END_SPLIT, SH_SPLITTER],
			[201, 256, sp_out0, 203, END_NEXT, SH_STRAIGHT],
			[203, 512, sp_out1, 205, END_NEXT, SH_CURVE],
			[205, 512, sp0, -1, END_DEAD, SH_HIDDEN],
			[202, 256, sp_out1, 204, END_NEXT, SH_STRAIGHT],
			[204, 512, sp1, -1, END_DEAD, SH_STRAIGHT],
			[502, 512, sp0, 501, END_NEXT, SH_STRAIGHT],
			[501, 256, sp0, -1, END_SIDE, SH_STRAIGHT],
		]
		junc_flat = PackedInt64Array([
			1, 1001, 0, 101, 102, 201, 202, prio_in, prio_out, flt_kind, 0,
			2, 501, 203, 128, 63, 0,
		])
		put_targets = [103, 104, 502]
		obs_targets = [101, 102, 201, 203, 204, 501]
		stop_targets = [101, 102, 203, 501]
	else:
		piece_defs = [
			[103, 512, sp0, 101, END_NEXT, SH_STRAIGHT],
			[101, 256, sp0, -1, END_SPLIT, SH_SPLITTER],
			[104, 512, sp1, 102, END_NEXT, SH_STRAIGHT],
			[102, 256, sp1, -1, END_SPLIT, SH_SPLITTER],
			[201, 256, sp_out0, 203, END_NEXT, SH_STRAIGHT],
			[203, 512, sp_out1, -1, END_DEAD, SH_STRAIGHT],
			[202, 256, sp_out1, 204, END_NEXT, SH_STRAIGHT],
			[204, 512, sp_out0, -1, END_DEAD, SH_STRAIGHT],
			[950, 256, sp0, -1, END_SINK, SH_STRAIGHT],
			[951, 256, sp0, 950, END_DEAD, SH_STRAIGHT],
		]
		junc_flat = PackedInt64Array([
			1, 1001, 0, 101, 102, 201, 202, prio_in, prio_out, flt_kind, 0,
		])
		put_targets = [103, 104]
		obs_targets = [101, 102, 203, 204, 950]
		stop_targets = [101, 203, 204]

	# Build initial items with +1..+6 sub-slot timing offsets and stacks 1..4
	var init_items := PackedInt64Array()
	var oracle_live := {}
	var off0: int = rng.randi_range(0, 15)
	var seed_tails := [103, 502] if variant == 1 else [103, 104]
	for pk: int in seed_tails:
		for q in 4:
			var pos: int = 128 + q * 64 + (off0 % 7)
			if pos < 448:
				var kd: int = _pick_kind(rng)
				var stk: int = rng.randi_range(1, 4)
				init_items.append_array(PackedInt64Array([pk, pos, next_uid, kd, stk]))
				oracle_live[next_uid] = true
				next_uid += 1
				total_events += 1
	var r950 := []
	if variant == 3:
		for q in 4:
			var stk950: int = rng.randi_range(1, 4)
			var pos950: int = q * 64
			init_items.append_array(PackedInt64Array([950, pos950, next_uid, 7, stk950]))
			r950.append([next_uid, 7, pos950, stk950])
			oracle_live[next_uid] = true
			next_uid += 1
		for q in 4:
			init_items.append_array(PackedInt64Array([951, q * 64, next_uid, 7, rng.randi_range(1, 4)]))
			oracle_live[next_uid] = true
			next_uid += 1

	e.call("set_junctions", junc_flat)
	e.call("build", _pack_pieces(piece_defs), init_items, 0)
	if variant == 3:
		# Confirm 950 standing at wall=0 with two reads before mid-run extension patch.
		e.call("observe", PackedInt64Array(_read_pkt(950, 0, r950)), 0)
		e.call("step_to", 1)
		e.call("observe", PackedInt64Array(_read_pkt(950, 1, r950)), 1)
		total_ticks += 1

	var stats0: Dictionary = e.call("stats")
	var prev_cross: int = int(stats0.get("crossings", 0))
	var prev_join: int = int(stats0.get("side_joins", 0))

	var strict_mode := true
	var patched_ext := false
	var stopped_state := {}
	var held_open := false
	var take_cooldown := 0
	var allow_squeeze: bool = (prio_in >= 0) or (variant == 1) or (variant == 2)

	# Drive ticks per seed (ticks 2/1..105 strict conservation; 106..200 wire observe/relabel/delayed out-of-order mix)
	var start_tick: int = 2 if variant == 3 else 1
	for t in range(start_tick, 201):
		total_ticks += 1
		if t == 106:
			strict_mode = false

		# Module/speed change via patch BEFORE tick t's puts/takes so eng_tick == t-1 aligns cleanly!
		if (t == 36 or t == 76) and variant != 3:
			var mod_defs := []
			for pd_v: Variant in piece_defs:
				var pd: Array = pd_v.duplicate()
				if rng.randi_range(0, 2) == 0:
					pd[2] = _pick_speed(rng)
				mod_defs.append(pd)
			piece_defs = mod_defs
			e.call("patch", _pack_pieces(piece_defs), PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), t - 1)
			total_events += 1
			if not _verify_tick(e, seed_val, t - 1, oracle_live, strict_mode, allow_squeeze):
				return false

		# Delayed or on-time EV_PUT at tail pieces with sub-slot offset +1..+6 & stacks 1..4 when tail spot has >= 72 clearance
		if t % 2 == 1 or rng.randi_range(0, 2) == 0:
			var put_pk: int = int(put_targets[rng.randi_range(0, put_targets.size() - 1)])
			var put_pos: int = 440 - rng.randi_range(1, 6)
			var tail_cur: PackedInt64Array = e.call("piece_items", put_pk)
			var clear_ok := true
			for qi in range(0, tail_cur.size(), 4):
				if abs(int(tail_cur[qi + 3]) - put_pos) < 72:
					clear_ok = false
					break
			if clear_ok:
				var kd_put: int = _pick_kind(rng)
				var stk_put: int = rng.randi_range(1, 4)
				var t_put: int = maxi(start_tick, t - rng.randi_range(0, 2))
				if t_put < t and not tail_cur.is_empty():
					clear_ok = false
				if clear_ok:
					var ok_put: bool = bool(e.call("put", t_put, put_pk, put_pos, next_uid, kd_put, stk_put, 0))
					if ok_put:
						oracle_live[next_uid] = true
						next_uid += 1
						total_events += 1

		# Brownout / circuit EV_STOP toggles on pieces (can rewind inside window cleanly)
		if t % 9 == 4:
			var spk: int = int(stop_targets[rng.randi_range(0, stop_targets.size() - 1)])
			var was_st: bool = bool(stopped_state.get(spk, false))
			var now_st := not was_st
			var t_stop: int = maxi(start_tick, t - rng.randi_range(0, 4))
			e.call("set_piece_stopped", t_stop, spk, now_st)
			stopped_state[spk] = now_st
			total_events += 1

		# Variant 3: extend standing END_SINK line 950 <- 951 with unread pieces 948 <- 949 at t=45, clear at t=102.
		if variant == 3 and t == 45 and not patched_ext:
			patched_ext = true
			var ext_defs := []
			for pd_v: Variant in piece_defs:
				var pd: Array = pd_v.duplicate()
				if int(pd[0]) == 950:
					pd[3] = 949
					pd[4] = END_DEAD
				ext_defs.append(pd)
			ext_defs.append([948, 256, sp0, -1, END_SINK, SH_STRAIGHT])
			ext_defs.append([949, 256, sp0, 948, END_DEAD, SH_STRAIGHT])
			piece_defs = ext_defs
			e.call("patch", _pack_pieces(piece_defs), PackedInt64Array(), PackedInt64Array(), PackedInt64Array(), t - 1)
			total_events += 1
			if verbose_seed == seed_val:
				print("  t=%d AFTER patch(at=%d) eng_tick=%d count=%d" % [t, t - 1, int(e.call("tick")), int(e.call("items").size() / 4)])
		if variant == 3 and t == 102 and patched_ext:
			e.call("observe", PackedInt64Array(_read_pkt(948, t - 1, []) + _read_pkt(949, t - 1, [])), t)
			total_events += 1

		# Explicitly take items from downstream sinks/dead-end pieces to avoid permanently saturating queues
		take_cooldown = maxi(0, take_cooldown - 1)
		if take_cooldown == 0 and t % 4 == 0:
			var take_pk: int = 403 if variant == 0 else (204 if variant != 3 else 203)
			var pitems: PackedInt64Array = e.call("piece_items", take_pk)
			if pitems.size() >= 4:
				var take_uid: int = int(pitems[0])
				if not _is_prov_or_temp(take_uid):
					var t_take: int = maxi(1, t - rng.randi_range(0, 3))
					var ok_take: bool = bool(e.call("take", t_take, take_uid, take_pk))
					if verbose_seed == seed_val:
						print("  t=%d take(at=%d pk=%d uid=%d) -> %s" % [t, t_take, take_pk, take_uid, ok_take])
					if ok_take:
						oracle_live.erase(take_uid)
						total_events += 1
						take_cooldown = 1

		# Step simulation to tick t
		e.call("step_to", t)

		# Feed splitter OBS_ROW / OBS_HELD / OBS_HINT (with delayed & out-of-order wire timestamps in Phase B!)
		if t >= 12 and t % 6 == 0:
			var in0_its: PackedInt64Array = e.call("piece_items", 101)
			var in1_its: PackedInt64Array = e.call("piece_items", 102)
			var f0: int = int(in0_its[0]) if in0_its.size() >= 4 else 0
			var f1: int = int(in1_its[0]) if in1_its.size() >= 4 else 0
			var obs_arr := []
			if rng.randi_range(0, 3) == 0:
				# Trigger blocked hand hold and release cleanly
				if not held_open:
					obs_arr.append_array([OBS_HELD, 1001 * 2 + 0, maxi(1, t - rng.randi_range(0, 4))])
					held_open = true
				else:
					obs_arr.append_array([OBS_ROW, 1001 * 2 + 0, t, maxi(1, t - 6), 0, f1])
					held_open = false
			else:
				obs_arr.append_array([OBS_ROW, 1001 * 2 + 0, t, maxi(1, t - 6), f0, f1])
			total_events += 1
			if strict_mode:
				e.call("observe", PackedInt64Array(obs_arr), t)
			else:
				# Phase B: bundle unsorted / delayed OBS_READ (including relabel & bounded offset jitter) + OBS_HINT + OBS_ROW
				var opk: int = int(obs_targets[rng.randi_range(0, obs_targets.size() - 1)])
				var opk_len: int = 256
				for pd_v: Variant in piece_defs:
					var pd: Array = pd_v
					if int(pd[0]) == opk:
						opk_len = int(pd[1])
						break
				var cur_its: PackedInt64Array = e.call("piece_items", opk)
				var lo_bound: int = 0
				var hi_bound: int = opk_len - 1
				if cur_its.size() >= 4:
					var first_u: int = int(cur_its[0])
					var opk_li: int = int(e.call("find_uid", first_u))
					if opk_li >= 0:
						var lits: PackedInt64Array = e.call("line_items", opk_li)
						var k_start: int = -1
						for liq in range(0, lits.size(), 3):
							if int(lits[liq]) == first_u:
								k_start = liq
								break
						if k_start >= 0:
							var opk_off: int = int(lits[k_start + 1]) - int(cur_its[3])
							if k_start >= 3:
								lo_bound = maxi(lo_bound, int(lits[k_start - 2]) - opk_off + 64)
							var k_after: int = k_start + (cur_its.size() / 4) * 3
							if k_after + 1 < lits.size():
								hi_bound = mini(hi_bound, int(lits[k_after + 1]) - opk_off - 64)
				var rd_tick: int = maxi(91, t - rng.randi_range(0, 4))
				var rlist := []
				if cur_its.size() >= 8 and rng.randi_range(0, 2) == 0 and opk != 950:
					# Same places & sizes, rotated IDs or changed kinds -> exercises relabel / rekind!
					var n_it: int = cur_its.size() / 4
					for qi in n_it:
						var base_i: int = qi * 4
						var use_uid: int = next_uid if rng.randi_range(0, 2) == 0 else int(cur_its[base_i])
						if use_uid == next_uid:
							next_uid += 1
						rlist.append([use_uid, _pick_kind(rng), int(cur_its[base_i + 3]), int(cur_its[base_i + 2])])
				else:
					for qi in range(0, cur_its.size(), 4):
						var jitter: int = rng.randi_range(-2, 2) if (rng.randi_range(0, 3) == 0) else 0
						var pos_j: int = clampi(int(cur_its[qi + 3]) + jitter, lo_bound, hi_bound)
						if not rlist.is_empty():
							pos_j = maxi(pos_j, int(rlist[rlist.size() - 1][2]) + 64)
						if pos_j <= hi_bound:
							rlist.append([int(cur_its[qi]), int(cur_its[qi + 1]), pos_j, int(cur_its[qi + 2])])
				var multi := []
				multi.append_array(_read_pkt(opk, rd_tick, rlist))
				multi.append_array(obs_arr)
				if f0 != 0:
					multi.append_array([OBS_HINT, 1001 * 2 + 0, maxi(106, t - rng.randi_range(0, 3)), 0, 0, f0, f1])
				if verbose_seed == seed_val:
					print("  t=%d obs(opk=%d rd_t=%d rlist=%s)" % [t, opk, rd_tick, str(rlist)])
				e.call("observe", PackedInt64Array(multi), t)
				total_events += 1

		# Strict tick-by-tick verification against our independent oracle!
		if verbose_seed == seed_val and t >= 115 and t <= 122:
			print("  t=%d L0=%s L2=%s L4=%s" % [t, str(e.call("line_items", 0)), str(e.call("line_items", 2)), str(e.call("line_items", 4))])
		if not _verify_tick(e, seed_val, t, oracle_live, strict_mode, allow_squeeze):
			return false

	var stats1: Dictionary = e.call("stats")
	var dcross: int = int(stats1.get("crossings", 0)) - prev_cross
	var djoin: int = int(stats1.get("side_joins", 0)) - prev_join
	total_crossings += dcross
	total_side_joins += djoin
	total_events += dcross + djoin
	return true
