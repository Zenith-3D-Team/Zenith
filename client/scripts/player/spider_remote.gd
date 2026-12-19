extends RefCounted
## Factorio's spidertron remote (the shortcut bar's "Create spidertron remote", an rts tool):
## drag to select spidertrons (Shift+drag adds to the selection, right-drag removes), then click
## the ground to send them there or Shift+click to queue another waypoint. The selection lives
## here, since the bridge's character has no player of its own; the mod moves the spidertrons
## (`spider_go`) and says where they are heading (`spd`), which is drawn as Factorio's waypoint
## marks.
##
## T3, as Factorio 2.x's remote also does (keyboard bindings: "Use item" right click, "Queue command"
## Shift+right click): a right click (not a drag) sends them too, and Shift+right click queues; the
## remote used on a vehicle, wagon or character (yours too) has them follow it; a waypoint queued
## onto one of the queue's own marks (not the last) starts 2.1.7's patrol round it and the ones after
## it; the lines from each spidertron to its waypoints are drawn in its colour, a patrol's closing
## the loop. A right click on a pin (pins_hud.gd) sends them to the pin (2.1.7).
## --spider-orders=off: right click only takes spidertrons out of the selection, no follow, no
## patrol, no lines, as before.

const CursorOverlay := preload("res://scripts/player/cursor_overlay.gd")
const Switches := preload("res://scripts/switches.gd")

static var orders := Switches.on("--spider-orders")

## The remote's selection colours (base/prototypes/item.lua: select, alt_select, reverse_select).
const SELECT := Color8(71, 255, 73)
const ADD := Color8(239, 153, 34)
const REMOVE := Color8(246, 255, 0)
## A press and release closer than this (tiles) is a click, not a drag.
const CLICK := 0.4
## How often the waypoints are asked for while the remote is held with spidertrons selected.
const QUERY_MSEC := 1000
## A queued click this near (tiles) one of the queue's waypoints is on it: a patrol from there.
const PATROL_SNAP := 1.0
## The lines to the waypoints: how wide (tiles) and how see-through.
const LINE_WIDTH := 0.08
const LINE_ALPHA := 0.8

## Selected spidertrons' unit numbers, in the order they were picked.
var selected: Array = []
## unit -> [Vector2, ...]: each selected spidertron's queued waypoints (`spd`).
var waypoints := {}
## unit -> how many of its last waypoints it patrols round (0: none).
var patrols := {}
## unit -> [unit followed, where it was (tiles)].
var follows := {}
## unit -> its colour (the lines are drawn in it).
var colors := {}
var _last_query := 0
static var _tools_nat: RefCounted = null


static func _nat() -> RefCounted:
	if _tools_nat == null and ClassDB.class_exists(&"PlayerToolsNative"):
		_tools_nat = ClassDB.instantiate(&"PlayerToolsNative")
	return _tools_nat


func _init() -> void:
	Bridge.message_received.connect(_on_message)


func _on_message(msg: Dictionary) -> void:
	if str(msg.get("t", "")) != "spd" or not (msg.get("l") is Array):
		return
	for rec in msg["l"]:
		# A spidertron with no waypoints left: Factorio writes its empty list as {}.
		if rec is Array and rec.size() >= 2 and (rec[1] is Array or rec[1] is Dictionary):
			var unit := int(rec[0])
			var points: Array = []
			if rec[1] is Array:
				for p in rec[1]:
					if p is Array and p.size() >= 2:
						points.append(Vector2(int(p[0]), int(p[1])) / 256.0)
			waypoints[unit] = points
			# T3's fields (bridges before it sent the two above only).
			patrols[unit] = int(rec[2]) if rec.size() >= 7 else 0
			if rec.size() >= 7 and int(rec[3]) > 0:
				follows[unit] = [int(rec[3]), Vector2(int(rec[4]), int(rec[5])) / 256.0]
			else:
				follows.erase(unit)
			if rec.size() >= 7 and rec[6] is Array and rec[6].size() >= 3:
				colors[unit] = Color8(int(rec[6][0]), int(rec[6][1]), int(rec[6][2]))


## The spidertrons (movers of type spider-vehicle) standing in `rect` (tiles).
static func spiders_in(movers, rect: Rect2) -> Array:
	var out: Array = []
	if movers == null:
		return out
	var nat := _nat()
	if nat != null:
		var pos_arr := PackedVector2Array()
		var half_arr := PackedVector2Array()
		var unit_arr := PackedInt32Array()
		for unit in movers._movers:
			var m = movers._movers[unit]
			var proto = movers.protos.entity(m.proto_id) if movers.protos != null else null
			if proto == null or proto.type != "spider-vehicle":
				continue
			pos_arr.append(Vector2(m.node.position.x, m.node.position.z))
			half_arr.append(proto.size() * 0.5)
			unit_arr.append(int(unit))
		if unit_arr.is_empty():
			return out
		var hits: PackedInt32Array = nat.call(&"spiders_in_rect", pos_arr, half_arr, unit_arr, rect)
		for u in hits:
			out.append(u)
		return out
	for unit in movers._movers:
		var m = movers._movers[unit]
		var proto = movers.protos.entity(m.proto_id) if movers.protos != null else null
		if proto == null or proto.type != "spider-vehicle":
			continue
		var at := Vector2(m.node.position.x, m.node.position.z)
		var half: Vector2 = proto.size() * 0.5
		if Rect2(at - half, half * 2.0).intersects(rect, true):
			out.append(int(unit))
	return out


## A left press went up at `to` after going down at `from` (tiles): a drag selects (Shift adds), a
## click on a spidertron picks it, a click elsewhere sends the selection there (Shift queues), or
## on a vehicle or character (`target`, its unit number) has them follow it.
func left(movers, from: Vector2, to: Vector2, shift: bool, target := 0) -> String:
	var rect := Rect2(from, Vector2.ZERO).expand(to)
	var click := from.distance_to(to) < CLICK
	var under := spiders_in(movers, rect.grow(0.1 if click else 0.0))
	if click and under.is_empty():
		return go(to, shift, target)
	if not shift:
		clear()
	for u in under:
		if not selected.has(u):
			selected.append(u)
	query(true)
	return ""


## Empties the selection.
func clear() -> void:
	selected.clear()
	waypoints.clear()
	patrols.clear()
	follows.clear()


## Factorio's use of the remote at `to` (tiles): the selection walks there, or with `shift` queues it
## (on one of the queue's own waypoints: a patrol from there); `target` (a unit number, without
## Shift) is followed instead. What to say, or "".
func go(to: Vector2, shift: bool, target := 0) -> String:
	if selected.is_empty():
		return "No spidertron selected: drag over spidertrons to select them"
	var cmd := {"t": "spider_go", "l": selected.duplicate(), "x": int(to.x * 256.0), "y": int(to.y * 256.0), "q": 1 if shift else 0}
	if orders and shift:
		var k := patrol_from(to)
		if k > 0:
			cmd["pk"] = k
	elif orders and target > 0 and not selected.has(target):
		cmd["f"] = target
	Bridge.send(cmd)
	return ""


## The queue's waypoint (1-based) a queued click at `to` is on, not the last of its spidertron's
## queue (a patrol needs two), or 0. Each spidertron of a formation has its own: the nearest counts.
func patrol_from(to: Vector2) -> int:
	var nat := _nat()
	if nat != null and not selected.is_empty():
		var pts := PackedVector2Array()
		var counts := PackedInt32Array()
		for u in selected:
			var points: Array = waypoints.get(u, [])
			counts.append(points.size())
			for p in points:
				pts.append(p as Vector2)
		return int(nat.call(&"spider_patrol_from", pts, counts, to, PATROL_SNAP))
	var best := 0
	var best_d := PATROL_SNAP * PATROL_SNAP
	for u in selected:
		var points: Array = waypoints.get(u, [])
		for k in points.size() - 1:
			var d := (points[k] as Vector2).distance_squared_to(to)
			if d <= best_d:
				best_d = d
				best = k + 1
	return best


## A right press went up at `to` after going down at `from` (tiles): a drag (reverse select) takes
## the spidertrons in it out of the selection; a click is Factorio's use of the remote (go()), on a
## pin (`pin_at`, tiles; Vector2.INF none) its place. What to say, or "".
func right(movers, from: Vector2, to: Vector2, shift := false, target := 0, pin_at := Vector2.INF) -> String:
	if orders and from.distance_to(to) < CLICK:
		return go(pin_at if pin_at != Vector2.INF else to, shift, target if pin_at == Vector2.INF else 0)
	for u in spiders_in(movers, Rect2(from, Vector2.ZERO).expand(to).grow(0.1)):
		selected.erase(u)
		waypoints.erase(u)
		patrols.erase(u)
		follows.erase(u)
	return ""


## Asks for the selection's waypoints (at most once a second unless `now`).
func query(now := false) -> void:
	if selected.is_empty():
		return
	var t := Time.get_ticks_msec()
	if now or t - _last_query >= QUERY_MSEC:
		_last_query = t
		Bridge.send({"t": "spider_q", "l": selected.duplicate()})


## Marks for cursor_overlay.gd: green brackets round each selected spidertron that is in view,
## a small square at each of its waypoints and (T3) the lines to them in its colour: from it to the
## first, on along the queue, a patrol's last back to where its loop starts; a follower's to what it
## follows.
func marks(movers) -> Array:
	var out: Array = []
	if movers == null:
		return out
	for u in selected:
		var at = movers.position_of(u)
		var me := Vector2(at.x, at.z) if at is Vector3 else Vector2.INF
		if at is Vector3:
			out.append(CursorOverlay.brackets(me, Vector2(1.5, 1.5), 0.0, SELECT))
		var points: Array = waypoints.get(u, [])
		for p in points:
			out.append(CursorOverlay.area(Rect2(p - Vector2(0.3, 0.3), Vector2(0.6, 0.6)), Color(SELECT, 0.35), SELECT))
		if orders:
			out.append_array(lines(u, me, movers))
	return out


## T3's lines for one selected spidertron standing at `me` (Vector2.INF: not in view).
func lines(u: int, me: Vector2, movers = null) -> Array:
	var out: Array = []
	var c: Color = colors.get(u, SELECT)
	c.a = LINE_ALPHA
	var chain: Array = []
	if me != Vector2.INF:
		chain.append(me)
	if follows.has(u):
		var f: Array = follows[u]
		var there = movers.position_of(int(f[0])) if movers != null else null
		chain.append(Vector2(there.x, there.z) if there is Vector3 else f[1])
	else:
		chain.append_array(waypoints.get(u, []))
	for k in chain.size() - 1:
		out.append(CursorOverlay.line(chain[k], chain[k + 1], c, LINE_WIDTH))
	var points: Array = waypoints.get(u, [])
	var ps := int(patrols.get(u, 0))
	if not follows.has(u) and ps >= 2 and ps <= points.size():
		out.append(CursorOverlay.line(points[points.size() - 1], points[points.size() - ps], c, LINE_WIDTH))
	return out


## The colour of the box being dragged: green, orange with Shift (add), yellow right-dragged.
static func box_color(shift: bool, reverse: bool) -> Color:
	return REMOVE if reverse else (ADD if shift else SELECT)
