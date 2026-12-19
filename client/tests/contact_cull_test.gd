extends SceneTree
## Contact shading culled where the shader has faded it out (contact_shade.gd cull_chunks, --contact-cull),
## headless and muted:
##   godot --headless --audio-driver Dummy --path client -s res://tests/contact_cull_test.gd
## A chunk's rims are hidden only where contact_shade.gdshader draws nothing of them (the look is the
## same): past the anchor's fade (the patch's 1.4 times ANCHOR_FADE_TO) round the character, past a pixel
## of PX_GONE tiles with a camera leading; shown again when the view comes back; Settings' contact
## shading and a newly built chunk keep to it; `--contact-cull=old` hides nothing. Prints
## "CONTACT CULL FAILS: n".

const ContactShade := preload("res://scripts/world/contact_shade.gd")
const TestEnv := preload("res://tests/test_env.gd")


class FakeChunk extends RefCounted:
	var contact_node: MultiMeshInstance3D


var _fails := 0
var _done := false
var _chunks := {}
var _cam: Camera3D


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("contact-cull-test")


func _process(_delta: float) -> bool:
	if _done:
		return false
	_done = true
	_run()
	return false


## A chunk at x (tiles, z 0) with one building's ring at its middle.
func _chunk(x: float) -> FakeChunk:
	var holder := Node3D.new()
	root.add_child(holder)
	holder.position = Vector3(x, 0.0, 0.0)
	var rings: Array = []
	ContactShade._add(rings, Rect2(-1.5, -1.5, 3.0, 3.0), 0.0, ContactShade.DEFAULT_STYLE)
	var c := FakeChunk.new()
	c.contact_node = ContactShade.apply(holder, null, rings)
	_chunks[Vector2i(int(x), 0)] = c
	return c


func _shown(x: float) -> bool:
	var c: FakeChunk = _chunks[Vector2i(int(x), 0)]
	return c.contact_node.visible


## Nearest ground of a chunk's rims to `from` (x-z).
func _near(c: FakeChunk, from: Vector2) -> float:
	var n := c.contact_node
	var box := n.global_transform * n.get_aabb()
	var r := Rect2(box.position.x, box.position.z, box.size.x, box.size.z)
	return Vector2(clampf(from.x, r.position.x, r.end.x), clampf(from.y, r.position.y, r.end.y)).distance_to(from)


## What the shader draws of a hidden chunk is nothing: its fades are 0 everywhere on it.
func _all_hidden_fade_out(anchor: Vector2, slope: float, cam_at: Vector3) -> bool:
	for c: FakeChunk in _chunks.values():
		if c.contact_node.visible:
			continue
		if slope < 0.0:
			var ad := _near(c, anchor)
			if 1.0 - smoothstep(ContactShade.ANCHOR_FADE_FROM * 1.4, ContactShade.ANCHOR_FADE_TO * 1.4, ad) > 0.0:
				return false
		else:
			var px := _near(c, Vector2(cam_at.x, cam_at.z)) * slope
			if 1.0 - smoothstep(ContactShade.AoZoom.RIM_FULL * 2.0, ContactShade.AoZoom.RIM_GONE * 2.0, px) > 0.0:
				return false
	return true


func _run() -> void:
	_check(ContactShade.cull_on, "culling on by default")
	for x in [0.0, 64.0, 120.0, 128.0, 160.0, 200.0, 400.0, 800.0, 1000.0]:
		_chunk(x)
	_check(ContactShade.material().get_shader_parameter("anchor_fade_to") == ContactShade.ANCHOR_FADE_TO, "material's anchor fade is the cull's")

	# Round the character.
	ContactShade.update_anchor(Vector2.ZERO, true)
	ContactShade.cull_chunks(null, 1080.0, true)
	_check(_shown(0.0) and _shown(64.0) and _shown(120.0) and _shown(128.0), "anchored: chunks within the fade drawn")
	_check(not _shown(160.0) and not _shown(200.0) and not _shown(1000.0), "anchored: chunks past the fade hidden")
	_check(ContactShade.culled == 5, "anchored: 5 culled (%d)" % ContactShade.culled)
	_check(_all_hidden_fade_out(Vector2.ZERO, -1.0, Vector3.ZERO), "anchored: the shader draws nothing of a hidden chunk")

	# The character walks 3 tiles a frame (under a jump): the rounds keep up.
	var x := 0.0
	while x < 380.0:
		x = minf(x + 3.0, 380.0)
		ContactShade.update_anchor(Vector2(x, 0.0), true)
		ContactShade.cull_chunks(null, 1080.0)
	_check(ContactShade.culled == 8, "anchored, walked: 8 culled (%d)" % ContactShade.culled)
	# Standing still: no round.
	ContactShade.cull_chunks(null, 1080.0)
	_check(ContactShade.looked == 0, "standing: no chunk looked at (%d)" % ContactShade.looked)
	_check(_shown(400.0) and not _shown(1000.0) and not _shown(0.0) and not _shown(160.0), "anchored: walked on, the near ones drawn and the old ones hidden")
	_check(_all_hidden_fade_out(Vector2(380.0, 0.0), -1.0, Vector3.ZERO), "anchored, walked: the shader draws nothing of a hidden chunk")

	# A chunk built far off is hidden from the start; one built near is drawn.
	var far := _chunk(-300.0)
	var near := _chunk(350.0)
	_check(not far.contact_node.visible and near.contact_node.visible, "a new chunk keeps to the cull")

	# Settings > Graphics > Contact shading.
	ContactShade.set_enabled(false, _chunks.values())
	var any := false
	for c: FakeChunk in _chunks.values():
		any = any or c.contact_node.visible
	_check(not any, "contact shading off: none drawn")
	ContactShade.set_enabled(true, _chunks.values())
	_check(_shown(400.0) and not _shown(0.0), "contact shading on again: only the chunks not culled")

	# A perspective camera leading, 30 tiles over the origin looking down.
	_cam = Camera3D.new()
	root.add_child(_cam)
	_cam.fov = 35.0
	_cam.look_at_from_position(Vector3(0, 30, 0.01), Vector3.ZERO, Vector3.UP)
	ContactShade.update_anchor(Vector2.ZERO, false)
	ContactShade.cull_chunks(_cam, 1080.0)
	var slope := 2.0 * tan(deg_to_rad(35.0) * 0.5) / 1080.0
	_check(_shown(0.0) and _shown(200.0) and _shown(400.0), "camera: chunks a pixel is under 0.28 tiles drawn")
	_check(not _shown(800.0) and not _shown(1000.0), "camera: chunks 800 and 1000 tiles off hidden")
	_check(_all_hidden_fade_out(Vector2.ZERO, slope, _cam.global_position), "camera: the shader draws nothing of a hidden chunk")
	# A taller window has smaller pixels: drawn further out.
	ContactShade.cull_chunks(_cam, 2160.0, true)
	_check(_shown(800.0) and not _shown(1000.0), "camera, 2160 lines: a chunk 800 tiles off drawn, 1000 not")

	# Orthographic (F6): one pixel size for the whole view.
	_cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	_cam.size = 100.0
	ContactShade.cull_chunks(_cam, 1080.0, true)
	_check(ContactShade.culled == 0, "orthographic, close: none culled (%d)" % ContactShade.culled)
	_cam.size = 500.0
	ContactShade.cull_chunks(_cam, 1080.0, true)
	_check(ContactShade.culled == _chunks.size(), "orthographic, zoomed out past the rims: all culled (%d)" % ContactShade.culled)

	# Cost: 2,000 chunks with rims, the character walking half a tile a frame (the laptop's walk had the whole
	# pass every 30 frames over every chunk: 2.5 ms a frame of Main).
	_cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	ContactShade.update_anchor(Vector2.ZERO, true)
	for i in 2000:
		_chunk(float(2000 + (i % 50) * 32) + float(i / 50) * 0.001)
	ContactShade.cull_chunks(null, 1080.0, true)
	var t0 := Time.get_ticks_usec()
	var worst := 0
	for f in 300:
		var t1 := Time.get_ticks_usec()
		ContactShade.update_anchor(Vector2(f * 0.5, 0.0), true)
		ContactShade.cull_chunks(null, 1080.0)
		worst = maxi(worst, Time.get_ticks_usec() - t1)
	var per := float(Time.get_ticks_usec() - t0) / 300.0
	print("contact cull: %.0f us a frame on average, %d us at worst (2,000 chunks, walking)" % [per, worst])
	_check(per < 300.0 and worst < 2000, "walking past 2,000 chunks: %.0f us a frame, worst %d us" % [per, worst])

	# A fast fly (3.5 tiles a frame, under a jump) across the 2,000 chunks: a round of 64 a frame took 32 frames,
	# 112 tiles, and chunks came in late; now no hidden chunk is one the shader draws, any frame.
	var late := 0
	var fx := 1700.0
	while fx < 2500.0:
		fx += 3.5
		ContactShade.update_anchor(Vector2(fx, 0.0), true)
		ContactShade.cull_chunks(null, 1080.0)
		if not _all_hidden_fade_out(Vector2(fx, 0.0), -1.0, Vector3.ZERO):
			late += 1
	_check(late == 0, "flying 3.5 tiles a frame past 2,000 chunks: no chunk hidden while drawn (%d frames late)" % late)

	# --contact-cull=old: nothing hidden by distance.
	ContactShade.cull_on = false
	ContactShade.set_enabled(true, _chunks.values())
	var all := true
	for c: FakeChunk in _chunks.values():
		all = all and c.contact_node.visible
	_check(all, "--contact-cull=old: every chunk drawn")
	ContactShade.cull_on = true

	print("CONTACT CULL FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
