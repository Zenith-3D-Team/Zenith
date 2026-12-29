extends SceneTree
## Holds the triangles of Zenith's own machines and trees: the whole model, its first lighter level and what it
## costs in a merged far chunk (far_chunks.gd Bake, both tiers), so a new model can't make a wooded or built-up base
## heavier unseen. A model over its line: make it leaner, or raise the line with the frame times that allow it.
## And --seam-levels: assembling machines 2 and 3 have two lighter levels, whose faces show a real piece of the
## texture (no smear over a seam), keep the model's outline and show its plain pieces (screw, vent, tray, ribs) as bright; without the mark they have not both.
##   godot --headless --path client -s res://tests/model_triangles_test.gd

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const Settings := preload("res://scripts/menu/settings.gd")

## Most triangles on Medium: [whole, first lighter level (0: it has none), merged near tier, merged far tier].
## (About a tenth over what they are.)
const MACHINES := {
	"assembling-machine-2": [6800, 3750, 350, 40], "assembling-machine-3": [7100, 3900, 350, 40],
	"foundry": [11800, 4800, 1500, 220], "recycler": [6500, 2850, 450, 60],
	"electromagnetic-plant": [6450, 3000, 680, 80], "big-mining-drill": [4500, 2100, 500, 60],
	"biolab": [10800, 5600, 1380, 230], "cryogenic-plant": [13600, 4800, 1100, 170],
	"biochamber": [6150, 3000, 750, 80],
	"accumulator@builtin:placeholders": [5100, 2300, 800, 100],
}
## Trees: [whole, first lighter level, merged wood, merged crown].
const TREES := {
	"tree-01": [1300, 980, 220, 140], "tree-02": [1950, 970, 268, 135], "tree-03": [1700, 1280, 342, 165],
	"tree-04": [1900, 1440, 310, 140], "tree-05": [1900, 1420, 205, 155], "tree-06": [1000, 790, 154, 120],
	"tree-07": [1950, 1480, 268, 165], "tree-08": [1850, 1400, 258, 162], "tree-09": [2400, 1820, 594, 200],
}

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	_go.call_deferred()


static func _tris(mesh: Mesh) -> int:
	var n := 0
	for i in mesh.get_surface_count():
		var c: int = (mesh as ArrayMesh).surface_get_array_index_len(i)
		n += (c if c > 0 else (mesh as ArrayMesh).surface_get_array_len(i)) / 3
	return n


## The model baked for a merged chunk.
static func _bake(far: Node, mesh: Mesh) -> FarChunks.Bake:
	far._bake_for(mesh)
	var bake: FarChunks.Bake = FarChunks._bakes[mesh]
	bake.run()
	return bake


## Every corner of a level's textured faces has the texture place of a corner of one face of the whole model, all
## three from the same face.
func _seams(name: String, mesh: ArrayMesh) -> void:
	var levels: Array = ModelLods.levels(mesh)
	check(levels.size() == 2, "%s has two lighter levels (%d)" % [name, levels.size()])
	var big := 0
	for i in mesh.get_surface_count():
		if mesh.surface_get_array_len(i) > mesh.surface_get_array_len(big):
			big = i
	var faces := {}
	var whole := ModelLods.arrays_of(mesh, big)
	for tri: Array in _uv_faces(whole):
		faces[tri] = true
	var box := _box(whole[Mesh.ARRAY_VERTEX])
	for level: Array in levels:
		var lod: ArrayMesh = level[0]
		check(lod.get_surface_count() == mesh.get_surface_count(), "%s: a level keeps every surface" % name)
		check(lod.surface_get_format(big) == mesh.surface_get_format(big), "%s: a level's vertices carry what the model's do" % name)
		var arrays := lod.surface_get_arrays(big)
		var smeared := 0
		for tri: Array in _uv_faces(arrays):
			smeared += int(not faces.has(tri))
		check(smeared == 0, "%s: %d faces of a level show no one face's texture" % [name, smeared])
		var got := _box(arrays[Mesh.ARRAY_VERTEX])
		check((got.position - box.position).length() < 0.1 and (got.end - box.end).length() < 0.1, "%s: a level has the model's outline" % name)
	_pieces_bright(name, mesh, big)
	# (The mark is what asks for them.)
	var job := ModelLods._job_for(mesh)
	job.patched = false
	job.run()
	job.run_levels()
	check(job.levels.size() < 2, "%s: not two levels with --seam-levels=off (%d)" % [name, job.levels.size()])


## From above, each plain piece the whole model shows (a link of the assemblers' screw, a slat of their vent, their
## pale tray, a rib round a cylinder) is as bright in every level: one that is gone there leaves a dark hole the eye goes to.
func _pieces_bright(name: String, mesh: ArrayMesh, big: int) -> void:
	var material: ShaderMaterial = mesh.surface_get_material(big)
	var image: Image = (material.get_shader_parameter("albedo_tex") as Texture2D).get_image()
	if image.is_compressed():
		image.decompress()
	var whole := ModelLods.arrays_of(mesh, big)
	var above := _from_above(whole)
	var plain := _plain_pieces(whole)
	var spots := {}  # piece -> its places
	for at: int in above:
		var piece := int(plain.get(above[at][1], -1))
		if piece >= 0:
			if not spots.has(piece):
				spots[piece] = []
			spots[piece].append(at)
	var levels: Array = ModelLods.levels(mesh)
	for n in levels.size():
		var arrays: Array = (levels[n][0] as ArrayMesh).surface_get_arrays(big)
		var now := _from_above(arrays)
		var seen := 0
		var changed := 0
		var worst := 0.0
		for piece: int in spots:
			if spots[piece].size() < 12:
				continue
			seen += 1
			var before := _brightness(whole, above, spots[piece], image)
			var off := absf(_brightness(arrays, now, spots[piece], image) - before) / maxf(before, 0.01)
			worst = maxf(worst, off)
			changed += int(off > 0.1)
		print("%-22s level %d: %d plain pieces seen from above, %d more than a tenth brighter or darker (worst %.0f%%)" % [
			name, n + 1, seen, changed, worst * 100.0])
		check(seen >= 20, "%s shows its plain pieces from above (%d)" % [name, seen])
		check(changed == 0, "%s: %d of its %d plain pieces changed brightness in level %d" % [name, changed, seen, n + 1])


const PER_TILE := 80
const ROW := 400


## The faces seen from straight above: place (row * ROW + column) -> [height, the face's first index, its corners' shares].
static func _from_above(arrays: Array) -> Dictionary:
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var out := {}
	for t in range(0, idx.size() - 2, 3):
		var three: Array[Vector3] = [verts[idx[t]], verts[idx[t + 1]], verts[idx[t + 2]]]
		var flat: Array[Vector2] = []
		for v in three:
			flat.append(Vector2(v.x, v.z) * PER_TILE + Vector2(ROW, ROW) / 2.0)
		var area := (flat[1] - flat[0]).cross(flat[2] - flat[0])
		if area <= 0.001:  # (facing down, or edge-on)
			continue
		var low := flat[0].min(flat[1]).min(flat[2]).ceil()
		var high := flat[0].max(flat[1]).max(flat[2]).floor()
		for y in range(int(low.y), int(high.y) + 1):
			for x in range(int(low.x), int(high.x) + 1):
				var p := Vector2(x, y)
				var b := (p - flat[0]).cross(flat[2] - flat[0]) / area
				var c := (flat[1] - flat[0]).cross(p - flat[0]) / area
				if b < 0.0 or c < 0.0 or b + c > 1.0:
					continue
				var height := three[0].y * (1.0 - b - c) + three[1].y * b + three[2].y * c
				var at := y * ROW + x
				if not out.has(at) or height > float(out[at][0]):
					out[at] = [height, t, Vector3(1.0 - b - c, b, c)]
	return out


## Mean brightness of the texture at `spots`, 0 where nothing is.
static func _brightness(arrays: Array, above: Dictionary, spots: Array, image: Image) -> float:
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var sum := 0.0
	for at: int in spots:
		if not above.has(at):
			continue
		var t := int(above[at][1])
		var share: Vector3 = above[at][2]
		var uv := uvs[idx[t]] * share.x + uvs[idx[t + 1]] * share.y + uvs[idx[t + 2]] * share.z
		sum += image.get_pixel(int(fposmod(uv.x, 1.0) * (image.get_width() - 1)), int(fposmod(uv.y, 1.0) * (image.get_height() - 1))).get_luminance()
	return sum / maxf(spots.size(), 1.0)


## A face's first index -> the piece it belongs to, for the pieces that stay whole.
static func _plain_pieces(arrays: Array) -> Dictionary:
	var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var welded: Array = ModelLods.ModelLodsMath.weld([[arrays[Mesh.ARRAY_VERTEX], arrays[Mesh.ARRAY_NORMAL], idx]])
	var remap: PackedInt32Array = welded[2]
	var parts := ModelLods.Parts.new(welded[0], welded[1])
	var faces := {}
	for t in range(0, idx.size() - 2, 3):
		var part := parts.part_of[remap[idx[t]]]
		faces[part] = int(faces.get(part, 0)) + 1
	var out := {}
	for t in range(0, idx.size() - 2, 3):
		var part := parts.part_of[remap[idx[t]]]
		if ModelLods.ModelLodsMath.stays_whole(faces[part], parts.boxes[part]):
			out[t] = part
	return out


static func _box(verts: PackedVector3Array) -> AABB:
	var box := AABB(verts[0], Vector3.ZERO)
	for v in verts:
		box = box.expand(v)
	return box


## Each face's three texture places, turned so equal faces are equal.
static func _uv_faces(arrays: Array) -> Array:
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var idx := PackedInt32Array()
	if arrays[Mesh.ARRAY_INDEX] != null:
		idx = arrays[Mesh.ARRAY_INDEX]
	else:
		idx = PackedInt32Array(range(uvs.size()))
	var out := []
	for t in range(0, idx.size() - 2, 3):
		var three := []
		for k in 3:
			three.append(Vector2i((uvs[idx[t + k]] * 4096.0).round()))
		var low := 0
		for k in 3:
			if three[k] < three[low]:
				low = k
		out.append([three[low], three[(low + 1) % 3], three[(low + 2) % 3]])
	return out


func _go() -> void:
	# (In the temp folder and removed at the end: nothing left among the player's own files.)
	var settings_file := OS.get_temp_dir().path_join("zenith-model-triangles-test-%d.cfg" % OS.get_process_id())
	Settings.use_file(settings_file)
	ModelLods.apply_quality("medium", root)
	var meshes := {}
	for name: String in MACHINES.keys() + TREES.keys():
		var mesh := ModelLibrary.mesh_for(name)
		check(mesh is ArrayMesh, "%s has a model" % name)
		if mesh is ArrayMesh:
			meshes[name] = mesh
			ModelLods.proxy_for(mesh)
	ModelLods.finish_all()
	for i in 600:
		ModelLods.poll()
		await process_frame
		if not ModelLods.busy() and ModelLods._make_pending.is_empty():
			break
	var far := FarChunks.new()
	for name: String in meshes:
		var mesh: Mesh = meshes[name]
		var tree := TREES.has(name)
		var most: Array = TREES[name] if tree else MACHINES[name]
		var levels: Array = ModelLods.levels(mesh)
		var first := _tris(levels[0][0]) if not levels.is_empty() else 0
		var bake := _bake(far, mesh)
		var merged := bake.indices.size() / 3
		var last := (bake.crown_indices.size() if tree else bake.coarse_indices.size()) / 3
		print("%-22s whole %5d, first level %4d of %d, merged %4d, %s %3d" % [name, _tris(mesh), first,
			levels.size(), merged, "crown" if tree else "far tier", last])
		check(_tris(mesh) <= int(most[0]), "%s: %d triangles whole, at most %d" % [name, _tris(mesh), most[0]])
		if int(most[1]) > 0:
			check(first > 0, "%s has a lighter level" % name)
			check(first <= int(most[1]), "%s: %d triangles in its first lighter level, at most %d" % [name, first, most[1]])
		check(merged > 0 and merged <= int(most[2]), "%s: %d triangles merged, at most %d" % [name, merged, most[2]])
		check(last > 0 and last <= int(most[3]), "%s: %d triangles in the merged %s, at most %d" % [name, last,
			"crown" if tree else "far tier", most[3]])
	far.free()
	for name: String in ModelLods.SEAM_MODELS:
		if meshes.has(name):
			_seams(name, meshes[name])
	DirAccess.remove_absolute(settings_file)
	print("model_triangles_test: %s" % ("PASS" if fails == 0 else "FAILS %d" % fails))
	quit(1 if fails else 0)
