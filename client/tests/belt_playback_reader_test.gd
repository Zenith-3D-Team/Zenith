extends SceneTree
## --belt-playback=live in the client as it starts: Bridge is made before the native library is loaded, and its playback
## reader must be there all the same when the drawing asks for it (belt_items.gd: Bridge.belt_playback_source). Without it
## the bridge was asked for the readings, the game paid for them and nothing was drawn. So this test loads nothing itself:
## Godot --headless --path client -s res://tests/belt_playback_reader_test.gd -- --belt-playback=live

const BeltPlayback := preload("res://scripts/net/belt_playback.gd")

var fails := 0
var early := false  # the library's class was there before Bridge was made: this run would prove nothing


func _init() -> void:
	early = ClassDB.class_exists("BeltPlaybackLive")


func _process(_delta: float) -> bool:
	var bridge := root.get_node_or_null("Bridge")
	if not ClassDB.class_exists("BeltPlaybackLive"):
		print("belt_playback_reader_test: SKIP (no native library with BeltPlaybackLive)")
		quit(0)
		return true
	_check(not early, "the library is loaded after Bridge is made, as in the client")
	_check("--belt-playback=live" in OS.get_cmdline_user_args() and BeltPlayback.wanted(), "the client asks for playback")
	var source: RefCounted = bridge.call("belt_playback_source") if bridge != null else null
	_check(source != null and source.get_class() == "BeltPlaybackLive", "Bridge has a reader for it: %s" % source)
	_check(bridge != null and bridge.call("belt_playback_source") == source, "and always the same one")
	if source != null:
		var stats: Dictionary = bridge.get("stats")
		var had := int(stats.get("pb_msgs", 0))
		(bridge.get("_playback") as RefCounted).call("take", {"t": "pb", "k": 7, "e": 6, "on": 1, "p": 1, "n": 1, "l": PackedInt64Array(), "i": PackedInt64Array(), "d": PackedInt64Array()}, stats)
		_check(int(stats.get("pb_msgs", 0)) == had + 1, "a message reaches it: %s" % stats.get("pb_msgs", "none"))
	print("belt_playback_reader_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(1 if fails > 0 else 0)
	return true


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("  %s %s" % ["ok  " if ok else "FAIL", what])
