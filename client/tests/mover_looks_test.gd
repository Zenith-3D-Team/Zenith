extends SceneTree
## How movers look, from the messages on: a resting biter faces where the game has it (`mv`), cars, tanks and spidertrons
## wear their colour on the parts Factorio tints (`vc`), health and shield bars as rows of pips (`hp`, its `s`), and what
## sticks to a creature (`sk`). Headless, no game.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/mover_looks_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const TestEnv := preload("res://tests/test_env.gd")

const EAST := 250
const BITER := 1
const CAR := 2
const TANK := 3
const SPIDER := 4
const PUMP := 5

var fails := 0
var tick := 1000


func _initialize() -> void:
	TestWatchdog.watch(self)
	TestEnv.isolate("mover-looks-test")
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _run() -> void:
	# (Loaded here, not preloaded: they name the autoloads.)
	var Movers: GDScript = load("res://scripts/world/movers.gd")
	var ProtoDB: GDScript = load("res://scripts/world/protos.gd")
	var ModelLibrary: GDScript = load("res://scripts/world/model_library.gd")
	var protos = ProtoDB.new()
	protos.add_entities([
		[BITER, "medium-biter", "unit", -0.7, -1.5, 0.7, 0.3, 1, 1, 1, 1, 1],
		[CAR, "car", "car", -0.7, -1.0, 0.7, 1.0, 1, 1, 1, 1, 2],
		[TANK, "tank", "car", -0.9, -1.3, 0.9, 1.3, 1, 1, 1, 2, 3],
		[SPIDER, "spidertron", "spider-vehicle", -1.0, -1.0, 1.0, 1.0, 1, 1, 1, 2, 2],
		[PUMP, "pump", "pump", -0.5, -1.0, 0.5, 1.0, 1, 1, 1, 1, 2],
	])
	var movers = Movers.new()
	movers.protos = protos
	root.add_child(movers)
	movers.set_process(false)
	movers.vehicles.set_process(false)

	# The colour may come before the vehicle does.
	movers.handle_colors({"t": "vc", "l": [102, 0xFF331A, 255, 104, 0xFF8000, 128]})
	var list := [[100, BITER, 5120, 5120, EAST], [101, BITER, 5632, 5120, 500], [102, CAR, 6144, 5120, 0],
		[103, TANK, 7168, 5120, 0], [104, SPIDER, 8192, 5120, 0], [105, CAR, 9216, 5120, 0]]
	var until := Time.get_ticks_msec() + 60000
	while Time.get_ticks_msec() < until:
		tick += 2
		movers.handle({"t": "mv", "k": tick, "p": 2, "part": 1, "parts": 1, "l": list})
		movers._process_movers(1.0 / 60.0)
		ModelLibrary.poll()
		if movers.waiting() == 0 and movers._to_dress.is_empty():
			break
		await process_frame  # (the model library shares its work out by the frame)
	_check(movers.waiting() == 0, "the models came: %d waiting" % movers.waiting())
	for i in 40:
		tick += 2
		movers.handle({"t": "mv", "k": tick, "p": 2, "part": 1, "parts": 1, "l": list})
		movers._process_movers(1.0 / 60.0)
	_check(absf(angle_difference(movers.yaw_of(100), -TAU * 0.25)) < 0.01, "a resting biter faces east: %.3f" % movers.yaw_of(100))
	_check(absf(angle_difference(movers.yaw_of(101), PI)) < 0.01, "another south: %.3f" % movers.yaw_of(101))
	# It sets off north, without an orientation: its steps say so; then stands again, looking west.
	for i in 40:
		tick += 2
		list[0] = [100, BITER, 5120, 5120 - 100 * (i + 1)]
		movers.handle({"t": "mv", "k": tick, "p": 2, "part": 1, "parts": 1, "l": list})
		movers._process_movers(1.0 / 60.0)
	_check(absf(angle_difference(movers.yaw_of(100), 0.0)) < 0.2, "walking north it faces north: %.3f" % movers.yaw_of(100))
	list[0] = [100, BITER, 5120, 5120 - 100 * 40, 750]
	for i in 80:
		tick += 2
		movers.handle({"t": "mv", "k": tick, "p": 2, "part": 1, "parts": 1, "l": list})
		movers._process_movers(1.0 / 60.0)
	_check(absf(angle_difference(movers.yaw_of(100), TAU * 0.25)) < 0.05, "standing again it faces west: %.3f" % movers.yaw_of(100))
	_paint(movers)
	_bars(movers, protos)
	_stickers(movers)
	print("mover_looks_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(0 if fails == 0 else 1)


## The paint each mesh under `unit` was given ([colour, from], the last) and the cells its materials paint, together.
func _paint_of(movers, unit: int) -> Array:
	var out := [null, null, 0, 0, 0]  # [4]: the cells of the model's own `vehicle_paint` material
	for child in movers.node_of(unit).get_children():
		if not (child is GeometryInstance3D):
			continue
		var inst := child as GeometryInstance3D
		var colour: Variant = inst.get_instance_shader_parameter(&"f3d_paint")
		if colour != null:
			out[0] = colour
			out[1] = inst.get_instance_shader_parameter(&"f3d_paint_from")
			out[3] += 1
		var mesh: Mesh = inst.mesh if inst is MeshInstance3D else null
		for i in (mesh.get_surface_count() if mesh != null else 0):
			var m := mesh.surface_get_material(i) as ShaderMaterial
			var cells: Variant = m.get_shader_parameter(&"vehicle_paint_cells") if m != null else null
			var own: bool = m != null and m.resource_name.to_lower().begins_with("vehicle_paint")
			out[4 if own else 2] |= int(cells) if cells != null else 0
	return out


func _paint(movers) -> void:
	var red := _paint_of(movers, 102)
	_check(red[0] is Color and (red[0] as Color).is_equal_approx(Color8(255, 51, 26)) and is_equal_approx(float(red[1]), -3100.0),
		"a car painted red wears it, laid on whole: %s" % [red])
	_check(red[2] == 1 << 8 and red[3] > 5 and red[4] == 0xFFFF,
		"on the plates its picture's cell 8 colours and all over its paint material, all its parts told: %s" % [red])
	var orange := _paint_of(movers, 104)
	_check(orange[0] is Color and (orange[0] as Color).is_equal_approx(Color8(255, 128, 0)) and absf(float(orange[1]) + 3050.2) < 0.1,
		"a new spidertron is orange, half laid on: %s" % [orange])
	_check(orange[2] == 1 << 4 | 1 << 5 and orange[4] == 0xFFFF, "on its shell and legs, and all over its paint material: %s" % [orange])
	_check(_paint_of(movers, 103)[0] == null and _paint_of(movers, 105)[0] == null, "a vehicle without a colour stays bare")
	movers.handle_colors({"t": "vc", "l": [103, 0x1A4DFF, 255, 102, -1, 0]})
	var blue := _paint_of(movers, 103)
	_check(blue[0] is Color and (blue[0] as Color).is_equal_approx(Color8(26, 77, 255)) and blue[2] == 1 << 0 | 1 << 8 and blue[4] == 0xFFFF, "a tank turned blue: %s" % [blue])
	_check(float(_paint_of(movers, 102)[1]) > -1500.0, "a car whose colour was taken off is bare again: %s" % [_paint_of(movers, 102)])


## The character's own shield bar (`me`, every tick): none while it is unseen (the remote view on another surface, a
## pod's ride), none left where it died (no `me` comes while it is dead).
func _own_shield(combat) -> void:
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.make_current()
	var avatar = load("res://scripts/player/avatar.gd").new()
	avatar.unit = 9999
	avatar.shield = 0
	avatar.max_shield = 100
	combat.avatar = avatar
	combat._update_pips()
	var seen: int = combat._mover_pips.multimesh.visible_instance_count
	avatar.visible = false
	combat._update_pips()
	var unseen: int = combat._mover_pips.multimesh.visible_instance_count
	_check(seen - unseen == 1, "an unseen character has no shield bar: %d seen, %d unseen" % [seen, unseen])
	avatar.visible = true
	combat.handle_died({"t": "died", "u": 9999, "p": PUMP, "x": 0, "y": 0})
	combat._update_pips()
	var dead: int = combat._mover_pips.multimesh.visible_instance_count
	_check(dead == unseen, "a dead character leaves no shield bar: %d seen, %d dead" % [seen, dead])
	combat.avatar = null
	camera.free()
	avatar.free()


func _bars(movers, protos) -> void:
	var combat = load("res://scripts/world/combat.gd").new()
	var world = load("res://scripts/world/world.gd").new()
	world.protos = protos
	combat.world = world
	combat.movers = movers
	root.add_child(combat)
	combat.set_process(false)
	_check(combat._pips_ready(), "the library packs the pips (a library from before them: rebuild it)")
	if not combat._pips_ready():
		return
	var pump = load("res://scripts/world/world.gd").Rec.new()
	pump.unit = 9
	pump.proto_id = PUMP
	pump.pos = Vector2(30.0, 40.0)
	pump.dir = 4
	world.entities[9] = pump
	combat.handle_health({"t": "hp", "k": 1, "part": 1, "parts": 2, "l": [103, 200, 4242, 500], "s": [7, 1]})
	combat.handle_health({"t": "hp", "k": 1, "part": 2, "parts": 2, "l": [9, 500, 100, 900], "s": [104, 820, 103, 400]})
	_check(combat._health.size() == 4 and combat._shields == {104: 0.82, 103: 0.4}, "hp: health of both parts, shields of the last: %s" % combat._shields)
	var store: RefCounted = movers.records.store()
	_check(store.bars_count() == 1, "one bar stands still, the pump's; what isn't drawn has none: %d" % store.bars_count())
	_check(combat._units.size() == 4 and combat._units.count(103) == 2, "the biter's, the tank's two and the spidertron's move: %s" % combat._units)
	var tank: int = combat._units.find(103) * 4
	_check(combat._dims.slice(tank, tank + 4) == PackedFloat32Array([1.3, -1.0, 1.8, 0.0]) and combat._dims.slice(tank + 4, tank + 8) == PackedFloat32Array([1.3, -1.0, 1.8, 1.0]),
		"a tank's bar is its selection box wide, its shield's a row below: %s" % [combat._dims])
	var down := Basis(Vector3.RIGHT, -PI / 2.0)
	var standing: PackedFloat32Array = store.bars_pack(down, 4)
	_check(int(standing[12]) == 9 and int(standing[13]) == 4 and int(standing[14]) == 1, "half a pump turned east: 4 of 9 pips, yellow: %s" % [standing.slice(12, 15)])
	_check(absf(standing[11] - (40.0 + 0.5 + 3.5 / 32.0)) < 1e-4, "under its side, half a tile from its middle: %.4f" % standing[11])
	_check(not store.bars_changed(), "packed once, it waits for a change")
	var slots: PackedInt32Array = movers.drawn_slots(PackedInt64Array([100, 103, 4242]), combat._feet)
	_check(slots[0] >= 0 and slots[1] == -1 and slots[2] == -2 and combat._feet[1].is_equal_approx(Vector3(28.0, 0.0, 20.0)),
		"a biter by its record, a tank by its node, nobody for one that isn't here: %s %s" % [slots, combat._feet[1]])
	_own_shield(combat)
	combat.handle_died({"t": "died", "u": 9, "p": PUMP, "x": 0, "y": 0})
	_check(store.bars_count() == 0 and store.bars_changed(), "a dead pump's bar goes at once")
	# A wall torn open: some of the new bars at once, the others out of the effects' share over the next frames.
	var budget = load("res://scripts/world/frame_budget.gd")
	budget.test_no_deadline = true
	var hurt: Array = []
	for i in 150:
		var wall = load("res://scripts/world/world.gd").Rec.new()
		wall.unit = 500 + i
		wall.proto_id = PUMP
		wall.pos = Vector2(i, 60.0)
		world.entities[wall.unit] = wall
		hurt.append_array([wall.unit, 500])
	budget.test_next_frame()
	combat.handle_health({"t": "hp", "k": 3, "part": 1, "parts": 1, "l": hurt})
	_check(store.bars_count() == combat.BARS_AT_ONCE and combat._to_place.size() == 150 - combat.BARS_AT_ONCE, "150 new bars: %d with the message" % store.bars_count())
	combat.handle_died({"t": "died", "u": 649, "p": PUMP, "x": 0, "y": 0})
	var calls := 0
	while not combat._to_place.is_empty() and calls < 100:
		budget.test_next_frame()
		combat._place_more()
		calls += 1
	_check(store.bars_count() == 149 and calls <= 30, "the others within %d frames, none for one that died meanwhile: %d" % [calls, store.bars_count()])
	budget.test_no_deadline = false
	# Many walls: a list's worth at a time, none forgotten, and none asked for again but the few looked at.
	var health := {}
	for i in 400:
		health[1000 + i] = 0.5
	for i in 3:
		for unit: int in store.bars_heard(health, {}, 150, 32):
			store.bars_place(unit, Vector3(unit, 0.0, 0.0), Vector3(0.5, 0.5, 1.0))
	_check(store.bars_count() == 400, "400 walls stand after three lists: %d" % store.bars_count())
	_check(store.bars_heard(health, {}, 150, 32).size() == 32, "then 32 a list are looked at again")
	# The worst the bridge remembers, 1,500 standing things: a list, and a frame while the camera turns.
	health.clear()
	for i in 1500:
		health[2000 + i] = 0.5
	for i in 11:
		for unit: int in store.bars_heard(health, {}, 150, 32):
			store.bars_place(unit, Vector3(unit, 0.0, 0.0), Vector3(0.5, 0.5, 1.0))
	var t0 := Time.get_ticks_usec()
	var asked: int = store.bars_heard(health, {}, 150, 32).size()
	var t1 := Time.get_ticks_usec()
	store.bars_pack(down, 2048)
	print("BENCH 1500 standing bars: %d us a list (%d asked), %d us a pack" % [t1 - t0, asked, Time.get_ticks_usec() - t1])
	combat.handle_health({"t": "hp", "k": 2, "part": 1, "parts": 1, "l": []})
	_check(combat._health.is_empty() and combat._shields.is_empty() and store.bars_count() == 0 and combat._units.is_empty(), "an empty update takes them all away")
	combat.free()
	world.free()


func _stickers(movers) -> void:
	var stickers = load("res://scripts/world/stickers.gd").new()
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/weapon_fx.json"))
	_check(data.get("sk", {}).has("fire-sticker") and data["sk"].has("slowdown-sticker") and data["sk"].has("acid-sticker-small")
		and not data["sk"].has("stun-sticker"), "weapon_fx.json has Factorio's stickers with a picture: %s" % [data.get("sk", {}).keys()])
	var fx = load("res://scripts/fx/weapon_fx.gd").new()
	fx.data = data
	stickers.weapons = fx
	stickers.movers = movers
	root.add_child(stickers)
	stickers.set_process(false)
	_check(int(data["sk"]["fire-sticker"].get("fire", 0)) == 1 and not data["sk"]["slowdown-sticker"].has("fire"), "only the fire sticker burns")
	movers.clock.tick = 20.0
	stickers.handle({"t": "sk", "k": 10, "l": [100, "fire-sticker", 900, 101, "stun-sticker", 30, 101, "slowdown-sticker", 900, 4242, "fire-sticker", 900]})
	var by_name: Array = stickers._stuck.keys()
	stickers.handle({"t": "sk", "k": 10, "n": ["fire-sticker", "stun-sticker", "slowdown-sticker"],
		"l": [100.0, 1.0, 900.0, 101.0, 2.0, 30.0, 101.0, 3.0, 900.0, 4242.0, 1.0, 900.0, 100.0, 9.0, 5.0]})
	_check(by_name == ["fire-sticker", "slowdown-sticker"] and stickers._stuck.keys() == by_name,
		"sk: names as numbers of a list say the same, a number without a name nothing: %s, %s" % [by_name, stickers._stuck.keys()])
	var owners = stickers._stuck.get("fire-sticker")
	_check(owners != null and owners.units == PackedInt64Array([100]) and owners.cards == 5, "a medium biter carries five flames, one that isn't here none")
	_check(owners != null and is_equal_approx(owners.numbers[0], 0.3) and is_equal_approx(owners.numbers[4], 900.0), "within its sticker box, for as long as they last")
	_check(not stickers.burns(100), "until their picture is there the old flames stay (fx.gd)")
	var layer = stickers._kinds["fire-sticker"][0]
	if layer.mmi == null:
		layer.mmi = MultiMeshInstance3D.new()
		stickers.add_child(layer.mmi)
	_check(stickers.burns(100) == stickers._packs(), "with it, only where the library draws them")
	for slow in stickers._kinds["slowdown-sticker"]:
		if slow.mmi == null:
			slow.mmi = MultiMeshInstance3D.new()
			stickers.add_child(slow.mmi)
	_check(not stickers.burns(101), "a slowed biter that is hit by fire keeps the old flames")
	movers.clock.tick = 200.0
	_check(not stickers.burns(100), "nor when the bridge has long said nothing")
	var tint: Color = stickers.straight([0.5, 0.5, 0.5, 0.18])
	_check(is_equal_approx(tint.r * tint.a, 0.5) and is_equal_approx(tint.a, 0.18), "a tint laid on as Factorio's: %s" % tint)
	_check(stickers.cards_on(0.36) == 5 and stickers.cards_on(0.01) == 1 and stickers.cards_on(9.0) == 14, "15 cards a tile of sticker box, 1 to 14")
	movers.clock.tick = 26.0
	stickers.handle({"t": "sk", "k": 25, "l": []})
	_check(not stickers.burns(100) and stickers._stuck.is_empty(), "sk: an empty list puts it out")
	root.remove_child(stickers)  # (collects its pictures' jobs)
	stickers.free()
	fx.free()
