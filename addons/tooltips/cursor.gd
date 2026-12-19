extends VBoxContainer

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const Craft := preload("craft_cursor.gd")
const CountedIcon := preload("counted_icon.gd")
const Machine := preload("machine_hover.gd")
const MACHINE_KEYS := [
	"cs", "ms", "pr", "io", "bn", "el", "pw", "temp", "inv", "m", "ln", "reason", "st", "kills", "held",
	"ra", "rk", "md", "ag", "ac", "en", "nb", "pf", "pflow", "hi", "ip", "la", "slots", "bay", "lc_id",
	"ins", "lt", "ug", "ts", "sig", "plat", "rad", "tur", "mine", "cb", "lp", "sw", "dp", "spk", "lbl",
	"pl", "ox", "rq", "ow", "hp",
]
const BUILDING_TYPES := [
	"heat-pipe", "electric-pole", "pipe", "pipe-to-ground", "storage-tank", "infinity-pipe",
	"container", "logistic-container", "linked-container", "infinity-container",
	"cargo-landing-pad", "space-platform-hub", "cargo-bay",
	"underground-belt", "splitter", "lane-splitter", "linked-belt",
	"train-stop", "rail-signal", "rail-chain-signal",
	"locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon",
	"car", "spider-vehicle",
	"wall", "gate", "land-mine",
	"entity-ghost", "resource",
]
const LOCAL_FIRST_TYPES := [
	"transport-belt", "splitter", "lane-splitter", "underground-belt", "linked-belt",
	"train-stop", "rail-signal", "rail-chain-signal", "heat-pipe", "gate", "wall",
	"resource", "entity-ghost", "lamp", "power-switch",
	"locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon",
]

var options: Dictionary
var craft := Craft.new()
var fluids := VBoxContainer.new()
var _fluid_pool: Array[CountedIcon] = []
var _heat_label: Label = null
var _signature := []
var _last_proto_name := ""
var _last_stats: Dictionary = {}
var _cached_size := Vector2.ZERO
var _cached_viewport := Vector2.ZERO
var _cached_factor := 0.0


func _init(settings: Dictionary) -> void:
	options = settings
	mouse_filter = MOUSE_FILTER_IGNORE
	craft.options = options
	fluids.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(craft)
	add_child(fluids)
	hide()


func _show_fluids(source, rows: Array, heat: Variant) -> bool:
	var signature := [rows, heat, Kit.px(100)]
	if signature == _signature:
		return false
	_signature = signature
	while _fluid_pool.size() < rows.size():
		var slot := CountedIcon.new("", "", 40, "", 17)
		fluids.add_child(slot)
		_fluid_pool.append(slot)
	for i in rows.size():
		var row: Dictionary = rows[i]
		var text: String = source._amount(int(row.amount))
		if options.capacity and row.capacity > 0:
			text += "/" + source._amount(int(row.capacity))
		if options.temperature:
			text += " %d\u00b0C" % int(row.temp)
		var slot: CountedIcon = _fluid_pool[i]
		slot.set_icon_size(40)
		slot.set_item(str(row.fluid), "")
		slot.set_amount(text)
		slot.visible = true
		if slot.get_index() != i:
			fluids.move_child(slot, i)
	if heat != null:
		if _heat_label == null:
			_heat_label = Kit.label("")
			fluids.add_child(_heat_label)
		var htext := "%d\u00b0C" % int(heat)
		if _heat_label.text != htext:
			_heat_label.text = htext
		_heat_label.visible = true
		if _heat_label.get_index() != rows.size():
			fluids.move_child(_heat_label, rows.size())
	elif _heat_label != null:
		_heat_label.visible = false
	for i in range(rows.size(), _fluid_pool.size()):
		_fluid_pool[i].visible = false
	return true


func reposition(source, mouse: Vector2) -> void:
	if _cached_size == Vector2.ZERO:
		return
	var panel: Control = source._tooltip_panel
	var viewport := get_viewport().get_visible_rect().size
	var factor := float(options.size_pct) / 100.0
	if source.input != null and source.input.has_method("_aim_screen") and source.input.get("rig") != null:
		mouse = source.input.call("_aim_screen")
	factor = minf(factor, minf(viewport.x / _cached_size.x, viewport.y / _cached_size.y))
	panel.scale = Vector2.ONE * factor
	var tip := _cached_size * factor
	var gap := Kit.px(int(options.offset))
	var pos := mouse + Vector2.ONE * gap
	var limit := (viewport - tip - Kit.pxv(4, 4)).max(Vector2.ZERO)
	if pos.x > limit.x:
		pos.x = mouse.x - tip.x - gap
	if pos.y > limit.y:
		pos.y = mouse.y - tip.y - gap
	panel.position = pos.clamp(Vector2.ZERO, limit)


func present_hover(source, info: Dictionary, rows: Array, heat: Variant, mouse: Vector2, delta: float) -> bool:
	var rec: Variant = null
	if source.has_method("_hovered_rec"):
		rec = source.call("_hovered_rec")
	elif source.input != null:
		rec = source.input.call("_selected_entity") if source.input.has_method("_selected_entity") else source.input.get("hovered")
	var kind := ""
	var proto_name := ""
	var stats: Dictionary = {}
	if rec != null and source.world != null and source.world.protos != null:
		var proto: Variant = source.world.protos.entity(rec.proto_id)
		if proto != null:
			kind = str(proto.type)
			proto_name = str(proto.name)
	var m: Variant = source._ui_model() if source.has_method("_ui_model") else source.get("model")
	if m != null and proto_name != "" and m.has_method("pedia_data"):
		if proto_name != _last_proto_name or _last_stats.is_empty():
			var pd: Variant = m.pedia_data("entity", proto_name)
			_last_proto_name = proto_name
			_last_stats = pd as Dictionary if pd is Dictionary else {}
		stats = _last_stats
	var has_machine_data := false
	for k in MACHINE_KEYS:
		if info.has(k):
			has_machine_data = true
			break
	var is_classic_crafter: bool = int(info.get("cs", 0)) > 0 and int(info.get("ms", 0)) > 0 and (
		info.has("pr") and info.has("io") and info.io.has("i") and not info.io.get("o", []).is_empty())
	var is_building: bool = bool(options.get("buildings", true)) and kind in BUILDING_TYPES
	var is_belt: bool = kind == "transport-belt" and bool(options.get("belts", false))
	var is_pipe: bool = kind in ["pipe", "pipe-to-ground", "storage-tank", "infinity-pipe"]
	var pipe_ready: bool = is_pipe and options.fluids and (not rows.is_empty() or int(info.get("ox", 0)) == 1 or info.has("ip"))
	var local_ready: bool = kind in LOCAL_FIRST_TYPES and (is_building or is_belt or kind in Machine.MACHINE_TYPES)
	var machine: bool = (options.machines and (kind in Machine.MACHINE_TYPES or is_classic_crafter) and (has_machine_data or local_ready)) \
		or (is_building and (has_machine_data or local_ready or pipe_ready)) \
		or is_belt
	if not machine and (not options.fluids or (rows.is_empty() and heat == null)):
		return false
	var viewport := get_viewport().get_visible_rect().size
	var factor := float(options.size_pct) / 100.0
	var panel: Control = source._tooltip_panel
	var changed := not visible or craft.visible != machine
	source._tooltip_box.hide()
	show()
	craft.visible = machine
	fluids.visible = not machine
	if machine:
		var unit: int = int(info.get("u", rec.unit if rec != null else 0))
		var state := str(info.get("st", ""))
		if source.has_no_power(unit):
			state = "power"
		elif state == "":
			var reason := str(info.get("reason", ""))
			var wk: int = int(source.world.working.get(unit, -1)) if source.world != null else -1
			if wk == 0:
				state = "idle"
			elif wk == 1 or reason in ["", "working", "normal", "low_power"]:
				state = "working"
			else:
				state = "idle"
		elif state == "working" and source.world != null and int(source.world.working.get(unit, -1)) == 0:
			state = "idle"
		var ctx := _build_ctx(source, rec, unit, kind, rows, m)
		changed = craft.present(info, state, int(viewport.x / factor) - Kit.px(28), delta, kind, proto_name, stats, heat, ctx) or changed
	else:
		changed = _show_fluids(source, rows, heat) or changed
	if changed or viewport != _cached_viewport or factor != _cached_factor or _cached_size == Vector2.ZERO:
		if changed:
			panel.reset_size()
		_cached_size = panel.get_combined_minimum_size().max(Vector2.ONE)
		_cached_viewport = viewport
		_cached_factor = factor
	if source.input != null and source.input.has_method("_aim_screen") and source.input.get("rig") != null:
		mouse = source.input.call("_aim_screen")
	var size_needed := _cached_size
	factor = minf(factor, minf(viewport.x / size_needed.x, viewport.y / size_needed.y))
	panel.scale = Vector2.ONE * factor
	var tip := size_needed * factor
	var gap := Kit.px(int(options.offset))
	var pos := mouse + Vector2.ONE * gap
	var limit := (viewport - tip - Kit.pxv(4, 4)).max(Vector2.ZERO)
	if pos.x > limit.x:
		pos.x = mouse.x - tip.x - gap
	if pos.y > limit.y:
		pos.y = mouse.y - tip.y - gap
	panel.position = pos.clamp(Vector2.ZERO, limit)
	panel.show()
	return true


func _build_ctx(source, rec: Variant, unit: int, kind: String, rows: Array, m: Variant) -> Dictionary:
	var ctx := {"fluid_rows": rows}
	if rec != null:
		ctx["extra"] = rec.extra
		if kind == "entity-ghost" and rec.extra.has("gh") and source.world != null and source.world.protos != null:
			var inner: Variant = source.world.protos.entity(int(rec.extra["gh"]))
			if inner != null:
				ctx["ghost_name"] = str(inner.name)
				if m != null and m.has_method("count_of"):
					ctx["have"] = int(m.count_of(str(inner.name)))
	if source.world != null and unit > 0:
		if source.world.working.has(unit):
			ctx["working"] = int(source.world.working[unit])
		if kind == "lamp":
			var lc: Variant = source.world.get("lamp_colors")
			if lc is Dictionary and (lc as Dictionary).has(unit):
				ctx["lamp_color"] = int((lc as Dictionary)[unit])
			var la: Variant = source.world.get("lamp_always")
			if la is Dictionary and (la as Dictionary).has(unit):
				ctx["lamp_always"] = bool((la as Dictionary)[unit])
	if m != null:
		if kind == "lab":
			var res: Variant = m.get("research")
			if res is String:
				ctx["research"] = res
			var rp: Variant = m.get("research_progress")
			if rp is float or rp is int:
				ctx["research_progress"] = float(rp)
		if kind in ["locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon"] and unit > 0:
			var tmap: Variant = m.get("train_of_unit")
			var trains: Variant = m.get("trains")
			if tmap is Dictionary and trains is Dictionary and (tmap as Dictionary).has(unit):
				var tid: Variant = (tmap as Dictionary)[unit]
				if (trains as Dictionary).has(tid):
					ctx["train"] = (trains as Dictionary)[tid]
		if kind == "transport-belt" and unit > 0:
			var fz: Variant = m.get("frozen")
			if fz is Dictionary and (fz as Dictionary).has(unit):
				ctx["frozen"] = true
	if kind in ["wall", "gate", "car", "spider-vehicle", "ammo-turret", "electric-turret", "fluid-turret", "artillery-turret"] and unit > 0:
		var combat: Variant = source.input.get("combat") if source.input != null else null
		if combat != null:
			var hmap: Variant = combat.get("_health")
			if hmap is Dictionary and (hmap as Dictionary).has(unit):
				ctx["health"] = float((hmap as Dictionary)[unit])
	return ctx
