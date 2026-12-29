extends Node
## The bridge mod and Zenith are released together. An older mod passes over the commands it doesn't know without
## a word, so the client says once which of the two to update (main.gd _tell_bridge_version, PROTOCOL.md "Versions").
##   godot --headless --audio-driver Dummy --path client res://tests/bridge_version_test.tscn

const Main := preload("res://scripts/main.gd")
const Switches := preload("res://scripts/switches.gd")

var fails := 0
var said: Array[String] = []


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var main: Node = Main.new()
	if not main.has_method("_tell_bridge_version"):
		check(false, "an older bridge mod is told")
		get_tree().quit(1)
		return
	var ours := str(ProjectSettings.get_setting("application/config/version", ""))
	var say := func(text: String) -> void: said.append(text)
	Bridge.world_ready = true
	Bridge.mod_version = ours
	await main._tell_bridge_version(say)
	Bridge.mod_version = "mock"
	await main._tell_bridge_version(say)
	check(said.is_empty(), "the same version, or one that isn't a number, says nothing")
	Bridge.mod_version = "0.0.9"
	await main._tell_bridge_version(say)
	await main._tell_bridge_version(say)
	check(said.size() == 1 and said[0].contains("0.0.9") and said[0].contains("older") and said[0].contains("update the mod"),
		"an older bridge mod is told, once")
	said.clear()
	Bridge.mod_version = "99.0.0"
	await main._tell_bridge_version(say)
	check(said.size() == 1 and said[0].contains("newer") and said[0].contains("update Zenith"), "a newer bridge mod is told")
	main.free()
	Bridge.world_ready = false
	Bridge.mod_version = ""
	print("bridge_version_test: %d failed" % fails)
	get_tree().quit(1 if fails > 0 else 0)
