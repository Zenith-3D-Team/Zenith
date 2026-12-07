extends RefCounted
## Factorio 2.0's pins (QOL M3; FFF-400): Alt+right click pins the entity or the place under the
## mouse, in the world or on the map (Factorio's `pin` control); the same click on it again takes the
## pin away. pins_hud.gd draws them (Factorio's pin marker where each is, an arrow at the screen's
## edge with the distance to one off the screen) and lists them under the minimap, where each can be
## looked at, edited (Factorio's "Pin settings": label, always visible, preview distance) or removed.
## With the spidertron remote held, a right click on a pin sends the selected spidertrons there (2.1.7).
##
## Factorio keeps a player's pins in the save (LuaPlayer::add_pin, get_pins), but the bridge's
## character has no player of its own on a headless server, so the client keeps them, per save (the
## welcome's `sid`, Bridge.save_id) in user://pins.cfg. A pinned vehicle, wagon or character is kept
## by its unit number and asked after once a second (`pin_q`, answered by `pinp`), so its pin follows
## it anywhere; one the bridge says is gone loses its pin. A pinned building stays where it was.
##
## --pins=off: no pins; Alt+right click does what it did before.

signal changed

const Switches := preload("res://scripts/switches.gd")

static var on := Switches.on("--pins")
## Where the pins are kept (the UI test points it elsewhere).
static var save_path := "user://pins.cfg"

## How often the pinned movers are asked after.
const QUERY_MSEC := 1000
## Factorio's default preview distance (LuaPlayer::add_pin's preview_distance) and its limit (uint16).
const PREVIEW_DISTANCE := 16
const PREVIEW_MAX := 65535
## Alt+right click this near a place pin (tiles) takes it away instead of pinning again.
const NEAR := 1.0

## The pins: {"i": index (unique, as LuaPin::index), "at": Vector2 (tiles), "si": surface index,
## "u": unit number (0: a place), "p": prototype name ("" a place), "m": a mover (asked after),
## "h": how high its marker stands (tiles), "lbl": label, "av": always visible, "pd": preview distance}.
var list: Array = []
var _next := 1
var _sid := "-"
var _last_query := -QUERY_MSEC


func _init() -> void:
	Bridge.message_received.connect(_on_message)


## Loads the save's pins when the save changed (Bridge.save_id), before anything reads them.
func use_save(sid: String = "") -> void:
	if sid == "":
		sid = Bridge.save_id
	if sid == _sid:
		return
	_sid = sid
	list.clear()
	_next = 1
	if sid == "":
		changed.emit()
		return
	var cfg := ConfigFile.new()
	if cfg.load(save_path) == OK:
		for rec in cfg.get_value(sid, "pins", []):
			if rec is Array and rec.size() >= 11:
				list.append({"i": int(rec[0]), "at": Vector2(float(rec[1]), float(rec[2])), "si": int(rec[3]), "u": int(rec[4]),
					"p": str(rec[5]), "m": bool(rec[6]), "h": float(rec[7]), "lbl": str(rec[8]), "av": bool(rec[9]), "pd": int(rec[10])})
				_next = maxi(_next, int(rec[0]) + 1)
	changed.emit()


func _save() -> void:
	changed.emit()
	if _sid == "" or _sid == "-":
		return
	var cfg := ConfigFile.new()
	cfg.load(save_path)
	var rows: Array = []
	for pin: Dictionary in list:
		var at: Vector2 = pin["at"]
		rows.append([pin["i"], at.x, at.y, pin["si"], pin["u"], pin["p"], pin["m"], pin["h"], pin["lbl"], pin["av"], pin["pd"]])
	if rows.is_empty():
		if cfg.has_section(_sid):
			cfg.erase_section(_sid)
	else:
		cfg.set_value(_sid, "pins", rows)
	cfg.save(save_path)


## Pins a place (unit 0) or an entity (its unit number and prototype name; `mover`: it moves, so
## it is asked after). The new pin, always visible with Factorio's preview distance and no label.
func add(at: Vector2, si: int, unit := 0, proto := "", mover := false, height := 0.0) -> Dictionary:
	var pin := {"i": _next, "at": at, "si": si, "u": unit, "p": proto, "m": mover and unit > 0, "h": height,
		"lbl": "", "av": true, "pd": PREVIEW_DISTANCE}
	_next += 1
	list.append(pin)
	_save()
	if pin["m"]:
		query(true)
	return pin


func remove(i: int) -> void:
	for k in list.size():
		if int(list[k]["i"]) == i:
			list.remove_at(k)
			_save()
			return


## Factorio's Pin settings: the label, whether its arrow always shows, its preview distance.
func edit(i: int, label: String, always: bool, preview: int) -> void:
	var pin := by_index(i)
	if pin.is_empty():
		return
	pin["lbl"] = label.strip_edges()
	pin["av"] = always
	pin["pd"] = clampi(preview, 0, PREVIEW_MAX)
	_save()


func by_index(i: int) -> Dictionary:
	for pin: Dictionary in list:
		if int(pin["i"]) == i:
			return pin
	return {}


## The pin on an entity (by unit number), or {}.
func of_unit(unit: int) -> Dictionary:
	if unit <= 0:
		return {}
	for pin: Dictionary in list:
		if int(pin["u"]) == unit:
			return pin
	return {}


## The place pin nearest `at` on surface `si` within NEAR tiles, or {}.
func place_near(at: Vector2, si: int) -> Dictionary:
	var best := {}
	var best_d := NEAR * NEAR
	for pin: Dictionary in list:
		if int(pin["u"]) == 0 and int(pin["si"]) == si:
			var d := (pin["at"] as Vector2).distance_squared_to(at)
			if d <= best_d:
				best_d = d
				best = pin
	return best


## Factorio's `pin` (Alt+right click) on an entity (unit > 0) or a place: a new pin, or the one
## already there taken away. "added" or "removed".
func toggle(at: Vector2, si: int, unit := 0, proto := "", mover := false, height := 0.0) -> String:
	var old := of_unit(unit) if unit > 0 else place_near(at, si)
	if not old.is_empty():
		remove(int(old["i"]))
		return "removed"
	add(at, si, unit, proto, mover, height)
	return "added"


## Where a pin is now: a mover the client sees where it is drawn, else its last known place.
func where(pin: Dictionary, movers = null) -> Vector2:
	if bool(pin["m"]) and movers != null:
		var p = movers.position_of(int(pin["u"]))
		if p is Vector3:
			return Vector2(p.x, p.z)
	return pin["at"]


## Asks the bridge where the pinned movers are (at most once a second unless `now`).
func query(now := false) -> void:
	var units: Array = []
	for pin: Dictionary in list:
		if bool(pin["m"]):
			units.append(int(pin["u"]))
	if units.is_empty() or (not Bridge.connected and not now):
		return
	var t := Time.get_ticks_msec()
	if now or t - _last_query >= QUERY_MSEC:
		_last_query = t
		Bridge.send({"t": "pin_q", "l": units})


func _on_message(msg: Dictionary) -> void:
	if str(msg.get("t", "")) != "pinp":
		return
	var lost := false
	if msg.get("l") is Array:
		for rec in msg["l"]:
			if rec is Array and rec.size() >= 4:
				var pin := of_unit(int(rec[0]))
				if not pin.is_empty():
					pin["at"] = Vector2(int(rec[1]), int(rec[2])) / 256.0
					pin["si"] = int(rec[3])
	var gone: Array = msg["g"] if msg.get("g") is Array else []
	for u in gone:
		var pin := of_unit(int(u))
		if not pin.is_empty() and bool(pin["m"]):
			list.erase(pin)
			lost = true
	# Where a mover is now isn't written down each second (the next query says it again), nor is the
	# list built again: its distances follow by themselves.
	if lost:
		_save()


## The distance text Factorio writes (core.cfg si-unit-meter, si-unit-kilometer).
static func distance_text(d: float) -> String:
	if d >= 1000.0:
		return "%.1f km" % (d / 1000.0)
	return "%d m" % roundi(d)
