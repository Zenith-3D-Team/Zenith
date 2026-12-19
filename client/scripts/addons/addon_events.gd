extends Node
## api.events: things worth watching, worked out by the client from what the bridge already sends
## (nothing extra is asked of the game), as signals, and the last few as a list (recent()).
## Like everything the client knows they are seen only near the focus (trains, fights) or
## anywhere on the surface shown (rocket launches) or in the game (platforms, players).
##
## Positions are Godot's (x east, z south, tiles; y 0 on the ground).

## A train with a carriage near the focus left the stop it was at, or arrived at one.
## Backing signals exposed through getters below so Bridge / model hooks and `_process` stay off
## until an add-on actually touches a signal (`--addon-lazy-hooks=off` connects eagerly as before).
signal _train_departed(train_id: int, stop_unit: int, position: Vector3)
signal _train_arrived(train_id: int, stop_unit: int, position: Vector3)
## A rocket launch was ordered at a silo on the surface shown (it lifts off a few seconds later).
signal _rocket_launched(silo_unit: int, position: Vector3)
## Enemies started attacking, or turrets started firing, where nothing had for FIGHT_QUIET seconds;
## and a fight that stayed quiet that long ended. `size`: attackers and turrets seen in it so far.
signal _fight_started(position: Vector3, size: int)
signal _fight_ended(position: Vector3)
## A space platform left a planet, or arrived at one (`location`: the planet).
signal _platform_departed(platform: int, location: String)
signal _platform_arrived(platform: int, location: String)
## A player connected or left.
signal _player_joined(player_name: String)
signal _player_left(player_name: String)

var train_departed: Signal:
	get:
		_want_trains()
		return _train_departed
var train_arrived: Signal:
	get:
		_want_trains()
		return _train_arrived
var rocket_launched: Signal:
	get:
		_want_rocket()
		return _rocket_launched
var fight_started: Signal:
	get:
		_want_fights()
		return _fight_started
var fight_ended: Signal:
	get:
		_want_fights()
		return _fight_ended
var platform_departed: Signal:
	get:
		_want_platform()
		return _platform_departed
var platform_arrived: Signal:
	get:
		_want_platform()
		return _platform_arrived
var player_joined: Signal:
	get:
		_want_players()
		return _player_joined
var player_left: Signal:
	get:
		_want_players()
		return _player_left

const Switches := preload("res://scripts/switches.gd")

## Seconds without shots or attacks that end a fight; tiles within which attacks are one fight.
const FIGHT_QUIET := 10.0
const FIGHT_REACH := 48.0
const KEEP := 40

var _main = null
## Ongoing fights: [{position (Vector2), since, last (seconds), units {unit: true}}].
var _fights: Array = []
## Train id -> the stop it was at (0 none), from the last `tr`.
var _train_stops := {}
var _connected := {}  # player name -> true
var _recent: Array = []  # newest first: {kind, time, position, ...}
var _fights_wanted := false
var _trains_wanted := false
var _rocket_wanted := false
var _platform_wanted := false
var _players_wanted := false


func _init() -> void:
	set_process(false)


func _lazy_on() -> bool:
	return Switches.on("--addon-lazy-hooks")


func _want_fights() -> void:
	_fights_wanted = true
	_sync()


func _want_trains() -> void:
	_trains_wanted = true
	_sync()


func _want_rocket() -> void:
	_rocket_wanted = true
	_sync()


func _want_platform() -> void:
	_platform_wanted = true
	_sync()


func _want_players() -> void:
	_players_wanted = true
	_sync()


## Re-checks signal connection counts (e.g. after an add-on stops) and drops idle hooks.
func refresh() -> void:
	if not _lazy_on():
		_sync()
		return
	_fights_wanted = not _fight_started.get_connections().is_empty() or not _fight_ended.get_connections().is_empty()
	_trains_wanted = not _train_departed.get_connections().is_empty() or not _train_arrived.get_connections().is_empty()
	_rocket_wanted = not _rocket_launched.get_connections().is_empty()
	_platform_wanted = not _platform_departed.get_connections().is_empty() or not _platform_arrived.get_connections().is_empty()
	_players_wanted = not _player_joined.get_connections().is_empty() or not _player_left.get_connections().is_empty()
	if not _fights_wanted:
		_fights.clear()
	if not _trains_wanted:
		_train_stops.clear()
	if not _players_wanted:
		_connected.clear()
	_sync()


## Starts watching a game (main.gd's nodes; addon_host.gd calls it).
func attach(main_node) -> void:
	detach()
	_main = main_node
	_sync()


func _connect_sig(s: Signal, f: Callable, on: bool) -> void:
	if on and not s.is_connected(f):
		s.connect(f)
	elif not on and s.is_connected(f):
		s.disconnect(f)


func _sync() -> void:
	var active := _main != null
	var eager := not _lazy_on()
	var want_fights := active and (eager or _fights_wanted or not _fight_started.get_connections().is_empty() or not _fight_ended.get_connections().is_empty())
	var want_trains := active and (eager or _trains_wanted or not _train_departed.get_connections().is_empty() or not _train_arrived.get_connections().is_empty())
	var want_rocket := active and (eager or _rocket_wanted or not _rocket_launched.get_connections().is_empty())
	var want_platform := active and (eager or _platform_wanted or not _platform_departed.get_connections().is_empty() or not _platform_arrived.get_connections().is_empty())
	var want_players := active and (eager or _players_wanted or not _player_joined.get_connections().is_empty() or not _player_left.get_connections().is_empty())
	_connect_sig(Bridge.message_received, _on_message, want_fights)
	set_process(want_fights)
	var model = _model()
	if model != null:
		_connect_sig(model.trains_changed, _on_trains, want_trains)
		_connect_sig(model.rocket_launched, _on_rocket, want_rocket)
		_connect_sig(model.platform_state_changed, _on_platform, want_platform)
		_connect_sig(model.players_changed, _on_players, want_players)


func detach() -> void:
	if Bridge.message_received.is_connected(_on_message):
		Bridge.message_received.disconnect(_on_message)
	var model = _model()
	if model != null:
		for pair in [[model.trains_changed, _on_trains], [model.rocket_launched, _on_rocket],
				[model.platform_state_changed, _on_platform], [model.players_changed, _on_players]]:
			if (pair[0] as Signal).is_connected(pair[1]):
				(pair[0] as Signal).disconnect(pair[1])
	set_process(false)
	_main = null
	_fights.clear()
	_train_stops.clear()
	_connected.clear()
	_recent.clear()
	_fights_wanted = not _fight_started.get_connections().is_empty() or not _fight_ended.get_connections().is_empty()
	_trains_wanted = not _train_departed.get_connections().is_empty() or not _train_arrived.get_connections().is_empty()
	_rocket_wanted = not _rocket_launched.get_connections().is_empty()
	_platform_wanted = not _platform_departed.get_connections().is_empty() or not _platform_arrived.get_connections().is_empty()
	_players_wanted = not _player_joined.get_connections().is_empty() or not _player_left.get_connections().is_empty()


## The last events, newest first, at most `seconds` old: [{kind ("train_departed",
## "train_arrived", "rocket_launched", "fight_started", "fight_ended", "platform_departed",
## "platform_arrived", "player_joined", "player_left"), time (seconds since Zenith started),
## age (seconds), position (Vector3, or null), and the signal's other values by name}].
func recent(seconds := 60.0) -> Array:
	var now := _now()
	var out: Array = []
	for e: Dictionary in _recent:
		if now - float(e["time"]) > seconds:
			break
		var copy := e.duplicate()
		copy["age"] = now - float(e["time"])
		out.append(copy)
	return out


## Fights going on now: [{position (Vector3), since (seconds ago it started), size}].
func fights() -> Array:
	var now := _now()
	var out: Array = []
	for f: Dictionary in _fights:
		var p: Vector2 = f["position"]
		out.append({"position": Vector3(p.x, 0.0, p.y), "since": now - float(f["since"]), "size": (f["units"] as Dictionary).size()})
	return out


func _process(_delta: float) -> void:
	if _lazy_on() and _fight_started.get_connections().is_empty() and _fight_ended.get_connections().is_empty():
		_fights_wanted = false
		_fights.clear()
		_sync()
		return
	var now := _now()
	for i in range(_fights.size() - 1, -1, -1):
		var f: Dictionary = _fights[i]
		if now - float(f["last"]) > FIGHT_QUIET:
			_fights.remove_at(i)
			var p: Vector2 = f["position"]
			_emit("fight_ended", Vector3(p.x, 0.0, p.y), {})


func _on_message(msg: Dictionary) -> void:
	if _lazy_on() and _fight_started.get_connections().is_empty() and _fight_ended.get_connections().is_empty():
		return
	match str(msg.get("t", "")):
		"en":
			var l = msg.get("l")
			if l is Array:
				var i := 0
				while i + 2 < l.size():
					_fight_at(Vector2(int(l[i + 1]), int(l[i + 2])) / 256.0, int(l[i]))
					i += 3
		"tf":
			_fight_at(Vector2(int(msg.get("x", 0)), int(msg.get("y", 0))) / 256.0, int(msg.get("u", 0)))


## An attack on (or a shot at) a point: part of a fight there, or a new one.
func _fight_at(at: Vector2, unit: int) -> void:
	var now := _now()
	for f: Dictionary in _fights:
		var p: Vector2 = f["position"]
		if p.distance_to(at) <= FIGHT_REACH:
			f["position"] = p.lerp(at, 0.1)
			f["last"] = now
			(f["units"] as Dictionary)[unit] = true
			return
	_fights.append({"position": at, "since": now, "last": now, "units": {unit: true}})
	_emit("fight_started", Vector3(at.x, 0.0, at.y), {"size": 1})


func _on_trains() -> void:
	var model = _model()
	if model == null:
		return
	var seen := {}
	for id in model.trains:
		var t: Dictionary = model.trains[id]
		var stop := int(t["station"])
		seen[id] = stop
		if not _train_stops.has(id):
			continue
		var was := int(_train_stops[id])
		var units: Array = t["carriages"]
		var at := _position_of(int(units[0]) if not units.is_empty() else 0)
		if was != 0 and stop == 0:
			_emit("train_departed", at, {"train_id": int(id), "stop_unit": was})
		elif was == 0 and stop != 0:
			_emit("train_arrived", at, {"train_id": int(id), "stop_unit": stop})
	_train_stops = seen


func _on_rocket(silo: int, at: Vector2, surface: String) -> void:
	var rockets = _main.get("rockets") if _main != null else null
	var shown := str(rockets.surface) if rockets != null else ""
	if shown != "" and surface != "" and surface != shown:
		return
	_emit("rocket_launched", Vector3(at.x, 0.0, at.y), {"silo_unit": silo})


func _on_platform(platform: int, state: String, old_state: String, location: String) -> void:
	if state == "on_the_path" and old_state == "waiting_at_station":
		_emit("platform_departed", null, {"platform": platform, "location": location})
	elif state == "waiting_at_station" and old_state == "on_the_path":
		_emit("platform_arrived", null, {"platform": platform, "location": location})


func _on_players() -> void:
	var model = _model()
	if model == null:
		return
	var now := {}
	for p: Dictionary in model.players:
		if bool(p["connected"]):
			now[str(p["name"])] = true
	var first := _connected.is_empty() and not now.is_empty() and _recent.is_empty()
	if not first:
		for n in now:
			if not _connected.has(n):
				_emit("player_joined", null, {"player_name": n})
		for n in _connected:
			if not now.has(n):
				_emit("player_left", null, {"player_name": n})
	_connected = now


func _emit(kind: String, at, extra: Dictionary) -> void:
	var e := {"kind": kind, "time": _now(), "position": at}
	e.merge(extra)
	_recent.push_front(e)
	if _recent.size() > KEEP:
		_recent.resize(KEEP)
	match kind:
		"train_departed": _train_departed.emit(int(extra["train_id"]), int(extra["stop_unit"]), at)
		"train_arrived": _train_arrived.emit(int(extra["train_id"]), int(extra["stop_unit"]), at)
		"rocket_launched": _rocket_launched.emit(int(extra["silo_unit"]), at)
		"fight_started": _fight_started.emit(at, int(extra["size"]))
		"fight_ended": _fight_ended.emit(at)
		"platform_departed": _platform_departed.emit(int(extra["platform"]), str(extra["location"]))
		"platform_arrived": _platform_arrived.emit(int(extra["platform"]), str(extra["location"]))
		"player_joined": _player_joined.emit(str(extra["player_name"]))
		"player_left": _player_left.emit(str(extra["player_name"]))


func _position_of(unit: int) -> Vector3:
	var layer = _main.get("movers") if _main != null else null
	if layer == null or unit == 0:
		return Vector3.ZERO
	var p = layer.position_of(unit)
	return p if p is Vector3 else Vector3.ZERO


func _model():
	if _main == null:
		return null
	var hud = _main.get("hud")
	return hud.ui.model if hud != null and hud.get("ui") != null else null


static func _now() -> float:
	return Time.get_ticks_msec() / 1000.0
