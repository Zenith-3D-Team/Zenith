extends RefCounted
## A chunk's records that carry an `extra` key, or are of a few prototypes, found in C++ (ChunkBuildNative): for the layers that
## draw or follow only a few records (combinator_displays.gd, mine_arming.gd, beacon_lights.gd).

const NativeLibrary := preload("res://scripts/native_library.gd")

static var _nat: Object = null
static var _tried := false
## Passes made over a whole chunk's records (tests).
static var scans := 0
static var _ids := {}  # prototype types -> [the ProtoDB's instance id, its version, the ids of those types]


## Whether `world` surely has nothing of prototypes of `types` in chunk `c`, asked of C++'s flat list, no record read:
## a chunk full of belts then costs a layer nothing.
static func none_of(world: Object, c: Vector2i, types: Array) -> bool:
	var store: Variant = world.get("_store")
	var protos: Variant = world.get("protos")
	if store == null or protos == null or protos.entities.is_empty() or not store.has_method(&"chunk_things"):
		return false
	var known: Array = _ids.get(types, [])
	if known.is_empty() or known[0] != protos.get_instance_id() or known[1] != protos.version:
		var ids := PackedInt32Array()
		for id: int in protos.entities:
			if protos.entities[id].type in types:
				ids.append(id)
		known = [protos.get_instance_id(), protos.version, ids]
		_ids[types] = known
	var wanted: PackedInt32Array = known[2]
	return wanted.is_empty() or (store.call(&"chunk_things", c.x, c.y, wanted) as PackedInt32Array).is_empty()


## Whether the native library is new enough for these layers (an older one: combinators as before).
static func ready() -> bool:
	if not _tried:
		_tried = true
		if NativeLibrary.ensure() and ClassDB.class_exists(&"ChunkBuildNative"):
			var nat: Object = ClassDB.instantiate(&"ChunkBuildNative")
			if nat.has_method(&"records_with"):
				_nat = nat
	return _nat != null


## Records (world.gd Rec) of `entities` (key -> record) with `key` in their extra; none with an older library.
static func having(entities: Dictionary, key: String) -> Array:
	scans += 1
	return _nat.call(&"records_with", entities, key) if ready() else []


## Whether of() can be asked (an older library: the caller reads every record).
static func can_of() -> bool:
	return ready() and _nat.has_method(&"records_of")


## Those whose prototype's id is in `protos`.
static func of(entities: Dictionary, protos: PackedInt32Array) -> Array:
	scans += 1
	return _nat.call(&"records_of", entities, protos) if ready() and _nat.has_method(&"records_of") else []
