extends RefCounted
## The bridge mod in a server's mods folder: a link to this Zenith's own (Paths.mod_dir), looked at before every start of
## a server. A server folder is kept across updates (paths.gd), so an old link may lead to an older version's mod or to a
## folder deleted since, and a plain folder there (a copy, as test tools made before: `sync_mod` in
## tools/belt_view_check.py) would be the bridge that server runs from then on, whatever this Zenith has.
##
## - A link that is right already is left alone.
## - The new link is made beside the old one and only then takes its name, so at any moment a working bridge is there.
## - No other program is started for it (menu_core_native.cpp link_make): a Zenith in which Windows refused to start
##   cmd.exe could start no world. When no link can be made the bridge is copied, and the log says so.
## - A link is recognised and removed as a link, never what it leads to.

const SafeDelete := preload("res://scripts/safe_delete.gd")
const SaveFiles := preload("res://scripts/menu/save_files.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")

const NAME := "factorio-3d-bridge"
## Beside the link while the new one is made.
const NEW := ".zenith-new"
## In a copy Zenith made itself: replaced without being kept.
const COPIED := "copied-by-zenith.txt"
const COPIED_TEXT := "Zenith copied this folder here because it couldn't make a link. It is replaced the next time a world starts.\n"

## For tests: why no link can be made ("" they can), and whether as with a native library that can't.
static var _refuse_for_test := ""
static var _old_library_for_test := false


## Puts `target` into the mods folder as `link`. A plain folder there that isn't Zenith's own copy goes to `aside` as
## factorio-3d-bridge-<n> (nothing deleted), unless `keep_copy` (--server-mod-copy=keep: it stays and is run). "" when a
## bridge to run is there, else what the player can do. Worker thread.
static func put(link: String, target: String, aside: String, keep_copy := false) -> String:
	link = link.replace("\\", "/").trim_suffix("/")
	target = target.replace("\\", "/").trim_suffix("/")
	var fresh := link + NEW
	_clear(fresh, aside)  # (a crash left it)
	var is_link := SafeDelete.is_link(link)
	if is_link and shows(link, target):
		return ""
	var folder := not is_link and DirAccess.dir_exists_absolute(link)
	if folder and keep_copy and not _ours(link):
		print("server: keeping the bridge copy in %s (--server-mod-copy=keep)" % link)
		return ""
	if not DirAccess.dir_exists_absolute(target):
		# macOS runs a downloaded app that still has its quarantine mark from a copy of the app alone, elsewhere.
		if target.contains("/AppTranslocation/"):
			return ("macOS started Zenith.app from a hidden copy, away from the folders beside it (mod, server).\n"
				+ "Close Zenith, open Terminal in the unpacked Zenith folder, run\n    xattr -dr com.apple.quarantine .\nand start Zenith again.")
		return "A part of Zenith is missing: the folder %s.\nUnpack Zenith's download again into a new folder and start it from there. Your worlds stay." % target
	var why := _make(fresh, target)
	if why != "":
		print("server: no link to the bridge could be made in %s (%s): copying it instead" % [link.get_base_dir(), why])
		_clear(fresh, aside)
		why = _copy(target, fresh)
	if why == "":
		why = _swap(fresh, link, target, aside)
	if why == "":
		return ""
	_clear(fresh, aside)
	# The one that was there is there still. It will do when it is of this version.
	if _version(link) != "" and _version(link) == _version(target):
		print("server: the bridge in %s stays as it is: %s" % [link, why])
		return ""
	return ("Zenith couldn't put its mod into the folder %s, which the world needs: %s.\nClose Factorio and any other Zenith, make sure the disk isn't full, "
		+ "and try again. If it still doesn't work, pick another server data folder in Settings → Factorio.") % [link.get_base_dir(), why.trim_suffix(".")]


## Whether the link leads to `target` (that very folder, by whatever way).
static func shows(link: String, target: String) -> bool:
	var dir := DirAccess.open(target)
	return dir != null and DirAccess.dir_exists_absolute(link) and dir.is_equivalent(link, target)


static func _swap(fresh: String, link: String, target: String, aside: String) -> String:
	var old := ""
	var kept := false
	if SafeDelete.is_link(link) or DirAccess.dir_exists_absolute(link):
		DirAccess.make_dir_recursive_absolute(aside)
		kept = not SafeDelete.is_link(link) and not _ours(link)
		old = _free(aside)
		if DirAccess.rename_absolute(link, old) != OK:
			if kept or not DirAccess.dir_exists_absolute(fresh):
				return "the copy of it there can't be moved to %s" % old
			SafeDelete.remove_tree(link)  # (a link alone, or Zenith's copy: the new one is ready beside it)
			old = ""
	if DirAccess.rename_absolute(fresh, link) != OK:
		if old != "":
			DirAccess.rename_absolute(old, link)
		return "the folder can't be written to"
	if kept:
		print("server: the mods folder had a copy of the bridge, not a link to %s: moved it to %s" % [target, old])
	elif old != "":
		SafeDelete.remove_tree(old)
	return ""


## "" or why there is no link; then nothing is at `link`.
static func _make(link: String, target: String) -> String:
	if _refuse_for_test != "":
		return _refuse_for_test
	var why := ""
	var nat := SaveFiles._native()
	if nat != null and nat.has_method("link_make") and not _old_library_for_test:
		why = str(nat.call("link_make", link, target))
	elif OS.get_name() == "Windows":
		var out: Array = []  # (a library from before link_make)
		if OS.execute("cmd.exe", ["/c", "mklink", "/J", link.replace("/", "\\"), target.replace("/", "\\")], out) != 0:
			why = "\n".join(out).strip_edges()
			why = why if why != "" else "Windows didn't start cmd.exe"
	else:
		var dir := DirAccess.open(link.get_base_dir())
		var said := dir.create_link(target, link) if dir != null else ERR_CANT_OPEN
		why = "" if said == OK else error_string(said)
	if why == "" and not shows(link, target):
		why = "the link leads nowhere"
	return why


static func _copy(from: String, to: String) -> String:
	var said := DirAccess.make_dir_recursive_absolute(to)
	if said == OK:
		var note := FileAccess.open(to.path_join(COPIED), FileAccess.WRITE)  # first: half a copy is Zenith's too
		if note == null:
			said = FileAccess.get_open_error()
		else:
			note.store_string(COPIED_TEXT)
			note.close()
			said = _copy_files(from, to)
	return "" if said == OK else "it can't be written there (%s)" % error_string(said).to_lower()


static func _copy_files(from: String, to: String) -> Error:
	for file in DirAccess.get_files_at(from):
		var said := DirAccess.copy_absolute(from.path_join(file), to.path_join(file))
		if said == OK and not SafeFile.is_whole(to.path_join(file), FileAccess.get_size(from.path_join(file))):
			said = ERR_FILE_CANT_WRITE  # (a full disk: Godot copies nothing and says OK)
		if said != OK:
			return said
	for sub in DirAccess.get_directories_at(from):
		var said := DirAccess.make_dir_absolute(to.path_join(sub))
		if said == OK:
			said = _copy_files(from.path_join(sub), to.path_join(sub))
		if said != OK:
			return said
	return OK


## A copy Zenith made itself, or an empty folder.
static func _ours(folder: String) -> bool:
	return FileAccess.file_exists(folder.path_join(COPIED)) \
		or (DirAccess.get_files_at(folder).is_empty() and DirAccess.get_directories_at(folder).is_empty())


static func _clear(path: String, aside: String) -> void:
	if SafeDelete.is_link(path) or (DirAccess.dir_exists_absolute(path) and _ours(path)):
		SafeDelete.remove_tree(path)
	elif DirAccess.dir_exists_absolute(path):
		DirAccess.make_dir_recursive_absolute(aside)
		DirAccess.rename_absolute(path, _free(aside))


static func _free(aside: String) -> String:
	var n := 1
	while DirAccess.dir_exists_absolute(aside.path_join("%s-%d" % [NAME, n])) or SafeDelete.is_link(aside.path_join("%s-%d" % [NAME, n])):
		n += 1
	return aside.path_join("%s-%d" % [NAME, n])


static func _version(folder: String) -> String:
	var file := folder.path_join("info.json")
	if not FileAccess.file_exists(file):
		return ""
	var json := JSON.new()
	return str(json.data.get("version", "")) if json.parse(FileAccess.get_file_as_string(file)) == OK and json.data is Dictionary else ""
