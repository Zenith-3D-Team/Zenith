extends Node3D
## Pooled sprite-sheet cards for effects: one MultiMesh per sheet, rewritten each frame from a
## flat buffer, so hundreds of puffs cost a few draw calls. The sheets are Factorio's own
## (smoke, explosions, muzzle flash, sparks, scorch marks), read from the player's install;
## without one each sheet is a soft procedural blob.

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const SceneLight := preload("res://scripts/fx/scene_light.gd")
const SmokeStore := preload("res://scripts/world/smoke_store.gd")
const MIX_SHADER := preload("res://shaders/fx_sprite.gdshader")
const ADD_SHADER := preload("res://shaders/fx_sprite_add.gdshader")
const TAIL_SHADER := preload("res://shaders/fx_tail.gdshader")

## `--fx-opt=off`: keeps the legacy FIFO pool overwrite and per-frame MomentHold buffer updates.
static var fx_opt := Switches.on("--fx-opt")

## name: [file under data/base/graphics/entity, frame width, height, frames, additive, cyclic,
## card capacity, flat on the ground, fade-in and fade-out (fractions of the card's life)].
## Frame sizes and counts are as in Factorio's prototypes (explosion-animations.lua, smoke.lua).
const SHEETS := {
	"smoke": ["smoke/smoke.png", 152, 120, 60, false, true, 400, false, 0.15, 0.6],
	"dust": ["smoke-fast/smoke-fast.png", 50, 50, 16, false, false, 160, false, 0.0, 0.5],
	# (build_smoke.gd) 45 ticks at half a frame a tick is 23 frames of a sheet of 16: past its last, nearly clear one
	# nothing is drawn. The last 20 ticks fade.
	"build-smoke": ["smoke-fast/smoke-fast.png", 50, 50, 23, false, false, 480, false, 0.0, 20.0 / 45.0],
	"explosion": ["medium-explosion/medium-explosion-1.png", 124, 224, 30, false, false, 24, false, 0.0, 0.15],
	"small-explosion": ["small-explosion/small-explosion-1.png", 88, 178, 24, false, false, 32, false, 0.0, 0.15],
	"hit": ["explosion/explosion-1.png", 48, 42, 17, true, false, 48, false, 0.0, 0.2],
	"muzzle": ["explosion-gunshot/explosion-gunshot.png", 34, 38, 2, true, false, 16, false, 0.0, 0.3],
	"sparks": ["sparks/sparks-01.png", 39, 34, 19, true, false, 64, false, 0.0, 0.2],
	"roboport-charge": ["roboport/roboport-recharging.png", 37, 35, 16, true, true, 128, false, 0.08, 0.2],
	"scorch": ["scorchmark/small-scorchmark.png", 256, 182, 4, false, false, 240, true, 0.02, 0.25],
	# Turrets and vehicle guns (turrets.gd): a bullet's hit, the artillery's muzzle flash, the
	# flamethrower's stream particles and the fire at its nozzle.
	"bullet-hit": ["explosion-hit/explosion-hit.png", 34, 38, 13, false, false, 96, false, 0.0, 0.2],
	"artillery-flash": ["artillery-cannon-muzzle-flash/muzzle-flash.png", 276, 382, 21, false, false, 8, false, 0.0, 0.2],
	"flame-stream": ["flamethrower-fire-stream/flamethrower-explosion.png", 124, 108, 36, false, false, 400, false, 0.05, 0.25],
	"flame-muzzle": ["flamethrower-turret/flamethrower-turret-muzzle-fire.png", 16, 30, 32, true, true, 24, false, 0.0, 0.3],
	# A rocket launch (rockets.gd), its cards held in place. The hole's pictures are squared up to
	# lie flat on the ground.
	"rocket-jet": ["rocket-silo/rocket-jet.png", 290, 288, 8, true, true, 8, false, 0.0, 0.0],
	"rocket-glare": ["rocket-silo/03-rocket-over-glare.png", 481, 481, 1, true, false, 8, false, 0.0, 0.0],
	"silo-hole": ["rocket-silo/01-rocket-silo-hole.png", 400, 400, 1, false, false, 8, true, 0.0, 0.0],
	"silo-hole-light": ["rocket-silo/01-rocket-silo-hole-light.png", 400, 400, 1, true, false, 8, true, 0.0, 0.0],
	"rocket-smoke": ["rocket-silo/12-rocket-smoke.png", 80, 286, 24, false, true, 20, false, 0.0, 0.0],
	"silo-light": ["rocket-silo/07-red-lights-back/red-light.png", 32, 32, 1, true, false, 44, false, 0.0, 0.0],
}

## Sheets of SHEETS that shine themselves in Factorio (draw_as_glow): not as dark as the night (_dim).
const SHINES := {"explosion": true, "small-explosion": true, "bullet-hit": true, "artillery-flash": true, "flame-stream": true}


class Card:
	const _VEC_POS := 0
	const _VEC_VEL := 1
	const _F_AGE := 0
	const _F_LIFE := 1
	const _F_SIZE0 := 2
	const _F_SIZE1 := 3
	const _F_SPIN := 4
	const _F_SPIN_RATE := 5
	const _F_FRAME := 6
	const _F_FPS := 7
	const _F_RISE := 8
	const _F_DRAG := 9
	const _F_ANGLE := 10

	var _nat: RefCounted = null
	var _pool_id := -1
	var _handle := -1
	var _pos := Vector3.ZERO
	var _vel := Vector3.ZERO
	var _age := 0.0
	var _life := 1.0
	var _size0 := 1.0
	var _size1 := 1.0
	var _spin := 0.0
	var _spin_rate := 0.0
	var _color := Color.WHITE
	var _frame := 0.0
	var _fps := 15.0
	var _rise := 0.0
	var _drag := 0.0
	var _angle := 0.0

	var pos: Vector3:
		get:
			return _nat.get_v3(_pool_id, _handle, _VEC_POS, _pos) if _nat != null else _pos
		set(v):
			_pos = v
			if _nat != null:
				_nat.set_v3(_pool_id, _handle, _VEC_POS, v)
	var vel: Vector3:
		get:
			return _nat.get_v3(_pool_id, _handle, _VEC_VEL, _vel) if _nat != null else _vel
		set(v):
			_vel = v
			if _nat != null:
				_nat.set_v3(_pool_id, _handle, _VEC_VEL, v)
	var age: float:
		get:
			return _nat.get_f(_pool_id, _handle, _F_AGE, _life) if _nat != null else _age
		set(v):
			_age = v
			if _nat != null:
				_nat.set_f(_pool_id, _handle, _F_AGE, v)
	var life: float:
		get:
			return _nat.get_f(_pool_id, _handle, _F_LIFE, _life) if _nat != null else _life
		set(v):
			_life = v
			if _nat != null:
				_nat.set_f(_pool_id, _handle, _F_LIFE, v)
	var size0: float:
		get:
			return _nat.get_f(_pool_id, _handle, _F_SIZE0, _size0) if _nat != null else _size0
		set(v):
			_size0 = v
			if _nat != null:
				_nat.set_f(_pool_id, _handle, _F_SIZE0, v)
	var size1: float:
		get:
			return _nat.get_f(_pool_id, _handle, _F_SIZE1, _size1) if _nat != null else _size1
		set(v):
			_size1 = v
			if _nat != null:
				_nat.set_f(_pool_id, _handle, _F_SIZE1, v)
	var spin: float:
		get:
			return _nat.get_f(_pool_id, _handle, _F_SPIN, _spin) if _nat != null else _spin
		set(v):
			_spin = v
			if _nat != null:
				_nat.set_f(_pool_id, _handle, _F_SPIN, v)
	var spin_rate: float:
		get:
			return _nat.get_f(_pool_id, _handle, _F_SPIN_RATE, _spin_rate) if _nat != null else _spin_rate
		set(v):
			_spin_rate = v
			if _nat != null:
				_nat.set_f(_pool_id, _handle, _F_SPIN_RATE, v)
	var color: Color:
		get:
			return _nat.get_col(_pool_id, _handle, _color) if _nat != null else _color
		set(v):
			_color = v
			if _nat != null:
				_nat.set_col(_pool_id, _handle, v)
	var frame: float:  # first frame; cyclic sheets play on from it at `fps`
		get:
			return _nat.get_f(_pool_id, _handle, _F_FRAME, _frame) if _nat != null else _frame
		set(v):
			_frame = v
			if _nat != null:
				_nat.set_f(_pool_id, _handle, _F_FRAME, v)
	var fps: float:
		get:
			return _nat.get_f(_pool_id, _handle, _F_FPS, _fps) if _nat != null else _fps
		set(v):
			_fps = v
			if _nat != null:
				_nat.set_f(_pool_id, _handle, _F_FPS, v)
	var rise: float:  # upward acceleration (smoke) or gravity when negative
		get:
			return _nat.get_f(_pool_id, _handle, _F_RISE, _rise) if _nat != null else _rise
		set(v):
			_rise = v
			if _nat != null:
				_nat.set_f(_pool_id, _handle, _F_RISE, v)
	var drag: float:
		get:
			return _nat.get_f(_pool_id, _handle, _F_DRAG, _drag) if _nat != null else _drag
		set(v):
			_drag = v
			if _nat != null:
				_nat.set_f(_pool_id, _handle, _F_DRAG, v)
	var angle: float:  # on the ground (decals)
		get:
			return _nat.get_f(_pool_id, _handle, _F_ANGLE, _angle) if _nat != null else _angle
		set(v):
			_angle = v
			if _nat != null:
				_nat.set_f(_pool_id, _handle, _F_ANGLE, v)


class Pool:
	var id := -1
	var nat: RefCounted = null
	var mmi := MultiMeshInstance3D.new()
	var mm := MultiMesh.new()
	var mm_rid := RID()
	var material := ShaderMaterial.new()
	var frames := 1
	var aspect := 1.0
	var cyclic := false
	var additive := false
	var flat := false
	var capacity := 64
	var fade_in := 0.0
	var fade_out := 0.3
	var glow := false  # draws itself lit: not dimmed at night (Factorio's draw_as_glow)
	var shown := 0  # cards drawn after the last _step
	var brightness := -1.0  # the material's brightness as last set
	var shines := false  # (one of SHINES)
	var light := Vector3(-2.0, -2.0, -2.0)  # the material's scene_light as last set
	var cards: Array:
		get:
			var arr: Array = []
			if nat != null and id >= 0:
				arr.resize(nat.pool_count(id))
			return arr
	var buffer: PackedFloat32Array:
		get:
			return nat.pool_buffer(id) if nat != null and id >= 0 else PackedFloat32Array()


var _pools := {}  # name -> Pool
var _pool_list: Array[Pool] = []
var _nat: RefCounted = null
var _quad: QuadMesh
## 0 by day, 1 at night: smoke dims with the light, flashes don't.
var night := 0.0
## Whether it is drawn in the game's world, in its light and night (SceneLight); false for one with a light of its own
## (the previews), where nothing dims it but `night`.
var in_scene := true


func _ensure_native() -> void:
	if _nat == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists("SpriteFxNative"):
			_nat = ClassDB.instantiate("SpriteFxNative")


func _ready() -> void:
	_ensure_native()
	_quad = QuadMesh.new()
	_quad.size = Vector2.ONE
	for name in SHEETS:
		var spec: Array = SHEETS[name]
		var pool := Pool.new()
		pool.additive = spec[4]
		pool.cyclic = spec[5]
		pool.capacity = spec[6]
		pool.flat = spec[7]
		pool.fade_in = spec[8]
		pool.fade_out = spec[9]
		pool.shines = SHINES.has(name)
		pool.aspect = float(spec[2]) / float(spec[1])
		var grid := Vector2.ONE
		var texture := _load_sheet(spec[0])
		if texture != null:
			pool.frames = int(spec[3])
			grid = Vector2(floorf(texture.get_width() / float(spec[1])), ceilf(texture.get_height() / float(spec[2])))
		else:
			texture = _blob(name)
			pool.aspect = 1.0
		_configure_pool(pool, texture, grid, name)
		_pools[name] = pool
		_pool_list.append(pool)


func _configure_pool(pool: Pool, texture: Texture2D, grid: Vector2, node_name: String) -> void:
	_ensure_native()
	if _quad == null:
		_quad = QuadMesh.new()
		_quad.size = Vector2.ONE
	pool.material.shader = ADD_SHADER if pool.additive else MIX_SHADER
	pool.material.set_shader_parameter("atlas", texture)
	pool.material.set_shader_parameter("grid", grid)
	pool.material.set_shader_parameter("billboard", not pool.flat)
	pool.material.set_shader_parameter("uncut", not Switches.has("--blast-fx=old"))
	# Decals draw before the smoke and flashes above them.
	pool.material.render_priority = -1 if pool.flat else (1 if pool.additive else 0)
	pool.mm.transform_format = MultiMesh.TRANSFORM_3D
	pool.mm.use_colors = true
	pool.mm.use_custom_data = true
	pool.mm.mesh = _quad
	pool.mm.instance_count = pool.capacity
	pool.mm.visible_instance_count = 0
	pool.mm_rid = pool.mm.get_rid()
	pool.mmi.multimesh = pool.mm
	pool.mmi.material_override = pool.material
	pool.mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	pool.mmi.name = node_name
	pool.nat = _nat
	pool.id = _nat.add_pool(pool.capacity, pool.aspect, pool.frames, pool.cyclic, pool.flat, pool.fade_in, pool.fade_out)
	add_child(pool.mmi)


## A new card on sheet `sheet` at `pos` (its centre), `width` tiles wide (the sheet's frame
## shape sets its height). Returns it to tweak, or null for an unknown sheet. When the pool is
## full the oldest card makes way.
func emit(sheet: String, pos: Vector3, width: float, life: float, color := Color.WHITE) -> Card:
	var pool: Pool = _pools.get(sheet)
	if pool == null:
		return null
	var init_frame := float(randi() % pool.frames) if pool.cyclic else 0.0
	var clamped_life := maxf(life, 0.01)
	var handle: int = _nat.emit(pool.id, pos, width, clamped_life, color, init_frame, fx_opt)
	if handle < 0:
		return null
	var c := Card.new()
	c._nat = _nat
	c._pool_id = pool.id
	c._handle = handle
	c._pos = pos
	c._size0 = width
	c._size1 = width
	c._life = clamped_life
	c._color = color
	c._frame = init_frame
	return c


## A pool for a sheet made at runtime (weapon_fx.gd cuts Factorio's explosion, projectile and
## fire animations into atlases): `grid` frames across and down, `aspect` a frame's height over
## its width. Does nothing if the name is taken.
func add_pool(sheet: String, texture: Texture2D, grid: Vector2, frames: int, aspect: float, additive: bool,
		cyclic: bool, flat: bool, capacity: int, glow := false, fade_in := 0.0, fade_out := 0.15) -> void:
	if _pools.has(sheet):
		return
	var pool := Pool.new()
	pool.additive = additive
	pool.cyclic = cyclic
	pool.flat = flat
	pool.glow = glow
	pool.capacity = maxi(capacity, 1)
	pool.fade_in = fade_in
	pool.fade_out = fade_out
	pool.aspect = aspect
	pool.frames = maxi(frames, 1)
	_configure_pool(pool, texture, grid, sheet.validate_node_name())
	_pools[sheet] = pool
	_pool_list.append(pool)


## The most cards throw_bits makes in one frame, all effects together (a wood under an atomic bomb asks for thousands).
const BITS_A_FRAME := 2000


## Makes `sheet`'s cards bits thrown about: see pool_lands in sprite_fx_native.cpp. False with an older library.
func set_lands(sheet: String, strip: int, ground_drag: float) -> bool:
	var pool: Pool = _pools.get(sheet)
	if pool == null or _nat == null or not _nat.has_method("throw_bits"):
		return false
	_nat.call("pool_lands", pool.id, strip, ground_drag)
	return true


## Makes `sheet` a blast's wave: see pool_wave there. False with an older library.
func set_wave(sheet: String, look: PackedFloat32Array, color: Color, turn: bool) -> bool:
	var pool: Pool = _pools.get(sheet)
	if pool == null or _nat == null or not _nat.has_method("pool_wave"):
		return false
	_nat.call("pool_wave", pool.id, look, color, turn)
	return true


## The library's number for a pool (throw_bits, send_wave), -1 for none.
func pool_id(sheet: String) -> int:
	var pool: Pool = _pools.get(sheet)
	return pool.id if pool != null else -1


## `tails`: TAIL_ROW floats a row, the streaks the bits draw behind them; none with an older library.
func throw_bits(pools: PackedInt32Array, rows: PackedFloat32Array, at: Vector3, share: float, tails := PackedFloat32Array()) -> int:
	if tails.is_empty() or not _nat.has_method("draw_tails"):
		return int(_nat.call("throw_bits", pools, rows, at, share))
	_thrown_tails = true
	return int(_nat.call("throw_bits", pools, rows, at, share, tails))


## The pieces of streaks drawn at once at most (four to a drop): 160 KB sent to the graphics card a frame while any fly.
const TAIL_PIECES := 2048
var _thrown_tails := false  # whether any was thrown yet
var _tails: Pool = null  # their MultiMesh and material; no pool of the library's


## The streaks behind what is thrown, after the pools have stepped (sprite_fx_native.cpp add_tail).
func _draw_tails(brightness: float) -> void:
	if _tails == null:
		_tails = Pool.new()
		_tails.material.shader = TAIL_SHADER
		_tails.mm.transform_format = MultiMesh.TRANSFORM_3D
		_tails.mm.use_colors = true
		_tails.mm.use_custom_data = true
		_tails.mm.mesh = _quad
		_tails.mm.instance_count = TAIL_PIECES
		_tails.mm.visible_instance_count = 0
		_tails.mm_rid = _tails.mm.get_rid()
		_tails.mmi.multimesh = _tails.mm
		_tails.mmi.material_override = _tails.material
		_tails.mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_tails.mmi.name = "Tails"
		add_child(_tails.mmi)
	_dim(_tails, brightness, in_scene)
	var n := int(_nat.call("draw_tails", _tails.mm_rid, TAIL_PIECES))
	if n != _tails.shown:
		_tails.mm.visible_instance_count = n
		_tails.shown = n


func send_wave(pools: PackedInt32Array, row: PackedFloat32Array, widths: PackedFloat32Array, at: Vector3) -> int:
	return int(_nat.call("send_wave", pools, row, widths, at))


func has_pool(sheet: String) -> bool:
	return _pools.has(sheet)


## Takes a card out at once (a projectile that hit, a fire that went out).
func kill(card: Card) -> void:
	if card == null:
		return
	if card._nat != null:
		card._nat.kill(card._pool_id, card._handle)
	card._age = card._life


func frame_count(sheet: String) -> int:
	var pool: Pool = _pools.get(sheet)
	return pool.frames if pool != null else 1


func count() -> int:
	return _nat.count() if _nat != null else 0


func clear() -> void:
	if _nat != null:
		_nat.clear()
	for pool in _pool_list:
		if pool.shown != 0:
			pool.mm.visible_instance_count = 0
			pool.shown = 0
	if _tails != null:
		_tails.mm.visible_instance_count = 0
		_tails.shown = 0


## The last frame's _process time, microseconds (--stutter-probe).
var process_usec := 0


func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_ensure_native()
	var brightness := lerpf(1.0, 0.3, night)
	var held := MomentHold.on
	var step_delta := 0.0 if held else delta
	var opt := fx_opt
	var nat := _nat
	if nat != null and nat.has_method("throw_bits"):
		nat.call("begin_frame", BITS_A_FRAME)
		var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
		if cam != null:
			var b := cam.global_transform.basis
			nat.call("set_view", b.x, b.y, b.z)
	# (_dim's own question asked here first: some forty pools a frame, and the night moves slowly)
	var by_scene := SmokeStore.enabled and in_scene
	var left := SceneLight.left
	for pool in _pool_list:
		if not pool.additive and not pool.glow and (pool.shines or not by_scene or pool.brightness != 1.0 or pool.light != left):
			_dim(pool, brightness, in_scene)
		var n: int = nat.step_pool(pool.id, step_delta, pool.mm_rid, held, opt)
		if n != pool.shown:
			pool.mm.visible_instance_count = n
			pool.shown = n
	if _thrown_tails:
		_draw_tails(brightness)
	process_usec = Time.get_ticks_usec() - t0


## The night on a pool's cards: the scene's own light, lamps with it (SceneLight), or with --smoke-data=old and for
## what shines itself the grey 0.3 it always was. Set only when it changes: each set queues the material's uniforms to
## be sent again.
static func _dim(pool: Pool, brightness: float, scene := true) -> void:
	var by_scene := SmokeStore.enabled and scene and not pool.shines
	var want := 1.0 if by_scene else brightness
	if pool.brightness != want:
		pool.brightness = want
		pool.material.set_shader_parameter("brightness", want)
	var light := SceneLight.left if by_scene else -Vector3.ONE
	if not pool.light.is_equal_approx(light):
		pool.light = light
		pool.material.set_shader_parameter("scene_light", light)


static func _load_sheet(file: String) -> Texture2D:
	var dir := SoundBank.data_dir()
	if dir == "":
		return null
	var path := dir.path_join("base/graphics/entity").path_join(file)
	if not FileAccess.file_exists(path):
		return null
	var image := Image.load_from_file(path)
	if image == null:
		return null
	image.generate_mipmaps()
	return ImageTexture.create_from_image(image)


## A soft round blob in place of a missing sheet: white (tinted per card) for smoke and dust, a
## hot core for flashes, dark for scorch marks.
static func _blob(name: String) -> Texture2D:
	var size := 64
	var image := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var hot := name in ["hit", "muzzle", "sparks", "explosion", "small-explosion"]
	for y in size:
		for x in size:
			var d := Vector2(x + 0.5 - size * 0.5, y + 0.5 - size * 0.5).length() / (size * 0.5)
			var a := clampf(1.0 - d, 0.0, 1.0)
			a = a * a * (3.0 - 2.0 * a)
			var c := Color(1, 1, 1, a)
			if hot:
				c = Color(1.0, lerpf(0.95, 0.45, d), lerpf(0.7, 0.1, d), a)
			elif name == "roboport-charge":
				c = Color(lerpf(0.95, 0.25, d), lerpf(1.0, 0.78, d), 1.0, a)
			elif name == "scorch":
				c = Color(0.08, 0.07, 0.06, a * 0.8)
			image.set_pixel(x, y, c)
	image.generate_mipmaps()
	return ImageTexture.create_from_image(image)
