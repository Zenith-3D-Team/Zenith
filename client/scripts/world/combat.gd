extends Node3D
## Combat on screen: health and shield bars at damaged entities (`hp`), dead movers taken away at once
## (`died`; fx.gd plays their dying explosion), and where the character aims while it fires (`me.sh`). Its shots themselves (muzzle
## flash, hits, casings) come from the bridge's `shot` and are drawn by fx/weapon_fx.gd.

const WorldMirror := preload("res://scripts/world/world.gd")
const MoverLayer := preload("res://scripts/world/movers.gd")
const MoverRecords := preload("res://scripts/world/mover_records.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const Avatar := preload("res://scripts/player/avatar.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const InterfaceState := preload("res://scripts/ui/interface_state.gd")
const Switches := preload("res://scripts/switches.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const Stickers := preload("res://scripts/world/stickers.gd")
const PIP_SHADER := preload("res://shaders/health_pips.gdshader")

const BAR_SIZE := Vector2(0.9, 0.12)
const BAR_LIFT := 0.5  # above the top of the entity it belongs to
const MOVER_BAR_HEIGHT := 1.2
const AVATAR_BAR_HEIGHT := 2.2
## The character's selection box in Factorio ({-0.4, -1.4}, {0.4, 0.2}): how wide its bar is and how far below its feet.
const AVATAR_BOX := Vector2(0.8, 0.2)
## New standing bars placed with one `hp` list, and known ones looked at again (six lists a second).
const BARS_PLACED := 150
const BARS_LOOKED_AT_AGAIN := 32
## Of those as many at once, the others over the next frames, out of the effects' share (frame_budget.gd).
const BARS_AT_ONCE := 32
const HEALTH := 0
const SHIELD := 1
const GUN_RANGE := 18.0
const MUZZLE_HEIGHT := 1.1
const STREAM_WEAPONS := {"flamethrower": true, "tank-flamethrower": true}

## P7: `--flame-lock=old` restores enemy target locking on Space (aim_mode == 0) for stream weapons.
static var flame_lock_old := Switches.value("--flame-lock") == "old"

var world: WorldMirror
var movers: MoverLayer
var avatar: Avatar
## Set by the input: -1 not shooting, 0 at enemies near the character, 1 at `aim` (tiles).
var aim_mode := -1
var aim := Vector2.ZERO
var gun := ""

## --health-bars=auto (default): drawn with the interface, gone while it is hidden (F11, an add-on's
## hide_interface, --clean-shot: interface_state.gd); always: drawn even then (as before); off: never.
static var bars_mode := "auto"
## The bars as Factorio draws them: rows of small blocks, green, yellow or red (blue for a shield), under what they
## belong to. --health-bar-style=old: one smooth bar over it, no shields, as before.
static var pips := Switches.value("--health-bar-style") != "old"

var stickers := Stickers.new()
var _health := {}  # unit -> 0..1, from the latest complete hp update
var _shields := {}  # unit -> 0..1, the shields worn down in the same update (`s`)
var _incoming := {}
var _frame_tick := -1
var _back := MultiMeshInstance3D.new()
var _fill := MultiMeshInstance3D.new()
var _pips := MultiMeshInstance3D.new()  # of what stands still
var _mover_pips := MultiMeshInstance3D.new()
var _bar_store: RefCounted = null  # the movers' record store, which packs both (null: the old bars)
var _bar_store_asked := false
var _packed_for := Basis()  # the camera the standing bars were packed for
var _pips_shown := false
# The bars of what moves, from one `hp` message to the next: one entry (or four) a bar, for pack_health_pips.
var _units := PackedInt64Array()
var _feet := PackedVector3Array()
var _slots := PackedInt32Array()
var _dims := PackedFloat32Array()
var _ratios := PackedFloat32Array()
var _kinds := PackedByteArray()
var _to_place := PackedInt64Array()  # units of the last `hp` list still to be placed, the next one last


static func configure_from_command_line() -> void:
	for arg in Switches.args():
		if arg.begins_with("--health-bars="):
			var v := arg.get_slice("=", 1)
			if v == "auto" or v == "always" or v == "off":
				bars_mode = v


## Whether the bars are drawn this frame (the mode and the interface's one flag).
static func bars_wanted() -> bool:
	if bars_mode == "off":
		return false
	return bars_mode == "always" or not InterfaceState.hidden()


func _ready() -> void:
	configure_from_command_line()
	for pair in [[_back, 0], [_fill, 1]]:
		var mmi: MultiMeshInstance3D = pair[0]
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		var quad := QuadMesh.new()
		quad.size = Vector2.ONE
		mm.mesh = quad
		mmi.multimesh = mm
		mmi.material_override = _bar_material(int(pair[1]))
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mmi)
	var pip_material := ShaderMaterial.new()
	pip_material.shader = PIP_SHADER
	pip_material.render_priority = 1
	for mmi: MultiMeshInstance3D in [_pips, _mover_pips]:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.mesh = QuadMesh.new()
		mm.visible_instance_count = 0
		mmi.multimesh = mm
		mmi.material_override = pip_material
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mmi)
	stickers.name = "Stickers"
	stickers.movers = movers
	stickers.avatar = avatar
	add_child(stickers)


func _exit_tree() -> void:
	FrameBudget.effects(&"bars", 0)


func reset() -> void:
	_to_place.clear()
	_health.clear()
	_shields.clear()
	_forget_movers()
	if _pips_ready():
		_bar_store.bars_clear()
	stickers.clear()
	_incoming.clear()
	_frame_tick = -1
	gun = ""


## One part of {t: "hp", k, part, parts, l: [unit, health in thousandths, ...]}: the full list of
## damaged entities near the camera, used once its last part is in. That part has `s`, the same for energy shields.
func handle_health(msg: Dictionary) -> void:
	var k := int(msg.get("k", 0))
	if k != _frame_tick:
		_frame_tick = k
		_incoming = {}
	var list = msg.get("l")
	if list is Array:
		var i := 0
		while i + 1 < list.size():
			_incoming[int(list[i])] = int(list[i + 1]) / 1000.0
			i += 2
	if int(msg.get("part", 1)) >= int(msg.get("parts", 1)):
		_health = _incoming
		_incoming = {}
		_shields = {}
		var s = msg.get("s")
		if s is Array:
			for i in range(0, s.size() - 1, 2):
				_shields[int(s[i])] = int(s[i + 1]) / 1000.0
		if pips and _pips_ready():
			_place_bars()


## {t: "died", u, p, x, y, cx?, cy?, dt?, dmg?, src?}: a dead mover goes at once rather than when it stops showing up in
## `mv`; a building's `del` comes separately.
func handle_died(msg: Dictionary) -> void:
	var unit := int(msg.get("u", 0))
	_health.erase(unit)
	_shields.erase(unit)
	if avatar != null and unit != 0 and unit == avatar.unit:
		# No `me` comes while the character is dead: its shield's bar would stay where it died until the respawn.
		avatar.shield = 0
		avatar.max_shield = 0
	if pips and _pips_ready():
		_bar_store.bars_remove(unit)
	if unit != 0:
		var cause: Variant = Vector3(int(msg["cx"]) / 256.0, 0.0, int(msg["cy"]) / 256.0) if msg.has("cx") and msg.has("cy") else null
		var dt := str(msg.get("dt", ""))
		var dmg := int(msg.get("dmg", 0))
		var src := str(msg.get("src", ""))
		if movers != null and movers.creatures != null:
			movers.creatures.set_pending_death(unit, cause, dt, dmg, src)
		movers.remove(unit)
		if movers != null and movers.creatures != null:
			movers.creatures.clear_pending_death(unit)


func _process(delta: float) -> void:
	_update_aim()
	if pips and _pips_ready():
		_place_more()
		_update_pips()
	else:
		_update_bars()


func uses_stream_weapon() -> bool:
	return STREAM_WEAPONS.has(gun)


## What the character turns and holds its gun towards (character_anim.gd): the aim point, or with
## Space the nearest enemy (except stream weapons, which always follow the cursor ground point).
func _update_aim() -> void:
	if avatar == null:
		return
	var target = null
	if aim_mode == 1 or (aim_mode == 0 and not flame_lock_old and uses_stream_weapon()):
		target = Vector3(aim.x, 0.4, aim.y)
	elif aim_mode == 0:
		var found = movers.nearest_enemy(avatar.position, GUN_RANGE)
		if found != null:
			var enemy: Vector3 = found
			target = enemy + Vector3(0, 0.4, 0)
	avatar.aim_target = target


## The movers' record store packs the pips (without the native library, or with one from before them, the old bars).
func _pips_ready() -> bool:
	if not _bar_store_asked and movers != null:
		_bar_store_asked = true
		var store: RefCounted = movers.records.store()
		if store != null and store.has_method(&"bars_heard"):
			_bar_store = store
	return _bar_store != null


func _forget_movers() -> void:
	_units.clear()
	_feet.clear()
	_dims.clear()
	_ratios.clear()
	_kinds.clear()


## With each `hp` list: tells the store where the bars are of what stands still, new ones and a few of the others again
## (turned, or under the mist by now), and notes what moves. Each frame then only asks where the movers are.
func _place_bars() -> void:
	_forget_movers()
	_to_place.clear()
	var fog := movers.fog
	var mist: bool = fog != null and fog.has_method("exploring") and fog.exploring()
	for unit: int in _bar_store.bars_heard(_health, _shields, BARS_PLACED, BARS_LOOKED_AT_AGAIN):
		if avatar != null and unit == avatar.unit:
			continue  # each frame, _update_pips
		var moving: ProtoDB.EntityProto = world.protos.entity(movers.proto_of(unit)) if movers.proto_of(unit) != 0 else null
		if moving != null:
			_bar_store.bars_moving(unit)
			var at: Variant = movers.position_of(unit) if mist else null
			if at == null or fog.seen(Vector2((at as Vector3).x, (at as Vector3).z)):
				_note_mover(unit, moving.box_max.y, moving.size().x)
			continue
		_to_place.append(unit)
	_to_place.reverse()  # (taken from the end)
	_place_standing(BARS_AT_ONCE, 0x7fffffffffff)


## The rest of them, as the frame has room. (Any left when the next list comes are asked about again: bars_heard.)
func _place_more() -> void:
	var allow := FrameBudget.effects(&"bars", _to_place.size())
	if allow <= 0:
		return
	var t0 := Time.get_ticks_usec()
	_place_standing(BARS_PLACED, t0 + allow)
	FrameBudget.effects_spent(&"bars", Time.get_ticks_usec() - t0, _to_place.size())


## Tells the store where the bars of what stands are: of `most` at most, none begun after `until` (µs) but the first.
func _place_standing(most: int, until: int) -> void:
	var fog := movers.fog
	var mist: bool = fog != null and fog.has_method("exploring") and fog.exploring()
	for i in mini(most, _to_place.size()):
		if i > 0 and Time.get_ticks_usec() >= until:
			return
		var last := _to_place.size() - 1
		var unit := _to_place[last]
		_to_place.resize(last)
		if not _health.has(unit) and not _shields.has(unit):
			continue  # it died meanwhile (handle_died)
		var rec: WorldMirror.Rec = world.entities.get(unit)
		var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id) if rec != null else null
		if proto == null or (mist and not fog.seen(rec.pos)):
			_bar_store.bars_remove(unit)
			continue
		var box := proto.size()
		if posmod(rec.dir, 8) == 4:  # turned east or west
			box = Vector2(box.y, box.x)
		_bar_store.bars_place(unit, Vector3(rec.pos.x, 0.0, rec.pos.y), Vector3(box.x * 0.5, box.y * 0.5, box.x))


## The bars of a mover: `reach` all round from its feet, `wide` as its selection box; a shield's a row below its health.
func _note_mover(unit: int, reach: float, wide: float) -> void:
	if _health.has(unit):
		_note_bar(unit, reach, wide, float(_health[unit]), HEALTH, 0)
	if _shields.has(unit):
		_note_bar(unit, reach, wide, float(_shields[unit]), SHIELD, 1 if _health.has(unit) else 0)


func _note_bar(unit: int, reach: float, wide: float, ratio: float, kind: int, row: int) -> void:
	_units.append(unit)
	_feet.append(Vector3.ZERO)
	_dims.append(reach)
	_dims.append(-1.0)
	_dims.append(wide)
	_dims.append(row)
	_ratios.append(ratio)
	_kinds.append(kind)


## Factorio's bars: under each damaged entity's selection box as the camera sees it.
func _update_pips() -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null or not bars_wanted():
		_pips_shown = false
		_show_pips(_pips, 0)
		_show_pips(_mover_pips, 0)
		return
	var face := cam.global_transform.basis
	if _bar_store.bars_changed() or face != _packed_for or not _pips_shown:
		var standing: int = _bar_store.bars_count()
		if standing > 0:
			_room_for(_pips, standing)
			RenderingServer.multimesh_set_buffer(_pips.multimesh.get_rid(), _bar_store.bars_pack(face, _pips.multimesh.instance_count))
		_packed_for = face
		_pips_shown = true
		_show_pips(_pips, standing)
	# What moves, and last the character's own: its place is the drawn one, its shield is in `me` every tick, hit or not.
	var others := _units.size()
	if avatar != null and avatar.unit != 0 and avatar.visible:  # (unseen: the remote view elsewhere, a pod's ride)
		if _health.has(avatar.unit):
			_note_bar(avatar.unit, AVATAR_BOX.y, AVATAR_BOX.x, float(_health[avatar.unit]), HEALTH, 0)
		if avatar.vehicle == 0 and avatar.shield < avatar.max_shield:
			_note_bar(avatar.unit, AVATAR_BOX.y, AVATAR_BOX.x, float(avatar.shield) / avatar.max_shield, SHIELD, 1 if _health.has(avatar.unit) else 0)
	var n := _units.size()
	if n > 0:
		_slots = movers.drawn_slots(_units, _feet)
		for i in range(others, n):
			_slots[i] = -1
			_feet[i] = avatar.position + avatar.lifted()
		_room_for(_mover_pips, n)
		RenderingServer.multimesh_set_buffer(_mover_pips.multimesh.get_rid(), _bar_store.pack_health_pips(face, _feet, _slots, _dims,
			_ratios, _kinds, _mover_pips.multimesh.instance_count))
		_units.resize(others)
		_feet.resize(others)
		_dims.resize(others * 4)
		_ratios.resize(others)
		_kinds.resize(others)
	_show_pips(_mover_pips, n)


static func _room_for(mmi: MultiMeshInstance3D, n: int) -> void:
	if mmi.multimesh.instance_count < n:
		mmi.multimesh.instance_count = n * 2


static func _show_pips(mmi: MultiMeshInstance3D, n: int) -> void:
	if mmi.multimesh.visible_instance_count != n:
		mmi.multimesh.visible_instance_count = n


## Bars face the camera: a dark back and a fill from green to red, drawn over everything.
func _update_bars() -> void:
	var cam := get_viewport().get_camera_3d()
	var back := _back.multimesh
	var fill := _fill.multimesh
	if cam == null or _health.is_empty() or not bars_wanted():
		back.visible_instance_count = 0
		fill.visible_instance_count = 0
		return
	if back.instance_count < _health.size():
		back.instance_count = _health.size() * 2
		fill.instance_count = _health.size() * 2
	var nat := MoverRecords.native()
	if nat != null:
		var positions := PackedVector3Array()
		var ratios := PackedFloat32Array()
		positions.resize(_health.size())
		ratios.resize(_health.size())
		var n := 0
		for unit in _health:
			var p: Variant = _bar_position(int(unit))
			if p == null:
				continue
			positions[n] = p as Vector3
			ratios[n] = float(_health[unit])
			n += 1
		if n > 0:
			if n < positions.size():
				positions.resize(n)
				ratios.resize(n)
			var bufs: Array = nat.pack_health_bars(cam.global_transform.basis, positions, ratios, BAR_SIZE, back.instance_count)
			RenderingServer.multimesh_set_buffer(back.get_rid(), bufs[0])
			RenderingServer.multimesh_set_buffer(fill.get_rid(), bufs[1])
		back.visible_instance_count = n
		fill.visible_instance_count = n
		return
	var face := cam.global_transform.basis
	var back_shape := face * Basis.from_scale(Vector3(BAR_SIZE.x, BAR_SIZE.y, 1.0))
	var right := face.x.normalized()
	var toward := face.z.normalized() * 0.01
	var n := 0
	for unit in _health:
		var p = _bar_position(int(unit))
		if p == null:
			continue
		var at: Vector3 = p
		var ratio: float = clampf(_health[unit], 0.0, 1.0)
		back.set_instance_transform(n, Transform3D(back_shape, at))
		back.set_instance_color(n, Color(0.05, 0.05, 0.05, 0.8))
		var w := maxf(BAR_SIZE.x * ratio, 0.001)
		var centre := at - right * (BAR_SIZE.x - w) * 0.5 + toward
		var fill_shape := face * Basis.from_scale(Vector3(w, BAR_SIZE.y * 0.7, 1.0))
		fill.set_instance_transform(n, Transform3D(fill_shape, centre))
		fill.set_instance_color(n, Color(0.9, 0.2, 0.15).lerp(Color(0.3, 0.85, 0.25), ratio))
		n += 1
	back.visible_instance_count = n
	fill.visible_instance_count = n


func _bar_position(unit: int) -> Variant:
	if avatar != null and unit == avatar.unit:
		return avatar.position + Vector3(0, AVATAR_BAR_HEIGHT, 0) + avatar.lifted()  # over the drawn head (1.7)
	var fog := movers.fog
	var mist: bool = fog != null and fog.has_method("exploring") and fog.exploring()
	var mover = movers.position_of(unit)
	if mover != null:
		var at: Vector3 = mover
		if mist and not fog.seen(Vector2(at.x, at.z)):
			return null
		return at + Vector3(0, MOVER_BAR_HEIGHT, 0)
	var rec: WorldMirror.Rec = world.entities.get(unit)
	if rec == null or (mist and not fog.seen(rec.pos)):
		return null
	var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
	var height := Visuals.height_for(proto) if proto != null else 1.0
	return Vector3(rec.pos.x, height + BAR_LIFT, rec.pos.y)


static func _bar_material(priority: int) -> ShaderMaterial:
	# Vertex colours over everything, lifted with the entity onto the hills (ground_height.gd).
	return GroundHeight.overlay_material(priority)
