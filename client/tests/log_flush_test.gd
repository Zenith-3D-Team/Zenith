extends SceneTree
## A Zenith that dies must leave its last lines in the log (release builds write it in blocks unless
## application/run/flush_stdout_on_print is on: a crash lost the last block). A child Godot with the client's release
## setting prints and is killed at once; its log must have the lines. The editor build flushes by its own `.debug`
## override, so the child's override is set to what project.godot gives release builds.
## godot --headless --audio-driver Dummy --path client --script res://tests/log_flush_test.gd

const CHILD := """extends SceneTree
var _n := 0
func _process(_d: float) -> bool:
	_n += 1
	if _n == 2:
		print("world: kept")
		print("[quit] kept")
		OS.kill(OS.get_process_id())
	return false
"""


func _init() -> void:
	var cfg := ConfigFile.new()
	var read := cfg.load("res://project.godot")
	var release := bool(cfg.get_value("application", "run/flush_stdout_on_print", false))
	var dir := ProjectSettings.globalize_path("user://log_flush_test")
	DirAccess.make_dir_recursive_absolute(dir)
	var log_path := dir + "/child.log"
	DirAccess.remove_absolute(log_path)
	_write(dir + "/project.godot", "config_version=5\n[application]\nrun/flush_stdout_on_print.debug=%s\n" % str(release))
	_write(dir + "/child.gd", CHILD)
	OS.execute(OS.get_executable_path(), ["--headless", "--audio-driver", "Dummy", "--path", dir, "--log-file", log_path,
		"--script", "res://child.gd"])
	var said := FileAccess.get_file_as_string(log_path)
	var ok := read == OK and "world: kept" in said and "[quit] kept" in said
	print("%s: the killed child's log %s its last lines" % ["PASS" if ok else "FAIL", "has" if ok else "lacks"])
	quit(0 if ok else 1)


func _write(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()
