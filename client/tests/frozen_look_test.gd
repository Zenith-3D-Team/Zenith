extends SceneTree
## Frozen machines (`fz`, planet_looks.gd): in MultiMeshes of their own that draw the frost, without a
## working state for glows, moving parts and sounds, and back as before once thawed.
##   godot --headless --path client -s res://tests/frozen_look_test.gd

const OFF := 5  # anim.gd SWITCHED_OFF

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _init() -> void:
	_run.call_deferred()


## [instances without frost, with frost] drawn with `mesh`'s model.
func _count(fix, wants: Array, mesh: Mesh) -> Array:
	var out := [0, 0]
	for w in wants:
		if w.mesh != mesh:
			continue
		var node: MultiMeshInstance3D = fix.chunk._nodes.get(w.key)
		var frost = node.get_instance_shader_parameter("f3d_frost") if node != null else null
		check((float(frost) if frost != null else 0.0) == w.frost, "the node's shader parameter follows the want")
		out[1 if w.frost > 0.0 else 0] += w.xforms.size()
	return out


func _run() -> void:
	var fix = load("res://tests/planet_looks_fixture.gd").new(self, [["stone-furnace", "furnace", 2], ["gun-turret", "ammo-turret", 2],
		["transport-belt", "transport-belt", 1], ["rocket-silo", "rocket-silo", 9], ["power-switch", "power-switch", 2], ["roboport", "roboport", 4]])
	var world = fix.world
	var furnace: Mesh = fix.meshes["stone-furnace"]
	var turret: Mesh = fix.meshes["gun-turret"]
	fix.add(11, 1, Vector2(3, 3))
	fix.add(12, 1, Vector2(6, 3))
	fix.add(13, 2, Vector2(9, 3))
	fix.add(14, 2, Vector2(12, 3))
	world.entities[13].extra = {"col": [30, 144, 255]}
	fix.add(15, 3, Vector2(15.5, 3.5))
	fix.add(16, 4, Vector2(20.5, 20.5))
	world._apply_state(11, 1)
	world._apply_state(12, 1)
	world._apply_state(16, 3)
	fix.add(17, 5, Vector2(26, 3))
	fix.add(18, 6, Vector2(27, 27))
	world._apply_state(17, 1)
	check(_count(fix, fix.draw(), furnace) == [2, 0], "nothing frozen: no frost")
	fix.asked_again()

	fix.model.handle({"t": "fz", "l": [11, 13, 15, 16, 17, 18, 99]})
	check(fix.asked_again(), "`fz` draws the chunk again")
	var wants: Array = fix.draw()
	check(_count(fix, wants, furnace) == [1, 1], "the frozen furnace alone has the frost")
	check(_count(fix, wants, turret) == [1, 1], "a painted turret has it too")
	check(_count(fix, wants, fix.meshes["transport-belt"]) == [0, 1], "a frozen belt")
	for w in wants:
		if w.mesh == turret and w.frost > 0.0:
			check(w.paint.is_equal_approx(Color8(30, 144, 255)) and w.paint_from == -2000.0, "the turret keeps its colour")
	check(int(world.working[11]) == OFF and int(world.working[12]) == 1, "only the frozen furnace stops working")
	check(int(world.working[16]) == 3, "a frozen silo's door stays where it is")

	check(int(world.working[18]) == OFF, "what has no state of its own stands still too")
	check(int(world.working[17]) == 1, "a frozen switch stays on")
	world._apply_state(16, 1)
	check(int(world.working[16]) == 0, "a frozen silo makes nothing")

	# The glow: the bridge still says working.
	world._apply_state(11, 1)
	check(int(world.working[11]) == OFF, "`st` says working: still held")
	var glow = load("res://scripts/world/working_glow.gd").new()
	glow.world = world
	glow.protos = world.protos
	root.add_child(glow)
	glow.set_process(false)
	world._stated_in(Vector2i.ZERO)[11] = true
	glow._process(1.0)
	check(not glow._wg_unit_set.has(11) and glow._wg_unit_set.has(12), "no glow on the frozen furnace, one on the warm: %s" % [glow._wg_unit_set])

	# Far away: the merge's places split the same way, its colours whitened.
	var groups := {furnace: [Transform3D(Basis(), Vector3(3, 0, 3)), Transform3D(Basis(), Vector3(6, 0, 3))]}
	var far: Dictionary = world.looks.split_far(fix.chunk, groups)
	check((far.get(furnace, []) as Array).size() == 1 and (groups[furnace] as Array).size() == 1, "a far merge: one of two frosted")
	var bake = load("res://scripts/world/far_chunks.gd").Bake.new()
	bake.colors = PackedColorArray([Color(0.2, 0.1, 0.1, 0.3)])
	var white: Color = bake.with_frost().colors[0]
	check(white.r > 0.5 and white.b - white.r > bake.colors[0].b - bake.colors[0].r and is_equal_approx(white.a, bake.colors[0].a), "the merge's frost, whiter and bluer: %s" % white)
	var leafy = load("res://scripts/world/far_chunks.gd").Bake.new()
	leafy.crown_verts = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	leafy.crown_colors = PackedColorArray([Color(0.1, 0.4, 0.1, 1.0), Color(0.1, 0.4, 0.1, 1.0), Color(0.1, 0.4, 0.1, 1.0)])
	leafy.crown_indices = PackedInt32Array([0, 1, 2])
	var iced = leafy.with_frost()
	check(iced.crown_verts == leafy.crown_verts and iced.crown_indices == leafy.crown_indices and iced.crown_colors.size() == 3
		and iced.crown_colors[0].r > 0.4 and leafy.crown_colors[0].r < 0.2, "a frozen building keeps its leaves, whitened too")

	fix.model.handle({"t": "fz", "l": [11, 13, 15, 16, 17, 18, 99]})
	check(not fix.asked_again(), "the same list again draws nothing")
	fix.model.handle({"t": "fz", "l": [13]})
	check(fix.asked_again(), "thawed: drawn again")
	wants = fix.draw()
	check(_count(fix, wants, furnace) == [2, 0], "the frost is gone from the furnace")
	check(_count(fix, wants, turret) == [1, 1], "and still on the turret")
	check(int(world.working[11]) == 1 and not world.working.has(15), "states as the bridge last said")

	check(not world.working.has(18), "a roboport has no state again")

	# Walked away: `fz` no longer reaches it, so it stays as last seen; back beside it, it is warm.
	world._focus = Vector2(200, 3)
	fix.model.handle({"t": "fz", "l": []})
	check(not fix.asked_again() and world.looks.frozen.has(13), "out of reach: still frozen")
	world._focus = Vector2.ZERO
	fix.model.handle({"t": "fz", "l": []})
	check(fix.asked_again() and not world.looks.frozen.has(13), "in reach and not named: thawed")
	# Named before its entity came.
	fix.model.handle({"t": "fz", "l": [99]})
	fix.add(99, 1, Vector2(3, 9))
	fix.asked_again()
	fix.model.handle({"t": "fz", "l": [99]})
	check(fix.asked_again() and int(world.working[99]) == OFF, "its entity came after: frozen now")
	fix.model.handle({"t": "fz", "l": []})
	check(_count(fix, fix.draw(), furnace) == [3, 0], "all warm")

	# Told of cell by cell: a cell's list replaces its own alone, and one gone from it is warm however far away it is.
	fix.model.handle({"t": "fz", "cx": 0, "cy": 0, "l": [11, 12]})
	fix.model.handle({"t": "fz", "cx": 1, "cy": 0, "l": [500]})
	check(fix.asked_again() and _count(fix, fix.draw(), furnace) == [1, 2], "two of a cell froze; another cell's list leaves them")
	fix.model.handle({"t": "fz", "cx": 0, "cy": 0, "l": [11, 12]})
	check(not fix.asked_again(), "the cell's same list again draws nothing")
	world._focus = Vector2(200, 3)
	fix.model.handle({"t": "fz", "cx": 0, "cy": 0, "l": [12]})
	check(fix.asked_again() and not world.looks.frozen.has(11) and world.looks.frozen.has(12), "thawed far away: warm")
	world._focus = Vector2.ZERO
	fix.model.handle({"t": "fz", "l": []})
	check(world.looks.frozen.is_empty() and fix.model.frozen.is_empty(), "a list without a cell is the whole")
	# The world emptied after a cell was told of (its `surface` or `welcome` came late): the next telling counts.
	fix.model.handle({"t": "fz", "cx": 0, "cy": 0, "l": [12]})
	world.looks.reset()
	fix.model.forget_frozen()
	fix.model.handle({"t": "fz", "cx": 0, "cy": 0, "l": [12]})
	check(world.looks.frozen.has(12), "told again after the world was emptied: frozen")
	fix.model.handle({"t": "fz", "l": []})

	world.looks.reset()
	fix.asked_again()
	world.looks.frost_on = false
	fix.model.handle({"t": "fz", "l": [11]})
	check(not fix.asked_again() and _count(fix, fix.draw(), furnace) == [3, 0] and int(world.working[11]) == 1, "--frozen-look=off: as before")
	glow.queue_free()
	world.queue_free()
	await process_frame
	print("frozen_look_test: %s" % ("PASS" if fails == 0 else "FAILS %d" % fails))
	quit(1 if fails else 0)
