extends RefCounted
## Builds one chunk's terrain mesh arrays, off the main thread (world.gd runs these on JobPool).
## Everything it reads is copied in on the main thread, so a job never touches the scene, the
## prototype database or the texture cache while it runs. Thin wrapper around TerrainMesherNative.
##
## Land tiles and banks go in one surface, water in another with its own material. With a
## Factorio install every tile carries its variant of Factorio's tile picture and which higher
## neighbours spread over its edges (see terrain_textures.gd and terrain.gdshader). A tile whose
## picture isn't loaded yet is drawn in its map colour, and its id is listed in `missing` so the
## world can load it and build the chunk again.

const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const NATIVE := &"TerrainMesherNative"

const SIZE := 32
## Water is drawn below the land. Where land meets water (or a neighbour that isn't loaded yet)
## the land tile gets a bank face down past the water surface, so there's no gap to see through.
const WATER_Y := -0.2
const BANK_BOTTOM := -0.45
## With Factorio's textures the shore is a wet shelf just above the water instead of a bank: under
## the ragged edge of the ground, and reaching into the water tiles beside it. CUSTOM1.y tells
## the terrain shader which.
const SHELF_Y := WATER_Y + 0.01
## Inland corners of SHELF_UNDER_LAND sit right under y = 0.0 land (no Z-fighting in reverse-Z),
## sealing the 0.19-tile shore gap at oblique angles (Q4).
const SHELF_INLAND_Y := -0.004
const SHELF_UNDER_LAND := 1.0
const SHELF_OVER_WATER := 2.0
const SHORE_SUBDIV := 4
## --shore-bank=old: flat SHELF_UNDER_LAND at SHELF_Y and no vertical banks on coarse chunks.
static var shore_bank_old: bool = Switches.value("--shore-bank") == "old"
## The coast in the water tiles, half a tile from the land, as Factorio draws it (shaders/shore_bank.gdshaderinc, "the
## filled shore"): slanting strips of land stay whole, slanting shores are straight. --shore-line=old: cut out of
## the land tiles, as before; the two older shore switches and --terrain-opt=old keep that too, near and far.
static var shore_fill: bool = shore_wanted()
## On CUSTOM1.x of a coast quad that lies on a water tile (terrain_common.gdshaderinc SHORE_FILL).
const SHORE_FILL := 256
## What a tile is, for banks and shore foam. Unknown: its chunk isn't loaded. Void: empty space
## around a space platform, where nothing is drawn and the foundation's edge shows its depth.
const LAND := 0
const WATER := 1
const UNKNOWN := 2
const VOID := 3
const DECK_BOTTOM := -0.6
const PADDED := SIZE + 2  # a chunk's tiles plus a one-tile border from its neighbours
const COARSE := 4  # tiles a side of a far chunk's ground quads (`coarse`)
## --terrain-opt=old: the coast's quads stay in `land`, drawn with Visuals' one terrain_old.gdshader.
static var shore_split: bool = not (Switches.has("--terrain-opt=old"))
const SIDES: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
## The 8 neighbours in the shaders' mask order: E W S N SE SW NE NW (Factorio's x east, y south).
const NEIGHBOURS: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1),
	Vector2i(1, 1), Vector2i(-1, 1), Vector2i(1, -1), Vector2i(-1, -1)]
## The same neighbours as offsets in the padded arrays.
const OFFSETS: Array[int] = [1, -1, PADDED, -PADDED, PADDED + 1, PADDED - 1, 1 - PADDED, -1 - PADDED]

# --- input (set by caller) --------------------------------------------------------------------
var coord := Vector2i.ZERO
var tile_ids := PackedInt32Array()
## The 3x3 chunks' tiles, row by row from the north-west (index 4 is this chunk); empty: not loaded.
var around: Array[PackedInt32Array] = []
var colors := PackedColorArray()  # per tile id
var kind_of := PackedByteArray()  # per tile id: 0 land, 1 water, 2 void (ProtoDB.tile_is_water)
var gfx_of: Array = []  # per tile id: TerrainTextures.TileGfx, or null while its picture isn't loaded
var textured := false
var slots := PackedInt32Array()  # cached variant slots (x + 64 * y), empty: work them out
var tiles_rev := -1  # the chunk's ChunkView.tiles_rev at the start
## Circular cutouts for rocket silo launch shafts: Vector3(cx, cz, radius) in world tiles.
var silo_holes := PackedVector3Array()
## Far ground (world.gd COARSE_FROM): one quad per COARSE x COARSE tiles in the block's most common
## tile, without transitions, banks or shores.
var coarse := false
## Raised border stones along paving's edges (Visuals.paving_borders): each tile id's rank (border_ranks). Empty:
## none, the mesh as ever.
var border_ranks := PackedByteArray()
# --- output -----------------------------------------------------------------------------------
var land: TerrainSurface
## The coast's quads (terrain_shore.gdshader, Visuals.terrain_shore_material()): the ground over the edges of a water
## tile by the land and the wet shelf under it (--shore-line=old: the wet shelf under a land tile that touches
## water, that tile itself, and the shelf over the water beside it). Their shader cuts the
## ragged shore with `discard`, which the rest of the ground (`land`, terrain.gdshader) has none of, so the
## interior keeps the hardware's early depth test. Empty with --terrain-opt=old (all in `land`).
var shore: TerrainSurface
var water: TerrainSurface
## The raised border stones' arrays, in the chunk's own space (BORDER_FORMAT), or empty.
var borders: Array = []
const BORDER_FORMAT := Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
## Ids drawn without their picture because it isn't loaded (yet).
var missing := PackedInt32Array()
var usec := 0  # how long run() took

static var _lib: Object = null
static var _lib_looked := false
static var _lib_mutex := Mutex.new()
static var _gfx_cache_mutex := Mutex.new()
static var _gfx_cache_ref: Array = []
static var _gfx_cache_hash := 0
static var _gfx_cache_packed := {}


## TerrainMesherNative (stateless, shared), or null without the C++ library.
static func _native() -> Object:
	_lib_mutex.lock()
	if not _lib_looked:
		_lib_looked = true
		if OS.get_thread_caller_id() == OS.get_main_thread_id() and not ClassDB.class_exists(NATIVE):
			NativeLibrary.ensure()
		if ClassDB.class_exists(NATIVE):
			_lib = ClassDB.instantiate(NATIVE)
	var out: Object = _lib
	_lib_mutex.unlock()
	return out


## Whether the switches leave the shore in the water tiles (`shore_fill`; visuals.gd water_material asks the same).
static func shore_wanted() -> bool:
	return Switches.value("--shore-line") != "old" and Switches.value("--shore-corners") != "old" \
		and Switches.value("--shore-bank") != "old" and not Switches.has("--terrain-opt=old")


## What is among a chunk's tiles: HAS_LAND, HAS_WATER, 4 empty space, added up; 0: not loaded.
const HAS_LAND := 1
const HAS_WATER := 2


static func kinds_in(ids: PackedInt32Array, kinds: PackedByteArray) -> int:
	if _native() == null or not ClassDB.class_has_method(NATIVE, &"kinds_in"):
		return 0 if ids.is_empty() else HAS_LAND | HAS_WATER  # (a library from before: anything may be)
	return int(ClassDB.class_call_static(NATIVE, &"kinds_in", ids, kinds))


## Builds the arrays via TerrainMesherNative. Safe to call on a worker thread.
func run() -> void:
	var t0 := Time.get_ticks_usec()
	land = TerrainSurface.new()
	shore = TerrainSurface.new()
	water = TerrainSurface.new()
	borders = []
	missing = PackedInt32Array()
	if tile_ids.size() == SIZE * SIZE:
		var nat := _native()
		if nat != null:
			var params := _pack_gfx_cached(gfx_of)
			params[&"coord"] = coord
			params[&"tile_ids"] = tile_ids
			params[&"around"] = around
			params[&"colors"] = colors
			params[&"kind_of"] = kind_of
			params[&"slots"] = slots
			params[&"textured"] = textured
			params[&"coarse"] = coarse
			params[&"shore_split"] = shore_split
			params[&"shore_bank_old"] = shore_bank_old
			params[&"shore_fill"] = shore_fill
			params[&"silo_holes"] = silo_holes
			if not border_ranks.is_empty():
				params[&"border_ranks"] = border_ranks
			params[&"slot_uv"] = TerrainTextures.slot_uv()
			var res: Dictionary = nat.call(&"build", params)
			var land_arr: Array = res.get(&"land", [])
			var shore_arr: Array = res.get(&"shore", [])
			var water_arr: Array = res.get(&"water", [])
			land = _surface_from_arrays(land_arr)
			shore = _surface_from_arrays(shore_arr)
			water = _surface_from_arrays(water_arr)
			borders = res.get(&"borders", [])
			slots = res.get(&"slots", PackedInt32Array())
			missing = res.get(&"missing", PackedInt32Array())
	usec = Time.get_ticks_usec() - t0


static func _pack_gfx_cached(gfx: Array) -> Dictionary:
	if gfx.size() <= 8:
		return _pack_gfx(gfx)
	var h := gfx.hash()
	_gfx_cache_mutex.lock()
	if is_same(gfx, _gfx_cache_ref) and h == _gfx_cache_hash:
		var cached := _gfx_cache_packed.duplicate(false)
		_gfx_cache_mutex.unlock()
		return cached
	_gfx_cache_mutex.unlock()
	var packed := _pack_gfx(gfx)
	_gfx_cache_mutex.lock()
	_gfx_cache_ref = gfx
	_gfx_cache_hash = h
	_gfx_cache_packed = packed
	var copy := packed.duplicate(false)
	_gfx_cache_mutex.unlock()
	return copy


static func _native_instance() -> Object:
	return _native()


static func _pack_gfx(gfx: Array) -> Dictionary:
	var n := gfx.size()
	var present := PackedByteArray()
	var layer := PackedInt32Array()
	var priority := PackedInt32Array()
	var spills := PackedByteArray()
	var water_f := PackedByteArray()
	var surface := PackedFloat32Array()
	var name_hash := PackedInt64Array()
	var mat_x := PackedInt32Array()
	var mat_y := PackedInt32Array()
	var mat_count := PackedInt32Array()
	var size_start := PackedInt32Array()
	var size_count := PackedInt32Array()
	if n > 0:
		present.resize(n)
		layer.resize(n)
		priority.resize(n)
		spills.resize(n)
		water_f.resize(n)
		surface.resize(n)
		name_hash.resize(n)
		mat_x.resize(n)
		mat_y.resize(n)
		mat_count.resize(n)
		size_start.resize(n)
		size_count.resize(n)
	var size_s := PackedInt32Array()
	var size_prob := PackedFloat32Array()
	var size_cum_start := PackedInt32Array()
	var size_cum_count := PackedInt32Array()
	var size_cum := PackedFloat32Array()
	var has_paving_edges := false
	var paving_rank := PackedByteArray()
	paving_rank.resize(n)
	var tints := PackedColorArray()  # only when a floor here is coloured
	var path_layer := -1
	var deck_layer := -1
	var paving_ids := PackedInt32Array()
	for id in n:
		var g: TerrainTextures.TileGfx = gfx[id]
		if g == null:
			continue
		present[id] = 1
		layer[id] = g.layer
		if g.orbital_deck:
			deck_layer = g.layer
		priority[id] = g.priority
		spills[id] = 1 if g.spills else 0
		if g.layer >= 0 and not g.water:
			paving_rank[id] = 1 if g.spills else g.paving_rank
			if g.edge_tint != Color.WHITE:
				if tints.is_empty():
					tints.resize(n)
					tints.fill(Color.WHITE)
				tints[id] = g.edge_tint
		if g.layer >= 0 and g.paving_edge:
			has_paving_edges = true
		elif g.layer >= 0 and g.paving_rise > 0.0:
			paving_ids.append(id)
		water_f[id] = 1 if g.water else 0
		surface[id] = g.surface
		name_hash[id] = g.name_hash
		mat_x[id] = g.material.x
		mat_y[id] = g.material.y
		mat_count[id] = g.material_count
		var szs: Array = g.sizes
		var sc := szs.size()
		size_start[id] = size_s.size()
		size_count[id] = sc
		for k in sc:
			var entry: Array = szs[k]
			size_s.append(int(entry[0]))
			size_prob.append(float(entry[1]))
			var cum: PackedFloat32Array = entry[2]
			size_cum_start.append(size_cum.size())
			size_cum_count.append(cum.size())
			size_cum.append_array(cum)
	# The native masks also cover adjacent chunks. Soil marks exposed edges on either
	# floor. Only a continuous stone path can finish a partial cobble on a lower-ranked
	# concrete slab. Both ranks stay below all natural tiles.
	if has_paving_edges:
		for id in paving_ids:
			var cobbles: bool = gfx[id].name == "stone-path" and gfx[id].relief_depth > 0.0
			priority[id] = -1 if cobbles else -2
			if cobbles:
				path_layer = layer[id]
	return {
		&"gfx_present": present,
		&"gfx_layer": layer,
		&"gfx_priority": priority,
		&"gfx_spills": spills,
		&"gfx_paving_rank": paving_rank,
		&"gfx_tint": tints,
		# A tile between three higher grounds carries all three. The lowest left out (as it was with Factorio's own
		# pictures), that ground ended in a straight line along the tile. terrain_old.gdshader reads only two.
		&"gfx_extra_spread": shore_split,
		&"gfx_path_layer": path_layer,
		&"gfx_deck_layer": deck_layer,
		&"gfx_water": water_f,
		&"gfx_surface": surface,
		&"gfx_name_hash": name_hash,
		&"gfx_mat_x": mat_x,
		&"gfx_mat_y": mat_y,
		&"gfx_mat_count": mat_count,
		&"gfx_size_start": size_start,
		&"gfx_size_count": size_count,
		&"size_s": size_s,
		&"size_prob": size_prob,
		&"size_cum_start": size_cum_start,
		&"size_cum_count": size_cum_count,
		&"size_cum": size_cum,
	}


static func _surface_from_arrays(arr: Array) -> TerrainSurface:
	var s := TerrainSurface.new()
	if arr.size() == Mesh.ARRAY_MAX:
		s._arrays = arr
		s.verts = arr[Mesh.ARRAY_VERTEX]
		s.normals = arr[Mesh.ARRAY_NORMAL]
		s.colors = arr[Mesh.ARRAY_COLOR]
		s.uvs = arr[Mesh.ARRAY_TEX_UV]
		s.origins = arr[Mesh.ARRAY_TEX_UV2]
		s.custom0 = arr[Mesh.ARRAY_CUSTOM0]
		s.custom1 = arr[Mesh.ARRAY_CUSTOM1]
		s.indices = arr[Mesh.ARRAY_INDEX]
	return s


## Mesh arrays for one terrain surface. UV is the tile's slot in its texture layer;
## CUSTOM0 and CUSTOM1 carry per-tile data for the shaders.
class TerrainSurface:
	const FORMAT := (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var uvs := PackedVector2Array()
	var origins := PackedVector2Array()  # UV2: the tile's corner, so shaders know which tile a pixel is in
	var custom0 := PackedFloat32Array()
	var custom1 := PackedFloat32Array()
	var indices := PackedInt32Array()
	var _arrays: Array = []

	func has_faces() -> bool:
		return not indices.is_empty()

	func arrays() -> Array:
		if _arrays.size() == Mesh.ARRAY_MAX:
			return _arrays
		var a := []
		a.resize(Mesh.ARRAY_MAX)
		a[Mesh.ARRAY_VERTEX] = verts
		a[Mesh.ARRAY_NORMAL] = normals
		a[Mesh.ARRAY_COLOR] = colors
		a[Mesh.ARRAY_TEX_UV] = uvs
		a[Mesh.ARRAY_TEX_UV2] = origins
		a[Mesh.ARRAY_CUSTOM0] = custom0
		a[Mesh.ARRAY_CUSTOM1] = custom1
		a[Mesh.ARRAY_INDEX] = indices
		return a
