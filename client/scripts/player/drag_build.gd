extends RefCounted
## Building while the left button is held, as Factorio 2.x does it:
##   belts go along the line of the held belt's way through where the drag began, each facing the
##       held way (J25): dragged that way the line grows forward, dragged against it backwards (the
##       belts still face the held way, so a line can be built from its end). Going back over what
##       the drag built changes nothing (Factorio 2.0.61 removed such belts and 2.0.66 took that
##       back). A cursor off the line builds nothing; R while dragging turns the line at its last belt
##       towards the cursor (or a quarter round, Shift+R the other way, with the cursor on the line)
##       and builds out to the cursor, Factorio's "fast belt bending": going forward the last belt
##       turns the new way, going backwards it stays and the new belts flow into it. With "Smart belt
##       building" (Settings → Interface, on by default) an obstacle or a belt line crossing the way
##       is jumped with a pair of the belt's undergrounds once the cursor is past it and within the
##       underground's reach, the entrance upstream either way.
##       With "Lock belt building to straight line" off (Zenith's own; Factorio 2.x always locks)
##       belts follow the cursor and turn corners instead (the belt where the line turns points the
##       new way), holding their line while the mouse drifts less than TURN_SLACK tiles off it or
##       stays ahead within 45 degrees of it (I12); begun against the held way they go backwards
##       there too, the new belts flowing into the last at a corner.
##   pipes drag in a straight line and jump obstacles with a pair of pipes-to-ground;
##   walls follow the cursor's path tile by tile, round corners and in any shape (N5): no line lock,
##       which in Factorio is the belts' alone; a diagonal move fills its path as a staircase of
##       side-by-side tiles, so the wall stays joined (`--wall-drag=line`: along one line, as before);
##   electric poles follow the cursor's path at any angle (I13): when the cursor gets further than
##       the wire reaches from the last pole, the next goes on the furthest free spot of its path
##       still in reach of it (an existing pole the cursor crosses counts as the last one);
##   underground belts and pipes-to-ground go in pairs at their maximum reach: an entrance, its exit
##       as the cursor gets there (or the furthest free tile short of it), the next entrance on the
##       first free tile past it, and so on. The first piece waits for the line's direction, or for
##       the button to come up on a plain click, since it can't be turned reliably once built;
##   anything else is placed along the line, one footprint after another;
## and a faster belt (or anything of the same fast-replace kind) dragged over a line replaces it,
## which the mod's `build` does. Shift (or none to start with: the pipette's ghost cursor, or remote
## view) makes it all ghosts; a drag begun with items stays real and stops when they run out (I5:
## it used to turn into ghosts part way along).

const ProtoDB := preload("res://scripts/world/protos.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const VisualTurns := preload("res://scripts/world/visual_turns.gd")
const Predicted := preload("res://scripts/world/predicted.gd")
const UndergroundPairs := preload("res://scripts/world/underground_pairs.gd")
const RailBlocks := preload("res://scripts/player/rail_blocks.gd")
const Switches := preload("res://scripts/switches.gd")
const ActionSounds := preload("res://scripts/player/action_sounds.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const DIRS := {Vector2i(0, -1): 0, Vector2i(1, 0): 4, Vector2i(0, 1): 8, Vector2i(-1, 0): 12}
const UNDERGROUND_TYPES := ["underground-belt", "pipe-to-ground"]
## Following the cursor (lock off), a belt drag turns only once the cursor is this many tiles off
## its line (and not further ahead along it than it is off): a hand drifting a tile while dragging
## keeps the line straight.
const TURN_SLACK := 2
## N5: walls follow the cursor's path; `--wall-drag=line` holds them to one line as before.
static var walls_follow := not (Switches.has("--wall-drag=line"))
## Pipes follow the cursor's path; `--pipe-drag=line` holds them to one line as before.
static var pipes_follow := not (Switches.has("--pipe-drag=line"))
## Q5: Shift+LMB ghost placement sends forced build mode (`bm = 1`) and treats trees/rocks/plants
## (and cliffs once researched) as clearable; `--shift-ghost-decon=off` restores old ghost behavior.
static var shift_ghost_decon := Switches.on("--shift-ghost-decon")
## Q10: real builds carry stroke id `st` and fast-replace upgrades/downgrades defer undo to the
## bridge's `history.fast_replace`; `--undo-fast-replace=off` restores old client decon undo.
static var undo_fast_replace := Switches.on("--undo-fast-replace")
## Q22: exact world-space pole drag tracking and bridge reach checks; `--pole-drag-exact=off` keeps old tile-grid pole drag.
static var pole_drag_exact := Switches.on("--pole-drag-exact")
## Quality levels for electric pole wire reach bonus (+2 tiles per level).
const POLE_QUALITY_LEVEL := {"uncommon": 1, "rare": 2, "epic": 3, "legendary": 5}
## Fast-replace group fallback when `eprops` `x.fg` is absent (matches player_input.gd REPLACE_GROUPS).
const REPLACE_GROUPS := {"transport-belt": "belt", "underground-belt": "belt", "splitter": "belt",
	"pipe": "pipe", "pipe-to-ground": "pipe", "container": "container", "logistic-container": "container",
	"wall": "wall", "gate": "wall"}
## Cap stepped tiles per frame while preserving remaining drag path so fast drags don't spike.
const MAX_STEPS_PER_FRAME := 4

## player_input (world, hud, build_dir, _blocked, _remember); untyped to keep the scripts apart.
var pi: Node

var _active := false
var _item := ""
var _proto: ProtoDB.EntityProto = null
var _ghost := false
var _start := Vector2i.ZERO
## The line's axis once the cursor first moved off the start tile (Vector2i.ZERO before that).
var _axis := Vector2i.ZERO
## The tile last stepped onto (belts walk tile by tile to the cursor).
var _cur := Vector2i.ZERO
## The last tile built on, its direction, and whether anything was built yet.
var _last_built := Vector2i.ZERO
var _last_dir := 0
var _has_last := false
## An obstacle being jumped: the tile before it (where the entrance goes; going backwards the exit),
## the way things flow there, or none, and the way the drag goes.
var _gap_from := Vector2i.ZERO
var _gap_dir := -1
var _gap_step := Vector2i.ZERO
## Where the last piece of a line went (poles: the last pole; others: the last footprint).
var _line_last := Vector2i.ZERO
## Footprint lines: where the first one went (the cursor) and how many followed.
var _line_pos0 := Vector2.ZERO
var _line_k := 0
## Undergrounds: the first piece not sent yet, an entrance waiting for its exit and where it is, and
## how far along the line the drag has been (the cursor going back builds nothing).
var _first_waits := false
var _under_open := false
var _under_from := Vector2i.ZERO
var _under_along := 0
## Belts following the cursor: the way the line runs now (its first axis, then the way of its last
## corner).
var _heading := Vector2i.ZERO
## Belts: the way they flow (the held way; R turns it), and whether the line grows against it.
var _flow := Vector2i.ZERO
var _backward := false
## Belts on a locked line: where the line starts (the drag's start, or the belt R turned it at) and
## how far it has been built from there along the flow (ahead, >= 0) and against it (behind, <= 0).
var _line_from := Vector2i.ZERO
var _ahead := 0
var _behind := 0
## Poles: the tiles the cursor crossed since the last pole, in order (where the next may go).
var _path: Array[Vector2i] = []
## Q22: exact world-space center and wire reach of the last pole anchor during a pole drag.
var _pole_last_pos := Vector2.ZERO
var _pole_last_wire := 0.0
## Q12: original clicked tile so footprint drags anchored on an existing entity lock axis cleanly.
var _click_tile := Vector2i.ZERO
## Q10: monotonically increasing stroke id sent on real builds for grouped fast-replace undo.
var _stroke_id: int = randi() % 1000000000  # (from anywhere: not the last run's, which the bridge may remember)
## Walls following the cursor: the tiles this drag already built on (going back sends nothing).
var _walled := {}
## Out of items during a real drag: said once.
var _ran_out := false
## Commands sent during this drag, for tests: [cmd, ...].
var sent: Array = []
## Per-frame step cap state and queued waypoints for fast drags.
var _step_frame := -1
var _steps_in_frame := 0
var _queued_targets: Array[Vector2i] = []
var _pending_stop := false
var _pending_ground := Vector2.ZERO
var _last_rail_snap: Array = []
var _rail_start_ground := Vector2.ZERO
static var _bp_native: Object = null


static func _native() -> Object:
	if _bp_native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"BlueprintPreviewNative"):
		_bp_native = ClassDB.instantiate(&"BlueprintPreviewNative")
	return _bp_native


func _held_dir() -> int:
	if pi != null and pi.has_method("effective_build_dir"):
		return int(pi.effective_build_dir(_proto, _ghost))
	return int(pi.build_dir)


func _snap_rail_spot(at: Vector2, fallback_dir: int) -> Dictionary:
	if pi != null and pi.get("rail_blocks") != null and _proto != null and RailBlocks.is_rail_attachment(_proto.type):
		var eprops: Dictionary = pi.hud.ui.model.eprops if pi.hud != null else {}
		return pi.rail_blocks.snap_spot(pi.world, _proto, at, fallback_dir, _ghost, eprops)
	return {}


func begin(item: String, proto: ProtoDB.EntityProto, ground: Vector2, ghost: bool) -> void:
	_active = true
	_stroke_id += 1
	_item = item
	_proto = proto
	_ghost = ghost
	_start = Vector2i(floori(ground.x), floori(ground.y))
	_click_tile = _start
	_cur = _start
	_axis = Vector2i.ZERO
	_has_last = false
	_gap_dir = -1
	sent = []
	_under_open = false
	_under_along = 0
	_heading = Vector2i.ZERO
	var dir := _held_dir()
	_flow = _vec(dir)
	_backward = false
	_line_from = _start
	_ahead = 0
	_behind = 0
	_path.clear()
	_walled = {_start: true}
	_ran_out = false
	_queued_targets.clear()
	_pending_stop = false
	_pending_ground = Vector2.ZERO
	_last_rail_snap = []
	_rail_start_ground = Vector2.ZERO
	_first_waits = _under_reach() > 0
	if _proto != null and RailBlocks.is_rail_attachment(_proto.type):
		_rail_start_ground = ground
		var rb := _snap_rail_spot(ground, dir)
		if not rb.is_empty() and bool(rb.get("snapped", false)):
			var spos: Vector2 = rb["pos"]
			var sdir := int(rb["dir"])
			_last_rail_snap = [spos, sdir]
			_send_at(_item, spos, sdir)
			_last_dir = sdir
		else:
			_send_at(_item, ground, dir)
			_last_dir = dir
		_last_built = _start
		_has_last = true
		_line_last = _start
		_line_k = 0
		_line_pos0 = ground
		return
	if _proto.type == "electric-pole":
		# A pole two tiles wide is centred on a grid corner, up to a tile from the cursor's tile:
		# the line and its wire reach are measured from where it really stands.
		var size := _size_for(dir)
		_start = Vector2i(floori(pi._snap(ground.x, size.x)), floori(pi._snap(ground.y, size.y)))
		_cur = _start
		_click_tile = _start
		var start_pos := _aim(_start, size)
		var p0 := _pole_at(start_pos)
		if p0 == null:
			p0 = _pole_at(ground)
		if p0 != null:
			_pole_last_pos = p0.pos
			_pole_last_wire = _wire_of(p0)
		else:
			_pole_last_pos = start_pos
			_pole_last_wire = _held_pole_wire()
	# Q12: starting a footprint drag on an existing building of the same prototype anchors the line
	# to that building's exact center so dragged rows tile seamlessly with zero gap.
	var build_pos := ground
	var anchored_same := false
	if not _first_waits and pi != null and pi.world != null and _proto != null \
			and _proto.type != "transport-belt" and _proto.type != "electric-pole" \
			and _proto.type != "wall" and _proto.type != "pipe" and _proto.type != "heat-pipe" \
			and not UNDERGROUND_TYPES.has(_proto.type):
		var hit: WorldMirror.Rec = pi.world.pick(ground)
		if hit != null and not hit.extra.has("gh") and not hit.extra.has("hid") and hit.proto_id == _proto.id:
			build_pos = hit.pos
			_start = Vector2i(floori(build_pos.x), floori(build_pos.y))
			var hit_q := str(hit.extra.get("q", "normal"))
			if hit_q == "":
				hit_q = "normal"
			var held_q := str(pi.cursor_quality)
			if held_q == "":
				held_q = "normal"
			anchored_same = (not _ghost and hit_q == held_q and hit.dir == dir)
	# The first one goes exactly where a click puts it (the mod snaps it to the grid); clicking a belt
	# with another direction rotates/fast-replaces it to `dir`, while drag-crossing avoids perpendicular belts.
	if not _first_waits and not anchored_same:
		_send_at(_item, build_pos, dir)
		_last_built = _start
		_last_dir = dir
		_has_last = true
	else:
		_last_built = _start
		_last_dir = dir
		_has_last = true
	_line_last = _start
	_line_k = 0
	_line_pos0 = build_pos


func end() -> void:
	if _active:
		if _pending_stop or not _queued_targets.is_empty():
			update(_pending_ground, -1)
		if _first_waits and str(pi.cursor_item) == _item:
			_first_waits = false
			_send_at(_item, _line_pos0, _held_dir())  # a plain click: as held
	_queued_targets.clear()
	_pending_stop = false
	_last_rail_snap = []
	_rail_start_ground = Vector2.ZERO
	_active = false


func active() -> bool:
	return _active


## Called every frame while the button is held, with the cursor's ground point.
## When `max_steps > 0`, caps stepped tiles per process frame and preserves remaining path.
func update(ground: Vector2, max_steps := -1) -> void:
	if not _active:
		return
	if _proto != null and RailBlocks.is_rail_attachment(_proto.type):
		if ground.distance_squared_to(_rail_start_ground) < 0.25:
			return
		var rb := _snap_rail_spot(ground, _held_dir())
		if not rb.is_empty() and bool(rb.get("snapped", false)) and bool(rb.get("valid", false)):
			var spos: Vector2 = rb["pos"]
			var sdir := int(rb["dir"])
			var snap_key := [spos, sdir]
			if snap_key != _last_rail_snap:
				if _last_rail_snap.size() == 2 and ground.distance_squared_to(_last_rail_snap[0] as Vector2) <= ground.distance_squared_to(spos) + 0.0001:
					return
				_last_rail_snap = snap_key
				_rail_start_ground = ground
				_send_at(_item, spos, sdir)
		return
	var budget := 1 << 20
	if max_steps > 0:
		var frame := Engine.get_process_frames()
		if frame != _step_frame:
			_step_frame = frame
			_steps_in_frame = 0
		budget = maxi(0, max_steps - _steps_in_frame)
		if budget <= 0:
			_pending_stop = true
			_pending_ground = ground
			if (_proto.type == "wall" and walls_follow) or ((_proto.type == "pipe" or _proto.type == "heat-pipe") and pipes_follow) or (_proto.type == "transport-belt" and not locked()):
				_queue_path_target(Vector2i(floori(ground.x), floori(ground.y)))
			return
	if _proto.type == "electric-pole" and _wire() > 0.0:
		_pending_stop = false
		_follow_poles(ground)
		return
	var tile := Vector2i(floori(ground.x), floori(ground.y))
	if tile == _cur and not _pending_stop and _queued_targets.is_empty():
		return
	if _axis == Vector2i.ZERO and tile != _click_tile:
		var d := tile - _click_tile
		_axis = Vector2i(signi(d.x), 0) if absi(d.x) >= absi(d.y) else Vector2i(0, signi(d.y))
		if _cur != _start:
			_cur = _start
	if _proto.type == "wall" and walls_follow:
		_step_queued_path(tile, ground, budget, max_steps > 0, _follow_walls)
		return
	if (_proto.type == "pipe" or _proto.type == "heat-pipe") and pipes_follow:
		_step_queued_path(tile, ground, budget, max_steps > 0, _follow_pipes)
		return
	if _proto.type == "transport-belt":
		if locked():
			var res := _belt_line(tile, budget)
			if max_steps > 0:
				_steps_in_frame += int(res[0])
			if bool(res[1]):
				_pending_stop = false
				_cur = tile
			else:
				_pending_stop = true
				_pending_ground = ground
		else:
			_step_queued_path(tile, ground, budget, max_steps > 0, _follow)
	else:
		var res := _along_line(tile, budget)
		if max_steps > 0:
			_steps_in_frame += int(res[0])
		if bool(res[1]):
			_pending_stop = false
		else:
			_pending_stop = true
			_pending_ground = ground


func _queue_path_target(tile: Vector2i) -> void:
	if _queued_targets.is_empty():
		if tile != _cur:
			_queued_targets.append(tile)
	elif _queued_targets[_queued_targets.size() - 1] != tile:
		_queued_targets.append(tile)


func _step_queued_path(tile: Vector2i, ground: Vector2, budget: int, track_frame: bool, stepper: Callable) -> void:
	_queue_path_target(tile)
	var left := budget
	while not _queued_targets.is_empty() and left > 0:
		var target: Vector2i = _queued_targets[0]
		var res: Array = stepper.call(target, left)
		var used := int(res[0])
		var done := bool(res[1])
		left -= used
		if track_frame:
			_steps_in_frame += used
		if done:
			_queued_targets.remove_at(0)
		else:
			break
	if _queued_targets.is_empty():
		_pending_stop = false
	else:
		_pending_stop = true
		_pending_ground = ground


## Belts held to one line (Factorio 2.x; Settings' "Lock belt building to straight line").
static func locked() -> bool:
	return bool(Settings.get_value("interface", "lock_belt_straight"))


## Belts on a locked line: every tile from the line's built end to the cursor's place on the line,
## ahead along the flow or behind it (see the top of this file). Back within what is built: nothing.
## Returns [steps_used, finished].
func _belt_line(tile: Vector2i, budget := 1 << 20) -> Array:
	if _flow == Vector2i.ZERO:
		return [0, true]
	var used := 0
	var along := _along_flow(tile - _line_from)
	if along > _ahead:
		_side(false)
		while _ahead < along and used < budget:
			_ahead += 1
			used += 1
			_step_belt(_line_from + _flow * _ahead, _flow, _flow)
		return [used, _ahead >= along]
	elif along < _behind:
		_side(true)
		while _behind > along and used < budget:
			_behind -= 1
			used += 1
			_step_belt(_line_from + _flow * _behind, -_flow, _flow)
		return [used, _behind <= along]
	return [0, true]


## The line grows on its other side now: a jump in progress is dropped, and the last belt is that
## side's end.
func _side(backward: bool) -> void:
	if backward == _backward:
		return
	_backward = backward
	_gap_dir = -1
	_last_built = _line_from + _flow * (_behind if backward else _ahead)
	_last_dir = int(DIRS[_flow])


func _along_flow(v: Vector2i) -> int:
	return v.x * _flow.x + v.y * _flow.y


## Belts following the cursor: one tile at a time towards the cursor along the line's heading,
## turning a corner only once the cursor has clearly left the line (see TURN_SLACK and the top of
## this file). Begun against the held way, the belts face back along the drag.
## Returns [steps_used, done].
func _follow(target: Vector2i, budget := 1 << 20) -> Array:
	if _heading == Vector2i.ZERO:
		_heading = _axis
		_backward = _axis == -_flow
	var nat := _native()
	if nat == null:
		return [0, true]
	var res: Dictionary = nat.call("drag_belt_follow_steps", _cur, target, _heading, budget)
	var steps: Array = res.get("steps", [])
	for s in steps:
		var step: Vector2i = s
		_heading = step
		_step_belt(_cur + step, step, -step if _backward else step)
		_cur += step
	_heading = res.get("heading", _heading)
	return [int(res.get("used", 0)), bool(res.get("done", true))]


## The belt drag's next step for the cursor `d` tiles from the last belt, running along `heading`
## (backed by BlueprintPreviewNative).
static func follow_step(d: Vector2i, heading: Vector2i) -> Vector2i:
	var nat := _native()
	return nat.call("drag_follow_step", d, heading) if nat != null else Vector2i.ZERO


## R (Shift+R: `reverse`) while a belt drag is on: Factorio's fast belt bending. The line turns at its
## last belt towards the cursor `ground` (with the cursor on the line, a quarter round: clockwise,
## or the other way with Shift), and is built out to the cursor at once. Going forward the last belt
## turns the new way; going backwards it stays and the new belts flow into it. The held way follows.
## False when no belt drag is on (R turns the held item as ever).
func rotate(reverse: bool, ground: Vector2) -> bool:
	if not _active or _proto == null or _proto.type != "transport-belt" or _flow == Vector2i.ZERO:
		return false
	var corner := _last_built if _has_last else _start
	var step := -_flow if _backward else _flow
	var tile := Vector2i(floori(ground.x), floori(ground.y))
	var side := Vector2i(-step.y, step.x)  # clockwise of the way the line grows (y is south)
	var off := (tile - corner).x * side.x + (tile - corner).y * side.y
	var turned: Vector2i
	if off != 0:
		turned = side * signi(off)
	else:
		turned = -side if reverse else side
	_flow = -turned if _backward else turned
	var dir := int(DIRS[_flow])
	pi.build_dir = dir
	_gap_dir = -1
	if not _backward:
		_place(corner, dir)  # the corner points the new way
	_last_built = corner
	_last_dir = dir
	_has_last = true
	_line_from = corner
	_ahead = 0
	_behind = 0
	_cur = corner
	_heading = turned
	_axis = turned
	_queued_targets.clear()
	_pending_stop = false
	update(ground)
	return true


func _build_mode() -> int:
	if _ghost and pi._lmb_super:
		return 2
	if _ghost and pi._lmb_shift and shift_ghost_decon:
		return 1
	return 0


func _wire() -> float:
	return float(pi.hud.ui.model.eprops.get(_proto.id, {}).get("wire", 0.0))


func _wire_for(proto_id: int, quality: String) -> float:
	var w := float(pi.hud.ui.model.eprops.get(proto_id, {}).get("wire", 0.0))
	if w <= 0.0:
		return 0.0
	return w + 2.0 * float(POLE_QUALITY_LEVEL.get(quality, 0))


func _held_pole_wire() -> float:
	return _wire_for(_proto.id, str(pi.cursor_quality)) if _proto != null else 0.0


func _wire_of(rec: WorldMirror.Rec) -> float:
	if rec == null:
		return 0.0
	return _wire_for(rec.proto_id, str(rec.extra.get("q", "normal")))


## Q22: returns the real (non-ghost, non-hidden) electric pole whose selection box contains `at`, or null.
func _pole_at(at: Vector2) -> WorldMirror.Rec:
	if pi == null or pi.world == null:
		return null
	var probe := Rect2(at - Vector2(0.01, 0.01), Vector2(0.02, 0.02))
	var best: WorldMirror.Rec = null
	var best_d := INF
	for r: WorldMirror.Rec in pi.world.entities_overlapping(probe):
		if r.extra.has("gh") or r.extra.has("hid"):
			continue
		var p: ProtoDB.EntityProto = pi.world.protos.entity(r.proto_id)
		if p == null or p.type != "electric-pole":
			continue
		var box := WorldMirror.selection_rect(p, r.pos, r.dir)
		if box.has_point(at):
			var d := r.pos.distance_squared_to(at)
			if d < best_d:
				best_d = d
				best = r
	return best


func _can_place_pole(p: Vector2i, size: Vector2i) -> bool:
	var pos := _aim(p, size)
	if absf(pos.x - _pole_last_pos.x) < float(size.x) - 0.01 and absf(pos.y - _pole_last_pos.y) < float(size.y) - 0.01:
		return false
	if pi._blocked(_proto, pos, size, false, _build_mode()):
		return false
	if pi._on_void(pos, size):
		return false
	if not _ghost and not pi._in_reach(pos, size):
		return false
	return true


## Poles: the cursor's path is kept tile by tile (a fast mouse fills the tiles between frames), and
## whenever its newest tile is out of the wire's reach of the last pole, a pole goes on the furthest
## tile of the path that is in reach, free and not on the last pole. A pole the cursor crosses
## becomes the last one.
func _pole_blocked(at: Vector2, size: Vector2i) -> bool:
	return pi._blocked(_proto, at, size, false, _build_mode())


func _follow_poles(ground: Vector2) -> void:
	var dir := _held_dir()
	var size := _size_for(dir)
	var tile := Vector2i(floori(pi._snap(ground.x, size.x)), floori(pi._snap(ground.y, size.y)))
	var nat := _native()
	if nat == null:
		return
	if not pole_drag_exact:
		if tile == _cur:
			return
		var interp_old: Array = nat.call("drag_pole_interp", _cur, tile)
		for p in interp_old:
			_path.append(p)
		_cur = tile
		var reach := floorf(_wire())
		var is_pole_cb := Callable(self, &"_is_pole")
		var blocked_cb := Callable(self, &"_pole_blocked")
		var guard := 0
		while not _path.is_empty() and guard < 32:
			guard += 1
			var res_old: Dictionary = nat.call("drag_pole_eval", _path, _line_last, size, reach, is_pole_cb, blocked_cb)
			var act_old := str(res_old.get("action", "none"))
			if act_old == "none":
				return
			if act_old == "reset":
				_line_last = res_old["line_last"]
				_path.clear()
				return
			var at_old: Vector2i = res_old["at"]
			_place(at_old, dir)
			_line_last = at_old
			_path = _path.slice(int(res_old["slice_from"]))
		return
	if tile == _cur:
		if _path.is_empty():
			return
	else:
		var interp: Array = nat.call("drag_pole_interp", _cur, tile)
		for p in interp:
			_path.append(p)
		if _path.size() > 512:
			_path = _path.slice(_path.size() - 512)
		_cur = tile
	var held_wire := _held_pole_wire()
	var pole_at_cb := Callable(self, &"_pole_at")
	var can_place_cb := Callable(self, &"_can_place_pole")
	var guard := 0
	while not _path.is_empty() and guard < 32:
		guard += 1
		var res: Dictionary = nat.call("drag_pole_eval", _path, _line_last, size, held_wire,
			pole_at_cb, can_place_cb, true, _pole_last_pos, _pole_last_wire)
		var act := str(res.get("action", "none"))
		if act == "none":
			return
		if act == "relink":
			var existing: WorldMirror.Rec = res["existing"]
			_pole_last_pos = existing.pos
			_pole_last_wire = _wire_of(existing)
			_line_last = res["line_last"]
			_path.clear()
			return
		var at: Vector2i = res["at"]
		var sent_before := sent.size()
		_place(at, dir)
		if sent.size() == sent_before:
			return
		_pole_last_pos = _aim(at, size)
		_pole_last_wire = held_wire
		_line_last = at
		_path = _path.slice(int(res["slice_from"]))


## Walls: staircase along whichever axis has further to go (backed by BlueprintPreviewNative).
func _follow_walls(target: Vector2i, budget := 1 << 20) -> Array:
	var nat := _native()
	if nat == null:
		return [0, true]
	var res: Dictionary = nat.call("drag_wall_path", _cur, target, budget, _walled)
	_cur = res["cur"]
	var dir := _held_dir()
	for t in (res.get("place_tiles", []) as Array):
		_place(t, dir)
	return [int(res.get("used", 0)), bool(res.get("done", true))]


## Pipes and heat-pipes: follow the cursor's path tile by tile without locking to a straight line
## (Bug #8), while jumping obstacles with pipes-to-ground when moving along a cardinal run.
## Returns [steps_used, done].
func _follow_pipes(target: Vector2i, budget := 1 << 20) -> Array:
	var nat := _native()
	if nat == null:
		return [0, true]
	var steps: Array = nat.call("drag_pipe_steps", _cur, target, budget)
	var used := steps.size()
	for pair in steps:
		var pa: Array = pair
		_cur = pa[0]
		var step: Vector2i = pa[1]
		var dir := int(DIRS.get(step, int(pi.build_dir)))
		if _walled.has(_cur):
			_gap_dir = -1
			continue
		_step_pipe(_cur, dir, step)
	return [used, _cur == target or used >= 256]


## A wall drag's next step towards a cursor `d` tiles away (backed by BlueprintPreviewNative).
static func wall_step(d: Vector2i) -> Vector2i:
	var nat := _native()
	return nat.call("drag_wall_step", d) if nat != null else Vector2i.ZERO


static func _overlaps(a: Vector2i, b: Vector2i, size: Vector2i) -> bool:
	var nat := _native()
	return bool(nat.call("drag_overlaps", a, b, size)) if nat != null else false


## Straight-line entities: the cursor projected on the first line.
## Returns [steps_used, finished].
func _along_line(tile: Vector2i, budget := 1 << 20) -> Array:
	var along := (tile - _start).x * _axis.x + (tile - _start).y * _axis.y
	var target := _start + _axis * along
	if along < 0:
		return [0, true]  # Factorio doesn't build back past where the drag started
	var nat := _native()
	if nat == null:
		return [0, true]
	var dir := int(DIRS.get(_axis, int(pi.build_dir)))
	var res: Dictionary = nat.call("drag_line_steps", _cur, target, _axis, budget)
	for nxt in (res.get("steps", []) as Array):
		var next: Vector2i = nxt
		match _proto.type:
			"pipe", "heat-pipe":
				_step_pipe(next, dir, next - _cur)
			"electric-pole":
				_step_pole(next)
			"underground-belt", "pipe-to-ground":
				_step_under(next, dir)
			_:
				_step_footprint(next, dir)
		_cur = next
	return [int(res.get("used", 0)), bool(res.get("done", true))]


## One belt of a drag at `next`, the drag going `step` and the belt facing `flow` (the same way going
## forward, the other way going backwards).
func _step_belt(next: Vector2i, step: Vector2i, flow: Vector2i) -> void:
	var dir := int(DIRS[flow])
	pi.build_dir = dir
	if _gap_dir >= 0:
		_continue_gap(next, dir, _under_item("b"), step)
		return
	# Going forward the line turns: the belt where it turns points the new way (Factorio's corner).
	# Going backwards the new belt flows into it as it is.
	if step == flow and _has_last and _last_dir != dir and _last_built == next - step:
		_place(_last_built, dir)
	if _obstacle(next, dir):
		if bool(Settings.get_value("interface", "smart_belt_building")) and _under_item("b") != "" and _has_last:
			_gap_from = _last_built
			_gap_dir = dir
			_gap_step = step
		return
	_place(next, dir)


func _step_pipe(next: Vector2i, dir: int, step := Vector2i.ZERO) -> void:
	if step == Vector2i.ZERO:
		step = _vec(dir)
	if _gap_dir >= 0:
		if dir == _gap_dir and step == _gap_step:
			_continue_gap(next, dir, _under_item("p"), step)
			return
		_gap_dir = -1
	if _obstacle(next, dir):
		if _under_item("p") != "" and _has_last:
			_gap_from = _last_built
			_gap_dir = dir
			_gap_step = step
		return
	_place(next, dir)


## Past the obstacle: an underground (pipe-to-ground) pair when the free tile is within reach, the
## entrance replacing the last piece before it (going backwards the exit does, the entrance going
## past the obstacle, upstream).
func _continue_gap(next: Vector2i, dir: int, under_item: String, step: Vector2i) -> void:
	if dir != _gap_dir or step != _gap_step:
		_gap_dir = -1
		return
	if _obstacle(next, dir):
		return
	var under_proto: ProtoDB.EntityProto = pi.world.protos.placed_entity(under_item)
	var reach := 0
	if under_proto != null:
		reach = int(pi.hud.ui.model.eprops.get(under_proto.id, {}).get("under", 0.0))
	var dist := absi((next - _gap_from).x) + absi((next - _gap_from).y)
	_gap_dir = -1
	if under_proto == null or dist > reach:
		_place(next, dir)  # too far for the underground: the line starts again past it
		return
	if under_proto.type == "pipe-to-ground":
		# A pipe-to-ground's direction is its above-ground connection: back along the line at the
		# entrance, forward at the exit (checked in 2.1.23).
		_send(under_item, _gap_from, posmod(dir + 8, 16))
		_send(under_item, next, dir)
		_walled[next] = true
	elif step == _vec(dir):
		# The mod makes the second of a pair the exit (both face the way items go).
		_send(under_item, _gap_from, dir)
		_send(under_item, next, dir)
	else:
		# Going backwards the entrance is past the obstacle: sent first, so the one before it is the exit.
		_send(under_item, next, dir)
		_send(under_item, _gap_from, dir)
	_last_built = next
	_last_dir = dir
	_has_last = true


func _step_pole(next: Vector2i) -> void:
	var wire := float(pi.hud.ui.model.eprops.get(_proto.id, {}).get("wire", 0.0))
	if wire <= 0.0:
		_step_footprint(next, int(pi.build_dir))
		return
	var dir := int(pi.build_dir)
	var size := _size_for(dir)
	if _is_pole(_aim(next, size)):
		_line_last = next  # the wire goes on from a pole already standing on the line
		return
	if Vector2(next - _line_last).length() > floorf(wire):
		# Past the reach: the pole goes on the furthest free tile back towards the last one, not
		# overlapping it.
		var span := absi(_axis.x) * size.x + absi(_axis.y) * size.y
		var back := next - _axis
		var bm := _build_mode()
		while _along(back - _line_last) >= span and pi._blocked(_proto, _aim(back, size), size, false, bm):
			back -= _axis
		if _along(back - _line_last) >= span:
			_place(back, dir)
			_line_last = back


## Undergrounds, one tile of the drag at a time (see the top of this file).
func _step_under(next: Vector2i, dir: int) -> void:
	var reach := _under_reach()
	if reach <= 0:
		_step_footprint(next, dir)
		return
	if _first_waits:
		_first_waits = false
		_entrance(_start, dir)
	var along := _along(next - _start)
	if along <= _under_along:
		return
	_under_along = along
	if not _under_open:
		if not _under_in_way(next):
			_entrance(next, dir)
		return
	if _along(next - _under_from) < reach:
		return
	var exit := next
	while exit != _under_from and _under_in_way(exit):
		exit -= _axis
	_under_open = false  # nowhere for an exit: the entrance stays alone and the line starts again
	if exit != _under_from:
		# The mod makes the second of a pair the exit; a pipe-to-ground's direction is its
		# above-ground connection, forward at the exit (see _continue_gap).
		_send(_item, exit, dir)
		_last_built = exit
		_last_dir = dir


func _entrance(tile: Vector2i, dir: int) -> void:
	if _proto.type == "underground-belt":
		pi.build_dir = dir
		_send(_item, tile, dir)
	else:
		_send(_item, tile, posmod(dir + 8, 16))  # connected back along the line
	_under_open = true
	_under_from = tile
	_last_built = tile
	_last_dir = dir


func _under_reach() -> int:
	if not UNDERGROUND_TYPES.has(_proto.type):
		return 0
	return int(pi.hud.ui.model.eprops.get(_proto.id, {}).get("under", 0.0))


## In the way of an underground piece: what player_input's build check calls blocked, but for the
## belt or pipe it would fast-replace.
func _under_in_way(tile: Vector2i) -> bool:
	var at := _aim(tile, Vector2i.ONE)
	if not pi._blocked(_proto, at, Vector2i.ONE, false, _build_mode()):
		return false
	var r: WorldMirror.Rec = pi.world.pick(at)
	if r == null:
		return true
	var p: ProtoDB.EntityProto = pi.world.protos.entity(r.proto_id)
	return p == null or p.type != ("transport-belt" if _proto.type == "underground-belt" else "pipe")


func _is_pole(at: Vector2) -> bool:
	var r: WorldMirror.Rec = pi.world.pick(at)
	if r == null or r.extra.has("gh"):
		return false
	var p: ProtoDB.EntityProto = pi.world.protos.entity(r.proto_id)
	return p != null and p.type == "electric-pole"


## How many tiles along the line's axis `v` reaches.
func _along(v: Vector2i) -> int:
	return v.x * _axis.x + v.y * _axis.y


func _size_for(dir: int) -> Vector2i:
	var nat := _native()
	return nat.call("drag_size_for", _proto.tile_size, dir) if nat != null else _proto.tile_size


func _step_footprint(next: Vector2i, dir: int) -> void:
	var size := _size_for(dir)
	var span := maxi(1, absi(_axis.x) * size.x + absi(_axis.y) * size.y)
	var along := (next - _start).x * _axis.x + (next - _start).y * _axis.y
	while (_line_k + 1) * span <= along:
		_line_k += 1
		_send_at(_item, _line_pos0 + Vector2(_axis * span * _line_k), _held_dir())


static func _vec(dir: int) -> Vector2i:
	for v in DIRS:
		if DIRS[v] == dir:
			return v
	return Vector2i.ZERO


## The belt's or pipe's own underground ("b" / "p" in `iuse`) if the character has some, or "".
func _under_item(kind: String) -> String:
	var u: Dictionary = pi.hud.ui.model.item_uses.get(_item, {})
	var under := str(u.get(kind, ""))
	if under == "" or (not _ghost and pi.items_left(under) <= 0):
		return ""
	return under


## An existing non-ghost transport-belt standing perpendicular to `dir` at `pos` (Bug #17).
func _perpendicular_belt_rec(pos: Vector2, dir: int) -> WorldMirror.Rec:
	if _proto == null or _proto.type != "transport-belt" or pi == null or pi.world == null:
		return null
	var r: WorldMirror.Rec = pi.world.pick(pos)
	if r == null or r.extra.has("gh"):
		return null
	var p: ProtoDB.EntityProto = pi.world.protos.entity(r.proto_id)
	if p != null and p.type == "transport-belt" and (r.dir % 8) != (dir % 8):
		return r
	return null


## In the way of the line: what player_input's build check calls blocked, and for belts any
## perpendicular belt crossing the line regardless of smart_belt_building (Bug #17).
func _obstacle(tile: Vector2i, dir: int) -> bool:
	var pos := Vector2(tile) + Vector2(0.5, 0.5)
	if pi._blocked(_proto, pos, Vector2i.ONE, false, _build_mode()):
		return true
	if _perpendicular_belt_rec(pos, dir) != null:
		return true
	return false


func _place(tile: Vector2i, dir: int) -> void:
	_send(_item, tile, dir, _size_for(dir))
	if _proto != null and _proto.type in ["wall", "pipe", "heat-pipe"]:
		_walled[tile] = true
	_last_built = tile
	_last_dir = dir
	_has_last = true


func _send(item: String, tile: Vector2i, dir: int, size := Vector2i.ONE) -> void:
	_send_at(item, _aim(tile, size), dir)


## The mod snaps to the grid: aim at the footprint's centre (backed by BlueprintPreviewNative).
static func _aim(tile: Vector2i, size: Vector2i) -> Vector2:
	var nat := _native()
	return nat.call("drag_aim", tile, size) if nat != null else Vector2(tile) + Vector2(0.5, 0.5)


func _send_at(item: String, at: Vector2, dir: int) -> void:
	# J9: rounded down, so the mod snaps it where the preview stood (player_input.gd wire).
	var cmd := {"t": "build", "item": item, "x": pi.wire(at.x), "y": pi.wire(at.y), "d": dir}
	if _ghost:
		cmd["ghost"] = 1
		if pi._lmb_super:
			cmd["bm"] = 2
		elif pi._lmb_shift and shift_ghost_decon:
			cmd["bm"] = 1
	elif (pi.items_left(item) <= 0) if Predicted.spend_fix else (pi.hud.count_of(item) == 0 and item == _item):
		# A real drag that ran out (I5): it stops, as Factorio's does, instead of going on in ghosts.
		# L2: out means none left once the builds sent and not yet gone from the inventory shown are
		# counted (predicted.gd spend), so nothing past what the hand holds is sent or drawn. (An
		# underground pair's other item, `item` != `_item`, was checked by _under_item.)
		if not _ran_out and item == _item:
			_ran_out = true
			ActionSounds.refuse(pi.hud, "You have no %s" % item)
		return
	if _ghost or undo_fast_replace:  # (a drag of ghosts is one undo entry on the bridge)
		cmd["st"] = _stroke_id
	if pi._lmb_super:
		cmd["sf"] = 1  # Ctrl+Shift: super-forced, what's in the way is marked for deconstruction
	if pi.build_mirror:
		cmd["m"] = 1
	if pi.cursor_quality != "normal":
		cmd["q"] = pi.cursor_quality
	if not _ghost and item == str(pi.cursor_item):
		# L7: built out of the held stack's own slot, as Factorio builds from the cursor; once the
		# builds sent have used it up, out of the stack the cursor refills from (factorio_ui.gd).
		var hs: int = pi.hud.ui.build_slot()
		if hs > 0:
			cmd["hs"] = hs
	Bridge.send(pi.avatar.with_tick(cmd) if pi.avatar != null else cmd)
	sent.append(cmd)
	var proto: ProtoDB.EntityProto = pi.world.protos.placed_entity(item)
	var is_under := proto != null and UndergroundPairs.is_underground(proto.type)
	var under_pos := Vector2(pi._snap(at.x, 1), pi._snap(at.y, 1)) if is_under else Vector2.ZERO
	var check_cache := {}
	var will_place_under := is_under and _can_place_under(proto, under_pos, _ghost, check_cache)
	var look := _look_turned(item, dir)
	if not cmd.has("ghost"):
		# A fast replace is the bridge's to remember (undo_fast_replace); else only what is really new, as the
		# client's world has it before this build's own prediction: undo takes a remembered build down.
		var replaces := _is_fast_replace(proto, at, dir)
		if (not undo_fast_replace) if replaces else _puts_down_new(proto, at, dir, check_cache):
			pi._remember({"do": "build", "item": item, "x": at.x, "y": at.y, "d": dir})
		_spend(item, at, dir, check_cache)
		_predict_clear(item, at, dir, check_cache)
		_predict(item, at, dir, look != null, check_cache)
	var on_map = pi.get("map_plan")
	if look != null and not (on_map != null and bool(on_map.elsewhere)):  # (this surface's buildings turn for the look only)
		# K21: the game puts it down unturned (real or ghost); it keeps the cursor's turn once its `add` comes.
		VisualTurns.expect(look.id, Vector2(pi._snap(at.x, look.tile_size.x), pi._snap(at.y, look.tile_size.y)), dir)
	if will_place_under and pi.predicted != null:
		_record_sent_under(proto, under_pos, dir, _ghost)
	# Placing a pipe-to-ground flips the held cursor 180 degrees to face its connecting end.
	if will_place_under and _proto != null and _proto.type == "pipe-to-ground" and item == _item:
		pi.build_dir = posmod(dir + 8, 16)


func _xprops_of(proto_id: int) -> Dictionary:
	if pi == null or pi.hud == null or pi.hud.ui == null or pi.hud.ui.model == null:
		return {}
	var e = pi.hud.ui.model.eprops.get(proto_id)
	return e.get("x", {}) if e is Dictionary else {}


## Q10: true when a real build of `proto` at `at` will fast-replace an existing real entity of a
## matching fast_replaceable_group whose prototype id or quality differs from the held build.
func _is_fast_replace(proto: ProtoDB.EntityProto, at: Vector2, dir: int) -> bool:
	if proto == null or pi == null or pi.world == null:
		return false
	var size := _snapped_size(proto, dir)
	var pos := Vector2(pi._snap(at.x, size.x), pi._snap(at.y, size.y))
	var area := Rect2(pos - Vector2(size) * 0.5, Vector2(size)).grow(-0.05)
	if area.size.x <= 0.0 or area.size.y <= 0.0:
		return false
	var held_x := _xprops_of(proto.id)
	var held_fg := str(held_x.get("fg", ""))
	var held_group := str(REPLACE_GROUPS.get(proto.type, "")) if held_fg == "" else ""
	var held_q := str(pi.cursor_quality)
	if held_q == "":
		held_q = "normal"
	for r: WorldMirror.Rec in pi.world.entities_overlapping(area):
		if r.extra.has("gh") or r.extra.has("hid"):
			continue
		var other: ProtoDB.EntityProto = pi.world.protos.entity(r.proto_id)
		if other == null or other.type in ["entity-ghost", "tile-ghost", "resource"]:
			continue
		var type_compat := other.type == proto.type \
			or ((other.type == "container" or other.type == "logistic-container") \
				and (proto.type == "container" or proto.type == "logistic-container"))
		if not type_compat:
			continue
		var other_fg := str(_xprops_of(other.id).get("fg", ""))
		var same_group := held_fg != "" and held_fg == other_fg
		if not same_group and held_fg == "" and other_fg == "":
			same_group = (held_group != "" and str(REPLACE_GROUPS.get(other.type, "")) == held_group) \
				or (other.type == proto.type and (other.tile_size == proto.tile_size \
					or (other.tile_size.x == proto.tile_size.y and other.tile_size.y == proto.tile_size.x)))
		if not same_group:
			continue
		var belt_group := held_fg == "transport-belt" or held_group == "belt"
		if not belt_group:
			var same_size := other.tile_size == proto.tile_size \
				or (other.tile_size.x == proto.tile_size.y and other.tile_size.y == proto.tile_size.x)
			if not same_size or r.pos.distance_to(pos) >= 0.75:
				continue
		var other_q := str(r.extra.get("q", "normal"))
		if other_q == "":
			other_q = "normal"
		if other.id != proto.id or other_q != held_q:
			return true
	return false


## Whether a real build of `proto` puts something down where nothing stood: not out of reach or in empty space, no
## entity of its type on that spot (the same one again only turns it, if anything), and nothing in its way. Crossing
## rails are new, and what rails and rolling stock stand on is not in their way. It errs towards false (an entry
## less), as for a build over remains whose box the client takes as solid.
func _puts_down_new(proto: ProtoDB.EntityProto, at: Vector2, dir: int, check_cache := {}) -> bool:
	if proto == null:
		return true
	var size := _snapped_size(proto, dir)
	var pos := Vector2(pi._snap(at.x, size.x), pi._snap(at.y, size.y))
	if not pi._in_reach(pos, size) or _cached_void(check_cache, pos, size):
		return false
	var rail: bool = pi.RAIL_TYPES.has(proto.type)
	var area := Rect2(pos - Vector2(size) * 0.5, Vector2(size)).grow(-0.05)
	for r: WorldMirror.Rec in pi.world.entities_overlapping(area):
		var other: ProtoDB.EntityProto = pi.world.protos.entity(r.proto_id)
		if r.extra.has("gh") or r.extra.has("hid") or other == null or other.type != proto.type:
			continue
		if r.pos.distance_to(pos) < 0.75 and (not rail or r.dir == dir):
			return false
	return rail or pi.ROLLING_STOCK.has(proto.type) or not _cached_blocked(check_cache, proto, pos, size, false)


func _cached_blocked(cache: Dictionary, proto: ProtoDB.EntityProto, pos: Vector2, size: Vector2i, replacing: bool, mode := 0) -> bool:
	var key := [proto.id, pos, size, replacing, mode]
	if not cache.has(key):
		cache[key] = pi._blocked(proto, pos, size, replacing, mode)
	return bool(cache[key])


func _cached_void(cache: Dictionary, pos: Vector2, size: Vector2i) -> bool:
	var key := ["void", pos, size]
	if not cache.has(key):
		cache[key] = pi._on_void(pos, size)
	return bool(cache[key])


## The building `item` places, when it is one Factorio can't turn (a furnace, a chest, a lab:
## visual_turns.gd) and the cursor has it turned: R turned the preview, so it is built turned for
## the look (K21). Null otherwise; those Factorio turns get the direction from the game.
func _look_turned(item: String, dir: int) -> ProtoDB.EntityProto:
	if posmod(dir, 16) == 0:
		return null
	var proto: ProtoDB.EntityProto = pi.world.protos.placed_entity(item)
	if proto == null:
		return null
	var x: Dictionary = pi.hud.ui.model.eprops.get(proto.id, {}).get("x", {})
	return proto if VisualTurns.eligible(proto, x) else null


## L2: a real build sent spends one of the item until the inventory shown has lost it
## (predicted.gd), where the client's own check says the game will take it: within the bridge's
## reach, not in the way (a build the game refuses spends nothing, and isn't counted against what
## is left).
func _spend(item: String, at: Vector2, dir: int, check_cache := {}) -> void:
	if pi.predicted == null or not Predicted.spend_fix:
		return
	var proto: ProtoDB.EntityProto = pi.world.protos.placed_entity(item)
	if proto == null:
		return
	var size := _snapped_size(proto, dir)
	at = Vector2(pi._snap(at.x, size.x), pi._snap(at.y, size.y))
	var reach: bool = pi._in_reach(at, size)
	if not reach or _cached_blocked(check_cache, proto, at, size, false) or _cached_void(check_cache, at, size):
		return
	pi.predicted.spend(item, proto, at)


static func _snapped_size(proto: ProtoDB.EntityProto, dir: int) -> Vector2i:
	var nat := _native()
	return nat.call("drag_size_for", proto.tile_size, dir) if nat != null else proto.tile_size


## Whether an underground (real or ghost) sent at `pos` will place a piece there, rather than
## being blocked, out of reach, or clicking an entity/ghost of the same prototype already at `pos`.
func _can_place_under(proto: ProtoDB.EntityProto, pos: Vector2, ghost: bool, check_cache := {}) -> bool:
	if proto == null or pi == null or pi.world == null:
		return false
	if pi.hud != null and pi.hud.ui != null and pi.hud.ui.model != null and pi.hud.ui.model.cant_build_reason(proto.id) != "":
		return false
	if _cached_void(check_cache, pos, Vector2i.ONE):
		return false
	if not ghost and not pi._in_reach(pos, Vector2i.ONE):
		return false
	var bm := 2 if (ghost and pi._lmb_super) else (1 if (ghost and pi._lmb_shift and shift_ghost_decon) else 0)
	if bm < 2 and _cached_blocked(check_cache, proto, pos, Vector2i.ONE, true, bm):
		return false
	var existing: WorldMirror.Rec = pi.world.pick(pos)
	if existing != null and existing.pos.distance_squared_to(pos) < 0.01:
		if existing.proto_id == proto.id or (existing.extra.has("gh") and int(existing.extra["gh"]) == proto.id):
			return false
	if pi.predicted != null:
		for s: WorldMirror.Rec in pi.predicted.sent_undergrounds():
			if s.proto_id == proto.id and s.pos.distance_squared_to(pos) < 0.01:
				return false
	return true


func _record_sent_under(proto: ProtoDB.EntityProto, pos: Vector2, dir: int, ghost: bool) -> void:
	var reach: int = pi._under_reach(proto)
	var sent_u: Array = pi.predicted.sent_undergrounds()
	var join := UndergroundPairs.held_join(pi.world, proto, pos, dir, reach, sent_u)
	pi.predicted.sent_underground(proto, pos, dir, join.is_empty() or bool(join["far"]), ghost)


## M2: an underground (pipe-to-ground) completing a pair over a plain run of belts (pipes): the game mines the run with
## the build, so it is hidden at once (predicted.gd clear_run), as the cursor marked it (underground_pairs.gd
## cleared); shown again if the game keeps it. Only where the client's own check says the build goes (in reach); the
## run is looked for before this build's own entity is in the world, as the cursor saw it.
func _predict_clear(item: String, at: Vector2, dir: int, check_cache := {}) -> void:
	if _ghost or pi.predicted == null or pi.hud.ui.remote or not UndergroundPairs.clear_on:
		return
	var proto: ProtoDB.EntityProto = pi.world.protos.placed_entity(item)
	if proto == null or not UndergroundPairs.is_underground(proto.type):
		return
	var size := _snapped_size(proto, dir)
	at = Vector2(pi._snap(at.x, size.x), pi._snap(at.y, size.y))
	if not pi._in_reach(at, size) or _cached_blocked(check_cache, proto, at, size, true):
		return
	var reach: int = pi._under_reach(proto)
	var sent_u: Array = pi.predicted.sent_undergrounds()
	var run := UndergroundPairs.cleared(pi.world, proto, at, dir, reach, sent_u)
	if not run.is_empty():
		pi.predicted.clear_run(run)


## Shows what was just built at once (the latency layer, FFF #83), where the client's own check
## says it can go: within reach and not in the way. The mod's answer replaces or drops it.
func _predict(item: String, at: Vector2, dir: int, look_turned := false, check_cache := {}) -> void:
	if pi.predicted == null or pi._lmb_super or pi.hud.ui.remote:
		return
	var proto: ProtoDB.EntityProto = pi.world.protos.placed_entity(item)
	if proto == null:
		return
	var size := _snapped_size(proto, dir)
	# A click (and a line's later footprints) sends the exact cursor point, which the mod snaps to
	# the grid: drawn unsnapped, the prediction stood up to half a tile off the game's building and
	# never matched it, so both showed until it timed out.
	at = Vector2(pi._snap(at.x, size.x), pi._snap(at.y, size.y))
	if not pi._in_reach(at, size) or _cached_blocked(check_cache, proto, at, size, false) or _cached_void(check_cache, at, size):
		return
	# L2: with the spends counted, only what the hand could pay for was sent (see _send_at).
	if not Predicted.spend_fix and pi.hud.count_of(item) <= pi.predicted.pending_of(proto):
		return  # the inventory hasn't caught up: the last ones may be refused for want of items
	pi.predicted.build(proto, at, dir, look_turned, pi.build_mirror)
