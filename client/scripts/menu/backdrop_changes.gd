extends RefCounted
## What changes in a menu backdrop's world during its seconds (backdrop_recorder.gd): machines starting and stopping (`st`,
## and what each is doing, how fast: `mst`),
## what is built, turned or lost (`add`, `upd`, `del`), tiles laid (`tiles`) and trees greying or losing their leaves (`tv`).
## Played when it happened; each loop's start puts back what stood at the recording's.

const Wire := preload("res://scripts/util/wire.gd")
const TreeBurns := preload("res://scripts/world/tree_burns.gd")

const KINDS := ["st", "mst", "add", "upd", "del", "tiles", "tv"]

var world: Node3D
var _was := {}  # entity key -> [its record as a message has it, the world's], [] where nothing stood
var _states := {}  # unit -> [state, lamp colour or -1, always on 0/1, fuel or 0]
var _machines := {}  # unit -> what `mst` had said of it, -1 nothing
var _tiles := {}  # Vector2i -> tile id
var _trees := {}  # chunk -> how its trees looked at the start, as a `tv` says it (trees_stand())
var _changed_trees := {}  # chunks whose trees look otherwise since


func _init(world_: Node3D) -> void:
	world = world_


func play(msg: Dictionary) -> void:
	msg = msg.duplicate(true)  # (the world keeps what it is given, and writes in it)
	match str(msg.get("t", "")):
		"st":
			for key: String in ["l", "lc", "ao", "vf"]:
				var l := Wire.array(msg.get(key))
				for i in range(0, l.size() - 1, 2):
					_note_state(int(l[i]))
		"mst":
			var l := Wire.array(msg.get("l"))
			for i in range(0, l.size() - 1, 2):
				_note_machine(int(l[i]))
		"add", "upd":
			var e := Wire.array(msg.get("e"))
			if e.size() < 5:
				return
			_note(int(e[0]) if int(e[0]) > 0 else world.static_key(int(e[1]), int(e[2]), int(e[3])))
			# (The ghosts it is built on go without a word.)
			for key: Variant in world._ghosts_by_chunk.get(world.chunk_of(Vector2(int(e[2]), int(e[3])) / 256.0), {}):
				_note(key)
		"del":
			var unit := int(msg.get("u", 0))
			_note(unit if unit > 0 else world.static_key(int(msg.get("p", 0)), int(msg.get("x", 0)), int(msg.get("y", 0))))
		"tiles":
			var l := Wire.array(msg.get("l"))
			for i in range(0, l.size() - 2, 3):
				var at := Vector2i(int(l[i]), int(l[i + 1]))
				if not _tiles.has(at):
					_tiles[at] = world.tile_at(at.x, at.y)
					if world._tile_ghosts.has(at):
						_note(world._tile_ghosts[at])
		"tv":
			_changed_trees[Vector2i(int(msg.get("cx", 0)), int(msg.get("cy", 0)))] = true
	_tell(msg)


## Before anything is played: how the trees look.
func trees_stand() -> void:
	for chunk: Vector2i in world.chunks:
		var l := []
		var any := false
		for r: Variant in world.chunks[chunk].entities.values():
			if not r.extra.has("tv"):
				continue
			any = true
			var look: int = int(r.extra["tv"]) >> 13 & 255
			if look != 0:
				var at: Vector2i = r.fixed - chunk * 8192
				l.append_array([at.x, at.y, look])
		if any:
			_trees[chunk] = {"t": "tv", "cx": chunk.x, "cy": chunk.y, "b": 255, "l": l}


## The trees as they were, those that burnt here too: after the layers forgot their fires (tree_burns.gd), which would
## char them again.
func trees_back() -> void:
	for chunk: Vector2i in _changed_trees:
		if _trees.has(chunk):
			_tell(_trees[chunk])
	_changed_trees.clear()


## The world as it stood at the start, but for trees_back().
func put_back() -> void:
	for at: Vector2i in TreeBurns.trees:
		_changed_trees[Vector2i(at.x >> 13, at.y >> 13)] = true
	for key: Variant in _was:  # (first what was built: a ghost doesn't stand where a building does)
		var now = world.entities.get(key)
		if now != null and (_was[key] as Array).is_empty():
			_tell({"t": "del", "u": now.unit, "p": now.proto_id, "x": now.fixed.x, "y": now.fixed.y})
	if not _tiles.is_empty():
		var l := []
		for at: Vector2i in _tiles:
			if int(_tiles[at]) >= 0:
				l.append_array([at.x, at.y, _tiles[at]])
		_tell({"t": "tiles", "l": l})
		_tiles.clear()
	for key: Variant in _was:
		var was: Array = _was[key]
		if not was.is_empty() and world.entities.get(key) != was[1]:
			_tell({"t": "upd", "e": was[0]})
	_was.clear()
	if not _states.is_empty():
		var st := {"t": "st", "l": [], "lc": [], "ao": [], "vf": []}
		for unit: int in _states:
			var s: Array = _states[unit]
			st["l"].append_array([unit, s[0]])
			st["lc"].append_array([unit, s[1]])
			st["ao"].append_array([unit, s[2]])
			st["vf"].append_array([unit, s[3]])
		_tell(st)
		_states.clear()
	var mst := {"t": "mst", "l": []}
	for unit: int in _machines:
		if int(_machines[unit]) >= 0:  # (one not told of at the start stays as it was told since)
			mst["l"].append_array([unit, _machines[unit]])
	if not mst["l"].is_empty():
		_tell(mst)
	_machines.clear()


## (As a kept chunk's: nothing of it is the player's doing, so their saved turns and models stay as they are.)
func _tell(msg: Dictionary) -> void:
	world._replaying = true
	world.handle(msg)
	world.flush_states()
	world._replaying = false


func _note(key: Variant) -> void:
	if _was.has(key):
		return
	var r = world.entities.get(key)
	if r == null:
		_was[key] = []
		return
	var extra: Dictionary = r.extra.duplicate(true)
	if not extra.has("pc_mod"):
		extra.erase("pc")  # (a pipe's ends as the world worked them out: it does so again)
	_was[key] = [[r.unit, r.proto_id, r.fixed.x, r.fixed.y, r.dir, extra], r]
	if r.unit > 0 and (world.working.has(r.unit) or world.lamp_colors.has(r.unit) or world.lamp_always.has(r.unit)):
		_note_state(r.unit)  # (gone with it)
	if r.unit > 0 and world.machine_state.has(r.unit):
		_note_machine(r.unit)


func _note_machine(unit: int) -> void:
	if not _machines.has(unit):
		_machines[unit] = int(world.machine_state.get(unit, -1))


func _note_state(unit: int) -> void:
	if not _states.has(unit):
		_states[unit] = [int(world.working.get(unit, 0)), int(world.lamp_colors.get(unit, -1)),
			int(world.lamp_always.has(unit)), int(world.vehicle_fuel.get(unit, 0))]
