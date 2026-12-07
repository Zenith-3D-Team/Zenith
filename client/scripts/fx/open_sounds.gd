extends RefCounted
## What an entity's window plays as it opens and closes (v032-open-sounds): its prototype's own
## open_sound / close_sound (machines, chests, inserters, belts, vehicles' doors...), which the runtime
## can't read, so the bridge's data stage lists them (mining_sounds.lua) and `eprops` carries them as
## `os` / `cs` `[sound, volume x 100]`, the sound the file of its first variation without its number
## ("base/sound/machine-open"). An entity with none plays Factorio's UtilitySounds machine_gui_open /
## machine_gui_close (`eprops` `ou`), a ghost's window the entity-ghost prototype's own (`og`).
## GUI sounds, as Factorio's ("gui-effect"): flat on the UI bus, its volume from the Settings.
##
## `--open-sounds=on` (default) as above, `own` only entities' own sounds (no default for one without),
## `off` none, as before.

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Switches := preload("res://scripts/switches.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")

## proto id -> [open or null, close or null], each [prefix, volume (0..)].
static var own := {}
## [open, close] of UtilitySounds machine_gui_*; null for one the bridge didn't send.
static var defaults: Array = [null, null]
## [open, close] of the entity-ghost prototype.
static var ghost: Array = [null, null]
## The last one played, [file, volume, bus], for tests.
static var last: Array = []


static func mode() -> String:
	var m := Switches.value("--open-sounds", "on")
	return m if m in ["on", "own", "off"] else "on"


## [prefix, volume] from the wire's [prefix, volume x 100]; null for anything else.
static func _sound(v: Variant) -> Variant:
	if v is Array and (v as Array).size() >= 2 and str(v[0]) != "":
		return [str(v[0]), maxf(0.0, float(v[1]) / 100.0)]
	return null


static func _pair(v: Variant) -> Array:
	if v is Array and (v as Array).size() >= 2:
		return [_sound(v[0]), _sound(v[1])]
	return [null, null]


## Takes an `eprops` message's window sounds (a bridge before them sends none: nothing plays).
static func take_eprops(msg: Dictionary) -> void:
	own = {}
	var list = msg.get("l")
	if list is Array:
		for rec in list:
			if rec is Array and rec.size() >= 5 and rec[4] is Dictionary:
				var x: Dictionary = rec[4]
				var o: Variant = _sound(x.get("os"))
				var c: Variant = _sound(x.get("cs"))
				if o != null or c != null:
					own[int(rec[0])] = [o, c]
	defaults = _pair(msg.get("ou"))
	ghost = _pair(msg.get("og"))
	_warm()


## Starts decoding the ones nearly every window plays, so the first open isn't silent.
static func _warm() -> void:
	for s in [defaults[0], defaults[1], ghost[0], ghost[1]]:
		if s != null:
			for f in SoundBank.variants(str(s[0])):
				SoundBank.stream_soon(f)


## The sound `[prefix, volume]` the window of `proto_id` (a ghost's when `is_ghost`) plays on opening,
## or closing; null for none.
static func sound_for(proto_id: int, is_ghost: bool, closing: bool) -> Variant:
	var m := mode()
	if m == "off":
		return null
	var i := 1 if closing else 0
	var pair: Array = ghost if is_ghost else own.get(proto_id, [null, null])
	if pair[i] != null:
		return pair[i]
	return defaults[i] if m == "on" else null


## Plays it on the UI bus. False when there's none or its file isn't in the player's install.
static func play(proto_id: int, is_ghost: bool, closing: bool) -> bool:
	var s: Variant = sound_for(proto_id, is_ghost, closing)
	if s == null:
		return false
	var files := SoundBank.variants(str(s[0]))
	if files.is_empty():
		return false
	var file := files[randi() % files.size()]
	last = [file, float(s[1]), "UI"]
	Sfx.play_ui(file, float(s[1]), "ui/" + ("close" if closing else "open"))
	return true

