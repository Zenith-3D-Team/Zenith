extends Node3D
## Factorio's remote view outside radar coverage: nothing there is shown, only a dark fog, while
## what radars (or the character) see stays in full colour, and in Zenith what roboports' construction
## areas reach (H13: the UI model's list from `mrp`, asked for while the fog is on). While the remote
## view is on, the mod sends `cov` about once a second (each working radar's chunk and reveal
## distance, and the character's place); this keeps one texel a chunk of what is seen (and has its
## ground drawn already) round the view and draws the fog
## as a full-screen pass (shaders/remote_fog.gdshader) with a soft edge outside the border. Chunks
## the fog covers wholly (no seen neighbour) aren't drawn at all, which also saves their cost. The
## mod already leaves out movers it doesn't see; `seen()` lets the client hide any left over.
## In normal play the same quad instead uses chart confirmations, independently of loaded geometry.
## All unknown samples are opaque. Only explored ground fades into the mist.

const FOG_SHADER := preload("res://shaders/remote_fog.gdshader")
const TREETOP_SHADER := preload("res://shaders/mist_treetops.gdshader")
const GROVE_SIDE := 128
## No treetop stands farther than this many chunks from the camera (mist_treetops.gdshader: 0.48 of the widest ring's
## 128 x 14 tiles, 860), nor reaches farther than this many tiles, sideways or down, from its middle.
const GROVE_CHUNKS := 28
const GROVE_CROWN := 16.0
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
## --volumetrics-halfres=off: restores 8-octave ALU fbm in remote_fog.gdshader instead of tiled noise texture.
static var use_noise_tex := Switches.on("--volumetrics-halfres")
static var _noise_tex: ImageTexture
## "black" retains the previous ground mask, "old" disables normal fog and restores legacy radar sky.
static var old_uncharted_fog := Switches.value("--uncharted-fog") == "old"
static var black_uncharted_fog := Switches.value("--uncharted-fog") == "black"
static var smooth_uncharted_fog := Switches.value("--uncharted-fog") == "smooth"
static var projected_uncharted_fog := Switches.value("--uncharted-fog") == "projected"
static var muted_uncharted_fog := Switches.value("--uncharted-fog") == "muted"
static var short_uncharted_fog := Switches.value("--uncharted-fog") == "short"
static var plain_uncharted_fog := Switches.value("--uncharted-fog") == "plain"
const REVEAL_SECONDS := 0.65
## Chunks a side of the coverage texture (8192 tiles), centred near the view.
const SIZE := 256
## Re-centred when the view gets this many chunks from the texture's middle.
const RECENTRE := 64
## Seconds between passes over the world's chunks (new ones arrive while the view moves).
const CHUNK_PASS := 0.25

signal chunk_visibility_changed(c: Vector2i, drawn: bool)

## The world (world.gd), whose chunk nodes are hidden under the fog; null leaves them alone.
var world: Node3D = null
## The UI model (ui_model.gd), for the roboports' chunks (roboport_covers); null: radars only.
var model = null
## Distant horizon (distant_horizon.gd), whose charted map drives normal 3D uncharted fog (Q13).
var distant_horizon: Node = null

var _quad := MeshInstance3D.new()
var _material := ShaderMaterial.new()
var _groves: MultiMeshInstance3D
var _grove_material: ShaderMaterial
## Tiles from the camera's chunk to the nearest unexplored one, and the chart and the chunk it was worked out for.
var _unexplored_away := 0.0
var _unexplored_chart := -1
var _unexplored_from := Vector2i.ZERO
var _nauvis := true
var _image := Image.create(SIZE, SIZE, false, Image.FORMAT_R8)
var _texture: ImageTexture
var _origin := Vector2i.ZERO
## Keep the two most recent chart masks on the GPU. Cross-fade only on charted pixels, never
## between surfaces, different texture origins or the two kinds of fog.
var _previous: ImageTexture
var _can_blend := false
var _reveal := 1.0
var _horizon := Color(-1, -1, -1)
var expect_chart := false
## Seconds after the character enters a chunk at which the ground ahead of it is asked for, until its chart says it is
## explored. The bridge explores it as the character enters, so the first question mostly does; the last goes on.
const FRONTIER_WAITS: Array[float] = [0.1, 0.4, 1.0, 2.5, 10.0]
var _frontier_wait := 0.0
var _frontier_at := Vector2i(0x7fffffff, 0)  # the chunk they are counted from
var _frontier_asked := 0
## How many chunks round the character are explored (Bridge.reveal_radius).
var reveal_radius := 2
var exploration_revision := 0
var _chart_edits := {}  # Active surface confirmations between full chart snapshots.
var _arrival_chart := false
## Each working radar's square of chunks, from the latest `cov`.
var _radars: Array[Rect2i] = []
## The character's place and charting radius (tiles) when it is on the surface shown; radius < 0 none.
var _character := Vector2.ZERO
var _character_radius := -1.0
var _all := false
var _known := false
var _space := false
## The surface `cov` is about, and the roboports' version drawn.
var _si := 0
var _roboports_drawn := -1
var _active := false
## Last active fog pass mode: 0 off, 1 remote view (`cov`), 2 normal 3D uncharted fog.
var _mode := 0
var _clip_sky_sent := true
var _dirty := true
var _pass_timer := 0.0
## Seen chunks with their ground drawn at the last pass (a change redraws the texture).
var _drawn := -1
## Uncharted-fog tracking: last observed charted state from distant_horizon and loaded world chunks.
var _uncharted_drawn := -1
var _uncharted_sig := 0
var _dh_known := false
var _dh_rows_ref: Variant = null
var _dh_rows_n := -1
var _dh_charted_ref: Variant = null
var _dh_extra_n := -1
var _dh_charted_n := -1
## Chunk nodes hidden under the fog (coord -> node), shown again when it lifts.
var _hidden := {}
var _radars_packed := PackedInt32Array()
var _native: Variant = null


func _ensure_native() -> Variant:
	if _native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"EnvironmentNative"):
		_native = ClassDB.instantiate(&"EnvironmentNative")
	return _native


func _init() -> void:
	process_priority = 1000  # after main.gd's update() and whatever moves the camera, so a cut or a turn counts at once


func _ready() -> void:
	_texture = ImageTexture.create_from_image(_image.duplicate() as Image)
	_previous = ImageTexture.create_from_image(_image.duplicate() as Image)
	_material.shader = FOG_SHADER
	if not (plain_uncharted_fog or old_uncharted_fog or black_uncharted_fog or smooth_uncharted_fog or projected_uncharted_fog):
		_build_groves()
	_mist_param(&"previous_seen", _previous)
	_material.set_shader_parameter("wisps", not smooth_uncharted_fog)
	_material.set_shader_parameter("full_chunk_mist", not short_uncharted_fog)
	_mist_param(&"clear_crowns", not muted_uncharted_fog)
	_material.set_shader_parameter("canopy_mist", not (smooth_uncharted_fog or projected_uncharted_fog))
	if _noise_tex == null:
		_noise_tex = _build_noise_texture()
	if _noise_tex != null:
		_mist_param(&"noise_tex", _noise_tex)
	_material.set_shader_parameter("use_noise_tex", use_noise_tex)
	_mist_param(&"seen_texture", _texture)
	_mist_param(&"chart_size", float(SIZE))
	_clip_sky_sent = not old_uncharted_fog
	_material.set_shader_parameter("clip_sky", _clip_sky_sent)
	# After the see-through things (ghosts, smoke, item cards, effects: up to 2), so the fog covers
	# them too; before the cursor's build preview and players' name tags (10).
	_material.render_priority = 5
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	_quad.mesh = quad
	_quad.material_override = _material
	_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_quad.extra_cull_margin = 16384.0  # it covers the screen wherever it is
	_quad.name = "RemoteFog"
	_quad.visible = false
	add_child(_quad)


## One cached draw for three scales. The shader wraps instances around each camera,
## with stable world positions. No streamed objects, actual forest data or per-frame rebuild.
func _build_groves() -> void:
	_grove_material = ShaderMaterial.new()
	_grove_material.shader = TREETOP_SHADER
	_grove_material.render_priority = 6
	_grove_material.set_shader_parameter("grid_side", GROVE_SIDE)
	var trees := MultiMesh.new()
	trees.transform_format = MultiMesh.TRANSFORM_3D
	trees.mesh = QuadMesh.new()
	trees.instance_count = 3 * GROVE_SIDE * GROVE_SIDE
	_groves = MultiMeshInstance3D.new()
	_groves.name = "MistTreetops"
	_groves.multimesh = trees
	_groves.material_override = _grove_material
	_groves.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_groves.custom_aabb = AABB(Vector3.ONE * -16384.0, Vector3.ONE * 32768.0)
	_groves.visible = false
	add_child(_groves)


## The treetops only stand on unexplored ground: with none in reach of the view they aren't drawn at all (the card would
## place all 49,152 and throw each away). Worked out for the camera as this frame draws it, whichever way it looks.
func _process(_delta: float) -> void:
	if _groves == null or not exploring() or not _nauvis:
		return
	var near := _groves_in_reach()
	if near != _groves.visible and (near or _reveal >= 1.0):  # those on just explored ground fade out first
		_groves.visible = near


func _groves_in_reach() -> bool:
	var view := get_viewport()
	var cam := view.get_camera_3d()
	if cam == null or view.use_xr:
		return true
	var at := Vector2i(floori(cam.global_position.x / 32.0), floori(cam.global_position.z / 32.0))
	if exploration_revision != _unexplored_chart or at != _unexplored_from:
		_unexplored_chart = exploration_revision
		_unexplored_from = at
		_unexplored_away = _nearest_unexplored(at)
	if _unexplored_away < _view_reach(cam):
		return true
	# A train's view or an add-on's may look where this camera doesn't.
	return world != null and world.get("behind_cull") != null and world.behind_cull.other_view_open()


## Tiles from chunk `at` to the nearest unexplored one, INF with none within GROVE_CHUNKS. Only for a new chart or a new
## chunk. As in the shader, everything past the chart's texture is unexplored.
func _nearest_unexplored(at: Vector2i) -> float:
	var c := at - _origin
	var edge := mini(mini(c.x, c.y), mini(SIZE - 1 - c.x, SIZE - 1 - c.y)) + 1
	if edge < 1:
		return 0.0
	var best := INF if edge > GROVE_CHUNKS else (edge - 1) * 32.0
	var chart := _image.get_data()
	for y in range(maxi(c.y - GROVE_CHUNKS, 0), mini(c.y + GROVE_CHUNKS, SIZE - 1) + 1):
		var away_y := maxi(absi(y - c.y) - 1, 0) * 32.0
		if away_y >= best:
			continue
		var row := y * SIZE
		var left := maxi(c.x - GROVE_CHUNKS, 0)
		var west := chart.slice(row + left, row + c.x + 1).rfind(0)
		var east := chart.slice(row + c.x, row + mini(c.x + GROVE_CHUNKS, SIZE - 1) + 1).find(0)
		if west >= 0:
			best = minf(best, Vector2(maxi(c.x - left - west - 1, 0) * 32.0, away_y).length())
		if east >= 0:
			best = minf(best, Vector2(maxi(east - 1, 0) * 32.0, away_y).length())
	return best


## How far from the camera (tiles, on the map) a treetop can stand and still show, whichever way the camera turns: where
## the picture's corners meet the ground, INF when one looks over the horizon.
static func _view_reach(cam: Camera3D) -> float:
	var size := cam.get_viewport().get_visible_rect().size
	var eye := Vector2(cam.global_position.x, cam.global_position.z)
	var reach := 0.0
	for corner: Vector2 in [Vector2.ZERO, Vector2(size.x, 0.0), Vector2(0.0, size.y), size]:
		var from := cam.project_ray_origin(corner)
		var ray := cam.project_ray_normal(corner)
		if ray.y > -0.01 or from.y < -GROVE_CROWN:
			return INF
		var hit := from + ray * ((from.y + GROVE_CROWN) / -ray.y)
		reach = maxf(reach, maxf(eye.distance_to(Vector2(from.x, from.z)), eye.distance_to(Vector2(hit.x, hit.z))))
	return reach + GROVE_CROWN


func _mist_param(key: StringName, value: Variant) -> void:
	_material.set_shader_parameter(key, value)
	if _grove_material != null:
		_grove_material.set_shader_parameter(key, value)


static func _build_noise_texture() -> ImageTexture:
	var noise := FastNoiseLite.new()
	noise.noise_type = FastNoiseLite.TYPE_VALUE
	noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	noise.fractal_octaves = 4
	noise.frequency = 0.03125  # 8 cycles across 256 px
	noise.seed = 23
	var img: Image = noise.get_seamless_image(256, 256, false, false, 0.25)
	if img != null and not img.is_empty():
		img.generate_mipmaps()
		return ImageTexture.create_from_image(img)
	return null


## `cov` from the mod.
func handle(msg: Dictionary) -> void:
	_radars.clear()
	var l: Variant = msg.get("l")
	var cov: Array = l if l is Array else []
	_radars_packed.resize(0)
	for i in range(0, cov.size() - 2, 3):
		var d := int(cov[i + 2])
		var rx := int(cov[i]) - d
		var ry := int(cov[i + 1]) - d
		var rw := 2 * d + 1
		_radars.append(Rect2i(rx, ry, rw, rw))
		_radars_packed.append(rx)
		_radars_packed.append(ry)
		_radars_packed.append(rw)
		_radars_packed.append(rw)
	_all = int(msg.get("all", 0)) == 1
	_si = int(msg.get("si", 0))
	if msg.has("cr"):
		_character = Vector2(int(msg.get("x", 0)), int(msg.get("y", 0))) / 256.0
		_character_radius = float(msg.get("cr"))
	else:
		_character_radius = -1.0
	_known = true
	_dirty = true


## Another surface (main.gd _on_surface): drop the old surface's coverage until a fresh `cov` comes.
func reset(arrival: Dictionary = {}) -> void:
	_nauvis = not arrival.has("pf") and str(arrival.get("planet", arrival.get("surface", "nauvis"))) == "nauvis"
	if _groves != null:
		_groves.visible = false
	_known = false
	_all = false
	_si = 0
	_radars.clear()
	_radars_packed.resize(0)
	_character_radius = -1.0
	_mode = 0
	_can_blend = false
	expect_chart = false
	_frontier_at = Vector2i(0x7fffffff, 0)
	_chart_edits.clear()
	_arrival_chart = _seed_arrival_chart(arrival)
	exploration_revision += 1
	_dirty = true
	_drawn = -1
	_uncharted_drawn = -1
	_uncharted_sig = 0
	_dh_known = false
	_dh_rows_ref = null
	_dh_rows_n = -1
	_dh_charted_ref = null
	_dh_extra_n = -1
	_dh_charted_n = -1
	_quad.visible = false
	_show_chunks()


## Only the bridge's verified neighborhood can seed the first frame. This is
## provisional, so it never marks a full map complete or cancels lodm retries.
func _seed_arrival_chart(msg: Dictionary) -> bool:
	if world == null or old_uncharted_fog or black_uncharted_fog or not msg.has("fog"):
		return false
	if msg.has("pf") or msg.has("view") or Switches.value("--uncharted-fog") == "uncached":
		return false
	for key in ["si", "x", "y"]:
		var field: Variant = msg.get(key)
		if not (field is int or field is float) or not is_finite(float(field)) or float(field) != floorf(float(field)):
			return false
	if int(msg["si"]) != world.surface_index:
		return false
	var runs: Variant = msg["fog"]
	if not (runs is Array) or runs.is_empty() or runs.size() > 496 * 3 or runs.size() % 3 != 0:
		return false
	var cx := floori(float(msg.get("x", 0)) / 8192.0)
	var cy := floori(float(msg.get("y", 0)) / 8192.0)
	var prev_y := cy - 16
	var end_x := 0
	var chunks := {}
	for i in range(0, runs.size(), 3):
		for j in range(i, i + 3):
			var v: Variant = runs[j]
			if not (v is int or v is float) or not is_finite(float(v)) or absf(float(v)) > 65536.0 or float(v) != floorf(float(v)):
				return false
		var y := int(runs[i])
		var x := int(runs[i + 1])
		var count := int(runs[i + 2])
		if y < prev_y or (y == prev_y and x < end_x) or absi(y - cy) > 15:
			return false
		if x < cx - 15 or count < 1 or x + count > cx + 16:
			return false
		prev_y = y
		end_x = x + count
		for col in range(x, end_x):
			chunks[Vector2i(col, y)] = true
	_chart_edits = chunks
	return true


## Every frame: whether the remote view is on, where it looks (tiles), and whether on a space platform.
## Leaving remote view forgets its coverage, so the next remote view waits for a fresh `cov`.
func update(on: bool, at: Vector2, space := false) -> void:
	_space = space
	if not on and _active:
		_known = false
		_radars.clear()
		_radars_packed.resize(0)
	_active = on
	var clip := not old_uncharted_fog
	if clip != _clip_sky_sent:
		_clip_sky_sent = clip
		_material.set_shader_parameter("clip_sky", clip)
	var want_mode := 0
	if hiding():
		want_mode = 1
	elif _uncharted_active():
		want_mode = 2
	if want_mode != _mode:
		_mode = want_mode
		_can_blend = false
		_material.set_shader_parameter("exploration", exploring())
		if _groves != null:
			_groves.visible = exploring() and _nauvis
		_dirty = true
		_drawn = -1
		_uncharted_drawn = -1
		_uncharted_sig = 0
		_pass_timer = CHUNK_PASS
		if _mode != 1:
			_show_chunks()
	_quad.visible = _mode != 0
	if _mode == 0:
		_show_chunks()
		return
	var chunk := Vector2i(floori(at.x / 32.0), floori(at.y / 32.0))
	var middle := _origin + Vector2i(SIZE / 2, SIZE / 2)
	if absi(chunk.x - middle.x) > RECENTRE or absi(chunk.y - middle.y) > RECENTRE:
		_origin = chunk - Vector2i(SIZE / 2, SIZE / 2)
		# Both passes generate positions on the GPU. Keep their culling bounds near the view.
		position = Vector3(chunk.x * 32.0, 0.0, chunk.y * 32.0)
		_can_blend = false
		_dirty = true
	if _mode == 1:
		if model != null:
			model.ask_roboports(_si)
			if model.roboports_version != _roboports_drawn:
				_roboports_drawn = model.roboports_version
				_dirty = true
		_pass_timer += get_process_delta_time()
		if _dirty:
			_dirty = false
			_redraw()
			_pass_timer = CHUNK_PASS
		if _pass_timer >= CHUNK_PASS:
			_pass_timer = 0.0
			_hide_chunks()
		return
	if _charted_changed():
		_dirty = true
	var dt := get_process_delta_time()
	if black_uncharted_fog:
		_pass_timer += dt
		if _pass_timer >= CHUNK_PASS:
			_pass_timer = 0.0
			if _world_ground_changed():
				_dirty = true
	elif _reveal < 1.0:
		_reveal = minf(1.0, _reveal + dt / REVEAL_SECONDS)
		_mist_param(&"reveal", _reveal)
	if _dirty:
		_dirty = false
		_redraw_uncharted()


func set_horizon(color: Color) -> void:
	if color != _horizon:
		_horizon = color
		_mist_param(&"horizon", color)


## Minimap responses are incremental. A null chart means unexplored even when its chunk is loaded.
func chart_changed(c: Vector2i) -> void:
	if old_uncharted_fog or black_uncharted_fog or model == null or world == null or distant_horizon == null:
		return
	if model.shown_surface() != world.surface_index:
		return
	var known: bool = model.map_chart_same or model.map_chart_preserved or model.map_charts.get(c) != null
	var snapshot: bool = distant_horizon.is_charted(c)
	if known == bool(_chart_edits.get(c, snapshot)):
		return
	if known == snapshot:
		_chart_edits.erase(c)
	else:
		_chart_edits[c] = known
	if exploring() and Rect2i(_origin, Vector2i(SIZE, SIZE)).has_point(c):
		_dirty = true


## Asks for the coarsest chart of what the character's last step explored: the minimap asks for unexplored ground only
## every few seconds, and the mist would come close meanwhile. These are ordinary chart replies, never a local reveal
## radius (with several teams less may be explored than asked for).
func refresh_frontier(at: Vector2, delta: float) -> void:
	if not exploring() or _active or not at.is_finite() or model == null or world == null:
		return
	var center := Vector2i((at / 32.0).floor())
	if center != _frontier_at:
		_frontier_at = center
		_frontier_asked = 0
		_frontier_wait = FRONTIER_WAITS[0]
	_frontier_wait -= delta
	if _frontier_wait > 0.0 or model.shown_surface() != world.surface_index:
		return
	_frontier_asked = mini(_frontier_asked + 1, FRONTIER_WAITS.size() - 1)
	_frontier_wait = FRONTIER_WAITS[_frontier_asked]
	var lo := Vector2i(0x7fffffff, 0x7fffffff)
	var hi := -lo
	for z in range(center.y - reveal_radius, center.y + reveal_radius + 1):
		for x in range(center.x - reveal_radius, center.x + reveal_radius + 1):
			if not seen(Vector2(x, z) * 32.0):
				lo = lo.min(Vector2i(x, z))
				hi = hi.max(Vector2i(x, z))
	if lo.x <= hi.x:
		model.request_map(lo, hi, 32)


## True while the remote view greys out and hides what no radar sees.
func hiding() -> bool:
	return _active and _known and not _all and not _space


## A capable bridge starts covered while the chart is in flight. Do not flash a loaded map.
func _uncharted_active() -> bool:
	if (_active and (_known or black_uncharted_fog)) or _space or old_uncharted_fog or distant_horizon == null:
		return false
	return bool(distant_horizon.get("_charted_known")) or (not black_uncharted_fog and expect_chart)


## The world starts covered only when the bridge will send its chart: one from before 0.3.0 has none (no `lod` in its
## welcome), and the mist would never lift.
func await_chart(bridge: Object) -> void:
	expect_chart = bool(bridge.get("world_ready")) and bool(bridge.get("lod_supported"))


func exploring() -> bool:
	return _mode == 2 and not black_uncharted_fog


## The very same texel as the shader, including floor towards negative infinity.
func seen(pos: Vector2) -> bool:
	if exploring():
		var p := Vector2i(floori(pos.x / 32.0), floori(pos.y / 32.0)) - _origin
		return p.x >= 0 and p.y >= 0 and p.x < SIZE and p.y < SIZE and _image.get_pixelv(p).r > 0.5
	if not hiding():
		return true
	return _chunk_seen(Vector2i(floori(pos.x / 32.0), floori(pos.y / 32.0)))


func _chunk_seen(chunk: Vector2i) -> bool:
	var robo_ok: bool = model != null and bool(model.roboport_covers(_si, chunk))
	var nat: Variant = _ensure_native()
	return bool(nat.fog_chunk_seen(chunk, _character, _character_radius, _radars_packed, robo_ok))


## Whether this chunk or one of its eight neighbours is seen: the fog's soft edge lies over those,
## so they stay drawn.
func _near_seen(chunk: Vector2i) -> bool:
	for dx in range(-1, 2):
		for dy in range(-1, 2):
			if _chunk_seen(chunk + Vector2i(dx, dy)):
				return true
	return false


## Whether the world has drawn this chunk's ground. A seen chunk that hasn't arrived yet (the remote
## view just jumped far from the character) stays under the fog until it has, instead of showing
## the bare background there; the fog then lifts off it.
func _ground_drawn(chunk: Vector2i) -> bool:
	if world == null:
		return true
	var chunks: Dictionary = world.get("chunks")
	var cv: Variant = chunks.get(chunk)
	return cv != null and cv.has_ground()


func _hide_chunks() -> void:
	if world == null:
		return
	var chunks: Dictionary = world.get("chunks")
	var n := chunks.size()
	var coords := PackedInt32Array()
	var coords_v: Array[Vector2i] = []
	var nodes: Array[Node3D] = []
	var has_ground := PackedByteArray()
	var robo_near := PackedByteArray()
	coords.resize(n * 2)
	coords_v.resize(n)
	nodes.resize(n)
	has_ground.resize(n)
	robo_near.resize(n)
	var idx := 0
	var has_model := model != null
	for c: Vector2i in chunks:
		var cv: Node3D = chunks[c]
		coords[idx * 2] = c.x
		coords[idx * 2 + 1] = c.y
		coords_v[idx] = c
		nodes[idx] = cv
		has_ground[idx] = 1 if cv.has_ground() else 0
		var rflags := 0
		if has_model:
			if model.roboport_covers(_si, c):
				rflags |= 3
			else:
				for dx in range(-1, 2):
					for dy in range(-1, 2):
						if (dx != 0 or dy != 0) and model.roboport_covers(_si, c + Vector2i(dx, dy)):
							rflags |= 2
							break
					if (rflags & 2) != 0:
						break
		robo_near[idx] = rflags
		idx += 1
	var nat: Variant = _ensure_native()
	var res: Dictionary = nat.fog_eval_chunks(coords, has_ground, robo_near, _character, _character_radius, _radars_packed)
	var drawn: int = int(res["drawn"])
	var hide_flags: PackedByteArray = res["hide_flags"]
	for i in n:
		var c: Vector2i = coords_v[i]
		var cv: Node3D = nodes[i]
		var hide := hide_flags[i] != 0
		if hide and cv.visible:
			cv.visible = false
			_hidden[c] = cv
			chunk_visibility_changed.emit(c, false)
		elif not hide and _hidden.has(c):
			cv.visible = true
			_hidden.erase(c)
			if world.has_method("chunk_shown"):
				world.chunk_shown(c)  # its levels of detail, kept while hidden
			chunk_visibility_changed.emit(c, true)
	for c in _hidden.keys():
		if not is_instance_valid(_hidden[c]) or chunks.get(c) != _hidden[c]:
			_hidden.erase(c)
	if drawn != _drawn:
		_drawn = drawn
		_dirty = true  # ground arrived (or went): the fog's texture again next frame


func _show_chunks() -> void:
	for c in _hidden:
		var cv: Variant = _hidden[c]
		if is_instance_valid(cv):
			cv.visible = true
			if world != null and world.has_method("chunk_shown"):
				world.chunk_shown(c)
			chunk_visibility_changed.emit(c, true)
	_hidden.clear()


## How many of the world's chunk nodes the fog hides now.
func hidden_chunks() -> int:
	return _hidden.size()


## Uploads a copy of the mask: with the renderer on its own thread the upload happens there later,
## and the next redraw writes into _image meanwhile (map_cache.gd's flush()).
func _redraw() -> void:
	var nat: Variant = _ensure_native()
	var mask: PackedByteArray
	if world != null:
		# Only chunks the world holds can have ground drawn: mark those seen with it.
		var chunks: Dictionary = world.get("chunks")
		var n := chunks.size()
		var coords := PackedInt32Array()
		var has_ground := PackedByteArray()
		var robo_ok := PackedByteArray()
		coords.resize(n * 2)
		has_ground.resize(n)
		robo_ok.resize(n)
		var idx := 0
		var has_model := model != null
		for c: Vector2i in chunks:
			var cv: Node3D = chunks[c]
			coords[idx * 2] = c.x
			coords[idx * 2 + 1] = c.y
			has_ground[idx] = 1 if cv.has_ground() else 0
			robo_ok[idx] = 1 if (has_model and model.roboport_covers(_si, c)) else 0
			idx += 1
		mask = nat.fog_build_mask_from_chunks(coords, has_ground, robo_ok, _origin, SIZE, _character, _character_radius, _radars_packed)
	else:
		var robo_chunks := PackedInt32Array()
		if model != null:
			var ports: PackedInt32Array = model.roboports_of(_si)
			for i in range(0, ports.size() - 3, 4):
				var c := Vector2i(floori(ports[i] / 8192.0), floori(ports[i + 1] / 8192.0))
				var reach := ceili(ports[i + 3] / 8192.0) + 1
				for x in range(c.x - reach, c.x + reach + 1):
					for y in range(c.y - reach, c.y + reach + 1):
						var cc := Vector2i(x, y)
						if model.roboport_covers(_si, cc):
							robo_chunks.append(cc.x)
							robo_chunks.append(cc.y)
		mask = nat.fog_build_mask_fallback(_origin, SIZE, _character, _character_radius, _radars_packed, robo_chunks)
	_image.set_data(SIZE, SIZE, false, Image.FORMAT_R8, mask)
	_texture.update(_image.duplicate() as Image)
	_mist_param(&"origin_chunk", Vector2(_origin))


func _charted_changed() -> bool:
	if distant_horizon == null:
		return _dh_known
	var known := bool(distant_horizon.get("_charted_known"))
	var rows: Variant = distant_horizon.get("_charted_rows")
	var charted: Variant = distant_horizon.get("_charted")
	var extra: Variant = distant_horizon.get("_charted_extra")
	var rows_n := (rows as Dictionary).size() if rows is Dictionary else 0
	var extra_n := (extra as Dictionary).size() if extra is Dictionary else 0
	var charted_n := (charted as Dictionary).size() if charted is Dictionary else 0
	if known != _dh_known or not is_same(rows, _dh_rows_ref) or rows_n != _dh_rows_n \
			or not is_same(charted, _dh_charted_ref) or extra_n != _dh_extra_n or charted_n != _dh_charted_n:
		# The next complete map supersedes interim minimap confirmations, including revocations.
		var replaced := not is_same(rows, _dh_rows_ref) or not is_same(charted, _dh_charted_ref)
		if known and (_arrival_chart or (_dh_known and replaced)):
			_chart_edits.clear()
			_arrival_chart = false
		_dh_known = known
		_dh_rows_ref = rows
		_dh_rows_n = rows_n
		_dh_charted_ref = charted
		_dh_extra_n = extra_n
		_dh_charted_n = charted_n
		return true
	return false


func _world_ground_changed() -> bool:
	if world == null:
		return false
	var chunks: Dictionary = world.get("chunks")
	var drawn := 0
	var sig := 0
	for c: Vector2i in chunks:
		var cv: Variant = chunks[c]
		if cv != null and cv.has_ground():
			drawn += 1
			sig ^= (c.x * 73856093) ^ (c.y * 19349663)
	if drawn != _uncharted_drawn or sig != _uncharted_sig:
		_uncharted_drawn = drawn
		_uncharted_sig = sig
		return true
	return false


## Streamed ground is not permission to see a chunk. Only the legacy black pass unions it in.
func _redraw_uncharted() -> void:
	_image.fill(Color.BLACK)
	var bounds := Rect2i(Vector2i.ZERO, Vector2i(SIZE, SIZE))
	if distant_horizon != null and bool(distant_horizon.get("_charted_known")):
		var map_old := bool(distant_horizon.get("map_old"))
		var rows_v: Variant = distant_horizon.get("_charted_rows")
		var charted_v: Variant = distant_horizon.get("_charted")
		var extra_v: Variant = distant_horizon.get("_charted_extra")
		if not map_old and rows_v is Dictionary:
			var rows := rows_v as Dictionary
			for ly in SIZE:
				var runs_v: Variant = rows.get(_origin.y + ly)
				if not (runs_v is PackedInt32Array):
					continue
				var runs := runs_v as PackedInt32Array
				for i in range(0, runs.size() - 1, 2):
					var x0 := maxi(runs[i] - _origin.x, 0)
					var x1 := mini(runs[i + 1] - _origin.x, SIZE)
					if x1 > x0:
						_image.fill_rect(Rect2i(x0, ly, x1 - x0, 1), Color.WHITE)
			if extra_v is Dictionary:
				for c_v: Variant in (extra_v as Dictionary):
					if c_v is Vector2i:
						var local := (c_v as Vector2i) - _origin
						if bounds.has_point(local):
							_image.set_pixelv(local, Color.WHITE)
		elif charted_v is Dictionary:
			for c_v: Variant in (charted_v as Dictionary):
				if c_v is Vector2i:
					var local := (c_v as Vector2i) - _origin
					if bounds.has_point(local):
						_image.set_pixelv(local, Color.WHITE)
		elif distant_horizon.has_method("is_charted"):
			for ly in SIZE:
				for lx in SIZE:
					if bool(distant_horizon.is_charted(_origin + Vector2i(lx, ly))):
						_image.set_pixel(lx, ly, Color.WHITE)
	if black_uncharted_fog and world != null:
		var chunks: Dictionary = world.get("chunks")
		for c: Vector2i in chunks:
			var local := c - _origin
			if bounds.has_point(local) and _ground_drawn(c):
				_image.set_pixelv(local, Color.WHITE)
	if exploring():
		for c: Vector2i in _chart_edits:
			var local := c - _origin
			if bounds.has_point(local):
				_image.set_pixelv(local, Color.WHITE if _chart_edits[c] else Color.BLACK)
		if _can_blend and _reveal >= 1.0:
			var swap := _previous
			_previous = _texture
			_texture = swap
			_mist_param(&"previous_seen", _previous)
			_mist_param(&"seen_texture", _texture)
			_reveal = 0.0
		elif not _can_blend:
			_reveal = 1.0
		_mist_param(&"reveal", _reveal)
		_can_blend = true
		exploration_revision += 1
	_texture.update(_image.duplicate() as Image)
	_mist_param(&"origin_chunk", Vector2(_origin))
