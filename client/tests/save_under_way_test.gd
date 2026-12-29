extends SceneTree
## server_launcher.gd _ask_save: a world Zenith saved holds the bridge's "a save is under way" for its first ticks. Saving then took
## that old answer for the new request and waited for a file nobody wrote ("Factorio didn't write the save").

var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var stand_in := GDScript.new()
	stand_in.source_code = '''extends "res://scripts/menu/server_launcher.gd"
var replies: Array = []
var sends := 0
func _send_save() -> Dictionary:
	sends += 1
	return replies.pop_front() if replies.size() > 1 else replies[0]
'''
	stand_in.reload()
	var old := JSON.stringify({"ok": 0, "why": "a save is under way", "first": {"ok": 1, "who": "none", "tick": 3}})
	var new := JSON.stringify({"ok": 1, "who": "none", "tick": 9})
	var server: Node = stand_in.new()
	root.add_child(server)
	server.replies = [{"reply": old, "again": false}, {"reply": old, "again": false}, {"reply": new, "again": false}]
	var got: Dictionary = await server._ask_save()
	check(server.sends == 3 and int(got["answer"].get("tick", 0)) == 9, "the note of the loaded save isn't taken for our answer: %s after %d" % [got["answer"], server.sends])
	server.sends = 0
	server.replies = [{"reply": old, "again": true}]
	got = await server._ask_save()
	check(server.sends == 1 and int(got["answer"].get("tick", 0)) == 3, "asked again after a lost reply, the first answer is it: %s" % [got["answer"]])
	server.queue_free()
	print("save_under_way_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)
