extends RefCounted
## What building, mining out and turning things sounds like (v032-snd-w3), as Factorio picks it:
## - the size class from the entity's area against UtilityConstants' thresholds (`small_area_size` 1.5,
##   `medium_area_size` 6.5, `large_area_size` 15, `huge_area_size` 26: below each small, medium, large, huge,
##   else behemoth), so a 3x3 machine plays build-large; the bridge's data stage sends the install's
##   thresholds (`eprops` `ua`, `ba` for a blueprint), these are the defaults;
## - an entity's own build_sound, mined_sound and rotated_sound when its prototype has one (`eprops` `bd`,
##   `md`, `rd`: Space Age's plants, trees' tree-mined, fish, the ghosts'), else the utility sound of its
##   class (`build_large`, `deconstruct_medium`, `rotated_small`...) from the install's table (utility_sounds.gd);
## - a ghost by its size from the entity-ghost's own (`gb`: build_sound, medium_, large_, huge_build_sound);
## - a destroyed building's remnants and the ghost its death leaves: nothing;
## - a blueprint stamped: one `build_blueprint_<size>` by the ghosts' area (`small_blueprint_area_size` 50,
##   200, 400), not each ghost's;
## - a robot's deconstruction (`del` `by` "r"): `deconstruct_robot` (0.25), another player's mining (`by` "p")
##   their entity's mined sound as one's own;
## - tiles laid or mined by the character: the tile's build sound by how many went down, its mined sound;
## - eating raw fish (a use-on-self capsule's own play-sound, `cu`), vehicles' engine start / stop on setting
##   off from standing and on coming to rest, their brakes on a stop from speed, and no fuel (`vsnd`).
## `--build-sounds=old`: as before (the longest side's class, three classes, files at fixed volumes; trees'
## mined sound the swing's; remnants and stamps as builds; no robot, tile, fish or vehicle sounds).
## (A programmable speaker's notes: speaker_sounds.gd.)
## Each choice is [what, sound, volume, bus]: what "u" a utility sound by name (its volume the table's),
## "f" a prototype's sound by prefix at `volume`; null for silence.

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Switches := preload("res://scripts/switches.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")

static var old := Switches.has("--build-sounds=old")

const CLASSES := ["small", "medium", "large", "huge", "behemoth"]
const AREA_DEFAULT := [1.5, 6.5, 15.0, 26.0]
const BLUEPRINT_DEFAULT := [50.0, 200.0, 400.0]
## How long a death's place stays silent for a ghost there, and a stamp's ghosts are gathered (ms).
const DIED_MS := 3000
const STAMP_MS := 1500
const STAMP_GATHER_MS := 150
## Remnant prototypes (what a destroyed building leaves).
const REMNANT_TYPES := ["corpse", "rail-remnants", "character-corpse"]

static var area: Array = AREA_DEFAULT.duplicate()
static var blueprint_area: Array = BLUEPRINT_DEFAULT.duplicate()
## proto id -> {"bd": [prefix, volume], "md": ..., "rd": ..., "vs": [start, stop, no fuel, brakes, brake speed]}
static var own := {}
## The entity-ghost's [small, medium, large, huge], each [prefix, volume] or null.
static var ghost_build: Array = [null, null, null, null]
## tile id -> [small, medium, large, mined], each [prefix, volume] or null.
static var tiles := {}
## capsule item -> [prefix, volume]
static var capsules := {}
## The bridge sent the lists (an older one doesn't: its entities then sound as before by type).
static var has_list := false
## Every choice played, for tests: [what, sound, volume, bus].
static var played: Array = []

## Places a death left recently: "proto,x,y" -> msec.
static var _died := {}


static func reset() -> void:
	area = AREA_DEFAULT.duplicate()
	blueprint_area = BLUEPRINT_DEFAULT.duplicate()
	own = {}
	ghost_build = [null, null, null, null]
	tiles = {}
	capsules = {}
	has_list = false
	played = []
	_died = {}


## [prefix, volume] from the wire's [prefix, volume x 100]; null for anything else (0 included).
static func _sound(v: Variant) -> Variant:
	if v is Array and (v as Array).size() >= 2 and str(v[0]) != "":
		return [str(v[0]), maxf(0.0, float(v[1]) / 100.0)]
	return null


static func _numbers(v: Variant, n: int, fallback: Array) -> Array:
	if not (v is Array) or (v as Array).size() < n:
		return fallback.duplicate()
	var out: Array = []
	for i in n:
		out.append(float(v[i]))
	return out


## Takes an `eprops` message's world sounds.
static func take_eprops(msg: Dictionary) -> void:
	own = {}
	tiles = {}
	capsules = {}
	has_list = msg.has("ua") or msg.has("gb") or msg.has("tsd")
	area = _numbers(msg.get("ua"), 4, AREA_DEFAULT)
	blueprint_area = _numbers(msg.get("ba"), 3, BLUEPRINT_DEFAULT)
	ghost_build = [null, null, null, null]
	var gb = msg.get("gb")
	if gb is Array:
		for i in mini(4, (gb as Array).size()):
			ghost_build[i] = _sound(gb[i])
	var list = msg.get("l")
	if list is Array:
		for rec in list:
			if rec is Array and rec.size() >= 5 and rec[4] is Dictionary:
				var x: Dictionary = rec[4]
				var o := {}
				for k in ["bd", "md", "rd"]:
					var s: Variant = _sound(x.get(k))
					if s != null:
						o[k] = s
				var vs = x.get("vs")
				if vs is Array and (vs as Array).size() >= 5:
					o["vs"] = [_sound(vs[0]), _sound(vs[1]), _sound(vs[2]), _sound(vs[3]), float(vs[4]) / 1000.0]
				if not o.is_empty():
					own[int(rec[0])] = o
	var tsd = msg.get("tsd")
	if tsd is Array:
		for row in tsd:
			if row is Array and (row as Array).size() >= 5:
				tiles[int(row[0])] = [_sound(row[1]), _sound(row[2]), _sound(row[3]), _sound(row[4])]
	var cu = msg.get("cu")
	if cu is Dictionary:
		for k in cu:
			var s: Variant = _sound(cu[k])
			if s != null:
				capsules[str(k)] = s


## Factorio's class of an area: 0 small .. 4 behemoth.
static func class_of_area(a: float) -> int:
	for i in 4:
		if a < float(area[i]):
			return i
	return 4


static func class_of(proto: ProtoDB.EntityProto) -> int:
	return class_of_area(float(proto.tile_size.x * proto.tile_size.y))


## Before: by the longest side, <= 1 small, <= 3 medium, else large.
static func old_class(proto: ProtoDB.EntityProto) -> String:
	var s := maxi(proto.tile_size.x, proto.tile_size.y)
	return "small" if s <= 1 else ("medium" if s <= 3 else "large")


static func _own(proto_id: int, key: String) -> Variant:
	var o: Dictionary = own.get(proto_id, {})
	return o.get(key)


## A death at (proto, x, y) (wire units): a ghost of it there soon after is the death's, not a build.
static func note_died(proto_id: int, x: int, y: int, now: int) -> void:
	if _died.size() > 256:
		for k in _died.keys():
			if now - int(_died[k]) > DIED_MS:
				_died.erase(k)
	_died["%d,%d,%d" % [proto_id, x, y]] = now


static func _death_ghost(proto_id: int, x: int, y: int, now: int) -> bool:
	var k := "%d,%d,%d" % [proto_id, x, y]
	return _died.has(k) and now - int(_died[k]) <= DIED_MS


## An `add` record's sound prototype: a ghost's (`extra.gh`) is its entity's, not the entity-ghost's (so its
## size, a death's place and a stamp's area are the entity's); null when unknown. `ghost` an entity ghost,
## `ui` a ghost or a tile ghost (UI bus, no dust).
static func add_info(protos: ProtoDB, e: Array) -> Dictionary:
	if e.size() < 5:
		return {}
	var proto: ProtoDB.EntityProto = protos.entity(int(e[1]))
	if proto == null:
		return {}
	var ghost: bool = e.size() > 5 and e[5] is Dictionary and (e[5] as Dictionary).has("gh")
	if ghost:
		var inner: ProtoDB.EntityProto = protos.entity(int(e[5]["gh"]))
		if inner != null:
			proto = inner
	return {"proto": proto, "ghost": ghost, "ui": ghost or proto.type == "tile-ghost"}


## What an `add` of `proto` plays: null for nothing (remnants, a death's ghost), else the choice.
## (Resources, trees, rocks, fish and items on the ground are the caller's to leave out, as before.)
## `animated`: a space platform put it up, with the sound of its building animation.
static func build_choice(proto: ProtoDB.EntityProto, ghost: bool, x: int, y: int, now: int, animated := false) -> Variant:
	if proto.type in REMNANT_TYPES:
		return null
	if ghost and _death_ghost(proto.id, x, y, now):
		return null
	var c := class_of(proto)
	if ghost:
		for i in range(mini(c, 3), -1, -1):
			if ghost_build[i] != null:
				return ["f", ghost_build[i][0], ghost_build[i][1], "UI"]
		return ["f", "core/sound/build-ghost-" + ["small", "medium", "large", "large"][mini(c, 3)], 0.6 if c == 0 else 0.7, "UI"]
	var s: Variant = _own(proto.id, "bd")
	if s != null:
		return ["f", s[0], s[1], "UI" if proto.type == "tile-ghost" else "Effects"]
	if animated:
		return ["u", "build_animated_" + CLASSES[mini(c, 3)], 1.0, "Effects"]
	return ["u", "build_" + CLASSES[c], 1.0, "Effects"]


## What its mining out plays (the character's, or another player's).
static func mined_choice(proto: ProtoDB.EntityProto) -> Variant:
	var s: Variant = _own(proto.id, "md")
	if s != null:
		return ["f", s[0], s[1], "UI" if proto.type in ["entity-ghost", "tile-ghost"] else "Effects"]
	if not has_list:
		# An older bridge: as before.
		match proto.type:
			"tree":
				return ["f", "core/sound/mining-wood", 0.8, "Effects"]
			"simple-entity":
				return ["f", "base/sound/deconstruct-bricks", 0.7, "Effects"]
	return ["u", "deconstruct_" + CLASSES[class_of(proto)], 1.0, "Effects"]


static func robot_choice() -> Variant:
	return ["u", "deconstruct_robot", 1.0, "Effects"]


static func rotate_choice(proto: ProtoDB.EntityProto) -> Variant:
	var s: Variant = _own(proto.id, "rd")
	if s != null:
		return ["f", s[0], s[1], "Effects"]
	return ["u", "rotated_" + CLASSES[mini(class_of(proto), 3)], 1.0, "Effects"]


## A stamp's ghosts covering `a` tiles (their bounding box).
static func blueprint_choice(a: float) -> Variant:
	var names := ["small", "medium", "large", "huge"]
	for i in 3:
		if a < float(blueprint_area[i]):
			return ["u", "build_blueprint_" + names[i], 1.0, "Effects"]
	return ["u", "build_blueprint_huge", 1.0, "Effects"]


## `count` tiles of `tile_id` laid at once (Factorio's TileBuildSound small / medium / large; by how many,
## the entity area thresholds: inferred, the docs don't give the rule), or mined (`mined`).
static func tile_choice(tile_id: int, count: int, mined: bool) -> Variant:
	var t: Array = tiles.get(tile_id, [])
	if t.is_empty():
		return null
	var s: Variant = t[3] if mined else t[mini(class_of_area(float(count)), 2)]
	if s == null:
		return null
	return ["f", s[0], s[1], "Effects"]


static func capsule_choice(item: String) -> Variant:
	var s: Variant = capsules.get(item)
	return ["f", s[0], s[1], "Effects"] if s != null else null


## A vehicle's sound: 0 engine start, 1 stop, 2 no fuel, 3 brakes; null for none.
static func vehicle_choice(proto_id: int, which: int) -> Variant:
	var vs: Variant = _own(proto_id, "vs")
	if vs == null or vs[which] == null:
		return null
	return ["f", vs[which][0], vs[which][1], "Effects"]


## The speed (tiles a tick) a vehicle must have had for its brakes to sound on a stop; 0 for none.
static func brake_speed(proto_id: int) -> float:
	var vs: Variant = _own(proto_id, "vs")
	return float(vs[4]) if vs != null and vs[3] != null else 0.0


## Plays a choice at `at` (positional), with an add-on `kind`. True when something was asked for.
## By `by` (fx.gd's sfx), else the game's `instance`.
static func play(choice: Variant, at: Vector3, kind := "", by: Node = null) -> bool:
	if choice == null:
		return false
	played.append(choice)
	if played.size() > 64:
		played.pop_front()
	var sfx = by if by != null else Sfx.instance
	if sfx == null or not is_instance_valid(sfx):
		return false
	if str(choice[0]) == "u":
		return bool(sfx.utility(str(choice[1]), at, kind))
	var def := _def(str(choice[1]), float(choice[2]))
	if def == null:
		return false
	sfx.play_def(def, at, str(choice[3]), 1.0, kind)
	return true


static var _defs := {}  # "prefix|volume" -> SoundDef (kept, so a variation isn't repeated at once)


## A prototype sound's variations at its volume; null when the install has none of its files.
static func _def(prefix: String, volume: float) -> SoundBank.SoundDef:
	var k := "%s|%.3f" % [prefix, volume]
	if _defs.has(k):
		return _defs[k]
	var files := SoundBank.variants(prefix)
	if files.is_empty():
		return null
	var def := SoundBank.SoundDef.new()
	def.files = files
	for f in files:
		def.min_volumes.append(volume)
		def.max_volumes.append(volume)
	def.key = files[0]
	# Factorio's aggregation for these (the ghosts' own: {max_count = 3, remove = true}), so a brush of tile
	# ghosts or a planner's many removals start three at once, not a hundred.
	def.max_count = 3
	def.remove = true
	_defs[k] = def
	return def
