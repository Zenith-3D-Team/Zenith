extends RefCounted
## A vehicle's working sound as Factorio plays it: every `main_sounds` layer of its prototype's
## working_sound (the tank's engine driving, tracks and idle engine; the car's engine driving and idle
## engine) at once, each layer's volume and pitch following the vehicle's activity by its own
## activity_to_volume_modifiers / activity_to_speed_modifiers (sound_bank.gd's Layer, read from the install's
## prototypes at run time). Before (`--vehicle-sound=old`) Zenith played only the first layer, at one pitch,
## from fx.gd's VEHICLE_SOUNDS table: the tank's driving loop alone.
##
## Activity: Factorio's docs don't say what a vehicle's activity is. Taken here as its speed in tiles a tick
## (LuaEntity.speed's unit), the reading the prototypes' numbers fit: the tank's driving layer reaches its top
## pitch 1.2 at 0.13 tiles a tick (about 29 km/h) and its driving and tracks layers rise from their file's
## volume standing to about twice it at the tank's top speed, the idle engine falling to about two thirds.
## `--vehicle-sound=top`: the first reading (speed over the fastest seen of that prototype this session, at
## least MIN_TOP tiles a second, with the layers' volume held at their file's): the driving layers never got
## louder with speed and reached their top pitch at a crawl, so the idle engine's beat stood out.
## The layers play while the vehicle moves or someone sits in it (the engine on); a parked, empty one is silent,
## as before.

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Switches := preload("res://scripts/switches.gd")

## The lowest top speed assumed, tiles a second (so the first slow metres don't count as full speed).
const MIN_TOP := 8.0
## Moving, tiles a second (fx.gd's gate for the driving loop before).
const MOVING := 0.4
## The loudest a layer gets.
const MAX_VOLUME := 1.0

static var old := Switches.has("--vehicle-sound=old")
static var by_top := Switches.has("--vehicle-sound=top")
## The layers follow the vehicle as drawn each frame (fx.gd `_vehicle_voice_at`); `--vehicle-sound-follow=off`:
## placed where each scan saw it (four times a second).
static var follow := not Switches.has("--vehicle-sound-follow=off")
static var _top := {}  # prototype name -> fastest seen, tiles a second


## Activity from `speed` (tiles a second): tiles a tick, or with `--vehicle-sound=top` 0..1 of prototype
## `proto`'s top speed seen.
static func activity(proto: String, speed: float) -> float:
	if not by_top:
		return maxf(speed, 0.0) / 60.0
	var top := maxf(float(_top.get(proto, MIN_TOP)), MIN_TOP)
	if speed > top:
		top = speed
		_top[proto] = top
	return clampf(speed / top, 0.0, 1.0)


## The vehicle a loop voice's key ("v<unit>", "v<unit>:<layer>") belongs to, or 0 for any other key.
static func unit_of(key: Variant) -> int:
	if not key is String:
		return 0
	var k: String = key
	if not k.begins_with("v") or k.length() < 2 or not k.substr(1, 1).is_valid_int():
		return 0
	return maxi(int(k.substr(1).get_slice(":", 0)), 0)


## The loop sources (sfx.gd's set_loops) for one vehicle, or [] when it is silent: one per layer, keyed
## "v<unit>:<layer>", grouped by prototype and layer.
static func sources(rules: SoundBank.Loop, proto: String, unit: int, at: Vector3, speed: float, inside: bool) -> Array:
	var out: Array = []
	if rules == null or rules.layers.is_empty():
		return out
	if speed <= MOVING and not inside:
		return out
	var a := activity(proto, speed) if speed > MOVING else 0.0
	for i in rules.layers.size():
		var layer: SoundBank.Layer = rules.layers[i]
		var d: SoundBank.SoundDef = layer.sound
		var f := unit % d.files.size()  # one variation per vehicle, as for machines
		var vol := d.max_volumes[f]
		if layer.match_volume:
			var m := SoundBank.activity_value(layer.volume_mods, a)
			# (--vehicle-sound=top: at most the file's own volume, as its 0..1 activity took the prototypes'
			# non-inverted modifiers to 5x and more.)
			vol *= minf(m, 1.0) if by_top else m
		var pitch := 1.0
		if layer.match_speed:
			pitch = SoundBank.activity_value(layer.speed_mods, a)
		if vol <= 0.001:
			continue
		out.append({"key": "v%d:%d" % [unit, i], "pos": at, "path": d.files[f], "volume": minf(vol, MAX_VOLUME),
			"pitch": clampf(pitch, 0.25, 4.0), "reach": d.reach, "curve": d.attenuation, "group": "%s:%d" % [proto, i],
			"per_group": rules.max_per_prototype, "own": inside, "fade_in": layer.fade_in, "fade_out": layer.fade_out,
			"doppler": rules.doppler})
	return out
