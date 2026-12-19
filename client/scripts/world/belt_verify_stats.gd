extends RefCounted
## Counter registry for the belt verification readout (--belt-verify-hud, dev tools only; belt_verify_hud.gd draws it).
## Any belt module may write to it by name; the readout lists whatever it holds, grouped by the name's prefix.
## Free when the readout is off: `on` is false and every call returns at once. Calls are safe from the job thread
## (one mutex, taken only while on).
##
## Names written today (main): read.changes read.renewed read.replaced read.removed_lanes read.removed_items
##   read.asked read.ie read.coalesced   (belt_items.gd, once a job is applied)
##   sched.sources sched.running (gauges) sched.hits sched.held sched.misses sched.beats sched.stale (totals)
##   grp.groups grp.lanes grp.differ grp.cut (gauges) grp.received (total)   (belt_sched.gd / belt_groups.gd report())
##   net.kb  (all datagrams the bridge delivered, KB; not only `bs`)
## Names reserved for branches not merged yet (write them with add(), the readout shows them as they appear):
##   pred.predicted pred.adopted_in_place pred.adopted_moved pred.late pred.removed
##   (belt-predict P5, belt_predict.gd report()) pred.held pred.absent pred.mach_put pred.mach_take pred.take_same
##   pred.take_swapped pred.take_swap_moved pred.take_named pred.take_unsure pred.ie_live pred.ie_verified pred.ie_off pred.ie_conflict
##   (totals), pred.chains_running pred.chains_polled (levels), pred.drill_drift_asked (total)
##   sum.agree sum.mismatch sum.late sum.pending
##   grp.reads_asked grp.reads_applied grp.reads_timed_out
##   read.applied read.rewrites read.rewrites_same (lanes rewritten that had not changed) read.skipped_agreeing
##   read.verify_exact_ok read.verify_exact_mismatch read.verify_exact_partial_fb
##   hand.puts hand.takes hand.dedup_had hand.take_none   (from sim.n_hand)
##   cert.uncertain_groups cert.uncertain_lanes cert.checks cert.ok cert.drift cert.stale_max cert.lat_max cert.min_score cert.local_ok cert.local_drift   (--belt-verify-exact / --belt-verify-cert / wb.cr)
##   split.settled (gauge) split.hints split.verified_ok split.mismatch split.bre (totals)   (--belt-verify-split-quiet)
##   v2.compared v2.same v2.port v2.shift v2.whole v2.stale v2.checks_differ v2.asked v2.ledger_breaks v2.rebuilds
##   v2.demoted (totals), v2.lines v2.lanes v2.same_pct (gauges)   (--belt-engine=v2, belt_v2_adapter.gd)
## The headline "belt corrections /s" is the sum of the rates of CORRECTIONS below that exist (see docs/SWITCHES.md).

## Counters whose rate is part of the headline: what changed a drawn item other than the simulation's own stepping.
const CORRECTIONS := [
	"read.replaced", "read.asked", "read.rewrites", "read.rewrites_same",
	"sched.misses", "pred.adopted_moved", "pred.late", "pred.removed", "pred.take_swap_moved", "sum.mismatch", "sum.late",
	"v2.port", "v2.shift", "v2.whole",
]
## Group order in the readout; other prefixes follow, sorted.
const GROUPS := ["v2", "pred", "sum", "grp", "read", "hand", "cert", "sched", "split", "net"]
const WINDOW_MSEC := 5000

static var on := false
static var _mutex := Mutex.new()
static var _totals := {}  # name -> float, counted up (add / set_total)
static var _gauges := {}  # name -> float, the latest level (set_value)
static var _samples: Array = []  # [msec, {name: total}], oldest first, within WINDOW_MSEC


static func add(name: String, n: float = 1.0) -> void:
	if not on:
		return
	_mutex.lock()
	_totals[name] = float(_totals.get(name, 0.0)) + n
	_mutex.unlock()


## A total kept elsewhere (a counter another module holds): its rate is worked out here.
static func set_total(name: String, v: float) -> void:
	if not on:
		return
	_mutex.lock()
	_totals[name] = v
	_mutex.unlock()


static func set_value(name: String, v: float) -> void:
	if not on:
		return
	_mutex.lock()
	_gauges[name] = v
	_mutex.unlock()


## Records the totals as of `now_msec` (for the rates) and gives {"names": {name: {"total", "rate", "gauge"}},
## "headline": corrections a second}. A rate is over the oldest sample kept: at most WINDOW_MSEC back (the
## sampling's gap more when it is slower than that).
static func snapshot(now_msec: int) -> Dictionary:
	_mutex.lock()
	_samples.append([now_msec, _totals.duplicate()])
	while _samples.size() > 2 and now_msec - int(_samples[0][0]) > WINDOW_MSEC:
		_samples.pop_front()
	var old: Array = _samples[0]
	var dt := float(now_msec - int(old[0])) / 1000.0
	var names := {}
	var headline := 0.0
	for k: String in _totals:
		var total: float = _totals[k]
		var rate := 0.0
		if dt > 0.0:
			rate = maxf(0.0, total - float((old[1] as Dictionary).get(k, 0.0))) / dt
		names[k] = {"total": total, "rate": rate, "gauge": false}
		if k in CORRECTIONS:
			headline += rate
	for k: String in _gauges:
		names[k] = {"total": float(_gauges[k]), "rate": 0.0, "gauge": true}
	_mutex.unlock()
	return {"names": names, "headline": headline}


static func clear() -> void:
	_mutex.lock()
	_totals.clear()
	_gauges.clear()
	_samples.clear()
	_mutex.unlock()


## The panel's text from a snapshot: the headline, then a heading and a line a name per group.
static func format(snap: Dictionary) -> String:
	var names: Dictionary = snap.get("names", {})
	var lines: PackedStringArray = ["belt corrections /s: %.1f" % float(snap.get("headline", 0.0))]
	var by_group := {}
	for k: String in names:
		var g := k.get_slice(".", 0) if "." in k else "other"
		if not by_group.has(g):
			by_group[g] = []
		(by_group[g] as Array).append(k)
	var order: Array = []
	for g in GROUPS:
		if by_group.has(g):
			order.append(g)
	var rest: Array = by_group.keys().filter(func(g: String) -> bool: return not (g in GROUPS))
	rest.sort()
	order.append_array(rest)
	for g: String in order:
		lines.append("[%s]" % g)
		var keys: Array = by_group[g]
		keys.sort()
		for k: String in keys:
			var e: Dictionary = names[k]
			var short := k.substr(g.length() + 1) if k.begins_with(g + ".") else k
			if bool(e["gauge"]):
				lines.append("  %s %s" % [short, _num(float(e["total"]))])
			else:
				lines.append("  %s %s  %s/s" % [short, _num(float(e["total"])), _num(float(e["rate"]))])
	return "\n".join(lines)


static func _num(v: float) -> String:
	if absf(v - roundf(v)) < 0.005:
		return str(int(roundf(v)))
	return "%.1f" % v
