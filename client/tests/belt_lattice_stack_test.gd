extends SceneTree
## The owner: stacked items on a packed bus "turn into non-stacked" at a spot along each lane: "the way the group
## moves forward together, it doesn't move the stack up". A packed lane drawn as a lattice (belt_lattice.gd) had
## piles as high as its last read said (_stack_of), and a moving packed lane is seldom read: a lane read while its
## items were single stayed flat while stacks moved onto it, until a read came (--belt-draw-lattice-stack=read).
## Now (stack_sim, the default) its piles are as high as the simulation's items on it, and a lane with stacks of
## different heights on it is left to the simulation, which draws each item's own pile.
##
## A ring of 8 packed lanes moving east, 4 items each: lanes 0-5 stacks of 4, lanes 6-7 single items, each lane
## read once at the start and never again. As the row moves on, every place the lattice draws must be as high as
## the items the simulation has there (by their drawn positions, position_of), with the C++ and GDScript drawing,
## (and the C++ and GDScript simulations' lane_fronts) through the records (drawn_lattice) and the motion-vector buffers (BeltMv, as with TAA or DLSS); the old way
## (=read) must show the stale piles, so the check is known to catch them.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_lattice_stack_test.gd

const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltLattice := preload("res://scripts/world/belt_lattice.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const LANES := 8
const SINGLE_FROM := 6  # lanes from this one on carry single items
const PER := 4

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _lane(key: int, ex: float, en_x: float, nxt: int) -> Array:
	return [key, 1, 256, 8, roundi(ex * 256.0), 10 * 256, roundi((ex + en_x) * 128.0), 10 * 256,
		roundi(en_x * 256.0), 10 * 256, 0, nxt]


func _feed(items: Node3D, k: int, extra: Dictionary) -> void:
	var m := {"t": "bs", "k": k, "p": 6, "w": 100, "fx": 0, "fy": 10 * 256, "fr": 40}
	m.merge(extra, true)
	items.handle(m)
	items._process(1.0 / 60.0)


static func _uid(b: int, i: int) -> int:
	return (b + 1) * 100 + i


## The lane a drawn x is on (lane b from x 1 + b to 2 + b), -1 too near an end to tell.
static func _lane_at(x: float) -> int:
	var f := x - 1.0
	if absf(f - roundf(f)) < 0.02:
		return -1
	var b := floori(f)
	return b if b >= 0 and b < LANES else -1


## How high the piles drawn on each lane are: lane -> {height: count}, from [position, ...] entries.
static func _heights(points: Array) -> Dictionary:
	var by := {}
	for p: Vector3 in points:
		var kx := Vector2i(roundi(p.x * 64.0), roundi(p.z * 64.0))
		if not by.has(kx):
			by[kx] = [p, 0]
		by[kx][1] += 1
	var out := {}
	for kx in by:
		var b := _lane_at((by[kx][0] as Vector3).x)
		if b < 0:
			continue
		if not out.has(b):
			out[b] = {}
		out[b][by[kx][1]] = int(out[b].get(by[kx][1], 0)) + 1
	return out


func _lattice_points(items) -> Array:
	var out: Array = []
	for kk in [1, -2]:
		for e in items.drawn_lattice(kk):
			if e != null:
				out.append(e[0])
	return out


## What the motion-vector buffers draw of the lattice: the instances the kind's MultiMesh shows; a kind with no
## slot moving is drawn from its records again (BeltMv's restore), as drawn_lattice reads them.
func _mv_points(items) -> Array:
	var out: Array = []
	for kk in [1, -2]:
		var mmi: MultiMeshInstance3D = items._lat_cards._kinds.get(kk)
		if mmi == null:
			continue
		if items._mv.get_moving_count(true, kk) == 0:
			for e in items.drawn_lattice(kk):
				if e != null:
					out.append(e[0])
			continue
		var buf: PackedFloat32Array = items._mv.get_buf(true, kk)
		var shown := mini(buf.size(), mmi.multimesh.visible_instance_count * 16)
		for i in range(0, shown, 16):
			if buf[i + 15] > 1.0e19:
				continue
			out.append(Vector3(buf[i + 3], buf[i + 7], buf[i + 11]))
	return out


## Runs the ring; returns [places checked, places drawn at the wrong height, lattice lanes seen holding singles
## that started stacked or the other way round].
func _run(native: bool, mv: bool, stack_sim: bool) -> Array:
	BeltItems.State.draw_native = native
	BeltItems.State.lattice_native = native
	BeltItems.State.force_gd = not native  # (the GDScript twins: belt_sim.gd's lane_fronts too)
	BeltLattice.stack_sim = stack_sim
	Settings.temporal_mv_override = 1 if mv else 0
	var items := BeltItems.new()
	root.add_child(items)
	items._sync = true
	items.watch_all = true
	var lm: Array = []
	var sl: Array = []
	var stack_of := {}
	for b in LANES:
		var key := (b + 1) * 8 + 1
		var nxt := (b + 2) * 8 + 1 if b + 1 < LANES else 9
		lm.append_array(_lane(key, 2.0 + b, 1.0 + b, nxt))
		sl.append_array([key, 1000, PER])
		var st := 1 if b >= SINGLE_FROM else 4
		for i in PER:
			sl.append_array([_uid(b, i), 1, 32 + i * 64, st])
			stack_of[_uid(b, i)] = st
	_feed(items, 1000, {"lm": lm, "sl": sl})
	for u in stack_of:
		items.position_of(u)  # (watched from now on)
	var checked := 0
	var wrong := 0
	var moved := 0
	var k := 1001
	for t in 520:
		_feed(items, k, {})
		k += 1
		if t < 40 or t % 8 != 0:
			continue
		# What the simulation's items on each lane are piled as, where they are drawn now.
		var want := {}
		for u in stack_of:
			var p = items.position_of(u)
			if p == null:
				continue
			var b := _lane_at((p as Vector3).x)
			if b < 0:
				continue
			if not want.has(b):
				want[b] = {}
			want[b][stack_of[u]] = true
		var drawn := _heights(_mv_points(items) if mv else _lattice_points(items))
		for b: int in drawn:
			if not want.has(b) or (want[b] as Dictionary).size() != 1:
				continue  # (items of both heights on it, or none placed: nothing to say)
			var h: int = (want[b] as Dictionary).keys()[0]
			if (b >= SINGLE_FROM) != (h == 1):
				moved += 1
			for height: int in drawn[b]:
				checked += 1
				if height != h:
					wrong += 1
	items.queue_free()
	return [checked, wrong, moved]


func _initialize() -> void:
	NativeLibrary.ensure()
	var was_native := BeltItems.State.draw_native
	var was_lat_native := BeltItems.State.lattice_native
	var was_gd := BeltItems.State.force_gd
	var was_stack := BeltLattice.stack_sim
	var was_mv := Settings.temporal_mv_override
	var nat_ok := ClassDB.class_exists(&"BeltLatticeNative") and ClassDB.class_exists(&"BeltDrawNative")
	var ways: Array = [false]
	if nat_ok:
		ways.append(true)
	else:
		print("belt_lattice_stack_test: no native library loaded: C++ drawing skipped")
	for native: bool in ways:
		for mv: bool in [false, true]:
			var what := "%s, %s" % ["C++" if native else "GDScript", "motion vectors" if mv else "records"]
			var r := _run(native, mv, true)
			print("%s, stack_sim: %d places checked, %d wrong, %d with the other group's items" % [what, r[0], r[1], r[2]])
			check(int(r[0]) > 0 and int(r[2]) > 0, "%s: the row moved lattice lanes onto the other group's items (%d places, %d moved)" % [what, r[0], r[2]])
			check(int(r[1]) == 0, "%s: piles drawn as high as the items there as the row moves on (%d of %d wrong)" % [what, r[1], r[0]])
			var old := _run(native, mv, false)
			print("%s, =read (as before): %d places checked, %d wrong" % [what, old[0], old[1]])
			check(int(old[1]) > 0, "%s: the old way's stale piles are seen (so the check catches them): %d wrong" % [what, old[1]])
	BeltItems.State.draw_native = was_native
	BeltItems.State.lattice_native = was_lat_native
	BeltItems.State.force_gd = was_gd
	BeltLattice.stack_sim = was_stack
	Settings.temporal_mv_override = was_mv
	print("belt_lattice_stack_test: %s" % ("PASS" if fails == 0 else "%d FAIL" % fails))
	quit(1 if fails > 0 else 0)
