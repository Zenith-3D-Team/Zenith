extends RefCounted
## Blueprints and planners on the wire (docs/PROTOCOL.md, "Blueprints and planners"): exchange
## strings to and from the game's stacks (`bp_get` / `bp` in parts, `bp_set` in parts / `bp_ok`),
## the game's and a taken-over player's blueprint libraries (`bp_lib` / `bpl`, `bp_rec`), book
## pages (`bp_page`), undo entries the mod keeps (`hist`, `undo`, `redo`) and the qualities
## (`quals`). ui_model.gd hands it these messages; the library, editors and player_input.gd use
## its calls.
##
## Stacks are named by main inventory slot (1-based), -1 for the stack taken from the library
## into the cursor (the mod keeps it in a script inventory, as a library record in Factorio's
## cursor isn't in the inventory), or -2 for the clipboard (Ctrl+C / Ctrl+X).

const ListJoin := preload("res://scripts/ui/factorio/list_join.gd")
const BpString := preload("res://scripts/ui/factorio/bp_string.gd")
const Wire := preload("res://scripts/util/wire.gd")
const UiCore := preload("res://scripts/ui/factorio/ui_core_native.gd")

## A string goes to the mod in parts of this many characters (a datagram holds 64 KB).
const PART := 8000
## A request without its answer after this long is asked again, once.
const RETRY := 5.0
## The bridge takes no more parts than this (32 million characters).
const MAX_PARTS := 4096
## Parts sent ahead of what the bridge says has arrived (64 KB: Factorio's socket holds 256 KB between two ticks and
## loses the rest).
const AHEAD := 8
## Parts a second to a bridge that doesn't say (0.3.3 and older): two a tick.
const BLIND_RATE := 120.0
## An upload that got no further for this long, in seconds the game was heard, is sent again from the first part
## missing (to an older bridge: all of it), this often in a row; then it has failed.
const STILL := 2.0
const STILL_BLIND := 5.0
const TRIES := 8
const TRIES_BLIND := 2
## The game counts as heard when its last message is no older than this (ms): it is silent while paused or saving.
const HEARD := 1000
## An upload is spoken of (`sending`) once it has taken this long (s), then every SAY_EVERY.
const SAY_AFTER := 1.0
const SAY_AFTER_SMALL := 3.0
const SAY_EVERY := 3.0

signal library_listed(src: String)
## The mod remembered an undoable action: its id and what it was.
signal history_added(h: int, what: String)
## An entry it told of holds nothing after all.
signal history_removed(h: int)
signal qualities_changed
## A string went into a stack: the slot it is in now (-1 the cursor's) and its item; `fresh` when
## the mod made it (a blueprint from Alt+B's area), so its window opens as Factorio's does.
signal stack_written(q: int, slot: int, item: String, fresh: bool)
## A record on its way to the game for a while already: how much of it is there (1: all, and written).
signal sending(title: String, share: float)

## [[name, level, unlocked], ...] in Factorio's order.
var qualities: Array = []
## The game's library tab and the taken-over player's: [[index, item, label, icons], ...].
var game_library: Array = []
var player_library: Array = []
var player_name := ""
## Factorio's version number from the latest string seen (new records are stamped with it).
var version := 0
## What the mod's undo entries touched, by id: {"what", "n", "nm"} (`hist` n and nm; an older mod sends
## neither), for the undo confirmation's words (undo_confirm.gd). A drag's entry comes again as it grows.
var history_info := {}
var _last_hist := 0
var _last_what := ""
var _hist_save := ""

var _next_q := 0
var _callbacks := {}  # q -> Callable(record: Dictionary, text: String, info: Dictionary)
var _library_in := {}  # src -> the rows of a `bpl` list being received
var _parts := {}  # q -> {part -> text}
var _asked := {}  # q -> [time, command] for the retry
## The last upload's id: from the clock, so that no two sessions with a save use the same.
var _next_upload := int(Time.get_unix_time_from_system() * 1000.0)
## write()'s strings the game hasn't answered yet: q -> {"q", "slot", "no", "cmd", "title", "parts" (of a long one), "n"
## (how many), "from" (parts known to have arrived), "sent", "on" (its turn has come), "wait" (s without progress), "age",
## "say_at", "tries", "allow" (parts to send at once to an older bridge), "over" (a later one went to the same stack: not to be
## sent again), "in_later" (that one is a later version of the same record, with this change in it)}.
var _writes := {}
## What waits behind an upload in parts (its entry first): commands {"cmd", "ask", "no", "use"} and entries of _writes. The
## game is to get them in the order given: a book opened again right after its window closed must be the new one.
var _line: Array = []
## The bridge says which parts have arrived, and when a string went nowhere (`quals.up`).
var _told := false
var _polled := 0.0


func handle(msg: Dictionary) -> bool:
	match str(msg.get("t", "")):
		"bp":
			_on_part(msg)
		"bp_ok":
			var q := int(msg.get("q", 0))
			_asked.erase(q)
			var up := _answered(q)
			if int(up.get("no", 0)) > 0 and int(msg.get("no", 0)) > 0:
				for other: Dictionary in _writes.values():
					if int(other["no"]) == int(up["no"]):
						other["no"] = int(msg["no"])  # the item has a new number (the bridge knows it by the old one too)
			if float(up.get("say_at", 0.0)) > SAY_AFTER_SMALL:
				sending.emit(str(up["title"]), 1.0)
			var cb: Callable = _callbacks.get(q, Callable())
			_callbacks.erase(q)
			if cb.is_valid():
				cb.call({}, "", {"i": int(msg.get("i", 0)), "item": str(msg.get("item", "")), "no": int(msg.get("no", 0))})
			stack_written.emit(q, int(msg.get("i", 0)), str(msg.get("item", "")), int(msg.get("new", 0)) == 1)
			_go_on()
		"bp_up":
			var up: Dictionary = _writes.get(int(msg.get("q", 0)), {})
			if not up.is_empty() and int(up["cmd"]["id"]) == int(msg.get("id", 0)):
				var from := clampi(int(msg.get("w", 1)) - 1, 0, int(up["n"]))
				if from != int(up["from"]):
					up["wait"] = 0.0
					up["tries"] = 0
				# (Fewer than before: an older save was loaded, and the parts are gone with it.)
				up["sent"] = from if from < int(up["from"]) else maxi(int(up["sent"]), from)
				up["from"] = from
				_send_parts(up)
		"bpl":
			var src := str(msg.get("src", ""))  # a big library comes in parts
			var rows: Variant = ListJoin.take(_library_in, src, msg)
			if rows == null:
				return true
			var list: Array = UiCore.get_instance().planner_parse_bpl(rows)
			if str(msg.get("src", "")) == "player":
				player_library = list
				player_name = str(msg.get("who", ""))
			else:
				game_library = list
			library_listed.emit(str(msg.get("src", "")))
		"hist":
			var h := int(msg.get("h", 0))
			# (Another save, or another client's place in it, counts from 1 again.)
			if Bridge.save_id != _hist_save:
				_hist_save = Bridge.save_id
				_last_hist = 0
			var again := int(msg.get("again", 0)) == 1
			if again and int(msg.get("n", 0)) == 0:
				history_info.erase(h)
				history_removed.emit(h)
				return true
			history_info[h] = {"what": str(msg.get("what", "")), "n": int(msg.get("n", 0)), "nm": str(msg.get("nm", ""))}
			history_info.erase(h - 200)
			# The same entry again (a drag adding to it, a big area done): only its count changed. An older mod doesn't
			# say `again`: there the same as the last one is.
			var what := str(msg.get("what", ""))
			if not again and (h != _last_hist or what != _last_what):
				_last_hist = h
				_last_what = what
				history_added.emit(h, what)
		"quals":
			qualities = UiCore.get_instance().planner_parse_quals(msg.get("l"))
			for row in qualities:
				BpString.quality_levels[str(row[0])] = int(row[1])
			_told = int(msg.get("up", 0)) == 1
			qualities_changed.emit()
		_:
			return false
	return true


func _on_part(msg: Dictionary) -> void:
	var q := int(msg.get("q", 0))
	var got: Dictionary = _parts.get(q, {})
	got[int(msg.get("part", 1))] = str(msg.get("s", ""))
	_parts[q] = got
	if got.size() < int(msg.get("parts", 1)):
		return
	_parts.erase(q)
	_asked.erase(q)
	var up := _answered(q)
	if str(msg.get("err", "")) != "":
		_drop_uses(up)
	var text: String = UiCore.get_instance().planner_join_parts(got)
	var record := BpString.decode(text) if text != "" else {}
	if not record.is_empty() and BpString.version_of(record) != 0:
		version = BpString.version_of(record)
	var cb: Callable = _callbacks.get(q, Callable())
	_callbacks.erase(q)
	if cb.is_valid():
		cb.call(record, text, {"i": int(msg.get("i", 0)), "item": str(msg.get("item", "")), "err": str(msg.get("err", "")),
			"no": int(msg.get("no", 0))})
	_go_on()


## Requests asked again when their answer didn't come (a reliable message lost in a resync), and the uploads.
func poll() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	var step := clampf(now - _polled, 0.0, 0.25)
	_polled = now
	if Bridge.capture == null:  # (a test calls advance itself)
		if not _writes.is_empty() and Bridge.save_id != "" and _writes.values()[0]["save"] not in ["", Bridge.save_id]:
			abandon("Another world was loaded")
		advance(step if Bridge.silent_msec() <= HEARD else 0.0, step)
	for q in _asked.keys():
		var a: Array = _asked[q]
		if now - float(a[0]) > RETRY:
			_asked.erase(q)
			if int(a[2]) == 0:
				Bridge.send(a[1])
				_asked[q] = [now, a[1], 1]


func _ask(cmd: Dictionary, callback: Callable) -> int:
	_next_q += 1
	var q := _next_q
	cmd["q"] = q
	if callback.is_valid():
		_callbacks[q] = callback
	_in_turn({"cmd": cmd, "ask": true})
	return q


func _in_turn(entry: Dictionary) -> void:
	_line.append(entry)
	_go_on()


## An order that uses the stack at `slot` (`blueprint`, `decon`, `upgrade`, `copy` with `to`), whose item has the number
## `no` (0: not known): it goes after what is still to happen to that stack, and at once when that is nothing.
func use(slot: int, cmd: Dictionary, no := 0) -> void:
	if _line.any(func(entry: Dictionary) -> bool: return _changes(entry, slot, no)):
		_in_turn({"cmd": cmd, "no": no, "use": true})
	else:
		Bridge.send(cmd)


## Whether what waits in the line is for the stack at `slot`, or for the item with the number `no`, wherever it is.
static func _changes(entry: Dictionary, slot: int, no: int) -> bool:
	var cmd: Dictionary = entry["cmd"]
	var at := int(cmd.get("to" if str(cmd["t"]) in ["bp_get", "bp_rec", "copy"] else "i", 0))
	return (slot != 0 and at == slot) or (no > 0 and int(entry.get("no", 0)) == no)


## A string never got there: the orders that wait to use it would use the old one, so they aren't given. (One after a
## later string to the same stack is.)
func _drop_uses(up: Dictionary) -> void:
	if up.is_empty():
		return
	for entry: Dictionary in _line.duplicate():
		if not _changes(entry, int(up["slot"]), int(up["no"])):
			continue
		if entry.has("q"):
			return
		if bool(entry.get("use", false)) and str(entry["cmd"]["t"]) != "copy":
			_line.erase(entry)


## Sends what waits in the line, up to and with the first upload in parts: the rest waits for its answer.
func _go_on() -> void:
	while not _line.is_empty():
		var entry: Dictionary = _line[0]
		entry["on"] = true
		if int(entry.get("n", 1)) > 1:
			_send_parts(entry)
			return
		_line.pop_front()
		if bool(entry.get("ask", false)):
			_asked[int(entry["cmd"]["q"])] = [Time.get_ticks_msec() / 1000.0, entry["cmd"], 0]
		Bridge.send(entry["cmd"])


## The parts of an upload that may go now.
func _send_parts(up: Dictionary) -> void:
	var n := int(up["n"])
	var sent := int(up["sent"])
	var to := mini(n, int(up["from"]) + AHEAD if _told else sent + int(up["allow"]))
	for k in range(sent, to):
		var cmd: Dictionary = up["cmd"].duplicate()
		cmd["part"] = k + 1
		cmd["parts"] = n
		cmd["d"] = up["parts"][k]
		Bridge.send(cmd)
	if to > sent:
		up["allow"] = maxf(0.0, float(up["allow"]) - (to - sent))
		up["sent"] = to


## The game has answered q: its upload is over ({} when q was none). The line goes on once the caller has told whoever
## waits for it (_go_on).
func _answered(q: int) -> Dictionary:
	var up: Dictionary = _writes.get(q, {})
	_writes.erase(q)
	if not up.is_empty() and not _line.is_empty() and is_same(_line[0], up):
		_line.pop_front()
	return up


## The uploads' clock: `heard` seconds in which the game was heard, of `passed`.
func advance(heard: float, passed: float) -> void:
	var first := true
	for q in _writes.keys():
		var up: Dictionary = _writes.get(q, {})
		if up.is_empty():
			continue
		up["age"] = float(up["age"]) + passed
		if first and float(up["age"]) >= float(up["say_at"]):
			up["say_at"] = float(up["age"]) + SAY_EVERY
			sending.emit(str(up["title"]), float(up["from"] if _told else up["sent"]) / int(up["n"]) if int(up["n"]) > 1 else 0.0)
		first = false
		if not bool(up["on"]) or heard <= 0.0:
			continue
		if not _told and int(up["n"]) > 1 and int(up["sent"]) < int(up["n"]):
			up["allow"] = minf(float(up["allow"]) + heard * BLIND_RATE, AHEAD)
			_send_parts(up)
			continue
		up["wait"] = float(up["wait"]) + heard
		if float(up["wait"]) >= (STILL if _told else STILL_BLIND):
			_late(up)


## An upload that got no further: what is missing goes again, or it has failed. A short string isn't sent again after
## a later one to the same stack (it would undo that). To an older bridge one for the inventory isn't either: it doesn't
## answer a string it refused (by the next time another blueprint may lie in that slot), and makes a new item twice.
func _late(up: Dictionary) -> void:
	up["wait"] = 0.0
	up["tries"] = int(up["tries"]) + 1
	var short := int(up["n"]) == 1
	if int(up["tries"]) > (TRIES if _told else TRIES_BLIND) or (short and (bool(up["over"]) or (not _told and int(up["slot"]) >= 0))):
		_give_up(int(up["q"]), "The game didn't answer")
	elif short:
		Bridge.send(up["cmd"])
	else:
		up["sent"] = up["from"]
		up["allow"] = float(AHEAD)
		_send_parts(up)


## An upload has failed: whoever waits for it hears why, and keeps the record.
func _give_up(q: int, why: String) -> void:
	var up := _answered(q)
	if up.is_empty():
		return
	_drop_uses(up)
	var cb: Callable = _callbacks.get(q, Callable())
	_callbacks.erase(q)
	if cb.is_valid():
		cb.call({}, "", {"i": int(up["slot"]), "item": "", "err": why, "over": bool(up["in_later"])})
	_go_on()


## The game is gone (left, or another world loaded): nothing more goes to it, and all uploads have failed.
func abandon(why: String) -> void:
	_line.clear()
	_asked.clear()
	for q in _writes.keys():
		_give_up(q, why)


## The stack at `slot` (-1 the cursor's, -2 the clipboard) as a decoded record: callback(record,
## text, info). An empty record when there is nothing to export there (info["err"] says why).
func export_stack(slot: int, callback: Callable) -> int:
	return _ask({"t": "bp_get", "i": slot}, callback)


## Copies the stack at `slot` (-1 the cursor's, -2 the clipboard) straight into main inventory
## slot `to` (0: first empty main slot, -1: the cursor's stack) without an exchange-string round
## trip; callback({}, "", {"i": slot it went to, "item"}) on `bp_ok` (or `info["err"]` on error).
func save_stack(slot: int, to: int, callback := Callable()) -> int:
	return _ask({"t": "bp_get", "i": slot, "to": to}, callback)


## A record of the game's ("game") or the taken-over player's ("player") library, decoded.
func export_record(src: String, index: int, callback: Callable) -> int:
	return _ask({"t": "bp_rec", "src": src, "ix": index}, callback)


## Takes a record of the game's library straight into the cursor's stack (no round trip of the
## string); callback(record {}, "", {"i": -1, "item"}) when it is there.
func take_record(src: String, index: int, callback: Callable) -> int:
	return _ask({"t": "bp_rec", "src": src, "ix": index, "to": -1}, callback)


## Writes a record (or an exchange string) into slot `slot`: 0 a new stack in the inventory, -1
## the cursor's stack. callback({}, "", {"i": slot it went to, "item", "no"}) when done.
## `no`: the number of the item in that slot (info["no"] of export_stack, 0 not known), and the string goes
## into that item only, wherever it has been moved to. Without it (-1), and with a mod that knows no numbers,
## it goes into the slot.
## The callback comes in any case: info["err"] says why it went nowhere (info["over"]: a later version of
## the same record is out). Until then a long string is on its way in parts, a few at a time, and is sent again where parts are lost.
func write(slot: int, record: Variant, callback := Callable(), no := -1) -> int:
	var text: String = record if record is String else BpString.encode(record)
	_next_q += 1
	var q := _next_q
	if callback.is_valid():
		_callbacks[q] = callback
	_next_upload += 1
	var cmd := {"t": "bp_set", "q": q, "i": slot, "id": _next_upload, "a": 1}
	if no >= 0:
		cmd["no"] = no
	var parts := PackedStringArray()
	var fits := text.length() <= PART * MAX_PARTS
	if text.length() <= PART:
		cmd["s"] = text
	elif fits:
		parts = UiCore.get_instance().planner_split_parts(text, PART)
	var n := maxi(1, parts.size())
	for other: Dictionary in _writes.values():
		var known := no > 0 and int(other["no"]) > 0
		var same := known and int(other["no"]) == no
		# (Two numbers that differ: the first item has moved away, and this is another in its old slot. The cursor's
		# stack is one place whatever the number, but a record taken into it, without `no`, is another than the one there.)
		if not bool(other["over"]) and (same or (slot != 0 and int(other["slot"]) == slot and (slot == -1 or not known))):
			other["over"] = true
			other["in_later"] = same or (not known and (slot != -1 or no >= 0))
	var up := {"q": q, "slot": slot, "no": no, "cmd": cmd, "title": BpString.title(record) if record is Dictionary else "Blueprint",
		"parts": parts, "n": n, "from": 0, "sent": 0, "on": false, "wait": 0.0, "age": 0.0, "tries": 0, "allow": float(AHEAD),
		"say_at": SAY_AFTER if n > 1 else SAY_AFTER_SMALL, "over": false, "in_later": false, "save": Bridge.save_id}
	_writes[q] = up
	if fits:
		_in_turn(up)
	else:
		_give_up.call_deferred(q, "It is too big for the bridge")
	return q


## Destroys the blueprint, book or planner at a main slot (or -1, the library one): `bp_del`; with its
## number `no` only that item, wherever it has been moved to.
func delete(slot: int, no := 0) -> void:
	var cmd := {"t": "bp_del", "i": slot}
	if no > 0:
		cmd["no"] = no
	_in_turn({"cmd": cmd, "no": no})


## A book's active page (1-based, as LuaItemStack.active_index).
func set_page(slot: int, page: int) -> void:
	_in_turn({"cmd": {"t": "bp_page", "i": slot, "a": page}})


func request_libraries() -> void:
	Bridge.send({"t": "bp_lib"})


func undo(h: int) -> void:
	Bridge.send({"t": "undo", "h": h})


func redo(h: int) -> void:
	Bridge.send({"t": "redo", "h": h})


## The qualities the force has, in order: [name, ...] (at least "normal").
func unlocked_qualities() -> Array:
	return UiCore.get_instance().planner_unlocked_qualities(qualities)


## A new empty record of a kind, stamped with the game's version when one is known.
func empty(kind: String) -> Dictionary:
	return BpString.empty(kind, version)
