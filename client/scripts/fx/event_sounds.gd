extends Node
## Everything the world does that Factorio gives a sound and that isn't a machine working, a gun, a
## step or the interface: gates and roboport doors, chest hatches, inserters swinging, belts, pipes,
## spawners and other things that hum by themselves, robots' chirps and charging, trains over the ties,
## wagon doors, enemies' calls, warcries and deaths, worms, demolishers, fires on the ground, mech
## armour's flight, and water, lava and plants round the listener.
##
## The sounds are the prototypes' own, listed by the bridge's data stage (`steps`, step_sounds.gd):
## nothing here names a file. fx.gd owns this node, calls scan() with its loops every SCAN_INTERVAL and
## the rest as things happen; what the drawing code sees first (anim.gd, collectors.gd, movers.gd,
## vehicle_anim.gd, creatures.gd) it says through sound_notes.gd. An older bridge's list has none of these
## and `--event-sounds=off` ignores them: then everything here is silent and fx.gd plays as before.

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const StepSounds := preload("res://scripts/fx/step_sounds.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Anim := preload("res://scripts/world/anim.gd")
const SoundNotes := preload("res://scripts/fx/sound_notes.gd")
const WagonDoors := preload("res://scripts/world/wagon_doors.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const RecordScan := preload("res://scripts/world/record_scan.gd")

const HEARING := 40.0  # tiles, fx.gd's: a sound carries its reach times this
const PER_PROTOTYPE := 4  # playing at once of a prototype that gives no max_sounds_per_prototype (sfx.gd's)
## A working sound shared by every one of the prototype near (WorkingSound.persistent): one voice, at the nearest.
const SHARED := {"transport-belt": true, "underground-belt": true, "linked-belt": true, "pipe": true,
	"pipe-to-ground": true, "infinity-pipe": true}
const PIPES := {"pipe": true, "pipe-to-ground": true, "infinity-pipe": true}
const PIPE_VOLUME := 0.5  # a pipe's activity_to_volume_modifiers minimum: how fast it flows isn't known here
## Not hummed from the index: what works by swinging (inserter()) or only as lightning strikes.
const NOT_LOOPED := {"inserter": true, "lightning-attractor": true}
const CELL := 4.0  # tiles: one belt or pipe of a prototype is kept for each square this big
const INDEX_A_FRAME := 80  # entities looked at a frame while a chunk's list is made
const STILL_MSEC := 500  # the game hasn't moved on for this long (paused, a long save), as speaker_sounds.gd's
const SHARED_REACH := 14.0  # tiles round the listener the nearest belt or pipe is looked for in
const ROBOT_REACH := 20.0
const MAX_FIRES := 6
const ROAR_CHANCE := 2778  # a tick, in millionths: SegmentedUnitPrototype.roar_probability's default
const AMBIENT_REACH := 10.0  # tiles: the widest radius the prototypes give
const TANK_HOLD := 2500  # msec a tank is heard after its level last moved: the bridge sends levels once a second
const SEEN := 2000  # msec: a door or worm not looked at for longer is met anew, as it is
const SETTLE := 2.0  # seconds after a world, a list or a jump in which fires met are taken as burning already
const JUMP := 12.0  # tiles in a scan
const WORM_READY := 1.0  # anim.gd's worm: 0 folded, 1 raised, over 1 attacking

enum { NONE, HUM, NEAREST, AROUND, TURNS }

var fx: Node  # fx.gd: world, movers, avatar, sfx, steps, weapons
var silent := false  # hears nothing (fx.gd's picture without sound; set before it enters the tree, then by set_silent)
var model: Object = null  # ui_model.gd: trains, demolishers
var fluids: Object = null  # fluids_power.gd: what pipes and tanks hold, what has no power

var _serial := -1  # the sound list the caches below were made with
var _loops := {}  # proto id -> SoundBank.Loop, or null
var _kinds := {}  # proto id -> NONE, HUM, NEAREST, AROUND or TURNS
var _index := {}  # chunk -> {"at": chunk, "hum": {proto id: [[key, position]]}, "near": {proto id: {cell: [position, unit]}}, "around": {proto id: positions}, "turns": [...]}
var _todo := {}  # chunks to list (again)
var _making: Array = []  # the chunk being listed: [chunk, its entities that sound, how far, the list so far]
var listed := 0  # records looked at while listing chunks (tests)
var _ids := PackedInt32Array()  # the prototypes that sound at all (_kind_of)
var _ids_key := []  # the prototypes and sound list _ids is from
var _wired: Object = null
var _busy := {}  # proto id -> msecs its playing one-shots end at
var _swinging := {}  # unit -> [rec, msec its next swing sounds]
var _mending := {}  # robot unit -> [proto id, msec its next repair sound starts]
var _gates := {}  # unit -> its state at the last word
var _tank_level := {}  # unit -> [amount, how loud, msec it last moved]
var _turned := {}  # turret unit -> yaw at the last scan
var _worms := {}  # unit -> [activity, msec] at the last look
var _drill := {}  # unit -> whether its head was on the move at the last scan
var _open := {}  # what a door was at the last look: key -> [open, msec]
var _open_room := DOORS_KEPT  # _open this big: what nobody looked at lately is dropped
const DOORS_KEPT := 256
var _rode := {}  # rolling stock unit -> tiles since its last tie
var _doors := {}  # wagon unit -> whether its doors stood open at the last scan (a train's id changes as it is coupled)
var _codes := {}  # code -> true: what the list has a sound for
var _settling := SETTLE
var _stood := Vector2.INF  # where the listener was at the last scan
var _was_flying := false
var _was_landing := false
var _ambient_due := 1.0
var _tick := -1  # the game's last tick heard, and when
var _tick_msec := 0


func _enter_tree() -> void:
	set_silent(silent)


func set_silent(on: bool) -> void:
	silent = on
	process_mode = Node.PROCESS_MODE_DISABLED if on else Node.PROCESS_MODE_INHERIT
	if not on:
		SoundNotes.sink = self
	elif SoundNotes.sink == self:
		SoundNotes.sink = null


func _exit_tree() -> void:
	if SoundNotes.sink == self:
		SoundNotes.sink = null


func reset() -> void:
	for d: Dictionary in [_loops, _kinds, _index, _todo, _busy, _swinging, _mending, _gates, _tank_level, _turned, _worms, _open, _rode, _doors, _drill]:
		d.clear()
	_making = []
	_serial = -1
	_settling = SETTLE
	_stood = Vector2.INF
	_was_flying = false
	_was_landing = false


## What was seen last of doors, gates, tanks, turrets and trains is no longer so, all at once (the menu backdrop's loop
## starts over): each is met anew as it is, with no sound for the change. What hums or swings goes on.
func start_over() -> void:
	for d: Dictionary in [_gates, _tank_level, _turned, _worms, _open, _rode, _doors, _drill, _mending]:
		d.clear()
	_settling = SETTLE


# --- What others say ------------------------------------------------------------------------------

func play_unit(unit: int, code: String, at: Vector3, bus := "Environment") -> void:
	var rec = fx.world.entities.get(unit) if fx.world != null else null
	if rec != null:
		play(int(rec.proto_id), code, at, bus)


func door(key: Variant, unit: int, open: bool, at: Vector3, opening: String, closing: String) -> void:
	var now := Time.get_ticks_msec()
	var was: Array = _open.get(key, [open, now])
	_open[key] = [open, now]
	if bool(was[0]) != open and now - int(was[1]) < SEEN:
		play_unit(unit, opening if open else closing, at)


## A door not looked at for SEEN is as one never seen (door()), so it is dropped: walking past a base's chests and
## roboports would else keep every one of them for as long as one plays.
func _forget_doors(now: int) -> void:
	if _open.size() <= _open_room:
		return
	for key: Variant in _open.keys():
		if now - int(_open[key][1]) >= SEEN:
			_open.erase(key)
	_open_room = maxi(DOORS_KEPT, _open.size() * 2)


func plays(code: String) -> bool:
	if not StepSounds.events_on or StepSounds.use_table:
		return false
	_check_list()
	return _codes.has(code)


## Plays an event's sound; false when it has none (or nothing can hear it).
func play(proto: int, code: String, at: Vector3, bus := "Environment", scale := 1.0) -> bool:
	var def: SoundBank.SoundDef = fx.steps.event(proto, code)
	if def == null:
		return false
	if _near(at, def.reach):
		fx.sfx.play_def(def, at, bus, scale, "event/" + StepSounds.name_of(def))
	return true


func _near(at: Vector3, reach: float) -> bool:
	return at.distance_to(fx.sfx.listener_position()) <= HEARING * maxf(reach, 0.1) + 2.0


## `esnd`: something the game alone sees happen (a tower planting, a demolisher hurt). One that names its sound (`s`:
## a crash, by what was hit) plays that, `v` percent loud.
func handle(msg: Dictionary) -> void:
	var code := str(msg.get("c", ""))
	var at := Vector3(int(msg.get("x", 0)) / 256.0, 0.5, int(msg.get("y", 0)) / 256.0)
	if not msg.has("s"):
		play(int(msg.get("p", 0)), code, at, "Enemies" if code == "hr" else "Environment")
	elif StepSounds.events_on:
		var def: SoundBank.SoundDef = fx.steps.sound(int(msg["s"]))
		if def != null and _near(at, def.reach):
			fx.sfx.play_def(def, at, "Environment", int(msg.get("v", 100)) / 100.0, "event/" + StepSounds.name_of(def))


## Whether a `ui_sfx` name of the bridge's plays: those said for what the game tells its player follow --event-sounds.
static func allows(name: String) -> bool:
	return StepSounds.events_on or not (name.begins_with("console_") or name == "achievement_unlocked"
		or name == "alert_expansion_base_built")


## Whether one more of `proto`'s sounds may start, `most` at once; it is counted for `seconds`.
func _room(proto: int, most: int, seconds: float) -> bool:
	var now := Time.get_ticks_msec()
	var ends: Array = _busy.get(proto, [])
	ends = ends.filter(func(t: int) -> bool: return t > now)
	var ok := ends.size() < maxi(most, 1)
	if ok:
		ends.append(now + int(seconds * 1000.0))
	_busy[proto] = ends
	return ok


static func _seconds(def: SoundBank.SoundDef) -> float:
	var s := SoundBank.stream_soon(def.files[0])
	return s.get_length() if s != null else 1.0


## A machine's working sound from the list, for what the install's text doesn't give (sound_bank.gd
## reads no sound that code builds): a Loop, or null.
func loop_of(proto: int) -> SoundBank.Loop:
	_check_list()
	if _loops.has(proto):
		return _loops[proto]
	var loop: SoundBank.Loop = null
	var def: SoundBank.SoundDef = fx.steps.event(proto, "ws")
	if def != null and fx.steps.event_number(proto, "wp", 0) == 0:
		loop = SoundBank.Loop.new()
		loop.sound = def
		loop.idle = fx.steps.event(proto, "wi")
		loop.activate = fx.steps.event(proto, "wa")
		loop.deactivate = fx.steps.event(proto, "wd")
		loop.max_per_prototype = fx.steps.event_number(proto, "wm", 0)
	_loops[proto] = loop
	return loop


func _check_list() -> void:
	if _serial == fx.steps.serial:
		return
	_serial = fx.steps.serial
	_loops.clear()
	_kinds.clear()
	_codes.clear()
	for proto: int in fx.steps.events:
		_codes.merge(fx.steps.events[proto])
	for c in _index:
		_todo[c] = true


# --- What stands near and hums --------------------------------------------------------------------

func _process(delta: float) -> void:
	if fx == null or fx.world == null or not fx.steps.listed or not StepSounds.events_on:
		return
	_list_some()
	if not _stands_still():  # (a pause: what stands still is not heard over and over)
		_swing()
		if not _mending.is_empty():
			_mend()
	_flight()


## The Esc menu's pause, or no tick from the game for STILL_MSEC. (The menu backdrop has no bridge and never stands.)
func _stands_still() -> bool:
	return MomentHold.on or game_stalled()


## No tick from the game for STILL_MSEC: it stands still (its pause, the Esc menu's, a long save).
func game_stalled() -> bool:
	var bridge := get_node_or_null(^"/root/Bridge")  # (named outright, a compile error in a test run with -s)
	if bridge == null or fx.get("picture_only") == true:
		return false
	var now := Time.get_ticks_msec()
	if int(bridge.get("server_tick")) != _tick:
		_tick = int(bridge.get("server_tick"))
		_tick_msec = now
	return now - _tick_msec >= STILL_MSEC


func _changed(chunk: Vector2i) -> void:
	if _index.has(chunk) or (not _making.is_empty() and _making[0] == chunk):
		_todo[chunk] = true


func _follow() -> void:
	var w: Object = fx.world
	if w == _wired:
		return
	if is_instance_valid(_wired) and _wired.is_connected("entities_changed", _changed):
		_wired.disconnect("entities_changed", _changed)
	_wired = w
	_index.clear()
	if w != null and w.has_signal("entities_changed"):
		w.connect("entities_changed", _changed)


## Lists the next few entities of a chunk somebody asked for.
func _list_some() -> void:
	if _making.is_empty():
		if _todo.is_empty():
			return
		var c: Vector2i = _todo.keys()[0]
		_todo.erase(c)
		var cv: Variant = fx.world.chunks.get(c)
		if cv == null:
			_index.erase(c)
			return
		_making = [c, _sounding(cv.entities), 0, {"at": c, "hum": {}, "near": {}, "around": {}, "turns": []}]
	var recs: Array = _making[1]
	var end := mini(int(_making[2]) + INDEX_A_FRAME, recs.size())
	for i in range(int(_making[2]), end):
		listed += 1
		_list_one(recs[i], _making[3])
	_making[2] = end
	if end >= recs.size():
		_index[_making[0]] = _making[3]
		_making = []


## The records of `entities` whose prototype sounds at all, found in C++: a chunk's thousands of others (assemblers,
## inserters, poles) are not looked at, INDEX_A_FRAME a frame, only to be passed over.
func _sounding(entities: Dictionary) -> Array:
	var protos: Variant = fx.world.protos
	if not protos is ProtoDB or not RecordScan.can_of():
		return entities.values()
	var key := [protos.get_instance_id(), protos.version, _serial]
	if key != _ids_key:
		_ids_key = key
		_ids.clear()
		for id: int in protos.entities:
			if _kind_of(id) != NONE:
				_ids.append(id)
	return RecordScan.of(entities, _ids) if not _ids.is_empty() else []


func _list_one(rec, into: Dictionary) -> void:
	var proto := int(rec.proto_id)
	var kind := _kind_of(proto)
	if kind == NONE or (rec.extra is Dictionary and rec.extra.has("gh")):
		return
	match kind:
		HUM:
			_into(into["hum"], proto).append([rec.key, rec.pos])
		TURNS:
			into["turns"].append([int(rec.unit), proto, rec.pos])
		NEAREST:
			var cells: Dictionary = into["near"].get(proto, {})
			into["near"][proto] = cells
			var cell := Vector2i(floori(rec.pos.x / CELL), floori(rec.pos.y / CELL))
			if not cells.has(cell):
				cells[cell] = [rec.pos, int(rec.unit)]
		AROUND:
			_into(into["around"], proto).append(rec.pos)


static func _into(lists: Dictionary, proto: int) -> Array:
	if not lists.has(proto):
		lists[proto] = []
	return lists[proto]


## How far the nearest point of a listed chunk is from `focus`, in tiles.
static func _away(list: Dictionary, focus: Vector2) -> float:
	var corner := Vector2(list["at"] as Vector2i) * 32.0
	return focus.distance_to(focus.clamp(corner, corner + Vector2(32.0, 32.0)))


func _kind_of(proto: int) -> int:
	if _kinds.has(proto):
		return _kinds[proto]
	var kind := NONE
	var p: ProtoDB.EntityProto = fx.world.protos.entity(proto)
	if p != null:
		if fx.steps.around.has(proto):
			kind = AROUND
		elif fx.steps.event_number(proto, "ws", 0) > 0:
			if fx.steps.event_number(proto, "wp", 0) == 0 and not Anim.has_state(p.type) and not NOT_LOOPED.has(p.type):
				kind = NEAREST if SHARED.has(p.type) else HUM
		elif fx.steps.event_number(proto, "rt", 0) > 0:
			kind = TURNS
	_kinds[proto] = kind
	return kind


## Every SCAN_INTERVAL: the loops of what is near `focus`, added to `sources` (sfx.gd set_loops), and what
## happens by chance.
func scan(focus: Vector2, sources: Array, elapsed: float) -> void:
	if not fx.steps.listed or not StepSounds.events_on:
		return
	_check_list()
	_follow()
	_forget_doors(Time.get_ticks_msec())
	_settling = SETTLE if focus.distance_to(_stood) > JUMP else _settling - elapsed
	_stood = focus
	var near: Array = []
	var lo: Vector2i = fx.world.chunk_of(focus - Vector2(HEARING, HEARING))
	var hi: Vector2i = fx.world.chunk_of(focus + Vector2(HEARING, HEARING))
	for cy in range(lo.y, hi.y + 1):
		for cx in range(lo.x, hi.x + 1):
			var c := Vector2i(cx, cy)
			if _index.has(c):
				near.append(_index[c])
			elif fx.world.chunks.has(c):
				_todo[c] = true
	_hum(near, focus, sources)
	_nearest(near, focus, sources)
	_turrets(near, focus, sources)
	_fires(focus, sources)
	_demolishers(focus, sources, elapsed)
	_robots(focus, elapsed)
	_train_doors(focus)
	_drills(sources)
	_ambient_due -= elapsed
	if _ambient_due <= 0.0:
		_ambient(near, focus, 1.0 - _ambient_due)
		_ambient_due = 1.0


static func _source(key: Variant, at: Vector3, def: SoundBank.SoundDef, group: String, most: int, volume := 1.0, doppler := true) -> Dictionary:
	var i := posmod(hash(key), def.files.size())
	return {"key": key, "pos": at, "path": def.files[i], "volume": def.max_volumes[i] * volume, "reach": def.reach,
		"curve": def.attenuation, "group": group, "per_group": most, "fade_in": 0.3, "fade_out": 0.4, "doppler": doppler}


func _hum(near: Array, focus: Vector2, sources: Array) -> void:
	var frozen := _frozen()
	for list: Dictionary in near:
		var away := _away(list, focus)
		for proto: int in list["hum"]:
			var loop := loop_of(proto)
			if loop == null or away > HEARING * loop.sound.reach:
				continue
			var p: ProtoDB.EntityProto = fx.world.protos.entity(proto)
			var reach := pow(HEARING * loop.sound.reach, 2.0)
			var most := loop.max_per_prototype if loop.max_per_prototype > 0 else PER_PROTOTYPE
			var heard: Array = []
			for h: Array in list["hum"][proto]:
				var far := (h[1] as Vector2).distance_squared_to(focus)
				if far <= reach and fx.world.entities.has(h[0]) and not frozen.has(h[0]):
					var volume := _activity(p.type, h[0])
					if volume > 0.0:
						heard.append([far, h[0], h[1], volume])
			if heard.size() > most + 2:  # sfx.gd plays the nearest `most` of the prototype
				heard.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
				heard.resize(most + 2)
			var doppler := SoundBank.uses_doppler(p.name)
			for h: Array in heard:
				sources.append(_source(h[1], Vector3(h[2].x, 1.0, h[2].y), loop.sound, p.name, most, h[3], doppler))


## The frozen units (planet_looks.gd): they make no sound.
func _frozen() -> Dictionary:
	var looks = fx.world.get("looks")
	return looks.frozen if looks != null else {}


## How loud something hums for what it is doing, 0 for not at all: a storage tank while its level moves, a heat
## pipe by its heat, anything electric while it has power.
func _activity(type: String, key: Variant) -> float:
	if fluids == null:
		return 0.0 if type == "storage-tank" or type == "heat-pipe" else 1.0
	match type:
		"storage-tank":
			return _tank(int(key))
		"heat-pipe":
			return clampf((float(fluids.heat.get(key, 0)) - 350.0) / 650.0, 0.0, 1.0)
	return 0.0 if fluids.unpowered.has(key) and int(fluids.unpowered[key]) != 1 else 1.0


## A tank's rush, by how far its level moved between the bridge's last two words on it.
func _tank(unit: int) -> float:
	if not fluids.fluids.has(unit):
		_tank_level.erase(unit)
		return 0.0
	var amount := _held(unit)
	var now := Time.get_ticks_msec()
	if not _tank_level.has(unit):
		_tank_level[unit] = [amount, 0.0, now]
	var t: Array = _tank_level[unit]
	if amount != float(t[0]):
		t[1] = clampf(absf(amount - float(t[0])) / 50.0, 0.2, 1.0)
		t[0] = amount
		t[2] = now
	return float(t[1]) if now - int(t[2]) < TANK_HOLD else 0.0


func _held(unit: int) -> float:
	var amount := 0.0
	for box: Dictionary in fluids.fluids.get(unit, []):
		amount += float(box.get("amount", 0.0))
	return amount


func _nearest(near: Array, focus: Vector2, sources: Array) -> void:
	var best := {}  # proto id -> [distance, position]
	var frozen := _frozen()
	for list: Dictionary in near:
		if _away(list, focus) > SHARED_REACH:
			continue
		var by_proto: Dictionary = list["near"]
		for proto: int in by_proto:
			var wet: bool = PIPES.has(fx.world.protos.entity(proto).type)
			for e: Array in by_proto[proto].values():
				var d := focus.distance_to(e[0])
				if d < SHARED_REACH and d < (float(best[proto][0]) if best.has(proto) else INF) and not frozen.has(e[1]) \
						and (not wet or (fluids != null and _held(e[1]) > 0.0)):
					best[proto] = [d, e[0]]
	for proto: int in best:
		var loop := loop_of(proto)
		if loop == null:
			continue
		var p: ProtoDB.EntityProto = fx.world.protos.entity(proto)
		var at: Vector2 = best[proto][1]
		sources.append(_source("near/%d" % proto, Vector3(at.x, 0.3, at.y), loop.sound, p.name, 1,
			PIPE_VOLUME if PIPES.has(p.type) else 1.0, SoundBank.uses_doppler(p.name)))


## A turret's motor while its head turns.
func _turrets(near: Array, focus: Vector2, sources: Array) -> void:
	var turrets: Object = fx.world.animator.turrets if fx.world.animator != null else null
	if turrets == null or not turrets.has_method("state_of"):
		return
	for list: Dictionary in near:
		for t: Array in list["turns"]:
			var at: Vector2 = t[2]
			var st: Variant = turrets.state_of(t[0]) if at.distance_to(focus) < HEARING else null
			if st == null:
				_turned.erase(t[0])
				continue
			var yaw := float(st.yaw)
			var was := float(_turned.get(t[0], yaw))
			_turned[t[0]] = yaw
			var def: SoundBank.SoundDef = fx.steps.event(t[1], "rt")
			if def != null and absf(wrapf(yaw - was, -0.5, 0.5)) > 0.004:
				sources.append(_source("turn/%d" % t[0], Vector3(at.x, 1.0, at.y), def, "turn/%d" % t[1], PER_PROTOTYPE))


## Fires and clouds on the ground (weapon_fx.gd), the nearest MAX_FIRES.
func _fires(focus: Vector2, sources: Array) -> void:
	var found: Array = []
	var ground: Dictionary = fx.weapons._ground
	for id in ground:
		var g: Object = ground[id]
		var def: SoundBank.SoundDef = fx.steps.named_sound(g.name) if g.gone < 0.0 else null
		if def != null:
			var d := focus.distance_to(Vector2(g.pos.x, g.pos.z))
			if d < HEARING * def.reach:
				found.append([d, "fire/%d" % id, g.pos, def, g.name])
	found.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	for f: Array in found.slice(0, MAX_FIRES):
		sources.append(_source(f[1], f[2], f[3], f[4], MAX_FIRES))


## A fire or cloud just started: its activate sound. Those met on arriving somewhere were burning already.
func ground_started(proto_name: String, at: Vector3) -> void:
	if _settling > 0.0:
		return
	var def: SoundBank.SoundDef = fx.steps.named_sound(proto_name, true)
	if def != null:
		fx.sfx.play_def(def, at, "Weapons")


# --- Machines' accents -----------------------------------------------------------------------------

## The bridge's accents: each animation runs at its own rate from when the machine was first heard working, and an
## accent plays as its frame passes, for the ways it faces that have it.
func accents(a: Array, delta: float) -> void:
	var before := float(a[2])
	a[2] = before + delta
	for anim: Array in a[0]:
		var frames := float(anim[0])
		var from := before * float(anim[1])
		var to := float(a[2]) * float(anim[1])
		for i in range(2, anim.size()):
			var accent: Array = anim[i]
			var f := fmod(float(accent[0]), frames)
			var passed := floori((to - f) / frames) > floori((from - f) / frames)
			if passed and (int(accent[2]) == 0 or int(accent[2]) & int(a[4]) != 0):
				var d: Variant = fx.steps.sound(int(accent[1]))
				if d is SoundBank.SoundDef:
					fx.sfx.play_def(d, a[1], "Environment")


## Big mining drills heard working: their drilling while the head is down, and its way to the next place. They go by
## the same clock as their accents.
func _drills(sources: Array) -> void:
	for unit in _drill.keys():
		if not fx._accents.has(unit):
			_drill.erase(unit)
	for unit in fx._accents:
		var a: Array = fx._accents[unit]
		var rec = fx.world.entities.get(unit)
		var whole: int = fx.steps.event_number(int(rec.proto_id), "dl", 0) if rec != null and a[0] is Array else 0
		if whole <= 0:
			continue
		var proto := int(rec.proto_id)
		var t := fmod(float(a[2]) * 60.0, whole)
		var moving: bool = t >= fx.steps.event_number(proto, "dw", 0)
		if bool(_drill.get(unit, false)) and not moving:
			play(proto, "dn", a[1])
		_drill[unit] = moving
		var code := "dm" if moving else "dr"
		var def: SoundBank.SoundDef = fx.steps.event(proto, code)
		if def != null and (moving or (t >= fx.steps.event_number(proto, "da", 0) and t <= fx.steps.event_number(proto, "db", 0))):
			sources.append(_source("%s/%s" % [code, unit], a[1], def, "drill/" + code, 2))


# --- Inserters ------------------------------------------------------------------------------------

## An inserter's hand set off: its swing sounds now, and again for as long as it keeps going.
func start_swing(rec) -> void:
	if not fx.steps.listed or _swinging.has(rec.unit):
		return
	var def: SoundBank.SoundDef = fx.steps.event(int(rec.proto_id), "ws")
	var at := Vector3(rec.pos.x, 0.8, rec.pos.y)
	if def == null or not _near(at, def.reach):
		return
	var length := _seconds(def)
	if not _room(int(rec.proto_id), fx.steps.event_number(int(rec.proto_id), "wm", PER_PROTOTYPE), length):
		return
	_swinging[rec.unit] = [rec, Time.get_ticks_msec() + int(length * 1000.0)]
	fx.sfx.play_def(def, at, "Environment")


func _swing() -> void:
	if _swinging.is_empty():
		return
	var now := Time.get_ticks_msec()
	var arms: Dictionary = fx.world.animator.arm_working
	for unit in _swinging.keys():
		var s: Array = _swinging[unit]
		if now < int(s[1]):
			continue
		_swinging.erase(unit)
		if arms.has(unit) and fx.world.entities.get(unit) == s[0]:
			start_swing(s[0])


# --- Gates and worms ------------------------------------------------------------------------------

## The bridge's word on a machine's state changed (anim.gd state_changed): a gate starts to open or close.
func state_changed(rec, state: int) -> void:
	if fx.steps.event_number(int(rec.proto_id), "op", 0) == 0:
		return
	var was := int(_gates.get(rec.unit, -1))
	_gates[rec.unit] = state
	if was < 0 or was == state:
		return
	var at := Vector3(rec.pos.x, 0.5, rec.pos.y)
	if state == Anim.GATE_OPENING:
		play(int(rec.proto_id), "op", at)
	elif state == Anim.GATE_CLOSING:
		play(int(rec.proto_id), "cl", at)


## A worm's pose this frame (anim.gd): it comes up, breathes once it is up, roars as it attacks and folds away.
func worm(unit: int, activity: float, at: Vector3) -> void:
	var now := Time.get_ticks_msec()
	var seen: Array = _worms.get(unit, [activity, now])
	var was := float(seen[0])
	_worms[unit] = [activity, now]
	if was == activity or now - int(seen[1]) > SEEN:
		return
	if was <= 0.0 and activity > 0.0:
		play_unit(unit, "pr", at, "Enemies")
	elif was < WORM_READY and activity >= WORM_READY:
		var rec = fx.world.entities.get(unit)
		var other: bool = rec != null and randf() * 1000.0 < fx.steps.event_number(int(rec.proto_id), "pw", 0)
		play_unit(unit, "pv" if other else "pd", at, "Enemies")
	elif was <= WORM_READY and activity > WORM_READY:
		play_unit(unit, "at", at, "Enemies")
	elif was >= WORM_READY and activity < WORM_READY:
		play_unit(unit, "fo", at, "Enemies")


# --- Robots, enemies ------------------------------------------------------------------------------

## Robots near chirp now and then: each has its working sound's chance to start one every tick.
func _robots(focus: Vector2, elapsed: float) -> void:
	if fx.movers == null or not fx.movers.has_method("robot_sample"):
		return
	var from := Vector3(focus.x, 0.0, focus.y)
	var sample: Array = fx.movers.robot_sample(from, ROBOT_REACH)
	if int(sample[0]) <= 0:
		return
	var proto := int(sample[2])
	var chance: float = int(sample[0]) * fx.steps.event_number(proto, "wp", 0) / 1000000.0 * elapsed * 60.0
	var def: SoundBank.SoundDef = fx.steps.event(proto, "ws")
	if def != null and randf() < chance and _room(proto, fx.steps.event_number(proto, "wm", PER_PROTOTYPE), _seconds(def)):
		play(proto, "ws", sample[1])


## A construction robot mends something: its sound now, and again as long as it goes on.
func mending(unit: int, proto: int, on: bool) -> void:
	if on:
		_mending[unit] = [proto, 0]
	else:
		_mending.erase(unit)


func _mend() -> void:
	var now := Time.get_ticks_msec()
	for unit in _mending.keys():
		var m: Array = _mending[unit]
		if now < int(m[1]):
			continue
		var at: Variant = fx.movers.position_of(unit) if fx.movers != null else null
		var def: SoundBank.SoundDef = fx.steps.event(m[0], "rp")
		if not at is Vector3 or def == null:
			_mending.erase(unit)
			continue
		m[1] = now + int(_seconds(def) * 1000.0)
		play(m[0], "rp", at)


## Enemies near call, each by its own chance: `near` is [[proto name, position, proto id], ...]. False when the
## bridge's list doesn't say (fx.gd's own chatter then).
func chatter(near: Array, elapsed: float) -> bool:
	if not plays("wp"):
		return false
	for e: Array in near:
		var proto := int(e[2])
		var chance: int = fx.steps.event_number(proto, "wp", 0)
		if chance <= 0 or randf() >= chance / 1000000.0 * elapsed * 60.0:
			continue
		var def: SoundBank.SoundDef = fx.steps.event(proto, "ws")
		if def != null and _room(proto, fx.steps.event_number(proto, "wm", PER_PROTOTYPE), _seconds(def)):
			var at: Vector2 = e[1]
			play(proto, "ws", Vector3(at.x, 0.5, at.y), "Enemies")
	return true


## Something died: its dying sound and its remains' splash. False when the list has no dying sound for it.
func died(proto: ProtoDB.EntityProto, at: Vector3, enemy: bool) -> bool:
	var bus := "Enemies" if enemy else "Explosions"
	play(proto.id, "dx", at, bus)
	return play(proto.id, "dy", at, bus)


## Demolishers near: the head's and the nearest part's grinding, and a roar now and then (roar_probability).
func _demolishers(focus: Vector2, sources: Array, elapsed: float) -> void:
	if model == null:
		return
	for unit in model.demolishers:
		var d: Dictionary = model.demolishers[unit]
		var parts: Array = d.get("segments", [])
		var best := INF
		var nearest: Dictionary = {}
		for i in parts.size():
			var part: Dictionary = parts[i]
			var dist := focus.distance_to(part["position"])
			if i > 0 and dist < best:
				best = dist
				nearest = part
		if parts.is_empty():
			continue
		var head: Vector2 = parts[0]["position"]
		var at := Vector3(head.x, 1.0, head.y)
		var def: SoundBank.SoundDef = fx.steps.event(int(d["proto"]), "ws")
		if def != null and head.distance_to(focus) < HEARING * 2.0:
			sources.append(_source("demolisher/%d" % unit, at, def, "demolisher", 2))
			if randf() < fx.steps.event_number(int(d["proto"]), "rx", ROAR_CHANCE) / 1000000.0 * elapsed * 60.0:
				play(int(d["proto"]), "ro", at, "Enemies")
		if not nearest.is_empty() and best < HEARING:
			var body: SoundBank.SoundDef = fx.steps.event(int(nearest["proto"]), "ws")
			if body != null:
				var p: Vector2 = nearest["position"]
				sources.append(_source("demolisher-body/%d" % unit, Vector3(p.x, 1.0, p.y), body, "demolisher-body", 2))


## A mover by its unit number: a foot down (vehicle_anim.gd), an enemy setting out to attack (creatures.gd).
func play_mover(unit: int, code: String, at: Vector3, bus := "Environment") -> void:
	var t: Variant = fx._tracked.get(unit)
	if t != null:
		play(int(t.proto_id), code, at, bus)


# --- Vehicles and trains --------------------------------------------------------------------------

## A vehicle near, every scan: the ground under a car's wheels, a train's ties and elevated rails, a
## spidertron's hum while it walks or is ridden.
func vehicle(unit: int, proto: ProtoDB.EntityProto, at: Vector3, speed: float, own: bool, elapsed: float, sources: Array) -> void:
	if not fx.steps.listed:
		return
	match proto.type:
		"car":
			var tile: int = fx.world.tile_at(floori(at.x), floori(at.z))
			var ground: SoundBank.SoundDef = fx.steps.tile_sound(tile) if speed > 0.4 else null
			if ground != null:
				var s := _source("ground/%d" % unit, at, ground, "ground", PER_PROTOTYPE, clampf(speed / 12.0, 0.2, 1.0))
				s["own"] = own
				sources.append(s)
		"spider-vehicle":
			var hum: SoundBank.SoundDef = fx.steps.event(proto.id, "ws") if own or speed > 0.25 else null
			if hum != null:
				var s := _source("spider/%d" % unit, at, hum, proto.name, PER_PROTOTYPE)
				s["own"] = own
				sources.append(s)
		"locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon", "infinity-cargo-wagon":
			var drawn: Variant = fx.movers.position_of(unit) if speed > 0.4 and fx.movers != null else null
			var raised: bool = drawn is Vector3 and (drawn as Vector3).y > 1.0
			var gap: float = fx.steps.event_number(proto.id, "td", 0) / 10.0
			if gap > 0.0 and speed > maxf(fx.steps.event_number(proto.id, "ts", 0) * 0.06, 1.0):
				_rode[unit] = float(_rode.get(unit, 0.0)) + speed * elapsed
				if float(_rode[unit]) >= gap:
					_rode[unit] = fmod(float(_rode[unit]), gap)
					if not raised or not play(proto.id, "te", at):
						play(proto.id, "ti", at)
			var high: SoundBank.SoundDef = fx.steps.event(proto.id, "el") if raised else null
			if high != null:
				sources.append(_source("elevated/%d" % unit, at, high, "elevated", 2, clampf(speed / 12.0, 0.2, 1.0)))


## Wagons' doors, with the parts movers.gd moves (wagon_doors.gd: when).
func _train_doors(focus: Vector2) -> void:
	if model == null or fx.movers == null:
		return
	var before := _doors
	_doors = {}
	for id in model.trains:
		var train: Dictionary = model.trains[id]
		var waits := WagonDoors.stands_open(str(train.get("state", "")))
		for unit in train.get("carriages", []):
			var was: Variant = before.get(int(unit))
			_doors[int(unit)] = waits
			if was == null or bool(was) == waits:
				continue
			var t: Variant = fx.movers.position_of(int(unit))
			var proto: int = fx.movers.proto_of(int(unit))
			if t is Vector3 and Vector2(t.x, t.z).distance_to(focus) < HEARING and fx.steps.event_number(proto, "do", 0) > 0:
				play(proto, "do" if waits else "dc", t)
				var stop := "ds" if waits else "dt"
				get_tree().create_timer(1.0, true, false, true).timeout.connect(func() -> void: play(proto, stop, t))


# --- The character --------------------------------------------------------------------------------

func _armour() -> int:
	return int(fx.world.protos.item_ids.get(fx.avatar.armor, 0)) if fx.avatar != null else 0


## A footfall in armour with sounds of its own (mech armour's plates and joints), on top of the ground's.
func armour_step(at: Vector3) -> void:
	var item := _armour()
	for which in 2:
		var def: SoundBank.SoundDef = fx.steps.armor_sound(item, which) if item > 0 else null
		if def != null:
			fx.sfx.play_def(def, at, "Walking", 1.0, "step/" + StepSounds.name_of(def), true)


## Mech armour takes off, flies, comes down and lands on what is under it.
func _flight() -> void:
	var a: Node = fx.avatar
	if a == null:
		return
	var flying: bool = a.flying and a.vehicle == 0
	var landing: bool = flying and a._fly_down
	if flying == _was_flying and landing == _was_landing:
		return
	var def: SoundBank.SoundDef = null
	if flying and not _was_flying:
		def = fx.steps.flight_sound(_armour(), 0)
	elif landing and not _was_landing:
		def = fx.steps.flight_sound(_armour(), 2)
	elif not flying and _was_flying and a.vehicle == 0:
		var at: Vector2 = a.ground_position()
		def = fx.steps.tile_sound(fx.world.tile_at(floori(at.x), floori(at.y)), true)
	_was_flying = flying
	_was_landing = landing
	if def != null:
		fx.sfx.play_def(def, a.position, "Walking", 1.0, "", true)


## Its thrusters while it flies, for fx.gd's loops.
func flight_source(sources: Array) -> void:
	var def: SoundBank.SoundDef = fx.steps.flight_sound(_armour(), 1) if _was_flying else null
	if def != null:
		var s := _source("flight", fx.avatar.position, def, "flight", 1)
		s["own"] = true
		sources.append(s)


# --- Water, lava, trees and plants ----------------------------------------------------------------

## Once a second: how much of each thing with an ambient sound is within its radius, and by that how many of its
## sounds go on, each followed by a pause (WorldAmbientSoundDefinition).
func _ambient(near: Array, focus: Vector2, elapsed: float) -> void:
	var heard := {}  # sound -> [its record, how many, one of their positions]
	if not fx.steps.tile_around.is_empty() and not fx.weapons.in_space:
		for dy in range(-10, 11, 2):
			for dx in range(-10, 11, 2):
				var p := focus + Vector2(dx, dy)
				var recs: Variant = fx.steps.tile_around.get(fx.world.tile_at(floori(p.x), floori(p.y)))
				if recs != null:
					_count(heard, recs, p, focus, 4)
	for list: Dictionary in near:
		if _away(list, focus) > AMBIENT_REACH:
			continue
		for proto: int in list["around"]:
			for p: Vector2 in list["around"][proto]:
				if absf(p.x - focus.x) <= AMBIENT_REACH and absf(p.y - focus.y) <= AMBIENT_REACH:
					_count(heard, fx.steps.around[proto], p, focus, 1)
	for i: int in heard:
		var rec: Array = heard[i][0]
		var many := int(heard[i][1])
		var def: SoundBank.SoundDef = fx.steps.ambient_sound(i) if many >= int(rec[2]) else null
		if def == null:
			continue
		var gain: float = fx.sfx.ambience._darkness_gain(float(rec[6])) if float(rec[6]) != 0.0 else 1.0
		var voices := maxf(mini(many, int(rec[3])) * float(rec[4]), 1.0)
		if gain > 0.0 and randf() < voices * elapsed / maxf(float(rec[5]) + _seconds(def), 0.5):
			var at: Vector2 = heard[i][2]
			fx.sfx.play_def(def, Vector3(at.x, 0.5, at.y), "Wind", gain)


static func _count(heard: Dictionary, recs: Array, p: Vector2, focus: Vector2, many: int) -> void:
	var d := p.distance_to(focus)
	for rec: Array in recs:
		if d > float(rec[1]):
			continue
		var h: Array = heard.get(rec[0], [rec, 0, p])
		h[1] = int(h[1]) + many
		if randi() % int(h[1]) < many:
			h[2] = p
		heard[rec[0]] = h
