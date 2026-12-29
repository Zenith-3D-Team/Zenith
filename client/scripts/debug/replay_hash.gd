extends RefCounted
## --belt-replay-hash=<file> (testing; tools/replay_same.py): one line a frame of a --belt-replay, with what went into the belts and
## what they stood on, so two replays of one recording can be laid side by side: the first frame that differs, and in what.
## {"f": frame line, "m": the messages handled (type, tick, part, in their order), "b": what the belts were given, in its order, ...the
## frame's own values from belt_items.gd}. Nothing is measured in wall time and no object is hashed: equal frames give equal lines.

const Switches := preload("res://scripts/switches.gd")

static var on := false
static var _file: FileAccess = null
static var _handled := PackedStringArray()
static var _given := PackedStringArray()


static func setup() -> void:
	var path := Switches.value("--belt-replay-hash")
	if path == "":
		return
	_file = FileAccess.open(path, FileAccess.WRITE)
	on = _file != null


static func handled(type: String, msg: Dictionary) -> void:
	_handled.append("%s/%s/%s" % [type, msg.get("k", ""), msg.get("part", "")])


## A call into the belts: its name and the values that went with it (plain values and lists).
static func given(what: String, values: Array) -> void:
	_given.append("%s %x" % [what, hash(values)])


static func frame(line: int, values: Dictionary) -> void:
	values["f"] = line
	values["m"] = "%x" % hash("|".join(_handled))
	values["n"] = _handled.size()
	values["b"] = ",".join(_given)
	_file.store_line(JSON.stringify(values))
	if line % 60 == 0:
		_file.flush()  # (the tool ends the client with a kill)
	_handled.clear()
	_given.clear()
