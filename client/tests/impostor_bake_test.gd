extends SceneTree
## Tree impostor pictures (--tree-impostor-atlas): the same model gives the same atlas, the second time from
## disk; another colour gives another; a broken file is made again. Needs the native library.
##   godot --headless --path client -s res://tests/impostor_bake_test.gd

const TreeImpostor := preload("res://scripts/world/tree_impostor.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _surface(albedo: Color) -> Array:
	var verts := PackedVector3Array([Vector3(-1, 0, 0), Vector3(1, 0, 0), Vector3(0, 3, 0)])
	var normals := PackedVector3Array([Vector3.BACK, Vector3.BACK, Vector3.BACK])
	return [verts, normals, null, null, PackedInt32Array([0, 1, 2]), [{"albedo": albedo}], null, null]


func _init() -> void:
	NativeLibrary.ensure()
	if not ClassDB.class_exists("FarBakeNative"):
		print("impostor_bake_test: FAILS 1 (no native library)")
		quit(1)
		return
	var native: Object = ClassDB.instantiate("FarBakeNative")
	TreeImpostor.cache_dir = "user://tree-impostor-test-%d" % Time.get_ticks_usec()
	var a := TreeImpostor.bake([_surface(Color(0.4, 0.2, 0.1))], [], native)
	var b := TreeImpostor.bake([_surface(Color(0.4, 0.2, 0.1))], [], native)
	check(not a.is_empty() and not b.is_empty(), "pictures made")
	if not a.is_empty() and not b.is_empty():
		check(not a["cached"] and b["cached"], "the second time from disk")
		check(a["color"] == b["color"] and a["normal"] == b["normal"], "the same atlas")
		var covered := 0
		var color: PackedByteArray = a["color"]
		for i in range(3, color.size(), 4):
			covered += 1 if color[i] > 0 else 0
		check(covered > TreeImpostor.VIEWS * 100, "the model is in the pictures")
		var c := TreeImpostor.bake([_surface(Color(0.1, 0.4, 0.1))], [], native)
		check(c["key"] != a["key"] and c["color"] != a["color"], "another colour, another atlas")
		var path := TreeImpostor.cache_dir.path_join(String(a["key"]) + ".zti")
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_var([0])
		f.close()
		var d := TreeImpostor.bake([_surface(Color(0.4, 0.2, 0.1))], [], native)
		check(not d["cached"] and d["color"] == a["color"], "a broken file is made again")
	for name in DirAccess.get_files_at(TreeImpostor.cache_dir):
		DirAccess.remove_absolute(TreeImpostor.cache_dir.path_join(name))
	DirAccess.remove_absolute(TreeImpostor.cache_dir)
	print("impostor_bake_test: %s" % ("PASS" if fails == 0 else "FAILS %d" % fails))
	quit(1 if fails else 0)
