extends SceneTree
## world_facts.gd: what Zenith writes down about a world for the launcher. Real files in a folder of the test's own, a stand-in
## for the menu and for the bridge's answers. The bridge's side: tools/mod_tests/bridge_world/91_world_facts.py; with real
## Factorio and the launcher's reader: tools/world_facts_check.py.

const TestEnv := preload("res://tests/test_env.gd")
const Facts := preload("res://scripts/menu/world_facts.gd")
const Files := preload("res://scripts/menu/save_files.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const Settings := preload("res://scripts/menu/settings.gd")

const ID := "0a1b2c3d"


class Model extends RefCounted:
	signal world_facts_received(msg: Dictionary)
	var asked: Array = []
	func request_world_facts(mods: bool) -> void:
		asked.append(mods)


class Menu extends Node:
	var world := {}  # world_save.gd's
	var model: Object = null
	var in_place := true
	var surface := 1
	func played_world() -> Dictionary:
		if world.is_empty():
			return {}
		return {"ref": world, "in_place": in_place, "mark": str(world.get("mark", "")), "name": str(world["name"]), "path": str(world["path"]),
			"pending": bool(world.get("pending", false)), "saved": Facts.saved_as(world), "surface": surface}
	func facts_model() -> Object:
		return model


var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


func _initialize() -> void:
	TestEnv.isolate("world-facts")
	Paths.user_data_dir = OS.get_temp_dir().replace("\\", "/").path_join("zenith-tests/world-facts-%d-user" % OS.get_process_id())
	_run.call_deferred()


func _run() -> void:
	_numbers()
	_the_file()
	_every_place()
	_not_ours()
	_older_save()
	await _a_game()
	await _dont_save()
	await _switched_off()
	await _no_answer()
	await _copies()
	await _deleting()
	_a_full_disk()
	TestEnv._remove_tree(Paths.user_data_dir)
	TestEnv.clean()
	print("world_facts_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)


# --- helpers ---------------------------------------------------------------------------------

func answer(ticks: float, more := {}) -> Dictionary:
	# (numbers as JSON gives them: floats)
	var msg := {"t": "wfacts", "tk": ticks, "vis": ["nauvis"], "un": ["nauvis", "vulcanus"], "pf": 2.0, "rk": 14.0, "rd": 87.0, "rt": 254.0,
		"rc": "rocket-silo", "won": 0.0}
	msg.merge(more, true)
	return msg


func text(id := ID) -> String:
	return FileAccess.get_file_as_string(Facts.file_of(id)) if FileAccess.file_exists(Facts.file_of(id)) else ""


func file(id := ID) -> Dictionary:
	var v: Variant = JSON.parse_string(text(id)) if text(id) != "" else null
	return v if v is Dictionary else {}


func put(what: String, id := ID) -> void:
	DirAccess.make_dir_recursive_absolute(Facts.dir())
	var f := FileAccess.open(Facts.file_of(id), FileAccess.WRITE)
	f.store_string(what)
	f.close()


func clear() -> void:
	TestEnv._remove_tree(Facts.dir())
	Facts._newest = {}
	Facts._owed = {}


var _next := 0

func serial() -> int:
	_next += 1
	return _next


func world(name := "Alpha") -> Dictionary:
	return {"mark": ID, "path": "C:/some where/%s.zip" % name, "name": name}


## Until the jobs given to the workers are done.
func written() -> void:
	for i in 5:
		await process_frame
	while Facts.Workers.in_flight().contains("world facts"):
		await process_frame


func a_game() -> Array:
	clear()
	var menu := Menu.new()
	menu.world = {"mark": ID, "path": "C:/some where/Alpha.zip", "name": "Alpha", "identity": {"sum": "1"}, "pending": false}
	menu.model = Model.new()
	var node := Facts.new()
	node.fe = menu
	node.set_process(false)  # (the test looks itself)
	root.add_child(node)
	node.add_child(menu)  # (freed with it)
	return [node, menu, menu.model]


# --- the cases -------------------------------------------------------------------------------

func _numbers() -> void:
	var f := Facts.facts_of(answer(5184000.0, {"won": 1.0}))
	check(f == {"ticks": 5184000, "planets": ["nauvis"], "unlocked": ["nauvis", "vulcanus"], "platforms": 2, "rockets": 14,
		"research": {"done": 87, "total": 254}, "current": "rocket-silo", "won": true}, "the bridge's words in the file's: %s" % f)
	f = Facts.facts_of(answer(60.0, {"sp": [["red", 1.0], ["green", 0.0], [3, 1.0], "x", ["", 1.0]]}))
	check(f.get("science") == {"done": ["red"], "all": ["red", "green"]}, "the science packs, and those that were used: %s" % f)
	check(not Facts.facts_of(answer(60.0, {"sp": {}})).has("science"), "without any there is nothing about them")
	f = Facts.facts_of({"t": "wfacts", "tk": 60.0, "rd": 0.0, "rt": 0.0, "vis": {}, "un": "x", "pf": -1.0, "rc": 3})
	check(f == {"ticks": 60}, "what isn't there or can't be is left out: %s" % f)


func _the_file() -> void:
	clear()
	var facts := Facts.facts_of(answer(5184000.0))
	facts["mods"] = Facts.mods_of([["base", "2.1.28"], ["flib", "0.16.2"], "junk", []])
	facts["seen"] = {"nauvis": 18}
	check(Facts.write(world(), facts, 90.4, serial()), "the file is written")
	var d := file()
	check(d["format"] == 1 and d["id"] == ID and d["name"] == "Alpha" and d["save"] == "Alpha.zip" and d["factorio"] == "2.1.28" and str(d["zenith"]) != ""
		and absf(float(d["written"]) - Time.get_unix_time_from_system()) < 60.0, "whose it is, and of when: %s" % d)
	check(d["ticks"] == 5184000 and d["zenith_seconds"] == 90 and d["planets"] == ["nauvis"] and d["mods"].size() == 2 and d["mods"][1] == {"name": "flib", "version": "0.16.2"}
		and d["current"] == "rocket-silo" and d["won"] == false, "what is known: %s" % d)
	check(not RegEx.create_from_string("\\d\\.0\\b(?!\")").search(text().replace("2.1.28", "").replace("0.16.2", "")) and not text().contains("some where"),
		"whole numbers are written whole, and no path: %s" % text())
	check(DirAccess.get_files_at(Facts.dir()) == PackedStringArray([ID + ".json"]), "nothing else is left beside it")
	Facts.write(world("Renamed"), Facts.facts_of(answer(6000000.0)), 9.6, serial())
	d = file()
	check(d["zenith_seconds"] == 100 and d["ticks"] == 6000000 and d["save"] == "Renamed.zip" and d["seen"] == {"nauvis": 18.0}, "the next session is added to it: %s" % d)
	var newest := serial()
	Facts.write(world("Renamed"), Facts.facts_of(answer(7000000.0)), 0.0, newest)
	Facts.write(world("Alpha"), Facts.facts_of(answer(6500000.0)), 20.0, newest - 1)
	d = file()
	check(d["ticks"] == 7000000 and d["save"] == "Renamed.zip" and d["zenith_seconds"] == 120 and not text().contains(".0,"), "a job that was overtaken adds its time only: %s" % text())
	var many := {"ticks": 1, "mods": range(500).map(func(i: int) -> Dictionary: return {"name": "m%d" % i + "x".repeat(3000), "version": "1"})}
	Facts.write(world(), many, 0.0, serial())
	check(text().to_utf8_buffer().size() <= Facts.MOST_BYTES and file()["mods"].size() > 100, "the mods are cut rather than the file too large: %d" % text().length())
	check(Facts.mods_of(range(900).map(func(i: int) -> Array: return ["m%d" % i, "1"])).size() == 500, "500 mods at most")
	check(not Facts.write({"mark": "", "path": "", "name": "x"}, facts, 1.0, serial()) and DirAccess.get_files_at(Facts.dir()).size() == 1, "a world without an id has no file")


## The launcher reads each field where docs/SAVES-IN-PLACE.md shows it: the whole file, and the example there, field by field.
func _every_place() -> void:
	clear()
	var facts := Facts.facts_of(answer(5184000.0, {"vis": ["nauvis", "vulcanus"], "un": ["fulgora", "nauvis", "vulcanus"],
		"sp": [["automation-science-pack", 1.0], ["logistic-science-pack", 0.0]]}))
	facts["mods"] = Facts.mods_of([["base", "2.1.28"], ["space-age", "2.1.28"]])
	facts["seen"] = {"nauvis": 18, "vulcanus": 3100000}
	Facts.write({"mark": "5d3c01af", "path": "C:/x/My Factory.zip", "name": "My Factory"}, facts, 7260.0, serial())
	var d := file("5d3c01af")
	var version := str(ProjectSettings.get_setting("application/config/version", ""))
	var wanted := {"format": 1, "id": "5d3c01af", "name": "My Factory", "save": "My Factory.zip", "written": d.get("written"), "zenith": version,
		"factorio": "2.1.28", "ticks": 5184000, "zenith_seconds": 7260,
		"mods": [{"name": "base", "version": "2.1.28"}, {"name": "space-age", "version": "2.1.28"}],
		"planets": ["nauvis", "vulcanus"], "unlocked": ["fulgora", "nauvis", "vulcanus"], "platforms": 2, "rockets": 14,
		"research": {"done": 87, "total": 254}, "science": {"done": ["automation-science-pack"], "all": ["automation-science-pack", "logistic-science-pack"]},
		"current": "rocket-silo", "won": false, "seen": {"nauvis": 18, "vulcanus": 3100000}}
	wanted = JSON.parse_string(JSON.stringify(wanted))
	check(d == wanted, "every field in its place, and no other: %s" % d)
	var doc := FileAccess.get_file_as_string(ProjectSettings.globalize_path("res://").path_join("../docs/SAVES-IN-PLACE.md"))
	var from := doc.find("```json")
	var example: Variant = JSON.parse_string(doc.substr(from + 7, doc.find("```", from + 7) - from - 7)) if from >= 0 else null
	if example is Dictionary:
		example["written"] = d.get("written")
		example["zenith"] = version
	check(example is Dictionary and example == wanted, "the example in the documentation is what is written: %s" % [example])


func _not_ours() -> void:
	clear()
	var facts := Facts.facts_of(answer(100.0))
	var newer := "{\"format\": 2, \"ticks\": \"in a way nobody here knows\"}"
	put(newer)
	check(not Facts.write(world(), facts, 5.0, serial()) and text() == newer, "a newer Zenith's file stays as it is")
	for broken: String in ["{\"format\": 1, \"ti", "", "[1]", "{\"ticks\": 5}", "{\"format\": 1, \"id\": \"ffffffff\"}", "{\"format\": \"1\"}"]:
		put(broken)
		check(Facts.write(world(), facts, 5.0, serial()) and file().get("zenith_seconds") == 5 and file()["ticks"] == 100, "after a broken file a new one: %s" % broken)
		check(FileAccess.get_file_as_string(Facts.file_of(ID) + Facts.BROKEN) == broken, "and the broken one is kept beside it: %s" % broken)
	put(JSON.stringify({"format": 1, "id": ID, "zenith_seconds": "long", "seen": [1], "mods": 3}))
	check(Facts.write(world(), facts, 5.0, serial()) and file()["zenith_seconds"] == 5 and file()["seen"] == {"nauvis": 100.0}, "nonsense in it is taken for nothing: %s" % file())


func _older_save() -> void:
	clear()
	Facts.write(world(), Facts.facts_of(answer(9000.0, {"vis": ["nauvis", "vulcanus"]})), 1.0, serial())
	Facts.write(world(), Facts.facts_of(answer(20000.0, {"vis": ["nauvis"]})), 1.0, serial())
	check(file()["planets"] == ["nauvis", "vulcanus"], "a planet once noted stays: %s" % file())
	Facts.write(world(), Facts.facts_of(answer(5000.0, {"vis": ["nauvis"]})), 1.0, serial())
	check(file()["planets"] == ["nauvis"] and file()["ticks"] == 5000 and file()["zenith_seconds"] == 3, "but not in an older save, in which nobody was there yet: %s" % file())


func _a_game() -> void:
	var g := a_game()
	var node: Node = g[0]
	var menu: Menu = g[1]
	var model: Model = g[2]
	menu.model = null
	node.look()
	check(model.asked.is_empty(), "nothing is asked before the game is ready")
	menu.model = model
	node.look()
	check(model.asked == [true], "at the join, the mods too: %s" % [model.asked])
	model.world_facts_received.emit({"t": "wfacts", "part": 1.0, "parts": 2.0, "ml": [["base", "2.1.28"]]})
	model.world_facts_received.emit({"t": "wfacts", "part": 2.0, "parts": 2.0, "ml": [["flib", "1.0.0"]]})
	model.world_facts_received.emit(answer(1000.0))
	await written()
	check(file().get("ticks") == 1000 and file()["mods"].size() == 2 and file()["save"] == "Alpha.zip", "what was loaded is in the file at once: %s" % file())
	node._process(0.1)
	check(model.asked.size() == 1, "not asked all the time")
	menu.surface = 2
	node.look()
	check(model.asked == [true, false], "on another surface, now without the mods: %s" % [model.asked])
	model.world_facts_received.emit(answer(2000.0, {"vis": ["nauvis", "vulcanus"]}))
	node._process(Facts.INTERVAL)
	check(model.asked.size() == 3, "and every few minutes")
	await written()
	check(file()["ticks"] == 1000 and file()["planets"] == ["nauvis"] and file()["zenith_seconds"] == 180, "the file stays with what the save holds; the time played goes on: %s" % file())
	# Save game: asked as Factorio writes it, and in the file once the player's save is written.
	menu.world["pending"] = true
	node.look()
	check(model.asked.size() == 4, "asked when a save starts")
	model.world_facts_received.emit(answer(3000.0, {"vis": ["nauvis"]}))
	menu.world.merge({"pending": false, "identity": {"sum": "2"}}, true)
	node.look()
	await written()
	check(file()["ticks"] == 3000 and file()["planets"] == ["nauvis", "vulcanus"] and file()["mods"].size() == 2, "saved: all of it: %s" % file())
	# The same, with the answer coming after the save.
	menu.world["pending"] = true
	node.look()
	menu.world.merge({"pending": false, "identity": {"sum": "3"}, "path": "C:/some where/Beta.zip", "name": "Beta"}, true)
	node.look()
	model.world_facts_received.emit(answer(4000.0))
	await written()
	check(file()["ticks"] == 4000 and file()["save"] == "Beta.zip", "an answer that comes after the save is that save's; saved as another: %s" % file())
	# Saved between two looks, and the first answer is lost.
	menu.world["identity"] = {"sum": "3b"}
	var asked := model.asked.size()
	node.look()
	node._process(Facts.AGAIN)
	check(model.asked.size() == asked + 2, "a save that nobody saw begin is asked about after it, and again when no answer comes")
	model.world_facts_received.emit(answer(4500.0))
	node._process(Facts.AGAIN)
	await written()
	check(file()["ticks"] == 4500 and model.asked.size() == asked + 2, "and that is what the save holds: %s" % file())
	# Saved and left between two looks.
	model.world_facts_received.emit(answer(5000.0))
	menu.world["identity"] = {"sum": "4"}
	menu.world = {}
	node.look()
	await written()
	check(file()["ticks"] == 5000, "saved and left at once: %s" % file())
	check(model.world_facts_received.get_connections().is_empty(), "nothing listens after that")
	node.free()


func _dont_save() -> void:
	var g := a_game()
	var node: Node = g[0]
	node.look()
	g[2].world_facts_received.emit(answer(1000.0))
	node._process(60.0)
	g[2].world_facts_received.emit(answer(4600.0, {"rk": 99.0}))
	g[1].world = {}
	node.look()
	await written()
	check(file()["ticks"] == 1000 and file()["rockets"] == 14 and file()["zenith_seconds"] == 60, "left without saving: the save's facts, and the time played: %s" % file())
	node.free()


func _switched_off() -> void:
	var g := a_game()
	var node: Node = g[0]
	Settings.set_value("factorio", "world_facts", false)
	node.look()
	check(g[2].asked.is_empty() and not DirAccess.dir_exists_absolute(Facts.dir()), "switched off: nothing asked, nothing written")
	Settings.set_value("factorio", "world_facts", true)
	node.look()
	g[2].world_facts_received.emit(answer(1000.0))
	await written()
	var was := text()
	node._process(50.0)
	Settings.set_value("factorio", "world_facts", false)
	node.look()
	node._process(500.0)
	node.leave()
	await written()
	check(was != "" and text() == was, "switched off while playing: the file stays as it was")
	Settings.reset_value("factorio", "world_facts")
	node.free()


func _no_answer() -> void:
	var g := a_game()
	var node: Node = g[0]
	node.look()
	node._process(400.0)
	g[1].world = {}
	node.look()
	await written()
	check(not DirAccess.dir_exists_absolute(Facts.dir()), "a bridge that doesn't answer: no file")
	# Somebody else's game: the menu says {} for it (front_end.gd played_world, world_save_test.gd).
	node._process(400.0)
	check(g[2].asked.size() == 2, "and nothing is asked without a world of our own: %s" % [g[2].asked])
	node.free()


func _copies() -> void:
	var g := a_game()
	var node: Node = g[0]
	var menu: Menu = g[1]
	menu.in_place = false
	var path := Paths.user_data_dir.path_join("Copy.zip")
	_save(path, "copied")
	menu.world = {"path": path, "name": "Copy"}
	node.look()
	g[2].world_facts_received.emit(answer(1000.0))
	g[2].world_facts_received.emit(answer(2000.0))
	await written()
	var id := Files.world_mark(path)
	check(id.length() == 8 and file(id).get("ticks") == 2000, "a world played as a copy: its id from the save, and as last seen: %s" % file(id))
	node.free()
	await written()


func _save(path: String, init: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var zip := ZIPPacker.new()
	zip.open(path)
	for part: Array in [["level.dat0", "map"], ["level-init.dat", init]]:
		zip.start_file("world/" + str(part[0]))
		zip.write_file(str(part[1]).to_utf8_buffer())
		zip.close_file()
	zip.close()


func _deleting() -> void:
	clear()
	var trashed: Array = []
	Files._trash = func(path: String) -> bool:
		trashed.append(path.get_file())
		return DirAccess.remove_absolute(path) == OK
	var saves := Paths.user_data_dir.path_join("the saves")
	Settings.set_value("factorio", "saves", saves)
	Settings.set_value("factorio", "server_data", Paths.user_data_dir.path_join("the data"))
	_save(saves.path_join("One.zip"), "one")
	_save(saves.path_join("folder/deeper/One again.zip"), "one")
	var id := Files.world_mark(saves.path_join("One.zip"))
	put("{\"format\": 1}", id)
	put("{\"format\": 1}", "ffffffff")
	DirAccess.remove_absolute(saves.path_join("One.zip"))
	Facts.save_deleted(id)
	check(trashed.is_empty(), "another save of the same world is there still: its file stays")
	DirAccess.remove_absolute(saves.path_join("folder/deeper/One again.zip"))
	Facts.save_deleted(id)
	Facts.save_deleted("")
	check(trashed == [id + ".json"] and Facts.count() == 1, "with the last of them it goes, and no other: %s" % [trashed])
	put("{", "0000000a")
	Files.swap(Facts.file_of("0000000a"), Facts.file_of("0000000a") + Facts.BROKEN)
	var other := FileAccess.open(Facts.dir().path_join("notes.txt"), FileAccess.WRITE)
	other.store_string("the player's")
	other.close()
	var n: int = await Facts.delete_all(self)
	check(n == 2 and Facts.count() == 0 and DirAccess.get_files_at(Facts.dir()) == PackedStringArray(["notes.txt"]), "all of them, and nothing that isn't Zenith's: %d" % n)


## What was written is read back before it takes the file's name (save_files.gd _write). Here it can't even be written.
func _a_full_disk() -> void:
	clear()
	Facts.write(world(), Facts.facts_of(answer(1000.0)), 10.0, serial())
	var was := text()
	DirAccess.make_dir_recursive_absolute(Files.SafeFile.part_of(Facts.file_of(ID)))
	check(not Facts.write(world(), Facts.facts_of(answer(2000.0)), 7.0, serial()) and text() == was, "what can't be written leaves the old file as it was")
	DirAccess.remove_absolute(Files.SafeFile.part_of(Facts.file_of(ID)))
	check(Facts.write(world(), Facts.facts_of(answer(3000.0)), 3.0, serial()) and file()["zenith_seconds"] == 20 and file()["ticks"] == 3000, "and its time isn't lost: %s" % file())
