extends Control
## Factorio 2.0's undo confirmation (Settings → Interface → "Show undo/redo confirmation dialogs", on
## by default): undoing or redoing an action more than a minute old asks first, in Factorio's words
## ([gui-undo-confirmation]: "Are you sure you want to undo an action from 3 minutes ago?" and what
## the action was, as its undo tooltip says it: "Undo placement of Concrete (× 40)"), with Cancel
## and Undo (Redo). Factorio's dialog also shows a picture of what will change; this one doesn't.
## player_input.gd asks (undo, redo); planner_ui.gd holds it, and Esc closes it as Cancel does.

const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")

## Factorio 2.0's changelog: "Undo actions older than 1 minute require confirmation".
const OLDER_THAN_MS := 60000

## What each kind of action is called in Factorio's undo and redo tooltips ([gui-undo-tooltip],
## [gui-redo-tooltip]) and what it acts on: "entity", "item" (the client's own building and mining,
## remembered by their item), "tile" or "wire". The client's "build" and "mine", the mod's `hist`
## kinds; cancelling marks has no words of Factorio's.
const PHRASES := {
	"build": ["construction of", "item"], "mine": ["deconstruction of", "item"],
	"blueprint": ["construction of", "entity"], "deconstruction": ["deconstruction of", "entity"],
	"upgrade": ["upgrade of", "entity"], "settings": ["copying settings to", "entity"],
	"rotation": ["rotation of", "entity"], "tiles": ["placement of", "tile"], "tile removal": ["removal of", "tile"],
	"wire": ["addition of", "wire"], "wire removal": ["removal of", "wire"],
}

var _frame: PanelContainer
var _text: Label
var _ok: Button
var _on_confirm := Callable()


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	z_index = 20  # over the planner windows and the string box
	visible = false
	var w: Array = MenuKit.window("Confirmation", true)
	_frame = w[0]
	_frame.name = "UndoConfirm"
	_frame.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_frame.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_frame.grow_vertical = Control.GROW_DIRECTION_BOTH
	_frame.mouse_filter = Control.MOUSE_FILTER_STOP
	(w[2] as Button).pressed.connect(close)
	var box: VBoxContainer = w[1]
	_text = MenuKit.paragraph("", 420)
	_text.name = "Text"
	box.add_child(_text)
	var row: Array = MenuKit.dialog_buttons("Cancel", "Undo")
	(row[1] as Button).name = "Cancel"
	(row[1] as Button).pressed.connect(close)
	_ok = row[2]
	_ok.name = "Confirm"
	_ok.pressed.connect(confirm)
	box.add_child(row[0])
	add_child(_frame)


func is_open() -> bool:
	return visible


## Asks whether to undo (back) or redo an action `age_ms` old, `description` saying what it was;
## `on_confirm` runs on Undo (Redo).
func ask(back: bool, age_ms: int, description: String, on_confirm: Callable) -> void:
	_text.text = question(back, age_ms, description)
	_ok.text = "Undo" if back else "Redo"
	_on_confirm = on_confirm
	visible = true
	_frame.reset_size()


func confirm() -> void:
	var then := _on_confirm
	close()
	if then.is_valid():
		then.call()


func close() -> void:
	visible = false
	_on_confirm = Callable()


func question_text() -> String:
	return _text.text


## [gui-undo-confirmation] / [gui-redo-confirmation] are-you-sure.
static func question(back: bool, age_ms: int, description: String) -> String:
	return "Are you sure you want to %s an action from %s ago?\n\n%s" % ["undo" if back else "redo", age_text(age_ms), description]


## Factorio's time words (core.cfg's minutes / hours / days): "1 minute", "3 minutes", "2 hours".
static func age_text(ms: int) -> String:
	var s := maxi(ms, 0) / 1000
	if s < 3600:
		return _count(maxi(1, s / 60), "minute")
	if s < 86400:
		return _count(s / 3600, "hour")
	return _count(s / 86400, "day")


static func _count(n: int, unit: String) -> String:
	return "%d %s%s" % [n, unit, "" if n == 1 else "s"]


## What an action was, as Factorio's undo (back) or redo tooltip says it: one thing ("Undo
## construction of Transport belt"), several of one ("Undo placement of Concrete (× 40)"), several
## kinds ("Undo deconstruction of 12 entities"); a wire by its colour ("Undo addition of red wire").
## `what` is the client's "build" / "mine" or the mod's `hist` kind; `nm` the one name (an item, an
## entity, a tile, or red / green / copper), "" when they differ; `n` how many (0: not known).
static func describe(back: bool, what: String, n: int, nm: String) -> String:
	var verb := "Undo" if back else "Redo"
	var p: Array = PHRASES.get(what, [])
	if p.is_empty():
		return "%s: %s" % [verb, what.capitalize()]
	var head := "%s %s" % [verb, p[0]]
	var kind: String = p[1]
	if kind == "wire":
		if n <= 1 and nm != "":
			return "%s %s wire" % [head, nm]
		if nm != "":
			return "%s %s wires (× %d)" % [head, nm, n]
		return "%s %d wires" % [head, n]
	var shown := ""
	if nm != "":
		match kind:
			"tile":
				shown = LocaleNames.tile(nm)
			"item":
				shown = LocaleNames.item(nm)
			_:
				shown = LocaleNames.entity(nm)
	if shown != "" and n <= 1:
		return "%s %s" % [head, shown]
	if shown != "":
		return "%s %s (× %d)" % [head, shown, n]
	return "%s %d %s" % [head, n, "tiles" if kind == "tile" else "entities"]
