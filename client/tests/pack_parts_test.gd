extends SceneTree
## Pack motion rules on real AnimPart materials, native state and preview events.
## godot --headless --path client -s res://tests/pack_parts_test.gd

const Anim := preload("res://scripts/world/anim.gd")
const Library := preload("res://scripts/world/model_library.gd")
const Movers := preload("res://scripts/world/movers.gd")
const Preview := preload("res://scripts/ui/factorio/preview_anim.gd")
const TestEnv := preload("res://tests/test_env.gd")
const MaterialShader := preload("res://shaders/factorio_material.gdshader")
var checks := 0
var failures := 0


func _initialize() -> void:
	TestEnv.isolate("pack-parts")
	_run.call_deferred()


func _run() -> void:
	var cycles := Library.CYCLES.duplicate(true)
	var doors := Library.HATCHES.duplicate(true)
	_timing()
	_bounds()
	_skin()
	_clocks()
	_hatches()
	_preview()
	_check(cycles == Library.CYCLES and doors == Library.HATCHES, "shared presets untouched")
	print("pack_parts_test: %d checks, %d failures" % [checks, failures])
	TestEnv.clean()
	quit(1 if failures else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		printerr("FAIL: ", what)


## Pass manifest data through the real whitelist and node-name resolver.
func _part(node: String, settings: Dictionary = {}, model := "fixture") -> Library.AnimPart:
	var part := Library._new_part("anim_" + node, Transform3D.IDENTITY)
	part.model = model
	var profiles := Library.ModelPacks.Motion.parse({model:{"parts":{part.node_name:settings}}})
	Library._apply_motion(part, profiles.get(model, {}))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var material := ShaderMaterial.new()
	material.shader = MaterialShader
	mesh.surface_set_material(0, material)
	part.mesh = mesh
	if part.kind == "baked":
		var tex := ImageTexture.create_from_image(Image.create(1, 1, false, Image.FORMAT_RGBAF))
		part.bake = {"tex":tex, "frames":12, "duration":3.0}
	return part


func _param(part: Library.AnimPart, key: String) -> Variant:
	return (part.mesh.surface_get_material(0) as ShaderMaterial).get_shader_parameter(key)


func _timing() -> void:
	var fan := _part("fan_silo")
	Anim.setup_part(fan)
	_check(fan.motion == Anim.MOTION_CYCLE and is_equal_approx(fan.rate, 1.0 / 1.33), "built-in fan")
	var reversed := _part("spin_drill", {"period":2.0, "speed":-3.0, "phase":0.125})
	Anim.setup_part(reversed)
	Anim.setup_part(reversed)
	_check(reversed.motion == Anim.MOTION_SPIN and reversed.rate == 1.5 and reversed.phase == 0.125,
		"reverse spin keeps phase and applies speed once")
	var stalled := _part("fan_silo", {"speed":0.0})
	Anim.setup_part(stalled)
	_check(stalled.rate == 0.0 and _param(stalled, "anim_rate") == 0.0, "zero speed freezes")
	var custom := _part("still", {"mode":"cycle", "period":4.0, "wave":"spin"})
	Anim.setup_part(custom)
	_check(custom.motion == Anim.MOTION_CYCLE and _param(custom, "anim_wave") == 2 \
		and is_equal_approx(_param(custom, "anim_amount"), TAU), "new cyclic part with a full turn")
	var replace := _part("fan_silo", {"mode":"spin", "period":5.0})
	Anim.setup_part(replace)
	_check(replace.motion == Anim.MOTION_SPIN and is_equal_approx(replace.rate, -0.2), "replace preset")
	var rotary := _part("lift_silo", {"mode":"spin"})
	Anim.setup_part(rotary)
	_check(rotary.slide == Vector3.ZERO and _param(rotary, "anim_slide") == Vector3.ZERO,
		"spinning a part clears its built-in slide")
	var disabled := _part("door_silo_e", {"mode":"still"})
	Anim.setup_part(disabled)
	_check(disabled.motion == Anim.MOTION_NONE, "disabled door stops watching nearby movers")
	var lit := _part("lit_charge", {"flicker":false})
	Anim.setup_part(lit)
	_check(lit.motion == Anim.MOTION_LIT and _param(lit, "anim_flicker") == false, "lamp keeps state")
	var rigid := _part("gate_door", {"mode":"baked"})
	Anim.setup_part(rigid)
	_check(rigid.motion == Anim.MOTION_LINEAR, "skin wildcard cannot detach a rigid gate")
	var former_light := _part("lit_green", {"mode":"spin", "axis":[0.0, 0.0, 2.0]})
	Anim.setup_part(former_light)
	_check(not former_light.lit and former_light.motion == Anim.MOTION_SPIN \
		and _param(former_light, "anim_axis") == Vector3.BACK, "spin replaces lit role and normalizes axis")
	var disabled_fan := _part("fan_silo", {"enabled":false})
	Anim.setup_part(disabled_fan)
	_check(disabled_fan.motion == Anim.MOTION_NONE, "enabled=false bypasses fan animation")


func _bounds() -> void:
	var slide := _part("arm", {"mode":"cycle", "slide":[2, -1, 0], "angle":-3.0, "wave":"swing"})
	Anim.setup_part(slide)
	var box := (slide.mesh as ArrayMesh).custom_aabb
	_check(box.has_point(Vector3(-6, 3, 0)) and box.has_point(Vector3(7, -3, 0)), "negative swing bounds")
	var sweep := _part("boom", {"mode":"cycle", "pivot":[20, 0, 6], "angle":-TAU * 16.0, "wave":"spin"})
	_check(sweep.pivot.origin == Vector3(20, 0, 6), "override pivot in model coordinates")
	var rest := sweep.mesh.get_aabb()
	Anim.setup_part(sweep)
	box = (sweep.mesh as ArrayMesh).custom_aabb
	var inside := true
	for i in 720:
		var xf := sweep.turned(TAU * i / 720.0)
		for corner in 8:
			inside = inside and box.has_point(xf * rest.get_endpoint(corner))
	_check(inside, "offset pivot, long radius and multi-turn sweep stay in bounds")


func _skin() -> void:
	var clip := _part("baked", {"speed":-2.0, "phase":0.5})
	Anim.setup_part(clip)
	_check(clip.motion == Anim.MOTION_BAKED and is_equal_approx(clip.rate, -2.0 / 3.0) \
		and clip.phase == 0.5 and _param(clip, "bake_tex") == clip.bake.tex, "retime baked skin")
	var frozen := _part("baked", {"mode":"still", "phase":0.5, "scatter":true})
	Anim.setup_part(frozen)
	_check(frozen.motion == Anim.MOTION_BAKED and frozen.rate == 0.0 and frozen.phase == 0.0,
		"stopped skin keeps bone transforms at frame zero")
	var gate := _part("baked", {"time":0.4, "open":0.8}, "gate")
	Anim.setup_part(gate)
	_check(gate.motion == Anim.MOTION_BAKED_LINEAR and gate.rate == 2.0 and gate.phase == 0.8,
		"gate plays partial clip in configured time")
	var preserve := _part("baked", {"mode":"spin"}, "gate")
	Anim.setup_part(preserve)
	_check(preserve.motion == Anim.MOTION_BAKED_LINEAR, "rigid wildcard cannot detach a skinned gate")


func _instance(part: Library.AnimPart) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = part.mesh
	mm.instance_count = 1
	mm.set_instance_transform(0, Transform3D.IDENTITY)
	return mm


func _place(anim: Anim, p: Library.AnimPart, unit: int, state: int) -> Anim.Group:
	var g := Anim.Group.new()
	g.part = p
	g.mm = _instance(p)
	g.keys.append(unit)
	g.units.append(unit)
	g.stateful.append(Anim.STATE_REPORTED)
	g.bases.append(Transform3D.IDENTITY)
	g.customs.append(Color(0, 0, 0, 1))
	Anim.place(g, anim, {unit:state})
	return g


func _on(g: Anim.Group) -> bool:
	return (floori(-g.customs[0].b - 1.0) & 1) == 1


func _clocks() -> void:
	var anim := Anim.new()
	var idle := _place(anim, _part("fan_silo", {"always":true, "phase":0.25}), 10, 0)
	var press := _place(anim, _part("lift_silo"), 10, 0)
	_check(_on(idle) and not _on(press) and idle.customs[0].g == 0.25, "independent idle clocks")
	anim.set_time(0.5, false)
	anim._write(press, 0, {10:1})
	anim._write(idle, 0, {10:1})
	_check(_on(press) and _on(idle), "both run while working")
	anim.set_time(1.0, false)
	anim._write(idle, 0, {10:0})
	anim._write(press, 0, {10:0})
	_check(_on(idle) and not _on(press) and press.customs[0].g > 0.0, "stop preserves working phase")
	var fish := _place(anim, _part("tail_fish", {"scatter":false, "always":false}), 11, 0)
	_check(not _on(fish) and not Anim._group_part_flags(fish)[2], "clear built-in flags")
	anim.free()


func _hatches() -> void:
	var anim := Anim.new()
	var settings := {"mode":"hatch", "open":0.5, "time":2.0, "angle":-1.2,
		"types":["cargo-pod"], "reach":6.5}
	var left := _place(anim, _part("lid.001", settings), 21, 0)
	var right := _place(anim, _part("lid.002", settings), 21, 0)
	_check(left.kind == Anim.KIND_HATCH and left.types == ["cargo-pod"] and left.reach == 6.5,
		"custom hatch proximity filter")
	_check(left.part.rate == 0.25 and left.part.phase == 0.5 and _param(left.part, "anim_amount") == -1.2,
		"partial opening and angular stroke")
	var movers := Movers.new()
	root.add_child(movers)
	var pod := Movers.Mover.new()
	pod.node = Node3D.new()
	pod.type = "cargo-pod"
	movers._movers[90] = pod
	movers._node_movers[90] = pod
	anim.movers = movers
	pod.node.position.x = 6.0
	anim._hatch(left, 0.5)
	_check(_on(left), "native hatch opens when a cargo pod enters configured reach")
	anim.set_time(1.0, false)
	var state := anim._state(21)
	var current := anim._linear(state, left.part, false, false)
	_check(Anim._amount(current, left.part, 1.0) == 0.25 and not anim._linear(state, right.part, false, false)[2],
		"same-kind doors have independent native state")
	pod.node.position.x = 7.0
	anim._hatch(left, 0.5)
	_check(is_equal_approx(left.customs[0].g, 0.25) and not _on(left), "reverse without snapping")
	pod.node.position.x = 1.0
	pod.type = "car"
	anim._hatch(left, 0.5)
	_check(not _on(left), "wrong mover type keeps hatch shut")
	pod.node.free()
	movers.free()
	anim.movers = null
	var silo := _place(anim, _part("iris", {"mode":"hatch", "time":2.0}, "rocket-silo"), 22, Anim.SILO_UP)
	_check(silo.silo_door and silo.types == ["rocket-silo-rocket"] and _on(silo) \
		and silo.customs[0].g == 1.0, "new silo hatch enters view already open")
	if Library.rocket_vfx_enhanced:
		var hatch := _part("door_silo_w", {"time":2.0}, "rocket-silo")
		hatch.silo_hole = Vector3(0.5, 0.25, 3.1)
		Anim.setup_part(hatch)
		var clip: Vector3 = _param(hatch, "anim_clip_center")
		_check(clip.is_equal_approx(Vector3(0.5, 0.25, 3.16)), "door clipping uses the right pack's pit")
	var robot := _place(anim, _part("door_n", {"reach":4.0, "time":0.25}), 23, 0)
	_check(robot.kind == Anim.KIND_ROBOPORT and robot.part.rate == 2.0 and robot.reach == 4.0,
		"robot door retains half-tile travel")
	var contact := _place(anim, _part("switch", {"time":0.2}), 24, 1)
	_check(contact.kind == Anim.KIND_SWITCH and _on(contact) and contact.part.rate == 5.0, "switch state")
	anim.free()


func _preview() -> void:
	var preview := Preview.new()
	preview.playing = true
	preview._anim = Anim.new()
	var p := _part("gate_door", {"time":0.5})
	var gate := preview._group(_instance(p), p)
	_check(_on(gate), "configured gate opens in preview without movers")
	preview.process(null, 1.0)
	_check(not _on(gate) and gate.customs[0].g == 1.0, "preview reverses from fully open")
	preview.process(null, 1.0)
	_check(_on(gate) and gate.customs[0].g == 0.0, "preview repeats from closed")
	preview.clear()
	_check(preview._doors.is_empty(), "preview cleanup")
