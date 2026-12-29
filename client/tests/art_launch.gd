extends "res://tests/art_factory.gd"
## Offline art review of the real silo hatch, cargo mover, shaft and launch.
## Each clip is a fresh ChunkView. The fixture supplies only the phase messages,
## waiting mover and launch event. Zenith controls the motion and particles.
## --shots original captures placeholders. --shots clips captures Foundry.
## --shots north captures a fixed north-up launch at normal game speed.
## Include test to skip encoding. The inspection disables smoke and sparks.
## With --headless and test, check the same launch markers without reading pixels.
const Effects := preload("res://scripts/fx/fx_settings.gd")
const Rockets := preload("res://scripts/world/rockets.gd")
const CARGO := "rocket-silo-rocket"
const PAD := "rocket-silo"
const HERE := Vector2(16.5,16.5)
const OPEN := 1.0
const RAISE := OPEN + Rockets.DOOR_TIME
const READY := RAISE + Rockets.RISE_TIME
const SEND := READY + 1.75
const LIFT := SEND + Rockets.LIFT_AFTER
# With the shorter vehicle the bells reach deck height about 5 s after liftoff.
const MARKS := {"closed":0.5,"opening":3.3,"raised":13.6,"ignition":19.7,
	"ascent":26.5,"clear":27.25,"flight":30.75}
const NORTH_MARKS := {"closed":0.5,"opening":3.3,"rising":9.5,"raised":13.6,
	"ignition":19.7,"release":22.5,"ascent":26.5,"clear":27.25,"flight":30.75,"resealed":33.9}
var flight: Rockets
var clip := ""
var event_sent := false
var doors: Array = []
var crown := 0.0
var headroom := 1.0


class Site extends Node:
	var working: Dictionary
	var silo_positions := {1:HERE}
	var chunks := {}
	var entities := {}

	func unit_near(_type: String, at: Vector2, reach: float) -> int:
		return 1 if at.distance_to(HERE) < reach else 0

	func has_near(kind: String, at: Vector2, reach: float) -> bool:
		return unit_near(kind,at,reach) != 0


class Delivery extends RefCounted:
	var world := Site.new()
	var pod := MeshInstance3D.new()

	func units_of_type(kind: String) -> Array:
		return [[2,pod]] if kind == CARGO else []

	func is_fogged(_unit: int) -> bool:
		return false


func _run() -> void:
	mirror = load("res://scripts/world/world.gd")
	out = arg("out")
	base = out.path_join("launch")
	DirAccess.make_dir_recursive_absolute(base)
	fps = int(arg("fps"))
	shots = arg("shots").split(",")
	if DisplayServer.get_name() == "headless" and not shots.has("test"):
		printerr("For headless launch checks include test in --shots.")
		quit(1)
		return
	proto = PAD
	pack_id = "builtin:placeholders" if shots.has("original") else "arg"
	var packs = ModelLibrary.ModelPacks
	var extra := arg("pack") if pack_id == "arg" else ""
	packs.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], extra, true)
	packs.wait()
	packs.set_choices({PAD:pack_id})
	ModelLibrary.choices_changed([])
	pv = Preview.new()
	pv.size = Vector2(1920,1080)
	pv.turning = false
	root.add_child(pv)
	pv.viewport.scaling_3d_scale = 1.0
	await process_frame
	if await _prepare():
		var keys := ["original"] if pack_id == "builtin:placeholders" else ["working","north","factory","mechanism","inspection"]
		for key: String in keys:
			if shots.has("clips") or shots.has(key) or (shots.has("test") and not shots.has("original") and key=="working"):
				clip = key
				await _record()
				if failed:
					break
	else:
		failed = true
	animator.free()
	pv.show_model("")
	pv.queue_free()
	await process_frame
	quit(1 if failed else 0)


func _prepare() -> bool:
	# Both unqualified names are used by the actual launch, including the
	# hole and plume lookups. A stock fallback invalidates the capture.
	for key: String in [PAD,CARGO]:
		var wanted := ModelLibrary.source_of(key+"@"+pack_id)
		print(key," from ",ModelLibrary.source_of(key))
		if wanted.is_empty() or wanted != ModelLibrary.source_of(key):
			printerr("Wrong family. Expected ",wanted)
			return false
		if pack_id == "arg" and not wanted.contains(arg("pack")):
			printerr("Missing Foundry model ",key)
			return false
		var until := Time.get_ticks_msec()+30000
		while not ModelLibrary.ready(key) and Time.get_ticks_msec()<until:
			ModelLibrary.poll()
			Lods.poll()
			await process_frame
		if not ModelLibrary.ready(key) or ModelLibrary.mesh_for(key) == null:
			printerr("Missing model ",key)
			return false
	# _load_model warms the thumbnail over four rendered frames. Both meshes
	# are already loaded above, so a headless run can go straight to staging.
	if DisplayServer.get_name() != "headless" and not await _load_model("@"+pack_id):
		return false
	pv._holder.hide()
	pv._ground.hide()
	pv._spin.rotation.y = 0
	print("Shaft ",ModelLibrary.silo_hole_spec(PAD)," bells ",ModelLibrary.rocket_side_nozzles(CARGO).size())
	# The support factory uses the same surrounding entities for both versions.
	var silo := DB.EntityProto.new()
	silo.name = PAD
	silo.type = PAD
	silo.id = 1
	silo.flags = DB.flags_for_type(PAD)
	silo.tile_size = Vector2i(9,9)
	silo.box_max = Vector2(4.5,4.5)
	silo.box_min = -silo.box_max
	db.entities[1] = silo
	db.entities_by_name[PAD] = silo
	names = PackedStringArray(["assembling-machine-1","electric-furnace"])
	var temp := Chunk.new()
	clip = "factory" if shots.has("clips") or shots.has("factory") else ""
	_layout(temp,false)
	for k in 3000:
		var ready := true
		for rec in temp.entities.values():
			var p := db.entity(rec.proto_id)
			if not ModelLibrary.entity_ready(p.name,p.type,rec.extra,rec.dir):
				ready = false
		if ready:
			break
		ModelLibrary.poll()
		Lods.poll()
		await process_frame
	temp.free()
	working.clear()
	return true


func _layout(cv: Chunk, _bench: bool) -> void:
	_add(cv,PAD,0,0)
	if clip != "factory":
		return
	for sign_x in [-1,1]:
		for z in range(-15,16):
			_add(cv,"transport-belt",sign_x*6,z,0 if sign_x>0 else 8)
			_add(cv,"transport-belt",sign_x*11,z,8 if sign_x>0 else 0)
			if z%4==0:
				_add(cv,"assembling-machine-1" if sign_x>0 else "electric-furnace",sign_x*9,z)
				_add(cv,"steel-chest",sign_x*7,z)
			if z%6==0:
				_add(cv,"medium-electric-pole",sign_x*5,z)
		for x in range(-4,5):
			_add(cv,"transport-belt",x,sign_x*7,4 if sign_x>0 else 12)
			if x%2==0:
				_add(cv,"steel-chest",x,sign_x*6)


func _floor_tiles(_bench: bool) -> void:
	# The stock review floor is solid. Leave its central well open to the
	# deep shaft, with all cut edges buried under the deck.
	var slab := BoxMesh.new()
	slab.size = Vector3(1.997,0.085,1.997)
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = .87
	slab.material = mat
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = slab
	const HALF := 96  # follow the whole 36 s flight without a visible edge
	mm.instance_count = (HALF*2+1)*(HALF*2+1)-9
	var i := 0
	for x in range(-HALF,HALF+1):
		for z in range(-HALF,HALF+1):
			if abs(x)<2 and abs(z)<2:
				continue
			var y := .082+.008*fposmod(sin(x*12.9898+z*78.233)*43758.5453,1.0)
			mm.set_instance_color(i,Color(y,y*.973,y*.91))
			mm.set_instance_transform(i,Transform3D(Basis.IDENTITY,Vector3(HERE.x+2*x,-.054,HERE.y+2*z)))
			i+=1
	var floor_node := MultiMeshInstance3D.new()
	floor_node.multimesh = mm
	floor_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	factory.add_child(floor_node)


func _start() -> void:
	event_sent = false
	headroom = 1.0
	doors.clear()
	animator.set_time(0)
	flight = Rockets.new()
	var mover := Delivery.new()
	mover.world.working = working
	flight.movers = mover
	animator.world = mover.world
	animator.rockets = flight
	await _stage(false)
	factory.position = Vector3(-HERE.x,0,-HERE.y)
	mover.world.chunks[Vector2i.ZERO] = chunks[0]
	factory.add_child(mover.world)
	factory.add_child(flight)
	flight.set_process(false)
	mover.pod.mesh = ModelLibrary.mesh_for(CARGO)
	crown = mover.pod.mesh.get_aabb().end.y
	var profile := Rockets.launch_profile()
	mover.pod.position = Vector3(HERE.x,-profile.sink-profile.depth,HERE.y)
	factory.add_child(mover.pod)
	for group in chunks[0].anim_groups:
		if group.part != null and group.part.kind.begins_with("door_silo"):
			doors.append(group)
	if doors.size()!=2 or flight._vfx==null:
		printerr("Missing doors or native shaft VFX")
		failed = true
	Effects.effects_enabled = clip!="inspection"
	seed(375)
	_step(0,0)
	if DisplayServer.get_name() != "headless":
		for i in 10:
			await RenderingServer.frame_post_draw


func _step(t: float, dt: float) -> void:
	var phase := 1
	if t >= OPEN:
		phase = Rockets.SILO_OPENING
	if t >= RAISE:
		phase = Rockets.SILO_RISING
	if t >= READY:
		phase = Rockets.SILO_UP
	if t >= LIFT+5:
		phase = Rockets.SILO_CLOSING
	if t >= LIFT+12:
		phase = 0
	animator.set_time(t)
	if working[1]!=phase:
		working[1] = phase
		animator.state_changed(chunks[0].entities[1])
	if t >= SEND and not event_sent:
		event_sent = true
		flight._on_launch(1,HERE,"")
		if flight._launches.is_empty() or flight._launches[0]["node"].get_child(0).mesh != ModelLibrary.mesh_for(CARGO):
			printerr("Launch mesh fallback")
			failed = true
			return
	flight._process(dt)
	for group in doors:
		group.look = 0
		animator._hatch(group,dt)
	_frame(t)


func _frame(t: float) -> void:
	var yaw := -30.0
	var pitch := 44.0
	var extent := 11.8
	var center := Vector3(0,.8,0)
	if clip == "factory":
		pitch = 51
		yaw = -15
		extent = 18
	elif clip == "north":
		# +Z is south. Align the projected east-west door tracks to the horizon.
		yaw = 0
		pitch = 45
		extent = 10.4
		center.y = 1.3
	elif clip == "mechanism":
		pitch = 66
		yaw = -5
		extent = 7.95
	else:
		var pull := smoothstep(LIFT+1,LIFT+7,t)
		# Identical tracking for both packs. Leave space above the longer
		# cargo fairing while keeping the flare below the engines visible.
		var travel := Rockets.climb_at(maxf(0,t-LIFT))-Rockets.launch_profile().sink
		var track := .5*(travel+sqrt(travel*travel+3.5))
		center.y += track+8.5*pull
		extent += 15.75*pull
		pitch -= 15.0*pull
		if clip=="inspection":
			yaw = lerpf(5,-35,smoothstep(27,34,t))
			pitch = 49
			center.y = .8+.77*smoothstep(0,5,track)*(1.0-smoothstep(7,16,track))
			extent = 11.3
	var arm := Vector3(0,sin(deg_to_rad(pitch)),cos(deg_to_rad(pitch))).rotated(Vector3.UP,deg_to_rad(yaw))
	var camera := pv._camera
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = extent
	camera.position = center+arm*53
	camera.look_at(pv._world.to_global(center),Vector3.UP)
	camera.near = .1
	camera.far = 320
	pv._sun.directional_shadow_max_distance = 84
	if clip in ["original","working"] or (clip == "north" and t <= LIFT):
		var vehicle: Node3D = flight._launches[0]["node"] if event_sent else flight.movers.pod
		var nose := vehicle.global_position+Vector3.UP*crown
		var row := camera.unproject_position(nose).y/pv.viewport.size.y
		headroom = minf(headroom,row)
		if row < .02:
			printerr("Insufficient rocket headroom at ",t,": ",row)
			failed = true


func _aperture() -> float:
	var fraction := -1.0
	for door in doors:
		var state := animator._state(door.keys[0])
		var motion := animator._linear(state,door.part,false,false)
		var amount := Anim._amount(motion,door.part,animator._time)
		if fraction >= 0 and absf(fraction-amount)>.001:
			printerr("Door halves disagree")
			failed = true
		fraction = amount
	return fraction


func _record() -> void:
	await _start()
	if not failed:
		await _encode()
	Effects.effects_enabled = true
	flight.reset()
	animator.world = null
	animator.rockets = null
	_clear_stage()
	await process_frame


func _encode() -> void:
	var test := shots.has("test")
	var headless := DisplayServer.get_name() == "headless"
	var path := base.path_join(clip+".mp4")
	var ff := {}
	if not test:
		ff = OS.execute_with_pipe("ffmpeg.exe", PackedStringArray([
			"-hide_banner","-loglevel","error","-y","-f","rawvideo","-pixel_format","rgba",
			"-video_size","1920x1080","-framerate",str(fps),"-i","pipe:0",
			"-c:v","h264_nvenc","-preset","p5","-cq","17","-b:v","0",
			"-pix_fmt","yuv420p","-movflags","+faststart",path]),true)
		if ff.is_empty():
			printerr("Unable to start ffmpeg.")
			failed = true
			return
	var rate := .5 if clip in ["inspection","mechanism"] else 2.0
	var frames := fps*int({"mechanism":16,"inspection":14,"north":36}.get(clip,18))
	var points := MARKS
	var lead := 0
	var label := "original-" if clip == "original" else ""
	if clip=="north":
		rate = 1.0
		label = "north-"
		points = NORTH_MARKS
	elif clip=="mechanism":
		points = {"mechanism":3.3}
	elif clip=="factory":
		points = {"factory":13.5,"factory-flight":26.75}
	elif clip=="inspection":
		points = {"inspection":29.25,"closing":30.75,"resealed":33.9}
		lead = roundi(27*fps/rate)
		for j in lead:
			_step(rate*j/fps,rate/fps)
	var marks := {}
	for key in points:
		marks[roundi(float(points[key])*fps/rate)] = label+str(key)
	var stats := {}
	var started := Time.get_ticks_msec()
	for i in frames:
		var t := rate*(i+lead)/fps
		_step(t,rate/fps)
		if failed:
			break
		if test and not marks.has(i+lead):
			continue
		var image: Image
		if not headless:
			await RenderingServer.frame_post_draw
			image = pv.viewport.get_texture().get_image()
		if marks.has(i+lead):
			var prefix := str(marks[i+lead])
			if not headless and image.save_png(base.path_join(prefix+".png")) != OK:
				failed = true
			var root_mesh: Node3D = flight.movers.pod if not event_sent else flight._launches[0]["node"]
			stats[prefix] = {"time":t,"open":_aperture(),"height":root_mesh.position.y,"phase":working[1],
				"lift":flight._silos[1]["lift"], "clamps":flight._silos[1]["clamps"],
				"smoke":flight._vfx.smoke_count(),"sparks":flight._vfx.spark_count()}
			print(prefix," ",stats[prefix])
			_check_marker(prefix.trim_prefix(label),stats[prefix])
		if not test:
			if image.get_format()!=Image.FORMAT_RGBA8:
				image.convert(Image.FORMAT_RGBA8)
			if not ff["stdio"].store_buffer(image.get_data()):
				printerr("Video pipe failed ",ff["stderr"].get_line())
				failed = true
				break
	if not test:
		ff["stdio"].close()
		while OS.is_process_running(int(ff["pid"])):
			await process_frame
	var report := {"seconds":float(frames)/fps,"frames":frames,"rate":rate,"test":test,"headless":headless,
		"pack":pack_id,"nozzles":ModelLibrary.rocket_side_nozzles(CARGO).size(),
		"shaft":str(ModelLibrary.silo_hole_spec(PAD)),"marks":stats}
	if headroom < 1:
		report["min_nose_margin"] = headroom
		report["nose_at_ready"] = crown-Rockets.launch_profile().sink
	var file := FileAccess.open(base.path_join(clip+".json"),FileAccess.WRITE)
	file.store_string(JSON.stringify(report,"  "))
	file.close()
	print(clip, " complete in ",Time.get_ticks_msec()-started," ms")


func _check_marker(key: String, values: Dictionary) -> void:
	var aperture := float(values["open"])
	var height := float(values["height"])
	var okay := true
	match key:
		"closed":
			okay = aperture == 0 and values["lift"] == 0
		"opening","mechanism":
			okay = aperture > 0.4 and aperture < 0.65 and values["lift"] == 0
		"rising":
			okay = aperture == 1 and values["lift"] > 0 and values["lift"] < 1
		"raised","factory":
			okay = aperture == 1 and values["lift"] == 1 and values["clamps"] == 1
		"ignition":
			okay = aperture == 1 and values["clamps"] == 0 and values["smoke"] > 0
		"release":
			okay = aperture == 1 and values["clamps"] == 0 and height > -Rockets.launch_profile().sink
		"ascent":
			okay = aperture == 1 and height > -Rockets.launch_profile().sink and height < 0
		"factory-flight":
			okay = aperture == 1 and height > -6 and height < 0 and values["smoke"] > 0
		"clear":
			okay = aperture == 1 and height > 0 and values["smoke"] > 0
		"inspection":
			okay = height > 0 and values["smoke"] == 0
		"resealed":
			okay = aperture == 0 and values["lift"] == 0 and (clip=="north" or values["smoke"] == 0)
		"closing","flight":
			okay = aperture > 0 and aperture < 0.5 and height > 15 and values["lift"] == 0
	if not okay:
		printerr("Unexpected state at ",key,": ",values)
		failed = true
