extends RefCounted
## A glTF clip on a car, tank, train, spidertron or cargo pod, played in the world. The shader plays a
## model's "baked" part (model_skin.gd) only for an instance with custom data, so the part hangs under
## the vehicle's node (movers.gd _make_node) as a MultiMesh of one instead of a MeshInstance3D.
## vehicle_anim.gd hands its row to AnimNative.vehicle_step_clips each frame, which writes how many
## loops of the clip have gone: by the distance driven (parked: nothing is written) or by the clock.
##
## Robots keep a still clip: the swarm draws them all from one MultiMesh with a shader of its own.
## With `--vehicle-clips=off`, or a native library without vehicle_step_clips, the part is a plain
## mesh as before: drawn as stored in the file, never moving.

const Anim := preload("res://scripts/world/anim.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const VehicleKinds := preload("res://scripts/world/vehicle_kinds.gd")

## On a part's node: whether its clip runs by the distance driven.
const META := "clip_by_distance"
## The entity types whose clips play, and whether by the distance driven unless pack.json says so
## (`"parts": {"baked": {"drive": "clock"}}`).
const TYPES := {"car": true, "locomotive": true, "cargo-wagon": true, "fluid-wagon": true,
	"artillery-wagon": true, "infinity-cargo-wagon": true, "spider-vehicle": false, "cargo-pod": false}

static var _steps := -1  # whether the native library steps clips: -1 not looked yet


static func _native_steps() -> bool:
	if _steps < 0:
		_steps = int(NativeLibrary.ensure() and ClassDB.class_exists(&"AnimNative")
			and ClassDB.class_has_method(&"AnimNative", &"vehicle_step_clips"))
	return _steps == 1


## Whether `part` of an entity of type `type` is a clip played in the world.
static func plays(part: ModelLibrary.AnimPart, type: String) -> bool:
	return VehicleKinds.clips and part.kind == "baked" and not part.bake.is_empty() and TYPES.has(type) \
		and _native_steps()


## The node drawing `part`, its clip where it starts.
static func node(part: ModelLibrary.AnimPart, type: String) -> MultiMeshInstance3D:
	Anim.setup_part(part)
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = Anim.timed_mesh(part.mesh, Color(0.0, _start(part), -1.0, 1.0))
	var drive := str(part.animation.get("drive", "distance" if bool(TYPES.get(type, false)) else "clock"))
	mmi.set_meta(META, drive == "distance")
	mmi.set_meta("part", part)
	return mmi


## AnimNative.vehicle_step_clips' row for a node(): its instance, its MultiMesh, the loops a tile (by
## distance) or a second (by the clock), the loops gone (0 to 1, kept up by the native code) and which.
## By distance the clip runs at its own speed at PREVIEW_ROLL_SPEED, where the preview's wheels roll.
static func row(mmi: MultiMeshInstance3D, part: ModelLibrary.AnimPart) -> Array:
	var by_distance := bool(mmi.get_meta(META))
	var rate := part.rate if part.motion == Anim.MOTION_BAKED else 0.0  # a hatch has nothing to open it here
	if by_distance:
		rate /= Anim.PREVIEW_ROLL_SPEED
	return [mmi.get_instance_id(), mmi.multimesh, rate, _start(part), by_distance]


static func _start(part: ModelLibrary.AnimPart) -> float:
	return fposmod(part.phase, 1.0) if part.motion == Anim.MOTION_BAKED else 0.0
