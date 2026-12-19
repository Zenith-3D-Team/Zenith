extends SceneTree
## Belt v2 stage 2, step 0: what M1's adapter costs when EVERY lane of a fixture's bus is on v2 (headless, no window).
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_force_bench.gd -- <fixture folder>
##       [--stock] [--max-updates=<n>] [--out=<file.json>] [--belt-v2-patch=off|on|check]
##
## belt_v2_adapter.gd's `_bad()` keeps splitters, side-loads and other lane kinds on v1 (M1). Here an inner class
## overrides it to say "never bad", so the whole recorded bus goes to the engine (splitter lanes as plain pieces: the
## rules come with M2, so the items it holds are not scored, only the COST of making the engine again is). The
## fixture's recorded bridge stream (`stream.bin`) goes through route() as belt_items.gd hands it over (as
## belt_v2_fixture_test.gd does), each update timed: route with and without an engine rebuild (`_rebuild`), and the
## drawing's re-attach (BeltLinesDraw attach + set_pieces + lines_drawn) each time the engine's generation changed.
## --stock: the adapter as it is (splitter networks stay v1), for the same numbers beside. Exit 0 also without the fixture.

const NativeLibrary := preload("res://scripts/native_library.gd")
const WireDecode := preload("res://scripts/net/wire_decode.gd")
const MessageDecode := preload("res://scripts/net/message_decode.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltLinesDraw := preload("res://scripts/world/belt_lines_draw.gd")


class ForceAdapter extends BeltV2:
	func _bad(_key: int) -> bool:
		return false


var ad: RefCounted = null
var stock := false
var max_updates := 0
var t_route := PackedInt64Array()
var t_rebuild := PackedInt64Array()
var t_attach := PackedInt64Array()
var rebuild_log: Array = []
var gen := -1
var node: Node = null
var max_lanes := 0


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		push_error("usage: -- <fixture folder> [--stock] [--max-updates=n] [--out=f.json]")
		quit(1)
		return
	var dir := args[0]
	var out_path := ""
	for a in args.slice(1):
		if a == "--stock":
			stock = true
		elif a.begins_with("--max-updates="):
			max_updates = a.get_slice("=", 1).to_int()
		elif a.begins_with("--out="):
			out_path = a.get_slice("=", 1)
	if not FileAccess.file_exists(dir.path_join("stream.bin")):
		print("belt_v2_force_bench: SKIP (no fixture at %s)" % dir)
		quit(0)
		return
	if not NativeLibrary.ensure():
		print("belt_v2_force_bench: SKIP (no native library)")
		quit(0)
		return
	var flags := PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off"])
	for a in args.slice(1):
		if a.begins_with("--belt-v2-"):
			flags.append(a)
	BeltV2.read_flags(flags)
	ad = BeltV2.new() if stock else ForceAdapter.new()
	node = BeltLinesDraw.new()
	root.add_child(node)
	ad.meta_sink = func(keys: Array) -> void: node.call("update_pieces", BeltItems.v2_pieces_meta_for(ad, 0.234, keys))
	var t_run := Time.get_ticks_msec()
	var updates := _feed(dir.path_join("stream.bin"))
	var run_ms := Time.get_ticks_msec() - t_run
	_report(dir, updates, run_ms, out_path)
	quit(0)


func _feed(path: String) -> int:
	var data := FileAccess.get_file_as_bytes(path)
	var o := 0
	var parts: Array = []
	var parts_k := -1
	var updates := 0
	while o + 16 <= data.size():
		var ln := data.decode_u32(o)
		if o + 16 + ln > data.size():
			break
		var packet := data.slice(o + 16, o + 16 + ln)
		o += 16 + ln
		for msg: Dictionary in _messages(packet):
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
		if max_updates > 0 and updates >= max_updates:
			break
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
				if (e as Dictionary).get("t") == "bs":
					out.append(e)
			elif e is String and (e as String).contains("\"bs\""):
				var m: Variant = JSON.parse_string(e)
				if m is Dictionary and m.get("t") == "bs":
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
	var t0 := Time.get_ticks_usec()
	var rb0 := int(ad.counters["rebuilds"]) + int(ad.counters["patches"])
	ad.route(parts)
	var us := Time.get_ticks_usec() - t0
	max_lanes = maxi(max_lanes, int(ad.call("v2_count")))
	if int(ad.counters["rebuilds"]) + int(ad.counters["patches"]) != rb0:
		t_rebuild.append(us)
		rebuild_log.append([int(ad.newest), us, int(ad.call("v2_count")), int(ad.counters["lines"])])
	else:
		t_route.append(us)
	if ad.generation != gen:
		gen = ad.generation
		var a0 := Time.get_ticks_usec()
		node.call("attach", ad.eng)
		node.call("set_pieces", BeltItems.v2_pieces_meta(ad, 0.234))
		ad.lines_drawn()
		t_attach.append(Time.get_ticks_usec() - a0)


static func _line(name: String, v: PackedInt64Array) -> String:
	if v.is_empty():
		return "%s: none" % name
	var s := v.duplicate()
	s.sort()
	var over := [0, 0, 0]
	for x in s:
		for i in 3:
			if x > [2000, 4000, 8000][i]:
				over[i] += 1
	return "%s: n %d, p50 %.2f ms, p99 %.2f ms, max %.2f ms, over 2/4/8 ms %d/%d/%d" % [name, s.size(),
		s[s.size() / 2] / 1000.0, s[mini(s.size() - 1, int(s.size() * 0.99))] / 1000.0, s[s.size() - 1] / 1000.0,
		over[0], over[1], over[2]]


func _report(dir: String, updates: int, run_ms: int, out_path: String) -> void:
	var c: Dictionary = ad.counters
	print("belt_v2_force_bench: %s, %s, %d bs updates, %d ms; lanes on v2 (max) %d, on v1 %d, lines %d, rebuilds %d, demoted %d" % [
		dir.get_file(), "STOCK (splitter networks on v1)" if stock else "FORCED (every lane on v2)", updates, run_ms,
		max_lanes, int(c["lanes_v1"]), int(c["lines"]), int(c["rebuilds"]), int(c["demoted"])])
	print("timing " + _line("route (no rebuild)", t_route))
	print("timing " + _line("route with rebuild", t_rebuild))
	print("timing " + _line("drawing re-attach", t_attach))
	print("timing rebuild parts (ms total): gdscript %.1f, rebuild_keep %.1f, after %.1f; engine total %.1f, route total %.1f" % [
		c["usec_rb_gd"] / 1000.0, c["usec_rb_keep"] / 1000.0, c["usec_rb_after"] / 1000.0, c["usec_engine"] / 1000.0,
		c["usec"] / 1000.0])
	rebuild_log.sort_custom(func(a: Array, b: Array) -> bool: return a[1] > b[1])
	for r: Array in rebuild_log.slice(0, 5):
		print("timing slowest rebuild: at k %d %.2f ms, %d lanes on v2, %d lines" % [r[0], r[1] / 1000.0, r[2], r[3]])
	print("timing patches %d (pieces told %d, fallbacks %d, misses %d): gdscript %.1f ms (junctions %.1f, prep %.1f), engine %.1f ms; engine stats %s" % [
		int(c["patches"]), int(c["patch_pieces"]), int(c["patch_fallbacks"]), int(c["patch_miss"]), c["usec_patch_gd"] / 1000.0,
		c["usec_patch_j"] / 1000.0, c["usec_patch_prep"] / 1000.0, c["usec_patch_eng"] / 1000.0, str(ad.eng.call("patch_stats"))])
	var nu := maxf(1.0, float(c["updates"]))
	print("timing per update (ms mean over all %d): route total %.2f, collect (gdscript parts walk) %.2f, observe (engine compare + step) %.2f, sched %.2f (of it the engine tick wait %.2f), v1 parts %.2f, router %.2f" % [
		int(nu), c["usec"] / 1000.0 / nu, int(c.get("usec_collect", 0)) / 1000.0 / nu, int(c.get("usec_observe", 0)) / 1000.0 / nu,
		c["usec_sched"] / 1000.0 / nu, int(c.get("usec_sched_tick", 0)) / 1000.0 / nu, c["usec_v1"] / 1000.0 / nu, c["usec_route"] / 1000.0 / nu])
	if ad.eng.has_method("async_stats"):
		print("timing worker (async_stats, us total): %s; engine %s" % [str(ad.eng.call("async_stats")), str(ad.eng.call("patch_stats"))])
	if out_path != "":
		var f := FileAccess.open(out_path, FileAccess.WRITE)
		f.store_string(JSON.stringify({"fixture": dir.get_file(), "stock": stock, "updates": updates, "lanes_v2": max_lanes,
			"route_us": Array(t_route), "rebuild_us": Array(t_rebuild), "attach_us": Array(t_attach), "counters": c}))
		f.close()
