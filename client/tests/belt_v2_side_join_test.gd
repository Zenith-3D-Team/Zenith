extends SceneTree
## Side belts onto plain belts, through the v2 adapter with made-up updates.
## --belt-v2-side-back: the client let an item onto the main belt, then the game's read says that it still stands on the
## side belt. It has to be there once, whichever of the two belts' reads comes first, on both lanes, onto an empty and a
## full belt, also with a belt mined between the two reads. Items are counted in each.
## --belt-v2-side-step: where an item lands on a belt of another speed (docs/BELT-RULES.md section 5, measured).
## Each case also with the switch off: what it repairs has to show there.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_side_join_test.gd   (exit 1 on failure)

const NativeLibrary := preload("res://scripts/native_library.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const Ug := preload("res://tests/belt_v2_ug_join_test.gd")

const T0 := 100
const SIDE := 50
const MAIN := 41  # the belt it feeds: the second of four

var fails := 0
var checks := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_side_join_test: SKIP (no native library)")
		quit(0)
		return
	if not ClassDB.instantiate("BeltLinesNative").has_method("set_side_back"):
		_check(false, "the library has no set_side_back: rebuild belt_sim")
	else:
		_switches()
		_late()
		_mined()
		_steps()
	BeltV2.read_flags(PackedStringArray())
	BeltV2.new()  # (the engine's switches are shared: back to the defaults)
	print("belt_v2_side_join_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_side_join_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


func _switches() -> void:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2"]))
	_check(not BeltV2.side_back and not BeltV2.side_step, "both off by default")
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-side-back=on", "--belt-v2-side-step=on"]))
	_check(BeltV2.side_back and BeltV2.side_step, "=on read")


## Four belts going east; the side belt ends at the second's north side.
static func lanes_of(side: int, main: int) -> Array:
	var out: Array = Ug.side_lanes(SIDE, 1, side)
	for line in [1, 2]:
		var y: int = Ug.Y + (-60 if line == 1 else 60)
		for u in 4:
			out.append(Ug.rec(Ug.k(40 + u, line), 1, 256, main, Vector2i(u * 256, y), Vector2i(u * 256 + 256, y),
					Ug.k(41 + u, line) if u < 3 else 0))
	return out


func _start(sw: Array, lanes: Array, items: Dictionary) -> RefCounted:
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off", "--belt-v2-async=off"] + sw))
	var ad: RefCounted = BeltV2.new()
	ad.route([{"t": "bs", "k": T0, "lm": Ug.flat(lanes), "sl": Ug.reads(Ug.keys(lanes), items, T0)}])
	return ad


## {unique id: [[lane key, place], ...]}
func _items(ad: RefCounted, what: String) -> Dictionary:
	var v: PackedInt64Array = ad.eng.call("items")
	var out := {}
	for i in range(0, v.size(), 5):
		if not out.has(v[i]):
			out[v[i]] = []
		(out[v[i]] as Array).append([v[i + 1], v[i + 2]])
	_check(bool(ad.eng.call("ledger_ok")) and bool(ad.eng.call("check_blocks")), "%s: ledger and blocks" % what)
	return out


static func count(now: Dictionary) -> int:
	var n := 0
	for u: int in now:
		n += (now[u] as Array).size()
	return n


## The main lane full and standing, every item with its own id. Without `but`: one the client doesn't know of, at the side
## lane's way in, so that it lets the side item in there.
static func full_main(but: int) -> Dictionary:
	var out := {}
	for i in 16:
		var key := Ug.k(43 - i / 4, 1)
		if not out.has(key):
			out[key] = []
		if 100 + i != but:
			(out[key] as Array).append([100 + i, i % 4 * 64])
	return out


func _late() -> void:
	var lanes := lanes_of(8, 8)
	var main := Ug.k(MAIN, 1)
	for line in [2, 1]:
		var side := Ug.k(SIDE, line)
		for full: bool in [false, true]:
			var game := full_main(-1) if full else {}
			var known := full_main(111 if line == 2 else 109) if full else {}
			game[side] = [[1, 0], [2, 64]]
			known[side] = game[side]
			var before := 2 + (15 if full else 0)
			var after := 2 + (16 if full else 0)
			for order in ["side, main", "main, side", "side, a tick later main", "main, a tick later side"]:
				for on: bool in [true, false]:
					var what := "late read, lane %d, %s belt, %s, %s" % [line, "full" if full else "empty", order, "on" if on else "off"]
					var ad := _start(["--belt-v2-side-back=on"] if on else [], lanes, known)
					ad.route([{"t": "bs", "k": 104}])
					var now := _items(ad, what)
					_check(count(now) == before and int(now[1][0][0]) != side, "%s: the client let it in: %s" % [what, now.get(1)])
					# (a belt's read comes with the one behind it: an item may have run on from there)
					var mains := [main, Ug.k(MAIN - 1, 1)]
					var first: Array = [side] if order.begins_with("side") else mains
					var second: Array = mains if order.begins_with("side") else [side]
					if order.contains("later"):
						ad.route([{"t": "bs", "k": 105, "sl": Ug.reads(first, game, 105)}])
						ad.route([{"t": "bs", "k": 106, "sl": Ug.reads(second, game, 106)}])
						if second[0] == main:
							# (the game's word of tick 105 is older than this one, which only says that it isn't on the main belt)
							ad.route([{"t": "bs", "k": 107, "sl": Ug.reads([side], game, 107)}])
					else:
						ad.route([{"t": "bs", "k": 105, "sl": Ug.reads(first + second, game, 105)}])
					now = _items(ad, what)
					var there: bool = now.get(1) == [[side, 0]] and now.get(2) == [[side, 64]] and count(now) == after and now.size() == after
					if on:
						_check(there, "%s: once, where the game says, %d of %d items: %s, %s" % [what, count(now), after, now.get(1), now.get(2)])
					elif order == "side, main":
						_check(not now.has(1) and count(now) == after - 1, "%s: as before, it is lost: %d of %d" % [what, count(now), after])


func _mined() -> void:
	var lanes := lanes_of(8, 8)
	for line in [2, 1]:
		var side := Ug.k(SIDE, line)
		var main_gone := PackedInt64Array([Ug.k(MAIN, 1), Ug.k(MAIN, 2)])
		var side_gone := PackedInt64Array([Ug.k(SIDE, 1), Ug.k(SIDE, 2)])
		var game := {side: [[1, 0], [2, 64]], Ug.k(43, 1): [[9, 0]]}
		var ad := _start(["--belt-v2-side-back=on"], lanes, game)
		var what := "lane %d, the main belt mined after the side belt's read" % line
		ad.route([{"t": "bs", "k": 104}])
		ad.route([{"t": "bs", "k": 105, "sl": Ug.reads([side], game, 105)}])
		ad.route([{"t": "bs", "k": 106, "dl": main_gone}])
		ad.route([{"t": "bs", "k": 140}])
		var now := _items(ad, what)
		# (on 106 the first went in again by the rule, before the client knew of the mining: the game's next read has it)
		ad.route([{"t": "bs", "k": 141, "sl": Ug.reads([side], game, 141)}])
		now = _items(ad, what)
		_check(now == {1: [[side, 0]], 2: [[side, 64]], 9: [[Ug.k(43, 1), 0]]}, "%s: %s" % [what, now])
		what = "lane %d, the side belt mined after its read" % line
		ad = _start(["--belt-v2-side-back=on"], lanes, game)
		ad.route([{"t": "bs", "k": 104}])
		ad.route([{"t": "bs", "k": 105, "sl": Ug.reads([side], game, 105), "dl": side_gone}])
		ad.route([{"t": "bs", "k": 106, "sl": Ug.reads([Ug.k(MAIN, 1)], game, 106)}])
		now = _items(ad, what)
		_check(now == {9: [[Ug.k(43, 1), 0]]}, "%s: its two went with it, none is left on the main belt: %s" % [what, now])
		what = "lane %d, the side belt mined after the main belt's read" % line
		ad = _start(["--belt-v2-side-back=on"], lanes, game)
		ad.route([{"t": "bs", "k": 104}])
		ad.route([{"t": "bs", "k": 105, "sl": Ug.reads([Ug.k(MAIN, 1)], game, 105)}])
		ad.route([{"t": "bs", "k": 106, "dl": side_gone}])
		now = _items(ad, what)
		_check(count(now) == now.size() and now.has(9) and not now.has(2), "%s: none twice: %s" % [what, now])


## [side line, side speed, main speed, the item's place, a main item's place (before its step) or -1, lands with the switch (-1: waits), without]
func _steps() -> void:
	var cases: Array = [
		[2, 8, 8, 0, -1, 180, 180],
		[1, 8, 8, 0, -1, 59, 59],
		[2, 24, 16, 8, -1, 178, 172],
		[1, 24, 16, 8, -1, 57, 51],
		[2, 24, 32, 8, -1, 167, 164],
		[1, 24, 32, 8, -1, 46, 43],
		[2, 32, 8, 0, -1, 180, 156],
		[1, 32, 8, 0, -1, 59, 35],
		[2, 8, 32, 0, -1, 156, 156],
		[2, 8, 32, 6, -1, 180, 162],
		[2, 32, 24, 31, -1, 164, 187],  # what is left rounds to nothing: a whole step
		[2, 24, 16, 8, 180, 228, 228],  # 64 behind one in the way
		[2, 8, 8, 0, 196, -1, 180],  # one exactly level with the lane after its step: it waits
		[2, 8, 8, 0, 197, 180, 180],  # one unit behind: not in the way
		[1, 8, 8, 0, 75, -1, 59],
	]
	for c: Array in cases:
		for on: bool in [true, false]:
			var side := Ug.k(SIDE, int(c[0]))
			var items := {side: [[1, int(c[3])]]}
			if int(c[4]) >= 0:
				items[Ug.k(MAIN, 1)] = [[2, int(c[4])]]
			var what := "step %s, %s" % [c.slice(0, 5), "on" if on else "off"]
			var ad := _start(["--belt-v2-side-step=on"] if on else [], lanes_of(int(c[1]), int(c[2])), items)
			ad.route([{"t": "bs", "k": T0 + 1}])
			var now := _items(ad, what)
			var want: int = c[5] if on else c[6]
			_check(now.get(1) == ([[Ug.k(MAIN, 1), want]] if want >= 0 else [[side, 0]]), "%s: at %s, want %d" % [what, now.get(1), want])
			_check(count(now) == items.size(), "%s: %d items" % [what, count(now)])
