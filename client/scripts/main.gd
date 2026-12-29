extends Node3D
## Builds the scene: lighting, the world mirror, movers, belt items, items on the ground,
## inserter arms, lamps, fluids and power, wires, ghosts, combat (health bars, deaths, shots), the player's avatar,
## the camera, the HUD and input, sound and effects (scripts/fx), and routes the bridge's messages to them.
## The sun and sky follow the game's time of day ("sky" messages): scripts/world/sky.gd draws each
## planet's sky, clouds and their shadows. On a space platform the
## backdrop is space (shaders/space_sky.gdshader), with the planet the platform is stopped at, and
## a panel shows the platform (scripts/ui/factorio/platform_panel.gd).
##
## The program starts in the menu (scripts/menu/front_end.gd: main menu, world selection, the
## server it launches, settings); the game's nodes are built by start_game() when a world is
## entered and freed by end_game() on the way back. Options that only make sense in a game
## (--factorio-port, --port, --open, --ui..., --camera..., --fx-demo, --no-menu) skip the menu and
## connect to 127.0.0.1:<--factorio-port, 34200> straight away, as before the menu existed.
##
## Command-line options (after `--`): --factorio-port=34200 --port=34201 --models=<dir> --addons=<dir>
## (scripts/addons/addon_loader.gd)
## --factorio-data=<Factorio's data folder, for item icons> --open=<unit> (player_input.gd)
## --review-shots=<dir>[@seconds] saves model review shots and quits (scripts/debug/review_shots.gd).
## --screenshot=<file.png>[@seconds] saves the window once, after that many seconds (default 10);
## with --clean-shot the HUD and the character are hidden first.
## --full-shot=<file.png or folder>[@seconds][,<width>x<height>] takes one the way add-ons do
## (api.view.screenshot: full detail, settled, the game held), after that many seconds (default 10).
## --plat-board=<platform index>@<seconds> sends plat_board then (0: down to the planet), to try
## a surface change without clicking (up only with cheat mode or the map editor on; for others the
## server's /f3d-platform board <index> does it). --ride=<platform index>@<seconds> rides the rocket of the
## nearest silo up to that platform, and --land=<seconds> goes down from the hub, without clicking
## (scripts/world/ride.gd).
## Sound options (--volume, --sfx-volume, --music-volume, --mute, --sfx-log...): fx_settings.gd.
## Settings (user://settings.cfg) and the menu's own options: scripts/menu/settings.gd, front_end.gd.

const Programs := preload("res://scripts/menu/programs.gd")
const Workers := preload("res://scripts/world/workers.gd")
const RealTime := preload("res://scripts/util/real_time.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const QuitTrace := preload("res://scripts/menu/quit_trace.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const UpsGovernor := preload("res://scripts/world/ups_governor.gd")
const PerfLog := preload("res://scripts/world/perf_log.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const ShaderWarmup := preload("res://scripts/world/shader_warmup.gd")
const RenderWarm := preload("res://scripts/world/render_warm.gd")
const MoverLayer := preload("res://scripts/world/movers.gd")
const WagonArms := preload("res://scripts/world/wagon_arms.gd")
const RemoteFog := preload("res://scripts/world/remote_fog.gd")
const Pollution := preload("res://scripts/world/pollution.gd")
const GodRays := preload("res://scripts/world/god_rays.gd")
const DistantHorizon := preload("res://scripts/world/distant_horizon.gd")
const RenderDistance := preload("res://scripts/world/render_distance.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const CliffWall := preload("res://scripts/world/cliff_wall.gd")
const WeaponFx := preload("res://scripts/fx/weapon_fx.gd")
const BeltLods := preload("res://scripts/world/belt_lods.gd")
const FullDetail := preload("res://scripts/world/full_detail.gd")
const BeltItemLayer := preload("res://scripts/world/belt_items.gd")
const BeltLaneLayer := preload("res://scripts/world/belt_lanes.gd")
const GroundItemLayer := preload("res://scripts/world/ground_items.gd")
const SceneLight := preload("res://scripts/fx/scene_light.gd")
const DecorativeLayer := preload("res://scripts/world/decoratives.gd")
const InserterArmLayer := preload("res://scripts/world/inserter_arms.gd")
const IePicks := preload("res://scripts/world/ie_picks.gd")
const LampLayer := preload("res://scripts/world/lamp_lights.gd")
const SignalLayer := preload("res://scripts/world/signal_lights.gd")
const CombinatorDisplays := preload("res://scripts/world/combinator_displays.gd")
const MineArming := preload("res://scripts/world/mine_arming.gd")
const BeaconLights := preload("res://scripts/world/beacon_lights.gd")
const PlatformEdge := preload("res://scripts/world/platform_edge.gd")
const FluidsPowerLayer := preload("res://scripts/world/fluids_power.gd")
const WireLayer := preload("res://scripts/world/wires.gd")
const GhostLayer := preload("res://scripts/world/ghosts.gd")
const Predicted := preload("res://scripts/world/predicted.gd")
const CombatLayer := preload("res://scripts/world/combat.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")
const SpriteStandins := preload("res://scripts/world/sprite_standins.gd")
const Avatar := preload("res://scripts/player/avatar.gd")
const CameraRig := preload("res://scripts/player/camera_rig.gd")
const ScreenFlash := preload("res://scripts/fx/screen_flash.gd")
const PlayerInput := preload("res://scripts/player/player_input.gd")
const Hud := preload("res://scripts/ui/hud.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Fx := preload("res://scripts/fx/fx.gd")
const TurretLayer := preload("res://scripts/world/turrets.gd")
const ReviewShots := preload("res://scripts/debug/review_shots.gd")
const AnimShots := preload("res://scripts/debug/anim_shots.gd")
const DebugOverlay := preload("res://scripts/debug/debug_overlay.gd")
const WorkingGlow := preload("res://scripts/world/working_glow.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const ShaderRefresh := preload("res://scripts/menu/shader_refresh.gd")
const ContactShade := preload("res://scripts/world/contact_shade.gd")
const AoZoom := preload("res://scripts/world/ao_zoom.gd")
const FrontEnd := preload("res://scripts/menu/front_end.gd")
const AutosaveIndicator := preload("res://scripts/ui/factorio/autosave_indicator.gd")
const BackdropRecorder := preload("res://scripts/menu/backdrop_recorder.gd")
const RocketLayer := preload("res://scripts/world/rockets.gd")
const PassingAsteroids := preload("res://scripts/world/passing_asteroids.gd")
const CollectorLayer := preload("res://scripts/world/collectors.gd")
const Ride := preload("res://scripts/world/ride.gd")
const GameSwap := preload("res://scripts/menu/game_swap.gd")
const TerritoryLayer := preload("res://scripts/world/territories.gd")
const DemolisherLayer := preload("res://scripts/world/demolishers.gd")
const QualityMarks := preload("res://scripts/world/quality_marks.gd")
const NightVisionOverlay := preload("res://scripts/ui/night_vision_overlay.gd")
const AltArrows := preload("res://scripts/world/alt_arrows.gd")
const StopLabels := preload("res://scripts/world/stop_labels.gd")
const ModDrawings := preload("res://scripts/world/mod_drawings.gd")
const DisplayPanels := preload("res://scripts/world/display_panels.gd")
const SunShadows := preload("res://scripts/world/sun_shadows.gd")
const AddonHost := preload("res://scripts/addons/addon_host.gd")
const RunProfile := preload("res://scripts/debug/run_profile.gd")
const InterfaceState := preload("res://scripts/ui/interface_state.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const WeatherState := preload("res://scripts/world/weather_state.gd")
const VehicleLights := preload("res://scripts/world/vehicle_lights.gd")
const EscTooltip := preload("res://scripts/ui/esc_tooltip.gd")
const TooltipKeys := preload("res://scripts/ui/tooltip_keys.gd")
const Switches := preload("res://scripts/switches.gd")
const ActionSounds := preload("res://scripts/player/action_sounds.gd")

## Options that start a game at once, without the menu.
const DIRECT_OPTIONS := ["--factorio-port=", "--factorio-host=", "--port=", "--open=", "--ui=", "--ui-sample", "--ui-hold=",
	"--ui-craft=", "--ui-hover=", "--ui-press=", "--camera=", "--fx-demo", "--no-menu"]
const PlatformPanel := preload("res://scripts/ui/factorio/platform_panel.gd")
const PlayerTags := preload("res://scripts/world/player_tags.gd")
const PlanetSky := preload("res://scripts/world/sky.gd")
const SpaceSky := preload("res://scripts/world/space_sky.gd")
const Looks := preload("res://scripts/world/looks.gd")
const LookLuts := preload("res://scripts/world/look_luts.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const UiSkins := preload("res://scripts/ui/factorio/ui_skins.gd")
const BeltBlur := preload("res://scripts/world/belt_blur.gd")
const PickUp := preload("res://scripts/world/pick_up.gd")
const VrSession := preload("res://scripts/vr/vr_session.gd")
const StallWatchdog := preload("res://scripts/debug/stall_watchdog.gd")
const StallCrumb := preload("res://scripts/debug/stall_crumb.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")
const Wire := preload("res://scripts/util/wire.gd")
const BridgeBsLaunch := preload("res://scripts/net/bridge_bs_launch.gd")
const ServerFirst := preload("res://scripts/net/server_first.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")

static var _hot: RefCounted = null


static func _hot_native() -> RefCounted:
	if _hot == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(&"WorldBridgeHotNative"):
			_hot = ClassDB.instantiate(&"WorldBridgeHotNative")
	return _hot
## True once `scenes/boot.tscn` (`boot.gd`) already ran `ShaderRefresh` and staged warm-up.
static var booted_from_screen := false
## The boot screen compiled shaders this run (front_end.gd holds the first join's loading screen for them).
static var boot_compiled := false
## True when `boot.gd` lowered process priority for safe cold shader compilation; `Main._ready()` restores it.
static var boot_priority_lowered := false
static var boot_priority_was := ""

var world: WorldMirror
var wagon_arms: WagonArms  # pumps' arms to fluid wagons
var movers: MoverLayer
var remote_fog: RemoteFog
var pollution: Pollution  # dying trees, green lakes and smog where the chunks are polluted (I15)
var god_rays: GodRays
var distant_horizon: DistantHorizon
var belt_items: BeltItemLayer
var belt_lanes: BeltLaneLayer
var ground_items: GroundItemLayer
var decoratives: DecorativeLayer
var arms: InserterArmLayer
## (--inserter-pick) `ie` picked records one a pick, for the arms and the belts alike (ie_picks.gd).
var ie_picks: IePicks
var lamps: LampLayer
var signal_lights: SignalLayer
var combinator_displays: CombinatorDisplays
var mine_arming: MineArming
var beacon_lights: BeaconLights
## Cracks in a platform's foundation, items drifting away from it (Space Age).
var platform_edge: PlatformEdge
var working_glow: WorkingGlow
var fluids_power: FluidsPowerLayer
var wires: WireLayer
var ghosts: GhostLayer
var predicted: Predicted
var combat: CombatLayer
var avatar: Avatar
var rig: CameraRig
var hud: Hud
var _bridge_bs := BridgeBsLaunch.new()  # --bridge-bs=<key>=<value>,... sent at every join
var _bridge_perf := BridgeBsLaunch.new("", "--bridge-perf", "f3d-perf")  # --bridge-perf=..., /f3d-perf at every join
var input: PlayerInput
var fx: Fx
var turrets: TurretLayer
var front_end: FrontEnd
## The Esc menu's "Use this view as the menu backdrop" (backdrop_recorder.gd): listens from the start,
## the prototypes coming only at the handshake.
var backdrop_recorder: BackdropRecorder
## Everything of a game, freed as one on the way back to the menu.
var _game: Node3D = null
## `bs` parts that came before the world was ready (`--belt-early-bs=off`: dropped, as before). The bridge
## loads lanes from the hello on and sends each lane's meta (`lm`) once: a part dropped here left its lanes
## read (`sl`) and checked (`pc`) but never placed, a whole underground at -62,-26 empty for good. They are
## handed over, in order, once the world is ready (prototypes known, so their items get icons).
var _early_bs: Array = []
const EARLY_BS_MAX := 4096
var platform_panel: PlatformPanel
var player_tags: PlayerTags
## Night vision equipment's light, 0..1 (it turns on by itself when dark, as in Factorio).
var _night_vision := 0.0
## Rockets leaving, cargo pods landing, asteroid chunks (Space Age).
var rockets: RocketLayer
## Asteroids drawn past a travelling platform, pictures only.
var passing_asteroids: PassingAsteroids
## Asteroid collectors' arms catching chunks.
var collectors: CollectorLayer
var demolishers: DemolisherLayer
## Riding a rocket up to a platform's hub, life in the hub, a cargo pod down.
var ride: Ride
var quality_marks: QualityMarks
var alt_arrows: AltArrows
## Holds the game at 60 UPS by asking the bridge for less while the game runs slow.
var ups_governor: UpsGovernor
## Add-ons, for the whole run (menus too).
var addons: AddonHost

var _status_timer := 0.0
var _packets_before := 0
## The game's updates per second for the debug line: server ticks per real second, smoothed.
var _tick_before := -1
var _ups := 0.0
var _headless := DisplayServer.get_name() == "headless"
var _log_timer := 0.0
var _welcome_sid := ""
var _welcome_gf := ""
var _env: Environment
var ao_zoom: AoZoom
## The sun's shadow biases (Light3D.shadow_bias, shadow_normal_bias): see where the sun is made.
const SUN_SHADOW_BIAS := 0.05
const SUN_SHADOW_NORMAL_BIAS := 1.5
var _sun: DirectionalLight3D
var sun_shadows: SunShadows
## The look in use (Settings > Graphics > Look; add-ons add their own): light, tonemapping, grading.
var looks: Looks
## Time of day as drawn, eased towards the latest "sky" message. Daytime 0 is noon.
var _daytime := 0.15
var _darkness := 0.0
var _sky_daytime := 0.15
var _sky_darkness := 0.0
var _always_day := false  # the surface's sun never sets (`sky` `ad`; `planet` `always` from an older bridge)
## On a space platform: space instead of the planet's sky.
var _space := false
var _space_platform := 0  # platform index the 3D view shows (boarded or remote view), 0 on a planet
var _viewing_away := false  # the remote view shows another surface than the character's (gates don't open for it)
## The sky behind a platform, with the planets of its route (space_sky.gd).
var space_sky := _new_space_sky()
var _space_material: ShaderMaterial:
	get:
		return space_sky.material
var _planet_sky: PlanetSky
var _planet_sky_res: Sky
var _sky_planet: String:  # the planet drawn in space
	get:
		return space_sky.planet
## The solar system (`smap`) was asked for, to tell another mod's planets from other places.
var _asked_space_map := false


## Back from another window (Factorio's own, say): keys changed in Factorio's controls meanwhile
## are followed now (issue #26), not only at the next start. --factorio-keys-refresh=off: start only.
func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		QuitTrace.note("window close request in the game scene")
		Settings.flush_save()
		SafeFile.finish()
	if what == NOTIFICATION_WM_CLOSE_REQUEST and hud != null and is_instance_valid(hud):
		hud.ui.model.flush_pedia_cache(true)
		hud.ui.map_cache.flush_disk(true)
	if what == NOTIFICATION_APPLICATION_FOCUS_IN and ShaderRefresh.child_pid == 0 and Settings.arg_value("--factorio-keys-refresh=") != "off":
		Settings.refresh_factorio_keys()


## What must be on disk is written first; then every job of ours is dropped or, running, given the word to stop
## (Workers.quitting) and waited for: Godot crashes on its way out with a task still on a worker.
func _exit_tree() -> void:
	Workers.quit_began()
	Workers.step("the game's last saves")
	Settings.flush_save()
	SafeFile.finish()
	if hud != null and is_instance_valid(hud):
		hud.ui.model.flush_pedia_cache(true)
		hud.ui.map_cache.flush_disk(true)
	if distant_horizon != null and is_instance_valid(distant_horizon):
		distant_horizon.finish_all()
	Workers.saved = true
	Workers.step("leaving model packs")
	ModelLibrary.ModelPacks.leave()
	Workers.step("waiting for item models")
	ItemModels.wait_all()
	Workers.step("waiting for picture cache")
	ModelLibrary.wait_prune()
	Workers.step("waiting for the game's own job threads (%d jobs)" % JobPool.pending())
	JobPool.quit()  # Zenith's job threads: queued jobs dropped, running ones finished, joined
	# Their workers too: a task still running when Godot stops the renderer (on its own thread) can hang the quit.
	Workers.step("waiting for belt models, cliffs, model levels")
	BeltLods.wait_running()
	CliffWall.wait_running()
	ModelLods.wait_running()
	StallWatchdog.stop()


func _ready() -> void:
	# A new build's first start: the old shader and pipeline caches deleted and the game started again
	# (shader_refresh.gd); this process only waits, hidden, for the new one and ends with it. Skipped
	# when `boot.gd` already checked before loading `main.tscn`.
	if not booted_from_screen and ShaderRefresh.restart_if_new_build():
		ShaderRefresh.wait_for_child(self)
		return
	Switches.warn_unknown(Switches.args())
	# A thread that says in the log where the main thread stands if frames stop (stall_watchdog.gd).
	StallWatchdog.start()
	StallWatchdog.mark("main _ready: settings")
	# Factorio's own settings are the defaults (factorio_settings.gd), so they are read before any
	# is applied; the install is found the same way the graphics are (--factorio-data first).
	ItemIcons.configure_from_command_line()
	Settings.reload_factorio_settings()
	Settings.apply_startup(DisplayServer.window_get_size().y)
	if booted_from_screen:
		if not _headless:
			Engine.max_fps = Settings.fps_limit()
			DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if bool(Settings.get_value("graphics", "vsync")) else DisplayServer.VSYNC_DISABLED)
	else:
		Settings.apply_window(get_tree().root)
	_restore_boot_priority()
	# --upscaler=<name> given: say what draws (apply_window does the same in a window; headless it returns first),
	# e.g. --upscaler=dlss without the player's OK for NVIDIA's updater -> FSR 3.1 / 2.2 and why (upscalers.gd).
	if Settings.arg_value("--upscaler=") != "":
		print("Upscaling: --upscaler=%s asked, %s draws" % [Settings.arg_value("--upscaler="), Settings.upscaler_in_effect()])
	FxSettings.load_settings()
	# Movers (the character, vehicles, creatures, robots) lifted whole onto the hills, by the ground under
	# their origin, so they don't bend over a cliff's step (factorio_material.gdshaderinc ground_rigid);
	# --mover-lift=vertex: vertex by vertex as before.
	RenderingServer.global_shader_parameter_set(&"f3d_mover_rigid",
		0.0 if Switches.has("--mover-lift=vertex") else 1.0)
	# Cliffs and rocks wet like rough stone in the rain (weather_surface.gdshaderinc); --wet-rock=old: as any model.
	RenderingServer.global_shader_parameter_set(&"f3d_wet_rock",
		0.0 if Switches.has("--wet-rock=old") else 1.0)
	# Organic creature surfaces (chitin/flesh micro-bump and non-mirror rain wetness); --organic-surface=old: off.
	RenderingServer.global_shader_parameter_set(&"f3d_organic_surface",
		0.0 if Switches.has("--organic-surface=old") else 1.0)
	# The weathering noise only where a weight reads it (factorio_material.gdshaderinc, perf audit P5);
	# --material-alu-opt=off: always worked out, as before.
	RenderingServer.global_shader_parameter_set(&"f3d_alu_opt",
		0.0 if Switches.has("--material-alu-opt=off") else 1.0)
	# Packs' own shading (Settings, --pack-shading) in the shader's global now: the menu's model preview
	# draws with it before any game makes the Looks node (project.godot's 1.0 till then).
	Looks.apply_pack_shading()
	Settings.apply_pack_tiles()
	ModelLibrary.ModelPacks.set_decor_on(ModelLibrary.ModelPacks.arg_on("--pack-decoratives") and bool(Settings.get_value("graphics", "pack_decoratives")))
	ModelLibrary.ModelPacks.set_decor_models_on(Switches.on("--decor-models", bool(Settings.get_value("graphics", "decor_models"))))
	ModelLibrary.ModelPacks.set_icons_on(ModelLibrary.ModelPacks.icons_wanted(bool(Settings.get_value("interface", "pack_icons"))))
	StallWatchdog.mark("main _ready: model packs")
	ModelLibrary.configure_from_command_line()
	ModFiles.configure_from_command_line()
	# Names in the language set in Factorio, unless --factorio-locale says otherwise.
	var locale = Settings.factorio_default("general", "locale")
	if locale != null:
		LocaleNames.language = str(locale)
	LocaleNames.configure_from_command_line()
	PlayerInput.define_actions()
	Settings.apply_bindings()
	Settings.listen(_on_setting_changed)
	# "Automatic" UI scale follows the window's height and full screen's Resolution scales to the
	# monitor, so a resize (or the window going to another monitor) can change them.
	get_tree().root.size_changed.connect(func() -> void: Settings.apply_window_scales(get_tree().root))
	if booted_from_screen:
		Settings.apply_ui_scale(get_tree().root)
	else:
		Settings.apply_window_scales(get_tree().root)
	# Godot's own levels of detail count the window's real pixels, up to ModelLods.max_lines.
	get_tree().root.size_changed.connect(func() -> void: ModelLods.fit_lines(get_tree().root))
	# --warm-shaders=loaded|all: the world's shaders used once now, so the first item, robot, clutter
	# and character don't wait for their shaders' compiles in the frame they appear (shader_warmup.gd).
	StallWatchdog.mark("main _ready: shader warm-up")
	ShaderWarmup.start(self)
	RenderWarm.start(self)  # hover marks, Alt-mode and post effects (render_warm.gd, --pipe-warm-extra=off)
	StallWatchdog.mark("main _ready: after shader warm-up")

	Bridge.welcomed.connect(_on_welcome)
	Bridge.message_received.connect(_on_message)
	Bridge.connection_lost.connect(_on_connection_lost)
	# Console answers as soon as they are read, ahead of the messages waiting their turn (the debug menu).
	var answer := func(msg: Dictionary) -> void:
		if hud != null:
			hud.ui.model.answer_read(msg)
	Bridge.answer_read.connect(answer)

	# VR (--vr with --xr-mode on): the headset, controllers and the HUD on a panel.
	if VrSession.requested():
		var vr := VrSession.new()
		vr.name = "VR"
		vr.main = self
		add_child(vr)

	StallWatchdog.mark("main _ready: front end")
	backdrop_recorder = BackdropRecorder.new()
	backdrop_recorder.name = "BackdropRecorder"
	add_child(backdrop_recorder)
	front_end = FrontEnd.new()
	front_end.main = self
	add_child(front_end)
	# Esc with one of Godot's tooltips showing closes the window as without it (esc_tooltip.gd). First of
	# the children: its _input is asked after every other node's.
	var esc_tooltip := EscTooltip.new()
	esc_tooltip.name = "EscTooltip"
	add_child(esc_tooltip)
	move_child(esc_tooltip, 0)
	# Factorio's "Activate tooltip" (Shift): the tooltip under the mouse at once (tooltip_keys.gd, QOL E3).
	var tooltip_keys := TooltipKeys.new()
	tooltip_keys.name = "TooltipKeys"
	add_child(tooltip_keys)
	# Add-ons (scripts/addons/, docs/ADDONS.md), after the menu: they get input before it does.
	StallWatchdog.mark("main _ready: add-ons")
	addons = AddonHost.new()
	addons.main = self
	add_child(addons)
	# The look's default for 3D decoratives is known once its add-on registers.
	ModelLibrary.ModelPacks.set_decor_models_on(Switches.on("--decor-models", bool(Settings.get_value("graphics", "decor_models"))))
	if ModelLibrary.ModelPacks.is_ready():
		_sync_look_packs(_boot_look_id())
	else:
		_look_pack_sync_pending = true
	_apply_ui_skin(_boot_look_id())
	StallWatchdog.mark("main _ready: after add-ons")
	# What this run draws with, once: packs, add-ons, look (the stutter probe's `setup` too).
	print(RunProfile.line(RunProfile.describe(addons)))
	# Their looks are registered now: a saved MSAA under a look with passes becomes SMAA, before anything
	# is drawn (Settings.MSAA_UNDER_LOOK).
	Settings.settle_antialiasing(get_tree().root)
	if Switches.value("--shore-bank") == "old":
		Visuals.set_terrain_param(&"shore_bank_old", true)
	if Switches.value("--shore-corners") == "old":
		Visuals.set_terrain_param(&"shore_corners_old", true)
	if Switches.value("--ground-edges") == "old":
		Visuals.set_terrain_param(&"soft_edges", false)
	_forward_while_joining()
	var direct := false
	for option in DIRECT_OPTIONS:
		if Settings.has_arg(option):
			direct = true
	if direct:
		start_game()
		StallWatchdog.mark("main _ready: connecting")
		# --factorio-host=<another PC>: through the relay there (bridge.gd); else this PC's bridge.
		Bridge.connect_to(Bridge.factorio_host, Bridge.factorio_port, Bridge.listen_port)
		front_end.open_direct("%s:%d" % [Bridge.factorio_host, Bridge.factorio_port])
	else:
		StallWatchdog.mark("main _ready: open_menu")
		front_end.open_menu()
	StallWatchdog.mark("main _ready: done")
	# The frame's first and last scripts leave their crumbs (a stall between "frame end" and the next
	# "frame start" is the engine's own work: drawing, the GPU).
	add_child(StallCrumb.new("frame start", -(1 << 30)))
	add_child(StallCrumb.new("frame end", 1 << 30))

	for arg in Switches.args():
		if arg.begins_with("--screenshot="):
			var spec := arg.get_slice("=", 1)
			var delay := 10.0
			if spec.contains("@"):
				delay = float(spec.get_slice("@", 1))
				spec = spec.get_slice("@", 0)
			_save_screenshot_later(spec, delay)
		elif arg.begins_with("--depth-cost="):  # brick-depth experiment: <start s>,<half s>,<cycles> GPU A/B
			var dc := arg.get_slice("=", 1).split(",")
			_depth_cost(float(dc[0]), float(dc[1]), int(dc[2]))
		elif arg.begins_with("--depth-ab="):  # brick-depth experiment: depth off till then, then on
			Visuals.set_terrain_param(&"brick_depth", false)
			_depth_on_later(float(arg.get_slice("=", 1)))
		elif arg.begins_with("--full-shot="):
			_full_shot_later(arg.get_slice("=", 1))
		elif arg.begins_with("--plat-board="):
			var spec := arg.get_slice("=", 1)
			_board_later(int(spec.get_slice("@", 0)), float(spec.get_slice("@", 1)) if spec.contains("@") else 5.0)
		elif arg.begins_with("--ride="):
			var spec := arg.get_slice("=", 1)
			_ride_later(int(spec.get_slice("@", 0)), float(spec.get_slice("@", 1)) if spec.contains("@") else 8.0)
		elif arg.begins_with("--land="):
			_land_later(float(arg.get_slice("=", 1)))


func _board_later(index: int, delay: float) -> void:
	await get_tree().create_timer(delay, true, false, true).timeout
	Bridge.send({"t": "plat_board", "i": index})


## Opens the silo nearest the character and rides its rocket to platform `index`, as the Ride
## button does.
func _ride_later(index: int, delay: float) -> void:
	await get_tree().create_timer(delay, true, false, true).timeout
	if world == null:
		return
	var best: WorldMirror.Rec = null
	for key in world.entities:
		var r: WorldMirror.Rec = world.entities[key]
		var p = world.protos.entity(r.proto_id)
		if p != null and p.type == "rocket-silo" and (best == null or r.pos.distance_to(avatar.ground_position()) < best.pos.distance_to(avatar.ground_position())):
			best = r
	if best == null:
		print("--ride: no rocket silo in the world")
		return
	Bridge.send({"t": "open", "u": best.unit, "p": best.proto_id, "x": best.fixed.x, "y": best.fixed.y})
	await get_tree().create_timer(0.5, true, false, true).timeout
	Bridge.send({"t": "ride", "u": best.unit, "to": index})
	Bridge.send({"t": "close"})


func _land_later(delay: float) -> void:
	await get_tree().create_timer(delay, true, false, true).timeout
	Bridge.send({"t": "land"})


## A console command from the chat (/...): over RCON when this client started the server.
func _run_command(command: String) -> String:
	var rcon = _rcon()
	if rcon == null:
		return "Commands need RCON: start the server from this client's menu, or give the RCON password when connecting to a server on another PC whose relay carries it"
	var reply: String = await rcon.run(get_tree(), command)
	if reply == "" and not rcon.last_ok:
		return "No answer from the server over RCON (%s)" % rcon.error
	return reply


func _has_rcon() -> bool:
	return _rcon() != null


## The server's RCON when open: the menu's own server's, a local server's direct TCP RCON, or a
## server on another PC's through its relay (front_end.gd); null when there is none.
func _rcon():
	if front_end == null:
		return null
	var launcher = front_end.launcher
	var rcon_safe_on := bool(load("res://scripts/menu/rcon.gd").rcon_safe())
	if launcher != null and launcher.is_running() and (launcher.rcon.is_open() or (rcon_safe_on and launcher.rcon.can_reconnect())):
		return launcher.rcon
	var local = front_end.local_rcon
	if local != null and (local.is_open() or (rcon_safe_on and local.can_reconnect())):
		return local
	var remote = front_end.remote_rcon
	if remote != null and (remote.is_open() or (rcon_safe_on and remote.can_reconnect())):
		return remote
	return null


## The log of the server this client plays on, when it can be read (H1's autosave indicator): the
## menu's own server's, or a local server's whose log names this client's bridge port; "" otherwise.
## The local one is looked for again every few seconds, not every poll.
var _local_log := ""
var _local_log_at := -100000


func _server_log() -> String:
	if front_end != null and front_end.launcher != null and front_end.launcher.is_running():
		return front_end.launcher.log_path()
	var now := Time.get_ticks_msec()
	if now - _local_log_at > 5000:
		_local_log_at = now
		_local_log = AutosaveIndicator.local_log_for(Bridge.factorio_host, Bridge.factorio_port)
	return _local_log


## The same for the indicator's job (autosave_indicator.gd LogRead): the menu's server's log, or
## "local|<port>|<log path>" for a local server's, whose head the job checks itself (no file opened here). The
## path is resolved here on the main thread (Paths/Settings are main-thread state), again every 5 s.
var _local_spec := ""
var _local_spec_at := -100000


func _server_log_spec() -> String:
	if front_end != null and front_end.launcher != null and front_end.launcher.is_running():
		return front_end.launcher.log_path()
	var now := Time.get_ticks_msec()
	if now - _local_spec_at > 5000:
		_local_spec_at = now
		_local_spec = AutosaveIndicator.local_spec(Bridge.factorio_host, Bridge.factorio_port, Paths.server_data_dir())
	return _local_spec


## Records an autosave's original save while a menu-launched server runs (Q24).
func _on_autosave_finished(autosave_name: String) -> void:
	if front_end != null and front_end.launcher != null and front_end.launcher.is_running():
		front_end.launcher.record_autosave(autosave_name)


func in_game() -> bool:
	return _game != null


## Builds the game's nodes: the world mirror and its layers, the avatar, camera, HUD, input, sound.
func start_game() -> void:
	if _game != null:
		return
	_game = Node3D.new()
	_game.name = "Game"
	StallWatchdog.mark("start_game: begin")
	_game.child_entered_tree.connect(_mark_game_part)
	Settings.in_menu = false  # the menu's 60 FPS cap off in the game
	Engine.max_fps = Settings.fps_limit()
	add_child(_game)
	move_child(_game, 0)
	_build_environment()

	world = WorldMirror.new()
	world.name = "World"
	world.sun = _sun
	_game.add_child(world)
	backdrop_recorder.world = world

	movers = MoverLayer.new()
	movers.name = "Movers"
	movers.protos = world.protos
	movers.world = world
	_game.add_child(movers)
	wagon_arms = WagonArms.new()
	wagon_arms.name = "WagonArms"
	wagon_arms.world = world
	wagon_arms.movers = movers
	_game.add_child(wagon_arms)

	PerfLog.clear()  # the performance warning's log (perf_log.gd) starts afresh with each game
	ups_governor = UpsGovernor.new()
	ups_governor.name = "UpsGovernor"
	ups_governor.changed.connect(_on_governor_changed)
	ups_governor.budget_changed.connect(Bridge.set_work_budget)
	_game.add_child(ups_governor)

	remote_fog = RemoteFog.new()
	remote_fog.name = "RemoteFog"
	_game.add_child(remote_fog)
	movers.fog = remote_fog
	pollution = Pollution.new()
	pollution.name = "Pollution"
	_game.add_child(pollution)
	god_rays = GodRays.new()
	god_rays.name = "GodRays"
	_game.add_child(god_rays)
	distant_horizon = DistantHorizon.new()
	distant_horizon.name = "DistantHorizon"
	_game.add_child(distant_horizon)
	world.dh_covers_chunk = distant_horizon.covers_chunk
	world.dh_handoff_ready = distant_horizon.handoff_ready
	distant_horizon.is_chunk_ready_cb = world.chunk_is_drawn_visible
	world.chunk_drawn.connect(_on_world_chunk_drawn)
	world.chunk_unloaded.connect(_on_world_chunk_unloaded)
	world.behind_cull.chunk_visibility_changed.connect(_on_chunk_visibility_changed)
	remote_fog.chunk_visibility_changed.connect(_on_chunk_visibility_changed)
	for arg in Switches.args():
		if arg.begins_with("--robot-probe="):
			var probe: Node = preload("res://scripts/debug/robot_probe.gd").new()
			probe.movers = movers
			probe.out_path = arg.get_slice("=", 1)
			_game.add_child(probe)
		elif arg.begins_with("--ao-probe="):
			var ao_probe: Node = preload("res://scripts/debug/ao_probe.gd").new()
			var aspec := arg.get_slice("=", 1).split("@")
			ao_probe.main = self
			ao_probe.out_path = aspec[0]
			if aspec.size() > 1:
				ao_probe.seconds = float(aspec[1])
			_game.add_child(ao_probe)
		elif arg.begins_with("--settings-probe="):
			var settings_probe: Node = preload("res://scripts/debug/settings_probe.gd").new()
			var sspec := arg.get_slice("=", 1).split("@")
			settings_probe.main = self
			settings_probe.out_dir = sspec[0]
			if sspec.size() > 1:
				settings_probe.seconds = float(sspec[1])
			_game.add_child(settings_probe)
		elif arg.begins_with("--glide-probe="):
			var glide: Node = preload("res://scripts/debug/glide_probe.gd").new()
			glide.main = self
			glide.out_path = arg.get_slice("=", 1)
			_game.add_child(glide)
		elif arg.begins_with("--belt-path-probe="):
			var belts: Node = preload("res://scripts/debug/belt_path_probe.gd").new()
			belts.main = self
			belts.out_path = arg.get_slice("=", 1)
			_game.add_child(belts)
		elif arg.begins_with("--quit-probe="):
			if get_node_or_null("QuitProbe") == null:
				var quitter: Node = preload("res://scripts/debug/quit_probe.gd").new()
				quitter.name = "QuitProbe"
				quitter.main = self
				quitter.seconds = float(arg.get_slice("=", 1))
				add_child(quitter)
		elif arg == "--mem-log" or arg.begins_with("--mem-log="):
			var mem_log: Node = preload("res://scripts/debug/mem_log.gd").new()
			if arg.contains("="):
				mem_log.every = maxf(1.0, float(arg.get_slice("=", 1)))
			_game.add_child(mem_log)
		elif arg.begins_with("--soak-probe="):
			var soak: Node = preload("res://scripts/debug/soak_probe.gd").new()
			var spec := arg.get_slice("=", 1).split("@")
			soak.main = self
			soak.out_path = spec[0]
			if spec.size() > 1:
				soak.minutes = float(spec[1])
			_game.add_child(soak)
		elif arg.begins_with("--predict-probe="):
			var predict: Node = preload("res://scripts/debug/predict_probe.gd").new()
			var pspec := arg.get_slice("=", 1).split("@")
			predict.main = self
			predict.out_path = pspec[0]
			if pspec.size() > 1:
				predict.builds = int(pspec[1])
			_game.add_child(predict)
		elif arg.begins_with("--jitter-probe="):
			var jitter: Node = preload("res://scripts/debug/jitter_probe.gd").new()
			var jspec := arg.get_slice("=", 1).split("@")
			jitter.main = self
			jitter.out_path = jspec[0]
			if jspec.size() > 2:
				jitter.stall_ms = int(jspec[1])
				jitter.stall_s = float(jspec[2])
			if jspec.size() > 3:
				jitter.repeats = maxi(1, int(jspec[3]))
			_game.add_child(jitter)
		elif arg.begins_with("--ups-probe="):
			var ups_probe: Node = preload("res://scripts/debug/ups_probe.gd").new()
			ups_probe.main = self
			ups_probe.out_path = arg.substr(arg.find("=") + 1)
			_game.add_child(ups_probe)
	remote_fog.world = world
	remote_fog.distant_horizon = distant_horizon

	belt_items = BeltItemLayer.new()
	belt_items.name = "BeltItems"
	belt_items.protos = world.protos
	belt_items.world = world
	_game.add_child(belt_items)
	belt_items.old_bridge.connect(func() -> void:
		hud.show_message("The bridge mod (%s) is older than this Zenith and sends belt items the old way: items on belts near you aren't drawn. Update the mod." % Bridge.mod_version))
	belt_lanes = BeltLaneLayer.new()
	belt_lanes.name = "BeltLanes"
	belt_lanes.protos = world.protos
	belt_lanes.world = world
	_apply_belt_distances()
	belt_lanes.cap = BeltLaneLayer.cap_of(float(Settings.get_value("graphics", "belt_updates")))
	_game.add_child(belt_lanes)
	if ups_governor != null:
		ups_governor.lanes = belt_lanes
	belt_items.lanes = belt_lanes

	ground_items = GroundItemLayer.new()
	ground_items.name = "GroundItems"
	ground_items.protos = world.protos
	_game.add_child(ground_items)

	decoratives = DecorativeLayer.new()
	decoratives.name = "Decoratives"
	decoratives.world = world
	_game.add_child(decoratives)

	arms = InserterArmLayer.new()
	arms.name = "InserterArms"
	ie_picks = IePicks.new()
	arms.protos = world.protos
	arms.world = world
	arms.belts = belt_items  # drawn at the belts' tick
	_game.add_child(arms)

	lamps = LampLayer.new()
	lamps.name = "Lamps"
	lamps.protos = world.protos
	lamps.world = world
	lamps.far_chunks = world.far_chunks
	_game.add_child(lamps)
	signal_lights = SignalLayer.new()
	signal_lights.name = "SignalLights"
	signal_lights.protos = world.protos
	signal_lights.world = world
	signal_lights.far_chunks = world.far_chunks
	signal_lights.fog = remote_fog
	_game.add_child(signal_lights)
	working_glow = WorkingGlow.new()
	working_glow.name = "WorkingGlow"
	working_glow.world = world
	working_glow.far_chunks = world.far_chunks
	_game.add_child(working_glow)
	lamps.working_glow = working_glow
	lamps.signal_lights = signal_lights

	fluids_power = FluidsPowerLayer.new()
	fluids_power.name = "FluidsPower"
	fluids_power.world = world
	_game.add_child(fluids_power)
	lamps.power = fluids_power
	combinator_displays = CombinatorDisplays.new()
	combinator_displays.name = "CombinatorDisplays"
	combinator_displays.world = world
	_game.add_child(combinator_displays)
	mine_arming = MineArming.new()
	mine_arming.name = "MineArming"
	mine_arming.world = world
	_game.add_child(mine_arming)
	beacon_lights = BeaconLights.new()
	beacon_lights.name = "BeaconLights"
	beacon_lights.world = world
	beacon_lights.fog = remote_fog
	_game.add_child(beacon_lights)
	platform_edge = PlatformEdge.new()
	platform_edge.name = "PlatformEdge"
	platform_edge.protos = world.protos
	platform_edge.world = world
	_game.add_child(platform_edge)

	wires = WireLayer.new()
	wires.name = "Wires"
	wires.world = world
	_game.add_child(wires)
	lamps.fog = remote_fog
	wires.fog = remote_fog

	ghosts = GhostLayer.new()
	ghosts.name = "Ghosts"
	ghosts.world = world
	_game.add_child(ghosts)

	predicted = Predicted.new()
	predicted.name = "Predicted"
	predicted.world = world
	_game.add_child(predicted)

	avatar = Avatar.new()
	avatar.name = "Avatar"
	avatar.world = world  # the belt step-up's stand height (stand_height.gd)
	_game.add_child(avatar)
	movers.avatar = avatar

	combat = CombatLayer.new()
	combat.name = "Combat"
	combat.world = world
	combat.movers = movers
	combat.avatar = avatar
	_game.add_child(combat)

	rig = CameraRig.new()
	rig.name = "CameraRig"
	rig.target = avatar
	decoratives.rig = rig
	if ao_zoom != null:
		ao_zoom.rig = rig
	_game.add_child(rig)
	rig.projection_changed.connect(_on_camera_projection_changed)
	Settings.set_camera_orthographic(rig.camera.projection == Camera3D.PROJECTION_ORTHOGONAL, get_tree().root)
	if ReviewShots.requested():
		var shots := ReviewShots.new()
		shots.rig = rig
		shots.avatar = avatar
		shots.game = _game
		_game.add_child(shots)
	if AnimShots.requested():
		var clip := AnimShots.new()
		clip.game = _game
		_game.add_child(clip)

	hud = Hud.new()
	hud.name = "Hud"
	_game.add_child(hud)
	hud.pointer = rig.pointer_position
	hud.screen.protos = world.protos
	hud.ui.run_command = _run_command
	hud.ui.has_rcon = _has_rcon
	if front_end != null:
		hud.ui.save_world = front_end.save_from_console
	var autosave := AutosaveIndicator.new()  # H1: while the server autosaves (its log)
	autosave.log_path = _server_log
	autosave.log_spec = _server_log_spec
	autosave.autosave_finished.connect(_on_autosave_finished)
	hud.add_child(autosave)
	hud.ui.debug_menu.main = self  # its benchmarks and tests drive the world, camera and probes
	if DebugOverlay.spike_arg_ms() > 0.0 or DebugOverlay.spike_all_arg() != "":
		hud.ui.debug_menu.start_spike_log.call_deferred()  # after the game's nodes are in, so its marks name them
	hud.ui.model.growth_heard.connect(func() -> void: world.looks.heard_growth(hud.ui.model.plant_growth))
	hud.ui.model.frozen_heard.connect(func() -> void: world.looks.heard_frozen(hud.ui.model.frozen))
	hud.ui.model.frozen_changed.connect(func(moved: Array) -> void: world.looks.heard_frozen(hud.ui.model.frozen, moved))
	remote_fog.model = hud.ui.model  # roboports reveal under the remote view's fog too (H13)
	hud.ui.model.map_changed.connect(_on_map_pollution_changed)
	hud.ui.model.map_changed.connect(remote_fog.chart_changed)
	arms.eprops = hud.ui.model.eprops  # inserters' pickup/drop vectors and hand speeds, for the swing model
	belt_items.eprops = hud.ui.model.eprops  # (G4a) inserter pickup/drop geometry and stack capacity for hsw
	movers.eprops = hud.ui.model.eprops  # worker robot speeds and low-energy multipliers, for `rb`
	movers.robot_items.ui_model = hud.ui.model

	rockets = RocketLayer.new()
	rockets.name = "Rockets"
	rockets.movers = movers
	rockets.model = hud.ui.model
	var territories := TerritoryLayer.new()
	territories.name = "Territories"
	territories.model = hud.ui.model
	_game.add_child(territories)
	demolishers = DemolisherLayer.new()
	demolishers.name = "Demolishers"
	demolishers.model = hud.ui.model
	demolishers.protos = world.protos
	_game.add_child(demolishers)
	_game.add_child(rockets)
	passing_asteroids = PassingAsteroids.new()
	passing_asteroids.name = "PassingAsteroids"
	passing_asteroids.world = world
	_game.add_child(passing_asteroids)
	collectors = CollectorLayer.new()
	collectors.name = "Collectors"
	collectors.model = hud.ui.model
	collectors.world = world
	_game.add_child(collectors)
	world.animator.collectors = collectors
	quality_marks = QualityMarks.new()
	quality_marks.name = "QualityMarks"
	quality_marks.world = world
	quality_marks.belt_items = belt_items
	quality_marks.model = hud.ui.model
	quality_marks.alt_mode = hud.ui.alt_mode
	hud.ui.alt_mode_changed.connect(func(on: bool) -> void: quality_marks.alt_mode = on)
	_game.add_child(quality_marks)
	alt_arrows = AltArrows.new()
	alt_arrows.name = "AltArrows"
	alt_arrows.world = world
	alt_arrows.model = hud.ui.model
	alt_arrows.fog = remote_fog
	alt_arrows.alt_mode = hud.ui.alt_mode
	hud.ui.alt_mode_changed.connect(func(on: bool) -> void: alt_arrows.alt_mode = on)
	_game.add_child(alt_arrows)
	var stop_labels := StopLabels.new()
	stop_labels.name = "StopLabels"
	stop_labels.world = world
	stop_labels.alt_mode = hud.ui.alt_mode
	hud.ui.alt_mode_changed.connect(func(on: bool) -> void: stop_labels.alt_mode = on)
	_game.add_child(stop_labels)
	var mod_drawings := ModDrawings.new()
	mod_drawings.name = "ModDrawings"
	mod_drawings.movers = movers
	mod_drawings.avatar = avatar
	mod_drawings.alt_mode = hud.ui.alt_mode
	hud.ui.alt_mode_changed.connect(func(on: bool) -> void: mod_drawings.alt_mode = on)
	_game.add_child(mod_drawings)
	var display_panels := DisplayPanels.new()
	display_panels.name = "DisplayPanels"
	display_panels.world = world
	display_panels.alt_mode = hud.ui.alt_mode
	hud.ui.alt_mode_changed.connect(func(on: bool) -> void: display_panels.alt_mode = on)
	_game.add_child(display_panels)

	platform_panel = PlatformPanel.new()
	platform_panel.name = "PlatformPanel"
	hud.add_child(platform_panel)
	hud.move_child(platform_panel, 0)  # under the windows, as Factorio's HUD panels are
	hud.ui.platform_panel = platform_panel  # under the minimap, top right (factorio_ui.gd layout)
	# Mech armour changes how the character is drawn (avatar.set_armor).
	var armor_changed := func() -> void:
		var item := str(hud.ui.model.stack_at("armor", 1).get("item", ""))
		if item != avatar.armor:
			avatar.set_armor(item)
	hud.ui.model.inventory_changed.connect(armor_changed)
	var color_changed := func() -> void:
		var color: Color = hud.ui.model.char_color
		avatar.set_char_color(color)
		# Every placed turret uses the local player's live colour, including old chunks.
		var linear := color.srgb_to_linear()
		RenderingServer.global_shader_parameter_set(&"f3d_turret_paint", Vector3(linear.r, linear.g, linear.b))
	hud.ui.model.logistics_changed.connect(color_changed)
	color_changed.call()
	# Other players' characters wear their armour's look too (`pl` says what each wears).
	var looks_changed := func() -> void:
		var looks := {}
		var mech_paint := {}
		for p: Dictionary in hud.ui.model.players:
			if int(p["unit"]) != 0 and str(p.get("armor", "")) != "":
				var unit := int(p["unit"])
				looks[unit] = Avatar.look_for(str(p["armor"]))
				if looks[unit] == Avatar.MECH_MODEL:
					var paint: Color = p["color"]
					mech_paint[unit] = paint.srgb_to_linear()
		movers.creatures.set_looks(looks, mech_paint)
	hud.ui.model.players_changed.connect(looks_changed)
	# Lightning rods and collectors glow where a strike lands (anim.gd).
	hud.ui.model.lightning_struck.connect(world.animator.strike)
	# And the sky flashes with each strike (the bolt itself is fx.gd's, from the same `lt`).
	var sky_flash := func(at: Vector2, _caught: bool) -> void:
		if _planet_sky != null:
			_planet_sky.strike_flash(at.distance_to(Vector2(avatar.position.x, avatar.position.z)))
	hud.ui.model.lightning_struck.connect(sky_flash)
	# Another mod's planet goes in a platform's sky once the solar system says it is one.
	hud.ui.model.space_map_changed.connect(func() -> void: space_sky.show_for(_sky_platform()))

	player_tags = PlayerTags.new()
	player_tags.name = "PlayerTags"
	player_tags.movers = movers
	player_tags.model = hud.ui.model
	_game.add_child(player_tags)

	input = PlayerInput.new()
	input.name = "Input"
	input.world = world
	input.remote_fog = remote_fog
	input.rig = rig
	input.hud = hud
	input.combat = combat
	input.avatar = avatar
	input.movers = movers
	input.ground_items = ground_items
	input.belt_items = belt_items
	input.wires = wires
	input.predicted = predicted
	# L2: builds sent, paid for. By the order of `add` and the inventory heard, so in the message itself, not
	# inventory_changed's flush at the frame's end (fix/slots-lag; `--slots-coalesce=off` as before).
	if hud.ui.model.get_script().slots_coalesce:
		hud.ui.model.inventory_arrived.connect(predicted.inventory_heard)
	else:
		hud.ui.model.inventory_changed.connect(predicted.inventory_heard)
	_game.add_child(input)
	display_panels.player = input  # its hovered panel shows its whole text
	fluids_power.input = input
	fluids_power.model = hud.ui.model
	input.pipeline_vis.fluids_power = fluids_power
	hud.ui.model.alerts_changed.connect(input.pipeline_vis.alerts_heard)

	fx = Fx.new()
	fx.name = "Fx"
	fx.world = world
	fx.decoratives = decoratives
	fx.movers = movers
	fx.combat = combat
	fx.avatar = avatar
	fx.rig = rig
	_game.add_child(fx)
	combat.stickers.weapons = fx.weapons
	turrets = TurretLayer.new()
	turrets.name = "Turrets"
	turrets.movers = movers
	turrets.fx = fx
	rockets.fx = fx
	fx.event_sounds.model = hud.ui.model
	fx.event_sounds.fluids = fluids_power
	turrets.world = world
	_game.add_child(turrets)
	world.animator.turrets = turrets
	fx.weapons.turrets = turrets  # the game's laser and tesla beams from the turrets' emitters
	world.animator.rockets = rockets
	movers.vehicles.model = hud.ui.model
	movers.vehicles.turrets = turrets
	movers.vehicles.sprites = fx.sprites
	ride = Ride.new()
	ride.name = "Ride"
	ride.avatar = avatar
	ride.rig = rig
	ride.rockets = rockets
	ride.ui = hud.ui
	ride.input = input
	_game.add_child(ride)
	StallWatchdog.mark("start_game: settings")
	_apply_game_settings()
	StallWatchdog.mark("start_game: add-ons")
	addons.game_started()
	_game.child_entered_tree.disconnect(_mark_game_part)
	var hold := clampf(Switches.value("--start-hold").to_float(), 0.0, 120.0)
	if hold > 0.0:  # a test's: the main thread stands still here, as on a PC whose first game frame takes that long
		StallWatchdog.mark("start_game: --start-hold")
		OS.delay_msec(int(hold * 1000.0))
	StallWatchdog.mark("start_game: done")


## The stall watchdog's crumb while the game is put together: the part being made ready, until the next one comes in.
func _mark_game_part(part: Node) -> void:
	StallWatchdog.mark("start_game: %s" % part.name)


## Frees the game's nodes and disconnects (the menu takes over).
func end_game() -> void:
	Settings.flush_save()
	SafeFile.finish()
	Bridge.disconnect_from()
	_welcome_sid = ""
	_welcome_gf = ""
	_early_bs.clear()
	if _game == null:
		return
	if hud != null and is_instance_valid(hud):
		hud.ui.model.flush_pedia_cache(true)
		hud.ui.map_cache.flush_disk(true)
	addons.game_ended()  # while the game's nodes are still there
	SafeFile.finish()  # what they saved
	WeatherState.clear()
	backdrop_recorder.cancel()
	backdrop_recorder.world = null
	if rig != null and rig.first_person:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if distant_horizon != null and is_instance_valid(distant_horizon):
		distant_horizon.finish_all()
	ItemModels.wait_all()  # (item models' reads on workers: never claimed for items not asked for again)
	_game.queue_free()
	_game = null
	Settings.in_menu = true  # back in the front end: the menu's FPS cap
	Engine.max_fps = Settings.fps_limit()
	world = null
	distant_horizon = null
	movers = null
	ups_governor = null
	remote_fog = null
	pollution = null
	god_rays = null
	belt_items = null
	belt_lanes = null
	ground_items = null
	decoratives = null
	arms = null
	ie_picks = null
	lamps = null
	signal_lights = null
	combinator_displays = null
	mine_arming = null
	beacon_lights = null
	platform_edge = null
	working_glow = null
	fluids_power = null
	wires = null
	ghosts = null
	predicted = null
	combat = null
	avatar = null
	rig = null
	hud = null
	platform_panel = null
	player_tags = null
	rockets = null
	passing_asteroids = null
	collectors = null
	demolishers = null
	ride = null
	quality_marks = null
	alt_arrows = null
	input = null
	fx = null
	turrets = null
	_env = null
	ao_zoom = null
	_sun = null
	sun_shadows = null
	looks = null
	LookLuts.set_sent(null)
	# The space sky belonged to the freed environment.
	space_sky = _new_space_sky()
	_space = false
	Settings.set_camera_orthographic(false, get_tree().root)
	_space_platform = 0
	_planet_sky = null
	_planet_sky_res = null


## Input to the game on or off (off while a menu covers it): walking, mining, keys.
func set_game_input(on: bool) -> void:
	if input == null:
		return
	input.set_process(on)
	input.set_process_unhandled_input(on)
	hud.ui.set_game_keys(on)
	if not on:
		Bridge.send({"t": "walk", "d": -1})
		Bridge.send({"t": "shoot", "m": -1, "x": 0, "y": 0})


func loaded_chunks() -> int:
	return world.loaded_chunk_count() if world != null else 0


## What the join's loading screen still waits for (world.gd join_left): 0 when ready to play.
func join_left() -> int:
	var left := world.join_left() if world != null else 0
	if Avatar.char_model_async and avatar != null and avatar.has_pending_model():
		left += 1
	return left


## The join's loading screen is up (front_end.gd) or gone.
func set_joining(on: bool) -> void:
	if world != null:
		world.set_joining(on)


## Factorio's UI scale keys work everywhere, in the menus too (Ctrl+= / Ctrl+- / Ctrl+0).
func _unhandled_key_input(event: InputEvent) -> void:
	if not event.is_pressed() or event.is_echo():
		return
	if _game != null and hud.ui.typing():
		return
	if event.is_action("increase_ui_scale", true):
		Settings.step_ui_scale(1)
	elif event.is_action("decrease_ui_scale", true):
		Settings.step_ui_scale(-1)
	elif event.is_action("reset_ui_scale", true):
		Settings.set_value("interface", "ui_scale", "auto")
	else:
		return
	get_viewport().set_input_as_handled()
	if _game != null:
		hud.show_message("UI scale %d%%" % roundi(Settings.chosen_ui_scale() * 100.0))


## Interface settings only the main menu reads: a change in a game applies nothing (the Esc menu's
## "Use this view as the menu backdrop" set interface/backdrop, which applied every setting again over
## every chunk, the look and the models' quality included, while the join still streamed).
const MENU_ONLY_SETTINGS := ["backdrop", "backdrop_turn", "backdrop_sounds"]
## UI-only [interface] settings applied by their own UI/world listeners without full _apply_game_settings().
const UI_ONLY_INTERFACE_SETTINGS := [
	"alt_mode", "alt_inserter_arrows", "alt_pump_arrows", "alt_machine_arrows", "alt_combinators",
	"entity_info", "alerts", "shortcut_bar", "research_progress", "show_fps_ups",
	"perf_warning", "night_vision_indicator", "night_vision_edge",
	"auto_sort_inventory", "auto_sort_containers",
	"ui_scale", "ui_skin", "pack_icons", "tooltip_delay", "message_delay",
	"mod_clicks", "mod_click_mode", "smart_belt_building", "lock_belt_straight", "paste_drag",
	"new_blueprint_in_hand", "e_confirms",
	"vehicle_brake_hold", "vehicle_driving_mode", "quality_wheel", "quick_pipette", "undo_confirm",
	"pick_ghost_cursor", "pipette_terrain", "fluid_vis", "fluid_vis_selected", "turret_radius",
	"pause_in_menu", "pause_still",
	"rail_block_vis", "train_vis_length", "zoom_to_cursor", "recipe_notifications",
	"mod_owners", "show_total_raw", "missing_network_icon", "hidden_shortcuts", "shortcut_order",
	"update_check", "update_checked_at", "update_seen", "update_seen_url", "update_skip",
]
var _apply_game_settings_calls := 0

var _syncing_look_packs := false
var defer_look_pack_sync := false
var _look_pack_sync_pending := false


func _boot_look_id() -> String:
	# A missing shader add-on falls back to Factorio. Match the packs and skin
	# to that effective look without changing the player's saved choice.
	return RunProfile.look_to_draw(Switches.args(), str(Settings.get_value("graphics", "look")))


func _sync_look_packs(look_id := "") -> void:
	if _syncing_look_packs or defer_look_pack_sync:
		return
	_syncing_look_packs = true
	var id := look_id if look_id != "" else (looks.current if is_instance_valid(looks) and looks.current != "" else _boot_look_id())
	if ModelLibrary.sync_look_packs(id, Looks.look_pack_map(), Looks.known_look_packs()):
		if world != null:
			world.models_changed([])
		if movers != null:
			movers.models_changed()
	_syncing_look_packs = false


## Applies look-paired model packs for `look_id` and invalidates world/mover models if packs changed.
func apply_look_packs_for(look_id: String) -> bool:
	_syncing_look_packs = true
	var changed := ModelLibrary.sync_look_packs(look_id, Looks.look_pack_map(), Looks.known_look_packs())
	if changed:
		if world != null:
			world.models_changed([])
		if movers != null:
			movers.models_changed()
	_syncing_look_packs = false
	return changed


## Restores saved [model_packs] order/off and active look pack ids (used when cancelling a look swap).
func restore_look_packs(order: Array, off: Array, look_pack_ids: Array[String]) -> void:
	_syncing_look_packs = true
	Settings.set_value("model_packs", "order", order.duplicate())
	Settings.set_value("model_packs", "off", off.duplicate())
	ModelLibrary.ModelPacks.set_look_pack_ids(look_pack_ids)
	ModelLibrary.apply_packs()
	if world != null:
		world.models_changed([])
	if movers != null:
		movers.models_changed()
	_syncing_look_packs = false


## Live breakdown of remaining work while swapping looks in-game or in the main menu.
func look_swap_status() -> Dictionary:
	var packs_ready := ModelLibrary.ModelPacks.is_ready()
	if world == null:
		var m := ModelLibrary.pending_count()
		return {
			"packs_ready": packs_ready,
			"models": m,
			"chunks": 0,
			"terrain": 0,
			"decoratives": 0,
			"pipelines": 0,
			"total": m + (0 if packs_ready else 1),
		}
	var ws := world.look_swap_status()
	var center: Vector2i = ws["center"]
	var models := int(ws.get("models", 0))
	var chunks_left := int(ws.get("chunks", 0))
	var terrain := int(ws.get("terrain", 0))
	var pipelines := int(ws.get("pipelines", 0))
	var decor := decoratives.pending_near(center, WorldMirror.JOIN_RINGS) if decoratives != null else 0
	var total := models + chunks_left + terrain + decor + pipelines + (0 if packs_ready else 1)
	return {
		"packs_ready": packs_ready,
		"models": models,
		"chunks": chunks_left,
		"terrain": terrain,
		"decoratives": decor,
		"pipelines": pipelines,
		"total": total,
	}


func _apply_ui_skin(look_id := "") -> void:
	var lid := look_id if look_id != "" else str(Settings.get_value("graphics", "look"))
	var setting := str(Settings.get_value("interface", "ui_skin"))
	var resolved := UiSkins.resolve(setting, lid, Looks.ui_skin_for(lid))
	Kit.set_skin(resolved)


func _on_setting_changed(section: String, key: String) -> void:
	# Game or not: the menu's model preview follows Packs' own shading too (a game's Looks settles it again).
	if section == "graphics" and key == "pack_shading":
		Looks.apply_pack_shading()
	if section == "graphics" and key == "look":
		var look_id := _boot_look_id()
		if _game == null:
			_sync_look_packs(look_id)
		_apply_ui_skin(look_id)
	if section == "graphics" and key == "look_packs" and bool(Settings.get_value("graphics", "look_packs")):
		_sync_look_packs()
	if section == "graphics" and key == "pack_tiles":
		Settings.apply_pack_tiles()
	if section == "graphics" and key == "pack_decoratives":
		ModelLibrary.ModelPacks.set_decor_on(ModelLibrary.ModelPacks.arg_on("--pack-decoratives") and bool(Settings.get_value("graphics", "pack_decoratives")))
	if section == "graphics" and key in ["decor_models", "look", "look_packs", "grass_3d"]:
		ModelLibrary.ModelPacks.set_decor_models_on(Switches.on("--decor-models", bool(Settings.get_value("graphics", "decor_models"))))
	if section == "interface" and key == "pack_icons":
		ModelLibrary.ModelPacks.set_icons_on(ModelLibrary.ModelPacks.icons_wanted(bool(Settings.get_value("interface", "pack_icons"))))
	if section == "interface" and key == "ui_skin":
		_apply_ui_skin()
	if section == "interface" and key in MENU_ONLY_SETTINGS:
		return
	if Settings.alt_toggle_fast() and section == "interface" and key in UI_ONLY_INTERFACE_SETTINGS:
		return
	if section == "graphics" and key in ["belt_distance", "belt_camera"] and is_instance_valid(belt_lanes):
		belt_lanes.debug_radius = -1
		belt_lanes.view_target = -1
		_apply_belt_distances()
		return
	if section in ["graphics", "interface", "camera"]:
		_apply_game_settings()
	if section == "graphics" and (key == "antialiasing" or key == "look"):
		Settings.apply_antialiasing(get_tree().root)
	# The upscaler and anything that changes the 3D scale apply live (FSR 2.2 takes anti-aliasing over).
	if section == "graphics" and key in UPSCALER_SETTINGS:
		Settings.apply_window_scales(get_tree().root)
		Settings.apply_antialiasing(get_tree().root)


## Graphics settings that change the 3D scaling mode, scale or sharpness (Settings.apply_window_scales).
const UPSCALER_SETTINGS := ["upscaler", "upscaler_sharpness", "render_scale", "resolution", "window_mode"]


func _on_camera_projection_changed(ortho: bool) -> void:
	Settings.set_camera_orthographic(ortho, get_tree().root)


## Zenith's clouds: the Clouds setting, unless the look in use draws its own.
## A look with passes switched on in a running game: a saved MSAA becomes SMAA (Settings.MSAA_UNDER_LOOK)
## and is applied, and a message says so; leaving one restores the configured AA right away.
func _note_look_antialiasing(_look := "") -> void:
	var switched := Settings._addons_started and Settings.switch_msaa_for_look()
	Settings.apply_antialiasing(get_tree().root)
	if switched and hud != null:
		hud.show_message("Anti-aliasing: SMAA in place of MSAA, which the look in use breaks at every edge.")


func _apply_clouds(_look := "") -> void:
	if _planet_sky != null and is_instance_valid(looks):
		_planet_sky.set_clouds(bool(Settings.get_value("graphics", "clouds")) and looks.own_clouds())


## Settings that apply to a running game: shadows, ambient occlusion, brightness, contrast and
## saturation, view distance, help, F4.
func _apply_game_settings() -> void:
	if _game == null:
		return
	_apply_game_settings_calls += 1
	var tp := Time.get_ticks_usec()
	if world != null and world.is_shot_releasing():
		_apply_render_distance()
		if world.far_chunks != null:
			world.far_chunks.enabled = bool(Settings.get_value("graphics", "merge_far"))
		world._update_subscription(0.0)
		if decoratives != null and decoratives.has_method("sweep_now"):
			decoratives.sweep_now()
	looks.lift()
	Settings.apply_environment(_env)
	Probing.add("gs_env", tp)
	tp = Time.get_ticks_usec()
	_sun.shadow_enabled = Settings.shadow_size() > 0
	if _sun.shadow_enabled:
		# Atlas, splits, distance (fitted to the view), blending and filter by quality (sun_shadows.gd).
		sun_shadows.distance_cap = clampf(float(Settings.get_value("graphics", "shadow_distance")), 0.0, 1000.0)
		sun_shadows.apply_quality(str(Settings.get_value("graphics", "shadows")))
	Settings.apply_ssao(_env)
	Probing.add("gs_shadows_ssao", tp)
	tp = Time.get_ticks_usec()
	var contact_on := bool(Settings.get_value("graphics", "contact_shading"))
	ContactShade.set_enabled(contact_on, world.chunks.values())
	Visuals.configure_sun_contact_shadows(_sun, Visuals.sscs_active() and contact_on)
	Probing.add("gs_contact", tp)
	tp = Time.get_ticks_usec()
	looks.settle(str(Settings.get_value("graphics", "look")))
	if ao_zoom != null and Looks.look_switch_reset:
		ao_zoom.reset()
	Probing.add("gs_look", tp)
	tp = Time.get_ticks_usec()
	_apply_clouds()
	Probing.add("gs_clouds", tp)
	tp = Time.get_ticks_usec()
	var lod_q := str(Settings.get_value("graphics", "lod_quality"))
	var lod_dist := float(Settings.get_value("graphics", "lod_distance"))
	ModelLods.apply_quality(lod_q, get_viewport(), lod_dist)
	BeltLods.apply_lod_quality(lod_q, lod_dist)
	BeltItemLayer.ItemCards.apply_lod_quality(lod_q, lod_dist)
	if belt_lanes != null:
		belt_lanes.apply_lod_quality(lod_q, lod_dist)
	Visuals.set_ground_relief(lod_q != "low")
	world.far_chunks.enabled = bool(Settings.get_value("graphics", "merge_far"))
	if CliffWall.set_on(bool(Settings.get_value("graphics", "cliff_wall"))):
		world.cliff_wall_changed()
	WeaponFx.set_tracers(bool(Settings.get_value("graphics", "bullet_tracers")))
	ScreenFlash.on = bool(Settings.get_value("graphics", "fullscreen_flash"))
	WeaponFx.CombatLights.set_strength(float(Settings.get_value("graphics", "combat_light_strength")))
	lamps.apply_lod_quality(lod_q, lod_dist)
	lamps.set_far_lights_enabled(bool(Settings.get_value("graphics", "far_lights")))
	signal_lights.apply_lod_quality(lod_q, lod_dist)
	signal_lights.set_far_lights_enabled(bool(Settings.get_value("graphics", "far_lights")))
	working_glow.apply_lod_quality(lod_q, lod_dist)
	var animate_cards := bool(Settings.get_value("graphics", "animate_mod_buildings"))
	if SpriteStandins.animate != animate_cards:
		SpriteStandins.animate = animate_cards
		SpriteStandins.clear()  # the cards are made again, still or moving
	Probing.add("gs_models", tp)
	tp = Time.get_ticks_usec()
	# Automatic: belt_lanes.gd moves its own cap with the room there is, under the governor's hold.
	belt_lanes.auto = int(Settings.get_value("graphics", "belt_updates")) == BeltLaneLayer.AUTO
	belt_lanes.governor = ups_governor
	Probing.add("gs_belts", tp)
	tp = Time.get_ticks_usec()
	decoratives.set_options(bool(Settings.get_value("graphics", "decoratives")), float(Settings.get_value("graphics", "decorative_density")))
	decoratives.distance = clampf(float(Settings.get_value("graphics", "decorative_distance")), 32.0, 320.0)
	decoratives.set_grass(str(Settings.get_value("graphics", "grass_3d")))
	Bridge.decoratives = decoratives.enabled
	Bridge.decorative_distance = int(decoratives.distance)
	Bridge.reveal_radius = clampi(int(Settings.get_value("graphics", "reveal_radius")), 2, 5)
	remote_fog.reveal_radius = Bridge.reveal_radius
	Bridge.mod_windows = bool(Settings.get_value("interface", "mod_windows"))
	Bridge.factorio_player = Paths.factorio_player_name()  # L13: who plays this character from Factorio
	InserterArmLayer.read_flags(Switches.args())
	IePicks.read_flags()
	Bridge.inserter_events = InserterArmLayer.hello_ie()
	Bridge.inserter_handoff = InserterArmLayer.wants_handoff()
	var show_robot_items := bool(Settings.get_value("graphics", "robot_items_3d")) and Switches.on("--robot-items")
	Bridge.robot_cargo_items = show_robot_items
	if movers != null and movers.robot_items != null:
		movers.robot_items.enabled = show_robot_items
	if movers != null and movers.robots != null:
		movers.robots.cargo_grip_enabled = show_robot_items
	Probing.add("gs_decoratives", tp)
	_apply_held()
	tp = Time.get_ticks_usec()
	if Bridge.world_ready:
		_apply_priority()
	hud.help.visible = bool(Settings.get_value("interface", "show_help"))
	hud.ui.debug_overlay = bool(Settings.get_value("interface", "debug_overlay"))
	rig.apply_settings()
	_apply_render_distance()
	Probing.add("gs_rest", tp)


## How far the ground on screen reaches from the focus, in tiles (the UPS governor's floor for the belts' distances);
## 0 without a view. In first person the ground goes on to the horizon: 96, as `focus.vr` counts it.
static func _view_reach(view: Rect2, focus: Vector2, first_person: bool) -> float:
	if view.size.x <= 0.0:
		return 0.0
	var reach := maxf(maxf(focus.x - view.position.x, view.end.x - focus.x), maxf(focus.y - view.position.y, view.end.y - focus.y))
	return minf(reach, 96.0) if first_person else reach


## Applies the Render distance: separate View distance (full) + Distant horizon (default), or, with Manual horizon
## split off, the unified Render distance + Level of detail auto-balancing, across
## real chunks (`world.view_radius`), `far_chunks`, `distant_horizon`, camera far plane, and fog scale.
func _apply_render_distance() -> void:
	var dh_cli := DistantHorizon.cli_override()
	var rd := RenderDistance.from_settings(dh_cli)
	var real_r := clampi(int(ups_governor.limit("view", float(rd["real_radius"]))), 1, WorldMirror.MAX_VIEW_RADIUS)
	world.view_radius = real_r
	if world.far_chunks != null:
		world.far_chunks.apply_lod_scale(float(rd["far_merge_scale"]))
	var eff := RenderDistance.with_governed_real(rd, real_r, dh_cli)
	if distant_horizon != null:
		distant_horizon.enabled = bool(eff["dh_enabled"])
		distant_horizon.radius_chunks = int(eff["dh_radius"])
		distant_horizon.quality = str(eff["dh_quality"])
		distant_horizon.dropoff = str(eff["dh_dropoff"])
		distant_horizon.detail_lod_enabled = bool(dh_cli["detail_lod_enabled"]) if dh_cli.has("detail_lod_enabled") else true
		distant_horizon.glow_enabled = bool(dh_cli["glow_enabled"]) if dh_cli.has("glow_enabled") else bool(Settings.get_value("graphics", "distant_horizon_glow"))
		distant_horizon.inner_chunks = mini(real_r + WorldMirror.warm_rings + DistantHorizon.LAYOUT_HYSTERESIS + 2, DistantHorizon.MASK_SIZE / 2 - 4)
		if rig != null and rig.camera != null:
			rig.camera.far = maxf(distant_horizon.desired_camera_far(), FullDetail.FAR if FullDetail.is_on() else 2000.0)
		if looks != null:
			looks.fog_distance_scale = 1.0 if (not distant_horizon.enabled or distant_horizon.radius_chunks <= 50) else clampf(50.0 / float(distant_horizon.radius_chunks), 0.12, 1.0)
	else:
		if looks != null:
			looks.fog_distance_scale = 1.0


func _apply_belt_distances() -> void:
	if belt_lanes == null or world == null:
		return
	belt_lanes.camera_enabled = bool(Settings.get_value("graphics", "belt_camera"))
	var raw_d := belt_lanes.base_belt_distance(int(Settings.get_value("graphics", "belt_distance")))
	var far_in: float = ups_governor.limit("far", float(raw_d)) if ups_governor != null else float(raw_d)
	var belt_d := clampi(int(far_in), 0, Settings.VIEW_RADIUS_MAX * 32)
	# Items move as far out as the cap allows, within the distance (an add-on may ask for less: near).
	var near_in: float = ups_governor.limit("near", float(belt_d)) if ups_governor != null else float(belt_d)
	belt_lanes.near = clampi(int(near_in), 0, BeltLaneLayer.MOVING_MAX)
	# Past it, out to the real chunks drawn, lanes show what they last carried (--far-belt-items=off: none).
	belt_lanes.distance = BeltLaneLayer.far_distance(belt_d, world.view_radius)


## Every distance and rate the bridge works for in the game's tick, under the player's own setting
## while the UPS governor holds it back (ups_governor.gd): what a governor step changes. A step used
## to apply every setting again (_apply_game_settings: the look, environment, shadows, clouds, contact
## shading over every chunk, the models' quality...): a 2.5 s frame once a join at -62,-26, when the
## governor stepped down while the world was still loading. --governor-apply=all does that still.
func _apply_held() -> void:
	var tp := Time.get_ticks_usec()
	var held := ups_governor
	_apply_render_distance()
	_apply_belt_distances()
	belt_lanes.cap = BeltLaneLayer.cap_of(held.limit("updates", BeltLaneLayer.cap_wanted(float(Settings.get_value("graphics", "belt_updates")))))
	belt_lanes.updates_hold = held.limit("updates", BeltLaneLayer.UNLIMITED)
	belt_lanes.smooth = bool(Settings.get_value("graphics", "belt_smooth")) and held.limit("smooth", 1.0) >= 1.0
	# (--belt-fullsim) The governor's first steps: the simulated radius past the draw window (1: all of it).
	belt_lanes.fs_ups_hold = held.limit("fullsim", 1.0)
	Probing.add("gs_held_belts", tp)
	tp = Time.get_ticks_usec()
	world.set_focus_radius(clampi(int(held.limit("entity", float(Settings.get_value("graphics", "entity_radius")))), 16, Settings.VIEW_RADIUS_MAX * 32))
	hud.ui.map_cache.refresh_scale = held.limit("map", 1.0)
	Bridge.set_update_rate(int(held.limit("rate", 0.0)))
	Settings.fps_hold = int(held.limit("fps", 0.0))
	Engine.max_fps = Settings.fps_limit()
	Probing.add("gs_held_rest", tp)


## The governor stepped (ups_governor.changed).
func _on_governor_changed() -> void:
	if _game == null:
		return
	if Settings.arg_value("--governor-apply=") == "all":
		_apply_game_settings()
	else:
		_apply_held()


## Screenshots saved so far (--screenshot): reading the frame back and encoding the PNG stalls that
## frame half a second, which --stutter-probe marks (`shot`) so tools leave those frames out.
static var screenshots := 0


## --depth-cost: from <start> s, depth off and on in turns of <half> s, <cycles> times each; the
## renderer's measured GPU time averaged over each turn (its first 0.5 s left out), one line a turn
## and a summary: `[depth-cost] off|on gpu <ms> frames <n>`.
func _depth_cost(start: float, half: float, cycles: int) -> void:
	var vp := get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp, true)
	await get_tree().create_timer(start, true, false, true).timeout
	var sums := {false: [], true: []}
	for c in cycles * 2:
		var on := c % 2 == 1
		Visuals.set_terrain_param(&"brick_depth", on)
		var t0 := Time.get_ticks_msec()
		var total := 0.0
		var n := 0
		while Time.get_ticks_msec() - t0 < int(half * 1000.0):
			await get_tree().process_frame
			if Time.get_ticks_msec() - t0 >= 500:
				total += RenderingServer.viewport_get_measured_render_time_gpu(vp)
				n += 1
		var avg := total / maxi(n, 1)
		sums[on].append(avg)
		print("[depth-cost] %s gpu %.3f frames %d" % ["on" if on else "off", avg, n])
	var off_a: Array = sums[false]
	var on_a: Array = sums[true]
	off_a.sort()
	on_a.sort()
	print("[depth-cost] median off %.3f on %.3f diff %.3f ms" % [off_a[off_a.size() / 2], on_a[on_a.size() / 2], on_a[on_a.size() / 2] - off_a[off_a.size() / 2]])


func _depth_on_later(delay: float) -> void:
	await get_tree().create_timer(delay, true, false, true).timeout
	Visuals.set_terrain_param(&"brick_depth", true)


func _save_screenshot_later(path: String, delay: float) -> void:
	await get_tree().create_timer(delay, true, false, true).timeout
	# A still picture shows nothing moving: belts drawn without their motion smear.
	BeltBlur.sharp_frames(4)
	# --clean-shot: just the world, for model screenshots (the character stands on the model).
	if Switches.has("--clean-shot") and _game != null:
		Input.mouse_mode = Input.MOUSE_MODE_HIDDEN
		InterfaceState.set_hidden(&"clean_shot", true, get_tree())  # the icons over entities too
		hud.visible = false
		avatar.visible = false
		await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var err := get_viewport().get_texture().get_image().save_png(path)
	screenshots += 1
	print("screenshot %s: %s" % [path, error_string(err)])


## --full-shot: a screenshot through the add-on host, as F12 in the Cinematic camera takes one.
func _full_shot_later(spec: String) -> void:
	var options := {}
	if spec.contains(","):
		var wh := spec.get_slice(",", 1).split("x")
		spec = spec.get_slice(",", 0)
		if wh.size() == 2:
			options["size"] = Vector2i(int(wh[0]), int(wh[1]))
	var delay := 10.0
	if spec.contains("@"):
		delay = float(spec.get_slice("@", 1))
		spec = spec.get_slice("@", 0)
	await get_tree().create_timer(delay, true, false, true).timeout
	if addons != null:
		print("full-shot: %s" % addons.screenshot(spec if spec != "" else null, options))


var _came_from_factorio := false


## Started by Ctrl+F9 in Factorio: joining a big save takes a while, so the window comes forward
## at once with its loading screen, or the key looks dead meanwhile. Factorio stays as it is until
## the welcome (it is minimised then), in case Zenith can't join.
func _forward_while_joining() -> void:
	if not Switches.has("--from-factorio") or DisplayServer.get_name() == "headless":
		return
	await get_tree().process_frame
	await get_tree().process_frame
	if not _came_from_factorio:
		GameSwap.show_client(false)


## A server on another PC: its mods' graphics are read from this PC's copies (mod_files.gd: Factorio's own
## mods folder, or --factorio-mods=<folder>), which a server elsewhere doesn't share. Said once a game,
## once the bridge's list of mods has been looked for here: their buildings without a copy are drawn as
## stand-ins (or not at all).
var _mods_told := ""


## The bridge mod and Zenith are released together. An older mod passes over the commands it doesn't know without
## a word (PROTOCOL.md "Versions"), so say once which of the two to update. Nothing for a version that isn't x.y.z
## (the mock server's). `--version-note=off`: not said.
var _version_told := ""


func _tell_bridge_version(say: Callable) -> void:
	var waited := 0
	while not Bridge.world_ready and waited < 3600:  # behind the loading screen nobody would read it
		await get_tree().process_frame
		waited += 1
	var mod: String = Bridge.mod_version
	var ours := str(ProjectSettings.get_setting("application/config/version", ""))
	if mod == _version_told or Switches.value("--version-note") == "off":
		return
	for v: String in [mod, ours]:
		var p := v.split(".")
		if p.size() != 3 or not (p[0].is_valid_int() and p[1].is_valid_int() and p[2].is_valid_int()):
			return
	var order := preload("res://scripts/addons/addon_loader.gd").compare_versions(mod, ours)
	if order == 0:
		return
	_version_told = mod
	if order < 0:
		say.call("The Zenith Bridge mod in this game (%s) is older than this Zenith (%s): update the mod, or some things will do nothing." % [mod, ours])
	else:
		say.call("The Zenith Bridge mod in this game (%s) is newer than this Zenith (%s): update Zenith, or some things will not be shown." % [mod, ours])


func _tell_missing_mods() -> void:
	var waited := 0
	while not ModFiles.is_ready() and waited < 600:
		await get_tree().process_frame
		waited += 1
	if _game == null or not ModFiles.is_ready():
		return
	var missing: PackedStringArray = ModFiles.missing_mods()
	var key := ",".join(missing)
	if missing.is_empty() or key == _mods_told:
		return
	_mods_told = key
	var names := ", ".join(missing.slice(0, 5)) + (" and %d more" % (missing.size() - 5) if missing.size() > 5 else "")
	print("The server's mods not found on this PC (%d): %s. Looked in: %s" % [missing.size(), ", ".join(missing), ", ".join(ModFiles.mods_dirs())])
	hud.show_message("The server is on another PC and %d of its mods aren't on this one (%s): what they add is drawn without their graphics. Install them in Factorio here, or copy the server's mods folder and start Zenith with --factorio-mods=<folder>." % [missing.size(), names])


## Settings > Graphics > Give the server the CPU first (`--server-first=on|off`, on): with the server on
## this PC (connected to 127.0.0.1, localhost or ::1; not a server on another PC through its relay, which
## takes nothing from this PC's cores), the client's process runs at below-normal priority
## from the welcome on, so Factorio's tick gets a core first whenever every core is busy. Measured on
## the owner's 4-core PC at -62,-26 (tmp_ups probe, docs/RUNNING.md): the join's first 75 s (the bridge's
## first load, the client's chunks and movers; Godot's main thread at 85% of a core, the four cores at 90%)
## ran the game at 34 UPS median at normal priority and 56 below; steady 59-60 either way, the client's
## frame rate unchanged (60, vsync). Hold 60 UPS then steps the bridge down less during the join.
## Elsewhere renice. Windows: a hidden PowerShell sets the process's PriorityClass. It was wmic, which
## current Windows 11 no longer has: the setting did nothing there and the log said it had (the 0.2.0
## baseline: the client stayed AboveNormal; set below normal by hand, the bridge took about 1 ms less a
## tick and the game ran 58.5 UPS instead of 56.3). PowerShell takes a few hundred milliseconds to start,
## so it isn't waited for: its answer is read from its pipe a few times a second, and the log says what
## Windows reports once it has. Off puts back the class the process had before (Godot's own, AboveNormal
## on that PC), else Normal. A change of the setting while one runs waits for it.
## Windows' class on the low side is Normal since fix/load-stall (`--server-first-class=normal|below`, server_first.gd):
## BelowNormal starved the client's threads while Factorio loaded a save on busy cores (loads stood 5-52 s).
var _priority_low := false
var _priority_job := {}  # the PowerShell asked (OS.execute_with_pipe), {} when none runs
var _priority_was := ""  # the class Windows reported before the first change ("": not known yet)
## What Windows last reported ("" before an answer, "failed" when it couldn't be set): for probes.
var priority_class := ""
const PRIORITY_ANSWER_MSEC := 15000


func _apply_priority() -> void:
	var want := bool(Settings.get_value("graphics", "server_first")) and Settings.arg_value("--server-first=") != "off" \
		and Bridge.server_on_this_pc()
	if want == _priority_low:
		return
	_priority_low = want
	if OS.get_name() == "Windows":
		if _priority_job.is_empty():
			_set_priority_windows()
		return
	OS.create_process("renice", ["-n", "5" if want else "0", "-p", str(OS.get_process_id())], false)
	print("server on this PC: the client's process priority %s (Settings > Graphics > Give the server the CPU first)"
		% ("below normal" if want else "back to normal"))


func _restore_boot_priority() -> void:
	if not boot_priority_lowered:
		return
	boot_priority_lowered = false
	if boot_priority_was != "" and _priority_was == "":
		_priority_was = boot_priority_was
	boot_priority_was = ""
	if DisplayServer.get_name() == "headless":
		return
	_priority_low = false
	if OS.get_name() == "Windows":
		if _priority_job.is_empty():
			_set_priority_windows()
		return
	OS.create_process("renice", ["-n", "0", "-p", str(OS.get_process_id())], false)


## Asks Windows for the priority class _priority_low says, then again if the setting changed meanwhile.
func _set_priority_windows() -> void:
	var low := _priority_low
	# (fix/load-stall) Normal, not BelowNormal: below Normal the client starved while Factorio loaded (server_first.gd).
	var target := ServerFirst.low_class(Settings.arg_value("--server-first-class=")) if low \
		else (_priority_was if _priority_was != "" else "Normal")
	# One line back: "ok <class before> <class now>" or "error <why>".
	var script := ("try { $p = Get-Process -Id %d -ErrorAction Stop; $was = $p.PriorityClass; $p.PriorityClass = '%s'; "
		+ "$p.Refresh(); 'ok {0} {1}' -f $was, $p.PriorityClass } catch { 'error ' + $_.Exception.Message }") \
		% [OS.get_process_id(), target]
	var job := OS.execute_with_pipe("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", script], false)
	if job.is_empty():
		priority_class = "failed"
		print("server on this PC: PowerShell couldn't be started, so the client's process priority stays as it is "
			+ "(Settings > Graphics > Give the server the CPU first)")
		return
	_priority_job = job
	print("server on this PC: asking Windows for the client's process priority %s (Settings > Graphics > Give the server the CPU first)" % target)
	var pid := int(job.get("pid", -1))
	var io: FileAccess = job.get("stdio")
	var started := Time.get_ticks_msec()
	var out := ""
	while true:
		if not is_inside_tree():
			if pid >= 0 and OS.is_process_running(pid):
				Programs.stop(pid)
			_priority_job = {}
			return
		await get_tree().create_timer(0.25, true, false, true).timeout
		if not is_inside_tree():
			if pid >= 0 and OS.is_process_running(pid):
				Programs.stop(pid)
			_priority_job = {}
			return
		var running := OS.is_process_running(pid)
		# (Non-blocking pipe: "" means nothing more yet. Read once more after it ended, for what it left.)
		for _i in 16:
			var line := io.get_line() if io != null else ""
			if line == "":
				break
			out += line
		if not running:
			break
		if Time.get_ticks_msec() - started > PRIORITY_ANSWER_MSEC:
			Programs.stop(pid)
			out = "error no answer in %d s" % (PRIORITY_ANSWER_MSEC / 1000)
			break
	_priority_job = {}
	var parts := out.strip_edges().split(" ", false)
	if parts.size() >= 3 and parts[0] == "ok":
		if _priority_was == "":
			_priority_was = parts[1]
		priority_class = parts[2]
		print("server on this PC: the client's process priority is %s (was %s)%s" % [parts[2], parts[1],
			"" if parts[2] == target else ", not the %s asked for" % target])
	else:
		priority_class = "failed"
		var why := out.strip_edges().trim_prefix("error ").strip_edges()
		print("server on this PC: the client's process priority couldn't be set to %s: %s" % [target,
			why if why != "" else "PowerShell said nothing (exit code %d)" % OS.get_process_exit_code(pid)])
	if is_inside_tree() and _priority_low != low:
		_set_priority_windows()


## A welcome from another world than the last one (`same_save` false): what was held back, shown or
## remembered for that world goes. The same world (a reconnect, a resync) keeps it all.
static func forget_last_world(same_save: bool, ui, governor) -> void:
	if same_save:
		return
	if ui != null:
		if ui.alerts != null:
			ui.alerts.new_world()
		if ui.map_view != null:
			ui.map_view.new_world()
		if ui.mod_gui != null:
			ui.mod_gui.new_world()
	if governor != null:
		governor.reset("another world")
	Bridge.work_budget = {}  # (the last world's load report: not busy until this one says so)
	Bridge.work_budget_msec = 0


func _on_welcome(msg: Dictionary) -> void:
	_bridge_bs.on_welcome()
	_bridge_perf.on_welcome()
	if _game == null:
		return
	_apply_priority()
	if not Bridge.server_on_this_pc():
		_tell_missing_mods()
	_tell_bridge_version(hud.show_message)
	# Started by Ctrl+F9 in Factorio (server/factorio-with-zenith.ps1): come to the front over it.
	if Switches.has("--from-factorio") and not _came_from_factorio:
		_came_from_factorio = true
		GameSwap.show_client(bool(Settings.get_value("factorio", "minimize_factorio")))
	# A new handshake: keep map & chunk caches on same-save reconnects/respawns, and reload
	# Factoriopedia's cached static index/pages by mod-graphics fingerprint (`gf`).
	var sid := str(msg.get("sid", ""))
	var gf := str(msg.get("gf", ""))
	var same_save := sid != "" and sid == _welcome_sid and gf != "" and gf == _welcome_gf
	if Bridge.replay_fresh_welcome:
		# (tools/belt_truth.py --session shared: the recording again in this client: a first welcome's reset, as a new client's)
		Bridge.replay_fresh_welcome = false
		same_save = false
	_welcome_sid = sid
	_welcome_gf = gf
	hud.ui.model.new_welcome(msg, same_save)
	hud.ui.model.clip_in.on_welcome()
	# (A resync's welcome can come while the remote view looks at another surface, which it keeps.)
	if not same_save or int(msg.get("si", 0)) != hud.ui.model.viewed_si:
		hud.ui.model.viewed_si = 0
	if distant_horizon != null:
		distant_horizon.finish_all()
	if not same_save:
		hud.ui.map_cache.reset()
		world.reset()
	else:
		world.reset(false, int(msg.get("si", -1)), true)
	hud.ui.model.forget_frozen()
	world.surface_index = int(msg.get("si", -1))
	if distant_horizon != null:
		distant_horizon.configure(sid, maxi(1, int(msg.get("si", 1))), null)
	world.replay_dec = decoratives.handle
	movers.reset()
	wagon_arms.reset()
	if hud != null:
		hud.ui.model.robot_cargo.clear()
		hud.ui.model.robot_cargo_rev += 1
	belt_items.reset()
	_early_bs.clear()
	belt_lanes.reset()
	ground_items.reset()
	decoratives.reset()
	arms.reset()
	signal_lights.reset()
	working_glow.reset()
	fluids_power.reset()
	combinator_displays.reset()
	mine_arming.reset()
	beacon_lights.reset()
	platform_edge.reset()
	wires.reset()
	ghosts.reset()
	remote_fog.reset(msg)
	if same_save:
		pollution.set_surface(world.surface_index, true)
	else:
		pollution.configure(sid, world.surface_index)
	predicted.reset()
	combat.reset()
	fx.reset()
	turrets.reset()
	rockets.reset()
	passing_asteroids.reset()
	collectors.reset()
	quality_marks.reset()
	hud.reset()
	forget_last_world(same_save, hud.ui, ups_governor)
	if input != null:
		input.welcomed(same_save, Bridge.world_rewound)
	avatar.unit = int(msg.get("u", 0))
	_viewing_away = false
	avatar.heard_me = false  # the character's state is known again from its first `me` (api.character)
	movers.puppet_unit = avatar.unit
	avatar.snap_to(Vector2(int(msg.get("x", 0)), int(msg.get("y", 0))) / 256.0)
	rig.global_position = avatar.global_position
	world.set_focus(avatar.ground_position())
	hud.ui.model.set_character_surface(int(msg.get("si", 0)))
	hud.ui.model.forget_mod_shortcuts()
	hud.ui.model.goal_changed.emit({})
	if not same_save:
		hud.ui.map_cache.configure_disk(sid, int(msg.get("si", 0)), gf)
	platform_panel.reset()
	# From the start, not only after a trip: launches on other planets aren't drawn on this one.
	rockets.surface = str(msg.get("surface", ""))
	var pf := int(msg.get("pf", 0))
	platform_panel.surface_changed(pf, str(msg.get("planet", "")))
	_space_platform = pf
	_planet_sky.set_planet(str(msg.get("planet", "nauvis")))
	fx.set_planet(str(msg.get("planet", "nauvis")), pf > 0)
	_set_space(pf > 0)
	if hud != null and hud.ui != null and hud.ui.has_method("on_surface_arrived"):
		hud.ui.on_surface_arrived(world.surface_index)
	if same_save and not _space and hud.ui.model.shown_surface() == world.surface_index:
		pollution.sync_map_pollution(hud.ui.model.map_pollution)
	var mode := "server" if msg.get("mp", false) else "single-player"
	hud.show_message("Connected to Factorio (%s, surface %s)" % [mode, str(msg.get("surface", "?"))])


## The character is on another surface now (a space platform or back): drop the world, keep
## the prototypes, inventory and the rest of the UI, and let the world subscribe around it again.
func _on_surface(msg: Dictionary) -> void:
	world.reset(true, int(msg.get("si", -1)), false, false)
	hud.ui.model.forget_frozen()
	world.surface_index = int(msg.get("si", -1))
	if distant_horizon != null:
		distant_horizon.reset_surface(maxi(1, int(msg.get("si", 1))), world.protos if Bridge.world_ready else null, FarChunks._bakes)
	movers.reset()
	wagon_arms.reset()
	if hud != null:
		hud.ui.model.robot_cargo.clear()
		hud.ui.model.robot_cargo_rev += 1
	belt_items.reset()
	belt_lanes.reset()
	ground_items.reset()
	decoratives.reset(true)  # the ids stay: no `dprotos` for a surface
	arms.reset()
	signal_lights.reset()
	working_glow.reset()
	fluids_power.reset()
	combinator_displays.reset()
	mine_arming.reset()
	beacon_lights.reset()
	platform_edge.reset()
	wires.reset()
	ghosts.reset()
	remote_fog.reset(msg)
	pollution.set_surface(world.surface_index, true)
	predicted.reset()
	combat.reset()
	fx.reset()
	turrets.reset(true)  # the bridge still sends the game's beams (`pj`)
	rockets.reset()
	passing_asteroids.reset()
	rockets.surface = str(msg.get("surface", ""))
	collectors.reset()
	quality_marks.reset()
	hud.screen.close_local()
	hud.set_mining(-1)
	var at := Vector2(int(msg.get("x", 0)), int(msg.get("y", 0))) / 256.0
	# `view`: the remote view looks at another surface; the character stays where it is, unseen.
	var viewing := int(msg.get("view", 0)) == 1
	var was_viewing := _viewing_away
	avatar.visible = not viewing
	_viewing_away = viewing
	hud.ui.model.viewed_si = int(msg.get("si", 0)) if viewing else 0
	if not viewing:
		hud.ui.model.set_character_surface(int(msg.get("si", 0)))
	# The player left this view while it came: the map, the camera and the message stay with where they are.
	var late: bool = hud.ui.surface_late(world.surface_index)
	if viewing:
		if not late:
			hud.ui.model.set_map_surface(int(msg.get("si", 0)))
		world.set_focus(at)
	else:
		avatar.snap_to(at)
		# Riding a pod the camera follows the ride (ride.gd), which fades over the change.
		if not ride.riding() and not late:
			rig.global_position = avatar.global_position
		world.set_focus(avatar.ground_position())
	var pf := int(msg.get("pf", 0))
	if not viewing:
		platform_panel.surface_changed(pf, str(msg.get("planet", "")))
	_space_platform = pf
	_planet_sky.set_planet(str(msg.get("planet", "nauvis")))
	fx.set_planet(str(msg.get("planet", "nauvis")), pf > 0)
	_set_space(pf > 0)
	if hud != null and hud.ui != null and hud.ui.has_method("on_surface_arrived"):
		if not viewing and not late and not ride.riding() and hud.ui.has_method("view_lost"):
			hud.ui.view_lost(world.surface_index)
		hud.ui.on_surface_arrived(world.surface_index)
	if not _space and hud.ui.model.shown_surface() == world.surface_index:
		pollution.sync_map_pollution(hud.ui.model.map_pollution)
	if not late and not (was_viewing and not viewing and hud.ui.map_open()):
		hud.show_message("Now on %s" % (str(msg.get("surface", "?")) if pf > 0 else LocaleNames.space_location(str(msg.get("planet", msg.get("surface", "?"))))))


func _on_map_pollution_changed(chunk: Vector2i) -> void:
	if pollution == null or world == null or hud == null or _space:
		return
	var m = hud.ui.model
	if m != null and m.shown_surface() == world.surface_index:
		pollution.ingest_chart_pollution(chunk, float(m.map_pollution.get(chunk, 0)))


const MAIN_ROUTE_MASK := 0x7f
const MAIN_FLAG_FX := 1 << 8
const MAIN_FLAG_SI_MATCH := 1 << 9
const MAIN_FLAG_HAS_TECH := 1 << 10
const MAIN_FLAG_MND_BELT := 1 << 11
const MAIN_FLAG_IS_LOD_EXACT := 1 << 12
const MAIN_FLAG_HAS_POL := 1 << 13
const MAIN_FLAG_HAS_K := 1 << 14
const MAIN_FLAG_HAS_RF := 1 << 15
const MAIN_FLAG_HAS_S := 1 << 16


func _on_message(msg: Dictionary) -> void:
	if _game == null:
		return
	if avatar != null and avatar.vehicle != 0 and str(msg.get("t", "")) == "dead":
		avatar.left_by_death()
		movers.driven = 0
	var code: int = _hot_native().classify_main_message(msg, world.surface_index)
	if (code & MAIN_FLAG_FX) != 0:
		fx.handle(msg)  # first: it looks up entities and movers before they are removed
	match code & MAIN_ROUTE_MASK:
		1:  # me
			if msg.has("csi"):
				hud.ui.model.character_moved(int(msg["csi"]))
			avatar.update_from(ride.handle_me(msg))
			movers.puppet_unit = avatar.unit
			movers.driven = avatar.vehicle
			movers.avatar_pos = avatar.position
			hud.set_mining(avatar.mining)
			hud.set_health(avatar.health, avatar.max_health)
			hud.set_shield(int(msg.get("sd", 0)), int(msg.get("msd", 0)))
			hud.ui.death_screen.alive()
		2:  # mv
			movers.handle(msg)
		3:  # rb
			if Bridge.world_ready:
				movers.handle_robots(msg)
		42:  # tr
			movers.handle_trains(msg)
			hud.ui.model.handle(msg)
		# Live state is sent at once, but on a real game the prototype dictionaries take several
		# ticks to arrive; an item drawn before its name is known would never get its icon.
		4:  # bs
			if Bridge.world_ready:
				if not _early_bs.is_empty():
					var early := _early_bs
					_early_bs = []
					for m: Dictionary in early:
						belt_items.handle(m)
				belt_items.handle(msg)
			elif _early_bs.size() < EARLY_BS_MAX and Settings.arg_value("--belt-early-bs=") != "off":
				_early_bs.append(msg)
		5:  # hsw
			if Bridge.world_ready:
				if not _early_bs.is_empty():
					var early_hsw := _early_bs
					_early_bs = []
					for m: Dictionary in early_hsw:
						belt_items.handle(m)
				belt_items.handle(msg)
			elif BeltItemLayer.Job.verify_hand and _early_bs.size() < EARLY_BS_MAX and Settings.arg_value("--belt-early-bs=") != "off":
				_early_bs.append(msg)
		6:  # bi
			if Bridge.world_ready:
				belt_items.handle(msg)
		7:  # bfar
			if Bridge.world_ready:
				belt_lanes.handle(msg)
		8:  # ih
			if Bridge.world_ready:
				arms.handle(msg)
		9:  # ie
			if Bridge.world_ready:
				var iem: Dictionary = ie_picks.expand(msg) if ie_picks != null else msg
				arms.handle_events(iem)
				if InserterArmLayer.wants_handoff() or BeltItemLayer.Job.verify_hand:
					belt_items.handle(iem)
		10:  # gi
			if Bridge.world_ready:
				ground_items.handle(msg)
		11:  # dprotos
			decoratives.handle(msg)
		12:  # dec
			decoratives.handle(msg)
			world.keep_dec(msg)
		13:  # iuse
			decoratives.handle(msg)  # the tiles items lay: floors nothing grows on
			hud.ui.model.handle(msg)
		14:  # hp
			combat.handle_health(msg)
		15:  # tf
			turrets.handle_fire(msg)
		16:  # ts
			turrets.handle_states(msg)
			fx.weapons.prewarm_fights()  # turrets in view: their effects made before the first shot
			movers.creatures.prewarm()
		17:  # acol
			collectors.handle(msg)
		18:  # pj
			turrets.handle_projectiles(msg)  # fx.gd's weapon_fx.gd draws them too (fx.handle above)
		19:  # shot, gf
			pass  # fx.gd (weapon_fx.gd) draws them
		20:  # died
			combat.handle_died(msg)
			var dead = world.protos.entity(int(msg.get("p", 0)))
			if dead != null:
				var cause: Variant = Vector3(int(msg["cx"]) / 256.0, 0.0, int(msg["cy"]) / 256.0) if msg.has("cx") and msg.has("cy") else null
				var dt := str(msg.get("dt", ""))
				var dmg := int(msg.get("dmg", 0))
				var src := str(msg.get("src", ""))
				movers.creatures.died_at(dead.name, Vector3(int(msg.get("x", 0)) / 256.0, 0.0, int(msg.get("y", 0)) / 256.0), cause, dt, int(msg.get("u", 0)), dmg, src)
		21:  # en
			movers.creatures.handle_attacks(msg)
			fx.weapons.prewarm_fights()
			movers.creatures.prewarm()
		22:  # guns
			hud.set_guns(int(msg.get("sel", 1)), Wire.array(msg.get("l")), int(msg.get("v", 0)))
			avatar.set_guns(int(msg.get("sel", 1)), Wire.array(msg.get("l")), int(msg.get("v", 0)))
		23:  # fl, pw, ht
			if Bridge.world_ready:
				fluids_power.handle(msg)
		24:  # mnd
			if Bridge.world_ready:
				world.mined(msg)
				hud.ui.mined(msg)
				if (code & MAIN_FLAG_MND_BELT) != 0:
					_belt_change(msg, "del")
		25:  # pku
			if Bridge.world_ready:
				for at in PickUp.ground_spots(msg):
					ground_items.take(at)
				var takes := PickUp.belt_takes(msg)
				if not takes.is_empty():
					belt_items.handle(takes)
					belt_items.v2_pku(msg)
				hud.ui.picked(msg)
		26:  # surface
			_on_surface(msg)
		27:  # raise
			GameSwap.show_client(bool(Settings.get_value("factorio", "minimize_factorio")))
		28:  # cov
			if (code & MAIN_FLAG_SI_MATCH) != 0:
				remote_fog.handle(msg)
		29:  # pol
			if (code & MAIN_FLAG_SI_MATCH) != 0:
				pollution.handle(msg)
		30:  # pols
			if (code & MAIN_FLAG_SI_MATCH) != 0:
				pollution.handle_sparse(msg)
		31:  # lodm, lodr, lod
			if (code & (MAIN_FLAG_IS_LOD_EXACT | MAIN_FLAG_HAS_POL | MAIN_FLAG_SI_MATCH)) == (MAIN_FLAG_IS_LOD_EXACT | MAIN_FLAG_HAS_POL | MAIN_FLAG_SI_MATCH) and not _space:
				pollution.ingest_chart_pollution(Vector2i(int(msg.get("cx", 0)), int(msg.get("cy", 0))), float(msg.get("pol", 0)))
			if distant_horizon != null:
				distant_horizon.handle(msg)
		32:  # plat
			platform_panel.handle(msg)
			if (code & MAIN_FLAG_HAS_K) != 0:
				space_sky.spin.heard(float(msg["k"]), Wire.array(msg.get("days")))
			space_sky.show_for(_sky_platform())
		33:  # sky
			_sky_daytime = int(msg.get("d", 0)) / 1000.0
			_sky_darkness = int(msg.get("n", 0)) / 1000.0
			_always_day = int(msg.get("ad", 0)) == 1
		34:  # inv
			hud.set_inventory(Wire.array(msg.get("l")))
		35:  # recipes
			hud.ui.model.handle(msg)  # (puts a long list's parts together)
		36:  # gui
			hud.screen.handle(msg)
		37:  # msg
			if (code & MAIN_FLAG_HAS_TECH) != 0:
				hud.ui.model.handle({"t": "rdone", "l": [[str(msg["tech"]), 0]], "k": msg.get("k", 0)})
			else:
				var said := str(msg.get("text", ""))
				var refused: Array = Wire.array(msg.get("pm"))  # what the player's permission group doesn't allow
				if not refused.is_empty():
					said = LocaleNames.refused_actions(said, refused)
					if "remote_view_surface" in refused:
						hud.ui.view_refused()
				# (`said` stays the bridge's English: heard_message knows it by that)
				var shown: String = said if not refused.is_empty() else LocaleNames.said(msg)
				var refusal: bool = (code & MAIN_FLAG_HAS_S) != 0 and str(msg.get("s", "")) != ""  # a refusal has a sound
				if refusal:
					hud.show_refusal(shown)
					ActionSounds.refuse_sound(str(msg["s"]), (code & MAIN_FLAG_HAS_RF) != 0, said)
				else:
					hud.show_message(shown)
				if input != null:
					input.heard_message(said, "begin_mining" in refused)  # issue #24: "Out of reach" stops the swing
		38:  # eprops
			movers.planes.sent_again()
			hud.ui.model.handle(msg)
			world.fluid_ports_from(hud.ui.model.eprops)  # machines' connections, for pipe covers (pipe_covers.gd)
		39:  # del
			if not hud.ui.model.handle(msg):
				_belt_change(msg, "del")
				world.handle(msg)
		40:  # add
			if not hud.ui.model.handle(msg):
				_belt_change(msg, "add")
				if predicted != null:
					predicted.heard_add(msg.get("e"))  # L2: the build it answers is made
				world.handle(msg)
		_:
			if msg.get("t") == "ef":
				# (--belt-v2-edge-flow) the runs of the lanes leading out of the square (belt_v2_adapter.gd route_ef)
				if Bridge.world_ready:
					belt_items.v2_ef(msg)
			elif msg.get("t") == "sk":
				combat.stickers.handle(msg)
			elif msg.get("t") == "vc":
				movers.handle_colors(msg)
			elif msg.get("t") == "crp":
				movers.creatures.handle_remains(msg, world.protos)  # stumps and corpses from before
			elif msg.get("t") == "gl":
				hud.screen.handle_list(msg)
			elif msg.get("t") == "ptd" or msg.get("t") == "pej":
				platform_edge.handle(msg)
			elif not hud.ui.model.handle(msg):  # UI data (scripts/ui/factorio/ui_model.gd)
				world.handle(msg)


## (K22) A belt taken away (`del`, `mnd`) or built (`add`, not a ghost): the belt layer takes a removed belt's lanes
## and the items it drew on them away in its next job, unless a belt is built on its tile meanwhile (a fast-replace:
## the game keeps the items, the bridge's `bs` hands them to the new lanes).
func _belt_change(msg: Dictionary, t: String) -> void:
	var info: PackedInt32Array = _hot_native().extract_belt_change(msg, t == "del")
	if info.is_empty() or info[0] == 0:
		return
	if info[0] == 1:
		var p = world.protos.entity(info[2])
		if p != null and InserterArmLayer.BELT_TYPES.has(p.type):
			belt_items.belt_removed(info[1], info[3], info[4])
		elif p != null and p.type == "inserter":
			belt_items.inserter_removed(info[1])
		return
	var q = world.protos.entity(info[1])
	if q != null and InserterArmLayer.BELT_TYPES.has(q.type):
		belt_items.belt_built(info[2], info[3])


func _on_connection_lost() -> void:
	if hud == null:
		return
	hud.show_message("Lost connection to Factorio")
	hud.set_mining(-1)


func _process(delta: float) -> void:
	if (_look_pack_sync_pending or ModelLibrary._pending_apply_packs) and ModelLibrary.ModelPacks.is_ready():
		if _look_pack_sync_pending:
			_look_pack_sync_pending = false
			# The player may have changed looks while the packs were loading.
			_sync_look_packs()
		if ModelLibrary._pending_apply_packs:
			ModelLibrary._pending_apply_packs = false
			ModelLibrary.apply_packs()
			if world != null:
				world.models_changed([])
			if movers != null:
				movers.models_changed()
	if _game == null:
		return
	if hud != null:
		hud.ui.model.flush_pedia_cache(false)
		_bridge_bs.update(hud.ui.model, Bridge.world_ready)
		_bridge_perf.update(hud.ui.model, Bridge.world_ready)
	var char_focus := rig.focus_point()
	var cam_lod := ViewPriority.lod_by_camera(rig)
	var vr_rect: Rect2 = belt_items._view_rect()
	world.set_view_half_radius(int(_hot_native().compute_view_half_radius(vr_rect)))
	world.set_focus(char_focus)
	movers.avatar_pos = avatar.position
	# Gates open for the character, not for the focus an add-on's camera moves (anim.gd, --gate-open=old).
	world.animator.character_at = avatar.ground_position() if avatar.unit != 0 and not _viewing_away else Vector2.INF
	world.lod_by_camera = cam_lod
	ContactShade.update_anchor(char_focus, not cam_lod)
	ContactShade.cull_chunks(get_viewport().get_camera_3d(),
		get_viewport().get_visible_rect().size.y * maxf(get_viewport().scaling_3d_scale, 1.0))
	BeltItemLayer.ItemCards.update_contact_anchor(Vector3(char_focus.x, 0.0, char_focus.y), not cam_lod)
	belt_lanes.focus = char_focus
	belt_lanes.loaded_square = belt_items.call(&"loaded_square") if belt_items.has_method(&"loaded_square") else belt_items.covered()
	var map_is_open: bool = hud != null and (bool(hud.ui.map_open()) or (hud.ui.space_map != null and bool(hud.ui.space_map.is_open())))
	var first_person: bool = rig != null and bool(rig.first_person)
	if ups_governor != null and ups_governor.set_view_reach(_view_reach(vr_rect, char_focus, first_person)):
		_apply_belt_distances()
	if belt_lanes.step_view_radius(delta, get_viewport().get_camera_3d(), char_focus, world.view_radius, first_person, map_is_open):
		_apply_belt_distances()
	# An add-on's camera, first person, the remote view: the models go to what that camera sees.
	belt_items.view_led = ViewPriority.camera_led(rig)
	if movers != null and movers.robot_items != null:
		movers.robot_items.view_led = belt_items.view_led
		movers.robot_items.char_focus = char_focus
	# Remote coverage and normal exploration have separate masks.
	world.set_remote_view(hud.ui.remote)
	remote_fog.await_chart(Bridge)
	remote_fog.update(hud.ui.remote, char_focus, _space)
	if not map_is_open:
		remote_fog.refresh_frontier(world.animator.character_at, delta)
	var tm := Time.get_ticks_usec() if Probing.on else 0  # (--stutter-probe: main_* parts in world.gd's prof)
	_update_sky(delta)
	tm = _main_prof("main_sky", tm)
	space_sky.advance(delta, _space, _sun)
	passing_asteroids.update(_sky_platform() if _space else {}, delta, Bridge.silent_msec() > PassingAsteroids.SILENT_MSEC)
	tm = _main_prof("main_planet", tm)
	_sync_sky_view()
	tm = _main_prof("sky_view", tm)
	var atmo := _planet_sky.atmosphere()
	var look_clouds := looks.cloud_source()
	if not look_clouds.is_empty():
		atmo.merge(look_clouds, true)
	atmo["ambient_color"] = _env.ambient_light_color if _env != null else Color(0.75, 0.78, 0.82)
	atmo["space"] = _space
	atmo["scene_light"] = looks.scene_now
	if not _space and _planet_sky.state.has("table_gain"):
		atmo["day_left"] = SceneLight.left
	tm = _main_prof("main_sky", tm)
	pollution.update(char_focus, _sky_darkness, delta, atmo)
	tm = _main_prof("main_pollution", tm)
	god_rays.update(atmo, pollution.strength())
	tm = _main_prof("main_godrays", tm)
	if distant_horizon != null:
		distant_horizon.set_pollution_far(pollution.far_texture(), pollution.far_rect(), pollution.far_version())
		if Bridge.world_ready and distant_horizon.enabled and distant_horizon.radius_chunks > 0:
			distant_horizon.ensure_palette_and_cache(world.protos, FarChunks._bakes)
			distant_horizon.refresh_palette_if_needed(world.protos, FarChunks._bakes, delta)
		var dh_cam := get_viewport().get_camera_3d() if is_inside_tree() else null
		if dh_cam == null and rig != null:
			dh_cam = rig.camera
		if distant_horizon.enabled and distant_horizon.radius_chunks > 0:
			var min_far := distant_horizon.desired_camera_far()
			if dh_cam != null and dh_cam.far < min_far:
				dh_cam.far = min_far
			if rig != null and rig.camera != null and rig.camera.far < min_far:
				rig.camera.far = min_far
		var dh_night := clampf(_darkness / 0.85, 0.0, 1.0)
		if _planet_sky.forced_daytime >= 0.0:
			dh_night = clampf(PlanetSky.darkness_at(_planet_sky.forced_daytime) / 0.85, 0.0, 1.0)
		var dh_hide_ok := false
		if world != null:
			var dh_vp := get_viewport() if is_inside_tree() else null
			dh_hide_ok = not world.remote_view and not ModelLods.full_detail \
				and (world.behind_cull == null or not world.behind_cull.other_view_open()) \
				and not (dh_vp != null and dh_vp.use_xr)
		remote_fog.set_horizon(_env.background_color)
		distant_horizon.exploration_map = remote_fog.exploring()
		distant_horizon.update(dh_cam, _env.background_color, dh_night, _space,
			Vector3.INF if cam_lod else Vector3(char_focus.x, 0.0, char_focus.y), dh_hide_ok)
	tm = _main_prof("main_dh", tm)
	_status_timer += RealTime.delta(delta)  # (goes on under a paused menu)
	if _status_timer >= 0.5:
		_update_status(_status_timer)
		_status_timer = 0.0
	tm = _main_prof("main_status", tm)
	# Headless runs have no HUD to look at, so the status goes to stdout instead.
	_log_timer += RealTime.delta(delta)
	if _headless and _log_timer >= 5.0:
		_log_timer = 0.0
		print(hud.status.text.replace("\n", " | "))


## (--stutter-probe, Probing.on) The time since `t0` to world.gd's prof as `key` (the spike log's parts);
## returns now, the next part's start.
func _main_prof(key: String, t0: int) -> int:
	if not Probing.on or world == null:
		return 0
	if t0 > 0:  # (0: the probe started part-way through this frame)
		world._prof(key, t0)
	return Time.get_ticks_usec()


## --ups-overlay[=note]: the game's UPS (as the F4 line measures it) in big bold type at the top left, for recording
## B-roll; the note, if given, under it. Off unless asked for, there or in the debug menu (its Tests tab).
var ups_overlay_on := Settings.has_arg("--ups-overlay") or Settings.has_arg("--ups-overlay=")
var _ups_label: Label = null
var _ups_note: Label = null
var _ups_times := PackedFloat64Array()  # real seconds
var _ups_ticks := PackedFloat64Array()  # the server tick then (past 2^24: 64-bit, not a Vector2)


func _ups_overlay() -> void:
	if _ups_label != null:
		_ups_label.get_parent().visible = ups_overlay_on
		if not ups_overlay_on:
			return
	if _ups_label == null:
		if not ups_overlay_on:
			return
		var Kit = load("res://scripts/ui/factorio/kit.gd")
		var k := get_viewport().get_visible_rect().size.y / 1080.0  # sized for the window: big on a 4K screen too
		var layer := CanvasLayer.new()
		layer.layer = 120
		add_child(layer)
		_ups_label = Label.new()
		_ups_label.label_settings = LabelSettings.new()
		_ups_label.label_settings.font = Kit.font("bold")
		_ups_label.label_settings.font_size = int(96 * k)
		_ups_label.label_settings.outline_size = int(18 * k)
		_ups_label.label_settings.outline_color = Color(0.05, 0.05, 0.05, 0.9)
		_ups_label.position = Vector2(56, 120) * k
		layer.add_child(_ups_label)
		var note := Settings.arg_value("--ups-overlay=")
		if note != "":
			_ups_note = Label.new()
			_ups_note.label_settings = LabelSettings.new()
			_ups_note.label_settings.font = Kit.font("semibold")
			_ups_note.label_settings.font_size = int(40 * k)
			_ups_note.label_settings.font_color = Color(1.0, 0.9, 0.75)
			_ups_note.label_settings.outline_size = int(12 * k)
			_ups_note.label_settings.outline_color = Color(0.05, 0.05, 0.05, 0.9)
			_ups_note.position = Vector2(62, 250) * k
			_ups_note.text = note
			layer.add_child(_ups_note)
	if not Bridge.world_ready:
		_ups_label.text = ""
		_ups_times.clear()
		_ups_ticks.clear()
		return
	# Ticks over the last 2 s of real time: steadier than the F4 line's half-second reading, and never above 60 (it is
	# for recordings at game speed 1, where a reading over 60 is only arrival jitter between two readings).
	var now := Time.get_ticks_msec() / 1000.0
	var ups_res: Array = _hot_native().ups_window_step(now, float(Bridge.newest_tick), _ups_times, _ups_ticks)
	var ups := float(ups_res[0])
	_ups_times = ups_res[1] as PackedFloat64Array
	_ups_ticks = ups_res[2] as PackedFloat64Array
	if ups < 0.0:
		return
	_ups_label.text = "%.1f UPS" % ups
	# Factorio's own colours: green holding 60, orange slipping, red well under.
	_ups_label.label_settings.font_color = Color(0.49, 0.77, 0.42) if ups >= 58.5 else (Color(0.95, 0.6, 0.18) if ups >= 45.0 else Color(0.9, 0.3, 0.25))


func _update_status(elapsed: float) -> void:
	var packets: int = Bridge.stats["packets"]
	var rate := (packets - _packets_before) / elapsed
	_packets_before = packets
	# The newest tick read, not the last handled (Bridge.newest_tick): handling runs behind at a low frame rate.
	var tick := Bridge.newest_tick
	if _tick_before >= 0 and tick >= _tick_before:
		var ups := (tick - _tick_before) / elapsed
		_ups = lerpf(_ups, ups, 0.5) if _ups > 0.0 else ups
	_tick_before = tick
	_ups_overlay()
	if Bridge.bind_error != OK:
		hud.status.text = "Can't open UDP port %d. Is another client already running?" % Bridge.listen_port
	elif not Bridge.connected and Bridge.via_relay:
		hud.status.text = "Waiting for Factorio through the relay at %s:%d (%s)\nOn that PC: the server with --enable-lua-udp and the factorio-3d-bridge mod, and python3 server/relay.py --lan (see docs/RUNNING.md, \"Server on another PC\"; its password: --relay-password-file=<file>)" % [Bridge.factorio_host, Bridge.factorio_port, Bridge.relay_status()]
	elif not Bridge.connected:
		hud.status.text = "Waiting for Factorio on %s:%d\nStart it with --enable-lua-udp %d and the factorio-3d-bridge mod (see docs/RUNNING.md)" % [Bridge.factorio_host, Bridge.factorio_port, Bridge.factorio_port]
	elif not Bridge.world_ready:
		hud.status.text = "Connected. Loading prototypes..."
	else:
		hud.status.text = "tick %d · %d chunks · %d entities · %d moving · %d on belts · %d on the ground · %d arms · %d lamps lit · %d wires · %d ghosts · %d packets/s · %d gaps · %d datagrams lost · %.1f UPS · %d FPS\nhealth %d · crafting %d · %s" % [
			Bridge.server_tick, world.loaded_chunk_count(), world.entity_count(), movers.count(), belt_items.count(), ground_items.count(), arms.count(), lamps.lit_count(), wires.span_count(), ghosts.ghost_count(),
			int(rate), int(Bridge.stats["gaps"]), int(Bridge.loss["lost"]), _ups, int(Engine.get_frames_per_second()), avatar.health, avatar.craft_queue, fx.status()]
		var held := ups_governor.status()
		if held != "":
			hud.status.text += "\n" + held
		var merged := world.far_chunks.status()
		if merged != "":
			hud.status.text += "\n" + merged
		if world.held_count() > 0:
			hud.status.text += "\n%d chunks held past the view (api.world.hold_chunks)" % world.held_count()


func _build_environment() -> void:
	var env := Environment.new()
	_planet_sky = PlanetSky.new()
	_planet_sky.name = "Sky"
	_game.add_child(_planet_sky)
	StallWatchdog.mark("start_game: sky resource")
	_planet_sky_res = Sky.new()
	_planet_sky_res.sky_material = _planet_sky.sky_material
	# Reflections only need a rough picture of the sky, refreshed a little each frame.
	_planet_sky_res.radiance_size = Sky.RADIANCE_SIZE_32
	_planet_sky_res.process_mode = Sky.PROCESS_MODE_INCREMENTAL
	env.background_mode = Environment.BG_SKY
	env.sky = _planet_sky_res
	env.background_color = Color(0.55, 0.62, 0.68)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.75, 0.78, 0.82)
	env.ambient_light_energy = 0.6
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	StallWatchdog.mark("start_game: SSAO")
	Settings.apply_ssao(env)
	StallWatchdog.mark("start_game: environment")
	_env = env
	var world_env := WorldEnvironment.new()
	world_env.environment = env
	_game.add_child(world_env)
	ao_zoom = AoZoom.new()
	ao_zoom.name = "AoZoom"
	ao_zoom.env = env
	ao_zoom.rig = rig
	ao_zoom.process_priority = 100  # after the looks and the sky have set this frame's environment
	_game.add_child(ao_zoom)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50.0, -30.0, 0.0)
	sun.light_energy = 1.1
	sun.shadow_enabled = true
	# Under Godot's 0.1 and 2.0 a belt (0.25 tiles tall), a pipe or a rail cast a thinned shadow or
	# none: the depth bias scales with the shadow map's depth range, a few tenths of a tile here. These
	# keep low things' shadows without acne on the models' and items' tops (measured on a 0.25-tile box
	# at 8 and 30 tiles, with and without the Cinematic look's soft shadows).
	sun.shadow_bias = SUN_SHADOW_BIAS
	sun.shadow_normal_bias = SUN_SHADOW_NORMAL_BIAS
	sun.directional_shadow_max_distance = 150.0
	_game.add_child(sun)
	_sun = sun
	sun_shadows = SunShadows.new()
	sun_shadows.name = "SunShadows"
	sun_shadows.sun = sun
	sun_shadows.start_with(str(Settings.get_value("graphics", "shadows")))
	_game.add_child(sun_shadows)
	looks = Looks.new()
	looks.shadows = sun_shadows
	_game.add_child(looks)
	looks.look_changed.connect(_apply_clouds)
	looks.look_changed.connect(_note_look_antialiasing)
	looks.look_changed.connect(_sync_look_packs)
	if Looks.look_switch_reset:
		looks.look_releasing.connect(ao_zoom.release)
		looks.look_changed.connect(ao_zoom.reset)
	looks.attach(env, sun)


## The platform whose sky the 3D view draws: the one shown on screen (whether the character is
## on board or looking at it in the remote view), or {} on a planet.
func _sky_platform() -> Dictionary:
	if _space_platform <= 0 or platform_panel == null:
		return {}
	return platform_panel.platforms.get(_space_platform, {})


## Space behind a platform, or the planet's sky.
func _set_space(on: bool) -> void:
	_space = on
	if on:
		_env.sky = space_sky.sky
		space_sky.start(_sky_platform())
	else:
		_env.sky = _planet_sky_res


func _new_space_sky() -> SpaceSky:
	var out := SpaceSky.new()
	out.is_planet = _is_planet
	return out


## Whether the solar system (`smap`) lists `location` as a planet. Until it has come it is asked
## for once, and the sky is drawn again when it arrives.
func _is_planet(location: String) -> bool:
	var model = hud.ui.model
	for loc: Dictionary in model.space_locations:
		if loc["name"] == location:
			return loc["type"] == "planet"
	if model.space_locations.is_empty() and not _asked_space_map:
		_asked_space_map = true
		model.request_space_map()
	return false


func _on_world_chunk_drawn(c: Vector2i) -> void:
	if distant_horizon == null:
		return
	var cv = world.chunks.get(c)
	if cv == null or not cv.revealed:
		return
	if cv.visible:
		distant_horizon.set_chunk_loaded(c, true, false, DistantHorizon.MASK_GRACE_FRAMES)
	if distant_horizon.enabled and distant_horizon.radius_chunks > 0 and Bridge.world_ready:
		if cv.tile_ids.size() == WorldMirror.CHUNK * WorldMirror.CHUNK:
			distant_horizon.bake_world_chunk(c.x, c.y, world.chunk_rev(c), cv.tile_ids, cv.entities, world.protos, world.far_around(c))


func _on_world_chunk_unloaded(c: Vector2i) -> void:
	if distant_horizon == null:
		return
	if world != null and world.is_shot_releasing():
		distant_horizon.set_chunk_loaded(c, false)
		return
	var cv = world.chunks.get(c) if world != null else null
	if cv != null and cv.tile_ids.size() == WorldMirror.CHUNK * WorldMirror.CHUNK and Bridge.world_ready:
		distant_horizon.prepare_unload_takeover(c, world.chunk_rev(c), cv.tile_ids, cv.entities, world.protos, world.far_around(c))
	else:
		distant_horizon.prepare_unload_takeover(c)


func _on_chunk_visibility_changed(c: Vector2i, drawn: bool) -> void:
	if distant_horizon == null:
		return
	if not drawn:
		distant_horizon.set_chunk_loaded(c, false)
	elif world != null and world.chunk_is_drawn_visible(c):
		distant_horizon.set_chunk_loaded(c, true, false, DistantHorizon.MASK_GRACE_FRAMES)


## Eases towards the game's time of day (it only arrives once a second) and lights the scene
## for it: the sun's height and colour, ambient light and sky, the character's light, lamps.
func _update_sky(delta: float) -> void:
	# A screenshot's moment: the time of day and the sky stand still.
	if MomentHold.on:
		delta = 0.0
	var has_forced := _planet_sky.forced_daytime >= 0.0
	var forced_d := _planet_sky.forced_daytime if has_forced else 0.0
	var forced_k := PlanetSky.darkness_at(forced_d) if has_forced else 0.0
	var sky_res: Vector3 = _hot_native().sky_step(_daytime, _darkness, _sky_daytime, _sky_darkness, delta, has_forced, forced_d, forced_k)
	_daytime = sky_res.x
	_darkness = sky_res.y
	var night := sky_res.z
	_planet_sky.twilight = looks.twilight()
	_planet_sky.sky_twilight = looks.sky_twilight()
	_planet_sky.noon_yaw = looks.noon_yaw(PlanetSky.YAW_NOON)
	# (The planet's own table only with the planet's own sky: --sky= shows another.)
	LookLuts.set_sent(null if _planet_sky.is_forced() else hud.ui.model.planet.get("lut"))
	var table_day := PlanetSky.table_daytime(_daytime, _darkness, not has_forced and (_always_day or (_darkness < 0.01 and bool(hud.ui.model.planet.get("always_day", false)))))
	_planet_sky.table_light = looks.table_light(_planet_sky.planet, table_day, _space)
	var ts := Time.get_ticks_usec() if Probing.on else 0  # (--stutter-probe: sky_* parts of main_sky)
	var tq := Time.get_ticks_usec()
	WeatherState.advance(delta, _space)
	ts = _main_prof("sky_weather", ts)
	Probing.add("skx_weather", tq)
	tq = Time.get_ticks_usec()
	_planet_sky.apply(_env, _sun, _daytime, night, delta, _space)
	ts = _main_prof("sky_planet", ts)
	Probing.add("skx_planet", tq)
	tq = Time.get_ticks_usec()
	# Night vision equipment: Factorio's turns on past half darkness while it has power and lifts
	# the night with its colour lookup (a brighter, greener picture). The look adds it before the debug
	# menu's sliders, so Ambient energy 0 holds with it on.
	var nv_on := bool(hud.ui.model.grid("char").get("night_vision", false)) and _darkness >= 0.5
	_night_vision = move_toward(_night_vision, 1.0 if nv_on else 0.0, delta * 2.0)
	looks.night_vision = _night_vision
	ts = _main_prof("sky_nv", ts)
	looks.apply(_daytime, night, _planet_sky.planet, _space, _planet_sky.state)
	SceneLight.update(_planet_sky._p, _planet_sky.state, night, _space, looks.lamp_day_put)
	ts = _main_prof("sky_looks", ts)
	Probing.add("skx_looks", tq)
	tq = Time.get_ticks_usec()
	_night_vision_feedback(nv_on)
	avatar.set_night(night)
	var wx_now: Dictionary = WeatherState.state if (WeatherState.active and not _space) else {}
	movers.set_night(VehicleLights.screen_night(night, wx_now))
	ts = _main_prof("sky_night", ts)
	lamps.darkness = _darkness
	working_glow.darkness = _darkness
	lamps.focus = rig.focus_point()
	lamps.day_source = looks
	signal_lights.darkness = _darkness
	signal_lights.focus = lamps.focus
	Probing.add("skx_rest", tq)


## Night vision's feedback: the equipment's own activate / deactivate sound when it switches (from the
## prototype's data, played at the character on the Effects bus, so the sound settings apply), and the edge
## and icon following `_night_vision`. `_nv_was` starts unknown, so a join with it already on is silent.
var _nv_was := -1


func _night_vision_feedback(nv_on: bool) -> void:
	hud.set_night_vision(_night_vision)
	if _nv_was >= 0 and (_nv_was == 1) != nv_on and NightVisionOverlay.sound_enabled():
		var def: Variant = fx.steps.night_vision_sound(nv_on)
		if def != null:
			fx.sfx.play_def(def, avatar.global_position, "Effects")
	_nv_was = 1 if nv_on else 0


## A screenshot drawn off screen at a size of its own (addon_host.gd): its camera and size for the
## sky shaders while it is drawn, so an orthographic sky fits its shape.
var shot_camera: Camera3D
var shot_size := Vector2.ZERO


## The camera, for the sky shaders (sky_view.gdshaderinc): under an orthographic camera Godot's sky
## rays come out nearly 180° wide, so the shaders are given the real orientation and field of view
## (owner's C13). The planet below a platform stays put (space_sky.gdshader's planet_dir, F4).
func _sync_sky_view() -> void:
	var cam := get_viewport().get_camera_3d()
	var size := get_viewport().get_visible_rect().size
	if shot_camera != null and is_instance_valid(shot_camera):
		cam = shot_camera
		size = shot_size
	if cam == null:
		return
	for m: ShaderMaterial in [_planet_sky.sky_material, _space_material]:
		if m != null:
			SpaceSky.see_through(m, cam, size)
