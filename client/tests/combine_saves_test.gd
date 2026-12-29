extends SceneTree
## combine_saves.gd (docs/SAVES-IN-PLACE.md, "Combining the worlds") on real files in folders of the test's own: whatever happens, each
## world is whole in a place the list shows. For the crashes this script starts itself again (--die-at=) and that Zenith is killed at
## that step, or at any moment.
##
## --second-drive=<an empty folder on another drive than the system's temp folder>: the same with two real drives.
## --only=_names,_folders: only these parts. --kills=N: so many at any moment (8).

const TestEnv := preload("res://tests/test_env.gd")
const Combine := preload("res://scripts/menu/combine_saves.gd")
const Programs := preload("res://scripts/menu/programs.gd")
const CombineWindow := preload("res://scripts/menu/combine_window.gd")
const Files := preload("res://scripts/menu/save_files.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const STEPS := ["claimed", "begun", "looked", "listed", "copying", "copied", "arrived", "kept", "moved", "followed", "done", "noted"]
const OF_COPIES := ["copying", "copied", "kept"]
static var NOTHING := func(_name: String) -> void: pass

var fails := 0
var passes := 0
var mine := ""
var theirs := ""
var to := ""  # the folder Zenith in it
var data := ""
var real_drives := false


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


func save(path: String, text: String, init := "") -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var zip := ZIPPacker.new()
	zip.open(path)
	for part: Array in [["level.dat0", text.repeat(200)], ["level-init.dat", init if init != "" else text], ["control.lua", "-- nothing\n"]]:
		zip.start_file("world/" + str(part[0]))
		zip.write_file(str(part[1]).to_utf8_buffer())
		zip.close_file()
	zip.close()


func text_in(path: String) -> String:
	var zip := ZIPReader.new()
	if zip.open(path) != OK:
		return "(damaged)"
	var all := zip.read_file("world/level.dat0").get_string_from_utf8()
	zip.close()
	return all.substr(0, all.length() / 200)


## Every save below `dir` that a list shows: what is in it -> where. Not the originals of copied ones, nor files without a save's name.
func texts(dir: String, out := {}) -> Dictionary:
	for file in DirAccess.get_files_at(dir) if DirAccess.dir_exists_absolute(dir) else PackedStringArray():
		if not file.ends_with(".zip"):
			continue
		var text := text_in(dir.path_join(file))
		if not out.has(text):
			out[text] = []
		out[text].append(dir.path_join(file))
	for sub in DirAccess.get_directories_at(dir) if DirAccess.dir_exists_absolute(dir) else PackedStringArray():
		if sub != Combine.OLD_FOLDER:
			texts(dir.path_join(sub), out)
	return out


func everywhere() -> Dictionary:
	return texts(theirs, texts(mine))


func originals() -> Dictionary:
	return texts(mine.path_join(Combine.OLD_FOLDER))


func link(at: String, target: String) -> void:
	DirAccess.make_dir_recursive_absolute(at.get_base_dir())
	Files._native().call("link_make", at, target)


func _initialize() -> void:
	var die := Settings.arg_value("--die-at=")
	if die != "":
		_die(die)
		return
	TestEnv.isolate("combine-saves")
	_start()
	if Combine.system() == null:
		check(false, "the native library has what combining needs")
	else:
		_all()
		var far := Settings.arg_value("--second-drive=").replace("\\", "/")
		if far != "":
			real_drives = true
			mine = far.path_join("zenith-saves-%d" % OS.get_process_id())
			Settings.set_value("factorio", "saves", mine)
			_two_real_drives()
			_all()
			TestEnv._remove_tree(mine)
	TestEnv.clean()
	print("combine_saves_test: %d passed, %d failed%s" % [passes, fails, "" if real_drives else " (NOT RUN: two real drives, --second-drive=)"])
	quit(1 if fails > 0 else 0)


func _all() -> void:
	var t := Time.get_ticks_msec()
	var only := Settings.arg_value("--only=")
	for part: Callable in [_moving, _what_stays, _names, _folders, _another_drive, _original_gone, _saved_meanwhile, _put_away_fails, _the_system_says_no, _a_poor_file_system, _held, _full_disk,
			_refused, _two_at_once, _killed_at_each_step, _killed_anywhere, _started_at_once, _half_a_copy, _found_again, _two_names, _the_old_name_again, _by_its_old_name, _autosaves, _the_list, _notes_held, _marker_held, _an_old_install, _older_zenith, _always_a_copy, _new_worlds, _said]:
		if only != "" and not str(part.get_method()) in only.split(","):
			continue
		part.call()
		print("  %s: %d ms, %d failed" % [part.get_method(), Time.get_ticks_msec() - t, fails])
		t = Time.get_ticks_msec()


func _start() -> void:
	var base := OS.get_environment("APPDATA").replace("\\", "/")
	theirs = base.path_join("Factorio/saves")
	to = theirs.path_join("Zenith")
	mine = base.path_join("zenith-saves")
	data = base.path_join("server-data")
	assert(base.contains("zenith-tests/"))  # (never the player's own)
	Settings.set_value("factorio", "saves", mine)
	Settings.set_value("factorio", "server_data", data)
	Combine.ask_factorio = func() -> bool: return false
	Files._trash = func(p: String) -> bool:
		check(false, "nothing of this goes to the recycle bin: " + p)
		return false
	_fresh()


func _fresh(other := false) -> void:
	for dir: String in [mine, theirs, data, Files.backups_dir(), Paths.user_data_dir.path_join("world-mods")]:
		TestEnv._remove_tree(dir)
	for file: String in [Combine.list_path(), Combine.marker_path(), Files.choices_path()]:
		for f: String in [file, file + Files.SafeFile.SPARE]:
			DirAccess.remove_absolute(f)
	for dir: String in [mine, theirs, data]:
		DirAccess.make_dir_recursive_absolute(dir)
	Settings.reset_value("factorio", "saves_combined")
	Combine.other_drive = other
	Combine.step = NOTHING
	save(mine.path_join("One.zip"), "one ")
	save(mine.path_join("Zwei ünd 世界.zip"), "two ")
	save(mine.path_join("Old/Deep/Three.zip"), "three ")
	save(theirs.path_join("One.zip"), "Factorio's one ")


func is_copying() -> bool:
	return real_drives or Combine.other_drive


func state_of(from: String) -> String:
	var out := ""
	for m: Dictionary in Combine.load_list()["moves"]:
		if m["from"] == from:
			out = str(m["state"])
	return out


# --- what follows ----------------------------------------------------------------------------

func _moving() -> void:
	for other: bool in [false, true]:
		_fresh(other)
		var one := mine.path_join("One.zip")
		var two := mine.path_join("Zwei ünd 世界.zip")
		var mark := Files.world_mark(one)
		var made := FileAccess.get_modified_time(one)
		Files.remember(one, mark, {"choice": "backup", "kept": "One 2026-01-01 10-00.zip", "at": 1234567})
		Files.note_last(one)
		var last_at := int(Files._choices()["last_at"])
		var backup := Files.backup(one)
		# A change of its mods that waits for this very save.
		var mods := Paths.user_data_dir.path_join("world-mods/%s.json" % mark)
		Files._write(mods, {"format": 1, "id": mark, "change": {"saves": [{"path": one, "size": FileAccess.get_size(one), "modified": made}], "mods": {"some-mod": true}}})
		# Played, and never saved: and an autosave of another of them.
		var world := Files.open(one, data)
		save(world["working"], "one, played ", "one ")
		var auto := Files.playing_dir(data).path_join("_autosave1.zip")
		OS.delay_msec(1100)
		save(auto, "two, autosaved ", "two ")
		Saves.record_autosave_origin(auto, "Zwei ünd 世界", two, data, FileAccess.get_sha256(two))
		var seen := Combine.found()
		check((seen["saves"] as Array).size() == 3 and int(seen["bytes"]) > 0, "three worlds are found: %s" % seen)
		var run := Combine.go()
		var tag := "two drives: " if is_copying() else "one drive: "
		check(run["why"] == "" and run["done"] == 3 and (run["left"] as Array).is_empty() and (run["twice"] as Array).is_empty(), tag + "moved: %s" % run)
		var now := texts(theirs)
		check(now.get("one ") == [to.path_join("One.zip")] and now.get("two ") == [to.path_join("Zwei ünd 世界.zip")] and now.get("three ") == [to.path_join("Old/Deep/Three.zip")]
			and now.get("Factorio's one ") == [theirs.path_join("One.zip")] and texts(mine).is_empty(), tag + "into the folder Zenith, with their folders, Factorio's own as they were: %s" % now)
		check(originals().size() == (3 if is_copying() else 0), tag + "the originals of what was copied are kept, all of them: %s" % originals())
		if is_copying():
			check(originals().get("three ") == [mine.path_join(Combine.OLD_FOLDER).path_join("Old/Deep/Three.zip")] and run["kept"] == [mine.path_join(Combine.OLD_FOLDER)], "beside their old place")
			check(not Saves.entries("server", mine).any(func(e: Dictionary) -> bool: return e.get("folder", false)) and (Combine.found()["saves"] as Array).is_empty(), "and in no list, nor moved again")
		one = to.path_join("One.zip")
		check(FileAccess.get_modified_time(one) == made, tag + "with the time it had")
		check(Files.last_played() == one and int(Files._choices()["last_at"]) == last_at, tag + "the one played last is known, and when: " + Files.last_played())
		var known := Files.remembered(one, mark)
		check(known.get("choice") == "backup" and known.get("kept") == "One 2026-01-01 10-00.zip" and int(known.get("at", 0)) == 1234567 and Files._worlds().keys().all(func(k: String) -> bool: return not k.contains("zenith-saves")), tag + "its tick, its first backup and when it was saved: %s" % known)
		check(str(Files._read(Files.backups_dir().path_join(Files.BACKUPS_FILE))["made"][str(backup["path"]).get_file()]["world"]) == Files.world_key(one, mark), tag + "its other backups")
		check(FileAccess.file_exists(str(Files.progress_of(one, data).get("path", ""))) and texts(Files.kept_dir(data)).has("one, played "), tag + "what was played and isn't in it yet")
		check(texts(data).has("two, autosaved ") and Saves.lookup_autosave_origin(auto, data).get("path") == to.path_join("Zwei ünd 世界.zip"), tag + "and an autosave")
		check(Files._read(mods)["change"]["saves"][0]["path"] == one and not load("res://scripts/menu/world_mods.gd").of(one)["change"].is_empty(), tag + "the mods chosen for its next start")
		check(Combine.now_at(mine.path_join("One.zip")) == one, tag + "an old shortcut finds it")
		# Zenith's list has them as before; Factorio's own save beside them is Factorio's own.
		var list := Saves.worlds(data)
		var where := {}
		for e: Dictionary in list:
			where[str(e["path"])] = str(e["source"])
		check(where.get(one) == "server" and where.get(theirs.path_join("One.zip")) == "factorio" and list.any(func(e: Dictionary) -> bool: return e.get("folder", false) and e["name"] == "Old") and not list.any(func(e: Dictionary) -> bool: return e["name"] in ["Zenith", Combine.OLD_FOLDER]), tag + "in the one list: %s" % where)
		check(FileAccess.get_file_as_string(mine.path_join(Combine.NOTE_FILE)).contains("Factorio") and not FileAccess.file_exists(Combine.marker_path()), tag + "a note is in the old folder, the marker is gone")
		check(not DirAccess.dir_exists_absolute(mine.path_join("Old")) and DirAccess.dir_exists_absolute(mine), tag + "folders that are empty now go, Zenith's own stays")
		check(Combine.go()["done"] == 0 and not Combine.unfinished(), tag + "a second time there is nothing to move, and nothing to end")


func _what_stays() -> void:
	_fresh()
	save(mine.path_join("_autosave3.zip"), "autosave ")
	save(mine.path_join("Whole.bak.zip"), "whole ")
	FileAccess.open(mine.path_join("Half.tmp.zip"), FileAccess.WRITE).store_string("half")
	FileAccess.open(mine.path_join("Empty.zip"), FileAccess.WRITE).close()
	var broken := FileAccess.get_file_as_bytes(mine.path_join("One.zip"))
	FileAccess.open(mine.path_join("Broken.zip"), FileAccess.WRITE).store_buffer(broken.slice(0, broken.size() - 30))
	FileAccess.open(mine.path_join("notes.txt"), FileAccess.WRITE).store_string("mine")
	var photos := ZIPPacker.new()
	photos.open(mine.path_join("photos.zip"))
	photos.start_file("a.jpg")
	photos.write_file("x".to_utf8_buffer())
	photos.close_file()
	photos.close()
	save(mine.path_join("Locked.zip"), "read-only ")
	save(mine.path_join("Growing.zip"), "growing ")
	save(mine.path_join("In the cloud.zip"), "cloud ")
	if OS.get_name() == "Windows":
		FileAccess.set_read_only_attribute(mine.path_join("Locked.zip"), true)
	else:
		FileAccess.set_unix_permissions(mine.path_join("Locked.zip"), 0x124)
	var usual := Combine.in_cloud
	Combine.in_cloud = func(p: String) -> bool: return p.ends_with("In the cloud.zip")
	# Behind a link: another folder of the player's.
	var far := data.path_join("far")
	save(far.path_join("Linked.zip"), "linked ")
	link(mine.path_join("link"), far)
	var run := Combine.begin()
	var todo := (run["todo"] as Array).map(func(t: Dictionary) -> String: return Files.world_name(str(t["path"])))
	todo.sort()
	check(todo == ["Broken", "Growing", "In the cloud", "Locked", "One", "Three", "Whole.bak", "Zwei ünd 世界"], "what counts as a world: %s" % [todo])
	save(mine.path_join("Growing.zip"), "growing and growing ")
	while Combine.move_next(run):
		pass
	Combine.finish(run)
	Combine.in_cloud = usual
	var left := (run["left"] as Array).map(func(l: Array) -> String: return str(l[0]))
	left.sort()
	check(left == ["Broken", "Growing", "In the cloud", "Locked"], "what can't be moved is named: %s" % [run["left"]])
	var stay := texts(mine)
	check(stay.has("autosave ") and stay.has("read-only ") and stay.has("growing and growing ") and stay.has("cloud ") and ["notes.txt", "Broken.zip", "photos.zip", "Empty.zip", "Half.tmp.zip"].all(func(f: String) -> bool: return FileAccess.file_exists(mine.path_join(f))) and texts(far).has("linked "), "and stays, as does all that is no world: %s" % stay)
	check(texts(to).has("whole "), "a whole save with an odd name is one")
	check(not Combine.newer_ones(), "those that stayed aren't new ones at the next start")
	Files.read_only(mine.path_join("Locked.zip"))
	if OS.get_name() == "Windows":
		FileAccess.set_read_only_attribute(mine.path_join("Locked.zip"), false)
	DirAccess.open(mine).remove(mine.path_join("link"))
	check(texts(far).has("linked "), "(only the link is taken away)")
	link(mine.path_join("sub/link"), far)
	TestEnv._remove_tree(mine)
	check(texts(far).has("linked ") and not DirAccess.dir_exists_absolute(mine), "(nor does a test's own cleaning go through one)")


## A name that is taken: that world stays, whatever the letters' case. Long and odd names.
func _names() -> void:
	_fresh()
	save(to.path_join("ONE.zip"), "there already ")
	var long := "L" + "o".repeat(170) + "ng"
	save(mine.path_join("a/b/c/d/e/f/" + long + ".zip"), "long ")
	save(mine.path_join("Привет.zip"), "russian ")
	save(mine.path_join("it's 100% [new] & #1.zip"), "signs ")
	save(mine.path_join("Istanbul.zip"), "istanbul ")
	save(mine.path_join("İstanbul.zip"), "other istanbul ")
	save(mine.path_join("Istanbul.zip"), "istanbul ")
	Files.note_last(mine.path_join("İstanbul.zip"))
	save(mine.path_join("Old/One.zip"), "one in a folder ")
	var before := everywhere().size()
	var run := Combine.go()
	var insensitive := FileAccess.file_exists(to.path_join("one.zip"))
	var now := texts(to)
	check(now.get("there already ") == [to.path_join("ONE.zip")] and (not insensitive or texts(mine).get("one ") == [mine.path_join("One.zip")] and str(run["left"]).contains("this name already")), "a name that is taken, in whatever case: both stay: %s" % [run["left"]])
	check(now.get("long ") == [to.path_join("a/b/c/d/e/f/" + long + ".zip")] and now.has("russian ") and now.has("signs ") and now.get("one in a folder ") == [to.path_join("Old/One.zip")], "long names, other scripts, signs, folders in folders: %s" % [now.keys()])
	check(now.get("istanbul ") == [to.path_join("Istanbul.zip")] and now.get("other istanbul ") == [to.path_join("İstanbul.zip")] and Files.last_played() == to.path_join("İstanbul.zip"), "two names the system keeps apart are two worlds: " + Files.last_played())
	check(everywhere().size() == before and not everywhere().has("(damaged)"), "nothing is gone")


## Which folders are Zenith's saves, and which only seem to be.
func _folders() -> void:
	_fresh()
	# The saves folder is the server data folder too, or Zenith's user folder: what was kept, the backups and the mods aren't worlds.
	Settings.set_value("factorio", "server_data", mine)
	var kept := Files.kept_dir(mine).path_join("One 2026-01-01 10-00.zip")
	save(kept, "one, played ", "one ")
	Files._write(kept.get_basename() + ".json", {"path": mine.path_join("One.zip"), "crash": true, "identity": {}})
	save(mine.path_join("mods/a-mod_1.0.0.zip"), "a mod ")
	save(mine.path_join("saves/written.zip"), "the server's own ")
	Combine.go()
	check(texts(to).size() == 3 and FileAccess.file_exists(kept) and Files.progress_of(to.path_join("One.zip"), mine).get("path", "") == kept, "what was kept stays, and is still offered: %s" % texts(to))
	Settings.set_value("factorio", "server_data", data)
	_fresh()
	var user := Paths.user_data_dir
	var its := user.path_join("One of the user folder.zip")
	save(its, "one more ")
	Settings.set_value("factorio", "saves", user)
	var backup := Files.backup(its)
	check((Combine.found()["saves"] as Array).any(func(s: Dictionary) -> bool: return s["path"] == its) and not (Combine.found()["saves"] as Array).any(func(s: Dictionary) -> bool: return str(s["path"]).contains(Files.BACKUPS)), "a backup isn't a world: %s" % Combine.found())
	Settings.set_value("factorio", "saves", Files.backups_dir())
	check((Combine.found()["saves"] as Array).is_empty(), "also when the backups are the saves folder")
	DirAccess.remove_absolute(its)
	DirAccess.remove_absolute(str(backup["path"]))
	# The saves of another Factorio, whether Zenith uses that one or not.
	var zip := data.path_join("factorio-from-a-zip")
	save(zip.path_join("saves/My Factorio.zip"), "its own ")
	Settings.set_value("factorio", "saves", zip.path_join("saves"))
	check((Combine.found()["saves"] as Array).size() == 1, "(a folder like any)")
	for sign_of: String in ["player-data.json", "config-path.cfg", "config/config.ini"]:
		DirAccess.make_dir_recursive_absolute(zip.path_join(sign_of).get_base_dir())
		FileAccess.open(zip.path_join(sign_of), FileAccess.WRITE).store_string("x")
		check((Combine.found()["saves"] as Array).is_empty(), "a Factorio's saves aren't Zenith's (%s)" % sign_of)
		DirAccess.remove_absolute(zip.path_join(sign_of))
	Settings.set_value("factorio", "saves", mine)
	check(Combine.within(mine, mine.get_base_dir()) and Combine.within(mine, mine) and not Combine.within(mine, theirs) and not Combine.within(mine.get_base_dir(), mine), "a folder in another")
	# The player's own way: the folder Zenith is a link to Zenith's saves.
	_fresh()
	link(to, mine)
	var run := Combine.go()
	check(run["done"] == 0 and str(run["why"]).contains("link") and texts(mine).size() == 3 and Saves.zenith_dir() == "" and Files.new_world_path("x") == theirs.path_join("x.zip"), "a link in its place: nothing is moved: %s" % run)
	DirAccess.open(theirs).remove(to)
	# And the other way round.
	_fresh()
	DirAccess.make_dir_recursive_absolute(to)
	TestEnv._remove_tree(mine)
	save(to.path_join("There.zip"), "there ")
	link(mine, to)
	check((Combine.found()["saves"] as Array).is_empty() and Combine.go()["done"] == 0 and texts(to).has("there "), "the old folder is a link to the new one: nothing to move")
	DirAccess.open(mine.get_base_dir()).remove(mine)
	_fresh()
	Settings.set_value("factorio", "saves", theirs.path_join("Mine"))
	save(theirs.path_join("Mine/A.zip"), "a ")
	check(Combine.found()["saves"].is_empty(), "nothing when Zenith's folder is one of Factorio's already")
	Settings.set_value("factorio", "saves", mine)
	Settings.set_value("factorio", "save_mode", "copy")
	check(Combine.found()["saves"].is_empty(), "nor when copies are played")
	Settings.reset_value("factorio", "save_mode")
	TestEnv._remove_tree(theirs)
	check(Combine.found()["saves"].is_empty() and Combine.target() == "", "nor without Factorio's saves folder")


# --- another drive ---------------------------------------------------------------------------

func _two_real_drives() -> void:
	_fresh()
	var one := mine.path_join("One.zip")
	var nat := Combine.system()
	check(nat.call("file_move", one, theirs.path_join("New.zip")) == "drive" and FileAccess.file_exists(one) and not FileAccess.file_exists(theirs.path_join("New.zip")), "two drives: not renamed, both as they were")
	check(not Combine.same_drive(mine, theirs) and Combine.same_drive(mine, one), "and known for two")


## A drive that doesn't look like another one (mounted in a folder, a link on Linux), and the time of the copies.
func _another_drive() -> void:
	_fresh()
	var real := Combine.rename
	Combine.rename = func(_from: String, _to: String) -> String: return "drive"
	var run := Combine.go()
	check(run["done"] == 3 and texts(to).size() == 3 and texts(mine).is_empty() and originals().size() == 3, "another drive nobody saw: copied and compared, the originals kept: %s" % run)
	Combine.rename = real
	# Two of one name, one after the other: the first original isn't written over.
	_fresh(true)
	Combine.go()
	DirAccess.remove_absolute(to.path_join("One.zip"))
	save(mine.path_join("One.zip"), "a second one ")
	Combine.go()
	check(originals().get("one ", []).size() == 1 and originals().get("a second one ", []).size() == 1 and texts(to).has("a second one "), "no original is written over: %s" % originals())


## The find that was left of the last attack: something outside deletes the original while it is copied. Zenith's copy is all there is.
func _original_gone() -> void:
	for at: String in ["listed", "copying", "copied", "arrived", "kept", "moved"]:
		_fresh(true)
		var one := mine.path_join("One.zip")
		Combine.step = func(name: String) -> void:
			if name == at and FileAccess.file_exists(one) and (at == "listed" or FileAccess.file_exists(to.path_join("One.zip")) or FileAccess.file_exists(to.path_join("One.zip") + Files.PART)):
				DirAccess.remove_absolute(one)
		var run := Combine.go()
		Combine.step = NOTHING
		var there := everywhere()
		if at == "listed":
			check(not FileAccess.file_exists(to.path_join("One.zip")) and there.has("two ") and there.has("three ") and not there.has("(damaged)"), "deleted from outside before it was copied: the others arrive: %s" % run)
		else:
			check(there.get("one ") == [to.path_join("One.zip")] and state_of(one) == "done" and there.size() == 4, "deleted from outside (%s): the copy is the world now: %s %s" % [at, run, there])
	# And when the name was taken in that same moment: into the backups, never away.
	_fresh(true)
	var one := mine.path_join("One.zip")
	Combine.step = func(name: String) -> void:
		if name == "copied" and FileAccess.file_exists(to.path_join("One.zip") + Files.PART):
			DirAccess.remove_absolute(one)
			save(to.path_join("One.zip"), "came just now ")
	var run := Combine.go()
	Combine.step = NOTHING
	Combine.resume()
	check(texts(to).has("came just now ") and texts(to).has("one "), "also when its name was taken meanwhile: %s %s" % [run, everywhere()])
	# Its name is taken while the original is there: the original stays, and the copy, the very same, isn't kept as a backup too.
	_fresh(true)
	DirAccess.make_dir_recursive_absolute(to)
	Combine.step = func(name: String) -> void:
		if name == "copied" and not FileAccess.file_exists(to.path_join("One.zip")) and FileAccess.file_exists(to.path_join("One.zip") + Files.PART):
			save(to.path_join("One.zip"), "came just now ")
	run = Combine.go()
	Combine.step = NOTHING
	check(texts(mine).has("one ") and texts(to).has("came just now ") and not texts(Files.backups_dir()).has("one ") and str(run["left"]).contains("name already"), "a file that comes to the free name stays, the world too: %s" % run)


## Saved again by another program while it is copied, and right after: the newer one is in the list, not among the old files.
func _saved_meanwhile() -> void:
	for at: String in ["listed", "copying", "copied", "arrived", "kept"]:
		_fresh(true)
		var one := mine.path_join("One.zip")
		var seen := [0]
		Combine.step = func(name: String) -> void:
			if name == at and seen[0] == 0 and (at == "listed" and state_of(one) == "moving" or FileAccess.file_exists(to.path_join("One.zip")) or FileAccess.file_exists(to.path_join("One.zip") + Files.PART)):
				seen[0] = 1
				save(one, "one, and an hour more ", "one ")
		var run := Combine.go()
		Combine.step = NOTHING
		check(seen[0] == 1 and texts(mine).get("one, and an hour more ") == [one] and not originals().has("one, and an hour more ") and not everywhere().has("(damaged)"), "saved again (%s): the newer one stays where it is: %s" % [at, run])
		check(texts(to).has("one ") == (at in ["arrived", "kept"]), "and the copy of the older state isn't taken for the world (%s): %s" % [at, texts(to)])
	# The disk writes something else than it was given, as long as it was: only reading it again tells.
	_fresh(true)
	Combine.step = func(name: String) -> void:
		var part := to.path_join("One.zip") + Files.PART
		if name == "copying" and FileAccess.file_exists(part):
			var f := FileAccess.open(part, FileAccess.READ_WRITE)
			f.seek(60)
			f.store_8(255)
	var bad_copy := Combine.go()
	Combine.step = NOTHING
	check(bad_copy["done"] == 2 and texts(mine).get("one ") == [mine.path_join("One.zip")] and not FileAccess.file_exists(to.path_join("One.zip")), "a copy that isn't the same is never taken for the world: %s" % bad_copy)
	# It can't be read when the original is to be put by: that isn't "saved again".
	_fresh(true)
	var held_now := [0]
	Combine.step = func(name: String) -> void:
		if name == "arrived" and held_now[0] == 0 and OS.get_name() == "Windows":
			held_now[0] = hold(mine.path_join("One.zip"), 1.0)
	var unread := Combine.go()
	Combine.step = NOTHING
	let_go(held_now[0])
	if OS.get_name() == "Windows":
		check(not str(unread["left"]).contains("saved again") and (unread["twice"] as Array).size() == 1 and everywhere().has("one "), "can't be read isn't saved again: %s" % unread)
	if real_drives:
		return
	# On one drive too: what is there after the rename isn't what was moved.
	_fresh()
	var one := mine.path_join("One.zip")
	Combine.step = func(name: String) -> void:
		if name == "arrived" and not FileAccess.file_exists(one) and texts(theirs).has("one ") and not texts(theirs).has("two "):
			save(one, "a new one ")
	var run := Combine.go()
	Combine.step = NOTHING
	check(texts(mine).get("a new one ") == [one] and texts(to).has("one ") and Combine.newer_ones(), "a save that appears at the old place stays, and is asked about: %s" % run)


## The original can't be put by: both are there, that is said, and the next time puts it right.
func _put_away_fails() -> void:
	_fresh(true)
	FileAccess.open(mine.path_join(Combine.OLD_FOLDER), FileAccess.WRITE).store_string("a file of that name")
	var run := Combine.go()
	check(run["done"] == 3 and (run["twice"] as Array).size() == 3 and texts(mine).size() == 3 and texts(to).size() == 3 and CombineWindow.result(run).contains("in the list twice"), "the originals can't be put by: copied, still there, and named: %s" % run)
	DirAccess.remove_absolute(mine.path_join(Combine.OLD_FOLDER))
	save(to.path_join("Zwei ünd 世界.zip"), "two, played on ", "two ")
	run = Combine.go()
	check(run["done"] == 2 and originals().size() == 2 and texts(to).size() == 3 and texts(mine).keys() == ["two "] and everywhere().has("two, played on "), "the next time: the very same are put by, one that was played on stays beside it: %s" % run)


# --- the system, other programs, the disk ----------------------------------------------------

func _the_system_says_no() -> void:
	var real := Combine.rename
	# A file comes to the free name in the last moment.
	_fresh()
	Combine.rename = func(from: String, into: String) -> String:
		if into.ends_with("/One.zip"):
			save(into, "came just now ")
		return str(real.call(from, into))
	var run := Combine.go()
	if not real_drives:
		check(run["done"] == 2 and texts(theirs).has("came just now ") and texts(mine).keys() == ["one "] and str(run["left"]).contains("this name already"), "a file that comes to the free name stays, and the world too: %s" % run)
	check(texts(theirs).has("came just now ") and everywhere().has("one "), "neither is gone")
	_fresh()
	Combine.rename = func(_from: String, _to: String) -> String: return "Access is denied.\r\n"
	run = Combine.go()
	check(run["done"] == 0 and texts(mine).size() == 3 and str(run["left"][0][1]) == "the system says: Access is denied", "why it stays is the system's own word: %s" % [run["left"]])
	check(CombineWindow.result(run).begins_with("No world was moved") and CombineWindow.result(run).contains("can be played as before"), "and what the player reads: " + CombineWindow.result(run))
	# It says no, and did it.
	_fresh()
	Combine.rename = func(from: String, into: String) -> String:
		if not real_drives:
			real.call(from, into)
			return "some error"
		return str(real.call(from, into))
	run = Combine.go()
	check(run["done"] == 3 and texts(to).size() == 3, "a rename that worked, whatever was said: %s" % run)
	Combine.rename = real
	# Without the library's rename there is only Godot's.
	_fresh()
	var nat := Files._native()
	var old := GDScript.new()
	old.source_code = "extends RefCounted\nfunc file_replace(_a, _b) -> String:\n\treturn \"\"\nfunc file_flush(_a) -> String:\n\treturn \"\"\n"
	old.reload()
	Files._nat = old.new()
	run = Combine.go()
	check(run["done"] == 0 and str(run["why"]).contains("library") and texts(mine).size() == 3, "without the library nothing is moved: %s" % run)
	Files._nat = nat
	if OS.get_name() == "Windows":
		# No right to write in the old folder, and none in the new one.
		for dir: String in [mine, to]:
			_fresh()
			DirAccess.make_dir_recursive_absolute(to)
			var who := OS.get_environment("USERNAME")
			OS.execute("icacls.exe", [dir.replace("/", "\\"), "/deny", who + ":(OI)(CI)(WD,AD,DE,DC,WA,WEA)"])
			run = Combine.go()
			OS.execute("icacls.exe", [dir.replace("/", "\\"), "/remove:d", who, "/T"])
			var there := everywhere()
			check(["one ", "two ", "three ", "Factorio's one "].all(func(t: String) -> bool: return there.has(t)) and not there.has("(damaged)"), "a folder Zenith may not write to (%s): nothing is lost: %s" % ["old" if dir == mine else "new", run])
			check(dir == mine or run["done"] == 0 and texts(mine).size() == 3, "and what can't be moved stays: %s" % run)


## Another program that has `path` open and shares it with nobody (or only its deletion), for `seconds`. Its number once it has.
func hold(path: String, seconds: float, share := "None") -> int:
	var ready := data.path_join("held")
	DirAccess.remove_absolute(ready)
	var script := "$f = [IO.File]::Open('%s', 'Open', 'Read', '%s'); New-Item '%s' | Out-Null; Start-Sleep -Milliseconds %d; $f.Close()" % [path, share, ready, int(seconds * 1000)]
	var pid := OS.create_process("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", script])
	var t := Time.get_ticks_msec()
	while not FileAccess.file_exists(ready) and Time.get_ticks_msec() - t < 30000:
		OS.delay_msec(20)
	return pid


func let_go(pid: int) -> void:
	while OS.is_process_running(pid):
		OS.delay_msec(20)


## No rename that replaces nothing (exFAT, shared folders); a scanner that has a file open for a moment; and a folder where no file gets a name.
func _a_poor_file_system() -> void:
	var SafeFile := Files.SafeFile
	for other: bool in [false, true]:
		_fresh(other)
		SafeFile.system_for_test = func(from: String, into: String) -> Variant: return "drive" if from.left(2) != into.left(2) else "cannot"
		var run := Combine.go()
		SafeFile.system_for_test = Callable()
		check(run["done"] == 3 and texts(to).size() == 3 and texts(mine).is_empty() and texts(theirs).has("Factorio's one ") and Files.backups().is_empty(), "poor (%s): moved all the same: %s" % [other, run])
		# Said no once for each file.
		_fresh(other)
		var asked := {}
		SafeFile.system_for_test = func(from: String, _into: String) -> Variant:
			asked[from] = int(asked.get(from, 0)) + 1
			return "The process cannot access the file." if asked[from] == 1 and OS.get_name() == "Windows" else null
		run = Combine.go()
		SafeFile.system_for_test = Callable()
		check(run["done"] == 3 and (run["twice"] as Array).is_empty() and texts(mine).is_empty(), "a file held for a moment is tried again (%s): %s" % [other, run])
		# No file gets a name there: seen before anything is copied.
		_fresh(other)
		SafeFile.system_for_test = func(_from: String, into: String) -> Variant: return "Access is denied." if into.begins_with(theirs) else null
		var copied := [0]
		Combine.step = func(name: String) -> void: copied[0] += 1 if name in ["copying", "listed"] else 0
		run = Combine.go() if OS.get_name() == "Windows" else {"why": "Nothing was moved"}
		Combine.step = NOTHING
		SafeFile.system_for_test = Callable()
		check(str(run["why"]).contains("Nothing was moved") and copied[0] == 0 and texts(mine).size() == 3 and Files.backups().is_empty(), "no file gets a name there (%s): refused at once: %s" % [other, run["why"]])
		check(Array(DirAccess.get_files_at(theirs)) == ["One.zip"] and not FileAccess.file_exists(Combine.marker_path()), "and nothing is left there: %s" % DirAccess.get_files_at(theirs))
	# Zenith ended during that try: its small files go, at the next start and before the next try. No other file does.
	const TRIED := "Zenith tries whether it can move worlds here."
	for start: bool in [true, false]:
		_fresh()
		var alive := child(["--die-at=wait"])
		var put := {".zenith-try-999999-2": TRIED, ".zenith-try-999998": "", ".zenith-try-999997": "something of the player's", ".zenith-try-%d-2" % alive: TRIED, ".zenith-try-x": TRIED, "zenith-try-999996": TRIED}
		for name: String in put:
			var f := FileAccess.open(theirs.path_join(name), FileAccess.WRITE)
			f.store_string(put[name])
			f.close()
		if start:
			Files._write(Combine.marker_path(), {"pid": 0, "at": 0})
			Combine.resume()
		else:
			Combine.go()
		var left := put.keys().filter(func(name: String) -> bool: return FileAccess.file_exists(theirs.path_join(name)))
		check(left == put.keys().slice(2), "what a try left goes, and nothing else (%s): %s" % ["next start" if start else "next try", left])
		Programs.stop(alive)
	# A copy that gets no name isn't a backup: the original is there.
	_fresh(true)
	SafeFile.system_for_test = func(_from: String, into: String) -> Variant: return "Access is denied." if into.begins_with(to) else null
	if OS.get_name() == "Windows":
		var no := Combine.go()
		check(no["done"] == 0 and Files.backups().is_empty() and texts(mine).size() == 3 and not FileAccess.file_exists(to.path_join("One.zip") + Files.PART), "a copy without a name is no backup: %s" % no)
	SafeFile.system_for_test = Callable()


## Ended when a file had both its names (link, then unlink): once in the list. And two ways to one folder aren't two names.
func _two_names() -> void:
	if real_drives:
		return
	_fresh()
	var from := mine.path_join("One.zip")
	var into := to.path_join("One.zip")
	DirAccess.make_dir_recursive_absolute(to)
	_on_its_way(from, into)
	if OS.get_name() == "Windows":
		OS.execute("cmd.exe", ["/c", "mklink", "/H", into.replace("/", "\\"), from.replace("/", "\\")])
	else:
		OS.execute("ln", [from, into])
	check(FileAccess.file_exists(into) and Combine.one_file(from, into), "(one file with two names)")
	Combine.resume()
	check(not FileAccess.file_exists(from) and texts(to).get("one ") == [into] and state_of(from) == "done" and not Array(DirAccess.get_files_at(mine)).any(func(f: String) -> bool: return f.begins_with("One")), "two names: the old one goes: %s" % [DirAccess.get_files_at(mine)])


## "Always play a copy" makes copies of the combined worlds in the old folder: not asked about, and none moved that has nothing of its own.
func _always_a_copy() -> void:
	_fresh()
	Combine.go()
	var one := Files.copy_to_zenith(to.path_join("Old/Deep/Three.zip"))
	var two := Files.copy_to_zenith(to.path_join("One.zip"))
	var own := Files.copy_to_zenith(theirs.path_join("One.zip"))
	check(one == mine.path_join("Three.zip") and FileAccess.file_exists(two) and own == mine.path_join("One (2).zip"), "(copied: %s %s %s)" % [one, two, own])
	check(not Combine.newer_ones() and (Combine.found()["saves"] as Array).is_empty() and Combine.go()["done"] == 0 and texts(to).size() == 3, "copies aren't worlds to combine: no doubles, no question: %s" % Combine.found())
	save(one, "three, played on ", "three ")
	check(not Combine.newer_ones(), "one that was played on brings no question either")
	check((Combine.found()["saves"] as Array).size() == 1 and Combine.go()["done"] == 1 and everywhere().has("three, played on ") and everywhere().has("three "), "but the player can move it, and both states stay: %s" % everywhere())
	# Its world has gone: the copy is all there is.
	DirAccess.remove_absolute(to.path_join("One.zip"))
	check(Combine.newer_ones(), "a copy whose world is gone is a world")


## Another program has a save open: before, between two looks at it, right after.
func _held() -> void:
	if OS.get_name() != "Windows":
		return
	var one := mine.path_join("One.zip")
	var mark := Files.world_mark(one)
	for at: String in ["begun", "looked", "arrived"]:
		_fresh()
		mark = Files.world_mark(one)
		Files.remember(one, mark, {"choice": "backup"})
		Files.note_last(one)
		var held := [0]
		Combine.step = func(name: String) -> void:
			if name == at and held[0] == 0:
				var path := to.path_join("One.zip") if at == "arrived" else one
				if FileAccess.file_exists(path):
					held[0] = hold(path, 1.5)
		var run := Combine.go()
		Combine.step = NOTHING
		let_go(held[0])
		var is_at := str((everywhere().get("one ", [""]) as Array)[0])
		check(held[0] > 0 and everywhere().size() == 4 and Files.remembered(is_at, mark).get("choice") == "backup" and Files.last_played() == is_at, "a save another program holds (%s): whole, with what belongs to it, at %s: %s" % [at, is_at, run])
		check((run["done"] == 2) == (at != "arrived"), "it stays when it can't be looked at, and has moved when it has: %s" % run)
	# Held between two looks by one that lets it be taken away: moved now, nobody would know which world it is.
	_fresh()
	Files.remember(one, mark, {"choice": "backup"})
	var held_once := [0]
	Combine.step = func(name: String) -> void:
		if name == "looked" and held_once[0] == 0:
			held_once[0] = hold(one, 1.5, "Delete")
	var short_look := Combine.go()
	Combine.step = NOTHING
	let_go(held_once[0])
	check(short_look["done"] == 2 and Files.remembered(one, mark).get("choice") == "backup", "a save that can't be read at the second look stays, with its tick: %s" % short_look)
	# Open in a way that lets others write but not take it away (a sync program): on two drives the original stays.
	_fresh(true)
	var pid := hold(one, 4.0, "ReadWrite")
	var run := Combine.go()
	let_go(pid)
	check(run["done"] == 3 and run["twice"] == [one] and texts(to).size() == 3 and texts(mine).keys() == ["one "], "an original that can't be put by now stays, and is named: %s" % run)
	check(Combine.go()["done"] == 1 and texts(mine).is_empty() and originals().size() == 3, "and is put by the next time")


func _full_disk() -> void:
	_fresh(true)
	Files._space_for_test = 1000
	var full := Combine.go()
	Files._space_for_test = -1
	check(str(full["why"]).contains("too full") and full["done"] == 0 and texts(mine).size() == 3 and not DirAccess.dir_exists_absolute(to), "no room: said before the first one: %s" % full["why"])
	# It fills up while a save is copied: only a part of it gets there.
	_fresh(true)
	Combine.step = func(name: String) -> void:
		if name == "listed":
			Files.SafeFile.arrives_for_test = 200
		elif name == "copied":
			Files.SafeFile.arrives_for_test = -1
	var run := Combine.go()
	Combine.step = NOTHING
	Files.SafeFile.arrives_for_test = -1
	check(run["done"] == 0 and texts(mine).size() == 3 and texts(to).is_empty() and DirAccess.get_files_at(to).is_empty() and texts(Files.backups_dir()).is_empty(), "a disk that fills up meanwhile: the worlds stay, no half copy is left: %s" % run)
	# Nothing can be written down: nothing is moved.
	_fresh()
	var spare := Combine.list_path()
	DirAccess.make_dir_recursive_absolute(spare)
	run = Combine.go()
	check(run["done"] == 0 and texts(mine).size() == 3, "without the list nothing is moved: %s" % run)
	DirAccess.remove_absolute(spare)


# --- nobody else meanwhile -------------------------------------------------------------------

func child(args: Array) -> int:
	return OS.create_process(OS.get_executable_path(), ["--headless", "--audio-driver", "Dummy", "--log-file", data.path_join("child-%d.log" % Time.get_ticks_usec()), "--path", ProjectSettings.globalize_path("res://"), "--script", "res://tests/combine_saves_test.gd",
		"--", "--saves-dir=" + mine, "--server-data=" + data] + args)


func _refused() -> void:
	_fresh()
	Combine.ask_factorio = func() -> bool: return true
	var run := Combine.go()
	check(str(run["why"]).contains("Factorio is running") and run["again"] and texts(mine).size() == 3, "not while Factorio runs")
	Combine.ask_factorio = func() -> bool: return false
	# Another Zenith moves them.
	var pid := child(["--die-at=wait"])
	Files._write(Combine.marker_path(), {"pid": pid, "program": OS.get_executable_path().get_file(), "at": Time.get_unix_time_from_system()})
	check(Combine.moving() and not Combine.unfinished() and str(Combine.go()["why"]).contains("Another Zenith") and texts(mine).size() == 3, "nor while another Zenith does it")
	Programs.stop(pid)
	OS.delay_msec(500)
	check(not Combine.moving() and Combine.unfinished(), "one that has ended doesn't count")
	# After a restart of the PC its number can be any other program's, or this Zenith's own. A clock that was set back or forth.
	for number: int in [OS.get_process_id(), 4 if OS.get_name() == "Windows" else 1]:
		for at: float in [-3000.0, 90000.0, -90000.0]:
			Files._write(Combine.marker_path(), {"pid": number, "program": "Zenith-of-before.exe", "at": Time.get_unix_time_from_system() + at})
			check(not Combine.moving(), "nor one whose number another program has now (%d)" % number)
	Files._write(Combine.marker_path(), {"pid": OS.get_process_id(), "program": OS.get_executable_path().get_file(), "at": Time.get_unix_time_from_system()})
	check(not Combine.moving(), "nor this very number and program, from before a restart")
	# Another Zenith's comes in the last instant.
	DirAccess.remove_absolute(Combine.marker_path())
	pid = child(["--die-at=wait"])
	Files.SafeFile.before_place_for_test = func(at: String) -> void:
		if at == Combine.marker_path():
			Files._write(at, {"pid": pid, "program": OS.get_executable_path().get_file(), "at": Time.get_unix_time_from_system()})
	run = Combine.go()
	Files.SafeFile.before_place_for_test = Callable()
	check(run["done"] == 0 and str(run["why"]).contains("Another Zenith") and int(Files._read(Combine.marker_path()).get("pid", 0)) == pid, "nor when that one starts in the same instant: %s" % run)
	Programs.stop(pid)
	OS.delay_msec(500)
	# The marker comes before the look for Factorio, and goes when that says no.
	var marked := [false]
	Combine.ask_factorio = func() -> bool:
		marked[0] = Combine.moving() and FileAccess.file_exists(Combine.marker_path())
		return true
	run = Combine.go()
	check(marked[0] and str(run["why"]).contains("Factorio is running") and not Combine.moving() and not FileAccess.file_exists(Combine.marker_path()), "nobody can start a world between the look and the marker")
	Combine.ask_factorio = func() -> bool: return false
	Combine.ask_server = func() -> bool: return true
	check(Combine.go()["done"] == 0 and texts(mine).size() == 3, "nor while a world is played or started in Zenith's own folder")
	Combine.ask_server = func() -> bool: return false
	# Factorio is started while saves are moved.
	run = Combine.begin()
	check(not Combine._claim() == "" and Combine.move_next(run), "(one at a time)")
	Combine.ask_factorio = func() -> bool: return true
	run["looked"] = Time.get_ticks_msec() - 60000
	while Combine.move_next(run):
		pass
	Combine.finish(run)
	Combine.ask_factorio = func() -> bool: return false
	check(run["done"] == 1 and (run["left"] as Array).size() == 2 and texts(mine).size() == 2, "Factorio starts meanwhile: the others stay: %s" % run)


func _two_at_once() -> void:
	for i in 3:
		_fresh(i == 1)
		var both: Array = []
		for k in 2:
			both.append(child(["--die-at=race"] + (["--other-drive"] if i == 1 else [])))
		var t := Time.get_ticks_msec()
		while not (FileAccess.file_exists(data.path_join("ready%d" % both[0])) and FileAccess.file_exists(data.path_join("ready%d" % both[1]))) and Time.get_ticks_msec() - t < 60000:
			OS.delay_msec(10)
		FileAccess.open(data.path_join("go"), FileAccess.WRITE).store_string("now")
		for number: int in both:
			while OS.is_process_running(number):
				OS.delay_msec(20)
		check(texts(to).size() == 3 and texts(mine).is_empty() and everywhere().values().all(func(w: Array) -> bool: return w.size() == 1) and (Combine.load_list()["moves"] as Array).size() == 3 and not FileAccess.file_exists(Combine.marker_path()), "two at once: each world once, all in the list: %s" % [Combine.load_list()])


# --- a break at any moment -------------------------------------------------------------------

## The other Zenith: is killed at that step of the second save.
func _die(at: String) -> void:
	if at == "wait":
		OS.delay_msec(20000)
		quit()
		return
	Combine.ask_factorio = func() -> bool: return false
	data = Paths.server_data_dir()
	Combine.other_drive = Settings.has_arg("--other-drive")
	if at in ["race", "any"]:
		FileAccess.open(data.path_join("ready%d" % OS.get_process_id()), FileAccess.WRITE).store_string("")
		while at == "race" and not FileAccess.file_exists(data.path_join("go")):
			pass
		Combine.go()
		quit()
		return
	var seen := [0]
	Combine.step = func(name: String) -> void:
		if name == at:
			seen[0] += 1
			if seen[0] == (1 if at in ["claimed", "begun", "noted"] else 2):
				OS.kill(OS.get_process_id())
				OS.delay_msec(5000)
	Combine.go()
	quit(3)


func whole(tag: String, wanted: Array) -> void:
	var there := everywhere()
	check(not there.has("(damaged)") and wanted.all(func(t: String) -> bool: return there.has(t)), tag + "every world is whole, where a list shows it: %s" % there)


func _killed_at_each_step() -> void:
	const WORLDS := ["one ", "two ", "three ", "Factorio's one "]
	for other: bool in [false, true]:
		for at: String in STEPS:
			if at in OF_COPIES and not other and not real_drives:
				continue
			_fresh(other)
			var tag := "killed at %s%s: " % [at, ", another drive" if is_copying() else ""]
			for name: String in ["One.zip", "Zwei ünd 世界.zip", "Old/Deep/Three.zip"]:
				Files.remember(mine.path_join(name), Files.world_mark(mine.path_join(name)), {"choice": "plain"})
			Files.note_last(mine.path_join("Zwei ünd 世界.zip"))
			var pid := child(["--die-at=" + at] + (["--other-drive"] if other else []))
			while OS.is_process_running(pid):
				OS.delay_msec(10)
			check(OS.get_process_exit_code(pid) != 3 and FileAccess.file_exists(Combine.marker_path()), tag + "it was killed")
			whole(tag, WORLDS)
			check(not Combine.moving() and Combine.unfinished(), tag + "the marker it left doesn't count, and there is something to end")
			var told := Combine.resume()
			whole(tag + "next start, ", WORLDS)
			var now := everywhere()
			check(now.values().all(func(w: Array) -> bool: return w.size() == 1) and now.size() == 4 and told["left"].is_empty() and told["gone"].is_empty(), tag + "the next start: each once, nothing to tell: %s %s" % [now, told])
			check(not FileAccess.file_exists(Combine.marker_path()) and not Combine.unfinished() and (Combine.load_list()["moves"] as Array).all(func(m: Dictionary) -> bool: return m["state"] != "moving"), tag + "nothing is on its way any more")
			for t: String in ["one ", "two ", "three "]:
				var is_at := str((now.get(t, [""]) as Array)[0])
				check(Files.remembered(is_at, Files.world_mark(is_at)).get("choice") == "plain", tag + "with what was ticked for it, at " + is_at)
			check(Files.last_played() == str((now.get("two ", [""]) as Array)[0]), tag + "Continue is that world: " + Files.last_played())
			var run := Combine.go()
			check(run["why"] == "" and texts(to).size() == 3 and texts(mine).is_empty() and FileAccess.file_exists(mine.path_join(Combine.NOTE_FILE)) and not DirAccess.dir_exists_absolute(mine.path_join("Old")), tag + "and the rest goes on: %s %s" % [run, everywhere()])
			var parts := Array(DirAccess.get_files_at(to)).filter(func(f: String) -> bool: return not f.ends_with(".zip"))
			check(parts.is_empty() and originals().size() == (3 if is_copying() else 0), tag + "nothing half is left, every original is kept: %s %s" % [parts, originals()])


## Killed at moments nobody chose, with saves big enough that it may be in the middle of a copy.
func _killed_anywhere() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var cut := 0
	var times := maxi(int(Settings.arg_value("--kills=")), 8)
	for i in times:
		var other := i % 3 != 0
		_fresh(other)
		var wanted := ["one ", "two ", "three ", "Factorio's one "]
		for k in 8:
			var bytes := PackedByteArray()
			bytes.resize(2000000)
			for b in range(0, bytes.size() - 4, 997):
				bytes.encode_u32(b, rng.randi())
			var path := mine.path_join("Big %d.zip" % k)
			var zip := ZIPPacker.new()
			zip.compression_level = ZIPPacker.COMPRESSION_NONE
			zip.open(path)
			for part: Array in [["level.dat0", ("big %d " % k).repeat(200).to_utf8_buffer()], ["level.dat1", bytes], ["level-init.dat", ("big %d" % k).to_utf8_buffer()]]:
				zip.start_file("world/" + str(part[0]))
				zip.write_file(part[1])
				zip.close_file()
			zip.close()
			wanted.append("big %d " % k)
		var pid := child(["--die-at=any"] + (["--other-drive"] if other else []))
		while not FileAccess.file_exists(data.path_join("ready%d" % pid)) and OS.is_process_running(pid):
			OS.delay_msec(5)
		OS.delay_msec(rng.randi_range(0, 700 if other or real_drives else 350))
		Programs.stop(pid)
		while OS.is_process_running(pid):
			OS.delay_msec(5)
		var tag := "killed anywhere, %d%s: " % [i, ", another drive" if is_copying() else ""]
		whole(tag, wanted)
		cut += 1 if FileAccess.file_exists(Combine.marker_path()) else 0
		Combine.resume()
		whole(tag + "next start, ", wanted)
		check(not Combine.unfinished(), tag + "nothing is on its way any more")
		Combine.go()
		var now := everywhere()
		check(texts(mine).is_empty() and now.size() == wanted.size() and now.values().all(func(w: Array) -> bool: return w.size() == 1), tag + "and the rest goes on: each once: %s" % now)
	print("  (killed anywhere: %d of %d in the middle of it)" % [cut, times])


## Zenith started again at once: Windows still lists the one that has just ended, for a moment. Its marker isn't believed for good.
func _started_at_once() -> void:
	if OS.get_name() != "Windows":
		return
	_fresh()
	var from := mine.path_join("One.zip")
	_on_its_way(from, to.path_join("One.zip"))
	DirAccess.make_dir_recursive_absolute(to)
	DirAccess.rename_absolute(from, to.path_join("One.zip"))
	FileAccess.open(data.path_join("any"), FileAccess.WRITE).store_string("x")
	var pid := hold(data.path_join("any"), 0.4)
	Files._write(Combine.marker_path(), {"pid": pid, "program": "powershell.exe", "at": Time.get_unix_time_from_system()})
	check(Combine.moving(), "(it is still in the list)")
	var window: Node = CombineWindow.new()
	check(window.unfinished(), "the menu looks into it before Continue is shown")
	window.free()
	Combine.resume()
	check(state_of(from) == "done" and not Combine.unfinished(), "started again at once: what was on its way is ended at this start")
	let_go(pid)


## Killed while the copy itself was written.
func _half_a_copy() -> void:
	_fresh()
	var from := mine.path_join("One.zip")
	var into := to.path_join("One.zip")
	DirAccess.make_dir_recursive_absolute(to)
	for ending: String in [Files.PART, ""]:
		FileAccess.open(into + ending, FileAccess.WRITE).store_buffer(FileAccess.get_file_as_bytes(from).slice(0, 100))
		_on_its_way(from, into)
		Combine.resume()
		# (Under the name itself Zenith never leaves half a file: that one is another's.)
		check(texts(mine).has("one ") and FileAccess.file_exists(into + ending) == (ending == "") and state_of(from) == "left", "half a copy (%s): only Zenith's own goes, the world stays" % ending)
	# Half a copy, and the original is gone: what there is of it isn't thrown away.
	_fresh()
	DirAccess.make_dir_recursive_absolute(to)
	FileAccess.open(into + Files.PART, FileAccess.WRITE).store_buffer(FileAccess.get_file_as_bytes(from).slice(0, 100))
	_on_its_way(from, into)
	DirAccess.remove_absolute(from)
	Combine.resume()
	check(FileAccess.file_exists(into + Files.PART), "half a copy of a world that is gone stays")
	# Somebody else's save has that name by now. One of a kind Zenith can't check, too.
	_fresh()
	for big: bool in [false, true]:
		save(into, "somebody else's ")
		if big:
			var bytes := FileAccess.get_file_as_bytes(into)
			bytes.encode_u16(bytes.size() - 22 + 10, 0xffff)
			FileAccess.open(into, FileAccess.WRITE).store_buffer(bytes)
		var was := FileAccess.get_sha256(into)
		_on_its_way(from, into)
		Combine.resume()
		check(texts(mine).has("one ") and FileAccess.get_sha256(into) == was and state_of(from) == "left", "and no save of another goes (%s)" % big)


## The list as it is when Zenith ended between two steps of moving `from`.
func _on_its_way(from: String, into: String) -> void:
	Combine._note({"from": from, "to": into, "size": FileAccess.get_size(from), "is": Files.fingerprint(from), "mark": Files.world_mark(from), "state": "moving"}, Combine.load_list()["moves"])


## What a crash, the power or the player can have made of a save on its way: never thrown away, never forgotten.
func _found_again() -> void:
	var into := to.path_join("One.zip")
	var from := mine.path_join("One.zip")
	var part := into + Files.PART
	var start := func() -> void:
		_fresh()
		DirAccess.make_dir_recursive_absolute(to)
		_on_its_way(from, into)
	var bytes := func() -> PackedByteArray: return FileAccess.get_file_as_bytes(from)
	# The copy never got its name.
	start.call()
	# (An older world than the others: with a time of its own it would be the newest, and Continue without a note of the last one.)
	Combine.system().call("file_times", mine.path_join("Old/Deep/Three.zip"), from)
	OS.delay_msec(2100)
	FileAccess.open(part, FileAccess.WRITE).store_buffer(bytes.call())
	var made := FileAccess.get_modified_time(from)
	Combine.resume()
	check(texts(theirs).get("one ") == [into] and originals().has("one ") and state_of(from) == "done", "a whole copy beside its original: ended")
	check(FileAccess.get_modified_time(into) == made, "and it has the time of its original: %d, not %d" % [made, FileAccess.get_modified_time(into)])
	start.call()
	DirAccess.rename_absolute(from, from + ".x")
	FileAccess.open(part, FileAccess.WRITE).store_buffer(FileAccess.get_file_as_bytes(from + ".x"))
	DirAccess.remove_absolute(from + ".x")
	Combine.resume()
	check(texts(theirs).get("one ") == [into] and state_of(from) == "done", "a whole copy, and no other: it gets its name")
	# The same, and the name is taken by now: it gets a free one, and is in the list.
	start.call()
	FileAccess.open(part, FileAccess.WRITE).store_buffer(bytes.call())
	DirAccess.remove_absolute(from)
	save(into, "somebody else's ")
	Combine.resume()
	check(texts(to).get("one ") == [to.path_join("One (2).zip")] and texts(to).has("somebody else's ") and state_of(from) == "done" and not Combine.unfinished(), "also when that is taken: under a free name")
	# The original was put by, and the power took the copy's name back.
	for noted: bool in [true, false]:
		start.call()
		var kept := mine.path_join(Combine.OLD_FOLDER).path_join("One.zip")
		DirAccess.make_dir_recursive_absolute(kept.get_base_dir())
		DirAccess.rename_absolute(from, kept)
		if noted:
			var moves: Array = Combine.load_list()["moves"]
			moves[0]["kept"] = kept
			Combine._note(moves[0], moves)
		Combine.resume()
		check(texts(mine).get("one ") == [from] and state_of(from) == "left" and not Combine.unfinished(), "only the original among the old files is left: it is a world of the list again (%s)" % noted)
	# The old folder is a link to the new one by now.
	start.call()
	DirAccess.rename_absolute(from, into)
	if not real_drives:
		TestEnv._remove_tree(mine)
		link(mine, to)
		check(FileAccess.file_exists(from) and Combine.one_file(from, into), "(one file with two names)")
		Combine.resume()
		check(state_of(from) == "done" and FileAccess.file_exists(into) and texts(to).has("one ") and not DirAccess.dir_exists_absolute(to.path_join(Combine.OLD_FOLDER)), "one file with two names has arrived, and is never put by")
		DirAccess.open(mine.get_base_dir()).remove(mine)
	# Renamed, and played in Factorio before Zenith started again.
	start.call()
	var mark := Files.world_mark(from)
	Files.remember(from, mark, {"choice": "backup", "kept": "One 2026-01-01 10-00.zip"})
	Files.note_last(from)
	DirAccess.remove_absolute(from)
	save(into, "one, 20 hours later ", "one ")
	Combine.resume()
	check(state_of(from) == "done" and Files.last_played() == into and Files.remembered(into, mark).get("choice") == "backup", "played on meanwhile: its tick and Continue are still its own")
	# Copied, and the copy played: both stay, and the player is told.
	start.call()
	save(into, "one, 20 hours later ", "one ")
	var told := Combine.resume()
	check(texts(theirs).has("one, 20 hours later ") and texts(mine).has("one ") and str(told["left"]).contains("two of it"), "a copy that was played on stays, and the old one too: %s" % told)
	# Nowhere: said once, with both places; found again later it is a world like any.
	start.call()
	DirAccess.rename_absolute(from, data.path_join("away.zip"))
	check(Combine.unfinished(), "(something to say)")
	told = Combine.resume()
	check(told["gone"] == [["One", from, into]] and not Combine.unfinished() and Combine.resume()["gone"].is_empty(), "nowhere to be found: said once: %s" % told)
	# On a drive that isn't plugged in: nothing is given up.
	start.call()
	Files.note_last(from)
	DirAccess.rename_absolute(theirs, theirs + "-away")
	DirAccess.rename_absolute(from, data.path_join("away.zip"))
	check(not Combine.unfinished(), "a drive that isn't there: nothing to end now")
	DirAccess.rename_absolute(theirs + "-away", theirs)
	DirAccess.copy_absolute(data.path_join("away.zip"), into)
	Combine.resume()
	check(state_of(from) == "done" and Files.last_played() == into, "and it is ended when it is there again")
	if OS.get_name() == "Windows":
		# Another program has it open at that moment.
		start.call()
		DirAccess.copy_absolute(from, into)
		DirAccess.remove_absolute(from)
		var pid := hold(into, 2.0)
		told = Combine.resume()
		check(state_of(from) == "moving" and str(told["left"]).contains("next start"), "nobody can read it now: looked for again, and said: %s" % told)
		let_go(pid)
		Combine.resume()
		check(state_of(from) == "done", "and then it is there")
		start.call()
		save(into, "one, 20 hours later ", "one ")
		pid = hold(into, 2.0, "Delete")
		Combine.resume()
		check(FileAccess.file_exists(into) and FileAccess.file_exists(from) and originals().is_empty(), "both are there and one can't be read: neither goes")
		let_go(pid)
		check(texts(theirs).has("one, 20 hours later "), "(it is whole)")
	# The player deleted a moved world, and another one has its old name: no repair at every start.
	_fresh()
	Combine.go()
	DirAccess.remove_absolute(into)
	check(not Combine.unfinished(), "a moved world that was deleted: nothing to end")
	save(from, "another ")
	check(not Combine.unfinished(), "nor when another world has its old name")
	# The power went before the disk had its new name, or the player put it back by hand: what belongs to it comes along.
	_fresh()
	mark = Files.world_mark(from)
	Files.remember(from, mark, {"choice": "plain"})
	Files.note_last(from)
	Combine.go()
	DirAccess.copy_absolute(into, from)
	DirAccess.remove_absolute(into)
	check(Combine.unfinished(), "(seen)")
	Combine.resume()
	check(state_of(from) == "back" and Files.last_played() == from and Files.remembered(from, mark).get("choice") == "plain" and (Combine.found()["saves"] as Array).size() == 1 and not Combine.unfinished(), "back at its old place: remembered there again")
	check(Combine.go()["done"] == 1 and Combine.load_list()["moves"].filter(func(m: Dictionary) -> bool: return m["from"] == from).size() == 1 and not Combine.unfinished(), "there, back and there again: once in the list, nothing to end")


# --- names, notes, older ones ----------------------------------------------------------------

func _by_its_old_name() -> void:
	_fresh()
	var one := mine.path_join("One.zip")
	Combine.go()
	var now := to.path_join("One.zip")
	check(Combine.now_at(one) == now and Combine.now_at(now) == now and Combine.now_at(mine.path_join("None.zip")) == mine.path_join("None.zip"), "a save found by its old path: " + Combine.now_at(one))
	save(now, "somebody else's by now ")
	check(Combine.now_at(one) == one, "but not another world that has its name now")
	# A world the player renamed in the Explorer before: what is remembered of it stands under its old name still.
	_fresh()
	var mark := Files.world_mark(one)
	Files.remember(one, mark, {"choice": "plain", "sum": FileAccess.get_sha256(one), "size": FileAccess.get_size(one)})
	DirAccess.rename_absolute(one, mine.path_join("Renamed.zip"))
	Combine.go()
	check(Files._worlds().get(Files.world_key(to.path_join("Renamed.zip"), mark), {}).get("choice", "") == "plain", "a world renamed by hand before keeps its tick: %s" % Files._worlds())


## An autosave whose save was moved: this Zenith knows it by its new place; 0.3.3, which would save it over a new world of that name in
## Zenith's own folder, is told no world, and asks for a name.
func _autosaves() -> void:
	_fresh()
	var one := mine.path_join("One.zip")
	var auto := Files.playing_dir(data).path_join("_autosave9.zip")
	save(auto, "one, autosaved ", "one ")
	OS.delay_msec(1100)
	save(one, "one ")
	Files.remember(one, Files.world_mark(one), {"at": FileAccess.get_modified_time(one)})
	Saves.record_autosave_origin(auto, "One", one, data, "a sum")
	var as_0_3_3 := func() -> Array:
		var all := Files._read(data.path_join(Saves.ORIGINS_FILE))
		return [all["by_path"][auto.to_lower()].get("origin"), all["by_path"][auto.to_lower()].get("origin_path"), all["by_name"]["_autosave9"]["origin"]]
	check(as_0_3_3.call() == ["One", one, "One"], "(recorded: %s)" % [as_0_3_3.call()])
	Combine.go()
	var now := Saves.lookup_autosave_origin(auto, data)
	check(now.get("name") == "One" and now.get("path") == to.path_join("One.zip") and now.get("sum") == "a sum", "its save's new place: %s" % now)
	check(as_0_3_3.call() == ["", "", ""], "and an older Zenith saves it over nothing: %s" % [as_0_3_3.call()])
	var target := func(at: String) -> String: return load("res://scripts/menu/server_launcher.gd")._safe_target_path("One", at)
	check(Files.same_path(target.call(to.path_join("One.zip")), to.path_join("One.zip")) and target.call(theirs.path_join("One.zip")) == "", "Always play a copy saves it into its own save, never over one of Factorio's: " + target.call(to.path_join("One.zip")))


## Zenith ended after the rename and before "done", and an older Zenith then made a new world under the old name and played it. Both
## stay, both are in the list, and each has what is its own.
func _the_old_name_again() -> void:
	var from := mine.path_join("One.zip")
	var into := to.path_join("One.zip")
	for at: String in ["arrived", "part", "kept", "nowhere"]:
		_fresh()
		DirAccess.make_dir_recursive_absolute(to)
		var mark := Files.world_mark(from)
		Files.remember(from, mark, {"choice": "backup", "kept": "One 2026-01-01 10-00.zip"})
		var auto := Files.playing_dir(data).path_join("_autosave7.zip")
		save(auto, "one, autosaved ", "one ")
		Saves.record_autosave_origin(auto, "One", from, data, "a sum")
		var note := func(name: String, text: String) -> void:
			save(Files.kept_dir(data).path_join(name + ".zip"), text, text)
			Files._write(Files.kept_dir(data).path_join(name + ".json"), {"path": from, "name": "One"})
		note.call("One a", "one ")
		Combine._note({"from": from, "to": into, "size": FileAccess.get_size(from), "is": Files.fingerprint(from), "mark": mark, "state": "moving", "at": Time.get_unix_time_from_system()}, Combine.load_list()["moves"])
		var kept := mine.path_join(Combine.OLD_FOLDER).path_join("One.zip")
		DirAccess.make_dir_recursive_absolute(kept.get_base_dir())
		DirAccess.rename_absolute(from, {"arrived": into, "part": into + Files.PART, "kept": kept, "nowhere": data.path_join("away.zip")}[at])
		OS.delay_msec(2100)
		# What 0.3.3 does then.
		save(from, "a new world ")
		var its := Files.world_mark(from)
		Files.remember(from, its, {"choice": "plain"})
		Files.note_last(from)
		note.call("One b", "a new world ")
		var auto_too := Files.playing_dir(data).path_join("_autosave8.zip")
		save(auto_too, "a new world, autosaved ", "a new world ")
		Saves.record_autosave_origin(auto_too, "One", from, data, "another sum")
		var told := Combine.resume()
		check(texts(mine).get("a new world ") == [from] and not Combine.unfinished(), "%s: the new world stays where it is: %s" % [at, told])
		if at == "nowhere":
			check(str(told["gone"]).contains(into) and state_of(from) == "gone", "and the other one's absence is told, once: %s" % told)
			continue
		check(texts(theirs).get("one ") == [into] and state_of(from) == "done" and str(told["left"]) == "[]", "%s: and the moved one is where it was going: %s %s" % [at, texts(theirs), told])
		check(Files.remembered(from, its).get("choice") == "plain" and Files.remembered(into, its).is_empty() and Files.remembered(into, mark).get("choice") != "plain" and Files.last_played() == from, "%s: each has its own answers, and the new one was played last: %s" % [at, Files._choices()])
		check(Files._read(Files.kept_dir(data).path_join("One a.json"))["path"] == into and Files._read(Files.kept_dir(data).path_join("One b.json"))["path"] == from, "%s: what was kept of each is its own" % at)
		check(Saves.lookup_autosave_origin(auto, data).get("path") == into and Saves.lookup_autosave_origin(auto_too, data).get("path") == from, "%s: and its autosaves" % at)
		check(Combine.now_at(from) == from and Combine.newer_ones(), "%s: its name leads to the new one, and it is asked about" % at)
		var run := Combine.go()
		check(texts(mine).has("a new world ") and texts(theirs).has("one ") and str(run["left"]).contains("of this name already"), "%s: combined again: both still there: %s" % [at, run])
		check(Files.remembered(from, its).get("choice") == "plain", "%s: with its answers" % at)


## The marker that says "worlds are being moved" goes, also when something has it open at that moment.
func _marker_held() -> void:
	if OS.get_name() != "Windows":
		return
	_fresh()
	var seen := [0]
	Combine.step = func(name: String) -> void:
		if name == "noted":
			seen[0] = hold(Combine.marker_path(), 0.5, "Read")
	Combine.go()
	Combine.step = NOTHING
	check(seen[0] > 0 and not FileAccess.file_exists(Combine.marker_path()) and not Combine.unfinished(), "the marker is gone although it was open for half a second")
	let_go(seen[0])


## The list of what was moved: another program looks at it, or it is damaged.
func _the_list() -> void:
	if OS.get_name() == "Windows":
		_fresh()
		var seen := [0, 0]
		Combine.step = func(name: String) -> void:
			seen[0] += 1 if name == "followed" else 0
			if name == "followed" and seen[0] == 2:
				seen[1] = hold(Combine.list_path(), 0.5)
		var run := Combine.go()
		Combine.step = NOTHING
		let_go(seen[1])
		check(run["done"] == 3 and (Combine.load_list()["moves"] as Array).size() == 3, "held while it is written: no entry is lost: %s" % [Combine.load_list()])
		save(mine.path_join("New.zip"), "new ")
		var pid := hold(Combine.list_path(), 6.0)
		run = Combine.go()
		check(run["done"] == 0 and str(run["why"]).contains("can't be read") and run["again"] and texts(mine).has("new "), "it can't be read: nothing is moved, and why is said: %s" % run)
		let_go(pid)
		check(Combine.go()["done"] == 1 and (Combine.load_list()["moves"] as Array).size() == 4, "and it is afterwards, with all entries")
	_fresh()
	Combine.go()
	FileAccess.open(Combine.list_path(), FileAccess.WRITE).store_string("{\"moves\": [{\"fr")
	save(mine.path_join("New.zip"), "new ")
	Combine.go()
	check(Array(DirAccess.get_files_at(Combine.list_path().get_base_dir())).any(func(f: String) -> bool: return f.begins_with(Combine.LIST_FILE + ".") and f.ends_with("broken")) and texts(to).size() == 4, "a damaged one is kept beside, not written over")


## save-choices.json is held by another program just as a world's notes follow it: no tick of any world is lost, soon or at the next start.
func _notes_held() -> void:
	if OS.get_name() != "Windows":
		return
	for seconds: float in [0.25, 5.0]:
		_fresh()
		for name: String in ["One.zip", "Zwei ünd 世界.zip", "Old/Deep/Three.zip"]:
			Files.remember(mine.path_join(name), Files.world_mark(mine.path_join(name)), {"choice": "plain", "kept": "a first backup.zip"})
		Files.note_last(mine.path_join("One.zip"))
		var seen := [0, 0]
		Combine.step = func(name: String) -> void:
			seen[0] += 1 if name == "moved" else 0
			if name == "moved" and seen[0] == 3 and seen[1] == 0:
				seen[1] = hold(Files.choices_path(), seconds)
		Combine.go()
		Combine.step = NOTHING
		let_go(seen[1])
		if Combine.unfinished():
			Combine.resume()
		var all := texts(to)
		check(all.size() == 3 and all.values().all(func(w: Array) -> bool: return Files.remembered(w[0], Files.world_mark(w[0])).get("choice") == "plain" and Files.remembered(w[0], Files.world_mark(w[0])).get("kept") == "a first backup.zip") and Files.last_played() == to.path_join("One.zip")
			and not Combine.unfinished(), "the notes held for %.2f s: nothing of them is lost: %s" % [seconds, Files._choices()])


## Zenith unpacked over a version that kept its worlds beside the program: they were copied once, long ago.
func _an_old_install() -> void:
	_fresh()
	var was := mine
	var install := data.path_join("old-zenith")
	save(install.path_join("server/saves/One.zip"), "one, a year ago ", "one ")
	mine = Paths.user_data_dir.path_join("saves")
	Settings.set_value("factorio", "saves", mine)
	Paths.move_from_install(install)
	check(texts(mine).has("one, a year ago "), "(copied the first time)")
	Combine.go()
	Paths.move_from_install(install)
	check(texts(mine).is_empty(), "the emptied folder doesn't get the worlds of long ago again")
	TestEnv._remove_tree(mine)
	mine = was
	Settings.set_value("factorio", "saves", mine)


## Back to 0.3.3 and here again: its copy of a moved world lies in the old folder. Asked about, never put over the moved one.
func _older_zenith() -> void:
	_fresh()
	Combine.go()
	check(not Combine.newer_ones(), "nothing new in the old folder: not asked")
	save(mine.path_join("One.zip"), "one, in 0.3.3 ", "one ")
	save(mine.path_join("Only there.zip"), "new in 0.3.3 ")
	check(Combine.newer_ones(), "an older Zenith was played: asked")
	var run := Combine.go()
	check(run["done"] == 1 and texts(mine).get("one, in 0.3.3 ") == [mine.path_join("One.zip")] and texts(to).get("one ") == [to.path_join("One.zip")] and texts(to).has("new in 0.3.3 ") and not Combine.newer_ones(), "both of one name stay, and that isn't asked again: %s" % run)
	var list := Saves.worlds(data)
	check(list.filter(func(e: Dictionary) -> bool: return e["name"] == "One").size() == 3, "all are in the list")
	# What 0.3.3's own list has of them: Factorio's folder, with the folder Zenith in it.
	check(Saves.entries("factorio", theirs).any(func(e: Dictionary) -> bool: return e.get("folder", false) and e["name"] == "Zenith") and Saves.entries("factorio", to).size() >= 3, "an older Zenith finds them under Factorio's saves, in the folder Zenith")


func _new_worlds() -> void:
	_fresh()
	check(Files.new_world_path("New") == theirs.path_join("New.zip"), "not combined: a new world as before")
	Settings.set_value("factorio", "saves_combined", "myself")
	check(Files.new_world_path("New") == theirs.path_join("New.zip"), "nor when the player does it")
	Settings.set_value("factorio", "saves_combined", "combined")
	check(Files.new_world_path("New") == to.path_join("New.zip"), "combined: into the folder Zenith")
	Settings.reset_value("factorio", "saves_combined")
	TestEnv._remove_tree(mine)
	check(Files.new_world_path("New") == to.path_join("New.zip"), "and when there was nothing to combine")
	save(to.path_join("There.zip"), "there ")
	check(Files.name_there("There") and Files.name_there("One") and not Files.name_there("New"), "a name either folder has is taken")
	check(Saves.worlds(data).any(func(e: Dictionary) -> bool: return e["name"] == "There" and e["source"] == "server"), "and it is Zenith's in the list, with no list of moved ones")


func _said() -> void:
	_fresh(true)
	save(mine.path_join("Locked.zip"), "read-only ")
	if OS.get_name() == "Windows":
		FileAccess.set_read_only_attribute(mine.path_join("Locked.zip"), true)
	else:
		FileAccess.set_unix_permissions(mine.path_join("Locked.zip"), 0x124)
	var run := Combine.go()
	if OS.get_name() == "Windows":
		FileAccess.set_read_only_attribute(mine.path_join("Locked.zip"), false)
	else:
		FileAccess.set_unix_permissions(mine.path_join("Locked.zip"), 0x1a4)
	var text := CombineWindow.result(run)
	check(text.contains("An older Zenith shows them under Factorio's saves, in the folder Zenith."), "and where an older Zenith has them: " + text)
	check(text.contains("3 worlds are now in") and text.contains(Combine.OLD_FOLDER) and text.contains("You can delete them") and text.contains("Locked: it is marked read-only"), "what the player reads: " + text)
