extends SceneTree
## Settings > Graphics > Geometry detail (settings.gd geometry_detail, laptop perf), headless and muted:
##   godot --headless --audio-driver Dummy --path client -s res://tests/geometry_detail_test.gd
## Full by default (as before); the Low preset sets Light and Medium Balanced; a file from before the setting
## keeps its preset (not "Custom"); Recommended picks Balanced for laptop, older and integrated GPUs or a GPU
## over 15 ms on its slowest tenth, never more than the preset's own; `--geometry-detail=` wins for one run.
## Prints "GEOMETRY DETAIL FAILS: n".

const Settings := preload("res://scripts/menu/settings.gd")
const TestEnv := preload("res://tests/test_env.gd")

var _fails := 0


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("geometry-detail-test")
	Settings.load_settings()
	var arg := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--geometry-detail="):
			arg = a.get_slice("=", 1)
	var levels := {"full": 0, "balanced": 1, "light": 2}

	if arg == "":
		_check(Settings.geometry_detail() == 0, "Full by default (%d)" % Settings.geometry_detail())
	Settings.apply_preset("low")
	_check(str(Settings.get_value("graphics", "geometry_detail")) == "light", "the Low preset sets Light")
	_check(Settings.preset_now() == "low", "Low reads back as Low (%s)" % Settings.preset_now())
	Settings.apply_preset("medium")
	_check(str(Settings.get_value("graphics", "geometry_detail")) == "balanced", "the Medium preset sets Balanced")
	if arg == "":
		_check(Settings.geometry_detail() == 1, "Medium: Balanced in use")
	else:
		_check(Settings.geometry_detail() == int(levels.get(arg, 0)), "--geometry-detail=%s wins over the setting" % arg)
	Settings.apply_preset("high")
	_check(str(Settings.get_value("graphics", "geometry_detail")) == "full", "the High preset sets Full")
	Settings.set_value("graphics", "geometry_detail", "light")
	_check(Settings.preset_now() == "custom", "High with Light reads as Custom")

	# A file from before the setting (no geometry_detail in it) keeps its preset.
	Settings.apply_preset("medium")
	var cfg := ConfigFile.new()
	cfg.load(Settings.path)
	cfg.erase_section_key("graphics", "geometry_detail")
	cfg.save(Settings.path)
	Settings._loaded = false
	Settings.load_settings()
	_check(Settings.preset_now() == "medium", "an older Medium file stays Medium (%s)" % Settings.preset_now())
	if arg == "":
		_check(Settings.geometry_detail() == 0, "an older file keeps Full (as before)")

	# Recommended.
	_check(Settings.recommended_geometry_detail("NVIDIA GeForce RTX 4080", "high") == "full", "a big desktop GPU: Full")
	_check(Settings.recommended_geometry_detail("NVIDIA GeForce RTX 3060 Laptop GPU", "high") == "balanced", "a laptop GPU: Balanced")
	_check(Settings.recommended_geometry_detail("NVIDIA GeForce GTX 1060", "high") == "balanced", "a GTX 10: Balanced")
	_check(Settings.recommended_geometry_detail("Intel(R) UHD Graphics 620", "medium") == "balanced", "integrated: Balanced")
	_check(Settings.recommended_geometry_detail("NVIDIA GeForce RTX 4080", "high", 16.0) == "balanced", "GPU p90 over 15 ms: Balanced")
	_check(Settings.recommended_geometry_detail("NVIDIA GeForce RTX 4080", "high", 12.0) == "full", "GPU p90 under 15 ms: Full")
	_check(Settings.recommended_geometry_detail("NVIDIA GeForce RTX 3060 Laptop GPU", "low") == "light", "never more than the Low preset's Light")
	# Which adapters are light (review: GTX 6xx/7xx and GT cards were missed, "intel" caught Arc discrete
	# cards, a plain "radeon" was loose).
	var light := ["NVIDIA GeForce GTX 670", "NVIDIA GeForce GTX 760", "NVIDIA GeForce GTX 1660 SUPER", "NVIDIA GeForce GT 1030",
		"NVIDIA GeForce GT 730", "NVIDIA GeForce RTX 2060 with Max-Q Design", "Intel(R) UHD Graphics 620",
		"Intel(R) Iris(R) Xe Graphics", "Intel(R) HD Graphics 4600", "Intel(R) Arc(TM) Graphics", "AMD Radeon(TM) Graphics",
		"AMD Radeon(TM) Vega 8 Graphics", "AMD Radeon 780M Graphics", "AMD Radeon R9 200 Series", "AMD Radeon HD 7900 Series",
		"llvmpipe (LLVM 15.0.7, 256 bits)", "Microsoft Basic Render Driver"]
	var not_light := ["NVIDIA GeForce RTX 4080", "NVIDIA GeForce RTX 3060", "Intel(R) Arc(TM) A770 Graphics",
		"Intel(R) Arc(TM) B580 Graphics", "AMD Radeon RX 7900 XTX", "AMD Radeon RX 6600", "Radeon RX 580 Series"]
	for g in light:
		_check(Settings.light_gpu(g), "light: %s" % g)
	for g in not_light:
		_check(not Settings.light_gpu(g), "not light: %s" % g)

	print("GEOMETRY DETAIL FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
