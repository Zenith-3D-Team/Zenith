extends RefCounted
## Factorio's utility sounds (the `utility-sounds` prototype, "default"): the engine's own sounds for the
## player's actions (copy/paste settings, cannot build, pipette, clear cursor, GUI clicks...), read from
## the player's install at run time (`core/prototypes/utility-sounds.lua`), in both forms that file uses:
## keys of the prototype table (`name = {filename = ..., volume = ...}`, `name = sound_variations(...)`)
## and the file's own helper calls (`add_utility_sound("name", "__core__/sound/x.ogg", volume, priority)`,
## whose aggregation is the helper's own body's). Nothing of Factorio's is kept in the repo: only the
## names the code asks for, and each name's sound category from the prototype docs (CATEGORIES).
##
## Sfx.play_utility(name, pos) plays one: gui-effect ones on the UI bus, the rest positional on their
## category's bus, with the table's volume and aggregation. A name may be written with `-` or `_`
## ("entity-settings-pasted" = "entity_settings_pasted"), so the bridge's `ui_sfx` names work as they are.

const SoundBank := preload("res://scripts/fx/sound_bank.gd")

const FILE := "core/prototypes/utility-sounds.lua"
## Every name not listed here is a "game-effect" (UtilitySounds in the prototype docs, each property's
## "Sound category").
const CATEGORIES := {
	"alert": ["alert_destroyed", "alert_expansion_base_built"],
	"walking": ["default_driving_sound", "default_landing_steps", "heat_pipe_walking_sound", "metal_walking_sound"],
	"enemy": ["segment_dying_sound"],
	"gui-effect": ["achievement_unlocked", "adjust_blueprint_snapping", "armor_insert", "armor_remove",
		"blueprint_preview_build", "blueprint_preview_mine", "cannot_build", "change_quality", "clear_cursor", "confirm",
		"console_message", "console_platform_created", "console_platform_destroyed", "console_player_changed_logistic_group",
		"console_player_died", "console_player_joined", "console_player_left", "console_player_paused_game",
		"console_player_research", "console_player_respawned", "console_player_resumed_game", "crafting_finished",
		"cycle_blueprint_book", "entity_settings_copied", "entity_settings_pasted", "game_lost", "game_won", "gui_click",
		"gui_switch", "gui_tab", "gui_toggle", "inventory_click", "inventory_move", "item_deleted", "item_spawned",
		"list_box_click", "machine_gui_close", "machine_gui_open", "new_objective", "paste_activated", "rail_plan_start",
		"research_completed", "scenario_message", "smart_pipette", "switch_gun", "toggle_show_entity_info",
		"tutorial_notice", "undo"],
}
## Zenith's bus (fx_settings.gd BUSES) for each category.
const BUSES := {"gui-effect": "UI", "alert": "Alerts", "walking": "Walking", "enemy": "Enemies", "game-effect": "Effects"}
## What the file's helpers set when their body can't be read: {max_count = 3, remove = true}.
const HELPER_MAX_COUNT := 3

static var _defs := {}  # name -> SoundBank.SoundDef (files present only)
static var _loaded_from := "\u0001"  # the data folder read ("" none), so a changed install is read again
static var _category := {}  # name -> category, from CATEGORIES

static var _CALL := RegEx.create_from_string(
	"(?m)^\\s*(add_utility_sound[a-z_]*)\\(\\s*\"([a-z_0-9]+)\"\\s*,\\s*\"__([a-z0-9-]+)__/([^\"]+\\.(?:ogg|wav))\"\\s*(?:,\\s*([0-9.]+|nil))?(?:\\s*,\\s*([0-9]+|nil))?")
static var _TYPE := RegEx.create_from_string("type\\s*=\\s*\"utility-sounds\"")
static var _VAR_KEY := RegEx.create_from_string("(?m)^\\s*([a-z_0-9]+)\\s*=\\s*sound_variations")


## "entity-settings-pasted" -> "entity_settings_pasted".
static func key(name: String) -> String:
	return name.strip_edges().replace("-", "_")


## The sound of `name` (files, volumes, aggregation), null when the install has none (or its files are missing).
static func def(name: String) -> SoundBank.SoundDef:
	_ensure()
	return _defs.get(key(name))


static func has(name: String) -> bool:
	return def(name) != null


## Every name found, sorted.
static func names() -> PackedStringArray:
	_ensure()
	var out := PackedStringArray(_defs.keys())
	out.sort()
	return out


## Its sound category: "gui-effect", "game-effect", "alert", "walking" or "enemy".
static func category(name: String) -> String:
	if _category.is_empty():
		for c: String in CATEGORIES:
			for n: String in CATEGORIES[c]:
				_category[n] = c
	return str(_category.get(key(name), "game-effect"))


## Zenith's bus for it ("UI", "Effects", "Alerts"...).
static func bus(name: String) -> String:
	return str(BUSES[category(name)])


## Not positional: GUI and alert sounds (Factorio plays them for the player, not at a place).
static func flat(name: String) -> bool:
	var c := category(name)
	return c == "gui-effect" or c == "alert"


## Read again on the next ask (a test's install, or the install found after all).
static func reset() -> void:
	_defs.clear()
	_loaded_from = "\u0001"


static func _ensure() -> void:
	var dir := SoundBank.data_dir()
	if dir == _loaded_from:
		return
	_loaded_from = dir
	_defs.clear()
	if dir == "":
		return
	var path := dir.path_join(FILE)
	if not FileAccess.file_exists(path):
		return
	var parsed := parse(FileAccess.get_file_as_string(path))
	for n: String in parsed:
		var d: SoundBank.SoundDef = parsed[n]
		SoundBank._keep_present(d)
		if not d.files.is_empty():
			_defs[n] = d


## The file's text -> name -> SoundDef (every file it names, present or not). Also used by the tests.
static func parse(text: String) -> Dictionary:
	var out := {}
	var lt := SoundBank.LuaText.new(text, FILE)
	# The prototype table's own keys.
	var t := _TYPE.search(text)
	if t != null:
		var open := lt.enclosing(t.get_start())
		if open >= 0:
			for child: Array in lt.children(open):
				var n := str(child[1])
				if n == "":
					continue
				var d := _from_table(lt, int(child[0]))
				if d != null:
					out[n] = d
			# `name = sound_variations(...)`: a call, not a table.
			var own := lt.top_level(open)
			for m in _VAR_KEY.search_all(own):
				var v := SoundBank._VARS.search(own, m.get_start())
				if v != null:
					var d := SoundBank._parse_variations_call(v)
					if not d.files.is_empty():
						out[m.get_string(1)] = d
	# The helpers' calls, with each helper's aggregation from its body.
	var helpers := {}
	for m in _CALL.search_all(text):
		var helper := m.get_string(1)
		if not helpers.has(helper):
			helpers[helper] = _helper_aggregation(text, helper)
		var d := SoundBank.SoundDef.single("%s/%s" % [m.get_string(3), m.get_string(4)], 1.0)
		var vol := m.get_string(5)
		if vol != "" and vol != "nil":
			d.min_volumes[0] = float(vol)
			d.max_volumes[0] = float(vol)
		var pri := m.get_string(6)
		if pri != "" and pri != "nil":
			d.priority = int(pri)
		var agg: Dictionary = helpers[helper]
		d.max_count = int(agg["max_count"])
		d.remove = bool(agg["remove"])
		d.count_already_playing = bool(agg["count_already_playing"])
		d.progress_threshold = float(agg["progress_threshold"])
		d.volume_reduction_rate = float(agg["volume_reduction_rate"])
		out[m.get_string(2)] = d
	# One definition, one aggregation: two names on one file (paste_activated, entity_settings_pasted)
	# are counted apart, as Factorio counts each sound.
	for n: String in out:
		(out[n] as SoundBank.SoundDef).key = "utility:" + n
	return out


## A table entry: a Sound, or an InterruptibleSound's `sound`.
static func _from_table(lt, open: int) -> SoundBank.SoundDef:
	var d: SoundBank.SoundDef = SoundBank._parse_sound(lt, open)
	if d.files.is_empty():
		for child: Array in lt.children(open):
			if child[1] == "sound":
				d = SoundBank._parse_sound(lt, int(child[0]))
				break
	return d if not d.files.is_empty() else null


## The aggregation a helper (`local function add_utility_sound(...) ... end`) gives its sounds.
static func _helper_aggregation(text: String, helper: String) -> Dictionary:
	var out := {"max_count": HELPER_MAX_COUNT, "remove": true, "count_already_playing": false,
		"progress_threshold": 1.0, "volume_reduction_rate": 2.0}
	var at := text.find("function %s(" % helper)
	if at < 0:
		return out
	var end := text.find("\nend", at)
	var body := text.substr(at, (end if end > at else text.length()) - at)
	var agg := SoundBank._AGG.search(body)
	if agg == null:
		out["max_count"] = 0
		return out
	var a := agg.get_string(1)
	out["max_count"] = int(SoundBank._num(a, "max_count", 0.0))
	out["remove"] = a.contains("remove = true")
	out["count_already_playing"] = a.contains("count_already_playing = true")
	out["progress_threshold"] = SoundBank._num(a, "progress_threshold", 1.0)
	out["volume_reduction_rate"] = SoundBank._num(a, "volume_reduction_rate", 2.0)
	return out
