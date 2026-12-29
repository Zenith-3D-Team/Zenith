extends RefCounted
## Each item's own inventory sounds, as Factorio 2.x gives them in the item prototypes
## (`inventory_move_sound`, `pick_sound`: iron plates clink, wood knocks), read from the player's
## install with a light text scan (no Lua is run): the `item_sound("file.ogg", volume)` tables in
## base's and Space Age's prototypes/item_sounds.lua, and which of them each item names. Used for
## Ctrl+click transfers (I3, I4). Without an install, or before the scan is done, every item
## sounds like Factorio's generic core/sound/inventory-move.
## v032-snd-w4: also each item's `drop_sound` (a held stack put down in a slot; without one, its move
## sound), and the `open_sound` / `close_sound` of items with a window (armour's grid, blueprints, books,
## planners), in every form the prototypes write a sound in: a table's key (`item_sounds.x`,
## base's entity/sounds.lua `sounds.x`), a plain file name (`"__base__/sound/copy-cursor.ogg"`) and a
## `{filename = ..., volume = ...}` table.

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const Workers := preload("res://scripts/world/workers.gd")
const Switches := preload("res://scripts/switches.gd")

const GENERIC := "core/sound/inventory-move.ogg"
## The variable each mod's item files keep their sound table in, and that mod's folder.
const TABLES := {"item_sounds": "base", "space_age_item_sounds": "space-age"}
const MODS := ["base", "space-age", "quality", "elevated-rails"]

## W4's item sounds outside factorio_ui.gd (item windows, crafting finished, new and deleted planners):
## `--inv-move-sfx=off` leaves them out as before (factorio_ui.gd's inv_move_sfx is the same switch).
static var sounds_on := not Switches.has("--inv-move-sfx=off")

static var _lock := Mutex.new()
static var _started := false
static var _move := {}  # item -> [path, volume]
static var _pick := {}
static var _drop := {}
static var _open := {}  # items' window sounds: from item prototype files only
static var _close := {}
## A test's own sounds: "<what>:<item>" -> [path, volume] (set_sound), over what the scan found.
static var _given := {}


## Starts the scan in the background (once).
static func prepare() -> void:
	if _started:
		return
	_started = true
	if SoundBank.data_dir() == "":
		return
	JobPool.fire(_scan, JobPool.FAR, "Factorio item sounds", null, "snd")


## [path, volume] of what moving `item` in or out of an inventory sounds like.
static func move_sound(item: String) -> Array:
	return _sound_of("move", _move, item)


## [path, volume] of what picking `item` up sounds like.
static func pick_sound(item: String) -> Array:
	return _sound_of("pick", _pick, item)


## [path, volume] of what putting a held stack of `item` down in a slot sounds like: its drop_sound,
## else its move sound.
static func drop_sound(item: String) -> Array:
	var s := _found("drop", _drop, item)
	return s if not s.is_empty() else move_sound(item)


## [path, volume] of `item`'s window opening (armour's grid, a blueprint, a book, a planner): [] without one.
static func open_sound(item: String) -> Array:
	return _found("open", _open, item)


## [path, volume] of `item`'s window closing: [] without one.
static func close_sound(item: String) -> Array:
	return _found("close", _close, item)


## Tests: `item`'s sound of `what` ("move", "pick", "drop", "open", "close") is `sound` ([path, volume];
## [] takes it out again), whatever the install says.
static func set_sound(what: String, item: String, sound: Array) -> void:
	_lock.lock()
	if sound.is_empty():
		_given.erase("%s:%s" % [what, item])
	else:
		_given["%s:%s" % [what, item]] = sound
	_lock.unlock()


static func _sound_of(what: String, table: Dictionary, item: String) -> Array:
	var s := _found(what, table, item)
	return s if not s.is_empty() else [GENERIC, 1.0]


static func _found(what: String, table: Dictionary, item: String) -> Array:
	prepare()
	_lock.lock()
	var s: Array = _given.get("%s:%s" % [what, item], [])
	if s.is_empty():
		s = table.get(item, [])
	_lock.unlock()
	return s


static func _scan() -> void:
	var data := SoundBank.data_dir()
	var defs := {}  # "table.key" -> [path, volume]
	var def_re := RegEx.create_from_string("(\\w+)\\s*=\\s*item_sound\\(\\s*\"([^\"]+)\"\\s*(?:,\\s*([0-9.]+))?")
	for table in TABLES:
		var text := FileAccess.get_file_as_string(data.path_join("%s/prototypes/item_sounds.lua" % TABLES[table]))
		for m in def_re.search_all(text):
			var volume := float(m.get_string(3)) if m.get_string(3) != "" else 1.0
			defs["%s.%s" % [table, m.get_string(1)]] = ["%s/sound/item/%s" % [TABLES[table], m.get_string(2)], volume]
	# base's entity sounds table, which items' windows name (`sounds.armor_open`): its one-file entries.
	var snd_re := RegEx.create_from_string(SOUNDS_DEF)
	for m in snd_re.search_all(FileAccess.get_file_as_string(data.path_join("base/prototypes/entity/sounds.lua"))):
		defs["sounds.%s" % m.get_string(1)] = _file_of(m.get_string(2), m.get_string(3), m.get_string(4))
	var files: Array = []
	for mod in MODS:
		_collect(data.path_join("%s/prototypes" % mod), files)
	var name_re := RegEx.create_from_string("\\bname\\s*=\\s*\"([^\"]+)\"")
	var use_re := RegEx.create_from_string(SOUND_USE)
	var found := {"inventory_move_sound": {}, "pick_sound": {}, "drop_sound": {}, "open_sound": {}, "close_sound": {}}
	for path in files:
		if Workers.quitting:
			return
		var text := FileAccess.get_file_as_string(path)
		if not text.contains("_sound"):
			continue
		# Entities have window sounds too (a chest's): only item prototype files give items theirs.
		var item_file := str(path).get_file().begins_with("item") or str(path).get_base_dir().get_file() == "item"
		var names := name_re.search_all(text)
		var n := 0
		for m in use_re.search_all(text):
			var key := m.get_string(1)
			if (key == "open_sound" or key == "close_sound") and not item_file:
				continue
			# The item is the nearest `name = "..."` before the sound in its prototype's table.
			while n + 1 < names.size() and names[n + 1].get_start() < m.get_start():
				n += 1
			if names.is_empty() or names[n].get_start() > m.get_start():
				continue
			var def := sound_in(m, defs)
			if not def.is_empty():
				found[key][names[n].get_string(1)] = def
	_lock.lock()
	_move = found["inventory_move_sound"]
	_pick = found["pick_sound"]
	_drop = found["drop_sound"]
	_open = found["open_sound"]
	_close = found["close_sound"]
	_lock.unlock()


## A prototype's sound property in the three forms: `table.key`, `"__mod__/file.ogg"`, `{filename = "__mod__/file.ogg",
## volume = v}` (groups: 1 the property, 2-3 table and key, 4-5 the plain file's mod and path, 6-8 the table's).
const SOUND_USE := "\\b(inventory_move_sound|pick_sound|drop_sound|open_sound|close_sound)\\s*=\\s*(?:(\\w+)\\.(\\w+)|\"__([a-z0-9_-]+)__/([^\"]+\\.(?:ogg|wav))\"|\\{\\s*filename\\s*=\\s*\"__([a-z0-9_-]+)__/([^\"]+\\.(?:ogg|wav))\"\\s*(?:,\\s*volume\\s*=\\s*([0-9.]+))?)"
## One of base's entity/sounds.lua one-file entries: `sounds.name = {filename = "__mod__/file.ogg", volume = v}`.
const SOUNDS_DEF := "(?m)^sounds\\.(\\w+)\\s*=\\s*\\{\\s*filename\\s*=\\s*\"__([a-z0-9_-]+)__/([^\"]+\\.(?:ogg|wav))\"\\s*(?:,\\s*volume\\s*=\\s*([0-9.]+))?"


## The [path, volume] a SOUND_USE match names ([] for a table key not known).
static func sound_in(m: RegExMatch, defs: Dictionary) -> Array:
	if m.get_string(2) != "":
		return defs.get("%s.%s" % [m.get_string(2), m.get_string(3)], [])
	if m.get_string(4) != "":
		return _file_of(m.get_string(4), m.get_string(5), "")
	return _file_of(m.get_string(6), m.get_string(7), m.get_string(8))


## "__base__/sound/x.ogg" (mod "base", path "sound/x.ogg") -> ["base/sound/x.ogg", volume].
static func _file_of(mod: String, path: String, volume: String) -> Array:
	return ["%s/%s" % [mod, path], float(volume) if volume != "" else 1.0]


static func _collect(dir: String, out: Array) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for f in d.get_files():
		if f.ends_with(".lua"):
			out.append(dir.path_join(f))
	for sub in d.get_directories():
		_collect(dir.path_join(sub), out)
