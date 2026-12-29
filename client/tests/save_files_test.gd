extends SceneTree
## save_files.gd (docs/SAVES-IN-PLACE.md): what is done to a player's save, on real files in a folder of the test's
## own. Every way a write can go wrong has to leave the save as it was.

const TestEnv := preload("res://tests/test_env.gd")
const Files := preload("res://scripts/menu/save_files.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const Paths := preload("res://scripts/menu/paths.gd")

var fails := 0
var passes := 0
var base := ""
var data := ""


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


## A save as Factorio's: a folder in a zip. `text` makes its map differ, `init` its world.
func save(path: String, text: String, init := "world A", control := "require(\"__base__/script/freeplay/control.lua\")\n") -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var zip := ZIPPacker.new()
	zip.open(path)
	var inner := path.get_file().get_basename()
	var parts := {"level.dat0": text.repeat(200), "level-init.dat": init, "control.lua": control, "info.json": "{}"}
	if init == "":
		parts.erase("level-init.dat")
	for file: String in parts:
		zip.start_file(inner + "/" + file)
		zip.write_file(str(parts[file]).to_utf8_buffer())
		zip.close_file()
	zip.close()


func text_in(path: String, file: String) -> String:
	var zip := ZIPReader.new()
	if zip.open(path) != OK:
		return "(not a zip)"
	for f in zip.get_files():
		if f.get_file() == file:
			return zip.read_file(f).get_string_from_utf8()
	return "(not there)"


func holds(path: String, text: String) -> bool:
	return text_in(path, "level.dat0") == text.repeat(200)


func leftovers(dir: String) -> Array:
	return Array(DirAccess.get_files_at(dir)).filter(func(f: String) -> bool: return not f.ends_with(".zip") and not f.ends_with(".json"))


func _initialize() -> void:
	TestEnv.isolate("save-files")
	base = OS.get_temp_dir().path_join("zenith-tests/save-files-%d-data" % OS.get_process_id())
	data = base.path_join("server-data")
	DirAccess.make_dir_recursive_absolute(data)
	check(Files._native() != null, "the native library swaps names in one step (file_replace)")
	_looking()
	_writing()
	_without_native()
	_locked()
	_names_and_leftovers()
	_junctions()
	_two_writers()
	_server_gone()
	_playing()
	_going_on()
	_first_player()
	_choices()
	_keeping_backups()
	_the_last_instant()
	_a_poor_file_system()
	_without_a_mark()
	_the_name_again()
	_notes()
	TestEnv._remove_tree(base)
	TestEnv.clean()
	print("save_files_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)


func _looking() -> void:
	var a := base.path_join("look/World.zip")
	save(a, "one ")
	check(Files.problem(a) == "", "a whole save is one: " + Files.problem(a))
	var whole := FileAccess.get_file_as_bytes(a)
	var cut := base.path_join("look/cut.zip")
	for at in [0, 10, whole.size() / 2, whole.size() - 1]:
		FileAccess.open(cut, FileAccess.WRITE).store_buffer(whole.slice(0, at))
		check(Files.problem(cut) != "", "a save cut off at %d of %d isn't" % [at, whole.size()])
	var none := base.path_join("look/none.zip")
	var zip := ZIPPacker.new()
	zip.open(none)
	zip.start_file("readme.txt")
	zip.write_file("hello".to_utf8_buffer())
	zip.close_file()
	zip.close()
	check(Files.problem(none).contains("no map") and Files.problem(base.path_join("look/gone.zip")) != "", "nor a zip without a map, nor a file that isn't there")
	var mark := Files.world_mark(a)
	var was := Files.identity(a)
	var print_a := Files.fingerprint(a)
	check(mark.length() == 8 and Files.still(a, was) and Files.still(a, was, true), "a save as it was seen")
	save(a, "two ")
	check(not Files.still(a, was, true) and Files.world_mark(a) == mark and Files.fingerprint(a) != print_a, "and changed since, still the same world")
	# The same size and time and other contents: only a close look tells.
	var b := was.duplicate()
	b["size"] = FileAccess.get_size(a)
	b["modified"] = FileAccess.get_modified_time(a)
	check(Files.still(a, b) and not Files.still(a, b, true), "a close look reads all of it")
	if OS.get_name() == "Windows":
		var share := Files.link_target("UNC\\nas\\saves")
		check(share == "//nas/saves" and share.is_absolute_path() and share.simplify_path() == share and Files.link_target("D:\\UNC\\saves") == "D:/UNC/saves", "a link to a network share leads there: " + share)
		var one := base.path_join("look/Istanbul.zip")
		var other := base.path_join("look/İstanbul.zip")
		save(one, "one ")
		save(other, "other ")
		check(holds(one, "one ") and not Files.same_path(one, other) and Files.same_path(one, base.path_join("LOOK/ISTANBUL.zip")) and Files.same_path(base.path_join("ÜNÏ.zip"), base.path_join("ünï.zip")),
			"two names Windows keeps apart are two saves, upper and lower case of one aren't")


func _writing() -> void:
	for name in ["World", "Ünïcödé wörld 世界", "with a.dot (2)", "sub folder/deep/World"]:
		var dir := base.path_join("factorio saves")
		var to := dir.path_join(str(name) + ".zip")
		var from := base.path_join("work/new.zip")
		save(to, "old ")
		save(from, "new ")
		var was := Files.identity(to)
		var done := Files.write_over(from, to, was)
		check(done["ok"] and holds(to, "new ") and Files.still(to, done["identity"], true) and leftovers(to.get_base_dir()).is_empty(),
			"written over: %s: %s" % [name, done])
	var to := base.path_join("w/World.zip")
	var from := base.path_join("work/new.zip")
	var from_same := func(why: String, code: String, seen: Variant = null) -> void:
		var before := FileAccess.get_sha256(to)
		var was: Dictionary = Files.identity(to) if seen == null else seen
		var done := Files.write_over(from, to, was)
		check(not done["ok"] and str(done["code"]) == code and FileAccess.get_sha256(to) == before and leftovers(to.get_base_dir()).is_empty(),
			"%s: the save is as it was, nothing is left beside it: %s %s" % [why, done, leftovers(to.get_base_dir())])
	save(to, "old ")
	# Changed in Factorio meanwhile.
	var was := Files.identity(to)
	save(to, "played in Factorio ")
	from_same.call("changed outside Zenith", "changed", was)
	from_same.call("a save nobody knew to be there", "changed", {})
	check(Files.write_over(from, to, Files.identity(to))["ok"] and holds(to, "new "), "and written over when the player says so")
	check(Files.copy(from, to) != "" and Files.copy(from, to, true) == "" and leftovers(to.get_base_dir()).is_empty(), "a copy goes over a file only when told to")
	save(from, "new ")
	# Not a whole save.
	FileAccess.open(from, FileAccess.WRITE).store_buffer(FileAccess.get_file_as_bytes(to).slice(0, 200))
	from_same.call("what Factorio wrote is cut short", "damaged")
	save(from, "newer ")
	# No room.
	Files._space_for_test = 1000
	from_same.call("a full disk", "failed")
	check(Files.backup(to)["ok"] == false and Files.backups().is_empty(), "a full disk: no backup, and none claimed")
	Files._space_for_test = -1
	# Read-only.
	if OS.get_name() == "Windows":
		FileAccess.set_read_only_attribute(to, true)
	else:
		FileAccess.set_unix_permissions(to, 0x124)
	from_same.call("a save marked read-only", "read_only")
	if OS.get_name() == "Windows":
		FileAccess.set_read_only_attribute(to, false)
	else:
		FileAccess.set_unix_permissions(to, 0x1a4)
	# Killed half way: part files from then go, the save is there.
	FileAccess.open(to + Files.PART, FileAccess.WRITE).store_string("half")
	check(Files.write_over(from, to, Files.identity(to))["ok"] and holds(to, "newer ") and leftovers(to.get_base_dir()).is_empty(), "a part file from a killed Zenith is no trouble")
	DirAccess.rename_absolute(to, to + Files.OLD)
	Files.mend(to)
	check(holds(to, "newer ") and leftovers(to.get_base_dir()).is_empty(), "nor is a save caught between two names: it is put back")
	# The save has gone: written anew.
	DirAccess.remove_absolute(to)
	check(Files.write_over(from, to, was)["ok"] and holds(to, "newer "), "a save that is gone is written anew")
	# Backups.
	var b1 := Files.backup(to)
	var b2 := Files.backup(to)
	var list := Files.backups()
	check(b1["ok"] and b2["ok"] and b1["path"] != b2["path"] and FileAccess.get_sha256(b1["path"]) == FileAccess.get_sha256(to) and list.size() == 2
		and list[0]["name"] == "World" and absi(int(list[0]["made"]) - int(Time.get_unix_time_from_system())) < 120, "two backups in one minute are two files, listed: %s" % [list])


func _without_native() -> void:
	var nat := Files._nat
	var to := base.path_join("n/World.zip")
	var from := base.path_join("work/new.zip")
	save(to, "old ")
	save(from, "new ")
	# (_native() makes it again: a stand-in that has the class but refuses is as close as a test gets.)
	var s := GDScript.new()
	s.source_code = "extends RefCounted\nfunc file_replace(_a, _b) -> String:\n\treturn \"Access is denied.\"\nfunc file_flush(_a) -> String:\n\treturn \"\"\n"
	s.reload()
	Files._nat = s.new()
	var done := Files.write_over(from, to, Files.identity(to))
	check(not done["ok"] and str(done["why"]).contains("denied") and holds(to, "old ") and leftovers(to.get_base_dir()).is_empty(), "a refused swap leaves the save: %s" % done)
	Files._nat = nat


## Calls `work` as where the native library is missing: two renames do the swap.
func _plain(work: Callable) -> void:
	var s := GDScript.new()
	s.source_code = FileAccess.get_file_as_string("res://scripts/menu/save_files.gd").replace("static func _native() -> RefCounted:", "static func _native() -> RefCounted:\n\treturn null\n\n\nstatic func _native_unused() -> RefCounted:")
	check(s.reload() == OK, "save_files.gd without the library")
	work.call(s)


## No name may cost another file anything: what a crash left beside a save is a save too.
func _names_and_leftovers() -> void:
	var in_backups := func(text: String) -> bool: return Files.backups().any(func(b: Dictionary) -> bool: return holds(b["path"], text))
	var path := base.path_join("left/New.zip")
	save(path, "caught ")
	DirAccess.rename_absolute(path, path + Files.OLD)
	check(Files.taken(path) and Files.free_path(path.get_base_dir(), "New").get_file() == "New (2).zip", "the name of a save caught between two names isn't free")
	save(path, "new world ", "another")
	Files.mend(path)
	check(holds(path, "new world ") and in_backups.call("caught ") and leftovers(path.get_base_dir()).is_empty(), "a world made under it doesn't delete it: it is in the backups")
	# The same through every write, with and without the library.
	var from := base.path_join("work/new.zip")
	save(from, "written ")
	for plain in [false, true]:
		var tag := "plain %s " % plain
		save(path, "there " + tag)
		save(base.path_join("left/x.zip"), "older " + tag)
		DirAccess.rename_absolute(base.path_join("left/x.zip"), path + Files.OLD)
		save(base.path_join("left/x.zip"), "part " + tag)
		DirAccess.rename_absolute(base.path_join("left/x.zip"), path + Files.PART)
		var write := func(files: Object) -> void:
			var done: Dictionary = files.call("write_over", from, path, Files.identity(path))
			check(done["ok"] and holds(path, "written ") and in_backups.call("older " + tag) and in_backups.call("part " + tag) and leftovers(path.get_base_dir()).is_empty(), "%swritten over, and what lay beside it kept: %s" % [tag, done])
		if plain:
			_plain(write)
		else:
			write.call(Files)
	# It can't be put into the backups: then nothing is written without the library, whose swap needs that name.
	save(base.path_join("left/x.zip"), "stays ")
	DirAccess.rename_absolute(base.path_join("left/x.zip"), path + Files.OLD)
	var had := Paths.user_data_dir
	Paths.user_data_dir = base.path_join("work/new.zip")  # (a file, no folder)
	_plain(func(files: Object) -> void:
		var done: Dictionary = files.call("write_over", from, path, Files.identity(path))
		check(not done["ok"] and holds(path, "written "), "no room for the older one: the save is left as it is: %s" % done))
	Paths.user_data_dir = had
	DirAccess.rename_absolute(path + Files.OLD, base.path_join("left/x.zip"))
	check(holds(base.path_join("left/x.zip"), "stays "), "and so is that one")
	# A world written over by Save as and caught: nobody noted it as played last, and it is there again all the same.
	DirAccess.make_dir_recursive_absolute(Paths.saves_dir())
	var other := Paths.saves_dir().path_join("Written over.zip")
	save(other, "was there ")
	DirAccess.rename_absolute(other, other + Files.OLD)
	Files.mend_last()
	check(holds(other, "was there ") and not FileAccess.file_exists(other + Files.OLD), "it is listed again, last played or not")
	DirAccess.remove_absolute(other)
	for name in ["", "_autosave1", "_AutoSave x", "World.tmp", "World.BAK", "nul", "COM1.x"]:
		check(Files.name_problem(name) != "", "no world is called \"%s\"" % name)
	for name in ["World", "World.tmp 2", "autosave", "Console", "世界", "a.zip.zenith-old"]:
		check(Files.name_problem(name) == "", "one may be called \"%s\": %s" % [name, Files.name_problem(name)])
	# Zenith's own note, caught between two names: still read, and gone when it is taken away.
	var note := base.path_join("left/note.json")
	Files._write(note, {"n": 1})
	DirAccess.rename_absolute(note, note + Files.OLD)
	check(int(Files._read(note).get("n", 0)) == 1, "a note caught between two names is read")
	Files._write(note, {"n": 2})
	Files._write(note, {"n": 3})
	check(int(Files._read(note).get("n", 0)) == 3, "and written anew")
	Files._remove(note)
	check(Files._read(note).is_empty(), "and gone when it is taken away")
	for b: Dictionary in Files.backups():
		if b["name"] == "New":
			DirAccess.remove_absolute(b["path"])


## One file under two ways to it.
func _junctions() -> void:
	var real := base.path_join("real/deep/World.zip")
	save(real, "one ")
	var link := base.path_join("link")
	if OS.get_name() == "Windows":
		OS.execute("cmd.exe", ["/c", "mklink", "/J", link.replace("/", "\\"), base.path_join("real").replace("/", "\\")])
	else:
		DirAccess.open(base).create_link(base.path_join("real"), link)
	var way := link.path_join("deep/World.zip")
	check(FileAccess.file_exists(way) and Files.same_path(real, way) and Files.same_path(way, real), "a save through a junction is the same save: %s, %s" % [Files.real(way), real])
	check(Files.inside(way, base.path_join("real")) and Files.inside(real, link) and not Files.inside(way, base.path_join("left")), "and in the same folder")
	check(Files.same_path(link.path_join("deep/Gone.zip"), base.path_join("real/deep/Gone.zip")) and not Files.same_path(way, base.path_join("left/World.zip")), "one that is gone too, and no other")
	DirAccess.open(base).remove(link)
	check(FileAccess.file_exists(real), "(the link is gone, the save isn't)")


## What was played and isn't in the save yet: gone on with by itself only when nobody else changed the save.
func _going_on() -> void:
	for file in DirAccess.get_files_at(Files.kept_dir(data)):
		DirAccess.remove_absolute(Files.kept_dir(data).path_join(file))
	var path := base.path_join("on/World.zip")
	var second := base.path_join("on/World 2.zip")
	save(path, "saved ", "on")
	save(second, "saved 2 ", "on")
	var play := func(of: String, text: String) -> void:
		var world := Files.open(of, data)
		save(world["working"], text, "on")
		Files.put_aside(data)
	check(Files.progress_of(path, data).is_empty(), "nothing was played")
	play.call(path, "played ")
	var on := Files.progress_of(path, data)
	check(holds(str(on.get("path", "")), "played ") and not on["changed"] and on["crash"], "what was played and isn't in the save: %s" % on)
	check(Files.progress_of(second, data).is_empty(), "not for another save of the same world")
	if OS.get_name() == "Windows":
		check(Files.progress_of(path.to_upper().replace("/", "\\"), data) == on, "the save's path written in another way")
	check(Files.progress_of(str(on["path"]), data).is_empty() and Files.progress_of(base.path_join("on/_autosave1.zip"), data).is_empty(), "a kept one and an autosave are meant as they are")
	# The same contents with another time (a sync, a copy put back) is no change; other contents are.
	var bytes := FileAccess.get_file_as_bytes(path)
	OS.delay_msec(1100)
	FileAccess.open(path, FileAccess.WRITE).store_buffer(bytes)
	check(not Files.progress_of(path, data).get("changed", true), "a new time alone is no change")
	save(path, "in Factorio ", "on")
	check(Files.progress_of(path, data).get("changed", false), "changed outside Zenith: only the player knows")
	# Zenith itself has saved it since: what was kept is the older one.
	OS.delay_msec(1100)
	save(path, "saved by Zenith ", "on")
	var now := Files.identity(path)
	Files.remember(path, Files.world_mark(path), {"sum": now["sum"], "size": now["size"], "at": now["modified"]})
	check(Files.progress_of(path, data).is_empty(), "saved by Zenith since: the save itself")
	OS.delay_msec(1100)
	play.call(path, "played again ")
	check(holds(str(Files.progress_of(path, data).get("path", "")), "played again "), "of two the newest")
	save(path, "a new world ", "of another kind")
	check(Files.progress_of(path, data).is_empty(), "another world has the name now")
	# The note is there and says nothing, or can't be read: everything that lies there is kept, and autosaves are asked about.
	for bad: String in ["", "{ broken", "{\"working\": 1", "[]", "{}"]:
		for file in DirAccess.get_files_at(Files.kept_dir(data)):
			DirAccess.remove_absolute(Files.kept_dir(data).path_join(file))
		save(str(Files.open(second, data)["working"]), "nobody knows ", "on")
		var auto := Files.playing_dir(data).path_join("_autosave1.zip")
		save(auto, "autosaved ", "on")
		Saves.record_autosave_origin(auto, "World 2", second, data, FileAccess.get_sha256(second))
		FileAccess.open(Files.playing_dir(data).path_join(Files.WORLD_FILE), FileAccess.WRITE).store_string(bad)
		check(Files.open(path, data)["why"] == "" and Array(DirAccess.get_files_at(Files.kept_dir(data))).any(func(f: String) -> bool: return f.ends_with(".zip") and f.begins_with("World 2 ") and holds(Files.kept_dir(data).path_join(f), "nobody knows ")),
			"a note that says %s: the copy is kept" % JSON.stringify(bad))
		on = Files.progress_of(second, data)
		check(holds(str(on.get("path", "")), "autosaved ") and on["crash"], "and its autosave is asked about: %s" % on)
	# The note can't be written: nothing is played.
	Files.put_aside(data)
	DirAccess.make_dir_recursive_absolute(Files.SafeFile.part_of(Files.playing_dir(data).path_join(Files.WORLD_FILE)))
	var refused := Files.open(second, data)
	check(str(refused["why"]).contains("disk full") and holds(second, "saved 2 ") and not FileAccess.file_exists(Files.playing_dir(data).path_join("World 2.zip")), "without its note nothing is played: %s" % refused["why"])
	DirAccess.remove_absolute(Files.SafeFile.part_of(Files.playing_dir(data).path_join(Files.WORLD_FILE)))
	# A full disk cuts the save's script off without a word: seen, and the copy stays as it was.
	var own := base.path_join("on/Own.zip")
	save(own, "own ")
	var whole := FileAccess.get_sha256(own)
	var liar := GDScript.new()
	liar.source_code = "extends RefCounted\nfunc file_replace(_a, _b) -> String:\n\treturn \"\"\nfunc file_flush(a) -> String:\n\tvar f := FileAccess.open(a, FileAccess.READ_WRITE)\n\tf.seek(40)\n\tf.store_8(f.get_8() ^ 255)\n\tf.close()\n\treturn \"\"\n"
	liar.reload()
	var nat := Files._nat
	Files._nat = liar.new()
	var cut := Files.first_player(own, {"u": 1, "x": 0.0, "y": 0.0, "s": "nauvis"})
	Files._nat = nat
	check(cut.contains("isn't the same") and FileAccess.get_sha256(own) == whole and leftovers(own.get_base_dir()).is_empty(), "contents that didn't arrive are seen: " + cut)
	# No more than KEEP_KEPT of one world, and never the newest, nor the one that is played.
	var binned: Array = []
	Files._trash = func(p: String) -> bool:
		binned.append(p)
		return DirAccess.remove_absolute(p) == OK
	for file in DirAccess.get_files_at(Files.kept_dir(data)):
		DirAccess.remove_absolute(Files.kept_dir(data).path_join(file))
	for i in Files.KEEP_KEPT + 3:
		var at := Files.kept_dir(data).path_join("Many %02d.zip" % i)
		save(at, "state %d " % i, "many")
		OS.delay_msec(1050)  # (told apart by their times, in whole seconds)
		Files._write(at.get_basename() + ".json", {"path": base.path_join("on/Many.zip"), "name": "Many"})
	Files.thin_kept(data, Files.kept_dir(data).path_join("Many 01.zip"))
	check(binned.map(func(p: String) -> String: return p.get_file()) == ["Many 02.zip", "Many 00.zip"] and not FileAccess.file_exists(Files.kept_dir(data).path_join("Many 00.json")), "the oldest go to the recycle bin, not the one that is played: %s" % [binned])
	Files._trash = func(p: String) -> bool: return Saves.delete(p)
	# A copy that is played, without its note (it couldn't be written, or was lost): never played over.
	var world := Files.open(second, data)
	save(world["working"], "without a note ", "on")
	DirAccess.remove_absolute(Files.playing_dir(data).path_join(Files.WORLD_FILE))
	check(Files.open(second, data)["why"] == "", "played again")
	var there := Array(DirAccess.get_files_at(Files.kept_dir(data))).filter(func(f: String) -> bool: return f.ends_with(".zip") and holds(Files.kept_dir(data).path_join(f), "without a note "))
	check(there.size() == 1, "what was there is kept: %s" % [there])
	Files.put_aside(data)
	for file in DirAccess.get_files_at(Files.kept_dir(data)):
		DirAccess.remove_absolute(Files.kept_dir(data).path_join(file))
	DirAccess.remove_absolute(Files.kept_dir(data))
	DirAccess.remove_absolute(Files.choices_path())


## Another program has the save open and lets nobody else touch it (Windows).
func _locked() -> void:
	if OS.get_name() != "Windows":
		return
	var to := base.path_join("l/World.zip")
	var from := base.path_join("work/new.zip")
	var ready := base.path_join("l/ready")
	save(to, "old ")
	save(from, "new ")
	var script := "$f = [IO.File]::Open('%s', 'Open', 'Read', 'Read'); New-Item '%s' | Out-Null; Start-Sleep 3; $f.Close()" % [to, ready]
	var pid := OS.create_process("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", script])
	var t := Time.get_ticks_msec()
	while not FileAccess.file_exists(ready) and Time.get_ticks_msec() - t < 15000:
		OS.delay_msec(50)
	var done := Files.write_over(from, to, Files.identity(to))
	check(not done["ok"] and done["code"] == "failed" and str(done["why"]) != "" and holds(to, "old ") and not FileAccess.file_exists(Files.SafeFile.part_of(to)),
		"a save another program holds stays as it is, with the reason: %s" % done)
	while OS.is_process_running(pid) and Time.get_ticks_msec() - t < 20000:
		OS.delay_msec(50)
	check(Files.write_over(from, to, Files.identity(to))["ok"] and holds(to, "new "), "and is written once it is let go")


## Another Zenith writing the same save has its own part file: nothing of its is shared.
func _two_writers() -> void:
	var to := base.path_join("two/Theirs.zip")
	var from := base.path_join("two/from.zip")
	save(to, "old ")
	save(from, "new ")
	DirAccess.make_dir_recursive_absolute(to + Files.PART)  # (the other's, still being written)
	check(Files.write_over(from, to, Files.identity(to))["ok"] and holds(to, "new "), "written while another has its part beside the save")
	DirAccess.remove_absolute(to + Files.PART)


## A server that goes while starting leaves nothing watching it.
func _server_gone() -> void:
	var launcher: Node = load("res://scripts/menu/server_launcher.gd").new()
	launcher.set("_watch_pid", 99999999)  # (no such process: nothing is ended)
	var cores: Node = launcher.get("core_split")
	cores.set("_pid", 99999999)
	launcher.call("_start_failed")
	check(int(launcher.get("_watch_pid")) == -1 and int(cores.get("_pid")) == -1, "watchdog and core watch ended")
	cores.free()
	launcher.free()


func _playing() -> void:
	var path := base.path_join("factorio/World é.zip")
	save(path, "from Factorio ")
	var world := Files.open(path, data)
	check(world["why"] == "" and holds(world["working"], "from Factorio ") and not Files.same_path(world["working"], path)
		and world["name"] == "World é" and world["path"] == path and Files.still(path, world["identity"], true), "a copy is played: %s" % world)
	# Ended with nothing to keep: the next world takes its place.
	var other := base.path_join("factorio/Other.zip")
	save(other, "other ", "world B")
	var second := Files.open(other, data)
	check(second["why"] == "" and not FileAccess.file_exists(world["working"]) and not DirAccess.dir_exists_absolute(Files.kept_dir(data)), "a copy that is in its save goes")
	# Zenith ended before what it had saved got into the player's save: it is kept.
	second["pending"] = true
	Files.note_playing(second, data)
	Files.put_aside(data)
	check(not DirAccess.dir_exists_absolute(Files.kept_dir(data)), "a copy nothing was written into isn't kept")
	second = Files.open(other, data)
	save(second["working"], "played in Zenith ", "world B")
	second["pending"] = true
	Files.note_playing(second, data)
	# It can't be put aside: nothing is played over it.
	DirAccess.make_dir_recursive_absolute(Files.playing_dir(data))
	FileAccess.open(Files.kept_dir(data), FileAccess.WRITE).store_string("a file where the folder should be")
	var stuck := Files.open(other, data)
	check(stuck["why"].contains("put it aside") and holds(second["working"], "played in Zenith "), "what isn't in its save yet is never played over: %s" % stuck)
	DirAccess.remove_absolute(Files.kept_dir(data))
	# Nor is it put where nobody would know what it is of: the note beside it can't be written.
	var note := Files.kept_dir(data).path_join("%s %s.json" % ["Other", Files.stamp_now()])
	DirAccess.make_dir_recursive_absolute(Files.SafeFile.part_of(note))
	stuck = Files.open(other, data)
	check(stuck["why"].contains("put it aside") and holds(second["working"], "played in Zenith ") and Array(DirAccess.get_files_at(Files.kept_dir(data))).is_empty(), "nor is it put aside without its note: %s" % stuck)
	DirAccess.remove_absolute(Files.SafeFile.part_of(note))
	DirAccess.remove_absolute(Files.kept_dir(data))
	var third := Files.open(path, data)
	var kept := Array(DirAccess.get_files_at(Files.kept_dir(data))).filter(func(f: String) -> bool: return f.ends_with(".zip"))
	check(third["why"] == "" and kept.size() == 1 and str(kept[0]).begins_with("Other ") and holds(Files.kept_dir(data).path_join(kept[0]), "played in Zenith ")
		and holds(other, "other "), "a copy that never got into its save is kept, the save as it was: %s" % [kept])
	var back := Files.open(Files.kept_dir(data).path_join(kept[0]), data)
	check(back["why"] == "" and back["path"] == other and back["name"] == "Other" and holds(back["working"], "played in Zenith ") and Files.still(other, back["identity"], true),
		"and played on, for the same save: %s" % back)
	check(Files.write_over(back["working"], back["path"], back["identity"])["ok"] and holds(other, "played in Zenith "), "into which it then goes")
	DirAccess.copy_absolute(back["working"], Files.kept_dir(data).path_join("Lost 2026-01-01 10-00.zip"))
	var lost := Files.open(Files.kept_dir(data).path_join("Lost 2026-01-01 10-00.zip"), data)
	check(lost["why"] == "" and lost["path"] == "" and Saves.worlds(data).any(func(e: Dictionary) -> bool: return e["source"] == "kept" and str(e["name"]).begins_with("Lost") and e["of"] == ""), "one whose note is gone is listed, and needs a name: %s" % lost)
	var real: Callable = Files._trash
	var binned: Array = []
	Files._trash = func(_p: String) -> bool: return false
	Files.forget_kept(str(back["kept"]))
	check(holds(str(back["kept"]), "played in Zenith ") and Files._read(str(back["kept"]).get_basename() + ".json").get("offer") == false, "without a recycle bin it stays, and isn't offered again")
	Files._trash = func(p: String) -> bool:
		binned.append(p)
		return DirAccess.remove_absolute(p) == OK
	Files.forget_kept(str(lost["kept"]))
	Files.forget_kept(str(back["kept"]))
	Files._trash = real
	check(DirAccess.get_files_at(Files.kept_dir(data)).is_empty() and binned == [str(lost["kept"]), str(back["kept"])], "and isn't kept any more: in the recycle bin")
	# An autosave: goes back into the save it is of, one nobody knows needs a name.
	var auto := Files.playing_dir(data).path_join("_autosave2.zip")
	save(auto, "autosave ", "world B")
	Saves.record_autosave_origin(auto, "Other", other, data, FileAccess.get_sha256(other))
	var from_auto := Files.open(auto, data)
	check(not FileAccess.file_exists(auto) and holds(str(from_auto["kept"]), "autosave "), "an autosave newer than its save is kept before it is played: its place is used again")
	auto = str(from_auto["kept"])
	check(from_auto["why"] == "" and from_auto["path"] == other and from_auto["autosave"] and Files.still(other, from_auto["identity"], true)
		and str(from_auto["working"]).get_file() == "Other.zip", "an autosave is played as the world it is of: %s" % from_auto)
	save(other, "played on ", "world B")
	from_auto = Files.open(auto, data)
	check(not Files.still(other, from_auto["identity"], true), "and it is seen that the save has gone on since")
	var stranger := base.path_join("factorio/_autosave1.zip")
	save(stranger, "Factorio's ")
	var unknown := Files.open(stranger, data)
	check(unknown["why"] == "" and unknown["path"] == "" and not str(unknown["working"]).get_file().begins_with("_"), "Factorio's own autosave is never written over: %s" % unknown)
	check(Files.open(base.path_join("factorio/nope.zip"), data)["why"] != "", "a save that isn't there")
	# A world called as Factorio's own files beside a save, and the note about it is lost: kept all the same.
	var odd := base.path_join("factorio/MyBase.bak.zip")
	save(odd, "whole ", "world C")
	var called_so := Files.open(odd, data)
	save(str(called_so["working"]), "played in Zenith ", "world C")
	Files._remove(Files.playing_dir(data).path_join(Files.WORLD_FILE))
	var half := Files.playing_dir(data).path_join("MyBase.tmp.zip")
	FileAccess.open(half, FileAccess.WRITE).store_string("PK, and half of a save")
	called_so = Files.open(odd, data)
	kept = Array(DirAccess.get_files_at(Files.kept_dir(data))).filter(func(f: String) -> bool: return f.begins_with("MyBase") and f.ends_with(".zip"))
	check(called_so["why"] == "" and holds(str(called_so["working"]), "whole ") and kept.size() == 1 and str(kept[0]).begins_with("MyBase.bak ")
		and holds(Files.kept_dir(data).path_join(kept[0]), "played in Zenith "), "what was played of a world called MyBase.bak is kept without its note: %s" % [kept])
	check(FileAccess.file_exists(half), "half of a save isn't")
	var beside := Files.playing_dir(data).path_join("Other.bak.zip")
	save(beside, "older ", "world B")
	check(Files.put_aside(data) == "" and FileAccess.file_exists(beside), "nor what Factorio left beside its copy, while the note is there")
	DirAccess.remove_absolute(beside)
	DirAccess.remove_absolute(half)


func _first_player() -> void:
	var path := base.path_join("own/New.zip")
	save(path, "map ")
	var own := {"u": 15, "x": 3.5, "y": -7.25, "s": "nauvis"}
	check(Files.first_player(path, own) == "" and Files.problem(path) == "", "a world nobody joined: lines for the first player: " + Files.problem(path))
	var text := text_in(path, "control.lua")
	check(text.begins_with("require(\"__base__/script/freeplay/control.lua\")") and text.contains("unit = 15, x = 3.5") and text.contains("surface = \"nauvis\"") and not text.contains("$")
		and text.count(Files.FIRST_PLAYER_BEGIN) == 1 and holds(path, "map "), "after the world's own, the map as it was: " + text)
	own["u"] = 99
	check(Files.first_player(path, own) == "" and text_in(path, "control.lua").contains("unit = 99") and text_in(path, "control.lua").count("add_lib") == 1, "said once, as it is now")
	check(Files.first_player(path, {}) == "" and text_in(path, "control.lua").strip_edges() == "require(\"__base__/script/freeplay/control.lua\")" and Files.problem(path) == "",
		"and taken out: " + text_in(path, "control.lua"))
	save(path, "map ", "x", "-- a scenario of its own\n")
	var before := FileAccess.get_sha256(path)
	check(Files.first_player(path, own) == "" and FileAccess.get_sha256(path) == before, "another scenario's script is left alone")
	var odd := base.path_join("own/odd.zip")
	var zip := ZIPPacker.new()
	zip.open(odd)
	zip.start_file("w/level.datmetadata")
	zip.write_file("x".to_utf8_buffer())
	zip.close_file()
	zip.close()
	check(Files.problem(odd).contains("no map"), "level.datmetadata alone is no map")
	check(Files.file_name(" Bob's #1 & 50%.zip ") == "Bob's #1 & 50%" and Files.file_name("a/b\\c:d*?\"<>|. ") == "abcd" and Files.file_name("世界 é") == "世界 é", "names keep what a file name can have")
	check(Files.crc32("123456789".to_utf8_buffer()) == 0xcbf43926, "crc32")


func _choices() -> void:
	var a := base.path_join("c/A.zip")
	save(a, "a ", "init a")
	var mark := Files.world_mark(a)
	check(Files.remembered(a, mark).is_empty(), "nothing ticked at first")
	Files.remember(a, mark, {"choice": "backup"})
	Files.remember(a, mark, {"kept": "A 2026-01-01 10-00.zip"})
	check(Files.remembered(a, mark).get("choice") == "backup" and Files.remembered(a, mark).get("kept") != null, "ticked for this world")
	var b := base.path_join("c/B.zip")
	save(b, "b ", "init b")
	var copy := base.path_join("c/A copy.zip")
	DirAccess.copy_absolute(a, copy)
	check(Files.remembered(b, Files.world_mark(b)).is_empty() and Files.remembered(copy, mark).is_empty(), "not for another, nor for a copy")
	check(Files.remembered(a, "12345678").is_empty(), "nor for a new world under the same name")
	DirAccess.remove_absolute(copy)
	var renamed := base.path_join("c/Renamed.zip")
	DirAccess.rename_absolute(a, renamed)
	check(Files.remembered(renamed, mark).is_empty(), "nor for another save of the same world, when the ticked one is gone")
	var now := Files.identity(renamed)
	DirAccess.rename_absolute(renamed, a)
	Files.remember(a, mark, {"sum": now["sum"], "size": now["size"]})
	DirAccess.rename_absolute(a, renamed)
	check(Files.remembered(renamed, mark).get("choice") == "backup", "still for the same world renamed")
	Files.remember(renamed, mark, {"choice": "plain"})
	Files.remember(renamed, "0badf00d", {"choice": "", "kept": Files.remembered(renamed, mark)["kept"]})
	check(Files._worlds().size() == 1 and Files.remembered(renamed, "0badf00d").get("kept") != null and Files.remembered(renamed, mark).is_empty(), "another world saved over it: one entry, the backup still known")
	Files.remember(renamed, mark, {"choice": "plain", "kept": "A 2026-01-01 10-00.zip"})
	check(Files._worlds().size() == 1 and Files.remembered(renamed, mark).get("kept") != null, "under its new name, once")
	check(Files.ask_again() == 1 and str(Files.remembered(renamed, mark).get("choice", "")) == "" and Files.ask_again() == 0, "until all are asked about again")
	FileAccess.open(Files.choices_path(), FileAccess.WRITE).store_string("{ broken")
	check(Files.remembered(renamed, mark).is_empty(), "a broken file means asking")


## A save of someone else's gets the free name in the last instant before Zenith's file does: both are there afterwards.
func _the_last_instant() -> void:
	var had := Paths.user_data_dir
	Paths.user_data_dir = base.path_join("instant")
	var from := base.path_join("instant/work/new.zip")
	var dir := base.path_join("instant/saves")
	var came := [""]
	for native: bool in [true, false]:
		Files.SafeFile.no_native_for_test = not native
		var both := func(what: String, work: Callable, second_try: bool) -> void:
			for d: String in [dir, Files.backups_dir()]:
				TestEnv._remove_tree(d)
				DirAccess.make_dir_recursive_absolute(d)
			save(from, "mine ")
			came[0] = ""
			Files.SafeFile.before_place_for_test = func(to: String) -> void:
				if came[0] == "" and to.ends_with(".zip"):
					came[0] = to
					save(to, "theirs ", "world B")
			var said := str(work.call())
			Files.SafeFile.before_place_for_test = Callable()
			var where: Array = []
			for d: String in [dir, Files.backups_dir(), from.get_base_dir(), Files.kept_dir(data)]:
				for f in DirAccess.get_files_at(d) if DirAccess.dir_exists_absolute(d) else PackedStringArray():
					where.append(d.path_join(f))
			check(came[0] != "" and holds(came[0], "theirs ") and where.any(func(f: String) -> bool: return holds(f, "mine ")), "%s (native %s): the one that came stays, and so does Zenith's: %s" % [what, native, where])
			if second_try:
				check(where.any(func(f: String) -> bool: return f.get_base_dir() != from.get_base_dir() and holds(f, "mine ")), "%s: under the next free name: %s %s" % [what, said, where])
			else:
				check(said != "" and said != "true", "%s: and it is said: %s" % [what, said])
		both.call("a copy", func() -> String: return Files.copy(from, dir.path_join("W.zip")), false)
		both.call("a copy (safe_file.gd)", func() -> String: return Files.SafeFile.copy(from, dir.path_join("W.zip")), false)
		both.call("a restored backup", func() -> String: return str(Files.copy_free(from, dir, "W")), true)
		both.call("a backup", func() -> String: return str(Files.backup(from)), true)
		both.call("a new world", func() -> String: return Files.put_new(from, dir.path_join("W.zip")), false)
		both.call("Save as", func() -> String: return "" if Files.write_over(from, dir.path_join("W.zip"), {})["ok"] else "changed", false)
		both.call("a leftover for the backups", func() -> String: return str(Files._to_backups(from, "W")), true)
		both.call("what is put aside", func() -> String: return Files._keep(from, {"path": "", "name": "W"}, data), true)
		both.call("a save caught between two names", func() -> String:
			DirAccess.rename_absolute(from, dir.path_join("W.zip") + Files.OLD)
			Files.mend_all([dir])
			var there := FileAccess.file_exists(dir.path_join("W.zip") + Files.OLD)
			DirAccess.rename_absolute(dir.path_join("W.zip") + Files.OLD, from)
			return "it waits" if there else "", false)
		TestEnv._remove_tree(Files.kept_dir(data))
	Files.SafeFile.no_native_for_test = false
	Paths.user_data_dir = had


## A save without level-init.dat is known by its path only: what is remembered counts while the file is as Zenith last wrote it.
func _without_a_mark() -> void:
	var path := base.path_join("no mark/A.zip")
	save(path, "mine ", "")
	check(Files.world_mark(path) == "", "(no mark)")
	var now := Files.identity(path)
	Files.remember(path, "", {"choice": "plain", "kept": "A 1.zip", "made": true, "sum": now["sum"], "size": now["size"]})
	check(Files.remembered(path, "").get("choice") == "plain", "no mark: remembered while it is as Zenith wrote it")
	save(path, "somebody else's ", "")
	check(Files.remembered(path, "").is_empty(), "no mark: another save under its name is unknown: %s" % Files.remembered(path, ""))
	Files.remember(path, "", {"kept": "A 2.zip"})
	check(not Files._worlds()[Files.world_key(path, "")].has("choice"), "and inherits nothing: %s" % Files._worlds())
	save(path, "marked ", "a world")
	Files.remember(path, Files.world_mark(path), {"choice": "plain", "sum": "of before", "size": 1})
	check(Files.remembered(path, Files.world_mark(path)).get("choice") == "plain", "with a mark it is the world that counts")


## exFAT and shared folders know no rename that replaces nothing, and no second name for a file. Saving goes on there all the same, and
## still never over anything.
func _a_poor_file_system() -> void:
	var had := Paths.user_data_dir
	Paths.user_data_dir = base.path_join("poor")
	var from := base.path_join("poor/work/new.zip")
	var dir := base.path_join("poor/saves")
	Files.SafeFile.system_for_test = func(_from: String, _to: String) -> Variant: return "cannot"
	save(from, "mine ")
	check(Files.copy(from, dir.path_join("A.zip")) == "" and holds(dir.path_join("A.zip"), "mine "), "poor: a copy")
	check(Files.copy(from, dir.path_join("A.zip")) != "" and Files.SafeFile.copy(from, dir.path_join("A.zip")) != "", "poor: never over one that is there")
	check(Files.copy_free(from, dir, "A")["path"] == dir.path_join("A (2).zip"), "poor: a backup comes back")
	check(Files.backup(from)["ok"], "poor: a backup")
	check(Files.write_over(from, dir.path_join("As.zip"), {})["ok"] and holds(dir.path_join("As.zip"), "mine "), "poor: Save as under a new name")
	DirAccess.rename_absolute(dir.path_join("As.zip"), dir.path_join("As.zip") + Files.OLD)
	Files.mend_all([dir])
	check(holds(dir.path_join("As.zip"), "mine "), "poor: a save caught between two names has its own again")
	check(Files.put_new(from, dir.path_join("New.zip")) == "" and holds(dir.path_join("New.zip"), "mine ") and not FileAccess.file_exists(from), "poor: a new world gets its place")
	Files.SafeFile.system_for_test = Callable()
	Paths.user_data_dir = had


## Another world has the name of one that has gone: nothing of the one is taken for the other's.
func _the_name_again() -> void:
	var path := base.path_join("again/W.zip")
	TestEnv._remove_tree(Files.kept_dir(data))
	TestEnv._remove_tree(Files.playing_dir(data))
	var kept := func(name: String, text: String, init: String, ago: int) -> String:
		var at := Files.kept_dir(data).path_join(name + ".zip")
		save(at, text, init)
		Files._write(at.get_basename() + ".json", {"path": path, "name": "W", "what": "copy", "offer": true, "identity": {}})
		if ago > 0:
			OS.delay_msec(1100)
		return at
	save(path, "new world ", "init new")
	OS.delay_msec(1100)
	var its: String = kept.call("W 2026-01-01 10-00", "new world, further ", "init new", 1)
	var old: String = kept.call("W 2026-01-01 11-00", "old world, further ", "init old", 0)
	check(Files.progress_of(path, data).get("path") == its, "what was kept of this world is offered, not that of the one before: %s" % Files.progress_of(path, data))
	Files.decline(path, data)
	check(Files._read(its.get_basename() + ".json").get("offer") == false and Files._read(old.get_basename() + ".json").get("offer") == true, "and turned down for this one only")
	# So many of the new one: the old one's only state stays.
	var real: Callable = Files._trash
	Files._trash = func(p: String) -> bool: return DirAccess.remove_absolute(p) == OK
	for i in Files.KEEP_KEPT + 2:
		save(Files.kept_dir(data).path_join("W more %d.zip" % i), "more %d " % i, "init new")
		Files._write(Files.kept_dir(data).path_join("W more %d.json" % i), {"path": path, "name": "W"})
	OS.delay_msec(1100)
	for i in Files.KEEP_KEPT:
		save(Files.kept_dir(data).path_join("W last %d.zip" % i), "last %d " % i, "init new")
		Files._write(Files.kept_dir(data).path_join("W last %d.json" % i), {"path": path, "name": "W"})
	Files.thin_kept(data)
	check(FileAccess.file_exists(old) and not FileAccess.file_exists(its), "one world's many states push none of another's out")
	Files._trash = real
	# An autosave of the old one that is in no save: it is put aside, whatever was saved under the name since.
	TestEnv._remove_tree(Files.kept_dir(data))
	var auto := Files.playing_dir(data).path_join("_autosave1.zip")
	save(auto, "old world, autosaved ", "init old")
	Saves.record_autosave_origin(auto, "W", path, data, "")
	OS.delay_msec(1100)
	save(path, "new world, saved ", "init new")
	Files.remember(path, Files.world_mark(path), {"at": FileAccess.get_modified_time(path)})
	check(Files.put_aside(data) == "" and not FileAccess.file_exists(auto) and Array(DirAccess.get_files_at(Files.kept_dir(data))).any(func(f: String) -> bool: return holds(Files.kept_dir(data).path_join(f), "old world, autosaved ")), "an autosave of the old one isn't taken for one that is in its save")
	# Played: it is never written into the new one.
	save(auto, "old world, autosaved ", "init old")
	Saves.record_autosave_origin(auto, "W", path, data, "")
	var world := Files.open(auto, data)
	check(world["why"] == "" and world["path"] == "" and world["name"] == "W", "played, it needs a name of its own: %s" % world)
	DirAccess.remove_absolute(str(world["working"]))
	Files.put_aside(data)
	TestEnv._remove_tree(Files.kept_dir(data))


## Zenith's notes about worlds. One that can't be read is never taken for an empty one and written over; and there is a whole one under
## the real name, or it comes back at the next look.
func _notes() -> void:
	var had := Paths.user_data_dir
	Paths.user_data_dir = base.path_join("notes")
	var Combine: GDScript = load("res://scripts/menu/combine_saves.gd")
	var path := base.path_join("notes/w/W.zip")
	save(path, "w ")
	var mark := Files.world_mark(path)
	save(Files.backups_dir().path_join("a.zip"), "a backup ")
	var entry := {"from": "C:/a.zip", "to": "C:/b.zip", "state": "done"}
	var notes := {
		Files.choices_path(): [func() -> void: Files.remember(path, mark, {"choice": "plain"}), {"worlds": {"x|1": {"path": "x", "choice": "backup"}}}],
		Files.choices_path() + " ": [func() -> void: Files.note_last(path), {"worlds": {"x|1": {"path": "x", "choice": "backup"}}}],
		Files.choices_path() + "  ": [func() -> void: Files.ask_again(), {"worlds": {"x|1": {"path": "x", "choice": "backup"}}}],
		Files.backups_dir().path_join(Files.BACKUPS_FILE): [func() -> void: Files.backup(path), {"made": {"a.zip": {"world": "x|1", "first": true}}}],
		Files.backups_dir().path_join(Files.BACKUPS_FILE) + " ": [func() -> void: Files.thin_backups("x|1"), {"made": {"a.zip": {"world": "x|1", "first": true}}}],
		Saves._origins_path(data): [func() -> void: Saves.record_autosave_origin(data.path_join("_autosave3.zip"), "W", path, data), {"by_path": {"a": {"origin": "A"}}, "by_name": {}}],
		Files._unsaved_path(): [func() -> void: Files.note_unsaved("W", path, "x"), {"worlds": {"A": {"why": "b"}}}],
		Combine.list_path(): [func() -> void:
			var list: Dictionary = Combine.load_list(100)
			if list["why"] == "":
				Combine._note(entry, list["moves"]), {"moves": [{"from": "C:/x.zip", "to": "C:/y.zip", "state": "done"}]}],
	}
	var clean := func(file: String) -> void:
		for f in DirAccess.get_files_at(file.get_base_dir()):
			if f.begins_with(file.get_file()) and not f.ends_with(".zip"):
				DirAccess.remove_absolute(file.get_base_dir().path_join(f))
	for named: String in notes:
		var file := named.strip_edges()
		var change: Callable = notes[named][0]
		var good := JSON.stringify(notes[named][1])
		DirAccess.make_dir_recursive_absolute(file.get_base_dir())
		var put := func(text: String) -> void:
			clean.call(file)
			FileAccess.open(file, FileAccess.WRITE).store_string(text)
		var now := func() -> String: return FileAccess.get_file_as_string(file)
		put.call(good)
		Files.SafeFile.locked_for_test = file
		change.call()
		check(now.call() == good, "%s: another program has it open: as it was" % named.get_file())
		Files.SafeFile.locked_for_test = ""
		put.call('{"format": 2, "worlds": [1], "what": "nobody knows"}')
		change.call()
		check(now.call() == '{"format": 2, "worlds": [1], "what": "nobody knows"}', "%s: a newer Zenith's: as it was: %s" % [named.get_file(), now.call()])
		# Damaged, twice: each is kept beside.
		for broken: String in ["{ broken", "{ broken again"]:
			clean.call(file + Files.SafeFile.SPARE)
			FileAccess.open(file, FileAccess.WRITE).store_string(broken)
			change.call()
			var beside := Array(DirAccess.get_files_at(file.get_base_dir())).filter(func(f: String) -> bool: return f.begins_with(file.get_file()))
			check(beside.any(func(f: String) -> bool: return FileAccess.get_file_as_string(file.get_base_dir().path_join(f)) == broken), "%s: \"%s\" is kept: %s" % [named.get_file(), broken, beside])
		check(Array(DirAccess.get_files_at(file.get_base_dir())).any(func(f: String) -> bool: return FileAccess.get_file_as_string(file.get_base_dir().path_join(f)) == "{ broken"), "%s: and the first damaged one still is" % named.get_file())
		# It can't be kept beside: then it isn't written over.
		put.call("{ all there is")
		Files.SafeFile.space_for_test = 0
		change.call()
		Files.SafeFile.space_for_test = -1
		check(now.call() == "{ all there is", "%s: a damaged one that can't be kept beside stays" % named.get_file())
		# Killed between two renames (without the library): the old one comes back, and isn't started anew.
		put.call(good)
		DirAccess.rename_absolute(file, file + Files.OLD)
		change.call()
		var text := FileAccess.get_file_as_string(file)
		var first: String = {"worlds": "x|1" if good.contains("x|1") else "\"A\"", "made": "a.zip", "by_path": "\"A\"", "moves": "C:/x.zip"}[str((notes[named][1] as Dictionary).keys()[0])]
		check(text.contains(first), "%s: caught between two names: nothing of it is lost: %s" % [named.get_file(), text])
		clean.call(file)
	# With the library a whole file is there at every moment.
	var file := Files.choices_path()
	Files.note_last(path)
	var watch := {"stop": false, "missing": 0, "looks": 0}
	var thread := Thread.new()
	thread.start(func() -> void:
		while not watch["stop"]:
			watch["looks"] += 1
			watch["missing"] += 0 if FileAccess.file_exists(file) else 1)
	for i in 300:
		Files.remember(path, mark, {"n": i})
	watch["stop"] = true
	thread.wait_to_finish()
	check(watch["looks"] > 300 and watch["missing"] == 0 and int(Files.remembered(path, mark).get("n", -1)) == 299, "written 300 times, and there at each of %d looks: %s" % [watch["looks"], watch])
	Paths.user_data_dir = had


## The newest few of each world are kept, and what isn't Zenith's to delete.
func _keeping_backups() -> void:
	var real: Callable = Files._trash
	var trashed: Array = []
	Files._trash = func(_p: String) -> bool: return false
	TestEnv._remove_tree(Files.backups_dir())
	var path := base.path_join("saves/Kept few.zip")
	var other := base.path_join("saves/Other.zip")
	save(path, "0", "few")
	save(other, "0", "other")
	var first := Files.backup(path, true)
	check(Files.backup(other)["ok"], "another world's")
	var by_hand := Files.backups_dir().path_join("Kept few 2026-01-01 10-00.zip")  # the launcher's, or the player's own
	save(by_hand, "by hand", "few")
	var made: Array = []
	for i in Files.KEEP_BACKUPS + 3:
		save(path, str(i + 1), "few")
		made.append(Files.backup(path)["path"])
	save(made[1], "the player's now", "few")
	check(Files.thin_backups(str(first["world"])).is_empty() and made.all(func(p: String) -> bool: return FileAccess.file_exists(p)), "without a recycle bin they stay where they are")
	Files._trash = func(p: String) -> bool:
		trashed.append(p)
		return DirAccess.remove_absolute(p) == OK  # (not into the real one, but for one below)
	var gone := Files.thin_backups(str(first["world"]))
	check(trashed == [made[2], made[0]], "tried again the next time, and only through the recycle bin: %s" % [trashed])
	var there := func(p: String) -> bool: return FileAccess.file_exists(p)
	check(gone.size() == 2 and not there.call(made[0]) and not there.call(made[2]), "the oldest over %d go: %s" % [Files.KEEP_BACKUPS, gone])
	check(made.slice(3).all(there), "the newest %d stay" % Files.KEEP_BACKUPS)
	check(there.call(first["path"]) and holds(first["path"], "0"), "the untouched first one stays")
	check(there.call(by_hand) and there.call(made[1]), "what Zenith didn't make, or isn't as it made it, stays")
	check(Files.backups().any(func(b: Dictionary) -> bool: return b["name"] == "Other"), "another world's stays")
	check(Files.thin_backups(str(first["world"])).is_empty(), "nothing more to do")
	# The list of its own is gone or broken: nothing is deleted.
	for i in 3:
		Files.backup(path)
	var file := FileAccess.open(Files.backups_dir().path_join(Files.BACKUPS_FILE), FileAccess.WRITE)
	file.store_string("{broken")
	file.close()
	check(Files.thin_backups(str(first["world"])).is_empty(), "without its list Zenith deletes none")
	check(Files.backups().size() == 1 + 1 + 1 + 1 + Files.KEEP_BACKUPS + 3, "all there: %d" % Files.backups().size())
	if OS.get_name() == "Windows":
		# The real recycle bin, once, with a name as a world can have it.
		var odd := Files.backups_dir().path_join("Zenith test, Déjà vu & 100% 2026-01-01 10-00.zip")
		save(odd, "for the recycle bin")
		check(bool(real.call(odd)) and not FileAccess.file_exists(odd), "a backup goes to the recycle bin")
	Files._trash = real
