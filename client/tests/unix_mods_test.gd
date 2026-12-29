extends SceneTree
## A save's mods are linked on Linux and macOS, and names reach programs as they are (public issue #29).
## 1) server_launcher.gd _symlink_mods with real folders and links (run on any PC that can make symlinks).
## 2) programs.gd as_given: the one text Godot builds for a shell off Windows (os_unix.cpp OS_Unix::execute), given to a real
##    sh (Git's on Windows). Only printf and echo are ever run.

const ServerLauncher := preload("res://scripts/menu/server_launcher.gd")
const Programs := preload("res://scripts/menu/programs.gd")
const ModChoices := preload("res://scripts/menu/mod_choices.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")
const SaveFiles := preload("res://scripts/menu/save_files.gd")

var passes := 0
var fails := 0
var _files := false  # whether this PC makes file symlinks


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


func _write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _initialize() -> void:
	var tmp := OS.get_temp_dir().replace("\\", "/").path_join("zenith-tests/unix-mods-%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(tmp)
	_names(tmp)
	_links(tmp)
	_texts()
	_missing(tmp)
	SafeDelete.remove_tree(tmp)
	print("unix_mods_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)


## The text OS_Unix::execute makes of a program and its arguments, `quote` applied to each.
func _godot_text(program: String, args: PackedStringArray, quote: bool) -> String:
	var text := "\"" + (Programs.as_given(program) if quote else program) + "\""
	for arg in args:
		text += " \"" + (Programs.as_given(arg) if quote else arg) + "\""
	return text


func _names(tmp: String) -> void:
	var windows := OS.get_name() == "Windows"
	var sh := "/bin/sh"
	if windows:
		sh = OS.get_environment("ProgramFiles").replace("\\", "/").path_join("Git/usr/bin/sh.exe")
		if not FileAccess.file_exists(sh):
			print("unix_mods_test: no sh at %s; the names part is NOT RUN" % sh)
			return
	var names := PackedStringArray(["$HOME", "${HOME}", "$(echo changed)", "`echo changed`", "a \"quoted\" name", "one \" quote",
		"back\\slash", "\\$HOME", "ends in\\", "  two  spaces  ", "-lead", "--also", "Ünser Spiel 世界 ёлка", "it's", "$1 $f $@",
		"semi; echo changed", "", "for f in \"$1\"/*; do echo \"$f\"; done"])
	var expected := ""
	for n in names:
		expected += "<%s>\n" % n
	var program := tmp.path_join("say $HOME `echo x`.sh")  # (the program's own path is quoted the same way)
	_write(program, "#!/bin/sh\nprintf '<%s>\\n' \"$@\"\n")
	if not windows:
		FileAccess.set_unix_permissions(program, 0x1ed)  # 755
	for case: Array in [["printf", PackedStringArray(["<%s>\\n"]) + names], [program, names]]:
		for quote in [true, false]:
			var out := tmp.path_join("out.txt")
			DirAccess.remove_absolute(out)
			var script := tmp.path_join("run.sh")
			_write(script, "{ %s\n} > '%s' 2>/dev/null\n" % [_godot_text(case[0], case[1], quote), out])
			OS.execute(sh, [script], [])
			var got := FileAccess.get_file_as_string(out) if FileAccess.file_exists(out) else ""
			if quote:
				check(got == expected, "%s: every name arrives as given, got:\n%s" % [str(case[0]).get_file(), got])
			else:
				check(got != expected, "%s: (without as_given they don't, so this test can tell)" % str(case[0]).get_file())
	if not windows:
		var out: Array = []
		var code := Programs.run(program, names, out)
		check(code == 0 and "".join(out) == expected, "Programs.run: every name arrives as given (%d): %s" % [code, out])


## A link as this PC can make one: a symlink, else (Windows without that right) a junction of the native library, for folders.
func _link(target: String, at: String) -> void:
	if _files:
		DirAccess.open(at.get_base_dir()).create_link(target, at)
	else:
		SaveFiles._native().call("link_make", at, target)


## A mod: a zip where file links can be made, else a folder mod.
func _mod(path: String, text: String) -> void:
	_write(path if _files else path.path_join("info.json"), text)


func _text_of(path: String) -> String:
	var file := path if _files else path.path_join("info.json")
	return FileAccess.get_file_as_string(file) if FileAccess.file_exists(file) else "<missing>"


func _links(tmp: String) -> void:
	var probe := DirAccess.open(tmp)
	_write(tmp.path_join("probe"), "x")
	_files = probe.create_link(tmp.path_join("probe"), tmp.path_join("probe-link")) == OK and probe.is_link("probe-link")
	if not _files:
		var nat := SaveFiles._native()
		if OS.get_name() != "Windows" or nat == null or not nat.has_method("link_make"):
			print("unix_mods_test: this PC can't make links; the links part is NOT RUN")
			return
		print("unix_mods_test: this PC can't make symlinks: folder mods through junctions; zip links are NOT RUN")
	var from := tmp.path_join("player $HOME `echo x`/mods")
	var to := tmp.path_join("server data/mods")
	var linked := ["plain_1.0.0.zip", "$(echo x) `y` 世界's_1.0.0.zip", "-lead_1.0.0.zip", "old-link_1.0.0.zip"]
	for z: String in linked + ["real-file_1.0.0.zip"]:
		_mod(from.path_join(z), "player " + z)
	_write(from.path_join("folder mod/info.json"), "folder")
	_write(from.path_join("real-folder/info.json"), "player's")
	_write(from.path_join("mod-list.json"), "{}")
	_write(from.path_join("mod-settings.dat"), "s")
	_mod(from.path_join("factorio-3d-bridge_9.9.9.zip"), "a released bridge")
	_mod(to.path_join("real-file_1.0.0.zip"), "server's own")
	_write(to.path_join("real-folder/keep.txt"), "kept")
	_link(tmp.path_join("gone"), to.path_join("old-link_1.0.0.zip"))
	_link(tmp.path_join("gone"), to.path_join("removed-mod_0.1.0.zip"))
	var dir := DirAccess.open(to)
	check(dir.is_link(to.path_join("removed-mod_0.1.0.zip")), "(a link that leads nowhere is there to start with)")
	for pass_name in ["first", "again"]:
		var failed := ServerLauncher._symlink_mods(from, to)
		check(failed.is_empty(), "%s: all linked: %s" % [pass_name, failed])
		for z: String in linked:
			check(dir.is_link(to.path_join(z)) and _text_of(to.path_join(z)) == "player " + z,
				"%s: %s is linked and reads as the player's" % [pass_name, z])
		check(dir.is_link(to.path_join("folder mod")) and FileAccess.get_file_as_string(to.path_join("folder mod/info.json")) == "folder",
			"%s: a mod folder is linked" % pass_name)
		check(not dir.is_link(to.path_join("real-file_1.0.0.zip")) and _text_of(to.path_join("real-file_1.0.0.zip")) == "server's own",
			"%s: what is there for real stays" % pass_name)
		check(not dir.is_link(to.path_join("real-folder")) and DirAccess.get_files_at(to.path_join("real-folder")) == PackedStringArray(["keep.txt"]),
			"%s: a real folder and what it holds stay" % pass_name)
		check(not dir.is_link(to.path_join("removed-mod_0.1.0.zip")), "%s: a link to a mod that is gone is removed" % pass_name)
		for n in ["mod-list.json", "mod-settings.dat", "factorio-3d-bridge_9.9.9.zip"]:
			check(not FileAccess.file_exists(to.path_join(n)) and not DirAccess.dir_exists_absolute(to.path_join(n)), "%s: %s isn't linked" % [pass_name, n])
	# What can't be linked is said, by name: a mod in the player's folder that is itself a link to nothing.
	_link(tmp.path_join("gone"), from.path_join("broken_1.0.0.zip"))
	var failed := ServerLauncher._symlink_mods(from, to)
	check(failed.size() == 1 and failed[0].begins_with("broken_1.0.0.zip ("), "a link that can't work is named: %s" % [failed])
	check(not dir.is_link(to.path_join("broken_1.0.0.zip")), "and not left behind")
	var nowhere := ServerLauncher._symlink_mods(from, to.path_join("no such folder"))
	check(nowhere.size() == 1, "no folder to link into is said: %s" % [nowhere])
	for z: String in linked:
		check(_text_of(from.path_join(z)) == "player " + z, "the player's %s is as it was" % z)


func _texts() -> void:
	var launcher: Node = ServerLauncher.new()
	check(launcher.unlinked_text() == "", "nothing to say when all are linked")
	launcher.unlinked_mods = ["a.zip (no)", "b.zip (no)", "c.zip (no)", "d.zip (no)", "e.zip (no)", "f.zip (no)"]
	var text: String = launcher.unlinked_text()
	check(text.contains("a.zip (no)") and text.contains("d.zip (no)") and not text.contains("e.zip") and text.contains("2 more"),
		"the first few by name, the rest counted: %s" % text)
	launcher.free()
	var missing := ServerLauncher.missing_from_sync("Downloading /download/some-mod/abc?x to /t/some-mod_1.2.3.zip")
	check(missing.size() == 1 and missing[0].contains("some-mod_1.2.3.zip"), "a missing mod is named by its file: %s" % [missing])


## The lists Factorio 2.1.28 writes while it says "Mods synced" (seen on Windows and Linux): a mod of the save it couldn't turn
## on is off and has the save's version; one that is there and isn't the save's is off without one.
func _missing(tmp: String) -> void:
	var list := tmp.path_join("synced/mod-list.json")
	_write(list, JSON.stringify({"mods": [{"name": "base", "enabled": true, "version": "2.1.28"}, {"name": "space-age", "enabled": false},
		{"name": "recycler", "enabled": false, "version": "2.1.28"}, {"name": "gadget", "enabled": true, "version": "1.0.0"},
		{"name": "unused", "enabled": false}, {"name": "older-there", "enabled": false, "version": "1.0.0"},
		{"name": "factorio-3d-bridge", "enabled": false, "version": "0.3.4"}, {"name": "widget", "enabled": false, "version": "1.0.0"}]}))
	var synced := FileAccess.get_file_as_string(list)
	var named := ServerLauncher.missing_from_list(synced)
	# recycler is Wube's: named only where it isn't installed, which depends on this PC's Factorio.
	var recycler := 0 if ModChoices.installed("recycler") else 1
	check(named.size() == 2 + recycler and "".join(named).contains("widget_1.0.0.zip") and "".join(named).contains("older-there_1.0.0.zip")
		and not "".join(named).contains("bridge") and not "".join(named).contains("unused") and not "".join(named).contains("space-age"),
		"the save's mods that are off are named by their files, also one whose name is in the folder, and nothing else: %s" % [named])
	named = ServerLauncher.missing_from_list(synced, {"widget": false, "older-there": false})
	check(named.size() == recycler, "one the player has turned off for this save isn't missed: %s" % [named])
	_write(list, JSON.stringify({"mods": [{"name": "base", "enabled": true}, {"name": "gadget", "enabled": true, "version": "1.0.0"}]}))
	check(ServerLauncher.missing_from_list(FileAccess.get_file_as_string(list)).is_empty(), "a whole world isn't refused")
	check(ServerLauncher.missing_from_list("").is_empty(), "without a list nothing is said")
