extends SceneTree
## Smoke by Factorio's own prototypes (`smk`, smoke_store.gd): what a machine smokes, how often and where (machine_plumes.gd),
## how dark it is by night (scene_light.gd), and the standing effects of oil fields, chimneys and decoratives (standing_fx.gd,
## StandingFxNative). The numbers are Factorio 2.1.28's.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/smoke_source_test.gd --log-file <abs>

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const MachinePlumes := preload("res://scripts/fx/machine_plumes.gd")
const StandingFx := preload("res://scripts/fx/standing_fx.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const FxPictures := preload("res://scripts/fx/fx_pictures.gd")
const SmokeStore := preload("res://scripts/world/smoke_store.gd")
const SceneLight := preload("res://scripts/fx/scene_light.gd")
const PlanetSky := preload("res://scripts/world/sky.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const SpriteFx := preload("res://scripts/fx/sprite_fx.gd")
const WeatherState := preload("res://scripts/world/weather_state.gd")
const PlumeStyle := preload("res://scripts/fx/plume_style.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Visuals := preload("res://scripts/world/visuals.gd")

const FURNACE := 1
const ENGINE := 2
const EXCHANGER := 3
const PLANT := 4
const OIL := 5
const JACK := 6
const CHIMNEY := 7
const BOILER := 8
const BURNER := 10
const DRILL := 11
const FLAME := 9  # a decorative
const FLARE := 12  # a mod's flare stack, 1 x 1
const KILN := 13  # a mod's machine with a fire low on its front
const OUTER := ["base/graphics/entity/crude-oil/oil-smoke-outer.png", 90, 188, 47, 16, 300, 1500, -62, -4000, 60, 60, 60, 200, 0, 0, 0]

var _fails := 0


class MockRec extends RefCounted:
	var unit := 0
	var proto_id := 0
	var pos := Vector2.ZERO
	var dir := 0
	var extra := {}


class MockAnimator extends RefCounted:
	var arm_working := {}


class MockChunk extends RefCounted:
	var entities := {}


class MockWorld extends RefCounted:
	signal entities_changed(chunk: Vector2i)
	var protos: ProtoDB = ProtoDB.new()
	var entities := {}
	var working := {}
	var chunks := {}
	var animator := MockAnimator.new()

	func working_near(_at: Vector2, _radius: float) -> Array:
		return working.keys()

	func tile_at(_x: int, _y: int) -> int:
		return 0

	# world.gd's own way: the C++ store its records go into.
	var store: Object = ClassDB.instantiate(&"WorldStoreNative")

	func things_in(chunk: Vector2i, wanted: PackedInt32Array) -> PackedInt32Array:
		return store.call("chunk_things", chunk.x, chunk.y, wanted)


class MockDecor extends Node:
	var enabled := true
	var _lists := {}


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _proto(w: MockWorld, id: int, p_name: String, p_type: String, half := 1.0) -> void:
	var p := ProtoDB.EntityProto.new()
	p.id = id
	p.name = p_name
	p.type = p_type
	p.box_min = Vector2(-half, -half)
	p.box_max = Vector2(half, half)
	w.protos.entities[id] = p
	w.protos.entities_by_name[p_name] = p


func _put(w: MockWorld, unit: int, proto_id: int, pos: Vector2, dir := 0) -> MockRec:
	var r := MockRec.new()
	r.unit = unit
	r.proto_id = proto_id
	r.pos = pos
	r.dir = dir
	w.entities[unit] = r
	var c := Vector2i((pos / 32.0).floor())
	if not w.chunks.has(c):
		w.chunks[c] = MockChunk.new()
	(w.chunks[c] as MockChunk).entities[unit] = r
	w.store.call("upsert_entity", unit, proto_id, floori(pos.x * 256.0), floori(pos.y * 256.0), dir)
	return r


func _take(w: MockWorld, unit: int) -> void:
	var r: MockRec = w.entities[unit]
	var c := Vector2i((r.pos / 32.0).floor())
	(w.chunks[c] as MockChunk).entities.erase(unit)
	w.entities.erase(unit)
	w.store.call("remove_entity", unit)
	w.entities_changed.emit(c)


func _list() -> Dictionary:
	return {"t": "smk", "part": 1, "parts": 2,
		"an": [["base/graphics/entity/smoke/smoke.png", 152, 120, 60, 5, 250, 1000, -531, -438, 1000, 1000, 1000, 1000, 0, 0, 0], OUTER],
		"sm": [[600, 0, 600, 600, 200, 1000, 400, 400, 400, 400, 1, 995, 1, 0], [600, 0, 600, 600, 200, 1000, 500, 500, 500, 300, 1, 995, 1, 0]],
		"vs": [{"a": [[2]]}, {"a": [[2]], "g": 1}, {"a": [[2]], "o": [300, 300, -3500, -3500, 0, 0]},
			{"a": [[2]], "n": [2, 2], "u": [{"a": [[2]], "n": [10, 10], "p": 120, "po": 4000, "pr": 500, "be": [500, 1500, 1000], "f": [67, 267],
				"v": [0, 0, 0, 0, 3333, 3333], "d": [1000, 1000, 985], "w": 1}]}]}


func _more() -> Dictionary:
	return {"t": "smk", "part": 2, "parts": 2,
		"e": [[FURNACE, [[1, 5000, 0, -800, 800, 0, 0, 800, -800, 0, 100, 100, 0, 8000, 0, 965]]],
			[ENGINE, [[2, 313, 900, 0, -2000, -2000, 900, 0, -2000, -2000, 0, 0, 0, 8000, 0, 965]]]],
		"wp": [[PLANT]], "v": [[OIL, [[1, 2]], 1], [CHIMNEY, [[3], {}], 0]], "dv": [[FLAME, [[4]]]]}


func _world() -> MockWorld:
	var w := MockWorld.new()
	_proto(w, FURNACE, "stone-furnace", "furnace")
	_proto(w, ENGINE, "steam-engine", "generator", 1.5)
	_proto(w, EXCHANGER, "heat-exchanger", "boiler", 1.5)
	_proto(w, PLANT, "chemical-plant", "assembling-machine", 1.5)
	_proto(w, OIL, "crude-oil", "resource")
	_proto(w, JACK, "pumpjack", "mining-drill", 1.5)
	_proto(w, CHIMNEY, "vulcanus-chimney", "simple-entity")
	_proto(w, BOILER, "boiler", "boiler", 1.5)
	_proto(w, DRILL, "burner-mining-drill", "mining-drill")
	_proto(w, BURNER, "burner-generator", "burner-generator", 1.5)
	return w


func _initialize() -> void:
	TestWatchdog.watch(self)
	if not SmokeStore.enabled:
		print("NOT RUN: all of it (--smoke-data=old)")
		quit(0)
		return
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"StandingFxNative"):
		print("FAIL the native library is missing or too old")
		quit(1)
		return
	_store()
	_plumes()
	_places()
	_budget()
	_recorded()
	_night()
	_standing()
	await _switched_off()
	_work()
	print("SMOKE SOURCE FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)


## The effects switched off with chunks still queued: fx.gd hides the node and steps it no more.
func _switched_off() -> void:
	var fx := StandingFx.new()
	root.add_child(fx)
	await process_frame
	FrameBudget.effects(&"standing", 3)  # (what step() says with three chunks queued)
	fx.visible = false
	_check(not FrameBudget._fx_waiting.has(&"standing"), "standing: switched off, it asks for no share of the frame's budget")
	fx.free()


func _store() -> void:
	var s := SmokeStore.new()
	s.handle(_list())
	_check(not s.ready, "store: half a list isn't used")
	s.handle(_more())
	_check(s.ready and s.sources.size() == 2 and s.pictures.has(PLANT) and s.standing.size() == 2, "store: whole once the last part is in")
	var src: SmokeStore.Source = s.sources[FURNACE][0]
	_check(is_equal_approx(src.smoke.life, 10.0) and is_equal_approx(src.smoke.width, 4.75) and is_equal_approx(src.speed, 4.8)
		and src.places[1].is_equal_approx(Vector2(0.8, 0.0)), "store: a furnace's smoke lives 10 s, 4.75 tiles wide at the end, rising 0.08 tiles a tick")
	_check(is_equal_approx(SmokeStore.rate_of(src, "furnace", 1.0), 2.5), "store: a stone furnace smokes 2.5 times a second (measured: every 24 ticks)")
	_check(is_equal_approx(s.load_of(77, "generator"), SmokeStore.UNKNOWN_LOAD) and is_equal_approx(s.load_of(78, "boiler"), 1.0), "store: loads nobody said")
	s.handle({"t": "smk", "ld": [77, 10, 79, 30], "w": [250, 2000]})
	var engine: SmokeStore.Source = s.sources[ENGINE][0]
	_check(absf(SmokeStore.rate_of(engine, "generator", s.load_of(77, "generator")) - 1.878) < 0.001, "store: an engine at a tenth of its load puffs twice a second, not 19 times")
	_check(is_equal_approx(s.load_of(78, "boiler"), 0.2), "store: a boiler works as hard as its engines")
	_check(s.wind.is_equal_approx(Vector2.RIGHT) and is_equal_approx(s.wind_speed, 1.2), "store: the wind blows east at 1.2 tiles a second")
	s.handle({"t": "smk", "ld": [77, -1, 80, 100]})
	_check(is_equal_approx(s.load_of(78, "boiler"), 0.65), "store: an engine left behind counts no more: %.2f" % s.load_of(78, "boiler"))
	s.handle({"t": "smk", "ld": [80, 40], "all": 1})
	_check(is_equal_approx(s.load_of(78, "boiler"), 0.4) and s.loads.size() == 1, "store: a whole list leaves out what went unheard: %s" % s.loads)
	s.handle({"t": "smk", "ld": {}, "all": 1})
	_check(s.loads.is_empty() and is_equal_approx(s.load_of(78, "boiler"), 1.0), "store: an empty whole list is no engine at all")
	_check(is_equal_approx(s.load_of(81, "burner-generator"), 1.0), "store: a burner generator is at full load, whatever the engines do")
	s.clear()
	_check(not s.ready and s.sources.is_empty(), "store: forgotten with the prototypes")
	var tint := MachinePlumes.source_tint(src.smoke)
	_check(is_equal_approx(tint.r, 95.0 / 255.0) and is_equal_approx(tint.a, 0.4), "store: 0.4 at 0.4 is the smoke picture's own grey, not a dark one: %s" % tint)


func _plumes() -> void:
	PlumeStyle.clear()
	MachinePlumes.enabled = true
	MachinePlumes._setting_read = true
	MachinePlumes._setting_on = true
	var w := _world()
	_put(w, 11, FURNACE, Vector2(4.0, 4.0))
	_put(w, 12, ENGINE, Vector2(10.5, 6.5))
	_put(w, 13, EXCHANGER, Vector2(16.5, 6.0))
	for u in [11, 12, 13]:
		w.working[u] = 1
	var plumes := MachinePlumes.new()
	root.add_child(plumes)
	plumes.step(w, Vector2.ZERO, 0.4)
	while plumes._sc_active:  # (the machines are looked through in slices, over a few frames)
		plumes.step(w, Vector2.ZERO, 0.0)
	_check(plumes._emitters.has("s:11:0") and plumes._emitters.has("s:12:0") and not plumes._emitters.has("s:13"),
		"plumes: without the list (an older bridge, an older menu picture) Factorio's own machines smoke by the same numbers: %s" % [plumes._emitters.keys()])
	w.protos.smoke.handle(_list())
	w.protos.smoke.handle(_more())
	w.protos.smoke.handle({"t": "smk", "ld": [12, 10], "w": [250, 2000]})
	plumes._live.clear()  # (only what the list brings is counted)
	for i in 200:
		plumes.step(w, Vector2.ZERO, 0.05)
	_check(plumes._emitters.has("s:11:0") and plumes._emitters.has("s:12:0"), "plumes: a furnace and an engine smoke by their prototypes: %s" % [plumes._emitters.keys()])
	_check(not plumes._emitters.has("s:13") and not plumes._emitters.has("s:13:0"), "plumes: a heat exchanger has no smoke in Factorio and has none here")
	var furnace := 0
	var engine := 0
	var other := 0
	for i in plumes._live:
		var c: Color = plumes._slot_cus[i]
		var x: float = plumes._slot_xf[i].origin.x
		if absf(c.g - MachinePlumes.STYLE_SOURCE) < 0.01:
			if absf(x - 4.0) < 2.0:
				furnace += 1
			else:
				engine += 1
		elif x > 14.0:
			other += 1
	_check(furnace >= 20 and furnace <= 30, "plumes: 2.5 puffs a second from the furnace in ten seconds: %d" % furnace)
	_check(engine >= 14 and engine <= 24, "plumes: about 19 from an engine at a tenth of its load: %d" % engine)
	w.working[11] = 0
	for i in 20:
		plumes.step(w, Vector2.ZERO, 0.05)
	_check(not plumes._emitters.has("s:11:0"), "plumes: a furnace that stops smokes no more")
	PlumeStyle.set_plumes("test-addon", {"height_scale": 1.5})
	plumes.step(w, Vector2.ZERO, 0.4)
	_check(plumes._store == null, "plumes: an add-on's own plume style keeps the table")
	PlumeStyle.clear()
	# How high and how far a puff is after ten seconds: 0.08 tiles a tick, 0.965 of it left each tick, wind 0.02.
	var xf := Transform3D(Vector3(0.475, 2.375, 10.0), Vector3(0.0, 4.8, 0.0), Vector3(1.2, 0.965, 0.99), Vector3.ZERO)
	plumes._sim_time = 9.99
	var at: Vector3 = plumes._puff_world_pos(xf, Color(0.0, MachinePlumes.STYLE_SOURCE, 1.0, 0.5), Vector2.RIGHT, 1.0, 1.0, 1.0)
	_check(absf(at.y - 2.286) < 0.02 and absf(at.x - 11.99) < 0.05, "plumes: a puff rises 2.29 tiles and drifts 12: %s" % at)
	plumes.free()


## Boilers, engines and burner generators in every direction: the smoke comes out where Factorio has it on the screen, a
## tile up being a tile north. No model is read here, so each has "a model for each direction", as in the Placeholders pack.
func _places() -> void:
	var w := _world()
	var unit := 200
	var want := {}
	for dir in [0, 4, 8, 12]:
		for id: int in [BOILER, ENGINE, BURNER]:
			unit += 1
			_put(w, unit, id, Vector2(-40.5 + unit % 10 * 8, -20.5), dir)
			w.working[unit] = 1
			var v: Array = SmokeStore.VANILLA[(w.protos.entity(id) as ProtoDB.EntityProto).name]
			want[unit] = Vector2(float(v[2][dir / 2]), float(v[2][dir / 2 + 1]))
	var plumes := MachinePlumes.new()
	root.add_child(plumes)
	for i in 3:
		plumes.step(w, Vector2.ZERO, 0.4)
	_put(w, 250, DRILL, Vector2(40.0, 40.0), 12)
	w.working[250] = 1
	for i in 3:
		plumes.step(w, Vector2.ZERO, 0.4)
	var drill: MachinePlumes.EmitterState = plumes._emitters.get("s:250:0")
	_check(drill != null and absf(drill.vents[0].x - 40.0) < 0.1 and absf(drill.vents[0].z - 40.0) < 0.1, "places: a burner drill facing west smokes at its middle, as in Factorio")
	for u: int in want:
		var e: MachinePlumes.EmitterState = plumes._emitters.get("s:%d:0" % u)
		var r: MockRec = w.entities[u]
		var name := "%s facing %d" % [w.protos.entity(r.proto_id).name, r.dir]
		if e == null:
			_check(false, "places: %s smokes" % name)
			continue
		if r.proto_id == BURNER:
			continue  # (Factorio's places for it are the steam engine's, not where its picture has a chimney)
		var at: Vector3 = e.vents[0]
		var side := at.x - r.pos.x
		_check(absf(side - (want[u] as Vector2).x) < 1.1, "places: %s smokes %.2f tiles east of its middle, Factorio %.2f" % [name, side, (want[u] as Vector2).x])
	plumes.free()


## 120 machines at once: no more see-through area than the budget, the far ones thinned first, all still smoking; a few
## machines keep every puff.
func _budget() -> void:
	var nat: Object = ClassDB.instantiate(&"PlumeSortNative")
	var alive := {}
	for few: bool in [true, false]:
		nat.call("emitter_clear")
		nat.call("set_source_budget", 0.0, 0.0, MachinePlumes.SOURCE_BUDGET)
		for i in (4 if few else 120):
			nat.call("emitter_upsert", -1, "s:%d" % i, i, 2, MachinePlumes.STYLE_SOURCE, 0.0, 0.475, 2.375, 10.0, 4.8, 0.0, 1.2, 0.965, 0.99,
				5.0, 1.0, Color(0.37, 0.37, 0.37, 0.4), true, 0.0, 0.0, 0.0, PackedVector3Array([Vector3(float(i), 2.0, 0.0)]))
		var by := PackedInt32Array()
		by.resize(120)
		for step in 200:
			var n := int(nat.call("step_emitters", 0.05, step * 0.05, true, 1.0, 1.0, 1.0, PackedInt64Array(), PackedFloat32Array()))
			var puffs: PackedFloat32Array = nat.call("get_emitted_puffs")
			for k in n:
				by[roundi(puffs[k * 21 + 3])] += 1
		alive[few] = by
	_check(alive[true][0] > 42 and alive[true][3] > 42, "budget: four furnaces keep all their puffs: %d, %d" % [alive[true][0], alive[true][3]])
	var sum := 0
	var least := 1000
	for n: int in alive[false]:
		sum += n
		least = mini(least, n)
	var area := sum * 4.0 * (0.475 * 0.475 + 0.475 * 2.375 + 2.375 * 2.375) / 3.0
	_check(area < MachinePlumes.SOURCE_BUDGET * 1.1 and area > MachinePlumes.SOURCE_BUDGET * 0.85, "budget: 120 furnaces share it: %.0f of %.0f square tiles" % [area, MachinePlumes.SOURCE_BUDGET])
	_budget_moving(nat)
	_check(alive[false][0] > alive[false][119] * 3 and least >= 4, "budget: near ones first, none silent: %d beside the player, %d far away" % [alive[false][0], least])


## The player runs past all 120 (six tiles a second): the area in the air stays by the budget, and none ever stops.
func _budget_moving(nat: Object) -> void:
	var one := 4.0 * (0.475 * 0.475 + 0.475 * 2.375 + 2.375 * 2.375) / 3.0
	var births: Array[float] = []
	var last := PackedFloat32Array()
	last.resize(120)
	last.fill(10.0)
	var most := 0.0
	var gap := 0.0
	for step in 600:
		var now := 10.0 + step * 0.05
		nat.call("set_source_budget", maxf(0.0, step * 0.3 - 60.0), 0.0, MachinePlumes.SOURCE_BUDGET)
		var n := int(nat.call("step_emitters", 0.05, now, true, 1.0, 1.0, 1.0, PackedInt64Array(), PackedFloat32Array()))
		var puffs: PackedFloat32Array = nat.call("get_emitted_puffs")
		for k in n:
			births.append(now)
			var i := roundi(puffs[k * 21 + 3])
			gap = maxf(gap, now - last[i])
			last[i] = now
		while not births.is_empty() and births[0] < now - 10.0:
			births.pop_front()
		if step >= 200:
			most = maxf(most, births.size() * one)
	_check(most < MachinePlumes.SOURCE_BUDGET * 1.35, "budget: running past, at most %.0f of %.0f square tiles in the air" % [most, MachinePlumes.SOURCE_BUDGET])
	_check(gap < 3.0, "budget: no machine is ever without a new puff for long: %.1f s" % gap)


## The menu picture's recorder: the list's parts as they come, the loads and the wind of a long game as one message.
func _recorded() -> void:
	var rec: Node = (load("res://scripts/menu/backdrop_recorder.gd") as GDScript).new()
	rec.on_message(_list())
	rec.on_message(_more())
	rec.on_message({"t": "smk", "k": 100, "ld": [12, 10, 13, 20], "w": [250, 2000]})
	rec.on_message({"t": "smk", "k": 220, "ld": [12, 35, 13, -1]})
	var kept: Array = rec._protos
	_check(kept.size() == 3 and kept[2]["ld"] == [12, 35] and kept[2]["w"] == [250, 2000], "recorder: the list and what holds at the end: %s" % [kept.back()])
	rec.on_message({"t": "smk", "k": 340, "ld": [14, 50], "all": 1})
	_check(rec._protos[2]["ld"] == [14, 50] and rec._protos[2]["w"] == [250, 2000], "recorder: a whole list stands for all before it: %s" % [rec._protos[2]])
	rec.free()


func _night() -> void:
	var nauvis: Dictionary = PlanetSky.PLANETS["nauvis"]
	var noon := SceneLight.of(nauvis, 0.0)
	var night := SceneLight.of(nauvis, 1.0)
	_check(noon.is_equal_approx(Vector3.ONE), "light: noon leaves smoke as it is")
	_check(night.x < 0.06 and night.z < 0.15 and night.z > night.x, "light: midnight leaves a twentieth, bluish: %s" % night)
	for planet: String in PlanetSky.PLANETS:
		var l := SceneLight.of(PlanetSky.PLANETS[planet], 1.0)
		_check(maxf(l.x, maxf(l.y, l.z)) < 0.3, "light: dark on %s too: %s" % [planet, l])
	SceneLight.update(nauvis, {"table_gain": Vector3(0.05, 0.08, 0.17)}, 1.0, false)
	_check(SceneLight.left.is_equal_approx(Vector3(0.05, 0.08, 0.17)), "light: Factorio's own night table where the sky goes by it")
	# Night vision adds to the scene's ambient light, which only the look's own measure of the ground knows (lamp_day_put).
	SceneLight.update(nauvis, {"table_gain": Vector3(0.05, 0.08, 0.17)}, 1.0, false, Vector4(0.5, 0.9, 0.6, 1.4))
	_check(SceneLight.left.is_equal_approx(Vector3(0.5, 0.9, 0.6)), "light: night vision lights the smoke as it does the ground: %s" % SceneLight.left)
	SceneLight.update(nauvis, {}, 1.0, false, Vector4(0.5, 0.9, 0.6, 1.4))
	_check(SceneLight.left.is_equal_approx(Vector3(0.5, 0.9, 0.6)), "light: in the other looks too")
	_check(SceneLight.smoke_light(1.0) == SceneLight.left, "light: the one answer for every smoke")
	_sprites()
	_wind()
	SceneLight.update(nauvis, {}, 1.0, true)
	_check(SceneLight.left == Vector3.ONE, "light: no night in space")


## Blast smoke and exhaust are cards of sprite_fx.gd: as dark as the machines' smoke, but flashes as before; and every
## smoke's shader asks the one function about lamps (whether it lights them is seen by smoke_speed.gd --night).
func _sprites() -> void:
	var pool := SpriteFx.Pool.new()
	SpriteFx._dim(pool, 0.3)
	_check(pool.light.is_equal_approx(SceneLight.left) and pool.brightness == 1.0, "sprites: smoke takes the scene's light: %s, %.2f" % [pool.light, pool.brightness])
	var flash := SpriteFx.Pool.new()
	flash.shines = true
	SpriteFx._dim(pool, 1.0, false)
	_check(pool.light == -Vector3.ONE and is_equal_approx(pool.brightness, 1.0), "a preview's smoke has the preview's light, not the game's night")
	SpriteFx._dim(pool, 0.3)
	SpriteFx._dim(flash, 0.3)
	_check(flash.light.x < 0.0 and is_equal_approx(flash.brightness, 0.3), "sprites: what shines itself isn't darker than it was")
	SmokeStore.enabled = false
	SpriteFx._dim(pool, 0.3)
	_check(pool.light.x < 0.0 and is_equal_approx(pool.brightness, 0.3) and is_equal_approx(SceneLight.smoke_light(1.0).x, 0.3), "sprites: --smoke-data=old: the grey 0.3")
	SmokeStore.enabled = true
	for path: String in ["machine_plumes.gdshader", "standing_fx.gdshader", "fx_sprite.gdshaderinc"]:
		var code := FileAccess.get_file_as_string("res://shaders/" + path)
		_check(code.contains("smoke_light(scene_light,") and not code.contains("lamp_light_sample("), "lamps: %s goes by smoke_light" % path)
	var shared := FileAccess.get_file_as_string("res://shaders/smoke_light.gdshaderinc")
	_check(shared.contains("lamp_ground_light(") and shared.contains("f3d_lamp_tint.w > 0.5"), "lamps: by Factorio's circles while they count")


func _wind() -> void:
	var s := SmokeStore.new()
	SceneLight.blow(s, 1.0)
	_check(SceneLight.smoke_wind(Vector3(3.0, 0.0, 4.0)).is_equal_approx(Vector3(0.72, 0.0, 0.96)), "wind: unsaid, the asker's way at Factorio's speed: %s" % SceneLight.smoke_wind(Vector3(3.0, 0.0, 4.0)))
	s.handle({"t": "smk", "w": [250, 2000]})
	SceneLight.blow(s, 0.016)
	_check(SceneLight.smoke_wind(Vector3.BACK).is_equal_approx(Vector3(1.2, 0.0, 0.0)), "wind: the game's, 1.2 tiles a second to the east")
	s.handle({"t": "smk", "w": [500, 3000]})
	SceneLight.blow(s, 0.016)
	var turning := SceneLight.smoke_wind(Vector3.BACK)
	_check(turning.x > 1.7 and turning.z > 0.0 and is_equal_approx(turning.length(), 1.8), "wind: it turns slowly, not in one step: %s" % turning)
	WeatherState.active = true
	var was: Dictionary = WeatherState.state
	WeatherState.state = {"has_wind": true, "wind": Vector2(0.0, -2.0)}
	_check(SceneLight.smoke_wind(Vector3.BACK).is_equal_approx(Vector3(0.0, 0.0, -1.8)), "wind: a weather add-on's way counts for all smoke")
	WeatherState.active = false
	WeatherState.state = was
	SmokeStore.enabled = false
	_check(SceneLight.smoke_wind(Vector3(0.35, 0.0, 0.12)) == Vector3(0.35, 0.0, 0.12), "wind: --smoke-data=old: as before")
	SmokeStore.enabled = true
	SceneLight.blow(null, 0.0)


func _standing() -> void:
	var w := _world()
	w.protos.smoke.handle(_list())
	w.protos.smoke.handle(_more())
	_put(w, 1, OIL, Vector2(-8.5, -8.5))  # (west and north of the middle, where the numbers are below zero)
	_put(w, 2, OIL, Vector2(-20.5, -8.5))
	_put(w, 3, JACK, Vector2(-20.5, -8.5))
	w.chunks[Vector2i.ZERO] = MockChunk.new()
	var decor := MockDecor.new()
	decor._lists[Vector2i.ZERO] = [FLAME, 3, 4, 1, FLAME + 1, 5, 6, 2]
	var fx := StandingFx.new()
	root.add_child(fx)
	FrameBudget.native()
	FrameBudget.test_no_deadline = true
	FrameBudget.test_next_frame()
	fx.step(w, decor, Vector2(16.0, 16.0), 0.6)
	while not fx._queue.is_empty():  # (a chunk or more a frame, as its time allows)
		FrameBudget.test_next_frame()
		fx.step(w, decor, Vector2(16.0, 16.0), 0.0)
	if fx._nat == null:
		_check(false, "standing: StandingFxNative missing in the library")
		return
	var of := func(lies: float, period: bool) -> PackedFloat32Array:
		var out := PackedFloat32Array()
		for i in fx._groups.size():
			var p: Dictionary = fx._groups[i].params
			if is_equal_approx(float(p["lies"]), lies) and (float(p["period"]) > 0.0) == period:
				out.append_array(fx._nat.call("build", i))
		return out
	var pool: PackedFloat32Array = of.call(1.0, false)
	_check(pool.size() == 12 and is_equal_approx(pool[3], -8.5) and is_equal_approx(pool[11], -8.5), "standing: one pool, over the free field; none under the pumpjack: %s" % pool)
	var stands: PackedFloat32Array = of.call(0.0, false)
	_check(stands.size() == 36, "standing: the field's smoke and the decorative's two flames: %d" % (stands.size() / 12))
	var smoke: PackedFloat32Array = of.call(0.0, true)
	_check(smoke.size() == 240 and absf(smoke[5] - 2.0) < 0.01, "standing: ten puffs from each flame, rising 0.0333 tiles a tick: %d" % (smoke.size() / 12))
	var again := of.call(0.0, true) as PackedFloat32Array
	_check(again == smoke, "standing: the same place looks the same each time")
	# The pumpjack goes: the field under it bubbles again.
	_take(w, 3)
	FrameBudget.test_next_frame()
	fx.step(w, decor, Vector2(16.0, 16.0), 0.01)
	_check((of.call(1.0, false) as PackedFloat32Array).size() == 24, "standing: and over the other once its pumpjack is gone")
	# Something else built there: nothing is sent to the graphics card again.
	fx._nat.call("take_changed")
	_put(w, 4, JACK, Vector2(-3.5, -28.5))
	w.entities_changed.emit(Vector2i(-1, -1))
	fx._lay(w, decor, w.protos, Vector2i(-1, -1))
	_check((fx._nat.call("take_changed") as PackedInt32Array).is_empty(), "standing: a building elsewhere in the chunk changes nothing")
	# What lies is drawn first, then an effect's layers in the prototype's order: pool under smoke, flame under its smoke.
	var orders := {}
	for g in fx._groups:
		orders["%s %s" % [g.params["lies"] > 0.5, g.params["period"] > 0.0]] = g.order
	_check(orders["false false"] < orders["false true"], "standing: a flame's smoke is drawn over the flame: %s" % orders)
	# Chimneys: by the place, one variation smokes and one doesn't; the smoke comes out of the top.
	for i in 40:
		_put(w, 100 + i, CHIMNEY, Vector2(40.5 + i % 8 * 3, 2.5 + i / 8 * 5))
	FrameBudget.test_next_frame()
	fx.step(w, decor, Vector2(16.0, 16.0), 0.6)
	stands = of.call(0.0, false)
	var chimneys := 0
	var high := true
	for i in stands.size() / 12:
		if stands[i * 12 + 3] > 32.0:
			chimneys += 1
			high = high and stands[i * 12 + 7] > 0.0 and stands[i * 12] == 0.0 and stands[i * 12 + 4] == 0.0
	_check(chimneys > 8 and chimneys < 32 and high, "standing: some chimneys smoke, out of their tops: %d of 40" % chimneys)
	fx.step(w, decor, Vector2(500.0, 500.0), 0.6)
	_check((of.call(0.0, false) as PackedFloat32Array).is_empty() and (of.call(1.0, false) as PackedFloat32Array).is_empty(), "standing: nothing kept far away")
	_left(fx, w, decor)
	fx.free()
	decor.free()
	_full()


## A mod machine's fire and smoke (`wk`): only while it works; a flare's starts at the top of the machine.
func _work() -> void:
	var w := _world()
	_proto(w, FLARE, "flare-stack", "furnace", 0.5)
	_proto(w, KILN, "mod-kiln", "furnace", 1.0)
	var part := _list()
	part["an"].append(["flare/fire.png", 48, 105, 29, 29, 1000, 500, 0, -4300, 1000, 1000, 1000, 1000, 1, 0, 0])
	part["an"].append(["kiln/fire.png", 40, 40, 29, 29, 1000, 500, 0, 700, 1000, 1000, 1000, 1000, 1, 0, 0])
	part["vs"].append({"a": [[3]]})
	part["vs"].append({"a": [[4]]})
	w.protos.smoke.handle(part)
	var more := _more()
	more["wk"] = [[FLARE, [5]], [KILN, [6]]]
	more["v"] = []
	more["dv"] = []
	w.protos.smoke.handle(more)
	var store: SmokeStore = w.protos.smoke
	_check(store.working.size() == 2 and StandingFx.comes_out_on_top(store, store.working[FLARE], 1.0)
		and not StandingFx.comes_out_on_top(store, store.working[KILN], 2.0), "work: a flare's flame comes out on top, a kiln's fire doesn't")
	_put(w, 1, FLARE, Vector2(2.5, 3.5))
	_put(w, 2, KILN, Vector2(10.0, 3.0))
	var fx := StandingFx.new()
	root.add_child(fx)
	FrameBudget.native()
	FrameBudget.test_no_deadline = true
	var rows := func() -> PackedFloat32Array:
		for n in 4:
			FrameBudget.test_next_frame()
			fx.step(w, null, Vector2(16.0, 16.0), 0.6)
		var out := PackedFloat32Array()
		for i in fx._groups.size():
			out.append_array(fx._nat.call("build", i))
		return out
	_check((rows.call() as PackedFloat32Array).is_empty(), "work: nothing while they stand still")
	w.working[1] = 1
	w.working[2] = 1
	var on: PackedFloat32Array = rows.call()
	var lift := Visuals.height_for(w.protos.entities[FLARE])
	var heights := {}
	for i in on.size() / 12:
		heights[on[i * 12 + 3]] = on[i * 12 + 7]
	_check(heights.size() == 2 and is_equal_approx(heights.get(2.5, -1.0), lift) and is_equal_approx(heights.get(10.0, -1.0), 0.0),
		"work: flame at the flare's top (%.2f), the kiln's fire where Factorio has it: %s" % [lift, heights])
	var lifted := fx._groups.filter(func(g: StandingFx.Group) -> bool: return g.params.has("shift"))
	_check(lifted.size() == 1 and (lifted[0] as StandingFx.Group).params["shift"].is_equal_approx(Vector2(0.0, -105.0 * 0.5 / 64.0)),
		"work: the flame stands on its foot")
	w.working[1] = 0
	_check((rows.call() as PackedFloat32Array).size() == 12, "work: the flare that stopped shows nothing")
	StandingFx.mod_effects = false
	fx._forget()
	w.working[1] = 1
	_check((rows.call() as PackedFloat32Array).is_empty(), "work: --mod-effects=off shows none")
	StandingFx.mod_effects = true
	fx.free()


## A planet left: what stood there lets its pictures go after a while, not at once, and they come back with it. And a
## material is told of the light and the wind only when they change.
func _left(fx: StandingFx, w: MockWorld, decor: MockDecor) -> void:
	var image := Image.create(64, 64, false, Image.FORMAT_RGBA8)
	var texture := ImageTexture.create_from_image(image)
	fx._drop_loads()
	for g in fx._groups:
		g.missing = false
		fx._textures[g.anim.file] = texture
	var near := func() -> void:
		fx._since = 1.0
		for i in 20:
			FrameBudget.test_next_frame()
			fx.step(w, decor, Vector2(16.0, 16.0), 0.01)
			if fx._queue.is_empty():
				break
	near.call()
	var nodes := fx._groups.filter(func(g: StandingFx.Group) -> bool: return g.node != null)
	_check(not nodes.is_empty() and fx.count() > 0, "standing: drawn with their pictures: %d groups" % nodes.size())
	if nodes.is_empty():
		return
	var g0: StandingFx.Group = nodes[0]
	var told: Dictionary = g0.told.duplicate()
	near.call()
	_check(told.size() >= 3 and g0.told == told and g0.material.get_shader_parameter("scene_light") == SceneLight.left, "standing: told of the light and the wind: %s" % told)
	fx.clear()
	var now := Time.get_ticks_msec()
	fx._let_go(now + 1000)
	_check(g0.node != null and not fx._textures.is_empty(), "standing: a planet just left: its pictures stay for a while")
	fx._let_go(now + StandingFx.LET_GO + 1000)
	_check(fx._groups.all(func(g: StandingFx.Group) -> bool: return g.node == null) and fx._textures.is_empty(), "standing: then they are let go")
	for g in fx._groups:
		fx._textures[g.anim.file] = texture  # (as read anew)
	near.call()
	_check(g0.node != null and fx.count() > 0, "standing: and are there again with it")
	_atlases()


## Fights' pictures as atlases of whole blocks (weapon_fx.gd _grid): every frame has its place, none larger than plain.
func _atlases() -> void:
	if not FxPictures.packs():
		return
	var weapons = load("res://scripts/fx/weapon_fx.gd")
	for frame: Array in [[253, 210, 60], [568, 442, 8], [64, 64, 1], [33, 35, 1], [17, 90, 3], [628, 720, 100], [124, 224, 30]]:
		var w := int(frame[0])
		var h := int(frame[1])
		var n := int(frame[2])
		var grid: Vector2i = weapons._grid(w, h, n)
		var cols := clampi(ceili(sqrt(n * float(h) / float(w))), 1, n)
		var rows := ceili(float(n) / cols)
		var size := grid * Vector2i(w, h)
		var whole := size.x % 4 == 0 and size.y % 4 == 0
		_check(grid.x * grid.y >= n and (grid == Vector2i(cols, rows) or whole and size.x * size.y < cols * w * rows * h * 4 and maxi(size.x, size.y) <= int(weapons.ATLAS_MAX)),
			"atlas: %d frames of %d x %d as %s" % [n, w, h, grid])


## More cards than one group draws: the nearest stay, wherever their chunks come in the list, and follow the player.
func _full() -> void:
	var nat: Object = ClassDB.instantiate(&"StandingFxNative")
	var params := PackedFloat32Array([64, 64, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
	nat.call("add_card", 1, 0, PackedInt32Array([0, -1]), params, PackedFloat32Array(), -1)
	for cx in 100:
		nat.call("set_chunk", cx, 0, PackedInt32Array([1]), PackedFloat32Array([cx * 32.0, 0.0, 0.0, 0.0]))
	for focus: float in [0.0, 3168.0]:
		nat.call("set_focus", focus, 0.0)
		_check((nat.call("take_changed") as PackedInt32Array).has(0), "full: packed again for the new place")
		var rows: PackedFloat32Array = nat.call("build", 0)
		var farthest := 0.0
		for i in range(3, rows.size(), 12):
			farthest = maxf(farthest, absf(rows[i] - focus))
		_check(is_equal_approx(float(nat.call("kept_reach", 0)), 64 * 32.0), "full: whole as far as the first one left out: %.0f" % float(nat.call("kept_reach", 0)))
		_check(rows.size() == 4096 * 12 and is_equal_approx(farthest, 63 * 32.0), "full: 4096 of 6400 cards, none farther than %.0f tiles" % farthest)
