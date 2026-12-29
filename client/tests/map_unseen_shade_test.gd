extends SceneTree
## The map's "not seen now" shade on pictures that came back from memory or the disk cache, which the mod then
## answers only with `same` (audit F110): after another surface and back, and on a join.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/map_unseen_shade_test.gd

const TestEnv := preload("res://tests/test_env.gd")
var UiModel: Script
var MapCache: Script
var MapLayers: Script

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("PASS: " if ok else "FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("map_unseen_shade_test")
	UiModel = load("res://scripts/ui/factorio/ui_model.gd")
	MapCache = load("res://scripts/ui/factorio/map_cache.gd")
	MapLayers = load("res://scripts/ui/factorio/map_layers.gd")
	create_timer(120.0).timeout.connect(func() -> void:
		print("FAIL: timed out (a script error?)")
		quit(1))
	_run.call_deferred()


## A model, its map store and a map view's layers, on surface 1, the radars' reach known and empty.
func _map(dir: String) -> Dictionary:
	var model = UiModel.new()
	var cache = MapCache.new(model)
	model.set_character_surface(1)
	cache.configure_disk("unseen", 1, "", dir)
	var layers = MapLayers.new()
	layers.size = Vector2(512, 512)
	root.add_child(layers)
	layers.model = model
	model.map_changed.connect(layers._on_chart)
	model.map_surfaces_changed.connect(layers._on_surface)
	layers.character_at = Vector2(100000, 100000)
	model.map_coverage_known = true
	var canvas := Control.new()
	canvas.size = layers.size
	canvas.draw.connect(func() -> void: layers._draw_unseen(canvas))
	root.add_child(canvas)
	return {"model": model, "cache": cache, "layers": layers, "canvas": canvas}


## How many runs of chunks the layers dim now.
func _shaded(map: Dictionary) -> int:
	map.model.map_coverage_known = true
	map.layers._on_roboports()  # (the coverage again, as a `cov` from the mod has it)
	map.layers.unseen_runs = 0
	map.canvas.queue_redraw()
	for i in 3:
		await process_frame
	return map.layers.unseen_runs


func _picture(map: Dictionary) -> void:
	var image := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	image.fill(Color.GREEN)
	map.model.handle({"t": "chart", "si": 1, "cx": 0, "cy": 0, "n": 8, "st": 5, "_img": image})


func _same(map: Dictionary) -> void:
	map.model.handle({"t": "chart", "si": 1, "cx": 0, "cy": 0, "n": 8, "st": 5, "same": 1})


func _run() -> void:
	var dir := "user://map_unseen_shade_test"
	var map := _map(dir)
	_picture(map)
	check(await _shaded(map) == 1, "a chunk charted and out of the radars' reach is shaded")
	map.model.set_map_surface(2)
	check(await _shaded(map) == 0, "another surface has none of it")
	map.model.set_map_surface(1)
	_same(map)
	check(await _shaded(map) == 1, "back again, the mod answering `same`: still shaded")
	map.cache.flush_disk(true)
	map.cache.wait_disk_flush()
	map.layers.free()
	map.canvas.free()
	var joined := _map(dir)
	_same(joined)
	check(await _shaded(joined) == 1, "on a join, with the picture from the disk: shaded")
	joined.layers.free()
	joined.canvas.free()
	TestEnv.clean()
	print("map_unseen_shade_test: %d failures" % fails)
	quit(1 if fails > 0 else 0)
