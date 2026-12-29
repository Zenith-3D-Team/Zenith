extends Control
## Deleting a space platform, as Factorio does it: the question before it ([gui-space-platforms]
## confirm-deletion-with-undo), and the window "Deleted platforms" ([gui-undelete-space-platforms]), where a deletion
## can be cancelled until its time is up: each platform's name, the time left and who removed it.
## The bin buttons stand on the map's list of surfaces (map_view.gd) and at the name in a hub's window
## (space_panels.gd); what is being deleted comes with `plat` (platform_panel.gd). factorio_ui.gd holds this over its
## windows; Esc closes it, and so does E: only a click on the question's button deletes.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const LogicKit := preload("res://scripts/ui/factorio/logic_kit.gd")
const UndoConfirm := preload("res://scripts/ui/factorio/undo_confirm.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")

const LONGEST_NAME := 100  # bytes, as the bridge takes it
const NAME_WIDTH := 220
const TIME_WIDTH := 150
const BY_WIDTH := 140

## platform_panel.gd (the force's platforms, `plat`).
var panel: Control = null:
	set(value):
		panel = value
		if panel != null and panel.has_signal("list_changed") and not panel.list_changed.is_connected(_on_list):
			panel.list_changed.connect(_on_list)
var plain := Callable()  # (name) -> the name with its rich text in plain words

var _frame: PanelContainer = null
var _asked := 0  # the platform the question is about; 0: no question
var _rows: VBoxContainer = null  # the open window's list; null: it isn't open
var _times := {}  # index -> its time's Label


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	z_index = 20
	set_process(false)


func is_open() -> bool:
	return _frame != null


## The question before a deletion is open.
func asks() -> bool:
	return _asked != 0


## Whether platforms can be deleted and renamed (not with an older bridge).
func can_edit() -> bool:
	return panel != null and is_instance_valid(panel) and panel.get("editable") == true


## The character is on it: Factorio refuses to delete it.
func aboard(index: int) -> bool:
	return can_edit() and int(panel.on) == index


## The bin button for platform `index`, greyed while the character is on it.
func bin_button(index: int, platform_name: String) -> Button:
	var b: Button = LogicKit.tool_button("icons/mip/trash.png", words("gui-space-platforms.delete", "Delete space platform"),
		func() -> void: ask(index, platform_name), "FRedSlotButton")
	b.name = "DeletePlatform"
	if aboard(index):
		b.disabled = true
		b.tooltip_text = words("gui-space-platforms.cant-delete-platform", "Space platforms can't be deleted while passengers are on board.")
	return b


func ask(index: int, platform_name: String) -> void:
	if not can_edit():
		return
	close()
	var box := _window(words("gui-space-platforms.delete", "Delete space platform"), "DeletePlatform")
	box.add_child(Kit.label(_plain(platform_name), "FHeading"))
	var text: Label = MenuKit.paragraph(question(int(panel.deletion_ticks)), 420)
	text.name = "Text"
	box.add_child(text)
	var row: Array = MenuKit.dialog_buttons(words("gui.cancel", "Back"), words("gui.confirm", "Confirm"))
	(row[1] as Button).name = "Cancel"
	(row[1] as Button).pressed.connect(close)
	(row[2] as Button).name = "Confirm"
	(row[2] as Button).pressed.connect(confirm)
	box.add_child(row[0])
	_asked = index


func confirm() -> void:
	var index := _asked
	close()
	if index != 0 and can_edit():
		Bridge.send({"t": "plat_del", "i": index})


## The window "Deleted platforms".
func open_deleted() -> void:
	close()
	var box := _window(words("gui-undelete-space-platforms.title", "Deleted platforms"), "DeletedPlatforms")
	var deep := Kit.panel("FDeepFrame")
	_rows = VBoxContainer.new()
	_rows.name = "Rows"
	_rows.add_theme_constant_override("separation", Kit.px(4))
	deep.add_child(_rows)
	box.add_child(deep)
	_fill()
	set_process(true)


func close() -> void:
	_asked = 0
	_rows = null
	_times = {}
	set_process(false)
	if _frame != null:
		remove_child(_frame)
		_frame.queue_free()
		_frame = null


func _window(title: String, node_name: String) -> VBoxContainer:
	var w: Array = MenuKit.window(title, true)
	_frame = w[0]
	_frame.name = node_name
	_frame.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_frame.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_frame.grow_vertical = Control.GROW_DIRECTION_BOTH
	_frame.mouse_filter = Control.MOUSE_FILTER_STOP
	(w[2] as Button).pressed.connect(close)
	add_child(_frame)
	return w[1]


func _on_list() -> void:
	if _asked != 0 and not (can_edit() and panel.platforms.has(_asked)):
		close()  # somebody else deleted it, or the world is gone
	if _rows != null:
		_fill()


func _fill() -> void:
	for c in _rows.get_children():
		_rows.remove_child(c)
		c.queue_free()
	_times = {}
	var list: Dictionary = panel.deleting if can_edit() else {}
	if list.is_empty():
		_rows.add_child(Kit.label(words("gui-undelete-space-platforms.no-deleted-platforms", "No deleted platforms")))
	else:
		var head := _row(words("gui-undelete-space-platforms.platform-name", "Platform name"),
			words("gui-undelete-space-platforms.time-until-final-removal", "Time until final removal"),
			words("gui-undelete-space-platforms.removed-by", "Removed by"), "FHeading")
		_rows.add_child(head[0])
		for index: int in list:
			var d: Dictionary = list[index]
			var r := _row(_plain(str(d["n"])), "", str(d["by"]), "")
			var line: HBoxContainer = r[0]
			line.name = "Platform%d" % index
			_times[index] = r[1]
			var cancel: Button = MenuKit.button(words("gui-space-platforms.cancel-delete", "Cancel deletion"), "FGreenButton")
			cancel.name = "CancelDeletion"
			cancel.pressed.connect(func() -> void: Bridge.send({"t": "plat_del", "i": index, "c": 1}))
			line.add_child(cancel)
			_rows.add_child(line)
		_process(0.0)
	_frame.reset_size()


static func _row(first: String, second: String, third: String, variation: String) -> Array:
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", Kit.px(8))
	var cells: Array = []
	for cell in [[first, NAME_WIDTH], [second, TIME_WIDTH], [third, BY_WIDTH]]:
		var l := Kit.label(str(cell[0]), variation) if variation != "" else Kit.label(str(cell[0]))
		l.custom_minimum_size.x = Kit.px(int(cell[1]))
		l.clip_text = true
		l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		line.add_child(l)
		cells.append(l)
	return [line, cells[1]]


## The time left runs with the game's tick.
func _process(_delta: float) -> void:
	if not can_edit():
		return
	for index: int in _times:
		if panel.deleting.has(index):
			(_times[index] as Label).text = clock_text(int(panel.deleting[index]["ends"]) - Bridge.server_tick)


## "4:59", "1:02:03": the time `ticks` take.
static func clock_text(ticks: int) -> String:
	var s := ceili(maxi(ticks, 0) / 60.0)
	if s >= 3600:
		return "%d:%02d:%02d" % [s / 3600, s / 60 % 60, s % 60]
	return "%d:%02d" % [s / 60, s % 60]


static func question(ticks: int) -> String:
	if ticks <= 0:
		return words("gui-space-platforms.confirm-deletion-without-undo",
			"Are you sure you want to delete this space platform?\nYou cannot undo this action.")
	return words("gui-space-platforms.confirm-deletion-with-undo",
		"Are you sure you want to delete this space platform?\nYou will be able to undo this action for __1__.",
		[UndoConfirm.age_text(ticks * 1000 / 60)])


## What Factorio writes in the chat.
static func deleted_line(platform_name: String, by: String) -> String:
	return words("player-deleted-platform", "Space platform __1__ was deleted by __2__", [platform_name, by])


## `name` as the bridge takes it for a platform: no control characters, at most LONGEST_NAME bytes; "" when nothing
## is left of it.
static func clean_name(name: String) -> String:
	var out := ""
	var bytes := 0
	for c in name.strip_edges():
		var code := c.unicode_at(0)
		if code < 32 or code == 127:
			continue
		bytes += c.to_utf8_buffer().size()
		if bytes > LONGEST_NAME:
			break
		out += c
	return out.strip_edges()


## A text of the player's own Factorio, in their language; `english` without an install.
static func words(key: String, english: String, params: Array = []) -> String:
	var text: String = LocaleNames.localise([key] + params)
	if text != "" and not text.begins_with("Unknown key"):
		return text
	for i in params.size():
		english = english.replace("__%d__" % (i + 1), str(params[i]))
	return english


func _plain(platform_name: String) -> String:
	return str(plain.call(platform_name)) if plain.is_valid() else platform_name
