extends RefCounted
## The dialogs off Factorio 2.1's schedule list (schedule_editor.gd), TRAIN-GAPS S3, S4, S7, S8.
##
## The station picker: "Add station", "Change station" and "Add temporary station" (core.cfg
## [gui-train] add-station-title, change-station-title, add-temporary-station-title), a window by the
## schedule with a name field over the stops (style.lua's train_station_list_box under a subheader:
## 300 to 1000 wide, 130 to 400 high), each name with its icons, in Factorio's natural,
## case-insensitive order (changelog 1.1: "the stations list ... natural sort order"). Typing filters the
## list; Enter or the tick takes the typed name, "No stops with this name exist." on the field when no
## stop has it. A name none of whose stops the train can get to is red, one only some of whose stops
## it can get to blue (not_accessible / partially_accessible_station_in_station_selection, with
## "All 2 stops are inaccessible from current position." / "Only 1 out of 3 stops is accessible."):
## the bridge's one pathfinder search, asked when the window opens (`train_access` -> `tra`). A name
## whose every stop is disabled says so ("Both stops are disabled."). A click picks the stop; in "Add
## station" Ctrl+click inserts it as a temporary stop, as the drop-down did; Ctrl+click on "+ Add
## station" opens "Add temporary station". A record's station name opens "Change station" (Factorio's
## ChangeTrainStation), and is red when no stop has the name (train_schedule_non_existent_stop_label,
## "No stops with this name exist.") or every stop with it is disabled (train_schedule_unavailable_stop_
## label, orange when hovered). Not as Factorio's: its window also has a map of the picked stop.
##
## The time and inactivity waits (S8): Factorio's button (train_schedule_condition_time_selection_button,
## 84 wide, "30 s") opens a slider. Its range isn't in the files Wube publishes: here 0 to 300 s and the
## seconds box beside it; a typed value past the slider's end is kept (the slider stays at its end).
##
## Stops from the map and the locomotive's camera (S4): with a locomotive's window open, Shift+left
## click (Factorio's add-station, default Shift) adds the stop there to the schedule, Ctrl+left click
## (add-temporary-station, default Control) sends the train to the stop there, else the rail, as a
## temporary stop (core.cfg [controls-description]: "Usable only in the locomotive GUI and map view").
## The ping and place-in-chat clicks (player_gps.gd) come first.
##
## --station-picker=off: "+ Add station" is the drop-down again and a record's name is plain text (no
## red); --wait-slider=off: the seconds are typed in the row's box; --schedule-clicks=off: Shift and
## Ctrl clicks on the map and the camera do what they did before.

const Switches := preload("res://scripts/switches.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const LogicKit := preload("res://scripts/ui/factorio/logic_kit.gd")
const EntityPanels := preload("res://scripts/ui/factorio/entity_panels.gd")

static var picker := not Switches.has("--station-picker=off")
static var slider := not Switches.has("--wait-slider=off")
static var clicks := not Switches.has("--schedule-clicks=off")

const ADD_TITLE := "Add station"
const CHANGE_TITLE := "Change station"
const TEMPORARY_TITLE := "Add temporary station"
const NOT_PRESENT := "No stops with this name exist."
## train_schedule_non_existent_stop_label / _unavailable_stop_label's font, the unavailable's hover.
const STOP_RED := Color8(255, 138, 138)
const STOP_RED_HOVER := Color(0.98, 0.66, 0.22)
## not_accessible_station_in_station_selection (gui_color.red) and partially_accessible_..., with the
## dark text they turn when hovered.
const INACCESSIBLE := Color8(255, 142, 142)
const INACCESSIBLE_HOVER := Color8(61, 3, 0)
const PARTLY := Color8(110, 179, 255)
const PARTLY_HOVER := Color8(0, 23, 84)
const LIST_SIZE := Vector2(300, 130)
const LIST_MAX_HEIGHT := 400
const SLIDER_MAX := 300


# --- Factorio's words (core.cfg [gui-train]) ------------------------------------------------------

## stations-disabled: every one of the name's n stops is disabled.
static func disabled_text(n: int) -> String:
	if n <= 1:
		return "Stop is disabled."
	if n == 2:
		return "Both stops are disabled."
	return "All %d stops are disabled." % n


## stations-not-accessible: none of the name's n stops can be got to.
static func inaccessible_text(n: int) -> String:
	match n:
		0:
			return "No stop is accessible from current position."
		1:
			return "Stop is inaccessible from current position."
		2:
			return "Both stops are inaccessible from current position."
	return "All %d stops are inaccessible from current position." % n


## station-partially-accessible.
static func partly_text(accessible: int, total: int) -> String:
	return "Only %d out of %d stops %s accessible." % [accessible, total, "is" if accessible == 1 else "are"]


## Names in Factorio's order for the stations list: natural and case-insensitive (the names
## lowercased, their icons' tags in them: a name starting with an icon comes first).
static func sorted_names(names: Array) -> Array:
	var out := names.duplicate()
	var before := func(a, b) -> bool:
		var c := str(a).to_lower().naturalcasecmp_to(str(b).to_lower())
		return c < 0 if c != 0 else str(a) < str(b)
	out.sort_custom(before)
	return out


## A stop's colour and tooltip in the list: [colour or null, its hover colour, tip], from `access`
## ({name: [accessible, stops]}) and `disabled` ({name: [stops, disabled]}).
static func stop_state(name: String, access: Dictionary, disabled: Dictionary) -> Array:
	var tips: Array = []
	var color: Variant = null
	var hover: Variant = null
	var a = access.get(name)
	if a is Array and (a as Array).size() >= 2:
		var reached := int(a[0])
		var total := int(a[1])
		if reached <= 0:
			color = INACCESSIBLE
			hover = INACCESSIBLE_HOVER
			tips.append(inaccessible_text(total))
		elif reached < total:
			color = PARTLY
			hover = PARTLY_HOVER
			tips.append(partly_text(reached, total))
	var d = disabled.get(name)
	if d is Array and (d as Array).size() >= 2 and int(d[1]) >= int(d[0]) and int(d[0]) > 0:
		tips.append(disabled_text(int(d[0])))
	return [color, hover, "\n".join(tips)]


# --- the station picker -----------------------------------------------------------------------------

## Opens the station picker by the schedule's window. `kind` is schedule_editor's (its stops, how a
## stop is named and drawn, "disabled"); `train`: a train's schedule (its stops' accessibility is
## asked); on_pick(name, ctrl) gets the choice. Returns the window.
static func open_picker(screen, title: String, kind: Dictionary, train: bool, on_pick: Callable, current := "") -> Control:
	var old: Node = screen.get_node_or_null("StationPicker")
	if old != null:
		old.free()
	var stops: Array = sorted_names(kind.get("stops", []) if kind.get("stops") is Array else [])
	var pop := PanelContainer.new()
	pop.name = "StationPicker"
	pop.theme_type_variation = "FFrame"
	pop.top_level = true
	pop.z_index = 10
	pop.set_meta("title", title)
	var box := EntityPanels.column(6)
	pop.add_child(box)
	var bar := Kit.title_bar(title, true)
	bar.name = "PickerTitle"
	(bar.get_child(bar.get_child_count() - 1) as Button).pressed.connect(func() -> void: pop.queue_free())
	box.add_child(bar)
	var inner := VBoxContainer.new()
	inner.add_theme_constant_override("separation", 0)
	var deep := Kit.panel("FDeepFrame")
	deep.add_child(inner)
	box.add_child(deep)
	# The subheader: the name to type (also a search of the list), and the tick.
	var sh := LogicKit.subheader()
	inner.add_child(sh[0])
	var head: HBoxContainer = sh[1]
	var field := MenuKit.textbox(current, "Name")
	field.name = "StationField"
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(field)
	var ok := Button.new()
	ok.name = "PickTyped"
	ok.theme_type_variation = "FGreenButton"
	ok.custom_minimum_size = Kit.pxv(28, 28)
	ok.focus_mode = Control.FOCUS_NONE
	ok.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ok.tooltip_text = "Confirm"
	var tick := GuiAssets.core_sprite("icons/mip/confirm.png")
	if tick != null:
		ok.icon = tick
		ok.expand_icon = true
		ok.add_theme_constant_override("icon_max_width", Kit.px(20))
	else:
		ok.text = "✔"
	head.add_child(ok)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.custom_minimum_size = Kit.pxv(LIST_SIZE.x, LIST_SIZE.y)
	inner.add_child(scroll)
	var list := VBoxContainer.new()
	list.name = "StationList"
	list.add_theme_constant_override("separation", 0)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(list)
	var pick := func(name: String, ctrl: bool) -> void:
		if name.strip_edges() == "":
			return
		pop.queue_free()
		on_pick.call(name.strip_edges(), ctrl)
	var model = screen.get("model")
	var unit: int = int(screen.get("unit")) if screen.get("unit") != null else 0
	var fill := func() -> void:
		for c in list.get_children():
			c.free()
		var needle := field.text.strip_edges().to_lower()
		var access: Dictionary = {}
		if train and model != null and model.get("train_access") is Dictionary:
			var got = (model.train_access as Dictionary).get(unit)
			access = got if got is Dictionary else {}
		var disabled: Dictionary = kind.get("disabled") if kind.get("disabled") is Dictionary else {}
		for n in stops:
			var name := str(n)
			var shown: String = kind["stop_text"].call(name) if kind.get("stop_text") is Callable and (kind["stop_text"] as Callable).is_valid() else name
			if needle != "" and not RichText.plain(shown).to_lower().contains(needle) and not name.to_lower().contains(needle):
				continue
			list.add_child(_row(name, shown, kind, stop_state(name, access, disabled), pick))
		var known := field.text.strip_edges() == "" or stops.has(field.text.strip_edges())
		field.tooltip_text = "" if known else NOT_PRESENT
		ok.tooltip_text = "Confirm" if known else "Confirm\n" + NOT_PRESENT
		scroll.custom_minimum_size.y = Kit.px(clampf(list.get_child_count() * 28, LIST_SIZE.y, LIST_MAX_HEIGHT))
	fill.call()
	field.text_changed.connect(func(_t: String) -> void: fill.call())
	field.text_submitted.connect(func(t: String) -> void: pick.call(t, Input.is_key_pressed(KEY_CTRL)))
	ok.pressed.connect(func() -> void: pick.call(field.text, Input.is_key_pressed(KEY_CTRL)))
	pop.set_meta("pick", pick)
	pop.set_meta("refill", fill)
	if train and model != null and model.has_signal("train_access_changed"):
		var on_access := func(u: int) -> void:
			if u == unit and is_instance_valid(pop) and not pop.is_queued_for_deletion():
				fill.call()
		model.train_access_changed.connect(on_access)
		var stop_listening := func() -> void:
			if model.train_access_changed.is_connected(on_access):
				model.train_access_changed.disconnect(on_access)
		pop.tree_exiting.connect(stop_listening)
		model.request_train_access(unit)
	# Goes with the window it belongs to (it is open: its next change of visibility closes it).
	(screen as Control).visibility_changed.connect(pop.queue_free, CONNECT_ONE_SHOT)
	screen.add_child(pop)
	_place(screen, pop)
	field.grab_focus.call_deferred()
	return pop


## Right of the schedule's window where it fits, else over its left edge.
static func _place(screen, pop: Control) -> void:
	var rect: Rect2 = (screen as Control).get_global_rect()
	var view: Vector2 = (screen as Control).get_viewport_rect().size
	var width := maxf(pop.get_combined_minimum_size().x, Kit.px(LIST_SIZE.x + 24))
	var at := Vector2(rect.end.x + Kit.px(8), rect.position.y)
	if at.x + width > view.x:
		at = rect.position + Vector2(Kit.px(12), Kit.px(84))
	pop.position = at


## One stop of the list: a list_box_item with the name's icons, coloured as `state` says.
static func _row(name: String, shown: String, kind: Dictionary, state: Array, pick: Callable) -> Button:
	var b := Button.new()
	b.name = "Stop_" + name.validate_node_name()
	b.theme_type_variation = "FListItem"
	b.focus_mode = Control.FOCUS_NONE
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.custom_minimum_size.y = Kit.px(28)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.set_meta("stop", name)
	if kind.get("stop_icon") is Callable and (kind["stop_icon"] as Callable).is_valid():
		b.text = shown
		b.icon = kind["stop_icon"].call(name)
		b.expand_icon = true
		b.add_theme_constant_override("icon_max_width", Kit.px(20))
	else:
		RichText.decorate_button(b, shown)
		b.add_theme_constant_override("icon_max_width", Kit.px(20))
	if state[0] is Color:
		b.add_theme_color_override("font_color", state[0])
		b.add_theme_color_override("font_focus_color", state[0])
		for c in ["font_hover_color", "font_pressed_color", "font_hover_pressed_color"]:
			b.add_theme_color_override(c, state[1])
	b.tooltip_text = str(state[2])
	b.pressed.connect(func() -> void: pick.call(name, Input.is_key_pressed(KEY_CTRL)))
	return b


## "+ Add station" (train_schedule_add_station_button, 36 high, as wide as the list): opens "Add
## station", Ctrl+click "Add temporary station" (`temporary_allowed`). pick(k, temporary) is kept as
## its "pick" meta, as the drop-down's, for tests and old callers; pick_name(name, temporary) adds it.
static func add_station_button(screen, kind: Dictionary, temporary_allowed: bool, pick_name: Callable, text: String) -> Button:
	var b := Button.new()
	b.name = "AddStation"
	b.text = text
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.custom_minimum_size.y = Kit.px(36)
	b.focus_mode = Control.FOCUS_NONE
	b.tooltip_text = "Control + Left-click: insert a temporary stop" if temporary_allowed else ""
	var stops: Array = kind.get("stops", []) if kind.get("stops") is Array else []
	var train := bool(kind.get("temporary", false))  # (only a train's schedule has temporary stops)
	var open := func() -> void:
		var temporary := temporary_allowed and Input.is_key_pressed(KEY_CTRL)
		var on_pick := func(name: String, ctrl: bool) -> void: pick_name.call(name, temporary or (ctrl and temporary_allowed))
		open_picker(screen, TEMPORARY_TITLE if temporary else ADD_TITLE, kind, train, on_pick)
	b.pressed.connect(open)
	var pick := func(k: int, temporary: bool) -> void:
		if k >= 0 and k < stops.size():
			pick_name.call(str(stops[k]), temporary and temporary_allowed)
	b.set_meta("pick", pick)
	return b


## A record's station name (schedule_editor's "Station<i>" label): opens "Change station"; on the
## train's own schedule red when no stop has the name or every stop with it is disabled (S7).
## on_change(name) changes it.
static func station_label(screen, label: Control, station: String, kind: Dictionary, own: bool, on_change: Callable) -> void:
	# (PASS: a stop dragged onto the row still lands on it, schedule_editor's _grip.)
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	label.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var tip := ""
	var color: Variant = null
	var hover: Variant = null
	if own:
		var missing: Array = kind.get("missing", []) if kind.get("missing") is Array else []
		var disabled: Dictionary = kind.get("disabled", {}) if kind.get("disabled") is Dictionary else {}
		var d = disabled.get(station)
		if missing.has(station):
			color = STOP_RED
			hover = STOP_RED
			tip = NOT_PRESENT
		elif d is Array and (d as Array).size() >= 2 and int(d[0]) > 0 and int(d[1]) >= int(d[0]):
			color = STOP_RED
			hover = STOP_RED_HOVER
			tip = disabled_text(int(d[0]))
	if color is Color:
		_ink(label, color)
		var into := func() -> void: _ink(label, hover)
		var out := func() -> void: _ink(label, color)
		label.mouse_entered.connect(into)
		label.mouse_exited.connect(out)
	label.set_meta("ink", color)
	label.tooltip_text = tip if tip != "" else CHANGE_TITLE
	var train := bool(kind.get("temporary", false))
	var on_pick := func(n: String, _ctrl: bool) -> void: on_change.call(n)
	var clicked := func(e: InputEvent) -> void:
		var mb := e as InputEventMouseButton
		if mb != null and mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT and not mb.shift_pressed and not mb.ctrl_pressed:
			label.accept_event()
			open_picker(screen, CHANGE_TITLE, kind, train, on_pick, station)
	label.gui_input.connect(clicked)


static func _ink(label: Control, color: Color) -> void:
	if label is RichTextLabel:
		(label as RichTextLabel).modulate = color
	else:
		label.add_theme_color_override("font_color", color)


# --- the wait time slider ---------------------------------------------------------------------------

## The time / inactivity wait's button ("30 s"): opens the slider. on_set(seconds) sets it.
static func wait_time_button(screen, secs: int, on_set: Callable) -> Button:
	var b := Button.new()
	b.name = "WaitTime"
	b.text = "%d s" % secs
	b.custom_minimum_size = Kit.pxv(84, 28)
	b.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(func() -> void: time_popup(screen, b, secs, on_set))
	return b


## The slider under the button: dragging it sets the seconds on release, the box takes any number
## (Enter), the tick sets it and closes. A second click on the button closes it.
static func time_popup(screen, anchor: Control, secs: int, on_set: Callable) -> Control:
	var old: Node = screen.get_node_or_null("WaitTimePopup")
	if old != null:
		var same: bool = int(old.get_meta("anchor", 0)) == anchor.get_instance_id()
		old.free()
		if same:
			return null
	var pop := PanelContainer.new()
	pop.name = "WaitTimePopup"
	pop.theme_type_variation = "FFrame"
	pop.top_level = true
	pop.z_index = 11
	pop.set_meta("anchor", anchor.get_instance_id())
	var row := EntityPanels.row(8)
	pop.add_child(LogicKit.padded(row, 8, 6))
	var s := MenuKit.slider(0, SLIDER_MAX, 1, mini(maxi(secs, 0), SLIDER_MAX))
	s.name = "WaitSlider"
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(s)
	var value := [maxi(secs, 0)]
	var field := EntityPanels.dark_number_box(value[0], func(_v: int) -> void: pass, 64)
	field.name = "WaitSeconds"
	field.custom_minimum_size.y = Kit.px(28)
	row.add_child(field)
	row.add_child(Kit.label("s"))
	var commit := func(v: int) -> void:
		v = maxi(0, v)
		if v != value[0]:
			value[0] = v
			on_set.call(v)
	var moved := func(v: float) -> void:
		if int(v) != value[0] and not (int(v) == SLIDER_MAX and value[0] > SLIDER_MAX):
			field.text = str(int(v))
	s.value_changed.connect(moved)
	var dropped := func(changed: bool) -> void:
		if changed:
			commit.call(int(s.value))
	s.drag_ended.connect(dropped)
	# A click on the track moves the grabber without a drag.
	var released := func(e: InputEvent) -> void:
		var mb := e as InputEventMouseButton
		if mb != null and not mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			commit.call(int(s.value))
	s.gui_input.connect(released)
	var typed := func(t: String) -> void:
		if t.strip_edges().is_valid_int():
			var v := maxi(0, int(t.strip_edges()))
			s.set_value_no_signal(mini(v, SLIDER_MAX))
			commit.call(v)
	var entered := func(t: String) -> void:
		typed.call(t)
		pop.queue_free()
	field.text_submitted.connect(entered)
	var ok := Button.new()
	ok.name = "WaitOk"
	ok.theme_type_variation = "FGreenButton"
	ok.custom_minimum_size = Kit.pxv(28, 28)
	ok.focus_mode = Control.FOCUS_NONE
	ok.tooltip_text = "Confirm"
	var tick := GuiAssets.core_sprite("icons/mip/confirm.png")
	if tick != null:
		ok.icon = tick
		ok.expand_icon = true
		ok.add_theme_constant_override("icon_max_width", Kit.px(20))
	else:
		ok.text = "✔"
	var confirmed := func() -> void:
		typed.call(field.text)
		pop.queue_free()
	ok.pressed.connect(confirmed)
	row.add_child(ok)
	pop.set_meta("commit", commit)
	(screen as Control).visibility_changed.connect(pop.queue_free, CONNECT_ONE_SHOT)
	screen.add_child(pop)
	pop.position = anchor.get_global_rect().position + Vector2(0, anchor.size.y + Kit.px(2)) if anchor.is_inside_tree() else Vector2.ZERO
	return pop


# --- stops from the map and the train's camera ----------------------------------------------------

## "add" for Shift+left press (add-station), "temp" for Control+left press (add-temporary-station),
## else "".
static func click_kind(mb: InputEventMouseButton) -> String:
	if not clicks or mb == null or not mb.pressed or mb.button_index != MOUSE_BUTTON_LEFT or mb.alt_pressed:
		return ""
	if mb.shift_pressed and not mb.ctrl_pressed:
		return "add"
	if mb.ctrl_pressed and not mb.shift_pressed:
		return "temp"
	return ""


## A Shift or Ctrl click at `at` (tiles) within `radius` tiles, with a locomotive's window open:
## sent to the bridge (the stop there added, or a temporary stop there); true when it was one.
## `si`: the map's surface (0: the character's).
static func schedule_click(screen, mb: InputEventMouseButton, at: Vector2, radius: float, si := 0) -> bool:
	var k := click_kind(mb)
	if k == "" or screen == null or not screen.is_open() or str(screen.proto_type()) != "locomotive" or screen.model == null:
		return false
	if k == "add":
		var kind: Dictionary = load("res://scripts/ui/factorio/schedule_editor.gd").train_kind([])
		var rec: Dictionary = kind["new_record"].call("")
		var waits: Array = rec.get("wait_conditions", []) if rec.get("wait_conditions") is Array else []
		screen.model.train_add_stop_at(screen.unit, at, radius, waits, si)
	else:
		screen.model.train_temp_at(screen.unit, at, radius, si)
	return true


## The ground (tiles) under a point of the locomotive window's camera (train_window.gd), or null.
static func camera_ground(holder: SubViewportContainer, cam: Camera3D, local: Vector2) -> Variant:
	if cam == null or holder.get_child_count() == 0 or not (holder.get_child(0) is SubViewport) or holder.size.x <= 0 or holder.size.y <= 0:
		return null
	var vp := holder.get_child(0) as SubViewport
	var p := local * Vector2(vp.size) / holder.size
	var from := cam.project_ray_origin(p)
	var dir := cam.project_ray_normal(p)
	if absf(dir.y) < 0.0001:
		return null
	var t := -from.y / dir.y
	if t < 0.0:
		return null
	var hit := from + dir * t
	return Vector2(hit.x, hit.z)
