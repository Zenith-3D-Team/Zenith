extends RefCounted
## Distant Horizon LOD chunk data, RLE codecs, world-chunk baker, and material palette.
## Holds compact downsampled terrain + entity cells at resolutions 2, 4, 8, 16, or 32 tiles/cell
## and an immutable palette snapshot keyed by tile_id and proto_id.

const ProtoDB := preload("res://scripts/world/protos.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const TerrainTextures := preload("res://scripts/world/terrain_textures.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const Looks := preload("res://scripts/world/looks.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const NatureLooks := preload("res://scripts/world/nature_looks.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const MaterialRows := preload("res://scripts/world/material_rows.gd")

const CHUNK := 32
## The leaf pictures' mean brightness (far_bake_native.cpp LEAF_MEAN).
const LEAF_MEAN := 0.85
## A cone face's mean vertex colour factor (lod_mesher_native.cpp Mesher::trees: tip 1.08, base corners 0.76).
const CONE_MEAN := (1.08 + 0.76 + 0.76) / 3.0
## The far ground's pictures at the share of their brightness the near ground has (shaders/picture_gain.gdshaderinc).
const PICTURE_GAIN := 0.8

const CAT_NONE := 0
const CAT_BUILDING := 1
const CAT_TREE := 2
const CAT_CLIFF := 3
const CAT_LOW := 4
const CAT_ORE := 5
const CAT_POLE := 6

const RESOLUTIONS := [2, 4, 8, 16, 32]

const _RAIL_PIPE_TYPES := {
	"straight-rail": true, "half-diagonal-rail": true, "curved-rail-a": true, "curved-rail-b": true,
	"legacy-straight-rail": true, "legacy-curved-rail": true, "elevated-straight-rail": true,
	"elevated-half-diagonal-rail": true, "elevated-curved-rail-a": true, "elevated-curved-rail-b": true,
	"rail-ramp": true, "rail-support": true,
	"pipe": true, "pipe-to-ground": true, "infinity-pipe": true, "heat-pipe": true, "valve": true,
}

const _LOW_TYPES := {
	"transport-belt": true, "underground-belt": true, "splitter": true, "lane-splitter": true,
	"loader": true, "loader-1x1": true, "linked-belt": true, "inserter": true,
	"land-mine": true,
	"rail-signal": true, "rail-chain-signal": true,
	"arithmetic-combinator": true, "decider-combinator": true, "selector-combinator": true,
	"constant-combinator": true, "power-switch": true, "programmable-speaker": true,
	"display-panel": true,
}

const _SKIP_TYPES := {
	"entity-ghost": true, "tile-ghost": true, "corpse": true, "character-corpse": true,
	"rail-remnants": true, "character": true, "fish": true,
}

const _GLOW2_TYPES := {
	"reactor": true, "fusion-reactor": true, "rocket-silo": true,
}

const _GLOW1_TYPES := {
	"furnace": true, "lab": true, "heating-tower": true, "burner-generator": true,
}

const _ROCK_HINTS := ["rock", "stromatolite", "iceberg", "crater", "vulcanus-chimney"]


static func valid_res(res: int) -> bool:
	return LodChunk._valid_res(res)


class LodChunk extends RefCounted:
	var cx := 0
	var cy := 0
	var res := 8
	var rev := 0
	var tiles := PackedInt32Array()
	var protos := PackedInt32Array()
	var flags := PackedByteArray()

	static func _valid_res(r: int) -> bool:
		return r == 2 or r == 4 or r == 8 or r == 16 or r == 32

	static func _is_num(v: Variant) -> bool:
		if v is int:
			return true
		if v is float:
			return is_finite(float(v))
		return false

	static func _cat_hint_for(cat: int) -> int:
		if cat == CAT_BUILDING:
			return 1
		if cat == CAT_TREE:
			return 2
		if cat == CAT_LOW or cat == CAT_ORE or cat == CAT_POLE:
			return 3
		return 0

	static func _classify_entity(proto_name: String, proto_type: String) -> Vector3i:
		## Returns Vector3i(cat, prio, glow).
		if proto_type == "" and proto_name == "":
			return Vector3i(CAT_NONE, 0, 0)
		if _SKIP_TYPES.has(proto_type) or (proto_type != "resource" and ProtoDB.NEVER_PLACED.has(proto_type)) or ModelLibrary.hidden(proto_name):
			return Vector3i(CAT_NONE, 0, 0)
		var cat := CAT_BUILDING
		var prio := 5
		if proto_type == "resource":
			cat = CAT_ORE
			prio = 1
		elif proto_type == "tree" or proto_type == "plant":
			cat = CAT_TREE
			prio = 3
		elif proto_type == "cliff":
			cat = CAT_CLIFF
			prio = 4
		elif proto_type == "simple-entity":
			var lower := proto_name.to_lower()
			var is_rock := false
			for hint: String in _ROCK_HINTS:
				if hint in lower:
					is_rock = true
					break
			if is_rock:
				cat = CAT_CLIFF
				prio = 4
		elif _RAIL_PIPE_TYPES.has(proto_type):
			cat = CAT_LOW
			prio = 2
		elif proto_type == "electric-pole":
			cat = CAT_POLE
			prio = 1
		elif _LOW_TYPES.has(proto_type):
			cat = CAT_LOW
			prio = 1

		var glow := 0
		var lname := proto_name.to_lower()
		if proto_type == "lamp" or (proto_type == "" and "lamp" in lname):
			glow = 3
		elif _GLOW2_TYPES.has(proto_type) or "nuclear-reactor" in lname or "fusion-reactor" in lname \
				or "rocket-silo" in lname:
			glow = 2
		elif _GLOW1_TYPES.has(proto_type) or "furnace" in lname:
			glow = 1
		return Vector3i(cat, prio, glow)

	static var _native: RefCounted = null
	static var _mesher_nat: RefCounted = null
	static var _dh_nat: RefCounted = null
	static var _bake_proto_mutex := Mutex.new()
	static var _bake_proto_key: Array = []
	static var _bake_proto_tables: Array = []

	## The C++ decoder (WireDecodeNative), or null if the extension is not loaded. Stateless: shared under mutex.
	static func native_decoder() -> RefCounted:
		if OS.get_thread_caller_id() == OS.get_main_thread_id():
			NativeLibrary.ensure()
		_bake_proto_mutex.lock()
		if _native == null and ClassDB.class_exists(&"WireDecodeNative"):
			_native = ClassDB.instantiate(&"WireDecodeNative")
		var nat: RefCounted = _native
		_bake_proto_mutex.unlock()
		return nat

	static func _mesher_native() -> RefCounted:
		if OS.get_thread_caller_id() == OS.get_main_thread_id():
			NativeLibrary.ensure()
		_bake_proto_mutex.lock()
		if _mesher_nat == null and ClassDB.class_exists(&"LodMesherNative"):
			_mesher_nat = ClassDB.instantiate(&"LodMesherNative")
		var nat: RefCounted = _mesher_nat
		_bake_proto_mutex.unlock()
		return nat

	static func _dh_native() -> RefCounted:
		if OS.get_thread_caller_id() == OS.get_main_thread_id():
			NativeLibrary.ensure()
		_bake_proto_mutex.lock()
		if _dh_nat == null and ClassDB.class_exists(&"DistantHorizonNative"):
			_dh_nat = ClassDB.instantiate(&"DistantHorizonNative")
		var nat: RefCounted = _dh_nat
		_bake_proto_mutex.unlock()
		return nat

	## `_lod` (MessageDecode.prepare) when it is three lists of `total` cells, else [].
	static func _predecoded(msg: Dictionary, total: int) -> Array:
		var pre_v: Variant = msg.get("_lod")
		if not (pre_v is Array):
			return []
		var pre: Array = pre_v
		if pre.size() != 3 or not (pre[0] is PackedInt32Array and pre[1] is PackedInt32Array and pre[2] is PackedByteArray):
			return []
		var t: PackedInt32Array = pre[0]
		var p: PackedInt32Array = pre[1]
		var f: PackedByteArray = pre[2]
		if t.size() != total or p.size() != total or f.size() != total:
			return []
		return pre

	## Decodes a JSON/binary `lod` chunk message (`{"cx","cy","res","rv","tl","el"}`) via WireDecodeNative.lod_cells.
	static func from_msg(msg: Dictionary) -> LodChunk:
		var none_v: Variant = msg.get("none", false)
		if none_v:
			return null
		var res_v: Variant = msg.get("res", 0)
		if not _is_num(res_v):
			return null
		var r := int(res_v)
		if not _valid_res(r):
			return null
		var cx_v: Variant = msg.get("cx", 0)
		var cy_v: Variant = msg.get("cy", 0)
		var rv_v: Variant = msg.get("rv", 0)
		if not (_is_num(cx_v) and _is_num(cy_v) and _is_num(rv_v)):
			return null
		var n := CHUNK / r
		var total := n * n
		var cells := _predecoded(msg, total)
		if cells.is_empty():
			var nat := native_decoder()
			if nat == null:
				return null
			cells = nat.lod_cells(msg.get("tl"), msg.get("el"), total)
			if cells.is_empty():
				return null
		var c := LodChunk.new()
		c.cx = int(cx_v)
		c.cy = int(cy_v)
		c.res = r
		c.rev = int(rv_v)
		c.tiles = cells[0]
		c.protos = cells[1]
		c.flags = cells[2]
		return c

	static func _pack_proto_entries(ent_dict: Dictionary, max_pid: int) -> Array:
		var n := max_pid + 1
		var pcat := PackedByteArray()
		var pprio := PackedByteArray()
		var pglow := PackedByteArray()
		var phint := PackedByteArray()
		var pbox := PackedFloat32Array()
		pcat.resize(n)
		pprio.resize(n)
		pglow.resize(n)
		phint.resize(n)
		pbox.resize(n * 4)
		for pid_v: Variant in ent_dict.keys():
			var pid := int(pid_v)
			if pid <= 0 or pid >= n:
				continue
			var proto: Variant = ent_dict[pid_v]
			if proto == null:
				continue
			var pname := str(proto.name)
			var ptype := str(proto.type)
			var cls := _classify_entity(pname, ptype)
			if cls.x == CAT_NONE:
				continue
			pcat[pid] = cls.x
			pprio[pid] = cls.y
			pglow[pid] = cls.z
			phint[pid] = _cat_hint_for(cls.x)
			var a: Vector2 = proto.box_min
			var b: Vector2 = proto.box_max
			if b.x <= a.x or b.y <= a.y:
				var ts := Vector2(maxf(float(proto.tile_size.x), 1.0), maxf(float(proto.tile_size.y), 1.0))
				a = -ts * 0.5
				b = ts * 0.5
			pbox[pid * 4 + 0] = a.x
			pbox[pid * 4 + 1] = a.y
			pbox[pid * 4 + 2] = b.x
			pbox[pid * 4 + 3] = b.y
		return [pcat, pprio, pglow, phint, pbox]

	static func _bake_proto_tables_for(protos_db: Object, entities: Variant) -> Array:
		if protos_db == null:
			return [PackedByteArray(), PackedByteArray(), PackedByteArray(), PackedByteArray(), PackedFloat32Array()]
		var ents_v: Variant = protos_db.get("entities")
		if ents_v is Dictionary:
			var ver_v: Variant = protos_db.get("version")
			var key := [protos_db.get_instance_id(), int(ver_v) if _is_num(ver_v) else -1]
			_bake_proto_mutex.lock()
			if _bake_proto_key == key and not _bake_proto_tables.is_empty():
				var cached: Array = _bake_proto_tables
				_bake_proto_mutex.unlock()
				return cached
			_bake_proto_mutex.unlock()
			var ent_dict: Dictionary = ents_v
			var max_pid := 0
			for pid_v: Variant in ent_dict.keys():
				var pid := int(pid_v)
				if pid > max_pid:
					max_pid = pid
			var tables := _pack_proto_entries(ent_dict, max_pid)
			_bake_proto_mutex.lock()
			_bake_proto_key = key
			_bake_proto_tables = tables
			_bake_proto_mutex.unlock()
			return tables
		var mock_dict := {}
		var max_pid_m := 0
		if protos_db.has_method("entity") and entities is Dictionary:
			for rec_v: Variant in (entities as Dictionary).values():
				if rec_v == null:
					continue
				var pid_v: Variant = (rec_v as Object).get("proto_id")
				if not _is_num(pid_v):
					continue
				var pid := int(pid_v)
				if pid > 0 and not mock_dict.has(pid):
					var p: Variant = protos_db.call("entity", pid)
					if p != null:
						mock_dict[pid] = p
						if pid > max_pid_m:
							max_pid_m = pid
		return _pack_proto_entries(mock_dict, max_pid_m)

	## Downsamples a loaded 32x32 world chunk into a LodChunk at `target_res`.
	static func bake_from_world_chunk(cx: int, cy: int, rev: int, tile_ids: PackedInt32Array,
			entities: Dictionary, protos_db: Object, target_res := 2) -> LodChunk:
		if not _valid_res(target_res) or tile_ids.size() != CHUNK * CHUNK:
			return null
		var nat := _dh_native()
		if nat == null:
			return null
		var tbl := _bake_proto_tables_for(protos_db, entities)
		var arr: Array = nat.call("bake_chunk_dict", cx, cy, target_res, tile_ids, entities,
			tbl[0], tbl[1], tbl[2], tbl[3], tbl[4])
		if arr.size() != 3:
			return null
		var chunk := LodChunk.new()
		chunk.cx = cx
		chunk.cy = cy
		chunk.res = target_res
		chunk.rev = rev
		chunk.tiles = arr[0]
		chunk.protos = arr[1]
		chunk.flags = arr[2]
		return chunk

	## Downsamples a loaded 32x32 world chunk from pre-packed entity arrays (`DistantHorizon._dispatch_bake_job`).
	static func bake_from_world_chunk_packed(cx: int, cy: int, rev: int, tile_ids: PackedInt32Array,
			ent_pids: PackedInt32Array, ent_pos: PackedVector2Array, ent_dirs: PackedInt32Array,
			protos_db: Object, target_res := 2) -> LodChunk:
		if not _valid_res(target_res) or tile_ids.size() != CHUNK * CHUNK:
			return null
		var nat := _dh_native()
		if nat == null:
			return null
		var tbl := _bake_proto_tables_for(protos_db, null)
		var arr: Array = nat.call("bake_chunk_packed", cx, cy, target_res, tile_ids,
			ent_pids, ent_pos, ent_dirs, tbl[0], tbl[1], tbl[2], tbl[3], tbl[4])
		if arr.size() != 3:
			return null
		var chunk := LodChunk.new()
		chunk.cx = cx
		chunk.cy = cy
		chunk.res = target_res
		chunk.rev = rev
		chunk.tiles = arr[0]
		chunk.protos = arr[1]
		chunk.flags = arr[2]
		return chunk

	## This chunk's tiles again with its narrow strips of land and its rivers kept (DistantHorizonNative.bake_tiles).
	func keep_shores(around: Array, protos_db: Object) -> void:
		var nat := _dh_native()
		if nat == null or protos_db == null or not nat.has_method(&"bake_tiles"):
			return
		var kinds_v: Variant = protos_db.get("tile_is_water")
		if not kinds_v is PackedByteArray:
			return
		var kept: PackedInt32Array = nat.call(&"bake_tiles", res, around, kinds_v)
		if kept.size() == tiles.size():
			tiles = kept

	static func _tile_beats(a: int, b: int) -> bool:
		if b <= 0 and a > 0:
			return true
		if a <= 0 and b > 0:
			return false
		return a < b

	static func _entity_rect(proto: ProtoDB.EntityProto, pos: Vector2, dir: int) -> Rect2:
		var a := proto.box_min
		var b := proto.box_max
		if b.x <= a.x or b.y <= a.y:
			var ts := Vector2(maxf(float(proto.tile_size.x), 1.0), maxf(float(proto.tile_size.y), 1.0))
			a = -ts * 0.5
			b = ts * 0.5
		var qa := a
		var qb := b
		match posmod(int(round(float(dir) / 4.0)), 4):
			1:
				qa = Vector2(-b.y, a.x)
				qb = Vector2(-a.y, b.x)
			2:
				qa = -b
				qb = -a
			3:
				qa = Vector2(a.y, -b.x)
				qb = Vector2(b.y, -a.x)
		return Rect2(pos + qa, qb - qa)

	## Downsamples this chunk to a coarser `target_res` via LodMesherNative.downsample (returns `self` if equal, `null` if invalid/finer).
	func downsample_to(target_res: int, palette: LodPalette = null) -> LodChunk:
		if not _valid_res(target_res) or not _valid_res(res):
			return null
		if target_res == res:
			return self
		if target_res < res:
			return null
		var src_n := CHUNK / res
		var expected := src_n * src_n
		if tiles.size() != expected or protos.size() != expected or flags.size() != expected:
			return null
		var nat := _mesher_native()
		if nat == null:
			return null
		var ep: PackedByteArray = palette.ent_prio if palette != null else PackedByteArray()
		var ec: PackedByteArray = palette.ent_cat if palette != null else PackedByteArray()
		var arr: Array = nat.call("downsample", tiles, protos, flags, res, target_res, ep, ec)
		if arr.size() != 3:
			return null
		var out := LodChunk.new()
		out.cx = cx
		out.cy = cy
		out.res = target_res
		out.rev = rev
		out.tiles = arr[0]
		out.protos = arr[1]
		out.flags = arr[2]
		return out

	func encode_tile_rle() -> PackedInt32Array:
		var out := PackedInt32Array()
		if tiles.is_empty():
			return out
		var cur := tiles[0]
		var cnt := 1
		for i in range(1, tiles.size()):
			if tiles[i] == cur:
				cnt += 1
			else:
				out.append(cur)
				out.append(cnt)
				cur = tiles[i]
				cnt = 1
		out.append(cur)
		out.append(cnt)
		return out

	func encode_ent_rle() -> PackedInt32Array:
		var out := PackedInt32Array()
		if protos.is_empty():
			return out
		var n := protos.size()
		var cur_p := protos[0]
		var cur_f := flags[0] if flags.size() > 0 else 0
		var cnt := 1
		for i in range(1, n):
			var f := flags[i] if i < flags.size() else 0
			if protos[i] == cur_p and f == cur_f:
				cnt += 1
			else:
				out.append(cur_p)
				out.append(cur_f)
				out.append(cnt)
				cur_p = protos[i]
				cur_f = f
				cnt = 1
		out.append(cur_p)
		out.append(cur_f)
		out.append(cnt)
		return out


class LodPalette extends RefCounted:
	var proto_hash := 0
	var tile_colors := PackedColorArray()
	var tile_kind := PackedByteArray()
	var tile_rough := PackedFloat32Array()
	var ent_top_colors := PackedColorArray()
	var ent_side_colors := PackedColorArray()
	var ent_heights := PackedFloat32Array()
	var ent_metal := PackedFloat32Array()
	var ent_rough := PackedFloat32Array()
	var ent_cat := PackedByteArray()
	var ent_glow := PackedByteArray()
	var ent_prio := PackedByteArray()
	## 1 for Factorio's cliffs (type "cliff"), whose blocks are seated in their terrace (lod_mesher.gd KIND_CLIFF).
	var ent_seat := PackedByteArray()
	## Three an id: width and depth in tiles, and about the area one adds to its cells' density, for the
	## buildings drawn one by one (lod_mesher.gd apart).
	var ent_foot := PackedFloat32Array()
	## Tree models not made yet, so their cones have no leaf colour: distant_horizon.gd asks for them.
	var trees_waiting := PackedStringArray()

	static func build(protos_db: Object, model_bakes := {}) -> LodPalette:
		return from_snapshot(snapshot(protos_db, model_bakes))

	## What build() reads from the main thread's shared state (the prototypes, the model bakes, the
	## model library's cache, the terrain textures' pictures, the packs), gathered on the main thread so
	## from_snapshot() can run on a worker (distant_horizon.gd's palette refresh). Cheap: lookups only;
	## the pictures' and meshes' sampling and the hash are left to from_snapshot().
	static func snapshot(protos_db: Object, model_bakes := {}, cached := false, pre_sample_meshes := false) -> Dictionary:
		if cached:
			return _snapshot_cached(protos_db, model_bakes, pre_sample_meshes)
		var tile_names: PackedStringArray = protos_db.tile_names if protos_db != null else PackedStringArray()
		var tile_is_water: PackedByteArray = protos_db.tile_is_water if protos_db != null else PackedByteArray()
		var tile_colors_src: PackedColorArray = protos_db.tile_colors if protos_db != null else PackedColorArray()
		var ent_dict: Dictionary = protos_db.entities if protos_db != null else {}
		var tile_count := maxi(1, maxi(tile_names.size(), tile_colors_src.size()))
		var tiles: Array = []  # per tile id from 1: [kind, roughness, the texture's picture or null, the fallback colour]
		tiles.resize(tile_count)
		var looks := _tile_looks(tile_names, tile_is_water, tile_count)
		for tid in range(1, tile_count):
			var tname := str(tile_names[tid]) if tid < tile_names.size() else ""
			var kind := int(looks[tid].x)
			var rough: float = TerrainTextures.sky_shown(tname) if kind == 1 else float(looks[tid].y)
			var img: Image = null
			var mc := Color.MAGENTA
			if kind != 3:
				img = _terrain_image(tname)
				if img == null:
					mc = protos_db.tile_color(tid) if protos_db != null else Color.MAGENTA
			tiles[tid] = [kind, rough, img, mc]
		var max_eid := 0
		var sorted_eids: Array[int] = []
		for key_v: Variant in ent_dict.keys():
			var eid := int(key_v)
			if eid > 0:
				sorted_eids.append(eid)
				if eid > max_eid:
					max_eid = eid
		sorted_eids.sort()
		var ents: Array = []  # [eid, proto or null, classify, bake, loaded mesh, tree look, tree leaves]
		var waiting: Array = []
		for eid in sorted_eids:
			var p: ProtoDB.EntityProto = ent_dict[eid]
			if p == null:
				ents.append([eid, null, Vector3i.ZERO, null, null, {}, []])
				continue
			var cls := LodChunk._classify_entity(p.name, p.type)
			ents.append([eid, p, cls, _find_bake(p, model_bakes), _loaded_mesh_of(p),
				NatureLooks.tree(p.name) if cls.x == CAT_TREE else {}, _tree_leaves(p.name, cls.x, waiting)])
		return {"tile_names": tile_names, "tile_count": tile_count, "tile_colors_src_n": tile_colors_src.size(),
			"tiles": tiles, "max_eid": max_eid, "ents": ents, "hash_head": _hash_head(), "trees_waiting": waiting}

	## Which tile and entity ids look different in `b` than in `a`: [tile ids, entity ids, all], `all`
	## when the prototypes or their classes changed (every section is drawn again then).
	static func diff(a: LodPalette, b: LodPalette) -> Array:
		if a == null or b == null or a.proto_hash != b.proto_hash or a.tile_colors.size() != b.tile_colors.size() \
				or a.ent_cat != b.ent_cat or a.ent_prio != b.ent_prio or a.ent_top_colors.size() != b.ent_top_colors.size():
			return [PackedInt32Array(), PackedInt32Array(), true]
		var tiles := PackedInt32Array()
		for tid in a.tile_colors.size():
			if a.tile_colors[tid] != b.tile_colors[tid] or a.tile_kind[tid] != b.tile_kind[tid] or a.tile_rough[tid] != b.tile_rough[tid]:
				tiles.append(tid)
		var ents := PackedInt32Array()
		for eid in a.ent_top_colors.size():
			if a.ent_top_colors[eid] != b.ent_top_colors[eid] or a.ent_side_colors[eid] != b.ent_side_colors[eid] \
					or a.ent_heights[eid] != b.ent_heights[eid] or a.ent_metal[eid] != b.ent_metal[eid] \
					or a.ent_rough[eid] != b.ent_rough[eid] or a.ent_glow[eid] != b.ent_glow[eid] or a.ent_seat[eid] != b.ent_seat[eid]:
				ents.append(eid)
		return [tiles, ents, false]

	## Each tile's kind (0 ground, 1 water, 2 empty space, 3 lava) and roughness: Vector2(kind, roughness).
	static func _tile_looks(tile_names: PackedStringArray, tile_is_water: PackedByteArray, tile_count: int) -> Array:
		var out: Array = []
		out.resize(tile_count)
		for tid in range(1, tile_count):
			var tname := str(tile_names[tid]) if tid < tile_names.size() else ""
			var lower := tname.to_lower()
			var kind := 0
			if "lava" in lower:
				kind = 3
			elif "empty-space" in lower or (tid < tile_is_water.size() and tile_is_water[tid] == 2):
				kind = 2
			elif (tid < tile_is_water.size() and tile_is_water[tid] == 1) or TerrainTextures.is_water_tile(tname):
				kind = 1
			out[tid] = Vector2(kind, TerrainTextures.surface_of(tname).x if tname != "" else TerrainTextures.NATURAL_SURFACE.x)
		return out

	## snapshot()'s parts that stay the same between refreshes, kept (distant_horizon.gd's refresh):
	## each tile's kind and roughness (until the terrain textures' generation changes), each entity's
	## class, model name and tree look (until the prototypes, packs or look change). A refresh then
	## only looks up the bakes, loaded models and texture pictures: about 1 ms instead of 6-8.
	static var _snap_tiles_key := ""
	static var _snap_tiles: Array = []
	static var _snap_ents_key := ""
	static var _snap_ents: Array = []
	static var _mesh_sample_cache := {}

	static func _cached_mesh_sample(mesh: Mesh) -> Array:
		if mesh == null:
			return []
		var mid := mesh.get_instance_id()
		if _mesh_sample_cache.has(mid):
			return _mesh_sample_cache[mid]
		if _mesh_sample_cache.size() >= 4096:
			_mesh_sample_cache.clear()
		var sampled := _sample_mesh(mesh)
		_mesh_sample_cache[mid] = sampled
		return sampled

	static func _snapshot_cached(protos_db: Object, model_bakes: Dictionary, pre_sample_meshes := false) -> Dictionary:
		var tile_names: PackedStringArray = protos_db.tile_names if protos_db != null else PackedStringArray()
		var tile_colors_src: PackedColorArray = protos_db.tile_colors if protos_db != null else PackedColorArray()
		var ent_dict: Dictionary = protos_db.entities if protos_db != null else {}
		var tile_count := maxi(1, maxi(tile_names.size(), tile_colors_src.size()))
		var head := _hash_head()
		var db_id := protos_db.get_instance_id() if protos_db != null else 0
		var tkey := "%d|%d|%d|%d" % [db_id, tile_count, tile_names.size(), TerrainTextures.generation]
		if tkey != _snap_tiles_key:
			_snap_tiles = _tile_looks(tile_names, protos_db.tile_is_water if protos_db != null else PackedByteArray(), tile_count)
			_snap_tiles_key = tkey
		var tiles: Array = []
		tiles.resize(tile_count)
		for tid in range(1, tile_count):
			var look: Vector2 = _snap_tiles[tid]
			var kind := int(look.x)
			var img: Image = null
			var mc := Color.MAGENTA
			if kind != 3:
				img = _terrain_image(str(tile_names[tid]) if tid < tile_names.size() else "")
				if img == null:
					mc = protos_db.tile_color(tid) if protos_db != null else Color.MAGENTA
			var rough := look.y
			if kind == 1:  # how much sky the water shows: lod_mesher_native.cpp hands it to the shader
				rough = TerrainTextures.sky_shown(str(tile_names[tid]) if tid < tile_names.size() else "")
			tiles[tid] = [kind, rough, img, mc]
		var ekey := "%d|%d|%s" % [db_id, ent_dict.size(), head]
		if ekey != _snap_ents_key:
			var sorted_eids: Array[int] = []
			for key_v: Variant in ent_dict.keys():
				if int(key_v) > 0:
					sorted_eids.append(int(key_v))
			sorted_eids.sort()
			_snap_ents = []
			for eid in sorted_eids:
				var p: ProtoDB.EntityProto = ent_dict[eid]
				if p == null:
					_snap_ents.append([eid, null, Vector3i.ZERO, "", {}])
					continue
				var cls := LodChunk._classify_entity(p.name, p.type)
				_snap_ents.append([eid, p, cls, ModelLibrary.model_name(p.name, p.type, {}, 0),
					NatureLooks.tree(p.name) if cls.x == CAT_TREE else {}])
			_snap_ents_key = ekey
		var ents: Array = []
		var waiting: Array = []
		var max_eid := 0
		for e: Array in _snap_ents:
			var eid := int(e[0])
			max_eid = maxi(max_eid, eid)
			var p: ProtoDB.EntityProto = e[1]
			if p == null:
				ents.append([eid, null, Vector3i.ZERO, null, null, {}, []])
				continue
			var mname: String = e[3]
			var mesh_v: Variant = ModelLibrary._cache.get(p.name)
			if mesh_v == null and mname != p.name:
				mesh_v = ModelLibrary._cache.get(mname)
			var bake: Variant = null
			if not model_bakes.is_empty():
				bake = model_bakes.get(p.name)
				if bake == null and mesh_v != null:
					bake = model_bakes.get(mesh_v)
			var loaded: Mesh = mesh_v if (mesh_v is Mesh and p.type != "tree" and p.type != "plant") else null
			var mesh_slot: Variant = loaded
			if pre_sample_meshes:
				if loaded == null or bake != null or not _curated_entity_look(p, (e[2] as Vector3i).x).is_empty():
					mesh_slot = null
				else:
					mesh_slot = _cached_mesh_sample(loaded)
			ents.append([eid, p, e[2], bake, mesh_slot, e[4], _tree_leaves(p.name, (e[2] as Vector3i).x, waiting)])
		return {"tile_names": tile_names, "tile_count": tile_count, "tile_colors_src_n": tile_colors_src.size(),
			"tiles": tiles, "max_eid": max_eid, "ents": ents, "hash_head": head, "trees_waiting": waiting}

	## The model a tree species' cone takes its colour from: its first variant when it has variants.
	static func _tree_model(name: String) -> String:
		var variants: Array = ModelLibrary.variants_of(name) if ModelLibrary.model_variants and ModelPacks.is_ready() else []
		return name if variants.is_empty() else str(variants[0])

	## A tree species' leaf cards for its cone's colour: [[each leaf surface's vertex colours], their
	## mean tint]. [] for no leaves (a dead tree), for --tree-far-light=old, and for a model not made
	## yet, whose name goes to `waiting`.
	static func _tree_leaves(name: String, cat: int, waiting: Array) -> Array:
		if cat != CAT_TREE or Looks.tree_far_light_old:
			return []
		var model := _tree_model(name)
		if not ModelLibrary._cache.has(model):
			waiting.append(model)
			return []
		var mesh := ModelLibrary._cache[model] as Mesh
		if mesh == null or not mesh.has_meta(ModelLods.ARRAYS_META):
			return []
		var kept: Array = mesh.get_meta(ModelLods.ARRAYS_META)
		var colours: Array = []
		var tints := PackedVector3Array()
		for i in mini(mesh.get_surface_count(), kept.size()):
			var material := mesh.surface_get_material(i)
			var sm := material as ShaderMaterial
			if sm == null or sm.shader != ModelLods.LeafShader or not kept[i][Mesh.ARRAY_COLOR] is PackedColorArray:
				continue
			colours.append(kept[i][Mesh.ARRAY_COLOR])
			if tints.is_empty():
				var rows := MaterialRows.rows(material)
				tints = ModelLods.leaf_tints_of(rows if not rows.is_empty() else [material])
		if colours.is_empty():
			return []
		var tint := Vector3.ZERO if not tints.is_empty() else Vector3.ONE
		for t in tints:
			tint += t / float(tints.size())
		return [colours, tint]

	## The colour a tree's close leaf cards have on average (vertex colour, 0.65 of its occlusion, the
	## leaf pictures' mean, the tree's tint), linear; alpha 0 for none.
	static func _leaf_colour(leaves: Array) -> Color:
		var sum := Vector3.ZERO
		var n := 0
		for colours: PackedColorArray in (leaves[0] if not leaves.is_empty() else []):
			for c: Color in colours:
				sum += Vector3(c.r, c.g, c.b) * lerpf(1.0, c.a, 0.65)
			n += colours.size()
		if n == 0:
			return Color(0, 0, 0, 0)
		sum *= (leaves[1] as Vector3) * (LEAF_MEAN / float(n))
		return Color(sum.x, sum.y, sum.z, 1.0)

	## build()'s work from snapshot(): touches nothing shared, so it may run on a worker thread.
	static func from_snapshot(snap: Dictionary) -> LodPalette:
		var pal := LodPalette.new()
		var tile_names: PackedStringArray = snap["tile_names"]
		var tile_count := int(snap["tile_count"])
		var tile_src_n := int(snap["tile_colors_src_n"])
		var tiles: Array = snap["tiles"]
		pal.tile_colors.resize(tile_count)
		pal.tile_kind.resize(tile_count)
		pal.tile_rough.resize(tile_count)
		pal.tile_colors[0] = Color(0.25, 0.25, 0.22, 1.0)
		pal.tile_kind[0] = 0
		pal.tile_rough[0] = TerrainTextures.NATURAL_SURFACE.x

		for tid in range(1, tile_count):
			var rec: Array = tiles[tid]
			var kind := int(rec[0])
			pal.tile_kind[tid] = kind
			pal.tile_rough[tid] = float(rec[1])

			if kind == 3:
				pal.tile_colors[tid] = Color(1.2, 0.30, 0.03, 1.0)
			else:
				var tex_col := _image_average_linear(rec[2])
				if tex_col.a >= 0.0:
					var gain := TerrainTextures.water_gain() if kind == 1 else PICTURE_GAIN
					pal.tile_colors[tid] = Color(tex_col.r * gain, tex_col.g * gain, tex_col.b * gain, 1.0)
				else:
					var mc: Color = rec[3]
					if mc == Color.MAGENTA and tid >= tile_src_n:
						pal.tile_colors[tid] = Color(0.25, 0.25, 0.22, 1.0)
					else:
						var lin := mc.srgb_to_linear()
						var scale := 0.78
						pal.tile_colors[tid] = Color(lin.r * scale, lin.g * scale, lin.b * scale, 1.0)

		var ent_count := int(snap["max_eid"]) + 1
		pal.ent_top_colors.resize(ent_count)
		pal.ent_side_colors.resize(ent_count)
		pal.ent_heights.resize(ent_count)
		pal.ent_metal.resize(ent_count)
		pal.ent_rough.resize(ent_count)
		pal.ent_cat.resize(ent_count)
		pal.ent_glow.resize(ent_count)
		pal.ent_prio.resize(ent_count)
		pal.ent_seat.resize(ent_count)
		pal.ent_foot.resize(ent_count * 3)
		pal.ent_top_colors[0] = Color.BLACK
		pal.ent_side_colors[0] = Color.BLACK
		pal.ent_heights[0] = 0.0
		pal.ent_metal[0] = 0.0
		pal.ent_rough[0] = 0.8
		pal.ent_cat[0] = CAT_NONE
		pal.ent_glow[0] = 0
		pal.ent_prio[0] = 0

		var ent_pairs := PackedStringArray()
		for e: Array in snap["ents"]:
			var eid := int(e[0])
			var p: ProtoDB.EntityProto = e[1]
			if p == null:
				continue
			ent_pairs.append("%d=%s:%s" % [eid, p.name, p.type])
			var cls: Vector3i = e[2]
			var cat := cls.x
			var prio := cls.y
			var glow := cls.z
			pal.ent_cat[eid] = cat
			pal.ent_prio[eid] = prio
			pal.ent_glow[eid] = glow
			pal.ent_seat[eid] = 1 if p.type == "cliff" else 0
			var box: Vector2 = p.box_max - p.box_min
			var foot := Vector2(maxf(float(p.tile_size.x), roundf(box.x)), maxf(float(p.tile_size.y), roundf(box.y)))
			pal.ent_foot[eid * 3] = foot.x
			pal.ent_foot[eid * 3 + 1] = foot.y
			# The bridge counts with the collision box, which the client isn't told: about half a tile less a side.
			pal.ent_foot[eid * 3 + 2] = maxf(foot.x - 0.5, 0.5) * maxf(foot.y - 0.5, 0.5)

			var base_h := Visuals.height_for(p)
			if cat == CAT_POLE:
				var pole_cur := _curated_entity_look(p, cat)
				if not pole_cur.is_empty():
					_apply_curated(pal, eid, cat, base_h, pole_cur)
					continue

			# (The shelf behind Nauvis' thin cliffs lies in the ground, or as a code far below it: no colour of theirs.)
			var baked := _sample_bake(e[3], GroundHeight.CLIFF_SHELF_FROM if p.type == "cliff" else -INF)
			if not baked.is_empty():
				pal.ent_top_colors[eid] = baked[0]
				pal.ent_side_colors[eid] = baked[1]
				pal.ent_heights[eid] = float(baked[2])
				pal.ent_metal[eid] = float(baked[3])
				pal.ent_rough[eid] = float(baked[4]) if cat != CAT_TREE else 0.95
				continue

			var curated := _curated_entity_look(p, cat)
			if not curated.is_empty():
				_apply_curated(pal, eid, cat, base_h, curated)
				continue

			var loaded: Array = (e[4] as Array) if (e[4] is Array) else _sample_mesh(e[4])
			if not loaded.is_empty():
				pal.ent_top_colors[eid] = loaded[0]
				pal.ent_side_colors[eid] = loaded[1]
				pal.ent_heights[eid] = minf(base_h, float(loaded[2]))
				pal.ent_metal[eid] = float(loaded[3])
				pal.ent_rough[eid] = float(loaded[4]) if cat != CAT_TREE else 0.95
				continue

			pal.ent_heights[eid] = base_h
			var base := _sanitize_fallback_srgb(p.color).srgb_to_linear()
			if cat == CAT_TREE:
				var tcol := _tree_entry_linear_color(e[5], base)
				pal.ent_top_colors[eid] = tcol
				pal.ent_side_colors[eid] = Color(tcol.r * 0.65, tcol.g * 0.65, tcol.b * 0.65, 1.0)
				pal.ent_metal[eid] = 0.0
				pal.ent_rough[eid] = 0.95
			elif cat == CAT_CLIFF:
				var cliff_top := Color(base.r * 0.85, base.g * 0.85, base.b * 0.85, 1.0)
				pal.ent_top_colors[eid] = cliff_top
				pal.ent_side_colors[eid] = Color(cliff_top.r * 0.72, cliff_top.g * 0.72, cliff_top.b * 0.72, 1.0)
				pal.ent_metal[eid] = 0.0
				pal.ent_rough[eid] = 0.92
			elif cat == CAT_ORE:
				pal.ent_top_colors[eid] = base
				pal.ent_side_colors[eid] = Color(base.r * 0.82, base.g * 0.82, base.b * 0.82, 1.0)
				pal.ent_metal[eid] = 0.25 if ("iron" in p.name or "copper" in p.name or "uranium" in p.name) else 0.05
				pal.ent_rough[eid] = 0.8
			elif cat == CAT_LOW:
				pal.ent_top_colors[eid] = base
				pal.ent_side_colors[eid] = Color(base.r * 0.8, base.g * 0.8, base.b * 0.8, 1.0)
				pal.ent_metal[eid] = 0.45
				pal.ent_rough[eid] = 0.55
			else:
				pal.ent_top_colors[eid] = base
				pal.ent_side_colors[eid] = Color(base.r * 0.78, base.g * 0.78, base.b * 0.78, 1.0)
				pal.ent_metal[eid] = 0.35
				pal.ent_rough[eid] = 0.65

		# A tree with leaves: its cone is their colour, whichever of the above gave the rest (the far
		# bake mixes its bark in, the leaf picture's mean is a muddy brown).
		for e: Array in snap["ents"]:
			var leaf := _leaf_colour(e[6])
			if leaf.a <= 0.0:
				continue
			var eid := int(e[0])
			pal.ent_top_colors[eid] = Color(leaf.r / CONE_MEAN, leaf.g / CONE_MEAN, leaf.b / CONE_MEAN, 1.0)
			pal.ent_side_colors[eid] = Color(leaf.r * 0.65, leaf.g * 0.65, leaf.b * 0.65, 1.0)
		pal.trees_waiting = PackedStringArray(snap["trees_waiting"])

		pal.proto_hash = _hash_finish(str(snap["hash_head"]), tile_names, ent_pairs, (snap["ents"] as Array).size())
		return pal

	static func _compute_proto_hash(tile_names: PackedStringArray, ent_dict: Dictionary, sorted_eids: Array[int]) -> int:
		var ent_pairs := PackedStringArray()
		for eid in sorted_eids:
			var p: ProtoDB.EntityProto = ent_dict[eid]
			if p != null:
				ent_pairs.append("%d=%s:%s" % [eid, p.name, p.type])
		return _hash_finish(_hash_head(), tile_names, ent_pairs, sorted_eids.size())

	## The hash's part from shared state (packs, choices, the look), read on the main thread.
	static func _hash_head() -> String:
		var parts := PackedStringArray()
		parts.append("zlod-pal-v2")
		parts.append("shade=%d" % (1 if Looks.packs_shade else 0))
		parts.append("gfx=%s" % ModGraphics.fingerprint)
		var packs := PackedStringArray()
		for pk: Dictionary in ModelPacks.active():
			packs.append("%s:%s" % [str(pk.get("id", "")), ModelPacks.shading(pk)])
		parts.append("packs=%s" % ",".join(packs))
		if not ModelPacks.choices.is_empty():
			var ckeys := PackedStringArray()
			for k_v: Variant in ModelPacks.choices.keys():
				ckeys.append(str(k_v))
			ckeys.sort()
			var cpairs := PackedStringArray()
			for ck: String in ckeys:
				cpairs.append("%s=%s" % [ck, str(ModelPacks.choices[ck])])
			parts.append("choices=%s" % ",".join(cpairs))
		for label_map: Array in [["pbr_packs", ModelPacks.pbr_packs], ["pbr_models", ModelPacks.pbr_models]]:
			var pmap: Dictionary = label_map[1]
			if not pmap.is_empty():
				var pkeys := PackedStringArray()
				for k_v: Variant in pmap.keys():
					pkeys.append(str(k_v))
				pkeys.sort()
				var ppairs := PackedStringArray()
				for pk_name: String in pkeys:
					ppairs.append("%s=%d" % [pk_name, 1 if bool(pmap[pk_name]) else 0])
				parts.append("%s=%s" % [str(label_map[0]), ",".join(ppairs)])
		return "\n".join(parts)

	static func _hash_finish(head: String, tile_names: PackedStringArray, ent_pairs: PackedStringArray, ents_n: int) -> int:
		var parts := PackedStringArray([head])
		parts.append("tiles=%d" % tile_names.size())
		for tid in tile_names.size():
			if tile_names[tid] != "":
				parts.append("%d=%s" % [tid, tile_names[tid]])
		parts.append("ents=%d" % ents_n)
		parts.append_array(ent_pairs)
		var digest := "\n".join(parts).sha256_buffer()
		var lo := digest.decode_u32(0)
		var hi := digest.decode_u32(4) & 0x7FFFFFFF
		var h := lo | (hi << 32)
		return h if h != 0 else 1

	static func _terrain_average_linear(tile_name: String) -> Color:
		return _image_average_linear(_terrain_image(tile_name))

	## The tile's texture picture (main thread: the terrain textures' tables), null when none.
	static func _terrain_image(tile_name: String) -> Image:
		if tile_name == "":
			return null
		var gfx := TerrainTextures.peek(tile_name)
		if gfx == null or gfx.layer < 0 or gfx.layer >= TerrainTextures._images.size():
			return null
		return TerrainTextures._images[gfx.layer]

	## The picture's average colour, linear (alpha -1: none); reads only the picture (worker-safe).
	static func _image_average_linear(img: Image) -> Color:
		if img == null or img.is_empty():
			return Color(0, 0, 0, -1.0)
		var sample := img
		if img.is_compressed():
			var mips := img.get_mipmap_count()
			if mips > 0:
				var target_mip := mips
				var mw := maxi(1, img.get_width() >> mips)
				var mh := maxi(1, img.get_height() >> mips)
				for m in range(mips, -1, -1):
					var cw := maxi(1, img.get_width() >> m)
					var ch := maxi(1, img.get_height() >> m)
					if cw >= 4 and ch >= 4:
						target_mip = m
						mw = cw
						mh = ch
						break
				var off := img.get_mipmap_offset(target_mip)
				var raw := img.get_data()
				if off >= 0 and off < raw.size():
					var end := img.get_mipmap_offset(target_mip + 1) if target_mip < mips else raw.size()
					var sub := Image.create_from_data(mw, mh, false, img.get_format(), raw.slice(off, end))
					if sub != null and not sub.is_empty() and sub.decompress() == OK:
						sample = sub
			if sample.is_compressed():
				var dup := img.duplicate() as Image
				if dup == null or dup.decompress() != OK:
					return Color(0, 0, 0, -1.0)
				sample = dup
		var w := sample.get_width()
		var h := sample.get_height()
		var gx := mini(w, 8)
		var gy := mini(h, 4)
		var acc := Vector3.ZERO
		var cnt := 0
		for j in gy:
			var py := (j * h) / gy + h / (gy * 2)
			for i in gx:
				var px := (i * w) / gx + w / (gx * 2)
				var c := sample.get_pixel(clampi(px, 0, w - 1), clampi(py, 0, h - 1)).srgb_to_linear()
				acc += Vector3(c.r, c.g, c.b)
				cnt += 1
		if cnt == 0:
			return Color(0, 0, 0, -1.0)
		acc /= float(cnt)
		return Color(acc.x, acc.y, acc.z, 1.0)

	static func _tree_linear_color(proto_name: String, fallback: Color) -> Color:
		return _tree_entry_linear_color(NatureLooks.tree(proto_name), fallback)

	static func _tree_entry_linear_color(entry: Dictionary, fallback: Color) -> Color:
		if entry.is_empty():
			return fallback
		var col := fallback
		var leaves_v: Variant = entry.get("leaves")
		if leaves_v is Dictionary:
			var mean_v: Variant = (leaves_v as Dictionary).get("mean")
			if mean_v is Array and (mean_v as Array).size() >= 3:
				var mean_arr := mean_v as Array
				col = Color(float(mean_arr[0]), float(mean_arr[1]), float(mean_arr[2]), 1.0)
		var tints_v: Variant = entry.get("tints")
		if tints_v is Array and not (tints_v as Array).is_empty():
			var tsum := Vector3.ZERO
			var tcnt := 0
			for item in tints_v as Array:
				if item is Array and (item as Array).size() >= 3:
					var ta := item as Array
					tsum += Vector3(float(ta[0]), float(ta[1]), float(ta[2]))
					tcnt += 1
			if tcnt > 0:
				tsum /= float(tcnt)
				col = Color(clampf(col.r * tsum.x, 0.0, 1.0), clampf(col.g * tsum.y, 0.0, 1.0),
					clampf(col.b * tsum.z, 0.0, 1.0), 1.0)
		return col

	static func _find_bake(p: ProtoDB.EntityProto, model_bakes: Dictionary) -> Variant:
		if model_bakes.is_empty():
			return null
		if model_bakes.has(p.name):
			return model_bakes[p.name]
		var mesh: Variant = ModelLibrary._cache.get(p.name)
		if mesh == null:
			var mname := ModelLibrary.model_name(p.name, p.type, {}, 0)
			if mname != p.name:
				mesh = ModelLibrary._cache.get(mname)
		if mesh != null and model_bakes.has(mesh):
			return model_bakes[mesh]
		return null

	## `from`: what lies lower doesn't count.
	static func _sample_bake(bake: Variant, from := -INF) -> Array:
		if bake == null or not (bake is Object):
			return []
		var b: Object = bake
		var v_solid: PackedVector3Array = b.get("verts") if b.get("verts") is PackedVector3Array else PackedVector3Array()
		var c_solid: PackedColorArray = b.get("colors") if b.get("colors") is PackedColorArray else PackedColorArray()
		var v_crown: PackedVector3Array = b.get("crown_verts") if b.get("crown_verts") is PackedVector3Array else PackedVector3Array()
		var c_crown: PackedColorArray = b.get("crown_colors") if b.get("crown_colors") is PackedColorArray else PackedColorArray()
		var has_solid := not v_solid.is_empty() and c_solid.size() == v_solid.size()
		var has_crown := not v_crown.is_empty() and c_crown.size() == v_crown.size()
		if not has_solid and not has_crown:
			return []

		var min_y := INF
		var max_y := -INF
		if has_solid:
			for v in v_solid:
				if v.y < from:
					continue
				min_y = minf(min_y, v.y)
				max_y = maxf(max_y, v.y)
		if has_crown:
			for v in v_crown:
				if v.y < from:
					continue
				min_y = minf(min_y, v.y)
				max_y = maxf(max_y, v.y)
		if min_y > max_y:
			return []
		var mid_y := (min_y + max_y) * 0.5
		var height := maxf(max_y - min_y, 0.05)

		var top_sum := Vector3.ZERO
		var top_n := 0
		var side_sum := Vector3.ZERO
		var side_n := 0
		var metal_sum := 0.0
		var pc_sum := 0.0
		var solid_n := 0

		if has_solid:
			for i in v_solid.size():
				if v_solid[i].y < from:
					continue
				var c := c_solid[i]
				var lin := Vector3(c.r * c.r, c.g * c.g, c.b * c.b)
				if v_solid[i].y >= mid_y:
					top_sum += lin
					top_n += 1
				else:
					side_sum += lin
					side_n += 1
				var packed := roundi(clampf(c.a, 0.0, 1.0) * 255.0)
				pc_sum += float(packed & 15) / 15.0
				metal_sum += float(packed >> 4) / 15.0
				solid_n += 1

		if has_crown:
			var leaf_tint := Vector3.ONE
			var lt_v: Variant = b.get("leaf_tints")
			if lt_v is PackedVector3Array and not (lt_v as PackedVector3Array).is_empty():
				var lts := lt_v as PackedVector3Array
				var tsum := Vector3.ZERO
				for t in lts:
					tsum += t
				leaf_tint = tsum / float(lts.size())
			for i in v_crown.size():
				if v_crown[i].y < from:
					continue
				var c := c_crown[i]
				var lin := Vector3(c.r * c.r * leaf_tint.x, c.g * c.g * leaf_tint.y, c.b * c.b * leaf_tint.z)
				if v_crown[i].y >= mid_y:
					top_sum += lin
					top_n += 1
				else:
					side_sum += lin
					side_n += 1

		var top_vec := top_sum / float(top_n) if top_n > 0 else (side_sum / float(maxi(side_n, 1)))
		var side_vec := side_sum / float(side_n) if side_n > 0 else top_vec * 0.85
		var mean_metal := metal_sum / float(solid_n) if solid_n > 0 else 0.0
		var mean_pc := pc_sum / float(solid_n) if solid_n > 0 else 0.5
		var rough := lerpf(0.65, 0.85, mean_pc)
		return [
			Color(top_vec.x, top_vec.y, top_vec.z, 1.0),
			Color(side_vec.x, side_vec.y, side_vec.z, 1.0),
			height,
			clampf(mean_metal, 0.0, 1.0),
			rough,
		]

	static func _sample_loaded_mesh(p: ProtoDB.EntityProto) -> Array:
		return _sample_mesh(_loaded_mesh_of(p))

	## The prototype's model as the model library has it loaded (main thread), null when none.
	static func _loaded_mesh_of(p: ProtoDB.EntityProto) -> Mesh:
		if p == null or p.type == "tree" or p.type == "plant":
			return null
		var mesh_v: Variant = ModelLibrary._cache.get(p.name)
		if mesh_v == null:
			var mname := ModelLibrary.model_name(p.name, p.type, {}, 0)
			if mname != p.name:
				mesh_v = ModelLibrary._cache.get(mname)
		return mesh_v if mesh_v is Mesh else null

	## A loaded model's colours (reads only the mesh and its materials).
	static func _sample_mesh(mesh: Mesh) -> Array:
		if mesh == null:
			return []
		var scount := mesh.get_surface_count()
		if scount <= 0:
			return []
		var col_sum := Vector3.ZERO
		var metal_sum := 0.0
		var rough_sum := 0.0
		var sampled := 0
		for si in scount:
			var mat := mesh.surface_get_material(si)
			if mat is BaseMaterial3D:
				var bm: BaseMaterial3D = mat
				if bm.albedo_texture != null:
					continue
				if bm.albedo_color.r > 0.92 and bm.albedo_color.g > 0.92 and bm.albedo_color.b > 0.92:
					continue
				var lin := _sanitize_fallback_srgb(bm.albedo_color).srgb_to_linear()
				col_sum += Vector3(lin.r, lin.g, lin.b)
				metal_sum += bm.metallic
				rough_sum += bm.roughness
				sampled += 1
			elif mat is ShaderMaterial:
				var sm: ShaderMaterial = mat
				var uat_v: Variant = sm.get_shader_parameter("use_albedo_tex")
				if uat_v is bool and bool(uat_v):
					continue
				var part_data_v: Variant = sm.get_shader_parameter("part_data")
				if (part_data_v is float or part_data_v is int) and float(part_data_v) > 0.5:
					continue
				if sm.get_shader_parameter("row_table") != null:
					continue
				var albedo_v: Variant = sm.get_shader_parameter("albedo")
				if not (albedo_v is Color):
					continue
				var acol: Color = albedo_v
				if acol.r > 0.92 and acol.g > 0.92 and acol.b > 0.92:
					continue
				var lin := _sanitize_fallback_srgb(acol).srgb_to_linear()
				col_sum += Vector3(lin.r, lin.g, lin.b)
				var metal_v: Variant = sm.get_shader_parameter("metallic")
				var rough_v: Variant = sm.get_shader_parameter("roughness")
				metal_sum += float(metal_v) if (metal_v is float or metal_v is int) else 0.35
				rough_sum += float(rough_v) if (rough_v is float or rough_v is int) else 0.65
				sampled += 1
		if sampled == 0:
			return []
		var top_vec := col_sum / float(sampled)
		var height := maxf(mesh.get_aabb().size.y, 0.05)
		return [
			Color(top_vec.x, top_vec.y, top_vec.z, 1.0),
			Color(top_vec.x * 0.78, top_vec.y * 0.78, top_vec.z * 0.78, 1.0),
			height,
			clampf(metal_sum / float(sampled), 0.0, 1.0),
			clampf(rough_sum / float(sampled), 0.05, 1.0),
		]

	static func _apply_curated(pal: LodPalette, eid: int, cat: int, base_h: float, curated: Array) -> void:
		var c_srgb: Color = curated[0]
		var top_lin := c_srgb.srgb_to_linear()
		var side_scale := 0.82 if cat == CAT_ORE else (0.72 if cat == CAT_POLE else 0.78)
		pal.ent_top_colors[eid] = top_lin
		pal.ent_side_colors[eid] = Color(top_lin.r * side_scale, top_lin.g * side_scale, top_lin.b * side_scale, 1.0)
		var max_h := float(curated[3])
		pal.ent_heights[eid] = minf(base_h, max_h) if max_h > 0.0 else base_h
		pal.ent_metal[eid] = float(curated[1])
		pal.ent_rough[eid] = float(curated[2])


	static func _curated_entity_look(p: ProtoDB.EntityProto, _cat: int) -> Array:
		if p == null:
			return []
		var pt := p.type
		var lname := p.name.to_lower()
		if pt == "unit-spawner":
			return [Color(0.34, 0.21, 0.18), 0.0, 0.92, 1.8]
		if pt == "turret":
			return [Color(0.38, 0.30, 0.23), 0.0, 0.88, 1.4]
		if pt == "resource":
			if "oil" in lname:
				return [Color(0.14, 0.13, 0.15), 0.10, 0.38, 0.15]
			if "uranium" in lname:
				return [Color(0.24, 0.35, 0.19), 0.15, 0.80, 0.20]
			if "copper" in lname:
				return [Color(0.46, 0.27, 0.18), 0.25, 0.78, 0.20]
			if "iron" in lname:
				return [Color(0.35, 0.41, 0.45), 0.25, 0.78, 0.20]
			if "coal" in lname:
				return [Color(0.17, 0.17, 0.18), 0.05, 0.88, 0.20]
			if "stone" in lname:
				return [Color(0.48, 0.43, 0.34), 0.05, 0.88, 0.20]
			if "sulfuric" in lname:
				return [Color(0.48, 0.45, 0.20), 0.05, 0.75, 0.25]
			if "fluorine" in lname or "lithium" in lname:
				return [Color(0.32, 0.42, 0.42), 0.05, 0.70, 0.20]
			return []
		if pt == "wall" or pt == "gate":
			return [Color(0.45, 0.44, 0.42), 0.05, 0.86, 1.4]
		if pt == "transport-belt" or pt == "underground-belt" or pt == "splitter" or pt == "lane-splitter" \
				or pt == "loader" or pt == "loader-1x1" or pt == "linked-belt":
			if "turbo" in lname:
				return [Color(0.31, 0.39, 0.27), 0.45, 0.58, 0.35]
			if "express" in lname:
				return [Color(0.27, 0.35, 0.43), 0.45, 0.58, 0.35]
			if "fast" in lname:
				return [Color(0.43, 0.26, 0.24), 0.45, 0.58, 0.35]
			return [Color(0.41, 0.36, 0.25), 0.45, 0.60, 0.35]
		if _RAIL_PIPE_TYPES.has(pt) and "rail" in pt:
			if "elevated" in pt or "ramp" in pt or "support" in pt:
				return [Color(0.44, 0.44, 0.46), 0.40, 0.65, 2.2]
			return [Color(0.35, 0.34, 0.32), 0.35, 0.72, 0.22]
		if pt == "rail-signal" or pt == "rail-chain-signal":
			return [Color(0.30, 0.31, 0.33), 0.40, 0.60, 0.45]
		if pt == "pipe" or pt == "pipe-to-ground" or pt == "infinity-pipe" or pt == "heat-pipe" \
				or pt == "valve" or pt == "pump" or pt == "offshore-pump" or pt == "storage-tank":
			return [Color(0.41, 0.42, 0.44), 0.50, 0.52, 2.2 if pt == "storage-tank" else 0.85]
		if pt == "ammo-turret" or pt == "electric-turret" or pt == "fluid-turret" or pt == "artillery-turret":
			return [Color(0.36, 0.36, 0.35), 0.45, 0.58, 1.8]
		if pt == "solar-panel":
			return [Color(0.16, 0.20, 0.25), 0.30, 0.42, 0.55]
		if pt == "accumulator":
			return [Color(0.32, 0.34, 0.36), 0.35, 0.55, 1.4]
		if pt == "roboport":
			return [Color(0.46, 0.45, 0.41), 0.30, 0.62, 2.6]
		if pt == "beacon":
			return [Color(0.28, 0.34, 0.38), 0.40, 0.55, 1.9]
		if pt == "radar":
			return [Color(0.40, 0.41, 0.40), 0.35, 0.60, 2.4]
		if pt == "assembling-machine":
			if "3" in lname:
				return [Color(0.38, 0.41, 0.34), 0.40, 0.58, 2.0]
			if "2" in lname:
				return [Color(0.33, 0.38, 0.42), 0.40, 0.58, 2.0]
			if "chemical" in lname:
				return [Color(0.42, 0.40, 0.35), 0.35, 0.60, 2.2]
			if "refinery" in lname:
				return [Color(0.40, 0.39, 0.37), 0.45, 0.55, 3.0]
			if "centrifuge" in lname:
				return [Color(0.35, 0.40, 0.34), 0.40, 0.58, 2.4]
			return [Color(0.40, 0.38, 0.35), 0.40, 0.60, 2.0]
		if pt == "furnace":
			return [Color(0.34, 0.34, 0.35), 0.40, 0.62, 2.0]
		if pt == "mining-drill":
			return [Color(0.42, 0.39, 0.34), 0.40, 0.60, 2.2]
		if pt == "boiler" or pt == "generator" or pt == "heat-exchanger" or pt == "fusion-generator":
			return [Color(0.38, 0.40, 0.41), 0.45, 0.55, 2.2]
		if pt == "reactor" or pt == "fusion-reactor" or pt == "rocket-silo":
			return [Color(0.38, 0.39, 0.40), 0.40, 0.55, 3.4]
		if pt == "lab":
			return [Color(0.38, 0.41, 0.43), 0.30, 0.55, 2.0]
		if pt == "electric-pole":
			if "small" in lname or "wood" in lname:
				return [Color(0.20, 0.15, 0.11), 0.05, 0.88, 1.5]
			if "substation" in lname:
				return [Color(0.22, 0.23, 0.25), 0.35, 0.72, 1.7]
			if "big" in lname:
				return [Color(0.18, 0.19, 0.21), 0.35, 0.75, 2.1]
			return [Color(0.19, 0.20, 0.22), 0.35, 0.75, 1.7]
		if pt == "inserter" or pt == "arithmetic-combinator" or pt == "decider-combinator" \
				or pt == "selector-combinator" or pt == "constant-combinator" or pt == "power-switch" \
				or pt == "programmable-speaker" or pt == "display-panel":
			return [Color(0.36, 0.36, 0.37), 0.35, 0.62, 0.55]
		if pt == "container" or pt == "logistic-container":
			return [Color(0.39, 0.38, 0.35), 0.35, 0.65, 0.9]
		if pt == "train-stop":
			return [Color(0.42, 0.34, 0.30), 0.35, 0.62, 1.8]
		if pt == "lamp":
			return [Color(0.46, 0.46, 0.44), 0.30, 0.55, 0.8]
		return []

	static func _sanitize_fallback_srgb(c: Color) -> Color:
		if c.r < 0.06 and c.g >= 0.28 and c.g <= 0.48 and c.b >= 0.46 and c.b <= 0.68:
			return Color(0.38, 0.40, 0.42, 1.0)
		if c.r >= 0.85 and c.g <= 0.22 and c.b <= 0.22:
			return Color(0.35, 0.22, 0.19, 1.0)
		var lum := 0.299 * c.r + 0.587 * c.g + 0.114 * c.b
		var d := Color(lerpf(lum, c.r, 0.50), lerpf(lum, c.g, 0.50), lerpf(lum, c.b, 0.50), 1.0)
		var dlum := 0.299 * d.r + 0.587 * d.g + 0.114 * d.b
		if dlum < 0.001:
			return Color(0.16, 0.16, 0.16, 1.0)
		var target := clampf(dlum, 0.14, 0.46)
		var f := target / dlum
		var out := Color(clampf(d.r * f, 0.0, 1.0), clampf(d.g * f, 0.0, 1.0), clampf(d.b * f, 0.0, 1.0), 1.0)
		var peak := maxf(out.r, maxf(out.g, out.b))
		if peak > 0.58:
			var ps := 0.58 / peak
			out = Color(out.r * ps, out.g * ps, out.b * ps, 1.0)
		return out
