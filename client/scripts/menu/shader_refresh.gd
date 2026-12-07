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
## Ultra-lightweight by design: NEVER preloads AddonHost, Paths, Settings, main.gd, or any .gdshader.
## Skips restarts/compilation in headless, web, --settings-file=, or --shader-refresh=off runs.

const SafeDelete := preload("res://scripts/safe_delete.gd")
const Switches := preload("res://scripts/switches.gd")
const QuitTrace := preload("res://scripts/menu/quit_trace.gd")

const BUILD_FILE := "user://build-stamp.txt"
const BAKED_HASH_FILE := "res://data/shader_stamp.txt"
const CACHE_DIRS := ["user://shader_cache", "user://vulkan", "user://d3d12"]
## Past this the caches are deleted with the next new stamp (about 600 MB; a full warm-up writes ~150-250 MB).
const CACHE_CAP_BYTES := 600 * 1024 * 1024

## Test overrides (leave at defaults in normal runs).
static var build_file_override := ""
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

## The restarted process this one waits for (0: none).
static var child_pid := 0


## Called early during startup (boot.gd / main.gd). True when a new process was started: this one
## then only waits for it (wait_for_child).
static func restart_if_new_build() -> bool:
	child_pid = 0
	var arg := _shader_refresh_arg()
	if arg == "off" or not _own_settings() or _is_headless() or OS.has_feature("web") or _has_user_arg("--shader-refresh-restarted"):
		return false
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
	var failed: Array[String] = []
	for d in caches:
		if not SafeDelete.remove_tree_checked(_globalize(d)):
			failed.append(d)
	if failed.is_empty():
		_write_build_file(build_file, stamp, 0, "", engine)
	else:
		printerr("[shader-refresh] couldn't delete cache dir(s) (%s); keeping old stamp so next start retries" % ", ".join(failed))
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
	var user := PackedStringArray()
	for a in _user_args():
		if a != "--shader-refresh=force" and a != "--shader-refresh-restarted" and a != "--shader-refresh-clean-failed":
			user.append(a)
	user.append("--shader-refresh-restarted")
	if not failed.is_empty():
		user.append("--shader-refresh-clean-failed")
	args.append("--")
	args.append_array(user)
	if restart_runner_override.is_valid():
		return bool(restart_runner_override.call(OS.get_executable_path(), args))
	var pid := OS.create_process(OS.get_executable_path(), args)
	if pid == -1:
		# No restart: this run goes on with whatever was cleared; the next start retries/rebuilds.
		printerr("[shader-refresh] couldn't start again; the next start rebuilds")
		return false
	child_pid = pid
	return true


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
	_write_build_file(_build_file(), build_stamp(), 1, current_driver(), engine_id(), variants_id())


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
	return " ".join(parts)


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
		raw.append("user://addons")
		raw.append("user://addons-cache")
		if _is_template():
			var exe_dir := OS.get_executable_path().get_base_dir()
			raw.append(exe_dir.path_join("addons"))
			if OS.get_name() == "macOS" and exe_dir.ends_with(".app/Contents/MacOS"):
				raw.append(exe_dir.path_join("../../..").simplify_path().path_join("addons"))
		else:
			var repo := ProjectSettings.globalize_path("res://").trim_suffix("/").get_base_dir()
			raw.append(repo.path_join("addons"))
			raw.append(repo.path_join("addons-src"))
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


static func _write_build_file(path: String, stamp: String, warmed: int, driver := "", engine := "", variants := "") -> void:
	var parent := _globalize(path).get_base_dir()
	if parent != "" and not parent.ends_with("://") and not DirAccess.dir_exists_absolute(parent):
		DirAccess.make_dir_recursive_absolute(parent)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		var text := "stamp=%s\nwarmed=%d\n" % [stamp, 1 if warmed == 1 else 0]
		if driver != "":
			text += "driver=%s\n" % driver
		if engine != "":
			text += "engine=%s\n" % engine
		if variants != "":
			text += "variants=%s\n" % variants
		f.store_string(text)
		f.close()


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
