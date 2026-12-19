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

const Paths := preload("res://scripts/menu/paths.gd")
const Saves := preload("res://scripts/menu/saves.gd")
const Rcon := preload("res://scripts/menu/rcon.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const MapGen := preload("res://scripts/menu/map_gen.gd")
const ModChoices := preload("res://scripts/menu/mod_choices.gd")
const Switches := preload("res://scripts/switches.gd")
const CoreSplit := preload("res://scripts/menu/core_split.gd")

## Above the ports the docs use (34197/34198/34200 for run-server.ps1, 34400s for a second game);
## Settings → Factorio → First port for servers changes it.
const PORT_BASE := 34500
## After a server has ended: how long its folder lock may take to go (stop), and how long a start waits
## for a lock nobody here holds (it then says another Factorio is using the folder).
const LOCK_RELEASE_MSEC := 15000
const LOCK_GRACE_MSEC := 3000
const PREVIEW_TIMEOUT_MSEC := 120000
const START_TIMEOUT_MSEC := 180000
const CREATE_TIMEOUT_MSEC := 300000
const QUIT_TIMEOUT_MSEC := 30000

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
var _session_started := 0
## The host settings the running server was started with ({} when only this computer can join).
var hosting := {}
var error := ""
var rcon := Rcon.new()
var _exe := ""
var _data := ""
var _password := ""
var _stopping := false
var _bg_task := -1
var _bg_cancelled := false
## A map creation or preview still running (ended with the program).
var _helper_pid := -1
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
## Factorio on the big cores of a hybrid CPU while the server runs (Settings > Other > Server, --core-split).
var core_split := CoreSplit.new()


func _process(_delta: float) -> void:
	if Rcon.rcon_safe() and is_running() and not _stopping and rcon != null:
		rcon.drain_idle()


func is_running() -> bool:
	if pid > 0 and not OS.is_process_running(pid):
		pid = -1  # it ended by itself: its number may soon be another program's, not to be killed
	return pid > 0


func log_path() -> String:
	return _data_dir().path_join("factorio-current.log")


func _data_dir() -> String:
	return data_dir if data_dir != "" else Paths.server_data_dir()


## Creates a new map at `path` from map generator settings (map_gen.gd: {"gen", "map"}; a
## preset name works too). `exchange` is a map exchange string, loaded instead of the settings.
## False with `error` on failure.
func create_map(path: String, settings: Variant, seed_text: String, exchange := "") -> bool:
	if not await _prepare():
		return false
	if player_mods:
		write_new_game_mods()
	progress.emit("Creating map…", 0.05)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var args := _common() + ["--create", _native(path)] + _map_args(settings, seed_text, exchange, "create")
	var started := Time.get_unix_time_from_system()
	var started_msec := Time.get_ticks_msec()
	var creator := OS.create_process(_exe, args)
	_helper_pid = creator
	if creator <= 0:
		error = "Couldn't start %s" % _exe
		return false
	print("menu: creating %s with %s" % [path, _exe])
	while OS.is_process_running(creator):
		var t := (Time.get_ticks_msec() - started_msec) / 1000.0
		progress.emit("Creating map…", 0.05 + 0.25 * (1.0 - exp(-t / 8.0)))
		if Time.get_ticks_msec() - started_msec > CREATE_TIMEOUT_MSEC:
			OS.kill(creator)
			break
		if not is_inside_tree():
			OS.kill(creator)
			_helper_pid = -1
			return false
		await get_tree().create_timer(0.2).timeout
		if not is_inside_tree():
			if OS.is_process_running(creator):
				OS.kill(creator)
			_helper_pid = -1
			return false
	var timed_out := Time.get_ticks_msec() - started_msec > CREATE_TIMEOUT_MSEC
	_helper_pid = -1
	if not FileAccess.file_exists(path) or FileAccess.get_modified_time(path) < int(started) - 1:
		var reason := _log_errors(int(started))
		# Factorio prints a bad argument or settings file only to its console ("... is not a valid
		# autoplace control name"), not to its log: run it again once to read that (issue #28).
		if not timed_out and not reason.contains("Error") and not "--create-console=off" in OS.get_cmdline_user_args():
			var out: Array = []
			OS.execute(_exe, args, out, true)
			if FileAccess.file_exists(path) and FileAccess.get_modified_time(path) >= int(started) - 1:
				return true
			var said := _console_error("\n".join(out))
			if said != "":
				reason = said + "\n" + reason
		error = "Map creation failed.\n" + reason
		return false
	return true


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
	var started := Time.get_unix_time_from_system()
	var started_msec := Time.get_ticks_msec()
	var maker := OS.create_process(_exe, args)
	_helper_pid = maker
	if maker <= 0:
		error = "Couldn't start %s" % _exe
		return null
	while OS.is_process_running(maker):
		if Time.get_ticks_msec() - started_msec > PREVIEW_TIMEOUT_MSEC:
			OS.kill(maker)
			break
		if not is_inside_tree():
			OS.kill(maker)
			_helper_pid = -1
			return null
		await get_tree().create_timer(0.1).timeout
		if not is_inside_tree():
			if OS.is_process_running(maker):
				OS.kill(maker)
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
func start(path: String, host := {}, exact_mods := false) -> bool:
	if is_running():
		await stop(true)
	# Windows lets go of Factorio's .lock a moment after the process has ended (a killed one most):
	# a start right after a stop (Load game from the game) waits for it, not fails on it.
	if Switches.value("--server-lock-wait", "on") != "off" and not await wait_unlocked(LOCK_GRACE_MSEC):
		error = "The previous server has stopped but still holds the server folder %s.\nWait a moment and try again, or pick another server data folder in Settings → Factorio." % _data_dir()
		return false
	if not await _prepare():
		return false
	if not FileAccess.file_exists(path):
		error = "The save %s doesn't exist." % path
		return false
	init_save_target(path)
	added_mods = []
	left_out_mods = []
	if player_mods:
		progress.emit("Matching the save's mods…", 0.2)
		if not await _sync_mods(path, exact_mods):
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
	var args := _common() + [
		"--start-server", _native(path),
		"--server-settings", _native(_server_settings(host)),
		"--enable-lua-udp", str(udp_port),
		"--port", str(game_port),
		"--bind", "0.0.0.0" if not host.is_empty() else "127.0.0.1",
		"--rcon-bind", "127.0.0.1:%d" % rcon_port,
		"--rcon-password", _password,
	]
	if bool(Settings.get_value("factorio", "verbose_logging")):
		args.append("--verbose")
	hosting = host.duplicate()
	var started := int(Time.get_unix_time_from_system())
	_session_started = started
	var started_msec := Time.get_ticks_msec()
	progress.emit("Starting server…", 0.3)
	pid = OS.create_process(_exe, args)
	if pid <= 0:
		pid = -1
		error = "Couldn't start %s" % _exe
		return false
	print("menu: server pid %d on %s: UDP %d, game %d, RCON %d" % [pid, path.get_file(), udp_port, game_port, rcon_port])
	_watch(pid)
	if core_split.get_parent() == null:
		add_child(core_split)
	core_split.apply(pid)  # not waited for: Windows answers while the map loads
	var loading := false
	while true:
		if not is_inside_tree():
			return false
		await get_tree().create_timer(0.25).timeout
		if not is_inside_tree():
			return false
		if not is_running():
			pid = -1
			error = "The server stopped while starting.\n" + _log_errors(started)
			if not added_mods.is_empty():
				error += "\nIt was loading %s from the Mods window too: load the save with Sync mods with save ticked to leave them out." % ", ".join(added_mods)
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
	progress.emit("Connecting…", 0.75)
	if not await rcon.open(get_tree(), rcon_port, _password):
		push_warning("menu: %s (saving from the menu won't work)" % rcon.error)
	return true


## True when --autosave-save=old restores overwriting autosaves directly via /server-save and /quit.
static func autosave_save_old() -> bool:
	return Switches.value("--autosave-save", "new") == "old"


## True when the running save file itself is one of Factorio's reserved autosave files.
func is_autosave_session() -> bool:
	return save_path != "" and Saves.is_autosave_name(save_path)


## True when Save game must ask for a save name (loaded from an autosave whose origin is unknown).
func needs_save_name() -> bool:
	return not autosave_save_old() and is_autosave_session() and save_target_name == ""


## The save name Save game writes to ("" when an autosave session still needs a chosen name).
func active_save_name() -> String:
	if autosave_save_old() or not is_autosave_session():
		return save_path.get_file().get_basename()
	return save_target_name


## Sets save_path and resolves the target save for Q24 (original save when known for an autosave).
func init_save_target(path: String, origin_hint := {}) -> void:
	save_path = path
	if not Saves.is_autosave_name(path):
		save_target_name = path.get_file().get_basename()
		save_target_path = path
		return
	var origin: Dictionary = origin_hint if not origin_hint.is_empty() else Saves.lookup_autosave_origin(path, _data_dir())
	var origin_name := str(origin.get("name", ""))
	if origin_name != "" and not Saves.is_autosave_name(origin_name):
		save_target_name = origin_name
		save_target_path = _safe_target_path(origin_name, str(origin.get("path", "")))
	else:
		save_target_name = ""
		save_target_path = ""


## Adopts a chosen non-autosave name as the session's target (after saving an autosave session).
func adopt_save_target(target_name: String, target_path := "") -> void:
	var clean := Saves.clean_name(target_name)
	if clean == "" or Saves.is_autosave_name(clean):
		return
	save_target_name = clean
	save_target_path = _safe_target_path(clean, target_path)


static func _safe_target_path(target_name: String, preferred_path := "") -> String:
	var saves_root := Paths.saves_dir().replace("\\", "/").simplify_path()
	var fallback := saves_root.path_join(target_name + ".zip")
	if preferred_path == "" or Saves.is_autosave_name(preferred_path):
		return fallback
	var norm := preferred_path.replace("\\", "/").simplify_path()
	var root_prefix := saves_root.to_lower() + "/"
	if norm.to_lower().begins_with(root_prefix):
		return norm
	return fallback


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
			Saves.record_autosave_origin(candidate, save_target_name, save_target_path, dir)
			return


## Scans the running save's folder and <data>/saves for autosaves written during this session and
## records their origin.
func record_session_autosaves() -> void:
	if save_target_name == "" or Saves.is_autosave_name(save_target_name) or _session_started <= 0:
		return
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
			if FileAccess.get_modified_time(p) >= _session_started - 1:
				Saves.record_autosave_origin(p, save_target_name, save_target_path, dir)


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
		return await save_as(save_target_name, save_target_path)
	var before := FileAccess.get_modified_time(save_path)
	var reply: String = await _run_rcon_retry("/server-save")
	# The reply comes before the file is written; wait for it (a big map takes a few seconds).
	var started := Time.get_ticks_msec()
	while FileAccess.get_modified_time(save_path) == before and Time.get_ticks_msec() - started < 20000:
		if not is_inside_tree():
			return false
		await get_tree().create_timer(0.2).timeout
		if not is_inside_tree():
			return false
	var saved := FileAccess.get_modified_time(save_path) != before
	if not saved:
		var reason := reply.strip_edges()
		if reason == "" and rcon.error != "":
			reason = rcon.error
		error = "The server didn't save (%s)" % reason
	return saved


## Saves a copy under another name: /server-save <name> writes <data>/saves/<name>.zip, which is
## then copied into the saves folder (or `dest_path` when provided). True once copied.
func save_as(save_name: String, dest_path := "") -> bool:
	if not await _ensure_rcon_ready():
		return false
	if not autosave_save_old() and Saves.is_autosave_name(save_name):
		error = Saves.CANT_SAVE_OVER_AUTOSAVES
		return false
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
			await get_tree().create_timer(0.5).timeout
			if not is_inside_tree():
				return false
			if size > 0 and size == _file_size(written):
				break
		if not is_inside_tree():
			return false
		await get_tree().create_timer(0.2).timeout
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
		if DirAccess.copy_absolute(written, target) != OK:
			error = "Saved as %s, but couldn't copy it into %s." % [written, target.get_base_dir()]
			return false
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
	if is_running():
		var can_rcon := rcon.is_open() or (Rcon.rcon_safe() and rcon.can_reconnect())
		if save_first and can_rcon and is_inside_tree():
			if not autosave_save_old() and is_autosave_session():
				if save_target_name != "":
					progress.emit("Saving %s and stopping the server…" % save_target_name, 0.5)
					await save_as(save_target_name, save_target_path)
				# Don't run /quit on an autosave: Factorio's /quit always overwrites --start-server's file.
			else:
				progress.emit("Saving and stopping the server…", 0.5)
				await _run_rcon_retry("/quit")
				var started := Time.get_ticks_msec()
				while is_running() and Time.get_ticks_msec() - started < QUIT_TIMEOUT_MSEC:
					if not is_inside_tree():
						break
					await get_tree().create_timer(0.1).timeout
		if is_running():
			OS.kill(pid)
			var started := Time.get_ticks_msec()
			while is_running() and Time.get_ticks_msec() - started < 5000:
				if not is_inside_tree():
					break
				await get_tree().create_timer(0.1).timeout
		print("menu: server pid %d %s" % [was, "still running!" if is_running() else "stopped"])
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
	if _helper_pid > 0 and OS.is_process_running(_helper_pid):
		OS.kill(_helper_pid)
	_end_watch()


func _await_bg_task(task: int) -> bool:
	_bg_task = task
	while not WorkerThreadPool.is_task_completed(task):
		if _bg_cancelled or not is_inside_tree():
			WorkerThreadPool.wait_for_task_completion(task)
			if _bg_task == task:
				_bg_task = -1
			return false
		await get_tree().create_timer(0.05).timeout
	WorkerThreadPool.wait_for_task_completion(task)
	if _bg_task == task:
		_bg_task = -1
	return not _bg_cancelled and is_inside_tree()


## Ends the server at once, without waiting (the window is closing).
func kill_now() -> void:
	if is_running():
		OS.kill(pid)
	pid = -1
	core_split.stop()


## A crash, a hang ended from the Task Manager or a closed console window skip _exit_tree, which
## left the server running with nobody to stop it. So a separate process waits for this one to end
## and then ends the server, unless the server has already gone (its start time guards against the
## number being reused by another program).
func _watch(server: int) -> void:
	_end_watch()
	var me := OS.get_process_id()
	if OS.get_name() == "Windows":
		var script := ("$c = Get-Process -Id %d -ErrorAction SilentlyContinue; $s = Get-Process -Id %d -ErrorAction SilentlyContinue; "
			+ "if ($c -and $s) { $t = $s.StartTime; $c.WaitForExit(); $s = Get-Process -Id %d -ErrorAction SilentlyContinue; "
			+ "if ($s -and $s.StartTime -eq $t) { Stop-Process -Id %d -Force } }") % [me, server, server, server]
		_watch_pid = OS.create_process("powershell.exe", ["-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", script])
	else:
		var script := ("while kill -0 %d 2>/dev/null; do sleep 1; done; "
			+ "ps -p %d -o comm= 2>/dev/null | grep -qi factorio && kill %d") % [me, server, server]
		_watch_pid = OS.create_process("/bin/sh", ["-c", script])
	if _watch_pid <= 0:
		push_warning("menu: couldn't start the watchdog; if the client crashes, end the server (pid %d) yourself" % server)
		_watch_pid = -1


func _end_watch() -> void:
	if _watch_pid > 0 and OS.is_process_running(_watch_pid):
		OS.kill(_watch_pid)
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
	_exe = Paths.factorio_exe()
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
		link_err[0] = link_bridge(mod_link, mod_target, mod_aside, keep_copy)
	var link_task := WorkerThreadPool.add_task(link_work, false, "link bridge mod")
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
		var chars := "0123456789abcdefghijklmnopqrstuvwxyz"
		var crypto := Crypto.new()
		var bytes := crypto.generate_random_bytes(24)
		for b in bytes:
			_password += chars[b % chars.length()]
		_write(password_file, _password + "\n")
	return true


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
	if own != "":
		var link_task := WorkerThreadPool.add_task(func() -> void: _link_mods(own, mods), false, "link mods")
		if not await _await_bg_task(link_task):
			return false
	var off := {}
	for n in ["space-age", "quality", "elevated-rails"] + _folder_mods(mods):
		off[n] = false
	_write_mod_list(mods.path_join("mod-list.json"), off)
	var args := _common() + ["--sync-mods", _native(save)]
	var out: Array = []
	var task := WorkerThreadPool.add_task(func() -> void: OS.execute(_exe, args, out, true), false, "sync mods")
	if not await _await_bg_task(task):
		return false
	var text := "\n".join(out)
	if not text.contains("Mods synced"):
		var why: Array[String] = []
		for line in text.split("\n"):
			if line.strip_edges().begins_with("•"):
				why.append(line.strip_edges())
		why.append_array(missing_from_sync(text))
		var listed_why := ("\n" + "\n".join(why.slice(0, 12))) if not why.is_empty() else ""
		error = "The save's mods couldn't be set up for the server.%s\nPut the mods it needs in your Factorio mods folder (%s), or start it in Factorio once to download them." % [
			listed_why, own if own != "" else "none found"]
		return false
	if not exact and Settings.arg_value("--load-mods=") != "save":
		add_chosen_mods(mods.path_join("mod-list.json"))
	print("menu: %s runs with its own mods%s%s" % [save.get_file(),
		(", and from the Mods window " + ", ".join(added_mods)) if not added_mods.is_empty() else (" only" if exact else ""),
		("; left out: " + "; ".join(left_out_mods)) if not left_out_mods.is_empty() else ""])
	_enable_bridge(mods.path_join("mod-list.json"))
	return true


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
		var line := "• %s %s (missing, or another version in your mods folder)" % [m.get_string(1), m.get_string(2)]
		if not found.has(line):
			found.append(line)
	return found


## Links every mod in `from` (zips and folders, not the bridge or the lists) into `to` that isn't
## there yet: hard links for zips, junctions for folders (Windows), symlinks elsewhere.
static func _link_mods(from: String, to: String) -> void:
	if not DirAccess.dir_exists_absolute(from):
		return
	var needs_link := false
	for entry_name in DirAccess.get_files_at(from) + DirAccess.get_directories_at(from):
		if entry_name == "mod-list.json" or entry_name == "mod-settings.dat" or entry_name.begins_with("factorio-3d-bridge"):
			continue
		var dest := to.path_join(entry_name)
		if not FileAccess.file_exists(dest) and not DirAccess.dir_exists_absolute(dest):
			needs_link = true
			break
	if not needs_link:
		return
	if OS.get_name() == "Windows":
		var script := "$from = '%s'; $to = '%s'; foreach ($f in Get-ChildItem -LiteralPath $from) { if ($f.Name -in @('mod-list.json', 'mod-settings.dat') -or $f.Name -like 'factorio-3d-bridge*') { continue }; $dest = Join-Path $to $f.Name; if (Test-Path -LiteralPath $dest) { continue }; try { if ($f.PSIsContainer) { New-Item -ItemType Junction -Path $dest -Target $f.FullName -ErrorAction Stop | Out-Null } else { New-Item -ItemType HardLink -Path $dest -Target $f.FullName -ErrorAction Stop | Out-Null } } catch { try { New-Item -ItemType SymbolicLink -Path $dest -Target $f.FullName -ErrorAction Stop | Out-Null } catch { Copy-Item -LiteralPath $f.FullName -Destination $dest -Recurse } } }" % [_native(from).replace("'", "''"), _native(to).replace("'", "''")]
		var out: Array = []
		OS.execute("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", script], out)
	else:
		var out: Array = []
		OS.execute("sh", ["-c", "for f in \"$1\"/*; do n=$(basename \"$f\"); case \"$n\" in mod-list.json|mod-settings.dat|factorio-3d-bridge*) continue;; esac; [ -e \"$2/$n\" ] || ln -s \"$f\" \"$2/$n\"; done", "sh", from, to], out)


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
	var f := FileAccess.open(list_path, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(data, " "))


## Removes the bridge mod's link, so it is made again to this Zenith's mod: a server folder kept
## across updates (paths.gd) would otherwise go on loading an older version's mod, or a link to a
## folder deleted since. Only a link goes: `rmdir` without /s refuses a real folder that has files
## (a mod copied there by hand stays), and `rm` is only run on a symlink.
## The bridge linked into a server's mods folder (`link`) from `target`. An old link goes first (`_unlink`: only a
## link or an empty folder). A real folder left there (a copy, as test tools made before: tools/belt_view_check.py
## sync_mod) would be the bridge that server runs from then on, whatever this checkout has (alt-broken: the
## owner's server ran an old bridge without eprops in parts or splitters' priorities, so Alt-mode lost its arrows
## and underground reaches): it is moved into `aside` as factorio-3d-bridge-<n> (nothing deleted) and the link
## made, unless `keep_copy` (`--server-mod-copy=keep`: the copy stays and is run, as before). "" when linked or
## kept, else the error for the menu.
static func link_bridge(link: String, target: String, aside: String, keep_copy := false) -> String:
	_unlink(link)
	if DirAccess.dir_exists_absolute(link):
		if keep_copy:
			print("server: keeping the bridge copy in %s (--server-mod-copy=keep)" % link)
			return ""
		DirAccess.make_dir_recursive_absolute(aside)
		var n := 1
		while DirAccess.dir_exists_absolute(aside.path_join("factorio-3d-bridge-%d" % n)):
			n += 1
		var to := aside.path_join("factorio-3d-bridge-%d" % n)
		if DirAccess.rename_absolute(link, to) != OK:
			return ("A copy of the bridge in %s couldn't be moved aside to %s.\nMove it out of that folder, or start "
					+ "Zenith with --server-mod-copy=keep to run it.") % [link, to]
		print("server: the mods folder had a copy of the bridge, not a link to %s: moved it to %s" % [target, to])
	var out: Array = []
	if OS.get_name() == "Windows":
		OS.execute("cmd.exe", ["/c", "mklink", "/J", _native(link), _native(target)], out)
	else:
		OS.execute("ln", ["-s", target, link], out)
	if not DirAccess.dir_exists_absolute(link):
		return "Couldn't link the mod into %s:\n%s" % [link.get_base_dir(), "\n".join(out)]
	return ""


static func _unlink(link: String) -> void:
	var out: Array = []
	if OS.get_name() == "Windows":
		OS.execute("cmd.exe", ["/c", "rmdir", _native(link)], out)
	else:
		OS.execute("sh", ["-c", "test -L \"$1\" && rm \"$1\"", "sh", link], out)


## Waits until Factorio's `.lock` in the server data folder can be opened again (the server that held it
## has ended); false when it is still held after `timeout_msec`. Also false at once only after the wait.
func wait_unlocked(timeout_msec: int) -> bool:
	_data = _data_dir()
	var started := Time.get_ticks_msec()
	while _locked():
		if Time.get_ticks_msec() - started >= timeout_msec or not is_inside_tree():
			return false
		await get_tree().create_timer(0.1).timeout
	return true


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
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()


static func _native(path: String) -> String:
	return path.replace("/", "\\") if OS.get_name() == "Windows" else path


static func _file_size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_length() if f != null else 0
