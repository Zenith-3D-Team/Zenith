extends RefCounted
## Inserter picks one at a time (fix/inserter-pick-one): an `ie` message's picked records split into one record a pick.
##
## In Factorio a hand with a stack bonus waiting at a belt picks one item or stack a tick as each reaches it, chasing
## them along the belt (measured on Factorio 2.1, docs/BELT-DETERMINISM.md section 14: a hand of 4 on stacks of 4
## takes one stack a pick; a bulk hand of 12 three stacks on three consecutive ticks). The bridge (inserters.lua)
## checks a hand that waits at a belt every 2 ticks (O.chase), so a picked record can carry two picks: its count
## rose by two stacks since the check before, its tick the check's, `c` = 1 (it may be a tick late). Every consumer
## (inserter_arms.gd's held item and count, belt_items.gd's v1 take_at, belt_v2_adapter.gd's hand takes) then took
## both stacks off the belt on one tick and the hand's count jumped by both.
##
## Here, before any of them sees the message, such a record becomes one record a pick: as many picks as the rise
## holds of this inserter's usual pick (the rise its records showed most often: a stack of 4 for a bulk hand on stacks
## of 4, 1 on single items; `c` 0 can't be trusted to mean one pick: the station H run had 28 records of two stacks
## with `c` 0), at most one a tick within the ticks the record may be late by (and after the hand's record before),
## the last on the record's tick, the ones before a tick apart, the rise shared evenly, each with the count after it.
## A rise of one pick told maybe late goes a tick back. A record whose window is one tick goes on as it came. Records
## come again in the next messages (each is sent in n of them): a record split once gives the same records each time.
## Picked off a belt only in the sense the bridge's record says: no belt read is used here (the belt simulations
## take each record's items by their own rules: v1 the stacks nearest the hand, v2 the hindmost).
##
## --inserter-pick=one (the default) | old: `old` passes `ie` through as before. `one` was off by default after the first
## station H window run (the drawn hand counts matched the game no better with `one` than with `old`: the bridge's
## 2-tick check leaves which tick each pick was on unknown, so the split guesses it); the owner made it the default
## anyway (no bridge change: the client guesses the per-tick picks); docs/SWITCHES.md.

const Switches := preload("res://scripts/switches.gd")

const EV_PICKED := 1
const EV_GONE := 5
const EV_PLACED := 6
const WIDTH := 9
## Ticks a split record is remembered (it is sent again in the next n messages, n a few ticks).
const KEEP_TICKS := 600

static var enabled := true

## unit -> [tick, count] of its newest record with a count (kinds 1-4).
var _last := {}
## unit -> {rise: how often} of its picked records' rises (its usual pick: _pick_size).
var _size := {}
## "unit:tick:count" -> the rows a picked record became (each WIDTH numbers).
var _done := {}
var _newest := 0
## Counters: records split, picks made of them (tests, the log).
var split := 0
var picks := 0
## Single picks told late, put a tick back.
var back := 0


static func read_flags() -> void:
	enabled = Switches.value("--inserter-pick", "one") != "old"


func reset() -> void:
	_last.clear()
	_size.clear()
	_done.clear()
	_newest = 0


## The message with its picked records one a pick (a plain list, `z` 0); the message itself when nothing changed.
func expand(msg: Dictionary) -> Dictionary:
	if not enabled:
		return msg
	var list: Variant = msg.get("l")
	if not (list is Array):
		return msg
	var a: Array = list
	var deltas := int(msg.get("z", 0)) == 1
	var v := PackedInt64Array()
	v.resize(WIDTH)
	v.fill(0)
	var out: Array = []
	var changed := false
	var i := 0
	while i + WIDTH - 1 < a.size():
		for j in WIDTH:
			v[j] = v[j] + int(a[i + j]) if deltas else int(a[i + j])
		i += WIDTH
		var rows := _record(v)
		if rows != v:
			changed = true
		for x in rows:
			out.append(x)
	if not changed and not deltas:
		return msg
	var m := msg.duplicate()
	m["l"] = out
	m["z"] = 0
	return m


## One record (kind, unit, tick, a, b, c, hand x, hand y, belt): its rows out (itself, or the picks it held).
func _record(v: PackedInt64Array) -> PackedInt64Array:
	var kind := v[0]
	var unit := v[1]
	var t := v[2]
	if t > _newest:
		_newest = t
		if _done.size() > 2048:
			_prune()
	if kind == EV_GONE:
		_last.erase(unit)
		_size.erase(unit)
		return v.duplicate()
	if kind < EV_PICKED or kind > 4 or unit == 0:
		return v.duplicate()
	if kind != EV_PICKED:
		_note(unit, t, v[3])
		return v.duplicate()
	var key := "%d:%d:%d" % [unit, t, v[3]]
	if _done.has(key):
		return _done[key][1]
	var rows := _split(v)
	_done[key] = [t, rows]
	_note(unit, t, v[3])
	return rows


func _note(unit: int, t: int, count: int) -> void:
	var was: Variant = _last.get(unit)
	if was == null or t >= int(was[0]):
		_last[unit] = [t, count]


func _split(v: PackedInt64Array) -> PackedInt64Array:
	var unit := v[1]
	var t := v[2]
	var count := v[3]
	var unc := maxi(0, v[5])
	var was: Variant = _last.get(unit)
	if was == null or int(was[0]) >= t or int(was[1]) >= count:
		return v.duplicate()
	var rise := count - int(was[1])
	# (the ticks the picks can lie on: at most one a tick, after the hand's record before, within what the record
	# may be late by)
	var window := mini(unc + 1, t - int(was[0]))
	var size := _pick_size(unit)
	_count_rise(unit, rise)
	var n := 1
	if window > 1 and size > 0:
		n = mini(window, maxi(1, roundi(float(rise) / float(size))))
	var out := PackedInt64Array()
	if n <= 1:
		var row := v.duplicate()
		if window > 1:
			# (one pick told late: a tick before the record, where the game's pick most often is: measured in the
			# station H window run, a record with c 1 was a tick late 443 times of 742)
			row[2] = t - 1
			row[5] = unc - 1
			back += 1
		return row
	split += 1
	picks += n
	var base := int(was[1])
	for p in n:
		var row := v.duplicate()
		row[2] = t - (n - 1 - p)
		row[3] = base + (rise * (p + 1)) / n
		row[5] = maxi(0, unc - (n - 1))
		out.append_array(row)
	return out


## The inserter's usual pick: the rise its picked records showed most often (a merged record is rarer than a plain
## one); 0 before any.
func _pick_size(unit: int) -> int:
	var h: Dictionary = _size.get(unit, {})
	var best := 0
	var best_n := 0
	for r: int in h:
		var c := int(h[r])
		if c > best_n or (c == best_n and r < best):
			best = r
			best_n = c
	return best


func _count_rise(unit: int, rise: int) -> void:
	var h: Dictionary = _size.get(unit, {})
	h[rise] = int(h.get(rise, 0)) + 1
	if int(h[rise]) > 64:
		for r: int in h.keys():
			h[r] = int(h[r]) / 2
	_size[unit] = h


func _prune() -> void:
	var keep := {}
	for k: String in _done:
		if int(_done[k][0]) >= _newest - KEEP_TICKS:
			keep[k] = _done[k]
	_done = keep
