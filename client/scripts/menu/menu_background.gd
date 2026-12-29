extends Node3D
## The main menu's background, like Factorio's live menu simulations: a small factory drawn by the
## client's own world renderer. The built-in ones (backdrop_list.gd BUILT_IN) are snapshots recorded for
## Zenith in vanilla Space Age games, cleaned for release by tools/make_menu_backdrop.py:
## prototypes, chunks and entities are applied once, and the live updates (moving things, items on
## belts, inserter hands) are replayed in a loop, with the camera held at the view it was taken from.
## No server. Or one of the player's own snapshots (backdrop_recorder.gd; the list in user://backdrops/,
## backdrop_list.gd; Settings interface/backdrop names the one in use): the same kind of file. A file without a camera (the mock's recording the default
## was before 0.2.2, client/tests/data/mock_menu_world.json) gets a camera drifting slowly over it.

const WorldMirror := preload("res://scripts/world/world.gd")
const PipelineWarm := preload("res://scripts/world/pipeline_warm.gd")
const MoverLayer := preload("res://scripts/world/movers.gd")
const BeltItemLayer := preload("res://scripts/world/belt_items.gd")
const GroundItemLayer := preload("res://scripts/world/ground_items.gd")
const InserterArmLayer := preload("res://scripts/world/inserter_arms.gd")
const IePicks := preload("res://scripts/world/ie_picks.gd")
const RocketLayer := preload("res://scripts/world/rockets.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const BackdropRecorder := preload("res://scripts/menu/backdrop_recorder.gd")
const BackdropList := preload("res://scripts/menu/backdrop_list.gd")
const BackdropStart := preload("res://scripts/menu/backdrop_start.gd")
const BackdropPicture := preload("res://scripts/menu/backdrop_picture.gd")
const BackdropLayers := preload("res://scripts/menu/backdrop_layers.gd")
const BackdropPace := preload("res://scripts/menu/backdrop_pace.gd")
const BackdropChanges := preload("res://scripts/menu/backdrop_changes.gd")
const Looks := preload("res://scripts/world/looks.gd")
const PlanetSky := preload("res://scripts/world/sky.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const SunShadows := preload("res://scripts/world/sun_shadows.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const StallWatchdog := preload("res://scripts/debug/stall_watchdog.gd")
const Switches := preload("res://scripts/switches.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const SpaceSky := preload("res://scripts/world/space_sky.gd")
const Wire := preload("res://scripts/util/wire.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")

const DATA := "res://data/menu_world.json"  # (BackdropList.BUILT_IN's default)
const LIVE := BackdropRecorder.LIVE
## Which numbers of a live message's lists are game ticks: message -> list -> [integers a record, the tick columns]
## (docs/PROTOCOL.md). They move on with the loop as `k` does; left as recorded, the belts drop them as old from the
## second loop on. A 0 there means none and stays. `bs`'s `sl` has no fixed width: _tick_places() walks it.
const TICK_COLUMNS := {
	"bs": {"pc": [5, [1]], "sx": [7, [2]], "sh": [2, [1]], "ew": [4, [1]], "pf": [5, [1]], "ss": [11, [8]],
		"sv": [12, [2, 10]], "sp": [2, [1]], "gh": [8, [1]], "gs": [6, [1]]},
	"rb": {"u": [11, [2]]},
	"hsw": {"l": [11, [2]]},
	"ie": {"l": [9, [2]], "sp": [2, [1]]},
	"ef": {"l": [4, [1]]},
}
const DRIFT_SPEED := 0.035
## A saved view turns this far either way round the spot it looks at, slowly.
const SWAY_DEGREES := 3.0
const SWAY_SPEED := 0.12
## With Settings interface/backdrop_turn it goes all the way round that spot instead, at its height and slant: degrees a
## second, once round in two minutes.
const TURN_SPEED := 3.0
const FACTORY_TYPES := ["assembling-machine", "furnace", "transport-belt", "inserter", "mining-drill",
	"boiler", "generator", "lab", "container", "electric-pole", "splitter", "underground-belt"]

var world: WorldMirror
var camera := Camera3D.new()

var _movers: MoverLayer
var _belt_items: BeltItemLayer
var _arms: InserterArmLayer
var _ground_items: GroundItemLayer
var _picks := IePicks.new()
## The rest of a game's picture (null: --menu-backdrop-layers=off), and what changes in the world meanwhile.
var _layers: BackdropLayers = null
var _changes: BackdropChanges = null
## The file's `eprops` (inserters' reach and speeds, robots' speeds), shared by the layers as main.gd shares the UI's.
var _eprops := {}
var _live: Array = []  # [seconds, message, _tick_places() of it (its place in the file till _make_ready())], in order
var _length := 1.0
var _clock := 0.0
var _next := 0
var _loop := 0
var _tick_span := 0
var _center := Vector2.ZERO
var _time := 0.0
var _env: Environment
var _sun: DirectionalLight3D = null
var _fill: DirectionalLight3D = null  # the look's fill light (lighting-fixes step 6, Looks.put_noon_fill)
## What is shown: "default" (DATA) or "snapshot".
var source := "default"
## The file's camera (Transform3D), or null: the drift over the world.
var _view: Variant = null
var _turning := false
var _turned := 0.0  # how far round it is (radians)
var _sway := 1.0  # how much it sways: none while it turns

## The file the old setting "snapshot" names: the one snapshot before 0.2.2 (backdrop_list.gd moves it
## into the list; the tests name their own).
static var snapshot_path := BackdropRecorder.PATH
## --menu-backdrop=default: the built-in world whatever the setting says; --menu-backdrop=aquilo: the one built in before 0.3.4.
static var forced := {"default": BackdropList.DEFAULT, "aquilo": "default-aquilo"}.get(Settings.arg_value("--menu-backdrop="), "") as String
## --menu-backdrop-detail=full: every model whole, in the view and in four shadow maps, as before 0.3.4. Else the menu
## saves as a game does: one shadow map fitted to the view (sun_shadows.gd), models' shadow stand-ins and lighter levels
## (model_lods.gd). (Both need the native library.)
static var full_detail := Settings.arg_value("--menu-backdrop-detail=") == "full"
## The furthest its shadows reach, tiles from the camera: as far as they did before. A platform's far corner is in it.
const SHADOWS_REACH := 120.0
## The asteroids passing further out take a lighter level from half as far as a building would.
const ROCKS_LIGHTER := 2.0
## Its machines too, and their shadows' stand-ins are held to the setting's error rather than the finer one round a
## game's character, who isn't there.
const MODELS_LIGHTER := 2.0
const STAND_INS_SHARE := 0.5
## Item models out to this many tiles from the middle of the view (the belts' bands are measured from there, not from
## the camera), their icon cards past it: by Settings > Graphics > Geometry detail, Full (everywhere), Balanced, Light.
const ITEMS_REACH := [INF, 40.0, 30.0]
## --menu-backdrop-items=far: items as before 0.3.4, plain boxes far off, from half a game's distances.
static var items_far := Settings.arg_value("--menu-backdrop-items=") == "far"
var _lod2_was := ""
var _items_shadows_were := 0.0
var _shadows: SunShadows = null
var _pace: BackdropPace = null
var _measuring := false
## --menu-backdrop-camera=drift: the default's camera drifts over it as before 0.2.2, not at its saved view.
static var camera_drift := Settings.arg_value("--menu-backdrop-camera=") == "drift"


## The snapshot is asked for (the setting, not overruled by --menu-backdrop=).
static func wants_snapshot() -> bool:
	return chosen_path() != ""


## The file of the snapshot the setting names, "" for the built-in one.
static func chosen_path() -> String:
	if forced != "" or BackdropList.BUILT_IN.has(BackdropList.in_use()):
		return ""
	var v := BackdropList.in_use()
	return snapshot_path if v == BackdropList.OLD_SETTING else BackdropList.path_of(v)


## Which of the built-in ones is shown when no snapshot is: the switch's, the setting's or the default.
static func built_in() -> String:
	var id := forced if forced != "" else BackdropList.in_use()
	return id if BackdropList.BUILT_IN.has(id) else BackdropList.DEFAULT


func _ready() -> void:
	_save_as_menu(true)
	if BackdropPace.enabled and not full_detail:
		_pace = BackdropPace.new()
	var parsed := _read()
	_build_environment(_planet_of(parsed))
	if _pace != null:
		_share_picture(BackdropPace.STEPS[BackdropPace.step][0])  # (as it was found on an earlier visit)
	world = WorldMirror.new()
	world.name = "MenuWorld"
	world.view_radius = 2
	if _shadows != null:
		world.sun = _sun
	add_child(world)
	_movers = MoverLayer.new()
	_movers.protos = world.protos
	_movers.world = world  # the rails' height under rolling stock
	_movers.eprops = _eprops
	add_child(_movers)
	_arms = InserterArmLayer.new()
	_arms.protos = world.protos
	_arms.world = world
	_arms.eprops = _eprops
	_belt_items = BeltItemLayer.new()
	_belt_items.protos = world.protos
	_belt_items.world = world
	_belt_items.eprops = _eprops
	add_child(_belt_items)
	_arms.belts = _belt_items
	add_child(_arms)
	_ground_items = GroundItemLayer.new()
	_ground_items.protos = world.protos
	add_child(_ground_items)
	_changes = BackdropChanges.new(world)
	if BackdropLayers.wanted:
		_layers = BackdropLayers.new()
		_layers.name = "Layers"
		add_child(_layers)
		_layers.setup(world, _movers, _eprops, bool(parsed.get("space", false)), _planet_of(parsed))
		_layers.planets_stood = parsed.get("spin")
		_layers.passing.stood = parsed.get("passing")
		_layers.passing.lighter = 0.0 if full_detail else ROCKS_LIGHTER

	camera.fov = 35.0
	camera.near = 0.5
	camera.far = 1000.0
	add_child(camera)
	camera.make_current()
	_turning = bool(Settings.get_value("interface", "backdrop_turn"))
	_sway = 0.0 if _turning else 1.0
	_load(parsed)


## The file to draw, the chosen snapshot's or the built-in one's ({}: neither can be read).
func _read() -> Dictionary:
	var parsed = null
	BackdropList.migrate()
	var chosen := chosen_path()
	if chosen != "":
		var snap := BackdropRecorder.read(chosen)
		if snap.is_empty():
			print("menu: the backdrop snapshot %s is missing or can't be read: the built-in backdrop instead" % chosen)
		else:
			parsed = snap
			source = "snapshot"
	if parsed == null:
		var data: String = BackdropList.BUILT_IN[built_in()][0]
		parsed = JSON.parse_string(FileAccess.get_file_as_string(data)) if FileAccess.file_exists(data) else null
	return parsed if parsed is Dictionary else {}


## The planet a view on the ground was taken on (older files don't say: Nauvis); a platform's light is Nauvis's.
static func _planet_of(parsed: Dictionary) -> String:
	var planet := str(parsed.get("planet", ""))
	return planet if planet != "" and not bool(parsed.get("space", false)) else "nauvis"


func _load(parsed: Dictionary) -> void:
	if parsed.is_empty():
		return
	if source == "snapshot" or not camera_drift:
		_view = BackdropRecorder.camera_transform(parsed.get("camera"))
	var cam = parsed.get("camera")
	if _view != null:
		camera.fov = clampf(float(cam.get("fov", camera.fov)), 5.0, 120.0)
		if str(cam.get("proj", "")) == "orthogonal":
			camera.projection = Camera3D.PROJECTION_ORTHOGONAL
			camera.size = maxf(1.0, float(cam.get("size", camera.size)))
	if bool(parsed.get("space", false)) and Settings.arg_value("--menu-backdrop-space=") != "off":
		_show_space(str(parsed.get("planet", "")))
	_movers.puppet_unit = int(parsed.get("puppet", 0))
	var center: Array = parsed.get("center", [0, 0])
	_center = Vector2(float(center[0]), float(center[1]))
	world.set_focus(_center)
	world._update_subscription(0.0)  # makes the chunk views; nothing is sent without a server
	var first_tick := -1
	var last_tick := 0
	var whole_tick := -1  # (the belts all on one tick, backdrop_start.gd: the opening is theirs)
	# (A file with such a start has the world as it stood then: what changes later is played when it does.)
	var whole := (parsed.get("messages", []) as Array).any(func(m: Variant) -> bool: return m is Dictionary and m.has("whole"))
	_whole = whole
	BackdropStart.put_right((parsed.get("messages", []) as Array).filter(func(m: Variant) -> bool: return m is Dictionary and LIVE.has(str(m.get("t", "")))),
		_tick_places)
	for msg in parsed.get("messages", []):
		if not (msg is Dictionary):
			continue
		var t := str(msg.get("t", ""))
		if LIVE.has(t):
			_live.append([float(msg.get("dt", 0.0)), msg, _live.size()])
			_length = maxf(_length, float(msg.get("dt", 0.0)))
			var k := int(msg.get("k", 0))
			if first_tick < 0:
				first_tick = k
			last_tick = maxi(last_tick, k)
			if msg.has("whole"):
				whole_tick = k
		elif int(BackdropPicture.KINDS.get(t, BackdropPicture.CHANGE)) != BackdropPicture.CHANGE \
				or (whole and BackdropChanges.KINDS.has(t) and float(msg.get("dt", 0.0)) > 0.0):
			_live.append([float(msg.get("dt", 0.0)), msg, _live.size()])
			_length = maxf(_length, float(msg.get("dt", 0.0)))
		elif t in ["dec", "dprotos", "iuse"]:
			if _layers != null:
				_layers.handle(msg)
		elif t == "eprops":
			UiModel.take_eprops(_eprops, msg)
			if _layers != null:
				_layers.handle(msg)
		elif t == "steps":
			if _layers != null:
				_layers.handle(msg)
		else:
			world.handle(msg)
	# (A long list of states waits for a frame's slice, which a world without a server never gives: the busy squares' silo
	# doors, machines and lamps stood as if nothing had been told of them.)
	world.flush_states()
	world.fluid_ports_from(_eprops)  # machines' connections, for pipe covers (as main.gd)
	if _layers == null and not world.silo_positions.is_empty():
		# A silo's ground is cut open for its shaft, which this layer draws: without it the sky showed through.
		var rockets := RocketLayer.new()
		rockets.name = "Rockets"
		rockets.movers = _movers
		rockets.model = UiModel.new()  # (empty: it asks it about cargo pods)
		add_child(rockets)
		world.animator.rockets = rockets
	_live.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0] or (a[0] == b[0] and a[2] < b[2]))
	if _layers != null:
		_stand_as_first_told()
	_tick_span = maxi(1, last_tick - maxi(first_tick, 0) + 6)
	_making = {"live": _live, "tick": whole_tick if whole_tick >= 0 else first_tick - 1}
	_maker = Thread.new()  # (not the pool: at the boot its workers may all be at long jobs)
	_maker.start(_make_ready.bind(_making))
	_length += 0.1
	if _view == null:
		_center = _factory_center(_center)
	else:
		_place_camera()


## A machine whose state the file's start doesn't have stands from the start as it is first told: a recording made before
## the start had them all knew two seconds of the bridge's five, and the rest stood idle that long in every loop.
func _stand_as_first_told() -> void:
	var first := {"t": "st", "l": [], "lc": [], "ao": [], "vf": []}
	var seen := {}
	for entry: Array in _live:
		var msg: Dictionary = entry[1]
		if str(msg.get("t", "")) != "st":
			continue
		var now := {}
		var l := Wire.array(msg.get("l"))
		for i in range(0, l.size() - 1, 2):
			var unit := int(l[i])
			if not seen.has(unit) and not world.working.has(unit) and world.entities.has(unit):
				seen[unit] = true
				now[unit] = true
				first["l"].append_array([unit, int(l[i + 1])])
		for key: String in ["lc", "ao", "vf"]:
			var more := Wire.array(msg.get(key))
			for i in range(0, more.size() - 1, 2):
				if now.has(int(more[i])):
					first[key].append_array([int(more[i]), int(more[i + 1])])
	if not first["l"].is_empty():
		world.handle(first)
		world.flush_states()


## Where the buildings are: the camera circles them rather than the trees.
func _factory_center(fallback: Vector2) -> Vector2:
	var sum := Vector2.ZERO
	var n := 0
	for r: WorldMirror.Rec in world.entities.values():
		var proto = world.protos.entity(r.proto_id)
		if proto != null and FACTORY_TYPES.has(proto.type):
			sum += r.pos
			n += 1
	return sum / n if n > 0 else fallback


func _process(delta: float) -> void:
	# Models are made on worker threads and a chunk leaves one out until it is ready; world.gd draws
	# them again only while a game runs, so the menu does it here (its buildings were missing).
	StallWatchdog.mark("menu backdrop: models")
	var made := ModelLibrary.poll()
	if PipelineWarm.poll():
		made = true  # models whose pipelines were compiling (pipeline_warm.gd)
	if made:
		for c in world.chunks:
			if world.chunks[c].waiting_models:
				world._dirty[c] = true
	StallWatchdog.mark("menu backdrop: chunks")
	world._apply_speeds_waiting()
	world._rebuild_dirty()
	if _shadows != null:
		# (world.gd does these itself only while a game runs.)
		StallWatchdog.mark("menu backdrop: levels of detail")
		world._update_shadow_casters()
		world._update_lods(delta)
	if _pace != null:
		_keep_pace(delta)
	StallWatchdog.mark("menu backdrop: after chunks")
	_time += delta
	_clock += delta
	if _maker != null:
		# (The packing and the opening, a few frames after the file is read: the loop starts with them.)
		if _maker.is_alive():
			_clock = 0.0
		else:
			_take_ready()
			_open()
	_play_due()
	if not _last_engine.is_empty():
		_engine_frames += 1
		if _engine_frames > 20:
			_last_engine = []
	if _clock >= _length:
		_clock -= _length
		_next = 0
		_loop += 1
		_open()
		_play_due()  # (in this frame: what stood at the start would be gone for one)
	if _layers != null:
		_layers.advance(delta, world.focus(), _sun)
	if space:
		SpaceSky.see_through(_env.sky.sky_material, camera, get_viewport().get_visible_rect().size)
	if _fill != null:
		# The fill follows the camera's turn, as in a game (looks.gd _put_fill_light).
		_fill.rotation.y = camera.rotation.y + deg_to_rad(Looks.FILL_YAW)
	_turn(delta)
	if _view != null:
		_place_camera()
		return
	# A slow drift across the factory, turning a little, like a camera on a long crane.
	var a := _time * DRIFT_SPEED
	var focus := _center + Vector2(sin(a) * 9.0, sin(a * 0.7 + 1.0) * 5.0 - 3.0)
	var yaw := deg_to_rad(35.0 + 20.0 * sin(a * 0.5) * _sway) + _turned
	var turn := Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, -deg_to_rad(42.0))
	camera.transform = Transform3D(turn, Vector3(focus.x, 0.0, focus.y) + turn * Vector3(0.0, 0.0, 38.0))
	world.set_focus(focus)


func _play_due() -> void:
	while _maker == null and _next < _live.size() and float(_live[_next][0]) <= _clock:
		_replay(_live[_next][1], _live[_next][2])
		_next += 1


## Whether the backdrop may be heard: not while a game starts or the program closes (front_end.gd), when it fades out.
func let_sounds(on: bool) -> void:
	if _layers != null:
		_layers.sound.playing = on


## Something of it is heard still.
func sounding() -> bool:
	return _layers != null and _layers.sound.gain() > 0.0


## The camera's way round: on while the setting is, back to where it was, the short way, once it is off.
func _turn(delta: float) -> void:
	_sway = move_toward(_sway, 0.0 if _turning else 1.0, delta * 0.5)
	if _turning:
		_turned = fposmod(_turned + deg_to_rad(TURN_SPEED) * delta, TAU)
	elif _turned != 0.0:
		_turned = lerp_angle(_turned, 0.0, 1.0 - exp(-delta))
		if absf(angle_difference(_turned, 0.0)) < 0.0001:
			_turned = 0.0


## The saved view, turned about the upright through the spot it looks at: a few degrees either way, or all the way round.
func _place_camera() -> void:
	var view: Transform3D = _view
	var pivot := Vector3(_center.x, 0.0, _center.y)
	var turn := Basis(Vector3.UP, _turned + deg_to_rad(SWAY_DEGREES * sin(_time * SWAY_SPEED)) * _sway)
	camera.transform = Transform3D(turn, pivot - turn * pivot) * view
	world.set_focus(_center)


## The messages whose flat lists come packed over the binary wire: their layers read either kind.
const PACKED := ["bs", "ih", "hsw", "rb"]


## A live message with its flat lists as packed ints (JSON gives an Array of floats): made once when the file is
## read, so a replay copies and moves their ticks on cheaply and the layers don't turn each number into an int.
static func _packed(msg: Dictionary) -> Dictionary:
	if not PACKED.has(msg.get("t")):
		return msg
	var out := msg.duplicate()
	for key: String in msg:
		if msg[key] is Array and key != "qu":  # (all flat and all numbers but `qu`, which has the qualities' names)
			out[key] = PackedInt64Array(msg[key])
	return out


## What a file's live messages need before they play (_make_ready(), on a thread): {"live", "tick"}, then "opening" too.
var _making := {}
var _maker: Thread = null
## The belts as the recording found them, handed over at the start of every loop: _opening_of()'s message
## and its places.
var _opening: Array = []


static func _make_ready(job: Dictionary) -> void:
	var live: Array = []
	for entry: Array in job["live"]:
		live.append([entry[0], _packed(entry[1])])
	job["opening"] = []
	var opening := _opening_of(live, int(job["tick"]))
	if not opening.is_empty():
		job["opening"] = [opening, _tick_places(opening)]
	for entry: Array in live:
		entry.append(_tick_places(entry[1]))
	job["live"] = live


func _take_ready() -> void:
	_maker.wait_to_finish()
	_maker = null
	_live = _making["live"]
	_opening = _making["opening"]
	_making = {}


## The file has a whole start (backdrop_start.gd): its first `mv` lists everything that moves.
var _whole := false
## The next `mv` is a loop's first: what moves jumps back to where it was at the start.
var _jump := false


## The last loop's belt engine, let go a few frames after the new one started (_open()).
var _last_engine: Array = []
var _engine_frames := 0


## The start of a loop: the belts' opening, in a belt engine of its own (set over the one still running, a busy square's
## 15,000 lanes held the picture for 1.4 s); `rb`'s snap the robots. The drawing keeps the last loop's picture till the new
## engine's first one is there (belt_lines_draw.gd attach()), and its items their models: reset() would clear them, and the
## belts stood empty for some frames.
func _open() -> void:
	_jump = _loop > 0
	if _loop == 0:
		_changes.trees_stand()
	else:
		_changes.put_back()
		if _layers != null:
			_layers.restart()
		_changes.trees_back()
	if _opening.is_empty():
		return
	if _loop > 0 and _belt_items.v2_adapter() != null:  # (the old engine, v1, draws by itself: the opening is set over it)
		var drawing: Node = _belt_items._v2_draw
		_last_engine = [_belt_items._v2, _belt_items._state]
		_engine_frames = 0
		_belt_items._v2_draw = null
		_belt_items.reset()
		_belt_items._v2_draw = drawing
	_replay(_opening[0], _opening[1])


## A `bs` at `tick` with every lane of `live`'s messages as its first read had it. The bridge tells the lanes one by
## one over the recording's first seconds; played so, belts stood bare till then, and from the second loop on the
## ones not told yet ran on from the last loop's end. Those first reads leave `live` (in place), and so do metas that
## say nothing new: a lane's later reads stay. The square drawn is the whole one from the start.
static func _opening_of(live: Array, tick: int) -> Dictionary:
	var metas := {}  # lane key -> its row in `lm`
	var told := {}  # lane key -> its row as last told; none once it was taken away (`dl`)
	var lm := PackedInt64Array()
	var sl := PackedInt64Array()
	var read := {}  # lane key -> its first read's items
	var uids := {}
	var pairs := {"qu": [], "sp": PackedInt64Array()}
	var off := {}
	var square := {}
	for entry: Array in live:
		var msg: Dictionary = entry[1]
		if str(msg.get("t", "")) != "bs":
			continue
		if int(msg.get("fr", 0)) > 0:
			square = msg
		for key: int in msg.get("dl", []):
			told.erase(key)
		if msg.has("lm"):
			var a: PackedInt64Array = msg["lm"]
			var rest := PackedInt64Array()
			for i in range(0, a.size() - 11, 12):
				var key := a[i]
				var row := a.slice(i, i + 12)
				var was: PackedInt64Array = told.get(key, PackedInt64Array())
				told[key] = row
				if not metas.has(key):
					metas[key] = lm.size()
					lm.append_array(row)
					continue
				if was == row:
					continue
				var at: int = metas[key]
				if not was.is_empty() and was[11] < 0 and was.slice(0, 11) == row.slice(0, 11) and lm.slice(at, at + 12) == was:
					lm[at + 11] = row[11]  # (the belt it feeds was told later)
					continue
				rest.append_array(row)
			msg["lm"] = rest
		# A lane's checks and fronts from before its first read (or with it) would run its items off: they name others.
		for key: String in ["ew", "sh", "pc", "pu", "pf", "gh"]:
			if msg.has(key):
				var a: PackedInt64Array = msg[key]
				var width: int = BackdropRecorder.WIDTHS[key]
				var rest := PackedInt64Array()
				for i in range(0, a.size() - width + 1, width):
					if read.has(a[i]):
						rest.append_array(a.slice(i, i + width))
				msg[key] = rest
		if msg.has("sl"):
			var a: PackedInt64Array = msg["sl"]
			var rest := PackedInt64Array()
			var i := 0
			while i + 2 < a.size():
				var to := mini(a.size(), i + 3 + maxi(0, a[i + 2]) * 4)
				if read.has(a[i]):
					rest.append_array(a.slice(i, to))
				else:
					read[a[i]] = a.slice(i + 3, to)
				i = to
			msg["sl"] = rest
		for key: String in pairs:
			if msg.has(key):
				pairs[key].append_array(msg[key])
		if msg.has("of"):
			for i in range(0, msg["of"].size() - 1, 2):
				if not off.has(msg["of"][i]):
					off[msg["of"][i]] = msg["of"][i + 1]
	if metas.is_empty():
		return {}
	# `ew` walls the front of a lane leading out: the ones told so only till the belt they feed was told don't.
	var feeds := {}  # lane key -> the lane it feeds, as the replay has it by then
	for key: int in metas:
		feeds[key] = lm[metas[key] + 11]
	for entry: Array in live:
		if str(entry[1].get("t", "")) != "bs":
			continue
		for key: int in entry[1].get("dl", []):
			feeds.erase(key)
		var rows: PackedInt64Array = entry[1].get("lm", PackedInt64Array())
		for i in range(0, rows.size() - 11, 12):
			feeds[rows[i]] = rows[i + 11]
		var ew: Variant = entry[1].get("ew")
		if ew is PackedInt64Array:
			var rest := PackedInt64Array()
			for i in range(0, ew.size() - 3, 4):
				if feeds.get(ew[i], 0) < 0:
					rest.append_array(ew.slice(i, i + 4))
			entry[1]["ew"] = rest
	for key: int in read:
		if not metas.has(key):
			continue  # (a lane the file has no place for)
		var items: PackedInt64Array = read[key]
		var head := sl.size()
		sl.append_array(PackedInt64Array([key, tick, 0]))
		for j in range(0, items.size() - 3, 4):
			if not uids.has(items[j]):  # (read on two lanes as it moved on: on the first)
				uids[items[j]] = true
				sl.append_array(items.slice(j, j + 4))
		sl[head + 2] = (sl.size() - head - 3) / 4
	var out := {"t": "bs", "k": tick, "p": 6, "part": 1, "parts": 1, "lm": lm, "sl": sl}
	for key: String in ["fx", "fy", "fr"]:
		if square.has(key):
			out[key] = square[key]
			for entry: Array in live:
				if (entry[1] as Dictionary).has(key):
					entry[1][key] = square[key]
	for key: String in pairs:
		if not pairs[key].is_empty():
			out[key] = pairs[key]
	if not off.is_empty():
		out["of"] = PackedInt64Array()
		for unit: int in off:
			out["of"].append_array(PackedInt64Array([unit, off[unit]]))
	return out


## Where a live message's lists hold game ticks: list -> the indices, worked out once when the file is read.
static func _tick_places(msg: Dictionary) -> Dictionary:
	var out := {}
	var columns: Dictionary = TICK_COLUMNS.get(str(msg.get("t", "")), {})
	for key: String in columns:
		if not (msg.get(key) is Array or msg.get(key) is PackedInt64Array):
			continue
		var list := PackedInt64Array(msg[key])
		var width: int = columns[key][0]
		var at := PackedInt32Array()
		for i in range(0, list.size() - width + 1, width):
			for column: int in columns[key][1]:
				if int(list[i + column]) > 0:
					at.append(i + column)
			if key == "sx" and int(list[i + 3]) == -1 and int(list[i + 4]) > 0:
				at.append(i + 4)  # (a packed row's `since`)
		out[key] = at
	if msg.get("t") == "bs" and msg.has("sl"):
		var sl := PackedInt64Array(msg["sl"])
		var at := PackedInt32Array()
		var i := 0
		while i + 2 < sl.size():
			at.append(i + 1)
			i += 3 + maxi(0, int(sl[i + 2])) * 4
		out["sl"] = at
	return out


## A live message with its ticks (`k`, and those at `places`, _tick_places()) `shift` later; the one given untouched.
static func _moved_on(msg: Dictionary, places: Dictionary, shift: int) -> Dictionary:
	var copy := msg.duplicate()
	if msg.has("k"):
		copy["k"] = int(msg["k"]) + shift
	if shift > 0:
		for key: String in places:
			var list: Variant = msg[key].duplicate()
			for i: int in places[key]:
				list[i] = int(list[i]) + shift
			copy[key] = list
		if msg.get("t") == "pej":  # (rows: when each was thrown and when it vanishes)
			copy["l"] = Wire.array(msg.get("l")).map(func(row: Array) -> Array:
				return row.slice(0, 5) + [int(row[5]) + shift, int(row[6]) + shift])
	return copy


## A live update from the recording, moved on by whole loops so the layers see time pass.
func _replay(msg: Dictionary, places: Dictionary) -> void:
	var copy := _moved_on(msg, places, _loop * _tick_span)
	var t := str(msg.get("t", ""))
	if BackdropChanges.KINDS.has(t):
		_changes.play(msg)
		return
	if BackdropPicture.KINDS.has(t):
		if _layers != null:
			_layers.handle(copy, _loop > 0)
		return
	match t:
		"mv":
			if _jump:
				_jump = false
				_to_the_start(copy)
			_movers.handle(copy)
			if _layers != null:
				_layers.handle(copy)
		"rb":
			_movers.handle_robots(copy)
		"bs", "hsw":
			_belt_items.handle(copy)
		"ef":
			_belt_items.v2_ef(copy)
		"ih":
			_arms.handle(copy)
		"ie":
			# (As main.gd: the arms and, where they follow the hands, the belts.)
			var events := _picks.expand(copy)
			_arms.handle_events(events)
			if InserterArmLayer.wants_handoff() or BeltItemLayer.Job.verify_hand:
				_belt_items.handle(events)
		"gi":
			_ground_items.handle(copy)


## What moves goes back to where a loop's first `mv` has it: put there, not gliding. What came later in the last loop goes
## (a file with a whole start lists everything there).
func _to_the_start(first: Dictionary) -> void:
	var there := {}
	if _whole:  # (not asked of the first message: with robots about, theirs is, and the last loop's asteroids stayed on)
		for rec: Array in first["l"]:
			there[int(rec[0])] = true
	for unit: int in _movers._movers.keys():
		var mover: MoverLayer.Mover = _movers._movers[unit]
		if not _whole or there.has(unit) or mover.robot:
			mover.to_tick = -1.0  # (as one not seen for a while)
		else:
			_movers.remove(unit, false)


func _build_environment(planet: String) -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.55, 0.62, 0.68)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.78, 0.78, 0.8)
	env.ambient_light_energy = 0.6
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var game_light := Looks.preview_light_switch(Switches.args())
	Settings.apply_ssao(env)
	_env = env
	Settings.apply_environment(env)
	Settings.listen(_on_setting)
	var world_env := WorldEnvironment.new()
	world_env.environment = env
	add_child(world_env)
	var sun := DirectionalLight3D.new()
	# Late afternoon: long shadows across the factory.
	sun.rotation_degrees = Vector3(-35.0, -55.0, 0.0)
	sun.light_energy = 1.15
	sun.light_color = Color(1.0, 0.95, 0.86)
	sun.shadow_enabled = Settings.shadow_size() > 0
	sun.directional_shadow_max_distance = 120.0
	add_child(sun)
	_sun = sun
	# lighting-fixes step 6: lit as a game is, the Factorio look at noon on the view's planet (looks.gd noon_rig: its held sun,
	# ambient, the lighting environment in the sky's cubemap, linear tonemapping), so the backdrop's factory looks
	# as it will in a game; --preview-light=studio keeps the late-afternoon light above (0.2.2's).
	var rig := Looks.noon_rig("factorio", planet) if game_light else {}
	if game_light:
		Looks.put_noon_rig(env, sun, rig)
		# The look's fill light (none on the ground's layer), from the side the camera looks from.
		_fill = DirectionalLight3D.new()
		_fill.name = "Fill"
		_fill.light_cull_mask = 0xFFFFF & ~Visuals.GROUND_LAYER
		add_child(_fill)
		Looks.put_noon_fill(_fill, rig, camera.rotation.y)
	Looks.put_idle_globals(rig)
	if not full_detail and NativeLibrary.ensure():
		_shadows = SunShadows.new()
		_shadows.name = "SunShadows"
		_shadows.sun = sun
		add_child(_shadows)
		_apply_detail()


## Settings > Graphics' shadows and level of detail, as main.gd gives them to a game.
func _apply_detail() -> void:
	ModelLods.apply_quality(str(Settings.get_value("graphics", "lod_quality")), get_viewport(), float(Settings.get_value("graphics", "lod_distance")))
	_sun.shadow_enabled = Settings.shadow_size() > 0
	if _sun.shadow_enabled:
		var chosen := clampf(float(Settings.get_value("graphics", "shadow_distance")), 0.0, 1000.0)
		var small: bool = _pace != null and BackdropPace.STEPS[BackdropPace.step][1]
		var reach := SHADOWS_REACH * (0.5 if small else 1.0)
		_shadows.distance_cap = minf(chosen, reach) if chosen > 0.0 else reach
		var contact: Variant = _sun.get(&"shadow_contact_shadows_allow")
		# The game's own filter here too: another one would throw every pipeline away, now and again as a game starts.
		SunShadows.prepare_filter(str(Settings.get_value("graphics", "shadows")), str(Settings.get_value("graphics", "look")), Switches.args())
		_shadows.keep_filter(SunShadows.prepared(), "low" if small else "")
		_shadows.apply_quality("low" if small else str(Settings.get_value("graphics", "shadows")))
		_sun.set(&"shadow_contact_shadows_allow", contact)  # (none in the menu before: a pass over the whole picture)
	BeltItemLayer.shadows_within = -10.0  # none (the quality sets a distance)


## A snapshot taken on a space platform: space behind it with the planet it was at (the game's, space_sky.gd), which comes
## and goes with its flight where the file has it; with --menu-backdrop-layers=off a coloured sphere below.
## `--menu-backdrop-space=off`: the plain sky colour as before.
const SPACE_SKY := preload("res://shaders/space_sky.gdshader")
const SPACE_PLANET_COLORS := {
	"nauvis": Color(0.26, 0.42, 0.52), "vulcanus": Color(0.62, 0.32, 0.16), "gleba": Color(0.42, 0.5, 0.28),
	"fulgora": Color(0.5, 0.38, 0.42), "aquilo": Color(0.62, 0.76, 0.86),
}
var space := false


func _show_space(planet: String) -> void:
	if _env == null:
		return
	space = true
	var mat := ShaderMaterial.new()
	mat.shader = SPACE_SKY
	var sky := Sky.new()
	if _layers != null:
		if _fill != null:
			_fill.visible = false  # (none in space, as in a game: looks.gd _put_fill_light)
		_layers.space_sky = SpaceSky.new()
		_layers.space_sky.start({"loc": planet})
		mat = _layers.space_sky.material
		sky = _layers.space_sky.sky
	elif SPACE_PLANET_COLORS.has(planet):
		var c: Color = SPACE_PLANET_COLORS[planet]
		mat.set_shader_parameter("planet_on", 1.0)
		mat.set_shader_parameter("planet_color", Vector3(c.r, c.g, c.b))
		mat.set_shader_parameter("planet_radius", 0.9)
	sky.sky_material = mat
	sky.radiance_size = Looks.LIGHT_ENV_RADIANCE
	if _env.ambient_light_source == Environment.AMBIENT_SOURCE_SKY:
		_env.ambient_light_energy *= PlanetSky.space_ambient
		_env.ambient_light_color = _env.ambient_light_color.lerp(PlanetSky.SPACE_AMBIENT_COLOR, 0.6)
		var amb := _env.ambient_light_color.srgb_to_linear() * _env.ambient_light_energy
		var env_sky := Vector3(amb.r, amb.g, amb.b)
		var gain := maxf(_env.background_energy_multiplier, 1e-3)
		mat.set_shader_parameter("env_on", 1.0)
		mat.set_shader_parameter("env_sky", env_sky / gain)
		mat.set_shader_parameter("env_ground", (env_sky * 0.5) / gain)
		mat.set_shader_parameter("env_glow", Vector3.ZERO)
		mat.set_shader_parameter("env_gain", gain)
	_env.background_mode = Environment.BG_SKY
	_env.sky = sky


## Brightness, contrast and saturation change as they are dragged in Settings.
func _on_setting(section: String, key: String) -> void:
	if section == "interface" and key in ["", "backdrop_turn"]:
		_turning = bool(Settings.get_value("interface", "backdrop_turn"))
	if section == "interface" and key in ["", "backdrop_sounds"] and _layers != null:
		_layers.sound.refresh()
	if section == "graphics" and _env != null and is_inside_tree():
		Settings.apply_environment(_env)
		Settings.apply_ssao(_env)
		if _layers != null:
			_layers._apply_settings()  # (tracers, combat light, decoratives, grass)
		if _pace != null:
			_pace.start_over()
			_take_step()
		elif _shadows != null:
			_apply_detail()
	if section == "graphics" and key in ["", "geometry_detail"] and _belt_items != null:
		var reach_was := BeltItemLayer.ItemCards.near_reach
		_set_items_reach(true)
		if BeltItemLayer.ItemCards.near_reach != reach_was:
			_belt_items.apply_debug_item_settings(true)  # (the kinds are dressed again: their far kind changed)


## Looks whether the card keeps up (backdrop_pace.gd), and draws less if not.
func _keep_pace(delta: float) -> void:
	var window := get_window()
	if window.mode == Window.MODE_MINIMIZED or BackdropPace.step >= BackdropPace.STEPS.size() - 1:
		return
	var vp := get_viewport().get_viewport_rid()
	if not _measuring:
		_measuring = true
		RenderingServer.viewport_set_measure_render_time(vp, true)
	var card := float(BackdropPace.RenderStats.read(vp).get("gpu_ms", 0.0))
	if _pace.frame(delta, card, BackdropPace.wanted_now(window), not ModelLods.busy() and _maker == null):
		print("[menu-backdrop] the card doesn't keep up: step %d of %d" % [BackdropPace.step, BackdropPace.STEPS.size() - 1])
		_take_step()


func _take_step() -> void:
	_share_picture(BackdropPace.STEPS[BackdropPace.step][0])
	if _shadows != null:
		_apply_detail()


func _share_picture(share: float) -> void:
	if Settings.picture_share != share:
		Settings.picture_share = share
		Settings.apply_window_scales(get_tree().root)


## What the menu saves beyond a game: here nobody walks up to anything.
func _save_as_menu(on: bool) -> void:
	BackdropLayers.WeaponFx.CombatLights.wanted = not on or full_detail
	# Items as they are near the player in a game, however high the camera stands (they were far boxes, at
	# half a game's distances): their models, or cards; =full too, "every model whole".
	BeltItemLayer.ItemCards.near_look = on and not items_far
	BeltItemLayer.ItemCards.lod_share = 0.5 if on and items_far and not full_detail else 1.0
	_set_items_reach(on)
	ChunkView.levels_lighter = MODELS_LIGHTER if on and not full_detail else 1.0
	ChunkView.shadows_share = STAND_INS_SHARE if on and not full_detail else 0.0
	if on:
		_items_shadows_were = BeltItemLayer.shadows_within
	else:
		BeltItemLayer.shadows_within = _items_shadows_were
		ChunkView.fade_budget = -1  # (used up by world.gd _update_lods each frame)


## ITEMS_REACH by Geometry detail while `on`; past it cards, never far boxes. Off: as a game has it.
func _set_items_reach(on: bool) -> void:
	# (Without a Factorio install there are no icons for cards: models everywhere, never boxes.)
	var limit := on and not items_far and not full_detail and BeltItemLayer.ItemCards.ItemIcons.factorio_data_dir() != ""
	var reach: float = ITEMS_REACH[Settings.geometry_detail()] if limit else INF
	BeltItemLayer.ItemCards.near_reach = reach
	if is_finite(reach):
		if _lod2_was == "":
			_lod2_was = BeltItemLayer.ItemCards.ItemModels.lod2_mode
		BeltItemLayer.ItemCards.ItemModels.lod2_mode = "icon"
	elif _lod2_was != "":
		BeltItemLayer.ItemCards.ItemModels.lod2_mode = _lod2_was
		_lod2_was = ""


func _exit_tree() -> void:
	_save_as_menu(false)
	_share_picture(1.0)
	if _maker != null:
		_take_ready()
	if not _last_engine.is_empty():
		_last_engine[0].wait_worker()  # (it may still be writing to the drawing, which goes before it)
		_last_engine = []
	Settings.unlisten(_on_setting)
