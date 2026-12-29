extends SceneTree
## Plants drawn as big as they have grown (`pg`, planet_looks.gd): near and in a far chunk's merge, drawn
## again only when a message says they grew, all full size with --plant-growth=off.
##   godot --headless --path client -s res://tests/plant_growth_test.gd

const PLACES := [Vector2(3, 3), Vector2(6, 3), Vector2(9, 3), Vector2(12, 3)]
const OAK := Vector2(20, 20)

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _init() -> void:
	_run.call_deferred()


func _pg(growth: Array) -> Dictionary:
	var l: Array = []
	for i in growth.size():
		l.append_array([0, int(PLACES[i].x * 256.0), int(PLACES[i].y * 256.0), growth[i]])
	return {"t": "pg", "l": l}


## Heights of the instances of `mesh` at `places`.
func _heights(wants: Array, mesh: Mesh, places: Array) -> Array:
	var out: Array = []
	for w in wants:
		if w.mesh == mesh and w.part == null:
			for at: Vector2 in places:
				for xf: Transform3D in w.xforms:
					if Vector2(xf.origin.x, xf.origin.z).is_equal_approx(at):
						out.append(snappedf(xf.basis.y.length(), 0.001))
	return out


func _run() -> void:
	var fix = load("res://tests/planet_looks_fixture.gd").new(self, [["yumako-tree", "plant", 2], ["dead-dry-hairy-tree", "tree", 1]])
	var looks = fix.world.looks
	var plant: Mesh = fix.meshes["yumako-tree"]
	for at: Vector2 in PLACES:
		fix.add(0, 1, at)
	fix.add(0, 2, OAK)
	check(_heights(fix.draw(), plant, PLACES) == [1.0, 1.0, 1.0, 1.0], "a plant nothing is told of is full size")

	fix.model.handle(_pg([0, 500, 1000]))
	check(fix.asked_again(), "the first `pg` draws the chunk again")
	var h := _heights(fix.draw(), plant, PLACES)
	check(h.size() == 4 and h[0] < 0.2 and h[0] < h[1] and h[1] < 0.3 and h[2] == 1.0 and h[3] == 1.0,
		"0, 500 and 1000 give three sizes: %s" % [h])
	var tree := _heights(fix.draw(), fix.meshes["dead-dry-hairy-tree"], [OAK])
	check(tree.size() == 1 and tree[0] > 0.85, "a tree keeps its size: %s" % [tree])

	# Only `pg` looks at the plants, and only a visible step draws them again.
	var updates: int = looks.updates
	fix.model.handle(_pg([10, 505, 1000]))
	check(looks.updates == updates + 1 and not fix.asked_again(), "a second's growth draws nothing again")
	fix.model.handle({"t": "legs", "l": [[5, [0, 0, 256, 256]]]})
	fix.model.handle({"t": "sp", "l": [3, 2]})
	for i in 10:
		await process_frame
	check(looks.updates == updates + 1, "other planet data and frames don't look at the plants")
	fix.model.handle(_pg([300, 700, 1000]))
	check(fix.asked_again(), "a step of growth draws them again")
	var later := _heights(fix.draw(), plant, PLACES)
	check(later[1] > h[1] and later[1] < 1.0, "it has grown: %s" % [later])

	# Planted for real, by the bridge's messages; one no `pg` ever names is full size again after a while.
	fix.world.handle({"t": "add", "e": [0, 1, 3072, 768, 0]})
	check(_heights(fix.draw(), plant, [PLACES[3]])[0] < 0.2, "an `add` is a seedling")
	fix.model.handle(_pg([300, 700, 1000]))
	looks._untold[PLACES[3]] = Time.get_ticks_msec() - looks.UNTOLD_MSEC - 1
	fix.asked_again()
	looks._forget_untold()
	check(fix.asked_again() and _heights(fix.draw(), plant, [PLACES[3]]) == [1.0], "never named by `pg`: full size")
	fix.world.handle({"t": "upd", "e": [0, 1, 3072, 768, 0]})
	check(_heights(fix.draw(), plant, [PLACES[3]]) == [1.0], "an `upd` plants nothing")
	fix.world.handle({"t": "upd", "e": [0, 1, 1536, 768, 0]})
	check(_heights(fix.draw(), plant, [PLACES[1]])[0] == later[1], "nor does it reset a growing one")
	fix.asked_again()

	# Far away the merged mesh has them at the same sizes.
	fix.chunk.draw_rev += 1
	var far: Array = looks.grown([Transform3D(Basis(), Vector3(6, 0, 3)), Transform3D(Basis(), Vector3(9, 0, 3))])
	check(is_equal_approx(far[0].basis.y.length(), later[1]) and far[1].basis.y.length() == 1.0, "the merge's places are sized alike")

	# Cut and planted again while playing: a seedling at once, not a full tree until the next `pg`.
	looks.plant_gone(PLACES[2])
	looks.planted(PLACES[2])
	check(looks._untold.has(PLACES[2]), "it waits for a `pg`")
	check(_heights(fix.draw(), plant, [PLACES[2]])[0] < 0.2, "a plant just planted is a seedling")
	fix.model.handle(_pg([1000, 1000, 1000]))
	check(looks._untold.is_empty(), "named: no longer waiting")
	check(fix.asked_again() and _heights(fix.draw(), plant, PLACES) == [1.0, 1.0, 1.0, 1.0], "grown: full size")

	looks.reset()
	looks.growth_on = false
	fix.model.handle(_pg([0, 500, 1000]))
	check(not fix.asked_again() and _heights(fix.draw(), plant, PLACES) == [1.0, 1.0, 1.0, 1.0], "--plant-growth=off: one size")

	looks.growth_on = true
	var many := {}
	for i in 2000:
		many[Vector2(i % 50, 100 + i / 50)] = 0.3
	looks.heard_growth(many)
	var t0 := Time.get_ticks_usec()
	looks.heard_growth(many)
	print("plant_growth_test: 2000 plants looked through in %d us" % (Time.get_ticks_usec() - t0))
	fix.world.queue_free()
	await process_frame
	print("plant_growth_test: %s" % ("PASS" if fails == 0 else "FAILS %d" % fails))
	quit(1 if fails else 0)
