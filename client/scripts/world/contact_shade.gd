extends RefCounted
## Contact shading: the dark rim on the ground round each building's foot that Factorio's sprites
## have painted in (shaders/contact_shade.gdshader has the profile, measured from the sprites). One
## ring per building, drawn as one MultiMesh per chunk beside the chunk's models (chunk_view.gd
## build_entities collects them, apply() fills the chunk's node), multiplied over the ground.
##
## Each ring sits round one of the model's feet: the box of a connected piece of its lowest vertices,
## found on the model loader's worker thread (feet_of(), model_library.gd Load) and kept as META on
## the mesh; a model without them (a mod's picture card has no ring) uses its prototype's box. How strong
## the rim is depends on the type (STYLE_OF): none under rails, trees and anything that moves; a
## light band along belts, pipes and walls (a run of them one ring, joined()); small under poles and
## inserters; faint under chests, as in Factorio; a faint patch under big machines (kept to their
## footprint: PATCH_EDGE); the full rim under the rest, mods' buildings included. A side facing
## another building's rim across a narrow gap is halved (NEIGHBOUR_GAP), so two rims meeting there
## darken it about as much as one would instead of stacking into black.
##
## Settings > Graphics > Contact shading (on in every preset) shows or hides them (set_enabled).
##
## Shaped by the model itself: the rings follow boxes, and a box is dark where the model has no part (owner: "still
## looks broken on many things": dark patches beside a drill's body, a blob off a burner drill's legs, dark ground under
## an underground belt's hood and outside a curve). So each model's contact map is made from its own mesh once, on the
## loader's worker thread (mask_of(), model_library.gd Load): its triangles within MASK_HEIGHT of the ground, seen from
## above, the lower the darker, turned into how far each point is from that contact (a distance field, MASK_SIZE
## texels square over the contact plus MASK_MARGIN). The masks share one atlas (_atlas_put()) and the rings' shader:
## the same profile, speckle, strengths and side halving, drawn over a quad per building (turns and mirrors are its
## transform). Models without one (a mod's picture card) keep the rings. `--contact-shape=box`: the rings for all, as before.

const Switches := preload("res://scripts/switches.gd")
const Visuals := preload("res://scripts/world/visuals.gd")

## Meta on a model's mesh: feet_of()'s feet, [[Rect2 of a foot in model space (x, z), its corners'
## radius], ...] in tiles; [] when it floats.
const META := &"f3d_contact"
## The grid feet are found on (tiles), the most pieces kept apart, and the smallest a foot is drawn.
const FOOT_CELL := 0.25
const MAX_FEET := 8
const MIN_FOOT := 0.12
## Vertices this close to the model's lowest one (tiles) count as its foot.
const FOOT_HEIGHT := 0.05
## A model whose lowest vertex is higher than this doesn't stand on the ground (no rim).
const FLOATING := 0.12
## How far out a ring reaches (tiles): the rim's own end, and the patch's for those with one.
const REACH := 0.27
const PATCH_REACH := 0.55
## The patch fades out this far past its foot (tiles; the shader's patch_reach), and its foot is clamped
## to the building's footprint first. It used to fade over PATCH_REACH past a foot that, on a drill,
## already reaches the tile edge: a dark band a third to half a tile wide all round every drill (owner:
## "a dark border around the drills"), where Factorio's drill sprite has none past its body, only its
## shadow dropped to one side. `--contact-patch=wide`: as before.
const PATCH_EDGE := 0.1
static var wide_patch := Switches.has("--contact-patch=wide")
## The clamp moves the patch alone: the rim stays round the model's real feet. Clamping the whole ring put the
## rim of a machine whose base overhangs its tiles (Wube3DP's electric drill by 0.11 tiles, Vasillo's by 0.08)
## under the model, where none of it shows (owner: "the dark contact shading ... is gone again"). Such a foot
## gets two rings, the rim's on the foot and the patch's on its tiles. `--contact-rim=clamped`: one clamped ring,
## as the drill-border fix first had it.
static var rim_clamped := Switches.has("--contact-rim=clamped")


## Building contact rim mode (`--contact-rim=sscs|mesh|both|off|clamped`).
## Default is `"both"` (keeps Factorio's omnidirectional building foot rims & patches alongside Godot 4.8 SSCS).
## `"sscs"` suppresses the mesh rim pass when Godot 4.8 SSCS is active (`--item-contact`), falling back to `"mesh"` otherwise.
static func rim_mode() -> String:
	var raw := Switches.value("--contact-rim", "").to_lower()
	if raw == "off":
		return "off"
	if raw == "mesh" or raw == "clamped":
		return "mesh"
	if raw == "sscs":
		return "sscs" if Visuals.sscs_active() else "mesh"
	return "both"


## True when building mesh contact rims/masks should be collected and drawn.
static func mesh_rims_active() -> bool:
	var mode := rim_mode()
	return mode == "mesh" or mode == "both"
## Under the foot the rim and patch fade out over this much (tiles; the shader's inner_fade, its `inset`), gone
## before the ring's hole. They were drawn at full darkness from the foot's box in to the hole and cut off there:
## hidden under a solid base, but where a body doesn't fill its feet's box (Wube3DP's drill between its rear legs,
## 0.38 tiles deep, its round foot's corners 1.1 tiles) a dark band with a sharp inner edge lay on the bare ground
## (owner: "a dark rectangular band along its right and bottom edges, past the body"). `--contact-inner=hard`: as before.
const INNER_FADE := 0.05
static var inner_hard := Switches.has("--contact-inner=hard")
## Rims of two buildings closer than this (tiles) halve the sides that face each other.
const NEIGHBOUR_GAP := 2.0 * REACH
## Inner ring ticks along each side: long sides follow the hills in steps of a tile or so.
const TICKS := 8
## On flat ground (no Terrain Elevation field active), mask quads need only 1x1 subdivisions.
const FLAT_TICKS := 1
## --contact-shade-opt=off: disables early fade-out discard and 1x1 flat mask quads.
static var opt_enabled := Switches.on("--contact-shade-opt")
## --contact-shade-nature=off: disables expanded contact shading on trees, plants, rocks, cliffs,
## rail-supports, and spawners (restoring the previous NONE / NO_MASK_NAMES exclusions).
static var nature_enabled := Switches.on("--contact-shade-nature")
## --build-finish-slice=off: always re-upload ContactShade MultiMesh buffers even if unchanged.
static var skip_unchanged := Switches.on("--build-finish-slice")
const SIG_META := &"_cs_sig"

## The belts' rim strength (STYLES).
const BELT_RIM := 0.8
## Pipes' and walls' (STYLES).
const LINE_RIM := 0.6
## [rim strength, patch strength] per type; types not listed get DEFAULT_STYLE, those in NONE none.
const NONE := {"straight-rail": true, "curved-rail-a": true, "curved-rail-b": true,
	"half-diagonal-rail": true, "legacy-straight-rail": true, "legacy-curved-rail": true, "rail-ramp": true,
	"elevated-straight-rail": true, "elevated-curved-rail-a": true, "elevated-curved-rail-b": true,
	"elevated-half-diagonal-rail": true, "rail-support": true, "tree": true, "plant": true, "simple-entity": true,
	"resource": true, "fish": true, "cliff": true, "land-mine": true, "item-entity": true, "corpse": true,
	"character-corpse": true, "rail-remnants": true, "turret": true, "unit": true, "unit-spawner": true,
	"spider-leg": true, "segmented-unit": true, "segment": true, "car": true, "locomotive": true,
	"cargo-wagon": true, "fluid-wagon": true, "artillery-wagon": true, "infinity-cargo-wagon": true,
	"spider-vehicle": true, "character": true, "combat-robot": true, "construction-robot": true,
	"logistic-robot": true, "capture-robot": true, "asteroid": true, "fire": true, "sticker": true,
	"explosion": true, "projectile": true, "space-platform-hub": true,
	"cargo-pod": true, "temporary-container": true}
const STYLES := {
	"container": [0.25, 0.0], "logistic-container": [0.25, 0.0], "infinity-container": [0.25, 0.0],
	"linked-container": [0.25, 0.0],
	"electric-pole": [0.55, 0.0], "inserter": [0.55, 0.0], "lamp": [0.55, 0.0], "rail-signal": [0.55, 0.0],
	"rail-chain-signal": [0.55, 0.0], "power-switch": [0.6, 0.0], "programmable-speaker": [0.55, 0.0],
	"constant-combinator": [0.6, 0.0], "display-panel": [0.4, 0.0], "lightning-attractor": [0.55, 0.0],
	"mining-drill": [1.0, 0.16], "lab": [1.0, 0.16], "radar": [1.0, 0.16],
	# Belts: Factorio's belt sprites have a dark band along their side rails, about 45% dark and 0.06
	# tiles wide on the side away from its sun (measured on the HR transport-belt sheet, 64 px a tile);
	# Zenith's sun casts that side's own shadow, so the band here is lighter and on both sides. A
	# straight run's tiles are joined into one ring (joined()), so its joints don't darken twice.
	"transport-belt": [BELT_RIM, 0.0, true], "underground-belt": [BELT_RIM, 0.0, true],
	"splitter": [BELT_RIM, 0.0, true], "lane-splitter": [BELT_RIM, 0.0, true], "loader": [BELT_RIM, 0.0, true],
	"loader-1x1": [BELT_RIM, 0.0, true], "linked-belt": [BELT_RIM, 0.0, true],
	# Pipes and walls (owner: "pipes never show"): Factorio's pipe and wall sprites are darkened at
	# their foot too; a lighter band, a straight run one ring, so a wall or pipeline doesn't bead.
	"pipe": [LINE_RIM, 0.0, true], "pipe-to-ground": [LINE_RIM, 0.0, true], "heat-pipe": [LINE_RIM, 0.0, true],
	"infinity-pipe": [LINE_RIM, 0.0, true], "wall": [LINE_RIM, 0.0, true], "gate": [LINE_RIM, 0.0, true],
}
## Rings of the styles with a third entry, true, that line up along a run of tiles are one ring; this
## much gap (tiles) still joins them.
const JOIN_SLACK := 0.03
## By name, before the type (a centrifuge is an assembling machine).
const NAME_STYLES := {"centrifuge": [1.0, 0.16], "biolab": [1.0, 0.16], "pumpjack": [1.0, 0.12],
	"oil-refinery": [1.0, 0.12], "nuclear-reactor": [1.0, 0.12]}
## Expanded nature & world-prop contact styles (active when --contact-shade-nature=on;
## when off, these types fall through to NONE and produce no contact rings).
## - tree / plant: tight circular trunk-base contact (TRUNK_TYPES clamps radius to the trunk, never canopy).
## - simple-entity: rocks, boulders, ruins, stromatolites, icebergs (grounded stone base).
## - cliff: piece cliffs (Space Age cliffs and Nauvis pieces with --cliff-wall=off).
## - rail-support: elevated-rail concrete/steel pillars standing on terrain.
## - unit-spawner: static biter/spitter/gleba nests seated on the ground.
const NATURE_STYLES := {
	"tree": [0.55, 0.08],
	"plant": [0.50, 0.08],
	"simple-entity": [0.75, 0.08],
	"cliff": [0.75, 0.10],
	"rail-support": [0.85, 0.10],
	"unit-spawner": [0.70, 0.12],
}
## Types whose contact shade is a compact circular trunk base clamped to trunk radii so wide
## foliage canopies never create huge dark boxes on the ground.
const TRUNK_TYPES := {"tree": true, "plant": true}
const TRUNK_MIN_RADIUS := 0.14
const TRUNK_MAX_RADIUS := 0.36
const TRUNK_WORLD_MAX_RADIUS := 0.48
const TRUNK_CENTER_CLAMP := 0.25
const TRUNK_DEFAULT_RADIUS := 0.22
const DEFAULT_STYLE := [1.0, 0.0]

## Meta on a model's mesh: its contact map, [Rect2 the mask covers (model x, z, tiles), its atlas slot, the slot of
## its joined variant or -1] (commit_mask()).
const MASK_META := &"f3d_contact_mask"
## Texels a side, the tiles past the contact it covers (the rim's end and a little), the distance its 255 means
## (tiles; past it nothing), and how high a part still darkens the ground (tiles over the lowest vertex).
const MASK_SIZE := 64
const MASK_MARGIN := 0.3
const MASK_RANGE := 0.4
const MASK_HEIGHT := 0.25
## A part MASK_HEIGHT * h up darkens as (1 - h)^2 of a part on the ground: its distance is pushed out by
## MASK_FALLOFF * ln(1 / that), the shader's rim falloff, so a raised part's rim is as dark as that.
const MASK_FALLOFF := 0.06
## Masks a row of the atlas, and the most rows (the atlas's height, at most 16384).
const MASK_COLS := 16
const MASK_ROWS_MAX := 256
## Small models (belts, pipes, walls: the joined styles) whose contact reaches within this of a half-tile line
## also get a joined variant: the contact carried on past that line and the mask cut there, so a run's neighbours
## meet in one straight rim instead of each rounding its end (two rims doubled into a bead at every joint).
const JOIN_EDGE := 0.15
const JOIN_MAX := 2.6
## mask_wanted() and join_wanted()'s names.
const NO_MASK_NAMES := ["rail", "tree", "-rock", "-ore", "coal", "cliff", "fish", "remnants", "corpse", "locomotive", "wagon",
	"spidertron", "character", "robot", "-asteroid", "explosion", "decorative"]
const JOIN_NAMES := ["belt", "splitter", "loader", "pipe", "wall", "gate"]
static var box_shape := Switches.has("--contact-shape=box")
static var _atlas: Image
static var _atlas_tex: ImageTexture
static var _atlas_count := 0
static var _atlas_dirty := false
static var _item_flush_pending := false
static var _atlas_resized := false
static var _atlas_slots := {}  # mask bytes -> slot (the same model loaded again shares one)
static var _quad: ArrayMesh
static var _quad_flat: ArrayMesh

const FreeLater := preload("res://scripts/world/free_later.gd")
const SHADER := preload("res://shaders/contact_shade.gdshader")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const AoZoom := preload("res://scripts/world/ao_zoom.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _nat: Object = _init_nat()


static func _init_nat() -> Object:
	if not ClassDB.class_exists(&"ContactShadeNative"):
		NativeLibrary.ensure()
	return ClassDB.instantiate(&"ContactShadeNative") if ClassDB.class_exists(&"ContactShadeNative") else null


static func _native() -> Object:
	if _nat == null and ClassDB.class_exists(&"ContactShadeNative"):
		_nat = ClassDB.instantiate(&"ContactShadeNative")
	return _nat

static var enabled := true
static var _material: ShaderMaterial
static var _ring: ArrayMesh
static var _anchor_on := false
static var _anchor_pos := Vector2(INF, INF)

## Chunks whose rims the shader fades to nothing are hidden (--contact-cull, owner's look choice A2: no
## change in look). Around the character the rims end ANCHOR_GONE tiles from it (the shader's
## anchor_fade_to, its patch 1.4 times further); with the view's camera leading (first person, F6, an
## add-on's camera) they end where a pixel covers PX_GONE tiles of ground, and a pixel is never smaller
## than the camera's distance times its slope per pixel (looking down at it straight; slanted ground and a
## lower render scale make it bigger). A chunk is hidden only past those with CULL_PAD to spare. The chunks with
## rims (registered as apply_prepared makes their node, their ground box kept) are each looked at again only
## once the view has travelled as far as the chunk is from the edge where it would turn (its margin: a chunk's
## nearest ground can't come nearer than the view has moved), kept in buckets by the view's travel (_odo), so a
## chunk far from the edge costs nothing while the view moves and none is ever late by more than a frame's move
## (under CULL_PAD / 2: a bigger jump, or a new kind of view, looks at all of them at once). They cost the vertex
## pass:
## 8 x 8 cells a ring, 0.34 M triangles in view on the laptop's heavy walk frames.
## `--contact-cull=old`: every chunk's rims drawn, as before.
static var cull_on := not Switches.has("--contact-cull=old")
## The shader's anchor fade (material() sets it): rims full to ANCHOR_FADE_FROM tiles from the character,
## gone by ANCHOR_FADE_TO, the patch 1.4 times further.
const ANCHOR_FADE_FROM := 56.0
const ANCHOR_FADE_TO := 96.0
const ANCHOR_GONE := ANCHOR_FADE_TO * 1.4
const PX_GONE := AoZoom.RIM_GONE * 2.0
const CULL_PAD := 8.0
## The view the chunks are judged by: anchored, anchor or camera position, tiles a pixel per tile of
## distance (0 for an orthographic camera: _cull_px is then the pixel's size).
static var _cull_anchor := true
static var _cull_from := Vector2(INF, INF)
static var _cull_slope := 0.0
static var _cull_px := 0.0
## The chunks with rims: instance id -> node, its ground box (x-z, once in the tree) and whether hidden.
static var _cull_nodes := {}
static var _cull_rects := {}
static var _cull_local_aabb := {}
static var _cull_hidden := {}
## Tiles the view has travelled (summed frame moves); the buckets of chunks due a look at a whole tile of it
## (bucket -> ids; an id's own bucket in _due_of, older entries skipped) and the last bucket looked at.
static var _odo := 0.0
static var _due := {}
static var _due_of := {}
static var _due_done := 0
## Chunks hidden now (for tests and the debug line); chunks looked at last frame (tests).
static var culled := 0
static var looked := 0


## A model's feet from its merged surfaces ([keys, arrays, formats] as Load makes them): the
## vertices within FOOT_HEIGHT of its lowest, and the edges between them, marked on a grid of
## FOOT_CELL tiles and split into connected pieces, so a machine's base is one foot and a gantry's
## or a lattice pole's legs are a foot each (a box round all of them drew a rim on the bare ground
## between). Per foot [its x-z box, its corners' radius]: a round foot (a lab's dome, a tank) leaves
## its box's corners bare, and the radius is how far its vertices stay from them (a rounded box's
## corner is 0.414 r from its box's). More than MAX_FEET pieces: one box round them all. [] when the
## model floats. Only vertices a triangle uses count: a skinned model's still body keeps its moving
## part's vertices unused (model_library.gd _split_baked moves only their triangles to `anim_baked`),
## and a burner drill's bit 0.3 below its base made its feet a speck under the bit. Worker-thread safe.
static func feet_of(groups: Array) -> Array:
	var nat := _native()
	return nat.call(&"feet_of", groups) if nat != null else []


## A face counts as facing down for mask_of() when its normal's y is under minus this.
const UNDER := 0.5
## --contact-belt-under=on: a belt surface's underside counts as contact, as before.
static var belt_under := Switches.has("--contact-belt-under=on")


## A model's contact map from its still body's groups and its moving parts' (`parts`, as Load has them: in model
## space, in their rest pose), [] when it floats: [Rect2 covered (model x, z), the mask (MASK_SIZE squared bytes, row
## by row along z: the distance to the contact, 0 on it, 255 at MASK_RANGE or more), the joined variant's bytes or
## empty]. Ground is the still body's lowest vertex a triangle uses (as feet_of(): a burner drill's bit below it is
## on the ground). Triangles are drawn from above with their edges too, so a wall standing upright, flat seen from
## above, still counts. Worker-thread safe.
static func mask_of(groups: Array, parts: Array = [], joins := true) -> Array:
	var nat := _native()
	return nat.call(&"mask_of", groups, parts, joins, belt_under) if nat != null else []


## Rebuilds the rocket-silo contact mask from ground-level triangles only (y >= 0) outside the launch
## hole, and clears all texels inside `hole_spec.z + 0.12` so pit walls and contact shading never bleed
## into the open launch shaft.
static func silo_mask_of(mesh: ArrayMesh, hole_spec: Vector3) -> Array:
	if mesh == null:
		return []
	var nat := _native()
	return nat.call(&"silo_mask_of", mesh, hole_spec) if nat != null else []


## Ground-level outer foot box for the rocket silo (`--contact-shape=box` fallback), ignoring pit walls.
static func silo_feet_of(mesh: ArrayMesh, hole_spec: Vector3) -> Array:
	if mesh == null:
		return []
	var nat := _native()
	return nat.call(&"silo_feet_of", mesh, hole_spec) if nat != null else []


## Whether a model file gets a contact map at all: not those whose types never have contact shading (NONE: rails,
## trees, ores, vehicles...), by name, as the loader knows only that. With --contact-shade-nature=on, rocks,
## cliffs, and rail-supports get shape-hugging contact masks (trees/plants keep compact circular trunk rings
## instead of 64x64 canopy masks). One missed costs only load time; one wrongly skipped keeps the ring round its feet.
static func mask_wanted(file: String) -> bool:
	for k: String in NO_MASK_NAMES:
		if not file.contains(k):
			continue
		if k == "rail" and (file.contains("rail-signal") or file.contains("rail-chain-signal")
				or (nature_enabled and file.contains("rail-support"))):
			continue
		if nature_enabled and (k == "-rock" or k == "cliff"):
			continue
		return false
	return true


## Re-reads --contact-shade-nature from Switches (for tests toggling CLI args at runtime).
static func refresh_nature_switch() -> bool:
	nature_enabled = Switches.on("--contact-shade-nature")
	return nature_enabled


## Whether it may be a joined style's (STYLES' third entry: belts, pipes, walls): those get the joined variant.
static func join_wanted(file: String) -> bool:
	for k: String in JOIN_NAMES:
		if file.contains(k):
			return true
	return false


## The mask's bytes from the texels' weights: each texel's distance (tiles) to the contact, a raised part's pushed
## out by MASK_FALLOFF * ln(1 / its weight), by passing each texel's nearest seed on to its neighbours (a sweep
## each way). `cuts` {side (0 -x, 1 +x, 2 -z, 3 +z): the line in texels}: the weights next to the line carried on
## past it first, and everything past it none after.
static func _distances(w_in: PackedFloat32Array, n: int, cell: Vector2, cuts: Dictionary) -> PackedByteArray:
	var nat := _native()
	return nat.call(&"distances", w_in, n, cell, cuts) if nat != null else PackedByteArray()


## Puts a model's mask (mask_of()) in the atlas, on the main thread: [its Rect2, its slot, the joined variant's slot
## or -1] for MASK_META; [] when the atlas is full.
static func commit_mask(mask: Array) -> Array:
	var slot := _atlas_put(mask[1])
	if slot < 0:
		return []
	var joined_bytes: PackedByteArray = mask[2]
	return [mask[0], slot, _atlas_put(joined_bytes) if not joined_bytes.is_empty() else -1]


static func _atlas_put(bytes: PackedByteArray) -> int:
	if _atlas_slots.has(bytes):
		return _atlas_slots[bytes]
	var slot := _atlas_count
	var rows := slot / MASK_COLS + 1
	if rows > MASK_ROWS_MAX:
		return -1
	if _atlas == null or rows * MASK_SIZE > _atlas.get_height():
		var grown := Image.create_empty(MASK_COLS * MASK_SIZE, mini(maxi(rows * 2, 4), MASK_ROWS_MAX) * MASK_SIZE, false, Image.FORMAT_R8)
		grown.fill(Color.WHITE)
		if _atlas != null:
			grown.blit_rect(_atlas, Rect2i(Vector2i.ZERO, _atlas.get_size()), Vector2i.ZERO)
		_atlas = grown
		_atlas_resized = true
	var img := Image.create_from_data(MASK_SIZE, MASK_SIZE, false, Image.FORMAT_R8, bytes)
	_atlas.blit_rect(img, Rect2i(0, 0, MASK_SIZE, MASK_SIZE), Vector2i((slot % MASK_COLS) * MASK_SIZE, (slot / MASK_COLS) * MASK_SIZE))
	_atlas_count += 1
	_atlas_slots[bytes] = slot
	_atlas_dirty = true
	return slot


## Belt models share the building distance atlas. They can load without any building
## being drawn, so coalesce their uploads at the end of the model setup frame.
static func item_texture() -> ImageTexture:
	if _atlas_tex == null:
		_atlas_tex = ImageTexture.new()
	if _atlas_dirty and not _item_flush_pending:
		_item_flush_pending = true
		_flush_atlas.call_deferred()
	return _atlas_tex


## The atlas sent to the shader when masks were added since (apply(), before it draws).
static func _flush_atlas() -> void:
	_item_flush_pending = false
	if not _atlas_dirty:
		return
	_atlas_dirty = false
	if _atlas == null or _atlas.is_empty():
		return
	# Duplicate before upload so later blit_rect() calls on _atlas never race with a separate render thread.
	var upload_img := _atlas.duplicate() as Image
	if upload_img == null or upload_img.is_empty():
		return
	if _atlas_tex == null or _atlas_resized:
		# Keep the texture object referenced by already dressed belt batches on growth.
		if _atlas_tex == null:
			_atlas_tex = ImageTexture.new()
		_atlas_tex.set_image(upload_img)
		material().set_shader_parameter("mask_atlas", _atlas_tex)
		_atlas_resized = false
	else:
		_atlas_tex.update(upload_img)


## The bytes in the atlas's memory (masks and the image), for the cost probe.
static func atlas_bytes() -> int:
	return _atlas.get_data_size() if _atlas != null else 0


static func atlas_count() -> int:
	return _atlas_count


## [rim, patch] for an entity, or [] for none.
static func style_for(proto_name: String, proto_type: String) -> Array:
	if NAME_STYLES.has(proto_name):
		return NAME_STYLES[proto_name]
	if nature_enabled and NATURE_STYLES.has(proto_type):
		return NATURE_STYLES[proto_type]
	if NONE.has(proto_type):
		return []
	return STYLES.get(proto_type, DEFAULT_STYLE)


## Compact model-space trunk footprint Vector3(cx, cz, radius) for tree/plant types, clamped tight
## to the trunk base so wide canopies or far-flung root tips never produce huge dark boxes.
static func _trunk_model_footprint(mesh: Mesh, box_min: Vector2, box_max: Vector2) -> Vector3:
	var has_rect := false
	var raw := Rect2()
	if mesh != null and mesh.has_meta(META):
		var feet: Array = mesh.get_meta(META)
		var near_limit := TRUNK_MAX_RADIUS * 2.5
		var best_dist := INF
		var closest := Rect2()
		var has_closest := false
		for foot_v in feet:
			if not (foot_v is Array) or (foot_v as Array).is_empty():
				continue
			var r: Rect2 = (foot_v as Array)[0]
			var rc := r.get_center()
			var d := rc.length()
			if d <= near_limit:
				raw = raw.merge(r) if has_rect else r
				has_rect = true
			elif d < best_dist:
				best_dist = d
				closest = r
				has_closest = true
		if not has_rect and has_closest:
			raw = closest
			has_rect = true
	if not has_rect:
		var sz := box_max - box_min
		if sz.x > 0.001 or sz.y > 0.001:
			raw = Rect2(box_min, sz)
			has_rect = true
	if not has_rect:
		return Vector3(0.0, 0.0, TRUNK_DEFAULT_RADIUS)
	var c := raw.get_center()
	var cx := clampf(c.x, -TRUNK_CENTER_CLAMP, TRUNK_CENTER_CLAMP)
	var cz := clampf(c.y, -TRUNK_CENTER_CLAMP, TRUNK_CENTER_CLAMP)
	var mr := clampf(0.25 * (raw.size.x + raw.size.y), TRUNK_MIN_RADIUS, TRUNK_MAX_RADIUS)
	return Vector3(cx, cz, mr)


## Places a circular trunk-base contact ring for a tree/plant at `xform`, scaled by XZ basis length
## and clamped to TRUNK_WORLD_MAX_RADIUS regardless of yaw or canopy AABB.
static func _collect_trunk(out: Array, mesh: Mesh, xform: Transform3D, box_min: Vector2, box_max: Vector2, style: Array) -> void:
	var fp := _trunk_model_footprint(mesh, box_min, box_max)
	var wc := xform * Vector3(fp.x, 0.0, fp.y)
	var b := xform.basis
	var sx := Vector2(b.x.x, b.x.z).length()
	var sz := Vector2(b.z.x, b.z.z).length()
	var sc := 0.5 * (sx + sz)
	if sc <= 1e-4:
		sc = 1.0
	var wr := clampf(fp.z * sc, TRUNK_MIN_RADIUS, TRUNK_WORLD_MAX_RADIUS)
	out.append([wc.x, wc.z, wr, wr, float(style[0]), float(style[1]), wr, false])


## Compact origin-space contact template for ChunkBuildNative::collect_rows (--tree-shape for trees
## and rocks): [] when no contact shade applies, else:
##   [1, mcx, mcz, mr, rim, patch]                              (circular clamped trunk ring)
##   [2, region: Rect2, slot: int, rim, patch, joins: bool]     (shape-hugging contact mask)
##   [3, [[r: Rect2, corner, rim, patch, joins], ...]]          (pre-clamped model feet)
##   [4, box_min: Vector2, box_max: Vector2, rim, patch, joins] (prototype box fallback)
static func tree_template(proto_name: String, proto_type: String, mesh: Mesh,
		box_min: Vector2, box_max: Vector2, footprint := Vector2.ZERO) -> Array:
	var style := style_for(proto_name, proto_type)
	if style.is_empty():
		return []
	if TRUNK_TYPES.has(proto_type):
		var fp := _trunk_model_footprint(mesh, box_min, box_max)
		return [1, fp.x, fp.y, fp.z, float(style[0]), float(style[1])]
	if not box_shape and mesh != null and mesh.has_meta(MASK_META):
		var m: Array = mesh.get_meta(MASK_META)
		if not m.is_empty():
			var joins := style.size() > 2 and bool(style[2]) and int(m[2]) >= 0
			return [2, m[0], int(m[2]) if joins else int(m[1]), float(style[0]), float(style[1]), joins]
	var style_joins := style.size() > 2 and bool(style[2])
	if mesh == null or not mesh.has_meta(META):
		return [4, box_min, box_max, float(style[0]), float(style[1]), style_joins]
	var tiles := Rect2(-footprint * 0.5, footprint)
	var clamped := not wide_patch and float(style[1]) > 0.0 and footprint.x > 0.0 and footprint.y > 0.0
	var feet_entries: Array = []
	for foot: Array in mesh.get_meta(META):
		var r: Rect2 = foot[0]
		var cr := float(foot[1])
		if clamped:
			var kept := r.intersection(tiles) if r.intersects(tiles) else Rect2(r.get_center().clamp(tiles.position, tiles.end), Vector2.ZERO)
			if not rim_clamped and not kept.is_equal_approx(r):
				feet_entries.append([r, cr, float(style[0]), 0.0, false])
				feet_entries.append([kept, cr, 0.0, float(style[1]), false])
				continue
			r = kept
		feet_entries.append([r, cr, float(style[0]), float(style[1]), style_joins])
	return [3, feet_entries]


## Adds the rings of an entity drawn with `mesh` at `xform` to `out` ([centre x, centre z, half x,
## half z, rim, patch, corner radius] each, world-aligned), when its type has one: one per foot
## (feet_of(), the mesh's META), or its prototype's box (`box_min`/`box_max`, tiles round its
## position) for a model without them. A type with a patch has its feet clamped to `footprint` (its
## tiles, in model space round its position; zero: not clamped), so the patch stays on them.
static func collect(out: Array, proto_name: String, proto_type: String, mesh: Mesh, xform: Transform3D,
		box_min: Vector2, box_max: Vector2, footprint := Vector2.ZERO) -> void:
	if not mesh_rims_active():
		return
	var style := style_for(proto_name, proto_type)
	if style.is_empty():
		return
	if TRUNK_TYPES.has(proto_type):
		_collect_trunk(out, mesh, xform, box_min, box_max, style)
		return
	if not box_shape and mesh != null and mesh.has_meta(MASK_META):
		var m: Array = mesh.get_meta(MASK_META)
		if not m.is_empty():
			var joins := style.size() > 2 and bool(style[2]) and int(m[2]) >= 0
			if m.size() > 3:  # a flipped building's (mirrored_models.gd): its model's own mask, laid mirrored
				xform = xform * Transform3D(Basis.from_scale(Vector3(-1.0, 1.0, 1.0)), Vector3.ZERO)
			_add_mask(out, m[0], int(m[2]) if joins else int(m[1]), xform, style, joins)
			return
	if mesh == null or not mesh.has_meta(META):
		var at := Vector2(xform.origin.x, xform.origin.z)
		_add(out, Rect2(at + box_min, box_max - box_min), 0.08, style)
		return
	var tiles := Rect2(-footprint * 0.5, footprint)
	var clamped := not wide_patch and float(style[1]) > 0.0 and footprint.x > 0.0 and footprint.y > 0.0
	for foot: Array in mesh.get_meta(META):
		var r: Rect2 = foot[0]
		if clamped:
			var kept := r.intersection(tiles) if r.intersects(tiles) else Rect2(r.get_center().clamp(tiles.position, tiles.end), Vector2.ZERO)
			if not rim_clamped and not kept.is_equal_approx(r):
				# The rim round the real foot, the patch on the tiles (rim_clamped).
				_add(out, _placed(r, xform), float(foot[1]), [style[0], 0.0])
				_add(out, _placed(kept, xform), float(foot[1]), [0.0, style[1]])
				continue
			r = kept
		_add(out, _placed(r, xform), float(foot[1]), style)


## A building's mask (MASK_META's `region`, atlas `slot`) placed by `xform` (flattened: its turn and mirror, no
## tilt or height): [the contact's world-aligned box (centre x, z, half x, z) for _sides(), rim, patch, 0, not joined,
## the quad's Transform3D (from -1..1 to the region), the slot, whether it is a joined variant].
static func _add_mask(out: Array, region: Rect2, slot: int, xform: Transform3D, style: Array, joins := false) -> void:
	var b := xform.basis
	var flat := Transform3D(Basis(Vector3(b.x.x, 0.0, b.x.z), Vector3.UP, Vector3(b.z.x, 0.0, b.z.z)), Vector3(xform.origin.x, 0.0, xform.origin.z))
	var c := region.get_center()
	var quad := flat * Transform3D(Basis.from_scale(Vector3(region.size.x * 0.5, 1.0, region.size.y * 0.5)), Vector3(c.x, 0.0, c.y))
	var inner := _placed(region.grow(-MASK_MARGIN), flat)
	var ic := inner.get_center()
	out.append([ic.x, ic.y, inner.size.x * 0.5, inner.size.y * 0.5, float(style[0]), float(style[1]), 0.0, false, quad, slot, joins])


## A foot's box (model space x, z) placed as the model is, world-aligned: its corners turned and moved
## (quarter turns keep it a box).
static func _placed(r: Rect2, xform: Transform3D) -> Rect2:
	var lo := Vector2.INF
	var hi := -Vector2.INF
	for c in [r.position, Vector2(r.end.x, r.position.y), Vector2(r.position.x, r.end.y), r.end]:
		var w := xform * Vector3(c.x, 0.0, c.y)
		lo = lo.min(Vector2(w.x, w.z))
		hi = hi.max(Vector2(w.x, w.z))
	return Rect2(lo, hi - lo)


static func _add(out: Array, r: Rect2, corner: float, style: Array) -> void:
	# A foot thinner than this (a pole's lone vertex) gets a small square round it instead.
	r = r.grow_individual(maxf(0.0, (MIN_FOOT - r.size.x) * 0.5), maxf(0.0, (MIN_FOOT - r.size.y) * 0.5),
		maxf(0.0, (MIN_FOOT - r.size.x) * 0.5), maxf(0.0, (MIN_FOOT - r.size.y) * 0.5))
	var c := r.get_center()
	out.append([c.x, c.y, r.size.x * 0.5, r.size.y * 0.5, float(style[0]), float(style[1]), minf(corner, minf(r.size.x, r.size.y) * 0.5),
		style.size() > 2 and bool(style[2])])


## Joins rings that run on from one another (belts: JOINS in their style) into one per straight run:
## the same width across, the same strength, touching or overlapping along the run. Each tile's own
## ring stacked two rims at every joint, a dark bead a tile apart along every belt.
static func joined(rings: Array) -> Array:
	var nat := _native()
	return nat.call(&"joined", rings) if nat != null else rings


class Prepared:
	var empty := true
	var box_count := 0
	var box_buf := PackedFloat32Array()
	var box_aabb := AABB()
	var mask_count := 0
	var mask_buf := PackedFloat32Array()
	var mask_aabb := AABB()


## Computes joined rings, side halving, MultiMesh buffers, and world AABBs (safe on worker threads).
static func prepare(rings: Array, patch_reach := -1.0) -> Prepared:
	var p := Prepared.new()
	if rings.is_empty():
		return p
	if patch_reach < 0.0:
		patch_reach = patch_ring_reach()
	var nat := _native()
	if nat == null:
		return p
	var res: Dictionary = nat.call(&"prepare", rings, patch_reach)
	p.empty = bool(res.get("empty", true))
	p.box_count = int(res.get("box_count", 0))
	p.box_buf = res.get("box_buf", PackedFloat32Array())
	p.box_aabb = res.get("box_aabb", AABB())
	p.mask_count = int(res.get("mask_count", 0))
	p.mask_buf = res.get("mask_buf", PackedFloat32Array())
	p.mask_aabb = res.get("mask_aabb", AABB())
	return p


static var use_buffer := Switches.on("--chunk-mm-worker")


static func _nonempty_aabb(bounds: AABB) -> AABB:
	return AABB(bounds.position, bounds.size.max(Vector3(0.01, 0.01, 0.01)))


static func _fill_unpacked(mm: MultiMesh, count: int, buf: PackedFloat32Array) -> void:
	for i in count:
		var off := i * 20
		var b := Basis(
			Vector3(buf[off], buf[off + 4], buf[off + 8]),
			Vector3(buf[off + 1], buf[off + 5], buf[off + 9]),
			Vector3(buf[off + 2], buf[off + 6], buf[off + 10])
		)
		mm.set_instance_transform(i, Transform3D(b, Vector3(buf[off + 3], buf[off + 7], buf[off + 11])))
		mm.set_instance_color(i, Color(buf[off + 12], buf[off + 13], buf[off + 14], buf[off + 15]))
		mm.set_instance_custom_data(i, Color(buf[off + 16], buf[off + 17], buf[off + 18], buf[off + 19]))


static func _buf_sig(count: int, aabb: AABB, buf: PackedFloat32Array) -> Array:
	return [count, aabb, buf.size(), hash(buf)]


## Installs pre-packed Prepared buffers onto the chunk's ContactShade and ContactMasks MultiMeshes.
static func apply_prepared(parent: Node3D, node: MultiMeshInstance3D, p: Prepared) -> MultiMeshInstance3D:
	if not mesh_rims_active() or p == null or p.empty:
		if node != null:
			FreeLater.node(node)
		return null
	if node == null:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.use_custom_data = true
		mm.mesh = ring_mesh()
		node = MultiMeshInstance3D.new()
		node.name = "ContactShade"
		node.multimesh = mm
		node.material_override = material()
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		node.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
		parent.add_child(node)
	var mask_node := node.get_node_or_null("ContactMasks") as MultiMeshInstance3D
	if p.mask_count == 0:
		if mask_node != null:
			mask_node.queue_free()
	else:
		_flush_atlas()
		if mask_node == null:
			var made := MultiMesh.new()
			made.transform_format = MultiMesh.TRANSFORM_3D
			made.use_colors = true
			made.use_custom_data = true
			made.mesh = quad_mesh()
			mask_node = MultiMeshInstance3D.new()
			mask_node.name = "ContactMasks"
			mask_node.multimesh = made
			mask_node.material_override = material()
			mask_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mask_node.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
			node.add_child(mask_node)
		var mmm := mask_node.multimesh
		var qm := quad_mesh()
		if mmm.mesh != qm:
			mmm.mesh = qm
			mask_node.remove_meta(SIG_META)
		var mask_sig: Array = _buf_sig(p.mask_count, p.mask_aabb, p.mask_buf) if skip_unchanged else []
		var mask_same := skip_unchanged and mmm.instance_count == p.mask_count and (mask_node.get_meta(SIG_META, []) as Array) == mask_sig
		if not mask_same:
			if mmm.instance_count != p.mask_count:
				mmm.instance_count = p.mask_count
			if use_buffer:
				mmm.custom_aabb = _nonempty_aabb(p.mask_aabb)
				mmm.buffer = p.mask_buf
			else:
				if mmm.custom_aabb != AABB():
					mmm.custom_aabb = AABB()
				_fill_unpacked(mmm, p.mask_count, p.mask_buf)
			if skip_unchanged:
				mask_node.set_meta(SIG_META, mask_sig)
		mask_node.custom_aabb = _nonempty_aabb(p.mask_aabb) if skip_unchanged else p.mask_aabb
		GroundHeight.cull_box(mask_node, mask_node.custom_aabb)
	var mm := node.multimesh
	var box_sig: Array = _buf_sig(p.box_count, p.box_aabb, p.box_buf) if skip_unchanged else []
	var box_same := skip_unchanged and mm.instance_count == p.box_count and (node.get_meta(SIG_META, []) as Array) == box_sig
	if not box_same:
		if mm.instance_count != p.box_count:
			mm.instance_count = p.box_count
		if p.box_count > 0:
			if use_buffer:
				mm.custom_aabb = _nonempty_aabb(p.box_aabb)
				mm.buffer = p.box_buf
			else:
				if mm.custom_aabb != AABB():
					mm.custom_aabb = AABB()
				_fill_unpacked(mm, p.box_count, p.box_buf)
		if skip_unchanged:
			node.set_meta(SIG_META, box_sig)
	var node_aabb: AABB = _nonempty_aabb(p.box_aabb if p.box_count > 0 else p.mask_aabb) if skip_unchanged else p.box_aabb
	node.custom_aabb = node_aabb
	GroundHeight.cull_box(node, node_aabb)
	var combined_aabb: Variant = null
	if skip_unchanged:
		combined_aabb = _nonempty_aabb(p.box_aabb.merge(p.mask_aabb)) if (p.box_count > 0 and p.mask_count > 0) else node_aabb
	if cull_on:
		_register(node, combined_aabb)
		_cull_one(node.get_instance_id())
	else:
		node.visible = enabled and mesh_rims_active()
	return node


## Fills (or makes, or frees) the chunk's ring MultiMesh from what collect() gathered. Returns the
## node to keep (null when there are none).
static func apply(parent: Node3D, node: MultiMeshInstance3D, rings: Array) -> MultiMeshInstance3D:
	return apply_prepared(parent, node, prepare(rings, patch_ring_reach()))


## Each ring's rim strength per side (east, west, south, north as r, g, b, a): its style's, halved
## on a side another ring's rectangle faces within NEIGHBOUR_GAP (found through a grid of tiles).
static func _sides(rings: Array) -> Array[Color]:
	var out: Array[Color] = []
	var nat := _native()
	if nat == null:
		return out
	var arr: Array = nat.call(&"sides", rings)
	out.resize(arr.size())
	for i in arr.size():
		out[i] = arr[i] as Color
	return out


## The ring every building shares: an 11 x 11 grid of which only the outer band is drawn. Its
## vertices' x and z say where along the inner rectangle (-1 to 1, the shader scales them to the
## building), UV says which are on the outer edge (-1 or 1; 0 inside).
static func ring_mesh() -> ArrayMesh:
	if _ring != null:
		return _ring
	var cols: Array = []  # [inner place, outer flag]
	cols.append([-1.0, -1.0])
	for k in TICKS + 1:
		cols.append([-1.0 + 2.0 * float(k) / float(TICKS), 0.0])
	cols.append([1.0, 1.0])
	var n := cols.size()
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	for zi in n:
		for xi in n:
			verts.append(Vector3(cols[xi][0], 0.0, cols[zi][0]))
			uvs.append(Vector2(cols[xi][1], cols[zi][1]))
	var idx := PackedInt32Array()
	for zi in n - 1:
		for xi in n - 1:
			if xi != 0 and xi != n - 2 and zi != 0 and zi != n - 2:
				continue  # under the building
			var a := zi * n + xi
			idx.append_array([a, a + 1, a + n, a + 1, a + n + 1, a + n])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = idx
	_ring = ArrayMesh.new()
	_ring.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return _ring


## The quad a mask is drawn on: -1 to 1 in x and z, in a grid so it follows the hills (1x1 on flat ground).
static func quad_mesh() -> ArrayMesh:
	var ticks := FLAT_TICKS if (opt_enabled and not GroundHeight._on) else TICKS
	var cached := _quad_flat if ticks == FLAT_TICKS else _quad
	if cached != null:
		return cached
	var n := ticks + 1
	var verts := PackedVector3Array()
	for zi in n:
		for xi in n:
			verts.append(Vector3(-1.0 + 2.0 * float(xi) / float(ticks), 0.0, -1.0 + 2.0 * float(zi) / float(ticks)))
	var idx := PackedInt32Array()
	for zi in ticks:
		for xi in ticks:
			var a := zi * n + xi
			idx.append_array([a, a + 1, a + n, a + 1, a + n + 1, a + n])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_INDEX] = idx
	var made := ArrayMesh.new()
	made.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	if ticks == FLAT_TICKS:
		_quad_flat = made
	else:
		_quad = made
	return made


## How far out a ring with a patch reaches: the rim's own reach, PATCH_REACH under --contact-patch=wide.
static func patch_ring_reach() -> float:
	return PATCH_REACH if wide_patch else maxf(REACH, PATCH_EDGE)


static func material() -> ShaderMaterial:
	if _material == null:
		_material = ShaderMaterial.new()
		_material.shader = SHADER
		# Faded by how close the view is, by ao_zoom.gd's thresholds (the one place for them).
		_material.set_shader_parameter("fade_from", AoZoom.RIM_FULL)
		_material.set_shader_parameter("fade_to", AoZoom.RIM_GONE)
		_material.set_shader_parameter("use_anchor", _anchor_on)
		_material.set_shader_parameter("anchor_fade_from", ANCHOR_FADE_FROM)
		_material.set_shader_parameter("anchor_fade_to", ANCHOR_FADE_TO)
		if _anchor_pos.x < INF:
			_material.set_shader_parameter("anchor_xz", _anchor_pos)
		_material.set_shader_parameter("ring_reach", REACH)
		_material.set_shader_parameter("ring_patch_reach", patch_ring_reach())
		_material.set_shader_parameter("patch_reach", PATCH_REACH - 0.05 if wide_patch else PATCH_EDGE)
		_material.set_shader_parameter("inner_fade", 0.0 if inner_hard else INNER_FADE)
		_material.set_shader_parameter("early_discard", opt_enabled)
		_material.set_shader_parameter("mask_cell", float(MASK_SIZE))
		_material.set_shader_parameter("mask_cols", float(MASK_COLS))
		_material.set_shader_parameter("mask_range", MASK_RANGE)
		_material.set_shader_parameter("mask_margin", MASK_MARGIN)
		if _atlas_tex != null:
			_material.set_shader_parameter("mask_atlas", _atlas_tex)
		# After the decoratives (-128 to -2: grass at a building's foot darkens too), before ghosts,
		# smoke and icons.
		_material.render_priority = -1
	return _material


## Anchors building contact rims around the character (`active = true`) or restores view-pixel fade.
static func update_anchor(pos: Vector2, active: bool) -> void:
	if active == _anchor_on and (not active or pos.distance_squared_to(_anchor_pos) <= 0.0625):
		return
	_anchor_on = active
	_anchor_pos = pos
	if _material != null:
		_material.set_shader_parameter("use_anchor", active)
		if active:
			_material.set_shader_parameter("anchor_xz", pos)


## Settings > Graphics > Contact shading: shows or hides every chunk's rings (chunk views: `chunks`).
static func set_enabled(on: bool, chunks: Array) -> void:
	enabled = on
	var mesh_on := mesh_rims_active()
	for cv in chunks:
		var node = cv.get("contact_node")
		if node is MultiMeshInstance3D and is_instance_valid(node):
			(node as MultiMeshInstance3D).visible = on and mesh_on and not is_far(node)



## The view the rims are faded by: `cam` (null: no camera) and the window's height in pixels. Anchored (the
## character's view, update_anchor) the anchor; else the camera's.
static func set_cull_view(cam: Camera3D, screen_h: float) -> void:
	_cull_anchor = _anchor_on
	if _anchor_on:
		_cull_from = _anchor_pos
		return
	if cam == null or screen_h <= 0.0 or not cam.is_inside_tree():
		_cull_from = Vector2(INF, INF)
		return
	var at := cam.global_position
	_cull_from = Vector2(at.x, at.z)
	if cam.projection == Camera3D.PROJECTION_ORTHOGONAL:
		_cull_slope = 0.0
		_cull_px = cam.size / screen_h
	else:
		# Keep height: fov is the vertical angle; keep width makes the pixels of a tall window smaller.
		_cull_slope = 2.0 * tan(deg_to_rad(cam.fov) * 0.5) / screen_h
		_cull_px = 0.0


## A chunk's rims node made or refilled (apply_prepared): looked at from now on, its box worked out again.
static func _register(node: MultiMeshInstance3D, local_aabb: Variant = null) -> void:
	var id := node.get_instance_id()
	_cull_nodes[id] = node
	_cull_rects.erase(id)
	if local_aabb is AABB:
		_cull_local_aabb[id] = local_aabb
	else:
		_cull_local_aabb.erase(id)


## The node's ground box (x-z), kept; null before it is in the tree.
static func _rect_of(node: MultiMeshInstance3D, id: int) -> Variant:
	var r: Variant = _cull_rects.get(id)
	if r != null:
		return r
	if not node.is_inside_tree():
		return null
	var box: AABB
	if skip_unchanged and _cull_local_aabb.has(id):
		box = node.global_transform * (_cull_local_aabb[id] as AABB)
	else:
		box = node.global_transform * node.get_aabb()
		var mask := node.get_node_or_null("ContactMasks") as MultiMeshInstance3D
		if mask != null:
			box = box.merge(mask.global_transform * mask.get_aabb())
	r = Rect2(box.position.x, box.position.z, box.size.x, box.size.z)
	_cull_rects[id] = r
	return r


## Whether the shader draws nothing of the rims in ground box `r` from the view (false with no view).
static func _far_rect(r: Rect2) -> bool:
	if _cull_from.x == INF:
		return false
	var near := Vector2(clampf(_cull_from.x, r.position.x, r.end.x), clampf(_cull_from.y, r.position.y, r.end.y))
	var d := near.distance_to(_cull_from)
	if _cull_anchor:
		return d > ANCHOR_GONE + CULL_PAD
	if _cull_slope <= 0.0:
		return _cull_px > PX_GONE * 1.25
	# Ground no nearer than d: its pixels no smaller than d * slope.
	return (d - CULL_PAD) * _cull_slope > PX_GONE


## Tiles the view can travel before ground box `r` could turn (hidden <-> shown): its distance from the edge
## _far_rect turns at, which its nearest ground can't cross sooner. INF when only a new view turns it
## (orthographic: one pixel size for all; no view).
static func _margin(r: Rect2) -> float:
	if _cull_from.x == INF or (not _cull_anchor and _cull_slope <= 0.0):
		return INF
	var near := Vector2(clampf(_cull_from.x, r.position.x, r.end.x), clampf(_cull_from.y, r.position.y, r.end.y))
	var edge := ANCHOR_GONE + CULL_PAD if _cull_anchor else PX_GONE / _cull_slope + CULL_PAD
	return absf(near.distance_to(_cull_from) - edge)


## Puts a chunk in the bucket of the travel at which it is looked at again (`margin` tiles on; never a
## bucket already passed).
static func _schedule(id: int, margin: float) -> void:
	if margin == INF:
		_due_of.erase(id)
		return
	var b := maxi(int(floorf(_odo + margin)), _due_done + 1)
	if int(_due_of.get(id, -1)) == b:
		return
	_due_of[id] = b
	if _due.has(b):
		(_due[b] as Array).append(id)
	else:
		_due[b] = [id]


## Whether the shader draws nothing of this chunk's rims from the view (false with --contact-cull=old,
## no view yet, or a node not in the tree).
static func is_far(node: MultiMeshInstance3D) -> bool:
	if not cull_on or node == null or _cull_from.x == INF:
		return false
	var r: Variant = _rect_of(node, node.get_instance_id())
	return r != null and _far_rect(r)


## Shows or hides one registered chunk by the view; false when it is gone (dropped).
static func _cull_one(id: int) -> bool:
	var node = _cull_nodes.get(id)
	if node == null or not is_instance_valid(node):
		_cull_nodes.erase(id)
		_cull_rects.erase(id)
		_cull_local_aabb.erase(id)
		_due_of.erase(id)
		if _cull_hidden.has(id):
			_cull_hidden.erase(id)
			culled -= 1
		return false
	looked += 1
	var mmi := node as MultiMeshInstance3D
	var r: Variant = _rect_of(mmi, id)
	var far := r != null and _far_rect(r)
	_schedule(id, _margin(r) if r != null else 0.0)  # (not in the tree yet: the next tile's bucket)
	if far != _cull_hidden.has(id):
		if far:
			_cull_hidden[id] = true
			culled += 1
		else:
			_cull_hidden.erase(id)
			culled -= 1
	var show := enabled and mesh_rims_active() and not far
	if mmi.visible != show:
		mmi.visible = show
	return true


## Each frame (main.gd): the view's move added to its travel, and the chunks whose bucket that travel has
## reached looked at, each hidden where the shader fades its rims out and shown again where not, and put in
## the bucket of its next look (_schedule); none while the view stands. A jump of CULL_PAD / 2 in a frame or
## a new kind of view (anchor or camera, a new pixel size) looks at all of them now, as does `force`.
## `screen_h`: the rendered lines (main.gd passes the window's times the render scale when that is over 1:
## smaller pixels draw the rims further out; under 1 the window's, whose pixels are smaller than the rendered
## ones, so the cull stays on the safe side).
static func cull_chunks(cam: Camera3D, screen_h: float, force := false) -> void:
	looked = 0
	if not cull_on:
		return
	var was_anchor := _cull_anchor
	var was_from := _cull_from
	var was_slope := _cull_slope
	var was_px := _cull_px
	set_cull_view(cam, screen_h)
	var step := was_from.distance_to(_cull_from) if was_from.x != INF and _cull_from.x != INF else 0.0
	var all := force or was_anchor != _cull_anchor or (was_from.x == INF) != (_cull_from.x == INF) \
		or not is_equal_approx(was_slope, _cull_slope) or not is_equal_approx(was_px, _cull_px) \
		or step >= CULL_PAD * 0.5
	_odo += step
	if all:
		_due.clear()
		_due_of.clear()
		_due_done = int(floorf(_odo))
		for id in _cull_nodes.keys():
			_cull_one(id)
		return
	var upto := int(floorf(_odo))
	while _due_done < upto:
		_due_done += 1
		var ids: Variant = _due.get(_due_done)
		if ids == null:
			continue
		_due.erase(_due_done)
		for id in ids:
			if int(_due_of.get(id, -1)) == _due_done:
				_due_of.erase(id)
				_cull_one(id)
