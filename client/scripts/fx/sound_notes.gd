extends RefCounted
## What the drawing code tells the sounds: a gate opened, a hatch shut, an inserter set off, a foot came
## down. anim.gd, collectors.gd, movers.gd, vehicle_anim.gd, creatures.gd and weapon_fx.gd call these as they
## see it; event_sounds.gd (`sink`) plays it. This script needs nothing itself, so any of them can load it,
## and with no sink (tests, previews, the menu's world) every call does nothing.

static var sink: Object = null


## Something of prototype `proto` did what `code` names (docs/PROTOCOL.md `steps`, `xl`) at `at`.
static func note(proto: int, code: String, at: Vector3, bus := "Environment") -> void:
	if sink != null:
		sink.play(proto, code, at, bus)


## Whether the bridge's list gives something a sound for `code`, so an older stand-in for it stays silent.
static func plays(code: String) -> bool:
	return sink != null and sink.plays(code)


## The same for an entity of the world by its unit number.
static func note_unit(unit: int, code: String, at: Vector3, bus := "Environment") -> void:
	if sink != null:
		sink.play_unit(unit, code, at, bus)


## A door seen open or shut (`key` says which): `opening` or `closing` sounds as it changes.
static func door(key: Variant, unit: int, open: bool, at: Vector3, opening: String, closing: String) -> void:
	if sink != null:
		sink.door(key, unit, open, at, opening, closing)


## An inserter's hand set off.
static func inserter(rec) -> void:
	if sink != null:
		sink.start_swing(rec)


## The bridge's word on an entity's state changed (`st`).
static func state_changed(rec, state: int) -> void:
	if sink != null:
		sink.state_changed(rec, state)


## A worm's pose this frame: 0 folded, 1 up, over 1 attacking.
static func worm(unit: int, activity: float, at: Vector3) -> void:
	if sink != null:
		sink.worm(unit, activity, at)


## A robot started or stopped mending something.
static func mending(unit: int, proto: int, on: bool) -> void:
	if sink != null:
		sink.mending(unit, proto, on)


## Something that moves (a unit, a spidertron) did what `code` names: its foot came down, it sets out to attack.
static func mover(unit: int, code: String, at: Vector3, bus := "Environment") -> void:
	if sink != null:
		sink.play_mover(unit, code, at, bus)


## A fire or cloud started on the ground.
static func ground_started(proto_name: String, at: Vector3) -> void:
	if sink != null:
		sink.ground_started(proto_name, at)
