extends RefCounted
## api.terrain (1.2): hills under the flat Factorio world, drawn only. Factorio stays flat and
## nothing an add-on gives here changes the game; Zenith lifts what it draws (the ground, every
## model, belts and their items, ghosts, wires, icons, effects) by the height under it, and the
## mouse's ground point and the camera follow (scripts/world/ground_height.gd).
##
## One field for the whole client: the last add-on to set it wins, and it is cleared when that
## add-on is switched off or the game ends.

const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
## The native height-field maths (client/native/belt_sim/src/terrain_field_native.cpp).
const NATIVE_FIELD := "TerrainFieldNative"

var _host
var _api


func _init(host, api) -> void:
	_host = host
	_api = api


## Sets the heights: `heights` an Image (FORMAT_RF, heights in tiles; FORMAT_RGF adds the ground
## without its cliffs' terraces in green, what cliffs' rock is seated on; FORMAT_RGBF adds how near
## a cliff each texel is in blue, 0-1, where the ground is tinted to bare rock and dirt; other
## formats are converted, their red channel read), its first texel's corner at world `origin` (x east, z south), each
## texel `tiles_per_texel` tiles square. Between texel centres the height is bilinear, outside
## the image it is 0: fade the edges to 0 yourself. An image with the meta `lift_range` (Vector2:
## its lowest and highest height) isn't measured (ground_height.gd). An image with the meta
## `fade_in` (float, seconds, up to 3) fades in over the field before it (or over flat ground),
## so new hills never pop up; without it the field shows at once, as before. Main thread only.
func set_heights(heights: Image, origin: Vector2, tiles_per_texel: float) -> void:
	GroundHeight.set_field(heights, origin, tiles_per_texel)
	_host.set("_terrain_owner", _api.id)


## (0.2.3, `has_method("native")`) Zenith's C++ for a height field's hot loops, a TerrainFieldNative,
## or null where the native library isn't (a source run that hasn't built it) or `--terrain-native=off`. Stateless:
## one object serves any number of worker threads. Its methods are the Terrain Elevation add-on's
## heights.gd stages (hills, cliffs, water_distance, base, pads, interleave; docs/ADDONS.md), giving
## the same floats as that GDScript. Main thread only (the library loads on it).
func native():
	if not Switches.on("--terrain-native"):
		return null
	if not NativeLibrary.ensure() or not ClassDB.class_exists(NATIVE_FIELD):
		return null
	return ClassDB.instantiate(NATIVE_FIELD)


## How many of an image's channels this Zenith reads (3: red, green and blue, as above). An add-on
## that gives three asks first (`has_method("channels")`): an older Zenith turned a three-channel
## image into one and lost the green.
func channels() -> int:
	return 3


## (1.99, `has_method("set_paving_borders")`) The border along the edges of stone path, concrete and refined concrete
## (their hazard, coloured and frozen kinds with them) as real stones standing `height` tiles over the paving (up
## to 0.12; 0: painted, as ever), in each kind's own style; they belong to the higher kind where two meet. The paving
## itself and everything on it stay where they are. Works with a height field or without one. The height may change
## every frame; going to or from 0 meshes the paved ground again. Main thread only.
func set_paving_borders(height: float) -> void:
	Visuals.set_paving_borders(height)
	_host.set("_borders_owner", _api.id if Visuals.paving_borders > 0.0 else "")


## Back to flat ground and painted borders (only if this add-on's field is the one shown).
func clear() -> void:
	if str(_host.get("_terrain_owner")) == _api.id:
		GroundHeight.clear()
		_host.set("_terrain_owner", "")
	if str(_host.get("_borders_owner")) == _api.id:
		Visuals.set_paving_borders(0.0)
		_host.set("_borders_owner", "")
	if _watched != 0:
		if is_instance_id_valid(_watched):
			var watched_obj: Object = instance_from_id(_watched)
			if is_instance_valid(watched_obj):
				if watched_obj.is_connected(&"entities_changed", _on_entities_changed):
					watched_obj.disconnect(&"entities_changed", _on_entities_changed)
				if watched_obj.has_signal(&"cliff_changed") and watched_obj.is_connected(&"cliff_changed", mark_cliff_changed):
					watched_obj.disconnect(&"cliff_changed", mark_cliff_changed)
				if watched_obj.has_signal(&"world_reset") and watched_obj.is_connected(&"world_reset", _on_world_reset):
					watched_obj.disconnect(&"world_reset", _on_world_reset)
		_watched = 0
	_changed.clear()
	_cliff_changed.clear()
	_read_revs.clear()


## Whether a field is shown now, and which square it covers (Rect2 in tiles; empty when off).
func is_on() -> bool:
	return GroundHeight.is_on()


func area() -> Rect2:
	return GroundHeight.area()


## The height drawn under a world point, in tiles (0 when off).
func height_at(x: float, z: float) -> float:
	return GroundHeight.at(x, z)


## The tiles of a drawn chunk (32 x 32, row by row from its north-west corner) as kinds:
## 0 land, 1 water, 2 empty space (a platform's void); an empty array when the chunk isn't
## loaded. A copy, cheap enough to take for every chunk on the main thread and read on a worker.
func chunk_kinds(chunk: Vector2i) -> PackedByteArray:
	var w = _host.game_node("world")
	if w == null:
		return PackedByteArray()
	var cv = w.chunks.get(chunk)
	if cv == null:
		return PackedByteArray()
	_remember_rev(chunk, cv)
	var ids: PackedInt32Array = cv.tile_ids
	if ids.size() != 32 * 32:
		return PackedByteArray()
	var kinds: PackedByteArray = w.protos.tile_is_water
	var out := PackedByteArray()
	out.resize(ids.size())
	var n := kinds.size()
	for i in ids.size():
		var id := ids[i]
		out[i] = kinds[id] if id >= 0 and id < n else 0
	return out


## The cliffs of a drawn chunk: [{position (Vector2, the middle of its 4 x 4 cell), orientation}].
## The orientation is Factorio's ("west-to-east", "none-to-north"...): the cliff runs from the
## middle of one edge of its cell to the middle of another ("none": the cell's middle, where a
## chain ends), with the high ground on its left.
func cliffs_in_chunk(chunk: Vector2i) -> Array:
	var out: Array = []
	var w = _host.game_node("world")
	_ensure_watched(w)
	if w == null or not w.chunks.has(chunk):
		return out
	var cv = w.chunks[chunk]
	_remember_rev(chunk, cv)
	for key in cv.entities:
		var r = cv.entities[key]
		var proto = w.protos.entity(r.proto_id)
		if proto == null or proto.type != "cliff":
			continue
		out.append({"position": r.pos, "orientation": str(r.extra.get("co", ""))})
	return out


## Types whose ground isn't levelled under them: the land itself, what grows or lies on it, and
## what drives over it (a car or tank parked on a hillside sat in a pit cut to its centre's height;
## rolling stock rides its rails, which stay levelled).
const NOT_BUILDINGS := ["cliff", "tree", "simple-entity", "resource", "fish", "corpse", "rail-remnants",
	"item-entity", "character", "character-corpse", "unit", "spider-unit", "segmented-unit", "segment",
	"asteroid", "asteroid-chunk", "plant", "entity-ghost", "tile-ghost", "deconstructible-tile-proxy",
	"car", "spider-vehicle", "spider-leg", "locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon",
	"infinity-cargo-wagon"]

var _changed := {}  # Vector2i -> true: chunks whose buildings came or changed (take_changed_chunks)
var _cliff_changed := {}  # Vector2i -> true: chunks whose cliffs changed (Q6, take_cliff_changed_chunks)
var _read_revs := {}  # Vector2i -> int: ChunkView.content_rev last read or reported
## The world whose entities_changed is watched, by instance id: main.gd makes a new one for every
## game, so each game's is watched afresh (an id isn't reused, a freed node's address may be).
var _watched := 0


func _ensure_watched(w) -> void:
	if w != null and w.get_instance_id() != _watched:
		_watched = w.get_instance_id()
		_changed = {}  # the last game's chunks
		_cliff_changed = {}
		_read_revs = {}
		w.entities_changed.connect(_on_entities_changed)
		if w.has_signal("cliff_changed"):
			w.cliff_changed.connect(mark_cliff_changed)
		if w.has_signal("world_reset"):
			w.world_reset.connect(_on_world_reset)


## The world was forgotten: every chunk read is gone (reported as changed, as one unloaded is), and a new one
## at its place counts revisions from the start again.
func _on_world_reset() -> void:
	for c: Vector2i in _read_revs:
		_changed[c] = true
	_read_revs.clear()


func _remember_rev(chunk: Vector2i, cv) -> void:
	if cv is Object:
		var rev = cv.get("content_rev")
		if rev is int:
			_read_revs[chunk] = rev


## The buildings in a loaded chunk, for levelling the ground under them: [[Vector2 centre, Vector2
## half size], ...] in tiles (turned east or west, a building's long side follows it). Empty when
## the chunk isn't loaded.
func buildings_in_chunk(chunk: Vector2i) -> Array:
	var out: Array = []
	var w = _host.game_node("world")
	if w == null or not w.chunks.has(chunk):
		return out
	var cv = w.chunks[chunk]
	_remember_rev(chunk, cv)
	for key in cv.entities:
		var r = cv.entities[key]
		var proto = w.protos.entity(r.proto_id)
		if proto == null or NOT_BUILDINGS.has(proto.type):
			continue
		var size: Vector2 = proto.size()
		var d := posmod(int(r.dir), 16)
		if d == 4 or d == 12:
			size = Vector2(size.y, size.x)
		out.append([Vector2(r.pos), size * 0.5])
	return out


## Chunks whose buildings came, went or changed since the last call (a chunk loaded late, a
## building placed or mined): an add-on reads them again. The first call in a game starts the watch.
func take_changed_chunks() -> Array:
	var w = _host.game_node("world")
	_ensure_watched(w)
	var out := _changed.keys()
	_changed = {}
	for c: Vector2i in out:
		if w != null and w.chunks.has(c):
			_remember_rev(c, w.chunks[c])
		else:
			_read_revs.erase(c)
	return out


## Q6 (`--cliff-terrain-fast`): marks `chunk` as having a cliff added, deleted, or updated so the
## Terrain Elevation add-on can re-terrace it immediately (also included in `take_changed_chunks`).
func mark_cliff_changed(chunk: Vector2i) -> void:
	_cliff_changed[chunk] = true
	_changed[chunk] = true
	_read_revs.erase(chunk)


## Chunks whose cliffs came, went or changed orientation since the last call (Q6).
func take_cliff_changed_chunks() -> Array[Vector2i]:
	var w = _host.game_node("world")
	_ensure_watched(w)
	var out: Array[Vector2i] = []
	for c: Vector2i in _cliff_changed:
		out.append(c)
	_cliff_changed = {}
	return out


func _on_entities_changed(chunk: Vector2i) -> void:
	var w = _host.game_node("world")
	var cv = w.chunks.get(chunk) if w != null else null
	if cv is Object:
		var rev = cv.get("content_rev")
		if rev is int and int(_read_revs.get(chunk, -1)) == rev:
			return
	_changed[chunk] = true
