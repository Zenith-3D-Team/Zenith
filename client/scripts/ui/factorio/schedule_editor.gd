extends RefCounted
## Factorio 2.1's schedule list (style.lua's train_schedule_*), shared by a train's window
## (train_window.gd) and a platform hub's (space_panels.gd), which differ only in what `kind` says.
##
## Each stop is a train_schedule_station_frame: the go button, its name, the draggable space that
## reorders it, a narrow delete button. Under it each wait condition is a frame in Factorio's own
## words ("30 s passed", "Cargo [item] [<] [100]"), with AND / OR straddling the gap between two,
## then "+ Add wait condition". "+ Add station" closes the list; the interrupts follow, each folded
## to a row that opens to its "When:" conditions and targets.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const LogicKit := preload("res://scripts/ui/factorio/logic_kit.gd")
const EntityPanels := preload("res://scripts/ui/factorio/entity_panels.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const SignalKit := preload("res://scripts/ui/factorio/signal_kit.gd")
const ScheduleDialogs := preload("res://scripts/ui/factorio/schedule_dialogs.gd")

## The space left of the wait conditions, where AND / OR sits.
const GUTTER := 100
## train_schedule_comparison_type_frame's left_margin, and its button.
const AND_OR_LEFT := 28
const AND_OR_SIZE := Vector2(56, 28)
## The list's rows, as train_schedule_scroll_pane's background tiles them (the frame plus a gap of 4).
const FRAME_HEIGHT := 32
## What each kind of wait says before its value, where that isn't the name it is added by.
const WAIT_WORDS := {"item_count": "Cargo", "fluid_count": "Fluid", "circuit": "Circuit",
	"fuel_item_count_all": "Fuel (all)", "fuel_item_count_any": "Fuel (any)"}
const REQUEST_WAITS := ["request_satisfied", "request_not_satisfied"]
const INTERRUPTS_TIP := "Interrupts are conditions that can be added to schedules.\nTheir configuration is shared globally between all trains or space platforms."
const WHEN_TIP := "When the conditions are met, the interrupt will activate and append all the targets to the schedule as temporary stops."
const TARGETS_TIP := "The target stops of this interrupt."
const INSIDE_TIP := "By default, an interrupt cannot trigger while another interrupt is being executed. This option disables this behavior, allowing the interrupt to trigger while another interrupt is in progress."

## --interrupt-window=off: an interrupt opens in place under its row, as before. On: in a window of its own
## beside the schedule's ("Edit interrupt", gui-interrupts.edit-interrupt), one at a time.
static var interrupt_window := not preload("res://scripts/switches.gd").has("--interrupt-window=off")
## Interrupts shown open, by name (folded otherwise; kept while the window is rebuilt).
static var open_interrupts := {}

## S5: Factorio colours the wait conditions of the stop a train waits at as they are fulfilled: a
## condition's frame fills with the partly fulfilled colour (orange since 2.0.67) as far as it has come
## and is green once it is (train_schedule_fullfilled_condition_frame, its draggable space and delete
## button green too); the station's bar gets a strip of the whole wait's progress, by Factorio's AND / OR.
## `--wait-progress=off`: none of it, as before.
static var wait_progress_on := Switches.on("--wait-progress")
## The two colours, as the atlas's fulfilled and partially fulfilled frames have them (the bar's strip).
const FULFILLED := Color8(0, 199, 88)
const PARTLY_FULFILLED := Color8(220, 146, 32)


## --schedule-stripes=off: the schedule list's frame stays plain, as before.
static var stripes_on := Switches.on("--schedule-stripes")


## train_schedule_scroll_pane's background: rows of dark tiles behind the list, one a row's height and
## the gap apart, in columns of 28 (the go button), 56 (AND / OR) and the rest.
static func stripe(frame: PanelContainer) -> void:
	if stripes_on:
		frame.draw.connect(_draw_tiles.bind(frame))


static func _draw_tiles(frame: PanelContainer) -> void:
	var tile := Kit.style("schedule_tile")
	var gap := float(Kit.px(4))
	var h := float(Kit.px(FRAME_HEIGHT))
	var y := gap
	while y + h <= frame.size.y - gap:
		var x := gap
		for w in [28, 56]:
			tile.draw(frame.get_canvas_item(), Rect2(x, y, Kit.px(w), h))
			x += Kit.px(w) + gap
		tile.draw(frame.get_canvas_item(), Rect2(x, y, maxf(0.0, frame.size.x - gap - x), h))
		y += h + gap


## A train's: `stops` are the station names to pick from.
static func train_kind(stops: Array) -> Dictionary:
	return {"stops": stops, "waits": EntityPanels.WAIT_TYPES, "new_wait": EntityPanels._new_wait,
		"add_wait": "+ Add wait condition", "temporary": true, "unload": false,
		"stop_text": func(n: String) -> String: return n, "stop_icon": Callable(),
		"new_record": func(n: String) -> Dictionary: return {"station": n, "wait_conditions": [{"type": "time", "compare_type": "or", "ticks": 30 * 60}]}}


## A wide grey button opening a list (Factorio's "+ Add station" and "+ Add wait condition").
static func menu_button(text: String, items: Array) -> MenuButton:
	var b := MenuButton.new()
	b.text = text
	b.flat = false
	b.theme_type_variation = "Button"
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.custom_minimum_size.y = Kit.px(36)
	b.focus_mode = Control.FOCUS_NONE
	var p := b.get_popup()
	for i in items.size():
		p.add_item(str(items[i]), i)
	return b


## What picking item k does (pick(k, ctrl held)); kept as the button's "pick" meta for tests.
static func on_pick(b: MenuButton, pick: Callable) -> void:
	b.set_meta("pick", pick)
	b.get_popup().id_pressed.connect(func(id: int) -> void: pick.call(id, Input.is_key_pressed(KEY_CTRL)))


## train_schedule_delete_button: a narrow dark button with a cross.
static func delete_button(tip: String, on_press: Callable) -> Button:
	var b := Button.new()
	b.theme_type_variation = "FDarkButton"
	b.custom_minimum_size = Kit.pxv(16, 28)
	b.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	b.focus_mode = Control.FOCUS_NONE
	b.tooltip_text = tip
	var cross := GuiAssets.core_sprite("icons/close.png")
	if cross != null:
		b.icon = cross
		b.expand_icon = true
		b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.add_theme_constant_override("icon_max_width", Kit.px(12))
		b.add_theme_constant_override("h_separation", 0)
	else:
		b.text = "×"
	b.pressed.connect(on_press)
	return b


## `list` with entry `from` moved to where entry `to` is.
static func reorder(list: Array, from: int, to: int) -> Array:
	var l := list.duplicate(true)
	if from >= 0 and from < l.size() and to >= 0 and to < l.size() and from != to:
		var moved = l.pop_at(from)
		l.insert(to, moved)
	return l


## Moves the entry drawn as row `from` to where the one drawn as row `to` is. `rows` are the entries as they
## were drawn: `list` may have changed since (see records()). False when either is gone.
static func move_row(list: Array, rows: Array, from: int, to: int) -> bool:
	if from < 0 or from >= rows.size() or to < 0 or to >= rows.size():
		return false
	var a := EntityPanels.place_of(list, rows[from])
	var b := EntityPanels.place_of(list, rows[to])
	if a < 0 or b < 0 or a == b:
		return false
	list.insert(b, list.pop_at(a))
	return true


## draggable_space_in_train_schedule, which drags its row; `row` takes a drop from the same `path`.
static func _grip(row: Control, path: String, index: int, on_move: Callable) -> Control:
	var grip := Kit.panel("FDraggable")
	grip.custom_minimum_size = Kit.pxv(60, 28)
	grip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grip.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	grip.mouse_default_cursor_shape = Control.CURSOR_DRAG
	grip.tooltip_text = "Drag to reorder"
	var drag := func(_at: Vector2) -> Variant:
		var preview := Kit.panel("FDraggable")
		preview.custom_minimum_size = Vector2(row.size.x, Kit.px(FRAME_HEIGHT))
		preview.modulate = Color(1, 1, 1, 0.7)
		grip.set_drag_preview(preview)
		return {"f3d_schedule": path, "from": index}
	var can := func(_at: Vector2, data: Variant) -> bool:
		return data is Dictionary and str(data.get("f3d_schedule", "")) == path and int(data.get("from", -1)) != index
	var drop := func(_at: Vector2, data: Variant) -> void: on_move.call(int(data["from"]), index)
	grip.set_drag_forwarding(drag, can, drop)
	row.set_drag_forwarding(Callable(), can, drop)
	row.set_meta("drop", drop)
	return grip


## Each record: its frame, then its wait conditions and "+ Add wait condition". `path` tells this
## list's rows from another's for dragging. With `kind.wait` (S5, train_window.gd) the current record's
## bar and condition frames are kept there for show_wait().
## `recs` is the window's own list: every change goes into it, and on_change gets it whole. A change made before
## the game's answer rebuilds the list, or while a number box holds that back, so starts from what is set by then
## and not from what was first drawn (a station taken out came back with the next number).
static func records(screen, list: VBoxContainer, recs: Array, current: int, kind: Dictionary, can_go: bool, on_change: Callable, path: String) -> void:
	var wait: Dictionary = kind["wait"] if kind.get("wait") is Dictionary else {}
	var rows := recs.duplicate()
	var heading := [current]
	# When a stop was moved or removed it goes on to the same one: the bridge sees to that, but one before 0.3.4 keeps
	# the index alone. That one takes this as Go, so it isn't sent for a manual train or a paused platform (`kind.standing`).
	var stay_bound := func() -> void:
		var at := EntityPanels.place_of(recs, rows[current - 1]) + 1 if can_go and current >= 1 and current <= rows.size() else 0
		if at > 0 and at != heading[0]:
			heading[0] = at
			if not bool(kind.get("standing", false)):
				screen.model.train_go(screen.unit, at, true)
	for i in recs.size():
		var rec: Dictionary = recs[i] if recs[i] is Dictionary else {}
		var temporary := bool(rec.get("temporary", false))
		var bar := Kit.panel("FTemporaryStation" if temporary else "FShallowFrame")
		bar.custom_minimum_size.y = Kit.px(FRAME_HEIGHT)
		bar.name = "StopRow%d" % (i + 1)
		var r := EntityPanels.row(4)
		bar.add_child(LogicKit.padded(r, 2, 2))
		if can_go:
			r.add_child(_go_button(screen, i + 1, current))
		var station := str(rec.get("station", ""))
		if kind["stop_icon"].is_valid():
			var icon := TextureRect.new()
			icon.texture = kind["stop_icon"].call(station)
			icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			icon.custom_minimum_size = Kit.pxv(24, 24)
			icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			r.add_child(icon)
		var title: String = kind["stop_text"].call(station) if rec.has("station") else "Rail %s" % str(rec.get("rail", ""))
		var name := RichText.text_label("Temporary: %s" % title if temporary else title)
		name.name = "Station%d" % (i + 1)
		name.set("vertical_alignment", VERTICAL_ALIGNMENT_CENTER)
		r.add_child(name)
		var edit := func(key: String, value) -> void:
			if EntityPanels.place_of(recs, rec) < 0:
				return
			rec[key] = value
			on_change.call(recs)
		if ScheduleDialogs.picker:
			# "Change station" (S3): the train's own schedule through the bridge (its waits kept there),
			# a platform's and an interrupt's targets as an edit; the train's own red when no stop has it (S7).
			var own: bool = can_go and bool(kind.get("temporary", false))
			var change := func(n: String) -> void:
				if own:
					var at := EntityPanels.place_of(recs, rec)
					if at >= 0:
						screen.model.set_record_station(screen.unit, at + 1, n)
						rec["station"] = n
						rec.erase("rail")
					return
				rec.erase("rail")
				edit.call("station", n)
			ScheduleDialogs.station_label(screen, name, station, kind, own and rec.has("station"), change)
		if kind["unload"]:
			var unload := EntityPanels.checkbox("Unload", bool(rec.get("allows_unloading", true)), func(on: bool) -> void: edit.call("allows_unloading", on))
			unload.tooltip_text = "Allow unloading cargo at this stop."
			r.add_child(unload)
		var move := func(from: int, to: int) -> void:
			if move_row(recs, rows, from, to):
				on_change.call(recs)
				stay_bound.call()
		r.add_child(_grip(bar, path, i, move))
		var remove := delete_button("Remove this station", func() -> void:
			if EntityPanels.take_out(recs, rec):
				on_change.call(recs)
				stay_bound.call())
		remove.name = "Remove%d" % (i + 1)
		r.add_child(remove)
		list.add_child(bar)
		var set_waits := func(w: Array) -> void: edit.call("wait_conditions", w)
		var conditions: Array = rec.get("wait_conditions", []) if rec.get("wait_conditions") is Array else []
		var tracked: Dictionary = {}
		if not wait.is_empty() and i + 1 == current:
			tracked = wait
			wait["bar"] = bar
			wait["conditions"] = conditions
			bar.draw.connect(_draw_strip.bind(bar))
		waits(screen, list, conditions, kind, set_waits, str(kind["add_wait"]), "%s:%d" % [path, i], tracked)


static func _go_button(screen, position: int, current: int) -> Button:
	var go := Button.new()
	go.name = "Go%d" % position
	go.custom_minimum_size = Kit.pxv(28, 28)
	go.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	go.focus_mode = Control.FOCUS_NONE
	go.toggle_mode = true
	go.button_pressed = position == current
	go.tooltip_text = "The train is going here" if position == current else "Go to this station now"
	var icon := GuiAssets.core_sprite("icons/mip/stop.png" if position == current else "icons/mip/play.png")
	if icon != null:
		go.icon = icon
		go.expand_icon = true
		go.add_theme_constant_override("icon_max_width", Kit.px(16))
	else:
		go.text = "■" if position == current else "▶"
	go.pressed.connect(func() -> void: screen.model.train_go(screen.unit, position))
	return go


## Wait conditions: each in its frame, an AND / OR button straddling the gap before each one after
## the first, then the add button. `wait` (records()'s, S5) keeps the frames for show_wait().
static func waits(screen, list: VBoxContainer, conditions: Array, kind: Dictionary, on_change: Callable, add_text: String, path: String,
		wait: Dictionary = {}) -> void:
	var rows := conditions.duplicate()
	for i in conditions.size():
		var w: Dictionary = conditions[i] if conditions[i] is Dictionary else {}
		var r := EntityPanels.row(4)
		var gutter := Control.new()
		gutter.custom_minimum_size.x = Kit.px(GUTTER)
		gutter.mouse_filter = Control.MOUSE_FILTER_IGNORE
		if i > 0:
			var and_or := MenuKit.button(str(w.get("compare_type", "and")).to_upper())
			and_or.size = Kit.pxv(AND_OR_SIZE.x, AND_OR_SIZE.y)
			and_or.position = Vector2(Kit.px(AND_OR_LEFT), -Kit.px(16))
			and_or.name = "AndOr%d" % (i + 1)
			and_or.tooltip_text = "AND: both must hold · OR: either"
			and_or.pressed.connect(func() -> void:
				w["compare_type"] = "or" if str(w.get("compare_type", "and")) == "and" else "and"
				if EntityPanels.place_of(conditions, w) >= 0:
					on_change.call(conditions))
			gutter.add_child(and_or)
		r.add_child(gutter)
		var changed := func(_w) -> void:
			if EntityPanels.place_of(conditions, w) >= 0:
				on_change.call(conditions)
		var frame := Kit.panel("FShallowFrame")
		frame.custom_minimum_size.y = Kit.px(FRAME_HEIGHT)
		frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var inside := EntityPanels.row(4)
		var shown := condition(screen, w, kind, changed)
		_compact(shown)
		inside.add_child(shown)
		var move := func(from: int, to: int) -> void:
			if move_row(conditions, rows, from, to):
				on_change.call(conditions)
		var grip := _grip(frame, path, i, move)
		inside.add_child(grip)
		var remove := delete_button("Remove this condition", func() -> void:
			if EntityPanels.take_out(conditions, w):
				on_change.call(conditions))
		inside.add_child(remove)
		frame.add_child(LogicKit.padded(inside, 2, 2))
		if not wait.is_empty():
			frame.name = "Wait%d" % (i + 1)
			frame.set_meta("grip", grip)
			frame.set_meta("delete", remove)
			frame.draw.connect(_draw_fill.bind(frame))
			(wait["frames"] as Array).append(frame)
		r.add_child(frame)
		list.add_child(r)
	var add_row := EntityPanels.row(4)
	var gap := Control.new()
	gap.custom_minimum_size.x = Kit.px(GUTTER)
	add_row.add_child(gap)
	var add := menu_button(add_text, kind["waits"].map(func(p): return str(p[1])))
	add.name = "AddWait"
	var pick := func(k: int, _temporary: bool) -> void:
		conditions.append(kind["new_wait"].call(str(kind["waits"][k][0]), "and"))
		on_change.call(conditions)
	on_pick(add, pick)
	add_row.add_child(add)
	list.add_child(add_row)


## S5: the wait's progress (`tr.wp`: each condition's in thousandths, -1 where the bridge can't tell)
## on the frames and the bar records() kept in `wait`.
static func show_wait(wait: Dictionary, wp) -> void:
	var list: Array = wp if wp is Array else []
	var frames: Array = wait.get("frames", []) if wait.get("frames") is Array else []
	for i in frames.size():
		if is_instance_valid(frames[i]):
			set_progress(frames[i], float(list[i]) / 1000.0 if i < list.size() else -1.0)
	var bar = wait.get("bar")
	if is_instance_valid(bar):
		var conditions: Array = wait.get("conditions", []) if wait.get("conditions") is Array else []
		(bar as Control).set_meta("progress", overall(conditions, list))
		(bar as Control).queue_redraw()


## One condition's frame at progress p (0-1; < 0 not known): green once fulfilled, with its draggable
## space and delete button; the partly fulfilled fill (_draw_fill) on the way.
static func set_progress(frame: PanelContainer, p: float) -> void:
	frame.set_meta("progress", p)
	var done := p >= 1.0
	frame.theme_type_variation = "FFulfilledCondition" if done else "FShallowFrame"
	var grip = frame.get_meta("grip") if frame.has_meta("grip") else null
	if is_instance_valid(grip) and grip is PanelContainer:
		(grip as PanelContainer).theme_type_variation = "FFulfilledDraggable" if done else "FDraggable"
	var remove = frame.get_meta("delete") if frame.has_meta("delete") else null
	if is_instance_valid(remove) and remove is Button:
		if done:
			(remove as Button).add_theme_stylebox_override("normal", Kit.style("fulfilled_delete"))
		else:
			(remove as Button).remove_theme_stylebox_override("normal")
	frame.queue_redraw()


## How far the whole wait has come by Factorio's AND / OR: the conditions joined by AND make a group,
## the groups are joined by OR (the wiki's disjunctive normal form; the first condition's own AND / OR
## counts for nothing). A group is as far as its least fulfilled condition, the wait as its best group.
## -1 when it can't be told: a group with a condition the bridge can't read, unless another group is done.
static func overall(conditions: Array, wp: Array) -> float:
	if conditions.is_empty() or wp.is_empty():
		return -1.0
	var best := -1.0
	var unknown := false
	var group := 1.0
	var group_known := true
	for i in conditions.size():
		var w: Dictionary = conditions[i] if conditions[i] is Dictionary else {}
		if i > 0 and str(w.get("compare_type", "and")) == "or":
			if group_known:
				best = maxf(best, group)
			else:
				unknown = true
			group = 1.0
			group_known = true
		var p := float(wp[i]) / 1000.0 if i < wp.size() else -1.0
		if p < 0.0:
			group_known = false
		else:
			group = minf(group, p)
	if group_known:
		best = maxf(best, group)
	else:
		unknown = true
	if best >= 1.0:
		return 1.0
	return -1.0 if unknown else best


## The partly fulfilled colour filling a condition's frame as far as it has come (drawn over the frame,
## under its contents).
static func _draw_fill(frame: PanelContainer) -> void:
	var p := float(frame.get_meta("progress", -1.0))
	if p <= 0.0 or p >= 1.0:
		return
	var w := clampf(frame.size.x * p, minf(Kit.px(16), frame.size.x), frame.size.x)
	Kit.style("partially_fulfilled_condition").draw(frame.get_canvas_item(), Rect2(0, 0, w, frame.size.y))


## The station bar's strip: the whole wait's progress along its bottom edge.
static func _draw_strip(bar: Control) -> void:
	var p := float(bar.get_meta("progress", -1.0))
	if p <= 0.0:
		return
	var h := float(Kit.px(3))
	bar.draw_rect(Rect2(0, bar.size.y - h, bar.size.x * minf(p, 1.0), h), FULFILLED if p >= 1.0 else PARTLY_FULFILLED)


static func _name_of(kind: Dictionary, t: String) -> String:
	for p in kind["waits"]:
		if p[0] == t:
			return str(p[1])
	return t.replace("_", " ").capitalize()


## One wait condition in Factorio's words. Changes go into `w`; on_change(w).
static func condition(screen, w: Dictionary, kind: Dictionary, on_change: Callable) -> Control:
	var r := EntityPanels.row(4)
	var t := str(w.get("type", "time"))
	var set_field := func(key: String, value) -> void:
		w[key] = value
		on_change.call(w)
	if t == "time" or t == "inactivity":
		var secs := int(w.get("ticks", 0)) / 60
		if ScheduleDialogs.slider:
			# Factorio's "30 s" button opening the slider (S8), then core.cfg's passed / of-inactivity.
			r.add_child(ScheduleDialogs.wait_time_button(screen, secs, func(v: int) -> void: set_field.call("ticks", maxi(0, v) * 60)))
			r.add_child(_word("passed" if t == "time" else "of inactivity"))
			return r
		r.add_child(EntityPanels.dark_number_box(secs, func(v: int) -> void: set_field.call("ticks", maxi(0, v) * 60), 56))
		# core.cfg's time-condition / inactivity-condition: "__1__ second(s) passed" / "second(s) of inactivity".
		r.add_child(_word(("second" if secs == 1 else "seconds") + (" passed" if t == "time" else " of inactivity")))
		return r
	r.add_child(_word(str(WAIT_WORDS.get(t, _name_of(kind, t)))))
	if t in EntityPanels.CONDITION_WAITS:
		var cond: Dictionary = (w.get("condition") as Dictionary).duplicate(true) if w.get("condition") is Dictionary else {"comparator": "<", "constant": 0}
		var kinds := signal_kinds(t, kind)
		r.add_child(EntityPanels._condition_editor(screen, cond, kinds, func(c: Dictionary) -> void: set_field.call("condition", c)))
	elif t in EntityPanels.STATION_WAITS:
		var names: Array = kind["stops"].duplicate()
		var current := str(w.get("station", ""))
		if current != "" and not names.has(current):
			names.push_front(current)
		var pick := MenuKit.dropdown(names.map(func(n): return [n, n]), current)
		pick.custom_minimum_size.x = Kit.px(140)
		RichText.decorate_items(pick, names)
		pick.item_selected.connect(func(i: int) -> void: set_field.call("station", str(names[i])))
		r.add_child(pick)
	elif t in REQUEST_WAITS:
		var cond: Dictionary = w.get("condition") if w.get("condition") is Dictionary else {}
		var set_item := func(_type: String, item: String) -> void:
			set_field.call("condition", {"name": item, "quality": str(cond.get("quality", "normal"))} if item != "" else {})
		r.add_child(EntityPanels.choose_slot(screen, EntityPanels._signal_name(cond), ["item"], set_item, "Item"))
	elif t == "any_planet_import_zero":
		var planets: Array = kind["stops"].duplicate()
		planets.push_front("")
		var pick := MenuKit.dropdown(planets.map(func(n): return [kind["stop_text"].call(str(n)) if str(n) != "" else "Any planet", n]), str(w.get("planet", "")))
		pick.custom_minimum_size.x = Kit.px(150)
		pick.item_selected.connect(func(k: int) -> void: set_field.call("planet", str(planets[k])))
		r.add_child(pick)
	elif t == "damage_taken":
		r.add_child(EntityPanels.dark_number_box(int(w.get("damage", 0)), func(v: int) -> void: set_field.call("damage", maxi(0, v)), 70))
	return r


## Fits a condition's slots, boxes and dropdowns to its frame (train_schedule_item_select_button,
## and the rest of the row, are 28 high; the windows' own are taller).
static func _compact(node: Node) -> void:
	for c in node.get_children():
		if c is Slot:
			(c as Slot).custom_minimum_size = Kit.pxv(28, 28)
			(c as Slot).icon_px = 24
		elif c is LineEdit or c is OptionButton:
			(c as Control).custom_minimum_size.y = Kit.px(28)
		_compact(c)


static func _word(text: String) -> Label:
	var l := Kit.label(text)
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return l


static func add_station(screen, recs: Array, kind: Dictionary, on_change: Callable, can_go: bool, text := "+ Add station") -> Control:
	var stops: Array = kind["stops"]
	if ScheduleDialogs.picker:
		# Factorio's "Add station" window (S3). A train's own schedule adds through the bridge (the
		# records as they are then, not as this list last had them); a platform's and an interrupt's
		# targets as an edit.
		var allowed: bool = can_go and kind["temporary"]
		var pick_name := func(n: String, temporary: bool) -> void:
			if temporary and allowed:
				screen.model.train_go_to_station(screen.unit, n)
			elif can_go and kind["temporary"]:
				var rec: Dictionary = kind["new_record"].call(n)
				screen.model.train_add_stop(screen.unit, n, rec.get("wait_conditions", []) if rec.get("wait_conditions") is Array else [])
				recs.append(rec)  # (a change made before the game's answer sends it too)
			else:
				recs.append(kind["new_record"].call(n))
				on_change.call(recs)
		return ScheduleDialogs.add_station_button(screen, kind, allowed, pick_name, text)
	var add := menu_button(text, stops.map(func(n): return kind["stop_text"].call(str(n))))
	add.name = "AddStation"
	if kind["stop_icon"].is_valid():
		for i in stops.size():
			add.get_popup().set_item_icon(i, kind["stop_icon"].call(str(stops[i])))
			add.get_popup().set_item_icon_max_width(i, Kit.px(20))
	else:
		RichText.decorate_items(add.get_popup(), stops)
	var temporary_allowed: bool = can_go and kind["temporary"]
	add.tooltip_text = "Control + Left-click: insert a temporary stop" if temporary_allowed else ""
	add.disabled = stops.is_empty()
	var pick := func(k: int, temporary: bool) -> void:
		if k < 0 or k >= stops.size():
			return
		if temporary and temporary_allowed:
			screen.model.train_go_to_station(screen.unit, str(stops[k]))
			return
		recs.append(kind["new_record"].call(str(stops[k])))
		on_change.call(recs)
	on_pick(add, pick)
	return add


## The "Interrupts (i)" strip, each interrupt's row (open or fold, name with its rename button,
## drag, remove), the open ones' conditions and targets, and "+ Add interrupt", which opens Factorio's
## "Add interrupt" dialog. Interrupts are the force's, one per name (S2): `names` are the force's
## (the bridge's `ints`), editing one here edits it for every train or platform that has it.
static func interrupts(screen, list: VBoxContainer, all: Array, kind: Dictionary, names: Array = []) -> void:
	var strip := LogicKit.subheader()
	(strip[1] as HBoxContainer).add_child(LogicKit.info_label("Interrupts", INTERRUPTS_TIP, "FHeading"))
	list.add_child(strip[0])
	# Interrupts added here come as the force has them, if it has one of that name, and only the game's answer shows
	# their conditions and targets. Sent again before it, one would count as emptied, for every train that has it: it
	# is taken out first, so that the bridge takes it for a new one again.
	var added := {}
	var send := func(l: Array) -> void:
		if not added.is_empty():
			screen.model.set_interrupts(screen.unit, l.filter(func(it) -> bool: return not (it is Dictionary and added.has(str(it.get("name", ""))))))
		screen.model.set_interrupts(screen.unit, l)
	var add_named := func(n: String) -> void:
		all.append({"name": n, "conditions": [], "targets": [], "inside_interrupt": false})
		send.call(all)
		added[n] = true
	var known := known_names(all, names)
	var rows := all.duplicate()
	drop_edit_window(screen)
	var edited := false
	for i in all.size():
		var it: Dictionary = all[i] if all[i] is Dictionary else {}
		var iname := str(it.get("name", ""))
		var open := bool(open_interrupts.get(iname, false))
		var bar := Kit.panel("FShallowFrame")
		bar.custom_minimum_size.y = Kit.px(FRAME_HEIGHT)
		bar.name = "Interrupt%d" % (i + 1)
		var r := EntityPanels.row(4)
		bar.add_child(LogicKit.padded(r, 2, 2))
		var toggle := func() -> void:
			if interrupt_window:
				open_interrupts.clear()
			open_interrupts[iname] = not open
			screen._rebuild_now()
		var tip := "Collapse" if open else "Expand"
		if interrupt_window:
			tip = "Close" if open else "Edit interrupt"
		var fold := LogicKit.tool_button("icons/mip/collapse.png" if open else "icons/mip/expand.png", tip, toggle, "FDarkButton")
		fold.name = "Fold%d" % (i + 1)
		r.add_child(fold)
		var title := RichText.text_label(iname, "FHeading")
		title.set("vertical_alignment", VERTICAL_ALIGNMENT_CENTER)
		r.add_child(title)
		if shared_list:
			_rename_controls(screen, r, title, iname, known, i + 1)
		r.add_child(_grip(bar, "interrupts", i, func(from: int, to: int) -> void:
			if move_row(all, rows, from, to):
				send.call(all)))
		r.add_child(delete_button("Remove this interrupt", func() -> void:
			if EntityPanels.take_out(all, it):
				send.call(all)))
		list.add_child(bar)
		if not open:
			continue
		var edit := func(key: String, value) -> void:
			if EntityPanels.place_of(all, it) >= 0:
				it[key] = value
				send.call(all)
		var ikind := interrupt_kind(kind, it)
		var into := list
		if interrupt_window:
			if edited:
				continue
			edited = true
			into = _edit_window(screen, iname)
		into.add_child(LogicKit.info_label("When:", WHEN_TIP, "FHeading"))
		var conditions: Array = it.get("conditions", []) if it.get("conditions") is Array else []
		waits(screen, into, conditions, ikind, func(w: Array) -> void: edit.call("conditions", w), "+ Add interrupt condition", "interrupt:%d:when" % i)
		into.add_child(LogicKit.info_label("Targets", TARGETS_TIP, "FHeading"))
		var targets: Array = it.get("targets", []) if it.get("targets") is Array else []
		var set_targets := func(t: Array) -> void: edit.call("targets", t)
		records(screen, into, targets, 0, ikind, false, set_targets, "interrupt:%d:targets" % i)
		into.add_child(add_station(screen, targets, ikind, set_targets, false, "+ Add interrupt station"))
		if bool(ikind.get("wildcards", false)):
			into.add_child(typed_station(screen, targets, ikind, set_targets))
		into.add_child(LogicKit.info_checkbox("Allow interrupting other interrupts", INSIDE_TIP, bool(it.get("inside_interrupt", false)),
			func(on: bool) -> void: edit.call("inside_interrupt", on)))
	if not shared_list:
		_old_add_interrupt(list, all, add_named)
		return
	var near: Array = []  # the button, for the dialog to open under it (a lambda keeps a copy of a local)
	var add := LogicKit.wide_button("+ Add interrupt", func() -> void: add_dialog(screen, all, known, add_named, near[0] if not near.is_empty() else null))
	near.append(add)
	add.custom_minimum_size.y = Kit.px(36)
	add.name = "AddInterrupt"
	list.add_child(add)


## Takes the "Edit interrupt" window down, keeping where it was and how far it was scrolled for the
## rebuild that puts it back (machine_screen.gd drops it before every rebuild and when it closes).
static func drop_edit_window(screen) -> void:
	var old: Node = screen.get_node_or_null("InterruptEditDialog")
	if old == null:
		return
	var scroll := old.find_child("InterruptScroll", true, false) as ScrollContainer
	screen.set_meta("interrupt_edit", [(old as Control).position, scroll.scroll_vertical if scroll != null else 0])
	screen.remove_child(old)
	old.queue_free()


## The "Edit interrupt" window, a child of the screen (so typing in it holds rebuilds back, as in the
## schedule): its title bar and a scrolling list, which is returned for the interrupt's rows.
static func _edit_window(screen, iname: String) -> VBoxContainer:
	var kept: Array = screen.get_meta("interrupt_edit") if screen.has_meta("interrupt_edit") else []
	var pop := PanelContainer.new()
	pop.name = "InterruptEditDialog"
	pop.theme_type_variation = "FFrame"
	pop.top_level = true
	var box := EntityPanels.column(6)
	pop.add_child(LogicKit.padded(box, 8, 6))
	var head := EntityPanels.row(8)
	head.add_child(Kit.label("Edit interrupt", "FHeading"))
	head.add_child(RichText.text_label(iname, "FHeading"))
	var close := Kit.close_button()
	close.name = "CloseInterrupt"
	close.pressed.connect(func() -> void:
		open_interrupts.erase(iname)
		drop_edit_window(screen)
		screen._rebuild_now())
	LogicKit.push_right(head, close)
	box.add_child(head)
	var frame := Kit.panel("FDeepFrame")
	box.add_child(frame)
	var scroll := ScrollContainer.new()
	scroll.name = "InterruptScroll"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.focus_mode = Control.FOCUS_NONE
	scroll.custom_minimum_size = Kit.pxv(440, 120)
	frame.add_child(scroll)
	var inner := EntityPanels.column(4)
	inner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(inner)
	screen.add_child(pop)
	var view: Vector2 = screen.get_viewport_rect().size
	var fit := func() -> void:
		if not (is_instance_valid(pop) and is_instance_valid(scroll) and is_instance_valid(inner)):
			return
		scroll.custom_minimum_size.y = minf(inner.get_combined_minimum_size().y, view.y * 0.65)
		pop.reset_size()
		if kept.size() == 2 and int(kept[1]) > 0:
			scroll.set_deferred("scroll_vertical", int(kept[1]))
	inner.minimum_size_changed.connect(fit)
	fit.call_deferred()
	if kept.size() == 2:
		pop.position = kept[0]
	else:
		# Beside the schedule's window, on the screen.
		var at: Vector2 = screen.get_global_rect().position + Vector2(screen.size.x + Kit.px(8), 0)
		at.x = minf(at.x, maxf(0.0, view.x - Kit.px(480)))
		pop.position = at
	return inner


# --- interrupts as the force's (S2) and their wildcards (S1) ---------------------------------------

const ItemPicker := preload("res://scripts/ui/factorio/item_picker.gd")
const Switches := preload("res://scripts/switches.gd")

## core.cfg's gui-interrupts.
const NAME_EMPTY := "Interrupt name cannot be empty."
const NAME_TOO_LONG := "Interrupt name is too long."
const NAME_USED := "Interrupt names must be unique."
const ALREADY_HERE := "This interrupt is already present in the schedule."
const NO_INTERRUPTS := "No interrupts found."
## The game keeps 200 characters of a longer name (checked in 2.1.24).
const MAX_NAME := 200
## The wildcard each condition's chooser adds in an interrupt (item_picker.gd's kinds, S1).
const WILDCARD_KINDS := {"item_count": "parameter:item", "fluid_count": "parameter:fluid",
	"fuel_item_count_all": "parameter:fuel", "fuel_item_count_any": "parameter:fuel", "circuit": "parameters"}

## --interrupt-list=off: "+ Add interrupt" asks only for a new name and interrupts have no rename,
## as before S2 (Factorio's list of the force's interrupts).
static var shared_list := not Switches.has("--interrupt-list=off")
## --interrupt-params=off: no wildcard signals in interrupts and no typed target stop (S1).
static var wildcards := not Switches.has("--interrupt-params=off")


## The force's interrupt names to list: the bridge's, and this schedule's own (an older bridge sends
## none), sorted, each once.
static func known_names(all: Array, names: Array) -> Array:
	var out: Array = []
	for n in names:
		if not out.has(str(n)):
			out.append(str(n))
	for it in all:
		var n := str(it.get("name", "")) if it is Dictionary else ""
		if n != "" and not out.has(n):
			out.append(n)
	out.sort()
	return out


## Why a name can't be an interrupt's (Factorio's words, gui-interrupts), or "".
static func name_problem(n: String) -> String:
	if n == "":
		return NAME_EMPTY
	if n.length() > MAX_NAME:
		return NAME_TOO_LONG
	return ""


## Why `old` can't be renamed to `n`, or "": a name the force uses already is refused
## (gui-interrupts.name-already-used; the game's rename_interrupt does nothing then).
static func rename_problem(old: String, n: String, known: Array) -> String:
	var problem := name_problem(n)
	if problem == "" and n != old and known.has(n):
		problem = NAME_USED
	return problem


## Factorio's "Edit interrupt name" pencil after the name: a box in its place, Enter saves it
## ("Save new interrupt name") for every train or platform that has it.
static func _rename_controls(screen, r: HBoxContainer, title: Control, iname: String, known: Array, n: int) -> void:
	var field := MenuKit.textbox(iname)
	field.name = "InterruptRename%d" % n
	field.visible = false
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	field.tooltip_text = "Save new interrupt name"
	field.text_submitted.connect(func(t: String) -> void:
		var new_name := t.strip_edges()
		var problem := rename_problem(iname, new_name, known)
		if problem != "":
			field.tooltip_text = problem
			field.add_theme_color_override("font_color", Kit.RED_TEXT)
			return
		field.release_focus()
		field.visible = false
		title.visible = true
		if new_name != iname:
			open_interrupts[new_name] = open_interrupts.get(iname, false)
			open_interrupts.erase(iname)
			screen.model.rename_interrupt(screen.unit, iname, new_name))
	r.add_child(field)
	var rename := LogicKit.rename_button("Edit interrupt name", func() -> void:
		title.visible = false
		field.visible = true
		field.grab_focus()
		field.select_all())
	rename.name = "RenameInterrupt%d" % n
	rename.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	r.add_child(rename)


## Factorio's "Add interrupt" window (gui-interrupts): a name box with its confirm button, and the
## force's interrupts (`known`) to add, filtered by what is typed, or "No interrupts found."; those
## already in this schedule are greyed ("This interrupt is already present in the schedule.").
## A click on one adds it, as does a typed name the force has (it comes with its conditions and
## targets: the bridge's interrupts.lua); a new name makes a new one. Pressing "+ Add interrupt"
## again closes it. add_named(name) adds it.
static func add_dialog(screen, all: Array, known: Array, add_named: Callable, near: Control = null) -> void:
	var old: Node = screen.get_node_or_null("InterruptDialog")
	if old != null:
		screen.remove_child(old)
		old.queue_free()
		return
	var mine := {}
	for it in all:
		if it is Dictionary:
			mine[str(it.get("name", ""))] = true
	var pop := PanelContainer.new()
	pop.name = "InterruptDialog"
	pop.theme_type_variation = "FFrame"
	pop.top_level = true
	pop.z_index = 10
	# Out of the screen at once, so "+ Add interrupt" right after opens a new one.
	var shut := func() -> void:
		if pop.get_parent() != null:
			pop.get_parent().remove_child(pop)
		pop.queue_free()
	var box := EntityPanels.column(6)
	pop.add_child(LogicKit.padded(box, 8, 6))
	var head := EntityPanels.row(8)
	head.add_child(Kit.label("Add interrupt", "FHeading"))
	var close := Kit.close_button()
	close.pressed.connect(shut)
	LogicKit.push_right(head, close)
	box.add_child(head)
	var row := EntityPanels.row(6)
	var field := MenuKit.textbox("", "Name")
	field.name = "InterruptNameField"
	field.custom_minimum_size.x = Kit.px(260)
	row.add_child(field)
	var problem := Kit.label("")
	problem.name = "InterruptProblem"
	problem.add_theme_color_override("font_color", Kit.RED_TEXT)
	problem.visible = false
	var add := func(n: String) -> void:
		var why := name_problem(n)
		if why == "" and mine.has(n):
			why = ALREADY_HERE
		if why != "":
			problem.text = why
			problem.visible = true
			return
		add_named.call(n)
		shut.call()
	field.text_submitted.connect(func(t: String) -> void: add.call(t.strip_edges()))
	var ok := Button.new()
	ok.name = "AddInterruptOk"
	ok.theme_type_variation = "FGreenButton"
	ok.custom_minimum_size = Kit.pxv(28, 28)
	ok.focus_mode = Control.FOCUS_NONE
	ok.tooltip_text = "Add interrupt"
	var tick := GuiAssets.core_sprite("icons/mip/confirm.png")
	if tick != null:
		ok.icon = tick
		ok.expand_icon = true
		ok.add_theme_constant_override("icon_max_width", Kit.px(20))
	else:
		ok.text = "OK"
	ok.pressed.connect(func() -> void: add.call(field.text.strip_edges()))
	row.add_child(ok)
	box.add_child(row)
	box.add_child(problem)
	var frame := Kit.panel("FDeepFrame")
	var rows := EntityPanels.column(0)
	rows.name = "Interrupts"
	frame.add_child(rows)
	box.add_child(frame)
	var fill := func(q: String) -> void:
		for c in rows.get_children():
			rows.remove_child(c)
			c.queue_free()
		var shown := 0
		var low := q.to_lower()
		for n in known:
			var iname := str(n)
			if low != "" and not RichText.plain(iname).to_lower().contains(low) and not iname.to_lower().contains(low):
				continue
			var b := Button.new()
			b.name = "Pick%d" % shown
			b.focus_mode = Control.FOCUS_NONE
			b.alignment = HORIZONTAL_ALIGNMENT_LEFT
			b.custom_minimum_size = Kit.pxv(280, 28)
			RichText.decorate_button(b, iname)
			b.set_meta("interrupt", iname)
			if mine.has(iname):
				b.disabled = true
				b.tooltip_text = ALREADY_HERE
			b.pressed.connect(func() -> void: add.call(iname))
			rows.add_child(b)
			shown += 1
		if shown == 0:
			var none := Kit.label(NO_INTERRUPTS)
			none.name = "NoInterrupts"
			none.custom_minimum_size = Kit.pxv(280, 28)
			none.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			rows.add_child(none)
	field.text_changed.connect(func(t: String) -> void:
		problem.visible = false
		fill.call(t.strip_edges()))
	fill.call("")
	screen.add_child(pop)
	var at: Vector2 = screen.get_global_rect().position + Vector2(Kit.px(12), Kit.px(84))
	if near != null and near.is_inside_tree():
		at = near.get_global_rect().position + Vector2(0, near.size.y)
	pop.position = at
	if field.is_inside_tree():
		field.grab_focus()


## --interrupt-list=off: "+ Add interrupt" shows a box for a new name, as before S2.
static func _old_add_interrupt(list: VBoxContainer, all: Array, add_named: Callable) -> void:
	var field := MenuKit.textbox("", "Name")
	field.visible = false
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	field.text_submitted.connect(func(t: String) -> void:
		field.release_focus()
		if t.strip_edges() == "":
			return
		# Factorio's "Interrupt names must be unique." (gui-interrupts.name-already-used): refused, the name kept to edit.
		for other in all:
			if other is Dictionary and str(other.get("name", "")) == t.strip_edges():
				field.tooltip_text = NAME_USED
				if field.is_visible_in_tree():
					field.grab_focus()
				return
		add_named.call(t.strip_edges()))
	var add := LogicKit.wide_button("+ Add interrupt", func() -> void:
		field.visible = true
		field.grab_focus())
	add.custom_minimum_size.y = Kit.px(36)
	add.name = "AddInterrupt"
	list.add_child(add)
	list.add_child(field)


## What a wait condition's signal chooser offers; in a train's interrupt (kind "wildcards") also
## Factorio's wildcard signals for it (S1): cargo the item one, fluid the fluid one, fuel the fuel
## one, a circuit condition all four.
static func signal_kinds(t: String, kind: Dictionary) -> Array:
	var kinds: Array = ["fluid"] if t == "fluid_count" else (SignalKit.kinds("train") if t == "circuit" else ["item"])
	if bool(kind.get("wildcards", false)) and WILDCARD_KINDS.has(t):
		kinds.append(WILDCARD_KINDS[t])
	return kinds


## A train's kind for one interrupt's conditions and targets (S1): its choosers take the wildcards,
## and its stops also list the wildcard names its targets use ("[virtual-signal=signal-item-parameter]
## Unload"), so "Station is full" and the like can name them. Outside interrupts nothing offers
## them, as Factorio refuses them there ("Parameters cannot be used here").
static func interrupt_kind(kind: Dictionary, it: Dictionary) -> Dictionary:
	if not wildcards or bool(kind.get("unload", false)):
		return kind
	var k := kind.duplicate()
	k["wildcards"] = true
	var stops: Array = (kind.get("stops", []) as Array).duplicate()
	var targets: Array = it.get("targets", []) if it.get("targets") is Array else []
	for rec in targets:
		var n := str(rec.get("station", "")) if rec is Dictionary else ""
		if has_wildcard(n) and not stops.has(n):
			stops.append(n)
	k["stops"] = stops
	return k


## Whether a name holds a wildcard's rich text icon.
static func has_wildcard(n: String) -> bool:
	for w in ItemPicker.PARAMETERS:
		if n.contains("[virtual-signal=%s]" % w):
			return true
	return false


## A signal as the rich text icon a name takes ("[item=iron-plate]", "[virtual-signal=signal-item-parameter]").
static func rich_tag(type_name: String, name: String) -> String:
	return LogicKit.rich_tag(type_name, name)


## A target stop typed by its name (S1), as Factorio's station dialog takes one: a wildcard's icon
## in it ("[virtual-signal=signal-item-parameter] Unload") becomes what the interrupt matched when it
## fires, so the train goes to the stop named after that. The icon button puts a signal's (or a
## wildcard's) rich text icon at the caret; Enter or the tick adds the stop.
static func typed_station(screen, targets: Array, kind: Dictionary, on_change: Callable) -> Control:
	var row := EntityPanels.row(4)
	row.name = "InterruptStationRow"
	var field := MenuKit.textbox("", "Station name")
	field.name = "InterruptStationName"
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var add := func() -> void:
		var n := field.text.strip_edges()
		if n == "":
			return
		targets.append(kind["new_record"].call(n))
		field.text = ""
		field.release_focus()
		on_change.call(targets)
	field.text_submitted.connect(func(_t: String) -> void: add.call())
	row.add_child(field)
	var icon := LogicKit.icon_button(field, screen, SignalKit.kinds("text") + ["parameters"], "icons/mip/custom-tag-icon.png",
		"Insert an icon", "Select an icon", "FDarkButton")
	icon.name = "InterruptStationIcon"
	row.add_child(icon)
	var ok := LogicKit.tool_button("icons/mip/confirm.png", "Add the stop to the interrupt's targets", add, "FGreenButton")
	ok.name = "InterruptStationOk"
	row.add_child(ok)
	return row
