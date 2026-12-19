extends RefCounted
## B6: Factorio 2.1's drop arrow on the lane (FFF-442, FFF-449): where an inserter or a mining drill
## drops right between a belt's two lanes (the belt runs along the drop's line, through its middle),
## the arrow shifts to the side of the lane the item goes to. 2.1.24 (a headless check of inserters
## dropping, and of TransportBeltConnectable.get_item_insert_specification's `mirrored`): such a tie
## goes to the belt's right lane, or its left one when the entity is flipped (its record's `mi`, the
## held one's H / V). Elsewhere the drop's own side says which lane, and the arrow stays where it was.
## A flipped drill also drops the other side of its facing (a burner drill's vector mirrored).
##
## Used by the hover marks, the build cursor (player_input.gd) and Alt-mode's inserter arrows
## (alt_arrows.gd). Not seen next to Factorio's own: how far it shifts is a lane's middle, a guess.
## --drop-lane-arrow=off: the arrow at the drop, as before.

const CursorOverlay := preload("res://scripts/player/cursor_overlay.gd")
const Switches := preload("res://scripts/switches.gd")

static var enabled := Switches.on("--drop-lane-arrow")

## How far the arrow moves towards its lane (tiles: a lane's middle from the belt's).
const SHIFT := 0.25
## A drop this near a belt's middle line is a tie (the bridge's positions are 1/256 tile).
const TIE := 1.0 / 512.0
## Belts a tie is between two lanes of (a splitter's and a loader's lanes are their own).
const STRAIGHT := ["transport-belt", "underground-belt", "linked-belt"]
static var _tools_nat: RefCounted = null


static func _nat() -> RefCounted:
	if _tools_nat == null and ClassDB.class_exists(&"PlayerToolsNative"):
		_tools_nat = ClassDB.instantiate(&"PlayerToolsNative")
	return _tools_nat


## Where it drops (map tiles), from its `eprops` overlay `x` at `pos` facing `dir`; INF for none.
## `mirrored` mirrors a drill's drop across its facing.
static func drop_at(type: String, x: Dictionary, pos: Vector2, dir: int, mirrored: bool) -> Vector2:
	var nat := _nat()
	if type == "inserter" and x.has("id"):
		if nat != null:
			return nat.call(&"drop_lane_drop_at", 0, CursorOverlay._vec(x["id"]), pos, dir, false)
		return pos + CursorOverlay.turn(CursorOverlay._vec(x["id"]), dir)
	if type == "mining-drill" and x.has("vp") and CursorOverlay._vec(x["vp"]) != Vector2.ZERO:
		var v := CursorOverlay._vec(x["vp"])
		if nat != null:
			return nat.call(&"drop_lane_drop_at", 1, v, pos, dir, mirrored)
		if mirrored:
			v.x = -v.x
		return pos + CursorOverlay.turn(v, dir)
	return Vector2.INF


## The sideways move of a drop arrow at `drop` onto the belt `world` has there: towards the lane a
## tie goes to, or zero when there is no straight belt or the drop isn't on its middle line.
static func shift(world, drop: Vector2, mirrored: bool) -> Vector2:
	if world == null or drop == Vector2.INF:
		return Vector2.ZERO
	var nat := _nat()
	if nat != null:
		var belt_pos := PackedVector2Array()
		var belt_dir := PackedInt32Array()
		for r in world.recs_at(drop):
			var proto = world.protos.entity(r.proto_id)
			if proto != null and STRAIGHT.has(proto.type) and str(r.extra.get("s", "s")) == "s":
				belt_pos.append(r.pos)
				belt_dir.append(r.dir)
		if belt_pos.is_empty():
			return Vector2.ZERO
		return nat.call(&"drop_lane_shift", drop, belt_pos, belt_dir, mirrored)
	for r in world.recs_at(drop):
		var proto = world.protos.entity(r.proto_id)
		if proto == null or not STRAIGHT.has(proto.type) or str(r.extra.get("s", "s")) != "s":
			continue
		var forward := CursorOverlay.dir_vector(r.dir)
		var right := Vector2(-forward.y, forward.x)  # x east, y south: north's right is east
		var middle := Vector2(floorf(r.pos.x) + 0.5, floorf(r.pos.y) + 0.5)
		if absf((drop - middle).dot(right)) > TIE:
			return Vector2.ZERO
		return right * (-SHIFT if mirrored else SHIFT)
	return Vector2.ZERO


## Alt-mode's arrows for an inserter (alt_arrows.gd arrows_for: [kind, at, way]), its drop arrow on the
## lane a tie goes to. In place.
static func apply_alt(arrows: Array, world, x: Dictionary, pos: Vector2, dir: int, mirrored: bool) -> void:
	if not enabled:
		return
	var drop := drop_at("inserter", x, pos, dir, false)
	if drop == Vector2.INF:
		return
	var move := shift(world, drop, mirrored)
	if move == Vector2.ZERO:
		return
	for a in arrows:
		if a is Array and (a as Array).size() >= 2 and a[1] == drop:
			a[1] = drop + move
			return


## The marks marks_for made for it, its drop arrow moved: to the lane a tie goes to, and a flipped
## drill's to its mirrored drop. In place.
static func apply(marks: Array, world, type: String, x: Dictionary, pos: Vector2, dir: int, mirrored: bool) -> void:
	if not enabled:
		return
	var drawn := drop_at(type, x, pos, dir, false)
	if drawn == Vector2.INF:
		return
	var drop := drop_at(type, x, pos, dir, mirrored)
	var to := drop + shift(world, drop, mirrored)
	if to == drawn:
		return
	for m in marks:
		if m is Dictionary and str(m.get("k", "")) == "arrow" and m.get("at") == drawn:
			m["at"] = to
			return
