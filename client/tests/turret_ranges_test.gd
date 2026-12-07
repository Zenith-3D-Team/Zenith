extends SceneTree
## B2's turret ranges (turret_ranges.gd): the rings' union laid as trapezoids covers each ring's area
## once (overlaps don't stack), leaves a min range's hole out and keeps a turn range's sector; the
## rings shown are the held turret's and the nearest of its kind, capped; eprops gives the reach.
##   godot --headless --audio-driver Dummy --path client -s res://tests/turret_ranges_test.gd

const TurretRanges := preload("res://scripts/player/turret_ranges.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _near(a: float, b: float, tol: float) -> bool:
	return absf(a - b) <= tol * absf(b)


func _init() -> void:
	var eprops := {
		10: {"x": {"tr": 18}},
		11: {"x": {"tr": 30, "tmr": 6, "ttr": 1.0 / 3.0, "tbd": 1}},
		12: {"x": {"tr": 24}},
		13: {"x": {"cw": 9}},
	}
	check(TurretRanges.reach_of(10, eprops) == Vector3(18, 0, 1), "a gun turret's reach: %s" % TurretRanges.reach_of(10, eprops))
	check(TurretRanges.reach_of(11, eprops).is_equal_approx(Vector3(30, 6, 1.0 / 3.0)), "a flamethrower's: range, hole, sector")
	check(TurretRanges.reach_of(13, eprops).x == 0.0 and TurretRanges.reach_of(99, eprops).x == 0.0, "no range without `tr`")

	# One disc: its area.
	var one := TurretRanges.union_rows([TurretRanges.ring(Vector2(5, 5), Vector3(18, 0, 1), 0)])
	var disc := PI * 18.0 * 18.0
	check(_near(TurretRanges.area_of(one), disc, 0.01), "one ring covers pi r^2: %f vs %f" % [TurretRanges.area_of(one), disc])
	# Two overlapping discs: the union, not the sum (the lens counted once).
	var d := 18.0
	var lens := 2.0 * 18.0 * 18.0 * acos(d / 36.0) - d * 0.5 * sqrt(4.0 * 18.0 * 18.0 - d * d)
	var two := TurretRanges.union_rows([TurretRanges.ring(Vector2(0, 0), Vector3(18, 0, 1), 0), TurretRanges.ring(Vector2(d, 0), Vector3(18, 0, 1), 0)])
	check(_near(TurretRanges.area_of(two), 2.0 * disc - lens, 0.01), "two overlapping rings: one tint, %f vs %f" % [TurretRanges.area_of(two), 2.0 * disc - lens])
	var overlap := 0
	for i in range(0, two.size(), 4):
		for j in range(i + 4, two.size(), 4):
			if is_equal_approx(two[i].y, two[j].y) and two[i].x < two[j + 1].x - 0.001 and two[j].x < two[i + 1].x - 0.001:
				overlap += 1
	check(overlap == 0, "no trapezoids of a row overlap: %d" % overlap)
	if overlap > 0:
		for i in range(0, two.size(), 4):
			for j in range(i + 4, two.size(), 4):
				if is_equal_approx(two[i].y, two[j].y) and two[i].x < two[j + 1].x - 0.001 and two[j].x < two[i + 1].x - 0.001:
					print("  overlap: ", two.slice(i, i + 4), " ", two.slice(j, j + 4))
	# A min range: the hole left out.
	var holed := TurretRanges.union_rows([TurretRanges.ring(Vector2.ZERO, Vector3(30, 6, 1), 0)])
	var annulus := PI * (30.0 * 30.0 - 6.0 * 6.0)
	check(_near(TurretRanges.area_of(holed), annulus, 0.015), "a min range's hole is left out: %f vs %f" % [TurretRanges.area_of(holed), annulus])
	# A third of a turn facing north: a third of the annulus, all of it north of the centre's row... mostly.
	var sector := TurretRanges.union_rows([TurretRanges.ring(Vector2.ZERO, Vector3(30, 6, 1.0 / 3.0), 0)])
	check(_near(TurretRanges.area_of(sector), annulus / 3.0, 0.02), "a turn range's sector: %f vs %f" % [TurretRanges.area_of(sector), annulus / 3.0])
	var south := 0.0
	for i in range(0, sector.size(), 4):
		south = maxf(south, sector[i + 3].y)
	check(south < 0.01, "facing north, the sector lies north (y < 0): reaches y %f" % south)
	# Facing east (direction 4): the sector lies east.
	var east := TurretRanges.union_rows([TurretRanges.ring(Vector2.ZERO, Vector3(30, 0, 0.25), 4)])
	var west := INF
	for i in range(0, east.size(), 4):
		west = minf(west, minf(east[i].x, east[i + 3].x))
	check(west > -0.01 and _near(TurretRanges.area_of(east), PI * 900.0 / 4.0, 0.02), "facing east, a quarter turn lies east: x from %f, area %f" % [west, TurretRanges.area_of(east)])
	# More than half a turn: three quarters of the disc.
	var wide := TurretRanges.union_rows([TurretRanges.ring(Vector2.ZERO, Vector3(20, 0, 0.75), 0)])
	check(_near(TurretRanges.area_of(wide), PI * 400.0 * 0.75, 0.02), "three quarters of a turn: %f vs %f" % [TurretRanges.area_of(wide), PI * 300.0])

	# Which rings: the held one, then the nearest of its kind, capped; another kind left out; one
	# standing where the held one is not twice.
	var own := [TurretRanges.ring(Vector2(0, 0), Vector3(18, 0, 1), 0)]
	var near := [[10, Vector2(40, 0), 0], [12, Vector2(3, 0), 0], [10, Vector2(10, 0), 0], [10, Vector2(0, 0), 0], [10, Vector2(-20, 0), 0]]
	var picked := TurretRanges.pick(own, near, {10: true}, Vector2.ZERO, eprops, 3)
	var at: Array = picked.map(func(r: Array) -> Vector2: return r[0])
	check(at == [Vector2(0, 0), Vector2(10, 0), Vector2(-20, 0)], "the held ring, then its kind's nearest, capped at 3: %s" % [at])
	var every := TurretRanges.pick([], near, {}, Vector2.ZERO, eprops, 48)
	check(every.size() == 5 and float(every[0][1]) == 18.0 and float(every[1][1]) == 24.0, "Alt-mode: every kind, nearest first: %s" % [every.map(func(r: Array) -> Vector2: return r[0])])
	check(TurretRanges.window_of(18) == 2 and TurretRanges.window_of(224) == 4, "the chunks looked at grow with the range, capped")

	print("TURRET RANGES FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
