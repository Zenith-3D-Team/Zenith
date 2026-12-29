extends Node
## Creates maps and runs headless Factorio for the menu, with the same arguments as
## server/run-server.ps1: the server's own write-data folder (server/data: config.ini, logs, mods,
## RCON password), the repo's mod linked into its mods (a junction, so edits apply on restart),
## `--enable-lua-udp`, the game port and RCON bound to 127.0.0.1. Ports are picked free, from
## PORT_BASE up (--port-base=<n> to move them), so servers started by hand or by tests keep theirs.
##
## Progress comes from the server's log (factorio-current.log): "Loading map", then the state
## change to InGame. Stopping goes through RCON: /quit (Factorio saves the map as it quits) or,
## to leave without saving, ending the process.

signal progress(text: String, fraction: float)

const Workers := preload("res://scripts/world/workers.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const Rcon := preload("res://scripts/menu/rcon.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const MapGen := preload("res://scripts/menu/map_gen.gd")
const ModChoices := preload("res://scripts/menu/mod_choices.gd")
const WorldMods := preload("res://scripts/menu/world_mods.gd")
const Switches := preload("res://scripts/switches.gd")
const CoreSplit := preload("res://scripts/menu/core_split.gd")
const SaveFiles := preload("res://scripts/menu/save_files.gd")
const Combine := preload("res://scripts/menu/combine_saves.gd")
const MOVING := "Zenith is moving your worlds now. Try again when that is done."
const STILL_LOADING := "Zenith is still loading another world. Try again in a moment."
const BridgeLink := preload("res://scripts/menu/bridge_link.gd")
const Programs := preload("res://scripts/menu/programs.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")

## Above the ports the docs use (34197/34198/34200 for run-server.ps1, 34400s for a second game);
## Settings → Factorio → First port for servers changes it.
const PORT_BASE := 34500
## After a server has ended: how long its folder lock may take to go (stop), and how long a start waits
## for a lock nobody here holds (it then says another Factorio is using the folder).
const LOCK_RELEASE_MSEC := 15000
const LOCK_GRACE_MSEC := 3000
## How long what is left of a cancelled new world is tried to be removed, while something else holds it.
const GIVEN_UP_HELD_MSEC := 2000
const PREVIEW_TIMEOUT_MSEC := 120000
const START_TIMEOUT_MSEC := 180000
const CREATE_TIMEOUT_MSEC := 300000
## /quit: how long a save may stand still while Factorio writes it, and how long all of it may take.
const QUIT_TIMEOUT_MSEC := 30000
const QUIT_LIMIT_MSEC := 300000
## A save under way answers nothing: how long the largest world may take, and how long a save may be missing after the server
## answers again.
const SAVE_TIMEOUT_MSEC := 300000
const SAVE_SETTLE_MSEC := 10000
const UNDER_WAY_MSEC := 5000  # (the loaded save's note clears in a few ticks)

var pid := -1
var udp_port := 0
var game_port := 0
var rcon_port := 0
## A free port for the client's own UDP socket.
var client_port := 0
var save_path := ""
## The save name/path Save game and Save-on-exit write to (Q24): for a normal save this is
## save_path; for an autosave (_autosave*.zip) it is the original save it came from when known,
## or "" when unknown (Save game then asks for a name instead of overwriting the autosave).
var save_target_name := ""
var save_target_path := ""
## Worlds played in place (world_save.gd, set by front_end.gd): the server runs on a copy, and that node writes it back. null:
## as before, on the save it is given, which the server itself writes (the perf test, --save-mode=copy).
var world_save: Node = null
var _session_started := 0
## The host settings the running server was started with ({} when only this computer can join).
var hosting := {}
var error := ""
var rcon := Rcon.new()
## Saves of the played copy under way (save_working): one lets a paused game run for it and pauses it again.
var saving := 0
var _exe := ""
var _data := ""
var _password := ""
var _stopping := false
var quit_timeout_msec := QUIT_TIMEOUT_MSEC  # (a test's own)
var quit_limit_msec := QUIT_LIMIT_MSEC
## A start or a new map under way (start, create_map), and whether the player has given it up meanwhile (cancel_start).
var _starting := false
var _cancelled := false
## A new world's map is being made (create_map).
var making_map := false
var _bg_task := -1
var _bg_cancelled := false
## A map creation or preview still running (ended with the program).
var _helper_pid := -1
var _firsts := {}  # norm(path) -> the backup of a save that Zenith hasn't written yet (_keep_first)
var _unremoved := {}  # what was made of a cancelled new world and couldn't be removed
## The small process that ends the server if this program dies without stopping it.
var _watch_pid := -1
## Set before use to keep a server apart from the menu's own (the performance test, perf_game.gd):
## its own write-data folder instead of Paths.server_data_dir(), none of the player's mods linked
## in (Factorio's defaults: the DLC it finds and the bridge), its own first port, and server
## settings over the repo's server-settings.json.
var data_dir := ""
var player_mods := true
var port_base := 0
var server_settings_extra := {}
## The last start's mods from the Mods window added to the save's, and those left out with why.
var added_mods: Array = []
var left_out_mods: Array = []
## The player's mods that couldn't be linked into the server's mods folder, each "name (why)".
var unlinked_mods: Array = []
## What the player chose for the world that is started, in the launcher (world_mods.gd of()).
var _own_mods := WorldMods.NOTHING
## Factorio on the big cores of a hybrid CPU while the server runs (Settings > Other > Server, --core-split).
var core_split := CoreSplit.new()


func _process(_delta: float) -> void:
	if Rcon.rcon_safe() and is_running() and not _stopping and rcon != null:
		rcon.drain_idle()


func is_running() -> bool:
	if pid > 0 and not Programs.running(pid):
		pid = -1  # it ended by itself: its number may soon be another program's, not to be killed
	return pid > 0


func log_path() -> String:
	return _data_dir().path_join("factorio-current.log")


func _data_dir() -> String:
	return data_dir if data_dir != "" else Paths.server_data_dir()


## Creates a new map at `path` from map generator settings (map_gen.gd: {"gen", "map"}; a
## preset name works too). `exchange` is a map exchange string, loaded instead of the settings.
## `mods` (name -> on): the new world's own list, instead of the Mods window's choices (--new-world-file=).
## False with `error` on failure. One at a time with start(), and given up by cancel_start() as it is.
func create_map(path: String, settings: Variant, seed_text: String, exchange := "", mods: Variant = null) -> bool:
	if _starting:
		error = STILL_LOADING
		return false
	_starting = true
	_cancelled = false
	making_map = true
	var ok := await _create_map(path, settings, seed_text, exchange, mods)
	making_map = false
	_starting = false
	return ok and not _cancelled


func _create_map(path: String, settings: Variant, seed_text: String, exchange: String, mods: Variant) -> bool:
	if Combine.moving():
		error = MOVING
		return false
	if not await _prepare() or _cancelled:
		return false
	if player_mods and mods is Dictionary:
		if not await _write_own_mods(mods) or _cancelled:
			return false
	elif player_mods:
		write_new_game_mods()
	progress.emit("Creating map…", 0.05)
	# Made in a folder of Zenith's own, and put into the saves folder only when it is done and nothing else has its name by then: Factorio
	# itself would write over a save that came there meanwhile.
	var folder := made_path(path).get_base_dir()
	DirAccess.make_dir_recursive_absolute(folder)
	for left in DirAccess.get_files_at(folder):  # (a crash's or a cancelled one's; never a finished one that got no place)
		var file := folder.path_join(left)
		if (_unremoved.has(file) or SaveFiles.problem(file) != "") and DirAccess.remove_absolute(file) == OK:
			_unremoved.erase(file)
	var made := made_path(path)
	var args := _common() + ["--create", _native(made)] + _map_args(settings, seed_text, exchange, "create")
	if not _all_written():
		return false
	# What Factorio writes, to go again when the player gives it up.
	var written := [made, made.get_basename() + ".tmp.zip"]
	var started := Time.get_unix_time_from_system()
	var started_msec := Time.get_ticks_msec()
	var creator := Programs.start(_exe, args)
	_helper_pid = creator
	if creator <= 0:
		error = _no_start()
		return false
	print("menu: creating %s with %s" % [path, _exe])
	while Programs.running(creator):
		if _cancelled:
			Programs.stop(creator)  # (and waited for: the next world needs its server folder)
		else:
			var t := (Time.get_ticks_msec() - started_msec) / 1000.0
			progress.emit("Creating map…", 0.05 + 0.25 * (1.0 - exp(-t / 8.0)))
		if Time.get_ticks_msec() - started_msec > CREATE_TIMEOUT_MSEC:
			Programs.stop(creator)
			break
		if not is_inside_tree():
			Programs.stop(creator)
			_helper_pid = -1
			return false
		await get_tree().create_timer(0.2, true, false, true).timeout
		if not is_inside_tree():
			if Programs.running(creator):
				Programs.stop(creator)
			_helper_pid = -1
			return false
	var timed_out := Time.get_ticks_msec() - started_msec > CREATE_TIMEOUT_MSEC
	_helper_pid = -1
	if _cancelled:
		if Switches.value("--server-lock-wait", "on") != "off":
			await wait_unlocked(LOCK_RELEASE_MSEC)
		await _remove_given_up(written)
		return false
	if not FileAccess.file_exists(made) or FileAccess.get_modified_time(made) < int(started) - 1:
		var reason := _log_errors(int(started))
		# Factorio prints a bad argument or settings file only to its console ("... is not a valid
		# autoplace control name"), not to its log: run it again once to read that (issue #28).
		if not timed_out and not reason.contains("Error") and not "--create-console=off" in OS.get_cmdline_user_args():
			var out: Array = []
			Programs.run(_exe, args, out, true)
			if FileAccess.file_exists(made) and FileAccess.get_modified_time(made) >= int(started) - 1:
				return _put_made(made, path)
			var said := _console_error("\n".join(out))
			if said != "":
				reason = said + "\n" + reason
		error = "Map creation failed.\n" + reason
		return false
	return _put_made(made, path)


## Where the new world `path` is made (_create_map).
func made_path(path: String) -> String:
	return SaveFiles.free_path(_data_dir().path_join("new-world"), path.get_file().get_basename())


func _put_made(made: String, path: String) -> bool:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var why := SaveFiles.put_new(made, path)
	if why != "":
		error = "The new world is finished, but it couldn't be put into\n%s\n%s.\n\nIt is here, and Zenith won't delete it:\n%s\nMove it into that folder yourself, under a free name." % [path.get_base_dir(), why.strip_edges().trim_suffix("."), made]
	return why == ""


## What Factorio had written of a new world that was given up goes again. Something may hold a file for a moment longer than Factorio
## did (a virus scanner, a sync tool). One that stays goes when the next world is made; no list shows it.
func _remove_given_up(files: Array) -> void:
	var began := Time.get_ticks_msec()
	for f: String in files:
		while FileAccess.file_exists(f) and DirAccess.remove_absolute(f) != OK and is_inside_tree() and Time.get_ticks_msec() - began < GIVEN_UP_HELD_MSEC:
			await get_tree().create_timer(0.1, true, false, true).timeout
		if FileAccess.file_exists(f):
			print("menu: %s of the cancelled new world couldn't be removed: another program holds it. It goes when the next world is made" % f)
			_unremoved[f] = true


## The text of Factorio's console error box ("--- Error ---" ... "---"), or "".
static func _console_error(text: String) -> String:
	var lines: Array = []
	var inside := false
	for line in text.split("\n"):
		var t := line.strip_edges()
		if t.begins_with("---") and t.contains("Error"):
			inside = true
			continue
		if inside and t.begins_with("---"):
			break
		if inside and t != "":
			lines.append(t)
	return "\n".join(lines)


## Factorio's map preview (--generate-map-preview) for these settings: a PNG of `size` pixels
## around the map's centre on `planet`. The image, or null with `error`.
func generate_preview(settings: Variant, seed_text: String, exchange := "", planet := "nauvis", size := 512) -> Image:
	if not await _prepare():
		return null
	if player_mods:
		write_new_game_mods()
	var out := _data.path_join("map-presets/preview.png")
	DirAccess.make_dir_recursive_absolute(out.get_base_dir())
	if FileAccess.file_exists(out):
		DirAccess.remove_absolute(out)
	var args := _common() + ["--generate-map-preview", _native(out), "--map-preview-size", str(size),
		"--map-preview-planet", planet, "--threads", str(maxi(1, OS.get_processor_count() - 1))] + _map_args(settings, seed_text, exchange, "preview")
	if not _all_written():
		return null
	var started := Time.get_unix_time_from_system()
	var started_msec := Time.get_ticks_msec()
	var maker := Programs.start(_exe, args)
	_helper_pid = maker
	if maker <= 0:
		error = _no_start()
		return null
	while Programs.running(maker):
		if Time.get_ticks_msec() - started_msec > PREVIEW_TIMEOUT_MSEC:
			Programs.stop(maker)
			break
		if not is_inside_tree():
			Programs.stop(maker)
			_helper_pid = -1
			return null
		await get_tree().create_timer(0.1, true, false, true).timeout
		if not is_inside_tree():
			if Programs.running(maker):
				Programs.stop(maker)
			_helper_pid = -1
			return null
	_helper_pid = -1
	var image := Image.new()
	if not FileAccess.file_exists(out) or image.load(out) != OK:
		error = "Factorio made no preview.\n" + _log_errors(int(started))
		return null
	return image


## --map-gen-settings, --map-settings and the seed, or the exchange string.
func _map_args(settings: Variant, seed_text: String, exchange: String, tag: String) -> Array:
	var args: Array = []
	if exchange.strip_edges() != "":
		args += ["--exchange-string", exchange.strip_edges()]
	else:
		var s: Dictionary = settings if settings is Dictionary else MapGen.preset_settings(str(settings), _exe)
		var dir := _data.path_join("map-presets")
		DirAccess.make_dir_recursive_absolute(dir)
		var gen_file := dir.path_join("%s-gen.json" % tag)
		var map_file := dir.path_join("%s-map.json" % tag)
		var gen: Dictionary = (s.get("gen", {}) as Dictionary).duplicate(true)
		gen.erase("seed")
		_write(gen_file, JSON.stringify(gen, "  "))
		_write(map_file, JSON.stringify(s.get("map", {}), "  "))
		args += ["--map-gen-settings", _native(gen_file)]
		if tag == "create":
			args += ["--map-settings", _native(map_file)]
	if seed_text.strip_edges().is_valid_int():
		args += ["--map-gen-seed", str(int(seed_text.strip_edges()) & 0xFFFFFFFF)]
	return args


## Starts the server on a save. Returns once it is hosting (or false with `error`); the bridge
## then connects to `udp_port`. `host` ({name, description, port, password, max_players, lan})
## opens the game to normal Factorio players on the network (Multiplayer → Host); without it the
## server only listens on this computer. The save runs with its own mods and those turned on in the
## Mods window; `exact_mods` (Load game's Sync mods with save) with exactly the save's.
## One start at a time: a second one would change the world that is played under the first.
func start(path: String, host := {}, exact_mods := false) -> bool:
	if _starting:
		error = STILL_LOADING
		return false
	_starting = true
	_cancelled = false
	var ok := await _start(path, host, exact_mods)
	SaveFiles.let_go()  # (Factorio has the folder now, or nobody)
	_starting = false
	return ok and not _cancelled


## Gives up the start or the new map under way, if there is one: returns once it has come to its end, so that nothing of it goes on under what
## is loaded next. A step that can't be broken off (the copy of a big save) is waited for.
func cancel_start() -> void:
	_cancelled = true
	await stop(false)
	while _starting and is_inside_tree():
		await get_tree().process_frame


func _start(path: String, host: Dictionary, exact_mods: bool) -> bool:
	if is_running():
		await stop(true)
	# Windows lets go of Factorio's .lock a moment after the process has ended (a killed one most):
	# a start right after a stop (Load game from the game) waits for it, not fails on it.
	if Switches.value("--server-lock-wait", "on") != "off" and not await wait_unlocked(LOCK_GRACE_MSEC):
		error = "The previous server has stopped but still holds the server folder %s.\nWait a moment and try again, or pick another server data folder in Settings → Factorio." % _data_dir()
		return false
	if Combine.moving():
		error = MOVING
		return false
	if not await _prepare() or _cancelled:
		return false
	if not FileAccess.file_exists(path):
		error = "The save %s doesn't exist." % path
		return false
	var own_mods := WorldMods.of(path)  # (of the save itself: what is played is a copy)
	if world_save != null:
		if SaveFiles.played_elsewhere(_data_dir()):
			error = "Another Zenith is playing in the server folder %s.\nClose it first, or pick another server data folder in Settings → Factorio." % _data_dir()
			return false
		if not await _hold_folder():
			error = "Another Zenith is starting a world in the server folder %s.\nWait until it is there, or pick another server data folder in Settings → Factorio." % _data_dir()
			return false
		progress.emit("Copying the save…", 0.1)
		path = await world_save.open(path, _data_dir(), func() -> bool: return not _cancelled)
		if path == "":
			error = world_save.error
			return false
		save_path = path
		adopt_world(world_save.world)
	else:
		init_save_target(path)
		if save_target_path != "":
			SaveFiles.note_last(save_target_path)  # (Continue's when it is played in place again; there world_save.gd notes it)
	var plays := [save_path, save_target_path].filter(func(p: String) -> bool: return p != "" and FileAccess.file_exists(p))
	added_mods = []
	left_out_mods = []
	unlinked_mods = []
	_own_mods = own_mods
	if player_mods:
		progress.emit("Matching the save's mods…", 0.2)
		if not await _sync_mods(path, exact_mods) or _cancelled:
			return false
	var base := int(Settings.get_value("factorio", "port_base"))
	if base < 1024:
		base = PORT_BASE
	if Settings.arg_value("--port-base=").is_valid_int():
		base = int(Settings.arg_value("--port-base="))
	if port_base >= 1024:
		base = port_base
	var host_port := int(host.get("port", 34197)) if not host.is_empty() else 0
	if host_port > 0 and not _udp_free(host_port):
		error = "Port %d is in use: another Factorio server? Pick another port to host on." % host_port
		return false
	var ports := pick_ports(base, host_port)
	udp_port = ports[0]
	game_port = ports[1]
	rcon_port = ports[2]
	client_port = ports[3]
	if udp_port == 0 or game_port == 0 or rcon_port == 0 or client_port == 0:
		error = "No free ports found from %d up. Close other servers, or start this one with --port-base=<port>." % base
		return false
	var renewed := _renew_password()
	var args := _common() + [
		"--start-server", _native(path),
		"--server-settings", _native(_server_settings(host)),
		"--enable-lua-udp", str(udp_port),
		"--port", str(game_port),
		"--bind", "0.0.0.0" if not host.is_empty() else "127.0.0.1",
		"--rcon-bind", "127.0.0.1:%d" % rcon_port,
		"--rcon-password", _password,
	]
	if not _all_written():
		return false
	if bool(Settings.get_value("factorio", "verbose_logging")):
		args.append("--verbose")
	hosting = host.duplicate()
	var started := int(Time.get_unix_time_from_system())
	_session_started = started
	var started_msec := Time.get_ticks_msec()
	progress.emit("Starting server…", 0.3)
	var unkept: String = "" if world_save != null else await _keep_first(path)
	if unkept != "" or _cancelled or not is_inside_tree():
		error = unkept
		return false
	if moved_meanwhile(plays):
		error = MOVING
		return false
	pid = Programs.start(_exe, args)
	if pid <= 0:
		pid = -1
		error = _no_start()
		return false
	print("menu: server pid %d on %s: UDP %d, game %d, RCON %d" % [pid, path.get_file(), udp_port, game_port, rcon_port])
	_watch(pid)
	if world_save != null:
		world_save.note_server(pid)
	if core_split.get_parent() == null:
		add_child(core_split)
	core_split.apply(pid)  # not waited for: Windows answers while the map loads
	var loading := false
	while true:
		if not is_inside_tree():
			return false
		await get_tree().create_timer(0.25, true, false, true).timeout
		if not is_inside_tree():
			return false
		if not is_running():
			pid = -1
			error = "The server stopped while starting.\n" + _log_errors(started)
			if not added_mods.is_empty():
				error += "\nIt was loading %s from the Mods window too: load the save with Sync mods with save ticked to leave them out." % ", ".join(added_mods)
			await _start_failed()
			return false
		if Time.get_ticks_msec() - started_msec > START_TIMEOUT_MSEC:
			error = "The server didn't start within %d s.\n%s" % [START_TIMEOUT_MSEC / 1000, _log_errors(started)]
			await stop(false)
			return false
		var text := _fresh_log(started)
		if text.contains("changing state from(CreatingGame) to(InGame)"):
			break
		if text.contains("Loading map"):
			loading = true
		var t := (Time.get_ticks_msec() - started_msec) / 1000.0
		if loading:
			progress.emit("Loading map…", 0.4 + 0.3 * (1.0 - exp(-t / 6.0)))
		else:
			progress.emit("Starting server…", 0.3 + 0.1 * (1.0 - exp(-t / 3.0)))
	if renewed:
		_keep_renewed()
	progress.emit("Connecting…", 0.75)
	if not await rcon.open(get_tree(), rcon_port, _password):
		push_warning("menu: %s (saving from the menu won't work)" % rcon.error)
	return true


## The server went before it was up: its watchdog and the core watch go with it (they stayed until the next start).
func _start_failed() -> void:
	await stop(false)


## The server folder for this Zenith until its Factorio has it; false when another Zenith is starting a world there. (Its load
## screen holds the folder for a moment too: not worth failing for.)
func _hold_folder() -> bool:
	var started := Time.get_ticks_msec()
	while not SaveFiles.hold(_data_dir()):
		if Time.get_ticks_msec() - started > LOCK_GRACE_MSEC or not is_inside_tree():
			return false
		await get_tree().create_timer(0.1, true, false, true).timeout
	return true


## Whether another Zenith began to move saves since start() looked first (a big save takes a while to copy), or has moved these.
static func moved_meanwhile(plays: Array) -> bool:
	return Combine.moving() or not plays.all(func(p: String) -> bool: return FileAccess.file_exists(p))


## True when --autosave-save=old restores overwriting autosaves directly via /server-save and /quit.
static func autosave_save_old() -> bool:
	return Switches.value("--autosave-save", "new") == "old"


## True when the running save file itself is one of Factorio's reserved autosave files.
func is_autosave_session() -> bool:
	return save_path != "" and Saves.is_autosave_name(save_path)


## The save the played copy belongs to: what autosaves are of, and what the menu calls it.
func adopt_world(world: Dictionary) -> void:
	save_target_path = str(world["path"])
	save_target_name = str(world["name"]) if save_target_path != "" else ""


## The save that is played, as the load screen lists it.
func world_path() -> String:
	return save_target_path if world_save != null else save_path


## True when Save game must ask for a save name (loaded from an autosave whose origin is unknown).
func needs_save_name() -> bool:
	if world_save != null:
		return save_target_path == ""
	return not autosave_save_old() and is_autosave_session() and save_target_name == ""


## The save name Save game writes to ("" when an autosave session still needs a chosen name).
func active_save_name() -> String:
	if world_save != null:
		return save_target_name
	if autosave_save_old() or not is_autosave_session():
		return save_path.get_file().get_basename()
	return save_target_name


## For the player: what wasn't saved where they would think (front_end.gd _say_unsaid).
var unsaid := ""
var _opened_time := 0  # when the loaded autosave was made
var _wrote_target := false  # the player has chosen or written the target since it was loaded


## Sets save_path and resolves the target save for Q24 (original save when known for an autosave).
func init_save_target(path: String, origin_hint := {}) -> void:
	save_path = path
	_wrote_target = false
	_opened_time = Saves.autosave_made(path, _data_dir()) if Saves.is_autosave_name(path) else 0
	if not Saves.is_autosave_name(path):
		save_target_name = path.get_file().get_basename()
		save_target_path = path
		return
	var origin: Dictionary = origin_hint if not origin_hint.is_empty() else Saves.lookup_autosave_origin(path, _data_dir())
	var origin_name := str(origin.get("name", ""))
	save_target_path = _safe_target_path(origin_name, str(origin.get("path", ""))) if origin_name != "" and not Saves.is_autosave_name(origin_name) else ""
	if SaveFiles.other_world(save_target_path, SaveFiles.world_mark(path)):
		save_target_path = ""  # (that name is another world's now)
	save_target_name = origin_name if save_target_path != "" else ""


## Adopts a chosen non-autosave name as the session's target (after saving an autosave session).
func adopt_save_target(target_name: String, target_path := "") -> void:
	var clean := Saves.clean_name(target_name)
	if clean == "" or Saves.is_autosave_name(clean):
		return
	save_target_name = clean
	save_target_path = _safe_target_path(clean, target_path)
	_wrote_target = true


## Where the world of an autosave is saved: its own save, only ever in Zenith's saves folder or its folder among Factorio's. "" when that
## save lies elsewhere (one of Factorio's, or moved there): then saving asks for a name. One of the same name in Zenith's folder is another world.
static func _safe_target_path(target_name: String, preferred_path := "") -> String:
	var saves_root := Paths.saves_dir().replace("\\", "/").simplify_path()
	var fallback := saves_root.path_join(target_name + ".zip")
	if preferred_path == "" or Saves.is_autosave_name(preferred_path):
		return fallback
	var norm := preferred_path.replace("\\", "/").simplify_path()
	var root_prefix := saves_root.to_lower() + "/"
	return norm if norm.to_lower().begins_with(root_prefix) or SaveFiles.inside(norm, Saves.zenith_dir()) else ""


## Records an autosave just written by this server as originating from the active save (Q24).
## Headless Factorio writes autosaves beside the running save (save_path's folder); check there
## first, then Paths.saves_dir() and <data>/saves/.
func record_autosave(autosave_name: String) -> void:
	if autosave_name == "" or not Saves.is_autosave_name(autosave_name):
		return
	if save_target_name == "" or Saves.is_autosave_name(save_target_name):
		return
	var file := autosave_name.trim_suffix(".zip") + ".zip"
	var dir := _data_dir()
	var dirs: Array[String] = []
	if save_path != "":
		dirs.append(save_path.get_base_dir())
	dirs.append(Paths.saves_dir())
	dirs.append(dir.path_join("saves"))
	for d in dirs:
		if d == "":
			continue
		var candidate := d.path_join(file)
		if FileAccess.file_exists(candidate):
			# (On a worker: this is in the middle of the game, and the disk is busy with the autosave.)
			SafeFile.send(Saves._origins_path(dir), Saves.record_autosave_origin.bind(candidate, save_target_name, save_target_path, dir, _target_sum()))
			return


## Scans the running save's folder and <data>/saves for autosaves written during this session and
## records their origin.
func record_session_autosaves() -> void:
	if save_target_name == "" or Saves.is_autosave_name(save_target_name) or _session_started <= 0:
		return
	SafeFile.settle()  # (record_autosave's go into the same file)
	var dir := _data_dir()
	var dirs: Array[String] = []
	if save_path != "":
		dirs.append(save_path.get_base_dir())
	var data_saves := dir.path_join("saves")
	if not dirs.has(data_saves):
		dirs.append(data_saves)
	for d in dirs:
		if d == "" or not DirAccess.dir_exists_absolute(d):
			continue
		for file in DirAccess.get_files_at(d):
			if not file.to_lower().ends_with(".zip") or not Saves.is_autosave_name(file):
				continue
			var p := d.path_join(file)
			var made := FileAccess.get_modified_time(p)
			if made >= _session_started - 1 and (world_save == null or not Saves.autosave_recorded(p, dir)):
				Saves.record_autosave_origin(p, save_target_name, save_target_path, dir, _target_sum(made))


## The player's save as Zenith last saw it, to tell later whether it has gone on since the autosave. `made`: when the autosave
## was, if it isn't new: one from before the last save is of an earlier one.
func _target_sum(made := 0) -> String:
	if world_save == null:
		return ""
	if made > 0 and made <= int(world_save.world.get("saved_at", 0)):
		return "earlier"
	return str(world_save.world.get("identity", {}).get("sum", ""))


func _run_rcon_retry(command: String, timeout_msec := Rcon.TIMEOUT_MSEC) -> String:
	if not Rcon.rcon_safe():
		return await rcon.run(get_tree(), command, timeout_msec)
	if not await rcon.ensure_open(get_tree()):
		return ""
	var reply: String = await rcon.run(get_tree(), command, timeout_msec)
	if not rcon.last_ok and is_running():
		if await rcon.ensure_open(get_tree()):
			reply = await rcon.run(get_tree(), command, timeout_msec)
	return reply


func _ensure_rcon_ready() -> bool:
	if not is_running():
		error = "No server to save to"
		return false
	if Rcon.rcon_safe():
		if not await rcon.ensure_open(get_tree()):
			error = "No server to save to (%s)" % rcon.error
			return false
	elif not rcon.is_open():
		error = "No server to save to"
		return false
	return true


## Saves now (RCON /server-save). When loaded from an autosave (Q24, unless --autosave-save=old),
## writes to the original/adopted save via save_as() instead of overwriting the autosave slot.
func save() -> bool:
	if not await _ensure_rcon_ready():
		return false
	if not autosave_save_old() and is_autosave_session():
		if save_target_name == "":
			error = Saves.CANT_SAVE_OVER_AUTOSAVES
			return false
		return await _save_autosaved()
	var before := FileAccess.get_modified_time(save_path)
	var reply: String = await _run_rcon_retry("/server-save")
	# The reply comes before the file is written; wait for it (a big map takes a few seconds).
	var started := Time.get_ticks_msec()
	# A missing file reads as time 0: not the new save, only the moment Factorio takes to put it there.
	var written := func() -> bool: return FileAccess.file_exists(save_path) and FileAccess.get_modified_time(save_path) != before
	while not written.call() and Time.get_ticks_msec() - started < 20000:
		if not is_inside_tree():
			return false
		await get_tree().create_timer(0.2, true, false, true).timeout
		if not is_inside_tree():
			return false
	var saved: bool = written.call()
	if saved:
		_wrote_first(save_path)
	if not saved:
		var reason := reply.strip_edges()
		if reason == "" and rcon.error != "":
			reason = rcon.error
		error = "The server didn't save (%s)" % reason
	return saved


## Played as a copy, Factorio writes the file itself. One that nothing says Zenith made or wrote (an older Zenith's world, or one the
## player put into the folder Zenith) is backed up as it is before that, as world_save.gd does before its first write: "" or why it can't be.
## A backup of the same state is used again. The world is Zenith's from its first write on (_wrote_first), not before.
func _keep_first(path: String) -> String:
	_firsts.erase(SaveFiles.norm(path))
	var out := {}
	var task := Workers.add(func() -> void: out.merge(_first_state(path)), true, "first backup")
	while not WorkerThreadPool.is_task_completed(task) and is_inside_tree():
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	if str(out["why"]) != "":
		return "Zenith has never written this save, and the backup of it couldn't be made, so nothing was overwritten: " + str(out["why"])
	if str(out["path"]) != "":
		_firsts[SaveFiles.norm(path)] = str(out["path"]).get_file()
	return ""


static func _first_state(path: String) -> Dictionary:
	var none := {"why": "", "path": ""}
	if not FileAccess.file_exists(path) or (Saves.is_autosave_name(path) and not autosave_save_old()) \
			or SaveFiles.is_plain_copy(path, SaveFiles.copies()):  # (its save is there)
		return none
	var mark := SaveFiles.world_mark(path)
	var known := SaveFiles.remembered(path, mark)
	if bool(known.get("made", false)) or ["kept", "sum", "choice"].any(func(k: String) -> bool: return str(known.get(k, "")) != ""):
		return none if mark != "" else {"why": "", "path": str(known.get("kept", ""))}  # (what Zenith writes now is to be known too)
	var there := SaveFiles.existing_backup(path)
	return none.merged(there if not there.is_empty() else SaveFiles.backup(path, true), true)


func _wrote_first(path: String) -> void:
	var key := SaveFiles.norm(path)
	if _firsts.has(key):
		var mark := SaveFiles.world_mark(path)
		var what := {"kept": _firsts[key]}
		if mark == "":  # (known by what is in it, so at each write)
			var now := SaveFiles.identity(path)
			what.merge({"sum": now.get("sum", ""), "size": now.get("size", 0)})
		else:
			_firsts.erase(key)
		SaveFiles.remember(path, mark, what)


## The running world into the copy it is played from (save_path), as Factorio alone can open it: the bridge gives the
## character back to its player for the save (`/f3d-save`, save_back.lua). {"ok", "why", "own"}: `own` is the character of a
## world nobody has joined, {} otherwise. `as_it_is`: with the character still the bridge's, for a copy that is played on in Zenith.
func save_working(as_it_is := false) -> Dictionary:
	saving += 1
	var out: Dictionary = await _save_working(as_it_is)
	if out["paused"] and is_running() and is_inside_tree():
		await _run_rcon_retry("/f3d-pause on")  # (it had to run to be saved)
	saving -= 1
	return out


## `/f3d-save`, asked until the server has taken it up: {"answer", "said"}. "A save is under way" with `first` is the answer to our
## own request only when we asked again because it got lost. Else it is what the world was saved with: the file holds the bridge's
## note of the save that wrote it, for a few ticks after loading (save_back.lua), and nothing would be written: asked again.
func _ask_save() -> Dictionary:
	var started := Time.get_ticks_msec()
	while true:
		var sent: Dictionary = await _send_save()
		var said := str(sent["reply"]).strip_edges()
		var json := JSON.new()
		var answer: Dictionary = json.data if json.parse(said) == OK and json.data is Dictionary else {}
		if not answer.get("first") is Dictionary:
			return {"answer": answer, "said": said}
		if sent["again"]:
			return {"answer": answer["first"], "said": said}
		if Time.get_ticks_msec() - started > UNDER_WAY_MSEC or not is_inside_tree():
			return {"answer": answer, "said": said}  # (not ok: its why is told)
		await get_tree().create_timer(0.2, true, false, true).timeout
	return {}


## {"reply", "again": the first reply got lost and this is the second request's}.
func _send_save() -> Dictionary:
	if not Rcon.rcon_safe():
		return {"reply": await rcon.run(get_tree(), "/f3d-save", SAVE_TIMEOUT_MSEC), "again": false}
	if not await rcon.ensure_open(get_tree()):
		return {"reply": "", "again": false}
	var reply: String = await rcon.run(get_tree(), "/f3d-save", SAVE_TIMEOUT_MSEC)
	if rcon.last_ok or not is_running() or not await rcon.ensure_open(get_tree()):
		return {"reply": reply, "again": false}
	return {"reply": await rcon.run(get_tree(), "/f3d-save", SAVE_TIMEOUT_MSEC), "again": true}


func _save_working(as_it_is: bool) -> Dictionary:
	var out := {"ok": false, "why": "", "own": {}, "paused": false}
	if not await _ensure_rcon_ready():
		out["why"] = error
		return out
	var before := SaveFiles.fingerprint(save_path)
	var half := save_path.get_basename() + ".tmp.zip"
	var started := int(Time.get_unix_time_from_system())
	if as_it_is:
		await _run_rcon_retry("/f3d-pause off")  # (a paused game isn't saved; the server ends after this)
		await _run_rcon_retry("/server-save", SAVE_TIMEOUT_MSEC)
	else:
		var asked: Dictionary = await _ask_save()
		var answer: Dictionary = asked["answer"]
		if answer.is_empty():
			out["why"] = "the server didn't answer (%s)" % (asked["said"] if asked["said"] != "" else str(rcon.error))
			return out
		if int(answer.get("ok", 0)) != 1:
			out["why"] = str(answer.get("why", "Factorio didn't save"))
			return out
		if answer.get("own") is Dictionary:
			out["own"] = answer["own"]
		out["paused"] = int(answer.get("paused", 0)) == 1
	# Factorio answers nothing while it writes; the next answer comes after it. A big world takes a while.
	await rcon.run(get_tree(), "/version", SAVE_TIMEOUT_MSEC)
	var quiet := Time.get_ticks_msec()
	while true:
		if not is_inside_tree():
			return out
		if FileAccess.file_exists(half):
			quiet = Time.get_ticks_msec()
		elif SaveFiles.fingerprint(save_path) not in ["", before]:
			break
		if not is_running() or Time.get_ticks_msec() - quiet > SAVE_SETTLE_MSEC:
			var log := _log_errors(started).strip_edges()
			out["why"] = ("the server has stopped" if not is_running() else "Factorio didn't write the save") + (": " + log if log != "" else "")
			return out
		await get_tree().create_timer(0.1, true, false, true).timeout
	out["ok"] = true
	return out


## A loaded autosave into the world it is of. A save of that world made after the autosave stays: what was played goes
## beside it, and the player is told.
func _save_autosaved() -> bool:
	var into := save_target_path
	if _wrote_target or not FileAccess.file_exists(into) or int(FileAccess.get_modified_time(into)) <= _opened_time:
		if not await save_as(save_target_name, into):
			return false
	else:
		var old := save_target_name
		into = Saves.free_path(old + " (from autosave)")
		if not await save_as(into.get_file().get_basename(), into):
			return false
		save_target_name = into.get_file().get_basename()
		save_target_path = into
		unsaid = "\"%s\" was saved after the autosave you loaded, so it was not written over. What you played is saved as \"%s\"." % [old, save_target_name]
	_wrote_target = true
	return true


## Saves a copy under another name: /server-save <name> writes <data>/saves/<name>.zip, which is
## then copied into the saves folder (or `dest_path` when provided). True once copied.
func save_as(save_name: String, dest_path := "") -> bool:
	if not await _ensure_rcon_ready():
		return false
	if not autosave_save_old() and Saves.is_autosave_name(save_name):
		error = Saves.CANT_SAVE_OVER_AUTOSAVES
		return false
	var beside := dest_path != "" and not FileAccess.file_exists(dest_path)  # (nothing was there: then what comes there stays)
	var target := dest_path if dest_path != "" else Paths.saves_dir().path_join(save_name + ".zip")
	var written := _data.path_join("saves").path_join(save_name + ".zip")
	var norm_written := written.replace("\\", "/").simplify_path()
	var norm_target := target.replace("\\", "/").simplify_path()
	var norm_save := save_path.replace("\\", "/").simplify_path()
	if norm_written != norm_target and norm_written != norm_save and FileAccess.file_exists(written):
		DirAccess.remove_absolute(written)
	var before := FileAccess.get_modified_time(written) if FileAccess.file_exists(written) else 0
	var reply: String = await _run_rcon_retry("/server-save " + save_name)
	var started := Time.get_ticks_msec()
	while Time.get_ticks_msec() - started < 30000:
		if FileAccess.file_exists(written) and FileAccess.get_modified_time(written) != before:
			# The file can appear before Factorio has finished writing it: wait for its size to settle.
			var size := _file_size(written)
			if not is_inside_tree():
				return false
			await get_tree().create_timer(0.5, true, false, true).timeout
			if not is_inside_tree():
				return false
			if size > 0 and size == _file_size(written):
				break
		if not is_inside_tree():
			return false
		await get_tree().create_timer(0.2, true, false, true).timeout
		if not is_inside_tree():
			return false
	if not FileAccess.file_exists(written) or FileAccess.get_modified_time(written) == before:
		var reason := reply.strip_edges()
		if reason == "" and rcon.error != "":
			reason = rcon.error
		error = "The server didn't save (%s)" % reason
		return false
	if norm_written != norm_target:
		DirAccess.make_dir_recursive_absolute(target.get_base_dir())
		var unkept: String = await _keep_first(target) if not beside else ""
		if unkept != "":
			error = unkept
			return false
		var why := SafeFile.copy(written, target, not beside)
		if why != "":
			error = "Saved as %s, but couldn't copy it into %s: %s." % [written, target.get_base_dir(), why.trim_suffix(".")]
			return false
		_wrote_first(target)
	return true


## Stops the server: /quit saves the map first (as Factorio does); without saving, the process is
## ended. For an autosave session (Q24), saving writes to save_target_name instead of letting /quit
## overwrite the autosave slot. Waits until it has gone.
func stop(save_first: bool) -> void:
	if _stopping:
		while _stopping and is_inside_tree():
			await get_tree().process_frame
		return
	_stopping = true
	record_session_autosaves()
	var was := pid
	var alive := is_running()
	var kept := true
	if alive:
		var can_rcon := rcon.is_open() or (Rcon.rcon_safe() and rcon.can_reconnect())
		if save_first and world_save != null:
			# Only into Zenith's copy (/quit would write it with the character still the bridge's); the load screen lists it.
			if can_rcon and is_inside_tree():
				progress.emit("Stopping the server…", 0.5)
				kept = await world_save.keep()
			else:
				kept = false
				_lost(NO_ANSWER)
		elif save_first and not can_rcon:
			_lost(NO_ANSWER)
		elif save_first and is_inside_tree():
			if not autosave_save_old() and is_autosave_session():
				if save_target_name != "":
					progress.emit("Saving %s and stopping the server…" % save_target_name, 0.5)
					if not await _save_autosaved():
						_lost(error)
				else:
					_lost("it was loaded from an autosave and has no name of its own yet")
				# Don't run /quit on an autosave: Factorio's /quit always overwrites --start-server's file.
			else:
				progress.emit("Saving and stopping the server…", 0.5)
				await _quit_and_save()
		if is_running():
			Programs.stop(pid)
			var started := Time.get_ticks_msec()
			while is_running() and Time.get_ticks_msec() - started < 5000:
				if not is_inside_tree():
					break
				await get_tree().create_timer(0.1, true, false, true).timeout
		print("menu: server pid %d %s" % [was, "still running!" if is_running() else "stopped"])
		if kept and world_save != null:
			world_save.ended(not save_first)
	rcon.close()
	if Rcon.rcon_safe():
		rcon.clear_target()
	pid = -1
	_session_started = 0
	core_split.stop()
	_end_watch()
	if was > 0 and Switches.value("--server-lock-wait", "on") != "off" and is_inside_tree():
		await wait_unlocked(LOCK_RELEASE_MSEC)  # the folder is ours to use again when stop() returns
	_stopping = false


const NO_ANSWER := "Factorio didn't answer"


## /quit, waited for as long as Factorio gets on with the save: a big world on a slow disk takes longer than a Factorio that hangs
## may. Then the server is ended by stop() if it is still there.
func _quit_and_save() -> void:
	var began := int(Time.get_unix_time_from_system())
	var before := FileAccess.get_modified_time(save_path)
	var name := save_path.get_file().get_basename()
	var half := save_path.get_basename() + ".tmp.zip"  # (what Factorio writes, before it takes the save's name)
	var look := func() -> Array: return [_file_size(half), _file_size(save_path), FileAccess.get_modified_time(save_path)]
	var seen: Array = look.call()
	await _run_rcon_retry("/quit")
	var started := Time.get_ticks_msec()
	var moved := started
	while is_running() and is_inside_tree() and Time.get_ticks_msec() - moved < quit_timeout_msec and Time.get_ticks_msec() - started < quit_limit_msec:
		var now: Array = look.call()
		if now != seen:
			seen = now
			moved = Time.get_ticks_msec()
			progress.emit("Waiting for Factorio to finish writing \"%s\" (%.0f MB so far)…" % [name, (int(now[0]) if int(now[0]) > 0 else int(now[1])) / 1048576.0], 0.6)
		await get_tree().create_timer(0.1, true, false, true).timeout
	if not is_inside_tree() or FileAccess.get_modified_time(save_path) != before or before >= began - 1:
		if FileAccess.file_exists(save_path) and FileAccess.get_modified_time(save_path) != before:
			_wrote_first(save_path)
		return  # (written; or it had just been saved)
	var why := "Factorio didn't write the save"
	if not is_running():
		why = "Factorio ended without writing the save"
	elif Time.get_ticks_msec() - started >= quit_limit_msec:
		why = "Factorio was still writing after %d minutes" % maxi(1, quit_limit_msec / 60000)
	_lost("%s (its log: %s)" % [why, log_path()])


## What was played last isn't in the save: the player reads it at the next start (front_end.gd _tell_unsaved).
func _lost(why: String) -> void:
	print("menu: not saved as the server stopped: ", why)
	var name := save_target_name if save_target_name != "" else save_path.get_file().get_basename()
	if not SaveFiles.note_unsaved(name, save_target_path, why):
		unsaid = SaveFiles.not_noted(name, why)


## The program is ending without going through the menu (--quit-after, a crash in a script):
## don't leave a server behind.
func _exit_tree() -> void:
	_bg_cancelled = true
	if _bg_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_bg_task)
		_bg_task = -1
	if is_running():
		print("menu: ending server pid %d as the client exits" % pid)
	kill_now()
	if _helper_pid > 0 and Programs.running(_helper_pid):
		Programs.stop(_helper_pid)
	_end_watch()


func _await_bg_task(task: int) -> bool:
	_bg_task = task
	while not WorkerThreadPool.is_task_completed(task):
		if _bg_cancelled or not is_inside_tree():
			WorkerThreadPool.wait_for_task_completion(task)
			if _bg_task == task:
				_bg_task = -1
			return false
		await get_tree().create_timer(0.05, true, false, true).timeout
	WorkerThreadPool.wait_for_task_completion(task)
	if _bg_task == task:
		_bg_task = -1
	return not _bg_cancelled and is_inside_tree()


## Ends the server at once, without waiting (the window is closing).
func kill_now() -> void:
	if pid > 0 and is_running():
		Programs.stop(pid)
	pid = -1
	core_split.stop()


## A crash, a hang ended from the Task Manager or a closed console window skip _exit_tree, which
## left the server running with nobody to stop it. So a separate process waits for this one to end
## and then ends the server, unless the server has already gone (its start time guards against the
## number being reused by another program).
func _watch(server: int) -> void:
	_end_watch()
	if server <= 0:
		return
	var me := OS.get_process_id()
	if OS.get_name() == "Windows":
		var script := ("$c = Get-Process -Id %d -ErrorAction SilentlyContinue; $s = Get-Process -Id %d -ErrorAction SilentlyContinue; "
			+ "if ($c -and $s) { $t = $s.StartTime; $c.WaitForExit(); $s = Get-Process -Id %d -ErrorAction SilentlyContinue; "
			+ "if ($s -and $s.StartTime -eq $t) { Stop-Process -Id %d -Force } }") % [me, server, server, server]
		_watch_pid = Programs.start("powershell.exe", ["-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", script])
	else:
		var script := ("while kill -0 %d 2>/dev/null; do sleep 1; done; "
			+ "ps -p %d -o comm= 2>/dev/null | grep -qi factorio && kill %d") % [me, server, server]
		_watch_pid = Programs.start("/bin/sh", ["-c", script])
	if _watch_pid <= 0:
		push_warning("menu: couldn't start the watchdog; if the client crashes, end the server (pid %d) yourself" % server)
		_watch_pid = -1


func _end_watch() -> void:
	if _watch_pid > 0 and Programs.running(_watch_pid):
		Programs.stop(_watch_pid)
	_watch_pid = -1


## The ports of a server as [bridge UDP, game, RCON TCP, client UDP], searched up from `base`; the game
## port is `host_port` when hosting (0: any). A hosted port inside the range searched must not be
## taken again for the bridge's or the client's port (hosting on 34200 gave both the same port).
static func pick_ports(base: int, host_port := 0) -> Array:
	var udp := free_udp_port(base)
	while udp != 0 and udp == host_port:
		udp = free_udp_port(udp + 1)
	var game := host_port if host_port > 0 else free_udp_port(udp + 1)
	var rcon := free_tcp_port(game + 1)
	var client := free_udp_port(rcon + 1)
	while client != 0 and (client == udp or client == game):
		client = free_udp_port(client + 1)
	return [udp, game, rcon, client]


static func free_udp_port(from: int) -> int:
	for port in range(maxi(from, 1024), mini(from + 400, 65535)):
		if _udp_free(port):
			return port
	return 0


static func free_tcp_port(from: int) -> int:
	for port in range(maxi(from, 1024), mini(from + 400, 65535)):
		var server := TCPServer.new()
		if server.listen(port, "127.0.0.1") == OK:
			server.stop()
			if _udp_free(port):  # keep the four ports apart, whatever protocol
				return port
	return 0


static func _udp_free(port: int) -> bool:
	for address in ["127.0.0.1", "*"]:
		var udp := PacketPeerUDP.new()
		if udp.bind(port, address) != OK:
			return false
		udp.close()
	var tcp := TCPServer.new()
	if tcp.listen(port, "127.0.0.1") != OK:
		return false
	tcp.stop()
	return true


## config.ini, the mod link and the RCON password in the server's data folder.
func _prepare() -> bool:
	error = ""
	_unwritten = ""
	_exe = Paths.factorio_exe()
	var proton := Paths.proton_problem(_exe)
	if proton != "":
		error = proton
		return false
	if _exe == "" or not FileAccess.file_exists(_exe):
		error = "Factorio wasn't found%s.\nSet the path to factorio.exe in Settings → Factorio." % (" at " + _exe if _exe != "" else "")
		return false
	_data = _data_dir()
	var mods := _data.path_join("mods")
	DirAccess.make_dir_recursive_absolute(mods)
	# /server-save <name> writes to <data>/saves, and Factorio stops the game if it's missing.
	DirAccess.make_dir_recursive_absolute(_data.path_join("saves"))
	DirAccess.make_dir_recursive_absolute(Paths.saves_dir())
	if _locked():
		error = "Another Factorio is using the server folder %s.\nStop that server first, or pick another server data folder in Settings → Factorio." % _data
		return false
	var config := "[path]\nread-data=%s\nwrite-data=%s\n" % [_native(Paths.read_data_dir(_exe)), _native(_data)]
	_write(_data.path_join("config.ini"), config)
	var mod_link := mods.path_join("factorio-3d-bridge")
	var mod_target := Paths.mod_dir()
	var mod_aside := _data.path_join("mods-replaced")
	var keep_copy := Switches.value("--server-mod-copy", "move") == "keep"
	var link_err := [""]
	var link_work := func() -> void:
		link_err[0] = BridgeLink.put(mod_link, mod_target, mod_aside, keep_copy)
	SaveFiles._native()  # (loaded here, not first in the worker)
	Programs._native()
	var link_task := Workers.add(link_work, false, "link bridge mod")
	if not await _await_bg_task(link_task):
		error = "Cancelled while preparing server."
		return false
	error = str(link_err[0])
	if error != "":
		return false
	var password_file := _data.path_join("rcon-password.txt")
	if FileAccess.file_exists(password_file):
		_password = FileAccess.get_file_as_string(password_file).strip_edges()
	if _password == "":
		_password = _new_password()
		_write(password_file, _password + "\n")
		_note_renewed()
	return _all_written()


static func _new_password() -> String:
	const CHARS := "0123456789abcdefghijklmnopqrstuvwxyz"
	var out := ""
	for b in Crypto.new().generate_random_bytes(24):
		out += CHARS[b % CHARS.length()]
	return out


## In the server's data folder once its console password has been made anew (_renew_password).
const RENEWED := "rcon-password-renewed"


## The password is made anew once, at a server's start: the new one goes to Factorio, and only when that server
## runs (_keep_renewed()) into the file. A Factorio that already runs in this folder keeps the new one from starting, on
## Linux too, where its lock can't be seen from here: then the file still has the password that server knows. run-server.ps1,
## run-headless.sh and tools/rcon.py read the file at their next start.
func _renew_password() -> bool:
	if FileAccess.file_exists(_data.path_join(RENEWED)):
		return false
	_password = _new_password()
	return true


func _keep_renewed() -> void:
	if SafeFile.write_text(_data.path_join("rcon-password.txt"), _password + "\n") == "":
		_note_renewed()  # (else: this server keeps its password, and the next start makes another)


func _note_renewed() -> void:
	SafeFile.write_text(_data.path_join(RENEWED), "The server's console password has been made anew.\n")


## A save loads with its mods, as Factorio's Sync mods with save makes them: the player's own mods
## (their Factorio's mods folder) are linked into the server's mods folder (hard links and junctions,
## so nothing is copied), the mod list starts from everything off, and Factorio's `--sync-mods` turns
## on exactly the save's mods at the save's versions; then the mods turned on in the Mods window are
## added (add_chosen_mods), unless `exact` (Load game's Sync mods with save, or --load-mods=save), and
## the bridge is turned on again. False with `error` when the save needs a mod that isn't there
## (Factorio's own list of what is missing).
func _sync_mods(save: String, exact := false) -> bool:
	var mods := _data.path_join("mods")
	var own := Paths.factorio_mods_dir()
	if not await _link_player_mods(mods):
		return false
	var off := {}
	for n in ["space-age", "quality", "elevated-rails"] + _folder_mods(mods):
		off[n] = false
	_write_mod_list(mods.path_join("mod-list.json"), off)
	if not _all_written():
		return false
	var args := _common() + ["--sync-mods", _native(save)]
	var out: Array = []
	var code := [0]
	var task := Workers.add(func() -> void: code[0] = Programs.run(_exe, args, out, true), false, "sync mods")
	if not await _await_bg_task(task):
		return false
	if int(code[0]) == -1:
		error = _no_start()
		return false
	var text := "\n".join(out)
	var synced := text.contains("Mods synced")
	var why: Array[String] = []
	var changed := ""
	if synced:
		# What the player chose for this world first: a mod of the save that they switched on, there in another version, runs.
		var list := mods.path_join("mod-list.json")
		var as_synced := FileAccess.get_file_as_string(list) if FileAccess.file_exists(list) else ""
		var off_on_purpose := {}
		if not exact and Settings.arg_value("--load-mods=") != "save":
			off_on_purpose = _own_mods["change"]
			changed = _change_mods(list, off_on_purpose)
			if not bool(_own_mods["own"]):
				add_chosen_mods(list)
			if not _all_written():
				return false
		why = missing_from_list(as_synced, off_on_purpose, _will_load.bind(list))
	if not synced or not why.is_empty():
		for line in text.split("\n"):
			if line.strip_edges().begins_with("•"):
				why.append(line.strip_edges())
		why.append_array(missing_from_sync(text))
		var listed_why := ("\n" + "\n".join(why.slice(0, 12))) if not why.is_empty() else ""
		error = "The save's mods couldn't be set up for the server.%s\nPut the mods it needs in your Factorio mods folder (%s), or start it in Factorio once to download them." % [
			listed_why, own if own != "" else "none found"]
		if not unlinked_mods.is_empty():
			error += "\n" + unlinked_text()
		return false
	print("menu: %s runs with its own mods%s%s%s" % [save.get_file(), changed,
		(", and from the Mods window " + ", ".join(added_mods)) if not added_mods.is_empty() else (" only" if exact else ""),
		("; left out: " + "; ".join(left_out_mods)) if not left_out_mods.is_empty() else ""])
	_enable_bridge(mods.path_join("mod-list.json"))
	return _all_written()


## The player's own mods linked into the server's mods folder; false when it was cancelled.
func _link_player_mods(mods: String) -> bool:
	unlinked_mods = []
	var from := Paths.factorio_mods_dirs()
	if from.is_empty():
		return true
	var failed: Array = []  # (an Array: the lambda appends to this very one)
	var link_work := func() -> void:
		for dir in from:
			failed.append_array(_link_mods(dir, mods))
	var link_task := Workers.add(link_work, false, "link mods")
	if not await _await_bg_task(link_task) or _cancelled:
		return false
	unlinked_mods = failed
	if not failed.is_empty():
		print("menu: " + unlinked_text())
	return true


## `unlinked_mods` in words for the player, the first few by name; "" when all are linked.
func unlinked_text() -> String:
	if unlinked_mods.is_empty():
		return ""
	var more := unlinked_mods.size() - 4
	return "Mods that couldn't be linked for the server: %s%s." % [
		"; ".join(unlinked_mods.slice(0, 4)), " and %d more" % more if more > 0 else ""]


## Mods the player has turned on or off for this save in the launcher (world_mods.gd); in words for the log.
func _change_mods(list_path: String, change: Dictionary) -> String:
	var data = JSON.parse_string(FileAccess.get_file_as_string(list_path)) if not change.is_empty() else null
	if not (data is Dictionary and data.get("mods") is Array):
		return ""
	var gone := WorldMods.apply(data["mods"], change, _mods_there(list_path.get_base_dir()))
	_write(list_path, JSON.stringify(data, " "))
	var said := PackedStringArray()
	for n: String in change:
		said.append("%s %s" % [n, "not there" if gone.has(n) else "on" if change[n] else "off"])
	return ", changed in the launcher: " + ", ".join(said)


## The names of all mods a list can turn on: those in the folder and the game's own.
static func _mods_there(mods: String) -> Array:
	return ModChoices.folder(mods).keys() + ModChoices.GAME.filter(func(n: String) -> bool: return ModChoices.installed(n))


## A new world with a list of its own: exactly these on, and the startup settings of the player's Factorio, which go into the
## world's save (--sync-mods brings each world's own back). False with `error` when one of them isn't there.
func _write_own_mods(wanted: Dictionary) -> bool:
	var mods := _data.path_join("mods")
	if not await _link_player_mods(mods):
		return false
	var there := _mods_there(mods)
	var states := {}
	for n: String in ModChoices.GAME + there:
		states[n] = false
	var missing := PackedStringArray()
	for n: Variant in wanted:
		if wanted[n] is bool and wanted[n] and str(n) != ModChoices.BRIDGE:
			states[str(n)] = true
			if not there.has(str(n)):
				missing.append(str(n))
	if not missing.is_empty():
		error = "The new world needs mods that aren't in your Factorio mods folder: %s." % ", ".join(missing)
		if not unlinked_mods.is_empty():
			error += "\n" + unlinked_text()
		return false
	_write_mod_list(mods.path_join("mod-list.json"), states)
	_enable_bridge(mods.path_join("mod-list.json"))
	var startup := Paths.factorio_mods_dir().path_join("mod-settings.dat")
	if FileAccess.file_exists(startup):
		var why := SafeFile.write_bytes(mods.path_join("mod-settings.dat"), FileAccess.get_file_as_bytes(startup), "the mods' startup settings")
		if why != "":
			error = "The mods' startup settings couldn't be copied: " + why
			return false
	else:
		DirAccess.remove_absolute(mods.path_join("mod-settings.dat"))  # those of the world played last (--sync-mods)
	return _all_written()


## After `--sync-mods`: the mods turned on in the Mods window (mod_choices.gd) that the save hasn't,
## turned on in the list at the folder's highest version, with what they need; one that would stop
## the server (a clash, a missing dependency, Wube's DLC, which follow the save) is left out and
## named (`added_mods`, `left_out_mods`).
func add_chosen_mods(list_path: String) -> void:
	var data = JSON.parse_string(FileAccess.get_file_as_string(list_path))
	if not (data is Dictionary and data.get("mods") is Array):
		return
	var running := {}
	for m in data["mods"]:
		if m is Dictionary and bool(m.get("enabled", true)):
			running[str(m.get("name", ""))] = str(m.get("version", ""))
	var wanted := ModChoices.added(ModChoices.states(_data))
	if wanted.all(func(n: String) -> bool: return running.has(n)):
		return
	var result := ModChoices.add_to(running, wanted, list_path.get_base_dir())
	added_mods = result["added"]
	left_out_mods = result["left_out"]
	for n in added_mods:
		var found := false
		for m in data["mods"]:
			if m is Dictionary and str(m.get("name", "")) == n:
				m["enabled"] = true
				m.erase("version")
				found = true
		if not found:
			(data["mods"] as Array).append({"name": n, "enabled": true})
	_write(list_path, JSON.stringify(data, " "))


## A new game's mods (create_map, the map preview): Wube's and the others as the Mods window has
## them (mod_choices.gd), with what the chosen ones need; every mod in the folder listed, so a mod
## not chosen stays off (Factorio turns on a mod a list leaves out).
func write_new_game_mods() -> void:
	var mods := _data.path_join("mods")
	var choices := ModChoices.states(_data)
	var running := {"base": ""}
	var states := {}
	for n in ModChoices.GAME:
		states[n] = ModChoices.is_on(n, choices)
		if states[n]:
			running[n] = ""
	for n in _folder_mods(mods):
		states[n] = false
	var result := ModChoices.add_to(running, ModChoices.added(choices), mods)
	for n in result["added"]:
		states[n] = true
	if not (result["left_out"] as Array).is_empty():
		print("menu: a new game leaves out " + "; ".join(result["left_out"]))
	_write_mod_list(mods.path_join("mod-list.json"), states)
	_enable_bridge(mods.path_join("mod-list.json"))


## The names of the mods in a mods folder (zips and folders, not the lists).
static func _folder_mods(mods: String) -> Array:
	var names := {}
	for f in DirAccess.get_files_at(mods) + DirAccess.get_directories_at(mods):
		if f == "mod-list.json" or f == "mod-settings.dat":
			continue
		names[_mod_name(f)] = true
	names.erase("base")
	return names.keys()


## mod-list.json with base on and `states` (name -> on).
static func _write_mod_list(list_path: String, states: Dictionary) -> void:
	var listed: Array = [{"name": "base", "enabled": true}]
	for n in states:
		if n != "base":
			listed.append({"name": n, "enabled": bool(states[n])})
	_write(list_path, JSON.stringify({"mods": listed}, " "))


## The mods `--sync-mods` went to download: a save's mod missing from the mods folder, or there at
## another version. The server has no mod portal login, so the download fails and Factorio says only
## "unknown error" (checked in 2.1.24); its log names each one it tried ("Downloading
## /download/<name>/... to ...\<name>_<version>.zip").
static func missing_from_sync(text: String) -> Array[String]:
	var found: Array[String] = []
	var re := RegEx.create_from_string("Downloading /download/[^ ]+ to .*[\\\\/]([^\\\\/]+)_(\\d+\\.\\d+\\.\\d+)\\.zip")
	for m in re.search_all(text):
		var line := "• %s_%s.zip (missing, or another version in your mods folder)" % [m.get_string(1), m.get_string(2)]
		if not found.has(line):
			found.append(line)
	return found


## The save's mods that aren't there although `--sync-mods` says "Mods synced": Factorio (2.1.28) then only turns them off in
## the list, with the version the save wants (no way to the mod portal, a mod the portal doesn't have, only an older one in the
## folder, one made for another Factorio, a DLC this copy hasn't). The world would start without them, and what is made of them
## would be gone from the save. A file of the mod's name in the folder says nothing: it is off. `list`: the list's text as
## --sync-mods left it; `change`: name -> on, the player's own choice for this save; `runs`: whether a mod will load all the
## same, after that choice. Wube's own mods that are installed are listed this way too when the save hasn't them.
static func missing_from_list(list: String, change := {}, runs := Callable()) -> Array[String]:
	var found: Array[String] = []
	var data: Variant = JSON.parse_string(list) if list != "" else null
	for m: Variant in data["mods"] if data is Dictionary and data.get("mods") is Array else []:
		if not m is Dictionary or bool(m.get("enabled", true)) or str(m.get("version", "")) == "":
			continue
		var n := str(m.get("name", ""))
		if n.begins_with("factorio-3d-bridge") or not bool(change.get(n, true)) or (runs.is_valid() and bool(runs.call(n))):
			continue
		if not ModChoices.GAME.has(n):
			found.append("• %s_%s.zip (missing, or another version in your mods folder)" % [n, m["version"]])
		elif not ModChoices.installed(n):
			found.append("• %s (not installed in this Factorio)" % n)
	return found


## Whether the list turns `name` on and Factorio will load it: one of Wube's that is installed, or a version in the list's
## folder that is made for this Factorio (any version while that isn't known).
func _will_load(name: String, list_path: String) -> bool:
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(list_path))
	var listed: Array = data["mods"] if data is Dictionary and data.get("mods") is Array else []
	if not listed.any(func(m: Variant) -> bool: return m is Dictionary and str(m.get("name", "")) == name and bool(m.get("enabled", true))):
		return false
	if ModChoices.GAME.has(name):
		return ModChoices.installed(name)
	var line := ".".join(Paths.factorio_version(_exe).split(".").slice(0, 2))
	var have: Dictionary = ModChoices.folder(list_path.get_base_dir()).get(name, {})
	return have.values().any(func(at: String) -> bool: return line == "" or str(ModChoices.info_of(at).get("factorio_version", "")) == line)


## Links every mod in `from` (zips and folders, not the bridge or the lists) into `to` that isn't
## there yet: hard links for zips, junctions for folders (Windows), symlinks elsewhere. Returns what couldn't
## be linked off Windows (_symlink_mods).
static func _link_mods(from: String, to: String) -> PackedStringArray:
	if not DirAccess.dir_exists_absolute(from):
		return PackedStringArray()
	if OS.get_name() != "Windows":
		return _symlink_mods(from, to)
	var needs_link := false
	for entry_name in DirAccess.get_files_at(from) + DirAccess.get_directories_at(from):
		if entry_name == "mod-list.json" or entry_name == "mod-settings.dat" or entry_name.begins_with("factorio-3d-bridge"):
			continue
		var dest := to.path_join(entry_name)
		if not FileAccess.file_exists(dest) and not DirAccess.dir_exists_absolute(dest):
			needs_link = true
			break
	if not needs_link:
		return PackedStringArray()
	var script := "$from = '%s'; $to = '%s'; foreach ($f in Get-ChildItem -LiteralPath $from) { if ($f.Name -in @('mod-list.json', 'mod-settings.dat') -or $f.Name -like 'factorio-3d-bridge*') { continue }; $dest = Join-Path $to $f.Name; if (Test-Path -LiteralPath $dest) { continue }; try { if ($f.PSIsContainer) { New-Item -ItemType Junction -Path $dest -Target $f.FullName -ErrorAction Stop | Out-Null } else { New-Item -ItemType HardLink -Path $dest -Target $f.FullName -ErrorAction Stop | Out-Null } } catch { try { New-Item -ItemType SymbolicLink -Path $dest -Target $f.FullName -ErrorAction Stop | Out-Null } catch { Copy-Item -LiteralPath $f.FullName -Destination $dest -Recurse } } }" % [_native(from).replace("'", "''"), _native(to).replace("'", "''")]
	var out: Array = []
	Programs.run("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", script], out)
	return PackedStringArray()


## _link_mods on Linux and macOS: a symlink each, made without another program. A link that leads nowhere is removed (and made
## anew when its mod is still in `from`); nothing that isn't a link is ever removed. Returns "name (why)" for each not linked.
static func _symlink_mods(from: String, to: String) -> PackedStringArray:
	var failed := PackedStringArray()
	var dir := DirAccess.open(to)
	if dir == null:
		failed.append("%s (%s)" % [to, error_string(DirAccess.get_open_error())])
		return failed
	for entry_name in DirAccess.get_files_at(to) + DirAccess.get_directories_at(to):
		var dest := to.path_join(entry_name)
		if not entry_name.begins_with("factorio-3d-bridge") and dir.is_link(dest) and not _leads_somewhere(dest):
			DirAccess.remove_absolute(dest)  # (a link alone)
	var nat := SaveFiles._native()  # (its link_make says why a link failed; on Windows, where only the test comes here, it makes junctions)
	for entry_name in DirAccess.get_files_at(from) + DirAccess.get_directories_at(from):
		if entry_name == "mod-list.json" or entry_name == "mod-settings.dat" or entry_name.begins_with("factorio-3d-bridge"):
			continue
		var dest := to.path_join(entry_name)
		if _leads_somewhere(dest):
			continue
		var why := ""
		if nat != null and nat.has_method("link_make"):
			why = str(nat.call("link_make", dest, from.path_join(entry_name)))
		else:
			var said := dir.create_link(from.path_join(entry_name), dest)
			why = "" if said == OK else error_string(said)
		if why == "" and not _leads_somewhere(dest):
			why = "the link leads nowhere"
			DirAccess.remove_absolute(dest)  # (the link just made)
		if why != "":
			failed.append("%s (%s)" % [entry_name, why])
	return failed


## Whether there is a file or folder at the end of `path`. A folder is opened: Windows' junctions say they are there themselves.
static func _leads_somewhere(path: String) -> bool:
	return FileAccess.file_exists(path) or DirAccess.open(path) != null


## A mod's name from its file or folder name ("aai-industry_0.7.5.zip" -> "aai-industry").
static func _mod_name(file: String) -> String:
	var re := RegEx.create_from_string("^(.+)_\\d+\\.\\d+\\.\\d+(\\.zip)?$")
	var m := re.search(file)
	return m.get_string(1) if m != null else file


## The bridge on in a mod list (`--sync-mods` turns it off for a save made without it).
static func _enable_bridge(list_path: String) -> void:
	var data = JSON.parse_string(FileAccess.get_file_as_string(list_path))
	if not (data is Dictionary and data.get("mods") is Array):
		return
	var found := false
	for m in data["mods"]:
		if m is Dictionary and str(m.get("name", "")) == "factorio-3d-bridge":
			m["enabled"] = true
			found = true
	if not found:
		(data["mods"] as Array).append({"name": "factorio-3d-bridge", "enabled": true})
	_write(list_path, JSON.stringify(data, " "))


## Factorio didn't start at all: what the player can do.
func _no_start() -> String:
	return ("%s didn't let Zenith start Factorio (%s).\nClose Zenith and start it from its own folder or the Start menu, not from inside another program, "
		+ "and try again. If it still doesn't work, see whether Factorio starts by itself.") % ["Windows" if OS.get_name() == "Windows" else "The system", _exe]


## Waits until Factorio's `.lock` in the server data folder can be opened again (the server that held it
## has ended); false when it is still held after `timeout_msec`. Also false at once only after the wait.
func wait_unlocked(timeout_msec: int) -> bool:
	_data = _data_dir()
	var started := Time.get_ticks_msec()
	while _locked():
		if Time.get_ticks_msec() - started >= timeout_msec or not is_inside_tree():
			return false
		await get_tree().create_timer(0.1, true, false, true).timeout
	return true


## Whether a Factorio runs in the server folder now, this Zenith's or another's.
func folder_in_use() -> bool:
	_data = _data_dir()
	return is_running() or _locked() or SaveFiles.held_elsewhere(_data) or SaveFiles.played_elsewhere(_data)


## Factorio holds `.lock` in its write-data folder while it runs; it can't be opened then.
func _locked() -> bool:
	var lock := _data.path_join(".lock")
	if not FileAccess.file_exists(lock):
		return false
	var f := FileAccess.open(lock, FileAccess.READ_WRITE)
	if f == null:
		return true
	f.close()
	return false


func _common() -> Array:
	return ["--config", _native(_data.path_join("config.ini")), "--mod-directory", _native(_data.path_join("mods"))]


## The log as this run wrote it ("" while it is still the previous run's).
func _fresh_log(started: int) -> String:
	var path := log_path()
	if not FileAccess.file_exists(path) or FileAccess.get_modified_time(path) < started - 1:
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_as_text() if f != null else ""


## The error lines of this run's log, for the message box.
func _log_errors(started: int) -> String:
	var text := _fresh_log(started)
	if text == "":
		return "See %s." % log_path()
	var lines: Array = []
	for line in text.split("\n"):
		if line.contains("Error") or line.contains("error") or line.contains("Failed") or line.contains("Couldn't"):
			lines.append(line.strip_edges())
	if lines.is_empty():
		var all := text.strip_edges().split("\n")
		lines = Array(all.slice(maxi(0, all.size() - 4)))
	return "\n".join(lines.slice(maxi(0, lines.size() - 6))) + "\n(%s)" % log_path()


## The repo's server-settings.json with Settings → Other (autosave) and the host's name,
## password, player limit and LAN visibility, written to the server's data folder.
func _server_settings(host: Dictionary) -> String:
	var file := Paths.server_settings_file()
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(file)) if FileAccess.file_exists(file) else null
	var s: Dictionary = parsed if parsed is Dictionary else {}
	s["autosave_interval"] = int(Settings.get_value("factorio", "autosave_interval"))
	s["autosave_slots"] = int(Settings.get_value("factorio", "autosave_slots"))
	if not host.is_empty():
		s["name"] = str(host.get("name", "Zenith"))
		s["description"] = str(host.get("description", ""))
		s["game_password"] = str(host.get("password", ""))
		s["max_players"] = int(host.get("max_players", 0))
		s["visibility"] = {"public": false, "lan": bool(host.get("lan", true))}
		s["require_user_verification"] = false
	for key in server_settings_extra:
		s[key] = server_settings_extra[key]
	var out := _data.path_join("server-settings.json")
	_write(out, JSON.stringify(s, "  "))
	return out


static func _write(path: String, text: String) -> void:
	var why := SafeFile.write_text(path, text)
	if why != "" and _unwritten == "":
		_unwritten = why


## What _write couldn't write since the last look. Factorio mustn't start then: with an old mod list it would change the world,
## and without config.ini it would use the player's own Factorio folder.
static var _unwritten := ""


func _all_written() -> bool:
	if _unwritten == "":
		return true
	error = "Zenith couldn't write what Factorio needs to start: %s." % _unwritten.trim_suffix(".")
	_unwritten = ""
	return false


static func _native(path: String) -> String:
	return path.replace("/", "\\") if OS.get_name() == "Windows" else path


static func _file_size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_length() if f != null else 0
