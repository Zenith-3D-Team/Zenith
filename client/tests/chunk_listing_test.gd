extends Node3D
## What the light and panel layers read of a chunk as it comes in or changes: only the records they can use, not the
## whole chunk (mostly belts), and they still find theirs.

const WorldMirror := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const SignalLights := preload("res://scripts/world/signal_lights.gd")
const DisplayPanels := preload("res://scripts/world/display_panels.gd")
const MineArming := preload("res://scripts/world/mine_arming.gd")
const CombinatorDisplays := preload("res://scripts/world/combinator_displays.gd")
const BeaconLights := preload("res://scripts/world/beacon_lights.gd")
const RecordScan := preload("res://scripts/world/record_scan.gd")
const EventSounds := preload("res://scripts/fx/event_sounds.gd")
const Wires := preload("res://scripts/world/wires.gd")
const TestEnv := preload("res://tests/test_env.gd")

var passes := 0
var fails := 0


## What event_sounds.gd asks of fx.gd to list a chunk: a belt has a working sound, nothing else here does.
class FakeSteps:
	extends RefCounted
	var around := {}

	func event_number(proto: int, code: String, otherwise: int) -> int:
		return 1 if proto == 60 and code == "ws" else otherwise


class FakeFx:
	extends Node
	var world: Object
	var steps := FakeSteps.new()


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	TestEnv.isolate("chunk_listing")
	var world := WorldMirror.new()
	add_child(world)
	world.protos.add_entities([[51, "display-panel", "display-panel", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[60, "transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[61, "rail-signal", "rail-signal", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[62, "beacon", "beacon", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[63, "land-mine", "land-mine", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1]])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	for i in 50:
		world._add([800 + i, 60, (i % 25) * 256 + 128, (10 + i / 25) * 256 + 128, 0])
	world._add([701, 51, 3 * 256 + 128, 3 * 256 + 128, 0, {"dpm": ["item", "iron-plate", "Iron", 1]}])
	world._add([702, 61, 5 * 256 + 128, 3 * 256 + 128, 0])

	var lights := SignalLights.new()
	lights.world = world
	lights.protos = world.protos
	lights._on_entities_changed(Vector2i.ZERO)
	check(lights._signals.has(Vector2i.ZERO) and lights._signals[Vector2i.ZERO].size() == 1, "the rail signal is found")
	check(lights.records_read == 1, "signal lights read the signal only, not the chunk: %d of 52" % lights.records_read)

	var panels := DisplayPanels.new()
	panels.world = world
	check(panels._find(Vector2i.ZERO).size() == 1, "the panel is found")
	check(panels.records_read == 1, "display panels read the panel only, not the chunk: %d of 52" % panels.records_read)

	# A chunk with nothing of theirs (belts only): no layer passes over its records.
	world.chunks[Vector2i(1, 0)] = ChunkView.new()
	for i in 50:
		world._add([900 + i, 60, (32 + i % 25) * 256 + 128, (10 + i / 25) * 256 + 128, 0])
	var belts := Vector2i(1, 0)
	var scans := RecordScan.scans
	var reads := panels.records_read
	check(panels._find(belts).is_empty() and panels.records_read == reads and RecordScan.scans == scans,
		"display panels pass over no belt-only chunk")
	var mines := MineArming.new()
	mines.world = world
	mines._on_entities_changed(belts)
	check(RecordScan.scans == scans, "mine arming passes over no chunk without a land mine: %d" % (RecordScan.scans - scans))
	scans = RecordScan.scans
	var combinators := CombinatorDisplays.new()
	combinators.world = world
	combinators._read_chunk(belts)
	check(RecordScan.scans == scans, "combinators pass over no chunk without one: %d" % (RecordScan.scans - scans))
	scans = RecordScan.scans
	var beacons := BeaconLights.new()
	beacons.world = world
	beacons._protos = PackedInt32Array([62])
	beacons._read_chunk(belts)
	check(RecordScan.scans == scans, "beacon lights pass over no chunk without one: %d" % (RecordScan.scans - scans))

	# With one of theirs the chunk is read and it is found.
	world._add([703, 62, 5 * 256 + 128, 5 * 256 + 128, 0])
	world._add([704, 63, 7 * 256 + 128, 5 * 256 + 128, 0, {"lm": 30}])
	beacons._read_chunk(Vector2i.ZERO)
	check(beacons._beacons.get(Vector2i.ZERO, []).size() == 1, "the beacon is found")
	mines._on_entities_changed(Vector2i.ZERO)
	check(mines._due.has(704), "the arming land mine is found")
	# Wires: a record that carries only what picks its model is not looked through for wires.
	for r: WorldMirror.Rec in world.chunks[Vector2i.ZERO].entities.values():
		r.extra["v"] = 1
	var wires := Wires.new()
	wires.world = world
	wires._rebuild(Vector2i.ZERO)
	check(wires.records_read == 0, "no record without a wire list is looked through: %d" % wires.records_read)
	world.chunks[Vector2i.ZERO].entities[800].extra["r"] = [801]
	wires._rebuild(Vector2i.ZERO)
	check(wires.records_read == 1, "the one with a wire list is: %d" % wires.records_read)
	wires.free()

	# Sounds: of 50 belts and a signal, a beacon and a mine, only the belts are looked at.
	var fx := FakeFx.new()
	fx.world = world
	var sounds := EventSounds.new()
	sounds.fx = fx
	sounds._todo[Vector2i.ZERO] = true
	for i in 4:
		sounds._list_some()
	check(sounds._index.has(Vector2i.ZERO) and not sounds._index[Vector2i.ZERO]["near"].get(60, {}).is_empty(),
		"the belts are listed for their sound")
	check(sounds.listed == 50, "only what sounds is looked at: %d of %d" % [sounds.listed, world.chunks[Vector2i.ZERO].entities.size()])
	sounds.free()
	fx.free()
	mines.free()
	combinators.free()
	beacons.free()
	lights.free()
	panels.free()
	world.queue_free()
	TestEnv.clean()
	await get_tree().process_frame
	print("chunk_listing_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)
