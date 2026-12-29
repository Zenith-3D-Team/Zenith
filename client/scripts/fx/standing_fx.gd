extends Node3D
## What stands there and moves without working, as Factorio's prototypes say (`stateless_visualisation`): the bubbling
## pool and thin dark smoke of a free oil field, a geyser's yellow gas, brine's and a vent's steam, chimneys' smoke,
## flames on burnt trees and beside lava. Nothing drew any of it, on any planet. Also a mod machine's fire and smoke
## while it works (`wk`: its working_visualisations, a flare stack's flame), which no other effect of Zenith's covers;
## `--mod-effects=off`: none of those.
##
## The bridge lists the effects (`smk`, world/smoke_store.gd); the pictures are the player's own Factorio's. Which cards
## stand where is laid out by StandingFxNative, a chunk at a time and only when it changed; how they move is all in
## standing_fx.gdshader. A layer of an effect is one MultiMesh, made when the first one comes near.
## Not here: lights without a picture (Gleba's glowing trees), acceleration (nothing of Factorio's own has any),
## adjust_animation_speed_by_base_scale, an entity's own variation (its place picks one), and decoratives that are
## nothing but such a picture (Aquilo's floating icebergs: smoke_data.lua DECORATIVE_PICTURES).

const SmokeStore := preload("res://scripts/world/smoke_store.gd")
const SceneLight := preload("res://scripts/fx/scene_light.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const FxPictures := preload("res://scripts/fx/fx_pictures.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const Switches := preload("res://scripts/switches.gd")
const RecordScan := preload("res://scripts/world/record_scan.gd")
const SHADER := preload("res://shaders/standing_fx.gdshader")

const REACH := 112.0  # tiles
const LOOK_EVERY := 0.5  # s between looks at which chunks are near
const BUDGET_USEC := 400  # a frame, at most
const LET_GO := 60000  # ms after which a group with nothing near lets its picture go: another planet's, above all
const CHUNK := 32
## An effect on the ground of a field hides under what is built on it (draw_stateless_visualisation_under_building).
const COVERS := {"mining-drill": true}
static var mod_effects := Switches.value("--mod-effects") != "off"


## One layer of one effect: what the shader needs to know of it.
class Group:
	var anim: SmokeStore.Anim
	var params := {}
	var order := 0  # over the ones before it: what lies, then an effect's layers as the prototype lists them
	var node: MultiMeshInstance3D = null
	var material: ShaderMaterial = null
	var missing := false
	var kept := 0.0  # a full group's cards are whole this far (tiles) round `kept_at`; 0: it isn't full
	var kept_at := Vector2.ZERO
	var empty_since := -1  # ms; -1: it has cards
	var told := {}  # what its shader was last told of what is the same for all


## Reads a picture on a job thread and hands it to the graphics card, once however many groups use it; `image` and `texture`
## are its own until the task is done.
class Load extends RefCounted:
	var path := ""
	var task := -1
	var image: Image = null
	var texture: ImageTexture = null  # null: to be made on the main thread

	func run() -> void:
		image = ModFiles.load_image(path)
		if image != null:
			if image.is_compressed():
				image.decompress()
			FxPictures.whole(image)
			image.generate_mipmaps()
			image = FxPictures.packed(image)
			texture = FxPictures.texture(image)


var _nat: Object = null
var _store: SmokeStore = null
var _version := -1
var _groups: Array[Group] = []
var _loads := {}  # file -> Load
var _textures := {}  # file -> ImageTexture
var _entity_kinds := {}  # proto id -> kind
var _entity_ids := PackedInt32Array()  # those protos, and what covers them (_covers)
var _covers := {}  # proto id -> true
var _hidden_kinds := {}  # kind -> true: not under a building
var _mouth_kinds := {}  # kind -> true: comes out of the model's top
var _work_kinds := {}  # proto id -> kind: a mod machine whose fire and smoke shows while it works
var _work_ids := PackedInt32Array()
var _work_recs := {}  # chunk -> its such machines' records
var _work_on := {}  # chunk -> one byte each: working when it was laid out
var _decor_ids := PackedInt32Array()
var _decor_kinds := PackedInt32Array()
var _unsure := {}  # chunks laid out before a model whose top matters was read
var _generation := -1  # ModelLibrary.generation the tops are from
var _have := {}  # chunk -> the decoratives' list it was laid out with (null: none yet)
var _queue: Array[Vector2i] = []
var _queued := {}
var _wired: Object = null
var _since := LOOK_EVERY
var _focus := Vector2.ZERO
var _box_at := Vector2.INF  # where the nodes' boxes stand (_set_materials)
var _now := 0.0


## Switched off (fx.gd hides it and steps it no more): what is queued waits, and asks for no share of the frame's budget.
func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and not visible:
		FrameBudget.effects(&"standing", 0)


func _exit_tree() -> void:
	FrameBudget.effects(&"standing", 0)
	_unwire()
	_drop_loads()


func _drop_loads() -> void:
	for file: String in _loads:
		JobPool.let_go((_loads[file] as Load).task)
	_loads.clear()


## Forgets every chunk: another surface, or the effects switched off.
func clear() -> void:
	_have.clear()
	_unsure.clear()
	_queue.clear()
	_queued.clear()
	_work_recs.clear()
	_work_on.clear()
	FrameBudget.effects(&"standing", 0)
	_since = LOOK_EVERY
	if _nat != null:
		_nat.call("clear_chunks")
		_pack()


func count() -> int:
	var n := 0
	for g in _groups:
		if g.node != null:
			n += g.node.multimesh.visible_instance_count
	return n


func step(world: Object, decoratives: Node, focus: Vector2, delta: float) -> void:
	var protos: ProtoDB = world.get("protos") if world != null else null
	var store: SmokeStore = protos.smoke if protos != null else null
	if store == null or not SmokeStore.enabled or not store.ready or store.visuals.is_empty() or not _ensure_native():
		if _version >= 0:
			_forget()
		return
	if store != _store or store.version != _version:
		_forget()
		_store = store
		_version = store.version
		_take_effects(protos)
	_wire(world)
	if not MomentHold.on:
		_now = fmod(_now + maxf(delta, 0.0), 36000.0)
	var t0 := Time.get_ticks_usec()
	_since += delta
	if _since >= LOOK_EVERY:
		_since = 0.0
		_look_at_work(world)
		_look(world, decoratives, focus)
		_let_go(Time.get_ticks_msec())
	var allow := mini(FrameBudget.effects(&"standing", _queue.size()), BUDGET_USEC)
	if allow > 0:
		var t1 := Time.get_ticks_usec()
		while not _queue.is_empty():
			var c: Vector2i = _queue.pop_front()
			_queued.erase(c)
			_lay(world, decoratives, protos, c)
			if Time.get_ticks_usec() - t1 >= allow:
				break
		FrameBudget.effects_spent(&"standing", Time.get_ticks_usec() - t1, _queue.size())
	_take_pictures()
	_focus = focus
	_nat.call("set_focus", focus.x, focus.y)
	_pack()
	_set_materials(focus)
	if Probing.on:
		Probing.add("fx_standing", t0)


func _ensure_native() -> bool:
	if _nat == null and NativeLibrary.ensure() and ClassDB.class_exists(&"StandingFxNative"):
		_nat = ClassDB.instantiate(&"StandingFxNative")
	return _nat != null


func _forget() -> void:
	clear()
	_drop_loads()
	for g in _groups:
		if g.node != null:
			g.node.queue_free()
	_groups.clear()
	_textures.clear()
	_entity_kinds.clear()
	_entity_ids.clear()
	_covers.clear()
	_hidden_kinds.clear()
	_mouth_kinds.clear()
	_work_kinds.clear()
	_work_ids.clear()
	_decor_ids.clear()
	_decor_kinds.clear()
	if _nat != null:
		_nat.call("clear")
	_store = null
	_version = -1


func _wire(world: Object) -> void:
	if world == _wired:
		return
	_unwire()
	_wired = world
	if world.has_signal("entities_changed"):
		world.connect("entities_changed", _chunk_changed)


func _unwire() -> void:
	if is_instance_valid(_wired) and _wired.has_signal("entities_changed") and _wired.is_connected("entities_changed", _chunk_changed):
		_wired.disconnect("entities_changed", _chunk_changed)
	_wired = null


func _chunk_changed(c: Vector2i) -> void:
	if _have.has(c):
		_ask(c)


func _ask(c: Vector2i) -> void:
	if not _queued.has(c):
		_queued[c] = true
		_queue.append(c)


# --- the effects ---------------------------------------------------------------------------------

func _take_effects(protos: ProtoDB) -> void:
	var kind := 0
	for id: int in _store.standing:
		var proto: ProtoDB.EntityProto = protos.entity(id)
		if proto == null:
			continue
		var rec: Array = _store.standing[id]
		kind += 1
		_entity_kinds[id] = kind
		_entity_ids.append(id)
		if bool(rec[1]):
			_hidden_kinds[kind] = true
		var mouth := proto.type == "simple-entity"
		if mouth:
			_mouth_kinds[kind] = true
		_add_kind(kind, rec[0], mouth)
	if mod_effects:
		for id: int in _store.working:
			var proto: ProtoDB.EntityProto = protos.entity(id)
			if proto == null:
				continue
			kind += 1
			_work_kinds[id] = kind
			_work_ids.append(id)
			var lifted := comes_out_on_top(_store, _store.working[id], proto.size().y)
			if lifted:
				_mouth_kinds[kind] = true
			_add_kind(kind, [_store.working[id]], lifted, lifted)
	if not _hidden_kinds.is_empty():
		for id: int in protos.entities:
			if COVERS.has((protos.entities[id] as ProtoDB.EntityProto).type):
				_covers[id] = true
				_entity_ids.append(id)
	for id: int in _store.decor:
		kind += 1
		_decor_ids.append(id)
		_decor_kinds.append(kind)
		_add_kind(kind, _store.decor[id], false)


## Whether a machine's pictures stand well over its ground (a flare's flame, not a furnace's fire): they then start at
## the top of its model, wherever that is, instead of where Factorio's flat picture has its own top.
static func comes_out_on_top(store: SmokeStore, visuals: Array, tiles: float) -> bool:
	for i in visuals:
		var at := int(i) - 1
		if at < 0 or at >= store.visuals.size():
			continue
		for layers in _list(store.visuals[at], "a"):
			for j in (layers as Array):
				var a := int(j) - 1
				if a >= 0 and a < store.anims.size() and -store.anims[a].shift.y > tiles * 0.5 + 1.0:
					return true
	return false


func _add_kind(kind: int, variations: Array, mouth: bool, lift := false) -> void:
	_nat.call("set_variations", kind, variations.size())
	for v in variations.size():
		if not variations[v] is Array:
			continue
		var order := 1
		for i in (variations[v] as Array):
			var at := int(i)
			if at >= 1 and at <= _store.visuals.size():
				order = _add_card(kind, v, _store.visuals[at - 1], -1, mouth, order, lift)


## `order`: the first layer's place in the drawing; returns the next one's.
func _add_card(kind: int, variation: int, vis: Dictionary, parent: int, mouth: bool, order: int, lift := false) -> int:
	var groups := PackedInt32Array()
	var next := order
	for layers in _list(vis, "a"):
		if not layers is Array:
			continue
		var at_layer := order
		for i in (layers as Array):
			var at := int(i)
			if at >= 1 and at <= _store.anims.size():
				groups.append(_group_of(_store.anims[at - 1], vis, at_layer, lift))
				at_layer += 1
		next = maxi(next, at_layer)
		groups.append(-1)
	var n := _numbers(vis, "n", [1, 1], 1.0)
	var o := _numbers(vis, "o", [0, 0, 0, 0, 0, 0], 0.001)
	var s := _numbers(vis, "s", [1000, 1000], 0.001)
	var v := _numbers(vis, "v", [0, 0, 0, 0, 0, 0], 0.00001 * SmokeStore.TICKS)
	var params := PackedFloat32Array()
	params.append_array(n)
	params.append_array(o)
	params.append_array(s)
	params.append_array(v)
	params.append(float(vis.get("p", 0)) / SmokeStore.TICKS)
	params.append(float(vis.get("po", 0)) / 1000.0 / SmokeStore.TICKS)
	params.append(1.0 if int(vis.get("g", 0)) == 1 else 0.0)
	params.append(1.0 if mouth and parent < 0 else 0.0)
	var positions := PackedFloat32Array()
	for x in _list(vis, "ps"):
		positions.append(float(x) / 1000.0)
	var card := int(_nat.call("add_card", kind, variation, groups, params, positions, parent))
	if card < 0:
		return next
	for nested in _list(vis, "u"):
		if nested is Dictionary:
			next = _add_card(kind, variation, nested, card, mouth, next, lift)
	return next


static func _list(d: Dictionary, key: String) -> Array:
	var v: Variant = d.get(key)
	return v if v is Array else []


static func _numbers(d: Dictionary, key: String, otherwise: Array, by: float) -> PackedFloat32Array:
	var from := _list(d, key)
	if from.size() != otherwise.size():
		from = otherwise
	var out := PackedFloat32Array()
	for x in from:
		out.append(float(x) * by)
	return out


## The draw group of a picture that moves so: effects that differ only in where they stand share one.
func _group_of(anim: SmokeStore.Anim, vis: Dictionary, order: int, lift := false) -> int:
	var be := _numbers(vis, "be", [1000, 1000, 1000], 0.001)
	var f := _numbers(vis, "f", [0, 0], 0.001)
	var d := _numbers(vis, "d", [1000, 1000, 1000], 0.001)
	var params := {
		"lies": 1.0 if int(vis.get("g", 0)) == 1 else 0.0,
		"period": float(vis.get("p", 0)) / SmokeStore.TICKS,
		"probability": float(vis.get("pr", 1000)) / 1000.0,
		"growing": Vector3(be[0], be[1], be[2]),
		"fades": Vector2(f[0], f[1]),
		"slowing": Vector3(d[0], d[2], d[1]),  # Factorio's y is south, z up
		"wind": 1.0 if int(vis.get("w", 0)) == 1 else 0.0,
	}
	if lift:
		params["shift"] = Vector2(0.0, -anim.size.y * 0.5)  # its foot on the place
	for i in _groups.size():
		if _groups[i].anim == anim and _groups[i].params == params:
			_groups[i].order = maxi(_groups[i].order, order)
			return i
	var g := Group.new()
	g.anim = anim
	g.params = params
	g.order = order
	_groups.append(g)
	return _groups.size() - 1


# --- which stand where ---------------------------------------------------------------------------

func _look(world: Object, decoratives: Node, focus: Vector2) -> void:
	var chunks: Dictionary = world.chunks
	var lists: Dictionary = _decor_lists(decoratives)
	var lo := Vector2i(((focus - Vector2(REACH, REACH)) / CHUNK).floor())
	var hi := Vector2i(((focus + Vector2(REACH, REACH)) / CHUNK).floor())
	for c: Vector2i in _have.keys():
		if not chunks.has(c) or c.x < lo.x - 1 or c.x > hi.x + 1 or c.y < lo.y - 1 or c.y > hi.y + 1:
			_have.erase(c)
			_work_recs.erase(c)
			_work_on.erase(c)
			_nat.call("drop_chunk", c.x, c.y)
	if _generation != ModelLibrary.generation:  # another model pack
		_generation = ModelLibrary.generation
		_unsure = _have.duplicate()
	for c: Vector2i in _unsure:
		if _have.has(c):
			_ask(c)
	_unsure = {}
	for cy in range(lo.y, hi.y + 1):
		for cx in range(lo.x, hi.x + 1):
			var c := Vector2i(cx, cy)
			if chunks.has(c) and (not _have.has(c) or not is_same(_have[c], lists.get(c))):
				_ask(c)


## A mod machine that started or stopped: its chunk is laid out again.
func _look_at_work(world: Object) -> void:
	for c: Vector2i in _work_recs:
		if _working_now(world, _work_recs[c]) != _work_on.get(c):
			_ask(c)


static func _working_now(world: Object, recs: Array) -> PackedByteArray:
	var states: Dictionary = world.working
	var out := PackedByteArray()
	for rec in recs:
		out.append(1 if int(states.get(rec.unit, 0)) == 1 else 0)
	return out


## Adds a card set for each mod machine of the chunk that works now.
func _lay_work(world: Object, protos: ProtoDB, c: Vector2i, kinds: PackedInt32Array, places: PackedFloat32Array) -> void:
	_work_recs.erase(c)
	_work_on.erase(c)
	var view: Variant = (world.chunks as Dictionary)[c]
	if _work_ids.is_empty() or view == null:
		return
	var found: Array = []
	var entities: Dictionary = view.entities
	for rec in (RecordScan.of(entities, _work_ids) if RecordScan.can_of() else entities.values()):
		if _work_kinds.has(int(rec.proto_id)):
			found.append(rec)
	if found.is_empty():
		return
	var on := _working_now(world, found)
	_work_recs[c] = found
	_work_on[c] = on
	for i in found.size():
		if on[i] == 0:
			continue
		var id := int(found[i].proto_id)
		var kind: int = _work_kinds[id]
		var at: Vector2 = found[i].pos
		var lifted := _mouth_kinds.has(kind)
		var mouth := _mouth_of(protos.entity(id), true, c) if lifted else Vector3.ZERO
		kinds.append(kind)
		places.append_array(PackedFloat32Array([at.x + mouth.x, at.y + mouth.z, mouth.y, mouth.y if lifted else 0.02]))


func _decor_lists(decoratives: Node) -> Dictionary:
	if decoratives == null or _decor_ids.is_empty() or not bool(decoratives.get("enabled")):
		return {}
	return decoratives.get("_lists")


func _lay(world: Object, decoratives: Node, protos: ProtoDB, c: Vector2i) -> void:
	if not (world.chunks as Dictionary).has(c):
		return
	var kinds := PackedInt32Array()
	var places := PackedFloat32Array()
	# [prototype, x, y (1/256 tile), direction, ...] of what has an effect, and of the drills over it.
	var things: PackedInt32Array = world.things_in(c, _entity_ids)
	var covered := {}  # tiles round a drill's middle -> true
	if not _covers.is_empty():
		for i in range(0, things.size() - 3, 4):
			if _covers.has(things[i]):
				var middle := _tile_of(things, i)
				for d in 9:
					covered[middle + Vector2i(d % 3 - 1, d / 3 - 1)] = true
	var mouths := {}  # proto id -> its model's mouth over its middle
	for i in range(0, things.size() - 3, 4):
		var id := things[i]
		var kind: int = _entity_kinds.get(id, 0)
		if kind == 0 or (_hidden_kinds.has(kind) and covered.has(_tile_of(things, i))):
			continue
		if not mouths.has(id):
			mouths[id] = _mouth_of(protos.entity(id), _mouth_kinds.has(kind), c)
		var mouth: Vector3 = mouths[id]
		var at := Vector2(things[i + 1], things[i + 2]) / 256.0
		kinds.append(kind)
		if _mouth_kinds.has(kind):
			places.append_array(PackedFloat32Array([at.x + mouth.x, at.y + mouth.z, mouth.y, mouth.y]))
		else:
			places.append_array(PackedFloat32Array([at.x, at.y, 0.0, mouth.y + 0.02]))
	var list: Variant = _decor_lists(decoratives).get(c)
	if list is Array:
		var hits: PackedInt32Array = _nat.call("decor_hits", list, _decor_ids)
		for i in range(0, hits.size() - 2, 3):
			kinds.append(_decor_kinds[hits[i]])
			places.append_array(PackedFloat32Array([c.x * CHUNK + hits[i + 1] + 0.5, c.y * CHUNK + hits[i + 2] + 0.5, 0.0, 0.02]))
	_lay_work(world, protos, c, kinds, places)
	_nat.call("set_chunk", c.x, c.y, kinds, places)
	_have[c] = list


static func _tile_of(things: PackedInt32Array, i: int) -> Vector2i:
	return Vector2i(floori(things[i + 1] / 256.0), floori(things[i + 2] / 256.0))


## Where a prototype's model ends upwards: the tip of a chimney (`tip`), else the middle of its top. A chunk laid out
## before the model was read is looked at again.
func _mouth_of(proto: ProtoDB.EntityProto, tip: bool, c: Vector2i) -> Vector3:
	if tip:
		var at := ModelLibrary.stack_tip_for_entity(proto.name, proto.type, {})
		if at.y > 0.0:
			return at
	var top := ModelLibrary.top_for_entity(proto.name, proto.type, {})
	if top <= 0.0:
		if not ModelLibrary.ready(proto.name):
			_unsure[c] = true
		top = Visuals.height_for(proto) if tip else 0.0
	return Vector3(0.0, top, 0.0)


# --- drawing -------------------------------------------------------------------------------------

## The cards of the groups that changed, one upload each; a group's picture is read when its first card comes.
func _pack() -> void:
	var changed: PackedInt32Array = _nat.call("take_changed")
	for i in changed:
		if i >= _groups.size():
			continue
		var g := _groups[i]
		if g.node != null:
			_fill(i)
		elif not g.missing and not (_nat.call("build", i) as PackedFloat32Array).is_empty():
			_ask_picture(i)


func _fill(i: int) -> void:
	var g := _groups[i]
	var buffer: PackedFloat32Array = _nat.call("build", i)
	var n := buffer.size() / 12
	g.kept = float(_nat.call("kept_reach", i))
	g.kept_at = _focus
	var mm := g.node.multimesh
	if n > mm.instance_count or n < mm.instance_count / 4:
		mm.instance_count = maxi(16, nearest_po2(n))
	mm.visible_instance_count = n
	g.node.visible = n > 0
	if n > 0:
		g.empty_since = -1
	elif g.empty_since < 0:
		g.empty_since = Time.get_ticks_msec()
	if n > 0:
		buffer.resize(mm.instance_count * 12)
		mm.buffer = buffer


## Groups that have had no card for a while, and the pictures none uses any more. The next card brings them back (_pack).
func _let_go(now_msec: int) -> void:
	var gone := false
	for g in _groups:
		if g.node != null and g.empty_since >= 0 and now_msec - g.empty_since > LET_GO:
			g.node.queue_free()
			g.node = null
			g.material = null
			gone = true
	if not gone:
		return
	var used := {}
	for g in _groups:
		if g.node != null:
			used[g.anim.file] = true
	for file: String in _textures.keys():
		if not used.has(file):
			_textures.erase(file)


func _ask_picture(i: int) -> void:
	var g := _groups[i]
	if _textures.has(g.anim.file):
		_make(i, _textures[g.anim.file])
		return
	if _loads.has(g.anim.file):
		return  # (_take_pictures makes every group of the file)
	var job := Load.new()
	job.path = g.anim.file
	_loads[g.anim.file] = job
	job.task = JobPool.task(job.run, JobPool.FAR, "standing fx", job, "io")


func _take_pictures() -> void:
	for file: String in _loads.keys():
		var job: Load = _loads[file]
		if not JobPool.task_done(job.task, "io"):
			continue
		JobPool.task_finish(job.task, "io")
		_loads.erase(file)
		if job.image != null:
			_textures[file] = job.texture if job.texture != null else ImageTexture.create_from_image(job.image)
		for i in _groups.size():
			if _groups[i].anim.file == file and _groups[i].node == null:
				if job.image == null:
					_groups[i].missing = true  # no Factorio on this PC, or a mod whose files aren't here
				elif not (_nat.call("build", i) as PackedFloat32Array).is_empty():
					_make(i, _textures[file])
		return  # one a frame


func _make(i: int, texture: ImageTexture) -> void:
	var g := _groups[i]
	var a := g.anim
	var whole := Vector2(texture.get_size())
	var m := ShaderMaterial.new()
	m.shader = SHADER
	# What lies is under all other smoke; what stands is sorted among it. (Its layers among themselves: sorting_offset.)
	m.render_priority = -2 if float(g.params["lies"]) > 0.5 else 0
	m.set_shader_parameter("atlas", texture)
	m.set_shader_parameter("cell", Vector4(a.origin.x / whole.x, a.origin.y / whole.y, a.frame_px.x / whole.x, a.frame_px.y / whole.y))
	m.set_shader_parameter("line", float(a.line))
	m.set_shader_parameter("frames", float(a.frames))
	m.set_shader_parameter("fps", a.speed * SmokeStore.TICKS)
	m.set_shader_parameter("size", a.size)
	m.set_shader_parameter("shift", a.shift)
	m.set_shader_parameter("tint", Vector4(a.tint.r, a.tint.g, a.tint.b, a.tint.a))
	m.set_shader_parameter("glow", 1.0 if a.glow else 0.0)
	m.set_shader_parameter("reach", REACH)
	for key: String in g.params:
		m.set_shader_parameter(key, g.params[key])
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = quad
	var node := MultiMeshInstance3D.new()
	node.top_level = true
	node.multimesh = mm
	node.material_override = m
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.custom_aabb = _box(_focus)
	node.sorting_offset = 0.05 * g.order
	add_child(node)
	g.node = node
	g.material = m
	g.told = {"reach": REACH}
	_fill(i)


## Godot sorts see-through things by the middles of their boxes: one round the player, as machine smoke is, sorts what
## stands among the other smoke, not always over it.
static func _box(at: Vector2) -> AABB:
	var r := REACH + CHUNK
	return AABB(Vector3(at.x - r, -64.0, at.y - r), Vector3(2.0 * r, 128.0, 2.0 * r))


func _set_materials(focus: Vector2) -> void:
	var blows := SceneLight.smoke_wind(Vector3(0.92, 0.0, 0.39))
	var fast := blows.length()
	var way := blows / fast if fast > 0.001 else Vector3.RIGHT
	if not _box_at.is_finite() or _box_at.distance_to(focus) > 8.0:
		_box_at = focus
		for g in _groups:
			if g.node != null:
				g.node.custom_aabb = _box(focus)
	var told_all := false
	for g in _groups:
		if g.node == null or not g.node.visible:
			continue
		if not told_all:
			# (What changes every frame is there once for all of them, and told only while one of them is drawn; a material's
			# own is sent again whole with each number set.)
			told_all = true
			RenderingServer.global_shader_parameter_set(&"f3d_standing_now", _now)
			RenderingServer.global_shader_parameter_set(&"f3d_standing_focus", Vector3(focus.x, 0.0, focus.y))
		_tell(g, "scene_light", SceneLight.left)
		_tell(g, "reach", _reach_of(g, focus))
		_tell(g, "wind_dir", way)
		if float(g.params["wind"]) > 0.0:
			_tell(g, "wind", fast)


static func _tell(g: Group, what: String, value: Variant) -> void:
	if g.told.get(what) != value:
		g.told[what] = value
		g.material.set_shader_parameter(what, value)


## How far a group is drawn: a full one fades out before its last whole card, less as far as the player has gone since.
static func _reach_of(g: Group, focus: Vector2) -> float:
	return REACH if g.kept <= 0.0 else clampf(g.kept - g.kept_at.distance_to(focus), 8.0, REACH)
