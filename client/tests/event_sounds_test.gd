extends SceneTree
## event_sounds.gd: what makes a sound in Factorio without being a machine at work, a gun, a step or a window
## sounds here when it happens, once, and not otherwise. A made-up world and a `steps` list with real file names:
## belts and pipes (one voice at the nearest), things that hum (with power), an inserter's swings, gates, doors,
## worms, enemies' calls and deaths, robots, demolishers, trains, mech armour, accents, ambience, `esnd`, and
## `--event-sounds=off` (nothing at all).
##   godot --headless --audio-driver Dummy --path client -s res://tests/event_sounds_test.gd
## Prints "EVENT SOUND FAILS: 0" when all pass; quits with 1 otherwise. Without a Factorio install it hears test tones in the files' places.

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Tones := preload("res://tests/sound_fixtures.gd")
const StepSounds := preload("res://scripts/fx/step_sounds.gd")
const EventSounds := preload("res://scripts/fx/event_sounds.gd")
const SoundNotes := preload("res://scripts/fx/sound_notes.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const TestEnv := preload("res://tests/test_env.gd")

## The list's sounds, by number from 1: real files, one each, so what played is known by its file.
const FILES := ["base/sound/inserter-basic-1", "base/sound/train-tie-1", "base/sound/robot-repair-1",
	"base/sound/robot-charging-1", "base/sound/creatures/worm-standup-1", "base/sound/creatures/worm-breathe-big-1",
	"base/sound/cargo-wagon/cargo-wagon-opening-loop", "base/sound/cargo-wagon/cargo-wagon-opened"]
enum { SWING = 1, TIE, MEND, CHARGE, STANDUP, BREATH, OPENING, OPENED }

const BELT := 10
const PIPE := 11
const NEST := 12
const ARM := 13
const GATE := 14
const WORM := 15
const BITER := 16
const ROBOT := 17
const HEAD := 18
const BODY := 19
const WAGON := 20
const TREE := 21
const PORT := 22
const TANK := 23
const DRILL := 24
const WATER := 5
const SUIT := 40


class Heard:
	extends RefCounted
	var played: Array = []  # [file, place, bus]
	var ambience := Dark.new()

	func listener_position() -> Vector3:
		return Vector3.ZERO

	func play_def(def: SoundBank.SoundDef, at: Vector3, bus := "Effects", _scale := 1.0, _kind := "", _own := false) -> void:
		played.append([def.files[0].get_file().get_basename(), at, bus])


class Dark:
	extends RefCounted
	var darkness := 0.0

	func _darkness_gain(threshold: float) -> float:
		return clampf(1.0 - darkness / -threshold, 0.0, 1.0) if threshold < 0.0 else clampf(darkness / threshold, 0.0, 1.0)


class Protos:
	extends RefCounted
	var by_id := {}
	var item_ids := {"mech-armor": SUIT}

	func entity(id: int) -> ProtoDB.EntityProto:
		return by_id.get(id)

	func add(id: int, name: String, type: String) -> void:
		var p := ProtoDB.EntityProto.new()
		p.id = id
		p.name = name
		p.type = type
		by_id[id] = p


class Thing:
	extends RefCounted
	var key: Variant
	var unit := 0
	var proto_id := 0
	var pos := Vector2.ZERO
	var dir := 0
	var extra: Variant = null


class Chunk:
	extends RefCounted
	var entities := {}


class Animator:
	extends RefCounted
	var arm_working := {}
	var turrets: Object = null


class Looks:
	var frozen := {}


class World:
	extends RefCounted
	var looks := Looks.new()
	signal entities_changed(chunk: Vector2i)
	var protos := Protos.new()
	var chunks := {}
	var entities := {}
	var animator := Animator.new()
	var ground := 0
	var made := 100

	func chunk_of(p: Vector2) -> Vector2i:
		return Vector2i(floori(p.x / 32.0), floori(p.y / 32.0))

	func tile_at(_x: int, _y: int) -> int:
		return ground

	func put(proto: int, at: Vector2) -> Thing:
		var t := Thing.new()
		made += 1
		t.unit = made
		t.key = t.unit
		t.proto_id = proto
		t.pos = at
		entities[t.key] = t
		var c := chunk_of(at)
		if not chunks.has(c):
			chunks[c] = Chunk.new()
		chunks[c].entities[t.key] = t
		entities_changed.emit(c)
		return t


class Movers:
	extends RefCounted
	var at := {}  # unit -> [place, proto id]
	var robots := 0

	func position_of(unit: int) -> Variant:
		return at[unit][0] if at.has(unit) else null

	func proto_of(unit: int) -> int:
		return at[unit][1] if at.has(unit) else 0

	func robot_sample(_from: Vector3, _radius: float) -> Array:
		return [robots, Vector3(3, 2, 0), ROBOT]


class Walker:
	extends Node3D
	var armor := "mech-armor"
	var vehicle := 0
	var flying := false
	var _fly_down := false

	func ground_position() -> Vector2:
		return Vector2(position.x, position.z)


class Weapons:
	extends RefCounted
	var _ground := {}
	var in_space := false


class Fx:
	extends Node
	var world := World.new()
	var movers := Movers.new()
	var avatar := Walker.new()
	var sfx := Heard.new()
	var steps := StepSounds.new()
	var weapons := Weapons.new()
	var _tracked := {}
	var _accents := {}
	var picture_only := false


class Model:
	extends RefCounted
	var trains := {}
	var demolishers := {}


class Fluids:
	extends RefCounted
	var fluids := {}
	var heat := {}
	var unpowered := {}


var _fails := 0
var _wait := 0.0
var _done := false
var _fx: Fx
var _ev: EventSounds
var _model := Model.new()
var _fluids := Fluids.new()


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _initialize() -> void:
	TestEnv.isolate("event-sounds-test")
	if not SoundBank.available():
		_stand_in_files()
	SoundBank.prepare()


## The checks are of what plays when, not of how it sounds: without an install a data folder of the test's own,
## a test tone under each of FILES' names.
func _stand_in_files() -> void:
	print("no Factorio install: test tones stand in for its sound files")
	var data := OS.get_user_data_dir().path_join("stand-in-data")
	for path: String in FILES:
		var file := data.path_join(path + ".ogg")
		DirAccess.make_dir_recursive_absolute(file.get_base_dir())
		var f := FileAccess.open(file, FileAccess.WRITE)
		f.store_buffer(Tones.bytes(Tones.SHORT))
		f.close()
	var icons: GDScript = load("res://scripts/world/item_icons.gd")
	icons.data_dir = data
	icons._searched = true


func _process(delta: float) -> bool:
	if _done:
		return false
	_wait += delta
	if not SoundBank.ready() and _wait < 60.0:
		return false
	_done = true
	_set_up()
	_loops()
	_inserters()
	_doors()
	_enemies()
	_robots_trains()
	_armour()
	_accents()
	_ambience()
	_off()
	_fx.avatar.free()
	_fx.free()
	print("EVENT SOUND FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
	return false


func _set_up() -> void:
	_fx = Fx.new()
	_ev = EventSounds.new()
	_ev.fx = _fx
	_ev.model = _model
	_ev.fluids = _fluids
	_fx.add_child(_ev)
	root.add_child(_fx)
	var p := _fx.world.protos
	for e: Array in [[BELT, "transport-belt", "transport-belt"], [PIPE, "pipe", "pipe"], [NEST, "biter-spawner", "unit-spawner"],
			[ARM, "inserter", "inserter"], [GATE, "gate", "gate"], [WORM, "big-worm-turret", "turret"], [BITER, "small-biter", "unit"],
			[ROBOT, "construction-robot", "construction-robot"], [HEAD, "small-demolisher", "segmented-unit"],
			[BODY, "small-demolisher-segment", "segment"], [WAGON, "cargo-wagon", "cargo-wagon"], [TREE, "tree-01", "tree"],
			[PORT, "roboport", "roboport"], [TANK, "storage-tank", "storage-tank"], [DRILL, "big-drill", "mining-drill"]]:
		p.add(e[0], e[1], e[2])
	var sounds: Array = []
	for f: String in FILES:
		sounds.append([f, 100, 1])
	_fx.steps.handle({"part": 1, "parts": 1, "s": sounds, "xl": [
			[BELT, "ws", TIE], [PIPE, "ws", TIE], [NEST, "ws", BREATH], [PORT, "ws", MEND], [TANK, "ws", MEND], [DRILL, "dr", SWING, "dm", BREATH, "dn", OPENED, "da", 24, "db", 312, "dw", 360, "dl", 460], [ARM, "ws", SWING, "wm", 2],
			[GATE, "op", OPENING, "cl", OPENED], [WORM, "pr", STANDUP, "pd", BREATH, "at", MEND, "fo", CHARGE],
			[BITER, "ws", BREATH, "wp", 1000000, "wm", 1, "dy", STANDUP, "dx", TIE, "wc", CHARGE],
			[ROBOT, "ws", CHARGE, "wp", 1000000, "wm", 1, "rp", MEND], [HEAD, "ws", BREATH, "ro", STANDUP, "rx", 1000000, "hr", MEND],
			[BODY, "ws", TIE], [WAGON, "ti", TIE, "td", 500, "ts", 200, "te", MEND, "do", OPENING, "ds", OPENED, "dc", OPENED, "dt", OPENED, "el", SWING]],
		"nl": [["fire-flame", BREATH, STANDUP]], "tm": [[WATER, TIE, OPENED]], "af": [[SUIT, CHARGE, MEND, STANDUP]],
		"al": [[SUIT, TIE, SWING]], "ap": [[TREE, BREATH, 100, 3, 10, 1000, 0, 0], [TREE, TIE, 100, 1, 10, 1000, 0, -50]],
		"at": [[WATER, STANDUP, 100, 1, 40, 1000, 0, 0]]})


## What played since the last call: [file, bus] each.
func _heard() -> Array:
	var out: Array = []
	for p: Array in _fx.sfx.played:
		out.append([p[0], p[2]])
	_fx.sfx.played.clear()
	return out


func _names() -> Array:
	return _heard().map(func(h: Array) -> String: return h[0])


func _file(i: int) -> String:
	return FILES[i - 1].get_file()


func _scan(elapsed := 0.25) -> Dictionary:
	var sources: Array = []
	_ev.scan(Vector2.ZERO, sources, elapsed)
	for i in 12:
		_ev._process(0.016)
	sources.clear()
	_ev.scan(Vector2.ZERO, sources, elapsed)
	var by_key := {}
	for s: Dictionary in sources:
		by_key[str(s["key"])] = s
	return by_key


func _loops() -> void:
	var w := _fx.world
	for i in 60:
		w.put(BELT, Vector2(2.5 + i * 0.4, 3.5))
	var nest := w.put(NEST, Vector2(8, 8))
	var port := w.put(PORT, Vector2(-6, 0))
	var pipe := w.put(PIPE, Vector2(0.5, -2.5))
	var ghost := w.put(NEST, Vector2(6, 6))
	ghost.extra = {"gh": 1}
	var got := _scan()
	var belt: Dictionary = got.get("near/%d" % BELT, {})
	_check(not belt.is_empty() and belt.get("per_group") == 1 and (belt["pos"] as Vector3).x < 4.0,
		"belts: one voice for the lot, at the nearest (%s)" % [belt.get("pos")])
	_check(got.has(str(nest.key)) and not got.has(str(ghost.key)), "a spawner hums, a ghost of one doesn't")
	_check(got.has(str(port.key)), "a roboport hums")
	_check(not got.has("near/%d" % PIPE), "an empty pipe is silent")
	_fluids.fluids[pipe.unit] = [{"amount": 40.0, "capacity": 100.0}]
	_fluids.unpowered[port.key] = 0
	got = _scan()
	_check(got.has("near/%d" % PIPE), "a pipe with fluid in it is heard")
	_check(not got.has(str(port.key)), "a roboport without power is silent")
	_fluids.unpowered.clear()
	w.looks.frozen = {port.unit: true, pipe.unit: true}
	var cold := _scan()
	_check(not cold.has(str(port.key)) and not cold.has("near/%d" % PIPE), "a frozen roboport and pipe are silent")
	w.looks.frozen = {}
	_check(_scan().has(str(port.key)), "thawed, the roboport hums again")
	var tank := w.put(TANK, Vector2(1, 6))
	_check(not _scan().has(str(tank.key)), "a tank is silent")
	_fluids.fluids[tank.unit] = [{"amount": 100.0}]
	_check(not _scan().has(str(tank.key)), "a tank first heard of is silent")
	_fluids.fluids[tank.unit] = [{"amount": 140.0}]
	_check(_scan().has(str(tank.key)) and _scan().has(str(tank.key)), "a tank filling is heard, between the bridge's words too")
	_ev._tank_level[tank.unit][2] -= EventSounds.TANK_HOLD
	_check(not _scan().has(str(tank.key)), "a tank that stopped filling is silent")
	for i in 12:
		w.put(PORT, Vector2(-6 - i * 0.5, 4))
	_fluids.unpowered.clear()
	_check(_scan().keys().filter(func(k: String) -> bool: return k.is_valid_int()).size() <= EventSounds.PER_PROTOTYPE + 4,
		"a dozen roboports: only the nearest few are asked for")
	w.entities.erase(nest.key)
	w.chunks[w.chunk_of(nest.pos)].entities.erase(nest.key)
	w.entities_changed.emit(w.chunk_of(nest.pos))
	_check(not _scan().has(str(nest.key)), "a spawner that is gone is silent")
	_fx.weapons._ground = {1: _ground_at(Vector3(2, 0, 2))}
	_check(_scan().has("fire/1"), "a fire on the ground crackles")
	_fx.weapons._ground.clear()
	_heard()
	_ev._settling = 1.0
	SoundNotes.ground_started("fire-flame", Vector3(2, 0, 2))
	_check(_names().is_empty(), "a fire met on arriving: no start")
	_ev._settling = 0.0
	SoundNotes.ground_started("fire-flame", Vector3(2, 0, 2))
	_check(_heard() == [[_file(STANDUP), "Weapons"]], "a fire's start sounds")


class Flame:
	extends RefCounted
	var name := "fire-flame"
	var pos := Vector3.ZERO
	var gone := -1.0


func _ground_at(at: Vector3) -> Flame:
	var f := Flame.new()
	f.pos = at
	return f


func _inserters() -> void:
	var w := _fx.world
	var arms: Array = []
	for i in 3:
		arms.append(w.put(ARM, Vector2(1 + i, 1)))
	var far := w.put(ARM, Vector2(200, 1))
	_heard()
	for a: Thing in arms + [far]:
		w.animator.arm_working[a.unit] = 1
		SoundNotes.inserter(a)
	_check(_names() == [_file(SWING), _file(SWING)], "inserters: a swing each as the hand sets off, two at once at most, none far away")
	_ev._swing()
	_check(_names().is_empty(), "inserters: no second swing sound while the first plays")
	for unit in _ev._swinging:
		_ev._swinging[unit][1] = 0
	_ev._busy.clear()
	w.animator.arm_working.erase(arms[0].unit)
	_ev._swing()
	_check(_names() == [_file(SWING)], "inserters: again for the hand still going, not for the one that stopped")
	for unit in _ev._swinging:
		_ev._swinging[unit][1] = 0
	_ev._busy.clear()
	_fx.movers.at[70] = [Vector3(1, 1, 1), ROBOT]
	SoundNotes.mending(70, ROBOT, true)
	MomentHold.on = true  # the Esc menu's pause: the hands and the robot stand still
	_ev._process(0.016)
	_check(_names().is_empty(), "paused: no inserter swings and no robot mends again")
	MomentHold.on = false
	_tick_on()
	_ev._process(0.016)
	var resumed := _names()
	resumed.sort()
	_check(resumed == [_file(SWING), _file(MEND)], "and both go on with the game: %s" % [resumed])
	# Factorio itself stands still (its own pause, a long save): no tick from the bridge for over half a second.
	_ev._process(0.016)
	OS.delay_msec(600)
	for unit in _ev._swinging:
		_ev._swinging[unit][1] = 0
	_ev._busy.clear()
	for unit in _ev._mending:
		_ev._mending[unit][1] = 0
	_names()
	_ev._process(0.016)
	_check(_names().is_empty(), "the game stands still: no inserter swings and no robot mends again")
	_tick_on()
	_ev._process(0.016)
	_check(_names().size() == 2, "and both go on with its next tick")
	# The menu backdrop plays a recording, with no ticks from a bridge.
	_fx.picture_only = true
	OS.delay_msec(600)
	for unit in _ev._swinging:
		_ev._swinging[unit][1] = 0
	_ev._busy.clear()
	_ev._process(0.016)
	_check(_names().has(_file(SWING)), "the menu backdrop swings on without a bridge")
	_fx.picture_only = false
	_tick_on()
	SoundNotes.mending(70, ROBOT, false)
	_fx.movers.at.erase(70)
	w.animator.arm_working.clear()


## A tick from the bridge: the game goes on.
func _tick_on() -> void:
	root.get_node("Bridge").server_tick += 1


func _doors() -> void:
	var gate := _fx.world.put(GATE, Vector2(4, 0))
	_heard()
	SoundNotes.state_changed(gate, 0)
	_check(_names().is_empty(), "a gate's first word is silent")
	SoundNotes.state_changed(gate, 1)
	SoundNotes.state_changed(gate, 2)
	_check(_names() == [_file(OPENING)], "a gate opening sounds once")
	SoundNotes.state_changed(gate, 3)
	SoundNotes.state_changed(gate, 0)
	_check(_names() == [_file(OPENED)], "a gate closing sounds once")
	for open: bool in [true, true, false, true]:
		SoundNotes.door("d", gate.unit, open, Vector3(4, 0, 0), "op", "cl")
	_check(_names() == [_file(OPENED), _file(OPENING)], "a door: as it changes, not for how it was found")
	_ev._open["d"][1] -= EventSounds.SEEN + 1
	SoundNotes.door("d", gate.unit, false, Vector3(4, 0, 0), "op", "cl")
	_check(_names().is_empty(), "a door not seen for a while is met as it is")


func _enemies() -> void:
	var worm := _fx.world.put(WORM, Vector2(5, 5))
	_heard()
	for a: float in [0.0, 0.3, 0.8, 1.0, 1.0, 1.5, 1.0, 0.5, 0.0]:
		SoundNotes.worm(worm.unit, a, Vector3(5, 0, 5))
	_check(_names() == [_file(STANDUP), _file(BREATH), _file(MEND), _file(CHARGE)], "a worm: up, ready, attack, down, once each")
	var near: Array = [["small-biter", Vector2(3, 3), BITER], ["small-biter", Vector2(4, 3), BITER]]
	_check(_ev.chatter(near, 0.25) and _heard() == [[_file(BREATH), "Enemies"]], "biters call by the list, one at a time at most")
	_check(_ev.died(_fx.world.protos.entity(BITER), Vector3(3, 0, 3), true) and _names() == [_file(TIE), _file(STANDUP)],
		"a biter dies: its splash and its cry")
	_model.demolishers = {7: {"proto": HEAD, "segments": [{"proto": HEAD, "position": Vector2(10, 0), "orientation": 0.0},
			{"proto": BODY, "position": Vector2(14, 0), "orientation": 0.0}, {"proto": BODY, "position": Vector2(6, 0), "orientation": 0.0}]}}
	var got := _scan()
	_check(got.has("demolisher/7") and (got.get("demolisher-body/7", {}).get("pos", Vector3.ZERO) as Vector3).x == 6.0,
		"a demolisher: its head and its nearest part grind")
	_check(_names().has(_file(STANDUP)), "a demolisher roars by its chance")
	_model.demolishers.clear()
	_scan()
	_heard()
	_ev.handle({"t": "esnd", "p": HEAD, "c": "hr", "x": 256, "y": 512})
	_check(_fx.sfx.played.size() == 1 and _fx.sfx.played[0][1] == Vector3(1, 0.5, 2) and _heard() == [[_file(MEND), "Enemies"]],
		"esnd: a hurt demolisher roars where it is")
	_ev.handle({"t": "esnd", "p": HEAD, "c": "im", "x": 256, "y": 512, "s": STANDUP, "v": 40})
	_check(_heard() == [[_file(STANDUP), "Environment"]], "esnd: a crash plays the sound it names")


func _robots_trains() -> void:
	_fx.movers.robots = 5
	_ev._busy.clear()
	_scan()
	_check(_names() == [_file(CHARGE)], "robots chirp, one at a time at most")
	_fx.movers.robots = 0
	_fx.movers.at[50] = [Vector3(2, 1, 2), ROBOT]
	SoundNotes.mending(50, ROBOT, true)
	_ev._mend()
	_ev._mend()
	_check(_names() == [_file(MEND)], "a robot mending: its sound, not over itself")
	SoundNotes.mending(50, ROBOT, false)
	_ev._mend()
	_check(_ev._mending.is_empty(), "a robot that stopped mending is forgotten")
	_fx.movers.at[60] = [Vector3(5, 0.2, 0), WAGON]
	_model.trains = {3: {"state": "on_the_path", "carriages": [60]}}
	_scan()
	_model.trains[3]["state"] = "wait_station"
	_scan()
	_check(_names() == [_file(OPENING)], "a wagon's doors open as its train starts to wait")
	_model.trains[3]["state"] = "on_the_path"
	_scan()
	_check(_names() == [_file(OPENED)], "and shut as it leaves")
	_model.trains = {4: {"state": "on_the_path", "carriages": [60]}}
	_scan()
	_check(_names().is_empty(), "coupled into another train, its doors as they were: silent")
	_model.trains = {5: {"state": "wait_station", "carriages": [60]}}
	_scan()
	_check(_names() == [_file(OPENING)], "in a train of another id that waits: they open")
	_model.trains.clear()
	var sources: Array = []
	var wagon := _fx.world.protos.entity(WAGON)
	for i in 21:
		_ev.vehicle(60, wagon, Vector3(5, 1, 0), 20.0, false, 0.25, sources)
	_check(_names() == [_file(TIE), _file(TIE)] and sources.is_empty(), "a wagon over 105 tiles: a tie every 50, no elevated rail on the ground")
	for i in 40:
		_ev.vehicle(60, wagon, Vector3(5, 1, 0), 11.0, false, 0.25, sources)
	_check(_names().is_empty(), "a wagon slower than the ties sound at: silent")
	_fx.movers.at[60][0] = Vector3(5, 3.2, 0)
	_ev.vehicle(60, wagon, Vector3(5, 1, 0), 20.0, false, 0.0, sources)
	_check(sources.size() == 1 and sources[0]["key"] == "elevated/60", "on an elevated rail its hum")
	for i in 11:
		_ev.vehicle(60, wagon, Vector3(5, 1, 0), 20.0, false, 0.25, sources)
	_check(_names() == [_file(MEND)], "and an elevated rail's own ties")


func _armour() -> void:
	var a := _fx.avatar
	_fx.world.ground = WATER
	_heard()
	a.flying = true
	_ev._flight()
	_ev._flight()
	var sources: Array = []
	_ev.flight_source(sources)
	_check(_names() == [_file(CHARGE)] and sources.size() == 1, "mech armour takes off, and its thrusters run")
	a._fly_down = true
	_ev._flight()
	a.flying = false
	a._fly_down = false
	_ev._flight()
	sources.clear()
	_ev.flight_source(sources)
	_check(_names() == [_file(STANDUP), _file(OPENED)] and sources.is_empty(), "it comes down, and lands on what is under it")
	_ev.armour_step(Vector3.ZERO)
	_check(_names() == [_file(TIE), _file(SWING)], "its steps: plates and joints")
	a.armor = ""
	_ev.armour_step(Vector3.ZERO)
	_check(_names().is_empty(), "no armour: none")
	_fx.world.ground = 0


func _accents() -> void:
	# 32 frames at 30 a second, frame 8 for every way, frame 20 only facing east (bit 1).
	var list: Array = [[32.0, 30.0, [8.0, TIE, 0], [20.0, MEND, 2]]]
	var north: Array = [list, Vector3.ZERO, 0.0, "m", 1]
	var east: Array = [list, Vector3.ZERO, 0.0, "m", 2]
	for i in 128:  # two turns of 1.0667 s
		_ev.accents(north, 1.0 / 60.0)
	_check(_names() == [_file(TIE), _file(TIE)], "accents: at their frame, once a turn")
	for i in 64:
		_ev.accents(east, 1.0 / 60.0)
	_check(_names() == [_file(TIE), _file(MEND)], "accents: only for the ways the machine faces")
	var drill := _fx.world.put(DRILL, Vector2(3, 3))
	var heard: Array = []
	for t: float in [0.1, 1.0, 5.5, 6.5, 7.8]:
		_fx._accents = {drill.unit: [list, Vector3(3, 1, 3), t, "big-drill", 1]}
		var got := _scan()
		heard.append([got.has("dr/%d" % drill.unit), got.has("dm/%d" % drill.unit)])
	_check(heard == [[false, false], [true, false], [false, false], [false, true], [false, false]] and _names() == [_file(OPENED)],
		"a big drill: drilling, on the move, and the stop as it gets there: %s" % [heard])
	_fx._accents = {}


func _ambience() -> void:
	_scan(1.0)
	_heard()
	for i in 2:
		_fx.world.put(TREE, Vector2(-3 - i, 2))
	_scan(10.0)
	_check(not _names().has(_file(BREATH)), "ambience: too few trees, silent")
	for i in 4:
		_fx.world.put(TREE, Vector2(-3 - i, 4))
	_scan(10.0)
	var day := _names()
	_check(day.has(_file(BREATH)) and day.has(_file(TIE)), "ambience: enough of them, by day both sounds")
	_fx.sfx.ambience.darkness = 1.0
	_scan(10.0)
	var night := _names()
	_check(night.has(_file(BREATH)) and not night.has(_file(TIE)), "ambience: a day sound is silent by night")
	_fx.world.ground = WATER
	_scan(10.0)
	_check(_names().has(_file(STANDUP)), "ambience: water laps")
	_fx.world.ground = 0


func _off() -> void:
	StepSounds.events_on = false
	_heard()
	var gate := _fx.world.put(GATE, Vector2(4, 4))
	for s in 4:
		SoundNotes.state_changed(gate, s)
	_check(_scan(10.0).is_empty() and not _ev.chatter([["small-biter", Vector2(3, 3), BITER]], 0.25), "--event-sounds=off: no loops, no calls")
	_check(_names().is_empty() and not EventSounds.allows("achievement_unlocked") and EventSounds.allows("cannot_build"),
		"--event-sounds=off: nothing plays, the older sounds still do")
	StepSounds.events_on = true
	_check(SoundNotes.plays("at") and not SoundNotes.plays("zz"), "what the list has a sound for")
	_fx.steps.handle({"part": 1, "parts": 1, "s": [["base/sound/train-tie-1", 100, 1]], "tl": [[1, 1]]})
	_check(not _ev.chatter([["small-biter", Vector2(3, 3), BITER]], 0.25) and not SoundNotes.plays("at"),
		"an older bridge's list, without event sounds: the older calls and worm roars play")
	_fx.steps.reset()
	_check(_scan(10.0).is_empty() and _names().is_empty(), "a bridge without the list: silent")
	_ev.reset()
	_fx.remove_child(_ev)
	_check(SoundNotes.sink == null, "gone from the tree: nothing is told any more")
	_ev.free()
