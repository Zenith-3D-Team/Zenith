@tool
extends RefCounted
## Keeps Godot's GPU caches in step with the build. Godot's shader cache (user://shader_cache) is keyed by
## each shader's content, so a file is only ever read for the exact same shader text: a new shader stamp
## (a shader changed, an add-on's shaders switched on or updated) deletes nothing and restarts nothing; it
## records the new stamp with warmed=0, so the staged warm-up runs in this start, unchanged shaders come from
## the cache and only changed ones compile. A fresh profile (no stamp file yet; the engine has already made
## user://shader_cache before any script) only writes the stamp. The caches are deleted and the game started
## again only when the Godot engine changed (engine_id(): its version, commit hash and the engine binary's
## size and time, so the official engine and our own template build differ), when the caches have grown past
## CACHE_CAP_BYTES (old files are never read again but stay), or with --shader-refresh=force.
## `--shader-refresh=clean` (and the legacy `=build` stamp) is the old way: any new stamp deletes the caches
## and restarts.
##
## Pipeline caches: Vulkan keeps Godot's user://vulkan (deleted with the shader cache). Direct3D 12 has no
## pipeline cache of Godot's own (user://d3d12 never exists; listed in case a later Godot adds one): Windows
## keeps its own per exe path (%LOCALAPPDATA%\D3DSCache), outside the profile, which this never touches.
##
## Stamp composition (build_stamp()):
##   - Default (smart shader-hash): Godot version string + shader MD5 + "addons:" + addon_shader_hash().
##     In exported builds, reads the baked MD5 from res://data/shader_stamp.txt (written at export by
##     ZenithShaderHash) and falls back to exe/.pck size+mtime only if that file is missing. From source,
##     computes the MD5 directly over sorted res://**/*.gdshader and .gdshaderinc files.
##   - Legacy mode (--shader-refresh=build): game version + Godot version + exe/.pck size/mtime in
##     templates (or source shader MD5 from source) + "addons:" + addon_shader_hash().
##
## State file (user://build-stamp.txt):
##   stamp=<value>
##   warmed=<0|1>
##   driver=<rendering driver the warm-up ran on: d3d12, vulkan...>
##   engine=<engine_id() of the engine that wrote it>
##   variants=<disabled scene-variant flags>,xr<0|1> (variants_id(): the shader versions the warm-up compiled)
## A file with a stamp but no engine= line (every build before 0.3.2) counts as a changed engine when its
## stamp differs (the old wipe and restart, once) and is just given the line when it matches.
## The drivers' pipelines are kept apart (Vulkan's user://vulkan, D3D12's Windows cache), so a warm-up on
## one doesn't warm the other: switching Settings > Graphics > Renderer (or --rendering-driver) runs the staged
## warm-up once on the new driver without deleting anything. A file with no driver= line was warmed on
## Vulkan (every build before 0.3.1).
## The shader versions compiled (project.godot's `rendering/shader_compiler/disabled_scene_variants` and
## `xr/shaders/enabled`, as Godot read them at start after engine.cfg's overrides, so `--shader-variants=all`
## and `--xr-mode on` count): a start that compiles versions the warm-up left out (variants_need_warm())
## runs the staged warm-up once, nothing deleted and no restart (Godot's cache keeps both sets). A file
## with no variants= line (every build before this check) is taken as warmed with all versions.
## Backward compatibility: an older single-line stamp file ("<stamp>\n", with no "warmed=" line) is
## read as that stamp with warmed=0, so upgrading triggers one staged warm-up and records warmed=1.
##
## When a wipe is due: the caches are read when the renderer starts, before any script, and the pipeline cache is written
## again when Godot shuts down normally, so deleting them in this run would do nothing: they are deleted,
## the same command line is started again, and this process waits for it hidden (wait_for_child): a
## launcher that waits on the process it started (launch.bat's start /wait, the editor's Run) would
## otherwise read the restart as the game closing. It draws, connects and loads nothing meanwhile, and
## when the new process ends it ends too with its exit code: OS.kill on 0 (no shutdown save of the
## pipeline cache it loaded at start over the new one's), quit(code) otherwise.
##
## Lock-safe deletion: each cache directory is deleted via SafeDelete.remove_tree_checked(). If any
## directory remains (e.g. a file locked by another process), a warning is printed and BUILD_FILE is
## NOT updated so the next launch retries cleanup, while passing --shader-refresh-restarted to the
## spawned child to prevent a restart loop in this session.
##
## Worker threads: engine.cfg caps them (Settings.worker_threads_cap, 2 of 4 cores) to leave the game's frames
## room, and Godot reads it before any script, so every compile after the very first start ran with the capped
## pool (measured on a 4-core PC: about 1.7 times as long). A start that will compile LIFT_MIN_SHADERS or more
## shaders (an update, another renderer, more shader versions) takes the cap out of engine.cfg and starts again;
## the new process, which Godot has started uncapped by then, writes the line back first thing
## (--warm-threads-restore=<cap>), so closing or crashing during the warm-up loses nothing; its
## Settings.sync_engine_overrides() leaves the file alone for that run. `--warm-threads=capped` keeps the cap
## (as before).
##
## Ultra-lightweight by design: NEVER preloads AddonHost, Paths, Settings, main.gd, or any .gdshader.
## Skips restarts/compilation in headless, web, --settings-file=, or --shader-refresh=off runs.

const SafeDelete := preload("res://scripts/safe_delete.gd")
const Switches := preload("res://scripts/switches.gd")
const QuitTrace := preload("res://scripts/menu/quit_trace.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const SettingTypes := preload("res://scripts/menu/setting_types.gd")

const BUILD_FILE := "user://build-stamp.txt"
const HASHES_FILE := "user://shader-hashes.json"
const BAKED_HASH_FILE := "res://data/shader_stamp.txt"
const CACHE_DIRS := ["user://shader_cache", "user://vulkan", "user://d3d12"]
## Past this the caches are deleted with the next new stamp (about 600 MB; a full warm-up writes ~150-250 MB).
const CACHE_CAP_BYTES := 600 * 1024 * 1024
## What was run last, for Ctrl+F9 in Factorio and the launcher (game_swap.gd write_launch_info).
const LAUNCH_FILE := "user://launch.json"
## Settings' ENGINE_OVERRIDES (project.godot's project_settings_override) and the thread cap in it.
const ENGINE_OVERRIDES := "user://engine.cfg"
const THREADS_SECTION := "threading"
const THREADS_KEY := "worker_pool/max_threads"
## Fewer shaders than this to compile aren't worth a second start.
const LIFT_MIN_SHADERS := 16

## Test overrides (leave at defaults in normal runs).
static var build_file_override := ""
static var hashes_file_override := ""
static var cache_dirs_override: Array[String] = []
static var user_args_override: Variant = null
static var headless_override := -1
static var template_override := -1
static var baked_hash_file_override := ""
static var addon_roots_override: Variant = null
static var restart_runner_override: Callable = Callable()
static var driver_override := ""
static var engine_override := ""
static var cache_cap_override := -1
static var variants_override := ""
static var engine_overrides_override := ""
static var launch_file_override := ""
static var vr_override := -1
## The worker-thread cap this run started with (-2: read from ProjectSettings).
static var running_threads_override := -2

## The cap this process took out of engine.cfg (0: none), handed to the new process to write back.
static var _lifted_cap := 0

## The restarted process this one waits for (0: none).
static var child_pid := 0

static var _cached_stamp := ""
static var _has_cached_stamp := false
static var _cached_addon_dirs: Array[String] = []
static var _has_cached_addon_dirs := false


## Clears process-lifetime memoized stamp and add-on shader directories (for unit tests).
static func reset_cache() -> void:
	_cached_stamp = ""
	_has_cached_stamp = false
	_cached_addon_dirs = []
	_has_cached_addon_dirs = false


static func _can_use_cache() -> bool:
	return addon_roots_override == null and user_args_override == null and template_override == -1 and baked_hash_file_override == ""


## Called early during startup (boot.gd / main.gd). True when a new process was started: this one
## then only waits for it (wait_for_child).
static func restart_if_new_build() -> bool:
	child_pid = 0
	_lifted_cap = 0
	_restore_thread_cap(_arg_value("--warm-threads-restore=").to_int())
	var arg := _shader_refresh_arg()
	if arg == "off" or not _own_settings() or _is_headless() or OS.has_feature("web") or _has_user_arg("--shader-refresh-restarted"):
		return false
	var failed: Array[String] = []
	var wiped := _refresh_caches(arg, failed)
	var lifted := _lift_thread_cap()
	if not wiped and not lifted:
		return false
	return _start_again(failed)


## Records the build and deletes the caches when they are stale (header). True when they were due for
## deletion, so the game has to start again; `failed` gets the folders that couldn't be deleted.
static func _refresh_caches(arg: String, failed: Array[String]) -> bool:
	var stamp := build_stamp()
	var engine := engine_id()
	var build_file := _build_file()
	var had_file := FileAccess.file_exists(build_file)
	var info: Dictionary = _read_build_file(build_file)
	var had: String = str(info.get("stamp", ""))
	var had_engine: String = str(info.get("engine", ""))
	var clean_way := arg == "clean" or arg == "build"
	var why := ""
	if arg == "force":
		why = "forced"
	elif clean_way:
		if had == stamp:
			return false
		why = "new build"
	else:
		if not had_file or had == "":
			# A fresh profile: the engine made user://shader_cache before this ran; nothing in it is stale.
			print("[shader-refresh] first start: recording the build, nothing to delete")
			_write_build_file(build_file, stamp, 0, "", engine)
			return false
		if had_engine == "":
			if had == stamp:
				_write_build_file(build_file, stamp, int(info.get("warmed", 0)), str(info.get("raw_driver", "")), engine, str(info.get("variants", "")))
				return false
			why = "new build from an engine before engine= was recorded"
		elif had_engine != engine:
			why = "new engine (%s, was %s)" % [engine, had_engine]
		elif had == stamp:
			return false
		else:
			var size := caches_size()
			if size <= _cache_cap():
				print("[shader-refresh] new shaders (%s, was %s): keeping the caches (%d MB), changed shaders compile in this start" % [stamp, had, size / (1024 * 1024)])
				_write_build_file(build_file, stamp, 0, "", engine)
				return false
			why = "new shaders and the caches over the cap (%d MB > %d MB)" % [size / (1024 * 1024), _cache_cap() / (1024 * 1024)]
	var caches: Array[String] = []
	for d in _cache_dirs():
		if DirAccess.dir_exists_absolute(d) or SafeDelete.is_link(_globalize(d)):
			caches.append(d)
	if caches.is_empty():
		_write_build_file(build_file, stamp, 0, "", engine)
		return false
	print("[shader-refresh] %s (%s, was %s): deleting %s and starting again" % [why, stamp, had if had != "" else "none", ", ".join(caches)])
	for d in caches:
		if not SafeDelete.remove_tree_checked(_globalize(d)):
			failed.append(d)
	if failed.is_empty():
		_write_build_file(build_file, stamp, 0, "", engine)
		var hf := _globalize(_hashes_file())
		if FileAccess.file_exists(hf):
			DirAccess.remove_absolute(hf)
	else:
		printerr("[shader-refresh] couldn't delete cache dir(s) (%s); keeping old stamp so next start retries" % ", ".join(failed))
	return true


## Takes the worker-thread cap out of engine.cfg when this start would compile with it (header). True when
## it did: only a new process reads the file again. Anything wrong leaves the start as it is.
static func _lift_thread_cap() -> bool:
	if _arg_value("--warm-threads=") == "capped" or _arg_value("--worker-threads=") != "":
		return false
	var running := running_threads_override
	if running == -2:
		running = int(ProjectSettings.get_setting(THREADS_SECTION + "/" + THREADS_KEY, -1))
	if running <= 0 or not needs_compile() or changed_shader_paths().size() < LIFT_MIN_SHADERS:
		return false
	var path := _overrides_path()
	var cfg := ConfigFile.new()
	if not FileAccess.file_exists(path) or cfg.load(path) != OK or not cfg.has_section_key(THREADS_SECTION, THREADS_KEY):
		return false
	var cap := int(cfg.get_value(THREADS_SECTION, THREADS_KEY))
	cfg.erase_section_key(THREADS_SECTION, THREADS_KEY)
	if SafeFile.write_cfg(path, cfg) != "":
		printerr("[shader-refresh] couldn't rewrite engine.cfg; compiling with %d worker threads" % running)
		return false
	_lifted_cap = cap
	print("[shader-refresh] shaders to compile and only %d worker threads: starting again with all of them" % running)
	return true


## engine.cfg, or "" in a test with its own stamp file and no engine.cfg of its own (never the player's).
static func _overrides_path() -> String:
	if engine_overrides_override != "":
		return _globalize(engine_overrides_override)
	return "" if build_file_override != "" else _globalize(ENGINE_OVERRIDES)


## Writes the lifted thread cap back into engine.cfg, unless the file has one again.
static func _restore_thread_cap(cap: int) -> void:
	var path := _overrides_path()
	if cap <= 0 or path == "":
		return
	var cfg := ConfigFile.new()
	if FileAccess.file_exists(path) and cfg.load(path) != OK:
		return
	if cfg.has_section_key(THREADS_SECTION, THREADS_KEY):
		return
	cfg.set_value(THREADS_SECTION, THREADS_KEY, cap)
	if SafeFile.write_cfg(path, cfg) != "":
		printerr("[shader-refresh] couldn't put the thread cap back into engine.cfg")


## Starts the same command line again, marked so the new process doesn't restart in turn.
static func _start_again(failed: Array[String]) -> bool:
	var args := OS.get_cmdline_args()
	# Godot keeps engine options such as --path out of get_cmdline_args(): from source (the editor's
	# Godot running this project), the restart is told the project again, or it opens the project manager.
	if not OS.has_feature("template") and not args.has("--path"):
		var with_path := PackedStringArray(["--path", ProjectSettings.globalize_path("res://")])
		with_path.append_array(args)
		args = with_path
	# The same driver again: Godot keeps --rendering-driver (`--rendering-driver vulkan`, the way back to
	# Vulkan without the setting) out of get_cmdline_args() too, and the restart would otherwise start on
	# project.godot's / the Renderer setting's driver, not the one asked for.
	if not args.has("--rendering-driver") and current_driver() != "" and current_driver() != "dummy":
		var with_driver := PackedStringArray(["--rendering-driver", current_driver()])
		with_driver.append_array(args)
		args = with_driver
	# And VR: without --xr-mode on, which Godot keeps too, the restarted game would come up flat.
	if not args.has("--xr-mode") and _vr_runs():
		var with_vr := PackedStringArray(["--xr-mode", "on"])
		with_vr.append_array(args)
		args = with_vr
	var user := PackedStringArray()
	for a in _user_args():
		if a != "--shader-refresh=force" and a != "--shader-refresh-restarted" and a != "--shader-refresh-clean-failed" and not a.begins_with("--warm-threads-restore="):
			user.append(a)
	user.append("--shader-refresh-restarted")
	if _lifted_cap > 0:
		user.append("--warm-threads-restore=%d" % _lifted_cap)
	if not failed.is_empty():
		user.append("--shader-refresh-clean-failed")
	args.append("--")
	args.append_array(user)
	if OS.get_name() == "Windows":
		for i in args.size():
			args[i] = _closed(args[i])
	if restart_runner_override.is_valid():
		var started := bool(restart_runner_override.call(OS.get_executable_path(), args))
		if not started:
			_restore_thread_cap(_lifted_cap)
		return started
	var pid := OS.create_process(OS.get_executable_path(), args)
	if pid == -1:
		_restore_thread_cap(_lifted_cap)
		# No restart: this run goes on with whatever was cleared; the next start retries/rebuilds.
		printerr("[shader-refresh] couldn't start again; the next start rebuilds")
		return false
	child_pid = pid
	_name_successor(pid)
	return true


## Whether this start draws in a VR headset (vr_session.gd asks the same).
static func _vr_runs() -> bool:
	if vr_override != -1:
		return vr_override == 1
	var xr := XRServer.find_interface("OpenXR")
	return xr != null and xr.is_initialized()


## Godot puts an argument with a backslash between quotes and escapes none at its end (os_windows.cpp), so
## `--saves-dir=D:\saves\` would swallow every argument after it: the world to open, and the mark against a loop.
static func _closed(arg: String) -> String:
	var ends := arg.length() - arg.rstrip("\\").length()
	return arg + "\\".repeat(ends)


## launch.json gets the new process's number now: it writes its own only once its menu opens, after the
## compile, and until then Ctrl+F9 in Factorio (factorio-with-zenith.ps1) or a launcher opened meanwhile would
## take Zenith as closed and start a second one. Only in a file that names this program.
static func _name_successor(pid: int) -> void:
	var path := launch_file_override if launch_file_override != "" else "" if build_file_override != "" else LAUNCH_FILE
	if path == "" or not FileAccess.file_exists(path):
		return
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(path)) != OK or not json.data is Dictionary:
		return
	var info: Dictionary = json.data
	if str(info.get("exe", "")) != OS.get_executable_path():
		return
	info["pid"] = pid
	SafeFile.write_text(_globalize(path), JSON.stringify(info, "  "))


## This process after the restart: its window hidden, nothing drawn or processed (the Bridge autoload
## included; it binds nothing until connect_to), polling the new process every 0.25 s and ending with
## its exit code when it ends. `host` is boot.gd's or main.gd's node.
static func wait_for_child(host: Node) -> void:
	# Default: this process ends at once, so no second window is left frozen on Godot's start screen
	# (hiding it didn't always work on Windows). `--shader-refresh-parent=wait` keeps the old waiting
	# parent for launchers that follow the first process id and want the game's exit code.
	if _arg_value("--shader-refresh-parent=") != "wait":
		print("[shader-refresh] started again as process %d; this one ends now" % child_pid)
		OS.kill(OS.get_process_id())
		return
	print("[shader-refresh] started again as process %d; this one waits for it" % child_pid)
	var win := host.get_window()
	win.mode = Window.MODE_MINIMIZED
	win.visible = false
	RenderingServer.render_loop_enabled = false
	OS.low_processor_usage_mode = true
	Engine.max_fps = 4
	var bridge := host.get_node_or_null("/root/Bridge")
	if bridge != null:
		bridge.set_process(false)
		bridge.set_physics_process(false)
	host.set_process(false)
	var timer := Timer.new()
	timer.ignore_time_scale = true
	timer.wait_time = 0.25
	var poll := func() -> void:
		if OS.is_process_running(child_pid):
			return
		var code := 0
		if OS.has_method("get_process_exit_code"):  # Godot 4.4+
			code = int(OS.call("get_process_exit_code", child_pid))
		if code < 0:
			code = 0
		print("[shader-refresh] the restarted process ended (exit code %d)" % code)
		if code == 0:
			QuitTrace.note("restarted process ended with exit code 0 (this one is killed)")
			OS.kill(OS.get_process_id())
		else:
			QuitTrace.note("restarted process ended with exit code %d" % code)
			host.get_tree().quit(code)
	timer.timeout.connect(poll)
	host.add_child(timer)
	timer.start()


## True when the startup warm-up should compile all shaders rather than skipping or loading cached only.
static func needs_compile() -> bool:
	if _is_headless() or OS.has_feature("web") or not _own_settings():
		return false
	var arg := _shader_refresh_arg()
	if arg == "off" or _warm_shaders_arg() == "off":
		return false
	if arg == "force":
		return true
	var info: Dictionary = _read_build_file(_build_file())
	if str(info.get("stamp", "")) != build_stamp():
		return true
	if int(info.get("warmed", 0)) != 1:
		return true
	if str(info.get("driver", "")) != current_driver():
		return true
	if variants_need_warm(str(info.get("variants", "")), variants_id()):
		return true
	return not DirAccess.dir_exists_absolute(_shader_cache_dir())


## Records that the current build stamp finished shader warm-up (warmed=1), unless cache cleanup failed.
static func mark_warmed() -> void:
	if _is_headless() or OS.has_feature("web") or not _own_settings() or _shader_refresh_arg() == "off":
		return
	if _has_user_arg("--shader-refresh-clean-failed"):
		return
	var drv := current_driver()
	var eng := engine_id()
	var vars := variants_id()
	_write_build_file(_build_file(), build_stamp(), 1, drv, eng, vars)
	var hashes := _compute_shader_hashes(_all_warmable_shader_paths())
	_write_hashes_file(_hashes_file(), hashes, drv, eng, vars)


## True when only an incremental delta of changed shaders needs compiling (caches kept, engine/driver/variants match).
static func is_incremental_compile() -> bool:
	if not needs_compile():
		return false
	var delta_arg := _arg_value("--shader-delta-warm=").to_lower()
	if delta_arg == "off" or delta_arg == "false" or delta_arg == "0":
		return false
	var refresh_arg := _shader_refresh_arg()
	if refresh_arg == "clean" or refresh_arg == "force" or refresh_arg == "build":
		return false
	if _warm_shaders_arg() == "all":
		return false
	if not DirAccess.dir_exists_absolute(_shader_cache_dir()):
		return false
	var build_info: Dictionary = _read_build_file(_build_file())
	if str(build_info.get("stamp", "")) == "":
		return false
	var drv := current_driver()
	var eng := engine_id()
	var vars := variants_id()
	var had_eng := str(build_info.get("engine", ""))
	if had_eng != "" and had_eng != eng:
		return false
	if str(build_info.get("driver", "")) != drv:
		return false
	if variants_need_warm(str(build_info.get("variants", "")), vars):
		return false
	var stored := _read_hashes_file(_hashes_file())
	if stored.is_empty() or not (stored.get("shaders") is Dictionary):
		return false
	if str(stored.get("engine", "")) != eng:
		return false
	if str(stored.get("driver", "")) != drv:
		return false
	if str(stored.get("variants", "")) != vars:
		return false
	return true


## Shader paths to compile: empty when warm, only changed/new shaders on incremental compile, or full set on cold/full.
static func changed_shader_paths() -> PackedStringArray:
	if not needs_compile() and _warm_shaders_arg() != "all":
		return PackedStringArray()
	var all_paths := _all_warmable_shader_paths()
	if not is_incremental_compile():
		return all_paths
	var stored := _read_hashes_file(_hashes_file())
	var prev: Dictionary = stored.get("shaders", {})
	var cur := _compute_shader_hashes(all_paths)
	var changed := PackedStringArray()
	for p: String in all_paths:
		if not prev.has(p) or str(prev[p]) != str(cur.get(p, "")):
			changed.append(p)
	return changed


## The shader versions this start compiles: "<disabled scene-variant flags>,xr<0|1>" from ProjectSettings
## (project.godot after engine.cfg's overrides, as the renderer read them at start). Zenith's: "15,xr0";
## Godot's stock (`--shader-variants=all`): "0,xr1".
static func variants_id() -> String:
	if variants_override != "":
		return variants_override
	var off := int(ProjectSettings.get_setting("rendering/shader_compiler/disabled_scene_variants", 0))
	var xr := bool(ProjectSettings.get_setting("xr/shaders/enabled", false))
	return "%d,xr%d" % [off, 1 if xr else 0]


## True when the versions `now` compiles include some the warm-up under `warmed` left out: a version kind
## disabled then and enabled now, or the VR versions on now and off then. Fewer versions now (Godot's stock
## back to Zenith's) need nothing: they were all warmed. An empty or unreadable `warmed` (a file from before
## this check) counts as every version warmed.
static func variants_need_warm(warmed: String, now: String) -> bool:
	var w := _parse_variants(warmed)
	var n := _parse_variants(now)
	if w.is_empty() or n.is_empty():
		return false
	if (int(w["off"]) & ~int(n["off"])) != 0:
		return true
	return bool(n["xr"]) and not bool(w["xr"])


static func _parse_variants(text: String) -> Dictionary:
	var parts := text.strip_edges().split(",")
	if parts.size() != 2 or not parts[0].is_valid_int() or not (parts[1] == "xr0" or parts[1] == "xr1"):
		return {}
	return {"off": int(parts[0]), "xr": parts[1] == "xr1"}


## The rendering driver this run draws with ("d3d12", "vulkan", ...).
static func current_driver() -> String:
	if driver_override != "":
		return driver_override
	return RenderingServer.get_current_rendering_driver_name()


## The Godot engine running this: version, commit hash and the engine binary's size and modified time
## (the exe holds the engine, the game is in the .pck beside it), so the official engine and our own
## template build of the same version differ, and so does every rebuild of our template.
static func engine_id() -> String:
	if engine_override != "":
		return engine_override
	var info := Engine.get_version_info()
	var parts: Array[String] = [str(info.get("string", "")), str(info.get("hash", "")).left(12)]
	var exe := OS.get_executable_path()
	var f := FileAccess.open(exe, FileAccess.READ)
	if f != null:
		parts.append("exe:%d:%d" % [f.get_length(), FileAccess.get_modified_time(exe)])
		f.close()
	return " ".join(parts).replace(" ", "_")


## Bytes in the cache folders (CACHE_DIRS), walked file by file; links aren't followed.
static func caches_size() -> int:
	var total := 0
	for d in _cache_dirs():
		var p := _globalize(d)
		if DirAccess.dir_exists_absolute(p) and not SafeDelete.is_link(p):
			total += _dir_size(p)
	return total


static func _dir_size(dir: String) -> int:
	var total := 0
	for sub in DirAccess.get_directories_at(dir):
		var sp := dir.path_join(sub)
		if not SafeDelete.is_link(sp):
			total += _dir_size(sp)
	for fname in DirAccess.get_files_at(dir):
		var f := FileAccess.open(dir.path_join(fname), FileAccess.READ)
		if f != null:
			total += f.get_length()
			f.close()
	return total


static func _cache_cap() -> int:
	return cache_cap_override if cache_cap_override >= 0 else CACHE_CAP_BYTES


## Returns the build stamp string (see header).
static func build_stamp() -> String:
	if _has_cached_stamp and _can_use_cache():
		return _cached_stamp
	var godot_ver: String = str(Engine.get_version_info().get("string", ""))
	var parts: Array[String] = []
	if _shader_refresh_arg() == "build":
		parts.append(str(ProjectSettings.get_setting("application/config/version", "")))
		parts.append(godot_ver)
		if _is_template():
			_append_exe_pck_parts(parts)
		else:
			parts.append(source_shader_hash())
	else:
		parts.append(godot_ver)
		if _is_template():
			var baked := _read_baked_hash()
			if baked != "":
				parts.append(baked)
			else:
				_append_exe_pck_parts(parts)
		else:
			parts.append(source_shader_hash())
	parts.append("addons:" + addon_shader_hash())
	var stamp := " ".join(parts)
	if _can_use_cache():
		_cached_stamp = stamp
		_has_cached_stamp = true
	return stamp


## Deterministic MD5 hex over sorted .gdshader and .gdshaderinc files under `root` (shared with export).
static func source_shader_hash(root: String = "res://") -> String:
	var files: Array[String] = []
	_shader_files(root, files)
	files.sort()
	return _md5_for_files(files)


## Deterministic MD5 hex over .gdshader and .gdshaderinc files across add-on directories, or "none".
## Uses canonical add-on-relative keys so switching worktrees or passing explicit --addons= paths
## keeps the same stamp when shader contents match.
static func addon_shader_hash(extra_dirs: Array = []) -> String:
	var entries := _collect_addon_shader_entries(extra_dirs)
	if entries.is_empty():
		return "none"
	return _md5_for_entries(entries)


## Returns existing add-on directories containing .gdshader files (deduplicated, sorted).
static func addon_shader_dirs() -> Array[String]:
	if _has_cached_addon_dirs and _can_use_cache():
		return _cached_addon_dirs.duplicate()
	var entries := _collect_addon_shader_entries([])
	var seen := {}
	var dirs: Array[String] = []
	for entry in entries:
		var p: String = str(entry.get("path", ""))
		if not p.to_lower().ends_with(".gdshader"):
			continue
		var dir := p.get_base_dir()
		if dir != "" and DirAccess.dir_exists_absolute(dir) and not seen.has(dir):
			seen[dir] = true
			dirs.append(dir)
	dirs.sort()
	if _can_use_cache():
		_cached_addon_dirs = dirs.duplicate()
		_has_cached_addon_dirs = true
	return dirs


static func _collect_addon_shader_entries(extra_dirs: Array = []) -> Array[Dictionary]:
	var by_key := {}
	for root in _addon_roots(extra_dirs):
		var found: Array[String] = []
		_shader_files(root, found)
		var is_single_addon := FileAccess.file_exists(root.path_join("addon.json"))
		var addon_name := root.get_file()
		for p in found:
			var norm := p.replace("\\", "/").simplify_path()
			var rel := norm.substr(root.length()).trim_prefix("/") if norm.begins_with(root) else norm
			var key: String = addon_name + "/" + rel if is_single_addon and addon_name != "" else rel
			if not by_key.has(key):
				by_key[key] = norm
	var keys: Array[String] = []
	for raw_key in by_key.keys():
		keys.append(str(raw_key))
	keys.sort()
	var entries: Array[Dictionary] = []
	for k in keys:
		entries.append({"key": k, "path": str(by_key[k])})
	return entries


static func _addon_roots(extra_dirs: Array = []) -> Array[String]:
	var raw: Array[String] = []
	if addon_roots_override is Array:
		var override_list: Array = addon_roots_override
		for d in override_list:
			raw.append(str(d))
	else:
		var given := _arg_value("--addons=")
		if given != "":
			for part in given.split(",", false):
				raw.append(part.strip_edges())
		if not _has_user_arg("--no-addons"):
			var saved_map := _read_addon_settings()
			var bundled_map := _read_bundled_defaults()
			var default_on := _arg_value("--addons-default=") == "on"
			var containers: Array[String] = []
			containers.append("user://addons")
			if _is_template():
				var exe_dir := OS.get_executable_path().get_base_dir()
				containers.append(exe_dir.path_join("addons"))
				if OS.get_name() == "macOS" and exe_dir.ends_with(".app/Contents/MacOS"):
					containers.append(exe_dir.path_join("../../..").simplify_path().path_join("addons"))
			else:
				var repo := ProjectSettings.globalize_path("res://").trim_suffix("/").get_base_dir()
				containers.append(repo.path_join("addons"))
				containers.append(repo.path_join("addons-src"))
			var norm_containers: Array[String] = []
			for c in containers:
				var nc := _normalize_dir(c)
				if nc != "" and DirAccess.dir_exists_absolute(nc) and not norm_containers.has(nc):
					norm_containers.append(nc)
			for nc in norm_containers:
				if FileAccess.file_exists(nc.path_join("addon.json")):
					if _addon_dir_enabled(nc, saved_map, bundled_map, default_on):
						raw.append(nc)
				else:
					var subs := DirAccess.get_directories_at(nc)
					subs.sort()
					for sub in subs:
						if sub.begins_with("."):
							continue
						var sub_dir := nc.path_join(sub)
						if FileAccess.file_exists(sub_dir.path_join("addon.json")):
							if _addon_dir_enabled(sub_dir, saved_map, bundled_map, default_on):
								raw.append(sub_dir)
			var cache_dir := _normalize_dir("user://addons-cache")
			if cache_dir != "" and DirAccess.dir_exists_absolute(cache_dir):
				var cache_subs := DirAccess.get_directories_at(cache_dir)
				cache_subs.sort()
				if not cache_subs.is_empty():
					var zip_ids := _live_zip_addon_ids(norm_containers, given)
					for sub in cache_subs:
						if sub.begins_with("."):
							continue
						var sub_dir := cache_dir.path_join(sub)
						if not FileAccess.file_exists(sub_dir.path_join("addon.json")):
							continue
						var id := _read_addon_id(sub_dir)
						if id != "" and zip_ids.has(id) and _is_addon_enabled(id, saved_map, bundled_map, default_on):
							raw.append(sub_dir)
	for d in extra_dirs:
		raw.append(str(d))
	var seen := {}
	var out: Array[String] = []
	for r in raw:
		var p := _normalize_dir(r)
		if p != "" and DirAccess.dir_exists_absolute(p) and not seen.has(p):
			seen[p] = true
			out.append(p)
	return out


static func _read_addon_settings() -> Dictionary:
	var out := {}
	var path := _arg_value("--settings-file=")
	if path == "":
		path = "user://settings.cfg"
	var cfg := ConfigFile.new()
	if cfg.load(path) != OK or not cfg.has_section("addons"):
		return out
	for key in cfg.get_section_keys("addons"):
		var on: Variant = SettingTypes.as_like(cfg.get_value("addons", key), false)
		if on != null:
			out[str(key)] = on
	return out


static func _read_bundled_defaults() -> Dictionary:
	var path := ""
	if _is_template():
		var exe_dir := OS.get_executable_path().get_base_dir()
		path = exe_dir.path_join("addons/bundled.json")
		if not FileAccess.file_exists(path) and OS.get_name() == "macOS" and exe_dir.ends_with(".app/Contents/MacOS"):
			path = exe_dir.path_join("../../..").simplify_path().path_join("addons/bundled.json")
	else:
		var repo := ProjectSettings.globalize_path("res://").trim_suffix("/").get_base_dir()
		path = repo.path_join("addons/bundled.json")
	if path == "" or not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if parsed is Dictionary else {}


static func _read_addon_id(dir: String) -> String:
	var manifest := dir.path_join("addon.json")
	if not FileAccess.file_exists(manifest):
		return dir.get_file()
	var json := JSON.new()
	var text := FileAccess.get_file_as_string(manifest)
	if text != "" and json.parse(text) == OK and json.data is Dictionary:
		var d: Dictionary = json.data
		var id := str(d.get("id", ""))
		if id != "":
			return id
	return dir.get_file()


static func _is_addon_enabled(id: String, saved_map: Dictionary, bundled_map: Dictionary, default_on: bool) -> bool:
	if saved_map.has(id):
		return bool(saved_map[id])
	if bundled_map.has(id):
		return bool(bundled_map[id])
	return default_on


static func _addon_dir_enabled(dir: String, saved_map: Dictionary, bundled_map: Dictionary, default_on: bool) -> bool:
	var id := _read_addon_id(dir)
	if id == "":
		return false
	return _is_addon_enabled(id, saved_map, bundled_map, default_on)


static func _live_zip_addon_ids(containers: Array[String], given: String) -> Dictionary:
	var ids := {}
	var dirs := containers.duplicate()
	if given != "":
		for part in given.split(",", false):
			var p := _normalize_dir(part)
			if p != "":
				if p.to_lower().ends_with(".zip") and FileAccess.file_exists(p):
					var zid := _read_zip_addon_id(p)
					if zid != "":
						ids[zid] = true
				elif not dirs.has(p) and DirAccess.dir_exists_absolute(p):
					dirs.append(p)
	for d in dirs:
		for f in DirAccess.get_files_at(d):
			if f.to_lower().ends_with(".zip"):
				var zid := _read_zip_addon_id(d.path_join(f))
				if zid != "":
					ids[zid] = true
	return ids


static func _read_zip_addon_id(zip_path: String) -> String:
	var zip := ZIPReader.new()
	if zip.open(zip_path) == OK:
		var files := zip.get_files()
		var manifest := ""
		for f in files:
			if f == "addon.json" or (f.get_file() == "addon.json" and f.count("/") == 1):
				if manifest == "" or f.length() < manifest.length():
					manifest = f
		if manifest != "":
			var text := zip.read_file(manifest).get_string_from_utf8()
			var json := JSON.new()
			if text != "" and json.parse(text) == OK and json.data is Dictionary:
				var d: Dictionary = json.data
				var id := str(d.get("id", ""))
				if id != "":
					zip.close()
					return id
		zip.close()
	var base := zip_path.get_file().get_basename()
	var cut := base.rfind("_")
	if cut > 0 and base.substr(cut + 1).replace(".", "").is_valid_int():
		return base.left(cut)
	return base


static func _normalize_dir(path: String) -> String:
	var p := path.strip_edges()
	if p == "":
		return ""
	if p.begins_with("user://") or p.begins_with("res://"):
		p = ProjectSettings.globalize_path(p)
	return p.replace("\\", "/").trim_suffix("/").simplify_path()


static func _md5_for_entries(entries: Array[Dictionary]) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_MD5)
	for entry in entries:
		var key: String = str(entry.get("key", ""))
		var p: String = str(entry.get("path", ""))
		ctx.update(key.to_utf8_buffer())
		var bytes := FileAccess.get_file_as_bytes(p)
		if not bytes.is_empty():
			ctx.update(bytes)
	return ctx.finish().hex_encode()


static func _md5_for_files(files: Array[String]) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_MD5)
	for p in files:
		ctx.update(p.to_utf8_buffer())
		var bytes := FileAccess.get_file_as_bytes(p)
		if not bytes.is_empty():
			ctx.update(bytes)
	return ctx.finish().hex_encode()


static func _shader_files(dir: String, out: Array[String]) -> void:
	var subs := DirAccess.get_directories_at(dir)
	subs.sort()
	for d in subs:
		if not d.begins_with("."):
			_shader_files(dir.path_join(d), out)
	var files := DirAccess.get_files_at(dir)
	files.sort()
	for f in files:
		var lower := f.to_lower()
		if lower.ends_with(".gdshader") or lower.ends_with(".gdshaderinc"):
			out.append(dir.path_join(f))


static func _append_exe_pck_parts(parts: Array[String]) -> void:
	var exe := OS.get_executable_path()
	for p in [exe, exe.get_basename() + ".pck"]:
		var f := FileAccess.open(p, FileAccess.READ)
		if f != null:
			parts.append("%s:%d:%d" % [p.get_file(), f.get_length(), FileAccess.get_modified_time(p)])
			f.close()


static func _read_baked_hash() -> String:
	var path := baked_hash_file_override if baked_hash_file_override != "" else BAKED_HASH_FILE
	if not FileAccess.file_exists(path):
		return ""
	return FileAccess.get_file_as_string(path).strip_edges()


static func _read_build_file(path: String) -> Dictionary:
	var out := {"stamp": "", "warmed": 0, "driver": "vulkan", "raw_driver": "", "engine": "", "variants": ""}
	if not FileAccess.file_exists(path):
		return out
	var text := FileAccess.get_file_as_string(path)
	var has_kv := false
	var legacy_line := ""
	for raw_line in text.split("\n"):
		var line := raw_line.replace("\r", "").strip_edges()
		if line == "":
			continue
		if line.begins_with("stamp="):
			out["stamp"] = line.substr("stamp=".length()).strip_edges()
			has_kv = true
		elif line.begins_with("warmed="):
			out["warmed"] = 1 if line.substr("warmed=".length()).strip_edges() == "1" else 0
			has_kv = true
		elif line.begins_with("driver="):
			out["driver"] = line.substr("driver=".length()).strip_edges()
			out["raw_driver"] = out["driver"]
		elif line.begins_with("engine="):
			out["engine"] = line.substr("engine=".length()).strip_edges()
		elif line.begins_with("variants="):
			out["variants"] = line.substr("variants=".length()).strip_edges()
		elif legacy_line == "":
			legacy_line = line
	if not has_kv and legacy_line != "":
		out["stamp"] = legacy_line
		out["warmed"] = 0
	return out


## Whole or not at all (SafeFile), as the hashes: Zenith is closed in the middle of a first start often enough, and an
## empty record read as a fresh profile, one cut off in its engine as another engine (every cache deleted, a restart).
static func _write_build_file(path: String, stamp: String, warmed: int, driver := "", engine := "", variants := "") -> void:
	var text := "stamp=%s\nwarmed=%d\n" % [stamp, 1 if warmed == 1 else 0]
	if driver != "":
		text += "driver=%s\n" % driver
	if engine != "":
		text += "engine=%s\n" % engine
	if variants != "":
		text += "variants=%s\n" % variants
	SafeFile.write_text(_globalize(path), text)


static func _hashes_file() -> String:
	if hashes_file_override != "":
		return hashes_file_override
	if build_file_override != "":
		return build_file_override.get_base_dir().path_join("shader-hashes.json")
	return HASHES_FILE


static func _all_warmable_shader_paths() -> PackedStringArray:
	var seen := {}
	_collect_gdshaders("res://shaders", false, seen)
	for raw_dir in addon_shader_dirs():
		var d := str(raw_dir).replace("\\", "/")
		if d.ends_with("/") and not d.ends_with("://"):
			d = d.trim_suffix("/")
		if d != "" and DirAccess.dir_exists_absolute(d):
			_collect_gdshaders(d, true, seen)
	var keys: Array[String] = []
	for k in seen.keys():
		keys.append(str(k))
	keys.sort()
	var out := PackedStringArray()
	for k in keys:
		out.append(k)
	return out


static func _collect_gdshaders(dir: String, recursive: bool, seen: Dictionary) -> void:
	for f in DirAccess.get_files_at(dir):
		var fname: String = f.trim_suffix(".remap")
		if not fname.ends_with(".gdshader"):
			continue
		var path := dir.path_join(fname)
		if fname.ends_with("_old.gdshader") and not ResourceLoader.has_cached(path):
			continue
		seen[path] = true
	if recursive:
		for sub in DirAccess.get_directories_at(dir):
			if not sub.begins_with("."):
				_collect_gdshaders(dir.path_join(sub), true, seen)


static func _normalize_shader_path(path: String) -> String:
	var p := path.replace("\\", "/")
	if p.begins_with("res://"):
		return "res://" + p.substr(6).simplify_path().trim_prefix("/")
	if p.begins_with("user://"):
		return "user://" + p.substr(7).simplify_path().trim_prefix("/")
	return p.simplify_path()


static func _expanded_shader_md5(path: String, inc_cache: Dictionary, visiting: Dictionary) -> String:
	var norm := _normalize_shader_path(path)
	if visiting.has(norm):
		return ""
	if inc_cache.has(norm):
		return str(inc_cache[norm])
	if not FileAccess.file_exists(norm):
		inc_cache[norm] = "missing"
		return "missing"
	visiting[norm] = true
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_MD5)
	var bytes := FileAccess.get_file_as_bytes(norm)
	if not bytes.is_empty():
		ctx.update(bytes)
	var text := FileAccess.get_file_as_string(norm)
	var base_dir := norm.get_base_dir()
	var seen_inc := {}
	for raw_line in text.split("\n"):
		var line := raw_line.strip_edges()
		if not line.begins_with("#include"):
			continue
		var q1 := line.find("\"")
		if q1 < 0:
			continue
		var q2 := line.find("\"", q1 + 1)
		if q2 <= q1 + 1:
			continue
		var inc := line.substr(q1 + 1, q2 - q1 - 1).strip_edges()
		if inc == "":
			continue
		if not inc.begins_with("res://") and not inc.begins_with("user://") and not inc.is_absolute_path():
			inc = base_dir.path_join(inc)
		inc = _normalize_shader_path(inc)
		if seen_inc.has(inc):
			continue
		seen_inc[inc] = true
		ctx.update(("#inc:" + inc + ":" + _expanded_shader_md5(inc, inc_cache, visiting)).to_utf8_buffer())
	visiting.erase(norm)
	var digest := ctx.finish().hex_encode()
	inc_cache[norm] = digest
	return digest


static func _compute_shader_hashes(paths: PackedStringArray) -> Dictionary:
	var inc_cache := {}
	var out := {}
	for p: String in paths:
		out[p] = _expanded_shader_md5(p, inc_cache, {})
	return out


static func _read_hashes_file(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var json := JSON.new()
	var text := FileAccess.get_file_as_string(path)
	if text == "" or json.parse(text) != OK or not (json.data is Dictionary):
		return {}
	return json.data as Dictionary


static func _write_hashes_file(path: String, shaders_map: Dictionary, driver: String, engine: String, variants: String) -> void:
	var payload := {
		"engine": engine,
		"driver": driver,
		"variants": variants,
		"shaders": shaders_map,
	}
	SafeFile.write_text(_globalize(path), JSON.stringify(payload))


static func _build_file() -> String:
	return build_file_override if build_file_override != "" else BUILD_FILE


static func _cache_dirs() -> Array[String]:
	if not cache_dirs_override.is_empty():
		return cache_dirs_override
	var out: Array[String] = []
	for d in CACHE_DIRS:
		out.append(d)
	return out


static func _shader_cache_dir() -> String:
	if not cache_dirs_override.is_empty():
		for d in cache_dirs_override:
			if d.replace("\\", "/").trim_suffix("/").get_file() == "shader_cache":
				return d
		return cache_dirs_override[0]
	return CACHE_DIRS[0]


static func _globalize(d: String) -> String:
	if d.begins_with("user://") or d.begins_with("res://"):
		return ProjectSettings.globalize_path(d)
	return d


static func _user_args() -> PackedStringArray:
	if user_args_override is PackedStringArray:
		return user_args_override
	if user_args_override is Array:
		var out := PackedStringArray()
		var list: Array = user_args_override
		for a in list:
			out.append(str(a))
		return out
	return OS.get_cmdline_user_args()


static func _has_user_arg(flag: String) -> bool:
	for a in _user_args():
		if a == flag:
			return true
	return false


static func _arg_value(prefix: String) -> String:
	for a in _user_args():
		if a.begins_with(prefix):
			return a.substr(prefix.length())
	return ""


static func _shader_refresh_arg() -> String:
	return _arg_value("--shader-refresh=")


static func _warm_shaders_arg() -> String:
	return _arg_value("--warm-shaders=")


static func _own_settings() -> bool:
	for a in _user_args():
		if a.begins_with("--settings-file="):
			return false
	return true


static func _is_headless() -> bool:
	if headless_override != -1:
		return headless_override == 1
	return DisplayServer.get_name() == "headless"


static func _is_template() -> bool:
	if template_override != -1:
		return template_override == 1
	return OS.has_feature("template")
