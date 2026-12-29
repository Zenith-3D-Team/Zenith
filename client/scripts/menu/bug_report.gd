## Report a bug (main menu and Esc menu): the recent logs packed into one zip, GitHub's new issue page
## opened with its headings and Zenith's version filled in, and the zip shown in the file manager to drag into
## the issue (a link can't attach a file). GitHub has what is in the page's address as soon as it opens, before
## anything is posted, so the machine and the other versions are in the zip only. In the zip: Zenith's log of this run and of the runs before it
## (a crash ends a run, so the one before is often the one that matters), the server's log
## (factorio-current.log and -previous) and the player's own Factorio log (hybrid single-player),
## and system.txt (versions, OS, graphics card). People attach the zip to a public page, so each is a
## copy without passwords, folder names and addresses (report_clean.gd); one that can't be read or
## cleaned is left out, and the player is told.

const Paths := preload("res://scripts/menu/paths.gd")
const ReportClean := preload("res://scripts/menu/report_clean.gd")
const Workers := preload("res://scripts/world/workers.gd")

const ISSUES := "https://github.com/Zenith-3D-Team/Zenith/issues/new"
const OUT_DIR := "user://bug-reports"
## Zenith's earlier runs' logs taken beside this run's.
const EARLIER_LOGS := 2
const SYSTEM := "system.txt"


## Versions and the machine, one per line. `public`: without the install's path (it may hold the player's user
## name) or the window.
static func system_text(public := false) -> String:
	var exe := Paths.factorio_exe()
	var factorio := "Factorio %s" % (Paths.factorio_version(exe) if exe != "" else "not found")
	if not public:
		factorio += " (%s)" % (exe if exe != "" else "-")
	var lines := PackedStringArray([
		"Zenith %s" % str(ProjectSettings.get_setting("application/config/version", "?")),
		factorio,
		"%s %s" % [OS.get_name(), OS.get_version()],
		"CPU: %s, %d threads" % [OS.get_processor_name(), OS.get_processor_count()],
		"Graphics: %s (%s), %s" % [RenderingServer.get_video_adapter_name(), RenderingServer.get_video_adapter_vendor(),
			RenderingServer.get_video_adapter_api_version()],
	])
	if Bridge.mod_version != "":
		# The bridge mod the last game ran (its welcome): a client and mod of different releases.
		lines.insert(1, "Zenith Bridge mod %s" % Bridge.mod_version)
	if not public:
		lines.append("Window: %s" % str(DisplayServer.window_get_size()))
	return "\n".join(lines) + "\n"


## Files to pack: [path on disk, name in the zip], those that exist.
static func log_files() -> Array:
	var out: Array = []
	var logs := ProjectSettings.globalize_path("user://logs")
	var current := logs.path_join("godot.log")
	if FileAccess.file_exists(current):
		out.append([current, "zenith/godot.log"])
	# Godot keeps earlier runs as godot<date>.log: the newest ones.
	var earlier: Array[String] = []
	for f in DirAccess.get_files_at(logs):
		if f.begins_with("godot") and f.ends_with(".log") and f != "godot.log":
			earlier.append(f)
	earlier.sort()
	for i in range(maxi(0, earlier.size() - EARLIER_LOGS), earlier.size()):
		out.append([logs.path_join(earlier[i]), "zenith/" + earlier[i]])
	var server := Paths.server_data_dir()
	for f in ["factorio-current.log", "factorio-previous.log"]:
		var p := server.path_join(f)
		if FileAccess.file_exists(p):
			out.append([p, "server/" + f])
	var own := Paths.factorio_saves_dir().get_base_dir()
	if own != "":
		var p := own.path_join("factorio-current.log")
		if FileAccess.file_exists(p):
			out.append([p, "factorio/factorio-current.log"])
	return out


## Packs the logs and system.txt into OUT_DIR; returns the zip's full path ("" when it couldn't). What had to stay out is
## added to `left_out`, by its name in the zip.
static func make_bundle(left_out: Array = []) -> String:
	return write_zip(_zip_path(), log_files(), system_text(), ReportClean.here(), left_out)


## The same on another thread: a long log takes seconds to clean.
static func make_bundle_later(tree: SceneTree, left_out: Array) -> String:
	var path := [""]
	var task := Workers.add(write_zip.bind(_zip_path(), log_files(), system_text(), ReportClean.here(), left_out, path), false, "bug report")
	while not WorkerThreadPool.is_task_completed(task):
		await tree.process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	return str(path[0])


static func _zip_path() -> String:
	var stamp := Time.get_datetime_string_from_system().replace(":", "-").replace("T", "_")
	return ProjectSettings.globalize_path(OUT_DIR).path_join("zenith-bug-report-%s.zip" % stamp)


## `files` ([path, name in the zip]) and `system` cleaned by `cleaner` (report_clean.gd) into the zip `path`, which is
## returned, and put into `made` for a worker's caller; "" and no file when it couldn't be written.
static func write_zip(path: String, files: Array, system: String, cleaner: RefCounted, left_out: Array, made: Array = [""]) -> String:
	made[0] = ""
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var zip := ZIPPacker.new()
	if zip.open(path) != OK:
		return ""
	# First what all of them say: a password that one names may stand by itself in another.
	for f: Array in files:
		var text: Variant = ReportClean.read(str(f[0]))
		if text is String:
			cleaner.learn(text)
	var ok := _pack(zip, SYSTEM, cleaner.clean(system), left_out)
	for f: Array in files:
		ok = _pack(zip, str(f[1]), cleaner.file_text(str(f[0])), left_out) and ok
	if zip.close() != OK or not ok:
		DirAccess.remove_absolute(path)
		return ""
	made[0] = path
	return path


## One file into the zip: `text` null has it left out. False when the zip couldn't take it.
static func _pack(zip: ZIPPacker, name: String, text: Variant, left_out: Array) -> bool:
	if not text is String:
		left_out.append(name)
		return true
	if text == "":
		return true
	var ok := zip.start_file(name) == OK and zip.write_file(str(text).to_utf8_buffer()) == OK
	return zip.close_file() == OK and ok


## GitHub's new issue page with the bug report template's headings and Zenith's version filled in, nothing about
## the PC: its address goes to GitHub without the player posting anything.
static func issue_url(zip_name: String) -> String:
	var version := str(ProjectSettings.get_setting("application/config/version", "?"))
	var body := "**What happened**\n\n\n**What you expected**\n\n\n**How to make it happen** (if you know)\n\n\n" \
		+ "**Versions:** Zenith %s, the others and the PC are in the zip's system.txt. Space Age yes/no, other mods:\n\n" % version \
		+ ("**Logs:** drag `%s` here (Zenith opened its folder).\n" % zip_name if zip_name != "" else "**Logs:** Zenith couldn't make the zip.\n")
	return ISSUES + "?labels=bug&title=&body=" + body.uri_encode()


## What to tell the player of a zip that is missing or lacks files, "" when all is well.
static func problem_text(path: String, left_out: Array) -> String:
	if path == "":
		return "The zip with the logs couldn't be written to %s. Check that the disk isn't full." % ProjectSettings.globalize_path(OUT_DIR)
	if left_out.is_empty():
		return ""
	return "Not in the zip, because Zenith couldn't read them or take the private parts out:\n" + "\n".join(left_out)


## The whole thing: the zip, the issue page, the zip's folder. Returns the zip's path, "" without one: then only the
## page opens, not the logs' folder, whose files are as they were written.
static func open(tree: SceneTree, left_out: Array = []) -> String:
	var path: String = await make_bundle_later(tree, left_out)
	OS.shell_open(issue_url(path.get_file()))
	if path != "":
		OS.shell_show_in_file_manager(path)
	return path
