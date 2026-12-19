extends SceneTree
## Belt v2's open edge runs on a full lane (--belt-v2-open-hold, task lt-v2hold), headless:
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_full_hold_test.gd
##
## A lane leading out of the square, full: items 64 apart standing in a queue at its end. The bridge's `ef` records of
## that lane showed short bursts (two closed runs of 17 units); then an OPEN record (distance -1: a run under way, how
## long it lasts not yet known) with no closing record for 24 ticks. Before, the open record let the front go at the
## belt's full speed until the closing record came, so the queue ran forward about 24 ticks of belt speed (the game's
## own flow was a burst) and the next read's whole-line correction found it ahead. With the switch on the open run is
## given what the lane's closed runs were typically (the median of its last 8): the queue goes about that far and
## stands, and the closing record, when it comes, still puts the engine where the closed run alone puts it.
## 1. Off (before): after 24 ticks the front item has left the lane and the queue moved over 100 units.
## 2. On: the queue moved no more than the lane's typical burst (+ one item), the front item still there.
## 3. On, a lane with no closed run yet: let go as before (nothing to go by).
## 4. On, the closing record after the engine ran past it: the engine ends where the closed run alone puts it.
## Skips (exit 0) without the native library. Exit 1 on a failure.

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")

const Y := 30720
const SPEED := 8

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_full_hold_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	for asy in ["off", "on"]:
		_open(asy, false)
		_open(asy, true)
		_no_history(asy)
		_late(asy)
	BeltV2.read_flags(PackedStringArray())
	print("belt_v2_full_hold_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_full_hold_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


static func lane(unit: int, line: int, i: int, y: int, nxt: int = 0) -> Array:
	var ex := (i + 1) * 256
	return [unit * 8 + line, 1, 256, SPEED, ex, y, ex - 128, y, ex - 255, y, 0, nxt]


static func flat(recs: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for r: Array in recs:
		for v in r:
			out.append(int(v))
	return out


static func sl(key: int, tick: int, items: Array) -> Array:
	var r := [key, tick, items.size()]
	for it: Array in items:
		r.append_array(it)
	return r


func _flags(asy: String, hold: bool) -> void:
	var a := PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=" + asy])
	a.append("--belt-v2-open-hold" if hold else "--belt-v2-open-hold=off")
	BeltV2.read_flags(a)


## Eight tiles east, the last leading out, 32 items 64 apart packed from its end (a full queue), on tick 100.
func _setup(unit0: int, yy: int) -> Array:
	var ad: RefCounted = BeltV2.new()
	var run: Array = []
	for i in 8:
		run.append(lane(unit0 + i, 1, i, yy, -1 if i == 7 else 0))
	var front := int(run[7][0])
	var sl_flat := PackedInt64Array()
	for i in 8:
		var items: Array = []
		for q in 4:
			items.append([unit0 * 100 + (7 - i) * 4 + q + 1, 7, q * 64, 1])
		sl_flat.append_array(PackedInt64Array(sl(int(run[7 - i][0]), 100, items)))
	ad.route([{"t": "bs", "k": 100, "lm": flat(run), "sl": sl_flat}])
	return [ad, front]


func _settle(ad: RefCounted, asy: String) -> void:
	if asy == "on":
		for _i in 4:
			ad.pump()
			ad.kick()
			ad.process(0)
			ad.eng.call("wait")
			ad.pump()
			ad.process(0)
			if ad._held.is_empty() and not bool(ad.eng.call("busy")):
				break


func _items(ad: RefCounted, key: int) -> Array:
	var have: PackedInt64Array = ad.eng.call("piece_items", key)
	var out: Array = []
	for q in range(0, have.size(), 4):
		out.append([int(have[q]), int(have[q + 3])])
	return out


func _ef(l: Array, k: int) -> Dictionary:
	return {"t": "ef", "k": k, "part": 1, "parts": 1, "l": l}


## The lane's two short closed runs (17 over 2 ticks, from 103 and 109), told at 112; then the open record of a run from 120.
func _history(ad: RefCounted, front: int, asy: String) -> void:
	ad.route([{"t": "bs", "k": 102}])
	_settle(ad, asy)
	ad.route_ef(_ef([front, 103, 17, 2, front, 109, 17, 2], 112))
	ad.route([{"t": "bs", "k": 114}])
	_settle(ad, asy)


func _open(asy: String, hold: bool) -> void:
	_flags(asy, true)
	var s := _setup(600, Y + (4096 if hold else 0))
	var ad: RefCounted = s[0]
	var front := int(s[1])
	_flags(asy, hold)
	_history(ad, front, asy)
	var before := _items(ad, front)
	ad.route_ef(_ef([front, 120, -1, 1], 120))
	ad.route([{"t": "bs", "k": 144}])
	_settle(ad, asy)
	var got := _items(ad, front)
	var tag := "open run (async %s, hold %s)" % [asy, hold]
	_check(before.size() > 0, "%s: a queue at the lane's end (%s)" % [tag, before])
	if got.is_empty() or before.is_empty():
		_check(false, "%s: the lane's items readable" % tag)
		return
	# the queue's advance: the first item still on the lane's end piece against where it was
	var left := 0
	for it: Array in before:
		if not _has(got, int(it[0])):
			left += 1
	var travel := 64 * left + (int(before[left][1]) - int(got[0][1])) if left < before.size() else 99999
	if hold:
		_check(travel <= 2 * 17 + 64, "%s: the queue went no further than the lane's typical burst (travel %d)" % [tag, travel])
		_check(left <= 1, "%s: at most one item left (%d)" % [tag, left])
	else:
		_check(travel > 100, "%s: before, the queue ran on at belt speed (travel %d)" % [tag, travel])
	_check(bool(ad.eng.call("ledger_ok")), "%s: ledger kept" % tag)


func _has(a: Array, uid: int) -> bool:
	for it: Array in a:
		if int(it[0]) == uid:
			return true
	return false


## A lane with no closed run yet: the open record lets it go (nothing to go by), with the switch on too.
func _no_history(asy: String) -> void:
	_flags(asy, true)
	var s := _setup(620, Y + 8192)
	var ad: RefCounted = s[0]
	var front := int(s[1])
	ad.route([{"t": "bs", "k": 102}])
	_settle(ad, asy)
	var before := _items(ad, front)
	ad.route_ef(_ef([front, 110, -1, 1], 110))
	ad.route([{"t": "bs", "k": 134}])
	_settle(ad, asy)
	var got := _items(ad, front)
	var tag := "open run, no history (async %s)" % asy
	_check(got.size() > 0 and before.size() > 0 and int(got[0][0]) != int(before[0][0]), "%s: let go, the front item left (%s)" % [tag, got.slice(0, 2)])


## The closing record after the engine ran past it: the engine ends where the closed run alone puts it (hold on).
func _late(asy: String) -> void:
	_flags(asy, true)
	var s := _setup(640, Y + 12288)
	var ad: RefCounted = s[0]
	var front := int(s[1])
	_history(ad, front, asy)
	ad.route_ef(_ef([front, 120, -1, 1], 120))
	ad.route([{"t": "bs", "k": 132}])
	_settle(ad, asy)
	ad.route_ef(_ef([front, 120, 24, 3], 133))
	ad.route([{"t": "bs", "k": 150}])
	_settle(ad, asy)
	var a := _items(ad, front)
	# the same lane with the closed record alone (no open record first)
	var s2 := _setup(660, Y + 16384)
	var ad2: RefCounted = s2[0]
	var front2 := int(s2[1])
	_history(ad2, front2, asy)
	ad2.route_ef(_ef([front2, 120, 24, 3], 133))
	ad2.route([{"t": "bs", "k": 150}])
	_settle(ad2, asy)
	var b := _items(ad2, front2)
	var tag := "closing record after the open run (async %s)" % asy
	_check(a.size() == b.size() and a.size() > 0, "%s: both lanes the same length (%d, %d)" % [tag, a.size(), b.size()])
	var same := a.size() == b.size()
	for i in mini(a.size(), b.size()):
		if int(a[i][1]) != int(b[i][1]):
			same = false
	_check(same, "%s: the same places as the closed run alone (%s vs %s)" % [tag, a.slice(0, 2), b.slice(0, 2)])
