extends SceneTree
## Belt v2 and the player's own actions (v2-own-actions), headless, on made-up `bs` updates through the adapter
## (belt_v2_adapter.gd) and the Lines engine (BeltLinesNative):
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_own_actions_test.gd
##
## 1. F (`pku`) with --belt-v2-pick-now=on: the item taken is off the engine's line from the tick after the one v2 draws
##    (the drawing follows the engine's history, so it leaves the belt as it starts flying), and the game's own tick's
##    take is made too; off (before): it is on the line till the game's tick, which the drawn clock reaches 0.5-1 s later.
## 2. Z with --belt-v2-drop-now=on: the stand-in is on the line from the tick it was put on (the flight's landing in v2's
##    drawn ticks), the bridge's put names it the game's item on the put's tick (one item, the game's id, no stand-in
##    left); off: nothing on the line before the bridge's put.
## 3. A stand-in no put names is taken off after DROP_STANDIN_MSEC.
## 4. With the worker on (--belt-v2-async=on, the default), the same as 1 and 2.
## Skips (exit 0) without the native library. Exit 1 at any failure.

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")

const Y := 20820
const SPEED := 8
const ITEM := 7

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_own_actions_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	for async_on in [false, true]:
		_pick(async_on, true)
		_pick(async_on, false)
		_drop(async_on, true)
		_drop(async_on, false)
	_expire()
	BeltV2.read_flags(PackedStringArray())
	print("belt_v2_own_actions_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_own_actions_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


func _flags(async_on: bool, extra: Array) -> void:
	var a := PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=" + ("on" if async_on else "off")])
	for e: String in extra:
		a.append(e)
	BeltV2.read_flags(a)


## A ring of four east-going lanes (1,024 long, one lap 128 ticks) with three items on its first lane at tick 100, the
## engine stepped to tick 200: [adapter, first lane's key, the items' uids].
func _ring(u0: int) -> Array:
	var ad: RefCounted = BeltV2.new()
	var lm := PackedInt64Array()
	var slf := PackedInt64Array()
	var y := Y + u0
	for i in 4:
		var key := (u0 + i) * 8 + 1
		var nxt := (u0 + ((i + 1) % 4)) * 8 + 1
		var ex := (i + 1) * 256
		lm.append_array(PackedInt64Array([key, 1, 256, SPEED, ex, y, ex - 128, y, ex - 255, y, 0, nxt]))
	var uids := [u0 * 10 + 1, u0 * 10 + 2, u0 * 10 + 3]
	slf.append_array(PackedInt64Array([u0 * 8 + 1, 100, 3, uids[0], ITEM, 16, 1, uids[1], ITEM, 96, 1, uids[2], ITEM, 176, 1]))
	ad.route([{"t": "bs", "k": 100, "lm": lm, "sl": slf, "fx": 512, "fy": y, "fr": 64}])
	_settle(ad)
	ad.route([{"t": "bs", "k": 200}])
	_settle(ad)
	return [ad, u0 * 8 + 1, uids]


func _settle(ad: RefCounted) -> void:
	ad.kick()
	ad.wait_worker()
	ad.process(0)
	ad.wait_worker()
	ad.process(0)
	ad.wait_worker()


## Whether `uid` is on any of the ring's lines at the end of `tick` (held in the engine's window).
func _on_at(ad: RefCounted, key: int, uid: int, tick: int) -> bool:
	var li := int(ad.eng.call("line_of", key))
	return int(ad.eng.call("place_at", li, uid, tick)) >= 0


func _pick(async_on: bool, on: bool) -> void:
	_flags(async_on, ["--belt-v2-pick-now=" + ("on" if on else "off")])
	var su := _ring(1000 + (10 if async_on else 0) + (0 if on else 5))
	var ad: RefCounted = su[0]
	var key: int = su[1]
	var uid: int = su[2][1]
	var tag := "pick async=%s pick-now=%s" % [async_on, on]
	_check(_on_at(ad, key, uid, 180), tag + ": the item is on the ring at 180 before F")
	# F took it on the game's tick 210 (ahead of the engine's 200); v2 draws 176.4 now
	var n := int(ad.route_pku({"t": "pku", "k": 210, "l": [[0, 0, 0, 0, key, uid, 0, ITEM]]}, 176.4))
	_settle(ad)
	_check(n == 1, tag + ": route_pku took 1 (%d)" % n)
	if on:
		_check(not _on_at(ad, key, uid, 178), tag + ": off the line from the tick after the drawn one (178)")
		_check(_on_at(ad, key, uid, 176), tag + ": still on the line at the drawn tick 176 (nothing taken back further)")
		_check(int(ad.counters["pku_now"]) == 1, tag + ": counted pku_now (%d)" % int(ad.counters["pku_now"]))
	else:
		_check(_on_at(ad, key, uid, 199), tag + ": before, still on the line at 199 (taken only on the game's tick)")
	ad.route([{"t": "bs", "k": 220}])
	_settle(ad)
	_check(int(ad.eng.call("find_uid", uid)) < 0, tag + ": gone after the game's tick")
	_check(int(ad.eng.call("find_uid", su[2][0])) >= 0 and int(ad.eng.call("find_uid", su[2][2])) >= 0,
		tag + ": the other two items stay")


func _drop(async_on: bool, on: bool) -> void:
	_flags(async_on, ["--belt-v2-drop-now=" + ("on" if on else "off")])
	var su := _ring(2000 + (10 if async_on else 0) + (0 if on else 5))
	var ad: RefCounted = su[0]
	var key: int = su[1]
	var tag := "drop async=%s drop-now=%s" % [async_on, on]
	var ours := 0
	if on:
		# the drop's flight lands as v2 draws tick 205: the stand-in goes in on 205 at place 136 (the lane's middle)
		ours = int(ad.drop_standin(ITEM, key, 136.0, 205))
		_check(ours != 0, tag + ": a stand-in made")
	ad.route([{"t": "bs", "k": 206}])
	_settle(ad)
	if on:
		_check(_on_at(ad, key, ours, 205), tag + ": the stand-in on the line from its tick 205")
	var before := int((ad.eng.call("piece_items", key) as PackedInt64Array).size())
	# the bridge's put: the game put item 9001 on tick 207 at 120 (where the stand-in is by then: 136 - 2 x 8)
	var game_uid := 9001 + (10 if async_on else 0) + (0 if on else 5)
	ad.route_ie({"t": "ie", "l": [6, 0, 207, key, 120, game_uid, ITEM, 1, 0]})
	ad.route([{"t": "bs", "k": 212}])
	_settle(ad)
	_check(int(ad.eng.call("find_uid", game_uid)) >= 0, tag + ": the game's item on the line after its put")
	if on:
		_check(int(ad.eng.call("find_uid", ours)) < 0, tag + ": no stand-in left once named")
		_check(int(ad.counters["drop_named"]) == 1, tag + ": named once (%d)" % int(ad.counters["drop_named"]))
		var have: PackedInt64Array = ad.eng.call("piece_items", key)
		var n_now := 0
		for k in range(0, have.size(), 4):
			n_now += 1 if int(have[k]) == game_uid else 0
		_check(n_now == 1 or int(ad.eng.call("find_uid", game_uid)) >= 0, tag + ": one game item (%s)" % have)
		_check(ad.drop_standins.is_empty(), tag + ": nothing waiting")
	else:
		_check(before >= 0 and not _on_at(ad, key, game_uid, 206), tag + ": before, nothing on the line before the put's tick")


func _expire() -> void:
	_flags(false, ["--belt-v2-drop-now=on"])
	var su := _ring(3000)
	var ad: RefCounted = su[0]
	var key: int = su[1]
	var ours := int(ad.drop_standin(ITEM, key, 136.0, 203))
	ad.route([{"t": "bs", "k": 206}])
	_settle(ad)
	_check(int(ad.eng.call("find_uid", ours)) >= 0, "expire: the stand-in is on the line")
	var early_gone := int(ad.expire_standins(Time.get_ticks_msec() + BeltV2.DROP_STANDIN_MSEC + 10))
	_check(early_gone == 0, "expire: 1/60x slow-speed tick guard keeps stand-in while <= 60 ticks (%d)" % early_gone)
	ad.route([{"t": "bs", "k": 265}])
	_settle(ad)
	var gone := int(ad.expire_standins(Time.get_ticks_msec() + BeltV2.DROP_STANDIN_MSEC + 10))
	ad.route([{"t": "bs", "k": 270}])
	_settle(ad)
	_check(gone == 1, "expire: one stand-in taken off (%d)" % gone)
	_check(int(ad.eng.call("find_uid", ours)) < 0, "expire: no put named it: gone from the line")
