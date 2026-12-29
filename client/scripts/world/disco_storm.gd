extends MultiMeshInstance3D
## Disco Science (the mod DiscoScience): labs light up in the colours of the research's packs, as the mod draws them.
## On only while the mod is in the world (`rs` carries `ds`, disco_science.lua), Settings > Graphics > Effects is on
## and not --disco-science=off. Over each working lab the mod handles, its own storm sheet (read from the player's
## installed mod) as light inside its dome in the colour of its place in the pattern; the lab's light (working_glow.gd)
## takes the same colour. The colour is worked out in the shader from the lab's place and a few values set once a
## frame for all of them: no work per lab per frame. The domes are filled again only when which labs work changes.

const Switches := preload("res://scripts/switches.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const SHADER := preload("res://shaders/disco_storm.gdshader")

## working_glow.gd's colour for the light of a lab the mod lights: told apart from a plain lab's by its alpha.
const MARK := Color(0.35, 0.65, 1.0, 0.25)
## The mod's sheet (prototypes/labChanges.lua): 33 frames of 216x194 px, 11 a row, one frame every 3 ticks.
const SHEET := "__DiscoScience__/graphics/hr-lab-storm.png"
const FRAMES := 33
const COLUMNS := 11
const TICKS_PER_FRAME := 3.0
## The 3x3 lab's dome, half as wide and as high (every pack's: 1.46 to 1.48 and 1.63 to 1.67 tiles). The light is a dome
## a little over it (OVER, the shader's too), so a flat picture's painted dome can't stand beside the real one.
const DOME := Vector2(1.48, 1.67)
const OVER := 1.06
const MAX_COLORS := 16
## The mod looks at which labs work (and colours them) every 6 ticks.
const REFILL := 0.1
const TICKS := 60.0

static var allowed := Switches.value("--disco-science", "on") != "off"

## The labs the mod lights: name -> scale.
var labs := {}
## Bumped when `labs` or `active` changes, for working_glow.gd's caches.
var revision := 0
var active := false
var colors := PackedColorArray()
var high_quality := true

# The mod's own state (core/labColoring.lua): the pattern (0-5), its counter and the way it runs.
var pattern := 0
var meander := 0
var direction := 1
var ticks := 0
var _part := 0.0
var centre := Vector2.ZERO

var _ds := {}
var _effects := true
var _material: ShaderMaterial
var _sheet_tried := false
var _sheet_task := -1
var _sheet_image: Array = []  # the worker's decoded sheet
var _shown := PackedInt32Array()
var _since := 0.0
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	name = "DiscoStorm"
	_rng.randomize()
	_material = ShaderMaterial.new()
	_material.shader = SHADER
	_material.render_priority = 2
	_material.set_shader_parameter("grid", Vector2(COLUMNS, ceilf(float(FRAMES) / COLUMNS)))
	_material.set_shader_parameter("frames", float(FRAMES))
	material_override = _material
	var dome := SphereMesh.new()
	dome.radius = 1.0
	dome.height = 1.0
	dome.is_hemisphere = true
	dome.radial_segments = 16
	dome.rings = 7  # (uneven: one of them is the rim; four rows up to the top)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = dome
	multimesh = mm
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	custom_aabb = AABB(Vector3(-1e5, -10, -1e5), Vector3(2e5, 20, 2e5))
	mm.custom_aabb = custom_aabb
	visible = false
	var bridge := get_node_or_null("/root/Bridge")
	if bridge != null:
		bridge.message_received.connect(_on_message)
		bridge.welcomed.connect(_on_welcomed)


func _on_message(msg: Dictionary) -> void:
	if msg.get("t") == "rs":
		apply(msg.get("ds"))


func _on_welcomed(_msg: Dictionary) -> void:
	apply(null)


## `rs`'s `ds` {c: [r, g, b, ...], q: 0|1, l: [[name, scale], ...]}, or null: a world without the mod.
func apply(ds: Variant) -> void:
	_ds = ds if ds is Dictionary else {}
	var list := PackedColorArray()
	var c: Variant = _ds.get("c")
	if c is Array:
		for i in range(0, mini((c as Array).size() - 2, MAX_COLORS * 3), 3):
			list.append(Color8(int(c[i]), int(c[i + 1]), int(c[i + 2])))
	if list != colors:
		colors = list
		var packed := PackedVector3Array()
		for colour in list:
			packed.append(Vector3(colour.r, colour.g, colour.b))
		packed.resize(MAX_COLORS)
		_material.set_shader_parameter("colors", packed)
		_material.set_shader_parameter("count", list.size())
	high_quality = int(_ds.get("q", 1)) != 0
	_update_active()


func _update_active() -> void:
	_effects = FxSettings.effects_enabled
	var on := allowed and _effects and not colors.is_empty()
	var named := {}
	if on:
		var l: Variant = _ds.get("l")
		if l is Array:
			for row: Variant in l:
				if row is Array and (row as Array).size() >= 2 and float(row[1]) > 0.0:
					named[str(row[0])] = float(row[1])
	if on == active and named == labs:
		return
	active = on
	labs = named
	revision += 1
	if not on:
		_shown.clear()
		multimesh.visible_instance_count = 0
		visible = false


## working_glow.gd's entry for a lab the mod lights (as its MACHINES rows): no sheet of its own, the card's width
## place holding the lab's scale, and a steady light.
static func entry(scale: float) -> Array:
	return ["", Vector3(0.0, 1.6 * scale, 0.0), scale, MARK, 2.5, -1.0]


## One frame: the mod's clock and pattern, and the domes. `units`, `spots`, `scales` and `light` are working_glow.gd's
## rows (a lab the mod lights has `light` MARK and its scale in `scales`); `working` and `entities` the world's.
func step(delta: float, focus: Vector2, working: Dictionary, entities: Dictionary, units: PackedInt32Array,
		spots: PackedVector2Array, scales: PackedFloat32Array, light: PackedColorArray) -> void:
	if FxSettings.effects_enabled != _effects:  # (Effects can be changed in the game)
		_update_active()
	if not active:
		return
	centre = focus
	if _sheet_task >= 0 and JobPool.task_done(_sheet_task, "io"):
		_take_sheet()
	if not MomentHold.on:
		_part += minf(delta, 0.5) * TICKS
		var whole := int(_part)
		_part -= whole
		advance(whole)
	_material.set_shader_parameter("pattern", pattern)
	_material.set_shader_parameter("tick", colour_tick())
	_material.set_shader_parameter("game_tick", float(ticks))
	_material.set_shader_parameter("centre", centre)
	_material.set_shader_parameter("sweep", high_quality)
	_since += delta
	if _since < REFILL:
		return
	_since = 0.0
	if not _sheet_tried:
		_load_sheet()  # (again later while the mods' files are still being looked for)
	var rows := PackedInt32Array()
	for i in units.size():
		if light[i] == MARK and int(working.get(units[i], 0)) == 1 and entities.has(units[i]):
			rows.append(i)
	var now := PackedInt32Array()
	for i in rows:
		now.append(units[i])
	if now == _shown:
		return
	_shown = now
	var buf := PackedFloat32Array()
	buf.resize(rows.size() * 16)
	var n := 0
	for i in rows:
		var s := scales[i]
		buf[n] = DOME.x * OVER * s
		buf[n + 3] = spots[i].x
		buf[n + 5] = DOME.y * OVER * s
		buf[n + 10] = DOME.x * OVER * s
		buf[n + 11] = spots[i].y
		buf[n + 12] = float(posmod(hash(units[i]), 300))  # the mod's random start: 0..299 frames
		buf[n + 13] = s
		n += 16
	if multimesh.instance_count < rows.size():
		multimesh.instance_count = nearest_po2(rows.size())
	if not rows.is_empty():
		buf.resize(multimesh.instance_count * 16)
		multimesh.buffer = buf
	multimesh.visible_instance_count = rows.size()
	visible = not rows.is_empty() and _material.get_shader_parameter("atlas") != null


## The labs with the storm (tests).
func shown() -> PackedInt32Array:
	return _shown


## The mod's ticks: its counter runs forwards or backwards, and every 60 ticks the pattern changes to another.
func advance(by: int) -> void:
	for i in by:
		ticks += 1
		meander = maxi(0, meander + direction)
		if ticks % 60 == 0:
			var next := _rng.randi_range(0, 4)
			pattern = next + 1 if next >= pattern else next
			direction = (_rng.randi_range(0, 1) * 2 - 1) if meander > 0 else 1


## The tick the colours are worked out at: the mod recolours a lab every 6 ticks, every 20 without "high quality".
func colour_tick() -> float:
	return float(meander - meander % 6) if high_quality else float(ticks - ticks % 20)


## The mod's colour of a lab at `at` (tiles), as the shader works it out for the storm: for the lights.
func color_at(at: Vector2) -> Color:
	var n := colors.size()
	if n == 0:
		return MARK
	var tick := colour_tick()
	var t := tick / 40.0
	var hardness := 1.5
	if high_quality:
		var d := at - centre
		match pattern:
			0:
				t = d.length() / 8.0 + tick / 40.0
			1:
				t = (atan2(d.y, d.x) / PI * 0.5 + 0.5) * n + tick / 30.0
				hardness = 2.0
			2:
				t = absf(d.x) / 10.0 + tick / 30.0
				hardness = 2.0
			3:
				t = absf(d.y) / 10.0 + tick / 30.0
				hardness = 2.0
			4:
				t = absf(d.x + d.y) / 10.0 + tick / 30.0
				hardness = 2.0
			_:
				t = absf(floorf(d.x / 9.0) + floorf(d.y / 8.0)) + tick / 10.0
				hardness = 5.0
	var i := int(t)
	return colors[i % n].lerp(colors[(i + 1) % n], minf((t - i) * hardness, 1.0))


func _load_sheet() -> void:
	if not ModFiles.is_ready():
		return
	_sheet_tried = true
	_sheet_image = []
	_sheet_task = JobPool.task(_decode_sheet.bind(_sheet_image), JobPool.FAR, "", null, "io")


## On a worker thread.
static func _decode_sheet(out: Array) -> void:
	var image := ModFiles.load_image(SHEET)
	if image != null:
		image.generate_mipmaps()
		out.append(image)


func _take_sheet() -> void:
	JobPool.task_finish(_sheet_task, "io")
	_sheet_task = -1
	if _sheet_image.is_empty():
		return  # (the mod's files aren't on this PC: the lights still take its colours)
	_material.set_shader_parameter("atlas", ImageTexture.create_from_image(_sheet_image[0]))
	_sheet_image = []
	visible = multimesh.visible_instance_count > 0


func _exit_tree() -> void:
	if _sheet_task >= 0:
		JobPool.let_go(_sheet_task)
		_sheet_task = -1
