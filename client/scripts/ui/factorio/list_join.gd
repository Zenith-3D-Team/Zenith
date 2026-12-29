## Puts a long list's parts (`part`, `parts`, `l`; the bridge's transport.send_list) back together. A part that was
## lost drops what had come, so a half list is never used: the bridge's next sending starts clean at part 1. A part
## that comes twice counts once.


## The whole list once its last part is in, else null. `store`: the caller's, of lists under way, by `key`.
static func take(store: Dictionary, key: String, msg: Dictionary) -> Variant:
	var part := int(msg.get("part", 1))
	if part == 1:
		store[key] = {"next": 1, "l": []}
	if not store.has(key):
		return null
	var under_way: Dictionary = store[key]
	if part < int(under_way["next"]):
		return null
	if part > int(under_way["next"]):
		store.erase(key)
		return null
	var l: Variant = msg.get("l")
	if l is Array:  # (an empty Lua table arrives as {})
		(under_way["l"] as Array).append_array(l)
	under_way["next"] = part + 1
	if part < int(msg.get("parts", 1)):
		return null
	store.erase(key)
	return under_way["l"]
