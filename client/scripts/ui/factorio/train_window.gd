extends RefCounted
## Factorio 2.1's locomotive and train stop windows (tools/ui_reference: entity_locomotive,
## entity_train_stop), for logic_windows.gd.
##
## Locomotive: the train's name strip with its colour, the status, a camera on the train where
## Factorio has the entity preview, "Drive remotely", the Automatic/Manual switch, then the Schedule
## and Fuel tabs. The schedule is Factorio's list (schedule_editor.gd). Ctrl+click on a station in
## "+ Add station"'s list sends the train there now as a temporary stop, as Ctrl+click on the map
## does in Factorio.
##
## Train stop: a wide window, the stop on the left (name strip with rename and colour, status,
## "Enable train limit" and "Priority (i)" with their notched sliders) and the tabs "Trains on the
## way (n)" / "Trains with this stop (n)" on the right, a card per train or Factorio's red banner.

const Switches := preload("res://scripts/switches.gd")
const TrainView := preload("res://scripts/ui/factorio/train_view.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const LogicKit := preload("res://scripts/ui/factorio/logic_kit.gd")
const EntityPanels := preload("res://scripts/ui/factorio/entity_panels.gd")
const ScheduleEditor := preload("res://scripts/ui/factorio/schedule_editor.gd")
const ScheduleDialogs := preload("res://scripts/ui/factorio/schedule_dialogs.gd")
const TrainsWindow := preload("res://scripts/ui/factorio/trains_window.gd")

## The tab last shown in a locomotive's and a train stop's window.
static var loco_tab := "schedule"
static var stop_tab := "on_the_way"
## R4: remote driving from the locomotive window and remote view (`--remote-drive=off` restores the disabled button).
static var remote_drive_on := not Switches.has("--remote-drive=off")
## The train stop window's map button (`--stop-map-button=off`: none, as before).
static var stop_map_button := not Switches.has("--stop-map-button=off")

## The "[2]" after a train group's name.
const GROUP_COUNT := Color8(128, 206, 240)
const STATE_TEXT := {
	"on_the_path": "On the way", "path_lost": "Path lost", "no_schedule": "No schedule", "no_path": "No path",
	"arrive_signal": "Arriving at signal", "wait_signal": "Waiting at signal", "arrive_station": "Arriving at station",
	"wait_station": "Waiting at station", "manual_control_stop": "Manually stopped", "manual_control": "Manually driving",
	"destination_full": "Destination full",
}


static func state_text(s: String) -> String:
	return STATE_TEXT.get(s, s.replace("_", " ").capitalize())


# --- locomotive ----------------------------------------------------------------------------------

static func locomotive(screen, last: Dictionary, body: VBoxContainer) -> void:
	var tr: Dictionary = last.get("tr") if last.get("tr") is Dictionary else {}
	# What refresh() updates in place: the schedule's wait (S5) and the status line (S6).
	screen.set_meta("wait_view", {})
	screen.set_meta("train_state", null)
	_state_line(screen, body, tr)
	var sched: Dictionary = tr.get("sched") if tr.get("sched") is Dictionary else {}
	var group := str(sched.get("group", ""))
	var sh := LogicKit.subheader()
	var head: HBoxContainer = sh[1]
	var name := group if group != "" else str(tr.get("name", ""))
	if name == "":
		name = Kit.entity_name(str(screen.proto_name))
	var title := RichText.text_label(name, "FHeading", Kit.WHITE)
	title.name = "TrainName"
	head.add_child(title)
	if group != "" and tr.has("gc"):
		# "[2]": how many trains the group has, in Factorio's blue.
		var count := Kit.label("[%d]" % int(tr["gc"]), "FHeading")
		count.name = "GroupCount"
		count.add_theme_color_override("font_color", GROUP_COUNT)
		count.tooltip_text = "Number of trains in this train group."
		count.mouse_filter = Control.MOUSE_FILTER_STOP
		head.add_child(count)
	var pencil := LogicKit.rename_button("Change train group", func() -> void: group_dialog(screen, tr))
	pencil.name = "ChangeGroup"
	head.add_child(pencil)
	if last.get("col") is Array:
		LogicKit.push_right(head, LogicKit.color_buttons(screen, last["col"]))
	var strip := LogicKit.bleed(sh[0])
	body.add_child(strip)
	body.move_child(strip, 0)
	body.add_child(camera(screen, tr, 396, 150))
	if tr.has("ctc"):
		# Factorio's checkbox under the colour: the locomotive takes the colour of the stop it is bound for.
		var copy := EntityPanels.checkbox("Use destination train stop color", int(tr["ctc"]) == 1,
			func(on: bool) -> void: screen.model.set_train_copy_color(screen.unit, on))
		copy.name = "UseStopColor"
		copy.tooltip_text = "The train will copy its color from the destination train stop, updated each time the train leaves a station."
		body.add_child(copy)
	var driving_this: bool = remote_drive_on and int(screen.remote_drive_unit) == screen.unit and screen.unit != 0
	var drive := MenuKit.button("Stop driving" if driving_this else "Drive remotely", "FGreenButton")
	drive.name = "DriveRemotely"
	drive.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if not remote_drive_on:
		drive.disabled = true
		drive.tooltip_text = "Not in the 3D client: get in the locomotive to drive it"
	elif driving_this:
		drive.tooltip_text = "Stop driving this train remotely"
		drive.pressed.connect(func() -> void:
			if screen.stop_remote_drive.is_valid():
				screen.stop_remote_drive.call())
	else:
		drive.tooltip_text = "Drive this train remotely from remote view"
		drive.pressed.connect(func() -> void:
			drive_remotely(screen, screen._last.get("tr") if screen._last.get("tr") is Dictionary else tr))
	body.add_child(drive)
	var manual := bool(tr.get("manual", false))
	var sw := LogicKit.switch("Automatic", "Manual", "right" if manual else "left",
		func(s: String) -> void: screen.model.set_train_automatic(screen.unit, s == "left"))
	sw.name = "TrainMode"
	body.add_child(sw)
	body.add_child(LogicKit.line())
	var tabs := HBoxContainer.new()
	tabs.add_theme_constant_override("separation", Kit.px(2))
	for t in [["schedule", "Schedule"], ["fuel", "Fuel"]]:
		var key: String = t[0]
		tabs.add_child(_tab(str(t[1]), loco_tab == key, func() -> void:
			loco_tab = key
			screen._rebuild_now()))
	body.add_child(tabs)
	if loco_tab == "fuel":
		body.add_child(LogicKit.fuel_row(screen))
	else:
		body.add_child(schedule(screen, tr))


static func _tab(text: String, on: bool, on_press: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.name = "Tab" + text.replace(" ", "")
	b.theme_type_variation = "FTab"
	b.toggle_mode = true
	b.button_pressed = on
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Kit.pxv(84, 32)
	b.add_theme_font_override("font", Kit.font("bold"))
	for c in ["font_pressed_color", "font_hover_pressed_color"]:
		b.add_theme_color_override(c, Kit.WHITE)
	b.pressed.connect(on_press)
	return b


## The camera on the train, where Factorio has the entity preview: the 3D world seen from above
## its front; machine_screen.gd keeps it over the train (meta "train_camera"). A click on it follows
## the train in remote view, as Factorio's train window does.
static func camera(screen, tr: Dictionary, w: int, h: int) -> Control:
	var frame: Control = EntityPanels._train_camera(screen, tr)
	var holder: SubViewportContainer = frame.get_child(0)
	holder.custom_minimum_size = Kit.pxv(w, h)  # the viewport follows (stretch)
	holder.name = "TrainCamera"
	holder.mouse_filter = Control.MOUSE_FILTER_STOP
	holder.tooltip_text = "Click: follow the train in remote view"
	if ScheduleDialogs.clicks:
		# core.cfg [gui-train] interaction-1 / -2: the locomotive window's minimap takes Factorio's
		# add-temporary-station (Control) and add-station (Shift) clicks (S4).
		holder.tooltip_text += "\nControl + Left-click: Insert a temporary stop.\nShift + Left-click: Add the selected stop to the schedule."
	holder.gui_input.connect(func(e: InputEvent) -> void:
		var mb := e as InputEventMouseButton
		if mb != null and mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			if ScheduleDialogs.click_kind(mb) != "":
				var cam = screen.get_meta("train_camera") if screen.has_meta("train_camera") else null
				var at = ScheduleDialogs.camera_ground(holder, cam as Camera3D, mb.position)
				if at is Vector2 and ScheduleDialogs.schedule_click(screen, mb, at, 1.5):
					holder.accept_event()
				return
			follow_train(screen, screen._last.get("tr") if screen._last.get("tr") is Dictionary else tr))
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return frame


## Remote view on the train, following the opened carriage (factorio_ui.gd's remote_follow).
static func follow_train(screen, tr: Dictionary) -> void:
	var pos = tr.get("pos")
	if not screen.remote_follow.is_valid() or not (pos is Array and (pos as Array).size() >= 2):
		return
	screen.remote_follow.call(screen.unit, Vector2(int(pos[0]), int(pos[1])) / 256.0)


## R4: starts remote driving the opened locomotive (factorio_ui.gd's start_remote_drive).
static func drive_remotely(screen, tr: Dictionary) -> void:
	if not remote_drive_on or not screen.remote_drive.is_valid():
		return
	var at := Vector2.ZERO
	var pos = tr.get("pos")
	if pos is Array and (pos as Array).size() >= 2:
		at = Vector2(int(pos[0]), int(pos[1])) / 256.0
	elif screen.target.has("x") and screen.target.has("y"):
		at = Vector2(int(screen.target["x"]), int(screen.target["y"])) / 256.0
	screen.remote_drive.call(screen.unit, at)


## Factorio's "Change train group" popup under the name strip: the group's name in a text box,
## the force's groups to pick from with their train counts, and the green tick. Enter or the tick
## moves this train into that group (a new name makes one, an empty one leaves its group); with
## Ctrl held the whole group is renamed instead, as Factorio's "Apply change" says.
static func group_dialog(screen, tr: Dictionary) -> void:
	var old: Node = screen.get_node_or_null("TrainGroupDialog")
	if old != null:
		old.queue_free()
		return
	var sched: Dictionary = tr.get("sched") if tr.get("sched") is Dictionary else {}
	var current := str(sched.get("group", ""))
	var pop := PanelContainer.new()
	pop.name = "TrainGroupDialog"
	pop.theme_type_variation = "FFrame"
	pop.top_level = true
	pop.z_index = 10
	var box := EntityPanels.column(6)
	pop.add_child(LogicKit.padded(box, 8, 6))
	var head := EntityPanels.row(8)
	head.add_child(Kit.label("Change train group", "FHeading"))
	var close := Kit.close_button()
	close.pressed.connect(func() -> void: pop.queue_free())
	LogicKit.push_right(head, close)
	box.add_child(head)
	var row := EntityPanels.row(6)
	var field := MenuKit.textbox(current, "[No group assigned]")
	field.name = "GroupField"
	field.custom_minimum_size.x = Kit.px(260)
	LogicKit.icon_textbox(field, screen, "train_group")
	row.add_child(field)
	var apply := func() -> void:
		var all := Input.is_key_pressed(KEY_CTRL) and current != ""
		Bridge.send({"t": "set_train_group", "u": screen.unit, "g": field.text.strip_edges(), "all": 1 if all else 0})
		pop.queue_free()
	field.text_submitted.connect(func(_t: String) -> void: apply.call())
	var ok := Button.new()
	ok.name = "ApplyGroup"
	ok.theme_type_variation = "FGreenButton"
	ok.custom_minimum_size = Kit.pxv(28, 28)
	ok.focus_mode = Control.FOCUS_NONE
	ok.tooltip_text = "Apply change\nHold Control while submitting to rename the entire group."
	var tick := GuiAssets.core_sprite("icons/mip/confirm.png")
	if tick != null:
		ok.icon = tick
		ok.expand_icon = true
		ok.add_theme_constant_override("icon_max_width", Kit.px(20))
	else:
		ok.text = "✔"
	ok.pressed.connect(apply)
	row.add_child(ok)
	box.add_child(row)
	# The force's groups, "[No group assigned]" first, each with its train count; the train's own
	# group is orange. A click puts its name in the box.
	var groups: Array = tr.get("groups") if tr.get("groups") is Array else []
	var frame := Kit.panel("FDeepFrame")
	var list := EntityPanels.column(0)
	list.name = "Groups"
	frame.add_child(list)
	var rows := 0
	for g in groups:
		if not (g is Array) or (g as Array).size() < 2:
			continue
		var gname := str(g[0])
		var b := Button.new()
		b.name = "Group_" + (gname if gname != "" else "none")
		b.toggle_mode = true
		b.focus_mode = Control.FOCUS_NONE
		b.button_pressed = gname == current
		b.custom_minimum_size = Kit.pxv(280, 28)
		var line := EntityPanels.row(6)
		line.set_anchors_preset(Control.PRESET_FULL_RECT)
		line.offset_left = Kit.px(8)
		line.offset_right = -Kit.px(8)
		line.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var ink := Kit.BLACK if gname == current else Kit.WHITE
		var nl: Control = RichText.text_label(gname, "", ink) if gname != "" else Kit.label("[No group assigned]")
		nl.set("vertical_alignment", VERTICAL_ALIGNMENT_CENTER)
		nl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var cl := Kit.label(str(int(g[1])))
		cl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		for l in [nl, cl]:
			l.add_theme_color_override("font_color", ink)
		line.add_child(nl)
		LogicKit.push_right(line, cl)
		b.add_child(line)
		var bg := StyleBoxFlat.new()
		bg.bg_color = LogicKit.ACTIVE if gname == current else Color8(36, 35, 36)
		var hover := bg.duplicate() as StyleBoxFlat
		hover.bg_color = LogicKit.ACTIVE.lightened(0.15) if gname == current else Color8(60, 59, 60)
		for state in ["normal", "pressed", "focus"]:
			b.add_theme_stylebox_override(state, bg)
		b.add_theme_stylebox_override("hover", hover)
		b.add_theme_stylebox_override("hover_pressed", hover)
		b.pressed.connect(func() -> void:
			field.text = gname
			field.grab_focus())
		list.add_child(b)
		rows += 1
	while rows < 4:  # Factorio's list keeps a few empty rows
		var empty := Control.new()
		empty.custom_minimum_size = Kit.pxv(280, 28)
		list.add_child(empty)
		rows += 1
	box.add_child(frame)
	screen.add_child(pop)
	var at: Vector2 = screen.get_global_rect().position + Vector2(Kit.px(12), Kit.px(84))
	pop.position = at
	field.grab_focus()
	field.select_all()


## S6: the status line in Factorio's words for what the train is doing (gui-train-state: "Heading to X
## [N m]", "Waiting at X", "No path to X"...), where the entity status ("Working") was; its dot stays.
## refresh() keeps the distance going. `--train-distance=off`: the entity status, as before.
static func _state_line(screen, body: VBoxContainer, tr: Dictionary) -> void:
	if not TrainsWindow.train_distance_on or body.get_child_count() == 0 or str(tr.get("state", "")) == "":
		return
	for row in body.get_child(0).get_children():
		if not (row is HBoxContainer):
			continue
		for c in row.get_children():
			if c is Label:
				var text := state_line(tr)
				var l := RichText.label(text)
				l.name = "TrainState"
				l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				l.set_meta("text", text)
				row.add_child(l)
				row.move_child(l, c.get_index())
				row.remove_child(c)
				c.queue_free()
				screen.set_meta("train_state", l)
				return


## The train's state as Factorio words it (trains_window.gd's state_text), from its window's `tr`: the
## stop it is at, else the one it is heading for, else (no path, destination full) the current record's.
static func state_line(tr: Dictionary, rich := true) -> String:
	var stop := str(tr.get("station", ""))
	if stop == "":
		stop = str(tr.get("dest", ""))
	var sched: Dictionary = tr.get("sched") if tr.get("sched") is Dictionary else {}
	var recs: Array = sched.get("records") if sched.get("records") is Array else []
	var cur := int(sched.get("current", 0))
	if stop == "" and cur >= 1 and cur <= recs.size() and recs[cur - 1] is Dictionary:
		stop = str((recs[cur - 1] as Dictionary).get("station", ""))
	return TrainsWindow.state_text({"state": str(tr.get("state", "")), "stop": stop, "dist": int(tr.get("dist", -1))}, rich)


## What changes all the time, without a rebuild (logic_windows.gd's refresh): the wait's progress on
## the schedule (S5) and the status line with its distance (S6).
static func refresh(screen, msg: Dictionary) -> void:
	var tr = msg.get("tr")
	if not (tr is Dictionary):
		return
	var view = screen.get_meta("wait_view") if screen.has_meta("wait_view") else null
	if view is Dictionary and not (view as Dictionary).is_empty():
		ScheduleEditor.show_wait(view, (tr as Dictionary).get("wp"))
	var line = screen.get_meta("train_state") if screen.has_meta("train_state") else null
	if is_instance_valid(line) and line is RichTextLabel:
		var text := state_line(tr)
		if str((line as RichTextLabel).get_meta("text", "")) != text:
			(line as RichTextLabel).set_meta("text", text)
			(line as RichTextLabel).clear()
			RichText.fill(line, text)


## The Schedule tab: whether the train is in a group, then Factorio's list (schedule_editor.gd).
static func schedule(screen, tr: Dictionary) -> Control:
	var box := EntityPanels.column(6)
	box.name = "Schedule"
	var sched: Dictionary = tr.get("sched") if tr.get("sched") is Dictionary else {}
	var in_group := str(sched.get("group", "")) != ""
	box.add_child(LogicKit.info_label("Train is in a group" if in_group else "Train is not in a group",
		"Any changes made to this schedule will be applied to all trains in the train group (ignoring any temporary stops).", "FHeading"))
	var stops: Array = tr.get("stops", []) if tr.get("stops") is Array else []
	if stops.is_empty() and screen.stop_names.is_valid():
		stops = screen.stop_names.call()
	var records: Array = (sched.get("records") as Array).duplicate(true) if sched.get("records") is Array else []
	var send := func(l: Array) -> void: screen.model.set_schedule(screen.unit, l)
	var kind := ScheduleEditor.train_kind(stops)
	# S7: the bridge's schedule stations no stop has (sx) and the names with disabled stops (sd).
	kind["missing"] = tr.get("sx") if tr.get("sx") is Array else []
	kind["disabled"] = tr.get("sd") if tr.get("sd") is Dictionary else {}
	kind["standing"] = int(tr.get("manual", 0)) == 1
	# S5: the current record's conditions go green as they are fulfilled (refresh() follows `tr.wp`).
	var wait := {"frames": [], "bar": null, "conditions": []}
	if ScheduleEditor.wait_progress_on:
		kind["wait"] = wait
		screen.set_meta("wait_view", wait)
	var frame := Kit.panel("FDeepFrame")
	var list := EntityPanels.column(4)
	ScheduleEditor.stripe(frame)
	frame.add_child(LogicKit.padded(list, 4, 4))
	ScheduleEditor.records(screen, list, records, int(sched.get("current", 0)), kind, true, send, "stations")
	if ScheduleEditor.wait_progress_on:
		ScheduleEditor.show_wait(wait, tr.get("wp"))
	list.add_child(ScheduleEditor.add_station(screen, records, kind, send, true))
	var interrupts: Array = (sched.get("interrupts") as Array).duplicate(true) if sched.get("interrupts") is Array else []
	ScheduleEditor.interrupts(screen, list, interrupts, kind, tr.get("ints") if tr.get("ints") is Array else [])
	box.add_child(frame)
	return box


# --- train stop ----------------------------------------------------------------------------------

## --stop-name-count=off: no "[n]" (stops with this name) after the stop's name, as before.
static var stop_name_count := not preload("res://scripts/switches.gd").has("--stop-name-count=off")


static func stop(screen, st: Dictionary, body: VBoxContainer) -> void:
	var cols := HBoxContainer.new()
	cols.add_theme_constant_override("separation", Kit.px(12))
	var left := EntityPanels.column(8)
	left.custom_minimum_size.x = Kit.px(300)
	cols.add_child(left)
	# The name strip: the name with its rename button, then the colour.
	var sh := LogicKit.subheader()
	var head: HBoxContainer = sh[1]
	var title := RichText.text_label(str(st.get("name", "")), "FHeading", Kit.WHITE)
	title.name = "StopName"
	head.add_child(title)
	var field := MenuKit.textbox(str(st.get("name", "")))
	field.name = "StopNameField"
	field.visible = false
	field.custom_minimum_size.x = Kit.px(170)
	var renamed := func(t: String, all: bool) -> void:
		field.release_focus()
		if t.strip_edges() != "":
			screen.model.set_stop(screen.unit, t.strip_edges(), -2, all)
	# (A box left by a click never renames every stop of the name, whatever key is held.)
	EntityPanels.send_text_when_left(field, func(t: String) -> void: renamed.call(t, Input.is_key_pressed(KEY_CTRL)),
		func(t: String) -> void: renamed.call(t, false),
		func() -> bool: return screen.picker != null and screen.picker.writes_into(field))
	LogicKit.icon_textbox(field, screen, "train_stop_name")
	head.add_child(field)
	if stop_name_count and st.has("named"):
		# "[3]": the stops with this name (the bridge's `named`), as the train group's count.
		var count := Kit.label("[%d]" % int(st["named"]), "FHeading")
		count.name = "StopCount"
		count.add_theme_color_override("font_color", GROUP_COUNT)
		count.tooltip_text = "The number of stops with this name."
		count.mouse_filter = Control.MOUSE_FILTER_STOP
		head.add_child(count)
	var rename := LogicKit.rename_button("Rename", func() -> void:
		title.visible = false
		field.visible = true
		field.grab_focus()
		field.select_all())
	rename.name = "Rename"
	head.add_child(rename)
	var colors := LogicKit.color_buttons(screen, screen._last.get("col", [255, 255, 255]))
	LogicKit.push_right(head, colors)
	var at = stop_on_map(screen)
	if at is Vector2:
		var show := LogicKit.tool_button("icons/mip/map.png", "Show on map",
			func() -> void: screen.remote_follow.call(0, at))
		show.name = "ShowOnMap"
		head.add_child(show)
	var strip := LogicKit.bleed(sh[0])
	strip.add_theme_constant_override("margin_right", 0)
	left.add_child(strip)
	# The status line and preview machine_screen.gd put first move into the left column.
	for c in body.get_children():
		body.remove_child(c)
		left.add_child(c)
	var limit := int(st.get("limit", -1))
	# Factorio greys the limit and the priority out while the circuit network sets them ("Set train limit",
	# "Set priority" with a wire on the stop); the circuit's signal rules there.
	var cb: Dictionary = st.get("cb") if st.get("cb") is Dictionary else {}
	var wired := int(cb.get("wired", 0)) == 1
	var circuit_limit := wired and int(cb.get("limit", 0)) == 1
	var circuit_pri := wired and int(cb.get("pri", 0)) == 1
	var lim_row := EntityPanels.row(8)
	var lim_slider := LogicKit.notched(0, maxi(10, limit), maxi(0, limit), limit >= 0,
		func(v: int) -> void: screen.model.set_stop(screen.unit, "", maxi(0, v)))
	lim_slider.name = "TrainLimit"
	lim_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var limited := EntityPanels.checkbox("Enable train limit", limit >= 0, func(on: bool) -> void:
		screen.model.set_stop(screen.unit, "", maxi(1, lim_slider.value) if on else -1))
	limited.custom_minimum_size.x = Kit.px(130)
	if circuit_limit:
		lim_slider.set_enabled(false)
		limited.disabled = true
	lim_row.add_child(limited)
	lim_row.add_child(lim_slider)
	left.add_child(lim_row)
	var pri_row := EntityPanels.row(8)
	var pri_label := LogicKit.info_label("Priority", "Higher priority train stop will be served first.\n(0 is the lowest, 255 the highest)")
	pri_label.custom_minimum_size.x = Kit.px(130)
	pri_row.add_child(pri_label)
	var pri := LogicKit.notched(0, 255, int(st.get("pri", 50)), true,
		func(v: int) -> void: screen.model.set_stop_settings(screen.unit, {"pri": clampi(v, 0, 255)}))
	pri.name = "Priority"
	if circuit_pri:
		pri.set_enabled(false)
	pri.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pri_row.add_child(pri)
	left.add_child(pri_row)
	cols.add_child(_stop_trains(screen, st))
	body.add_child(cols)


## Where the stop window's map button looks (tiles): where the stop was opened (`screen.target`, 1/256).
## null without a remote view, on another surface than the character's, while a train is driven from
## here (looking elsewhere would leave the drive), or with `--stop-map-button=off`.
static func stop_on_map(screen) -> Variant:
	var t: Dictionary = screen.target
	if not stop_map_button or not screen.remote_follow.is_valid() or int(screen.remote_drive_unit) != 0 or not t.has("x") or not t.has("y"):
		return null
	var si := int(t.get("si", 0))
	if si > 0 and si != int(screen.model.character_si):
		return null
	return Vector2(int(t["x"]), int(t["y"])) / 256.0


## The right side: the two tabs and a card per train, or Factorio's red banner.
static func _stop_trains(screen, st: Dictionary) -> Control:
	var right := EntityPanels.column(0)
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var trs: Array = st.get("trs") if st.get("trs") is Array else []
	var coming := trs.filter(func(t): return t is Array and t.size() >= 4 and int(t[2]) == 1)
	var tabs := HBoxContainer.new()
	tabs.add_theme_constant_override("separation", Kit.px(2))
	for t in [["on_the_way", "Trains on the way", coming.size()], ["with_stop", "Trains with this stop", trs.size()]]:
		var key: String = t[0]
		var b := _tab("%s (%d)" % [t[1], t[2]], stop_tab == key, func() -> void:
			stop_tab = key
			screen._rebuild_now())
		b.custom_minimum_size.x = Kit.px(150)
		tabs.add_child(b)
	right.add_child(tabs)
	var pane := Kit.panel("FDeepFrame")
	pane.size_flags_vertical = Control.SIZE_EXPAND_FILL
	pane.custom_minimum_size = Kit.pxv(636, 440)
	var inner := EntityPanels.column(0)
	pane.add_child(inner)
	var shown: Array = coming if stop_tab == "on_the_way" else trs
	if shown.is_empty():
		var banner := PanelContainer.new()
		var red := StyleBoxFlat.new()
		red.bg_color = Color8(110, 38, 38)
		red.content_margin_top = Kit.px(6)
		red.content_margin_bottom = Kit.px(6)
		banner.add_theme_stylebox_override("panel", red)
		var l := Kit.label("⚠ There are no trains on the way to this stop." if stop_tab == "on_the_way"
			else "⚠ There are no trains with this stop in their schedule.", "FHeading")
		l.add_theme_color_override("font_color", Kit.WHITE)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		banner.add_child(l)
		banner.name = "NoTrains"
		inner.add_child(banner)
	var grid := GridContainer.new()
	grid.columns = 3
	grid.name = "TrainCards"
	grid.add_theme_constant_override("h_separation", Kit.px(4))
	grid.add_theme_constant_override("v_separation", Kit.px(4))
	for t in shown:
		grid.add_child(_train_card(screen, t))
	inner.add_child(grid)
	right.add_child(pane)
	return right


## A train's card: a live view of the train from above (train_view.gd, as Factorio's minimap of
## it), its number, what it is doing, and whether it is coming here.
static func _train_card(screen, t: Array) -> Control:
	var card := Kit.panel("FShallowFrame")
	card.custom_minimum_size = Kit.pxv(206, 210)
	card.mouse_filter = Control.MOUSE_FILTER_STOP
	card.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var col := EntityPanels.column(4)
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var pad := LogicKit.padded(col, 8, 6)
	pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	card.add_child(pad)
	var view := TrainView.new()
	view.name = "View"
	view.mouse_filter = Control.MOUSE_FILTER_IGNORE
	view.custom_minimum_size = Kit.pxv(190, 110)
	var model = screen.get("model")
	var at := Vector2.ZERO
	var known := false
	if model != null:
		for tr in model.trains_overview:
			if int(tr["id"]) == int(t[0]):
				at = tr["position"]
				known = true
	var unit := int(t[3]) if t.size() >= 4 else 0
	view.show_train(unit, at)
	var tree: SceneTree = screen.get_tree() if screen.is_inside_tree() else null
	if tree != null:
		view.movers = tree.root.find_child("Movers", true, false)
		var up: Node = screen
		while up != null and up.get("map_cache") == null:
			up = up.get_parent()
		view.cache = up.get("map_cache") if up != null else null
	view.visible = known or unit != 0
	col.add_child(view)
	var title_lbl := Kit.label("Train %d" % int(t[0]), "FHeading")
	title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(title_lbl)
	if TrainsWindow.train_distance_on and t.size() >= 6:
		# S6: Factorio's words with the stop and the distance left ("Heading to X [N m]").
		var state := RichText.text_label(TrainsWindow.state_text({"state": str(t[1]), "stop": str(t[5]), "dist": int(t[4])}, true))
		state.name = "State"
		state.mouse_filter = Control.MOUSE_FILTER_IGNORE
		col.add_child(state)
	else:
		var state_lbl := Kit.label(state_text(str(t[1])))
		state_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		col.add_child(state_lbl)
	if int(t[2]) == 1:
		var here_lbl := LogicKit.grey("Heading here")
		here_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		col.add_child(here_lbl)
	card.tooltip_text = "Click to open Train %d on the map" % int(t[0])
	var click_unit := unit
	var click_at := at
	var on_card := func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and ev.pressed and ev.button_index == MOUSE_BUTTON_LEFT and click_unit > 0:
			var cb: Variant = screen.get("train_card_picked")
			if cb is Callable and (cb as Callable).is_valid():
				(cb as Callable).call(click_unit, click_at)
	card.gui_input.connect(on_card)
	card.name = "Train%d" % int(t[0])
	return card
