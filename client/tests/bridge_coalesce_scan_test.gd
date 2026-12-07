extends Node
## --coalesce-scan=kinds (bridge.gd _coalesce_skips over the bulk queue): the pass that finds snapshot
## messages to coalesce reads a byte per waiting message and skips the pass while no snapshot waits.
## 1) Same skips as the full scan (barriers, reliable messages, complete and incomplete ticks), and the
##    snapshot count (`_waiting_snaps`) right after routing, draining and dropping stale messages.
## 2) Drained the same way with the switch on and off: the same messages handled in the same order.
## 3) Bench: a backlog of 4,000 reliable messages (a join's usual queue) scanned each way, interleaved,
##    medians printed; with the switch on, the pass is skipped (counted) and must be the cheaper one.
## 4) --route-budget-msec: the parsing thread's datagrams routed within the budget a frame, the rest kept in
##    order for the next frames (0: all at once), every datagram counted once; the burst's cost printed.

const BridgeScript := preload("res://scripts/net/bridge.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const TestEnv := preload("res://tests/test_env.gd")

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	TestEnv.isolate("bridge_coalesce_scan_test")
	var cap_was: Variant = Bridge.capture
	Bridge.capture = []
	_test_same_skips_and_count()
	_test_same_drain()
	_test_route_budget()
	_bench_backlog()
	Bridge.capture = cap_was
	TestEnv.clean()
	await get_tree().process_frame
	print("bridge_coalesce_scan_test: %d passed, %d failed" % [passes, fails])
	print("FAILS: %d" % fails)
	get_tree().quit(1 if fails > 0 else 0)


func _make_bridge(kinds: bool) -> Node:
	var b: Node = BridgeScript.new()
	add_child(b)
	b.capture = []
	b.priority_queue = true
	b.coalesce_updates = true
	b.coalesce_scan_kinds = kinds
	b.nack_enabled = true
	b.belt_messages_first = true
	b.connected = true
	b.world_ready = true
	b._seq_connected = true
	b._seq_world_ready = true
	b._expected_r = 1
	return b


## `n` reliable bulk messages (`al` with a sequence number: handled, never coalesced) with snapshot
## messages sprinkled in: `al`/`sky` singles over several ticks, `ih` parts (ticks complete and not),
## and, when `barrier`, a reliable `surface` two thirds in (what a join's queue looks like).
func _messages(n: int, snapshots: int, barrier: bool, first_r: int = 1) -> Array:
	var msgs: Array = []
	var r := first_r
	var every := maxi(1, n / maxi(1, snapshots))
	var tick := 1000
	for i in n:
		if barrier and i == (n * 2) / 3:
			msgs.append({"t": "surface", "r": r, "k": tick, "tag": "surface"})
			r += 1
		msgs.append({"t": "al", "r": r, "k": tick, "tag": "rel%d" % i})
		r += 1
		if snapshots > 0 and i % every == 0:
			tick += 1
			var which := (i / every) % 4
			if which == 0:
				msgs.append({"t": "al", "k": tick, "tag": "al%d" % tick})
			elif which == 1:
				msgs.append({"t": "sky", "k": tick, "tag": "sky%d" % tick})
			elif which == 2:
				msgs.append({"t": "ih", "k": tick, "part": 1, "parts": 2, "tag": "ih%d_1" % tick})
				msgs.append({"t": "ih", "k": tick, "part": 2, "parts": 2, "tag": "ih%d_2" % tick})
			else:
				msgs.append({"t": "ih", "k": tick, "part": 1, "parts": 2, "tag": "ih%d_1only" % tick})
	return msgs


func _count_snapshots(b: Node) -> int:
	var n := 0
	var at: int = b._waiting_at
	for i in range(at, (b._waiting as Array).size()):
		var m: Variant = b._waiting[i]
		if m is Dictionary and not (m as Dictionary).has("r"):
			var t := str((m as Dictionary).get("t", ""))
			if BridgeScript.SINGLE_SNAPSHOT_MESSAGES.has(t) or BridgeScript.MULTI_SNAPSHOT_MESSAGES.has(t):
				n += 1
	return n


func _test_same_skips_and_count() -> void:
	var b: Node = _make_bridge(true)
	var msgs := _messages(600, 60, true)
	b._route(msgs, PackedInt32Array(), Time.get_ticks_usec())
	var waiting: int = (b._waiting as Array).size()
	check(waiting >= 600, "routed into the bulk queue (%d waiting)" % waiting)
	check(b._waiting_kind.size() == waiting, "one kind byte per waiting message (%d / %d)" % [b._waiting_kind.size(), waiting])
	check(b._waiting_snaps == _count_snapshots(b), "snapshot count after routing (%d, counted %d)" % [b._waiting_snaps, _count_snapshots(b)])
	for stop_at_barrier in [true, false]:
		for from_idx in [0, 7, waiting / 2]:
			b.coalesce_scan_kinds = true
			var fast: Dictionary = b._coalesce_skips(b._waiting, from_idx, stop_at_barrier)
			b.coalesce_scan_kinds = false
			var full: Dictionary = b._coalesce_skips(b._waiting, from_idx, stop_at_barrier)
			var same := fast.size() == full.size()
			if same:
				for k in full:
					if not fast.has(k):
						same = false
			check(same and not full.is_empty(), "same skips, from %d, barrier stop %s (%d vs %d)" % [from_idx, str(stop_at_barrier), fast.size(), full.size()])
	b.coalesce_scan_kinds = true
	# A new session's welcome drops what waited before it (resync_guard): the count follows.
	b._stale_until = waiting / 2
	b._drop_stale()
	check(b._waiting_snaps == _count_snapshots(b), "snapshot count after dropping stale messages (%d, counted %d)" % [b._waiting_snaps, _count_snapshots(b)])
	# Nothing left to coalesce: the pass is skipped, not run.
	var before_scans := int(b.stats.get("coalesce_scans", 0))
	var before_skipped := int(b.stats.get("coalesce_skipped", 0))
	var only_reliable: Node = _make_bridge(true)
	only_reliable._route(_messages(200, 0, false), PackedInt32Array(), Time.get_ticks_usec())
	var r_skips: Dictionary = only_reliable._coalesce_skips(only_reliable._waiting, 0, true)
	check(r_skips.is_empty() and only_reliable._waiting_snaps == 0, "a reliable-only queue has nothing to coalesce")
	check(int(only_reliable.stats.get("coalesce_skipped", 0)) == 1 and int(only_reliable.stats.get("coalesce_scans", 0)) == 0, "the pass over a reliable-only queue is skipped (skipped %d, scans %d)" % [int(only_reliable.stats.get("coalesce_skipped", 0)), int(only_reliable.stats.get("coalesce_scans", 0))])
	check(int(b.stats.get("coalesce_scans", 0)) == before_scans and int(b.stats.get("coalesce_skipped", 0)) == before_skipped, "the other bridge's counts untouched")
	# The fast lanes' queues (not _waiting) scan as before.
	b._live_waiting = [{"t": "mv", "k": 1, "part": 1, "parts": 1}, {"t": "mv", "k": 2, "part": 1, "parts": 1}]
	var live: Dictionary = b._coalesce_skips(b._live_waiting, 0, false)
	check(live.size() == 1 and live.has(0), "a fast lane's queue still coalesces (%s)" % str(live))
	b._live_waiting = []
	b.queue_free()
	only_reliable.queue_free()


func _test_same_drain() -> void:
	var seen := {}
	var bridges := {}
	for kinds in [true, false]:
		var b: Node = _make_bridge(kinds)
		var tags: Array = []
		var on_msg := func(m: Dictionary) -> void:
			tags.append(str(m.get("tag", "")))
		b.message_received.connect(on_msg)
		b._route(_messages(1500, 150, false), PackedInt32Array(), Time.get_ticks_usec())
		for _i in 400:
			FrameBudget.reset()
			if b.waiting_count() == 0:
				break
			b._drain()
		check(b.waiting_count() == 0, "drained (kinds %s): %d left" % [str(kinds), b.waiting_count()])
		seen[kinds] = tags
		bridges[kinds] = b
	var a: Array = seen[true]
	var f: Array = seen[false]
	check(a.size() == f.size() and a == f, "the same messages handled in the same order with the switch on and off (%d vs %d)" % [a.size(), f.size()])
	check(int((bridges[true] as Node).stats["coalesced"]) == int((bridges[false] as Node).stats["coalesced"]) and int((bridges[true] as Node).stats["coalesced"]) > 0, "the same number coalesced (%d vs %d)" % [int((bridges[true] as Node).stats["coalesced"]), int((bridges[false] as Node).stats["coalesced"])])
	check((bridges[true] as Node)._waiting_snaps == 0, "no snapshot counted once drained (%d)" % (bridges[true] as Node)._waiting_snaps)
	var snaps_handled := 0
	for tag: String in a:
		if not tag.begins_with("rel"):
			snaps_handled += 1
	check(snaps_handled > 0 and snaps_handled < 150, "the snapshots' survivors handled (%d: the last single of each kind, the newest complete ih tick's parts)" % snaps_handled)
	(bridges[true] as Node).queue_free()
	(bridges[false] as Node).queue_free()


## --route-budget-msec: the parsing thread's datagrams are routed for at most the budget a frame, the rest
## kept whole and in order for the next frames; 0 routes them all at once, as before.
func _test_route_budget() -> void:
	var msgs := _messages(4000, 400, false)
	# 40 datagrams of 110 messages, in the parsing thread's entry form.
	var entries: Array = []
	var per := 110
	var i := 0
	while i < msgs.size():
		var part: Array = msgs.slice(i, mini(i + per, msgs.size()))
		entries.append([per * 40, part, PackedInt32Array(), 0, -1, [], -1, Time.get_ticks_usec(), {}, 0])
		i += per
	for budget_usec: int in [0, 1000]:
		var b: Node = _make_bridge(true)
		b.route_budget_usec = budget_usec
		var frames := 1
		b._route_parsed(entries.duplicate())
		var first: int = b.waiting_count()
		var deferred_first := int(b.stats.get("route_deferred", 0))
		while not (b._route_pending as Array).is_empty() and frames < 200:
			b._route_parsed([])
			frames += 1
		var total: int = (b._waiting as Array).size()
		check(total == msgs.size(), "all routed (budget %d us): %d of %d" % [budget_usec, total, msgs.size()])
		var in_order := true
		var expect := 0
		for m: Variant in (b._waiting as Array):
			if m is Dictionary and (m as Dictionary).has("r"):
				if str((m as Dictionary).get("tag", "")) != "rel%d" % expect:
					in_order = false
					break
				expect += 1
		check(in_order and expect == 4000, "routed in order (budget %d us): %d reliable in order" % [budget_usec, expect])
		check(int(b.stats["packets"]) == entries.size(), "every datagram counted once (budget %d us): %d" % [budget_usec, int(b.stats["packets"])])
		if budget_usec == 0:
			check(frames == 1 and deferred_first == 0, "budget 0: all in one frame (%d frames, %d deferred)" % [frames, deferred_first])
		else:
			check(frames > 1 and deferred_first > 0 and first < msgs.size(), "budget %d us: spread over frames (%d frames, %d datagrams deferred at first, %d queued after the first)" % [budget_usec, frames, deferred_first, first])
		b.queue_free()


func _median(xs: Array) -> float:
	var s := xs.duplicate()
	s.sort()
	return float(s[s.size() / 2])


## The cost of one pass over a 4,000-message backlog, each way, interleaved: with the switch on it is the
## early return (a snapshot count of 0), so it must be the cheaper one even under load; the mixed queue
## (the join's: snapshots among the chunks) is printed for the record.
func _bench_backlog() -> void:
	var b: Node = _make_bridge(true)
	b._route(_messages(4000, 0, false), PackedInt32Array(), Time.get_ticks_usec())
	check(int(b.stats.get("coalesce_scans", 0)) == 0, "no pass run by routing alone")
	var full: Array = []
	var kinds: Array = []
	for rep in 15:
		for mode in [false, true]:
			b.coalesce_scan_kinds = mode
			var t0 := Time.get_ticks_usec()
			var skips: Dictionary = b._coalesce_skips(b._waiting, 0, true)
			var dt := Time.get_ticks_usec() - t0
			check(skips.is_empty(), "nothing to skip in a reliable-only backlog")
			(kinds if mode else full).append(dt)
	print("coalesce scan, 4000 reliable waiting, 0 snapshots: full %d us median (%d..%d), kinds %d us (%d..%d)" % [int(_median(full)), full.min(), full.max(), int(_median(kinds)), kinds.min(), kinds.max()])
	check(_median(kinds) < _median(full), "the skipped pass is cheaper than the full one (%d vs %d us)" % [int(_median(kinds)), int(_median(full))])
	check(int(b.stats.get("coalesce_skipped", 0)) == 15 and int(b.stats.get("coalesce_scans", 0)) == 15, "15 passes skipped, 15 run (%d, %d)" % [int(b.stats.get("coalesce_skipped", 0)), int(b.stats.get("coalesce_scans", 0))])
	# The join's mixed queue: 4,000 reliable with 400 snapshots among them.
	b._route(_messages(4000, 400, false, 5001), PackedInt32Array(), Time.get_ticks_usec())
	full = []
	kinds = []
	var fast_n := -1
	var full_n := -1
	for rep in 15:
		for mode in [false, true]:
			b.coalesce_scan_kinds = mode
			var t0 := Time.get_ticks_usec()
			var skips: Dictionary = b._coalesce_skips(b._waiting, 0, true)
			var dt := Time.get_ticks_usec() - t0
			(kinds if mode else full).append(dt)
			if mode:
				fast_n = skips.size()
			else:
				full_n = skips.size()
	check(fast_n == full_n and full_n > 0, "same skips over the mixed backlog (%d vs %d)" % [fast_n, full_n])
	print("coalesce scan, %d waiting, %d snapshots: full %d us median (%d..%d), kinds %d us (%d..%d)" % [(b._waiting as Array).size(), b._waiting_snaps, int(_median(full)), full.min(), full.max(), int(_median(kinds)), kinds.min(), kinds.max()])
	b.coalesce_scan_kinds = true
	b.queue_free()
	# For the record: what routing a burst costs on the main thread (_route: the sequence check, the reorder
	# gate and the kind byte for each message, unbudgeted), 4,000 reliable messages in one frame, 5 runs.
	var route: Array = []
	for rep in 5:
		var rb: Node = _make_bridge(true)
		var burst := _messages(4000, 400, false)
		var t0 := Time.get_ticks_usec()
		rb._route(burst, PackedInt32Array(), t0)
		route.append(Time.get_ticks_usec() - t0)
		rb.queue_free()
	print("route burst, 4400 messages in one frame: %d us median (%d..%d)" % [int(_median(route)), route.min(), route.max()])
