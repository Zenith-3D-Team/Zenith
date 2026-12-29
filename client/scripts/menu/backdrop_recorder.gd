extends Node
## The main menu's backdrop taken from the game being played (the Esc menu's "Use this view as the
## menu backdrop"): the square of chunks round the camera's spot and a few seconds of what moves
## there, recorded as the bridge sends them, in the same form as res://data/menu_world.json, so
## menu_background.gd draws it with the same loop. Each recording is one file (`path`, which the front
## end sets: a new one in user://backdrops/ each time, backdrop_list.gd); the camera's view and the
## name it is listed by go in the file with it. Nothing leaves the PC: it is the player's own world on
## their own disk.
##
## The bridge sends the prototypes once, at the handshake, so copies of those messages are kept as
## they arrive (cleared at each new handshake). record() then asks for every subscribed chunk again
## (`resync` `full: 0`, which also starts the belts' and movers' state over, so the belt lanes come
## whole) and keeps the square's chunks, entities and tiles and LIVE_SECONDS of the live updates.
##
## The lanes come one by one, on a busy square over about six seconds. With the belt engine running (`belts`) the
## seconds start when the bridge has told the whole square: until then (the lead) the updates are only noted, and what
## stands at that moment, every lane's items on one tick, goes into the file first (backdrop_start.gd). Without it (the
## old engine, --belt-engine=v1) they start with the first chunk, each lane as it was when it was told.
##
## The live updates come for every subscribed chunk (21 x 21 of them): each is cut to the square as
## it arrives (cut_live: movers, hands and ground items by position, states by their entity's chunk,
## belt lanes by where their belt lies, a lane leading out of the square marked so as the bridge marks
## its own edge; worker robots by their leg, hands' records by their inserter, drills' schedules by their
## lane). The bridge's square goes on past ours, so it sends nothing more of a lane cut at our edge once it
## has read it: those lanes are asked for again (`bre`) as it records, and their fronts' runs worked out from
## the reads go into the file as `ef` (edge_flow()), so the menu's belts run out of the square, or stand at
## its edge, as they did in the game. The robots there at the start go in as one `rb` with `snap`.
##
## The rest of the picture (shots, explosions, turrets, a platform's flight and so on; backdrop_picture.gd) is kept with
## the seconds, and what of it stood before them is put at their start. What is built, changed or lost meanwhile too.
##
## The version stays 1: a client before `rb`, `hsw`, `ie`, `ef` and the picture's were kept takes the file and passes over
## them (but `add`, `upd` and `del`, which its world takes all at once, as it does `st`).
##
## The file is made and written on a worker thread (WorkerThreadPool): the JSON of a
## busy square took over a second on the main thread; `done` or `failed` comes from advance() once
## the write is over. Over MAX_BYTES the square is kept to 3 x 3 chunks, and over that still, to a
## still picture without the live updates.

signal done(path: String)
signal failed(reason: String)
signal progress(fraction: float)

const Workers := preload("res://scripts/world/workers.gd")
const RealTime := preload("res://scripts/util/real_time.gd")
const WireDecode := preload("res://scripts/net/wire_decode.gd")
const Wire := preload("res://scripts/util/wire.gd")
const BackdropStart := preload("res://scripts/menu/backdrop_start.gd")
const BackdropPicture := preload("res://scripts/menu/backdrop_picture.gd")
const BackdropPrivate := preload("res://scripts/menu/backdrop_private.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const PATH := "user://menu-backdrop.json.gz"
const VERSION := 1
const PROTO_KINDS := ["protos", "tprotos", "iprotos", "fprotos", "eprops", "dprotos", "iuse", "steps", "smk"]
const LIVE := ["mv", "bs", "ih", "gi", "rb", "hsw", "ef", "ie"]
const LIVE_SECONDS := 8.0
const TIMEOUT := 30.0
## The bridge ignores a `resync full 0` within 2 s of the last one: with no chunk of the square this
## long after record()'s resync, it is sent once more (the cooldown is over by then).
const RETRY_AFTER := 2.5
## The lead goes on this long after the bridge has told the whole square (its last lanes are put right meanwhile), then
## at most ENGINE_WAIT more for a moment the belt engine's worker is free; at LEAD_MAX it ends with the lanes told by then.
const SETTLE := 1.0
const ENGINE_WAIT := 2.0
const LEAD_MAX := 15.0
## The bridge tells turrets and collectors all of them every two seconds: the lead lasts at least one such round.
const ROUND := 2.2
## The menu world's square: 5 x 5 chunks (menu_background.gd's view_radius).
const RADIUS := 2
## What flies past a space platform is kept this many chunks past the square: nothing ends there, so it would be seen
## to come and go in the middle of the sky.
const SPACE_REACH := 2
## A busier square than this (raw JSON) is kept to 3 x 3 chunks.
const MAX_BYTES := 8 * 1024 * 1024
## A `bs`'s lists of a lane read by its key (first in the record): how many numbers a record.
const WIDTHS := {"dl": 1, "pc": 5, "pu": 3, "ew": 4, "sh": 2, "pf": 5, "gh": 8}
## A `bs`'s lists about whole lane groups, which go on past the square: left out (asked for by switches off by default).
const GROUP_LISTS := ["lg", "gs", "gr"]
## Ticks between two asks for the lanes at the square's edge, and how many at once (the rest in turn; the bridge
## reads 192 asked lanes an update).
const EDGE_EVERY := 12
const EDGE_ASK := 96
## A run of an edge lane's front longer than this is told in pieces, so a client that hears a lane late catches on.
const EDGE_RUN := 48
## The bridge finds the robots again over the first moments after the resync: those heard in this many seconds
## were there at the start.
const ROBOTS_FOUND := 0.5

## Where the snapshot goes (the front end sets it for each recording; the tests use their own).
var path := PATH
## main.gd's world: a chunk the bridge answers with `same` (the client's copy still holds) is taken
## from its kept messages. Untyped; null in the tests.
var world = null
## More of `info`, asked for when the seconds start (front_end.gd sets it): what moves on by itself in the game. Returns a Dictionary.
var standing := Callable()
## main.gd's belt layer (belt_items.gd), whose engine has the belts on one tick; null: no lead. Untyped as `world`.
var belts = null

var _protos: Array = []
var _si := 0  # the surface looked at, as `welcome` and `surface` say it
var _smoke_at := -1  # where among _protos the one `smk` of loads and wind is
var _recording := false
var _elapsed := 0.0
## _elapsed when the first chunk of the square came after the resync, and at the recording's 0: the same without a lead.
var _heard := -1.0
var _started := -1.0
## The lead's notes (null: none), and _elapsed when the bridge had told every belt lane of the square (-1: not yet).
var _start: BackdropStart = null
var _told := -1.0
var _center := Vector2.ZERO
var _info := {}
## [chunk Vector2i or null, message with dt], in order.
var _kept: Array = []
## Chunk -> [ents parts expected, ents parts got] (-1 expected: not sent yet).
var _parts := {}
var _puppet := 0
## record()'s resync was sent again (once only).
var _retried := false
## Time.get_ticks_msec() at record(): the timeout holds by the wall clock too, whatever the frames' deltas.
var _started_ms := 0
## Lane key -> [the chunk its belt is in, the chunk past its exit end, the chunk before its entry end, its next],
## from every `lm` heard.
var _lanes := {}
## A schedule's source id -> the lane it puts on (0 not known), from every `ss` heard.
var _sources := {}
## The square's lanes whose items leave it or come into it, and which of them was asked for last, at which tick.
var _edge := {}
var _edge_next := 0
var _edge_asked := -EDGE_EVERY
## Robot unit -> its newest `rb` record, from the resync to the recording's start.
var _robots := {}
var _robot_speed := [60, 1000]  # the last `rb`'s `p` and `sm`
## The picture's notes from before the start (null: not recording), and those from the handshake on.
var _picture: BackdropPicture = null
var _seldom := BackdropPicture.new()
## The movers and robots kept: unit -> true.
var _moving := {}
var _flames := true  # the last `sk` kept named someone (or none was kept yet: the start may have some)
## Entity unit -> its chunk, from the kept `ents`.
var _units := {}
## The write's WorkerThreadPool task (-1: none) and what it hands back (its own Dictionary, every key
## there from the start: the worker only assigns, never inserts; the main thread doesn't touch it meanwhile).
var _task := -1
var _job := {}
## cancel() during the write (main thread only, never in `_job`, which the worker holds): no signal at its end.
var _write_cancelled := false


func _ready() -> void:
	Bridge.welcomed.connect(_on_welcome)
	Bridge.message_received.connect(on_message)


func _on_welcome(msg: Dictionary) -> void:
	_si = int(msg.get("si", 0))
	_protos.clear()
	_smoke_at = -1
	_seldom = BackdropPicture.new()
	if _recording:
		_fail("the game started over while recording")


## Whether a recording runs or its file is being written (the button stays greyed till `done`).
func recording() -> bool:
	return _recording or _task >= 0


func writing() -> bool:
	return _task >= 0


## Starts a recording round `center` (tiles). `camera`: camera_dict(); `info` goes into the file
## as it is ("save", "name", "puppet": the player's own character, left out of the movers; "space" and "platform": on
## that space platform; "spin": how the planets in its sky stand, planet_spin.gd told()).
func record(center: Vector2, camera: Dictionary, info := {}) -> bool:
	if _recording or _task >= 0 or _protos.is_empty():
		return false
	_recording = true
	_elapsed = 0.0
	_heard = -1.0
	_started = -1.0
	_told = -1.0
	_start = BackdropStart.new() if _engine() != null else null
	_retried = false
	_started_ms = Time.get_ticks_msec()
	_center = center
	_info = info.duplicate()
	_info["camera"] = camera
	_puppet = int(info.get("puppet", 0))
	_kept = []
	_lanes = {}
	_units = {}
	_sources = {}
	_edge = {}
	_edge_next = 0
	_edge_asked = -EDGE_EVERY
	_robots = {}
	_moving = {}
	_flames = true
	_picture = BackdropPicture.new()
	_picture.keep_seldom(_seldom)
	_parts.clear()
	var c0 := chunk_of(center)
	for dx in range(-RADIUS, RADIUS + 1):
		for dy in range(-RADIUS, RADIUS + 1):
			_parts[c0 + Vector2i(dx, dy)] = [-1, 0]
	Bridge.send({"t": "resync", "full": 0})
	return true


## (While the file is being written it can't be stopped: it is written, but no signal comes.)
func cancel() -> void:
	_recording = false
	_kept = []
	_start = null
	_picture = null
	if _task >= 0:
		_write_cancelled = true


func _exit_tree() -> void:
	if Bridge.welcomed.is_connected(_on_welcome):
		Bridge.welcomed.disconnect(_on_welcome)
	if Bridge.message_received.is_connected(on_message):
		Bridge.message_received.disconnect(on_message)
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


func _process(delta: float) -> void:
	delta = RealTime.delta(delta)  # (goes on under a paused menu)
	advance(delta)


## The recording's clock (the tests move it on themselves).
func advance(delta: float) -> void:
	if _task >= 0:
		_poll_write()
	if not _recording:
		return
	_elapsed += delta
	if _start != null and _heard >= 0.0 and _started < 0.0 and _lead_over():
		_begin()
		if not _recording:
			return
	var live := (_elapsed - _started) / LIVE_SECONDS if _started >= 0.0 else 0.0
	var before := 0.1
	if _start != null:  # (the lead has the bar's first part)
		before = 0.4 if _started >= 0.0 else 0.1 + 0.3 * clampf((_elapsed - _heard) / LEAD_MAX, 0.0, 1.0) * float(_heard >= 0.0)
	# (Up to 0.99 here: 1.0 is the write's start, from _finish; the progress box greys its Cancel then.)
	progress.emit(clampf(before + (0.99 - before) * minf(live, 1.0), 0.0, 0.99))
	if _heard < 0.0 and not _retried and _elapsed >= RETRY_AFTER:
		_retried = true
		Bridge.send({"t": "resync", "full": 0})
	if _started >= 0.0 and _elapsed - _started >= LIVE_SECONDS and _square_complete():
		_finish()
		return
	# (The lead's time is on top: it ends by itself, and the chunks come meanwhile.)
	var limit := TIMEOUT
	if _start != null and _heard >= 0.0:
		limit += (_started if _started >= 0.0 else _elapsed) - _heard
	if _elapsed >= limit or Time.get_ticks_msec() - _started_ms >= int(limit * 1000.0) + 5000:
		_fail("the chunks didn't all come in %d s" % int(TIMEOUT))


## The belt engine the game runs, or null: v1, or no belt layer.
func _engine() -> RefCounted:
	return belts.v2_adapter() if belts != null and is_instance_valid(belts) else null


## Whether the seconds can start: the square told whole a while ago and the engine at rest, or LEAD_MAX gone by.
func _lead_over() -> bool:
	if _elapsed - _heard >= LEAD_MAX:
		return true
	if _told < 0.0 or _elapsed - _told < SETTLE or _elapsed < ROUND:
		return false
	var v2 := _engine()
	return v2 == null or _elapsed - _told >= SETTLE + ENGINE_WAIT or (v2._held.is_empty() and bool(v2.eng.call("idle")))


## The lead's end: what stands now is taken, and the seconds start.
func _begin() -> void:
	var v2 := _engine()
	if v2 == null:
		_fail("the belts started over while recording")
		return
	_started = _elapsed
	_note_standing()
	var off_engine := _start.take(v2)
	for i in range(0, off_engine.size(), 512):
		Bridge.send({"t": "bre", "l": off_engine.slice(i, i + 512)})
	print("backdrop: the square told whole after %.1f s; the seconds start at tick %d" % [_elapsed - _heard, _start.tick])


## The seconds start: what the game shows then of what the bridge tells seldom. A machine's state comes round in five
## seconds, so without this most stood idle, a flying platform's thrusters cold, till theirs came in every loop.
func _note_standing() -> void:
	if standing.is_valid():
		_info.merge(standing.call(), true)
	if world == null or _units.is_empty():
		return
	world.flush_states()
	var st := {"t": "st", "l": [], "lc": [], "ao": [], "vf": []}
	for unit: int in _units:
		if world.working.has(unit):
			st["l"].append_array([unit, world.working[unit]])
		if world.lamp_colors.has(unit):
			st["lc"].append_array([unit, world.lamp_colors[unit]])
		if world.lamp_always.has(unit):
			st["ao"].append_array([unit, 1])
		if world.vehicle_fuel.has(unit):
			st["vf"].append_array([unit, world.vehicle_fuel[unit]])
	_keep(null, st)
	var mst := {"t": "mst", "l": []}
	for unit: int in _units:
		if world.machine_state.has(unit):
			mst["l"].append_array([unit, world.machine_state[unit]])
	if not mst["l"].is_empty():
		_keep(null, mst)


## An update of the lead: noted, and whether the bridge has told every lane it is to (`ld` gone), or all of ours.
func _note_lead(msg: Dictionary) -> void:
	_start.note(msg, func(key: int) -> bool: return _lanes.has(key) and _near(_lanes[key][0], chunk_of(_center), RADIUS))
	if str(msg.get("t", "")) != "bs" or int(msg.get("part", 1)) != 1:
		return
	var whole := int(msg.get("ld", 0)) != 1
	if not whole and msg.has("fr"):
		var middle := (Vector2(chunk_of(_center)) + Vector2(0.5, 0.5)) * 32.0
		var off := (middle - Vector2(float(msg.get("fx", 0)), float(msg.get("fy", 0))) / 256.0).abs()
		whole = maxf(off.x, off.y) + (RADIUS + 0.5) * 32.0 <= float(msg["fr"])
	if not whole:
		_told = -1.0
	elif _told < 0.0:
		_told = _elapsed


## The engines' loads and the wind (`smk` without `part`) come every few seconds of a whole game: one message of what
## holds now is kept, not all of them.
func _smoke_said(msg: Dictionary) -> void:
	if _smoke_at < 0:
		_smoke_at = _protos.size()
		_protos.append({})
	var was: Dictionary = _protos[_smoke_at]
	var at := {}
	var before: Array = [] if int(msg.get("all", 0)) == 1 else Wire.array(was.get("ld"))  # (`all`: every load there is)
	for l: Array in [before, Wire.array(msg.get("ld"))]:
		for i in range(0, l.size() - 1, 2):
			at[int(l[i])] = int(l[i + 1])
	var out := []
	for unit: int in at:
		if int(at[unit]) >= 0:
			out.append(unit)
			out.append(at[unit])
	var now := {"t": "smk", "k": int(msg.get("k", 0)), "ld": out}  # (a new one: the worker may be reading the old)
	if msg.has("w") or was.has("w"):
		now["w"] = msg.get("w", was.get("w"))
	_protos[_smoke_at] = now


func on_message(msg: Dictionary) -> void:
	var t := str(msg.get("t", ""))
	if t == "smk" and not msg.has("part"):
		_smoke_said(msg)
		return
	if PROTO_KINDS.has(t):
		_protos.append(_floors(msg) if t == "iuse" else msg)
		return
	if t == "surface":
		_seldom.left_surface()
		var si := int(msg.get("si", 0))
		# (Told again for the same one when the character lands where the view was: the square is the same place.)
		if _recording and si != _si:  # (else the chunks to come are of another place)
			_fail("you went to another surface while recording")
		_si = si
	if BackdropPicture.SELDOM.has(t):
		_seldom.note(WireDecode.plain(msg))
	if not _recording:
		return
	match t:
		"chunk":
			var c := Vector2i(int(msg.get("cx", 0)), int(msg.get("cy", 0)))
			if not _parts.has(c) or _stands(c):
				return
			if _heard < 0.0:
				_heard = _elapsed
				if _start == null:
					_started = _elapsed
					_note_standing()
			var messages: Array = [msg]
			if msg.has("same"):
				messages = _kept_by_world(msg)
				if messages.is_empty():
					return
			# Sent again: the newer replaces what was kept.
			_kept = _kept.filter(func(e: Array) -> bool: return not (e[0] is Vector2i and e[0] == c))
			_parts[c] = [0 if bool(msg.get("none", false)) else int(messages[0].get("parts", 0)), 0]
			var got: Array = _parts[c]
			for m: Dictionary in messages:
				if str(m.get("t", "")) == "ents":
					got[1] = int(got[1]) + 1
				_keep(c, m)
		"ents":
			var c := Vector2i(int(msg.get("cx", 0)), int(msg.get("cy", 0)))
			var got: Array = _parts.get(c, [-1, 0])
			if int(got[0]) >= 0 and not _stands(c):
				got[1] = int(got[1]) + 1
				_keep(c, msg)
		"dec":
			var c := Vector2i(int(msg.get("cx", 0)), int(msg.get("cy", 0)))
			if not _parts.has(c) or int(_parts[c][0]) < 0 or (_start != null and _started >= 0.0):
				return
			if int(msg.get("part", 1)) == 1:  # (all of the chunk's, again)
				_kept = _kept.filter(func(e: Array) -> bool: return not (e[0] is Vector2i and e[0] == c and e[1]["t"] == "dec"))
			_keep(c, msg)
		"tiles":
			if _heard >= 0.0 and not _over():
				var l := _square_tiles(msg.get("l"), _center, RADIUS)
				if not l.is_empty():
					_keep(null, {"t": "tiles", "l": l})
		"st":
			if _heard >= 0.0 and not _over():
				_keep(null, msg)  # (cut when the file is made: its entities may come later)
		_:
			if BackdropPicture.KINDS.has(t):
				_note_picture(t, WireDecode.plain(msg))
			if not LIVE.has(t):
				return
			if t != "mv" and t != "gi":
				msg = WireDecode.plain(msg)  # (a binary part's packed lists as JSON's: kept and cut as they are)
			if t == "bs":
				note_lanes(_lanes, msg)
				note_sources(_sources, msg)
				_note_edge(msg)
			elif t == "rb" and _started < 0.0:
				note_robots(_robots, msg)
				_robot_speed = [msg.get("p", 60), msg.get("sm", 1000)]
			if _start != null and _heard >= 0.0 and _started < 0.0:
				_note_lead(msg)
			elif _started >= 0.0 and _elapsed - _started <= LIVE_SECONDS:
				var part := cut_live(msg, RADIUS, chunk_of(_center), _lanes, _units, _puppet, _sources, _wide(_info))
				_keep(null, part)
				if t == "mv":
					for rec: Array in part["l"]:
						_moving[int(rec[0])] = true
				elif t == "rb":
					for row: Array in BackdropStart.rows(part.get("u"), WireDecode.RB_STRIDE, false):
						_moving[int(row[0])] = true
				if t == "bs":
					_ask_edge(int(msg.get("k", 0)))


## A chunk of the square that is whole when a lead's seconds start: sent again during them it isn't taken, as it is to be
## there as it stood at the start (what changes in it since is kept too).
func _stands(c: Vector2i) -> bool:
	return _start != null and _started >= 0.0 and int(_parts[c][0]) >= 0 and int(_parts[c][1]) >= int(_parts[c][0])


## A lead's seconds are over (the file is made as soon as the square is complete): what comes now is not in the picture.
func _over() -> bool:
	return _start != null and _started >= 0.0 and _elapsed - _started > LIVE_SECONDS


## How many chunks past the square what flies is kept: on a space platform only.
static func _wide(info: Dictionary) -> int:
	return SPACE_REACH if bool(info.get("space", false)) else 0


## Of an `iuse`, the tiles items lay (decoratives.gd: floors nothing grows on).
static func _floors(msg: Dictionary) -> Dictionary:
	var copy := msg.duplicate()
	copy["l"] = Wire.array(msg.get("l")).filter(func(rec: Variant) -> bool: return rec is Array and (rec as Array).size() >= 2 and str(rec[1]) == "t")
	return copy


## A message of the picture (plain).
func _note_picture(t: String, msg: Dictionary) -> void:
	var kind: int = BackdropPicture.KINDS[t]
	if kind == BackdropPicture.CHANGE:
		if _heard < 0.0 or _over():
			return
		if t != "del":
			var e := Wire.array(msg.get("e"))
			if e.size() >= 4 and int(e[0]) != 0:  # (none in a `tv`)
				_units[int(e[0])] = _chunk_256(int(e[2]), int(e[3]))
		_keep(null, msg)  # (cut when the file is made, as `st`)
	elif _started < 0.0:
		_picture.note(msg)
	elif _elapsed - _started <= LIVE_SECONDS and kind != BackdropPicture.ONCE:
		var part := BackdropPicture.cut(msg, BackdropPicture.Square.new(chunk_of(_center), RADIUS, _wide(_info), _units, _moving,
			int(_info.get("platform", 0))))
		if part.is_empty():
			return
		if t == "sk" or t == "vc":
			# (Told four times a second for a whole fight: that nobody in the square has any flames is kept once.)
			var none: bool = (part.get("l", []) as Array).is_empty()
			var ends := t == "sk" and _flames
			_flames = not none if t == "sk" else _flames
			if none and not ends:
				return
		_keep(null, part)


## The lanes of an `lm` that lie at the square's edge: their items go out of it, or come into it.
func _note_edge(msg: Dictionary) -> void:
	var c0 := chunk_of(_center)
	var a := Wire.array(msg.get("lm"))
	for i in range(0, a.size() - 11, 12):
		var key := int(a[i])
		var lane: Array = _lanes[key]
		if _near(lane[0], c0, RADIUS) and not (_near(_leads_to(_lanes, key), c0, RADIUS) and _near(lane[2], c0, RADIUS)):
			_edge[key] = true
		else:
			_edge.erase(key)


## Asks for the edge's lanes again, at most every EDGE_EVERY ticks and EDGE_ASK at a time, in turn.
func _ask_edge(k: int) -> void:
	if _edge.is_empty() or k - _edge_asked < EDGE_EVERY:
		return
	_edge_asked = k
	var keys := _edge.keys()
	var asked: Array = []
	for i in mini(keys.size(), EDGE_ASK):
		asked.append(keys[(_edge_next + i) % keys.size()])
	_edge_next = (_edge_next + asked.size()) % keys.size()
	Bridge.send({"t": "bre", "l": asked})


func _keep(c: Variant, msg: Dictionary) -> void:
	msg = WireDecode.plain(msg)  # (a binary frame's packed lists and ents records as their JSON has them)
	var copy := msg.duplicate()
	BackdropPicture.to_file(copy)
	copy.erase("_tiles")  # (the chunk's tiles as the client decoded them, message_decode.gd: the menu reads `tiles`)
	copy["dt"] = snappedf(maxf(0.0, _elapsed - _started), 0.001) if _started >= 0.0 else 0.0
	_kept.append([c, copy])
	if c is Vector2i and str(msg.get("t", "")) == "ents":
		for e in Wire.array(msg.get("e")):
			if e is Array and (e as Array).size() > 0 and int(e[0]) != 0:
				_units[int(e[0])] = c


## The chunk's messages as the world keeps them (world.gd _cache), for a `same`.
func _kept_by_world(msg: Dictionary) -> Array:
	if world == null:
		return []
	var entry: Dictionary = world._cache.get(Vector3i(int(msg.get("rs", -1)), int(msg.get("cx", 0)), int(msg.get("cy", 0))), {})
	if entry.is_empty() or int(entry.get("rv", -1)) != int(msg.get("same", -2)):
		return []
	var out: Array = (entry["msgs"] as Array).duplicate()
	for list: String in ["deltas", "dec"]:  # (what was built, changed and lost there since, and what grows there)
		out.append_array(entry.get(list, []))
	return out


func _square_complete() -> bool:
	for c in _parts:
		var p: Array = _parts[c]
		if int(p[0]) < 0 or int(p[1]) < int(p[0]):
			return false
	return true


## The recording's data handed to a worker thread as it is (the recorder starts afresh): the file is
## made, cut to 3 x 3 or to a still picture when too big, and written there; advance() hears the end.
func _finish() -> void:
	_recording = false
	_job = {"kept": _kept, "protos": _protos.duplicate(), "lanes": _lanes, "units": _units, "center": _center,
		"start": _start, "picture": _picture, "moving": _moving, "info": _info.duplicate(), "puppet": _puppet, "sources": _sources, "robots": _robots, "robot_speed": _robot_speed, "path": path, "ok": false, "count": 0, "raw": 0}
	_write_cancelled = false
	_kept = []
	_lanes = {}
	_units = {}
	_sources = {}
	_robots = {}
	_moving = {}
	_start = null
	_picture = null
	_task = Workers.add(_encode.bind(_job), false, "menu backdrop")
	progress.emit(1.0)


## On the worker: touches only `job` (assigns its keys, inserts none), which the main thread leaves alone
## till the task is over.
func _encode(job: Dictionary) -> void:
	var data := BackdropPrivate.cut(build(job, RADIUS, true))
	var text := JSON.stringify(data)
	if text.length() > MAX_BYTES:
		print("backdrop: %d KB for 5 x 5 chunks, kept to 3 x 3" % (text.length() / 1024))
		data = BackdropPrivate.cut(build(job, 1, true))
		text = JSON.stringify(data)
	if text.length() > MAX_BYTES:
		print("backdrop: still %d KB for 3 x 3 chunks: kept as a still picture, without the live updates" % (text.length() / 1024))
		data = BackdropPrivate.cut(build(job, 1, false))
		text = JSON.stringify(data)
	job["kept"] = []
	job["start"] = null
	job["picture"] = null
	job["raw"] = text.length()
	job["count"] = (data["messages"] as Array).size()
	job["ok"] = write(str(job["path"]), data, text)


## The write's end, heard on the main thread: `done` or `failed`, once.
func _poll_write() -> void:
	if not WorkerThreadPool.is_task_completed(_task):
		return
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	_end_write()


func _end_write() -> void:
	var job := _job
	_job = {}
	var cancelled := _write_cancelled
	_write_cancelled = false
	if cancelled:
		print("backdrop: the recording was written after it was cancelled; no signal")
	elif job.get("ok", false):
		print("backdrop: recorded %d messages round %s (%d KB of JSON)" % [int(job["count"]), job["center"], int(job["raw"]) / 1024])
		done.emit(str(job["path"]))
	else:
		print("backdrop: not recorded: %s couldn't be written" % job["path"])
		failed.emit("the file couldn't be written")


## Blocks till the write is over and gives its signal (the tests; never in a frame of the game).
func wait_written() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		_end_write()


func _fail(reason: String) -> void:
	_recording = false
	_kept = []
	_start = null
	_picture = null
	print("backdrop: not recorded: %s" % reason)
	failed.emit(reason)


## The file's contents for what is kept now (see build()).
func snapshot(radius: int, live := true) -> Dictionary:
	return build({"start": _start, "picture": _picture, "moving": _moving, "kept": _kept, "protos": _protos, "lanes": _lanes, "units": _units, "center": _center, "info": _info,
		"puppet": _puppet, "sources": _sources, "robots": _robots, "robot_speed": _robot_speed}, radius, live)


## The file's contents: the prototypes, then what was kept within `radius` chunks of the centre
## (`live` false: without the live updates, a still picture). Static: it runs on the worker.
static func build(job: Dictionary, radius: int, live: bool) -> Dictionary:
	var messages: Array = []
	var center: Vector2 = job["center"]
	var c0 := chunk_of(center)
	var start: BackdropStart = job.get("start")
	var info: Dictionary = job["info"]
	var wide := _wide(info)
	var square := BackdropPicture.Square.new(c0, radius, wide, job["units"], job.get("moving", {}), int(info.get("platform", 0)))
	for m: Dictionary in job["protos"]:
		var copy := m.duplicate()
		copy["dt"] = 0.0
		if str(m.get("t", "")) == "smk" and m.has("ld"):  # (how hard each engine near the player runs)
			copy["ld"] = _cut_pairs(Wire.array(copy["ld"]), square.has_unit)
		messages.append(copy)
	var stood: Array = []  # what stood at the start: before the first live update
	var from_tick: int = start.tick if start != null else _first_tick(job["kept"])
	if job.get("picture") != null:
		stood.append_array(job["picture"].remains(from_tick, square))
	if start != null and live:
		stood.append_array(start.messages(func(m: Dictionary) -> Dictionary:
			return cut_live(m, radius, c0, job["lanes"], job["units"], int(job.get("puppet", 0)), job["sources"], wide)))
	if job.get("picture") != null and live:
		stood.append_array(job["picture"].start(from_tick,
			func(m: Dictionary) -> Dictionary: return BackdropPicture.cut(m, square)))
	for e: Array in job["kept"]:
		if not stood.is_empty() and (LIVE.has(str(e[1].get("t", ""))) or BackdropPicture.KINDS.has(str(e[1].get("t", "")))):
			messages.append_array(stood)
			stood = []
		var m: Dictionary = e[1]
		var t := str(m.get("t", ""))
		if e[0] is Vector2i:
			var d: Vector2i = (e[0] as Vector2i) - c0
			if maxi(absi(d.x), absi(d.y)) > radius:
				continue
			if t == "ents":
				m = m.duplicate()
				m["e"] = Wire.array(m.get("e")).map(func(rec: Variant) -> Variant:
					return BackdropPicture.cut_record(rec, square) if rec is Array else rec)
			elif t in ["add", "upd"]:  # (one of the changes the world kept with the chunk)
				m = m.duplicate()
				m["e"] = BackdropPicture.cut_record(Wire.array(m.get("e")), square)
		elif t == "tiles" and radius < RADIUS:
			var l := _square_tiles(m.get("l"), center, radius)
			if l.is_empty():
				continue
			m = m.duplicate()
			m["l"] = l
		elif LIVE.has(t):
			if not live:
				continue
			if radius < RADIUS:
				m = cut_live(m, radius, c0, job["lanes"], job["units"], int(job.get("puppet", 0)), job["sources"], wide)
		elif BackdropPicture.KINDS.has(t):
			var change: bool = BackdropPicture.KINDS[t] == BackdropPicture.CHANGE
			if not live and not change:
				continue
			if change or radius < RADIUS:
				m = BackdropPicture.cut(m, square)
				if m.is_empty():
					continue
		elif t == "st":
			m = cut_live(m, radius, c0, job["lanes"], job["units"], 0)
		messages.append(m)
	messages.append_array(stood)
	if live:
		_start_robots(messages, job["robots"], job.get("robot_speed", [60, 1000]), radius, c0, ROBOTS_FOUND if job.get("start") == null else -1.0)
		messages = edge_flow(messages)
	var data := {"v": VERSION, "center": [center.x, center.y], "taken": int(Time.get_unix_time_from_system()), "messages": messages}
	for key in info:
		data[key] = info[key]
	return data


## The tick of the first live update kept (0: none).
static func _first_tick(kept: Array) -> int:
	for e: Array in kept:
		if LIVE.has(str(e[1].get("t", ""))):
			return int(e[1].get("k", 0))
	return 0


## The chunk of a map position in 1/256 tile.
static func _chunk_256(x: int, y: int) -> Vector2i:
	return Vector2i(floori(x / 8192.0), floori(y / 8192.0))


static func _near(c: Vector2i, c0: Vector2i, radius: int) -> bool:
	return maxi(absi(c.x - c0.x), absi(c.y - c0.y)) <= radius


## Notes where each lane of a `bs`'s `lm` lies ([its chunk (the line's middle point), the chunk half
## a tile past its exit end, the chunk half a tile before its entry end, the lane it goes on into]), in or out
## of the square, as `lanes` keeps them for cut_live().
static func note_lanes(lanes: Dictionary, msg: Dictionary) -> void:
	var a := Wire.array(msg.get("lm"))
	for i in range(0, a.size() - 11, 12):
		var x0 := int(a[i + 4])
		var y0 := int(a[i + 5])
		var xm := int(a[i + 6])
		var ym := int(a[i + 7])
		lanes[int(a[i])] = [_chunk_256(xm, ym), _chunk_past(x0, y0, xm, ym), _chunk_past(int(a[i + 8]), int(a[i + 9]), xm, ym),
			int(a[i + 11])]


## The chunk half a tile past a line's end (x, y), seen from its middle.
static func _chunk_past(x: int, y: int, xm: int, ym: int) -> Vector2i:
	var out := Vector2(x - xm, y - ym)
	out = out.normalized() * 128.0 if out.length() > 0.0 else Vector2.ZERO
	return _chunk_256(x + int(out.x), y + int(out.y))


## The chunk a lane's items go on into: that of the lane it names, else the one past its exit end.
static func _leads_to(lanes: Dictionary, key: int) -> Vector2i:
	var lane: Array = lanes[key]
	var nxt := absi(int(lane[3]))
	return (lanes[nxt] as Array)[0] if lanes.has(nxt) else lane[1]


## Notes the lane each source of a `bs`'s `ss` puts on.
static func note_sources(sources: Dictionary, msg: Dictionary) -> void:
	var a := Wire.array(msg.get("ss"))
	for i in range(0, a.size() - 10, 11):
		sources[int(a[i])] = int(a[i + 2])


## Notes the robots of an `rb` (unit -> its newest record), a `snap` starting afresh.
static func note_robots(robots: Dictionary, msg: Dictionary) -> void:
	if int(msg.get("snap", 0)) == 1:
		robots.clear()
	for unit in Wire.array(msg.get("g")):
		robots.erase(int(unit))
	for row: Array in BackdropStart.rows(msg.get("u"), WireDecode.RB_STRIDE, false):
		robots[int(row[0])] = row


## The robots there when the recording starts, as one `rb` with `snap` before the live updates: a loop starts with
## these and no others. `robots`: those heard before the start; those the bridge first told of up to `found` seconds after
## it are taken as there too (none after a lead). The later messages lose their `snap`, and of their `g` what was never in the square.
static func _start_robots(messages: Array, robots: Dictionary, speed: Array, radius: int, c0: Vector2i, found: float) -> void:
	var start := {}
	for unit: int in robots:
		if _robot_near(robots[unit], c0, radius):
			start[unit] = robots[unit]
	var first := {}
	var known := start.duplicate()
	var left := {}
	var at := -1
	for i in messages.size():
		var m: Dictionary = messages[i]
		var t := str(m.get("t", ""))
		if at < 0 and LIVE.has(t):
			at = i
		if t != "rb":
			continue
		if first.is_empty():
			first = m
		m = m.duplicate()
		m.erase("snap")
		var gone: Array = []
		for unit in Wire.array(m.get("g")):
			left[int(unit)] = true
			if known.has(int(unit)):
				gone.append(unit)
		m["g"] = gone
		for row: Array in BackdropStart.rows(m.get("u"), WireDecode.RB_STRIDE, false):
			var unit: int = row[0]
			if not known.has(unit) and not left.has(unit) and float(m.get("dt", 0.0)) <= found:
				start[unit] = row
			known[unit] = true
		messages[i] = m
	if at < 0 or (first.is_empty() and start.is_empty()):
		return  # (robots that only stood or flew on through the recording come with no `rb` at all: still the snap)
	var flat: Array = []
	for unit: int in start:
		flat.append_array(start[unit])
	messages.insert(at, {"t": "rb", "k": messages[at].get("k", 0), "p": first.get("p", speed[0]), "sm": first.get("sm", speed[1]), "part": 1,
		"parts": 1, "snap": 1, "u": flat, "dt": 0.0})


## An `rb` record whose robot is in the square or flies into it.
static func _robot_near(row: Array, c0: Vector2i, radius: int) -> bool:
	return _near(_chunk_256(int(row[3]), int(row[4])), c0, radius) or _near(_chunk_256(int(row[5]), int(row[6])), c0, radius)


## `messages` with the runs of the lanes leading out of the square, worked out from their reads (`sl`), as the
## bridge's own `ef` tells them of its square's edge: how far the front went from one read to the next, told with
## the first of the two. A lane the bridge tells of itself (`ew`, `ef`) is left to it, one read once stays held.
static func edge_flow(messages: Array) -> Array:
	var speed := {}  # lane key -> its belt's speed, for those leading out
	var told := {}
	for m: Dictionary in messages:
		var t := str(m.get("t", ""))
		if t == "ef":
			for row: Array in BackdropStart.rows(m.get("l"), 4, false):
				told[int(row[0])] = true
		elif t == "bs":
			var a := Wire.array(m.get("lm"))
			for i in range(0, a.size() - 11, 12):
				if int(a[i + 11]) < 0:
					speed[int(a[i])] = maxi(1, int(a[i + 3]))
				else:
					speed.erase(int(a[i]))
			var ew := Wire.array(m.get("ew"))
			for i in range(0, ew.size() - 3, 4):
				told[int(ew[i])] = true
	var last := {}  # lane key -> [tick, {uid: place}, front's uid, message index]
	var runs := {}  # lane key -> [start, distance, ticks, message index, every tick of it at the belt's speed]
	var out := {}  # message index -> the `ef` list that goes in after it
	var close := func(key: int, more: int) -> void:
		var run: Array = runs[key]
		if run[4]:
			run[2] += more
			run[1] += more * int(speed[key])
		if not out.has(run[3]):
			out[run[3]] = []
		(out[run[3]] as Array).append_array([key, run[0], run[1], run[2]])
		runs.erase(key)
	for index in messages.size():
		var m: Dictionary = messages[index]
		if str(m.get("t", "")) != "bs":
			continue
		var a := Wire.array(m.get("sl"))
		var i := 0
		while i + 2 < a.size():
			var key := int(a[i])
			var tick := int(a[i + 1])
			var n := clampi(int(a[i + 2]), 0, (a.size() - i - 3) / 4)
			var at := i + 3
			i = at + n * 4
			if not speed.has(key) or told.has(key):
				continue
			var places := {}
			for j in n:
				places[int(a[at + j * 4])] = int(a[at + j * 4 + 2])
			var front := int(a[at]) if n > 0 else 0
			var was: Array = last.get(key, [])
			if not was.is_empty() and tick <= int(was[0]):
				continue
			last[key] = [tick, places, front, index]
			if was.is_empty():
				continue
			var ticks := tick - int(was[0])
			var most: int = ticks * int(speed[key])
			var went := most  # (nothing on it, or all of it gone by the next read: it ran)
			if front != 0 and (was[1] as Dictionary).has(front):
				went = clampi(int(was[1][front]) - int(places[front]), 0, most)
			var full: bool = went >= most - int(speed[key])
			if runs.has(key):
				var run: Array = runs[key]
				if run[4] == full and (full or (went == 0 and int(run[1]) == 0)) and int(run[2]) + ticks <= EDGE_RUN:
					run[1] += went
					run[2] += ticks
					continue
				close.call(key, 0)
			runs[key] = [int(was[0]) + 1, went, ticks, int(was[3]), full]
	for key: int in runs.keys():
		close.call(key, EDGE_RUN)  # (on past the last read, to the loop's end)
	if out.is_empty():
		return messages
	var all: Array = []
	for index in messages.size():
		all.append(messages[index])
		if out.has(index):
			all.append({"t": "ef", "k": int(messages[index].get("k", 0)), "part": 1, "parts": 1, "l": out[index], "dt": messages[index].get("dt", 0.0)})
	return all


## A live update (LIVE, `st`) cut to the chunks within `radius` of `c0`: a new
## message, the one given untouched. Movers, inserter hands and ground items by their positions
## (delta-coded `mv` and `ih` written out plain; `puppet`'s mover left out); states by their
## entity's chunk (`units`, from the kept `ents`); belt lanes by their belt's chunk (`lanes`, from
## note_lanes()), each list of a lane (`lm`, `sl` and WIDTHS') together, with the quality names (`qu`) and
## spoil ticks (`sp`) of the items kept, the switched-off belts (`of`) of the belts kept, the crossings (`sx`) of
## the splitters kept and the schedules (`ss`, `sv`, `sb`) of the sources putting on lanes kept (`sources`, from
## note_sources()); worker robots by their leg's ends (one that leaves goes into `g`), hands' records (`hsw`, `ie`)
## by their inserter, lanes' runs (`ef`) by their lane. A kept
## lane whose items go on into a lane outside is marked as leading out (`lm` next -1, or minus the key
## it goes into), as the bridge marks the lanes at its own square's edge. Movers are kept `wide` chunks further.
static func cut_live(msg: Dictionary, radius: int, c0: Vector2i, lanes: Dictionary, units: Dictionary, puppet := 0,
		sources := {}, wide := 0) -> Dictionary:
	var t := str(msg.get("t", ""))
	var copy := msg.duplicate()
	match t:
		"mv":
			var deltas := int(msg.get("z", 0)) == 1
			var sums := [0, 0, 0, 0]
			var out: Array = []
			for rec in Wire.array(WireDecode.mv_records(msg)):  # (a binary frame's packed records, whole)
				if not (rec is Array and (rec as Array).size() >= 4):
					continue
				var r: Array = (rec as Array).duplicate()
				for i in 4:
					sums[i] = int(sums[i]) + int(r[i]) if deltas else int(r[i])
					r[i] = sums[i]
				if (puppet == 0 or int(r[0]) != puppet) and _near(_chunk_256(int(r[2]), int(r[3])), c0, radius + wide):
					out.append(r)
			copy.erase("z")
			copy["l"] = out
		"ih":
			var deltas := int(msg.get("z", 0)) == 1
			var v := [0, 0, 0, 0]
			var l := Wire.array(msg.get("l"))
			var out: Array = []
			var i := 0
			while i + 3 < l.size():
				for j in 4:
					v[j] = int(v[j]) + int(l[i + j]) if deltas else int(l[i + j])
				if _near(_chunk_256(int(v[1]), int(v[2])), c0, radius):
					out.append_array(v)
				i += 4
			copy.erase("z")
			copy["l"] = out
		"gi":
			var l := Wire.array(msg.get("l"))
			var out: Array = []
			for i in range(0, l.size() - 2, 3):
				if _near(_chunk_256(int(l[i + 1]), int(l[i + 2])), c0, radius):
					out.append_array([l[i], l[i + 1], l[i + 2]])
			copy["l"] = out
		"st":
			for key: String in ["l", "lc", "ao", "vf"]:
				if msg.has(key):
					copy[key] = _cut_pairs(Wire.array(msg[key]), func(u: int) -> bool: return units.has(u) and _near(units[u], c0, radius))
		"bs":
			_cut_belts(msg, copy, radius, c0, lanes, units, sources)
		"rb":
			var out: Array = []
			var gone: Array = Wire.array(msg.get("g")).duplicate()
			for row: Array in BackdropStart.rows(msg.get("u"), WireDecode.RB_STRIDE, false):
				if _robot_near(row, c0, radius):
					out.append_array(row)
				else:
					gone.append(row[0])
			copy["u"] = out
			copy["g"] = gone
		"hsw", "ie", "ef":
			var width: int = {"hsw": 11, "ie": 9, "ef": 4}[t]
			var out: Array = []
			var placed := {}
			for row: Array in BackdropStart.rows(msg.get("l"), width, int(msg.get("z", 0)) == 1):
				var unit: int = row[1]
				var lane: int = row[0] if t == "ef" else (int(row[3]) if t == "ie" and int(row[0]) == 6 else 0)
				if lane > 0:  # (`ie` 6: an item put on a lane, told by the lane)
					if not (lanes.has(lane) and _near(lanes[lane][0], c0, radius)):
						continue
					if t == "ie":
						placed[int(row[5])] = true
				elif not (units.has(unit) and _near(units[unit], c0, radius)):
					continue
				out.append_array(row)
			copy.erase("z")
			copy["l"] = out
			if msg.has("bs"):
				copy["bs"] = _cut_pairs(Wire.array(msg["bs"]), func(u: int) -> bool: return units.has(u) and _near(units[u], c0, radius))
			if msg.has("sp"):
				copy["sp"] = _cut_pairs(Wire.array(msg["sp"]), func(u: int) -> bool: return placed.has(u))
	return copy


## [unit, value, ...] keeping the pairs whose unit `keep` says.
static func _cut_pairs(l: Array, keep: Callable) -> Array:
	var out: Array = []
	for i in range(0, l.size() - 1, 2):
		if keep.call(int(l[i])):
			out.append_array([l[i], l[i + 1]])
	return out


static func _cut_belts(msg: Dictionary, copy: Dictionary, radius: int, c0: Vector2i, lanes: Dictionary, units: Dictionary,
		sources: Dictionary) -> void:
	var inside := func(key: int) -> bool:
		return lanes.has(key) and _near((lanes[key] as Array)[0], c0, radius)
	if msg.has("lm"):
		var a := Wire.array(msg["lm"])
		var out: Array = []
		for i in range(0, a.size() - 11, 12):
			var key := int(a[i])
			if not inside.call(key):
				continue
			var lane := a.slice(i, i + 12)
			var nxt := int(lane[11])
			if nxt >= 0:
				if not _near(_leads_to(lanes, key), c0, radius):
					lane[11] = -nxt if nxt > 0 else -1
			out.append_array(lane)
		copy["lm"] = out
	var uids := {}
	if msg.has("sl"):
		var a := Wire.array(msg["sl"])
		var out: Array = []
		var i := 0
		while i + 2 < a.size():
			var n := clampi(int(a[i + 2]), 0, (a.size() - i - 3) / 4)
			if inside.call(int(a[i])):
				out.append_array(a.slice(i, i + 3 + n * 4))
				for j in n:
					uids[int(a[i + 3 + j * 4])] = true
			i += 3 + n * 4
		copy["sl"] = out
	for key: String in WIDTHS:
		if not msg.has(key):
			continue
		var width: int = WIDTHS[key]
		var a := Wire.array(msg[key])
		var out: Array = []
		for i in range(0, a.size() - width + 1, width):
			if inside.call(int(a[i])):
				out.append_array(a.slice(i, i + width))
		copy[key] = out
	for key: String in ["qu", "sp"]:
		if msg.has(key):
			copy[key] = _cut_pairs(Wire.array(msg[key]), func(u: int) -> bool: return uids.has(u))
	for key: String in GROUP_LISTS:
		copy.erase(key)
	var belt := func(u: int) -> bool:
		if units.has(u):
			return _near(units[u], c0, radius)
		for line in range(1, 9):
			if inside.call(u * 8 + line):
				return true
		return false
	# A source by the lane it puts on; before its first put (no lane yet), by itself (its id: its unit * 8 + kind).
	var source := func(id: int) -> bool:
		var lane := int(sources.get(id, 0))
		return inside.call(lane) if lane > 0 else belt.call(id >> 3)
	for entry: Array in [["sx", 7, belt], ["ss", 11, source], ["sv", 12, source], ["sb", 2, source]]:
		if not msg.has(entry[0]):
			continue
		var out: Array = []
		var keep: Callable = entry[2]
		for row: Array in BackdropStart.rows(msg[entry[0]], entry[1], false):
			if keep.call(int(row[0])):
				out.append_array(row)
		copy[entry[0]] = out
	if msg.has("of"):
		copy["of"] = _cut_pairs(Wire.array(msg["of"]), belt)


static func chunk_of(tile: Vector2) -> Vector2i:
	return Vector2i(floori(tile.x / 32.0), floori(tile.y / 32.0))


## A `tiles` list's [x, y, id] within `radius` chunks of `center`.
static func _square_tiles(list: Variant, center: Vector2, radius: int) -> Array:
	var out: Array = []
	if not (list is Array):
		return out
	var l: Array = list
	var c0 := chunk_of(center)
	var i := 0
	while i + 2 < l.size():
		var d := chunk_of(Vector2(float(l[i]), float(l[i + 1]))) - c0
		if maxi(absi(d.x), absi(d.y)) <= radius:
			out.append_array([l[i], l[i + 1], l[i + 2]])
		i += 3
	return out


## An `mv` without `unit`'s record. A delta-coded one (z 1) is written out plain: its records are
## differences from the one before, so one can't just be left out.
static func without_unit(msg: Dictionary, unit: int) -> Dictionary:
	var list = msg.get("l")
	if unit == 0 or not (list is Array):
		return msg
	var deltas := int(msg.get("z", 0)) == 1
	var out: Array = []
	var sums := [0, 0, 0, 0]
	for rec in list:
		if not (rec is Array and (rec as Array).size() >= 4):
			continue
		var r: Array = (rec as Array).duplicate()
		for i in 4:
			sums[i] = int(sums[i]) + int(r[i]) if deltas else int(r[i])
			r[i] = sums[i]
		if int(r[0]) != unit:
			out.append(r)
	var copy := msg.duplicate()
	copy.erase("z")
	copy["l"] = out
	return copy


## The camera's view as the file keeps it.
static func camera_dict(camera: Camera3D) -> Dictionary:
	var t := camera.global_transform
	var xf: Array = []
	for v: Vector3 in [t.basis.x, t.basis.y, t.basis.z, t.origin]:
		xf.append_array([v.x, v.y, v.z])
	return {"xf": xf, "fov": camera.fov, "proj": "orthogonal" if camera.projection == Camera3D.PROJECTION_ORTHOGONAL else "perspective",
		"size": camera.size}


## camera_dict()'s transform, or null when it isn't one.
static func camera_transform(d: Variant) -> Variant:
	if not (d is Dictionary) or not ((d as Dictionary).get("xf") is Array) or ((d as Dictionary)["xf"] as Array).size() != 12:
		return null
	var n: Array = (d as Dictionary)["xf"]
	return Transform3D(Basis(_vec(n, 0), _vec(n, 3), _vec(n, 6)), _vec(n, 9))


static func _vec(n: Array, i: int) -> Vector3:
	return Vector3(float(n[i]), float(n[i + 1]), float(n[i + 2]))


## Writes `data` whole (`text`: its JSON when already made): to a .tmp first (one left over from
## before removed), read back, then renamed over the old file, which stays when anything goes wrong
## (safe_file.gd). Never waits.
static func write(file: String, data: Dictionary, text := "") -> bool:
	forget(file)
	var tmp := file + ".tmp"
	if FileAccess.file_exists(tmp):
		DirAccess.remove_absolute(tmp)
	var f := FileAccess.open_compressed(tmp, FileAccess.WRITE, FileAccess.COMPRESSION_GZIP)
	if f == null:
		return false
	if text == "":
		text = JSON.stringify(data)
	f.store_string(text)
	f.close()
	var same := func() -> bool:
		var back := FileAccess.open_compressed(tmp, FileAccess.READ, FileAccess.COMPRESSION_GZIP)
		return back != null and back.get_buffer(back.get_length()) == text.to_utf8_buffer()
	var why := SafeFile.arrived(tmp, FileAccess.get_size(tmp), same)
	if why == "":
		why = SafeFile.swap(tmp, file)
	if why != "":
		DirAccess.remove_absolute(tmp)
		print("backdrop: %s not written: %s" % [file, why])
	return why == ""


## What the backdrop list and window need of each file: path -> [its time and size, head()'s answer]. A file is
## several MB of JSON to parse, so one answer is kept while the file stays the same.
static var _heads := {}
## How many times a file was parsed (tests).
static var parses := 0
static var _heads_mutex := Mutex.new()  # (write() runs on a worker)


## Of the snapshot in `file`: {"ok": it can be drawn, "save", "name", "taken"}, read once.
static func head(file: String) -> Dictionary:
	var stamp := _stamp(file)
	_heads_mutex.lock()
	var held: Array = _heads.get(file, [])
	_heads_mutex.unlock()
	if held.is_empty() or held[0] != stamp:
		read(file)
		_heads_mutex.lock()
		held = _heads[file]
		_heads_mutex.unlock()
	return held[1]


static func forget(file: String) -> void:
	_heads_mutex.lock()
	_heads.erase(file)
	_heads_mutex.unlock()


static func _stamp(file: String) -> String:
	if not FileAccess.file_exists(file):
		return ""
	var f := FileAccess.open(file, FileAccess.READ)
	return "%d:%d" % [FileAccess.get_modified_time(file), f.get_length() if f != null else -1]


## The snapshot in `file`, or {} when it is missing, unreadable, of another version, without a
## single chunk or with other kinds of values than the recorder's (a hand-edited file: the built-in
## world is drawn then, not an empty scene).
static func read(file: String) -> Dictionary:
	var stamp := _stamp(file)
	var snap := _parse(file)
	parses += 1
	_heads_mutex.lock()
	_heads[file] = [stamp, {"ok": not snap.is_empty(), "save": str(snap.get("save", "")), "name": str(snap.get("name", "")),
		"taken": int(snap.get("taken", 0))}]
	_heads_mutex.unlock()
	return snap


## Whether what the menu reads as numbers and lists (menu_background.gd _load) is that. What stands deeper in a message is
## the world's to check, as with the bridge's.
static func _right_types(snap: Dictionary) -> bool:
	var number := func(v: Variant) -> bool: return (v is float or v is int) and is_finite(v)
	var numbers := func(d: Dictionary, keys: Array) -> bool:
		return keys.all(func(key: String) -> bool: return not d.has(key) or number.call(d[key]))
	if not snap.get("messages") is Array or not numbers.call(snap, ["v", "puppet", "taken"]):
		return false
	if snap.has("space") and not (snap["space"] is bool or number.call(snap["space"])):
		return false
	var center: Variant = snap.get("center", [0, 0])
	if not center is Array or (center as Array).size() < 2 or not (center as Array).all(number):
		return false
	var camera: Variant = snap.get("camera")
	if camera is Dictionary:
		var xf: Variant = (camera as Dictionary).get("xf")
		if not numbers.call(camera, ["fov", "size"]) or (xf is Array and not (xf as Array).all(number)):
			return false
	for m: Variant in snap["messages"]:
		if m is Dictionary and not numbers.call(m, ["dt", "k"]):
			return false
	return true


static func _parse(file: String) -> Dictionary:
	if not FileAccess.file_exists(file):
		return {}
	var f := FileAccess.open_compressed(file, FileAccess.READ, FileAccess.COMPRESSION_GZIP)
	if f == null:
		return {}
	var parsed = JSON.parse_string(f.get_as_text())
	f.close()
	if not (parsed is Dictionary) or not _right_types(parsed) or int((parsed as Dictionary).get("v", 0)) != VERSION:
		return {}
	for m in (parsed as Dictionary)["messages"]:
		if m is Dictionary and str((m as Dictionary).get("t", "")) == "chunk":
			return parsed
	return {}
