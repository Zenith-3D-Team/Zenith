extends SceneTree
## Belt playback (--belt-v2-playback, group belt-playback): the items drawn between recorded readings, headless, through
## the real drawing (belt_lines_draw.gd, BeltLinesDrawNative.frame):
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_playback_test.gd -- [<fixture folder>
##       <sampled file> <every-tick file>] [--ticks=600|all] [--step=5] [--v2] [--hash]
##
## 1. A made-up file (always): an item going along two lanes, one leaving, one arriving, one under the ground, and a
##    reading the client was not given yet: held at the one before and counted.
## 2. A belt truth fixture (skipped without it or its files, tools/belt_playback_make.py): its bridge stream through Belt
##    v2's adapter, the drawn clock margin ticks behind the newest update, and at every --step'th tick truth_points()
##    against the game's own recorded items: within 0.15 tile and of the same kind, missing, extra. The every-tick file
##    must be the recording itself. --v2 also scores Belt v2's own items the same way (no pass mark).
## --live=<file>: --belt-playback=live over a folder whose stream has the bridge's `pb` (a real headless Factorio's, or
##    tools/belt_playback_pb.py's), and Belt v2 alone beside it, the drawn clock margin ticks behind the last datagram's: what each drew at every tick (uid, kind, x, z, who, lane, place; and the lanes covered) written to
##    the file, to be scored item by item outside. --lose=<percent> of the `pb` messages don't come;
##    --from=<ticks>: drawn from that far into the recording. --live-step=<ticks>: a frame that often (0.4: 150 a
##    second) and every one written, its tick in thousandths; without it one is written a tick, as before.
## --hash: only Belt v2, no playback: a hash of its tables and buffers over the frames, to compare two builds.

const NativeLibrary := preload("res://scripts/native_library.gd")
const WireDecode := preload("res://scripts/net/wire_decode.gd")
const MessageDecode := preload("res://scripts/net/message_decode.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltLinesDraw := preload("res://scripts/world/belt_lines_draw.gd")
const BeltPlayback := preload("res://scripts/net/belt_playback.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
var margin := 12  # ; --margin=<ticks>
const INSET := 0.234  # Factorio's own lane offset: v2's shapes are then the recorded paths
const NEAR := 38.4  # 0.15 tile in 1/256
const EVERYWHERE: Array[float] = [-1.0e6, -1.0e6, 1.0e6, 1.0e6]

var fails := 0
var ad: RefCounted = null
var draws := {}  # name -> BeltLinesDraw
var scores := {}  # name -> {"game", "near", "missing", "extra", "worst"}
var made_at := -1  # the adapter's generation the drawings are attached at
var truth := {}  # tick -> its line (JSON text)
var lane_pts := {}  # recorded lane -> [length in 1/256, points]
var state := {}  # recorded lane -> PackedInt64Array [uid, place, ...]
var state_at := -1
var kind_of := {}  # uid -> item kind
var next_draw := -1
var truth_first := -1
var last_tick := -1
var step := 5
var hashing := false
var hash_text := ""
var live_out: FileAccess = null  # --live
var live_every := 1  # --live-every: of the whole ticks drawn, every n-th written
var v2_flags := PackedStringArray()  # --belt-v2-*: Belt v2's own switches, tried on a recording
var live_pb: RefCounted = null
var live_lose := 0.0
var live_from := 0
var live_step := 0  # thousandths of a tick (0: whole ticks)
var live_frames := 0  # drawn with it
var live_stats := {}
var live_rect := PackedFloat64Array()  # (the recorded lanes, a tile round them: only what is drawn there is written)
var types := ["bs", "ie", "pku"]
var rng := RandomNumberGenerator.new()


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesDrawNative"):
		print("belt_v2_playback_test: SKIP (no native library)")
		quit(0)
		return
	var files := PackedStringArray()
	var ticks := 600
	var with_v2 := false
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--ticks="):
			ticks = a.get_slice("=", 1).to_int() if a != "--ticks=all" else 1 << 30
		elif a.begins_with("--step="):
			step = maxi(1, a.get_slice("=", 1).to_int())
		elif a == "--v2":
			with_v2 = true
		elif a == "--hash":
			hashing = true
		elif a.begins_with("--live="):
			live_out = FileAccess.open(a.get_slice("=", 1), FileAccess.WRITE)
			types = ["bs", "ie", "pku", "ef", "pb", "welcome"]
		elif a.begins_with("--margin="):
			margin = a.get_slice("=", 1).to_int()
		elif a.begins_with("--live-every="):
			live_every = maxi(1, a.get_slice("=", 1).to_int())
		elif a.begins_with("--from="):
			live_from = a.get_slice("=", 1).to_int()
		elif a.begins_with("--live-step="):
			live_step = maxi(10, roundi(a.get_slice("=", 1).to_float() * 1000.0))
		elif a.begins_with("--lose="):
			live_lose = a.get_slice("=", 1).to_float() / 100.0
		elif a.begins_with("--belt-v2-"):
			v2_flags.append(a)
		else:
			files.append(a)
	if not hashing and live_out == null:
		_made_up()
	if files.is_empty() or not FileAccess.file_exists(files[0].path_join("stream.bin")):
		print("belt_v2_playback_test: SKIP the fixture (none at %s)" % [files])
	elif not hashing and live_out == null and (files.size() < 3 or not FileAccess.file_exists(files[1]) or not FileAccess.file_exists(files[2])):
		print("belt_v2_playback_test: SKIP the fixture (no files: python tools/belt_playback_make.py %s --every 6, and 1)" % files[0].get_file())
	else:
		_fixture(files, ticks, with_v2)
	print("belt_v2_playback_test: %s" % ("OK" if fails == 0 else "%d FAILED" % fails))
	quit(0 if fails == 0 else 1)


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("  %s %s" % ["ok  " if ok else "FAIL", what])


# --- 1. a made-up file -------------------------------------------------------------------------------------

## Two lanes along x (0: x 1..2 tiles, its front at 1; 1: x 0..1, which 0 runs into) and one under the ground, read at
## ticks 100, 106 and 112. Item 0 goes 128 along 0 into 1; 1 leaves after 100; 2 arrives at 106; 3 is under the ground.
func _made_up() -> void:
	var w := PackedInt32Array([0x3150425A, 1, 6, 3, 1, 4, 3, 0])
	for l: Array in [[80, 256, 0], [88, 0, 0], [96, 512, 1]]:
		w.append_array(PackedInt32Array([l[0], 0, 256, l[2], 2, l[1], 128, int(l[1]) + 256, 128]))
	w.append_array(PackedInt32Array([0, 1, 2, 0, 1]))
	for i in 4:
		w.append_array(PackedInt32Array([1000 + i, 0, 7, 1]))
	w.append_array(PackedInt32Array([100, 10, 0, 2, 0, 64, 1, 128, 2, 1, 3, 0]))
	w.append_array(PackedInt32Array([106, 8, 0, 1, 2, 10, 1, 1, 0, 192]))
	w.append_array(PackedInt32Array([112, 3, 1, -1, -64]))
	var path := OS.get_user_data_dir().path_join("belt_v2_playback_test_%d.zbp" % OS.get_process_id())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(w.to_byte_array().compress(FileAccess.COMPRESSION_GZIP))
	f.close()
	var eng: RefCounted = ClassDB.instantiate("BeltLinesNative")
	eng.call("build", PackedInt64Array([8, 256, 8, -1, 0, 0]), PackedInt64Array(), 130)
	var d := _new_draw(path)
	DirAccess.remove_absolute(path)
	d.call("attach", eng)
	_check(bool(d.get("playback")) and str(d.get("mode")) == "cpu", "a playback file is taken, on the CPU path")
	d.set("mode", "gpu")
	_check(str(d.get("mode")) == "cpu", "the GPU path stays off while it plays")
	d.set("playback_reached", 112)
	_check(_xs(d, 100.0) == [320, 384], "at the first reading: both items where they were read, none under the ground")
	_check(_xs(d, 101.5) == [288, 384], "between: a quarter of its 128 on, the one leaving waits")
	_check(_xs(d, 104.5) == [224, 384], "over the lanes' join")
	_check(_xs(d, 106.0) == [192, 266], "at the second: the one gone is gone, the new one is there")
	_check(_xs(d, 109.0) == [160, 266], "the next stretch (every item moved on alike)")
	d.set("playback_reached", 111)
	_check(_xs(d, 109.0) == [192, 266], "a reading not come yet isn't used: the one before, standing")
	d.set("playback_reached", 105)
	_check(_xs(d, 101.5) == [320, 384], "back to the start of the recording, its second reading not come")
	var st: Dictionary = (d.get("native") as RefCounted).call("playback_stats")
	_check(int(st["violations"]) == 2, "both counted (%s)" % st["violations"])
	_check(int(st["lanes_recorded"]) == 2, "the lanes v2 lacks counted (%s)" % st["lanes_recorded"])
	_xs(d, 113.0)
	st = (d.get("native") as RefCounted).call("playback_stats")
	_check(int(st["v2_frames"]) == 1, "past the recording: v2's own frame")
	d.free()


func _new_draw(playback_file: String) -> Node:
	var d: Node = BeltLinesDraw.new()
	d.set("mode", "cpu")
	if playback_file != "":
		d.call("_load_playback", playback_file)
	root.add_child(d)
	return d


## The x of every item drawn at t, in 1/256 tile, sorted.
func _xs(d: Node, t: float) -> Array:
	d.call("frame", PackedInt64Array(), t, null)
	var out: Array = []
	for e: Array in d.call("truth_points", PackedFloat32Array(EVERYWHERE)):
		var p: PackedInt32Array = e[1]
		for i in range(0, p.size(), 2):
			out.append(p[i])
	out.sort()
	return out


# --- 2. a fixture ------------------------------------------------------------------------------------------

func _fixture(files: PackedStringArray, ticks: int, with_v2: bool) -> void:
	# (--hash and --live: the engine on this thread, or its worker's timing gives another result every run)
	var steady := hashing or live_out != null
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off"] + (["--belt-v2-async=off"] if steady else [])) + v2_flags)
	ad = BeltV2.new()
	ad.meta_sink = Callable(self, "_push_meta")
	if hashing:
		draws = {"v2": _new_draw("")}
		(draws["v2"].get("native") as RefCounted).call("set_threads", false)  # (nor its frame's pool)
		draws["v2"].set("post_budget_us", 0)  # (nor a kind's lift read a frame later when the PC is busy)
	elif live_out != null:
		live_pb = BeltPlayback.new()
		for n: String in ["live", "v2"]:  # (v2 with readings that never come: its own frames, traced)
			draws[n] = _new_draw("")
			draws[n].call("play_live", live_pb.get("source") if n == "live" else ClassDB.instantiate("BeltPlaybackLive"))
			var native := draws[n].get("native") as RefCounted
			native.call("set_live_trace", true)
			native.call("set_threads", false)
			draws[n].set("post_budget_us", 0)
	else:
		draws = {"playback": _new_draw(files[1]), "game": _new_draw(files[2])}
		if with_v2:
			draws["v2"] = _new_draw("")
	for n: String in draws:
		scores[n] = {"game": 0, "near": 0, "missing": 0, "extra": 0, "worst": 0.0, "ticks": 0}
	if live_out != null:
		var meta: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(files[0].path_join("bt_save_lanes.json")))
		truth_first = int(meta["from"])
		truth_first += live_from
		next_draw = truth_first
		var lo := Vector2.INF
		var hi := -Vector2.INF
		for m: Array in meta["lines"]:
			for i in range(0, (m[8] as Array).size(), 2):
				var p := Vector2(m[8][i], m[8][i + 1]) / 256.0
				lo = lo.min(p)
				hi = hi.max(p)
		live_rect = PackedFloat64Array([lo.x - 1.0, lo.y - 1.0, hi.x + 1.0, hi.y + 1.0])
		last_tick = mini(int(meta["to"]), truth_first + ticks)
	else:
		_read_truth(files[0], ticks)
	var t0 := Time.get_ticks_msec()
	_feed(files[0].path_join("stream.bin"))
	print("%s, %d ticks to %d, every %dth scored, %.0f s" % [files[0].get_file(), last_tick - int(truth_first), last_tick, step,
		(Time.get_ticks_msec() - t0) / 1000.0])
	if live_out != null:
		live_out.close()
		print("live: %s" % live_stats)
		print("sliced by the clock: pump %d, prep %d" % [int(ad.counters.get("pump_sliced", 0)), int(ad.counters.get("prep_sliced", 0))])
		_check(int(live_stats.get("pb_msgs", 0)) > 0, "the stream has pb")
		return
	if hashing:
		print("v2 tables and buffers over %d frames: %s" % [int(scores["v2"]["ticks"]), hash_text])
		return
	for n: String in draws:
		var s: Dictionary = scores[n]
		var pct := 100.0 * int(s["near"]) / maxf(1.0, int(s["game"]))
		print("%-8s %d ticks, %d items: %.3f%% within 0.15 tile, missing %d, extra %d, the farthest match %.3f tile" % [n,
			s["ticks"], s["game"], pct, s["missing"], s["extra"], float(s["worst"]) / 256.0])
		var by := PackedStringArray()
		for b: Array in (s.get("by", {}) as Dictionary).values():
			by.append("%.2f" % (100.0 * int(b[0]) / maxf(1.0, int(b[1]))))
		print("         %% within 0.15 tile, each 10 s: %s" % " ".join(by))
		if n == "v2":
			print("         (its extra: v2 also draws the belts round the recorded ones)")
			continue
		var st: Dictionary = (draws[n].get("native") as RefCounted).call("playback_stats")
		print("         %s" % st)
		_check(int(s["game"]) > 0, "%s: scored" % n)
		_check(int(st["violations"]) == 0, "%s: no reading used before the client had it" % n)
		_check(int(st["unjoined"]) == 0, "%s: every item followed from reading to reading" % n)
		if n == "game":
			_check(int(s["near"]) == int(s["game"]) and int(s["extra"]) == 0 and float(s["worst"]) <= 2.0,
				"game: the recorded items themselves, to 2/256 tile")
		else:
			_check(pct >= 99.5, "playback: at least 99.5% within 0.15 tile")


func _read_truth(dir: String, ticks: int) -> void:
	var meta: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join("bt_save_lanes.json")))
	for m: Array in meta["lines"]:
		if str(m[6]) == "underground-belt" and int(m[2]) > 2:
			continue  # (under the ground, never drawn)
		lane_pts[int(m[0])] = [roundi(float(m[4]) * 256.0), PackedInt32Array(m[8] as Array)]
	var raw := FileAccess.get_file_as_bytes(dir.path_join("bt_save_truth.jsonl.gz"))
	for line in raw.decompress_dynamic(-1, FileAccess.COMPRESSION_GZIP).get_string_from_utf8().split("\n", false):
		if not line.begins_with("{\"t\":"):
			continue
		var t := line.substr(5, line.find(",") - 5).to_int()
		if truth_first < 0:
			truth_first = t
			state_at = t - 1
			next_draw = t
		if t > truth_first + ticks:
			break
		truth[t] = line
		last_tick = t


## The game's items at tick t (only forwards).
func _truth_to(t: int) -> void:
	while state_at < t:
		state_at += 1
		var l: Array = (JSON.parse_string(truth[state_at]) as Dictionary)["l"]
		var i := 0
		while i + 1 < l.size():
			var j := int(l[i])
			var n := int(l[i + 1])
			var row := PackedInt64Array()
			if n == -1:
				row = (state[j] as PackedInt64Array).duplicate()
				for q in range(1, row.size(), 2):
					row[q] += int(l[i + 2])
				i += 3
			else:
				assert(n >= 0, "a chain record: this test doesn't read those")
				for q in 2 * n:
					row.append(int(l[i + 2 + q]))
				i += 2 + 2 * n
			state[j] = row


func _feed(path: String) -> void:
	var data := FileAccess.get_file_as_bytes(path)
	var o := 0
	var parts: Array = []
	while o + 16 <= data.size() and next_draw <= last_tick:
		var ln := data.decode_u32(o)
		var packet := data.slice(o + 16, o + 16 + ln)
		o += 16 + ln
		for msg: Dictionary in _messages(packet):
			if msg["t"] == "welcome":
				if int(ad.newest) >= 0:
					parts = []
					_new_connection()
				continue
			if msg["t"] == "ie":
				ad.route_ie(msg)
				continue
			if msg["t"] == "pku":
				ad.route_pku(msg)
				continue
			if msg["t"] == "ef":
				ad.route_ef(msg)
				continue
			if msg["t"] == "pb":
				if rng.randf() >= live_lose:
					live_pb.call("take", msg, live_stats)
				continue
			if live_out == null:
				_note_kinds(msg)
			if not parts.is_empty() and int(parts[0]["k"]) != int(msg["k"]):
				_update(parts)
				parts = []
			parts.append(msg)
			if parts.size() >= int(msg.get("parts", 1)):
				_update(parts)
				parts = []
		if live_out != null and parts.is_empty():
			var dg := _datagram_tick(packet)
			_draw_to((dg if dg >= 0 else int(ad.newest)) - margin)  # (a scripted client gets no dg)


## The client joined again in the middle of the recording (a stall over its timeout): a new engine and nothing drawn, as
## belt_items.gd reset() does. With the old one kept, its lanes stood wrong for the rest of the recording: gaps that the
## game's player never had.
func _new_connection() -> void:
	print("  a welcome after tick %d: a new engine" % int(ad.newest))
	ad = BeltV2.new()
	ad.meta_sink = Callable(self, "_push_meta")
	made_at = -1
	for n: String in draws:
		draws[n].call("clear")


## The tick a datagram was sent on, from its `dg` frame; -1 without one.
func _datagram_tick(packet: PackedByteArray) -> int:
	var at := 2
	while WireDecode.is_binary(packet) and at + 6 <= packet.size():
		if packet[at] == WireDecode.KIND_DG:
			return packet.decode_u32(at + 10)
		at += 6 + packet.decode_u32(at + 2)
	return -1


func _messages(packet: PackedByteArray) -> Array:
	var out: Array = []
	var lines: Array = []
	if WireDecode.is_binary(packet):
		for e: Variant in WireDecode.read(packet)[0]:
			if e is Dictionary:
				if (e as Dictionary).get("t") in types:
					out.append(e)
			elif e is String:
				lines.append(e)
	else:
		lines = Array(MessageDecode.packet_text(packet).split("\n", false))
	for line: String in lines:
		if types.any(func(t: String) -> bool: return line.contains("\"%s\"" % t)):
			var m: Variant = JSON.parse_string(line)
			if m is Dictionary and (m as Dictionary).get("t") in types:
				out.append(m)
	return out


func _note_kinds(msg: Dictionary) -> void:
	var sl: Variant = msg.get("sl", [])
	var i := 0
	while i + 2 < sl.size():
		var n := int(sl[i + 2])
		for q in range(i + 3, i + 3 + 4 * n, 4):
			kind_of[int(sl[q])] = int(sl[q + 1])
		i += 3 + 4 * n


func _push_meta(keys: Array) -> void:
	var meta: PackedInt64Array = BeltItems.v2_pieces_meta_for(ad, INSET, keys)
	for n: String in draws:
		draws[n].call("update_pieces", meta)


## An update routed, then every frame up to margin ticks behind it.
func _update(parts: Array) -> void:
	ad.route(parts)
	ad.eng.call("tick")  # (the engine's worker done: an update routed while it runs is held)
	if live_out == null:  # (--live draws as the datagrams come, not only those with belts in)
		_draw_to(int(ad.newest) - margin)


func _draw_to(to: int) -> void:
	if to < next_draw or int(ad.newest) < 0:
		return
	if ad.generation != made_at:
		made_at = ad.generation
		for n: String in draws:
			draws[n].call("attach", ad.eng)
			draws[n].call("set_pieces", BeltItems.v2_pieces_meta(ad, INSET))
			draws[n].call("set_height", 0.2)
	if live_step > 0:
		_draw_between(mini(to, last_tick))
		return
	while next_draw <= mini(to, last_tick):
		for n: String in draws:
			var d: Node = draws[n]
			d.set("playback_reached", int(ad.newest))
			d.call("frame", ad.lines_drawn(), float(next_draw), null)
			if live_out != null:
				if next_draw % live_every == 0:
					_write_live(d.get("native"), next_draw)
			elif not hashing and next_draw % step == 0:
				_truth_to(next_draw)
				_score(n, d.call("truth_points", PackedFloat32Array(EVERYWHERE)))
			elif hashing:
				_hash(d.get("native"))
			if next_draw < last_tick:
				d.call("frame", ad.lines_drawn(), float(next_draw) + 0.4, null)
				if hashing:
					_hash(d.get("native"))
		next_draw += 1


## (--live-step) Every frame before tick `to` + 1, and both drawings' written.
func _draw_between(to: int) -> void:
	while next_draw <= to:
		var at := live_frames * live_step  # (whole numbers: the steps don't drift)
		if truth_first + at / 1000 > next_draw:
			next_draw += 1
			continue
		for n: String in draws:
			var d: Node = draws[n]
			d.set("playback_reached", int(ad.newest))
			d.call("frame", ad.lines_drawn(), float(truth_first) + at / 1000.0, null)
			_write_live(d.get("native"), truth_first * 1000 + at)
		live_frames += 1


## (--live) A frame: the tick, how many lanes covered and rows drawn, then both.
func _write_live(native: RefCounted, t: int) -> void:
	var lanes: PackedInt64Array = native.call("live_covered")
	var rows: PackedFloat64Array = native.call("live_trace", live_rect)
	live_out.store_64(t)
	live_out.store_64(lanes.size())
	live_out.store_64(rows.size())
	live_out.store_buffer(lanes.to_byte_array())
	live_out.store_buffer(rows.to_byte_array())


func _hash(native: RefCounted) -> void:
	var h := HashingContext.new()
	h.start(HashingContext.HASH_MD5)
	h.update(("%s %s" % [hash_text, native.call("tables_hash")]).to_utf8_buffer())
	var keys: Array = []
	for e: Array in native.call("truth_points", PackedFloat32Array(EVERYWHERE)):
		keys.append(int(e[0]))
	keys.sort()
	for k: int in keys:
		h.update((native.call("buf", k) as PackedFloat32Array).to_byte_array())
	hash_text = h.finish().hex_encode()
	scores["v2"]["ticks"] += 1


## The drawn points against the game's items at this tick, one to one: first the ones on the spot, then the nearest of the
## same kind within 0.15 tile.
func _score(name: String, points: Array) -> void:
	var s: Dictionary = scores[name]
	var cells := {}  # 1/4 tile cell -> [index, ...]
	var xs := PackedInt32Array()
	var zs := PackedInt32Array()
	var kinds := PackedInt64Array()
	for e: Array in points:
		var p: PackedInt32Array = e[1]
		for i in range(0, p.size(), 2):
			var c := (p[i] >> 6) * 1048576 + (p[i + 1] >> 6)
			if not cells.has(c):
				cells[c] = []
			(cells[c] as Array).append(xs.size())
			xs.append(p[i])
			zs.append(p[i + 1])
			kinds.append(ItemCards.item_of(int(e[0])))
	var used := PackedByteArray()
	used.resize(xs.size())
	var game := 0
	var near := 0
	var left: Array = []
	for j: int in state:
		if not lane_pts.has(j):
			continue
		var pts: PackedInt32Array = lane_pts[j][1]
		var n := pts.size() / 2 - 1
		var row: PackedInt64Array = state[j]
		for q in range(0, row.size(), 2):
			var f := clampf(float(row[q + 1]) / float(lane_pts[j][0]), 0.0, 1.0) * n
			var i := mini(int(f), n - 1)
			var x := lerpf(pts[2 * i], pts[2 * i + 2], f - i)
			var z := lerpf(pts[2 * i + 1], pts[2 * i + 3], f - i)
			game += 1
			left.append([x, z, int(kind_of.get(row[q], -1))])
	for reach: float in [2.0, NEAR]:
		var still: Array = []
		for g: Array in left:
			var best := -1
			var best_d := reach
			for cx in range(int(g[0] - reach) >> 6, (int(g[0] + reach) >> 6) + 1):
				for cz in range(int(g[1] - reach) >> 6, (int(g[1] + reach) >> 6) + 1):
					for i: int in cells.get(cx * 1048576 + cz, []):
						var dd := Vector2(xs[i] - g[0], zs[i] - g[1]).length()
						if used[i] == 0 and dd <= best_d and (int(g[2]) < 0 or int(g[2]) == kinds[i]):
							best = i
							best_d = dd
			if best < 0:
				still.append(g)
				continue
			used[best] = 1
			near += 1
			s["worst"] = maxf(float(s["worst"]), best_d)
		left = still
	s["ticks"] += 1
	var ten := (next_draw - truth_first) / 600  # (by 10 s of the recording)
	if not s.has("by"):
		s["by"] = {}
	var b: Array = (s["by"] as Dictionary).get_or_add(ten, [0, 0])
	b[0] += near
	b[1] += game
	s["game"] += game
	s["near"] += near
	s["missing"] += game - near
	s["extra"] += xs.size() - near
