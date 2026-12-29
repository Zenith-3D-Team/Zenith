extends SceneTree
## Unit test for base-game GPU MachinePlumes, PlumeStyle (api.fx backend),
## ramp-up, fizzle-out wind-down, immediate drill dust stop, and exact machine styles.
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/machine_plumes_test.gd

const MachinePlumes := preload("res://scripts/fx/machine_plumes.gd")
const PlumeStyle := preload("res://scripts/fx/plume_style.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const CharacterAnim := preload("res://scripts/player/character_anim.gd")
const CharacterPose := preload("res://scripts/player/character_pose.gd")
const Settings := preload("res://scripts/menu/settings.gd")

var _fails := 0


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


class MockRec extends RefCounted:
	var unit := 0
	var proto_id := 0
	var pos := Vector2.ZERO
	var dir := 0
	var extra := {}


class MockAnimator extends RefCounted:
	var arm_working := {}


class MockChunk extends RefCounted:
	var entities := {}


class MockWorld extends RefCounted:
	var protos: ProtoDB = ProtoDB.new()
	var entities := {}
	var working := {}
	var chunks := {}
	var animator := MockAnimator.new()

	func working_near(_at: Vector2, _radius: float) -> Array:
		return working.keys()

	func tile_at(_x: int, _y: int) -> int:
		return 0


func _add_proto(w: MockWorld, id: int, p_name: String, p_type: String) -> void:
	var p := ProtoDB.EntityProto.new()
	p.id = id
	p.name = p_name
	p.type = p_type
	w.protos.entities[id] = p


func _add_entity(w: MockWorld, unit: int, proto_id: int, pos: Vector2, dir: int = 0) -> MockRec:
	var r := MockRec.new()
	r.unit = unit
	r.proto_id = proto_id
	r.pos = pos
	r.dir = dir
	w.entities[unit] = r
	var c := Vector2i(floori(pos.x / 32.0), floori(pos.y / 32.0))
	if not w.chunks.has(c):
		w.chunks[c] = MockChunk.new()
	(w.chunks[c] as MockChunk).entities[unit] = r
	return r


## A step and the rest of the scan it started: the client works on a scan a slice a frame (SCAN_BUDGET_USEC), so on
## a busy PC one step may end with emitters not yet looked at. The further steps pass no time.
func _step(plumes: MachinePlumes, w: MockWorld, dt: float) -> void:
	plumes.step(w, Vector2.ZERO, dt)
	for i in 10000:
		if not plumes._sc_active:
			return
		_step(plumes, w, 0.0)
	_check(false, "a machine scan ends")


func _step_for(plumes: MachinePlumes, w: MockWorld, total_sec: float, step_dt: float = 0.05) -> void:
	var t := 0.0
	while t < total_sec - 0.0001:
		var dt := minf(step_dt, total_sec - t)
		_step(plumes, w, dt)
		t += dt


func _initialize() -> void:
	MachinePlumes.SmokeStore.enabled = false  # (the client's own table: --smoke-data=old; the prototypes' smoke is smoke_source_test.gd's)
	# 0. On by default (owner: new features on in 0.3.2): a new settings file draws the GPU plumes; the setting off
	# keeps the old smoke (no --machine-plumes switch in this run).
	_check(Settings.DEFAULTS["graphics"]["smoke_plumes"] == true, "smoke_plumes is on in a new settings file")
	PlumeStyle.clear()
	MachinePlumes._setting_read = true
	MachinePlumes._setting_on = false
	MachinePlumes.refresh_enabled()
	_check(not MachinePlumes.enabled, "plumes off with the setting off")
	var off_node := MachinePlumes.new()
	_check(not off_node.is_on(), "is_on() false with the plumes off")
	off_node.free()
	MachinePlumes._setting_on = true
	_check(MachinePlumes.refresh_enabled() and MachinePlumes.enabled, "plumes on with the setting on")
	MachinePlumes._setting_on = false
	MachinePlumes.refresh_enabled()
	PlumeStyle.set_plumes("test-addon", {"height_scale": 1.5})
	MachinePlumes.refresh_enabled()
	_check(MachinePlumes.enabled, "an add-on's api.fx style turns the plumes on")
	PlumeStyle.clear()
	MachinePlumes.refresh_enabled()
	_check(not MachinePlumes.enabled, "and off again when it clears")
	MachinePlumes.enabled = true  # the rest tests the plumes themselves

	# 1. Profile checks: steam vs coal soot vs drill dust & exact vents
	var p_boiler := MachinePlumes.profile_for("boiler", "boiler")
	var p_boiler_s: Dictionary = p_boiler["smoke"]
	_check(absf(float(p_boiler_s.get("style", -1.0)) - MachinePlumes.STYLE_DARK_COAL) < 0.01,
		"boiler emits DARK_COAL smoke")
	var b_offs: Array = p_boiler_s.get("offsets", [])
	_check(b_offs.size() == 1 and (b_offs[0] as Vector2).is_equal_approx(Vector2(-1.09, -0.63)),
		"boiler vent matches smoke stack pipe (-1.09, -0.63)")

	var p_hx := MachinePlumes.profile_for("heat-exchanger", "boiler")
	var p_hx_s: Dictionary = p_hx["smoke"]
	_check(absf(float(p_hx_s.get("style", -1.0)) - MachinePlumes.STYLE_WHITE_STEAM) < 0.01,
		"heat-exchanger emits WHITE_STEAM (not dark smoke)")
	var hx_offs: Array = p_hx_s.get("offsets", [])
	_check(hx_offs.size() == 1 and (hx_offs[0] as Vector2).is_equal_approx(Vector2(0.0, -0.28)),
		"heat-exchanger vent matches stack pipe (0.0, -0.28)")

	var p_turb := MachinePlumes.profile_for("steam-turbine", "generator")
	_check(absf(float((p_turb["smoke"] as Dictionary).get("style", -1.0)) - MachinePlumes.STYLE_WHITE_STEAM) < 0.01,
		"steam-turbine emits WHITE_STEAM")

	var p_eng := MachinePlumes.profile_for("steam-engine", "generator")
	var p_eng_s: Dictionary = p_eng["smoke"]
	_check(absf(float(p_eng_s.get("style", -1.0)) - MachinePlumes.STYLE_WHITE_STEAM) < 0.01,
		"steam-engine emits WHITE_STEAM")
	_check((p_eng_s.get("offsets", []) as Array).size() == 3,
		"steam-engine emits from all 3 circular cylinder caps")

	var p_ins := MachinePlumes.profile_for("burner-inserter", "inserter")
	var p_ins_s: Dictionary = p_ins["smoke"]
	_check(absf(float(p_ins_s.get("style", -1.0)) - MachinePlumes.STYLE_DARK_COAL) < 0.01,
		"burner-inserter emits DARK_COAL smoke")
	_check(float(p_ins_s.get("r0", 1.0)) < float(p_boiler_s.get("r0", 0.0)),
		"burner-inserter plume is smaller than boiler plume")

	var p_bdrill := MachinePlumes.profile_for("burner-mining-drill", "mining-drill")
	_check(absf(float((p_bdrill["smoke"] as Dictionary).get("style", -1.0)) - MachinePlumes.STYLE_DARK_COAL) < 0.01,
		"burner-mining-drill emits DARK_COAL smoke")
	_check(not (p_bdrill["dust"] as Dictionary).is_empty(),
		"burner-mining-drill also emits ground dust")

	var p_edrill := MachinePlumes.profile_for("electric-mining-drill", "mining-drill")
	var p_big := MachinePlumes.profile_for("big-mining-drill", "mining-drill")
	_check((p_edrill["smoke"] as Dictionary).is_empty() and not (p_edrill["dust"] as Dictionary).is_empty(),
		"electric-mining-drill emits ground dust only in base game")
	_check(not (p_big["dust"] as Dictionary).is_empty(),
		"big-mining-drill emits ground dust")
	_check(float((p_big["dust"] as Dictionary).get("spread", 0.0)) > float((p_edrill["dust"] as Dictionary).get("spread", 0.0)),
		"big-mining-drill dust footprint wider than electric-mining-drill")

	# 2. PlumeStyle API override & clear
	PlumeStyle.clear()
	var rev0 := PlumeStyle.revision
	_check(PlumeStyle.set_plumes("test-addon", {"height_scale": 2.2, "steam_tint": Color(0.95, 0.96, 0.98)}),
		"PlumeStyle.set_plumes succeeds")
	_check(PlumeStyle.active and PlumeStyle.revision > rev0, "PlumeStyle becomes active and bumps revision")
	_check(absf(float(PlumeStyle.current().get("height_scale", 0.0)) - 2.2) < 0.01, "PlumeStyle stores sanitized spec")
	PlumeStyle.clear("other-addon")
	_check(PlumeStyle.active, "PlumeStyle.clear ignores non-owner")
	PlumeStyle.clear("test-addon")
	_check(not PlumeStyle.active and PlumeStyle.current().is_empty(), "PlumeStyle.clear by owner clears override")

	# 3. Simulation test: ramp-up, wind-down fizzle-out, and immediate drill dust stop
	var w := MockWorld.new()
	w.protos.tile_names = PackedStringArray(["dirt-1"])
	w.protos.tile_colors = PackedColorArray([Color(0.45, 0.35, 0.25)])
	_add_proto(w, 1, "boiler", "boiler")
	_add_proto(w, 2, "electric-mining-drill", "mining-drill")
	_add_proto(w, 3, "big-mining-drill", "mining-drill")
	_add_proto(w, 4, "burner-mining-drill", "mining-drill")
	_add_proto(w, 5, "burner-inserter", "inserter")

	_add_entity(w, 101, 1, Vector2(4.0, 4.0), 0)
	w.working[101] = 1

	var plumes := MachinePlumes.new()
	root.add_child(plumes)
	_step(plumes, w, 0.05)

	var st1 := plumes.status_counts()
	_check(int(st1["active"]) == 1, "boiler becomes active smoke emitter on first scan")
	var boiler_em: Variant = plumes._emitters.get("s:101")
	_check(boiler_em != null and float(boiler_em.activity) < 0.30,
		"new active boiler starts with low ramp activity (< 0.30) instead of popping full stack")

	_step_for(plumes, w, 1.5)
	_check(float(boiler_em.activity) > 0.95, "boiler activity ramps smoothly up to ~1.0 over ramp_up_sec")
	var puffs_before_stop := int(plumes.status_counts()["puffs_emitted"])
	_check(puffs_before_stop > 3, "boiler emits rising puffs into ring buffer while running (%d emitted)" % puffs_before_stop)

	# Verify strictly non-decreasing birth_times on emitted ring buffer slots
	var last_bt := -1.0
	var monotonic := true
	for idx in mini(puffs_before_stop, 64):
		var bt := float(plumes._slot_cus[idx].r)
		if bt < last_bt - 0.0001:
			monotonic = false
			break
		last_bt = bt
	_check(monotonic and last_bt > 0.5, "emitted ring-buffer puffs carry strictly advancing birth_times")

	# Turn boiler OFF: emitter stays alive during wind-down fizzle, then clears once activity -> 0
	w.working.erase(101)
	_step_for(plumes, w, 0.45)  # crosses SCAN_INTERVAL (0.35s) + begins wind-down
	var st_wind := plumes.status_counts()
	_check(int(st_wind["winding_down"]) == 1 and int(st_wind["active"]) == 0,
		"stopped boiler enters winding_down fizzle state instead of vanishing instantly")
	var act_mid := float(boiler_em.activity)
	_check(act_mid > 0.1 and act_mid < 0.99, "winding-down boiler activity decays smoothly (%f)" % act_mid)
	var puffs_during_wind := int(st_wind["puffs_emitted"])

	_step_for(plumes, w, 2.2)
	var st_after := plumes.status_counts()
	_check(int(st_after["puffs_emitted"]) >= puffs_during_wind and int(st_after["emitters"]) == 0,
		"boiler emits final fizzling puffs then retires emitter after wind-down")
	_check(float(plumes._slot_cus[0].r) >= 0.0,
		"already-emitted puffs stay live in GPU ring buffer after emitter retires")

	# 4. Burner mining drill dual smoke+dust + Electric & Big drill immediate dust stop
	plumes.clear()
	w.working.clear()
	_add_entity(w, 201, 2, Vector2(-6.0, 2.0), 0)
	_add_entity(w, 202, 3, Vector2(8.0, 2.0), 0)
	_add_entity(w, 203, 4, Vector2(0.0, 6.0), 0)
	_add_entity(w, 204, 5, Vector2(-2.0, -4.0), 0)
	w.working[201] = 1
	w.working[202] = 1
	w.working[203] = 1
	w.animator.arm_working[204] = 1

	_step(plumes, w, 0.4)
	_check(plumes._emitters.has("d:201"), "electric-mining-drill registers ground dust emitter")
	_check(plumes._emitters.has("d:202"), "big-mining-drill registers ground dust emitter")
	_check(plumes._emitters.has("s:203") and plumes._emitters.has("d:203"),
		"burner-mining-drill registers BOTH dark smoke and ground dust emitters")
	_check(plumes._emitters.has("s:204"), "moving burner-inserter registers dark smoke emitter")

	# Stop all drills & burner inserter
	w.working.clear()
	w.animator.arm_working.clear()
	_step_for(plumes, w, 0.45)
	_check(not plumes._emitters.has("d:201") and not plumes._emitters.has("d:202") and not plumes._emitters.has("d:203"),
		"drill ground dust stops emitting immediately when drills stop")
	_check(plumes._emitters.has("s:203") and plumes._emitters.has("s:204"),
		"burner drill and burner inserter coal smoke still wind down smoothly on stop")

	# 5. Muzzle smoke on weapons & turrets
	var before_muzzle := int(plumes.status_counts()["puffs_emitted"])
	plumes.emit_muzzle_smoke(Vector3(1.0, 1.1, 2.0), Vector3.FORWARD, 0.55, 2)
	var after_muzzle := int(plumes.status_counts()["puffs_emitted"])
	_check(after_muzzle == before_muzzle + 2, "emit_muzzle_smoke emits requested puffs into ring buffer")
	var last_slot := (plumes._write_cursor - 1 + plumes._cap) % plumes._cap
	var m_life := float(plumes._slot_xf[last_slot].basis.x.z)
	var m_alpha := float(plumes._slot_col[last_slot].a)
	_check(m_life > 0.2 and m_life < 1.0, "muzzle smoke dissipates quickly (life=%.2fs)" % m_life)
	_check(m_alpha > 0.1 and m_alpha <= 0.55, "muzzle smoke is subtle (alpha=%.2f)" % m_alpha)

	var f_coal: Dictionary = MachinePlumes.fuel_exhaust_spec("coal")
	var f_solid: Dictionary = MachinePlumes.fuel_exhaust_spec("solid-fuel")
	var f_nuke: Dictionary = MachinePlumes.fuel_exhaust_spec("nuclear-fuel")
	_check(float(f_coal["rate"]) > float(f_solid["rate"]) and float(f_solid["rate"]) > float(f_nuke["rate"]),
		"fuel exhaust rate scales from coal > solid-fuel > nuclear-fuel")
	_check(float(f_coal["alpha"]) > float(f_solid["alpha"]) and float(f_solid["alpha"]) > float(f_nuke["alpha"]),
		"fuel exhaust darkness/alpha scales from coal > solid-fuel > nuclear-fuel")
	_check(bool(MachinePlumes.SMOKE_PROFILES["steel-furnace"].get("auto_tip", false)), "steel-furnace uses stack auto_tip")
	_check(bool(MachinePlumes.SMOKE_PROFILES["oil-refinery"].get("auto_tip", false)), "oil-refinery uses stack auto_tip")
	_check(bool(MachinePlumes.SMOKE_PROFILES["chemical-plant"].get("auto_tip", false)), "chemical-plant uses stack auto_tip")
	_check(float(MachinePlumes.SMOKE_PROFILES["boiler"]["vy"]) < 0.7, "boiler smoke climbs at natural slower speed")

	var before_veh := int(plumes.status_counts()["puffs_emitted"])
	plumes.emit_vehicle_exhaust("car", Vector3(0.0, 0.0, 0.0), 0.0, 6.0, "coal")
	_check(int(plumes.status_counts()["puffs_emitted"]) == before_veh + 1, "emit_vehicle_exhaust emits into ring buffer")

	var before_mine := int(plumes.status_counts()["puffs_emitted"])
	plumes.emit_mine_dust(Vector3(2.0, 0.12, 3.0), Color(0.55, 0.50, 0.44, 0.46), 2)
	_check(int(plumes.status_counts()["puffs_emitted"]) == before_mine + 2, "emit_mine_dust emits small dust puffs into ring buffer")
	var mine_slot := (plumes._write_cursor - 1 + plumes._cap) % plumes._cap
	var md_life := float(plumes._slot_xf[mine_slot].basis.x.z)
	_check(md_life >= 0.4 and md_life <= 1.1, "emit_mine_dust puffs settle quickly (life=%.2fs)" % md_life)

	var anim := CharacterAnim.new()
	var pose := CharacterPose.new()
	anim.mining = true
	var saw_strike := false
	for _s in 25:
		anim.step(pose, 0.03, 0.0)
		if anim.mine_strike_hit:
			saw_strike = true
			anim.mine_strike_hit = false
			break
	_check(saw_strike, "CharacterAnim sets mine_strike_hit when mining swing crosses MINE_STRIKE")

	plumes.clear()
	var t_now: float = plumes._sim_time
	plumes._write_slot(Transform3D(Vector3(0.3, 1.0, 5.0), Vector3.ZERO, Vector3.ZERO, Vector3(0.0, 1.0, -5.0)), Color(1, 1, 1, 0.8), Color(t_now, 0, 0, 0), 5.0)
	plumes._write_slot(Transform3D(Vector3(0.3, 1.0, 5.0), Vector3.ZERO, Vector3.ZERO, Vector3(0.0, 1.0, -25.0)), Color(0, 0, 0, 0.8), Color(t_now, 0, 0, 0), 5.0)
	var order: PackedInt32Array = plumes._depth_sort_with_camera(Vector3.ZERO, Vector3.FORWARD)
	var first_z := plumes._slot_xf[order[0]].origin.z if order.size() >= 2 else 0.0
	var second_z := plumes._slot_xf[order[1]].origin.z if order.size() >= 2 else 0.0
	_check(order.size() == 2 and plumes._mm.visible_instance_count == 2 and first_z < second_z,
		"depth sort puts farther puff before closer puff (z=%.1f before %.1f)" % [first_z, second_z])

	# Close spacing (2.0 tiles apart across a 120-tile span) + wind drift sorting
	plumes.clear()
	plumes._sim_time = 10.0
	t_now = plumes._sim_time
	plumes._write_slot(Transform3D(Vector3(0.3, 1.0, 8.0), Vector3.ZERO, Vector3.ZERO, Vector3(0.0, 1.0, -10.0)), Color(1, 1, 1, 0.8), Color(t_now, 0.66, 0, 0), 8.0)
	plumes._write_slot(Transform3D(Vector3(0.3, 1.0, 8.0), Vector3.ZERO, Vector3.ZERO, Vector3(0.0, 1.0, -12.0)), Color(0, 0, 0, 0.8), Color(t_now, 0.0, 0, 0), 8.0)
	plumes._write_slot(Transform3D(Vector3(0.3, 1.0, 8.0), Vector3.ZERO, Vector3.ZERO, Vector3(0.0, 1.0, -130.0)), Color(0, 0, 0, 0.8), Color(t_now, 0.0, 0, 0), 8.0)
	# Puff born behind at -16 but drifted forward (+Z) by 8 tiles over 4s -> now at -8 (in front of -10)
	plumes._write_slot(Transform3D(Vector3(0.3, 1.0, 8.0), Vector3(0.0, 0.4, 2.0), Vector3.ZERO, Vector3(0.0, 1.0, -16.0)), Color(1, 1, 1, 0.8), Color(t_now - 4.0, 0.66, 0, 0), 8.0)
	var order2: PackedInt32Array = plumes._depth_sort_with_camera(Vector3.ZERO, Vector3.FORWARD)
	var expected_order := PackedInt32Array([2, 1, 0, 3])
	_check(order2 == expected_order, "512-bucket drifted sort separates 2-tile spacing across 120 tiles (got %s)" % [order2])

	# The setting is read again after the smoke node left the tree (changed in the main menu, nobody listening), and
	# the smog settings are taken up under an add-on's plume style.
	PlumeStyle.clear()
	var gone := MachinePlumes.new()
	root.add_child(gone)
	gone._exit_tree()  # (the deferred tree of -s tests)
	_check(not MachinePlumes._setting_read, "the smoke setting is read again in the next game")
	gone.free()
	PlumeStyle.set_plumes("test-addon", {"height_scale": 1.2})
	var styled := MachinePlumes.new()
	styled._sync_style_if_needed()
	Settings.set_value("graphics", "smog", 0.7, false)
	styled._on_setting("graphics", "smog")
	styled._sync_style_if_needed()
	_check(is_equal_approx(styled._cfg_smog_level, 0.7), "smog set while an add-on styles the smoke (%.2f)" % styled._cfg_smog_level)
	styled.free()
	PlumeStyle.clear()

	# After hours of play a puff's birth is still small enough for a half float (Compatibility's custom data).
	var long := MachinePlumes.new()
	root.add_child(long)
	long._ensure_mesh()
	long._sim_time = 9000.0
	long._write_slot(Transform3D(Vector3(0.3, 1.0, 5.0), Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Color(1, 1, 1, 0.8), Color(8999.0, 0, 0, 0), 5.0)
	long.step(MockWorld.new(), Vector2.ZERO, 0.25)
	var born := float(long._slot_buf[16])
	_check(born >= 0.0 and born < 128.0, "a puff's birth stays small after 9000 s (%.2f)" % born)
	_check(is_equal_approx(long._sim_time - born, 1.25) and is_equal_approx(long._slot_cus[0].r, born),
		"and its age is what it was (%.2f s)" % (long._sim_time - born))
	long.free()

	# Nothing is looked for while the smoke amount is 0, and nothing is done at all on a platform.
	PlumeStyle.clear()
	Settings.set_value("graphics", "smoke_amount", 0.0, false)
	var idle := MachinePlumes.new()
	root.add_child(idle)
	var iw := MockWorld.new()
	_add_proto(iw, 1, "burner-mining-drill", "mining-drill")
	_add_entity(iw, 5, 1, Vector2(2.0, 2.0))
	iw.working[5] = 1
	_step_for(idle, iw, 1.0)
	_check(idle._emitters.is_empty(), "smoke amount 0: no emitters (%d)" % idle._emitters.size())
	Settings.set_value("graphics", "smoke_amount", 1.0, false)
	idle._on_setting("graphics", "smoke_amount")
	_step_for(idle, iw, 1.0)
	_check(not idle._emitters.is_empty(), "back at 1: they smoke again")
	idle.in_space = true
	idle._mat.set_shader_parameter("sim_time", -5.0)
	_step(idle, iw, 0.1)
	_check(float(idle._mat.get_shader_parameter("sim_time")) == -5.0, "on a platform nothing is set")
	idle.free()

	_recipe_tint()

	print("MACHINE PLUMES FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)


## Chemical plants on different recipes smoke in the recipe's colours, by the game's list (`looks`).
func _recipe_tint() -> void:
	PlumeStyle.clear()
	var was: Dictionary = MachinePlumes.ModGraphics.looks
	MachinePlumes.ModGraphics.looks = {
		"vt": {"chemical-plant": [["__base__/liquid.png", 1, 0], ["__base__/chemical-plant-smoke-outer.png", 3, 0]]},
		"rt": {"sulfuric-acid": 1.0, "lubricant": 2.0},
		"tl": {"1": ["000000ff", null, "ffff00ff", null], "2": ["000000ff", null, "00ff00ff", null]},
	}
	var w := MockWorld.new()
	_add_proto(w, 1, "chemical-plant", "assembling-machine")
	var recipes := ["sulfuric-acid", "lubricant", "unlisted"]
	for i in recipes.size():
		_add_entity(w, 301 + i, 1, Vector2(4.0 * i, 0.0)).extra = {"ai": ["recipe", recipes[i]]}
		w.working[301 + i] = 1
	var plumes := MachinePlumes.new()
	root.add_child(plumes)
	_step_for(plumes, w, 1.0)
	var acid: Variant = plumes._emitters.get("s:301")
	var lube: Variant = plumes._emitters.get("s:302")
	var other: Variant = plumes._emitters.get("s:303")
	_check(acid != null and lube != null and other != null, "three chemical plants smoke")
	if acid != null and lube != null and other != null:
		_check(Color(acid.tint.r, acid.tint.g, acid.tint.b).is_equal_approx(Color(1, 1, 0)), "sulfuric acid: its own colour")
		_check(Color(lube.tint.r, lube.tint.g, lube.tint.b).is_equal_approx(Color(0, 1, 0)), "lubricant: another colour")
		_check(acid.style_kind == MachinePlumes.STYLE_TINTED, "drawn in the puff's own colour")
		_check(other.style_kind == MachinePlumes.STYLE_INDUSTRIAL_SMOKE, "a recipe without a tint smokes grey")
	plumes.free()
	MachinePlumes.ModGraphics.looks = was
