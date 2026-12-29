extends RefCounted
## Mods' own shortcut buttons and hotkeys as the bridge lists them (`mshort`, `mshst`: mod_shortcuts.lua),
## for the shortcut bar (shortcut_bar.gd) and Settings > Controls (controls_info.gd).
##
## No script can press a mod's shortcut or hotkey for it. The buttons whose action Factorio does itself
## (a new blueprint, Alt-mode...) do Zenith's own; every other says to use it in Factorio.
## `--mod-shortcuts=off`: neither is shown.

const Switches := preload("res://scripts/switches.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Wire := preload("res://scripts/util/wire.gd")
const FactorioKeys := preload("res://scripts/player/factorio_keys.gd")
const Controls := preload("res://scripts/player/controls.gd")

const USE_IN_FACTORIO := "Use in Factorio (Ctrl+F9)"
## A ShortcutPrototype's `action` -> Zenith's button for it (shortcut_bar.gd SHORTCUTS).
const ACTIONS := {
	"toggle-alt-mode": "alt", "undo": "undo", "redo": "redo", "paste": "paste", "import-string": "import",
	"toggle-personal-roboport": "roboport", "toggle-equipment-movement-bonus": "exoskeleton",
}
## The item a `spawn-item` one gives -> Zenith's button that gives it. A mod's own tool can't be held yet.
const ITEMS := {
	"blueprint": "blueprint", "blueprint-book": "book", "deconstruction-planner": "decon", "upgrade-planner": "upgrade",
	"copy-paste-tool": "copy", "cut-paste-tool": "cut", "copper-wire": "copper-wire", "green-wire": "green-wire",
	"red-wire": "red-wire", "artillery-targeting-remote": "artillery", "discharge-defense-remote": "discharge",
	"spidertron-remote": "spidertron",
}

static var enabled := Switches.on("--mod-shortcuts")
## [{name, item, tech, toggles, title, control, does (Zenith's button, "" none)}], in Factorio's order.
static var shortcuts: Array = []
## [{name, keys, linked, title}], a mod's together.
static var hotkeys: Array = []
## name -> [available, switched on]; none without a real player.
static var states := {}
static var _s: Array = []
static var _hk: Array = []


## A new game's welcome: what the last one had is gone (an older bridge sends no list).
static func clear() -> void:
	shortcuts = []
	hotkeys = []
	states = {}


## `mshort` and `mshst`. True when what is shown may have changed.
static func handle(msg: Dictionary) -> bool:
	if not enabled:
		return false
	if str(msg.get("t", "")) == "mshst":
		states = {}
		for r in Wire.array(msg.get("l")):
			if r is Array and (r as Array).size() >= 3:
				states[str(r[0])] = [int(r[1]) == 1, int(r[2]) == 1]
		return true
	if int(msg.get("part", 1)) == 1:
		_s = []
		_hk = []
	_s.append_array(Wire.array(msg.get("s")))
	_hk.append_array(Wire.array(msg.get("hk")))
	if int(msg.get("part", 1)) < int(msg.get("parts", 1)):
		return false
	shortcuts = []
	for r in _s:
		if r is Array and (r as Array).size() >= 7:
			var action := str(r[1])
			shortcuts.append({"name": str(r[0]), "item": str(r[2]), "tech": str(r[3]), "toggles": int(r[4]) == 1,
				"title": r[5], "control": str(r[6]), "does": str(ITEMS.get(str(r[2]), "") if action == "spawn-item" else ACTIONS.get(action, ""))})
	hotkeys = []
	for r in _hk:
		if r is Array and (r as Array).size() >= 4:
			hotkeys.append({"name": str(r[0]), "keys": str(r[1]), "linked": str(r[2]), "title": r[3]})
	_s = []
	_hk = []
	return true


## A LocalisedString in the player's language, else the prototype's name.
static func title_of(title: Variant, name: String) -> String:
	var text := LocaleNames.localise(title)
	return name if text == "" or text.begins_with("Unknown key") else text


## The key a shortcut's tooltip names: Zenith's for one of Factorio's controls, a mod's hotkey's default. "" for none.
static func key_of(control: String) -> String:
	for h: Dictionary in hotkeys:
		if h["name"] == control:
			if h["linked"] != "":
				control = h["linked"]
				break
			return FactorioKeys.value_label(h["keys"]) if h["keys"] != "" else ""
	return Controls.keys_text(str(FactorioKeys.ACTIONS[control])) if FactorioKeys.ACTIONS.has(control) else ""


## A shortcut's tooltip: its name and key, its description, and what to do where Zenith can't press it.
static func tooltip(s: Dictionary) -> String:
	var key := key_of(s["control"])
	var lines := [title_of(s["title"], s["name"]) + (" (%s)" % key if key != "" else "")]
	var about := LocaleNames.lookup("shortcut-description", s["name"])
	if about != "":
		lines.append(about)
	if s["does"] == "":
		lines.append(USE_IN_FACTORIO)
	return "\n".join(lines)


## The hotkeys for Settings > Controls: [name, default keys]. One linked to a Factorio control isn't
## listed: it fires with that control's key, and Factorio leaves it out too.
static func rows() -> Array:
	var out: Array = []
	for h: Dictionary in hotkeys:
		if h["linked"] == "":
			out.append([title_of(h["title"], h["name"]), FactorioKeys.value_label(h["keys"])])
	return out
