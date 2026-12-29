extends SceneTree
## When belt_v2_fixture_test.gd ends a run early (its under_since and stop_reason):
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_fixture_stop_test.gd

const Fixture := preload("res://tests/belt_v2_fixture_test.gd")

var failed := 0


func _check(ok: bool, what: String) -> void:
	if ok:
		return
	failed += 1
	print("FAIL %s" % what)


## A run's same % every 10 scored ticks from tick 0, limit 99, warm-up 300: why it stopped, or "".
func _run(sames: Array) -> String:
	var since := -1
	for i in sames.size():
		since = Fixture.under_since(since, 99.0, 300, i * 10, 500, sames[i])
		var why: String = Fixture.stop_reason(0, since, 99.0, i * 10, sames[i])
		if why != "":
			return why
	return ""


func _series(parts: Array) -> Array:
	var out: Array = []
	for p: Array in parts:
		for i in int(p[0]) / 10:
			out.append(float(p[1]))
	return out


func _init() -> void:
	_check(Fixture.stop_reason(1, -1, -1.0, 0, 100.0).begins_with("ledger_breaks"), "a ledger break stops at once, without a limit too")
	_check(_run(_series([[2000, 90.0]])).begins_with("same"), "a limit clearly missed for long stops the run")
	_check(_run(_series([[590, 90.0]])) == "", "not before 300 ticks under it after the warm-up")
	_check(_run(_series([[500, 90.0], [1000, 99.5]])) == "", "dips, then recovers: the run goes on (and passes)")
	_check(_run(_series([[500, 90.0], [50, 98.0], [250, 90.0]])) == "", "the 300 ticks start again after a recovery")
	_check(_run(_series([[2000, 97.5]])) == "", "a miss inside the margin is left to the end")
	_check(Fixture.under_since(-1, 99.0, 300, 300, 499, 1.0) == -1, "not on fewer than 500 compared reads")
	_check(Fixture.under_since(-1, -1.0, 0, 300, 500, 1.0) == -1, "no limit: no stop on the same %")
	print("belt_v2_fixture_stop_test: %s" % ("FAIL" if failed else "PASS"))
	quit(1 if failed else 0)
