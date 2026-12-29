extends SceneTree
## The lighter levels of Zenith's own machines and their moving parts (model_lods.gd PATCHED_PIXELS, PART_MODELS).
## --gear-levels: every corner of a part's lighter level is one of the part's own, with its bones, so it moves the same;
## at several moments of the movement the level covers the same and is as bright, and it comes in where the body's does.
## And what a chunk draws of them: per machine, its body's and its parts' triangles, close up and in a
## view 60 tiles high (18 pixels a tile), where they drew 1.6 times the triangles of 0.3.3's models before.
##   godot --headless --path client -s res://tests/machine_part_levels_test.gd

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Triangles := preload("res://tests/model_triangles_test.gd")

const MOMENTS := 5
## Triangles a machine at rest may draw at 18 pixels a tile (body and parts), and the least it draws at 60 (whole).
const DRAWN_FAR := {"assembling-machine-2": 3600, "assembling-machine-3": 4500}
const DRAWN_NEAR := {"assembling-machine-2": 8000, "assembling-machine-3": 9500}
## Share of a part's outline missing or added, at most (small gears: their teeth's edges, under a pixel at that size).
const PART_CHANGED := 0.09
const PART_BRIGHTNESS := 0.1

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	_go.call_deferred()


## The arrays with their vertices moved as the shader does at `frame` (anim_baked).
static func _moved(arrays: Array, bake: Dictionary, frame: int) -> Array:
	var image: Image = bake["image"]
	var skin: PackedFloat32Array = arrays[Mesh.ARRAY_CUSTOM3]
	var verts: PackedVector3Array = (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).duplicate()
	for v in verts.size():
		var at := Vector3.ZERO
		var total := 0.0
		for k in 4:
			var code := skin[v * 4 + k]
			var weight := (code - floorf(code)) / 0.999
			if weight <= 0.0:
				continue
			var p := Vector3.ZERO
			for row in 3:
				var m := image.get_pixel(int(floorf(code)) * 3 + row, frame)
				p[row] = m.r * verts[v].x + m.g * verts[v].y + m.b * verts[v].z + m.a
			at += p * weight
			total += weight
		if total > 0.0:
			verts[v] = at / total
	var out := arrays.duplicate()
	out[Mesh.ARRAY_VERTEX] = verts
	return out


## Centred, seen from the usual camera's side (55 degrees down).
static func _towards_camera(arrays: Array, middle: Vector3) -> Array:
	var turn := Basis(Vector3.RIGHT, deg_to_rad(35.0))
	var verts: PackedVector3Array = (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).duplicate()
	for i in verts.size():
		verts[i] = turn * (verts[i] - middle)
	var out := arrays.duplicate()
	out[Mesh.ARRAY_VERTEX] = verts
	return out


static func _corner_key(arrays: Array, v: int) -> Array:
	return [Vector3i(((arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array)[v] * 2000.0).round()),
		Array((arrays[Mesh.ARRAY_CUSTOM3] as PackedFloat32Array).slice(v * 4, v * 4 + 4))]


func _part(name: String, part, body_levels: Array) -> void:
	var mesh: ArrayMesh = part.mesh
	var levels: Array = ModelLods.levels(mesh)
	check(levels.size() == 1, "%s: a moving part of %d triangles has one lighter level (%d)" % [name, ModelLods._triangles(mesh), levels.size()])
	if levels.is_empty():
		return
	var ratio := ModelLods.switch_error(levels[0]) / ModelLods.switch_error(body_levels[0])
	check(ratio > 0.8 and ratio < 1.25, "%s: a part changes where its body does (%.2f)" % [name, ratio])
	var whole := ModelLods.arrays_of(mesh, 0)
	var corners := {}
	for v in (whole[Mesh.ARRAY_VERTEX] as PackedVector3Array).size():
		corners[_corner_key(whole, v)] = true
	var image: Image = ((mesh.surface_get_material(0) as ShaderMaterial).get_shader_parameter("albedo_tex") as Texture2D).get_image()
	if image.is_compressed():
		image.decompress()
	var frames := int(part.bake["frames"])
	var last := ModelLods._triangles(mesh)
	for n in levels.size():
		var lod: ArrayMesh = levels[n][0]
		check(lod.surface_get_format(0) == mesh.surface_get_format(0), "%s: a part's level carries what the part does" % name)
		var arrays := lod.surface_get_arrays(0)
		var strange := 0
		for v in (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size():
			strange += int(not corners.has(_corner_key(arrays, v)))
		check(strange == 0, "%s: %d corners of a part's level have another place or other bones" % [name, strange])
		var tris := ModelLods._triangles(lod)
		check(tris < last, "%s: each level is lighter" % name)
		last = tris
		var worst := 0.0
		var worst_light := 0.0
		for moment in MOMENTS:
			var frame := (frames - 1) * moment / MOMENTS
			var posed := _moved(whole, part.bake, frame)
			var middle := Triangles._box(posed[Mesh.ARRAY_VERTEX]).get_center()
			posed = _towards_camera(posed, middle)
			var posed_level := _towards_camera(_moved(arrays, part.bake, frame), middle)
			var above := Triangles._from_above(posed)
			var now := Triangles._from_above(posed_level)
			var off := 0
			for at: int in above:
				off += int(not now.has(at))
			for at: int in now:
				off += int(not above.has(at))
			worst = maxf(worst, float(off) / maxf(above.size(), 1.0))
			var before := Triangles._brightness(posed, above, above.keys(), image)
			var light := Triangles._brightness(posed_level, now, now.keys(), image)
			worst_light = maxf(worst_light, absf(light - before) / maxf(before, 0.01))
		print("%-22s moving part of %4d triangles, level %d: %4d; at %d moments its outline is at most %.1f%% off, its brightness %.1f%%" % [
			name, ModelLods._triangles(mesh), n + 1, tris, MOMENTS, worst * 100.0, worst_light * 100.0])
		check(worst <= PART_CHANGED, "%s: a part's level %d is %.1f%% off its outline" % [name, n + 1, worst * 100.0])
		check(worst_light <= PART_BRIGHTNESS, "%s: a part's level %d is %.1f%% brighter or darker" % [name, n + 1, worst_light * 100.0])


## What the chunk's own MultiMeshes draw of a machine, close up and far off.
func _drawn(name: String) -> void:
	var ChunkView: GDScript = load("res://scripts/world/chunk_view.gd")
	var WorldMirror: GDScript = load("res://scripts/world/world.gd")
	var protos = load("res://scripts/world/protos.gd").new()
	protos.add_entities([[7, name, "assembling-machine", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 3, 3]])
	var cv = ChunkView.new()
	root.add_child(cv)
	for i in 4:
		var rec = WorldMirror.Rec.new()
		rec.key = 100 + i
		rec.unit = 100 + i
		rec.proto_id = 7
		rec.pos = Vector2(3.5 + i * 4.0, 3.5)
		cv.entities[rec.key] = rec
	for i in 120:
		await cv.build_entities(protos, {})
		if not cv.waiting_models:
			break
		ModelLibrary.poll()
		await process_frame
	var seen := {}
	for px: float in [60.0, 18.0]:
		var allowed := ModelLods.lod_threshold / px
		for i in 8:
			cv.update_lods(Vector3(8.0, 40.0, 8.0), -1.0, allowed, 1.0)
		var view := 0
		for node: MultiMeshInstance3D in cv._instances:
			if not node.visible or node.multimesh.mesh == null:
				continue
			check(node.multimesh.instance_count == 4, "%s: each of its meshes is drawn once a machine" % name)
			view += ModelLods._triangles(node.multimesh.mesh)
		seen[px] = view
		print("%-22s drawn at %d px a tile: %d triangles a machine" % [name, int(px), view])
	check(int(seen[60.0]) >= int(DRAWN_NEAR[name]), "%s is drawn whole close up (%d triangles)" % [name, seen[60.0]])
	check(int(seen[18.0]) <= int(DRAWN_FAR[name]), "%s: %d triangles drawn at 18 px a tile, at most %d" % [name, seen[18.0], DRAWN_FAR[name]])
	cv.queue_free()


func _go() -> void:
	# (In the temp folder and removed at the end: nothing left among the player's own files.)
	var settings_file := OS.get_temp_dir().path_join("zenith-machine-part-levels-test-%d.cfg" % OS.get_process_id())
	Settings.use_file(settings_file)
	ModelLods.apply_quality("medium", root)
	for name: String in ModelLods.PART_MODELS:
		ModelLods.proxy_for(ModelLibrary.mesh_for(name))
		for part in ModelLibrary.parts_for(name):
			ModelLods.proxy_for(part.mesh)
	ModelLods.finish_all()
	for i in 600:
		ModelLods.poll()
		await process_frame
		if not ModelLods.busy() and ModelLods._make_pending.is_empty():
			break
	for name: String in ModelLods.PART_MODELS:
		var marked := 0
		for part in ModelLibrary.parts_for(name):
			if part.mesh.has_meta(ModelLods.PART_META):
				marked += 1
				_part(name, part, ModelLods.levels(ModelLibrary.mesh_for(name)))
		check(marked > 0, "%s has moving parts with lighter levels" % name)
	for name: String in ModelLods.PART_MODELS:
		await _drawn(name)
	DirAccess.remove_absolute(settings_file)
	print("machine_part_levels_test: %s" % ("PASS" if fails == 0 else "FAILS %d" % fails))
	quit(1 if fails else 0)
