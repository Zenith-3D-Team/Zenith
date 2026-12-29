extends RefCounted
## Lane groups the bridge sends (`bs` lg, belt_sim_group.lua, `/f3d-bs grp`; lane-group verification T1): which
## lanes the bridge counts as one line, front lane first, the group's id its front lane's key. Membership only:
## nothing here changes the simulation. With --belt-verify-groups-log a line once a second says how the groups
## compare with the simulation's own links (BeltSim.next_of: the lane each lane's items go on into).
##
## The simulation doesn't say which lanes make up its lines today (BeltSimNative's Line, _joinable's cuts); T2 adds
## that, and the compare becomes line for line. Till then a group "differs" when one of its lanes doesn't lead into
## the lane before it in the group as the simulation has it (a link the bridge has and the simulation not), and
## "cut" counts groups whose front leads on, in the simulation, into a lane of another group or of none (where the
## bridge cut: a side-load, a feeder more, a speed change, an actor belt, the 256-lane soft cut; the simulation's
## line may or may not be cut there).

const Switches := preload("res://scripts/switches.gd")
const BeltVerifyStats := preload("res://scripts/world/belt_verify_stats.gd")

static var log_on := Switches.on("--belt-verify-groups-log", false)
## (belt-predict P6) --belt-verify-summary: the hello asks for the groups' summaries (`gs`, `/f3d-bs grp_sum` on the
## bridge, which needs `grp`); read by bridge.gd at each hello, live in the debug menu.
static var sum_on := Switches.on("--belt-verify-summary", false) or Switches.value("--belt-verify-summary") == "hello"
## (belt-predict P7) Whether the summaries are claims the simulation checks (verify before apply); `=hello`: only
## asked for and logged (--belt-verify-summary-log), as P6, for a before/after on one build.
static var claims_on := Switches.value("--belt-verify-summary") != "hello"
## --belt-verify-summary-log: each summary compared with the simulation at its tick (agree / mismatch / late), a line
## a second; =detail also a line a summary ([belt-gsum-r]: for tools that sort them by region). Changes nothing.
static var sum_log_detail := Switches.value("--belt-verify-summary-log") == "detail"
static var sum_log_on := Switches.on("--belt-verify-summary-log", false) or sum_log_detail
## (belt-predict P7) --belt-verify-groups: the simulation's lines cut as the bridge's groups (BeltSim.verify_groups;
## its soft cuts not), so one line is one group and a group can be swapped whole. Live in the debug menu.
static var groups_on := Switches.on("--belt-verify-groups", false)
## --belt-verify-summary (above) also makes each summary a claim the simulation checks at its tick (verify before
## apply: BeltSim.add_claim, verify_summary): agreement writes nothing and skips the group's per-lane reads that would
## change nothing drawn. --belt-verify-atomic: a mismatch asks for the group whole (`gre`), applied on its one tick
## (`gr`, BeltSim.load_group); off, a mismatch is only counted. Live in the debug menu.
static var atomic_on := Switches.on("--belt-verify-atomic", false)
## (belt-predict P7 round 2) --belt-verify-lane: every read of a grouped lane is compared with the simulation's lane at
## its tick first (BeltSim.verify_lane): agreeing as drawn, only its ids are taken, nothing moves. Live in the menu.
static var lane_on := Switches.on("--belt-verify-lane", false)
## --belt-verify-exact: exact verify-before-apply (1/256 rounding guard only): matching sl/sh/pc/gr take ids with 0
## rewrites; partial-line mismatches rebuild atomically or request the whole group (`gre`). Live in the menu.
static var exact_on := Switches.on("--belt-verify-exact", false)
## --belt-verify-cert: requests bridge certainty reads (`hello cr=1, lg=1, gs=1, gr=1`) and verifies exact claims + `gre`. Live in the menu.
static var cert_on := Switches.on("--belt-verify-cert", false)
## A group read's back-off (ticks of the bridge): a group that mismatches again sooner is unsettled.
const BACKOFF_MIN := 60
const BACKOFF_MAX := 600
## Group reads asked at most this many in READ_RATE_TICKS (the bridge's ticks), all groups together.
const READ_RATE := 4
const READ_RATE_TICKS := 60
## Ticks (the bridge's) a group read may take before it is asked again once, then dropped.
const READ_WAIT := 30
const GRE_MAX := 32

const FLAG_LOOP := 1
const FLAG_SOFT_FRONT := 2
const FLAG_SOFT_BACK := 4
const LOG_MSEC := 1000

var members := {}  # gid -> PackedInt64Array, front first
var flags := {}  # gid -> int
var of_lane := {}  # lane key -> gid
var tick_of := {}  # gid -> the bs tick that sent it
var received := 0  # lg records taken
var _log_at := 0
## (gs) The last summary of each group: gid -> [tick, count (< 0 light), front uid, front pos, hash].
var sums := {}
var sums_taken := 0
## (--belt-verify-summary-log) Summaries waiting for the simulation to reach their tick: [tick, gid, count, uid, pos,
## hash], in the order taken; the ticks lanes were last read on (sl), so an agreement with a lane read on that very tick
## is told apart ("read": the read put it there).
var pending: Array = []
var read_tick := {}
var sum_stats := {}
var sum_total := {}
var _sum_log_at := 0
## (verify) Lanes whose group changed since the simulation was last told (set_lane_group): key -> true.
var _gdirty := {}
## (atomic) Group reads asked for: gid -> [the bs tick asked at, tries]; parts of reads coming: gid -> [tick, total,
## {seq: PackedInt64Array [key, n, items x 4]}].
var reads := {}
var read_parts := {}
var vstats := {}
## The newest bs tick taken (the bridge's clock for READ_WAIT).
var last_k := 0
## (back-off) gid -> [the bs tick it may be asked for again, its gap]; unsettled groups (gid -> true) and the lane
## changes for the simulation; the counts taken from the simulation for the log (acc) and its gauges.
var backoff := {}
var unsettled := {}
var _uns_out: Array = []
var acc := {}
var exact_ok_total := 0
var exact_mis_total := 0
var _vl_n := 0
var _rate_at := 0
## (unsettled) Groups to tell the bridge are unsettled (`gre` u 1), and when each was last told.
var unsettled_out := PackedInt64Array()
var _uns_told := {}
const UNSETTLED_TELL := 300
## Whether an unsettled group's lanes also stop being verified (BeltSim.set_lanes_unsettled); off (see _unsettle).
static var UNSETTLED_LANES := false
var _rate_n := 0
var _rate_held := {}
var gre_unavailable := false
var _gre_timeouts := 0
const GRE_TIMEOUT_LIMIT := 2
const LANES_EVERY := 10
var _gauges := {}
const MOD31 := 2147483648
const PENDING_MAX := 4096
var _rep_at := 0


## A `bs` part's dl (its lanes leave every group they are in) and then its lg records ([gid, flags, n, key x n]).
## A record older than the group or lane's last one is passed over.
func take(msg: Dictionary, k: int) -> void:
	var dl: Variant = msg.get("dl")
	if dl is Array or dl is PackedInt64Array:
		for key in dl:
			var gid: int = int(of_lane.get(int(key), 0))
			if gid != 0 and k >= int(tick_of.get(gid, -1)):
				_remove(gid)
	last_k = maxi(last_k, k)
	var lg: Variant = msg.get("lg")
	if not (lg is Array or lg is PackedInt64Array):
		return
	var size: int = lg.size()
	var i := 0
	while i + 3 <= size:
		var gid := int(lg[i])
		var fl := int(lg[i + 1])
		var n := int(lg[i + 2])
		if n < 1 or n > size - i - 3:
			return
		var keys := PackedInt64Array()
		keys.resize(n)
		var stale := k < int(tick_of.get(gid, -1))
		for j in n:
			var key := int(lg[i + 3 + j])
			keys[j] = key
			var old: int = int(of_lane.get(key, 0))
			if old != 0 and old != gid and k < int(tick_of.get(old, -1)):
				stale = true
		i += 3 + n
		if stale:
			continue
		received += 1
		# (The same group sent again with its lanes' lm: kept as it is, its read asked for not dropped.)
		if members.has(gid) and members[gid] == keys and int(flags.get(gid, 0)) == fl:
			tick_of[gid] = k
			continue
		if members.has(gid):
			_remove(gid)
		# (A lane in another group: that group was dissolved on the bridge; the rest of it comes formed again.)
		for key in keys:
			var old: int = int(of_lane.get(key, 0))
			if old != 0 and old != gid:
				_remove(old)
		members[gid] = keys
		flags[gid] = fl
		tick_of[gid] = k
		for key in keys:
			of_lane[key] = gid
			_gdirty[key] = true


## A `bs` part's gs records ([gid, tick, count, id hash, front pos, hash]): kept per group; with --belt-verify-summary
## each a claim the simulation checks at its tick (`sim`'s add_claim); else with the summary log queued for the
## compare at their tick, and the part's lane reads' ticks noted.
func take_gs(msg: Dictionary, sim: Object = null) -> void:
	var claims: bool = (sum_on or cert_on) and claims_on and sim != null and sim.has_method("add_claim")
	var gs: Variant = msg.get("gs")
	if gs is Array or gs is PackedInt64Array:
		var size: int = gs.size()
		var i := 0
		while i + 6 <= size:
			var gid := int(gs[i])
			var rec := PackedInt64Array([int(gs[i + 1]), int(gs[i + 2]), int(gs[i + 3]), int(gs[i + 4]), int(gs[i + 5])])
			var old: Variant = sums.get(gid)
			if old == null or int(old[0]) <= rec[0]:
				sums[gid] = rec
			sums_taken += 1
			if claims:
				var keys: Variant = members.get(gid)
				if keys == null:
					_vcount("nogroup")
				else:
					sim.add_claim(rec[0], gid, rec[1], rec[3], rec[4], keys, rec[2])
			# (=detail with claims: compared again after the tick's reads, for the per-region log only.)
			if (sum_log_on and not claims or sum_log_detail) and pending.size() < PENDING_MAX:
				pending.append([rec[0], gid, rec[1], rec[2], rec[3], rec[4]])
			i += 6
	if sum_log_on:
		var sl: Variant = msg.get("sl")
		if sl is Array or sl is PackedInt64Array:
			var a = sl
			var j := 0
			while j + 2 < a.size():
				var key := int(a[j])
				var at := int(a[j + 1])
				if at > int(read_tick.get(key, -1)):
					read_tick[key] = at
				j += 3 + clampi(int(a[j + 2]), 0, (a.size() - j - 3) / 4) * 4


## The ticks of the summaries waiting, past `from` and at most `to`, sorted, once each (the job steps to each).
func pending_ticks(from: int, to: int) -> PackedInt64Array:
	var seen := {}
	for e: Array in pending:
		var t := int(e[0])
		if t > from and t <= to:
			seen[t] = true
	var out := PackedInt64Array(seen.keys())
	out.sort()
	return out


## The simulation at tick `now` (sim.tick): every summary waiting for `now` compared, those older counted late.
func compare_due(sim: Object, now: int, lanes: Dictionary) -> void:
	if pending.is_empty() or sim == null or not sim.has_method("lane_items"):
		return
	var rest: Array = []
	for e: Array in pending:
		var t := int(e[0])
		if t > now:
			rest.append(e)
			continue
		var count := int(e[2])
		var light := count < 0
		var cause := "light" if light else "full"
		if t < now:
			_count(cause, "late")
			continue
		var gid := int(e[1])
		var keys: Variant = members.get(gid)
		if keys == null:
			_count(cause, "nogroup")
			continue
		var r := summary_of(sim, keys, light)
		if r.is_empty():
			_count(cause, "unknown")
			continue
		var tol := maxi(1, int(r[4]))
		var n := -1 - count if light else count
		var read := false
		for key in keys:
			if int(read_tick.get(int(key), -1)) == t:
				read = true
				break
		# (Agreement is what is drawn: count, kinds and stacks in order (the hash), the front within one tick's travel;
		# the id hash (r[1]) only in the detail line.)
		var ok: bool = int(r[0]) == n and int(r[3]) == int(e[5]) and absi(int(r[2]) - int(e[4])) <= tol
		var what := ("agree" if ok else "mismatch") + ("_read" if read else "")
		_count(cause, what)
		if not ok:
			# (Which part differs: the count, the front item, its place, or only the order / ids (the hash).)
			var part := "count" if int(r[0]) != n else ("hash" if int(r[3]) != int(e[5]) else "pos")
			_count(cause, "by_" + part)
		if sum_log_detail:
			var m: Variant = lanes.get(int(keys[0]))
			var x := float(m[3]) / 256.0 if m != null and (m as PackedInt32Array).size() > 4 else 0.0
			var y := float(m[4]) / 256.0 if m != null and (m as PackedInt32Array).size() > 4 else 0.0
			print("[belt-gsum-r] %d %d %s %s %.1f %.1f n %d/%d lanes %d front %d/%d pos %d/%d" % [t, gid, cause, what, x, y,
				int(r[0]), n, (keys as PackedInt64Array).size(), int(r[1]), int(e[3]), int(r[2]), int(e[4])])
	pending = rest


## The summary of group `keys` (front first) in the simulation now, as the bridge makes it (belt_sim_group_sum.lua):
## [count, id hash, front pos along the group, hash of kinds and stacks, front lane's step] over every lane, or the
## front and back lanes (light); [] when a lane isn't known (BeltSim.group_summary, both twins).
static func summary_of(sim: Object, keys: Variant, light: bool) -> PackedInt64Array:
	if sim == null or not sim.has_method("group_summary"):
		return PackedInt64Array()
	return sim.group_summary(keys as PackedInt64Array, light)


func _count(cause: String, what: String) -> void:
	var k := cause + "_" + what
	sum_stats[k] = int(sum_stats.get(k, 0)) + 1
	sum_total[k] = int(sum_total.get(k, 0)) + 1


## (--belt-verify-summary-log) Once a second: the compares of the last second by cause (light / full) and outcome
## (agree, agree_read: a lane of the group read on that tick, mismatch, mismatch_read, late, unknown, nogroup) and what
## differed (by_count, by_front, by_pos, by_hash); then the totals since the start.
func maybe_log_sums(now_msec: int) -> void:
	if not sum_log_on or now_msec < _sum_log_at:
		return
	_sum_log_at = now_msec + LOG_MSEC
	if sum_stats.is_empty() and pending.is_empty():
		return
	var keys := sum_stats.keys()
	keys.sort()
	var parts := PackedStringArray()
	for k: String in keys:
		parts.append("%s %d" % [k, int(sum_stats[k])])
	var tk := sum_total.keys()
	tk.sort()
	var tparts := PackedStringArray()
	for k: String in tk:
		tparts.append("%s %d" % [k, int(sum_total[k])])
	print("[belt-gsum] %s | pending %d taken %d | total %s" % [" ".join(parts), pending.size(), sums_taken, " ".join(tparts)])
	sum_stats.clear()


func _remove(gid: int) -> void:
	var keys: Variant = members.get(gid)
	if keys != null:
		for key in keys:
			if int(of_lane.get(key, 0)) == gid:
				of_lane.erase(key)
	members.erase(gid)
	flags.erase(gid)
	tick_of.erase(gid)
	sums.erase(gid)
	if keys != null:
		for key in keys:
			_gdirty[int(key)] = true
	# (A group dissolved: its read asked for is dropped; the new groups get their own summaries.)
	if reads.erase(gid):
		_vcount("reads_dropped")
	read_parts.erase(gid)
	backoff.erase(gid)
	_uns_told.erase(gid)
	_rate_held.erase(gid)
	if unsettled.erase(gid) and keys != null:
		_uns_out.append([(keys as PackedInt64Array).duplicate(), false])


func clear() -> void:
	for key in of_lane:
		_gdirty[int(key)] = true
	reads.clear()
	read_parts.clear()
	members.clear()
	flags.clear()
	of_lane.clear()
	tick_of.clear()
	sums.clear()
	pending.clear()
	read_tick.clear()
	backoff.clear()
	unsettled.clear()
	_rate_held.clear()
	_uns_out.clear()
	_uns_told.clear()
	_gre_timeouts = 0
	gre_unavailable = false


## {groups, lanes, differ, cut, loops, soft} against the simulation's links (`sim`: BeltSim or BeltSimNative, its
## next_of). differ: groups with an inside link the simulation hasn't; cut: groups whose front the simulation leads on
## from into a lane outside the group; loops / soft: groups flagged so.
func compare(sim: Object) -> Dictionary:
	var differ := 0
	var cut := 0
	var loops := 0
	var soft := 0
	for gid in members:
		var keys: PackedInt64Array = members[gid]
		var fl := int(flags.get(gid, 0))
		if fl & FLAG_LOOP:
			loops += 1
		if fl & (FLAG_SOFT_FRONT | FLAG_SOFT_BACK):
			soft += 1
		var bad := false
		if sim != null:
			for j in range(1, keys.size()):
				if int(sim.next_of(keys[j])) != keys[j - 1]:
					bad = true
					break
			if bad:
				differ += 1
			elif not (fl & FLAG_LOOP):
				var nx := int(sim.next_of(keys[0]))
				if nx != 0:
					cut += 1
	return {"groups": members.size(), "lanes": of_lane.size(), "differ": differ, "cut": cut, "loops": loops, "soft": soft}


## (--belt-verify-hud) Once a second: the groups, their lanes and how they differ from the simulation's links into
## belt_verify_stats.gd (levels; grp.received a total).
func report(sim: Object, now_msec: int) -> void:
	if now_msec < _rep_at:
		return
	_rep_at = now_msec + LOG_MSEC
	var c := compare(sim)
	BeltVerifyStats.set_value("grp.groups", float(c["groups"]))
	BeltVerifyStats.set_value("grp.lanes", float(c["lanes"]))
	BeltVerifyStats.set_value("grp.differ", float(c["differ"]))
	BeltVerifyStats.set_value("grp.cut", float(c["cut"]))
	BeltVerifyStats.set_total("grp.received", float(received))


## (--belt-verify-groups-log) Once a second: the groups known, the lanes in them, those of `lanes` (the lanes the
## client holds) in none, and the compare.
func maybe_log(sim: Object, lanes: int, now_msec: int) -> void:
	if not log_on or now_msec < _log_at:
		return
	_log_at = now_msec + LOG_MSEC
	var c := compare(sim)
	print("[belt-groups] groups %d lanes %d ungrouped %d differ %d cut %d loops %d soft %d received %d" % [
		int(c["groups"]), int(c["lanes"]), maxi(0, lanes - int(c["lanes"])), int(c["differ"]), int(c["cut"]),
		int(c["loops"]), int(c["soft"]), received])


# ======================================================================== verify before apply (belt-predict P7)

func _vcount(what: String, n := 1) -> void:
	vstats[what] = int(vstats.get(what, 0)) + n


## The lanes whose group changed told to the simulation (BeltSim.set_lane_group; its verify_groups decides whether
## they cut its lines).
func push_groups(sim: Object) -> void:
	_push_unsettled(sim)
	if _gdirty.is_empty():
		return
	if sim == null or not sim.has_method("set_lane_group"):
		_gdirty.clear()
		return
	for key: int in _gdirty:
		var gid: int = int(of_lane.get(key, 0))
		sim.set_lane_group(key, gid, int(flags.get(gid, 0)) if gid != 0 else 0)
	_gdirty.clear()


## A `bs` part's gr records ([gid, tick, lanes, seq, key, n, (uid, item, pos, stack) x n] a lane): kept by group until
## every lane of the read came, then the group goes into the simulation whole at the read's tick (load_group).
func take_gr(msg: Dictionary, sim: Object) -> void:
	var gr: Variant = msg.get("gr")
	if not (gr is Array or gr is PackedInt64Array) or sim == null or not sim.has_method("load_group"):
		return
	var size: int = gr.size()
	var i := 0
	while i + 6 <= size:
		var gid := int(gr[i])
		var t := int(gr[i + 1])
		var total := int(gr[i + 2])
		var seq := int(gr[i + 3])
		var n := int(gr[i + 5])
		if n < 0 or n > (size - i - 6) / 4 or total < 1 or seq < 0 or seq >= total:
			return
		var lane := PackedInt64Array()
		lane.resize(2 + n * 4)
		lane[0] = int(gr[i + 4])
		lane[1] = n
		for j in n * 4:
			lane[2 + j] = int(gr[i + 6 + j])
		i += 6 + n * 4
		var buf: Variant = read_parts.get(gid)
		if buf == null or int(buf[0]) < t:
			buf = [t, total, {}]
			read_parts[gid] = buf
		elif int(buf[0]) > t:
			continue  # (an older read's part: the newer is being put together)
		var got: Dictionary = buf[2]
		got[seq] = lane
		if got.size() >= int(buf[1]):
			var all := PackedInt64Array()
			for q in int(buf[1]):
				if got.has(q):
					all.append_array(got[q])
			sim.load_group(t, gid, all)
			read_parts.erase(gid)
			reads.erase(gid)
			_vcount("reads_applied")
			_gre_timeouts = 0
			if gre_unavailable:
				gre_unavailable = false
				sim.set("exact_gre", (atomic_on or exact_on or cert_on) and not gre_unavailable)


## After the simulation stepped (a job): its counts taken (into the debug readout, BeltVerifyStats, and the log's);
## its mismatched groups asked for whole (no second `gre` while one waits), unless the group was read less than its
## back-off ago (60, 120, 240 ... 600 ticks, doubling each ask): then it is unsettled, not asked for again, and its
## lanes' reads apply as before (BeltSim.set_lanes_unsettled) until a summary of it agrees past its back-off; reads waiting over
## READ_WAIT ticks asked again once, then dropped. Returns the group ids to send in `gre`.
func after_step(sim: Object) -> PackedInt64Array:
	var out := PackedInt64Array()
	if sim == null or not sim.has_method("take_verify_mismatches"):
		return out
	_take_stats(sim)
	_push_unsettled(sim)
	var mis: PackedInt64Array = sim.take_verify_mismatches()
	var exact_mis: PackedInt64Array = sim.take_exact_gre() if sim.has_method("take_exact_gre") else PackedInt64Array()
	var agrees: PackedInt64Array = sim.take_verify_agrees() if sim.has_method("take_verify_agrees") else PackedInt64Array()
	for gid in agrees:
		var b: Variant = backoff.get(gid)
		if _rate_held.erase(gid) or (b != null and last_k >= int(b[0])):
			# (Its gap kept: a group that mismatches again after settling waits the doubled gap.)
			if unsettled.erase(gid):
				_unsettle(gid, false)
				_vcount("settled")
	if last_k - _rate_at >= READ_RATE_TICKS:
		_rate_at = last_k
		_rate_n = 0
		for gid in _rate_held.keys():
			if unsettled.erase(gid):
				_unsettle(gid, false)
				_vcount("settled")
		_rate_held.clear()
	if not ((sum_on or cert_on) and claims_on):
		for gid in unsettled.keys():
			if _rate_held.has(gid):
				continue
			var b: Variant = backoff.get(gid)
			if b == null or last_k >= int(b[0]):
				if unsettled.erase(gid):
					_unsettle(gid, false)
					_vcount("settled")
	if not atomic_on and not exact_on and not cert_on:
		_push_unsettled(sim)
		return out
	var ask_list := PackedInt64Array()
	if (atomic_on or cert_on) and not gre_unavailable:
		ask_list.append_array(mis)
	if (exact_on or cert_on) and not gre_unavailable:
		ask_list.append_array(exact_mis)
	var ask_seen := {}
	for gid in ask_list:
		if ask_seen.has(gid) or reads.has(gid) or not members.has(gid):
			continue
		ask_seen[gid] = true
		var b: Variant = backoff.get(gid)
		# (Unsettled: not asked again till it agrees past its back-off; its lanes' reads apply as before meanwhile, so it
		# costs no more than without verification.)
		if unsettled.has(gid):
			_vcount("reads_held")
			continue
		if b != null and last_k < int(b[0]):
			if not unsettled.has(gid):
				unsettled[gid] = true
				_unsettle(gid, true)
				_vcount("unsettled")
			_vcount("reads_held")
			continue
		# (At most READ_RATE asks in READ_RATE_TICKS of the bridge's ticks for all groups: the rest wait, unsettled,
		# their reads applying as before, so the whole reads never cost more than a few KB/s.)
		if last_k - _rate_at >= READ_RATE_TICKS:
			_rate_at = last_k
			_rate_n = 0
		if _rate_n >= READ_RATE:
			unsettled[gid] = true
			_rate_held[gid] = true
			_unsettle(gid, true)
			_vcount("reads_rate_held")
			continue
		_rate_n += 1
		var gap: int = mini(BACKOFF_MAX, int(b[1]) * 2) if b != null else BACKOFF_MIN
		backoff[gid] = [last_k + gap, gap]
		reads[gid] = [last_k, 1]
		out.append(gid)
		_vcount("reads_asked")
	for gid in reads.keys():
		var r: Array = reads[gid]
		if last_k - int(r[0]) <= READ_WAIT:
			continue
		if int(r[1]) < 2:
			reads[gid] = [last_k, 2]
			out.append(gid)
			_vcount("reads_reasked")
		else:
			reads.erase(gid)
			read_parts.erase(gid)
			_vcount("reads_timed_out")
			_gre_timeouts += 1
			if _gre_timeouts >= GRE_TIMEOUT_LIMIT:
				gre_unavailable = true
	# (The bridge told which groups are unsettled, again every UNSETTLED_TELL ticks while they are: it keeps reading
	# them (grp_nopc / grp_norun leave out only settled groups' reads).)
	for gid in unsettled:
		if last_k - int(_uns_told.get(gid, -100000)) >= UNSETTLED_TELL:
			_uns_told[gid] = last_k
			unsettled_out.append(gid)
	_push_unsettled(sim)
	sim.set("exact_gre", (atomic_on or exact_on or cert_on) and not gre_unavailable)
	return out


## (unsettled) A group's lanes told to the simulation as unsettled or not, at the next push.
func _unsettle(gid: int, on: bool) -> void:
	# (With UNSETTLED_LANES, exact_on, or cert_on: unsettled groups' lanes apply per-lane reads directly rather than deferring to gre.)
	if on and not UNSETTLED_LANES and not exact_on and not cert_on:
		return
	var keys: Variant = members.get(gid)
	if keys != null:
		_uns_out.append([(keys as PackedInt64Array).duplicate(), on])


func _push_unsettled(sim: Object) -> void:
	if _uns_out.is_empty():
		return
	if sim != null and sim.has_method("set_lanes_unsettled"):
		for e: Array in _uns_out:
			sim.set_lanes_unsettled(e[0], e[1])
	_uns_out.clear()


## The simulation's verify counts since the last take, into the totals (the log's) and the debug readout's registry
## (sum.*, grp.*, read.*; belt_verify_stats.gd).
func _take_stats(sim: Object) -> void:
	if not sim.has_method("verify_stats"):
		return
	var d: Dictionary = sim.verify_stats(true)
	for k in d:
		if str(k) in ["verified_lanes", "grouped_lanes"]:
			_gauges[k] = int(d[k])
		elif str(k) in ["n_reads_applied", "n_rewrites", "n_rewrites_same", "n_skipped_agreeing"]:
			continue
		else:
			acc[k] = int(acc.get(k, 0)) + int(d[k])
	for k in vstats:
		acc[k] = int(acc.get(k, 0)) + int(vstats[k])
	BeltVerifyStats.add("sum.agree", float(int(d.get("agree_light", 0)) + int(d.get("agree_full", 0))))
	BeltVerifyStats.add("sum.mismatch", float(int(d.get("mismatch", 0))))
	BeltVerifyStats.add("sum.late", float(int(d.get("late", 0))))
	BeltVerifyStats.add("sum.pending", float(int(d.get("pending", 0))))
	BeltVerifyStats.add("grp.reads_asked", float(int(vstats.get("reads_asked", 0)) + int(vstats.get("reads_reasked", 0))))
	BeltVerifyStats.add("grp.reads_applied", float(int(d.get("group_applied", 0))))
	BeltVerifyStats.add("grp.reads_timed_out", float(int(vstats.get("reads_timed_out", 0))))
	var exact_ok := int(d.get("verify_exact_ok", 0))
	var exact_mis := int(d.get("verify_exact_mismatch", 0))
	exact_ok_total += exact_ok
	exact_mis_total += exact_mis
	BeltVerifyStats.add("read.verify_exact_ok", float(exact_ok))
	BeltVerifyStats.add("read.verify_exact_mismatch", float(exact_mis))
	BeltVerifyStats.add("read.verify_exact_partial_fb", float(int(d.get("verify_exact_partial_fb", 0))))
	BeltVerifyStats.set_value("grp.unsettled", float(unsettled.size()))
	vstats.clear()


## (--belt-verify-summary-log, with --belt-verify-summary or --belt-verify-lane) Once a second: the simulation's
## claims (agree / mismatch / late / pending / unknown and what differed), reads it took as agreeing (ids only), whole
## group reads, rewrites (and of untouched lanes), back-offs, and this side's asks since the last line; then totals.
func maybe_log_verify(sim: Object, now_msec: int, lanes: Dictionary = {}) -> void:
	if not sum_log_on or now_msec < _sum_log_at or sim == null or not sim.has_method("verify_stats"):
		return
	_sum_log_at = now_msec + LOG_MSEC
	# (=detail, every LANES_EVERY lines) Each lane's counts since the start, with its first point (tiles), for tools
	# that sort them by region: [belt-vl] key x y rewrites untouched agreeing by_count by_kind by_place place_sum.
	_vl_n += 1
	if sum_log_detail and _vl_n % LANES_EVERY == 0 and sim.has_method("lane_verify_counts"):
		var c: PackedInt64Array = sim.lane_verify_counts(false)
		var out := PackedStringArray()
		for i in range(0, c.size() - 7, 8):
			var m: Variant = lanes.get(int(c[i]))
			if m == null or (m as PackedInt32Array).size() < 5:
				continue
			out.append("[belt-vl] %d %.1f %.1f %d %d %d %d %d %d %d" % [c[i], float(m[3]) / 256.0, float(m[4]) / 256.0,
				c[i + 1], c[i + 2], c[i + 3], c[i + 4], c[i + 5], c[i + 6], c[i + 7]])
		print("[belt-vl-begin] %d" % now_msec)
		if not out.is_empty():
			print("\n".join(out))
	_take_stats(sim)
	var parts := PackedStringArray()
	var keys := acc.keys()
	keys.sort()
	for k in keys:
		parts.append("%s %d" % [k, int(acc[k])])
		sum_total[k] = int(sum_total.get(k, 0)) + int(acc[k])
	for k in _gauges:
		parts.append("%s %d" % [k, int(_gauges[k])])
	acc.clear()
	var tk := sum_total.keys()
	tk.sort()
	var tparts := PackedStringArray()
	for k in tk:
		tparts.append("%s %d" % [k, int(sum_total[k])])
	print("[belt-verify] %s unsettled %d | waiting %d | total %s" % [" ".join(parts), unsettled.size(), reads.size(),
		" ".join(tparts)])
