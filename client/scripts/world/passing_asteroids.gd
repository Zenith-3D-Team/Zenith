extends Node3D
## Asteroids passing a travelling space platform, as pictures only: nothing here can be hit, aimed at,
## collected or hovered (plain MultiMeshes, no records, no colliders), and Factorio knows nothing of it.
## Factorio itself draws rocks behind and in front of a platform (its space dust layers); these are
## Zenith's, in depth:
##   far lanes  on the deck's plane, FAR_NEAR to FAR_WIDE tiles outside its west and east edges. Real
##              asteroids stay within 48 tiles of the deck, so these can't be taken for one. Solid.
##   below      BELOW_NEAR to BELOW_FAR under the deck, see-through (`opacity`).
##   above      ABOVE_NEAR to ABOVE_FAR over it, see-through, fewer: they pass before the camera.
## They live in a box round the platform (never the camera: walking doesn't drag them along) and move
## from its north end to its south end at the pace Factorio's own drift past it (pace_of), all at the same, so the
## depth alone gives the parallax. At both ends a rock's size goes to nothing, where it goes round and may
## come back as another kind: the mix follows the route (PLACES). C++ packs each layer's buffers
## (EnvironmentNative.rkt_pack_passing). Stopped, paused or without a destination, they shrink away over
## SHOW_TIME and nothing is worked out or drawn.
## Off: Settings > Graphics > Passing asteroids, or --space-asteroids=off.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const MaterialRows := preload("res://scripts/world/material_rows.gd")
const Looks := preload("res://scripts/world/looks.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const AlphaShader := preload("res://shaders/factorio_material_alpha.gdshader")
const DepthShader := preload("res://shaders/rock_depth.gdshader")

## How fast space goes by at a speed, measured in Factorio 2.1.28 (a still asteroid chunk past platforms
## held at 10 to 300 km/s, within 0.02 tiles a second): its space_platform_relative_speed_factor, 0.035
## tiles a tick, times log2(1 + km a tick). 2.1 tiles/s at 60 km/s, 4.4 at 200, 6.2 at 400.
const PACE := 0.035 * 60.0
const COUNTS: Array[int] = [70, 60, 24]  # far lanes, below, above
const FAR := 0
const BELOW := 1
const ABOVE := 2
const FAR_NEAR := 56.0      # Factorio's asteroids come in up to 48 tiles outside the deck
const FAR_WIDE := 130.0
const EDGE_SLACK := 8.0     # how far the drawn edge may trail a deck that grew (FAR_NEAR - 48)
const BELOW_NEAR := 10.0
const BELOW_FAR := 60.0
const ABOVE_NEAR := 14.0
const ABOVE_FAR := 45.0
const SPREAD := 60.0        # how far past the deck's sides those above and below reach
const OPACITY := 0.4        # over black space 0.65 still looked solid
const TOLD := 7  # numbers a rock in a menu backdrop's file (told())
## The box: at least LENGTH long, and PAST beyond each end of the deck; rocks shrink over FADE at its ends.
const LENGTH := 360.0
const PAST := 140.0
const FADE := 24.0
const SHOW_TIME := 2.0
const SPEED_EASE := 2.0     # per second, towards the last `sp` (which comes once a second)
const EDGE_EASE := 0.8
const SPIN := 0.25          # radians a second, about
const HALF_WIDTH := 24.0    # of a deck not known yet
const DECK_WAIT := 3.0      # seconds the deck's tiles are waited for
const DECK_COMES := 1.0     # and, once some came, for the rest of them
const DECK_EVERY := 0.5     # seconds between looks at which chunks changed
const MIN_SPEED := 0.5      # km/s: slower is standing still
const SILENT_MSEC := 1500   # no word from Factorio for this long: it is paused, and so are the rocks
## Closer to the camera than [0] a rock isn't drawn, from [1] on it has its full size (a layer each).
const NEAR: Array[Vector2] = [Vector2(3.0, 10.0), Vector2(3.0, 10.0), Vector2(14.0, 34.0)]
const KINDS: Array[String] = ["metallic", "carbonic", "oxide", "promethium"]
const SIZES: Array[String] = ["small", "medium", "big", "huge"]
const RADII: Array[float] = [1.0, 1.8, 2.9, 5.9]
const BIGGEST: Array[int] = [3, 3, 2]  # a layer's: none of the huge ones between the camera and the deck
## What drifts about each place: [the KINDS' shares, the SIZES' shares]. Zenith's own rough picture of
## Factorio's asteroid spawns: metal near Nauvis and Vulcanus, carbon near Gleba, ice at Aquilo, bigger
## rocks further out, promethium only beyond the solar system's edge.
const PLACES := {
	"nauvis": [[0.5, 0.35, 0.15, 0.0], [0.75, 0.25, 0.0, 0.0]],
	"vulcanus": [[0.65, 0.22, 0.13, 0.0], [0.45, 0.55, 0.0, 0.0]],
	"gleba": [[0.25, 0.6, 0.15, 0.0], [0.45, 0.55, 0.0, 0.0]],
	"fulgora": [[0.5, 0.38, 0.12, 0.0], [0.45, 0.55, 0.0, 0.0]],
	"aquilo": [[0.05, 0.1, 0.85, 0.0], [0.25, 0.3, 0.45, 0.0]],
	"solar-system-edge": [[0.3, 0.5, 0.2, 0.0], [0.2, 0.2, 0.25, 0.35]],
	"shattered-planet": [[0.12, 0.08, 0.1, 0.7], [0.1, 0.15, 0.25, 0.5]],
}
const ELSEWHERE := [[1.0, 1.0, 1.0, 0.0], [0.5, 0.35, 0.15, 0.0]]

## One of the three layers: its rocks, an entry each, and a node for every model they use.
class Layer extends RefCounted:
	var which := FAR
	var rock_seed := 0
	var pos := PackedVector3Array()     # x from the edge (far lanes) or the middle, y, and z along the box
	var size := PackedFloat32Array()
	var phase := PackedFloat32Array()   # its spin's start, and its axis
	var lap := PackedInt32Array()       # how often it has gone round
	var model := PackedInt32Array()     # a kind and a size (model_name)
	var slot := PackedInt32Array()      # its place in `nodes`, -1 while its model isn't read
	var models: Array[String] = []
	var nodes: Array[MultiMeshInstance3D] = []
	var caps := PackedInt32Array()      # the nodes' instance counts
	var whole: Array[Mesh] = []         # the nodes' models, and the level of detail each is drawn at (0: whole)
	var levels := PackedInt32Array()
	var packed := []                    # this frame's rkt_pack_passing: [.., a buffer for each node]
	var waiting := false                # some model isn't read yet
	var opacity := 1.0


static var enabled := Switches.on("--space-asteroids")
## --space-asteroid-levels=off: every rock whole however far, as before 0.3.4. Else a node's rocks are drawn at the level
## of detail (model_lods.gd) its nearest one may have, by the same measure as a building's (world.gd _update_lods).
static var levels_on := Switches.on("--space-asteroid-levels")
const LEVELS_EVERY := 0.25  # seconds between looks
## The lighting debug menu's sliders: how many rocks (1: COUNTS), and how solid those above and below are.
static var amount := 1.0
static var opacity := OPACITY
static var _told := false

var world: Node = null            # world.gd: its chunks' tiles are the deck

var shown := 0.0                  # 0 hidden, 1 all there
var at_once := false              # they stand there and pass at full speed from the first frame (the menu's backdrop)
var lighter := 1.0                # how much more a level may be off than a building's (the menu's backdrop: more; 0: all whole)
var stood: Variant = null         # how they are to stand when they are first built (told()), for the menu's backdrop
var speed := 0.0                  # tiles a second, eased
var distance := 0.0               # tiles travelled, within the box's length
var length := LENGTH
var centre := Vector2.ZERO
var deck := Rect2()               # the deck's tiles, no area while unknown
var west := 0.0                   # the edges the far lanes are laid from, easing after `deck`
var east := 0.0
var layers: Array[Layer] = []

var _native: Variant = null
var _platform := 0
var _spin := 0.0
var _waited := 0.0
var _deck_wait := 0.0
var _levels_wait := 0.0
var _chunk_decks := {}            # chunk -> [its content_rev, its deck's Rect2i (tiles), its view's instance id]
var _built_amount := 1.0
var _built_layout := 0             # ModelLibrary.layout_generation: other model packs, other rocks
var _mix: Array = ELSEWHERE
var _mix_of: Array = []


func reset() -> void:
	_clear()
	shown = 0.0
	speed = 0.0
	_spin = 0.0
	deck = Rect2()
	_platform = 0
	_waited = 0.0
	_deck_wait = 0.0
	_chunk_decks.clear()


## Each frame: `rec` is the shown platform's record (`plat`), {} on a planet. `still`: Factorio is paused.
func update(rec: Dictionary, delta: float, still := false) -> void:
	var wanted := enabled and travelling(rec) and amount > 0.0 and bool(Settings.get_value("graphics", "passing_asteroids"))
	if not wanted and layers.is_empty():
		return
	if wanted and int(rec.get("i", 0)) != _platform:
		reset()
		_platform = int(rec.get("i", 0))
	if wanted:
		_look_at_deck(delta)
		if layers.is_empty():
			_waited += delta
			if _waited < (0.0 if at_once else (DECK_COMES if deck.has_area() else DECK_WAIT)) or not _ensure_native():
				return
			_build(rec)
			if at_once:
				shown = 1.0
				speed = pace_of(float(rec.get("sp", 0.0)))
		elif not is_equal_approx(_built_amount, amount) or _built_layout != ModelLibrary.layout_generation:
			if at_once:
				stood = told()  # (a model pack that is ready late: the backdrop's rocks stay where they are)
			_clear()
			_build(rec)
		_set_mix(rec)
	var fits := _fits()
	shown = move_toward(shown, 1.0 if wanted and fits else 0.0, delta / SHOW_TIME)
	if shown <= 0.0 and not (wanted and fits):
		_clear()  # built again next frame, if still wanted, for the deck as it is now
		return
	var goal := pace_of(float(rec.get("sp", 0.0))) if wanted else speed
	speed = lerpf(speed, goal, 1.0 - exp(-delta * SPEED_EASE))
	if still:
		delta = 0.0
	_ease_edges(delta)
	_step(delta)


## Whether the platform is on its way somewhere (either way along its route).
static func travelling(rec: Dictionary) -> bool:
	return rec.get("to") != null and str(rec.get("to")) != "" and int(rec.get("pa", 0)) == 0 \
		and absf(float(rec.get("sp", 0.0))) >= MIN_SPEED


## Tiles a second that things at rest in space pass the platform at `sp` km/s; negative backwards.
static func pace_of(sp: float) -> float:
	return signf(sp) * PACE * log(1.0 + absf(sp) / 60.0) / log(2.0)


func _ensure_native() -> bool:
	if _native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"EnvironmentNative") \
			and ClassDB.class_has_method(&"EnvironmentNative", &"rkt_pack_passing"):
		_native = ClassDB.instantiate(&"EnvironmentNative")
	if _native == null and not _told:
		_told = true
		print("[passing-asteroids] not drawn: the native library has no rkt_pack_passing")
	return _native != null


func _clear() -> void:
	for layer in layers:
		for mmi in layer.nodes:
			mmi.queue_free()
	layers.clear()


# --- the deck ---------------------------------------------------------------------------------

## The deck's bounds, from the tiles of the chunks held (all that isn't empty space). A chunk is looked
## at again only when its tiles or entities changed; one that has gone keeps what it had, as its deck is
## still there.
func _look_at_deck(delta: float) -> void:
	_deck_wait -= delta
	if _deck_wait > 0.0 or world == null or not _ensure_native():
		return
	_deck_wait = DECK_EVERY
	var kinds: PackedByteArray = world.protos.tile_is_water
	if kinds.is_empty():
		return
	var changed := false
	for c: Vector2i in world.chunks:
		var cv: Variant = world.chunks[c]
		var ids: PackedInt32Array = cv.tile_ids
		var known: Array = _chunk_decks.get(c, [])
		# (A chunk sent again is another view, whose count starts afresh.)
		if ids.is_empty() or (not known.is_empty() and int(known[0]) == int(cv.content_rev)
				and int(known[2]) == int(cv.get_instance_id())):
			continue
		var side := roundi(sqrt(ids.size()))
		var part: Rect2i = _native.rkt_deck_rect(ids, kinds, side)
		part.position += c * side
		_chunk_decks[c] = [int(cv.content_rev), part, cv.get_instance_id()]
		changed = true
	if not changed:
		return
	var all := Rect2i()
	for entry: Array in _chunk_decks.values():
		var part: Rect2i = entry[1]
		if part.has_area():
			all = all.merge(part) if all.has_area() else part
	deck = Rect2(all)


## The deck's bounds, or a guess round the hub (which stands at the middle of its surface).
func deck_or_guess() -> Rect2:
	return deck if deck.has_area() else Rect2(-HALF_WIDTH, -HALF_WIDTH, HALF_WIDTH * 2.0, HALF_WIDTH * 2.0)


## Whether the box still reaches past both ends of the deck: it grows by being laid out anew, unseen.
func _fits() -> bool:
	var d := deck_or_guess()
	return d.position.y >= centre.y - length * 0.5 + PAST * 0.5 and d.end.y <= centre.y + length * 0.5 - PAST * 0.5


## The far lanes follow the deck's sides smoothly, never closer than Factorio's own asteroids reach.
func _ease_edges(delta: float) -> void:
	var d := deck_or_guess()
	var k := 1.0 - exp(-delta * EDGE_EASE) if shown > 0.25 else 1.0
	west = minf(lerpf(west, d.position.x, k), d.position.x + EDGE_SLACK)
	east = maxf(lerpf(east, d.end.x, k), d.end.x - EDGE_SLACK)


# --- the rocks --------------------------------------------------------------------------------

func _build(rec: Dictionary) -> void:
	var d := deck_or_guess()
	centre = d.get_center()
	length = maxf(LENGTH, d.size.y + PAST * 2.0)
	west = d.position.x
	east = d.end.x
	var sp := float(rec.get("sp", 0.0))
	speed = pace_of(sp)
	# Where it is on its route says where the rocks are: the same after a trip to another surface.
	var gone := float(rec.get("d", 0)) / 1000.0 * float(rec.get("len", 0)) * absf(speed / sp)
	distance = fposmod(gone, length)
	_built_amount = amount
	_built_layout = ModelLibrary.layout_generation
	_set_mix(rec)
	var stands := _stand()
	for which in COUNTS.size():
		var layer := Layer.new()
		layer.which = which
		layer.rock_seed = hash([_platform, which])
		layer.opacity = opacity
		layers.append(layer)
		var count := roundi(COUNTS[which] * amount)
		layer.pos.resize(count)
		layer.size.resize(count)
		layer.phase.resize(count)
		layer.lap.resize(count)
		layer.model.resize(count)
		layer.slot.resize(count)
		for i in count:
			if not stands.is_empty():
				_put(layer, i, stands[which])
				continue
			_pick(layer, i)  # (its place along, which its lap follows from)
			layer.lap[i] = floori((layer.pos[i].z + gone) / length)
			_pick(layer, i)
		_group(layer)


## How the rocks stand now ({}: none are drawn), for a menu backdrop's file. Each as it is: what it was made of has changed
## since on the way (_mix, the deck).
func told() -> Dictionary:
	if layers.is_empty():
		return {}
	return {"at": distance, "spin": _spin, "length": length, "middle": [centre.x, centre.y], "sides": [west, east],
		"rocks": layers.map(_told_layer)}


## A layer's rocks, TOLD numbers each.
func _told_layer(layer: Layer) -> Array:
	var out: Array = []
	for i in layer.pos.size():
		var p := layer.pos[i]
		out.append_array([layer.lap[i], snappedf(p.x, 0.001), snappedf(p.y, 0.001), snappedf(p.z, 0.001), snappedf(layer.size[i], 0.001),
			snappedf(layer.phase[i], 0.00001), layer.model[i]])
	return out


func _put(layer: Layer, i: int, told_layer: Array) -> void:
	var at := i * TOLD
	layer.lap[i] = int(told_layer[at])
	layer.pos[i] = Vector3(float(told_layer[at + 1]), float(told_layer[at + 2]), float(told_layer[at + 3]))
	layer.size[i] = float(told_layer[at + 4])
	layer.phase[i] = float(told_layer[at + 5])
	layer.model[i] = clampi(int(told_layer[at + 6]), 0, KINDS.size() * SIZES.size() - 1)


## Takes `stood`, once: the box and how far along it they are. Returns each layer's rocks, [] when it doesn't fit this Zenith's.
func _stand() -> Array:
	var was: Variant = stood
	stood = null
	if not was is Dictionary or not was.get("rocks") is Array or not was.get("middle") is Array or not was.get("sides") is Array:
		return []
	var rocks: Array = was["rocks"]
	if rocks.size() != COUNTS.size() or was["middle"].size() != 2 or was["sides"].size() != 2 or float(was.get("length", 0.0)) < LENGTH:
		return []
	for which in COUNTS.size():
		if not rocks[which] is Array or rocks[which].size() != roundi(COUNTS[which] * amount) * TOLD:
			return []
	length = float(was["length"])
	centre = Vector2(float(was["middle"][0]), float(was["middle"][1]))
	west = float(was["sides"][0])
	east = float(was["sides"][1])
	distance = fposmod(float(was.get("at", 0.0)), length)
	_spin = float(was.get("spin", 0.0))
	return rocks


## Rock `i` as it comes round: its place across, its kind and its size, all from the platform's seed. Its
## place along stays, or it would jump.
func _pick(layer: Layer, i: int) -> void:
	var fixed := RandomNumberGenerator.new()
	fixed.seed = hash([layer.rock_seed, i])
	var rng := RandomNumberGenerator.new()
	rng.seed = hash([layer.rock_seed, i, layer.lap[i]])
	var size := mini(_choose(_mix[1], rng.randf()), BIGGEST[layer.which])
	var scale_now := rng.randf_range(0.8, 1.25)
	var room := RADII[size] * scale_now  # the whole rock stays on its side of the layer's near limit
	# Spread evenly along, a little off the beat; the lanes' two sides alternate.
	var z := (i + fixed.randf()) * length / layer.pos.size()
	var x := rng.randf_range(-1.0, 1.0) * (deck_or_guess().size.x * 0.5 + SPREAD)
	var y := 0.6
	if layer.which == FAR:
		x = lerpf(FAR_NEAR + room, FAR_WIDE, pow(rng.randf(), 1.3)) * (1.0 if i % 2 == 0 else -1.0)
	elif layer.which == BELOW:
		y = -lerpf(BELOW_NEAR + room, BELOW_FAR, rng.randf())
	else:
		y = lerpf(ABOVE_NEAR + room, ABOVE_FAR, rng.randf())
	layer.pos[i] = Vector3(x, y, z)
	layer.size[i] = scale_now
	layer.phase[i] = rng.randf() * TAU
	layer.model[i] = _choose(_mix[0], rng.randf()) * SIZES.size() + size


static func _choose(shares: Array, at: float) -> int:
	var total := 0.0
	for s: float in shares:
		total += s
	at *= total
	for k in shares.size():
		at -= float(shares[k])
		if at < 0.0:
			return k
	return 0


## What is about at this point of the route: its two ends' rocks, blended by how far along it is.
func _set_mix(rec: Dictionary) -> void:
	var to := str(rec.get("to", ""))
	var from := str(rec.get("from")) if rec.get("from") != null and str(rec.get("from")) != "" else to
	var key := [from, to, int(rec.get("d", 0)) / 50]
	if key == _mix_of:
		return
	_mix_of = key
	_mix = mix_for(from, to, clampf(float(rec.get("d", 0)) / 1000.0, 0.0, 1.0))


static func mix_for(from: String, to: String, along: float) -> Array:
	var a: Array = PLACES.get(from, ELSEWHERE)
	var b: Array = PLACES.get(to, ELSEWHERE)
	var out: Array = [[], []]
	for part in 2:
		var ta := 0.0
		var tb := 0.0
		for k in 4:
			ta += float(a[part][k])
			tb += float(b[part][k])
		for k in 4:
			out[part].append(lerpf(float(a[part][k]) / ta, float(b[part][k]) / tb, along))
	return out


## Puts each rock with the others of its model: a MultiMesh each. A rock whose model isn't read yet waits.
func _group(layer: Layer) -> void:
	var counts := PackedInt32Array()
	counts.resize(layer.models.size())
	layer.waiting = false
	for i in layer.model.size():
		var file := model_name(layer.model[i])
		var slot := layer.models.find(file)
		if slot < 0:
			var is_read := ModelLibrary.ready(file)
			var mesh: Mesh = ModelLibrary.mesh_for(file) if is_read else null
			if mesh == null:
				layer.waiting = layer.waiting or not is_read  # (read, but no mesh: it has none to wait for)
				layer.slot[i] = -1
				continue
			slot = layer.models.size()
			layer.models.append(file)
			layer.nodes.append(_instance(mesh, layer.which))
			layer.whole.append(mesh)
			layer.levels.append(0)
			if levels_on and lighter > 0.0:
				ModelLods.proxy_for(mesh)  # (asks for its levels)
			_levels_wait = 0.0
			counts.append(0)
		layer.slot[i] = slot
		counts[slot] += 1
	layer.caps.resize(counts.size())
	for slot in counts.size():
		var mm := layer.nodes[slot].multimesh
		if mm.instance_count < counts[slot]:
			mm.instance_count = ceili(counts[slot] / 8.0) * 8
		mm.visible_instance_count = counts[slot]
		layer.nodes[slot].visible = counts[slot] > 0
		layer.caps[slot] = mm.instance_count


static func model_name(model: int) -> String:
	return "%s-%s-asteroid" % [SIZES[model % SIZES.size()], KINDS[floori(model / float(SIZES.size()))]]


func _instance(mesh: Mesh, which: int) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	var reach := length + FAR_WIDE + deck_or_guess().size.x
	mm.custom_aabb = AABB(Vector3(centre.x - reach, -BELOW_FAR - 10.0, centre.y - reach),
		Vector3(reach * 2.0, BELOW_FAR + ABOVE_FAR + 20.0, reach * 2.0))
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	# The model shader's weathering is seeded by where a thing stands: these move, so theirs is given.
	mmi.set_instance_shader_parameter("f3d_seed_at", Vector3(17.0, 1.0, 29.0))
	if which != FAR:
		mmi.material_override = _see_through(mesh, which)
	add_child(mmi)
	return mmi


## The model's own material, see-through (a model of several materials takes its first one's). Its depth
## goes first, so a rock hides its own far side. Those below come before every other see-through thing
## (all of it is nearer), those above after.
func _see_through(mesh: Mesh, which: int) -> Material:
	var own := mesh.surface_get_material(0)
	var out: Material
	if own is ShaderMaterial:
		out = MaterialRows.edit_all(own, func(m: ShaderMaterial) -> void:
			var colour: Variant = m.get_shader_parameter("albedo")
			m.set_shader_parameter("albedo", Color(colour if colour is Color else Color.WHITE, opacity)))
		(out as ShaderMaterial).shader = Looks.shader_for(AlphaShader)
	else:
		var plain: BaseMaterial3D = own.duplicate() if own is BaseMaterial3D else StandardMaterial3D.new()
		plain.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		plain.albedo_color.a = opacity
		out = plain
	var depth := ShaderMaterial.new()
	depth.shader = DepthShader
	# After the looks' screen passes (-128 to -101, looks.gd), which draw the solid scene over all there is;
	# above, after smoke and plumes but under the labels (10).
	depth.render_priority = -99 if which == BELOW else 7
	out.render_priority = depth.render_priority + 1
	out.next_pass = depth
	return out


## Each node's level of detail: what Settings' Level of detail allows at its nearest rock.
func _pick_levels(cam: Camera3D) -> void:
	var lines := ModelLods.counted_lines(get_viewport().get_visible_rect().size.y)
	var flat := cam.projection == Camera3D.PROJECTION_ORTHOGONAL
	var pixel := cam.size / lines if flat else 2.0 * tan(deg_to_rad(cam.fov * 0.5)) / lines
	for layer in layers:
		for slot in layer.nodes.size():
			var mmi := layer.nodes[slot]
			var made := ModelLods.levels(layer.whole[slot])
			if not mmi.visible or made.is_empty():
				continue
			var allowed := 0.0
			if not ModelLods.full_detail:
				allowed = lighter * ModelLods.lod_threshold * pixel * (1.0 if flat else _nearest(layer.packed[slot + 1], mmi, cam.global_position))
			var level := ModelLods.level_for(made, layer.levels[slot], allowed)
			if level != layer.levels[slot]:
				layer.levels[slot] = level
				_swap_mesh(mmi.multimesh, layer.whole[slot] if level == 0 else made[level - 1][0], layer.packed[slot + 1])


## Another mesh for a MultiMesh filled from `buffer`: into a new one, which gets the buffer again. Swapped while it holds
## one, Godot reads it back from the card to work out its bounds and the processor waits for a whole frame (chunk_view.gd
## _switch_level): a 35 ms frame every second or so in the menu on a GTX 1070.
static func _swap_mesh(mm: MultiMesh, mesh: Mesh, buffer: PackedFloat32Array) -> void:
	var n := mm.instance_count
	var shown_now := mm.visible_instance_count
	mm.instance_count = 0
	mm.mesh = mesh
	mm.instance_count = n
	mm.visible_instance_count = shown_now
	mm.buffer = buffer


## How far the nearest rock of a packed buffer that is drawn (not shrunk away) is from `eye`, in its model's own tiles.
static func _nearest(buffer: PackedFloat32Array, mmi: MultiMeshInstance3D, eye: Vector3) -> float:
	var near := INF
	for i in mmi.multimesh.visible_instance_count:
		var at := i * 12
		var grown := Vector3(buffer[at], buffer[at + 4], buffer[at + 8]).length()
		if grown > 0.01:
			near = minf(near, Vector3(buffer[at + 3], buffer[at + 7], buffer[at + 11]).distance_to(eye) / maxf(grown, 1.0))
	return near if is_finite(near) else 0.0


func _step(delta: float) -> void:
	var last := distance
	var next := last + speed * delta
	_spin += delta * SPIN
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var eye := cam.global_position if cam != null else Vector3(0.0, 1e6, 0.0)
	for layer in layers:
		if layer.waiting:
			_group(layer)
		var lanes := layer.which == FAR
		var near := NEAR[layer.which]
		var params := PackedFloat64Array([next, last, length, FADE, west if lanes else centre.x, east if lanes else centre.x,
			centre.y, near.x, near.y, smoothstep(0.0, 1.0, shown), _spin])
		var out: Array = _native.rkt_pack_passing(layer.pos, layer.size, layer.phase, layer.slot, layer.caps, params, eye)
		var wrapped: PackedInt32Array = out[0]
		if not wrapped.is_empty():  # some went round: they come back as others, in this same frame
			for i in wrapped:
				layer.lap[i] += 1 if next > last else -1
				_pick(layer, i)
			_group(layer)
			params[1] = next
			out = _native.rkt_pack_passing(layer.pos, layer.size, layer.phase, layer.slot, layer.caps, params, eye)
		layer.packed = out
		var restyle := not lanes and layer.opacity != opacity
		layer.opacity = opacity
		for slot in layer.nodes.size():
			var mmi := layer.nodes[slot]
			if mmi.visible:
				mmi.multimesh.buffer = out[slot + 1]
			if restyle:
				mmi.material_override = _see_through(mmi.multimesh.mesh, layer.which)
	distance = fposmod(next, length)
	_levels_wait -= delta
	if _levels_wait <= 0.0 and cam != null and levels_on and lighter > 0.0:
		_levels_wait = LEVELS_EVERY
		_pick_levels(cam)
