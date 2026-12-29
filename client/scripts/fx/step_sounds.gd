extends RefCounted
## The character's steps as Factorio's prototypes give them (step 5 task 3a): the bridge's `steps` message
## (its data stage's zenith-step-sounds, step_sounds.lua) lists each tile's, rail's, resource's and
## decorative's walking_sound, the belts' and heat pipes' utility sounds and armours' step sounds. fx.gd
## asks here first and plays the answer with sfx.play_def, at the prototype's volume and variations, mods'
## files too (sound_bank.gd finds them in their folder or zip). It falls back to its own name table when
## there is no list (an older bridge, or the bridge's data stage couldn't make it), when a sound's files
## aren't on this PC (a server elsewhere with mods this PC hasn't), or with `--steps=table`.
##
## A tile the list knows without a walking sound (deep water, lava, empty space) is walked on in silence.
## Armours' sounds are played by event_sounds.gd.
##
## The same list carries every entity's event sounds (`xl`: a gate's opening, a robot's chirp, a pentapod's
## call and death, working sounds the text scan can't find), the fires', beams' and streams' by name
## (`nl`), a tile under wheels or under mech armour coming down (`tm`) and the armour's flight (`af`).
## Ask with event(), named_sound(), tile_sound() and flight_sound(): each a SoundDef or null (no list, no
## such sound, its files aren't here, or `--event-sounds=off`).

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Switches := preload("res://scripts/switches.gd")
const Wire := preload("res://scripts/util/wire.gd")

## `--steps=table`: the name table as before, whatever the bridge sends.
static var use_table := Switches.has("--steps=table")

## `--event-sounds=off`: none of the sounds that came with `xl`, `nl`, `tm` and `af`, as before them.
static var events_on := not Switches.has("--event-sounds=off")

## What a lookup gives for a sound that is listed as none.
const SILENT := 0

## [key (prefix String or Array of files), volume x 100, count] per sound, from 1 (index 0 unused).
var _sounds: Array = [null]
var tiles := {}  # tile id -> sound
var entities := {}  # entity prototype id -> sound (rails, resources)
var decoratives := {}  # decorative id -> sound
var armor := {}  # item id -> [steps sound, moving sound]
var utility: Array = [0, 0]  # [metal (belts), heat pipe]
var night_vision: Array = [0, 0]  # [activate, deactivate] of the night vision equipment
var events := {}  # entity prototype id -> {code: sound}; `wm` and `wp` are numbers, not sounds
var named := {}  # prototype name -> [working sound, activate sound] (fires, beams, streams, projectiles)
var tile_more := {}  # tile id -> [driving sound, landing sound]
var flight := {}  # item id -> [take-off, flight, landing]
var accents := {}  # entity prototype id -> [[frames, frames a second, [frame, sound, directions], ...], ...]
var around := {}  # tree or plant prototype id -> [[sound, radius, least, most, ratio, pause seconds, darkness threshold], ...]
var tile_around := {}  # tile id -> the same
## True once a whole list came.
var listed := false
## Up by one with every new list, for what is kept of it elsewhere.
var serial := 0
var _gathering: Dictionary = {}
var _defs := {}  # sound -> SoundDef, or null when its files aren't here
var _defs_gen := -1


func reset() -> void:
	_sounds = [null]
	tiles.clear()
	entities.clear()
	decoratives.clear()
	armor.clear()
	events.clear()
	named.clear()
	tile_more.clear()
	flight.clear()
	accents.clear()
	around.clear()
	tile_around.clear()
	utility = [0, 0]
	night_vision = [0, 0]
	listed = false
	serial += 1
	_gathering = {}
	_defs.clear()


## A `steps` part. The list in use changes only once its last part is in.
func handle(msg: Dictionary) -> void:
	var part := int(msg.get("part", 1))
	if part == 1 or _gathering.is_empty():
		_gathering = {"s": [null], "tl": {}, "el": {}, "dl": {}, "al": {}, "xl": {}, "nl": {}, "tm": {}, "af": {}, "ac": {}, "ap": {}, "at": {},
				"u": [0, 0], "nv": [0, 0]}
	for e in Wire.array(msg.get("s")):
		_gathering["s"].append(e if e is Array and e.size() >= 3 else null)
	for key in ["tl", "el", "dl"]:
		var into: Dictionary = _gathering[key]
		for rec in Wire.array(msg.get(key)):
			if rec is Array and rec.size() >= 2:
				into[int(rec[0])] = int(rec[1])
	for rec in Wire.array(msg.get("al")):
		if rec is Array and rec.size() >= 3:
			_gathering["al"][int(rec[0])] = [int(rec[1]), int(rec[2])]
	for rec in Wire.array(msg.get("xl")):
		if rec is Array and rec.size() >= 3:
			var codes := {}
			for i in range(1, rec.size() - 1, 2):
				codes[str(rec[i])] = int(rec[i + 1])
			_gathering["xl"][int(rec[0])] = codes
	for rec in Wire.array(msg.get("nl")):
		if rec is Array and rec.size() >= 3:
			_gathering["nl"][str(rec[0])] = [int(rec[1]), int(rec[2])]
	for rec in Wire.array(msg.get("tm")):
		if rec is Array and rec.size() >= 3:
			_gathering["tm"][int(rec[0])] = [int(rec[1]), int(rec[2])]
	for rec in Wire.array(msg.get("af")):
		if rec is Array and rec.size() >= 4:
			_gathering["af"][int(rec[0])] = [int(rec[1]), int(rec[2]), int(rec[3])]
	for rec in Wire.array(msg.get("ac")):
		if rec is Array and rec.size() >= 6:
			var one: Array = [float(rec[1]), float(rec[2]) * 0.06]
			for i in range(3, rec.size() - 2, 3):
				one.append([float(rec[i]), int(rec[i + 1]), int(rec[i + 2])])
			_add_to(_gathering["ac"], int(rec[0]), one)
	for key in ["ap", "at"]:
		for rec in Wire.array(msg.get(key)):
			if rec is Array and rec.size() >= 7:
				_add_to(_gathering[key], int(rec[0]), [int(rec[1]), float(rec[2]) / 10.0, int(rec[3]), int(rec[4]),
						float(rec[5]) / 1000.0, float(rec[6]) / 10.0,
						float(rec[7]) / 100.0 if rec.size() >= 8 else 0.0])
	var u = msg.get("u")
	if u is Array and u.size() >= 2:
		_gathering["u"] = [int(u[0]), int(u[1])]
	var nv = msg.get("nv")
	if nv is Array and nv.size() >= 2:
		_gathering["nv"] = [int(nv[0]), int(nv[1])]
	if part < int(msg.get("parts", 1)):
		return
	_sounds = _gathering["s"]
	tiles = _gathering["tl"]
	entities = _gathering["el"]
	decoratives = _gathering["dl"]
	armor = _gathering["al"]
	events = _gathering["xl"]
	named = _gathering["nl"]
	tile_more = _gathering["tm"]
	flight = _gathering["af"]
	accents = _gathering["ac"]
	around = _gathering["ap"]
	tile_around = _gathering["at"]
	utility = _gathering["u"]
	night_vision = _gathering["nv"]
	_gathering = {}
	_defs.clear()
	listed = true
	serial += 1


## What to play for `id` in `map` (tiles, entities, decoratives): a SoundDef, SILENT, or null when the
## list doesn't say (or says a sound whose files aren't here): the table's then.
func lookup(map: Dictionary, id: int) -> Variant:
	if use_table or not listed or not map.has(id):
		return null
	return sound(int(map[id]))


## Sound number `i` as a SoundDef (null when its files aren't here); SILENT for 0.
func sound(i: int) -> Variant:
	if i == 0:
		return SILENT
	if use_table or i < 0 or i >= _sounds.size() or _sounds[i] == null:
		return null
	var gen := SoundBank.generation()
	if gen != _defs_gen:
		_defs.clear()
		_defs_gen = gen
	if not _defs.has(i):
		_defs[i] = _make_def(_sounds[i])
	return _defs[i]


## A utility sound (0 metal, 1 heat pipe), or null.
func utility_sound(which: int) -> Variant:
	if use_table or not listed:
		return null
	var d: Variant = sound(int(utility[which]))
	return d if d is SoundBank.SoundDef else null


## The night vision equipment's own sound as it turns on (`on`) or off, or null (no list, no sound, or its
## file isn't on this PC: Factorio's 2.1 prototype has both, nightvision-on and -off).
func night_vision_sound(on: bool) -> Variant:
	if use_table or not listed:
		return null
	var d: Variant = sound(int(night_vision[0 if on else 1]))
	return d if d is SoundBank.SoundDef else null


static func _add_to(map: Dictionary, id: int, rec: Array) -> void:
	if not map.has(id):
		map[id] = []
	map[id].append(rec)


func _def(i: int) -> SoundBank.SoundDef:
	var d: Variant = sound(i)
	return d if d is SoundBank.SoundDef else null


## An entity's event sound by its code (docs/PROTOCOL.md `steps`, `xl`), or null.
func event(proto: int, code: String) -> SoundBank.SoundDef:
	if not events_on or not events.has(proto):
		return null
	return _def(int(events[proto].get(code, 0)))


## `wm` (how many of the prototype may play at once) or `wp` (its chance to start each tick, in millionths),
## or `fallback`.
func event_number(proto: int, code: String, fallback: int) -> int:
	return int(events[proto].get(code, fallback)) if events_on and events.has(proto) else fallback


## A fire's, beam's, stream's or projectile's own sound by its prototype's name (`start`: its activate sound), or null.
func named_sound(proto_name: String, start := false) -> SoundBank.SoundDef:
	if not events_on or not named.has(proto_name):
		return null
	return _def(int(named[proto_name][1 if start else 0]))


## What a tile sounds like under a vehicle's wheels, or (`landing`) under mech armour coming down, or null.
func tile_sound(tile: int, landing := false) -> SoundBank.SoundDef:
	if not events_on or not tile_more.has(tile):
		return null
	return _def(int(tile_more[tile][1 if landing else 0]))


## The sound numbered `i` in `around` or `tile_around`, or null.
func ambient_sound(i: int) -> SoundBank.SoundDef:
	return _def(i) if events_on else null


## An armour's take-off (0), flight (1) or landing (2) sound, or null.
func flight_sound(item: int, which: int) -> SoundBank.SoundDef:
	if not events_on or not flight.has(item):
		return null
	return _def(int(flight[item][which]))


## An armour's steps (0) or moving (1) sound, or null.
func armor_sound(item: int, which: int) -> SoundBank.SoundDef:
	if not events_on or not armor.has(item):
		return null
	return _def(int(armor[item][which]))


## The files of a listed sound that are found, at its volume; with the rules Factorio's prototypes give
## its first file (priority, reach, pitch, aggregation) when the sound bank knows them. Null when none is found.
static func _make_def(e: Array) -> SoundBank.SoundDef:
	var files := files_of(e)
	var found := PackedStringArray()
	for f in files:
		if f.ends_with(".ogg") and SoundBank.exists(f):
			found.append(f)
	if found.is_empty():
		return null
	var volume := clampf(float(e[1]) / 100.0, 0.0, 4.0)
	var d := SoundBank.SoundDef.new()
	d.files = found
	d.key = found[0]
	var known := SoundBank.sound_for_file(found[0])
	if known != null:
		d.reach = known.reach
		d.attenuation = known.attenuation
		d.priority = known.priority
		d.min_speed = known.min_speed
		d.max_speed = known.max_speed
		d.max_count = known.max_count
		d.remove = known.remove
		d.count_already_playing = known.count_already_playing
		d.progress_threshold = known.progress_threshold
		d.volume_reduction_rate = known.volume_reduction_rate
		d.allow_random_repeat = known.allow_random_repeat
	if e.size() >= 6:
		d.reach = float(e[3]) / 100.0
		d.max_count = int(e[4])
		d.remove = int(e[5]) == 1
	for i in found.size():
		d.min_volumes.append(volume)
		d.max_volumes.append(volume)
	return d


## A listed sound's files: its list, or its prefix's numbered variations (one: prefix.ogg, else prefix-1.ogg).
static func files_of(e: Array) -> PackedStringArray:
	var out := PackedStringArray()
	if e[0] is Array:
		for f in e[0]:
			out.append(str(f))
		return out
	var prefix := str(e[0])
	var n := int(e[2])
	if n <= 1:
		out.append(prefix + ".ogg" if SoundBank.exists(prefix + ".ogg") else prefix + "-1.ogg")
		return out
	for i in range(1, n + 1):
		out.append("%s-%d.ogg" % [prefix, i])
	return out


## The name a step's kind gives it (`step/<name>`): its first file's, without the variation's number.
## The add-on kind a plant's rustle plays as ("rustle/plant"): its own, so an add-on replacing "step"
## doesn't also replace the rustle on top of it (one footfall, two of the add-on's sounds).
static func rustle_kind(d: SoundBank.SoundDef) -> String:
	return "rustle/" + name_of(d)


static func name_of(d: SoundBank.SoundDef) -> String:
	var f := d.files[0].get_file().get_basename() if d != null and not d.files.is_empty() else ""
	var dash := f.rfind("-")
	if dash > 0 and f.substr(dash + 1).is_valid_int():
		f = f.substr(0, dash)
	return f
