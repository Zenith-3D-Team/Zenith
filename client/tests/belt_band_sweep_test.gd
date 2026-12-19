extends SceneTree
## The owner, close over a bus: science packs drawn as plain boxes (LOD2) or glassless (LOD1) between proper
## flasks on the same belt at the same distance. A moving item's distance band (full model, merged LOD1, box
## LOD2: ItemCards band keys) was picked when its lane was read or the LOD anchor moved 4 tiles; an item on a
## straight run has one record for the whole run (Job._plan), so items that came from far along a quiet bus
## kept the far band's mesh right up to the camera. Now (--belt-band-sweep, the default) a slice of the items
## a job has its band picked again where it is drawn now (Job._sweep_bands).
##
## A straight line of 1-tile lanes running east past the LOD anchor, items (single and piled) read once at its
## far west end and never again; a packed lane near the anchor drawn as a lattice. As the items arrive, every
## item's band must be the one its drawn place's distance gives (away from the band edges), the lattice lane's
## too, so the same item on a sim lane, a pile and a lattice lane is drawn with the same mesh near the anchor;
## the old way (=off) must show the stale far bands, so the check is known to catch them.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_band_sweep_test.gd

const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltLattice := preload("res://scripts/world/belt_lattice.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const LANES := 80
const Y := 10.0
const SPEED := 24  # 1/256 tile a tick (express)
const ANCHOR := Vector3(70.0, 0.0, Y)
const D1 := 10.0
const D2 := 25.0
const LAT_Y := 12.0  # the packed lane's row
const LAT_X := 68  # its tile

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


## A 1-tile lane running east from `en_x` to `en_x + 1` on row `y`.
func _lane(key: int, en_x: float, y: float, nxt: int) -> Array:
	var yy := roundi(y * 256.0)
	return [key, 1, 256, SPEED, roundi((en_x + 1.0) * 256.0), yy, roundi((en_x + 0.5) * 256.0), yy,
		roundi(en_x * 256.0), yy, 0, nxt]


func _feed(items: Node3D, k: int, extra: Dictionary) -> void:
	var m := {"t": "bs", "k": k, "p": 6, "w": 100, "fx": 40 * 256, "fy": roundi(Y * 256.0), "fr": 60}
	m.merge(extra, true)
	items.handle(m)
	_pin_lod(items)
	items._process(1.0 / 60.0)


## The LOD anchor and band edges the job takes (as _update_item_lods leaves them; no camera in the test).
func _pin_lod(items) -> void:
	items._lod_square = Vector3(40.0, Y, 60.0)
	items._lod_anchor_pos = ANCHOR
	items._cards._lod_d1 = D1
	items._cards._lod_d2 = D2
	items._cards.split_bands = true  # (as _ready sets them: the test runs before the tree's ready)
	items._lat_cards.split_bands = true
	# Item 1 drawn as a model (a card's look has no turns and no bands: the test has no model files).
	var look: Array = items._known.get(1, [])
	if look.is_empty() or not bool(look[1]):
		items._known[1] = [look[0] if look.size() > 0 else 0.0, true, look[2] if look.size() > 2 else 0.0, 1]
		items._known_ver += 1


## The band an item `d` tiles from the anchor has, or -1 near an edge (hysteresis, jitter, a sweep's travel).
static func _band_want(uid: int, d: float) -> int:
	var jit := ItemCards._lod_jitters(D1, D2)
	var b := BeltLattice.band_for_dist(uid, d, D1, D2, jit, -1)
	var margin := ItemCards.band_hyst + 1.5
	for dd in [-margin, margin]:
		if BeltLattice.band_for_dist(uid, d + dd, D1, D2, jit, -1) != b:
			return -1
	return b


## An item's kind key (-1: none or an icon), from the GDScript job's items or the C++ drawing's.
static func _key_of(items, native: bool, uid: int) -> int:
	if native:
		var d = items._state.draw
		return int(d.key_of(uid)) if d != null and d.has_item(uid) else -1
	var it = items._state.items.get(uid)
	return int(it.key) if it != null else -1


## Runs the line; returns [items checked near (band 0 wanted), wrong bands, far bands seen at the start,
## lattice kinds drawn near with a far band, lattice records near].
func _run(native: bool, sweep: bool) -> Array:
	BeltItems.State.draw_native = native
	BeltItems.State.lattice_native = native
	BeltItems.State.force_gd = not native
	BeltItems.Job.band_sweep = sweep
	Settings.temporal_mv_override = 0
	var items := BeltItems.new()
	root.add_child(items)
	items._sync = true
	items.watch_all = true
	var lm: Array = []
	var sl: Array = []
	var uids: Array = []
	for b in LANES:
		var key := (b + 1) * 8 + 1
		var nxt := (b + 2) * 8 + 1 if b + 1 < LANES else 0
		lm.append_array(_lane(key, float(b), Y, nxt))
	# Items on the line's first 6 tiles: two a tile (not packed: simulated), some piled.
	for b in 6:
		var key := (b + 1) * 8 + 1
		sl.append_array([key, 1000, 2])
		for i in 2:
			var uid := (b + 1) * 100 + i
			sl.append_array([uid, 1, 32 + i * 128, 1 + (b + i) % 3])
			uids.append(uid)
	# The packed lane near the anchor: 4 items, every gap 64, standing (its exit leads nowhere).
	var lat_key := 9000 * 8 + 1
	lm.append_array(_lane(lat_key, float(LAT_X), LAT_Y, -1))
	sl.append_array([lat_key, 1000, 4])
	for i in 4:
		sl.append_array([90000 + i, 1, 32 + i * 64, 1])
	_feed(items, 1000, {"lm": lm, "sl": sl})
	for u in uids:
		items.position_of(u)  # (watched from now on)
	var checked := 0
	var wrong := 0
	var far_start := 0
	var lat_far := 0
	var lat_near := 0
	var k := 1001
	for t in 900:
		_feed(items, k, {})
		k += 1
		if t % 8 != 0 or t < 16:
			continue
		for u: int in uids:
			var key := _key_of(items, native, u)
			var p = items.position_of(u)
			if key < 0 or p == null:
				continue
			var want := _band_want(u, (p as Vector3).distance_to(ANCHOR))
			if want < 0:
				continue
			var got := ItemCards.band_of(key)
			if t < 40 and got > 0:
				far_start += 1
			if want == 0:
				checked += 1
				if got != 0:
					wrong += 1
		for band in [1, 2]:
			for e in items.drawn_lattice(ItemCards.band_key(1, band)):
				if e != null:
					lat_far += 1
		for e in items.drawn_lattice(1):
			if e != null and absf((e[0] as Vector3).z - (LAT_Y + 0.0)) < 1.0:
				lat_near += 1
	items.queue_free()
	return [checked, wrong, far_start, lat_far, lat_near]


func _initialize() -> void:
	NativeLibrary.ensure()
	var was_native := BeltItems.State.draw_native
	var was_lat_native := BeltItems.State.lattice_native
	var was_gd := BeltItems.State.force_gd
	var was_sweep := BeltItems.Job.band_sweep
	var was_mv := Settings.temporal_mv_override
	var ways: Array = [true] if ClassDB.class_exists(&"BeltLatticeNative") and ClassDB.class_exists(&"BeltDrawNative") else []
	if ways.is_empty():
		print("belt_band_sweep_test: no native library loaded: skipped")
	for native: bool in ways:
		var what := "C++" if native else "GDScript"
		var r := _run(native, true)
		print("%s, sweep: %d near items checked, %d wrong band, %d far at the start, lattice %d near / %d far-band records" % [what, r[0], r[1], r[2], r[4], r[3]])
		check(int(r[0]) > 0 and int(r[2]) > 0, "%s: items started far and arrived near the anchor (%d checked, %d far at the start)" % [what, r[0], r[2]])
		check(int(r[1]) == 0, "%s: every item near the anchor drawn with the near band's mesh (%d of %d wrong)" % [what, r[1], r[0]])
		check(int(r[4]) > 0 and int(r[3]) == 0, "%s: the packed lane near the anchor drawn with the near band too (%d near, %d far-band records)" % [what, r[4], r[3]])
		var old := _run(native, false)
		print("%s, =off (as before): %d near items checked, %d wrong band" % [what, old[0], old[1]])
		check(int(old[1]) > 0, "%s: the old way's stale far bands are seen (so the check catches them): %d wrong" % [what, old[1]])
	BeltItems.State.draw_native = was_native
	BeltItems.State.lattice_native = was_lat_native
	BeltItems.State.force_gd = was_gd
	BeltItems.Job.band_sweep = was_sweep
	Settings.temporal_mv_override = was_mv
	print("belt_band_sweep_test: %s" % ("PASS" if fails == 0 else "%d FAIL" % fails))
	quit(1 if fails > 0 else 0)
