extends RefCounted
## Factorio's exchange strings for blueprints, books and planners: a version character ("0"), then
## base64 of zlib-compressed JSON. Strings copied from the game or from websites decode here, and
## what this encodes imports in Factorio (LuaItemStack.import_stack, or the game's Import string).
##
## The JSON's top level names the kind: {"blueprint": {...}}, {"blueprint_book": {...}},
## {"deconstruction_planner": {...}} or {"upgrade_planner": {...}}. Records are kept decoded as
## these dictionaries (the library and the editors work on them) and encoded when they go to the
## game.

const UiCore := preload("res://scripts/ui/factorio/ui_core_native.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")

## The game's qualities' levels by name, from `quals` (planner_model.gd).
static var quality_levels := {}

## The JSON key of each kind -> the item that holds it.
const ITEMS := {
	"blueprint": "blueprint", "blueprint_book": "blueprint-book",
	"deconstruction_planner": "deconstruction-planner", "upgrade_planner": "upgrade-planner",
}


## The decoded record, or {} when the text isn't an exchange string.
static func decode(text: String) -> Dictionary:
	return UiCore.get_instance().bp_decode(text)


static func encode(record: Dictionary) -> String:
	# (not the native bp_encode: it leaves a vertical tab in the text as Godot writes it, which is no JSON)
	var json := SafeFile.valid_json(JSON.stringify(_plain(record)))
	return "0" + Marshalls.raw_to_base64(json.to_utf8_buffer().compress(FileAccess.COMPRESSION_DEFLATE))


static func _plain(v: Variant) -> Variant:
	return UiCore.get_instance().bp_plain(v)


## "blueprint", "blueprint_book", "deconstruction_planner", "upgrade_planner", or "".
static func kind(record: Dictionary) -> String:
	return UiCore.get_instance().bp_kind(record)


static func item_of(record: Dictionary) -> String:
	return UiCore.get_instance().bp_item_of(record)


## The record's body ({"item", "label", ...}).
static func body(record: Dictionary) -> Dictionary:
	return UiCore.get_instance().bp_body(record)


static func label(record: Dictionary) -> String:
	return str(body(record).get("label", ""))


## Factorio's name for an unlabelled one.
static func title(record: Dictionary) -> String:
	var l := label(record)
	return l if l != "" else "Untitled"


## The icons as [[type, name], ...] in their order (blueprints keep them on the body, planners in
## their settings).
static func icons(record: Dictionary) -> Array:
	return UiCore.get_instance().bp_icons(record)


static func set_icons(record: Dictionary, list: Array) -> void:
	UiCore.get_instance().bp_set_icons(record, list)


static func description(record: Dictionary) -> String:
	var b := body(record)
	if b.has("description"):
		return str(b["description"])
	var st: Variant = b.get("settings")
	return str((st as Dictionary).get("description", "")) if st is Dictionary else ""


static func set_description(record: Dictionary, text: String) -> void:
	var b := body(record)
	var holder: Dictionary = b
	if kind(record) in ["deconstruction_planner", "upgrade_planner"]:
		if not (b.get("settings") is Dictionary):
			b["settings"] = {}
		holder = b["settings"]
	if text == "":
		holder.erase("description")
	else:
		holder["description"] = text


## How many of each entity and tile a blueprint holds: [[name, count, "entity"|"tile"], ...], most
## first (Factorio's components list).
static func components(record: Dictionary) -> Array:
	return UiCore.get_instance().bp_components(record)


## Takes every entity (or tile) of that name out of the blueprint, as clicking it in Factorio's
## components list does. Wires and other references to the removed entities go with them.
static func remove_component(record: Dictionary, name: String, what: String) -> void:
	UiCore.get_instance().bp_remove_component(record, name, what)


static func _list(v: Variant) -> Array:
	var out: Array = []
	if v is Array:
		for x in v:
			if x is Dictionary:
				out.append(x)
	return out


## A book's pages in order: [[index (0-based), record], ...].
static func pages(record: Dictionary) -> Array:
	return UiCore.get_instance().bp_pages(record)


## Writes a book's pages back, numbered in order (Factorio's book keeps an index per page).
static func set_pages(record: Dictionary, list: Array) -> void:
	UiCore.get_instance().bp_set_pages(record, list)


## An empty record of a kind, stamped with a game version (Factorio's 64-bit version number from
## another string; 0 lets the game assume its own).
static func empty(k: String, version := 0) -> Dictionary:
	var b := {"item": ITEMS.get(k, "blueprint")}
	if version != 0:
		b["version"] = version
	if k == "deconstruction_planner" or k == "upgrade_planner":
		b["settings"] = {}
	return {k: b}


## Factorio's version number of a record (major << 48 | minor << 32 | patch << 16 | build), or 0.
static func version_of(record: Dictionary) -> int:
	return int(body(record).get("version", 0))


## An upgrade planner's mappings applied to a blueprint (a book: every page), as Factorio's
## "Upgrade items and entities in the blueprint" does: each entity mapped from -> to changes its
## name, and module requests of mapped items too. Returns how many changed.
static func upgrade(record: Dictionary, planner: Dictionary) -> int:
	var p := planner
	if not quality_levels.is_empty():
		p = planner.duplicate()
		p["zenith_quality_levels"] = quality_levels  # for the rules' ">" and "<" with a mod's qualities
	return UiCore.get_instance().bp_upgrade(record, p)
