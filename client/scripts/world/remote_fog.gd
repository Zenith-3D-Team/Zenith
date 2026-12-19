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
## Off (and free) outside the remote view.

const FOG_SHADER := preload("res://shaders/remote_fog.gdshader")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
## --volumetrics-halfres=off: restores 8-octave ALU fbm in remote_fog.gdshader instead of tiled noise texture.
static var use_noise_tex := Switches.on("--volumetrics-halfres")
static var _noise_tex: ImageTexture
## --uncharted-fog=old: disable ground-only black fog for undiscovered terrain in normal 3D view
## and disable sky clipping in remote view (Q13).
static var old_uncharted_fog := Switches.value("--uncharted-fog") == "old"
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
var _image := Image.create(SIZE, SIZE, false, Image.FORMAT_R8)
var _texture: ImageTexture
var _origin := Vector2i.ZERO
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


func _ready() -> void:
	_texture = ImageTexture.create_from_image(_image.duplicate() as Image)
	_material.shader = FOG_SHADER
	if _noise_tex == null:
		_noise_tex = _build_noise_texture()
	if _noise_tex != null:
		_material.set_shader_parameter("noise_tex", _noise_tex)
	_material.set_shader_parameter("use_noise_tex", use_noise_tex)
	_material.set_shader_parameter("seen_texture", _texture)
	_material.set_shader_parameter("size", float(SIZE))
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
func reset() -> void:
	_known = false
	_all = false
	_si = 0
	_radars.clear()
	_radars_packed.resize(0)
	_character_radius = -1.0
	_mode = 0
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
	# Normal 3D uncharted-fog mode: fog undiscovered ground only; never hide chunks or entities.
	if _charted_changed():
		_dirty = true
	_pass_timer += get_process_delta_time()
	if _pass_timer >= CHUNK_PASS:
		_pass_timer = 0.0
		if _world_ground_changed():
			_dirty = true
	if _dirty:
		_dirty = false
		_redraw_uncharted()


## True while the remote view greys out and hides what no radar sees.
func hiding() -> bool:
	return _active and _known and not _all and not _space


## True while normal 3D view draws black ground-fog over undiscovered chunks (Q13).
func _uncharted_active() -> bool:
	return not _active and not _space and not old_uncharted_fog \
		and distant_horizon != null and bool(distant_horizon.get("_charted_known"))


## Whether the remote view sees this map position (tiles). Everything outside it.
func seen(pos: Vector2) -> bool:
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
	_material.set_shader_parameter("origin_chunk", Vector2(_origin))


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


## Uploads a copy of the charted-chunk mask for normal 3D uncharted fog: charted chunks from
## distant_horizon unioned with loaded world chunks that have ground drawn.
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
	if world != null:
		var chunks: Dictionary = world.get("chunks")
		for c: Vector2i in chunks:
			var local := c - _origin
			if bounds.has_point(local) and _ground_drawn(c):
				_image.set_pixelv(local, Color.WHITE)
	_texture.update(_image.duplicate() as Image)
	_material.set_shader_parameter("origin_chunk", Vector2(_origin))
