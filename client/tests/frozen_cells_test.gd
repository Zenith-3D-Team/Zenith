extends SceneTree
## Frozen machines told of cell by cell (`fz` with cx, cy): planet_looks.gd looks only at what froze or thawed, and one
## gone from its cell's list has thawed however far away it is.
##   godot --headless --path client -s res://tests/frozen_cells_test.gd

const OFF := 5  # anim.gd SWITCHED_OFF

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	var fix = load("res://tests/planet_looks_fixture.gd").new(self, [["stone-furnace", "furnace", 2]])
	var world = fix.world
	var looks = world.looks
	for unit: int in [11, 12, 13]:
		fix.add(unit, 1, Vector2(3.0 * (unit - 10), 3))
		world._apply_state(unit, 1)
	fix.asked_again()

	var all := {11: true, 12: true}
	looks.heard_frozen(all, [11, 12])
	check(fix.asked_again() and looks.frozen.size() == 2, "two froze: drawn again")
	check(int(world.working[11]) == OFF and int(world.working[13]) == 1, "they alone stop")
	looks.heard_frozen(all, [])
	check(not fix.asked_again(), "nothing changed: nothing drawn")
	looks.heard_frozen(all, [11, 12])
	check(not fix.asked_again(), "named again: nothing drawn")

	# Only what is named is looked at: 13 is in the list, but nobody said it changed.
	all[13] = true
	looks.heard_frozen(all, {12: true})
	check(not looks.frozen.has(13), "one not named waits")
	looks.heard_frozen(all, {13: true})
	check(looks.frozen.has(13) and fix.asked_again(), "named: frozen (a Dictionary of units does too)")

	# Far away, where the list of what is near the character no longer reaches.
	world._focus = Vector2(400, 3)
	all.erase(11)
	looks.heard_frozen(all, [11])
	check(not looks.frozen.has(11) and fix.asked_again() and int(world.working[11]) == 1, "thawed far away: warm, working as last told")
	world._focus = Vector2.ZERO

	# Frozen before its entity came: looked for again by itself, no message needed.
	all[99] = true
	looks.heard_frozen(all, [99])
	check(not fix.asked_again() and looks._meeting, "its entity isn't here: nothing to draw, looked for again soon")
	fix.add(99, 1, Vector2(3, 9))
	looks._meet_again()
	check(fix.asked_again() and int(world.working[99]) == OFF, "it came: frozen")
	check(not looks._meeting, "and nobody left to look for")

	check(all.size() == 3 and looks.frozen.size() == 3, "the list given stays the giver's")
	looks.reset()
	looks.frost_on = false
	looks.heard_frozen(all, [12])
	check(looks.frozen.is_empty(), "--frozen-look=off: none")
	world.queue_free()
	await process_frame
	print("frozen_cells_test: %s" % ("PASS" if fails == 0 else "FAILS %d" % fails))
	quit(1 if fails else 0)
