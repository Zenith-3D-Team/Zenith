extends "res://tests/art_capture.gd"
## Offline probe. Read back each bound local texture once, including its mip chain.
## No global environment, allocation padding, render targets or graphics driver overhead.
const Lods := preload("res://scripts/world/model_lods.gd")
const SLOTS := ["albedo_tex", "normal_tex", "orm_tex", "occlusion_tex", "emission_tex",
	"albedo_tex_nearest", "orm_tex_nearest", "bake_tex", "leaf_atlas", "material_rows"]
const PIXELS := [256.0, 128.0, 64.0, 32.0, 16.0, 8.0, 4.0, 2.0, 1.0]
var reads := {}  # Keep resources alive so a freed texture's RID is never counted as shared.
var unique := {"before": {}, "after": {}}


func _run() -> void:
	out = arg("out")
	names = arg("models-set").split(",")
	var mp = ModelLibrary.ModelPacks
	mp.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], arg("pack"), true)
	mp.wait()
	ModelLibrary.choices_changed([])
	pv = Preview.new()
	pv.size = Vector2(1920, 1080)
	pv.turning = false
	pv.viewport.scaling_3d_scale = 1.0
	root.add_child(pv)
	await process_frame
	Lods.apply_quality("medium", pv.viewport)
	for name: String in names:
		proto = name
		base = out.path_join(proto)
		DirAccess.make_dir_recursive_absolute(base)
		var result := {}
		for version: String in ["before", "after"]:
			if await _load_model("@arg" if version == "after" else "@" + _baseline_pack()):
				result[version] = await _measure(version)
		_save(base.path_join("memory.json"), result)
	var totals := {}
	for version: String in ["before", "after"]:
		var bytes := 0
		for row: Dictionary in unique[version].values():
			bytes += int(row["bytes"])
		totals[version] = {"textures": unique[version].size(), "bytes": bytes}
	print("Combined unique texture payloads ", totals)
	_save(out.path_join("memory.json"), totals)
	pv.show_model("")
	pv.queue_free()
	await process_frame
	quit(1 if failed else 0)


func _save(path: String, data: Dictionary) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		printerr("Cannot write ", path)
		failed = true
		return
	f.store_string(JSON.stringify(data, "  "))


func _measure(version: String) -> Dictionary:
	var meshes := [pv.shown_mesh]
	var proxies := [Lods.proxy_for(pv.shown_mesh)]
	var textures := {}
	for part: ModelLibrary.AnimPart in ModelLibrary.parts_for(pv.model):
		if part.mesh != null:
			meshes.append(part.mesh)
			proxies.append(Lods.proxy_for(part.mesh) if Lods.part_has_levels(part) else null)
	for mesh: ArrayMesh in meshes:
		_bindings(mesh, textures)
	while Lods.busy():
		Lods.poll()
		await process_frame
	var levels := []
	var shadow := 0
	for i in meshes.size():
		var mesh: ArrayMesh = meshes[i]
		var proxy: ArrayMesh = proxies[i]
		var tris := _tris(mesh)
		shadow += _tris(proxy) if proxy != null and Lods.is_ready(proxy) else tris
		var chain := [{"triangles": tris}]
		for level: Array in Lods.levels(mesh):
			var error := Lods.switch_error(level)
			chain.append({"triangles": _tris(level[0]), "error": error,
				"outward_px_per_tile": Lods.lod_threshold / (error * Lods.HYSTERESIS),
				"inward_px_per_tile": Lods.lod_threshold / error})
		levels.append(chain)
	var sweep := {}
	for pixels: float in PIXELS:
		var count := 0
		for i in meshes.size():
			var lod := Lods.level_for(Lods.levels(meshes[i]), 0, Lods.lod_threshold / pixels)
			count += int(levels[i][lod]["triangles"])
		sweep[str(int(pixels))] = count
	var total := 0
	var baked := 0
	for tex: Texture2D in textures:
		var row: Dictionary = textures[tex]
		unique[version][tex] = row
		total += int(row["bytes"])
		if row["slot"] == "bake_tex":
			baked += int(row["bytes"])
	print(pv.model, " bytes ", total, " baked ", baked, " shadow ", shadow, " view ", sweep)
	return {"texture_bytes": total, "bake_bytes": baked, "textures": textures.values(),
		"lod_quality": Lods.quality_name, "lod_chains": levels, "shadow_base_triangles": shadow,
		"triangles_by_px_per_tile": sweep}


func _bindings(mesh: ArrayMesh, textures: Dictionary) -> void:
	for i in mesh.get_surface_count():
		var mat := mesh.surface_get_material(i) as ShaderMaterial
		if mat == null:
			continue
		for key: String in SLOTS:
			var tex := mat.get_shader_parameter(key) as Texture2D
			if tex == null or textures.has(tex):
				continue
			if not reads.has(tex):
				var img := tex.get_image()
				if img == null or img.is_empty():
					printerr("No texture readback ", pv.model, " ", key)
					failed = true
					continue
				reads[tex] = {"id": reads.size(), "slot": key, "bytes": img.get_data_size(),
					"width": img.get_width(), "height": img.get_height(), "mips": img.get_mipmap_count() + 1,
					"format": img.get_format(), "compressed": img.is_compressed()}
			textures[tex] = reads[tex]


static func _tris(mesh: ArrayMesh) -> int:
	var count := 0
	for i in mesh.get_surface_count():
		var n := mesh.surface_get_array_index_len(i)
		count += (n if n > 0 else mesh.surface_get_array_len(i)) / 3
	return count
