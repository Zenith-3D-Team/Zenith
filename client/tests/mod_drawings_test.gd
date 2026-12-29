extends SceneTree
## Mods' drawings (mod_drawings.gd, ScriptDrawNative): one of each kind in `rdr` makes geometry, `x` removes it,
## the client doesn't expire them itself, meshes are made at most every 100 ms, and Alt-mode-only ones wait.
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/mod_drawings_test.gd

const ModDrawings := preload("res://scripts/world/mod_drawings.gd")

var _fails := 0


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _init() -> void:
	_run.call_deferred()


func _rec(id: int, kind: int, tail: Array, flags := 0, ttl := 0) -> Array:
	return [id, kind, flags, 255, 0, 0, 255, ttl] + tail


func _run() -> void:
	_check(ClassDB.class_exists("ScriptDrawNative"), "the native library has ScriptDrawNative")
	if _fails == 0:
		var native: RefCounted = ClassDB.instantiate("ScriptDrawNative")
		var circle := _rec(1, 3, [0, 256, 512, 512, 16])
		var parts: Array = native.build([circle])
		var verts: PackedVector3Array = parts[0][Mesh.ARRAY_VERTEX]
		_check(verts.size() > 0 and (parts[1] as Array).is_empty(), "a circle goes over, not on the ground")
		var far := 0.0
		for v in verts:
			far = maxf(far, Vector2(v.x - 1.0, v.z - 2.0).length())
		_check(absf(far - (2.0 + 16.0 / 512.0)) < 0.001, "its outline is radius plus half the width")
		var grounded: Array = native.build([_rec(2, 2, [0, 0, 0, 0, 2560, 0, 16, 256, 256, 0], 2)])
		_check((grounded[0] as Array).is_empty() and (grounded[1][Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == 5 * 6,
			"a dashed line on the ground: five dashes of ten tiles")
		var rect: Array = native.build([_rec(3, 4, [0, 0, 0, 0, 512, 256, 16], 4)])
		_check((rect[0][Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == 2 * 6, "a filled rectangle of 2 x 1 tiles: two pieces")

		var node := ModDrawings.new()
		root.add_child(node)
		var text := _rec(4, 1, [0, 0, 0, 1000, 1, 1, 0, "Hello [item=iron-plate]"])
		node.on_message({"t": "rdr", "a": [circle, text, _rec(5, 3, [0, 0, 0, 256, 16], 1)]})
		node.rebuild()
		_check(node.count() == 3 and node.get_child_count() == 2, "a mesh and a label; the Alt-mode one waits")
		var labels := node.get_children().filter(func(c: Node) -> bool: return c is Label3D)
		_check(labels.size() == 1 and (labels[0] as Label3D).text == "Hello ", "the text, its tags left out")
		node.alt_mode = true
		node.rebuild()
		_check(node.get_child_count() == 2, "Alt-mode: the second circle joins the mesh")
		node.on_message({"t": "rdr", "x": [1, 4, 5]})
		node.rebuild()
		_check(node.count() == 0 and node.get_child_count() == 0, "x removes them")
		node.on_message({"t": "rdr", "a": [_rec(6, 3, [0, 0, 0, 256, 16], 0, 1)]})
		OS.delay_msec(120)
		node._process(0.0)
		_check(node.count() == 1 and node.get_child_count() == 1, "a time to live is the bridge's to end, not the client's")
		node.on_message({"t": "rdr", "a": [_rec(7, 1, [0, 0, 0, 1000, 1, 1, 0, "x"])]})
		node._process(0.0)
		_check(node.get_child_count() == 1, "no second rebuild within 100 ms")
		OS.delay_msec(120)
		node._process(0.0)
		_check(node.get_child_count() == 2, "and it comes after")
	print("mod_drawings_test: %d failed" % _fails)
	quit(1 if _fails > 0 else 0)
