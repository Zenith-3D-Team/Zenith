extends RefCounted
## Crafting machines in the entity panel. Like the other entity lines these change
## only on a new report. Keep the label and icon controls across stock changes.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const Production := preload("res://scripts/ui/factorio/production_panels.gd")
const Machine := preload("res://scripts/ui/factorio/machine_screen.gd")
const CountedIcon := preload("counted_icon.gd")
const ModOwners := preload("res://scripts/ui/factorio/mod_owners.gd")
const InfoText := preload("res://scripts/ui/factorio/info_text.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const MACHINE_TYPES := [
	"assembling-machine", "furnace", "rocket-silo",
	"mining-drill", "offshore-pump", "lab", "agricultural-tower", "asteroid-collector", "thruster",
	"boiler", "generator", "burner-generator", "reactor", "fusion-reactor", "fusion-generator",
	"solar-panel", "accumulator", "lightning-attractor", "electric-energy-interface", "heat-interface",
	"beacon", "roboport", "radar", "pump", "inserter",
	"ammo-turret", "electric-turret", "fluid-turret", "artillery-turret",
	"lamp", "programmable-speaker", "power-switch", "display-panel",
	"arithmetic-combinator", "decider-combinator", "selector-combinator", "constant-combinator",
	"loader", "loader-1x1",
]
const PRODUCER_TYPES := ["generator", "burner-generator", "solar-panel", "fusion-generator"]
const TURRET_TYPES := ["ammo-turret", "electric-turret", "fluid-turret", "artillery-turret"]
const SIZE := 32
const GAP := 2
const COUNT_FONT := 13
const ARROW := 21


static func _box(gap := 0) -> HBoxContainer:
	var box := HBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", Kit.px(gap))
	return box


static func _row(panel, caption: String, value := "", quality := false) -> void:
	var key := "M|" + caption
	var row := panel._keep(key) as HBoxContainer
	if row == null:
		row = _box()
		row.add_child(Kit.label(caption, "FHeading"))
		var label := Kit.label("")
		if caption == "Last user:":
			label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		row.add_child(label)
		if quality:
			var tex := GuiAssets.core_sprite("icons/mip/quality-info-blue.png")
			if tex != null:
				var diamond := Production.icon(tex, 14)
				diamond.mouse_filter = Control.MOUSE_FILTER_IGNORE
				row.add_child(diamond)
		panel._add(row, key)
	var lbl := row.get_child(1) as Label
	var target_text := " " + value if value != "" else ""
	if lbl.text != target_text:
		lbl.text = target_text


static func _status(panel, reason: String) -> void:
	if reason == "":
		return
	var row := panel._keep("M|status") as HBoxContainer
	if row == null:
		row = _box(2)
		row.name = "MachineStatus"
		var dot := Production.icon(null, 18)
		dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(dot)
		var label := Kit.label("", "FHeading")
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		# Word wrap must know the available width before the first scroll fit.
		label.custom_minimum_size.x = Kit.px(218)
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		row.add_child(label)
		panel._add(row, "M|status")
	var dot := row.get_child(0) as TextureRect
	var tex := GuiAssets.status_dot(Machine.status_color(reason))
	if dot.texture != tex:
		dot.texture = tex
	var lbl := row.get_child(1) as Label
	var txt := Machine.status_text(reason)
	if lbl.text != txt:
		lbl.text = txt


static func rule(panel, key: String, thickness: int, padding: float) -> void:
	var sig := "M|rule|" + key
	if panel._keep(sig) != null:
		return
	var band := MarginContainer.new()
	band.mouse_filter = Control.MOUSE_FILTER_IGNORE
	band.add_theme_constant_override("margin_left", -Kit.px(6))
	band.add_theme_constant_override("margin_top", Kit.px(padding))
	band.add_theme_constant_override("margin_bottom", Kit.px(padding))
	var dark := Color(0.04, 0.035, 0.03)
	var light := Color(0.4, 0.36, 0.30)
	band.add_child(panel._rule(dark if key == "power" else light, light if key == "power" else dark, Kit.px(thickness)))
	panel._add(band, sig)


static func _arrow() -> Control:
	var tex := GuiAssets.core_sprite("icons/mip/recipe-arrow.png")
	if tex == null:
		return Kit.label("→", "FHeading")
	var arrow := Production.icon(tex, ARROW)
	arrow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return arrow


## Entries are [item, text, quality], with an empty entry for the recipe arrow.
## Fit whole icons, reserving the arrow and the first product together.
static func _icons(panel, key: String, entries: Array) -> void:
	var width := Kit.px(panel.WIDTH) - 2 * Kit.px(4) - Kit.px(6)
	var gap := Kit.px(GAP)
	var widths: Array[int] = []
	for entry in entries:
		if entry.is_empty():
			widths.append(Kit.px(ARROW))
			continue
		var mark := Kit.px(15) if entry[2] not in ["", "normal"] else 0
		var span := CountedIcon.text_width(entry[1], Kit.px(COUNT_FONT))
		widths.append(maxi(Kit.px(SIZE), span + mark))
	var start := 0
	while start < entries.size():
		var used := 0
		var end := start
		while end < entries.size():
			var required := widths[end] + (gap if end > start else 0)
			if entries[end].is_empty():
				required += gap + widths[end + 1]
			if used + required > width and end > start:
				break
			used += widths[end] + (gap if end > start else 0)
			end += 1
		var row := _icon_row(panel, key + str(start), entries.slice(start, end))
		# A near-full recipe row ends with the rate flush to the panel edge.
		# Short recipes stay together, with the output next to the arrow.
		if key == "RecipeRates" and end == entries.size():
			var product := row.get_child(-1) as CountedIcon
			if product != null:
				var spare := clampi(width - used, 0, Kit.px(10))
				product.custom_minimum_size.x = widths[end - 1] + spare if widths[end - 1] > Kit.px(SIZE) else widths[end - 1]
		start = end


## Keep a row when stacks appear or disappear. Rebuild its tail only from
## the first place where a product and the recipe arrow trade positions.
static func _icon_row(panel, id: String, entries: Array) -> HBoxContainer:
	var sig := "M|" + id
	var row := panel._keep(sig) as HBoxContainer
	if row == null:
		row = _box(GAP)
		row.name = id
		row.custom_minimum_size.y = Kit.px(38)
		panel._add(row, sig)
	var kept := 0
	while kept < mini(entries.size(), row.get_child_count()):
		var icon := row.get_child(kept) as CountedIcon
		var cell: Array = entries[kept]
		if cell.is_empty() != (icon == null):
			break
		if icon != null:
			icon.set_item(cell[0], cell[2])
			icon.set_amount(cell[1])
		kept += 1
	while row.get_child_count() > kept:
		var gone := row.get_child(-1)
		row.remove_child(gone)
		gone.queue_free()
	for i in range(kept, entries.size()):
		var cell: Array = entries[i]
		row.add_child(_arrow() if cell.is_empty() else CountedIcon.new(cell[0], cell[1], SIZE, cell[2], COUNT_FONT))
	return row


static func _rates(panel, io: Dictionary) -> void:
	var outputs: Array = io.get("o", [])
	var cells: Array = []
	for side in ["i", "o"]:
		var items: Array = io.get(side, [])
		if side == "o" and not cells.is_empty() and not items.is_empty():
			cells.append([])
		for i in items.size():
			var text: String = panel.rate_text(int(items[i][2])).trim_suffix("/s")
			var is_end: bool = (side == "o" and i == items.size() - 1) or (side == "i" and outputs.is_empty() and i == items.size() - 1)
			if is_end:
				text += " /s"
			cells.append([str(items[i][1]), text, ""])
	_icons(panel, "RecipeRates", cells)


static func _fluid_role(box: Dictionary, recipe: Dictionary) -> String:
	if box.has("role"):
		return box["role"]
	for side in ["i", "o"]:
		for item in recipe.get(side, []):
			if item[0] == "fluid" and item[1] == box["fluid"]:
				return "input" if side == "i" else "output"
	return "input"


static func _contents(panel, info: Dictionary) -> void:
	var cells: Array = []
	var recipe: Dictionary = info.get("io", {})
	var placed_boxes := {}
	var fl_boxes: Array = info.get("fl", [])
	for role in ["input", "output", "fuel", "burnt", "ammo", "robots", "repair", "rocket", "trash", "chest"]:
		var stacks: Dictionary = {}
		for inv in info.get("inv", []):
			if inv[0] == role:
				for stack in inv[1]:
					var item: String = stack[0]
					if not stacks.has(item):
						stacks[item] = []
					stacks[item].append([item, Kit.count_text(int(stack[1])), stack[2] if stack.size() > 2 else ""])
		for idx in fl_boxes.size():
			var box: Dictionary = fl_boxes[idx]
			if int(box["amount"]) > 0 and _fluid_role(box, recipe) == role:
				placed_boxes[idx] = true
				var fluid: String = box["fluid"]
				if not stacks.has(fluid):
					stacks[fluid] = []
				stacks[fluid].append([fluid, Kit.count_text(int(box["amount"])), ""])
		# Factorio returns inventory order, which can differ from recipe order.
		for part in recipe.get("i" if role == "input" else "o", []):
			if stacks.has(part[1]):
				cells.append_array(stacks[part[1]])
				stacks.erase(part[1])
		for group in stacks.values():
			cells.append_array(group)
	for idx in fl_boxes.size():
		if not placed_boxes.has(idx):
			var box: Dictionary = fl_boxes[idx]
			if int(box["amount"]) > 0:
				cells.append([str(box["fluid"]), Kit.count_text(int(box["amount"])), ""])
	if info.get("held") is Array and (info["held"] as Array).size() >= 2:
		var h: Array = info["held"]
		cells.append([str(h[0]), Kit.count_text(int(h[1])), str(h[2]) if h.size() >= 3 else ""])
	if not cells.is_empty():
		_row(panel, "Contents:")
		_icons(panel, "StoredItems", cells)


static func _modules(panel, info: Dictionary) -> void:
	var mods: Array = info.get("m", [])
	if mods.is_empty():
		return
	_row(panel, "Modules:")
	var cells: Array = []
	for m in mods:
		if m is Array and m.size() >= 2:
			cells.append([str(m[0]), str(int(m[1])), str(m[2]) if m.size() >= 3 else ""])
	if not cells.is_empty():
		_icons(panel, "ModuleIcons", cells)


static func _power_head(panel, key: String, title_text: String) -> void:
	var sig := "M|head|" + key
	if panel._keep(sig) != null:
		return
	var head := _box(2)
	var bolt := TextureRect.new()
	bolt.texture = panel._bolt_icon()
	bolt.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	bolt.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	bolt.custom_minimum_size = Kit.pxv(16, 16)
	bolt.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bolt.texture_filter = Kit.ICON_FILTER
	head.add_child(bolt)
	var title := Kit.label(title_text, "FHeading")
	title.add_theme_color_override("font_color", panel.HEADING)
	head.add_child(title)
	panel._add(head, sig)


static func _power_bar(panel, sig: String, bar_name: String, label_text: String, value: int) -> void:
	var kept: Control = panel._keep(sig)
	if kept != null:
		var bar := kept.find_child(bar_name, false, false) as ProgressBar
		if bar != null and bar.value != value:
			bar.value = value
		return
	var row := _box(3)
	var label := Kit.label(label_text, "FHeading")
	label.add_theme_font_override("font", Kit.font("bold"))
	row.add_child(label)
	var bar := Kit.progress_bar(panel.BAR)
	bar.max_value = 1000
	bar.value = value
	bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.name = bar_name
	row.add_child(bar)
	panel._add(row, sig)


static func _bonus(panel, n: int) -> String:
	return " (%s)" % panel.effect_text(n) if n != 0 else ""


static func _watts(watts: float) -> String:
	for unit in [[1e9, "GW"], [1e6, "MW"], [1e3, "kW"], [1.0, "W"]]:
		if watts >= float(unit[0]) or unit[1] == "W":
			# Round halves up so 1,425,000 W reads 1.43 MW.
			var v := roundf(watts * 100.0 / float(unit[0])) / 100.0
			return String.num(v, 2) + " " + unit[1]
	return ""


static func _electricity(panel, stats: Dictionary, el: Dictionary, consumption: int) -> void:
	var drain := float(el.get("mn", stats.get("drain", 0)))
	var active := float(el["mx"]) - drain if el.has("mx") else float(stats.get("energy", 0))
	if active <= 0.0 and el.is_empty():
		return
	rule(panel, "power", 3, 3)
	panel._electric_head()
	rule(panel, "under", 1, 2.5)
	_row(panel, "Max. consumption:")
	var value := panel._keep("M|max") as Label
	if value == null:
		value = Kit.label("")
		value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		panel._add(value, "M|max")
	var target_text := _watts(active) + _bonus(panel, consumption)
	if drain > 0.0:
		target_text += " + " + _watts(drain)
		_row(panel, "Min. consumption:", _watts(drain))
	if value.text != target_text:
		value.text = target_text
	panel._electricity_bar(el, true)


static func _electricity_producer(panel, stats: Dictionary, pw: Dictionary) -> void:
	var max_w := float(pw.get("max", stats.get("power", 0)))
	var out_w := float(pw.get("out", 0))
	if max_w <= 0.0 and out_w <= 0.0:
		return
	rule(panel, "power", 3, 3)
	_power_head(panel, "prod", "Produces electricity")
	rule(panel, "under", 1, 2.5)
	if max_w > 0.0:
		_row(panel, "Power output:", "%s / %s" % [_watts(out_w), _watts(max_w)])
		var ratio := roundi(clampf(out_w / max_w, 0.0, 1.0) * 1000.0)
		_power_bar(panel, "M|pbar", "PowerOut", "Electricity:", ratio)
	else:
		_row(panel, "Power output:", _watts(out_w))


static func _electricity_storage(panel, pw: Dictionary) -> void:
	var cap := float(pw.get("b", 0))
	if cap <= 0.0:
		return
	var cur := float(pw.get("e", 0))
	rule(panel, "power", 3, 3)
	_power_head(panel, "stor", "Electricity")
	rule(panel, "under", 1, 2.5)
	_row(panel, "Charge:", "%s / %s" % [InfoText.joules(cur), InfoText.joules(cap)])
	var ratio := roundi(clampf(cur / cap, 0.0, 1.0) * 1000.0)
	_power_bar(panel, "M|sbar", "Electricity", "Electricity:", ratio)


static func _entity_kind(panel, stats: Dictionary) -> String:
	var kind := str(stats.get("type", ""))
	if kind != "":
		return kind
	var rec = panel.get("_seen_rec")
	var player = panel.get("player")
	var world = player.get("world") if player != null else null
	if rec != null and world != null and world.protos != null:
		var proto = world.protos.entity(rec.proto_id)
		if proto != null:
			return str(proto.type)
	return ""


static func _modifiers(panel, stats: Dictionary, info: Dictionary, eff: Dictionary, options: Dictionary) -> void:
	var prod := int(eff.get("pr", 0))
	if prod != 0:
		_row(panel, "Productivity:", panel.effect_text(prod))
	var quality := int(eff.get("q", 0))
	var raw := int(info.get("rawq", quality))
	if options.quality and (raw != 0 or quality != 0):
		var chance: String = panel.effect_text(maxi(0, quality)).trim_prefix("+")
		_row(panel, "Quality:", chance + _bonus(panel, raw))
	if not options.pollution:
		return
	var pollution := stats.get("poll", {}) as Dictionary
	if info.has("pollution") or pollution.has("pollution"):
		var amount := float(info.get("pollution", 0)) / 1000.0
		if not info.has("pollution"):
			amount = float(pollution["pollution"]) * maxf(0.2, 1.0 + int(eff.get("co", 0)) / 1000.0)
			amount *= maxf(0.2, 1.0 + int(eff.get("po", 0)) / 1000.0)
		if amount != 0:
			_row(panel, "Pollution:", String.num(amount, 2) + "/m")
	for kind in pollution:
		if kind != "pollution":
			_row(panel, Kit.pretty(str(kind)) + ":", String.num(float(pollution[kind]), 2) + "/m")


static func present(panel, stats: Dictionary, info: Dictionary, owners: String, reason: String, health: float, options: Dictionary) -> void:
	var kind := _entity_kind(panel, stats)
	var rec = panel.get("_seen_rec")
	# Match the tooltip title and the 20 px line spacing, including font leading.
	if not panel._head.has_theme_stylebox_override("panel"):
		panel._body.add_theme_constant_override("margin_right", 0)
		var leading := Kit.px(20) - ceili(Kit.font("bold").get_height(Kit.px(14)))
		panel._lines.add_theme_constant_override("separation", leading)
		panel._head.add_theme_stylebox_override("panel", Kit.style_with_margins("tooltip_title", 6, 3, 6, 3))
		panel._head.custom_minimum_size.y = Kit.px(27)
	if options.owners and owners != "":
		panel._line(owners, ModOwners.COLOR)
		rule(panel, "owners", 2, 2)
	if rec != null and rec.extra.has("q") and str(rec.extra["q"]) not in ["", "normal"]:
		_row(panel, "Quality:", str(rec.extra["q"]).capitalize())
	if options.status:
		_status(panel, reason)
	var eff: Dictionary = info.get("eff", {})
	var bonus := int(eff.get("sp", 0))
	if options.panel_speed:
		if kind == "mining-drill":
			var speed := float(stats.get("mine_speed", 0)) * maxf(0.2, 1.0 + bonus / 1000.0)
			if info.has("cs"):
				speed = int(info["cs"]) / 1000.0
			if speed > 0:
				_row(panel, "Mining speed:", String.num(speed, 3) + "/s" + _bonus(panel, bonus), true)
		elif kind == "lab":
			var speed := float(stats.get("research", 0)) * maxf(0.2, 1.0 + bonus / 1000.0)
			if info.has("cs"):
				speed = int(info["cs"]) / 1000.0
			if speed > 0:
				_row(panel, "Research speed:", String.num(speed, 3) + _bonus(panel, bonus), true)
		elif kind in ["offshore-pump", "pump"]:
			if info.has("cs"):
				_row(panel, "Pumping speed:", panel.thousands(roundi(int(info["cs"]) / 1000.0)) + "/s", true)
		elif kind == "inserter":
			if stats.has("rot"):
				_row(panel, "Rotation speed:", String.num(float(stats["rot"]), 1) + "°/s", true)
		elif kind in ["loader", "loader-1x1"]:
			if stats.has("belt"):
				_row(panel, "Speed:", String.num(float(stats["belt"]), 2) + " items/s")
		else:
			var speed := float(stats.get("craft", 0)) * maxf(0.2, 1.0 + bonus / 1000.0)
			if info.has("cs"):
				speed = int(info["cs"]) / 1000.0
			if speed > 0:
				_row(panel, "Crafting speed:", String.num(speed, 3) + _bonus(panel, bonus), true)
	if options.rates:
		_rates(panel, info.get("io", {}))
	if kind == "beacon":
		if info.has("de"):
			_row(panel, "Distribution effectivity:", panel.effect_text(int(info["de"])).trim_prefix("+"))
		if info.has("n"):
			_row(panel, "Machines affected:", panel.thousands(int(info["n"])))
		_modules(panel, info)
		if not eff.is_empty():
			for pair in [["sp", "Speed"], ["pr", "Productivity"], ["co", "Consumption"], ["po", "Pollution"], ["q", "Quality"]]:
				if eff.has(pair[0]):
					_row(panel, pair[1] + ":", panel.effect_text(int(eff[pair[0]])))
	else:
		_modifiers(panel, stats, info, eff, options)
		if int(info.get("b", 0)) > 0:
			_row(panel, "Beacons:", str(int(info["b"])))
		_modules(panel, info)
	if kind in TURRET_TYPES:
		if stats.has("range"):
			_row(panel, "Range:", InfoText.num(float(stats["range"])))
		if stats.get("tur") is Dictionary:
			for line in InfoText.turret_lines(stats["tur"]):
				if line is Array and not line.is_empty():
					var s := str(line[0]).strip_edges()
					var colon := s.find(":")
					if colon > 0:
						_row(panel, s.substr(0, colon + 1), s.substr(colon + 1).strip_edges())
					else:
						_row(panel, s)
	var temp_arr: Array = info.get("temp", []) if info.get("temp") is Array else []
	if temp_arr.size() >= 2:
		var t_cur := int(temp_arr[0])
		var t_max := int(temp_arr[1])
		_row(panel, "Temperature:", "%d / %d °C" % [t_cur, t_max] if t_max > 0 else "%d °C" % t_cur)
	elif rec != null and rec.unit > 0 and panel.player != null and panel.player.get_parent() != null:
		var fp = panel.player.get_parent().get_node_or_null("FluidsPower")
		if fp != null:
			var h: Variant = fp.get("heat")
			if h is Dictionary and (h as Dictionary).has(rec.unit):
				_row(panel, "Temperature:", "%d °C" % int((h as Dictionary)[rec.unit]))
	if info.get("ln") is Dictionary:
		var ln: Dictionary = info["ln"]
		var nid := int(ln.get("id", 0))
		if nid == 0:
			_row(panel, "Logistic network:", "None")
		else:
			var nname := str(ln.get("name", ""))
			_row(panel, "Logistic network:", RichText.plain(nname) if nname != "" else "#%d" % nid)
		if ln.get("log") is Array and (ln["log"] as Array).size() >= 2:
			var lr: Array = ln["log"]
			_row(panel, "Logistic robots:", "%d / %d" % [int(lr[0]), int(lr[1])])
		if ln.get("con") is Array and (ln["con"] as Array).size() >= 2:
			var cr: Array = ln["con"]
			_row(panel, "Construction robots:", "%d / %d" % [int(cr[0]), int(cr[1])])
		if ln.get("ch") is Array and (ln["ch"] as Array).size() >= 2:
			var ch: Array = ln["ch"]
			if int(ch[0]) > 0 or int(ch[1]) > 0:
				_row(panel, "Charging:", "%d (%d waiting)" % [int(ch[0]), int(ch[1])])
	if options.finished:
		if info.has("finished"):
			_row(panel, "Products finished:", panel.thousands(int(info["finished"])))
		if info.has("kills"):
			_row(panel, "Kills:", panel.thousands(int(info["kills"])))
	if options.contents:
		_contents(panel, info)
	if options.last and info.get("last", "") != "":
		_row(panel, "Last user:", str(info["last"]))
	var maximum := roundi(float(info.get("maxhp", stats.get("hp", 0))))
	if options.health and maximum > 0:
		var current := int(info.get("hp", roundi(health * maximum)))
		_row(panel, "Health:", "%d/%d" % [current, maximum], true)
	if not options.electricity:
		return
	var pw: Dictionary = info.get("pw", {}) if info.get("pw") is Dictionary else {}
	var is_producer: bool = kind in PRODUCER_TYPES or pw.has("max") or pw.has("out")
	var is_storage := pw.has("b") and float(pw["b"]) > 0.0
	if is_storage:
		_electricity_storage(panel, pw)
	elif is_producer:
		_electricity_producer(panel, stats, pw)
	elif info.has("el") or stats.get("etype") == "electric":
		_electricity(panel, stats, info.get("el", {}), int(eff.get("co", 0)))
	if info.has("bn"):
		panel._bar_lines({"bn": info["bn"]})
