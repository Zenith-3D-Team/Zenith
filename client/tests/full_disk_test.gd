extends Node
## A full disk (scripts/util/safe_file.gd): Godot says OK for a file of which nothing arrived, so a stand-in cuts each file off
## after Godot has written it and said so. Whatever the player would miss is then as it was, and they are told. And what an
## older Zenith left empty or cut off is put right from the spare copy, or said to be lost.

const TestEnv := preload("res://tests/test_env.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const ModChoices := preload("res://scripts/menu/mod_choices.gd")
const BackdropList := preload("res://scripts/menu/backdrop_list.gd")
const BackdropRecorder := preload("res://scripts/menu/backdrop_recorder.gd")
const ServerLauncher := preload("res://scripts/menu/server_launcher.gd")
const BridgeLink := preload("res://scripts/menu/bridge_link.gd")
const AddonStorage := preload("res://scripts/addons/addon_storage.gd")
const AddonLoader := preload("res://scripts/addons/addon_loader.gd")
const BpLibrary := preload("res://scripts/ui/factorio/bp_library.gd")
const Pins := preload("res://scripts/ui/factorio/pins.gd")
const BuildingModels := preload("res://scripts/world/building_models.gd")
const VisualTurns := preload("res://scripts/world/visual_turns.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const CacheTidy := preload("res://scripts/world/cache_tidy.gd")
const PackCheck := preload("res://scripts/world/pack_check.gd")
const NatureLooks := preload("res://scripts/world/nature_looks.gd")
const LodCache := preload("res://scripts/world/lod_cache.gd")
const ChunkDiskCache := preload("res://scripts/world/chunk_disk_cache.gd")
const MapDiskCache := preload("res://scripts/ui/factorio/map_disk_cache.gd")
const PediaCache := preload("res://scripts/ui/factorio/pedia_cache.gd")
const ShaderRefresh := preload("res://scripts/menu/shader_refresh.gd")

var fails := 0
var passes := 0
var base := ""


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


func put(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func put_bytes(path: String, bytes: PackedByteArray) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()


func text_of(path: String) -> String:
	return FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else "(none)"


func parts_in(dir: String) -> Array:
	return Array(DirAccess.get_files_at(dir)).filter(func(f: String) -> bool: return f.contains("zenith-part") or f.contains("zenith-old") or f.contains(".tmp"))


func _ready() -> void:
	TestEnv.isolate("full-disk")
	_run.call_deferred()


func _run() -> void:
	base = OS.get_temp_dir().path_join("zenith-tests/full-disk-%d-data" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(base)
	_one_file()
	_two_zeniths()
	_reading()
	_settings()
	_one_write()
	_the_players_files()
	_library()
	_library_holes()
	_library_held()
	_library_time()
	await _soon()
	_while_playing()
	_unpacked()
	_caches()
	_nothing_else_writes()
	_how_long()
	TestEnv._remove_tree(base)
	TestEnv.clean()
	print("full_disk_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)


func _one_file() -> void:
	for with_native: bool in [true, false]:
		var how := "" if with_native else " (without the native library)"
		SafeFile.no_native_for_test = not with_native
		check((SafeFile.native() != null) == with_native, "the native library is there" + how)
		var path := base.path_join("one%s/a file.txt" % ("" if with_native else "-old"))
		check(SafeFile.write_text(path, "the good one", "a test") == "" and text_of(path) == "the good one", "written" + how)
		for bytes in [0, 1, 8]:
			SafeFile.arrives_for_test = bytes
			var why := SafeFile.write_text(path, "a new one, longer", "a test")
			check(why != "" and text_of(path) == "the good one", "%d bytes arrive: the old file stays%s: %s" % [bytes, how, why])
		check(parts_in(path.get_base_dir()).is_empty(), "nothing left beside it" + how)
		var said := SafeFile.untold()
		check(said.size() == 1 and said[0].contains("a test") and SafeFile.untold().is_empty(), "the player hears of it once%s: %s" % [how, said])
		SafeFile.arrives_for_test = -1
		check(SafeFile.write_text(path, "a new one, longer", "a test") == "" and text_of(path) == "a new one, longer", "and then it works again" + how)
		SafeFile.arrives_for_test = 0
		SafeFile.write_text(path, "a third", "a test")
		check(SafeFile.untold().size() == 1, "the next failure is said again" + how)
		check(SafeFile.write_text(path, "a new one, longer") == "", "what is there already isn't written again" + how)
		# A copy.
		var to := base.path_join("one/copy%d.bin" % int(with_native))
		check(SafeFile.copy(path, to) != "" and not FileAccess.file_exists(to), "a copy that didn't arrive isn't there" + how)
		SafeFile.arrives_for_test = -1
		check(SafeFile.copy(path, to) == "" and text_of(to) == text_of(path), "copied" + how)
		put(path, "changed")
		check(SafeFile.copy(path, to) != "" and text_of(to) == "a new one, longer", "one that is there isn't replaced unasked" + how)
		SafeFile.arrives_for_test = 3
		check(SafeFile.copy(path, to, true) != "" and text_of(to) == "a new one, longer", "nor by half a copy" + how)
		SafeFile.arrives_for_test = -1
		SafeFile.space_for_test = 1000
		check(SafeFile.copy(path, to, true).contains("disk is full") and text_of(to) == "a new one, longer", "no room is said before" + how)
		SafeFile.space_for_test = -1
		SafeFile.untold()
	SafeFile.no_native_for_test = false
	# A crash between the two renames, and a part left behind.
	var crash := base.path_join("one/crash.txt")
	put(crash + SafeFile.OLD, "the old one")
	put(crash + SafeFile.PART, "ha")
	(SafeFile as Script).set("later_for_test", 3600)  # (the start after the crash, a while later)
	check(SafeFile.read(crash, func(t: String) -> bool: return t != "") == "the old one" and parts_in(crash.get_base_dir()).is_empty(), "a crash while writing is put right")
	(SafeFile as Script).set("later_for_test", 0)
	# A folder where the file should go: the system refuses.
	DirAccess.make_dir_recursive_absolute(base.path_join("one/folder/in"))
	check(SafeFile.write_text(base.path_join("one/folder"), "x") != "" and DirAccess.dir_exists_absolute(base.path_join("one/folder/in")), "refused by the system: said so")


## Two Zeniths on one PC write the same files: neither writes into, or clears away, the other's new file.
func _two_zeniths() -> void:
	var path := base.path_join("two/settings.cfg")
	put(path, "one")
	# A folder under the name both would share stands for the other one holding it.
	DirAccess.make_dir_recursive_absolute(path + ".zenith-part")
	check(SafeFile.write_text(path, "two") == "" and text_of(path) == "two", "the new file's name is this program's own")
	DirAccess.remove_absolute(path + ".zenith-part")
	var parts: Array[String] = [path + ".zenith-part", path + ".zenith-part-999999"]
	for part in parts:
		put(part, "being written")
	SafeFile.mend(path)
	check(FileAccess.file_exists(parts[0]) and FileAccess.file_exists(parts[1]), "a part written just now may be a running Zenith's: it stays")
	(SafeFile as Script).set("later_for_test", 3600)
	SafeFile.mend(path)
	check(not FileAccess.file_exists(parts[0]) and not FileAccess.file_exists(parts[1]), "parts a crash left are cleared, of either name")
	# A save's part is big: the next copy onto that save clears it, without a mend.
	var from := base.path_join("two/from.zip")
	var save := base.path_join("two/save.zip")
	put(from, "a save")
	put(save + ".zenith-part-999999", "left by a crash")
	check(SafeFile.copy(from, save) == "" and not FileAccess.file_exists(save + ".zenith-part-999999"),
		"a copy clears the old part a crash left beside its target")
	(SafeFile as Script).set("later_for_test", 0)


func _reading() -> void:
	var good := func(t: String) -> bool: return t.begins_with("good")
	var path := base.path_join("read/file.txt")
	check(SafeFile.read(path, good, "a test") == "" and SafeFile.untold().is_empty(), "no file: nothing, and nothing to say")
	put(path, "good 1")
	check(SafeFile.read(path, good, "a test") == "good 1" and text_of(path + SafeFile.SPARE) == "good 1", "a good one leaves a spare")
	put(path, "good 2")
	check(SafeFile.read(path, good, "a test") == "good 2" and text_of(path + SafeFile.SPARE) == "good 1", "one spare a session")
	for bad: String in ["", "cut o"]:
		put(path, bad)
		check(SafeFile.read(path, good, "a test") == "good 1" and text_of(path) == "good 1" and SafeFile.untold().size() == 1, "'%s': the spare is used, and said" % bad)
	check(text_of(path + SafeFile.BROKEN) == "cut o", "the damaged one is kept")
	put(path, "")
	SafeFile.arrives_for_test = 0
	check(SafeFile.read(path, good, "a test") == "good 1" and text_of(path + SafeFile.SPARE) == "good 1", "the disk still full: the spare is read all the same and stays")
	SafeFile.arrives_for_test = -1
	SafeFile.untold()
	DirAccess.remove_absolute(path + SafeFile.SPARE)
	check(SafeFile.read(path, good, "a test") == "" and SafeFile.untold().size() == 1, "empty without a spare: said")
	check(SafeFile.read(path, good, "a test", true) == "" and SafeFile.untold().is_empty(), "or not, where older versions wrote empty ones")
	DirAccess.remove_absolute(path)
	put(path + SafeFile.SPARE, "good 0")
	check(SafeFile.read(path, good, "a test") == "" and not FileAccess.file_exists(path), "a file the player removed stays removed")


func _settings() -> void:
	var file := base.path_join("settings/settings.cfg")
	DirAccess.make_dir_recursive_absolute(file.get_base_dir())
	Settings.use_file(file)
	Settings.set_value("interface", "message_delay", 17)
	Settings.bind("build", [KEY_B, 0])
	var before := text_of(file)
	check(before.contains("17") and before.contains("[controls]"), "settings and keys in their file")
	for bytes in [0, 40]:
		SafeFile.arrives_for_test = bytes
		Settings.set_value("interface", "message_delay", 23)
		Settings.save()
		Settings.bind("build", [KEY_N, 0])
		Settings.bind("build", [])
		check(text_of(file) == before, "%d bytes arrive: settings.cfg is as it was" % bytes)
	check(SafeFile.untold().size() == 1, "and the player is told")
	SafeFile.arrives_for_test = -1
	Settings.flush_save()  # (at the end of the program)
	check(text_of(file).contains("message_delay=23") and not text_of(file).contains("[controls]"), "room again: written at the end, without another change")
	# The next start finds it empty, or cut off.
	Settings.use_file(file)
	for bad: String in ["", text_of(file).left(30) + "=\"", String.chr(0)]:
		put(file, bad)
		if bad == String.chr(0):
			var f := FileAccess.open(file, FileAccess.WRITE)
			f.store_buffer(PackedByteArray([0, 0, 0, 0]))  # what a power cut leaves
			f.close()
		SafeFile._spared.clear()
		Settings.use_file(file)
		check(int(Settings.get_value("interface", "message_delay")) == 23 and text_of(file).contains("message_delay=23"), "found %d bytes long: the player's choices are back" % bad.length())
		check(SafeFile.untold().size() == 1, "and it is said")
	DirAccess.remove_absolute(file + SafeFile.SPARE)
	put(file, "")
	SafeFile._spared.clear()
	Settings.use_file(file)
	check(SafeFile.untold().size() == 1, "empty without a spare: not silently the defaults")


## What is dragged, turned or held down makes one write, not one a step.
func _one_write() -> void:
	var file := base.path_join("settings/gathered.cfg")
	Settings.use_file(file)
	var FxSettings: GDScript = load("res://scripts/fx/fx_settings.gd")
	var steps := {
		"a slider dragged and let go": func(i: int) -> void: FxSettings.set_volume("effects", i / 60.0, i == 60),
		"the minimap's wheel": func(i: int) -> void: Settings.set_value("map", "minimap_zoom", 1.0 + i / 60.0),
		"the port's arrow": func(i: int) -> void: Settings.set_value("factorio", "port_base", 34000 + i),
		"an add-on's own slider": func(i: int) -> void: Settings.set_value("addon_some_camera", "speed", i),
	}
	var ends := {"sound/effects": 1.0, "map/minimap_zoom": 2.0, "factorio/port_base": 34060, "addon_some_camera/speed": 60}
	for what: String in steps:
		var before: int = Settings.disk_saves
		for i in 61:
			(steps[what] as Callable).call(i)
		var during: int = Settings.disk_saves - before
		Settings.flush_save()  # as leaving a game, closing the window and quitting do
		check(during <= 1 and Settings.disk_saves - before == 1, "%s: 61 steps, one write (%d before the end, %d with it)" % [what, during, Settings.disk_saves - before])
	Settings.flush_save()
	Settings.use_file(file)
	for name: String in ends:
		check(is_equal_approx(float(Settings.get_value(name.get_slice("/", 0), name.get_slice("/", 1))), float(ends[name])), "%s has its last value in the file" % name)


## What each part of Zenith writes through safe_file.gd, once good and once on a full disk.
func _the_players_files() -> void:
	SafeFile.untold()
	BpLibrary.save_path = base.path_join("ui/blueprints.json")
	var library := BpLibrary.new()
	library.records = [{"blueprint": {"item": "blueprint", "label": "Mine", "version": 1}}]
	library.save()
	Pins.save_path = base.path_join("ui/pins.cfg")
	var pins := Pins.new()
	pins.use_save("world")
	pins.add(Vector2(1, 2), 1)
	AddonStorage.root = base.path_join("addons")
	var data := AddonStorage.root.path_join("cam/path.json")
	AddonStorage._write_file(data, {"a": 1.0})
	SafeFile.finish()
	var server := base.path_join("server")
	ModChoices.write({"some-mod": true}, server)
	Saves.record_autosave_origin(server.path_join("saves/_autosave1.zip"), "Mine", "", server)
	ServerLauncher._write(server.path_join("config.ini"), "[path]\nwrite-data=here\n")
	BackdropList.dir = base.path_join("backdrops")
	var index := ConfigFile.new()
	index.set_value("backdrop-20260101-101010", "name", "Mine")
	BackdropList._save_index(index)
	var recording := BackdropList.dir.path_join("backdrop-20260101-101010.f3dmenu")
	check(BackdropRecorder.write(recording, {"save": "Mine", "text": "ünï".repeat(500)}), "a recording is written")
	var files := [BpLibrary.save_path, Pins.save_path, data, ModChoices.path(server), Saves._origins_path(server), server.path_join("config.ini"),
		BackdropList.dir.path_join(BackdropList.INDEX), recording]
	var was := files.map(func(f: String) -> PackedByteArray: return FileAccess.get_file_as_bytes(f))
	for i in files.size():
		check(not (was[i] as PackedByteArray).is_empty(), "%s is there" % files[i].get_file())
	for bytes in [0, 12]:
		SafeFile.arrives_for_test = bytes
		library.records.append({"blueprint": {"item": "blueprint", "label": "Another", "version": 1}})
		library.save()
		pins.add(Vector2(3, 4), 1)
		AddonStorage._write_file(data, {"a": 2.0, "more": "than before"})
		SafeFile.finish()
		check(not AddonStorage._write_file(data, {"a": 2.0, "more": "than before"}), "an add-on is told that nothing was kept")
		SafeFile.finish()
		ModChoices.write({"some-mod": false, "other": true}, server)
		Saves.record_autosave_origin(server.path_join("saves/_autosave2.zip"), "Another", "", server)
		ServerLauncher._unwritten = ""
		ServerLauncher._write(server.path_join("config.ini"), "[path]\nwrite-data=somewhere else\n")
		index.set_value("backdrop-20260101-101010", "name", "Renamed")
		BackdropList._save_index(index)
		check(not BackdropRecorder.write(recording, {"save": "Another"}), "a recording says that it wasn't written")
		for i in files.size():
			check(FileAccess.get_file_as_bytes(files[i]) == was[i], "%d bytes arrive: %s is as it was" % [bytes, files[i].get_file()])
	check(SafeFile.untold().size() >= 5, "the player is told")
	var launcher := ServerLauncher.new()
	check(not launcher._all_written() and launcher.error.contains("couldn't write") and launcher._all_written(), "Factorio isn't started with what couldn't be written: " + launcher.error)
	launcher.free()
	SafeFile.arrives_for_test = -1
	library.save()
	var again := BpLibrary.new()
	check(again.records.size() == 3, "room again: the blueprints are all written")
	put(BpLibrary.save_path, "")
	again = BpLibrary.new()
	check(again.records.size() == 3, "an empty library comes back from its spare")
	pins.close()
	SafeFile.untold()


## The blueprint library: a file that can't be read whole is kept, and so is everything in it that can.
func _library() -> void:
	var path := base.path_join("library/blueprints.json")
	BpLibrary.save_path = path
	var broken := path + SafeFile.BROKEN
	var one := func(label: String, text := "") -> Dictionary: return {"blueprint": {"item": "blueprint", "label": label, "description": text}}
	var names := func(list: Array) -> Array: return list.map(func(r: Dictionary) -> String: return BpLibrary.BpString.label(r))
	var pages_of := func(book: Dictionary) -> Array: return names.call(BpLibrary.BpString.pages(book).map(func(p: Array) -> Dictionary: return p[1]))
	var start := func() -> BpLibrary:
		SafeFile._spared.clear()
		return BpLibrary.new()
	SafeFile.untold()
	# A soft line break pasted from Word, beside backslashes of the player's own.
	var odd := "one\u000btwo \\v \\\\v \\\u000b \"{[ \\\""
	var library: BpLibrary = start.call()
	library.add([], one.call("A", odd))
	library.add([], one.call("B"))
	var again: BpLibrary = start.call()
	check(names.call(again.records) == ["A", "B"] and BpLibrary.BpString.description(again.records[0]) == odd, "a vertical tab is read again")
	# The file an older Zenith wrote with one: read whole, nothing to say.
	DirAccess.remove_absolute(path + SafeFile.SPARE)
	put(path, JSON.stringify({"version": 1, "records": [one.call("A", odd), one.call("B")]}))
	check(text_of(path).contains("\\v") and not SafeFile.good_json(text_of(path)), "Godot still writes what it can't read")
	again = start.call()
	check(names.call(again.records) == ["A", "B"] and BpLibrary.BpString.description(again.records[0]) == odd, "an older version's file is read whole")
	check(SafeFile.untold().is_empty() and not FileAccess.file_exists(broken), "and nothing was lost to tell of")
	# Cut off in a book's third page, without a spare: what is whole is there, the file is kept, and the player is told.
	var book := BpLibrary.BpString.empty("blueprint_book")
	var planner := BpLibrary.BpString.empty("upgrade_planner")
	BpLibrary.BpString.set_pages(book, [one.call("P1", odd), planner, one.call("P3")])
	library.records = [one.call("A", odd), book, one.call("B")]
	library.save()
	var whole := text_of(path)
	var cut := whole.left(whole.find("P3"))
	DirAccess.remove_absolute(path + SafeFile.SPARE)
	put(path, cut)
	again = start.call()
	check(names.call(again.records) == ["A", BpLibrary.TORN] and pages_of.call(again.records[1]) == ["P1", ""], "cut off: %s" % [again.records])
	check(BpLibrary.BpString.kind(again.records[1]["blueprint_book"]["blueprints"][1]) == "upgrade_planner", "a planner's page too")
	var said := SafeFile.untold()
	check(text_of(broken) == cut and said.size() == 1 and said[0].contains(broken.get_file()), "it is kept, and said: %s" % [said])
	again.add([], one.call("C"))
	again = start.call()
	check(names.call(again.records) == ["A", BpLibrary.TORN, "C"] and text_of(broken) == cut and SafeFile.untold().is_empty(), "the next one added takes nothing away")
	# Damaged in the middle, with a spare: the rest of the file, then what only the spare has. The file kept before stays.
	put(path + SafeFile.SPARE, JSON.stringify({"version": 1, "records": [one.call("A"), one.call("B"), one.call("C")]}))
	var torn := JSON.stringify({"version": 1, "records": [one.call("A"), one.call("B"), one.call("New"), one.call("C")]}).replace("\"label\":\"B\"", "\"lab##")
	put(path, torn)
	again = start.call()
	check(names.call(again.records) == ["A", "New", "C", "B"], "damaged in the middle: %s" % [names.call(again.records)])
	check(text_of(broken) == cut and text_of(broken + "-2") == torn and SafeFile.untold().size() == 1, "both damaged files are kept")
	# A record of a kind this Zenith doesn't know is neither shown nor lost.
	var newer := JSON.stringify({"version": 2, "records": [one.call("A"), {"hologram": {"label": "H"}}]})
	DirAccess.remove_absolute(path + SafeFile.SPARE)
	put(path, newer)
	again = start.call()
	check(names.call(again.records) == ["A"] and text_of(broken + "-3") == newer and SafeFile.untold().size() == 1, "a newer version's file is kept")
	# No room to keep it beside: it isn't written over, until there is.
	put(path, "{\"records\":[" + JSON.stringify(one.call("Old")) + ",{\"blue")
	var left := text_of(path)
	SafeFile.arrives_for_test = 0
	again = start.call()
	again.add([], one.call("Mine"))
	again.add([], one.call("Mine too"))
	check(text_of(path) == left and names.call(again.records) == ["Old", "Mine", "Mine too"], "no room: the damaged file stays where it is")
	check(SafeFile.untold().size() == 1, "which is said once")
	SafeFile.arrives_for_test = -1
	again.add([], one.call("Last"))
	var told := SafeFile.untold()
	check(text_of(broken + "-4") == left and told.size() == 1 and told[0].contains((broken + "-4").get_file()), "room again: it is kept beside, and said: %s" % [told])
	again = start.call()
	check(names.call(again.records) == ["Old", "Mine", "Mine too", "Last"] and SafeFile.untold().is_empty(), "and everything is written: %s" % [names.call(again.records)])


func _bp(label: String) -> Dictionary:
	return {"blueprint": {"item": "blueprint", "label": label, "description": ""}}


func _names(list: Array) -> Array:
	return list.map(func(r: Dictionary) -> String: return BpLibrary.BpString.label(r))


## A library as at the start of a session, with nothing beside its file but `spare`.
func _started(path: String, bytes: PackedByteArray, spare: Array = []) -> BpLibrary:
	SafeFile.untold()
	SafeFile._spared.clear()
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	for file in DirAccess.get_files_at(path.get_base_dir()):
		DirAccess.remove_absolute(path.get_base_dir().path_join(file))
	put_bytes(path, bytes)
	if not spare.is_empty():
		put(path + SafeFile.SPARE, JSON.stringify({"version": 1, "records": spare}))
	BpLibrary.save_path = path
	return BpLibrary.new()


## Blocks of zero bytes, as a power cut leaves them, and bytes that are no letters.
func _library_holes() -> void:
	var path := base.path_join("holes/blueprints.json")
	var broken := path + SafeFile.BROKEN
	var book := BpLibrary.BpString.empty("blueprint_book")
	BpLibrary.BpString.set_pages(book, [_bp("P1"), _bp("P2"), _bp("P3")])
	var text := JSON.stringify({"version": 1, "records": [_bp("A"), _bp("B"), _bp("C"), book, _bp("D")]})
	var hole := PackedByteArray()
	hole.resize(4096 + 7)
	hole.fill(0)
	# What is zeros, from a letter to another -> what is left.
	for case: Array in [
			["in the middle of a record", "\"B\"", "}},", ["A", "C", "Book", "D"]],
			["from one record into the next", "A\"", "B\"", ["C", "Book", "D"]],
			["at the start", "", "B\"", ["C", "Book", "D"]],
			["in a book", "P2\"", "},\"index\"", ["A", "B", "C", BpLibrary.TORN, "D"]],
			["to the end", "\"D\"", "", ["A", "B", "C", "Book"]]]:
		var from := text.find(case[1]) if case[1] != "" else 0
		var to := text.find(case[2], from) if case[2] != "" else text.length()
		var bytes := text.left(from).to_utf8_buffer() + hole + text.substr(to).to_utf8_buffer()
		var library := _started(path, bytes)
		var want: Array = (case[3] as Array).map(func(n: String) -> String: return "" if n == "Book" else n)
		check(_names(library.records) == want, "zeros %s: %s" % [case[0], _names(library.records)])
		check(FileAccess.get_file_as_bytes(broken) == bytes and SafeFile.untold().size() == 1, "zeros %s: the file is kept, and said" % case[0])
		if case[0] == "in a book":
			check(_names(library.list_at([3])) == ["P1", "P3"], "the pages before and after are in one book: %s" % [_names(library.list_at([3]))])
		check(_names(BpLibrary.new().records) == want and SafeFile.untold().is_empty(), "zeros %s: written anew without them" % case[0])
	# A hole in the spare copy too.
	_started(path, PackedByteArray())
	put_bytes(path + SafeFile.SPARE, text.left(text.find("B\"")).to_utf8_buffer() + hole + text.substr(text.find("C\"")).to_utf8_buffer())
	put(path, "")
	check(_names(BpLibrary.new().records) == ["A", "", "D"], "zeros in the spare: the rest of it is used")
	# A letter of a name that is none any more: it can be read, but the spare copy is better, and isn't replaced by it.
	var flipped := JSON.stringify({"version": 1, "records": [_bp("A"), _bp("Bee")]}).to_utf8_buffer()
	flipped[flipped.get_string_from_utf8().find("Bee") + 1] = 0xFF
	var library := _started(path, flipped, [_bp("A"), _bp("Bee")])
	check(library.records.size() == 3 and _names(library.records)[0] == "A" and _names(library.records)[2] == "Bee", "a broken letter: %s" % [_names(library.records)])
	check(FileAccess.get_file_as_bytes(broken) == flipped and SafeFile.untold().size() == 1, "and the file is kept")
	check(text_of(path + SafeFile.SPARE).contains("Bee") and not text_of(path + SafeFile.SPARE).contains(String.chr(0xFFFD)), "the good spare copy stays")
	library = _started(path, PackedByteArray([0xEF, 0xBB, 0xBF]) + text.to_utf8_buffer())
	check(library.records.size() == 5 and SafeFile.untold().is_empty(), "a file saved by an editor, with its mark in front, is whole")


## A library whose file can't be opened, or not be kept beside, for a while.
func _library_held() -> void:
	var path := base.path_join("held/blueprints.json")
	var broken := path + SafeFile.BROKEN
	var whole := JSON.stringify({"version": 1, "records": [_bp("A"), _bp("B"), _bp("C")]}).to_utf8_buffer()
	SafeFile.locked_for_test = path
	# Free again before the first change: that goes into what the file has, and says where it is.
	var library := _started(path, whole, [_bp("A"), _bp("Deleted")])
	var where: Array = []
	library.reread.connect(func(f: Callable) -> void: where.append_array([f.call([0], true), f.call([1], true)]))
	check(_names(library.records) == ["A", "Deleted"] and SafeFile.untold().size() == 1, "locked at the start: the spare copy, and it is said")
	SafeFile.locked_for_test = ""
	var at := library.add([], _bp("Copy"))
	check(at == [3] and _names(library.records) == ["A", "B", "C", "Copy"], "free again: added behind the file's own, at %s: %s" % [at, _names(library.records)])
	check(where == [[0], null], "an open window learns where its record is: %s" % [where])
	library.set_record(at, _bp("Copy, changed"))
	check(_names(BpLibrary.new().records) == ["A", "B", "C", "Copy, changed"], "and its next save takes nobody else's place: %s" % [_names(BpLibrary.new().records)])
	# Changes made while it is locked.
	SafeFile.locked_for_test = path
	library = _started(path, whole)
	at = library.add([], _bp("Mine"))
	library.add([], _bp("Mine too"))
	check(FileAccess.get_file_as_bytes(path) == whole and SafeFile.untold().size() == 1, "locked: not written over, and said once")
	SafeFile.locked_for_test = ""
	library.set_record(at, _bp("Mine, changed"))
	check(_names(BpLibrary.new().records) == ["Mine, changed", "Mine too", "A", "B", "C"], "free again: all are there: %s" % [_names(BpLibrary.new().records)])
	# No further change: the game is left.
	SafeFile.locked_for_test = path
	library = _started(path, whole)
	library.add([], _bp("Mine"))
	library.finish()
	check(FileAccess.get_file_as_bytes(path) == whole, "still locked as the game is left: not written over")
	SafeFile.locked_for_test = ""
	library.finish()
	check(_names(BpLibrary.new().records) == ["Mine", "A", "B", "C"], "free as the game is left: written without another change")
	# Locked, and then damaged: that is another thing to say.
	SafeFile.locked_for_test = path
	library = _started(path, whole.slice(0, whole.size() - 20))
	library.add([], _bp("Mine"))
	SafeFile.untold()
	SafeFile.locked_for_test = ""
	library.catch_up()
	var said := SafeFile.untold()
	check(said.size() == 1 and said[0].contains(broken.get_file()) and _names(BpLibrary.new().records) == ["Mine", "A", "B"], "locked, then damaged: said too: %s" % [said])
	# The spare copy can't be opened: what only it has isn't given up.
	SafeFile.locked_for_test = path + SafeFile.SPARE
	var cut := whole.slice(0, whole.size() - 20)
	library = _started(path, cut, [_bp("Old")])
	library.add([], _bp("Mine"))
	check(FileAccess.get_file_as_bytes(path) == cut and SafeFile.untold().size() == 1, "the spare copy is locked: the file waits for it")
	SafeFile.locked_for_test = ""
	library.catch_up()
	check(_names(BpLibrary.new().records) == ["A", "B", "Mine", "Old"], "and then has what was in it: %s" % [_names(BpLibrary.new().records)])
	# Damaged while the game runs: what is here is in no file any more, and stays.
	library = _started(path, whole)
	put_bytes(path, cut)
	SafeFile.untold()
	library.add([], _bp("Mine"))
	check(_names(BpLibrary.new().records) == ["A", "B", "C", "Mine"] and FileAccess.get_file_as_bytes(broken) == cut and SafeFile.untold().size() == 1,
		"damaged since it was read: %s" % [_names(BpLibrary.new().records)])
	# A full disk, and meanwhile another Zenith writes: the change that wasn't written is still there.
	library = _started(path, whole)
	SafeFile.arrives_for_test = 0
	library.add([], _bp("Mine"))
	SafeFile.arrives_for_test = -1
	BpLibrary.new().add([], _bp("Other"))
	library.finish()
	check(_names(BpLibrary.new().records) == ["A", "B", "C", "Mine", "Other"], "not written, and changed by another Zenith: %s" % [_names(BpLibrary.new().records)])
	SafeFile.untold()


## A big damaged library is read as the game starts: how long that takes.
func _library_time() -> void:
	var entities: Array = []
	for i in 95:
		entities.append({"entity_number": i + 1, "name": "transport-belt", "position": {"x": i + 0.5, "y": -i - 0.5}, "direction": 4})
	var records: Array = []
	for i in 1200:
		var r := _bp("Print %d" % i)
		r["blueprint"]["entities"] = entities
		if i % 2 == 0:
			records.append(r)
		else:
			var book := BpLibrary.BpString.empty("blueprint_book")
			BpLibrary.BpString.set_pages(book, [r, _bp("Page"), _bp("Last page")])
			records.append(book)
	var text := JSON.stringify({"version": 1, "records": records})
	var at := Time.get_ticks_msec()
	var library := _started(base.path_join("time/blueprints.json"), text.replace("Print 600\"", "Print 600").to_utf8_buffer())
	var took := Time.get_ticks_msec() - at
	print("a damaged library of %.1f MB, %d records: read, kept and written anew in %d ms" % [text.length() / 1e6, records.size(), took])
	check(library.records.size() == 1199 and took < 20000, "a big damaged library: %d records in %d ms" % [library.records.size(), took])
	SafeFile.untold()


func _soon() -> void:
	for script: GDScript in [BuildingModels, VisualTurns]:
		var path: String = script.PATH
		var change := func(n: int) -> void:
			if script == BuildingModels:
				BuildingModels.choose("world", n, "zip:Some")
			else:
				VisualTurns._use("world")
				VisualTurns._keep(n, 1)
		change.call(1)
		change.call(2)
		check(not FileAccess.file_exists(path), "%s waits a moment" % path)
		await get_tree().create_timer(SafeFile.SOON_SEC + 0.5).timeout
		SafeFile.finish()
		var was := text_of(path)
		check(was.contains("1=") and was.contains("2="), "%s is written once for both: %s" % [path, was.replace("\n", " ")])
		SafeFile.arrives_for_test = 5
		change.call(3)
		SafeFile.finish()
		check(text_of(path) == was and SafeFile.untold().size() == 1, "a full disk: %s is as it was, and it is said" % path)
		SafeFile.arrives_for_test = -1
		change.call(4)
		SafeFile.finish()
		check(text_of(path).contains("3=") and text_of(path).contains("4="), "leaving the game writes %s at once" % path)
		# A newer text is never overtaken by an older one still waiting for a worker.
		SafeFile.soon(path, func() -> String: return "[older]\n\na=1\n")
		SafeFile._send()
		SafeFile.soon(path, func() -> String: return "[newer]\n\na=1\n")
		SafeFile.finish()
		await get_tree().create_timer(0.3).timeout
		check(text_of(path).contains("newer"), "the newest text of %s stays" % path)
		# Quitting while every worker is busy: what waits for one is written all the same.
		var hold := Semaphore.new()
		var tasks: Array = []
		for i in OS.get_processor_count() * 2:
			tasks.append(WorkerThreadPool.add_task(func() -> void: hold.wait(), true))
		SafeFile.soon(path, func() -> String: return "[last]\n\na=1\n")
		SafeFile._send()
		SafeFile.finish()
		check(text_of(path).contains("last"), "all workers busy: the last text of %s is written at the end" % path)
		SafeFile.soon(path, func() -> String: return "[after]\n\na=1\n")
		SafeFile.finish()
		for task: int in tasks:
			hold.post()
		for task: int in tasks:
			WorkerThreadPool.wait_for_task_completion(task)
		await get_tree().create_timer(0.3).timeout
		check(text_of(path).contains("after"), "and the worker that comes to it later changes nothing of %s" % path)


class SomeSave:
	extends RefCounted
	var id := "some-weather"

	func save_key() -> String:
		return "A world"


## A slow disk (a flush took up to 1.3 s on a test PC): what is written while a game runs never waits for it on the main thread,
## and nothing is lost or overtaken by that. Counted by thread, not timed.
func _while_playing() -> void:
	SafeFile.untold()
	AddonStorage.root = base.path_join("playing")
	var some := SomeSave.new()
	var storage := AddonStorage.new(some, some)
	var file := AddonStorage.root.path_join("some-weather/saves/A world/weather.json")
	var kept := func() -> Variant: return JSON.parse_string(text_of(file))
	var main := OS.get_thread_caller_id()
	var flushes: Array = []  # the thread of each
	var usec := 0
	SafeFile.flush_for_test = func() -> void:
		flushes.append(OS.get_thread_caller_id())
		OS.delay_msec(300)
	for i in 3:  # (Immersive Weather's, every 20 s)
		var at := Time.get_ticks_usec()
		check(storage.write({"hold_left": i}, "weather"), "an add-on's data is taken")
		usec = maxi(usec, Time.get_ticks_usec() - at)
		check(storage.read("weather") == {"hold_left": float(i)}, "and read again at once: %s" % storage.read("weather"))
		while SafeFile.waiting(file) != null:
			OS.delay_msec(1)
		check(kept.call() == {"hold_left": float(i)}, "it is in the file")
	print("a disk that takes 300 ms: an add-on's write holds the main thread %.2f ms at most" % (usec / 1000.0))
	check(flushes.size() == 3 and not flushes.has(main), "the main thread never waits for the disk: %d of %d flushes" % [flushes.count(main), flushes.size()])
	flushes.clear()
	var server := base.path_join("playing-server")
	put(server.path_join("saves/_autosave1.zip"), "an autosave")
	put(server.path_join("saves/_autosave2.zip"), "another")
	var launcher := ServerLauncher.new()
	launcher.data_dir = server
	launcher.save_target_name = "Mine"
	launcher.save_path = server.path_join("saves/Mine.zip")
	launcher.record_autosave("_autosave1")
	launcher.record_autosave("_autosave2")
	check(not flushes.has(main), "nor for an autosave's note: %d flushes" % flushes.count(main))
	for n in [1, 2]:
		check(not Saves.lookup_autosave_origin(server.path_join("saves/_autosave%d.zip" % n), server).is_empty(), "autosave %d is known when asked for" % n)
	launcher.free()
	SafeFile.finish()
	# While the first is being written, two more: only the newest of them, after it.
	flushes.clear()
	var hold := Semaphore.new()
	SafeFile.flush_for_test = func() -> void:
		flushes.append(OS.get_thread_caller_id())
		if OS.get_thread_caller_id() != main:
			hold.wait()
	storage.write({"n": 10}, "weather")
	while flushes.is_empty():
		OS.delay_msec(1)
	storage.write({"n": 11}, "weather")
	storage.write({"n": 12}, "weather")
	check(storage.read("weather") == {"n": 12.0} and kept.call() == {"hold_left": 2.0}, "the newest is read while an older one is written")
	check(not SafeFile.settle(50), "a disk that doesn't answer is waited for with a limit")
	hold.post(2)
	SafeFile.finish()
	check(kept.call() == {"n": 12.0} and flushes.size() == 2, "the newest is what stays, in %d writes for 3" % flushes.size())
	SafeFile.flush_for_test = Callable()
	SafeFile.arrives_for_test = 3
	storage.write({"n": 13}, "weather")
	SafeFile.finish()
	check(kept.call() == {"n": 12.0} and SafeFile.untold().size() == 1 and SafeFile.failed(file), "a full disk is still told of")
	SafeFile.arrives_for_test = -1
	storage.write({"n": 14}, "weather")
	SafeFile.finish()
	check(kept.call() == {"n": 14.0} and not SafeFile.failed(file) and parts_in(file.get_base_dir()).is_empty(), "and the next one is kept")


func _unpacked() -> void:
	var zip_path := base.path_join("packs/Some_1.0.0.zip")
	DirAccess.make_dir_recursive_absolute(zip_path.get_base_dir())
	var zip := ZIPPacker.new()
	zip.open(zip_path)
	for file: String in ["Some/addon.json", "Some/model.glb"]:
		zip.start_file(file)
		zip.write_file("some contents of a file".to_utf8_buffer())
		zip.close_file()
	zip.close()
	var dest := base.path_join("packs/cache/some")
	var addon := {"zip": zip_path, "dir": base.path_join("addon-cache/some"), "version": "1.0.0", "inner": "Some/"}
	SafeFile.arrives_for_test = 5
	check(ModelPacks.unzip(zip_path, dest).contains("disk full") and not DirAccess.dir_exists_absolute(dest), "half a model pack isn't installed")
	check(AddonLoader.unpack(addon).contains("disk full") and not FileAccess.file_exists(str(addon["dir"]).path_join(".zenith-unpacked")), "nor half an add-on")
	put(base.path_join("bridge/info.json"), "{\"version\": \"1.0.0\"}")
	DirAccess.make_dir_recursive_absolute(base.path_join("bridge-copy"))
	check(BridgeLink._copy_files(base.path_join("bridge"), base.path_join("bridge-copy")) != OK, "nor half of the bridge")
	SafeFile.arrives_for_test = -1
	check(ModelPacks.unzip(zip_path, dest) == "" and FileAccess.file_exists(dest.path_join("Some/model.glb")), "with room the pack is")
	check(AddonLoader.unpack(addon) == "" and FileAccess.file_exists(str(addon["dir"]).path_join("model.glb")), "and the add-on")


## An index or a picture of a cache that is empty or cut off is read as none, and made again.
func _caches() -> void:
	var dir := base.path_join("caches")
	DirAccess.make_dir_recursive_absolute(dir)
	var tidy := CacheTidy.new(dir, ".bin", 1000)
	tidy._now = {"": [0, PackedStringArray(["a"]), PackedInt64Array([1]), PackedInt64Array([2]), PackedStringArray()]}
	tidy._write_index()
	MapDiskCache._write_zstd(dir.path_join("map"), {"a": "text".repeat(5000)})
	var image := Image.create_empty(16, 16, false, Image.FORMAT_RGBA8)
	NatureLooks._write_image_cache(dir.path_join("nature"), "key", [image])
	ShaderRefresh._write_hashes_file(dir.path_join("hashes"), {"a": "b"}, "d", "e", "v")
	ShaderRefresh._write_build_file(dir.path_join("build"), "stamp", 1)
	var payload := PackedByteArray()
	payload.resize(5000)
	LodCache.WriteJob.write_file(dir.path_join("lod"), payload)
	ChunkDiskCache._write_region_file(dir.path_join("chunks"), payload)
	var reads := {
		CacheTidy.INDEX: func(_p: String) -> bool:
			var t := CacheTidy.new(dir, ".bin", 1000)
			t._read_index()
			return t._known.is_empty(),
		"map": func(p: String) -> bool: return MapDiskCache._read_zstd(p) == null,
		"nature": func(p: String) -> bool: return NatureLooks._read_image_cache(p, "key").is_empty(),
		"hashes": func(p: String) -> bool: return ShaderRefresh._read_hashes_file(p).is_empty(),
		"build": func(p: String) -> bool: return str(ShaderRefresh._read_build_file(p).get("stamp", "")) != "stamp",
		"lod": func(p: String) -> bool: return LodCache._read_region_file(p, 0, 0, 0).is_empty(),
		"chunks": func(p: String) -> bool: return ChunkDiskCache._read_region_file(p, 0, 0, 0).is_empty(),
	}
	for size: int in [1, 4095, 4096, 65535, 65536, 65537, 1 << 20]:
		var raw := Crypto.new().generate_random_bytes(size)
		var by_godot := dir.path_join("godot")
		var g := FileAccess.open_compressed(by_godot, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
		g.store_buffer(raw)
		g.close()
		LodCache.WriteJob.write_file(dir.path_join("ours"), raw)
		for written: String in [by_godot, dir.path_join("ours")]:
			check(SafeFile.is_whole_compressed(written), "%d bytes compressed by %s are whole" % [size, written.get_file()])
			var all := FileAccess.get_file_as_bytes(written)
			for less: int in [1, 5, all.size() / 2]:
				var f := FileAccess.open(written, FileAccess.WRITE)
				f.store_buffer(all.slice(0, all.size() - less))
				f.close()
				check(not SafeFile.is_whole_compressed(written), "and not without the last %d" % less)
	for file: String in reads:
		var path := dir.path_join(file)
		var whole := FileAccess.get_file_as_bytes(path)
		check(whole.size() > 0 and (file in ["lod", "chunks"] or not bool(reads[file].call(path))), "cache %s: whole, it is read" % file)
		for size: int in [0, 4, whole.size() / 2]:
			var f := FileAccess.open(path, FileAccess.WRITE)
			f.store_buffer(whole.slice(0, size))
			f.close()
			check(bool(reads[file].call(path)), "cache %s: %d of its %d bytes are as good as none" % [file, size, whole.size()])
	DirAccess.make_dir_recursive_absolute(PackCheck.CACHE_DIR)
	put(PackCheck.CACHE_DIR.path_join(PackCheck.PACKS_FILE), "")
	PackCheck._answers_read = false
	check(PackCheck.known("zip:a", "s", "i") == null, "no answers about packs: they are checked again")
	put(PediaCache.cache_path("fp"), "")
	check(PediaCache.load_for("fp").is_empty(), "an empty Factoriopedia is built again")


## A ConfigFile saved the plain way loses the player's file on a full disk: none is outside the tests' own tools.
func _nothing_else_writes() -> void:
	var plain := RegEx.create_from_string("(?m)^[^#\\n]*\\b_?(cfg|config)\\.save\\(")
	var found: Array = []
	var dirs := ["res://scripts"]
	while not dirs.is_empty():
		var dir: String = dirs.pop_back()
		for sub in DirAccess.get_directories_at(dir):
			if sub != "debug":
				dirs.append(dir.path_join(sub))
		for file in DirAccess.get_files_at(dir):
			# (perf_game.gd writes the settings of a test's own Zenith.)
			if file.ends_with(".gd") and file != "perf_game.gd" and plain.search(FileAccess.get_file_as_string(dir.path_join(file))) != null:
				found.append(dir.path_join(file))
	check(found.is_empty(), "written by safe_file.gd instead: %s" % [found])


func _how_long() -> void:
	var path := base.path_join("time.cfg")
	var times: Array = []
	for i in 40:
		var text := "[a]\n\nkey=%d\n" % i + "x".repeat(8000)
		var at := Time.get_ticks_usec()
		SafeFile.write_text(path, text)
		times.append(Time.get_ticks_usec() - at)
	times.sort()
	print("an 8 KB file written, flushed and compared: median %.1f ms, worst %.1f ms" % [times[20] / 1000.0, times[39] / 1000.0])
