extends HBoxContainer
## Factorio's alert bar (bottom right, over the shortcut bar): one button per kind of alert with
## Factorio's alert picture (core/graphics/icons/alerts) and how many there are; its tooltip says
## what is wrong in Factorio's words and lists the entities by kind. Clicking one opens Factorio 2.0's
## "Alert overview" (alert_overview.gd, after FFF-400), which lists the alerts by planet; a click there looks at them.
## `--alert-click=old`: a click looks at the kind's entities in remote view, one after another, as before.
## alert_icons.gd puts the same pictures over the entities in the world.
##
## A programmable speaker's alert (`custom`) has a button of its own for each icon and message, with that icon, and is on
## the maps only when the speaker says so ("Show icon on map").
##
## The alerts come from the mod (`al`, alerts.lua: LuaPlayer.get_alerts needs a player, so the mod
## works them out for the force). With an older mod that doesn't send them, the client's own
## guesses stand in: machines without power (`pw`) and damaged buildings (`hp`).

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const RealTime := preload("res://scripts/util/real_time.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const AlertIcons := preload("res://scripts/ui/factorio/alert_icons.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const Switches := preload("res://scripts/switches.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")

## Look at a position (tiles) in remote view.
signal show_at(at: Vector2)
## Something to say in the HUD's message line.
signal say(text: String)
## An alert on another surface: look at it on that surface's map (the 3D world is the character's).
signal show_on_surface(at: Vector2, si: int)
## What the bar shows changed (the minimap and the map view draw its alerts again).
signal shown_changed
## The alerts came again (the overview lists them again if they changed).
signal updated
## A button was clicked: Factorio's Alert overview.
signal overview_requested
## The mouse came onto an alert button, left it, or its entries changed: the entries now, [] for none.
signal hover_changed(entries: Array)
## An alert kind was muted or unmuted directly on the bar (kind, muted).

const REFRESH := 0.5
## Kinds the bar leaves out unless `hidden_kinds` is changed. Factorio has no "output full" alert,
## and on a big base it fires for hundreds of machines; the mod still sends it.
const HIDDEN_BY_DEFAULT := ["output_full"]
## Entity statuses Factorio draws only as an icon over the entity, never in its alert list (H5: the bar
## listed them, so the client showed alerts the game didn't): icons yes, bar no.
const STATUS_ONLY := ["no_power", "unplugged", "low_power", "no_fuel", "depleted", "no_network", "train_dest_full"]
## Types whose damage isn't the player's alert: enemies and nature.
const NOT_OURS := ["unit-spawner", "turret", "tree", "simple-entity", "resource", "cliff", "fish", "plant"]
## kind -> [picture, title, what Factorio's tooltip says (%d: how many; one or several)]. The words count without an
## install, and for the kinds not in WORDS.
const KINDS := {
	"destroyed": ["destroyed-icon.png", "Entity destroyed", ["%d entity is destroyed.", "%d entities are destroyed."]],
	"attack": ["danger-icon.png", "Entity under attack", ["%d entity is being damaged.", "%d entities are being damaged."]],
	"fire": ["warning-icon.png", "Turret fire", ["%d turret is engaged with the enemy.", "%d turrets are engaged with the enemy."]],
	"no_ammo": ["ammo-icon-red.png", "Turret out of ammo", ["%d turret just ran out of ammunition.", "%d turrets just ran out of ammunition."]],
	# A programmable speaker's; its buttons are CUSTOM + its icon and message (see _split_custom).
	"custom": ["warning-icon.png", "Custom alert", ["%d custom alert.", "%d custom alerts."]],
	"no_material": ["no-building-material-icon.png", "No material for construction",
		["%d entity is missing the material for construction.", "%d entities are missing the material for construction."]],
	"no_robots": ["not-enough-construction-robots-icon.png", "Not enough construction robots",
		["%d entity is missing construction robots.", "%d entities are missing construction robots."]],
	"no_repair": ["not-enough-repair-packs-icon.png", "Not enough repair packs",
		["%d entity is missing repair packs.", "%d entities are missing repair packs."]],
	"no_storage": ["no-storage-space-icon.png", "Not enough logistic storage space",
		["Not enough logistic storage space available.", "%d logistic networks are out of storage space."]],
	"train_fuel": ["fuel-icon-red.png", "Train out of fuel", ["Train out of fuel.", "%d trains out of fuel."]],
	"train_path": ["no-path-icon.png", "Train has no path", ["Train cannot find path to destination.", "%d trains cannot find a path to their destination."]],
	"train_dest_full": ["destination-full-icon.png", "Destination full", ["Train destination is full.", "%d trains have full destinations."]],
	"platform_path": ["no-path-icon.png", "Platform has no path", ["Space platform cannot find a path.", "%d space platforms cannot find a path."]],
	"platform_storage": ["no-platform-storage-space-icon.png", "Platform hub full",
		["Not enough platform hub storage space available.", "%d platform hubs are out of storage space."]],
	"collector": ["asteroid-collector-path-blocked-icon.png", "Asteroid collector blocked",
		["%d asteroid collector can't collect.", "%d asteroid collectors can't collect."]],
	"no_roboport_storage": ["no-roboport-storage-space-icon.png", "Not enough roboport storage",
		["Not enough empty roboport robot slots.", "%d logistic networks don't have enough empty roboport robot slots."]],
	"launch": ["destination-full-icon.png", "Rocket can't launch", ["%d rocket silo can't launch.", "%d rocket silos can't launch."]],
	# L11: Factorio's pipeline_disabled_icon and its alert's words ("Pipeline has been overextended.").
	"pipeline": ["fluid-icon-red.png", "Pipeline overextended", ["Pipeline has been overextended.", "%d pipelines have been overextended."]],
	"expansion": ["biter-base-icon.png", "Enemy expansion base detected",
		["Enemy expansion base detected.", "%d enemy expansion bases detected."]],
	"unclaimed": ["unclaimed-cargo-icon.png", "Unclaimed items waiting", ["Unclaimed items waiting.", "%d unclaimed items waiting."]],
	"platform_tiles": ["no-building-material-icon.png", "Space platform cannot place tiles",
		["Space platform cannot place tiles.", "%d space platforms cannot place tiles."]],
	"fluid_mixing": ["fluid-icon-red.png", "Fluids mixed", ["Fluids mixed.", "%d places with fluids mixed."]],
	"no_power": ["electricity-icon-red.png", "No power", ["%d entity has no power.", "%d entities have no power."]],
	"unplugged": ["electricity-icon-unplugged.png", "Not connected to power", ["%d entity isn't connected to an electric network.",
		"%d entities aren't connected to an electric network."]],
	"low_power": ["electricity-icon-red.png", "Low power", ["%d entity has low power.", "%d entities have low power."]],
	"no_fuel": ["fuel-icon-red.png", "No fuel", ["%d entity is out of fuel.", "%d entities are out of fuel."]],
	"output_full": ["destination-full-icon.png", "Output full", ["%d entity has its output full.", "%d entities have their output full."]],
	"depleted": ["resources-depleted-icon.png", "No minable resources", ["%d mining drill has nothing left to mine.",
		"%d mining drills have nothing left to mine."]],
	# The client's own, for an older mod:
	"damaged": ["danger-icon.png", "Damaged", ["%d entity is damaged.", "%d entities are damaged."]],
}
## kind -> its texts in the player's Factorio: [its name in [alerts-config-gui] after "name-", its sentence in [gui-alert-tooltip]].
const WORDS := {
	"destroyed": ["entity_destroyed", "destroyed"], "attack": ["entity_under_attack", "attack"], "fire": ["turret_fire", "turret-fire"],
	"no_ammo": ["turret_out_of_ammo", "turret-out-of-ammo"], "custom": ["custom", "custom-alert"],
	"no_material": ["no_material_for_construction", "no-material-for-construction"],
	"no_robots": ["not_enough_construction_robots", "not-enough-construction-robots"],
	"no_repair": ["not_enough_repair_packs", "not-enough-repair-packs"], "no_storage": ["no_storage", "no-storage"],
	"train_fuel": ["train_out_of_fuel", "train-out-of-fuel"], "train_path": ["train_no_path", "train-no-path"],
	"platform_storage": ["no_platform_storage", "no-platform-storage"], "collector": ["collector_path_blocked", "collector-path-blocked"],
	"no_roboport_storage": ["no_roboport_storage", "no-roboport-storage"], "pipeline": ["pipeline_overextended", "pipeline-overextended"],
	"expansion": ["expansion_base_built", "expansion-base-built"],
	"unclaimed": ["unclaimed_cargo", "unclaimed-cargo"],
	"platform_tiles": ["platform_tile_building_blocked", "platform-tile-building-blocked"],
	"fluid_mixing": ["fluid_mixing", "fluid-mixing"],
}

## A button whose tooltip is Factorio's (title, lines) from its "tip" meta. It draws its alert picture
## itself, square and at half its 64 pixels (the mipmap that is exactly that size, so it stays crisp),
## and how many there are in the bottom-right corner in the slots' count font, as Factorio's alert
## buttons do; Godot's own icon and text sat on top of each other in the middle.
class AlertButton extends Button:
	const K := preload("res://scripts/ui/factorio/kit.gd")
	## The picture's side: Factorio's 64-pixel alert pictures at half size.
	const ICON := 32

	var picture: Texture2D = null
	var count := 0
	var muted := false
	## A quality's icon in the bottom-left corner, as on a slot (a speaker's alert), or null.
	var quality: Texture2D = null

	func _make_custom_tooltip(_for_text: String) -> Object:
		var tip = get_meta("tip", null)
		if tip is Array and tip.size() == 2:
			return K.tooltip(str(tip[0]), tip[1])
		return null

	func _draw() -> void:
		var side := float(K.px(ICON))
		var rect := Rect2(((size - Vector2(side, side)) * 0.5).round(), Vector2(side, side))
		if picture != null:
			draw_texture_rect(picture, rect, false, Color(1, 1, 1, 0.48) if muted else Color.WHITE)
		if quality != null:
			var q := side * 0.45
			draw_texture_rect(quality, Rect2(rect.position + Vector2(0.0, side - q), Vector2(q, q)), false)
		if muted:
			var pad := float(K.px(6))
			var a := Vector2(rect.position.x + pad, rect.position.y + rect.size.y - pad)
			var b := Vector2(rect.position.x + rect.size.x - pad, rect.position.y + pad)
			draw_line(a, b, Color(0, 0, 0, 0.9), float(K.px(4)), true)
			draw_line(a, b, K.ORANGE, float(K.px(2)), true)
		if count > 1:
			var f := K.font("bold")
			var fs := K.px(13)
			var text := K.count_text(count)
			var w := f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
			var at := Vector2(size.x - w - K.px(3), size.y - K.px(3))
			draw_string_outline(f, at, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, K.px(3), Color(0, 0, 0, 0.9))
			draw_string(f, at, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color.WHITE)


var player: Node = null
var model = null
## Alert kinds not shown on the bar or over the entities (HIDDEN_BY_DEFAULT to start with).
var hidden_kinds: Array = HIDDEN_BY_DEFAULT.duplicate()
## kind -> Time.get_ticks_msec() when it was last there (the Alerts configuration's "Latest").
var last_seen := {}

## Factorio's alert sound (its utility sound alert_destroyed, core/sound/alert-destroyed.ogg at half
## volume): the beep when something of the force is destroyed (its changelog: "Alert beep sound is
## activated only when something is destroyed, not by something damaged"). Factorio also beeps once
## when a turret runs out of ammunition (2.0: "It only sounds once right when the ammo is used up");
## the owner chose to remove that one, so it sounds only with `--alert-sounds=ammo`. Here: when the
## mod's alerts gain an entry of one of these kinds, once however many, not for the alerts already
## there when the client joins, not for a kind muted or disabled in the Alerts configuration.
## `--alert-sounds=off`: silent, as before.
const SOUND_KINDS := ["destroyed"]
const SOUND_KINDS_AMMO := ["destroyed", "no_ammo"]
const SOUND_GAP_MSEC := 1000
static var sounds_on := Switches.on("--alert-sounds")
## Right-click on an alert button toggles muting its kind (QOL-GAPS M7). Not in Factorio 2.1, so a Zenith
## extra that is OFF by default: `--alert-rmb-mute=on` turns it on.
static var rmb_mute_on := Switches.on("--alert-rmb-mute", false)
## The bar's alerts on the minimap and the map view (Factorio's changelog 0.7.1: "Alert notifications
## are visible on the minimap as well"). `--minimap-alerts=off`: neither draws them, as before.
static var map_marks_on := Switches.on("--minimap-alerts")
## `--alert-click=old`: a click looks at the places one after another, as before.
static var overview_on := not Switches.has("--alert-click=old")
## What a speaker's alert's kind begins with: "custom|<signal name>|<quality>|<message>".
const CUSTOM := "custom|"
## The mouse on an alert button enlarges its icons on the maps and shows arrows at the screen's edges to
## its entities (alert_arrows.gd), as in Factorio (wiki, Alerts). `--alert-hover=off`: neither, as before.
static var hover_on := Switches.on("--alert-hover")
## How much larger the hovered kind's icons are on the maps (not in Factorio's data; not measured yet).
const HOVER_GROW := 2.0
## The kind whose button the mouse is on, "" for none.
var hovered_kind := ""
## `--alert-sounds=ammo`: the out-of-ammunition beep as before.
static var sound_kinds: Array = SOUND_KINDS_AMMO if Switches.has("--alert-sounds=ammo") else SOUND_KINDS
## Kinds muted in the Alerts configuration (alerts_config.gd apply).
var muted_kinds: Array = []
## Kinds with a row in Alerts configuration (alerts_config.gd TYPES), the only ones right-click can mute: the
## mute is saved by that window, so a kind it has no row for is refused (set by AlertsConfig.apply).
var muteable_kinds: Array = []
## Saves one kind's mute (kind, muted) and re-applies it to `muted_kinds` (AlertsConfig._on_alert_mute_toggled);
## the only writer when set. Unset (no configuration window): `muted_kinds` is changed here, not saved.
var mute_store := Callable()
## Plays it (the UI test counts it instead).
var alert_beep := func() -> void: Sfx.play_ui("alert-destroyed", 0.5, "", "Alerts")
var _sounded := {}  # kind -> {entry key: true}: the entries the last update had
var _sound_primed := false
var _sound_msec := -SOUND_GAP_MSEC

var _buttons := {}  # kind -> Button
var _lists := {}  # kind -> [{"position", "si", "name", "unit", "subject"}]
var _marks_sig := hash([])  # map_marks()'s hash when shown_changed last fired: the maps redraw only on a change
var _counts := {}  # kind -> how many
var _next := {}  # kind -> which entity a click looks at next
var _timer := 0.0
var _icons: AlertIcons = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_theme_constant_override("separation", Kit.px(4))
	if model != null:
		model.alerts_changed.connect(_refresh)


static func texture(kind: String) -> Texture2D:
	if kind.begins_with(CUSTOM):
		var icon := kind.get_slice("|", 1)
		return Kit.item_icon(icon) if icon != "" else GuiAssets.core_sprite("icons/alerts/" + str(KINDS["custom"][0]))
	var k: Array = KINDS.get(kind, KINDS["attack"])
	return GuiAssets.core_sprite("icons/alerts/" + str(k[0]))


func _button(kind: String) -> AlertButton:
	if _buttons.has(kind):
		return _buttons[kind]
	var b := AlertButton.new()
	b.theme_type_variation = "FSlotButton"
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Kit.pxv(Kit.SLOT, Kit.SLOT)
	b.picture = texture(kind)
	if kind.begins_with(CUSTOM) and kind.get_slice("|", 2) != "":
		b.quality = GuiAssets.data_sprite("quality/graphics/icons/quality-%s.png" % kind.get_slice("|", 2))
	b.texture_filter = Kit.ICON_FILTER
	b.tooltip_text = kind
	b.pressed.connect(_clicked.bind(kind))
	b.gui_input.connect(_on_button_input.bind(kind, b))
	b.mouse_entered.connect(_hover.bind(kind, true))
	b.mouse_exited.connect(_hover.bind(kind, false))
	add_child(b)
	_buttons[kind] = b
	return b


func _hover(kind: String, on: bool) -> void:
	# (Leaving one button may be told after entering the next.)
	if not hover_on or on == (hovered_kind == kind):
		return
	hovered_kind = kind if on else ""
	hover_changed.emit(_lists.get(hovered_kind, []))
	_marks_changed()


func _on_button_input(event: InputEvent, kind: String, b: AlertButton) -> void:
	if not rmb_mute_on:
		return
	var mb := event as InputEventMouseButton
	if mb != null and mb.pressed and mb.button_index == MOUSE_BUTTON_RIGHT and toggle_mute(kind):
		b.accept_event()


## Whether right-click can mute this kind (the switch is on and Alerts configuration has a row for it).
func can_mute(kind: String) -> bool:
	return rmb_mute_on and muteable_kinds.has(kind)


## Toggles muting an alert kind directly from the bar (M7). One path: the configuration saves it and sets
## `muted_kinds` through apply(). Returns false for a kind that cannot be muted.
func toggle_mute(kind: String) -> bool:
	if not can_mute(kind):
		return false
	var now_muted := not muted_kinds.has(kind)
	if mute_store.is_valid():
		mute_store.call(kind, now_muted)
	elif now_muted:
		muted_kinds.append(kind)
	else:
		muted_kinds.erase(kind)
	refresh_muted()
	say.emit("%s: %s" % ["Muted" if now_muted else "Unmuted", name_of(kind)])
	return true


## Syncs alert buttons' muted look and tooltip hints with `muted_kinds`.
func refresh_muted() -> void:
	for kind in _buttons:
		var k := str(kind)
		var b: AlertButton = _buttons[kind]
		var is_muted := can_mute(k) and muted_kinds.has(k)
		if b.muted != is_muted:
			b.muted = is_muted
			b.queue_redraw()
		if KINDS.has(k):
			b.set_meta("tip", [name_of(k), tooltip_lines(k)])


func _clicked(kind: String) -> void:
	if overview_on:
		overview_requested.emit()
	else:
		look(kind)


## Everything the bar holds, for the overview beside an older mod: [[kind, entry], ...] in the bar's order.
func shown_entries() -> Array:
	var out: Array = []
	for kind in _kinds_in_order(_lists):
		for e in _lists.get(kind, []):
			out.append([kind, e])
	return out


## Whether the bar shows this kind at all (not switched off, not only an icon over the entity).
func shows(kind: String) -> bool:
	return KINDS.has(kind) and not hidden_kinds.has(kind) and not STATUS_ONLY.has(kind)


## A speaker's alert's kind, from its icon ([signal type, name, quality?] or []) and message.
static func custom_kind(icon: Array, message: String) -> String:
	return "%s%s|%s|%s" % [CUSTOM, str(icon[1]) if icon.size() > 1 else "", str(icon[2]) if icon.size() > 2 else "", message]


## Factorio's sentence for `n` alerts of a kind ("2 entities are missing the material for construction."), or a
## speaker's message.
static func sentence_of(kind: String, n: int) -> String:
	if kind.begins_with(CUSTOM):
		return title_of(kind)
	var k: Array = KINDS.get(kind, ["", kind, ["%d", "%d"]])
	var said: String = k[2][0] if n == 1 else k[2][1]
	said = said % n if said.contains("%d") else said
	return LocaleNames.words("gui-alert-tooltip." + str(WORDS[kind][1]), said, [n]) if WORDS.has(kind) else said


## Factorio's name for a kind of alert.
static func name_of(kind: String) -> String:
	var ours := str((KINDS.get(kind, ["", kind]) as Array)[1])
	return LocaleNames.words("alerts-config-gui.name-" + str(WORDS[kind][0]), ours) if WORDS.has(kind) else ours


## How many alerts the bridge counts but doesn't list (it lists 40 a kind).
func unlisted() -> int:
	var n := 0
	for kind in _counts:
		n += maxi(0, int(_counts[kind]) - (_lists.get(kind, []) as Array).size())
	return n


## What an alert is, in a few words: Factorio's title for its kind, or a speaker's message.
static func title_of(kind: String) -> String:
	if kind.begins_with(CUSTOM):
		var said := RichText.plain(kind.substr(kind.find("|", kind.find("|", CUSTOM.length()) + 1) + 1))
		return said if said != "" else name_of("custom")
	return name_of(kind)


## KINDS' order, a speaker's alerts where `custom` stands.
static func _kinds_in_order(lists: Dictionary) -> Array:
	var out: Array = []
	for kind: String in KINDS:
		if kind != "custom":
			out.append(kind)
			continue
		for k: String in lists:
			if k.begins_with(CUSTOM):
				out.append(k)
	return out


## The speakers' alerts by icon and message, each a kind of its own.
static func _split_custom(lists: Dictionary, counts: Dictionary) -> void:
	var more := int(counts.get("custom", 0)) - (lists.get("custom", []) as Array).size()
	for e: Dictionary in lists.get("custom", []):
		var kind := custom_kind(e.get("icon", []), str(e["subject"]))
		if not lists.has(kind):
			lists[kind] = []
		(lists[kind] as Array).append(e)
		counts[kind] = (lists[kind] as Array).size()
	lists.erase("custom")
	counts.erase("custom")
	if more > 0:
		counts["custom"] = more  # (those past the 40 listed, for unlisted())


## Looks at the kind's next entity.
func look(kind: String) -> void:
	var list: Array = _lists.get(kind, [])
	if list.is_empty():
		return
	var i := int(_next.get(kind, 0)) % list.size()
	_next[kind] = i + 1
	look_at_entry(list[i])


## Looks at a place: an entry of the bar's, or a line of the overview ("position", "si").
func look_at_entry(e: Dictionary) -> void:
	var here := int(model.character_si) if model != null and model.get("character_si") != null else 0
	if int(e.get("si", 0)) != 0 and here != 0 and int(e["si"]) != here:
		show_on_surface.emit(e["position"], int(e["si"]))
		return
	show_at.emit(e["position"])


## The bar's alerts with a position, for the maps: [{"position" (tiles), "si", "kind"}], the kinds the
## bar leaves out (hidden, status-only) left out here too, least important first so the important ones
## are drawn on top (Factorio's 0.9.7: destroyed over damaged over turrets firing over the rest; KINDS'
## order reversed). An entry without a surface (the client's own guesses) is the character's. The hovered
## kind's carry "grow", how much larger they are drawn.
func map_marks() -> Array:
	var out: Array = []
	if not map_marks_on:
		return out
	var here := int(model.character_si) if model != null and model.get("character_si") != null else 0
	var kinds: Array = _kinds_in_order(_lists)
	kinds.reverse()
	for kind in kinds:
		for e in _lists.get(kind, []):
			if int(e.get("map", 1)) == 0:
				continue  # a speaker without "Show icon on map"
			var si := int(e.get("si", 0))
			var mark := {"position": e["position"], "si": si if si != 0 else here, "kind": kind}
			if kind == hovered_kind:
				mark["grow"] = HOVER_GROW
			out.append(mark)
	return out


## What the button's tooltip says: the sentence, then the entities by kind with how many.
func tooltip_lines(kind: String) -> Array:
	var list: Array = _lists.get(kind, [])
	var n := int(_counts.get(kind, list.size()))
	var lines: Array = [[sentence_of(kind, n)]]
	var by_name := {}
	var order: Array = []
	for e in list:
		var key := str(e["name"]) + ("|" + str(e["subject"]) if kind in ["no_material", "no_robots"] else "")
		if not by_name.has(key):
			by_name[key] = 0
			order.append(key)
		by_name[key] = int(by_name[key]) + 1
	for key in order:
		var name := str(key).get_slice("|", 0)
		var subject := str(key).get_slice("|", 1) if str(key).contains("|") else ""
		var text := "%s × %d" % [Kit.entity_name(name), int(by_name[key])]
		if subject != "":
			text += " (needs %s)" % Kit.pretty(subject)
		lines.append([text, name])
	if n > list.size():
		lines.append(["and %d more" % (n - list.size()), "", Kit.DISABLED_TEXT])
	if can_mute(kind) and muted_kinds.has(kind):
		lines.append(["Muted (alert sound off)", "", Kit.ORANGE])
	var click := "Click: alert overview" if overview_on else "Click: look at it" + (" (again: the next one)" if list.size() > 1 else "")
	lines.append([click, "", Kit.DISABLED_TEXT])
	if can_mute(kind):
		lines.append(["Right-click: unmute" if muted_kinds.has(kind) else "Right-click: mute", "", Kit.DISABLED_TEXT])
	return lines


func _process(delta: float) -> void:
	delta = RealTime.delta(delta)  # (goes on under a paused menu)
	if _icons == null and player != null and player.get_parent() != null:
		_icons = AlertIcons.new()
		_icons.name = "AlertIcons"
		_icons.world = player.get("world")
		_icons.movers = player.get("movers")
		player.get_parent().add_child(_icons)
		# O4: the trains' state icons follow `tr` and, for the Alt-mode ones, factorio_ui.gd's Alt-mode.
		if model != null:
			var trains_changed := func() -> void:
				if is_instance_valid(_icons):
					_icons.show_trains(model.trains)
			model.trains_changed.connect(trains_changed)
			trains_changed.call()
		var ui := get_parent()
		if ui != null and ui.has_signal("alt_mode_changed"):
			_icons.alt_mode = bool(ui.get("alt_mode"))
			var alt_changed := func(on: bool) -> void:
				if is_instance_valid(_icons):
					_icons.alt_mode = on
			ui.alt_mode_changed.connect(alt_changed)
		_refresh()
	if model != null and model.alerts_known:
		return
	_timer -= delta
	if _timer > 0.0 or player == null:
		return
	_timer = REFRESH
	_guess()


## The mod's alerts (`al`).
func _refresh() -> void:
	if model == null or not model.alerts_known:
		return
	var lists := {}
	var counts := {}
	for a in model.alerts:
		lists[a["kind"]] = a["entities"]
		counts[a["kind"]] = a["count"]
	_sound_new(lists)
	_show(lists, counts)


## Another world was loaded: the last one's alerts, buttons and "Latest" times go, and the alerts already
## there in this one don't sound.
func new_world() -> void:
	_sounded = {}
	_sound_primed = false
	_sound_msec = -SOUND_GAP_MSEC
	_next = {}
	if model != null:
		model.alerts = []
	_show({}, {})
	last_seen = {}


## The alert sound for what is new among the kinds that sound (see SOUND_KINDS, sound_kinds).
func _sound_new(lists: Dictionary) -> void:
	var fresh := false
	for kind in sound_kinds:
		var keys := {}
		for e in lists.get(kind, []):
			keys["%d:%s:%s:%d" % [int(e["unit"]), e["name"], e["position"], int(e["si"])]] = true
		var before: Dictionary = _sounded.get(kind, {})
		if not hidden_kinds.has(kind) and not muted_kinds.has(kind):
			for key in keys:
				if not before.has(key):
					fresh = true
					break
		_sounded[kind] = keys
	var primed := _sound_primed
	_sound_primed = true
	var now := Time.get_ticks_msec()
	if fresh and primed and sounds_on and now - _sound_msec >= SOUND_GAP_MSEC:
		_sound_msec = now
		alert_beep.call()


## With an older mod: what the client knows (no power from `pw`, damage from `hp`).
func _guess() -> void:
	var world = player.get("world")
	if world == null:
		return
	var parent: Node = player.get_parent()
	var power = parent.get_node_or_null("FluidsPower") if parent != null else null
	var combat = player.get("combat")
	var found := {"no_power": [], "damaged": []}
	if power != null:
		for unit in power.unpowered:
			if power.has_no_power(int(unit)) and world.entities.has(unit):
				var r = world.entities[unit]
				found["no_power"].append({"position": r.pos, "si": 0, "name": _proto_name(world, r), "unit": int(unit), "subject": ""})
	var health = combat.get("_health") if combat != null else null
	if health is Dictionary:
		for unit in health:
			var r = world.entities.get(unit)
			if r == null or float(health[unit]) >= 1.0:
				continue
			var proto = world.protos.entity(r.proto_id)
			if proto != null and not NOT_OURS.has(proto.type):
				found["damaged"].append({"position": r.pos, "si": 0, "name": proto.name, "unit": int(unit), "subject": ""})
	var counts := {}
	for k in found:
		counts[k] = (found[k] as Array).size()
	_show(found, counts)


static func _proto_name(world, r) -> String:
	var proto = world.protos.entity(r.proto_id)
	return proto.name if proto != null else ""


func _show(lists: Dictionary, counts: Dictionary) -> void:
	for kind in counts:
		if int(counts[kind]) > 0:
			last_seen[kind] = Time.get_ticks_msec()
	if not hidden_kinds.is_empty():
		lists = lists.duplicate()
		counts = counts.duplicate()
		for kind in hidden_kinds:
			lists.erase(kind)
			counts.erase(kind)
	var icon_lists := lists
	lists = lists.duplicate()
	counts = counts.duplicate()
	for kind in STATUS_ONLY:
		lists.erase(kind)
		counts.erase(kind)
	_split_custom(lists, counts)
	_lists = lists
	_counts = counts
	for kind: String in _buttons.keys():
		if kind.begins_with(CUSTOM) and not lists.has(kind):
			(_buttons[kind] as Button).queue_free()
			_buttons.erase(kind)
			_next.erase(kind)
	var order := 0
	for kind in _kinds_in_order(lists):
		var list: Array = lists.get(kind, [])
		var n := int(counts.get(kind, list.size()))
		if n <= 0:
			if _buttons.has(kind):
				(_buttons[kind] as Button).visible = false
			continue
		var b: AlertButton = _button(str(kind))
		b.visible = true
		move_child(b, order)
		order += 1
		var is_muted := can_mute(str(kind)) and muted_kinds.has(str(kind))
		if b.count != n or b.muted != is_muted:
			b.count = n
			b.muted = is_muted
			b.queue_redraw()
		var title := name_of("custom" if str(kind).begins_with(CUSTOM) else str(kind))
		b.set_meta("tip", [title, tooltip_lines(str(kind))])
		b.tooltip_text = title
	if _icons != null:
		_icons.show_alerts(icon_lists, int(model.character_si) if model != null and model.get("character_si") != null else 0)
	if hovered_kind != "":
		var hovered_list: Array = lists.get(hovered_kind, [])
		if int(counts.get(hovered_kind, hovered_list.size())) <= 0:
			hovered_kind = ""
		hover_changed.emit(hovered_list)
	_marks_changed()


func _marks_changed() -> void:
	# Only when what the maps draw changed (an `al` comes about once a second, mostly the same); with
	# --minimap-alerts=off map_marks() is empty, so this never fires and the maps keep their old cadence.
	var sig := hash(map_marks())
	if sig != _marks_sig:
		_marks_sig = sig
		shown_changed.emit()
	updated.emit()


func _exit_tree() -> void:
	if is_instance_valid(_icons):
		_icons.queue_free()
		_icons = null
