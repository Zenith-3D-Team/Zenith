extends Node
## --jitter-probe=<out.json>[@stall_ms@stall_s]: how smoothly the character is drawn walking (the owner's "slow
## world load, then the walk shows back and forth until a restart"). Optionally makes the start slow first: every
## frame sleeps stall_ms for the first stall_s seconds of the run (a slow first load: shaders compiling, a busy
## PC), the bridge's I/O thread reading on meanwhile. Then, once the world is ready and SETTLE seconds on, walks
## east, stands, walks west, stands (LEGS), and records each frame the drawn avatar position, the newest sent one
## and the avatar's game clock (rate, gap, drawn tick vs newest). Writes the summary: backward steps while walking
## (frames the drawn character moved against the walk), their total length, the drawn speed's spread, the clock's
## rate at the end; prints it and quits.

const SETTLE := 3.0
## [direction (16-way, -1 stand), seconds]
const LEGS := [[4, 5.0], [-1, 1.5], [12, 5.0], [-1, 1.5]]

var main: Node
var out_path := ""
var stall_ms := 0
var stall_s := 0.0
## How many times LEGS are walked (the 4th @ field).
var repeats := 1
var _round := 0

var _t := 0.0
var _settle := SETTLE
var _leg := -1
var _leg_left := 0.0
var _last_x := NAN
var _rows: Array = []
var _repeat := 0.0


func _process(delta: float) -> void:
	_t += delta
	if stall_ms > 0 and _t < stall_s:
		OS.delay_msec(stall_ms)
	if main == null or main.avatar == null or not Bridge.world_ready:
		return
	if _leg < 0:
		if _t < stall_s:
			return  # the slow start is over before the walk
		_settle -= delta
		if _settle > 0.0:
			return
		_next_leg()
		return
	var av = main.avatar
	var clock = av._clock
	var dir: int = LEGS[_leg][0]
	var x: float = av.position.x
	_rows.append([snappedf(_t, 0.001), snappedf(delta * 1000.0, 0.01), dir, snappedf(x, 0.0001), snappedf(av._target.x, 0.0001),
		snappedf(clock.rate, 0.01), snappedf(clock.gap, 0.01), snappedf(clock.newest - (clock.tick - clock.gap * clock.DELAY_SENDS), 0.01),
		Bridge.update_rate])
	_last_x = x
	_repeat -= delta
	if dir >= 0 and _repeat <= 0.0:
		Bridge.send({"t": "walk", "d": dir})
		_repeat = 0.15
	_leg_left -= delta
	if _leg_left <= 0.0:
		_next_leg()


func _next_leg() -> void:
	_leg += 1
	if _leg >= LEGS.size() and _round + 1 < repeats:
		_round += 1
		_leg = 0
	if _leg >= LEGS.size():
		Bridge.send({"t": "walk", "d": -1})
		_finish()
		return
	_leg_left = LEGS[_leg][1]
	_repeat = 0.0
	if int(LEGS[_leg][0]) < 0:
		Bridge.send({"t": "walk", "d": -1})


## The summary of `rows` (the probe's frames): per walking leg, frames whose drawn x moved against the walk
## (beyond 1 mm), their total length, and the drawn speed's spread (tiles a second, frames 0.5 s into the leg on).
static func summarize(rows: Array) -> Dictionary:
	var legs := {}
	var back_frames := 0
	var back_len := 0.0
	var walk_frames := 0
	var speeds: Array[float] = []
	var lead: Array[float] = []
	var prev: Array = []
	var leg_start := 0.0
	for r in rows:
		if not prev.is_empty() and int(prev[2]) != int(r[2]):
			leg_start = float(r[0])
		if not prev.is_empty() and int(r[2]) >= 0 and int(prev[2]) == int(r[2]):
			var sign := 1.0 if int(r[2]) == 4 else -1.0
			var dx := (float(r[3]) - float(prev[3])) * sign
			var dt := float(r[0]) - float(prev[0])
			walk_frames += 1
			if dx < -0.001:
				back_frames += 1
				back_len += -dx
			if float(r[0]) - leg_start >= 0.5 and dt > 0.0:
				speeds.append(dx / dt)
			lead.append(float(r[7]))
		prev = r
	speeds.sort()
	var med := speeds[speeds.size() / 2] if not speeds.is_empty() else 0.0
	var spread := 0.0
	for s in speeds:
		spread += absf(s - med)
	legs["walk_frames"] = walk_frames
	legs["back_frames"] = back_frames
	legs["back_tiles"] = snappedf(back_len, 0.001)
	legs["speed_median"] = snappedf(med, 0.001)
	legs["speed_mean_abs_dev"] = snappedf(spread / maxf(1.0, speeds.size()), 0.001)
	legs["rate_end"] = float(rows[-1][5]) if not rows.is_empty() else 0.0
	legs["drawn_behind_ticks_median"] = 0.0
	if not lead.is_empty():
		lead.sort()
		legs["drawn_behind_ticks_median"] = lead[lead.size() / 2]
	return legs


func _finish() -> void:
	var s := summarize(_rows)
	s["stall_ms"] = stall_ms
	s["stall_s"] = stall_s
	s["frames"] = _rows
	var f := FileAccess.open(out_path, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(s))
		f.close()
	var short := s.duplicate()
	short.erase("frames")
	print("[jitter-probe] ", JSON.stringify(short))
	get_tree().quit()
