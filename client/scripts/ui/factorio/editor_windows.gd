extends RefCounted
## The windows of a loader (its filters) and of the map editor's entities: infinity chest, infinity pipe, linked chest
## and electric energy interface. logic_windows.gd and machine_screen.gd put them under the status line or the
## chest's slots. Each window's layout is one function here and its sizes are the constants below: Factorio's own
## windows haven't been compared with these yet. The texts are the game's (core.cfg, read from the install), the
## English after them is for a run without one.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const LogicKit := preload("res://scripts/ui/factorio/logic_kit.gd")
const EntityPanels := preload("res://scripts/ui/factorio/entity_panels.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")

## Widths at scale 1: number fields, the mode's list, the label before a field.
const COUNT_WIDTH := 90
const ENERGY_WIDTH := 110
const MODE_WIDTH := 130
const LABEL_WIDTH := 150
## What a new filter starts with.
const NEW_COUNT := 1
const NEW_PERCENT := 100
const LINK_MAX := 4294967295
const TICKS := 60.0  # power is shown a second, sent a tick
const UNITS := ["", "k", "M", "G", "T", "P", "E", "Z", "Y", "R", "Q"]
const MODES := {"at-least": "At least", "at-most": "At most", "exactly": "Exactly", "add": "Add", "remove": "Remove"}


# --- the windows ---------------------------------------------------------------------------------

## The number being typed goes out before `node`'s next command or the window's closing. (The screen isn't rebuilt while
## a field has the keyboard, so a row's controls share one filter that each changes and sends whole.)
static func commit_field(node: Control) -> void:
	var field: Control = node.get_viewport().gui_get_focus_owner() if node.is_inside_tree() else null
	if field != null and field.has_meta("editor_field"):
		field.release_focus()


## A loader: "Use filters" and Whitelist / Blacklist as an inserter's, and its filter slots.
static func loader(screen, ldr: Dictionary) -> Control:
	var box := _box("LoaderSettings")
	var r := EntityPanels.row(8)
	var left := EntityPanels.column(4)
	var mode := str(ldr.get("m", "none"))
	# The side the switch stood on while the filters are off, which the game doesn't keep.
	var kept: Array = screen.get_meta("loader_side", [0, ""])
	var side := mode
	if mode == "none":
		side = str(kept[1]) if int(kept[0]) == int(screen.unit) else "whitelist"
	screen.set_meta("loader_side", [int(screen.unit), side])
	left.add_child(EntityPanels.checkbox("Use filters", mode != "none",
		func(on: bool) -> void: screen.model.set_loader(screen.unit, {"m": side if on else "none"})))
	var sw := LogicKit.switch("Whitelist", "Blacklist", "right" if side == "blacklist" else "left",
		func(s: String) -> void: screen.model.set_loader(screen.unit, {"m": "blacklist" if s == "right" else "whitelist"}))
	sw.name = "FilterMode"
	left.add_child(sw)
	r.add_child(left)
	var items: Array = ldr.get("f", []) if ldr.get("f") is Array else []
	var qualities: Array = ldr.get("q", []) if ldr.get("q") is Array else []
	var n := int(ldr.get("n", 0))
	var frame := Kit.panel("FDeepFrame")
	var grid := Kit.slot_grid(maxi(1, n))
	frame.add_child(grid)
	for i in n:
		var index := i + 1
		var set_filter := func(_type: String, item: String) -> void:
			var change := {"i": index, "f": item}
			if item != "" and mode == "none":
				change["m"] = side  # as with an inserter, a filter set is a filter used
			screen.model.set_loader(screen.unit, change)
		var slot := EntityPanels.choose_slot(screen, str(items[i]) if i < items.size() else "", ["item"], set_filter, "Filter")
		_show_quality(slot, str(qualities[i]) if i < qualities.size() else "")
		grid.add_child(slot)
	LogicKit.push_right(r, frame)
	box.add_child(r)
	return box


## An infinity chest's "Infinity filters": a row a filter (item, mode, count), an empty one after them, and
## "Remove unfiltered items".
static func infinity_chest(screen, inf: Dictionary) -> Control:
	var box := _box("InfinityFilters")
	box.add_child(Kit.label(LocaleNames.words("gui-infinity-container.title", "Infinity filters"), "FHeading"))
	var free := 1
	for f in (inf.get("f") if inf.get("f") is Array else []):
		if f is Array and f.size() >= 4:
			box.add_child(_chest_filter(screen, int(f[0]), str(f[1]), int(f[2]), str(f[3]), str(f[4]) if f.size() > 4 else ""))
			free = maxi(free, int(f[0]) + 1)
	box.add_child(_chest_filter(screen, free, "", NEW_COUNT, "at-least", ""))
	box.add_child(LogicKit.info_checkbox(LocaleNames.words("gui-infinity-container.remove-unfiltered-items", "Remove unfiltered items"),
		LocaleNames.words("gui-infinity-container.remove-unfiltered-items-tooltip", "Remove items from the inventory that aren't part of the filters list."),
		int(inf.get("rm", 0)) == 1, func(on: bool) -> void: screen.model.set_editor_entity(screen.unit, {"rm": 1 if on else 0})))
	return box


## An infinity pipe: its fluid, how full and how, and the temperature.
static func infinity_pipe(screen, ipf: Array) -> Control:
	var box := _box("InfinityPipe")
	var filter: Array = ipf.duplicate() if ipf.size() >= 4 else ["", NEW_PERCENT, "at-least"]
	var fluid := str(filter[0])
	var unit: int = screen.unit
	var send := func() -> void: screen.model.set_editor_entity(unit, {"ipf": filter.duplicate()})
	var set_fluid := func(_type: String, name: String) -> void:
		commit_field(screen)
		filter[0] = name
		filter.resize(3)  # another fluid starts at its own temperature
		send.call()
	var set_mode := func(m: String) -> void:
		commit_field(screen)
		filter[2] = m
		send.call()
	var set_percent := func(text: String) -> bool:
		if not text.is_valid_float() or text.to_float() < 0.0 or text.to_float() > 100.0:
			return false
		filter[1] = text.to_float()
		send.call()
		return true
	var set_degrees := func(text: String) -> bool:
		if not text.is_valid_float():
			return false
		filter.resize(4)
		filter[3] = text.to_float()
		send.call()
		return true
	var r := EntityPanels.row(8)
	r.add_child(EntityPanels.choose_slot(screen, fluid, ["fluid"], set_fluid, "Fluid"))
	if fluid != "":
		r.add_child(_mode_list(str(filter[2]), MODES.keys(), "gui-infinity-pipe", set_mode))
		r.add_child(_number(_plain(float(filter[1])), COUNT_WIDTH, set_percent))
		r.add_child(_middle(Kit.label(LocaleNames.words("gui-infinity-pipe.percent", "%"))))
	box.add_child(r)
	if fluid != "":
		box.add_child(_field(LocaleNames.words("gui-infinity-pipe.temperature", "Temperature"), _plain(float(filter[3])), COUNT_WIDTH, "°C", set_degrees))
	return box


## A linked chest: "Link", the number it shares its inventory by.
static func linked_chest(screen, link: float) -> Control:
	var box := _box("LinkedChest")
	var unit: int = screen.unit
	var set_link := func(text: String) -> bool:
		if not text.is_valid_int() or text.to_int() < 0 or text.to_int() > LINK_MAX:
			return false
		screen.model.set_editor_entity(unit, {"link": text.to_int()})
		return true
	box.add_child(_field(LocaleNames.words("gui-linked-container.title", "Link"), _plain(link), COUNT_WIDTH, "", set_link))
	return box


## An electric energy interface: buffer size, power production and power usage ("500G", "20 MJ"). (Its flow limits
## aren't sent, and its mode can't be set by a mod.)
static func energy_interface(screen, eei: Dictionary) -> Control:
	var box := _box("EnergyInterface")
	var unit: int = screen.unit
	for spec in [["buf", "buffer-size", "Buffer size", "J", 1.0], ["prod", "power-production", "Power production", "W", TICKS],
			["use", "power-usage", "Power usage", "W", TICKS]]:
		var key: String = spec[0]
		var per: float = spec[4]
		var set_energy := func(text: String) -> bool:
			var v := energy_of(text)
			if v < 0.0:
				return false
			screen.model.set_editor_entity(unit, {key: v / per})
			return true
		box.add_child(_field(LocaleNames.words("gui-electric-energy-interface." + str(spec[1]), str(spec[2])),
			energy_text(float(eei.get(key, 0.0)) * per), ENERGY_WIDTH, str(spec[3]), set_energy))
	return box


# --- pieces --------------------------------------------------------------------------------------

static func _box(name: String) -> VBoxContainer:
	var box := EntityPanels.column(6)
	box.name = name
	return box


static func _chest_filter(screen, index: int, item: String, count: int, mode: String, quality: String) -> Control:
	var r := EntityPanels.row(8)
	var filter: Array = [index, item, count, mode]
	if quality != "":
		filter.append(quality)
	var unit: int = screen.unit
	var send := func() -> void: screen.model.set_editor_entity(unit, {"inf": filter.duplicate()})
	var set_item := func(_type: String, name: String) -> void:
		commit_field(screen)
		filter[1] = name
		filter.resize(4)
		send.call()
	var set_mode := func(m: String) -> void:
		commit_field(screen)
		filter[3] = m
		send.call()
	var slot := EntityPanels.choose_slot(screen, item, ["item"], set_item, "Infinity filter")
	_show_quality(slot, quality)
	r.add_child(slot)
	var set_count := func(text: String) -> bool:
		if not text.is_valid_int() or text.to_int() < 0:
			return false
		filter[2] = text.to_int()
		send.call()
		return true
	if item != "":
		r.add_child(_mode_list(mode, ["at-least", "at-most", "exactly"], "gui-infinity-container", set_mode))
		r.add_child(_number(str(count), COUNT_WIDTH, set_count))
	return r


static func _show_quality(slot: Control, quality: String) -> void:
	if quality != "" and quality != "normal":
		slot.set_extra({"quality": quality})


## The modes as a list, the chosen one's meaning as its tooltip.
static func _mode_list(mode: String, modes: Array, section: String, on_pick: Callable) -> OptionButton:
	var list := MenuKit.dropdown(modes.map(func(m: String) -> Array: return [LocaleNames.words("gui-infinity-container." + m, MODES[m]), m]), mode)
	list.name = "Mode"
	list.custom_minimum_size.x = Kit.px(MODE_WIDTH)
	list.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	list.tooltip_text = LocaleNames.words("%s.%s-tooltip" % [section, mode], "")
	list.item_selected.connect(func(i: int) -> void: on_pick.call(str(modes[i])))
	return list


## A label, a field and its unit.
static func _field(label: String, value: String, width: int, unit: String, on_set: Callable) -> Control:
	var r := EntityPanels.row(8)
	var l := _middle(Kit.label(label))
	l.custom_minimum_size.x = Kit.px(LABEL_WIDTH)
	r.add_child(l)
	r.add_child(_number(value, width, on_set))
	if unit != "":
		r.add_child(_middle(Kit.label(unit)))
	return r


static func _middle(l: Label) -> Label:
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return l


## A field that sends what was typed once, on Enter or when it is left, if it changed; `on_set(text)` says whether it
## can be: what can't goes back to the value before.
static func _number(value: String, width: int, on_set: Callable) -> LineEdit:
	var e := MenuKit.textbox(value)
	e.set_meta("editor_field", true)
	e.custom_minimum_size.x = Kit.px(width)
	e.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var shown := [value]
	var commit := func() -> void:
		var text := e.text.strip_edges()
		if text == shown[0]:
			return
		if bool(on_set.call(text)):
			shown[0] = text
		else:
			e.text = shown[0]
	var on_enter := func(_t: String) -> void:
		commit.call()
		e.release_focus()
	e.text_submitted.connect(on_enter)
	e.focus_exited.connect(commit)
	return e


## A number without a needless ".0", two decimals at most.
static func _plain(v: float) -> String:
	var text := "%.2f" % v
	return text.rstrip("0").trim_suffix(".")


## 5e11 -> "500G".
static func energy_text(v: float) -> String:
	var i := 0
	while v >= 999.995 and i < UNITS.size() - 1:
		v /= 1000.0
		i += 1
	return _plain(v) + str(UNITS[i])


## "500G", "500 GW", "20mj" -> the number, -1.0 for anything else. (Small letters count: nothing here is in milli.)
static func energy_of(text: String) -> float:
	var t := text.strip_edges().to_upper().trim_suffix("J").trim_suffix("W").strip_edges()
	if t == "":
		return -1.0
	var i := 0
	for u in range(1, UNITS.size()):
		if t.ends_with(str(UNITS[u]).to_upper()):
			i = u
			t = t.left(-1).strip_edges()
			break
	if not t.is_valid_float() or t.to_float() < 0.0:
		return -1.0
	return t.to_float() * pow(1000.0, i)
