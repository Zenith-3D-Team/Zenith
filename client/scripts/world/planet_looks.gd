extends RefCounted
## How Space Age's planets change single entities' looks, without touching the records' pass: Gleba's
## plants at the size they have grown to (`pg`) and Aquilo's frozen machines white with frost, still
## and dark (`fz`). Everything here runs when a message brings a change; the chunks it touches are
## drawn again from the lists of their last build (world.gd redraw_view), nothing runs per frame.
##
## A plant's size goes into its instance's transform. A frozen machine leaves its model's MultiMesh
## for one beside it whose shader draws the frost (f3d_frost), as painted turrets have theirs.

const Switches := preload("res://scripts/switches.gd")
const Anim := preload("res://scripts/world/anim.gd")

## --plant-growth=off: every plant at full size.
static var growth_on := Switches.on("--plant-growth")
## --frozen-look=off: frozen machines look like warm ones.
static var frost_on := Switches.on("--frozen-look")

## [growth, height, width] of full size, read off Factorio's own plants at 0, 25, 50, 75 and 100 %: a
## low tuft for half its time, then a stem, all of its height only at the end.
const GROWTH_SIZES := [[0.0, 0.15, 0.45], [0.4, 0.17, 0.46], [0.5, 0.24, 0.5], [0.75, 0.6, 0.72], [1.0, 1.0, 1.0]]
## A chunk's plants are drawn again when one of them has grown by this share of its full height: every
## 12 seconds at most for the farm plants, whose growth takes five minutes.
const GROWTH_STEP := 1.0 / 16.0
## A plant just planted that no `pg` names for this long is too far away to be told of: full size.
## (The bridge may look for plants again only after 9 seconds: planets.lua EMPTY_TTL and a slowed `life`.)
const UNTOLD_MSEC := 10000
## The frosted MultiMeshes' key: [model, colour] as a painted one's, with this alpha.
const FROST_ALPHA := 0.5
## Frozen units told of by cell before their entity came are looked for again after this long: their cell may not be
## told of again for as long as nothing in it changes.
const MEET_SEC := 2.0
## `fz` reaches as far as the entities round the focus are told of; this near its edge (tiles) it may be behind.
const EDGE := 8.0
## Types whose state says a position to hold, not only whether they work: a frozen one keeps it.
const POSITION_TYPES := {"rocket-silo": true, "gate": true, "power-switch": true, "rail-signal": true, "rail-chain-signal": true}

var world: Node3D
var drawn_growth := {}  # a plant's position (Vector2, tiles) -> the growth it is drawn at (none: full size)
var _untold := {}  # position of a plant just planted -> Time.get_ticks_msec() then
var _looking := false  # a timer for _forget_untold runs
var frozen := {}  # unit -> true
var _unmet := {}  # frozen units whose entity isn't here yet
var _meeting := false  # a timer for _meet runs
var _told := {}  # frozen unit -> the state the bridge last sent for it, -1 for none
var updates := 0  # times a message was looked through (tests)


func reset() -> void:
	drawn_growth.clear()
	_untold.clear()
	frozen.clear()
	_unmet.clear()
	_told.clear()


static func size_at(growth: float) -> Vector2:
	for i in range(1, GROWTH_SIZES.size()):
		var b: Array = GROWTH_SIZES[i]
		if growth <= float(b[0]) or i == GROWTH_SIZES.size() - 1:
			var a: Array = GROWTH_SIZES[i - 1]
			var t := clampf((growth - float(a[0])) / (float(b[0]) - float(a[0])), 0.0, 1.0)
			return Vector2(lerpf(float(a[2]), float(b[2]), t), lerpf(float(a[1]), float(b[1]), t))
	return Vector2.ONE


# --- Plants ---------------------------------------------------------------------------------------

## `pg`: how far each plant near the character has grown, by position. One no longer told (too far
## away) stays as it was last drawn.
func heard_growth(growth: Dictionary) -> void:
	if not growth_on:
		return
	updates += 1
	for at: Vector2 in _untold.keys():
		if growth.has(at):
			_untold.erase(at)
	var changed := {}
	for at: Vector2 in growth:
		var g := float(growth[at])
		var was := float(drawn_growth.get(at, 1.0))
		if g != was and (absf(size_at(g).y - size_at(was).y) >= GROWTH_STEP or g >= 1.0):
			changed[world.chunk_of(at)] = true
	if changed.is_empty():
		return
	for at: Vector2 in growth:
		if changed.has(world.chunk_of(at)):
			if float(growth[at]) >= 1.0:
				drawn_growth.erase(at)
			else:
				drawn_growth[at] = float(growth[at])
	_draw_again(changed)


## A plant came while playing: planted just now, so it is a seedling until the next `pg` says more.
func planted(at: Vector2) -> void:
	if not growth_on:
		return
	drawn_growth[at] = 0.0
	_look_later()
	_untold[at] = Time.get_ticks_msec()


func plant_gone(at: Vector2) -> void:
	drawn_growth.erase(at)
	_untold.erase(at)


func _look_later() -> void:
	if not _looking and world.is_inside_tree():
		_looking = true
		world.get_tree().create_timer(UNTOLD_MSEC / 1000.0 + 0.1).timeout.connect(_forget_untold)


## The plants planted UNTOLD_MSEC ago or more that no `pg` has named are drawn full size again.
func _forget_untold() -> void:
	_looking = false
	var now := Time.get_ticks_msec()
	var changed := {}
	for at: Vector2 in _untold.keys():
		if now - int(_untold[at]) >= UNTOLD_MSEC:
			_untold.erase(at)
			drawn_growth.erase(at)
			changed[world.chunk_of(at)] = true
	_draw_again(changed)
	if not _untold.is_empty():
		_look_later()


## `xforms` of plants, each at its size (a new Array when any isn't full).
func grown(xforms: Array) -> Array:
	if drawn_growth.is_empty():
		return xforms
	var out := xforms
	for i in xforms.size():
		var xf: Transform3D = xforms[i]
		var g = drawn_growth.get(Vector2(xf.origin.x, xf.origin.z))
		if g == null:
			continue
		if is_same(out, xforms):
			out = xforms.duplicate()
		var size := size_at(float(g))
		out[i] = Transform3D(xf.basis * Basis.from_scale(Vector3(size.x, size.y, size.x)), xf.origin)
	return out


# --- Frozen machines ------------------------------------------------------------------------------

## `fz`: all the frozen units the bridge has told of. `moved`: only those that froze or thawed with this message (a
## cell's list, its hello flag `fzc`): nothing else is looked at, and one gone from it has thawed however far away it is.
## Without it (null: a bridge that sends one list of what is near the character) all are gone through, and one farther
## away than that list reaches stays frozen.
func heard_frozen(units: Dictionary, moved = null) -> void:
	if not frost_on:
		return
	updates += 1
	if moved != null:
		_heard_moved(units, moved)
		return
	if units.is_empty() and frozen.is_empty():
		return
	var changed := {}
	var now := units.duplicate()
	for unit in frozen:
		if units.has(unit):
			continue
		if _out_of_reach(unit):
			now[unit] = true
		else:
			_thaw(unit, changed)
	for unit in units:
		if not frozen.has(unit) or (_unmet.has(unit) and world.entities.has(unit)):
			_freeze(unit, changed)
	frozen = now
	_draw_again(changed)


## `moved`: an Array of units, or a Dictionary by unit.
func _heard_moved(units: Dictionary, moved) -> void:
	var changed := {}
	for unit in moved:
		if units.has(unit):
			if not frozen.has(unit):
				frozen[unit] = true
				_freeze(unit, changed)
		elif frozen.erase(unit):
			_thaw(unit, changed)
	_draw_again(changed)
	_meet()


## Those frozen before their entity was here: the ones that came meanwhile stand still now.
func _meet() -> void:
	var changed := {}
	for unit in _unmet.keys():
		if world.entities.has(unit):
			_freeze(unit, changed)
	_draw_again(changed)
	if not _unmet.is_empty() and not _meeting and world.is_inside_tree():
		_meeting = true
		world.get_tree().create_timer(MEET_SEC).timeout.connect(_meet_again)


func _meet_again() -> void:
	_meeting = false
	_meet()


func _out_of_reach(unit: int) -> bool:
	var rec = world.entities.get(unit)
	if rec == null:
		return false
	var away: Vector2 = (rec.pos - world.focus()).abs()
	return maxf(away.x, away.y) > world.focus_radius - EDGE


## The state a frozen unit is drawn in when the bridge says `state`: nothing works or glows, and what has a
## position (a switch on or off, a gate or silo door) keeps it.
func held_state(unit: int, state: int) -> int:
	_told[unit] = state
	var rec = world.entities.get(unit)
	var proto = world.protos.entity(rec.proto_id) if rec != null else null
	if proto != null and POSITION_TYPES.has(proto.type) and proto.type != "rocket-silo":
		return state
	if proto == null or proto.type == "rocket-silo":
		return 0 if state == 1 else state  # (1: a silo making parts, not one of its door's states)
	return Anim.SWITCHED_OFF


func _freeze(unit: int, changed: Dictionary) -> void:
	var rec = world.entities.get(unit)
	if rec == null:
		_unmet[unit] = true
	else:
		_unmet.erase(unit)
		changed[rec.chunk] = true
	if _told.has(unit):
		return  # (held since before its entity came)
	if world.working.has(unit):
		world.working[unit] = held_state(unit, int(world.working[unit]))
		return
	var proto = world.protos.entity(rec.proto_id) if rec != null else null
	if proto != null and not POSITION_TYPES.has(proto.type):  # (also what has no state: a roboport's beacon)
		_told[unit] = -1
		world.working[unit] = Anim.SWITCHED_OFF


func _thaw(unit: int, changed: Dictionary) -> void:
	_unmet.erase(unit)
	var rec = world.entities.get(unit)
	if rec != null:
		changed[rec.chunk] = true
	if _told.has(unit):
		if int(_told[unit]) < 0:
			world.working.erase(unit)
		else:
			world.working[unit] = int(_told[unit])
		_told.erase(unit)


## Takes the frozen ones out of a build's instances: [by_model, recs_by_model, painted, frosted], the
## last as `painted` ([model, colour] -> [transforms, records, parts]). The Dictionaries given are
## left as they are (a later build may use them again).
func split_frozen(by_model: Dictionary, recs_by_model: Dictionary, parts_by_model: Dictionary, painted: Dictionary) -> Array:
	var frosted := {}
	if frozen.is_empty():
		return [by_model, recs_by_model, painted, frosted]
	var models := by_model.duplicate()
	var recs := recs_by_model.duplicate()
	for model in by_model:
		var both := _split(by_model[model], recs_by_model[model])
		if both.is_empty():
			continue
		_keep_warm(models, model, both[0])
		_keep_warm(recs, model, both[1])
		_put_frosted(frosted, [model, Color(1.0, 1.0, 1.0, FROST_ALPHA)], both, parts_by_model[model])
	var paints := painted.duplicate()
	for key: Array in painted:
		var entry: Array = painted[key]
		var both := _split(entry[0], entry[1])
		if both.is_empty():
			continue
		if (both[0] as Array).is_empty():
			paints.erase(key)
		else:
			paints[key] = [both[0], both[1], entry[2]]
		_put_frosted(frosted, [key[0], Color(key[1], FROST_ALPHA)], both, entry[2])
	return [models, recs, paints, frosted]


static func _keep_warm(into: Dictionary, model, warm: Array) -> void:
	if warm.is_empty():
		into.erase(model)
	else:
		into[model] = warm


static func _put_frosted(frosted: Dictionary, key: Array, both: Array, parts: Array) -> void:
	if frosted.has(key):
		(frosted[key][0] as Array).append_array(both[2])
		(frosted[key][1] as Array).append_array(both[3])
	else:
		frosted[key] = [both[2], both[3], parts]


## [warm transforms, their records, frozen transforms, their records], or [] when none is frozen.
func _split(xforms: Array, recs: Array) -> Array:
	if recs.size() != xforms.size():
		return []
	var out := [[], [], [], []]
	for i in recs.size():
		var side := 2 if frozen.has(recs[i][0].unit) else 0
		(out[side] as Array).append(xforms[i])
		(out[side + 1] as Array).append(recs[i])
	return [] if (out[2] as Array).is_empty() else out


## The same for a far chunk's merge, which knows only places: takes the frozen machines' out of
## `groups` (Mesh -> transforms) and returns them.
func split_far(cv, groups: Dictionary) -> Dictionary:
	var out := {}
	if frozen.is_empty():
		return out
	var places := {}
	for rec in cv.entities.values():
		if frozen.has(rec.unit):
			var proto = world.protos.entity(rec.proto_id)
			if proto != null:
				places[(cv._model_transform(proto, rec) as Transform3D).origin] = true
	if places.is_empty():
		return out
	for mesh in groups.keys():
		var warm: Array = []
		var cold: Array = []
		for xf: Transform3D in groups[mesh]:
			(cold if places.has(xf.origin) else warm).append(xf)
		if not cold.is_empty():
			out[mesh] = cold
			_keep_warm(groups, mesh, warm)
	return out


func _draw_again(chunks: Dictionary) -> void:
	for c: Vector2i in chunks:
		var cv = world.chunks.get(c)
		if cv != null:
			cv.looks_rev += 1
			world.redraw_view(c)
