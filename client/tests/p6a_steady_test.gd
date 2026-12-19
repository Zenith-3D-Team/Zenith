extends SceneTree
## Perf audit P6a (headless): the HUD's layout() runs only when what it reads changed (`--ui-layout-dirty=off` = every
## frame), the animator's tick list holds exactly the kinds its _process ticks (`--anim-tick-groups=off` = every group),
## and the inserter arms' two switches default on.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/p6a_steady_test.gd

const TestEnv := preload("res://tests/test_env.gd")
const Anim := preload("res://scripts/world/anim.gd")
const Arms := preload("res://scripts/world/inserter_arms.gd")

var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
		print("PASS: ", what)
	else:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("p6a-steady-test")
	_run.call_deferred()


func _run() -> void:
	# The tick list's filter is the loop's old one.
	var same := true
	for k in range(-1, 14):
		var old: bool = not (k < Anim.KIND_WORM or k == Anim.KIND_STILL or k == Anim.KIND_TIMED or k == Anim.KIND_LIT or k == Anim.KIND_SWITCH)
		if Anim.is_ticked_kind(k) != old:
			same = false
	check(same, "is_ticked_kind equals the loop's old filter")
	check(Anim.is_ticked_kind(Anim.KIND_TURRET) and Anim.is_ticked_kind(Anim.KIND_GATE) and not Anim.is_ticked_kind(Anim.KIND_TIMED), "turrets and gates are ticked, timed parts not")
	check(Anim.tick_groups and Arms.loop_lean, "the anim and arm-loop switches default on")

	var Hud: Script = load("res://scripts/ui/hud.gd")
	var hud = Hud.new()
	root.add_child(hud)
	for i in 5:
		await process_frame
	var ui = hud.ui
	check(ui.layout_dirty, "--ui-layout-dirty defaults on")
	var runs0: int = ui.layout_runs
	for i in 20:
		await process_frame
	var idle: int = ui.layout_runs - runs0
	check(idle <= 1, "an idle HUD ran layout() %d times in 20 frames" % idle)
	# A change in what layout() reads runs it again, and the minimap's room follows.
	runs0 = ui.layout_runs
	ui.minimap.visible = not ui.minimap.visible
	await process_frame
	await process_frame
	check(ui.layout_runs > runs0, "a minimap shown/hidden runs layout()")
	ui.minimap.visible = not ui.minimap.visible
	await process_frame
	await process_frame
	runs0 = ui.layout_runs
	var shown_before: Vector2 = ui.side_menu.global_position
	ui.size = ui.size + Vector2(100, 0)
	await process_frame
	await process_frame
	check(ui.layout_runs > runs0, "a wider view runs layout()")
	check(ui.side_menu.global_position.x > shown_before.x + 50.0, "and the side menu follows the right edge")
	# Off: every frame, as before.
	ui.layout_dirty = false
	runs0 = ui.layout_runs
	for i in 10:
		await process_frame
	check(ui.layout_runs - runs0 >= 10, "off: layout() every frame (%d)" % (ui.layout_runs - runs0))
	ui.layout_dirty = true
	# Cost of one layout() against the signature (headless, microseconds).
	var t := Time.get_ticks_usec()
	for i in 200:
		ui.layout()
	var lay := float(Time.get_ticks_usec() - t) / 200.0
	t = Time.get_ticks_usec()
	for i in 200:
		ui._layout_signature()
	var sig := float(Time.get_ticks_usec() - t) / 200.0
	print("MEASURE: layout() %.1f us, signature %.1f us" % [lay, sig])
	check(sig < lay, "the signature costs less than layout()")
	print("p6a_steady_test: %d passed, %d failed (%s)" % [passes, fails, "PASS" if fails == 0 else "FAIL"])
	TestEnv.clean()
	quit(1 if fails > 0 else 0)
