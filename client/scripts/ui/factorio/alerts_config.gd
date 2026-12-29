extends "res://scripts/ui/factorio/global_window.gd"
## Factorio's "Alerts configuration": a table of every kind of alert (Icon, Name, Muted, Disabled,
## Latest), sorted by clicking a column's header (again: the other way). Disabled kinds leave the
## alert bar and the icons over entities (alerts.gd's hidden_kinds); muted ones make no alert sound
## (alerts.gd's muted_kinds: Factorio's beep for something destroyed and for a turret out of
## ammunition). Latest is how long since the client last saw that alert. Both choices are kept in
## settings.cfg [alerts].
##
## The bridge's character has no player, so these are the client's own settings, not
## LuaPlayer.mute_alert / disable_alert.

const Alerts := preload("res://scripts/ui/factorio/alerts.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")

## Factorio's alert types in its order: [Factorio's name, picture, the alerts.gd kind it covers ("" none)]. The name is
## what the settings keep; shown is the player's Factorio's (shown_name()).
const TYPES := [
	["Entity destroyed", "destroyed-icon.png", "destroyed"],
	["Entity being damaged", "danger-icon.png", "attack"],
	["Not enough construction robots", "not-enough-construction-robots-icon.png", "no_robots"],
	["Missing material for construction", "no-building-material-icon.png", "no_material"],
	["Missing repair packs", "not-enough-repair-packs-icon.png", "no_repair"],
	["Space platform cannot place tiles", "no-building-material-icon.png", "platform_tiles"],
	["Turret out of ammunition", "ammo-icon-red.png", "no_ammo"],
	["Turret engaged with the enemy", "warning-icon.png", "fire"],
	["Custom alert", "warning-icon.png", "custom"],
	["Not enough logistic network storage", "no-storage-space-icon.png", "no_storage"],
	["Train out of fuel", "fuel-icon-red.png", "train_fuel"],
	["Train cannot find path", "no-path-icon.png", "train_path"],
	["Not enough platform hub storage", "no-platform-storage-space-icon.png", "platform_storage"],
	["Asteroid collector blocked", "asteroid-collector-path-blocked-icon.png", "collector"],
	["Unclaimed items waiting", "unclaimed-cargo-icon.png", "unclaimed"],
	["Not enough empty roboport robot slots", "no-roboport-storage-space-icon.png", "no_roboport_storage"],
	["Pipeline overextended", "fluid-icon-red.png", "pipeline"],
	["Fluids mixed", "fluid-icon-red.png", "fluid_mixing"],
	["Enemy expansion base detected", "biter-base-icon.png", "expansion"],
]
## The game's alert type names (defines.alert_type), in TYPES' order: what `/alerts` takes.
const KEYS := ["entity_destroyed", "entity_under_attack", "not_enough_construction_robots", "no_material_for_construction",
	"not_enough_repair_packs", "platform_tile_building_blocked", "turret_out_of_ammo", "turret_fire", "custom", "no_storage",
	"train_out_of_fuel", "train_no_path", "no_platform_storage", "collector_path_blocked", "unclaimed_cargo",
	"no_roboport_storage", "pipeline_overextended", "fluid_mixing", "expansion_base_built"]
const COLUMNS := ["Icon", "Name", "Muted", "Disabled", "Latest"]
const WIDTHS := [40, 260, 56, 64, 72]

## The alert bar (alerts.gd), set by factorio_ui.gd.
var alerts: Node = null
## Column sorted by and which way.
var sort_by := "Icon"
var ascending := true

var _table := GridContainer.new()


func _ready() -> void:
	_init_frame(LocaleNames.words("alerts-config-gui.title", "Alerts configuration"), false)
	var deep: Array = Kit.deep_scroll(Kit.pxv(520, 28 * TYPES.size() + 32))
	body.add_child(deep[0])
	_table.columns = COLUMNS.size()
	_table.add_theme_constant_override("h_separation", 0)
	_table.add_theme_constant_override("v_separation", 0)
	(deep[1] as ScrollContainer).add_child(_table)


## The name of TYPES' row `i` as the player's Factorio has it.
static func shown_name(i: int) -> String:
	return LocaleNames.words("alerts-config-gui.name-" + str(KEYS[i]), str(TYPES[i][0]))


## The kinds the player switched off or muted (Factorio's names).
static func disabled() -> Array:
	var v = Settings.get_value("alerts", "disabled")
	return v if v is Array else []


static func muted() -> Array:
	var v = Settings.get_value("alerts", "muted")
	return v if v is Array else []


## Applies the saved choices to the alert bar.
func apply() -> void:
	if alerts == null:
		return
	alerts.mute_store = _on_alert_mute_toggled
	alerts.muteable_kinds = muteable_kinds()
	var hidden: Array = Alerts.HIDDEN_BY_DEFAULT.duplicate()
	var silent: Array = []
	for t in TYPES:
		if disabled().has(t[0]) and str(t[2]) != "":
			hidden.append(str(t[2]))
		if muted().has(t[0]) and str(t[2]) != "":
			silent.append(str(t[2]))
	alerts.hidden_kinds = hidden
	alerts.muted_kinds = silent
	if alerts.has_method("refresh_muted"):
		alerts.refresh_muted()
	# A kind switched off or on leaves or comes back now, not at the next `al`.
	if alerts.has_method("_refresh"):
		alerts.call("_refresh")


## The alerts.gd kinds that have a row here (what the bar's right-click may mute).
static func muteable_kinds() -> Array:
	var out: Array = []
	for t in TYPES:
		if str(t[2]) != "":
			out.append(str(t[2]))
	return out


## Saves a right-click mute from the bar; set_flag's apply() then sets the bar's `muted_kinds`.
func _on_alert_mute_toggled(kind: String, on: bool) -> void:
	for t in TYPES:
		if str(t[2]) == kind:
			var name := str(t[0])
			if muted().has(name) != on:
				set_flag(name, "muted", on)
			return


## `/alerts <enable | disable | mute | unmute> <alert>` (core locale: alert-muted, alert-already-muted ...,
## available-alerts): the same choices as the table's boxes. The answer, "" never.
func command(action: String, alert: String) -> String:
	var which := "disabled" if action in ["enable", "disable"] else "muted"
	var turn_on := action in ["disable", "mute"]
	var i := KEYS.find(alert)
	if i < 0 or not action in ["enable", "disable", "mute", "unmute"]:
		return "Available alerts: %s." % ", ".join(PackedStringArray(KEYS))
	var name: String = TYPES[i][0]
	var now: bool = (disabled() if which == "disabled" else muted()).has(name)
	var done: String = {"mute": "muted", "unmute": "unmuted", "disable": "disabled", "enable": "enabled"}[action]
	if now == turn_on:
		return "Alert type %s is already %s." % [alert, "muted" if action == "mute" else "disabled"] if turn_on 			else "Alert type %s isn't %s." % [alert, "muted" if action == "unmute" else "disabled"]
	set_flag(name, which, turn_on)
	return "Alert type %s has been %s." % [alert, done]


func set_flag(name: String, which: String, on: bool) -> void:
	var list: Array = (disabled() if which == "disabled" else muted()).duplicate()
	list.erase(name)
	if on:
		list.append(name)
	Settings.set_value("alerts", which, list)
	apply()
	rebuild()


func sort(column: String) -> void:
	ascending = not ascending if sort_by == column else true
	sort_by = column
	rebuild()


## Seconds since the client last saw that kind, or -1.
func _age(t: Array) -> float:
	if alerts == null or str(t[2]) == "":
		return -1.0
	var seen: Dictionary = alerts.get("last_seen") if alerts.get("last_seen") is Dictionary else {}
	if not seen.has(str(t[2])):
		return -1.0
	return (Time.get_ticks_msec() - int(seen[str(t[2])])) / 1000.0


static func age_text(s: float) -> String:
	if s < 0.0:
		return LocaleNames.words("alerts-config-gui.time-never", "never")
	var long := "%.1f s" % s if s < 60.0 else ("%d m" % int(s / 60.0) if s < 3600.0 else "%d h" % int(s / 3600.0))
	return LocaleNames.words("alerts-config-gui.time-ago", long + " ago", [long])


func rows() -> Array:
	var out: Array = []
	for i in TYPES.size():
		out.append([i, TYPES[i]])
	var key := func(r: Array):
		var t: Array = r[1]
		match sort_by:
			"Name":
				return shown_name(int(r[0]))
			"Muted":
				return 1 if muted().has(t[0]) else 0
			"Disabled":
				return 1 if disabled().has(t[0]) else 0
			"Latest":
				var a := _age(t)
				return a if a >= 0.0 else 1e12
		return int(r[0])
	out.sort_custom(func(a: Array, b: Array) -> bool:
		var ka = key.call(a)
		var kb = key.call(b)
		if ka == kb:
			return int(a[0]) < int(b[0])
		return ka < kb if ascending else ka > kb)
	return out


func rebuild() -> void:
	clear(_table)
	for i in COLUMNS.size():
		var h := Button.new()
		var c: String = COLUMNS[i]
		h.name = "Sort" + c
		var head: String = LocaleNames.words("alerts-config-gui.column-" + ("time" if c == "Latest" else c.to_lower()), c)
		h.text = ("▲ " if ascending else "▼ ") + head if c == sort_by else head
		h.flat = true
		h.alignment = HORIZONTAL_ALIGNMENT_LEFT
		h.focus_mode = Control.FOCUS_NONE
		h.custom_minimum_size = Kit.pxv(WIDTHS[i], 24)
		h.add_theme_font_override("font", Kit.font("bold"))
		h.add_theme_color_override("font_color", Kit.CAPTION)
		h.add_theme_color_override("font_hover_color", Kit.ORANGE)
		h.pressed.connect(func() -> void: sort(c))
		_table.add_child(h)
	for r in rows():
		var t: Array = r[1]
		var name: String = t[0]
		var icon := TextureRect.new()
		icon.texture = GuiAssets.core_sprite("icons/alerts/" + str(t[1]))
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.custom_minimum_size = Kit.pxv(WIDTHS[0], 28)
		_table.add_child(icon)
		var l := Kit.label(shown_name(int(r[0])))
		l.custom_minimum_size.x = Kit.px(WIDTHS[1])
		l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_table.add_child(l)
		for which in ["muted", "disabled"]:
			var box := MenuKit.checkbox("", (muted() if which == "muted" else disabled()).has(name))
			box.name = "%s_%s" % [which, name]
			box.custom_minimum_size.x = Kit.px(WIDTHS[2 if which == "muted" else 3])
			box.toggled.connect(func(on: bool) -> void: set_flag.call_deferred(name, which, on))
			_table.add_child(box)
		var age := Kit.label(age_text(_age(t)))
		age.custom_minimum_size.x = Kit.px(WIDTHS[4])
		age.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		age.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_table.add_child(age)
