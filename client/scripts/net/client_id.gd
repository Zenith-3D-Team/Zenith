extends RefCounted
## This Zenith's lasting id: the hello's `cid`, by which the bridge gives a player on a server their own character
## back when they quit and start again. 16 random bytes, made once per user folder and kept in user://client-id.txt:
## nothing about the player or the PC is in it, and it goes only to the bridge that Zenith connects to. Anybody who
## has it can get that character, so it is in no log or report.

static var path := "user://client-id.txt"


## The id, made the first time; "" when it can't be read or kept (the hello goes without, as from an older Zenith).
static func mine() -> String:
	if not FileAccess.file_exists(path):
		_make()
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var id := f.get_as_text().strip_edges()
	f.close()
	if _good(id):
		return id
	_make()  # (cut short or edited)
	id = FileAccess.get_file_as_string(path).strip_edges()
	return id if _good(id) else ""


static func _make() -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(Crypto.new().generate_random_bytes(16).hex_encode())
		f.close()


static func _good(id: String) -> bool:
	return id.length() == 32 and id.is_valid_hex_number()
