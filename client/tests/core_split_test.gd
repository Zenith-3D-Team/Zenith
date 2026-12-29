extends SceneTree
## core_split.gd: the mask rule (Windows CPU sets, Linux top speeds), the setting's and switch's defaults,
## the UPS fallback (under 55 for 10 s after the grace -> undo) and the one-time notice. No process's CPUs
## are changed: the split is driven on a made-up pid with its state set by hand.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/core_split_test.gd [-- --core-split=off]

const CoreSplit := preload("res://scripts/menu/core_split.gd")
const Programs := preload("res://scripts/menu/programs.gd")
const Settings := preload("res://scripts/menu/settings.gd")

var fails := 0


func _ok(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	_masks()
	_linux()
	var fresh := ProjectSettings.globalize_path("user://core-split-test-settings.cfg")
	DirAccess.remove_absolute(fresh)
	Settings.use_file(fresh)
	_defaults()
	_watch()
	await _fallback()
	DirAccess.remove_absolute(fresh)
	print("core_split_test: %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	quit(0 if fails == 0 else 1)


func _masks() -> void:
	# This laptop (Ryzen AI 9 HX 370): logical 0-7 big (class 1), 8-23 small (class 0).
	var laptop := "0:1,1:1,2:1,3:1,4:1,5:1,6:1,7:1,8:0,9:0,10:0,11:0,12:0,13:0,14:0,15:0,16:0,17:0,18:0,19:0,20:0,21:0,22:0,23:0"
	var p := CoreSplit.parse_classes(laptop)
	_ok((p["classes"] as Dictionary).size() == 24 and not p["many"], "24 CPUs parsed")
	var m := CoreSplit.split_mask(p["classes"])
	_ok(m["ok"] and int(m["big"]) == 0xff and int(m["all"]) == 0xffffff, "laptop: big 0xff of 0xffffff (%s)" % [m])
	# Intel-style numbering: small cores first, highest class 2 of three.
	var m3 := CoreSplit.split_mask(CoreSplit.parse_classes("0:0,1:0,2:2,3:2,4:1,5:1")["classes"])
	_ok(m3["ok"] and int(m3["big"]) == 0b001100, "the highest of three classes")
	var same := CoreSplit.split_mask(CoreSplit.parse_classes("0:0,1:0,2:0,3:0")["classes"])
	_ok(not same["ok"] and str(same["why"]).contains("one core class") and int(same["all"]) == 0xf, "one class: nothing changes")
	var one := CoreSplit.split_mask(CoreSplit.parse_classes("0:1,1:0,2:0,3:0")["classes"])
	_ok(not one["ok"] and str(one["why"]) == "only one big core", "one big core: skipped")
	var many := CoreSplit.parse_classes("0:1,1:1,2:0,many")
	_ok(many["many"] and not CoreSplit.split_mask(many["classes"], true)["ok"], "over 64 CPUs: skipped")
	_ok(not CoreSplit.split_mask({})["ok"], "no information: skipped")
	_ok((CoreSplit.parse_classes("junk,1:x,2:1")["classes"] as Dictionary).size() == 1, "junk ignored")


func _linux() -> void:
	# A hybrid laptop: 5.1 GHz big cores, 3.3 GHz small ones; a desktop whose preferred cores boost a bit more.
	var hybrid := CoreSplit.linux_classes({0: 5100000, 1: 5100000, 2: 5000000, 3: 3300000, 4: 3300000})
	_ok(CoreSplit.split_mask(hybrid)["ok"] and int(CoreSplit.split_mask(hybrid)["big"]) == 0b00111, "Linux: big cores by top speed")
	var desktop := CoreSplit.linux_classes({0: 5700000, 1: 5600000, 2: 5450000, 3: 5450000})
	_ok(not CoreSplit.split_mask(desktop)["ok"], "Linux: preferred-core boost differences aren't a hybrid CPU")


func _defaults() -> void:
	_ok(str(Settings.get_value("factorio", "core_split")) == "auto", "setting defaults to auto")
	_ok(bool(Settings.get_value("factorio", "core_split_notice")), "notice on by default")
	var forced := Settings.arg_value("--core-split=")
	_ok(CoreSplit.mode() == (forced if forced != "" else "auto"), "mode: the switch, else auto (%s)" % CoreSplit.mode())
	Settings.set_value("factorio", "core_split", "off")
	_ok(CoreSplit.mode() == (forced if forced != "" else "off"), "setting off -> off unless the switch says")
	Settings.set_value("factorio", "core_split", "auto")
	var switches: Dictionary = load("res://scripts/switches.gd").REGISTRY
	_ok(switches.has("--core-split"), "--core-split registered")


func _watch() -> void:
	# 40 UPS from the world being ready: nothing in the 30 s grace, then undo after 10 s under 55.
	var w := {}
	var undo_at := -1.0
	for s in 60:
		if CoreSplit.watch_step(w, float(s), true, s * 40) and undo_at < 0.0:
			undo_at = float(s)
	_ok(undo_at >= 40.0 and undo_at <= 42.0, "40 UPS: undone ~10 s after the grace (at %.0f s)" % undo_at)
	# 59 UPS: never.
	w = {}
	var any := false
	for s in 120:
		any = CoreSplit.watch_step(w, float(s), true, s * 59) or any
	_ok(not any, "59 UPS: kept")
	# A low stretch of 8 s, then recovery, then low again: the count starts over.
	w = {}
	var tick := 0
	var hit := -1.0
	for s in 80:
		var rate := 40 if (s >= 32 and s < 40) or s >= 50 else 60
		tick += rate
		if CoreSplit.watch_step(w, float(s), true, tick) and hit < 0.0:
			hit = float(s)
	_ok(hit >= 60.0, "a short dip doesn't add up (undone at %.0f s)" % hit)
	# Paused (ticks still) for a minute: kept.
	w = {}
	any = false
	for s in 100:
		any = CoreSplit.watch_step(w, float(s), true, 1000) or any
	_ok(not any, "paused: kept")
	# The world not ready (a reconnect) starts the grace again.
	w = {}
	any = false
	for s in 100:
		any = CoreSplit.watch_step(w, float(s), s % 35 != 0, s * 30) or any
	_ok(not any, "not ready resets the grace")


func _fallback() -> void:
	var cs := CoreSplit.new()
	root.add_child(cs)
	await process_frame
	# The split "applied" by hand on a pid that runs: this test's own process (undo then gives every CPU back to it,
	# which it already has; on Windows that PowerShell isn't waited for). Elsewhere a child: Godot knows of no others there.
	var sleeper := -1 if OS.get_name() == "Windows" else OS.create_process("/bin/sh", ["-c", "exec sleep 60"])
	cs.state = "applied"
	cs._pid = OS.get_process_id() if sleeper < 0 else sleeper
	cs.big_mask = 0xff
	cs.all_mask = 0
	# Already 20 s under 55 (2 s ago at tick 0, 40 UPS since), past the grace.
	var now := Time.get_ticks_msec() / 1000.0
	var fake_ready := func() -> Array:
		return [true, 80]
	cs.sample_source = fake_ready
	cs._watch = {"ready_at": now - 100.0, "times": [now - 2.0], "ticks": [0], "low_since": now - 20.0}
	cs._tick()
	Programs.stop(sleeper)
	_ok(cs.state == "undone", "UPS under 55 for 10 s -> undone (%s)" % cs.state)
	_ok(cs.why.contains("every core given back"), "undo logged: %s" % cs.why)
	_ok(cs.notice_text.contains("Split CPU cores between Factorio and Zenith"), "notice names the setting")
	var notice := cs.find_child("CoreSplitNotice", true, false)
	_ok(notice != null, "notice shown")
	if notice != null:
		var plain: Array = load("res://tests/menu_look.gd").call("missing", notice)
		_ok(plain.is_empty(), "the notice has the menus' frame, buttons and text: %s" % [plain])
		(notice.get("never") as CheckBox).button_pressed = true
		notice.call("close")
	_ok(not bool(Settings.get_value("factorio", "core_split_notice")), "Don't show again saved")
	# Off: nothing asked, logged as off.
	Settings.set_value("factorio", "core_split", "off")
	var off := CoreSplit.new()
	root.add_child(off)
	off.apply(OS.get_process_id())
	var forced := Settings.arg_value("--core-split=")
	if forced == "" or forced == "off":
		_ok(off.state == "off", "off: nothing done (%s)" % off.state)
	Settings.set_value("factorio", "core_split", "auto")
	if OS.get_name() == "Windows" and forced != "off":
		await _windows_real()
	await process_frame
	cs.queue_free()
	off.queue_free()


## The PowerShell path on a process of this test's own (a sleeping PowerShell), then a pid that has gone.
func _windows_real() -> void:
	var child := OS.create_process("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", "Start-Sleep 40"])
	var cs := CoreSplit.new()
	root.add_child(cs)
	await process_frame
	cs.apply(child)
	var t0 := Time.get_ticks_msec()
	while cs.state == "asking" and Time.get_ticks_msec() - t0 < 20000:
		await process_frame
	print("core_split_test: real apply %s in %d ms: %s" % [cs.state, Time.get_ticks_msec() - t0, cs.why])
	var parsed := CoreSplit.parse_classes(CoreSplit._classes_text)
	var hybrid := bool(CoreSplit.split_mask(parsed["classes"], parsed["many"])["ok"])
	_ok(cs.state == ("applied" if hybrid else "skipped"), "real apply: %s (%s)" % [cs.state, cs.why])
	cs.stop()
	Programs.stop(child)
	# A pid that has gone: refused, every core "given back", logged as undone.
	var gone := OS.create_process("cmd.exe", ["/c", "exit"])
	t0 = Time.get_ticks_msec()
	while OS.is_process_running(gone) and Time.get_ticks_msec() - t0 < 5000:
		await process_frame
	cs.apply(gone)
	t0 = Time.get_ticks_msec()
	while cs.state == "asking" and Time.get_ticks_msec() - t0 < 20000:
		await process_frame
	_ok(cs.state == ("failed" if hybrid else "skipped"), "gone pid: %s (%s)" % [cs.state, cs.why])
	cs.queue_free()
