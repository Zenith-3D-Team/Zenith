extends SceneTree
## Tests smart shader-hash cache refresh, lock-safe cache deletion, legacy stamp compatibility,
## addon shader hashing/directory discovery, and export plugin hash parity.
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file "<abs>/art-src/check-logs/shader_refresh_test.godot.log" -s res://tests/shader_refresh_test.gd

const SafeDelete := preload("res://scripts/safe_delete.gd")
const ShaderRefresh := preload("res://scripts/menu/shader_refresh.gd")
const AddonSources := preload("res://tests/addon_sources.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const ShaderHashExport := preload("res://addons/zenith_export/shader_hash_export.gd")

var _fails := 0


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _write_text(path: String, text: String) -> void:
	var parent := path.get_base_dir()
	if parent != "" and not DirAccess.dir_exists_absolute(parent):
		DirAccess.make_dir_recursive_absolute(parent)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()


func _reset_overrides() -> void:
	ShaderRefresh.launch_file_override = ""
	ShaderRefresh.vr_override = -1
	ShaderRefresh.child_pid = 0
	ShaderRefresh.build_file_override = ""
	ShaderRefresh.cache_dirs_override = []
	ShaderRefresh.user_args_override = null
	ShaderRefresh.headless_override = -1
	ShaderRefresh.template_override = -1
	ShaderRefresh.baked_hash_file_override = ""
	ShaderRefresh.addon_roots_override = null
	ShaderRefresh.restart_runner_override = Callable()
	ShaderRefresh.driver_override = ""
	ShaderRefresh.engine_override = "eng-A"
	ShaderRefresh.cache_cap_override = -1
	ShaderRefresh.variants_override = "15,xr0"
	ShaderRefresh.hashes_file_override = ""
	ShaderRefresh.engine_overrides_override = ""
	ShaderRefresh.running_threads_override = -1
	ShaderRefresh.reset_cache()


func _make_link(at: String, to: String) -> bool:
	DirAccess.make_dir_recursive_absolute(at.get_base_dir())
	var out: Array = []
	if OS.get_name() == "Windows":
		OS.execute("cmd", ["/c", "mklink", "/J", at.replace("/", "\\"), to.replace("/", "\\")], out, true)
	else:
		OS.execute("ln", ["-s", to, at], out, true)
	return SafeDelete.is_link(at)


func _collect_shaders_manual(dir: String, out: Array[String]) -> void:
	for d in DirAccess.get_directories_at(dir):
		if not d.begins_with("."):
			_collect_shaders_manual(dir.path_join(d), out)
	for f in DirAccess.get_files_at(dir):
		var lower := f.to_lower()
		if lower.ends_with(".gdshader") or lower.ends_with(".gdshaderinc"):
			out.append(dir.path_join(f))


func _initialize() -> void:
	var base := OS.get_temp_dir().replace("\\", "/").path_join("zenith-tests/shader-refresh-%d" % OS.get_process_id())
	SafeDelete.remove_tree_checked(base)
	DirAccess.make_dir_recursive_absolute(base)

	_test_lightweight_preloads()
	_test_safe_delete_checked(base)
	_test_stamp_and_compile_state(base)
	_test_restart_and_locking(base)
	_test_smart_refresh(base)
	_test_smart_edges(base)
	_test_shader_variants(base)
	_test_addon_shader_hash_and_dirs(base)
	_test_export_hash_parity(base)
	_test_delta_cache_enabled_and_nul(base)
	_test_thread_cap(base)
	_test_handover(base)
	_test_records_whole(base)

	_reset_overrides()
	_check(SafeDelete.remove_tree_checked(base), "cleanup removes test temp directory")
	print("SHADER REFRESH FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)


func _test_lightweight_preloads() -> void:
	var src := FileAccess.get_file_as_string("res://scripts/menu/shader_refresh.gd")
	var forbidden := ["addon_host.gd", "paths.gd", "settings.gd", "main.gd", ".gdshader"]
	var clean := true
	for raw_line in src.split("\n"):
		var line := raw_line.strip_edges()
		if line.begins_with("#"):
			continue
		if not line.contains("preload(") and not line.contains("load("):
			continue
		for pat in forbidden:
			if line.contains(pat):
				clean = false
	_check(clean, "shader_refresh.gd has no heavy preloads (AddonHost/Paths/Settings/main/.gdshader)")


func _test_safe_delete_checked(base: String) -> void:
	_check(not SafeDelete.remove_tree_checked(""), "remove_tree_checked rejects empty path")
	_check(SafeDelete.remove_tree_checked(base.path_join("does-not-exist")), "remove_tree_checked returns true for missing path")

	var plain_file := base.path_join("plain-file.txt")
	_write_text(plain_file, "keep")
	_check(not SafeDelete.remove_tree_checked(plain_file) and FileAccess.file_exists(plain_file),
		"remove_tree_checked returns false and preserves a plain file path")

	var tree := base.path_join("tree")
	_write_text(tree.path_join("sub/a.txt"), "a")
	_check(SafeDelete.remove_tree_checked(tree) and not DirAccess.dir_exists_absolute(tree),
		"remove_tree_checked deletes nested directory and returns true")

	var target := base.path_join("link-target")
	_write_text(target.path_join("keep.txt"), "safe")
	var direct_link := base.path_join("direct-link")
	if _make_link(direct_link, target):
		_check(SafeDelete.remove_tree_checked(direct_link) and not SafeDelete.is_link(direct_link),
			"remove_tree_checked removes a top-level junction/symlink directly")
		_check(FileAccess.file_exists(target.path_join("keep.txt")),
			"remove_tree_checked on a top-level link preserves target files")
	var holder := base.path_join("holder")
	if _make_link(holder.path_join("linked"), target):
		_check(SafeDelete.remove_tree_checked(holder) and not DirAccess.dir_exists_absolute(holder),
			"remove_tree_checked deletes folder holding junction/symlink")
		_check(FileAccess.file_exists(target.path_join("keep.txt")),
			"remove_tree_checked preserves junction/symlink target files")

	if OS.get_name() == "Windows":
		var locked_dir := base.path_join("locked-dir")
		var locked_file := locked_dir.path_join("lock.bin")
		_write_text(locked_file, "busy")
		var handle := FileAccess.open(locked_file, FileAccess.READ_WRITE)
		_check(handle != null, "test opened locked file handle on Windows")
		_check(not SafeDelete.remove_tree_checked(locked_dir) and DirAccess.dir_exists_absolute(locked_dir),
			"remove_tree_checked returns false when a file inside is locked")
		handle = null
		_check(SafeDelete.remove_tree_checked(locked_dir) and not DirAccess.dir_exists_absolute(locked_dir),
			"remove_tree_checked succeeds once lock handle is released")


func _test_stamp_and_compile_state(base: String) -> void:
	_reset_overrides()
	var build_file := base.path_join("state/build-stamp.txt")
	var cache_shader := base.path_join("state/caches/shader_cache")
	var cache_vk := base.path_join("state/caches/vulkan")
	ShaderRefresh.build_file_override = build_file
	ShaderRefresh.cache_dirs_override = [cache_shader, cache_vk]
	ShaderRefresh.addon_roots_override = []

	# Real headless skips compile & mark_warmed.
	ShaderRefresh.headless_override = -1
	ShaderRefresh.user_args_override = PackedStringArray()
	_check(not ShaderRefresh.needs_compile(), "headless run skips shader compilation")
	ShaderRefresh.mark_warmed()
	_check(not FileAccess.file_exists(build_file), "headless mark_warmed does not write build file")

	# Non-headless simulation with missing build file (drawing with Direct3D 12, the Windows default).
	ShaderRefresh.headless_override = 0
	ShaderRefresh.driver_override = "d3d12"
	var stamp := ShaderRefresh.build_stamp()
	_check(stamp.begins_with(str(Engine.get_version_info().get("string", ""))), "build_stamp starts with Godot version")
	_check(stamp.ends_with(" addons:none"), "build_stamp appends addons:none when no addon shaders")
	_check(ShaderRefresh.needs_compile(), "missing build-stamp.txt triggers needs_compile")

	# Legacy single-line file with matching stamp: treated as warmed=0, does not trigger restart.
	_write_text(build_file, stamp + "\n")
	DirAccess.make_dir_recursive_absolute(cache_shader)
	_check(not ShaderRefresh.restart_if_new_build(), "legacy matching single-line stamp does not restart")
	_check(ShaderRefresh.needs_compile(), "legacy single-line stamp (missing warmed=) triggers one warm-up")

	# mark_warmed writes two-line key=value format and satisfies needs_compile when cache exists.
	ShaderRefresh.mark_warmed()
	var written := FileAccess.get_file_as_string(build_file)
	_check(written == "stamp=%s\nwarmed=1\ndriver=d3d12\nengine=eng-A\nvariants=15,xr0\n" % stamp, "mark_warmed writes stamp=, warmed=1, driver=, engine= and variants= lines")
	_check(not ShaderRefresh.needs_compile(), "needs_compile is false when stamp matches, warmed=1, and shader_cache exists")

	# Each driver has its own pipeline cache: warmed on one, the other warms once (nothing deleted, no restart).
	ShaderRefresh.driver_override = "vulkan"
	_check(ShaderRefresh.needs_compile(), "switching renderer (warmed on d3d12, now vulkan) triggers one warm-up")
	_check(not ShaderRefresh.restart_if_new_build() and DirAccess.dir_exists_absolute(cache_shader),
		"switching renderer neither restarts nor deletes caches")
	ShaderRefresh.mark_warmed()
	_check(not ShaderRefresh.needs_compile(), "after the warm-up on vulkan it is warm")
	# A file written before 0.3.1 (no driver= line) was warmed on Vulkan.
	_write_text(build_file, "stamp=%s\nwarmed=1\n" % stamp)
	_check(not ShaderRefresh.needs_compile(), "a file with no driver= line counts as warmed on vulkan")
	ShaderRefresh.driver_override = "d3d12"
	_check(ShaderRefresh.needs_compile(), "and on d3d12 that old file triggers one warm-up")
	ShaderRefresh.mark_warmed()

	# Missing shader_cache directory still forces compile.
	SafeDelete.remove_tree_checked(cache_shader)
	_check(ShaderRefresh.needs_compile(), "missing shader_cache forces needs_compile even when warmed=1")
	DirAccess.make_dir_recursive_absolute(cache_shader)
	_check(not ShaderRefresh.needs_compile(), "restored shader_cache restores needs_compile=false")

	# Key=value with warmed=0 triggers compile.
	_write_text(build_file, "stamp=%s\nwarmed=0\n" % stamp)
	_check(ShaderRefresh.needs_compile(), "warmed=0 triggers needs_compile")

	# Key=value with different stamp triggers compile.
	_write_text(build_file, "stamp=old-stamp\nwarmed=1\n")
	_check(ShaderRefresh.needs_compile(), "mismatched stamp triggers needs_compile")

	# Flags: --shader-refresh=off, --warm-shaders=off, --settings-file=, --shader-refresh=force.
	_write_text(build_file, "stamp=%s\nwarmed=1\n" % stamp)
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-refresh=off"])
	_check(not ShaderRefresh.needs_compile(), "--shader-refresh=off disables needs_compile")
	_write_text(build_file, "stamp=%s\nwarmed=0\n" % stamp)
	ShaderRefresh.mark_warmed()
	_check(FileAccess.get_file_as_string(build_file).contains("warmed=0"), "--shader-refresh=off skips mark_warmed")

	_write_text(build_file, "stamp=%s\nwarmed=0\n" % stamp)
	ShaderRefresh.user_args_override = PackedStringArray(["--warm-shaders=off"])
	_check(not ShaderRefresh.needs_compile(), "--warm-shaders=off disables needs_compile")

	ShaderRefresh.user_args_override = PackedStringArray(["--settings-file=custom.cfg"])
	_check(not ShaderRefresh.needs_compile(), "--settings-file= disables needs_compile")
	ShaderRefresh.mark_warmed()
	_check(FileAccess.get_file_as_string(build_file).contains("warmed=0"), "--settings-file= skips mark_warmed")

	_write_text(build_file, "stamp=%s\nwarmed=1\n" % stamp)
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-refresh=force"])
	_check(ShaderRefresh.needs_compile(), "--shader-refresh=force forces needs_compile")

	# --shader-refresh=build vs smart stamp.
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-refresh=build"])
	var legacy_build_stamp := ShaderRefresh.build_stamp()
	var game_ver := str(ProjectSettings.get_setting("application/config/version", ""))
	_check(legacy_build_stamp.begins_with(game_ver + " "), "--shader-refresh=build restores game version prefix")
	_check(legacy_build_stamp != stamp, "--shader-refresh=build differs from smart shader-hash stamp")

	# Template baked hash vs fallback.
	ShaderRefresh.user_args_override = PackedStringArray()
	ShaderRefresh.template_override = 1
	var baked_file := base.path_join("state/shader_stamp.txt")
	_write_text(baked_file, "abc123baked\n")
	ShaderRefresh.baked_hash_file_override = baked_file
	var tpl_baked := ShaderRefresh.build_stamp()
	_check(tpl_baked.contains(" abc123baked "), "template build_stamp uses baked shader_stamp.txt hash")
	ShaderRefresh.baked_hash_file_override = base.path_join("state/missing_stamp.txt")
	var tpl_fallback := ShaderRefresh.build_stamp()
	_check(tpl_fallback != tpl_baked, "template build_stamp falls back when baked shader_stamp.txt is missing")


## A start that will compile with engine.cfg's worker-thread cap takes the cap out and starts again.
func _test_thread_cap(base: String) -> void:
	_reset_overrides()
	var dir := base.path_join("threads")
	var build_file := dir.path_join("build-stamp.txt")
	var cache := dir.path_join("caches/shader_cache")
	var engine_cfg := dir.path_join("engine.cfg")
	var captured := {"calls": 0, "args": PackedStringArray()}
	ShaderRefresh.build_file_override = build_file
	ShaderRefresh.cache_dirs_override = [cache]
	ShaderRefresh.addon_roots_override = []
	ShaderRefresh.headless_override = 0
	ShaderRefresh.driver_override = "d3d12"
	ShaderRefresh.engine_overrides_override = engine_cfg
	ShaderRefresh.restart_runner_override = func(_exe: String, args: PackedStringArray) -> bool:
		captured["calls"] = int(captured["calls"]) + 1
		captured["args"] = args
		return true
	ShaderRefresh.user_args_override = PackedStringArray()
	_write_text(cache.path_join("a.bin"), "1")
	var capped := func() -> void:
		var cfg := ConfigFile.new()
		cfg.set_value("rendering", "rendering_device/driver.windows", "d3d12")
		cfg.set_value("threading", "worker_pool/max_threads", 2)
		cfg.save(engine_cfg)
	var has_cap := func() -> bool:
		var cfg := ConfigFile.new()
		return cfg.load(engine_cfg) == OK and cfg.has_section_key("threading", "worker_pool/max_threads")
	var warm := "stamp=%s\nwarmed=1\ndriver=d3d12\nengine=eng-A\nvariants=15,xr0\n" % ShaderRefresh.build_stamp()

	# Warm: nothing to compile, the cap stays.
	capped.call()
	_write_text(build_file, warm)
	ShaderRefresh.running_threads_override = 2
	_check(not ShaderRefresh.restart_if_new_build() and has_cap.call(), "a warm start keeps the thread cap")

	# An update (new shaders, caches kept).
	_write_text(build_file, warm.replace("stamp=", "stamp=old "))
	_check(ShaderRefresh.restart_if_new_build() and int(captured["calls"]) == 1, "an update starts again")
	_check(not has_cap.call(), "with the cap out of engine.cfg")
	var kept := ConfigFile.new()
	kept.load(engine_cfg)
	_check(str(kept.get_value("rendering", "rendering_device/driver.windows", "")) == "d3d12", "the other overrides stay")
	var sent: PackedStringArray = captured["args"]
	_check(sent.has("--shader-refresh-restarted") and sent.has("--warm-threads-restore=2"), "marked against a loop, and told the cap")
	_check(DirAccess.dir_exists_absolute(cache), "and the caches stay")

	# The new process: the cap is back before anything can go wrong, beside a player's own values.
	kept.set_value("physics", "common/physics_ticks_per_second", 77)
	kept.save(engine_cfg)
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-refresh-restarted", "--warm-threads-restore=2"])
	ShaderRefresh.running_threads_override = -1
	_check(not ShaderRefresh.restart_if_new_build() and has_cap.call(), "the new process writes the cap back")
	kept = ConfigFile.new()
	kept.load(engine_cfg)
	_check(int(kept.get_value("threading", "worker_pool/max_threads", 0)) == 2
		and int(kept.get_value("physics", "common/physics_ticks_per_second", 0)) == 77, "a player's own values stay")
	ShaderRefresh.user_args_override = PackedStringArray()
	ShaderRefresh.running_threads_override = 2

	# A restart that can't be started: the cap goes back at once.
	_write_text(build_file, warm.replace("stamp=", "stamp=old "))
	var working: Callable = ShaderRefresh.restart_runner_override
	ShaderRefresh.restart_runner_override = func(_exe: String, _args: PackedStringArray) -> bool: return false
	_check(not ShaderRefresh.restart_if_new_build() and has_cap.call(), "no new process: the cap stays")
	ShaderRefresh.restart_runner_override = working

	# engine.cfg that can't be written: no restart, the start goes on.
	capped.call()
	_write_text(build_file, warm.replace("stamp=", "stamp=old "))
	if OS.get_name() == "Windows":
		FileAccess.set_read_only_attribute(engine_cfg, true)
		var calls := int(captured["calls"])
		_check(not ShaderRefresh.restart_if_new_build() and int(captured["calls"]) == calls and has_cap.call(),
			"a read-only engine.cfg: no restart, the cap stays")
		FileAccess.set_read_only_attribute(engine_cfg, false)
	else:
		print("NOT RUN: a read-only engine.cfg (elsewhere than on Windows such a file is replaced all the same)")

	# Another renderer, same stamp.
	capped.call()
	_write_text(build_file, warm.replace("driver=d3d12", "driver=vulkan"))
	_check(ShaderRefresh.restart_if_new_build() and not has_cap.call(), "a renderer change lifts the cap too")

	# The switch, a run that already has every thread, and the restarted process.
	capped.call()
	_write_text(build_file, warm.replace("driver=d3d12", "driver=vulkan"))
	ShaderRefresh.user_args_override = PackedStringArray(["--warm-threads=capped"])
	_check(not ShaderRefresh.restart_if_new_build() and has_cap.call(), "--warm-threads=capped keeps it")
	ShaderRefresh.user_args_override = PackedStringArray()
	ShaderRefresh.running_threads_override = -1
	_check(not ShaderRefresh.restart_if_new_build(), "no restart without a cap running")
	ShaderRefresh.running_threads_override = 2
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-refresh-restarted"])
	_check(not ShaderRefresh.restart_if_new_build(), "the restarted process doesn't start again")

	# engine.cfg that can't be read: the start goes on.
	ShaderRefresh.user_args_override = PackedStringArray()
	ShaderRefresh.engine_overrides_override = dir.path_join("missing.cfg")
	var before := int(captured["calls"])
	_check(not ShaderRefresh.restart_if_new_build() and int(captured["calls"]) == before, "no engine.cfg: no restart")


## What the restart hands on besides the thread cap.
func _test_handover(base: String) -> void:
	_reset_overrides()
	var dir := base.path_join("handover")
	var captured := {"args": PackedStringArray()}
	ShaderRefresh.build_file_override = dir.path_join("build-stamp.txt")
	ShaderRefresh.driver_override = "vulkan"
	ShaderRefresh.restart_runner_override = func(_exe: String, args: PackedStringArray) -> bool:
		captured["args"] = args
		return true
	var user := PackedStringArray(["--saves-dir=D:\\My saves\\", "--models-dir=D:\\m\\\\", "--menu-launch=C:/My wörld.zip", "--vr"])
	ShaderRefresh.user_args_override = user
	ShaderRefresh.vr_override = 1
	ShaderRefresh._start_again([])
	var sent: PackedStringArray = captured["args"]
	var at := sent.find("--xr-mode")
	_check(at >= 0 and at < sent.find("--") and sent[at + 1] == "on", "VR stays on in the restart")
	_check(sent.find("--rendering-driver") >= 0 and sent[sent.find("--rendering-driver") + 1] == "vulkan", "and the driver")
	ShaderRefresh.vr_override = 0
	ShaderRefresh._start_again([])
	sent = captured["args"]
	_check(not sent.has("--xr-mode"), "without VR nothing is added")

	# As a program gets them: Windows takes a backslash before the closing quote for part of the text.
	if OS.get_name() == "Windows":
		var out: Array = []
		var line := PackedStringArray(["-NoProfile", "-NonInteractive", "-File", ProjectSettings.globalize_path("user://").path_join("handover-args.ps1")])
		_write_text(line[3], "[Console]::OutputEncoding = [Text.Encoding]::UTF8\r\n$args | ForEach-Object { \"<$_>\" }\r\n")
		line.append_array(sent.slice(sent.find("--") + 1))
		OS.execute("powershell.exe", line, out)
		DirAccess.remove_absolute(line[3])
		var got := str(out[0]).replace("\r", "").strip_edges().split("\n")
		_check(got.size() == user.size() + 1 and got[0] == "<%s>" % user[0] and got[1] == "<%s>" % user[1]
			and got[user.size()] == "<--shader-refresh-restarted>", "folders that end with a backslash swallow nothing: %s" % [got])

	# launch.json names the new process at once.
	var file := dir.path_join("launch.json")
	ShaderRefresh.launch_file_override = file
	var pid_of := func(exe: String) -> int:
		_write_text(file, JSON.stringify({"exe": exe, "args": [], "dir": "x", "pid": 11}))
		ShaderRefresh._name_successor(4242)
		var info: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(file))
		return int(info["pid"]) if str(info["exe"]) == exe and str(info["dir"]) == "x" else -1
	_check(int(pid_of.call(OS.get_executable_path())) == 4242, "launch.json names the restarted process")
	_check(int(pid_of.call("C:/other/Zenith.exe")) == 11, "but another program's stays")
	DirAccess.remove_absolute(file)
	ShaderRefresh._name_successor(4242)
	_check(not FileAccess.file_exists(file), "and none is made")


## The records of the warm-up when Zenith is closed (or the disk is full) while one is written: the old one stays whole.
## A record cut off by an older Zenith is never taken for a finished warm-up it doesn't name, and is made again.
func _test_records_whole(base: String) -> void:
	_reset_overrides()
	var dir := base.path_join("records")
	var build := dir.path_join("shader-build.txt")
	var hashes := dir.path_join("shader-hashes.json")
	ShaderRefresh._write_build_file(build, "aaa", 1, "d3d12", "eng-A", "15,xr0")
	ShaderRefresh._write_hashes_file(hashes, {"res://a.gdshader": "1"}, "d3d12", "eng-A", "15,xr0")
	var build_was := FileAccess.get_file_as_string(build)
	var hashes_was := FileAccess.get_file_as_string(hashes)
	_check(build_was == "stamp=aaa\nwarmed=1\ndriver=d3d12\nengine=eng-A\nvariants=15,xr0\n" and hashes_was.contains("a.gdshader"), "records: written")
	for arrives: int in [0, 5, 20]:
		SafeFile.arrives_for_test = arrives
		ShaderRefresh._write_build_file(build, "bbb", 0, "", "eng-B")
		ShaderRefresh._write_hashes_file(hashes, {"res://b.gdshader": "2"}, "d3d12", "eng-B", "15,xr0")
		SafeFile.arrives_for_test = -1
		_check(FileAccess.get_file_as_string(build) == build_was and FileAccess.get_file_as_string(hashes) == hashes_was,
			"records: only %d bytes written leaves the old ones whole" % arrives)
	# An interrupted first start's record (warmed=0), cut anywhere: the next start compiles everything.
	ShaderRefresh.build_file_override = build
	ShaderRefresh.headless_override = 0
	ShaderRefresh.user_args_override = PackedStringArray()
	ShaderRefresh.driver_override = "d3d12"
	var stamp := ShaderRefresh.build_stamp()
	var whole := "stamp=%s\nwarmed=0\nengine=eng-A\n" % stamp
	var wrong := 0
	for n in whole.length() + 1:
		_write_text(build, whole.left(n))
		if not ShaderRefresh.needs_compile():
			wrong += 1
	_check(wrong == 0, "records: an unfinished warm-up's record cut anywhere asks for the warm-up (%d don't)" % wrong)
	# The hashes, cut anywhere: none taken, so every shader compiles.
	wrong = 0
	for n in hashes_was.length():
		_write_text(hashes, hashes_was.left(n))
		if not ShaderRefresh._read_hashes_file(hashes).is_empty():
			wrong += 1
	_check(wrong == 0, "records: hashes cut anywhere are ignored (%d taken)" % wrong)
	ShaderRefresh._write_hashes_file(hashes, {"res://b.gdshader": "2"}, "d3d12", "eng-A", "15,xr0")
	_check(ShaderRefresh._read_hashes_file(hashes).has("shaders"), "records: and made again")
	_reset_overrides()


func _test_restart_and_locking(base: String) -> void:
	_reset_overrides()
	var build_file := base.path_join("restart/build-stamp.txt")
	var cache_shader := base.path_join("restart/caches/shader_cache")
	var cache_vk := base.path_join("restart/caches/vulkan")
	ShaderRefresh.build_file_override = build_file
	ShaderRefresh.cache_dirs_override = [cache_shader, cache_vk]
	ShaderRefresh.addon_roots_override = []
	ShaderRefresh.headless_override = 0

	var captured := {"calls": 0, "args": PackedStringArray()}
	var runner := func(_exe: String, args: PackedStringArray) -> bool:
		captured["calls"] = int(captured["calls"]) + 1
		captured["args"] = args
		return true
	ShaderRefresh.restart_runner_override = runner

	# 1. No caches on disk: writes warmed=0 stamp and returns false without spawning.
	ShaderRefresh.user_args_override = PackedStringArray()
	_check(not ShaderRefresh.restart_if_new_build(), "empty caches returns false without restart")
	_check(ShaderRefresh.child_pid == 0, "child_pid remains 0 when empty caches skips restart")
	_check(int(captured["calls"]) == 0, "empty caches does not spawn child")
	var stamp := ShaderRefresh.build_stamp()
	_check(FileAccess.get_file_as_string(build_file) == "stamp=%s\nwarmed=0\nengine=eng-A\n" % stamp,
		"empty caches records stamp=, warmed=0 and engine=")

	# 2. Force flag with caches present: deletes caches, updates stamp to warmed=0, strips --shader-refresh=force, keeps --shader-refresh=build if present.
	_write_text(cache_shader.path_join("a.bin"), "1")
	_write_text(cache_vk.path_join("b.bin"), "2")
	_write_text(build_file, "stamp=%s\nwarmed=1\n" % stamp)
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-refresh=force", "--foo=bar"])
	ShaderRefresh.driver_override = "vulkan"
	_check(ShaderRefresh.restart_if_new_build(), "force refresh with existing caches triggers restart")
	_check(int(captured["calls"]) == 1, "spawned once")
	_check(not DirAccess.dir_exists_absolute(cache_shader) and not DirAccess.dir_exists_absolute(cache_vk),
		"restart_if_new_build removed cache directories")
	_check(FileAccess.get_file_as_string(build_file) == "stamp=%s\nwarmed=0\nengine=eng-A\n" % stamp,
		"successful cache deletion updates build-stamp to warmed=0")
	var child_args: PackedStringArray = captured["args"]
	_check(not child_args.has("--shader-refresh=force") and child_args.has("--shader-refresh-restarted") and child_args.has("--foo=bar"),
		"child args strip --shader-refresh=force and append --shader-refresh-restarted")
	var driver_at := child_args.find("--rendering-driver")
	_check(driver_at >= 0 and driver_at + 1 < child_args.size() and child_args[driver_at + 1] == "vulkan"
		and driver_at < child_args.find("--"),
		"the restart starts on the driver this run draws with (--rendering-driver vulkan kept, before --)")

	# 3. --shader-refresh-restarted prevents loop.
	_write_text(cache_shader.path_join("a.bin"), "1")
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-refresh-restarted"])
	_check(not ShaderRefresh.restart_if_new_build(), "--shader-refresh-restarted suppresses second restart")
	_check(ShaderRefresh.child_pid == 0, "child_pid stays 0 when restart is suppressed")
	_check(DirAccess.dir_exists_absolute(cache_shader), "suppressed restart leaves caches intact")

	# Hidden wait helper exists and is wired in both boot.gd and main.gd.
	var refresh_script := ShaderRefresh as Script
	var has_wait := false
	for m in refresh_script.get_script_method_list():
		if str(m.get("name", "")) == "wait_for_child":
			has_wait = true
	_check(has_wait, "ShaderRefresh defines wait_for_child")
	var boot_src := FileAccess.get_file_as_string("res://scripts/menu/boot.gd")
	var main_src := FileAccess.get_file_as_string("res://scripts/main.gd")
	_check(boot_src.contains("ShaderRefresh.wait_for_child(self)"), "boot.gd calls ShaderRefresh.wait_for_child(self)")
	_check(main_src.contains("ShaderRefresh.wait_for_child(self)"), "main.gd calls ShaderRefresh.wait_for_child(self)")

	# 4. --shader-refresh=build is preserved across restart (not stripped like =force).
	_write_text(build_file, "old-legacy-stamp\n")
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-refresh=build", "--shader-refresh=force"])
	_check(ShaderRefresh.restart_if_new_build(), "new build with --shader-refresh=build restarts")
	var build_child_args: PackedStringArray = captured["args"]
	_check(build_child_args.has("--shader-refresh=build") and not build_child_args.has("--shader-refresh=force") and build_child_args.has("--shader-refresh-restarted"),
		"--shader-refresh=build is preserved in child args while =force is stripped")

	# 5. Locked cache dir on Windows: keeps old stamp and still passes --shader-refresh-restarted.
	if OS.get_name() == "Windows":
		_write_text(build_file, "stamp=old-stamp\nwarmed=1\n")
		var lock_file := cache_shader.path_join("locked.dat")
		_write_text(lock_file, "locked")
		var handle := FileAccess.open(lock_file, FileAccess.READ_WRITE)
		ShaderRefresh.user_args_override = PackedStringArray()
		_check(ShaderRefresh.restart_if_new_build(), "locked cache still restarts with --shader-refresh-restarted")
		_check(FileAccess.get_file_as_string(build_file) == "stamp=old-stamp\nwarmed=1\n",
			"locked cache deletion keeps old stamp so next launch retries")
		var locked_args: PackedStringArray = captured["args"]
		_check(locked_args.has("--shader-refresh-restarted"), "locked restart appends --shader-refresh-restarted")
		_check(locked_args.has("--shader-refresh-clean-failed"), "locked restart appends --shader-refresh-clean-failed")
		ShaderRefresh.user_args_override = locked_args
		ShaderRefresh.mark_warmed()
		_check(FileAccess.get_file_as_string(build_file) == "stamp=old-stamp\nwarmed=1\n",
			"mark_warmed keeps old stamp when --shader-refresh-clean-failed is set")
		handle = null


## v032-shader-refresh: new shaders keep the caches (warm-up in this start), only a new engine or caches over
## the cap delete them and start again; --shader-refresh=clean is the old way.
func _test_smart_refresh(base: String) -> void:
	_reset_overrides()
	var build_file := base.path_join("smart/build-stamp.txt")
	var cache_shader := base.path_join("smart/caches/shader_cache")
	var cache_vk := base.path_join("smart/caches/vulkan")
	var addon_root := base.path_join("smart/addons")
	ShaderRefresh.build_file_override = build_file
	ShaderRefresh.cache_dirs_override = [cache_shader, cache_vk]
	ShaderRefresh.addon_roots_override = []
	ShaderRefresh.headless_override = 0
	ShaderRefresh.driver_override = "d3d12"
	ShaderRefresh.user_args_override = PackedStringArray()
	var calls := {"n": 0, "args": PackedStringArray()}
	var runner := func(_exe: String, args: PackedStringArray) -> bool:
		calls["n"] = int(calls["n"]) + 1
		calls["args"] = args
		return true
	ShaderRefresh.restart_runner_override = runner
	var cache_file := cache_shader.path_join("terrain/abc/def.d3d12.cache")
	var fill := func() -> void:
		_write_text(cache_file, "0123456789".repeat(10))
		_write_text(cache_vk.path_join("pipelines.cache"), "pipelines")

	# 1. Fresh profile: Godot already made user://shader_cache; no stamp file -> record it, no delete, no restart.
	fill.call()
	var stamp := ShaderRefresh.build_stamp()
	_check(not ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 0, "fresh profile: no restart")
	_check(FileAccess.file_exists(cache_file), "fresh profile: caches kept")
	_check(FileAccess.get_file_as_string(build_file) == "stamp=%s\nwarmed=0\nengine=eng-A\n" % stamp,
		"fresh profile: stamp, warmed=0 and engine recorded")
	_check(ShaderRefresh.needs_compile(), "fresh profile: the warm-up runs in this start")
	ShaderRefresh.mark_warmed()
	_check(not ShaderRefresh.needs_compile() and not ShaderRefresh.restart_if_new_build(), "after the warm-up: warm, no restart")

	# 2. Shader-only change (a new stamp, same engine) -> no delete, no restart, warmed=0.
	_write_text(build_file, "stamp=older-shaders\nwarmed=1\ndriver=d3d12\nengine=eng-A\n")
	_check(not ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 0, "shader-only change: no restart")
	_check(FileAccess.file_exists(cache_file) and FileAccess.file_exists(cache_vk.path_join("pipelines.cache")),
		"shader-only change: caches kept")
	var info: Dictionary = ShaderRefresh._read_build_file(build_file)
	_check(str(info["stamp"]) == stamp and int(info["warmed"]) == 0 and str(info["engine"]) == "eng-A",
		"shader-only change: new stamp with warmed=0")
	_check(ShaderRefresh.needs_compile(), "shader-only change: staged warm-up runs in this start")
	ShaderRefresh.mark_warmed()

	# 3. An add-on's shaders switched on, then updated -> new stamps, still no delete or restart.
	_write_text(addon_root.path_join("weather/addon.json"), "{}")
	_write_text(addon_root.path_join("weather/rain.gdshader"), "shader_type spatial;\n")
	ShaderRefresh.addon_roots_override = [addon_root.path_join("weather")]
	var with_addon := ShaderRefresh.build_stamp()
	_check(with_addon != stamp and not with_addon.ends_with("addons:none"), "add-on shaders change the stamp")
	_check(not ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 0 and FileAccess.file_exists(cache_file),
		"add-on shaders switched on: no restart, caches kept")
	_check(ShaderRefresh.needs_compile(), "add-on shaders switched on: warm-up runs")
	ShaderRefresh.mark_warmed()
	_write_text(addon_root.path_join("weather/rain.gdshader"), "shader_type spatial;\n// v2\n")
	_check(ShaderRefresh.build_stamp() != with_addon, "an updated add-on shader changes the stamp")
	_check(not ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 0 and FileAccess.file_exists(cache_file),
		"add-on shader updated: no restart, caches kept")
	ShaderRefresh.addon_roots_override = []
	stamp = ShaderRefresh.build_stamp()
	ShaderRefresh.mark_warmed()

	# 4. Engine changed (official -> our template, or a template rebuild), same shaders -> delete and restart.
	ShaderRefresh.engine_override = "eng-B"
	_check(ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 1, "new engine, same stamp: restart")
	_check(not DirAccess.dir_exists_absolute(cache_shader) and not DirAccess.dir_exists_absolute(cache_vk),
		"new engine: caches deleted")
	_check(FileAccess.get_file_as_string(build_file) == "stamp=%s\nwarmed=0\nengine=eng-B\n" % stamp,
		"new engine: the new engine recorded with warmed=0")
	var child_args: PackedStringArray = calls["args"]
	_check(child_args.has("--shader-refresh-restarted"), "new engine: the restart is told it is one")
	# ...and with a new stamp too.
	fill.call()
	_write_text(build_file, "stamp=older\nwarmed=1\nengine=eng-A\n")
	_check(ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 2, "new engine and new shaders: restart")
	# The real engine id names the version, commit and exe.
	ShaderRefresh.engine_override = ""
	var real_id := ShaderRefresh.engine_id()
	_check(real_id.begins_with(str(Engine.get_version_info().get("string", "")).replace(" ", "_")) and real_id.contains("exe:")
		and not real_id.contains(" "), "engine_id has version, exe size/time and no spaces (%s)" % real_id)
	ShaderRefresh.engine_override = "eng-B"

	# 5. Cache over the cap: a new stamp deletes and restarts; under it keeps them.
	fill.call()
	var size := ShaderRefresh.caches_size()
	_check(size == 100 + "pipelines".length(), "caches_size sums the cache files (%d)" % size)
	ShaderRefresh.cache_cap_override = size
	_write_text(build_file, "stamp=older\nwarmed=1\nengine=eng-B\n")
	_check(not ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 2, "at the cap: no restart")
	ShaderRefresh.cache_cap_override = size - 1
	_check(not ShaderRefresh.restart_if_new_build(), "over the cap, same stamp: nothing (checked on new stamps only)")
	_write_text(build_file, "stamp=older\nwarmed=1\nengine=eng-B\n")
	_check(ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 3 and not DirAccess.dir_exists_absolute(cache_shader),
		"over the cap with a new stamp: caches deleted, restart")
	ShaderRefresh.cache_cap_override = -1

	# 6. A file from before engine= (0.3.1): matching stamp just gains the line, a new one wipes once.
	fill.call()
	_write_text(build_file, "stamp=%s\nwarmed=1\ndriver=d3d12\n" % stamp)
	_check(not ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 3, "old file, same stamp: no restart")
	_check(FileAccess.get_file_as_string(build_file) == "stamp=%s\nwarmed=1\ndriver=d3d12\nengine=eng-B\n" % stamp,
		"old file, same stamp: engine= added, warmed and driver kept")
	_write_text(build_file, "stamp=older\nwarmed=1\n")
	_check(ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 4, "old file, new stamp: deleted and restarted once")

	# 7. --shader-refresh=clean: the old way (fresh profile and any new stamp delete and restart).
	fill.call()
	DirAccess.remove_absolute(build_file)
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-refresh=clean"])
	_check(ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 5, "clean: fresh profile with caches restarts")
	var clean_args: PackedStringArray = calls["args"]
	_check(clean_args.has("--shader-refresh=clean"), "clean: kept on the restart")
	fill.call()
	_write_text(build_file, "stamp=older\nwarmed=1\nengine=eng-B\n")
	_check(ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 6, "clean: shader-only change restarts")
	_check(not DirAccess.dir_exists_absolute(cache_shader), "clean: caches deleted")
	_check(not ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 6, "clean: same stamp, no restart")


func _test_smart_edges(base: String) -> void:
	_reset_overrides()
	var build_file := base.path_join("edges/build-stamp.txt")
	var cache_shader := base.path_join("edges/caches/shader_cache")
	var cache_vk := base.path_join("edges/caches/vulkan")
	ShaderRefresh.build_file_override = build_file
	ShaderRefresh.cache_dirs_override = [cache_shader, cache_vk]
	ShaderRefresh.addon_roots_override = []
	ShaderRefresh.headless_override = 0
	ShaderRefresh.driver_override = "d3d12"
	ShaderRefresh.user_args_override = PackedStringArray()
	var calls := {"n": 0, "args": PackedStringArray()}
	var runner := func(_exe: String, args: PackedStringArray) -> bool:
		calls["n"] = int(calls["n"]) + 1
		calls["args"] = args
		return true
	ShaderRefresh.restart_runner_override = runner
	var cache_file := cache_shader.path_join("a/b.cache")
	var fill := func() -> void:
		_write_text(cache_file, "0123456789")
		_write_text(cache_vk.path_join("p.cache"), "pp")
	var stamp := ShaderRefresh.build_stamp()

	# Boot flow on a fresh profile (boot.gd: restart_if_new_build, then needs_compile): no restart, cold compile.
	fill.call()
	_check(not ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 0 and ShaderRefresh.needs_compile(),
		"boot flow, fresh profile: no restart, needs_compile true")
	_check(FileAccess.file_exists(cache_file), "boot flow, fresh profile: engine's cache kept")

	# force wipes even with the same engine and stamp, and is not passed on to the restart.
	_write_text(build_file, "stamp=%s\nwarmed=1\ndriver=d3d12\nengine=eng-A\n" % stamp)
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-refresh=force"])
	_check(ShaderRefresh.restart_if_new_build() and int(calls["n"]) == 1 and not DirAccess.dir_exists_absolute(cache_shader),
		"force: same engine and stamp still deletes and restarts")
	var fargs: PackedStringArray = calls["args"]
	_check(fargs.has("--shader-refresh-restarted") and not fargs.has("--shader-refresh=force"), "force: restarted flag, force dropped")
	_check(ShaderRefresh.needs_compile(), "force: needs_compile true")

	# The restarted process never restarts again.
	fill.call()
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-refresh-restarted"])
	_write_text(build_file, "stamp=older\nwarmed=1\nengine=eng-Z\n")
	_check(not ShaderRefresh.restart_if_new_build() and FileAccess.file_exists(cache_file), "restarted flag: no second restart, nothing deleted")

	# --shader-refresh=off does nothing even with a new engine.
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-refresh=off"])
	_check(not ShaderRefresh.restart_if_new_build() and FileAccess.file_exists(cache_file) and not ShaderRefresh.needs_compile(),
		"off: nothing deleted, no compile")
	ShaderRefresh.user_args_override = PackedStringArray()

	# Driver switch with the same stamp and engine: warms once, deletes nothing.
	_write_text(build_file, "stamp=%s\nwarmed=1\ndriver=vulkan\nengine=eng-A\n" % stamp)
	_check(not ShaderRefresh.restart_if_new_build() and FileAccess.file_exists(cache_file), "driver switch: no wipe, no restart")
	_check(ShaderRefresh.needs_compile(), "driver switch: warm-up runs once")
	ShaderRefresh.mark_warmed()
	_check(not ShaderRefresh.needs_compile(), "driver switch: warm after mark_warmed")

	# A locked cache on a new engine: old stamp kept (retry next start), clean-failed passed on.
	var n0 := int(calls["n"])
	_write_text(build_file, "stamp=%s\nwarmed=1\ndriver=d3d12\nengine=eng-OLD\n" % stamp)
	ShaderRefresh.engine_override = "eng-A"
	var f := FileAccess.open(cache_file, FileAccess.READ)  # open handle: Windows can't delete it
	var locked := OS.get_name() == "Windows" and f != null
	var restarted := ShaderRefresh.restart_if_new_build()
	if locked:
		var cargs: PackedStringArray = calls["args"]
		_check(restarted and int(calls["n"]) == n0 + 1 and cargs.has("--shader-refresh-clean-failed"),
			"locked cache: restart carries --shader-refresh-clean-failed")
		_check(str(ShaderRefresh._read_build_file(build_file).get("engine", "")) == "eng-OLD", "locked cache: old stamp file kept for a retry")
	if f != null:
		f.close()

	# Cap boundary: exactly at the cap keeps, a byte over wipes.
	ShaderRefresh.user_args_override = PackedStringArray()
	fill.call()
	var size := ShaderRefresh.caches_size()
	var m := int(calls["n"])
	ShaderRefresh.cache_cap_override = size
	_write_text(build_file, "stamp=older\nwarmed=1\nengine=eng-A\n")
	_check(not ShaderRefresh.restart_if_new_build() and int(calls["n"]) == m, "cap boundary: size == cap keeps")
	ShaderRefresh.cache_cap_override = size - 1
	_write_text(build_file, "stamp=older\nwarmed=1\nengine=eng-A\n")
	_check(ShaderRefresh.restart_if_new_build() and int(calls["n"]) == m + 1, "cap boundary: size == cap + 1 wipes")
	ShaderRefresh.cache_cap_override = -1

	# A cache dir that is a junction/link: caches_size doesn't follow it; a wipe removes the link, not the target.
	var target := base.path_join("edges/target")
	_write_text(target.path_join("big.cache"), "x".repeat(5000))
	var link_dir := base.path_join("edges/linked/shader_cache")
	if _make_link(link_dir, target):
		ShaderRefresh.cache_dirs_override = [link_dir]
		_check(ShaderRefresh.caches_size() == 0, "link cache dir: not followed by caches_size")
		_write_text(build_file, "stamp=%s\nwarmed=1\nengine=eng-OLD\n" % stamp)
		_check(ShaderRefresh.restart_if_new_build(), "link cache dir: new engine restarts")
		_check(not SafeDelete.is_link(link_dir) and FileAccess.file_exists(target.path_join("big.cache")),
			"link cache dir: link removed, target kept")
	else:
		print("skip link tests: couldn't make a link")
	ShaderRefresh.cache_dirs_override = [cache_shader, cache_vk]

	# engine_id is stable across calls and holds no path.
	ShaderRefresh.engine_override = ""
	var a := ShaderRefresh.engine_id()
	_check(a == ShaderRefresh.engine_id() and not a.contains("/") and not a.contains("\\") and not a.contains(":\\"),
		"engine_id stable and path-free (%s)" % a)


## The shader versions compiled are part of what makes the warm-up count (review item: --shader-variants=all).
func _test_shader_variants(base: String) -> void:
	_reset_overrides()
	var build_file := base.path_join("variants/build-stamp.txt")
	var cache_shader := base.path_join("variants/caches/shader_cache")
	ShaderRefresh.build_file_override = build_file
	ShaderRefresh.cache_dirs_override = [cache_shader]
	ShaderRefresh.addon_roots_override = []
	ShaderRefresh.headless_override = 0
	ShaderRefresh.user_args_override = PackedStringArray()
	ShaderRefresh.driver_override = "d3d12"
	DirAccess.make_dir_recursive_absolute(cache_shader)

	# variants_id() reads project.godot (after engine.cfg) when not overridden: Zenith's own set.
	ShaderRefresh.variants_override = ""
	var real_id := ShaderRefresh.variants_id()
	var want_off := int(ProjectSettings.get_setting("rendering/shader_compiler/disabled_scene_variants", 0))
	var want_xr := 1 if bool(ProjectSettings.get_setting("xr/shaders/enabled", false)) else 0
	_check(real_id == "%d,xr%d" % [want_off, want_xr], "variants_id reads ProjectSettings (%s)" % real_id)

	# Pure comparison.
	_check(not ShaderRefresh.variants_need_warm("15,xr0", "15,xr0"), "same versions need no warm-up")
	_check(ShaderRefresh.variants_need_warm("15,xr0", "0,xr1"), "Zenith's -> stock (--shader-variants=all) needs a warm-up")
	_check(ShaderRefresh.variants_need_warm("15,xr0", "0,xr0"), "lightmap/GI versions back on needs a warm-up")
	_check(ShaderRefresh.variants_need_warm("15,xr0", "15,xr1"), "VR versions on (--xr-mode on) needs a warm-up")
	_check(ShaderRefresh.variants_need_warm("15,xr0", "7,xr0"), "one more kind of version on needs a warm-up")
	_check(not ShaderRefresh.variants_need_warm("0,xr1", "15,xr0"), "stock -> Zenith's (fewer versions, all warmed) needs nothing")
	_check(not ShaderRefresh.variants_need_warm("7,xr0", "15,xr0"), "fewer versions than warmed needs nothing")
	_check(not ShaderRefresh.variants_need_warm("", "0,xr1"), "a file from before variants= counts as all versions warmed")
	_check(not ShaderRefresh.variants_need_warm("garbage", "0,xr1"), "an unreadable variants= counts as all versions warmed")

	# Through the stamp file: warmed on Zenith's set, then a start with stock versions.
	ShaderRefresh.variants_override = "15,xr0"
	var stamp := ShaderRefresh.build_stamp()
	_write_text(build_file, "stamp=%s\nwarmed=1\ndriver=d3d12\nengine=eng-A\n" % stamp)
	_check(not ShaderRefresh.needs_compile(), "an old file without variants= stays warm")
	ShaderRefresh.mark_warmed()
	_check(FileAccess.get_file_as_string(build_file).contains("\nvariants=15,xr0\n"), "mark_warmed records variants=15,xr0")
	_check(not ShaderRefresh.needs_compile(), "warm on Zenith's set")
	ShaderRefresh.variants_override = "0,xr1"
	_check(ShaderRefresh.needs_compile(), "a start with stock versions after a Zenith warm-up shows the loading screen")
	var before := FileAccess.get_file_as_string(build_file)
	_check(not ShaderRefresh.restart_if_new_build(), "a versions change doesn't restart")
	_check(DirAccess.dir_exists_absolute(cache_shader), "a versions change deletes no cache")
	_check(FileAccess.get_file_as_string(build_file) == before, "a versions change leaves the stamp file to mark_warmed")
	ShaderRefresh.mark_warmed()
	_check(FileAccess.get_file_as_string(build_file).contains("\nvariants=0,xr1\n"), "mark_warmed records the stock set")
	_check(not ShaderRefresh.needs_compile(), "after the warm-up on the stock set it is warm")
	ShaderRefresh.variants_override = "15,xr0"
	_check(not ShaderRefresh.needs_compile(), "back to Zenith's set after a stock warm-up: no warm-up")
	ShaderRefresh.mark_warmed()
	ShaderRefresh.variants_override = "0,xr1"
	_check(ShaderRefresh.needs_compile(), "and stock again after that Zenith warm-up warms again")

	# The engine= backfill on an old file keeps its variants= line.
	ShaderRefresh.variants_override = "15,xr0"
	_write_text(build_file, "stamp=%s\nwarmed=1\ndriver=d3d12\nvariants=0,xr1\n" % stamp)
	_check(not ShaderRefresh.restart_if_new_build(), "engine= backfill doesn't restart")
	_check(FileAccess.get_file_as_string(build_file) == "stamp=%s\nwarmed=1\ndriver=d3d12\nengine=eng-A\nvariants=0,xr1\n" % stamp,
		"engine= backfill keeps the variants= line")
	_reset_overrides()


func _test_addon_shader_hash_and_dirs(base: String) -> void:
	_reset_overrides()
	var addons_a := base.path_join("addons_a")
	var addons_b := base.path_join("addons_b")
	DirAccess.make_dir_recursive_absolute(addons_a)
	DirAccess.make_dir_recursive_absolute(addons_b)

	ShaderRefresh.addon_roots_override = [addons_a, addons_b]
	_check(ShaderRefresh.addon_shader_hash() == "none", "empty addon roots yield 'none'")
	_check(ShaderRefresh.addon_shader_dirs().is_empty(), "empty addon roots yield empty addon_shader_dirs")

	var inc_only := addons_a.path_join("inc_only")
	_write_text(inc_only.path_join("common.gdshaderinc"), "// inc\n")
	_write_text(addons_a.path_join("scripts_only/entry.gd"), "extends Node\n")
	var hash_inc := ShaderRefresh.addon_shader_hash()
	_check(hash_inc != "none" and hash_inc.length() == 32, "addon .gdshaderinc produces 32-char MD5 hex")
	_check(ShaderRefresh.addon_shader_dirs().is_empty(), "addon_shader_dirs excludes folders with only .gdshaderinc/.gd")

	var shader_dir_z := addons_b.path_join("z_addon/shaders")
	var shader_dir_a := addons_a.path_join("a_addon/shaders")
	_write_text(shader_dir_z.path_join("z.gdshader"), "shader_type spatial;\n")
	_write_text(shader_dir_a.path_join("a.gdshader"), "shader_type canvas_item;\n")
	_write_text(shader_dir_a.path_join("b.gdshader"), "shader_type spatial;\n")
	var h1 := ShaderRefresh.addon_shader_hash()
	var h2 := ShaderRefresh.addon_shader_hash()
	_check(h1 == h2 and h1 != hash_inc, "addon_shader_hash is deterministic and changes when .gdshader added")

	_write_text(inc_only.path_join("common.gdshaderinc"), "// inc v2\n")
	var h3 := ShaderRefresh.addon_shader_hash()
	_check(h3 != h1, "addon_shader_hash changes when .gdshaderinc is edited")

	var dirs := ShaderRefresh.addon_shader_dirs()
	_check(dirs.size() == 2 and dirs[0] == shader_dir_a and dirs[1] == shader_dir_z,
		"addon_shader_dirs returns deduplicated sorted directories containing .gdshader files")

	var extra := base.path_join("extra_addons")
	_write_text(extra.path_join("e.gdshader"), "shader_type spatial;\n")
	var h_extra := ShaderRefresh.addon_shader_hash([extra])
	_check(h_extra != h3, "addon_shader_hash includes extra_dirs")

	# --addons= comma-separated CLI flag discovery.
	ShaderRefresh.addon_roots_override = null
	ShaderRefresh.user_args_override = PackedStringArray(["--addons=%s, %s" % [addons_a, addons_b]])
	var flag_dirs := ShaderRefresh.addon_shader_dirs()
	_check(flag_dirs.has(shader_dir_a) and flag_dirs.has(shader_dir_z),
		"addon_shader_dirs discovers comma-separated --addons= directories")
	ShaderRefresh.user_args_override = null

	# Portable add-on hashing across parent paths / worktrees and container + single-addon overlap.
	var wt_a := base.path_join("wt_main/addons_src")
	var wt_b := base.path_join("wt_branch/addons_src")
	_write_text(wt_a.path_join("sample_fx/addon.json"), "{\"id\":\"sample-fx\"}\n")
	_write_text(wt_a.path_join("sample_fx/shaders/fx.gdshader"), "shader_type spatial;\n")
	_write_text(wt_b.path_join("sample_fx/addon.json"), "{\"id\":\"sample-fx\"}\n")
	_write_text(wt_b.path_join("sample_fx/shaders/fx.gdshader"), "shader_type spatial;\n")
	ShaderRefresh.addon_roots_override = [wt_a]
	var wt_hash_a := ShaderRefresh.addon_shader_hash()
	ShaderRefresh.addon_roots_override = [wt_b]
	var wt_hash_b := ShaderRefresh.addon_shader_hash()
	_check(wt_hash_a == wt_hash_b and wt_hash_a.length() == 32,
		"identical add-on under different parent paths produces same addon_shader_hash")
	ShaderRefresh.addon_roots_override = [wt_a.path_join("sample_fx")]
	var single_hash := ShaderRefresh.addon_shader_hash()
	_check(single_hash == wt_hash_a,
		"explicit single add-on dir produces same addon_shader_hash as container dir")
	var overlap_hash := ShaderRefresh.addon_shader_hash([wt_b])
	_check(overlap_hash == wt_hash_a,
		"overlapping single add-on dir and container dir produce same addon_shader_hash")

	# Real add-ons (their clones, once addons-src/): a valid hash, their shader folders found.
	var real_roots: Array = []
	for add_id: String in ["cinematic-shaders", "immersive-weather", "immersive-enemies"]:
		var d: String = AddonSources.find(add_id)
		if d != "":
			real_roots.append(d)
		else:
			print(AddonSources.skip_note(add_id))
	if real_roots.size() < 2:
		_check(not AddonSources.required(), "real add-ons' shaders hashed (fewer than 2 add-ons found)")
	else:
		ShaderRefresh.addon_roots_override = real_roots
		var repo_hash := ShaderRefresh.addon_shader_hash()
		var repo_dirs := ShaderRefresh.addon_shader_dirs()
		_check(repo_hash != "none" and repo_hash.length() == 32, "the add-ons' clones produce a valid addon_shader_hash")
		_check(repo_dirs.size() >= 2, "addon_shader_dirs discovers the add-ons' shader directories")
	ShaderRefresh.addon_roots_override = null


func _test_export_hash_parity(base: String) -> void:
	_reset_overrides()
	var export_src := FileAccess.get_file_as_string("res://addons/zenith_export/shader_hash_export.gd")
	_check(export_src.contains("return \"ZenithShaderHash\""), "ShaderHashExport defines _get_name() -> ZenithShaderHash")
	var refresh_hash := ShaderRefresh.source_shader_hash("res://")
	var export_hash := ShaderHashExport.compute_shader_hash("res://")
	_check(refresh_hash.length() == 32 and refresh_hash == export_hash,
		"ShaderHashExport matches ShaderRefresh.source_shader_hash")

	# Cross-check against independent manual sorted MD5 calculation.
	var files: Array[String] = []
	_collect_shaders_manual("res://", files)
	files.sort()
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_MD5)
	for p in files:
		ctx.update(p.to_utf8_buffer())
		var b := FileAccess.get_file_as_bytes(p)
		if not b.is_empty():
			ctx.update(b)
	var manual_hash := ctx.finish().hex_encode()
	_check(export_hash == manual_hash, "source_shader_hash matches independent sorted MD5 calculation")

	# Verify build_stamp embeds the exact source hash in source mode.
	ShaderRefresh.headless_override = 0
	ShaderRefresh.template_override = 0
	ShaderRefresh.addon_roots_override = []
	var stamp := ShaderRefresh.build_stamp()
	_check(stamp.contains(" " + export_hash + " "), "source build_stamp contains exact export shader hash")
	_check(base != "", "temp base valid")


func _test_delta_cache_enabled_and_nul(base: String) -> void:
	# 1. Incremental delta compilation via ShaderRefresh.changed_shader_paths()
	_reset_overrides()
	var delta_dir := base.path_join("delta")
	var build_file := delta_dir.path_join("build-stamp.txt")
	var cache_shader := delta_dir.path_join("shader_cache")
	var addon_root := delta_dir.path_join("addons")
	var sh_a := addon_root.path_join("delta_a/shaders/a.gdshader")
	var sh_b := addon_root.path_join("delta_a/shaders/b.gdshader")
	_write_text(addon_root.path_join("delta_a/addon.json"), "{\"id\":\"delta-a\"}\n")
	_write_text(sh_a, "shader_type spatial;\nvoid fragment() { ALBEDO = vec3(0.1); }\n")
	_write_text(sh_b, "shader_type spatial;\nvoid fragment() { ALBEDO = vec3(0.2); }\n")
	DirAccess.make_dir_recursive_absolute(cache_shader)
	ShaderRefresh.headless_override = 0
	ShaderRefresh.build_file_override = build_file
	ShaderRefresh.cache_dirs_override = [cache_shader]
	ShaderRefresh.addon_roots_override = [addon_root]
	ShaderRefresh.driver_override = "d3d12"
	ShaderRefresh.engine_override = "eng-A"
	ShaderRefresh.variants_override = "15,xr0"
	ShaderRefresh.user_args_override = PackedStringArray()
	ShaderRefresh.mark_warmed()
	_check(not ShaderRefresh.needs_compile() and ShaderRefresh.changed_shader_paths().is_empty(),
		"changed_shader_paths() is empty immediately after mark_warmed()")
	_write_text(sh_a, "shader_type spatial;\nvoid fragment() { ALBEDO = vec3(0.9); }\n")
	_check(ShaderRefresh.needs_compile() and ShaderRefresh.is_incremental_compile(),
		"editing one shader triggers incremental compile")
	var delta_paths := ShaderRefresh.changed_shader_paths()
	_check(delta_paths.size() == 1 and delta_paths[0].ends_with("a.gdshader"),
		"changed_shader_paths() returns only modified shader (%s)" % [delta_paths])
	ShaderRefresh.user_args_override = PackedStringArray(["--shader-delta-warm=off"])
	_check(not ShaderRefresh.is_incremental_compile() and ShaderRefresh.changed_shader_paths().size() > 2,
		"--shader-delta-warm=off falls back to full warmable shader list")

	# 2. ShaderRefresh.reset_cache() clears memoized stamp and add-on shader dirs
	_reset_overrides()
	ShaderRefresh.headless_override = 0
	var _s := ShaderRefresh.build_stamp()
	var _d := ShaderRefresh.addon_shader_dirs()
	_check(ShaderRefresh._has_cached_stamp and ShaderRefresh._has_cached_addon_dirs,
		"ShaderRefresh populates process-lifetime caches when overrides are clear")
	ShaderRefresh.reset_cache()
	_check(not ShaderRefresh._has_cached_stamp and ShaderRefresh._cached_stamp == ""
		and not ShaderRefresh._has_cached_addon_dirs and ShaderRefresh._cached_addon_dirs.is_empty(),
		"ShaderRefresh.reset_cache() clears cached stamp and add-on shader dirs")

	# 3. Enabled-only add-on filtering
	var filt_dir := base.path_join("filter_addons")
	var en_dir := filt_dir.path_join("en_fx")
	var dis_dir := filt_dir.path_join("dis_fx")
	_write_text(en_dir.path_join("addon.json"), "{\"id\":\"en-fx\"}\n")
	_write_text(en_dir.path_join("shaders/on.gdshader"), "shader_type spatial;\n")
	_write_text(dis_dir.path_join("addon.json"), "{\"id\":\"dis-fx\"}\n")
	_write_text(dis_dir.path_join("shaders/off.gdshader"), "shader_type spatial;\n")
	var cfg_path := base.path_join("filter_settings.cfg")
	var cfg := ConfigFile.new()
	cfg.set_value("addons", "en-fx", true)
	cfg.set_value("addons", "dis-fx", false)
	var bundled := ShaderRefresh._read_bundled_defaults()
	for bid: Variant in bundled.keys():
		cfg.set_value("addons", str(bid), false)
	cfg.save(cfg_path)
	ShaderRefresh.user_args_override = PackedStringArray(["--settings-file=" + cfg_path, "--addons-default=off"])
	var saved_map := ShaderRefresh._read_addon_settings()
	_check(ShaderRefresh._addon_dir_enabled(en_dir, saved_map, {}, false)
		and not ShaderRefresh._addon_dir_enabled(dis_dir, saved_map, {}, true),
		"enabled-only add-on filtering respects saved settings map")
	var dirs_filtered := ShaderRefresh.addon_shader_dirs()
	var has_disabled := false
	for d_path: String in dirs_filtered:
		for bid: Variant in bundled.keys():
			if d_path.contains(str(bid)):
				has_disabled = true
	_check(not has_disabled, "addon_shader_dirs() excludes add-ons disabled in settings (%s)" % [dirs_filtered])

	# 4. addons_window.gd contains zero NUL / \u0000
	var aw_src := FileAccess.get_file_as_string("res://scripts/menu/addons_window.gd")
	_check(aw_src != "" and not aw_src.contains("\\u0000") and aw_src.to_utf8_buffer().find(0) < 0,
		"addons_window.gd source contains zero NUL / \\u0000")
