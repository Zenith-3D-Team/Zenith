extends RefCounted
## One loaded chunk of a world with plain boxes for models, and the UI model wired to it as main.gd does
## (plant_growth_test.gd, frozen_look_test.gd). world.gd needs the autoloads: make it once they are in.

var world: Node3D
var model: Object
var chunk: Node3D
var meshes := {}  # prototype name -> Mesh


## `kinds`: [[name, type, side in tiles], ...]; prototype ids count from 1.
func _init(tree: SceneTree, kinds: Array) -> void:
	var library: GDScript = load("res://scripts/world/model_library.gd")
	var warm: GDScript = load("res://scripts/world/pipeline_warm.gd")
	world = load("res://scripts/world/world.gd").new()
	tree.root.add_child(world)
	world.set_process(false)
	var rows: Array = []
	for i in kinds.size():
		var half := float(kinds[i][2]) * 0.5
		rows.append([i + 1, kinds[i][0], kinds[i][1], -half, -half, half, half, 100, 100, 100, kinds[i][2], kinds[i][2]])
	world.protos.add_entities(rows)
	if library._resolved_gen != library.generation:
		library._resolved.clear()
		library._resolved_gen = library.generation
	library.model_variants = false  # one box a kind, not one of the shapes its model has
	for kind: Array in kinds:
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, BoxMesh.new().get_mesh_arrays())
		library._resolved[library.entity_models(kind[0], kind[1], {}, 0)[0]] = [true, mesh, []]
		warm._seen_mesh[mesh] = true
		meshes[kind[0]] = mesh
	chunk = load("res://scripts/world/chunk_view.gd").new()
	chunk.looks = world.looks
	world.add_child(chunk)
	world.chunks[Vector2i.ZERO] = chunk
	model = load("res://scripts/ui/factorio/ui_model.gd").new()
	model.growth_heard.connect(func() -> void: world.looks.heard_growth(model.plant_growth))
	model.frozen_heard.connect(func() -> void: world.looks.heard_frozen(model.frozen))
	model.frozen_changed.connect(func(moved: Array) -> void: world.looks.heard_frozen(model.frozen, moved))


func add(unit: int, proto_id: int, at: Vector2) -> void:
	var r = load("res://scripts/world/world.gd").Rec.new()
	r.unit = unit
	r.proto_id = proto_id
	r.pos = at
	r.fixed = Vector2i(at * 256.0)
	r.key = unit if unit > 0 else world.static_key(proto_id, r.fixed.x, r.fixed.y)
	r.chunk = Vector2i.ZERO
	world.entities[r.key] = r
	chunk.entities[r.key] = r
	chunk.content_rev += 1  # (as world.gd's own adding)


## Whether the last message asked for the chunk to be drawn again (and forgets it).
func asked_again() -> bool:
	var asked: bool = world._dirty.has(Vector2i.ZERO)
	world._dirty.clear()
	return asked


## The chunk drawn again: its wants (chunk_view.gd Want).
func draw() -> Array:
	chunk.collect_entities(world.protos, world.working, 0, true)
	var job = chunk._prep_pending
	chunk._prep_pending = null
	job.run()
	chunk.apply_prepared(job, world.working, world.animator)
	return job.wants
