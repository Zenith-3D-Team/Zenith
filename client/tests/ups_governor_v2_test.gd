extends SceneTree
## Tests UpsGovernor v2 behaviors (`--governor-v2=on`, default) and legacy parity (`governor_v2 = false`):
##   1. Outer belt LOD pullback (`near` 96, 64, 48 ahead of view/fps/far, `far` stays last).
##   2. Single client frame hitch tolerance in `_measure()` (stalled gap <= 0.6s tolerated; > 0.6s or 2 consecutive >= 0.25s stalls return 0).
##   3. Faster & deeper response below `FAR_BELOW` (`BUDGET_FLOOR_V2 = 30`, `PAUSE_DOWN_FAR_V2 = 1.5s`).
##   4. `NO_GAIN` (25s wait) unwinds distance/view/fps/map while keeping `rate` and budget holds active while UPS < LOW.
##   5. Smooth post-`loading` budget when `ups > 0.0 and ups < BUDGET_TIGHT`.
##   6. The bridge governor: the `ups` report, the stand-down while `wb` holds `gv`, the give-back, `status()`.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/ups_governor_v2_test.gd

const Settings := preload("res://scripts/menu/settings.gd")
const TestEnv := preload("res://tests/test_env.gd")

# Loaded at run time after SceneTree adds autoloads (Bridge).
var UpsGovernor: Script
var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _new_gov(v2: bool) -> Node:
	var g: Node = UpsGovernor.new()
	root.add_child(g)
	g.set_process(false)
	g.governor_v2 = v2
	return g


func _govern(g: Node, tick: Array, secs: float, ups: Variant) -> void:
	var steps_n := int(roundf(secs / 0.1))
	for i in steps_n:
		var u: float = ups.call(g.level) if ups is Callable else float(ups)
		tick[0] += u * 0.1
		g.feed(int(tick[0]), 0.1)


func _test_near_ladder() -> void:
	var g := _new_gov(true)
	check(g.governor_v2, "v2: governor_v2 defaults to true")
	check(UpsGovernor.LABELS.get("near", "") == "moving belt distance %s", "v2: LABELS has near")
	check(g._player("near") == g._player("far"), "v2: _player('near') matches _player('far')")
	check(g.steps != UpsGovernor.STEPS and g.steps.size() == UpsGovernor.STEPS_V2.size(), "v2: uses STEPS_V2")

	var near_indices: Array = []
	var view_min := 999
	var fps_min := 999
	var far_min := 999
	for i in g.steps.size():
		var knob: String = str(g.steps[i][0])
		if knob == "near":
			near_indices.append(i)
		elif knob == "view":
			view_min = mini(view_min, i)
		elif knob == "fps":
			fps_min = mini(fps_min, i)
		elif knob == "far":
			far_min = mini(far_min, i)
	check(near_indices.size() == 3 and int(near_indices[-1]) < view_min and int(near_indices[-1]) < fps_min and int(near_indices[-1]) < far_min,
		"v2: all near steps (%s) come ahead of view (%d), fps (%d), far (%d)" % [str(near_indices), view_min, fps_min, far_min])

	# Step down until `near` hits 48, `view`/`fps` hit floors, and `far` is still untouched.
	var tick := [1000.0]
	_govern(g, tick, 20.0, 60.0)
	var before_far := 0
	for st: Array in g.steps:
		if str(st[0]) != "far" and str(st[0]) != "updates":
			before_far += 1
	for i in before_far:
		g._step(1)
	check(g.limit("near", 160.0) == 48.0 and g.limit("far", 160.0) == 160.0 and g.limit("view", 10.0) == 5.0 and g.limit("fps", 0.0) == 45.0,
		"v2: near pulls down to 48 before far moves (%s / %s)" % [g.limit("near", 160.0), g.limit("far", 160.0)])
	check(g.status().contains("moving belt distance 48"), "v2: status reports moving belt distance 48: %s" % g.status())
	g._step(1)
	check(g.limit("far", 160.0) == 96.0, "v2: far steps down only after near/view/fps")

	# Legacy toggle restores exact STEPS order.
	g.belts_last = false
	check(g.steps == UpsGovernor.STEPS_V2, "v2: belts_last=false keeps STEPS_V2 order")
	g.governor_v2 = false
	check(g.steps == UpsGovernor.STEPS, "v1: governor_v2=false + belts_last=false matches STEPS")
	g.free()


func _test_hitch_tolerance() -> void:
	var g := _new_gov(true)
	var tick := [1000.0]
	_govern(g, tick, 20.0, 60.0)
	_govern(g, tick, 1.5, 50.0)
	var low_before: float = g._low_for
	# Single 0.45s client frame hitch where server tick did not advance yet.
	g.feed(int(tick[0]), 0.45)
	check(g.ups > 0.0 and g._low_for > low_before, "v2: single 0.45s no-tick hitch does not zero ups or _low_for (ups=%.1f)" % g.ups)
	# Next tick advances normally.
	tick[0] += 5.0 * 0.3
	g.feed(int(tick[0]), 0.3)
	check(g.ups > 0.0, "v2: ups remains valid after single hitch recovers (ups=%.1f)" % g.ups)

	# Single > 0.6s stall (0.7s) zeroes ups and _low_for.
	g.feed(int(tick[0]), 0.7)
	check(g.ups == 0.0 and g._low_for == 0.0, "v2: stalled gap > 0.6s zeroes ups and _low_for")

	# Recover window, then anchor a sample before testing two consecutive >= 0.25s stalled intervals.
	_govern(g, tick, 10.0, 50.0)
	tick[0] += 50.0 * 0.3
	g.feed(int(tick[0]), 0.3)
	check(g.ups > 0.0, "v2: recovered window before consecutive stall check")
	g.feed(int(tick[0]), 0.3)
	check(g.ups > 0.0, "v2: first 0.3s stall interval tolerated alone")
	g.feed(int(tick[0]), 0.3)
	check(g.ups == 0.0 and g._low_for == 0.0, "v2: two consecutive >= 0.25s stalls zero ups and _low_for")
	g.free()

	# Legacy mode zeroes on a single > 0.2s no-tick gap.
	var g_v1 := _new_gov(false)
	var tick_v1 := [1000.0]
	_govern(g_v1, tick_v1, 20.0, 60.0)
	_govern(g_v1, tick_v1, 1.5, 50.0)
	tick_v1[0] += 50.0 * 0.3
	g_v1.feed(int(tick_v1[0]), 0.3)
	g_v1.feed(int(tick_v1[0]), 0.3)
	check(g_v1.ups == 0.0 and g_v1._low_for == 0.0, "v1: single 0.3s no-tick gap zeroes ups and _low_for")
	g_v1.free()


func _test_severe_ups_loss() -> void:
	var g := _new_gov(true)
	var tick := [1000.0]
	_govern(g, tick, 20.0, 60.0)
	# At 50 UPS (>= FAR_BELOW): budget stops at BUDGET_FLOOR (60).
	_govern(g, tick, 25.0, 50.0)
	check(g.budget == UpsGovernor.BUDGET_FLOOR, "v2: at 50 UPS budget stops at 60 (%d)" % g.budget)
	# Below FAR_BELOW (40 UPS): budget drops to BUDGET_FLOOR_V2 (30) and step cadence is 1.5s.
	_govern(g, tick, 15.0, 40.0)
	check(g.budget == UpsGovernor.BUDGET_FLOOR_V2, "v2: at 40 UPS budget drops to BUDGET_FLOOR_V2=30 (%d)" % g.budget)
	g.free()

	# Step cadence comparison: 1.5s in v2 vs 3.0s in v1 at 40 UPS.
	var gv2 := _new_gov(true)
	var tv2 := [1000.0]
	_govern(gv2, tv2, 20.0, 60.0)
	_govern(gv2, tv2, 4.5, 40.0)  # step 1 at ~2.5s, step 2 at ~4.0s (1.5s later)
	var lvl_v2: int = gv2.level
	gv2.free()

	var gv1 := _new_gov(false)
	var tv1 := [1000.0]
	_govern(gv1, tv1, 20.0, 60.0)
	_govern(gv1, tv1, 4.5, 40.0)  # step 1 at ~2.5s, step 2 waits 3.0s (~5.5s)
	var lvl_v1: int = gv1.level
	check(lvl_v2 == 2 and lvl_v1 == 1 and gv1.budget >= UpsGovernor.BUDGET_FLOOR,
		"v2 steps faster under FAR_BELOW (v2 level=%d vs v1 level=%d)" % [lvl_v2, lvl_v1])
	_govern(gv1, tv1, 25.0, 40.0)
	check(gv1.budget == UpsGovernor.BUDGET_FLOOR, "v1: at 40 UPS budget stays at BUDGET_FLOOR=60 (%d)" % gv1.budget)
	gv1.free()


func _test_no_gain_keeps_rate_and_budget() -> void:
	var g := _new_gov(true)
	var tick := [1000.0]
	_govern(g, tick, 20.0, 60.0)
	# Reach the bottom of the ladder at 48.0 UPS (>= FAR_BELOW, so 5s per step: 17 steps ~= 83s).
	_govern(g, tick, 88.0, 48.0)
	check(g.level == g.steps.size(), "v2 NO_GAIN setup: reached bottom of ladder (%d/%d)" % [g.level, g.steps.size()])
	# At 17s (< NO_GAIN_WAIT_V2=25s), NO_GAIN must not have fired yet.
	_govern(g, tick, 17.0, 48.0)
	check(g.level == g.steps.size() and g._no_gain_until < 0.0, "v2: NO_GAIN waits 25s (not 15s), still at %d" % g.level)
	# Cross 25s -> triggers NO_GAIN, then unwinds all non-rate steps while keeping rate=3 and budget<=60.
	_govern(g, tick, 90.0, 48.0)
	check(g._no_gain_until > 0.0 and g.level > 0 and g.limit("rate", 0.0) == 3.0 and g.budget <= UpsGovernor.BUDGET_FLOOR,
		"v2: NO_GAIN keeps rate=3 and budget=%d active (level=%d)" % [g.budget, g.level])
	check(g.limit("entity", 192.0) == 192.0 and g.limit("near", 160.0) == 160.0 and g.limit("far", 160.0) == 160.0
		and g.limit("view", 10.0) == 10.0 and g.limit("fps", 0.0) == 0.0 and g.limit("map", 1.0) == 1.0,
		"v2: NO_GAIN unwound entity, near, far, view, fps, map back to player settings")
	# When UPS later recovers to 60, rate steps back to 0 and budget grows back to 300.
	_govern(g, tick, 150.0, 60.0)
	check(g.level == 0 and g.limit("rate", 0.0) == 0.0 and g.budget == UpsGovernor.BUDGET_DEFAULT,
		"v2: after NO_GAIN, recovery to 60 UPS restores rate=0 (level=%d) and budget=%d" % [g.level, g.budget])
	g.free()

	# Legacy NO_GAIN unwinds everything including rate to level 0 after 15s.
	var g_v1 := _new_gov(false)
	var tick_v1 := [1000.0]
	_govern(g_v1, tick_v1, 20.0, 60.0)
	for i in 10:
		_govern(g_v1, tick_v1, 10.0, 45.0)
	_govern(g_v1, tick_v1, 90.0, 45.0)
	check(g_v1.level == 0 and g_v1.limit("rate", 0.0) == 0.0, "v1: NO_GAIN unwinds everything to level 0 (%d)" % g_v1.level)
	g_v1.free()


func _test_smooth_post_load_budget() -> void:
	var g := _new_gov(true)
	var loading_now := [false]
	g.loading_probe = func() -> bool: return loading_now[0]
	var tick := [1000.0]
	_govern(g, tick, 20.0, 60.0)
	loading_now[0] = true
	_govern(g, tick, 25.0, 45.0)
	check(g.budget == UpsGovernor.BUDGET_LOAD_FLOOR, "v2: during load budget stays at BUDGET_LOAD_FLOOR (150)")
	loading_now[0] = false
	_govern(g, tick, 1.0, 45.0)
	check(g.budget == UpsGovernor.BUDGET_LOAD_FLOOR and g.budget < UpsGovernor.BUDGET_DEFAULT,
		"v2: when load clears at 45 UPS (< BUDGET_TIGHT), budget does NOT snap to 300 (%d)" % g.budget)
	_govern(g, tick, 40.0, 60.0)
	check(g.budget == UpsGovernor.BUDGET_DEFAULT, "v2: budget grows naturally back to 300 when UPS recovers (%d)" % g.budget)
	g.free()

	# Legacy snaps immediately to 300 even at 45 UPS.
	var g_v1 := _new_gov(false)
	var l1_now := [false]
	g_v1.loading_probe = func() -> bool: return l1_now[0]
	var tick_v1 := [1000.0]
	_govern(g_v1, tick_v1, 20.0, 60.0)
	l1_now[0] = true
	_govern(g_v1, tick_v1, 25.0, 45.0)
	l1_now[0] = false
	_govern(g_v1, tick_v1, 1.0, 45.0)
	check(g_v1.budget >= UpsGovernor.BUDGET_DEFAULT, "v1: when load clears at 45 UPS, budget snaps to >= 300 (%d)" % g_v1.budget)
	g_v1.free()


# --- bridge governor (`ups` report, `gv` stand-down) ---

var B: Node  # the Bridge autoload


func _set_gv(p: int, p_max: int, lvl := 0, ent := 0, item := 0, upd := 0, age_ms := 0) -> void:
	B.work_budget = {"gv": [p, p_max, lvl, ent, item, upd], "q": {}}
	B.work_budget_msec = Time.get_ticks_msec() - age_ms


func _clear_gv() -> void:
	B.work_budget = {}
	B.work_budget_msec = 0


## Like _govern, keeping the `wb` fresh (the loop runs in no real time at all).
func _govern_gv(g: Node, tick: Array, secs: float, ups: float, gv: Array) -> void:
	for i in int(roundf(secs / 0.1)):
		_set_gv(int(gv[0]), int(gv[1]), int(gv[2]), int(gv[3]), int(gv[4]), int(gv[5]))
		tick[0] += ups * 0.1
		g.feed(int(tick[0]), 0.1)


func _reports() -> Array:
	var out: Array = []
	for line in B.capture:
		var m = JSON.parse_string(str(line))
		if m is Dictionary and str(m.get("t", "")) == "ups":
			out.append(m)
	return out


func _test_bridge_report() -> void:
	var was_ready: bool = B.world_ready
	B.world_ready = true
	B.capture = []
	var g := _new_gov(true)
	g.bridge_governor = true
	var tick := [1000.0]
	_govern(g, tick, 25.0, 60.0)
	var reps := _reports()
	check(reps.size() == 25, "report: once a second (25 in 25 s, got %d)" % reps.size())
	var first: Dictionary = reps[0]
	var last: Dictionary = reps[-1]
	check(first.keys().size() == 5 and first.has("u") and first.has("ul") and first.has("ld") and first.has("h"), "report: fields t, u, ul, ld, h (%s)" % str(first))
	check(int(first["ld"]) == 1 and int(first["u"]) == 0, "report: ld 1 and u 0 before the first reading / START_DELAY (%s)" % str(first))
	check(absi(int(last["u"]) - 600) <= 10 and absi(int(last["ul"]) - 600) <= 10 and int(last["ld"]) == 0 and int(last["h"]) == 1,
		"report: u/ul about 600, ld 0, h 1 once judged (%s)" % str(last))
	# ld in each state
	B.capture = []
	g.loading_probe = func() -> bool: return true
	_govern(g, tick, 1.0, 60.0)
	check(int(_reports()[-1]["ld"]) == 1, "report: ld 1 while loading")
	g.loading_probe = Callable()
	_govern(g, tick, 1.0, 60.0)
	check(int(_reports()[-1]["ld"]) == 1, "report: ld 1 within AFTER_LOAD of a load")
	_govern(g, tick, 10.0, 60.0)
	check(int(_reports()[-1]["ld"]) == 0, "report: ld 0 again after AFTER_LOAD")
	UpsGovernor.lifted = true
	_govern(g, tick, 1.0, 60.0)
	check(int(_reports()[-1]["ld"]) == 1, "report: ld 1 in full detail's lift")
	UpsGovernor.lifted = false
	_govern(g, tick, 12.0, 60.0)
	check(int(_reports()[-1]["ld"]) == 0, "report: ld 0 after the lift and START_DELAY")
	g.enabled = false
	_govern(g, tick, 1.0, 60.0)
	check(int(_reports()[-1]["h"]) == 0, "report: h 0 with Hold 60 UPS off")
	g.enabled = true
	# not while the world is not ready, nor with the switch off
	B.capture = []
	B.world_ready = false
	_govern(g, tick, 3.0, 60.0)
	check(_reports().is_empty(), "report: none while the world is not ready")
	B.world_ready = true
	g.bridge_governor = false
	_govern(g, tick, 3.0, 60.0)
	check(_reports().is_empty(), "report: none with --bridge-governor=off")
	g.free()
	B.capture = null
	B.world_ready = was_ready


func _test_bridge_stand_down() -> void:
	var was_ready: bool = B.world_ready
	B.world_ready = false
	var g := _new_gov(true)
	g.bridge_governor = true
	var tick := [1000.0]
	_govern(g, tick, 20.0, 60.0)
	# governed, bridge not at its last step: no step at all however low the UPS
	_govern_gv(g, tick, 40.0, 30.0, [3, 9, 3, 0, 0, 0])
	check(g.bridge_governs() and g.level == 0 and g._caps.is_empty(), "stand-down: p < p_max takes no step at 30 UPS (level %d, %s)" % [g.level, str(g._caps)])
	check(g.limit("rate", 0.0) == 0.0 and g.limit("entity", 192.0) == 192.0 and g.limit("map", 1.0) == 1.0 and g.limit("view", 10.0) == 10.0,
		"stand-down: knobs stay at the player's settings")
	check(g.budget < UpsGovernor.BUDGET_DEFAULT, "stand-down: the budget is still kept (%d)" % g.budget)
	# the last step: only map / view / fps
	_govern_gv(g, tick, 15.0, 30.0, [9, 9, 3, 64, 32, 0])
	var allowed := ["map", "view", "fps"]
	var bad := false
	for k in g._caps:
		if not allowed.has(str(k)):
			bad = true
	check(g.level > 0 and not bad, "stand-down: p >= p_max steps only map/view/fps (%s)" % str(g._caps))
	g.free()

	# with the switch off the governor steps as today even with a fresh gv
	var g2 := _new_gov(true)
	g2.bridge_governor = false
	var t2 := [1000.0]
	_govern(g2, t2, 20.0, 60.0)
	_govern_gv(g2, t2, 15.0, 30.0, [3, 9, 3, 0, 0, 0])
	check(not g2.bridge_governs() and g2.limit("rate", 0.0) > 0.0, "switch off: gv ignored, rate step taken")
	g2.free()

	# a stale wb, and a wb with no gv: as today
	var g3 := _new_gov(true)
	var t3 := [1000.0]
	_govern(g3, t3, 20.0, 60.0)
	for i in 150:
		_set_gv(3, 9, 3, 0, 0, 0, 4000)
		t3[0] += 3.0
		g3.feed(int(t3[0]), 0.1)
	check(not g3.bridge_governs() and g3.limit("rate", 0.0) > 0.0, "stale wb (4 s): rate step taken as today")
	g3.free()
	var g4 := _new_gov(true)
	var t4 := [1000.0]
	_govern(g4, t4, 20.0, 60.0)
	for i in 150:
		B.work_budget = {"q": {}}
		B.work_budget_msec = Time.get_ticks_msec()
		t4[0] += 3.0
		g4.feed(int(t4[0]), 0.1)
	check(not g4.bridge_governs() and g4.limit("rate", 0.0) > 0.0, "wb without gv: rate step taken as today")
	g4.free()
	_clear_gv()
	B.world_ready = was_ready


func _test_bridge_give_back() -> void:
	var g := _new_gov(true)
	g.bridge_governor = true
	var tick := [1000.0]
	_govern(g, tick, 20.0, 60.0)
	_govern(g, tick, 20.0, 40.0)  # no gv: the ladder as today
	var held_b := 0
	for i in g.steps.size():
		if g._active[i] and UpsGovernor.BRIDGE_KNOBS.has(g.steps[i][0]):
			held_b += 1
	check(held_b >= 4, "give-back setup: %d bridge-side steps held" % held_b)
	var log: Array = []
	var on_change := func() -> void: log.append([g._clock, g._active.duplicate()])
	g.changed.connect(on_change)
	var before_active: Array = g._active.duplicate()
	_govern_gv(g, tick, 60.0, 40.0, [3, 9, 3, 0, 0, 0])
	check(log.size() >= 2 and log.size() <= held_b, "give-back: one change at a time, not all at once (%d changes, %d held)" % [log.size(), held_b])
	var prev: Array = before_active
	var prev_t := -1e9
	var ok_one := true
	var ok_gap := true
	var ok_newest := true
	for entry in log:
		var cur: Array = entry[1]
		var off: Array = []
		for i in cur.size():
			if prev[i] and not cur[i]:
				off.append(i)
			if cur[i] and not prev[i]:
				ok_one = false
		if off.is_empty():
			ok_one = false
		else:
			for i in range(int(off[0]) + 1, cur.size()):
				if prev[i] and UpsGovernor.BRIDGE_KNOBS.has(g.steps[i][0]):
					ok_newest = false
			if not UpsGovernor.BRIDGE_KNOBS.has(g.steps[int(off[0])][0]):
				ok_one = false
		if float(entry[0]) - prev_t < UpsGovernor.PAUSE_DOWN - 0.01:
			ok_gap = false
		prev = cur
		prev_t = float(entry[0])
	check(ok_one, "give-back: each change gives back bridge-side step(s) only and takes none")
	check(ok_newest, "give-back: newest first")
	check(ok_gap, "give-back: PAUSE_DOWN apart")
	check(g.limit("rate", 0.0) == 0.0 and g.limit("entity", 192.0) == 192.0 and g.limit("far", 160.0) == 160.0 and g.limit("near", 160.0) == 160.0,
		"give-back: all bridge-side knobs back at the player's settings")
	check(g.limit("map", 1.0) > 1.0 or g.limit("view", 10.0) < 10.0 or g.limit("fps", 0.0) > 0.0, "give-back: the client's own steps stay")
	g.changed.disconnect(on_change)
	g.free()
	_clear_gv()


func _test_bridge_budget_and_status() -> void:
	# the budget rules unchanged: a governed and an ungoverned governor on the same ticks keep the same budget
	var ga := _new_gov(true)
	var gb := _new_gov(true)
	var ta := [1000.0]
	var tb := [1000.0]
	_govern(ga, ta, 20.0, 60.0)
	_govern(gb, tb, 20.0, 60.0)
	for i in 400:
		var u := 40.0 if i % 50 < 40 else 60.0
		ta[0] += u * 0.1
		tb[0] += u * 0.1
		_set_gv(3, 9, 3, 0, 0, 0)
		ga.feed(int(ta[0]), 0.1)
		_clear_gv()
		gb.feed(int(tb[0]), 0.1)
	check(ga.budget == gb.budget and ga.fast_cuts == gb.fast_cuts and ga.budget < UpsGovernor.BUDGET_DEFAULT,
		"budget: same with and without gv (%d vs %d, fast cuts %d vs %d)" % [ga.budget, gb.budget, ga.fast_cuts, gb.fast_cuts])
	ga.free()
	gb.free()

	var g := _new_gov(true)
	g.bridge_governor = true
	_set_gv(3, 9, 3, 128, 64, 0)
	check(g.status() == "server holds 60 UPS: step 3 of 9 (updates level 3, entity distance 128, belt item distance 64)", "status: %s" % g.status())
	_set_gv(5, 9, 0, 0, 0, 3000)
	check(g.status() == "server holds 60 UPS: step 5 of 9 (moving belt items 3000)", "status: zero caps left out: %s" % g.status())
	_set_gv(0, 9)
	check(g.status() == "server holds 60 UPS: step 0 of 9", "status: step 0: %s" % g.status())
	check(g.gv_values() == [0, 9, 0, 0, 0, 0], "gv_values: ints")
	g._active[g.steps.size() - 1] = true
	g._rebuild_caps()
	check(g.status().begins_with("server holds 60 UPS") and g.status().contains("\nholding back for UPS:"), "status: the client's own held knobs follow: %s" % g.status())
	_set_gv(3, 9, 3, 0, 0, 0, 4000)
	check(not g.status().contains("server holds"), "status: stale wb says nothing of the server")
	g.free()
	_clear_gv()


func _test_call_pace() -> void:
	var g_on := _new_gov(true)
	g_on.call_pace = true
	var g_off := _new_gov(true)
	g_off.call_pace = false
	check(UpsGovernor.new().call_pace == true, "call_pace defaults to true")
	var t_on := [1000.0]
	var t_off := [1000.0]
	_govern(g_on, t_on, 20.0, 60.0)
	_govern(g_off, t_off, 20.0, 60.0)
	# 57.5 UPS is under LOW_PACE (58.0) but above legacy LOW (57.0).
	_govern(g_on, t_on, 8.0, 57.5)
	_govern(g_off, t_off, 8.0, 57.5)
	check(g_on.level >= 1 and g_off.level == 0,
		"call_pace LOW_PACE=58.0 steps at 57.5 UPS (on=%d, off=%d)" % [g_on.level, g_off.level])
	# Fast budget cut at 54.0 UPS (< BUDGET_FAST_UPS_PACE=55.0, >= legacy 50.0).
	var gf_on := _new_gov(true)
	gf_on.call_pace = true
	var gf_off := _new_gov(true)
	gf_off.call_pace = false
	var tf_on := [1000.0]
	var tf_off := [1000.0]
	_govern(gf_on, tf_on, 20.0, 60.0)
	_govern(gf_off, tf_off, 20.0, 60.0)
	for i in 4:
		tf_on[0] += 5.4
		tf_off[0] += 5.4
		gf_on.feed(int(tf_on[0]), 0.1)
		gf_off.feed(int(tf_off[0]), 0.1)
	check(gf_on.fast_cuts >= 1 and gf_off.fast_cuts == 0,
		"call_pace _fast_cut triggers at 54.0 UPS (on=%d, off=%d)" % [gf_on.fast_cuts, gf_off.fast_cuts])
	# Initial _big_load completes at BIG_LOAD_MAX_RADIUS (96.0) and mid-run dips do not re-freeze Hold 60 UPS.
	var stub := GDScript.new()
	stub.source_code = "extends Node\nvar near := 320\nvar bridge_loading := true\nvar covered := Vector3(0.0, 0.0, -1.0)\n"
	stub.reload()
	var dummy_lanes := Node.new()
	dummy_lanes.set_script(stub)
	var gl_on := _new_gov(true)
	gl_on.call_pace = true
	gl_on.lanes = dummy_lanes
	dummy_lanes.set("covered", Vector3(0.0, 0.0, 32.0))
	check(gl_on._big_load() == true, "call_pace _big_load active before initial 96-tile square loads")
	dummy_lanes.set("covered", Vector3(0.0, 0.0, 100.0))
	check(gl_on._big_load() == false, "call_pace _big_load clears at 100 >= 96 tiles even when near=320")
	dummy_lanes.set("covered", Vector3(0.0, 0.0, 64.0))
	check(gl_on._big_load() == false, "call_pace _big_load ignores mid-run walking dip to 64 tiles")
	dummy_lanes.set("covered", Vector3(0.0, 0.0, -1.0))
	dummy_lanes.set("covered", Vector3(0.0, 0.0, 32.0))
	var gl_resync := _new_gov(true)
	gl_resync.call_pace = true
	gl_resync.lanes = dummy_lanes
	dummy_lanes.set("covered", Vector3(0.0, 0.0, -1.0))
	gl_resync._load_done_once = true
	check(gl_resync._big_load() == true and not gl_resync._load_done_once, "call_pace _big_load re-arms on covered.z <= 0")
	dummy_lanes.set("covered", Vector3(0.0, 0.0, 32.0))
	check(gl_resync._big_load() == true, "call_pace _big_load active again after surface switch")
	var gl_off := _new_gov(true)
	gl_off.call_pace = false
	gl_off.lanes = dummy_lanes
	dummy_lanes.set("covered", Vector3(0.0, 0.0, 100.0))
	check(gl_off._big_load() == true, "legacy _big_load stays active at 100 < 320 * 0.75")
	# call_pace pins low and steps to rate 1 when budget drops to BUDGET_FLOOR and ups < BUDGET_TIGHT_PACE (58.5).
	var gp_on := _new_gov(true)
	gp_on.call_pace = true
	var gp_off := _new_gov(true)
	gp_off.call_pace = false
	var tp_on := [1000.0]
	var tp_off := [1000.0]
	_govern(gp_on, tp_on, 20.0, 60.0)
	_govern(gp_off, tp_off, 20.0, 60.0)
	_govern(gp_on, tp_on, 12.0, 58.5)
	_govern(gp_off, tp_off, 12.0, 58.5)
	check(gp_on.level == 1 and gp_off.level == 0,
		"call_pace steps to rate 1 at budget=FLOOR and ups=58.5 (on=%d, off=%d)" % [gp_on.level, gp_off.level])
	# call_pace caps non-photo queued budget growth at BUDGET_MAX_PACE (600) vs legacy BUDGET_MAX (1800).
	var gm_on := _new_gov(true)
	gm_on.call_pace = true
	gm_on.queued = 500
	var gm_off := _new_gov(true)
	gm_off.call_pace = false
	gm_off.queued = 500
	var tm_on := [1000.0]
	var tm_off := [1000.0]
	_govern(gm_on, tm_on, 60.0, 60.0)
	_govern(gm_off, tm_off, 60.0, 60.0)
	check(gm_on.budget == UpsGovernor.BUDGET_MAX_PACE and gm_off.budget == UpsGovernor.BUDGET_MAX,
		"call_pace caps queued budget at BUDGET_MAX_PACE=600 (on=%d, off=%d)" % [gm_on.budget, gm_off.budget])
	# _fast_cut snaps budget from 600 down to <= BUDGET_DEFAULT (300) on first slow cut under call_pace (vs 420 off).
	var gs_on := _new_gov(true)
	gs_on.call_pace = true
	var gs_off := _new_gov(true)
	gs_off.call_pace = false
	var ts_on := [1000.0]
	var ts_off := [1000.0]
	_govern(gs_on, ts_on, 20.0, 60.0)
	_govern(gs_off, ts_off, 20.0, 60.0)
	gs_on.budget = 600
	gs_off.budget = 600
	gs_on._budget_for = 0.0
	gs_off._budget_for = 0.0
	gs_on._fast_since = 1.0
	gs_off._fast_since = 1.0
	ts_on[0] += 40.0 * 0.3
	ts_off[0] += 40.0 * 0.3
	gs_on.feed(int(ts_on[0]), 0.3)
	gs_off.feed(int(ts_off[0]), 0.3)
	check(gs_on.budget == UpsGovernor.BUDGET_DEFAULT and gs_off.budget == 420,
		"call_pace _fast_cut snaps 600->300 (on=%d, off=%d)" % [gs_on.budget, gs_off.budget])
	dummy_lanes.free()
	g_on.free()
	g_off.free()
	gf_on.free()
	gf_off.free()
	gl_on.free()
	gl_resync.free()
	gl_off.free()
	gp_on.free()
	gp_off.free()
	gm_on.free()
	gm_off.free()
	gs_on.free()
	gs_off.free()


func _initialize() -> void:
	B = root.get_node("Bridge")
	UpsGovernor = load("res://scripts/world/ups_governor.gd")
	TestEnv.isolate("ups-governor-v2-test")
	Settings.legacy = {}
	Settings.use_file("user://ups-governor-v2-test.cfg")
	Settings.set_value("graphics", "hold_ups", true)
	Settings.set_value("graphics", "entity_radius", 192)
	Settings.set_value("graphics", "belt_distance", 160)
	Settings.set_value("graphics", "view_radius", 10)
	Settings.set_value("graphics", "fps_cap", 0)

	_test_near_ladder()
	_test_hitch_tolerance()
	_test_severe_ups_loss()
	_test_no_gain_keeps_rate_and_budget()
	_test_smooth_post_load_budget()
	_test_bridge_report()
	_test_bridge_stand_down()
	_test_bridge_give_back()
	_test_bridge_budget_and_status()
	_test_call_pace()

	Settings.reset_value("graphics", "hold_ups")
	Settings.reset_value("graphics", "entity_radius")
	Settings.reset_value("graphics", "belt_distance")
	Settings.reset_value("graphics", "view_radius")
	Settings.reset_value("graphics", "fps_cap")
	TestEnv.clean()
	print("UPS GOVERNOR V2 FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
