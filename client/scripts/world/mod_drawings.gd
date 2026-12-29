extends Node3D
## Mods' drawings in the world (`rdr`, docs/PROTOCOL.md): text, lines, circles and rectangles that mods draw with
## LuaRendering near the player. Off unless `--mod-drawings=on` (the hello then says `dr` 1). The shapes are made
## into meshes by ScriptDrawNative when they change; only those hanging on something that moves are touched each frame,
## by the same class. Texts are Label3Ds.

const GroundHeight := preload("res://scripts/world/ground_height.gd")
const InterfaceState := preload("res://scripts/ui/interface_state.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const Shader_ := preload("res://shaders/mod_drawing.gdshader")
const Through := preload("res://shaders/mod_drawing_through.gdshader")

const KIND_TEXT := 1
const FLAG_ALT := 1
const FLAG_ZOOM := 8
## At most this often are the meshes made again: a drawing on a moving thing is resent all the time.
const REBUILD_MS := 100
## The most drawings moved with their entity each frame; more than these stay where the bridge last read them.
const MAX_FOLLOW := 128
## The most texts shown.
const MAX_TEXTS := 200
## A text of scale 1 is half a tile high.
const TEXT_SIZE := 32
const TEXT_TILES := 0.5
const TEXT_HEIGHT := 0.4

## The most blinking drawings; more than these are shown steadily.
const MAX_BLINK := 64


## Settings > Interface > Show mods' drawings (off), or what `--mod-drawings=on|off` says.
static func wanted() -> bool:
	var given := Switches.value("--mod-drawings", "")
	return given == "on" if given != "" else bool(Settings.get_value("interface", "mod_drawings"))

## MoverLayer (position_of), or null.
var movers: Node = null
## The player's own character, which the movers don't draw.
var avatar: Node3D = null
var alt_mode := false:
	set(on):
		alt_mode = on
		_dirty = true

var _records := {}  # id -> record
var _bases := {}  # id -> where its entity was drawn when the record came
var _dirty := false
var _native: RefCounted = null
var _over: ShaderMaterial
var _ground: ShaderMaterial
var _mesh: MeshInstance3D = null
var _follow_units := PackedInt64Array()
var _follow_bases := PackedVector3Array()
var _follow_nodes: Array = []
var _blinking: Array = []  # [[node, interval in ticks]]
var _told_cap := false
var _built := -REBUILD_MS  # when the meshes were last made
var _tag_re := RegEx.create_from_string(r"\[[^\]]*\]")


func _ready() -> void:
	if not ClassDB.class_exists("ScriptDrawNative"):
		if wanted():
			push_warning("mod drawings: the native library has no ScriptDrawNative")
		set_process(false)
		return
	_native = ClassDB.instantiate("ScriptDrawNative")
	var through := ShaderMaterial.new()
	through.shader = Through
	_over = ShaderMaterial.new()
	_over.shader = Shader_
	_over.next_pass = through
	_ground = ShaderMaterial.new()
	_ground.shader = Shader_
	var bridge := get_node_or_null("/root/Bridge")  # (none in a test of its own)
	if bridge != null:
		bridge.connect("message_received", on_message)


func on_message(msg: Dictionary) -> void:
	var t := str(msg.get("t", ""))
	if t == "welcome" or t == "surface":
		clear()
		_told_cap = false
		return
	if t != "rdr" or _native == null:
		return
	if int(msg.get("clear", 0)) == 1:
		clear()
	if int(msg.get("more", 0)) > 0 and not _told_cap:
		_told_cap = true
		print("mod drawings: more than 2000 near; the nearest are shown")
	var gone: Variant = msg.get("x")
	if gone is Array:
		for id in gone:
			_forget(int(id))
	var added: Variant = msg.get("a")
	if added is Array:
		for rec in added:
			if not (rec is Array) or (rec as Array).size() < 13:
				continue
			var id := int(rec[0])
			_forget(id)
			_records[id] = rec
			var unit := _unit_of(rec)
			if unit != 0:
				var at: Variant = position_of(unit)
				if at is Vector3:
					_bases[id] = at
	_dirty = true


func clear() -> void:
	_records.clear()
	_bases.clear()
	_dirty = true


func count() -> int:
	return _records.size()


func _forget(id: int) -> void:
	_records.erase(id)
	_bases.erase(id)
	_dirty = true


## The entity a record hangs on: its first point's, when all its points say the same; 0 otherwise.
func _unit_of(rec: Array) -> int:
	var kind := int(rec[1])
	var unit := int(rec[8])
	if (kind == 2 or kind == 4) and int(rec[11]) != unit:
		return 0
	return unit


## Where the thing of `unit` is drawn now, or null: a mover, or the player's own character. Buildings don't move.
func position_of(unit: int) -> Variant:
	if avatar != null and unit == int(avatar.get("unit")):
		return avatar.global_position if avatar.visible else null
	return movers.call("position_of", unit) if movers != null else null


## (No expiry of its own: the bridge says when a drawing is gone, so one a mod keeps extending, or a paused
## game's, stays.)
func _process(_delta: float) -> void:
	if _dirty and Time.get_ticks_msec() - _built >= REBUILD_MS:
		_built = Time.get_ticks_msec()
		rebuild()
	visible = not InterfaceState.hidden()
	if not _follow_nodes.is_empty():
		_native.follow(self, _follow_units, _follow_bases, _follow_nodes)
	if not _blinking.is_empty():
		var ticks := Time.get_ticks_msec() * 60 / 1000
		for pair in _blinking:
			(pair[0] as Node3D).visible = (ticks / int(pair[1])) % 2 == 0


## Everything made again from the records held.
func rebuild() -> void:
	_dirty = false
	for child in get_children():
		child.queue_free()
		remove_child(child)
	_mesh = null
	_follow_units.clear()
	_follow_bases.clear()
	_follow_nodes.clear()
	_blinking.clear()
	var still: Array = []
	var texts := 0
	for id in _records:
		var rec: Array = _records[id]
		if (int(rec[2]) & FLAG_ALT) != 0 and not alt_mode:
			continue
		var node: Node3D = null
		if int(rec[1]) == KIND_TEXT:
			if texts >= MAX_TEXTS:
				continue
			texts += 1
			node = _label(rec)
			add_child(node)
		# (A blinking one is its own node; its holder below moves, the node itself is shown and hidden.)
		var blink := int(rec[2]) >> 5
		if blink > 0 and _blinking.size() < MAX_BLINK:
			if node == null:
				node = _shapes([rec])
				if node == null:
					continue
				add_child(node)
			_blinking.append([node, blink])
		if _bases.has(id) and _follow_nodes.size() < MAX_FOLLOW:
			if node == null:
				node = _shapes([rec])
				if node == null:
					continue
				add_child(node)
			else:
				# (The node keeps its own place; a parent is moved.)
				var holder := Node3D.new()
				remove_child(node)
				holder.add_child(node)
				add_child(holder)
				node = holder
			_follow_units.append(_unit_of(rec))
			_follow_bases.append(_bases[id])
			_follow_nodes.append(node)
		elif node == null:
			still.append(rec)
	if not still.is_empty():
		_mesh = _shapes(still)
		if _mesh != null:
			add_child(_mesh)


## One mesh of the shapes of `recs`, or null.
func _shapes(recs: Array) -> MeshInstance3D:
	var parts: Array = _native.build(recs)
	var mesh := ArrayMesh.new()
	for i in parts.size():
		var arrays: Array = parts[i]
		if arrays.is_empty():
			continue
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_material(mesh.get_surface_count() - 1, _over if i == 0 else _ground)
	if mesh.get_surface_count() == 0:
		return null
	var out := MeshInstance3D.new()
	out.mesh = mesh
	out.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# (The hills lift it in the shader, past the box.)
	out.extra_cull_margin = 64.0
	return out


func _label(rec: Array) -> Label3D:
	var l := Label3D.new()
	var x := float(rec[9]) / 256.0
	var z := float(rec[10]) / 256.0
	l.position = Vector3(x, GroundHeight.at(x, z) + TEXT_HEIGHT, z)
	var scale_: float = float(rec[11]) / 1000.0
	l.font_size = TEXT_SIZE
	l.pixel_size = TEXT_TILES * scale_ / TEXT_SIZE
	var turn := float(rec[14]) / 1000.0
	if turn == 0.0:
		l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	else:
		# (A turned text lies flat, as seen from above in Factorio; 1 is a whole turn clockwise.)
		l.rotation = Vector3(-PI / 2.0, -turn * TAU, 0.0)
	if (int(rec[2]) & FLAG_ZOOM) != 0:
		l.fixed_size = true
		l.pixel_size = 0.0008 * scale_
	l.no_depth_test = true
	l.outline_size = 6
	var h := int(rec[12])
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER if h == 1 else (HORIZONTAL_ALIGNMENT_RIGHT if h == 2 else HORIZONTAL_ALIGNMENT_LEFT)
	var v := int(rec[13])
	l.vertical_alignment = VERTICAL_ALIGNMENT_TOP if v == 0 else (VERTICAL_ALIGNMENT_CENTER if v == 1 else VERTICAL_ALIGNMENT_BOTTOM)
	var a := clampf(float(rec[6]) / 255.0, 0.0, 1.0)
	var k := 1.0 / a if a > 0.0 else 1.0
	l.modulate = Color(minf(float(rec[3]) / 255.0 * k, 1.0), minf(float(rec[4]) / 255.0 * k, 1.0), minf(float(rec[5]) / 255.0 * k, 1.0), a)
	l.outline_modulate = Color(0, 0, 0, a)
	l.text = _tag_re.sub(LocaleNames.localise(rec[15]), "", true)
	return l
