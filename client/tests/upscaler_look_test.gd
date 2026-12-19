extends SceneTree
## perf/p3a: AMD FSR 3.1/4.1 and DLSS draw in the engine's custom scaling mode (6); the pre-upscale anti-aliasing
## choices treat it like FSR 2.2 (`--upscaler-look-fix`, off = as before: only FSR 2.2).
##   godot --headless --audio-driver Dummy --path client -s res://tests/upscaler_look_test.gd

const Settings := preload("res://scripts/menu/settings.gd")

var failures := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		failures += 1
		print("FAIL: ", what)


func _init() -> void:
	var fsr2 := int(Viewport.SCALING_3D_MODE_FSR2)
	var custom := 6
	Settings.upscaler_look_fix = true
	check(Settings.temporal_mode_value(fsr2), "FSR 2.2 is temporal")
	check(Settings.temporal_mode_value(custom), "custom mode (FSR 3.1/4.1, DLSS) is temporal with the fix")
	check(not Settings.temporal_mode_value(int(Viewport.SCALING_3D_MODE_BILINEAR)), "bilinear is not")
	check(not Settings.temporal_mode_value(int(Viewport.SCALING_3D_MODE_FSR)), "FSR 1 is not")
	check(Settings.look_pre_aa_for(null) == 0.0, "no viewport, no pre-AA")
	Settings.upscaler_look_fix = false
	check(Settings.temporal_mode_value(fsr2), "off: FSR 2.2 still temporal")
	check(not Settings.temporal_mode_value(custom), "off: custom mode as before (not temporal)")
	check(not Settings.dlss_drawing(null), "off: no DLSS reactive skip")
	# Pre-AA on a real viewport in the standard modes, unchanged by the switch.
	var vp := SubViewport.new()
	vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
	Settings.upscaler_look_fix = true
	check(Settings.look_pre_aa_for(vp) == 1.0, "FXAA, no upscaler: pre-AA 1.0 as before")
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR2
	check(Settings.look_pre_aa_for(vp) == 0.0, "FSR 2.2: no pre-AA")
	# The custom mode on a real viewport (what AMD FSR 3.1/4.1 and DLSS set): no pre-AA, SMAA/TAA cleared.
	vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_SMAA
	vp.scaling_3d_mode = custom as Viewport.Scaling3DMode
	if int(vp.scaling_3d_mode) == custom:
		check(Settings.look_pre_aa_for(vp) == 0.0, "custom mode: no pre-AA")
		Settings.follow_taa(vp)
		check(vp.screen_space_aa == Viewport.SCREEN_SPACE_AA_DISABLED and not vp.use_taa, "custom mode: follow_taa clears SMAA and TAA")
		Settings.upscaler_look_fix = false
		vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
		check(Settings.look_pre_aa_for(vp) == 1.0, "custom mode, fix off: pre-AA as before")
		Settings.upscaler_look_fix = true
	else:
		print("upscaler_look_test: this engine has no custom scaling mode, real-viewport custom checks skipped")
	vp.free()
	print("upscaler_look_test: %s" % ("PASS" if failures == 0 else "%d failures" % failures))
	quit(1 if failures > 0 else 0)
