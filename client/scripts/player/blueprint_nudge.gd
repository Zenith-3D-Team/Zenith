extends RefCounted
## B4: Factorio's keys for a held blueprint (or a held book's active page), as player_input.gd hands
## them on: move-blueprint-entities-* (Shift+arrows) move its entities and tiles one tile inside its
## grid, move-blueprint-absolute-grid-* (Ctrl+arrows) move its absolute grid one tile, and
## toggle-blueprint-snap-to-grid (2.1.7, unbound by default) turns snapping off or back on. Both moves
## act only on a blueprint with absolute snapping, as Wube's staff describe them (the Factorio forum);
## without it the keys do nothing. The changed record is written back to the stack it is held from
## (`bp_set`, planner_model.gd) and drawn at once (planner_ui.gd held_preview).
##
## What 2.1.24's build_blueprint does with absolute snapping (a headless check): an entity at
## blueprint position p lands at floor((cursor - offset) / grid) * grid + offset + p, so moving the
## entities by a tile moves what is built by a tile within the grid, and so does moving the offset
## (`position-relative-to-grid`, kept here within 0 .. grid - 1, which Factorio places the same).
## --blueprint-nudge=off: no keys, as before.

const BpString := preload("res://scripts/ui/factorio/bp_string.gd")

## Factorio's flying texts for the toggle (core.cfg).
const ENABLED_RELATIVE := "Enabled relative snap to grid."
const ENABLED_ABSOLUTE := "Enabled absolute snap to grid."
const DISABLED := "Disabled snap to grid."

## action -> [step (tiles), true for the absolute grid, false for the entities].
const MOVES := {
	"move_blueprint_entities_up": [Vector2i(0, -1), false],
	"move_blueprint_entities_down": [Vector2i(0, 1), false],
	"move_blueprint_entities_left": [Vector2i(-1, 0), false],
	"move_blueprint_entities_right": [Vector2i(1, 0), false],
	"move_blueprint_absolute_grid_up": [Vector2i(0, -1), true],
	"move_blueprint_absolute_grid_down": [Vector2i(0, 1), true],
	"move_blueprint_absolute_grid_left": [Vector2i(-1, 0), true],
	"move_blueprint_absolute_grid_right": [Vector2i(1, 0), true],
}
const TOGGLE := "toggle_blueprint_snap_to_grid"


## The blueprint `body` (a blueprint record's) with its entities and tiles moved by `step`; false when
## it has no absolute snapping (nothing changed).
static func move_entities(body: Dictionary, step: Vector2i) -> bool:
	if not (body.get("snap-to-grid") is Dictionary) or not bool(body.get("absolute-snapping", false)):
		return false
	for key in ["entities", "tiles"]:
		for e in BpString._list(body.get(key)):
			var p = e.get("position")
			if p is Dictionary:
				p["x"] = float(p.get("x", 0)) + step.x
				p["y"] = float(p.get("y", 0)) + step.y
	return true


## The blueprint `body`'s absolute grid moved by `step` (its offset kept within the grid); false
## without absolute snapping.
static func move_grid(body: Dictionary, step: Vector2i) -> bool:
	var snap = body.get("snap-to-grid")
	if not (snap is Dictionary) or not bool(body.get("absolute-snapping", false)):
		return false
	var grid := Vector2i(maxi(1, int(snap.get("x", 1))), maxi(1, int(snap.get("y", 1))))
	var rel = body.get("position-relative-to-grid")
	var at := Vector2i(int(rel.get("x", 0)), int(rel.get("y", 0))) if rel is Dictionary else Vector2i.ZERO
	at = Vector2i(posmod(at.x + step.x, grid.x), posmod(at.y + step.y, grid.y))
	if at == Vector2i.ZERO:
		body.erase("position-relative-to-grid")
	else:
		body["position-relative-to-grid"] = {"x": at.x, "y": at.y}
	return true


## The snapping of blueprints the toggle turned off, by the slot they are held from ({grid, absolute,
## offset}): 2.1.24 drops absolute snapping and its offset from a string without a grid (a headless
## check), so they are kept here, and turned on again a blueprint gets its own snapping back (another,
## relative snapping with a grid the size of what it holds), as Factorio's wording tells which.
static var _off := {}


## Snapping off, or (off) back on; Factorio's message for it.
static func toggle_snap(body: Dictionary, slot := 0) -> String:
	const KEYS := ["snap-to-grid", "absolute-snapping", "position-relative-to-grid"]
	if body.get("snap-to-grid") is Dictionary:
		var kept := {}
		for k in KEYS:
			if body.has(k):
				kept[k] = body[k]
			body.erase(k)
		_off[slot] = kept
		return DISABLED
	var kept: Dictionary = _off.get(slot, {})
	_off.erase(slot)
	if kept.is_empty():
		kept = {"snap-to-grid": footprint(body)}
	for k in kept:
		body[k] = kept[k]
	return ENABLED_ABSOLUTE if bool(body.get("absolute-snapping", false)) else ENABLED_RELATIVE


## The tiles the blueprint's entities and tiles cover, at least 1 x 1, as {"x", "y"} (positions only:
## an entity counts as one tile round its middle).
static func footprint(body: Dictionary) -> Dictionary:
	var lo := Vector2(INF, INF)
	var hi := -lo
	for key in ["entities", "tiles"]:
		for e in BpString._list(body.get(key)):
			var p = e.get("position")
			if p is Dictionary:
				var at := Vector2(float(p.get("x", 0)), float(p.get("y", 0)))
				if key == "entities":
					at -= Vector2(0.5, 0.5)
				lo = lo.min(at)
				hi = hi.max(at + Vector2.ONE)
	if lo.x == INF:
		return {"x": 1, "y": 1}
	return {"x": maxi(1, ceili(hi.x - lo.x - 0.001)), "y": maxi(1, ceili(hi.y - lo.y - 0.001))}


## A key for the held blueprint (`planners`: planner_ui.gd, the held record and its slot): the record is
## changed (a copy, so the preview is made again), written back and its message returned; "" when the
## key isn't one of these or there is nothing it acts on.
static func key(planners, action: String) -> String:
	if planners == null or (not MOVES.has(action) and action != TOGGLE):
		return ""
	var held: Dictionary = planners.held_record
	if held.is_empty() or int(planners.held_slot) == 0:
		return ""
	var record: Dictionary = held.duplicate(true)
	planners.held_record = record
	var bp: Dictionary = planners.held_blueprint()
	if BpString.kind(bp) != "blueprint":
		planners.held_record = held
		return ""
	var body := BpString.body(bp)
	var said := ""
	if action == TOGGLE:
		said = toggle_snap(body, int(planners.held_slot))
	else:
		var move: Array = MOVES[action]
		var changed := move_grid(body, move[0]) if bool(move[1]) else move_entities(body, move[0])
		if not changed:
			planners.held_record = held
			return ""
		said = "moved"
	planners.model.write(int(planners.held_slot), record)
	return said
