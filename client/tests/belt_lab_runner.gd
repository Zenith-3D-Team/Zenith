extends SceneTree
## Headless Belt Lab runner: drives either Belt v2 (BeltV2 + BeltLinesNative + BeltLinesDrawNative)
## or Belt v1 (BeltItems.State + BeltItems.Job + BeltSimNative + BeltLatticeNative + BeltDrawNative)
## from a compiled Belt Lab JSON specification and writes per-tick sim + drawn traces.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> \
##       -s res://tests/belt_lab_runner.gd -- --in=<compiled.json> --out=<trace.json> \
##       [--engine=v2|v1] [--switches="<flags>"]

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const BeltLattice := preload("res://scripts/world/belt_lattice.gd")
const GpuDecode := preload("res://tests/belt_v2_gpu_decode.gd")

const LANE_INSET := 0.234
var _frac := 0.0  # (v2-rebuild-frame) --belt-lab-frac=<f>: the GPU path draws tick dt at dt + f (a frame between ticks)


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var in_path := ""
	var out_path := ""
	var engine_override := ""
	var switch_str := ""
	for a in args:
		if a.begins_with("--in="):
			in_path = a.substr(5)
		elif a.begins_with("--out="):
			out_path = a.substr(6)
		elif a.begins_with("--engine="):
			engine_override = a.substr(9)
		elif a.begins_with("--switches="):
			switch_str = a.substr(11)

	if in_path.is_empty() or out_path.is_empty():
		printerr("belt_lab_runner: usage --in=<compiled.json> --out=<trace.json>")
		quit(1)
		return

	if not NativeLibrary.ensure():
		printerr("belt_lab_runner: native library failed to load")
		quit(1)
		return

	var raw_text := FileAccess.get_file_as_string(in_path)
	if raw_text.is_empty():
		printerr("belt_lab_runner: failed to read ", in_path)
		quit(1)
		return

	var parsed: Variant = JSON.parse_string(raw_text)
	if not (parsed is Dictionary):
		printerr("belt_lab_runner: invalid JSON in ", in_path)
		quit(1)
		return
	var spec: Dictionary = parsed

	var engine: String = str(spec.get("engine", "v2"))
	if not engine_override.is_empty():
		engine = engine_override

	var flags := PackedStringArray()
	var spec_switches: Variant = spec.get("switches", [])
	if spec_switches is Array:
		for s in (spec_switches as Array):
			var fs: String = str(s).strip_edges()
			if not fs.is_empty():
				flags.append(fs)
	if not switch_str.is_empty():
		for s in switch_str.split(" ", false):
			var fs: String = str(s).strip_edges()
			if not fs.is_empty():
				flags.append(fs)

	var result: Dictionary = {}
	if engine == "v2":
		result = _run_v2(spec, flags)
	elif engine == "v1":
		result = _run_v1(spec, flags)
	else:
		printerr("belt_lab_runner: unknown engine ", engine)
		quit(1)
		return

	var f := FileAccess.open(out_path, FileAccess.WRITE)
	if f == null:
		printerr("belt_lab_runner: failed to write ", out_path)
		quit(1)
		return
	f.store_string(JSON.stringify(result))
	f.close()
	quit(0)


static func _to_i64_array(arr: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	out.resize(arr.size())
	for i in arr.size():
		out[i] = int(arr[i])
	return out


func _apply_truth_deltas(spec: Dictionary, tick: int, cur_truth: Dictionary, init_truth: Dictionary, loaded_keys: Dictionary) -> void:
	var deltas: Dictionary = spec.get("truth_deltas", {})
	var tk := str(tick)
	if not deltas.has(tk):
		return
	var by_key: Dictionary = deltas[tk]
	for k_str in by_key:
		var k_int: int = int(k_str)
		var val: Variant = by_key[k_str]
		if val == null:
			cur_truth.erase(k_int)
			loaded_keys.erase(k_int)
		else:
			var arr: Array = []
			for row in (val as Array):
				var r: Array = row as Array
				arr.append([int(r[0]), int(r[1]), int(r[2]), int(r[3])])
			cur_truth[k_int] = arr
			if tick == 0:
				init_truth[k_int] = arr.duplicate(true)
			loaded_keys[k_int] = true


func _build_msg_for_tick(spec: Dictionary, tick: int, cur_truth: Dictionary, init_truth: Dictionary, loaded_keys: Dictionary, pending_bre: Array, asks_log: Array) -> Dictionary:
	var events: Dictionary = spec.get("events_by_tick", {})
	var pc_sched: Dictionary = spec.get("pc_by_tick", {})
	var update_every: int = maxi(1, int(spec.get("update_every", 6)))
	var tk := str(tick)

	var has_event: bool = events.has(tk)
	var has_pc: bool = pc_sched.has(tk)
	var due_bre: Array = []
	var keep_bre: Array = []
	for b in pending_bre:
		var bd: Dictionary = b as Dictionary
		if int(bd["reply_tick"]) <= tick:
			for k_v in (bd["keys"] as Array):
				due_bre.append(int(k_v))
		else:
			keep_bre.append(bd)
	pending_bre.clear()
	pending_bre.append_array(keep_bre)

	var is_heartbeat: bool = (tick % update_every == 0)
	if not has_event and not has_pc and due_bre.is_empty() and not is_heartbeat:
		return {}

	var msg := {"t": "bs", "k": tick, "p": update_every, "part": 1, "parts": 1}
	var sl_out: Array = []
	var lm_out: Array = []
	var dl_out: Array = []
	var of_out: Array = []
	var ew_out: Array = []
	var sh_out: Array = []
	var sx_out: Array = []
	var pc_out: Array = []
	var pu_out: Array = []
	var sl_seen := {}

	if has_event:
		var ev_list: Array = events[tk] as Array
		for ev in ev_list:
			var ed: Dictionary = ev as Dictionary
			if ed.has("lm"):
				lm_out.append_array(ed["lm"] as Array)
			if ed.has("dl"):
				for dk in (ed["dl"] as Array):
					var dki: int = int(dk)
					dl_out.append(dki)
					loaded_keys.erase(dki)
			if ed.has("of"):
				of_out.append_array(ed["of"] as Array)
			if ed.has("ew"):
				ew_out.append_array(ed["ew"] as Array)
			if ed.has("sh"):
				sh_out.append_array(ed["sh"] as Array)
			if ed.has("sx"):
				sx_out.append_array(ed["sx"] as Array)
			if ed.has("sl"):
				var sl_arr: Array = ed["sl"] as Array
				var idx := 0
				while idx + 2 < sl_arr.size():
					var sk: int = int(sl_arr[idx])
					var sn: int = int(sl_arr[idx + 2])
					sl_seen[sk] = true
					loaded_keys[sk] = true
					idx += 3 + sn * 4
				sl_out.append_array(sl_arr)
			if ed.has("sl_truth"):
				for tk_raw in (ed["sl_truth"] as Array):
					var tkey: int = int(tk_raw)
					if not sl_seen.has(tkey) and loaded_keys.has(tkey):
						sl_seen[tkey] = true
						var items: Array = cur_truth.get(tkey, []) as Array
						sl_out.append(tkey)
						sl_out.append(tick)
						sl_out.append(items.size())
						for it in items:
							var row: Array = it as Array
							sl_out.append(int(row[0]))
							sl_out.append(int(row[1]))
							sl_out.append(int(row[2]))
							sl_out.append(int(row[3]))

	if not due_bre.is_empty():
		for bk in due_bre:
			var bki: int = int(bk)
			if sl_seen.has(bki) or not loaded_keys.has(bki):
				continue
			sl_seen[bki] = true
			var bitems: Array = cur_truth.get(bki, []) as Array
			sl_out.append(bki)
			sl_out.append(tick)
			sl_out.append(bitems.size())
			for it in bitems:
				var row: Array = it as Array
				sl_out.append(int(row[0]))
				sl_out.append(int(row[1]))
				sl_out.append(int(row[2]))
				sl_out.append(int(row[3]))

	if has_pc:
		var pc_list: Array = pc_sched[tk] as Array
		for pe in pc_list:
			var pd: Dictionary = pe as Dictionary
			var mode: String = str(pd.get("mode", "current"))
			var include_pu: bool = bool(pd.get("include_pu", true))
			for pk in (pd["keys"] as Array):
				var pki: int = int(pk)
				if sl_seen.has(pki) or not loaded_keys.has(pki):
					continue
				var src: Dictionary = init_truth if mode == "frozen_initial" else cur_truth
				var pitems: Array = src.get(pki, []) as Array
				var pn: int = pitems.size()
				var pfront: int = int((pitems[0] as Array)[2]) if pn > 0 else 0
				var pback: int = int((pitems[pn - 1] as Array)[2]) if pn > 0 else 0
				pc_out.append_array([pki, tick, pn, pfront, pback])
				if include_pu and pn >= 2 and (pback - pfront == 64 * (pn - 1)):
					var fu: int = int((pitems[0] as Array)[0])
					var bu: int = int((pitems[pn - 1] as Array)[0])
					pu_out.append_array([pki, fu, bu])

	if not lm_out.is_empty():
		msg["lm"] = lm_out
	if not dl_out.is_empty():
		msg["dl"] = dl_out
	if not of_out.is_empty():
		msg["of"] = of_out
	if not ew_out.is_empty():
		msg["ew"] = ew_out
	if not sl_out.is_empty():
		msg["sl"] = sl_out
	if not sh_out.is_empty():
		msg["sh"] = sh_out
	if not sx_out.is_empty():
		msg["sx"] = sx_out
	if not pc_out.is_empty():
		msg["pc"] = pc_out
	if not pu_out.is_empty():
		msg["pu"] = pu_out
	if not asks_log.is_empty():
		pass
	return msg


var _v2_ad: RefCounted = null
var _v2_draw: RefCounted = null
var _v2_draw_gen := -1


func _on_v2_push_meta(keys: Array) -> void:
	if _v2_ad == null or _v2_draw == null:
		return
	if int(_v2_ad.get("generation")) != _v2_draw_gen:
		return
	_v2_draw.call("update_pieces", BeltItems.v2_pieces_meta_for(_v2_ad, LANE_INSET, keys))


func _sample_v2_drawn(draw_v2: RefCounted, ad: RefCounted, sample_t: int) -> Array:
	var drawn_items: Array = []
	var eng_obj: Variant = ad.get("eng")
	if eng_obj == null:
		return drawn_items
	var eng := eng_obj as RefCounted
	if int(eng.call("line_count")) <= 0:
		return drawn_items
	var lines: PackedInt64Array = ad.call("lines_drawn")
	var darr: PackedFloat64Array = draw_v2.call("items_at", float(sample_t), lines)
	var di := 0
	while di + 6 < darr.size():
		drawn_items.append([
			int(darr[di]),
			int(darr[di + 1]),
			darr[di + 2],
			darr[di + 3],
			darr[di + 4],
			darr[di + 5],
			int(darr[di + 6])
		])
		di += 7
	return drawn_items


func _gpu_frame_sample(draw_v2: RefCounted, ad: RefCounted, dec: RefCounted, draw_path: String, dt: int, ticks: int,
		drawn_by_tick: Dictionary) -> void:
	var eng_v: Variant = ad.get("eng")
	if dt < 0 or eng_v == null or int((eng_v as RefCounted).call("line_count")) <= 0:
		return
	var lines_d: PackedInt64Array = ad.call("lines_drawn")
	var gd: Dictionary = draw_v2.call("gpu_frame", lines_d, float(dt) + _frac, false, 0)
	dec.call("apply", gd)
	if dt < ticks and not drawn_by_tick.has(dt):
		if draw_path == "gpu":
			drawn_by_tick[dt] = dec.call("drawn_rows_slotted", draw_v2.call("gpu_slot_uids"))
		else:
			drawn_by_tick[dt] = _rows_of(draw_v2.call("gpu_eval_items_at", float(dt) + _frac, PackedInt64Array()))


static func _rows_of(darr: PackedFloat64Array) -> Array:
	var out: Array = []
	var di := 0
	while di + 6 < darr.size():
		out.append([int(darr[di]), int(darr[di + 1]), darr[di + 2], darr[di + 3], darr[di + 4], darr[di + 5], int(darr[di + 6])])
		di += 7
	return out


func _run_v2(spec: Dictionary, extra_flags: PackedStringArray) -> Dictionary:
	var v2_flags := PackedStringArray(["--belt-engine=v2", "--belt-v2-async=off", "--belt-v2-log=off"])
	v2_flags.append_array(extra_flags)
	BeltV2.read_flags(v2_flags)

	var ad: RefCounted = BeltV2.new()
	var draw_v2: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	draw_v2.call("set_capture_skip", false)
	draw_v2.call("set_async_skip", false)
	draw_v2.call("set_stats_fast", false)
	if extra_flags.has("--belt-v2-ease=off"):
		draw_v2.call("set_ease", false)
	if extra_flags.has("--belt-v2-draw-back=old"):
		draw_v2.call("set_back_hold", false)
	if extra_flags.has("--belt-v2-patch-rehome=off") or extra_flags.has("--belt-v2-patch-rehome=old"):
		draw_v2.call("set_patch_rehome", false)
	if extra_flags.has("--belt-v2-rehome-partial=off") or extra_flags.has("--belt-v2-rehome-partial=old"):
		draw_v2.call("set_rehome_partial", false)
	if extra_flags.has("--belt-v2-gone-ghost=off") or extra_flags.has("--belt-v2-gone-ghost=old"):
		draw_v2.call("set_gone_ghost", false)
	if extra_flags.has("--belt-v2-turn-ghost=off") or extra_flags.has("--belt-v2-turn-ghost=old"):
		draw_v2.call("set_turn_ghost", false)
	elif extra_flags.has("--belt-v2-turn-ghost=on"):
		draw_v2.call("set_turn_ghost", true)
	# (v2-rebuild-frame) --belt-lab-draw=gpu: each tick drawn by the GPU path as a client frame draws it (gpu_frame at the
	# drawn tick, every frame), sampled from what is uploaded (belt_v2_gpu_decode.gd, the shader's twin over the uploaded
	# pages); =mirror: the same frames, sampled from the native copy of the tables (gpu_eval_items_at); default: items_at
	var draw_path := "records"
	var jump := 0.5  # --belt-v2-draw-jump (v2-rebuild-frame): native evaluators and the decoder alike
	var jump_hold := true
	for f in extra_flags:
		if f.begins_with("--belt-lab-frac="):
			_frac = clampf(f.substr(16).to_float(), 0.0, 0.99)
		if f.begins_with("--belt-lab-draw="):
			draw_path = f.substr(16)
		if f.begins_with("--belt-v2-draw-jump="):
			var jv := f.get_slice("=", 1)
			jump = 0.0 if jv == "lerp" or jv == "old" or jv == "off" else maxf(0.0, jv.to_float())
		if f.begins_with("--belt-v2-jump-hold="):
			var jh := f.get_slice("=", 1)
			jump_hold = not (jh == "off" or jh == "false" or jh == "0")
	if draw_v2.has_method("set_draw_jump"):
		draw_v2.call("set_draw_jump", jump)
	if draw_v2.has_method("set_draw_jump_hold"):
		draw_v2.call("set_draw_jump_hold", jump_hold)
	var dec: RefCounted = null
	if draw_v2.has_method("set_draw_snap") and not extra_flags.has("--belt-v2-draw-snap=off"):
		draw_v2.call("set_draw_snap", true)
	if draw_path == "gpu" or draw_path == "mirror":
		draw_v2.call("set_draw_snap", true)
		draw_v2.call("set_gpu_mode", true)
		dec = GpuDecode.new()
		dec.set("jump", -jump if jump_hold else jump)

	_v2_ad = ad
	_v2_draw = draw_v2
	_v2_draw_gen = -1
	ad.set("meta_sink", Callable(self, "_on_v2_push_meta"))

	var ticks: int = int(spec.get("ticks", 180))
	var draw_lag: int = clampi(int(spec.get("draw_lag", 6)), 0, 30)
	var bre_delay: int = maxi(1, int(spec.get("bre_delay", 2)))
	var auto_bre: bool = bool(spec.get("auto_bre", true))
	var belt_height: float = float(spec.get("belt_height", 0.16))
	# (v2-rebuild-frame) "engine_ahead": after each tick's update the engine runs on this many ticks (the client's engine
	# runs ahead of the reads, so every update rewinds it and every capture is a partial resync); 0 (default) = before
	var engine_ahead: int = clampi(int(spec.get("engine_ahead", 0)), 0, 30)

	var cur_truth := {}
	var init_truth := {}
	var loaded_keys := {}
	var pending_bre: Array = []
	var asks_events: Array = []
	var frames: Array = []
	var drawn_by_tick := {}
	var sim_by_tick := {}
	var ledger_breaks := 0
	var block_errors := 0

	var total_steps: int = ticks + draw_lag
	for t in total_steps:
		_apply_truth_deltas(spec, t, cur_truth, init_truth, loaded_keys)
		var msg: Dictionary = _build_msg_for_tick(spec, t, cur_truth, init_truth, loaded_keys, pending_bre, asks_events)
		if t > 0 and (msg.has("dl") or msg.has("lm")) and str(spec.get("sample", "pre")) != "live":
			var pre_eng: Variant = ad.get("eng")
			if pre_eng != null and int((pre_eng as RefCounted).call("line_count")) > 0:
				for u in range(maxi(0, t - draw_lag), mini(t, ticks)):
					if not drawn_by_tick.has(u):
						drawn_by_tick[u] = _sample_v2_drawn(draw_v2, ad, u)
		if not msg.is_empty():
			ad.call("route_now", [msg])
		elif ad.get("eng") != null and int((ad.get("eng") as RefCounted).call("line_count")) > 0:
			(ad.get("eng") as RefCounted).call("step_to", t)

		var eng: RefCounted = ad.get("eng") as RefCounted
		if eng != null and int(ad.get("generation")) != _v2_draw_gen:
			_v2_draw_gen = int(ad.get("generation"))
			draw_v2.call("attach", eng)
			draw_v2.call("set_pieces", BeltItems.v2_pieces_meta(ad, LANE_INSET))
			draw_v2.call("set_height", belt_height)
			if t == 0 and int(eng.call("line_count")) > 0:
				draw_v2.call("capture")

		if t < ticks:
			var stepped_back := false
			if engine_ahead > 0 and eng != null and int(eng.call("line_count")) > 0 and int(eng.call("tick")) > t:
				stepped_back = bool(eng.call("rewind", int(eng.call("tick")) - t))
			var sim_items: Array = []
			if eng != null:
				var raw_items: PackedInt64Array = eng.call("items")
				var i := 0
				while i + 4 < raw_items.size():
					sim_items.append([
						int(raw_items[i]),
						int(raw_items[i + 1]),
						int(raw_items[i + 2]),
						int(raw_items[i + 3]),
						int(raw_items[i + 4])
					])
					i += 5
			var v2_n: int = int(ad.call("v2_count"))
			var v1_n: int = int(ad.call("v1_count"))
			sim_by_tick[t] = {
				"t": t,
				"sim": sim_items,
				"v2_lanes": v2_n,
				"v1_lanes": v1_n,
				"gen": int(ad.get("generation")),
				"patches": int((ad.get("counters") as Dictionary).get("patches", 0)),
				"fallbacks": int((ad.get("counters") as Dictionary).get("patch_fallbacks", 0))
			}
			if stepped_back:
				eng.call("step_to", t + engine_ahead)

		if engine_ahead > 0 and eng != null and int(eng.call("line_count")) > 0:
			eng.call("step_to", t + engine_ahead)

		# (v2-rebuild-frame) the GPU path draws its frame here, between the tick's update (and its patch, and the pieces'
		# meta it pushed) and the capture: in the client the capture runs on the worker and frames go on meanwhile
		if dec != null:
			_gpu_frame_sample(draw_v2, ad, dec, draw_path, t - draw_lag, ticks, drawn_by_tick)

		if eng != null and int(eng.call("line_count")) > 0:
			draw_v2.call("capture")
			if not bool(eng.call("ledger_ok")):
				ledger_breaks += 1
			if not bool(eng.call("check_blocks")):
				block_errors += 1

		var asks: PackedInt64Array = ad.call("take_asks")
		if asks.size() > 0:
			var ask_list: Array = []
			for ai in asks.size():
				ask_list.append(int(asks[ai]))
			if t < ticks:
				asks_events.append({"t": t, "keys": ask_list})
			if auto_bre:
				pending_bre.append({"reply_tick": t + bre_delay, "keys": ask_list})

		var dt: int = t - draw_lag
		if dec != null:
			pass
		elif dt >= 0 and dt < ticks and not drawn_by_tick.has(dt):
			drawn_by_tick[dt] = _sample_v2_drawn(draw_v2, ad, dt)

	for ft in ticks:
		var srec: Dictionary = sim_by_tick.get(ft, {"t": ft, "sim": [], "v2_lanes": 0, "v1_lanes": 0}) as Dictionary
		srec["drawn"] = drawn_by_tick.get(ft, [])
		frames.append(srec)

	var counters: Dictionary = (ad.get("counters") as Dictionary).duplicate()
	var dstats: Dictionary = draw_v2.call("stats")
	var wstats: Dictionary = (ad.get("eng") as RefCounted).call("wire_stats") if ad.get("eng") != null else {}
	_v2_ad = null
	_v2_draw = null

	return {
		"engine": "v2",
		"ticks": ticks,
		"draw_lag": draw_lag,
		"frames": frames,
		"asks": asks_events,
		"ledger_breaks": ledger_breaks,
		"block_errors": block_errors,
		"counters": counters,
		"draw_stats": dstats,
		"wire_stats": wstats,
		"draw_path": draw_path,
		"gpu_refused": int(dec.get("refused")) if dec != null else 0,
	}


func _v1_masked(p: Vector3, mask_on: bool, mask_tiles: Array) -> bool:
	if not mask_on:
		return false
	var side := 2048
	var cx: int = posmod(floori(p.x * 4.0), side)
	var cz: int = posmod(floori(p.z * 4.0), side)
	var img: Variant = mask_tiles[(cz >> 9) * 4 + (cx >> 9)]
	if img == null:
		return false
	return (img as Image).get_pixel(cx & 511, cz & 511).r > 0.5


func _run_v1(spec: Dictionary, extra_flags: PackedStringArray) -> Dictionary:
	var v1_flags := PackedStringArray(["--belt-engine=v1"])
	v1_flags.append_array(extra_flags)
	BeltItems.read_flags(v1_flags)
	BeltItems.State.force_gd = false
	BeltItems.State.draw_native = true
	BeltItems.State.lattice_native = true

	var state := BeltItems.State.new()
	var ticks: int = int(spec.get("ticks", 180))
	var draw_lag: int = clampi(int(spec.get("draw_lag", 6)), 0, 30)
	var bre_delay: int = maxi(1, int(spec.get("bre_delay", 2)))
	var auto_bre: bool = bool(spec.get("auto_bre", true))
	state.height = float(spec.get("belt_height", 0.16))

	var cur_truth := {}
	var init_truth := {}
	var loaded_keys := {}
	var pending_bre: Array = []
	var asks_events: Array = []
	var known := {}
	var full := false
	var mask_tiles: Array = []
	mask_tiles.resize(16)
	var mask_on := false
	var sim_by_tick := {}
	var drawn_by_tick := {}
	var total_asked := 0
	var total_rewrites := 0

	var total_steps: int = ticks + draw_lag
	for t in total_steps:
		_apply_truth_deltas(spec, t, cur_truth, init_truth, loaded_keys)
		var msg: Dictionary = _build_msg_for_tick(spec, t, cur_truth, init_truth, loaded_keys, pending_bre, asks_events)

		var dt: int = t - draw_lag
		var fold_t: float = float(maxi(0, dt))
		var job := BeltItems.Job.new()
		job.state = state
		job.known = known.duplicate()
		job.full = full
		if not msg.is_empty():
			job.msgs.append(msg)
		else:
			job.msgs.append({"t": "bs", "k": t, "p": 1, "part": 1, "parts": 1})
		job.fold_tick = fold_t
		job.lead = 2.0
		job.now_msec = t * 16
		job.run()

		full = not job.unknown.is_empty()
		for id in job.unknown:
			known[id] = [Vector3.ZERO, false, 0.07]
		for e in job.lat_mask_tiles:
			var ea: Array = e as Array
			mask_tiles[int(ea[0])] = ea[1]
		mask_on = job.lat_lanes > 0

		if job.resend.size() > 0:
			var ask_list: Array = []
			for ai in job.resend.size():
				ask_list.append(int(job.resend[ai]))
			total_asked += ask_list.size()
			if t < ticks:
				asks_events.append({"t": t, "keys": ask_list})
			if auto_bre:
				pending_bre.append({"reply_tick": t + bre_delay, "keys": ask_list})

		if state.sim.has_method("take_rewrites"):
			var rw: PackedInt64Array = state.sim.call("take_rewrites")
			# Keep approximate count if rewrite_log_on was set; else zero
			if not rw.is_empty():
				total_rewrites += 1

		if t < ticks:
			var st_arr: Array = state.sim.items_state()
			var uids: PackedInt64Array = st_arr[0]
			var keys: PackedInt64Array = st_arr[1]
			var poss: PackedInt32Array = st_arr[2]
			var sim_items: Array = []
			for i in uids.size():
				sim_items.append([int(uids[i]), int(keys[i]), int(poss[i]), -1, -1])
			sim_by_tick[t] = {
				"t": t,
				"sim": sim_items,
				"v2_lanes": 0,
				"v1_lanes": state.lanes.size()
			}

		if dt >= 0 and dt < ticks:
			var drawn_items: Array = []
			var rel: float = float(dt) - job.clock_base
			for id_v in known.keys():
				var iid: int = int(id_v)
				if state.draw != null:
					for de in state.draw.drawn(iid, rel):
						if de != null:
							var da: Array = de as Array
							var p: Vector3 = da[0]
							if not _v1_masked(p, mask_on, mask_tiles):
								drawn_items.append([-1, -1, -1.0, p.x, p.y, p.z, 1])
			if state.lattice != null and state.lattice.has_method("kind_keys"):
				for kk_v in (state.lattice.call("kind_keys") as Array):
					var kk: int = int(kk_v)
					for le in (state.lattice.call("drawn_lattice", kk, rel) as Array):
						if le != null:
							var la: Array = le as Array
							var lp: Vector3 = la[0]
							drawn_items.append([-1, -1, -1.0, lp.x, lp.y, lp.z, 1])
			drawn_by_tick[dt] = drawn_items

	var frames: Array = []
	for ft in ticks:
		var srec: Dictionary = sim_by_tick.get(ft, {"t": ft, "sim": [], "v2_lanes": 0, "v1_lanes": 0}) as Dictionary
		srec["drawn"] = drawn_by_tick.get(ft, [])
		frames.append(srec)

	return {
		"engine": "v1",
		"ticks": ticks,
		"draw_lag": draw_lag,
		"frames": frames,
		"asks": asks_events,
		"ledger_breaks": 0,
		"block_errors": 0,
		"counters": {"asked": total_asked, "rewrites": total_rewrites},
		"draw_stats": state.draw.stats() if state.draw != null else {},
		"wire_stats": {},
	}
