extends RefCounted
## Deletes a folder and everything in it without ever going through a link. DirAccess.get_directories_at
## lists a junction or symlink as a plain folder, so a delete that recursed into one emptied its target
## (a mod folder, the player's Factorio folder). Here a link, the folder itself or one inside it, is
## removed alone: DirAccess.remove_absolute removes the link (RemoveDirectory on Windows), never what it
## points at. The same rule as tools/safe_delete.py. Used by addon_loader.gd and model_packs.gd.


## Removes `path` and what it holds; a link there (or under it) loses the link only.
static func remove_tree(path: String) -> void:
	remove_tree_checked(path)


## Removes `path` and what it holds without following links; returns true only if `path` no longer exists.
static func remove_tree_checked(path: String) -> bool:
	path = path.replace("\\", "/").trim_suffix("/")
	if path == "":
		return false
	if is_link(path):
		DirAccess.remove_absolute(path)
		return not _exists(path)
	if not DirAccess.dir_exists_absolute(path):
		return not FileAccess.file_exists(path)
	var dir := DirAccess.open(path)
	if dir != null:
		for d in DirAccess.get_directories_at(path):
			var child := path.path_join(d)
			if dir.is_link(d):
				DirAccess.remove_absolute(child)
			else:
				remove_tree_checked(child)
		dir = null
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	DirAccess.remove_absolute(path)
	return not _exists(path)


static func _exists(path: String) -> bool:
	return is_link(path) or DirAccess.dir_exists_absolute(path) or FileAccess.file_exists(path)


## Whether `path` is a junction or symlink (asked of the folder holding it).
static func is_link(path: String) -> bool:
	path = path.replace("\\", "/").trim_suffix("/")
	var parent := DirAccess.open(path.get_base_dir())
	if parent != null:
		return parent.is_link(path.get_file())
	# Windows may not open a folder with a very long path, yet can tell what is in it.
	var any := DirAccess.open("user://")
	return any != null and any.is_link(path)
