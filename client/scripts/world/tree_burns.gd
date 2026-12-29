extends RefCounted
## The fires on trees (`gf` lists them, weapon_fx.gd draws them) and what they do to the trees, worked out here from
## when each was first seen: the tree is black at once and loses its leaves in thirds while the flames last, then
## smoke lies over it (tree_fire.gd). The game says neither that a tree burns nor that it is charred; the bridge can't look at every
## tree of a big fire, but the client has the list and the clock, so this costs the bridge nothing.
##
## The leaves are a reckoning until the game's word comes: when a chunk's fires are out the bridge says how all its trees
## are (`tv`, tree_watch.lua), and from then on they are that (settled()). Only the charring is Zenith's own: it stays until
## the surface is left or the game is closed. Only for trees whose looks the bridge says.
##
## What runs every frame, the smoke of all the fires, is C++ (TreeSmokeNative). Here a fire is looked at twice a second while
## it still changes its tree, some five seconds, and once more when it is over. The new ones' trees are looked for together,
## in C++ (world.gd trees_near), and what changed in a chunk is drawn once for all of its trees, every REBUILD_EVERY seconds
## at most: they catch fire one after another, and each loses its leaves in thirds.

const TreeFire := preload("res://scripts/fx/tree_fire.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const LOOK_EVERY := 0.5  # seconds
const REBUILD_EVERY := 2.0  # seconds between two times a chunk is drawn again for its burning trees
const TRIES := 3  # looks for a fire's tree
const REACH := 0.75  # tiles a fire may lie from its tree
const FAR_FROM_US := 36.0  # tiles: a fire first seen this far off may have burnt for long (`gf` reaches 48)
const AWAY := 2.0  # seconds: off the list for less, it is the same fire (the list has room for 300)


class Burn:
	var at := Vector2i.ZERO  # the fire's place, 1/256 tile
	var began := 0.0
	var left := -1.0  # its age when it was taken from the list, -1 while it is on it
	var met := false  # come upon, not seen starting
	var slot := -1  # its number at TreeSmokeNative; -1: no smoke of ours
	var tree: Variant = null  # its record's key in world.entities
	var tries := 0
	var third := -1  # of its leaves, as the tree was last drawn: -1 not yet
	var least := 0  # thirds an earlier fire took
	var settled := false  # the game has said how its tree is since


static var looks := false  # the bridge says how trees look (Bridge.tree_looks, world.gd reset)
static var now := 0.0
static var fires := {}  # the fire's place -> Burn: on the list, or still smoking
static var trees := {}  # the tree's place (Rec.fixed) -> Burn: charred
static var _young: Array = []  # Burns whose tree isn't found or may still change
static var _slots := {}  # TreeSmokeNative's number -> Burn
static var _nat: RefCounted = null
static var _look := 0.0
static var _changed := {}  # chunk -> the records in it that changed and aren't drawn so yet
static var _drawn := {}  # chunk -> `now` when it was last drawn again


static func reset() -> void:
	fires.clear()
	trees.clear()
	_young.clear()
	_changed.clear()
	_drawn.clear()
	_slots.clear()
	if _nat != null:
		_nat.call(&"clear")


static func native() -> RefCounted:
	if _nat == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(&"TreeSmokeNative"):
			_nat = ClassDB.instantiate(&"TreeSmokeNative")
			_nat.call(&"setup", TreeFire.FLAMES, TreeFire.FLAMES_OUT, TreeFire.SMOKE_IN, TreeFire.SMOKE_OUT, TreeFire.SMOULDERS,
				TreeFire.PUFFS, TreeFire.MOST / TreeFire.LIFE)
	return _nat


## A fire is on the list: the one remembered there, or a new one. `smokes` false: an add-on draws it.
static func lit(at: Vector2i, met: bool, smokes := true) -> Burn:
	var b: Burn = fires.get(at)
	if b != null and (b.left < 0.0 or age(b) - b.left < AWAY):
		if looks and b.left >= 0.0 and not _young.has(b):
			_young.append(b)  # (a look let it go while it was off the list)
		b.left = -1.0
	else:
		b = Burn.new()
		b.at = at
		b.began = now
		b.met = met
		fires[at] = b
		if smokes and native() != null:
			b.slot = _nat.call(&"add", now)
			_slots[b.slot] = b
		if looks:
			_young.append(b)
	_tell(b)
	return b


static func gone(b: Burn) -> void:
	if b.left < 0.0:
		b.left = age(b)
		_tell(b)
	if b.slot < 0 and fires.get(b.at) == b:
		fires.erase(b.at)


static func age(b: Burn) -> float:
	return now - b.began


static func flames(b: Burn) -> float:
	return TreeFire.flames(age(b), b.left)


static func _tell(b: Burn) -> void:
	if b.slot >= 0:
		_nat.call(&"set_fire", b.slot, b.began, b.left)


## A frame: the smoke, and now and then the trees. `fx` is weapon_fx.gd; the one of a preview (preview_turret.gd) has no
## world, and the fires here are none of its own.
static func step(fx: Node, delta: float) -> void:
	if fx.world == null:
		return
	now += delta
	TreeFire.blow(TreeFire.smoke_store(fx.world), delta)
	if not _slots.is_empty():
		for slot: int in _nat.call(&"step", now, delta) as PackedInt32Array:
			var at: Vector2i = (_slots[slot] as Burn).at
			var pos := Vector3(at.x / 256.0, 0.0, at.y / 256.0)
			if fx._trail_scale(pos) > 0.0:
				TreeFire.puff(fx, pos)
	_look -= delta
	if _look > 0.0:
		return
	_look = LOOK_EVERY
	if not _slots.is_empty():
		for slot: int in _nat.call(&"take_over") as PackedInt32Array:
			var b: Burn = _slots[slot]
			_slots.erase(slot)
			b.slot = -1
			if fires.get(b.at) == b:
				fires.erase(b.at)
	if not _young.is_empty():
		_look_at_young(fx.world)
	if not _changed.is_empty():
		_draw_changed(fx.world)


static func _look_at_young(world: Node) -> void:
	var places := PackedInt32Array()
	for b: Burn in _young:
		if b.tree == null and not b.settled:
			places.append(b.at.x)
			places.append(b.at.y)
	var found: Array = world.trees_near(places, REACH) if not places.is_empty() else []
	var next := 0
	var still: Array = []
	for b: Burn in _young:
		var r: Variant = null
		if b.tree == null and not b.settled:
			r = found[next]
			next += 1
		if _burn_tree(b, world, r):
			still.append(b)
	_young = still


## The chunks with changed trees, but for those drawn a moment ago: those come with one of the next looks.
static func _draw_changed(world: Node) -> void:
	for c: Vector2i in _drawn.keys():
		if now - float(_drawn[c]) >= REBUILD_EVERY:
			_drawn.erase(c)
	for c: Vector2i in _changed.keys():
		if not _drawn.has(c):
			_drawn[c] = now
			world.trees_changed(c, _changed[c])
			_changed.erase(c)


## Thirds of the leaves gone: a fire that is out takes no more.
static func thirds(b: Burn) -> int:
	var burnt_for := age(b) if b.left < 0.0 else minf(age(b), b.left)
	return clampi(floori(burnt_for * 3.0 / TreeFire.FLAMES), b.least, 3)


## The game has said how the tree at `place` is, its fire being out (world.gd _on_tree_looks).
static func settle(place: Vector2i) -> void:
	var b: Burn = trees[place]
	if b.left >= 0.0:  # (else it was said before this fire began)
		b.settled = true


## A tree's `tv` with what the fire did to it: bit 21, charred (never on the wire), and until the game's word the leaves
## reckoned here.
static func look(tv: int, b: Burn) -> int:
	return tv | 1 << 21 if b.settled else burnt(tv, thirds(b))


static func burnt(tv: int, third: int) -> int:
	return tv & ~(15 << 13) | maxi((tv >> 13) & 15, 5 * third) << 13 | 1 << 21


## A tree's `extra` so. A new Dictionary: the record's own may be in a kept copy.
static func dressed(extra: Dictionary, b: Burn) -> Dictionary:
	var x := extra.duplicate()
	x["tv"] = look(int(x["tv"]), b)
	return x


## A fire's tree looking as it does now; false when that is all there will be. `found`: the record of its tree, if that was
## only looked for now.
static func _burn_tree(b: Burn, world: Node, found: Variant) -> bool:
	if b.settled:
		return false
	var r: Variant = null
	if b.tree != null:
		r = world.entities.get(b.tree)
		if r == null:
			return false  # it burnt down, or its chunk is away (its record is dressed again as it comes)
	else:
		r = found
		if r == null:
			b.tries += 1
			return b.tries < TRIES
		b.tree = r.key
		var before: Burn = trees.get(r.fixed)
		if before != null and before != b:
			b.least = (int(r.extra["tv"]) >> 13 & 15) / 5
		trees[r.fixed] = b
		if b.met and (int(r.extra["tv"]) >> 13) & 15 == 15:
			# Bare already and not seen starting: its flames were over before we came.
			b.began = minf(b.began, now - TreeFire.FLAMES - TreeFire.FLAMES_OUT - TreeFire.SMOKE_IN)
			_tell(b)
	var third := thirds(b)
	if third != b.third:
		b.third = third
		r.extra = dressed(r.extra, b)
		var c := Vector2i(floori(r.pos.x / 32.0), floori(r.pos.y / 32.0))
		if not _changed.has(c):
			_changed[c] = []
		(_changed[c] as Array).append(r)
	return third < 3 and b.left < 0.0
