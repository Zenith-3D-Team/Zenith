extends Node3D
## A held blueprint's (a book's active page's) or the clipboard's entities at the cursor, as Factorio
## draws a held blueprint: each entity its own model, see-through in Factorio's ghost blue (the build
## preview's ghost.gdshader, its depth laid first as the map's ghosts are in ghosts.gd, so it reads as
## one clean layer), red where it can't be built (something in the way it doesn't replace, empty space,
## a planet that forbids it), and its tiles as flat ghost squares. Belts curve, pipes and walls join
## as they will once built, from the blueprint's own pieces. A model still being read shows nothing
## until it is made (MODEL_WAIT_MSEC at most, then a box); a mod's building without a model is its
## picture card, as in the world.
##
## A blueprint may hold thousands of entities: they are drawn as one MultiMesh per model, laid out in
## the blueprint's own frame (its middle at this node's origin), so moving the cursor only moves the
## node. A new blueprint, R or a flip lays it out again, and crossing a tile checks again what is in
## the way, both a slice a frame (FrameBudget's `blueprint`). The check reads a per-chunk index of what
## stands on each tile, made when the preview first covers a chunk and again once the world says the
## chunk changed; it goes round the entities in turn, so a cursor that keeps moving still gets every
## one checked, the latest position first for the one after the last checked.

const WorldMirror := preload("res://scripts/world/world.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const Ghosts := preload("res://scripts/world/ghosts.gd")
const InserterArms := preload("res://scripts/world/inserter_arms.gd")
const AltArrows := preload("res://scripts/world/alt_arrows.gd")
const AltOverlay := preload("res://scripts/ui/factorio/alt_overlay.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const SpriteStandins := preload("res://scripts/world/sprite_standins.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const GhostShader := preload("res://shaders/ghost.gdshader")
const GhostDepthShader := preload("res://shaders/ghost_depth.gdshader")
const IconShader := preload("res://shaders/billboard_icon.gdshader")
const Wire := preload("res://scripts/util/wire.gd")

## The build preview's ghost and refused tints (player_input.gd _ghost_model_tints).
const TINT := Color(0.58, 0.68, 1.0, 0.42)
const BAD_TINT := Color(1.0, 0.3, 0.25, 0.5)
## ghosts.gd's: every ghost's depth first, then their colour.
const DEPTH_PRIORITY := 1
const COLOR_PRIORITY := 2
## A model not read yet is waited for this long before the layout goes on without it (a box).
const MODEL_WAIT_MSEC := 3000
## Entities built between two looks at the clock (64 took 2 ms on a fast PC, most of a frame's share).
const BUILD_STEP := 16
## Tiles a world entity's footprint may reach past its chunk (a silo is 9 x 9): its neighbours' are
## looked at within this of a chunk when indexing it.
const REACH := 6.0
## Chunk indexes kept; past this they are all made again as needed.
const MAX_INDEXED := 400
## What never stands in the way (player_input.gd _blocked).
const PASSABLE := {"resource": true, "entity-ghost": true, "tile-ghost": true}
## Trees, rocks and plants: Shift's forced build marks them for deconstruction instead.
const NATURE := {"tree": true, "simple-entity": true, "plant": true}
## The machines a flip mirrors (Factorio's `mirror`), and the rails that mirror into other pieces of
## the same rail (planners.lua MIRROR_TYPES, RAIL_MIRROR: the mod's mirrored copy).
const MIRROR_TYPES := {"assembling-machine": true, "furnace": true}
const TURRET_TYPES := preload("res://scripts/player/turret_ranges.gd").TURRET_TYPES
const RAIL_MIRROR_8 := {"straight-rail": 16, "elevated-straight-rail": 16, "half-diagonal-rail": 18,
	"elevated-half-diagonal-rail": 18}
const RAIL_MIRROR_16 := {"curved-rail-a": 18, "elevated-curved-rail-a": 18, "curved-rail-b": 18, "elevated-curved-rail-b": 18}
## North, east, south, west (world.gd PIPE_STEPS), doubled: the layout keys tiles by half tiles.
const STEPS := [Vector2i(0, -2), Vector2i(2, 0), Vector2i(0, 2), Vector2i(-2, 0)]
const BELTS := {"transport-belt": true, "underground-belt": true, "linked-belt": true}
const PIPES := {"pipe": true, "infinity-pipe": true, "pipe-to-ground": true, "heat-pipe": true}
## In a chunk's index: more than one kind on the tile (in everything's way), empty space.
const MIXED := -1
const VOID := -2

var world: WorldMirror
## Types that fast-replace each other across types (player_input.gd REPLACE_GROUPS).
var replace_groups := {}
## Callable(proto) -> Dictionary: its `eprops` overlay (fg: the fast-replace group, cb: the collision box, wb: water stops it).
var xprops := Callable()
## Callable(proto id) -> bool: the surface forbids it (a planet's pressure, gravity, field).
var refused := Callable()
## UiModel (optional): used to check `character_info["cde"]` (cliff deconstruction enabled) for forced mode.
var ui_model = null
## The 2D map's (map_planner.gd): laid out and checked as ever, but no models are read or drawn.
var flat := false

var _material: ShaderMaterial
var _picture_materials := {}  # _material with a model's own picture (Ghosts.with_picture)
var _pictures_for := -1  # ModelPacks.version they were made for
## What is laid out: the caller's key, entries, tiles, turn and flip.
var _key: Variant = null
var _entries: Array = []
var _tiles: Array = []
var _turn := 0
var _mirror := false
## The layout's stage: 0 drawn (or nothing), 1 placing, 2 joining and asking for models, 3 waiting
## for them, 4 instances, 5 the MultiMeshes' buffers, 6 putting them in.
var _stage := 0
var _i := 0
var _place: Array = []  # per entry: [proto, local Vector2, dir, flipped, extra from the blueprint] or null
## B2: its turrets, [[proto id, local Vector2, dir], ...], as laid out (turret_ranges.gd draws their ranges);
## turret_version changes with them.
var turret_spots: Array = []
var turret_version := 0
var _extra: Array = []  # per entry: the model's extra (belt shape, pipe and wall joins, underground end)
var _belt_ends: Array = []  # per entry: belt_ends bitmask
var _belt_at := {}  # doubled local tile -> entry index (belts and undergrounds)
var _belt_tile_at := {}  # Vector2i tile -> entry index (all belt-like types)
var _pipe_at := {}
var _wall_at := {}
var _models := {}  # model key -> [name, type, extra, dir, pos, belt_ends]
var _alt_root: Node3D = null
var _alt_sig: Array = []
var _wait_from := 0
var _xfs := {}  # Mesh -> Array of Transform3D
## Each model's MultiMesh buffer, filled a slice at a time: the models in turn, the one being filled
## (a member, written in place: a packed array taken out of a container is a copy), those done.
var _fill_meshes: Array = []
var _fill_m := 0
var _fill_i := 0
var _fill_buf := PackedFloat32Array()
var _filled: Array = []  # [Mesh, PackedFloat32Array, instances]
var _cards := {}  # picture card Mesh -> Array of Transform3D
var _tile_xf: Array = []
var _tile_buf := PackedFloat32Array()
var _tile_count := 0
var _items: Array = []  # [proto, local centre, footprint (as turned), Mesh or null, instance]
## What is drawn: its entities (as _items), each model's MultiMesh, and which are red.
var _shown: Array = []
var _mm_of := {}
var _mm_more := {}  # Mesh -> the other MultiMeshes of a model with several pictures, instance for instance the same
var _shown_xfs := {}  # Mesh -> Array of Transform3D, as the MultiMeshes were filled
var _bad := PackedByteArray()
## The check round the entities: the next one, how many still to check for the latest state.
var _centre := Vector2.INF
var _mode := -1
var _last_cde := false
var _check_i := 0
var _check_left := 0
var _native_bp: Object = null
## Time spent and entities laid out and checked, for tests and probes.
var usec_spent := 0
var _listing := false
var laid_out := 0
var checked := 0


func _nat() -> Object:
	if _native_bp == null and NativeLibrary.ensure() and ClassDB.class_exists(&"BlueprintPreviewNative"):
		_native_bp = ClassDB.instantiate(&"BlueprintPreviewNative")
	return _native_bp


func _ready() -> void:
	var colour := ShaderMaterial.new()
	colour.shader = GhostShader
	colour.render_priority = COLOR_PRIORITY
	colour.set_shader_parameter("tint", TINT)
	colour.set_shader_parameter("bad_tint", BAD_TINT)
	colour.set_shader_parameter("instance_tint", true)
	_material = ShaderMaterial.new()
	_material.shader = GhostDepthShader
	_material.render_priority = DEPTH_PRIORITY
	_material.next_pass = colour
	visible = false
	if world != null:
		world.entities_changed.connect(_on_changed)
		world.tiles_changed.connect(_on_changed)
		world.world_reset.connect(_on_world_reset)


## Draws `entries` ([{"p": proto id, "at": offset from the middle (tiles), "d", "x"?: the model's
## extra, "f"?: mirrored}]) and `tiles` (their corners, offsets from the middle) with the middle at
## `centre`, flipped east-west first with `mirror`, then turned `turn` quarter turns clockwise.
## `key` says when they changed (compared with ==; the entries may be the same array refilled).
## `mode` is Factorio's build mode for what stands in the way: 0 normal, 1 forced (trees and rocks
## are marked for deconstruction instead), 2 super-forced (everything in the way is). Call every
## frame while it shows: the layout and the check go on a slice a frame.
func show_blueprint(key: Variant, entries: Array, tiles: Array, centre: Vector2, turn: int, mirror: bool, mode: int, listed_usec := 0) -> void:
	_listing = false
	if world == null or (entries.is_empty() and tiles.is_empty()):
		clear()
		return
	visible = true
	turn = posmod(turn, 4)
	if _key == null or typeof(key) != typeof(_key) or key != _key or turn != _turn or mirror != _mirror:
		_begin(key, entries, tiles, turn, mirror)
	position = Vector3(centre.x, 0.0, centre.y)
	var cde := _can_decon_cliffs()
	if centre != _centre or mode != _mode or cde != _last_cde:
		_centre = centre
		_mode = mode
		_last_cde = cde
		_again()
	if _stage == 0 and _check_left == 0:
		var sig := _current_alt_sig()
		if sig != _alt_sig:
			_apply_alt_state(sig)
		return
	var t0 := Time.get_ticks_usec() - listed_usec  # (this frame's share of listing them counts)
	var allow := FrameBudget.grant(&"blueprint")
	_work(t0, allow)
	var used := Time.get_ticks_usec() - t0
	usec_spent += used
	FrameBudget.spent(&"blueprint", used, (_entries.size() if _stage != 0 else 0) + _check_left)


## A blueprint is held whose entities are still being listed (planner_ui.gd held_preview_step): nothing drawn yet.
func wait_for_list() -> void:
	clear()
	_listing = true


## Nothing held any more: hidden (the layout is kept, should the same blueprint come back).
func clear() -> void:
	_listing = false
	visible = false
	_centre = Vector2.INF


## The layout is drawn and every entity checked where it stands now.
func settled() -> bool:
	return _stage == 0 and _check_left == 0 and not _listing


## For tests: the drawn entities ([proto, local centre, footprint, Mesh or null, instance]).
func shown_items() -> Array:
	return _shown


func is_bad(i: int) -> bool:
	return i >= 0 and i < _bad.size() and _bad[i] == 1


## Which are red, one byte (0 or 1) for each of shown_items().
func bad_flags() -> PackedByteArray:
	return _bad


## The layout is whole (what is in its way may still be looked at).
func laid() -> bool:
	return _stage == 0


## The middles of its tiles as turned and flipped, offsets from the middle.
func tile_middles() -> PackedVector2Array:
	var out := PackedVector2Array()
	for t: Vector2 in _tiles:
		var c := t + Vector2(0.5, 0.5)
		if _mirror:
			c.x = -c.x
		for q in _turn:
			c = Vector2(-c.y, c.x)
		out.append(c)
	return out


func bad_count() -> int:
	var n := 0
	for b in _bad:
		n += b
	return n


## For tests: drawn entity `i`'s transform in the preview's frame (its MultiMesh's instance).
func instance_transform(i: int) -> Transform3D:
	if i < 0 or i >= _shown.size() or _shown[i][3] == null:
		return Transform3D()
	return (_shown_xfs[_shown[i][3]] as Array)[int(_shown[i][4])]


## The MultiMesh drawing `mesh`, or null.
func multimesh_of(mesh: Mesh) -> MultiMesh:
	return _mm_of.get(mesh)


## The flat ghost squares of its tiles.
func tile_count() -> int:
	return _tile_count if _stage == 0 else 0


func _begin(key: Variant, entries: Array, tiles: Array, turn: int, mirror: bool) -> void:
	_key = key
	_entries = entries
	_tiles = tiles
	_turn = turn
	_mirror = mirror
	_stage = 1
	_i = 0
	_place = []
	turret_spots = []
	turret_version += 1
	_extra = []
	_belt_ends = []
	_belt_at.clear()
	_belt_tile_at.clear()
	_pipe_at.clear()
	_wall_at.clear()
	_models.clear()
	_alt_sig = []
	_alt_root = null
	_xfs.clear()
	_fill_meshes = []
	_fill_m = 0
	_fill_i = 0
	_fill_buf = PackedFloat32Array()
	_filled = []
	_cards.clear()
	_tile_xf = []
	_tile_buf = PackedFloat32Array()
	_tile_count = 0
	_items = []
	var nat := _nat()
	if nat != null:
		nat.call("bp_begin", entries, tiles, turn, mirror, world.protos)
	# The old layout faces another way: it goes now, not when the new one is done.
	for c in get_children():
		c.visible = false


func _again() -> void:
	_check_left = _shown.size()
	var nat := _nat()
	if nat != null:
		nat.call("bp_reset_check")


func _work(t0: int, allow: int) -> void:
	while true:
		if Time.get_ticks_usec() - t0 > allow:
			return
		match _stage:
			1:
				_step_place()
			2:
				_step_extra()
			3:
				if not _models_ready() and Time.get_ticks_msec() - _wait_from < MODEL_WAIT_MSEC:
					return  # the models are read on worker threads; nothing to do here meanwhile
				_stage = 4
				_i = 0
			4:
				_step_build()
			5:
				_step_fill()
			6:
				_install()
			_:
				if _check_left == 0:
					return
				_step_check(t0, allow)


func _step_place() -> void:
	var nat := _nat()
	if nat == null:
		_stage = 2
		_i = 0
		return
	var res: Dictionary = nat.call("bp_step_place", _i, 512)
	_i = int(res.get("next", _entries.size()))
	if bool(res.get("done", true)):
		turret_spots = res.get("turret_spots", [])
		_stage = 4 if flat else 2  # (4: no joins and models to wait for)
		_i = 0


func _step_extra() -> void:
	var nat := _nat()
	if nat == null:
		_stage = 3
		_wait_from = Time.get_ticks_msec()
		return
	var fb_dict: Dictionary = world._fluid_ports if world != null else {}
	var res: Dictionary = nat.call("bp_step_extra", _i, 512, fb_dict)
	_i = int(res.get("next", _entries.size()))
	for m: Array in (res.get("models", []) as Array):
		var key := ModelLibrary.model_name(str(m[0]), str(m[1]), m[2], int(m[3])) + "|" + str(m[0]) + "|" + str(m[5])
		if not _models.has(key):
			_models[key] = m
	if bool(res.get("done", true)):
		_stage = 3
		_wait_from = Time.get_ticks_msec()
		_models_ready()  # asks for them all now


static func _belt_doubled_tiles(proto: ProtoDB.EntityProto, at: Vector2, dir: int) -> Array:
	if proto.tile_size == Vector2i(2, 1):
		var step := Vector2i(1, 0) if (dir >> 2) % 2 == 0 else Vector2i(0, 1)
		var k := Vector2i(roundi(at.x * 2.0), roundi(at.y * 2.0))
		return [k - step, k + step]
	return [Vector2i(roundi(at.x * 2.0), roundi(at.y * 2.0))]


static func _grid_pos_for(proto: ProtoDB.EntityProto, dir: int) -> Vector2:
	if proto.tile_size == Vector2i(2, 1):
		return Vector2(0.0, 0.5) if (dir >> 2) % 2 == 0 else Vector2(0.5, 0.0)
	return Vector2(0.5, 0.5)


func _compute_belt_ends(proto: ProtoDB.EntityProto, at: Vector2, dir: int, extra: Dictionary) -> int:
	if not WorldMirror.CAPPED_TYPES.has(proto.type):
		return 0
	var step: Vector2i = STEPS[(dir >> 2) & 3]
	var under := str(extra.get("u", "i")) if (proto.type == "underground-belt" or proto.type == "linked-belt") else ""
	var starts := under != "o" and str(extra.get("s", "s")) == "s"
	var ends := under != "i"
	var mask := 0
	var tiles := _belt_doubled_tiles(proto, at, dir)
	for i in tiles.size():
		var tk: Vector2i = tiles[i]
		if starts:
			var bj = _belt_tile_at.get(tk - step)
			var fed := false
			if bj != null and _place[bj] != null:
				var bp: Array = _place[bj]
				fed = WorldMirror.belt_feeds(dir, (bp[0] as ProtoDB.EntityProto).type, int(bp[2]), str((bp[4] as Dictionary).get("u", "")))
			if not fed:
				mask |= 1 << (2 * i)
		if ends:
			var fj = _belt_tile_at.get(tk + step)
			var taken := false
			if fj != null and _place[fj] != null:
				var fp: Array = _place[fj]
				var ftype := (fp[0] as ProtoDB.EntityProto).type
				var fshape := str((_extra[fj] as Dictionary).get("s", "s")) if fj < _extra.size() else "s"
				if ftype == "transport-belt" and fj >= _extra.size():
					var fk := Vector2i(roundi((fp[1] as Vector2).x * 2.0), roundi((fp[1] as Vector2).y * 2.0))
					fshape = _belt_shape(fk, int(fp[2]))
				taken = WorldMirror.belt_continues(dir, ftype, int(fp[2]), str((fp[4] as Dictionary).get("u", "")), fshape)
			if not taken:
				mask |= 2 << (2 * i)
	return mask


## Factorio's rule: a belt fed from behind is straight; one fed from exactly one side (and not from
## behind) curves: "l" when its items come from its left (world.gd belt_continues' shapes).
func _belt_shape(k: Vector2i, dir: int) -> String:
	var ci := (dir >> 2) & 3
	if _belt_feeds_at(k - STEPS[ci], dir):
		return "s"
	var left := _belt_feeds_at(k + STEPS[(ci + 3) % 4], ((ci + 1) % 4) * 4)
	var right := _belt_feeds_at(k + STEPS[(ci + 1) % 4], ((ci + 3) % 4) * 4)
	if left != right:
		return "l" if left else "r"
	return "s"


## Whether the blueprint's belt at `k` sends its items on going `dir`.
func _belt_feeds_at(k: Vector2i, dir: int) -> bool:
	var j = _belt_at.get(k)
	if j == null or _place[j] == null:
		return false
	var p: Array = _place[j]
	return WorldMirror.belt_feeds(dir, (p[0] as ProtoDB.EntityProto).type, int(p[2]), str((p[4] as Dictionary).get("u", "")))


## world.gd _connect_pipe's joins, among the blueprint's own pipes.
func _pipe_mask(k: Vector2i, heat: bool) -> int:
	var mask := 0
	for i in 4:
		var j = _pipe_at.get(k + STEPS[i])
		if j == null or _place[j] == null:
			continue
		var p: Array = _place[j]
		var type := (p[0] as ProtoDB.EntityProto).type
		if heat != (type == "heat-pipe"):
			continue
		if type == "pipe-to-ground" and int(p[2]) != ((i + 2) % 4) * 4:
			continue
		mask |= 1 << i
	return mask


## world.gd _connect_wall's joins, among the blueprint's own walls and gates.
func _wall_mask(k: Vector2i) -> int:
	var mask := 0
	for i in 4:
		var j = _wall_at.get(k + STEPS[i])
		if j == null or _place[j] == null:
			continue
		var p: Array = _place[j]
		if (p[0] as ProtoDB.EntityProto).type == "gate" and (int(p[2]) / 4) % 2 != i % 2:
			continue
		mask |= 1 << i
	if mask & 6 == 6:
		var j = _wall_at.get(k + Vector2i(2, 2))
		if j != null and _place[j] != null and (_place[j][0] as ProtoDB.EntityProto).type == "wall":
			mask |= 16
	return mask


func _models_ready() -> bool:
	var all := true
	for key in _models:
		var m: Array = _models[key]
		var fb: Variant = m[6] if m.size() > 6 else null
		if not Ghosts.ghost_pieces_ready(str(m[0]), str(m[1]), m[2], int(m[3]), m[4] as Vector2, int(m[5]), 0, fb):
			all = false
	return all


func _step_build() -> void:
	var nat := _nat()
	if nat == null:
		_stage = 5
		return
	var rows: Array = nat.call("bp_get_build_slice", _i, BUILD_STEP)
	if rows.is_empty():
		_i = _entries.size()
	else:
		for p in rows:
			_i += 1
			if p == null:
				continue
			var pa: Array = p
			var proto: ProtoDB.EntityProto = pa[0]
			var at: Vector2 = pa[1]
			var dir := int(pa[2])
			var flipped := bool(pa[3])
			var extra: Dictionary = pa[4]
			var b_ends := int(pa[5])
			var size: Vector2i = pa[6]
			var gpos: Vector2 = pa[7]
			if flat:
				_items.append([proto, at, size, null, -1])
				continue
			var flip := Basis.from_scale(Vector3(-1, 1, 1)) if flipped else Basis.IDENTITY
			var fb: Variant = world._fluid_ports.get(proto.id) if world != null else null
			var pieces := Ghosts.ghost_pieces(proto.name, proto.type, extra, dir, gpos, b_ends, flip, 0, fb) \
				if ModelLibrary.entity_ready(proto.name, proto.type, extra, dir) else []
			if not pieces.is_empty():
				var shift := Vector3(at.x - gpos.x, 0.0, at.y - gpos.y)
				var main_mesh: Mesh = pieces[0][0]
				var main_xf: Transform3D = pieces[0][1]
				main_xf.origin += shift
				if not _xfs.has(main_mesh):
					_xfs[main_mesh] = []
				var main_list: Array = _xfs[main_mesh]
				var main_inst := main_list.size()
				main_list.append(main_xf)
				var extra_insts: Array = []
				for pi in range(1, pieces.size()):
					var pm: Mesh = pieces[pi][0]
					var pxf: Transform3D = pieces[pi][1]
					pxf.origin += shift
					if not _xfs.has(pm):
						_xfs[pm] = []
					var plist: Array = _xfs[pm]
					extra_insts.append([pm, plist.size()])
					plist.append(pxf)
				_items.append([proto, at, size, main_mesh, main_inst, extra_insts])
			else:
				var lift := Visuals.flight_lift(proto.type)
				var card := SpriteStandins.card(proto.name, dir, proto.size(), proto.type) if proto.type != "resource" else null
				if card != null:
					if not _cards.has(card):
						_cards[card] = []
					(_cards[card] as Array).append(SpriteStandins.transform(at, lift))
					if InserterArms.bp_inserter_arms and proto.type == "inserter":
						var x: Dictionary = xprops.call(proto) if xprops.is_valid() else {}
						var pick: Vector2 = InserterArms.cycle_of(proto.name, x)["pick"]
						var hand := InserterArms._turn(pick, dir)
						var arm_pose: Dictionary = InserterArms.sprite_arm_pose(proto.name, hand, false, dir)
						for piece: Array in arm_pose.get("pieces", []):
							var arm_card: Mesh = piece[0]
							var arm_xf: Transform3D = piece[1]
							arm_xf.origin += Vector3(at.x, lift, at.y)
							if not _cards.has(arm_card):
								_cards[arm_card] = []
							(_cards[arm_card] as Array).append(arm_xf)
					_items.append([proto, at, size, null, -1])
					continue
				var mesh := Visuals.box_mesh()
				var xf := Visuals.placeholder_transform(proto, at, dir, Visuals.height_for(proto), lift)
				xf.basis = xf.basis * flip
				if not _xfs.has(mesh):
					_xfs[mesh] = []
				var list: Array = _xfs[mesh]
				_items.append([proto, at, size, mesh, list.size()])
				list.append(xf)
	if _i >= _entries.size():
		_tile_count = _tiles.size()
		_tile_buf = nat.call("bp_tile_transforms_packed", _tiles, _turn, _mirror) if _tile_count > 0 else PackedFloat32Array()
		_fill_meshes = _xfs.keys()
		_fill_m = 0
		_fill_i = 0
		_stage = 5


## Packs the MultiMesh buffers in C++ (BlueprintPreviewNative), one model per step.
func _step_fill() -> void:
	if _fill_m >= _fill_meshes.size():
		_stage = 6
		return
	var nat := _nat()
	var list: Array = _xfs[_fill_meshes[_fill_m]]
	var buf: PackedFloat32Array = nat.call("bp_pack_transforms", list, 0, -1) if nat != null else PackedFloat32Array()
	_filled.append([_fill_meshes[_fill_m], buf, list.size()])
	Ghosts.by_picture(_fill_meshes[_fill_m])  # (taken apart by its pictures here, a model a step, not all in _install)
	_fill_m += 1


func _install() -> void:
	_mm_more.clear()
	for c in get_children():
		remove_child(c)
		c.queue_free()
	_mm_of.clear()
	for f in _filled:
		_mm_of[f[0]] = _add(f[0], f[1], int(f[2]), _material)
	if _tile_count > 0 and not flat:
		_add(Visuals.box_mesh(), _tile_buf, _tile_count, _material)
	var nat := _nat()
	for card in _cards:
		var card_xfs: Array = _cards[card]
		var buf: PackedFloat32Array = nat.call("bp_pack_transforms", card_xfs, 0, -1) if nat != null else PackedFloat32Array()
		_add(card, buf, card_xfs.size(), SpriteStandins.ghost_material(card, TINT))
	_shown = _items
	_shown_xfs = _xfs
	laid_out = _shown.size()
	_xfs = {}
	_filled = []
	_bad = PackedByteArray()
	_bad.resize(_shown.size())
	_check_i = 0
	if nat != null:
		nat.call("bp_set_check_items", _shown, world.protos, replace_groups, xprops)
	_stage = 0
	_again()
	_apply_alt_state(_current_alt_sig())


## `_material`: a model whose surfaces have pictures of their own is drawn with them, one MultiMesh a picture.
func _add(mesh: Mesh, buf: PackedFloat32Array, n: int, material: Material) -> MultiMesh:
	if material != _material:
		return _add_one(mesh, buf, n, material)
	if _pictures_for != ModelPacks.version:
		_pictures_for = ModelPacks.version
		_picture_materials.clear()
	var first: MultiMesh = null
	for part: Array in Ghosts.by_picture(mesh):
		var mm := _add_one(part[0], buf, n, Ghosts.with_picture(_material, part[1], _picture_materials))
		if first == null:
			first = mm
		else:
			_mm_more.get_or_add(mesh, []).append(mm)
	return first


## Instance `i` of `mesh` red or not, in every picture's MultiMesh.
func _tell(mesh: Mesh, i: int, col: Color) -> void:
	(_mm_of[mesh] as MultiMesh).set_instance_custom_data(i, col)
	for mm: MultiMesh in _mm_more.get(mesh, []):
		mm.set_instance_custom_data(i, col)


func _add_one(mesh: Mesh, buf: PackedFloat32Array, n: int, material: Material) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = mesh
	mm.instance_count = n
	mm.buffer = buf
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = material
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mmi)
	return mm


func _step_check(t0: int, allow: int) -> void:
	var nat := _nat()
	if nat == null:
		_check_left = 0
		return
	var res: Dictionary = nat.call("bp_check_step", world, _centre, _mode, _check_i, _check_left, t0 + allow, xprops, refused, _can_decon_cliffs())
	_check_i = int(res.get("check_i", _check_i))
	_check_left = int(res.get("check_left", 0))
	checked += int(res.get("checked_delta", 0))
	var changes: PackedInt32Array = res.get("changes", PackedInt32Array())
	for k in range(0, changes.size(), 2):
		var i := changes[k]
		var b := changes[k + 1]
		_bad[i] = b
		var it: Array = _shown[i]
		var col := Color(float(b), 0.0, 0.0, 0.0)
		if it[3] != null:
			_tell(it[3], int(it[4]), col)
		if it.size() > 5:
			for pair: Array in (it[5] as Array):
				_tell(pair[0], int(pair[1]), col)


func _can_decon_cliffs() -> bool:
	return ui_model != null and int(ui_model.character_info.get("cde", 0)) != 0


## A chunk changed (built, mined, its tiles laid): its index and its neighbours' (a building reaches
## into them) are made again, and every entity is checked once more.
func _on_changed(c: Vector2i) -> void:
	var nat := _nat()
	var touched := bool(nat.call("bp_on_changed", c)) if nat != null else false
	if touched and visible:
		_again()


## The world was forgotten: what was indexed of it too, and a held blueprint is checked again.
func _on_world_reset() -> void:
	_forget_index()
	if visible:
		_again()


func _forget_index() -> void:
	var nat := _nat()
	if nat != null:
		nat.call("bp_clear_index")


func _alt_context() -> Array:
	if world != null and world.get_parent() != null:
		var parent := world.get_parent()
		var aa: Variant = parent.get_node_or_null("AltArrows")
		if aa == null:
			aa = parent.get("alt_arrows")
		if aa != null:
			return [bool(aa.get("alt_mode")), aa.get("model")]
	return [Bridge.alt_contents > 0 or bool(Settings.get_value("interface", "alt_mode")), null]


func _current_alt_sig() -> Array:
	var ctx := _alt_context()
	var on := bool(ctx[0])
	var ui_model: Variant = ctx[1]
	var ep_size := 0
	if ui_model != null and "eprops" in ui_model and ui_model.eprops is Dictionary:
		ep_size = (ui_model.eprops as Dictionary).size()
	return [on, bool(Settings.get_value("interface", "alt_inserter_arrows")),
		bool(Settings.get_value("interface", "alt_pump_arrows")),
		bool(Settings.get_value("interface", "alt_machine_arrows")), ep_size]


func _apply_alt_state(sig: Array) -> void:
	_alt_sig = sig
	if flat:
		return
	var on := bool(sig[0])
	if not on:
		if _alt_root != null:
			_alt_root.visible = false
		return
	_rebuild_alt()


func _rebuild_alt() -> void:
	if _alt_root != null:
		remove_child(_alt_root)
		_alt_root.queue_free()
		_alt_root = null
	var ctx := _alt_context()
	var nat := _nat()
	var place_rows: Array = nat.call("bp_get_alt_entries") if nat != null else []
	if not bool(ctx[0]) or place_rows.is_empty():
		return
	var ui_model: Variant = ctx[1]
	var inserters := bool(Settings.get_value("interface", "alt_inserter_arrows"))
	var pumps := bool(Settings.get_value("interface", "alt_pump_arrows"))
	var machines := bool(Settings.get_value("interface", "alt_machine_arrows"))
	var arrow_xfs: Array = [[], [], []]
	var icon_xfs := {}  # Texture2D -> Array[Transform3D]
	for p in place_rows:
		if p == null:
			continue
		var proto: ProtoDB.EntityProto = p[0]
		var at: Vector2 = p[1]
		var dir := int(p[2])
		var flipped := bool(p[3])
		var raw_x: Dictionary = p[4]
		var ep_x: Dictionary = {}
		if ui_model != null and "eprops" in ui_model and ui_model.eprops is Dictionary:
			var ep: Variant = (ui_model.eprops as Dictionary).get(proto.id)
			if ep is Dictionary:
				var vx: Variant = (ep as Dictionary).get("x")
				if vx is Dictionary:
					ep_x = vx
		if flipped and not ep_x.is_empty():
			ep_x = _mirrored_eprops(ep_x)
		var rname := str(raw_x.get("recipe", ""))
		if rname == "" and raw_x.get("ai") is Array:
			var ai_r: Array = raw_x["ai"]
			if ai_r.size() >= 2 and str(ai_r[0]) == "recipe":
				rname = str(ai_r[1])
		var fluid_info := _recipe_fluid_info(rname, ui_model)
		var fa := int(fluid_info[0])
		var ing_fluids: Array = fluid_info[1]
		var prod_fluids: Array = fluid_info[2]
		if fa == 0 and int(raw_x.get("fa", 0)) != 0:
			fa = int(raw_x.get("fa", 0))
			if raw_x.get("fc") is Array:
				for c in (raw_x["fc"] as Array):
					if c is Array and (c as Array).size() >= 5:
						var fl := str(c[4])
						if fl == "":
							continue
						var flow := str(c[3])
						if flow == "o":
							prod_fluids.append(fl)
						else:
							ing_fluids.append(fl)
		var wanted := (inserters and proto.type == "inserter") or (pumps and AltArrows.PUMPS.has(proto.type)) \
			or (machines and (AltArrows.CRAFTERS.has(proto.type) or AltArrows.MACHINES.has(proto.type)))
		if wanted and not ep_x.is_empty():
			var fc: Array = []
			if AltArrows.CRAFTERS.has(proto.type) and fa != 0:
				fc = _blueprint_connections(ep_x, dir, ing_fluids, prod_fluids, fa)
			for a: Array in AltArrows.arrows_for(proto.type, ep_x, at, dir, fa, fc):
				var kind := int(a[0])
				if kind == AltArrows.ICON:
					var ftex := Kit.item_icon(str(a[3]))
					if ftex != null:
						if not icon_xfs.has(ftex):
							icon_xfs[ftex] = []
						var fpos: Vector2 = a[1]
						(icon_xfs[ftex] as Array).append(Transform3D(Basis.from_scale(Vector3.ONE * 0.45),
							Vector3(fpos.x, AltArrows.LIFT * 1.5, fpos.y)))
				elif kind >= 0 and kind < 3:
					(arrow_xfs[kind] as Array).append(AltArrows.transform(a[1] as Vector2, a[2] as Vector2))
		var icons := _alt_icons_of(proto.type, raw_x)
		if not icons.is_empty():
			var spec := Vector2.ZERO
			var tiles := AltOverlay.CHEST_TILES if AltOverlay.CHEST_TYPES.has(proto.type) else AltOverlay.ICON_TILES
			var ids: Variant = ep_x.get("ids")
			if ids is Array and (ids as Array).size() >= 3:
				spec = Vector2(float(ids[0]), float(ids[1]))
				tiles = AltOverlay.ICON_TILES * maxf(float(ids[2]), 0.05)
			var h := Visuals.height_for(proto)
			var cells := AltOverlay.grid(icons.size())
			for i in icons.size():
				var tex := Kit.item_icon(str(icons[i]))
				if tex == null:
					continue
				var gc: Array = cells[i]
				var side := float(gc[1]) * tiles
				var off: Vector2 = spec + ((gc[0] as Vector2) + Vector2(float(gc[1]), float(gc[1])) * 0.5 - Vector2(0.5, 0.5)) * tiles
				if not icon_xfs.has(tex):
					icon_xfs[tex] = []
				(icon_xfs[tex] as Array).append(Transform3D(Basis.from_scale(Vector3.ONE * side),
					Vector3(at.x + off.x, h + side * 0.5, at.y + off.y)))
		var mods := _alt_modules_of(raw_x)
		var isq: Variant = ep_x.get("isq")
		if not mods.is_empty() and isq is Array:
			var h := Visuals.height_for(proto)
			for row in (isq as Array):
				if row is Array and (row as Array).size() >= 8 and str(row[0]) == "m":
					var mcells := AltOverlay.sequence_cells(mods.size(), row as Array)
					for mi in mini(mods.size(), mcells.size()):
						var tex := Kit.item_icon(str(mods[mi]))
						if tex == null:
							continue
						var mc: Array = mcells[mi]
						var mside := float(mc[1])
						var moff: Vector2 = mc[0]
						if not icon_xfs.has(tex):
							icon_xfs[tex] = []
						(icon_xfs[tex] as Array).append(Transform3D(Basis.from_scale(Vector3.ONE * mside),
							Vector3(at.x + moff.x, h + mside * 0.5, at.y + moff.y)))
					break
	if (arrow_xfs[0] as Array).is_empty() and (arrow_xfs[1] as Array).is_empty() \
			and (arrow_xfs[2] as Array).is_empty() and icon_xfs.is_empty():
		return
	_alt_root = Node3D.new()
	_alt_root.name = "AltOverlay"
	add_child(_alt_root)
	for kind in 3:
		var list: Array = arrow_xfs[kind]
		if list.is_empty():
			continue
		var mat := GroundHeight.overlay_material(10, GuiAssets.core_sprite(str(AltArrows.SPRITES[kind][0])))
		var quad := QuadMesh.new()
		quad.orientation = PlaneMesh.FACE_Y
		quad.size = Vector2.ONE * float(AltArrows.SPRITES[kind][1])
		quad.material = mat
		_add_overlay(quad, list, null)
	for tex: Texture2D in icon_xfs:
		var q := QuadMesh.new()
		q.size = Vector2.ONE
		var mat := ShaderMaterial.new()
		mat.shader = IconShader
		mat.render_priority = 11
		mat.set_shader_parameter("icon", tex)
		_add_overlay(q, icon_xfs[tex] as Array, mat)


func _add_overlay(mesh: Mesh, xforms: Array, mat: Material) -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = xforms.size()
	for i in xforms.size():
		mm.set_instance_transform(i, xforms[i] as Transform3D)
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	if mat != null:
		mmi.material_override = mat
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_alt_root.add_child(mmi)


func _recipe_fluid_info(recipe_name: String, ui_model: Variant) -> Array:
	var mask := 0
	var ing_fluids: Array = []
	var prod_fluids: Array = []
	if recipe_name == "" or ui_model == null or not ui_model.has_method("recipe"):
		return [mask, ing_fluids, prod_fluids]
	var rec: Dictionary = ui_model.recipe(recipe_name)
	if rec.is_empty():
		return [mask, ing_fluids, prod_fluids]
	for ing in (rec.get("ingredients", []) as Array):
		if ing is Array and not (ing as Array).is_empty():
			var fname := str(ing[0])
			if world.protos.fluid_colors.has(fname):
				mask |= 1
				ing_fluids.append(fname)
	for prod in (rec.get("products", []) as Array):
		if prod is Array and not (prod as Array).is_empty():
			var fname := str(prod[0])
			if world.protos.fluid_colors.has(fname):
				mask |= 2
				prod_fluids.append(fname)
	return [mask, ing_fluids, prod_fluids]


static func _blueprint_connections(ep_x: Dictionary, dir: int, ing_fluids: Array, prod_fluids: Array, fa: int = -1) -> Array:
	var fb: Variant = ep_x.get("fb")
	if not (fb is Array):
		return []
	var mask := fa if fa >= 0 else ((0 if ing_fluids.is_empty() else 1) | (0 if prod_fluids.is_empty() else 2))
	if mask == 0:
		return []
	var turn := -Wire.direction_yaw(dir)
	var out: Array = []
	var in_i := 0
	var out_i := 0
	for c in (fb as Array):
		if not (c is Array) or (c as Array).size() < 4:
			continue
		var flow := str(c[3])
		if not ((flow == "i" and (mask & 1) != 0) or (flow == "o" and (mask & 2) != 0) or (flow == "b" and mask != 0)):
			continue
		var off := Vector2(float(c[0]), float(c[1])).rotated(turn)
		var way := posmod(int(c[2]) + dir, 16)
		var fname := ""
		if flow == "i":
			if not ing_fluids.is_empty():
				fname = str(ing_fluids[mini(in_i, ing_fluids.size() - 1)])
				in_i += 1
		elif flow == "o":
			if not prod_fluids.is_empty():
				fname = str(prod_fluids[mini(out_i, prod_fluids.size() - 1)])
				out_i += 1
		else:
			if not ing_fluids.is_empty():
				fname = str(ing_fluids[mini(in_i, ing_fluids.size() - 1)])
				in_i += 1
			elif not prod_fluids.is_empty():
				fname = str(prod_fluids[mini(out_i, prod_fluids.size() - 1)])
				out_i += 1
		out.append([off.x, off.y, way, flow, fname])
	return out


static func _mirrored_eprops(ep_x: Dictionary) -> Dictionary:
	var out := ep_x.duplicate()
	if out.get("fb") is Array:
		var fb_out: Array = []
		for c in (out["fb"] as Array):
			if c is Array and (c as Array).size() >= 4:
				fb_out.append([-float(c[0]), float(c[1]), posmod(16 - int(c[2]), 16), str(c[3])])
		out["fb"] = fb_out
	for k: String in ["vp", "ip", "id"]:
		if out.get(k) is Array and (out[k] as Array).size() >= 2:
			var v: Array = out[k]
			out[k] = [-float(v[0]), float(v[1])]
	return out


static func _alt_icons_of(proto_type: String, raw_x: Dictionary) -> Array:
	if AltArrows.CRAFTERS.has(proto_type) or proto_type == "rocket-silo":
		var r := str(raw_x.get("recipe", ""))
		if r != "":
			return [r]
	elif proto_type == "inserter" or proto_type == "loader" or proto_type == "loader-1x1":
		var out: Array = []
		var flts: Variant = raw_x.get("filters")
		if flts is Array:
			for f in (flts as Array):
				var fname := str((f as Dictionary).get("name", "")) if f is Dictionary else str(f)
				if fname != "":
					out.append(fname)
		if out.is_empty() and raw_x.has("filter"):
			var sf: Variant = raw_x["filter"]
			var sname := str((sf as Dictionary).get("name", "")) if sf is Dictionary else str(sf)
			if sname != "":
				out.append(sname)
		if not out.is_empty():
			return out
	elif proto_type == "splitter" or proto_type == "lane-splitter":
		var sf: Variant = raw_x.get("filter")
		var sname := str((sf as Dictionary).get("name", "")) if sf is Dictionary else str(sf)
		if sname != "":
			return [sname]
	elif proto_type == "logistic-container" or proto_type == "mining-drill":
		var sf: Variant = raw_x.get("filter")
		var sname := str((sf as Dictionary).get("name", "")) if sf is Dictionary else str(sf)
		if sname != "":
			return [sname]
		var flts: Variant = raw_x.get("filters")
		if flts is Array:
			for f in (flts as Array):
				var fname := str((f as Dictionary).get("name", "")) if f is Dictionary else str(f)
				if fname != "":
					return [fname]
		if proto_type == "logistic-container" and raw_x.has("request_filters"):
			var rf: Variant = raw_x["request_filters"]
			var names: Array = []
			var seen := {}
			var lists: Array = []
			if rf is Array:
				lists = [rf]
			elif rf is Dictionary:
				var secs: Variant = (rf as Dictionary).get("sections")
				if secs is Array:
					for sec in (secs as Array):
						if sec is Dictionary and (sec as Dictionary).get("active", true) != false:
							var sf2: Variant = (sec as Dictionary).get("filters")
							if sf2 is Array:
								lists.append(sf2)
			for lst: Array in lists:
				for item in lst:
					var iname := str((item as Dictionary).get("name", "")) if item is Dictionary else ""
					if iname != "" and not seen.has(iname):
						seen[iname] = true
						names.append(iname)
						if names.size() >= 4:
							return names
			if not names.is_empty():
				return names
	var ai: Variant = raw_x.get("ai")
	if ai is Array and (ai as Array).size() >= 2:
		var ai_arr := ai as Array
		var first := str(ai_arr[1])
		if first != "":
			var out_ai: Array = [first]
			if ai_arr.size() >= 3 and ai_arr[2] is Array:
				for m in (ai_arr[2] as Array):
					var ms := str(m)
					if ms != "":
						out_ai.append(ms)
			return out_ai
	return []


static func _alt_modules_of(raw_x: Dictionary) -> Array:
	var items: Variant = raw_x.get("items")
	if items == null:
		return []
	var out: Array = []
	if items is Dictionary:
		for name in (items as Dictionary):
			var cnt := int((items as Dictionary)[name])
			for _i in mini(cnt, 32 - out.size()):
				out.append(str(name))
			if out.size() >= 32:
				break
	elif items is Array:
		for entry in (items as Array):
			if not (entry is Dictionary):
				continue
			var id_dict: Variant = (entry as Dictionary).get("id")
			var iname := str((id_dict as Dictionary).get("name", "")) if id_dict is Dictionary else ""
			if iname == "":
				continue
			var cnt := 1
			var inv_wrap: Variant = (entry as Dictionary).get("items")
			if inv_wrap is Dictionary and (inv_wrap as Dictionary).get("in_inventory") is Array:
				cnt = 0
				for slot in ((inv_wrap as Dictionary)["in_inventory"] as Array):
					if slot is Dictionary:
						cnt += int((slot as Dictionary).get("count", 1))
			for _i in mini(cnt, 32 - out.size()):
				out.append(iname)
			if out.size() >= 32:
				break
	return out
