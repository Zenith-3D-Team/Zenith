extends SceneTree
## alt-broken: the menu's server start links the bridge into the server's mods folder (bridge_link.gd
## put). A plain copy of the bridge left there (tools/belt_view_check.py's sync_mod made one in the main
## checkout for walk_bench) was kept: `rmdir` without /s removes only links, so the owner's server ran that old
## bridge, which sent `eprops` whole (84 KB, over UDP's limit: no underground reaches, no inserter arrows) and no
## splitter priorities. Now the copy is moved to mods-replaced (nothing deleted) and the link made;
## `--server-mod-copy=keep` keeps the old behaviour.
## 1) keep: the copy stays and is what the folder holds.
## 2) default: the folder now shows the checkout's mod (edits too), the copy kept whole in mods-replaced.
## 3) again: the link stays, nothing more moved.
## 4) The start of a world never depends on a program that can be started, and what works is never taken away before the
##    new one is there: an old link, a link that leads nowhere, no link possible (a copy), nothing possible, the bridge
##    itself gone, a crash half way, names with accents, spaces and other scripts, a library from before link_make.

const BridgeLink := preload("res://scripts/menu/bridge_link.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")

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

	# macOS's hidden copy of a quarantined app has no folders beside it: that is said, not "unpack it again".
	var hidden := BridgeLink.put(link, tmp.path_join("AppTranslocation/x/d/mod/factorio-3d-bridge"), aside)
	check(hidden.contains("xattr -dr com.apple.quarantine"), "a translocated app says how to lift the quarantine (%s)" % hidden)

	# 1) --server-mod-copy=keep: as before, the copy stays where it is.
	var err := BridgeLink.put(link, target, aside, true)
	check(err == "", "keep: no error (%s)" % err)
	check(_read(link.path_join("control.lua")) == "-- a stale copy\n", "keep: the copy stays in the mods folder")
	check(not DirAccess.dir_exists_absolute(aside.path_join("factorio-3d-bridge-1")), "keep: nothing moved aside")

	# 2) default: the copy moves aside whole and the folder links the checkout's mod.
	err = BridgeLink.put(link, target, aside)
	check(err == "", "default: no error (%s)" % err)
	check(_read(link.path_join("control.lua")) == "-- the checkout's\n",
			"default: the mods folder shows the checkout's mod, not the copy (got %s)" % _read(link.path_join("control.lua")).strip_edges())
	check(_read(aside.path_join("factorio-3d-bridge-1/control.lua")) == "-- a stale copy\n", "default: the copy kept whole in mods-replaced")
	_write(target.path_join("control.lua"), "-- edited\n")
	check(_read(link.path_join("control.lua")) == "-- edited\n", "default: an edit to the checkout's mod is what the server reads")

	# 3) a second start: the link is made again, nothing else moves, the checkout's mod untouched.
	err = BridgeLink.put(link, target, aside)
	check(err == "" and _read(link.path_join("control.lua")) == "-- edited\n", "again: still linked (%s)" % err)
	check(not DirAccess.dir_exists_absolute(aside.path_join("factorio-3d-bridge-2")), "again: nothing more moved aside")
	check(_read(target.path_join("control.lua")) == "-- edited\n", "again: the checkout's mod keeps its file")

	for old_library in [false, true]:
		BridgeLink._old_library_for_test = old_library
		for named in ["plain", "Ünser Spiel (2) & 世界's"]:
			_places(tmp.path_join("%s %s" % [named, old_library]), "%s, %s library" % [named, "old" if old_library else "new"])
	BridgeLink._old_library_for_test = false

	# Clean up: the link goes as a link (never through it), then the plain files and folders one by one.
	SafeDelete.remove_tree(link)
	check(not DirAccess.dir_exists_absolute(link) and FileAccess.file_exists(target.path_join("control.lua")),
			"clean-up: the link removed as a link, its target intact")
	for f in [target.path_join("control.lua"), aside.path_join("factorio-3d-bridge-1/control.lua")]:
		DirAccess.remove_absolute(f)
	SafeDelete.remove_tree(tmp)

	print("server_mod_link_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)


func _bridge(folder: String, version: String, text: String) -> void:
	_write(folder.path_join("info.json"), "{\"name\": \"factorio-3d-bridge\", \"version\": \"%s\"}" % version)
	_write(folder.path_join("control.lua"), text)
	_write(folder.path_join("locale/en/locale.cfg"), "[x]")


## What is in the mods folder besides the bridge, and in mods-replaced.
func _left(top: String) -> Array:
	return Array(DirAccess.get_directories_at(top.path_join("mods"))).filter(func(d: String) -> bool: return d != "factorio-3d-bridge") \
		+ Array(DirAccess.get_directories_at(top.path_join("mods-replaced")))


func _places(top: String, name: String) -> void:
	var target := top.path_join("Zenith/mod/factorio-3d-bridge")
	var older := top.path_join("Zenith 0.3.3/mod/factorio-3d-bridge")
	var link := top.path_join("mods/factorio-3d-bridge")
	var aside := top.path_join("mods-replaced")
	_bridge(target, "2", "this one")
	_bridge(older, "1", "older")
	DirAccess.make_dir_recursive_absolute(link.get_base_dir())
	var runs := func() -> String: return _read(link.path_join("control.lua"))
	# Nothing there, then an old place.
	check(BridgeLink._make(link, older) == "" and runs.call() == "older" and SafeDelete.is_link(link), "%s: a link is made" % name)
	var err := BridgeLink.put(link, target, aside)
	check(err == "" and runs.call() == "this one" and BridgeLink.shows(link, target) and _left(top) == [], "%s: a link to an old place leads to this one: %s %s" % [name, err, _left(top)])
	check(_read(older.path_join("control.lua")) == "older" and _read(older.path_join("locale/en/locale.cfg")) == "[x]", "%s: what the old link led to is as it was" % name)
	# Right already: nothing is made, so nothing can fail.
	BridgeLink._refuse_for_test = "not today"
	check(BridgeLink.put(link, target, aside) == "" and SafeDelete.is_link(link), "%s: a link that is right needs nothing" % name)
	# No link possible: an old link, then nothing there: a copy, and no older bridge is run.
	SafeDelete.remove_tree(link)
	BridgeLink._refuse_for_test = ""
	BridgeLink._make(link, older)
	BridgeLink._refuse_for_test = "not today"
	err = BridgeLink.put(link, target, aside)
	check(err == "" and runs.call() == "this one" and not SafeDelete.is_link(link) and _read(link.path_join("locale/en/locale.cfg")) == "[x]" and _left(top) == [],
		"%s: no link can be made: the bridge is copied: %s %s" % [name, err, _left(top)])
	_write(target.path_join("control.lua"), "newer")
	check(BridgeLink.put(link, target, aside) == "" and runs.call() == "newer" and _left(top) == [], "%s: and copied anew at the next start, the last copy not kept" % name)
	# Links again: Zenith's own copy goes.
	BridgeLink._refuse_for_test = ""
	check(BridgeLink.put(link, target, aside) == "" and SafeDelete.is_link(link) and _left(top) == [], "%s: a link again when it can be" % name)
	# Leads nowhere.
	SafeDelete.remove_tree(link)
	BridgeLink._make(link, older)
	SafeDelete.remove_tree(older)
	check(not DirAccess.dir_exists_absolute(link.path_join("locale")) and SafeDelete.is_link(link), "%s: (a link that leads nowhere)" % name)
	err = BridgeLink.put(link, target, aside)
	check(err == "" and runs.call() == "newer" and _left(top) == [], "%s: a link that leads nowhere is replaced: %s %s" % [name, err, _left(top)])
	# A crash half way left the new one beside it.
	_write((link + BridgeLink.NEW).path_join(BridgeLink.COPIED), "half")
	SafeDelete.remove_tree(link)
	check(BridgeLink.put(link, target, aside) == "" and runs.call() == "newer" and _left(top) == [], "%s: what a crash left is cleared: %s" % [name, _left(top)])
	# Zenith's own mod isn't there: said, and what is there stays.
	err = BridgeLink.put(link, top.path_join("gone"), aside)
	check(err.contains("missing") and err.contains("Unpack") and runs.call() == "newer", "%s: this Zenith's mod is gone: said, nothing taken away: %s" % [name, err])
	# Neither link nor copy: a file stands where the new one is made.
	SafeDelete.remove_tree(link)
	_bridge(link, "2", "a copy by hand")
	_write(link + BridgeLink.NEW, "in the way")
	BridgeLink._refuse_for_test = "not today"
	check(BridgeLink.put(link, target, aside) == "" and runs.call() == "a copy by hand", "%s: nothing can be made: the one there is run, of the same version" % name)
	_bridge(link, "1", "an old copy")
	err = BridgeLink.put(link, target, aside)
	check(err.contains("try again") and not err.contains("|") and runs.call() == "an old copy", "%s: an old one isn't run unsaid, and stays: %s" % [name, err])
	DirAccess.remove_absolute(link + BridgeLink.NEW)
	BridgeLink._refuse_for_test = ""
	check(BridgeLink.put(link, target, aside) == "" and SafeDelete.is_link(link) and _read(aside.path_join("factorio-3d-bridge-1/control.lua")) == "an old copy",
		"%s: a copy by hand is kept in mods-replaced" % name)
	SafeDelete.remove_tree(link)
	check(_read(target.path_join("control.lua")) == "newer", "%s: the link goes as a link" % name)
