extends SceneTree
## HelicopterRevival's helicopters (helicopters.gd) from stand-in `mv` messages: the mod's cars as Factorio 2.1
## placed them (base, body, rotor, shadow), climbing, flying, landing.
## Run via --headless --audio-driver Dummy --path client -s res://tests/helicopters_test.gd.

const TestEnv := preload("res://tests/test_env.gd")
const Avatar := preload("res://scripts/player/avatar.gd")
const Helicopters := preload("res://scripts/world/helicopters.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Movers := preload("res://scripts/world/movers.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")

const NAMES := ["heli-entity-_-", "heli-body-entity-_-", "rotor-entity-_-", "heli-shadow-entity-_-",
	"rotor-shadow-entity-_-", "heli-burner-entity-_-"]

var fails := 0
var tick := 1000


## One helicopter as the mod's script keeps it.
class Fake:
	var unit := 0  # its cars are unit .. unit + 5
	var proto := 0  # their prototypes likewise
	var at := Vector2.ZERO
	var speed := Vector2.ZERO  # tiles a tick
	var height := 0.0
	var climb := 0.0
	var bob := 0.0
	var turned := 0.0
	var rpf := 0.0

	func run(ticks: int, top := 5.0) -> void:
		for i in ticks:
			at += speed
			height = clampf(height + climb, 0.0, top)
			turned = fposmod(turned + rpf, 1.0)

	func records() -> Array:
		var base := at - Vector2(0.0, height)
		var shadow := base + speed + Vector2(height + bob, height)
		var body := base + speed + Vector2(0.0, 5.0 - bob)
		var spots := [base, body, body + Vector2(0.0, 0.1), shadow, shadow, base + Vector2(0.0, 1.3)]
		var out := []
		for i in 6:
			out.append([unit + i, proto + i, roundi(spots[i].x * 256.0), roundi(spots[i].y * 256.0),
				roundi(floorf(turned * 64.0) / 64.0 * 1000.0) if i in [2, 4] else 250])
		return out


func _initialize() -> void:
	TestEnv.isolate("helicopters-test")
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _layer() -> Movers:
	var protos := ProtoDB.new()
	var rows := [[30, "car", "car", -0.7, -1.0, 0.7, 1.0, 1, 1, 1, 1, 1]]
	for k in 2:
		for i in 6:
			rows.append([10 + k * 6 + i, ["", "scout-"][k] + NAMES[i], "car", -1.0, -1.0, 1.0, 1.0, 1, 1, 1, 1, 1])
	protos.add_entities(rows)
	var movers := Movers.new()
	movers.protos = protos
	root.add_child(movers)
	movers.set_process(false)
	movers.vehicles.set_process(false)
	return movers


func _fly(movers: Movers, helis: Array, ticks: int, edit := Callable()) -> void:
	for i in ticks / 2:
		tick += 2
		var list := []
		for h: Fake in helis:
			h.run(2)
			list.append_array(h.records())
		if edit.is_valid():
			list = list.filter(edit)
		movers.handle({"t": "mv", "k": tick, "p": 2, "part": 1, "parts": 1, "l": list})
		for f in 2:
			movers._process_movers(1.0 / 60.0)
			# No model here: as if the pack had one, with a rotor.
			for h: Fake in helis:
				var m = movers._movers.get(h.unit)
				if m != null:
					m.card = null


func _rotor(movers: Movers, unit: int, kind: String) -> MeshInstance3D:
	var part := ModelLibrary._new_part("anim_" + kind, Transform3D(Basis.IDENTITY, Vector3(0.0, 2.0, 0.5)))
	var mi := MeshInstance3D.new()
	mi.mesh = BoxMesh.new()
	mi.set_meta("part", part)
	movers.node_of(unit).add_child(mi)
	return mi


func _run() -> void:
	_names()
	_flight()
	_edges()
	_off()
	print("helicopters_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(0 if fails == 0 else 1)


func _names() -> void:
	_check(Helicopters.part_of("heli-entity-_-") == Helicopters.BASE and Helicopters.part_of("scout-heli-entity-_-") == Helicopters.BASE,
		"the ridden cars")
	_check(Helicopters.part_of("scout-rotor-shadow-entity-_-") == "rotor-shadow-entity-_-"
		and Helicopters.part_of("x-rotor-entity-_-") == Helicopters.ROTOR, "rotor and its shadow told apart")
	_check(Helicopters.part_of("car") == "" and Helicopters.part_of("helicopter") == "", "other cars are left alone")


func _flight() -> void:
	var movers := _layer()
	movers.avatar = Avatar.new()
	movers.avatar.vehicle = 200
	movers.driven = 200
	var a := Fake.new()
	a.unit = 100
	a.proto = 10
	a.at = Vector2(40.0, 60.0)
	var b := Fake.new()  # the scout, on the ground beside it
	b.unit = 200
	b.proto = 16
	b.at = Vector2(46.0, 60.0)
	var both := [a, b]
	_fly(movers, both, 60)
	var node := movers.node_of(100)
	_check(node.position.is_equal_approx(Vector3(40.0, 0.0, 60.0)), "landed: on its spot, %s" % node.position)
	_check(movers._movers[101].lights == null and movers._movers[100].lights != null, "only the ridden car has headlights")
	var rotor := _rotor(movers, 100, "heli_rotor")
	var tail := _rotor(movers, 100, "heli_tail")
	_check(rotor.transform.is_equal_approx(Transform3D.IDENTITY), "rotors still, landed")

	# The engine starts, then it climbs: north in the messages, straight up as drawn.
	a.rpf = 240.0 / 3600.0
	_fly(movers, both, 120)
	_check(not rotor.basis.is_equal_approx(Basis.IDENTITY) and not tail.basis.is_equal_approx(Basis.IDENTITY), "rotors turn")
	_check(rotor.basis.y.is_equal_approx(Vector3.UP) and tail.basis.x.is_equal_approx(Vector3.RIGHT), "about their shafts")
	_check((rotor.transform * Vector3(0.0, 2.0, 0.5)).is_equal_approx(Vector3(0.0, 2.0, 0.5)), "in place")
	var h: Helicopters.Heli = movers.helicopters._helis[100]
	_check(absf(h.spin - a.rpf) < 0.004, "at the mod's speed: %.4f turns a tick" % h.spin)
	a.climb = 0.05
	var top := 0.0
	var steady := true
	var slid := 0.0
	for i in 60:
		_fly(movers, both, 2)
		steady = steady and node.position.y >= top - 0.01
		top = maxf(top, node.position.y)
		slid = maxf(slid, Vector2(node.position.x - 40.0, node.position.z - 60.0).length())
	_check(absf(node.position.y - 5.0) < 0.1 and steady, "climbs steadily to 5 tiles: %.3f" % node.position.y)
	_check(slid < 0.02, "without sliding (%.3f tiles)" % slid)
	_check(movers.node_of(200).position.is_equal_approx(Vector3(46.0, 0.0, 60.0)), "the one beside it stays down")
	_check((movers.position_of(100) as Vector3).y > 4.9, "position_of: where it is drawn")
	_check(movers.avatar.ride_lift == Vector3.ZERO, "the rider of the landed one stays down too")
	movers.driven = 100

	# Flying on, bobbing.
	a.climb = 0.0
	a.speed = Vector2(0.3, 0.1)
	a.bob = 0.12
	var clear := true
	for i in 60:
		_fly(movers, both, 2)
		var p := node.position
		# On the line it flies over, a few ticks behind.
		var past := i > 5
		clear = clear and (not past or (absf(p.y - 5.12) < 0.1 and absf((p.z - 60.0) - (p.x - 40.0) / 3.0) < 0.05))
	_check(clear, "over its spot on the ground while flying: %s" % node.position)
	var over: Vector3 = movers.avatar.camera_lift()
	_check(absf(over.y - 5.12) < 0.1 and absf(over.z - 5.0) < 0.3, "the rider's camera goes along: %s" % over)
	movers.avatar.vehicle = 0
	_check(movers.avatar.camera_lift() == Vector3.ZERO, "on foot again: none")

	# Down again; the rotor runs out.
	a.speed = Vector2.ZERO
	a.bob = 0.0
	a.climb = -0.05
	_fly(movers, both, 140)
	a.rpf = 0.0
	_fly(movers, both, 240)
	_check(node.position.distance_to(Vector3(a.at.x, 0.0, a.at.y)) < 0.05, "lands where its shadow was: %s" % node.position)
	_check(h.spin == 0.0, "the rotor stops")
	movers.avatar.free()
	movers.avatar = null
	movers.remove(100)
	_check(not movers.helicopters._helis.has(100), "forgotten when it goes")
	movers.reset()
	_check(movers.helicopters.is_empty(), "and all with the world")
	movers.free()


func _edges() -> void:
	# Two of a kind side by side, both up: each has its own cars.
	var movers := _layer()
	var a := Fake.new()
	a.unit = 300
	a.proto = 10
	a.at = Vector2(10.0, 10.0)
	a.height = 4.0
	var b := Fake.new()
	b.unit = 306
	b.proto = 10
	b.at = Vector2(12.0, 12.0)
	b.height = 2.0
	_fly(movers, [a, b], 40)
	_check(movers.node_of(300).position.is_equal_approx(Vector3(10.0, 4.0, 10.0))
		and movers.node_of(306).position.is_equal_approx(Vector3(12.0, 2.0, 12.0)), "two close together keep apart")
	# At the edge of what is sent its other cars are missing: it stays as high as it was.
	_fly(movers, [a, b], 40, func(r: Array) -> bool: return r[0] in [300, 306])
	_check(movers.node_of(300).position.is_equal_approx(Vector3(10.0, 4.0, 10.0)), "parts out of range: still up")
	_fly(movers, [a, b], 40)
	_check(movers.helicopters._helis[300].body == 301 and movers.helicopters._helis[300].shadow == 303, "and found again")
	# Without a model: the mod's own picture on a card, left where the mod put it.
	var m = movers._movers[300]
	m.card = MeshInstance3D.new()
	movers.helicopters.step(movers, movers.clock.tick, 1.0 / 60.0)
	_check(movers.helicopters.offset_of(300) == Vector3.ZERO, "a card is left alone")
	m.card.free()
	m.card = null
	movers.free()


func _off() -> void:
	Helicopters.enabled = false
	var movers := _layer()
	var a := Fake.new()
	a.unit = 400
	a.proto = 10
	a.at = Vector2(10.0, 10.0)
	a.height = 4.0
	_fly(movers, [a], 40)
	_check(movers.helicopters.is_empty() and movers.node_of(400).position.is_equal_approx(Vector3(10.0, 0.0, 6.0)),
		"--mod-helicopters=off: north along the ground, as before")
	_check(movers._movers[401].lights != null, "and every car's lights")
	movers.free()
	Helicopters.enabled = true
