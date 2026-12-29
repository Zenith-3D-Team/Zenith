extends SceneTree
## For tools/test_programs_start.py, which starts it inside a job that programs may not leave: what Zenith can start there.
## `new`: whether the native library is one with ProgramsNative; `godot`: what Godot's own OS.execute answers.

const Programs := preload("res://scripts/menu/programs.gd")


func _initialize() -> void:
	var out: Array = []
	var run := Programs.run("cmd.exe", ["/c", "echo", "read"], out)
	var pid := Programs.start("ping", ["-n", "60", "127.0.0.1"])
	var started := pid > 0 and Programs.running(pid)
	if pid > 0:
		Programs.stop(pid)
	print("PROBE " + JSON.stringify({"new": Programs._native() != null, "run": run, "out": "".join(out).strip_edges(), "started": started,
		"stopped": pid > 0 and not Programs.running(pid), "nothing": Programs.start("no-such-program-zenith.exe", []), "godot": OS.execute("cmd.exe", ["/c", "exit"])}))
	quit()
