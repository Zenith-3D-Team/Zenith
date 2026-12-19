extends HBoxContainer
## Presentation only. Renders the concise visual card descriptor built by `tooltip_cards.gd`.
## Keeps all controls pooled across hovers and inventory updates (`craft_builds` stays stable).

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const Production := preload("res://scripts/ui/factorio/production_panels.gd")
const SmoothBar := preload("res://scripts/ui/factorio/smooth_bar.gd")
const CountedIcon := preload("counted_icon.gd")
const Cards := preload("tooltip_cards.gd")

const COLORS := {
	"working": Production.PRODUCTION_GREEN, "idle": Color8(246, 201, 53),
	"power": Production.HEAT_RED, "full": Color8(246, 132, 31),
}

var options: Dictionary
var _outputs: GridContainer
var _divider: ColorRect
var _body: VBoxContainer
var _inputs: HBoxContainer
var _speed_row: HBoxContainer
var _speed_icon: TextureRect
var _speed_icon_name := ""
var _left_pool: Array[CountedIcon] = []
var _right_pool: Array[CountedIcon] = []
var _chip_pool: Array[Label] = []
var _stored: Array[CountedIcon] = []
var _amounts: Array[CountedIcon] = []
var _speed: Label
var _clock: TextureRect
var _time: Label
var _progress: ProgressBar
var _percent: Label
var _bar := SmoothBar.new(true, 2500)
var _info: Dictionary
var _shape: Array
var _scale := 0
var _width := 0
var _state := ""
var _last_percent := -1
var _last_right_text := ""
var _bar_is_cycle := false
var _bar_static_frac := 0.0
var _bar_has_percent := true
var _bar_right_text := ""
var _bar_color := Production.PRODUCTION_GREEN
var _bar_text_color := Color.WHITE
var _scaffold_ready := false
var _accum_unit := 0
var _accum_e := 0.0
var _accum_ms := 0
var _accum_w := 0.0
var _last_ctx_sig := ""
var craft_builds := 0


static func _spacing(box: BoxContainer, gap: int) -> void:
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", Kit.px(gap))


static func _grid(gap: int) -> GridContainer:
	var grid := GridContainer.new()
	grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	grid.add_theme_constant_override("h_separation", Kit.px(gap))
	grid.add_theme_constant_override("v_separation", Kit.px(2))
	grid.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return grid


static func _number(id: String, size := 16) -> Label:
	var label := Kit.label("")
	label.name = id
	label.add_theme_font_override("font", Kit.font("bold"))
	label.add_theme_font_size_override("font_size", Kit.px(size))
	label.add_theme_color_override("font_color", Kit.WHITE)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return label


func _speed_readout() -> void:
	_speed_row = HBoxContainer.new()
	_spacing(_speed_row, 3)
	_speed_row.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_inputs.add_child(_speed_row)
	_speed_icon = Production.icon(null, 20)
	_speed_icon.name = "SpeedIcon"
	_speed_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_speed_icon_name = "signal-speed"
	Kit.icon_into(_speed_icon, _speed_icon_name)
	_speed_row.add_child(_speed_icon)
	_speed = _number("CraftSpeed")
	_speed_row.add_child(_speed)


func _metrics(body: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	_spacing(row, 6)
	body.add_child(row)
	_progress = Production.text_bar(Production.PRODUCTION_GREEN, 0.0, "", 20)
	_progress.name = "CraftProgress"
	_progress.custom_minimum_size.x = Kit.px(105)
	row.add_child(_progress)
	var timer := HBoxContainer.new()
	_spacing(timer, 3)
	timer.alignment = BoxContainer.ALIGNMENT_CENTER
	_progress.add_child(timer)
	timer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	timer.grow_vertical = Control.GROW_DIRECTION_BOTH
	var clock_tex := GuiAssets.core_sprite("clock-icon.png")
	_clock = Production.icon(clock_tex, 14)
	_clock.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_clock.visible = clock_tex != null
	timer.add_child(_clock)
	_time = _number("CraftTime", 14)
	_time.add_theme_constant_override("outline_size", Kit.px(4))
	_time.add_theme_color_override("font_outline_color", Color.BLACK)
	timer.add_child(_time)
	_percent = _number("CraftPercent", 15)
	_percent.custom_minimum_size.x = Kit.px(42)
	_percent.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(_percent)


func _ensure_scaffold() -> void:
	var scale_now := Kit.px(100)
	if _scaffold_ready and _scale == scale_now:
		return
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_left_pool.clear()
	_right_pool.clear()
	_chip_pool.clear()
	_stored.clear()
	_amounts.clear()
	_spacing(self, 8)
	_outputs = _grid(4)
	add_child(_outputs)
	_divider = ColorRect.new()
	_divider.color = Color8(102, 100, 98)
	_divider.custom_minimum_size.x = Kit.px(1)
	_divider.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_divider)
	_body = VBoxContainer.new()
	_spacing(_body, 3)
	_body.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	add_child(_body)
	_inputs = HBoxContainer.new()
	_spacing(_inputs, 5)
	_inputs.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_body.add_child(_inputs)
	_speed_readout()
	_metrics(_body)
	_scaffold_ready = true
	_scale = scale_now
	_state = ""
	_last_percent = -1
	_last_right_text = ""
	_bar_color = Color(-1, -1, -1)
	craft_builds += 1


func _update_accum_rate(info: Dictionary, kind: String) -> float:
	if kind != "accumulator":
		return 0.0
	var unit := int(info.get("u", 0))
	var pw: Dictionary = info.get("pw", {}) if info.get("pw") is Dictionary else {}
	var cur_e := float(pw.get("e", 0.0))
	var now := Time.get_ticks_msec()
	if unit != _accum_unit:
		_accum_unit = unit
		_accum_e = cur_e
		_accum_ms = now
		_accum_w = 0.0
		return 0.0
	var dt := (now - _accum_ms) / 1000.0
	if dt >= 0.4:
		_accum_w = (cur_e - _accum_e) / dt
		_accum_e = cur_e
		_accum_ms = now
	return _accum_w


func _apply_left(entries: Array) -> void:
	_outputs.columns = clampi(entries.size(), 1, 3)
	var left_px := 48 if entries.size() <= 1 else 40
	while _left_pool.size() < entries.size():
		var idx := _left_pool.size()
		var product := CountedIcon.new("", "", left_px, "", 17)
		product.icon.name = "CraftOutput%d" % idx
		product.count.name = "Stored%d" % idx
		_outputs.add_child(product)
		_left_pool.append(product)
	_stored.clear()
	for i in _left_pool.size():
		var product: CountedIcon = _left_pool[i]
		if i < entries.size():
			var e: Dictionary = entries[i]
			product.set_icon_size(left_px)
			if e.has("swatch"):
				product.set_swatch(e["swatch"], str(e.get("name", "")))
			elif e.has("tex") and e["tex"] != null:
				product.set_texture(e["tex"], str(e.get("name", "")), str(e.get("quality", "")))
			else:
				product.set_item(str(e.get("name", "")), str(e.get("quality", "")))
			product.set_amount(str(e.get("badge", "")) if options.output_counts else "")
			product.visible = true
			_stored.append(product)
		else:
			product.visible = false


func _apply_right(entries: Array, metric_icon: String, metric_text: String) -> void:
	var icon_idx := 0
	var chip_idx := 0
	var order: Array[Control] = []
	_amounts.clear()
	for e in entries:
		if not (e is Dictionary):
			continue
		var ed: Dictionary = e
		if str(ed.get("type", "icon")) == "chip":
			while _chip_pool.size() <= chip_idx:
				var chip := _number("Chip%d" % _chip_pool.size(), 15)
				chip.add_theme_constant_override("outline_size", Kit.px(3))
				chip.add_theme_color_override("font_outline_color", Color.BLACK)
				_inputs.add_child(chip)
				_chip_pool.append(chip)
			var lbl: Label = _chip_pool[chip_idx]
			var txt := str(ed.get("text", ""))
			if lbl.text != txt:
				lbl.text = txt
			var col: Color = ed.get("color", Color.WHITE)
			lbl.add_theme_color_override("font_color", col)
			lbl.visible = options.inputs and txt != ""
			if lbl.visible:
				order.append(lbl)
			chip_idx += 1
		else:
			while _right_pool.size() <= icon_idx:
				var slot := CountedIcon.new("", "", 32, "", 14)
				slot.icon.name = "Ingredient%d" % _right_pool.size()
				slot.count.name = "Amount%d" % _right_pool.size()
				_inputs.add_child(slot)
				_right_pool.append(slot)
			var ing: CountedIcon = _right_pool[icon_idx]
			if ed.has("swatch"):
				ing.set_swatch(ed["swatch"], str(ed.get("name", "")))
			elif ed.has("tex") and ed["tex"] != null:
				ing.set_texture(ed["tex"], str(ed.get("name", "")), str(ed.get("quality", "")))
			else:
				ing.set_item(str(ed.get("name", "")), str(ed.get("quality", "")))
			ing.set_amount(str(ed.get("badge", "")) if (options.inputs and options.input_counts) else "")
			ing.visible = options.inputs
			if ing.visible:
				order.append(ing)
				_amounts.append(ing)
			icon_idx += 1
	for i in range(icon_idx, _right_pool.size()):
		_right_pool[i].visible = false
	for i in range(chip_idx, _chip_pool.size()):
		_chip_pool[i].visible = false
	var show_metric: bool = bool(options.speed) and metric_text != ""
	if show_metric:
		if metric_icon != "" and metric_icon != _speed_icon_name:
			_speed_icon_name = metric_icon
			Kit.icon_into(_speed_icon, metric_icon)
		_speed_icon.visible = metric_icon != ""
		if _speed.text != metric_text:
			_speed.text = metric_text
	elif _speed.text != "":
		_speed.text = ""
	_speed_row.visible = show_metric
	for i in order.size():
		if order[i].get_index() != i:
			_inputs.move_child(order[i], i)
	if _speed_row.get_index() != _inputs.get_child_count() - 1:
		_inputs.move_child(_speed_row, _inputs.get_child_count() - 1)
	_inputs.visible = _speed_row.visible or not order.is_empty()


func _fit(width: int) -> void:
	_width = width
	var bar_w := Kit.px(105)
	if _time.get_parent().visible:
		var extra := Kit.px(24) if (_clock != null and _clock.visible) else Kit.px(18)
		bar_w = clampi(CountedIcon.text_width(_time.text, Kit.px(14)) + extra, Kit.px(105), Kit.px(220))
	_progress.custom_minimum_size.x = bar_w
	if _percent.visible:
		var rt_w := CountedIcon.text_width(_percent.text, Kit.px(15))
		_percent.custom_minimum_size.x = maxi(Kit.px(42), rt_w + Kit.px(4))


func present(info: Dictionary, state: String, width: int, delta: float, kind := "", proto_name := "", stats: Dictionary = {}, heat: Variant = null, ctx: Dictionary = {}) -> bool:
	var frows: Array = ctx.get("fluid_rows", []) if ctx.get("fluid_rows") is Array else []
	var f0_sig := ""
	if not frows.is_empty() and frows[0] is Dictionary:
		var f0: Dictionary = frows[0]
		f0_sig = "%s:%d:%d" % [str(f0.get("fluid", "")), int(f0.get("amount", 0)), int(f0.get("temp", 15))]
	var tr: Dictionary = ctx.get("train", {}) if ctx.get("train") is Dictionary else {}
	var tr_sig := "%s:%s:%s" % [str(tr.get("state", "")), str(tr.get("dest", "")), str(roundi(float(tr.get("speed", 0.0)) * 216.0))] if not tr.is_empty() else ""
	var extra_sig := int((ctx.get("extra", {}) as Dictionary).hash()) if ctx.get("extra") is Dictionary else 0
	var ctx_sig := "%s|%s|%s|%s|%s|%s|%s|%s|%s|%d" % [
		kind, proto_name,
		str(ctx.get("working", "")),
		str(ctx.get("research", "")),
		str(roundi(float(ctx.get("research_progress", 0.0)) * 100.0)),
		str(ctx.get("lamp_color", "")),
		str(heat), f0_sig, tr_sig, extra_sig,
	]
	if ctx.has("health"):
		ctx_sig += "|h%d" % roundi(float(ctx["health"]) * 100.0)
	var changed := not is_same(info, _info) or _scale != Kit.px(100) or state != _state or ctx_sig != _last_ctx_sig
	if changed:
		_ensure_scaffold()
		var prev_u := int(_info.get("u", 0))
		_info = info
		_state = state
		_last_ctx_sig = ctx_sig
		var card_ctx := ctx
		if kind == "accumulator":
			card_ctx = ctx.duplicate()
			card_ctx["accum_w"] = _update_accum_rate(info, kind)
		var card := Cards.build(info, state, kind, proto_name, stats, heat, card_ctx, options)
		var left: Array = card["left"]
		var right: Array = card["right"]
		var metric_icon := str(card.get("metric_icon", ""))
		var metric_text := str(card.get("metric_text", ""))
		var bar_d: Dictionary = card["bar"]
		if int(info.get("u", 0)) != prev_u:
			_bar.reset()
		_apply_left(left)
		_apply_right(right, metric_icon, metric_text)
		_bar_is_cycle = bool(bar_d.get("cycle", false))
		_bar_has_percent = bool(bar_d.get("percent", false))
		_bar_right_text = str(bar_d.get("right_text", ""))
		_bar_static_frac = float(bar_d.get("frac", 0.0))
		if _clock != null:
			_clock.visible = bool(bar_d.get("clock", false)) and _clock.texture != null
		var next_lbl := str(bar_d.get("label", ""))
		if _time.text != next_lbl:
			_time.text = next_lbl
		var color: Color = bar_d.get("color", Production.PRODUCTION_GREEN)
		if color != _bar_color:
			_bar_color = color
			_progress.add_theme_stylebox_override("fill", Kit.bar_style(color))
		var tcol: Color = Color.WHITE if (state == "working" or color == Production.PRODUCTION_GREEN or color == Production.HEAT_RED or color == Production.BURNING_RED or color == Cards.BLUE) else color
		if tcol != _bar_text_color:
			_bar_text_color = tcol
			_percent.add_theme_color_override("font_color", tcol)
		_progress.visible = options.progress
		_time.get_parent().visible = options.time and next_lbl != ""
		_percent.visible = options.percent and (_bar_has_percent or _bar_right_text != "")
		_progress.get_parent().visible = options.progress or _percent.visible
		_body.visible = _inputs.visible or _progress.get_parent().visible
		_divider.visible = _body.visible
		if _bar_is_cycle and info.has("pr") and int(info.get("ms", 0)) > 0:
			var rate := int(info["ps"]) / 1000.0 if (kind == "lab" and info.has("ps")) else (1000.0 / int(info["ms"]))
			_bar.report(int(info["pr"]) / 1000.0, rate, state == "working")
		_last_percent = -1
		_last_right_text = ""
	if changed or _width != width:
		_fit(width)
		changed = true
	var value := _bar_static_frac
	if _bar_is_cycle and info.has("pr"):
		value = _bar.advance(delta) if state == "working" else (int(info["pr"]) / 1000.0)
	_progress.value = clampf(value, 0.0, 1.0) * 1000.0
	if _bar_right_text != "":
		if _last_right_text != _bar_right_text:
			_last_right_text = _bar_right_text
			_percent.text = _bar_right_text
	elif _bar_has_percent:
		var pct := floori(clampf(value, 0.0, 1.0) * 100.0) if _bar_is_cycle else roundi(clampf(value, 0.0, 1.0) * 100.0)
		if pct != _last_percent:
			_last_percent = pct
			_percent.text = "%d%%" % pct
	return changed
