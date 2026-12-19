extends RefCounted
## B5 / L1: what stands in the rail planner's way, for Factorio's obstacle avoidance
## (`build-with-obstacle-avoidance`, Ctrl+click: "the same as ghost build mode, but trees, rocks, and
## cliffs are avoided", core.cfg [controls]; the wiki's Rail planner: a route "avoiding entities like
## trees, cliffs or water"). The API has no planner route search, so rail_planner.gd's A* asks this
## of each piece it tries. Only what the client knows counts: the chunks it holds, their entities and
## their water; a chunk it doesn't hold is free.
##
## A chunk's blocked tiles are worked out once and kept until its content changes (ChunkView's
## content_rev, which entities and tiles coming or going bump) or the prototypes do; a piece's tiles
## once for each extension of rail_extensions.json.

const ProtoDB := preload("res://scripts/world/protos.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")

const CHUNK := 32
## Tiles past its edges a chunk's grid also holds: an entity standing in it but reaching over (a
## silo is 9 x 9, so 4.5 from its middle).
const MARGIN := 6
const SIDE := CHUNK + 2 * MARGIN
## Half the width of a rail's track, as its generated collision box (the prototypes give the
## half-diagonal and curved rails' boxes 0.75 either side), less a little so a tile it only
## grazes stays free.
const HALF_WIDTH := 0.7
## What doesn't stand in a rail's way: other rails and what goes with them (the planner's
## _blocked lets these through too), ore, ghosts, items lying about, what moves.
const FREE_TYPES := {"resource": true, "entity-ghost": true, "tile-ghost": true, "rail-ramp": true,
	"rail-support": true, "rail-signal": true, "rail-chain-signal": true, "item-entity": true,
	"item-request-proxy": true, "deconstructible-tile-proxy": true, "character": true, "unit": true,
	"corpse": true, "character-corpse": true, "rail-remnants": true, "highlight-box": true,
	"explosion": true, "fire": true, "sticker": true, "smoke-with-trigger": true, "projectile": true,
	"artillery-flare": true, "particle-source": true, "speech-bubble": true}
## A tree's collision box is about 0.8 across round its foot (trees.lua: {{-0.4, -0.4}, {0.4, 0.4}});
## its selection box takes in the crown.
const TREE_HALF := 0.4
## Other entities by their selection box, a little larger than the collision box.
const SELECTION_SLACK := 0.15
## How many pieces' answers and chunks' tiles are kept at most (a long walk adds to both).
const MAX_PIECES := 200000
const MAX_GRIDS := 512

## world.gd, or a test's stand-in with `chunks` ({Vector2i: chunk with entities, content_rev,
## tile_ids}) and `protos`.
var world
var _grids := {}  # chunk -> [content_rev, protos.version, PackedByteArray SIDE x SIDE, 1 blocked]: its own
## chunk -> PackedByteArray CHUNK x CHUNK: its tiles blocked by its own grid or its neighbours'
## (an entity reaching over the edge), what a lookup reads; empty for a chunk not held.
var _merged := {}
## Each piece's answer, by where it starts, its direction and index, kept while no chunk it could
## have read changed: a search goes over much the same pieces as the last one (the cursor a tile on).
var _pieces := {}
## "dir/index" -> the tiles a piece from rail_extensions.json's `ext` covers, from its start end.
static var _piece_tiles := {}
var _last_c := Vector2i(1 << 30, 1 << 30)
var _last_grid := PackedByteArray()
var _nat_rev := 1


func _init(w = null) -> void:
	world = w


## Before a search: chunks whose content changed (or that came or went) since their tiles were
## worked out are worked out again when next read, and the pieces' answers forgotten.
func begin() -> void:
	var stale: Array = []
	var pv := int(world.protos.version)
	for c in _grids:
		var cv = world.chunks.get(c)
		var kept: Array = _grids[c]
		var rev := -1 if cv == null else int(cv.content_rev)  # -1: not held (then free)
		if rev != int(kept[0]) or pv != int(kept[1]):
			stale.append(c)
	for c in stale:
		_grids.erase(c)
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				_merged.erase(c + Vector2i(dx, dy))
	if not stale.is_empty():
		_nat_rev += 1
	if not stale.is_empty() or _pieces.size() > MAX_PIECES:
		_pieces.clear()
	if _grids.size() > MAX_GRIDS:
		_grids.clear()
		_merged.clear()
		_nat_rev += 1
	_last_c = Vector2i(1 << 30, 1 << 30)


## Pushes cached chunk grids to RailPlannerNative when owner or revision changed.
func sync_native(nat: Object) -> void:
	if int(nat.call("obstacles_owner")) != get_instance_id() or int(nat.call("obstacles_rev")) != _nat_rev:
		nat.call("set_obstacles", _merged, get_instance_id(), _nat_rev)


## Whether something stands on this tile: an entity in the way, water, or empty space.
func blocked(t: Vector2i) -> bool:
	var c := Vector2i(t.x >> 5, t.y >> 5)  # CHUNK 32
	if c != _last_c:
		_last_c = c
		_last_grid = _merged_grid(c)
	if _last_grid.is_empty():
		return false
	return _last_grid[((t.y & 31) << 5) | (t.x & 31)] != 0


## Whether the piece rail_extensions.json's `ext[dir][index]` (`e`) laid from the end `from` runs
## over a blocked tile.
func piece_blocked(from: Vector2i, dir: int, index: int, e: Array) -> bool:
	var key := ((from.x + 0x800000) << 32) | ((from.y + 0x800000) << 8) | (dir << 4) | index
	var known = _pieces.get(key)
	if known != null:
		return known
	var out := false
	for off: Vector2i in tiles_of(dir, index, e):
		if blocked(from + off):
			out = true
			break
	_pieces[key] = out
	return out


## The tiles the piece covers, from its start end: its track (a curve as the smooth path between
## the two ends and their directions) HALF_WIDTH either side, short of the ends themselves (they lie
## on tile corners, shared with the pieces before and after).
static func tiles_of(dir: int, index: int, e: Array) -> Array:
	var key := "%d/%d" % [dir, index]
	if _piece_tiles.has(key):
		return _piece_tiles[key]
	var b := Vector2(float(e[5]), float(e[6]))
	var length := b.length()
	var ta := heading(dir) * length
	var tb := heading(int(e[4])) * length
	var steps := maxi(4, ceili(length / 0.25))
	var seen := {}
	for s in range(1, steps):
		var t := float(s) / steps
		var t2 := t * t
		var t3 := t2 * t
		var p := ta * (t3 - 2.0 * t2 + t) + b * (-2.0 * t3 + 3.0 * t2) + tb * (t3 - t2)
		var tan := ta * (3.0 * t2 - 4.0 * t + 1.0) + b * (-6.0 * t2 + 6.0 * t) + tb * (3.0 * t2 - 2.0 * t)
		var n := Vector2(-tan.y, tan.x).normalized()
		for side in [-HALF_WIDTH, 0.0, HALF_WIDTH]:
			var q: Vector2 = p + n * side
			seen[Vector2i(floori(q.x), floori(q.y))] = true
	var out: Array = seen.keys()
	_piece_tiles[key] = out
	return out


## The way a 16-way direction points (north is -y).
static func heading(dir: int) -> Vector2:
	var a := dir * TAU / 16.0
	return Vector2(sin(a), -cos(a))


## Chunk c's tiles blocked by what stands in it or reaches into it from a neighbour.
func _merged_grid(c: Vector2i) -> PackedByteArray:
	var kept = _merged.get(c)
	if kept != null:
		return kept
	var own := _grid(c)
	var out := PackedByteArray()
	if own.is_empty():
		_merged[c] = out
		return out
	out.resize(CHUNK * CHUNK)
	for y in CHUNK:
		for x in CHUNK:
			out[y * CHUNK + x] = own[(y + MARGIN) * SIDE + x + MARGIN]
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			if dx == 0 and dy == 0:
				continue
			var other := _grid(c + Vector2i(dx, dy))
			if other.is_empty():
				continue
			# The strip of c along the shared edge (or corner) that the neighbour's margin covers.
			var x0 := 0 if dx <= 0 else CHUNK - MARGIN
			var x1 := MARGIN if dx < 0 else CHUNK
			var y0 := 0 if dy <= 0 else CHUNK - MARGIN
			var y1 := MARGIN if dy < 0 else CHUNK
			for y in range(y0, y1):
				var gy := y - dy * CHUNK + MARGIN
				for x in range(x0, x1):
					if other[gy * SIDE + x - dx * CHUNK + MARGIN] != 0:
						out[y * CHUNK + x] = 1
	_merged[c] = out
	return out


## Chunk c's own blocked tiles (its water, and its entities with MARGIN round it), made on first use
## after begin() let go of them; empty for a chunk the client doesn't hold.
func _grid(c: Vector2i) -> PackedByteArray:
	var kept = _grids.get(c)
	if kept != null:
		return kept[2]
	var cv = world.chunks.get(c)
	var pv := int(world.protos.version)
	if cv == null:
		_grids[c] = [-1, pv, PackedByteArray()]
		return PackedByteArray()
	var rev := int(cv.content_rev)
	var grid := PackedByteArray()
	grid.resize(SIDE * SIDE)
	var protos: ProtoDB = world.protos
	var tiles: PackedInt32Array = cv.tile_ids
	if tiles.size() == CHUNK * CHUNK:
		for i in tiles.size():
			var id := tiles[i]
			if protos.is_water(id) or protos.is_void(id):
				grid[(i / CHUNK + MARGIN) * SIDE + i % CHUNK + MARGIN] = 1
	var origin := Vector2(c * CHUNK - Vector2i(MARGIN, MARGIN))
	for r in cv.entities.values():
		var proto: ProtoDB.EntityProto = protos.entity(r.proto_id)
		if proto == null or FREE_TYPES.has(proto.type) or ModelLibrary.RAIL_TYPES.has(proto.type) \
				or (proto.flags & ProtoDB.PF_REMNANT) != 0:
			continue
		var rect: Rect2
		if proto.type == "tree":
			rect = Rect2(r.pos - Vector2(TREE_HALF, TREE_HALF), Vector2(TREE_HALF, TREE_HALF) * 2.0)
		else:
			rect = WorldMirror.box_rect(proto.box_min, proto.box_max, r.pos, r.dir).grow(-SELECTION_SLACK)
		var x0 := floori(rect.position.x + 0.01)
		var y0 := floori(rect.position.y + 0.01)
		var x1 := maxi(x0, floori(rect.end.x - 0.01))
		var y1 := maxi(y0, floori(rect.end.y - 0.01))
		for y in range(y0, y1 + 1):
			var gy := y - int(origin.y)
			if gy < 0 or gy >= SIDE:
				continue
			for x in range(x0, x1 + 1):
				var gx := x - int(origin.x)
				if gx >= 0 and gx < SIDE:
					grid[gy * SIDE + gx] = 1
	_grids[c] = [rev, pv, grid]
	return grid
