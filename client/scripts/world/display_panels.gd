extends Node3D
## Factorio's display panels in the world: over each panel near the camera's focus the icon of the
## message it shows, always, as Factorio draws it on the panel; its text over that while the mouse is
## on the panel, and its first line in Alt-mode when the panel's "Always show in Alt-mode" is set.
## From the record's `extra.dpm` ([icon type, icon name, text, show], display_panel.lua in the
## bridge), changed by `aiu` dpm (world.gd panels_changed). The map's tags (show in chart) are not
## drawn here.
##
## Batched: one MultiMesh per icon picture (billboards, as lamp_lights.gd's glows), a small pool of
## Label3Ds for the text (as stop_labels.gd). Panels are found per chunk and kept until that chunk's
## entities or panels change; the MultiMeshes are filled again only when the set shown changes, looked
## at REFRESH times a second, so a frame with nothing new costs a timer.
## --display-panels=off: nothing drawn, as before.

const RecordScan := preload("res://scripts/world/record_scan.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const SignalKit := preload("res://scripts/ui/factorio/signal_kit.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const InterfaceState := preload("res://scripts/ui/interface_state.gd")
const Switches := preload("res://scripts/switches.gd")

## The icon's centre over the ground, and its size (tiles): about the panel's top, a little smaller than
## the panel, as Factorio's icon fills most of its 1x1 face.
const ICON_HEIGHT := 1.15
const ICON_TILES := 0.6
## The text over the icon.
const TEXT_HEIGHT := 1.75
## Chunks round the focus looked at, and the most labels shown.
const CHUNK_RADIUS := 3
const MAX_LABELS := 32
const REFRESH := 0.25

## --display-panels=off: no messages over display panels.
static var enabled := Switches.value("--display-panels", "on") != "off"

var world: WorldMirror
var alt_mode := false
## The player input (player_input.gd): its `hovered` record shows its panel's whole text.
var player: Object = null

var _wired: WorldMirror = null
var _panels := {}  # chunk -> [[position Vector2, key, icon key, texture or null, text, show], ...]
var _layers := {}  # icon key -> MultiMeshInstance3D
var _labels: Array[Label3D] = []
var _timer := 0.0
var _shown_key := ""
var _tag_re := RegEx.create_from_string(r"\[[^\]]*\]")
## Icons and labels drawn (tests).
var icons_drawn := 0
var layer_fills := 0
## Where each picture's icons were put last (tests: a headless renderer keeps no instance transforms).
var placed := {}  # icon key -> PackedVector3Array


func _exit_tree() -> void:
	_unwire()


func _unwire() -> void:
	if is_instance_valid(_wired):
		if _wired.entities_changed.is_connected(_on_changed):
			_wired.entities_changed.disconnect(_on_changed)
			_wired.ghost_hidden.disconnect(_on_changed)
		if _wired.panels_changed.is_connected(_on_changed):
			_wired.panels_changed.disconnect(_on_changed)
		if _wired.world_reset.is_connected(_on_reset):
			_wired.world_reset.disconnect(_on_reset)
	_wired = null


func _on_changed(c: Vector2i) -> void:
	_panels.erase(c)  # looked at again by refresh(), which draws again only if what it finds differs


## The world was forgotten: its signs with it, at once; the next look is in the next frame.
func _on_reset() -> void:
	_panels.clear()
	_show([], "")
	_timer = 0.0


func _sync_world() -> void:
	if _wired == world:
		return
	_unwire()
	_wired = world
	_panels.clear()
	_shown_key = ""
	if world != null:
		world.entities_changed.connect(_on_changed)
		world.ghost_hidden.connect(_on_changed)  # (C++ leaves a hidden one out: unhidden, its chunk is looked at again)
		world.panels_changed.connect(_on_changed)
		world.world_reset.connect(_on_reset)


func _process(delta: float) -> void:
	_timer -= delta
	if _timer > 0.0:
		return
	_timer = REFRESH
	refresh()


## Looks at the panels round the focus and, if what is shown changed, draws them again.
func refresh() -> void:
	_sync_world()
	if world == null or not enabled or InterfaceState.hidden():
		if _shown_key != "off":
			_show([], "off")
		return
	var f: Vector2 = world.focus()
	var fc := Vector2i(floori(f.x / 32.0), floori(f.y / 32.0))
	var found: Array = []
	for dx in range(-CHUNK_RADIUS, CHUNK_RADIUS + 1):
		for dy in range(-CHUNK_RADIUS, CHUNK_RADIUS + 1):
			var c := fc + Vector2i(dx, dy)
			if not _panels.has(c):
				_panels[c] = _find(c)
			found.append_array(_panels[c])
	var hovered: Variant = player.get("hovered") if player != null else null
	var hover_key: Variant = (hovered as WorldMirror.Rec).key if hovered is WorldMirror.Rec else null
	var heights := PackedFloat32Array()  # ground arriving under a panel moves its icon and text
	for p: Array in found:
		var at: Vector2 = p[0]
		heights.append(GroundHeight.lift(Vector3(at.x, 0.0, at.y)).y)
	var key := "%s|%s|%s|%d|%d" % [fc, alt_mode, hover_key, found.hash(), hash(heights)]
	if _shown_key != "" and key == _shown_key:
		return
	_show(found, key, hover_key)


var records_read := 0  # records read by _find (tests)


## The display panels of a chunk with a message: [position, key, icon key, texture or null, text, show].
func _find(c: Vector2i) -> Array:
	var out: Array = []
	var cv = world.chunks.get(c)
	if cv == null or RecordScan.none_of(world, c, ["display-panel"]):
		return out
	# (C++ finds those with a message: a chunk's other records, mostly belts, are not read here.)
	for r: WorldMirror.Rec in (RecordScan.having(cv.entities, "dpm") if RecordScan.ready() else cv.entities.values()):
		records_read += 1
		var m = r.extra.get("dpm")
		if not (m is Array) or (m as Array).size() < 4:
			continue
		var proto = world.protos.entity(r.proto_id)
		if proto == null or proto.type != "display-panel":
			continue
		var kind := str(m[0])
		var name := str(m[1])
		var text: String = _tag_re.sub(str(m[2]), "", true).strip_edges()
		var tex: Texture2D = SignalKit.icon(kind, name) if name != "" else null
		out.append([r.pos, r.key, kind + ":" + name, tex, text, int(m[3])])
	return out


## The text a panel shows now: all of it while hovered, its first line in Alt-mode with show set, else none.
func panel_text(p: Array, hover_key: Variant) -> String:
	var text := str(p[4])
	if text == "":
		return ""
	if hover_key != null and typeof(p[1]) == typeof(hover_key) and p[1] == hover_key:
		return text
	if alt_mode and int(p[5]) == 1:
		return text.get_slice("\n", 0)
	return ""


func _show(found: Array, key: String, hover_key: Variant = null) -> void:
	_shown_key = key
	# The icons, one MultiMesh a picture.
	var by_icon := {}
	for p in found:
		if p[3] == null:
			continue
		var list: Array = by_icon.get(p[2], [])
		if list.is_empty():
			by_icon[p[2]] = list
		list.append(p)
	icons_drawn = 0
	for ik in _layers:
		if not by_icon.has(ik):
			(_layers[ik] as MultiMeshInstance3D).visible = false
	for ik in by_icon:
		var list: Array = by_icon[ik]
		var layer: MultiMeshInstance3D = _layers.get(ik)
		if layer == null:
			layer = _make_layer(list[0][3])
			_layers[ik] = layer
		_fill(layer, list)
		icons_drawn += list.size()
	layer_fills += 1
	# The texts, nearest the focus first.
	var texts: Array = []
	for p in found:
		var t := panel_text(p, hover_key)
		if t != "":
			texts.append([p[0], t])
	if texts.size() > MAX_LABELS and world != null:
		var f: Vector2 = world.focus()
		texts.sort_custom(func(a, b) -> bool: return (a[0] as Vector2).distance_squared_to(f) < (b[0] as Vector2).distance_squared_to(f))
		texts.resize(MAX_LABELS)
	while _labels.size() < texts.size():
		var l := _make_label()
		add_child(l)
		_labels.append(l)
	for i in _labels.size():
		var l := _labels[i]
		l.visible = i < texts.size()
		if l.visible:
			var at: Vector2 = texts[i][0]
			if l.text != str(texts[i][1]):
				l.text = str(texts[i][1])
			l.position = GroundHeight.lift(Vector3(at.x, TEXT_HEIGHT, at.y))


func _fill(layer: MultiMeshInstance3D, list: Array) -> void:
	var mm := layer.multimesh
	if mm.instance_count < list.size():
		mm.instance_count = maxi(list.size(), mm.instance_count * 2)
	var spots := PackedVector3Array()
	for i in list.size():
		var at: Vector2 = list[i][0]
		var spot := GroundHeight.lift(Vector3(at.x, ICON_HEIGHT, at.y))
		spots.append(spot)
		mm.set_instance_transform(i, Transform3D(Basis(), spot))
	placed[list[0][2]] = spots
	mm.visible_instance_count = list.size()
	layer.visible = list.size() > 0


func _make_layer(tex: Texture2D) -> MultiMeshInstance3D:
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE * ICON_TILES
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	m.alpha_scissor_threshold = 0.5
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	m.albedo_texture = tex
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = quad
	mm.instance_count = 0
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = m
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.visible = false
	add_child(mmi)
	return mmi


## How many texts are shown (tests).
func texts_shown() -> int:
	var n := 0
	for l in _labels:
		n += 1 if l.visible else 0
	return n


## The texts shown (tests).
func texts() -> Array[String]:
	var out: Array[String] = []
	for l in _labels:
		if l.visible:
			out.append(l.text)
	return out


func _make_label() -> Label3D:
	var l := Label3D.new()
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.fixed_size = true
	l.pixel_size = 0.0006
	l.font_size = 20
	l.outline_size = 8
	l.outline_modulate = Color(0, 0, 0, 0.85)
	l.no_depth_test = true
	l.render_priority = 10
	var f := Kit.font("bold")
	if f != null:
		l.font = f
	return l
