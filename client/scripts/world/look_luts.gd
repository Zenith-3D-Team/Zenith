extends RefCounted
## Factorio's colour lookups (its LUTs) for the Factorio look: per planet, by the time of day, as
## Factorio grades its picture (utility-constants.lua daytime_color_lookup, and each Space Age
## planet's day_night_cycle_color_lookup in planet.lua, Factorio 2.1.24), read from the player's
## install and given to the environment's colour correction (applied after tonemapping, in sRGB).
##
## Factorio's whole night is such a table: its picture is drawn as at noon and sent through it, and where a
## lamp shines the table is taken away again. Measured on pictures of all five planets: midnight is the
## picture before any table, sent through the night's (within half a point of 255 on Nauvis, Aquilo and
## Vulcanus, two on Gleba); under a lamp or a lightning flash it is the noon picture. In Zenith lamps are
## lights in the scene, so the table is split in two (native light_look_lut.cpp): gain_at() is how much light
## it leaves, a colour, and sky.gd dims the sun and the sky by it, so a lamp brings the day back by itself;
## the lookup made here does the rest, so that what no lamp reaches is Factorio's picture.
## The player's contrast is applied inside that lookup (the environment's own stays 1 while it is on): before it, it
## would crush a night to black.
## KEYS are Factorio's own planets'. The bridge sends the table of the planet in the player's game (`planet` `lut`, from the
## data stage), so a mod's planet, or a planet a mod changed, has its own; an older bridge's unknown planet has Nauvis'.
## That goes for a look with "table_light" (looks.gd, the Factorio look). Without it, or with
## --planet-light=old, without a Factorio install or with an older native library, as it was: a lookup
## brought to its own white's brightness, eased out by night (weight 1 - night), and sky.gd's own nights.

const RtMarks := preload("res://scripts/debug/rt_marks.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")

## [daytime, file under the data folder, "" for identity]; a planet not listed uses Nauvis'.
const KEYS := {
	"nauvis": [[0.0, ""], [0.2, ""], [0.45, "core/graphics/color_luts/lut-night.png"],
		[0.55, "core/graphics/color_luts/lut-night.png"], [0.8, ""]],
	"vulcanus": [[0.0, "space-age/graphics/lut/vulcanus-1-day.png"], [0.2, "space-age/graphics/lut/vulcanus-1-day.png"],
		[0.45, "space-age/graphics/lut/vulcanus-2-night.png"], [0.55, "space-age/graphics/lut/vulcanus-2-night.png"],
		[0.8, "space-age/graphics/lut/vulcanus-1-day.png"]],
	"gleba": [[0.0, "space-age/graphics/lut/gleba-1-noon.png"], [0.15, "space-age/graphics/lut/gleba-2-afternoon.png"],
		[0.25, "space-age/graphics/lut/gleba-3-late-afternoon.png"], [0.35, "space-age/graphics/lut/gleba-4-sunset.png"],
		[0.45, "space-age/graphics/lut/gleba-5-after-sunset.png"], [0.55, "space-age/graphics/lut/gleba-6-before-dawn.png"],
		[0.65, "space-age/graphics/lut/gleba-7-dawn.png"], [0.75, "space-age/graphics/lut/gleba-8-morning.png"]],
	"fulgora": [[0.0, "space-age/graphics/lut/fulgora-1-noon.png"], [0.2, "space-age/graphics/lut/fulgora-1-noon.png"],
		[0.3, "space-age/graphics/lut/fulgora-2-afternoon.png"], [0.4, "space-age/graphics/lut/fulgora-3-after-sunset.png"],
		[0.6, "space-age/graphics/lut/fulgora-4-before-dawn.png"], [0.7, "space-age/graphics/lut/fulgora-5-morning.png"]],
}
## The texture's size: Factorio's LUTs are 16 x 16 x 16.
const N := 16
## The size of the lookup made with table_light: a night's picture lies in the darkest tenth of it, where 16 steps are
## too coarse (32 lost a seventh of a dark forest's brightness).
const FINE := 64
## The share of a tile's picture the ground is drawn with (shaders/picture_gain.gdshaderinc).
const PICTURE_GAIN := 0.8
## A new lookup is made when the wanted one moved this much, at most every MIN_GAP seconds.
const STEP := 0.02
const MIN_GAP := 0.5

static var _files := {}  # path -> PackedFloat32Array (16^3 x 3) or empty when missing

## The table the bridge sent for the surface the player is on: rows as KEYS', by daytime ([]: none, KEYS counts).
static var sent: Array = []
static var _sent_raw: Variant = null
static var _sent_ok := -1  # whether its pictures can be read: -1 not known yet
static var _tables := {}  # path -> PackedByteArray (256 x 16 RGB8), empty when missing
static var _ratios := {}  # "noon table|table" -> Vector3
static var _warmed: Array[PackedFloat64Array] = []
static var _ahead := {}  # the same, from the worker, till the main thread takes them
static var _ahead_lock := Mutex.new()
static var _asked := {}  # _ratio_id -> when a worker was given it (ready_for)
static var _ready_rows: Array = []  # ready_for()'s last yes
static var _ready_film := PackedFloat64Array()
static var _usable := {}  # "data folder|rows" -> bool
static var _native: Object = null
static var _native_asked := false

var _tex: ImageTexture3D
var _tex_size := 0
var _stale := false  # the lookup being made is for a look that is off by now
var _own_contrast := false  # the lookup in use has the player's contrast in it
var _key := ""  # what the current texture is: "a|b|t|w"
var _task := -1
var _result: Array = []  # [Image...] from the worker
var _result_key := ""
var _lock := Mutex.new()
var _last := -100.0
var _on := false


## Takes the colour lookup off the environment. `wait` false (a change of look): one still being made is left to the
## worker and thrown away when it comes, so that the change doesn't hold up a frame; true before this goes.
func clear(env: Environment, wait := true) -> void:
	if _task != -1 and not wait:
		_stale = true
	else:
		if _task != -1:
			JobPool.task_finish(_task, "io")
			_task = -1
		_stale = false
		_lock.lock()
		_result = []
		_result_key = ""
		_lock.unlock()
	_on = false
	_key = ""
	if env != null:
		env.adjustment_color_correction = null
		_put_contrast(env, false)
		_enable(env)


## Settings set the adjustments again: puts the lookup back.
func reapply(env: Environment) -> void:
	if _on and _tex != null:
		env.adjustment_color_correction = _tex
	if _own_contrast:
		env.adjustment_contrast = 1.0
	_enable(env)


static func _contrast() -> float:
	return clampf(float(Settings.get_value("graphics", "contrast")), 0.5, 1.5)


func _put_contrast(env: Environment, own: bool) -> void:
	if own:
		env.adjustment_contrast = 1.0
	elif _own_contrast:
		env.adjustment_contrast = _contrast()
	_own_contrast = own


func _enable(env: Environment) -> void:
	env.adjustment_enabled = env.adjustment_color_correction != null or env.adjustment_brightness != 1.0 \
		or env.adjustment_contrast != 1.0 or env.adjustment_saturation != 1.0


## Whether the light may come from the planet's tables: they can be read, the native library can work them, and
## --planet-light=old isn't given.
static func usable(planet: String) -> bool:
	if Switches.value("--planet-light") == "old":
		return false
	var data := ItemIcons.factorio_data_dir()
	if data == "":
		return false
	var rows := keys_of(planet)
	var id := "%s|%d" % [data, rows.hash()]
	if not _usable.has(id):
		var ok := _light_native() != null
		for key: Array in rows:
			ok = ok and (str(key[1]) == "" or not _table(data, str(key[1])).is_empty())
		_usable[id] = ok
		if ok:
			_ratios_ahead(data, rows)
	return bool(_usable[id])


## The table rows of a planet: what the bridge sent for this surface, if its pictures are on this PC (a server's mod may
## not be, and the player's own are still being found at the start), else Factorio's own list.
static func keys_of(planet: String) -> Array:
	if not sent.is_empty() and _sent_readable():
		return sent
	return KEYS.get(planet, KEYS["nauvis"])


static func _sent_readable() -> bool:
	if _sent_ok < 0:
		var data := ItemIcons.factorio_data_dir()
		var ok := data != ""
		for key: Array in sent:
			ok = ok and (str(key[1]) == "" or not _table(data, str(key[1])).is_empty())
		if not ok and not ModFiles.is_ready():
			return false  # asked again
		_sent_ok = 1 if ok else 0
	return _sent_ok == 1


## Takes the bridge's `lut` for the surface the player is on (null: none). Every frame; only a new list costs anything.
static func set_sent(list: Variant) -> void:
	if is_same(list, _sent_raw):
		return
	_sent_raw = list
	sent = rows_from(list)
	_sent_ok = -1


## The bridge's `lut` ([[thousandths of a day, file as "mod/path" or ""], ...]) as KEYS' rows; anything odd in it gives [].
static func rows_from(list: Variant) -> Array:
	var out: Array = []
	if not (list is Array):
		return out
	for row: Variant in list as Array:
		if not (row is Array) or (row as Array).size() < 2 or not (row[0] is float or row[0] is int) or not (row[1] is String):
			return []
		out.append([clampf(float(row[0]) / 1000.0, 0.0, 1.0), str(row[1])])
	out.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0]))
	return out


## The table of a planet's noon: the row nearest daytime 0, round the clock.
static func _noon(keys: Array) -> String:
	var best := ""
	var off := 2.0
	for key: Array in keys:
		var t := float(key[0])
		if minf(t, 1.0 - t) < off:
			off = minf(t, 1.0 - t)
			best = str(key[1])
	return best


## How much of noon's light the planet's table leaves at a time of day, linear, a channel at a time (1 at noon, about
## a twentieth of the red and a sixth of the blue at Nauvis' midnight). Only with usable().
## `film`: film_of() of a look that has one.
static func gain_at(planet: String, daytime: float, film := PackedFloat64Array()) -> Vector3:
	var keys := keys_of(planet)
	var at := _between(keys, fposmod(daytime, 1.0))
	return _gain(keys, str(at[0]), str(at[1]), float(at[2]), film)


## What a look does to the light between the scene and its picture, for the native library's Film: with AgX as its
## tonemapper, and the Cinematic add-on's grade (cinematic_grade.gdshader) in its passes, in the order Film reads them;
## empty for a look that shows the light as it is (the Factorio look). `noon`: noon's light on flat ground.
static func film_of(L: Dictionary, env: Environment, noon: float) -> PackedFloat64Array:
	if int(L.get("tonemap", Environment.TONE_MAPPER_LINEAR)) != Environment.TONE_MAPPER_AGX or env == null:
		return PackedFloat64Array()
	var grade := {}
	for spec: Variant in L.get("passes", []):
		var params: Variant = (spec as Dictionary).get("params", {}) if spec is Dictionary else {}
		if params is Dictionary and (params as Dictionary).has("split_tone"):
			grade = params
	# (The shader's own tints, where the look gives none.)
	var cool: Color = grade.get("shadow_tint", Color(0.36, 0.5, 0.62))
	var warm_tint: Color = grade.get("highlight_tint", Color(1.0, 0.82, 0.62))
	cool = cool.srgb_to_linear()
	warm_tint = warm_tint.srgb_to_linear()
	return PackedFloat64Array([float(L.get("exposure", 1.0)), float(grade.get("contrast", 1.0)), float(grade.get("saturation", 1.0)),
		float(grade.get("vibrance", 0.0)), float(grade.get("split_tone", 0.0)), cool.r, cool.g, cool.b, warm_tint.r, warm_tint.g, warm_tint.b,
		env.tonemap_agx_contrast, env.tonemap_agx_white, noon * PICTURE_GAIN])


## Whether the native library can work with a film (one from before can't).
static func films() -> bool:
	var n := _light_native()
	return n != null and n.get_method_argument_count(&"look_lut_build") >= 9


static func _gain(keys: Array, a: String, b: String, t: float, film := PackedFloat64Array()) -> Vector3:
	var day := _noon(keys)
	return _light_native().call(&"look_lut_gain", _ratio(day, a, film).lerp(_ratio(day, b, film), t))


## At a game's start: every planet's tables worked out on a worker, a few milliseconds each, before the first is needed
## (the row of the moment would take them of a frame, two at arrival and one at each new row in the day).
static func warm(film := PackedFloat64Array()) -> void:
	var data := ItemIcons.factorio_data_dir()
	if _warmed.has(film) or data == "" or _light_native() == null or Switches.value("--planet-light") == "old":
		return
	_warmed.append(film)
	var native := _light_native()
	var pairs := {}  # "noon table|table" -> [noon table, table]
	for planet: String in KEYS:
		var day := _noon(KEYS[planet])
		for key: Array in KEYS[planet]:
			if str(key[1]) != day:
				pairs[_ratio_id(day, str(key[1]), film)] = [day, str(key[1])]
	for id: String in pairs:
		_asked[id] = Time.get_ticks_msec()
	var job := func() -> void:
		for id: String in pairs:
			var tables: Array[PackedByteArray] = []
			for rel: String in pairs[id]:
				tables.append(_strip(Image.load_from_file(data.path_join(rel)) if rel != "" and FileAccess.file_exists(data.path_join(rel)) else null))
			if (tables[0].is_empty() and str(pairs[id][0]) != "") or tables[1].is_empty():
				continue  # Space Age isn't there
			var ratio: Vector3 = native.callv(&"look_lut_ratio", [tables[0], tables[1]] + ([] if film.is_empty() else [film]))
			_ahead_lock.lock()
			_ahead[id] = ratio
			_ahead_lock.unlock()
	JobPool.fire(job, JobPool.FAR, "Factorio colour tables", null, "io")


## Whether a planet's tables are worked out for a look with a film. Until then a worker is at it: each takes tens of
## milliseconds (estimated), too long for the frame that would ask first.
static func ready_for(planet: String, film: PackedFloat64Array) -> bool:
	var rows := keys_of(planet)
	if is_same(rows, _ready_rows) and film == _ready_film:
		return true
	_take_ahead()
	var day := _noon(rows)
	var now := Time.get_ticks_msec()
	var all := true
	var ask := false
	for key: Array in rows:
		var id := _ratio_id(day, str(key[1]), film)
		if str(key[1]) == day or _ratios.has(id):
			continue
		all = false
		# (Asked again after a while: the end of a game drops the jobs that wait.)
		if not _asked.has(id) or now - int(_asked[id]) > 10000:
			_asked[id] = now
			ask = true
	if ask:
		_ratios_ahead(ItemIcons.factorio_data_dir(), rows, film)
	if all:
		_ready_rows = rows
		_ready_film = film
	return all


## The same for a table the bridge sent, once its pictures are read.
static func _ratios_ahead(data: String, rows: Array, film := PackedFloat64Array()) -> void:
	var native := _light_native()
	var day := _noon(rows)
	var noon := _table(data, day)
	var todo := {}
	_take_ahead()
	for key: Array in rows:
		var id := _ratio_id(day, str(key[1]), film)
		if str(key[1]) != day and not _ratios.has(id):
			todo[id] = _table(data, str(key[1]))
	if todo.is_empty():
		return
	var job := func() -> void:
		var out := {}
		for id: String in todo:
			out[id] = native.callv(&"look_lut_ratio", [noon, todo[id]] + ([] if film.is_empty() else [film]))
		_ahead_lock.lock()
		_ahead.merge(out)
		_ahead_lock.unlock()
	JobPool.fire(job, JobPool.FAR, "Factorio colour tables", null, "io")


static func _take_ahead() -> void:
	_ahead_lock.lock()
	_ratios.merge(_ahead)
	_ahead.clear()
	_ahead_lock.unlock()


static func _ratio_id(day: String, table: String, film: PackedFloat64Array) -> String:
	return "%s|%s" % [day, table] if film.is_empty() else "%s|%s|%d" % [day, table, hash(film)]


static func _ratio(day: String, table: String, film := PackedFloat64Array()) -> Vector3:
	if day == table:
		return Vector3.ONE
	var id := _ratio_id(day, table, film)
	if not _ratios.has(id):
		_take_ahead()
	if not _ratios.has(id):
		var data := ItemIcons.factorio_data_dir()
		_ratios[id] = _light_native().callv(&"look_lut_ratio", [_table(data, day), _table(data, table)] + ([] if film.is_empty() else [film]))
	return _ratios[id]


## The native library's table work, null when it is missing or older than this.
static func _light_native() -> Object:
	if not _native_asked:
		_native_asked = true
		if NativeLibrary.ensure() and ClassDB.class_exists(&"LightCullNative"):
			var n: Object = ClassDB.instantiate(&"LightCullNative")
			if n != null and n.has_method(&"look_lut_build") and n.has_method(&"look_lut_gain"):
				_native = n
	return _native


## The bytes of one of Factorio's LUT strips for the native library; empty for "" (the identity) and when missing.
static func _table(data: String, rel: String) -> PackedByteArray:
	if rel == "":
		return PackedByteArray()
	var path := data.path_join(rel)
	if not _tables.has(path):
		var out := PackedByteArray()
		var img: Image = null
		if FileAccess.file_exists(path):
			img = Image.load_from_file(path)
		elif ModFiles.is_ready():
			img = ModFiles.load_image(rel)  # a mod's, from its folder or zip
		else:
			return out  # not known yet: asked again
		out = _strip(img)
		_tables[path] = out
	return _tables[path]


static func _strip(img: Image) -> PackedByteArray:
	if img == null or img.get_width() != N * N or img.get_height() != N:
		return PackedByteArray()
	img.convert(Image.FORMAT_RGB8)
	return img.get_data()


## The lookup for a planet at a time of day, made on a worker when it changed enough. `by_table`: the scene's light
## is gain_at()'s (sky.gd table_light).
func update(env: Environment, planet: String, daytime: float, night: float, by_table := false, film := PackedFloat64Array()) -> void:
	_on = true
	_lock.lock()
	var done := _result
	var done_key := _result_key
	_result = []
	_lock.unlock()
	if not done.is_empty():
		JobPool.task_finish(_task, "io")
		_task = -1
		if _stale:
			_stale = false
			done = []
	if not done.is_empty():
		var slices: Array[Image] = []
		slices.assign(done)
		var size := slices.size()
		if _tex == null or _tex_size != size:
			_tex = ImageTexture3D.new()
			_tex.create(Image.FORMAT_RGB8, size, size, size, false, slices)
			_tex_size = size
		else:
			_tex.update(slices)
		_key = done_key
		env.adjustment_color_correction = _tex
		_put_contrast(env, done_key.begins_with("table|"))
		_enable(env)
	if _own_contrast and env.adjustment_contrast != 1.0:
		env.adjustment_contrast = 1.0  # the slider was moved: the next lookup has it
	var keys: Array = keys_of(planet) if by_table else KEYS.get(planet, KEYS["nauvis"])
	var at := _between(keys, fposmod(daytime, 1.0))
	var weight := 1.0 if by_table else 1.0 - clampf(night, 0.0, 1.0)
	var a := str(at[0])
	var b := str(at[1])
	var t := float(at[2]) if a != b else 0.0
	if a == "" and b == "" or weight < 0.01:
		if env.adjustment_color_correction != null:
			env.adjustment_color_correction = null
			_key = ""
			_put_contrast(env, false)
			_enable(env)
		return
	var want := "%s|%s|%.2f|%.2f" % [a, b, snappedf(t, STEP), snappedf(weight, STEP)]
	var saturation := env.adjustment_saturation
	var contrast := _contrast() if by_table else 1.0
	if by_table:
		want = "table|%s|%s|%s|%.2f|%.2f|%.2f" % [_noon(keys), a, b, snappedf(t, STEP), saturation, contrast]
		if not film.is_empty():
			want += "|%d" % hash(film)
	var now := Time.get_ticks_msec() / 1000.0
	if want == _key or _task != -1 or now - _last < MIN_GAP:
		return
	_last = now
	var data := ItemIcons.factorio_data_dir()
	if data == "":
		return
	var native: Object = _light_native() if by_table else null
	if by_table and native == null:
		return
	var tables: Array[PackedByteArray] = []
	var gain := Vector3.ONE
	if by_table:
		tables = [_table(data, _noon(keys)), _table(data, a), _table(data, b)]
		gain = _gain(keys, a, b, snappedf(t, STEP), film)
	var job := func() -> void:
		var imgs: Array = _fine(native, tables, snappedf(t, STEP), gain, saturation, contrast, film) if by_table \
			else _build(data, a, b, snappedf(t, STEP), snappedf(weight, STEP))
		_lock.lock()
		_result = imgs
		_result_key = want
		_lock.unlock()
	_task = JobPool.task(job, JobPool.FAR, "Factorio colour lookup", null, "io")


## [file a, file b, how far from a to b] for a daytime between a planet's keys (they wrap round).
static func _between(keys: Array, daytime: float) -> Array:
	var n := keys.size()
	for i in n:
		var k0: Array = keys[i]
		var k1: Array = keys[(i + 1) % n]
		var t0 := float(k0[0])
		var t1 := float(k1[0]) if i + 1 < n else float(k1[0]) + 1.0
		var d := daytime if daytime >= t0 else daytime + 1.0
		if d >= t0 and d <= t1:
			return [k0[1], k1[1], (d - t0) / maxf(t1 - t0, 1e-4)]
	return ["", "", 0.0]


## One of Factorio's LUT strips (256 x 16: blue slices side by side, red across, green down) as
## 16^3 RGB floats, red fastest then green then blue; empty when it can't be read.
static func _read(data: String, rel: String) -> PackedFloat32Array:
	if _files.has(rel):
		return _files[rel]
	var out := PackedFloat32Array()
	var img := Image.load_from_file(data.path_join(rel)) if FileAccess.file_exists(data.path_join(rel)) else null
	if img != null and img.get_width() == N * N and img.get_height() == N:
		img.convert(Image.FORMAT_RGB8)
		out.resize(N * N * N * 3)
		for b in N:
			for g in N:
				for r in N:
					var c := img.get_pixel(b * N + r, g)
					var i := ((b * N + g) * N + r) * 3
					out[i] = c.r
					out[i + 1] = c.g
					out[i + 2] = c.b
	_files[rel] = out
	return out


static func _sample(lut: PackedFloat32Array, c: Vector3) -> Vector3:
	if lut.is_empty():
		return c
	var p := c.clamp(Vector3.ZERO, Vector3.ONE) * float(N - 1)
	var i0 := Vector3i(floori(p.x), floori(p.y), floori(p.z)).clamp(Vector3i.ZERO, Vector3i(N - 2, N - 2, N - 2))
	var f := p - Vector3(i0)
	var out := Vector3.ZERO
	for dz in 2:
		for dy in 2:
			for dx in 2:
				var w := (f.x if dx else 1.0 - f.x) * (f.y if dy else 1.0 - f.y) * (f.z if dz else 1.0 - f.z)
				var k := (((i0.z + dz) * N + (i0.y + dy)) * N + (i0.x + dx)) * 3
				out += w * Vector3(lut[k], lut[k + 1], lut[k + 2])
	return out


## The lookup for a scene lit by gain_at(): [Image...], its blue slices.
static func _fine(native: Object, tables: Array[PackedByteArray], t: float, gain: Vector3, saturation: float, contrast: float,
		film := PackedFloat64Array()) -> Array:
	var bytes: PackedByteArray = native.callv(&"look_lut_build", [tables[0], tables[1], tables[2], t, gain, saturation, contrast, FINE]
		+ ([] if film.is_empty() else [film]))
	var slice := FINE * FINE * 3
	var imgs: Array[Image] = []
	for z in FINE:
		imgs.append(Image.create_from_data(FINE, FINE, false, Image.FORMAT_RGB8, bytes.slice(z * slice, (z + 1) * slice)))
	return imgs


## The lookup without table_light: a blended from a to b by t, brought to its white's brightness, mixed
## with the identity by weight. Texel i holds the colour for input (i + 0.5) / N, as Godot samples
## the texture at the colour itself.
static func _build(data: String, a: String, b: String, t: float, weight: float) -> Array:
	var la := _read(data, a) if a != "" else PackedFloat32Array()
	var lb := _read(data, b) if b != "" else PackedFloat32Array()
	var white := _sample(la, Vector3.ONE).lerp(_sample(lb, Vector3.ONE), t)
	var norm := maxf(0.05, white.dot(Vector3(0.2126, 0.7152, 0.0722)))
	var imgs: Array[Image] = []
	for z in N:
		var bytes := PackedByteArray()
		bytes.resize(N * N * 3)
		for y in N:
			for x in N:
				var c := (Vector3(x, y, z) + Vector3(0.5, 0.5, 0.5)) / float(N)
				var v := _sample(la, c).lerp(_sample(lb, c), t) / norm
				v = c.lerp(v, weight).clamp(Vector3.ZERO, Vector3.ONE)
				var i := (y * N + x) * 3
				bytes[i] = int(round(v.x * 255.0))
				bytes[i + 1] = int(round(v.y * 255.0))
				bytes[i + 2] = int(round(v.z * 255.0))
		imgs.append(Image.create_from_data(N, N, false, Image.FORMAT_RGB8, bytes))
	return imgs
