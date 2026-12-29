extends RefCounted
## Factorio's own smoke, as the bridge's data stage lists it (`smk`, scripts/smoke_data.lua, docs/PROTOCOL.md):
## where each machine's smoke comes out, how often, its colour, size, life and rise, and the standing effects of
## oil fields, geysers, chimneys and lava fires. With them the load of the generators near the player, which their
## smoke follows, and the wind. machine_plumes.gd and standing_fx.gd draw from it; world.protos holds it.
##
## A bridge that doesn't send it (an older one) leaves `ready` false, and then smoke comes from the client's table.

const Switches := preload("res://scripts/switches.gd")
const Wire := preload("res://scripts/util/wire.gd")

## --smoke-data=old: machine smoke from the client's own table and as bright by night as before, no standing effects.
static var enabled := Switches.value("--smoke-data", "") != "old"

const TICKS := 60.0
## A burner's puffs a second for a frequency of 1: measured on Factorio's pictures of furnaces and burner drills, whose
## smokes come about every 120 / frequency ticks (a stone furnace's 5 every 24, a steel one's 10 every 12 to 14).
const CYCLES := 0.5
## A steam engine's or turbine's load while nothing says it (an older bridge, a recorded picture). A boiler's follows the
## engines near it; without any, it is taken as full.
const UNKNOWN_LOAD := 0.25
## Factorio's own (2.1.28), for a bridge that sends no list and for pictures recorded before it: name -> [frequency,
## the smoke (0 `smoke`, 1 `light-smoke`, 2 `turbine-smoke`), places north, east, south, west, deviation, speed up a tick].
const VANILLA := {
	"stone-furnace": [5.0, 0, [0.0, -0.8, 0.8, 0.0, 0.0, 0.8, -0.8, 0.0], 0.1, 0.08],
	"steel-furnace": [10.0, 0, [0.7, -1.2, 1.2, 0.7, -0.7, 1.2, -1.2, -0.7], 0.0, 0.08],
	"boiler": [15.0, 0, [-1.1875, -1.484375, 0.625, -2.1875, 1.203125, -1.0, -0.59375, -0.265625], 0.0, 0.0],
	"burner-mining-drill": [3.0, 0, [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0], 0.1, 0.0],
	"burner-inserter": [9.0, 0, [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0], 0.1, 0.0],
	"burner-generator": [9.0, 0, [0.9, 0.0, -2.0, -2.0, 0.9, 0.0, -2.0, -2.0], 0.1, 0.0],
	"steam-engine": [0.3125, 1, [0.9, 0.0, -2.0, -2.0, 0.9, 0.0, -2.0, -2.0], 0.0, 0.08],
	"steam-turbine": [0.3125, 2, [0.0, -1.0, 0.75, -0.75, 0.0, -1.0, 0.75, -0.75], 0.0, 0.08],
}
const VANILLA_PICTURES := ["chemical-plant", "oil-refinery", "foundry"]


class Smoke:
	var life := 10.0  # seconds
	var fade_in := 0.0  # shares of the life
	var fade_away := 0.0
	var spread := 0.0  # the share of the life it grows in; 0: its end size at once
	var start_scale := 1.0
	var end_scale := 1.0
	var color := Color(0.375, 0.375, 0.375, 0.375)  # premultiplied, as Factorio's tints are
	var wind := true
	var slowing := 0.995
	var file := ""
	var width := 4.75  # tiles, at scale 1


class Source:
	var smoke: Smoke
	var frequency := 0.0
	var places: Array[Vector2] = []  # north, east, south, west: x east, y south on the screen, from the machine's middle
	var deviation := Vector2.ZERO
	var height := 0.0
	var speed := 0.0  # up, tiles a second
	var speed_deviation := 0.0
	var slowing := 0.965  # what a tick leaves of `speed`


## One layer of an animation.
class Anim:
	var file := ""
	var size := Vector2.ONE  # tiles, at scale 1 with the layer's own scale in it
	var frames := 1
	var line := 1
	var speed := 1.0  # frames a tick
	var shift := Vector2.ZERO  # tiles
	var tint := Color.WHITE  # premultiplied
	var glow := false
	var origin := Vector2i.ZERO  # pixels in the file
	var frame_px := Vector2i.ONE


var ready := false
var version := 0  # goes up with each whole list, and when it is dropped
var anims: Array[Anim] = []
var smokes: Array[Smoke] = []
var sources := {}  # proto id -> Array[Source]
var pictures := {}  # proto id -> true: its smoke is a picture of its own (a chemical plant)
var visuals: Array[Dictionary] = []  # `vs` records as sent
var standing := {}  # proto id -> [[visual index from 1, ...] a variation, hidden under a building]
var working := {}  # proto id -> [visual index from 1, ...]: a mod machine's fire and smoke while it works (`wk`)
var decor := {}  # decorative id -> the same lists
var loads := {}  # unit -> 0 to 1
var wind := Vector2.ZERO  # where it blows to (x east, y south), ZERO: not said
var wind_speed := 1.2  # tiles a second (Factorio's 0.02 a tick)

var _parts := {}
var _load_sum := 0.0
var _load_n := 0


## A list of Factorio's own machines, by their names.
static func vanilla(by_name: Dictionary) -> RefCounted:
	var s: RefCounted = new()
	var kinds: Array[Smoke] = []
	for c: Array in [[0.4, 0.4, 0.2, 0.0], [0.5, 0.3, 0.2, 0.0], [0.5, 0.3, 0.8, 0.05]]:
		var smoke := Smoke.new()
		smoke.color = Color(float(c[0]), float(c[0]), float(c[0]), float(c[1]))
		smoke.start_scale = float(c[2])
		smoke.fade_in = float(c[3])
		smoke.fade_away = 1.0 - smoke.fade_in
		smoke.spread = 1.0
		smoke.file = "base/graphics/entity/smoke/smoke.png"
		kinds.append(smoke)
	for name: String in VANILLA:
		if not by_name.has(name):
			continue
		var v: Array = VANILLA[name]
		var src := Source.new()
		src.frequency = float(v[0])
		src.smoke = kinds[int(v[1])]
		for d in 4:
			src.places.append(Vector2(float(v[2][d * 2]), float(v[2][d * 2 + 1])))
		src.deviation = Vector2.ONE * float(v[3])
		src.speed = float(v[4]) * TICKS
		var list: Array[Source] = [src]
		s.sources[int(by_name[name].id)] = list
	for name: String in VANILLA_PICTURES:
		if by_name.has(name):
			s.pictures[int(by_name[name].id)] = true
	s.version = 1
	return s


func clear() -> void:
	ready = false
	version += 1
	anims.clear()
	smokes.clear()
	sources.clear()
	pictures.clear()
	visuals.clear()
	standing.clear()
	working.clear()
	decor.clear()
	loads.clear()
	_parts.clear()
	_load_sum = 0.0
	_load_n = 0


func handle(msg: Dictionary) -> void:
	if not enabled:
		return
	if msg.has("part"):
		var part := int(msg["part"])
		if part == 1:
			_parts.clear()
		_parts[part] = msg
		if _parts.size() == int(msg.get("parts", 1)):
			_read()
			_parts.clear()
		return
	var ld := Wire.array(msg.get("ld"))
	var whole := int(msg.get("all", 0)) == 1  # every load there is, after messages were lost
	if whole:
		loads.clear()
	for i in range(0, ld.size() - 1, 2):
		if int(ld[i + 1]) < 0:
			loads.erase(int(ld[i]))  # gone, or no longer near
		else:
			loads[int(ld[i])] = clampf(float(ld[i + 1]) / 100.0, 0.0, 1.0)
	if whole or not ld.is_empty():
		_load_sum = 0.0
		_load_n = loads.size()
		for u in loads:
			_load_sum += float(loads[u])
	var w := Wire.array(msg.get("w"))
	if w.size() == 2:
		var a := float(w[0]) / 1000.0 * TAU
		wind = Vector2(sin(a), -cos(a))
		wind_speed = float(w[1]) / 100000.0 * TICKS


## How hard a machine works, 0 to 1: a generator's load as the bridge says it, a boiler's as its engines'.
func load_of(unit: int, type: String) -> float:
	if type == "generator":
		if loads.has(unit):
			return float(loads[unit])
		return _load_sum / _load_n if _load_n > 0 else UNKNOWN_LOAD
	if type == "boiler" and _load_n > 0:
		return _load_sum / _load_n
	return 1.0


## Puffs a second of one source. Factorio counts a generator's by the tick, the others' by the turn of their animation.
static func rate_of(source: Source, type: String, share: float) -> float:
	return source.frequency * (TICKS if type == "generator" else CYCLES) * share


func _all(key: String) -> Array:
	var out: Array = []
	for i in range(1, _parts.size() + 1):
		out.append_array(Wire.array((_parts.get(i, {}) as Dictionary).get(key)))
	return out


func _read() -> void:
	var parts := _parts
	_parts = {}
	clear()
	_parts = parts
	for r: Array in _all("an"):
		anims.append(_anim(r))
	for r: Array in _all("sm"):
		smokes.append(_smoke(r))
	for v in _all("vs"):
		visuals.append(v as Dictionary if v is Dictionary else {})
	for r: Array in _all("e"):
		var list: Array[Source] = []
		for s: Array in Wire.array(r[1]):
			var src := _source(s)
			if src != null:
				list.append(src)
		if not list.is_empty():
			sources[int(r[0])] = list
	for r: Array in _all("wp"):
		pictures[int(r[0])] = true
	for r: Array in _all("v"):
		standing[int(r[0])] = [Wire.array(r[1]), int(r[2]) == 1]
	for r: Array in _all("dv"):
		decor[int(r[0])] = Wire.array(r[1])
	for r: Array in _all("wk"):
		working[int(r[0])] = Wire.array(r[1])
	ready = not smokes.is_empty() or not visuals.is_empty()
	version += 1


static func _anim(r: Array) -> Anim:
	var a := Anim.new()
	if r.size() < 16:
		return a
	a.file = str(r[0])
	a.frame_px = Vector2i(int(r[1]), int(r[2]))
	a.size = Vector2(a.frame_px) * (float(r[6]) / 1000.0 / 32.0)
	a.frames = maxi(1, int(r[3]))
	a.line = maxi(1, int(r[4]))
	a.speed = float(r[5]) / 1000.0
	a.shift = Vector2(float(r[7]), float(r[8])) / 1000.0
	a.tint = Color(float(r[9]) / 1000.0, float(r[10]) / 1000.0, float(r[11]) / 1000.0, float(r[12]) / 1000.0)
	a.glow = int(r[13]) == 1
	a.origin = Vector2i(int(r[14]), int(r[15]))
	return a


func _smoke(r: Array) -> Smoke:
	var s := Smoke.new()
	if r.size() < 13:
		return s
	var ticks := maxf(1.0, float(r[0]))
	s.life = ticks / TICKS
	s.fade_in = clampf(float(r[1]) / ticks, 0.0, 1.0)
	s.fade_away = clampf(float(r[2]) / ticks, 0.0, 1.0)
	s.spread = clampf(float(r[3]) / ticks, 0.0, 1.0)
	s.start_scale = float(r[4]) / 1000.0
	s.end_scale = float(r[5]) / 1000.0
	s.color = Color(float(r[6]) / 1000.0, float(r[7]) / 1000.0, float(r[8]) / 1000.0, float(r[9]) / 1000.0)
	s.wind = int(r[10]) == 1
	s.slowing = float(r[11]) / 1000.0
	var at := int(r[12])
	if at >= 1 and at <= anims.size():
		s.file = anims[at - 1].file
		s.width = anims[at - 1].size.x
		var t := anims[at - 1].tint
		s.color = Color(s.color.r * t.r, s.color.g * t.g, s.color.b * t.b, s.color.a * t.a)
	return s


func _source(r: Array) -> Source:
	if r.size() < 16 or int(r[0]) < 1 or int(r[0]) > smokes.size():
		return null
	var s := Source.new()
	s.smoke = smokes[int(r[0]) - 1]
	s.frequency = float(r[1]) / 1000.0
	for d in 4:
		s.places.append(Vector2(float(r[2 + d * 2]), float(r[3 + d * 2])) / 1000.0)
	s.deviation = Vector2(float(r[10]), float(r[11])) / 1000.0
	s.height = float(r[12]) / 1000.0
	s.speed = float(r[13]) / 100000.0 * TICKS
	s.speed_deviation = float(r[14]) / 100000.0 * TICKS
	s.slowing = float(r[15]) / 1000.0
	return s
