extends RefCounted
## Factorio's production windows, the right half of the entity window, laid out as Factorio 2.1
## draws them (tools/ui_reference's pictures): under the status line the entity preview (the
## machine on a checkerboard), then rows split by thin lines:
##   crafters:  the recipe row (icon, name, gear "change recipe" button), the ingredient slots
##              (ghost icons, red when short), a progress bar with its % and a purple
##              productivity bar under it, the product slots (gold while they hold something)
##   furnaces:  the product row (no gear), source + bar + result; the recycler's 12 outputs
##   drills:    the mining bar with %, the productivity bar, the resource's icon (and a pumpjack's
##              yield per second)
##   burners:   the fuel slot(s), the red "fuel left" bar, the burnt result slot(s)
##   heat:      the red temperature bar ("Temperature: 671.69 °C")
##   labs:      the research box (icon, name, green bar, %), one slot per science pack with ghosts
##   modules:   a bare row of module slots, faint cells after them
##   chests:    the 10-wide grid with the red X limit button inside it; logistic chests' filters,
##              requests (sections, Factorio's checkboxes) and trash slots
## and Factorio's recipe chooser ("Select a recipe for assembling": group tabs, a 10-wide grid, the
## ingredient quality row). machine_screen.gd calls these with itself as `screen`.

const Info := preload("res://scripts/ui/factorio/info_text.gd")
const OwnWorld := preload("res://scripts/world/own_world.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelPreview := preload("res://scripts/ui/factorio/model_preview.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const InserterArms := preload("res://scripts/world/inserter_arms.gd")
const AnimLayer := preload("res://scripts/world/anim.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const LogicKit := preload("res://scripts/ui/factorio/logic_kit.gd")
const CraftingPanel := preload("res://scripts/ui/factorio/crafting_panel.gd")
const Controls := preload("res://scripts/player/controls.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const AltArrows := preload("res://scripts/world/alt_arrows.gd")

static var _nat_inst: RefCounted = null


static func _nat() -> RefCounted:
	if _nat_inst == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(&"FactorioUiNative"):
			_nat_inst = ClassDB.instantiate(&"FactorioUiNative")
	return _nat_inst

## A lab's research box after a research finished with none started since: Factorio's "<name> finished.
## Press T." (core.cfg's research-finished) with that technology's icon and a full bar, where ours said
## "No research in progress. Press T." (docs/UI-DIFFERENCES.md, Biolab). `--lab-finished=old`: as before.
static var lab_finished := not (Switches.has("--lab-finished=old"))
## The rocket silo's window laid out as Factorio 2.1's (Nauvis review): the launch's bar above the rocket parts',
## the rocket in the picture once it stands ready, Deliver cargo / Build new space platform / Travel to space
## platform, and the requests under their one check box. `--silo-window=old`: as before.
static var silo_as_factorio := not (Switches.has("--silo-window=old"))

## Factorio's colours: production_progressbar (green), heat_progressbar (red), burning_progressbar,
## bonus_progressbar (purple).
const PRODUCTION_GREEN := Color8(43, 227, 39)
const HEAT_RED := Color8(218, 69, 53)
const BURNING_RED := Color(1, 0, 0)
const BONUS_PURPLE := Color(0.8, 0.1, 0.8)
## The entity preview: 400 x 148 inside its deep frame; 32 pixels a tile, like the game's sprites.
const PREVIEW_HEIGHT := 148
const PREVIEW_TILE := 32.0
const CHECKER := [Color8(46, 46, 46), Color8(57, 57, 57)]
const ROCKET := "rocket-silo-rocket"
## How far down the silo's shaft the rocket is drawn in the picture (tiles): what the opening shows. There is no ground
## there to hide the rest of it under the silo.
const SHAFT_SEEN := 3.5
static var _rocket_top: Mesh = null  # the rocket cut there (_rocket_of: the mesh and height it was cut from)
static var _rocket_of: Array = []
## Entity types each layout covers (the rest keep machine_screen.gd's generic rows).
const DRILL_TYPES := ["mining-drill"]
const BURNER_TYPES := ["boiler", "reactor", "burner-generator", "fusion-reactor", "generator"]
## Types whose fluid boxes Factorio doesn't show in their window (crafters show them as slots).
const NO_FLUID_TYPES := ["assembling-machine", "furnace", "mining-drill", "boiler", "reactor", "offshore-pump",
	"fusion-reactor", "fusion-generator", "rocket-silo", "generator", "burner-generator", "lab"]
## Rows of the recipe chooser's grid (more scroll).
const CHOOSER_ROWS := 5


# --- small pieces ----------------------------------------------------------------------------------

## Factorio's horizontal line between a window's rows (a dark line over a light one).
static func line() -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 0)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for c in [Color8(30, 29, 30), Color8(80, 79, 80)]:
		var r := ColorRect.new()
		r.color = c
		r.custom_minimum_size.y = maxf(1.0, Kit.px(1))
		r.mouse_filter = Control.MOUSE_FILTER_IGNORE
		box.add_child(r)
	return box


## The faint square Factorio draws in the unused cells of a machine's slot rows (on the light
## frame, not the deep slot recess).
static func faint_cell() -> Control:
	var m := MarginContainer.new()
	m.custom_minimum_size = Kit.pxv(Kit.SLOT, Kit.SLOT)
	m.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for side in ["left", "top", "right", "bottom"]:
		m.add_theme_constant_override("margin_" + side, Kit.px(10))
	var p := Panel.new()
	var box := StyleBoxFlat.new()
	box.bg_color = Color(0, 0, 0, 0.06)
	box.border_color = Color(0, 0, 0, 0.16)
	box.set_border_width_all(1)
	p.add_theme_stylebox_override("panel", box)
	p.mouse_filter = Control.MOUSE_FILTER_IGNORE
	m.add_child(p)
	return m


## Factorio's empty inventory rows below a grid (character inventory, car/tank/spidertron trunk):
## faint recessed stripes filling the spare vertical space of the panel, one per slot row.
class EmptyRows extends Control:
	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		size_flags_vertical = Control.SIZE_EXPAND_FILL
		resized.connect(queue_redraw)

	func _draw() -> void:
		var row := float(Kit.px(Kit.SLOT))
		var inset := float(Kit.px(3))
		var y := 0.0
		while y + row <= size.y + 0.5:
			draw_rect(Rect2(inset, y + Kit.px(10), size.x - 2.0 * inset, Kit.px(3)), Color(0, 0, 0, 0.1))
			draw_rect(Rect2(inset, y + Kit.px(29), size.x - 2.0 * inset, Kit.px(1)), Color(1, 1, 1, 0.025))
			y += row


static func empty_rows() -> Control:
	return EmptyRows.new()


static func bold(text: String, color := Color.WHITE) -> Label:
	var l := Kit.label(text)
	l.add_theme_font_override("font", Kit.font("bold"))
	l.add_theme_color_override("font_color", color)
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return l


static func icon(texture: Texture2D, size := 32) -> TextureRect:
	var t := TextureRect.new()
	t.texture = texture
	t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	t.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	t.custom_minimum_size = Kit.pxv(size, size)
	t.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	t.texture_filter = Kit.ICON_FILTER
	t.mouse_filter = Control.MOUSE_FILTER_PASS
	return t


## A progress bar `height` tall with Factorio's embedded text at the right ("87%"), black where the
## bar has filled under it. `value` 0..1.
static func text_bar(color: Color, value: float, text: String, height := 24) -> ProgressBar:
	var bar := Kit.progress_bar(color)
	bar.max_value = 1000
	bar.value = clampf(value, 0.0, 1.0) * 1000.0
	bar.custom_minimum_size = Vector2(Kit.px(40), Kit.px(height))
	bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	if text != "":
		var l := Kit.label(text)
		l.name = "Text"
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		l.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		l.offset_right = -Kit.px(6)
		bar.add_child(l)
		bar.set_meta("text_label", l)
		_bar_text_color(bar)
		bar.value_changed.connect(func(_v: float) -> void: _bar_text_color(bar))
	return bar


static func _bar_text_color(bar: ProgressBar) -> void:
	var l: Label = bar.get_meta("text_label") if bar.has_meta("text_label") else null
	if l != null:
		var filled_under_text := bar.value / maxf(1.0, bar.max_value) > 0.88
		# Only when it flips: a smooth bar moves every frame, and an override is a theme change.
		if not l.has_meta("dark") or bool(l.get_meta("dark")) != filled_under_text:
			l.set_meta("dark", filled_under_text)
			l.add_theme_color_override("font_color", Color.BLACK if filled_under_text else Color.WHITE)


## Sets a text_bar's value (0..1) and its "N%" text (made again only when the whole % changes).
static func set_percent(bar: ProgressBar, value: float) -> void:
	bar.value = clampf(value, 0.0, 1.0) * 1000.0
	var l: Label = bar.get_meta("text_label") if bar.has_meta("text_label") else null
	if l != null:
		var shown := floori(clampf(value, 0.0, 1.0) * 100.0)
		if int(l.get_meta("pct", -1)) != shown:
			l.set_meta("pct", shown)
			l.text = "%d%%" % shown


## The thin bars (8 px): the burner's fuel left, the productivity bonus.
static func thin_bar(color: Color, value: float) -> ProgressBar:
	var bar := Kit.progress_bar(color)
	bar.max_value = 1000
	bar.value = clampf(value, 0.0, 1.0) * 1000.0
	bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return bar


static func _row(gap := 0) -> HBoxContainer:
	var r := HBoxContainer.new()
	r.add_theme_constant_override("separation", Kit.px(gap))
	return r


## A row of `role`'s slots, `columns` wide, faint cells filling the rest of the row (Factorio's bare
## module and lab rows).
static func bare_row(screen, role: String, columns := Kit.COLUMNS, ghosts: Array = []) -> Control:
	var grid := Kit.slot_grid(columns)
	var stacks: Array = screen._slot_list(role)
	var exact: bool = screen.knows_slots(role)
	# Modules asked for (F6) show faintly in their slots until the robots bring them.
	var requested: Array = screen.module_requests() if role == "modules" and ghosts.is_empty() else []
	for i in stacks.size():
		var s: Slot = screen._stack_slot(role, i + 1 if exact else 0, stacks[i])
		if i < ghosts.size() and str(ghosts[i]) != "":
			_hover_lights(screen, s, "%s:%d" % [role, i], [str(ghosts[i])])  # a lab's pack slot
		if (stacks[i] as Dictionary).is_empty() and i < ghosts.size():
			s.filter_item = str(ghosts[i])
		elif (stacks[i] as Dictionary).is_empty() and i < requested.size() and str(requested[i]) != "":
			s.filter_item = str(requested[i])
			if s.ghost_req_item == "":  # (`irq` gave it already, with its quality)
				s.set_ghost_request(str(requested[i]), 1, "normal")
			s.set_tip(Kit.pretty(str(requested[i])), [["Requested: the robots bring it"],
				["Right click: cancel the request", "", Kit.DISABLED_TEXT]])
		grid.add_child(s)
	var cells := stacks.size()
	while cells == 0 or cells % columns != 0:
		grid.add_child(faint_cell())
		cells += 1
	return grid


# --- the entity preview ------------------------------------------------------------------------------

## The rocket's mesh standing `height` over the ground, without what is deeper in the shaft than the opening shows;
## null without a model (or with a library that can't cut it).
static func rocket_top(mesh: Mesh, height: float) -> Mesh:
	if not (mesh is ArrayMesh) or _nat() == null or not _nat().has_method("prod_triangles_above"):
		return null
	if _rocket_of.size() == 2 and is_same(_rocket_of[0], mesh) and _rocket_of[1] == height:
		return _rocket_top
	var whole := mesh as ArrayMesh
	var out := ArrayMesh.new()
	for i in whole.get_surface_count():
		if whole.surface_get_primitive_type(i) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var arrays: Array = ModelLods.arrays_of(whole, i)
		if arrays.is_empty() or not (arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array):
			continue
		var indices := PackedInt32Array()
		if arrays[Mesh.ARRAY_INDEX] is PackedInt32Array:
			indices = arrays[Mesh.ARRAY_INDEX]
		var kept: PackedInt32Array = _nat().prod_triangles_above(arrays[Mesh.ARRAY_VERTEX], indices, -SHAFT_SEEN - height)
		if kept.is_empty():
			continue
		arrays[Mesh.ARRAY_INDEX] = kept
		var at := out.get_surface_count()
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, whole.surface_get_format(i) & ModelLods.CUSTOM_FORMATS)
		out.surface_set_material(at, whole.surface_get_material(i))
	_rocket_of = [mesh, height]
	_rocket_top = out if out.get_surface_count() > 0 else null
	return _rocket_top


class _PreviewView:
	extends SubViewportContainer

	var vp: SubViewport
	var world_root: Node3D
	var holder: Node3D
	var cam: Camera3D
	var sun: DirectionalLight3D
	var proto_name := ""
	var proto_type := ""
	var footprint := Vector2.ONE
	var base_mesh: Mesh
	var resolved := ""
	var pending_pieces := false
	var renders_left := 2
	var apart_version := -1
	var rendered_size := Vector2i.ZERO

	static func _apart_pos() -> Vector3:
		var field := GroundHeight.area()
		var x := maxf(1e5, field.end.x + ModelPreview.APART) if field.has_area() else 1e5
		return Vector3(roundf(x), 0.0, 1e5)

	static func _part_node(mesh: Mesh, xf: Transform3D, part: ModelLibrary.AnimPart) -> GeometryInstance3D:
		if part == null or part.kind != "baked" or part.bake.is_empty():
			var mi := MeshInstance3D.new()
			mi.mesh = mesh
			mi.transform = xf
			return mi
		AnimLayer.setup_part(part)
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.mesh = mesh
		mm.instance_count = 1
		mm.set_instance_transform(0, Transform3D.IDENTITY)
		mm.set_instance_custom_data(0, ModelPreview.PART_AT_REST)
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.transform = xf
		mmi.set_meta("rest_box", ModelPreview.baked_rest_box(part))
		return mmi

	func _pin_seeds() -> void:
		var pin := Vector3(world_root.position.x, 1.0, world_root.position.z)
		for child in holder.get_children():
			var g := child as GeometryInstance3D
			if g != null:
				g.set_instance_shader_parameter(&"f3d_seed_at", pin)

	func _merged_box() -> AABB:
		var box := AABB()
		var first := true
		for child in holder.get_children():
			if child.has_meta("rocket"):
				continue  # the silo keeps its size in the picture
			var b: AABB
			var mi := child as MeshInstance3D
			if mi != null and mi.mesh != null:
				b = mi.transform * mi.mesh.get_aabb()
			elif child is MultiMeshInstance3D and child.has_meta("rest_box"):
				b = (child as Node3D).transform * (child.get_meta("rest_box") as AABB)
			else:
				continue
			box = b if first else box.merge(b)
			first = false
		return box if not first else base_mesh.get_aabb()

	func _fit_camera() -> void:
		var box := _merged_box()
		var res: Dictionary = FactorioUiNative_fit(box)
		cam.size = float(res["cam_size"])
		cam.near = float(res["cam_near"])
		cam.far = float(res["cam_far"])
		cam.transform = res["cam_transform"] as Transform3D
		sun.directional_shadow_max_distance = float(res["shadow_dist"])

	func FactorioUiNative_fit(box: AABB) -> Dictionary:
		NativeLibrary.ensure()
		return ClassDB.instantiate(&"FactorioUiNative").prod_fit_preview_camera(box, Vector2(vp.size), footprint, PREVIEW_HEIGHT, PREVIEW_TILE) if _nat_preview == null else _nat_preview.prod_fit_preview_camera(box, Vector2(vp.size), footprint, PREVIEW_HEIGHT, PREVIEW_TILE)

	var _nat_preview: RefCounted = null
	## A rocket silo with its rocket up: the part of it that shows (rocket_top) and where it stands; its open doors are left out.
	var rocket_mesh: Mesh = null
	var rocket_at := Vector3.ZERO
	## Fluid connection arrows [[kind, Vector2 at, Vector2 way], ...] drawn flat over the model (oil refinery, chemical plant...).
	var pipe_arrows: Array = []

	func set_pipe_arrows(arrows: Array) -> void:
		if arrows == pipe_arrows:
			return
		pipe_arrows = arrows.duplicate(true)
		build_pieces()

	static func _arrow_mesh(kind: int) -> QuadMesh:
		var q := QuadMesh.new()
		q.orientation = PlaneMesh.FACE_Y
		q.size = Vector2.ONE * float(AltArrows.SPRITES[kind][1])
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		mat.no_depth_test = true
		mat.render_priority = 10
		var tex := GuiAssets.core_sprite(str(AltArrows.SPRITES[kind][0]))
		if tex != null:
			mat.albedo_texture = tex
		else:
			mat.albedo_color = Color(0.25, 0.72, 1.0, 0.9)
		q.material = mat
		return q

	func build_pieces() -> void:
		apart_version = GroundHeight.version()
		world_root.position = _apart_pos()
		for c in holder.get_children():
			holder.remove_child(c)
			c.queue_free()
		var model := MeshInstance3D.new()
		model.mesh = base_mesh
		holder.add_child(model)
		# The moving parts (a pumpjack's beam, a drill's head, a splitter's gears) at rest in model space.
		for part: ModelLibrary.AnimPart in ModelLibrary.parts_for_entity(proto_name, proto_type, {}, 0):
			if part.mesh == null or part.lit:
				continue
			if rocket_mesh != null and ModelLibrary.is_silo_door(part):
				continue  # open: in the world they go under the rim, where the shader cuts them off (anim.gd)
			holder.add_child(_part_node(part.mesh, Transform3D.IDENTITY, part))
		if rocket_mesh != null:
			var piece := _part_node(rocket_mesh, Transform3D(Basis.IDENTITY, rocket_at), null)
			piece.set_meta("rocket", true)
			holder.add_child(piece)
		var wait := false
		var check_name := resolved if resolved != "" else proto_name
		var arm: Variant = InserterArms.resting_pieces(check_name)
		if arm == null:
			wait = true
		elif arm is Array:
			for p: Array in (arm as Array):
				holder.add_child(_part_node(p[0], p[1], null))
		var pieces: Variant = ModelLibrary.lone_belt_pieces(check_name)
		if pieces == null:
			wait = true
		elif pieces is Array:
			for p: Array in (pieces as Array):
				holder.add_child(_part_node(p[0], p[1], p[2] if p.size() > 2 else null))
		var stubs: Variant = ModelLibrary.lone_pipe_pieces(check_name)
		if stubs == null:
			wait = true
		elif stubs is Array:
			for p: Array in (stubs as Array):
				holder.add_child(_part_node(p[0], p[1], null))
		for arrow in pipe_arrows:
			if arrow is Array and (arrow as Array).size() >= 3:
				var mi := MeshInstance3D.new()
				mi.mesh = _arrow_mesh(int(arrow[0]))
				mi.transform = AltArrows.transform(arrow[1] as Vector2, arrow[2] as Vector2)
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				mi.set_meta("preview_arrow", true)
				holder.add_child(mi)
		pending_pieces = wait
		_pin_seeds()
		_fit_camera()
		renders_left = 2
		vp.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE
		set_process(true)

	func _process(_delta: float) -> void:
		if apart_version != GroundHeight.version():
			apart_version = GroundHeight.version()
			world_root.position = _apart_pos()
			_pin_seeds()
			renders_left = maxi(renders_left, 2)
			vp.render_target_update_mode = SubViewport.UPDATE_ONCE
		if pending_pieces:
			if ModelLibrary.polled_frame < Engine.get_process_frames() - 1:
				ModelLibrary.poll()
			var check_name := resolved if resolved != "" else proto_name
			if InserterArms.resting_pieces(check_name) != null \
					and ModelLibrary.lone_belt_pieces(check_name) != null \
					and ModelLibrary.lone_pipe_pieces(check_name) != null:
				build_pieces()
				vp.render_target_update_mode = SubViewport.UPDATE_ONCE
			return
		if not is_visible_in_tree():
			vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
			set_process(false)
			return
		if renders_left > 0:
			renders_left -= 1
			rendered_size = vp.size
			vp.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE
		else:
			rendered_size = vp.size
			vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
			set_process(false)

	func _notification(what: int) -> void:
		if vp == null:
			return
		if what == NOTIFICATION_RESIZED:
			_fit_camera()
			if not pending_pieces and is_visible_in_tree():
				renders_left = maxi(renders_left, 2)
				vp.render_target_update_mode = SubViewport.UPDATE_ONCE
				set_process(true)
		elif what == NOTIFICATION_VISIBILITY_CHANGED:
			if is_visible_in_tree():
				if pending_pieces or renders_left > 0 or rendered_size != vp.size:
					renders_left = maxi(renders_left, 2)
					vp.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE
					set_process(true)
				else:
					vp.render_target_update_mode = SubViewport.UPDATE_DISABLED


## Factorio's health bar / pips overlaid along the bottom of an entity preview (captive biter
## spawner always, and any damaged entity).
class _PreviewHealth extends Control:
	var hp := 0
	var max_hp := 0

	func _ready() -> void:
		name = "PreviewHealth"
		mouse_filter = Control.MOUSE_FILTER_PASS
		visible = false

	func set_health(cur: int, cap: int) -> void:
		if cur == hp and cap == max_hp:
			return
		hp = cur
		max_hp = cap
		visible = max_hp > 0
		tooltip_text = "Health: %d / %d" % [hp, max_hp] if max_hp > 0 else ""
		queue_redraw()

	func _draw() -> void:
		if max_hp <= 0 or size.x <= 4.0 or size.y <= 2.0:
			return
		var ratio := clampf(float(hp) / float(max_hp), 0.0, 1.0)
		var bar := Rect2(Vector2.ZERO, size)
		draw_rect(bar, Color8(18, 18, 18, 225))
		draw_rect(bar, Color8(70, 70, 70, 220), false, 1.0)
		var pips := clampi(ceili(float(max_hp) / 25.0), 5, 20)
		var pad := float(Kit.px(2))
		var gap := maxf(1.0, float(Kit.px(2)))
		var inner_w := maxf(1.0, size.x - pad * 2.0 - gap * float(pips - 1))
		var pip_w := inner_w / float(pips)
		var pip_h := maxf(2.0, size.y - pad * 2.0)
		var filled := int(ceil(ratio * float(pips))) if hp > 0 else 0
		var col := Color8(60, 215, 55) if ratio > 0.5 else (Color8(235, 195, 45) if ratio > 0.25 else Color8(225, 55, 45))
		for i in pips:
			var x := pad + float(i) * (pip_w + gap)
			var r := Rect2(Vector2(x, pad), Vector2(pip_w, pip_h))
			draw_rect(r, col if i < filled else Color8(48, 48, 48, 200))


## Computes pipe connection arrows [[FLUID|FLUID_BOTH, at, way], ...] for an entity preview from
## prototype eprops `x` and current recipe details `rd`.
static func preview_pipe_arrows(ptype: String, x: Dictionary, rd: Dictionary) -> Array:
	if x.is_empty() or not x.has("fb"):
		return []
	var fa := 3
	if ptype in AltArrows.CRAFTERS:
		var has_in := false
		var has_out := false
		for entry in (rd.get("i", []) if rd.get("i") is Array else []):
			if entry is Array and (entry as Array).size() >= 1 and str(entry[0]) == "fluid":
				has_in = true
				break
		for entry in (rd.get("o", []) if rd.get("o") is Array else []):
			if entry is Array and (entry as Array).size() >= 1 and str(entry[0]) == "fluid":
				has_out = true
				break
		fa = (1 if has_in else 0) + (2 if has_out else 0)
		if fa == 0 and rd.is_empty():
			fa = 3
	var out: Array = []
	for a in AltArrows.arrows_for(ptype, x, Vector2.ZERO, 0, fa):
		if a is Array and (a as Array).size() >= 3 and (int(a[0]) == AltArrows.FLUID or int(a[0]) == AltArrows.FLUID_BOTH):
			out.append(a)
	return out


## Updates the preview's pipe connection arrows (in 3D when the preview has a model, and metadata for
## fallback / tests).
static func set_preview_arrows(preview_ctrl: Control, arrows: Array) -> void:
	if preview_ctrl == null or not is_instance_valid(preview_ctrl):
		return
	preview_ctrl.set_meta("pipe_arrows", arrows.duplicate(true))
	var view := preview_ctrl.find_child("PreviewView", true, false)
	if view != null and view.has_method("set_pipe_arrows"):
		view.call("set_pipe_arrows", arrows)


## Updates the preview's health pips bar in place (`hp_data` is `[hp, max_hp]` or null to hide).
static func set_preview_health(preview_ctrl: Control, hp_data) -> void:
	if preview_ctrl == null or not is_instance_valid(preview_ctrl):
		return
	var bar := preview_ctrl.find_child("PreviewHealth", true, false) as _PreviewHealth
	if bar == null:
		return
	if hp_data is Array and (hp_data as Array).size() >= 2 and int(hp_data[1]) > 0:
		bar.set_health(int(hp_data[0]), int(hp_data[1]))
	else:
		bar.set_health(0, 0)


## The entity on Factorio's checkerboard: its 3D model, seen from the game's angle, in a world of its
## own (only the model and a light), or its icon without a model.
static func preview(proto_name: String, proto_type: String, footprint: Vector2, rocket := false) -> Control:
	var frame := Kit.panel("FDeepFrame")
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var holder := Control.new()
	holder.custom_minimum_size = Vector2(Kit.px(Kit.SLOT * Kit.COLUMNS - 8), Kit.px(PREVIEW_HEIGHT))
	holder.clip_contents = true
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var checker := func() -> void:
		var cell := float(Kit.px(32))
		var cols := ceili(holder.size.x / cell)
		var rows := ceili(holder.size.y / cell)
		for y in rows:
			for x in cols:
				holder.draw_rect(Rect2(Vector2(x, y) * cell, Vector2(cell, cell)), CHECKER[(x + y) % 2])
	holder.draw.connect(checker)
	frame.add_child(holder)
	var hp_bar := _PreviewHealth.new()
	hp_bar.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	hp_bar.offset_left = Kit.px(8)
	hp_bar.offset_right = -Kit.px(8)
	hp_bar.offset_top = -Kit.px(16)
	hp_bar.offset_bottom = -Kit.px(6)
	var mesh: Mesh = null
	var resolved := ""
	if proto_name != "":
		for candidate: String in ModelLibrary.entity_models(proto_name, proto_type, {}, 0):
			mesh = ModelLibrary.mesh_for(candidate)
			if mesh != null:
				resolved = candidate
				break
	if mesh == null:
		var t := icon(Kit.item_icon(proto_name), 48)
		t.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
		holder.add_child(t)
		holder.add_child(hp_bar)
		return frame
	var view := _PreviewView.new()
	view.name = "PreviewView"
	view.stretch = true
	view.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	view.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var vp := SubViewport.new()
	OwnWorld.give(vp)
	vp.transparent_bg = true
	vp.msaa_3d = Viewport.MSAA_4X
	vp.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE
	var world_root := Node3D.new()
	var model_holder := Node3D.new()
	world_root.add_child(model_holder)
	vp.add_child(world_root)
	var sun := DirectionalLight3D.new()
	sun.light_energy = 1.5
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	# From the upper left, as the game's sprites are lit (their shadows fall to the right).
	sun.rotation_degrees = Vector3(-50, -40, 0)
	vp.add_child(sun)
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_CLEAR_COLOR
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.55, 0.55, 0.6)
	env.environment.ambient_light_energy = 1.2
	vp.add_child(env)
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.current = true
	world_root.add_child(cam)
	view.vp = vp
	view.world_root = world_root
	view.holder = model_holder
	view.cam = cam
	view.sun = sun
	view.proto_name = proto_name
	view.proto_type = proto_type
	view.footprint = footprint
	view.base_mesh = mesh
	view.resolved = resolved
	if rocket:
		var hole := ModelLibrary.silo_hole_spec(resolved)
		view.rocket_at = Vector3(hole.x, Visuals.flying_height(ROCKET), hole.y)
		view.rocket_mesh = rocket_top(ModelLibrary.mesh_for(ROCKET), view.rocket_at.y)
	view.add_child(vp)
	view.build_pieces()
	holder.add_child(view)
	holder.add_child(hp_bar)
	return frame


# --- crafters ------------------------------------------------------------------------------------------

## The recipe's ingredients and products ({i: [[type, name, amount]], o: [...]}): `gui.rd`, else
## the hand recipe's details the UI model has.
static func recipe_details(screen, recipe: String) -> Dictionary:
	var rd = screen._last.get("rd")
	if rd is Dictionary:
		return rd
	if recipe != "" and screen.model != null:
		var r: Dictionary = screen.model.recipe(recipe)
		if not r.is_empty() and not (r["ingredients"] as Array).is_empty():
			var to_rd := func(l: Array) -> Array: return l.map(func(p): return ["item", str(p[0]), float(p[1])])
			var products: Array = r["products"]
			return {"i": to_rd.call(r["ingredients"]), "o": to_rd.call(products),
				"od": products.map(func(p): return p[2] if (p as Array).size() > 2 else [1.0, p[1], p[1]])}
	return {}


## The recipe row: its icon, its name and, unless the recipe is fixed, the gear button.
static func recipe_row(recipe: String, fixed: bool, on_gear: Callable) -> Control:
	var r := _row(12)
	r.custom_minimum_size.y = Kit.px(40)
	if recipe == "":
		r.add_child(bold("No recipe set"))
	else:
		var t := icon(Kit.item_icon(recipe))
		t.tooltip_text = Kit.recipe_name(recipe)
		r.add_child(t)
		r.add_child(bold(Kit.recipe_name(recipe)))
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	r.add_child(spacer)
	if not fixed:
		var gear := Button.new()
		gear.name = "ChangeRecipe"
		gear.focus_mode = Control.FOCUS_NONE
		gear.custom_minimum_size = Kit.pxv(40, 40)
		gear.tooltip_text = "Change recipe"
		var tex := GuiAssets.core_sprite("icons/change-recipe.png")
		if tex != null:
			gear.icon = tex
			gear.expand_icon = true
			gear.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
			gear.add_theme_constant_override("icon_max_width", Kit.px(28))
		else:
			gear.text = "⚙"
		gear.pressed.connect(on_gear)
		r.add_child(gear)
	return r


## Total of `name` in the machine's `role` (items) or its fluid boxes (fluids).
static func _have(screen, role: String, type: String, name: String) -> float:
	var slots: Array = [] if type == "fluid" else screen._slot_list(role)
	var fb: Variant = screen._last.get("fb")
	var fluid_boxes: Array = fb as Array if fb is Array else []
	return float(_nat().prod_have_amount(slots, fluid_boxes, type, name))


## The slot (1-based) of `role` that holds `name`, else the first empty one, else 0.
static func _slot_of(screen, role: String, name: String) -> int:
	var slots: Array = screen._slot_list(role) if screen.knows_slots(role) else []
	return int(_nat().prod_slot_of(screen.knows_slots(role), slots, name))


## Machines standing for another reason than their ingredients: Factorio leaves an empty ingredient slot grey then
## (measured: a full assembling machine and a silo with its rocket waiting).
const NOT_SHORT := ["full_output", "waiting_to_launch_rocket"]


## One ingredient or product of the recipe as a slot: what the machine holds of it (a ghost when
## nothing), red when an ingredient is short, gold when a product is waiting.
## `fine`: a product's [chance, lowest, highest]: "0.7% per craft".
static func recipe_slot(screen, role: String, entry: Array, product: bool, fine: Array = []) -> Slot:
	var type := str(entry[0])
	var name := str(entry[1])
	var need := float(entry[2]) if entry.size() > 2 else 1.0
	var per := Info.amount_text(need, fine).trim_suffix(" × ") if fine.size() >= 3 else _num(need)
	var have := _have(screen, role, type, name)
	var index := 0 if type == "fluid" else _slot_of(screen, role, name)
	var stack: Dictionary = {} if have <= 0 or type == "fluid" else {"item": name, "count": int(have)}
	var s: Slot
	if type == "fluid":
		s = Slot.new()
		s.mouse_filter = Control.MOUSE_FILTER_PASS
		if have > 0:
			s.set_stack(name, roundi(have))
		s.set_tip(Kit.pretty(name), [["%s / %s per craft" % [str(roundi(have)), per]]])
	else:
		s = screen._stack_slot(role, index, stack)
	if have <= 0:
		s.filter_item = name  # Factorio's ghost of what goes there
		if s.tip_title == "":
			s.set_tip(Kit.pretty(name), [["%s per craft" % per, "", Kit.DISABLED_TEXT]])
	if not product and have < need:
		s.theme_type_variation = "FRedSlot" if not (str(screen._last.get("status", "")) in NOT_SHORT) else s.theme_type_variation
	elif product and have > 0:
		s.theme_type_variation = "FYellowSlot"
	if type != "fluid":
		_hover_lights(screen, s, "%s:%s" % [role, name], [name])
	return s


## I2: the slot's fixed item lights up in the inventory while hovered (ui_model.gd hover_lights).
static func _hover_lights(screen, s: Slot, key: String, items: Array) -> void:
	if screen.model != null and screen.model.has_method("hover_lights"):
		screen.model.hover_lights(s, key, items)


static func _num(v: float) -> String:
	return _nat().prod_format_num(v)


## Whether the force has any mining productivity technology researched, for Factorio's empty
## productivity bar on mining drills (even when the drill's own bonus is 0).
static func _has_mining_productivity(screen) -> bool:
	if screen == null:
		return false
	var m = screen.get("model")
	if m == null:
		return false
	var techs = m.get("techs")
	if not (techs is Dictionary):
		return false
	for k in techs:
		var t = techs[k]
		if t is Dictionary and int((t as Dictionary).get("state", 0)) == 2:
			var effs = (t as Dictionary).get("effects")
			if effs is Array:
				for eff in effs:
					if eff is Array and (eff as Array).size() >= 1 and str(eff[0]) == "mining-drill-productivity-bonus":
						return true
			if str(k).begins_with("mining-productivity"):
				return true
	return false


## The middle of a production row: the progress bar with %, and the purple productivity bar under
## it when the machine has a bonus (or a mining drill when mining productivity is researched). Returns [column, progress bar].
static func progress_column(screen, value: float) -> Array:
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", Kit.px(2))
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	var bar := text_bar(PRODUCTION_GREEN, value, "0%")
	bar.name = "ProgressBar"
	set_percent(bar, value)
	col.add_child(bar)
	# Factorio draws the productivity bar when bonus > 0, on mining drills whenever the force has
	# mining productivity research (even empty at 0%), and on a rocket silo with no bonus too.
	var is_drill: bool = screen.has_method("proto_type") and (str(screen.proto_type()) in DRILL_TYPES)
	var show_bonus: bool = int(screen._last.get("pb", 0)) > 0 \
		or (is_drill and (screen._last.has("pb") or _has_mining_productivity(screen))) \
		or (silo_as_factorio and str(screen._last.get("kind", "")) == "silo")
	if show_bonus:
		var bonus := thin_bar(BONUS_PURPLE, int(screen._last.get("bp", 0)) / 1000.0)
		bonus.tooltip_text = "%s: +%d%%" % [LocaleNames.words("gui-bonus.productivity-bonus", "Productivity bonus"), roundi(int(screen._last.get("pb", 0)) / 10.0)]
		bonus.mouse_filter = Control.MOUSE_FILTER_PASS
		bonus.name = "BonusBar"
		if screen is Control:
			(screen as Control).set_meta("bonus_bar", bonus)  # machine_screen.gd moves it on (smooth-progress)
		col.add_child(bonus)
	return [col, bar]


## An assembler's window below the preview. Returns the progress bar (machine_screen.gd updates it).
static func crafter(screen, body: Control, recipe: String, on_gear: Callable) -> ProgressBar:
	var fixed := int(screen._last.get("fixed", 0)) == 1 or str(screen._last.get("kind", "")) == "silo"
	body.add_child(recipe_row(recipe, fixed, on_gear))
	body.add_child(line())
	var rd := recipe_details(screen, recipe)
	var row := _row(0)
	row.add_theme_constant_override("separation", Kit.px(4))
	var ins: Array = rd.get("i", []) if rd.get("i") is Array else []
	var outs: Array = rd.get("o", []) if rd.get("o") is Array else []
	var ingredients := _row(0)
	if rd.is_empty():
		ingredients.add_child(bare_row(screen, "input", maxi(1, (screen._slot_list("input") as Array).size())))
	for e in ins:
		if e is Array and e.size() >= 3:
			ingredients.add_child(recipe_slot(screen, "input", e, false))
	row.add_child(ingredients)
	var pc := progress_column(screen, int(screen._last.get("pr", 0)) / 1000.0)
	row.add_child(pc[0])
	var products := _row(0)
	if rd.is_empty():
		products.add_child(bare_row(screen, "output", maxi(1, (screen._slot_list("output") as Array).size())))
	var od: Array = rd.get("od", []) if rd.get("od") is Array else []
	for i in outs.size():
		var e = outs[i]
		if e is Array and e.size() >= 3:
			products.add_child(recipe_slot(screen, "output", e, true, od[i] if i < od.size() else []))
	row.add_child(products)
	body.add_child(row)
	body.add_child(line())
	if screen.knows_slots("fuel"):
		body.add_child(burner_row(screen))
	if screen.knows_slots("modules"):
		body.add_child(bare_row(screen, "modules"))
	return pc[1]


# --- furnaces -------------------------------------------------------------------------------------------

## A furnace (and the recycler): the product row, source + bar + result, the fuel row, modules.
static func furnace(screen, body: Control) -> ProgressBar:
	var recipe := str(screen._last.get("recipe", screen._last.get("rp", "")))
	var rd := recipe_details(screen, recipe)
	var outs: Array = rd.get("o", []) if rd.get("o") is Array else []
	var product := ""
	if outs.size() == 1 and outs[0] is Array:
		product = str(outs[0][1])
	var head := _row(12)
	head.custom_minimum_size.y = Kit.px(40)
	if product != "" and recipe != "":
		head.add_child(icon(Kit.item_icon(product)))
		head.add_child(bold(Kit.pretty(product)))
	else:
		head.add_child(bold("No recipe set"))
	body.add_child(head)
	body.add_child(line())
	var row := _row(4)
	for i in maxi(1, (screen._slot_list("input") as Array).size()):
		var stacks: Array = screen._slot_list("input")
		row.add_child(screen._stack_slot("input", i + 1 if screen.knows_slots("input") else 0, stacks[i] if i < stacks.size() else {}))
	var pc := progress_column(screen, int(screen._last.get("pr", 0)) / 1000.0)
	row.add_child(pc[0])
	var outputs: Array = screen._slot_list("output")
	var many := outputs.size() > 4
	if not many:
		for i in maxi(1, outputs.size()):
			var st: Dictionary = outputs[i] if i < outputs.size() else {}
			var s: Slot = screen._stack_slot("output", i + 1 if screen.knows_slots("output") else 0, st)
			if not st.is_empty():
				s.theme_type_variation = "FYellowSlot"
			row.add_child(s)
	body.add_child(row)
	if many:  # the recycler: its 12 outputs as a 6 x 2 grid at the right, faint cells to the left
		var out_row := _row(0)
		var faint := Kit.slot_grid(4)
		for i in 8:
			faint.add_child(faint_cell())
		out_row.add_child(faint)
		var spacer := Control.new()
		spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		out_row.add_child(spacer)
		var grid := Kit.slot_grid(6)
		for i in outputs.size():
			var s: Slot = screen._stack_slot("output", i + 1 if screen.knows_slots("output") else 0, outputs[i])
			if not (outputs[i] as Dictionary).is_empty():
				s.theme_type_variation = "FYellowSlot"
			grid.add_child(s)
		out_row.add_child(grid)
		body.add_child(out_row)
	body.add_child(line())
	if screen.knows_slots("fuel"):
		body.add_child(burner_row(screen))
	if screen.knows_slots("modules"):
		body.add_child(bare_row(screen, "modules"))
	return pc[1]


# --- burners and heat -------------------------------------------------------------------------------

## The fuel slot(s), the red bar of the fuel left in the burning item, the burnt result slot(s).
static func burner_row(screen) -> Control:
	var row := _row(8)
	var fuel := Kit.slot_grid(maxi(1, (screen._slot_list("fuel") as Array).size()))
	var stacks: Array = screen._slot_list("fuel")
	var empty_fuel := _fuel_placeholder(screen)
	for i in maxi(1, stacks.size()):
		var s: Slot = screen._stack_slot("fuel", i + 1 if screen.knows_slots("fuel") else 0, stacks[i] if i < stacks.size() else {})
		if empty_fuel != null:
			s.empty_icon = empty_fuel
		fuel.add_child(s)
	row.add_child(fuel)
	var bar := thin_bar(BURNING_RED, int(screen._last.get("bn", 0)) / 1000.0)
	bar.name = "BurnerBar"
	bar.tooltip_text = "Fuel left in the burning item"
	screen.set_meta("fuel_bar", bar)  # machine_screen.gd moves it on between states (I26)
	bar.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(bar)
	if screen.knows_slots("burnt"):
		var burnt: Array = screen._slot_list("burnt")
		var grid := Kit.slot_grid(maxi(1, burnt.size()))
		for i in burnt.size():
			grid.add_child(screen._stack_slot("burnt", i + 1, burnt[i]))
		row.add_child(grid)
	return row


## The empty fuel slot's placeholder: fuel, or a biochamber's nutrients, or a spawner's food.
static func _fuel_placeholder(screen) -> Texture2D:
	match str(screen.proto_name):
		"biochamber":
			return GuiAssets.core_sprite("icons/mip/empty-nutrients-slot.png")
		"captive-biter-spawner":
			return GuiAssets.core_sprite("icons/mip/empty-food-slot.png")
	return GuiAssets.core_sprite("icons/mip/empty-fuel-slot.png")


## A temperature as Factorio's windows write it: "Temperature: 671.69 °C", from a thousand "Temperature: 1.0 k°C"
## (seen on a nuclear reactor at its most).
static func temperature_text(t: float) -> String:
	return "%s: %s" % [LocaleNames.words("description.temperature", "Temperature"),
		"%.1f k°C" % (t / 1000.0) if t >= 1000.0 else "%.2f °C" % t]


## Factorio's heat bar: red, full width, "Temperature: 671.69 °C" inside it.
static func temperature_bar(screen) -> Control:
	var t := int(screen._last.get("tc", int(screen._last.get("temp", 0)) * 100)) / 100.0
	var top := float(screen._last.get("tmax", 1000.0))
	# From the 15 °C everything starts at to the maximum, as Factorio fills it.
	var bar := text_bar(HEAT_RED, (t - 15.0) / maxf(1.0, top - 15.0), temperature_text(t))
	bar.name = "TemperatureBar"
	return bar


## Boilers, reactors, heating towers, fusion reactors: the fuel row and the temperature bar.
static func burner(screen, body: Control) -> void:
	if screen.knows_slots("fuel"):
		body.add_child(burner_row(screen))
	if screen._last.has("tc") or screen._last.has("temp"):
		body.add_child(temperature_bar(screen))
	if screen.knows_slots("modules"):
		body.add_child(bare_row(screen, "modules"))


# --- mining drills ------------------------------------------------------------------------------------

## The mining bar with %, the productivity bar under it, the resource at the right (a pumpjack's
## yield under its icon); then the fuel row (burner drill) and the module row.
static func drill(screen, body: Control) -> ProgressBar:
	var row := _row(8)
	var pc := progress_column(screen, int(screen._last.get("mp", 0)) / 1000.0)
	row.add_child(pc[0])
	var mt := str(screen._last.get("mt", ""))
	if mt != "":
		var res := Control.new()
		res.custom_minimum_size = Kit.pxv(40, 40)
		var t := icon(_resource_icon(mt))
		t.position = Kit.pxv(4, 0)
		t.size = Kit.pxv(32, 32)
		t.tooltip_text = Kit.entity_name(mt)
		res.add_child(t)
		if screen._last.has("mr"):
			var l := Kit.label(("%.1f/s" % (int(screen._last["mr"]) / 100.0)))
			l.add_theme_font_override("font", Kit.font("bold"))
			l.add_theme_font_size_override("font_size", Kit.px(12))
			l.add_theme_color_override("font_outline_color", Color.BLACK)
			l.add_theme_constant_override("outline_size", Kit.px(3))
			l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			l.position = Kit.pxv(-6, 20)
			l.size = Kit.pxv(52, 18)
			res.add_child(l)
		row.add_child(res)
	body.add_child(row)
	if screen.knows_slots("fuel"):
		body.add_child(line())
		body.add_child(burner_row(screen))
	if screen.knows_slots("modules"):
		body.add_child(bare_row(screen, "modules"))
	return pc[1]


## A resource's icon: its item (iron ore), or its fluid (crude oil).
static func _resource_icon(name: String) -> Texture2D:
	return Kit.item_icon(name)


# --- labs ---------------------------------------------------------------------------------------------

## The research box (tech icon, name, green bar, %), the science pack slots (one per pack the lab
## takes, ghosts where empty), the modules.
static func lab(screen, body: Control) -> void:
	var tech := str(screen.model.research) if screen.model != null else ""
	var progress := float(screen.model.research_progress) if screen.model != null else 0.0
	var title := Kit.tech_name(tech) if tech != "" else "No research in progress. Press T."
	var done := str(screen.model.research_finished) if screen.model != null and lab_finished and tech == "" else ""
	if done != "":
		var keys := Controls.keys_text("open_technology")
		title = "%s finished. Press %s." % [Kit.tech_level_name(done, int(screen.model.research_finished_level)), keys if keys != "" else "T"]
		tech = done
		progress = 1.0
	# Factorio's research box: a slightly darker inset than the panel, not the deep frame.
	var box := PanelContainer.new()
	var inset := StyleBoxFlat.new()
	inset.bg_color = Color8(47, 46, 47)
	inset.border_color = Color8(25, 24, 25)
	inset.set_border_width_all(maxi(1, Kit.px(1)))
	box.add_theme_stylebox_override("panel", inset)
	var m := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		m.add_theme_constant_override("margin_" + side, Kit.px(8))
	box.add_child(m)
	var r := _row(12)
	m.add_child(r)
	if tech != "":
		r.add_child(icon(GuiAssets.tech_icon(tech)))
	var col := VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.add_theme_constant_override("separation", Kit.px(2))
	col.add_child(bold(title))
	var bar_row := _row(8)
	var bar := thin_bar(Kit.BAR_GREEN, progress)
	bar.name = "ResearchBar"
	bar_row.add_child(bar)
	var pct := Kit.label("%d%%" % floori(progress * 100.0))
	bar_row.add_child(pct)
	# machine_screen.gd moves the research bar and its % on between `rs` (smooth-progress); a
	# finished research's full bar stays as drawn.
	if done == "" and tech != "":
		screen.set_meta("lab_bar", bar)
		screen.set_meta("lab_pct", pct)
	elif screen.has_meta("lab_bar"):
		screen.remove_meta("lab_bar")
		screen.remove_meta("lab_pct")
	col.add_child(bar_row)
	r.add_child(col)
	body.add_child(box)
	var li = screen._last.get("li")
	if li is Array:
		screen.set_meta("lab_inputs", li)
	var packs: Array = screen.get_meta("lab_inputs") if screen.has_meta("lab_inputs") else []
	var pack_row := bare_row(screen, "input", Kit.COLUMNS, packs)
	screen.set_meta("lab_packs", pack_row)  # machine_screen.gd moves the pies on (smooth-progress)
	# What's left of each slot's top pack: Factorio's orange pie over the slot (`gui.ld`).
	var ld = screen._last.get("ld")
	if ld is Array:
		for entry in ld:
			if entry is Array and entry.size() >= 2 and int(entry[0]) >= 1 and int(entry[0]) <= pack_row.get_child_count():
				var s = pack_row.get_child(int(entry[0]) - 1)
				if s is Slot:
					(s as Slot).set_progress(int(entry[1]) / 1000.0)
	body.add_child(pack_row)
	if screen.knows_slots("modules"):
		body.add_child(bare_row(screen, "modules"))


# --- chests -------------------------------------------------------------------------------------------

## The chest's slots, 10 wide, with Factorio's red X limit button in the cell after the last slot
## (slots past the bar red), faint cells to the end of the row.
static func chest_grid(screen, role: String, x_button: Control, scroll_rows := 0) -> Control:
	var grid := Kit.slot_grid(Kit.COLUMNS)
	var stacks: Array = screen._slot_list(role)
	var exact: bool = screen.knows_slots(role)
	var cells := 0
	for i in stacks.size():
		grid.add_child(screen._stack_slot(role, i + 1 if exact else 0, stacks[i]))
		cells += 1
	if x_button != null:
		grid.add_child(x_button)
		cells += 1
		if screen.has_method("set_bar_hover"):
			var on_grid_exit := func() -> void: screen.set_bar_hover(0)
			grid.mouse_exited.connect(on_grid_exit)
	while cells == 0 or cells % Kit.COLUMNS != 0:
		grid.add_child(faint_cell())
		cells += 1
	if scroll_rows <= 0:
		# As many rows as fit in the window with the screen's heading, status and preview above them:
		# a modded warehouse's hundreds of slots (Space Exploration's) ran off the bottom of the screen.
		var fit: float = (screen.get_viewport_rect().size.y - Kit.px(320)) / float(Kit.px(Kit.SLOT))
		scroll_rows = maxi(4, floori(fit))
	if cells > Kit.COLUMNS * scroll_rows:  # a hub's or warehouse's hundreds of slots scroll
		var scroll := ScrollContainer.new()
		scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		scroll.focus_mode = Control.FOCUS_NONE
		scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
		scroll.custom_minimum_size = Vector2(0, Kit.px(Kit.SLOT * scroll_rows))
		scroll.add_child(grid)
		return scroll
	return grid


## Factorio's "Rocket progress": the rocket's way to ready, then the rocket parts built (both green with their
## %); `--silo-window=old`: the other way round.
const LAUNCH_STEPS := ["building_rocket", "create_rocket", "lights_blinking_open", "doors_opening", "doors_opened",
	"rocket_rising", "arms_advance", "rocket_ready"]


## Whether a silo's rocket stands up in it (`gui.rk` st).
static func rocket_stands(last: Dictionary) -> bool:
	if not silo_as_factorio or not (last.get("rk") is Dictionary):
		return false
	return str((last["rk"] as Dictionary).get("st", "")) in ["arms_advance", "rocket_ready", "launch_starting",
		"launch_started", "engine_starting", "arms_retract"]


static func rocket_progress(rk: Dictionary) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(6))
	box.add_child(line())
	box.add_child(Kit.label(LocaleNames.words("gui-rocket-silo.rocket-progress", "Rocket progress"), "FHeading"))
	var parts := float(rk.get("parts", 0)) / maxf(1.0, float(rk.get("need", 1)))
	var built := text_bar(PRODUCTION_GREEN, parts, "0%")
	set_percent(built, parts)
	built.tooltip_text = "Rocket parts: %d / %d" % [int(rk.get("parts", 0)), int(rk.get("need", 1))]
	built.name = "PartsBar"
	built.mouse_filter = Control.MOUSE_FILTER_PASS
	box.add_child(built)
	var st := str(rk.get("st", ""))
	var step := LAUNCH_STEPS.find(st)
	var ready := 1.0 if step < 0 and st != "" else maxf(0.0, step) / float(LAUNCH_STEPS.size() - 1)
	var launch := text_bar(PRODUCTION_GREEN, ready, "0%")
	set_percent(launch, ready)
	launch.tooltip_text = "The rocket on its way to the launch"
	launch.name = "LaunchBar"
	launch.mouse_filter = Control.MOUSE_FILTER_PASS
	box.add_child(launch)
	if silo_as_factorio:
		box.move_child(launch, built.get_index())
	return box


## "Rocket capacity usage" with its bar ("0 g/1 ton", `gui.rw`: grams in the rocket, grams it lifts).
static func rocket_capacity(rw: Array) -> Control:
	var r := _row(8)
	r.add_child(Kit.label(LocaleNames.words("gui-rocket-silo.rocket-capacity-used", "Rocket capacity usage")))
	var used := float(rw[0]) if rw.size() > 0 else 0.0
	var lift := maxf(1.0, float(rw[1]) if rw.size() > 1 else 1000000.0)
	var bar := text_bar(PRODUCTION_GREEN, used / lift, "%s/%s" % [_weight_text(used), _weight_text(lift)], 20)
	r.add_child(bar)
	return r


## Factorio's weights: "0 g", "250 kg", "1 ton".
static func _weight_text(grams: float) -> String:
	return _nat().prod_weight_text(grams)


## A heading with the logistic network dot at the right (green: in a network, grey: not, as 2.1's silo and requester
## chest show it).
static func network_heading(text: String, connected: bool) -> Control:
	var r := _row(8)
	var l := Kit.label(text, "FHeading")
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	r.add_child(l)
	var dot_tex := GuiAssets.status_dot("green" if connected else "grey")
	if dot_tex != null:
		var dot := icon(dot_tex, 16)
		dot.tooltip_text = "Connected to a logistic network" if connected else "Not connected to a logistic network"
		r.add_child(dot)
	return r


## A storage chest's "Logistic filters" and its one filter slot (plus optional quality row).
static func storage_filter(_screen, lg: Dictionary, choose: Callable, q_row: Control = null) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(8))
	box.add_child(network_heading("Logistic filters", lg.get("net") is Dictionary))
	var slot: Control = choose.call()
	slot.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	box.add_child(slot)
	if q_row != null:
		box.add_child(q_row)
	return box


## Requester and buffer chests: "Logistic requests" with the network dot, "Trash unrequested" (and
## the requester's "Request from buffer chests"), the request sections, then "Trash slots".
static func chest_requests(screen, lg: Dictionary, lc: Dictionary, sections: Control) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(8))
	box.add_child(network_heading("Logistic requests", lg.get("net") is Dictionary))
	var unit: int = screen.unit
	var tu := func(on: bool) -> void: Bridge.send({"t": "set_chest_logistics", "u": unit, "tu": 1 if on else 0})
	var c1 := MenuKit.checkbox("Trash unrequested", int(lc.get("tu", 0)) == 1)
	c1.toggled.connect(tu)
	box.add_child(c1)
	if lc.has("rb"):
		var rb := func(on: bool) -> void: Bridge.send({"t": "set_chest_logistics", "u": unit, "rb": 1 if on else 0})
		var c2 := MenuKit.checkbox("Request from buffer chests", int(lc.get("rb", 0)) == 1)
		c2.toggled.connect(rb)
		box.add_child(c2)
	box.add_child(sections)
	return box


## "Trash slots": 2 rows of 10, each empty one with the trash can. A hub's are Factorio's "Orbital drop slots"
## (`heading`).
static func trash_slots(screen, heading := "Trash slots") -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(8))
	box.add_child(Kit.label(heading, "FHeading"))
	var grid := Kit.slot_grid(Kit.COLUMNS)
	var stacks: Array = screen._slot_list("trash")
	var can := GuiAssets.core_sprite("icons/mip/empty-trash-slot.png")
	var cells := maxi(stacks.size(), 20)
	for i in cells:
		var st: Dictionary = stacks[i] if i < stacks.size() else {}
		var s: Slot = screen._stack_slot("trash", i + 1 if screen.knows_slots("trash") and i < stacks.size() else 0, st)
		s.empty_icon = can
		if i >= stacks.size():
			s.disabled = true
		grid.add_child(s)
	box.add_child(grid)
	return box


## The force's logistic groups (`gui.lgs`, sent with the recipe list's messages; kept between them).
static func logistic_groups(screen) -> Array:
	var lgs = screen._last.get("lgs")
	if lgs is Array:
		screen.set_meta("logistic_groups", lgs)
	return screen.get_meta("logistic_groups") if screen.has_meta("logistic_groups") else []


## Logistic group details (`gui.lgd` / `clog.lgd`): group name -> [member_count, [preview_icon_names...]].
static func logistic_group_details(screen) -> Dictionary:
	var lgd = screen._last.get("lgd")
	if lgd is Dictionary:
		screen.set_meta("logistic_group_details", lgd)
	return screen.get_meta("logistic_group_details") if screen.has_meta("logistic_group_details") else {}


## Places a `top_level` popup near `anchor` (or centered if no anchor), clamped inside the viewport.
static func place_popup(pop: Control, anchor: Control = null) -> void:
	if not pop.is_inside_tree():
		return
	pop.reset_size()
	var vp := pop.get_viewport_rect().size
	var sz := pop.get_combined_minimum_size()
	var at := (vp - sz) * 0.5
	if anchor != null and is_instance_valid(anchor) and anchor.is_inside_tree():
		var r := anchor.get_global_rect()
		at = Vector2(r.position.x, r.end.y + Kit.px(4))
	at.x = clampf(at.x, Kit.px(8), maxf(Kit.px(8), vp.x - sz.x - Kit.px(8)))
	at.y = clampf(at.y, Kit.px(8), maxf(Kit.px(8), vp.y - sz.y - Kit.px(8)))
	pop.position = at


## Factorio's "Select a logistic group" popup (the pencil): a floating FFrame with a title bar,
## name box + green tick, and a deep list of the force's groups showing each group's rich-text name,
## preview item icons, and member count `[N]`. `before_change` is called as a group is chosen.
static func group_editor(screen, index: int, current: String, before_change := Callable()) -> Control:
	var unit: int = screen.unit
	var pop := PanelContainer.new()
	pop.name = "GroupEditor"
	pop.theme = MenuKit.theme()
	pop.theme_type_variation = "FFrame"
	pop.top_level = true
	pop.z_index = 15
	pop.visible = false
	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", Kit.px(6))
	pop.add_child(outer)
	var title_bar := Kit.title_bar("Select a logistic group", true)
	(title_bar.get_child(title_bar.get_child_count() - 1) as Button).pressed.connect(func() -> void: pop.visible = false)
	outer.add_child(title_bar)
	var shallow := Kit.panel("FShallowFrame")
	outer.add_child(shallow)
	var pad := MarginContainer.new()
	for side_name in ["left", "right"]:
		pad.add_theme_constant_override("margin_" + side_name, Kit.px(8))
	for side_name in ["top", "bottom"]:
		pad.add_theme_constant_override("margin_" + side_name, Kit.px(6))
	shallow.add_child(pad)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(6))
	pad.add_child(box)
	var set_group := func(g: String) -> void:
		if before_change.is_valid():
			before_change.call()
		Bridge.send({"t": "set_section", "u": unit, "i": index, "g": g.strip_edges()})
		pop.visible = false
	var r := _row(6)
	var name_box := MenuKit.textbox(current, "[No group assigned]")
	name_box.name = "GroupName"
	name_box.custom_minimum_size.x = Kit.px(260)
	name_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_box.text_submitted.connect(func(t: String) -> void: set_group.call(t))
	var on_key := func(ev: InputEvent) -> void:
		var k := ev as InputEventKey
		if k != null and k.pressed and k.physical_keycode == KEY_ESCAPE:
			pop.visible = false
			name_box.release_focus()
			name_box.accept_event()
	name_box.gui_input.connect(on_key)
	LogicKit.icon_textbox(name_box, screen, "logistic_group")
	r.add_child(name_box)
	var ok := Button.new()
	ok.name = "ApplyGroup"
	ok.theme_type_variation = "FGreenButton"
	ok.focus_mode = Control.FOCUS_NONE
	ok.custom_minimum_size = Kit.pxv(28, 28)
	ok.tooltip_text = "Confirm"
	var tick := GuiAssets.core_sprite("icons/mip/check-mark-white.png")
	if tick != null:
		ok.icon = tick
		ok.expand_icon = true
	else:
		ok.text = "✓"
	ok.pressed.connect(func() -> void: set_group.call(name_box.text))
	r.add_child(ok)
	box.add_child(r)
	var groups := logistic_groups(screen)
	var details := logistic_group_details(screen)
	var frame := Kit.panel("FDeepFrame")
	var list := VBoxContainer.new()
	list.name = "Groups"
	list.add_theme_constant_override("separation", 0)
	var rows := {}
	var entries: Array = [""]
	for g in groups:
		var gn := str(g)
		if gn != "" and not entries.has(gn):
			entries.append(gn)
	for gname_v in entries:
		var gname := str(gname_v)
		var active := gname == current
		var b := Button.new()
		b.name = "Group_" + (gname if gname != "" else "none")
		b.text = gname if gname != "" else "[No group assigned]"
		# Keep b.text readable by tests (_find_button) while the rich-text + icons + count row draws over it.
		for col_name in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color", "font_focus_color"]:
			b.add_theme_color_override(col_name, Color(0, 0, 0, 0))
		b.toggle_mode = true
		b.focus_mode = Control.FOCUS_NONE
		b.button_pressed = active
		b.custom_minimum_size = Kit.pxv(300, 28)
		var bg := StyleBoxFlat.new()
		bg.bg_color = LogicKit.ACTIVE if active else Color8(36, 35, 36)
		var hover := bg.duplicate() as StyleBoxFlat
		hover.bg_color = LogicKit.ACTIVE.lightened(0.15) if active else Color8(60, 59, 60)
		for state in ["normal", "pressed", "focus"]:
			b.add_theme_stylebox_override(state, bg)
		b.add_theme_stylebox_override("hover", hover)
		b.add_theme_stylebox_override("hover_pressed", hover)
		var line := _row(6)
		line.set_anchors_preset(Control.PRESET_FULL_RECT)
		line.offset_left = Kit.px(8)
		line.offset_right = -Kit.px(8)
		line.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var ink := Kit.BLACK if active else Kit.WHITE
		var nl: Control = RichText.text_label(gname, "", ink) if gname != "" else Kit.label("[No group assigned]")
		if nl is Label:
			(nl as Label).vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			(nl as Label).add_theme_color_override("font_color", ink)
		nl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		line.add_child(nl)
		var sp := Control.new()
		sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
		line.add_child(sp)
		var extras := _row(6)
		extras.mouse_filter = Control.MOUSE_FILTER_IGNORE
		line.add_child(extras)
		fill_group_details(extras, details.get(gname) if gname != "" else null, active)
		rows[gname] = [extras, active]
		b.add_child(line)
		var chosen_name := gname
		b.pressed.connect(func() -> void: set_group.call(chosen_name))
		list.add_child(b)
	if entries.size() > 6:
		var sc := ScrollContainer.new()
		sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		sc.focus_mode = Control.FOCUS_NONE
		sc.custom_minimum_size = Kit.pxv(312, 28 * 6)
		sc.add_child(list)
		frame.add_child(sc)
	else:
		frame.add_child(list)
	box.add_child(frame)
	# The character's window has no details until asked (`lg_info`); the rows are filled as they come.
	var m = screen.get("model")
	if unit == 0 and m != null and m.has_signal("group_details_changed"):
		var refill := func() -> void:
			for gn in rows:
				fill_group_details(rows[gn][0], m.logistic_group_details.get(gn), rows[gn][1])
		m.group_details_changed.connect(refill)
		pop.tree_exiting.connect(func() -> void: m.group_details_changed.disconnect(refill))
	return pop


## A group row's preview icons and member count, from `[count, [item, ...]]` (nothing without it).
static func fill_group_details(into: Control, det, active: bool) -> void:
	for c in into.get_children():
		into.remove_child(c)
		c.queue_free()
	if not (det is Array and (det as Array).size() >= 2):
		return
	if det[1] is Array:
		for iname in det[1]:
			var ic := icon(Kit.item_icon(str(iname)), 18)
			ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
			into.add_child(ic)
	var cl := Kit.label("[%d]" % int(det[0]))
	cl.name = "GroupCount"
	cl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	cl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cl.add_theme_color_override("font_color", Kit.BLACK if active else Color8(128, 206, 240))
	into.add_child(cl)


## `set_section`'s delete of the section as it was drawn: sections go by index, which shifts when another player removes
## one, so the bridge also gets its group, request count and first request shown.
static func section_delete(unit: int, sec: Dictionary) -> Dictionary:
	var msg := {"t": "set_section", "u": unit, "i": int(sec.get("i", 0)), "del": 1, "was_g": str(sec.get("g", ""))}
	var shown: Array = sec.get("f") if sec.get("f") is Array else []
	if sec.has("n"):
		msg["was_n"] = int(sec["n"])
	if not shown.is_empty():
		msg["was_1"] = shown[0]
	return msg


## The one request that differs between a section's shown list and the list after a click, as set_section takes it:
## `was` (absent: a new one) and `now` (absent: taken away). Empty when nothing changed.
static func request_change(before: Array, after: Array) -> Dictionary:
	if after.size() > before.size():
		return {"now": after[-1]}
	for i in before.size():
		if after.size() < before.size():
			if i >= after.size() or after[i] != before[i]:
				return {"was": before[i]}
		elif after[i] != before[i]:
			return {"was": before[i], "now": after[i]}
	return {}


## Factorio's logistic sections: a header per section (on/off box, its group or "[No group
## assigned]", the rename pencil, editable multiplier, the red delete button), its request slots 10
## wide, then the full-width "Add section" button. `slots(section, filters, send)` draws a
## section's slots (`send` is invalid for non-manual/automatic sections, which are read-only).
static func sections(screen, secs: Array, slots: Callable) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", Kit.px(4))
	var unit: int = screen.unit
	# An open request editor holds a list from when it was opened, and the refresh of the character's Logistics tab
	# (`_logistics_editing`): every change to the sections closes it. (By id: the item chooser may answer after the
	# window was redrawn.)
	var box_id := box.get_instance_id()
	var close_requests := func() -> void:
		var shown := instance_from_id(box_id) as Node
		if shown != null:
			for re in shown.find_children("RequestEditor", "Control", true, false):
				(re as Control).visible = false
	for sec in secs:
		if not (sec is Dictionary):
			continue
		var i := int(sec.get("i", 0))
		var manual := int(sec.get("man", 1)) == 1
		var head := Kit.panel("FSubheader")
		var hr := _row(8)
		head.add_child(hr)
		var group := str(sec.get("g", ""))
		var editor: Control = null
		if manual:
			var on := MenuKit.checkbox("", int(sec.get("on", 1)) == 1)
			var set_on := func(v: bool) -> void: Bridge.send({"t": "set_section", "u": unit, "i": i, "on": 1 if v else 0})
			on.toggled.connect(set_on)
			hr.add_child(on)
		if group != "":
			var group_title := RichText.text_label(group, "FHeading", Kit.CAPTION)
			group_title.name = "GroupTitle"
			hr.add_child(group_title)
		else:
			hr.add_child(bold("[No group assigned]" if manual else "Automatic requests", Kit.CAPTION))
		if manual:
			var pencil := Button.new()
			pencil.focus_mode = Control.FOCUS_NONE
			pencil.theme_type_variation = "FFrameAction"
			pencil.custom_minimum_size = Kit.pxv(20, 20)
			pencil.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			pencil.tooltip_text = "Group"
			var pen := GuiAssets.core_sprite("rename-icon.png")
			if pen != null:
				pencil.icon = pen
				pencil.expand_icon = true
			pencil.name = "GroupButton"
			editor = group_editor(screen, i, group, close_requests)
			var toggle_editor := func() -> void:
				editor.visible = not editor.visible
				if editor.visible:
					if int(screen.unit) == 0:
						Bridge.send({"t": "lg_info"})
					place_popup(editor, pencil)
					(editor.find_child("GroupName", true, false) as LineEdit).grab_focus()
			pencil.pressed.connect(toggle_editor)
			hr.add_child(pencil)
			hr.add_child(Kit.label("×"))
			var mult_val := float(sec.get("m", 1.0))
			var mult_box := MenuKit.textbox(_num(mult_val), "1")
			mult_box.name = "SectionMultiplier"
			mult_box.custom_minimum_size = Kit.pxv(52, 24)
			mult_box.alignment = HORIZONTAL_ALIGNMENT_CENTER
			mult_box.tooltip_text = "Section multiplier"
			var sent_mult := [mult_val]
			var send_mult := func(raw: String) -> void:
				var cleaned := raw.strip_edges()
				if cleaned.is_valid_float():
					var val := clampf(float(cleaned), 0.0, 10000.0)
					if not is_equal_approx(val, float(sent_mult[0])):
						sent_mult[0] = val
						Bridge.send({"t": "set_section", "u": unit, "i": i, "m": val})
				else:
					mult_box.text = _num(float(sent_mult[0]))
			var on_mult_submit := func(t: String) -> void:
				send_mult.call(t)
				mult_box.release_focus()
			var on_mult_exit := func() -> void:
				send_mult.call(mult_box.text)
			mult_box.text_submitted.connect(on_mult_submit)
			mult_box.focus_exited.connect(on_mult_exit)
			mult_box.set_meta("sends_when_left", true)  # (machine_screen.gd)
			hr.add_child(mult_box)
		else:
			var auto_lbl := Kit.label("Circuit / Automatic")
			auto_lbl.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
			hr.add_child(auto_lbl)
			if float(sec.get("m", 1)) != 1.0:
				hr.add_child(Kit.label("× %s" % _num(float(sec.get("m", 1)))))
		var fill := Kit.panel("FDraggable")
		fill.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		fill.custom_minimum_size.y = Kit.px(24)
		fill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		hr.add_child(fill)
		if manual:
			var del := Button.new()
			del.theme_type_variation = "FRedButton"
			del.focus_mode = Control.FOCUS_NONE
			del.custom_minimum_size = Kit.pxv(28, 28)
			del.tooltip_text = "Delete section"
			var trash := GuiAssets.core_sprite("icons/mip/trash-white.png")
			if trash != null:
				del.icon = trash
				del.expand_icon = true
			else:
				del.text = "✕"
			# An open request editor or a focused box in the character's Logistics tab holds its refresh
			# (`_logistics_editing`), so the answer to this delete would be ignored: close them first.
			var on_delete := func() -> void:
				if editor != null:
					editor.visible = false
				close_requests.call()
				if del.is_inside_tree():
					del.get_viewport().gui_release_focus()
				Bridge.send(section_delete(unit, sec))
			del.pressed.connect(on_delete)
			hr.add_child(del)
		box.add_child(head)
		if editor != null:
			box.add_child(editor, true)  # readable: a second section's is "GroupEditor2"
		var filters: Array = (sec.get("f") as Array).duplicate(true) if sec.get("f") is Array else []
		var send := Callable()
		if manual:
			# Only the request that changed: the section may hold more than is shown (`n`), or others by now. A
			# bridge mod that doesn't count them (before 0.3.4) takes the whole list.
			send = func(l: Array) -> void:
				close_requests.call()
				var msg := {"t": "set_section", "u": unit, "i": i}
				if sec.has("n"):
					var change := request_change(filters, l)
					if change.is_empty():
						return
					msg.merge(change)
				else:
					msg["f"] = l
				Bridge.send(msg)
		box.add_child(slots.call(sec, filters, send))
	var add := MenuKit.button("Add section")
	add.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var on_add := func() -> void:
		close_requests.call()
		Bridge.send({"t": "set_section", "u": unit, "i": 0})
	add.pressed.connect(on_add)
	box.add_child(add)
	return box


# --- the agricultural tower ---------------------------------------------------------------------------

## "Input" (seeds) and "Output" rows, faint cells to the end of each row.
static func agricultural_tower(screen, body: Control) -> void:
	for pair in [["Input", "input"], ["Output", "output"]]:
		if screen.knows_slots(pair[1]) or screen._last.get("inv", {}).has(pair[1]):
			body.add_child(Kit.label(pair[0], "FHeading"))
			body.add_child(bare_row(screen, pair[1]))


# --- the recipe chooser -------------------------------------------------------------------------------

## Factorio's "Select a recipe for assembling": the item group tabs (when the recipes span several
## groups), the selected group's recipes 10 wide (a new row per subgroup), and with quality the
## "Ingredient quality" row with its tick. pick(recipe) sets one; done() closes the chooser.
static func recipe_chooser(screen, recipes: Array, groups: Array, current: String, group: String,
		on_group: Callable, pick: Callable, quality: String, on_quality: Callable, done: Callable) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 0)
	# [recipe, group, group order, subgroup key, order], sorted like Factorio's grid.
	var sorted_res: Dictionary = _nat().prod_sort_recipes(recipes, groups)
	var rows: Array = sorted_res["rows"] as Array
	var group_names: Array = sorted_res["group_names"] as Array
	if not group_names.has(group):
		group = ""
		for r in rows:
			if r[0] == current:
				group = r[1]
		if group == "" and not group_names.is_empty():
			group = group_names[0]
	var deep := Kit.panel("FDeepFrame")
	var inner := VBoxContainer.new()
	inner.add_theme_constant_override("separation", 0)
	deep.add_child(inner)
	# H2: the groups with a recipe a research marked (crafting_panel.gd), for the tabs' marks.
	var chooser_model = screen.get("model")
	var notes = chooser_model.get("recipe_notes") if chooser_model != null else null
	var noted_groups := func() -> Dictionary:
		var out := {}
		if notes is Dictionary and CraftingPanel.notes_shown():
			for r in rows:
				if (notes as Dictionary).has(r[0]):
					out[r[1]] = true
		return out
	var tabs: HBoxContainer = null
	if group_names.size() > 1:
		tabs = HBoxContainer.new()
		tabs.add_theme_constant_override("separation", 0)
		for g in group_names:
			var b := Button.new()
			b.theme_type_variation = "FTab"
			b.set_meta("ui_click", "filter_group_tab")  # Factorio's item-group tab: gui-square-button-large
			b.toggle_mode = true
			b.button_pressed = g == group
			b.focus_mode = Control.FOCUS_NONE
			b.custom_minimum_size = Kit.pxv(Kit.SLOT * Kit.COLUMNS / maxf(1.0, minf(group_names.size(), 6.0)), 64)
			b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b.tooltip_text = Kit.group_name(str(g))
			var tex := GuiAssets.group_icon(str(g))
			if tex != null:
				b.icon = tex
				b.expand_icon = true
				b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
				b.add_theme_constant_override("icon_max_width", Kit.px(56))
			else:
				b.text = Kit.group_name(str(g))
				b.clip_text = true
			var name := str(g)
			b.pressed.connect(func() -> void: on_group.call(name))
			b.set_meta("group", name)
			tabs.add_child(b)
		CraftingPanel.mark_group_tabs(tabs, noted_groups.call())
		inner.add_child(tabs)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.focus_mode = Control.FOCUS_NONE
	scroll.custom_minimum_size = Vector2(Kit.px(Kit.SLOT * Kit.COLUMNS), Kit.px(Kit.SLOT * CHOOSER_ROWS))
	var grid := Kit.slot_grid()
	scroll.add_child(grid)
	inner.add_child(scroll)
	# A recipe the machine can't make (surface conditions, machine limits, or non-normal quality on
	# a fluid-only / no-quality recipe) gets Factorio's red slot tint and can't be picked.
	var ru: Dictionary = screen.get("_recipes_uncraftable") if screen.get("_recipes_uncraftable") is Dictionary else {}
	var rnq: Dictionary = screen.get("_recipes_no_quality") if screen.get("_recipes_no_quality") is Dictionary else {}
	var cant_reason := func(name: String) -> String:
		if chooser_model != null and bool(chooser_model.forbids_recipe(name, false)):
			return str(chooser_model.cant_craft_reason(name, false))
		if ru.has(name):
			return "This machine cannot craft this recipe"
		if quality != "normal" and rnq.has(name):
			return "Cannot craft this recipe with %s quality ingredients" % quality
		return ""
	# The recipes of the group, or with a search every recipe whose name has the text, Factorio's way.
	var fill := func(query: String) -> void:
		for child in grid.get_children():
			grid.remove_child(child)
			child.queue_free()
		var items: Array = _nat().prod_filter_recipes(rows, query, group, group_names.size(), Kit.COLUMNS, Kit.recipe_name)
		var cells := 0
		for entry in items:
			var name: String = str(entry)
			if name == "":
				grid.add_child(Kit.empty_cell())
				cells += 1
				continue
			var reason: String = str(cant_reason.call(name))
			var is_forbidden := reason != ""
			var s := Slot.new()
			s.theme_type_variation = "FRedSlotButton" if is_forbidden else "FSlotButton"
			s.toggle_mode = true
			s.button_pressed = name == current
			s.set_stack(name, -1, is_forbidden)
			if s.ghost:  # a refused click leaves it as it was
				s.toggled.connect(func(_on: bool) -> void: s.set_pressed_no_signal(name == current))
			# J14: Factorio's recipe tooltip (ingredients, time, products, Total raw), from the hand
			# recipe's details or the recipe's Factoriopedia page, asked for as the mouse comes on it.
			s.set_tip("%s (Recipe)" % Kit.recipe_name(name))
			var m = screen.get("model")
			if m != null:
				var tip_lines_fn := func() -> Array:
					var lines: Array = CraftingPanel.recipe_tip_lines(m, m.recipe_info(name), false)
					if is_forbidden and not bool(m.forbids_recipe(name, false)):
						lines.append([reason, "", Kit.RED_TEXT])
					return lines
				s.tip_fn = tip_lines_fn
				s.mouse_entered.connect(func() -> void: m.recipe_info(name))
				# H2: a research's new recipe is marked here too until hovered (crafting_panel.gd).
				if notes is Dictionary and CraftingPanel.notes_shown() and (notes as Dictionary).has(name):
					CraftingPanel.add_note(s)
					var seen := func() -> void:
						(notes as Dictionary).erase(name)
						CraftingPanel.remove_note(s)
						if tabs != null:
							CraftingPanel.mark_group_tabs(tabs, noted_groups.call())
					s.mouse_entered.connect(seen)
			var on_pick := func(button_index: int, _shift: bool) -> void:
				if button_index != MOUSE_BUTTON_LEFT:
					return
				if is_forbidden:
					CraftingPanel.show_notice(grid, reason, true)
					return
				pick.call(name)
			s.clicked.connect(on_pick)
			grid.add_child(s)
			cells += 1
		while cells < Kit.COLUMNS * CHOOSER_ROWS or cells % Kit.COLUMNS != 0:
			grid.add_child(Kit.empty_cell())
			cells += 1
	# Factorio's search (Ctrl+F or the title bar's magnifier): shown while it has focus or text; Esc
	# clears it, then hides it.
	var search := MenuKit.textbox(str(screen.get_meta("chooser_search", "")), "Search recipes (Esc: clear)")
	search.name = "ChooserSearch"
	search.focus_mode = Control.FOCUS_CLICK
	search.visible = search.text != ""
	var on_text := func(t: String) -> void:
		screen.set_meta("chooser_search", t)
		fill.call(t)
	search.text_changed.connect(on_text)
	var on_key := func(ev: InputEvent) -> void:
		if CraftingPanel.search_enter(search, ev):
			return
		var k := ev as InputEventKey
		if k != null and k.pressed and k.physical_keycode == KEY_ESCAPE:
			if search.text != "":
				search.text = ""
				on_text.call("")
			else:
				search.visible = false
				search.release_focus()
			search.accept_event()
	search.gui_input.connect(on_key)
	box.add_child(search)
	box.move_child(search, 0)
	fill.call(search.text)
	box.add_child(deep)
	var qualities: Array = screen._last.get("ql") if screen._last.get("ql") is Array else []
	if qualities.size() > 1:
		var foot := Kit.panel("FSubheader")
		var fr := _row(4)
		foot.add_child(fr)
		var l := Kit.label("Ingredient quality")
		l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		fr.add_child(l)
		var group_q := ButtonGroup.new()
		for q in qualities:
			var qb := Button.new()
			qb.theme_type_variation = "FSlotButton"
			qb.toggle_mode = true
			qb.button_group = group_q
			qb.focus_mode = Control.FOCUS_NONE
			qb.custom_minimum_size = Kit.pxv(28, 28)
			qb.button_pressed = str(q) == quality
			qb.tooltip_text = Kit.pretty(str(q)).capitalize()
			var qt := Slot.quality_icon(str(q)) if str(q) != "normal" else GuiAssets.data_sprite("base/graphics/icons/quality-normal.png")
			if qt != null:
				qb.icon = qt
				qb.expand_icon = true
			else:
				qb.text = str(q).substr(0, 1).to_upper()
			var qname := str(q)
			qb.pressed.connect(func() -> void: on_quality.call(qname))
			fr.add_child(qb)
		var spacer := Control.new()
		spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		fr.add_child(spacer)
		var ok := Button.new()
		ok.theme_type_variation = "FGreenButton"
		ok.focus_mode = Control.FOCUS_NONE
		ok.custom_minimum_size = Kit.pxv(28, 28)
		ok.tooltip_text = "Confirm"
		var tick := GuiAssets.core_sprite("icons/mip/check-mark-white.png")
		if tick != null:
			ok.icon = tick
			ok.expand_icon = true
		else:
			ok.text = "✓"
		ok.pressed.connect(done)
		fr.add_child(ok)
		box.add_child(foot)
	return box
