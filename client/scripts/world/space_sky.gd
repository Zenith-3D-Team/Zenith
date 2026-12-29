extends RefCounted
## The sky behind a space platform: space (space_sky.gdshader) and, near an end of its route, the planet it leaves or comes
## to, from the platform's `plat` record. The game's (main.gd) and the menu backdrop's (menu_background.gd).

const SPACE_SKY := preload("res://shaders/space_sky.gdshader")
const Looks := preload("res://scripts/world/looks.gd")
const PlanetSpin := preload("res://scripts/world/planet_spin.gd")
const PlatformPanel := preload("res://scripts/ui/factorio/platform_panel.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")

static var _hot: RefCounted = null


static func _hot_native() -> RefCounted:
	if _hot == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(&"WorldBridgeHotNative"):
			_hot = ClassDB.instantiate(&"WorldBridgeHotNative")
	return _hot


## Roughly each planet's colour from orbit, for the space backdrop.
const PLANET_COLORS := {
	"nauvis": Color(0.26, 0.42, 0.52), "vulcanus": Color(0.62, 0.32, 0.16), "gleba": Color(0.42, 0.5, 0.28),
	"fulgora": Color(0.5, 0.38, 0.42), "aquilo": Color(0.62, 0.76, 0.86),
}
## Orbit only. Air is linear scattering colour and scale height relative to the planet.
## Ground is diffuse gain, relief, minimum roughness and cloud height in planet radii.
const PLANET_MATERIALS := {
	"nauvis": {"air": Vector4(0.19, 0.47, 0.96, 0.009), "ground": Vector4(1.28, 0.46, 0.18, 0.009),
		"cover": Vector4(0.76, 1.0, 0.79, 0.68)},
	"vulcanus": {"air": Vector4(1.0, 0.34, 0.075, 0.013), "ground": Vector4(1.55, 1.2, 0.78, 0.015)},
	"fulgora": {"air": Vector4(0.87, 0.38, 0.50, 0.015), "ground": Vector4(1.62, 0.85, 0.26, 0.017)},
	"gleba": {"air": Vector4(0.57, 0.82, 0.40, 0.012), "ground": Vector4(1.14, 0.65, 0.32, 0.012),
		"cover": Vector4(0.73, 1.0, 0.44, 0.5)},
	"aquilo": {"air": Vector4(0.38, 0.78, 1.0, 0.006), "ground": Vector4(1.78, 1.8, 0.42, 0.006),
		"tint": Vector4(2.6, 3.55, 4.3, 0.34), "cover": Vector4(0.78, 0.95, 0.78, 0.45)},
}
static var planet_models := Switches.on("--planet-models") and not Switches.has("--planet-models=old")
## The planets' clouds from space (space_sky.gdshader's layered look; `--planet-clouds=old` the look
## before: luminance as alpha, no flow, relief or shadow). Factorio's own cloud maps give the shapes
## and colours; these set how each planet's read: cover [alpha where cloud starts, where full,
## opacity, edge breakup], tint [r, g, b, saturation], style [shadow on the ground, flow distance,
## relief, limb thinning]. Nauvis white swirls, Vulcanus grey-brown ash, Fulgora a dark streaked
## storm, Gleba a soft haze, Aquilo thin icy streams over the ice.
static var planet_clouds_old := Switches.has("--planet-clouds=old")
const PLANET_CLOUDS := {
	"nauvis": {"cover": Vector4(0.6, 1.0, 0.88, 0.55), "tint": Vector4(1.12, 1.12, 1.15, 1.0), "style": Vector4(0.4, 0.006, 0.9, 0.45)},
	"vulcanus": {"cover": Vector4(0.42, 0.9, 0.78, 0.6), "tint": Vector4(0.88, 0.85, 0.82, 0.3), "style": Vector4(0.35, 0.008, 1.0, 0.4)},
	"fulgora": {"cover": Vector4(0.3, 0.95, 0.82, 0.7), "tint": Vector4(1.3, 1.25, 1.35, 0.7), "style": Vector4(0.45, 0.01, 1.1, 0.4)},
	"gleba": {"cover": Vector4(0.35, 1.0, 0.55, 0.3), "tint": Vector4(1.05, 1.08, 0.95, 1.0), "style": Vector4(0.2, 0.005, 0.6, 0.6)},
	"aquilo": {"cover": Vector4(0.78, 0.95, 0.65, 0.45), "tint": Vector4(2.3, 2.55, 2.75, 0.3), "style": Vector4(0.25, 0.007, 0.5, 0.5)},
}
const PLANET_CLOUDS_OTHER := {"cover": Vector4(0.45, 1.0, 0.85, 0.5), "tint": Vector4(1.0, 1.0, 1.0, 1.0), "style": Vector4(0.3, 0.006, 0.8, 0.5)}

## The planet straight below a stopped platform (space_sky.gdshader's planet_radius, radians: its
## edge 38 degrees under the horizon, so it fills the view's lower part), and how much
## of a route it takes to fall away or come near.
const PLANET_RADIUS := 0.9
const PLANET_FADE := 0.12
## At the far end of that part: how many times further off it is, how far from straight below
## (radians) its far edge stands ahead of the platform, and it stands behind (platforms fly north).
const PLANET_FAR := 40.0
const PLANET_EDGE_AHEAD := 1.17
const PLANET_TILT_BEHIND := 0.5
## How fast the planet drawn catches up with where the platform is (per second).
const PLANET_EASE := 3.0

var material := ShaderMaterial.new()
var sky := Sky.new()
var planet := ""  # the planet drawn
## How far round each planet in the sky has turned (one turn per its day, from `plat` `days`).
var spin := PlanetSpin.new()
## Whether a place of another mod's is a planet: Callable(location) -> bool.
var is_planet := func(_location: String) -> bool: return false
var _u := 0.0  # where along its way, drawn (planet_offset)
var _goal := 0.0  # ... and as `plat` last said, when, and how fast it has been going a second
var _goal_msec := 0
var _rate := 0.0


func _init() -> void:
	material.shader = SPACE_SKY
	sky.sky_material = material
	sky.radiance_size = Looks.LIGHT_ENV_RADIANCE
	# The turning planet changes it every frame: its reflections are made over several.
	sky.process_mode = Sky.PROCESS_MODE_INCREMENTAL


## The sky of a platform come to (`rec`, its `plat` record): its planet is put where it is, without gliding there.
func start(rec: Dictionary) -> void:
	planet = "\n"
	show_for(rec)


## The planet in the platform's sky: the one it is stopped at; while travelling, the one it left
## falling away over the first part of the route and the next one growing over the last (#15),
## nothing in between. `plat` comes once a second: the planet drawn glides between them (H9).
func show_for(rec: Dictionary) -> void:
	var shown := planet_offset(rec)
	var location: String = shown[0]
	var u: float = shown[1]
	var now := Time.get_ticks_msec()
	if location != planet:
		planet = location
		_u = u
		_rate = 0.0
	elif rec.get("to") == null or str(rec.get("to")) == "":
		_rate = 0.0
	elif now > _goal_msec + 50:
		_rate = lerpf(_rate, (u - _goal) * 1000.0 / (now - _goal_msec), 0.5)
	_goal = u
	_goal_msec = now
	show_planet(location)
	_pose_planet()


## Each frame in space: the planet moves on at the pace it has been going, easing into each update,
## and turns as its day goes (planet_spin.gd), lit from the deck's sun.
func advance(delta: float, in_space: bool, sun: DirectionalLight3D) -> void:
	spin.advance(delta)
	if not in_space or planet == "":
		return
	if _tasks.has(planet) and JobPool.task_done(int(_tasks[planet]), "world"):
		show_planet(planet)
	var want := _goal + _rate * minf((Time.get_ticks_msec() - _goal_msec) / 1000.0, 2.0)
	if _goal <= 0.0:
		want = minf(want, 0.0)  # it may stop there: only an update takes it past
	_u = lerpf(_u, want, 1.0 - exp(-delta * PLANET_EASE))
	_pose_planet()
	material.set_shader_parameter("planet_spin", spin.turns(planet))
	material.set_shader_parameter("planet_cloud_spin", spin.cloud_turns(planet))
	material.set_shader_parameter("planet_cloud_flow_t", spin.cloud_flow())
	if sun != null:
		material.set_shader_parameter("planet_sun", sun.global_transform.basis.z.normalized())


func _pose_planet() -> void:
	var pose := planet_pose(_u)
	material.set_shader_parameter("planet_radius", pose[0])
	material.set_shader_parameter("planet_dir", pose[1])
	material.set_shader_parameter("planet_alpha", pose[2])


## The camera, for a sky's shader (sky_view.gdshaderinc): under an orthographic one Godot's sky rays come out nearly 180°
## wide, so the shader is given the real orientation and field of view. `size`: the picture's.
## Asked every frame, told only when one of them changed: a number set on a sky's material, even the same one, has its
## uniforms sent again and the sky's reflections drawn again.
static func see_through(sky_material: ShaderMaterial, cam: Camera3D, size: Vector2) -> void:
	var ortho := cam.projection == Camera3D.PROJECTION_ORTHOGONAL
	var seen: Array = [cam.global_basis, cam.fov, size, cam.keep_aspect] if ortho else []
	if sky_material.has_meta(&"seen_through") and sky_material.get_meta(&"seen_through") == seen:
		return
	sky_material.set_meta(&"seen_through", seen)
	sky_material.set_shader_parameter("view_ortho", 1.0 if ortho else 0.0)
	if ortho:
		sky_material.set_shader_parameter("view_basis", cam.global_transform.basis.orthonormalized())
		sky_material.set_shader_parameter("view_tan", _hot_native().compute_ortho_view_tan(cam.fov, size, cam.keep_aspect == Camera3D.KEEP_WIDTH))


## [location, offset] of the planet in a platform's sky: the offset is 0 at the planet, towards -1 on
## the way to it and +1 on the way from it, where it goes out of sight.
static func planet_offset(rec: Dictionary) -> Array:
	var shown := planet_in_sky(rec)
	if rec.get("to") == null or str(rec.get("to")) == "":
		return [shown[0], 0.0]
	var leaving := clampf(float(rec.get("d", 0)) / 1000.0, 0.0, 1.0) < 0.5
	return [shown[0], (1.0 - float(shown[1])) * (1.0 if leaving else -1.0)]


## [radius (radians), direction, alpha] of a planet at that offset. It shrinks as a thing does going
## away, evenly on a log scale. Ahead of the platform its far edge moves steadily, so it comes down
## the view as it grows instead of leaving at the bottom and coming back; behind, it sinks away.
static func planet_pose(u: float) -> Array:
	return _hot_native().planet_pose_calc(u)


## [location, size 0-1] of the planet a platform's `plat` record puts in its sky ("" for none).
## `d` is how far along the route in thousandths (`len` is the route's length in km, F4: reading
## d / len kept every route in its first 12%, so the planet left never went away).
static func planet_in_sky(rec: Dictionary) -> Array:
	if rec.get("to") == null or str(rec.get("to")) == "":
		return [str(rec.get("loc", "")) if rec.get("loc") != null else "", 1.0]
	var t := clampf(float(rec.get("d", 0)) / 1000.0, 0.0, 1.0)
	var near := PlatformPanel.planet_nearness(t, PLANET_FADE)
	if near <= 0.0:
		return ["", 0.0]
	return [str(rec.get("from", "")) if t < 0.5 else str(rec.get("to", "")), near]


func show_planet(location: String) -> void:
	# The real planet: Factorio's star map picture of it, where the install has one (owner's #15).
	var tex := planet_picture(location)
	# Another mod's planet has no colour here: it shows as its picture, if it is a planet at all
	# (platforms also stop at places that aren't, such as the solar system's edge).
	var shown: bool = PLANET_COLORS.has(location) or (tex != null and is_planet.call(location))
	material.set_shader_parameter("planet_on", 1.0 if shown else 0.0)
	if PLANET_COLORS.has(location):
		var c: Color = PLANET_COLORS[location]
		material.set_shader_parameter("planet_color", Vector3(c.r, c.g, c.b))
	material.set_shader_parameter("planet_tex_on", 1.0 if tex != null else 0.0)
	if tex != null:
		material.set_shader_parameter("planet_tex", tex)
	# Its whole surface on a sphere once the maps are loaded (on a worker: 2048 x 1024 each).
	var maps := planet_maps_soon(location)
	var ground: Dictionary = PLANET_MATERIALS.get(location, {})
	var detailed := planet_models and not ground.is_empty()
	material.set_shader_parameter("planet_model_on", 1.0 if detailed else 0.0)
	material.set_shader_parameter("planet_storm", 1.0 if detailed and location == "fulgora" else 0.0)
	material.set_shader_parameter("planet_normal_on", 1.0 if detailed and maps.has("normal") else 0.0)
	material.set_shader_parameter("planet_reflectivity_on", 1.0 if detailed and maps.has("reflectivity") else 0.0)
	if detailed:
		material.set_shader_parameter("planet_air", ground.air)
		material.set_shader_parameter("planet_ground", ground.ground)
	material.set_shader_parameter("planet_map_on", 1.0 if maps.has("map") else 0.0)
	material.set_shader_parameter("planet_clouds_on", 1.0 if maps.has("clouds") else 0.0)
	material.set_shader_parameter("planet_emission_on", 1.0 if maps.has("emission") else 0.0)
	material.set_shader_parameter("planet_cloud_look", 0.0 if planet_clouds_old else 1.0)
	material.set_shader_parameter("planet_cloud_flow_on", 1.0 if maps.has("cloud_flow") else 0.0)
	material.set_shader_parameter("planet_cloud_normal_on", 1.0 if maps.has("cloud_normal") else 0.0)
	var look: Dictionary = PLANET_CLOUDS.get(location, PLANET_CLOUDS_OTHER)
	for key in ["cover", "tint", "style"]:
		material.set_shader_parameter("planet_cloud_" + key, ground.get(key, look[key]) if detailed else look[key])
	for key in maps:
		material.set_shader_parameter("planet_" + str(key), maps[key])


static var _maps := {}  # location -> {"map", "clouds"?, "emission"?: Texture2D}, {} without
static var _images := {}  # location -> {key: Image}, from the worker
static var _tasks := {}  # location -> WorkerThreadPool task id
static var _lock := Mutex.new()


## Factorio's maps of a planet's surface (space-age/graphics/space/<planet>.png, its clouds and
## emission), as textures, once loaded: {} until then (asked again with the next `plat`) and for
## places without them. They are read and mipmapped on a worker thread.
static func planet_maps_soon(location: String) -> Dictionary:
	if location == "":
		return {}
	if _maps.has(location):
		return _maps[location]
	if _tasks.has(location):
		var task: int = _tasks[location]
		if not JobPool.task_done(task, "world"):
			return {}
		JobPool.task_finish(task, "world")
		_tasks.erase(location)
		_lock.lock()
		var images: Dictionary = _images.get(location, {})
		_images.erase(location)
		_lock.unlock()
		var out := {}
		for key in images:
			out[key] = ImageTexture.create_from_image(images[key])
		_maps[location] = out
		return out
	var dir := ItemIcons.find_data_dir()
	var base := dir.path_join("space-age/graphics/space/%s" % location) if dir != "" else ""
	if base == "" or not FileAccess.file_exists(base + ".png"):
		_maps[location] = {}
		return {}
	_tasks[location] = JobPool.task(_load_maps.bind(location, base), JobPool.FAR, "planet maps", null, "world")
	return {}


static func _load_maps(location: String, base: String) -> void:
	var images := {}
	var pairs := [["map", ""], ["clouds", "-cloud"], ["emission", "-emission"]]
	if planet_models and PLANET_MATERIALS.has(location):
		pairs.append_array([["normal", "-normal"], ["reflectivity", "-reflectivity"]])
	if not planet_clouds_old:
		# The layered clouds' flow and relief (Factorio's own, beside the cloud map).
		pairs.append_array([["cloud_flow", "-cloud-flow"], ["cloud_normal", "-cloud-normal"]])
	for pair in pairs:
		var path: String = base + str(pair[1]) + ".png"
		if not FileAccess.file_exists(path):
			continue
		var image := Image.load_from_file(path)
		if image == null or image.is_empty():
			continue
		# Keep only tangent XY and the scalar reflectivity channel. No CPU texel loops.
		if pair[0] == "normal":
			image.convert(Image.FORMAT_RG8)
		elif pair[0] == "reflectivity":
			image.convert(Image.FORMAT_R8)
		if not planet_clouds_old:
			# Some cloud maps are grey and alpha, some colour and alpha: all RGBA, so the shader
			# reads colour and alpha alike; the flow needs only its two channels.
			if pair[0] == "clouds" and image.get_format() != Image.FORMAT_RGBA8:
				image.convert(Image.FORMAT_RGBA8)
			elif pair[0] == "cloud_flow" and image.get_format() != Image.FORMAT_RG8:
				image.convert(Image.FORMAT_RG8)
		image.generate_mipmaps()
		images[pair[0]] = image
	_lock.lock()
	_images[location] = images
	_lock.unlock()


## Factorio's picture of a planet (its star map sprite), else its icon from the bridge's graphics
## list (another mod's planet), or null.
static func planet_picture(location: String) -> Texture2D:
	if location == "":
		return null
	for path in ["space-age/graphics/icons/starmap-planet-%s.png", "base/graphics/icons/starmap-planet-%s.png"]:
		var t := GuiAssets.data_sprite(path % location)
		if t != null:
			return t
	return ItemIcons.texture_for_kind("space-location", location)
