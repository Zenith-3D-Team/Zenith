extends Node
## Land mines arm a while after they are placed (120 ticks for Factorio's own). Factorio has three pictures: not
## armed, standing on the ground; armed, its foot ring in the ground; an enemy's armed one, only its plate showing.
## There is one model, so chunk_view.gd (_placed) sinks it into the ground by as much.
## From the record's `extra.lm` (world_chunk.lua): the ticks left until it is armed, or -1 - those for an enemy's;
## none for an armed one of one's own. Counted down here: the bridge sends nothing when a mine arms.
## --mine-arming=off: every mine stands on the ground, as before.

const RecordScan := preload("res://scripts/world/record_scan.gd")
const Switches := preload("res://scripts/switches.gd")

static var enabled := Switches.on("--mine-arming")

var world: Node
var _due := {}  # record key -> [record, the tick it is armed]


func _ready() -> void:
	RecordScan.ready()  # looked up here, before a job thread that builds a chunk asks
	if enabled:
		world.entities_changed.connect(_on_entities_changed)
		if world.has_signal(&"ghost_hidden"):
			world.ghost_hidden.connect(_on_entities_changed)
	set_process(enabled)


func reset() -> void:
	_due.clear()


func _on_entities_changed(c: Vector2i) -> void:
	var cv: Object = world.chunks.get(c)
	if cv == null or RecordScan.none_of(world, c, ["land-mine"]):
		return
	for r: Object in RecordScan.having(cv.entities, "lm"):
		var left := int(r.extra["lm"])
		if left == -1 or _due.has(r.key) and _due[r.key][0] == r:
			continue
		_due[r.key] = [r, Bridge.server_tick + (left if left > 0 else -1 - left)]


func _process(_delta: float) -> void:
	if _due.is_empty():
		return
	for key: Variant in _due.keys():
		var r: Object = _due[key][0]
		if world.entities.get(key) != r:
			_due.erase(key)  # gone, or sent again
		elif Bridge.server_tick >= int(_due[key][1]):
			_due.erase(key)
			if int(r.extra["lm"]) > 0:
				r.extra.erase("lm")
			else:
				r.extra["lm"] = -1
			world.record_edited(r)
