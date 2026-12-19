extends RefCounted
## Pure concise visual card builder for all Factorio 2.1 + Space Age machines and buildings.
## Returns a normalized dictionary consumed by the pooled renderer in `craft_cursor.gd`:
##   {
##     left:  [{name, badge, quality?, tex?, swatch?}],
##     right: [{type: "icon"|"chip", name?, badge?, quality?, tex?, swatch?, text?, color?}],
##     metric_icon: String,
##     metric_text: String,
##     bar: {cycle, frac, label, percent, right_text, color, clock},
##   }

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const Production := preload("res://scripts/ui/factorio/production_panels.gd")
const Machine := preload("res://scripts/ui/factorio/machine_screen.gd")

const GREEN := Production.PRODUCTION_GREEN
const YELLOW := Color8(246, 201, 53)
const ORANGE := Color8(246, 132, 31)
const RED := Production.HEAT_RED
const BURNING := Production.BURNING_RED
const BLUE := Color8(72, 168, 255)
const GREY := Color8(110, 110, 115)

const MAX_RIGHT := 6
const INV_ORDER := ["input", "fuel", "ammo", "robots", "repair", "rocket", "output", "burnt", "trash", "chest", "cargo", "trunk"]
const TURRET_TYPES := ["ammo-turret", "electric-turret", "fluid-turret", "artillery-turret"]
const FLUID_PIPE_TYPES := ["pipe", "pipe-to-ground", "storage-tank", "infinity-pipe"]
const COMB_TYPES := ["arithmetic-combinator", "decider-combinator", "selector-combinator", "constant-combinator"]
const WAGON_TYPES := ["locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon"]
const CHEST_TYPES := ["container", "logistic-container", "linked-container", "infinity-container"]

const STATE_COLORS := {"working": GREEN, "idle": YELLOW, "power": RED, "full": ORANGE}
const IDLE_NO_BAR_REASONS := [
	"no_recipe", "no_ingredients", "no_minable_resources", "no_research_in_progress",
	"missing_science_packs", "no_fuel", "no_ammo", "no_input_fluid", "no_modules_to_transmit",
]


static func short_si(v: float, suffix: String) -> String:
	for unit in [[1e9, "G"], [1e6, "M"], [1e3, "k"], [1.0, ""]]:
		if absf(v) >= float(unit[0]) or str(unit[1]) == "":
			var scaled := v / float(unit[0])
			var text := str(roundi(scaled)) if absf(scaled) >= 100.0 else String.num(scaled, 1).trim_suffix(".0")
			return text + str(unit[1]) + suffix
	return "0" + suffix


static func rate_badge(thousandths: int) -> String:
	if thousandths >= 1000000:
		return Kit.count_text(roundi(thousandths / 1000.0)) + "/s"
	if thousandths % 1000 == 0:
		return "%d/s" % (thousandths / 1000)
	if thousandths > 0 and thousandths < 10:
		return "<0.01/s"
	return ("%.2f" % (thousandths / 1000.0)).rstrip("0").rstrip(".") + "/s"


static func short_status(info: Dictionary, state: String) -> String:
	var reason := str(info.get("reason", ""))
	if reason != "":
		return Machine.status_text(reason)
	return {"working": "Working", "idle": "Idle", "power": "No power", "full": "Output full"}.get(state, "Working")


static func short_name(id: String) -> String:
	var s := Kit.pretty(id)
	if s.length() > 18:
		return s.substr(0, 17) + "…"
	return s


static func _icon_entry(name: String, badge := "", quality := "", tex: Texture2D = null, swatch: Variant = null) -> Dictionary:
	var e := {"type": "icon", "name": name, "badge": badge, "quality": quality}
	if tex != null:
		e["tex"] = tex
	if swatch is Color:
		e["swatch"] = swatch
	return e


static func _chip(text: String, color := Color.WHITE) -> Dictionary:
	return {"type": "chip", "text": text, "color": color}


static func _bar(frac: float, label: String, color: Color, percent := true, right_text := "", cycle := false, clock := false) -> Dictionary:
	return {
		"cycle": cycle,
		"frac": clampf(frac, 0.0, 1.0) if frac >= 0.0 else 0.0,
		"label": label,
		"percent": percent,
		"right_text": right_text,
		"color": color,
		"clock": clock,
	}


static func _inv_items(info: Dictionary, role: String) -> Array:
	var out: Array = []
	for inv in info.get("inv", []):
		if inv is Array and (inv as Array).size() >= 2 and str(inv[0]) == role:
			for st in inv[1]:
				if st is Array and (st as Array).size() >= 2:
					out.append(st)
	return out


static func _inv_count(info: Dictionary, role: String, item_name: String) -> int:
	var total := 0
	for st in _inv_items(info, role):
		if str(st[0]) == item_name:
			total += int(st[1])
	return total


static func _total_inv_count(info: Dictionary, roles: Array) -> int:
	var total := 0
	for inv in info.get("inv", []):
		if inv is Array and (inv as Array).size() >= 2 and str(inv[0]) in roles:
			for st in inv[1]:
				if st is Array and (st as Array).size() >= 2:
					total += int(st[1])
	return total


static func _fluid_qty(info: Dictionary, fname: String, role: String, with_cap: bool) -> String:
	var amt := 0
	var cap := 0
	for box in info.get("fl", []):
		if box is Dictionary and str(box.get("fluid", "")) == fname and str(box.get("role", role)) == role:
			amt += int(box.get("amount", 0))
			cap += int(box.get("capacity", 0))
	if with_cap and cap > 0 and role == "input":
		return "%s/%s" % [Kit.count_text(amt), Kit.count_text(cap)]
	return Kit.count_text(amt)


static func _first_fluid(info: Dictionary, role := "") -> Dictionary:
	for box in info.get("fl", []):
		if box is Dictionary and str(box.get("fluid", "")) != "":
			if role == "" or str(box.get("role", role)) == role:
				return box
	return {}


static func _temp_norm(temp_arr: Array) -> float:
	if temp_arr.size() < 2 or int(temp_arr[1]) <= 15:
		return 0.0
	return clampf((float(temp_arr[0]) - 15.0) / (float(temp_arr[1]) - 15.0), 0.0, 1.0)


static func _temp_badge(t: int) -> String:
	if abs(t) >= 10000:
		return short_si(float(t), "°C")
	return "%d°C" % t


static func _mode_glyph(mode: String) -> String:
	return {"at-least": "≥", "at-most": "≤", "exactly": "=", "add": "+", "remove": "−"}.get(mode, mode)


static func _inv_top_icons(info: Dictionary, roles: Array, limit: int, options: Dictionary) -> Array:
	var out: Array = []
	for role in roles:
		for st in _inv_items(info, str(role)):
			if out.size() >= limit:
				return out
			var q := str(st[2]) if st.size() > 2 and str(st[2]) != "normal" else ""
			var badge := Kit.count_text(int(st[1])) if options.input_counts else ""
			out.append(_icon_entry(str(st[0]), badge, q))
	return out


static func _hp_frac(info: Dictionary, ctx: Dictionary) -> float:
	if info.has("hp") and int(info.get("maxhp", 0)) > 0:
		return clampf(float(info["hp"]) / float(info["maxhp"]), 0.0, 1.0)
	if ctx.has("health"):
		return clampf(float(ctx["health"]), 0.0, 1.0)
	return 1.0


static func _hp_text(info: Dictionary, stats: Dictionary, ctx: Dictionary) -> String:
	if info.has("hp") and int(info.get("maxhp", 0)) > 0:
		return "%d / %d" % [int(info["hp"]), int(info["maxhp"])]
	var maxhp := roundi(float(stats.get("hp", 0)))
	if maxhp > 0:
		return "%d / %d" % [roundi(_hp_frac(info, ctx) * maxhp), maxhp]
	return "%d%%" % roundi(_hp_frac(info, ctx) * 100.0)


static func _hp_color(frac: float) -> Color:
	if frac < 0.4:
		return RED
	if frac < 0.75:
		return YELLOW
	return GREEN


static func _train_label(ctx: Dictionary) -> String:
	var tr: Dictionary = ctx.get("train", {}) if ctx.get("train") is Dictionary else {}
	if tr.is_empty():
		return ""
	var dest := str(tr.get("dest", ""))
	if dest != "":
		return "→ " + dest
	var st := str(tr.get("state", ""))
	if st != "":
		return Kit.pretty(st.replace("_", "-"))
	return ""


static func _train_speed_kmh(ctx: Dictionary) -> int:
	var tr: Dictionary = ctx.get("train", {}) if ctx.get("train") is Dictionary else {}
	if tr.is_empty():
		return 0
	return roundi(absf(float(tr.get("speed", 0.0))) * 216.0)


static func _fmt_weight(g: int) -> String:
	if g >= 1000000:
		return String.num(g / 1000000.0, 1).trim_suffix(".0") + "t"
	if g >= 1000:
		return String.num(g / 1000.0, 0) + "kg"
	return "%dg" % g


static func _cond_entries(cond: Dictionary, out: Array) -> void:
	if cond.is_empty():
		return
	if cond.has("s1"):
		out.append(_icon_entry(str(cond["s1"]), ""))
	if cond.has("cmp"):
		out.append(_chip(str(cond["cmp"]), YELLOW))
	if cond.has("s2"):
		out.append(_icon_entry(str(cond["s2"]), ""))
	elif cond.has("c"):
		out.append(_chip(Kit.count_text(int(cond["c"]))))


static func _append_modules(info: Dictionary, out: Array, limit := 4) -> void:
	for mod in info.get("m", []):
		if out.size() >= limit:
			return
		if mod is Array and (mod as Array).size() >= 2:
			var q := str(mod[2]) if mod.size() > 2 and str(mod[2]) != "normal" else ""
			out.append(_icon_entry(str(mod[0]), Kit.count_text(int(mod[1])), q))


static func _slot_bar(info: Dictionary, fallback_cap: int, color_normal := GREEN) -> Dictionary:
	var slots: Array = info.get("slots", []) if info.get("slots") is Array else []
	if slots.size() >= 2 and int(slots[1]) > 0:
		var used := int(slots[0])
		var usable := int(slots[1])
		var total := int(slots[2]) if slots.size() >= 3 else usable
		var limited := usable < total
		var frac := clampf(float(used) / float(usable), 0.0, 1.0)
		var lbl := "%d/%d lim" % [used, usable] if limited else "%d / %d" % [used, total]
		var col := ORANGE if (limited or used >= usable) else color_normal
		return _bar(frac, lbl, col, true)
	if fallback_cap > 0:
		var kinds := 0
		for inv in info.get("inv", []):
			if inv is Array and (inv as Array).size() >= 2:
				kinds += (inv[1] as Array).size()
		return _bar(clampf(float(kinds) / float(fallback_cap), 0.0, 1.0), "%d slots" % fallback_cap, color_normal, false)
	return _bar(0.0, "", color_normal, false)


static func build(info: Dictionary, state: String, kind: String, proto_name: String, stats: Dictionary, heat: Variant, ctx: Dictionary, options: Dictionary) -> Dictionary:
	if proto_name == "captive-biter-spawner":
		return _captive_spawner(info, state, stats, options)
	match kind:
		"rocket-silo":
			return _rocket_silo(info, state, options)
		"mining-drill":
			return _mining_drill(info, state, stats, options)
		"offshore-pump":
			return _offshore_pump(info, state, options)
		"lab":
			return _lab(info, state, proto_name, stats, ctx, options)
		"agricultural-tower":
			return _ag_tower(info, state, proto_name, options)
		"asteroid-collector":
			return _asteroid_collector(info, state, proto_name, options)
		"thruster":
			return _thruster(info, state, proto_name, stats, options)
		"resource":
			return _resource(info, proto_name, stats, ctx, options)
		"boiler":
			return _boiler(info, state, proto_name, stats, heat, options)
		"generator":
			return _generator(info, state, proto_name, stats, options)
		"burner-generator":
			return _burner_generator(info, state, proto_name, stats, options)
		"reactor":
			return _reactor(info, state, proto_name, stats, heat, options)
		"fusion-reactor":
			return _fusion_reactor(info, state, proto_name, stats, options)
		"fusion-generator":
			return _fusion_generator(info, state, proto_name, stats, options)
		"heat-pipe":
			return _heat_pipe(info, proto_name, heat)
		"heat-interface":
			return _heat_interface(info, proto_name, heat)
		"solar-panel":
			return _solar_panel(info, state, proto_name, stats)
		"accumulator":
			return _accumulator(info, state, proto_name, stats, ctx)
		"lightning-attractor":
			return _lightning_attractor(info, state, proto_name, stats)
		"electric-energy-interface":
			return _eei(info, state, proto_name, stats)
		"electric-pole":
			return _electric_pole(info, proto_name, stats)
		"pipe", "pipe-to-ground", "storage-tank", "infinity-pipe":
			return _pipe(info, kind, proto_name, ctx, options)
		"pump":
			return _pump(info, state, proto_name, stats, options)
		"container", "linked-container", "infinity-container":
			return _container(info, kind, proto_name, stats, options)
		"logistic-container":
			return _logistic_container(info, proto_name, stats, ctx, options)
		"roboport":
			return _roboport(info, state, proto_name, options)
		"cargo-landing-pad":
			return _cargo_pad(info, proto_name, stats, options)
		"space-platform-hub":
			return _platform_hub(info, proto_name, stats, options)
		"cargo-bay":
			return _cargo_bay(info, proto_name, options)
		"inserter":
			return _inserter(info, state, proto_name, stats, ctx, options)
		"loader", "loader-1x1":
			return _loader(info, proto_name, stats, ctx)
		"transport-belt":
			return _belt(info, proto_name, stats, ctx)
		"underground-belt":
			return _underground_belt(info, proto_name, stats, ctx)
		"splitter", "lane-splitter":
			return _splitter(info, proto_name, stats, ctx)
		"linked-belt":
			return _linked_belt(info, proto_name, stats, ctx)
		"train-stop":
			return _train_stop(info, proto_name, ctx)
		"rail-signal", "rail-chain-signal":
			return _rail_signal(info, kind, proto_name, ctx)
		"locomotive":
			return _locomotive(info, state, proto_name, ctx, options)
		"cargo-wagon":
			return _cargo_wagon(info, proto_name, stats, ctx, options)
		"fluid-wagon":
			return _fluid_wagon(info, proto_name, ctx, options)
		"artillery-wagon":
			return _artillery_wagon(info, proto_name, ctx, options)
		"car", "spider-vehicle":
			return _vehicle(info, kind, proto_name, stats, ctx, options)
		"beacon":
			return _beacon(info, state, proto_name, options)
		"radar":
			return _radar(info, state, proto_name, stats)
		"ammo-turret", "electric-turret", "fluid-turret", "artillery-turret":
			return _turret(info, state, kind, proto_name, stats, ctx, options)
		"wall":
			return _wall(info, proto_name, stats, ctx)
		"gate":
			return _gate(info, proto_name, stats, ctx)
		"land-mine":
			return _land_mine(info, proto_name, stats, ctx)
		"arithmetic-combinator":
			return _arith_comb(info, state, proto_name)
		"decider-combinator":
			return _decider_comb(info, state, proto_name)
		"selector-combinator":
			return _selector_comb(info, state, proto_name)
		"constant-combinator":
			return _const_comb(info, proto_name)
		"lamp":
			return _lamp(info, state, proto_name, ctx)
		"power-switch":
			return _power_switch(info, proto_name, ctx)
		"display-panel":
			return _display_panel(info, proto_name)
		"programmable-speaker":
			return _speaker(info, state, proto_name)
		"entity-ghost":
			return _ghost(info, proto_name, ctx, options)
	return _crafter(info, state, kind, proto_name, stats, options)


static func _crafter(info: Dictionary, state: String, kind: String, proto_name: String, stats: Dictionary, options: Dictionary) -> Dictionary:
	var io: Dictionary = info.get("io", {}) if info.get("io") is Dictionary else {}
	var io_o: Array = io.get("o", [])
	var io_i: Array = io.get("i", [])
	var recq := str(info.get("recq", ""))
	var left: Array = []
	var right: Array = []
	if not io_o.is_empty():
		for item in io_o:
			if item is Array and (item as Array).size() >= 3:
				var itype := str(item[0])
				var iname := str(item[1])
				var badge := _fluid_qty(info, iname, "output", options.capacity) if itype == "fluid" else Kit.count_text(_inv_count(info, "output", iname))
				left.append(_icon_entry(iname, badge if options.output_counts else "", recq if itype == "item" else ""))
	else:
		left.append(_icon_entry(proto_name if proto_name != "" else "assembling-machine-1", ""))
	var seen_i := {}
	for item in io_i:
		if item is Array and (item as Array).size() >= 3:
			var itype := str(item[0])
			var iname := str(item[1])
			seen_i[iname] = true
			var badge := _fluid_qty(info, iname, "input", options.capacity) if itype == "fluid" else Kit.count_text(_inv_count(info, "input", iname))
			right.append(_icon_entry(iname, badge if options.input_counts else "", recq if itype == "item" else ""))
	for st in _inv_items(info, "fuel"):
		var fname := str(st[0])
		if not seen_i.has(fname) and right.size() < MAX_RIGHT:
			right.append(_icon_entry(fname, Kit.count_text(int(st[1])) if options.input_counts else ""))
	if right.is_empty():
		_append_modules(info, right, 4)
	var speed_v := int(info["cs"]) / 1000.0 if info.has("cs") else float(stats.get("craft", 0.0))
	var metric_text := (String.num(speed_v, 3).trim_suffix(".0") + "×") if speed_v > 0.0 else ""
	var reason := str(info.get("reason", ""))
	var bar_d: Dictionary
	if info.has("pr") and int(info.get("ms", 0)) > 0 and reason != "no_recipe":
		var ms := int(info["ms"])
		var t_lbl := String.num(ms / 1000.0, 3 if ms < 1000 else 1).trim_suffix(".0") + " s"
		bar_d = _bar(int(info["pr"]) / 1000.0, t_lbl, STATE_COLORS.get(state, GREEN), true, "", true, true)
	elif info.has("bn") and reason != "no_recipe":
		bar_d = _bar(int(info["bn"]) / 1000.0, "Fuel", BURNING, true)
	elif state == "power":
		var el: Dictionary = info.get("el", {}) if info.get("el") is Dictionary else {}
		var frac := clampf(float(el.get("e", 0.0)) / float(el["b"]), 0.0, 1.0) if float(el.get("b", 0.0)) > 0.0 else 0.0
		bar_d = _bar(frac, short_status(info, state), RED, frac > 0.0)
	elif reason in IDLE_NO_BAR_REASONS or kind in ["assembling-machine", "furnace"]:
		bar_d = _bar(0.0, short_status(info, state), YELLOW if state == "idle" else STATE_COLORS.get(state, GREEN), false)
	else:
		bar_d = _bar(1.0 if state == "working" else 0.0, short_status(info, state), STATE_COLORS.get(state, GREEN), false)
	return {"left": left, "right": right, "metric_icon": "signal-speed", "metric_text": metric_text, "bar": bar_d}


static func _captive_spawner(info: Dictionary, state: String, stats: Dictionary, options: Dictionary) -> Dictionary:
	var eggs := _inv_count(info, "output", "biter-egg")
	var bio := _inv_count(info, "fuel", "bioflux")
	var bn := int(info.get("bn", -1))
	var hp_f := _hp_frac(info, {})
	var starving := (bn == 0 and bio == 0) or (hp_f < 0.99 and bn == 0)
	var left := [_icon_entry("biter-egg", Kit.count_text(eggs) if options.output_counts else "")]
	var right := [_icon_entry("bioflux", Kit.count_text(bio) if options.input_counts else "")]
	var metric_icon := "signal-heart" if starving else "signal-speed"
	var metric_text := _hp_text(info, stats, {}) if starving else (String.num(int(info.get("cs", 1000)) / 1000.0, 2).trim_suffix(".0") + "×")
	var bar_d: Dictionary
	if starving:
		bar_d = _bar(hp_f, "Starving" if hp_f < 1.0 else "No bioflux", RED, true)
	elif info.has("pr") and int(info.get("ms", 0)) > 0:
		var ms := int(info["ms"])
		bar_d = _bar(int(info["pr"]) / 1000.0, String.num(ms / 1000.0, 1).trim_suffix(".0") + " s", GREEN, true, "", true, true)
	else:
		bar_d = _bar(1.0 if state == "working" else 0.0, short_status(info, state), STATE_COLORS.get(state, GREEN), false)
	return {"left": left, "right": right, "metric_icon": metric_icon, "metric_text": metric_text, "bar": bar_d}


static func _rocket_silo(info: Dictionary, state: String, options: Dictionary) -> Dictionary:
	var rk: Dictionary = info.get("rk", {}) if info.get("rk") is Dictionary else {}
	var parts := int(rk.get("p", 0))
	var need := int(rk.get("n", 0))
	var rstatus := str(rk.get("s", ""))
	var cargo := _inv_items(info, "rocket")
	var ready_phase := (need > 0 and parts >= need) or rstatus in ["rocket_ready", "launch_started", "doors_opening", "doors_opened", "rocket_rising"] or not cargo.is_empty()
	if ready_phase:
		var left_name := str(cargo[0][0]) if cargo.size() == 1 else "rocket-silo"
		var left_badge := "Auto" if int(rk.get("a", 0)) == 1 else "Ready"
		var left := [_icon_entry(left_name, left_badge)]
		var right := _inv_top_icons(info, ["rocket"], 4, options)
		var used_w := int(rk.get("w", 0))
		var lift_w := maxi(1, int(rk.get("l", 1000000)))
		var lbl := Kit.pretty(rstatus.replace("_", "-")) if rstatus != "" else "Rocket ready"
		var frac := clampf(float(used_w) / float(lift_w), 0.0, 1.0) if used_w > 0 else 1.0
		var bar_d := _bar(frac, lbl, GREEN if state != "power" else RED, used_w > 0)
		return {"left": left, "right": right, "metric_icon": "signal-stack-size", "metric_text": ("%s/%s" % [_fmt_weight(used_w), _fmt_weight(lift_w)]) if used_w > 0 else "", "bar": bar_d}
	var left := [_icon_entry("rocket-part", ("%d/%d" % [parts, need]) if need > 0 else "")]
	var right: Array = []
	for item in (info.get("io", {}) as Dictionary).get("i", []):
		if item is Array and (item as Array).size() >= 3 and right.size() < 4:
			var iname := str(item[1])
			right.append(_icon_entry(iname, Kit.count_text(_inv_count(info, "input", iname)) if options.input_counts else ""))
	var speed_v := int(info.get("cs", 1000)) / 1000.0
	var bar_d: Dictionary
	if need > 0:
		bar_d = _bar(clampf(float(parts) / float(need), 0.0, 1.0), "%d / %d" % [parts, need], GREEN if state != "power" else RED, true)
	elif info.has("pr") and int(info.get("ms", 0)) > 0:
		var ms := int(info["ms"])
		bar_d = _bar(int(info["pr"]) / 1000.0, String.num(ms / 1000.0, 1).trim_suffix(".0") + " s", STATE_COLORS.get(state, GREEN), true, "", true, true)
	else:
		bar_d = _bar(0.0, short_status(info, state), YELLOW, false)
	return {"left": left, "right": right, "metric_icon": "signal-speed", "metric_text": String.num(speed_v, 2).trim_suffix(".0") + "×", "bar": bar_d}


static func _mining_drill(info: Dictionary, state: String, stats: Dictionary, options: Dictionary) -> Dictionary:
	var io: Dictionary = info.get("io", {}) if info.get("io") is Dictionary else {}
	var io_o: Array = io.get("o", [])
	var io_i: Array = io.get("i", [])
	var md: Dictionary = info.get("md", {}) if info.get("md") is Dictionary else {}
	var is_pumpjack := false
	var left: Array = []
	if not io_o.is_empty():
		var p: Array = io_o[0]
		is_pumpjack = str(p[0]) == "fluid"
		left.append(_icon_entry(str(p[1]), rate_badge(int(p[2])) if options.output_counts else ""))
	else:
		left.append(_icon_entry("electric-mining-drill", ""))
	var right: Array = []
	for item in io_i:
		if item is Array and (item as Array).size() >= 3:
			right.append(_icon_entry(str(item[1]), _fluid_qty(info, str(item[1]), "input", options.capacity) if options.input_counts else ""))
	for st in _inv_items(info, "fuel"):
		if right.size() < 3:
			right.append(_icon_entry(str(st[0]), Kit.count_text(int(st[1])) if options.input_counts else ""))
	var metric_icon := "signal-mining"
	var metric_text := ""
	if is_pumpjack and md.has("y"):
		metric_text = "%d%%" % int(md["y"])
	elif md.has("a"):
		metric_text = Kit.count_text(int(md["a"]))
	elif info.has("cs"):
		metric_icon = "signal-speed"
		metric_text = rate_badge(int(info["cs"]))
	var bar_d: Dictionary
	if str(info.get("reason", "")) == "no_minable_resources":
		bar_d = _bar(0.0, "Depleted", YELLOW, false)
	elif info.has("pr") and int(info.get("ms", 0)) > 0:
		var ms := int(info["ms"])
		bar_d = _bar(int(info["pr"]) / 1000.0, String.num(ms / 1000.0, 2 if ms < 1000 else 1).trim_suffix(".0") + " s", STATE_COLORS.get(state, GREEN), true, "", true, true)
	elif info.has("bn"):
		bar_d = _bar(int(info["bn"]) / 1000.0, "Fuel", BURNING, true)
	else:
		bar_d = _bar(0.0 if state == "idle" else 1.0, short_status(info, state), STATE_COLORS.get(state, GREEN), false)
	return {"left": left, "right": right, "metric_icon": metric_icon, "metric_text": metric_text, "bar": bar_d}


static func _offshore_pump(info: Dictionary, state: String, options: Dictionary) -> Dictionary:
	var io_o: Array = (info.get("io", {}) as Dictionary).get("o", [])
	var box := _first_fluid(info, "output")
	if box.is_empty():
		box = _first_fluid(info)
	var fname := str(io_o[0][1]) if not io_o.is_empty() else str(box.get("fluid", "water"))
	var rate := int(io_o[0][2]) if not io_o.is_empty() else int(info.get("cs", 0))
	var amt := int(box.get("amount", 0))
	var cap := int(box.get("capacity", 0))
	var left := [_icon_entry(fname, rate_badge(rate) if (options.output_counts and rate > 0) else "")]
	var right: Array = []
	var metric_text := ("%s/%s" % [Kit.count_text(amt), Kit.count_text(cap)]) if cap > 0 else ""
	var frac := clampf(float(amt) / float(cap), 0.0, 1.0) if cap > 0 else (1.0 if state == "working" else 0.0)
	var bar_d := _bar(frac, short_status(info, state), STATE_COLORS.get(state, GREEN), cap > 0)
	return {"left": left, "right": right, "metric_icon": "signal-liquid", "metric_text": metric_text, "bar": bar_d}


static func _lab(info: Dictionary, state: String, proto_name: String, stats: Dictionary, ctx: Dictionary, options: Dictionary) -> Dictionary:
	var research := str(ctx.get("research", ""))
	var tech_tex: Texture2D = GuiAssets.tech_icon(research) if research != "" else null
	var drain := int(info.get("dr", 0))
	var left_badge := ("%d%%" % drain) if (drain > 0 and drain < 100) else ""
	var left := [_icon_entry(research if research != "" else proto_name, left_badge, "", tech_tex)]
	var right: Array = []
	for item in (info.get("io", {}) as Dictionary).get("i", []):
		if item is Array and (item as Array).size() >= 3 and right.size() < MAX_RIGHT:
			var iname := str(item[1])
			right.append(_icon_entry(iname, Kit.count_text(_inv_count(info, "input", iname)) if options.input_counts else ""))
	if right.is_empty():
		right = _inv_top_icons(info, ["input"], MAX_RIGHT, options)
	var speed_v := int(info["cs"]) / 1000.0 if info.has("cs") else float(stats.get("research", 0.0))
	var metric_text := (String.num(speed_v, 2).trim_suffix(".0") + "×") if speed_v > 0.0 else ""
	var bar_d: Dictionary
	if str(info.get("reason", "")) == "no_research_in_progress":
		bar_d = _bar(0.0, "No research", YELLOW, false)
	elif research != "":
		var prog := float(ctx.get("research_progress", int(info.get("pr", 0)) / 1000.0))
		bar_d = _bar(prog, short_name(research), STATE_COLORS.get(state, GREEN), true)
	elif info.has("pr") and int(info.get("ms", 0)) > 0:
		var ms := int(info["ms"])
		bar_d = _bar(int(info["pr"]) / 1000.0, String.num(ms / 1000.0, 1).trim_suffix(".0") + " s", STATE_COLORS.get(state, GREEN), true, "", true, true)
	else:
		bar_d = _bar(0.0, "No research", YELLOW, false)
	return {"left": left, "right": right, "metric_icon": "signal-speed", "metric_text": metric_text, "bar": bar_d}


static func _ag_tower(info: Dictionary, state: String, proto_name: String, options: Dictionary) -> Dictionary:
	var ag: Dictionary = info.get("ag", {}) if info.get("ag") is Dictionary else {}
	var planted := int(ag.get("p", 0))
	var ready := int(ag.get("r", 0))
	var avg_g := int(ag.get("g", 0)) / 1000.0
	var out_items := _inv_items(info, "output")
	var left_name := str(out_items[0][0]) if not out_items.is_empty() else (str(ag.get("n", proto_name)))
	var left := [_icon_entry(left_name, ("%d/%d" % [ready, planted]) if planted > 0 else "")]
	var right := _inv_top_icons(info, ["input", "output"], 4, options)
	var bar_lbl := ("%d/%d ready" % [ready, planted]) if planted > 0 else short_status(info, state)
	var bar_d := _bar(avg_g if planted > 0 else 0.0, bar_lbl, STATE_COLORS.get(state, GREEN), planted > 0)
	return {"left": left, "right": right, "metric_icon": "signal-clock", "metric_text": ("%d%%" % roundi(avg_g * 100.0)) if planted > 0 else "", "bar": bar_d}


static func _asteroid_collector(info: Dictionary, state: String, proto_name: String, options: Dictionary) -> Dictionary:
	var ac: Dictionary = info.get("ac", {}) if info.get("ac") is Dictionary else {}
	var used := int(ac.get("u", _total_inv_count(info, ["output"])))
	var cap := int(ac.get("c", 0))
	var arms := int(ac.get("a", 0))
	var left := [_icon_entry(proto_name, ("%d/%d" % [used, cap]) if cap > 0 else Kit.count_text(used))]
	var right: Array = []
	var seen := {}
	for st in _inv_items(info, "output"):
		if right.size() < 4:
			seen[str(st[0])] = true
			right.append(_icon_entry(str(st[0]), Kit.count_text(int(st[1])) if options.input_counts else ""))
	for fn in ac.get("f", []):
		var fs := str(fn)
		if not seen.has(fs) and right.size() < 4:
			right.append(_icon_entry(fs, "0" if options.input_counts else ""))
	var frac := clampf(float(used) / float(cap), 0.0, 1.0) if cap > 0 else 0.0
	var col: Color = ORANGE if (cap > 0 and used >= cap) else STATE_COLORS.get(state, GREEN)
	var lbl := "Full" if (cap > 0 and used >= cap) else (("%d / %d" % [used, cap]) if cap > 0 else short_status(info, state))
	return {"left": left, "right": right, "metric_icon": "signal-stack-size", "metric_text": ("%d arms" % arms) if arms > 0 else "", "bar": _bar(frac, lbl, col, cap > 0)}


static func _thruster(info: Dictionary, state: String, proto_name: String, stats: Dictionary, options: Dictionary) -> Dictionary:
	var fuel_amt := 0
	var fuel_cap := 0
	var ox_amt := 0
	var ox_cap := 0
	for box in info.get("fl", []):
		if box is Dictionary:
			var fn := str(box.get("fluid", ""))
			if "oxidizer" in fn:
				ox_amt += int(box.get("amount", 0))
				ox_cap += int(box.get("capacity", 0))
			else:
				fuel_amt += int(box.get("amount", 0))
				fuel_cap += int(box.get("capacity", 0))
	var f_frac := clampf(float(fuel_amt) / float(fuel_cap), 0.0, 1.0) if fuel_cap > 0 else 0.0
	var o_frac := clampf(float(ox_amt) / float(ox_cap), 0.0, 1.0) if ox_cap > 0 else 0.0
	var throttle := minf(f_frac, o_frac)
	var th_min: Array = stats.get("th_min", []) if stats.get("th_min") is Array else []
	var th_max: Array = stats.get("th_max", []) if stats.get("th_max") is Array else []
	var eff := 1.0
	if th_min.size() >= 3 and th_max.size() >= 3 and throttle > 0.0:
		var t := clampf((throttle - float(th_min[0])) / maxf(0.01, float(th_max[0]) - float(th_min[0])), 0.0, 1.0)
		eff = lerpf(float(th_min[2]), float(th_max[2]), t)
	var right: Array = [
		_icon_entry("thruster-fuel", ("%d%%" % roundi(f_frac * 100.0)) if options.input_counts else ""),
		_icon_entry("thruster-oxidizer", ("%d%%" % roundi(o_frac * 100.0)) if options.input_counts else ""),
	]
	var lbl := ("%d%% eff" % roundi(eff * 100.0)) if throttle > 0.0 else "No fuel"
	var col := GREEN if throttle >= 0.25 else (ORANGE if throttle > 0.0 else RED)
	return {"left": [_icon_entry(proto_name, "%d%%" % roundi(throttle * 100.0))], "right": right, "metric_icon": "signal-fire", "metric_text": "%d%%" % roundi(eff * 100.0), "bar": _bar(throttle, lbl, col, true)}


static func _resource(info: Dictionary, proto_name: String, stats: Dictionary, ctx: Dictionary, _options: Dictionary) -> Dictionary:
	var extra: Dictionary = ctx.get("extra", {}) if ctx.get("extra") is Dictionary else {}
	var amt := int(info.get("ra", extra.get("a", 0)))
	var is_inf := bool(stats.get("rinf", false))
	var norm := maxf(1.0, float(stats.get("rnormal", 1000)))
	var mine_list: Array = stats.get("mine", []) if stats.get("mine") is Array else []
	var prod_name := str(mine_list[0][1]) if (not mine_list.is_empty() and mine_list[0] is Array and (mine_list[0] as Array).size() >= 2) else proto_name
	var badge := ("%d%%" % roundi(amt / norm * 100.0)) if is_inf else Kit.count_text(amt)
	var right: Array = []
	var req := str(stats.get("fluid_req", ""))
	if req != "":
		right.append(_icon_entry(req, ""))
	var mtime := float(stats.get("mtime", 0.0))
	var metric_text := (String.num(mtime, 1).trim_suffix(".0") + " s") if mtime > 0.0 else ""
	var bar_d: Dictionary
	if is_inf:
		var ypct := roundi(amt / norm * 100.0)
		bar_d = _bar(clampf(ypct / 300.0, 0.0, 1.0), "Yield %d%%" % ypct, GREEN, false, "%d%%" % ypct)
	else:
		var lbl := "Requires " + Kit.pretty(req) if req != "" else short_name(proto_name)
		bar_d = _bar(clampf(amt / 5000.0, 0.08, 1.0), lbl, GREEN, false, Kit.count_text(amt))
	return {"left": [_icon_entry(prod_name, badge)], "right": right, "metric_icon": "signal-mining", "metric_text": metric_text, "bar": bar_d}


static func _boiler(info: Dictionary, state: String, proto_name: String, stats: Dictionary, _heat: Variant, options: Dictionary) -> Dictionary:
	var out_b := _first_fluid(info, "output")
	var in_b := _first_fluid(info, "input")
	var steam_t := int(out_b.get("temperature", 165))
	var temp_arr: Array = info.get("temp", []) if info.get("temp") is Array else []
	var is_he := not temp_arr.is_empty() or "heat" in proto_name
	var left := [_icon_entry(str(out_b.get("fluid", "steam")), _temp_badge(steam_t))]
	var right: Array = []
	if not in_b.is_empty():
		right.append(_icon_entry(str(in_b["fluid"]), _fluid_qty(info, str(in_b["fluid"]), "input", options.capacity) if options.input_counts else ""))
	for st in _inv_items(info, "fuel"):
		if right.size() < 3:
			right.append(_icon_entry(str(st[0]), Kit.count_text(int(st[1])) if options.input_counts else ""))
	var energy := float(stats.get("energy", 0.0))
	var metric_icon := "signal-thermometer-red" if is_he else "signal-fire"
	var metric_text := short_si(energy, "W") if energy > 0.0 else ""
	var bar_d: Dictionary
	if is_he and temp_arr.size() >= 2:
		var t_cur := int(temp_arr[0])
		var t_min := int(temp_arr[2]) if temp_arr.size() >= 3 else 500
		var cold := t_cur < t_min
		bar_d = _bar(_temp_norm(temp_arr), ("%d / %d°C" % [t_cur, t_min]) if cold else ("%d°C" % t_cur), YELLOW if cold else RED, true)
	elif info.has("bn"):
		bar_d = _bar(int(info["bn"]) / 1000.0, "Fuel", BURNING, true)
	else:
		bar_d = _bar(0.0, short_status(info, state), STATE_COLORS.get(state, GREEN), false)
	return {"left": left, "right": right, "metric_icon": metric_icon, "metric_text": metric_text, "bar": bar_d}


static func _generator(info: Dictionary, state: String, proto_name: String, stats: Dictionary, options: Dictionary) -> Dictionary:
	var pw: Dictionary = info.get("pw", {}) if info.get("pw") is Dictionary else {}
	var max_w := float(pw.get("max", stats.get("power", 0.0)))
	var out_w := float(pw.get("out", 0.0))
	var in_b := _first_fluid(info, "input")
	if in_b.is_empty():
		in_b = _first_fluid(info)
	var left := [_icon_entry(proto_name, short_si(out_w, "W") if options.output_counts else "")]
	var right: Array = []
	if not in_b.is_empty():
		right.append(_icon_entry(str(in_b["fluid"]), Kit.count_text(int(in_b.get("amount", 0))) if options.input_counts else ""))
	var frac := clampf(out_w / max_w, 0.0, 1.0) if max_w > 0.0 else 0.0
	var lbl := _temp_badge(int(in_b.get("temperature", 165))) if not in_b.is_empty() else short_status(info, state)
	return {"left": left, "right": right, "metric_icon": "signal-lightning", "metric_text": short_si(max_w, "W") if max_w > 0.0 else "", "bar": _bar(frac, lbl, STATE_COLORS.get(state, GREEN), max_w > 0.0)}


static func _burner_generator(info: Dictionary, state: String, proto_name: String, stats: Dictionary, options: Dictionary) -> Dictionary:
	var pw: Dictionary = info.get("pw", {}) if info.get("pw") is Dictionary else {}
	var max_w := float(pw.get("max", stats.get("power", 0.0)))
	var out_w := float(pw.get("out", 0.0))
	var left := [_icon_entry(proto_name, short_si(out_w, "W") if options.output_counts else "")]
	var right := _inv_top_icons(info, ["fuel", "burnt"], 3, options)
	var frac := clampf(out_w / max_w, 0.0, 1.0) if max_w > 0.0 else 0.0
	var lbl := ("Fuel %d%%" % roundi(int(info["bn"]) / 10.0)) if info.has("bn") else short_status(info, state)
	return {"left": left, "right": right, "metric_icon": "signal-lightning", "metric_text": short_si(max_w, "W") if max_w > 0.0 else "", "bar": _bar(frac, lbl, STATE_COLORS.get(state, GREEN), max_w > 0.0)}


static func _reactor(info: Dictionary, state: String, proto_name: String, stats: Dictionary, heat: Variant, options: Dictionary) -> Dictionary:
	var temp_arr: Array = info.get("temp", []) if info.get("temp") is Array else []
	var t_cur := int(temp_arr[0]) if not temp_arr.is_empty() else (int(heat) if heat != null else 15)
	var nb := int(info.get("nb", 0))
	var base_w := float(stats.get("energy", 40000000.0))
	var eff_w := base_w * (1.0 + nb / 1000.0)
	var left := [_icon_entry(proto_name, _temp_badge(t_cur))]
	var right := _inv_top_icons(info, ["fuel", "burnt"], 3, options)
	var metric_text := ("+%d%%" % roundi(nb / 10.0)) if nb > 0 else short_si(eff_w, "W")
	var bar_d: Dictionary
	if info.has("bn") and int(info["bn"]) > 0:
		bar_d = _bar(int(info["bn"]) / 1000.0, "Fuel", BURNING, true)
	elif temp_arr.size() >= 2:
		bar_d = _bar(_temp_norm(temp_arr), "%d / %d°C" % [t_cur, int(temp_arr[1])], RED, true)
	else:
		bar_d = _bar(0.0, short_status(info, state), YELLOW, false)
	return {"left": left, "right": right, "metric_icon": "signal-fire", "metric_text": metric_text, "bar": bar_d}


static func _fusion_reactor(info: Dictionary, state: String, _proto_name: String, stats: Dictionary, options: Dictionary) -> Dictionary:
	var out_b := _first_fluid(info, "output")
	var in_b := _first_fluid(info, "input")
	var plasma_t := int(out_b.get("temperature", 1000000))
	var nb := int(info.get("nb", 0))
	var base_w := float(stats.get("energy", 100000000.0))
	var left := [_icon_entry(str(out_b.get("fluid", "fusion-plasma")), _temp_badge(plasma_t))]
	var right: Array = []
	if not in_b.is_empty():
		right.append(_icon_entry(str(in_b["fluid"]), _fluid_qty(info, str(in_b["fluid"]), "input", options.capacity) if options.input_counts else ""))
	right.append_array(_inv_top_icons(info, ["fuel"], 2, options))
	var metric_text := ("+%d%%" % roundi(nb / 10.0)) if nb > 0 else short_si(base_w, "W")
	var bar_d: Dictionary
	if state == "power":
		bar_d = _bar(0.0, "No power", RED, false)
	elif info.has("bn"):
		bar_d = _bar(int(info["bn"]) / 1000.0, "Fuel", BURNING, true)
	else:
		bar_d = _bar(1.0 if state == "working" else 0.0, short_status(info, state), STATE_COLORS.get(state, GREEN), false)
	return {"left": left, "right": right, "metric_icon": "signal-fire", "metric_text": metric_text, "bar": bar_d}


static func _fusion_generator(info: Dictionary, state: String, proto_name: String, stats: Dictionary, options: Dictionary) -> Dictionary:
	var pw: Dictionary = info.get("pw", {}) if info.get("pw") is Dictionary else {}
	var max_w := float(pw.get("max", stats.get("power", 0.0)))
	var out_w := float(pw.get("out", 0.0))
	var in_b := _first_fluid(info, "input")
	var out_b := _first_fluid(info, "output")
	var left := [_icon_entry(proto_name, short_si(out_w, "W") if options.output_counts else "")]
	var right: Array = []
	if not in_b.is_empty():
		right.append(_icon_entry(str(in_b["fluid"]), Kit.count_text(int(in_b.get("amount", 0))) if options.input_counts else ""))
	if not out_b.is_empty():
		right.append(_icon_entry(str(out_b["fluid"]), Kit.count_text(int(out_b.get("amount", 0))) if options.input_counts else ""))
	var frac := clampf(out_w / max_w, 0.0, 1.0) if max_w > 0.0 else 0.0
	var lbl := _temp_badge(int(in_b.get("temperature", 1000000))) if not in_b.is_empty() else short_status(info, state)
	return {"left": left, "right": right, "metric_icon": "signal-lightning", "metric_text": short_si(max_w, "W") if max_w > 0.0 else "", "bar": _bar(frac, lbl, STATE_COLORS.get(state, GREEN), max_w > 0.0)}


static func _heat_pipe(info: Dictionary, proto_name: String, heat: Variant) -> Dictionary:
	var temp_arr: Array = info.get("temp", []) if info.get("temp") is Array else []
	var t_cur := int(temp_arr[0]) if not temp_arr.is_empty() else (int(heat) if heat != null else 15)
	var t_max := int(temp_arr[1]) if temp_arr.size() >= 2 else 1000
	var frac := clampf((float(t_cur) - 15.0) / maxf(1.0, float(t_max) - 15.0), 0.0, 1.0)
	return {"left": [_icon_entry(proto_name, _temp_badge(t_cur))], "right": [], "metric_icon": "signal-thermometer-red", "metric_text": _temp_badge(t_max), "bar": _bar(frac, "%d / %d°C" % [t_cur, t_max], RED, true)}


static func _heat_interface(info: Dictionary, proto_name: String, heat: Variant) -> Dictionary:
	var temp_arr: Array = info.get("temp", []) if info.get("temp") is Array else []
	var t_cur := int(temp_arr[0]) if not temp_arr.is_empty() else (int(heat) if heat != null else 15)
	var t_max := int(temp_arr[1]) if temp_arr.size() >= 2 else 1000
	var mode := _mode_glyph(str(info.get("hi", "at-least")))
	var frac := clampf((float(t_cur) - 15.0) / maxf(1.0, float(t_max) - 15.0), 0.0, 1.0)
	return {"left": [_icon_entry(proto_name, _temp_badge(t_cur))], "right": [_chip(mode, YELLOW)], "metric_icon": "signal-thermometer-red", "metric_text": _temp_badge(t_max), "bar": _bar(frac, "%d / %d°C" % [t_cur, t_max], RED, true)}


static func _solar_panel(info: Dictionary, _state: String, proto_name: String, stats: Dictionary) -> Dictionary:
	var pw: Dictionary = info.get("pw", {}) if info.get("pw") is Dictionary else {}
	var max_w := float(pw.get("max", stats.get("power", 60000.0)))
	var out_w := float(pw.get("out", 0.0))
	var frac := clampf(out_w / maxf(1.0, max_w), 0.0, 1.0)
	var sol := int(pw.get("sol", 1000))
	var lbl := ("%d%% solar" % roundi(sol / 10.0)) if sol != 1000 else ("Daylight" if out_w > 0.0 else "Night")
	return {"left": [_icon_entry(proto_name, short_si(out_w, "W"))], "right": [], "metric_icon": "signal-sun" if out_w > 0.0 else "signal-moon", "metric_text": short_si(max_w, "W"), "bar": _bar(frac, lbl, GREEN if out_w > 0.0 else GREY, true)}


static func _accumulator(info: Dictionary, _state: String, proto_name: String, _stats: Dictionary, ctx: Dictionary) -> Dictionary:
	var pw: Dictionary = info.get("pw", {}) if info.get("pw") is Dictionary else {}
	var cur := float(pw.get("e", 0.0))
	var cap := maxf(1.0, float(pw.get("b", 5000000.0)))
	var frac := clampf(cur / cap, 0.0, 1.0)
	var icon := "signal-battery-full" if frac >= 0.75 else ("signal-battery-mid-level" if frac >= 0.25 else "signal-battery-low")
	var net_w := float(ctx.get("accum_w", 0.0))
	var reason := str(info.get("reason", ""))
	var lbl := "Full" if (frac >= 0.999 or reason == "fully_charged") else ("Empty" if frac <= 0.001 else "Standby")
	if net_w > 500.0:
		lbl = "Charging +" + short_si(net_w, "W")
	elif net_w < -500.0:
		lbl = "Discharging " + short_si(net_w, "W")
	elif reason == "charging":
		lbl = "Charging"
	elif reason == "discharging":
		lbl = "Discharging"
	return {"left": [_icon_entry(proto_name, short_si(cur, "J"))], "right": [], "metric_icon": icon, "metric_text": short_si(cap, "J"), "bar": _bar(frac, lbl, GREEN, true)}


static func _lightning_attractor(info: Dictionary, state: String, proto_name: String, stats: Dictionary) -> Dictionary:
	var pw: Dictionary = info.get("pw", {}) if info.get("pw") is Dictionary else {}
	var cur := float(pw.get("e", 0.0))
	var cap := maxf(1.0, float(pw.get("b", 500000000.0)))
	var frac := clampf(cur / cap, 0.0, 1.0)
	var la: Array = info.get("la", []) if info.get("la") is Array else []
	var rng := int(la[0]) if la.size() >= 1 else roundi(float(stats.get("lrange", 0.0)))
	var eff := roundi(int(la[1]) / 10.0) if la.size() >= 2 else roundi(float(stats.get("leff", 0.0)) * 100.0)
	var lbl := ("%dt · %d%%" % [rng, eff]) if rng > 0 else short_status(info, state)
	return {"left": [_icon_entry(proto_name, short_si(cur, "J"))], "right": [], "metric_icon": "signal-lightning", "metric_text": short_si(cap, "J"), "bar": _bar(frac, lbl, GREEN if cur > 0.0 else YELLOW, true)}


static func _eei(info: Dictionary, state: String, proto_name: String, _stats: Dictionary) -> Dictionary:
	var pw: Dictionary = info.get("pw", {}) if info.get("pw") is Dictionary else {}
	var out_w := float(pw.get("out", 0.0))
	var in_w := float(pw.get("in", 0.0))
	var cur := float(pw.get("e", 0.0))
	var cap := float(pw.get("b", 0.0))
	var badge := ("+" + short_si(out_w, "W")) if out_w > in_w else (("-" + short_si(in_w, "W")) if in_w > 0.0 else short_si(cur, "J"))
	var frac := clampf(cur / cap, 0.0, 1.0) if cap > 0.0 else 1.0
	var lbl := "Out %s · In %s" % [short_si(out_w, "W"), short_si(in_w, "W")] if (out_w > 0.0 or in_w > 0.0) else short_status(info, state)
	return {"left": [_icon_entry(proto_name, badge)], "right": [], "metric_icon": "signal-lightning", "metric_text": short_si(cap, "J") if cap > 0.0 else "", "bar": _bar(frac, lbl, GREEN if state == "working" else YELLOW, cap > 0.0)}


static func _electric_pole(info: Dictionary, proto_name: String, _stats: Dictionary) -> Dictionary:
	var en: Dictionary = info.get("en", {}) if info.get("en") is Dictionary else {}
	if en.is_empty():
		return {"left": [_icon_entry(proto_name, "")], "right": [], "metric_icon": "signal-lightning", "metric_text": "", "bar": _bar(0.0, "Unconnected", GREY, false)}
	var sat := clampf(int(en.get("sat", 0)) / 1000.0, 0.0, 1.0)
	var dem := float(en.get("dem", 0.0))
	var prod := float(en.get("prod", 0.0))
	var cap := float(en.get("cap", 0.0))
	var ae := float(en.get("ae", 0.0))
	var ac := float(en.get("ac", 0.0))
	var load_w := prod if (en.has("prod") and prod > 0.0 and sat >= 0.99) else dem
	var load_frac := clampf(load_w / cap, 0.0, 1.0) if cap > 0.0 else (1.0 if dem > 0.0 else 0.0)
	var right: Array = []
	if ac > 0.0:
		right.append(_icon_entry("accumulator", "%d%%" % roundi(ae / ac * 100.0)))
	var bar_frac := 1.0 if sat < 0.99 else load_frac
	var col := RED if sat < 0.5 else (ORANGE if (sat < 0.99 or load_frac >= 0.95) else (YELLOW if load_frac >= 0.80 else GREEN))
	var lbl := "%s / %s" % [short_si(load_w, "W"), short_si(cap, "W")]
	return {"left": [_icon_entry(proto_name, "%d%%" % roundi(sat * 100.0))], "right": right, "metric_icon": "signal-lightning", "metric_text": short_si(load_w, "W"), "bar": _bar(bar_frac, lbl, col, true)}


static func _pipe(info: Dictionary, kind: String, proto_name: String, ctx: Dictionary, options: Dictionary) -> Dictionary:
	var ox := int(info.get("ox", 0)) == 1
	var pl: Array = info.get("pl", []) if info.get("pl") is Array else []
	var ip: Array = info.get("ip", []) if info.get("ip") is Array else []
	var rows: Array = ctx.get("fluid_rows", []) if ctx.get("fluid_rows") is Array else []
	if rows.is_empty() and not ip.is_empty():
		rows = [{"fluid": str(ip[0]), "amount": int(ip[1]), "capacity": 100, "temp": int(ip[2])}]
	var row: Dictionary = rows[0] if not rows.is_empty() else {}
	var fname := str(row.get("fluid", ""))
	var amt := int(row.get("amount", 0))
	var cap := int(row.get("capacity", 0))
	var temp := int(row.get("temp", 15))
	var left_name := fname if fname != "" else proto_name
	var left_badge := "!" if (fname == "" and ox) else (("%s/%s" % [Kit.count_text(amt), Kit.count_text(cap)]) if (options.capacity and cap > 0 and fname != "") else (Kit.count_text(amt) if fname != "" else ""))
	var right: Array = []
	if not ip.is_empty():
		right.append(_chip(_mode_glyph(str(ip[3])) + " %d%%" % int(ip[1]), YELLOW))
	if temp != 15 or options.temperature:
		right.append(_chip("%d°C" % temp, ORANGE if temp > 100 else Color.WHITE))
	var metric_icon := "signal-alert" if ox else "signal-liquid"
	var metric_text := ("%d/%d" % [int(pl[0]), int(pl[1])]) if pl.size() >= 2 else ""
	var frac := 1.0 if ox else (clampf(float(amt) / float(cap), 0.0, 1.0) if cap > 0 else 0.0)
	var lbl := ("Overextended %d/%d" % [int(pl[0]), int(pl[1])]) if (ox and pl.size() >= 2) else (("Overextended" if ox else (("%s / %s" % [Kit.count_text(amt), Kit.count_text(cap)]) if cap > 0 else Kit.pretty(kind))))
	return {"left": [_icon_entry(left_name, left_badge)], "right": right, "metric_icon": metric_icon, "metric_text": metric_text, "bar": _bar(frac, lbl, RED if ox else GREEN, cap > 0 or ox)}


static func _pump(info: Dictionary, state: String, proto_name: String, _stats: Dictionary, options: Dictionary) -> Dictionary:
	var max_f := int(info.get("cs", 1200000))
	var flow := int(info.get("pflow", 0))
	var pf := str(info.get("pf", ""))
	var box := _first_fluid(info)
	var left_name := pf if pf != "" else str(box.get("fluid", proto_name))
	var right: Array = []
	if pf != "":
		right.append(_icon_entry(pf, "FLT"))
	var frac := clampf(float(flow) / maxf(1.0, float(max_f)), 0.0, 1.0)
	var lbl := ("%s / %s" % [rate_badge(flow), rate_badge(max_f)]) if flow > 0 else short_status(info, state)
	var col := RED if state == "power" else (GREEN if flow > 0 else YELLOW)
	return {"left": [_icon_entry(left_name, rate_badge(flow) if (options.output_counts and flow > 0) else "")], "right": right, "metric_icon": "signal-speed", "metric_text": rate_badge(max_f), "bar": _bar(frac, lbl, col, flow > 0)}


static func _container(info: Dictionary, kind: String, proto_name: String, stats: Dictionary, options: Dictionary) -> Dictionary:
	var total := _total_inv_count(info, ["chest"])
	var left_badge := ("#%d" % int(info["lc_id"])) if (kind == "linked-container" and info.has("lc_id")) else Kit.count_text(total)
	var right := _inv_top_icons(info, ["chest"], MAX_RIGHT, options)
	var bar_d := _slot_bar(info, int(stats.get("inv", 0)))
	if kind == "infinity-container" and str(bar_d["label"]) == "":
		bar_d["label"] = "Infinity chest"
	return {"left": [_icon_entry(proto_name, left_badge)], "right": right, "metric_icon": "", "metric_text": "", "bar": bar_d}


static func _logistic_container(info: Dictionary, proto_name: String, stats: Dictionary, ctx: Dictionary, options: Dictionary) -> Dictionary:
	var ln: Dictionary = info.get("ln", {}) if info.get("ln") is Dictionary else {}
	var extra: Dictionary = ctx.get("extra", {}) if ctx.get("extra") is Dictionary else {}
	var nid := int(ln.get("id", 0))
	var badge := ("#%d" % nid) if nid > 0 else "!"
	var right: Array = []
	var flt := str(ln.get("f", ""))
	if flt == "" and extra.get("ai") is Array and (extra["ai"] as Array).size() >= 2:
		flt = str(extra["ai"][1])
	if flt != "" and str(ln.get("mode", "")) == "storage":
		right.append(_icon_entry(flt, "FLT", str(ln.get("fq", ""))))
	right.append_array(_inv_top_icons(info, ["chest", "trash"], MAX_RIGHT - right.size(), options))
	var bar_d := _slot_bar(info, int(stats.get("inv", 0)))
	if nid == 0:
		bar_d["color"] = RED
		bar_d["label"] = "No network"
	return {"left": [_icon_entry(proto_name, badge)], "right": right, "metric_icon": "", "metric_text": "", "bar": bar_d}


static func _roboport(info: Dictionary, state: String, proto_name: String, options: Dictionary) -> Dictionary:
	var ln: Dictionary = info.get("ln", {}) if info.get("ln") is Dictionary else {}
	var nid := int(ln.get("id", 0))
	var stationed := _total_inv_count(info, ["robots"])
	var badge := Kit.count_text(stationed) if stationed > 0 else (("#%d" % nid) if nid > 0 else "!")
	var right: Array = []
	if ln.get("log") is Array and (ln["log"] as Array).size() >= 2:
		right.append(_icon_entry("logistic-robot", "%s/%s" % [Kit.count_text(int(ln["log"][0])), Kit.count_text(int(ln["log"][1]))]))
	if ln.get("con") is Array and (ln["con"] as Array).size() >= 2:
		right.append(_icon_entry("construction-robot", "%s/%s" % [Kit.count_text(int(ln["con"][0])), Kit.count_text(int(ln["con"][1]))]))
	var rep := _inv_count(info, "repair", "repair-pack")
	if rep > 0:
		right.append(_icon_entry("repair-pack", Kit.count_text(rep) if options.input_counts else ""))
	var ch_text := ""
	if ln.get("ch") is Array and (ln["ch"] as Array).size() >= 2:
		var ch0 := int(ln["ch"][0])
		var ch1 := int(ln["ch"][1])
		if ch0 > 0 or ch1 > 0:
			ch_text = "%d (+%d)" % [ch0, ch1] if ch1 > 0 else "%d chg" % ch0
	var el: Dictionary = info.get("el", {}) if info.get("el") is Dictionary else {}
	var has_buf := float(el.get("b", 0.0)) > 0.0
	var frac := clampf(float(el.get("e", 0.0)) / float(el["b"]), 0.0, 1.0) if has_buf else (1.0 if (nid > 0 and state != "power") else 0.0)
	var metric_text := ch_text if ch_text != "" else (short_si(float(el.get("e", 0.0)), "J") if has_buf else "")
	var nname := str(ln.get("name", ""))
	var lbl := nname if nname != "" else ("No network" if nid == 0 else ("Charging" if ch_text != "" else short_status(info, state)))
	var col := RED if (state == "power" or nid == 0) else (YELLOW if (has_buf and frac < 0.5) else GREEN)
	return {"left": [_icon_entry(proto_name, badge)], "right": right, "metric_icon": "signal-lightning" if metric_text != "" else "", "metric_text": metric_text, "bar": _bar(frac, lbl, col, has_buf)}


static func _cargo_pad(info: Dictionary, proto_name: String, stats: Dictionary, options: Dictionary) -> Dictionary:
	var right := _inv_top_icons(info, ["chest"], MAX_RIGHT, options)
	var bar_d := _slot_bar(info, int(stats.get("inv", 0)))
	var slots: Array = info.get("slots", []) if info.get("slots") is Array else []
	var badge := str(int(slots[2])) if slots.size() >= 3 else ""
	return {"left": [_icon_entry(proto_name, badge)], "right": right, "metric_icon": "", "metric_text": "", "bar": bar_d}


static func _platform_hub(info: Dictionary, proto_name: String, stats: Dictionary, options: Dictionary) -> Dictionary:
	var plat: Dictionary = info.get("plat", {}) if info.get("plat") is Dictionary else {}
	var loc := str(plat.get("loc", ""))
	var to := str(plat.get("to", ""))
	var sp := int(plat.get("sp", 0))
	var right := _inv_top_icons(info, ["chest"], 4, options)
	var bar_d := _slot_bar(info, int(stats.get("inv", 0)), BLUE if to != "" else GREEN)
	if to != "" and plat.has("d"):
		bar_d = _bar(int(plat["d"]) / 1000.0, "%s → %s" % [Kit.pretty(loc), Kit.pretty(to)], BLUE, true)
	return {"left": [_icon_entry(loc if loc != "" else proto_name, "")], "right": right, "metric_icon": "signal-speed" if sp > 0 else "", "metric_text": ("%d km/s" % sp) if sp > 0 else "", "bar": bar_d}


static func _cargo_bay(info: Dictionary, proto_name: String, _options: Dictionary) -> Dictionary:
	var owner := str(info.get("bay", ""))
	if owner == "":
		return {"left": [_icon_entry(proto_name, "")], "right": [], "metric_icon": "signal-alert", "metric_text": "", "bar": _bar(0.0, "Unconnected", YELLOW, false)}
	var bar_d := _slot_bar(info, 0)
	if str(bar_d["label"]) == "":
		bar_d["label"] = short_name(owner)
	return {"left": [_icon_entry(proto_name, "+20")], "right": [_icon_entry(owner, "")], "metric_icon": "", "metric_text": "", "bar": bar_d}


static func _inserter(info: Dictionary, state: String, proto_name: String, stats: Dictionary, ctx: Dictionary, options: Dictionary) -> Dictionary:
	var ins: Dictionary = info.get("ins", {}) if info.get("ins") is Dictionary else {}
	var extra: Dictionary = ctx.get("extra", {}) if ctx.get("extra") is Dictionary else {}
	var cap := int(ins.get("ov", ins.get("cap", 0)))
	var badge := ("×%d%s" % [cap, "*" if ins.has("ov") else ""]) if cap > 0 else ""
	var right: Array = []
	if info.get("held") is Array and (info["held"] as Array).size() >= 2:
		var h: Array = info["held"]
		right.append(_icon_entry(str(h[0]), Kit.count_text(int(h[1])), str(h[2]) if h.size() > 2 else ""))
	if extra.get("ai") is Array:
		var ai: Array = extra["ai"]
		if ai.size() >= 2:
			right.append(_icon_entry(str(ai[1]), "DENY" if str(ins.get("fm", "")) == "blacklist" else "FLT"))
		if ai.size() >= 3 and ai[2] is Array:
			for f in ai[2]:
				if right.size() < 4:
					right.append(_icon_entry(str(f), ""))
	right.append_array(_inv_top_icons(info, ["fuel"], MAX_RIGHT - right.size(), options))
	var rot := float(stats.get("rot", 0.0))
	var bar_d: Dictionary
	if info.has("bn"):
		bar_d = _bar(int(info["bn"]) / 1000.0, "Fuel", BURNING, true)
	elif state == "power":
		bar_d = _bar(0.0, "No power", RED, false)
	else:
		var sp := str(ins.get("sp", ""))
		var lbl := Kit.pretty(sp.replace("_", "-")) if sp != "" else short_status(info, state)
		bar_d = _bar(1.0 if state == "working" else 0.0, lbl, STATE_COLORS.get(state, GREEN), false)
	return {"left": [_icon_entry(proto_name, badge)], "right": right, "metric_icon": "signal-speed", "metric_text": (String.num(rot, 0) + "°/s") if rot > 0.0 else "", "bar": bar_d}


static func _loader(info: Dictionary, proto_name: String, stats: Dictionary, ctx: Dictionary) -> Dictionary:
	var lt := str(info.get("lt", "o"))
	var extra: Dictionary = ctx.get("extra", {}) if ctx.get("extra") is Dictionary else {}
	var right: Array = []
	if extra.get("ai") is Array and (extra["ai"] as Array).size() >= 2:
		right.append(_icon_entry(str(extra["ai"][1]), "FLT"))
	var bspeed := float(stats.get("belt", 0.0))
	var sp_txt := (String.num(bspeed, 1).trim_suffix(".0") + "/s") if bspeed > 0.0 else ""
	var is_in := lt == "i"
	return {"left": [_icon_entry(proto_name, "IN" if is_in else "OUT")], "right": right, "metric_icon": "signal-speed", "metric_text": sp_txt, "bar": _bar(1.0, "Input" if is_in else "Output", BLUE if is_in else GREEN, false, sp_txt)}


static func _belt(_info: Dictionary, proto_name: String, stats: Dictionary, ctx: Dictionary) -> Dictionary:
	var extra: Dictionary = ctx.get("extra", {}) if ctx.get("extra") is Dictionary else {}
	var bspeed := float(stats.get("belt", 0.0))
	var sp_txt := (String.num(bspeed, 1).trim_suffix(".0") + "/s") if bspeed > 0.0 else ""
	var right: Array = []
	if extra.has("r") or extra.has("g"):
		right.append(_chip("Circuit", YELLOW))
	var frozen := bool(ctx.get("frozen", false))
	return {"left": [_icon_entry(proto_name, sp_txt)], "right": right, "metric_icon": "signal-speed", "metric_text": sp_txt, "bar": _bar(1.0, "Frozen" if frozen else "Transport belt", BLUE if frozen else GREEN, false, sp_txt)}


static func _underground_belt(info: Dictionary, proto_name: String, stats: Dictionary, ctx: Dictionary) -> Dictionary:
	var extra: Dictionary = ctx.get("extra", {}) if ctx.get("extra") is Dictionary else {}
	var is_in := str(extra.get("u", "i")) != "o"
	var ug: Array = info.get("ug", []) if info.get("ug") is Array else []
	var connected := int(ug[0]) == 1 if ug.size() >= 1 else false
	var dist := int(ug[1]) if ug.size() >= 2 else 0
	var maxd := int(ug[2]) if ug.size() >= 3 else int(stats.get("under", 0))
	var bspeed := float(stats.get("belt", 0.0))
	var sp_txt := (String.num(bspeed, 1).trim_suffix(".0") + "/s") if bspeed > 0.0 else ""
	var d_txt := ("%d/%d" % [dist, maxd]) if (connected and maxd > 0) else ("No pair" if not ug.is_empty() else "")
	var frac := clampf(float(dist) / maxf(1.0, float(maxd)), 0.0, 1.0) if (connected and maxd > 0) else 0.0
	var col := GREEN if connected else (RED if not ug.is_empty() else GREY)
	var lbl := ("Connected %d/%d" % [dist, maxd]) if (connected and maxd > 0) else ("No exit" if not ug.is_empty() else short_name(proto_name))
	return {"left": [_icon_entry(proto_name, "IN" if is_in else "OUT")], "right": [], "metric_icon": "signal-speed", "metric_text": sp_txt, "bar": _bar(frac, lbl, col, false, d_txt)}


static func _splitter(_info: Dictionary, proto_name: String, stats: Dictionary, ctx: Dictionary) -> Dictionary:
	var extra: Dictionary = ctx.get("extra", {}) if ctx.get("extra") is Dictionary else {}
	var spr := str(extra.get("spr", ""))
	var flt := str(extra["ai"][1]) if (extra.get("ai") is Array and (extra["ai"] as Array).size() >= 2) else ""
	var in_p := spr.substr(0, 1) if spr.length() >= 1 else "n"
	var out_p := spr.substr(1, 1) if spr.length() >= 2 else "n"
	var right: Array = []
	if in_p in ["l", "r"]:
		right.append(_chip("IN " + in_p.to_upper(), YELLOW))
	if out_p in ["l", "r"]:
		right.append(_chip("OUT " + out_p.to_upper(), GREEN))
	if flt != "":
		right.append(_icon_entry(flt, "FLT"))
	var bspeed := float(stats.get("belt", 0.0))
	var sp_txt := (String.num(bspeed, 1).trim_suffix(".0") + "/s") if bspeed > 0.0 else ""
	var lbl := ("Out " + out_p.to_upper() + (": " + short_name(flt) if flt != "" else "")) if out_p in ["l", "r"] else ("Filter: " + short_name(flt) if flt != "" else "Balanced")
	return {"left": [_icon_entry(flt if flt != "" else proto_name, out_p.to_upper() if out_p in ["l", "r"] else "")], "right": right, "metric_icon": "signal-speed", "metric_text": sp_txt, "bar": _bar(1.0, lbl, GREEN, false, sp_txt)}


static func _linked_belt(info: Dictionary, proto_name: String, stats: Dictionary, ctx: Dictionary) -> Dictionary:
	var extra: Dictionary = ctx.get("extra", {}) if ctx.get("extra") is Dictionary else {}
	var is_in := str(extra.get("u", "i")) != "o"
	var ug: Array = info.get("ug", []) if info.get("ug") is Array else []
	var linked := int(ug[0]) == 1 if ug.size() >= 1 else false
	var bspeed := float(stats.get("belt", 0.0))
	var sp_txt := (String.num(bspeed, 1).trim_suffix(".0") + "/s") if bspeed > 0.0 else ""
	return {"left": [_icon_entry(proto_name, "IN" if is_in else "OUT")], "right": [], "metric_icon": "signal-speed", "metric_text": sp_txt, "bar": _bar(1.0 if linked else 0.0, "Linked" if linked else "Unlinked", GREEN if linked else RED, false, sp_txt)}


static func _train_stop(info: Dictionary, proto_name: String, ctx: Dictionary) -> Dictionary:
	var extra: Dictionary = ctx.get("extra", {}) if ctx.get("extra") is Dictionary else {}
	var ts: Dictionary = info.get("ts", {}) if info.get("ts") is Dictionary else {}
	var name := str(extra.get("n", proto_name))
	var cnt := int(ts.get("c", 0))
	var lim := int(ts.get("lim", -1))
	var pri := int(ts.get("pri", 50))
	var badge := ("P:%d" % pri) if pri != 50 else ""
	var lim_txt := ("%d/%d" % [cnt, lim]) if lim >= 0 else ("%d/∞" % cnt)
	var frac := clampf(float(cnt) / maxf(1.0, float(lim)), 0.0, 1.0) if lim > 0 else (1.0 if cnt > 0 else 0.0)
	var col := RED if lim == 0 else (ORANGE if (lim > 0 and cnt >= lim) else GREEN)
	var lbl := name if name.length() <= 24 else name.substr(0, 23) + "…"
	var status_lbl := "Disabled" if str(info.get("reason", "")) == "disabled_by_control_behavior" else ("Full" if (lim > 0 and cnt >= lim) else ("Open" if lim != 0 else "Closed"))
	return {"left": [_icon_entry(proto_name, badge)], "right": [_chip(lbl)], "metric_icon": "", "metric_text": "", "bar": _bar(frac, status_lbl, col, false, lim_txt)}


static func _rail_signal(info: Dictionary, kind: String, proto_name: String, ctx: Dictionary) -> Dictionary:
	var sig := str(info.get("sig", ""))
	var wk := int(ctx.get("working", 0))
	var dot_col := "green"
	var bar_col := GREEN
	var lbl := "Open"
	if sig == "reserved_by_circuit_network":
		dot_col = "red"; bar_col = RED; lbl = "Circuit red"
	elif sig == "closed" or (sig == "" and wk == 3):
		dot_col = "red"; bar_col = RED; lbl = "Blocked"
	elif sig == "reserved" or (sig == "" and wk == 2):
		dot_col = "yellow"; bar_col = YELLOW; lbl = "Reserved"
	elif sig == "half_open" or (sig == "" and wk == 4):
		dot_col = "blue"; bar_col = BLUE; lbl = "Partial"
	elif str(info.get("reason", "")) == "not_connected_to_rail":
		dot_col = "yellow"; bar_col = RED; lbl = "Unconnected"
	var dot := GuiAssets.status_dot(dot_col)
	var right := [_icon_entry("dot_" + dot_col, "", "", dot)]
	var tag := "Chain" if kind == "rail-chain-signal" else "Block"
	return {"left": [_icon_entry(proto_name, "")], "right": right, "metric_icon": "", "metric_text": "", "bar": _bar(1.0, lbl, bar_col, false, tag)}


static func _locomotive(info: Dictionary, state: String, proto_name: String, ctx: Dictionary, options: Dictionary) -> Dictionary:
	var spd := _train_speed_kmh(ctx)
	var right := _inv_top_icons(info, ["fuel", "burnt"], 3, options)
	var dest := _train_label(ctx)
	var bar_d := _bar(int(info["bn"]) / 1000.0, dest if dest != "" else "Fuel", BURNING, true) if info.has("bn") else _bar(0.0 if state == "idle" else 1.0, dest if dest != "" else short_status(info, state), STATE_COLORS.get(state, GREEN), false)
	return {"left": [_icon_entry(proto_name, "")], "right": right, "metric_icon": "signal-speed" if spd > 0 else "", "metric_text": ("%d km/h" % spd) if spd > 0 else "", "bar": bar_d}


static func _cargo_wagon(info: Dictionary, proto_name: String, stats: Dictionary, ctx: Dictionary, options: Dictionary) -> Dictionary:
	var total := _total_inv_count(info, ["cargo"])
	var right := _inv_top_icons(info, ["cargo"], 5, options)
	var dest := _train_label(ctx)
	var bar_d := _slot_bar(info, int(stats.get("inv", 40)))
	if dest != "":
		bar_d["label"] = dest
	return {"left": [_icon_entry(proto_name, Kit.count_text(total))], "right": right, "metric_icon": "", "metric_text": "", "bar": bar_d}


static func _fluid_wagon(info: Dictionary, proto_name: String, ctx: Dictionary, options: Dictionary) -> Dictionary:
	var box := _first_fluid(info)
	if box.is_empty():
		var rows: Array = ctx.get("fluid_rows", []) if ctx.get("fluid_rows") is Array else []
		if not rows.is_empty():
			box = rows[0]
	var fname := str(box.get("fluid", ""))
	var amt := int(box.get("amount", 0))
	var cap := int(box.get("capacity", 50000))
	var frac := clampf(float(amt) / maxf(1.0, float(cap)), 0.0, 1.0)
	var dest := _train_label(ctx)
	var lbl := dest if dest != "" else ("%s / %s" % [Kit.count_text(amt), Kit.count_text(cap)])
	return {"left": [_icon_entry(fname if fname != "" else proto_name, Kit.count_text(amt) if options.output_counts else "")], "right": [], "metric_icon": "signal-liquid", "metric_text": Kit.count_text(cap), "bar": _bar(frac, lbl, GREEN if amt > 0 else GREY, true)}


static func _artillery_wagon(info: Dictionary, proto_name: String, ctx: Dictionary, options: Dictionary) -> Dictionary:
	var shells := _inv_count(info, "ammo", "artillery-shell")
	var tur: Dictionary = info.get("tur", {}) if info.get("tur") is Dictionary else {}
	var cap := maxi(1, int(tur.get("cap", 100)))
	var auto := int(tur.get("auto", 1)) == 1
	var right := [_icon_entry("artillery-shell", Kit.count_text(shells) if options.input_counts else "")]
	var dest := _train_label(ctx)
	return {"left": [_icon_entry(proto_name, Kit.count_text(shells))], "right": right, "metric_icon": "signal-check" if auto else "signal-deny", "metric_text": "Auto" if auto else "Manual", "bar": _bar(clampf(float(shells) / float(cap), 0.0, 1.0), dest if dest != "" else ("%d / %d" % [shells, cap]), GREEN if shells > 0 else RED, true)}


static func _vehicle(info: Dictionary, _kind: String, proto_name: String, stats: Dictionary, ctx: Dictionary, options: Dictionary) -> Dictionary:
	var hp_f := _hp_frac(info, ctx)
	var lbl_name := str(info.get("lbl", ""))
	var left_badge := ("%d%%" % roundi(hp_f * 100.0)) if hp_f < 0.99 else ""
	var right := _inv_top_icons(info, ["fuel", "ammo", "trunk"], 5, options)
	var bar_d: Dictionary
	if info.has("bn"):
		bar_d = _bar(int(info["bn"]) / 1000.0, lbl_name if lbl_name != "" else "Fuel", BURNING, true)
	else:
		bar_d = _slot_bar(info, int(stats.get("inv", 0)))
		if lbl_name != "":
			bar_d["label"] = lbl_name
	return {"left": [_icon_entry(proto_name, left_badge)], "right": right, "metric_icon": "", "metric_text": "", "bar": bar_d}


static func _beacon(info: Dictionary, state: String, proto_name: String, _options: Dictionary) -> Dictionary:
	var affected := int(info.get("n", 0))
	var de := int(info.get("de", 1500))
	var right: Array = []
	_append_modules(info, right, 4)
	var sp := int((info.get("eff", {}) as Dictionary).get("sp", 0))
	var metric_text := ("+%d%%" % roundi(sp * de / 10000.0)) if sp != 0 else (String.num(de / 1000.0, 2).trim_suffix(".0") + "×")
	var col := RED if state == "power" else (YELLOW if (right.is_empty() or affected == 0) else GREEN)
	var lbl := "No modules" if right.is_empty() else ("0 machines" if affected == 0 else short_status(info, state))
	return {"left": [_icon_entry(proto_name, str(affected))], "right": right, "metric_icon": "signal-speed", "metric_text": metric_text, "bar": _bar(1.0 if col == GREEN else 0.0, lbl, col, false, "%d%%" % roundi(de / 10.0))}


static func _radar(info: Dictionary, state: String, proto_name: String, _stats: Dictionary) -> Dictionary:
	var rad: Dictionary = info.get("rad", {}) if info.get("rad") is Dictionary else {}
	var nr := int(rad.get("nr", 3))
	var sr := int(rad.get("sr", 14))
	var left_badge := "%d×%d" % [nr * 2 + 1, nr * 2 + 1]
	var right: Array = []
	if rad.has("ch"):
		right.append(_icon_entry(str(rad["ch"]), "CH"))
	var bar_d: Dictionary
	if info.has("pr") and int(info.get("ms", 0)) > 0:
		var ms := int(info["ms"])
		bar_d = _bar(int(info["pr"]) / 1000.0, String.num(ms / 1000.0, 1).trim_suffix(".0") + " s", STATE_COLORS.get(state, GREEN), true, "", true, true)
	else:
		bar_d = _bar(0.0 if state != "working" else 1.0, short_status(info, state), STATE_COLORS.get(state, GREEN), false)
	return {"left": [_icon_entry(proto_name, left_badge)], "right": right, "metric_icon": "signal-map-marker", "metric_text": "%dc" % sr, "bar": bar_d}


static func _turret(info: Dictionary, state: String, kind: String, proto_name: String, stats: Dictionary, ctx: Dictionary, options: Dictionary) -> Dictionary:
	var kills := int(info.get("kills", 0))
	var hp_f := _hp_frac(info, ctx)
	var tur: Dictionary = info.get("tur", {}) if info.get("tur") is Dictionary else {}
	var right: Array = []
	if kind in ["ammo-turret", "artillery-turret"]:
		var ammo := _inv_top_icons(info, ["ammo"], 3, options)
		if ammo.is_empty():
			var empty_tex := GuiAssets.core_sprite("icons/mip/empty-ammo-slot.png")
			right.append(_icon_entry("empty_ammo", "0", "", empty_tex))
		else:
			right.append_array(ammo)
	elif kind == "fluid-turret":
		var box := _first_fluid(info)
		if not box.is_empty():
			right.append(_icon_entry(str(box["fluid"]), Kit.count_text(int(box.get("amount", 0))) if options.input_counts else ""))
	for pt in tur.get("pt", []):
		if right.size() < 4:
			right.append(_icon_entry(str(pt), "!" if int(tur.get("ign", 0)) == 1 else ""))
	var rng := roundi(float(stats.get("range", 0.0)))
	var rate := float((stats.get("tur", {}) as Dictionary).get("rate", 0.0)) if stats.get("tur") is Dictionary else 0.0
	var metric_text := ""
	if rate > 0.0 and rng > 0:
		metric_text = "%s/s · R%d" % [String.num(rate, 1).trim_suffix(".0"), rng]
	elif rng > 0:
		metric_text = "R%d" % rng
	var bar_d: Dictionary
	if hp_f < 0.99:
		bar_d = _bar(hp_f, "HP " + _hp_text(info, stats, ctx), _hp_color(hp_f), true)
	elif kind == "artillery-turret":
		var shells := _inv_count(info, "ammo", "artillery-shell")
		var cap := maxi(1, int(tur.get("cap", 15)))
		var auto := int(tur.get("auto", 1)) == 1
		bar_d = _bar(clampf(float(shells) / float(cap), 0.0, 1.0), ("Auto" if auto else "Manual") if shells > 0 else "No ammo", GREEN if shells > 0 else RED, true)
	elif kind == "fluid-turret":
		var box := _first_fluid(info)
		var amt := int(box.get("amount", 0))
		var cap := maxi(1, int(box.get("capacity", 100)))
		bar_d = _bar(clampf(float(amt) / float(cap), 0.0, 1.0), ("%d / %d" % [amt, cap]) if amt > 0 else "No fluid", GREEN if amt > 0 else RED, true)
	elif kind == "electric-turret":
		var el: Dictionary = info.get("el", {}) if info.get("el") is Dictionary else {}
		var b := maxf(1.0, float(el.get("b", 1.0)))
		var e := float(el.get("e", 0.0))
		bar_d = _bar(clampf(e / b, 0.0, 1.0), "No power" if state == "power" else short_si(e, "J"), RED if state == "power" else GREEN, true)
	else:
		var total_a := _total_inv_count(info, ["ammo"])
		bar_d = _bar(1.0 if total_a > 0 else 0.0, ("%d ammo" % total_a) if total_a > 0 else "No ammo", GREEN if total_a > 0 else RED, false)
	return {"left": [_icon_entry(proto_name, Kit.count_text(kills) if options.output_counts else "")], "right": right, "metric_icon": "signal-weapon", "metric_text": metric_text, "bar": bar_d}


static func _wall(info: Dictionary, proto_name: String, stats: Dictionary, ctx: Dictionary) -> Dictionary:
	var hp_f := _hp_frac(info, ctx)
	return {"left": [_icon_entry(proto_name, "%d%%" % roundi(hp_f * 100.0))], "right": [], "metric_icon": "signal-heart", "metric_text": "HP", "bar": _bar(hp_f, _hp_text(info, stats, ctx), _hp_color(hp_f), true)}


static func _gate(info: Dictionary, proto_name: String, stats: Dictionary, ctx: Dictionary) -> Dictionary:
	var wk := int(ctx.get("working", 0))
	var names := {0: "Closed", 1: "Opening", 2: "Open", 3: "Closing"}
	var open := wk in [1, 2]
	var hp_f := _hp_frac(info, ctx)
	var lbl := ("HP " + _hp_text(info, stats, ctx)) if hp_f < 0.99 else str(names.get(wk, "Closed"))
	var col := _hp_color(hp_f) if hp_f < 0.99 else (GREEN if wk == 2 else (YELLOW if wk in [1, 3] else GREY))
	return {"left": [_icon_entry(proto_name, "OPEN" if open else "SHUT")], "right": [], "metric_icon": "signal-unlock" if open else "signal-lock", "metric_text": "", "bar": _bar(hp_f, lbl, col, true)}


static func _land_mine(info: Dictionary, proto_name: String, _stats: Dictionary, _ctx: Dictionary) -> Dictionary:
	var mine: Dictionary = info.get("mine", {}) if info.get("mine") is Dictionary else {}
	var armed := int(mine.get("arm", 1)) == 1
	if armed:
		return {"left": [_icon_entry(proto_name, "")], "right": [], "metric_icon": "signal-explosion", "metric_text": "Armed", "bar": _bar(1.0, "Armed", GREEN, false)}
	var left_ms := int(mine.get("left", 0))
	var tot_ms := maxi(1, int(mine.get("tot", 2000)))
	var frac := clampf(1.0 - float(left_ms) / float(tot_ms), 0.0, 1.0)
	return {"left": [_icon_entry(proto_name, "")], "right": [], "metric_icon": "signal-hourglass", "metric_text": "Arming", "bar": _bar(frac, String.num(left_ms / 1000.0, 1) + " s", YELLOW, true)}


static func _arith_comb(info: Dictionary, state: String, proto_name: String) -> Dictionary:
	var cb: Dictionary = info.get("cb", {}) if info.get("cb") is Dictionary else {}
	var op := str(cb.get("op", "+"))
	var right: Array = []
	if cb.has("s1"):
		right.append(_icon_entry(str(cb["s1"]), ""))
	elif cb.has("c1"):
		right.append(_chip(Kit.count_text(int(cb["c1"]))))
	right.append(_chip(op, YELLOW))
	if cb.has("s2"):
		right.append(_icon_entry(str(cb["s2"]), ""))
	elif cb.has("c2"):
		right.append(_chip(Kit.count_text(int(cb["c2"]))))
	if cb.has("out"):
		right.append(_chip("→", YELLOW))
		right.append(_icon_entry(str(cb["out"]), Kit.count_text(int(cb["ov"])) if cb.has("ov") else ""))
	var lbl := ("= %s" % Kit.count_text(int(cb["ov"]))) if cb.has("ov") else short_status(info, state)
	return {"left": [_icon_entry(proto_name, op)], "right": right, "metric_icon": "", "metric_text": "", "bar": _bar(1.0 if state == "working" else 0.0, lbl, RED if state == "power" else GREEN, false)}


static func _decider_comb(info: Dictionary, state: String, proto_name: String) -> Dictionary:
	var cb: Dictionary = info.get("cb", {}) if info.get("cb") is Dictionary else {}
	var cn := int(cb.get("cn", 0))
	var act := int(cb.get("act", 0)) == 1
	var right: Array = []
	if cb.get("c") is Dictionary:
		_cond_entries(cb["c"], right)
	if cb.has("o"):
		right.append(_chip("→", YELLOW))
		right.append(_icon_entry(str(cb["o"]), "In" if int(cb.get("cp", 1)) == 1 else "1"))
	var badge := ("×%d" % cn) if cn > 1 else ""
	var col := RED if state == "power" else (GREEN if act else YELLOW)
	var lbl := "No power" if state == "power" else ("Active" if act else "Inactive")
	return {"left": [_icon_entry(proto_name, badge)], "right": right, "metric_icon": "", "metric_text": "", "bar": _bar(1.0 if act else 0.0, lbl, col, false)}


static func _selector_comb(info: Dictionary, state: String, proto_name: String) -> Dictionary:
	var cb: Dictionary = info.get("cb", {}) if info.get("cb") is Dictionary else {}
	var op := str(cb.get("op", "select"))
	var right: Array = []
	if cb.has("s1"):
		right.append(_icon_entry(str(cb["s1"]), ""))
	elif cb.has("c1"):
		right.append(_chip(str(int(cb["c1"]))))
	if cb.has("out"):
		right.append(_chip("→", YELLOW))
		right.append(_icon_entry(str(cb["out"]), ""))
	var glyph: String = {"select": "↑" if int(cb.get("max", 1)) == 1 else "↓", "count": "#", "random": "?", "stack-size": "Stk", "rocket-capacity": "Rkt"}.get(op, "Sel")
	return {"left": [_icon_entry(proto_name, glyph)], "right": right, "metric_icon": "", "metric_text": "", "bar": _bar(1.0 if state == "working" else 0.0, Kit.pretty(op.replace("_", "-")), RED if state == "power" else GREEN, false)}


static func _const_comb(info: Dictionary, proto_name: String) -> Dictionary:
	var cb: Dictionary = info.get("cb", {}) if info.get("cb") is Dictionary else {}
	var on := int(cb.get("on", 1)) == 1
	var right: Array = []
	for s in cb.get("s", []):
		if s is Array and (s as Array).size() >= 2 and right.size() < MAX_RIGHT:
			right.append(_icon_entry(str(s[0]), Kit.count_text(int(s[1])), str(s[2]) if s.size() > 2 else ""))
	var g := str(cb.get("g", ""))
	var lbl := (("ON · " + g) if g != "" else "ON") if on else "OFF"
	return {"left": [_icon_entry(proto_name, "ON" if on else "OFF")], "right": right, "metric_icon": "", "metric_text": "", "bar": _bar(1.0 if on else 0.0, lbl, GREEN if on else GREY, false)}


static func _lamp(info: Dictionary, state: String, proto_name: String, ctx: Dictionary) -> Dictionary:
	var lp: Dictionary = info.get("lp", {}) if info.get("lp") is Dictionary else {}
	var col := Color(1.0, 0.95, 0.78)
	if lp.get("col") is Array and (lp["col"] as Array).size() >= 3:
		var c: Array = lp["col"]
		col = Color8(int(c[0]), int(c[1]), int(c[2]))
	elif ctx.has("lamp_color"):
		var packed := int(ctx["lamp_color"])
		col = Color8((packed >> 16) & 255, (packed >> 8) & 255, packed & 255)
	var lit := state == "working" or int(lp.get("ao", 0)) == 1 or bool(ctx.get("lamp_always", false))
	var right := [_icon_entry("swatch", "", "", null, col)]
	if int(lp.get("ao", 0)) == 1 or bool(ctx.get("lamp_always", false)):
		right.append(_chip("Always", YELLOW))
	var lbl := "On · Always" if (int(lp.get("ao", 0)) == 1) else ("On" if lit else short_status(info, state))
	return {"left": [_icon_entry(proto_name, "ON" if lit else "OFF")], "right": right, "metric_icon": "", "metric_text": "", "bar": _bar(1.0 if lit else 0.0, lbl, col if lit else GREY, false)}


static func _power_switch(info: Dictionary, proto_name: String, ctx: Dictionary) -> Dictionary:
	var sw: Dictionary = info.get("sw", {}) if info.get("sw") is Dictionary else {}
	var on := int(sw.get("on", ctx.get("working", 0))) == 1
	var right: Array = []
	if sw.get("cc") is Dictionary:
		_cond_entries(sw["cc"], right)
	else:
		right.append(_chip("Manual"))
	return {"left": [_icon_entry(proto_name, "ON" if on else "OFF")], "right": right, "metric_icon": "signal-lightning", "metric_text": "", "bar": _bar(1.0 if on else 0.0, "ON" if on else "OFF", GREEN if on else RED, false)}


static func _display_panel(info: Dictionary, proto_name: String) -> Dictionary:
	var dp: Dictionary = info.get("dp", {}) if info.get("dp") is Dictionary else {}
	var icon_name := str(dp.get("icon", proto_name))
	var txt := str(dp.get("text", "")).replace("\n", " ").strip_edges()
	if txt.length() > 36:
		txt = txt.substr(0, 35) + "…"
	var right: Array = []
	if txt != "":
		right.append(_chip(txt))
	var msgs := int(dp.get("msgs", 0))
	var lbl := ("Circuit (%d)" % msgs) if msgs > 0 else ("Always on" if int(dp.get("show", 0)) == 1 else "Static")
	return {"left": [_icon_entry(icon_name, "")], "right": right, "metric_icon": "", "metric_text": "", "bar": _bar(1.0, lbl, GREEN if int(dp.get("show", 0)) == 1 else GREY, false)}


static func _speaker(info: Dictionary, state: String, proto_name: String) -> Dictionary:
	var spk: Dictionary = info.get("spk", {}) if info.get("spk") is Dictionary else {}
	var icon_name := str(spk.get("icon", proto_name))
	var mode := str(spk.get("mode", "local"))
	var scope := "Glob" if mode == "global" else ("Surf" if mode == "surface" else "Loc")
	var vol := int(spk.get("vol", 100))
	var act := int(spk.get("act", 0)) == 1
	var right: Array = []
	if str(spk.get("msg", "")) != "":
		var m := str(spk["msg"])
		right.append(_chip(m.substr(0, 28) + ("…" if m.length() > 28 else "")))
	elif spk.get("cond") is Dictionary:
		_cond_entries(spk["cond"], right)
	var col := RED if state == "power" else (ORANGE if act else GREY)
	var lbl := "Alert active" if act else ("Standby · %d%%" % vol)
	return {"left": [_icon_entry(icon_name, scope)], "right": right, "metric_icon": "signal-alarm", "metric_text": "%d%%" % vol, "bar": _bar(1.0 if act else 0.0, lbl, col, false)}


static func _ghost(info: Dictionary, proto_name: String, ctx: Dictionary, options: Dictionary) -> Dictionary:
	var extra: Dictionary = ctx.get("extra", {}) if ctx.get("extra") is Dictionary else {}
	var target := str(ctx.get("ghost_name", proto_name))
	var q := str(extra.get("q", ""))
	var have := int(ctx.get("have", 0))
	var right: Array = []
	for r in info.get("rq", []):
		if r is Array and (r as Array).size() >= 2 and right.size() < 4:
			right.append(_icon_entry(str(r[0]), Kit.count_text(int(r[1])) if options.input_counts else "", str(r[2]) if r.size() > 2 else ""))
	var ow_count := 0
	for r in info.get("ow", []):
		if r is Array and (r as Array).size() >= 2:
			ow_count += int(r[1])
	var col := GREEN if ow_count > 0 else YELLOW
	var lbl := "On the way" if ow_count > 0 else "Waiting for robots"
	return {"left": [_icon_entry(target, str(have), q)], "right": right, "metric_icon": "signal-ghost", "metric_text": ("%d inv" % have), "bar": _bar(1.0 if ow_count > 0 else 0.0, lbl, col, false)}
