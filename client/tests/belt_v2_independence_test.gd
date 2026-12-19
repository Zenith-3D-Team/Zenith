extends SceneTree
## Mission 3D Input-Filtered Independence Test Suite for Belt v2 (pure headless, zero truth leak).
##
##   godot --headless --audio-driver Dummy --log-file <abs> --path client -s res://tests/belt_v2_independence_test.gd
##
## Verifies BeltLinesNative against an independent item-by-item Factorio 2.1 oracle (docs/BELT-DETERMINISM.md)
## at native 1/256-tile precision across:
##   (Self) Negative control proving the harness blocks routine OBS_* reads/checks/hints/rows/holds.
##   (A) Closed packed interiors, curves, undergrounds, side-loads, and tier transitions for 600 -> 3,600 -> 18,000 ticks.
##   (B) Splitters & balancers (all phases, full/partial lanes, filters, in/out priority, blocked sibling, deep
##       backpressure, 1-tile lane splitter, loop, diamond merge, 4-to-4 balancer).
##   (C) Unobservable routing-state ambiguity (no invented preference, no false popcount-1 collapse from unconfirmed
##       cross_hist entries, visual-equivalence safety ahead of filter/prio/unequal outputs, bounded discriminating query).
##   (D) Disturbance recovery with frozen deadlines (wrong UID, missing middle item w/ unchanged endpoints, dropped
##       packet, sudden blockage, power loss & release, taken held front, unconfirmed localized_split_correction rollback).

const NativeLibrary := preload("res://scripts/native_library.gd")

const GAP := 64
const SPLIT_IN := 51
const END_DEAD := 0
const END_SINK := 1
const END_OBSERVED := 2
const END_NEXT := 3
const END_SPLIT := 4
const END_SIDE := 5

const SHAPE_STRAIGHT := 0
const SHAPE_CURVE := 1
const SHAPE_HIDDEN := 2
const SHAPE_SPLITTER := 3
const SHAPE_LOADER := 4

const MODE_RULE := 0
const MODE_OBSERVED := 2

const OBS_READ := 0
const OBS_WALL := 1
const OBS_CHECK := 2
const OBS_HINT := 3
const OBS_ROW := 4
const OBS_HELD := 5
const OBS_SPOIL := 6
const OBS_CHECK_EX := 7
const OBS_HRUN := 8

const OUT_SAME := 0
const OUT_DIFFER := 6

const CONF_UNKNOWN := 0
const CONF_LEARNING := 1

const HORIZONS := [600, 3600, 18000]

var checks: int = 0
var fails: int = 0
var challenge_results: Array = []
var cur_challenge: String = ""
var cur_fails: int = 0
var cur_note: String = ""


## Strict input-filtered wrapper around BeltLinesNative.
## During closed challenge runs, ONLY tick-0 snapshot and genuine external events are forwarded.
## All routine feedback (OBS_READ/WALL/CHECK/HINT/ROW/HELD/SPOIL/CHECK_EX/HRUN) is blocked and counted.
class FilteredHarness extends RefCounted:
	var eng: RefCounted = null
	var allowed_total: int = 0
	var allowed_by_kind: Dictionary = {}
	var blocked_total: int = 0
	var blocked_by_kind: Dictionary = {}
	var applied_routine_obs: int = 0
	var applied_corrections: int = 0
	var applied_rewrites: int = 0
	var fault_window_open: bool = false
	var fault_obs_applied: int = 0
	var disc_query_open: bool = false
	var disc_obs_applied: int = 0

	func _init() -> void:
		eng = ClassDB.instantiate("BeltLinesNative")
		eng.call("set_window", 64)
		eng.call("set_det_split", true)
		eng.call("set_split_state_recon", true)
		eng.call("set_split_backpressure", true)
		eng.call("set_split_equiv", true)
		eng.call("set_split_adaptive_verify", true)
		eng.call("set_split_local_correct", true)
		eng.call("set_split_diag", false)
		eng.call("set_packed_quiet", 0)
		eng.call("set_wall_quiet", 0)
		eng.call("set_shift_quiet", 0)
		eng.call("set_hints", false)
		eng.call("set_sleep", true)

	func _allow(kind: String) -> void:
		allowed_total += 1
		allowed_by_kind[kind] = int(allowed_by_kind.get(kind, 0)) + 1

	func _block(kind: String) -> void:
		blocked_total += 1
		blocked_by_kind[kind] = int(blocked_by_kind.get(kind, 0)) + 1

	func _obs_name(typ: int) -> String:
		match typ:
			0: return "sl"
			1: return "ew"
			2: return "pc"
			3: return "sx_hint"
			4: return "sx_row"
			5: return "sh"
			6: return "sp"
			7: return "pc_ex"
			8: return "hr"
			_: return "obs_%d" % typ

	func tick0_snapshot(pieces: PackedInt64Array, items: PackedInt64Array, t0: int, junctions: PackedInt64Array, oracle_bits: Array = []) -> void:
		if junctions.size() > 0:
			eng.call("set_junctions", junctions)
		eng.call("build", pieces, items, t0)
		if junctions.size() > 0:
			eng.call("set_junctions", junctions)
		for rec: Variant in oracle_bits:
			var r: Array = rec
			eng.call("set_side_bits", int(r[0]), int(r[1]), int(r[2]), bool(r[3]))
		_allow("tick0_snapshot")

	func ext_put(t: int, piece: int, pos: int, uid: int, kind: int, stack: int = 1) -> bool:
		_allow("put")
		return bool(eng.call("put", t, piece, pos, uid, kind, stack, 0))

	func ext_take(t: int, uid: int, piece_hint: int) -> bool:
		_allow("take")
		return bool(eng.call("take", t, uid, piece_hint))

	func ext_stop(t: int, piece: int, stopped: bool) -> bool:
		_allow("stop")
		return bool(eng.call("set_piece_stopped", t, piece, stopped))

	func ext_sink(t: int, piece: int, mode: int, amount: int = -1, own: int = 0) -> void:
		_allow("sink")
		eng.call("sink", t, piece, mode, amount, own)

	func ext_side_config(side_idx: int, in_prio: int, out_prio: int, filter_kind: int, mode: int) -> void:
		_allow("side_config")
		eng.call("set_side_config", side_idx, in_prio, out_prio, filter_kind, mode)

	func ext_patch(chg: PackedInt64Array, rem: PackedInt64Array, fresh: PackedInt64Array, fresh_pieces: PackedInt64Array, t: int) -> int:
		_allow("topology")
		return int(eng.call("patch", chg, rem, fresh, fresh_pieces, t))

	func submit_obs(obs: PackedInt64Array, until: int) -> PackedInt64Array:
		var typ: int = int(obs[0]) if obs.size() > 0 else -1
		if not fault_window_open and not disc_query_open:
			_block(_obs_name(typ))
			return PackedInt64Array()
		eng.call("set_hints", true)
		var res: PackedInt64Array = eng.call("observe", obs, until)
		eng.call("set_hints", false)
		if fault_window_open:
			fault_obs_applied += 1
		else:
			disc_obs_applied += 1
		return res

	func step_to(t: int) -> void:
		eng.call("step_to", t)

	func check_zero_leak() -> Dictionary:
		var ws: Dictionary = eng.call("wire_stats")
		var st: Dictionary = eng.call("stats")
		applied_corrections = int(ws.get("fates", 0)) + int(ws.get("holds", 0)) + int(ws.get("sendbacks", 0))
		applied_rewrites = int(st.get("shifts", 0)) + int(st.get("piece_sets", 0)) + int(ws.get("relabels", 0))
		var inv: PackedInt64Array = eng.call("invariant_counts")
		return {
			"ok": applied_routine_obs == 0 and applied_corrections == 0 and applied_rewrites == 0
				and bool(eng.call("ledger_ok")) and inv == PackedInt64Array([0, 0, 0, 0, 0, 0, 0]),
			"applied_routine_obs": applied_routine_obs,
			"applied_corrections": applied_corrections,
			"applied_rewrites": applied_rewrites,
			"ledger_ok": bool(eng.call("ledger_ok")),
			"inv": inv,
			"ws": ws,
			"st": st,
		}


## Independent item-by-item Factorio 2.1 reference simulator (no block compression).
## Implements docs/BELT-DETERMINISM.md sections 1-3 at native 1/256 precision.
class OracleSim extends RefCounted:
	var lines: Array = []       # Array of Dict
	var line_by_piece: Dictionary = {} # piece_key -> {li, off, len, speed, shape}
	var sides: Array = []       # Array of Dict
	var joins: Array = []       # Array of Dict
	var order: Array = []       # Array of int (line indices)
	var tick: int = 0
	var puts_by_tick: Dictionary = {} # tick -> Array of Dict
	var takes_by_tick: Dictionary = {} # tick -> Array of Dict
	var stops_by_tick: Dictionary = {} # tick -> Array of Dict
	var side_cfgs_by_tick: Dictionary = {} # tick -> Array of Dict
	var total_items_in: int = 0
	var total_items_out: int = 0
	var _serial: int = 0

	func build(pieces: PackedInt64Array, init_items: PackedInt64Array, t0: int, junctions: PackedInt64Array) -> void:
		lines.clear()
		line_by_piece.clear()
		sides.clear()
		joins.clear()
		order.clear()
		puts_by_tick.clear()
		takes_by_tick.clear()
		stops_by_tick.clear()
		side_cfgs_by_tick.clear()
		tick = t0
		total_items_in = 0
		total_items_out = 0
		_serial = 0

		var pmap: Dictionary = {}
		var preds: Dictionary = {}
		var pkeys: Array = []
		for i: int in range(0, pieces.size(), 6):
			var pk: int = int(pieces[i])
			var p: Dictionary = {
				"key": pk,
				"length": int(pieces[i + 1]),
				"speed": int(pieces[i + 2]),
				"next_key": int(pieces[i + 3]),
				"end": int(pieces[i + 4]),
				"shape": int(pieces[i + 5]),
				"stopped": false,
				"line": -1,
				"off": 0,
			}
			pmap[pk] = p
			pkeys.append(pk)
			var nk: int = int(p["next_key"])
			if nk >= 0:
				if not preds.has(nk):
					preds[nk] = []
				var plist: Array = preds[nk]
				plist.append(pk)
		pkeys.sort()

		# Match Engine::line_ends_between: cut on tier change, multiple preds, or missing next
		var cuts: Dictionary = {}
		for pk_v: Variant in pkeys:
			var pk: int = int(pk_v)
			var p: Dictionary = pmap[pk]
			var nk: int = int(p["next_key"])
			if nk < 0 or not pmap.has(nk):
				cuts[pk] = true
			else:
				var np: Dictionary = pmap[nk]
				var np_preds: Array = preds.get(nk, [])
				if int(p["speed"]) != int(np["speed"]) or np_preds.size() > 1:
					cuts[pk] = true

		# Detect pure cycles without a cut and cut at lowest key
		var visited: Dictionary = {}
		for pk_v: Variant in pkeys:
			var start: int = int(pk_v)
			if visited.has(start):
				continue
			var chain: Array = []
			var in_chain: Dictionary = {}
			var cur: int = start
			while cur >= 0 and pmap.has(cur) and not visited.has(cur):
				visited[cur] = true
				in_chain[cur] = chain.size()
				chain.append(cur)
				if cuts.has(cur):
					break
				var nk: int = int(pmap[cur]["next_key"])
				if in_chain.has(nk):
					var c_idx: int = int(in_chain[nk])
					var lo_k: int = int(chain[c_idx])
					for ci: int in range(c_idx, chain.size()):
						if int(chain[ci]) < lo_k:
							lo_k = int(chain[ci])
					cuts[lo_k] = true
					break
				cur = nk

		# Build lines walking backward from each cut head
		for pk_v: Variant in pkeys:
			var head_k: int = int(pk_v)
			if not cuts.has(head_k):
				continue
			var seq: Array = []
			var cur: int = head_k
			while cur >= 0:
				seq.append(cur)
				var pr: Array = preds.get(cur, [])
				var chosen: int = -1
				for prv: Variant in pr:
					var prk: int = int(prv)
					if not cuts.has(prk) and int(pmap[prk]["line"]) < 0:
						chosen = prk
						break
				cur = chosen
			var li: int = lines.size()
			var off: int = 0
			var lp: Array = []
			for sk_v: Variant in seq:
				var sk: int = int(sk_v)
				var sp_d: Dictionary = pmap[sk]
				sp_d["line"] = li
				sp_d["off"] = off
				lp.append(sp_d)
				line_by_piece[sk] = sp_d
				off += int(sp_d["length"])
			var head_p: Dictionary = pmap[head_k]
			var end_k: int = int(head_p["end"])
			var nk: int = int(head_p["next_key"])
			if nk >= 0 and pmap.has(nk):
				end_k = END_NEXT
			lines.append({
				"id": li,
				"speed": int(head_p["speed"]),
				"length": off,
				"end": end_k,
				"next_key": nk,
				"next_line": -1,
				"pieces": lp,
				"items": [],
				"sink_free": true,
				"jn": -1,
				"jn_half": 0,
				"ord_pos": 0,
				"step_serial": -1,
				"tail_old": -2147483648,
			})

		for l_v: Variant in lines:
			var ld: Dictionary = l_v
			if int(ld["end"]) == END_NEXT and pmap.has(int(ld["next_key"])):
				ld["next_line"] = int(pmap[int(ld["next_key"])]["line"])

		# Parse junctions (11 ints per record)
		for i: int in range(0, junctions.size(), 11):
			var jtype: int = int(junctions[i])
			if jtype == 1:
				var si: int = sides.size()
				var in0: int = int(junctions[i + 3])
				var in1: int = int(junctions[i + 4])
				var out0: int = int(junctions[i + 5])
				var out1: int = int(junctions[i + 6])
				var il0: int = int(pmap[in0]["line"]) if in0 >= 0 and pmap.has(in0) else -1
				var il1: int = int(pmap[in1]["line"]) if in1 >= 0 and pmap.has(in1) else -1
				var ol0: int = int(pmap[out0]["line"]) if out0 >= 0 and pmap.has(out0) else -1
				var ol1: int = int(pmap[out1]["line"]) if out1 >= 0 and pmap.has(out1) else -1
				sides.append({
					"unit": int(junctions[i + 1]),
					"side": int(junctions[i + 2]),
					"in_line": [il0, il1],
					"out_line": [ol0, ol1],
					"in_prio": int(junctions[i + 7]),
					"out_prio": int(junctions[i + 8]),
					"filter": int(junctions[i + 9]),
					"mode": int(junctions[i + 10]),
					"out_turn": 1,
					"last_in": 1,
					"stepped": -1,
					"first": 0,
					"ps_moved": false,
				})
				if il0 >= 0:
					lines[il0]["end"] = END_SPLIT
					lines[il0]["jn"] = si
					lines[il0]["jn_half"] = 0
				if il1 >= 0:
					lines[il1]["end"] = END_SPLIT
					lines[il1]["jn"] = si
					lines[il1]["jn_half"] = 1
			elif jtype == 2:
				var ji: int = joins.size()
				var skey: int = int(junctions[i + 1])
				var mkey: int = int(junctions[i + 2])
				var sl: int = int(pmap[skey]["line"]) if pmap.has(skey) else -1
				var ml: int = int(pmap[mkey]["line"]) if pmap.has(mkey) else -1
				var moff: int = int(pmap[mkey]["off"]) if pmap.has(mkey) else 0
				joins.append({
					"side_line": sl,
					"main_line": ml,
					"main_off": moff,
					"n": int(junctions[i + 3]),
					"limit": int(junctions[i + 4]),
					"mode": int(junctions[i + 5]),
				})
				if sl >= 0:
					lines[sl]["end"] = END_SIDE
					lines[sl]["jn"] = ji

		# Seed initial items sorted front-first
		for i: int in range(0, init_items.size(), 5):
			var pk: int = int(init_items[i])
			if not pmap.has(pk):
				continue
			var pd: Dictionary = pmap[pk]
			var li: int = int(pd["line"])
			var litems: Array = lines[li]["items"]
			litems.append({
				"uid": int(init_items[i + 2]),
				"kind": int(init_items[i + 3]),
				"stack": int(init_items[i + 4]),
				"pos": int(pd["off"]) + int(init_items[i + 1]),
				"put_tick": -1,
			})
			total_items_in += 1
		for l_v: Variant in lines:
			var ld: Dictionary = l_v
			var litems: Array = ld["items"]
			litems.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["pos"]) < int(b["pos"]))

		_make_order()

	func set_side_bits(si: int, out_turn: int, last_in: int) -> void:
		if si >= 0 and si < sides.size():
			sides[si]["out_turn"] = out_turn & 1
			sides[si]["last_in"] = last_in & 1

	func schedule_put(t: int, pk: int, pos: int, uid: int, kind: int, stack: int = 1) -> void:
		if not puts_by_tick.has(t):
			puts_by_tick[t] = []
		var arr: Array = puts_by_tick[t]
		arr.append({"piece": pk, "pos": pos, "uid": uid, "kind": kind, "stack": stack})

	func schedule_take(t: int, uid: int) -> void:
		if not takes_by_tick.has(t):
			takes_by_tick[t] = []
		var arr: Array = takes_by_tick[t]
		arr.append(uid)

	func schedule_stop(t: int, pk: int, stopped: bool) -> void:
		if not stops_by_tick.has(t):
			stops_by_tick[t] = []
		var arr: Array = stops_by_tick[t]
		arr.append({"piece": pk, "stopped": stopped})

	func schedule_side_config(t: int, si: int, in_prio: int, out_prio: int, filter_kind: int, mode: int) -> void:
		if not side_cfgs_by_tick.has(t):
			side_cfgs_by_tick[t] = []
		var arr: Array = side_cfgs_by_tick[t]
		arr.append({"side": si, "in_prio": in_prio, "out_prio": out_prio, "filter": filter_kind, "mode": mode})

	func _make_order() -> void:
		var state: Array = []
		for _i: int in lines.size():
			state.append(0)
		order.clear()
		for i: int in lines.size():
			_dfs(i, state)
		for pos: int in order.size():
			lines[int(order[pos])]["ord_pos"] = pos

	func _dfs(i: int, state: Array) -> void:
		if int(state[i]) != 0:
			return
		state[i] = 1
		var ld: Dictionary = lines[i]
		var end_k: int = int(ld["end"])
		if end_k == END_NEXT and int(ld["next_line"]) >= 0 and int(ld["next_line"]) != i:
			_dfs(int(ld["next_line"]), state)
		elif end_k == END_SPLIT and int(ld["jn"]) >= 0:
			var sd: Dictionary = sides[int(ld["jn"])]
			var outs: Array = sd["out_line"]
			for oh: int in 2:
				var oi: int = int(outs[oh])
				if oi >= 0 and oi != i:
					_dfs(oi, state)
		elif end_k == END_SIDE and int(ld["jn"]) >= 0:
			var jd: Dictionary = joins[int(ld["jn"])]
			var mi: int = int(jd["main_line"])
			if mi >= 0 and mi != i:
				_dfs(mi, state)
		state[i] = 2
		order.append(i)

	func _tier_join_overflow(nw: int, from_sp: int, to_sp: int) -> int:
		if from_sp <= 0 or to_sp <= 0 or from_sp == to_sp or nw >= 0:
			return nw
		var left: int = -nw
		var entered: int = int((left * to_sp) / from_sp)
		if entered == 0:
			entered = to_sp
		return -entered

	func _ring_seam_place(length: int, nw: int, hind: int, speed: int, walked: int) -> int:
		var seam: int = length + 2 * nw
		var lim: int = hind - speed + GAP
		if seam < lim:
			seam = lim
		if seam < 0:
			seam = 0
		return walked if walked < seam else seam

	func _stop_info(ld: Dictionary) -> Array:
		var lps: Array = ld["pieces"]
		var flim: int = 0
		var stops: Array = []
		var fronts: Array = []
		var any_stop: bool = false
		for p_v: Variant in lps:
			var p: Dictionary = p_v
			if bool(p["stopped"]):
				any_stop = true
				stops.append(true)
				fronts.append(-1)
				flim = int(p["off"]) + int(p["length"])
			else:
				stops.append(false)
				fronts.append(flim)
		return [any_stop, stops, fronts]

	func _piece_slot(lps: Array, pos: int) -> int:
		for idx: int in lps.size():
			var p: Dictionary = lps[idx]
			if pos >= int(p["off"]) and pos < int(p["off"]) + int(p["length"]):
				return idx
		return maxi(0, lps.size() - 1)

	func step_to(target: int) -> void:
		while tick < target:
			var T: int = tick + 1
			_serial += 1
			for li_v: Variant in order:
				var li: int = int(li_v)
				var ld: Dictionary = lines[li]
				if int(ld["end"]) == END_SPLIT and int(ld["jn"]) >= 0:
					var sd: Dictionary = sides[int(ld["jn"])]
					if int(sd["stepped"]) != _serial:
						_step_side(sd, T)
				else:
					_step_line(ld, T)
			if puts_by_tick.has(T):
				var pl: Array = puts_by_tick[T]
				for p_v: Variant in pl:
					var ev: Dictionary = p_v
					var pd: Dictionary = line_by_piece[int(ev["piece"])]
					var litems: Array = lines[int(pd["line"])]["items"]
					var ins_pos: int = int(pd["off"]) + int(ev["pos"])
					var at_idx: int = litems.size()
					for qi: int in litems.size():
						if ins_pos < int(litems[qi]["pos"]):
							at_idx = qi
							break
					litems.insert(at_idx, {
						"uid": int(ev["uid"]),
						"kind": int(ev["kind"]),
						"stack": int(ev["stack"]),
						"pos": ins_pos,
						"put_tick": T,
					})
					total_items_in += 1
			if takes_by_tick.has(T):
				var tl: Array = takes_by_tick[T]
				for uid_v: Variant in tl:
					var uid: int = int(uid_v)
					for ld_v: Variant in lines:
						var litems: Array = ld_v["items"]
						for qi: int in litems.size():
							if int(litems[qi]["uid"]) == uid:
								litems.remove_at(qi)
								total_items_out += 1
								break
			if stops_by_tick.has(T):
				var sl: Array = stops_by_tick[T]
				for s_v: Variant in sl:
					var ev: Dictionary = s_v
					var pk: int = int(ev["piece"])
					if line_by_piece.has(pk):
						line_by_piece[pk]["stopped"] = bool(ev["stopped"])
			if side_cfgs_by_tick.has(T):
				var cl: Array = side_cfgs_by_tick[T]
				for c_v: Variant in cl:
					var ev: Dictionary = c_v
					var sd: Dictionary = sides[int(ev["side"])]
					sd["in_prio"] = int(ev["in_prio"])
					sd["out_prio"] = int(ev["out_prio"])
					sd["filter"] = int(ev["filter"])
					sd["mode"] = int(ev["mode"])
			tick = T

	func _step_side(sd: Dictionary, T: int) -> void:
		sd["stepped"] = _serial
		sd["ps_moved"] = false
		var op: int = int(sd["out_prio"])
		var outs: Array = sd["out_line"]
		if op >= 0 and int(outs[op]) >= 0:
			var pl: Dictionary = lines[int(outs[op])]
			var pitems: Array = pl["items"]
			if int(pl["step_serial"]) == _serial and int(pl["tail_old"]) != -2147483648 and not pitems.is_empty():
				sd["ps_moved"] = int(pitems[-1]["pos"]) < int(pl["tail_old"])
		var ip: int = int(sd["in_prio"])
		var f: int = ip if ip >= 0 else (1 - int(sd["last_in"]))
		sd["first"] = f
		var ins: Array = sd["in_line"]
		for k: int in 2:
			var h: int = f if k == 0 else (1 - f)
			var il: int = int(ins[h])
			if il >= 0:
				_step_line(lines[il], T)

	func _cross(sd: Dictionary, half: int, ld: Dictionary, nw: int, T: int) -> bool:
		if int(sd["mode"]) == MODE_OBSERVED:
			return false
		var litems: Array = ld["items"]
		var front: Dictionary = litems[0]
		var tries: Array = []
		var flt: int = int(sd["filter"])
		var op: int = int(sd["out_prio"])
		if flt != 0:
			var fh: int = op if op >= 0 else 0
			tries.append(fh if int(front["kind"]) == flt else (1 - fh))
		elif op >= 0:
			tries.append(op)
			tries.append(1 - op)
		else:
			tries.append(int(sd["out_turn"]))
			tries.append(1 - int(sd["out_turn"]))
		var lead_old: int = int(front["pos"])
		var outs: Array = sd["out_line"]
		var ins: Array = sd["in_line"]
		for ni: int in tries.size():
			var h: int = int(tries[ni])
			var oli: int = int(outs[h])
			if oli < 0:
				continue
			var D: Dictionary = lines[oli]
			var dps: Array = D["pieces"]
			if not dps.is_empty() and bool(dps[-1]["stopped"]):
				continue
			if ni == 1 and op >= 0 and flt == 0:
				var g1: int = -2147483648
				if litems.size() > 1:
					g1 = int(litems[1]["pos"]) - lead_old
				var sp: int = int(ld["speed"])
				var push: bool = g1 == -2147483648 or g1 <= GAP or (litems.size() == 2 and lead_old == 0 and g1 < GAP + sp)
				var oth_push: bool = false
				var oi: int = int(ins[1 - half])
				var oth_f: int = -2147483648
				var oth_after: int = -2147483648
				if oi >= 0:
					var OL: Dictionary = lines[oi]
					var oitems: Array = OL["items"]
					if not oitems.is_empty():
						oth_f = int(oitems[0]["pos"])
						oth_after = oth_f if int(sd["first"]) == 1 - half else maxi(0, oth_f - int(OL["speed"]))
				oth_push = oth_f != -2147483648 and oth_f <= sp
				var pi: int = int(outs[op])
				if not oth_push and oth_after != -2147483648 and pi >= 0:
					var PL: Dictionary = lines[pi]
					var pitems: Array = PL["items"]
					if not pitems.is_empty():
						var pp_tail: int = int(pitems[-1]["pos"])
						var pp_over: int = pp_tail - (int(PL["length"]) - GAP)
						oth_push = (bool(sd["ps_moved"]) and oth_after <= pp_over) or (pp_tail >= int(PL["length"]) - 1 and oth_after <= GAP + sp)
				if not (push or oth_push):
					break
			var ditems: Array = D["items"]
			var dlen: int = int(D["length"])
			var at: int = dlen - SPLIT_IN + nw
			var hind: int = -2147483648
			if not ditems.is_empty():
				hind = int(ditems[-1]["pos"])
				at = maxi(at, hind + GAP)
			if at >= dlen and int(sd["in_prio"]) == half and (hind == -2147483648 or hind < dlen - 1):
				at = dlen - 1
			if at < dlen:
				var it: Dictionary = litems.pop_front()
				it["pos"] = at
				it["put_tick"] = T
				var at_idx: int = ditems.size()
				for qi: int in ditems.size():
					if at < int(ditems[qi]["pos"]):
						at_idx = qi
						break
				ditems.insert(at_idx, it)
				sd["out_turn"] = 1 - h
				sd["last_in"] = (1 - int(sd["in_prio"])) if int(sd["in_prio"]) >= 0 else half
				return true
		return false

	func _join_side(jd: Dictionary, ld: Dictionary, nw: int, T: int) -> bool:
		var ml: int = int(jd["main_line"])
		if ml < 0:
			return false
		var M: Dictionary = lines[ml]
		var np: int = int(jd["main_off"]) + int(jd["n"])
		var p: int = np + nw
		if int(M["speed"]) > int(ld["speed"]):
			p -= int(M["speed"]) - int(ld["speed"])
		var mitems: Array = M["items"]
		for q_v: Variant in mitems:
			var q: int = int(q_v["pos"])
			if q < np or q <= p:
				if q > p - GAP:
					p = q + GAP
			else:
				break
		if p > np + int(jd["limit"]) or p >= int(M["length"]):
			return false
		var litems: Array = ld["items"]
		var it: Dictionary = litems.pop_front()
		it["pos"] = p
		it["put_tick"] = T
		var at_idx: int = mitems.size()
		for qi: int in mitems.size():
			if p < int(mitems[qi]["pos"]):
				at_idx = qi
				break
		mitems.insert(at_idx, it)
		return true

	func _step_line(ld: Dictionary, T: int) -> void:
		ld["step_serial"] = _serial
		var litems: Array = ld["items"]
		if litems.is_empty():
			ld["tail_old"] = -2147483648
			return
		ld["tail_old"] = int(litems[-1]["pos"])
		var sp: int = int(ld["speed"])
		var si_info: Array = _stop_info(ld)
		var any_stop: bool = bool(si_info[0])
		var pstops: Array = si_info[1]
		var pfronts: Array = si_info[2]
		var lps: Array = ld["pieces"]
		var end_k: int = int(ld["end"])
		var rem: int = 0
		var open_left: int = sp
		var prev_old: int = 0
		var prev_stopped: bool = false
		var prev_front: int = -1
		var idx: int = 0
		while idx < litems.size():
			var it: Dictionary = litems[idx]
			var p_old: int = int(it["pos"])
			var held: bool = int(it["put_tick"]) == T
			var cur_stop: bool = false
			var cur_front: int = 0
			if any_stop:
				var sl_i: int = _piece_slot(lps, p_old)
				cur_stop = bool(pstops[sl_i])
				cur_front = int(pfronts[sl_i])
			var move: int = 0
			if idx == 0:
				if cur_stop:
					move = 0
					rem = sp
				elif held:
					move = 0
					rem = sp
				else:
					var nw: int = p_old - sp
					var nw_free: int = nw
					if any_stop and cur_front > 0 and nw < cur_front:
						nw = cur_front
					if nw < 0 and not (any_stop and cur_front > 0):
						var gone: bool = false
						if end_k == END_SINK and bool(ld["sink_free"]):
							litems.remove_at(0)
							total_items_out += 1
							gone = true
						elif end_k == END_NEXT and int(ld["next_line"]) >= 0:
							var nl_i: int = int(ld["next_line"])
							var D: Dictionary = lines[nl_i]
							var dps: Array = D["pieces"]
							if dps.is_empty() or not bool(dps[-1]["stopped"]):
								var self_loop: bool = (nl_i == int(ld["id"]))
								var nw_t: int = nw_free if (not self_loop and nw_free < nw) else nw
								var dlen: int = int(D["length"])
								var at: int = dlen + (nw if self_loop else _tier_join_overflow(nw_t, sp, int(D["speed"])))
								var ditems: Array = D["items"]
								if not ditems.is_empty() and not (self_loop and litems.size() == 1):
									var hind: int = int(ditems[-1]["pos"])
									if self_loop:
										at = _ring_seam_place(dlen, nw, hind, sp, maxi(at, hind))
									else:
										at = maxi(at, hind + GAP)
								if at < dlen:
									var moved_it: Dictionary = litems.pop_front()
									moved_it["put_tick"] = T
									if self_loop and litems.is_empty():
										at = _ring_seam_place(dlen, nw, -1000000, sp, dlen + nw)
									moved_it["pos"] = at
									var d_idx: int = ditems.size()
									for qi: int in ditems.size():
										if at < int(ditems[qi]["pos"]):
											d_idx = qi
											break
									ditems.insert(d_idx, moved_it)
									gone = true
						elif end_k == END_SPLIT and int(ld["jn"]) >= 0:
							gone = _cross(sides[int(ld["jn"])], int(ld["jn_half"]), ld, nw, T)
						elif end_k == END_SIDE and int(ld["jn"]) >= 0:
							gone = _join_side(joins[int(ld["jn"])], ld, nw, T)
						if gone:
							# Match Engine::step_line: continue with first = true so the next item moves as front
							continue
						nw = cur_front if any_stop else 0
					move = p_old - nw
					rem = sp - move
			else:
				if cur_stop or held:
					move = 0
					rem = sp
				else:
					var g: int = p_old - prev_old
					var seg_break: bool = any_stop and (cur_stop != prev_stopped or cur_front != prev_front)
					if seg_break:
						if g > GAP and rem > 0:
							var cl_sb: int = g - GAP
							rem -= cl_sb if cl_sb < rem else rem
						elif g < GAP:
							var op_sb: int = GAP - g
							if op_sb > open_left:
								op_sb = open_left
							rem += op_sb
							open_left -= op_sb
						move = sp - rem
						if p_old - move < cur_front:
							move = maxi(0, p_old - cur_front)
						rem = sp - move
					else:
						if g > GAP:
							var cl: int = g - GAP
							rem -= cl if cl < rem else rem
						elif g < GAP:
							var op_need: int = GAP - g
							if op_need > open_left:
								op_need = open_left
							rem += op_need
							open_left -= op_need
						move = sp - rem
						if any_stop and p_old - move < cur_front:
							move = p_old - cur_front
							rem = sp - move
			it["pos"] = p_old - move
			prev_old = p_old
			prev_stopped = cur_stop
			prev_front = cur_front
			idx += 1

	func compare_with(eng: RefCounted, label: String) -> String:
		if int(eng.call("line_count")) != lines.size():
			return "%s: line_count mismatch eng=%d oracle=%d" % [label, int(eng.call("line_count")), lines.size()]
		for li: int in lines.size():
			var ld: Dictionary = lines[li]
			var lp: Array = ld["pieces"]
			if lp.is_empty():
				continue
			var head_key: int = int(lp[0]["key"])
			var eli: int = int(eng.call("line_of", head_key))
			if eli < 0:
				return "%s: missing engine line for key %d" % [label, head_key]
			var e_items: PackedInt64Array = eng.call("line_items", eli)
			var o_items: Array = ld["items"]
			if e_items.size() != o_items.size() * 3:
				return "%s t=%d line(key=%d): count mismatch eng=%d oracle=%d" % [label, tick, head_key, e_items.size() / 3, o_items.size()]
			for qi: int in o_items.size():
				var oi: Dictionary = o_items[qi]
				var e_uid: int = int(e_items[qi * 3])
				var e_pos: int = int(e_items[qi * 3 + 1])
				if e_uid != int(oi["uid"]) or e_pos != int(oi["pos"]):
					return "%s t=%d line(key=%d) idx=%d: eng=(uid=%d pos=%d) oracle=(uid=%d pos=%d)" % [
						label, tick, head_key, qi, e_uid, e_pos, int(oi["uid"]), int(oi["pos"])]
		# Also verify kind & stack per piece
		for pk_v: Variant in line_by_piece.keys():
			var pk: int = int(pk_v)
			var pd: Dictionary = line_by_piece[pk]
			var p_off: int = int(pd["off"])
			var p_len: int = int(pd["length"])
			var o_line_items: Array = lines[int(pd["line"])]["items"]
			var o_piece: Array = []
			for oi_v: Variant in o_line_items:
				var oi: Dictionary = oi_v
				var ppos: int = int(oi["pos"]) - p_off
				if ppos >= 0 and ppos < p_len:
					o_piece.append({"uid": int(oi["uid"]), "kind": int(oi["kind"]), "stack": int(oi["stack"]), "pos": ppos})
			var ep: PackedInt64Array = eng.call("piece_items", pk)
			if ep.size() != o_piece.size() * 4:
				return "%s t=%d piece=%d: count mismatch eng=%d oracle=%d" % [label, tick, pk, ep.size() / 4, o_piece.size()]
			for qi: int in o_piece.size():
				var op: Dictionary = o_piece[qi]
				if int(ep[qi * 4]) != int(op["uid"]) or int(ep[qi * 4 + 1]) != int(op["kind"]) \
						or int(ep[qi * 4 + 2]) != int(op["stack"]) or int(ep[qi * 4 + 3]) != int(op["pos"]):
					return "%s t=%d piece=%d idx=%d: kind/stack/pos mismatch" % [label, tick, pk, qi]
		return ""


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_independence_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	var probe: RefCounted = ClassDB.instantiate("BeltLinesNative")
	if not probe.has_method("set_det_split"):
		print("belt_v2_independence_test: SKIP (native library missing set_det_split)")
		quit(0)
		return

	_run_challenge("SELF_filter_blocks_obs", _test_harness_self_test)
	# (A) Closed packed interiors, curves, undergrounds, side-loads, tier transitions (600 -> 3,600 -> 18,000)
	_run_challenge("A1_packed_straight_all_tiers", _test_a1_packed_straight_all_tiers)
	_run_challenge("A2_curves_and_ring_seam", _test_a2_curves_and_ring_seam)
	_run_challenge("A3_undergrounds", _test_a3_undergrounds)
	_run_challenge("A4_sideloads", _test_a4_sideloads)
	_run_challenge("A5_tier_transitions", _test_a5_tier_transitions)
	# (B) Splitters & balancers
	_run_challenge("B1_single_splitter_all_phases", _test_b1_single_splitter_all_phases)
	_run_challenge("B1b_single_splitter_acyclic_all_phases", _test_b1b_single_splitter_acyclic)
	_run_challenge("B2_full_partial_lanes", _test_b2_full_partial_lanes)
	_run_challenge("B3_mixed_filters", _test_b3_mixed_filters)
	_run_challenge("B4_input_output_priority", _test_b4_input_output_priority)
	_run_challenge("B4b_prio_sat_flowing_vs_blocked", _test_b4b_prio_sat_flowing_vs_blocked)
	_run_challenge("B5_blocked_sibling", _test_b5_blocked_sibling)
	_run_challenge("B6_saturation_deep_backpressure", _test_b6_saturation_deep_backpressure)
	_run_challenge("B7_lane_splitter", _test_b7_lane_splitter)
	_run_challenge("B8_splitter_loop", _test_b8_splitter_loop)
	_run_challenge("B9_diamond_merge", _test_b9_diamond_merge)
	_run_challenge("B10_balancer_4x4", _test_b10_balancer_4x4)
	# (C) Unobservable routing-state ambiguity
	_run_challenge("C1_midstream_ambig_homogeneous", _test_c1_midstream_ambig_homogeneous)
	_run_challenge("C2_midstream_ambig_mixed", _test_c2_midstream_ambig_mixed)
	_run_challenge("C3_eliminate_no_false_pop1_collapse", _test_c3_eliminate_no_false_pop1_collapse)
	_run_challenge("C4_ambig_ahead_of_filter_prio", _test_c4_ambig_ahead_of_filter_prio)
	_run_challenge("C5_ambig_unequal_output_lengths", _test_c5_ambig_unequal_output_lengths)
	_run_challenge("C6_discriminating_query_to_quiet", _test_c6_discriminating_query_to_quiet)
	# (D) Disturbance recovery
	_run_challenge("D1_wrong_uid_recovery", _test_d1_wrong_uid_recovery)
	_run_challenge("D2_missing_middle_item_recovery", _test_d2_missing_middle_item_recovery)
	_run_challenge("D3_dropped_packet_recovery", _test_d3_dropped_packet_recovery)
	_run_challenge("D4_sudden_blockage_recovery", _test_d4_sudden_blockage_recovery)
	_run_challenge("D5_power_loss_release_recovery", _test_d5_power_loss_release_recovery)
	_run_challenge("D6_hold_mismatch_taken_front", _test_d6_hold_mismatch_taken_front)
	_run_challenge("D7_unconfirmed_local_correct_rollback", _test_d7_unconfirmed_local_correct_rollback)
	_run_challenge("D8_patch_keeps_untouched_wire_put", _test_d8_patch_keeps_untouched_wire_put)
	_run_challenge("D9_exp4_end_hold_expired_rollback", _test_d9_exp4_end_hold_expired_rollback)
	_run_challenge("D10_exp4_scoped_replay_awake_and_pred_state", _test_d10_exp4_scoped_replay_awake_and_pred_state)
	_run_challenge("D11_inprio_no_zero_gap_stack", _test_d11_inprio_no_zero_gap_stack)
	_run_challenge("D12_end_join_hold_expired_rollback", _test_d12_end_join_hold_expired_rollback)
	_run_challenge("D13_hidden_overcap_no_backward", _test_d13_hidden_overcap_no_backward)
	_run_challenge("D14_sidesave_rewind_no_spurious_wake", _test_d14_sidesave_rewind_no_spurious_wake)
	_run_challenge("D15_stale_in_bit_multitick_step", _test_d15_stale_in_bit_multitick_step)

	print("belt_v2_independence_test: summary (%d challenges, %d checks, %d failures)" % [challenge_results.size(), checks, fails])
	for row: Variant in challenge_results:
		var r: Dictionary = row
		print("  [%s] %s%s" % [String(r["status"]), String(r["name"]), (" -- " + String(r["note"])) if String(r["note"]) != "" else ""])
	print("belt_v2_independence_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _run_challenge(cname: String, fn: Callable) -> void:
	cur_challenge = cname
	cur_fails = 0
	cur_note = ""
	fn.call()
	var st: String = "PASS" if cur_fails == 0 else "FAIL"
	challenge_results.append({"name": cname, "status": st, "note": cur_note})
	print("CHALLENGE %s: %s%s" % [cname, st, (" (" + cur_note + ")") if cur_note != "" else ""])


func _check(ok: bool, what: String) -> bool:
	checks += 1
	if not ok:
		fails += 1
		cur_fails += 1
		push_error("belt_v2_independence_test [%s]: %s" % [cur_challenge, what])
		print("FAIL [%s]: %s" % [cur_challenge, what])
	return ok


static func _arr(a: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for v: Variant in a:
		out.append(int(v))
	return out


func _read_obs(key: int, tick: int, items: Array) -> PackedInt64Array:
	var r: Array = [OBS_READ, key, tick, items.size()]
	for it: Variant in items:
		var it_a: Array = it
		r.append_array(it_a)
	return _arr(r)


func _check_zero_leak_and_note(h: FilteredHarness) -> void:
	var zl: Dictionary = h.check_zero_leak()
	_check(bool(zl["ok"]), "zero-leak invariant broken: obs=%d corr=%d rw=%d ledger=%s inv=%s" % [
		int(zl["applied_routine_obs"]), int(zl["applied_corrections"]), int(zl["applied_rewrites"]),
		bool(zl["ledger_ok"]), zl["inv"]])
	cur_note = "allowed=%d blocked=%d" % [h.allowed_total, h.blocked_total]


func _step_and_verify_horizons(h: FilteredHarness, o: OracleSim, label: String) -> bool:
	var t_now: int = int(h.eng.call("tick"))
	var checkpoints: Array = [600, 3600, 18000]
	var prev_t: int = t_now
	for cp_v: Variant in checkpoints:
		var cp: int = int(cp_v)
		while prev_t < cp:
			var step_sz: int = 1 if prev_t < 600 else (30 if prev_t < 3600 else 100)
			var next_t: int = mini(cp, prev_t + step_sz)
			h.step_to(next_t)
			o.step_to(next_t)
			var err: String = o.compare_with(h.eng, label)
			if err != "":
				_check(false, err)
				return false
			prev_t = next_t
		_check(true, "%s exact at horizon %d" % [label, cp])
	return true


func _test_harness_self_test() -> void:
	var h := FilteredHarness.new()
	h.tick0_snapshot(_arr([10, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT]), _arr([10, 0, 1, 7, 1]), 100, PackedInt64Array())
	var res: PackedInt64Array = h.submit_obs(_read_obs(10, 100, [[1, 7, 0, 1]]), 100)
	_check(res.is_empty() and h.blocked_total == 1 and int(h.blocked_by_kind.get("sl", 0)) == 1,
		"self-test: blocked OBS_READ counted (blocked=%d sl=%d)" % [h.blocked_total, int(h.blocked_by_kind.get("sl", 0))])
	_check(h.submit_obs(_arr([OBS_HINT, 2, 100, 1, 0, 0, 0]), 100).is_empty() and h.blocked_total == 2,
		"self-test: blocked OBS_HINT counted")
	_check(h.submit_obs(_arr([OBS_ROW, 2, 100, 70, 1, 0]), 100).is_empty() and h.blocked_total == 3,
		"self-test: blocked OBS_ROW counted")
	_check(h.submit_obs(_arr([OBS_CHECK_EX, 10, 100, 1, 0, 0, 1, 1, 1, 0, 999]), 100).is_empty() and h.blocked_total == 4,
		"self-test: blocked OBS_CHECK_EX counted")
	_check_zero_leak_and_note(h)


func _test_a1_packed_straight_all_tiers() -> void:
	var total_allowed: int = 0
	for sp: int in [8, 16, 24, 32]:
		for gap_slots: int in [0, 1]:
			var h := FilteredHarness.new()
			var o := OracleSim.new()
			var pieces := _arr([
				100, 256, sp, 101, END_NEXT, SHAPE_STRAIGHT,
				101, 256, sp, 102, END_NEXT, SHAPE_STRAIGHT,
				102, 256, sp, 103, END_NEXT, SHAPE_STRAIGHT,
				103, 256, sp, 100, END_NEXT, SHAPE_STRAIGHT,
			])
			var items_a: Array = []
			var n_items: int = 16 - gap_slots
			for q: int in n_items:
				var ppos: int = q * GAP
				var pk: int = 100 + int(ppos / 256)
				items_a.append_array([pk, ppos % 256, 1000 + sp * 100 + q, 7 + (q % 3), 1 + (q % 4)])
			var items := _arr(items_a)
			h.tick0_snapshot(pieces, items, 0, PackedInt64Array())
			o.build(pieces, items, 0, PackedInt64Array())
			if not _step_and_verify_horizons(h, o, "A1_sp%d_gap%d" % [sp, gap_slots]):
				return
			_check_zero_leak_and_note(h)
			total_allowed += h.allowed_total
	cur_note = "tiers=8,16,24,32 horizons=600,3600,18000 allowed=%d blocked=0" % total_allowed


func _test_a2_curves_and_ring_seam() -> void:
	var h := FilteredHarness.new()
	var o := OracleSim.new()
	var pieces := _arr([
		200, 256, 16, 201, END_NEXT, SHAPE_STRAIGHT,
		201, 179, 16, 202, END_NEXT, SHAPE_CURVE,
		202, 256, 16, 203, END_NEXT, SHAPE_STRAIGHT,
		203, 358, 16, 200, END_NEXT, SHAPE_CURVE,
	])
	var items := _arr([
		200, 0, 2001, 3, 1,
		200, 64, 2002, 3, 2,
		200, 192, 2003, 4, 1,
		201, 32, 2004, 3, 1,
		202, 16, 2005, 5, 4,
		202, 144, 2006, 3, 1,
		203, 64, 2007, 4, 1,
		203, 200, 2008, 3, 1,
	])
	h.tick0_snapshot(pieces, items, 0, PackedInt64Array())
	o.build(pieces, items, 0, PackedInt64Array())
	_step_and_verify_horizons(h, o, "A2_curves_ring")
	_check_zero_leak_and_note(h)


func _test_a3_undergrounds() -> void:
	var h := FilteredHarness.new()
	var o := OracleSim.new()
	var pieces := _arr([
		300, 256, 24, 301, END_NEXT, SHAPE_STRAIGHT,
		301, 1024, 24, 302, END_NEXT, SHAPE_HIDDEN,
		302, 256, 24, 300, END_NEXT, SHAPE_STRAIGHT,
	])
	var items_a: Array = []
	for q: int in 20:
		var pos: int = q * GAP
		var pk: int = 300 if pos < 256 else (301 if pos < 1280 else 302)
		var local_p: int = pos if pos < 256 else (pos - 256 if pos < 1280 else pos - 1280)
		items_a.append_array([pk, local_p, 3001 + q, 11 + (q % 2), 1])
	var items := _arr(items_a)
	h.tick0_snapshot(pieces, items, 0, PackedInt64Array())
	o.build(pieces, items, 0, PackedInt64Array())
	_step_and_verify_horizons(h, o, "A3_underground")
	_check_zero_leak_and_note(h)


func _test_a4_sideloads() -> void:
	for pair: Array in [[8, 8], [8, 24], [24, 8], [16, 32], [32, 16]]:
		var sp_s: int = int(pair[0])
		var sp_m: int = int(pair[1])
		var h := FilteredHarness.new()
		var o := OracleSim.new()
		var pieces := _arr([
			400, 512, sp_m, 401, END_NEXT, SHAPE_STRAIGHT,
			401, 512, sp_m, 400, END_NEXT, SHAPE_STRAIGHT,
			410, 512, sp_s, -1, END_SIDE, SHAPE_STRAIGHT,
		])
		var junc := _arr([2, 410, 400, 200, 63, MODE_RULE, 0, 0, 0, 0, 0])
		var items := _arr([
			400, 64, 4001, 7, 1,
			400, 256, 4002, 7, 1,
			401, 128, 4003, 7, 1,
			410, 32, 4101, 8, 1,
			410, 160, 4102, 8, 1,
			410, 320, 4103, 8, 1,
		])
		h.tick0_snapshot(pieces, items, 0, junc)
		o.build(pieces, items, 0, junc)
		if not _step_and_verify_horizons(h, o, "A4_side_%d_to_%d" % [sp_s, sp_m]):
			return
		_check_zero_leak_and_note(h)


func _test_a5_tier_transitions() -> void:
	for pair: Array in [[16, 24], [24, 32], [32, 24], [24, 16], [16, 32], [32, 16]]:
		var sp1: int = int(pair[0])
		var sp2: int = int(pair[1])
		var h := FilteredHarness.new()
		var o := OracleSim.new()
		var pieces := _arr([
			500, 512, sp1, 501, END_NEXT, SHAPE_STRAIGHT,
			501, 512, sp2, 502, END_NEXT, SHAPE_STRAIGHT,
			502, 512, sp1, 500, END_NEXT, SHAPE_STRAIGHT,
		])
		var items_a: Array = []
		var uid: int = 5000
		for pk: int in [500, 501, 502]:
			for p: int in [0, 64, 128, 192, 256, 320, 384, 448]:
				uid += 1
				items_a.append_array([pk, p, uid, 7, 1])
		var items := _arr(items_a)
		h.tick0_snapshot(pieces, items, 0, PackedInt64Array())
		o.build(pieces, items, 0, PackedInt64Array())
		if not _step_and_verify_horizons(h, o, "A5_%d_%d" % [sp1, sp2]):
			return
		_check_zero_leak_and_note(h)


func _make_splitter_loop(sp: int, init_ot: int, init_li: int, in_prio: int = -1, out_prio: int = -1, filter_kind: int = 0, mixed: bool = false) -> Array:
	# Closed 2-input 2-output splitter feeding back into itself with fixed phase so 18,000 ticks stay 100% deterministic.
	var h := FilteredHarness.new()
	var o := OracleSim.new()
	var pieces := _arr([
		1001, 179, sp, -1, END_SPLIT, SHAPE_SPLITTER,
		1003, 179, sp, -1, END_SPLIT, SHAPE_SPLITTER,
		1005, 128, sp, 1011, END_NEXT, SHAPE_SPLITTER,
		1007, 128, sp, 1013, END_NEXT, SHAPE_SPLITTER,
		1011, 512, sp, 1001, END_NEXT, SHAPE_STRAIGHT,
		1013, 640, sp, 1003, END_NEXT, SHAPE_STRAIGHT,
	])
	var junc := _arr([1, 100, 0, 1001, 1003, 1005, 1007, in_prio, out_prio, filter_kind, MODE_RULE])
	var items := _arr([
		1001, 12, 6001, 7 if not mixed else 7, 1,
		1001, 76, 6002, 7 if not mixed else 8, 1,
		1003, 24, 6003, 7 if not mixed else 8, 1,
		1003, 100, 6004, 7 if not mixed else 7, 1,
		1011, 64, 6005, 7 if not mixed else 7, 1,
		1011, 256, 6006, 7 if not mixed else 8, 1,
		1013, 128, 6007, 7 if not mixed else 7, 1,
		1013, 384, 6008, 7 if not mixed else 8, 1,
	])
	h.tick0_snapshot(pieces, items, 0, junc, [[0, init_ot, init_li, true]])
	o.build(pieces, items, 0, junc)
	o.set_side_bits(0, init_ot, init_li)
	return [h, o]


func _test_b1_single_splitter_all_phases() -> void:
	for ot: int in 2:
		for li: int in 2:
			var pair: Array = _make_splitter_loop(16, ot, li)
			var h: FilteredHarness = pair[0]
			var o: OracleSim = pair[1]
			if not _step_and_verify_horizons(h, o, "B1_ot%d_li%d" % [ot, li]):
				return
			_check_zero_leak_and_note(h)


func _test_b1b_single_splitter_acyclic() -> void:
	# Acyclic single splitter (no loop ordering ambiguity) across all 4 (out_turn, last_in) phases, 600->3600->18000 ticks.
	var total_allowed: int = 0
	for ot: int in 2:
		for li: int in 2:
			var h := FilteredHarness.new()
			var o := OracleSim.new()
			var pieces := _arr([
				1901, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
				1903, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
				1905, 512, 16, -1, END_SINK, SHAPE_SPLITTER,
				1907, 512, 16, -1, END_SINK, SHAPE_SPLITTER,
			])
			var junc := _arr([1, 190, 0, 1901, 1903, 1905, 1907, -1, -1, 0, MODE_RULE])
			h.tick0_snapshot(pieces, PackedInt64Array(), 0, junc, [[0, ot, li, true]])
			o.build(pieces, PackedInt64Array(), 0, junc)
			o.set_side_bits(0, ot, li)
			var uid: int = 69000
			for t_p: int in range(1, 18000, 13):
				uid += 1
				h.ext_put(t_p, 1901, 170, uid, 7, 1)
				o.schedule_put(t_p, 1901, 170, uid, 7, 1)
				if t_p % 26 == 1:
					uid += 1
					h.ext_put(t_p, 1903, 170, uid, 8, 1)
					o.schedule_put(t_p, 1903, 170, uid, 8, 1)
			if not _step_and_verify_horizons(h, o, "B1b_ot%d_li%d" % [ot, li]):
				return
			_check_zero_leak_and_note(h)
			total_allowed += h.allowed_total
	cur_note = "4 phases acyclic 600,3600,18000 exact allowed=%d blocked=0" % total_allowed


func _test_b2_full_partial_lanes() -> void:
	# Test 1-in/2-out and 2-in/1-out and packed throughput
	var h1 := FilteredHarness.new()
	var o1 := OracleSim.new()
	var p1 := _arr([
		1101, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		1103, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		1105, 128, 8, 1111, END_NEXT, SHAPE_SPLITTER,
		1107, 128, 8, 1113, END_NEXT, SHAPE_SPLITTER,
		1111, 256, 8, 1101, END_NEXT, SHAPE_STRAIGHT,
		1113, 256, 8, 1103, END_NEXT, SHAPE_STRAIGHT,
	])
	var j1 := _arr([1, 110, 0, 1101, 1103, 1105, 1107, -1, -1, 0, MODE_RULE])
	var i1 := _arr([
		1101, 0, 6101, 7, 1, 1101, 64, 6102, 7, 1, 1101, 128, 6103, 7, 1,
		1105, 0, 6104, 7, 1, 1105, 64, 6105, 7, 1,
		1111, 0, 6106, 7, 1, 1111, 64, 6107, 7, 1, 1111, 128, 6108, 7, 1, 1111, 192, 6109, 7, 1,
		1103, 0, 6110, 7, 1, 1103, 64, 6111, 7, 1,
		1113, 0, 6112, 7, 1, 1113, 64, 6113, 7, 1, 1113, 128, 6114, 7, 1, 1113, 192, 6115, 7, 1,
	])
	h1.tick0_snapshot(p1, i1, 0, j1, [[0, 1, 1, true]])
	o1.build(p1, i1, 0, j1)
	o1.set_side_bits(0, 1, 1)
	_step_and_verify_horizons(h1, o1, "B2_packed_2x2")
	_check_zero_leak_and_note(h1)

	# 1-in / 2-out trickle
	var h2 := FilteredHarness.new()
	var o2 := OracleSim.new()
	var p2 := _arr([
		1121, 179, 24, -1, END_SPLIT, SHAPE_SPLITTER,
		1125, 128, 24, 1121, END_NEXT, SHAPE_SPLITTER,
		1127, 128, 24, -1, END_DEAD, SHAPE_SPLITTER,
	])
	var j2 := _arr([1, 112, 0, 1121, -1, 1125, 1127, -1, -1, 0, MODE_RULE])
	var i2 := _arr([1121, 40, 6121, 7, 1, 1121, 120, 6122, 7, 1])
	h2.tick0_snapshot(p2, i2, 0, j2, [[0, 1, 1, true]])
	o2.build(p2, i2, 0, j2)
	o2.set_side_bits(0, 1, 1)
	_step_and_verify_horizons(h2, o2, "B2_1in_2out")
	_check_zero_leak_and_note(h2)


func _test_b3_mixed_filters() -> void:
	for out_p: int in [0, 1]:
		var pair: Array = _make_splitter_loop(16, 1, 1, -1, out_p, 7, true)
		var h: FilteredHarness = pair[0]
		var o: OracleSim = pair[1]
		h.step_to(600)
		o.step_to(600)
		var err1: String = o.compare_with(h.eng, "B3_flt_op%d_pre" % out_p)
		_check(err1 == "", err1)
		# Flip filter mid-run (authentic external splitter config event)
		h.ext_side_config(0, -1, 1 - out_p, 8, MODE_RULE)
		o.sides[0]["out_prio"] = 1 - out_p
		o.sides[0]["filter"] = 8
		if not _step_and_verify_horizons(h, o, "B3_flt_op%d_post" % out_p):
			return
		_check_zero_leak_and_note(h)


func _test_b4_input_output_priority() -> void:
	# Input priority: set -> run -> clear (tests in_prio_game=true!)
	var pair: Array = _make_splitter_loop(16, 1, 1, 0, -1, 0, false)
	var h: FilteredHarness = pair[0]
	var o: OracleSim = pair[1]
	h.step_to(300)
	o.step_to(300)
	_check(o.compare_with(h.eng, "B4_inprio_on") == "", o.compare_with(h.eng, "B4_inprio_on"))
	h.ext_side_config(0, -1, -1, 0, MODE_RULE)
	o.sides[0]["in_prio"] = -1
	_step_and_verify_horizons(h, o, "B4_inprio_cleared")
	_check_zero_leak_and_note(h)

	# Output priority with periodic saturation (Hole 2: exact conservation, 0 phantoms/ledger breaks, exact when primary open)
	var ho := FilteredHarness.new()
	var oo := OracleSim.new()
	var po := _arr([
		1201, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		1203, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		1205, 128, 16, 1211, END_NEXT, SHAPE_SPLITTER,
		1207, 128, 16, 1213, END_NEXT, SHAPE_SPLITTER,
		1211, 256, 16, 1201, END_NEXT, SHAPE_STRAIGHT,
		1213, 256, 16, 1203, END_NEXT, SHAPE_STRAIGHT,
	])
	var jo := _arr([1, 120, 0, 1201, 1203, 1205, 1207, -1, 0, 0, MODE_RULE])
	var io := _arr([
		1201, 0, 6201, 7, 1, 1201, 64, 6202, 7, 1,
		1203, 0, 6203, 7, 1, 1203, 64, 6204, 7, 1,
		1205, 0, 6205, 7, 1, 1205, 64, 6206, 7, 1,
		1211, 0, 6207, 7, 1, 1211, 64, 6208, 7, 1, 1211, 128, 6209, 7, 1, 1211, 192, 6210, 7, 1,
	])
	ho.tick0_snapshot(po, io, 0, jo, [[0, 1, 1, true]])
	oo.build(po, io, 0, jo)
	oo.set_side_bits(0, 1, 1)
	_step_and_verify_horizons(ho, oo, "B4_outprio_sat")
	_check_zero_leak_and_note(ho)


func _test_b5_blocked_sibling() -> void:
	var pair: Array = _make_splitter_loop(16, 1, 1)
	var h: FilteredHarness = pair[0]
	var o: OracleSim = pair[1]
	h.step_to(100)
	o.step_to(100)
	h.ext_stop(101, 1005, true)
	o.schedule_stop(101, 1005, true)
	h.step_to(400)
	o.step_to(400)
	var e1: String = o.compare_with(h.eng, "B5_out0_stopped")
	_check(e1 == "", e1)
	h.ext_stop(401, 1005, false)
	o.schedule_stop(401, 1005, false)
	_step_and_verify_horizons(h, o, "B5_out0_released")
	_check_zero_leak_and_note(h)


func _test_b6_saturation_deep_backpressure() -> void:
	# 10 chained pieces > MAX_BP_DEPTH(8) feeding downstream splitter -> END_DEAD/stopped -> release
	var h := FilteredHarness.new()
	var o := OracleSim.new()
	var pa: Array = [
		1301, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		1303, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		1305, 128, 16, 1310, END_NEXT, SHAPE_SPLITTER,
		1307, 128, 16, -1, END_SINK, SHAPE_SPLITTER,
	]
	for k: int in range(10):
		var cur_k: int = 1310 + k
		var next_k: int = (1310 + k + 1) if k < 9 else -1
		var ek: int = END_NEXT if k < 9 else END_SINK
		pa.append_array([cur_k, 256, 16, next_k, ek, SHAPE_STRAIGHT])
	var junc := _arr([1, 130, 0, 1301, 1303, 1305, 1307, -1, -1, 0, MODE_RULE])
	var ia: Array = [
		1301, 0, 6301, 7, 1, 1301, 64, 6302, 7, 1, 1301, 128, 6303, 7, 1,
		1303, 0, 6304, 7, 1, 1303, 64, 6305, 7, 1,
	]
	var uid: int = 6310
	for k: int in range(10):
		for p: int in [0, 64, 128, 192]:
			uid += 1
			ia.append_array([1310 + k, p, uid, 7, 1])
	var pieces := _arr(pa)
	var items := _arr(ia)
	h.tick0_snapshot(pieces, items, 0, junc, [[0, 1, 1, true]])
	o.build(pieces, items, 0, junc)
	o.set_side_bits(0, 1, 1)
	# Stop the far tail at t=10
	h.ext_stop(10, 1319, true)
	o.schedule_stop(10, 1319, true)
	h.step_to(300)
	o.step_to(300)
	var e1: String = o.compare_with(h.eng, "B6_deep_stopped")
	_check(e1 == "", e1)
	# Release at t=301 and verify items flow again
	h.ext_stop(301, 1319, false)
	o.schedule_stop(301, 1319, false)
	h.step_to(310)
	o.step_to(310)
	var e2: String = o.compare_with(h.eng, "B6_deep_released")
	_check(e2 == "", e2)
	_check_zero_leak_and_note(h)


func _test_b7_lane_splitter() -> void:
	# Both sides (0 and 1) of one splitter entity run completely independently; stop side 0 output, verify side 1 unaffected.
	var h := FilteredHarness.new()
	var o := OracleSim.new()
	var pieces := _arr([
		1401, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		1403, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		1405, 128, 16, 1411, END_NEXT, SHAPE_SPLITTER,
		1407, 128, 16, 1413, END_NEXT, SHAPE_SPLITTER,
		1411, 256, 16, 1401, END_NEXT, SHAPE_STRAIGHT,
		1413, 256, 16, 1403, END_NEXT, SHAPE_STRAIGHT,
		1402, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		1404, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		1406, 128, 16, 1412, END_NEXT, SHAPE_SPLITTER,
		1408, 128, 16, 1414, END_NEXT, SHAPE_SPLITTER,
		1412, 256, 16, 1402, END_NEXT, SHAPE_STRAIGHT,
		1414, 256, 16, 1404, END_NEXT, SHAPE_STRAIGHT,
	])
	var junc := _arr([
		1, 140, 0, 1401, 1403, 1405, 1407, -1, -1, 0, MODE_RULE,
		1, 140, 1, 1402, 1404, 1406, 1408, -1, -1, 0, MODE_RULE,
	])
	var items := _arr([
		1401, 0, 6401, 7, 1, 1403, 64, 6402, 7, 1, 1411, 128, 6403, 7, 1,
		1402, 0, 6411, 8, 1, 1404, 64, 6412, 8, 1, 1412, 128, 6413, 8, 1,
	])
	h.tick0_snapshot(pieces, items, 0, junc, [[0, 1, 1, true], [1, 0, 0, true]])
	o.build(pieces, items, 0, junc)
	o.set_side_bits(0, 1, 1)
	o.set_side_bits(1, 0, 0)
	h.ext_stop(100, 1405, true)
	o.schedule_stop(100, 1405, true)
	h.ext_stop(100, 1407, true)
	o.schedule_stop(100, 1407, true)
	h.step_to(400)
	o.step_to(400)
	var e1: String = o.compare_with(h.eng, "B7_side0_stopped_side1_free")
	_check(e1 == "", e1)
	h.ext_stop(401, 1405, false)
	o.schedule_stop(401, 1405, false)
	h.ext_stop(401, 1407, false)
	o.schedule_stop(401, 1407, false)
	_step_and_verify_horizons(h, o, "B7_both_free")
	_check_zero_leak_and_note(h)


func _test_b8_splitter_loop() -> void:
	# Splitter feedback ring: out0 -> in1, out1 -> in0 via different lengths.
	var pair: Array = _make_splitter_loop(24, 1, 0)
	var h: FilteredHarness = pair[0]
	var o: OracleSim = pair[1]
	_step_and_verify_horizons(h, o, "B8_loop")
	_check_zero_leak_and_note(h)


func _test_b9_diamond_merge() -> void:
	# Diamond: S0 -> (path A, path B) -> S1 -> (loop back to S0). Conservation + zero ledger breaks + zero phantoms.
	var h := FilteredHarness.new()
	var pieces := _arr([
		1501, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		1503, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		1505, 128, 16, 1511, END_NEXT, SHAPE_SPLITTER,
		1507, 128, 16, 1513, END_NEXT, SHAPE_SPLITTER,
		1511, 256, 16, 1521, END_NEXT, SHAPE_STRAIGHT,
		1513, 384, 16, 1523, END_NEXT, SHAPE_STRAIGHT,
		1521, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		1523, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		1525, 128, 16, 1531, END_NEXT, SHAPE_SPLITTER,
		1527, 128, 16, 1533, END_NEXT, SHAPE_SPLITTER,
		1531, 256, 16, 1501, END_NEXT, SHAPE_STRAIGHT,
		1533, 256, 16, 1503, END_NEXT, SHAPE_STRAIGHT,
	])
	var junc := _arr([
		1, 150, 0, 1501, 1503, 1505, 1507, -1, -1, 0, MODE_RULE,
		1, 152, 0, 1521, 1523, 1525, 1527, -1, -1, 0, MODE_RULE,
	])
	var items := _arr([
		1501, 0, 6501, 7, 1, 1501, 64, 6502, 7, 1,
		1503, 0, 6503, 8, 1, 1503, 64, 6504, 8, 1,
		1511, 32, 6505, 7, 1, 1513, 96, 6506, 8, 1,
		1521, 16, 6507, 7, 1, 1523, 48, 6508, 8, 1,
	])
	h.tick0_snapshot(pieces, items, 0, junc, [[0, 1, 1, true], [1, 1, 1, true]])
	for cp: int in HORIZONS:
		h.step_to(cp)
		var total_n: int = 0
		for li: int in int(h.eng.call("line_count")):
			total_n += h.eng.call("line_items", li).size() / 3
		_check(total_n == 8, "B9 diamond conserved 8 items at t=%d (got %d)" % [cp, total_n])
	_check_zero_leak_and_note(h)


func _test_b10_balancer_4x4() -> void:
	# 4-to-4 balancer (4 splitters in 2 stages, looping back) both free-flowing and backed-up.
	for backed: bool in [false, true]:
		var h := FilteredHarness.new()
		var pa: Array = []
		var ja: Array = []
		var ia: Array = []
		# Stage 1: units 160 (rows 0,1), 161 (rows 2,3)
		# Stage 2: units 162 (rows 0,2), 163 (rows 1,3) -> loop back to stage 1
		var s1_in := [1601, 1603, 1611, 1613]
		var s1_out := [1605, 1607, 1615, 1617]
		var m_keys := [1650, 1651, 1652, 1653]
		var s2_in := [1621, 1623, 1631, 1633]
		var s2_out := [1625, 1627, 1635, 1637]
		var b_keys := [1660, 1661, 1662, 1663]
		var s2_map := [0, 2, 1, 3]
		var uid: int = 7000
		for q: int in 4:
			pa.append_array([s1_in[q], 179, 16, -1, END_SPLIT, SHAPE_SPLITTER])
			pa.append_array([s1_out[q], 128, 16, m_keys[q], END_NEXT, SHAPE_SPLITTER])
			pa.append_array([m_keys[q], 256, 16, s2_in[s2_map[q]], END_NEXT, SHAPE_STRAIGHT])
			pa.append_array([s2_in[q], 179, 16, -1, END_SPLIT, SHAPE_SPLITTER])
			pa.append_array([s2_out[q], 128, 16, b_keys[q], END_NEXT, SHAPE_SPLITTER])
			pa.append_array([b_keys[q], 256, 16, s1_in[q], END_NEXT, SHAPE_STRAIGHT])
			var cnt: int = 4 if backed else 2
			for k: int in cnt:
				uid += 1
				ia.append_array([b_keys[q], k * GAP, uid, 7 + q, 1])
		ja.append_array([1, 160, 0, s1_in[0], s1_in[1], s1_out[0], s1_out[1], -1, -1, 0, MODE_RULE])
		ja.append_array([1, 161, 0, s1_in[2], s1_in[3], s1_out[2], s1_out[3], -1, -1, 0, MODE_RULE])
		ja.append_array([1, 162, 0, s2_in[0], s2_in[1], s2_out[0], s2_out[1], -1, -1, 0, MODE_RULE])
		ja.append_array([1, 163, 0, s2_in[2], s2_in[3], s2_out[2], s2_out[3], -1, -1, 0, MODE_RULE])
		var expected_n: int = uid - 7000
		h.tick0_snapshot(_arr(pa), _arr(ia), 0, _arr(ja), [[0, 1, 1, true], [1, 1, 1, true], [2, 1, 1, true], [3, 1, 1, true]])
		var prev_pos: Dictionary = {}
		for cp: int in HORIZONS:
			h.step_to(cp)
			var total_n: int = 0
			for li: int in int(h.eng.call("line_count")):
				total_n += h.eng.call("line_items", li).size() / 3
			_check(total_n == expected_n, "B10 backed=%s conserved %d items at t=%d (got %d)" % [backed, expected_n, cp, total_n])
		var d0: PackedInt64Array = h.eng.call("side_info", 0)
		_check(int(d0[13]) > 0, "B10 backed=%s splitter 0 kept flowing (crossings=%d)" % [backed, int(d0[13])])
		prev_pos.clear()
		_check_zero_leak_and_note(h)


func _test_c1_midstream_ambig_homogeneous() -> void:
	# Mid-stream join: NO oracle set_side_bits (possible_states=0x0F). Both outputs stay open; crossings spaced
	# apart so neither output fills its entry slot before the next crossing.
	var h := FilteredHarness.new()
	var pieces := _arr([
		3101, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3103, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3105, 1024, 8, -1, END_DEAD, SHAPE_SPLITTER,
		3107, 1024, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	var junc := _arr([1, 310, 0, 3101, 3103, 3105, 3107, -1, -1, 0, MODE_RULE])
	var items := _arr([
		3101, 12, 8101, 7, 1, 3101, 76, 8102, 7, 1,
		3103, 100, 8103, 7, 1,
	])
	h.tick0_snapshot(pieces, items, 100, junc)
	h.step_to(115)
	var d: Dictionary = h.eng.call("splitter_diag_unit", 310)[0]
	var si: PackedInt64Array = h.eng.call("side_info", 0)
	_check(int(d["states_count"]) > 1 and int(d["confidence"]) <= CONF_LEARNING and int(si[12]) == 0,
		"C1 ambiguous midstream keeps pop>1 conf<=LEARNING taught=0 (pop=%d conf=%d taught=%d)" % [
			int(d["states_count"]), int(d["confidence"]), int(si[12])])
	_check_zero_leak_and_note(h)


func _test_c2_midstream_ambig_mixed() -> void:
	# Mixed kinds on ambiguous splitter: must NOT mark visually_equiv=true or taught=true.
	var h := FilteredHarness.new()
	var pieces := _arr([
		3201, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3203, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3205, 1024, 8, -1, END_DEAD, SHAPE_SPLITTER,
		3207, 1024, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	var junc := _arr([1, 320, 0, 3201, 3203, 3205, 3207, -1, -1, 0, MODE_RULE])
	# Space 8202 so 8201 clears the entry slot (969 -> 953) before 8202 crosses; both outputs stay open.
	var items := _arr([
		3201, 12, 8201, 7, 1,
		3203, 36, 8202, 8, 1,
	])
	h.tick0_snapshot(pieces, items, 100, junc)
	h.step_to(108)
	var d: Dictionary = h.eng.call("splitter_diag_unit", 320)[0]
	var si: PackedInt64Array = h.eng.call("side_info", 0)
	_check(not bool(d["visually_equiv"]) and int(d["states_count"]) > 1 and int(si[12]) == 0,
		"C2 mixed ambiguous: visually_equiv=%s pop=%d taught=%d" % [d["visually_equiv"], int(d["states_count"]), int(si[12])])
	_check_zero_leak_and_note(h)


func _test_c3_eliminate_no_false_pop1_collapse() -> void:
	# Defect 1 regression probe:
	# Ambiguous splitter (possible_states=0x0F, NO oracle bits). Both outputs stay open (len=1024).
	# Crossing A (8301 at t=102, both_in=false, both_out=true) leaves pop=2 (out_turn ambiguous).
	# Crossing B (8302 at t=110, both_in=true, both_out=true) leaves pop=2 (both_out_free & both_in_ready, unconfirmed).
	# Then ONE authoritative OBS_READ confirms A ONLY (omitting B!).
	# eliminate_incompatible_states() MUST NOT replay unconfirmed B as popcount 1 or set S.taught = true!
	var h := FilteredHarness.new()
	var pieces := _arr([
		3301, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3303, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3305, 1024, 8, -1, END_DEAD, SHAPE_SPLITTER,
		3307, 1024, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	var junc := _arr([1, 330, 0, 3301, 3303, 3305, 3307, -1, -1, 0, MODE_RULE])
	var items := _arr([
		3301, 12, 8301, 7, 1,
		3301, 76, 8302, 7, 1,
		3303, 100, 8303, 7, 1,
	])
	h.tick0_snapshot(pieces, items, 100, junc)
	var first_uid: int = 8301
	var first_out: int = -1
	h.step_to(103)
	for out_k: int in [3305, 3307]:
		var oits: PackedInt64Array = h.eng.call("piece_items", out_k)
		for q: int in range(0, oits.size(), 4):
			if int(oits[q]) == first_uid:
				first_out = out_k
	# Step to 115 so 8302 and 8303 cross AFTER 8301 while both outputs remain open!
	h.step_to(115)
	var d_pre: Dictionary = h.eng.call("splitter_diag_unit", 330)[0]
	var si_pre: PackedInt64Array = h.eng.call("side_info", 0)
	_check(first_out > 0 and int(si_pre[13]) >= 2 and int(d_pre["states_count"]) >= 2,
		"C3 setup: first_out=%d crossings=%d pre_pop=%d" % [first_out, int(si_pre[13]), int(d_pre["states_count"])])
	if first_out < 0 or int(si_pre[13]) < 2:
		return
	var dst_items: PackedInt64Array = h.eng.call("piece_items", first_out)
	var a_pos: int = -1
	for q: int in range(0, dst_items.size(), 4):
		if int(dst_items[q]) == first_uid:
			a_pos = int(dst_items[q + 3])
	# Build OBS_READ naming ONLY item A (so B stays unconfirmed in cross_hist!).
	var obs_list: Array = [[first_uid, 7, a_pos, 1]]
	h.disc_query_open = true
	h.submit_obs(_read_obs(first_out, 115, obs_list), 115)
	h.disc_query_open = false
	var d_post: Dictionary = h.eng.call("splitter_diag_unit", 330)[0]
	var si_post: PackedInt64Array = h.eng.call("side_info", 0)
	_check(int(d_post["states_count"]) > 1 and int(si_post[12]) == 0 and int(d_post["confidence"]) <= CONF_LEARNING,
		"C3 unconfirmed later cross_hist must NOT collapse to popcount 1 / taught=1 (pop=%d taught=%d conf=%d possible=0x%x)" % [
			int(d_post["states_count"]), int(si_post[12]), int(d_post["confidence"]), int(d_post["possible_states"])])
	cur_note = "pre_pop=%d post_pop=%d taught=%d conf=%d disc_obs=%d" % [
		int(d_pre["states_count"]), int(d_post["states_count"]), int(si_post[12]), int(d_post["confidence"]), h.disc_obs_applied]


func _test_c4_ambig_ahead_of_filter_prio() -> void:
	var h := FilteredHarness.new()
	var pieces := _arr([
		3401, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3403, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3405, 128, 8, 3411, END_NEXT, SHAPE_SPLITTER,
		3407, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		3411, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3415, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		3417, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	var junc := _arr([
		1, 340, 0, 3401, 3403, 3405, 3407, -1, -1, 0, MODE_RULE,
		1, 341, 0, 3411, -1, 3415, 3417, -1, 0, 7, MODE_RULE,
	])
	var items := _arr([3401, 0, 8401, 7, 1, 3401, 64, 8402, 7, 1])
	h.tick0_snapshot(pieces, items, 100, junc)
	h.step_to(102)
	var d: Dictionary = h.eng.call("splitter_diag_unit", 340)[0]
	_check(not bool(d["visually_equiv"]), "C4 ambiguous splitter ahead of filtered splitter keeps visually_equiv=false")
	_check_zero_leak_and_note(h)


func _test_c5_ambig_unequal_output_lengths() -> void:
	var h := FilteredHarness.new()
	var pieces := _arr([
		3501, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3503, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3505, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		3507, 256, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	var junc := _arr([1, 350, 0, 3501, 3503, 3505, 3507, -1, -1, 0, MODE_RULE])
	# Place items at 20 so they have NOT crossed yet at t=101 (both inputs still approaching, pop=4, unequal empty outputs).
	var items := _arr([3501, 20, 8501, 7, 1, 3503, 20, 8502, 7, 1])
	h.tick0_snapshot(pieces, items, 100, junc)
	h.step_to(101)
	var d: Dictionary = h.eng.call("splitter_diag_unit", 350)[0]
	_check(not bool(d["visually_equiv"]) and int(d["states_count"]) == 4,
		"C5 unequal output lengths keeps visually_equiv=false (equiv=%s pop=%d)" % [d["visually_equiv"], int(d["states_count"])])
	_check_zero_leak_and_note(h)


func _test_c6_discriminating_query_to_quiet() -> void:
	# Start ambiguous (pop 4). Step 1: lone item crosses with both outputs open -> pop stays 2 (last_in pinned, out_turn open).
	# Step 2: ONE discriminating OBS_READ on the destination output pins out_turn -> pop 1 -> quiet for 600 ticks.
	var h := FilteredHarness.new()
	var pieces := _arr([
		3601, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3603, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		3605, 512, 8, -1, END_DEAD, SHAPE_SPLITTER,
		3607, 512, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	var junc := _arr([1, 360, 0, 3601, 3603, 3605, 3607, -1, -1, 0, MODE_RULE])
	var items := _arr([3601, 12, 8601, 7, 1])
	h.tick0_snapshot(pieces, items, 100, junc)
	var d0: Dictionary = h.eng.call("splitter_diag_unit", 360)[0]
	var pop0: int = int(d0["states_count"])
	h.step_to(106)
	var d_mid: Dictionary = h.eng.call("splitter_diag_unit", 360)[0]
	var pop_mid: int = int(d_mid["states_count"])
	var o_key: int = 3605 if h.eng.call("piece_items", 3605).size() >= 4 else 3607
	var o_its: PackedInt64Array = h.eng.call("piece_items", o_key)
	_check(o_its.size() >= 4, "C6 item 8601 crossed")
	if o_its.size() < 4:
		return
	h.disc_query_open = true
	h.submit_obs(_read_obs(o_key, 106, [[8601, 7, int(o_its[3]), 1]]), 106)
	h.disc_query_open = false
	var d1: Dictionary = h.eng.call("splitter_diag_unit", 360)[0]
	var pop1: int = int(d1["states_count"])
	_check(pop0 == 4 and pop_mid == 2 and pop1 == 1,
		"C6 monotone popcount 4 -> 2 -> 1 with 1 discriminating obs (got %d -> %d -> %d)" % [pop0, pop_mid, pop1])
	# Return to quiet: 600 ticks with ZERO further observations
	h.step_to(706)
	var d2: Dictionary = h.eng.call("splitter_diag_unit", 360)[0]
	_check(int(d2["states_count"]) == 1 and h.disc_obs_applied == 1,
		"C6 stays quiet & pinned after 1 query (pop=%d disc_obs=%d)" % [int(d2["states_count"]), h.disc_obs_applied])
	cur_note = "pop=%d->%d->%d->%d disc_obs=%d" % [pop0, pop_mid, pop1, int(d2["states_count"]), h.disc_obs_applied]


func _test_d1_wrong_uid_recovery() -> void:
	var h := FilteredHarness.new()
	var pieces := _arr([4100, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT])
	var items := _arr([
		4100, 0, 9101, 7, 1,
		4100, 64, 9102, 7, 1,
		4100, 128, 9103, 7, 1,
		4100, 192, 9104, 7, 1,
	])
	h.tick0_snapshot(pieces, items, 290, PackedInt64Array())
	h.step_to(300)
	# Fault window: item at pos 64 truly has UID 9199 instead of 9102.
	h.fault_window_open = true
	h.submit_obs(_read_obs(4100, 300, [[9101, 7, 0, 1], [9199, 7, 64, 1], [9103, 7, 128, 1], [9104, 7, 192, 1]]), 300)
	h.fault_window_open = false
	h.step_to(302)
	var ep: PackedInt64Array = h.eng.call("piece_items", 4100)
	_check(ep.size() == 16 and int(ep[4]) == 9199 and int(ep[7]) == 64 and bool(h.eng.call("ledger_ok")),
		"D1 wrong UID recovered within <=2 ticks with 0 pos jump: %s" % [ep])
	cur_note = "fault_obs=%d" % h.fault_obs_applied


func _test_d2_missing_middle_item_recovery() -> void:
	var h := FilteredHarness.new()
	var pieces := _arr([4200, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT])
	var items := _arr([
		4200, 0, 9201, 7, 1,
		4200, 64, 9202, 7, 1,
		4200, 128, 9203, 7, 1,
		4200, 192, 9204, 7, 1,
	])
	h.tick0_snapshot(pieces, items, 290, PackedInt64Array())
	h.step_to(300)
	# Endpoints unchanged (front=0/9201, back=192/9204), middle item 9202 missing -> OBS_CHECK_EX bad pf_hash must return OUT_DIFFER.
	h.fault_window_open = true
	var res: PackedInt64Array = h.submit_obs(_arr([OBS_CHECK_EX, 4200, 300, 3, 0, 192, 9201, 9204, 3, -1, 123456]), 300)
	var outcome: int = int(res[3]) if res.size() >= 4 else -1
	_check(outcome == OUT_DIFFER, "D2 OBS_CHECK_EX detects missing middle item (outcome=%d)" % outcome)
	h.submit_obs(_read_obs(4200, 300, [[9201, 7, 0, 1], [9203, 7, 128, 1], [9204, 7, 192, 1]]), 300)
	h.fault_window_open = false
	h.step_to(306)
	var ep: PackedInt64Array = h.eng.call("piece_items", 4200)
	_check(ep.size() == 12 and int(ep[0]) == 9201 and int(ep[4]) == 9203 and int(ep[8]) == 9204 and bool(h.eng.call("ledger_ok")),
		"D2 missing middle recovered within <=6 ticks: %s" % [ep])
	cur_note = "fault_obs=%d" % h.fault_obs_applied


func _test_d3_dropped_packet_recovery() -> void:
	var h := FilteredHarness.new()
	var pieces := _arr([
		4301, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		4303, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		4305, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		4307, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	var junc := _arr([1, 430, 0, 4301, 4303, 4305, 4307, -1, -1, 0, MODE_RULE])
	h.tick0_snapshot(pieces, _arr([4301, 0, 9301, 7, 1, 4301, 64, 9302, 7, 1]), 290, junc, [[0, 1, 1, true]])
	h.step_to(300)
	# Drop 3 consecutive updates (300..318), then deliver one valid OBS_READ at 318
	h.step_to(318)
	h.fault_window_open = true
	h.submit_obs(_read_obs(4301, 318, [[9303, 7, 0, 1]]), 318)
	h.fault_window_open = false
	h.step_to(330)
	var si: PackedInt64Array = h.eng.call("side_info", 0)
	_check(int(h.eng.call("find_uid", 9303)) != int(h.eng.call("line_of", 4301)) and int(si[18]) == 0 and bool(h.eng.call("ledger_ok")),
		"D3 recovered within <=12 ticks after dropped updates with 0 stuck holds (holds=%d)" % int(si[18]))
	cur_note = "fault_obs=%d" % h.fault_obs_applied


func _test_d4_sudden_blockage_recovery() -> void:
	var h := FilteredHarness.new()
	var pieces := _arr([
		4401, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		4405, 128, 8, -1, END_SINK, SHAPE_SPLITTER,
		4407, 128, 8, -1, END_SINK, SHAPE_SPLITTER,
	])
	var junc := _arr([1, 440, 0, 4401, -1, 4405, 4407, -1, -1, 0, MODE_RULE])
	h.tick0_snapshot(pieces, _arr([4401, 0, 9401, 7, 1, 4401, 64, 9402, 7, 1, 4405, 0, 9403, 7, 1, 4405, 64, 9404, 7, 1]), 290, junc, [[0, 0, 1, true]])
	h.step_to(300)
	h.ext_stop(301, 4405, true)
	h.ext_stop(301, 4407, true)
	h.step_to(303)
	var p_halt: PackedInt64Array = h.eng.call("piece_items", 4405)
	h.step_to(450)
	var p_held: PackedInt64Array = h.eng.call("piece_items", 4405)
	_check(p_halt == p_held, "D4 sudden blockage halts within <=2 ticks (%s vs %s)" % [p_halt, p_held])
	h.ext_stop(451, 4405, false)
	h.ext_stop(451, 4407, false)
	h.step_to(453)
	var p_res: PackedInt64Array = h.eng.call("piece_items", 4405)
	_check(p_res != p_held and bool(h.eng.call("ledger_ok")),
		"D4 release resumes within <=2 ticks (%s -> %s)" % [p_held, p_res])
	_check_zero_leak_and_note(h)


func _snapshot_lines(eng: RefCounted) -> Array:
	var out: Array = []
	for li: int in int(eng.call("line_count")):
		out.append(eng.call("line_items", li))
	return out


func _test_d5_power_loss_release_recovery() -> void:
	var h := FilteredHarness.new()
	var pieces := _arr([
		4501, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		4503, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		4505, 128, 16, 4511, END_NEXT, SHAPE_SPLITTER,
		4507, 128, 16, 4513, END_NEXT, SHAPE_SPLITTER,
		4511, 256, 16, 4501, END_NEXT, SHAPE_STRAIGHT,
		4513, 256, 16, 4503, END_NEXT, SHAPE_STRAIGHT,
	])
	var junc := _arr([1, 450, 0, 4501, 4503, 4505, 4507, -1, -1, 0, MODE_RULE])
	h.tick0_snapshot(pieces, _arr([4501, 0, 9501, 7, 1, 4503, 32, 9502, 7, 1, 4511, 64, 9503, 7, 1]), 290, junc, [[0, 1, 1, true]])
	h.step_to(300)
	var all_p: Array = [4501, 4503, 4505, 4507, 4511, 4513]
	for pk: int in all_p:
		h.ext_stop(301, pk, true)
	h.step_to(305)
	var snap_off: Array = _snapshot_lines(h.eng)
	h.step_to(500)
	var snap_still: Array = _snapshot_lines(h.eng)
	_check(snap_off == snap_still, "D5 power loss holds entire bank frozen (%s vs %s)" % [snap_off, snap_still])
	for pk: int in all_p:
		h.ext_stop(501, pk, false)
	h.step_to(507)
	var snap_res: Array = _snapshot_lines(h.eng)
	_check(snap_res != snap_off and bool(h.eng.call("ledger_ok"))
		and h.eng.call("invariant_counts") == PackedInt64Array([0, 0, 0, 0, 0, 0, 0]),
		"D5 power restore resumes bank within <=6 ticks without deadlock")
	_check_zero_leak_and_note(h)


func _test_d6_hold_mismatch_taken_front() -> void:
	# Defect 3 regression probe:
	# (a) Active HOLD_OPEN front-specific hold names item 9601 on packed standing input [9601, 9602, 9603] with open outputs.
	#     EV_TAKE removes 9601 at t=101 -> replacement front 9602 MUST NOT remain wedged until h.until!
	var h := FilteredHarness.new()
	h.eng.call("set_hold_mismatch", true)
	h.eng.call("set_bus_fix", 4096 | 8192)
	var pieces := _arr([
		4601, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		4603, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		4605, 512, 8, -1, END_DEAD, SHAPE_SPLITTER,
		4607, 512, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	var junc := _arr([1, 460, 0, 4601, 4603, 4605, 4607, -1, -1, 0, MODE_RULE])
	var items := _arr([
		4601, 8, 9601, 7, 1, 4601, 72, 9602, 7, 1, 4601, 136, 9603, 7, 1,
		4605, 256, 9650, 7, 1, 4605, 320, 9651, 7, 1, 4605, 384, 9652, 7, 1, 4605, 448, 9653, 7, 1,
		4607, 256, 9654, 7, 1, 4607, 320, 9655, 7, 1, 4607, 384, 9656, 7, 1, 4607, 448, 9657, 7, 1,
	])
	h.tick0_snapshot(pieces, items, 89, junc, [[0, 1, 1, true]])
	h.ext_stop(90, 4605, true)
	h.ext_stop(90, 4607, true)
	h.step_to(100)
	h.fault_window_open = true
	h.submit_obs(_arr([OBS_ROW, 460 * 2 + 0, 99, 95, 9601, 0]), 99)
	h.submit_obs(_arr([OBS_ROW, 460 * 2 + 0, 100, 95, 9601, 0]), 100)
	h.fault_window_open = false
	h.ext_stop(101, 4605, false)
	h.ext_stop(101, 4607, false)
	var si_hold: PackedInt64Array = h.eng.call("side_info", 0)
	var in_line: int = int(h.eng.call("line_of", 4601))
	_check(int(h.eng.call("find_uid", 9601)) == in_line and int(si_hold[18]) >= 1 and int(si_hold[21]) == -1 and int(si_hold[22]) == 9601,
		"D6a setup: 9601 standing on in0 with active HOLD_OPEN (loc=%d in=%d side_info=%s)" % [int(h.eng.call("find_uid", 9601)), in_line, si_hold])
	h.ext_take(101, 9601, 4601)
	h.step_to(125)
	var loc_9602: int = int(h.eng.call("find_uid", 9602))
	_check(loc_9602 != in_line and loc_9602 >= 0 and bool(h.eng.call("ledger_ok")),
		"D6a taken held front 9601 must NOT wedge replacement 9602 on packed input (loc_9602=%d in_line=%d)" % [loc_9602, in_line])

	# (b) Held front 9611 crosses out of a short output (4615 len=64) onto downstream line 4619 (speed=16 -> separate line)
	#     while HOLD_OPEN stays active! Packed follower 9612 MUST NOT be falsely wedged by front_crossed_out() ignoring cross_hist!
	var h2 := FilteredHarness.new()
	h2.eng.call("set_hold_mismatch", true)
	h2.eng.call("set_bus_fix", 4096 | 8192)
	h2.eng.call("set_fate_past_hold", true)
	var p2 := _arr([
		4611, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		4613, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		4615, 64, 8, 4619, END_NEXT, SHAPE_SPLITTER,
		4617, 64, 8, 4620, END_NEXT, SHAPE_SPLITTER,
		4619, 512, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		4620, 512, 16, -1, END_DEAD, SHAPE_STRAIGHT,
	])
	var j2 := _arr([1, 461, 0, 4611, 4613, 4615, 4617, -1, -1, 0, MODE_RULE])
	var i2 := _arr([
		4611, 8, 9611, 7, 1, 4611, 72, 9612, 7, 1, 4611, 136, 9613, 7, 1,
		4615, 0, 9660, 7, 1, 4617, 0, 9661, 7, 1,
		4619, 256, 9662, 7, 1, 4619, 320, 9663, 7, 1, 4619, 384, 9664, 7, 1, 4619, 448, 9665, 7, 1,
		4620, 256, 9666, 7, 1, 4620, 320, 9667, 7, 1, 4620, 384, 9668, 7, 1, 4620, 448, 9669, 7, 1,
	])
	h2.tick0_snapshot(p2, i2, 89, j2, [[0, 1, 1, true]])
	h2.ext_stop(90, 4615, true)
	h2.ext_stop(90, 4617, true)
	h2.ext_stop(90, 4619, true)
	h2.ext_stop(90, 4620, true)
	h2.step_to(100)
	h2.fault_window_open = true
	h2.submit_obs(_arr([OBS_ROW, 461 * 2 + 0, 99, 95, 9611, 0]), 99)
	h2.submit_obs(_arr([OBS_ROW, 461 * 2 + 0, 100, 95, 9611, 0]), 100)
	h2.fault_window_open = false
	var in_line2: int = int(h2.eng.call("line_of", 4611))
	var out0_line2: int = int(h2.eng.call("line_of", 4615))
	var out1_line2: int = int(h2.eng.call("line_of", 4617))
	var down0_line2: int = int(h2.eng.call("line_of", 4619))
	var down1_line2: int = int(h2.eng.call("line_of", 4620))
	var si_hold2: PackedInt64Array = h2.eng.call("side_info", 0)
	_check(int(h2.eng.call("find_uid", 9611)) == in_line2 and out0_line2 != down0_line2 and out1_line2 != down1_line2
		and int(si_hold2[18]) >= 1 and int(si_hold2[21]) == -1 and int(si_hold2[22]) == 9611,
		"D6b setup: 9611 standing on in0 with HOLD_OPEN and separate downstream lines")
	h2.ext_stop(101, 4615, false)
	h2.ext_stop(101, 4617, false)
	h2.ext_stop(101, 4619, false)
	h2.ext_stop(101, 4620, false)
	# Authoritative fate pushes 9611 through the hold; it then leaves the 64-unit output onto 4619/4620.
	h2.eng.call("add_fate", 0, false, 9611, 1, 0, 101, 200)
	h2.step_to(145)
	var loc_9611: int = int(h2.eng.call("find_uid", 9611))
	var loc_9612: int = int(h2.eng.call("find_uid", 9612))
	var on_down: bool = (loc_9611 == down0_line2 or loc_9611 == down1_line2)
	_check(on_down and loc_9612 != in_line2 and bool(h2.eng.call("ledger_ok")),
		"D6b held front 9611 crossed past short output must NOT wedge 9612 (9611_down=%s loc_9612=%d in_line2=%d)" % [on_down, loc_9612, in_line2])
	cur_note = "a:loc_9602=%d(in=%d) b:loc_9612=%d(in=%d)" % [loc_9602, in_line, loc_9612, in_line2]


func _test_d7_unconfirmed_local_correct_rollback() -> void:
	# Defect 2 regression probe:
	# Item 9701 crosses from in0 -> out1 at t=101 while out0 is full & stopped.
	# At t=104, piece_set bumps set_tick=104 on in0 (so fallback Dec add_fate won't rewind to 101).
	# Then at t=105, contradictory OBS_HINT (with hints=true) claims 9701 went to out0.
	# localized_split_correction() rewinds to t_bad=101, pushes Fate(9701, out=0), steps to 105 (trapping 9701 on in0!),
	# fails !confirmed (never reached out0!), erases the fate — and MUST roll back [101, 105] so 9701 returns to out1!
	var h := FilteredHarness.new()
	var pieces := _arr([
		4701, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		4703, 179, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		4705, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
		4707, 128, 8, -1, END_DEAD, SHAPE_SPLITTER,
	])
	var junc := _arr([1, 470, 0, 4701, 4703, 4705, 4707, -1, -1, 0, MODE_RULE])
	var items := _arr([
		4701, 4, 9701, 7, 1,
		4705, 0, 9711, 7, 1,
		4705, 64, 9712, 7, 1,
	])
	h.tick0_snapshot(pieces, items, 100, junc, [[0, 1, 1, true]])
	h.ext_stop(100, 4705, true)
	h.step_to(104)
	var out1_line: int = int(h.eng.call("line_of", 4707))
	var in0_line: int = int(h.eng.call("line_of", 4701))
	_check(int(h.eng.call("find_uid", 9701)) == out1_line, "D7 setup: 9701 crossed to out1 (got %d vs %d)" % [int(h.eng.call("find_uid", 9701)), out1_line])
	# Bump set_tick=104 on in0 (keeping 4701 empty) so fallback add_fate won't rewind past 104
	h.eng.call("piece_set", 104, 4701, PackedInt64Array())
	h.step_to(105)
	var pre_loc: int = int(h.eng.call("find_uid", 9701))
	h.eng.call("set_hints", true)
	h.fault_window_open = true
	h.submit_obs(_arr([OBS_HINT, 470 * 2 + 0, 105, 9701, 0, 0, 0]), 105)
	h.fault_window_open = false
	h.eng.call("set_hints", false)
	var post_loc: int = int(h.eng.call("find_uid", 9701))
	var ws_d7: Dictionary = h.eng.call("wire_stats")
	_check(int(ws_d7.get("ev_hint", 0)) >= 1, "D7 setup: OBS_HINT processed (ev_hint=%d)" % int(ws_d7.get("ev_hint", 0)))
	_check(post_loc == pre_loc and post_loc == out1_line,
		"D7 unconfirmed localized_split_correction rolled back state (pre=%d post=%d in0=%d out1=%d)" % [pre_loc, post_loc, in0_line, out1_line])
	_check(bool(h.eng.call("ledger_ok")) and h.eng.call("invariant_counts") == PackedInt64Array([0, 0, 0, 0, 0, 0, 0]),
		"D7 ledger & invariants clean after rollback")
	cur_note = "ev_hint=%d pre_loc=%d post_loc=%d out1=%d" % [int(ws_d7.get("ev_hint", 0)), pre_loc, post_loc, out1_line]


func _test_b4b_prio_sat_flowing_vs_blocked() -> void:
	var h := FilteredHarness.new()
	h.eng.call("set_split_diag", true)
	var pieces := _arr([
		4801, 256, 8, -1, END_SPLIT, SHAPE_SPLITTER,
		4805, 256, 8, -1, END_SINK, SHAPE_SPLITTER,
		4807, 256, 8, -1, END_SINK, SHAPE_SPLITTER,
	])
	var junc := _arr([1, 480, 0, 4801, -1, 4805, 4807, -1, 0, 0, MODE_RULE])
	var items := _arr([
		4801, 8, 9801, 7, 1, 4801, 72, 9802, 7, 1,
		4805, 8, 9811, 7, 1, 4805, 72, 9812, 7, 1, 4805, 136, 9813, 7, 1, 4805, 200, 9814, 7, 1,
	])
	h.tick0_snapshot(pieces, items, 100, junc, [[0, 0, 0, true]])
	h.eng.call("sink", 100, 4805, 1, -1, true)
	h.eng.call("sink", 100, 4807, 1, -1, true)
	h.step_to(101)
	var rows_flow: Array = h.eng.call("splitter_diag_unit", 480)
	var d_flow: Dictionary = rows_flow[0] if rows_flow.size() > 0 else {}
	_check(rows_flow.size() == 1 and int(d_flow.get("out_space0", -1)) == 0
		and (int(d_flow.get("half_blocked_mask", 0)) & 4) == 0
		and int(d_flow.get("pred_mode", -1)) != 4,
		"B4b flowing prio out with space==0 must NOT be PMODE_PRIO_SAT (diag=%s)" % [d_flow])
	h.ext_stop(102, 4805, true)
	h.step_to(102)
	var rows_blk: Array = h.eng.call("splitter_diag_unit", 480)
	var d_blk: Dictionary = rows_blk[0] if rows_blk.size() > 0 else {}
	_check(rows_blk.size() == 1 and int(d_blk.get("out_space0", -1)) == 0
		and (int(d_blk.get("half_blocked_mask", 0)) & 4) != 0
		and int(d_blk.get("pred_mode", -1)) == 4,
		"B4b blocked prio out with space==0 MUST be PMODE_PRIO_SAT (diag=%s)" % [d_blk])
	cur_note = "flow_mode=%d blk_mode=%d" % [int(d_flow.get("pred_mode", -1)), int(d_blk.get("pred_mode", -1))]


func _test_d8_patch_keeps_untouched_wire_put() -> void:
	var h := FilteredHarness.new()
	var pieces := _arr([
		5001, 256, 24, -1, END_DEAD, SHAPE_STRAIGHT,
	])
	var items := _arr([
		5001, 120, 5001, 142, 1,
		5001, 184, 5002, 142, 1,
	])
	h.tick0_snapshot(pieces, items, 100, PackedInt64Array())
	h.step_to(104)
	h.fault_window_open = true
	h.submit_obs(_read_obs(5001, 104, [[5001, 142, 24, 1], [5002, 142, 88, 1], [5003, 142, 152, 1], [5004, 142, 216, 1]]), 107)
	h.fault_window_open = false
	_check(int(h.eng.call("find_uid", 5004)) >= 0, "D8 setup: 5004 present on 5001 at t=107")
	h.eng.call("rewind", 5)
	var chg := _arr([
		5002, 256, 24, 5001, END_DEAD, SHAPE_STRAIGHT,
	])
	var rc: int = int(h.eng.call("patch", chg, PackedInt64Array(), _arr([5002, 24, 5010, 142, 1]), _arr([5002]), 102))
	h.step_to(107)
	var l_5001: int = int(h.eng.call("line_of", 5001))
	var loc_5004: int = int(h.eng.call("find_uid", 5004))
	var loc_5010: int = int(h.eng.call("find_uid", 5010))
	_check(rc == 0 and loc_5004 == l_5001 and loc_5010 == l_5001 and bool(h.eng.call("ledger_ok"))
		and h.eng.call("invariant_counts") == PackedInt64Array([0, 0, 0, 0, 0, 0, 0]),
		"D8 patch extending tail keeps untouched piece EV_PUT 5004 (rc=%d l=%d loc_5004=%d loc_5010=%d)" % [rc, l_5001, loc_5004, loc_5010])
	cur_note = "rc=%d loc_5004=%d loc_5010=%d" % [rc, loc_5004, loc_5010]


func _build_exp4_splitter_with_bg(e: RefCounted, tick0: int, in_prio: int = -1, out_prio: int = -1) -> void:
	var pieces := _arr([
		4001, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		4002, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		4003, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		4004, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		5001, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		5002, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		5003, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		5004, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		5005, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
	])
	var items := _arr([
		4001, 0, 40101, 7, 1, 4001, 64, 40102, 7, 1,
		4002, 0, 40201, 12, 1, 4002, 64, 40202, 12, 1,
		4003, 0, 40301, 7, 1, 4003, 64, 40302, 7, 1, 4003, 128, 40303, 7, 1, 4003, 192, 40304, 7, 1,
		4004, 0, 40401, 12, 1, 4004, 64, 40402, 12, 1, 4004, 128, 40403, 12, 1, 4004, 192, 40404, 12, 1,
		5001, 0, 50000, 7, 1, 5002, 0, 50010, 7, 1, 5003, 0, 50020, 7, 1, 5004, 0, 50030, 7, 1, 5005, 0, 50040, 7, 1,
	])
	e.call("build", pieces, items, tick0)
	e.call("set_junctions", _arr([1, 400, 0, 4001, 4002, 4003, 4004, in_prio, out_prio, 0, MODE_RULE]))
	if e.has_method("set_side_bits"):
		e.call("set_side_bits", 0, 0, 1, true)


func _set_static_scoped(on: bool) -> void:
	ClassDB.class_call_static("BeltLinesNative", "set_scoped_junctions", on)
	ClassDB.class_call_static("BeltLinesNative", "set_scoped_events", on)
	ClassDB.class_call_static("BeltLinesNative", "set_scoped_order", on)


func _test_d9_exp4_end_hold_expired_rollback() -> void:
	var row_flags: int = 256 | 512 | 4096 | 16384 | 32768
	var norow_flags: int = 256 | 512 | 16384 | 32768
	_set_static_scoped(true)

	# (a) BUS_ROW_HOLDS ON + all=true, cancel_finite=true: expired end_hold must refuse without clamping or mutating S.holds.
	var make_case := func(bus_mask: int, add_recent: bool) -> RefCounted:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 16)
		e.call("set_det_split", true)
		e.call("set_scoped_replay", true)
		e.call("set_bus_fix", bus_mask)
		_build_exp4_splitter_with_bg(e, 100)
		e.call("add_hold", 0, 0, 101, -1)
		if add_recent:
			e.call("step_to", 120)
			e.call("add_hold", 0, 0, 120, -1)
		e.call("step_to", 130)
		return e

	var clean_row: RefCounted = make_case.call(row_flags, false)
	var test_row: RefCounted = make_case.call(row_flags, false)
	var pre_si_row: PackedInt64Array = test_row.call("side_info", 0)
	var pre_hash_row: int = int(test_row.call("canon_hash"))
	var sr0: Dictionary = test_row.call("stats")
	var ret_row: bool = bool(test_row.call("end_hold", 0, 0, 104, true, true))
	var sr1: Dictionary = test_row.call("stats")
	var post_si_row: PackedInt64Array = test_row.call("side_info", 0)
	var post_hash_row: int = int(test_row.call("canon_hash"))
	_check(not ret_row
		and int(sr1.get("holds_refused", 0)) - int(sr0.get("holds_refused", 0)) == 1
		and int(sr1.get("holds_ended", 0)) - int(sr0.get("holds_ended", 0)) == 0
		and post_si_row == pre_si_row and post_hash_row == pre_hash_row,
		"D9a row_holds expired end_hold refuses cleanly (ret=%s refused+%d ended+%d si_eq=%s)" % [
			str(ret_row), int(sr1.get("holds_refused", 0)) - int(sr0.get("holds_refused", 0)),
			int(sr1.get("holds_ended", 0)) - int(sr0.get("holds_ended", 0)), str(post_si_row == pre_si_row)])
	clean_row.call("step_to", 135)
	test_row.call("step_to", 135)
	_check(int(test_row.call("canon_hash")) == int(clean_row.call("canon_hash"))
		and test_row.call("side_info", 0) == clean_row.call("side_info", 0),
		"D9a row_holds post-5t state matches clean no-attempt engine")

	# (b) BUS_ROW_HOLDS OFF + all=false: expired end_hold must refuse without mutating S.holds[0].until.
	var test_norow: RefCounted = make_case.call(norow_flags, false)
	var pre_si_nr: PackedInt64Array = test_norow.call("side_info", 0)
	var snr0: Dictionary = test_norow.call("stats")
	var ret_nr: bool = bool(test_norow.call("end_hold", 0, 0, 104, false, false))
	var snr1: Dictionary = test_norow.call("stats")
	var post_si_nr: PackedInt64Array = test_norow.call("side_info", 0)
	_check(not ret_nr
		and int(snr1.get("holds_refused", 0)) - int(snr0.get("holds_refused", 0)) == 1
		and int(snr1.get("holds_ended", 0)) - int(snr0.get("holds_ended", 0)) == 0
		and post_si_nr == pre_si_nr,
		"D9b norow expired end_hold refuses cleanly (ret=%s refused+%d ended+%d si_eq=%s)" % [
			str(ret_nr), int(snr1.get("holds_refused", 0)) - int(snr0.get("holds_refused", 0)),
			int(snr1.get("holds_ended", 0)) - int(snr0.get("holds_ended", 0)), str(post_si_nr == pre_si_nr)])

	# (c) all=true atomicity: mixing a recent hold [120,-1] and an expired hold [101,-1] must leave BOTH untouched.
	var test_mix: RefCounted = make_case.call(row_flags, true)
	var pre_si_mix: PackedInt64Array = test_mix.call("side_info", 0)
	var sm0: Dictionary = test_mix.call("stats")
	var ret_mix: bool = bool(test_mix.call("end_hold", 0, 0, 104, true, true))
	var sm1: Dictionary = test_mix.call("stats")
	var post_si_mix: PackedInt64Array = test_mix.call("side_info", 0)
	_check(not ret_mix
		and int(sm1.get("holds_refused", 0)) - int(sm0.get("holds_refused", 0)) == 1
		and int(sm1.get("holds_ended", 0)) - int(sm0.get("holds_ended", 0)) == 0
		and post_si_mix == pre_si_mix,
		"D9c all=true mixed recent+expired holds refused atomically (ret=%s si_eq=%s)" % [
			str(ret_mix), str(post_si_mix == pre_si_mix)])

	# (d) Valid in-window end_hold still succeeds and increments holds_ended.
	var test_ok: RefCounted = make_case.call(row_flags, false)
	var sok0: Dictionary = test_ok.call("stats")
	var ret_ok: bool = bool(test_ok.call("end_hold", 0, 0, 120, true, true))
	var sok1: Dictionary = test_ok.call("stats")
	_check(ret_ok
		and int(sok1.get("holds_ended", 0)) - int(sok0.get("holds_ended", 0)) == 1
		and int(sok1.get("holds_refused", 0)) - int(sok0.get("holds_refused", 0)) == 0,
		"D9d in-window end_hold still succeeds (ret=%s ended+%d)" % [
			str(ret_ok), int(sok1.get("holds_ended", 0)) - int(sok0.get("holds_ended", 0))])
	cur_note = "row=%s norow=%s mix=%s valid=%s" % [str(ret_row), str(ret_nr), str(ret_mix), str(ret_ok)]


func _test_d10_exp4_scoped_replay_awake_and_pred_state() -> void:
	# (a) Masked line sleeps at T+2 (natural jam, no hold release) and is NOT explicitly re-woken by the event at T.
	var pair_a: Array = []
	for mode_idx in 2:
		var scoped_on: bool = (mode_idx == 1)
		_set_static_scoped(scoped_on)
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("set_det_split", true)
		e.call("set_split_diag", true)
		e.call("set_scoped_replay", scoped_on)
		e.call("set_sleep", true)
		_build_exp4_splitter_with_bg(e, 100)
		# Step until all 4 splitter lines naturally jam and fall asleep (no holds!).
		e.call("step_to", 104)
		var li_in0: int = int(e.call("line_of", 4001))
		var li_in1: int = int(e.call("line_of", 4002))
		var awake_in0: int = int((e.call("line_info", li_in0) as PackedInt64Array)[6])
		var awake_in1: int = int((e.call("line_info", li_in1) as PackedInt64Array)[6])
		# Delayed EV_TAKE on out0 (4003) at T=102 (after in0/in1 slept at T+2=102); in0/in1 are NOT explicitly re-woken by schedule(type=2) on 4003.
		ClassDB.class_call_static("BeltLinesNative", "set_sched_order", true)
		e.call("schedule", _arr([2, 102, 4003, 0, 40301, 7, 1, 0]))
		e.call("step_to", 104)
		var diag_rows: Array = e.call("splitter_diag_unit", 400)
		var d0: Dictionary = diag_rows[0] if diag_rows.size() > 0 else {}
		pair_a.append({
			"hash": int(e.call("canon_hash")),
			"shash": int(e.call("state_hash")),
			"items": e.call("items"),
			"side": e.call("side_info", 0),
			"diag": d0,
			"awake_before": [awake_in0, awake_in1],
			"stats": e.call("stats"),
		})
	var fa: Dictionary = pair_a[0]
	var sa: Dictionary = pair_a[1]
	var sa_stats: Dictionary = sa["stats"]
	var sa_awake: Array = sa["awake_before"]
	_check(int(sa_awake[0]) == 0 and int(sa_awake[1]) == 0,
		"D10a setup: masked inputs naturally asleep before scoped replay (awake=%s)" % [sa_awake])
	_check(int(sa_stats.get("scoped_replays", 0)) >= 1 and int(sa_stats.get("scoped_fb_big", 0)) == 0,
		"D10a setup: scoped replay ran without fb_big (sr=%d fb_big=%d)" % [
			int(sa_stats.get("scoped_replays", 0)), int(sa_stats.get("scoped_fb_big", 0))])
	_check(int(sa["hash"]) == int(fa["hash"]) and int(sa["shash"]) == int(fa["shash"])
		and sa["items"] == fa["items"] and sa["side"] == fa["side"],
		"D10a masked sleep-at-T+2 replay matches full replay (hash=%d vs %d)" % [int(sa["hash"]), int(fa["hash"])])

	# (b) Scoped replay must run predict_side_output_space + classify_split_mode at now == step_target_
	# so pred_mode / half_blocked_mask / output_space match full replay (not stale pre-replay PMODE_BLOCKED).
	var pair_b: Array = []
	for mode_idx in 2:
		var scoped_on: bool = (mode_idx == 1)
		_set_static_scoped(scoped_on)
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("set_det_split", true)
		e.call("set_split_diag", true)
		e.call("set_scoped_replay", scoped_on)
		e.call("set_sleep", false)
		var pieces := _arr([
			4001, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
			4002, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
			4003, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
			4004, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
			5001, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
			5002, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
			5003, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
			5004, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
			5005, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		])
		var items := _arr([
			4001, 0, 40101, 7, 1,
			4003, 0, 40301, 7, 1, 4003, 64, 40302, 7, 1, 4003, 128, 40303, 7, 1, 4003, 192, 40304, 7, 1,
			4004, 0, 40401, 12, 1, 4004, 64, 40402, 12, 1, 4004, 128, 40403, 12, 1, 4004, 192, 40404, 12, 1,
			5001, 0, 50000, 7, 1, 5002, 0, 50010, 7, 1, 5003, 0, 50020, 7, 1, 5004, 0, 50030, 7, 1, 5005, 0, 50040, 7, 1,
		])
		e.call("build", pieces, items, 100)
		e.call("set_junctions", _arr([1, 400, 0, 4001, 4002, 4003, 4004, -1, -1, 0, MODE_RULE]))
		if e.has_method("set_side_bits"):
			e.call("set_side_bits", 0, 0, 1, true)
		e.call("step_to", 110)
		var pre_rows: Array = e.call("splitter_diag_unit", 400)
		var pre_d: Dictionary = pre_rows[0] if pre_rows.size() > 0 else {}
		# Clear 2 items from out0 at t=105 via schedule(type=2) (add_event_in -> scoped replay): out0 stays open (space=64) at t=110.
		ClassDB.class_call_static("BeltLinesNative", "set_sched_order", true)
		e.call("schedule", _arr([2, 105, 4003, 0, 40301, 7, 1, 0]))
		e.call("schedule", _arr([2, 105, 4003, 0, 40302, 7, 1, 0]))
		var post_rows: Array = e.call("splitter_diag_unit", 400)
		var post_d: Dictionary = post_rows[0] if post_rows.size() > 0 else {}
		pair_b.append({
			"pre_mode": int(pre_d.get("pred_mode", -1)),
			"post_mode": int(post_d.get("pred_mode", -1)),
			"post_mask": int(post_d.get("half_blocked_mask", -1)),
			"post_sp0": int(post_d.get("out_space0", -1)),
			"post_sp1": int(post_d.get("out_space1", -1)),
			"hash": int(e.call("canon_hash")),
			"stats": e.call("stats"),
		})
	_set_static_scoped(true)
	var fb: Dictionary = pair_b[0]
	var sb: Dictionary = pair_b[1]
	var sb_stats: Dictionary = sb["stats"]
	_check(int(sb_stats.get("scoped_replays", 0)) >= 1,
		"D10b setup: scoped replay ran (sr=%d)" % int(sb_stats.get("scoped_replays", 0)))
	_check(int(fb["pre_mode"]) == 1 and int(fb["post_mode"]) == 3,
		"D10b setup: full replay flipped PMODE_BLOCKED(1)->PMODE_PARTIAL_BLOCK(3) (pre=%d post=%d)" % [int(fb["pre_mode"]), int(fb["post_mode"])])
	_check(int(sb["post_mode"]) == int(fb["post_mode"])
		and int(sb["post_mask"]) == int(fb["post_mask"])
		and int(sb["post_sp0"]) == int(fb["post_sp0"])
		and int(sb["post_sp1"]) == int(fb["post_sp1"])
		and int(sb["hash"]) == int(fb["hash"]),
		"D10b scoped replay matches full pred_mode/mask/space at step_target_ (got mode=%d mask=%d sp=%d,%d vs full mode=%d mask=%d sp=%d,%d)" % [
			int(sb["post_mode"]), int(sb["post_mask"]), int(sb["post_sp0"]), int(sb["post_sp1"]),
			int(fb["post_mode"]), int(fb["post_mask"]), int(fb["post_sp0"]), int(fb["post_sp1"])])
	cur_note = "a_sr=%d b_pre=%d b_post=%d b_mask=%d" % [
		int(sa_stats.get("scoped_replays", 0)), int(sb["pre_mode"]), int(sb["post_mode"]), int(sb["post_mask"])]


func _check_line_gaps_ge(e: RefCounted, li: int, min_gap: int) -> Dictionary:
	var raw: PackedInt64Array = e.call("line_items", li)
	var cnt: int = int(raw.size() / 3)
	var min_seen: int = 2147483647
	var bad_gaps: int = 0
	var prev_pos: int = -2147483648
	for i: int in cnt:
		var pos: int = int(raw[i * 3 + 1])
		if prev_pos != -2147483648:
			var g: int = pos - prev_pos
			if g < min_seen:
				min_seen = g
			if g < min_gap:
				bad_gaps += 1
		prev_pos = pos
	return {"count": cnt, "min_gap": min_seen, "bad_gaps": bad_gaps}


func _test_d11_inprio_no_zero_gap_stack() -> void:
	# (a) Reproduces real-bus site: fast-splitter (speed=16, in_prio=0) -> full yellow curved belts (len=295, speed=8, hind=256).
	# With Engine::inprio_room_guard=false (Factorio 2.1 measured priority squeeze), items may squeeze up to D.length-1
	# (294) without zero-gap stacking (gap >= 1) or overflowing beyond 6 items.
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("set_det_split", true)
	var pieces_list: Array = [
		6001, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		6002, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		6003, 295, 8, -1, END_DEAD, SHAPE_CURVE,
		6004, 295, 8, -1, END_DEAD, SHAPE_CURVE,
		6011, 256, 16, 6001, END_NEXT, SHAPE_STRAIGHT,
		6012, 256, 16, 6011, END_NEXT, SHAPE_STRAIGHT,
		6013, 256, 16, 6012, END_NEXT, SHAPE_STRAIGHT,
		6014, 256, 16, 6013, END_NEXT, SHAPE_STRAIGHT,
	]
	var items_list: Array = [
		6001, 0, 61001, 7, 1, 6001, 64, 61002, 7, 1,
		6002, 0, 62001, 7, 1, 6002, 64, 62002, 7, 1,
		6003, 0, 63001, 7, 1, 6003, 64, 63002, 7, 1, 6003, 128, 63003, 7, 1, 6003, 192, 63004, 7, 1, 6003, 256, 63005, 7, 1,
		6004, 0, 64001, 7, 1, 6004, 64, 64002, 7, 1, 6004, 128, 64003, 7, 1, 6004, 192, 64004, 7, 1, 6004, 256, 64005, 7, 1,
	]
	var uid: int = 65001
	for pk: int in [6011, 6012, 6013, 6014]:
		for pos: int in [0, 64, 128, 192]:
			items_list.append_array([pk, pos, uid, 7, 1])
			uid += 1
	var junc := _arr([1, 600, 0, 6001, 6002, 6003, 6004, 0, -1, 0, MODE_RULE])
	e.call("build", _arr(pieces_list), _arr(items_list), 0)
	e.call("set_junctions", junc)
	e.call("set_side_bits", 0, 0, 1, true)
	var li_out0: int = int(e.call("line_of", 6003))
	var li_out1: int = int(e.call("line_of", 6004))
	var worst_bad: int = 0
	var max_out0: int = 0
	var max_out1: int = 0
	for t: int in range(1, 121):
		e.call("step_to", t)
		var g0: Dictionary = _check_line_gaps_ge(e, li_out0, 1)
		var g1: Dictionary = _check_line_gaps_ge(e, li_out1, 1)
		worst_bad = maxi(worst_bad, int(g0["bad_gaps"]) + int(g1["bad_gaps"]))
		max_out0 = maxi(max_out0, int(g0["count"]))
		max_out1 = maxi(max_out1, int(g1["count"]))
	var inv_a: PackedInt64Array = e.call("invariant_counts")
	_check(worst_bad == 0 and max_out0 <= 6 and max_out1 <= 6
		and bool(e.call("ledger_ok"))
		and inv_a[0] == 0 and inv_a[1] <= 2 and inv_a[2] == 0 and inv_a[3] == 0
		and inv_a[4] == 0 and inv_a[5] == 0 and inv_a[6] == 0,
		"D11a fast-splitter in_prio -> full curve len=295 has 0 zero-gap stacked items (bad_gaps=%d max_out=%d,%d inv=%s)" % [
			worst_bad, max_out0, max_out1, str(inv_a)])

	# (b) Exact boundary: len=256, hind=192 (hind + GAP == D.length) allows Factorio 2.1's single squeeze item at 255
	# (gap=63, count=5) and then stays blocked (no zero-gap stack).
	var eb: RefCounted = ClassDB.instantiate("BeltLinesNative")
	eb.call("set_window", 32)
	eb.call("set_det_split", true)
	var pb := _arr([
		6101, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		6102, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		6103, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
		6104, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT,
	])
	var ib := _arr([
		6101, 0, 66101, 7, 1, 6101, 64, 66102, 7, 1,
		6103, 0, 66301, 7, 1, 6103, 64, 66302, 7, 1, 6103, 128, 66303, 7, 1, 6103, 192, 66304, 7, 1,
		6104, 0, 66401, 7, 1, 6104, 64, 66402, 7, 1, 6104, 128, 66403, 7, 1, 6104, 192, 66404, 7, 1,
	])
	eb.call("build", pb, ib, 0)
	eb.call("set_junctions", _arr([1, 610, 0, 6101, 6102, 6103, 6104, 0, -1, 0, MODE_RULE]))
	eb.call("set_side_bits", 0, 0, 1, true)
	eb.call("step_to", 60)
	var gb0: Dictionary = _check_line_gaps_ge(eb, int(eb.call("line_of", 6103)), GAP - 1)
	var gb1: Dictionary = _check_line_gaps_ge(eb, int(eb.call("line_of", 6104)), GAP - 1)
	var inv_b: PackedInt64Array = eb.call("invariant_counts")
	_check(int(gb0["bad_gaps"]) == 0 and int(gb1["bad_gaps"]) == 0
		and int(gb0["count"]) == 5 and int(gb1["count"]) == 5
		and bool(eb.call("ledger_ok"))
		and inv_b[0] == 0 and inv_b[1] <= 2 and inv_b[2] == 0 and inv_b[3] == 0
		and inv_b[4] == 0 and inv_b[5] == 0 and inv_b[6] == 0,
		"D11b in_prio boundary hind+GAP==len allows single squeeze at 255 (gap>=63, out=%d,%d bad=%d,%d inv=%s)" % [
			int(gb0["count"]), int(gb1["count"]), int(gb0["bad_gaps"]), int(gb1["bad_gaps"]), str(inv_b)])

	# (c) Open yellow curve len=295 (room available: [0, 64, 128]) still accepts in_prio crossings cleanly with gap>=GAP.
	var ec: RefCounted = ClassDB.instantiate("BeltLinesNative")
	ec.call("set_window", 32)
	ec.call("set_det_split", true)
	var pc := _arr([
		6201, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		6202, 179, 16, -1, END_SPLIT, SHAPE_SPLITTER,
		6203, 295, 8, -1, END_DEAD, SHAPE_CURVE,
		6204, 295, 8, -1, END_DEAD, SHAPE_CURVE,
	])
	var ic := _arr([
		6201, 0, 67101, 7, 1, 6201, 64, 67102, 7, 1,
		6202, 0, 67201, 7, 1,
		6203, 0, 67301, 7, 1, 6203, 64, 67302, 7, 1, 6203, 128, 67303, 7, 1,
		6204, 0, 67401, 7, 1, 6204, 64, 67402, 7, 1, 6204, 128, 67403, 7, 1,
	])
	ec.call("build", pc, ic, 0)
	ec.call("set_junctions", _arr([1, 620, 0, 6201, 6202, 6203, 6204, 0, -1, 0, MODE_RULE]))
	ec.call("set_side_bits", 0, 0, 1, true)
	ec.call("step_to", 30)
	var gc0: Dictionary = _check_line_gaps_ge(ec, int(ec.call("line_of", 6203)), GAP)
	var gc1: Dictionary = _check_line_gaps_ge(ec, int(ec.call("line_of", 6204)), GAP)
	_check(int(gc0["bad_gaps"]) == 0 and int(gc1["bad_gaps"]) == 0
		and (int(gc0["count"]) + int(gc1["count"])) >= 8
		and bool(ec.call("ledger_ok"))
		and ec.call("invariant_counts") == PackedInt64Array([0, 0, 0, 0, 0, 0, 0]),
		"D11c in_prio open curve still crosses with gap>=GAP (out=%d,%d bad=%d,%d)" % [
			int(gc0["count"]), int(gc1["count"]), int(gc0["bad_gaps"]), int(gc1["bad_gaps"])])
	cur_note = "a_bad=%d a_max=%d,%d b_cnt=%d,%d c_cnt=%d,%d" % [
		worst_bad, max_out0, max_out1, int(gb0["count"]), int(gb1["count"]), int(gc0["count"]), int(gc1["count"])]


func _build_exp4_join_with_bg(e: RefCounted, tick0: int) -> void:
	var pieces := _arr([
		7001, 256, 16, -1, END_SIDE, SHAPE_STRAIGHT,
		7002, 256, 16, -1, END_SINK, SHAPE_STRAIGHT,
		7101, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		7102, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
	])
	var items := _arr([
		7001, 0, 70101, 7, 1, 7001, 64, 70102, 7, 1,
		7002, 64, 70201, 12, 1,
		7101, 0, 71001, 7, 1, 7102, 0, 71002, 7, 1,
	])
	e.call("build", pieces, items, tick0)
	e.call("set_junctions", _arr([2, 7001, 7002, 192, 0, MODE_RULE]))


func _test_d12_end_join_hold_expired_rollback() -> void:
	var row_flags: int = 256 | 512 | 4096 | 16384 | 32768
	var norow_flags: int = 256 | 512 | 16384 | 32768
	_set_static_scoped(true)

	var make_case := func(bus_mask: int) -> RefCounted:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 16)
		e.call("set_det_split", true)
		e.call("set_scoped_replay", true)
		e.call("set_sleep", true)
		e.call("set_bus_fix", bus_mask)
		_build_exp4_join_with_bg(e, 100)
		e.call("add_join_hold", 0, 101, -1)
		e.call("step_to", 130)
		return e

	# (a) BUS_ROW_HOLDS ON: expired end_join_hold must refuse cleanly without clamping, waking side_line, or mutating J.holds.
	var clean_row: RefCounted = make_case.call(row_flags)
	var test_row: RefCounted = make_case.call(row_flags)
	var li_side_row: int = int(test_row.call("line_of", 7001))
	var pre_awake_row: int = int((test_row.call("line_info", li_side_row) as PackedInt64Array)[6])
	var pre_ji_row: PackedInt64Array = test_row.call("join_info", 0)
	var pre_hash_row: int = int(test_row.call("canon_hash"))
	var sr0: Dictionary = test_row.call("stats")
	var ret_row: bool = bool(test_row.call("end_join_hold", 0, 104))
	var sr1: Dictionary = test_row.call("stats")
	var post_awake_row: int = int((test_row.call("line_info", li_side_row) as PackedInt64Array)[6])
	var post_ji_row: PackedInt64Array = test_row.call("join_info", 0)
	var post_hash_row: int = int(test_row.call("canon_hash"))
	_check(not ret_row
		and int(sr1.get("holds_refused", 0)) - int(sr0.get("holds_refused", 0)) == 1
		and int(sr1.get("holds_ended", 0)) - int(sr0.get("holds_ended", 0)) == 0
		and post_awake_row == pre_awake_row
		and post_ji_row == pre_ji_row and post_hash_row == pre_hash_row,
		"D12a row_holds expired end_join_hold refuses cleanly (ret=%s refused+%d ended+%d awake=%d->%d ji_eq=%s)" % [
			str(ret_row), int(sr1.get("holds_refused", 0)) - int(sr0.get("holds_refused", 0)),
			int(sr1.get("holds_ended", 0)) - int(sr0.get("holds_ended", 0)),
			pre_awake_row, post_awake_row, str(post_ji_row == pre_ji_row)])
	clean_row.call("step_to", 135)
	test_row.call("step_to", 135)
	_check(int(test_row.call("canon_hash")) == int(clean_row.call("canon_hash"))
		and test_row.call("join_info", 0) == clean_row.call("join_info", 0),
		"D12a row_holds post-5t state matches clean no-attempt engine")

	# (b) BUS_ROW_HOLDS OFF: expired end_join_hold refuses cleanly without mutating J.holds or waking side_line.
	var test_nr: RefCounted = make_case.call(norow_flags)
	var li_side_nr: int = int(test_nr.call("line_of", 7001))
	var pre_awake_nr: int = int((test_nr.call("line_info", li_side_nr) as PackedInt64Array)[6])
	var pre_ji_nr: PackedInt64Array = test_nr.call("join_info", 0)
	var pre_hash_nr: int = int(test_nr.call("canon_hash"))
	var snr0: Dictionary = test_nr.call("stats")
	var ret_nr: bool = bool(test_nr.call("end_join_hold", 0, 104))
	var snr1: Dictionary = test_nr.call("stats")
	var post_awake_nr: int = int((test_nr.call("line_info", li_side_nr) as PackedInt64Array)[6])
	var post_ji_nr: PackedInt64Array = test_nr.call("join_info", 0)
	var post_hash_nr: int = int(test_nr.call("canon_hash"))
	_check(not ret_nr
		and int(snr1.get("holds_refused", 0)) - int(snr0.get("holds_refused", 0)) == 1
		and int(snr1.get("holds_ended", 0)) - int(snr0.get("holds_ended", 0)) == 0
		and post_awake_nr == pre_awake_nr
		and post_ji_nr == pre_ji_nr and post_hash_nr == pre_hash_nr,
		"D12b norow expired end_join_hold refuses cleanly (ret=%s refused+%d ended+%d awake=%d->%d ji_eq=%s)" % [
			str(ret_nr), int(snr1.get("holds_refused", 0)) - int(snr0.get("holds_refused", 0)),
			int(snr1.get("holds_ended", 0)) - int(snr0.get("holds_ended", 0)),
			pre_awake_nr, post_awake_nr, str(post_ji_nr == pre_ji_nr)])

	# (c) Valid in-window end_join_hold succeeds, increments holds_ended, and lets side item join main line.
	var test_ok: RefCounted = make_case.call(row_flags)
	var sok0: Dictionary = test_ok.call("stats")
	var ret_ok: bool = bool(test_ok.call("end_join_hold", 0, 120))
	var sok1: Dictionary = test_ok.call("stats")
	var ji_ok: PackedInt64Array = test_ok.call("join_info", 0)
	_check(ret_ok
		and int(sok1.get("holds_ended", 0)) - int(sok0.get("holds_ended", 0)) == 1
		and int(sok1.get("holds_refused", 0)) - int(sok0.get("holds_refused", 0)) == 0
		and int(ji_ok[7]) >= 1,
		"D12c in-window end_join_hold succeeds and resumes join (ret=%s ended+%d joins=%d)" % [
			str(ret_ok), int(sok1.get("holds_ended", 0)) - int(sok0.get("holds_ended", 0)), int(ji_ok[7])])
	cur_note = "row=%s norow=%s valid=%s awake=%d->%d" % [
		str(ret_row), str(ret_nr), str(ret_ok), pre_awake_row, post_awake_row]


func _hidden_overcap_positions() -> Array:
	return [0, 12, 25, 38, 51, 63, 76, 89, 102, 114, 127, 140, 153, 165, 178, 191, 204, 216, 229, 242]


func _run_hidden_overcap_case(key: int, end_kind: int, is_side: bool, enable_hidden_gap: bool) -> Dictionary:
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	var toggled_static: bool = false
	if ClassDB.class_has_method("BeltLinesNative", "set_hidden_gap_ok"):
		ClassDB.class_call_static("BeltLinesNative", "set_hidden_gap_ok", enable_hidden_gap)
		toggled_static = true
	e.call("set_window", 32)
	e.call("set_sleep", true)
	var pieces_list: Array = [key, 256, 8, -1, end_kind, SHAPE_HIDDEN]
	if is_side:
		pieces_list.append_array([key + 1, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT])
	var pos_list: Array = _hidden_overcap_positions()
	var init_items: Array = []
	for i: int in pos_list.size():
		if i < 4:
			init_items.append_array([key, int(pos_list[i]) if i == 0 else i * GAP, 9000 + i, 7, 1])
	if is_side:
		for m: int in 4:
			init_items.append_array([key + 1, m * GAP, 9500 + m, 12, 1])
	e.call("build", _arr(pieces_list), _arr(init_items), 100)
	if is_side:
		e.call("set_junctions", _arr([2, key, key + 1, 192, 0, MODE_RULE]))
	# Full over-capacity OBS_READ establishes observed_gap=12..13 on SHAPE_HIDDEN once W5-1 wires Wire::observe.
	var obs: Array = [OBS_READ, key, 101, pos_list.size()]
	for i: int in pos_list.size():
		obs.append_array([9100 + i, 7, int(pos_list[i]), 1])
	e.call("observe", _arr(obs), 101)
	var li: int = int(e.call("line_of", key))
	var prev_raw: PackedInt64Array = e.call("line_items", li)
	var prev_pos: Array = []
	for i: int in int(prev_raw.size() / 3):
		prev_pos.append(int(prev_raw[i * 3 + 1]))
	var backs: int = 0
	for t: int in range(102, 222):
		e.call("step_to", t)
		var cur_raw: PackedInt64Array = e.call("line_items", li)
		var cnt: int = int(cur_raw.size() / 3)
		for i: int in mini(cnt, prev_pos.size()):
			if int(cur_raw[i * 3 + 1]) > int(prev_pos[i]):
				backs += 1
		prev_pos.clear()
		for i: int in cnt:
			prev_pos.append(int(cur_raw[i * 3 + 1]))
	var awake_end: int = int((e.call("line_info", li) as PackedInt64Array)[6])
	var inv_ok: bool = (e.call("invariant_counts") == PackedInt64Array([0, 0, 0, 0, 0, 0, 0]))
	var led_ok: bool = bool(e.call("ledger_ok"))
	if toggled_static:
		ClassDB.class_call_static("BeltLinesNative", "set_hidden_gap_ok", true)
	return {
		"backs": backs,
		"pos": prev_pos,
		"awake": awake_end,
		"inv_ok": inv_ok,
		"led_ok": led_ok,
		"toggled_static": toggled_static,
	}


func _test_d13_hidden_overcap_no_backward() -> void:
	# (a) END_DEAD over-capacity SHAPE_HIDDEN (len=256, n=20, g=12..13, matching 176627/176628/97939/97940):
	# must rest with 0 backward steps over 120 ticks while hidden_gap_ok=true.
	var want_pos: Array = _hidden_overcap_positions()
	var dead_res: Dictionary = _run_hidden_overcap_case(176628, END_DEAD, false, true)
	_check(int(dead_res["backs"]) == 0
		and dead_res["pos"] == want_pos
		and int(dead_res["awake"]) == 0
		and bool(dead_res["inv_ok"]) and bool(dead_res["led_ok"]),
		"D13a END_DEAD overcap SHAPE_HIDDEN rests with 0 backward steps (backs=%d awake=%d n=%d inv=%s led=%s)" % [
			int(dead_res["backs"]), int(dead_res["awake"]), (dead_res["pos"] as Array).size(),
			str(dead_res["inv_ok"]), str(dead_res["led_ok"])])

	# (b) END_SIDE over-capacity SHAPE_HIDDEN resting against a full main lane.
	var side_res: Dictionary = _run_hidden_overcap_case(176629, END_SIDE, true, true)
	_check(int(side_res["backs"]) == 0
		and side_res["pos"] == want_pos
		and int(side_res["awake"]) == 0
		and bool(side_res["inv_ok"]) and bool(side_res["led_ok"]),
		"D13b END_SIDE overcap SHAPE_HIDDEN rests with 0 backward steps (backs=%d awake=%d n=%d inv=%s led=%s)" % [
			int(side_res["backs"]), int(side_res["awake"]), (side_res["pos"] as Array).size(),
			str(side_res["inv_ok"]), str(side_res["led_ok"])])

	# (c) Normal len=512, n=8 SHAPE_HIDDEN underground remains unaffected.
	var en: RefCounted = ClassDB.instantiate("BeltLinesNative")
	en.call("set_window", 32)
	en.call("set_sleep", true)
	var norm_items: Array = []
	for i: int in 8:
		norm_items.append_array([176684, i * GAP, 9700 + i, 7, 1])
	en.call("build", _arr([176684, 512, 8, -1, END_DEAD, SHAPE_HIDDEN]), _arr(norm_items), 100)
	var li_n: int = int(en.call("line_of", 176684))
	var norm_backs: int = 0
	var norm_prev: Array = []
	for i: int in 8:
		norm_prev.append(i * GAP)
	for t: int in range(101, 221):
		en.call("step_to", t)
		var nr: PackedInt64Array = en.call("line_items", li_n)
		for i: int in 8:
			if int(nr[i * 3 + 1]) > int(norm_prev[i]):
				norm_backs += 1
			norm_prev[i] = int(nr[i * 3 + 1])
	_check(norm_backs == 0 and norm_prev == [0, 64, 128, 192, 256, 320, 384, 448],
		"D13c normal len=512 SHAPE_HIDDEN underground unaffected (backs=%d pos=%s)" % [norm_backs, str(norm_prev)])

	# (d) When set_hidden_gap_ok is bound, verify false reproduces backward stepping.
	var off_note: String = "off=unbound"
	if bool(dead_res["toggled_static"]):
		var off_res: Dictionary = _run_hidden_overcap_case(176628, END_DEAD, false, false)
		_check(int(off_res["backs"]) > 0,
			"D13d hidden_gap_ok=false reproduces backward stepping (backs=%d)" % int(off_res["backs"]))
		off_note = "off_backs=%d" % int(off_res["backs"])
	cur_note = "dead_backs=%d side_backs=%d norm_backs=%d %s" % [
		int(dead_res["backs"]), int(side_res["backs"]), norm_backs, off_note]


func _build_jammed_splitter_for_wake(e: RefCounted, t0: int) -> void:
	var pieces := _arr([
		4001, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		4002, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		4003, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		4004, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
	])
	var items := _arr([
		4001, 0, 40101, 7, 1, 4001, 64, 40102, 7, 1,
		4002, 0, 40201, 7, 1, 4002, 64, 40202, 7, 1,
		4003, 0, 40301, 7, 1, 4003, 64, 40302, 7, 1, 4003, 128, 40303, 7, 1, 4003, 192, 40304, 7, 1,
		4004, 0, 40401, 7, 1, 4004, 64, 40402, 7, 1, 4004, 128, 40403, 7, 1, 4004, 192, 40404, 7, 1,
	])
	e.call("build", pieces, items, t0)
	e.call("set_junctions", _arr([1, 400, 0, 4001, 4002, 4003, 4004, -1, -1, 0, MODE_RULE]))


func _splitter_awake_vec(e: RefCounted) -> Array:
	var out: Array = []
	for key: int in [4001, 4002, 4003, 4004]:
		var li: int = int(e.call("line_of", key))
		out.append(int((e.call("line_info", li) as PackedInt64Array)[6]))
	return out


func _test_d14_sidesave_rewind_no_spurious_wake() -> void:
	# (a) Rewinding an EV_SIDE_BITS tick (pred_only=false) when all 4 sibling lines were asleep
	# before that tick must restore side bits AND leave all 4 sibling lines asleep.
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	e.call("set_det_split", true)
	e.call("set_sleep", true)
	_build_jammed_splitter_for_wake(e, 100)
	e.call("step_to", 104)
	var pre_awake: Array = _splitter_awake_vec(e)
	var pre_side: PackedInt64Array = e.call("side_info", 0)
	_check(pre_awake == [0, 0, 0, 0], "D14a setup: all 4 splitter lines naturally asleep at t=104 (awake=%s)" % [pre_awake])
	e.call("set_side_bits", 0, 1, 0, true)
	var post_set_awake: Array = _splitter_awake_vec(e)
	_check(post_set_awake == [1, 1, 0, 0], "D14a setup: EV_SIDE_BITS wakes inputs only (awake=%s)" % [post_set_awake])
	var rw_ok: bool = bool(e.call("rewind", 1))
	var after_rw_awake: Array = _splitter_awake_vec(e)
	var after_rw_side: PackedInt64Array = e.call("side_info", 0)
	_check(rw_ok and after_rw_awake == [0, 0, 0, 0],
		"D14a EV_SIDE_BITS rewind leaves all 4 asleep siblings asleep (awake=%s)" % [after_rw_awake])
	_check(after_rw_side == pre_side,
		"D14a EV_SIDE_BITS rewind restores side bits (%s vs %s)" % [str(after_rw_side), str(pre_side)])

	# (b) Rewinding a crossing tick (cross() -> touch_side(S), pred_only=false) while in1 and out1
	# are asleep must leave in1 and out1 asleep at the rewound tick.
	var ec2: RefCounted = ClassDB.instantiate("BeltLinesNative")
	ec2.call("set_window", 32)
	ec2.call("set_det_split", true)
	ec2.call("set_sleep", true)
	ec2.call("build", _arr([
		4001, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		4002, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		4003, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		4004, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
	]), _arr([
		4001, 32, 40101, 7, 1,
		4002, 0, 40201, 7, 1,
		4004, 0, 40401, 7, 1, 4004, 64, 40402, 7, 1, 4004, 128, 40403, 7, 1, 4004, 192, 40404, 7, 1,
	]), 100)
	ec2.call("set_junctions", _arr([1, 400, 0, 4001, 4002, 4003, 4004, -1, -1, 0, MODE_RULE]))
	ec2.call("add_hold", 0, 1, 100, 200, 0)
	ec2.call("step_to", 102) # in1, out0, out1 asleep; in0 moves 32->16->0 (no cross yet)
	var before_cross_awake: Array = _splitter_awake_vec(ec2)
	ec2.call("step_to", 103) # in0 crosses into out0 (cross() -> touch_side(S), pred_only=false)
	var after_cross_rw_ok: bool = bool(ec2.call("rewind", 1))
	var after_cross_rw_awake: Array = _splitter_awake_vec(ec2)
	_check(int(before_cross_awake[1]) == 0 and int(before_cross_awake[3]) == 0,
		"D14b setup: in1 and out1 asleep before cross tick (awake=%s)" % [before_cross_awake])
	_check(after_cross_rw_ok and int(after_cross_rw_awake[1]) == 0 and int(after_cross_rw_awake[3]) == 0,
		"D14b cross() rewind keeps asleep siblings in1/out1 asleep (awake=%s vs pre=%s)" % [after_cross_rw_awake, before_cross_awake])

	# (c) Rewind+replay across an EV_SIDE_BITS tick matches chronological execution exactly.
	var pair_c: Array = []
	for delayed: int in 2:
		var er: RefCounted = ClassDB.instantiate("BeltLinesNative")
		er.call("set_window", 32)
		er.call("set_det_split", true)
		er.call("set_sleep", true)
		_build_jammed_splitter_for_wake(er, 100)
		er.call("step_to", 103)
		if delayed == 0:
			er.call("schedule", _arr([2, 103, 4003, 0, 40304, 7, 1, 0]))
			er.call("step_to", 104)
			er.call("set_side_bits", 0, 1, 0, true)
			er.call("step_to", 106)
		else:
			er.call("step_to", 104)
			er.call("set_side_bits", 0, 1, 0, true)
			er.call("step_to", 105)
			er.call("schedule", _arr([2, 103, 4003, 0, 40304, 7, 1, 0]))
			er.call("step_to", 106)
		pair_c.append({
			"hash": int(er.call("canon_hash")),
			"shash": int(er.call("state_hash")),
			"items": er.call("items"),
			"side": er.call("side_info", 0),
			"awake": _splitter_awake_vec(er),
		})
	_check(int(pair_c[0]["hash"]) == int(pair_c[1]["hash"])
		and int(pair_c[0]["shash"]) == int(pair_c[1]["shash"])
		and pair_c[0]["items"] == pair_c[1]["items"]
		and pair_c[0]["side"] == pair_c[1]["side"],
		"D14c delayed take replaying EV_SIDE_BITS matches chronological order (hash=%d vs %d)" % [
			int(pair_c[0]["hash"]), int(pair_c[1]["hash"])])
	cur_note = "a_rw=%s b_rw=%s c_hash_eq=%s" % [
		str(after_rw_awake), str(after_cross_rw_awake), str(int(pair_c[0]["hash"]) == int(pair_c[1]["hash"]))]


func _test_d15_stale_in_bit_multitick_step() -> void:
	# Multi-tick step_to(104) skips classify_split_mode on intermediate tick 103, leaving
	# half_blocked_mask input bits (0x03) stale from tick 101 when both outputs were full.
	# cross() must not reject a pushing sibling due to stale input-blocked bits.
	var pair: Array = []
	for mode_idx: int in 2:
		var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
		e.call("set_window", 32)
		e.call("set_det_split", true)
		e.call("set_split_diag", true)
		e.call("set_sleep", true)
		var pieces := _arr([
			4001, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
			4002, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
			4003, 256, 16, -1, END_DEAD, SHAPE_STRAIGHT,
			4004, 288, 16, -1, END_DEAD, SHAPE_STRAIGHT,
		])
		var items := _arr([
			4001, 0, 40101, 7, 1, 4001, 160, 40102, 7, 1,
			4002, 0, 40201, 7, 1,
			4003, 0, 40301, 7, 1, 4003, 64, 40302, 7, 1, 4003, 128, 40303, 7, 1, 4003, 192, 40304, 7, 1,
			4004, 48, 40401, 12, 1, 4004, 112, 40402, 12, 1, 4004, 176, 40403, 12, 1, 4004, 240, 40404, 12, 1,
		])
		e.call("build", pieces, items, 100)
		# out_prio=0 (4003), filter=0
		e.call("set_junctions", _arr([1, 400, 0, 4001, 4002, 4003, 4004, -1, 0, 0, MODE_RULE]))
		e.call("set_side_bits", 0, 0, 1, true)
		e.call("step_to", 101)
		var d101: Dictionary = (e.call("splitter_diag_unit", 400) as Array)[0]
		# No EV_TAKE: 4004 opens purely by normal belt motion at t=102 (hind 224->208, space=16).
		if mode_idx == 0:
			e.call("step_to", 102)
			e.call("step_to", 103)
		else:
			e.call("step_to", 103)
		var li_out1: int = int(e.call("line_of", 4004))
		var out1_raw: PackedInt64Array = e.call("line_items", li_out1)
		var out1_n: int = int(out1_raw.size() / 3)
		var out1_last_uid: int = int(out1_raw[out1_raw.size() - 3]) if out1_n > 0 else -1
		pair.append({
			"mask101": int(d101.get("half_blocked_mask", -1)),
			"hash": int(e.call("canon_hash")),
			"items": e.call("items"),
			"out1_n": out1_n,
			"out1_last_uid": out1_last_uid,
			"stats": e.call("stats"),
		})
	var step1: Dictionary = pair[0]
	var jump: Dictionary = pair[1]
	_check(int(step1["mask101"]) == 15,
		"D15 setup: both inputs and outputs marked blocked at t=101 (mask=%d)" % int(step1["mask101"]))
	_check(int(step1["out1_n"]) == 5 and int(step1["out1_last_uid"]) == 40101,
		"D15 setup: tick-by-tick crossed 40101 into out1 at t=102 (n=%d last=%d)" % [
			int(step1["out1_n"]), int(step1["out1_last_uid"])])
	_check(int(jump["hash"]) == int(step1["hash"]) and jump["items"] == step1["items"],
		"D15 multi-tick step_to(103) matches tick-by-tick crossing (jump_last=%d vs step_last=%d, hash=%d vs %d)" % [
			int(jump["out1_last_uid"]), int(step1["out1_last_uid"]), int(jump["hash"]), int(step1["hash"])])
	cur_note = "mask101=%d step_last=%d jump_last=%d" % [int(step1["mask101"]), int(step1["out1_last_uid"]), int(jump["out1_last_uid"])]
