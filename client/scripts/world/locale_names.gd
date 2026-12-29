extends RefCounted
## Names as the player sees them ("Iron gear wheel"), read from the locale files in the player's
## own Factorio install (<data>/<mod>/locale/<language>/*.cfg). The mod can only send internal
## names: a headless server has no player to translate for. Without an install, internal names
## are tidied up instead ("iron-gear-wheel" -> "Iron gear wheel").
##
## Command-line option (after `--`): --factorio-locale=<language> (default en).

const ItemIcons := preload("res://scripts/world/item_icons.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")
const Switches := preload("res://scripts/switches.gd")

static var language := "en":
	set(value):
		if value != language:
			language = value
			forget_texts()
static var _sections := {}  # "item-name" -> {key: text}
static var _loaded := false
static var _own := {}  # "entity/tree-02-red" -> its own localised_name, as the bridge sent it (`names`)
static var _mods_loaded := -1  # ModFiles.generation whose mods' locale is in _sections
static var _plural_form := RegEx.create_from_string("__plural_for_parameter__(\\d+)__\\{([^}]*)\\}__")
static var _reference := RegEx.create_from_string("__(ITEM|ENTITY|FLUID|RECIPE|TILE)__([^_]+(?:_[^_]+)*)__")
static var _level_folders: Array = []  # localise_in_level's, while it runs
static var _key_of := Callable()  # localise_in_level's too
static var _folders := {}  # locale folder of a scenario or campaign -> {section: {key: text}}


static func configure_from_command_line() -> void:
	for arg in Switches.args():
		if arg.begins_with("--factorio-locale="):
			language = arg.get_slice("=", 1)


## The locale files are read again when next asked for: another language, or another folder of the game's (tests).
static func forget_texts() -> void:
	_sections = {}
	_loaded = false
	_mods_loaded = -1
	_folders = {}


## Also a fluid's: what shows an icon and a name doesn't always know which it has.
static func item(name: String) -> String:
	var text := _own_name("item/" + name)
	return text if text != "" else _named("fluid", name, ["item-name", "entity-name", "equipment-name", "fluid-name"])


static func entity(name: String) -> String:
	return _named("entity", name, ["entity-name", "item-name"])


## `names`: a part of the things whose name isn't the text of their inner name ("tree-02-red" is a "Red tree"; a mod's
## as its author wrote): rows [kind, name, LocalisedString]. Each part counts by itself, so a lost one costs only its own.
static func handle(msg: Dictionary) -> void:
	if not (msg.get("l") is Array):
		return
	for r in msg["l"]:
		if r is Array and r.size() >= 3:
			_own["%s/%s" % [r[0], r[1]]] = r[2]


## Another game (ui_model.gd new_welcome): its bridge sends its own `names`, an old one sends none.
static func forget_names() -> void:
	_own = {}


## A thing's own name as plain text, "" when none was sent or no locale has it.
static func _own_name(key: String) -> String:
	if not _own.has(key):
		return ""
	var text := localise(_own[key])
	if text.contains("Unknown key"):
		return ""
	if text.contains("["):  # rich text: some mods put a picture before the name ("[quality=rare] Chest")
		text = RegEx.create_from_string("\\[/?[a-z-]+(=[^\\]]*)?\\]").sub(text, "", true).strip_edges()
	return text


## A thing's own name, else the first section's text for its inner name.
static func _named(kind: String, name: String, sections: Array) -> String:
	var text := _own_name(kind + "/" + name)
	return text if text != "" else _first(name, sections)


static func recipe(name: String) -> String:
	return _named("recipe", name, ["recipe-name", "item-name", "fluid-name", "entity-name", "equipment-name"])


## Planets and other places in space ("Vulcanus", "Solar system edge").
static func space_location(name: String) -> String:
	return _first(name, ["space-location-name"])


## Ground tiles ("Grass 1", "Concrete").
static func tile(name: String) -> String:
	return _named("tile", name, ["tile-name", "item-name"])


## Decoratives ("Green hairy grass", "Small rock").
static func decorative(name: String) -> String:
	return _first(name, ["decorative-name", "entity-name", "item-name"])


## What the player's permission group doesn't allow (the bridge's `msg` with `pm`, input action names): `text` ends
## with them in English; here with Factorio's own names for them, where the install has them.
static func refused_actions(text: String, actions: Array) -> String:
	_load()
	var english := PackedStringArray()
	var shown := PackedStringArray()
	for a in actions:
		var words := str(a).replace("_", " ")
		var name := _lookup("gui-permissions-names", str(a).to_pascal_case())
		english.append(words)
		shown.append(name if name != "" else words)
	var tail := ", ".join(english)
	return text.trim_suffix(tail) + ", ".join(shown) if tail != "" and text.ends_with(tail) else text


## The client's own refusals that Factorio has a text for: our English, its key (the bridge's: refusal_words.lua).
const REFUSAL_KEYS := {
	"Out of reach": "cant-reach",
	"Cannot be crafted by hand": "recipe-not-craftable-in-hand",
	"Can't build the rails there": "cant-build-reason.cant-build-here",
	"Wire can't reach that far": "wire-cant-reach",
	"That can't take a circuit wire": "cant-be-connected-to-wire",
}
const REFUSAL_NO_ITEM := "You have no "


## `text`'s LocalisedString, [] when Factorio has none. "You have no <item>" takes the item by its inner name or
## the tidied one ("Iron plate").
static func refusal_ls(text: String) -> Array:
	if REFUSAL_KEYS.has(text):
		return [REFUSAL_KEYS[text]]
	if text.begins_with(REFUSAL_NO_ITEM):
		var name := text.substr(REFUSAL_NO_ITEM.length()).to_lower().replace(" ", "-")
		return ["missing-item", item(name)]
	return []


## A refusal in the player's language from their install; ours without an install or a text for it.
static func refusal(text: String) -> String:
	var ls := refusal_ls(text)
	return text if ls.is_empty() else said({"text": text, "ls": ls})


## Levelled technologies ("logistics-2") are their base name plus the level.
static func technology(name: String) -> String:
	_load()
	var text := _lookup("technology-name", name)
	if text != "":
		return text
	var m := RegEx.create_from_string("^(.*)-(\\d+)$").search(name)
	if m != null:
		var base := _lookup("technology-name", m.get_string(1))
		if base != "":
			return "%s %s" % [base, m.get_string(2)]
	return _tidy(name)


## A LocalisedString as Factorio writes it: a plain string, or [key, params...] where the key is
## "section.name", or "name" for one before the file's first section ("" joins the params, "?" takes the
## first that resolves) and __1__, __2__... take the params. Mods' windows send their captions this way (mod_gui.gd).
static func localise(v) -> String:
	if v == null:
		return ""
	if v is String:
		return v
	if v is float or v is int:
		var f := float(v)
		return str(int(f)) if f == floorf(f) else str(f)
	if v is bool:
		return "true" if v else "false"
	if not (v is Array) or (v as Array).is_empty():
		return ""
	var a: Array = v
	var key := str(a[0])
	var params := a.slice(1)
	if key == "":
		var joined := ""
		for p in params:
			joined += localise(p)
		return joined
	if key == "?":
		for p in params:
			var text := localise(p)
			if text != "" and not text.begins_with("Unknown key"):
				return text
		return ""
	_load()
	var dot := key.find(".")
	var section := key.substr(0, dot) if dot > 0 else ""
	var name := key.substr(dot + 1) if dot > 0 else key
	var text := ""
	for folder in _level_folders:
		if text == "":
			text = _with_names(_folder_text(folder, section, name))
	if text == "":
		text = _lookup(section, name)
	if text == "":
		return "Unknown key: \"%s\"" % key
	text = _plurals(text, params)
	for i in params.size():
		text = text.replace("__%d__" % (i + 1), localise(params[i]))
	return _macros(text.replace("\\n", "\n"))


## What a bridge message says: Factorio's own words in the player's language (`ls`, a LocalisedString), or its English
## `text` without an install's locale or for a text this Factorio doesn't have.
static func said(msg: Dictionary) -> String:
	var plain := str(msg.get("text", ""))
	var ls: Variant = msg.get("ls")
	if not (ls is Array) or (ls as Array).is_empty():
		return plain
	var text := localise(ls)
	return plain if text == "" or text.contains("Unknown key: ") else text


## A LocalisedString of the scenario being played: its own texts come first, which stand beside it. `level` and
## `campaign` ("" for none) as script.level names them; only the base game's own are found. `key_of` (control name ->
## text) gives the key to press for a control, "" for the control's name; "move" is all four movement keys.
static func localise_in_level(v, level: String, campaign: String, key_of := Callable()) -> String:
	var safe := level != ""
	for part: String in [level, campaign]:
		if part != "" and (part.begins_with(".") or not part.is_valid_filename()):
			safe = false
	if safe:
		_level_folders = ["base/campaigns/%s/%s" % [campaign, level], "base/campaigns/" + campaign] if campaign != "" else ["base/scenarios/" + level]
	_key_of = key_of
	var text := localise(v)
	_level_folders = []
	_key_of = Callable()
	return text


## One of the game's own interface texts ("gui-game-finished.victory", or "name" for one before the file's first
## section) as it is written, its __1__ too, or "" without an install. For one that is ready to show: words.
static func core_text(key: String) -> String:
	var dot := key.find(".")
	return lookup(key.substr(0, maxi(dot, 0)), key.substr(dot + 1))


## A text of one of the base game's scenarios ("freeplay", "victory-message"), or "" when it has none.
static func scenario_text(scenario: String, key: String) -> String:
	return _folder_text("base/scenarios/" + scenario, "", key)


## A text of a scenario's or campaign's own locale `folder`, in the player's language, else in English. "" is the section
## of the keys before the first [section].
static func _folder_text(folder: String, section: String, key: String) -> String:
	var data := ItemIcons.factorio_data_dir()
	if data == "":
		return ""
	for lang: String in [language, "en"]:
		var dir := data.path_join(folder).path_join("locale").path_join(lang)
		if not _folders.has(dir):
			var texts := {"": {}}
			for file in DirAccess.get_files_at(dir) if DirAccess.dir_exists_absolute(dir) else PackedStringArray():
				if file.ends_with(".cfg"):
					_parse(FileAccess.get_file_as_string(dir.path_join(file)), texts)
			_folders[dir] = texts
		var text := str((_folders[dir].get(section, {}) as Dictionary).get(key, ""))
		if text != "":
			return text.replace("\\n", "\n")
	return ""


## Factorio's __plural_for_parameter__N__{1=day|rest=days}__: the form whose condition the Nth
## parameter meets (a number or comma-separated numbers, "ends in N" with more numbers after it, or "rest").
static func _plurals(text: String, params: Array) -> String:
	if not text.contains("__plural_for_parameter"):
		return text
	for m in _plural_form.search_all(text):
		var n := int(m.get_string(1))
		var value := localise(params[n - 1]) if n >= 1 and n <= params.size() else ""
		var chosen := ""
		for option in m.get_string(2).split("|"):
			var eq := option.find("=")
			if eq < 0:
				continue
			var hit := false
			var ends := false
			for cond in option.substr(0, eq).split(","):
				cond = cond.strip_edges()
				ends = ends or cond.begins_with("ends in ")  # ("ends in 2,3,4": in any of them)
				if cond == "rest" or cond == value or (ends and value.ends_with(cond.trim_prefix("ends in "))):
					hit = true
			if hit:
				chosen = option.substr(eq + 1)
				break
		text = text.replace(m.get_string(0), chosen)
	return text


## Factorio's __CONTROL__name__ (the key bound to a control) as the control's name in brackets:
## which key the player bound lives in Factorio's own settings, not the locale.
static func _macros(text: String) -> String:
	if not text.contains("__CONTROL"):
		return text
	if _key_of.is_valid():
		text = text.replace("__CONTROL_MOVE__", str(_key_of.call("move")))
		for m in RegEx.create_from_string("__CONTROL(?:_[A-Z_]+)?__([a-z0-9\\-]+)__").search_all(text):
			var key := str(_key_of.call(m.get_string(1)))
			if key != "":
				text = text.replace(m.get_string(0), key)
	var re := RegEx.create_from_string("__CONTROL(?:_STYLE_BEGIN|_STYLE_END|_LEFT_CLICK|_RIGHT_CLICK|_MOVE)?__([^_]+(?:_[^_]+)*)__")
	for m in re.search_all(text):
		var control := m.get_string(1)
		var shown := _lookup("controls", control)
		text = text.replace(m.get_string(0), shown if shown != "" else control)
	return text


## The text of `key` in [section] ("" for the keys before a file's first section), its \n as line breaks; "" when no
## locale file has it. For a text with parameters: localise.
static func lookup(section: String, key: String) -> String:
	_load()
	return _lookup(section, key).replace("\\n", "\n")


static func _first(name: String, sections: Array) -> String:
	_load()
	for section in sections:
		var text := _lookup(section, name)
		if text != "":
			return text
	return _tidy(name)


## M4 (the map search): the names in `sections` ("recipe-name", "item-name"...) whose text in the player's
## language holds `needle` (lower case), each once, at most `limit`. None without an install's locale.
static func names_containing(sections: Array, needle: String, limit := 400) -> Array:
	_load()
	var out: Array = []
	if needle == "":
		return out
	var seen := {}
	for section in sections:
		var table: Dictionary = _sections.get(section, {})
		for key in table:
			if seen.has(key) or not _lookup(section, str(key)).to_lower().contains(needle):
				continue
			seen[key] = true
			out.append(str(key))
			if out.size() >= limit:
				return out
	for key: String in _own:  # and the things that carry a name of their own
		var name := key.get_slice("/", 1)
		if not seen.has(name) and sections.has(key.get_slice("/", 0) + "-name") and _own_name(key).to_lower().contains(needle):
			seen[name] = true
			out.append(name)
			if out.size() >= limit:
				break
	return out


## One of the game's own texts ("entity-status.full-output") in the player's language, as plain words (pictures and
## colours taken out); `fallback` without an install or when it has none. `params`: what its __1__, __2__... stand for.
static func words(key: String, fallback: String, params := []) -> String:
	var text := localise([key] + params)
	if text == "" or text.contains("Unknown key: "):
		return fallback
	if text.contains("["):
		text = RegEx.create_from_string("\\[/?[a-z-]+(=[^\\]]*)?\\]").sub(text, "", true)
		text = RegEx.create_from_string(" {2,}").sub(text, " ", true).strip_edges()
	return text


static func _lookup(section: String, key: String) -> String:
	var table: Dictionary = _sections.get(section, {})
	return _with_names(str(table.get(key, "")))


## References like __ITEM__iron-plate__ are replaced by that name.
static func _with_names(text: String) -> String:
	if text.contains("__"):
		for m in _reference.search_all(text):
			var kind := m.get_string(1).to_lower() + "-name"
			var other := str((_sections.get(kind, {}) as Dictionary).get(m.get_string(2), m.get_string(2)))
			text = text.replace(m.get_string(0), other)
	return text


static func _tidy(name: String) -> String:
	var words := name.replace("-", " ")
	return words.substr(0, 1).to_upper() + words.substr(1)


## The locale of core and the built-in mods, then each of the game's other mods' (the bridge's welcome names
## them; mod_files.gd reads them from their folders or zips) once they have been found: English first and
## the chosen language over it, as Factorio falls back to English. Read again when the mods change.
static func _load() -> void:
	var key := ModFiles.generation if ModFiles.is_ready() and not ModFiles.active_mods().is_empty() else -1
	if _loaded and (key == -1 or key == _mods_loaded):
		return
	if _loaded:
		_sections = {}
	_loaded = true
	_mods_loaded = key
	var data := ItemIcons.factorio_data_dir()
	if data != "":
		for lang in (["en", language] if language != "en" else ["en"]):
			for mod in ["core"] + ItemIcons.MODS:  # core: the colours, "20 minutes", "Unlocks the Rare quality."
				var dir := data.path_join(mod).path_join("locale").path_join(lang)
				if not DirAccess.dir_exists_absolute(dir):
					continue
				for file in DirAccess.get_files_at(dir):
					if file.ends_with(".cfg"):
						_parse(FileAccess.get_file_as_string(dir.path_join(file)))
	if key == -1:
		return
	# After the built-in mods, so a mod's own names for the game's things win, as in Factorio.
	var names: Array = ModFiles.active_mods().keys()
	names.sort()
	for mod: String in names:
		if mod in ItemIcons.MODS or mod == "core" or ModFiles.locate(mod).get("built_in", false):
			continue
		for lang in (["en", language] if language != "en" else ["en"]):
			for path in ModFiles.files_in(mod, "locale/" + lang):
				if path.ends_with(".cfg"):
					_parse(ModFiles.read(path).get_string_from_utf8())


## [section] headers, key=value lines, into `into`; those before the first header are in section "".
static func _parse(text: String, into := _sections) -> void:
	var section := ""
	if not into.has(""):
		into[""] = {}
	for raw in text.split("\n"):
		var line := raw.strip_edges()
		if line == "" or line.begins_with(";") or line.begins_with("#"):
			continue
		if line.begins_with("[") and line.ends_with("]"):
			section = line.substr(1, line.length() - 2)
			if not into.has(section):
				into[section] = {}
			continue
		var eq := line.find("=")
		if eq > 0:
			into[section][line.substr(0, eq)] = line.substr(eq + 1)
