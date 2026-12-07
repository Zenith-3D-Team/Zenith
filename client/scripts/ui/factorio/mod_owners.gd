extends RefCounted
## QOL E5: Factorio's mod owners line in tooltips, "Base mod › Space Age" in blue under the title:
## the mod that made the thing, then each mod that changed it, by the names the mods' locale gives
## them ([mod-name], else their info.json title). The bridge sends where each prototype comes from
## once with the handshake (`phist`, mod_owners.lua: prototypes.get_history); the base mod's own
## unchanged prototypes aren't listed and get no line (as far as could be told: not compared with
## Factorio's tooltips in a window).
##
## Behind Settings → Interface → Tooltips → "Show mod owners in tooltips" (Factorio's, on by default:
## a fresh config's captures show the line) and `--mod-owners=off` (no line, as before).

const Switches := preload("res://scripts/switches.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")

## Factorio's default_font_color.blue (core/prototypes/style.lua), the line's colour.
const COLOR := Color8(128, 206, 240)
## What Factorio writes between the mods.
const SEPARATOR := " › "
## The setting (settings.gd "interface").
const SETTING := "mod_owners"

## "kind/name" -> [created, changed...]: what `phist` listed (kinds item, entity, fluid, recipe,
## technology, tile).
static var owners := {}
static var _parts: Array = []
static var _titles := {}
## Tests set it (1 on, 0 off); -1 reads the switch and the setting.
static var enabled_override := -1


## `phist`: a part of the list; the first part starts it over, the last one takes it.
static func handle(msg: Dictionary) -> void:
	var part := int(msg.get("part", 1))
	if part == 1:
		_parts = []
	var l: Variant = msg.get("l")
	if l is Array:
		_parts.append_array(l)
	if part < int(msg.get("parts", 1)):
		return
	set_rows(_parts)
	_parts = []


## Replaces the list with `phist` rows ([created, [changed...], kind, [names...]]).
static func set_rows(rows: Array) -> void:
	owners = {}
	for row in rows:
		if not (row is Array and (row as Array).size() >= 4 and row[3] is Array):
			continue
		var chain: Array = [str(row[0])]
		if row[1] is Array:
			for m in row[1]:
				chain.append(str(m))
		for name in row[3]:
			owners["%s/%s" % [str(row[2]), str(name)]] = chain


static func enabled() -> bool:
	if enabled_override != -1:
		return enabled_override == 1
	if Switches.has("--mod-owners=off"):
		return false
	return bool(load("res://scripts/menu/settings.gd").get_value("interface", SETTING))


## The chain of mods for a thing ([] when it's the base mod's own or not known). An item slot may
## hold a fluid; an entity falls back to the item of its name.
static func chain_of(kind: String, name: String) -> Array:
	var tries: Array = [kind]
	if kind == "item":
		tries = ["item", "fluid"]
	elif kind == "entity":
		tries = ["entity", "item"]
	for k in tries:
		var key := "%s/%s" % [k, name]
		if owners.has(key):
			return owners[key]
	return []


## "Base mod › Space Age", or "" (off, or nothing to say).
static func text(kind: String, name: String) -> String:
	if name == "" or owners.is_empty() or not enabled():
		return ""
	var chain := chain_of(kind, name)
	if chain.is_empty():
		return ""
	var names: PackedStringArray = []
	for m in chain:
		names.append(title_of(str(m)))
	return SEPARATOR.join(names)


## Kit.tooltip lines with the mod owners' line put first (the same array when there is none).
static func lead(kind: String, name: String, lines: Array) -> Array:
	var t := text(kind, name)
	if t == "":
		return lines
	var out: Array = [[t, "", COLOR]]
	out.append_array(lines)
	return out


## A mod's name as Factorio shows it: its locale's [mod-name], else its info.json title, else the
## internal name.
static func title_of(mod: String) -> String:
	if _titles.has(mod):
		return _titles[mod]
	var t := LocaleNames.localise(["?", ["mod-name." + mod]])
	if t == "":
		t = _info_title(mod)
	if t == "":
		t = mod
	_titles[mod] = t
	return t


static func _info_title(mod: String) -> String:
	var path := mod + "/info.json"
	if not ModFiles.exists(path):
		return ""
	var parsed: Variant = JSON.parse_string(ModFiles.read(path).get_string_from_utf8())
	if parsed is Dictionary:
		return str((parsed as Dictionary).get("title", ""))
	return ""
