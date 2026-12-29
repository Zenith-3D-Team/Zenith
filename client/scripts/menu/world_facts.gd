extends Node
## What Zenith writes down about each world it plays, for the launcher's Worlds page (docs/SAVES-IN-PLACE.md "What is written
## down about a world"): `world-facts/<id>.json` in the user folder, `id` the checksum of the save's level-init.dat
## (save_files.gd world_mark). A local file, sent nowhere.
##
## - Only worlds on Zenith's own server. Of somebody else's game nothing is asked and nothing written.
## - It only watches: saving (world_save.gd) doesn't know about it and waits for nothing here.
## - The bridge is asked at the join, every INTERVAL seconds, on another surface and when a save starts (world_facts.lua). One
##   from before it doesn't answer; then nothing is written.
## - What is written is what the save holds: as loaded, or as last saved. What was played after that and thrown away with Don't
##   save isn't in it; only `zenith_seconds` counts all the same.
## - Files are read and written in a worker thread. A failure is one line in the log.
## - A file of a newer Zenith is left alone; one that can't be made sense of is put aside (`.broken`), not written over.

const Workers := preload("res://scripts/world/workers.gd")
const RealTime := preload("res://scripts/util/real_time.gd")
const Files := preload("res://scripts/menu/save_files.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")

const FORMAT := 1
const FOLDER := "world-facts"
const BROKEN := ".broken"
const INTERVAL := 180.0
const LOOK := 0.25  # seconds between two looks at what is played
const AGAIN := 5.0  # seconds after which an answer the save needs is asked for once more (a lost packet)
## The launcher reads no more than this: the mods are cut rather than the file made larger.
const MOST_BYTES := 512 * 1024
const MOST_MODS := 500

## front_end.gd (or a stand-in): played_world(), facts_model().
var fe: Node = null

var _world := {}  # fe.played_world(), {} while none is played
var _model: Object = null  # ui_model.gd of the game that is on, asked and listened to
var _surface := 0
var _looked := 0.0  # seconds since the last look
var _since := 0.0  # seconds since the last ask
var _seconds := 0.0  # played, and not handed to a job yet
var _mods: Variant = null  # [{"name", "version"}], null until all have come
var _parts: Array = []
var _now := {}  # the newest answer
var _saved := {}  # the one the save holds
var _seen := {}  # planet -> the tick it was first noted at in this session
var _awaited := false  # an answer is on its way
var _adopt := false  # the save is written, and the answer asked for then comes after it
var _asked_for_save := false

static var _mutex := Mutex.new()
static var _serial := 0
static var _newest := {}  # id -> the serial of the facts in its file
static var _owed := {}  # id -> seconds that couldn't be written


## Settings → Factorio → Facts about your worlds; --world-facts= for one run.
static func on() -> bool:
	return Switches.on("--world-facts", bool(Settings.get_value("factorio", "world_facts")))


static func dir() -> String:
	return Paths.user_data_dir.path_join(FOLDER)


static func file_of(id: String) -> String:
	return dir().path_join(id + ".json")


# --- while a world is played -----------------------------------------------------------------

func _process(delta: float) -> void:
	delta = RealTime.delta(delta)  # (goes on under a paused menu)
	if not _world.is_empty():
		_seconds += delta
		_since += delta
	_looked += delta
	if _looked >= LOOK:
		_looked = 0.0
		look()


func _exit_tree() -> void:
	leave()


func look() -> void:
	if not on():
		_forget_all()  # (switched off meanwhile: nothing more is written)
		return
	var playing: Dictionary = fe.played_world() if fe != null else {}
	if not _world.is_empty() and (playing.is_empty() or not is_same(playing["ref"], _world["ref"])):
		leave()
	if playing.is_empty():
		return
	if _world.is_empty():
		Files._native()  # (loaded here, not first in the worker)
		_world = playing
	_watch_saving(playing)
	var model: Object = fe.facts_model()
	if model != null and model != _model:
		_let_go()
		_model = model
		_model.world_facts_received.connect(_on_facts)
		_ask()
	elif model != null and _since >= INTERVAL:
		_ask()
		_write()
	elif model != null and _adopt and not _now.is_empty() and _since >= AGAIN:
		_ask()
	elif model != null and int(playing["surface"]) != _surface:
		_ask()
	_surface = int(playing["surface"])


func _ask() -> void:
	_since = 0.0
	_awaited = true
	_model.request_world_facts(_mods == null)


## `pending`: Factorio is about to write what is played; `saved` changes once it is in the player's save (world_save.gd).
func _watch_saving(playing: Dictionary) -> void:
	var was := _world
	_world = playing
	if bool(playing["pending"]) and not bool(was["pending"]) and _model != null and is_instance_valid(_model):
		_ask()
		_asked_for_save = true
	if str(playing["saved"]) != str(was["saved"]):
		if not _asked_for_save and _model != null and is_instance_valid(_model):
			_ask()  # (a small world is saved between two looks)
		_asked_for_save = false
		_adopt = _awaited
		_adopt_now()
		_write()


func _adopt_now() -> void:
	if not _now.is_empty():
		_saved = _now.duplicate()
		_saved["seen"] = _seen.duplicate()


func _on_facts(msg: Dictionary) -> void:
	if _world.is_empty():
		return
	if msg.has("ml"):
		var part := int(msg.get("part", 1))
		if part == 1:
			_parts = []
		if msg["ml"] is Array:
			_parts.append_array(msg["ml"])
		if part >= int(msg.get("parts", 1)):
			_mods = mods_of(_parts)
		return
	_awaited = false
	_now = facts_of(msg)
	if _mods != null:
		_now["mods"] = _mods
	for planet: String in _now.get("planets", []):
		if not _seen.has(planet):
			_seen[planet] = _now["ticks"]
	if _saved.is_empty() or _adopt or not bool(_world["in_place"]):
		_adopt = false
		_adopt_now()  # (a world that isn't written back in place has no moment of its own: as last seen)
		_write()


## The world is left: what its save holds is written, with the time played.
func leave() -> void:
	if _world.is_empty():
		return
	var ref: Dictionary = _world["ref"]
	if bool(_world["in_place"]) and saved_as(ref) != str(_world["saved"]):
		_adopt_now()  # (saved and left between two looks)
		_world["path"] = str(ref.get("path", ""))
		_world["name"] = str(ref.get("name", ""))
	_write()
	_forget_all()


func _forget_all() -> void:
	_let_go()
	_world = {}
	_now = {}
	_saved = {}
	_seen = {}
	_mods = null
	_parts = []
	_seconds = 0.0
	_since = 0.0
	_surface = 0
	_awaited = false
	_adopt = false
	_asked_for_save = false


func _let_go() -> void:
	if _model != null and is_instance_valid(_model) and _model.world_facts_received.is_connected(_on_facts):
		_model.world_facts_received.disconnect(_on_facts)
	_model = null


## Another text whenever the player's save was written (`world` is world_save.gd's).
static func saved_as(world: Dictionary) -> String:
	var identity: Variant = world.get("identity")
	return "%s|%s" % [world.get("path", ""), str(identity.get("sum", "")) if identity is Dictionary else ""]


func _write() -> void:
	if _saved.is_empty():
		return  # (no answer yet, or a bridge that has none)
	var world := {"mark": _world["mark"], "path": _world["path"], "name": _world["name"]}
	var facts := _saved.duplicate(true)
	var seconds := _seconds
	_seconds = 0.0
	_serial += 1
	var serial := _serial
	Workers.add(func() -> void: write(world, facts, seconds, serial), false, "world facts")


# --- from the bridge's words to the file's ---------------------------------------------------

## The numbers of a `wfacts` message by their names in the file; what isn't there, or isn't what it should be, is left out.
static func facts_of(msg: Dictionary) -> Dictionary:
	var out := {"ticks": whole(msg.get("tk"))}
	for pair: Array in [["planets", "vis"], ["unlocked", "un"]]:
		var names := _names(msg.get(pair[1]))
		if not names.is_empty():
			out[pair[0]] = names
	for pair: Array in [["platforms", "pf"], ["rockets", "rk"]]:
		if whole(msg.get(pair[1])) >= 0:
			out[pair[0]] = whole(msg[pair[1]])
	var done := whole(msg.get("rd"))
	var total := whole(msg.get("rt"))
	if done >= 0 and total >= maxi(done, 1):
		out["research"] = {"done": done, "total": total}
	var packs := []
	var used := []
	for r: Variant in msg["sp"] if msg.get("sp") is Array else []:
		if r is Array and r.size() >= 2 and r[0] is String and r[0] != "":
			packs.append(r[0])
			if whole(r[1]) == 1:
				used.append(r[0])
	if not packs.is_empty():
		out["science"] = {"done": used, "all": packs}
	if msg.get("rc") is String and str(msg["rc"]) != "":
		out["current"] = msg["rc"]
	if whole(msg.get("won")) >= 0:
		out["won"] = whole(msg["won"]) == 1
	return out


static func mods_of(rows: Array) -> Array:
	var out: Array = []
	for r: Variant in rows:
		if r is Array and r.size() >= 2 and out.size() < MOST_MODS:
			out.append({"name": str(r[0]), "version": str(r[1])})
	return out


## A whole number that isn't negative, else -1. (JSON gives floats.)
static func whole(v: Variant) -> int:
	return int(v) if (v is float or v is int) and float(v) >= 0.0 and float(v) < 1e15 else -1


static func _names(v: Variant) -> Array:
	return (v as Array).filter(func(n: Variant) -> bool: return n is String and n != "") if v is Array else []


## The file's contents: the new facts, with the time played and the planets noted before. `was`: what is in the file, {} for none.
static func merged(was: Dictionary, id: String, world: Dictionary, facts: Dictionary, seconds: float) -> Dictionary:
	var out := {"format": FORMAT, "id": id, "written": int(Time.get_unix_time_from_system()),
		"zenith": str(ProjectSettings.get_setting("application/config/version", "")),
		"zenith_seconds": maxi(0, whole(was.get("zenith_seconds"))) + roundi(seconds)}
	if str(world["name"]) != "":
		out["name"] = world["name"]
	if str(world["path"]) != "":
		out["save"] = str(world["path"]).get_file()
	out.merge(facts)
	for m: Dictionary in facts.get("mods", []):
		if m["name"] == "base":
			out["factorio"] = m["version"]
	# A planet noted at a later tick than the save's was seen in a game that isn't this save's any more (an older save loaded).
	var seen: Dictionary = facts.get("seen", {}).duplicate()
	var before: Variant = was.get("seen")
	for planet: Variant in before if before is Dictionary else {}:
		var tick := whole(before[planet])
		if planet is String and tick >= 0 and tick <= int(facts["ticks"]):
			seen[planet] = mini(tick, int(seen.get(planet, tick)))
	for planet: String in facts.get("planets", []):
		if not seen.has(planet):
			seen[planet] = int(facts["ticks"])
	if not seen.is_empty():
		var names := seen.keys()
		names.sort()
		out["planets"] = names
		out["seen"] = seen
	return out


# --- the files (worker thread) ---------------------------------------------------------------

## Writes `facts` into the world's file and adds `seconds` to it. `serial`: a job that was overtaken by a newer one only adds
## its seconds. True when the file is as it should be.
static func write(world: Dictionary, facts: Dictionary, seconds: float, serial: int) -> bool:
	_mutex.lock()
	var done := _write_locked(world, facts, seconds, serial)
	_mutex.unlock()
	return done


static func _write_locked(world: Dictionary, facts: Dictionary, seconds: float, serial: int) -> bool:
	var id := str(world["mark"])
	if id == "" and str(world["path"]) != "":
		id = Files.world_mark(str(world["path"]))
	if id == "":
		return false  # (an old save without level-init.dat: nothing tells it from other worlds)
	var path := file_of(id)
	seconds += float(_owed.get(id, 0.0))
	var there := read(id)
	match str(there["state"]):
		"newer":
			print("world facts: %s is a newer Zenith's and stays as it is" % path.get_file())
			return false
		"locked":
			_owed[id] = seconds
			print("world facts: %s can't be read now" % path.get_file())
			return false
		"broken":
			if Files.swap(path, path + BROKEN) != "":
				return false
			print("world facts: %s couldn't be made sense of; it is %s now" % [path.get_file(), path.get_file() + BROKEN])
	var was: Dictionary = there["data"]
	if serial < int(_newest.get(id, 0)) and not was.is_empty():
		was["zenith_seconds"] = maxi(0, whole(was.get("zenith_seconds"))) + roundi(seconds)
		facts = {}
	var out: Dictionary = _whole_numbers(was) if facts.is_empty() else merged(was, id, world, facts, seconds)
	while JSON.stringify(out, "  ").to_utf8_buffer().size() > MOST_BYTES and not (out.get("mods", []) as Array).is_empty():
		out["mods"] = (out["mods"] as Array).slice(0, (out["mods"] as Array).size() / 2)
	if not Files._write(path, out):
		_owed[id] = seconds
		return false
	_owed.erase(id)
	_newest[id] = maxi(serial, int(_newest.get(id, 0)))
	return true


## {"state", "data"}: "none", "ok", "newer" (another format: a later Zenith's), "broken", or "locked" (it can't be read now).
static func read(id: String) -> Dictionary:
	var path := file_of(id)
	if not FileAccess.file_exists(path):
		return {"state": "none", "data": {}}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"state": "locked", "data": {}}
	var json := JSON.new()  # (parse_string prints an error for a broken file)
	var ok := json.parse(f.get_buffer(f.get_length()).get_string_from_utf8()) == OK and json.data is Dictionary
	f.close()
	if not ok:
		return {"state": "broken", "data": {}}
	var data: Dictionary = json.data
	if whole(data.get("format")) > FORMAT:
		return {"state": "newer", "data": {}}
	if whole(data.get("format")) != FORMAT or str(data.get("id", id)) != id:
		return {"state": "broken", "data": {}}
	return {"state": "ok", "data": data}


## What was read, written again: JSON gives floats, and 5184000.0 is no whole number to every reader.
static func _whole_numbers(v: Variant) -> Variant:
	if v is Dictionary:
		var out := {}
		for key: Variant in v:
			out[key] = _whole_numbers(v[key])
		return out
	if v is Array:
		return (v as Array).map(_whole_numbers)
	return int(v) if v is float and v == floorf(v) and absf(v) < 1e15 else v


## A save was deleted in Zenith's list, `mark` read before: its world's file goes too (to the recycle bin), unless another save
## in the list is of the same world.
static func save_deleted(mark: String) -> void:
	if mark == "" or not FileAccess.file_exists(file_of(mark)):
		return
	for e: Dictionary in _every_save():
		if Files.world_mark(str(e["path"])) == mark:
			return
	_mutex.lock()
	if not bool(Files._trash.call(file_of(mark))):
		print("world facts: %s couldn't be deleted" % file_of(mark).get_file())
	_newest.erase(mark)
	_owed.erase(mark)
	_mutex.unlock()


## Every save there is in the list, those in folders too.
static func _every_save() -> Array:
	var out: Array = []
	var folders: Array = []
	for e: Dictionary in Saves.worlds():
		(folders if e.get("folder", false) else out).append(e)
	while not folders.is_empty():
		var folder: Dictionary = folders.pop_back()
		for e: Dictionary in Saves.entries(str(folder["source"]), str(folder["path"])):
			(folders if e.get("folder", false) else out).append(e)
	return out


## How many worlds have a file.
static func count() -> int:
	return _all().size()


static func _all() -> Array:
	var files: Array = []
	if DirAccess.dir_exists_absolute(dir()):
		for file in DirAccess.get_files_at(dir()):
			if file.get_basename().trim_suffix(".json").length() == 8 and (file.ends_with(".json") or file.ends_with(".json" + BROKEN)):
				files.append(file)
	return files


## Settings → Delete them (await it): all of them to the recycle bin; how many went.
static func delete_all(tree: SceneTree) -> int:
	var out := [0]
	var task := Workers.add(func() -> void: out[0] = _delete_all(), true, "world facts")
	while not WorkerThreadPool.is_task_completed(task):
		await tree.process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	return out[0]


static func _delete_all() -> int:
	_mutex.lock()
	var gone := 0
	for file: String in _all():
		if bool(Files._trash.call(dir().path_join(file))):
			gone += 1
	_newest = {}
	_owed = {}
	_mutex.unlock()
	return gone
