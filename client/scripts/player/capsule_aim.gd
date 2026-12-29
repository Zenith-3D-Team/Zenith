extends Node3D
## Throwing what's in the cursor, as Factorio does with grenades, cliff explosives, poison, slowdown
## and robot capsules: the throw range is drawn as a circle round the character and the blast
## area at the cursor (red when out of range); a left click throws (`throw`), holding it keeps
## throwing at the capsule's pace. Fish and other use-on-self capsules are eaten on a click.

const GroundHeight := preload("res://scripts/world/ground_height.gd")
const ActionSounds := preload("res://scripts/player/action_sounds.gd")

## Seconds between throws when the capsule names no cooldown (a grenade's is 30 ticks); the capsule's own
## (`iuse` "c" 6th value, ticks) otherwise: a defender capsule's is 15.
const REPEAT := 0.5
const SEGMENTS := 64

## Where the last capsule went and when (msec), so weapon_fx.gd lands it there on its arc.
static var last_target := Vector2(INF, INF)
static var last_msec := -100000

## player_input (hud, avatar); untyped to keep the scripts apart.
var pi: Node

var _mesh := ImmediateMesh.new()
var _mi := MeshInstance3D.new()
## The rings ride on an add-on's hills (ground_height.gd), as the ground does.
var _ok_mat := GroundHeight.mark_material(Color(1.0, 1.0, 1.0, 0.55), false, GroundHeight.AREA_PRIORITY)
var _bad_mat := GroundHeight.mark_material(Color(1.0, 0.3, 0.25, 0.6), false, GroundHeight.AREA_PRIORITY)
## msec before which nothing is thrown: the cooldown holds across clicks, not only while held.
var _next_msec := 0
static var _tools_nat: RefCounted = null


static func _nat() -> RefCounted:
	if _tools_nat == null and ClassDB.class_exists(&"PlayerToolsNative"):
		_tools_nat = ClassDB.instantiate(&"PlayerToolsNative")
	return _tools_nat


func _ready() -> void:
	_mi.mesh = _mesh
	_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_mi)
	visible = false


## [action type, range, radius] for a capsule item (`iuse` "c"), or [].
func use_of(item: String) -> Array:
	var u: Dictionary = pi.hud.ui.model.item_uses.get(item, {})
	return u.get("c", [])


func in_range(item: String, at: Vector2) -> bool:
	var use := use_of(item)
	if use.is_empty() or pi.avatar == null or str(use[0]) == "use-on-self":
		return true
	var r := float(use[1])
	var nat := _nat()
	if nat != null:
		return bool(nat.call(&"capsule_in_range", pi.avatar.ground_position() as Vector2, at, r, false))
	return r <= 0.0 or (pi.avatar.ground_position() as Vector2).distance_to(at) <= r + 0.5


func update_preview(item: String, has_ground: bool, ground: Vector2) -> void:
	var use := use_of(item)
	visible = has_ground and not use.is_empty() and str(use[0]) != "use-on-self" and pi.avatar != null
	if not visible:
		return
	var centre: Vector2 = pi.avatar.ground_position()
	_mesh.clear_surfaces()
	_mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	_ring(centre, float(use[1]))
	var blast := maxf(float(use[2]), 0.5)
	_ring(ground, blast)
	_mesh.surface_end()
	_mi.material_override = _ok_mat if in_range(item, ground) else _bad_mat


func _ring(c: Vector2, r: float) -> void:
	var y := 0.05 if GroundHeight.is_on() else 0.02
	var nat := _nat()
	if nat != null:
		var verts: PackedVector3Array = nat.call(&"capsule_ring_verts", c, r, y, SEGMENTS)
		for v in verts:
			_mesh.surface_add_vertex(v)
		return
	for i in SEGMENTS:
		var a := TAU * i / SEGMENTS
		var b := TAU * (i + 1) / SEGMENTS
		_mesh.surface_add_vertex(Vector3(c.x + cos(a) * r, y, c.y + sin(a) * r))
		_mesh.surface_add_vertex(Vector3(c.x + cos(b) * r, y, c.y + sin(b) * r))


## While the left button is held: throws now and then every REPEAT.
func hold(item: String, ground: Vector2, _delta: float) -> void:
	var now := Time.get_ticks_msec()
	if now < _next_msec:
		return
	var use := use_of(item)
	var ticks := float(use[3]) if use.size() > 3 and float(use[3]) > 0.0 else REPEAT * 60.0
	_next_msec = now + int(ticks / 60.0 * 1000.0)
	if not in_range(item, ground):
		ActionSounds.refuse(pi.hud, "Out of range")
		return
	var cmd := {"t": "throw", "item": item, "x": int(ground.x * 256.0), "y": int(ground.y * 256.0)}
	var hs: int = pi.hud.ui.build_slot() if item == str(pi.cursor_item) else 0
	if hs > 0:
		cmd["hs"] = hs  # thrown out of the held stack, as Factorio's cursor (L7)
	if item == str(pi.cursor_item) and pi.cursor_quality != "normal":
		cmd["q"] = pi.cursor_quality  # also without a held slot (quickbar, pipette)
	Bridge.send(cmd)
	last_target = ground
	last_msec = Time.get_ticks_msec()


func release() -> void:
	pass
