extends RefCounted
## Closing the open ends of a belt model's side plates (L3). Vasillo's belts, curves, `-start` pieces,
## splitters and undergrounds build each side plate of the frame as a box open at both ends: a hole
## 0.035 x 0.131 tiles at each plate end. Along a line each open end meets the next piece's, but where a
## line ends (the `-end` piece is the belt's wrap round its roller, no frame) or starts, and at a
## splitter's or underground's open side, the hole shows: models are drawn one side to a face
## (cull_back), so through it the plate's inner faces are culled and the ground shows.
##
## Each such hole is a small closed loop of boundary edges (edges only one triangle uses, vertices
## welded by position), flat, with the plate's faces round it standing across its plane. It gets a cap:
## a fan of triangles wound against the loop's edges (so it faces out as the plate's faces do), each
## vertex a copy of the plate's vertex there (its material's row, UVs, colour, weights), with the cap's
## normal. Loops that are large, not flat, not upright (holes in a splitter's top, under its bolts), or
## whose faces lie in their own plane (a lone card, a belt surface's edge) are left open. Done once per model on its worker (model_library.gd Load), into the
## arrays themselves, so the levels of detail, shadow stand-ins and far chunks have the caps too and a
## frame costs nothing more. Zenith's own belts, Wube's and FUE5's are closed: nothing is found there.
## --belt-caps=off leaves the holes (docs/RUNNING.md).

const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")

static var _native_inst: RefCounted = null
static var _native_mutex := Mutex.new()


static func _nat() -> RefCounted:
	_native_mutex.lock()
	if _native_inst == null:
		if OS.get_thread_caller_id() == OS.get_main_thread_id():
			NativeLibrary.ensure()
		if ClassDB.class_exists(&"ModelAssetsNative"):
			_native_inst = ClassDB.instantiate(&"ModelAssetsNative")
	_native_mutex.unlock()
	return _native_inst

## On unless --belt-caps=off.
static var enabled := Switches.on("--belt-caps")
## Meta on a model's ArrayMesh: how many caps its load added (for tests and the log).
const META := &"f3d_belt_caps"
## A hole is capped only when no side of its box is longer than this (tiles): Vasillo's are 0.131.
const MAX_SIZE := 0.25
## ...its loop has at most this many corners...
const MAX_CORNERS := 12
## ...every corner lies within this of the loop's plane...
const FLAT := 0.004
## ...it stands upright, as a plate's end does (|its normal's y| under this: holes in a splitter's top
## are where its bolts and pipes go in)...
const UPRIGHT := 0.1
## ...and no face along its edge lies in its plane (|normal . plane's normal| under this; Vasillo's
## front plate ends are bevelled, 0.74).
const ACROSS := 0.9
## Vertices closer than this (tiles) are one corner.
const WELD := 0.0001


## Whether a model of this file name is one of the belt family whose holes are looked for.
static func wanted(name: String) -> bool:
	return enabled and (name.contains("transport-belt") or name.ends_with("splitter") or name.contains("underground-belt"))


## Caps every small flat hole in `arrays` (a surface's, changed in place: vertices and triangles added
## at the end). Returns how many holes were capped. `log` gets a line per boundary loop found (tests).
static func cap(arrays: Array, log = null) -> int:
	var nat := _nat()
	if nat == null:
		return 0
	var collect_log := log is Array
	var res: Dictionary = nat.call(&"belt_cap_arrays", arrays, collect_log)
	if collect_log and res.has("log"):
		var lines: PackedStringArray = res["log"]
		for line in lines:
			(log as Array).append(line)
	var cnt := int(res.get("count", 0))
	if cnt > 0 and res.has("arrays"):
		var out_arrays: Array = res["arrays"]
		for i in mini(arrays.size(), out_arrays.size()):
			arrays[i] = out_arrays[i]
	return cnt
