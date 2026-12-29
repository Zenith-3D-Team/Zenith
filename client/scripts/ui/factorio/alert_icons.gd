extends Node3D
## Factorio's alert pictures over the entities they are about (a turret out of ammo, a machine out
## of fuel or out of reach of poles, a drill with nothing left to mine, a ghost missing its material or
## robots, a train out of fuel...), blinking like the game's, on the character's surface. One MultiMesh
## per kind. "No power" isn't drawn here: fluids_power.gd draws it from `pw`.
##
## alerts.gd makes this and feeds it the mod's alert lists (the nearest of each kind), and the trains
## near the focus (`tr`) for Factorio's train state icons (O4, show_trains). What is frozen, a turret without
## fluid and a roboport recharging come from `mst` (world.gd machine_warned, _show_statuses).

const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const InterfaceState := preload("res://scripts/ui/interface_state.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const FluidsPower := preload("res://scripts/world/fluids_power.gd")
const Switches := preload("res://scripts/switches.gd")
const Settings := preload("res://scripts/menu/settings.gd")
## Cut out with the depth test on: hidden behind buildings in front, and no blending order to swap
## (blended, they flickered against each other and the no-power icons). Shown with or without Alt-mode.
const IconShader := preload("res://shaders/billboard_icon_cut.gdshader")

## Kinds drawn over their entities: picture, blinking.
const DRAWN := {
	"no_ammo": ["ammo-icon-red.png", true], "no_fuel": ["fuel-icon-red.png", true],
	"no_nutrients": ["nutrients-icon-red.png", true], "no_food": ["food-icon-red.png", true],
	"unplugged": ["electricity-icon-unplugged.png", true], "no_material": ["no-building-material-icon.png", false],
	"no_robots": ["not-enough-construction-robots-icon.png", false], "no_repair": ["not-enough-repair-packs-icon.png", false],
	"train_fuel": ["fuel-icon-red.png", true], "train_path": ["no-path-icon.png", true], "train_dest_full": ["destination-full-icon.png", false],
	"collector": ["asteroid-collector-path-blocked-icon.png", true], "launch": ["destination-full-icon.png", true],
	"platform_storage": ["no-platform-storage-space-icon.png", true],
	"no_storage": ["no-storage-space-icon.png", true],
	"no_roboport_storage": ["no-roboport-storage-space-icon.png", true],
	# J27: a mining drill whose status is no_minable_resources, Factorio's utility sprite resources_depleted_icon.
	"depleted": ["resources-depleted-icon.png", true],
	# L11: a pipeline over the extent limit, Factorio's pipeline_disabled_icon over one entity of it.
	"pipeline": ["fluid-icon-red.png", true],
	# QOL: a logistic chest (or rocket silo) in no logistic network, Factorio's "no network" icon (its prototypes'
	# render_not_in_network_icon: too-far-from-roboport-icon.png), while Settings → Interface → "Show missing
	# logistic network icon" is on (network_icon_shown). `--network-icon=off`: none, as before.
	"no_network": ["too-far-from-roboport-icon.png", true],
}
## The `no_fuel` machines that burn something else than fuel, by what their alert's subject names (their prototype's
## burner usage), and the kind drawn for them.
const FUEL_KINDS := {"nutrients": "no_nutrients", "food": "no_food"}
## Drawn from what each machine is doing (`mst`, docs/PROTOCOL.md): status -> [kind, picture, blinking, the entity types
## it is drawn over, none: all]. Factorio's data gives fluid_icon to fluid turrets only; add a type once it is seen to
## blink over another machine without fluid.
const STATUSES := {
	9: ["frozen", "frozen-icon.png", true, []],
	13: ["no_fluid", "fluid-icon-red.png", true, ["fluid-turret"]],
	16: ["recharging", "recharge-icon.png", true, []],
}
## While chunks come and go, these are placed again this often at most (seconds).
const STATUS_WAIT := 0.5
## `--warning-icons=old`: none of STATUSES, and the fuel icon for FUEL_KINDS too.
static var warnings_on := not Switches.has("--warning-icons=old")
static var network_icon_on := Switches.on("--network-icon")
## O4 (FFF-395): Factorio draws a train's state over its locomotive: "No path" flashing, always, and
## "Destination full" steady, in Alt-mode (utility sprites no_path_icon, destination_full_icon). Drawn from
## `tr` over the train's front carriage (the alerts' train_path icon stands there; it isn't drawn
## twice). Kind: [train state, picture, blinking, Alt-mode only]. `--train-state-icons=off`: only the
## alert's no-path icon, as before.
const TRAIN_STATES := {
	"train_no_path": ["no_path", "no-path-icon.png", true, false],
	"train_destination_full": ["destination_full", "destination-full-icon.png", false, true],
}
static var train_states_on := Switches.on("--train-state-icons")
const SIZE := 1.0
const BLINK := 1.0

var world = null  # world.gd's mirror (entity heights), or null
var movers = null  # movers.gd (locomotives out of fuel), or null
var _meshes := {}  # kind -> MultiMeshInstance3D
## How many icons are drawn now, by kind (tests).
var shown := {}
## Where they are, by kind (tests).
var placed := {}
var _last_lists := {}
var _last_si := 0
var _alerted := {}  # units with an alert's icon over them: no second one from their status
var _status_world: WorldMirror
var _status_serial := -1  # its machine_serial when _show_statuses last ran, -1: run again
var _status_generation := -1
var _status_chunks := {}  # the chunks that came, went or changed since: chunk -> true
var _status_spots := {}  # unit -> where its icon is, worked out once until its chunk changes
var _status_wait := 0.0
var _model_generation := -1
## The trains `tr` last listed (ui_model.gd's `trains`), for show_trains, and the models they were placed by.
var _last_trains := {}
var _trains_generation := -1
## Alt-mode (factorio_ui.gd's, through alerts.gd): the Alt-mode-only train state icons show with it.
var alt_mode := false:
	set(on):
		alt_mode = on
		_show_alt()


func _ready() -> void:
	add_to_group(InterfaceState.GROUP)
	InterfaceState.follow(self)
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	var kinds := DRAWN.duplicate()
	if train_states_on:
		for kind in TRAIN_STATES:
			kinds[kind] = [TRAIN_STATES[kind][1], TRAIN_STATES[kind][2]]
	if warnings_on:
		for of: Array in STATUSES.values():
			kinds[of[0]] = [of[1], of[2]]
	for kind in kinds:
		var m := ShaderMaterial.new()
		m.shader = IconShader
		var t := GuiAssets.core_sprite("icons/alerts/" + str(kinds[kind][0]))
		if t == null:
			t = _disc(Color(0.9, 0.25, 0.15))
		m.set_shader_parameter("icon", t)
		m.set_shader_parameter("blink_period", BLINK if kinds[kind][1] else 0.0)
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = quad
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.material_override = m
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mmi)
		_meshes[kind] = mmi
	_show_alt()


## The "no network" icons show: `--network-icon` on and Factorio's Interface setting "Show missing logistic
## network icon" on (its default).
static func network_icon_shown() -> bool:
	return network_icon_on and bool(Settings.get_value("interface", "missing_network_icon"))


## The Alt-mode-only train state icons (TRAIN_STATES) show with Alt-mode.
func _show_alt() -> void:
	for kind in TRAIN_STATES:
		if _meshes.has(kind):
			(_meshes[kind] as MultiMeshInstance3D).visible = alt_mode or not bool(TRAIN_STATES[kind][3])


## Gone while the interface is hidden, by whatever hid it (interface_state.gd), on every surface.
func _process(delta: float) -> void:
	InterfaceState.follow(self)
	_follow_statuses(delta)
	if not _last_lists.is_empty() and _model_generation != ModelLibrary.generation:
		show_alerts(_last_lists, _last_si)
	if not _last_trains.is_empty() and _trains_generation != ModelLibrary.generation:
		show_trains(_last_trains)


## lists: kind -> [{"position", "si", "unit", ...}]; si: the character's surface (0: unknown, draw all).
## An icon is drawn only over an entity the 3D world has (owner's G19): the mod's lists come from a
## pass over every surface that is seconds old, so a building mined, destroyed or on another surface
## (the remote view of another planet) would otherwise leave its icon over empty ground.
func show_alerts(lists: Dictionary, si: int) -> void:
	_last_lists = lists
	_last_si = si
	_model_generation = ModelLibrary.generation
	if _meshes.is_empty():
		return
	lists = _by_fuel(lists)
	var power = _power()
	var alerted := {}
	for kind in DRAWN:
		var at_list: Array = []
		# Trains' no-path and destination-full icons come from `tr` (show_trains), as Factorio's state icons.
		var shown_list: Array = [] if (kind == "train_path" or kind == "train_dest_full") and train_states_on else lists.get(kind, [])
		if kind == "no_network" and not network_icon_shown():
			shown_list = []
		for e in shown_list:
			var at = _place(e, si, power)
			if at != null:
				at_list.append(at)
				alerted[int(e.get("unit", 0))] = true
		_draw_kind(kind, at_list)
	if alerted != _alerted:
		_alerted = alerted
		_status_serial = -1


func _draw_kind(kind: String, at_list: Array) -> void:
	placed[kind] = at_list
	shown[kind] = at_list.size()
	var mm: MultiMesh = (_meshes[kind] as MultiMeshInstance3D).multimesh
	mm.instance_count = at_list.size()
	for i in at_list.size():
		mm.set_instance_transform(i, Transform3D(Basis.from_scale(Vector3.ONE * SIZE), at_list[i]))


func _power() -> Node:
	return get_parent().get_node_or_null("FluidsPower") if get_parent() != null else null


## Runs _show_statuses when an `mst` came, when the alerts' icons moved to other entities, and at most every STATUS_WAIT
## when chunks did (an `mst` may come before the entities it names).
func _follow_statuses(delta: float) -> void:
	if not warnings_on:
		return
	var mirror: WorldMirror = (world as WorldMirror) if is_instance_valid(world) else null
	if mirror != _status_world:
		if is_instance_valid(_status_world):
			_status_world.entities_changed.disconnect(_on_entities_changed)
		_status_world = mirror
		_status_serial = -1
		_status_spots.clear()
		if mirror != null:
			mirror.entities_changed.connect(_on_entities_changed)
	if mirror == null:
		return
	_status_wait -= delta
	if mirror.machine_serial != _status_serial or _status_generation != ModelLibrary.generation \
			or (not _status_chunks.is_empty() and _status_wait <= 0.0):
		_show_statuses()


func _on_entities_changed(chunk: Vector2i) -> void:
	if not _status_world.machine_warned.is_empty():
		_status_chunks[chunk] = true


## The icons of STATUSES over the machines the world holds, but for those with an alert's.
var status_passes := 0  # full passes made (tests)


func _show_statuses() -> void:
	_status_serial = _status_world.machine_serial
	_status_wait = STATUS_WAIT
	# (Every `mst` asks again. With no machine to mark and none marked there is nothing to draw or to clear.)
	if _status_world.machine_warned.is_empty() and _status_spots.is_empty() \
			and STATUSES.values().all(func(of: Array) -> bool: return int(shown.get(of[0], 0)) == 0):
		_status_chunks.clear()
		return
	status_passes += 1
	if _status_generation != ModelLibrary.generation:
		_status_generation = ModelLibrary.generation
		_status_spots.clear()
	var spots := {}
	var power = _power()
	var lists := {}
	for of: Array in STATUSES.values():
		lists[of[0]] = []
	for unit: int in _status_world.machine_warned:
		var rec: WorldMirror.Rec = _status_world.entities.get(unit)
		if rec == null or _alerted.has(unit):
			continue
		var of: Array = STATUSES[_status_world.machine_warned[unit]]
		if not (of[3] as Array).is_empty():
			var proto = _status_world.protos.entity(rec.proto_id)
			if proto == null or not (of[3] as Array).has(proto.type):
				continue
		var at: Vector3 = _status_spots[unit] if _status_spots.has(unit) and not _status_chunks.has(rec.chunk) else _over(rec, power)
		spots[unit] = at
		(lists[of[0]] as Array).append(at)
	_status_spots = spots
	_status_chunks.clear()
	# An `mst` mostly changes nothing drawn here: the same places are not written to the meshes again.
	for kind: String in lists:
		if lists[kind] != placed.get(kind, []):
			_draw_kind(kind, lists[kind])


## `lists` with the machines out of nutrients or food taken from `no_fuel` into kinds of their own (FUEL_KINDS).
static func _by_fuel(lists: Dictionary) -> Dictionary:
	if not warnings_on or not lists.has("no_fuel"):
		return lists
	var out := lists.duplicate()
	out["no_fuel"] = []
	for e: Dictionary in lists["no_fuel"]:
		var kind: String = FUEL_KINDS.get(str(e.get("subject", "")), "no_fuel")
		if not out.has(kind):
			out[kind] = []
		(out[kind] as Array).append(e)
	return out


## O4: the train state icons over the trains `tr` lists (ui_model.gd's `trains`: id -> {"state",
## "carriages" (units, front first)...}), over each one's front carriage where the 3D world draws it.
func show_trains(trains: Dictionary) -> void:
	_last_trains = trains
	_trains_generation = ModelLibrary.generation
	if _meshes.is_empty() or not train_states_on:
		return
	for kind in TRAIN_STATES:
		var at_list: Array = []
		for id in trains:
			var t = trains[id]
			if not (t is Dictionary) or str(t.get("state", "")) != str(TRAIN_STATES[kind][0]):
				continue
			var cars: Array = t.get("carriages", []) if t.get("carriages") is Array else []
			var at = _over_mover(int(cars[0])) if not cars.is_empty() else null
			if at != null:
				at_list.append(at)
		_draw_kind(kind, at_list)


## Where an alert's icon goes, or null when the world doesn't hold its entity.
func _place(e: Dictionary, si: int, power) -> Variant:
	var unit := int(e.get("unit", 0))
	var p: Vector2 = e["position"]
	if world == null or unit == 0:
		# Nothing to check against (no world, or an entity without a unit number): the surface decides.
		if si != 0 and int(e.get("si", 0)) != 0 and int(e["si"]) != si:
			return null
		return Vector3(p.x, 1.6 + 0.3 + SIZE * 0.5, p.y)
	var rec = world.entities.get(unit)
	if rec != null:
		return _over(rec, power)
	# Rolling stock is a mover, not part of the chunks.
	return _over_mover(unit)


## Over an entity of the chunks.
func _over(rec, power) -> Vector3:
	var top := 1.6
	if power != null and power.has_method("entity_top"):
		top = float(power.entity_top(rec))
	elif world is WorldMirror:
		top = FluidsPower.entity_top_in(world, rec)
	return Vector3(rec.pos.x, top + 0.3 + SIZE * 0.5, rec.pos.y)


## Over a mover (rolling stock), or null when the 3D world doesn't draw it.
func _over_mover(unit: int) -> Variant:
	var m = movers.position_of(unit) if movers != null else null
	if m is Vector3:
		var mtop := float(movers.top_of(unit)) if movers != null and movers.has_method("top_of") else -1.0
		if mtop <= 0.0:
			mtop = 2.8
		return Vector3(m.x, m.y + mtop + 0.3 + SIZE * 0.5, m.z)
	return null


static func _disc(color: Color) -> Texture2D:
	var image := Image.create(32, 32, false, Image.FORMAT_RGBA8)
	for y in 32:
		for x in 32:
			image.set_pixel(x, y, color if Vector2(x - 15.5, y - 15.5).length() < 14.0 else Color(0, 0, 0, 0))
	return ImageTexture.create_from_image(image)
