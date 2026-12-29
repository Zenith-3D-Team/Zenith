extends RefCounted
## The clipboard's way from the game: what was asked for (a copy, a cut, a step through the history) and the
## bridge's `clip` that answers it. A big copy comes in parts (ui_actions.lua send_clip_texts); they become the
## clipboard together. From the copy until then the clipboard is empty: a click would build the new copy, so the
## one before it must not be drawn. Every ask has a number (`q`) that its answer carries, so an older copy still on
## its way is not taken for the new one. An answer that stays away is asked for again (`clip_get`), a few times:
## commands go over plain UDP, so the ask or its answer may be lost, or two asks change places. A paste names the
## copy that is drawn (`drawn`), and the bridge builds no other.

const PartsJoin := preload("res://scripts/net/parts_join.gd")
## Ticks without a part before it is asked for again (the game's: a paused game or an autosave doesn't count).
const AGAIN_TICKS := 180
## The same for a step through the history, whose copy is there at once.
const STEP_AGAIN_TICKS := 60
const TRIES := 3
## A copy that is there sooner is not talked about.
const SAY_TICKS := 15

const NOT_COPIED := "The game didn't make that copy: copy it again"
const LOST := "The copy didn't arrive. The game has kept it: Paste asks for it again"

## A copy is on its way (the clipboard is empty until it is in).
var waiting := false
## It was given up on; ask_again() starts anew.
var lost := false
## A step through the history is not answered yet: the clipboard stays, clicks wait. A bridge without a history never
## answers: after TRIES they are let through.
var stepping := false
## The number of the copy in the clipboard, 0 when it came without one.
var drawn := 0
var parts_in := 0
var parts_all := 0
var _asked := 0  # the number of the last ask, 0: none, whatever comes is it
var _any := true  # take what comes, whatever its number (a new handshake, ask_again)
var _copying := false  # a copy or cut was asked for and is not in yet
var _q := randi_range(1, 1 << 29)
var _join := PartsJoin.new()
var _set := []  # the numbers of the set being joined
var _begun := 0
var _heard := 0
var _tries := 0
var _said := ""


## A copy or cut is being sent: its `q`.
func copy(tick: int) -> int:
	_wait(tick)
	_copying = true
	return _ask()


## A step through the history is being sent: its `q`. The clipboard stays as it is until the answer. Not while a copy
## is on its way (`waiting`): its answer would no longer be known.
func cycle(tick: int) -> int:
	_copying = false
	stepping = true
	_begin(tick)
	return _ask()


## The copy given up on, asked for once more: the command to send.
func ask_again(tick: int) -> Dictionary:
	_wait(tick)
	_copying = false
	_asked = 0
	_any = true
	return {"t": "clip_get"}


func _ask() -> int:
	_q += 1
	_asked = _q
	_any = false
	_drop_parts()
	return _asked


func _wait(tick: int) -> void:
	waiting = true
	lost = false
	stepping = false
	_begin(tick)


func _begin(tick: int) -> void:
	_begun = tick
	_heard = tick
	_tries = 0


func _drop_parts() -> void:
	_join.reset()
	_set = []
	parts_in = 0
	parts_all = 0


## A new handshake: the bridge sends its clipboard again, whichever copy that is.
func on_welcome() -> void:
	_any = true
	_drop_parts()


## A `clip`: the whole clipboard when this completes it, else null (more to come, or not what was asked for).
func take(msg: Dictionary, tick: int) -> Variant:
	var q := int(msg.get("q", 0))
	var g := int(msg.get("g", 0))
	if int(msg.get("w", 0)) == 1:
		if waiting:  # the game still makes it (a big area takes it a while): no try counts
			_heard = tick
			_tries = 0
		return null
	var mine := _asked != 0 and (q == _asked or g == _asked)
	var open := waiting or stepping or lost
	if not (_any or mine or (q == 0 and g == 0)):
		if not open and q != drawn:
			# A copy after the one that was asked for last: the game got two asks in the other order. Which one it
			# has now is asked at once.
			stepping = true
			_begin(tick)
			_heard -= STEP_AGAIN_TICKS
		return null
	if g != 0 and not (open or _any) and q == drawn:
		return null  # asked for again just before it came: it is in already
	var parts := int(msg.get("parts", 1))
	if _set != [q, g, parts]:
		_drop_parts()
		_set = [q, g, parts]
	var part := msg.duplicate()
	part["l"] = entries(msg)
	var whole: Dictionary = _join.add(part)
	_heard = tick
	if whole.is_empty():
		if not waiting:
			_wait(tick)
		parts_all = parts
		parts_in = _join.have()
		return null
	if waiting and _copying and _asked != 0 and q != _asked and (q != 0 or g != 0):
		_said = NOT_COPIED
	_copying = false
	waiting = false
	stepping = false
	lost = false
	drawn = q
	_drop_parts()
	return whole["l"]


## The rows of a `clip` as the clipboard keeps them (ui_model.gd clipboard).
static func entries(msg: Dictionary) -> Array:
	var out: Array = []
	var l: Variant = msg.get("l")
	if not l is Array:
		return out
	for r in l:
		if r is Array and r.size() >= 4:
			var entry := {"p": int(r[0]), "at": Vector2(int(r[1]), int(r[2])) / 256.0, "d": int(r[3])}
			if r.size() >= 5 and r[4] is Dictionary:
				var extra: Dictionary = (r[4] as Dictionary).duplicate()
				if int(extra.get("f", 0)) == 1:
					entry["f"] = true
				entry["x"] = extra
			out.append(entry)
	return out


## Each frame, with the game's tick: the command to send now, empty for none.
func step(tick: int) -> Dictionary:
	if not (waiting or stepping):
		return {}
	if tick < _heard:  # (an earlier save was loaded)
		_begun = tick
		_heard = tick
	if tick - _heard < (AGAIN_TICKS if waiting else STEP_AGAIN_TICKS):
		return {}
	_heard = tick
	if _tries >= TRIES:
		if stepping:
			stepping = false
			return {}
		waiting = false
		lost = true
		_copying = false
		_drop_parts()
		_said = LOST
		return {}
	_tries += 1
	return {"t": "clip_get", "q": _asked} if _asked != 0 else {"t": "clip_get"}


## The line over the quickbar while pasting waits, "" when there is nothing to say.
func text(tick: int) -> String:
	if not (waiting or stepping):
		return ""
	if parts_all > 1:
		return "The copy is on its way: %d of %d parts · Right click: cancel" % [parts_in, parts_all]
	return "The copy is on its way · Right click: cancel" if tick - _begun >= SAY_TICKS else ""


## Why a copy came to nothing, once.
func said() -> String:
	var out := _said
	_said = ""
	return out
