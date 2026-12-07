extends RefCounted
## --bridge-bs=<key>=<value>,<key>=<value>...: at every join (first, reconnect, new server) once the world is
## ready, sends `/f3d-bs <key> <value>` for each pair, so a launcher can set the bridge's belt options a save
## would otherwise need typed in the console (they live in the save's storage). Default empty: nothing sent.
## Runs whether or not the debug menu was ever opened; the bridge's own admin check still applies (na = 1).

const Switches := preload("res://scripts/switches.gd")

var _pairs: Array = []  # [[key, value], ...]
var _sent := false
var _asked: Dictionary = {}  # command id -> "key=value"
var _connected_to: Object = null


func _init(spec: String = "") -> void:
	var text := spec if spec != "" else Switches.value("--bridge-bs", "")
	_pairs = parse(text)


## "a=on,b=off" -> [["a", "on"], ["b", "off"]]; pairs that are not key=value words are skipped (logged).
static func parse(text: String) -> Array:
	var out: Array = []
	for part in text.split(",", false):
		var kv := part.strip_edges().split("=", false)
		if kv.size() != 2 or not _word(kv[0]) or not _word(kv[1]):
			print("[bridge-bs] ignored '%s' (want key=value)" % part)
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


## A new join: send again once the world is ready.
func on_welcome() -> void:
	_sent = false
	_asked.clear()


## Every frame; sends once per join.
func update(model: Object, world_ready: bool) -> void:
	if _sent or _pairs.is_empty() or model == null or not world_ready:
		return
	_sent = true
	if _connected_to != model:
		_connected_to = model
		model.command_reply.connect(_on_reply)
	var shown: PackedStringArray = []
	for kv in _pairs:
		var id: int = model.command("/f3d-bs %s %s" % [kv[0], kv[1]])
		_asked[id] = "%s=%s" % [kv[0], kv[1]]
		shown.append(_asked[id])
	print("[bridge-bs] sent " + " ".join(shown) + " (t=%d ms)" % Time.get_ticks_msec())


func _on_reply(id: int, msg: Dictionary) -> void:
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
	print("[bridge-bs] reply %s: %s %s" % [what, status, joined])
