extends "res://tests/art_memory.gd"
## Matched still views of the orbital cargo pair in Zenith's pack preview.
## Use capture.py with --script res://tests/art_orbit.gd and the two prototype
## names. Select --shots before,after,clips,service or run --shots bench separately.
const SILO := "rocket-silo"
const VEHICLE := "rocket-silo-rocket"
const Chunk := preload("res://scripts/world/chunk_view.gd")
const DB := preload("res://scripts/world/protos.gd")
const ANGLE_PAD := 42.0
const ANGLE_ROCKET := 14.0
## Keep both versions registered on the same base. Leave space above the
## taller fairing and below the bell lips for every angle of the turntable.
const ROCKET_MID := 11.15
const ROCKET_SPAN := 25.4
const PAIR := "orbital"
const INSTANCES := 24
var db := DB.new()
var mirror: Script
var animator := Anim.new()
var field: Node3D
var pads: Node3D
var cargo: Node3D
var stages: Array[Chunk] = []
var working := {}
var memory := {SILO:{}, VEHICLE:{}}
var study := ""


func _run() -> void:
	out = arg("out")
	names = arg("models-set").split(",")
	fps = int(arg("fps"))
	shots = arg("shots").split(",")
	RenderingServer.set_debug_generate_wireframes(not shots.has("bench"))
	var pack := arg("pack")
	var packs = ModelLibrary.ModelPacks
	packs.configure(OS.get_user_data_dir().path_join("no-packs"), [], [],
		pack if DirAccess.dir_exists_absolute(pack) else "", true)
	packs.wait()
	ModelLibrary.choices_changed([])
	pv = Preview.new()
	pv.size = Vector2(1920,1080)
	pv.turning = false
	pv.viewport.scaling_3d_scale = 1.0
	root.add_child(pv)
	await process_frame
	if shots.has("lod"):
		await _probe_lods()
		names.clear()
	if shots.has("bench"):
		await _bench()
		names.clear()
	for name: String in names:
		if not name in [SILO, VEHICLE]:
			continue
		proto = name
		base = out.path_join(name)
		DirAccess.make_dir_recursive_absolute(base)
		if shots.has("before") and await _load_model("@builtin:placeholders"):
			await _views("before")
		var service := shots.has("service") and proto == SILO
		if (shots.has("after") or shots.has("clips") or service) and await _load_model("@arg"):
			if shots.has("after"):
				await _views("after")
			if shots.has("clips"):
				_hero()
				await _film("turntable")
			if service:
				for component in ["fan","lift"]:
					study = component
					base = out.path_join(proto).path_join(component)
					DirAccess.make_dir_recursive_absolute(base)
					await _film("mechanism")
	animator.free()
	pv.show_model("")
	pv.queue_free()
	await process_frame
	quit(1 if failed else 0)


## CPU-only headless probe of generated body levels, for asset iteration.
## Unlike _load_model this never awaits a rendered frame or reads textures.
func _probe_lods() -> void:
	Lods.apply_quality("medium",pv.viewport)
	for item in names:
		await _probe_model(item)


func _probe_model(item: String) -> void:
	var name := item + "@arg"
	var deadline := Time.get_ticks_msec()+20000
	while not ModelLibrary.ready(name) and Time.get_ticks_msec() < deadline:
		ModelLibrary.poll()
		await process_frame
	var mesh := ModelLibrary.mesh_for(name)
	if not mesh is ArrayMesh:
		failed = true
		return
	Lods.proxy_for(mesh)
	while Lods.busy():
		Lods.poll()
		await process_frame
	var levels := []
	for level: Array in Lods.levels(mesh):
		var error := Lods.switch_error(level)
		levels.append({"triangles":_tris(level[0]),"error":error,
			"outward_px_per_tile":Lods.lod_threshold/(error*Lods.HYSTERESIS)})
	var result := {"body_triangles":_tris(mesh),"levels":levels}
	print("LOD probe ",item," ",result)
	_save(out.path_join(item+"-lod.json"),result)


func _yaw() -> float:
	return 27.0 if proto == SILO else -27.0


func _hero() -> void:
	target = Vector3(0,0.87 if proto == SILO else ROCKET_MID,0)
	span = 11.8 if proto == SILO else ROCKET_SPAN
	_camera(_yaw(),32,span)


func _camera(yaw: float, pitch: float, extent: float) -> void:
	# The shared capture harness calls the hero view at 32 degrees.
	if pitch == 32:
		pitch = ANGLE_PAD if proto == SILO else ANGLE_ROCKET
	super(yaw,pitch,extent)


## 40% speed through art_capture.gd's deterministic mechanism clock.
func _mechanism() -> void:
	if study == "fan":
		target = Vector3(-3.82,1.28,3.24)
		_camera(66,16,2.44)
	else:
		target = Vector3(2.13,1.44,3.47)
		_camera(-17,17,3.26)


func _views(label: String) -> void:
	_hero()
	pv.set_playing(false)
	pv.set_process(false)
	pv.viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	for i in 4:
		await RenderingServer.frame_post_draw
	_report(label)
	await _snapshot(label)
	await _wire("wire" if label == "after" else "before-wire")
	_camera(_yaw()+180,32,span)
	await _snapshot("rear" if label == "after" else "before-rear")
	_camera(0,89,10.5 if proto == SILO else 6.0)
	await _snapshot("top" if label == "after" else "before-top")
	_camera(0,60,33)
	await _snapshot("gameplay" if label == "after" else "before-gameplay")
	if proto == SILO:
		target = Vector3(-2.6,0.92,3.02)
		_camera(46,28,3.9)
		await _snapshot("detail" if label == "after" else "before-detail")
		target = Vector3(0,0.45,0)
		_camera(10,61,5.6)
	else:
		# Follow the cargo crown for this inset only. Scale and angle stay fixed.
		var hull := pv.model_box()
		target = Vector3(0,hull.end.y - 2.24,0)
		_camera(-34,15,6.45)
		await _snapshot("detail" if label == "after" else "before-detail")
		target = Vector3(0,2.76,0)
		_camera(-38,7,6.6)
	await _snapshot("mechanism" if label == "after" else "before-mechanism")


## The launch mover loads one MeshInstance per ship. The silo is placed by
## ChunkView, with its own MultiMesh hatches and ordinary detail distances.
## Staging the visible mesh overhead keeps the rocket test independent of VFX.
func _bench() -> void:
	mirror = load("res://scripts/world/world.gd")
	var p := DB.EntityProto.new()
	p.name = SILO
	p.type = SILO
	p.id = 1
	p.flags = DB.flags_for_type(p.type)
	p.tile_size = Vector2i(9,9)
	p.box_max = Vector2(4.5,4.5)
	p.box_min = -p.box_max
	db.entities[p.id] = p
	db.entities_by_name[p.name] = p
	pv._holder.hide()
	pv._ground.hide()
	field = Node3D.new()
	pv._world.add_child(field)
	field.position = Vector3(-32.5,-5,-32.5)
	RenderingServer.viewport_set_measure_render_time(pv.viewport.get_viewport_rid(),true)
	Lods.apply_quality("medium",pv.viewport)
	var results := {SILO:{}, VEHICLE:{}, PAIR:{}}
	# Three blocks per version, alternating order to reduce warm-up bias.
	for label: String in ["before","after","after","before","before","after"]:
		var source := "arg" if label == "after" else "builtin:placeholders"
		if not await _place(source):
			failed = true
			break
		for item: String in [SILO,VEHICLE,PAIR]:
			pads.visible = item != VEHICLE
			cargo.visible = item != SILO
			base = out if item == PAIR else out.path_join(item)
			DirAccess.make_dir_recursive_absolute(base)
			var sample := await _sample(item,label,not results[item].has(label))
			if not results[item].has(label):
				results[item][label] = []
			results[item][label].append(sample)
		pads.queue_free()
		cargo.queue_free()
		working.clear()
		stages.clear()
		animator.reset()
		await process_frame
	if not failed:
		for item: String in results:
			for label: String in results[item]:
				results[item][label] = _aggregate(results[item][label])
		_save(out.path_join("orbital-metrics.json"),results[PAIR])
		for item: String in [SILO,VEHICLE]:
			_save(out.path_join(item).path_join("metrics.json"),results[item])
			_save(out.path_join(item).path_join("memory.json"),memory[item])
		var totals := {}
		for label: String in ["before","after"]:
			var total := 0
			for row: Dictionary in unique[label].values():
				total += int(row["bytes"])
			totals[label] = {"textures":unique[label].size(),"bytes":total}
		_save(out.path_join("memory.json"),totals)
	field.queue_free()


func _place(source: String) -> bool:
	pads = Node3D.new()
	cargo = Node3D.new()
	field.add_child(pads)
	field.add_child(cargo)
	var suffix := "@" + source
	for item: String in [SILO, VEHICLE]:
		proto = item
		if not await _load_model(suffix):
			return false
		var label := "after" if source == "arg" else "before"
		if not memory[proto].has(label):
			memory[proto][label] = await _measure(label)
	pv._holder.hide()
	pv._ground.hide()
	pv._spin.rotation.y = 0
	var hole := ModelLibrary.silo_hole_spec(SILO+suffix)
	var hull := ModelLibrary.mesh_for(VEHICLE+suffix)
	var cam := pv._camera
	cam.position = Vector3(0,120,64)
	cam.look_at(pv._world.global_position,Vector3.UP)
	cam.far = 250
	pv._sun.directional_shadow_max_distance = 215
	animator.set_time(0)
	for x in 2:
		for z in 2:
			var chunk := Chunk.new()
			pads.add_child(chunk)
			stages.append(chunk)
			chunk.coord = Vector2i(x,z)
			chunk.revealed = true
			chunk.loaded = true
			for row in [8,24]:
				for col in [5,16,27]:
					var rec = mirror.Rec.new()
					rec.key = working.size()+1
					rec.unit = rec.key
					rec.chunk = chunk.coord
					rec.proto_id = 1
					rec.pos = Vector2(0.5+col+x*32,0.5+row+z*32)
					rec.fixed = Vector2i(rec.pos*256)
					rec.extra[ModelLibrary.PACK_KEY] = source
					var active := ModelLibrary.drawing_pack(SILO,SILO,rec.extra,rec.dir)
					if active.get("id","") != source:
						printerr("Wrong silo pack in benchmark ",source)
						return false
					chunk.entities[rec.key] = rec
					working[rec.key] = 4
					var ship := MeshInstance3D.new()
					ship.mesh = hull
					ship.position = Vector3(rec.pos.x+hole.x,1.8,rec.pos.y+hole.y)
					cargo.add_child(ship)
	if cargo.get_child_count() != INSTANCES:
		return false
	for chunk in stages:
		var deadline := Time.get_ticks_msec()+10000
		while Time.get_ticks_msec() < deadline:
			ModelLibrary.poll()
			Lods.poll()
			await chunk.build_entities(db,working,animator)
			if not chunk.waiting_models and not chunk.anim_groups.is_empty():
				break
			await process_frame
		if chunk.waiting_models or chunk.anim_groups.is_empty():
			printerr("Silo chunk failed to load")
			return false
		for group in chunk.anim_groups:
			if group.kind == Anim.KIND_HATCH:
				for i in group.keys.size():
					animator._set_open(group,i,group.keys[i],true)
	while Lods.busy():
		Lods.poll()
		await process_frame
	return true


func _aggregate(blocks: Array) -> Dictionary:
	var result: Dictionary = blocks.front().duplicate(true)
	result["blocks"] = blocks.size()
	var timings := []
	for block: Dictionary in blocks:
		timings.append(int(block["rebind_us"]))
	timings.sort()
	result["rebind_us"] = timings[1]
	for key in ["32","72","no_shadow","128"]:
		for metric in ["gpu_ms","gpu_p95_ms","clock_us","primitives","draws","shadow_draws"]:
			var values := []
			for block: Dictionary in blocks:
				values.append(block[key][metric])
			values.sort()
			result[key][metric] = values[1]
			if metric == "gpu_ms":
				result[key]["block_medians"] = values
	return result


func _sample(item: String, label: String, capture: bool) -> Dictionary:
	var cam := pv._camera
	var data := {"entities":INSTANCES,"gpu":RenderingServer.get_video_adapter_name(),
		"groups":stages[0].anim_groups.size() if pads.visible else 0,
		"layout":item,"warmup_frames":24,"sample_frames":56,"chunks":4 if pads.visible else 0}
	for extent in [32,72,128]:
		cam.size = extent
		for shadows in [true,false]:
			if extent != 72 and not shadows:
				continue
			pv._sun.shadow_enabled = shadows
			var gpu := []
			var cpu := []
			var calls := []
			var primitives := []
			for frame in 80:
				ModelLibrary.poll()
				Lods.poll()
				if pads.visible:
					for chunk in stages:
						chunk.update_lods(cam.global_position,0.0,Lods.lod_threshold*float(extent)/1080.0,1.0/60)
				var start := Time.get_ticks_usec()
				if pads.visible:
					animator.set_time(6+frame/60.0)
				if frame >= 24:
					cpu.append(Time.get_ticks_usec()-start if pads.visible else 0)
				await RenderingServer.frame_post_draw
				if frame >= 24:
					gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(pv.viewport.get_viewport_rid()))
					calls.append(pv.viewport.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE,Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME))
					primitives.append(pv.viewport.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE,Viewport.RENDER_INFO_PRIMITIVES_IN_FRAME))
			gpu.sort()
			cpu.sort()
			calls.sort()
			primitives.sort()
			if gpu[28] <= 0 or primitives[28] < INSTANCES:
				printerr("Invalid benchmark ",item," ",extent)
				failed = true
			data[str(extent) if shadows else "no_shadow"] = {"gpu_ms":gpu[28],"clock_us":cpu[28],
				"draws":calls[28],"primitives":primitives[28],"gpu_p95_ms":gpu[53],
				"shadow_draws":pv.viewport.get_render_info(Viewport.RENDER_INFO_TYPE_SHADOW,Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME)}
			if capture and extent == 72 and shadows:
				await _snapshot("bench-"+label)
	pv._sun.shadow_enabled = true
	var samples := []
	if pads.visible:
		for i in 32:
			var start := Time.get_ticks_usec()
			for chunk in stages:
				for group in chunk.anim_groups:
					Anim.place(group,animator,working)
			samples.append(Time.get_ticks_usec()-start)
			await process_frame
		samples.sort()
	data["rebind_us"] = samples[16] if pads.visible else 0
	print("Bench ", label," ",item," ",data["72"])
	return data
