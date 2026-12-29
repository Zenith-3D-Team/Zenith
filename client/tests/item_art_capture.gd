extends SceneTree
## Capture 3D item before/after shots through Zenith's real ModelPreview (model_preview.gd).
const ItemModels := preload("res://scripts/world/item_models.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const Preview := preload("res://scripts/ui/factorio/model_preview.gd")

var pv: Preview
var out_dir := ""
var new_dir := ""
var items := PackedStringArray()
var shots := PackedStringArray()
var failed := false


func arg(key: String) -> String:
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--" + key + "="):
			return a.trim_prefix("--" + key + "=")
	return ""


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	out_dir = arg("out")
	new_dir = arg("new-dir")
	items = arg("items").split(",", false)
	shots = arg("shots").split(",", false)
	if shots.is_empty():
		shots = PackedStringArray(["before", "after"])
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], "", true)
	ModelPacks.wait()

	pv = Preview.new()
	pv.size = Vector2(512, 512)
	pv.turning = false
	pv.viewport.size = Vector2i(512, 512)
	pv.viewport.scaling_3d_scale = 1.0
	root.add_child(pv)
	for _i in 4:
		await process_frame

	for item_name: String in items:
		var folder := out_dir.path_join(item_name)
		DirAccess.make_dir_recursive_absolute(folder)
		if shots.has("before"):
			var old_path := "res://assets/models/packs/placeholders/items/%s.glb" % item_name
			await _capture(item_name, old_path, folder.path_join("before.png"))
		if shots.has("after"):
			var new_path := new_dir.path_join("%s.glb" % item_name)
			await _capture(item_name, new_path, folder.path_join("after.png"))

	pv.show_model("")
	pv.queue_free()
	await process_frame
	quit(1 if failed else 0)


func _capture(item_name: String, path: String, dest: String) -> void:
	pv.show_item("")
	await process_frame
	pv.show_item(item_name, path)
	for _i in 8:
		await process_frame
	var img: Image = pv.viewport.get_texture().get_image()
	if img == null or img.is_empty():
		print("FAIL capture empty: ", item_name, " ", path)
		failed = true
		return
	var err := img.save_png(dest)
	if err != OK:
		print("FAIL save_png: ", dest, " err=", err)
		failed = true
	else:
		print("Saved ", dest)
