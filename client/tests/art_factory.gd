extends "res://tests/art_capture.gd"
## Synthetic, offline factory fixtures using Zenith's real ChunkView, native animator and MultiMeshes.
const Chunk := preload("res://scripts/world/chunk_view.gd")
const DB := preload("res://scripts/world/protos.gd")
const Lods := preload("res://scripts/world/model_lods.gd")
const TYPES := {"steam-engine": "generator", "pumpjack": "mining-drill", "electric-furnace": "furnace",
	"centrifuge": "assembling-machine", "assembling-machine-1": "assembling-machine",
	"assembling-machine-2": "assembling-machine", "assembling-machine-3": "assembling-machine",
	"chemical-plant": "assembling-machine", "oil-refinery": "assembling-machine",
	"foundry": "assembling-machine", "electromagnetic-plant": "assembling-machine", "lab": "lab",
	"boiler": "boiler", "heat-exchanger": "boiler", "steam-turbine": "generator",
	"pump": "pump", "radar": "radar",
	"nuclear-reactor": "reactor", "solar-panel": "solar-panel", "big-electric-pole": "electric-pole",
	"substation": "electric-pole", "beacon": "beacon", "roboport": "roboport",
	"storage-tank": "storage-tank", "offshore-pump": "offshore-pump",
	"medium-electric-pole": "electric-pole", "steel-chest": "container", "transport-belt": "transport-belt",
	"accumulator": "accumulator", "pipe": "pipe",
	"arithmetic-combinator": "arithmetic-combinator", "decider-combinator": "decider-combinator",
	"constant-combinator": "constant-combinator", "small-lamp": "lamp",
	"programmable-speaker": "programmable-speaker",
	"crusher": "assembling-machine", "recycler": "furnace",
	"big-mining-drill": "mining-drill", "cryogenic-plant": "assembling-machine", "biochamber": "assembling-machine",
	"asteroid-collector": "asteroid-collector", "thruster": "thruster",
	"agricultural-tower": "agricultural-tower", "biolab": "lab", "train-stop": "train-stop",
	"space-platform-hub": "space-platform-hub", "cargo-bay": "cargo-bay",
	"rail-signal": "rail-signal", "rail-chain-signal": "rail-chain-signal", "heat-pipe": "heat-pipe",
	"wooden-chest": "container", "iron-chest": "container",
	"small-electric-pole": "electric-pole", "stone-furnace": "furnace",
	"active-provider-chest": "logistic-container", "passive-provider-chest": "logistic-container",
	"storage-chest": "logistic-container", "buffer-chest": "logistic-container", "requester-chest": "logistic-container",
	"steel-furnace": "furnace", "heating-tower": "reactor",
	"lightning-rod": "lightning-attractor", "lightning-collector": "lightning-attractor",
	"fusion-reactor": "fusion-reactor", "fusion-generator": "fusion-generator",
	"cargo-landing-pad": "cargo-landing-pad", "selector-combinator": "selector-combinator",
	"display-panel": "display-panel", "power-switch": "power-switch"}
const STATIC_PROTOS := ["small-lamp", "asteroid-collector", "thruster", "train-stop",
	"space-platform-hub", "cargo-bay", "rail-signal", "rail-chain-signal", "heat-pipe",
	"wooden-chest", "iron-chest", "steel-chest", "small-electric-pole", "stone-furnace",
	"active-provider-chest", "passive-provider-chest", "storage-chest", "buffer-chest", "requester-chest",
	"steel-furnace", "heating-tower", "lightning-rod", "lightning-collector", "display-panel"]
var mirror: Script
var db := DB.new()
var factory: Node3D
var animator := Anim.new()
var working := {}
var chunks: Array[Chunk] = []
var pack_id := "arg"
var staged := false
var count_machines := 0


func _run() -> void:
	mirror = load("res://scripts/world/world.gd")
	out = arg("out")
	fps = int(arg("fps"))
	names = arg("models-set").split(",")
	shots = arg("shots").split(",")
	var packs = ModelLibrary.ModelPacks
	var library := arg("pipe-library")
	if library.is_empty():
		library = OS.get_user_data_dir().path_join("no-packs")
	packs.configure(library, [], [], arg("pack"), true)
	packs.wait()
	ModelLibrary.choices_changed([])
	pv = Preview.new()
	pv.size = Vector2(1920,1080)
	pv.turning = false
	pv.viewport.scaling_3d_scale = 1.0
	root.add_child(pv)
	await process_frame
	RenderingServer.viewport_set_measure_render_time(pv.viewport.get_viewport_rid(), true)
	for name: String in names:
		proto = name
		base = out.path_join(name)
		if not await _load_model("@arg"):
			continue
		# Keep the stock preview's clock and lighting. All visible models come from chunks below.
		pv._holder.hide()
		pv._ground.hide()
		staged = true
		if shots.has("bench"):
			var results := {}
			for version: String in ["before","after"]:
				pack_id = "arg" if version == "after" else _baseline_pack()
				await _stage(true)
				results[version] = await _bench()
				_clear_stage()
				await process_frame
			var file := FileAccess.open(base.path_join("metrics.json"), FileAccess.WRITE)
			file.store_string(JSON.stringify(results,"  "))
			file.close()
		if shots.has("factory") or shots.has("test"):
			pack_id = "arg"
			await _stage(false)
			_camera(0,0,0)
			for k in 12:
				pv._drive(1.0/fps)
				await RenderingServer.frame_post_draw
			await _snapshot("factory")
			if shots.has("factory"):
				await _film("factory")
			_clear_stage()
		staged = false
		pv._holder.show()
		await process_frame
	animator.free()
	pv.show_model("")
	pv.queue_free()
	await process_frame
	quit(1 if failed else 0)


func _camera(yaw: float, pitch: float, extent: float) -> void:
	if not staged:
		super(yaw,pitch,extent)
		return
	var angle := 24 if proto in ["steam-engine", "steam-turbine"] else -24
	var ext := 18.0 if proto == "space-platform-hub" else (16.0 if proto == "thruster" else (10.7 if proto in ["steam-engine", "steam-turbine"] else (12.6 if proto in ["oil-refinery", "foundry", "nuclear-reactor", "big-mining-drill", "cryogenic-plant", "biolab"] else (10.6 if proto in ["electromagnetic-plant", "roboport", "cargo-bay"] else (6.4 if proto in ["pump", "accumulator", "offshore-pump", "arithmetic-combinator", "decider-combinator", "constant-combinator", "small-lamp", "programmable-speaker", "rail-signal", "rail-chain-signal", "heat-pipe"] else (8.6 if proto in ["boiler", "heat-exchanger", "radar", "solar-panel", "beacon", "storage-tank", "crusher", "recycler", "biochamber", "asteroid-collector", "agricultural-tower", "train-stop"] else (9.2 if proto in ["medium-electric-pole", "big-electric-pole", "substation"] else 8.3)))))))
	super(angle,42,ext)


func _clear_stage() -> void:
	factory.queue_free()
	chunks.clear()
	animator.reset()
	working.clear()


func _stage(bench: bool) -> void:
	count_machines = 0
	factory = Node3D.new()
	pv._spin.add_child(factory)
	factory.position = Vector3(-16.5,-0.75,-16.5)
	animator.set_time(0)
	var radius := 1 if bench else 0
	for x in range(-radius,radius+1):
		for z in range(-radius,radius+1):
			var cv := Chunk.new()
			factory.add_child(cv)
			cv.coord = Vector2i(x,z)
			cv.revealed = true
			cv.loaded = true
			chunks.append(cv)
			_layout(cv, bench)
	for cv in chunks:
		for attempt in 2000:
			ModelLibrary.poll()
			Lods.poll()
			await cv.build_entities(db,working,animator)
			if not cv.waiting_models and (pack_id != "arg" or proto in STATIC_PROTOS or not cv.anim_groups.is_empty()):
				break
			await process_frame
		if cv.waiting_models or (pack_id == "arg" and not (proto in STATIC_PROTOS) and cv.anim_groups.is_empty()):
			printerr("Missing meshes or animation groups ", proto)
			failed = true
	print("Stage ",proto," ",pack_id," machines ",count_machines," groups ",chunks[0].anim_groups.size())
	_apply_showcase_lighting(160.0 if bench else 55.0, not bench)
	_floor_tiles(bench)


func _layout(cv: Chunk, bench: bool) -> void:
	var refinery := proto == "oil-refinery"
	var hub8 := proto in ["space-platform-hub", "cargo-landing-pad"]
	var thruster_like := proto in ["thruster", "fusion-generator"]
	var large5 := proto in ["oil-refinery", "foundry", "nuclear-reactor", "big-mining-drill", "cryogenic-plant", "biolab", "fusion-reactor"]
	var med4 := proto in ["electromagnetic-plant", "roboport", "cargo-bay"]
	var turbine_like := proto in ["steam-engine", "steam-turbine"]
	var boiler_like := proto in ["boiler", "heat-exchanger"]
	var pump_like := proto in ["pump", "accumulator", "big-electric-pole", "medium-electric-pole", "substation", "offshore-pump",
		"arithmetic-combinator", "decider-combinator", "constant-combinator", "small-lamp", "programmable-speaker",
		"rail-signal", "rail-chain-signal", "heat-pipe",
		"wooden-chest", "iron-chest", "steel-chest", "small-electric-pole", "stone-furnace",
		"active-provider-chest", "passive-provider-chest", "storage-chest", "buffer-chest", "requester-chest",
		"steel-furnace", "lightning-rod", "lightning-collector", "selector-combinator", "display-panel", "power-switch"]
	var stride_x := 11 if hub8 else (8 if large5 else (7 if (med4 or thruster_like) else (5 if pump_like else 6)))
	var stride_z := 11 if hub8 else (12 if thruster_like else (8 if large5 else (7 if med4 else (4 if pump_like else (6 if bench or turbine_like else 5)))))
	for row in range(-2,3):
		for column in range(-2,3):
			_add(cv,proto,column*stride_x,row*stride_z)
			if not bench:
				if turbine_like:
					_add(cv,"pipe",column*stride_x,row*stride_z-3)
				elif boiler_like:
					_add(cv,"pipe",column*stride_x,row*stride_z-2,5)
					_add(cv,"pipe",column*stride_x-2,row*stride_z,10)
					_add(cv,"pipe",column*stride_x+2,row*stride_z,10)
				elif pump_like and proto == "pump":
					_add(cv,"pipe",column*stride_x,row*stride_z-2,5)
					_add(cv,"pipe",column*stride_x,row*stride_z+1,5)
				elif proto == "pumpjack":
					_add(cv,"pipe",column*stride_x+1,row*stride_z-2,6)
					_add(cv,"pipe",column*stride_x+2,row*stride_z-2,10)
				elif proto == "chemical-plant":
					_add(cv,"pipe",column*stride_x-1,row*stride_z-2,5)
					_add(cv,"pipe",column*stride_x+1,row*stride_z-2,5)
					_add(cv,"pipe",column*stride_x-1,row*stride_z+2,5)
					_add(cv,"pipe",column*stride_x+1,row*stride_z+2,5)
				elif proto == "storage-tank":
					_add(cv,"pipe",column*stride_x-1,row*stride_z-2,5)
					_add(cv,"pipe",column*stride_x+1,row*stride_z+2,5)
				elif proto == "offshore-pump":
					_add(cv,"pipe",column*stride_x,row*stride_z+1,5)
				elif proto == "big-mining-drill":
					_add(cv,"pipe",column*stride_x-3,row*stride_z-1,10)
					_add(cv,"pipe",column*stride_x+3,row*stride_z-1,10)
					_add(cv,"pipe",column*stride_x-1,row*stride_z+3,5)
					_add(cv,"pipe",column*stride_x+1,row*stride_z+3,5)
				elif proto == "cryogenic-plant":
					_add(cv,"pipe",column*stride_x-2,row*stride_z-3,5)
					_add(cv,"pipe",column*stride_x+2,row*stride_z-3,5)
					_add(cv,"pipe",column*stride_x-2,row*stride_z+3,5)
					_add(cv,"pipe",column*stride_x+2,row*stride_z+3,5)
				elif proto == "biochamber":
					_add(cv,"pipe",column*stride_x-1,row*stride_z-2,5)
					_add(cv,"pipe",column*stride_x+1,row*stride_z-2,5)
					_add(cv,"pipe",column*stride_x-1,row*stride_z+2,5)
					_add(cv,"pipe",column*stride_x+1,row*stride_z+2,5)
				elif proto == "thruster":
					_add(cv,"pipe",column*stride_x-3,row*stride_z-2,10)
					_add(cv,"pipe",column*stride_x+2,row*stride_z-2,10)
					_add(cv,"pipe",column*stride_x-3,row*stride_z,10)
					_add(cv,"pipe",column*stride_x+2,row*stride_z,10)
				elif refinery:
					_add(cv,"pipe",column*stride_x-2,row*stride_z-3,5)
					_add(cv,"pipe",column*stride_x,row*stride_z-3,5)
					_add(cv,"pipe",column*stride_x+2,row*stride_z-3,5)
					_add(cv,"pipe",column*stride_x-1,row*stride_z+3,5)
					_add(cv,"pipe",column*stride_x+1,row*stride_z+3,5)
				if column%2 == 0 and row%2 == 0 and not hub8:
					_add(cv,"medium-electric-pole",column*stride_x+(-2 if not turbine_like else 2),row*stride_z-(3 if (large5 or med4 or thruster_like) else 2))
				if proto not in ["pumpjack","steam-engine","steam-turbine","boiler","heat-exchanger","pump","radar","chemical-plant","oil-refinery","foundry","electromagnetic-plant","storage-tank","offshore-pump","roboport","big-mining-drill","cryogenic-plant","biochamber","thruster","space-platform-hub","cargo-bay","asteroid-collector","agricultural-tower","biolab","train-stop"]:
					_add(cv,"steel-chest",column*stride_x+2,row*stride_z)
	if not bench and proto in ["pumpjack","steam-engine","steam-turbine","boiler","heat-exchanger","pump","storage-tank","offshore-pump"]:
		for column in range(-2,3):
			for row in range(-15,16):
				_add(cv,"pipe",column*stride_x-3,row,13 if proto == "pumpjack" and posmod(row,5) == 3 and column > -2 else 5)
		return
	if large5 or med4 or hub8 or thruster_like:
		return
	for column in range(-2,3):
		for row in range(-15,16):
			_add(cv,"transport-belt",column*6-3,row,0 if column%2 == 0 else 8)


func _add(cv: Chunk, model: String, x: int, z: int, dir := 0) -> void:
	if not db.entities_by_name.has(model):
		var p := DB.EntityProto.new()
		p.name = model
		p.type = TYPES[model]
		p.id = db.entities.size()+1
		p.flags = DB.flags_for_type(p.type)
		p.tile_size = (Vector2i(8, 8) if model in ["space-platform-hub", "cargo-landing-pad"]
			else (Vector2i(6, 6) if model == "fusion-reactor"
			else (Vector2i(5, 5) if model in ["oil-refinery", "foundry", "nuclear-reactor", "big-mining-drill", "cryogenic-plant", "biolab"]
			else (Vector2i(4, 5) if model == "thruster"
			else (Vector2i(4, 4) if model in ["electromagnetic-plant", "roboport", "cargo-bay"]
			else (Vector2i(3, 5) if model in ["steam-engine", "steam-turbine", "fusion-generator"]
			else (Vector2i(2, 4) if model == "recycler"
			else (Vector2i(2, 3) if model == "crusher"
			else (Vector2i(3, 2) if model in ["boiler", "heat-exchanger"]
			else (Vector2i(2, 2) if model in ["accumulator", "big-electric-pole", "substation", "train-stop", "stone-furnace", "steel-furnace", "lightning-collector", "power-switch"]
			else (Vector2i(1, 2) if model in ["pump", "arithmetic-combinator", "decider-combinator", "selector-combinator"]
			else (Vector2i(1, 1) if model in ["medium-electric-pole", "offshore-pump", "constant-combinator", "small-lamp", "programmable-speaker", "rail-signal", "rail-chain-signal", "heat-pipe", "wooden-chest", "iron-chest", "steel-chest", "small-electric-pole", "active-provider-chest", "passive-provider-chest", "storage-chest", "buffer-chest", "requester-chest", "lightning-rod", "display-panel"]
			else (Vector2i(3, 3) if model in names else Vector2i.ONE)))))))))))))
		p.box_max = Vector2(p.tile_size)*0.5
		p.box_min = -p.box_max
		db.entities[p.id] = p
		db.entities_by_name[model] = p
	var rec = mirror.Rec.new()
	rec.key = working.size()+1
	rec.unit = rec.key
	rec.chunk = cv.coord
	var ep: DB.EntityProto = db.entities_by_name[model]
	rec.proto_id = ep.id
	var eff := Vector2i(ep.tile_size.y, ep.tile_size.x) if ((dir >> 2) % 2 == 1) else ep.tile_size
	var even_align := model in ["boiler", "heat-exchanger", "pump", "crusher", "recycler", "thruster",
		"arithmetic-combinator", "decider-combinator", "selector-combinator", "train-stop", "cargo-bay",
		"space-platform-hub", "cargo-landing-pad", "fusion-reactor", "stone-furnace", "steel-furnace",
		"lightning-collector", "power-switch"]
	var ox := 16.0 if (even_align and eff.x % 2 == 0) else 16.5
	var oz := 16.0 if (even_align and eff.y % 2 == 0) else 16.5
	rec.pos = Vector2(ox+x,oz+z)+Vector2(cv.coord*32)
	rec.fixed = Vector2i(rec.pos*256)
	rec.dir = dir
	if model == "pipe":
		rec.extra["pc"] = dir if dir else 5
		if not arg("pipe-pack").is_empty():
			rec.extra[ModelLibrary.PACK_KEY] = arg("pipe-pack")
		rec.dir = 0
	if model == proto:
		rec.extra[ModelLibrary.PACK_KEY] = pack_id
		count_machines += 1
	working[rec.key] = 1
	cv.entities[rec.key] = rec


func _floor_tiles(bench: bool) -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	var slab := BoxMesh.new()
	slab.size = Vector3(1.985,0.09,1.985)
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = .89
	slab.material = mat
	mm.mesh = slab
	var n := 52 if bench else 16
	mm.instance_count = n*n
	for x in n:
		for z in n:
			var a := x*n+z
			var luma := .135+.010*sin(x*245.23+z*13.16)
			mm.set_instance_color(a,Color(luma,luma*.94,luma*.84))
			mm.set_instance_transform(a,Transform3D(Basis.IDENTITY,Vector3(17+2*x-n,-.056,17+2*z-n)))
	var node := MultiMeshInstance3D.new()
	node.multimesh = mm
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	factory.add_child(node)


func _bench() -> Dictionary:
	var cam := pv._camera
	pv._spin.rotation.y = 0
	cam.position = Vector3(0,100,40)
	cam.look_at(pv._world.global_position,Vector3.UP)
	cam.far = 220
	pv._sun.directional_shadow_max_distance = 200
	Lods.apply_quality("medium",pv.viewport)
	var data := {"entities":count_machines,"gpu":RenderingServer.get_video_adapter_name(),"groups":chunks[0].anim_groups.size()}
	while Lods.busy():
		Lods.poll()
		await process_frame
	for extent in [24,56,98,160]:
		cam.size = extent
		for shadows in [true,false]:
			if extent != 98 and not shadows:
				continue
			pv._sun.shadow_enabled = shadows
			var gpu := []
			var cpu := []
			var calls := []
			var prims := []
			for k in 80:
				ModelLibrary.poll()
				Lods.poll()
				for cv in chunks:
					cv.update_lods(cam.global_position, 0.0, Lods.lod_threshold * float(extent)/1080.0, 1.0/60)
				var start := Time.get_ticks_usec()
				animator.set_time(k/60.0)
				if k >= 24:
					cpu.append(Time.get_ticks_usec()-start)
				await RenderingServer.frame_post_draw
				if k >= 24:
					gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(pv.viewport.get_viewport_rid()))
					calls.append(pv.viewport.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE,Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME))
					prims.append(pv.viewport.get_render_info(Viewport.RENDER_INFO_TYPE_VISIBLE,Viewport.RENDER_INFO_PRIMITIVES_IN_FRAME))
			gpu.sort()
			cpu.sort()
			calls.sort()
			prims.sort()
			var mid := 28
			data[str(extent) if shadows else "no_shadow"] = {"gpu_ms":gpu[mid],"clock_us":cpu[mid],
				"draws":calls[mid],"primitives":prims[mid],"gpu_p95_ms":gpu[53],
				"shadow_draws":pv.viewport.get_render_info(Viewport.RENDER_INFO_TYPE_SHADOW,Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME)}
			if extent == 98 and shadows:
				await _snapshot("bench-arg" if pack_id == "arg" else "bench-builtin-placeholders")
	var samples := []
	for i in 32:
		var start := Time.get_ticks_usec()
		for cv in chunks:
			for group in cv.anim_groups:
				Anim.place(group,animator,working)
		samples.append(Time.get_ticks_usec()-start)
		await RenderingServer.frame_post_draw
	samples.sort()
	data["rebind_us"] = samples[16]
	pv._sun.shadow_enabled = true
	print("Benchmark ",proto, " ",data)
	return data
