extends Control
## Debug-only HUD. The page is part of the existing debug window. The live inspector
## stays on its canvas after closing the window, without grabbing input over the world.
const Trace := preload("res://scripts/debug/belt_logic_trace.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const Menus := preload("res://scripts/menu/menu_kit.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Ground := preload("res://scripts/world/ground_height.gd")
const Switches := preload("res://scripts/switches.gd")
const Adapter := preload("res://scripts/world/belt_v2_adapter.gd")
const Lines := preload("res://scripts/world/belt_lines_draw.gd")
const GPU := preload("res://scripts/world/belt_lines_v2_gpu.gd")
const Lanes := preload("res://scripts/world/belt_lanes.gd")
const Items := preload("res://scripts/world/belt_items.gd")
const PER_PAGE := 14
const LOG_ROWS := 7
const LIVE := ["sink_first", "sink_first_held", "stand_early", "quiet_redo", "stand_hold",
	"put_backdate", "drain_tier", "shift_run", "predict_takes", "pick_now", "drop_now", "edge_flow", "open_hold",
	"det_split", "split_state_recon", "split_backpressure", "split_equiv", "split_adaptive_verify",
	"split_local_correct", "split_diag", "fullread_ask_suppress"]
const CLIENT_DEFAULTS := {
	"det_split": true,
	"split_state_recon": true,
	"split_backpressure": true,
	"split_equiv": true,
	"split_adaptive_verify": true,
	"split_local_correct": true,
	"split_diag": false,
	"fullread_ask_suppress": true,
}
const CLIENT_CLI := {
	"det_split": "--belt-v2-det-split",
	"split_state_recon": "--belt-v2-split-state-recon",
	"split_backpressure": "--belt-v2-split-backpressure",
	"split_equiv": "--belt-v2-split-equiv",
	"split_adaptive_verify": "--belt-v2-split-adaptive-verify",
	"split_local_correct": "--belt-v2-split-local-correct",
	"split_diag": "--belt-v2-split-diag",
	"fullread_ask_suppress": "--belt-v2-fullread-ask-suppress",
}
const FRIENDLY_NAMES := {
	"pflow": "Packed splitter flow",
	"pflow_verify": "Flow verification interval",
	"det_split": "Deterministic splitters",
	"split_state_recon": "Splitter state reconstruction",
	"split_backpressure": "Splitter backpressure",
	"split_equiv": "Splitter visual equivalence",
	"split_adaptive_verify": "Splitter adaptive verify",
	"split_local_correct": "Splitter local correction",
	"split_diag": "Splitter diagnostics mode",
	"fullread_ask_suppress": "Full-read ask suppression",
	"det_adaptive_verify": "Bridge adaptive splitter verify",
	"det_backpressure": "Bridge splitter backpressure",
	"det_equiv_flow": "Bridge visually equiv flow",
	"det_fullread_opt": "Full-read elimination",
	"det_graduated_verify": "Graduated verification (L0-L5)",
	"det_dedup_reads": "Read dedup & anti-cascade",
	"det_watched_opt": "Watched & edge read opt",
	"det_tail_opt": "Tail & group read opt",
	"det_ins_opt": "Inserter & asked opt",
	"det_audit_cap": "Deterministic audit cap",
}
const FR_TRIGGERS := ["run", "watched", "tail", "ins", "asked", "settle", "settled",
	"edge", "cert", "group_read", "reload", "load", "meta", "hrun", "split_wake"]
const ALIASES := {"drill_spot_learn":"drill_spot", "drill_fix_place":"drill_fix"}
const MINT := Color("7ce4ba")
const GOLD := Color("ffcc73")
const MUTED := Color("b5bfcd")
const BG := Color("15191ff2")
const INK := Color("0c1017")
const SLOW := 1.0 / 60.0
var menu
var page: VBoxContainer
var history := Trace.new()
var active := false
var flags := {}
var perf := {}
var _sent := {}
var _client_live: Dictionary = {}
var _view: Button
var _slow: Button
var _speed_hud: Button
var _status: Label
var _search: LineEdit
var _tabs: Array[Button] = []
var _grid: GridContainer
var _only: CheckBox
var _count: Label
var _section := 0
var _index := 0
var _master_det_btn: Button
var _phase9_btns: Dictionary = {}
var _phase10_btns: Dictionary = {}
var _hud: PanelContainer
var _heading: Label
var _mode_btn: Button
var _diag_mode := false
var _summary: Label
var _hold: Button
var _record: Button
var _review: Button
var _capture_status: Label
var _legend_title: Label
var _legend_all_box: GridContainer
var _legend_split_box: GridContainer
var _tick_values: Array[Label] = []
var _clip_values: Array[Label] = []
var _split_tick_values: Array[Label] = []
var _split_clip_values: Array[Label] = []
var _fr_toggle_btn: Button
var _fr_expanded := false
var _fr_sep: VSeparator
var _fr_panel: VBoxContainer
var _fr_summary_lbl: Label
var _fr_clear_btn: Button
var _fr_grid: GridContainer
var _fr_rows: Dictionary = {}
var _trigger_iso := ""
var _range: OptionButton
var _filter: OptionButton
var _filter_mode_diag := false
var _log: Array[Button] = []
var _log_page := 0
var _log_pages := 1
var _log_count: Label
var _detail: Label
var _focus: Array = []
var _pin: Button
var _unit := -1
var _tracked: Array = []
var _hover: Array = []
var _rows: Array = []
var _marks: Dictionary = {}
var _last_received := 0
var _request_at := 0
var _renew_at := 0
var _message := ""
var _speed := 1.0
var _prior_speed := 1.0
var _speed_pending := false
var _speed_at := 0
var _dirty := false
var _last_paint := 0
var _last_surface := -1
const DISTANCES := [-1, 0, 64, 96, 128, 192, 256, 320]
var _distance: OptionButton
var _radius_info: Label

func _choose_distance(index: int) -> void:
	var lanes: Lanes = menu.main.get("belt_lanes") if is_instance_valid(menu) and is_instance_valid(menu.main) else null
	if lanes == null:
		_distance_status()
		return
	lanes.debug_radius = DISTANCES[index]
	lanes.view_target = -1
	lanes._view_low_for = 0.0
	if menu.main.has_method("_apply_belt_distances"):
		menu.main.call("_apply_belt_distances")
	_distance_status()

func _distance_status() -> void:
	var lanes: Lanes = menu.main.get("belt_lanes") if is_instance_valid(menu.main) else null
	_distance.disabled = lanes == null
	if lanes == null:
		_radius_info.text = "Join a game to adjust"
		return
	var idx := DISTANCES.find(lanes.debug_radius)
	if idx != _distance.selected:
		_distance.select(idx)
	var sim := lanes.sim_radius()
	_radius_info.text = "Draw %d   /   Sim %d tiles" % [lanes.draw_window(), sim if sim > 0 else lanes.near]


func _line(parent: Node, spacing := 6) -> HBoxContainer:
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", Kit.px(spacing))
	parent.add_child(line)
	return line

func _label(parent: Node, text: String, tint := MUTED, bold := false) -> Label:
	var l := Kit.label(text)
	l.add_theme_color_override("font_color", tint)
	if bold:
		l.add_theme_font_override("font", Kit.font("bold"))
	parent.add_child(l)
	return l

func _button(parent: Node, text: String, width: int, fn: Callable) -> Button:
	var b := Menus.button(text)
	b.custom_minimum_size = Kit.pxv(width, 28)
	b.pressed.connect(fn)
	parent.add_child(b)
	return b

func _pill(parent: Node, text: String, tooltip: String, fn: Callable) -> Button:
	var b := Menus.button(text)
	b.toggle_mode = true
	b.custom_minimum_size = Kit.pxv(78, 24)
	b.tooltip_text = tooltip
	b.pressed.connect(fn)
	parent.add_child(b)
	return b

func _options(parent: Node, values: Array) -> OptionButton:
	var b := OptionButton.new()
	for v in values:
		b.add_item(str(v))
	b.focus_mode = Control.FOCUS_NONE
	parent.add_child(b)
	return b

func _client_flag(key: String) -> bool:
	if _client_live.has(key):
		return bool(_client_live[key])
	var adapter_val: Variant = (Adapter as Script).get(key)
	if adapter_val != null:
		return bool(adapter_val)
	if key == "det_split":
		var eng_wrap: Variant = _engine()
		if eng_wrap != null and eng_wrap.get("eng") != null and eng_wrap.eng.has_method("get_det_split"):
			return bool(eng_wrap.eng.call("get_det_split"))
	var cli_name: String = str(CLIENT_CLI.get(key, ""))
	if cli_name.is_empty():
		return bool(CLIENT_DEFAULTS.get(key, false))
	return Switches.on(cli_name, bool(CLIENT_DEFAULTS.get(key, false)))

func _set_client_live(key: String, on: bool) -> void:
	_client_live[key] = on
	if key == "split_diag":
		_diag_mode = on
	var eng_wrap: Variant = _engine()
	if eng_wrap != null:
		var target_key: String = str(ALIASES.get(key, key))
		var res: String = str(eng_wrap.set_live(target_key, on))
		if res.begins_with("unknown") and eng_wrap.get("eng") != null:
			var setter := "set_" + key
			if eng_wrap.eng.has_method(setter):
				eng_wrap.eng.call(setter, on)

func _read_splitter_diag_all() -> Array:
	var eng_wrap: Variant = _engine()
	if eng_wrap == null:
		return []
	if eng_wrap.has_method("splitter_diag_all"):
		return eng_wrap.call("splitter_diag_all") as Array
	if eng_wrap.get("eng") != null and eng_wrap.eng.has_method("splitter_diag_all"):
		return eng_wrap.eng.call("splitter_diag_all") as Array
	return []

func _toggle_master_det() -> void:
	var next: bool = not _client_flag("det_split")
	_set_client_live("det_split", next)
	_send("/f3d-bs det_split " + ("on" if next else "off"), "change")
	if page.is_visible_in_tree():
		rebuild()
	else:
		_sync()

func _toggle_phase9(key: String) -> void:
	var next: bool = not _client_flag(key)
	_set_client_live(key, next)
	if key == "split_diag" and active:
		_apply_filter_mode()
		_focus = []
		_log_page = 0
		render_tick()
	if page.is_visible_in_tree():
		rebuild()
	else:
		_sync()

func _toggle_phase10(key: String) -> void:
	if flags.get(key) is bool:
		var next: bool = not bool(flags[key])
		_send("/f3d-bs " + key + (" on" if next else " off"), "change")

func setup(host) -> Control:
	menu = host
	name = "BeltLogicViewer"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	page = VBoxContainer.new()
	page.name = "BeltV2Page"
	page.add_theme_constant_override("separation", Kit.px(7))
	var top := _line(page)
	_view = _button(top, "Show lane activity", 167, func(): enable(not active))
	_view.name = "LaneActivity"
	_slow = _button(top, "1/60×  ·  1 tick/s", 161, toggle_speed)
	_slow.name = "SlowTick"
	_slow.tooltip_text = "Changes Factorio speed for everyone. Press again to restore your previous speed."
	_button(top, "Normal 1×", 100, func(): set_speed(1.0))
	_label(top, "Trace")
	_range = _options(top, ["6 tiles", "14 tiles", "28 tiles", "48 tiles"])
	_range.select(1)
	_range.item_selected.connect(func(_i): renew())
	var radius := _line(page, 10)
	_label(radius, "Belt distance", MUTED, true)
	_distance = _options(radius, ["Default", "Auto", "64 tiles", "96 tiles", "128 tiles", "192 tiles", "256 tiles", "320 tiles"])
	_distance.name = "BeltDistance"
	_distance.tooltip_text = "Session only. Auto follows the camera. Default restores launch settings. Full simulation and UPS limits can affect the result."
	_distance.item_selected.connect(_choose_distance)
	_radius_info = _label(radius, "")
	_status = _label(page, "Connect to a V2 game to inspect its lanes.")
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.custom_minimum_size.x = Kit.px(632)
	var legend := GridContainer.new()
	legend.columns = 3
	legend.add_theme_constant_override("h_separation", Kit.px(14))
	page.add_child(legend)
	for i in Trace.GROUPS.size():
		var key := _label(legend, "●  " + Trace.GROUPS[i], Color(Trace.COLORS[i]), true)
		key.custom_minimum_size.x = Kit.px(190)
	page.add_child(HSeparator.new())
	var det_head := _line(page, 8)
	_label(det_head, "Deterministic Splitters & Read Optimization", MINT, true).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_master_det_btn = _button(det_head, "Deterministic Splitters: OFF (Legacy fallback)", 310, _toggle_master_det)
	_master_det_btn.tooltip_text = "Master toggle for deterministic splitter simulation & Phase 10 full-read elimination (updates both client and bridge)."
	var p9_row := HFlowContainer.new()
	p9_row.add_theme_constant_override("h_separation", Kit.px(6))
	p9_row.add_theme_constant_override("v_separation", Kit.px(4))
	page.add_child(p9_row)
	var p9_specs := [
		["det_split", "Prediction", "Client deterministic splitter prediction (--belt-v2-det-split)."],
		["split_state_recon", "State recon", "Infer remaining splitter routing states from observations."],
		["split_backpressure", "Backpressure", "Track downstream space & blocked splitter halves."],
		["split_equiv", "Visually equiv", "Skip redundant checks on visually equivalent routing."],
		["split_adaptive_verify", "Adaptive verify", "Scale splitter verification cadence by confidence level."],
		["split_local_correct", "Local correction", "Correct splitter contradictions locally without full-line rewind."],
		["split_diag", "Splitter diag", "Enable Phase 8 splitter diagnostics overlay & per-side inspector."],
	]
	for spec: Array in p9_specs:
		var k: String = str(spec[0])
		var on_p9 := func(): _toggle_phase9(k)
		_phase9_btns[k] = _pill(p9_row, str(spec[1]), str(spec[2]), on_p9)
	var p10_row := HFlowContainer.new()
	p10_row.add_theme_constant_override("h_separation", Kit.px(6))
	p10_row.add_theme_constant_override("v_separation", Kit.px(4))
	page.add_child(p10_row)
	var p10_specs := [
		["det_fullread_opt", "Full-read opt", "Bridge Phase 10 full-read elimination master switch."],
		["det_graduated_verify", "Graduated L0-L5", "Graduated verification ladder L0-L5 on bridge."],
		["det_dedup_reads", "Dedup & anti-cascade", "Suppress same-tick duplicate full reads & attribution."],
		["det_watched_opt", "Watched/edge opt", "Optimize watched and edge lane full reads."],
		["det_tail_opt", "Tail/run/group opt", "Optimize tail, packed run, and group full reads."],
		["det_ins_opt", "Ins/asked/cert opt", "Optimize inserter, client-asked, and cert full reads."],
	]
	for spec10: Array in p10_specs:
		var bk: String = str(spec10[0])
		var on_p10 := func(): _toggle_phase10(bk)
		_phase10_btns[bk] = _pill(p10_row, str(spec10[1]), str(spec10[2]), on_p10)
	var on_ask_sup := func(): _toggle_phase9("fullread_ask_suppress")
	_phase9_btns["fullread_ask_suppress"] = _pill(p10_row, "Ask suppress", "Suppress redundant client bre asks on known steady lanes.", on_ask_sup)
	page.add_child(HSeparator.new())
	var selectors := _line(page)
	for name_ in ["V2 logic", "Bridge", "Drawing"]:
		var idx := _tabs.size()
		var b := _button(selectors, name_, 110, func(): select_section(idx))
		b.toggle_mode = true
		_tabs.append(b)
	_only = Menus.checkbox("Enabled only", false)
	_only.tooltip_text = "Include enabled switches and selected modes. Hide numbers and disabled switches."
	_only.toggled.connect(func(_on): select_section(_section))
	selectors.add_child(_only)
	_button(selectors, "Refresh", 100, ask_state)
	var find := _line(page)
	_search = Menus.textbox("", "Find a setting or system")
	_search.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_search.text_changed.connect(func(_s): select_section(_section))
	find.add_child(_search)
	_count = _label(find, "")
	_button(find, "‹", 34, func(): turn(-1))
	_button(find, "›", 34, func(): turn(1))
	_grid = GridContainer.new()
	_grid.columns = 2
	_grid.add_theme_constant_override("h_separation", Kit.px(10))
	_grid.add_theme_constant_override("v_separation", Kit.px(3))
	page.add_child(_grid)
	var note := _label(page, "Buttons change live settings. Plain values are read-only. Bridge switches affect all clients.")
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.custom_minimum_size.x = Kit.px(640)
	page.visibility_changed.connect(_visibility)
	if menu.model != null:
		menu.model.command_reply.connect(reply)
	Bridge.connection_lost.connect(_disconnect)
	Bridge.connection_resumed.connect(_on_resumed)
	Bridge.welcomed.connect(_welcome)
	_build_hud()
	set_process(false)
	return page

func _items():
	return menu.main.get("belt_items") if is_instance_valid(menu.main) else null

func _engine():
	var items = _items()
	return items.get("_v2") if is_instance_valid(items) else null

func _visibility() -> void:
	if not is_inside_tree():
		return
	menu_changed()
	if page.is_visible_in_tree():
		ask_state()


func menu_changed() -> void:
	_hud.visible = active and not menu.is_open()
	set_process(active or page.is_visible_in_tree())

func _properties(source: Object, out: Dictionary, prefix := "") -> void:
	for prop: Dictionary in source.get_property_list():
		var key := str(prop.name)
		if (int(prop.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE) == 0 or key.begins_with("_"):
			continue
		if key in ["sampler_path", "hash_log_path", "sink_trace", "last_drawn", "presented_tick", "truth_tick"]:
			continue
		if int(prop.type) in [TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING]:
			out[prefix + key] = source.get(key)

func settings(section: int) -> Dictionary:
	var out := {}
	match section:
		0:
			_properties(Adapter, out)
			_properties(Items, out, "items.")
			for key in ["sampler_path", "hash_log_path", "sink_trace"]:
				out[key] = not str((Adapter as Script).get(key)).is_empty()
			for key: String in LIVE:
				if not out.has(key):
					out[key] = _client_flag(key)
		1:
			out = flags.duplicate()
			for key in perf:
				out["perf." + str(key)] = perf[key]
		2:
			var items = _items()
			var draw = items.get("_v2_draw") if is_instance_valid(items) else null
			if is_instance_valid(draw):
				_properties(draw, out)
			_properties(Lines, out)
			_properties(GPU, out)
			_properties(Lanes, out, "lanes.")
	return out

func select_section(idx: int) -> void:
	_section = idx
	_index = 0
	rebuild()

func turn(delta: int) -> void:
	_index = maxi(0, _index + delta * PER_PAGE)
	rebuild()

func rebuild() -> void:
	var all := settings(_section)
	var names := all.keys()
	names.sort()
	var query := _search.text.strip_edges().to_lower().replace(" ", "_")
	var shown := []
	var enabled := 0
	for k: String in names:
		var value = all[k]
		if (value is bool and value) or (value is String and value == "on"):
			enabled += 1
		if _only.button_pressed and not ((value is bool and value) or (value is String and value not in ["", "off", "none"])):
			continue
		if query.is_empty() or k.contains(query) or str(value).to_lower() == query:
			shown.append(k)
	_index = mini(_index, maxi(0, floori((shown.size()-1.0)/PER_PAGE) * PER_PAGE))
	var end := mini(shown.size(), _index + PER_PAGE)
	_count.text = "%d on   ·   %d–%d of %d" % [enabled, _index+1 if end else 0, end, shown.size()]
	for i in _tabs.size():
		_tabs[i].set_pressed_no_signal(i == _section)
	for c in _grid.get_children():
		_grid.remove_child(c)
		c.queue_free()
	for i in range(_index, end):
		var key: String = shown[i]
		var value = all[key]
		var tint := (MINT if value else MUTED) if value is bool else (MINT if str(value) == "on" else GOLD)
		var word := ("ON" if value else "OFF") if value is bool else str(value)
		var cell := _line(_grid, 4)
		cell.custom_minimum_size = Kit.pxv(320, 28)
		var title: String = str(FRIENDLY_NAMES.get(key, key.replace(".", "  /  ").capitalize()))
		var label := _label(cell, title, Color("e6e9ee"))
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		label.mouse_filter = Control.MOUSE_FILTER_PASS
		label.tooltip_text = key + "  =  " + word
		var editable := value is bool and ((_section == 0 and (key in LIVE or ALIASES.has(key)) and _engine() != null and _engine().eng != null) or (_section == 1 and not key.contains(".")))
		if _section == 1 and key == "pflow" and word in ["off","shadow","on"]:
			var choice := _options(cell, ["off", "shadow", "on"])
			choice.select(["off","shadow","on"].find(word))
			choice.tooltip_text = "Packed splitter prediction. Shadow compares predictions without skipping reads. Changes all clients."
			choice.item_selected.connect(func(idx): _send("/f3d-bs pflow " + ["off", "shadow", "on"][idx], "change"))
		elif editable:
			var flip := _button(cell, word, 69, func(): change(key, not bool(value)))
			flip.add_theme_color_override("font_color", tint)
			flip.tooltip_text = ("Change bridge setting for all clients · " if _section == 1 else "Change client setting · ") + key
		else:
			var tag := _label(cell, word, tint, true)
			tag.custom_minimum_size.x = Kit.px(69)
			tag.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	if shown.is_empty():
		_label(_grid, "Waiting for bridge settings" if _section == 1 and flags.is_empty() else "No matching settings")
	_sync()

func change(key: String, value: bool) -> void:
	if _section == 1:
		if flags.get(key) is bool:
			_send("/f3d-bs " + key + (" on" if value else " off"), "change")
	elif _section == 0 and _engine() != null and (key in LIVE or ALIASES.has(key)):
		_set_client_live(key, value)
		rebuild()

func _send(text: String, purpose: String) -> void:
	if not Settings.dev_tools() or not Bridge.world_ready or menu.model == null or menu._paused_here:
		return
	_sent[menu.model.command(text)] = purpose
	while _sent.size() > 16:
		_sent.erase(_sent.keys()[0])

func ask_state(refresh_page := true) -> void:
	_request_at = Time.get_ticks_msec()
	if Bridge.world_ready:
		_send("/f3d-bs viewer state", "state")
	if refresh_page:
		rebuild()

func reply(id: int, msg: Dictionary) -> void:
	if not _sent.has(id):
		return
	var purpose: String = _sent[id]
	_sent.erase(id)
	var lines = msg.get("l", [])
	var line := str(lines[0]) if lines is Array and not lines.is_empty() else ""
	if int(msg.get("na",0)) == 1 or int(msg.get("ok",1)) == 0 or line.begins_with("Error:"):
		_message = "Administrator access required." if msg.has("na") else "Viewer unavailable on this bridge."
		flags.clear()
		perf.clear()
		if active:
			enable(false)
	elif purpose == "state":
		var data = JSON.parse_string(line) if line.begins_with("{") else null
		if data is Dictionary and data.get("flags") is Dictionary:
			flags = data.flags
			perf = data.get("perf", {}) if data.get("perf") is Dictionary else {}
			_speed = float(data.speed)
			_message = ""
			for spec: Array in menu.BS_VERIFY:
				var k: String = spec[0]
				if flags.get(k) is bool:
					var box := menu.find_child("Sim_bs_" + str(k), true, false) as CheckBox
					if box != null:
						box.set_pressed_no_signal(flags[k])
			for key in ["grp_sum", "cert_reads"]:
				var box := menu.find_child("Sim_" + key, true, false) as CheckBox
				if box != null:
					box.set_pressed_no_signal(bool(flags.get(key,false)) and (key != "grp_sum" or (flags.get("grp", false) and flags.get("grp_read", false))))
		else:
			flags.clear()
			perf.clear()
			_message = "Update the bridge to read its live switches."
	elif purpose == "change":
		ask_state()
	elif purpose == "trace" and line != "viewer on":
		_message = "This bridge does not support lane activity."
		enable(false)
	if page.is_visible_in_tree():
		rebuild()

func _welcome(_msg: Dictionary) -> void:
	_disconnect()
	if page.is_visible_in_tree():
		ask_state()

func _on_resumed() -> void:
	if page.is_visible_in_tree():
		ask_state()

func _disconnect() -> void:
	_sent.clear()
	flags.clear()
	perf.clear()
	_message = ""
	_speed_pending = false
	_speed = 1.0
	_prior_speed = 1.0
	_stop()
	if page.is_visible_in_tree():
		rebuild()

func set_speed(v: float) -> void:
	if menu._paused_here or not Bridge.world_ready:
		return
	if v == SLOW and not slow():
		_prior_speed = _speed
	_speed_pending = true
	_speed_at = Time.get_ticks_msec()
	menu._ask("/f3d-debug speed " + ("1/60" if v == SLOW else String.num(v, 9).trim_suffix(".0")), "speed")
	_sync()

func speed_reply(value: float) -> void:
	_speed = value
	_speed_pending = false
	_sync()

func slow() -> bool:
	return absf(_speed - SLOW) < 0.00001

func toggle_speed() -> void:
	set_speed(_prior_speed if slow() else SLOW)

func _sync() -> void:
	if not is_instance_valid(_speed_hud):
		return
	var allowed: bool = Settings.dev_tools() and Bridge.world_ready and not menu._paused_here
	var v2 := _engine() != null
	var has_eng: bool = v2 and _engine().get("eng") != null
	_view.disabled = not active and (not allowed or not v2 or flags.is_empty())
	_view.text = "Hide lane activity" if active else "Show lane activity"
	var txt := "Restore %s×" % String.num(_prior_speed, 3) if slow() else "1/60×  ·  1 tick/s"
	for btn in [_speed_hud, _slow]:
		btn.text = txt
		btn.disabled = not allowed or _speed_pending
	if is_instance_valid(_master_det_btn):
		var det_on: bool = _client_flag("det_split")
		var br_det: Variant = flags.get("det_split", null)
		var det_label: String = "Deterministic Splitters: ON" if det_on else "Deterministic Splitters: OFF (Legacy fallback)"
		if br_det is bool and bool(br_det) != det_on:
			det_label += "  [Bridge: %s]" % ("ON" if bool(br_det) else "OFF")
		_master_det_btn.text = det_label
		_master_det_btn.add_theme_color_override("font_color", MINT if det_on else GOLD)
		_master_det_btn.disabled = not has_eng
	for k: String in _phase9_btns:
		var btn9: Button = _phase9_btns[k] as Button
		var on9: bool = _client_flag(k)
		btn9.set_pressed_no_signal(on9)
		btn9.add_theme_color_override("font_color", MINT if on9 else MUTED)
		btn9.disabled = not has_eng
	for bk: String in _phase10_btns:
		var btn10: Button = _phase10_btns[bk] as Button
		var has_b: bool = flags.get(bk) is bool
		var on10: bool = bool(flags.get(bk, false))
		btn10.set_pressed_no_signal(on10)
		btn10.add_theme_color_override("font_color", MINT if on10 else MUTED)
		btn10.disabled = not allowed or not has_b
	if is_instance_valid(_mode_btn):
		_mode_btn.text = "Mode: Splitter diag" if _diag_mode else "Mode: All belts"
		_mode_btn.add_theme_color_override("font_color", GOLD if _diag_mode else MINT)
	if not _message.is_empty():
		_status.text = _message
	elif not v2 or not Bridge.world_ready:
		_status.text = "No V2 connection. Client settings below reflect the local configuration."
	elif menu._paused_here:
		_status.text = "Resume the game to change speed and receive checks."
	else:
		_status.text = ("V2 connected  ·  %s  ·  " % ("1 tick/s" if slow() else String.num(_speed, 3) + "×")) + ("Close Debug to inspect lanes. Hover a lane for its checks." if active else "Show lane activity to trace the belts around your camera.")

func renew() -> void:
	if not active:
		return
	_renew_at = Time.get_ticks_msec()
	_send("/f3d-bs viewer on %d" % [6,14,28,48][_range.selected], "trace")

func enable(on: bool) -> void:
	if on == active:
		return
	if on:
		if _engine() == null or not Bridge.world_ready or not Settings.dev_tools():
			return
		active = true
		_last_received = Time.get_ticks_msec()
		Bridge.message_received.connect(_packet)
		set_process(true)
		renew()
		menu.open(false)
		_hud.visible = true
		_dirty = true
	else:
		_send("/f3d-bs viewer off", "off")
		_stop()
	_sync()

func _stop() -> void:
	active = false
	if Bridge.message_received.is_connected(_packet):
		Bridge.message_received.disconnect(_packet)
	_hud.hide()
	history.clear()
	_rows.clear()
	_marks.clear()
	_focus = []
	_unit = -1
	_tracked = []
	_hover = []
	_log_page = 0
	_trigger_iso = ""
	_fr_expanded = false
	if is_instance_valid(_fr_panel):
		_fr_panel.hide()
	if is_instance_valid(_fr_sep):
		_fr_sep.hide()
	if is_instance_valid(_fr_toggle_btn):
		_fr_toggle_btn.text = "▸ " + Trace.GROUPS[6]
	_hold.text = "Hold view"
	_last_surface = -1
	set_process(page.is_visible_in_tree())
	queue_redraw()

func _exit_tree() -> void:
	if active and is_instance_valid(menu) and is_instance_valid(menu.model) and Bridge.world_ready:
		_send("/f3d-bs viewer off", "off")
	if is_instance_valid(menu) and is_instance_valid(menu.model) and menu.model.command_reply.is_connected(reply):
		menu.model.command_reply.disconnect(reply)
	if Bridge.connection_lost.is_connected(_disconnect):
		Bridge.connection_lost.disconnect(_disconnect)
	if Bridge.connection_resumed.is_connected(_on_resumed):
		Bridge.connection_resumed.disconnect(_on_resumed)
	if Bridge.welcomed.is_connected(_welcome):
		Bridge.welcomed.disconnect(_welcome)
	if Bridge.message_received.is_connected(_packet):
		Bridge.message_received.disconnect(_packet)

func _packet(msg: Dictionary) -> void:
	if msg.get("t") != "btrace":
		return
	var si := int(msg.get("si", -1))
	if is_instance_valid(menu.main) and is_instance_valid(menu.main.get("world")) and si != int(menu.main.world.surface_index):
		return
	var snap: Array = []
	if int(msg.get("part", 0)) == 1 and (_diag_mode or _client_flag("split_diag")):
		snap = _read_splitter_diag_all()
	if history.receive(msg, snap):
		_last_received = Time.get_ticks_msec()
		_speed = float(history.frames.back().speed)
		_dirty = true

func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	if _speed_pending and now - _speed_at > 3600:
		_speed_pending = false
		_sync()
	if page.is_visible_in_tree():
		_distance_status()
	if page.is_visible_in_tree() and now - _request_at > 3000:
		ask_state()
	if not active:
		return
	if not Settings.dev_tools():
		_stop()
		return
	_hud.visible = not menu.is_open()
	if now - _renew_at > clampi(int(2200.0 / maxf(0.01, _speed)), 180, 10000):
		renew()
	if is_instance_valid(menu.main) and is_instance_valid(menu.main.get("world")):
		var si := int(menu.main.world.surface_index)
		if _last_surface != si:
			_last_surface = si
			if history.surface != si:
				history.clear()
				_marks.clear()
				_rows.clear()
				_focus = []
				_unit = -1
				_tracked = []
				_dirty = true
	if not _hud.visible:
		return
	if (_dirty or now - _last_received > 2200) and now - _last_paint > (0 if slow() else 65):
		_last_paint = now
		render_tick()
	queue_redraw()

func _toggle_diag_mode() -> void:
	var next: bool = not _diag_mode
	_set_client_live("split_diag", next)
	_focus = []
	_log_page = 0
	_apply_filter_mode()
	render_tick()
	if page.is_visible_in_tree():
		rebuild()

func _apply_filter_mode() -> void:
	if not is_instance_valid(_filter) or _filter_mode_diag == _diag_mode:
		return
	_filter_mode_diag = _diag_mode
	_filter.clear()
	if _diag_mode:
		_filter.add_item("All splitter states")
		for sg: String in Trace.SPLIT_GROUPS:
			_filter.add_item(sg)
	else:
		_filter.add_item("All systems")
		for g: String in Trace.GROUPS:
			_filter.add_item(g)
	_filter.select(0)

func _toggle_fr_panel() -> void:
	_fr_expanded = not _fr_expanded
	_fr_toggle_btn.text = ("▾ " if _fr_expanded else "▸ ") + Trace.GROUPS[6]
	render_tick()

func _clear_trigger_iso() -> void:
	_trigger_iso = ""
	_log_page = 0
	_focus = []
	render_tick()

func _toggle_trigger_iso(cause: String) -> void:
	var target: String = "group_read" if cause == "group_read" else ("read_" + cause)
	_trigger_iso = "" if _trigger_iso == target else target
	_log_page = 0
	_focus = []
	render_tick()

func _build_hud() -> void:
	_hud = PanelContainer.new()
	_hud.name = "BeltInspector"
	var style := StyleBoxFlat.new()
	style.bg_color = BG
	style.set_corner_radius_all(6)
	style.set_content_margin_all(Kit.px(10))
	style.border_width_left = Kit.px(3)
	style.border_color = MINT
	_hud.add_theme_stylebox_override("panel", style)
	_hud.position = Kit.pxv(12, 90)
	add_child(_hud)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", Kit.px(4))
	var columns := _line(_hud, 12)
	columns.add_child(v)
	columns.add_child(VSeparator.new())
	_build_legend(columns)
	_fr_sep = VSeparator.new()
	_fr_sep.hide()
	columns.add_child(_fr_sep)
	_build_fr_panel(columns)
	var head := _line(v)
	_heading = _label(head, "BELT V2   ·   Waiting", MINT, true)
	_heading.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mode_btn = _button(head, "Mode: All belts", 136, _toggle_diag_mode)
	_mode_btn.tooltip_text = "Switch between All belts trace and Phase 8 Splitter Diagnostics mode."
	_button(head, "Close", 68, func(): enable(false)).tooltip_text = "Hide the viewer. Use the speed control to restore the game speed separately."
	var controls := _line(v)
	_speed_hud = _button(controls, "1/60×  ·  1 tick/s", 141, toggle_speed)
	_hold = _button(controls, "Hold view", 104, hold)
	_hold.tooltip_text = "Freeze the overlay only. Factorio keeps running."
	_button(controls, "‹", 38, func(): step(-1)).tooltip_text = "Previous received tick"
	_button(controls, "›", 38, func(): step(1)).tooltip_text = "Next received tick"
	_summary = _label(v, "Waiting for bridge activity")
	_summary.custom_minimum_size.x = Kit.px(353)
	_summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var filters := _line(v)
	_filter = _options(filters, ["All systems"] + Trace.GROUPS)
	_filter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var change_filter := func(_i):
		_log_page = 0
		_focus = []
		render_tick()
	_filter.item_selected.connect(change_filter)
	_pin = _button(filters, "Track", 65, track_belt)
	_pin.tooltip_text = "Click an event, then Track to follow both lanes of that belt across ticks."
	_log_count = _label(filters, "1 / 1")
	_button(filters, "‹", 32, func(): log_step(-1))
	_button(filters, "›", 32, func(): log_step(1))
	for i in LOG_ROWS:
		var idx := i
		var btn := _button(v, "", 353, func(): inspect(idx))
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.flat = true
		btn.clip_text = true
		btn.mouse_entered.connect(func(): preview_row(idx))
		btn.mouse_exited.connect(func(): _hover = [])
		_log.append(btn)
	v.add_child(HSeparator.new())
	_detail = _label(v, "Hover a highlighted lane or click a row to inspect.")
	_detail.custom_minimum_size = Kit.pxv(353, 42)
	_detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hud.hide()

func _build_legend(parent: Control) -> void:
	var side := VBoxContainer.new()
	parent.add_child(side)
	_legend_title = _label(side, "ALL ACTIVE BELTS", MINT, true)
	_legend_title.tooltip_text = "All traced V2 events for this bridge session, including off-camera lanes. Filters affect the log only."
	_legend_all_box = GridContainer.new()
	_legend_all_box.columns = 3
	_legend_all_box.add_theme_constant_override("h_separation", Kit.px(10))
	side.add_child(_legend_all_box)
	_label(_legend_all_box, "System")
	for title in ["Tick", "Clip"]:
		var header := _label(_legend_all_box, title)
		header.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		header.custom_minimum_size.x = Kit.px(60)
	for i in Trace.GROUPS.size():
		var tint := Color(Trace.COLORS[i])
		if i == 6:
			_fr_toggle_btn = _button(_legend_all_box, "▸ " + Trace.GROUPS[i], 98, _toggle_fr_panel)
			_fr_toggle_btn.flat = true
			_fr_toggle_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
			_fr_toggle_btn.custom_minimum_size = Kit.pxv(98, 22)
			_fr_toggle_btn.add_theme_font_override("font", Kit.font("bold"))
			_fr_toggle_btn.add_theme_color_override("font_color", tint)
			_fr_toggle_btn.add_theme_color_override("font_hover_color", Color.WHITE)
			_fr_toggle_btn.tooltip_text = "Expand Full Read trigger attribution, DC API calls, and causality breakdown."
		else:
			var key := _label(_legend_all_box, Trace.GROUPS[i], tint, true)
			key.tooltip_text = "Events, including repeated triggers on one lane. Predictions and skips do not read a lane."
		for column in [_tick_values, _clip_values]:
			var value := _label(_legend_all_box, "-", tint)
			value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			column.append(value)
	_legend_split_box = GridContainer.new()
	_legend_split_box.columns = 3
	_legend_split_box.add_theme_constant_override("h_separation", Kit.px(10))
	_legend_split_box.hide()
	side.add_child(_legend_split_box)
	_label(_legend_split_box, "Splitter state")
	for title in ["Tick", "Clip"]:
		var sheader := _label(_legend_split_box, title)
		sheader.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		sheader.custom_minimum_size.x = Kit.px(50)
	for i in Trace.SPLIT_GROUPS.size():
		var stint := Color(Trace.SPLIT_COLORS[i])
		var skey := _label(_legend_split_box, Trace.SPLIT_GROUPS[i], stint, true)
		skey.tooltip_text = "Phase 8 deterministic splitter state & diagnostic events."
		for scolumn in [_split_tick_values, _split_clip_values]:
			var svalue := _label(_legend_split_box, "-", stint)
			svalue.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			scolumn.append(svalue)
	side.add_child(HSeparator.new())
	var buttons := _line(side)
	_record = _button(buttons, "Record", 99, toggle_capture)
	_record.tooltip_text = "Record the next 180 received ticks or stop early. Replaces the previous clip."
	_review = _button(buttons, "Replay", 95, review_clip)
	_review.tooltip_text = "Return to the first recorded tick. Use < and > to step the overlay."
	_capture_status = _label(side, "Up to 180 ticks")
	_capture_status.custom_minimum_size.x = Kit.px(200)
	_capture_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

func _add_fr_row(cause: String) -> Dictionary:
	var on_pick := func(): _toggle_trigger_iso(cause)
	var btn := _button(_fr_grid, cause, 88, on_pick)
	btn.flat = true
	btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn.custom_minimum_size = Kit.pxv(88, 20)
	btn.add_theme_color_override("font_color", Color("e6e9ee"))
	btn.add_theme_color_override("font_hover_color", Color.WHITE)
	btn.tooltip_text = "Click to isolate only '%s' full-read events on belts and log." % cause
	var cols: Array[Label] = []
	for j in 10:
		var l := _label(_fr_grid, "-")
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		l.custom_minimum_size.x = Kit.px(36 if j >= 2 else 40)
		cols.append(l)
	var entry: Dictionary = {"btn": btn, "cols": cols}
	_fr_rows[cause] = entry
	return entry

func _build_fr_panel(parent: Control) -> void:
	_fr_panel = VBoxContainer.new()
	_fr_panel.add_theme_constant_override("separation", Kit.px(4))
	_fr_panel.hide()
	parent.add_child(_fr_panel)
	var hdr := _line(_fr_panel, 8)
	var title_lbl := _label(hdr, "FULL READ ATTRIBUTION", Color(Trace.COLORS[6]), true)
	title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fr_clear_btn = _button(hdr, "Clear filter", 94, _clear_trigger_iso)
	_fr_clear_btn.custom_minimum_size = Kit.pxv(94, 22)
	_fr_clear_btn.hide()
	_fr_summary_lbl = _label(_fr_panel, "Waiting for full-read attribution…")
	_fr_summary_lbl.custom_minimum_size.x = Kit.px(470)
	_fr_summary_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_fr_grid = GridContainer.new()
	_fr_grid.columns = 11
	_fr_grid.add_theme_constant_override("h_separation", Kit.px(5))
	_fr_grid.add_theme_constant_override("v_separation", Kit.px(1))
	_fr_panel.add_child(_fr_grid)
	var headers := ["Trigger", "Tick", "Clip", "%", "Uniq", "DC", "Cache", "Dup", "Avoid", "Redun", "Est."]
	for i in headers.size():
		var h := _label(_fr_grid, headers[i], GOLD if i == 0 else MUTED, true)
		if i > 0:
			h.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	for cause: String in FR_TRIGGERS:
		_add_fr_row(cause)

func _update_fr_panel(f: Dictionary) -> void:
	var fm: Dictionary = (f.get("fr_meta", {}) as Dictionary) if f.get("fr_meta") is Dictionary else {}
	var bc: Dictionary = (fm.get("by_cause", {}) as Dictionary) if fm.get("by_cause") is Dictionary else {}
	var totals: Dictionary = (f.get("totals", {}) as Dictionary) if f.get("totals") is Dictionary else {}
	var clip_bc: Dictionary = history.clip_fr_by_cause
	var clip_tot: Dictionary = history.clip_fr_totals
	var has_clip: bool = history.counted > 0 or not clip_bc.is_empty()
	var tick_ev_sum := 0
	var tick_est_sum := 0
	for ck: Variant in bc:
		var vec: PackedInt64Array = bc[ck]
		tick_ev_sum += int(vec[0])
		tick_est_sum += int(vec[7])
	var clip_ev_sum := 0
	var clip_est_sum := 0
	for cck: Variant in clip_bc:
		var cvec: PackedInt64Array = clip_bc[cck]
		clip_ev_sum += int(cvec[0])
		clip_est_sum += int(cvec[7])
	var dc_api := int(fm.get("dc_total", 0))
	var dc_reused := int(fm.get("dc_reused", 0))
	var dup_sup := int(fm.get("dup_suppressed", 0))
	var avoid_tot := int(fm.get("reads_avoided", 0))
	var summary := "Actual DC API Calls: %d" % dc_api
	if has_clip:
		summary += " (Clip %d)" % int(clip_tot.get("dc_total", 0))
	summary += "  ·  Logical Events: %d" % tick_ev_sum
	if has_clip:
		summary += " (Clip %d)" % clip_ev_sum
	summary += "\nCache Reused: %d" % dc_reused
	if has_clip:
		summary += " (Clip %d)" % int(clip_tot.get("dc_reused", 0))
	summary += "  ·  Dup Suppressed: %d" % dup_sup
	if has_clip:
		summary += " (Clip %d)" % int(clip_tot.get("dup_suppressed", 0))
	summary += "  ·  Avoided: %d" % avoid_tot
	if has_clip:
		summary += " (Clip %d)" % int(clip_tot.get("reads_avoided", 0))
	summary += "\nEst. Cost: %d est. units" % tick_est_sum
	if has_clip:
		summary += " (Clip %d est. units)" % clip_est_sum
	if int(f.get("lost", 0)) > 0 or int(f.get("missing", 0)) > 0:
		summary += "\nSampled/partial rows (%d capped, %d unmapped) — totals are bridge-wide." % [int(f.get("lost", 0)), int(f.get("missing", 0))]
	_fr_summary_lbl.text = summary
	_fr_clear_btn.visible = not _trigger_iso.is_empty()
	for extra_k: Variant in bc:
		var ks: String = str(extra_k)
		if not _fr_rows.has(ks):
			_add_fr_row(ks)
	for extra_ck: Variant in clip_bc:
		var cks: String = str(extra_ck)
		if not _fr_rows.has(cks):
			_add_fr_row(cks)
	for cause: String in _fr_rows:
		var row_ui: Dictionary = _fr_rows[cause] as Dictionary
		var btn: Button = row_ui["btn"] as Button
		var cols: Array = row_ui["cols"] as Array
		var t_vec: PackedInt64Array = bc.get(cause, PackedInt64Array())
		var c_vec: PackedInt64Array = clip_bc.get(cause, PackedInt64Array())
		var t_code: String = "group_read" if cause == "group_read" else ("read_" + cause)
		var tick_ev := int(t_vec[0]) if t_vec.size() == 8 else int(totals.get(t_code, 0))
		var clip_ev := int(c_vec[0]) if c_vec.size() == 8 else 0
		var pct := 0
		if tick_ev_sum > 0:
			pct = int(round(100.0 * float(tick_ev) / float(tick_ev_sum)))
		elif clip_ev_sum > 0:
			pct = int(round(100.0 * float(clip_ev) / float(clip_ev_sum)))
		var is_iso: bool = _trigger_iso == t_code
		btn.text = ("● " + cause) if is_iso else cause
		btn.add_theme_color_override("font_color", GOLD if is_iso else (Color("e6e9ee") if (tick_ev > 0 or clip_ev > 0) else MUTED))
		(cols[0] as Label).text = str(tick_ev) if (not f.is_empty() and (t_vec.size() == 8 or totals.has(t_code))) else "-"
		(cols[1] as Label).text = str(clip_ev) if has_clip else "-"
		(cols[2] as Label).text = ("%d%%" % pct) if (tick_ev_sum > 0 or clip_ev_sum > 0) else "-"
		if t_vec.size() == 8:
			(cols[3] as Label).text = str(t_vec[1])
			(cols[4] as Label).text = str(t_vec[2])
			(cols[5] as Label).text = str(t_vec[3])
			(cols[6] as Label).text = str(t_vec[4])
			(cols[7] as Label).text = str(t_vec[5])
			(cols[8] as Label).text = str(t_vec[6])
			(cols[9] as Label).text = "%du" % int(t_vec[7])
		else:
			for ci in range(3, 10):
				(cols[ci] as Label).text = "-"

func toggle_capture() -> void:
	if history.recording:
		history.stop_capture()
	else:
		history.begin_capture()
	_focus = []
	_log_page = 0
	render_tick()

func review_clip() -> void:
	history.stop_capture()
	_focus = []
	_log_page = 0
	render_tick()

func _update_legend(f: Dictionary) -> void:
	var n := history.clip.size()
	_record.text = "Stop" if history.recording else "Record"
	_review.disabled = history.recording or n == 0
	_legend_all_box.visible = not _diag_mode
	_legend_split_box.visible = _diag_mode
	_legend_title.text = "SPLITTER DIAGNOSTICS" if _diag_mode else "ALL ACTIVE BELTS"
	_fr_sep.visible = _fr_expanded and not _diag_mode
	_fr_panel.visible = _fr_expanded and not _diag_mode
	if _fr_panel.visible:
		_update_fr_panel(f)
	for i in Trace.GROUPS.size():
		_tick_values[i].text = str(f.counts[i]) if f.has("counts") else "-"
		_clip_values[i].text = str(history.clip_counts[i]) if history.counted else "-"
	var has_sp_counts: bool = f.has("sp_counts")
	var has_clip_sp: bool = history.counted > 0 or not history.clip.is_empty()
	for i in Trace.SPLIT_GROUPS.size():
		_split_tick_values[i].text = str((f.sp_counts as PackedInt64Array)[i]) if has_sp_counts else "-"
		_split_clip_values[i].text = str(history.clip_sp_counts[i]) if has_clip_sp else "-"
	if history.recording:
		_capture_status.text = "REC   %d / %d ticks" % [n, Trace.HISTORY]
	elif history.replay:
		_capture_status.text = "Replay   %d / %d" % [history.clip.find(history.held)+1, n]
	else:
		_capture_status.text = "%d ticks saved" % n if n else "Up to %d ticks" % Trace.HISTORY
	if n:
		var gaps := int(history.clip.back().tick) - int(history.clip.front().tick) + 1 - n
		if gaps or history.counted < n:
			_capture_status.text += "\nPartial totals: %d of %d ticks" % [history.counted, n+gaps]

func track_belt() -> void:
	if _unit >= 0:
		_unit = -1
		_tracked = []
	elif not _focus.is_empty():
		_unit = (int(_focus[0]) - 1) >> 3
		_tracked = _focus
		if not history.replay:
			history.held = {}
		_filter.select(0)
	_focus = []
	_log_page = 0
	render_tick()


func log_step(direction: int) -> void:
	if history.held.is_empty():
		hold()
	_log_page = clampi(_log_page + direction, 0, _log_pages - 1)
	render_tick()

func hold() -> void:
	history.replay = false
	history.held = history.current() if history.held.is_empty() else {}
	_focus = []
	_log_page = 0
	render_tick()

func step(direction: int) -> void:
	history.step(direction)
	_focus = []
	_log_page = 0
	render_tick()

func preview_row(index: int) -> void:
	var at := _log_page * LOG_ROWS + index
	_hover = _rows[at] if at < _rows.size() else []

func inspect(index: int) -> void:
	preview_row(index)
	if _hover.is_empty():
		return
	history.held = history.current()
	_focus = _hover
	render_tick()

func _splitter_row_group(row: Array, frame: Dictionary) -> int:
	var code := str(row[1])
	var direct := Trace.split_group(code)
	if direct >= 0:
		return direct
	var kind := int(row[3])
	var unit_id := (int(row[0]) - 1) >> 3
	var sp_map: Dictionary = (frame.get("splitters", {}) as Dictionary) if frame.get("splitters") is Dictionary else {}
	if kind in [5, 6] or sp_map.has(unit_id):
		var sides: Variant = sp_map.get(unit_id, [])
		if sides is Array:
			var lane_num := ((int(row[0]) - 1) & 7) + 1
			var want_side := (lane_num - 1) % 2
			for sd_v: Variant in (sides as Array):
				if sd_v is Dictionary and int((sd_v as Dictionary).get("side", -1)) == want_side:
					var ev := int((sd_v as Dictionary).get("diag_event", 0))
					if ev >= 1 and ev <= Trace.SPLIT_GROUPS.size():
						return ev - 1
			for sd_v: Variant in (sides as Array):
				if sd_v is Dictionary:
					var ev2 := int((sd_v as Dictionary).get("diag_event", 0))
					if ev2 >= 1 and ev2 <= Trace.SPLIT_GROUPS.size():
						return ev2 - 1
	return -1

func _row_color(row: Array, frame: Dictionary) -> Color:
	if _diag_mode:
		var sp_idx := _splitter_row_group(row, frame)
		if sp_idx >= 0:
			return Color(Trace.SPLIT_COLORS[sp_idx])
	return Trace.color(row)

func render_tick() -> void:
	_dirty = false
	_rows.clear()
	_marks.clear()
	_apply_filter_mode()
	var f := history.current()
	var live := history.held.is_empty()
	_hold.text = "Hold view" if live else "Go live"
	_pin.disabled = _unit < 0 and _focus.is_empty()
	_pin.text = "All belts" if _unit >= 0 else "Track"
	var stalled := live and Time.get_ticks_msec() - _last_received > 2200
	_update_legend({} if stalled else f)
	if f.is_empty() or stalled:
		_heading.text = "BELT V2   ·   Waiting"
		_summary.text = "No recent ticks. Check the connection or pause state." if stalled else "Waiting for the first tick…"
	else:
		_heading.text = "%s   ·   Tick %d" % ["LIVE" if live else ("CLIP" if history.replay else "HELD"), f.tick]
		_heading.add_theme_color_override("font_color", MINT if live else GOLD)
		var first := history.frames.size() - 1
		# At normal speed retain a short trail. Slow and held views are exactly one tick.
		if live and float(f.speed) > 0.1:
			while first > 0 and int(history.frames[first-1].tick) > int(f.tick) - 16:
				first -= 1
		for i in range(first, history.frames.size()):
			var batch: Dictionary = history.frames[i] if live else f
			for row: Array in batch.rows:
				if _unit >= 0 and ((int(row[0])-1) >> 3) != _unit:
					continue
				if _diag_mode:
					var sp_idx := _splitter_row_group(row, batch)
					if sp_idx < 0:
						continue
					if _filter.selected > 0 and sp_idx != _filter.selected - 1:
						continue
				else:
					if not _trigger_iso.is_empty() and str(row[1]) != _trigger_iso:
						continue
					if _filter.selected > 0 and Trace.group(row) != _filter.selected - 1:
						continue
				_marks[int(row[0])] = [row, int(batch.tick), _rows.size()+1]
				if batch.tick == f.tick:
					_rows.append(row)
		if _diag_mode and f.get("splitters") is Dictionary:
			var sp_map: Dictionary = f.get("splitters") as Dictionary
			var eng_wrap: Variant = _engine()
			if eng_wrap != null and _marks.size() < 360:
				for unit_v: Variant in sp_map:
					var unit_id := int(unit_v)
					if _unit >= 0 and unit_id != _unit:
						continue
					var sides_v: Variant = sp_map[unit_v]
					if not sides_v is Array:
						continue
					for sd_v: Variant in (sides_v as Array):
						if not sd_v is Dictionary:
							continue
						var sd: Dictionary = sd_v as Dictionary
						var ev := int(sd.get("diag_event", 0))
						if ev < 1 or ev >= Trace.SDIAG_TO_CODE.size():
							continue
						if _filter.selected > 0 and (ev - 1) != _filter.selected - 1:
							continue
						var side := int(sd.get("side", 0))
						var code_str: String = str(Trace.SDIAG_TO_CODE[ev])
						for ln: int in [1 + side, 3 + side, 5 + side, 7 + side]:
							var lkey: int = unit_id * 8 + ln
							if _marks.has(lkey) or not eng_wrap.has_lane(lkey):
								continue
							var lr: PackedInt64Array = eng_wrap.lane_rec(lkey)
							if lr.size() < 10 or not (int(lr[0]) in [5, 6]):
								continue
							var syn_row: Array = [lkey, code_str, -1, int(lr[0]), int(lr[4]), int(lr[5]), int(lr[6]), int(lr[7]), int(lr[8]), int(lr[9])]
							_marks[lkey] = [syn_row, int(f.tick), _rows.size() + 1]
							_rows.append(syn_row)
							if _marks.size() >= 360:
								break
					if _marks.size() >= 360:
						break
		var info := "%d actions  ·  %d lanes" % [_rows.size(), _marks.size()]
		info += "  ·  16-tick trail" if live and float(f.speed) > 0.1 else "  ·  one tick"
		if not _diag_mode and not _trigger_iso.is_empty():
			info += "  ·  Filter: %s" % _trigger_iso
		if _unit >= 0:
			info += "\nTracking belt %d   ·   %s" % [_unit, str(Trace.point(_tracked, 6).floor())]
		if int(f.lost) or int(f.missing) or f.chunks.size() < f.parts:
			info += "\nPartial · %d capped, %d unmapped, %d missing parts" % [f.lost, f.missing, f.parts-f.chunks.size()]
		if history.missing_ticks:
			info += "\n%d gaps in received ticks" % history.missing_ticks
		_summary.text = info
	_log_pages = maxi(1, ceili(_rows.size()/float(LOG_ROWS)))
	_log_page = mini(_log_page, _log_pages-1)
	_log_count.text = "%d / %d" % [_log_page+1,_log_pages]
	_hover = []
	for i in LOG_ROWS:
		var idx := _log_page*LOG_ROWS+i
		var b := _log[i]
		b.visible = idx < _rows.size()
		if b.visible:
			var row: Array = _rows[idx]
			var col := _row_color(row, f)
			b.text = "%02d   %s    %s" % [idx+1, Trace.location(row), Trace.why(row)]
			b.tooltip_text = describe(row)
			b.add_theme_color_override("font_color", col)
			b.add_theme_color_override("font_hover_color", Color.WHITE)
		if b.visible and b.is_hovered():
			preview_row(i)
	_sync()

static func _side_lr(v: int) -> String:
	return "L" if v == 0 else ("R" if v == 1 else "?")

static func _format_states_mask(mask: int, count: int) -> String:
	var bits := ""
	for b: int in [3, 2, 1, 0]:
		bits += "1" if ((mask >> b) & 1) != 0 else "0"
	if count == 1:
		var out_s := "L" if (mask & 0x0C) == 0 else "R"
		var in_s := "L" if (mask & 0x0A) == 0 else "R"
		return "0b%s (out=%s in=%s, 1 state)" % [bits, out_s, in_s]
	return "0b%s (%d states)" % [bits, count]

func _describe_splitter_unit(unit_id: int, f: Dictionary) -> String:
	var sp_map: Dictionary = (f.get("splitters", {}) as Dictionary) if f.get("splitters") is Dictionary else {}
	var sb: Dictionary = (f.get("sp_bridge", {}) as Dictionary) if f.get("sp_bridge") is Dictionary else {}
	var by_unit: Dictionary = (sb.get("by_unit", {}) as Dictionary) if sb.get("by_unit") is Dictionary else {}
	var br_info: Variant = by_unit.get(unit_id, null)
	var br_txt := ""
	if br_info is Array and (br_info as Array).size() >= 2:
		var br_arr: Array = br_info as Array
		br_txt = " bridge=%d (%s)" % [int(br_arr[0]), str(br_arr[1])]
	var sides_v: Variant = sp_map.get(unit_id, [])
	if not sides_v is Array or (sides_v as Array).is_empty():
		return ("\nBridge checks avoided:%s" % br_txt) if not br_txt.is_empty() else ""
	var out_lines := PackedStringArray()
	for sd_v: Variant in (sides_v as Array):
		if not sd_v is Dictionary:
			continue
		var sd: Dictionary = sd_v as Dictionary
		var s_idx := int(sd.get("side", 0))
		var mode_s: String = str(sd.get("mode_name", "UNKNOWN"))
		var conf_s: String = str(sd.get("confidence_name", "UNKNOWN"))
		var mask_s: String = _format_states_mask(int(sd.get("possible_states", 15)), int(sd.get("states_count", 4)))
		var next_in_s: String = _side_lr(int(sd.get("next_in", -1)))
		var next_out_s: String = _side_lr(int(sd.get("next_out", -1)))
		var nct := int(sd.get("next_crossing_tick", -1))
		var lvt := int(sd.get("last_verified_tick", -1))
		var vr_s: String = str(sd.get("verify_reason_name", "NONE"))
		var ok_n := int(sd.get("pred_ok", 0))
		var bad_n := int(sd.get("pred_bad", 0))
		var cpp_av := int(sd.get("checks_avoided", 0))
		out_lines.append("Side %d: %s · %s · %s" % [s_idx, mode_s, conf_s, mask_s])
		out_lines.append("  next: in=%s out=%s · cross=%s · verified=%s (%s)" % [
			next_in_s, next_out_s, "none" if nct < 0 else str(nct), "never" if lvt < 0 else str(lvt), vr_s])
		out_lines.append("  pred: %d ok / %d bad · avoided: cpp=%d%s" % [ok_n, bad_n, cpp_av, br_txt])
	return "\n" + "\n".join(out_lines) if not out_lines.is_empty() else ""

func describe(row: Array) -> String:
	var count := "" if int(row[2]) < 0 else "   ·   %d stacks" % int(row[2])
	var text := "%s   ·   %s\nLane key %d%s" % [Trace.location(row), Trace.why(row), int(row[0]), count]
	var f := history.current()
	var fm: Dictionary = (f.get("fr_meta", {}) as Dictionary) if f.get("fr_meta") is Dictionary else {}
	var chains: Dictionary = (fm.get("chains", {}) as Dictionary) if fm.get("chains") is Dictionary else {}
	var key_str := str(int(row[0]))
	if chains.has(key_str) and not str(chains[key_str]).is_empty():
		text += "\nChain: %s" % str(chains[key_str])
	var code := str(row[1])
	if code.begins_with("read_") or code == "group_read":
		var cause_name: String = "group_read" if code == "group_read" else code.substr(5)
		var bc: Dictionary = (fm.get("by_cause", {}) as Dictionary) if fm.get("by_cause") is Dictionary else {}
		if bc.has(cause_name):
			var vec: PackedInt64Array = bc[cause_name]
			if vec.size() == 8:
				var red := int(vec[6])
				var nec := maxi(0, int(vec[0]) - red)
				text += "\nTrigger %s: %d necessary / %d redundant" % [cause_name, nec, red]
	var unit_id := (int(row[0]) - 1) >> 3
	if _diag_mode or (f.get("splitters") is Dictionary and (f.get("splitters") as Dictionary).has(unit_id)):
		text += _describe_splitter_unit(unit_id, f)
	return text

func project(camera: Camera3D, p: Vector2) -> Vector2:
	var world := Vector3(p.x, Ground.at(p.x,p.y) + 0.16, p.y)
	if camera.is_position_behind(world):
		return Vector2.INF
	return camera.unproject_position(world)

func _draw() -> void:
	if not active or not _hud.visible:
		return
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var mouse := get_local_mouse_position()
	var over := _hud.get_rect().has_point(mouse)
	var nearest := 13.0
	var pick := _hover if over and not _hover.is_empty() else _focus
	var cur_frame := history.current()
	var tick := int(cur_frame.get("tick", -1))
	var selected_at := tick
	var target := Vector2.INF
	var width := Kit.px(5)
	for key in _marks:
		var pair: Array = _marks[key]
		var row: Array = pair[0]
		var a := project(cam, Trace.point(row,4))
		var mid := project(cam, Trace.point(row,6))
		var b := project(cam, Trace.point(row,8))
		if not mid.is_finite() or not a.is_finite() or not b.is_finite():
			continue
		var col := _row_color(row, cur_frame)
		col.a = clampf(1.0 - 0.052*(tick-int(pair[1])),0.18,1.0)
		var w := clampf((a.distance_to(mid)+b.distance_to(mid))*0.155, 2.0, width+2.0)
		var points := PackedVector2Array([a,mid,b])
		draw_polyline(points, Color(INK, col.a*0.9), w+2, true)
		draw_polyline(points, col, w, true)
		if tick == int(pair[1]) and (not history.held.is_empty() or slow()) and (a.distance_to(mid)+mid.distance_to(b)) >= Kit.px(32):
			var number := int(pair[2])
			if number > 0:
				var font := Kit.font("bold")
				var fs := Kit.px(12)
				var label := str(number)
				var span := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
				draw_circle(mid, maxf(fs*0.68, span*0.56), col, true, -1.0, true)
				draw_string(font, mid + Vector2(-span*0.5, fs*0.36), label, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, INK)
		if _focus.is_empty() and not over:
			var d := minf(mouse.distance_to(Geometry2D.get_closest_point_to_segment(mouse,a,mid)),
				mouse.distance_to(Geometry2D.get_closest_point_to_segment(mouse,mid,b)))
			if d < nearest:
				nearest = d
				pick = row
				selected_at = int(pair[1])
		if not pick.is_empty() and int(pick[0]) == int(key):
			target = mid
	if not pick.is_empty() and target.is_finite():
		var col := _row_color(pick, cur_frame)
		draw_circle(target, 9, INK, false, 4.0, true)
		draw_circle(target, 9, Color.WHITE, false, 2.0, true)
		var message := " L%d  ·  %s  ·  %d " % [Trace.lane(pick),Trace.why(pick),selected_at]
		var font := Kit.font("bold")
		var fs := Kit.px(14)
		var extent := font.get_string_size(message, HORIZONTAL_ALIGNMENT_LEFT, -1, fs)
		var origin := Vector2(clampf(target.x-extent.x/2,4,maxf(4,size.x-extent.x-6)), maxf(4,target.y-extent.y-20))
		draw_rect(Rect2(origin-Vector2(2,3),extent+Vector2(4,6)),BG)
		draw_string(font,origin+Vector2(0,font.get_ascent(fs)),message,HORIZONTAL_ALIGNMENT_LEFT,-1,fs,col)
		var steps := PackedStringArray()
		for row: Array in _rows:
			if int(row[0]) == int(pick[0]) and tick == selected_at:
				steps.append(Trace.why(row))
		_detail.text = describe(pick)
		if steps.size() > 1:
			_detail.text += "\n" + " → ".join(steps)
	else:
		_detail.text = "Click a row to hold its tick, then Track to follow both lanes. Numbers mark the last action."
