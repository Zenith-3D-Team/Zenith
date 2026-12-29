extends SceneTree
## Mods' planes (planes.gd) at their height: `mv` messages recorded from a real headless Factorio with the mods
## (tools/live/planes_live.py --record), against what the game had every tick (speed, whether the plane collides), and
## stand-ins for the rest: a legged one, an older bridge, turning, shots, the cost of 50.
## Run via --headless --audio-driver Dummy --path client -s res://tests/planes_test.gd [-- --recording=FILE].

const TestEnv := preload("res://tests/test_env.gd")
const Avatar := preload("res://scripts/player/avatar.gd")
const Movers := preload("res://scripts/world/movers.gd")
const Planes := preload("res://scripts/world/planes.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")

const RECORDING := "res://tests/fixtures/planes_flight.json"
const STEP := 1.0 / 60.0
const ON_GROUND := 0.05  # tiles
const TREES := 3.0

var fails := 0


## What one plane was drawn as, frame by frame, by the plane it is of (its cars change).
class Seen:
	var rows: Array = []  # [drawn tick, x, height, z, pitch, roll]


func _initialize() -> void:
	TestEnv.isolate("planes-test")
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _run() -> void:
	var path := RECORDING
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--recording="):
			path = a.trim_prefix("--recording=")
	var recording: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	_recorded(recording["realism"], true)
	_recorded(recording["alone"], false)
	_older_bridge(recording["realism"])
	_legged()
	_turning_and_riding()
	_cost()
	_off(recording["realism"])
	print("planes_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(0 if fails == 0 else 1)


func _layer(rows: Array, eprops: Array) -> Movers:
	var protos := ProtoDB.new()
	protos.add_entities(rows)
	var movers := Movers.new()
	movers.protos = protos
	root.add_child(movers)
	movers.set_process(false)
	movers.vehicles.set_process(false)
	for r: Array in eprops:  # (as ui_model.gd keeps them)
		movers.eprops[int(r[0])] = {"x": r[4] if r.size() > 4 else {}}
	return movers


## No model here: as if the pack had one.
func _as_models(movers: Movers) -> void:
	for m in movers._movers.values():
		m.card = null


## Plays a recording through the layer: {plane's number: Seen}.
func _play(movers: Movers, rec: Dictionary) -> Dictionary:
	var plane_of := {}
	for r: Array in rec["log"]:
		plane_of[int(r[1])] = int(r[4])
	var out := {}
	for m: Array in rec["mv"]:
		movers.handle({"t": "mv", "k": int(m[0]), "p": int(m[1]), "part": 1, "parts": 1, "l": m[2]})
		_as_models(movers)
		for f in 2:
			movers._process_movers(STEP)
			for unit: int in movers._movers:
				var mover = movers._movers[unit]
				var i: int = plane_of[unit]
				if not out.has(i):
					out[i] = Seen.new()
				var p: Vector3 = mover.node.position
				(out[i] as Seen).rows.append([movers.clock.tick - mover.lag, p.x, p.y, p.z,
					mover.node.rotation.x, mover.node.rotation.z])
	return out


func _recorded(rec: Dictionary, realism: bool) -> void:
	var movers := _layer(rec["protos"], rec["eprops"])
	var seen := _play(movers, rec)
	var name := "with AircraftRealism" if realism else "without it"
	_check(seen.size() >= 1, "%s: planes drawn" % name)
	for i: int in seen:
		var truth := {}  # tick -> [speed, collides, x, y]
		for r: Array in rec["log"]:
			if int(r[4]) == i:
				truth[int(r[0])] = [float(r[2]), int(r[3]) == 1, float(r[5]) / 256.0, float(r[6]) / 256.0]
		var top := 0.0
		var in_ground := 0.0  # highest while the game's plane collides
		var low := INF  # lowest while it is well up (a second after take-off and two before landing)
		var off := 0.0
		var step := 0.0
		var sink := 0.0
		var nose := 0.0
		var bank := 0.0
		var line := []
		var was: Array = []
		var up_since := -1
		var lands := -1
		for t: int in truth:
			if realism and not truth[t][1]:
				if up_since < 0:
					up_since = t
				lands = t
		for r: Array in (seen[i] as Seen).rows:
			var t := roundi(r[0])
			if not truth.has(t):
				continue
			var now: Array = truth[t]
			top = maxf(top, r[2])
			nose = maxf(nose, r[4])
			bank = maxf(bank, absf(r[5]))
			# (Two ticks' grace: the messages come every other tick.)
			if now[1] and (truth.get(t - 2, now) as Array)[1] and (truth.get(t + 2, now) as Array)[1]:
				in_ground = maxf(in_ground, r[2])
			if realism and t > up_since + 60 and t < lands - 60:
				low = minf(low, r[2])
			off = maxf(off, Vector2(r[1] - now[2], r[3] - now[3]).length())
			if not was.is_empty():
				step = maxf(step, absf(r[2] - was[2]))
				sink = maxf(sink, Vector2(r[1] - was[1], r[3] - was[3]).length() - now[0] * 1.0)
			if t % 60 == 0 and (line.is_empty() or line[-1][0] != t):
				line.append([t, now[0], snappedf(r[2], 0.1)])
			was = r
		var last: Array = (seen[i] as Seen).rows[-1]
		print("plane %d %s: top %.1f, %.2f while it collides, from %.1f in flight, %.2f tiles a frame at most, off its spot %.2f, nose %.2f bank %.2f"
			% [i, name, top, in_ground, low, step, off, nose, bank])
		print("  [tick, speed, height] ", line)
		_check(top > Planes.CLEAR - 1.0, "plane %d %s: flies over everything (%.1f)" % [i, name, top])
		_check(step < 0.4, "plane %d %s: no jump in height (%.2f in a frame)" % [i, name, step])
		_check(sink < 1.0, "plane %d %s: nor along its way, its cars' change included (%.2f)" % [i, name, sink])
		_check(absf(last[2]) < ON_GROUND, "plane %d %s: stands on the ground at the end (%.2f)" % [i, name, last[2]])
		_check(nose > 0.02 and absf(last[4]) < 0.02 and absf(last[5]) < 0.02, "plane %d %s: nose up, level again" % [i, name])
		if realism:
			_check(in_ground < 0.3, "plane %d: on the ground while the game lets it collide (%.2f)" % [i, in_ground])
			_check(low > TREES, "plane %d: over trees and walls from a second after take-off (%.2f)" % [i, low])
	_check(movers._movers.size() == seen.size(), "%s: one car a plane at the end" % name)
	movers.free()


func _older_bridge(rec: Dictionary) -> void:
	var movers := _layer(rec["protos"], [])
	var top := 0.0
	for s: Seen in _play(movers, rec).values():
		for r: Array in s.rows:
			top = maxf(top, absf(r[2]))
	_check(top == 0.0 and movers.planes.is_empty(), "a bridge without `air`: on the ground, as before (%.2f)" % top)
	movers.free()


func _off(rec: Dictionary) -> void:
	Planes.enabled = false
	var movers := _layer(rec["protos"], rec["eprops"])
	var top := 0.0
	for s: Seen in _play(movers, rec).values():
		for r: Array in s.rows:
			top = maxf(top, absf(r[2]))
	_check(top == 0.0 and movers.planes.is_empty(), "--plane-height=off: on the ground, as before (%.2f)" % top)
	movers.free()
	Planes.enabled = true


func _stand_ins() -> Movers:
	return _layer([[10, "plane", "car", -1.0, -1.0, 1.0, 1.0, 1, 1, 1, 1, 1], [11, "plane-flying", "car", -1.0, -1.0, 1.0, 1.0, 1, 1, 1, 1, 1],
		[12, "walker", "spider-vehicle", -1.0, -1.0, 1.0, 1.0, 1, 1, 1, 1, 1], [13, "car", "car", -1.0, -1.0, 1.0, 1.0, 1, 1, 1, 1, 1]],
		[[11, 0, 0, 0, {"air": [0.4, 1.6, 0, 10]}], [12, 0, 0, 0, {"air": [0, 0, 2, 0]}]])


func _legged() -> void:
	var movers := _stand_ins()
	for i in 60:
		var k := 1000 + i * 2
		movers.handle({"t": "mv", "k": k, "p": 2, "part": 1, "parts": 1, "l": [[1, 12, 2560, 2560, 0], [2, 13, 5120 + i * 200, 2560, 250]]})
		_as_models(movers)
		for f in 2:
			movers._process_movers(STEP)
	_check(is_equal_approx(movers.node_of(1).position.y, 2.0), "a legged one hovers at its prototype's height, %.2f" % movers.node_of(1).position.y)
	_check(movers.node_of(2).position.y == 0.0 and not movers.planes._planes.has(2), "a fast car stays on the road")
	movers.free()

	# Sent off east, then back west at once: its body still looks east on the way.
	movers = _stand_ins()
	var x := 0.0
	var speed := 0.0
	var was := -1.0
	var drop := 0.0
	var low := INF
	for i in 400:
		speed = move_toward(speed, 0.5 if i < 150 else -0.5 if i < 320 else 0.0, 0.03)
		x += speed * 2.0
		movers.handle({"t": "mv", "k": 1000 + i * 2, "p": 2, "part": 1, "parts": 1, "l": [[1, 12, roundi(x * 256.0), 2560, 250]]})
		_as_models(movers)
		for f in 2:
			movers._process_movers(STEP)
			var y: float = movers.node_of(1).position.y
			if was >= 0.0:
				drop = maxf(drop, was - y)
			was = y
			if i > 230 and i < 310:
				low = minf(low, y)
	_check(low > Planes.CLEAR - 0.5, "a legged one sent back flies as high backwards (%.2f)" % low)
	_check(drop < 0.2, "and comes down gently (%.2f in a frame)" % drop)
	_check(absf(was - 2.0) < 0.05, "to its prototype's height (%.2f)" % was)
	movers.free()


## Round and round at a steady speed with the player in it, landing in between by nothing but a change of its car.
func _turning_and_riding() -> void:
	var movers := _stand_ins()
	movers.avatar = Avatar.new()
	movers.avatar.vehicle = 5
	movers.driven = 5
	var drop := 0.0
	var was := -1.0
	var jump := 0.0
	var speed := 0.3
	var way := 0.0  # radians round
	var up := false
	for i in 500:
		var k := 1000 + i * 2
		speed = minf(speed + 0.004, 0.9)
		way += speed * 2.0 / 40.0
		var now_up := speed > 0.4
		if now_up and not up:
			up = true
		var unit := 6 if up else 5
		movers.handle({"t": "mv", "k": k, "p": 2, "part": 1, "parts": 1, "l": [[unit, 11 if up else 10,
			roundi(sin(way) * 40.0 * 256.0), roundi(-cos(way) * 40.0 * 256.0), roundi(fposmod(0.25 + way / TAU, 1.0) * 1000.0)]]})
		_as_models(movers)
		for f in 2:
			movers._process_movers(STEP)
			var lift: float = movers.avatar.camera_lift().y
			if was >= 0.0:
				jump = maxf(jump, absf(lift - was))
				drop = maxf(drop, was - lift)
			was = lift
		# The player's own state names the new car some messages later.
		if up and speed > 0.45:
			movers.driven = 6
			movers.avatar.vehicle = 6
	var node := movers.node_of(6)
	_check(movers.node_of(5) == null and node.position.y > Planes.CLEAR - 0.5, "up, in its other car")
	_check(absf(was - node.position.y) < 0.01, "the rider's camera is with it: %.2f of %.2f" % [was, node.position.y])
	_check(jump < 0.4 and drop < 0.05, "without a jump or drop while the cars change (%.2f, %.2f)" % [jump, drop])
	_check(node.rotation.z < -0.1, "banked into its turn to the right: %.2f" % node.rotation.z)
	var muzzle: Vector3 = movers.avatar._own_muzzle()
	_check(muzzle.y > node.position.y, "its shots start at its height: %.2f" % muzzle.y)
	_check(movers.planes.height_near(movers, Vector2(movers._movers[6].target.x, movers._movers[6].target.z)) > Planes.CLEAR - 0.5,
		"other players' shots too")
	_check((movers.position_of(6) as Vector3).y == node.position.y, "position_of: where it is drawn (name, bars, selection)")
	movers.reset()
	_check(movers.planes.is_empty(), "forgotten with the world")
	movers.avatar.free()
	movers.free()


func _cost() -> void:
	var movers := _stand_ins()
	for i in 150:
		var l := []
		for u in 50:
			l.append([100 + u, 11, roundi((u * 6.0 + i * 1.5) * 256.0), u * 1536, 250])
		movers.handle({"t": "mv", "k": 1000 + i * 2, "p": 2, "part": 1, "parts": 1, "l": l})
		_as_models(movers)
		for f in 2:
			movers._process_movers(STEP)
	var t0 := Time.get_ticks_usec()
	for i in 200:
		movers.planes.step(movers, movers.clock.tick, STEP)
	var each := (Time.get_ticks_usec() - t0) / 200.0
	print("50 planes in the air: %.0f us a frame" % each)
	_check(movers.planes._planes.size() == 50 and each < 2000.0, "50 planes cost %.0f us a frame" % each)
	movers.free()
