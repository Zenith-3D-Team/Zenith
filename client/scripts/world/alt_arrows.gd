extends Node3D
## Factorio's Alt-mode arrows (issue #9 part 2), as its Interface settings choose them: "Show
## inserter arrows in Alt-mode" (off by default) puts its yellow indication arrow where each
## inserter picks up and where it drops; "Show pump arrows" its blue fluid arrow where a pump's
## fluid leaves; "Show machine arrows" one at every fluid connection a machine uses, pointing in or
## out (both ways: Factorio's two-headed one), and the yellow arrow on the side a recycler drops its
## results. With Factorio's own sprites (core/graphics/arrows), flat over the ground and over
## everything, as its overlays are.
##
## A crafting machine shows only the connections its recipe uses (the record's `extra.fa`: 1 fluid
## in, 2 fluid out; boilers and pumps all theirs); where they are comes from the prototype's
## `eprops` (fb, ip / id, vp). Arrows are worked out per chunk when its records change and kept;
## each of the three sprites is one MultiMesh filled from the chunks in the camera's view, again
## only when that set or a chunk changes. Not in the 3D remote view's fog (remote_fog.gd).
##
## A crafting machine whose record has `fc` (L10: its connections and the fluid each takes or gives, as the
## bridge reads them) gets its arrows from those and the fluid's icon at each, as Factorio's Alt-mode draws it
## (PipeConnectionDefinition::hide_connection_info: "connection arrows and fluid icons"), one MultiMesh a
## fluid; --fluid-icons=off as before.

const WorldMirror := preload("res://scripts/world/world.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const AltOverlay := preload("res://scripts/ui/factorio/alt_overlay.gd")
const InterfaceState := preload("res://scripts/ui/interface_state.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const CursorOverlay := preload("res://scripts/player/cursor_overlay.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const Switches := preload("res://scripts/switches.gd")
const Wire := preload("res://scripts/util/wire.gd")
const DropLane := preload("res://scripts/player/drop_lane.gd")
const MirroredModels := preload("res://scripts/world/mirrored_models.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

## [sprite under core/graphics, size in tiles] for the three kinds: Factorio's utility sprites
## indication_arrow (64 px at scale 0.5) and fluid_indication_arrow(_both_ways) (48 px at 0.5).
const SPRITES := [["arrows/indication-arrow.png", 1.0], ["arrows/fluid-indication-arrow.png", 0.75],
	["arrows/fluid-indication-arrow-both-ways.png", 0.75]]
const INDICATION := 0
const FLUID := 1
const FLUID_BOTH := 2
## A fluid's icon at a connection (arrows_for's fourth kind; its fourth value the fluid).
const ICON := 3
const LIFT := 0.08
## Crafting machines: their connections show only while the recipe uses fluid that way.
const CRAFTERS := ["assembling-machine", "furnace"]
## What else "machine arrows" covers, every connection of theirs (as in 2.1.23 with a fresh config).
const MACHINES := ["boiler", "generator", "fusion-reactor", "fusion-generator"]
const PUMPS := ["pump", "offshore-pump"]

## Splitters' priority arrows: Factorio's Alt-mode draws its indication arrow on the half a splitter's
## input or output priority picks, pointing along the belt (input at the back, output at the front),
## and the filter icon on the output priority's half (alt_overlay.gd). --alt-splitter=old: no arrows,
## the filter icon in the middle, as before.
static var splitter_arrows_on := Switches.value("--alt-splitter").to_lower() != "old"
const SPLITTERS := ["splitter", "lane-splitter"]
## The arrow's size on a splitter's half (indication_arrow is a tile at scale 0.5).
const SPLITTER_ARROW := 0.5

## Combinators with an input and an output show Factorio's indication arrow at each end in Alt-mode, whatever the
## settings (its changelog: "Combinators input and output arrows in alt mode"): into the back, out of the front.
## --combinator-arrows=off: none.
static var combinator_arrows_on := Switches.on("--combinator-arrows")
const COMBINATORS := ["arithmetic-combinator", "decider-combinator", "selector-combinator"]

## --alt-arrows-opt=off: rebuild all MultiMeshes with fresh buffers and string key on every view shift.
static var opt_enabled := Switches.on("--alt-arrows-opt")
## The changed chunks' arrows worked out a slice a frame (nearest first), and a little each frame while
## Alt-mode is off so turning it on finds them ready (the owner's spike log: 58.6 ms in the frame
## Alt-mode came on, every chunk at once). --alt-marks-sliced=off: all at once when shown, as before
## (quality_marks.gd reads the same switch).
static var sliced := Switches.on("--alt-marks-sliced")
const ON_USEC := 2000
const OFF_USEC := 300
## Chunks' arrows worked out while Alt-mode was off (that _work_dirty said changed): refresh() redraws.
var _off_changed := false

var world: WorldMirror
var model  # ui_model.gd: eprops
var fog: Node = null  # remote_fog.gd
var alt_mode := false

var _layers: Array[MultiMeshInstance3D] = []
## Fluid icons by fluid (L10), made as a fluid is first drawn.
var _icon_layers := {}
var _chunk_arrows := {}  # chunk -> [[Transform3D], [Transform3D], [Transform3D], {fluid: [Transform3D]}] by kind
var _chunk_vers := {}  # chunk -> int revision
var _next_chunk_ver := 1
var _dirty := {}  # chunk -> true
var _all_dirty := true
var _shown_key := ""  # fallback key when --alt-arrows-opt=off
var _shown_chunks: Array[Vector2i] = []
var _last_shown: Array[Vector2i] = []
var _last_shown_hash := 0
var _last_fog_key: Array = []
var _last_cam_xform := Transform3D.IDENTITY
var _last_cam_proj := -1
var _last_cam_size := -1.0
var _last_cam_fov := -1.0
var _has_cam_snap := false
var _layer_bufs := {}  # kind (int) -> PackedFloat32Array
var _icon_bufs := {}  # fluid -> PackedFloat32Array
var _layer_sigs: Array = [[], [], []]
var _icon_sigs := {}  # fluid -> Array
var _layer_lists: Array = [[], [], []]
var _by_fluid_lists := {}  # fluid -> Array
var _wired_world: WorldMirror = null
var _nat: Object = null
var _settings_key := ""
var _settings_timer := 0.0
## Arrows drawn (tests).
var drawn := 0
## Fluid icons drawn (tests).
var icons_drawn := 0
## MultiMesh buffer uploads performed (tests).
var layer_uploads := 0


func _ready() -> void:
	for kind in SPRITES.size():
		# Factorio's sprite over everything, on the hills (ground_height.gd).
		var mat := GroundHeight.overlay_material(10, GuiAssets.core_sprite(str(SPRITES[kind][0])))
		var quad := QuadMesh.new()
		quad.orientation = PlaneMesh.FACE_Y
		quad.size = Vector2.ONE * float(SPRITES[kind][1])
		quad.material = mat
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = quad
		mm.visible_instance_count = 0
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mmi.visible = false
		add_child(mmi)
		_layers.append(mmi)
	_sync_world()


func _exit_tree() -> void:
	_disconnect_world()


func _disconnect_world() -> void:
	if is_instance_valid(_wired_world):
		if _wired_world.entities_changed.is_connected(_on_chunk_dirty):
			_wired_world.entities_changed.disconnect(_on_chunk_dirty)
		if _wired_world.alt_changed.is_connected(_on_chunk_dirty):
			_wired_world.alt_changed.disconnect(_on_chunk_dirty)
		if _wired_world.world_reset.is_connected(_on_reset):
			_wired_world.world_reset.disconnect(_on_reset)
	_wired_world = null


func _sync_world() -> void:
	if _wired_world == world:
		return
	_disconnect_world()
	_wired_world = world
	if world != null:
		world.entities_changed.connect(_on_chunk_dirty)
		world.alt_changed.connect(_on_chunk_dirty)
		world.world_reset.connect(_on_reset)


func _on_chunk_dirty(c: Vector2i) -> void:
	_dirty[c] = true


func _on_reset() -> void:
	_all_dirty = true


func _process(delta: float) -> void:
	_sync_world()
	_settings_timer -= delta
	if _settings_timer <= 0.0:
		_settings_timer = 0.5
		var key := "%s%s%s" % [Settings.get_value("interface", "alt_inserter_arrows"),
			Settings.get_value("interface", "alt_pump_arrows"), Settings.get_value("interface", "alt_machine_arrows")]
		if key != _settings_key:
			_settings_key = key
			_all_dirty = true
	var camera := get_viewport().get_camera_3d() if is_inside_tree() else null
	if not alt_mode or InterfaceState.hidden() or world == null or model == null or camera == null:
		for l in _layers:
			l.visible = false
		for l in _icon_layers.values():
			(l as MultiMeshInstance3D).visible = false
		if sliced and world != null and model != null and (_all_dirty or not _dirty.is_empty()):
			# (What changed is kept for refresh(): the arrows shown again must be made again then.)
			_off_changed = _work_dirty(OFF_USEC) or _off_changed
		return
	refresh(camera)


static func _fog_key(fog_node: Node) -> Array:
	if AltOverlay._exploring(fog_node):
		return [true, int(fog_node.exploration_revision)]
	return AltOverlay._fog_state_key(fog_node)


## Works out the dirty chunks' arrows and, if the chunks in view or any arrows changed, fills the
## MultiMeshes again.
func refresh(camera: Camera3D) -> void:
	_sync_world()
	var changed := _work_dirty(ON_USEC if sliced else -1) or _off_changed
	_off_changed = false
	_refill(camera, changed)


func _ensure_nat() -> bool:
	if _nat == null:
		if NativeLibrary.ensure() and ClassDB.class_exists(&"AltIconsNative"):
			_nat = ClassDB.instantiate(&"AltIconsNative")
	return _nat != null


## Works out the dirty chunks' arrows, `budget_usec` µs' worth (at least one; all when negative);
## whether any changed.
func _work_dirty(budget_usec: int) -> bool:
	var changed := false
	if _all_dirty:
		_all_dirty = false
		_chunk_arrows.clear()
		_chunk_vers.clear()
		if _nat != null:
			_nat.call("arrows_clear")
		_dirty.clear()
		_shown_key = ""
		_last_shown.clear()
		_last_shown_hash = 0
		_has_cam_snap = false
		for kind in _layer_sigs.size():
			_layer_sigs[kind] = []
		_icon_sigs.clear()
		if sliced and budget_usec >= 0:
			# Nearest the focus first, so what is on screen comes in the first frames.
			var order: Array = world.chunks.keys()
			var f: Vector2 = world.focus() if world.has_method("focus") else Vector2.ZERO
			var fc := Vector2(f.x / 32.0, f.y / 32.0)
			var nearer := func(a: Vector2i, b: Vector2i) -> bool:
				return Vector2(a).distance_squared_to(fc) < Vector2(b).distance_squared_to(fc)
			order.sort_custom(nearer)
			for c in order:
				_dirty[c] = true
		else:
			for c in world.chunks:
				_dirty[c] = true
		changed = true
	if _dirty.is_empty():
		return changed
	var t0 := Time.get_ticks_usec()
	var done: Array = []
	var has_nat := _ensure_nat()
	for c in _dirty:
		_chunk_arrows.erase(c)
		_chunk_vers.erase(c)
		var cv = world.chunks.get(c)
		var arrows: Array = chunk_arrows(cv) if cv != null else []
		if not arrows.is_empty():
			var ver := _next_chunk_ver
			_next_chunk_ver += 1
			_chunk_arrows[c] = arrows
			_chunk_vers[c] = ver
			if has_nat:
				_nat.call("arrows_set_chunk", c, ver, [arrows[0], arrows[1], arrows[2]], arrows[3])
		elif has_nat:
			_nat.call("arrows_erase_chunk", c)
		changed = true
		done.append(c)
		if budget_usec >= 0 and Time.get_ticks_usec() - t0 > budget_usec:
			break
	if done.size() >= _dirty.size():
		_dirty.clear()
	else:
		for c in done:
			_dirty.erase(c)
	return changed


## Fills the MultiMeshes from the chunks in view when they or (`changed`) their arrows changed.
func _refill(camera: Camera3D, changed: bool) -> void:
	if not opt_enabled:
		var planes := camera.get_frustum()
		var shown: Array = []
		for c in _chunk_arrows:
			if AltOverlay._chunk_in_view(c, planes) and (fog == null or fog.seen(Vector2(c) * 32.0 + Vector2(16, 16))):
				shown.append(c)
		var key := str(shown)
		if not changed and key == _shown_key:
			for l in _layers:
				l.visible = l.multimesh.visible_instance_count > 0
			for l in _icon_layers.values():
				(l as MultiMeshInstance3D).visible = (l as MultiMeshInstance3D).multimesh.visible_instance_count > 0
			return
		_shown_key = key
		drawn = 0
		for kind in _layers.size():
			var list: Array = []
			for c in shown:
				list.append_array(_chunk_arrows[c][kind])
			drawn += _fill(_layers[kind], list)
			layer_uploads += 1
		var by_fluid := {}
		for c in shown:
			var icons: Dictionary = _chunk_arrows[c][ICON]
			for fluid in icons:
				if not by_fluid.has(fluid):
					by_fluid[fluid] = []
				(by_fluid[fluid] as Array).append_array(icons[fluid])
		for fluid in by_fluid:
			if not _icon_layers.has(fluid):
				_icon_layers[fluid] = _icon_layer(str(fluid))
		icons_drawn = 0
		for fluid in _icon_layers:
			icons_drawn += _fill(_icon_layers[fluid], by_fluid.get(fluid, []))
			layer_uploads += 1
		return
	var fog_key := _fog_key(fog)
	if not changed and _has_cam_snap and camera.global_transform == _last_cam_xform \
			and camera.projection == _last_cam_proj and camera.size == _last_cam_size \
			and camera.fov == _last_cam_fov and fog_key == _last_fog_key:
		for l in _layers:
			l.visible = l.multimesh.visible_instance_count > 0
		for l in _icon_layers.values():
			(l as MultiMeshInstance3D).visible = (l as MultiMeshInstance3D).multimesh.visible_instance_count > 0
		return
	_last_cam_xform = camera.global_transform
	_last_cam_proj = camera.projection
	_last_cam_size = camera.size
	_last_cam_fov = camera.fov
	_last_fog_key = fog_key
	_has_cam_snap = true
	var planes := camera.get_frustum()
	var lift := GroundHeight.lift_range()
	var has_fog := bool(fog_key[0])
	_shown_chunks.clear()
	for c: Vector2i in _chunk_arrows:
		if AltOverlay._chunk_in_view_lift(c, planes, lift) and (not has_fog or bool(fog.seen(Vector2(c) * 32.0 + Vector2(16, 16)))):
			_shown_chunks.append(c)
	_shown_chunks.sort()
	var sh := _shown_chunks.size()
	for c: Vector2i in _shown_chunks:
		sh = sh * 1000003 ^ (c.x * 73856093 ^ c.y * 19349663)
	if not changed and sh == _last_shown_hash and _shown_chunks == _last_shown:
		for l in _layers:
			l.visible = l.multimesh.visible_instance_count > 0
		for l in _icon_layers.values():
			(l as MultiMeshInstance3D).visible = (l as MultiMeshInstance3D).multimesh.visible_instance_count > 0
		return
	_last_shown_hash = sh
	var swap := _last_shown
	_last_shown = _shown_chunks
	_shown_chunks = swap
	if _ensure_nat():
		var shown_xy := PackedInt32Array()
		shown_xy.resize(_last_shown.size() * 2)
		for i in _last_shown.size():
			shown_xy[i * 2] = _last_shown[i].x
			shown_xy[i * 2 + 1] = _last_shown[i].y
		drawn = 0
		for kind in _layers.size():
			var mmi: MultiMeshInstance3D = _layers[kind]
			var mm := mmi.multimesh
			var res: Array = _nat.call("arrows_build_kind", kind, shown_xy, mm.instance_count)
			var n := int(res[1])
			if bool(res[0]):
				if n == 0:
					mm.visible_instance_count = 0
					mmi.visible = false
				else:
					var cap := int(res[3])
					if mm.instance_count != cap:
						mm.instance_count = cap
					mm.buffer = res[2]
					mm.visible_instance_count = n
					mmi.visible = true
				layer_uploads += 1
			else:
				mmi.visible = maxi(mm.visible_instance_count, 0) > 0
			drawn += n
		for c: Vector2i in _last_shown:
			var icons: Dictionary = _chunk_arrows[c][ICON]
			for fluid in icons:
				if not (icons[fluid] as Array).is_empty() and not _icon_layers.has(fluid):
					_icon_layers[fluid] = _icon_layer(str(fluid))
					_icon_bufs[fluid] = PackedFloat32Array()
		var fluid_caps := {}
		for fluid in _icon_layers:
			fluid_caps[fluid] = (_icon_layers[fluid] as MultiMeshInstance3D).multimesh.instance_count
		var fres: Dictionary = _nat.call("arrows_build_fluids", shown_xy, fluid_caps)
		icons_drawn = 0
		for fluid in _icon_layers:
			var mmi: MultiMeshInstance3D = _icon_layers[fluid]
			var mm := mmi.multimesh
			var entry: Array = fres.get(fluid, [false, 0])
			var n := int(entry[1])
			if bool(entry[0]):
				if n == 0:
					mm.visible_instance_count = 0
					mmi.visible = false
				else:
					var cap := int(entry[3])
					if mm.instance_count != cap:
						mm.instance_count = cap
					mm.buffer = entry[2]
					mm.visible_instance_count = n
					mmi.visible = true
				layer_uploads += 1
			else:
				mmi.visible = maxi(mm.visible_instance_count, 0) > 0
			icons_drawn += n
		return
	drawn = 0
	for kind in _layers.size():
		var sig: Array = []
		for c: Vector2i in _last_shown:
			var arr: Array = _chunk_arrows[c][kind]
			if not arr.is_empty():
				sig.append(c.x)
				sig.append(c.y)
				sig.append(int(_chunk_vers.get(c, 0)))
		var mmi: MultiMeshInstance3D = _layers[kind]
		if sig != (_layer_sigs[kind] as Array):
			_layer_sigs[kind] = sig
			var list: Array = _layer_lists[kind]
			list.clear()
			for c: Vector2i in _last_shown:
				var arr: Array = _chunk_arrows[c][kind]
				if not arr.is_empty():
					list.append_array(arr)
			drawn += _fill_buf(mmi, list, _layer_bufs, kind)
			layer_uploads += 1
		else:
			var cnt := maxi(mmi.multimesh.visible_instance_count, 0)
			mmi.visible = cnt > 0
			drawn += cnt
	for f in _by_fluid_lists:
		(_by_fluid_lists[f] as Array).clear()
	var fluid_sigs := {}
	for c: Vector2i in _last_shown:
		var icons: Dictionary = _chunk_arrows[c][ICON]
		var ver := int(_chunk_vers.get(c, 0))
		for fluid in icons:
			var arr: Array = icons[fluid]
			if arr.is_empty():
				continue
			if not _by_fluid_lists.has(fluid):
				_by_fluid_lists[fluid] = []
			(_by_fluid_lists[fluid] as Array).append_array(arr)
			var fsig: Array = fluid_sigs.get(fluid, [])
			if fsig.is_empty():
				fluid_sigs[fluid] = fsig
			fsig.append(c.x)
			fsig.append(c.y)
			fsig.append(ver)
	for fluid in fluid_sigs:
		if not _icon_layers.has(fluid):
			_icon_layers[fluid] = _icon_layer(str(fluid))
			_icon_bufs[fluid] = PackedFloat32Array()
	icons_drawn = 0
	for fluid in _icon_layers:
		var mmi: MultiMeshInstance3D = _icon_layers[fluid]
		var fsig: Array = fluid_sigs.get(fluid, [])
		if fsig != (_icon_sigs.get(fluid, []) as Array):
			_icon_sigs[fluid] = fsig
			var flist: Array = _by_fluid_lists.get(fluid, [])
			icons_drawn += _fill_buf(mmi, flist, _icon_bufs, fluid)
			layer_uploads += 1
		else:
			var cnt := maxi(mmi.multimesh.visible_instance_count, 0)
			mmi.visible = cnt > 0
			icons_drawn += cnt


## Fills a MultiMesh with these transforms using a reusable buffer in `bufs[key]`; how many.
static func _fill_buf(layer: MultiMeshInstance3D, list: Array, bufs: Dictionary, key: Variant) -> int:
	var n := list.size()
	var mm := layer.multimesh
	if n == 0:
		mm.visible_instance_count = 0
		layer.visible = false
		return 0
	if mm.instance_count < n:
		mm.instance_count = maxi(n, mm.instance_count * 2)
	var need := mm.instance_count * 12
	var buf: PackedFloat32Array = bufs.get(key, PackedFloat32Array())
	bufs.erase(key)
	if buf.size() != need:
		buf.resize(need)
	var o := 0
	for t: Transform3D in list:
		buf[o] = t.basis.x.x
		buf[o + 1] = t.basis.y.x
		buf[o + 2] = t.basis.z.x
		buf[o + 3] = t.origin.x
		buf[o + 4] = t.basis.x.y
		buf[o + 5] = t.basis.y.y
		buf[o + 6] = t.basis.z.y
		buf[o + 7] = t.origin.y
		buf[o + 8] = t.basis.x.z
		buf[o + 9] = t.basis.y.z
		buf[o + 10] = t.basis.z.z
		buf[o + 11] = t.origin.z
		o += 12
	if mm.instance_count > 0:
		mm.buffer = buf
	bufs[key] = buf
	mm.visible_instance_count = n
	layer.visible = true
	return n


## Fills a MultiMesh with these transforms; how many.
static func _fill(layer: MultiMeshInstance3D, list: Array) -> int:
	var buf := PackedFloat32Array()
	var n := 0
	for t: Transform3D in list:
		buf.append_array([t.basis.x.x, t.basis.y.x, t.basis.z.x, t.origin.x,
			t.basis.x.y, t.basis.y.y, t.basis.z.y, t.origin.y,
			t.basis.x.z, t.basis.y.z, t.basis.z.z, t.origin.z])
		n += 1
	var mm := layer.multimesh
	if mm.instance_count < n:
		mm.instance_count = maxi(n, mm.instance_count * 2)
		buf.resize(mm.instance_count * 12)
	elif mm.instance_count > n:
		buf.resize(mm.instance_count * 12)
	if mm.instance_count > 0:
		mm.buffer = buf
	mm.visible_instance_count = n
	layer.visible = n > 0
	return n


## A fluid's icon layer: its picture flat over everything, as the arrows.
func _icon_layer(fluid: String) -> MultiMeshInstance3D:
	var quad := QuadMesh.new()
	quad.orientation = PlaneMesh.FACE_Y
	quad.size = Vector2.ONE * CursorOverlay.FLUID_ICON
	quad.material = GroundHeight.overlay_material(10, Kit.item_icon(fluid))
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = quad
	mm.visible_instance_count = 0
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.visible = false
	add_child(mmi)
	return mmi


## A chunk's arrows by kind, as the settings say.
func chunk_arrows(cv) -> Array:
	var out: Array = [[], [], [], {}]
	var inserters := bool(Settings.get_value("interface", "alt_inserter_arrows"))
	var pumps := bool(Settings.get_value("interface", "alt_pump_arrows"))
	var machines := bool(Settings.get_value("interface", "alt_machine_arrows"))
	var any := false
	for key in cv.entities:
		var r: WorldMirror.Rec = cv.entities[key]
		if r.unit <= 0 or r.extra.has("hid"):
			continue
		var pid := r.proto_id
		var proto = world.protos.entity(pid)
		if proto == null:
			continue
		if proto.type == "entity-ghost" and r.extra.has("gh"):
			pid = int(r.extra["gh"])
			proto = world.protos.entity(pid)
			if proto == null:
				continue
		var t: String = proto.type
		if splitter_arrows_on and SPLITTERS.has(t):
			if r.extra.has("spr"):
				var prio := WorldMirror.splitter_prio(r)
				for a in splitter_arrows(t, r.pos, r.dir, prio[0], prio[1]):
					out[INDICATION].append(transform(a[1], a[2], SPLITTER_ARROW if t == "splitter" else SPLITTER_ARROW * 0.6))
					any = true
			continue
		if combinator_arrows_on and COMBINATORS.has(t):
			for a in combinator_arrows(r.pos, r.dir, proto.size().y):
				out[INDICATION].append(transform(a[1], a[2]))
			any = true
			continue
		var wanted := (inserters and t == "inserter") or (pumps and PUMPS.has(t)) \
			or (machines and (CRAFTERS.has(t) or MACHINES.has(t)))
		if not wanted:
			continue
		var x: Dictionary = (model.eprops.get(pid, {}) as Dictionary).get("x", {})
		var fc = r.extra.get("fc")
		if r.extra.has("mi") and t != "inserter":
			x = MirroredModels.props(x)  # flipped: its pipes and its drop on the other side
		var arrows := arrows_for(t, x, r.pos, r.dir, int(r.extra.get("fa", 0)), fc if fc is Array else [])
		if t == "inserter":
			DropLane.apply_alt(arrows, world, x, r.pos, r.dir, r.extra.has("mi"))  # B6: on the lane a tie goes to
		for a in arrows:
			if int(a[0]) == ICON:
				var fluid := str(a[3])
				if not (out[ICON] as Dictionary).has(fluid):
					out[ICON][fluid] = []
				(out[ICON][fluid] as Array).append(Transform3D(Basis.IDENTITY, Vector3((a[1] as Vector2).x, LIFT * 1.5, (a[1] as Vector2).y)))
			else:
				out[int(a[0])].append(transform(a[1], a[2]))
			any = true
	return out if any else []


## [[kind, at, way], ...] for an entity of `type` at `pos` facing `dir`, from its eprops overlay `x`
## and, for a crafting machine, its recipe's fluid mask `fa` (1 in, 2 out); with its record's `fc` (L10) those
## connections instead, and [ICON, at, way, fluid] for each one's fluid.
static func arrows_for(type: String, x: Dictionary, pos: Vector2, dir: int, fa: int, fc: Array = []) -> Array:
	var out: Array = []
	if CRAFTERS.has(type) and fa != 0 and CursorOverlay.fluid_icons and not fc.is_empty():
		for c in fc:
			if not (c is Array) or c.size() < 5:
				continue
			var flow := str(c[3])
			if not ((flow == "i" and (fa & 1) != 0) or (flow == "o" and (fa & 2) != 0) or (flow == "b" and fa != 0)):
				continue
			var way := _turn(Vector2(0, -1), int(c[2]))
			var tile := pos + Vector2(float(c[0]), float(c[1]))
			if flow == "b":
				if (fa & 3) == 3:
					out.append([FLUID_BOTH, tile + way * 0.5, way])
				else:
					out.append([FLUID, tile + way * 0.5, -way if (fa & 1) != 0 else way])
			else:
				out.append([FLUID, tile + way * 0.5, -way if flow == "i" else way])
			if str(c[4]) != "":
				out.append([ICON, tile - way * 0.05, way, str(c[4])])
		if x.has("vp"):
			var v0 := _turn(_vec(x["vp"]), dir)
			out.append([INDICATION, pos + v0, v0.normalized()])
		return out
	if type == "inserter":
		if x.has("ip") and x.has("id"):
			var pick := _turn(_vec(x["ip"]), dir)
			var drop := _turn(_vec(x["id"]), dir)
			out.append([INDICATION, pos + pick, (drop - pick).normalized()])
			out.append([INDICATION, pos + drop, (drop - pick).normalized()])
		return out
	var crafter := CRAFTERS.has(type)
	var pump := PUMPS.has(type)
	for c in x.get("fb", []):
		if not (c is Array) or c.size() < 4:
			continue
		var flow := str(c[3])
		if crafter and not ((flow == "i" and fa & 1) or (flow == "o" and fa & 2) or (flow == "b" and fa != 0)):
			continue
		if pump and flow == "i":
			continue  # Factorio shows a pump's arrow where its fluid leaves
		var way := _turn(Vector2(0, -1), int(c[2]) + dir)
		var at := pos + _turn(Vector2(float(c[0]), float(c[1])), dir) + way * 0.5
		if flow == "b":
			if not crafter or (fa & 3) == 3:
				out.append([FLUID_BOTH, at, way])
			else:
				out.append([FLUID, at, -way if (fa & 1) != 0 else way])
		else:
			out.append([FLUID, at, -way if flow == "i" else way])
	if crafter and x.has("vp"):
		var v := _turn(_vec(x["vp"]), dir)
		out.append([INDICATION, pos + v, v.normalized()])
	return out


## [[INDICATION, at, way], ...]: a splitter's priority arrows (`inp` / `outp` "left", "none" or
## "right", the sides as seen looking along the belt), the input's on its back half and the output's
## on its front half of the picked side, both pointing along the belt.
static func splitter_arrows(type: String, pos: Vector2, dir: int, inp: String, outp: String) -> Array:
	var out: Array = []
	var fwd := _turn(Vector2(0, -1), dir)
	var left := _turn(Vector2(-1, 0), dir)
	var half := 0.5 if type == "splitter" else 0.25
	for pair in [[inp, -0.25], [outp, 0.25]]:
		var side := str(pair[0])
		if side != "left" and side != "right":
			continue
		var at := pos + left * (half if side == "left" else -half) + fwd * float(pair[1])
		out.append([INDICATION, at, fwd])
	return out


## [[INDICATION, at, way], ...]: a combinator's input at its back and its output at its front, `long` tiles apart.
static func combinator_arrows(pos: Vector2, dir: int, long: float) -> Array:
	var way := _turn(Vector2(0, -1), dir)
	return [[INDICATION, pos - way * long * 0.5, way], [INDICATION, pos + way * long * 0.5, way]]


## Lying flat at `at`, the sprite's top (north) turned to point along `way` (`scale` times its size).
static func transform(at: Vector2, way: Vector2, scale := 1.0) -> Transform3D:
	var yaw := atan2(-way.x, -way.y)  # north (0, -1) -> 0, east (1, 0) -> -PI/2, as Godot turns about +Y
	return Transform3D(Basis(Vector3.UP, yaw).scaled(Vector3.ONE * scale), Vector3(at.x, LIFT, at.y))


static func _turn(v: Vector2, dir: int) -> Vector2:
	return v.rotated(-Wire.direction_yaw(dir))


static func _vec(v) -> Vector2:
	return Vector2(float(v[0]), float(v[1])) if v is Array and v.size() >= 2 else Vector2.ZERO
