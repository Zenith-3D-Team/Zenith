extends RefCounted
## Levels of detail for the models in chunks (chunk_view.gd), made on worker threads:
##
## - A shadow stand-in per model: the same shape welded to bare positions, with Godot's automatic
##   LODs, drawn only into the sun's shadow map. The shadow pass drew every caster in view about
##   four times (once per shadow split): on a 20,000-entity base 20 million triangles a frame
##   against 0.5 million in the view itself.
## - Levels of the model itself, as shipped games switch them: each surface simplified as welded
##   positions (its faces are split by part colours and hard edges, which left Godot's own
##   simplifier nothing to merge), every corner of a simplified triangle taking the model's own vertex
##   there whose normal fits the triangle best. A simplification is kept only if it keeps the
##   surface's silhouette and every part big enough to see where it would be drawn (thin poles,
##   bands, arms), and a level only if it adds no coplanar faces (z-fighting) to the model. Up to
##   MAX_LEVELS whole meshes come of it, each with its own compact vertex data, and each chunk picks
##   one per model itself (chunk_view.gd update_lods): by the size of a screen pixel at the chunk's
##   nearest point (camera distance, field of view, window height), against Settings > Graphics >
##   Level of detail's pixels of error, with HYSTERESIS so a level doesn't pop back and forth at one
##   distance, and a dithered cross-fade over FADE_SECONDS. Godot's own mesh LODs did none of that
##   (a whole chunk's instances popped at once, at the same distance either way). The chunk's
##   MultiMesh keeps its instances and only its mesh changes, so machines' states and moving parts
##   (instance data, parts drawn whole) stay in step whatever level the body is at.
##
## Modellers' textured models (their own base colour texture: models/ or FUE5's) are simplified
## differently, as engines simplify textured meshes: welding positions alone joined vertices across
## UV seams, so a simplified corner took one side's UV and the texture smeared over the other's
## faces (a modeller's belts and splitters went flat and muddy one level down). Their surfaces go to
## Godot's simplifier as they are, with their UVs: it keeps vertices of different UVs or normals
## (TEXTURED_MERGE_ANGLE) apart, so seams and hard edges stay, and every LOD index is a vertex of the
## model's own, its UV and material with it. They keep more (TEXTURED_FLOORS) and switch only once the
## model is small on screen (TEXTURED_PIXELS) as well as within the error allowed.
##
## Welding and simplifying take up to ~25 ms a model, the checks about as much again; until a
## model's job is done its chunks draw it whole and it casts its own shadow.

const Switches := preload("res://scripts/switches.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const Workers := preload("res://scripts/world/workers.gd")
const OpaqueFade := preload("res://scripts/world/opaque_fade.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

## --tree-shadow-decimate=off: keep all non-core leaf cards in tree shadow stand-ins (50% decimation off).
static var tree_shadow_decimate: bool:
	get:
		return Job.decimate_cards
	set(v):
		Job.decimate_cards = v
## --tree-impostor=off: restore legacy 3-tier card LODs and decimated card shadow stand-ins.
static var tree_impostor: bool:
	get:
		return Job.impostor
	set(v):
		Job.impostor = v
## --tree-hull-lod=off: disable low-poly lit crown_hull impostor LOD tier past ~80-100 px screen height.
static var tree_hull_lod: bool:
	get:
		return Job.hull_lod
	set(v):
		Job.hull_lod = v
## --shadow-proxy-lod1=off: keep 0%-decimated welded LOD 0 as shadow stand-in base index buffer.
static var shadow_proxy_lod1: bool:
	get:
		return Job.proxy_lod1
	set(v):
		Job.proxy_lod1 = v
## Surfaces smaller than this keep their own shadow and get no LODs: they would save next to nothing.
const MIN_TRIANGLES := 200
## Jobs at once (terrain meshing shares the worker pool).
const JOBS := 2
## Simplified versions kept per surface, finest first.
const MAX_LODS := 4
## Levels a model gets (besides itself): each at least LEVEL_STEP times the error of the one before
## and with at least LEVEL_SAVING fewer triangles, so a switch is worth its pop.
const MAX_LEVELS := 3
const LEVEL_STEP := 2.0
const LEVEL_SAVING := 0.2
## A coarser level is taken once its error is this much inside what the view allows, a finer one as
## soon as the coarser's error isn't: about 20% of the distance between switching in and out.
const HYSTERESIS := 1.2
## Seconds a level switch cross-fades (a screen-door dither, factorio_material.gdshaderinc
## f3d_lod_fade).
const FADE_SECONDS := 0.3
## Silhouette and thin parts: a simplification must keep every connected part at least
## KEEP_PARTS times its error long, and each part's (and the surface's) bounds within
## BOUNDS_SLACK times its error.
const KEEP_PARTS := 3.0
const BOUNDS_SLACK := 1.5
## Coplanar faces: within this distance (tiles) of the same plane; a level may have up to
## COPLANAR_SHARE more overlap than the model itself has, plus this (square tiles).
const COPLANAR_EPS := 0.003
const COPLANAR_SLACK := 0.0005
const COPLANAR_SHARE := 0.1
## Textured models: far-only LODs (TEXTURED_PIXELS) keep UV seams locked, so simplifying across
## many UV charts adds tiny sub-pixel seam slivers; allow up to this share of total surface area.
const TEXTURED_COPLANAR_AREA := 0.003
## Textured models: vertices whose normals differ by more than this (degrees) stay apart (hard edges).
const TEXTURED_MERGE_ANGLE := 60.0
## Textured models: the least share of the model's triangles each level keeps (so at most this many
## levels); a surface's simplification under the last share isn't used at all.
const TEXTURED_FLOORS := [0.3, 0.15]
## Textured models: each level is drawn only once the model's longest side is at most this many
## pixels on screen (counted against Level of detail's pixels of error: lod_threshold 1 is High).
const TEXTURED_PIXELS := [64.0, 32.0]
## High-triangle textured models (FUE5's ~10k-tri buildings): allow a third level down to 7%
## and pick switch size from triangle density (~4 sq px per triangle, capped at TEXTURED_MAX_PIXELS
## so close-up models stay whole). --textured-lod=legacy restores fixed [64, 32] px and [0.3, 0.15].
const TEXTURED_DENSE_TRIS := 5000
const TEXTURED_DENSE_FLOORS := [0.3, 0.15, 0.07]
const TEXTURED_DENSE_PIXELS := [64.0, 32.0, 16.0]
const TEXTURED_PX_PER_TRI := 4.0
const TEXTURED_MAX_PIXELS := 256.0
## Zenith's own textured models whose many texture seams hold nearly every edge, so the ways above give them no level or
## only ones far off the model's shape (assembling machine 2: first at 1860 of 6130 triangles, over a tile off):
## simplified as if they had no seams, each face left then drawn with the texture of one it stands for
## (ModelLodsMath.patched_levels), from these many pixels of the model's longest side on (as TEXTURED_PIXELS). The second
## has to be in by a view 60 tiles high (18 pixels a tile): measured there on a GTX 1070, a bus base's frame takes
## 0.73 ms less (p50 30.27 to 29.55, what 0.3.3's models give) than with 20 and no level for the gears (PART_MODELS).
## Only models looked at with it: the asteroid collector's cover got a notch and the fusion reactor stray lamps.
## model_library.gd marks them (SEAM_META). `--seam-levels=off`: such a model stays whole, as before.
const SEAM_MODELS := ["assembling-machine-2", "assembling-machine-3"]
const PATCHED_PIXELS := [36.0, 28.0]
## A piece of such a model with at most this many triangles (a plain block: the links of the assemblers' bright
## screw, the slats of their vent) stays whole in every level: a lighter one is a loose face or nothing at all.
const PATCHED_BLOCK_TRIS := 12
## So does a large plain one: at most this many triangles, at least so many tiles long (their pale tray).
const PATCHED_TRAY_TRIS := 28
const PATCHED_TRAY_LONG := 0.4
## And a thin round rib (those round their cylinder): with fewer sides its flats sink into what it goes round.
const PATCHED_RIB_TRIS := 36
const PATCHED_RIB_THIN := 0.05
const PATCHED_RIB_LONG := 0.3
const SEAM_META := &"f3d_seam_levels"
static var seam_levels := Switches.on("--seam-levels")
## Zenith's own machines whose moving parts (gears, wheels) of at least PART_LEAST triangles get one lighter level the
## patched way too, at the size their body gets its first (PATCHED_PIXELS of the body's longest side, as heavy as the
## body: heavy_scale), so both change together. A second put their outline up to a third off; so not the EM plant's gear
## either (16% off with one; its rotor has a level of its own).
## Their bone data comes with each vertex, and vertices of different bones stay apart, so they move the same.
## PART_META on a part's mesh: [the body's longest side, its heavy_scale]. `--gear-levels=off`: as before.
const PART_MODELS := ["assembling-machine-2", "assembling-machine-3"]
const PART_LEAST := 300
const PART_META := &"f3d_part_levels"
static var gear_levels := Switches.on("--gear-levels")
static var textured_density_lod := not (Switches.has("--textured-lod=legacy"))
## Heavy models (assembler 13.9k triangles, beacon 9.9k, roboport 9.8k, medium pole 2.5k): each
## level's switch error is divided by sqrt(triangles / HEAVY_REF_TRIS), at most HEAVY_MAX_SCALE, so
## the model drops to its lighter levels at a smaller size on screen (up close it is unchanged:
## a model under HEAVY_REF_TRIS has no change). --heavy-lods=off keeps the old thresholds.
const HEAVY_REF_TRIS := 1000.0
const HEAVY_MAX_SCALE := 3.5
## Textured models of at least this many triangles get a fourth, coarsest level (3% of the
## triangles, switched in at a sixth of the first level's size, like the others by density).
const HEAVY_EXTRA_TRIS := 8000
const HEAVY_EXTRA_FLOOR := 0.03
const HEAVY_EXTRA_PIXELS := 8.0
static var heavy_lods: bool:
	get:
		return Job.heavy
	set(v):
		Job.heavy = v
## Card-level view LODs for trees: drop whole leaf cards evenly across the crown and scale the
## surviving ones about their own centres so normals and lighting stay steady without flicker.
## Each entry is [keep every Nth card, scale factor, High pixel switch height, Med/Low pixel floor,
## bark/core max error share of longest side].
## --tree-lod=off keeps tree crowns whole in view as before.
## --tree-impostor=off restores LEGACY_TREE_LOD_TIERS (3 tiers).
const TREE_LOD_TIERS := [
	[2, 1.25, 190.0, 260.0, 0.08],
	[4, 1.45, 125.0, 185.0, 0.15],
	[8, 1.65, 80.0, 130.0, 0.25],
	[16, 2.00, 48.0, 95.0, 0.55],
]
const LEGACY_TREE_LOD_TIERS := [
	[2, 1.25, 190.0, 260.0, 0.08],
	[4, 1.45, 100.0, 150.0, 0.15],
	[8, 1.65, 55.0, 85.0, 0.25],
]
const TREE_MIN_CARDS := 8
const TREE_SHADOW_WOOD_ERR := 0.55
## How far a tree's trunk, branches and twigs may lie from the model's in its shadow stand-in
## (ModelLodsMath.thin_wood), as a share of its longest side: 0.12 tiles on a 6-tile tree.
## TREE_SHADOW_WOOD_ERR is the simplifier's own error in tiles instead, which counts turned normals
## too: it let the old trees' second step through, but nothing for the Nauvis trees' many thin
## branches, whose shadows then drew every bark triangle.
const TREE_SHADOW_TUBE_ERR := 0.02
## The first of TREE_LOD_TIERS whose bark is thinned the same way, by that tier's own error (a pixel on
## High): the tree is under about 130 pixels tall there. Nearer tiers keep the bark as it was.
const TREE_THIN_TIER := 2
static var tree_lods := Switches.on("--tree-lod")
## The custom channel formats in a surface's format, which add_surface_from_arrays needs again.
const CUSTOM_FORMATS := 0xFFF << Mesh.ARRAY_FORMAT_CUSTOM_BASE
## Meta on an ArrayMesh holding its surfaces' arrays on the CPU (model_library.gd keeps them):
## Mesh.surface_get_arrays reads them back from the GPU, which stalls the frame.
const ARRAYS_META := &"f3d_arrays"
## Meta on a model's merged material: its rows' materials (material_rows.gd).
const ROWS_META := &"f3d_rows"
const ROW_EDITED_META := &"f3d_row_edited"
## The leaf cards' shader (model_library.gd): a tree's crown, which casts its own stand-in (crown_arrays).
const LeafShader := preload("res://shaders/factorio_material_leaf.gdshader")
const ThrusterPlumeShader := preload("res://shaders/thruster_plume.gdshader")
## A pack supplies a complete solid crown alongside the cutout cards on this surface.
## Keep the cards through the last view level. FarChunks then batches the solid part.
const CANOPY_PREFIX := "leafcard-canopy-"
const FAR_CANOPY_META := &"f3d_far_canopies"
## With no solid core in view, retain more small cutouts as each tier drops cards.
const CANOPY_CARDS := [[2, 1.25], [3, 1.42], [4, 1.56], [5, 1.70]]


## A leaf surface's per-tree tints (shaders/factorio_material.gdshaderinc `leaf_tints`), from its
## materials (a merged surface's rows): the far bake and the Distant horizon colour crowns by them.
static func leaf_tints_of(mats: Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	for m: Variant in mats:
		var sm := m as ShaderMaterial
		if sm == null:
			continue
		var count: Variant = sm.get_shader_parameter("leaf_tint_count")
		var n := 0 if count == null else clampi(int(count), 0, 16)
		if n <= 0:
			continue
		var raw: Variant = sm.get_shader_parameter("leaf_tints")
		if raw is PackedVector3Array:
			return (raw as PackedVector3Array).slice(0, n)
		if raw is Array:
			for k in mini(n, (raw as Array).size()):
				if (raw as Array)[k] is Vector3:
					out.append((raw as Array)[k])
		return out
	return out


## Split once before upload. The GPU surface, fade copies and view LODs all
## receive only leaves. FarChunks can still bake the original opaque crown.
static func separate_canopy(mesh: ArrayMesh, arrays: Array) -> Array:
	if not arrays[Mesh.ARRAY_INDEX] is PackedInt32Array:
		return arrays
	var nat := ModelLodsMath._nat()
	if nat == null:
		return arrays
	var parsed: Dictionary = nat.parse_tree_cards(arrays, arrays[Mesh.ARRAY_INDEX])
	var cards: PackedInt32Array = parsed["tris"]
	var solids: PackedInt32Array = parsed["non_card"]
	if cards.is_empty() or solids.is_empty():
		return arrays
	var far: Dictionary = mesh.get_meta(FAR_CANOPY_META, {})
	far[mesh.get_surface_count()] = ModelLodsMath.compact(arrays, solids)
	mesh.set_meta(FAR_CANOPY_META, far)
	return ModelLodsMath.compact(arrays, cards)


## A surface's arrays, from the CPU copy when the mesh has one: a deep copy, safe to change (the
## packed arrays inside an Array are shared, not copied, when it is duplicated shallowly).
static func arrays_of(mesh: Mesh, i: int) -> Array:
	if mesh.has_meta(ARRAYS_META):
		var kept: Array = mesh.get_meta(ARRAYS_META)
		if i < kept.size():
			return (kept[i] as Array).duplicate(true)
	return mesh.surface_get_arrays(i)


static var _uniforms := {}  # Shader -> its uniforms' names


## A copy of a ShaderMaterial, as duplicate() makes it, without duplicate()'s cost: that asks the
## RenderingServer for the shader's parameters and each one's default, which waits for the render
## thread when it runs on its own (seconds over a model's first appearance). The names are asked
## once per shader; unset parameters keep the shader's defaults, as duplicate() copies them.
static func copy_material(source: ShaderMaterial) -> ShaderMaterial:
	var out := ShaderMaterial.new()
	out.resource_name = source.resource_name
	out.shader = source.shader
	out.render_priority = source.render_priority
	out.next_pass = source.next_pass
	# A merged material's rows (a copy of the list: editing the copy's rows leaves the source's),
	# and a row's mark that it was edited (material_rows.gd).
	for meta in [ROWS_META, ROW_EDITED_META]:
		if source.has_meta(meta):
			var value: Variant = source.get_meta(meta)
			out.set_meta(meta, (value as Array).duplicate() if value is Array else value)
	if source.has_meta(&"f3d_belt_reactive_pass"):
		out.set_meta(&"f3d_belt_reactive_pass", source.get_meta(&"f3d_belt_reactive_pass"))
		var ml: GDScript = load("res://scripts/world/model_library.gd")
		if ml != null:
			ml.register_belt_reactive_mat(out)
	if source.shader == null:
		return out
	if not _uniforms.has(source.shader):
		var names := PackedStringArray()
		for u: Dictionary in source.shader.get_shader_uniform_list():
			names.append(str(u["name"]))
		_uniforms[source.shader] = names
	for name: String in _uniforms[source.shader]:
		var value: Variant = source.get_shader_parameter(name)
		if value != null:
			out.set_shader_parameter(name, value)
	return out


class Job:
	## Per surface of the source mesh: [vertices, normals or null, indices or null, material rows or
	## null, all its arrays (for the levels; null for view LODs only)].
	var surfaces: Array = []
	## Whether to make LODs for the source mesh's own surfaces too.
	var view_lods := true
	## Whether to make the shadow stand-in (off: only the view LODs, see request_view_lods).
	var proxy := true
	## The stand-in without LODs of its own: a tree's crown is separate leaf cards, and the first
	## LOD step kept only 13-24% of Nauvis trees' crowns (seen from above), so trees a little way
	## off cast a trunk's shadow and no crown's (owner: "some trees have no shadows").
	var proxy_lods := true
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var indices := PackedInt32Array()
	## LOD size -> indices (ImporterMesh's LODs, for ArrayMesh.add_surface_from_arrays).
	var lods := {}
	## Per source surface: its LODs in its own vertices (empty: none).
	var surface_lods: Array = []
	## The model's levels, coarser in turn: [error in tiles, [per surface: its arrays, compacted]].
	var levels: Array = []
	var hull_level: Array = []
	var levels_done := false
	## A model with its own textures: its surfaces simplified with their UVs (see the header).
	var textured := false
	var density_lod := true
	## Takes patched_levels rather than levels (SEAM_META).
	var patched := false
	## A moving part's body: its longest side (PART_META; 0: not such a part).
	var body_long := 0.0
	## A tree's crown (its surfaces in the leaf cards' shader, by index in `surfaces`; their own
	## leaf_core flag): cast by the stand-in's second surface, which drops what pollution took
	## (crown_arrays, shadow_stand_in_leaf.gdshader). Welded in with the wood, a bare tree cast its
	## whole crown's shadow.
	var crown: Dictionary = {}
	var exhaust: Dictionary = {}  # animated light never casts a solid shadow
	var crown_vertices := PackedVector3Array()
	var crown_uvs := PackedVector2Array()
	var hull_vertices := PackedVector3Array()
	var hull_uvs := PackedVector2Array()
	## A tree with leaf cards: its view levels drop whole cards instead of welding them (tree_levels).
	var tree_cards := false
	var authored_canopy := false
	## True once run() finished (poll uses this to dispatch run_levels even when surface_lods are all empty).
	var proxy_done := false
	## True when stopped early because Workers.quitting was set (poll skips publishing partial data).
	var aborted := false

	func run() -> void:
		if Workers.quitting:
			aborted = true
			return
		if not proxy:
			for s in surfaces:
				if Workers.quitting:
					aborted = true
					return
				surface_lods.append(ModelLodsMath.surface_lods(s[0], s[1], s[2], s[3]))
			return
		var wood: Array = []
		var crown_input: Array = []
		for i in surfaces.size():
			if exhaust.has(i):
				continue
			if crown.has(i):
				if Job.impostor or (Job.hull_lod and not authored_canopy):
					crown_input.append([surfaces[i][4], bool(crown[i])])
				if not Job.impostor:
					crown_arrays(surfaces[i][4], bool(crown[i]), crown_vertices, crown_uvs)
			else:
				wood.append(surfaces[i])
		if not crown_input.is_empty():
			if Job.impostor:
				crown_hull(crown_input, crown_vertices, crown_uvs)
				hull_vertices = crown_vertices
				hull_uvs = crown_uvs
			elif Job.hull_lod:
				crown_hull(crown_input, hull_vertices, hull_uvs)
		if wood.is_empty():
			proxy_done = true
			return
		if Workers.quitting:
			aborted = true
			return
		var welded := ModelLodsMath.weld(wood)
		vertices = welded[0]
		indices = welded[1]
		var sign := 1.0
		for s in surfaces:
			sign = ModelLodsMath.winding(s[0], s[1], s[2])
			break
		normals = ModelLodsMath.smooth_normals(vertices, indices, sign)
		if Workers.quitting:
			aborted = true
			return
		var simplified := ModelLodsMath.simplify(vertices, normals, indices)
		indices = simplified[0]
		var raw_lods: Dictionary = simplified[1]
		if tree_cards and Job.impostor:
			var wood_parts := Parts.new(vertices, indices)
			var best_err := -1.0
			for sz in raw_lods:
				var err := float(sz)
				if err <= TREE_SHADOW_WOOD_ERR and err > best_err and wood_parts.kept_by(raw_lods[sz], err):
					best_err = err
					indices = raw_lods[sz]
			var tall := wood_parts.whole.get_longest_axis_size()
			var thin := ModelLodsMath.thin_wood(vertices, welded[1], tall * TREE_SHADOW_TUBE_ERR)
			if thin.size() < indices.size():
				indices = thin
		elif Job.proxy_lod1 and not raw_lods.is_empty():
			var best_sz := INF
			for sz in raw_lods:
				var fsz := float(sz)
				var lod_idx: PackedInt32Array = raw_lods[sz]
				if lod_idx.size() >= 3 and lod_idx.size() < indices.size() and fsz < best_sz:
					best_sz = fsz
					indices = lod_idx
			if best_sz < INF:
				var kept_lods := {}
				for sz in raw_lods:
					if float(sz) > best_sz:
						kept_lods[sz] = raw_lods[sz]
				raw_lods = kept_lods
		lods = raw_lods if proxy_lods else {}
		if not view_lods:
			proxy_done = true
			return
		var total_tris := 0
		for s in surfaces:
			total_tris += (s[2] as PackedInt32Array).size() / 3 if s[2] != null else (s[0] as PackedVector3Array).size() / 3
		var min_floor := float(TEXTURED_DENSE_FLOORS[-1]) if (textured and density_lod and total_tris >= TEXTURED_DENSE_TRIS) else float(TEXTURED_FLOORS[-1])
		if textured and density_lod and Job.heavy and total_tris >= HEAVY_EXTRA_TRIS:
			min_floor = HEAVY_EXTRA_FLOOR
		for i in surfaces.size():
			if Workers.quitting:
				aborted = true
				return
			var s: Array = surfaces[i]
			if exhaust.has(i) or (tree_cards and crown.has(i) and not bool(crown[i])):
				surface_lods.append({})
				continue
			var use_uv := textured and s.size() > 4 and not (Job.impostor and crown.has(i))
			var uv: Variant = (s[4] as Array)[Mesh.ARRAY_TEX_UV] if use_uv else null
			var min_tris := 100 if (Job.impostor and tree_cards and crown.has(i)) else MIN_TRIANGLES
			surface_lods.append(ModelLodsMath.surface_lods(s[0], s[1], s[2], s[3], uv, min_floor, min_tris))
		if Workers.quitting:
			aborted = true
			return
		proxy_done = true

	## The second step (poll queues it once the stand-in is shown, so shadows don't wait for it):
	## the model's levels, which take longer than the rest (the coplanar checks).
	func run_levels() -> void:
		if Workers.quitting:
			aborted = true
			return
		if tree_cards:
			levels = ModelLodsMath.tree_levels(surfaces, surface_lods, crown, authored_canopy)
			if not Workers.quitting and Job.hull_lod and not authored_canopy and not levels.is_empty() and hull_vertices.size() >= 3:
				hull_level = ModelLodsMath.tree_hull_level(surfaces, surface_lods, crown, hull_vertices, hull_uvs)
		else:
			if textured and (body_long > 0.0 or patched and density_lod):
				levels = ModelLodsMath.patched_levels(surfaces, body_long)
			if not Workers.quitting and levels.is_empty():
				levels = ModelLodsMath.levels(surfaces, surface_lods, textured, density_lod)
		if Workers.quitting:
			aborted = true
			levels = []
			hull_level = []
			return
		levels_done = true

	## How much of a leaf card's square its shadow covers: the round spray leaf_cut casts
	## (factorio_material.gdshaderinc, in the shadow pass: radius 0.78-0.96 of the half side, about
	## 0.59 of the square's area) as a square of the same area.
	const CARD_SHADOW := 0.77
	const CARD_SHADOW_DECIMATED := 0.985
	static var heavy := Switches.on("--heavy-lods")
	static var decimate_cards := Switches.on("--tree-shadow-decimate")
	static var impostor := Switches.on("--tree-impostor")
	static var hull_lod := Switches.on("--tree-hull-lod")
	static var proxy_lod1 := Switches.on("--shadow-proxy-lod1")
	static var quad_shadows := Switches.has("--tree-shadow-shape=old")

	## Solid low-poly crown shadow hull for a tree (when --tree-impostor is on, default): replaces
	## hundreds of leaf-card and core triangles with compact clustered closed octahedron puffs
	## (~24-48 tris total) using shadow_stand_in_leaf.gdshader (opaque, no discard, keeping per-tree
	## pollution crown-dropping via UV = Vector2(seed, kind)).
	static func crown_hull(crown_surfaces: Array, out_v: PackedVector3Array, out_uv: PackedVector2Array) -> void:
		var res: Dictionary = ModelLodsMath._nat().build_crown_hull(crown_surfaces)
		out_v.append_array(res["v"] as PackedVector3Array)
		out_uv.append_array(res["uv"] as PackedVector2Array)

	## A crown surface's triangles for its shadow stand-in (Job.run, on a worker): their positions, a
	## card's corners drawn in to an irregular rounded polygon (or quad with `--tree-shadow-shape=old`),
	## and per vertex (the card's seed, its kind) for shadow_stand_in_leaf.gdshader: 0 a leaf card,
	## 1 a crown's core (UV -1, or a surface whose material says leaf_core: `all_core`), 2 solid leaves
	## (UV -2: tree-06's strands).
	static func crown_arrays(arrays: Array, all_core: bool, out_v: PackedVector3Array, out_uv: PackedVector2Array) -> void:
		var res: Dictionary = ModelLodsMath._nat().build_crown_arrays(arrays, all_core, decimate_cards, quad_shadows)
		out_v.append_array(res["v"] as PackedVector3Array)
		out_uv.append_array(res["uv"] as PackedVector2Array)


## The arithmetic, apart so the jobs above read plainly. Static: it runs on worker threads.
class ModelLodsMath:
	static var _native_mutex := Mutex.new()
	static var _native: RefCounted = null

	static func _nat() -> RefCounted:
		if _native == null:
			_native_mutex.lock()
			if _native == null:
				NativeLibrary.ensure()
				if ClassDB.class_exists("ModelLodNative"):
					_native = ClassDB.instantiate("ModelLodNative")
			_native_mutex.unlock()
		return _native

	## [welded vertices, indices into them, original vertex -> welded] for surfaces of
	## [vertices, normals, indices or null]. `rows` (a merged surface's material row per vertex,
	## material_rows.gd) keeps vertices of different materials apart, so simplifying moves no
	## material's border into another's, as when each material was a surface of its own.
	static func weld(surfaces: Array, rows: Variant = null) -> Array:
		return _nat().weld_positions(surfaces, rows)

	## +1 when a triangle's (b - a) x (c - a) points the way its vertices' normals do, -1 when
	## against them (Godot's front faces wind clockwise, so imported models give -1).
	static func winding(verts: PackedVector3Array, normals, idx) -> float:
		return float(_nat().winding(verts, normals, idx))

	static func smooth_normals(verts: PackedVector3Array, idx: PackedInt32Array, sign := -1.0) -> PackedVector3Array:
		return _nat().smooth_normals(verts, idx, sign)

	## [indices, {LOD size: indices}] from Godot's simplifier.
	static func simplify(verts: PackedVector3Array, normals: PackedVector3Array, idx: PackedInt32Array) -> Array:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = verts
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_INDEX] = idx
		var im := ImporterMesh.new()
		im.add_surface(Mesh.PRIMITIVE_TRIANGLES, arrays)
		im.generate_lods(180.0, 180.0, [])
		var lods := {}
		for l in mini(im.get_surface_lod_count(0), MAX_LODS):
			lods[im.get_surface_lod_size(0, l)] = im.get_surface_lod_indices(0, l)
		return [im.get_surface_arrays(0)[Mesh.ARRAY_INDEX], lods]

	## A tree's welded wood with its trunk, branches and twigs thinned to fewer sides and rings, no
	## point of them more than `error` tiles off and none dropped (ModelLodNative.simplify_tubes);
	## wood of any other shape stays as it is.
	static func thin_wood(verts: PackedVector3Array, idx: PackedInt32Array, error: float) -> PackedInt32Array:
		return _nat().simplify_tubes(verts, idx, error)

	## thin_wood for one surface, as indices into its own vertices.
	static func thin_surface(s: Array, error: float) -> PackedInt32Array:
		var welded := weld([[s[0], s[1], s[2]]], s[3])
		var thin := thin_wood(welded[0], welded[1], error)
		return _nat().remap_simplified_vertices(welded[0], s[1], welded[2], thin, winding(s[0], s[1], s[2]))

	## LODs of one surface in its own vertices: {LOD size: indices}, empty when it is too small.
	## Only those that keep the surface's shape (Parts.kept_by) are kept. `rows`: a merged surface's
	## material row per vertex (weld). `uv`: a textured surface's UVs, simplified with them
	## (textured_lods).
	static func surface_lods(src: PackedVector3Array, src_normals, src_idx, rows: Variant = null, uv: Variant = null, min_floor := -1.0, min_tris := MIN_TRIANGLES) -> Dictionary:
		var triangles := (src_idx as PackedInt32Array).size() / 3 if src_idx != null else src.size() / 3
		if triangles < min_tris:
			return {}
		if uv is PackedVector2Array and (uv as PackedVector2Array).size() == src.size():
			return textured_lods(src, src_normals, src_idx, uv, rows, min_floor)
		var welded := weld([[src, src_normals, src_idx]], rows)
		var verts: PackedVector3Array = welded[0]
		var remap: PackedInt32Array = welded[2]
		var sign := winding(src, src_normals, src_idx)
		var simplified := simplify(verts, smooth_normals(verts, welded[1], sign), welded[1])
		var out := {}
		var parts := Parts.new(verts, welded[1])
		var nat := _nat()
		for size in simplified[1]:
			var lod: PackedInt32Array = simplified[1][size]
			if not parts.kept_by(lod, float(size)):
				continue
			out[size] = nat.remap_simplified_vertices(verts, src_normals, remap, lod, sign)
		return out

	## A textured surface's LODs, {LOD size: indices into its own vertices}: Godot's simplifier on the
	## surface as it is (UVs, normals), which merges only vertices of one place, UV and normal (within
	## TEXTURED_MERGE_ANGLE), so UV seams and hard edges are kept as edges of their own and each
	## simplified corner is one of the surface's vertices, its UV with it. Material rows are kept
	## apart the same way: each row's UVs are moved apart for the merging only. LODs under the last of
	## TEXTURED_FLOORS, or that lose a part or the silhouette (Parts), are left out.
	static func _textured_im_lods(arrays: Array, merge_angle: float, remap: PackedInt32Array, parts: Parts, least: int) -> Dictionary:
		var im := ImporterMesh.new()
		im.add_surface(Mesh.PRIMITIVE_TRIANGLES, arrays)
		im.generate_lods(merge_angle, merge_angle, [])
		var out := {}
		for l in im.get_surface_lod_count(0):
			if out.size() >= MAX_LODS:
				break
			var lod := im.get_surface_lod_indices(0, l)
			if lod.size() < maxi(least, 3):
				continue
			var size := im.get_surface_lod_size(0, l)
			if parts.kept_by(lod, size, remap):
				out[size] = lod
		return out

	static func _surface_area(surfaces: Array, indices: Array) -> float:
		return float(_nat().surface_area(surfaces, indices))

	static func _best_clean_size(surface: Array, lods: Dictionary, full_count: int, first_floor: int, own_limit: float) -> float:
		var best := INF
		var max_count := int(full_count * (1.0 - LEVEL_SAVING))
		for sz in lods:
			var li: PackedInt32Array = lods[sz]
			if li.size() < first_floor or li.size() > max_count:
				continue
			var cov: PackedInt32Array = without_covered([surface], [li])[0]
			if cov.size() < first_floor or cov.size() > max_count:
				continue
			if float(fights([surface], [cov])[0]) <= own_limit and float(sz) < best:
				best = float(sz)
		return best

	static func textured_lods(src: PackedVector3Array, src_normals, src_idx, uv: PackedVector2Array, rows: Variant = null, min_floor := -1.0) -> Dictionary:
		var idx: PackedInt32Array = src_idx if src_idx != null else PackedInt32Array(range(src.size()))
		var normals: PackedVector3Array
		if src_normals is PackedVector3Array and (src_normals as PackedVector3Array).size() == src.size():
			normals = src_normals
		else:
			normals = smooth_normals(src, idx)
		var merge_uv := uv
		if rows is PackedFloat32Array and (rows as PackedFloat32Array).size() == src.size():
			merge_uv = uv.duplicate()
			for k in merge_uv.size():
				merge_uv[k] += Vector2(1000.0 * roundf(rows[k]), 0.0)
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = src
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_TEX_UV] = merge_uv
		arrays[Mesh.ARRAY_INDEX] = idx
		var welded := weld([[src, src_normals, idx]])
		var remap: PackedInt32Array = welded[2]
		var parts := Parts.new(welded[0], welded[1])
		var floor_share := min_floor if min_floor > 0.0 else float(TEXTURED_FLOORS[-1])
		var least := int(idx.size() * floor_share)
		var out := _textured_im_lods(arrays, TEXTURED_MERGE_ANGLE, remap, parts, least)
		var first_floor := maxi(int(idx.size() * float(TEXTURED_FLOORS[0])), 3)
		var surf := [src, src_normals, idx, rows]
		var own_limit := float(fights([surf], [idx])[0]) * (1.0 + COPLANAR_SHARE) + COPLANAR_SLACK + _surface_area([surf], [idx]) * TEXTURED_COPLANAR_AREA
		var best_sz := _best_clean_size(surf, out, idx.size(), first_floor, own_limit)
		if best_sz > 0.5 or out.size() < 2:
			# Hard-edged CAD/STL textured meshes (e.g. Wube3DP, baked Placeholders) can lock
			# most vertices across 90-degree creases at TEXTURED_MERGE_ANGLE; try wider normal
			# merge angles (still keeping UV islands and material rows strictly apart via
			# ARRAY_TEX_UV) and only adopt one that passes the coplanar overlap check cleanly.
			for angle: float in [75.0, 95.0, 120.0, 180.0]:
				if Workers.quitting:
					return {}
				var cand := _textured_im_lods(arrays, angle, remap, parts, least)
				var cand_sz := _best_clean_size(surf, cand, idx.size(), first_floor, own_limit)
				if cand_sz < best_sz:
					out = cand
					best_sz = cand_sz
					if best_sz <= 0.25 and out.size() >= 2:
						break
		return out

	## The model's levels from its surfaces' LODs (surface_lods): for each level's error, every
	## surface at its coarsest LOD within it, less the faces lying under others in their plane. A
	## level still with more coplanar faces than the model has those surfaces put back to the level
	## before, and is dropped if that doesn't clear them or leaves too little saved. A textured
	## model's levels keep TEXTURED_FLOORS of its triangles.
	## [[error, [arrays per surface, compacted], tiles a pixel may be at most (0: any)], ...], finest first.
	static func levels(surfaces: Array, per_surface: Array, textured := false, density_lod := true) -> Array:
		var sizes: Array = []
		for lods: Dictionary in per_surface:
			for size in lods:
				sizes.append(float(size))
		if sizes.is_empty():
			return []
		sizes.sort()
		var full: Array = []
		var full_count := 0
		var lo := Vector3(INF, INF, INF)
		var hi := -lo
		for s in surfaces:
			full.append(_indices_of(s))
			full_count += (full[-1] as PackedInt32Array).size()
			for p: Vector3 in (s[0] as PackedVector3Array):
				lo = lo.min(p)
				hi = hi.max(p)
		var longest := maxf((hi - lo)[(hi - lo).max_axis_index()], 0.0) if lo.x <= hi.x else 0.0
		var base: float = fights(surfaces, full)[0]
		# Faces a model already has over each other (most are its own, partly overlapping) are simplified
		# with it, a little more or less: what counts is overlap the level adds beyond that.
		var base_fight := base * (1.0 + COPLANAR_SHARE)
		var coplanar_limit := base_fight + COPLANAR_SLACK + (_surface_area(surfaces, full) * TEXTURED_COPLANAR_AREA if textured else 0.0)
		var own_fights := {}  # surface -> the overlap of its own faces in the model (textured only)
		var dense_tex := textured and density_lod and (full_count / 3) >= TEXTURED_DENSE_TRIS
		var tex_floors: Array = TEXTURED_DENSE_FLOORS if dense_tex else TEXTURED_FLOORS
		var tex_pixels: Array = TEXTURED_DENSE_PIXELS if dense_tex else TEXTURED_PIXELS
		if dense_tex and Job.heavy and (full_count / 3) >= HEAVY_EXTRA_TRIS:
			tex_floors = tex_floors + [HEAVY_EXTRA_FLOOR]
			tex_pixels = tex_pixels + [HEAVY_EXTRA_PIXELS]
		var out: Array = []
		var previous: Array = full.duplicate()
		var previous_count := full_count
		var last_error := 0.0
		for error: float in sizes:
			if Workers.quitting:
				return []
			if out.size() >= (tex_floors.size() if textured else MAX_LEVELS):
				break
			if last_error > 0.0 and error < last_error * LEVEL_STEP:
				continue
			var chosen := _chosen(previous, per_surface, error)
			if _count(chosen) > previous_count * (1.0 - LEVEL_SAVING):
				continue
			chosen = without_covered(surfaces, chosen)
			var fight := fights(surfaces, chosen)
			if float(fight[0]) > coplanar_limit and textured:
				# A textured surface keeps its UV seams, so its simplifications fold more faces onto
				# others: each surface found takes its coarsest LOD within the error that adds none
				# of its own, before the whole is looked at again.
				for i: int in fight[1]:
					chosen[i] = _without_own_fights(surfaces[i], per_surface[i], previous[i], error, own_fights, i)
				fight = fights(surfaces, chosen)
				if _count(chosen) > previous_count * (1.0 - LEVEL_SAVING):
					continue
			if float(fight[0]) > coplanar_limit:
				for i: int in fight[1]:
					chosen[i] = previous[i]
				if float(fights(surfaces, chosen)[0]) > coplanar_limit or _count(chosen) > previous_count * (1.0 - LEVEL_SAVING):
					continue
			var pixel := 0.0
			if textured:
				# Coarser errors only take more away: the first under its floor ends the levels.
				if _count(chosen) < full_count * float(tex_floors[out.size()]):
					break
				var base_px := float(tex_pixels[out.size()])
				var target_px := base_px
				if dense_tex:
					var density_px := sqrt((float(previous_count) / 3.0) * TEXTURED_PX_PER_TRI)
					target_px = clampf(maxf(base_px, density_px), base_px, TEXTURED_MAX_PIXELS)
				pixel = longest / target_px
			var arrays: Array = []
			for i in surfaces.size():
				arrays.append(compact(surfaces[i][4], chosen[i]))
			out.append([error, arrays, pixel])
			previous = chosen
			previous_count = _count(chosen)
			last_error = error
		return out

	## Levels for a dense textured model whose seams let levels() make none: its largest surface welded and
	## simplified without its UVs, each face left taking whole vertices (UVs, colour, material row) of one source
	## face at one of its corners, the one facing most its way, so it shows a real piece of the texture and never
	## smears one over a seam. Plain pieces (stays_whole) and the other surfaces stay whole. Same shape, coplanar and size rules as levels().
	## `body_long`: a moving part's one level, at the size of a body this long (PART_META), of any triangle count.
	static func patched_levels(surfaces: Array, body_long := 0.0) -> Array:
		var most := -1
		var most_count := 0
		var total := 0
		for i in surfaces.size():
			var n := _indices_of(surfaces[i]).size()
			total += n
			if n > most_count:
				most_count = n
				most = i
		if most < 0 or (body_long <= 0.0 and total / 3 < TEXTURED_DENSE_TRIS) or (surfaces[most][4] as Array)[Mesh.ARRAY_TEX_UV] == null:
			return []
		var s: Array = surfaces[most]
		var idx := _indices_of(s)
		var welded := weld([[s[0], s[1], idx]], _bone_rows(s) if body_long > 0.0 else s[3])
		var verts: PackedVector3Array = welded[0]
		var remap: PackedInt32Array = welded[2]
		var facing := winding(s[0], s[1], idx)
		var simplified: Dictionary = simplify(verts, smooth_normals(verts, welded[1], facing), welded[1])[1]
		var parts := Parts.new(verts, welded[1])
		var part_faces := {}  # piece -> its faces
		for f in range(0, idx.size() - 2, 3):
			var part := parts.part_of[remap[idx[f]]]
			part_faces[part] = int(part_faces.get(part, 0)) + 1
		var plain := {}  # piece -> true: stays whole
		for part: int in part_faces:
			if stays_whole(part_faces[part], parts.boxes[part]):
				plain[part] = true
		var blocks := PackedInt32Array()  # the plain pieces' faces, as welded vertices
		for f in range(0, idx.size() - 2, 3):
			if plain.has(parts.part_of[remap[idx[f]]]):
				for k in 3:
					blocks.append(remap[idx[f + k]])
		var faces_at := {}  # welded vertex -> the source faces (their first index) at it
		for f in range(0, idx.size() - 2, 3):
			for k in 3:
				var at := remap[idx[f + k]]
				var here: PackedInt32Array = faces_at.get(at, PackedInt32Array())
				here.append(f)
				faces_at[at] = here  # (a packed array is a copy once it is cast or typed)
		var limit := float(fights([s], [idx])[0]) * (1.0 + COPLANAR_SHARE) + COPLANAR_SLACK + _surface_area([s], [idx]) * TEXTURED_COPLANAR_AREA
		var longest := body_long if body_long > 0.0 else parts.whole.get_longest_axis_size()
		var sizes: Array = simplified.keys()
		sizes.sort()
		var out: Array = []
		var previous := total
		var last_error := 0.0
		for error: float in sizes:
			if Workers.quitting:
				return []
			if out.size() >= (1 if body_long > 0.0 else PATCHED_PIXELS.size()):
				break
			var lod := PackedInt32Array()
			var lighter: PackedInt32Array = simplified[error]
			for t in range(0, lighter.size() - 2, 3):
				if not plain.has(parts.part_of[lighter[t]]):
					lod.append_array(lighter.slice(t, t + 3))
			lod.append_array(blocks)
			var count := total - most_count + lod.size()
			if last_error > 0.0 and error < last_error * LEVEL_STEP or count > previous * (1.0 - LEVEL_SAVING):
				continue
			if count < total * float(TEXTURED_DENSE_FLOORS[out.size()]):
				break
			if not parts.kept_by(lod, error):
				continue
			var arrays := _patched(s, verts, remap, lod, faces_at, idx)
			if (arrays[Mesh.ARRAY_INDEX] as PackedInt32Array).size() != lod.size():
				continue
			if float(fights([[arrays[Mesh.ARRAY_VERTEX], arrays[Mesh.ARRAY_NORMAL], arrays[Mesh.ARRAY_INDEX], arrays[Mesh.ARRAY_CUSTOM2]]],
					[arrays[Mesh.ARRAY_INDEX]])[0]) > limit:
				continue
			var per_surface: Array = []
			for i in surfaces.size():
				per_surface.append(arrays if i == most else compact(surfaces[i][4], _indices_of(surfaces[i])))
			out.append([error, per_surface, longest / float(PATCHED_PIXELS[out.size()])])
			previous = count
			last_error = error
		return out

	## A number per vertex, the same for those with the same material row and bones (CUSTOM3), for weld().
	static func _bone_rows(s: Array) -> Variant:
		var bones: Variant = (s[4] as Array)[Mesh.ARRAY_CUSTOM3]
		var count := (s[0] as PackedVector3Array).size()
		if not (bones is PackedFloat32Array) or bones.is_empty():
			return s[3]
		var each: int = bones.size() / count
		var row_each: int = s[3].size() / count if s[3] is PackedFloat32Array else 0
		var known := {}
		var out := PackedFloat32Array()
		out.resize(count)
		for v in count:
			var key: Array = Array(bones.slice(v * each, (v + 1) * each))
			key.append(s[3][v * row_each] if row_each > 0 else 0.0)
			if not known.has(key):
				known[key] = known.size()
			out[v] = float(known[key])
		return out

	## Whether a separate piece of `faces` triangles in `box` is too plain to be made lighter (patched_levels).
	static func stays_whole(faces: int, box: AABB) -> bool:
		var longest := box.get_longest_axis_size()
		return faces <= PATCHED_BLOCK_TRIS or faces <= PATCHED_TRAY_TRIS and longest >= PATCHED_TRAY_LONG \
			or faces <= PATCHED_RIB_TRIS and longest >= PATCHED_RIB_LONG and box.get_shortest_axis_size() <= PATCHED_RIB_THIN

	## `lod` (faces of welded vertices) as a surface's arrays: each corner at its welded place with everything else of
	## a corner of the source face picked for it (patched_levels).
	static func _patched(s: Array, verts: PackedVector3Array, remap: PackedInt32Array, lod: PackedInt32Array, faces_at: Dictionary, idx: PackedInt32Array) -> Array:
		var src: PackedVector3Array = s[0]
		var from := PackedInt32Array()  # new vertex -> the source vertex it copies
		var places := PackedVector3Array()
		var made := {}  # (welded, source vertex) -> new vertex
		var indices := PackedInt32Array()
		for t in range(0, lod.size() - 2, 3):
			var normal := (verts[lod[t + 1]] - verts[lod[t]]).cross(verts[lod[t + 2]] - verts[lod[t]])
			var size := maxf(normal.length(), 1e-9)
			normal /= size
			var best := -1
			var best_score := -INF
			var shift := 0
			for k in 3:
				for f: int in faces_at.get(lod[t + k], PackedInt32Array()):
					var a := src[idx[f]]
					var cross := (src[idx[f + 1]] - a).cross(src[idx[f + 2]] - a)
					# The turn of its corners that puts most of them where the new face's are: all three is the face
					# itself, left as it was.
					var same := 0
					var turn := 0
					for j in 3:
						var hits := 0
						for c in 3:
							hits += int(remap[idx[f + (c + j) % 3]] == lod[t + c])
						if hits > same:
							same = hits
							turn = j
					# (Facing, shared corners, and a face not much smaller than the new one: a panel, not its bolt or lamp.)
					var score := cross.normalized().dot(normal) + 0.5 * (same - 1) + minf(cross.length() / size, 1.0)
					if score > best_score:
						best_score = score
						best = f
						shift = turn
			if best < 0:
				continue
			for k in 3:
				var source := idx[best + (k + shift) % 3]
				var key := Vector2i(lod[t + k], source)
				if not made.has(key):
					made[key] = places.size()
					places.append(verts[lod[t + k]])
					from.append(source)
				indices.append(made[key])
		var whole: Array = s[4]
		var out: Array = []
		out.resize(Mesh.ARRAY_MAX)
		for slot in Mesh.ARRAY_MAX:
			if whole[slot] == null or slot == Mesh.ARRAY_VERTEX or slot == Mesh.ARRAY_INDEX:
				continue
			var values: Variant = whole[slot]
			var each: int = values.size() / src.size()  # (tangents and the custom slots: several numbers a vertex)
			var taken: Variant = values.duplicate()
			taken.resize(from.size() * each)
			for v in from.size():
				for e in each:
					taken[v * each + e] = values[from[v] * each + e]
			out[slot] = taken
		out[Mesh.ARRAY_VERTEX] = places
		out[Mesh.ARRAY_INDEX] = indices
		return out

	## A textured surface's coarsest LOD within `error` whose faces overlap no more among themselves
	## than the model's do (less those lying under others), else `before`. `own` caches each
	## surface's own overlap in the model.
	static func _without_own_fights(surface: Array, lods: Dictionary, before: PackedInt32Array, error: float, own: Dictionary, i: int) -> PackedInt32Array:
		if not own.has(i):
			var full_i := _indices_of(surface)
			own[i] = float(fights([surface], [full_i])[0]) * (1.0 + COPLANAR_SHARE) + COPLANAR_SLACK + _surface_area([surface], [full_i]) * TEXTURED_COPLANAR_AREA
		var sizes: Array = []
		for size in lods:
			if float(size) <= error and (lods[size] as PackedInt32Array).size() < before.size():
				sizes.append(float(size))
		sizes.sort()
		sizes.reverse()
		for size: float in sizes:
			var idx: PackedInt32Array = without_covered([surface], [lods[size]])[0]
			if float(fights([surface], [idx])[0]) <= float(own[i]):
				return idx
		return before

	## Each surface's coarsest LOD within `error`, or what it had before.
	static func _chosen(previous: Array, per_surface: Array, error: float) -> Array:
		var chosen: Array = []
		for i in previous.size():
			var idx: PackedInt32Array = previous[i]
			var best := -1.0
			for size in per_surface[i]:
				if float(size) <= error and float(size) > best:
					best = float(size)
					idx = per_surface[i][size]
			chosen.append(idx)
		return chosen

	static func _count(indices: Array) -> int:
		var n := 0
		for idx: PackedInt32Array in indices:
			n += idx.size()
		return n

	static func _indices_of(s: Array) -> PackedInt32Array:
		if s[2] != null:
			return s[2]
		var idx := PackedInt32Array()
		idx.resize((s[0] as PackedVector3Array).size())
		for k in idx.size():
			idx[k] = k
		return idx

	## `indices` without the faces fights() finds lying wholly under another facing the same way in
	## their plane: the one over them already draws there, and two there z-fight.
	static func without_covered(surfaces: Array, indices: Array) -> Array:
		return _nat().without_covered(surfaces, indices)

	## [square tiles of faces overlapping others in their plane (within COPLANAR_EPS, facing either
	## way), {surface index: true} for the surfaces those faces are on, {surface index: {first index
	## of a face: true}} for faces wholly under another facing the same way] for these surfaces drawn
	## with these indices. Faces are bucketed by plane, so only faces in one plane are compared.
	static func fights(surfaces: Array, indices: Array) -> Array:
		return _nat().fights(surfaces, indices)

	## A surface's arrays with only the vertices `idx` uses, `idx` renumbered to them: a level's own
	## small vertex buffer rather than the whole model's again.
	static func compact(arrays: Array, idx: PackedInt32Array) -> Array:
		return _nat().compact_surface(arrays, idx)

	## Card-level view LODs for trees (ModelLods.TREE_LOD_TIERS): keep every Nth whole card
	## sorted round horizontal layers of the crown and scale surviving cards about their own
	## centres so lighting stays steady while triangle count drops across distance bands.
	static func tree_levels(surfaces: Array, per_surface: Array, crown: Dictionary, authored_canopy := false) -> Array:
		var lo := Vector3(INF, INF, INF)
		var hi := -lo
		for s: Array in surfaces:
			for p: Vector3 in (s[0] as PackedVector3Array):
				lo = lo.min(p)
				hi = hi.max(p)
		if lo.x > hi.x:
			return []
		var longest := maxf((hi - lo)[(hi - lo).max_axis_index()], 0.0)
		if longest <= 0.0:
			return []
		var nat := _nat()
		var parsed := {}
		var base_cards := 0
		for i in surfaces.size():
			if crown.has(i) and not bool(crown[i]):
				var p := _parse_cards(surfaces[i], nat)
				parsed[i] = p
				base_cards += ((p[0] as Dictionary)["centers"] as PackedVector3Array).size()
		if base_cards < TREE_MIN_CARDS * 2:
			return []
		var prev_cards := base_cards
		var out: Array = []
		var tiers: Array = TREE_LOD_TIERS if Job.impostor else LEGACY_TREE_LOD_TIERS
		for k in tiers.size():
			if Workers.quitting:
				return []
			var tier: Array = tiers[k]
			var sampling: Array = CANOPY_CARDS[k] if authored_canopy else tier
			var step := int(sampling[0])
			var scale := float(sampling[1])
			var error := longest / float(tier[2])
			var pixel := longest / float(tier[3])
			var part_err := longest * float(tier[4])
			var picks := {}
			var kept_total := 0
			for i in parsed:
				var cards_d: Dictionary = (parsed[i] as Array)[0]
				var card_count := (cards_d["centers"] as PackedVector3Array).size()
				var kept: PackedInt32Array = nat.pick_tree_cards(card_count, step, TREE_MIN_CARDS)
				picks[i] = kept
				kept_total += kept.size()
			if kept_total >= prev_cards:
				continue
			var arrays: Array = []
			for i in surfaces.size():
				var s: Array = surfaces[i]
				if parsed.has(i):
					var p: Array = parsed[i]
					var cards_d: Dictionary = p[0]
					var non_card: PackedInt32Array = p[1]
					var core_lods: Dictionary = p[2]
					var core_idx := non_card if core_lods.is_empty() else _coarsest_within(core_lods, non_card, part_err)
					arrays.append(nat.build_tree_card_surface(s[4] as Array, cards_d["centers"], cards_d["starts"],
						cards_d["tris"], picks[i] as PackedInt32Array, scale, core_idx))
				else:
					var full := _indices_of(s)
					var slods: Dictionary = per_surface[i] if i < per_surface.size() else {}
					var chosen := full if slods.is_empty() else _coarsest_within(slods, full, part_err)
					if Job.impostor and k >= TREE_THIN_TIER and not crown.has(i):
						var thin := thin_surface(s, error)
						if thin.size() < chosen.size():
							chosen = thin
					arrays.append(compact(s[4] as Array, chosen))
			out.append([error, arrays, pixel])
			prev_cards = kept_total
		return out

	static func _copy_attributes(arrays: Array, count: int, used: PackedInt32Array, out: Array) -> void:
		for a in Mesh.ARRAY_MAX:
			var src: Variant = arrays[a]
			if a == Mesh.ARRAY_INDEX or out[a] != null or src == null:
				continue
			var n: int = src.size()
			if count == 0 or n == 0 or n % count != 0:
				out[a] = src
				continue
			var stride := n / count
			var dst: Variant = src.slice(0, 0)
			dst.resize(used.size() * stride)
			for j in used.size():
				var from := used[j] * stride
				for s in stride:
					dst[j * stride + s] = src[from + s]
			out[a] = dst

	## Low-poly lit cluster-hull impostor LOD tier for tree crowns past ~80-100 px screen height
	## (E15, --tree-hull-lod=off), reusing Job.crown_hull geometry with solid leaf UVs (-2, -2)
	## so factorio_material_leaf shades lit puffs without leaf_cut alpha-test discard.
	static func tree_hull_level(surfaces: Array, per_surface: Array, crown: Dictionary,
			hull_verts: PackedVector3Array, hull_uvs: PackedVector2Array) -> Array:
		if hull_verts.size() < 3:
			return []
		var lo := Vector3(INF, INF, INF)
		var hi := -lo
		for s: Array in surfaces:
			for p: Vector3 in (s[0] as PackedVector3Array):
				lo = lo.min(p)
				hi = hi.max(p)
		if lo.x > hi.x:
			return []
		var longest := maxf((hi - lo)[(hi - lo).max_axis_index()], 0.0)
		if longest <= 0.0:
			return []
		var error := longest / 48.0
		var pixel := longest / 95.0
		var part_err := longest * 0.55
		var arrays: Array = []
		var used_hull := false
		for i in surfaces.size():
			var s: Array = surfaces[i]
			if crown.has(i) and not bool(crown[i]):
				if not used_hull:
					used_hull = true
					arrays.append(_build_hull_crown_surface(s[4] as Array, hull_verts, hull_uvs))
				else:
					var degenerated := PackedInt32Array([0, 0, 0]) if (s[0] as PackedVector3Array).size() > 0 else PackedInt32Array()
					arrays.append(compact(s[4] as Array, degenerated))
			else:
				var full := _indices_of(s)
				var slods: Dictionary = per_surface[i] if i < per_surface.size() else {}
				var chosen := full if slods.is_empty() else _coarsest_within(slods, full, part_err)
				arrays.append(compact(s[4] as Array, chosen))
		return [error, arrays, pixel]

	## How far the hull crowns' lighting leans up from their flat faces, which look mostly sideways and so catch
	## less sun than the close leaf cards (--tree-far-light=old: not at all).
	static var hull_tilt := 0.0 if Switches.has("--tree-far-light=old") else 0.3

	static func _build_hull_crown_surface(src_arr: Array, hull_verts: PackedVector3Array, hull_uvs: PackedVector2Array) -> Array:
		var n := hull_verts.size()
		var src_verts: PackedVector3Array = src_arr[Mesh.ARRAY_VERTEX]
		var src_count := src_verts.size()
		var src_uvs: Variant = src_arr[Mesh.ARRAY_TEX_UV]
		var sample_v := 0
		if src_uvs is PackedVector2Array and (src_uvs as PackedVector2Array).size() == src_count:
			var suv := src_uvs as PackedVector2Array
			for k in src_count:
				if suv[k].x >= -0.5:
					sample_v = k
					break
		var norms := PackedVector3Array()
		norms.resize(n)
		for t in range(0, n - 2, 3):
			var p0 := hull_verts[t]
			var p1 := hull_verts[t + 1]
			var p2 := hull_verts[t + 2]
			var nrm := (p2 - p0).cross(p1 - p0)
			nrm = nrm.normalized() if nrm.length_squared() > 1e-12 else Vector3.UP
			nrm = nrm.lerp(Vector3.UP, hull_tilt).normalized()
			norms[t] = nrm
			norms[t + 1] = nrm
			norms[t + 2] = nrm
		var uvs := PackedVector2Array()
		uvs.resize(n)
		var uv2s := PackedVector2Array()
		var has_uv2 := src_arr[Mesh.ARRAY_TEX_UV2] is PackedVector2Array and not (src_arr[Mesh.ARRAY_TEX_UV2] as PackedVector2Array).is_empty()
		if has_uv2:
			uv2s.resize(n)
		var idx := PackedInt32Array()
		idx.resize(n)
		for k in n:
			var kind := hull_uvs[k].y if k < hull_uvs.size() else 0.0
			uvs[k] = Vector2(-1.0, -1.0) if (kind > 0.5 and kind < 1.5) else Vector2(-2.0, -2.0)
			if has_uv2:
				uv2s[k] = Vector2(0.0, hull_uvs[k].x if k < hull_uvs.size() else 0.5)
			idx[k] = k
		var out := []
		out.resize(Mesh.ARRAY_MAX)
		out[Mesh.ARRAY_VERTEX] = hull_verts
		out[Mesh.ARRAY_NORMAL] = norms
		out[Mesh.ARRAY_TEX_UV] = uvs
		if has_uv2:
			out[Mesh.ARRAY_TEX_UV2] = uv2s
		var src_cols: Variant = src_arr[Mesh.ARRAY_COLOR]
		if src_cols is PackedColorArray and (src_cols as PackedColorArray).size() == src_count and src_count > 0:
			var scols := src_cols as PackedColorArray
			var sum_c := Color(0.0, 0.0, 0.0, 0.0)
			var cnt := 0
			var suv_ok := src_uvs is PackedVector2Array and (src_uvs as PackedVector2Array).size() == src_count
			for k in src_count:
				if not suv_ok or (src_uvs as PackedVector2Array)[k].x >= -0.5:
					sum_c += scols[k]
					cnt += 1
			var avg := (sum_c / float(cnt)) if cnt > 0 else scols[sample_v]
			var cols := PackedColorArray()
			cols.resize(n)
			cols.fill(avg)
			out[Mesh.ARRAY_COLOR] = cols
		var used := PackedInt32Array()
		used.resize(n)
		used.fill(sample_v)
		_copy_attributes(src_arr, src_count, used, out)
		out[Mesh.ARRAY_INDEX] = idx
		return out

	static func _coarsest_within(lods: Dictionary, fallback: PackedInt32Array, max_err: float) -> PackedInt32Array:
		var chosen := fallback
		var best := -1.0
		for size in lods:
			var sz := float(size)
			if sz <= max_err and sz > best:
				best = sz
				chosen = lods[size]
		return chosen

	static func _parse_cards(s: Array, nat: RefCounted) -> Array:
		var arrays: Array = s[4]
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var index := _indices_of(s)
		var parsed: Dictionary = nat.parse_tree_cards(arrays, index)
		var non_card: PackedInt32Array = parsed["non_card"]
		var core_min := 100 if Job.impostor else MIN_TRIANGLES
		var core_lods := surface_lods(verts, s[1], non_card, s[3], null, -1.0, core_min) if non_card.size() / 3 >= core_min else {}
		return [parsed, non_card, core_lods]


## A surface's connected parts (welded), to check a simplification keeps its shape: every part long
## enough to see at the simplification's error keeps faces and its bounds (thin poles, bands, arms
## don't vanish or shrink), and so does the surface as a whole (its silhouette's extent).
class Parts:
	var verts: PackedVector3Array
	var part_of := PackedInt32Array()  # welded vertex -> part (-1: unused)
	var boxes: Array[AABB] = []
	var whole := AABB()

	func _init(v: PackedVector3Array, idx: PackedInt32Array) -> void:
		verts = v
		var res: Dictionary = ModelLodsMath._nat().analyze_parts(v, idx)
		part_of = res["part_of"]
		boxes.assign(res["boxes"] as Array)
		whole = res["whole"]

	## Whether `lod` (welded indices, or mapped via `remap`) keeps every part at least KEEP_PARTS
	## times `error` long, with each such part's bounds and the whole surface's within BOUNDS_SLACK times `error`.
	func kept_by(lod: PackedInt32Array, error: float, remap := PackedInt32Array()) -> bool:
		return bool(ModelLodsMath._nat().parts_kept_by(verts, part_of, boxes, whole, lod, error, remap))


static var _proxies := {}  # Mesh -> ArrayMesh (empty until its job is done), or null: none
static var _ready := {}  # proxy ArrayMesh -> true once it has its shape
static var _view_only := {}  # Mesh -> true: asked for view LODs only (request_view_lods)
static var _lod_copies := {}  # Mesh -> its copy with view LODs (request_view_lods), once made


## The copy of `mesh` with view LODs that request_view_lods made, or null (not asked, not ready,
## or too small to simplify).
static func lod_copy(mesh: Mesh) -> ArrayMesh:
	return _lod_copies.get(mesh)


static var _levels := {}  # Mesh -> [[ArrayMesh, error in tiles, pixel floor (switch_error)], ...], coarser in turn, once made
## Goes up whenever a model's levels are made, so chunks drawing it look again (chunk_view.gd).
static var level_generation := 0


## The levels made for a model, coarser in turn: [[ArrayMesh, error in tiles, tiles a pixel may be at
## most (textured models, switch_error; 0 for the rest)], ...]; empty until
## its job is done, or when it has none. Each level's materials follow the model's own (a material
## changed on the model after its levels were made, as tiers and edits do, is put on them here).
static func levels(model: Mesh) -> Array:
	var out: Array = _levels.get(model, [])
	for level: Array in out:
		var mesh: ArrayMesh = level[0]
		for i in mini(mesh.get_surface_count(), model.get_surface_count()):
			var m := model.surface_get_material(i)
			if mesh.surface_get_material(i) != m:
				mesh.surface_set_material(i, m)
	return out


## The level (0: the model itself, k: levels[k - 1]) to draw at `current` now, with `allowed`
## tiles of error at that distance: a coarser level once its error is HYSTERESIS inside what is
## allowed, a finer one as soon as the level's own error isn't, so a level doesn't flip back and
## forth at one distance.
static func level_for(model_levels: Array, current: int, allowed: float) -> int:
	var level := mini(current, model_levels.size())
	while level > 0 and switch_error(model_levels[level - 1]) > allowed:
		level -= 1
	while level < model_levels.size() and switch_error(model_levels[level]) * HYSTERESIS <= allowed:
		level += 1
	return level


## `--inserter-lod-scale=old`: keep untextured LOD thresholds unscaled by distance_scale.
static var scale_untextured := not (Switches.has("--inserter-lod-scale=old"))


## The error a level counts as when picking it: its own, or for a textured model's level, at least
## what the view allows where the model is as small on screen as TEXTURED_PIXELS says (the allowed
## error grows with distance as the model shrinks, so the two meet at that size).
static func switch_error(level: Array) -> float:
	var error := float(level[1])
	var has_pixel := level.size() > 2 and float(level[2]) > 0.0
	if has_pixel:
		error = maxf(error, float(level[2]) * lod_threshold * distance_scale)
	elif scale_untextured:
		error *= distance_scale
	if level.size() > 3 and heavy_lods:
		error /= maxf(float(level[3]), 1.0)
	return error


## How much sooner (smaller on screen) a heavy model switches to its levels: sqrt(triangles /
## HEAVY_REF_TRIS), 1 to HEAVY_MAX_SCALE. Moving parts' meshes count as they are.
static func heavy_scale(mesh: Mesh) -> float:
	return clampf(sqrt(float(_triangles(mesh as ArrayMesh)) / HEAVY_REF_TRIS), 1.0, HEAVY_MAX_SCALE)


static func _triangles(mesh: ArrayMesh) -> int:
	var tris := 0
	if mesh == null:
		return 0
	for i in mesh.get_surface_count():
		var n: int = mesh.surface_get_array_index_len(i)
		if n <= 0:
			n = mesh.surface_get_array_len(i)
		tris += n / 3
	return tris


## Marks one of Zenith's own machines and its moving parts (AnimPart) for lighter levels.
static func mark_own(file: String, mesh: Mesh, parts: Array) -> void:
	if file in SEAM_MODELS:
		mesh.set_meta(SEAM_META, true)
	for part in parts:
		if part == null or not (part.mesh is ArrayMesh):
			continue
		if file in PART_MODELS and part.kind == "baked" and _triangles(part.mesh) >= PART_LEAST:
			part.mesh.set_meta(PART_META, [mesh.get_aabb().get_longest_axis_size(), heavy_scale(mesh)])


## Whether a model brings textures of its own (a modeller's, FUE5's): a surface's material, or a row
## of a merged one, samples its base colour texture.
static func textured(mesh: Mesh) -> bool:
	if mesh == null:
		return false
	for i in mesh.get_surface_count():
		var material := mesh.surface_get_material(i)
		var rows: Array = material.get_meta(ROWS_META) if material != null and material.has_meta(ROWS_META) else [material]
		for m in rows:
			if m is ShaderMaterial and (m as ShaderMaterial).get_shader_parameter("use_albedo_tex") == true:
				return true
	return false


static var _queue: Array = []  # [Job, proxy, source mesh] waiting for a worker
static var _running: Array = []  # [task id, Job, proxy, source mesh]
## Goes up whenever proxies become ready, so chunks built before can switch to them.
static var generation := 0
## Models given LODs of their own so far (for tests and probes).
static var lod_models := 0
## Main-thread time spent here (for --stutter-probe).
static var main_usec := 0
static var _material: ShaderMaterial
static var _low_material: ShaderMaterial
static var _leaf_material: ShaderMaterial
static var _crown_proxies := {}
## The stand-ins' GeometryInstance3D.lod_bias away from the character (Level of detail setting,
## QUALITY's second value). Godot picks their LOD in the shadow pass by the main camera's distance, in
## screen pixels: the error allowed is mesh_lod_threshold / lod_bias pixels. It was 0.25 and 0.15
## (4 to 27 pixels): from a step out of the closest zoom thin parts (poles, inserter arms, pipes, an
## assembler's frame) and then whole low buildings were simplified out of their shadows.
static var lod_bias := 1.0
## Settings > Graphics > Level of detail: the pixels of error the view allows (QUALITY), for the
## models' levels (chunk_view.gd update_lods); Viewport.mesh_lod_threshold takes the same for
## Godot's own LODs, which only the shadow stand-ins and creatures still have.
static var lod_threshold := 1.0
## Every model at its full level, wherever it is, switched without a fade, and Godot's own LODs off
## (full_detail.gd, for a screenshot).
static var full_detail := false
## Whether models get LODs of their own (off: only shadow stand-ins; for comparisons).
static var view_lods := true

## Settings > Graphics > Level of detail: Viewport.mesh_lod_threshold (pixels of error the view
## allows) and the far shadow stand-ins' lod_bias. Medium (High's preset) was 2 px: on a copy of
## the owner's save 4 px drew 2.0 ms less GPU a frame from the default view (2.6 zoomed out, 3.6
## at the furthest zoom) with no difference to see in screenshots near or far; the stand-ins'
## lod_bias alone was worth 0.04 ms. 6 px (another 0.95 ms) took the dots off green circuits on belts.
## The stand-ins' bias gives their shadows' error on screen: High 1 px, Medium 2 px, Low 8 px (the
## view's threshold over the bias). Their shadows are drawn once a frame and the error still grows with
## distance in tiles, so far chunks and long zooms stay cheap; the Shadows setting decides the rest.
## The third value is max_lines.
const QUALITY := {"high": [1.0, 1.0, 1440.0], "medium": [4.0, 2.0, 1440.0], "low": [7.5, 0.5, 1080.0],
	"ultra": [0.75, 1.0, 2160.0]}
const LOD_DIST_REF := 48.0
const QUALITY_START_DIST := {"low": 24.0, "medium": 48.0, "high": 72.0, "ultra": 96.0}
const QUALITY_DIST_SCALE := {"low": 0.52, "medium": 1.0, "high": 1.35, "ultra": 1.75}
const LEGACY_LOW := [4.0, 0.5, 1080.0]
static var old_low_lod := Switches.has("--lod-low=old")
static var distance_scale := 1.0
static var custom_distance := 0.0
## Before that (--legacy-render, the stutter probe's "legacy render").
const LEGACY_THRESHOLDS := {"high": 1.0, "medium": 2.0, "low": 4.0}
static var _legacy := Switches.has("--legacy-render")


static func _quality_spec(quality: String) -> Array:
	if old_low_lod and quality == "low":
		return LEGACY_LOW
	return QUALITY.get(quality, QUALITY["high"])


## The shadow stand-in for `mesh` (maybe still being made: see is_ready), or null when the model
## casts its own shadow (small, or a creature whose limbs move in the shader). Asking for it also
## starts the model's own LODs.
static func proxy_for(mesh: Mesh) -> ArrayMesh:
	if _proxies.has(mesh):
		return _proxies[mesh]
	var t0 := Time.get_ticks_usec()
	var proxy: ArrayMesh = null
	var job := _job_for(mesh as ArrayMesh)
	main_usec += Time.get_ticks_usec() - t0
	if job != null:
		proxy = ArrayMesh.new()
		_queue.append([job, proxy, mesh])
	_proxies[mesh] = proxy
	return proxy


## --no-part-levels: a modeller's baked moving parts drawn whole everywhere, as before (for comparing).
static var part_levels := not (Switches.has("--no-part-levels"))
## Turrets' heads too (a gun turret's is half of it), which turn: they cast their own shadow, of the level drawn, not a
## stand-in's at rest (part_rests). --turret-head-levels=off: whole everywhere, as before 0.3.4.
static var turret_levels := Switches.on("--turret-head-levels")
static var _part_textured := {}  # part mesh -> whether it gets levels


## Whether a moving part gets the model's kind of levels: a modeller's textured baked part (a belt's
## base and rollers, a splitter's body: on Vasillo's belts two thirds of a tile's 1,332 triangles,
## drawn whole to the edge of the view while the body beside it simplified). Its levels keep its own
## vertices, so the bone data in them (CUSTOM3) still plays the animation, and its materials (the
## part's shader parameters) are shared. Its shadow is a stand-in at rest, as a body's (chunk_view.gd).
static func part_has_levels(part) -> bool:
	if not part_levels or part == null or not (part.mesh is ArrayMesh) \
			or not (part.kind == "baked" or (turret_levels and part.kind == "turret_head")):
		return false
	var known: Variant = _part_textured.get(part.mesh)
	if known == null:
		known = textured(part.mesh) and (part.mesh as ArrayMesh).has_meta(ARRAYS_META)
		_part_textured[part.mesh] = known
	return bool(known)


## Whether such a part's shadow is its stand-in's, at rest.
static func part_rests(part) -> bool:
	return part_has_levels(part) and part.kind == "baked"


## View LODs only, no shadow stand-in, for a mesh whose shadow must stay its own: creatures, whose
## limbs bend in the shader (a static stand-in's shadow wouldn't walk). The LODs keep the model's
## own vertices, so the rig's data in them still bends what is left. Asked once per mesh; the
## result is a new mesh (lod_copy), which the asker swaps in: rebuilding a mesh in place while it
## is drawn (as _give_lods does) stalled the renderer for 330-600 ms at a fight's first corpses.
static func request_view_lods(mesh: ArrayMesh) -> void:
	if mesh == null or not view_lods or _view_only.has(mesh):
		return
	ModelLodsMath._nat()
	_view_only[mesh] = true
	var job := Job.new()
	job.proxy = false
	for i in mesh.get_surface_count():
		if mesh.surface_get_primitive_type(i) != Mesh.PRIMITIVE_TRIANGLES:
			return
		var arrays := arrays_of(mesh, i)
		if arrays[Mesh.ARRAY_BONES] != null:
			return
		job.surfaces.append([arrays[Mesh.ARRAY_VERTEX], arrays[Mesh.ARRAY_NORMAL], arrays[Mesh.ARRAY_INDEX], arrays[Mesh.ARRAY_CUSTOM2]])
	_queue.append([job, null, mesh])


static func is_ready(proxy: ArrayMesh) -> bool:
	return _ready.has(proxy)


## Whether `proxy` carries a tree crown surface (used so SHADOWS_NEAR keeps real leaf-card shadows).
static func has_crown(proxy: Mesh) -> bool:
	if proxy == null:
		return false
	if _crown_proxies.has(proxy):
		return true
	if _leaf_material != null:
		for i in proxy.get_surface_count():
			if proxy.surface_get_material(i) == _leaf_material:
				return true
	return false


## The stand-ins' material: lifted by the hills as their models are (shaders/shadow_stand_in.gdshader).
## A plain material cast from y = 0, under hills' ground: low models' shadows were lost there.
static func material() -> ShaderMaterial:
	if _material == null:
		_material = ShaderMaterial.new()
		_material.shader = preload("res://shaders/shadow_stand_in.gdshader")
	return _material


## The stand-ins' material on the low ground: lifted by the ground without its cliffs' terraces, as the
## model it stands in for is (a cliff's rock: ModelLibrary.sits_low).
static func low_material() -> ShaderMaterial:
	if _low_material == null:
		_low_material = ShaderMaterial.new()
		_low_material.shader = preload("res://shaders/shadow_stand_in.gdshader")
		_low_material.set_shader_parameter("ground_low", true)
	return _low_material


## The stand-in material for `model`: low_material() when it sits on the low ground, else material().
static func material_for(model: Mesh) -> ShaderMaterial:
	return low_material() if low_stand_ins and sits_low(model) else material()


## What stands in for a model that sits on the low ground (its materials' ground_low: a cliff's rock,
## model_library.gd _factorio) is lifted the same way: its shadow stand-in (here) and its far merge
## (far_chunks.gd). Lifted by the terraced ground instead, a cliff's stand-in floated up to the terrace's
## height (2.2 tiles with Terrain Elevation) over its rock and shaded all of it and the ground at its
## foot, sunlit faces too. --cliff-low-shadow=old: as before.
static var low_stand_ins := not (Switches.has("--cliff-low-shadow=old"))


## Whether `mesh` sits on the low ground: one of its materials (or a merged one's rows) has ground_low.
static func sits_low(mesh: Mesh) -> bool:
	if mesh == null:
		return false
	for i in mesh.get_surface_count():
		var m := mesh.surface_get_material(i)
		var all: Array = [m]
		if m != null and m.has_meta(ROWS_META):
			all.append_array(m.get_meta(ROWS_META))
		for row in all:
			if row is ShaderMaterial and (row as ShaderMaterial).get_shader_parameter("ground_low") == true:
				return true
	return false


## A tree crown's stand-in material: as material(), dropping the leaves and cores pollution took
## (shaders/shadow_stand_in_leaf.gdshader), as the crown itself drops them.
static func leaf_material() -> ShaderMaterial:
	if _leaf_material == null:
		_leaf_material = ShaderMaterial.new()
		_leaf_material.shader = preload("res://shaders/shadow_stand_in_leaf.gdshader")
	return _leaf_material


## Whether a material draws leaf cards (a merged one: any of its rows).
static func _has_cards(sm: ShaderMaterial) -> bool:
	if sm.resource_name.begins_with("leafcard"):
		return true
	if sm.has_meta(ROWS_META):
		for row: Material in sm.get_meta(ROWS_META):
			if row != null and row.resource_name.begins_with("leafcard"):
				return true
	return false


static func _job_for(mesh: ArrayMesh) -> Job:
	if mesh == null:
		return null
	ModelLodsMath._nat()
	var job := Job.new()
	job.view_lods = view_lods
	job.textured = textured(mesh)
	job.density_lod = textured_density_lod
	job.patched = seam_levels and mesh.has_meta(SEAM_META)
	job.body_long = float(mesh.get_meta(PART_META)[0]) if gear_levels and mesh.has_meta(PART_META) else 0.0
	var triangles := 0
	for i in mesh.get_surface_count():
		var sm := mesh.surface_get_material(i) as ShaderMaterial
		var rig = sm.get_shader_parameter("rig_mode") if sm != null else null
		if rig != null and int(rig) != 0:
			return null
		# A tree's crown is many separate leaf cards: keep whole cards in view LODs (decimating
		# cards instead of welding them, which relit crowns as shapes merged) while simplifying
		# bark and cores cleanly; --tree-lod=off keeps crowns whole at every distance.
		if sm != null and _has_cards(sm):
			job.tree_cards = true
			job.proxy_lods = false
			if not tree_lods:
				job.view_lods = false
		if sm != null and sm.shader == LeafShader:
			if sm.resource_name.begins_with(CANOPY_PREFIX):
				job.authored_canopy = true
			job.crown[job.surfaces.size()] = sm.get_shader_parameter("leaf_core") == true
		elif sm != null and sm.shader == ThrusterPlumeShader:
			job.exhaust[job.surfaces.size()] = true
		if mesh.surface_get_primitive_type(i) != Mesh.PRIMITIVE_TRIANGLES:
			return null
		var arrays := arrays_of(mesh, i)
		if arrays[Mesh.ARRAY_BONES] != null:
			job.view_lods = false
		var idx = arrays[Mesh.ARRAY_INDEX]
		job.surfaces.append([arrays[Mesh.ARRAY_VERTEX], arrays[Mesh.ARRAY_NORMAL], idx, arrays[Mesh.ARRAY_CUSTOM2], arrays])
		triangles += (idx as PackedInt32Array).size() / 3 if idx != null else (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
	return job if triangles >= MIN_TRIANGLES else null


## Finished jobs are shown (the stand-in's surface made, the model's levels made as meshes of their
## own, or a view-only copy with its LODs) for at most this long a frame, at least one a frame: on the
## owner's save the first poll after joining finished several models in one frame, a second long.
## --lods-finish-usec=N (0: all at once, as before).
static var finish_usec := 2000
## The slowest finishes so far: [ms, model name, surfaces, kind] (--stutter-probe prints them).
static var slowest: Array = []
static var _finish_arg_read := false


## Starts waiting jobs and shows finished ones. True when some proxy became ready.
static func poll() -> bool:
	ModelLodsMath._nat()
	var t0 := Time.get_ticks_usec()
	if not _finish_arg_read:
		_finish_arg_read = true
		for a in Switches.args():
			if a.begins_with("--lods-finish-usec="):
				finish_usec = maxi(0, int(a.substr(19)))
	var done := false
	var finished := 0
	for i in range(_running.size() - 1, -1, -1):
		var entry: Array = _running[i]
		if int(entry[0]) >= 0:  # -1: finish_all() already waited for it
			if not JobPool.task_done(entry[0], "lods"):
				continue
			if finish_usec > 0 and finished > 0 and Time.get_ticks_usec() - t0 > finish_usec:
				break  # the rest next frame
			JobPool.task_finish(entry[0], "lods")
		_running.remove_at(i)
		finished += 1
		var tf := Time.get_ticks_usec()
		var job: Job = entry[1]
		if job.aborted:
			continue
		var proxy: ArrayMesh = entry[2]
		var kind := ""
		if proxy != null and (job.indices.size() >= 3 or job.crown_vertices.size() >= 3):
			if job.indices.size() >= 3:
				var arrays := []
				arrays.resize(Mesh.ARRAY_MAX)
				arrays[Mesh.ARRAY_VERTEX] = job.vertices
				arrays[Mesh.ARRAY_NORMAL] = job.normals
				arrays[Mesh.ARRAY_INDEX] = job.indices
				proxy.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], job.lods)
				proxy.surface_set_material(proxy.get_surface_count() - 1, material_for(entry[3] as Mesh))
			if job.crown_vertices.size() >= 3:
				var crown := []
				crown.resize(Mesh.ARRAY_MAX)
				crown[Mesh.ARRAY_VERTEX] = job.crown_vertices
				crown[Mesh.ARRAY_TEX_UV] = job.crown_uvs
				proxy.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, crown)
				proxy.surface_set_material(proxy.get_surface_count() - 1, leaf_material())
				_crown_proxies[proxy] = true
			_ready[proxy] = true
			done = true
			kind = "proxy"
		if proxy == null and _view_only.has(entry[3]):
			var copy := _copy_with_lods(entry[3] as ArrayMesh, job.surface_lods)
			if copy != null:
				_lod_copies[entry[3]] = copy
			kind += "+copy"
		elif job.levels_done:
			_make_levels(entry[3] as ArrayMesh, job.levels, job.hull_level)
			kind += "+levels"
		elif (job.tree_cards and job.view_lods) or ((job.patched or job.body_long > 0.0) and job.textured and job.view_lods) or job.surface_lods.any(func(l: Dictionary) -> bool: return not l.is_empty()):
			_queue.append([job, null, entry[3]])
			kind += "+queued"
		var ms := (Time.get_ticks_usec() - tf) / 1000.0
		if ms > 2.0 and slowest.size() < 200:
			var m: Mesh = entry[3]
			slowest.append([snappedf(ms, 0.01), m.resource_name if m != null else "", m.get_surface_count() if m != null else 0, kind])
	while _running.size() < JOBS and not _queue.is_empty():
		var next: Array = _queue.pop_front()
		var queued: Job = next[0]
		var step := queued.run_levels if queued.proxy_done and queued.proxy else queued.run
		_running.append([JobPool.task(step, JobPool.FAR, "model lods", queued, "lods"), next[0], next[1], next[2]])
	if not _make_pending.is_empty():
		_pump_levels(t0)
	if done:
		generation += 1
	main_usec += Time.get_ticks_usec() - t0
	return done


## The model's levels as meshes of their own (the model itself is left as it is: rebuilding a mesh
## in place while it is drawn stalled the renderer), each with the model's bounds, so a chunk's
## culling doesn't change with its level.
static func _make_levels(mesh: ArrayMesh, made: Array, hull_level := []) -> void:
	if mesh == null or made.is_empty():
		return
	var use_levels := made
	if Job.hull_lod and not hull_level.is_empty():
		use_levels = made.duplicate()
		if use_levels.size() >= 4:
			use_levels[3] = hull_level
		else:
			use_levels.append(hull_level)
	var out: Array = []
	var scale := float(mesh.get_meta(PART_META)[1]) if gear_levels and mesh.has_meta(PART_META) else heavy_scale(mesh)
	var box := mesh.get_aabb()
	# A moving part's bounds over its whole motion (anim.gd setup_part, a baked part's bones).
	if mesh.custom_aabb.has_volume():
		box = mesh.custom_aabb
	for level: Array in use_levels:
		if (level[1] as Array).size() != mesh.get_surface_count():
			return
	if make_slice:
		_make_pending.append([mesh, use_levels, 0, out, box, scale])
		return
	for level: Array in use_levels:
		var per_surface: Array = level[1]
		var lod := ArrayMesh.new()
		for i in per_surface.size():
			lod.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, per_surface[i], [], {}, mesh.surface_get_format(i) & CUSTOM_FORMATS)
			lod.surface_set_material(i, mesh.surface_get_material(i))
			lod.surface_set_name(i, mesh.surface_get_name(i))
		lod.custom_aabb = box
		if OpaqueFade.enabled():
			lod.set_meta(ARRAYS_META, per_surface)  # (the fade's twin mesh is built from it, opaque_fade.gd)
		lod.resource_name = mesh.resource_name
		out.append([lod, float(level[0]), float(level[2]) if level.size() > 2 else 0.0, scale])
	_levels[mesh] = out
	level_generation += 1
	lod_models += 1


## --lods-make-slice=off: _make_levels makes every level in the poll that finished the job, as before.
static var make_slice := Switches.on("--lods-make-slice")
static var _make_pending: Array = []  # [mesh, made, next level index, out so far, box, scale]


## Levels waiting to be made, one level at a time within `finish_usec` a frame (at least one).
static func _pump_levels(t0 := -1) -> void:
	if t0 < 0:
		t0 = Time.get_ticks_usec()
	var made_one := false
	while not _make_pending.is_empty():
		var job: Array = _make_pending[0]
		var mesh: ArrayMesh = job[0]
		var made: Array = job[1]
		var i: int = job[2]
		if i >= made.size():
			_make_pending.pop_front()
			_levels[mesh] = job[3]
			level_generation += 1
			lod_models += 1
			continue
		if made_one and finish_usec > 0 and Time.get_ticks_usec() - t0 > finish_usec:
			return
		var level: Array = made[i]
		var per_surface: Array = level[1]
		var lod := ArrayMesh.new()
		for s in per_surface.size():
			lod.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, per_surface[s], [], {}, mesh.surface_get_format(s) & CUSTOM_FORMATS)
			lod.surface_set_material(s, mesh.surface_get_material(s))
			lod.surface_set_name(s, mesh.surface_get_name(s))
		lod.custom_aabb = job[4]
		if OpaqueFade.enabled():
			lod.set_meta(ARRAYS_META, per_surface)
		lod.resource_name = mesh.resource_name
		(job[3] as Array).append([lod, float(level[0]), float(level[2]) if level.size() > 2 else 0.0, job[5]])
		job[2] = i + 1
		made_one = true


## A new mesh with `mesh`'s surfaces and these LODs (null when none were made), keeping the CPU
## copy of its arrays.
static func _copy_with_lods(mesh: ArrayMesh, per_surface: Array) -> ArrayMesh:
	if mesh == null or per_surface.size() != mesh.get_surface_count() or per_surface.all(func(l: Dictionary) -> bool: return l.is_empty()):
		return null
	var out := ArrayMesh.new()
	var kept: Array = []
	for i in mesh.get_surface_count():
		var arrays := arrays_of(mesh, i)
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], per_surface[i], mesh.surface_get_format(i) & CUSTOM_FORMATS)
		out.surface_set_material(i, mesh.surface_get_material(i))
		out.surface_set_name(i, mesh.surface_get_name(i))
		kept.append(arrays)
	out.set_meta(ARRAYS_META, kept)
	out.resource_name = mesh.resource_name
	lod_models += 1
	return out


static func busy() -> bool:
	return not _queue.is_empty() or not _running.is_empty() or not _make_pending.is_empty()


## Waits for the jobs on worker threads (tests). What they made is still shown by the next poll(),
## and waiting jobs stay queued.
static func finish_all() -> void:
	for entry in _running:
		if int(entry[0]) >= 0:
			JobPool.let_go(entry[0])
			entry[0] = -1


## A world or the menu backdrop is leaving the tree (world.gd _exit_tree): never stall the main
## thread waiting for worker jobs. While the game goes on they finish in the background on their own
## RefCounted inputs, and the next world's poll() shows them (a job cancelled as it runs is dropped by the
## pool: its entry here would hold one of the JOBS places for good). On quit what waits is dropped.
static func leave() -> void:
	if not Workers.quitting:
		return
	_queue.clear()
	_make_pending.clear()
	for i in range(_running.size() - 1, -1, -1):
		var entry: Array = _running[i]
		var id := int(entry[0])
		if id >= 0 and JobPool.cancel(id):
			_running.remove_at(i)


## Program quit (main.gd _exit_tree, after JobPool.quit): drops waiting work and waits for any
## tasks still on WorkerThreadPool (--job-pool=off / --render-safe-jobs=off).
static func wait_running() -> void:
	_queue.clear()
	_make_pending.clear()
	for entry: Array in _running:
		if int(entry[0]) >= 0:
			JobPool.let_go(entry[0])
			entry[0] = -1
	_running.clear()


## Drops cached proxies, view LOD copies, levels, and queued/pending LOD work for `mesh`.
static func forget_mesh(mesh: Mesh) -> void:
	if mesh == null:
		return
	for i in range(_running.size() - 1, -1, -1):
		var entry: Array = _running[i]
		if entry[3] == mesh:
			if int(entry[0]) >= 0:
				JobPool.task_finish(int(entry[0]), "lods")
			_running.remove_at(i)
	for i in range(_queue.size() - 1, -1, -1):
		if (_queue[i] as Array)[2] == mesh:
			_queue.remove_at(i)
	for i in range(_make_pending.size() - 1, -1, -1):
		if (_make_pending[i] as Array)[0] == mesh:
			_make_pending.remove_at(i)
	var proxy: Variant = _proxies.get(mesh)
	if proxy is ArrayMesh:
		_ready.erase(proxy)
		_crown_proxies.erase(proxy)
	_proxies.erase(mesh)
	_view_only.erase(mesh)
	_lod_copies.erase(mesh)
	_levels.erase(mesh)
	_part_textured.erase(mesh)


## Settings > Graphics > Level of detail (and optional custom LOD falloff distance in tiles).
static func apply_quality(quality: String, viewport: Viewport, lod_dist := 0.0) -> void:
	var prev_thresh := lod_threshold
	var prev_scale := distance_scale
	custom_distance = maxf(lod_dist, 0.0)
	_quality = quality
	quality_name = quality
	if custom_distance > 0.0:
		distance_scale = clampf(custom_distance / LOD_DIST_REF, 0.2, 4.0)
		lod_threshold = clampf(4.0 / distance_scale, 0.5, 16.0)
		lod_bias = clampf(2.0 * distance_scale, 0.35, 2.0)
		max_lines = 1080.0 if custom_distance <= 32.0 else (2160.0 if custom_distance >= 88.0 else 1440.0)
	else:
		var q := _quality_spec(quality)
		lod_bias = float(q[1])
		lod_threshold = float(q[0])
		max_lines = float(q[2])
		distance_scale = 1.0 if (old_low_lod and quality == "low") else float(QUALITY_DIST_SCALE.get(quality, 1.0))
	for arg in Switches.args():
		if arg.begins_with("--lod-lines="):
			max_lines = maxf(float(arg.get_slice("=", 1)), 0.0)
	if not is_equal_approx(lod_threshold, prev_thresh) or not is_equal_approx(distance_scale, prev_scale):
		level_generation += 1
	fit_lines(viewport)


## The most lines a picture is counted as when pixels of error become tiles (world.gd _update_lods,
## the shadow stand-ins through Viewport.mesh_lod_threshold) and when ao_zoom.gd measures tiles a
## pixel: a taller one is counted as this tall, so a model switches at the size on screen it does at
## 1440p and 4K doesn't keep detail twice as far (belt_lods.gd's MAX_LINES does the same for belts).
## At 4K the owner's base drew 4.4-4.9 million triangles in a 45-tile view: a pixel of error there is
## half a 1080p one. By Level of detail (QUALITY's third value): High and Medium 1440, Low 1080.
## --lod-lines=<n> sets it whatever the setting (0: every real line, as before 0.2.1).
static var max_lines := 1440.0
static var _quality := "medium"
static var quality_name := "medium"


## `lines` as the levels of detail count them (max_lines), at least 1.
static func counted_lines(lines: float) -> float:
	return maxf(minf(lines, max_lines) if max_lines > 0.0 else lines, 1.0)


## Viewport.mesh_lod_threshold for the Level of detail setting and the window's height: Godot measures
## its error in the viewport's real pixels, so on a picture taller than max_lines it is allowed that
## many times more of them. main.gd calls it again when the window changes size.
static func fit_lines(viewport: Viewport) -> void:
	if viewport == null:
		return
	if full_detail:
		viewport.mesh_lod_threshold = 0.0
	elif _legacy:
		viewport.mesh_lod_threshold = float(LEGACY_THRESHOLDS.get(_quality, 1.0))
	else:
		var lines := float((viewport as Window).size.y) if viewport is Window else viewport.get_visible_rect().size.y
		viewport.mesh_lod_threshold = lod_threshold * maxf(lines, 1.0) / counted_lines(lines)
