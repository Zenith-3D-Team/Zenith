extends Control
## What Factorio's map view switches draw over the charted map ([gui-map-view-settings]):
## electric networks (the poles' supply areas), logistic networks (roboports' logistic and
## construction areas), turret coverage, train stop names, worker robots, rail signal states and
## recipe icons, from the charts' `ov` (ui_model.gd map_overlays), and the whole surface's roboports
## from `mrp` (H13: the network shows whole, not only where charts were loaded). Which ones show is
## ui_settings.gd's map/show_* switches. The map view and the minimap each have one of these over
## their map, filling it; the minimap's draws only what Factorio's minimap does (`minimap`).
##
## Areas are drawn solid inside a CanvasGroup that is made translucent as a whole, so overlapping
## areas read as one covered region, like Factorio's map, instead of getting darker.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const UiSettings := preload("res://scripts/ui/ui_settings.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")

## Factorio-like map colours.
const ELECTRIC := Color(0.13, 0.55, 0.85)
const LOGISTIC := Color(1.0, 0.6, 0.1)
const CONSTRUCTION := Color(0.3, 0.75, 0.3)
const TURRET := Color(0.95, 0.15, 0.1)
const ROBOT := Color(1.0, 0.9, 0.55)
## How far the artillery remote can aim, while it is held: a ring round each artillery turret in utility-constants'
## chart artillery_range_color, this wide on screen (pixels).
const ARTILLERY := Color(0.8, 0.25, 0.25)
const ARTILLERY_PX := 2.0
## Copper wires between poles, with the electric layer (Factorio draws them over the supply areas).
const WIRE := Color(0.95, 0.72, 0.35, 0.9)
## Pollution: each chunk tinted by how much it holds, stronger on a log scale (owner's C12).
const POLLUTION := Color(0.85, 0.12, 0.05)
const POLLUTION_FULL := 10000.0  # this much (and more) is the strongest tint
## Vulcanus' demolisher territories' borders (owner's #4).
const TERRITORY := Color(0.9, 0.12, 0.08, 0.85)
## Their ground, striped across as Factorio's map marks a hazard (G20): a light red wash with
## stronger diagonal bands, a stripe and a gap at least this many screen pixels.
const TERRITORY_WASH := Color(0.9, 0.12, 0.08, 0.1)
const TERRITORY_STRIPE := Color(0.9, 0.12, 0.08, 0.26)
const STRIPE_PX := 18.0
## Past this many territory chunks in view only the wash is drawn (zoomed far out).
const STRIPED_CHUNKS := 3000
## I16: the border itself is a band of warning stripes, red and dark at a slant, as Factorio's map
## draws a territory's edge: this wide on screen (pixels, kept within), each stripe as wide again.
const BORDER_PX := 0.3
const BORDER_MIN_PX := 5.0
const BORDER_MAX_PX := 10.0
const TERRITORY_DARK := Color(0.12, 0.02, 0.01, 0.8)
## Past this many border segments in view the border is a plain line.
const STRIPED_EDGES := 1500
## The territories in a layer of their own (`territory`), drawn as one mesh of quads in tile
## coordinates whose stripes map_territory.gdshader works out (one draw call; panning only moves the
## mesh, a zoom step builds the border's quads again). They were part of `shade`: thousands of
## stripes clipped one by one in GDScript and drawn one by one, on every open, pan and zoom step and
## every time the shade was drawn again (90-116 ms a map open on Vulcanus). The unseen chunks are
## walked from the charted ones when those are fewer, one rectangle a run. --map-territory=old: as
## before.
static var territory_shader := not preload("res://scripts/switches.gd").has("--map-territory=old")
const TERRITORY_SHADER := preload("res://shaders/map_territory.gdshader")
## defines.signal_state: open, closed, reserved, reserved by circuit network (as before G1, with
## --map-signal-colors=off).
const SIGNAL_COLORS := [Color(0.2, 0.9, 0.2), Color(0.95, 0.15, 0.1), Color(1.0, 0.85, 0.1), Color(0.2, 0.5, 1.0)]
## G1: Factorio's map signal colours (utility-constants chart: red_signal_color, green_, blue_,
## yellow_). A rail signal by defines.signal_state (open, closed, reserved, closed by the circuit
## network: red), a chain signal by its defines.chain_signal_state (all open green, partially open
## blue, none open red), yellow while reserved as the 3D signal (movers.lua).
const MAP_SIGNAL_GREEN := Color(0, 1, 0)
const MAP_SIGNAL_RED := Color(1, 0, 0)
const MAP_SIGNAL_YELLOW := Color(1, 1, 0)
const MAP_SIGNAL_BLUE := Color(0, 0, 1)
static var signal_colors := not preload("res://scripts/switches.gd").has("--map-signal-colors=off")
## P3: a train stop's name as Factorio's map writes it (utility-constants chart_train_stop_text_color,
## _disabled_, _full_): the bridge's state after the name, 1 disabled by its circuit condition, 2
## full. --map-stop-colors=off: always white, as before.
const STOP_TEXT := Color(1, 1, 1)
const STOP_TEXT_DISABLED := Color(0.9, 0.2, 0.2)
const STOP_TEXT_FULL := Color(0.5, 0.5, 0.9)
static var stop_colors := not preload("res://scripts/switches.gd").has("--map-stop-colors=off")
## Vehicles as Factorio 2.1's chart draws them (`mtr` `lp` / `v`): rolling stock and spidertrons by
## their prototypes' minimap_representation (read from the install), cars and tanks (no picture) as
## their box in utility-constants' chart vehicle_inner_color inside vehicle_outer_color.
## `--map-vehicles=off`: carriages as rectangles in their own colour and no other vehicles, as before.
static var map_vehicles_on := preload("res://scripts/switches.gd").value("--map-vehicles", "on") != "off"
const VEHICLE_OUTER := Color(1, 0.1, 0.1)
const VEHICLE_INNER := Color(0.9, 0.9, 0.9)
## The base game's minimap_representation (base/prototypes/entity/trains.lua, entities.lua):
## file under the install's data folder, and its size in tiles (size x scale at 32 px a tile) or
## zero for rolling stock, which is stretched over the carriage's box as the rectangles were.
const MINIMAP_PICTURES := {
	"locomotive": ["base/graphics/entity/locomotive/minimap-representation/locomotive-minimap-representation.png", 0.0],
	"cargo-wagon": ["base/graphics/entity/cargo-wagon/minimap-representation/cargo-wagon-minimap-representation.png", 0.0],
	"fluid-wagon": ["base/graphics/entity/fluid-wagon/minimap-representation/fluid-wagon-minimap-representation.png", 0.0],
	"artillery-wagon": ["base/graphics/entity/artillery-wagon/minimap-representation/artillery-wagon-minimap-representation.png", 0.0],
	"spidertron": ["base/graphics/entity/spidertron/spidertron-map.png", 2.0],
}
## A spidertron's picture is never drawn smaller than this (px), so one far out still shows.
const SPIDER_MIN_PX := 8.0
static var _minimap_textures := {}  # file -> Texture2D or null (no install)

var model
var settings = UiSettings.shared()
## Where the map is drawn from, set by the view each time it draws: tiles in the middle, screen
## pixels per tile.
var centre := Vector2.ZERO
var scale_px := 1.0
## Text (train stop names) only where there is room for it: the map view, not the minimap.
var show_text := true
## The minimap: Factorio's draws only the map, players, trains, its stations' markers and tags,
## whatever the map view's switches say (checked in 2.1.24 with logistic, electric and turret
## coverage on in the map view): no coverage areas, wires, pollution, robots, signals or recipes.
## Drawing those, and again on every 24 px the view moved, was the minimap's stutter while running.
var minimap := false
## The logistic areas show whatever the switch says: the logistic networks window opened the map.
var force_logistic := false
## Where the character is (tiles), set by the view: the ground round it counts as seen.
var character_at := Vector2.ZERO
## Charted chunks no radar sees are drawn this much darker, as Factorio's map does.
const UNSEEN := Color(0, 0, 0, 0.4)

## The layers, each a canvas of its own drawn again only when its own data changed (the minimap
## drew every layer up to four times a second, 15-20 ms each time on a big base: the stutter
## standing still), in drawing order: the four coverage areas (each in its CanvasGroup), then
## `shade` (unseen chunks dimmed, pollution, territories), `wires`, `trains` and `marks` (robots,
## signals, stops and recipe icons, last: over the coverage areas, C11).
## `territory` (demolisher territories, over the shade) draws nothing with --map-territory=old.
const LAYERS := ["construction", "logistic", "electric", "turret", "shade", "territory", "wires", "artillery", "trains", "marks"]
var _groups := {}  # kind -> [CanvasGroup, Control]
var _canvas := {}  # layer -> its Control
var shade := Control.new()
var territory := Control.new()
## The territories' mesh (tile coordinates): the ground's quads kept until the territories change,
## the border's built again when the zoom or the plain/striped choice changes. The last drawing's
## quads (tests).
var _terr_mesh := ArrayMesh.new()
var _terr_ground: Array = []  # [vertices, uvs] of the ground's quads, empty: build them
var _terr_key := []
var territory_quads := Vector2i.ZERO
var territory_quads_built := Vector2i.ZERO
## [ground striped, border striped] at the last drawing (tests).
var territory_striped := [false, false]
var mesh_builds := 0
## The unseen chunks' rectangles at the last drawing (tests).
var unseen_runs := 0
var wires := Control.new()
var artillery := Control.new()
## The artillery remote is held (map_view.gd): the `artillery` layer draws. Rings drawn last (tests).
var artillery_held := false:
	set(on):
		if on != artillery_held:
			artillery_held = on
			_dirty["artillery"] = true
			_forced = true
var rings_drawn := 0
var trains := Control.new()
## map_vehicles_on: the rows drawn (x, y, orientation, length, width, row index; batch_trains's
## colour slot carries the index), what each row is ([kind, texture, colour, square]: 0 a rectangle
## in its colour, 1 a picture, 2 a car's box; square: a picture of its own size, the spidertron's) and the model's lists they were made from.
var _veh_rows := PackedInt32Array()
var _veh_info: Array = []
var _veh_from: Array = [null, null, null]
## How many rows of each kind the last draw showed (tests): [rectangles, pictures, boxes].
var vehicles_drawn := [0, 0, 0]
## Robots, signals, stops and recipe icons, over the coverage areas.
var marks := Control.new()
## Every layer is drawn into this SubViewport, which renders only when a layer was drawn again or
## the view moved past shift_px (UPDATE_ONCE): the rest of the time the map's layers are one
## textured rectangle (`cached`, premultiplied alpha), not thousands of draw commands every frame.
var _vp := SubViewport.new()
var _root := Control.new()
var cached := TextureRect.new()
## How often each layer was drawn, and how often the SubViewport was asked to render (tests).
var drawn := {}
var renders := 0
## Each charted chunk's overlay rows split by layer ({"e", "t", "l", "w", "p": rows}), made when
## first needed and dropped when its chart comes again.
var _split := {}
## Each chunk's signature at its last chart (charted, pollution, a hash per layer's rows): a chart
## that comes again unchanged (the views ask for theirs every few seconds) redraws nothing.
var _sig := {}
const _SIG_LAYERS := [["shade"], ["shade"], ["electric"], ["turret"], ["logistic", "construction"], ["wires"], ["marks"]]
var _empty_hash := hash([])
var _coverage_sig := 0
var _near_sig := 0
var _near_at := Vector2.INF
## follow(): how far what is drawn may be moved before it is drawn again (shift_px: also how far
## past the view's edges everything is drawn), how often new data is drawn at most, and the state
## of the last drawing.
const SHIFT_PX := 24.0
const DATA_REDRAW_MSEC := 250
var shift_px := SHIFT_PX
var _dirty := {}  # layer -> true: its data changed since it was drawn
var _forced := false  # a setting or the surface changed: drawn at once, not after DATA_REDRAW_MSEC
var _drawn_msec := 0
var _drawn_size := Vector2.ZERO
var _shift_now := Vector2.ZERO
var _surface_redraw := false
var _nat: Object = null
var _nat_needs_sync := true
var _nat_cov_synced := false


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_vp.name = "LayersViewport"
	_vp.transparent_bg = true
	_vp.disable_3d = true
	_vp.gui_disable_input = true
	_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_vp.size = Vector2i(2, 2)
	add_child(_vp)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_vp.add_child(_root)
	for spec in [["construction", 0.16], ["logistic", 0.28], ["electric", 0.3], ["turret", 0.22]]:
		var group := CanvasGroup.new()
		group.self_modulate = Color(1, 1, 1, spec[1])
		_root.add_child(group)
		var canvas := Control.new()
		canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var kind: String = spec[0]
		canvas.draw.connect(func() -> void: _draw_areas(canvas, kind))
		group.add_child(canvas)
		_groups[kind] = [group, canvas]
		_canvas[kind] = canvas
	for spec in [["shade", shade, _draw_shade], ["territory", territory, _draw_territory], ["wires", wires, _draw_wires], ["artillery", artillery, _draw_artillery], ["trains", trains, _draw_trains], ["marks", marks, _draw_marks]]:
		var canvas: Control = spec[1]
		canvas.name = str(spec[0]).capitalize()
		canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
		canvas.draw.connect(spec[2])
		_root.add_child(canvas)
		_canvas[spec[0]] = canvas
	# The SubViewport's texture holds premultiplied colours (drawn over a transparent background).
	var premultiplied := CanvasItemMaterial.new()
	premultiplied.blend_mode = CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA
	cached.name = "Cached"
	cached.material = premultiplied
	cached.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cached.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	cached.stretch_mode = TextureRect.STRETCH_SCALE
	cached.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	cached.texture = _vp.get_texture()
	var terr_material := ShaderMaterial.new()
	terr_material.shader = TERRITORY_SHADER
	terr_material.set_shader_parameter("wash", TERRITORY_WASH)
	terr_material.set_shader_parameter("ground_stripe", over(TERRITORY_STRIPE, TERRITORY_WASH))
	terr_material.set_shader_parameter("border_dark", TERRITORY_DARK)
	terr_material.set_shader_parameter("border_stripe", over(TERRITORY, TERRITORY_DARK))
	terr_material.set_shader_parameter("border_line", TERRITORY)
	territory.material = terr_material
	add_child(cached)
	settings.changed.connect(_on_setting)
	if model != null:
		model.map_changed.connect(_on_chart)
		model.map_surfaces_changed.connect(_on_surface)
		model.tags_changed.connect(_check_reset)
		model.map_trains_changed.connect(_on_trains)
		model.territories_changed.connect(_on_territories)
		model.roboports_changed.connect(_on_roboports)


func _on_setting(key: String) -> void:
	if key.begins_with("map/"):
		dirty_all(true)


## Every layer is drawn again (forced: at once, not after DATA_REDRAW_MSEC).
func dirty_all(forced := false) -> void:
	for layer in LAYERS:
		_dirty[layer] = true
	_forced = _forced or forced


func _ensure_nat() -> bool:
	if _nat == null:
		if NativeLibrary.ensure() and ClassDB.class_exists(&"MapLayersNative"):
			_nat = ClassDB.instantiate(&"MapLayersNative")
	return _nat != null


func _sync_nat_all() -> void:
	if model == null or not _ensure_nat():
		return
	if _nat_needs_sync:
		_nat_needs_sync = false
		_nat.call("clear_overlays")
		var keys := {}
		for c in model.map_charts:
			keys[c] = true
		for c in model.map_kept:
			keys[c] = true
		for c in model.map_pollution:
			keys[c] = true
		for c in model.map_overlays:
			keys[c] = true
		for c: Vector2i in keys:
			_nat.call("set_chunk_chart", c, model.chart_known(c), int(model.map_pollution.get(c, 0)), model.map_overlays.get(c))
	if not _nat_cov_synced:
		_nat_cov_synced = true
		_nat.call("set_coverage", model.map_coverage, model.map_coverage_known, model.map_coverage_all, model.roboports_of(model.shown_surface()))


## A chart came: the layers whose rows in it changed are drawn again, if it is near the view.
func _on_chart(chunk: Vector2i) -> void:
	_split.erase(chunk)
	var half := size / 2.0 / maxf(scale_px, 0.001) + Vector2(160, 160) + _slack()
	var near_view := Rect2(centre - half, half * 2.0).intersects(Rect2(Vector2(chunk) * 32.0, Vector2(32, 32)))
	if _ensure_nat():
		if _nat_needs_sync:
			_sync_nat_all()
		var mask := int(_nat.call("set_chunk_chart", chunk, model.chart_known(chunk),
			int(model.map_pollution.get(chunk, 0)), model.map_overlays.get(chunk)))
		if artillery_held and (mask & 64) != 0:
			_dirty["artillery"] = true  # its ring reaches far past its chunk
		if not near_view:
			return
		if (mask & 1) != 0:
			_dirty["shade"] = true
		if (mask & 2) != 0:
			_dirty["electric"] = true
		if (mask & 4) != 0:
			_dirty["turret"] = true
		if (mask & 8) != 0:
			_dirty["logistic"] = true
			_dirty["construction"] = true
		if (mask & 16) != 0:
			_dirty["wires"] = true
		if (mask & 32) != 0:
			_dirty["marks"] = true
		return
	var rows := _parts(chunk)
	var sig := [model.map_charts.get(chunk) != null, int(model.map_pollution.get(chunk, 0)), hash(rows["e"]), hash(rows["t"]),
		hash(rows["l"]), hash(rows["w"]), hash(rows["p"]), hash(rows["a"])]
	var old: Array = _sig.get(chunk, [false, 0, _empty_hash, _empty_hash, _empty_hash, _empty_hash, _empty_hash, _empty_hash])
	_sig[chunk] = sig
	if artillery_held and sig[7] != old[7]:
		_dirty["artillery"] = true
	# Rows reach at most a construction area (120 tiles here) past their chunk.
	if not near_view:
		return
	for i in _SIG_LAYERS.size():
		if sig[i] != old[i]:
			for layer in _SIG_LAYERS[i]:
				_dirty[layer] = true


## The territories came or went: only their layer (the shade with --map-territory=old).
func _on_territories() -> void:
	_terr_ground = []
	_terr_key = []
	_dirty["territory"] = true  # (draws nothing with --map-territory=old)
	if not territory_shader:
		_dirty["shade"] = true


## Another surface: everything from scratch.
func _on_surface() -> void:
	_split.clear()
	_sig.clear()
	_veh_from = [null, null, null]
	_veh_rows = PackedInt32Array()
	_veh_info.clear()
	_terr_ground = []
	_terr_key = []
	_terr_mesh.clear_surfaces()
	_coverage_sig = 0
	_near_sig = 0
	_near_at = Vector2.INF
	if _nat != null:
		_nat.call("clear_overlays")
	_nat_needs_sync = true
	_nat_cov_synced = false
	_surface_redraw = true
	dirty_all(true)


## map_cache.gd's reset() empties the charts without a chart for each: start again then too.
func _check_reset() -> void:
	if model != null and (not _sig.is_empty() or (_nat != null and int(_nat.call("overlay_chunk_count")) > 0)) \
			and model.map_overlays.is_empty() and model.map_charts.is_empty() \
			and model.map_kept.is_empty():
		_on_surface()


## Trains come about once a second: only their layer, and the dimming if what radars see changed
## (it comes with them, `cov`).
func _on_trains() -> void:
	_dirty["trains"] = true
	var cov := int(_nat.call("coverage_sig", model.map_coverage, model.map_coverage_known, model.map_si)) if _ensure_nat() \
		else hash([model.map_coverage, model.map_coverage_known, model.map_si])
	if cov != _coverage_sig:
		_coverage_sig = cov
		_nat_cov_synced = false
		_dirty["shade"] = true


func _on_roboports() -> void:
	_nat_cov_synced = false
	for layer in ["logistic", "construction", "shade"]:
		_dirty[layer] = true


## The chunks round the character that count as seen changed (it walked): the dimming again.
func _check_near() -> void:
	if character_at == _near_at or model == null:
		return
	_near_at = character_at
	var sig := 0
	if model.map_si == 0 and model.map_coverage_known:
		var r := UiModel.COVERED_RADIUS + 16.0
		if _ensure_nat():
			sig = int(_nat.call("near_coverage_sig", character_at, r))
		else:
			var lo := Vector2i(((character_at - Vector2(r, r)) / 32.0).floor()) - Vector2i.ONE
			var hi := Vector2i(((character_at + Vector2(r, r)) / 32.0).floor()) + Vector2i.ONE
			var near := PackedInt32Array()
			for cy in range(lo.y, hi.y + 1):
				for cx in range(lo.x, hi.x + 1):
					if (Vector2(cx, cy) * 32.0 + Vector2(16, 16)).distance_to(character_at) <= r:
						near.append(cx)
						near.append(cy)
			sig = hash(near)
	if sig != _near_sig:
		_near_sig = sig
		_dirty["shade"] = true


## The minimap's (and the map view's) way of redrawing: while the view only moves a little, what is
## drawn moves with it instead of being drawn again (thousands of areas on a big base: 2 ms a frame
## while walking). It is all drawn again once it has moved shift_px, or the zoom or size changed; a
## layer whose data changed (everything: `changed`) is drawn again where it was drawn, at most every
## DATA_REDRAW_MSEC (a setting or a new surface at once). Everything is drawn shift_px past the
## edges, so moving shows no seam.
func follow(at: Vector2, scale: float, changed: bool) -> void:
	if _surface_redraw:
		_surface_redraw = false
		_drawn_msec = Time.get_ticks_msec()
		redraw(at, scale)
		return
	if changed:
		dirty_all()
	_check_reset()
	_check_near()
	var offset := (centre - at) * scale
	var now := Time.get_ticks_msec()
	if not is_equal_approx(scale, scale_px) or size != _drawn_size or offset.length() > shift_px:
		_drawn_msec = now
		redraw(at, scale)
		return
	if not _dirty.is_empty() and (_forced or now - _drawn_msec >= DATA_REDRAW_MSEC):
		_drawn_msec = now
		_draw_dirty()
	_shift(offset)


## How far what is drawn has been moved since it was drawn (screen pixels).
func shift_now() -> Vector2:
	return _shift_now


func _shift(offset: Vector2) -> void:
	var s := _screen_scale()
	# Whole screen pixels: the texture is drawn one to one, never between pixels (blurred).
	_shift_now = (offset * s).round() / s
	cached.position = _shift_now - Vector2(shift_px, shift_px)
	cached.size = Vector2(_vp.size) / s


## Redraws for a view now drawn around `at` (tiles) at `scale` screen pixels per tile.
func redraw(at: Vector2, scale: float) -> void:
	centre = at
	scale_px = scale
	_drawn_size = size
	_check_reset()
	_check_near()
	dirty_all()
	_draw_dirty()
	_shift(Vector2.ZERO)


## Draws the layers whose data changed again, into the SubViewport, which renders this frame (a
## SubViewport renders before the window that shows it: nothing lags a frame).
func _draw_dirty() -> void:
	var s := _screen_scale()
	var m := Vector2(shift_px, shift_px)
	var want := Vector2i(((size + m * 2.0) * s).ceil()).max(Vector2i(2, 2))
	if _vp.size != want:
		_vp.size = want
		dirty_all()
	_root.position = m * s
	_root.scale = Vector2(s, s)
	_root.size = size
	_root.texture_filter = _filter()
	for kind in _groups:
		(_groups[kind][0] as CanvasGroup).visible = _shown(kind)
	for layer in _dirty:
		var canvas: Control = _canvas[layer]
		canvas.size = size
		canvas.queue_redraw()
	_dirty.clear()
	_forced = false
	_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	renders += 1


## Screen pixels per GUI pixel here (the window's content scale after a live UI scale change): the
## SubViewport is sized in screen pixels, so its texture is drawn one to one.
func _screen_scale() -> float:
	if not is_inside_tree():
		return 1.0
	return maxf(get_screen_transform().get_scale().x, 0.01)


## The texture filter this node draws with (the views switch it with the zoom): the icons drawn
## inside the SubViewport take it too.
func _filter() -> CanvasItem.TextureFilter:
	var node: Node = self
	while node is CanvasItem:
		var f := (node as CanvasItem).texture_filter
		if f != CanvasItem.TEXTURE_FILTER_PARENT_NODE:
			return f
		node = node.get_parent()
	return CanvasItem.TEXTURE_FILTER_LINEAR


func _counted(layer: String) -> void:
	drawn[layer] = int(drawn.get(layer, 0)) + 1


func _shown(kind: String) -> bool:
	if minimap:
		return false
	match kind:
		"electric":
			return bool(settings.get_value("map/show_electric"))
		"logistic", "construction":
			return force_logistic or bool(settings.get_value("map/show_logistic"))
		"turret":
			return bool(settings.get_value("map/show_turrets"))
	return false


## How strongly a chunk with this much pollution is tinted.
static func pollution_alpha(amount: float) -> float:
	if amount <= 0.0:
		return 0.0
	return clampf(log(1.0 + amount) / log(1.0 + POLLUTION_FULL), 0.05, 1.0) * 0.6


## How far past the view's edges (tiles) everything is drawn, for follow() to move it.
func _slack() -> Vector2:
	return Vector2(shift_px, shift_px) / maxf(scale_px, 0.001)


func to_screen(t: Vector2) -> Vector2:
	return size / 2.0 + (t - centre) * scale_px


## A charted chunk's overlay rows by layer: "e" electric areas, "t" turrets, "l" roboports, "w"
## wires, "a" artillery turrets, "p" robots, signals, stops and recipe icons.
func _parts(chunk: Vector2i) -> Dictionary:
	var parts = _split.get(chunk)
	if parts != null:
		return parts
	var out := {"e": [], "t": [], "l": [], "w": [], "a": [], "p": []}
	var list = model.map_overlays.get(chunk) if model != null else null
	if list != null:
		for r in list:
			var k := str(r[0])
			if k == "e" or k == "t" or k == "l" or k == "a":
				(out[k] as Array).append(r)
			elif k == "w":
				if r.size() >= 5:
					(out["w"] as Array).append(r)
			else:
				(out["p"] as Array).append(r)
	_split[chunk] = out
	return out


## The overlay entries of one layer's kind ("e", "t", "l", "w", "p"; "" all of them) within the view
## and `margin` tiles around it. The chunks in view are looked up, not every charted chunk's list
## (3-4 ms a frame on a big base).
func _entries_of(kind: String, margin: float) -> Array:
	var out: Array = []
	if model == null:
		return out
	var half := size / 2.0 / scale_px + Vector2(margin, margin) + _slack()
	var view := Rect2(centre - half, half * 2.0)
	var overlays: Dictionary = model.map_overlays
	var lo := Vector2i((view.position / 32.0).floor()) - Vector2i.ONE
	var hi := Vector2i((view.end / 32.0).floor()) + Vector2i.ONE
	var chunks: Array = []
	if (hi.x - lo.x + 1) * (hi.y - lo.y + 1) <= overlays.size():
		for cy in range(lo.y, hi.y + 1):
			for cx in range(lo.x, hi.x + 1):
				var chunk := Vector2i(cx, cy)
				if overlays.has(chunk):
					chunks.append(chunk)
	else:  # zoomed far out over few charted chunks
		var area := Rect2(view.position / 32.0 - Vector2.ONE, view.size / 32.0 + Vector2(2, 2))
		for chunk in overlays:
			if area.has_point(Vector2(chunk)):
				chunks.append(chunk)
	for chunk in chunks:
		var parts := _parts(chunk)
		for k in (["e", "t", "l", "w", "p"] if kind == "" else [kind]):
			for r in parts[k]:
				if view.has_point(Vector2(r[1], r[2])):
					out.append(r)
	return out


## Every overlay entry within the view and `margin` tiles around it.
func _visible_entries(margin: float) -> Array:
	return _entries_of("", margin)


func _draw_areas(canvas: Control, kind: String) -> void:
	_counted(kind)
	if not _shown(kind):
		return
	if kind == "logistic" or kind == "construction":
		var colour := LOGISTIC if kind == "logistic" else CONSTRUCTION
		for square: Rect2 in roboport_squares(kind):
			canvas.draw_rect(square, colour)
		return
	var color := ELECTRIC if kind == "electric" else TURRET
	if model != null and _ensure_nat():
		_sync_nat_all()
		var half_v := size / 2.0 / scale_px + Vector2(60.0, 60.0) + _slack()
		if kind == "electric":
			var rects: PackedFloat32Array = _nat.call("query_electric_rects", centre, half_v, scale_px, size)
			for i in range(0, rects.size() - 3, 4):
				canvas.draw_rect(Rect2(rects[i], rects[i + 1], rects[i + 2], rects[i + 3]), color)
		else:
			var circles: PackedFloat32Array = _nat.call("query_turret_circles", centre, half_v, scale_px, size)
			for i in range(0, circles.size() - 2, 3):
				canvas.draw_circle(Vector2(circles[i], circles[i + 1]), circles[i + 2], color)
		return
	var want := "e" if kind == "electric" else "t"
	for r in _entries_of(want, 60.0):
		var p := to_screen(Vector2(r[1], r[2]))
		if kind == "electric":
			var half := float(r[3]) * scale_px
			canvas.draw_rect(Rect2(p - Vector2(half, half), Vector2(half, half) * 2.0), color)
		else:
			canvas.draw_circle(p, float(r[3]) * scale_px, color)


## The rings of the artillery turrets whose reach crosses the view, those of charts asked for so far. (A library
## without the query draws none.)
func _draw_artillery() -> void:
	_counted("artillery")
	rings_drawn = 0
	if not artillery_held or model == null:
		return
	var circles := PackedFloat32Array()
	if _ensure_nat():
		if not _nat.has_method("query_artillery_circles"):
			return
		_sync_nat_all()
		circles = _nat.call("query_artillery_circles", centre, size / 2.0 / scale_px + _slack(), scale_px, size)
	else:
		for chunk: Vector2i in model.map_overlays:
			for r: Array in _parts(chunk)["a"]:
				var at := to_screen(Vector2(r[1], r[2]))
				circles.append_array(PackedFloat32Array([at.x, at.y, float(r[3]) * scale_px]))
	for i in range(0, circles.size() - 2, 3):
		var radius := circles[i + 2]
		artillery.draw_arc(Vector2(circles[i], circles[i + 1]), radius, 0.0, TAU, clampi(int(sqrt(radius) * 4.0), 32, 512), ARTILLERY, ARTILLERY_PX)
		rings_drawn += 1


## The roboports' logistic or construction squares (`kind`) reaching into the view, on screen: every
## roboport of the shown surface from its whole list (`mrp`, H13: the network shows whole, not only
## where charts were loaded), and those in the charts' rows that the list doesn't have yet (built
## since it was read).
func roboport_squares(kind: String) -> Array[Rect2]:
	var out: Array[Rect2] = []
	if model == null:
		return out
	var k := 2 if kind == "logistic" else 3
	var half_view := size / 2.0 / scale_px + _slack()
	var si: int = model.shown_surface()
	var ports: PackedInt32Array = model.roboports_of(si)
	if _ensure_nat():
		_sync_nat_all()
		var rects: PackedFloat32Array = _nat.call("query_roboport_rects", ports, k, centre, half_view,
			scale_px, size, 60.0 if kind == "logistic" else 120.0)
		for i in range(0, rects.size() - 3, 4):
			out.append(Rect2(rects[i], rects[i + 1], rects[i + 2], rects[i + 3]))
		return out
	var view := Rect2(centre - half_view, half_view * 2.0)
	for i in range(0, ports.size() - 3, 4):
		var r := ports[i + k] / 256.0
		var square := Rect2(Vector2(ports[i], ports[i + 1]) / 256.0 - Vector2(r, r), Vector2(r, r) * 2.0)
		if view.intersects(square):
			out.append(Rect2(to_screen(square.position), square.size * scale_px))
	for row in _entries_of("l", 60.0 if kind == "logistic" else 120.0):
		if model.has_roboport_at(si, Vector2i(roundi(row[1] * 256.0), roundi(row[2] * 256.0))):
			continue
		var r := float(row[k + 1])
		out.append(Rect2(to_screen(Vector2(row[1], row[2]) - Vector2(r, r)), Vector2(r, r) * 2.0 * scale_px))
	return out


## Dims the charted chunks in view that no radar, roboport (or the character) sees now.
func _draw_unseen(c: Control) -> void:
	if model == null or not model.map_coverage_known:
		return
	var half := size / 2.0 / scale_px + _slack()
	var first := Vector2i((centre - half) / 32.0) - Vector2i.ONE
	var last := Vector2i((centre + half) / 32.0) + Vector2i.ONE
	if (last - first).x * (last - first).y > 40000:
		return  # zoomed out over a huge area: not worth the draw calls
	if _ensure_nat():
		_sync_nat_all()
		var runs: PackedInt32Array = _nat.call("compute_unseen_runs", first, last, character_at,
			model.map_si == 0, UiModel.COVERED_RADIUS + 16.0, territory_shader)
		unseen_runs = runs.size() / 3
		for i in range(0, runs.size() - 2, 3):
			c.draw_rect(Rect2(to_screen(Vector2(runs[i], runs[i + 1]) * 32.0), Vector2(32 * runs[i + 2], 32) * scale_px), UNSEEN)
		return
	if territory_shader:
		_draw_unseen_runs(c, first, last)
		return
	for cy in range(first.y, last.y + 1):
		for cx in range(first.x, last.x + 1):
			var chunk := Vector2i(cx, cy)
			if model.chart_known(chunk) and not model.chunk_covered(chunk, character_at):
				c.draw_rect(Rect2(to_screen(Vector2(chunk) * 32.0), Vector2(32, 32) * scale_px), UNSEEN)


## The unseen chunks from first to last (chunks) as one rectangle a run of them along a row: from the
## charted chunks when they are fewer than the view's (zoomed out over a small map), else the view's.
func _draw_unseen_runs(c: Control, first: Vector2i, last: Vector2i) -> void:
	var charts: Dictionary = model.map_charts.duplicate()
	charts.merge(model.map_kept)
	var unseen := {}
	if charts.size() < (last.x - first.x + 1) * (last.y - first.y + 1):
		for chunk: Vector2i in charts:
			if chunk.x >= first.x and chunk.x <= last.x and chunk.y >= first.y and chunk.y <= last.y \
					and model.chart_known(chunk) and not model.chunk_covered(chunk, character_at):
				unseen[chunk] = true
	else:
		for cy in range(first.y, last.y + 1):
			for cx in range(first.x, last.x + 1):
				var chunk := Vector2i(cx, cy)
				if model.chart_known(chunk) and not model.chunk_covered(chunk, character_at):
					unseen[chunk] = true
	unseen_runs = 0
	for chunk: Vector2i in unseen:
		if unseen.has(chunk - Vector2i(1, 0)):
			continue  # inside a run started further left
		var n := 1
		while unseen.has(chunk + Vector2i(n, 0)):
			n += 1
		c.draw_rect(Rect2(to_screen(Vector2(chunk) * 32.0), Vector2(32 * n, 32) * scale_px), UNSEEN)
		unseen_runs += 1


## Composites `top` over `bottom` (straight alpha), as drawing one and then the other blends.
static func over(top: Color, bottom: Color) -> Color:
	var a := top.a + bottom.a * (1.0 - top.a)
	if a <= 0.0:
		return Color(0, 0, 0, 0)
	var rgb := (Vector3(top.r, top.g, top.b) * top.a + Vector3(bottom.r, bottom.g, bottom.b) * bottom.a * (1.0 - top.a)) / a
	return Color(rgb.x, rgb.y, rgb.z, a)


## The territories' layer (--map-territory=new): their ground and borders as one mesh in tile
## coordinates under the view's transform, striped by map_territory.gdshader with the old path's
## colours, periods, widths and limits (past STRIPED_CHUNKS chunks in view the wash only, past
## STRIPED_EDGES edges or zoomed far out the border a plain line).
func _draw_territory() -> void:
	_counted("territory")
	territory_quads = Vector2i.ZERO
	if not territory_shader or model == null or model.territory_edges.is_empty() or not model.territories_shown():
		return
	var half := size / 2.0 / scale_px + _slack()
	var view := Rect2(centre - half, half * 2.0)
	var chunks: Dictionary = model.territory_chunks
	var chunks_xy := PackedInt32Array()
	if _ensure_nat():
		chunks_xy.resize(chunks.size() * 2)
		var ci := 0
		for chunk: Vector2i in chunks:
			chunks_xy[ci] = chunk.x
			chunks_xy[ci + 1] = chunk.y
			ci += 2
	var striped_ground := chunks.size() <= STRIPED_CHUNKS
	if not striped_ground:
		# The view's chunks bound those in it; count them only when that doesn't settle it.
		var lo := Vector2i((view.position / 32.0).floor())
		var hi := Vector2i((view.end / 32.0).floor())
		striped_ground = (hi.x - lo.x + 1) * (hi.y - lo.y + 1) <= STRIPED_CHUNKS
		if not striped_ground:
			if _nat != null:
				striped_ground = int(_nat.call("count_territory_chunks_in_view", chunks_xy, view)) <= STRIPED_CHUNKS
			else:
				var shown := 0
				for chunk: Vector2i in chunks:
					if view.intersects(Rect2(Vector2(chunk) * 32.0, Vector2(32, 32))):
						shown += 1
				striped_ground = shown <= STRIPED_CHUNKS
	var width := clampf(BORDER_PX * scale_px, BORDER_MIN_PX, BORDER_MAX_PX)
	var edges: PackedVector2Array = model.territory_edges
	var striped_border := 32.0 * scale_px >= width * 4.0
	if striped_border and edges.size() / 2 > STRIPED_EDGES:
		var half2 := size / 2.0 / scale_px + Vector2(32, 32) + _slack()
		var view2 := Rect2(centre - half2, half2 * 2.0)
		if _nat != null:
			striped_border = int(_nat.call("count_territory_edges_in_view", edges, view2)) <= STRIPED_EDGES
		else:
			var shown := 0
			for i in range(0, edges.size() - 1, 2):
				if view2.has_point(edges[i]) or view2.has_point(edges[i + 1]):
					shown += 1
			striped_border = shown <= STRIPED_EDGES
	# The border's band (striped: half its width each side, half past each end to close corners) or
	# line (half the line's width each side), in tiles.
	var band := width / 2.0 / scale_px if striped_border else maxf(1.5, 0.15 * scale_px) / 2.0 / scale_px
	_territory_mesh(band, striped_border, chunks_xy)
	territory_striped = [striped_ground, striped_border]
	var mat := territory.material as ShaderMaterial
	mat.set_shader_parameter("ground_period", stripe_period(scale_px))
	mat.set_shader_parameter("border_period", width * 2.0 / scale_px)
	mat.set_shader_parameter("ground_striped", striped_ground)
	territory.draw_mesh(_terr_mesh, null, Transform2D(Vector2(scale_px, 0), Vector2(0, scale_px), size / 2.0 - centre * scale_px))
	territory_quads = territory_quads_built


## The territories' mesh for a border band `band` tiles wide each side (striped: also past each
## end), built again only when that or the territories changed. One quad a chunk, then one an edge
## in the edges' order (overlapping bands blend in the old order). UV: x + y, kind.
func _territory_mesh(band: float, striped: bool, chunks_xy := PackedInt32Array()) -> void:
	var key := [band, striped, model.territory_chunks.size(), model.territory_edges.size()]
	if key == _terr_key:
		return
	_terr_key = key
	var chunks: Dictionary = model.territory_chunks
	var edges: PackedVector2Array = model.territory_edges
	if _ensure_nat():
		if chunks_xy.size() != chunks.size() * 2:
			chunks_xy.resize(chunks.size() * 2)
			var ci := 0
			for chunk: Vector2i in chunks:
				chunks_xy[ci] = chunk.x
				chunks_xy[ci + 1] = chunk.y
				ci += 2
		var arrays: Array = _nat.call("build_territory_mesh", chunks_xy, edges, band, striped)
		var ground := chunks.size()
		var quads := ground + edges.size() / 2
		_terr_mesh.clear_surfaces()
		if quads > 0:
			_terr_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh_builds += 1
		territory_quads_built = Vector2i(ground, quads - ground)
		return
	if _terr_ground.is_empty():
		var gv := PackedVector2Array()
		var gu := PackedVector2Array()
		gv.resize(chunks.size() * 4)
		gu.resize(chunks.size() * 4)
		var i := 0
		for chunk: Vector2i in chunks:
			var p := Vector2(chunk) * 32.0
			var corners := [p, p + Vector2(32, 0), p + Vector2(32, 32), p + Vector2(0, 32)]
			for q: Vector2 in corners:
				gv[i] = q
				gu[i] = Vector2(q.x + q.y, 0.0)
				i += 1
		_terr_ground = [gv, gu]
	var verts: PackedVector2Array = (_terr_ground[0] as PackedVector2Array).duplicate()
	var uvs: PackedVector2Array = (_terr_ground[1] as PackedVector2Array).duplicate()
	var ground := verts.size() / 4
	var kind := 1.0 if striped else 2.0
	var h := Vector2(band, band)
	for e in range(0, edges.size() - 1, 2):
		var a := edges[e]
		var b := edges[e + 1]
		var r: Rect2
		if striped:
			r = Rect2(a.min(b) - h, (b - a).abs() + h * 2.0)
		elif is_equal_approx(a.x, b.x):  # upright: the line's width across x
			r = Rect2(Vector2(a.x - band, minf(a.y, b.y)), Vector2(band * 2.0, absf(b.y - a.y)))
		else:
			r = Rect2(Vector2(minf(a.x, b.x), a.y - band), Vector2(absf(b.x - a.x), band * 2.0))
		for q: Vector2 in [r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)]:
			verts.append(q)
			uvs.append(Vector2(q.x + q.y, kind))
	var quads := verts.size() / 4
	var index := PackedInt32Array()
	index.resize(quads * 6)
	for q in quads:
		var v := q * 4
		index[q * 6] = v
		index[q * 6 + 1] = v + 1
		index[q * 6 + 2] = v + 2
		index[q * 6 + 3] = v
		index[q * 6 + 4] = v + 2
		index[q * 6 + 5] = v + 3
	var colors := PackedColorArray()
	colors.resize(verts.size())
	colors.fill(Color(1, 1, 1, 1))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = index
	_terr_mesh.clear_surfaces()
	if quads > 0:
		_terr_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh_builds += 1
	territory_quads_built = Vector2i(ground, quads - ground)


## The stripes' period in tiles at this zoom: whole tiles, doubling as the map zooms out, so they
## keep about the same width on screen without crawling while zooming.
static func stripe_period(scale: float) -> float:
	var period := 4.0
	while period * scale < STRIPE_PX * 2.0:
		period *= 2.0
	return period


## Demolisher territories' ground (G20): each chunk washed red with diagonal bands (x + y in a
## stripe's half of the period) that run on unbroken from chunk to chunk; the borders go over them.
func _draw_territories(c: Control) -> void:
	var half := size / 2.0 / scale_px + _slack()
	var view := Rect2(centre - half, half * 2.0)
	var shown: Array = []
	for chunk: Vector2i in model.territory_chunks:
		var area := Rect2(Vector2(chunk) * 32.0, Vector2(32, 32))
		if view.intersects(area):
			shown.append(area)
	var period := stripe_period(scale_px)
	var striped := shown.size() <= STRIPED_CHUNKS
	for area: Rect2 in shown:
		c.draw_rect(Rect2(to_screen(area.position), area.size * scale_px), TERRITORY_WASH)
		if not striped:
			continue
		var low := area.position.x + area.position.y
		var k := floorf(low / period) * period
		while k < low + 64.0:
			var band := stripe_band(area, k, k + period / 2.0)
			if band.size() >= 3:
				for i in band.size():
					band[i] = to_screen(band[i])
				c.draw_colored_polygon(band, TERRITORY_STRIPE)
			k += period


## I16: the territories' borders as warning tape: along each edge (chunk sides, so level or
## upright) a dark band with red stripes at a slant, the stripes placed by x + y in tiles so they
## run on unbroken round corners and from edge to edge. Zoomed far out (an edge only a few
## pixels long) or with very many edges in view, a plain red line.
func _draw_territory_border(c: Control, edges: PackedVector2Array, view: Rect2) -> void:
	var width := clampf(BORDER_PX * scale_px, BORDER_MIN_PX, BORDER_MAX_PX)
	var shown := PackedVector2Array()
	for i in range(0, edges.size() - 1, 2):
		if view.has_point(edges[i]) or view.has_point(edges[i + 1]):
			shown.append(edges[i])
			shown.append(edges[i + 1])
	var striped := shown.size() / 2 <= STRIPED_EDGES and 32.0 * scale_px >= width * 4.0
	if not striped:
		for i in range(0, shown.size() - 1, 2):
			c.draw_line(to_screen(shown[i]), to_screen(shown[i + 1]), TERRITORY, maxf(1.5, 0.15 * scale_px))
		return
	var half := width / 2.0 / scale_px  # tiles
	var period := width * 2.0 / scale_px
	for i in range(0, shown.size() - 1, 2):
		var a := shown[i]
		var b := shown[i + 1]
		# The band round the edge, in tiles, reaching half a band past each end to close corners.
		var band := Rect2(a.min(b) - Vector2(half, half), (b - a).abs() + Vector2(half, half) * 2.0)
		c.draw_rect(Rect2(to_screen(band.position), band.size * scale_px), TERRITORY_DARK)
		var low := band.position.x + band.position.y
		var high := band.end.x + band.end.y
		var k := floorf(low / period) * period
		while k < high:
			var stripe := stripe_band(band, k, k + period / 2.0)
			if stripe.size() >= 3:
				for j in stripe.size():
					stripe[j] = to_screen(stripe[j])
				c.draw_colored_polygon(stripe, TERRITORY)
			k += period


## The part of the square `area` (tiles) where a <= x + y <= b, as a polygon (empty if none).
static func stripe_band(area: Rect2, a: float, b: float) -> PackedVector2Array:
	var poly := PackedVector2Array([area.position, Vector2(area.end.x, area.position.y), area.end,
		Vector2(area.position.x, area.end.y)])
	poly = _clip(poly, a, 1.0)
	return _clip(poly, -b, -1.0)


## Keeps the side of `poly` where side * (x + y) >= limit (Sutherland-Hodgman, one edge).
static func _clip(poly: PackedVector2Array, limit: float, side: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	var n := poly.size()
	for i in n:
		var p := poly[i]
		var q := poly[(i + 1) % n]
		var dp := side * (p.x + p.y) - limit
		var dq := side * (q.x + q.y) - limit
		if dp >= 0.0:
			out.append(p)
		if (dp >= 0.0) != (dq >= 0.0):
			out.append(p.lerp(q, dp / (dp - dq)))
	return out


## The base game's minimap picture for an entity name, or null (none, or no install).
static func minimap_texture(name: String) -> Texture2D:
	var spec: Array = MINIMAP_PICTURES.get(name, [])
	if spec.is_empty():
		return null
	var file := str(spec[0])
	if not _minimap_textures.has(file):
		var texture: Texture2D = null
		var dir := ItemIcons.factorio_data_dir()
		if dir != "" and FileAccess.file_exists(dir.path_join(file)):
			var image := Image.load_from_file(dir.path_join(file))
			if image != null and not image.is_empty():
				image.convert(Image.FORMAT_RGBA8)
				texture = ImageTexture.create_from_image(image)
		_minimap_textures[file] = texture
	return _minimap_textures[file]


## map_vehicles_on: the rows to draw, made again only when the model's lists change.
func _vehicle_rows() -> void:
	if _veh_from[0] == model.map_trains and _veh_from[1] == model.map_train_protos and _veh_from[2] == model.map_vehicles:
		return
	_veh_from = [model.map_trains, model.map_train_protos, model.map_vehicles]
	_veh_rows = PackedInt32Array()
	_veh_info = []
	var names := {}
	var name_of := func(id: int) -> String:
		if not names.has(id):
			names[id] = str(model.entity_name.call(id)) if model.entity_name.is_valid() else ""
		return names[id]
	var cars: PackedInt32Array = model.map_trains
	var protos: PackedInt32Array = model.map_train_protos
	var with_protos := protos.size() * 6 == cars.size()
	var k := 0
	for i in range(0, cars.size() - 5, 6):
		var c := cars[i + 5]
		var texture: Texture2D = minimap_texture(name_of.call(protos[k])) if with_protos else null
		k += 1
		_veh_info.append([1 if texture != null else 0, texture, Color8((c >> 16) & 255, (c >> 8) & 255, c & 255), false])
		_veh_rows.append_array([cars[i], cars[i + 1], cars[i + 2], cars[i + 3], cars[i + 4], _veh_info.size() - 1])
	var vs: PackedInt32Array = model.map_vehicles
	for i in range(0, vs.size() - 5, 6):
		var name: String = name_of.call(vs[i + 5])
		var texture := minimap_texture(name)
		var length := vs[i + 3]
		var width := vs[i + 4]
		var tiles := float((MINIMAP_PICTURES.get(name, [null, 0.0]) as Array)[1])
		if texture != null and tiles > 0.0:
			length = roundi(tiles * 256.0)
			width = length
		_veh_info.append([1 if texture != null else 2, texture, VEHICLE_INNER, texture != null and tiles > 0.0])
		_veh_rows.append_array([vs[i], vs[i + 1], vs[i + 2], length, width, _veh_info.size() - 1])


## One vehicle row at screen `at`, turned `angle` (clockwise from up), `w` x `l` px.
func _draw_vehicle(info: Array, at: Vector2, angle: float, w: float, l: float) -> void:
	var kind := int(info[0])
	if bool(info[3]):
		w = maxf(w, SPIDER_MIN_PX)
		l = w
	trains.draw_set_transform(at, angle, Vector2.ONE)
	var r := Rect2(-w / 2.0, -l / 2.0, w, l)
	match kind:
		1:
			trains.draw_texture_rect(info[1], r, false)
		2:
			trains.draw_rect(r, VEHICLE_INNER)
			trains.draw_rect(r, VEHICLE_OUTER, false, 1.0)
		_:
			trains.draw_rect(r, info[2])
			trains.draw_rect(r, Color(0, 0, 0, 0.6), false, 1.0)
	vehicles_drawn[kind] += 1


## map_vehicles_on: every carriage and other vehicle the map sees, as Factorio 2.1's chart draws them.
func _draw_vehicles() -> void:
	_vehicle_rows()
	vehicles_drawn = [0, 0, 0]
	if _veh_rows.is_empty():
		return
	var half_view := size / 2.0 / scale_px + Vector2(8, 8) + _slack()
	if _ensure_nat():
		var batch: PackedFloat32Array = _nat.call("batch_trains", _veh_rows, centre, half_view, scale_px, size)
		for i in range(0, batch.size() - 7, 8):
			var index := (roundi(batch[i + 5] * 255.0) << 16) | (roundi(batch[i + 6] * 255.0) << 8) | roundi(batch[i + 7] * 255.0)
			if index < _veh_info.size():
				_draw_vehicle(_veh_info[index], Vector2(batch[i], batch[i + 1]), batch[i + 2], batch[i + 3], batch[i + 4])
	else:
		var view := Rect2(centre - half_view, half_view * 2.0)
		for i in range(0, _veh_rows.size() - 5, 6):
			var at := Vector2(_veh_rows[i], _veh_rows[i + 1]) / 256.0
			if not view.has_point(at):
				continue
			var length := maxf(_veh_rows[i + 3] / 256.0 * scale_px, 4.0)
			var width := maxf(_veh_rows[i + 4] / 256.0 * scale_px, 2.0)
			_draw_vehicle(_veh_info[_veh_rows[i + 5]], to_screen(at), _veh_rows[i + 2] / 1000.0 * TAU, width, length)
	trains.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


## Every carriage on charted ground as a rectangle in its map colour, turned the way it faces, as
## Factorio's map shows trains. At least a few pixels long, so a train far out still shows.
## (map_vehicles_on: _draw_vehicles.)
func _draw_trains() -> void:
	_counted("trains")
	if model == null:
		return
	if map_vehicles_on:
		_draw_vehicles()
		return
	if model.map_trains.is_empty():
		return
	var cars: PackedInt32Array = model.map_trains
	var half_view := size / 2.0 / scale_px + Vector2(8, 8) + _slack()
	if _ensure_nat():
		var batch: PackedFloat32Array = _nat.call("batch_trains", cars, centre, half_view, scale_px, size)
		for i in range(0, batch.size() - 7, 8):
			var w := batch[i + 3]
			var l := batch[i + 4]
			var colour := Color(batch[i + 5], batch[i + 6], batch[i + 7])
			trains.draw_set_transform(Vector2(batch[i], batch[i + 1]), batch[i + 2], Vector2.ONE)
			trains.draw_rect(Rect2(-w / 2.0, -l / 2.0, w, l), colour)
			trains.draw_rect(Rect2(-w / 2.0, -l / 2.0, w, l), Color(0, 0, 0, 0.6), false, 1.0)
		trains.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
		return
	var view := Rect2(centre - half_view, half_view * 2.0)
	for i in range(0, cars.size() - 5, 6):
		var at := Vector2(cars[i], cars[i + 1]) / 256.0
		if not view.has_point(at):
			continue
		var length := maxf(cars[i + 3] / 256.0 * scale_px, 4.0)
		var width := maxf(cars[i + 4] / 256.0 * scale_px, 2.0)
		var c := cars[i + 5]
		var colour := Color8((c >> 16) & 255, (c >> 8) & 255, c & 255)
		# Orientation 0 is north (screen up), turning clockwise.
		trains.draw_set_transform(to_screen(at), cars[i + 2] / 1000.0 * TAU, Vector2.ONE)
		trains.draw_rect(Rect2(-width / 2.0, -length / 2.0, width, length), colour)
		trains.draw_rect(Rect2(-width / 2.0, -length / 2.0, width, length), Color(0, 0, 0, 0.6), false, 1.0)
	trains.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


## Unseen chunks dimmed, pollution, demolisher territories and their borders.
func _draw_shade() -> void:
	_counted("shade")
	_draw_unseen(shade)
	if model != null and not minimap and bool(settings.get_value("map/show_pollution")) and not model.map_pollution.is_empty():
		var half := size / 2.0 / scale_px + Vector2(32, 32) + _slack()
		if _ensure_nat():
			_sync_nat_all()
			var prects: PackedFloat32Array = _nat.call("query_pollution_rects", centre, half, scale_px, size, POLLUTION_FULL)
			for i in range(0, prects.size() - 4, 5):
				shade.draw_rect(Rect2(prects[i], prects[i + 1], prects[i + 2], prects[i + 3]), Color(POLLUTION, prects[i + 4]))
		else:
			var view := Rect2(centre - half, half * 2.0)
			for chunk: Vector2i in model.map_pollution:
				var area := Rect2(Vector2(chunk) * 32.0, Vector2(32, 32))
				if view.intersects(area):
					var a := pollution_alpha(float(model.map_pollution[chunk]))
					shade.draw_rect(Rect2(to_screen(area.position), area.size * scale_px), Color(POLLUTION, a))
	if not territory_shader and model != null and not model.territory_edges.is_empty() and model.territories_shown():
		_draw_territories(shade)
		var half := size / 2.0 / scale_px + Vector2(32, 32) + _slack()
		var view := Rect2(centre - half, half * 2.0)
		_draw_territory_border(shade, model.territory_edges, view)


## Copper wires between poles, with the electric layer.
func _draw_wires() -> void:
	_counted("wires")
	if not minimap and bool(settings.get_value("map/show_electric")) and scale_px >= 0.5:
		if model != null and _ensure_nat():
			_sync_nat_all()
			var half_w := size / 2.0 / scale_px + Vector2(64.0, 64.0) + _slack()
			var pts: PackedVector2Array = _nat.call("query_wire_lines", centre, half_w, scale_px, size)
			var w := maxf(1.0, 0.12 * scale_px)
			for i in range(0, pts.size() - 1, 2):
				wires.draw_line(pts[i], pts[i + 1], WIRE, w, true)
			return
		# A wire's start can be far outside the view while it crosses it: a wide margin.
		for r in _entries_of("w", 64.0):
			wires.draw_line(to_screen(Vector2(r[1], r[2])), to_screen(Vector2(r[3], r[4])), WIRE, maxf(1.0, 0.12 * scale_px), true)


static func _signal_color_vals(state: int, chain: int) -> Color:
	if not signal_colors:
		return SIGNAL_COLORS[clampi(state, 0, 3)]
	if state == 2:
		return MAP_SIGNAL_YELLOW
	if state == 3:
		return MAP_SIGNAL_RED
	if chain == 2:
		return MAP_SIGNAL_BLUE
	if chain == 3:
		return MAP_SIGNAL_RED
	if chain == 1:
		return MAP_SIGNAL_GREEN
	return MAP_SIGNAL_GREEN if state == 0 else MAP_SIGNAL_RED


## A "g" entry's colour: ["g", x, y, signal_state, chain_signal_state?].
static func signal_color(r: Array) -> Color:
	var state := int(r[3]) if r.size() > 3 else 0
	var chain := int(r[4]) if r.size() > 4 else 0
	return _signal_color_vals(state, chain)


static func _stop_color_val(state: int) -> Color:
	if not stop_colors:
		return STOP_TEXT
	if state == 1:
		return STOP_TEXT_DISABLED
	if state == 2:
		return STOP_TEXT_FULL
	return STOP_TEXT


## An "s" entry's name colour: ["s", x, y, name, state?].
static func stop_text_color(r: Array) -> Color:
	var state := int(r[4]) if stop_colors and r.size() > 4 else 0
	return _stop_color_val(state)


## Robots, signals, stops and recipe icons.
func _draw_marks() -> void:
	_counted("marks")
	var robots := not minimap and bool(settings.get_value("map/show_robots"))
	var signals := not minimap and bool(settings.get_value("map/show_signals"))
	var stops := minimap or bool(settings.get_value("map/show_stops"))  # the minimap marks its stations always
	var recipes := not minimap and bool(settings.get_value("map/show_recipes"))
	if not (robots or signals or stops or recipes):
		return
	var font := Kit.font("semibold")
	var font_size := Kit.px(14)
	if model != null and _ensure_nat():
		_sync_nat_all()
		var mask := (1 if robots else 0) | (2 if signals else 0) | (4 if (recipes and scale_px >= 1.0) else 0) | (8 if stops else 0)
		var half_m := size / 2.0 / scale_px + Vector2(8.0, 8.0) + _slack()
		var mres: Array = _nat.call("query_marks", centre, half_m, scale_px, size, mask)
		var r_xy: PackedVector2Array = mres[0]
		if not r_xy.is_empty():
			var rr := maxf(1.5, 0.35 * scale_px)
			for p: Vector2 in r_xy:
				marks.draw_circle(p, rr, ROBOT)
		var g_xy: PackedVector2Array = mres[1]
		var g_st: PackedInt32Array = mres[2]
		if not g_xy.is_empty():
			var gr := maxf(2.0, 0.45 * scale_px)
			for i in g_xy.size():
				marks.draw_circle(g_xy[i], gr, _signal_color_vals(g_st[i * 2], g_st[i * 2 + 1]))
		var c_xy: PackedVector2Array = mres[3]
		var c_nm: PackedStringArray = mres[4]
		if not c_xy.is_empty():
			var side := clampf(2.2 * scale_px, 10.0, 48.0)
			var half_side := Vector2(side, side) / 2.0
			var sz_side := Vector2(side, side)
			for i in c_xy.size():
				marks.draw_texture_rect(Kit.item_icon(c_nm[i]), Rect2(c_xy[i] - half_side, sz_side), false)
		var s_xy: PackedVector2Array = mres[5]
		var s_nm: PackedStringArray = mres[6]
		var s_st: PackedInt32Array = mres[7]
		if not s_xy.is_empty():
			var outline := maxi(2, font_size / 5)
			for i in s_xy.size():
				var p: Vector2 = s_xy[i]
				marks.draw_rect(Rect2(p - Vector2(3, 3), Vector2(6, 6)), Color(0.95, 0.3, 0.25))
				var sname: String = s_nm[i]
				if show_text and font != null and sname != "":
					var at := p + Vector2(6, font_size * 0.35)
					RichText.draw(marks, font, at, sname, font_size, _stop_color_val(s_st[i]), outline)
		return
	for r in _entries_of("p", 8.0):
		var p := to_screen(Vector2(r[1], r[2]))
		match str(r[0]):
			"b":
				if robots:
					marks.draw_circle(p, maxf(1.5, 0.35 * scale_px), ROBOT)
			"g":
				if signals:
					marks.draw_circle(p, maxf(2.0, 0.45 * scale_px), signal_color(r))
			"c":
				if recipes and scale_px >= 1.0:
					var side := clampf(2.2 * scale_px, 10.0, 48.0)
					marks.draw_texture_rect(Kit.item_icon(str(r[3])), Rect2(p - Vector2(side, side) / 2.0, Vector2(side, side)), false)
			"s":
				if stops:
					marks.draw_rect(Rect2(p - Vector2(3, 3), Vector2(6, 6)), Color(0.95, 0.3, 0.25))
					if show_text and font != null and str(r[3]) != "":
						var at := p + Vector2(6, font_size * 0.35)
						# Names with icons ([item=...]) draw them, as Factorio's map does (G8).
						RichText.draw(marks, font, at, str(r[3]), font_size, stop_text_color(r), maxi(2, font_size / 5))


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		for n in [shade, territory, wires, artillery, trains, marks, _root, _vp, cached]:
			if is_instance_valid(n) and n is Node and (n as Node).get_parent() == null:
				(n as Node).free()
		for pair in _groups.values():
			if pair is Array:
				for n in pair:
					if is_instance_valid(n) and n is Node and (n as Node).get_parent() == null:
						(n as Node).free()
		for n in _canvas.values():
			if is_instance_valid(n) and n is Node and (n as Node).get_parent() == null:
				(n as Node).free()
