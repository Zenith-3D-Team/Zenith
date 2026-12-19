extends SceneTree
## Godot's depth pre-pass only while something needs it (settings.gd depth_prepass_wanted, laptop perf N1),
## headless and muted:
##   godot --headless --audio-driver Dummy --path client -s res://tests/depth_prepass_test.gd
## On with Ambient occlusion on (the default) or a look with SSAO/SSIL/SSR or an add-on's look; off with
## it off (Low and Medium presets); written to user://engine.cfg (Godot reads it at the next start) when the
## setting or look changes (a run's `--ssao=on` never: check.py runs it with that too); an SSAO/SSIL/SSR the rules don't explain, seen with it off, keeps it on for
## good. With `--depth-prepass=on` (run again by check.py) always on. Prints "DEPTH PREPASS FAILS: n".

const Settings := preload("res://scripts/menu/settings.gd")
const Looks := preload("res://scripts/world/looks.gd")
const TestEnv := preload("res://tests/test_env.gd")

var _fails := 0


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _written() -> Variant:
	var cfg := ConfigFile.new()
	if cfg.load(Settings.ENGINE_OVERRIDES) != OK:
		return null
	return cfg.get_value("rendering", "driver/depth_prepass/enable", null)


func _initialize() -> void:
	TestEnv.isolate("depth-prepass-test")
	var forced := "--depth-prepass=on" in OS.get_cmdline_user_args()
	# `--ssao=on` for this run only: the pre-pass rule and what is kept follow the saved settings.
	var once_on := "--ssao=on" in OS.get_cmdline_user_args()
	Settings.load_settings()
	_check(Settings.path == Settings.PATH, "the test's own settings file (isolated user://)")

	# Ambient occlusion on (High, the default): needed.
	_check(bool(Settings.get_value("graphics", "ssao")), "Ambient occlusion on by default")
	_check(Settings.depth_prepass_wanted(), "default: pre-pass on")
	_check(Settings.engine_overrides(false).get_value("rendering", "driver/depth_prepass/enable", null) == true,
		"default: engine.cfg says on")

	# Off (the Low and Medium presets): nothing needs it.
	Settings.set_value("graphics", "ssao", false)
	_check(Settings.depth_prepass_wanted() == forced, "SSAO off: pre-pass %s" % ("on (forced)" if forced else "off"))
	_check(_written() == forced, "SSAO off: written to engine.cfg at once (%s)" % str(_written()))
	for preset in ["low", "medium"]:
		_check(not bool((Settings.PRESETS[preset] as Dictionary).get("ssao", true)), "%s preset has SSAO off" % preset)

	# A look with its own SSAO/SSIL on, an add-on's look: on.
	Looks.register("test-ssil", {"name": "SSIL look", "environment": {"ssil_enabled": 1}})
	Settings.set_value("graphics", "look", "test-ssil")
	_check(Settings.depth_prepass_wanted(), "a look with SSIL: on")
	_check(_written() == true, "a look with SSIL: written on")
	Looks.register("test-addon", {"name": "Add-on look", "environment": {}}, "some-addon")
	Settings.set_value("graphics", "look", "test-addon")
	_check(Settings.depth_prepass_wanted(), "an add-on's look: on")
	var normals := Shader.new()
	normals.code = "shader_type spatial;\nuniform sampler2D nr : hint_normal_roughness_texture;\nvoid fragment() {}\n"
	Looks.register("test-normals", {"name": "Normals look", "environment": {}, "passes": [{"shader": normals}]})
	Settings.set_value("graphics", "look", "test-normals")
	_check(Settings.depth_prepass_wanted(), "a look whose pass reads normals: on")
	_check(forced or Settings.depth_prepass_reason().contains("normals"), "a look whose pass reads normals: says so (%s)" % Settings.depth_prepass_reason())
	Settings.set_value("graphics", "look", "unknown-look")
	_check(Settings.depth_prepass_wanted(), "a look not registered: on")
	Looks.register("test-no-ao", {"name": "No AO look", "environment": {"ssao_enabled": 0}})
	Settings.set_value("graphics", "ssao", true)
	Settings.set_value("graphics", "look", "test-no-ao")
	_check(Settings.depth_prepass_wanted() == forced, "a look with its own SSAO off: off whatever the setting")
	Settings.set_value("graphics", "look", "factorio")
	_check(Settings.depth_prepass_wanted(), "the Factorio look with SSAO on: on")
	Settings.set_value("graphics", "ssao", false)

	# With the pre-pass off this start: SSAO turned on in game writes it on, not for good.
	ProjectSettings.set_setting(Settings.DEPTH_PREPASS, false)
	Settings.set_value("graphics", "ssao", true)
	_check(Settings.note_prepass_effect(), "pre-pass off this start: an effect seen is noted")
	_check(str(Settings.get_value("graphics", Settings.DEPTH_PREPASS_NEEDED)) == "", "SSAO from the setting: not kept")
	_check(_written() == true, "SSAO from the setting: on from the next start")
	Settings.set_value("graphics", "ssao", false)
	# One the rules don't explain (an add-on's own environment): kept while the look and add-ons stay.
	_check(Settings.note_prepass_effect(), "an unexplained effect noted")
	if once_on:
		_check(str(Settings.get_value("graphics", Settings.DEPTH_PREPASS_NEEDED)) == "", "--ssao=on explains it for this run: nothing kept")
		_check(_written() == forced, "--ssao=on: engine.cfg follows the saved setting (%s)" % str(_written()))
		Settings.set_value("graphics", Settings.DEPTH_PREPASS_NEEDED, Settings.prepass_signature())  # as an add-on's would be
		Settings.write_engine_overrides()
	_check(forced or str(Settings.get_value("graphics", Settings.DEPTH_PREPASS_NEEDED)) == Settings.prepass_signature(), "an unexplained effect: kept for this look and add-ons")
	_check(Settings.depth_prepass_wanted() and _written() == true, "kept: wanted and written on")
	_check(forced or Settings.depth_prepass_reason().contains("depth_prepass_needed"), "kept: the reason names the setting (%s)" % Settings.depth_prepass_reason())
	Settings.set_value("addons", "some-addon", false)
	_check(Settings.depth_prepass_wanted() == forced, "an add-on switched: kept no longer")
	_check(_written() == forced, "an add-on switched: written off at once")
	Settings.set_value("graphics", "look", "classic")
	Settings.note_prepass_effect()
	_check(forced or Settings.depth_prepass_reason().contains("depth_prepass_needed") != once_on, "noted under the Classic look: kept (nothing kept with --ssao=on)")
	Settings.set_value("graphics", "look", "factorio")
	_check(Settings.depth_prepass_reason() == ("--depth-prepass=on" if forced else ""), "back to the Factorio look: the Classic one's no longer counts (%s)" % Settings.depth_prepass_reason())
	ProjectSettings.set_setting(Settings.DEPTH_PREPASS, true)
	_check(not Settings.note_prepass_effect(), "pre-pass on this start: nothing to note")

	print("DEPTH PREPASS FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
