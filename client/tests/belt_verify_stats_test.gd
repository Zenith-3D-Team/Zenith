extends SceneTree
## belt_verify_stats.gd (--belt-verify-hud): totals, rates over a moved clock, unknown names appear and are grouped,
## off = no work, the headline sums the corrections' rates, the panel's text from a snapshot, and the HUD node builds.
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_verify_stats_test.gd

const Stats := preload("res://scripts/world/belt_verify_stats.gd")
const Hud := preload("res://scripts/debug/belt_verify_hud.gd")
const Sched := preload("res://scripts/world/belt_sched.gd")
const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltGroups := preload("res://scripts/world/belt_groups.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BridgeScript := preload("res://scripts/net/bridge.gd")
const Switches := preload("res://scripts/switches.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL " + what)


func _initialize() -> void:
	# Off: nothing counted, nothing kept.
	Stats.on = false
	Stats.clear()
	Stats.add("read.replaced", 5)
	Stats.set_value("grp.differ", 3)
	Stats.set_total("sched.misses", 9)
	var off := Stats.snapshot(0)
	_check((off["names"] as Dictionary).is_empty(), "off: no names kept")
	Stats.clear()
	Stats.on = true
	# Totals and rates over a moved clock.
	Stats.snapshot(0)
	Stats.add("read.replaced", 10)
	Stats.add("read.replaced")
	var a := Stats.snapshot(1000)
	var e: Dictionary = a["names"]["read.replaced"]
	_check(absf(float(e["total"]) - 11.0) < 0.001, "total 11 (%s)" % e)
	_check(absf(float(e["rate"]) - 11.0) < 0.001, "rate 11/s over 1 s (%s)" % e)
	_check(absf(float(a["headline"]) - 11.0) < 0.001, "headline = the correction's rate (%s)" % a["headline"])
	# The window moves: 5 s later with no more, the old sample falls out and the rate goes to 0.
	var b := Stats.snapshot(7000)
	_check(absf(float((b["names"]["read.replaced"] as Dictionary)["rate"])) < 0.001, "rate 0 once the window passed (%s)" % b["names"]["read.replaced"])
	# An unknown name appears by itself; a non-correction does not reach the headline; a total set elsewhere gets a rate.
	Stats.add("pred.adopted_moved", 4)
	Stats.add("read.ie", 100)
	Stats.set_total("sched.misses", 2.0)
	Stats.set_value("grp.differ", 7)
	var c := Stats.snapshot(8000)
	var names: Dictionary = c["names"]
	_check(names.has("pred.adopted_moved") and names.has("read.ie") and names.has("grp.differ"), "new names appear")
	_check(bool((names["grp.differ"] as Dictionary)["gauge"]) and absf(float((names["grp.differ"] as Dictionary)["total"]) - 7.0) < 0.001, "a level is a gauge")
	_check(absf(float(c["headline"]) - 6.0) < 0.001, "headline 6 = 4 adopted_moved + 2 misses, not read.ie (%s)" % c["headline"])
	# The text: headline first, groups in order, a line a name.
	var text := Stats.format(c)
	var lines := text.split("\n")
	_check(lines[0] == "belt corrections /s: 6.0", "text starts with the headline: %s" % lines[0])
	_check(text.find("[pred]") < text.find("[grp]") and text.find("[grp]") < text.find("[read]") and text.find("[read]") < text.find("[sched]"), "groups in order")
	_check(text.find("  differ 7") >= 0 and text.find("  adopted_moved 4") >= 0, "lines carry the short name and value: %s" % text)
	Stats.add("zz.custom")
	_check(Stats.format(Stats.snapshot(8500)).find("[zz]") >= 0, "an unlisted prefix gets a group")
	# The schedule's report pushes its figures.
	var s := Sched.new()
	s.sv_misses = 3
	s.report(100000)
	var d := Stats.snapshot(9000)["names"] as Dictionary
	_check(d.has("sched.misses") and absf(float((d["sched.misses"] as Dictionary)["total"]) - 3.0) < 0.001, "sched.report writes sched.misses")
	# The HUD node builds its text from the registry.
	var hud := Hud.new()
	root.add_child(hud)
	await process_frame
	hud.refresh()
	var label := hud.get_node("BeltVerifyText") as Label
	_check(label != null and label.text.begins_with("belt corrections /s:"), "hud label text")
	hud.free()
	_test_aggregate_rewrite_counters()
	_test_rewrite_count_off()
	_test_hand_and_cert_groups()
	_test_cert_wb_and_bridge()
	Stats.on = false
	Stats.clear()
	print("belt_verify_stats_test: %s" % ("PASS" if fails == 0 else "%d FAIL" % fails))
	quit(1 if fails > 0 else 0)


func _test_aggregate_rewrite_counters() -> void:
	var sims: Array = [BeltSim.new()]
	if ClassDB.class_exists(&"BeltSimNative"):
		sims.append(ClassDB.instantiate("BeltSimNative"))
	for s_idx in sims.size():
		var sim: RefCounted = sims[s_idx]
		var nm := "gd" if s_idx == 0 else "native"
		if s_idx == 1:
			_check(not bool(sim.call("get_rewrite_log_on")), "%s: rewrite_log_on defaults false" % nm)
		sim.set("edge_mode", BeltSim.EDGE_STOP)
		sim.set("rw_count_on", true)  # (g2-fix: rewrites are counted only for the readout, the summary log or the rewrite log)
		sim.step_to(0)
		sim.set_lane(100, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		# 1. Read changing the lane (front item at 0 holds the line standing) -> n_reads_applied=1, n_rewrites=1.
		sim.load_lane(100, 1, PackedInt64Array([10, 1, 0, 1, 11, 1, 64, 1]))
		sim.step_to(1)
		var vs: Dictionary = sim.verify_stats(false)
		_check(int(vs.get("n_reads_applied", -1)) == 1 and int(vs.get("n_rewrites", -1)) == 1
			and int(vs.get("n_rewrites_same", -1)) == 0 and int(vs.get("n_skipped_agreeing", -1)) == 0,
			"%s: first read rewrite: %s" % [nm, vs])
		# 2. Identical read with read_skip_same=true -> n_reads_applied=2, n_skipped_agreeing=1.
		sim.load_lane(100, 2, PackedInt64Array([10, 1, 0, 1, 11, 1, 64, 1]))
		sim.step_to(2)
		vs = sim.verify_stats(false)
		_check(int(vs.get("n_reads_applied", -1)) == 2 and int(vs.get("n_rewrites", -1)) == 1
			and int(vs.get("n_rewrites_same", -1)) == 0 and int(vs.get("n_skipped_agreeing", -1)) == 1,
			"%s: read_skip_same increments skipped_agreeing: %s" % [nm, vs])
		# 3. Identical read with read_skip_same=false -> rebuilds identically -> n_rewrites_same=1.
		sim.set("read_skip_same", false)
		sim.load_lane(100, 3, PackedInt64Array([10, 1, 0, 1, 11, 1, 64, 1]))
		sim.step_to(3)
		vs = sim.verify_stats(true)
		_check(int(vs.get("n_reads_applied", -1)) == 3 and int(vs.get("n_rewrites", -1)) == 1
			and int(vs.get("n_rewrites_same", -1)) == 1 and int(vs.get("n_skipped_agreeing", -1)) == 1,
			"%s: read_skip_same=false increments n_rewrites_same: %s" % [nm, vs])
		# Cumulative counters persist across verify_stats(true).
		var vs2: Dictionary = sim.verify_stats(false)
		_check(int(vs2.get("n_reads_applied", -1)) == 3 and int(vs2.get("n_rewrites", -1)) == 1
			and int(vs2.get("n_rewrites_same", -1)) == 1 and int(vs2.get("n_skipped_agreeing", -1)) == 1,
			"%s: cumulative counters not reset by verify_stats(true): %s" % [nm, vs2])
		# 4. verify_lane agreeing read skips before _apply_load -> n_skipped_agreeing increments, n_reads_applied unchanged.
		sim.set("verify_lane", true)
		sim.set_lane_group(100, 100, 0)
		sim.load_lane(100, 4, PackedInt64Array([20, 1, 0, 1, 21, 1, 64, 1]))
		sim.step_to(4)
		vs = sim.verify_stats(false)
		_check(int(vs.get("n_reads_applied", -1)) == 3 and int(vs.get("n_skipped_agreeing", -1)) == 2,
			"%s: verify_lane agreeing skip: %s" % [nm, vs])
		# 5. Wire through BeltItems.push_verify_sim_stats into BeltVerifyStats without --belt-truth-log.
		Stats.clear()
		Stats.on = true
		BeltItems.push_verify_sim_stats(sim)
		var snap := Stats.snapshot(1000)
		var names: Dictionary = snap["names"]
		_check(absf(float((names.get("read.applied", {}) as Dictionary).get("total", -1.0)) - 3.0) < 0.001
			and absf(float((names.get("read.rewrites", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001
			and absf(float((names.get("read.rewrites_same", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001
			and absf(float((names.get("read.skipped_agreeing", {}) as Dictionary).get("total", -1.0)) - 2.0) < 0.001,
			"%s: BeltVerifyStats received aggregate rewrite totals: %s" % [nm, names])


## (g2-fix) With the readout, the summary log and the rewrite log off, a read counts no rewrites (no lane copies,
## no extra relink); turned on, it does. Both twins.
func _test_rewrite_count_off() -> void:
	var sims: Array = [BeltSim.new()]
	if ClassDB.class_exists(&"BeltSimNative"):
		sims.append(ClassDB.instantiate("BeltSimNative"))
	for s_idx in sims.size():
		var sim: RefCounted = sims[s_idx]
		var nm := "gd" if s_idx == 0 else "native"
		_check(not bool(sim.get("rw_count_on")), "%s: rw_count_on defaults false" % nm)
		sim.set("edge_mode", BeltSim.EDGE_STOP)
		sim.step_to(0)
		sim.set_lane(100, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim.load_lane(100, 1, PackedInt64Array([10, 1, 0, 1, 11, 1, 64, 1]))
		sim.step_to(1)
		var vs: Dictionary = sim.verify_stats(false)
		_check(int(vs.get("n_reads_applied", -1)) == 1 and int(vs.get("n_rewrites", -1)) == 0
			and int(vs.get("n_rewrites_same", -1)) == 0,
			"%s: counting off: a rewriting read counts nothing: %s" % [nm, vs])
		sim.set("rw_count_on", true)
		sim.load_lane(100, 2, PackedInt64Array([12, 1, 0, 1, 13, 1, 64, 1]))
		sim.step_to(2)
		vs = sim.verify_stats(false)
		_check(int(vs.get("n_reads_applied", -1)) == 2 and int(vs.get("n_rewrites", -1)) == 1,
			"%s: counting on: the rewriting read counted: %s" % [nm, vs])


func _test_hand_and_cert_groups() -> void:
	_check(ClassDB.class_exists(&"BeltSimNative"), "BeltSimNative present for hand/cert test")
	if not ClassDB.class_exists(&"BeltSimNative"):
		return
	var keep_exact := BeltGroups.exact_on
	Stats.clear()
	Stats.on = true
	var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
	sim.set("edge_mode", BeltSim.EDGE_STOP)
	sim.step_to(0)
	sim.set_lane(801, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	sim.set_lane_group(801, 801, 0)
	sim.set("verify_exact", true)
	BeltGroups.exact_on = true
	var groups := BeltGroups.new()
	# Anchor item at 0 holds the dead-end lane standing.
	sim.put_item(801, 100, 1, 1, 0)
	# Hand actions: put (HAND_PUT=1), dup put (HAND_HAD=1), take (HAND_TAKEN=1), miss take (HAND_NONE=1).
	sim.put_at(2, 801, 101, 2, 1, 128, 0)
	sim.put_at(2, 801, 101, 2, 1, 128, 0)
	sim.step_to(2)
	sim.take_at(3, 100, 2, 1, 128, 0, 0)
	sim.take_at(4, 100, 99, 1, 128, 0, 0)
	sim.step_to(4)
	# Exact verify checks: one matching read (ok=1), one mismatching read (drift=1).
	sim.put_item(801, 102, 2, 1, 64)
	sim.load_lane(801, 5, PackedInt64Array([100, 1, 0, 1, 102, 2, 64, 1]))
	sim.step_to(5)
	groups.after_step(sim)
	sim.load_lane(801, 6, PackedInt64Array([100, 1, 0, 1, 103, 2, 96, 1]))
	sim.step_to(6)
	groups.after_step(sim)
	BeltItems.push_verify_sim_stats(sim, groups)
	Stats.set_value("cert.uncertain_lanes", 3.0)
	Stats.set_total("sched.hits", 1.0)
	Stats.set_total("split.hints", 2.0)
	Stats.set_value("split.settled", 1.0)
	var snap := Stats.snapshot(2000)
	var names: Dictionary = snap["names"]
	_check(not ("split.bre" in Stats.CORRECTIONS),
		"split.bre is not in CORRECTIONS (read.asked already counts resend)")
	_check(absf(float((names.get("hand.puts", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001
		and absf(float((names.get("hand.takes", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001
		and absf(float((names.get("hand.dedup_had", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001
		and absf(float((names.get("hand.take_none", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001,
		"hand.* totals from n_hand: %s" % names)
	_check(absf(float((names.get("cert.ok", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001
		and absf(float((names.get("cert.drift", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001
		and absf(float((names.get("cert.checks", {}) as Dictionary).get("total", -1.0)) - 2.0) < 0.001
		and bool((names.get("cert.uncertain_lanes", {}) as Dictionary).get("gauge", false))
		and absf(float((names.get("cert.uncertain_lanes", {}) as Dictionary).get("total", -1.0)) - 3.0) < 0.001,
		"cert.* totals and gauge: %s" % names)
	# Zero double-counting when groups.after_step + push_verify_sim_stats both ran.
	_check(absf(float((names.get("read.applied", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001
		and absf(float((names.get("read.skipped_agreeing", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001,
		"no double counting with groups.after_step: %s" % names)
	var text := Stats.format(snap)
	_check(text.find("[read]") < text.find("[hand]") and text.find("[hand]") < text.find("[cert]")
		and text.find("[cert]") < text.find("[sched]") and text.find("[sched]") < text.find("[split]"),
		"GROUPS order [read] < [hand] < [cert] < [sched] < [split]: %s" % text)
	_check(text.find("  puts 1") >= 0 and text.find("  takes 1") >= 0
		and text.find("  dedup_had 1") >= 0 and text.find("  take_none 1") >= 0
		and text.find("  checks 2") >= 0 and text.find("  ok 1") >= 0
		and text.find("  drift 1") >= 0 and text.find("  uncertain_lanes 3") >= 0
		and text.find("  hsw_swings 0") >= 0,
		"hand.* and cert.* formatted cleanly: %s" % text)
	_check(names.has("hand.hsw_swings") and names.has("hand.hsw_held")
		and names.has("hand.hsw_blocked") and names.has("hand.hsw_landed")
		and names.has("hand.hsw_gone") and names.has("hand.hsw_swaps")
		and names.has("hand.hsw_ie_dropped"),
		"hand.hsw_* counters pushed: %s" % [names.keys()])
	for hk: String in ["hand.hsw_swings", "hand.hsw_held", "hand.hsw_blocked", "hand.hsw_landed",
			"hand.hsw_gone", "hand.hsw_swaps", "hand.hsw_ie_dropped"]:
		_check(not (hk in Stats.CORRECTIONS), "%s not in CORRECTIONS" % hk)
	BeltGroups.exact_on = keep_exact


func _test_cert_wb_and_bridge() -> void:
	var keep_exact := BeltGroups.exact_on
	var keep_cert := BeltGroups.cert_on
	var keep_job_cert := BeltItems.Job.verify_cert
	var keep_lane := BeltGroups.lane_on
	var keep_sum := BeltGroups.sum_on
	var keep_atomic := BeltGroups.atomic_on
	var keep_claims := BeltGroups.claims_on
	# 1. Bridge hello: v2 sends gh=1, gr=1, plus cr=1 when belt_verify_cert (without gs/vl); v1 sends cr=1, lg=1, gs=1, gr=1 without vl; live change triggers _send_hello.
	BeltGroups.exact_on = false
	BeltGroups.lane_on = false
	BeltGroups.sum_on = false
	BeltGroups.atomic_on = false
	var prev_args: PackedStringArray = Switches.args().duplicate()
	Switches.set_test_args(PackedStringArray(["--belt-engine=v2"]))
	BeltV2.read_flags(Switches.args())
	var br: Node = BridgeScript.new()
	_check(br.get("belt_verify_cert") == false, "Bridge.belt_verify_cert defaults false")
	br.set("capture", [])
	br.call("_send_hello")
	var cap0_def: Array = br.get("capture")
	_check(cap0_def.size() == 1, "capture recorded initial hello")
	var h0_def: Dictionary = JSON.parse_string(str(cap0_def[0]))
	_check(int(h0_def.get("cr", 0)) == 1 and int(h0_def.get("gh", 0)) == 1 and int(h0_def.get("gr", 0)) == 1,
		"v2 default hello advertises cr=1 alongside gh=1, gr=1: %s" % h0_def)
	Switches.set_test_args(PackedStringArray(["--belt-engine=v2", "--belt-verify-cert=off"]))
	br.set("capture", [])
	br.call("_send_hello")
	var cap0: Array = br.get("capture")
	var h0: Dictionary = JSON.parse_string(str(cap0[0]))
	_check(not h0.has("cr") and int(h0.get("gh", 0)) == 1 and int(h0.get("gr", 0)) == 1,
		"v2 hello omits cr when --belt-verify-cert=off and belt_verify_cert=false: %s" % h0)
	br.set("capture", [])
	br.set("belt_verify_cert", true)
	var cap1_v2: Array = br.get("capture")
	_check(cap1_v2.size() == 1, "live belt_verify_cert toggle triggers _send_hello")
	var h1_v2: Dictionary = JSON.parse_string(str(cap1_v2[0]))
	_check(int(h1_v2.get("cr", 0)) == 1 and int(h1_v2.get("gh", 0)) == 1 and int(h1_v2.get("gr", 0)) == 1
		and not h1_v2.has("gs") and not h1_v2.has("vl"),
		"v2 belt_verify_cert sets cr=1, gh=1, gr=1 without gs/vl: %s" % h1_v2)
	Switches.set_test_args(PackedStringArray(["--belt-engine=v1"]))
	br.set("capture", [])
	br.call("_send_hello")
	var cap1: Array = br.get("capture")
	var h1: Dictionary = JSON.parse_string(str(cap1[0]))
	_check(int(h1.get("cr", 0)) == 1 and int(h1.get("lg", 0)) == 1
		and int(h1.get("gs", 0)) == 1 and int(h1.get("gr", 0)) == 1 and not h1.has("vl"),
		"v1 belt_verify_cert sets cr/lg/gs/gr=1 without forcing vl: %s" % h1)
	br.set("capture", [])
	br.set("belt_verify_cert", false)
	var cap2: Array = br.get("capture")
	var h2: Dictionary = JSON.parse_string(str(cap2[0]))
	_check(cap2.size() == 1 and not h2.has("cr"), "live revert clears cr from hello: %s" % h2)
	br.free()
	Switches.set_test_args(prev_args)
	Switches.reset_cache()
	BeltV2.read_flags(Switches.args())

	# 2. wb.cr -> BeltVerifyStats cert.* mapping, cert.drift out of CORRECTIONS, local_ok/local_drift separation.
	Stats.clear()
	Stats.on = true
	BeltItems.push_verify_wb_stats({})
	Stats.snapshot(0)
	BeltItems.push_verify_wb_stats({"t": "wb", "cr": [2, 8, 12, 10, 1, 45, 19, 420]})
	BeltItems.push_verify_wb_stats({"t": "wb", "cr": [2, 8, 20, 14, 5, 50, 22, 420]})
	var snap: Dictionary = Stats.snapshot(1000)
	var names: Dictionary = snap["names"]
	_check(absf(float((names.get("cert.uncertain_groups", {}) as Dictionary).get("total", -1.0)) - 2.0) < 0.001
		and absf(float((names.get("cert.uncertain_lanes", {}) as Dictionary).get("total", -1.0)) - 8.0) < 0.001
		and absf(float((names.get("cert.checks", {}) as Dictionary).get("total", -1.0)) - 20.0) < 0.001
		and absf(float((names.get("cert.ok", {}) as Dictionary).get("total", -1.0)) - 14.0) < 0.001
		and absf(float((names.get("cert.drift", {}) as Dictionary).get("total", -1.0)) - 5.0) < 0.001
		and absf(float((names.get("cert.stale_max", {}) as Dictionary).get("total", -1.0)) - 50.0) < 0.001
		and absf(float((names.get("cert.lat_max", {}) as Dictionary).get("total", -1.0)) - 22.0) < 0.001
		and absf(float((names.get("cert.min_score", {}) as Dictionary).get("total", -1.0)) - 420.0) < 0.001,
		"push_verify_wb_stats maps all 8 wb.cr fields: %s" % names)
	_check(absf(float(snap.get("headline", -1.0))) < 0.001 and not ("cert.drift" in Stats.CORRECTIONS),
		"cert.drift stays out of CORRECTIONS headline: %s" % snap)

	# Local exact_on totals route to cert.local_ok/cert.local_drift while wb.cr is active!
	if ClassDB.class_exists(&"BeltSimNative"):
		var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
		sim.set("edge_mode", BeltSim.EDGE_STOP)
		sim.step_to(0)
		sim.set_lane(820, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		sim.set_lane_group(820, 820, 0)
		sim.set("verify_exact", true)
		BeltGroups.exact_on = true
		sim.put_item(820, 100, 1, 1, 0)
		sim.load_lane(820, 1, PackedInt64Array([100, 1, 0, 1]))
		sim.step_to(1)
		var grp := BeltGroups.new()
		grp.after_step(sim)
		BeltItems.push_verify_sim_stats(sim, grp)
		var snap2: Dictionary = Stats.snapshot(2000)
		var names2: Dictionary = snap2["names"]
		_check(absf(float((names2.get("cert.local_ok", {}) as Dictionary).get("total", -1.0)) - 1.0) < 0.001
			and absf(float((names2.get("cert.ok", {}) as Dictionary).get("total", -1.0)) - 14.0) < 0.001
			and absf(float((names2.get("cert.checks", {}) as Dictionary).get("total", -1.0)) - 20.0) < 0.001,
			"local exact_on routes to cert.local_ok/drift when wb.cr active without clobbering cert.ok: %s" % names2)

		# 3. C++ _apply_claim tightening under verify_exact: tol=1 and ih==q.e check.
		var cs: RefCounted = ClassDB.instantiate("BeltSimNative")
		cs.set("edge_mode", BeltSim.EDGE_STOP)
		cs.set("verify_summary", true)
		cs.step_to(0)
		cs.set_lane(850, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		cs.set_lane_group(850, 850, 0)
		cs.load_lane(850, 0, PackedInt64Array([101, 1, 0, 1]))
		cs.step_to(10)
		var gsum: PackedInt64Array = cs.call("group_summary", PackedInt64Array([850]), false)
		var cnt: int = int(gsum[0])
		var ih: int = int(gsum[1])
		var fp: int = int(gsum[2])
		var hval: int = int(gsum[3])
		var gkeys := PackedInt64Array([850])
		cs.call("verify_stats", true)
		# Non-exact mode: fpos within step=8 (fp+4) and wrong id_hash agrees.
		cs.set("verify_exact", false)
		cs.call("add_claim", 11, 850, cnt, fp + 4, hval, gkeys, ih + 123)
		cs.step_to(11)
		var st_loose: Dictionary = cs.call("verify_stats", true)
		_check(int(st_loose.get("agree_full", 0)) == 1,
			"_apply_claim non-exact allows step tolerance and ignores id_hash: %s" % st_loose)
		# Exact mode: step=8 slack (diff=4 > tol=1) fails by_pos; wrong id_hash fails by_hash; tol=1 + exact ih agrees!
		cs.set("verify_exact", true)
		cs.call("add_claim", 12, 850, cnt, fp + 4, hval, gkeys, ih)
		cs.step_to(12)
		var st_pos: Dictionary = cs.call("verify_stats", true)
		_check(int(st_pos.get("mismatch", 0)) == 1 and int(st_pos.get("by_pos", 0)) == 1,
			"_apply_claim verify_exact rejects diff=4 (> tol=1) as by_pos: %s" % st_pos)
		cs.call("add_claim", 13, 850, cnt, fp + 1, hval, gkeys, ih + 123)
		cs.step_to(13)
		var st_ih: Dictionary = cs.call("verify_stats", true)
		_check(int(st_ih.get("mismatch", 0)) == 1 and int(st_ih.get("by_hash", 0)) == 1,
			"_apply_claim verify_exact rejects wrong id_hash as by_hash: %s" % st_ih)
		cs.call("add_claim", 14, 850, cnt, fp + 1, hval, gkeys, ih)
		cs.step_to(14)
		var st_ok: Dictionary = cs.call("verify_stats", true)
		_check(int(st_ok.get("agree_full", 0)) == 1,
			"_apply_claim verify_exact agrees within tol=1 with matching id_hash: %s" % st_ok)

		# 4. Regression (Finding 1): cert_on=true with atomic_on=false queues gre for _vmis in after_step.
		BeltGroups.cert_on = true
		BeltGroups.atomic_on = false
		BeltGroups.exact_on = false
		BeltGroups.claims_on = true
		var cg := BeltGroups.new()
		cg.gre_unavailable = false
		cg.take({"lg": [850, 0, 1, 850]}, 15)
		cg.take_gs({"gs": [850, 15, cnt, ih + 999, fp, hval]}, cs)
		cs.step_to(15)
		var ask_cert: PackedInt64Array = cg.after_step(cs)
		_check(850 in ask_cert and cg.reads.has(850),
			"cert_on=true atomic_on=false requests gre for gs mismatch: %s" % [ask_cert])

	BeltItems.push_verify_wb_stats({})
	BeltGroups.exact_on = keep_exact
	BeltGroups.cert_on = keep_cert
	BeltItems.Job.verify_cert = keep_job_cert
	BeltGroups.lane_on = keep_lane
	BeltGroups.sum_on = keep_sum
	BeltGroups.atomic_on = keep_atomic
	BeltGroups.claims_on = keep_claims
