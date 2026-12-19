extends "res://tests/art_factory.gd"
## Actual ChunkView port inspection. Use capture.py --script res://tests/art_ports.gd
## --shots ports --pipe-library <models> --pipe-pack zip:Zenith.zip pumpjack steam-engine
## or --shots straight,ground,tee,elbow with --pipe-pack builtin:fue5 for selected views.
## --shots port-check records the same placement metrics without new images.
## --shots covers captures an independent set of eight disconnected port views.
## Each fixture uses the matching port of a vertical/horizontal steam engine or one
## directional pumpjack variant. The shaft may move, the mating face must stay fixed.

const AXES := [Vector2i.UP, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT]
const LABELS := ["north","east","south","west"]
# Mask in the outward frame. Bit 2 always goes back to the machine.
const OPTIONS := {"straight":5, "elbow":6, "tee":14, "ground":4, "end":4,
	"elbow-reverse":12, "tee-left":13, "tee-right":7, "cross":15, "window":5}
const SEAM_EPS := 0.00035
const Covers := preload("res://scripts/world/pipe_covers.gd")
var facing := 0
var option := ""
var pipe_pack := ""
var measurements := []
var fitting_tile := Vector2i.ZERO


func _run() -> void:
	mirror = load("res://scripts/world/world.gd")
	out = arg("out")
	var covers_only := arg("shots") == "covers"
	base = out if covers_only else out.path_join("ports")
	DirAccess.make_dir_recursive_absolute(base)
	fps = int(arg("fps"))
	names = arg("models-set").split(",")
	shots = arg("shots").split(",")
	pipe_pack = arg("pipe-pack")
	var packs = ModelLibrary.ModelPacks
	var folder := arg("pipe-library")
	if folder.is_empty():
		folder = OS.get_user_data_dir().path_join("no-packs")
	packs.configure(folder, [], [], arg("pack"), true)
	packs.wait()
	if covers_only and not pipe_pack.is_empty():
		packs.set_choices({"pipe":pipe_pack})
	ModelLibrary.choices_changed([])
	pv = Preview.new()
	pv.size = Vector2(1920,1080)
	pv.turning = false
	pv.viewport.scaling_3d_scale = 1.0
	root.add_child(pv)
	await process_frame
	for name: String in names:
		if name not in ["pumpjack","steam-engine","steam-turbine","boiler","heat-exchanger","pump",
				"chemical-plant","oil-refinery","storage-tank","offshore-pump",
				"big-mining-drill","cryogenic-plant","biochamber","thruster",
				"fusion-reactor","fusion-generator"]:
			continue
		proto = name
		if not await _load_model("@arg"):
			continue
		pv._holder.hide()
		pv._ground.hide()
		for i in 4:
			facing = i
			if covers_only:
				option = "cover"
				await _fixture()
				continue
			for label: String in OPTIONS:
				if shots.has("ports") or shots.has("port-check") or shots.has(label):
					option = label
					await _fixture()
		pv._holder.show()
	if measurements.is_empty():
		printerr("No fixtures matched the requested models and shots.")
		failed = true
	var file := FileAccess.open(base.path_join("covers.json" if covers_only else "ports.json"), FileAccess.WRITE)
	file.store_string(JSON.stringify(measurements,"  "))
	file.close()
	animator.free()
	pv.show_model("")
	pv.queue_free()
	await process_frame
	quit(1 if failed else 0)


func _port_axis() -> int:
	if proto == "oil-refinery":
		return 0 if facing < 3 else 2
	if proto == "offshore-pump":
		return (facing + 2) % 4
	if proto == "big-mining-drill":
		return [3, 1, 2, 2][facing]
	if proto in ["cryogenic-plant", "biochamber"]:
		return 0 if facing < 2 else 2
	if proto == "thruster":
		return 3 if (facing % 2 == 0) else 1
	if proto == "fusion-reactor":
		return 3 if facing < 2 else 1
	if proto == "fusion-generator":
		return 0
	return facing


func _fixture() -> void:
	await _preload_fixture()
	await _stage(false)
	var port_axis: int = _port_axis()
	var dir: Vector2i = AXES[port_axis]
	var joint := Vector3(fitting_tile.x - 0.5*dir.x, 0.48, fitting_tile.y - 0.5*dir.y)
	factory.position = Vector3(-16.5,0,-16.5) - joint
	# Keep side branches behind the join. Crosses and transverse tees need
	# a higher angle to see the seam past the near branch.
	var mirror_view := option in ["elbow","tee-right"]
	var high_view := option in ["cross","tee"]
	var yaw := 90.0 * port_axis + (110.0 if mirror_view else -110.0)
	if option == "cover":
		yaw = 90.0 * port_axis - 148.0
	_camera(yaw,51.0 if high_view else 24.0,1.92 if high_view else 1.72)
	for i in 4:
		pv._drive(1.0/fps)
		await RenderingServer.frame_post_draw
	var key := "%s-%s-%s" % [proto,LABELS[facing],option]
	var plane := joint + Vector3(16.5,0.0,16.5)
	var normal := Vector3(dir.x,0.0,dir.y)
	var machine := _edge(chunks[0],1,plane,normal,"arg")
	if option == "cover":
		var cover := _cover_info(chunks[0],plane,normal)
		measurements.append({"name":key, "machine":machine, "cover":cover})
	else:
		var pipe := _edge(chunks[0],2,plane,-normal,pipe_pack)
		measurements.append({"name":key, "machine":machine, "pipe":pipe})
		if not pipe.is_empty() and not machine.is_empty() and pipe.pack in ["zip:Zenith.zip","builtin:fue5","dir:Cozy"]:
			for property in ["band_axis","band_radius","contact_offset"]:
				if absf(float(machine[property]) - float(pipe[property])) > SEAM_EPS:
					printerr("Port mismatch ",key," ",property)
					failed = true
	if not shots.has("port-check"):
		await _snapshot(key)
	_clear_stage()
	await process_frame


## A cold artist-pack texture load can outlast _stage's 200 uncapped frames.
## Queue the exact variants up front, before ChunkView builds the fixture.
func _preload_fixture() -> void:
	var cv := Chunk.new()
	_layout(cv,false)
	var deadline := Time.get_ticks_msec() + 10000
	while Time.get_ticks_msec() < deadline:
		var ready := true
		for rec in cv.entities.values():
			var p := db.entity(rec.proto_id)
			if not ModelLibrary.entity_ready(p.name,p.type,rec.extra,rec.dir):
				ready = false
		if ready:
			break
		ModelLibrary.poll()
		Lods.poll()
		await process_frame
	cv.free()
	working.clear()


func _layout(cv: Chunk, _bench_fixture: bool) -> void:
	var turbine := proto in ["steam-engine", "steam-turbine"]
	var boiler_like := proto in ["boiler", "heat-exchanger"]
	var pump_like := proto == "pump"
	var chem := proto == "chemical-plant"
	var refinery := proto == "oil-refinery"
	var tank := proto == "storage-tank"
	var offshore := proto == "offshore-pump"
	var drill5 := proto == "big-mining-drill"
	var cryo5 := proto == "cryogenic-plant"
	var bio3 := proto == "biochamber"
	var thruster4 := proto == "thruster"
	var fusion6 := proto == "fusion-reactor"
	var fgen3 := proto == "fusion-generator"
	var rec_dir := 0 if (refinery or tank or drill5 or cryo5 or bio3 or thruster4 or fusion6 or fgen3) else ((facing % 2 if turbine else facing) * 4)
	_add(cv, proto, 0, 0, rec_dir)
	var direction: Vector2i = AXES[facing]
	if drill5 or cryo5 or bio3 or thruster4 or fusion6 or fgen3:
		var ports := ([Vector2i(-3, -1), Vector2i(3, -1), Vector2i(-1, 3), Vector2i(1, 3)] if drill5
			else ([Vector2i(-2, -3), Vector2i(2, -3), Vector2i(-2, 3), Vector2i(2, 3)] if cryo5
			else ([Vector2i(-1, -2), Vector2i(1, -2), Vector2i(-1, 2), Vector2i(1, 2)] if bio3
			else ([Vector2i(-3, -2), Vector2i(2, -2), Vector2i(-3, 0), Vector2i(2, 0)] if thruster4
			else ([Vector2i(-4, -2), Vector2i(-4, 1), Vector2i(3, -2), Vector2i(3, 1)] if fusion6
			else [Vector2i(-1, -3), Vector2i(1, -3), Vector2i(-1, -3), Vector2i(1, -3)])))))
		fitting_tile = ports[facing]
		var out_dir: int = _port_axis()
		var mask := int(OPTIONS[option])
		var rotated := ((mask << out_dir) | (mask >> (4 - out_dir))) & 15
		_pipe(cv, fitting_tile, rotated)
		if option == "window":
			cv.entities[2].extra["pw"] = 1
		for i in [0, 1, 3]:
			if mask & (1 << i):
				var side: int = (out_dir + i) % 4
				_pipe(cv, fitting_tile + AXES[side], 1 << ((side + 2) % 4))
		return
	if tank:
		fitting_tile = [Vector2i(-1, -2), Vector2i(2, 1), Vector2i(1, 2), Vector2i(-2, -1)][facing]
		var mask := int(OPTIONS[option])
		if option == "ground":
			_ground_link(cv)
		else:
			var rotated := ((mask << facing) | (mask >> (4 - facing))) & 15
			_pipe(cv, fitting_tile, rotated)
			if option == "window":
				cv.entities[2].extra["pw"] = 1
			for i in [0, 1, 3]:
				if mask & (1 << i):
					var side: int = (facing + i) % 4
					_pipe(cv, fitting_tile + AXES[side], 1 << ((side + 2) % 4))
		return
	if offshore:
		var out_dir: int = _port_axis()
		fitting_tile = AXES[out_dir]
		var mask := int(OPTIONS[option])
		if option == "ground":
			_ground_link(cv)
		else:
			var rotated := ((mask << out_dir) | (mask >> (4 - out_dir))) & 15
			_pipe(cv, fitting_tile, rotated)
			if option == "window":
				cv.entities[2].extra["pw"] = 1
			for i in [0, 1, 3]:
				if mask & (1 << i):
					var side: int = (out_dir + i) % 4
					_pipe(cv, fitting_tile + AXES[side], 1 << ((side + 2) % 4))
		return
	if refinery:
		# Test all 5 refinery fluid ports: facing 0,1,2 -> N (-2,0,+2) at z=-2.5; facing 3 -> S (-1) at z=+2.5.
		var r_ports := [Vector2i(-2, -3), Vector2i(0, -3), Vector2i(2, -3), Vector2i(-1, 3), Vector2i(1, 3)]
		var r_dirs := [0, 0, 0, 2, 2]
		fitting_tile = r_ports[facing]
		var out_dir: int = r_dirs[facing]
		var mask := int(OPTIONS[option])
		var rotated := ((mask << out_dir) | (mask >> (4 - out_dir))) & 15
		_pipe(cv, fitting_tile, rotated)
		for i in [0, 1, 3]:
			if mask & (1 << i):
				var side: int = (out_dir + i) % 4
				_pipe(cv, fitting_tile + AXES[side], 1 << ((side + 2) % 4))
		return
	if chem:
		# Primary NW input port rotated with chemical-plant facing.
		var rot_off := Vector2i(-1, -2)
		for _k in facing:
			rot_off = Vector2i(-rot_off.y, rot_off.x)
		fitting_tile = rot_off
	elif boiler_like or pump_like:
		fitting_tile = [Vector2i(0, -2), Vector2i(1, 0), Vector2i(0, 1), Vector2i(-2, 0)][facing]
	else:
		fitting_tile = direction*3 if turbine else direction*2 + AXES[(facing+1)%4]
	if option == "cover":
		# World records carry unrotated fluid ports. The pumpjack's live fluid
		# box sets fa bit 0, as in the bridge's drill_arrows.
		var rec = cv.entities[1]
		var boxes := [[0,-2,0,"b"],[0,2,8,"b"]] if turbine else ([[0,-0.5,0,"o"]] if boiler_like else ([[0,-0.5,0,"b"]] if pump_like else [[1,-1,0,"o"]]))
		if not (turbine or boiler_like or pump_like):
			rec.extra["fa"] = 1
		rec.cover_ports = Covers.ports(boxes,TYPES[proto],int(rec.extra.get("fa",0)))
		rec.covers = 3 if turbine else 1
		return
	var mask := int(OPTIONS[option])
	if option == "ground":
		_ground_link(cv)
	else:
		var rotated := ((mask << facing) | (mask >> (4-facing))) & 15
		_pipe(cv,fitting_tile,rotated)
		if option == "window":
			cv.entities[2].extra["pw"] = 1
		for i in [0,1,3]:
			if mask & (1<<i):
				var side: int = (facing + i)%4
				_pipe(cv,fitting_tile+AXES[side],1<<((side+2)%4))
	if turbine:
		_pipe(cv,-fitting_tile,1<<facing)


func _pipe(cv: Chunk, tile: Vector2i, mask: int) -> void:
	_add(cv,"pipe",tile.x,tile.y,mask)


## Inspect the same cap and MultiMesh that ChunkView selected for this record.
func _cover_info(cv: Chunk, plane: Vector3, normal: Vector3) -> Dictionary:
	var rec = cv.entities[1]
	var drawing := ModelLibrary.drawing_pack(proto,TYPES[proto],rec.extra,rec.dir)
	var name := Covers.model_for(drawing)
	if name.is_empty() or (not pipe_pack.is_empty() and not name.ends_with("@" + pipe_pack)):
		printerr("Unexpected cover ",name," wanted ",pipe_pack)
		failed = true
		return {}
	var made := Covers.cover(name,func(n: String) -> Mesh: return ModelLibrary.mesh_for(n))
	if made.is_empty() or not cv._nodes.has(made[0]):
		printerr("Missing ChunkView cover ",name)
		failed = true
		return {}
	var mesh: Mesh = made[0]
	var mmi: MultiMeshInstance3D = cv._nodes[mesh]
	var expected := 2 if proto == "steam-engine" else 1
	if mmi.multimesh.instance_count != expected:
		printerr("Unexpected cover count ",mmi.multimesh.instance_count)
		failed = true
	var base_xf := Transform3D(Basis(Vector3.UP,-float(rec.dir)*TAU/16),Vector3(rec.pos.x,0,rec.pos.y))
	for place: Transform3D in Covers.places(rec.cover_ports,rec.covers,base_xf):
		var anchor := place * Vector3(0,0,-0.5)
		if Vector2(anchor.x-plane.x,anchor.z-plane.z).length() > SEAM_EPS:
			continue
		var offset := -INF
		for surface in mesh.get_surface_count():
			var verts: PackedVector3Array = Lods.arrays_of(mesh,surface)[Mesh.ARRAY_VERTEX]
			for point in verts:
				offset = maxf(offset,(place*point-plane).dot(normal))
		return {"model":name, "instances":mmi.multimesh.instance_count, "face_offset":offset}
	printerr("No matching cover placement ",proto," ",facing)
	failed = true
	return {}


func _ground_link(cv: Chunk) -> void:
	if not db.entities_by_name.has("pipe-to-ground"):
		var p := DB.EntityProto.new()
		p.name = "pipe-to-ground"
		p.type = p.name
		p.id = db.entities.size()+1
		p.flags = DB.flags_for_type(p.type)
		p.tile_size = Vector2i.ONE
		p.box_max = Vector2(0.5,0.5)
		p.box_min = -p.box_max
		db.entities[p.id] = p
		db.entities_by_name[p.name] = p
	var rec = mirror.Rec.new()
	rec.key = working.size()+1
	rec.unit = rec.key
	rec.chunk = cv.coord
	rec.proto_id = db.entities_by_name["pipe-to-ground"].id
	rec.pos = Vector2(16.5,16.5)+Vector2(fitting_tile)
	rec.fixed = Vector2i(rec.pos*256)
	rec.dir = ((_port_axis()+2)%4)*4
	rec.extra["pc"] = 1<<(rec.dir>>2)
	if not pipe_pack.is_empty():
		rec.extra[ModelLibrary.PACK_KEY] = pipe_pack
	working[rec.key] = 1
	cv.entities[rec.key] = rec


## Sample the plane itself to exclude adjacent bolts and footings. The legacy
## kit has offset overlapping sleeves. check_ports.py handles its detailed fit.
func _edge(cv: Chunk, key: int, plane: Vector3, normal: Vector3, expected: String) -> Dictionary:
	var rec = cv.entities[key]
	var p := db.entity(rec.proto_id)
	var pack := ModelLibrary.drawing_pack(p.name,p.type,rec.extra,rec.dir)
	var model := ModelLibrary.model_name(p.name,p.type,rec.extra,rec.dir)
	var source := str(pack.get("id",""))
	var mesh := ModelLibrary.mesh_for_entity(p.name,p.type,rec.extra,rec.dir)
	if mesh == null or (not expected.is_empty() and source != expected):
		printerr("Unexpected model ",model," in pack ",source,", expected ",expected)
		failed = true
		return {}
	var xf := cv._model_transform(p,rec)
	var lateral := normal.cross(Vector3.UP)
	var low := Vector2.INF
	var high := -Vector2.INF
	var furthest := -INF
	var band := 0.072 if source == "builtin:placeholders" else SEAM_EPS
	var samples := PackedVector2Array()
	for surface in mesh.get_surface_count():
		var verts: PackedVector3Array = Lods.arrays_of(mesh,surface)[Mesh.ARRAY_VERTEX]
		for point in verts:
			var world := xf*point
			var along := (world-plane).dot(normal)
			var side := (world-plane).dot(lateral)
			if absf(side) > 0.493 or world.y > 1.0:
				continue
			furthest = maxf(furthest,along)
			if absf(along) > band:
				continue
			samples.append(Vector2(side,world.y))
			low = low.min(Vector2(side,world.y))
			high = high.max(Vector2(side,world.y))
	if not low.is_finite():
		printerr("Empty contact band ", model)
		failed = true
		return {}
	# A rotated polygon can have a narrower bounding box at the same radius.
	var axis := (low + high)*0.5
	var radius := 0.0
	for sample in samples:
		radius = maxf(radius,sample.distance_to(axis))
	return {"model":model, "pack":source, "direction":rec.dir, "contact_offset":furthest,
		"band_radius":radius,
		"band_width":high.x-low.x, "band_height":high.y-low.y, "band_axis":(high.y+low.y)*0.5}
