extends SceneTree
## world_mods.gd: the mods of one world as chosen in the launcher, and a new world's settings and mods from the launcher
## (--new-world-file=). Real files in a folder of the test's own; Factorio's side is a stand-in that writes the list --sync-mods
## would. With real Factorio: launcher/tools/worlds_live_check.py.

const TestEnv := preload("res://tests/test_env.gd")
const WorldMods := preload("res://scripts/menu/world_mods.gd")
const Files := preload("res://scripts/menu/save_files.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const ServerLauncher := preload("res://scripts/menu/server_launcher.gd")

var passes := 0
var fails := 0
var root_dir := ""


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


func _initialize() -> void:
	TestEnv.isolate("world-mods")
	root_dir = OS.get_environment("APPDATA")
	Paths.user_data_dir = root_dir.path_join("user")
	_run.call_deferred()


func _run() -> void:
	_which_save()
	_the_list()
	_new_world()
	await _own_list()
	await _synced_and_chosen()
	TestEnv.clean()
	print("world_mods_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails else 0)


func _save(name: String, seed_text: String, more := "") -> String:
	var path := root_dir.path_join(name + ".zip")
	var z := ZIPPacker.new()
	z.open(path)
	for f in {"level-init.dat": seed_text, "level.dat0": more}:
		z.start_file(name.path_join(f))
		z.write_file((seed_text if f == "level-init.dat" else more).to_utf8_buffer())
		z.close_file()
	z.close()
	return path


func _note(path: String, note: Dictionary) -> void:
	var file := WorldMods.file_of(Files.world_mark(path))
	DirAccess.make_dir_recursive_absolute(file.get_base_dir())
	FileAccess.open(file, FileAccess.WRITE).store_string(JSON.stringify(note))


func _change(path: String, mods: Dictionary) -> Dictionary:
	return {"saves": [{"path": path, "size": FileAccess.get_size(path), "modified": FileAccess.get_modified_time(path)}], "mods": mods}


func _which_save() -> void:
	var a := _save("A", "one world")
	check(WorldMods.of(a) == {"own": false, "change": {}}, "a world without a note runs as before")
	_note(a, {"format": 1, "own": true, "change": _change(a, {"bob": false, "aai": true, "base": false, "factorio-3d-bridge": false, "odd": "no"})})
	var of_a := WorldMods.of(a)
	check(of_a["own"] == true and of_a["change"] == {"bob": false, "aai": true}, "a world's note is read, never against the game or the bridge: %s" % [of_a])
	check(WorldMods.note(a) == "This world has its own mods; change them in the launcher. Loading it now turns on aai and turns off bob.", "what waits is named: " + WorldMods.note(a))
	check(WorldMods.note(a, true).contains("left out"), "and that Sync mods with save leaves it out")
	var other := _save("Other", "one world", "a later save of it")
	check(WorldMods.of(other) == {"own": true, "change": {}}, "another save of the world keeps its mods, and isn't changed")
	check(WorldMods.note(other) == "This world has its own mods; change them in the launcher." and WorldMods.note(_save("D", "a world without")) == "", "that is said of it, and nothing of a world without")
	_save("A", "one world", "played on since, and saved")
	check(WorldMods.of(a) == {"own": true, "change": {}}, "nor is the save once something has written it")
	check(WorldMods.of(_save("B", "another world")) == {"own": false, "change": {}}, "another world has nothing of it")
	for broken: Variant in ["{", "[]", "{\"format\": 2, \"own\": true}", "{\"own\": true}"]:
		FileAccess.open(WorldMods.file_of(Files.world_mark(a)), FileAccess.WRITE).store_string(str(broken))
		check(WorldMods.of(a) == {"own": false, "change": {}}, "a note that isn't one counts as none: %s" % broken)
	var c := _save("C", "third")
	check(WorldMods.keep_own(Files.world_mark(c)) == "" and WorldMods.of(c) == {"own": true, "change": {}}, "a world made with a list of its own keeps to it")


func _the_list() -> void:
	var list: Array = [{"name": "base", "enabled": true, "version": "2.1.28"}, {"name": "bob", "enabled": true, "version": "1.0.0"},
		{"name": "aai", "enabled": false, "version": "0.4.0"}, {"name": "gone", "enabled": false}]
	var gone := WorldMods.apply(list, {"bob": false, "aai": true, "gone": true, "new": true, "never": true, "off": false}, ["bob", "aai", "new"])
	var on := {}
	for m: Dictionary in list:
		on[m["name"]] = m["enabled"]
	check(on == {"base": true, "bob": false, "aai": true, "gone": false, "new": true}, "the list after a change: %s" % [on])
	check(gone.has("gone") and gone.has("never") and gone.size() == 2, "mods that aren't there are named, not turned on: %s" % [gone])
	check(not list[2].has("version"), "a mod turned on has no old version asked for")


func _new_world() -> void:
	var file := root_dir.path_join("new.json")
	check(WorldMods.new_world("") == {}, "no file, nothing said")
	check(WorldMods.new_world(file).has("problem"), "a file that isn't there is a problem")
	for broken: String in ["{", "[]", "{}", "{\"settings\": {\"gen\": {}}}", "{\"settings\": []}"]:
		FileAccess.open(file, FileAccess.WRITE).store_string(broken)
		check(WorldMods.new_world(file).has("problem"), "so is one that can't be read: " + broken)
	FileAccess.open(file, FileAccess.WRITE).store_string("{\"settings\": {\"gen\": {\"width\": 64}, \"map\": {}}, \"exchange\": \">>>a<<<\", \"mods\": {\"aai\": true}}")
	var got := WorldMods.new_world(file)
	check(got["settings"]["gen"]["width"] == 64 and got["exchange"] == ">>>a<<<" and got["mods"] == {"aai": true}, "the new world's choices: %s" % [got])
	FileAccess.open(file, FileAccess.WRITE).store_string("{\"settings\": {\"gen\": {}, \"map\": {}}}")
	check(WorldMods.new_world(file)["mods"] == null, "without mods it gets those of the Mods window")


## server_launcher.gd with the list: the server's own mods folder, the player's only read.
func _own_list() -> void:
	var theirs := root_dir.path_join("Factorio/mods")
	DirAccess.make_dir_recursive_absolute(theirs)
	for zip in ["aai_0.4.0.zip", "bob_1.0.0.zip"]:
		FileAccess.open(theirs.path_join(zip), FileAccess.WRITE).store_string(zip)
	FileAccess.open(theirs.path_join("mod-settings.dat"), FileAccess.WRITE).store_string("the player's")
	var their_list := "{\"mods\":[{\"name\":\"base\",\"enabled\":true},{\"name\":\"bob\",\"enabled\":true}]}"
	FileAccess.open(theirs.path_join("mod-list.json"), FileAccess.WRITE).store_string(their_list)
	var s: Node = ServerLauncher.new()
	root.add_child(s)
	s._data = root_dir.path_join("server-data")
	var mods: String = s._data.path_join("mods")
	DirAccess.make_dir_recursive_absolute(mods)
	check(await s._write_own_mods({"aai": true, "bob": false}), "the list is written: " + s.error)
	var on := _on(mods)
	check(on.get("aai") == true and on.get("bob") == false and on.get("factorio-3d-bridge") == true and on.get("space-age") == false and on.get("base") == true,
		"exactly the chosen mods and the bridge: %s" % [on])
	check(FileAccess.file_exists(mods.path_join("aai_0.4.0.zip")), "the player's mods are linked in")
	check(FileAccess.get_file_as_string(mods.path_join("mod-settings.dat")) == "the player's", "with the startup settings of the player's Factorio")
	check(FileAccess.get_file_as_string(theirs.path_join("mod-list.json")) == their_list, "the player's own mod list is as it was")
	var before := ""
	DirAccess.remove_absolute(theirs.path_join("mod-settings.dat"))
	check(await s._write_own_mods({"aai": true}) and not FileAccess.file_exists(mods.path_join("mod-settings.dat")), "without any there, not those of the world played last")
	before = FileAccess.get_file_as_string(mods.path_join("mod-list.json"))
	check(not await s._write_own_mods({"aai": true, "ghost": true}) and s.error.contains("ghost"), "a mod that isn't there is named: " + s.error)
	check(FileAccess.get_file_as_string(mods.path_join("mod-list.json")) == before, "and nothing is written then")
	var said: String = s._change_mods(mods.path_join("mod-list.json"), {"aai": false, "bob": true, "ghost": true})
	on = _on(mods)
	check(on.get("aai") == false and on.get("bob") == true and not on.get("ghost", false) and said.contains("aai off") and said.contains("bob on") and said.contains("ghost not there"),
		"a world's change is put into the server's list: %s%s" % [on, said])
	s.queue_free()


func _on(mods: String) -> Dictionary:
	var on := {}
	for m: Dictionary in JSON.parse_string(FileAccess.get_file_as_string(mods.path_join("mod-list.json")))["mods"]:
		on[m["name"]] = m["enabled"]
	return on


## The whole of a save's mods being set up, with a program in Factorio's place that writes the list --sync-mods writes without
## the mod portal: the save wants aai 0.4.0 and ghost 1.0.0, both off, with those versions.
func _synced_and_chosen() -> void:
	var theirs := root_dir.path_join("Factorio/mods")
	for f in DirAccess.get_files_at(theirs):
		DirAccess.remove_absolute(theirs.path_join(f))
	_mod_zip(theirs, "aai", "0.3.0", "2.1")  # (older than the save's: a newer one Factorio itself takes)
	_mod_zip(theirs, "old", "1.0.0", "2.0")  # (for another Factorio)
	var game := root_dir.path_join("game")
	DirAccess.make_dir_recursive_absolute(game.path_join("data/base"))
	DirAccess.make_dir_recursive_absolute(game.path_join("bin/x64"))
	FileAccess.open(game.path_join("data/base/info.json"), FileAccess.WRITE).store_string("{\"name\": \"base\", \"version\": \"2.1.28\"}")
	var s: Node = ServerLauncher.new()
	root.add_child(s)
	s._data = root_dir.path_join("synced-data")
	var mods: String = s._data.path_join("mods")
	DirAccess.make_dir_recursive_absolute(mods)
	var written := root_dir.path_join("synced.json")
	var windows := OS.get_name() == "Windows"
	s._exe = game.path_join("bin/x64/stand-in" + (".cmd" if windows else ".sh"))
	var list := mods.path_join("mod-list.json")
	var script := "@echo off\r\ncopy /y \"%s\" \"%s\" >nul\r\necho Mods synced\r\n" % [written.replace("/", "\\"), list.replace("/", "\\")] if windows \
			else "#!/bin/sh\ncp \"%s\" \"%s\"\necho Mods synced\n" % [written, list]
	FileAccess.open(s._exe, FileAccess.WRITE).store_string(script)
	if not windows:
		FileAccess.set_unix_permissions(s._exe, 0x1ed)
	var save := _save("Synced", "a modded world")
	var bytes := FileAccess.get_file_as_bytes(save)
	var needs := func(names: Array) -> void:
		var entries: Array = [{"name": "base", "enabled": true, "version": "2.1.28"}]
		for n: String in names:
			entries.append({"name": n, "enabled": false, "version": "0.4.0"})
		FileAccess.open(written, FileAccess.WRITE).store_string(JSON.stringify({"mods": entries}))
	var start := func(change: Dictionary, exact := false) -> bool:
		s.error = ""
		s._own_mods = {"own": true, "change": change}
		return await s._sync_mods(save, exact)

	needs.call(["aai"])
	check(await start.call({"aai": true}), "switched on for the world, there in another version: it starts: " + s.error)
	check(_on(mods).get("aai") == true, "with it on")
	check(not await start.call({}) and s.error.contains("aai_0.4.0.zip"), "not switched on by the player: refused: " + s.error)
	check(not await start.call({"aai": true}, true) and s.error.contains("aai_0.4.0.zip"), "nor with Sync mods with save, which leaves the choice out: " + s.error)
	needs.call(["ghost"])
	check(not await start.call({}) and s.error.contains("ghost_0.4.0.zip"), "needed, not there, not chosen off: refused: " + s.error)
	check(not await start.call({"ghost": true}) and s.error.contains("ghost_0.4.0.zip"), "switched on but not there at all: refused: " + s.error)
	check(await start.call({"ghost": false}), "turned off by the player: it starts without: " + s.error)
	needs.call(["old"])
	check(not await start.call({"old": true}) and s.error.contains("old_0.4.0.zip"), "there only for another Factorio: refused: " + s.error)
	check(FileAccess.get_file_as_bytes(save) == bytes, "the save is as it was")
	s.queue_free()


func _mod_zip(dir: String, name: String, version: String, factorio: String) -> void:
	var z := ZIPPacker.new()
	z.open(dir.path_join("%s_%s.zip" % [name, version]))
	z.start_file("%s_%s/info.json" % [name, version])
	z.write_file(JSON.stringify({"name": name, "version": version, "factorio_version": factorio}).to_utf8_buffer())
	z.close_file()
	z.close()
