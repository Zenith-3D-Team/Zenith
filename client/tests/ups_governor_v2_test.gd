extends SceneTree
## Tests UpsGovernor v2 behaviors (`--governor-v2=on`, default) and legacy parity (`governor_v2 = false`):
##   1. Outer belt LOD pullback (`near` 96, 64, 48 ahead of view/fps/far, `far` stays last).
##   2. Single client frame hitch tolerance in `_measure()` (stalled gap <= 0.6s tolerated; > 0.6s or 2 consecutive >= 0.25s stalls return 0).
##   3. Faster & deeper response below `FAR_BELOW` (`BUDGET_FLOOR_V2 = 30`, `PAUSE_DOWN_FAR_V2 = 1.5s`).
##   4. `NO_GAIN` (25s wait) unwinds distance/view/fps/map while keeping `rate` and budget holds active while UPS < LOW.
##   5. Smooth post-`loading` budget when `ups > 0.0 and ups < BUDGET_TIGHT`.
##   7. The belts' distances never under what is on screen and 20 tiles more (--governor-belt-floor), however slow the game.
##   6. The bridge governor: the `ups` report, the stand-down while `wb` holds `gv`, the give-back, `status()`.
##
##   8. Quick recovery (--governor-recover=fast, the default): tonight's sequence replayed, a lasting overload, a
##      sawtooth, short dips, a load burst, a save's standstill, slowness that isn't the client's.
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
	g.recover_fast = false  # (the tests above the quick ones are --governor-recover=old)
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


## The steps go all the way down; the belts ahead of a running character are still asked for in time.
func _test_belt_floor() -> void:
	const RUN := 8.9  # tiles a second
	const NEEDED_S := 2.0  # what the bridge may take to send a belt that came into its square
	var g := _new_gov(true)
	check(g.belt_floor_on, "floor: on by default")
	check(not g.set_view_reach(29.4) and g.belt_floor == 56.0, "floor: nothing held yet, 29.4 tiles on screen and 20 more, in eights: 56 (%s)" % g.belt_floor)
	var seen: Array = []
	for i in g.steps.size() + 3:
		var was: int = g.level
		if g._next_down() < 0:
			break
		g._step(1)
		seen.append([g.level - was, g.last_line])
	var near: float = g.limit("near", 320.0)
	var far: float = g.limit("far", 320.0)
	check(near == 56.0 and far == 56.0, "floor: at the last step the belts keep 56 tiles (%s / %s)" % [near, far])
	check((minf(near, far) - 29.4) / RUN >= NEEDED_S, "floor: a belt is asked for %.1f s before a running character sees it" % ((minf(near, far) - 29.4) / RUN))
	check(g.limit("view", 10.0) == 5.0 and g.limit("fps", 0.0) == 45.0 and g.limit("entity", 320.0) == 64.0, "floor: everything else goes down as before")
	var empty := seen.filter(func(e: Array) -> bool: return str(e[1]).contains("no setting changed"))
	check(empty.is_empty(), "floor: no step that changes nothing is taken (%s)" % [empty])
	check(g.status().contains("moving belt distance 56"), "floor: status says what is held: %s" % g.status())
	check(g.limit("near", 40.0) == 40.0, "floor: a shorter distance of the player's own stays")
	# The view grows and shrinks: the floor follows, not for every tile, and never past the shipped distance.
	check(not g.set_view_reach(33.0) and g.belt_floor == 56.0, "floor: a few tiles more on screen change nothing")
	check(g.set_view_reach(100.0) and g.limit("near", 320.0) == 96.0 + 24.0, "floor: zoomed out it follows (%s)" % g.limit("near", 320.0))
	check(not g.set_view_reach(92.0), "floor: a little less on screen: not taken back yet")
	check(g.set_view_reach(1200.0) and g.limit("near", 640.0) == 320.0, "floor: zoomed far out it stops at 320 (%s)" % g.limit("near", 640.0))
	check(g.set_view_reach(0.0) and g.limit("near", 320.0) == 48.0, "floor: no view, no floor (%s)" % g.limit("near", 320.0))
	g.free()
	var old := _new_gov(true)
	old.belt_floor_on = false
	check(not old.set_view_reach(29.4) and old.belt_floor == 0.0, "floor off: none")
	for i in old.steps.size():
		old._step(1)
	check(old.limit("near", 320.0) == 48.0 and old.limit("far", 320.0) == 32.0, "floor off: down to 48 and 32, as before (%s / %s)" % [old.limit("near", 320.0), old.limit("far", 320.0)])
	old.free()
	var least := _new_gov(true)
	least.belt_floor_least = 96.0  # (--governor-belt-floor=96)
	least.set_view_reach(29.4)
	for i in least.steps.size():
		least._step(1)
	check(least.limit("near", 320.0) == 96.0 and least.limit("far", 320.0) == 96.0, "floor as a number: at least so many tiles (%s / %s)" % [least.limit("near", 320.0), least.limit("far", 320.0)])
	check(least.set_view_reach(100.0) and least.limit("near", 320.0) == 120.0, "floor as a number: more on screen, more than that (%s)" % least.limit("near", 320.0))
	least.free()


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


## The log's line for each step, in the form tools/bench/governor_log.py reads: none at a held 60 UPS.
func _test_log_lines() -> void:
	var form := RegEx.create_from_string("^\\[governor\\] [\\d.]+ s: (server )?step \\d+ -> \\d+ of \\d+ \\(.+\\): .+$")
	var was_ready: bool = B.world_ready
	B.world_ready = false
	_clear_gv()
	var g := _new_gov(true)
	g.bridge_governor = false
	var tick := [1000.0]
	_govern(g, tick, 60.0, 60.0)
	check(g.last_line == "", "log: no line while the game holds 60 UPS (%s)" % g.last_line)
	while g.level == 0 and g._clock < 80.0:
		_govern(g, tick, 0.1, 50.0)
	var line: String = g.last_line
	check(form.search(line) != null and " s: step 0 -> 1 of " in line and "updates slowed to level 0 -> 1" in line and "UPS for" in line,
		"log: a step down with its knob and why (%s)" % line)
	_govern(g, tick, 120.0, 60.0)
	line = g.last_line
	check(form.search(line) != null and "step 1 -> 0 of " in line and "level 1 -> 0" in line and "back at 60" in line, "log: a step up (%s)" % line)

	# the bridge's own steps, looked at once a second
	B.world_ready = true
	B.capture = []
	g.bridge_governor = true
	g.last_line = ""
	_govern_gv(g, tick, 3.0, 60.0, [0, 16, 0, 0, 0, 0])
	check(g.last_line == "", "log: no line while the server holds nothing back (%s)" % g.last_line)
	_govern_gv(g, tick, 3.0, 60.0, [4, 16, 3, 128, 0, 0])
	line = g.last_line
	check(form.search(line) != null and "server step 0 -> 4 of 16" in line and "entity distance no limit -> 128" in line, "log: the server's step (%s)" % line)
	g.last_line = ""
	_govern_gv(g, tick, 5.0, 60.0, [4, 16, 3, 128, 0, 0])
	check(g.last_line == "", "log: one line a change, not one a second (%s)" % g.last_line)
	_govern_gv(g, tick, 2.0, 60.0, [3, 16, 3, 0, 0, 0])
	check("server step 4 -> 3 of 16 (entity distance 128 -> no limit)" in g.last_line, "log: the server's step back (%s)" % g.last_line)
	g.free()
	_clear_gv()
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


# --- quick recovery (--governor-recover=fast) ---

## Tonight's run on the owner's PC (art-src/alt/runs/belt-steel-0140, ups.jsonl's 10 s readings, seconds since
## joining): [end, UPS] of the readings under 59.5, the rest 60. A lone one is a 3 s dip to the depth that gives
## that 10 s mean (57.2 -> 51, as the governor's log read it); neighbours are one dip at their readings.
const TONIGHT := [[415.1, 59.41], [445.2, 56.2], [455.3, 56.97], [465.3, 55.53], [626.1, 57.21], [706.7, 57.31],
	[736.8, 57.64], [1229.2, 57.22], [1440.1, 57.41], [1470.2, 59.13], [1480.4, 59.28]]
const TONIGHT_END := 1680.0


func _tonight_ups(t: float) -> float:
	for d: Array in TONIGHT:
		if t > float(d[0]) - 10.0 and t <= float(d[0]):
			if float(d[0]) > 440.0 and float(d[0]) < 470.0:
				return float(d[1])
			return 60.0 - (60.0 - float(d[1])) * 10.0 / 3.0 if t > float(d[0]) - 3.0 else 60.0
	return 60.0


func _fast_gov() -> Node:
	var g := _new_gov(true)
	g.recover_fast = true
	g.bridge_governor = false
	return g


## Runs `secs` s in 0.1 s frames, the UPS from ups(t, g). Returns {at: level -> seconds, max, last_held: the time
## the last step was held, changes, belts: seconds a belt distance was held}.
func _run(g: Node, secs: float, ups: Callable) -> Dictionary:
	var tick := 1000.0
	var out := {"at": {}, "max": 0, "last_held": 0.0, "changes": [], "belts": 0.0, "rate": 0}
	var was := 0
	for i in int(roundf(secs / 0.1)):
		var t := i * 0.1
		tick += float(ups.call(t, g)) * 0.1
		g.feed(int(tick), 0.1)
		var lv: int = g.level
		out["rate"] = maxi(int(out["rate"]), int(g.limit("rate", 0.0)))
		out["at"][lv] = float(out["at"].get(lv, 0.0)) + 0.1
		out["max"] = maxi(int(out["max"]), lv)
		if lv > 0:
			out["last_held"] = t
		if lv != was:
			out["changes"].append([snappedf(t, 0.1), lv])
			was = lv
		if g.limit("near", 320.0) < 320.0 or g.limit("far", 320.0) < 320.0:
			out["belts"] += 0.1
	return out


func _seconds_at(r: Dictionary) -> String:
	var keys: Array = r["at"].keys()
	keys.sort()
	var bits: Array = []
	for k in keys:
		bits.append("%d: %d s" % [k, roundi(float(r["at"][k]))])
	return ", ".join(bits)


func _test_fast_order() -> void:
	var g := _fast_gov()
	var names: Array = g.steps.map(func(s: Array) -> String: return str(s[0]))
	check(g.steps.size() == UpsGovernor.STEPS_V2.size(), "fast: the same steps, %d" % g.steps.size())
	var first_near := names.find("near")
	check(first_near > names.rfind("view") and first_near > names.rfind("entity") and first_near > names.find("fps"),
		"fast: the belts' distances after the other distances, the minimap and the frame limit (%s)" % str(names))
	check(g.steps[-2] == ["rate", 2] and g.steps[-1] == ["rate", 3], "fast: rate levels 2 and 3 last of all, so first back (%s)" % str(g.steps.slice(-3)))
	g.recover_fast = false
	check(g.steps == UpsGovernor.order(true, true), "fast off: the order as before")
	g.free()


func _test_fast_tonight() -> void:
	for fast in [false, true]:
		var g := _fast_gov() if fast else _new_gov(true)
		g.bridge_governor = false
		var r := _run(g, TONIGHT_END, func(t: float, _g: Node) -> float: return _tonight_ups(t))
		print("tonight, %s: seconds at each step: %s; most %d; belts held %.0f s; last held at %.0f s; at the end %d" % [
			"fast" if fast else "old", _seconds_at(r), r["max"], r["belts"], r["last_held"], g.level])
		print("  changes: ", str(r["changes"]))
		if fast:
			check(int(r["rate"]) < 2, "tonight: rate level 2 never reached (%d)" % r["rate"])
			check(int(r["max"]) <= 2 and float(r["belts"]) == 0.0, "tonight: at most 2 cheap steps, no belt step (%d, %s)" % [r["max"], str(r["changes"])])
			check(float(r["last_held"]) <= 500.0 and g.level == 0, "tonight: full again within 30 s of the last real dip (%.0f s)" % r["last_held"])
		else:
			check(int(r["max"]) >= 5 and float(r["belts"]) > 0.0 and float(r["last_held"]) > 500.0,
				"tonight, old: the replay shows the fault (most %d, belts %.0f s, last held %.0f s)" % [r["max"], r["belts"], r["last_held"]])
		g.free()


func _test_fast_short_dips() -> void:
	for dip in [[1.0, 30.0], [4.5, 50.0], [4.5, 46.0], [4.5, 30.0], [9.0, 30.0]]:
		var g := _fast_gov()
		var d: float = dip[0]
		var u: float = dip[1]
		var r := _run(g, 80.0, func(t: float, _g: Node) -> float: return u if t > 20.0 and t <= 20.0 + d else 60.0)
		var deep := u < 45.0 and d >= 5.0
		check(int(r["max"]) <= (2 if deep else 0) and float(r["belts"]) == 0.0 and g.level == 0,
			"fast: a %.0f s dip to %.1f costs little and comes back (most %d, %s)" % [d, u, r["max"], str(r["changes"])])
		g.free()
	# and a deep 30 s one is all given back within 30 s of its end
	var h := _fast_gov()
	var rh := _run(h, 100.0, func(t: float, gov: Node) -> float: return _model_ups(gov, 25.0) if t > 20.0 and t <= 50.0 else 60.0)
	print("30 s dip to 40 UPS: ", str(rh["changes"]))
	check(int(rh["max"]) <= 2 and h.level == 0 and float(rh["last_held"]) <= 80.0 and float(rh["belts"]) == 0.0,
		"fast: a 30 s deep dip takes at most 2 steps, all back within 30 s (%d, %s)" % [rh["max"], str(rh["changes"])])
	h.free()


## A dip of 30 s the mild rule used to sit out: update level 1 after about 8 s, one more cheap step about 8 s later,
## never a belt step, all back within about 10 s of the end. Steady and noisy.
func _test_fast_quick() -> void:
	for seed_n in [0, 1, 2, 3]:
		var g := _fast_gov()
		var n := _noise(seed_n, 7.0 if seed_n > 0 else 0.0)
		var r := _belt_stretch(g, 90.0, func(t: float, _gov: Node) -> float: return 51.0 + n.call(t) if t > 20.0 and t <= 50.0 else 60.0)
		var c: Array = r["changes"]
		print("quick, seed ", seed_n, ": ", str(c))
		var first := float(c[0][0]) - 20.0 if c.size() > 0 else -1.0
		check(int(r["max"]) >= 1 and int(r["max"]) <= 2 and first >= 6.0 and first <= 11.0 and float(r["stretch"]) == 0.0 and int(r["rate"]) < 2
				and g.level == 0 and float(r["last_held"]) <= 62.0,
			"quick, seed %d: one or two cheap steps, the first after about 8 s, back within about 10 s (%d, first %.1f, last held %.1f)" % [seed_n, r["max"], first, r["last_held"]])
		g.free()


## Takes step `i`'s knob for one that the game is slowed by: does a level 1 that buys nothing get given back?
func _test_fast_quick_useless() -> void:
	var g := _fast_gov()
	var r := _belt_stretch(g, 90.0, func(t: float, _gov: Node) -> float: return 51.0 if t > 20.0 and t <= 50.0 else 60.0)
	print("quick, nothing helps: ", str(r["changes"]), " held at 45 s: ", g.level)
	check(int(r["max"]) <= 1 and g.level == 0, "quick, nothing helps: never more than one step held (%d, %s)" % [r["max"], str(r["changes"])])
	g.free()


## A game whose tick takes `base` ms, less what each held step saves: the UPS follows the steps.
const SAVES := {"rate": 0.8, "map": 0.5, "entity": 1.2, "view": 0.6, "fps": 0.6, "near": 1.5, "far": 1.5}


func _model_ups(g: Node, base: float) -> float:
	var ms := base
	for i in g.steps.size():
		if g._active[i]:
			ms -= float(SAVES.get(g.steps[i][0], 0.0))
	return minf(60.0, 1000.0 / ms)


func _test_fast_overload() -> void:
	var g := _fast_gov()
	var sum := [0.0, 0]
	var r := _run(g, 900.0, func(t: float, gov: Node) -> float:
		var u := _model_ups(gov, 23.0)
		if t > 600.0:
			sum[0] += u
			sum[1] += 1
		return u)
	var late: Array = r["changes"].filter(func(c: Array) -> bool: return float(c[0]) > 600.0)
	var mean: float = sum[0] / float(sum[1])
	print("lasting overload: held ", g.level, " steps, mean UPS from 600 s ", snappedf(mean, 0.1), ", changes after 600 s ", late)
	check(g.level > 0 and mean >= 57.5, "model overload: held at 60 (%.1f UPS, %d steps)" % [mean, g.level])
	check(late.size() <= 6, "overload: steady, no swinging (%d changes in 300 s: %s)" % [late.size(), str(late)])
	# the overload ends: full again, at the latest one wait later
	var tail := _run(g, 250.0, func(_t: float, _gov: Node) -> float: return 60.0)
	check(g.level == 0, "overload over: all given back (%d, %s)" % [g.level, str(tail["changes"])])
	g.free()


## One UPS offset a second, the same every run: -spread .. +spread.
func _noise(seed_n: int, spread: float) -> Callable:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_n
	var values: Array = []
	for i in 2000:
		values.append(rng.randf_range(-spread, spread))
	return func(t: float) -> float: return values[int(t)]


## The longest one stretch a belt step was held.
func _belt_stretch(g: Node, secs: float, ups: Callable) -> Dictionary:
	var now := [0.0, 0.0]  # this stretch, the longest
	var r := _run(g, secs, func(t: float, gov: Node) -> float:
		var on := false
		for i in gov.steps.size():
			on = on or (gov._active[i] and gov._belt_step(i))
		now[0] = float(now[0]) + 0.1 if on else 0.0
		now[1] = maxf(now[1], now[0])
		return ups.call(t, gov))
	r["stretch"] = now[1]
	return r


func _test_fast_judge() -> void:
	check(UpsGovernor.judge(2.0, 0.2) == 1 and UpsGovernor.judge(0.2, 0.2) == -1 and UpsGovernor.judge(-0.5, 0.0) == -1,
		"judge: a clear gain is bought, a clear none is nothing")
	check(UpsGovernor.judge(1.5, 2.0) == 0 and UpsGovernor.judge(0.0, 2.0) == 0 and UpsGovernor.judge(-6.0, 0.1) == 0,
		"judge: inside the scatter, or a load that grew, is undecided")
	check(UpsGovernor.judge(-1.0, 0.8) == -1 and UpsGovernor.judge(5.0, 2.0) == 1, "judge: clear enough despite scatter")


## A noisy PC and slowness that no step changes: cheap steps may stay (undecided), a belt step never does.
func _test_fast_noise_no_gain() -> void:
	for seed_n in [1, 2, 3]:
		var g := _fast_gov()
		var n := _noise(seed_n, 6.0)
		var r := _belt_stretch(g, 900.0, func(t: float, _gov: Node) -> float: return 60.0 if t < 20.0 else 42.0 + n.call(t))
		check(float(r["stretch"]) <= 9.0, "noise, nothing helps, seed %d: a belt step never stays (%.1f s at the longest, most %d)" % [seed_n, r["stretch"], r["max"]])
		g.free()


## A noisy PC that steps do help: still brought up to speed.
func _test_fast_noise_gain() -> void:
	for seed_n in [1, 2, 3]:
		var g := _fast_gov()
		var n := _noise(seed_n, 4.0)
		var sum := [0.0, 0]
		var r := _run(g, 900.0, func(t: float, gov: Node) -> float:
			var u := _model_ups(gov, 21.0)
			if t > 500.0:
				sum[0] += u
				sum[1] += 1
			return u + n.call(t))
		var mean: float = sum[0] / float(sum[1])
		print("noisy slow PC, seed ", seed_n, ": held ", g.level, ", most ", r["max"], ", mean UPS without the noise from 500 s ", snappedf(mean, 0.1), ", changes ", r["changes"].size())
		check(mean >= 56.0 and g.level > 0, "noise, steps help, seed %d: held near 60 (%.1f UPS, %d steps)" % [seed_n, mean, g.level])
		g.free()


## Tonight's shape in the model: three dips of 10 to 30 s within two minutes, the load a steady share while on.
func _test_fast_three_dips() -> void:
	var g := _fast_gov()
	var r := _run(g, 180.0, func(t: float, gov: Node) -> float:
		var on := (t > 20.0 and t <= 50.0) or (t > 70.0 and t <= 80.0) or (t > 100.0 and t <= 120.0)
		return _model_ups(gov, 19.0) if on else 60.0)
	print("three dips: ", str(r["changes"]))
	check(int(r["max"]) <= 2 and g.level == 0 and float(r["last_held"]) <= 150.0, "three dips: at most 2 steps, full within 30 s of the last (%d, %s)" % [r["max"], str(r["changes"])])
	g.free()


## One 30 s dip to about 40 UPS on a noisy PC, where the steps do help.
func _test_fast_noisy_dip() -> void:
	for seed_n in [1, 2, 3]:
		var g := _fast_gov()
		var n := _noise(seed_n, 4.0)
		var r := _run(g, 120.0, func(t: float, gov: Node) -> float:
			return (_model_ups(gov, 21.0) if t > 20.0 and t <= 50.0 else 60.0) + n.call(t))
		check(int(r["max"]) <= 2 and g.level == 0 and float(r["last_held"]) <= 80.0, "noisy 30 s dip, seed %d: at most 2 steps, full within 30 s (%d, last held %.1f)" % [seed_n, r["max"], r["last_held"]])
		g.free()


## A slow PC a little under speed (55 UPS), which the mild rule must still hold at 60.
func _test_fast_overload_mild() -> void:
	var g := _fast_gov()
	var sum := [0.0, 0]
	var r := _run(g, 600.0, func(t: float, gov: Node) -> float:
		var u := _model_ups(gov, 18.2)
		if t > 400.0:
			sum[0] += u
			sum[1] += 1
		return u)
	var mean: float = sum[0] / float(sum[1])
	var late: Array = r["changes"].filter(func(c: Array) -> bool: return float(c[0]) > 400.0)
	print("mild overload: held ", g.level, " steps, mean UPS from 400 s ", snappedf(mean, 0.1), ", changes ", r["changes"])
	check(g.level > 0 and mean >= 57.5 and float(r["belts"]) == 0.0, "model mild overload: held at 60 without the belts (%.1f UPS, %d)" % [mean, g.level])
	check(late.size() <= 6, "mild overload: steady (%s)" % str(late))
	g.free()


func _test_fast_not_ours() -> void:
	# Another program or Factorio itself: no step buys anything.
	var g := _fast_gov()
	var r := _run(g, 400.0, func(t: float, _g: Node) -> float: return 40.0 if t > 20.0 else 60.0)
	check(int(r["max"]) <= 1, "not ours: never more than the one step on trial (%d)" % r["max"])
	check(int(r["rate"]) < 2, "not ours: rate levels 2 and 3 never tried (%d)" % r["rate"])
	# Two walks down the ladder in 400 s (300 s apart, then 600, then 1200), 6 belt steps of 5 s in each; in the
	# game the belt floor keeps even those off the screen.
	check(float(r["belts"]) <= 65.0, "not ours: the belts only tried, briefly (%.0f s of 380)" % r["belts"])
	g.free()


func _test_fast_sawtooth() -> void:
	var g := _fast_gov()
	var r := _run(g, 600.0, func(t: float, _g: Node) -> float: return 48.0 if t > 20.0 and fmod(t, 30.0) < 6.0 else 60.0)
	check(int(r["max"]) <= 2 and float(r["belts"]) == 0.0, "sawtooth: 6 s dips every 30 s cost at most 2 (%d, %s)" % [r["max"], str(r["changes"].slice(0, 8))])
	g.free()


func _test_fast_load_and_save() -> void:
	var g := _fast_gov()
	var now := [0.0]
	g.loading_probe = func() -> bool: return now[0] > 30.0 and now[0] < 50.0
	var r := _run(g, 90.0, func(t: float, _g: Node) -> float:
		now[0] = t
		return 30.0 if t > 30.0 and t < 53.0 else 60.0)
	check(int(r["max"]) == 0, "a load burst costs nothing (%d, %s)" % [r["max"], str(r["changes"])])
	g.loading_probe = Callable()
	var r2 := _run(g, 90.0, func(t: float, _g: Node) -> float: return 0.0 if t > 30.0 and t < 36.0 else 60.0)
	check(int(r2["max"]) == 0, "a save's standstill costs nothing (%d, %s)" % [r2["max"], str(r2["changes"])])
	g.free()


## Plays a game's ticks as they come to frames of 1/110 s. `stops`: [second, seconds lost there]. Returns the lowest work
## budget, the seconds under the default one, the steps held at most and the seconds with a reading under 57 UPS, all from 15 s on.
func _play(g: Node, secs: float, stops: Array, ups := 60.0) -> Dictionary:
	var t := 0.0
	var due := 0.0
	var tick := 1000
	var at := 0
	var out := {"low": 9999, "under": 0.0, "steps": 0, "cuts": 0, "slow": 0.0}
	while t < secs:
		t += 1.0 / 110.0
		while due <= t:
			tick += 1
			due += 1.0 / ups
			if at < stops.size() and due >= float(stops[at][0]):
				due += float(stops[at][1])
				at += 1
		g.feed(tick, 1.0 / 110.0)
		if t > 15.0:
			out["low"] = mini(int(out["low"]), int(g.budget))
			out["under"] = float(out["under"]) + (1.0 / 110.0 if int(g.budget) < UpsGovernor.BUDGET_DEFAULT else 0.0)
			out["steps"] = maxi(int(out["steps"]), int(g.level))
			out["slow"] = float(out["slow"]) + (1.0 / 110.0 if g.ups > 0.0 and g.ups < 57.0 else 0.0)
	out["cuts"] = g.fast_cuts
	return out


## An autosave (0.42 s on the owner's save, as recorded) isn't slowness: the bridge's work budget stays.
func _test_short_pause() -> void:
	for length: float in [0.25, 0.42, 0.7]:
		var g := _fast_gov()
		var r := _play(g, 60.0, [[30.0, length]])
		check(int(r["low"]) == UpsGovernor.BUDGET_DEFAULT and int(r["cuts"]) == 0 and int(r["steps"]) == 0,
			"a save of %.2f s leaves the work budget alone (%s)" % [length, str(r)])
		# (gov.lua steps every client down once a report is under 57 for 2 s.)
		check(float(r["slow"]) <= length, "a save of %.2f s isn't reported to the bridge as slowness (%s)" % [length, str(r)])
		g.free()
	var off := _fast_gov()
	off.short_pause = false
	var was := _play(off, 60.0, [[30.0, 0.42]])
	check(int(was["low"]) <= 100 and float(was["under"]) > 8.0 and float(was["slow"]) > 2.0, "--governor-short-pause=off: a save cuts it, as before (%s)" % str(was))
	off.free()
	var again := _fast_gov()
	var twice := _play(again, 60.0, [[30.0, 0.42], [36.0, 0.42]])
	check(int(twice["low"]) < UpsGovernor.BUDGET_DEFAULT, "a second stop soon after counts (%s)" % str(twice))
	again.free()
	var slow := _fast_gov()
	var r50 := _play(slow, 40.0, [], 50.0)
	check(int(r50["low"]) <= 60 and float(r50["under"]) > 20.0, "a slow game is still held back (%s)" % str(r50))
	slow.free()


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

	# The shortest first, and stop at the first test that fails.
	for t: Callable in [_test_fast_judge,
			_test_fast_quick,
			_test_fast_quick_useless,
			_test_fast_three_dips,
			_test_fast_noisy_dip,
			_test_fast_noise_no_gain,
			_test_fast_noise_gain,
			_test_fast_order,
			_test_fast_tonight,
			_test_fast_short_dips,
			_test_fast_overload,
			_test_fast_overload_mild,
			_test_fast_not_ours,
			_test_fast_sawtooth,
			_test_fast_load_and_save,
			_test_short_pause,
			_test_near_ladder,
			_test_belt_floor,
			_test_hitch_tolerance,
			_test_severe_ups_loss,
			_test_no_gain_keeps_rate_and_budget,
			_test_smooth_post_load_budget,
			_test_bridge_report,
			_test_bridge_stand_down,
			_test_bridge_give_back,
			_test_bridge_budget_and_status,
			_test_call_pace,
			_test_log_lines]:
		t.call()
		if fails > 0:
			break

	Settings.reset_value("graphics", "hold_ups")
	Settings.reset_value("graphics", "entity_radius")
	Settings.reset_value("graphics", "belt_distance")
	Settings.reset_value("graphics", "view_radius")
	Settings.reset_value("graphics", "fps_cap")
	TestEnv.clean()
	print("UPS GOVERNOR V2 FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
