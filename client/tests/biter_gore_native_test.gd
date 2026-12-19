extends SceneTree
## Deterministic C++ behavior & buffer checks for BiterGoreNative through Immersive Enemies' biter_gore.gd.
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/biter_gore_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const AddonSources := preload("res://tests/addon_sources.gd")

const TOL := 1e-5

var passes := 0
var fails := 0


class FakeCreatures:
	extends RefCounted
	var hilly := false

	func ground_height(x: float, z: float) -> float:
		return (sin(x * 0.7) * cos(z * 0.5) * 0.6) if hilly else 0.0

	func ground_normal(_x: float, _z: float) -> Vector3:
		return Vector3.UP


class FakeApi:
	extends RefCounted
	var creatures := FakeCreatures.new()


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _initialize() -> void:
	print("--- Running biter_gore_native_test ---")
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BiterGoreNative"):
		print("biter_gore_native_test: BiterGoreNative not built, skipped")
		quit(0)
		return
	if AddonSources.find("immersive-enemies") == "":
		print("biter_gore_native_test: " + AddonSources.skip_note("immersive-enemies"))
		quit(1 if AddonSources.required() else 0)
		return
	for hilly in [false, true]:
		_test_flight(hilly)
	_test_decals()
	print("biter_gore_native_test: %d passed, %d failed" % [passes, fails])
	quit(0 if fails == 0 else 1)


func _pair(hilly: bool) -> Array:
	var api := FakeApi.new()
	api.creatures.hilly = hilly
	var root := Node3D.new()
	root.name = "R"
	get_root().add_child(root)
	var gore_script: GDScript = load(AddonSources.file("immersive-enemies", "scripts/biter_gore.gd"))
	var a = gore_script.new(api, root)
	var b = gore_script.new(api, root)
	var nat_a: Object = ClassDB.instantiate("BiterGoreNative")
	var nat_b: Object = ClassDB.instantiate("BiterGoreNative")
	nat_a.call("set_seed", 4242)
	nat_b.call("set_seed", 4242)
	a.set_native(nat_a)
	b.set_native(nat_b)
	a._rng.seed = 1234
	b._rng.seed = 1234
	return [a, b]


func _maxdiff(x: PackedFloat32Array, y: PackedFloat32Array) -> float:
	var n: int = mini(x.size(), y.size())
	var m := 0.0
	for i in n:
		m = maxf(m, absf(x[i] - y[i]))
	return m


func _all_finite(buf: PackedFloat32Array, vis_count: int) -> bool:
	var n: int = mini(buf.size(), vis_count * 16)
	for i in n:
		if not is_finite(buf[i]):
			return false
	return buf.size() >= vis_count * 16


func _test_flight(hilly: bool) -> void:
	var p := _pair(hilly)
	var a = p[0]
	var b = p[1]
	for g in p:
		for j in 6:
			var pos := Vector3(float(j) * 1.7, 0.4, float(j) * -0.9)
			g.on_died({"name": "big-biter", "pos": pos, "cause_pos": pos + Vector3(2, 0, 1), "damage_type": "explosion", "dmg": 900, "src": "rocket"})
			g.on_died({"name": "biter-spawner", "pos": pos, "damage_type": "physical", "dmg": 100})
			g.spawn_burn_flame(pos, 1.0, 0.5)
			g.spawn_decay_dust(pos, 1.0)
	check(int(a._nat.call("droplet_count")) > 0 and int(a._nat.call("gib_count")) > 0, "hilly=%s seeded droplets & gibs" % hilly)
	var t_nat := 0.0
	var peak_gibs := 0
	var peak_drops := 0
	var max_diff := 0.0
	for f in 150:
		var t0 := Time.get_ticks_usec()
		a.step(1.0 / 60.0)
		var t1 := Time.get_ticks_usec()
		b.step(1.0 / 60.0)
		t_nat += float(t1 - t0)
		peak_gibs = maxi(peak_gibs, int(a._nat.call("gib_count")))
		peak_drops = maxi(peak_drops, int(a._nat.call("droplet_count")))
		if f % 25 == 0:
			var ad: int = int(a._nat.call("droplet_visible"))
			var bd: int = int(b._nat.call("droplet_visible"))
			check(ad == bd and _all_finite(a._nat.call("droplet_buffer"), ad), "hilly=%s f%d droplets finite (%d)" % [hilly, f, ad])
			max_diff = maxf(max_diff, _maxdiff(a._nat.call("droplet_buffer"), b._nat.call("droplet_buffer")))
			for k in 3:
				var ak: int = int(a._nat.call("gib_visible", k))
				var bk: int = int(b._nat.call("gib_visible", k))
				check(ak == bk and _all_finite(a._nat.call("gib_buffer", k), ak), "hilly=%s f%d gib%d finite (%d)" % [hilly, f, k, ak])
				max_diff = maxf(max_diff, _maxdiff(a._nat.call("gib_buffer", k), b._nat.call("gib_buffer", k)))
	check(peak_gibs > 0 and peak_drops > 0 and max_diff < TOL, "hilly=%s flight deterministic diff=%.6f" % [hilly, max_diff])
	print("hilly=%s: 150 frames native %.2f ms/frame, peak %d gibs, %d droplets" % [hilly, t_nat / 150000.0, peak_gibs, peak_drops])
	a.dispose()
	b.dispose()


func _test_decals() -> void:
	var p := _pair(false)
	var a = p[0]
	for j in 600:
		a.spawn_smear(Vector3(float(j % 30), 0.0, float(j / 30)), 6.0, 1.0)
	check(a._decal_count == a.MAX_DECALS and a._decals_mmi.visible, "600 smears fill decal cap cleanly")
	for f in 40:
		a.step(1.0)
		var buf: PackedFloat32Array = a._nat.call("decal_buffer")
		check(_all_finite(buf, a.MAX_DECALS), "decals f%d buffer finite" % f)
	check(not a._decals_mmi.visible and a._decal_active == 0, "decals hidden after their life")
	a.dispose()
	p[1].dispose()
