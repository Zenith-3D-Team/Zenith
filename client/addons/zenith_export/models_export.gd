@tool
extends EditorExportPlugin
## Entity models (the built-in packs' res://assets/models/packs/<pack>/<name>.glb) go into an
## exported game as the .glb files themselves instead of their imported scenes. model_library.gd
## parses a .glb on a worker thread and keeps its arrays on the CPU; from an imported scene it could
## only merge the meshes by reading them back from the GPU on the main thread, 20-250 ms per model's
## first appearance (D6). The packs' pack.json files go in through the presets' *.json filter
## (model_packs.gd lists them). Item models (a pack's items/ folder, Placeholders' for the built-in
## ones) go in both ways (walk-t9): their imported scenes as before and their .glb files beside them, so a
## PBR item is read from its .glb on a job thread with its arrays kept on the CPU (item_models.gd), as in the
## editor, instead of from its scene on the main thread (12-25 ms each first time while walking, walk-4k);
## plain ones still read their scenes (on a job thread). ZENITH_EXPORT_ITEM_GLB=0: item scenes only, as before.

const DIR := "res://assets/models/"


func _get_name() -> String:
	return "ZenithModels"


static func ships_raw(path: String) -> bool:
	# Every pack's folder (packs/<pack>/), but not its items/ (nor the old assets/models/items/).
	return path.begins_with(DIR) and not path.begins_with(DIR + "items/") and not path.contains("/items/") \
		and path.get_extension().to_lower() in ["glb", "gltf"]


## A built-in item model (packs/<pack>/items/<name>.glb): shipped as its .glb too, its scene kept.
static func ships_item_glb(path: String) -> bool:
	return path.begins_with(DIR + "packs/") and path.contains("/items/") and path.get_extension().to_lower() == "glb" and OS.get_environment("ZENITH_EXPORT_ITEM_GLB") != "0"


func _export_file(path: String, _type: String, _features: PackedStringArray) -> void:
	if ships_item_glb(path):
		add_file(path, FileAccess.get_file_as_bytes(path), false)
		return  # (no skip(): the imported scene goes in too)
	if not ships_raw(path):
		return
	add_file(path, FileAccess.get_file_as_bytes(path), false)
	skip()
