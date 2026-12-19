extends RefCounted
## A belt's return run: the belt coming back underneath its rollers, as a real conveyor's does (owner's
## request). A modeller's textured belt surface (Vasillo's) carries its return already: a strip just
## above the ground facing down, its UVs running the other way round the loop, and his start and end
## pieces wrap the belt round their rollers onto it. Models are drawn one side to a face (cull_back), so
## from above that strip was never drawn: between the rollers, through the open frame, the ground
## showed where the belt should come back. The return drawn here is that strip's inner side (the same
## place, facing up at the rollers), so it meets the end pieces' wraps where the modeller put them. A
## surface with no return of its own gets its top run mirrored top to bottom, its lowest point FLOOR
## above the ground (where Vasillo's returns and wraps end), its UVs mirrored along the belt. Either way
## the same scroll (model_library.gd _setup_belt) runs it the other way at the same speed, and no shader
## changes.
##
## Built once per model on the model's worker (model_library.gd Load) and drawn in the surface's own
## draw (no draw call of its own). The CPU copy of the model's arrays (ModelLods.ARRAYS_META) leaves it
## out, so the scroll's fit, the levels of detail (a textured model's first level comes at 64 px on
## screen), the shadow stand-ins and far merged chunks have none: it is only seen close up, and the
## stand-in's shadow of the top run falls on it. Only textured belt surfaces (a modeller's): Zenith's
## own belts are slabs lying in a closed frame with no end pieces, where nothing under them shows.
## The end pieces (`-start`, `-end`) get none: their surface is the wrap round the roller itself.
## --belt-return=off draws none (docs/RUNNING.md). The return's triangles come first in the draw
## (joined), the top run's after: a surface drawn blended (no depth written, the last triangle drawn
## wins) shows its top run over the return, not the return's backward chevrons over it;
## --belt-return-first=off puts them after, as before 0.2.2.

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

## On unless --belt-return=off.
static var enabled := Switches.on("--belt-return")
## The space under the top run (return strip, rollers) shaded as a covered space, unless --belt-cover=off.
static var cover_on := Switches.on("--belt-cover")
## The return's triangles drawn before the top run's, unless --belt-return-first=off.
static var first := Switches.on("--belt-return-first")
## Meta on a model's ArrayMesh: per surface the return drawn after its arrays (null: none), so a copy
## of the model (model_library.gd _copy: a tier wearing another's model) draws it too.
const META := &"f3d_belt_return"
## A face counts as the top run (or the return) when its normal is this much up (down).
const UP := 0.5
## The model's own return lies at least this far (tiles) under the top run's lowest point: room for
## the rollers (Vasillo's: 0.2). A textured slab's own underside, closer, isn't a return.
const GAP := 0.1
## A mirrored top run's lowest point above the ground (tiles): where Vasillo's returns and his end
## pieces' wraps come down to (0.006), so a line's runs meet the wraps.
const FLOOR := 0.006
## The return's baked occlusion (COLOR.a; textured models square it, TEXTURED_AO): it lies under the
## top run with the rollers between, in the shade. Its own bake (0, facing the ground) drew it black.
const SHADE := 0.7


## The shape a model's return needs (0 straight, 1 left curve, 2 right curve), or -1 when it gets none:
## switched off, or a line's end piece.
static func shape_for(name: String) -> int:
	if not enabled or name.ends_with("-start") or name.ends_with("-end"):
		return -1
	if name.ends_with("-curve-left"):
		return 1
	if name.ends_with("-curve-right"):
		return 2
	return 0


## True for a modeller's textured belt surface (a glTF material named like belt_surface, with a picture).
static func is_surface(material: Material) -> bool:
	var base := material as BaseMaterial3D
	return base != null and base.albedo_texture != null and base.resource_name.to_lower().contains("belt_surface")


## Per group of a Load ([keys, arrays, formats]) the return drawn after it, or null; empty when none has one.
static func for_groups(groups: Array, shape: int) -> Array:
	if shape < 0:
		return []
	var out: Array = []
	var any := false
	for g: Array in groups:
		var keys: Array = g[0]
		var ret: Variant = null
		if keys.size() == 1 and is_surface((keys[0] as Array)[0]):
			ret = build(g[1], shape)
		out.append(ret)
		any = any or ret != null
	return out if any else []


## A belt surface's return as arrays of its own (every per-vertex array the surface has, in step), or
## null when it has no top run to go under.
static func build(arrays: Array, shape: int) -> Variant:
	return _nat().call(&"belt_return_build", arrays, shape)


## A surface's arrays with its return, for drawing (new arrays; neither is changed): the vertices the
## surface's then the return's, the return's triangles drawn first (`first`; after with it off).
static func joined(arrays: Array, ret: Array) -> Array:
	return _nat().call(&"belt_return_joined", arrays, ret, first) as Array


## The covered space under a belt's top run, for the shader's belt_cover: (lowest y of the top run, the
## lateral range of its width [|x| on a straight, the distance from a curve's centre on a curve], 1), or
## Vector4.ZERO when switched off (--belt-cover=off) or there is no top run. The rollers and the return
## strip lie below that height and inside that range; the frame's rails lie outside it.
static func cover(arrays: Array, shape: int) -> Vector4:
	if not cover_on:
		return Vector4.ZERO
	return _nat().call(&"belt_return_cover", arrays, shape) as Vector4


## How far the return lies under its belt and how its texture runs, for tests: [lowest, highest y of the
## return, its UVs' change per tile along the belt].
static func describe(ret: Array, shape: int) -> Array:
	var low := INF
	var high := -INF
	for v in (ret[Mesh.ARRAY_VERTEX] as PackedVector3Array):
		low = minf(low, v.y)
		high = maxf(high, v.y)
	return [low, high, uv_fit(ret, shape)]


## How a textured belt surface's UVs change per tile along the belt (a least-squares fit of U and V
## against the distance along it: -z, or a curve's arc, as the shader's belt_coords), from the faces
## looking up (model_library.gd _belt_uv_scroll: a surface that wraps round under the belt runs back the
## other way underneath, and fitting both cancelled to nothing). `runs_east`: a line's end piece, modelled
## with the belt running east. Zero without UVs or a spread along the belt.
static func uv_fit(arrays: Array, shape: int, runs_east := false) -> Vector2:
	return _nat().call(&"belt_return_uv_fit", arrays, shape, runs_east) as Vector2
