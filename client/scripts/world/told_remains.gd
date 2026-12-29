extends RefCounted
## The stumps and dead enemies the bridge tells of (`crp`), chunk by chunk, for creatures.gd, which draws them among its
## own corpses (`host`: _remains_of, _lay, _drop_corpse, _own_body).
##
## What was told of a chunk is kept as it came, for the bridge tells it again only when it changed, until the chunk leaves
## the square: then the bridge forgets it too, and tells it anew on its return. Drawn are at most
## MAX_DRAWN of them, whole chunks, the nearest: the others are laid as the player comes nearer. One the client laid
## itself, or an add-on drew, isn't laid twice; which one it is, is looked up once, by place, and remembered while it lies.
## They are laid some rows a frame, out of the effects' share of it (frame_budget.gd), the nearest chunk first.
## They don't go by the client's clock (how long one has lain isn't told, and a mod may let them lie longer) but when
## the bridge's next list lacks them; only the wrigglers' go after their minute.

const CorpseStumps := preload("res://scripts/world/corpse_stumps.gd")
const Wire := preload("res://scripts/util/wire.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")

const CHUNK := 32.0
const FIELDS := 6
const MAX_DRAWN := 1500
## A list this long may be short of some: the bridge reads 256 of a chunk at most (remains.lua CAP), and of those found it
## leaves out the ones that lie in the chunk beside it.
const WHOLE_UNDER := 192
## Seconds a corpse lies that only goes when the bridge says so.
const FOR_GOOD := 1.0e9
## Tiles the focus moves before what is drawn is chosen anew, and the least seconds between two choices.
const MOVED := 16.0
const EVERY := 0.25
## Rows gone through in a frame at most, and between two looks at the time.
const ROWS_A_FRAME := 64
const ROWS_A_LOOK := 16


class Told:
	var rows: Array = []  # as `crp` has them
	var laid := {}  # [prototype, x, y] as Vector3i -> the corpse drawn for it
	var own := {}  # ... -> the Body of the one that lies there without us (creatures.gd)
	var shown := false
	var short := false  # holds some that go after a while
	var asked := false  # it is in _to_show: to be laid, or gone through again
	var at := -1  # how far into its rows that has come, -1 not begun
	var seen := {}  # what it has met of them


var host
var world: Object  # world.gd, null: nothing is forgotten
var drawn := 0  # of ours, now
var _protos
var _chunks := {}  # Vector2i -> Told
var _rows := 0  # told of in all
var _reach := INF  # tiles to the farthest chunk drawn, once not all are
var _unsettled := false  # what is drawn is to be chosen anew
var _to_hide: Array[Told] = []  # chosen, not done yet (settling): the farthest and the nearest last
var _to_show: Array[Told] = []
var _wait := 0.0
var _settled_at := Vector3.INF


func clear() -> void:
	_chunks.clear()
	drawn = 0
	_rows = 0
	_reach = INF
	_unsettled = false
	_to_hide.clear()
	_to_show.clear()
	_settled_at = Vector3.INF
	FrameBudget.effects(&"remains", 0)


## Whether chunks chosen are still to be laid or taken away.
func settling() -> bool:
	return _unsettled or not _to_hide.is_empty() or not _to_show.is_empty()


func handle(msg: Dictionary, protos, focus: Vector3) -> void:
	_protos = protos
	var chunk := Vector2i(int(msg.get("cx", 0)), int(msg.get("cy", 0)))
	var rows: Array = Wire.array(msg.get("l"))
	var told: Told = _chunks.get(chunk)
	if told == null:
		if rows.is_empty():
			return
		told = Told.new()
		_chunks[chunk] = told
	_rows += (rows.size() - told.rows.size()) / FIELDS
	told.rows = rows
	if rows.is_empty():
		# `off` 0: nothing lies there, so what the client laid itself and was told of was built over, and goes too. 1: the
		# setting is off, which only takes back what was told; so does a bridge that doesn't say which.
		if int(msg.get("off", 1)) == 0:
			for body in told.own.values():
				host._drop_own(body)
		_forget(chunk, told)
		return
	# (Past the most: one that would be too far to be chosen waits for the choice, made a few times a second.)
	if told.shown or _rows <= MAX_DRAWN or _away(chunk, focus) < _reach:
		_ask(told)
	_unsettled = _unsettled or _rows > MAX_DRAWN or _reach != INF


## To be laid, or gone through again from its beginning, before all others.
func _ask(told: Told) -> void:
	told.at = -1
	if not told.asked:
		told.asked = true
		_to_show.append(told)


## Every frame.
func tick(delta: float, focus: Vector3) -> void:
	_wait -= delta
	var allow := FrameBudget.effects(&"remains", _to_hide.size() + _to_show.size())
	if allow > 0:
		var t0 := Time.get_ticks_usec()
		if not _to_hide.is_empty():
			_hide(_to_hide.pop_back())
		var rows := ROWS_A_FRAME
		while rows > 0 and not _to_show.is_empty():
			var told: Told = _to_show[-1]
			rows -= _show(told, mini(rows, ROWS_A_LOOK))
			if told.at < 0:
				told.asked = false
				_to_show.pop_back()
			if Time.get_ticks_usec() - t0 >= allow:
				break
		FrameBudget.effects_spent(&"remains", Time.get_ticks_usec() - t0, _to_hide.size() + _to_show.size())
	if _wait > 0.0:
		return
	if _unsettled or (_reach != INF and focus.distance_squared_to(_settled_at) > MOVED * MOVED):
		_wait = EVERY
		_settle(focus)


## Once a second: those that go after a while by themselves.
func age(clock: float, sink: float) -> void:
	if world != null:
		_forget_left()
	for told: Told in _chunks.values():
		if not told.shown:
			continue
		if told.own.values().any(func(body) -> bool: return body.gone):
			_ask(told)
		if not told.short:
			continue
		for key: Vector3i in told.laid.keys():
			var corpse = told.laid[key]
			if corpse.life < FOR_GOOD and clock - corpse.born > corpse.life + sink:
				host._drop_corpse(corpse)
				told.laid.erase(key)
				drawn -= 1
				told.own[key] = host._new_body()  # had its time: not laid again while it is told


## The bridge forgets what it told of a chunk as that leaves the square, and tells it on its return, an empty list too. Here
## it is forgotten with the chunk itself: one kept past the square for a while (world.gd _leave) keeps what lies on it, so
## that nothing is gone for a moment as it comes back.
func _forget_left() -> void:
	var there: Dictionary = world.get(&"chunks")
	for chunk: Vector2i in _chunks.keys():
		if not there.has(chunk):
			_forget(chunk, _chunks[chunk])


func _forget(chunk: Vector2i, told: Told) -> void:
	_rows -= told.rows.size() / FIELDS
	told.rows = []
	_hide(told)
	_free_own(told, {})
	_chunks.erase(chunk)
	_unsettled = _unsettled or _reach != INF


static func _away(chunk: Vector2i, focus: Vector3) -> float:
	return Vector2((chunk.x + 0.5) * CHUNK - focus.x, (chunk.y + 0.5) * CHUNK - focus.z).length()


## Chooses what is drawn: whole chunks, nearest first, MAX_DRAWN in all (the nearest whatever it holds).
func _settle(focus: Vector3) -> void:
	_unsettled = false
	_settled_at = focus
	var chunks: Array = _chunks.keys()
	var order := PackedInt64Array()  # sixteenths of a tile, and which: sorted by Godot itself
	order.resize(chunks.size())
	for i in chunks.size():
		order[i] = (int(_away(chunks[i], focus) * 16.0) << 24) | i
	order.sort()
	var sum := 0
	var reach := INF
	_to_hide.clear()
	_to_show.clear()
	for key in order:
		var told: Told = _chunks[chunks[key & 0xffffff]]
		var n := told.rows.size() / FIELDS
		if reach == INF and (sum == 0 or sum + n <= MAX_DRAWN):
			sum += n
			if told.asked or not told.shown:
				told.asked = true
				_to_show.append(told)
		else:
			if reach == INF:
				reach = (key >> 24) / 16.0
			told.asked = false
			if told.shown:
				_to_hide.append(told)
	_reach = reach
	_to_show.reverse()  # (taken from the end: the nearest first)


func _hide(told: Told) -> void:
	for corpse in told.laid.values():
		host._drop_corpse(corpse)
	drawn -= told.laid.size()
	told.laid.clear()
	told.shown = false
	told.at = -1
	told.seen = {}
	if told.asked:
		told.asked = false
		_to_show.erase(told)


## Lays what is told of a chunk and isn't there yet, `most` rows on from where it stopped; with the last (`at` -1 again) it
## takes away what isn't told any more. How many rows it went through, 1 at least.
func _show(told: Told, most: int) -> int:
	if told.at < 0:
		told.at = 0
		told.seen = {}
		told.shown = true
	var seen := told.seen
	var l := told.rows
	var from := told.at
	var end := l.size() - l.size() % FIELDS
	told.at = mini(from + most * FIELDS, end)
	for i in range(from, told.at, FIELDS):
		var key := Vector3i(int(l[i]), int(l[i + 2]), int(l[i + 3]))
		seen[key] = true
		if told.laid.has(key):
			continue
		var body = told.own.get(key)
		if body != null and not body.gone:
			continue
		told.own.erase(key)
		var proto = _protos.entity(key.x)
		var of = _protos.entity(int(l[i + 1]))
		if proto == null or of == null:
			continue
		var at := Vector3(key.y / 256.0, 0.0, key.z / 256.0)
		var corpse = host._remains_of(str(proto.name), str(of.name), str(of.type), at, int(l[i + 4]))
		if corpse == null:
			continue
		if not CorpseStumps.is_stump(corpse.model):
			body = host._own_body(corpse.name, corpse.xform.origin)
			if body != null:
				body.claimed = true
				told.own[key] = body
				continue
			told.short = told.short or corpse.life < FOR_GOOD
		host._lay(corpse)
		told.laid[key] = corpse
		drawn += 1
	var done := maxi((told.at - from) / FIELDS, 1)
	if told.at < end:
		return done
	told.at = -1
	told.seen = {}
	for key: Vector3i in told.laid.keys():
		if not seen.has(key):
			host._drop_corpse(told.laid[key])
			told.laid.erase(key)
			drawn -= 1
	# One the client laid itself that was told and now isn't: it was built over, so it goes too. Not by a list that may be
	# short (an empty one never gets here: handle).
	if l.size() / FIELDS < WHOLE_UNDER:
		for key: Vector3i in told.own.keys():
			if not seen.has(key):
				host._drop_own(told.own[key])
	_free_own(told, seen)
	return done


## Those the client laid itself that aren't told any more (not in `seen`) may be known again.
func _free_own(told: Told, seen: Dictionary) -> void:
	for key: Vector3i in told.own.keys():
		if not seen.has(key):
			told.own[key].claimed = false
			told.own.erase(key)
