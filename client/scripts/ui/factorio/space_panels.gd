extends RefCounted
## Space Age's entity windows for machine_screen.gd, from space.lua's `gui` fields:
##   hub        the space platform hub: the platform's state, its trip and speed, weight,
##              thrusters and their fuel, pause and "provide to other platforms"; its schedule
##              (stations, Factorio's platform wait conditions, interrupts); its requests from
##              planets as logistic sections (item, quality, minimum, maximum, "import from" and
##              the minimum delivery count)
##   silo       a rocket silo: the rocket parts, its status, "send to orbit automatically" and,
##              for each platform in orbit, Launch (to its hub, or its starter pack) and Ride (the
##              character goes up in the rocket, scripts/world/ride.gd)
##   pad        a cargo landing pad: its requests from orbit and its circuit settings
##   collector  an asteroid collector's chunk filters
##   effects    a machine's module and beacon effects (quality among them)
## and quality_row, the quality buttons of recipe pickers and request editors.
## Like entity_panels.gd, each builder takes the screen (unit, model, picker, held_item, _last)
## and returns a Control; changes are sent at once.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const Switches := preload("res://scripts/switches.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const EntityPanels := preload("res://scripts/ui/factorio/entity_panels.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const ProductionPanels := preload("res://scripts/ui/factorio/production_panels.gd")
const LogicKit := preload("res://scripts/ui/factorio/logic_kit.gd")
const ScheduleEditor := preload("res://scripts/ui/factorio/schedule_editor.gd")
const PlatformWindows := preload("res://scripts/ui/factorio/platform_windows.gd")
const Wire := preload("res://scripts/util/wire.gd")

## Factorio's platform wait conditions (WaitConditionType), in the order its menu lists them.
const PLATFORM_WAITS := [["time", "Time passed"], ["inactivity", "Inactivity"],
	["all_requests_satisfied", "All requests satisfied"], ["any_request_not_satisfied", "Any request not satisfied"],
	["any_request_zero", "Any request zero"], ["request_satisfied", "Request satisfied"],
	["request_not_satisfied", "Request not satisfied"], ["any_planet_import_zero", "Any planet import zero"],
	["item_count", "Item count"], ["fluid_count", "Fluid count"], ["circuit", "Circuit condition"],
	["damage_taken", "Damage taken"]]
const STATES := {
	"waiting_at_station": "Waiting at %s", "on_the_path": "Travelling", "paused": "Paused",
	"no_schedule": "No schedule", "no_path": "No path", "waiting_for_departure": "Waiting for departure",
	"waiting_for_starter_pack": "Waiting for the starter pack", "starter_pack_requested": "Starter pack requested",
	"starter_pack_on_the_way": "Starter pack on the way",
}
## defines.rocket_silo_status in Factorio's words.
const SILO_STATES := {
	"building_rocket": "Building rocket", "create_rocket": "Creating rocket", "lights_blinking_open": "Preparing for launch",
	"doors_opening": "Opening doors", "doors_opened": "Doors opened", "rocket_rising": "Rocket rising",
	"arms_advance": "Arms advancing", "rocket_ready": "Rocket ready", "launch_starting": "Launch starting",
	"engine_starting": "Engine starting", "arms_retract": "Arms retracting", "rocket_flying": "Rocket flying",
	"lights_blinking_close": "Closing", "doors_closing": "Closing doors", "launch_started": "Launch started",
}
const EFFECT_NAMES := [["sp", "Speed"], ["pr", "Productivity"], ["co", "Consumption"], ["po", "Pollution"], ["q", "Quality"]]
const FUEL_COLOR := Color(0.85, 0.55, 0.2)
## How tall the hub's settings are before they scroll (GUI pixels).
const HUB_HEIGHT := 420


## A platform's name with Factorio's rich text ("[planet=vulcanus]") in plain words.
static func plain(name: String) -> String:
	var re := RegEx.create_from_string("\\[(item|planet|space-location|fluid|virtual-signal|entity|recipe)=([^\\],]+)[^\\]]*\\]")
	var out := name
	for m in re.search_all(name):
		var what := m.get_string(2)
		out = out.replace(m.get_string(0), LocaleNames.space_location(what) if m.get_string(1) in ["planet", "space-location"] else Kit.pretty(what))
	return out.strip_edges()


static func place(name: String) -> String:
	return LocaleNames.space_location(name) if name != "" else "?"


static func _dim(text: String) -> Label:
	var l := Kit.label(text)
	l.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
	return l


# --- the hub -------------------------------------------------------------------------------------

## The hub window's third column, as Factorio's: the platform (its state, trip, speed, weight,
## thrusters and fuel, pause) and its schedule with interrupts, scrolling when long.
static func hub_platform(screen, h: Dictionary) -> Control:
	var box := EntityPanels.column(10)
	box.add_child(_platform_state(screen, h))
	box.add_child(_schedule(screen, h))
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.focus_mode = Control.FOCUS_NONE
	scroll.custom_minimum_size = Vector2(0, Kit.px(HUB_HEIGHT))
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(box)
	return scroll


## The hub's "Provide materials to other platforms" box (over its inventory, as in Factorio).
static func provide_box(screen, h: Dictionary) -> Control:
	var unit: int = screen.unit
	var prov := func(on: bool) -> void: Bridge.send({"t": "set_hub", "u": unit, "prov": 1 if on else 0})
	var c := EntityPanels.checkbox("Provide materials to other platforms", int(h.get("prov", 0)) == 1, prov)
	c.tooltip_text = "Other platforms over the same planet can take this hub's items."
	return c


## The hub's "Request missing materials for construction" box (top of Requests from planets).
static func hub_request_box(screen, h: Dictionary) -> Control:
	var unit: int = screen.unit
	var reqc := func(on: bool) -> void: Bridge.send({"t": "set_hub", "u": unit, "reqc": 1 if on else 0})
	var c := EntityPanels.checkbox("Request missing materials for construction", int(h.get("reqc", 1)) == 1, reqc)
	c.tooltip_text = "Automatically request missing ghost construction materials from planets."
	return c


## True when the docked circuit window (circuit_window.gd, `gui.cc`) has this pad's settings, so the
## window leaves out its own copy. A bridge that sends no `cc` keeps the copy, and so does
## `--pad-circuit-side=off`.
static func pad_circuit_docked(msg: Dictionary) -> bool:
	var cc = msg.get("cc")
	return cc is Dictionary and str(cc.get("o", "")) == "cargo_landing_pad" and Switches.on("--pad-circuit-side")


## A landing pad's circuit settings (Factorio puts them in its circuit connection panel).
static func pad_circuit(screen, p: Dictionary) -> Control:
	var box := EntityPanels.column(6)
	var cb: Dictionary = p.get("cb") if p.get("cb") is Dictionary else {}
	var unit: int = screen.unit
	box.add_child(EntityPanels.heading("Circuit connection"))
	for opt in [["read", "Read contents"], ["req", "Set requests"], ["empty", "Read empty slots"]]:
		var key := str(opt[0])
		var on := func(v: bool) -> void: Bridge.send({"t": "set_pad", "u": unit, key: 1 if v else 0})
		box.add_child(EntityPanels.checkbox(str(opt[1]), int(cb.get(key, 0)) == 1, on))
	return box


## The trip, speed, weight, thrusters and fuel; pause. Labels
## that change while travelling are kept in the screen's meta "hub_live" so refresh() updates them
## without rebuilding the window.
static func _platform_state(screen, h: Dictionary) -> Control:
	var box := EntityPanels.column(4)
	var title := EntityPanels.row(8)
	var name_label := Kit.label(plain(str(h.get("n", "Space platform"))), "FHeading")
	name_label.name = "PlatformName"
	title.add_child(name_label)
	_name_buttons(screen, h, title, name_label)
	var state := Kit.label("")
	state.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.add_child(state)
	var paused := int(h.get("pa", 0)) == 1
	var unit: int = screen.unit
	var pause_btn := EntityPanels.button("Resume" if paused else "Pause",
		func() -> void: Bridge.send({"t": "set_hub", "u": unit, "pa": 0 if paused else 1}), 90)
	title.add_child(pause_btn)
	box.add_child(title)
	var bar := Kit.progress_bar(Kit.BAR_GREEN)
	bar.max_value = 1000
	bar.custom_minimum_size = Kit.pxv(300, 10)
	bar.show_percentage = false
	box.add_child(bar)
	var info := Kit.label("")
	box.add_child(info)
	var fuel_box := EntityPanels.column(2)
	box.add_child(fuel_box)
	screen.set_meta("hub_live", {"name": name_label, "state": state, "bar": bar, "info": info, "fuel": fuel_box})
	refresh(screen, {"hub": h})
	return EntityPanels.pane(box)


## At the platform's name, as Factorio's hub has them: the pencil (a text box in the name's place until Enter) and the
## bin. Not with an older bridge.
static func _name_buttons(screen, h: Dictionary, row: HBoxContainer, label: Label) -> void:
	var windows = screen.get("platform_windows")
	if windows == null or not windows.can_edit():
		return
	var index := int(h.get("i", 0))
	var field := MenuKit.textbox("")
	field.name = "PlatformNameField"
	field.visible = false
	field.custom_minimum_size.x = Kit.px(170)
	var done := func() -> void:
		field.visible = false
		label.visible = true
	var renamed := func(text: String) -> void:
		var new_name := PlatformWindows.clean_name(text)
		if new_name != "" and new_name != str(field.get_meta("was", "")):
			label.text = plain(new_name)
			Bridge.send({"t": "plat_name", "i": index, "n": new_name})
		done.call()
		field.release_focus()
	EntityPanels.send_text_when_left(field, renamed, Callable(), func() -> bool: return screen.picker != null and screen.picker.writes_into(field))
	LogicKit.icon_textbox(field, screen, "platform_name")
	row.add_child(field)
	var rename := LogicKit.rename_button(PlatformWindows.words("gui-permissions-names.RenameSpacePlatform", "Rename space platform"), func() -> void:
		var now: Dictionary = screen._last.get("hub") if screen._last.get("hub") is Dictionary else h
		field.text = str(now.get("n", ""))
		field.set_meta("was", field.text)
		label.visible = false
		field.visible = true
		field.grab_focus()
		field.select_all())
	rename.name = "RenamePlatform"
	row.add_child(rename)
	row.add_child(windows.bin_button(index, str(h.get("n", ""))))


## Updates the hub's moving parts from a new `gui` (machine_screen.gd calls it every message).
static func refresh(screen, msg: Dictionary) -> void:
	var live = screen.get_meta("hub_live") if screen.has_meta("hub_live") else null
	var h = msg.get("hub")
	if not (live is Dictionary and h is Dictionary and is_instance_valid(live["state"])):
		return
	(live["name"] as Label).text = plain(str(h.get("n", "Space platform")))
	var st := str(h.get("st", ""))
	var loc := str(h.get("loc", ""))
	var travelling: bool = h.has("to")
	var text: String = STATES.get(st, st.capitalize())
	if st == "waiting_at_station":
		text = text % place(loc)
	elif travelling:
		text = "%s: %s → %s" % [text, place(str(h.get("from", ""))), place(str(h.get("to", "")))]
	elif loc != "":
		text = "%s at %s" % [text, place(loc)]
	(live["state"] as Label).text = text
	var bar: ProgressBar = live["bar"]
	bar.visible = travelling
	bar.value = int(h.get("d", 0))
	var parts: Array = ["Speed %s km/s" % str(snappedf(float(h.get("sp", 0.0)), 0.1))]
	if travelling and h.has("len"):
		var length := int(h["len"])
		parts.append("%s / %s km" % [Kit.count_text(int(length * int(h.get("d", 0)) / 1000.0)), Kit.count_text(length)])
	parts.append("Weight %d t" % roundi(int(h.get("w", 0)) / 1000.0))
	var th := Wire.array(h.get("th"))
	if th.size() >= 2:
		parts.append("Thrusters %d / %d working" % [int(th[1]), int(th[0])])
	(live["info"] as Label).text = " · ".join(parts)
	var fuel_box: VBoxContainer = live["fuel"]
	for c in fuel_box.get_children():
		fuel_box.remove_child(c)
		c.queue_free()
	for f in Wire.array(h.get("fuel")):
		if f is Array and f.size() >= 3:
			var r := EntityPanels.row(8)
			var name := Kit.label(Kit.pretty(str(f[0])))
			name.custom_minimum_size.x = Kit.px(150)
			r.add_child(name)
			var fb := Kit.progress_bar(FUEL_COLOR)
			fb.max_value = maxf(1.0, float(f[2]))
			fb.value = float(f[1])
			fb.custom_minimum_size = Kit.pxv(160, 10)
			fb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			r.add_child(fb)
			r.add_child(Kit.label("%s / %s" % [Kit.count_text(int(f[1])), Kit.count_text(int(f[2]))]))
			fuel_box.add_child(r)


## The platform's schedule: Factorio's list (schedule_editor.gd), stops from the unlocked
## destinations. Sent with the train commands on the hub's unit.
static func _schedule(screen, h: Dictionary) -> Control:
	var box := EntityPanels.column(6)
	box.name = "Schedule"
	var sched: Dictionary = h.get("sched") if h.get("sched") is Dictionary else {}
	var dest := Wire.array(h.get("dest"))
	var head := EntityPanels.row(8)
	head.add_child(EntityPanels.heading("Schedule"))
	if str(sched.get("group", "")) != "":
		head.add_child(_dim("Group: %s" % sched["group"]))
	box.add_child(head)
	var records: Array = Wire.array(sched.get("records")).duplicate(true)
	var unit: int = screen.unit
	var send := func(l: Array) -> void: screen.model.set_schedule(unit, l)
	var kind := _schedule_kind(dest)
	kind["standing"] = int(h.get("pa", 0)) == 1
	var frame := Kit.panel("FDeepFrame")
	var list := EntityPanels.column(4)
	frame.add_child(LogicKit.padded(list, 4, 4))
	ScheduleEditor.stripe(frame)
	ScheduleEditor.records(screen, list, records, int(sched.get("current", 0)), kind, true, send, "stations")
	list.add_child(ScheduleEditor.add_station(screen, records, kind, send, true))
	ScheduleEditor.interrupts(screen, list, Wire.array(sched.get("interrupts")).duplicate(true), kind, Wire.array(h.get("ints")))
	box.add_child(frame)
	return box


## What a platform's schedule has where a train's has stations and its conditions.
static func _schedule_kind(dest: Array) -> Dictionary:
	return {"stops": dest, "waits": PLATFORM_WAITS, "new_wait": new_wait, "add_wait": "+ Add fly condition",
		"temporary": false, "unload": true, "stop_text": place, "stop_icon": planet_icon,
		"new_record": func(n: String) -> Dictionary: return {"station": n, "wait_conditions": [{"type": "all_requests_satisfied", "compare_type": "and"}]}}


## A platform wait condition of that type with Factorio's defaults.
static func new_wait(t: String, compare := "and") -> Dictionary:
	var w := {"type": t, "compare_type": compare}
	if t == "time":
		w["ticks"] = 30 * 60
	elif t == "inactivity":
		w["ticks"] = 5 * 60
	elif t in ["item_count", "fluid_count", "circuit"]:
		w["condition"] = {"comparator": "<", "constant": 0}
	elif t == "damage_taken":
		w["damage"] = 1000
	return w


## A planet's (or space location's) icon: the bridge's graphics list (every mod's planets), else
## the player's install, or null.
static func planet_icon(name: String) -> Texture2D:
	if name == "":
		return null
	var listed := ItemIcons.texture_for_kind("space-location", name)
	if listed != null:
		return listed
	for path in ["space-age/graphics/icons/%s.png", "base/graphics/icons/%s.png"]:
		var t := GuiAssets.data_sprite(path % name)
		if t != null:
			return t
	return null


# --- logistic sections (the hub's requests from planets, the pad's from orbit, chests, char) ---

## The requests of a section a bridge mod before 0.3.4 sends, saying nothing of the rest.
const OLD_BRIDGE_SHOWS := 100
const QUALITY_COMPARATORS := ["=", "≠", "<", "≤", ">", "≥"]
const QUALITY_ORDER := ["normal", "uncommon", "rare", "epic", "legendary"]
const TINT_UNSATISFIED := Color(0.85, 0.18, 0.15, 0.35)
const TINT_ON_WAY := Color(0.95, 0.75, 0.15, 0.35)
const TINT_TRASHING := Color(0.95, 0.45, 0.1, 0.30)
const TINT_SATISFIED := Color(0.2, 0.55, 0.9, 0.22)


static func _normalize_cmp(cmp: String) -> String:
	match cmp:
		"!=", "≠":
			return "≠"
		"<=", "≤":
			return "≤"
		">=", "≥":
			return "≥"
		"<", ">":
			return cmp
	return "="


static func _quality_rank(q: String, qualities: Array) -> int:
	var name := q if q != "" else "normal"
	var idx := qualities.find(name)
	if idx >= 0:
		return idx
	var fallback := QUALITY_ORDER.find(name)
	return fallback if fallback >= 0 else 0


static func _matches_quality(item_q: String, req_q: String, cmp: String, qualities: Array) -> bool:
	var n := _normalize_cmp(cmp)
	var a := _quality_rank(item_q, qualities)
	var b := _quality_rank(req_q, qualities)
	match n:
		"=":
			return a == b
		"≠":
			return a != b
		"<":
			return a < b
		"≤":
			return a <= b
		">":
			return a > b
		"≥":
			return a >= b
	return a == b


static func _sum_matching(counts: Dictionary, item: String, req_q: String, cmp: String, qualities: Array) -> int:
	var total := 0
	var prefix := item + "/"
	for k in counts:
		var key := str(k)
		if key.begins_with(prefix):
			var q := key.substr(prefix.length())
			if _matches_quality(q, req_q, cmp, qualities):
				total += int(counts[k])
	return total


## Builds a fulfillment context (`{"have": ..., "del": ..., "pick": ...}`) from slot dicts and
## transfer arrays `[[item, count, quality?], ...]`.
static func build_status_context(slots: Array, del_list: Array, pick_list: Array) -> Dictionary:
	var have := {}
	for st in slots:
		if st is Dictionary and not (st as Dictionary).is_empty():
			var item := str(st.get("item", ""))
			if item != "":
				var q := str(st.get("quality", "normal"))
				if q == "":
					q = "normal"
				var key := item + "/" + q
				have[key] = int(have.get(key, 0)) + int(st.get("count", 0))
	var del := {}
	for entry in del_list:
		if entry is Array and entry.size() >= 2:
			var q := str(entry[2]) if entry.size() >= 3 and str(entry[2]) != "" else "normal"
			var key := str(entry[0]) + "/" + q
			del[key] = int(del.get(key, 0)) + int(entry[1])
	var pick := {}
	for entry in pick_list:
		if entry is Array and entry.size() >= 2:
			var q := str(entry[2]) if entry.size() >= 3 and str(entry[2]) != "" else "normal"
			var key := str(entry[0]) + "/" + q
			pick[key] = int(pick.get(key, 0)) + int(entry[1])
	return {"have": have, "del": del, "pick": pick}


## The item's stack size from the Factoriopedia pages the model holds (50 without them). `screen` may be
## null or freed (a picker answered after the window it was opened from was redrawn).
static func _default_stack_size(screen, item: String) -> int:
	if screen == null or not is_instance_valid(screen):
		return 50
	return _stack_size_of(screen.get("model"), item)


static func _stack_size_of(m, item: String) -> int:
	if m != null:
		var pages = m.get("pedia_pages")
		if pages is Dictionary:
			var p = (pages as Dictionary).get("item/" + item)
			if p is Dictionary:
				var d = (p as Dictionary).get("d")
				if d is Dictionary and int((d as Dictionary).get("stack", 0)) > 0:
					return int((d as Dictionary)["stack"])
	return 50


static func _unlocked_qualities(screen) -> Array:
	var last = screen.get("_last")
	var qs := Wire.array(last.get("ql")) if last is Dictionary else []
	if qs.size() > 1:
		return qs
	var m = screen.get("model")
	if m != null:
		var pl = m.get("planners")
		if pl != null and pl.has_method("unlocked_qualities"):
			var uq: Array = pl.unlocked_qualities()
			if not uq.is_empty():
				return uq
	return qs


## Factorio's logistic sections: each with its group name, an on/off box, the multiplier, and its
## request slots (the minimum as the count, the quality's icon, optional max and fulfillment tint).
## Click a slot to edit its item, quality, comparator, minimum, maximum and, on a hub, "import from"
## and the minimum delivery count; right click removes it; an empty slot adds the held item or one
## from the chooser. Non-manual sections (`man == 0`) render their live requests read-only.
static func sections(screen, secs: Array, dest: Array, hub_like: bool, status_ctx := {}) -> Control:
	var box := EntityPanels.column(6)
	box.add_child(EntityPanels.heading("Requests from planets" if hub_like else "Requests"))
	var qualities := _unlocked_qualities(screen)
	var slots := func(sec: Dictionary, filters: Array, send: Callable) -> Control:
		var editable := send.is_valid() and int(sec.get("man", 1)) == 1
		var mult := float(sec.get("m", 1.0))
		var sec_on := int(sec.get("on", 1)) == 1
		if not editable and filters.is_empty():
			return _dim("No active requests (set automatically)")
		var note := ""
		var hidden := int(sec.get("n", 0)) - filters.size()
		if hidden > 0:
			note = "%d more requests or signals, not shown here (they are kept)" % hidden
		elif editable and not sec.has("n") and filters.size() >= OLD_BRIDGE_SHOWS:
			# It would write back the list it cut, without the rest.
			editable = false
			note = "This section may hold more requests: update the bridge mod to change it here"
		var list := _request_slots(screen, filters, dest, qualities, hub_like, send, Kit.COLUMNS, editable, status_ctx, mult, sec_on)
		if note != "":
			list.add_child(_dim(note))
		return list
	box.add_child(ProductionPanels.sections(screen, secs, slots))
	return box


static func _request_slots(screen, filters: Array, dest: Array, qualities: Array, hub_like: bool, on_change: Callable,
		columns := EntityPanels.PANE_COLUMNS, editable := true, status_ctx := {}, mult := 1.0, sec_on := true) -> Control:
	var box := EntityPanels.column(4)
	var frame := Kit.panel("FDeepFrame")
	frame.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	var grid := Kit.slot_grid(columns)
	frame.add_child(grid)
	var editor := PanelContainer.new()
	editor.name = "RequestEditor"
	editor.theme = MenuKit.theme()
	editor.theme_type_variation = "FFrame"
	editor.top_level = true
	editor.z_index = 15
	editor.visible = false
	var extra_cell := 1 if editable else 0
	var cells := maxi(columns, ceili((filters.size() + extra_cell) / float(columns)) * columns)
	var have_map: Dictionary = status_ctx.get("have", {}) if status_ctx.get("have") is Dictionary else {}
	var del_map: Dictionary = status_ctx.get("del", {}) if status_ctx.get("del") is Dictionary else {}
	var pick_map: Dictionary = status_ctx.get("pick", {}) if status_ctx.get("pick") is Dictionary else {}
	var has_status := not status_ctx.is_empty() and sec_on
	for i in cells:
		var index := i
		var s := Slot.new()
		s.theme_type_variation = "FSlotButton" if editable else "FSlot"
		if i < filters.size() and filters[i] is Array and (filters[i] as Array).size() >= 6:
			var f: Array = filters[i]
			var item_name := str(f[0])
			var q := str(f[1]) if str(f[1]) != "" else "normal"
			var min_raw := int(f[2])
			var max_raw := int(f[3])
			var cmp := _normalize_cmp(str(f[6])) if f.size() >= 7 else "="
			var eff_min := roundi(float(min_raw) * mult)
			var eff_max := roundi(float(max_raw) * mult) if max_raw >= 0 else -1
			s.set_stack(item_name, min_raw)
			s.set_extra({"quality": q})
			var tint := Color(0, 0, 0, 0)
			var lines: Array = []
			var min_str := str(min_raw) if is_equal_approx(mult, 1.0) else "%d (×%s = %d)" % [min_raw, ProductionPanels._num(mult), eff_min]
			var max_str := "∞" if max_raw < 0 else (str(max_raw) if is_equal_approx(mult, 1.0) else "%d (×%s = %d)" % [max_raw, ProductionPanels._num(mult), eff_max])
			lines.append(["Requested: %s – %s" % [min_str, max_str]])
			if cmp != "=":
				lines.append(["Quality filter: %s %s" % [cmp, q.capitalize()]])
			if has_status:
				var have := _sum_matching(have_map, item_name, q, cmp, qualities)
				var incoming := _sum_matching(del_map, item_name, q, cmp, qualities)
				var outgoing := _sum_matching(pick_map, item_name, q, cmp, qualities)
				lines.append(["In inventory: %d" % have])
				if incoming > 0:
					lines.append(["On the way: +%d" % incoming, "", Color(0.95, 0.8, 0.25)])
				if outgoing > 0:
					lines.append(["Scheduled pickup: -%d" % outgoing, "", Color(0.95, 0.55, 0.2)])
				if eff_min == 0 and eff_max == 0 and (have > 0 or outgoing > 0):
					tint = TINT_TRASHING
				elif eff_max >= 0 and have > eff_max:
					tint = TINT_TRASHING
				elif have < eff_min:
					tint = TINT_ON_WAY if have + incoming >= eff_min else TINT_UNSATISFIED
				else:
					tint = TINT_SATISFIED
			s.set_logistic_state(max_raw, tint, cmp)
			if hub_like:
				lines.append(["Import from: %s" % (place(str(f[4])) if str(f[4]) != "" else "any planet")])
				if int(f[5]) >= 0:
					lines.append(["Minimum delivery: %d" % int(f[5])])
			if editable:
				lines.append(["Click: change · Right click: remove", "", Kit.DISABLED_TEXT])
			else:
				lines.append(["Set automatically (read-only)", "", Kit.DISABLED_TEXT])
			s.set_tip(Kit.pretty(item_name), Slot.extra_lines({"quality": q}) + lines)
		elif editable:
			s.set_tip("Add a request", [["Click: choose an item (or the one held)", "", Kit.DISABLED_TEXT]])
		else:
			s.disabled = true
		if editable:
			var on_click := func(button_index: int, _shift: bool) -> void:
				if index < filters.size():
					if button_index == MOUSE_BUTTON_RIGHT:
						var l := filters.duplicate(true)
						l.remove_at(index)
						editor.visible = false  # it holds the list as it was, and holds the window's redraw
						on_change.call(l)
					elif button_index == MOUSE_BUTTON_LEFT:
						_edit_request(screen, editor, filters, index, dest, qualities, hub_like, on_change, s)
				elif button_index == MOUSE_BUTTON_LEFT:
					# The model read now, not when the picker answers: by then the window (the character
					# Logistics tab's sections holder) may have been redrawn and freed.
					var model_ref = screen.get("model")
					var add := func(_type: String, item: String) -> void:
						if item != "":
							var l := filters.duplicate(true)
							var def_count := _stack_size_of(model_ref, item)
							l.append([item, "normal", def_count, -1, "", -1])
							if is_instance_valid(editor):
								editor.visible = false
							on_change.call(l)
					var held: String = screen.held_item.call() if screen.get("held_item") is Callable and screen.held_item.is_valid() else ""
					if held != "":
						add.call("item", held)
					elif screen.get("picker") != null:
						screen.picker.choose(["item"], add)
			s.clicked.connect(on_click)
		grid.add_child(s)
	box.add_child(frame)
	if editable:
		box.add_child(editor)
	return box


## Factorio's "Set request" floating popup: title bar + close, item slot to swap item, quality +
## comparator, min/max sliders & boxes, infinite max (`∞`), quick auto-trash (0–0), and on a hub
## import from + minimum delivery count.
static func _edit_request(screen, pop: PanelContainer, filters: Array, index: int, dest: Array, qualities: Array, hub_like: bool, on_change: Callable, anchor: Control = null) -> void:
	for c in pop.get_children():
		pop.remove_child(c)
		c.queue_free()
	pop.name = "RequestEditor"
	pop.visible = true
	var outer := EntityPanels.column(6)
	pop.add_child(outer)
	var title_bar := Kit.title_bar("Set request", true)
	var close := title_bar.get_child(title_bar.get_child_count() - 1) as Button
	close.name = "CloseRequest"
	close.pressed.connect(func() -> void: pop.visible = false)
	outer.add_child(title_bar)
	var shallow := Kit.panel("FShallowFrame")
	outer.add_child(shallow)
	var pad := MarginContainer.new()
	for side_name in ["left", "right"]:
		pad.add_theme_constant_override("margin_" + side_name, Kit.px(10))
	for side_name in ["top", "bottom"]:
		pad.add_theme_constant_override("margin_" + side_name, Kit.px(8))
	shallow.add_child(pad)
	var editor := EntityPanels.column(6)
	editor.custom_minimum_size.x = Kit.px(360)
	pad.add_child(editor)
	var f: Array = (filters[index] as Array).duplicate()
	while f.size() < 6:
		f.append(-1 if f.size() == 3 or f.size() == 5 else "")
	var stack_sz := _default_stack_size(screen, str(f[0]))
	var top := EntityPanels.row(8)
	var item_btn := Slot.new()
	item_btn.theme_type_variation = "FSlotButton"
	item_btn.set_stack(str(f[0]), -1)
	item_btn.set_tip(Kit.pretty(str(f[0])), [["Click to change item", "", Kit.DISABLED_TEXT]])
	var title := Kit.label(Kit.pretty(str(f[0])), "FHeading")
	var on_swap := func(button_index: int, _shift: bool) -> void:
		if button_index == MOUSE_BUTTON_LEFT and screen.get("picker") != null:
			var picked := func(_t: String, item: String) -> void:
				if item != "":
					f[0] = item
				# (The editor may be gone by now: a change in the hand rebuilds the window all the same.)
				if item != "" and is_instance_valid(item_btn) and is_instance_valid(title):
					item_btn.set_stack(item, -1)
					title.text = Kit.pretty(item)
			screen.picker.choose(["item"], picked)
	item_btn.clicked.connect(on_swap)
	top.add_child(item_btn)
	top.add_child(title)
	editor.add_child(top)
	var cmp_state := [_normalize_cmp(str(f[6])) if f.size() >= 7 else "="]
	if qualities.size() > 1:
		var qrow := EntityPanels.row(6)
		var cmp_pick := MenuKit.dropdown(QUALITY_COMPARATORS.map(func(c): return [c, c]), str(cmp_state[0]))
		cmp_pick.name = "QualityComparator"
		cmp_pick.custom_minimum_size.x = Kit.px(52)
		var cmp_changed := func(sel: int) -> void:
			cmp_state[0] = QUALITY_COMPARATORS[sel]
		cmp_pick.item_selected.connect(cmp_changed)
		qrow.add_child(cmp_pick)
		var set_q := func(q: String) -> void: f[1] = q
		qrow.add_child(quality_row(qualities, str(f[1]) if str(f[1]) != "" else "normal", set_q))
		editor.add_child(qrow)
	var cur_min := maxi(0, int(f[2]))
	var cur_max := int(f[3])
	var slider_cap := maxi(stack_sz * 10, maxi(cur_min * 2, cur_max * 2))
	var min_row := EntityPanels.row(6)
	min_row.add_child(Kit.label("Min"))
	var min_slider := MenuKit.slider(0, slider_cap, 1, cur_min)
	min_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var min_box := MenuKit.textbox(str(cur_min), "Min")
	min_box.name = "MinBox"
	min_box.custom_minimum_size.x = Kit.px(70)
	var on_min_slide := func(v: float) -> void:
		min_box.text = str(int(v))
	min_slider.value_changed.connect(on_min_slide)
	var on_min_text := func(t: String) -> void:
		if t.strip_edges().is_valid_int():
			var v := maxi(0, int(t.strip_edges()))
			if float(v) > min_slider.max_value:
				min_slider.max_value = float(v)
			min_slider.set_value_no_signal(float(v))
	min_box.text_changed.connect(on_min_text)
	min_row.add_child(min_slider)
	min_row.add_child(min_box)
	editor.add_child(min_row)
	var max_row := EntityPanels.row(6)
	max_row.add_child(Kit.label("Max"))
	var inf_box := MenuKit.checkbox("∞", cur_max < 0)
	inf_box.name = "MaxInf"
	var max_slider := MenuKit.slider(0, slider_cap, 1, maxi(cur_min, cur_max) if cur_max >= 0 else cur_min)
	max_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var max_box := MenuKit.textbox("" if cur_max < 0 else str(cur_max), "∞")
	max_box.name = "MaxBox"
	max_box.custom_minimum_size.x = Kit.px(70)
	var sync_inf := func(is_inf: bool) -> void:
		max_slider.editable = not is_inf
		max_box.editable = not is_inf
		if is_inf:
			max_box.text = ""
		elif not max_box.text.strip_edges().is_valid_int():
			var mv := maxi(0, int(min_box.text) if min_box.text.is_valid_int() else cur_min)
			max_box.text = str(mv)
			max_slider.set_value_no_signal(float(mv))
	inf_box.toggled.connect(sync_inf)
	sync_inf.call(cur_max < 0)
	var on_max_slide := func(v: float) -> void:
		if not inf_box.button_pressed:
			max_box.text = str(int(v))
	max_slider.value_changed.connect(on_max_slide)
	var on_max_text := func(t: String) -> void:
		if t.strip_edges().is_valid_int():
			var v := maxi(0, int(t.strip_edges()))
			if float(v) > max_slider.max_value:
				max_slider.max_value = float(v)
			max_slider.set_value_no_signal(float(v))
	max_box.text_changed.connect(on_max_text)
	max_row.add_child(max_slider)
	max_row.add_child(max_box)
	max_row.add_child(inf_box)
	editor.add_child(max_row)
	var from_pick: OptionButton = null
	var mdc_box: LineEdit = null
	if hub_like:
		var r2 := EntityPanels.row(6)
		var places: Array = dest.duplicate()
		places.push_front("")
		from_pick = MenuKit.dropdown(places.map(func(n): return [place(str(n)) if str(n) != "" else "Any planet", n]), str(f[4]))
		from_pick.custom_minimum_size.x = Kit.px(150)
		r2.add_child(Kit.label("Import from"))
		r2.add_child(from_pick)
		mdc_box = MenuKit.textbox("" if int(f[5]) < 0 else str(int(f[5])), "Default")
		mdc_box.custom_minimum_size.x = Kit.px(80)
		r2.add_child(Kit.label("Minimum delivery"))
		r2.add_child(mdc_box)
		editor.add_child(r2)
	var commit := func(_t := "") -> void:
		if min_box.text.strip_edges().is_valid_int():
			f[2] = maxi(0, int(min_box.text.strip_edges()))
		if inf_box.button_pressed or not max_box.text.strip_edges().is_valid_int():
			f[3] = -1
		else:
			f[3] = maxi(int(f[2]), int(max_box.text.strip_edges()))
		if from_pick != null and from_pick.selected >= 0:
			f[4] = str(from_pick.get_item_metadata(from_pick.selected))
		if mdc_box != null:
			f[5] = int(mdc_box.text.strip_edges()) if mdc_box.text.strip_edges().is_valid_int() else -1
		var chosen_cmp := str(cmp_state[0])
		if chosen_cmp != "=":
			if f.size() < 7:
				f.append(chosen_cmp)
			else:
				f[6] = chosen_cmp
		elif f.size() >= 7:
			f.resize(6)
		var l := filters.duplicate(true)
		l[index] = f
		pop.visible = false
		on_change.call(l)
	min_box.text_submitted.connect(commit)
	max_box.text_submitted.connect(commit)
	var on_esc := func(ev: InputEvent) -> void:
		var k := ev as InputEventKey
		if k != null and k.pressed and k.physical_keycode == KEY_ESCAPE:
			pop.visible = false
			pop.accept_event()
	min_box.gui_input.connect(on_esc)
	max_box.gui_input.connect(on_esc)
	var btns := EntityPanels.row(6)
	var trash_zero := func() -> void:
		min_box.text = "0"
		inf_box.button_pressed = false
		max_box.text = "0"
		commit.call()
	btns.add_child(EntityPanels.button("Auto-trash (0–0)", trash_zero, 120))
	var set_btn := EntityPanels.button("Set", func() -> void: commit.call(), 68)
	set_btn.theme_type_variation = "FGreenButton"
	LogicKit.push_right(btns, set_btn)
	editor.add_child(btns)
	ProductionPanels.place_popup(pop, anchor)


## Quality buttons (each quality's icon), the chosen one pressed; on_pick(quality) gets a choice.
static func quality_row(qualities: Array, current: String, on_pick: Callable) -> Control:
	var r := EntityPanels.row(2)
	r.add_child(Kit.label("Quality"))
	var group := ButtonGroup.new()
	for q in qualities:
		var name := str(q)
		var b := Button.new()
		b.toggle_mode = true
		b.button_group = group
		b.focus_mode = Control.FOCUS_NONE
		b.button_pressed = name == current
		b.custom_minimum_size = Kit.pxv(32, 32)
		b.expand_icon = true
		b.icon = Slot.quality_icon(name)
		if b.icon == null:
			b.text = name.substr(0, 1).to_upper()
		b.tooltip_text = name.capitalize()
		b.pressed.connect(func() -> void: on_pick.call(name))
		r.add_child(b)
	return r


# --- silo, landing pad, collector, effects ---------------------------------------------------

static func _has_starter_pack(screen) -> bool:
	if screen == null or not (screen._last is Dictionary):
		return false
	var inv: Dictionary = screen._last.get("inv", {}) if screen._last.get("inv") is Dictionary else {}
	for entry in Wire.array(inv.get("rocket")):
		if entry is Array and entry.size() >= 2 and str(entry[0]) == "space-platform-starter-pack" and int(entry[1]) > 0:
			return true
	var slots: Dictionary = screen._last.get("slots", {}) if screen._last.get("slots") is Dictionary else {}
	for entry in Wire.array(slots.get("rocket")):
		if entry is Array and entry.size() >= 2 and str(entry[0]) == "space-platform-starter-pack" and int(entry[1]) > 0:
			return true
	return false


## gui.rk: {parts, need, st, auto, sp?, pf?, to: [[platform, name, state], ...]}.
static func silo(screen, rk: Dictionary) -> Control:
	var box := EntityPanels.column(6)
	var parts := int(rk.get("parts", 0))
	var need := maxi(1, int(rk.get("need", 1)))
	var st := str(rk.get("st", ""))
	var head := EntityPanels.row(12)
	head.add_child(Kit.label("Rocket parts: %d / %d" % [parts, need]))
	if st != "":
		head.add_child(_dim(SILO_STATES.get(st, st.capitalize())))
	box.add_child(head)
	var unit: int = screen.unit
	var auto := func(on: bool) -> void: Bridge.send({"t": "set_silo", "u": unit, "auto": 1 if on else 0})
	box.add_child(EntityPanels.checkbox("Send to orbit automatically", int(rk.get("auto", 0)) == 1, auto))
	var tr := func(on: bool) -> void: Bridge.send({"t": "set_silo", "u": unit, "tr": 1 if on else 0})
	var tr_box := EntityPanels.checkbox("Automatic requests from space platforms", int(rk.get("tr", 0)) == 1, tr)
	tr_box.tooltip_text = "Automatically request items from the logistic network for space platforms in orbit."
	box.add_child(tr_box)
	var ready := st == "rocket_ready"
	var has_starter := int(rk.get("sp", 0)) == 1 or _has_starter_pack(screen)
	var build := EntityPanels.button("Build new space platform",
		func() -> void: Bridge.send({"t": "plat_new", "u": unit}), 200)
	build.name = "BuildPlatform"
	build.theme_type_variation = "FGreenButton"
	build.disabled = not (ready and has_starter)
	build.tooltip_text = ("Create a new space platform over this planet and launch its starter pack"
		if ready and has_starter else ("The rocket isn't ready" if has_starter
		else "Put a space platform starter pack in the rocket inventory"))
	box.add_child(build)
	var to := Wire.array(rk.get("to"))
	box.add_child(EntityPanels.heading("Launch to"))
	if to.is_empty() and int(rk.get("pf", 1)) == 1:
		# Space Age: a rocket needs a platform in orbit to go to (a mod that doesn't say `pf` launches none without).
		box.add_child(_dim("No platform in orbit here"))
	elif to.is_empty():
		# The base game's silo: the rocket just launches.
		var plain_launch := EntityPanels.button("Launch",
			func() -> void: Bridge.send({"t": "silo_launch", "u": unit}), 90)
		plain_launch.name = "LaunchRocket"
		plain_launch.theme_type_variation = "FGreenButton"
		plain_launch.disabled = not ready
		plain_launch.tooltip_text = "Launch the rocket" if ready else "The rocket isn't ready"
		box.add_child(plain_launch)
	for t in to:
		if not (t is Array and t.size() >= 3):
			continue
		var r := EntityPanels.row(8)
		var name := Kit.label(plain(str(t[1])))
		name.custom_minimum_size.x = Kit.px(180)
		r.add_child(name)
		var waiting := str(t[2]) in ["waiting_for_starter_pack", "starter_pack_requested"]
		r.add_child(_dim("waiting for its starter pack" if waiting else STATES.get(str(t[2]), str(t[2])).replace(" at %s", "")))
		var index := int(t[0])
		var b := EntityPanels.button("Launch", func() -> void: Bridge.send({"t": "silo_launch", "u": unit, "to": index}), 90)
		b.theme_type_variation = "FGreenButton"
		b.disabled = not ready
		b.tooltip_text = "Launch the rocket to %s" % str(t[1]) if ready else "The rocket isn't ready"
		r.add_child(b)
		# Riding up: the character gets into the rocket and goes to the platform's hub (#10).
		var go_up := func() -> void:
			Bridge.send({"t": "ride", "u": unit, "to": index})
			screen.close()
		var ride := EntityPanels.button("Ride", go_up, 70)
		ride.name = "Ride%d" % index
		ride.theme_type_variation = "FGreenButton"
		ride.disabled = not ready or waiting
		ride.tooltip_text = ("Ride the rocket up to %s's hub" % plain(str(t[1])) if ready and not waiting
			else ("The platform has no hub yet" if waiting else "The rocket isn't ready"))
		r.add_child(ride)
		box.add_child(r)
	return box


## Whether this silo supplies space platforms: its prototype's launch_to_space_platforms (`rk` pl). An older bridge
## doesn't say: then whether the game has platforms at all.
static func has_platforms(screen, rk: Dictionary) -> bool:
	if rk.has("pl"):
		return int(rk["pl"]) == 1
	if not Wire.array(rk.get("to")).is_empty():
		return true
	return screen.protos != null and screen.protos.entities_by_name.has("space-platform-hub")


static func _rocket_empty(screen) -> bool:
	var slots: Variant = screen._last.get("slots")
	for entry in Wire.array((slots as Dictionary).get("rocket") if slots is Dictionary else null):
		if entry is Array and not (entry as Array).is_empty():
			return false
	return true


## The silo's third column under the rocket's slots, as Factorio 2.1's: its buttons at the right, a line, the
## logistic requests under "Automatic requests from space platforms", the trash slots. The words are core.cfg's
## [gui-rocket-silo]. Without Space Age there is nothing to choose: Launch, and "Send to orbit automatically".
static func silo_column(screen, rk: Dictionary, col: VBoxContainer) -> void:
	var unit: int = screen.unit
	var ready := str(rk.get("st", "")) == "rocket_ready"
	var platforms := has_platforms(screen, rk)
	if platforms:
		var to := Wire.array(rk.get("to"))
		var not_ready := LocaleNames.words("gui-rocket-silo.rocket-is-not-ready", "Rocket is not ready.")
		var none := "" if ready else not_ready
		if none == "" and to.is_empty():
			none = LocaleNames.words("gui-rocket-silo.no-valid-destination-platforms", "No space platforms currently in orbit overhead.")
		var cargo_why := none if none != "" or not _rocket_empty(screen) else LocaleNames.words("gui-rocket-silo.empty-rocket", "Rocket inventory is empty.")
		col.add_child(_silo_button(screen, "DeliverCargo", LocaleNames.words("gui-rocket-silo.deliver-cargo", "Deliver cargo"), cargo_why, _toggle_pick(screen, "cargo")))
		if _silo_pick(screen) == "cargo" and cargo_why == "":
			col.add_child(_silo_targets(screen, to, false))
		var has_starter := int(rk.get("sp", 0)) == 1 or _has_starter_pack(screen)
		var build_why := ""
		if not has_starter and int(rk.get("tr", 0)) != 1:
			build_why = LocaleNames.words("gui-rocket-silo.space-platform-button-tooltip-disabled", "Rocket inventory must contain one Space platform starter pack or have 'Automatic requests from space platforms' enabled to create a new space platform.")
		elif has_starter and not ready and int(rk.get("tr", 0)) != 1:
			build_why = not_ready
		col.add_child(_silo_button(screen, "BuildPlatform", LocaleNames.words("gui-rocket-silo.space-platform-button", "Build new space platform"), build_why,
			func() -> void: Bridge.send({"t": "plat_new", "u": unit})))
		var travel_why := none
		if travel_why == "" and screen.far():
			travel_why = LocaleNames.words("gui-rocket-silo.cant-travel-remotely", "Can't travel to space while using remote view.")
		if int(rk.get("tl", 0)) == 1:
			travel_why = LocaleNames.words("gui-rocket-silo.travel-to-space-platforms-locked", "Not available yet.\nDiscover a planet via research to unlock.")
		var travel := _silo_button(screen, "TravelToPlatform", LocaleNames.words("gui-rocket-silo.travel-to-space", "Travel to space platform"), travel_why, _toggle_pick(screen, "travel"))
		var b := travel.find_child("TravelToPlatform", true, false) as Button
		b.icon = Kit.item_icon("character")
		b.expand_icon = b.icon != null
		b.add_theme_constant_override("icon_max_width", Kit.px(16))
		col.add_child(travel)
		if _silo_pick(screen) == "travel" and travel_why == "":
			col.add_child(_silo_targets(screen, to, true))
	else:
		var why := "" if ready else LocaleNames.words("gui-rocket-silo.rocket-is-not-ready", "Rocket is not ready.")
		if why == "" and _rocket_empty(screen):
			why = LocaleNames.words("gui-rocket-silo.cant-send-empty-rocket", "Can't send an empty rocket.")
		var launch := _silo_button(screen, "LaunchRocket", LocaleNames.words("gui.rocket-launch", "Launch"), why,
			func() -> void: Bridge.send({"t": "silo_launch", "u": unit}))
		col.add_child(launch)
	# (On a silo set so before Space Age it stays reachable, to turn it off.)
	if not platforms or int(rk.get("auto", 0)) == 1:
		var auto := func(on: bool) -> void: Bridge.send({"t": "set_silo", "u": unit, "auto": 1 if on else 0})
		var box := EntityPanels.checkbox(LocaleNames.words("gui-rocket-silo.send-to-orbit-automatically", "Send to orbit automatically"), int(rk.get("auto", 0)) == 1, auto)
		box.name = "SendToOrbit"
		# (The sentence names such an item: the base game's only one is the satellite, which Space Age takes away.)
		box.tooltip_text = "When the rocket inventory contains an item that has rocket launch products, it will be automatically sent to orbit."
		if screen.protos != null and screen.protos.item_names.values().has("satellite"):
			box.tooltip_text = LocaleNames.words("gui-rocket-silo.send-to-orbit-automatically-tooltip", box.tooltip_text, [LocaleNames.item("satellite")])
		col.add_child(box)
	var lc: Dictionary = screen._last.get("lc") if screen._last.get("lc") is Dictionary else {}
	if platforms or not lc.is_empty():
		col.add_child(ProductionPanels.line())
		_silo_requests(screen, rk, lc, platforms, col)
	if screen.knows_slots("trash"):
		col.add_child(ProductionPanels.trash_slots(screen))


static func _silo_requests(screen, rk: Dictionary, lc: Dictionary, platforms: bool, col: VBoxContainer) -> void:
	var unit: int = screen.unit
	var in_net := int(lc.get("in_net", 0)) == 1 or (screen._last.get("lg") is Dictionary and (screen._last["lg"] as Dictionary).get("net") is Dictionary)
	col.add_child(ProductionPanels.network_heading(LocaleNames.words("gui-logistic.title-requests", "Logistic requests"), in_net))
	if platforms:
		var strip := LogicKit.subheader()
		var tr := func(on: bool) -> void: Bridge.send({"t": "set_silo", "u": unit, "tr": 1 if on else 0})
		var box := LogicKit.info_checkbox(LocaleNames.words("gui.controlled-by-transitional-requests", "Automatic requests from space platforms"),
			LocaleNames.words("gui.controlled-by-transitional-requests-tooltip", "Automatically request supplies from the local logistic network to fulfill requests from space platforms in orbit."), int(rk.get("tr", 0)) == 1, tr)
		(box.get_child(0) as Control).name = "AutomaticRequests"
		(box.get_child(0) as Control).add_theme_font_override("font", Kit.font("bold"))
		(strip[1] as Control).add_child(box)
		col.add_child(strip[0])
	# Factorio's window has no "Trash unrequested"; on a silo where it is on (set in the earlier window) it stays, to turn it off.
	if int(lc.get("tu", 0)) == 1:
		var tu := func(on: bool) -> void: Bridge.send({"t": "set_chest_logistics", "u": unit, "tu": 1 if on else 0})
		col.add_child(EntityPanels.checkbox(LocaleNames.words("trash-not-requested-items", "Trash unrequested"), true, tu))
	# The game gives a silo a section of its own for what the platforms ask (never manual, there with the box off too):
	# shown, read only, while they ask by themselves; else what the player asks by hand, the first request adding a section.
	var automatic := int(rk.get("tr", 0)) == 1
	var asks_itself := func(s: Variant) -> bool: return s is Dictionary and int((s as Dictionary).get("man", 1)) != 1
	var by_hand := func(s: Variant) -> bool: return s is Dictionary and int((s as Dictionary).get("man", 1)) == 1
	var all_secs: Array = (lc["sec"] as Array).duplicate(true) if lc.get("sec") is Array else []
	var secs: Array = all_secs.filter(by_hand)
	var ctx := build_status_context(screen._slot_list("rocket"), Wire.array(lc.get("del")), Wire.array(lc.get("pick")))
	if automatic:
		var own: Array = all_secs.filter(asks_itself)
		var asked: Dictionary = own[0] if not own.is_empty() else {}
		col.add_child(_silo_slots(screen, asked, false, ctx, "SiloAutomatic"))
		if secs.is_empty():
			return
	if secs.size() > 1 or (secs.size() == 1 and (automatic or str(secs[0].get("g", "")) != "")):  # each with its header
		var all := sections(screen, secs, [], false, ctx)
		var title := all.get_child(0)
		all.remove_child(title)
		title.queue_free()
		col.add_child(all)
		return
	var only: Dictionary = secs[0] if not secs.is_empty() else {}
	col.add_child(_silo_slots(screen, only, true, ctx, "SiloRequests"))


## How long a silo's first request by hand waits for the section it asked for before it may ask again.
const SILO_FIRST_MSEC := 3000


## A section's request slots without a header; `sec` {}: none yet (`set_section` i 0 adds it).
static func _silo_slots(screen, sec: Dictionary, editable: bool, ctx: Dictionary, node_name: String) -> Control:
	var unit: int = screen.unit
	var filters: Array = (sec.get("f") as Array).duplicate(true) if sec.get("f") is Array else []
	var index := int(sec.get("i", 0))
	# The first request by hand asks for a section (i 0). Until it is there what is set next is kept and sent to it then:
	# asked again, the bridge would add a second one.
	var first: Variant = screen.get_meta("silo_first") if screen.has_meta("silo_first") else null
	if editable and first is Dictionary and int(first["u"]) == unit:
		var waits: bool = Time.get_ticks_msec() - int(first["t"]) < SILO_FIRST_MSEC
		if index > 0:
			screen.remove_meta("silo_first")
			if waits and bool(first["more"]):
				filters = (first["f"] as Array).duplicate(true)
				Bridge.send({"t": "set_section", "u": unit, "i": index, "f": filters})
		elif waits:
			filters = (first["f"] as Array).duplicate(true)
	var send := func(l: Array) -> void:
		if index > 0:
			# Only the request that changed (a bridge that counts them): a list from when the window was drawn would
			# put back what was removed since.
			var msg := {"t": "set_section", "u": unit, "i": index}
			if sec.has("n"):
				var change := ProductionPanels.request_change(filters, l)
				if change.is_empty():
					return
				msg.merge(change)
			else:
				msg["f"] = l
			Bridge.send(msg)
			return
		var asked: Variant = screen.get_meta("silo_first") if screen.has_meta("silo_first") else null
		var again: bool = asked is Dictionary and int(asked["u"]) == unit and Time.get_ticks_msec() - int(asked["t"]) < SILO_FIRST_MSEC
		if not again:
			Bridge.send({"t": "set_section", "u": unit, "i": 0, "f": l})
		screen.set_meta("silo_first", {"u": unit, "f": l.duplicate(true), "more": again,
			"t": int(asked["t"]) if again else Time.get_ticks_msec()})
		screen._rebuild_now()
	var strip_slots := _request_slots(screen, filters, [], _unlocked_qualities(screen), false, send, Kit.COLUMNS, editable, ctx,
		float(sec.get("m", 1.0)), int(sec.get("on", 1)) == 1)
	strip_slots.name = node_name
	return strip_slots


## One of the silo's buttons, at the column's right; `why`: why it can't be pressed now ("": it can).
static func _silo_button(_screen, node_name: String, text: String, why: String, on_press: Callable) -> Control:
	var r := EntityPanels.row(0)
	r.alignment = BoxContainer.ALIGNMENT_END
	var b := EntityPanels.button(text, on_press, 198)
	b.name = node_name
	b.disabled = why != ""
	b.tooltip_text = why
	r.add_child(b)
	return r


## Which of the two lists of platforms is open in this silo's window ("cargo", "travel", "").
static func _silo_pick(screen) -> String:
	var pick: Variant = screen.get_meta("silo_pick") if screen.has_meta("silo_pick") else null
	return str(pick[1]) if pick is Array and int(pick[0]) == int(screen.unit) else ""


static func _toggle_pick(screen, which: String) -> Callable:
	return func() -> void:
		screen.set_meta("silo_pick", [screen.unit, "" if _silo_pick(screen) == which else which])
		screen._rebuild_now()


## "Select rocket destination": the platforms overhead, a button each. Cargo also goes to one still waiting for its
## starter pack when the rocket has it; nobody can travel to one without a hub.
static func _silo_targets(screen, to: Array, travel: bool) -> Control:
	var unit: int = screen.unit
	var box := EntityPanels.column(4)
	box.name = "Destinations"
	box.add_child(EntityPanels.heading(LocaleNames.words("gui-rocket-silo.select-space-platform", "Select rocket destination")))
	for t in to:
		if not (t is Array and t.size() >= 3):
			continue
		var index := int(t[0])
		var waiting := str(t[2]) in ["waiting_for_starter_pack", "starter_pack_requested"]
		var go := func() -> void:
			screen.set_meta("silo_pick", [unit, ""])
			if travel:
				Bridge.send({"t": "ride", "u": unit, "to": index})
				screen.close()
			else:
				Bridge.send({"t": "silo_launch", "u": unit, "to": index})
				screen._rebuild_now()
		var b := LogicKit.wide_button(plain(str(t[1])), go)
		b.name = "Destination%d" % index
		if waiting and (travel or not _has_starter_pack(screen)):
			b.disabled = true
			var called := plain(str(t[1]))
			b.tooltip_text = LocaleNames.words("gui-rocket-silo.platform-needs-starter-pack", "Space platform %s has not been built yet." % called, [called])
		box.add_child(b)
	return box


## gui.col: {n, f: [chunk or ""]}. Click a filter: the next asteroid chunk; right click clears it.
static func collector(screen, col: Dictionary) -> Control:
	var box := EntityPanels.column(6)
	box.add_child(EntityPanels.heading("Asteroid chunk filter"))
	var n := int(col.get("n", 0))
	var filters: Array = Wire.array(col.get("f")).duplicate()
	while filters.size() < n:
		filters.append("")
	var chunks := _chunk_names(screen)
	var unit: int = screen.unit
	var r := EntityPanels.row(4)
	for i in n:
		var index := i
		var s := Slot.new()
		s.theme_type_variation = "FSlotButton"
		s.set_stack(str(filters[i]), -1)
		s.set_tip(Kit.pretty(str(filters[i])) if str(filters[i]) != "" else "No filter",
			[["Click: the next asteroid chunk · Right click: clear", "", Kit.DISABLED_TEXT]])
		var on_click := func(button_index: int, _shift: bool) -> void:
			var l := filters.duplicate()
			if button_index == MOUSE_BUTTON_RIGHT or chunks.is_empty():
				l[index] = ""
			else:
				var at := chunks.find(str(l[index]))
				l[index] = chunks[(at + 1) % chunks.size()]
			Bridge.send({"t": "set_collector", "u": unit, "f": l})
		s.clicked.connect(on_click)
		r.add_child(s)
	box.add_child(r)
	r.tooltip_text = "Collects only these chunks (none set: any)"
	return box


## Asteroid chunks the game knows (items named *-asteroid-chunk).
static func _chunk_names(screen) -> Array:
	var out: Array = []
	var protos = screen.protos
	if protos != null:
		for name in protos.item_names.values():
			if str(name).ends_with("-asteroid-chunk"):
				out.append(str(name))
	if out.is_empty():
		out = ["metallic-asteroid-chunk", "carbonic-asteroid-chunk", "oxide-asteroid-chunk"]
	out.sort()
	return out


## gui.eff: the machine's effects, Factorio's "+20% speed" lines, in thousandths.
static func effects(eff: Dictionary) -> Control:
	var r := EntityPanels.row(14)
	r.add_child(EntityPanels.heading("Effects"))
	for e in EFFECT_NAMES:
		if eff.has(e[0]):
			var v := int(eff[e[0]]) / 10.0
			var l := Kit.label("%s %s%s%%" % [e[1], "+" if v > 0 else "", str(snappedf(v, 0.1))])
			var good := v > 0 if e[0] in ["sp", "pr", "q"] else v < 0
			l.add_theme_color_override("font_color", Kit.GREEN_TEXT if good else Kit.RED_TEXT)
			r.add_child(l)
	return r
