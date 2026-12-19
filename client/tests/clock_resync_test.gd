extends SceneTree
## load-jitter: the game clock (game_clock.gd) after a join whose first second handed the messages over late.
##   1. First reading low (15 ticks/s: the join's backlog), then the game's 60: with --clock-resync (on) the
##      rate is ~60 within 5 s; off (as before) it is still under 40 (it took ~35 s).
##   2. One burst window (120/s) between steady 60s is still only smoothed (no resync to 120).
##   3. A real slowdown to 30 UPS is taken up within 5 s.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/clock_resync_test.gd

const GameClock := preload("res://scripts/world/game_clock.gd")

const FRAME := 0.05

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


## Runs `clock` for `seconds` with messages every frame advancing `ups` ticks a second; returns the last tick.
func feed(clock, k: float, ups: float, seconds: float) -> float:
	for _i in int(round(seconds / FRAME)):
		clock.advance(FRAME)
		k += ups * FRAME
		clock.heard(k)
	return k


func late_join(resync: bool) -> float:
	GameClock.resync = resync
	var c := GameClock.new()
	c.heard(1000.0)
	var k := feed(c, 1000.0, 15.0, 1.05)  # the first window: messages handed over late
	k = feed(c, k, 60.0, 5.0)
	return c.rate


func _init() -> void:
	GameClock.smooth_rate = true
	check(GameClock.resync, "--clock-resync is on by default")
	var on := late_join(true)
	var off := late_join(false)
	print("late join: rate after 6 s with resync %.2f, without %.2f" % [on, off])
	check(absf(on - 60.0) < 3.0, "resync: a low first reading is taken back to ~60 within 5 s (got %.2f)" % on)
	check(off < 40.0, "off: as before, still under 40 after 5 s (got %.2f)" % off)

	GameClock.resync = true
	var b := GameClock.new()
	b.heard(1000.0)
	var k := feed(b, 1000.0, 60.0, 4.0)
	var before: float = b.rate
	k = feed(b, k, 120.0, 1.0)
	k = feed(b, k, 60.0, 1.0)
	check(b.rate < before * 1.1, "one burst window is only smoothed (%.2f -> %.2f)" % [before, b.rate])

	var s := GameClock.new()
	s.heard(1000.0)
	k = feed(s, 1000.0, 60.0, 4.0)
	k = feed(s, k, 30.0, 5.0)
	check(absf(s.rate - 30.0) < 3.0, "a real slowdown to 30 UPS is taken up within 5 s (got %.2f)" % s.rate)

	if fails == 0:
		print("ALL PASS clock_resync_test")
	quit(1 if fails > 0 else 0)
