extends SceneTree
## An add-on's use_look must not override the look the player chose (fix/look-takeover):
## a player-chosen "factorio" stays; a fresh settings file gets Cinematic's look only (no other add-on);
## --look= wins and is never written; a 0.3.2 file's takeover is undone once; --ssao wins over a look's SSAO;
## --look-takeover=old is the old behaviour.
##   godot --headless --audio-driver Dummy --path client -s res://tests/look_takeover_test.gd

const Looks := preload("res://scripts/world/looks.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const AddonShaders := preload("res://scripts/addons/addon_shaders.gd")
const CIN := "cinematic-shaders/cinematic"
const RunProfile := preload("res://scripts/debug/run_profile.gd")
const TestEnv := preload("res://tests/test_env.gd")

var fails := 0


class FakeApi:
	extends RefCounted
	var id := ""
	var dir := ""

	func _init(i: String) -> void:
		id = i


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _api(id: String) -> AddonShaders:
	var a := AddonShaders.new(null, FakeApi.new(id))
	a.add_look(id + "/look", {"name": id, "environment": {"ssao_enabled": true, "ssil_enabled": true}})
	return a


func _fresh() -> void:
	for k in ["look", "look_before", "look_chosen"]:
		Settings.reset_value("graphics", k)


func _look() -> String:
	return str(Settings.get_value("graphics", "look"))


func _init() -> void:
	TestEnv.isolate("look-takeover-test")
	Switches.set_test_args(PackedStringArray())
	var cin := _api("cin")
	var coz := _api("coz")
	var real := _api("cinematic-shaders")
	real.add_look(CIN, {"name": "Cinematic"})
	Looks.choices()

	# A look the player picked stays.
	_fresh()
	Settings.set_value("graphics", "look", "factorio")
	Settings.set_value("graphics", "look_chosen", true)
	check(not cin.use_look("cin/look") and _look() == "factorio", "a chosen factorio look is not taken over")
	Settings.set_value("graphics", "look", "classic")
	check(not coz.use_look("coz/look") and _look() == "classic", "a chosen built-in look (classic) is not taken over")

	# --look= wins, even over Cinematic's default, and is never written.
	_fresh()
	Switches.set_test_args(PackedStringArray(["--look=classic"]))
	check(not cin.use_look("cin/look") and not real.use_look(CIN) and _look() == "factorio",
		"--look= is not overridden by an add-on")
	check(not Settings.has_value("graphics", "look") or _look() == "factorio", "and nothing written to the settings")
	Settings.set_value("graphics", "look", "coz/look")
	Settings.set_value("graphics", "look_before", "classic")
	cin.clear()
	check(_look() == "coz/look", "an add-on stopping under --look= writes no look either")
	cin = _api("cin")  # clear() took its look away
	Switches.set_test_args(PackedStringArray())

	# Fresh file: only Cinematic's look applies itself, whatever starts first.
	_fresh()
	check(not coz.use_look("coz/look") and _look() == "factorio", "a fresh file stays on factorio when Cozy asks")
	check(not bool(Settings.get_value("graphics", "look_chosen")), "nothing marked as chosen")
	check(real.use_look(CIN) and _look() == CIN, "Cinematic's look is the default of a fresh file")
	check(not coz.use_look("coz/look") and _look() == CIN, "no other add-on takes it from there")
	check(not real.use_look(CIN) or _look() == CIN, "the next start keeps it")
	_fresh()
	check(not coz.use_look("coz/look") and real.use_look(CIN) and _look() == CIN, "either order of starting")

	# A look the player picked stays, an add-on's too.
	_fresh()
	Settings.set_value("graphics", "look", "coz/look")
	Settings.set_value("graphics", "look_chosen", true)
	check(not real.use_look(CIN) and _look() == "coz/look", "a player-chosen add-on look stays over Cinematic")

	# 0.3.2 file: look taken over by Cozy, look_before holds the player's own.
	_fresh()
	Settings.set_value("graphics", "look", "coz/look")
	Settings.set_value("graphics", "look_before", "classic")
	check(not coz.use_look("coz/look") and _look() == "classic" and bool(Settings.get_value("graphics", "look_chosen")),
		"a 0.3.2 file's takeover is put back once (look_before classic, chosen)")
	check(not real.use_look(CIN) and _look() == "classic", "and Cinematic leaves it")
	_fresh()
	Settings.set_value("graphics", "look", "coz/look")
	Settings.set_value("graphics", "look_before", "factorio")
	check(not coz.use_look("coz/look") and _look() == "factorio" and not bool(Settings.get_value("graphics", "look_chosen")),
		"look_before factorio is the default: put back, not chosen")
	check(real.use_look(CIN) and _look() == CIN, "so Cinematic's default applies after")
	_fresh()
	Settings.set_value("graphics", "look", "coz/look")
	Settings.set_value("graphics", "look_before", "")
	check(real.use_look(CIN) and _look() == CIN, "an empty look_before: factorio, then Cinematic's default")

	# --look-takeover=old: as before.
	_fresh()
	Settings.set_value("graphics", "look_chosen", true)
	Switches.set_test_args(PackedStringArray(["--look-takeover=old"]))
	check(cin.use_look("cin/look") and _look() == "cin/look", "old: a chosen look is taken over")
	check(coz.use_look("coz/look") and _look() == "coz/look", "old: and again by the next add-on")
	Switches.set_test_args(PackedStringArray())

	# SSAO on the command line wins over a look's environment.
	var cases := [["--ssao=off", false, false], ["--ssao=on", true, true], ["", true, true]]
	for pair in cases:
		Switches.set_test_args(PackedStringArray([pair[0]]) if pair[0] != "" else PackedStringArray())
		var e := Environment.new()
		var s := DirectionalLight3D.new()
		var lk := Looks.new()
		root.add_child(s)
		root.add_child(lk)
		lk.attach(e, s)
		lk.use("cin/look", true)
		check(e.ssao_enabled == pair[1] and e.ssil_enabled == pair[2],
			"%s under a look that turns SSAO on: ssao %s ssil %s" % [pair[0], e.ssao_enabled, e.ssil_enabled])
		lk.queue_free()
		s.queue_free()
	Switches.set_test_args(PackedStringArray(["--ssao=off", "--look-takeover=old"]))
	var e2 := Environment.new()
	var s2 := DirectionalLight3D.new()
	var lk2 := Looks.new()
	root.add_child(s2)
	root.add_child(lk2)
	lk2.attach(e2, s2)
	lk2.use("cin/look", true)
	check(e2.ssao_enabled, "old: the look's SSAO wins over --ssao=off")

	# The [profile] line names the look that is drawn: --look= over the saved one, shown with "(saved: ...)".
	check(RunProfile.look_to_draw(PackedStringArray(["--look=factorio"]), CIN) == "factorio", "profile: --look= beats the saved look")
	check(RunProfile.look_to_draw(PackedStringArray(), CIN) == CIN, "profile: no --look= shows the saved look")
	check(RunProfile.look_to_draw(PackedStringArray(["--look="]), "classic") == "classic", "profile: an empty --look= is ignored")
	check(RunProfile.look_to_draw(PackedStringArray(["--look=nonesuch"]), CIN) == "factorio", "profile: an unknown --look= draws factorio")
	var line := RunProfile.line({"look": "factorio", "look_saved": CIN})
	check(line.ends_with("look: factorio (saved: %s); model choices: 0" % CIN), "profile line: " + line)
	check(RunProfile.line({"look": "classic", "look_saved": "classic"}).find("(saved") < 0, "profile line: no (saved:) when they match")

	print("look_takeover_test: ", "ok" if fails == 0 else "%d failed" % fails)
	quit(1 if fails > 0 else 0)
