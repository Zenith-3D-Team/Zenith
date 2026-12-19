extends SceneTree
## (perf/v2-lines-in) Times belt v2's lines_drawn() (`v2_lines_in` / `bi_v2_lines` in the spike log) as the square
## fills after a join, headless: a belt truth fixture's recorded bridge stream (`stream.bin`, from the join on) fed
## through the adapter's route() as belt_items.gd hands it over, and after each update one "frame" asks lines_drawn()
## as _v2_frame() does. Printed by lanes on v2: frames that asked the engine, ms a call (mean / max), the part spent
## waiting for the engine's worker (the engine's lines_in_sync_us) and the part walking the lane table (lines_in_us).
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_lines_in_bench.gd -- <fixture folder>
##       [--flag=<adapter switch>]... [--max-updates=<n>] [--frames-per-update=<n>]
##
## Exit 0 also when the fixture or the native library isn't there (SKIP).

const NativeLibrary := preload("res://scripts/native_library.gd")
const WireDecode := preload("res://scripts/net/wire_decode.gd")
const MessageDecode := preload("res://scripts/net/message_decode.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")

var ad: RefCounted = null
var flags: Array = []
var max_updates := -1
var fpu := 1
var settle := false  # --settle: the engine's worker waited for before each frame, as when it has caught up between frames
## Buckets of 500 lanes on v2: [calls that reached the engine, us in them, max us, sync us, walk us, frames]
var buckets := {}
var asked := 0
var frames := 0


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if args.is_empty() or not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_lines_in_bench: SKIP (usage: -- <fixture folder>; needs the native library)")
		quit(0)
		return
	var dir := args[0]
	for a in args.slice(1):
		if a.begins_with("--flag="):
			flags.append(a.substr(7))
		elif a.begins_with("--max-updates="):
			max_updates = a.get_slice("=", 1).to_int()
		elif a == "--settle":
			settle = true
		elif a.begins_with("--frames-per-update="):
			fpu = maxi(1, a.get_slice("=", 1).to_int())
	if not FileAccess.file_exists(dir.path_join("stream.bin")):
		print("belt_v2_lines_in_bench: SKIP (no %s)" % dir.path_join("stream.bin"))
		quit(0)
		return
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off"] + flags))
	ad = BeltV2.new()
	var t0 := Time.get_ticks_msec()
	var n := _feed(dir.path_join("stream.bin"))
	if ad.eng.has_method("wait"):
		ad.eng.call("wait")
	var st: Dictionary = ad.eng.call("async_stats") if ad.eng.has_method("async_stats") else {}
	print("belt_v2_lines_in_bench: %d updates, %d frames, %d asked the engine, %d ms; flags %s" % [n, frames, asked,
		Time.get_ticks_msec() - t0, flags])
	print("lanes on v2   frames  asked   ms/call mean   max     sync ms (wait)  walk ms")
	var ks := buckets.keys()
	ks.sort()
	for k: int in ks:
		var b: Array = buckets[k]
		var c := maxi(1, int(b[0]))
		print("%5d-%-5d %8d %6d %12.3f %9.3f %12.3f %10.3f" % [k * 500, k * 500 + 499, int(b[5]), int(b[0]),
			float(b[1]) / 1000.0 / c, float(b[2]) / 1000.0, float(b[3]) / 1000.0 / c, float(b[4]) / 1000.0 / c])
	print("engine: lines_in %d calls, sync %.1f ms, walk %.1f ms; lines now %d, lanes on v2 %d" % [
		int(st.get("lines_in", 0)), float(int(st.get("lines_in_sync_us", 0))) / 1000.0,
		float(int(st.get("lines_in_us", 0))) / 1000.0, ad.lines_drawn().size(), ad.v2_count()])
	quit(0)


func _feed(path: String) -> int:
	var data := FileAccess.get_file_as_bytes(path)
	var o := 0
	var parts: Array = []
	var parts_k := -1
	var updates := 0
	while o + 16 <= data.size():
		if max_updates >= 0 and updates >= max_updates:
			break
		var ln := data.decode_u32(o)
		if o + 16 + ln > data.size():
			break
		var packet := data.slice(o + 16, o + 16 + ln)
		o += 16 + ln
		for msg: Dictionary in _messages(packet):
			if msg.get("t") == "ie":
				ad.route_ie(msg)
				continue
			if msg.get("t") == "pku":
				ad.route_pku(msg)
				continue
			var k := int(msg.get("k", 0))
			var np := int(msg.get("parts", 1))
			if np <= 1:
				if not parts.is_empty():
					_update(parts)
					updates += 1
					parts = []
				_update([msg])
				updates += 1
				continue
			if k != parts_k and not parts.is_empty():
				_update(parts)
				updates += 1
				parts = []
			parts_k = k
			parts.append(msg)
			if parts.size() >= np:
				_update(parts)
				updates += 1
				parts = []
	if not parts.is_empty():
		_update(parts)
		updates += 1
	return updates


func _messages(packet: PackedByteArray) -> Array:
	var out: Array = []
	if WireDecode.is_binary(packet):
		var got := WireDecode.read(packet)
		for e: Variant in got[0]:
			if e is Dictionary:
				if (e as Dictionary).get("t") in ["bs", "ie", "pku"]:
					out.append(e)
			elif e is String and ((e as String).contains("\"bs\"") or (e as String).contains("\"ie\"") or (e as String).contains("\"pku\"")):
				var m: Variant = JSON.parse_string(e)
				if m is Dictionary and m.get("t") in ["bs", "ie", "pku"]:
					out.append(m)
		return out
	var text := MessageDecode.packet_text(packet)
	if not text.contains("\"bs\""):
		return out
	for line in text.split("\n", false):
		if line.contains("\"bs\""):
			var m: Variant = JSON.parse_string(line)
			if m is Dictionary and m.get("t") == "bs":
				out.append(m)
	return out


func _update(parts: Array) -> void:
	ad.route(parts)
	for f in fpu:
		_frame()


## One frame's lines_drawn(), as belt_items.gd _v2_frame() asks it.
func _frame() -> void:
	frames += 1
	if settle and ad.eng.has_method("wait"):
		ad.eng.call("wait")
	var st0: Dictionary = ad.eng.call("async_stats") if ad.eng.has_method("async_stats") else {}
	var t0 := Time.get_ticks_usec()
	ad.lines_drawn()
	var us := Time.get_ticks_usec() - t0
	var st1: Dictionary = ad.eng.call("async_stats") if ad.eng.has_method("async_stats") else {}
	var calls := int(st1.get("lines_in", 0)) - int(st0.get("lines_in", 0))
	var bk := int(ad.v2_count()) / 500
	if not buckets.has(bk):
		buckets[bk] = [0, 0, 0, 0, 0, 0]
	var b: Array = buckets[bk]
	b[5] = int(b[5]) + 1
	if calls > 0:
		asked += 1
		b[0] = int(b[0]) + 1
		b[1] = int(b[1]) + us
		b[2] = maxi(int(b[2]), us)
		b[3] = int(b[3]) + int(st1.get("lines_in_sync_us", 0)) - int(st0.get("lines_in_sync_us", 0))
		b[4] = int(b[4]) + int(st1.get("lines_in_us", 0)) - int(st0.get("lines_in_us", 0))
