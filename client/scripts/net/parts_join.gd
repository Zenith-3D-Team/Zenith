extends RefCounted
## Joins a message the bridge sent in parts (`part` 1..`parts`, each with a slice of the list `l`) back into
## one message before anything uses it, so a receiver sees the same table it got when the message was whole.
## eprops-split: `eprops` came to 84 KB with Space Age, over UDP's 65,507-byte datagram, and never arrived.
## Keys other than `l`, `part`, `parts`, `r` are taken from whichever part has them (the bridge puts them on
## part 1). A message without `parts` (an older bridge) passes through unchanged.

var _parts := {}  # part number -> message
var _count := 0


## The joined message once every part is in, else an empty Dictionary (keep waiting).
func add(msg: Dictionary) -> Dictionary:
	var count := int(msg.get("parts", 0))
	if count <= 1:
		reset()
		if msg.has("parts"):
			var whole := msg.duplicate()
			whole.erase("part")
			whole.erase("parts")
			return whole
		return msg
	var part := int(msg.get("part", 0))
	if part < 1 or part > count:
		return {}
	if count != _count or _parts.has(part):
		# A new set (a new handshake sends its parts again): drop what an earlier set left.
		_parts = {}
		_count = count
	_parts[part] = msg
	if _parts.size() < count:
		return {}
	var out := {}
	var list: Array = []
	for i in range(1, count + 1):
		var p: Dictionary = _parts[i]
		var l = p.get("l")
		if l is Array:
			list.append_array(l)
		for k in p:
			if k != "l" and k != "part" and k != "parts" and k != "r" and not out.has(k):
				out[k] = p[k]
	out["l"] = list
	reset()
	return out


## How many parts of the unfinished set are in.
func have() -> int:
	return _parts.size()


func reset() -> void:
	_parts = {}
	_count = 0
