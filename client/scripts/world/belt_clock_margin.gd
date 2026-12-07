extends RefCounted
## The drawn belt clock's margin behind the game (belt_items.gd: drawn tick = clock - gap - margin).
##
## --belt-clock-margin=smooth|old. `old` (BeltItems' code before): the margin follows `want`, which follows
## each job's ticks (a fast lerp of a time counted in whole frames, since a job was stamped done by the first
## frame to see it), and rises at half the frame's step: whenever a job spilled into a second frame `want`
## rose and the drawn clock ran at half speed for a frame, then fast to catch up, every item hesitating and
## surging (2-3 times a second at 120 fps, more at higher frame rates).
## `smooth`: a job's time is stamped where it ends on its thread (Job.fin_usec), `want` follows a slow
## robust estimate (the 90th percentile of the last WINDOW_USEC of jobs), and the margin rises gently
## (RISE of the step) while the gap is within the slack `want` already has, fast (the old 0.5) only for the
## part past FAST_GAP; it lowers by LOWER only once `want` is LOWER_BAND under it, so it mostly stands still.

const WINDOW_USEC := 1500000
const PERCENTILE := 0.9
## (smooth) The share of the frame's step the margin rises by within FAST_GAP of `want`.
const RISE := 0.02
## (smooth) Past this many ticks short of `want` the margin rises at FAST (what is past it only).
const FAST_GAP := 3.0
## (smooth, without ahead_auto: `want` has no slack of its own) The fast part starts this far short.
const FAST_GAP_TIGHT := 1.0
const FAST := 0.5
## (smooth) The margin starts lowering once `want` is this far under it, lowers to `want` + LOWER_KEEP.
const LOWER_BAND := 1.5
const LOWER_KEEP := 0.5
const LOWER := 0.01

var _tooks := PackedFloat64Array()
var _at := PackedInt64Array()
var _est := -1.0
var _lowering := false


## The old step, exactly as BeltItems had it.
static func margin_next_old(margin: float, want: float, step: float, clock_smooth: bool) -> float:
	var up_slew := 0.5
	var dn_slew := 0.03 if clock_smooth else 0.05
	return move_toward(margin, want, step * (up_slew if want > margin else dn_slew))


## A job's ticks into the estimate (`now_usec` its end).
func add_took(took: float, now_usec: int) -> void:
	_tooks.append(took)
	_at.append(now_usec)
	var cut := 0
	while cut < _at.size() - 1 and now_usec - _at[cut] > WINDOW_USEC:
		cut += 1
	if cut > 0:
		_tooks = _tooks.slice(cut)
		_at = _at.slice(cut)
	var s := _tooks.duplicate()
	s.sort()
	_est = s[int(PERCENTILE * float(s.size() - 1))]


## The estimate of a job's ticks, `fallback` before any job.
func estimate(fallback: float) -> float:
	return _est if _est >= 0.0 else fallback


## The smooth step towards `want` (`tight`: `want` without the ahead_auto slack).
func margin_next(margin: float, want: float, step: float, tight := false) -> float:
	var gap := want - margin
	if gap > 0.0:
		_lowering = false
		var fast_gap := FAST_GAP_TIGHT if tight else FAST_GAP
		var rise := step * RISE
		if gap - rise > fast_gap:
			rise = maxf(rise, minf(step * FAST, gap - fast_gap))
		return minf(want, margin + rise)
	if -gap > LOWER_BAND:
		_lowering = true
	if _lowering:
		var to := want + LOWER_KEEP
		if margin <= to:
			_lowering = false
			return margin
		return maxf(to, margin - step * LOWER)
	return margin


func reset() -> void:
	_tooks = PackedFloat64Array()
	_at = PackedInt64Array()
	_est = -1.0
	_lowering = false
