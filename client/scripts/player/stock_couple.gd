extends RefCounted
## Where held rolling stock would couple to the trains beside it: a green mark from its joint to the
## train's, on each side it would attach. Factorio couples stock whose joints meet (joint_distance 4 and
## connection_distance 3 between centres of vanilla stock: 7 tiles; stock made under 8 tiles away is pulled
## to 7 and joined). The bridge doesn't send these distances, so modded stock with others is marked by
## vanilla's too, and its mark may be off. Found in C++ (PlayerToolsNative.stock_couplings) when the held stock moves to another
## spot; a train coming or going round a still cursor is looked for every POLL_MSEC.
##
## `--stock-couple-mark=off`: no marks.

const CursorOverlay := preload("res://scripts/player/cursor_overlay.gd")
const TrainVis := preload("res://scripts/player/train_vis.gd")
const Switches := preload("res://scripts/switches.gd")

static var on := Switches.on("--stock-couple-mark")

const POLL_MSEC := 250
## Centres nearer or further than the coupled distance by this much don't couple (nearer: in the way).
const NEARER := 2.0
const FURTHER := 1.0

## Goes up when a train beside a still cursor changed the marks.
var version := 0
var _nat: RefCounted = null
var _looked := false
var _spot: Array = []  # [position, direction] marked last, [] for none
var _pairs := PackedVector2Array()
var _polled := 0


func clear() -> void:
	_spot = []
	_pairs = PackedVector2Array()


func marks(movers: Node, pos: Vector2, dir: int) -> Array:
	_spot = [pos, dir]
	_polled = Time.get_ticks_msec()
	_pairs = _find(movers)
	var out: Array = []
	for i in range(0, _pairs.size() - 1, 2):
		out.append(CursorOverlay.line(_pairs[i], _pairs[i + 1], CursorOverlay.COUPLE, CursorOverlay.COUPLE_WIDTH))
	return out


## Looks again at the marked spot if it is time; `version` after it.
func poll(movers: Node) -> int:
	var now := Time.get_ticks_msec()
	if not _spot.is_empty() and now - _polled >= POLL_MSEC:
		_polled = now
		var pairs := _find(movers)
		if pairs != _pairs:
			_pairs = pairs
			version += 1
	return version


## The native tools, or null without a library that has `stock_couplings` (an older one doesn't).
func _tools() -> RefCounted:
	if not _looked:
		_looked = true
		if ClassDB.class_exists(&"PlayerToolsNative"):
			var nat: RefCounted = ClassDB.instantiate(&"PlayerToolsNative")
			if nat.has_method(&"stock_couplings"):
				_nat = nat
	return _nat


func _find(movers: Node) -> PackedVector2Array:
	if not on or movers == null or _tools() == null:
		return PackedVector2Array()
	var near: Array = movers.stock_near(_spot[0], TrainVis.PITCH + FURTHER)
	return _nat.call(&"stock_couplings", _spot[0], _spot[1], near[0], near[1], TrainVis.JOINTS, TrainVis.PITCH, NEARER, FURTHER)
