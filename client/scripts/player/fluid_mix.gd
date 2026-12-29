extends RefCounted
## Whether the held pipe, pipe to ground or storage tank would join two different fluids where it is:
## Factorio refuses that build, so the preview turns red with Factorio's own message. The neighbours are
## looked through in C++ (PlayerToolsNative.fluid_mix) and only again when something it read changed.
## A neighbour whose fluid isn't known (empty, or outside the radius the mod sends fluids for) never counts,
## nor does a machine (which of its boxes the piece would join isn't known). The game decides every build.
##
## `--mix-preview=off`: not looked at.

const ProtoDB := preload("res://scripts/world/protos.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const UndergroundPairs := preload("res://scripts/world/underground_pairs.gd")
const Switches := preload("res://scripts/switches.gd")

static var on := Switches.on("--mix-preview")

const TYPES := {"pipe": true, "infinity-pipe": true, "pipe-to-ground": true, "storage-tank": true}
## Factorio's text for it (core.cfg), and ours when no install's locale is found.
const MESSAGE_KEY := "cant-build-reason.mixing-fluids"
const MESSAGE := "This would join two different fluids"

var _nat: RefCounted = null
var _looked := false
var _key: Array = []
var _fluids = null
var _text := ""
## Scans made so far (tests: none while nothing changes).
var scans := 0


## The native tools, or null without a library that has `fluid_mix` (an older one doesn't).
func _tools() -> RefCounted:
	if not _looked:
		_looked = true
		if ClassDB.class_exists(&"PlayerToolsNative"):
			var nat: RefCounted = ClassDB.instantiate(&"PlayerToolsNative")
			if nat.has_method(&"fluid_mix"):
				_nat = nat
	return _nat


static func message() -> String:
	var text := LocaleNames.localise([MESSAGE_KEY])
	return MESSAGE if text == "" or text.begins_with("Unknown key") else text


## The reason the held `proto` can't go at `pos` facing `dir`, or "". `fluids`: fluids_power.gd's, unit ->
## its fluid boxes (a new dictionary with each `fl`); `reach`: a pipe-to-ground's; `sent`: the undergrounds
## just sent to be built (underground_pairs.gd).
func refusal(world: WorldMirror, fluids: Dictionary, eprops: Dictionary, proto: ProtoDB.EntityProto, pos: Vector2,
		dir: int, mirrored: bool, reach: int, sent: Array) -> String:
	if not on or world == null or proto == null or not TYPES.has(proto.type) or fluids.is_empty() or _tools() == null:
		return ""
	var key: Array = [proto.id, pos, dir, mirrored, reach, sent.size(), eprops.size()]
	var c := WorldMirror.chunk_of(pos)
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var cv = world.chunks.get(c + Vector2i(dx, dy))
			key.append([cv.get_instance_id(), cv.content_rev] if cv != null else null)
	if is_same(fluids, _fluids) and key == _key:
		return _text
	_key = key
	_fluids = fluids
	scans += 1
	var partner: WorldMirror.Rec = null
	if proto.type == "pipe-to-ground":
		var join := UndergroundPairs.held_join(world, proto, pos, dir, reach, sent)
		if not join.is_empty() and not bool(join["far"]):
			partner = join["partner"]
	var found: PackedStringArray = _nat.call(&"fluid_mix", world, fluids, eprops, proto.type, proto.id, pos, dir, mirrored, partner)
	_text = message() if found.size() > 1 else ""
	return _text
