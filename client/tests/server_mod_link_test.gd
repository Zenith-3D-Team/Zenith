extends SceneTree
## alt-broken: the menu's server start links the bridge into the server's mods folder (server_launcher.gd
## link_bridge). A plain copy of the bridge left there (tools/belt_view_check.py's sync_mod made one in the main
## checkout for walk_bench) was kept: `rmdir` without /s removes only links, so the owner's server ran that old
## bridge, which sent `eprops` whole (84 KB, over UDP's limit: no underground reaches, no inserter arrows) and no
## splitter priorities. Now the copy is moved to mods-replaced (nothing deleted) and the link made;
## `--server-mod-copy=keep` keeps the old behaviour.
## 1) keep: the copy stays and is what the folder holds.
## 2) default: the folder now shows the checkout's mod (edits too), the copy kept whole in mods-replaced.
## 3) again: the link stays, nothing more moved.

const ServerLauncher := preload("res://scripts/menu/server_launcher.gd")

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _read(path: String) -> String:
	return FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else "<missing>"


func _initialize() -> void:
	var tmp := OS.get_temp_dir().replace("\\", "/").path_join("zenith-tests/server-mod-link-%d" % OS.get_process_id())
	var target := tmp.path_join("mod/factorio-3d-bridge")
	var link := tmp.path_join("data/mods/factorio-3d-bridge")
	var aside := tmp.path_join("data/mods-replaced")
	_write(target.path_join("control.lua"), "-- the checkout's\n")
	_write(link.path_join("control.lua"), "-- a stale copy\n")

	# 1) --server-mod-copy=keep: as before, the copy stays where it is.
	var err := ServerLauncher.link_bridge(link, target, aside, true)
	check(err == "", "keep: no error (%s)" % err)
	check(_read(link.path_join("control.lua")) == "-- a stale copy\n", "keep: the copy stays in the mods folder")
	check(not DirAccess.dir_exists_absolute(aside.path_join("factorio-3d-bridge-1")), "keep: nothing moved aside")

	# 2) default: the copy moves aside whole and the folder links the checkout's mod.
	err = ServerLauncher.link_bridge(link, target, aside)
	check(err == "", "default: no error (%s)" % err)
	check(_read(link.path_join("control.lua")) == "-- the checkout's\n",
			"default: the mods folder shows the checkout's mod, not the copy (got %s)" % _read(link.path_join("control.lua")).strip_edges())
	check(_read(aside.path_join("factorio-3d-bridge-1/control.lua")) == "-- a stale copy\n", "default: the copy kept whole in mods-replaced")
	_write(target.path_join("control.lua"), "-- edited\n")
	check(_read(link.path_join("control.lua")) == "-- edited\n", "default: an edit to the checkout's mod is what the server reads")

	# 3) a second start: the link is made again, nothing else moves, the checkout's mod untouched.
	err = ServerLauncher.link_bridge(link, target, aside)
	check(err == "" and _read(link.path_join("control.lua")) == "-- edited\n", "again: still linked (%s)" % err)
	check(not DirAccess.dir_exists_absolute(aside.path_join("factorio-3d-bridge-2")), "again: nothing more moved aside")
	check(_read(target.path_join("control.lua")) == "-- edited\n", "again: the checkout's mod keeps its file")

	# Clean up: the link goes as a link (never through it), then the plain files and folders one by one.
	ServerLauncher._unlink(link)
	check(not DirAccess.dir_exists_absolute(link) and FileAccess.file_exists(target.path_join("control.lua")),
			"clean-up: the link removed as a link, its target intact")
	for f in [target.path_join("control.lua"), aside.path_join("factorio-3d-bridge-1/control.lua")]:
		DirAccess.remove_absolute(f)
	for d in [target, tmp.path_join("mod"), aside.path_join("factorio-3d-bridge-1"), aside, tmp.path_join("data/mods"),
			tmp.path_join("data"), tmp]:
		DirAccess.remove_absolute(d)

	print("server_mod_link_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)
