extends SceneTree
## SpriteFxNative (C++) & SpriteFx (sprite_fx.gd) verification:
## emission, physics (vel/rise/drag/spin_rate), flat vs billboard 20-float buffer layout,
## fade-in/fade-out, cyclic vs non-cyclic frames, ring-buffer (fx_opt=true) vs FIFO (fx_opt=false)
## capacity overwrite, kill() O(1) + stale handle safety, MomentHold, and 1,200-card benchmark.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/sprite_fx_native_test.gd

const SpriteFx := preload("res://scripts/fx/sprite_fx.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var _fails := 0
var _checks := 0


func _check(cond: bool, what: String) -> void:
	_checks += 1
	if not cond:
		_fails += 1
		if _fails <= 20:
			print("FAIL: ", what)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("SpriteFxNative"):
		print("sprite_fx_native_test: SpriteFxNative missing (DLL not rebuilt)")
		quit(1)
		return
	var saved_opt := SpriteFx.fx_opt
	var saved_hold := MomentHold.on
	MomentHold.on = false
	SpriteFx.fx_opt = true

	_test_native_physics_and_layout()
	_test_native_fade_and_frames()
	_test_native_capacity_and_kill()
	await _test_sprite_fx_wrapper_and_bench()

	SpriteFx.fx_opt = saved_opt
	MomentHold.on = saved_hold
	print("sprite_fx_native_test: %d checks, %d failures" % [_checks, _fails])
	quit(1 if _fails > 0 else 0)


func _test_native_physics_and_layout() -> void:
	var nat: RefCounted = ClassDB.instantiate("SpriteFxNative")
	# Billboard pool: cap=4, aspect=1.5, frames=10, cyclic=false, flat=false, fade_in=0.0, fade_out=0.0
	var bb: int = nat.add_pool(4, 1.5, 10, false, false, 0.0, 0.0)
	var h: int = nat.emit(bb, Vector3(1.0, 2.0, 3.0), 2.0, 4.0, Color(0.2, 0.4, 0.6, 0.8), 0.0, true)
	nat.set_v3(bb, h, 1, Vector3(4.0, 0.0, -2.0))  # vel
	nat.set_f(bb, h, 8, 2.0)   # rise
	nat.set_f(bb, h, 9, 0.5)   # drag
	nat.set_f(bb, h, 3, 4.0)   # size1
	nat.set_f(bb, h, 5, 1.5)   # spin_rate
	var shown: int = nat.step_pool(bb, 1.0, RID(), false, true)
	_check(shown == 1 and nat.count() == 1, "billboard emit & step_pool count == 1")
	# After dt=1.0: vy = (0 + 2*1)*(1-0.5) = 1.0, vx = 4*(1-0.5) = 2.0, vz = -2*(1-0.5) = -1.0
	# pos = (3.0, 3.0, 2.0), spin = 1.5, t = 1/4 = 0.25, w = lerp(2,4,0.25) = 2.5, h = 2.5*1.5 = 3.75, frame = 0.25*10 = 2.5
	var buf: PackedFloat32Array = nat.pool_buffer(bb)
	_check(is_equal_approx(buf[0], 2.5) and is_equal_approx(buf[5], 3.75) and is_equal_approx(buf[10], 1.0),
		"billboard buffer basis scale & Z=1.0")
	_check(is_equal_approx(buf[3], 3.0) and is_equal_approx(buf[7], 3.0) and is_equal_approx(buf[11], 2.0),
		"billboard buffer physics position matches")
	_check(is_equal_approx(buf[12], 0.2) and is_equal_approx(buf[13], 0.4) and is_equal_approx(buf[14], 0.6) and is_equal_approx(buf[15], 0.8),
		"billboard buffer color matches")
	_check(is_equal_approx(buf[16], 2.5) and is_equal_approx(buf[18], 1.5),
		"billboard buffer frame & spin match")

	# Flat pool: cap=2, aspect=0.5, frames=4, cyclic=false, flat=true
	var fl: int = nat.add_pool(2, 0.5, 4, false, true, 0.0, 0.0)
	var hf: int = nat.emit(fl, Vector3(5.0, 0.1, 6.0), 2.0, 10.0, Color.WHITE, 2.0, true)
	nat.set_f(fl, hf, 10, 1.2)  # angle = 1.2
	_check(nat.step_pool(fl, 0.5, RID(), false, true) == 1, "flat pool step_pool count == 1")
	var fbuf: PackedFloat32Array = nat.pool_buffer(fl)
	var cs := cos(1.2)
	var sn := sin(1.2)
	_check(is_equal_approx(fbuf[0], cs * 2.0) and is_equal_approx(fbuf[1], -sn * 1.0)
		and is_equal_approx(fbuf[6], 1.0) and is_equal_approx(fbuf[8], -sn * 2.0) and is_equal_approx(fbuf[9], -cs * 1.0)
		and is_equal_approx(fbuf[16], 2.0),
		"flat pool 20-float rotation matrix & fixed frame layout")


func _test_native_fade_and_frames() -> void:
	var nat: RefCounted = ClassDB.instantiate("SpriteFxNative")
	# Cyclic pool with fade_in=0.2, fade_out=0.2, frames=60
	var p: int = nat.add_pool(4, 1.0, 60, true, false, 0.2, 0.2)
	var h: int = nat.emit(p, Vector3.ZERO, 1.0, 10.0, Color(1.0, 1.0, 1.0, 0.5), 10.0, true)
	nat.set_f(p, h, 7, 15.0)  # fps = 15
	# t = 1/10 = 0.1 < 0.2 -> alpha = 0.5 * (0.1 / 0.2) = 0.25, frame = fmod(10 + 1*15, 60) = 25
	nat.step_pool(p, 1.0, RID(), false, true)
	var b1: PackedFloat32Array = nat.pool_buffer(p)
	_check(is_equal_approx(b1[15], 0.25) and is_equal_approx(b1[16], 25.0), "fade_in & cyclic frame")
	# Advance another 8.0s -> age = 9.0, t = 0.9 > 0.8 -> alpha = 0.5 * (0.1 / 0.2) = 0.25, frame = fmod(10 + 135, 60) = 25
	nat.step_pool(p, 8.0, RID(), false, true)
	var b2: PackedFloat32Array = nat.pool_buffer(p)
	_check(is_equal_approx(b2[15], 0.25) and is_equal_approx(b2[16], 25.0), "fade_out & cyclic wrap")
	# Advance 1.0s -> age=10.0 >= life -> expired
	_check(nat.step_pool(p, 1.0, RID(), false, true) == 0 and nat.count() == 0, "particle expires at life")


func _test_native_capacity_and_kill() -> void:
	var nat: RefCounted = ClassDB.instantiate("SpriteFxNative")
	var p: int = nat.add_pool(3, 1.0, 1, false, false, 0.0, 0.0)
	var h0: int = nat.emit(p, Vector3(0, 0, 0), 1.0, 5.0, Color.WHITE, 0.0, true)
	var h1: int = nat.emit(p, Vector3(1, 0, 0), 1.0, 5.0, Color.WHITE, 0.0, true)
	var h2: int = nat.emit(p, Vector3(2, 0, 0), 1.0, 5.0, Color.WHITE, 0.0, true)
	var h3: int = nat.emit(p, Vector3(3, 0, 0), 1.0, 5.0, Color.WHITE, 0.0, true)  # overwrites slot 0
	_check(nat.pool_count(p) == 3, "ring overwrite caps pool at capacity 3")
	_check(not nat.kill(p, h0), "stale handle h0 rejected after ring overwrite")
	_check(nat.kill(p, h3) and nat.step_pool(p, 0.0, RID(), false, true) == 2, "kill(h3) removes slot 0 without touching others")
	_check(nat.kill(p, h1) and nat.kill(p, h2), "remaining handles still valid after swap-and-pop")
	_check(nat.step_pool(p, 0.0, RID(), false, true) == 0, "all killed cards cleared")

	# FIFO mode (fx_opt=false)
	var f0: int = nat.emit(p, Vector3(10, 0, 0), 1.0, 5.0, Color.WHITE, 0.0, false)
	var f1: int = nat.emit(p, Vector3(11, 0, 0), 1.0, 5.0, Color.WHITE, 0.0, false)
	var f2: int = nat.emit(p, Vector3(12, 0, 0), 1.0, 5.0, Color.WHITE, 0.0, false)
	var f3: int = nat.emit(p, Vector3(13, 0, 0), 1.0, 5.0, Color.WHITE, 0.0, false)
	_check(nat.pool_count(p) == 3 and not nat.kill(p, f0) and nat.kill(p, f1) and nat.kill(p, f2) and nat.kill(p, f3),
		"FIFO overwrite evicts oldest f0 and keeps f1, f2, f3")

	# MomentHold skip when clean
	nat.clear()
	var mh: int = nat.emit(p, Vector3(7, 0, 0), 1.0, 2.0, Color.WHITE, 0.0, true)
	_check(nat.step_pool(p, 0.5, RID(), false, true) == 1, "initial step shows 1")
	_check(nat.step_pool(p, 0.0, RID(), true, true) == 1, "MomentHold skip preserves shown=1")
	_check(is_equal_approx(nat.get_f(p, mh, 0, -1.0), 0.5), "MomentHold does not advance age")


func _test_sprite_fx_wrapper_and_bench() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var sprites := SpriteFx.new()
	holder.add_child(sprites)
	await process_frame

	var c := sprites.emit("smoke", Vector3(2.0, 1.0, -3.0), 1.2, 5.0, Color(0.9, 0.8, 0.7, 0.6))
	_check(c != null and sprites.count() == 1, "SpriteFx.emit creates native card")
	c.vel = Vector3(1.0, 0.5, 0.0)
	c.rise = 0.2
	c.size1 = 2.4
	sprites._process(0.5)
	_check(is_equal_approx(c.age, 0.5) and c.pos.x > 2.4, "SpriteFx.Card reads live native state")
	sprites.kill(c)
	sprites._process(0.016)
	_check(sprites.count() == 0, "SpriteFx.kill expires card")

	# 1,200-card benchmark
	sprites.clear()
	var sheets := [["smoke", 400], ["flame-stream", 400], ["dust", 160], ["bullet-hit", 96], ["sparks", 64], ["hit", 48], ["small-explosion", 32]]
	for pair: Array in sheets:
		for j in int(pair[1]):
			var sc := sprites.emit(str(pair[0]), Vector3(float(j % 32), 0.8, float(j / 32)), 1.0, 10.0)
			if sc != null:
				sc.vel = Vector3(0.2, 0.3, -0.1)
				sc.rise = 0.05
				sc.drag = 0.1
				sc.spin_rate = 0.4
				sc.size1 = 1.8
	_check(sprites.count() == 1200, "1,200 cards seeded (%d)" % sprites.count())
	for _w in 5:
		sprites._process(1.0 / 60.0)
	var times: Array = []
	var total := 0
	for _f in 60:
		var t0 := Time.get_ticks_usec()
		sprites._process(1.0 / 60.0)
		var dt := Time.get_ticks_usec() - t0
		times.append(dt)
		total += dt
	times.sort()
	var avg_ms := float(total) / 60.0 / 1000.0
	var p50_ms := float(times[30]) / 1000.0
	print("BENCH SpriteFxNative 1,200 cards (60 frames): avg=%.3f ms, p50=%.3f ms, n=%d" % [avg_ms, p50_ms, sprites.count()])
	_check(p50_ms < 0.8, "SpriteFxNative 1,200 cards p50 %.3f ms < 0.8 ms" % p50_ms)

	holder.queue_free()
	await process_frame
