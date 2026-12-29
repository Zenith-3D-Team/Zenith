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
const AddonLoader := preload("res://scripts/addons/addon_loader.gd")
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


## 0.3.3 carried Cell Shaded switched on; this download doesn't. With its look chosen, Zenith draws the Factorio look,
## keeps the choice, and installing the add-on again brings the look back. A zip left from unpacking over 0.3.3 that
## nobody ever switched is off.
func _cell_shaded_left_download(real: AddonShaders) -> void:
	var cell := "cell-shaded-shaders/look"
	var found := {"id": "cell-shaded-shaders", "source": "user"}
	var bundled_was: String = AddonLoader.bundled_file
	AddonLoader.bundled_file = "user://cell-left-bundled.json"  # this download's: it names no Cell Shaded
	FileAccess.open(AddonLoader.bundled_file, FileAccess.WRITE).store_string('{"cinematic-shaders": true}')
	_fresh()
	Settings.reset_value("meta", Settings.LOOKS_SHOWN)
	Settings.set_value("graphics", "look", cell)
	Settings.set_value("graphics", "look_chosen", true)
	Settings.set_value("graphics", "look_before", CIN)
	AddonLoader.settle_looks([{"id": "cinematic-shaders", "source": "Zenith"}])
	check(not real.use_look(CIN) and _look() == cell, "Cell Shaded gone: its choice is kept, Cinematic doesn't take it")
	check(RunProfile.look_to_draw(PackedStringArray(), _look()) == "factorio", "Cell Shaded gone: the Factorio look is drawn")
	Settings.set_value("addons", "cell-shaded-shaders", true)  # installed again and switched on
	check(AddonLoader.look_due(found), "installed again and on: its look shows")
	Settings.reset_value("addons", "cell-shaded-shaders")
	Settings.reset_value("meta", Settings.LOOKS_SHOWN)
	check(AddonLoader.state_of(found) == "default" and not AddonLoader.enabled(found),
		"a zip left over from 0.3.3 that nobody switched is off")
	AddonLoader.settle_looks([found])
	check(_look() == CIN, "and the look it replaced is back")
	# Unpacked over 0.3.3, nobody ever switched: of the three looks only the one in use stays on.
	var three := ["cozy-shaders", "grim-industrial", "cell-shaded-shaders"]
	for chosen: String in three + [""]:
		var was: String = CIN if chosen == "" else chosen + "/look"
		Settings.reset_value("meta", Settings.LOOKS_LEFT_DOWNLOAD)
		for id: String in three:
			Settings.reset_value("addons", id)
		Settings.set_value("graphics", "look", was)
		AddonLoader._keep_moved_out(three.map(func(id: String) -> Dictionary: return {"id": id, "version": AddonLoader.MOVED_OUT.get(id, "0.1.0"), "source": "Zenith"}))
		var on := three.filter(func(id: String) -> bool: return Settings.has_value("addons", id))
		check(on == ([] if chosen == "" else [chosen]), "unpacked over 0.3.3 with the look %s: kept on %s" % [was, on])
	AddonLoader.forget_kept()
	# Installed by the launcher before the first start: saved as off, and the first scan leaves it so.
	Settings.reset_value("meta", Settings.LOOKS_LEFT_DOWNLOAD)
	Settings.set_value("addons", "cozy-shaders", false)
	AddonLoader._keep_moved_out([{"id": "cozy-shaders", "version": "0.8.0", "source": "user"}])
	check(Settings.get_value("addons", "cozy-shaders") == false, "one the launcher saved as off stays off at the first scan")
	for id: String in three:
		Settings.reset_value("addons", id)
	AddonLoader.bundled_file = bundled_was
	Settings.reset_value("meta", Settings.LOOKS_SHOWN)
	_fresh()


func _init() -> void:
	TestEnv.isolate("look-takeover-test")
	Switches.set_test_args(PackedStringArray())
	var cin := _api("cin")
	var coz := _api("coz")
	var real := _api("cinematic-shaders")
	real.add_look(CIN, {"name": "Cinematic"})
	check(Looks.choices().slice(0, 2) == [["Zenith", CIN], ["Factorio", "factorio"]],
		"Zenith retains its saved ID and both official looks precede earlier add-ons")
	real.add_look(CIN, {"name": "Cinematic"})
	check(Looks.display_name(CIN) == "Zenith" and Looks.order.count(CIN) == 1,
		"shader refresh keeps one Zenith entry")
	check(not Looks.choices().any(func(row: Array) -> bool: return row[1] == "classic"),
		"the retired Classic look is not selectable")
	var legacy := ConfigFile.new()
	legacy.set_value("graphics", "look", "classic")
	legacy.set_value("graphics", "look_before", "classic")
	legacy.save("user://retired-look.cfg")
	Settings.use_file("user://retired-look.cfg")
	check(_look() == "factorio" and Settings.get_value("graphics", "look_before") == "factorio"
		and not real.use_look(CIN), "old Classic selections stay on Factorio after add-ons start")
	Settings.use_file(Settings.PATH)
	Settings.set_value("graphics", "look", CIN, false)
	check(Settings.get_value("graphics", "decor_models") and not Settings.has_value("graphics", "decor_models"),
		"Zenith enables the linked decorative meshes without storing a preference")
	Switches.set_test_args(PackedStringArray(["--look=factorio"]))
	check(not Settings.get_value("graphics", "decor_models"), "Factorio keeps the original decoratives")
	Switches.set_test_args(PackedStringArray(["--look-packs=off"]))
	check(not Settings.get_value("graphics", "decor_models"), "manual packs keep the original default")
	Switches.set_test_args(PackedStringArray())
	Settings.set_value("graphics", "decor_models", false, false)
	check(not Settings.get_value("graphics", "decor_models"), "Zenith honours a saved preference for sprites")
	Settings.reset_value("graphics", "decor_models")
	# The player's own choice, either way and with either look, is still there at the next start.
	DirAccess.remove_absolute("user://decor-choice.cfg")
	Settings.use_file("user://decor-choice.cfg")
	for look: String in [CIN, "factorio"]:
		Settings.set_value("graphics", "look", look)
		for wanted: bool in [false, true, false]:
			Settings.set_value("graphics", "decor_models", wanted)
			Settings.use_file("user://decor-choice.cfg")
			check(_look() == look and Settings.has_value("graphics", "decor_models")
				and Settings.get_value("graphics", "decor_models") == wanted,
				"3D decorative models stay %s after a restart with the look %s" % ["on" if wanted else "off", look])
		Settings.reset_value("graphics", "decor_models")
		Settings.use_file("user://decor-choice.cfg")
		check(Settings.get_value("graphics", "decor_models") == (look == CIN),
			"never chosen: 3D decorative models follow the look %s" % look)
	Settings.use_file(Settings.PATH)
	Settings.set_value("graphics", "look", CIN, false)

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

	_cell_shaded_left_download(real)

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

	# A saved look whose add-on isn't installed: Factorio's is drawn and the choice stays saved; installing the add-on
	# and switching it on (no reload) puts it back on. (Cozy and Grim aren't in the downloads from 0.3.4.)
	Switches.set_test_args(PackedStringArray())
	_fresh()
	Settings.set_value("graphics", "look", "later/look", false)
	Settings.set_value("graphics", "look_chosen", true, false)
	var e3 := Environment.new()
	var s3 := DirectionalLight3D.new()
	var lk3 := Looks.new()
	root.add_child(s3)
	root.add_child(lk3)
	lk3.attach(e3, s3)
	Looks.active = lk3  # (its _ready hasn't run: the tree isn't going yet in _init)
	lk3.use_setting(_look())
	check(Looks.active == lk3 and lk3.current == "factorio" and _look() == "later/look",
		"an absent add-on's saved look: Factorio's drawn (%s), the choice kept (%s)" % [lk3.current, _look()])
	_api("later")
	check(lk3.current == "later/look" and _look() == "later/look", "installed and on: the saved look is back (%s)" % lk3.current)
	Looks.active = null
	lk3.queue_free()
	s3.queue_free()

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
