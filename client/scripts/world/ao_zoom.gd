extends Node
## Ambient occlusion by how close the view is (owner: "it should show when zoomed in enough to see it
## and fade at a further distance; the biggest issue is zooming out"). One number says how close: the
## tiles a pixel covers where the view looks (the ground under the middle of the screen: the angled
## view's zoom, F6's orthographic size, first person, an add-on's camera, the remote view alike). From
## it, every frame:
##
##   - Godot's SSAO (when Settings > Graphics > Ambient occlusion or a look has it on) at full strength
##     up close, fading out between SSAO_FULL and SSAO_GONE, and switched off altogether just short of
##     SSAO_GONE (the depth pre-pass writing normals was most of its cost), with a margin each way so it
##     doesn't toggle on the edge. Godot's own distance fade (Settings.SSAO_FADE: 60 to 140 tiles from
##     the camera, per pixel) works on top of this one, and at 1440p and 4K it has hidden SSAO before
##     this switches it off: a view zoomed out between the two still pays for SSAO nobody sees. The
##     look's and the setting's own values stay on the Environment; the faded copy goes to the renderer
##     (RenderingServer.environment_set_ssao).
##   - The contact rims under buildings and along belts (contact_shade.gdshader) fade by the same
##     measure per pixel, between RIM_FULL and RIM_GONE (ContactShade.material() reads them).
##
## The baked occlusion of the models (their vertices' COLOR) stays at every zoom: it is smooth, so it
## neither shimmers nor costs anything far off. These are the thresholds' one place (docs/USER-GUIDE.md,
## Graphics, says what they mean for the player).
##
## SSAO's pixels are counted on at most ModelLods.max_lines (1440, or 1080 at Level of detail Low), as
## the levels of detail are: in real pixels a 4K screen kept it on twice as far out as 1080p, and never
## off inside the furthest default zoom, so the pre-pass always wrote normals there. The rims stay in
## real pixels: they cost nothing, and what ends them is shimmering under a real pixel.

const ModelLods := preload("res://scripts/world/model_lods.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const Switches := preload("res://scripts/switches.gd")
const Settings := preload("res://scripts/menu/settings.gd")

## Tiles per pixel at the view's middle. At 1080p with the angled view's 35 degree field of view a
## camera 10 tiles off is about 0.006, the default 30 tiles about 0.018, the furthest zoom (140)
## 0.08; SSAO is full to about 68 tiles off, switched off at about 140 and gone by 145 (a 1440p
## screen's pixels are three quarters the size: a third further; 4K is counted as 1440 lines, the
## same), though Godot's own fade has taken it by 140 tiles from the camera at any size. Owner: AO
## "has to be clearly visible" at normal play zooms: it was full only to 38 tiles, then 51, and still
## faded a step or two out from the default zoom at 1080p. These hold it from the closest zoom to past
## twice the default; only the long zooms lose it (it costs the depth pre-pass's normals; Settings >
## Graphics > Ambient occlusion).
const SSAO_FULL := 0.04
const SSAO_GONE := 0.085
## SSAO goes off below this share of its strength and comes back on above ON_AGAIN.
const SSAO_OFF := 0.02
const SSAO_ON_AGAIN := 0.06
## The contact rims, per pixel (a rim is about 0.06 tiles wide: past RIM_GONE it is under a pixel and
## would shimmer; a building's rim reaches 0.27 tiles, two pixels at RIM_GONE). Further than SSAO's:
## they cost nothing and Factorio's own view shows them. Full to about 100 tiles off at 1080p.
const RIM_FULL := 0.06
const RIM_GONE := 0.14
## A view whose middle doesn't meet the ground (first person looking at the horizon) is measured this
## far off (tiles).
const NO_GROUND := 40.0
## The renderer is told again at least this often (seconds), in case something set the Environment's
## SSAO with unchanged values (which pushes the unfaded ones).
const REPUSH := 0.5

const SSAO_KEYS := ["ssao_enabled", "ssao_radius", "ssao_intensity", "ssao_power", "ssao_detail", "ssao_horizon",
	"ssao_sharpness", "ssao_light_affect", "ssao_ao_channel_affect"]
## --ssil-zoom-fade=off: leave SSIL active at every zoom even when SSAO switches off.
static var ssil_zoom_fade := Switches.on("--ssil-zoom-fade")
## --ao-deadzone-fix=off: disable clamping SSAO enablement to Settings.SSAO_FADE (140 tiles) on 1440p/4K.
static var deadzone_fix := Switches.on("--ao-deadzone-fix")

var env: Environment
var rig = null
## How much of SSAO shows (0-1), and whether it is on now (after the hysteresis).
var ssao_share := 1.0
var ssao_on := false
var ssil_on := false
## The view's tiles per pixel this frame (for tests and the F4 line).
var tiles_per_pixel := 0.0
var _pushed: Array = []
var _since_push := 0.0
var _ssil_env: Environment
var _ssil_tracked := false
var _ssil_base_on := false
var _ssil_base_intensity := 0.5
var _ssil_applied_on := false
var _ssil_applied_intensity := 0.5
## Nothing to note with the depth pre-pass on this start; with it off, looked at every NOTE_EVERY frames.
var _prepass_noted := bool(ProjectSettings.get_setting("rendering/driver/depth_prepass/enable", true))
var _note_wait := 0
const NOTE_EVERY := 60


func release() -> void:
	if _ssil_tracked and _ssil_env != null:
		_ssil_env.ssil_enabled = _ssil_base_on
		_ssil_env.ssil_intensity = _ssil_base_intensity
		_ssil_tracked = false
		_ssil_env = null


func reset(_look_id := "") -> void:
	_ssil_tracked = false
	_ssil_env = null
	_ssil_base_on = false
	_ssil_base_intensity = 0.5
	_ssil_applied_on = false
	_ssil_applied_intensity = 0.5
	ssao_on = false
	ssil_on = false
	_pushed.clear()
	_since_push = REPUSH
	_note_wait = 0


func _exit_tree() -> void:
	release()


## A pass over the look (an add-on's, api.shaders.add_pass) reading the scene's normals.
func _passes_read_normals() -> bool:
	var Looks = load("res://scripts/world/looks.gd")
	return Looks.active != null and Looks.passes_read_normals(str(Looks.active.current))


func _process(delta: float) -> void:
	if env == null:
		return
	if not _ssil_tracked or _ssil_env != env:
		if _ssil_tracked and _ssil_env != null:
			_ssil_env.ssil_enabled = _ssil_base_on
			_ssil_env.ssil_intensity = _ssil_base_intensity
		_ssil_env = env
		_ssil_tracked = true
		_ssil_base_on = env.ssil_enabled
		_ssil_base_intensity = env.ssil_intensity
		_ssil_applied_on = env.ssil_enabled
		_ssil_applied_intensity = env.ssil_intensity
	else:
		if env.ssil_enabled != _ssil_applied_on:
			_ssil_base_on = env.ssil_enabled
		if not is_equal_approx(env.ssil_intensity, _ssil_applied_intensity):
			_ssil_base_intensity = env.ssil_intensity
	var cam := get_viewport().get_camera_3d()
	if rig != null and not ViewPriority.lod_by_camera(rig) and not ViewPriority.char_lod_zoom:
		tiles_per_pixel = 0.0
		ssao_share = 1.0
	else:
		if cam == null:
			return
		var screen := get_viewport().get_visible_rect().size
		tiles_per_pixel = view_tiles_per_pixel(cam, Vector2(screen.x, ModelLods.counted_lines(screen.y)))
		ssao_share = 1.0 - smoothstep(SSAO_FULL, SSAO_GONE, tiles_per_pixel)
		if deadzone_fix:
			var cam_dist := view_camera_distance(cam)
			if cam_dist >= Settings.SSAO_FADE.y:
				ssao_share = 0.0
			elif cam_dist > Settings.SSAO_FADE.y - 6.0:
				ssao_share = minf(ssao_share, 1.0 - smoothstep(Settings.SSAO_FADE.y - 6.0, Settings.SSAO_FADE.y, cam_dist))
	# SSAO, SSIL or SSR wanted with the depth pre-pass off this start: on again from the next (settings.gd).
	if not _prepass_noted:
		_note_wait -= 1
		if _note_wait <= 0:
			_note_wait = NOTE_EVERY
			if env.ssao_enabled or _ssil_base_on or env.ssr_enabled or _passes_read_normals():
				_prepass_noted = true
				if Settings.note_prepass_effect():
					push_warning("Zenith: SSAO, SSIL, SSR or a pass reading normals needs Godot's depth pre-pass, which this start has off; it is on from the next start")
	var wanted := env.ssao_enabled
	if not wanted:
		ssao_on = false
	elif ssao_on and ssao_share < SSAO_OFF:
		ssao_on = false
	elif not ssao_on and ssao_share > SSAO_ON_AGAIN:
		ssao_on = true
	var want_ssil := _ssil_base_on
	if not want_ssil:
		ssil_on = false
	elif not ssil_zoom_fade:
		ssil_on = true
	elif ssil_on and ssao_share < SSAO_OFF:
		ssil_on = false
	elif not ssil_on and ssao_share > SSAO_ON_AGAIN:
		ssil_on = true
	var k := snappedf(ssao_share, 0.01)
	var k_ssil := k if ssil_zoom_fade else 1.0
	var target_ssil_on := ssil_on
	var target_ssil_intensity := _ssil_base_intensity * k_ssil if want_ssil else _ssil_base_intensity
	if env.ssil_enabled != target_ssil_on:
		env.ssil_enabled = target_ssil_on
	if not is_equal_approx(env.ssil_intensity, target_ssil_intensity):
		env.ssil_intensity = target_ssil_intensity
	_ssil_applied_on = env.ssil_enabled
	_ssil_applied_intensity = env.ssil_intensity
	var values: Array = [wanted, ssao_on, k]
	for key in SSAO_KEYS:
		values.append(env.get(key))
	_since_push += delta
	if values == _pushed and _since_push < REPUSH:
		return
	_pushed = values
	_since_push = 0.0
	RenderingServer.environment_set_ssao(env.get_rid(), ssao_on, env.ssao_radius, env.ssao_intensity * k,
		env.ssao_power, env.ssao_detail, env.ssao_horizon, env.ssao_sharpness, env.ssao_light_affect * k,
		env.ssao_ao_channel_affect * k)


## Real distance (tiles) from `cam` to the ground under the screen's middle, matching Godot's
## Settings.SSAO_FADE camera distance (NO_GROUND when looking above the ground).
static func view_camera_distance(cam: Camera3D) -> float:
	if cam == null:
		return NO_GROUND
	var origin := cam.global_position
	var forward := -cam.global_transform.basis.z
	if forward.y < -0.02 and origin.y > 0.0:
		return origin.y / -forward.y
	return NO_GROUND


## Tiles per pixel where the view looks: orthographic, its size over the screen's height; perspective,
## at the ground (height 0) under the screen's middle, or NO_GROUND off when it doesn't meet it.
static func view_tiles_per_pixel(cam: Camera3D, screen: Vector2) -> float:
	var h := maxf(screen.y, 1.0)
	if cam.projection == Camera3D.PROJECTION_ORTHOGONAL:
		return cam.size / h
	var origin := cam.global_position
	var forward := -cam.global_transform.basis.z
	var t := NO_GROUND
	if forward.y < -0.02 and origin.y > 0.0:
		t = minf(origin.y / -forward.y, NO_GROUND * 4.0)
	return t * 2.0 * tan(deg_to_rad(cam.fov) * 0.5) / h
