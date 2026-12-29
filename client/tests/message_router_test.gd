extends SceneTree
## Every message type the bridge sends goes through the router once (WorldBridgeHotNative.classify_main_message,
## main.gd `_on_message`) and somebody has to take it: a route of main.gd's `match`, fx.gd, ui_model.gd, world.gd,
## or a script that listens to Bridge.message_received itself. A type nobody takes fails by name.
## The types are tools/protocol.py's RELIABLE and IMMEDIATE (its tests hold the mod and docs/PROTOCOL.md to them).
##   godot --headless --audio-driver Dummy --path client -s res://tests/message_router_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")

## Types main.gd doesn't pass on, and the script that takes each ("": the bridge sends it to no client of this age).
const ELSEWHERE := {
	"dg": "net/bridge.gd", "cue": "net/bridge.gd", "ext": "net/bridge.gd", "gfx": "net/bridge.gd",
	"pb": "net/bridge.gd", "wb": "net/bridge.gd",
	"btrace": "debug/belt_logic_viewer.gd", "pinp": "ui/factorio/pins.gd", "rblk": "player/rail_blocks.gd",
	"rdr": "world/mod_drawings.gd",
	"spd": "player/spider_remote.gd", "spks": "fx/speaker_sounds.gd",
	"ai": "",  # `alt`'s icons for clients from before issue #9
}

var fails := 0


func _fail(what: String) -> void:
	fails += 1
	print("FAIL: ", what)


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"WorldBridgeHotNative"):
		print("message_router_test: WorldBridgeHotNative not loaded, skipped")
		quit(0)
		return
	var router: RefCounted = ClassDB.instantiate(&"WorldBridgeHotNative")
	var main := _function("res://scripts/main.gd", "_on_message")
	var routes := _matches(main, "^\\t\\t(\\d+):")
	var by_name := _matches(main, "msg\\.get\\(\"t\"\\) == \"([a-z_0-9]+)\"")
	var fx := _labels(_function("res://scripts/fx/fx.gd", "handle"))
	var data := _labels(_function("res://scripts/ui/factorio/ui_model.gd", "handle"))
	data.merge(_labels(_function("res://scripts/world/world.gd", "handle")))
	var types := _protocol_types()
	types.merge(fx)
	if types.size() < 150 or routes.size() < 30 or fx.size() < 15 or data.size() < 40:
		_fail("the sources weren't read: %d types, %d routes, %d in fx.gd, %d in ui_model.gd and world.gd"
			% [types.size(), routes.size(), fx.size(), data.size()])
	var names := types.keys()
	names.sort()
	for t: String in names:
		var code := int(router.classify_main_message({"t": t, "si": 0}, 0))
		var route := code & 0x7f  # MAIN_ROUTE_MASK
		var to_fx := (code & (1 << 8)) != 0
		if fx.has(t) and not to_fx:
			_fail("`%s`: fx.gd handles it, the router doesn't pass it on" % t)
			continue
		if ELSEWHERE.has(t):
			var file: String = ELSEWHERE[t]
			if file != "" and not FileAccess.get_file_as_string("res://scripts/" + file).contains("\"%s\"" % t):
				_fail("`%s`: scripts/%s no longer names it" % [t, file])
			continue
		var taken := to_fx and fx.has(t)
		if route == 41:  # MAIN_ROUTE_OTHER: main.gd's last branch
			taken = taken or by_name.has(t) or data.has(t)
		else:
			taken = taken or routes.has(str(route))
		if not taken:
			_fail("`%s`: nobody hands it on" % t)
	print("message_router_test: %d types, %d failures" % [names.size(), fails])
	quit(1 if fails > 0 else 0)


## The lines of a script's function `name`, up to the next line that starts at the margin with code.
func _function(path: String, name: String) -> String:
	var out := PackedStringArray()
	var inside := false
	for line in FileAccess.get_file_as_string(path).split("\n"):
		line = line.trim_suffix("\r")
		if line.begins_with("func %s(" % name):
			inside = true
		elif inside and line != "" and not line.begins_with("\t") and not line.begins_with("#"):
			break
		elif inside:
			out.append(line)
	return "\n".join(out)


func _matches(text: String, pattern: String) -> Dictionary:
	var re := RegEx.create_from_string("(?m)" + pattern)
	var out := {}
	for found in re.search_all(text):
		out[found.get_string(1)] = true
	return out


## The strings a `match` on a message's `t` names (its labels are two tabs in).
func _labels(text: String) -> Dictionary:
	var out := {}
	for line: String in _matches(text, "^\\t\\t((?:\"[a-z_0-9]+\"(?:, *)?)+):"):
		for t in line.split(","):
			out[t.strip_edges().trim_prefix("\"").trim_suffix("\"")] = true
	return out


func _protocol_types() -> Dictionary:
	var source := FileAccess.get_file_as_string(ProjectSettings.globalize_path("res://").path_join("../tools/protocol.py"))
	var out := {}
	var sets := RegEx.create_from_string("(?m)^(?:RELIABLE|IMMEDIATE) \\|?= \\{([^}]*)\\}")
	var word := RegEx.create_from_string("\"([a-z_0-9]+)\"")
	for block in sets.search_all(source):
		for found in word.search_all(block.get_string(1)):
			out[found.get_string(1)] = true
	return out
