extends RefCounted
## --bridge-bs=<key>=<value>,<key>=<value>...: at every join (first, reconnect, new server) once the world is
## ready, sends `/f3d-bs <key> <value>` for each pair, so a launcher can set the bridge's belt options a save
## would otherwise need typed in the console (they live in the save's storage). Default empty: nothing sent.
## Runs whether or not the debug menu was ever opened; the bridge's own admin check still applies (na = 1).
## The same class serves --bridge-perf=<key>=<value>,... (`/f3d-perf <key> <value>`, the bridge's perf.lua
## switches, also kept in the save's storage): main.gd makes one of each, by flag and command word.
## Launch session (bridge launch_session.lua): at every join, before any pair, `/<command> launch reset` is sent
## (also with no pairs), which puts back what an earlier launcher session's pairs changed in this save. With
## --bridge-session=on (the belt v1 launch file) the pairs go as `/<command> launch <key> <value>`:
## they last until the next join's reset, so the world runs as before once started normally again. Without it
## they are plain `/<command> <key> <value>`, stored in the save as typed in the console.

const Switches := preload("res://scripts/switches.gd")

var _pairs: Array = []  # [[key, value], ...]
var _sent := false
var _asked: Dictionary = {}  # command id -> "key=value"
var _connected_to: Object = null
var _command := "f3d-bs"  # the bridge command each pair is sent as
var _tag := "bridge-bs"  # log prefix: the flag without its dashes
var _session := false  # --bridge-session=on: pairs sent as `launch` pairs (this session only)
var _reset_id := -1  # the join's `launch reset` command id


## `flag` is the launch switch read when `spec` is empty; `command` the bridge's console command word.
## `session` -1: --bridge-session decides (default off); 0 / 1: plain / launch pairs.
func _init(spec: String = "", flag: String = "--bridge-bs", command: String = "f3d-bs", session: int = -1) -> void:
	_command = command
	_tag = flag.trim_prefix("--")
	_session = Switches.on("--bridge-session", false) if session < 0 else session == 1
	var text := spec if spec != "" else Switches.value(flag, "")
	_pairs = parse(text, _tag)


func command_word() -> String:
	return _command


## "a=on,b=off" -> [["a", "on"], ["b", "off"]]; pairs that are not key=value words are skipped (logged).
static func parse(text: String, tag: String = "bridge-bs") -> Array:
	var out: Array = []
	for part in text.split(",", false):
		var kv := part.strip_edges().split("=", false)
		if kv.size() != 2 or not _word(kv[0]) or not _word(kv[1]):
			print("[%s] ignored '%s' (want key=value)" % [tag, part])
			continue
		out.append([kv[0], kv[1]])
	return out


static func _word(s: String) -> bool:
	if s == "":
		return false
	for i in s.length():
		var c := s.unicode_at(i)
		var ok := (c >= 48 and c <= 57) or (c >= 97 and c <= 122) or (c >= 65 and c <= 90) or c == 95 or c == 46 or c == 45
		if not ok:
			return false
	return true


func active() -> bool:
	return not _pairs.is_empty()


func session() -> bool:
	return _session


## A new join: send again once the world is ready.
func on_welcome() -> void:
	_sent = false
	_asked.clear()


## Every frame; sends once per join: the launch reset, then the pairs.
func update(model: Object, world_ready: bool) -> void:
	if _sent or model == null or not world_ready:
		return
	_sent = true
	if _connected_to != model:
		_connected_to = model
		model.command_reply.connect(_on_reply)
	_reset_id = model.command("/%s launch reset" % _command)
	if _pairs.is_empty():
		return
	var shown: PackedStringArray = []
	var word := "launch " if _session else ""
	for kv in _pairs:
		var id: int = model.command("/%s %s%s %s" % [_command, word, kv[0], kv[1]])
		_asked[id] = "%s=%s" % [kv[0], kv[1]]
		shown.append(_asked[id])
	print("[%s] sent %s" % [_tag, "launch " if _session else ""] + " ".join(shown) + " (t=%d ms)" % Time.get_ticks_msec())


func _on_reply(id: int, msg: Dictionary) -> void:
	if id == _reset_id:
		_reset_id = -1
		_on_reset_reply(msg)
		return
	if not _asked.has(id):
		return
	var what: String = _asked[id]
	_asked.erase(id)
	var lines: Array = msg.get("l") if msg.get("l") is Array else []
	var joined := " | ".join(PackedStringArray(lines.map(func(l) -> String: return str(l))))
	var status := "ok"
	if joined.contains("no switch"):
		status = "REFUSED (unknown key)"
	if joined.length() > 90:
		joined = joined.substr(0, 90) + "... (%d chars)" % joined.length()
	if int(msg.get("na", 0)) == 1:
		status = "REFUSED (not admin)"
	elif int(msg.get("ok", 1)) == 0:
		status = "REFUSED (command not recognised)"
	print("[%s] reply %s: %s %s" % [_tag, what, status, joined])


## The reset's answer: quiet when nothing was put back; an older bridge (no `launch`) or a refusal is one line.
func _on_reset_reply(msg: Dictionary) -> void:
	var lines: Array = msg.get("l") if msg.get("l") is Array else []
	var first := str(lines[0]) if not lines.is_empty() else ""
	if int(msg.get("na", 0)) == 1:
		print("[%s] launch reset REFUSED (not admin)" % _tag)
	elif int(msg.get("ok", 1)) == 0 or not first.contains("launch reset"):
		print("[%s] launch reset not known to this bridge (older mod): nothing put back" % _tag)
	elif not first.contains(": 0 put back"):
		print("[%s] %s" % [_tag, first])
