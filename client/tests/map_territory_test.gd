extends Node
## Task M (v032-fo-m): the map's demolisher territories in a layer of their own, drawn as one mesh
## that map_territory.gdshader stripes (map_layers.gd, --map-territory=old as before): one quad a
## territory chunk and a border edge, the mesh kept while only the view pans, the old "too many:
## plain" limits, the shade not drawn again for a territory-only change nor the territories for a
## shade-only one, and the unseen chunks one rectangle a run. Headless can't show pixels: the
## look was compared in a window (art-src/alt/runs/v032-fo-m).
##   godot --headless --audio-driver Dummy --path client res://tests/map_territory_test.tscn

const MapLayers := preload("res://scripts/ui/factorio/map_layers.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)
	else:
		print("ok: ", what)


func _ready() -> void:
	_run.call_deferred()


func _drawn(l, layer: String) -> int:
	return int(l.drawn.get(layer, 0))


## Lets the layers' data redraw now (as after DATA_REDRAW_MSEC) and draws one frame.
func _settle(l, at: Vector2, scale: float) -> void:
	l._drawn_msec -= MapLayers.DATA_REDRAW_MSEC + 1
	l.follow(at, scale, false)
	await get_tree().process_frame


func _run() -> void:
	var m := UiModel.new()
	var si: int = m.shown_surface()
	var l := MapLayers.new()
	l.model = m
	l.size = Vector2(400, 300)
	add_child(l)
	await get_tree().process_frame
	# Two chunks side by side and one alone: 3 chunks, 6 + 4 border edges.
	m.handle({"t": "terr", "part": 1, "parts": 1, "si": si, "l": [[1, 2, 2, 2], [-5, 0]]})
	check(m.territory_chunks.size() == 3 and m.territory_edges.size() == 20, "terr: 3 chunks, 10 edges")
	l.redraw(Vector2(48, 80), 4.0)
	await get_tree().process_frame
	check(l.territory_quads == Vector2i(3, 10) and l.territory_striped == [true, true],
		"one quad a territory chunk and one a border edge, striped up close: %s %s" % [l.territory_quads, l.territory_striped])
	check(l._terr_mesh.get_surface_count() == 1 and l._terr_mesh.surface_get_array_len(0) == 13 * 4
		and l._terr_mesh.surface_get_array_index_len(0) == 13 * 6, "all of them in one mesh surface (one draw call)")
	var uvs: PackedVector2Array = l._terr_mesh.surface_get_arrays(0)[Mesh.ARRAY_TEX_UV]
	var verts: PackedVector2Array = l._terr_mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	check(verts[0] == Vector2(m.territory_chunks.keys()[0]) * 32.0 and uvs[0] == Vector2(verts[0].x + verts[0].y, 0)
		and uvs[3 * 4].y == 1.0, "vertices in tiles, UV x + y and the kind (ground 0, striped border 1)")
	var builds: int = l.mesh_builds
	l.redraw(Vector2(60, 90), 4.0)
	await get_tree().process_frame
	check(l.mesh_builds == builds and l.territory_quads == Vector2i(3, 10), "panning keeps the mesh (only its transform moves)")
	l.redraw(Vector2(60, 90), 0.5)
	await get_tree().process_frame
	check(l.mesh_builds == builds + 1 and l.territory_striped == [true, false] and l._terr_mesh.surface_get_arrays(0)[Mesh.ARRAY_TEX_UV][3 * 4].y == 2.0,
		"zoomed far out the border is a plain line (old limit 32 px a chunk >= 4 bands), built again: %s" % [l.territory_striped])
	var mat := l.territory.material as ShaderMaterial
	check(is_equal_approx(float(mat.get_shader_parameter("ground_period")), MapLayers.stripe_period(0.5))
		and is_equal_approx(float(mat.get_shader_parameter("border_period")), 5.0 * 2.0 / 0.5),
		"the shader gets the old periods: ground %s, border %s" % [mat.get_shader_parameter("ground_period"), mat.get_shader_parameter("border_period")])
	# The colours: the old two draws one over the other.
	var gs: Color = mat.get_shader_parameter("ground_stripe")
	check(is_equal_approx(gs.a, 0.26 + 0.1 * 0.74) and is_equal_approx(gs.r, 0.9), "a ground stripe is the stripe over the wash: %s" % gs)
	var bs: Color = mat.get_shader_parameter("border_stripe")
	check(is_equal_approx(bs.a, 0.85 + 0.8 * 0.15) and absf(bs.r - (0.9 * 0.85 + 0.12 * 0.8 * 0.15) / bs.a) < 1e-5,
		"a border stripe is the red over the dark band: %s" % bs)

	# Layers kept apart: a territory change draws the territory layer, not the shade.
	l.redraw(Vector2(48, 80), 4.0)
	await get_tree().process_frame
	var shade0 := _drawn(l, "shade")
	var terr0 := _drawn(l, "territory")
	m.handle({"t": "terr", "part": 1, "parts": 1, "si": si, "l": [[1, 2, 2, 2, 3, 2]]})
	await _settle(l, Vector2(48, 80), 4.0)
	check(_drawn(l, "territory") == terr0 + 1 and _drawn(l, "shade") == shade0 and l.territory_quads == Vector2i(3, 8),
		"new territories draw their layer again, not the shade: territory +%d shade +%d, %s" % [_drawn(l, "territory") - terr0, _drawn(l, "shade") - shade0, l.territory_quads])
	# ... and the reverse: what radars see, pollution, walking: the shade only.
	shade0 = _drawn(l, "shade")
	terr0 = _drawn(l, "territory")
	m.handle({"t": "mtr", "si": si, "part": 1, "parts": 1, "l": [], "cov": [0, 0, 1]})
	await _settle(l, Vector2(48, 80), 4.0)
	m.handle({"t": "chart", "cx": 1, "cy": 2, "n": 1, "pal": [[20, 220, 40]], "px": [0], "ov": [], "pol": 500})
	await _settle(l, Vector2(48, 80), 4.0)
	l.character_at = Vector2(900, 900)
	await _settle(l, Vector2(48, 80), 4.0)
	check(_drawn(l, "shade") >= shade0 + 2 and _drawn(l, "territory") == terr0,
		"coverage, pollution and walking draw the shade again, not the territories: shade +%d territory +%d" % [_drawn(l, "shade") - shade0, _drawn(l, "territory") - terr0])

	# Unseen chunks: one rectangle a run along a row (from the charted chunks, fewer than the view's).
	for c in [Vector2i(-2, 2), Vector2i(-1, 2), Vector2i(0, 2), Vector2i(2, 2)]:
		m.handle({"t": "chart", "cx": c.x, "cy": c.y, "n": 1, "pal": [[20, 220, 40]], "px": [0], "ov": []})
	# Coverage that sees none of them (a radar far off).
	m.handle({"t": "mtr", "si": si, "part": 1, "parts": 1, "l": [], "cov": [100, 100, 1]})
	l.redraw(Vector2(16, 80), 2.0)
	await get_tree().process_frame
	# Charted: (1,2) from above, (-2..0, 2) and (2, 2): runs (-2..2) as one row of five: one rectangle.
	check(l.unseen_runs == 1, "five unseen chunks in a row: one rectangle (%d)" % l.unseen_runs)
	m.handle({"t": "mtr", "si": si, "part": 1, "parts": 1, "l": [], "cov": [0, 2, 0]})
	l.redraw(Vector2(16, 80), 2.0)
	await get_tree().process_frame
	check(l.unseen_runs == 2, "one seen in the middle splits the row in two (%d)" % l.unseen_runs)
	l.redraw(Vector2(16, 80), 64.0)  # few view chunks: the view's chunks are walked instead
	await get_tree().process_frame
	check(l.unseen_runs >= 1, "up close the view's chunks are walked (%d)" % l.unseen_runs)

	# The old limits: more than STRIPED_CHUNKS chunks in view: the wash only; fewer in view (zoomed
	# in over the same many) striped without counting.
	var many: Array = []
	for y in 60:
		for x in 60:
			many.append(x)
			many.append(y)
	m.handle({"t": "terr", "part": 1, "parts": 1, "si": si, "l": [many]})
	l.size = Vector2(1000, 1000)
	l.redraw(Vector2(960, 960), 0.4)
	await get_tree().process_frame
	check(l.territory_quads.x == 3600 and l.territory_striped[0] == false, "3,600 chunks in view: the wash only (%s)" % [l.territory_striped])
	l.redraw(Vector2(960, 960), 8.0)
	await get_tree().process_frame
	check(l.territory_striped[0] == true, "zoomed in over them: striped (%s)" % [l.territory_striped])
	check(m.territory_edges.size() / 2 == 240 and l.territory_quads.y == 240, "a 60x60 block has 240 border edges (%s)" % [l.territory_quads])

	# --map-territory=old: the shade draws them as before, the new layer nothing.
	MapLayers.territory_shader = false
	shade0 = _drawn(l, "shade")
	m.handle({"t": "terr", "part": 1, "parts": 1, "si": si, "l": [[1, 2]]})
	await _settle(l, Vector2(960, 960), 8.0)
	check(_drawn(l, "shade") == shade0 + 1 and l.territory_quads == Vector2i.ZERO, "old: a territory change draws the shade again, no mesh")
	MapLayers.territory_shader = true
	# Gone: nothing drawn.
	m.handle({"t": "terr", "part": 1, "parts": 1, "si": si, "l": []})
	await _settle(l, Vector2(960, 960), 8.0)
	check(l.territory_quads == Vector2i.ZERO, "no territories: no quads")
	l.queue_free()
	await get_tree().process_frame
	print("map_territory_test: %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	get_tree().quit(1 if fails > 0 else 0)
