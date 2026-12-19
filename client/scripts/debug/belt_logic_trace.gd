extends RefCounted
## Tick history of nearby bridge decisions. Each row is lane key, reason, count (-1 if
## unknown), geometry kind, start/middle/end in the same 1/256 units as bs.lm.
const HISTORY := 180
const GROUPS := ["Drift", "Splitter", "Prediction", "Inserter", "Schedule", "Boundary", "Full read", "Watch", "Skipped"]
const COLORS := ["78c5ff", "ffc05c", "c99aff", "55e3bd", "f0ed73", "ff91cc", "ff776b", "96e57b", "adb6c8"]
const SPLIT_GROUPS := [
	"Synchronized prediction", "Routing state learned", "Visually equivalent",
	"Safety verification", "Confidence invalidated", "Prediction incorrect",
	"Downstream wake-up", "Sleeping splitter"
]
const SPLIT_COLORS := ["4ce06b", "58a6ff", "c084fc", "facc15", "fb923c", "f87171", "2dd4bf", "cbd5e1"]
const SPLIT_CODES := {
	"sp_sync": 0, "sp_learn": 1, "sp_equiv": 2, "sp_audit": 3,
	"sp_inval": 4, "sp_miss": 5, "sp_wake": 6, "sp_sleep": 7
}
const SDIAG_TO_CODE := ["", "sp_sync", "sp_learn", "sp_equiv", "sp_audit", "sp_inval", "sp_miss", "sp_wake", "sp_sleep"]
# Index in GROUPS, then a human-readable reason. Prediction and skip never mean a physical read.
const REASONS := {
	"drift": [0, "Drift · count and ends"],
	"sched_skip": [8, "Scheduled source · skip watch"],
	"loader_skip": [8, "Scheduled loader · skip watch"],
	"cert_drift": [0, "Certainty · forced drift check"],
	"sq_id": [1, "Splitter · verify front ID"],
	"sq_contents": [1, "Splitter · inspect contents"],
	"split_checkpoint": [1, "Splitter · checkpoint"],
	"identity": [0, "Compare first and last item IDs"],
	"fingerprint": [0, "Drift · inspect item identities"],
	"split_in": [1, "Splitter · input watch"],
	"split_out": [1, "Splitter · output watch"],
	"sx_move": [1, "Output moved · inspect input"],
	"sx_beat": [1, "Splitter · periodic front check"],
	"sx_front": [1, "Splitter · check front ID"],
	"cross": [1, "Splitter · crossing evidence"],
	"held_input": [1, "Recheck held input"],
	"learn": [1, "Splitter · learn routing"],
	"release": [1, "Recheck after hold"],
	"hold": [1, "Send input hold"],
	"advance": [1, "Send forward movement"],
	"pf_verify_flow": [1, "Verify predicted flow"],
	"pf_verify_jam": [1, "Verify predicted backup"],
	"sq_verify": [1, "Quiet splitter · checkpoint"],
	"pf_flow": [2, "Predict flow · no check"],
	"pf_jam": [2, "Predict backup · no check"],
	"sp_sync": [1, "Splitter · synchronized prediction"],
	"sp_learn": [1, "Splitter · routing state learned"],
	"sp_equiv": [2, "Splitter · visually equivalent"],
	"sp_audit": [1, "Splitter · safety verification"],
	"sp_inval": [1, "Splitter · confidence invalidated"],
	"sp_miss": [1, "Splitter · prediction incorrect"],
	"sp_wake": [5, "Splitter · downstream wake-up"],
	"sp_sleep": [8, "Splitter · sleeping"],
	"fr_avoid": [2, "Full read · avoided by prediction"],
	"fr_dedup": [8, "Full read · duplicate suppressed"],
	"hand": [3, "Inserter · transfer check"],
	"take": [3, "Inserter picked up · check lane"],
	"put": [3, "Inserter dropped · check lane"],
	"feeder": [3, "Pickup · recheck feeder"],
	"mine": [4, "Drill deposited · check lane"],
	"middle": [0, "Drift · sample interior item"],
	"shift": [1, "Packed splitter · IDs shifted"],
	"run_id": [7, "Packed group · front ID"],
	"wake": [3, "Input activity · wake lane"],
	"pickup": [3, "Watch pickup tile"],
	"behind": [3, "Watch behind pickup"],
	"drop": [3, "Watch drop tile"],
	"anchor": [3, "Machine · check output belt"],
	"schedule": [4, "Scheduled drop · find new item"],
	"schedule_before": [4, "Scheduled pickup · before"],
	"schedule_after": [4, "Scheduled pickup · compare"],
	"schedule_count": [4, "Schedule · count lane"],
	"loader": [4, "Scheduled loader · check"],
	"loader_next": [4, "Loader · check neighbour"],
	"edge_pass": [5, "Boundary · scheduled check"],
	"edge_sample": [5, "Edge flow · sample front"],
	"boundary": [5, "Watch outgoing lane"],
	"feed": [5, "Watch incoming lane"],
	"read_load": [6, "Full read · first load"],
	"read_reload": [6, "Full read · reload"],
	"read_next": [6, "Full read · reconnect lane"],
	"read_exits": [6, "Full read · exit"],
	"read_catch": [6, "Full read · belt built"],
	"read_run": [6, "Full read · packed run"],
	"read_tail": [6, "Full read · downstream change"],
	"read_settle": [6, "Full read · settling nearby"],
	"read_settled": [6, "Full read · lane settled"],
	"read_watched": [6, "Full read · watch changed"],
	"read_asked": [6, "Full read · client requested"],
	"read_ins": [6, "Full read · inserter transfer"],
	"read_edge": [6, "Full read · boundary"],
	"read_meta": [6, "Full read · topology change"],
	"read_loader": [6, "Full read · loader"],
	"read_cert": [6, "Full read · certainty check"],
	"read_hrun": [6, "Full read · packed group"],
	"read_split_wake": [6, "Full read · splitter wake"],
	"group_read": [6, "Full read · group request"],
	"watch": [7, "Scheduled watch"],
	"checkpoint": [7, "Checkpoint · verify lane"],
	"certainty": [7, "Certainty · audit lane"],
	"summary": [7, "Group · check end"],
	"group_scan": [7, "Group · inspect contents"],
	"run_f": [7, "Packed group · front"],
	"run_b": [7, "Packed group · back"],
	"run_s": [7, "Packed group · interior sample"],
	"quiet": [8, "Quiet timer · skipped"],
	"quiet_split": [8, "Settled splitter · skipped"],
}

var frames: Array[Dictionary] = []
var held: Dictionary = {}
var missing_ticks := 0
var last_tick := -1
var surface := -1

static func group(row: Array) -> int:
	var code := str(row[1])
	return int(REASONS[code][0]) if REASONS.has(code) else (6 if code.begins_with("read_") else 7)

static func why(row: Array) -> String:
	var code := str(row[1])
	return str(REASONS[code][1]) if REASONS.has(code) else code.capitalize()

static func color(row: Array) -> Color:
	return Color(COLORS[group(row)])

static func split_group(code: String) -> int:
	return int(SPLIT_CODES[code]) if SPLIT_CODES.has(code) else -1

static func split_color(code: String) -> Color:
	var idx := split_group(code)
	return Color(SPLIT_COLORS[idx]) if idx >= 0 else Color.TRANSPARENT

static func split_event_color(ev: int) -> Color:
	if ev >= 1 and ev <= SPLIT_COLORS.size():
		return Color(SPLIT_COLORS[ev - 1])
	return Color.TRANSPARENT

static func lane(row: Array) -> int:
	return ((int(row[0]) - 1) & 7) + 1

static func point(row: Array, index: int) -> Vector2:
	return Vector2(float(row[index]), float(row[index+1])) / 256.0

static func location(row: Array) -> String:
	var p := point(row, 6).floor()
	return "%d, %d   L%d" % [int(p.x), int(p.y), lane(row)]

var recording := false
var clip: Array[Dictionary] = []
var clip_counts := PackedInt64Array()
var clip_sp_counts := PackedInt64Array()
var clip_fr_by_cause: Dictionary = {}
var clip_fr_totals: Dictionary = {"dc_total": 0, "dc_reused": 0, "dup_suppressed": 0, "reads_avoided": 0}
var counted := 0
var start_after := -1
var replay := false

func _init() -> void:
	clip_counts.resize(GROUPS.size())
	clip_sp_counts.resize(SPLIT_GROUPS.size())

func begin_capture() -> void:
	clip.clear()
	clip_counts = PackedInt64Array()
	clip_counts.resize(GROUPS.size())
	clip_sp_counts = PackedInt64Array()
	clip_sp_counts.resize(SPLIT_GROUPS.size())
	clip_fr_by_cause.clear()
	clip_fr_totals = {"dc_total": 0, "dc_reused": 0, "dup_suppressed": 0, "reads_avoided": 0}
	counted = 0
	start_after = last_tick
	held = {}
	replay = false
	recording = true

func stop_capture() -> void:
	recording = false
	replay = not clip.is_empty()
	if replay:
		held = clip.front()

func _capture_fr_meta(frame: Dictionary, msg: Dictionary, in_clip: bool) -> void:
	var raw_fr: Variant = msg.get("fr_meta", {})
	if raw_fr is Array:
		raw_fr = {}
	if not raw_fr is Dictionary or (raw_fr as Dictionary).is_empty():
		return
	var fm: Dictionary = raw_fr as Dictionary
	var parsed_bc: Dictionary = {}
	var raw_bc: Variant = fm.get("by_cause", {})
	if raw_bc is Array:
		raw_bc = {}
	if raw_bc is Dictionary:
		var bc_dict: Dictionary = raw_bc as Dictionary
		for cause_key: Variant in bc_dict:
			var arr_v: Variant = bc_dict[cause_key]
			if arr_v is Array and (arr_v as Array).size() == 8:
				var arr: Array = arr_v as Array
				var vec := PackedInt64Array()
				vec.resize(8)
				var valid := true
				for j in 8:
					if typeof(arr[j]) not in [TYPE_INT, TYPE_FLOAT]:
						valid = false
						break
					vec[j] = int(round(float(arr[j])))
				if valid:
					parsed_bc[str(cause_key)] = vec
	var parsed_chains: Dictionary = {}
	var raw_ch: Variant = fm.get("chains", {})
	if raw_ch is Array:
		raw_ch = {}
	if raw_ch is Dictionary:
		var ch_dict: Dictionary = raw_ch as Dictionary
		for ck: Variant in ch_dict:
			parsed_chains[str(ck)] = str(ch_dict[ck])
	var clean_fm: Dictionary = {
		"by_cause": parsed_bc,
		"dc_total": int(fm.get("dc_total", 0)),
		"dc_reused": int(fm.get("dc_reused", 0)),
		"dup_suppressed": int(fm.get("dup_suppressed", 0)),
		"reads_avoided": int(fm.get("reads_avoided", 0)),
		"chains": parsed_chains,
	}
	frame["fr_meta"] = clean_fm
	if in_clip:
		for fk: String in ["dc_total", "dc_reused", "dup_suppressed", "reads_avoided"]:
			clip_fr_totals[fk] = int(clip_fr_totals.get(fk, 0)) + int(clean_fm[fk])
		for cause_k: String in parsed_bc:
			var src_v: PackedInt64Array = parsed_bc[cause_k]
			var dst_v: PackedInt64Array = clip_fr_by_cause.get(cause_k, PackedInt64Array())
			if dst_v.size() != 8:
				dst_v = PackedInt64Array()
				dst_v.resize(8)
			for j in 8:
				dst_v[j] += src_v[j]
			clip_fr_by_cause[cause_k] = dst_v

func _capture_sp_bridge(frame: Dictionary, msg: Dictionary) -> void:
	var raw_sb: Variant = msg.get("sp_bridge", {})
	if raw_sb is Array:
		raw_sb = {}
	if not raw_sb is Dictionary or (raw_sb as Dictionary).is_empty():
		return
	var sb: Dictionary = raw_sb as Dictionary
	var by_unit: Dictionary = {}
	var raw_bu: Variant = sb.get("by_unit", {})
	if raw_bu is Array:
		raw_bu = {}
	if raw_bu is Dictionary:
		var bu_dict: Dictionary = raw_bu as Dictionary
		for uk: Variant in bu_dict:
			var uv: Variant = bu_dict[uk]
			if uv is Array and (uv as Array).size() >= 2:
				var u_arr: Array = uv as Array
				by_unit[int(uk)] = [int(u_arr[0]), str(u_arr[1])]
	frame["sp_bridge"] = {
		"checks_avoided": int(sb.get("checks_avoided", 0)),
		"by_unit": by_unit,
	}

func _capture(frame: Dictionary, msg: Dictionary, splitter_snap: Array = []) -> void:
	if recording and int(frame.tick) > start_after:
		if clip.is_empty() or int(frame.tick) > int(clip.back().tick):
			clip.append(frame)
	if int(msg.part) != 1:
		return
	var in_clip: bool = not clip.is_empty() and int(frame.tick) >= int(clip.front().tick) and int(frame.tick) <= int(clip.back().tick)
	var sp_counts := PackedInt64Array()
	sp_counts.resize(SPLIT_GROUPS.size())
	if msg.has("totals"):
		var totals: Variant = msg.totals
		if totals is Array and (totals as Array).is_empty():
			totals = {}
		if totals is Dictionary:
			var tot_dict: Dictionary = totals as Dictionary
			var counts := PackedInt64Array()
			counts.resize(GROUPS.size())
			var ok := true
			for code: Variant in tot_dict:
				var val: Variant = tot_dict[code]
				if not code is String or typeof(val) not in [TYPE_INT, TYPE_FLOAT] or float(val) < 0.0:
					ok = false
					break
				var c_str: String = str(code)
				counts[group([0, c_str])] += int(val)
				if SPLIT_CODES.has(c_str):
					sp_counts[int(SPLIT_CODES[c_str])] += int(val)
			if ok:
				frame.counts = counts
				if in_clip:
					for i in GROUPS.size():
						clip_counts[i] += counts[i]
					counted += 1
	_capture_fr_meta(frame, msg, in_clip)
	_capture_sp_bridge(frame, msg)
	var sp_map: Dictionary = {}
	for row_v: Variant in splitter_snap:
		if not row_v is Dictionary:
			continue
		var row_d: Dictionary = row_v as Dictionary
		var unit_id := int(row_d.get("unit", -1))
		if unit_id < 0:
			continue
		var sides: Array = []
		if sp_map.has(unit_id):
			sides = sp_map[unit_id] as Array
		sides.append(row_d.duplicate())
		sp_map[unit_id] = sides
		var ev := int(row_d.get("diag_event", 0))
		if ev >= 1 and ev <= SPLIT_GROUPS.size():
			sp_counts[ev - 1] += 1
	if not sp_map.is_empty():
		frame["splitters"] = sp_map
	frame["sp_counts"] = sp_counts
	if in_clip:
		for i in SPLIT_GROUPS.size():
			clip_sp_counts[i] += sp_counts[i]

func clear() -> void:
	clip.clear()
	clip_counts = PackedInt64Array()
	clip_counts.resize(GROUPS.size())
	clip_sp_counts = PackedInt64Array()
	clip_sp_counts.resize(SPLIT_GROUPS.size())
	clip_fr_by_cause.clear()
	clip_fr_totals = {"dc_total": 0, "dc_reused": 0, "dup_suppressed": 0, "reads_avoided": 0}
	recording = false
	replay = false
	counted = 0
	frames.clear()
	held = {}
	last_tick = -1
	missing_ticks = 0
	surface = -1

func receive(msg: Dictionary, splitter_snap: Array = []) -> bool:
	var k := int(msg.get("k", -1))
	var part := int(msg.get("part", 0))
	var parts := int(msg.get("parts", 0))
	if k < 0 or part < 1 or parts < part or parts > 40:
		return false
	var si := int(msg.get("si", -1))
	if surface != si:
		clear()
		surface = si
	var data: Variant = msg.get("rows", [])
	if not (data is Array or (data is Dictionary and (data as Dictionary).is_empty())) or (data is Array and (data as Array).size() > 40):
		return false
	if data is Array:
		for row_v: Variant in (data as Array):
			if not row_v is Array:
				return false
			var row: Array = row_v as Array
			if row.size() != 10 or not row[1] is String:
				return false
			for i in [0, 2, 3, 4, 5, 6, 7, 8, 9]:
				if typeof(row[i]) not in [TYPE_INT, TYPE_FLOAT]:
					return false
	var frame: Dictionary
	if k > last_tick:
		if last_tick >= 0:
			missing_ticks += k - last_tick - 1
		last_tick = k
		frame = {"tick":k, "parts":parts, "chunks":{}, "rows":[], "lost":int(msg.get("lost",0)),
			"missing":int(msg.get("missing",0)), "speed":float(msg.get("sp",1.0))}
		frames.append(frame)
		if frames.size() > HISTORY:
			frames.pop_front()
	else:
		for i in range(frames.size()-1, maxi(-1, frames.size()-9), -1):
			if int(frames[i].tick) == k:
				frame = frames[i]
				break
	if frame.is_empty() or int(frame.parts) != parts or (frame.chunks as Dictionary).has(part):
		return false
	_capture(frame, msg, splitter_snap)
	if recording and clip.size() >= HISTORY:
		stop_capture()
	var chunks: Dictionary = frame.chunks as Dictionary
	chunks[part] = data if data is Array else []
	var rows_out: Array = frame.rows as Array
	rows_out.clear()
	for index in range(1, parts+1):
		if chunks.has(index):
			rows_out.append_array(chunks[index] as Array)
	return true

func current() -> Dictionary:
	if not held.is_empty():
		return held
	return frames.back() if not frames.is_empty() else {}

func step(direction: int) -> void:
	var source := clip if replay else frames
	if source.is_empty():
		return
	var k := int(current().tick)
	if direction < 0:
		for i in range(source.size()-1, -1, -1):
			if int(source[i].tick) < k:
				held = source[i]
				return
	else:
		for frame in source:
			if int(frame.tick) > k:
				held = frame
				return
