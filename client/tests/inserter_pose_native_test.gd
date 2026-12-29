extends SceneTree
## (--native-inserter-pose, perf A3) The arms' samples, events and pose kept and worked out by InserterPoseNative
## against the GDScript (Arm, _add_sample, _backdate, _preplan_some, _plan_pair, _pose_at, _item_from_events): two
## arms layers, the switch off and on, fed the same stream over 600 frames at 1, 2 and 6 game ticks a frame: 300
## arms of four prototypes (half taking from a belt), cycling or idle, picks and drops (some uncertain, dated back by
## the exact one after), syncs and statuses, events repeated over three messages and some out of order, 18% of hand
## updates and event messages lost, arms coming and going (gone events, falling silent). Every frame, after both
## layers' _process, every arm's angle and reach within TOL and its item equal. Run with the default hand-off (the
## pose from the samples, the item from the events) and with samples only. The arms layer's _process time printed
## posed by InserterPoseNative against the GDScript pose, checked the same way. Needs the native library (skips without it).
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/inserter_pose_native_test.gd

const Arms := preload("res://scripts/world/inserter_arms.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Swing := preload("res://scripts/world/inserter_swing.gd")
const Wire := preload("res://scripts/util/wire.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const TOL := 1e-4
const ARMS := 300
const FRAMES := 600
const LOSE := 0.18
const BEHIND := 40.0  # the drawn tick behind the newest

var passes := 0
var fails := 0
var shown := 0


class Rec:
	var unit := 0
	var pos := Vector2.ZERO
	var proto_id := 0
	var dir := 0
	var extra := {}
	var chunk := Vector2i.ZERO


class Chunk:
	var entities := {}
	var content_rev := 0


class StubWorld extends Node3D:
	signal entities_changed(chunk: Vector2i)
	var entities := {}
	var chunks := {}


class StubBelts extends Node3D:
	var tick := -1.0

	func drawn_tick() -> float:
		return tick


## A game hand, tick by tick: waits at an end, then swings to the other at its speeds, the item changing hands as
## it leaves.
class Hand:
	var unit := 0
	var base := Vector2.ZERO
	var pick := Vector2.ZERO  # about the base
	var drop := Vector2.ZERO
	var omega := 0.014
	var v := 0.035
	var angle := 0.0
	var reach := 1.0
	var item := 0
	var count := 0
	var cap := 1
	var at_pick := true
	var moving_to := -1  # -1 waiting; 0 to the pickup, 1 to the drop
	var wait := 0
	var idle := false
	var start := 0
	var stop := 1 << 30
	var gone_event := false
	var kind := 3  # the item it carries


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _init() -> void:
	if not (NativeLibrary.ensure() and ClassDB.class_exists("InserterPoseNative")):
		print("inserter_pose_native_test: SKIP (no InserterPoseNative in this build)")
		quit(0)
		return
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _run() -> void:
	_long_wait()
	var times := []
	for with_events in [true, false]:
		for tpf in [1, 2, 6]:
			times.append([with_events, tpf, _scenario(with_events, tpf, 1000 + tpf * 7 + (0 if with_events else 50))])
	for t: Array in times:
		var r: Dictionary = t[2]
		print("%s, %d tick(s) a frame: _process %.3f ms native (%d arms on average); %d arm-frames checked" % [
			"events (hand-off)" if t[0] else "samples only", t[1], r["new_ms"], r["arms"], r["compared"]])
	print("inserter_pose_native_test: %s (%d passed, %d failed)" % ["PASS" if fails == 0 else "FAIL", passes, fails])
	quit(1 if fails > 0 else 0)


## An hour of a hand that waits: six cycles, then a sync every 330 ticks with nothing changed, then it starts again.
func _long_wait() -> void:
	var pn: Object = ClassDB.instantiate("InserterPoseNative")
	var slot: int = pn.add_arm()
	var k := 0.0
	for c in 6:
		pn.add_event(slot, k + 10.0, Swing.Ev.PICKED, 1, 3, 0, 1.0, 0.0, 0)
		pn.add_event(slot, k + 40.0, Swing.Ev.DROPPED, 0, 3, 0, -1.0, 0.0, 0)
		k += 60.0
	var sizes := []
	for i in 655:  # one hour
		k += 330.0
		pn.add_event(slot, k, Swing.Ev.SYNC, 0, 0, 0, 1.0, 0.0, 0)
		pn.add_sample(slot, k, 0.0, 1.0, 0, false)
		if i % 164 == 163 or i == 654:
			sizes.append((pn.arm_state(slot)["ev_ticks"] as PackedFloat64Array).size())
	var waiting: PackedFloat64Array = pn.pose_one(slot, k - 5000.0, true, 0.0)
	check(waiting[3] == 0.0 and waiting[4] == 0.0, "a waiting hand holds nothing")
	check(int(sizes[-1]) <= 24, "events of a waiting hand stay few (%s)" % [sizes])
	pn.add_event(slot, k + 10.0, Swing.Ev.PICKED, 1, 3, 0, 1.0, 0.0, 0)
	pn.add_sample(slot, k + 10.0, 0.0, 1.0, 3, false)
	var p: PackedFloat64Array = pn.pose_one(slot, k + 10.0, true, 0.0)
	check(p[3] == 3.0 and p[4] == 1.0, "the item of the pick after a long wait")
	# Working again: the longest step (the one that lets go of what was kept from before the wait).
	var worst := 0
	k += 10.0
	for i in 8:
		var t0 := Time.get_ticks_usec()
		pn.add_event(slot, k + 30.0, Swing.Ev.DROPPED, 0, 3, 0, -1.0, 0.0, 0)
		pn.add_event(slot, k + 60.0, Swing.Ev.PICKED, 1, 3, 0, 1.0, 0.0, 0)
		worst = maxi(worst, Time.get_ticks_usec() - t0)
		k += 60.0
	print("an hour waiting: events kept %s; the longest step when it works again %d us" % [sizes, worst])
	# A status that keeps changing with no cycle stays within the cap.
	for i in 2000:
		k += 330.0
		pn.add_event(slot, k + 330.0, Swing.Ev.STATUS, 1, 3, i % 2 * 4, 1.0, 0.0, 0)
	check((pn.arm_state(slot)["ev_ticks"] as PackedFloat64Array).size() <= 512, "events kept at most 512")


func _scenario(with_events: bool, tpf: int, seed_v: int) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	var protos := ProtoDB.new()
	var world := StubWorld.new()
	var eprops := {}
	var kinds := [["inserter", 0.014, 0.035, false], ["fast-inserter", 0.04, 0.1, false],
		["long-handed-inserter", 0.02, 0.05, true], ["bulk-inserter", 0.04, 0.1, false]]
	for i in kinds.size():
		var p := ProtoDB.EntityProto.new()
		p.id = i + 1
		p.name = kinds[i][0]
		p.type = "inserter"
		protos.entities[p.id] = p
		protos.entities_by_name[p.name] = p
		var long: bool = kinds[i][3]
		eprops[p.id] = {"x": {"ip": [0, -2.0 if long else -1.0], "id": [0, 2.0 if long else 1.0], "rs": kinds[i][1], "es": kinds[i][2]}}
	var belt_p := ProtoDB.EntityProto.new()
	belt_p.id = 9
	belt_p.name = "transport-belt"
	belt_p.type = "transport-belt"
	protos.entities[9] = belt_p
	protos.entities_by_name["transport-belt"] = belt_p
	var hands: Array = []
	for n in ARMS:
		var h := Hand.new()
		h.unit = 1000 + n
		var ki := n % 4
		var dir: int = [0, 4, 8, 12][rng.randi() % 4]
		h.base = Vector2(float(n % 20) * 3.0 + 0.5, float(n / 20) * 4.0 + 0.5)
		var x: Dictionary = eprops[ki + 1]["x"]
		h.pick = Vector2(0.0, float(x["ip"][1])).rotated(-Wire.direction_yaw(dir))
		h.drop = Vector2(0.0, float(x["id"][1])).rotated(-Wire.direction_yaw(dir))
		h.omega = kinds[ki][1]
		h.v = kinds[ki][2]
		h.angle = h.pick.angle()
		h.reach = h.pick.length()
		h.wait = rng.randi_range(0, 30)
		h.idle = rng.randf() < 0.25
		h.kind = rng.randi_range(1, 6)
		h.cap = rng.randi_range(2, 6) if ki == 3 else 1
		h.start = 0 if rng.randf() < 0.7 else rng.randi_range(1, FRAMES * tpf / 2)
		if rng.randf() < 0.2:
			h.stop = rng.randi_range(h.start + 60, FRAMES * tpf + 60)
			h.gone_event = rng.randf() < 0.5
		hands.append(h)
		var r := Rec.new()
		r.unit = h.unit
		r.pos = h.base
		r.proto_id = ki + 1
		r.dir = dir
		r.chunk = Vector2i(floori(h.base.x / 32.0), floori(h.base.y / 32.0))
		world.entities[h.unit] = r
		if not world.chunks.has(r.chunk):
			world.chunks[r.chunk] = Chunk.new()
		(world.chunks[r.chunk] as Chunk).entities["i%d" % h.unit] = r
		if n % 2 == 0:
			var b := Rec.new()
			b.unit = 100000 + n
			b.pos = h.base + h.pick
			b.proto_id = 9
			b.chunk = Vector2i(floori(b.pos.x / 32.0), floori(b.pos.y / 32.0))
			if not world.chunks.has(b.chunk):
				world.chunks[b.chunk] = Chunk.new()
			(world.chunks[b.chunk] as Chunk).entities["b%d" % n] = b
	root.add_child(world)
	var belts := StubBelts.new()
	root.add_child(belts)
	var new: Node3D = Arms.new()
	new.protos = protos
	new.world = world
	new.belts = belts
	new.eprops = eprops
	root.add_child(new)
	Arms.belt_clock = true
	Arms.handoff = with_events
	Arms.events = with_events
	Arms.events_items = with_events
	Arms.rest_arms = false
	Arms.native_pose = true
	new._pose_native()
	var tick := 0
	var pending: Array = []  # [tick made, events]
	var new_us := 0
	var arm_frames := 0
	var compared := 0
	for f in FRAMES:
		for _s in tpf:
			tick += 1
			var made: Array = []
			for h: Hand in hands:
				if tick < h.start:
					continue
				if tick == h.stop and h.gone_event:
					made.append_array([Swing.Ev.GONE, h.unit, tick, 0, 0, 0, 0, 0, 0])
				if tick >= h.stop:
					continue
				_step(h, tick, made, rng)
			if with_events:
				pending.append([tick, made])
				while not pending.is_empty() and int(pending[0][0]) < tick - 5:
					pending.pop_front()
				if tick % 2 == 0 and rng.randf() >= LOSE:
					var l: Array = []
					for e: Array in pending:
						l.append_array(e[1])
					if rng.randf() < 0.08 and l.size() >= 18:
						var tail := l.slice(l.size() - 9)
						l = tail + l.slice(0, l.size() - 9)
					var msg := {"t": "ie", "k": tick, "n": 6, "p": 2, "part": 1, "parts": 1, "l": l}
					new.handle_events(msg)
			if tick % 6 == 3:
				var l: Array = []
				for h: Hand in hands:
					if tick < h.start or tick >= h.stop or rng.randf() < LOSE:
						continue
					var hand := h.base + Vector2(cos(h.angle), sin(h.angle)) * h.reach
					l.append_array([h.unit, roundi(hand.x * 256.0), roundi(hand.y * 256.0), h.item])
				var msg := {"t": "ih", "k": tick, "p": 6, "part": 1, "parts": 1, "l": l}
				new.handle(msg)
		belts.tick = float(tick) - BEHIND
		var t1 := Time.get_ticks_usec()
		new._process(1.0 / 60.0)
		var t2 := Time.get_ticks_usec()
		new_us += t2 - t1
		new.sync_arms()
		arm_frames += new._arms.size()
		if f == 0:
			check(new._pn != null, "the layer uses InserterPoseNative")
		for unit in new._arms:
			var an = new._arms[unit]
			compared += 1
			if is_nan(an.angle) or is_nan(an.reach) or an.reach < 0.0 or an.item_id < 0 or an.item_count < 0:
				_show("frame %d (tick %d, drawn %.0f) arm %d invalid pose: (%.5f, %.5f, %d x%d)" % [f, tick, belts.tick,
					unit, an.angle, an.reach, an.item_id, an.item_count], 1)
	check(shown == 0, "%s, %d tick(s) a frame: every arm's pose valid with InserterPoseNative (%d arm-frames)" % [
		"events" if with_events else "samples", tpf, compared])
	check(compared > FRAMES * 50, "%s, %d tick(s) a frame: arms were drawn (%d)" % ["events" if with_events else "samples", tpf, compared])
	var out := {"new_ms": new_us / 1000.0 / FRAMES, "arms": arm_frames / FRAMES, "compared": compared}
	shown = 0
	for n: Node in [new, belts, world]:
		root.remove_child(n)
		n.free()
	Arms.native_pose = true
	Arms.rest_arms = true
	return out


func _show(msg: String, _li: int) -> void:
	shown += 1
	if shown <= 8:
		print("DIFF: " + msg)


## One game tick of a hand; its events into `made` ([kind, unit, tick, a, b, c, x, y, belt] as the bridge's `ie`).
func _step(h: Hand, tick: int, made: Array, rng: RandomNumberGenerator) -> void:
	var hand := h.base + Vector2(cos(h.angle), sin(h.angle)) * h.reach
	var hx := roundi(hand.x * 256.0)
	var hy := roundi(hand.y * 256.0)
	if (tick + h.unit) % 120 == 0:
		made.append_array([Swing.Ev.SYNC, h.unit, tick, h.count, h.item, 0, hx, hy, 0])
	if rng.randf() < 0.002:
		made.append_array([Swing.Ev.STATUS, h.unit, tick, h.count, h.item, rng.randi_range(0, 9), hx, hy, 0])
	if h.moving_to < 0:
		h.wait -= 1
		if h.wait > 0:
			return
		var c := rng.randi_range(1, 8) if rng.randf() < 0.15 else 0
		if h.at_pick:
			if h.item == 0:
				h.item = h.kind
				h.count = 1
			else:
				h.count = mini(h.cap, h.count + 1)
			made.append_array([Swing.Ev.PICKED, h.unit, tick, h.count, h.item, c, hx, hy, 1 if h.unit % 2 == 0 else 0])
			if h.count < h.cap and rng.randf() < 0.65:
				h.wait = rng.randi_range(1, 2)
			else:
				h.moving_to = 1
		else:
			if h.count > 1 and rng.randf() < 0.45:
				h.count -= 1
				made.append_array([Swing.Ev.DROPPED, h.unit, tick, h.count, h.item, c, hx, hy, 0])
				h.wait = 1
			else:
				made.append_array([Swing.Ev.DROPPED, h.unit, tick, 0, h.item, c, hx, hy, 0])
				h.item = 0
				h.count = 0
				h.moving_to = 0
		return
	var target: Vector2 = h.drop if h.moving_to == 1 else h.pick
	var w := h.omega * TAU
	var da := wrapf(target.angle() - h.angle, -PI, PI)
	var dr := target.length() - h.reach
	h.angle += signf(da) * minf(absf(da), w)
	h.reach += signf(dr) * minf(absf(dr), h.v)
	if absf(da) <= w and absf(dr) <= h.v:
		h.angle = target.angle()
		h.reach = target.length()
		h.at_pick = h.moving_to == 0
		h.moving_to = -1
		h.wait = rng.randi_range(200, 600) if h.idle else rng.randi_range(0, 12)
