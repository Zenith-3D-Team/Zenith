extends SceneTree
## Splitter quality filters (hello `sf`): the engine learns items' qualities from a part's `qu` on the worker's path
## (observe_wire_async) too, not only collect_parts. Needs the native library.
##   godot --headless --path client -s res://tests/splitter_quality_book_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _init() -> void:
	NativeLibrary.ensure()
	if not ClassDB.class_exists("BeltLinesNative") or not ClassDB.class_has_method(&"BeltLinesNative", &"quality_of"):
		print("splitter_quality_book_test: FAILS 1 (no native library, or an older one)")
		quit(1)
		return
	ClassDB.class_call_static(&"BeltLinesNative", &"set_quality_names", PackedStringArray(["normal", "uncommon", "rare"]))
	var eng: Object = ClassDB.instantiate("BeltLinesNative")
	eng.call("observe_wire_async", [{"k": 1, "qu": [7, "rare", 9, "unheard-of"]}], 1)
	eng.call("wait")
	check(int(eng.call("quality_of", 7)) == 2, "rare from the worker's path")
	check(int(eng.call("quality_of", 9)) == -1, "an unknown name is not kept")
	check(int(eng.call("quality_of", 8)) == -1, "an item not named has none")
	print("splitter_quality_book_test: %s" % ("PASS" if fails == 0 else "FAILS %d" % fails))
	quit(1 if fails else 0)
