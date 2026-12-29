extends CanvasLayer
## The game's front end, like Factorio's: the main menu over a live 3D scene (Continue, Single
## player → New game / Load game, Multiplayer → Host new game / Host saved game / Connect to
## address, Settings, Mods, Add-ons, Model packs, About, Exit), the saves (date, preview; Load, Delete), the map
## generator (map_generator_window.gd), starting the headless server (server_launcher.gd) with
## Factorio-style progress, connecting the bridge, the in-game Esc menu (Resume, Save game, Save
## as, Load game, Settings, Add-ons, Model packs, Exit to menu, Quit game), the settings window, the mods list
## (mods_window.gd), the add-ons (addons_window.gd) and the credits.
##
## main.gd creates it. With --factorio-port / --port (or other options that only make sense in a
## game) the menu is skipped and main.gd connects straight away, as before; Esc still opens the
## in-game menu.
##
## Debug options (after `--`), for screenshots and tests:
##   --menu=worlds|new[:tab]|host|connect|hybrid|single|multi|mods|addons[:id]|about|settings[:tab]|progress
##     opens that page at start; esc opens the in-game menu once a game (launched, or direct) is
##     running, save-as its Save as window, settings[:tab] (in a game) its Settings window
##   --menu-launch=<save name or path>   start that save as Load would
##   --play-in-place=<path>   the same with --save-mode=in-place, whatever the setting says
##   --menu-new=<name>[:<preset>[:<seed>]]   create a map and start it, as New game would (the
##     map generator's remembered settings when the preset is "last")
##   --menu-connect=<host:port>   connect as Connect to address would (the mock server, a running bridge)
##   --menu-host=<save name>[:<port>]   host that save on the network, as Multiplayer → Host would
##   --menu-preview   the map generator (--menu=new) asks Factorio for its preview at once
##   --menu-esc-after=<s>   once in the game that long, open the Esc menu (screenshots)
##   --menu-save-after=<s>   once in the game that long, save as the Esc menu's Save game does
##   --menu-save-as=<name>   ... with Save as under that name instead
##   --menu-exit-after=<s>   once in the game that long, exit to the menu (saving)
##   --menu-quit-after-exit   then quit (end-to-end tests)
##   --perf-test[=quick|default|extensive]   the performance test (perf_test.gd): without a mode its
##     choice opens; with one it runs at once and Zenith quits when it ends (exit code 0, 2 when a
##     test gave no numbers, 1 when it stopped), printing where the results file is. Dev builds only
##     (Settings.dev_tools()): a public download says so and quits with exit code 3

const Workers := preload("res://scripts/world/workers.gd")
const RealTime := preload("res://scripts/util/real_time.gd")
const ExitGuard := preload("res://scripts/menu/exit_guard.gd")
const QuitTrace := preload("res://scripts/menu/quit_trace.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const UiSounds := preload("res://scripts/ui/factorio/ui_sounds.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const SettingsWindow := preload("res://scripts/menu/settings_window.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const BugReport := preload("res://scripts/menu/bug_report.gd")
const UpdateCheck := preload("res://scripts/menu/update_check.gd")
const Switches := preload("res://scripts/switches.gd")
const ServerLauncher := preload("res://scripts/menu/server_launcher.gd")
const SaveFiles := preload("res://scripts/menu/save_files.gd")
const WorldMods := preload("res://scripts/menu/world_mods.gd")
const WorldSave := preload("res://scripts/menu/world_save.gd")
const CombineWindow := preload("res://scripts/menu/combine_window.gd")
const WorldFacts := preload("res://scripts/menu/world_facts.gd")
const MenuBackground := preload("res://scripts/menu/menu_background.gd")
const MenuWarmup := preload("res://scripts/menu/menu_warmup.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const ColorFilter := preload("res://scripts/menu/color_filter.gd")
const MapGen := preload("res://scripts/menu/map_gen.gd")
const MapGeneratorWindow := preload("res://scripts/menu/map_generator_window.gd")
const ModsWindow := preload("res://scripts/menu/mods_window.gd")
const ModChoices := preload("res://scripts/menu/mod_choices.gd")
const AddonsWindow := preload("res://scripts/menu/addons_window.gd")
const ModelPacksWindow := preload("res://scripts/menu/model_packs_window.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const Looks := preload("res://scripts/world/looks.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const BackdropRecorder := preload("res://scripts/menu/backdrop_recorder.gd")
const BackdropList := preload("res://scripts/menu/backdrop_list.gd")
const BACKDROP_TIP := "What the main menu shows behind it: Zenith's own space platform, or one of the views you recorded in your games; whether its camera turns and whether it is heard"
const BACKDROP_RECORD_TIP := "Record this spot as it is now (the camera's view and a few seconds of what moves) and show it behind the main menu"
const MODEL_PACKS_TIP := "Which 3D models Zenith draws: the packs in use and their order, and a pack for any one model"
const AddonRequests := preload("res://scripts/addons/addon_requests.gd")
const GameSwap := preload("res://scripts/menu/game_swap.gd")
const Rcon := preload("res://scripts/menu/rcon.gd")
const NetAddress := preload("res://scripts/net/net_address.gd")
const RelayDoor := preload("res://scripts/net/relay_door.gd")
const MenuPause := preload("res://scripts/menu/menu_pause.gd")
const IntroMessage := preload("res://scripts/menu/intro_message.gd")
const Controls := preload("res://scripts/player/controls.gd")
const PerfTest := preload("res://scripts/menu/perf_test.gd")
const StallWatchdog := preload("res://scripts/debug/stall_watchdog.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")

## Zenith's version, from the project settings (application/config/version, the same as the mod's
## info.json: tools/release/package.py checks the two agree).
static var VERSION := "Zenith %s" % str(ProjectSettings.get_setting("application/config/version", "(development build)"))
## Zenith's logo, made by David (Vasillo); assets/branding/ has the other versions. Not under the
## GPL: a fork may delete the folder, and the menu then shows the name instead.
const LOGO_PATH := "res://assets/branding/logo.png"
const CREDITS := "Factorio © Wube Software. Its graphics, sounds and fonts are read from your own Factorio install, not shipped with Zenith."
const CONNECT_TIMEOUT_MSEC := 30000
## The world counts as loaded once this many chunks are drawn (or a few seconds after "ready").
const READY_CHUNKS := 9
const READY_GRACE_MSEC := 6000
## Then the screen stays while the chunks round the character are built with every model and the
## models' pipelines compiled (world.gd join_left, pipeline_warm.gd): a first draw of a model froze
## a frame for 0.2-0.9 s in play. At most this long after "ready"; `--join-warm=off` skips it.
const WARM_GRACE_MSEC := 25000
const LOOK_SWAP_GRACE_MSEC := 20000
## On a start that compiled shaders the screen stays on after that while the renderer makes what only the world
## draws (a frame of 5.7 s about 6 s after the join on a GTX 1070): at least SETTLE_MIN, then until no pipeline was
## compiled and no frame was long for SETTLE_QUIET, never past SETTLE_MAX. Once a run; warm starts don't wait;
## `--join-settle=off` skips it.
const SETTLE_MIN_MSEC := 10000
const SETTLE_QUIET_MSEC := 3000
const SETTLE_MAX_MSEC := 30000
const SETTLE_LONG_FRAME_MSEC := 250

enum State { MENU, BUSY, CONNECTING, PLAYING }

var _settle_since := 0
var _settle_quiet_since := 0
var _settle_last := 0
var _settle_pipes := 0

## main.gd: start_game(), end_game(), set_game_input(on), loaded_chunks(), hud.
var main: Node
var launcher := ServerLauncher.new()
## Worlds played in place: the copy, saving it back and what is asked first (docs/SAVES-IN-PLACE.md).
var world_save := WorldSave.new()
## Zenith's own worlds into a folder among Factorio's saves.
var combine := CombineWindow.new()
## Single player stands still while the Esc menu is open.
var menu_pause := MenuPause.new()
var intro_message := IntroMessage.new()
## What is written down about each world for the launcher (world_facts.gd).
var world_facts := WorldFacts.new()
var state := State.MENU
## How the current game was reached: "launched" (our server), "address" or "direct".
var session := ""
var session_address := ""
## RCON of a server on another PC, through its relay (server/relay.py --rcon-port), when the Connect
## dialog was given its password: what pausing needs there (main.gd _has_rcon). Closed with the game.
var remote_rcon: Rcon = null
## Direct TCP RCON to a local or LAN Factorio server (default 127.0.0.1:34198), auto-detected from
## server/data/rcon-password.txt or passed via --rcon-port / --rcon-password / Connect dialog.
var local_rcon: Rcon = null

const DEFAULT_LOCAL_RCON_PORT := 34198

var _root := Control.new()
var _page: Control = null
var _overlays: Array[Control] = []
var _update_check: Node  # update_check.gd, made once the menu opens
var _update_button: Button
var _update_popup: Control
var _background: Node3D = null
var _menu_warm: Node3D = null  # menu_warmup.gd: the dark menu after the boot screen's Skip
var _sfx: Node = null
var _progress: Dictionary = {}  # "root", "label", "bar", "cancel" while a progress window shows
var _look_swap: Dictionary = {}
var _look_swap_token := 0
var _esc_menu: Control = null
## A backdrop recording from the Esc menu is under way (backdrop_recorder.gd).
var _recording_backdrop := false
## The recording's entry in the list once it is done: {"id", "name", "taken"} (backdrop_list.gd).
var _backdrop_entry := {}
## Seconds till the open Esc menu's backdrop button is checked again (greyed while the join loads).
var _backdrop_button_check := 0.0
var _settings: Control = null
var _settings_search_ui: Dictionary = {}
var _settings_close := Callable()
var _connect_started := 0
## The connect wait counts only time the client ran (each frame's gap capped at CONNECT_STEP_MSEC): a
## client stuck for seconds (a first start compiling shaders, a heavy world build) doesn't use up
## CONNECT_TIMEOUT_MSEC while the bridge's answer waits in the socket, and the launched server stays up.
const CONNECT_STEP_MSEC := 250
var _connect_waited := 0
var _connect_last := 0
var _ready_since := 0
var _saves: Array = []
## The folder the load screen shows: {} for the top (every root), else {"source", "dir", "root"}.
var _worlds_dir := {}
var _selected := -1
var _exit_after := -1.0
var _save_after := -1.0
var _esc_after := -1.0
var _quit_after_exit := false
var _played_seconds := 0.0
## The saves page's purpose: "load" (play it here) or "host" (open it to the network).
var _worlds_mode := "load"
## The open Load/Host game control: _page from the main menu, or an overlay when opened in-game (Q25).
var _worlds_root: Control = null
var _worlds_in_game := false
## Load game's "Sync mods with save" (Factorio's words): the save with exactly its own mods, without
## those turned on in the Mods window. Off each time the page opens.
var _sync_with_save := false


static func _load_direct() -> bool:
	return Switches.on("--load-direct")


static func _autosave_save_old() -> bool:
	return ServerLauncher.autosave_save_old()
## The performance test while it runs (perf_test.gd), and what this program's own frames were
## before it (kept low meanwhile, so the window behind the test's Zenith costs next to nothing).
var _perf: Node = null
var _perf_before := {}
## A stand-in for perf_game.gd (the UI test's), used by the next performance test instead.
var perf_runner: Node = null
var _copy_task := -1
var _copy_cancelled := false


func _exit_tree() -> void:
	_copy_cancelled = true
	if _copy_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_copy_task)
		_copy_task = -1


func _ready() -> void:
	GameSwap.write_launch_info()
	layer = 20
	name = "FrontEnd"
	UiSounds.install(self)  # the menus' clicks by Factorio's styles (--ui-clicks)
	launcher.name = "ServerLauncher"
	world_save.name = "WorldSave"
	world_save.fe = self
	world_save.launcher = launcher
	menu_pause.name = "MenuPause"
	menu_pause.fe = self
	add_child(world_save)
	combine.name = "CombineSavesWindow"
	combine.fe = self
	combine.launcher = launcher
	combine.world_save = world_save
	add_child(combine)
	world_facts.name = "WorldFacts"
	world_facts.fe = self
	add_child(world_facts)
	add_child(launcher)
	add_child(menu_pause)
	intro_message.name = "IntroMessage"
	intro_message.fe = self
	add_child(intro_message)
	launcher.progress.connect(_on_launch_progress)
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.theme = MenuKit.theme()
	_root.texture_filter = Kit.FILTER
	add_child(_root)
	add_child(ColorFilter.new())
	get_tree().root.theme = MenuKit.theme()  # dropdown lists and tooltips are windows of their own
	get_tree().auto_accept_quit = false
	var exit_after := Settings.arg_value("--menu-exit-after=")
	if exit_after != "":
		_exit_after = float(exit_after)
	_quit_after_exit = Settings.has_arg("--menu-quit-after-exit")
	if Settings.arg_value("--menu-esc-after=") != "":
		_esc_after = float(Settings.arg_value("--menu-esc-after="))
	if Settings.arg_value("--menu-save-after=") != "":
		_save_after = float(Settings.arg_value("--menu-save-after="))


## Startup without a game: the main menu, then any --menu debug page or launch.
func open_menu() -> void:
	state = State.MENU
	_show_background(true)
	_start_update_check()
	if combine.unfinished():  # (first: Continue may be one of these worlds, and so may the one that is started below)
		await combine.finish_last()
		if not is_inside_tree():
			return
	_show_main_menu()
	combine.at_start()
	var start_problem := GameSwap.take_start_problem()
	if start_problem != "":
		_show_message("Start from Factorio", start_problem)
	if _update_check != null:
		_update_check.start_auto()
	var page := Settings.arg_value("--menu=")
	match page.get_slice(":", 0):
		"worlds":
			_show_worlds()
		"new":
			_show_worlds()
			_show_new_game({}, page.get_slice(":", 1) if page.contains(":") else "")
		"host":
			_show_host({})
		"single", "multi":
			_show_main_menu(page)
		"mods":
			_show_mods()
		"addons":
			_show_addons(page.get_slice(":", 1) if page.contains(":") else "")
		"about":
			_show_about()
		"connect":
			_show_worlds()
			_show_connect()
		"hybrid":
			_show_worlds()
			_show_hybrid()
		"settings":
			_show_settings(page.get_slice(":", 1) if page.contains(":") else "")
		"progress":
			_show_progress("Starting world", "Loading map…", 0.45, false)
	var launch := Settings.arg_value("--play-in-place=")  # (the launcher's: a Zenith that doesn't know it opens its menu and touches nothing)
	if launch == "":
		launch = Settings.arg_value("--menu-launch=")
	if launch != "":
		_go_on.call_deferred(_named_world(launch))
	var hosted := Settings.arg_value("--menu-host=")
	if hosted != "":
		var host_path := _named_world(hosted.get_slice(":", 0))
		var host_port := int(hosted.get_slice(":", 1)) if hosted.contains(":") else 34197
		_launch.call_deferred(host_path, {"name": "Zenith test", "port": host_port, "lan": true, "max_players": 2})
	var address := Settings.arg_value("--menu-connect=")
	if address != "":
		var where := parse_address(address)
		if where.is_empty():
			_show_message.call_deferred("Couldn't connect", NetAddress.NOT_AN_ADDRESS)
		else:
			_connect_address.call_deferred(str(where[0]), int(where[1]))
	var create := Settings.arg_value("--menu-new=")
	if create != "":
		var parts := create.split(":")
		var preset := parts[1] if parts.size() > 1 else "default"
		var map_settings: Variant = preset
		var more := WorldMods.new_world(Settings.arg_value("--new-world-file="))
		if more.has("problem"):
			_show_message.call_deferred("No new world", str(more["problem"]))
			create = ""
		elif not more.is_empty():
			map_settings = more["settings"]
		if preset == "last":
			map_settings = MapGen.from_stored(str(Settings.get_value("new_game", "settings")) if Settings.has_value("new_game", "settings") else "")
		# From the command line it is made in Zenith's saves folder, as ever: tools and tests mustn't write to the player's
		# own. --new-worlds=factorio (the launcher's): in Factorio's, as New game does.
		parts[0] = SaveFiles.file_name(parts[0])
		var into := SaveFiles.new_world_path(parts[0]) if Switches.value("--new-worlds") == "factorio" and SaveFiles.in_place() else ""
		if create != "":
			_create_and_launch.call_deferred(parts[0], map_settings, parts[2] if parts.size() > 2 else "", str(more.get("exchange", "")), {}, into, more.get("mods"))
	if Settings.has_arg("--perf-test") and not Settings.dev_tools():
		printerr("--perf-test is in Zenith's development builds only; this is a public download")
		QuitTrace.note("--perf-test refused in a public build")
		get_tree().quit.call_deferred(PERF_NOT_IN_BUILD)
	elif Settings.has_arg("--perf-test"):
		var perf_mode := Settings.arg_value("--perf-test=").to_lower()
		if PerfTest.MODES.has(perf_mode):
			_start_perf_test.call_deferred(perf_mode, true)
		else:
			_show_perf_test.call_deferred()


## Started straight into a game (--factorio-port): no menu until Esc → Exit to menu.
func open_direct(address: String) -> void:
	state = State.PLAYING
	session = "direct"
	session_address = address
	get_tree().root.theme = MenuKit.theme()
	if not Bridge.through_relay(Bridge.factorio_host) and local_rcon_enabled():
		var cfg := resolve_local_rcon_config()
		if not cfg.is_empty():
			_open_local_rcon(Bridge.factorio_host, cfg)
	var page := Settings.arg_value("--menu=")
	if page == "esc" or page.begins_with("settings"):
		_toggle_esc_menu.call_deferred()
	if page.begins_with("settings"):
		_show_settings.call_deferred(page.get_slice(":", 1))  # as the Esc menu's Settings button


## Something of the menus is over the game (the game menu, a dialog, the settings, connecting):
## add-ons leave the keys and the mouse alone meanwhile (scripts/addons/addon_host.gd).
func covers_game() -> bool:
	return state != State.PLAYING or _esc_menu != null or _settings != null or not _overlays.is_empty() or not _progress.is_empty()


func at_menu() -> bool:
	return state == State.MENU


## While a window is open at the main menu: ModelPacks.version when it opened (-1: none open).
var _packs_were := -1


## The backdrop keeps the models it was made with: made again, once, when the windows are closed and the model packs
## changed meanwhile, from the Model packs window or a look with its own packs (main.gd _sync_look_packs).
func _watch_packs() -> void:
	if state != State.MENU or _background == null:
		_packs_were = -1
	elif _settings != null or not _overlays.is_empty():
		if _packs_were < 0:
			_packs_were = ModelPacks.version
	elif _packs_were >= 0 and ModelPacks.is_ready():
		if _packs_were != ModelPacks.version:
			_rebuild_background()
		_packs_were = -1


func _process(delta: float) -> void:
	delta = RealTime.delta(delta)  # (goes on under a paused menu)
	_watch_packs()
	if _background != null and not _quitting:
		_background.let_sounds(state == State.MENU)  # (a game starting is quiet, as Factorio's loading screens)
	_tell_files()
	var swapped := GameSwap.poll()
	if swapped != "" and main != null and main.hud != null:
		main.hud.show_message(swapped)
	if remote_rcon != null:
		remote_rcon.drain_idle()
	if local_rcon != null:
		local_rcon.drain_idle()
	match state:
		State.CONNECTING:
			_update_connecting()
		State.PLAYING:
			if session == "launched" and not launcher.is_running():
				_server_died()
				return
			_played_seconds += delta
			_check_backdrop_recording()
			_refresh_backdrop_button(delta)
			if main != null and main.hud != null and not main.hud.ui.show_factorio.is_valid():
				main.hud.ui.show_factorio = _show_factorio
			if main != null and main.hud != null and not main.hud.ui.show_model_packs.is_valid():
				main.hud.ui.show_model_packs = open_model_packs
			if _esc_after >= 0.0 and _played_seconds >= _esc_after:
				_esc_after = -1.0
				_toggle_esc_menu()
			if _save_after >= 0.0 and _played_seconds >= _save_after:
				_save_after = -1.0
				print("menu: --menu-save-after reached, saving")
				if Settings.arg_value("--menu-save-as=") != "":
					_save_game_as(Settings.arg_value("--menu-save-as="))
				else:
					_save_game()
			if _exit_after >= 0.0 and _played_seconds >= _exit_after:
				_exit_after = -1.0
				print("menu: --menu-exit-after reached, exiting to the menu")
				_exit_to_menu(true)


## Ctrl+F9 ("Show in Factorio"), or the Factorio button at the HUD's top left: the same game in
## Factorio's own window, started joined to the menu's server if it isn't open.
func _show_factorio() -> void:
	menu_pause.let_run()
	var said := GameSwap.show_factorio(launcher.game_port if session == "launched" and launcher.is_running() else 0,
		"" if Bridge.server_on_this_pc() else Bridge.factorio_host)
	if said != "" and main != null and main.hud != null:
		main.hud.show_message(said)


func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key != null and key.pressed and not key.echo and state == State.PLAYING and Controls.pressed(event, "show_factorio"):
		_show_factorio()
		get_viewport().set_input_as_handled()
		return
	if _settings != null and _settings.visible and SettingsWindow.search_enabled() and not _settings_search_ui.is_empty():
		if MenuKit.is_ctrl_f(event):
			get_viewport().set_input_as_handled()
			(_settings_search_ui["open"] as Callable).call()
			return
	if key == null or not key.pressed or key.echo or key.physical_keycode != KEY_ESCAPE:
		return
	if not _look_swap.is_empty():
		if not bool(_look_swap.get("cancelling", false)):
			_cancel_look_swap()
		get_viewport().set_input_as_handled()
		return
	if _settings != null:
		if _settings.visible:
			if SettingsWindow.search_enabled() and not _settings_search_ui.is_empty():
				if (_settings_search_ui["handle_escape"] as Callable).call():
					get_viewport().set_input_as_handled()
					return
			if _settings_close.is_valid():
				_settings_close.call()
				get_viewport().set_input_as_handled()
		return  # an open SettingsPage handles its own Esc / Ctrl+F / keybind capture
	if _perf != null:
		_perf.cancel()  # Esc stops the performance test; it cleans up and comes back to the menu
	elif not _overlays.is_empty():
		_pop_overlay()
	elif state == State.PLAYING:
		# Esc closes what the HUD has open first (windows, the map, choosers, the remote view); this
		# node gets Esc before the HUD does, so it asks.
		if _esc_menu != null or main == null or main.hud == null or not main.hud.ui.escape():
			_toggle_esc_menu()
	elif state == State.MENU and _page != null and (_page.name != "MainMenu" or _page.has_meta("sub")):
		_show_main_menu()
	else:
		return
	get_viewport().set_input_as_handled()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		QuitTrace.note("window close request (WM_CLOSE_REQUEST: the user, Windows or the window manager closed the window)")
		if combine.closing():
			return  # (worlds are being moved: the one on its way is ended first, and then Zenith closes)
		if state == State.PLAYING and _playing_in_place():
			_close_window()
		elif _copy_saving:
			_close_after_save = true
		else:
			_quit(true)
	elif what == NOTIFICATION_APPLICATION_FOCUS_OUT and bool(Settings.get_value("graphics", "minimize_on_focus_loss")) 			and not AddonRequests.keeps_drawing():  # an add-on recording: a minimised window draws nothing
		# Factorio's "Minimize on focus loss", for full screen only (a window can just stay behind).
		var mode := DisplayServer.window_get_mode()
		if mode in [DisplayServer.WINDOW_MODE_FULLSCREEN, DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN]:
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_MINIMIZED)
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN and DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_MINIMIZED and bool(Settings.get_value("graphics", "minimize_on_focus_loss")):
		Settings.apply_window(get_tree().root)


# --- pages -----------------------------------------------------------------------------------

func _set_page(page: Control) -> void:
	if _page != null:
		if _page == _worlds_root:
			_worlds_root = null
			_worlds_in_game = false
		_page.queue_free()
	_page = page
	_root.add_child(page)
	_root.move_child(page, 0)


func _push_overlay(o: Control) -> void:
	_overlays.append(o)
	_root.add_child(o)


func _pop_overlay() -> void:
	if _overlays.is_empty():
		return
	var o: Control = _overlays.pop_back()
	if o == _worlds_root:
		_worlds_root = null
		_worlds_in_game = false
	o.queue_free()


func _clear_overlays() -> void:
	while not _overlays.is_empty():
		_pop_overlay()


func _show_background(on: bool) -> void:
	# After the boot screen's Skip: a dark menu while the warm-up finishes (--skip-menu=dark), the
	# live backdrop once it has (_on_menu_warmed); a game starting stops it (the next visit resumes).
	if on and _background == null and main != null and MenuWarmup.pending() \
			and MenuWarmup.menu_mode(Switches.args()) == "dark":
		if _menu_warm == null or not is_instance_valid(_menu_warm):
			_menu_warm = MenuWarmup.new()
			_menu_warm.warmed.connect(_on_menu_warmed)
			main.add_child(_menu_warm)
		return
	if not on and _menu_warm != null:
		if is_instance_valid(_menu_warm):
			_menu_warm.stop()
		_menu_warm = null
	if on and _background == null and main != null:
		_background = MenuBackground.new()
		_background.name = "MenuBackground"
		main.add_child(_background)
		_sfx = Sfx.new()
		_sfx.name = "MenuSfx"
		_background.add_child(_sfx)
	elif not on and _background != null:
		# (Out of the tree at once: the game made next sets things for the whole renderer that its layers would undo.)
		if _background.get_parent() != null:
			_background.get_parent().remove_child(_background)
		_background.queue_free()
		_background = null
		_sfx = null


## The menu's warm-up finished: the live backdrop under its fading fill (the warm-up node frees itself
## after the fade; a game starting meanwhile drops it at once, `_show_background(false)`).
func _on_menu_warmed() -> void:
	if state != State.PLAYING:
		_show_background(true)


## The menu's background made again: the backdrop chosen, or the models changed (a swapped model
## pack shows at once, for a modeller trying their models).
func _rebuild_background() -> void:
	if _background == null:
		return
	if _packs_were >= 0:
		_packs_were = ModelPacks.version
	_show_background(false)
	_show_background(true)


## Factorio's main menu, or one of its submenus ("single", "multi") in the same window.
func _show_main_menu(sub := "") -> void:
	if _unsaved == "":
		_unsaved = SaveFiles.unsaved()
	var page := Control.new()
	page.name = "MainMenu"
	if sub != "":
		page.set_meta("sub", sub)
	page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	page.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	page.add_child(center)
	var column := VBoxContainer.new()
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.alignment = BoxContainer.ALIGNMENT_CENTER
	column.add_theme_constant_override("separation", Kit.px(18))
	center.add_child(column)
	if ResourceLoader.exists(LOGO_PATH):
		var logo := TextureRect.new()
		logo.name = "Logo"
		logo.texture = load(LOGO_PATH)
		logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		logo.custom_minimum_size = Kit.pxv(560, 100)
		logo.mouse_filter = Control.MOUSE_FILTER_IGNORE
		column.add_child(logo)
	else:
		var name_label := Label.new()
		name_label.name = "Logo"
		name_label.text = "ZENITH"
		name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		name_label.add_theme_font_size_override("font_size", Kit.px(64))
		column.add_child(name_label)
	var title := {"": "Main menu", "single": "Single player", "multi": "Multiplayer"}
	var parts := MenuKit.window(str(title.get(sub, "Main menu")))
	parts[0].size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	column.add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var inner := Kit.panel("FShallowFrame")
	var buttons := VBoxContainer.new()
	buttons.name = "Buttons"
	buttons.add_theme_constant_override("separation", Kit.px(4))
	var pad := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(8))
	pad.add_child(buttons)
	inner.add_child(pad)
	box.add_child(inner)
	var add := func(text: String, f: Callable, tip := "", green := false, sound := "gui-click") -> Button:
		var b := MenuKit.menu_button(text, green)
		b.name = text.replace(" ", "")
		b.tooltip_text = tip
		_on(b, f, sound)
		buttons.add_child(b)
		return b
	match sub:
		"single":
			add.call("New game", func() -> void: _show_new_game({}), "The map generator, then play the new map")
			add.call("Load game", func() -> void: _show_worlds("load"), "The server's saves and your own Factorio saves")
			add.call("Single-player (hybrid)", _show_hybrid, "Play the world that is open in Factorio on this computer")
			add.call("Back", func() -> void: _show_main_menu(), "", false, "gui-back")
		"multi":
			add.call("Host new game", func() -> void: _show_host({}), "A new map that normal Factorio players on your network can join")
			add.call("Host saved game", func() -> void: _show_worlds("host"), "Open a save to normal Factorio players on your network")
			add.call("Connect to address", _show_connect, "Play on a Factorio server that runs Zenith's relay, on this computer, your home network or a VPN. A friend's game is joined from Factorio itself")
			add.call("Back", func() -> void: _show_main_menu(), "", false, "gui-back")
		_:
			var latest := _latest_server_save()
			if latest != "":
				var last := SaveFiles.last_played() if SaveFiles.in_place() else ""
				add.call("Continue", func() -> void: _go_on(last if last != "" else latest), "Load %s, the save played last" % _world_called(latest), true, "gui-green-confirm")
			add.call("Single player", func() -> void: _show_main_menu("single"))
			add.call("Multiplayer", func() -> void: _show_main_menu("multi"))
			add.call("Settings", func() -> void: _show_settings(""))
			add.call("Mods", _show_mods, "The mods the server plays with")
			add.call("Add-ons", func() -> void: _show_addons(""), "Zenith's add-ons: switch them on and off, their settings and keys")
			add.call("Model packs", _show_model_packs, MODEL_PACKS_TIP)
			add.call("Menu backdrop", _show_backdrop_window, BACKDROP_TIP)
			if Settings.dev_tools():
				add.call("Performance test", _show_perf_test, PERF_TIP)
			add.call("Report a bug", _report_bug, BUG_TIP)
			add.call("About", _show_about)
			add.call("Exit", func() -> void:
				QuitTrace.note("main menu Exit")
				_quit(true))

	var version := Label.new()
	version.theme_type_variation = "FVersionLabel"
	var exe := Paths.factorio_exe()
	var fver := Paths.factorio_version(exe) if exe != "" else ""
	version.text = VERSION + ("  ·  Factorio %s" % fver if fver != "" else "  ·  Factorio not found (Settings → Factorio)")
	# The install's graphics and sounds are found once, at start-up: a path set since needs a restart.
	if fver != "" and Paths.ItemIcons.factorio_data_dir() == "":
		version.text += "  ·  restart Zenith to load Factorio's graphics"
	version.anchor_top = 1.0
	version.anchor_bottom = 1.0
	version.offset_left = Kit.px(12)
	version.offset_top = -Kit.px(34)
	version.offset_bottom = -Kit.px(8)
	version.mouse_filter = Control.MOUSE_FILTER_IGNORE
	page.add_child(version)
	if sub == "" and UpdateCheck.enabled():
		_update_check_button(page)
	var credits := Label.new()
	credits.theme_type_variation = "FVersionLabel"
	credits.add_theme_font_size_override("font_size", Kit.px(13))
	credits.text = CREDITS
	credits.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	credits.anchor_left = 1.0
	credits.anchor_right = 1.0
	credits.anchor_top = 1.0
	credits.anchor_bottom = 1.0
	credits.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	credits.offset_right = -Kit.px(12)
	credits.offset_top = -Kit.px(30)
	credits.offset_bottom = -Kit.px(8)
	credits.mouse_filter = Control.MOUSE_FILTER_IGNORE
	page.add_child(credits)
	_set_page(page)


## Factorio's "Load game": the saves on the left, the selected one's preview and details on the
## right; New game, Delete and the other ways in below; Back and Load at the bottom.
## When `in_game` (Q25, --load-direct), opens as an overlay over the running game instead of going
## back to the main menu first.
func _show_worlds(mode := "load", in_game := false) -> void:
	_worlds_mode = mode
	_worlds_in_game = in_game
	_worlds_dir = {}
	_sync_with_save = false
	_tab = _worlds_tab()
	_list_worlds()
	if _tab != "all" and _selected < 0:  # nothing under the tab of last time, but there are worlds: All, the tab kept for next time
		var kept := _tab
		_tab = "all"
		_list_worlds()
		if _selected < 0:
			_tab = kept
			_list_worlds()
	var page := MenuKit.overlay(0.35 if in_game else 0.0)
	page.name = "Worlds"
	if not in_game:
		page.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var parts := MenuKit.window("Host saved game" if mode == "host" else "Load game")
	MenuKit.overlay_center(page).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", Kit.px(12))
	box.add_child(columns)

	var left := VBoxContainer.new()
	left.add_theme_constant_override("separation", Kit.px(4))
	columns.add_child(left)
	left.add_child(Kit.label("Saves", "FHeading"))
	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation", 0)
	left.add_child(stack)
	stack.add_child(_worlds_tab_bar())
	var deep: Array = Kit.deep_scroll(Kit.pxv(440, 420 - 32))  # (the tabs' 32 off, so both columns end level)
	stack.add_child(deep[0])
	var list := VBoxContainer.new()
	list.name = "List"
	list.add_theme_constant_override("separation", 0)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	deep[1].add_child(list)

	var right := VBoxContainer.new()
	right.add_theme_constant_override("separation", Kit.px(4))
	columns.add_child(right)
	right.add_child(Kit.label("Details", "FHeading"))
	var details := Kit.panel("FShallowFrame")
	details.custom_minimum_size = Kit.pxv(360, 420)
	right.add_child(details)
	var dbox := VBoxContainer.new()
	dbox.name = "Details"
	dbox.add_theme_constant_override("separation", Kit.px(6))
	var dpad := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		dpad.add_theme_constant_override("margin_" + side, Kit.px(8))
	dpad.add_child(dbox)
	details.add_child(dpad)

	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", Kit.px(8))
	box.add_child(actions)
	if not in_game:
		var new_game := MenuKit.button("New game", "FGreenButton")
		_on(new_game, func() -> void:
			if _worlds_mode == "host":
				_show_host({})
			else:
				_show_new_game({}))
		actions.add_child(new_game)
	var delete := MenuKit.button("Delete", "FRedButton")
	delete.name = "Delete"
	_on(delete, _confirm_delete)
	actions.add_child(delete)
	if SaveFiles.in_place():
		var backups := MenuKit.button("Backups")
		backups.name = "BackupsButton"
		backups.tooltip_text = "Saves Zenith backed up before it overwrote them, to put one back"
		_on(backups, func() -> void: world_save.show_backups(func() -> void:
			_list_worlds()
			_fill_worlds()))
		actions.add_child(backups)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	actions.add_child(spacer)
	if not in_game:
		var connect := MenuKit.button("Connect to address")
		connect.tooltip_text = "Play on a Factorio server that runs Zenith's relay, on this computer, your home network or a VPN"
		_on(connect, _show_connect)
		actions.add_child(connect)
		var hybrid := MenuKit.button("Single-player (hybrid)")
		hybrid.tooltip_text = "Play the world that is open in Factorio on this computer"
		_on(hybrid, _show_hybrid)
		actions.add_child(hybrid)

	if in_game and session != "launched":
		var ext_note := MenuKit.paragraph(
			"Loading here disconnects from %s and starts Zenith's own server. To load in Factorio's own window instead, use Load game in Factorio (Ctrl+F9)." % session_address, 800)
		ext_note.name = "ExternalLoadNote"
		ext_note.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
		box.add_child(ext_note)

	var row: Array = MenuKit.dialog_buttons("Back", "Host" if mode == "host" else "Load")
	box.add_child(row[0])
	if in_game:
		_on(row[1], _pop_overlay, "gui-back")
	else:
		_on(row[1], func() -> void: _show_main_menu("multi" if mode == "host" else "single"), "gui-back")
	var load: Button = row[2]
	load.name = "Load"
	_on(load, _load_selected, "gui-green-confirm")
	_worlds_root = page
	if in_game:
		_push_overlay(page)
	else:
		_set_page(page)
	_fill_worlds()


## Whose saves the load screen lists, in the words and order of the launcher's Worlds page: "all", "zenith" or
## "factorio". As there, a save is whose folder it is in: Factorio's saves folder, else Zenith's.
const WORLDS_TABS := [["all", "All"], ["zenith", "Zenith"], ["factorio", "Factorio"]]
const NO_SAVES := {"all": "No saves yet. Start a new game.", "zenith": "Zenith has no saves yet. Start a new game.",
	"factorio": "Factorio has no saves on this computer."}


## The empty Zenith tab while Factorio has worlds: new ones are made in its folder (SaveFiles.new_world_path).
const NEW_ARE_FACTORIOS := "Nothing here. New worlds are saved with Factorio's: see All or Factorio."

var _tab := "all"  # the one the open window shows


static func _worlds_tab() -> String:
	var tab := str(Settings.get_value("interface", "load_tab"))
	return tab if NO_SAVES.has(tab) else "all"


## In Factorio's saves folder, whatever else names that folder or one in it (the saves setting, --saves-dir): Factorio's, as the
## launcher's core/saves.gd list() counts it.
static func _is_factorios(path: String) -> bool:
	if SaveFiles.inside(path, Saves.zenith_dir()):
		return false  # (Zenith's own among them, combine_saves.gd; the launcher counts them so too)
	for dir: String in [Paths.factorio_saves_dir()] + Paths.factorio_other_saves_dirs():
		if SaveFiles.inside(path, dir):
			return true
	return false


## What was kept of a world of Factorio's is under both: it may be the newer of the two.
static func _in_tab(e: Dictionary, tab: String) -> bool:
	if tab == "all" or e.get("up", false):
		return true
	if str(e["source"]) == "kept":
		return tab == "zenith" or _is_factorios(str(e["of"]))
	var theirs: bool = str(e["source"]) == "factorio" or e.get("folder", false) and _is_factorios(str(e["path"]))
	return theirs == (tab == "factorio")


func _worlds_tab_bar() -> Control:
	var tabs := HBoxContainer.new()
	tabs.name = "Tabs"
	tabs.add_theme_constant_override("separation", 0)
	var group := ButtonGroup.new()
	for t: Array in WORLDS_TABS:
		var b := Button.new()
		b.text = str(t[1])
		b.name = "Tab" + str(t[1])
		b.theme_type_variation = "FTab"
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = str(t[0]) == _tab
		b.focus_mode = Control.FOCUS_NONE
		b.custom_minimum_size = Kit.pxv(92, 32)
		b.add_theme_font_override("font", Kit.font("bold"))
		var id := str(t[0])
		b.pressed.connect(func() -> void:
			Sfx.play_ui("gui-tab")
			_set_worlds_tab(id))
		tabs.add_child(b)
	return tabs


## The chosen save stays chosen when the new tab has it, else the first. A folder that isn't the tab's is left.
func _set_worlds_tab(tab: String) -> void:
	var had := str(_saves[_selected]["path"]) if _selected >= 0 and _selected < _saves.size() else ""
	_tab = tab
	Settings.set_value("interface", "load_tab", tab)
	if not _worlds_dir.is_empty() and not _in_tab({"folder": true, "source": _worlds_dir["source"], "path": _worlds_dir["dir"]}, tab):
		_worlds_dir = {}
	_list_worlds()
	for i in _saves.size():
		if str(_saves[i]["path"]) == had and not _saves[i].get("folder", false):
			_selected = i
	_fill_worlds()


## The entries of the folder the load screen shows (_worlds_dir): at the top every root's folders and
## saves, inside a folder "[..]" and that folder's; the first save selected.
func _list_worlds() -> void:
	_saves = []
	if _worlds_dir.is_empty() and SaveFiles.in_place():
		_put_aside()
		_saves = Saves.worlds()
	elif _worlds_dir.is_empty():
		var together := Saves.norm(Saves.zenith_dir())
		for root: Array in Saves.roots():
			for e: Dictionary in Saves.entries(str(root[0]), str(root[1])):
				if not e.get("folder", false) or together == "" or Saves.norm(str(e["path"])) != together:  # (a root itself)
					_saves.append(e)
	else:
		_saves.append({"up": true, "folder": true, "name": "..", "source": _worlds_dir["source"], "path": str(_worlds_dir["dir"]).get_base_dir()})
		_saves.append_array(Saves.entries(str(_worlds_dir["source"]), str(_worlds_dir["dir"])))
		if SaveFiles.in_place():
			_saves = _saves.filter(func(e: Dictionary) -> bool: return not Saves.leftover(str(e["path"])))
	for e: Dictionary in _saves:
		if not e.get("folder", false) and e["source"] in ["server", "zenith"] and _is_factorios(str(e["path"])):
			e["source"] = "factorio"
	WorldSave.tell_apart(_saves)  # (of them all: a copy is told from its original in every tab)
	_saves = _saves.filter(func(e: Dictionary) -> bool: return _in_tab(e, _tab))
	_selected = -1
	for i in _saves.size():
		if not _saves[i].get("folder", false):
			_selected = i
			break


## Into a folder of saves, or back up one ("[..]"; from a root's own folders, back to the top).
func _open_worlds_folder(entry: Dictionary) -> void:
	var source := str(entry["source"])
	var root := ""
	var dir := str(entry["path"])
	# (Factorio can have two saves folders: the one this entry is in, not the last of its kind.)
	for r: Array in Saves.roots():
		var at := str(r[1]).simplify_path()
		if str(r[0]) == source and (dir.simplify_path() + "/").begins_with(at + "/") and at.length() > root.length():
			root = at
	if entry.get("up", false) and dir.simplify_path().length() <= root.simplify_path().length():
		_worlds_dir = {}
	else:
		_worlds_dir = {"source": source, "dir": dir, "root": root}
	_list_worlds()
	_fill_worlds()


func _fill_worlds() -> void:
	if _worlds_root == null or not is_instance_valid(_worlds_root) or _worlds_root.name != "Worlds":
		return
	var list: VBoxContainer = _worlds_root.find_child("List", true, false)
	for c in list.get_children():
		c.queue_free()
	var last_source := ""
	var one_list := SaveFiles.in_place()  # each save says where it is from; as a copy, a heading over each folder's
	for i in _saves.size():
		var s: Dictionary = _saves[i]
		if s["source"] != last_source and (not _worlds_dir.is_empty() or not one_list and _tab == "all"):
			last_source = s["source"]
			var where := "  " + (_source_heading(last_source) if not one_list else "Factorio's saves" if last_source == "factorio" else "Zenith's saves")
			if not _worlds_dir.is_empty():
				where += "  ›  " + str(_worlds_dir["dir"]).trim_prefix(str(_worlds_dir["root"])).trim_prefix("/")
			var head := Kit.label(where, "FHeading")
			head.custom_minimum_size.y = Kit.px(28)
			head.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			head.clip_text = true
			list.add_child(head)
		if s.get("folder", false):
			# Folders as Factorio's load screen writes them, in brackets; a click goes in.
			var f := Button.new()
			f.name = "Folder-" + str(s["name"]).validate_node_name()
			f.theme_type_variation = "FListItem"
			f.focus_mode = Control.FOCUS_NONE
			f.custom_minimum_size.y = Kit.px(28)
			f.alignment = HORIZONTAL_ALIGNMENT_LEFT
			f.clip_text = true
			f.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			f.text = "  [%s]" % s["name"]
			f.tooltip_text = str(s["name"])
			var entry := s
			_on(f, func() -> void: _open_worlds_folder(entry))
			list.add_child(f)
			continue
		# Under a tab only "Kept" says more than the tab does.
		var from := _tab == "all" or str(s["source"]) == "kept"
		var b := WorldSave.save_row(s, i == _selected, from) if one_list else _copy_row(s, i == _selected)
		var index := i
		b.pressed.connect(func() -> void:
			_selected = index
			_fill_worlds())
		b.gui_input.connect(func(ev: InputEvent) -> void:
			var mb := ev as InputEventMouseButton
			if mb != null and mb.double_click and mb.button_index == MOUSE_BUTTON_LEFT:
				_selected = index
				_load_selected())
		list.add_child(b)
	if _saves.is_empty():
		var said := str(NO_SAVES[_tab])
		if _tab == "zenith" and one_list and Saves.worlds().any(func(e: Dictionary) -> bool: return e["source"] == "factorio" and not e.get("folder", false)):
			said = NEW_ARE_FACTORIOS
		var none := MenuKit.paragraph(said, 400)
		none.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
		list.add_child(none)
	_fill_details()


## A save's row with --save-mode=copy, as before: its name and date.
func _copy_row(s: Dictionary, selected: bool) -> Button:
	var b := Button.new()
	b.theme_type_variation = "FListItemSelected" if selected else "FListItem"
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size.y = Kit.px(28)
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.clip_text = true
	var row := HBoxContainer.new()
	row.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	row.offset_left = Kit.px(8)
	row.offset_right = -Kit.px(8)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var date := Kit.label(Saves.when(int(s["modified"])))
	date.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	if selected:
		date.add_theme_color_override("font_color", Kit.BLACK)
	row.add_child(WorldSave.name_cell(s, selected, b))
	row.add_child(date)
	b.add_child(row)
	return b


## The load screen's heading over a root's saves.
static func _source_heading(source: String) -> String:
	match source:
		"server":
			return "Server saves (server/saves)"
		"zenith":
			return "Zenith downloads' saves (loaded as a copy)"
	return "Factorio's saves (loaded as a copy)"


func _fill_details() -> void:
	if _worlds_root == null or not is_instance_valid(_worlds_root):
		return
	var dbox: VBoxContainer = _worlds_root.find_child("Details", true, false)
	for c in dbox.get_children():
		dbox.remove_child(c)  # at once, so the new SyncMods and ModsNote keep their names
		c.queue_free()
	var load: Button = _worlds_root.find_child("Load", true, false)
	var delete: Button = _worlds_root.find_child("Delete", true, false)
	load.disabled = _selected < 0
	var is_current_save := _worlds_in_game and session == "launched" and _selected >= 0 \
		and str(_saves[_selected].get("path", "")).replace("\\", "/").simplify_path() == launcher.world_path().replace("\\", "/").simplify_path()
	delete.disabled = _selected < 0 or not _may_delete(_saves[_selected]) or is_current_save
	if _selected < 0 or _saves[_selected].get("folder", false):
		return
	var s: Dictionary = _saves[_selected]
	var preview := TextureRect.new()
	preview.custom_minimum_size = Kit.pxv(344, 194)
	preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	preview.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	preview.texture = Saves.preview(str(s["path"]))
	var frame := Kit.panel("FDeepFrame")
	if preview.texture == null:
		var none := Kit.label("No preview (headless saves have none)")
		none.custom_minimum_size = Kit.pxv(344, 194)
		none.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		none.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		none.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
		frame.add_child(none)
	else:
		frame.add_child(preview)
	dbox.add_child(frame)
	var title := Kit.label(str(s["name"]), "FCaption")
	title.clip_text = true
	title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title.tooltip_text = str(s["name"])
	title.mouse_filter = Control.MOUSE_FILTER_PASS
	title.custom_minimum_size.x = Kit.px(344)
	dbox.add_child(title)
	dbox.add_child(Kit.label("Last played: %s" % Saves.when(int(s["modified"]))))
	dbox.add_child(Kit.label("Size: %.1f MB" % (int(s["size"]) / 1048576.0)))
	var where := "The 3D server's saves"
	if SaveFiles.inside(str(s["path"]), Saves.zenith_dir()):
		where = "In the folder Zenith among Factorio's saves. It is played itself, not a copy, so your progress is there in Factorio too."
	if s["source"] == "zenith":
		where = "Saved by a downloaded Zenith (your user folder). Load makes a copy in the server's saves; the original isn't touched."
	elif s["source"] == "factorio":
		where = "Your Factorio saves. Load makes a copy in the server's saves; the original isn't touched."
	if SaveFiles.in_place():
		where = WorldSave.source_note(s)
	var note := MenuKit.paragraph(where, 344)
	note.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
	dbox.add_child(note)
	# The save's mods, with the Mods window's added, as Factorio adds the mods turned on to a save it
	# loads; Sync mods with save loads exactly the save's (server_launcher.gd).
	var sync := MenuKit.checkbox("Sync mods with save", _sync_with_save)
	sync.name = "SyncMods"
	sync.tooltip_text = "Load with exactly the mods the save was made with, at its versions"
	sync.toggled.connect(func(on: bool) -> void:
		Sfx.play_ui("gui-checkbox-click")
		_sync_with_save = on
		_fill_details.call_deferred())  # not inside the box's own signal: it is taken out
	dbox.add_child(sync)
	var chosen := ModChoices.added(ModChoices.states())
	var mods_text := "Loads with the save's own mods."
	var own_mods := WorldMods.note(str(s["path"]), _sync_with_save)
	if _sync_with_save:
		mods_text = "Loads with exactly the save's mods, at its versions. " + own_mods
	elif own_mods != "":
		mods_text = own_mods
	elif not chosen.is_empty():
		var names := ", ".join(chosen.slice(0, 6)) + (" and %d more" % (chosen.size() - 6) if chosen.size() > 6 else "")
		mods_text = "Loads with the save's own mods and those turned on in the Mods window: %s." % names
	var mods_note := MenuKit.paragraph(mods_text, 344)
	mods_note.name = "ModsNote"
	mods_note.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
	dbox.add_child(mods_note)


## Zenith's own saves; in Factorio's folder only a world that was made in Zenith.
func _may_delete(s: Dictionary) -> bool:
	if s.get("folder", false):
		return false
	if not SaveFiles.in_place():
		return s["source"] == "server"
	return s["source"] != "factorio" or bool(SaveFiles.remembered(str(s["path"]), SaveFiles.world_mark(str(s["path"]))).get("made", false))


## The save --menu-launch= means: a path, also one from before Zenith's worlds were moved, or a name alone, Zenith's own first.
func _named_world(said: String) -> String:
	if said.contains("/") or said.contains("\\"):
		return combine.now_at(said)
	var file := said.trim_suffix(".zip") + ".zip"
	var path := Paths.saves_dir().path_join(file)
	if FileAccess.file_exists(path):
		return path
	path = combine.now_at(path)
	for dir: String in [Saves.zenith_dir(), Paths.factorio_saves_dir() if SaveFiles.in_place() else ""]:
		if not FileAccess.file_exists(path) and dir != "":
			path = dir.path_join(file)
	return path


## Zenith's worlds lie elsewhere now (combine_window.gd): the page that names them is made again.
func saves_moved() -> void:
	if state == State.MENU and _worlds_root == null and _page != null and _page.name == "MainMenu":
		_show_main_menu()


## What a last session left in Zenith's copy and never got into its save goes on the load screen.
func _put_aside() -> void:
	if SaveFiles.in_place() and not launcher.folder_in_use():
		var why := SaveFiles.put_aside(launcher._data_dir())
		if why != "":
			print("menu: ", why)
		SaveFiles.mend_last()


## A save's name as the load screen has it: a kept one's file has its time in its name too.
func _world_called(path: String) -> String:
	if path.get_base_dir().get_file() == SaveFiles.KEPT:
		for e: Dictionary in Saves.worlds():
			if e["path"] == path:
				return str(e["name"])
	return path.get_file().get_basename()


## Continue: the world played last. What was kept of it, when it never got into its save (_put_aside).
func _latest_server_save() -> String:
	if SaveFiles.in_place():
		_put_aside()
		var last := SaveFiles.last_played()
		if last != "":
			var on := SaveFiles.progress_of(last, launcher._data_dir())
			return last if on.is_empty() else str(on["path"])
	var newest := ""
	var newest_time := 0
	for s in Saves.list():
		if s["source"] == "server" and int(s["modified"]) > newest_time:
			newest = str(s["path"])
			newest_time = int(s["modified"])
	return newest


## Plays the world `path` on: with what was played of it and never got into its save, when there is that (world_save.gd progress).
func _go_on(path: String) -> void:
	if SaveFiles.in_place():
		_put_aside()
		path = await world_save.progress(path, launcher._data_dir())
		if path == "":
			return
	_launch(path)


func _load_selected() -> void:
	if _copy_task >= 0 or _selected < 0 or _selected >= _saves.size() or _saves[_selected].get("folder", false):
		return
	var s: Dictionary = _saves[_selected]
	var path := str(s["path"])
	if s["source"] != "server" and not SaveFiles.in_place():  # (in place: launcher.start makes the copy that is played)
		Paths.saves_dir()
		StallWatchdog.mark("menu: launch copy save")
		_show_progress("Loading " + path.get_file().get_basename(), "Copying save…", 0.02, false)
		var out := [""]
		var src := path
		var copy_work := func() -> void:
			out[0] = SaveFiles.copy_to_zenith(src)
		_copy_task = Workers.add(copy_work, false, "copy save to server")
		while not WorkerThreadPool.is_task_completed(_copy_task):
			if _copy_cancelled or not is_inside_tree():
				WorkerThreadPool.wait_for_task_completion(_copy_task)
				_copy_task = -1
				return
			await get_tree().create_timer(0.05, true, false, true).timeout
		WorkerThreadPool.wait_for_task_completion(_copy_task)
		_copy_task = -1
		if _copy_cancelled or not is_inside_tree():
			return
		path = str(out[0])
		if path == "":
			_hide_progress()
			_show_message("Error", "Couldn't copy %s into %s." % [s["path"], Paths.saves_dir()])
			return
	if SaveFiles.in_place():
		path = await world_save.progress(path, launcher._data_dir(), true)
		if path == "" or not is_inside_tree():
			return
	if _worlds_in_game:
		_hide_progress()
		var target_path := path
		var exact := _sync_with_save
		if session != "launched":
			var do_switch := func() -> void: _switch_to_save(target_path, false, exact)
			_show_confirm("Load game", "Disconnect from %s and load %s? Factorio keeps running." % [
				session_address, target_path.get_file().get_basename()], "Load", do_switch)
		else:
			var do_switch := func(save: bool) -> void: _switch_to_save(target_path, save, exact)
			_ask_save("Load game", do_switch, "Save and load", target_path)
		return
	if _worlds_mode == "host":
		_hide_progress()
		_show_host({"save": path, "sync": _sync_with_save})
	else:
		_launch(path, {}, _sync_with_save)


func _confirm_delete() -> void:
	if _selected < 0 or not _may_delete(_saves[_selected]):
		return
	var s: Dictionary = _saves[_selected]
	_show_confirm("Delete save", "Delete \"%s\"? It goes to the recycle bin." % s["name"], "Delete", func() -> void:
		var mark: String = await world_save._job(func() -> String: return SaveFiles.world_mark(str(s["path"])))
		if not bool(SaveFiles._trash.call(str(s["path"]))):
			_show_message("Error", "Couldn't delete %s." % s["path"])
		else:
			if s["source"] == "kept":
				SaveFiles.forget_kept(str(s["path"]))  # (what is remembered beside it)
			Workers.add(func() -> void: WorldFacts.save_deleted(mark), false, "world facts")
		_list_worlds()
		_fill_worlds(), true)


## Factorio's map generator; Play creates the map and starts it (hosted when `host` is set).
func _show_new_game(host: Dictionary, tab := "") -> void:
	var o := MenuKit.overlay(0.35)
	o.name = "MapGenerator"
	var window := MapGeneratorWindow.new()
	window.launcher = launcher
	MenuKit.overlay_center(o).add_child(window)
	window.closed.connect(_pop_overlay)
	window.play.connect(func(save_name: String, map_settings: Dictionary, seed_text: String, exchange: String) -> void:
		if save_name == "":
			_show_message("Error", "Give the new game a name.")
			return
		var into := SaveFiles.new_world_path(save_name) if SaveFiles.in_place() else ""
		var no := _name_problem(save_name, into)
		if no != "":
			_show_message("Error", no)
			return
		_clear_overlays()
		_create_and_launch(save_name, map_settings, seed_text, exchange, host, into))
	_push_overlay(o)
	if tab != "":
		window.open_tab.call_deferred(tab.capitalize())
	if Settings.has_arg("--menu-preview"):
		window.make_preview.call_deferred()


## Why no new world can be made under this name, or "". A name counts as taken when any of the folders has it: one list shows them all.
func _name_problem(save_name: String, into: String) -> String:
	var no := SaveFiles.name_problem(save_name)
	if no != "":
		return no
	if SaveFiles.taken(Paths.saves_dir().path_join(save_name + ".zip")) or (into != "" and (SaveFiles.taken(into) or SaveFiles.name_there(save_name))):
		return "There is already a save called \"%s\"." % save_name
	return ""


## Multiplayer → Host: the server's name, password, port and player limit, like Factorio's
## "Host game" panel. `host.save` set: host that save; otherwise the map generator follows.
const NO_PASSWORD := "Without a password anybody who can reach this port can join, under any name: Factorio accounts aren't checked for a game hosted here. Set one before you forward the port on your router."


func _show_host(host: Dictionary) -> void:
	var o := MenuKit.overlay(0.35)
	o.name = "Host"
	var parts := MenuKit.window("Host saved game" if host.has("save") else "Host new game")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var inner := Kit.panel("FShallowFrame")
	box.add_child(inner)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", Kit.px(16))
	grid.add_theme_constant_override("v_separation", Kit.px(8))
	var pad := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(12))
	pad.add_child(grid)
	inner.add_child(pad)
	var last := {}
	if Settings.has_value("new_game", "host"):
		var parsed = JSON.parse_string(str(Settings.get_value("new_game", "host")))
		if parsed is Dictionary:
			last = parsed
	var name_edit := MenuKit.textbox(str(last.get("name", "Zenith game")))
	name_edit.name = "HostName"
	var desc_edit := MenuKit.textbox(str(last.get("description", "")))
	var port := SpinBox.new()
	port.name = "HostPort"
	port.min_value = 1024
	port.max_value = 65535
	port.value = int(last.get("port", 34197))
	port.custom_minimum_size = Kit.pxv(160, 28)
	var password := MenuKit.textbox("", "No password")
	password.secret = true
	var players := SpinBox.new()
	players.min_value = 0
	players.max_value = 255
	players.value = int(last.get("max_players", 0))
	players.custom_minimum_size = Kit.pxv(160, 28)
	var lan := MenuKit.checkbox("", bool(last.get("lan", true)))
	for row in [["Name", name_edit], ["Description", desc_edit], ["Port", port], ["Password", password],
			["Max players (0: no limit)", players], ["Visible on LAN", lan]]:
		grid.add_child(Kit.label(row[0]))
		grid.add_child(row[1])
	var note := MenuKit.paragraph("Players join with normal Factorio (Multiplayer → Connect to address, this computer's address and the port). The 3D client plays as the bridge's character. Allow the port through the firewall for other computers.", 460)
	note.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
	box.add_child(note)
	var open_door := MenuKit.paragraph(NO_PASSWORD, 460)
	open_door.name = "HostNoPassword"
	open_door.add_theme_color_override("font_color", Color(1.0, 0.78, 0.35))
	box.add_child(open_door)
	password.text_changed.connect(func(t: String) -> void: open_door.visible = t == "")
	var row: Array = MenuKit.dialog_buttons("Back", "Host" if host.has("save") else "Next")
	box.add_child(row[0])
	_on(row[1], _pop_overlay, "gui-back")
	(row[2] as Button).name = "HostConfirm"
	_on(row[2], func() -> void:
		port.apply()  # a port typed and not confirmed with Enter
		players.apply()
		var spec := {"name": name_edit.text.strip_edges(), "description": desc_edit.text.strip_edges(),
			"port": int(port.value), "max_players": int(players.value), "lan": lan.button_pressed}
		Settings.set_value("new_game", "host", JSON.stringify(spec))
		spec["password"] = password.text
		if host.has("save"):
			_clear_overlays()
			_launch(str(host["save"]), spec, bool(host.get("sync", false)))
		else:
			_pop_overlay()
			_show_new_game(spec), "gui-green-confirm")
	_push_overlay(o)


## The Add-ons menu (addons_window.gd): every add-on, its settings and keys; `select` opens one's
## page. From the main menu and the Esc menu (N7: not in Settings).
func _show_addons(select := "") -> void:
	var o := MenuKit.overlay(0.35)
	o.name = "Addons"
	var window := AddonsWindow.new()
	window.addons = main.get("addons") if main != null else null
	window.selected = select
	MenuKit.overlay_center(o).add_child(window)
	window.closed.connect(func() -> void:
		_overlays.erase(o)
		o.queue_free())
	_push_overlay(o)


## The Model packs window (model_packs_window.gd, M7): the packs, their order, a pack for any one
## model. From the main menu and the Esc menu (N7: not in Settings); in a game its changes are drawn at once.
func _show_model_packs() -> void:
	open_model_packs("", "")


## The Model packs window on `pack`'s models with family `fam` shown ("" both: as it opens from the
## menus): the entity info's pack symbol (N8, factorio_ui.gd show_model_packs).
func open_model_packs(pack: String, fam: String) -> void:
	var o := MenuKit.overlay(0.35)
	o.name = "ModelPacks"
	var window := ModelPacksWindow.new()
	window.world = main.get("world") if main != null and state == State.PLAYING else null
	if pack != "":
		window.start_on(pack, fam)
	MenuKit.overlay_center(o).add_child(window)
	var packs_were := ModelPacks.version
	window.closed.connect(func() -> void:
		_overlays.erase(o)
		o.queue_free()
		# The menu's world isn't drawn again when the packs change (world.gd's chunks keep their models).
		if ModelPacks.version != packs_were and state == State.MENU:
			_rebuild_background())
	_push_overlay(o)


## The main menu's and the Esc menu's Menu backdrop, in every build: what the menu shows behind it; Zenith's own and, newest
## first, the saved backdrops (backdrop_list.gd), each with its name (edited in place), Use and Delete, the
## one in use marked; Open folder; the camera's turn, the sounds; and how to record another.
func _show_backdrop_window() -> void:
	var o := MenuKit.overlay(0.35)
	o.name = "MenuBackdrop"
	var parts := MenuKit.window("Menu backdrop")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var entries := BackdropList.entries()
	var using := BackdropList.in_use()
	var chosen := MenuBackground.chosen_path()
	# (A missing or broken file: Default is what shows, so Default is marked.)
	var readable := false
	var called := ""
	if chosen != "":
		var snap := BackdropRecorder.head(chosen)
		readable = bool(snap["ok"])
		called = _backdrop_name(entries, using, snap)
	var label := MenuKit.paragraph(_shown_text(called, readable), 560)
	label.name = "Shown"
	box.add_child(label)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", Kit.px(8))
	box.add_child(head)
	var title := Kit.label("Backdrops", "FHeading")
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	head.add_child(title)
	var open := MenuKit.button("Open folder")
	open.name = "OpenFolder"
	open.tooltip_text = "The folder your backdrops are saved in"
	_on(open, func() -> void: BackdropList.open_folder())
	head.add_child(open)
	var deep: Array = Kit.deep_scroll(Kit.pxv(560, 300))
	box.add_child(deep[0])
	var list := VBoxContainer.new()
	list.name = "Buttons"
	list.add_theme_constant_override("separation", Kit.px(4))
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	deep[1].add_child(list)
	for id: String in BackdropList.BUILT_IN:
		_backdrop_row(list, id, BackdropList.BUILT_IN[id][1], not readable and id == MenuBackground.built_in())
	for e: Dictionary in entries:
		var on := readable and str(e["id"]) == using
		var renamed := func(to: String) -> void:
			if on:
				label.text = _shown_text(to, true)
		_backdrop_row(list, str(e["id"]), str(e["name"]), on, renamed)
	var turn := MenuKit.checkbox("Turn the camera slowly round the view", bool(Settings.get_value("interface", "backdrop_turn")))
	turn.name = "Turn"
	turn.tooltip_text = "The camera goes round the spot it looks at, once in two minutes, whichever backdrop is in use. Off: it stays where it was and sways a little."
	turn.toggled.connect(func(on: bool) -> void: Settings.set_value("interface", "backdrop_turn", on))
	box.add_child(turn)
	var sounds := MenuKit.checkbox("Play the backdrop's sounds", bool(Settings.get_value("interface", "backdrop_sounds")))
	sounds.name = "Sounds"
	sounds.tooltip_text = "The machines, weapons and everything else the backdrop shows are heard, more quietly than in a game. Settings > Sound's volumes count here too."
	sounds.toggled.connect(func(on: bool) -> void: Settings.set_value("interface", "backdrop_sounds", on))
	box.add_child(sounds)
	var from_world := MenuKit.menu_button("Choose from a world…")
	from_world.name = "ChooseFromAWorld"
	from_world.tooltip_text = "Load a save, go to the spot you want, then Esc > Use this view as the menu backdrop.\nSettings > Factorio > Factorio's saves decides what saving does. Play them as they are: saving writes into your save; Zenith asks before it first does, with a backup. Always play a copy: a save of Factorio's own is never written to."
	_on(from_world, func() -> void:
		_clear_overlays()
		_show_worlds("load"))
	from_world.visible = state == State.MENU  # (in a game the Esc menu's own button takes the view)
	box.add_child(from_world)
	var row: Array = MenuKit.dialog_buttons("Back", "")
	box.add_child(row[0])
	_on(row[1], _pop_overlay, "gui-back")
	_push_overlay(o)


## What the window says: the backdrop shown (`called`, "" for the default; not `readable`: the default instead of it)
## and how to add one.
static func _shown_text(called: String, readable: bool) -> String:
	var shown := "Zenith's own space platform (the default)." if MenuBackground.built_in() == BackdropList.DEFAULT \
		else "Zenith's platform over Aquilo (the default before 0.3.4)."
	if called != "":
		shown = ("\"%s\"." % called) if readable else "Zenith's own space platform: \"%s\" can't be read." % called
	if MenuBackground.forced != "":
		shown += " (This time only: %s.)" % ("--menu-backdrop=default" if MenuBackground.forced == BackdropList.DEFAULT else "--menu-backdrop=aquilo")
	return "Shown now: " + shown + "\n\nIn a game: Esc > Use this view as the menu backdrop adds the view to this list. The camera stays where you left it, and what moves there moves behind the menu too."


## One backdrop in the window's list: its name (a text box for a saved one: Enter or leaving it renames
## it), Use (greyed "In use" for the one shown) and Delete (asks first).
func _backdrop_row(list: Container, id: String, called: String, in_use: bool, on_renamed := Callable()) -> void:
	var row := HBoxContainer.new()
	row.name = "Default" if id == BackdropList.DEFAULT else id
	row.add_theme_constant_override("separation", Kit.px(8))
	row.set_meta("in_use", in_use)
	list.add_child(row)
	if BackdropList.BUILT_IN.has(id):
		var label := Kit.label(called)
		label.name = "Name"
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(label)
	else:
		var edit := MenuKit.textbox(called)
		edit.name = "Name"
		edit.max_length = BackdropList.NAME_MAX
		edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		edit.tooltip_text = "Its name: click to change it"
		var renamed := func() -> void:
			if is_instance_valid(edit) and edit.text.strip_edges() != BackdropList.name_of(id):
				if BackdropList.rename(id, edit.text) and on_renamed.is_valid():
					on_renamed.call(BackdropList.name_of(id))
		var submitted := func(_t: String) -> void:
			renamed.call()
			edit.release_focus()
		edit.text_submitted.connect(submitted)
		edit.focus_exited.connect(renamed)
		row.add_child(edit)
	var use := MenuKit.button("In use" if in_use else "Use", "FGreenButton" if not in_use else "")
	use.name = "Use"
	use.disabled = in_use
	use.tooltip_text = "Shown behind the main menu now" if in_use else "Show this behind the main menu"
	_on(use, _choose_backdrop.bind(id))
	row.add_child(use)
	if not BackdropList.BUILT_IN.has(id):
		var delete := MenuKit.button("Delete", "FRedButton")
		delete.name = "Delete"
		delete.tooltip_text = "Delete this backdrop's file"
		_on(delete, func() -> void:
			var shown := BackdropList.name_of(id)
			_show_confirm("Delete backdrop", "Delete \"%s\"? Its file is deleted for good." % (shown if shown != "" else called), "Delete", func() -> void:
				var was_shown := MenuBackground.chosen_path() == BackdropList.path_of(id)
				if not BackdropList.delete(id):
					_show_message("Error", "Couldn't delete %s." % BackdropList.path_of(id).get_file())
				if was_shown:
					_rebuild_background()
				_pop_overlay()
				_show_backdrop_window(), true))
		row.add_child(delete)
	else:
		# (Zenith's own can't be deleted: a gap the width of Delete keeps the Use buttons in one column.)
		var gap := Control.new()
		gap.custom_minimum_size = Kit.pxv(108, 28)
		row.add_child(gap)


func _choose_backdrop(id: String) -> void:
	BackdropList.use(id)
	_rebuild_background()
	_pop_overlay()
	_show_backdrop_window()


## The name the window gives the one in use: from the list, or for the old setting's file its save.
static func _backdrop_name(entries: Array, id: String, snap: Dictionary) -> String:
	for e: Dictionary in entries:
		if str(e["id"]) == id:
			return str(e["name"])
	return BackdropList.default_name(str(snap["save"]), int(snap["taken"]))


## The Esc menu's "Use this view as the menu backdrop": records the spot the camera shows
## (backdrop_recorder.gd) behind a short progress box; the game's input is off meanwhile.
func _record_backdrop() -> void:
	var rec = main.get("backdrop_recorder") if main != null else null
	var rig = main.get("rig") if main != null else null
	if rec == null or rig == null or _recording_backdrop or rec.recording():
		return  # (one at a time: a second press while one records does nothing)
	var save := launcher.save_path.get_file().get_basename() if session == "launched" and launcher.save_path != "" else BackdropList.game_name(session_address)
	var avatar = main.get("avatar")
	var now := int(Time.get_unix_time_from_system())
	# A new file each time (--menu-backdrop-save=overwrite: the one in use replaced, as before 0.2.2).
	var using := BackdropList.in_use()
	var id := using if BackdropList.overwrite and BackdropList.valid_id(using) else BackdropList.new_id(now)
	var called := BackdropList.default_name(save, now)
	var info := {"save": save, "name": called, "puppet": int(avatar.unit) if avatar != null else 0}
	# On a space platform: the menu draws space behind it, with the planet it is stopped at (menu_background.gd).
	if main.get("_space") == true:  # (null on a main without it: not in space)
		info["space"] = true
		info["planet"] = str(main.get("_sky_planet")).strip_edges()
		info["platform"] = int(main.get("_space_platform")) if main.get("_space_platform") != null else 0
		if main.get("space_sky") != null:
			info["spin"] = main.get("space_sky").spin.told()
	elif main.get("_planet_sky") != null:  # on the ground: the planet whose light the menu puts on it
		info["planet"] = str(main.get("_planet_sky").planet)
	if not rec.done.is_connected(_on_backdrop_done):
		rec.done.connect(_on_backdrop_done)
		rec.failed.connect(_on_backdrop_failed)
		rec.progress.connect(_on_backdrop_progress)
	_close_esc_menu()
	if _join_loading():
		_show_message("Menu backdrop", "The view can't be recorded yet: the game is still loading.")
		return
	DirAccess.make_dir_recursive_absolute(BackdropList.dir)
	rec.path = BackdropList.path_of(id)
	rec.belts = main.get("belt_items")
	rec.standing = func() -> Dictionary:
		var rocks: Node = main.get("passing_asteroids") if main.get("_space") == true else null
		return {"passing": rocks.told()} if rocks != null else {}
	if not rec.record(rig.focus_point(), BackdropRecorder.camera_dict(rig.camera), info):
		_show_message("Menu backdrop", "The view can't be recorded yet: the game is still loading.")
		return
	_backdrop_entry = {"id": id, "name": called, "taken": now}
	_recording_backdrop = true
	main.set_game_input(false)
	var cancel := func() -> void:
		rec.cancel()
		_end_backdrop_recording()
	_show_progress("Menu backdrop", "Recording the view…", 0.0, false, cancel)


## A recording that stopped without saying so (a script error in its end, or record() called from
## elsewhere): the progress box goes and the game's input comes back, never left waiting.
func _check_backdrop_recording() -> void:
	if not _recording_backdrop:
		return
	var rec = main.get("backdrop_recorder") if main != null else null
	if rec == null or not rec.recording():
		print("backdrop: the recording stopped without a word: the game's input is back")
		_end_backdrop_recording()


func _on_backdrop_progress(fraction: float) -> void:
	if _recording_backdrop:
		_set_progress("Recording the view…", fraction)
		# 1.0: the file is being written on the worker, and a cancel now would only drop the signal
		# while the file is still replaced, so Cancel goes grey rather than seem to work.
		if fraction >= 1.0 and _progress.get("cancel") is Button:
			(_progress["cancel"] as Button).disabled = true
			(_progress["cancel"] as Button).tooltip_text = "The recording is being saved: a moment"


func _end_backdrop_recording() -> void:
	_recording_backdrop = false
	_hide_progress()
	if state == State.PLAYING and main != null and _esc_menu == null:
		main.set_game_input(true)


## (The recorder's advance(), on the main thread, once a recording: a log line after each step, so a
## hang here shows where it stopped. The owner's second recording in one session froze after "recorded".)
func _on_backdrop_done(_path: String) -> void:
	if not _recording_backdrop:
		print("backdrop: done heard with no recording under way: ignored")
		return
	if OS.get_thread_caller_id() != OS.get_main_thread_id():
		push_error("backdrop: done heard off the main thread")
		_on_backdrop_done.call_deferred(_path)
		return
	_end_backdrop_recording()
	print("backdrop: done 1/3: the progress box gone, the game's input back")
	# (Only the menu reads it: main.gd's listener leaves interface/backdrop alone, where it used to
	# apply every game setting again over every chunk while the world still streamed in.)
	var entry := _backdrop_entry
	_backdrop_entry = {}
	var id := str(entry.get("id", _path.get_file().trim_suffix(BackdropList.EXT)))
	BackdropList.add(id, str(entry.get("name", BackdropList.OLD_NAME)), int(entry.get("taken", Time.get_unix_time_from_system())))
	BackdropList.use(id)
	print("backdrop: done 2/3: listed and the setting saved (interface/backdrop = %s)" % id)
	_show_message("Menu backdrop", "Saved. It shows at the main menu.")
	print("backdrop: done 3/3")


const JOIN_STREAM_SECONDS := 20.0


## A game on our own server that isn't open to others (whether someone has joined all the same, the bridge says).
func plays_alone() -> bool:
	return state == State.PLAYING and session == "launched" and launcher.hosting.is_empty()


## The join still loading: the loading screen up, or the chunks round the view not all drawn yet
## (the first stream after it, world.gd square_drawn). A recording waits till it is over.
func _join_loading() -> bool:
	if state != State.PLAYING or main == null:
		return true
	if _played_seconds >= JOIN_STREAM_SECONDS or Settings.arg_value("--backdrop-wait=") == "off":
		return false  # (a view at the map's edge, whose square never fills, can still be recorded)
	var world = main.get("world")
	return world != null and world.has_method("square_drawn") and not world.square_drawn(BackdropRecorder.RADIUS)


## The Esc menu's backdrop button: greyed (with why) while it can't record, else its normal tooltip.
func _set_backdrop_button(button: Button) -> void:
	button.tooltip_text = BACKDROP_RECORD_TIP
	var ready := main.get("backdrop_recorder") != null and main.get("rig") != null
	button.disabled = not ready or _recording_backdrop or main.backdrop_recorder.recording()
	if not ready:
		button.tooltip_text = "The game's camera isn't ready yet: a moment"
	elif button.disabled:
		button.tooltip_text = "Recording the view: a moment"
	elif _join_loading():
		button.disabled = true
		button.tooltip_text = "The game is still loading: a moment"


## While the Esc menu stays open with the backdrop button greyed, it is checked again about 4 times
## a second (the join's square drawn, or its 20 s over): enabled without closing and reopening.
func _refresh_backdrop_button(delta: float) -> void:
	_backdrop_button_check -= delta
	if _esc_menu == null or _backdrop_button_check > 0.0 or main == null:
		return
	_backdrop_button_check = 0.25
	var button := _esc_menu.find_child("UseAsBackdrop", true, false) as Button
	if button != null and button.disabled:
		_set_backdrop_button(button)


func _on_backdrop_failed(reason: String) -> void:
	if not _recording_backdrop:
		return
	_end_backdrop_recording()
	_show_message("Menu backdrop", "The view wasn't recorded: %s. Try again in a moment." % reason)


func _show_mods() -> void:
	var o := MenuKit.overlay(0.35)
	o.name = "Mods"
	var window := ModsWindow.new()
	window.read_only = state != State.MENU
	window.addons = main.get("addons") if main != null else null
	MenuKit.overlay_center(o).add_child(window)
	window.closed.connect(func() -> void:
		_overlays.erase(o)
		o.queue_free())
	_push_overlay(o)


## Factorio's About: versions, credits, and Wube's own credits from the install.
func _show_about() -> void:
	var o := MenuKit.overlay(0.35)
	o.name = "About"
	var parts := MenuKit.window("About")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var exe := Paths.factorio_exe()
	var fver := Paths.factorio_version(exe) if exe != "" else ""
	var lines := [
		VERSION,
		"Factorio %s (%s)" % [fver, exe] if fver != "" else "Factorio: not found (Settings → Factorio)",
		"Godot %s" % Engine.get_version_info().get("string", ""),
		"",
		CREDITS,
		"Zenith is free software under the GPL-3.0 (LICENSING.md); Wube's printable models, FUE5's models and the logo keep their own licences (CREDITS.md).",
		"Logo and icon by David (Vasillo).",
	]
	box.add_child(MenuKit.paragraph("\n".join(lines), 620))
	var credits_file := Paths.read_data_dir(exe).path_join("credits.txt") if exe != "" else ""
	if credits_file != "" and FileAccess.file_exists(credits_file):
		box.add_child(Kit.label("Factorio's credits (from your install)", "FHeading"))
		var deep: Array = Kit.deep_scroll(Kit.pxv(620, 320))
		box.add_child(deep[0])
		var text := MenuKit.paragraph(FileAccess.get_file_as_string(credits_file), 590)
		deep[1].add_child(text)
	var row: Array = MenuKit.dialog_buttons("Back", "")
	box.add_child(row[0])
	_on(row[1], _pop_overlay, "gui-back")
	_push_overlay(o)


func _show_connect() -> void:
	var o := MenuKit.overlay(0.35)
	var parts := MenuKit.window("Connect to address")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	box.add_child(MenuKit.paragraph("The address of a Factorio server that runs Zenith's relay, like 192.168.1.20:34200. A friend's game that Zenith hosts is joined from Factorio itself.", 460))
	box.add_child(MenuKit.paragraph(NetAddress.WORKS, 460))
	var last := str(Settings.get_value("factorio", "last_address"))
	var edit := MenuKit.textbox(last if last != "" else "127.0.0.1:34200")
	edit.custom_minimum_size.x = Kit.px(460)
	box.add_child(edit)
	box.add_child(MenuKit.paragraph("The server's RCON password and port, if you want: without them you can play, but not pause, save from the menu or use the server's console. They work on this computer, and in a home network or VPN when the relay was started with --rcon-port.", 460))
	var rcon_row := HBoxContainer.new()
	rcon_row.add_theme_constant_override("separation", Kit.px(6))
	var password := MenuKit.textbox("", "none")
	password.secret = true
	password.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rcon_row.add_child(password)
	var rcon_port := MenuKit.textbox("", str(DEFAULT_LOCAL_RCON_PORT))
	rcon_port.name = "RconPort"
	rcon_port.custom_minimum_size.x = Kit.px(96)
	rcon_port.tooltip_text = SettingsWindow.wrap_tooltip("Local TCP RCON port (default 34198; ignored when using a remote relay).")
	rcon_row.add_child(rcon_port)
	box.add_child(rcon_row)
	var row: Array = MenuKit.dialog_buttons("Back", "Connect")
	box.add_child(row[0])
	_on(row[1], _pop_overlay, "gui-back")
	var go := func() -> void:
		var text := edit.text.strip_edges()
		var address := parse_address(text)
		if address.is_empty():
			_show_message("Error", NetAddress.NOT_AN_ADDRESS)
			return
		var rp_text := rcon_port.text.strip_edges()
		var rp := int(rp_text) if rp_text.is_valid_int() and int(rp_text) > 0 else 0
		Settings.set_value("factorio", "last_address", text)
		_clear_overlays()
		_connect_address(str(address[0]), int(address[1]), password.text, rp)
	_on(row[2], go, "gui-green-confirm")
	var on_submit := func(_t: String) -> void: go.call()
	edit.text_submitted.connect(on_submit)
	password.text_submitted.connect(on_submit)
	rcon_port.text_submitted.connect(on_submit)
	_push_overlay(o)
	edit.grab_focus.call_deferred()


## "host:port", "host" (port 34200), "port" (this PC), "[v6 address]:port" -> [host, port]; [] when it
## isn't one. "localhost" is 127.0.0.1.
static func parse_address(text: String) -> Array:
	return NetAddress.parse(text)


func _show_hybrid() -> void:
	var o := MenuKit.overlay(0.35)
	var parts := MenuKit.window("Play the world open in Factorio (hybrid)")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var steps := [
		"Zenith draws the world that is open in Factorio on this computer, and you play your own character there. Nothing leaves this computer.",
		"1.  Link or copy the mod folder into Factorio's mods (%APPDATA%\\Factorio\\mods):\n      " + Paths.mod_dir().replace("/", "\\"),
		"2.  Add --enable-lua-udp 34200 to Factorio's launch options (Steam: Properties → Launch Options).",
		"3.  Start Factorio, load a save, then press Connect below.",
		"Inventory, crafting and machine windows work in the Factorio window as usual. Type /f3d-selftest in Factorio's console (~) to check the bridge.",
	]
	for s in steps:
		box.add_child(MenuKit.paragraph(s, 560))
	var row: Array = MenuKit.dialog_buttons("Back", "Connect")
	box.add_child(row[0])
	_on(row[1], _pop_overlay, "gui-back")
	_on(row[2], func() -> void:
		_clear_overlays()
		_connect_address("127.0.0.1", 34200), "gui-green-confirm")
	_push_overlay(o)


## Factorio's Settings: a list of its pages (Graphics, Controls, Sounds, Interface, Other, Mod
## settings; then the client's own Camera and Factorio) with Back; each page opens alone ("Graphics
## settings") with Back to the list and Confirm. `tab` opens that page straight away.
const SETTINGS_PAGES := [["Graphics", "Graphics"], ["Controls", "Controls"], ["Sounds", "Sound"], ["Interface", "Interface"],
	["Other", "Other"], ["Mod settings", "Mod settings"], ["Camera", "Camera"], ["Factorio install", "Factorio"]]


func _show_settings(tab: String) -> void:
	if _settings != null:
		return
	var o := MenuKit.overlay(0.35)
	o.name = "SettingsList"
	var parts := MenuKit.window("Settings")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var bar: HBoxContainer = box.get_child(0) as HBoxContainer
	var inner := Kit.panel("FShallowFrame")
	var buttons := VBoxContainer.new()
	buttons.add_theme_constant_override("separation", Kit.px(4))
	var results_scroll := ScrollContainer.new()
	results_scroll.name = "SettingsRootSearchResults"
	results_scroll.visible = false
	results_scroll.custom_minimum_size = Kit.pxv(360, 320)
	results_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var results_list := VBoxContainer.new()
	results_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	results_list.add_theme_constant_override("separation", Kit.px(4))
	results_scroll.add_child(results_list)
	var content_vbox := VBoxContainer.new()
	content_vbox.add_theme_constant_override("separation", 0)
	content_vbox.add_child(buttons)
	content_vbox.add_child(results_scroll)
	var pad := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(4))
	pad.add_child(content_vbox)
	inner.add_child(pad)
	box.add_child(inner)
	var close_all := func() -> void:
		_settings = null
		_settings_search_ui = {}
		_settings_close = Callable()
		o.queue_free()
	_settings_close = close_all
	for page in SETTINGS_PAGES:
		var b := MenuKit.menu_button(str(page[0]))
		b.name = "Page" + str(page[1]).replace(" ", "")
		var which := str(page[1])
		_on(b, func() -> void: _show_settings_page(which, o, close_all))
		buttons.add_child(b)
	var cached_index: Array[Dictionary] = []
	var index_built := false
	var on_root_search := func(query: String) -> void:
		var trimmed := query.strip_edges()
		for child in results_list.get_children():
			results_list.remove_child(child)
			child.queue_free()
		if trimmed == "":
			buttons.visible = true
			results_scroll.visible = false
			(parts[0] as Control).reset_size()
			return
		buttons.visible = false
		results_scroll.visible = true
		if not index_built:
			cached_index = SettingsWindow.collect_search_index(main.get("addons") if main != null else null)
			index_built = true
		var terms: Array[String] = []
		for part in trimmed.to_lower().split(" ", false):
			terms.append(part)
		var grouped := {}
		for entry in cached_index:
			var hay := str(entry["search_text"])
			var ok := true
			for t in terms:
				if not hay.contains(t):
					ok = false
					break
			if not ok:
				continue
			var entry_tab := str(entry["tab"])
			if not grouped.has(entry_tab):
				grouped[entry_tab] = []
			(grouped[entry_tab] as Array).append(entry)
		var total_hits := 0
		for t_name in SettingsWindow.TABS:
			if not grouped.has(t_name):
				continue
			var hdr := Kit.label(SettingsWindow.page_title(t_name), "FHeading")
			results_list.add_child(hdr)
			var hits: Array = grouped[t_name]
			for item in hits:
				var hit: Dictionary = item
				total_hits += 1
				var sec := str(hit["section"])
				var title := str(hit["title"])
				var label_text := title if sec == "" or sec == t_name else "%s  ·  %s" % [sec, title]
				var hit_btn := Button.new()
				hit_btn.theme_type_variation = "FListItem"
				hit_btn.name = "SearchHit_%d" % total_hits
				hit_btn.text = label_text
				hit_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
				hit_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				hit_btn.clip_text = true
				hit_btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
				var ctrl_name := str(hit["control_name"])
				var on_hit := func() -> void:
					_show_settings_page(t_name, o, close_all, ctrl_name, title)
				_on(hit_btn, on_hit)
				results_list.add_child(hit_btn)
		if total_hits == 0:
			var empty := Kit.label("No settings matching \"%s\"." % trimmed)
			empty.name = "SettingsRootSearchEmpty"
			empty.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
			results_list.add_child(empty)
		(parts[0] as Control).reset_size()
	if SettingsWindow.search_enabled():
		_settings_search_ui = MenuKit.title_search(bar, false, on_root_search, "Search all settings...")
	var row: Array = MenuKit.dialog_buttons("Back", "")
	box.add_child(row[0])
	_on(row[1], close_all, "gui-back")
	_root.add_child(o)
	_settings = o
	if tab != "":
		_show_settings_page(tab, o, close_all)


## One page of the settings over the list (hidden meanwhile): Back shows the list again.
func _show_settings_page(tab: String, list: Control, close_all: Callable, scroll_to := "", highlight_label := "") -> void:
	var o := MenuKit.overlay(0.0)
	o.name = "SettingsPage"
	var window := SettingsWindow.new()
	window.in_game = state == State.PLAYING
	window.run_game = menu_pause.run_under_menu
	window.start_tab = tab
	window.scroll_to_control = scroll_to
	window.highlight_label = highlight_label
	window.page_mode = true
	window.addons = main.get("addons") if main != null else null
	window.on_look_selected = func(look_id: String) -> void: begin_look_swap(look_id, o, window)
	if state == State.PLAYING:
		if main != null and main.has_method("_rcon"):
			window.rcon = main._rcon()
		elif session == "launched":
			window.rcon = launcher.rcon
		elif local_rcon != null and local_rcon.is_open():
			window.rcon = local_rcon
		elif remote_rcon != null and remote_rcon.is_open():
			window.rcon = remote_rcon
		window.rcon_shared = window.rcon != null and window.rcon == remote_rcon
		if main != null and main.get("hud") != null and main.hud.get("ui") != null:
			window.ask_bridge = main.hud.ui.chat.console.ask_mod
			window.tell = main.hud.show_message
	MenuKit.overlay_center(o).add_child(window)
	list.visible = false
	window.closed.connect(func() -> void:
		o.queue_free()
		if is_instance_valid(list):
			list.visible = true)
	window.confirmed.connect(func() -> void:
		o.queue_free()
		close_all.call())
	_root.add_child(o)


## What couldn't be written or read (safe_file.gd): a window in the menu, a line in a game.
func _tell_files() -> void:
	if _quitting or (state != State.MENU and state != State.PLAYING):
		return
	for text in SafeFile.untold():
		if state == State.PLAYING and main != null and main.hud != null:
			main.hud.show_message(text)
		else:
			_show_message("Zenith's files", text)
	if _unsaved != "":
		_tell_unsaved()


## What was lost as Zenith or a game ended the last time (save_files.gd note_unsaved), read as the main menu comes up. Told once: a
## window until it is closed, or a line in the game when one is started right away.
var _unsaved := ""
var _unsaved_window: Control = null
var _unsaved_shown := false


func _tell_unsaved() -> void:
	if state == State.PLAYING:
		if main == null or main.hud == null:
			return
		main.hud.show_message(_unsaved)
	elif not _unsaved_shown:
		_show_message("Your last game", _unsaved)
		_unsaved_window = _overlays.back()
		_unsaved_shown = true
		return
	elif is_instance_valid(_unsaved_window) and not _unsaved_window.is_queued_for_deletion():
		return
	_unsaved = ""
	_unsaved_shown = false
	SaveFiles.unsaved_told()


func _show_message(title: String, text: String) -> void:
	var parts: Array = MenuKit.message(title, text)
	_on(parts[1], _pop_overlay)
	_push_overlay(parts[0])
	print("menu: %s: %s" % [title, text.replace("\n", " | ")])


const BUG_TIP := "Opens GitHub's bug report page and a zip of Zenith's recent logs to add to it"


const BUG_TEXT := "Zenith packs these into one zip:\n" \
	+ "- its own logs, of this run and the two before\n" \
	+ "- the logs of the server it runs on this PC\n" \
	+ "- your own Factorio's last log\n" \
	+ "- a list of versions, your system, processor and graphics card\n\n" \
	+ "Taken out first: the local server's console password and other passwords, your user name and folder names with it, this PC's name, and the internet addresses of players and servers. Players' names in the game stay readable. Look into the zip before you attach it: everyone can read what is in a report.\n\n" \
	+ "Then GitHub's bug report page opens in your browser, and the folder with the zip. Drag the zip into the report. A GitHub account is needed to post it. GitHub gets Zenith's version and the zip's name as soon as its page opens; the zip goes there only when you drag it in."


## Report a bug: what it will open first, then the logs' zip, GitHub's page and the zip's folder
## (bug_report.gd).
func _report_bug() -> void:
	_show_confirm("Report a bug", BUG_TEXT, "Open", _send_report)


func _send_report() -> void:
	var left_out: Array = []
	var path: String = await BugReport.open(get_tree(), left_out)
	var text := BugReport.problem_text(path, left_out)
	if text != "" and is_inside_tree() and not _quitting:
		_show_message("Report a bug", text)


## "A new version is available" (update_check.gd). The "Check for updates" button (bottom left of the main
## menu) asks GitHub when clicked; "Auto check on open" (off by default) asks when the menu opens.
func _start_update_check() -> void:
	Settings.load_settings()
	if _update_check != null or not UpdateCheck.enabled():
		return
	if Settings.path != Settings.PATH and Switches.value("--update-check") != "test":
		return  # a test's own settings file
	_update_check = UpdateCheck.new()
	_update_check.name = "UpdateCheck"
	add_child(_update_check)
	_update_check.done.connect(_on_update_done)


func _update_check_button(page: Control) -> void:
	if _update_check == null:
		return
	var b := MenuKit.button("Checking..." if _update_check.busy else "Check for updates")
	b.name = "UpdateButton"
	b.disabled = _update_check.busy
	b.custom_minimum_size = Kit.pxv(150, 28)
	b.anchor_top = 1.0
	b.anchor_bottom = 1.0
	b.offset_left = Kit.px(12)
	b.offset_top = -Kit.px(70)  # above the version line
	b.offset_bottom = -Kit.px(40)
	b.offset_right = Kit.px(12) + Kit.px(150)
	page.add_child(b)
	_update_button = b
	b.pressed.connect(func() -> void:
		Sfx.play_ui("gui-click")
		b.text = "Checking..."
		b.disabled = true
		_update_check.check_now())


func _on_update_done(kind: String, version: String, current: String, url: String, manual: bool) -> void:
	if is_instance_valid(_update_button):
		_update_button.text = "Check for updates"
		_update_button.disabled = false
	if state != State.MENU:
		return
	_show_update_popup(kind, version, current, url, manual)


func _show_update_popup(kind: String, version: String, current: String, url: String, manual: bool) -> void:
	if is_instance_valid(_update_popup):
		return  # one at a time
	var o := MenuKit.overlay(0.35)
	o.name = "UpdatePopup"
	_update_popup = o
	var title := "New version available" if kind == "newer" else "Check for updates"
	var parts := MenuKit.window(title)
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var text := "Zenith %s is available. You have %s." % [version, current]
	if kind == "latest":
		text = "You have the latest version (%s)." % current
	elif kind == "failed":
		text = "Couldn't check for updates (no connection?)."
	box.add_child(MenuKit.paragraph(text, 420))
	var auto := MenuKit.checkbox("Auto check on open", UpdateCheck.auto_on())
	auto.tooltip_text = "Asks GitHub's public release page when the main menu opens, at most once in 6 hours, and only says something if a newer version exists. Sends nothing about you. Off by default."
	auto.toggled.connect(func(on: bool) -> void: Settings.set_value("interface", "update_check", on))
	box.add_child(auto)
	var offer := kind == "newer"
	var row: Array = MenuKit.dialog_buttons("Close" if (manual or not offer) else "Dismiss", "Download" if offer else "")
	if offer and not manual:
		var never := MenuKit.button("Don't show again")
		row[0].add_child(never)
		row[0].move_child(never, 1)
		_on(never, func() -> void:
			UpdateCheck.skip(version)
			_pop_overlay())
	box.add_child(row[0])
	# Esc and Close/Dismiss close it; Download opens the release's page.
	_on(row[1], _pop_overlay, "gui-back")
	if offer:
		_on(row[2], func() -> void:
			_pop_overlay()
			OS.shell_open(UpdateCheck.safe_url(url)))
	_push_overlay(o)


func _show_confirm(title: String, text: String, confirm_text: String, on_confirm: Callable, danger := false) -> void:
	var o := MenuKit.overlay(0.35)
	var parts := MenuKit.window(title)
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	box.add_child(MenuKit.paragraph(text, 420))
	var row: Array = MenuKit.dialog_buttons("Cancel", "" if danger else confirm_text)
	if danger:
		var red := MenuKit.button(confirm_text, "FRedButton")
		row[0].add_child(red)
		row[2] = red
	box.add_child(row[0])
	_on(row[1], _pop_overlay, "gui-back")
	_on(row[2], func() -> void:
		_pop_overlay()
		on_confirm.call())
	_push_overlay(o)


# --- the performance test --------------------------------------------------------------------

## --perf-test's exit code in a public download, which has no performance test.
const PERF_NOT_IN_BUILD := 3
const PERF_TIP := "Measures how smoothly Zenith runs on this PC: Factorio in the background on a test map of its own, Zenith full screen for each test, then one text file to send"


## The performance test (perf_test.gd, docs/PERFORMANCE-TEST.md): what it does, and its three modes.
func _show_perf_test() -> void:
	if state != State.MENU or _perf != null or not Settings.dev_tools():
		return
	var o := MenuKit.overlay(0.35)
	o.name = "PerfTestChoice"
	var parts := MenuKit.window("Performance test")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	box.add_child(MenuKit.paragraph("This measures how smoothly Zenith runs on this PC. It starts Factorio in the background on a test map of its own, builds the same small factory every time and lets Zenith look at it standing still and running laps round it, full screen, a few times. Your own saves, mods and settings are not touched. At the end it writes one text file to send back.\n\nClose other games first. While it runs, please leave the mouse and keyboard alone and don't run anything heavy; Esc stops it.", 540))
	var inner := Kit.panel("FShallowFrame")
	var pad := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(8))
	var buttons := VBoxContainer.new()
	buttons.name = "Modes"
	buttons.add_theme_constant_override("separation", Kit.px(4))
	pad.add_child(buttons)
	inner.add_child(pad)
	box.add_child(inner)
	for id in PerfTest.MODE_ORDER:
		var m: Array = PerfTest.MODES[id]
		var b := MenuKit.menu_button("%s, %s" % [m[0], m[1]], id == "default")
		b.name = "Perf" + str(m[0])
		b.tooltip_text = str(m[2])
		var mode_id: String = id
		_on(b, func() -> void: _start_perf_test(mode_id), "gui-green-confirm" if id == "default" else "gui-click")
		buttons.add_child(b)
		var what := Kit.label("    " + str(m[2]))
		what.add_theme_color_override("font_color", Kit.DISABLED_TEXT)
		buttons.add_child(what)
	var row: Array = MenuKit.dialog_buttons("Cancel", "")
	box.add_child(row[0])
	_on(row[1], _pop_overlay, "gui-back")
	_push_overlay(o)


## Runs the test in `mode_id`, then shows its results (or quits, for --perf-test=<mode>).
func _start_perf_test(mode_id: String, quit_after := false) -> void:
	if state != State.MENU or _perf != null or not PerfTest.MODES.has(mode_id) or not Settings.dev_tools():
		return
	state = State.BUSY
	_clear_overlays()
	var test := PerfTest.new()
	test.name = "PerfTest"
	test.mode = mode_id
	if perf_runner != null:
		test.runner = perf_runner
		perf_runner = null
	_perf = test
	add_child(test)
	_show_progress("Performance test: " + str(PerfTest.MODES[mode_id][0]), "Getting ready…", 0.0, false, func() -> void: test.cancel())
	test.progress.connect(_set_progress)
	# This window stays behind the test's Zenith: it draws as little as it can meanwhile.
	_perf_before = {"fps": Engine.max_fps, "low": OS.low_processor_usage_mode}
	_show_background(false)
	Engine.max_fps = 10
	OS.low_processor_usage_mode = true
	print("perf test: %s mode" % mode_id)
	var outcome: Dictionary = await test.run()
	Engine.max_fps = int(_perf_before["fps"])
	OS.low_processor_usage_mode = bool(_perf_before["low"])
	var quit_asked := test.has_meta("quit")
	_perf = null
	test.queue_free()
	_hide_progress()
	state = State.MENU
	print("perf test: " + ("results in %s" % outcome["file"] if bool(outcome["ok"]) else "stopped: %s" % str(outcome["error"]).replace("\n", " | ")))
	if quit_after:
		QuitTrace.note("--perf-test quit-after, exit code %d" % int(outcome["exit_code"]))
		Bridge.disconnect_from()
		ExitGuard.arm()
		get_tree().quit(int(outcome["exit_code"]))
		return
	if quit_asked:
		QuitTrace.note("quit asked during a perf test")
		_quit(true)
		return
	_show_background(true)
	_show_main_menu()
	if bool(outcome["ok"]):
		_show_perf_results(outcome)
	elif str(outcome["error"]) != "cancelled":
		_show_message("The performance test stopped", "%s\n\nIts files are in %s" % [outcome["error"], ProjectSettings.globalize_path("user://perf-tests/work")])


## The results: a line per test, each test's full report in the debug menu's report window
## (against the last run of this mode), and the file to send.
func _show_perf_results(outcome: Dictionary) -> void:
	var o := MenuKit.overlay(0.35)
	o.name = "PerfResults"
	var parts := MenuKit.window("Performance test results")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var inner := Kit.panel("FShallowFrame")
	var pad := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(12))
	inner.add_child(pad)
	box.add_child(inner)
	var grid := GridContainer.new()
	grid.name = "Tests"
	grid.columns = 6
	grid.add_theme_constant_override("h_separation", Kit.px(20))
	grid.add_theme_constant_override("v_separation", Kit.px(4))
	pad.add_child(grid)
	for h in ["Test", "Middle frame", "Slowest 1%", "FPS", "UPS", ""]:
		grid.add_child(Kit.label(h, "FHeading"))
	var details: Control = load("res://scripts/ui/factorio/debug_menu.gd").new()
	details.name = "PerfReport"
	for report: Dictionary in outcome["reports"]:
		grid.add_child(Kit.label(str(report.get("name", "?"))))
		grid.add_child(Kit.label(PerfTest.fmt(report.get("p50")) + " ms"))
		grid.add_child(Kit.label(PerfTest.fmt(report.get("p99")) + " ms"))
		var fps: Variant = null
		if float(report.get("p50", 0.0)) > 0.0:
			fps = 1000.0 / float(report["p50"])
		grid.add_child(Kit.label(PerfTest.fmt(fps, 0)))
		grid.add_child(Kit.label(PerfTest.fmt(report.get("ups"))))
		var more := MenuKit.button("Details")
		var shown := report
		more.pressed.connect(func() -> void: details.show_report(shown))
		grid.add_child(more)
	var file := str(outcome["file"])
	box.add_child(MenuKit.paragraph("Saved as %s\nPlease send that file. It holds this PC's processor, graphics card, memory, screen and system, and the test's numbers; nothing else (no names, no files of yours)." % file, 600))
	var row: Array = MenuKit.dialog_buttons("Close", "")
	var folder := MenuKit.button("Open folder")
	folder.name = "OpenFolder"
	_on(folder, func() -> void: OS.shell_show_in_file_manager(file))
	row[0].add_child(folder)
	var copy := MenuKit.button("Copy")
	_on(copy, func() -> void: DisplayServer.clipboard_set(str(outcome["text"])))
	row[0].add_child(copy)
	box.add_child(row[0])
	_on(row[1], _pop_overlay, "gui-back")
	o.add_child(details)
	_push_overlay(o)


# --- progress --------------------------------------------------------------------------------

## A window with a progress bar, like Factorio's "Connecting to server"; over the menu (or a dark
## screen while the game world loads behind it). Cancel stops the launch.
## `can_cancel` false: without the Cancel button, for what can't be stopped (a save being written, the end of a game).
func _show_progress(title: String, text: String, fraction: float, opaque: bool, on_cancel := Callable(), can_cancel := true) -> void:
	_hide_progress()
	var o := MenuKit.overlay(0.35)
	if opaque:
		(o as ColorRect).color = Color8(26, 25, 26)
	var parts := MenuKit.window(title)
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var inner := Kit.panel("FShallowFrame")
	var pad := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(12))
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", Kit.px(8))
	pad.add_child(col)
	inner.add_child(pad)
	box.add_child(inner)
	var label := Kit.label(text)
	label.custom_minimum_size.x = Kit.px(420)
	col.add_child(label)
	var bar := Kit.progress_bar(Kit.BAR_GREEN)
	bar.max_value = 1.0
	bar.step = 0.001
	bar.value = fraction
	bar.custom_minimum_size = Kit.pxv(420, 12)
	col.add_child(bar)
	_root.add_child(o)
	_progress = {"root": o, "label": label, "bar": bar}
	if can_cancel:
		var row: Array = MenuKit.dialog_buttons("Cancel", "")
		box.add_child(row[0])
		_on(row[1], on_cancel if on_cancel.is_valid() else _cancel_launch, "gui-back")
		_progress["cancel"] = row[1]
	if _page != null:
		_page.visible = false


func _set_progress(text: String, fraction: float) -> void:
	if _progress.is_empty():
		return
	(_progress["label"] as Label).text = text
	(_progress["bar"] as ProgressBar).value = maxf((_progress["bar"] as ProgressBar).value, fraction)


func _hide_progress() -> void:
	if not _progress.is_empty():
		(_progress["root"] as Control).queue_free()
		_progress = {}
	if _page != null:
		_page.visible = true


func _on_launch_progress(text: String, fraction: float) -> void:
	_set_progress(text, fraction)


# --- staged look swap ------------------------------------------------------------------------

func _poll_look_models() -> void:
	if ModelLibrary.polled_frame < Engine.get_process_frames() - 1:
		ModelLibrary.poll()


func _restore_look_settings_ui(settings_page: Control, settings_win: Control) -> void:
	if is_instance_valid(settings_page):
		settings_page.visible = true
	if is_instance_valid(settings_win) and settings_win.has_method("refresh_current_tab"):
		settings_win.call("refresh_current_tab")
	if main != null and state == State.PLAYING and not covers_game():
		main.set_game_input(true)


func _finish_look_swap(settings_page: Control, settings_win: Control) -> void:
	if main != null and main.has_method("set_joining"):
		main.set_joining(false)
	_set_progress("Done", 1.0)
	_hide_progress()
	_look_swap = {}
	_restore_look_settings_ui(settings_page, settings_win)


## Switches `graphics/look` across frame-yielding stages with a cancellable Factorio progress window.
func begin_look_swap(target_look: String, settings_page: Control = null, settings_win: Control = null) -> void:
	if not _look_swap.is_empty():
		return
	var prev_look := str(Settings.get_value("graphics", "look"))
	if target_look == prev_look:
		return
	var prev_order: Array = ModelLibrary.wanted_packs("order")
	var prev_off: Array = ModelLibrary.wanted_packs("off")
	var prev_look_pack_ids: Array[String] = []
	for pid in ModelPacks.look_pack_ids:
		prev_look_pack_ids.append(pid)
	_look_swap_token += 1
	var token := _look_swap_token
	_look_swap = {
		"token": token,
		"prev_look": prev_look,
		"prev_before": str(Settings.get_value("graphics", "look_before")),
		"target_look": target_look,
		"prev_order": prev_order,
		"prev_off": prev_off,
		"prev_look_pack_ids": prev_look_pack_ids,
		"settings_page": settings_page,
		"settings_win": settings_win,
		"packs_changed": false,
		"cancelling": false,
	}
	if is_instance_valid(settings_page):
		settings_page.visible = false
	if main != null:
		main.set_game_input(false)
	var target_name := Looks.display_name(target_look)
	_show_progress("Switching look: " + target_name, "Preparing look…", 0.05, false, _cancel_look_swap)
	if not is_inside_tree():
		return
	await get_tree().process_frame
	if not is_inside_tree() or _look_swap_token != token:
		return

	# Stage 1: lighting, environment, shaders, UI skin (deferring synchronous pack reload).
	_set_progress("Applying lighting & shaders…", 0.15)
	await get_tree().process_frame
	if not is_inside_tree() or _look_swap_token != token:
		return
	if main != null:
		main.defer_look_pack_sync = true
	Settings.remember_look(prev_look, target_look)
	Settings.set_value("graphics", "look", target_look)
	if main != null:
		main.defer_look_pack_sync = false
	await get_tree().process_frame
	if not is_inside_tree() or _look_swap_token != token:
		return

	# Stage 2: let active model jobs finish without stalling, then switch paired model packs.
	_set_progress("Switching model packs…", 0.25)
	await get_tree().process_frame
	if not is_inside_tree() or _look_swap_token != token:
		return
	var drain_t0 := Time.get_ticks_msec()
	while ModelLibrary.pending_count() > 0 and Time.get_ticks_msec() - drain_t0 < 1500:
		_poll_look_models()
		await get_tree().process_frame
		if not is_inside_tree() or _look_swap_token != token:
			return
	var packs_changed: bool = main.apply_look_packs_for(target_look) if main != null and main.has_method("apply_look_packs_for") \
		else ModelLibrary.sync_look_packs(target_look, Looks.look_pack_map(), Looks.known_look_packs())
	if _look_swap_token != token:
		return
	_look_swap["packs_changed"] = packs_changed
	var pack_t0 := Time.get_ticks_msec()
	while not ModelPacks.is_ready() and Time.get_ticks_msec() - pack_t0 < LOOK_SWAP_GRACE_MSEC:
		_poll_look_models()
		var pack_frac := 0.30 + 0.20 * clampf(float(Time.get_ticks_msec() - pack_t0) / 4000.0, 0.0, 1.0)
		_set_progress("Preparing model packs…", pack_frac)
		await get_tree().process_frame
		if not is_inside_tree() or _look_swap_token != token:
			return

	# Stage 3: in-game chunk, model, terrain & decorative rebuilds.
	if main != null and main.get("world") != null:
		if main.has_method("set_joining"):
			main.set_joining(true)
		_set_progress("Rebuilding world…", 0.50)
		for _i in 2:
			await get_tree().process_frame
			if not is_inside_tree() or _look_swap_token != token:
				return
		var peak := 1
		var started := Time.get_ticks_msec()
		var zero_frames := 0
		while Time.get_ticks_msec() - started < LOOK_SWAP_GRACE_MSEC:
			_poll_look_models()
			var st: Dictionary = main.look_swap_status() if main.has_method("look_swap_status") else {}
			var total := int(st.get("total", 0))
			if total == 0:
				zero_frames += 1
				if zero_frames >= 2:
					break
			else:
				zero_frames = 0
				peak = maxi(peak, total)
				var msg := "Compiling shaders…"
				if not bool(st.get("packs_ready", true)):
					msg = "Preparing model packs…"
				elif int(st.get("models", 0)) > 0:
					msg = "Loading models… (%d left)" % int(st["models"])
				elif int(st.get("terrain", 0)) > 0:
					msg = "Rebuilding terrain… (%d left)" % int(st["terrain"])
				elif int(st.get("chunks", 0)) > 0:
					msg = "Rebuilding world… (%d chunks left)" % int(st["chunks"])
				elif int(st.get("decoratives", 0)) > 0:
					msg = "Rebuilding decoratives… (%d left)" % int(st["decoratives"])
				var frac := 0.50 + 0.48 * clampf(1.0 - float(total) / float(peak), 0.0, 1.0)
				_set_progress(msg, frac)
			await get_tree().process_frame
			if not is_inside_tree() or _look_swap_token != token:
				return

	_finish_look_swap(settings_page, settings_win)


func _cancel_look_swap() -> void:
	if _look_swap.is_empty() or bool(_look_swap.get("cancelling", false)):
		return
	_look_swap["cancelling"] = true
	_look_swap_token += 1
	var prev_look := str(_look_swap.get("prev_look", "factorio"))
	var prev_before := str(_look_swap.get("prev_before", "factorio"))
	var prev_order_v: Variant = _look_swap.get("prev_order", [])
	var prev_order: Array = prev_order_v if prev_order_v is Array else []
	var prev_off_v: Variant = _look_swap.get("prev_off", [])
	var prev_off: Array = prev_off_v if prev_off_v is Array else []
	var prev_ids_v: Variant = _look_swap.get("prev_look_pack_ids", [])
	var prev_ids: Array[String] = []
	if prev_ids_v is Array:
		for pid in (prev_ids_v as Array):
			prev_ids.append(str(pid))
	var packs_changed := bool(_look_swap.get("packs_changed", false))
	var settings_page := _look_swap.get("settings_page", null) as Control
	var settings_win := _look_swap.get("settings_win", null) as Control

	if _progress.has("cancel") and is_instance_valid(_progress["cancel"]):
		(_progress["cancel"] as Button).disabled = true
	if _progress.has("label") and is_instance_valid(_progress["label"]):
		(_progress["label"] as Label).text = "Cancelling — restoring %s…" % Looks.display_name(prev_look)
	if not is_inside_tree():
		_finish_look_swap(settings_page, settings_win)
		return
	await get_tree().process_frame
	if not is_inside_tree():
		return

	if main != null:
		main.defer_look_pack_sync = true
	Settings.set_value("graphics", "look_before", prev_before)
	Settings.set_value("graphics", "look", prev_look)
	if main != null:
		main.defer_look_pack_sync = false
	await get_tree().process_frame
	if not is_inside_tree():
		return

	if packs_changed:
		if main != null and main.has_method("restore_look_packs"):
			main.restore_look_packs(prev_order, prev_off, prev_ids)
		else:
			Settings.set_value("model_packs", "order", prev_order.duplicate())
			Settings.set_value("model_packs", "off", prev_off.duplicate())
			ModelPacks.set_look_pack_ids(prev_ids)
			ModelLibrary.apply_packs()
		var t0 := Time.get_ticks_msec()
		while not ModelPacks.is_ready() and Time.get_ticks_msec() - t0 < 5000:
			_poll_look_models()
			await get_tree().process_frame
			if not is_inside_tree():
				return

	_finish_look_swap(settings_page, settings_win)


# --- launching and connecting ----------------------------------------------------------------

## `map_settings`: map_gen.gd settings, or a preset's name. `host` set: hosted on the network. `into`: the new save's path,
## "" for Zenith's saves folder. `mods`: the world's own list (launcher create_map).
func _create_and_launch(save_name: String, map_settings: Variant, seed_text: String, exchange := "", host := {}, into := "", mods: Variant = null) -> void:
	if state != State.MENU:
		return
	var no := _name_problem(save_name, into)  # (--menu-new=; New game has looked already)
	if no != "":
		print("menu: no new world: ", no)
		_show_message("Error", no)
		return
	state = State.BUSY
	_clear_overlays()
	var path := into if into != "" else Paths.saves_dir().path_join(save_name + ".zip")
	_show_progress("New game: " + save_name, "Creating map…", 0.02, false)
	var ok: bool = await launcher.create_map(path, map_settings, seed_text, exchange, mods)
	if _given_up():
		return  # cancelled meanwhile
	if not ok:
		_hide_progress()
		state = State.MENU
		_show_message("Map creation failed", launcher.error)
		return
	var mark := SaveFiles.world_mark(path)
	var now := SaveFiles.identity(path) if mark == "" else {}  # (without a mark it is known by what is in it)
	SaveFiles.remember(path, mark, {"made": true} if now.is_empty() else {"made": true, "sum": now["sum"], "size": now["size"]})
	if mods is Dictionary:
		var unwritten := WorldMods.keep_own(SaveFiles.world_mark(path))
		if unwritten != "":
			print("menu: the Mods window's mods are added to this world too: ", unwritten)
	state = State.MENU
	_launch(path, host)


## `exact_mods`: Load game's Sync mods with save (the save's mods only, none of the Mods window's).
func _launch(path: String, host := {}, exact_mods := false) -> void:
	if state != State.MENU:
		return
	state = State.BUSY
	StallWatchdog.mark("menu: launch start")
	_clear_overlays()
	await _save_finished()
	if _progress.is_empty():
		_show_progress(("Hosting " if not host.is_empty() else "Loading ") + _world_called(path), "Starting server…", 0.05, false)
	else:
		_set_progress("Starting server…", 0.3)
	launcher.world_save = world_save if SaveFiles.in_place() else null
	var ok: bool = await launcher.start(path, host, exact_mods)
	if _given_up():
		if ok and launcher.is_running():
			await launcher.stop(false)
		return  # cancelled meanwhile
	if not ok:
		_hide_progress()
		state = State.MENU
		_show_message("Couldn't start the server", launcher.error)
		return
	StallWatchdog.mark("menu: launch server ready")
	session = "launched"
	session_address = "127.0.0.1:%d" % launcher.udp_port
	_enter_game("127.0.0.1", launcher.udp_port, launcher.client_port, "Loading " + path.get_file().get_basename())


## Q25: loads `path` straight from a running game without visiting the main menu. Stops the current
## game/server (saving first if asked) behind the opaque loading screen, then starts the new save.
func _switch_to_save(path: String, save_current: bool, exact_mods := false) -> void:
	if state != State.PLAYING:
		return
	state = State.BUSY
	await _save_finished()
	var title := "Loading " + path.get_file().get_basename()
	var was_launched := session == "launched"
	_close_esc_menu()
	_clear_overlays()
	await _game_runs(title)
	_recording_backdrop = false
	var stop_text := "Disconnecting…"
	if was_launched:
		stop_text = "Saving and stopping the server…" if save_current else "Stopping the server…"
	_show_progress(title, stop_text, 0.05, true)
	if main != null:
		main.end_game()
	_close_rcon_connections()
	if was_launched and launcher.is_running():
		await launcher.stop(save_current)
		if launcher.unsaid != "":
			SafeFile.tell(launcher.unsaid)
			launcher.unsaid = ""
	elif is_inside_tree():
		await get_tree().process_frame  # let end_game()'s queue_free() finish before start_game()
	if _given_up():
		return  # cancelled meanwhile
	session = ""
	_set_progress("Starting server…", 0.2)
	launcher.world_save = world_save if SaveFiles.in_place() else null
	var ok: bool = await launcher.start(path, {}, exact_mods)
	if _given_up():
		if ok and launcher.is_running():
			await launcher.stop(false)
		return  # cancelled meanwhile
	if not ok:
		_hide_progress()
		state = State.MENU
		_show_background(true)
		_show_main_menu()
		_show_message("Couldn't start the server", launcher.error)
		return
	session = "launched"
	session_address = "127.0.0.1:%d" % launcher.udp_port
	_enter_game("127.0.0.1", launcher.udp_port, launcher.client_port, title)


static func local_rcon_enabled() -> bool:
	return Switches.on("--local-rcon")


static func _cli_arg_value(flag: String) -> String:
	var eq := Switches.value(flag)
	if eq != "":
		return eq
	var raw_args := Switches.args()
	for i in raw_args.size() - 1:
		if raw_args[i] == flag and not raw_args[i + 1].begins_with("--"):
			return raw_args[i + 1]
	return ""


## Resolves direct TCP RCON connection parameters for a local/LAN Factorio server from explicit
## inputs, --rcon-port / --rcon-password CLI switches, or server/data/rcon-password.txt.
static func resolve_local_rcon_config(explicit_password := "", explicit_port := 0, search_dirs: Array[String] = []) -> Dictionary:
	if not local_rcon_enabled():
		return {}
	var cli_port_str := _cli_arg_value("--rcon-port")
	var port := explicit_port
	if port <= 0 and cli_port_str.is_valid_int() and int(cli_port_str) > 0:
		port = int(cli_port_str)
	if port <= 0:
		port = DEFAULT_LOCAL_RCON_PORT
	var password := explicit_password.strip_edges()
	var is_explicit := password != "" or explicit_port > 0 or cli_port_str != ""
	if password == "":
		var cli_pw := _cli_arg_value("--rcon-password").strip_edges()
		if cli_pw != "":
			password = cli_pw
			is_explicit = true
	if password == "":
		var dirs: Array[String] = []
		if not search_dirs.is_empty():
			dirs.assign(search_dirs)
		else:
			dirs.assign([
				Paths.server_data_dir(),
				Paths.repo_dir().path_join("server/data"),
			])
		var seen := {}
		for dir in dirs:
			if dir == "" or seen.has(dir):
				continue
			seen[dir] = true
			var pw_file := dir.path_join("rcon-password.txt")
			if FileAccess.file_exists(pw_file):
				var txt := FileAccess.get_file_as_string(pw_file).strip_edges()
				if txt != "":
					password = txt
					break
	if password == "":
		return {}
	return {"port": port, "password": password, "explicit": is_explicit}


func _close_rcon_connections() -> void:
	_rcon_waiting = []
	if remote_rcon != null:
		remote_rcon.close()
		if Rcon.rcon_safe() and remote_rcon.has_method("clear_target"):
			remote_rcon.clear_target()
		remote_rcon = null
	if local_rcon != null:
		local_rcon.close()
		if Rcon.rcon_safe() and local_rcon.has_method("clear_target"):
			local_rcon.clear_target()
		local_rcon = null


## `agreed`: the public address the player has just been asked about.
func _connect_address(host: String, port: int, rcon_password := "", rcon_port := 0, agreed := "") -> void:
	if state != State.MENU:
		return
	var ip := NetAddress.kind(host)
	if ip != "":
		ip = host
	else:
		state = State.BUSY
		_show_progress("Connect to address", "Looking for %s…" % host, 0.1, false, Callable(), false)
		ip = await NetAddress.look_up_waiting(get_tree(), host)
		_hide_progress()
		if state != State.BUSY or _quitting:
			return
		state = State.MENU
		if ip == "":
			_show_message("Couldn't connect", "Can't find %s. Is the name right, and that computer on?" % host)
			return
	var public := NetAddress.kind(ip) == "public"
	if public and agreed != ip:
		_ask_public(host, ip, port, rcon_password != "")
		return
	if _background != null and _background.sounding():
		state = State.BUSY
		await _quiet_backdrop()
		if state != State.BUSY or _quitting:
			return
	_close_rcon_connections()
	_rcon_waiting = [ip, port, rcon_password] if rcon_password != "" and not public and Bridge.through_relay(ip) else []
	session = "address"
	session_address = NetAddress.text_of(host, port)
	_connected_with = [host, port, rcon_password, rcon_port, agreed]
	Bridge.public_ok = agreed
	Bridge.relay_password = str(_relay_passwords.get(NetAddress.text_of(ip, port), _relay_password_arg))
	_relay_at = NetAddress.text_of(ip, port)
	# A server on another PC goes through its relay (TCP): no UDP port of ours to pick.
	var remote: bool = Bridge.through_relay(ip)
	var listen := 0 if remote else ServerLauncher.free_udp_port(34201 if port == 34200 else port + 1)
	_enter_game(ip, port, listen, "Connecting to " + session_address)
	if not remote and local_rcon_enabled():
		var cfg := resolve_local_rcon_config(rcon_password, rcon_port)
		if not cfg.is_empty():
			_open_local_rcon(ip, cfg)


## The relays' passwords given in this run, by address; they aren't written down.
var _relay_passwords := {}
var _relay_password_arg: String = Bridge.relay_password
var _relay_at := ""
var _connected_with: Array = []
## The server's RCON through the relay ([address, port, password]), until the relay has let the game in.
var _rcon_waiting: Array = []


func _relay_let_in() -> void:
	if _rcon_waiting.is_empty():
		return
	var with := _rcon_waiting
	_rcon_waiting = []
	_open_remote_rcon(with[0], with[1], with[2])


## A public address is asked about each time, whatever was agreed to before: the way there isn't encrypted.
func _ask_public(host: String, ip: String, port: int, with_rcon: bool) -> void:
	var o := MenuKit.overlay(0.35)
	o.name = "PublicAddress"
	var parts := MenuKit.window(NetAddress.WARNING_TITLE)
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	box.add_child(MenuKit.paragraph(NetAddress.WARNING % (host if host == ip else "%s (%s)" % [host, ip]), 460))
	box.add_child(MenuKit.paragraph(NetAddress.INSTEAD, 460))
	if with_rcon:
		box.add_child(MenuKit.paragraph("The RCON password isn't sent there.", 460))
	var tick := MenuKit.checkbox(NetAddress.UNDERSTOOD, false)
	tick.name = "Understood"
	box.add_child(tick)
	var row: Array = MenuKit.dialog_buttons("Back", "Connect")
	box.add_child(row[0])
	(row[2] as Button).name = "PublicConnect"
	(row[2] as Button).disabled = true
	tick.toggled.connect(func(on: bool) -> void: (row[2] as Button).disabled = not on)
	_on(row[1], _pop_overlay, "gui-back")
	_on(row[2], func() -> void:
		if tick.button_pressed:
			_clear_overlays()
			_connect_address(ip, port, "", 0, ip), "gui-green-confirm")
	_push_overlay(o)


## A relay that wants its password, or another one than was given: asked for, then connected again.
func _ask_relay_password(why: String) -> void:
	var with := _connected_with
	var at := _relay_at
	await _leave_game(false)
	var o := MenuKit.overlay(0.35)
	o.name = "RelayPassword"
	var parts := MenuKit.window("The relay's password")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	box.add_child(MenuKit.paragraph("The relay at %s %s." % [session_address, why.trim_prefix("refused: ").get_slice(" (", 0)], 460))
	box.add_child(MenuKit.paragraph("The password is on that computer, in server/data/relay-password.txt. Zenith doesn't send it, it only shows that it knows it. Zenith forgets it when you close it.", 460))
	var edit := MenuKit.textbox("", "Password")
	edit.name = "RelayPasswordEdit"
	edit.secret = true
	box.add_child(edit)
	var row: Array = MenuKit.dialog_buttons("Back", "Connect")
	box.add_child(row[0])
	(row[2] as Button).name = "RelayPasswordConnect"
	_on(row[1], _pop_overlay, "gui-back")
	var go := func() -> void:
		if edit.text.strip_edges() == "":
			return
		_relay_passwords[at] = edit.text.strip_edges()
		_clear_overlays()
		_connect_address.callv(with)
	_on(row[2], go, "gui-green-confirm")
	edit.text_submitted.connect(func(_t: String) -> void: go.call())
	_push_overlay(o)
	edit.grab_focus.call_deferred()


## A relay that asks for no password although one was given for it: said, and connected to without one only if the player
## wants that (somebody else may answer at its address).
func _ask_no_password() -> void:
	var with := _connected_with.duplicate()
	var rcon := str(with[2]) != ""
	with[2] = ""
	var at := _relay_at
	await _leave_game(false)
	var o := MenuKit.overlay(0.35)
	o.name = "RelayNoPassword"
	var parts := MenuKit.window("This relay has no password")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	box.add_child(MenuKit.paragraph("Zenith knows a password for the relay at %s, but it asks for none. If you didn't turn it off there, another computer may be answering." % session_address, 460))
	if rcon:
		box.add_child(MenuKit.paragraph("The RCON password isn't sent this time.", 460))
	var row: Array = MenuKit.dialog_buttons("Back", "Connect without it")
	box.add_child(row[0])
	(row[2] as Button).name = "NoPasswordConnect"
	_on(row[1], _pop_overlay, "gui-back")
	_on(row[2], func() -> void:
		_relay_passwords[at] = ""
		_clear_overlays()
		_connect_address.callv(with), "gui-green-confirm")
	_push_overlay(o)


func _open_local_rcon(host: String, cfg: Dictionary) -> void:
	var rcon := Rcon.new()
	local_rcon = rcon
	var rcon_host := "127.0.0.1" if (host == "" or Bridge.is_this_pc(host)) else host
	var port := int(cfg["port"])
	var ok: bool = await rcon.open(get_tree(), port, str(cfg["password"]), rcon_host, false)
	if local_rcon != rcon:
		rcon.close()
		return
	if not ok:
		local_rcon = null
		print("menu: no local RCON at %s:%d: %s" % [rcon_host, port, rcon.error])
		if bool(cfg.get("explicit", false)) and main != null and main.hud != null:
			main.hud.show_message("No RCON on the server: " + rcon.error)
		return
	print("menu: local RCON at %s:%d" % [rcon_host, port])


## RCON through the relay at host:port (server/relay.py --rcon-port), for pausing on a server on
## another PC. Said on the HUD when it can't be had: the game plays on without it.
func _open_remote_rcon(host: String, port: int, password: String) -> void:
	var rcon := Rcon.new()
	rcon.relay_password = Bridge.relay_password
	remote_rcon = rcon
	var ok: bool = await rcon.open(get_tree(), port, password, host, true)
	if remote_rcon != rcon:
		rcon.close()  # left the game meanwhile
		return
	if not ok:
		remote_rcon = null
		print("menu: no RCON through the relay: " + rcon.error)
		if main != null and main.hud != null:
			main.hud.show_message("No RCON on the server: " + rcon.error)
		return
	print("menu: RCON through the relay at %s:%d" % [host, port])


## Builds the game world, points the bridge at the server and waits for the world (Cancel goes
## back to the menu).
func _enter_game(host: String, port: int, listen: int, title: String) -> void:
	StallWatchdog.mark("menu: launch enter game")
	_show_background(false)
	_clear_overlays()
	if _page != null:
		_page.queue_free()
		_page = null
	main.start_game()
	get_tree().root.theme = MenuKit.theme()  # the HUD set Kit's; this one has it all and the menus' too
	main.set_game_input(false)
	SettingsWindow.OtherModSettings.new_game()
	Bridge.connect_to(host, port, listen)
	StallWatchdog.mark("menu: launch connecting")
	_show_progress(title, ("Connecting to the relay at %s…" if Bridge.via_relay else "Connecting to the bridge at %s…") % session_address, 0.8, true)
	state = State.CONNECTING
	_connect_started = Time.get_ticks_msec()
	_connect_waited = 0
	_connect_last = _connect_started
	_ready_since = 0
	_settle_since = 0
	var freeze := Settings.arg_value("--connect-freeze=")  # test: the main thread stuck this many seconds while connecting
	if freeze != "":
		OS.delay_msec(int(float(freeze) * 1000.0))
	if Bridge.via_relay:
		print("menu: connecting to %s through its relay (TCP)" % session_address)
	else:
		print("menu: connecting to %s from UDP %d" % [session_address, listen])


func _update_connecting() -> void:
	if Bridge.bind_error != OK:
		_fail_connect("Can't open UDP port %d for the client. Is another client running?" % Bridge.listen_port)
		return
	if session == "launched" and not launcher.is_running():
		_fail_connect("The server stopped while the client was connecting.\n" + launcher._log_errors(0))
		return
	var relay := Bridge.relay_status() if Bridge.via_relay else ""
	if relay == "connected":
		_relay_let_in()
	if not Bridge.connected:
		menu_pause.wake_loaded(_connect_waited)
		if RelayDoor.asks_password(relay):
			_ask_relay_password(relay)
			return
		if RelayDoor.has_none(relay):
			_ask_no_password()
			return
		if relay.begins_with("refused"):
			_fail_connect("The relay at %s %s." % [session_address, relay])
			return
		if relay == "connected":
			_set_progress("Connected to the relay, waiting for the bridge…", 0.8)
		var now := Time.get_ticks_msec()
		_connect_waited += mini(now - _connect_last, CONNECT_STEP_MSEC)
		_connect_last = now
		if _connect_waited > CONNECT_TIMEOUT_MSEC:
			if relay == "connected":
				_fail_connect("The relay at %s answers, but no bridge behind it.\nIs Factorio running on that PC with --enable-lua-udp and the factorio-3d-bridge mod, and the relay's --bridge-port the same port?" % session_address)
			elif Bridge.via_relay:
				_fail_connect("No relay answers at %s (%s).\nIs python3 server/relay.py --lan running on that computer (without --lan it only lets itself in), its TCP port open in the firewall there, and this computer's address allowed (--allow; the default is the home network, a VPN such as Tailscale needs --allow 100.64.0.0/10)?" % [session_address, relay])
			else:
				_fail_connect("No answer from the bridge at %s.\nIs Factorio running with --enable-lua-udp %d and the factorio-3d-bridge mod enabled?\nOn a dedicated server with nobody connected, also check that server-settings.json has \"auto_pause\": false: a paused game runs no ticks, so the bridge never reads the hello." % [session_address, Bridge.factorio_port])
		return
	if not Bridge.world_ready:
		_set_progress("Receiving prototypes…", 0.85)
		return
	if _ready_since == 0:
		_ready_since = Time.get_ticks_msec()
		if main.has_method("set_joining"):
			main.set_joining(true)
	var chunks: int = main.loaded_chunks()
	var waited := Time.get_ticks_msec() - _ready_since
	if chunks < READY_CHUNKS and waited <= READY_GRACE_MSEC:
		_set_progress("Loading world… (%d chunks)" % chunks, 0.88 + 0.08 * minf(1.0, chunks / float(READY_CHUNKS)))
		return
	var left: int = main.join_left() if main.has_method("join_left") and Settings.arg_value("--join-warm=") != "off" else 0
	if left > 0 and waited <= WARM_GRACE_MSEC:
		_set_progress("Preparing models and shaders… (%d left)" % left, 0.96 + 0.04 * minf(1.0, float(waited) / WARM_GRACE_MSEC))
		return
	if _settle_wanted() and settle_hold(Time.get_ticks_msec(), _pipelines_built()):
		_set_progress("Preparing shaders for the first start…", 0.99)
		return
	if main.has_method("set_joining"):
		main.set_joining(false)
	_hide_progress()
	state = State.PLAYING
	_played_seconds = 0.0
	main.set_game_input(true)
	print("menu: in the game (%s, %d chunks, %d s after ready%s)" % [session_address, chunks, waited / 1000,
		", %d still preparing" % left if left > 0 else ""])
	if session == "launched" and main.get("hud") != null:
		if not launcher.added_mods.is_empty():
			main.hud.show_message("Mods from the Mods window added to this game: " + ", ".join(launcher.added_mods))
		if not launcher.left_out_mods.is_empty():
			main.hud.show_message("Left out from the Mods window: " + "; ".join(launcher.left_out_mods))
		if not launcher.unlinked_mods.is_empty():
			main.hud.show_message(launcher.unlinked_text())
	if Settings.arg_value("--menu=").get_slice(":", 0) in ["esc", "save-as", "settings"]:
		_toggle_esc_menu()
		if Settings.arg_value("--menu=") == "save-as":
			_show_save_as()
		elif Settings.arg_value("--menu=").begins_with("settings"):
			_show_settings(Settings.arg_value("--menu=").get_slice(":", 1))  # as the Esc menu's Settings button


## True when this run's boot screen compiled shaders and nobody has waited out a join yet.
func _settle_wanted() -> bool:
	var script := main.get_script() as Script
	return script != null and script.get(&"boot_compiled") == true and Settings.arg_value("--join-settle=") != "off"


## Once a frame while the loading screen is up and everything else is ready: true = keep it up.
func settle_hold(now: int, pipes: int) -> bool:
	if _settle_since == 0:
		_settle_since = now
		_settle_quiet_since = now
	elif pipes != _settle_pipes or now - _settle_last > SETTLE_LONG_FRAME_MSEC:
		_settle_quiet_since = now
	_settle_last = now
	_settle_pipes = pipes
	var held := now - _settle_since
	if held < SETTLE_MAX_MSEC and (held < SETTLE_MIN_MSEC or now - _settle_quiet_since < SETTLE_QUIET_MSEC):
		return true
	var script := main.get_script() as Script if main != null else null
	if script != null:
		script.set(&"boot_compiled", false)
	print("menu: first start's shaders settled after %.1f s" % (held / 1000.0))
	return false


static func _pipelines_built() -> int:
	var total := 0
	for m in [Performance.PIPELINE_COMPILATIONS_CANVAS, Performance.PIPELINE_COMPILATIONS_MESH,
			Performance.PIPELINE_COMPILATIONS_SURFACE, Performance.PIPELINE_COMPILATIONS_DRAW]:
		total += int(Performance.get_monitor(m))
	return total


func _fail_connect(text: String) -> void:
	var was := session
	await _leave_game(false)
	_show_message("Couldn't connect" if was != "launched" else "Couldn't start the game", text)


var _cancelling := false


## Whether the launch under way was cancelled while it waited for something.
func _given_up() -> bool:
	return state != State.BUSY or _cancelling


func _cancel_launch() -> void:
	if _leaving or _cancelling:
		return  # (the game is ending already, once what is being saved is written)
	if remote_rcon != null:
		remote_rcon.drain_idle()
	if local_rcon != null:
		local_rcon.drain_idle()
	match state:
		State.BUSY:
			# _launch / _switch_to_save sees this when start() returns. BUSY until then: no other world is loaded
			# while the cancelled one still copies its save.
			_cancelling = true
			_hide_progress()
			_show_progress("Cancelling", "Stopping the server…" if launcher.is_running() else "Waiting for the last step to finish…", 0.5, false, Callable(), false)
			await launcher.cancel_start()
			_cancelling = false
			if _quitting:
				return  # (the window was closed meanwhile)
			state = State.MENU
			_hide_progress()
			_show_background(true)
			_show_main_menu()
		State.CONNECTING:
			await _leave_game(false)


func _server_died() -> void:
	world_save.server_died()
	await _leave_game(false)
	_show_message("The server stopped", "The Factorio server has stopped.\n" + launcher._log_errors(0))


## Back to the main menu: closes the game, stops our server (saving first if asked).
func _leave_game(save: bool) -> void:
	if _leaving:  # (the server has died while the player was leaving)
		while _leaving and is_inside_tree():
			await get_tree().process_frame
		return
	_leaving = true
	state = State.BUSY
	await _save_finished()
	_close_esc_menu()
	_clear_overlays()
	await _game_runs("Exit to menu")
	_recording_backdrop = false  # (main.gd end_game stops the recording)
	if main != null:
		main.end_game()
	_close_rcon_connections()
	if session == "launched" and launcher.is_running():
		_show_progress("Exit to menu", "Saving and stopping the server…" if save else "Stopping the server…", 0.3, true, Callable(), false)
		await launcher.stop(save)
	_hide_progress()
	session = ""
	state = State.MENU
	_leaving = false
	_show_background(true)
	_show_main_menu()
	_say_unsaid()
	combine.at_start(true)


var _leaving := false


## A save being written is finished first: nothing else touches the copy or the save meanwhile.
func _save_finished() -> void:
	while (world_save.busy() or _copy_saving) and is_inside_tree():
		await get_tree().process_frame


## A game paused by the menu runs again, before its server is left.
func _game_runs(title: String) -> void:
	if menu_pause.paused:
		_show_progress(title, "Stopping the server…", 0.1, true, Callable(), false)
	await menu_pause.let_go()


func _exit_to_menu(save: bool) -> void:
	await _leave_game(save)
	if _quit_after_exit:
		print("menu: --menu-quit-after-exit")
		QuitTrace.note("--menu-quit-after-exit")
		_quit(false)


var _quitting := false
var _close_after_save := false
var _copy_saving := false


## The menu's sounds fade out rather than stop dead: half a second.
func _quiet_backdrop() -> void:
	var until := Time.get_ticks_msec() + 700
	while _background != null and is_inside_tree() and _background.sounding() and Time.get_ticks_msec() < until:
		_background.let_sounds(false)
		await get_tree().process_frame


## Quits the program; our server is stopped first (saved when `save`).
func _quit(save: bool) -> void:
	if _quitting or menu_pause.letting_go:
		return
	_close_after_save = false
	if state == State.BUSY and launcher.making_map:
		_cancel_launch()  # (the window closed instead of Cancel: nothing half made stays among the player's saves either)
	if _cancelling:
		_quitting = true  # (so the menu doesn't come back first, _cancel_launch)
		while _cancelling and is_inside_tree():
			await get_tree().process_frame
	elif state == State.BUSY and launcher._stopping:
		return
	await _save_finished()
	if _perf != null:
		# The test's Zenith and server stop first; its own clean-up then quits (_start_perf_test).
		_perf.set_meta("quit", true)
		_perf.cancel()
		return
	_close_esc_menu()
	await _game_runs("Quit")
	if launcher.world_save != null and state != State.PLAYING:
		save = false  # nothing was played yet
	if main != null and state in [State.PLAYING, State.CONNECTING]:
		main.end_game()
	_close_rcon_connections()
	if launcher.is_running():
		state = State.BUSY
		_show_progress("Quit", "Saving and stopping the server…" if save else "Stopping the server…", 0.5, true, Callable(), false)
		await launcher.stop(save)
	if launcher.unsaid != "" and not world_save.windowless:  # (read before Zenith goes; closing again goes at once)
		_hide_progress()
		_say_unsaid()
		while not _overlays.is_empty() and is_inside_tree():
			await get_tree().process_frame
	Bridge.disconnect_from()
	ExitGuard.arm()
	_quitting = true
	state = State.BUSY  # (nothing starts a game meanwhile)
	if _background != null and _background.sounding():
		await _quiet_backdrop()
	# The renderer on its own thread: its queue drained (a frame drawn) before Godot stops it, so nothing of ours
	# is left waiting on it. A minimised window draws none, so not for long.
	if int(ProjectSettings.get_setting("rendering/driver/threads/thread_model", 1)) == 2 and is_inside_tree():
		var drawn := [false]
		RenderingServer.frame_post_draw.connect(func() -> void: drawn[0] = true, CONNECT_ONE_SHOT)
		var until := Time.get_ticks_msec() + 500
		while not drawn[0] and Time.get_ticks_msec() < until:
			await get_tree().process_frame
	get_tree().quit()


# --- the in-game menu ------------------------------------------------------------------------

func _toggle_esc_menu() -> void:
	if _esc_menu != null:
		_close_esc_menu()
		return
	# Factorio 2.1's "Game menu": Resume (green), Restart, Load game, Save game, Settings, then the
	# red Exit at the bottom left. The client adds Save as (Factorio's Save game asks for the name),
	# Players in a game with other players, and Exit asks where to: the menu or the desktop.
	var o := MenuKit.overlay(0.35)
	o.name = "EscMenu"
	var parts := MenuKit.window("Game menu")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var inner := Kit.panel("FShallowFrame")
	var buttons := VBoxContainer.new()
	buttons.add_theme_constant_override("separation", Kit.px(4))
	var pad := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, Kit.px(4))
	pad.add_child(buttons)
	inner.add_child(pad)
	box.add_child(inner)
	var cont := MenuKit.menu_button("Resume", true)
	cont.name = "Resume"
	_on(cont, _close_esc_menu, "gui-green-confirm")
	buttons.add_child(cont)
	var can_save := session == "launched" and (launcher.rcon.is_open() or (Rcon.rcon_safe() and launcher.is_running() and launcher.rcon.can_reconnect()))
	var why := "Only a server started from this menu can be saved from here (use /server-save on the server's console)"
	var load := MenuKit.menu_button("Load game")
	load.name = "LoadGame"
	if _load_direct():
		load.tooltip_text = "Pick a save and load it straight from here"
		_on(load, func() -> void: _show_worlds("load", true))
	else:
		load.tooltip_text = "Leave this game (asking to save it) and pick a save to load"
		_on(load, _ask_load_game)
	buttons.add_child(load)
	var save := MenuKit.menu_button("Save game")
	save.name = "SaveGame"
	save.disabled = not can_save
	if not can_save:
		save.tooltip_text = why
	elif not _autosave_save_old() and launcher.needs_save_name():
		save.tooltip_text = "Choose a save name (autosaves aren't overwritten)"
	elif _playing_in_place():
		save.tooltip_text = "Save %s now: into %s" % [launcher.active_save_name(), launcher.world_path()]
	elif not _autosave_save_old() and launcher.is_autosave_session():
		save.tooltip_text = "Save %s now (loaded from %s)" % [launcher.save_target_name, launcher.save_path.get_file().get_basename()]
	else:
		save.tooltip_text = "Save %s now (/server-save)" % launcher.save_path.get_file().get_basename()
	_on(save, _save_game)
	buttons.add_child(save)
	var save_as := MenuKit.menu_button("Save as")
	save_as.name = "SaveAs"
	save_as.disabled = not can_save
	save_as.tooltip_text = why if not can_save else "Save under another name; the game goes on in that save" if _playing_in_place() \
		else "Save a copy under another name; the game goes on in this one"
	_on(save_as, _show_save_as)
	buttons.add_child(save_as)
	var settings := MenuKit.menu_button("Settings")
	settings.name = "Settings"
	_on(settings, func() -> void: _show_settings(""))
	buttons.add_child(settings)
	var addon_button := MenuKit.menu_button("Add-ons")
	addon_button.name = "Addons"
	addon_button.tooltip_text = "Zenith's add-ons: their settings and keys"
	_on(addon_button, func() -> void: _show_addons(""))
	buttons.add_child(addon_button)
	var packs_button := MenuKit.menu_button("Model packs")
	packs_button.name = "ModelPacks"
	packs_button.tooltip_text = MODEL_PACKS_TIP
	_on(packs_button, _show_model_packs)
	buttons.add_child(packs_button)
	var backdrop_button := MenuKit.menu_button("Use this view as the menu backdrop")
	backdrop_button.name = "UseAsBackdrop"
	_set_backdrop_button(backdrop_button)
	_on(backdrop_button, _record_backdrop)
	buttons.add_child(backdrop_button)
	var backdrops := MenuKit.menu_button("Menu backdrop")
	backdrops.name = "MenuBackdrop"
	backdrops.tooltip_text = BACKDROP_TIP
	_on(backdrops, _show_backdrop_window)
	buttons.add_child(backdrops)
	var bug := MenuKit.menu_button("Report a bug")
	bug.name = "ReportABug"
	bug.tooltip_text = BUG_TIP
	_on(bug, _report_bug)
	buttons.add_child(bug)
	var players := MenuKit.menu_button("Players")
	players.name = "Players"
	var show_players := func() -> void:
		_close_esc_menu()
		if main != null and main.hud != null:
			main.hud.ui.players_window.toggle()
	_on(players, show_players)
	# Factorio's single-player menu has no players; the client shows it when others play too.
	players.visible = main != null and main.hud != null and main.hud.ui.model.players.size() > 1
	buttons.add_child(players)
	var where_text := ("Server: " if session == "launched" else "Bridge: ") + session_address
	if Bridge.via_relay:
		where_text += " (another PC, through its relay%s)" % (", RCON" if remote_rcon != null and remote_rcon.is_open() else "")
	elif session != "launched" and local_rcon != null and local_rcon.is_open():
		where_text += " (RCON)"
	if session == "launched" and not launcher.hosting.is_empty():
		where_text += "  ·  hosting \"%s\" on port %d" % [launcher.hosting.get("name", ""), launcher.game_port]
	var row: Array = MenuKit.dialog_buttons("Exit", "", true)
	(row[1] as Button).name = "Exit"
	(row[1] as Button).tooltip_text = "Exit to the main menu or quit the game. " + where_text
	_on(row[1], _ask_exit, "gui-back")
	box.add_child(row[0])
	_root.add_child(o)
	_esc_menu = o
	main.set_game_input(false)
	menu_pause.want(true)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


## The Esc menu's Exit: to the main menu or out of the game (each asks to save a launched server).
func _ask_exit() -> void:
	var o := MenuKit.overlay(0.35)
	o.name = "ExitChoice"
	var parts := MenuKit.window("Exit")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var inner := Kit.panel("FShallowFrame")
	var buttons := VBoxContainer.new()
	buttons.add_theme_constant_override("separation", Kit.px(4))
	inner.add_child(buttons)
	box.add_child(inner)
	var to_menu := MenuKit.menu_button("Exit to menu")
	to_menu.name = "ExitToMenu"
	_on(to_menu, func() -> void:
		_pop_overlay()
		_ask_exit_to_menu())
	buttons.add_child(to_menu)
	var quit := MenuKit.menu_button("Quit game")
	quit.name = "QuitGame"
	_on(quit, func() -> void:
		_pop_overlay()
		_ask_quit())
	buttons.add_child(quit)
	var row: Array = MenuKit.dialog_buttons("Back", "")
	box.add_child(row[0])
	_on(row[1], _pop_overlay, "gui-back")
	_push_overlay(o)


func _close_esc_menu() -> void:
	if _esc_menu == null:
		return
	_esc_menu.queue_free()
	_esc_menu = null
	menu_pause.want(false)
	if state == State.PLAYING and main != null:
		main.set_game_input(true)


## A world of ours, played in place: saving asks and writes it back (world_save.gd).
func _playing_in_place() -> bool:
	return session == "launched" and launcher.world_save != null and not world_save.world.is_empty()


## The world being played on our own server, for world_facts.gd: {} for none and in somebody else's game. "ref" stays the same
## Dictionary while it is that world, "saved" changes whenever its save was written.
func played_world() -> Dictionary:
	if state != State.PLAYING or session != "launched":
		return {}
	var in_place := _playing_in_place()
	if not in_place:
		if launcher.world_save != null:
			return {}
		if str(_played_copy.get("path", "")) != launcher.save_path:
			_played_copy = {"path": launcher.save_path, "name": launcher.active_save_name()}
	var world: Dictionary = world_save.world if in_place else _played_copy
	return {"ref": world, "in_place": in_place, "mark": str(world.get("mark", "")), "name": str(world["name"]), "path": str(world["path"]),
		"pending": bool(world.get("pending", false)), "saved": WorldFacts.saved_as(world), "surface": main.world.surface_index if main != null and main.world != null else 0}


## (Worlds always played as a copy, --save-mode=copy, have no world_save.gd to know them.)
var _played_copy := {}


## Where a game's facts are asked for; null while no game is ready to answer.
func facts_model() -> Object:
	return main.hud.ui.model if Bridge.world_ready and main != null and main.hud != null else null


## /server-save typed in the game: Save game. False when the world isn't one Zenith writes back.
func save_from_console() -> bool:
	if not _playing_in_place():
		return false
	_save_game()
	return true


func _save_in_place(as_new: bool) -> void:
	_open_esc_menu()
	var ok := false
	if as_new:
		ok = await world_save.save_as()
	else:
		ok = await world_save.save()
	var want_close := _close_after_save
	_close_after_save = false
	if ok:
		if want_close:
			_quit(false)
			return
		_close_esc_menu()
		if main != null and main.hud != null:
			main.hud.show_message(world_save.said)


## The questions come over the Esc menu: the game's own input is off then and the mouse is there.
func _open_esc_menu() -> void:
	if _esc_menu == null and main != null and state == State.PLAYING:
		_toggle_esc_menu()


## The window is closed in a game: asked whether to save, unless nothing was played since the last save. Closed again while it asks (or says
## why it couldn't save): what was played stays in Zenith's copy, on the load screen, and the program ends.
## Closed while a save is already writing: waits until it is safely written, then closes by itself.
func _close_window() -> void:
	if world_save.busy():
		_close_after_save = true
		return
	var asked := func(o: Control) -> bool: return is_instance_valid(o) and str(o.name).begins_with("AskSave")
	if world_save.asking() or _overlays.any(asked):
		_close_after_save = false
		_quit(true)
		return
	_open_esc_menu()
	_ask_quit()  # never saved without a word: what is in the save may be what the player wants back


func _save_game() -> void:
	if _playing_in_place():
		_save_in_place(false)
		return
	if _copy_saving:
		return
	if not _autosave_save_old() and launcher.needs_save_name():
		_show_save_as(true)
		return
	var target_name := launcher.active_save_name()
	if target_name == "":
		target_name = launcher.save_path.get_file().get_basename()
	_copy_saving = true
	_show_progress("Save game", "Saving %s…" % target_name if target_name != "" else "Saving…", 0.3, false, Callable(), false)
	var ok: bool = await menu_pause.while_running(launcher.save)
	_copy_saving = false
	if ok:
		target_name = launcher.active_save_name()  # (another, when a newer save was left alone)
	_hide_progress()
	print("menu: save game: %s" % ("saved " + target_name if ok else launcher.error))
	var want_close := _close_after_save
	_close_after_save = false
	if ok:
		if want_close:
			_quit(true)  # as any close of a world played as a copy: its server saves it as it stops
			return
		_close_esc_menu()
		if main != null and main.hud != null:
			main.hud.show_message("Saved " + target_name)
		_say_unsaid()
	else:
		_show_message("Save game", launcher.error)


## What the last save or stop has to tell the player.
func _say_unsaid() -> void:
	if launcher.unsaid != "":
		_show_message("Save game", launcher.unsaid)
		launcher.unsaid = ""


## Factorio's "Save game" / "Save as": a name (or an existing save to overwrite), saved with RCON
## /server-save <name> and copied into the saves folder. Refuses Factorio's reserved "_autosave*"
## names (Factorio 0.18.26+ / 2.1, unless --autosave-save=old). When opened from Save game on an
## autosave (`for_save_game`), starts empty and adopts the chosen name for subsequent saves; if
## `on_saved` is set, calls it once saved (used when saving before exit/load).
func _show_save_as(for_save_game := false, on_saved := Callable()) -> void:
	if not (session == "launched" and (launcher.rcon.is_open() or (Rcon.rcon_safe() and launcher.is_running() and launcher.rcon.can_reconnect()))):
		return
	if _playing_in_place():
		_save_in_place(true)
		return
	var o := MenuKit.overlay(0.35)
	o.name = "SaveAs"
	var parts := MenuKit.window("Save game")
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var deep: Array = Kit.deep_scroll(Kit.pxv(440, 260))
	box.add_child(deep[0])
	var list := VBoxContainer.new()
	list.add_theme_constant_override("separation", 0)
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	deep[1].add_child(list)
	var initial_name := ""
	if _autosave_save_old():
		initial_name = launcher.save_path.get_file().get_basename() + " copy"
	elif not for_save_game and not launcher.needs_save_name():
		initial_name = launcher.active_save_name() + " copy"
	var name_edit := MenuKit.textbox(initial_name, "Save name")
	name_edit.name = "SaveName"
	name_edit.custom_minimum_size.x = Kit.px(440)
	for s in Saves.list():
		if s["source"] != "server":
			continue
		var b := Button.new()
		b.theme_type_variation = "FListItem"
		b.focus_mode = Control.FOCUS_NONE
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.custom_minimum_size.y = Kit.px(28)
		b.text = "  %s    %s" % [s["name"], Saves.when(int(s["modified"]))]
		var save_name := str(s["name"])
		b.pressed.connect(func() -> void: name_edit.text = save_name)
		list.add_child(b)
	box.add_child(Kit.label("Save as"))
	box.add_child(name_edit)
	var row: Array = MenuKit.dialog_buttons("Cancel", "Save")
	box.add_child(row[0])
	_on(row[1], _pop_overlay, "gui-back")
	var adopt := for_save_game or launcher.is_autosave_session()
	var go := func() -> void:
		var save_name := Saves.clean_name(name_edit.text)
		if save_name == "":
			_show_message("Save game", "Give the save a name.")
			return
		if not _autosave_save_old() and Saves.is_autosave_name(save_name):
			_show_message("Save game", Saves.CANT_SAVE_OVER_AUTOSAVES)
			return
		var target := _save_as_path(save_name)
		if SaveFiles.same_path(target, launcher.save_path) and not on_saved.is_valid():
			_pop_overlay()
			_save_game()
			return
		var save_now := func() -> void:
			_pop_overlay()
			_save_game_as(save_name, adopt, on_saved)
		if FileAccess.file_exists(target):
			_show_confirm("Save game", "Are you sure you want to overwrite %s?" % save_name, "Overwrite", save_now, true)
		else:
			save_now.call()
	(row[2] as Button).name = "SaveAsConfirm"
	_on(row[2], go, "gui-green-confirm")
	name_edit.text_submitted.connect(func(_t: String) -> void: go.call())
	_push_overlay(o)
	name_edit.grab_focus.call_deferred()


## Played as a copy: where Save as puts a world of this name. A world that is there keeps its place, the one that is played first.
func _save_as_path(save_name: String) -> String:
	var path := Paths.saves_dir().path_join(save_name + ".zip")
	var together := Saves.zenith_dir()
	if together == "":
		return path
	if SaveFiles.inside(launcher.save_path, together) and SaveFiles.same_path(launcher.save_path.get_base_dir().path_join(save_name + ".zip"), launcher.save_path):
		return launcher.save_path
	var there := together.path_join(save_name + ".zip")
	return there if FileAccess.file_exists(there) and not FileAccess.file_exists(path) else path


func _save_game_as(save_name: String, adopt_target := false, on_saved := Callable()) -> void:
	if _copy_saving:
		return
	_copy_saving = true
	_show_progress("Save game", "Saving %s…" % save_name, 0.3, false, Callable(), false)
	var target := _save_as_path(save_name)
	if target.get_base_dir() == Paths.saves_dir():
		target = ""  # (where it goes unless told otherwise)
	var ok: bool = await menu_pause.while_running(launcher.save_as.bind(save_name, target))
	_copy_saving = false
	_hide_progress()
	print("menu: save as %s: %s" % [save_name, "saved" if ok else launcher.error])
	var want_close := _close_after_save
	_close_after_save = false
	if ok:
		if adopt_target and not _autosave_save_old():
			launcher.adopt_save_target(save_name, target)
		if want_close:
			_quit(true)  # (the save under the new name isn't the server's own: that one is written too)
			return
		if on_saved.is_valid():
			on_saved.call()
			return
		_close_esc_menu()
		if main != null and main.hud != null:
			main.hud.show_message("Saved " + save_name)
	else:
		_show_message("Save game", launcher.error)


## In the game, Load game (--load-direct=off): leave this one (our server asks to save first), then the saves.
func _ask_load_game() -> void:
	var then := func(save: bool) -> void:
		await _leave_game(save)
		_show_worlds("load")
	if session != "launched":
		_show_confirm("Load game", "Disconnect from %s? Factorio keeps running." % session_address, "Load game", func() -> void: then.call(false))
		return
	_ask_save("Load game", then)


## Like Factorio's: our server is asked whether to save; a bridge we only connected to keeps
## running.
func _ask_exit_to_menu() -> void:
	if session != "launched":
		_show_confirm("Exit to menu", "Disconnect from %s? Factorio keeps running." % session_address, "Exit to menu", func() -> void: _exit_to_menu(false))
		return
	_ask_save("Exit to menu", func(save: bool) -> void: _exit_to_menu(save))


func _ask_quit() -> void:
	QuitTrace.note("in-game Quit game")
	if session != "launched":
		_quit(false)
		return
	_ask_save("Quit game", func(save: bool) -> void: _quit(save))


var _asking_leave := false


## Leaving our server's world: whether to save it first, then `then` (called with whether the server has to save as it stops).
## `next`: the save that is loaded then.
func _ask_save(title: String, then: Callable, confirm_label := "Save and exit", next := "") -> void:
	if _asking_leave:
		return
	if _playing_in_place():
		# One window for both questions, whether to save and what about the save there is (world_save.gd).
		_asking_leave = true
		await _save_finished()
		var asks: bool = await world_save.asks_on_leaving()
		_asking_leave = false
		if state != State.PLAYING or not is_inside_tree():
			return  # (the server has died meanwhile)
		if asks:
			var ok: bool = await world_save.save(title, next)
			var want_close := _close_after_save
			_close_after_save = false
			if ok and want_close:
				_quit(false)
				return
			if ok or world_save.left:
				then.call(false)
			return
		if await world_save.nothing_unsaved():
			then.call(false)
			return
	var o := MenuKit.overlay(0.35)
	o.name = "AskSave"
	var parts := MenuKit.window(title)
	MenuKit.overlay_center(o).add_child(parts[0])
	var box: VBoxContainer = parts[1]
	var need_name := not _autosave_save_old() and launcher.needs_save_name()
	if need_name:
		box.add_child(MenuKit.paragraph(
			"Save your world first? You loaded the autosave \"%s\", so it needs a name of its own." % launcher.save_path.get_file().get_basename(), 420))
	else:
		var shown := launcher.active_save_name()
		if shown == "":
			shown = launcher.save_path.get_file().get_basename()
		box.add_child(MenuKit.paragraph("Save \"%s\" first?" % shown, 420))
	var row: Array = MenuKit.dialog_buttons("Cancel", "Save as…" if need_name else confirm_label)
	var discard := MenuKit.button("Don't save", "FRedButton")
	discard.name = "DontSave"
	discard.custom_minimum_size.y = Kit.px(32)
	row[0].add_child(discard)
	row[0].move_child(discard, 1)
	box.add_child(row[0])
	(row[2] as Button).name = "SaveConfirm"
	_on(row[1], _pop_overlay, "gui-back")
	_on(discard, func() -> void:
		_pop_overlay()
		then.call(false))
	if _playing_in_place():
		# Written into the player's save first; then the server only has to stop.
		var in_place := func() -> void:
			_pop_overlay()
			var ok: bool = await world_save.save(title, next)
			var want_close := _close_after_save
			_close_after_save = false
			if ok and want_close:
				_quit(false)
				return
			if ok or world_save.left:
				then.call(false)
		_on(row[2], in_place, "gui-green-confirm")
	elif need_name:
		var save_then := func() -> void:
			_pop_overlay()
			_show_save_as(true, func() -> void: then.call(false))
		_on(row[2], save_then, "gui-green-confirm")
	else:
		_on(row[2], func() -> void:
			_pop_overlay()
			then.call(true), "gui-green-confirm")
	_push_overlay(o)


# --- helpers ---------------------------------------------------------------------------------

func _on(button: BaseButton, f: Callable, sound := "gui-click") -> void:
	button.pressed.connect(func() -> void:
		Sfx.play_ui(sound)
		f.call())
