extends SceneTree
## perf-world-8: FluidsPower's windows (fluids_power.gd, --fluid-windows-index) and the burner inserters'
## scan (burner_fx.gd, --burner-scan), each with the switch on and off over the same busy world: the same
## windows and the same burning burners either way, the indexed ways do less (a complete `fl` that moves no
## windowed unit draws nothing again; only the inserters near the listener are looked at). Prints the time
## of each way and of fx.gd _scan's parts (fx_machines, fx_burners, fx_movers, fx_loops).
## Headless, a real world.gd with ChunkViews unbuilt (no models: windowed pipes find no mesh and draw no
## column, as in a test without packs; tanks draw, with --tank-window's switch held on).
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/fluids_burner_scan_test.gd

const TestEnv := preload("res://tests/test_env.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const BurnerFx := preload("res://scripts/fx/burner_fx.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const SoundFixtures := preload("res://tests/sound_fixtures.gd")
const MachinePlumes := preload("res://scripts/fx/machine_plumes.gd")

## The busy world: CHUNKS x CHUNKS chunks round the origin, each with these.
const CHUNKS := 15
const PIPES := 40  # straight pipes in a row, every second one windowed (`pw`)
const TANKS := 1
const MACHINES := 20  # assemblers with two fluid boxes each, working
const INSERTERS := 40  # of which BURNERS are burner inserters; every hand moving
const BURNERS := 6
const RUNS := 15
const TANK_FLOATS := 20  # a tank window's in its MultiMesh's buffer

var _fails := 0
var _unit := 1000
## Loaded at run time: world.gd and fx.gd name the Bridge autoload, not there yet when a -s script compiles.
var WorldScript: Script
var FluidsPower: Script
var FxScript: Script


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _initialize() -> void:
	TestEnv.isolate("fluids-burner-scan-test")
	create_timer(240.0).timeout.connect(func() -> void:
		print("FAIL fluids_burner_scan_test: timed out")
		quit(1))
	_run.call_deferred()


func _next() -> int:
	_unit += 1
	return _unit


func _run() -> void:
	WorldScript = load("res://scripts/world/world.gd")
	FluidsPower = load("res://scripts/world/fluids_power.gd")
	FxScript = load("res://scripts/fx/fx.gd")
	var w = WorldScript.new()
	root.add_child(w)
	w.protos.add_entities([
		[1, "storage-tank", "storage-tank", -1.5, -1.5, 1.5, 1.5, 100, 100, 100, 3, 3],
		[2, "pipe", "pipe", -0.5, -0.5, 0.5, 0.5, 100, 100, 100, 1, 1],
		[3, "assembling-machine-2", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 150, 150, 150, 3, 3],
		[4, "inserter", "inserter", -0.15, -0.15, 0.15, 0.15, 150, 150, 50, 1, 1],
		[5, "burner-inserter", "inserter", -0.15, -0.15, 0.15, 0.15, 150, 100, 50, 1, 1],
	])
	w.protos.fluid_colors["water"] = Color(0.2, 0.4, 1.0)
	w.protos.fluid_colors["crude-oil"] = Color(0.1, 0.1, 0.1)
	var fl: Array = []  # a complete `fl`'s list
	var tanks: Array = []
	var plain: Array = []  # units in `fl` that show no window (machines, unwindowed pipes)
	var inserters := {}
	var burner_units := {}
	var half := CHUNKS / 2
	for cy in range(-half, half + 1):
		for cx in range(-half, half + 1):
			var c := Vector2i(cx, cy)
			w.chunks[c] = ChunkView.new()
			var ox := cx * 32
			var oy := cy * 32
			for i in PIPES:
				var u := _next()
				var x := ox + 1 + (i % 30)
				var y := oy + 2 + (i / 30)
				var extra := {"pc": 10, "pc_mod": 1}
				if (x + y) % 2 == 0:
					extra["pw"] = 1
				else:
					plain.append(u)
				w._add([u, 2, x * 256 + 128, y * 256 + 128, 0, extra])
				fl.append_array([u, 0, 0, 50, 100, 15])
			for i in TANKS:
				var u := _next()
				w._add([u, 1, (ox + 5) * 256 + 128, (oy + 8) * 256 + 128, 0])
				tanks.append(u)
				fl.append_array([u, 0, 0, 12000, 25000, 15])
			for i in MACHINES:
				var u := _next()
				w._add([u, 3, (ox + 2 + (i % 8) * 4) * 256 + 128, (oy + 12 + (i / 8) * 4) * 256 + 128, 0])
				fl.append_array([u, 0, 0, 20, 100, 15, u, 1, 1, 10, 100, 15])
				plain.append(u)
				w.working[u] = 1
				if not w._stated.has(c):
					w._stated[c] = {}
				w._stated[c][u] = true
			for i in INSERTERS:
				var u := _next()
				var burner := i < BURNERS
				w._add([u, 5 if burner else 4, (ox + 1 + i % 30) * 256 + 128, (oy + 26 + i / 30) * 256 + 128, 0])
				inserters[u] = 1
				if burner:
					burner_units[u] = true
	# fluid_name(id): the test's ids 0 water, 1 crude oil.
	w.protos.fluid_names[0] = "water"
	w.protos.fluid_names[1] = "crude-oil"
	w.protos.fluid_names[2] = "steam"
	await process_frame
	print("world: %d entities, %d fluid boxes, %d inserters (%d burner)" % [w.entities.size(), fl.size() / 6,
		inserters.size(), burner_units.size()])
	await _tank_windows(w, fl, tanks)
	await _fluids(w, fl, tanks, plain)
	await _burners(w, inserters, burner_units)
	await _fx_scan(w, inserters)
	await _fx_scan_slice_test(w)
	await _fx_scan_slice_plumes_test(w)
	await _sfx_loop_stagger_test()
	w.queue_free()
	await process_frame
	print("fluids_burner_scan_test: %s (%d failures)" % ["ok" if _fails == 0 else "FAIL", _fails])
	quit(1 if _fails > 0 else 0)


static func _fl_msg(k: int, list: Array) -> Dictionary:
	return {"t": "fl", "k": k, "part": 1, "parts": 1, "l": list}


## A copy of `fl` with unit `u`'s first box's amount set to `amount`.
static func _with_amount(fl: Array, u: int, amount: int) -> Array:
	var out := fl.duplicate()
	var i := 0
	while i + 5 < out.size():
		if int(out[i]) == u:
			out[i + 3] = amount
			return out
		i += 6
	return out


## The tank windows drawn, as sorted strings (order is the walk's, not the drawing's), without the time their
## glide began.
static func _spots(fp) -> Array:
	var out: Array = []
	var buffer: PackedFloat32Array = fp.tank_buffer
	for at in range(0, buffer.size(), TANK_FLOATS):
		out.append(str(buffer.slice(at, at + TANK_FLOATS - 2)))
	out.sort()
	return out


## The tank window drawn for a tank at (x, y), its 20 floats, or empty. Its transform stands on the wall's axis:
## that plus the wall's radius is where the glass is, just inside the tank's south edge.
static func _window_at(fp, x: float, y: float) -> PackedFloat32Array:
	var buffer: PackedFloat32Array = fp.tank_buffer
	for at in range(0, buffer.size(), TANK_FLOATS):
		var one := buffer.slice(at, at + TANK_FLOATS)
		var south := one[11] + one[10] - y
		if is_equal_approx(one[3], x) and south > 1.0 and south < 1.5:
			return one
	return PackedFloat32Array()


## The part of `fl` read 24 tiles round `focus`, without unit `out`.
static func _read_round(w, fl: Array, focus: Vector2, out: int) -> Array:
	var part: Array = []
	for i in range(0, fl.size(), 6):
		var off: Vector2 = (w.entities[int(fl[i])].pos - focus).abs()
		if int(fl[i]) != out and maxf(off.x, off.y) <= 24.0:
			part.append_array(fl.slice(i, i + 6))
	return part


## N8: what a tank shows. Off without the switch; empty ones have their glass; one too far off to be read keeps its
## level; steam is a cloud; and the shader compiles.
func _tank_windows(w, fl: Array, tanks: Array) -> void:
	_check(not FluidsPower.tank_windows, "tank windows are off without --tank-window=on")
	var off = await _make_fp(w, true)
	off.handle(_fl_msg(1, fl))
	off._process(0.0)
	_check(off.tank_buffer.is_empty() and off._windows == null, "off: no tank window, not even a node for them")
	off.queue_free()
	await process_frame
	FluidsPower.tank_windows = true
	var fp = await _make_fp(w, true)
	var uniforms: Array = []
	for u: Dictionary in (fp._windows.material_override as ShaderMaterial).shader.get_shader_uniform_list():
		uniforms.append(str(u["name"]))
	_check("glide" in uniforms and "frame" in uniforms, "tank_window.gdshader compiles (its uniforms: %s)" % str(uniforms))
	var near := 0
	var far := 0
	for u: int in tanks:
		var pos: Vector2 = w.entities[u].pos
		if pos.is_equal_approx(Vector2(5.5, 8.5)):
			near = u
		elif pos.is_equal_approx(Vector2(69.5, 8.5)):
			far = u
	_check(near != 0 and far != 0, "a tank near the focus and one far from it")
	w.set_focus(Vector2.ZERO)
	fp.handle(_fl_msg(1, fl))
	fp._process(0.0)
	var one := _window_at(fp, 5.5, 8.5)
	var linear := Color(0.2, 0.4, 1.0).srgb_to_linear()
	_check(one.size() == TANK_FLOATS and is_equal_approx(one[17], 0.48) and is_equal_approx(one[16], 0.48),
		"a tank first seen shows its level at once (12000 of 25000): %s" % str(one))
	_check(one.size() == TANK_FLOATS and is_equal_approx(one[12], linear.r) and is_equal_approx(one[13], linear.g)
		and is_equal_approx(one[14], linear.b), "in the fluid's own colour, linear")
	# What is read round (0, 0), 24 tiles each way, without the near tank: that is empty, the far one just not read.
	var left := _read_round(w, fl, Vector2.ZERO, near)
	var half := _fl_msg(20, left)
	half["part"] = 2
	half["parts"] = 2
	fp.handle(half)
	fp._process(0.0)
	one = _window_at(fp, 5.5, 8.5)
	_check(one.size() == TANK_FLOATS and is_equal_approx(one[17], 0.48), "with a part of the fl lost no tank is called empty")
	fp.handle(_fl_msg(2, left))
	fp._process(0.0)
	one = _window_at(fp, 5.5, 8.5)
	_check(one.size() == TANK_FLOATS and one[17] == 0.0, "an empty tank keeps its window, its level going to nothing")
	one = _window_at(fp, 69.5, 8.5)
	_check(one.size() == TANK_FLOATS and is_equal_approx(one[17], 0.48), "a tank too far to be read keeps the level last read")
	w.set_focus(Vector2(64.0, 0.0))
	fp._update_windows()
	one = _window_at(fp, 69.5, 8.5)
	_check(one.size() == TANK_FLOATS and is_equal_approx(one[17], 0.48), "also beside it, until an fl was read there")
	fp.handle(_fl_msg(3, _read_round(w, fl, Vector2(64.0, 0.0), far)))
	fp._process(0.0)
	one = _window_at(fp, 69.5, 8.5)
	_check(one.size() == TANK_FLOATS and one[17] == 0.0, "drained while away: empty once read again")
	w.set_focus(Vector2.ZERO)
	fp.handle(_fl_msg(4, left + [near, 1, 2, 25000, 25000, 165]))
	fp._process(0.0)
	one = _window_at(fp, 5.5, 8.5)
	_check(one.size() == TANK_FLOATS and one[19] > 1.5, "steam is drawn as a gas")
	fp._window_chunks.clear()
	fp.fluids = {}
	w.entities_changed.emit(Vector2i(0, 0))
	_check(fp._windows_dirty, "a tank placed empty gets its window at once")
	fp.queue_free()
	FluidsPower.tank_windows = false
	await process_frame


func _make_fp(w, index: bool):
	FluidsPower.windows_index = index
	var fp = FluidsPower.new()
	fp.world = w
	root.add_child(fp)
	await process_frame
	fp.reset()
	fp._process(0.0)
	return fp


func _fluids(w, fl: Array, tanks: Array, plain: Array) -> void:
	var was_index: bool = FluidsPower.windows_index
	var was_tanks: bool = FluidsPower.tank_windows
	FluidsPower.tank_windows = true
	var results := {}
	for index: bool in [false, true]:
		var fp = await _make_fp(w, index)
		var tag := "index" if index else "old"
		fp.handle(_fl_msg(1, fl))
		var r0: int = fp.window_rebuilds
		fp._process(0.0)
		_check(fp.window_rebuilds == r0 + 1, "%s: the first fl draws the windows" % tag)
		var first := _spots(fp)
		first.append("pipe columns %d" % fp.pipe_fluid_spots.size())
		# An `fl` that moves only boxes no window shows (a machine's, an unwindowed pipe's).
		var quiet := _with_amount(_with_amount(fl, int(plain[0]), 77), int(plain[1]), 33)
		var r1: int = fp.window_rebuilds
		fp.handle(_fl_msg(2, quiet))
		fp._process(0.0)
		if index:
			_check(fp.window_rebuilds == r1 and fp.fl_skips == 1,
				"index: an fl that changes no windowed unit draws nothing again (rebuilds %d -> %d, skips %d)"
				% [r1, fp.window_rebuilds, fp.fl_skips])
		else:
			_check(fp.window_rebuilds == r1 + 1, "old: every complete fl draws the windows again")
		# A tank's level moves: drawn again, in both.
		var moved := _with_amount(quiet, int(tanks[3]), 24000)
		var r2: int = fp.window_rebuilds
		fp.handle(_fl_msg(3, moved))
		fp._process(0.0)
		_check(fp.window_rebuilds == r2 + 1, "%s: a tank's level moving draws the windows again" % tag)
		var second := _spots(fp)
		second.append("pipe columns %d" % fp.pipe_fluid_spots.size())
		_check(second != first, "%s: the moved tank's window changed" % tag)
		# A chunk without windows changes (the world's entities_changed): nothing drawn in the indexed way.
		var r3: int = fp.window_rebuilds
		w.entities_changed.emit(Vector2i(99, 99))
		fp._process(0.0)
		_check(fp.window_rebuilds == r3, "%s: an empty chunk's change draws nothing again" % tag)
		# A chunk with a tank changes: drawn again in both.
		w.entities_changed.emit(Vector2i(0, 0))
		fp._process(0.0)
		_check(fp.window_rebuilds == r3 + 1, "%s: a tank's chunk changing draws the windows again" % tag)
		var third := _spots(fp)
		third.append("pipe columns %d" % fp.pipe_fluid_spots.size())
		_check(third == second, "%s: and the same windows" % tag)
		# Time: a complete `fl` that moves one machine's box, handled and drawn (or not).
		var times: Array = []
		var r_t: int = fp.window_rebuilds
		for run in RUNS:
			var msg := _fl_msg(10 + run, _with_amount(fl, int(plain[run % plain.size()]), 1 + run))
			fp.handle(msg)
			var t0 := Time.get_ticks_usec()
			fp._process(0.0)
			times.append(Time.get_ticks_usec() - t0)
		times.sort()
		print("%s: %d of %d fl's drew the windows again" % [tag, fp.window_rebuilds - r_t, RUNS])
		# And _update_windows itself, forced (the walk: every fluid box, or the windowed ones).
		var walks: Array = []
		for run in RUNS:
			var t0 := Time.get_ticks_usec()
			fp._update_windows()
			walks.append(Time.get_ticks_usec() - t0)
		walks.sort()
		print("%s: fl's _process median %.2f ms (max %.2f), _update_windows median %.2f ms" % [tag,
			times[RUNS / 2] / 1000.0, times[RUNS - 1] / 1000.0, walks[RUNS / 2] / 1000.0])
		results[index] = [first, second]
		fp.queue_free()
		await process_frame
	_check(results[true][0] == results[false][0] and results[true][1] == results[false][1],
		"index and old draw the same tank windows and pipe columns (%d)" % (results[true][0] as Array).size())
	print("pipe columns drawn: %s" % str((results[true][0] as Array).back()))
	_check((results[true][0] as Array).size() - 1 == CHUNKS * CHUNKS * TANKS,
		"every tank drew its window (%d)" % (results[true][0] as Array).size())
	FluidsPower.windows_index = was_index
	FluidsPower.tank_windows = was_tanks


func _burners(w, inserters: Dictionary, burner_units: Dictionary) -> void:
	var was: bool = BurnerFx.near_scan
	var mesh := BoxMesh.new()
	BurnerFx._burners[mesh] = BurnerFx.VENT
	var mesh_of := func(rec) -> Mesh:
		return mesh if burner_units.has(int(rec.unit)) else null
	var vent_of := func(rec) -> Vector3: return BurnerFx.vent_at(rec.pos, 0.0)
	var focus := Vector2(10.0, 20.0)
	var got := {}
	for near: bool in [false, true]:
		BurnerFx.near_scan = near
		var b := BurnerFx.new()
		b.follow(w)
		var times: Array = []
		var sources: Array = []
		for run in RUNS:
			sources = []
			var t0 := Time.get_ticks_usec()
			b.scan(w.entities, inserters, focus, 40.0, sources, mesh_of, vent_of, w)
			times.append(Time.get_ticks_usec() - t0)
		times.sort()
		var keys: Array = b.burning.keys()
		keys.sort()
		var heard: Array = []
		for s: Dictionary in sources:
			heard.append(str(s["key"]))
		heard.sort()
		got[near] = [keys, heard]
		print("burner scan %s: median %.3f ms (max %.3f), %d hands looked at, %d burning" % [
			"near" if near else "old", times[RUNS / 2] / 1000.0, times[RUNS - 1] / 1000.0, b.looked, keys.size()])
		if near:
			_check(b.looked < inserters.size() / 4, "near: only the near chunks' hands looked at (%d of %d)"
				% [b.looked, inserters.size()])
			# A chunk changes: its inserters are read again (one more burner placed there is found).
			var u := _next()
			w._add([u, 5, 12 * 256 + 128, 21 * 256 + 128, 0])
			inserters[u] = 1
			burner_units[u] = true
			w.entities_changed.emit(w.chunk_of(Vector2(12.5, 21.5)))
			b.scan(w.entities, inserters, focus, 40.0, [], mesh_of, vent_of, w)
			_check(b.burning.has(u), "near: a burner added to a changed chunk burns")
			b.burning.erase(u)
			inserters.erase(u)
			burner_units.erase(u)
		b.follow(null)
	_check(got[true][0] == got[false][0] and not (got[true][0] as Array).is_empty(),
		"near and old find the same burning burners (%d)" % (got[true][0] as Array).size())
	_check(got[true][1] == got[false][1], "near and old play the same crackles (%s)" % str(got[true][1]))
	BurnerFx._burners.erase(mesh)
	BurnerFx.near_scan = was


## fx.gd _scan in the busy world, each way, with its parts (Probing).
func _fx_scan(w, inserters: Dictionary) -> void:
	var was: bool = BurnerFx.near_scan
	var mesh := BoxMesh.new()
	BurnerFx._burners[mesh] = BurnerFx.VENT  # any(): the burners' walk runs, as with Vasillo's pack
	var fx = FxScript.new()
	fx.world = w
	root.add_child(fx)
	await process_frame
	for u in inserters:
		w.animator.arm_working[u] = 1
	var was_probe := Probing.on
	Probing.on = true
	for near: bool in [false, true]:
		BurnerFx.near_scan = near
		Probing.prof.clear()
		var times: Array = []
		for run in RUNS:
			var t0 := Time.get_ticks_usec()
			fx._scan(0.25)
			times.append(Time.get_ticks_usec() - t0)
		times.sort()
		var parts := ""
		for key in ["fx_machines", "fx_burners", "fx_movers", "fx_loops"]:
			parts += " %s %.3f" % [key, float(Probing.prof.get(key, 0)) / RUNS / 1000.0]
		print("fx _scan (%s): median %.3f ms; parts per scan:%s" % ["near" if near else "old",
			times[RUNS / 2] / 1000.0, parts])
	Probing.on = was_probe
	Probing.prof.clear()
	for u in inserters:
		w.animator.arm_working.erase(u)
	fx.burners.follow(null)
	fx.queue_free()
	await process_frame
	BurnerFx._burners.erase(mesh)
	BurnerFx.near_scan = was


## (--fx-scan-slice=on|off) Multi-frame slicing, top-K per-group pre-cull, KEEP_BONUS parity, and mid-slice removal/reset.
func _fx_scan_slice_test(w) -> void:
	var was_slice: bool = FxScript.scan_slice
	var was_stagger: bool = Sfx.loop_stagger
	var was_ready: bool = SoundBank._ready
	Sfx.loop_stagger = false  # test single-scan cold 3-voice selection parity first
	var had_asm: bool = SoundBank._working.has("assembling-machine-2")
	var old_asm: Variant = SoundBank._working.get("assembling-machine-2")
	var test_path := "test/fx-scan-slice-asm2.ogg"
	var stream_key := "%s|1" % test_path
	var dummy_wav := AudioStreamWAV.new()
	SoundBank._ready = true
	SoundBank._streams[stream_key] = dummy_wav
	var synth_loop := SoundBank.Loop.new()
	synth_loop.sound = SoundBank.SoundDef.single(test_path, 0.5)
	synth_loop.sound.reach = 1.0
	synth_loop.max_per_prototype = 3
	SoundBank._working["assembling-machine-2"] = synth_loop

	var fx_old = FxScript.new()
	fx_old.world = w
	root.add_child(fx_old)
	var fx_new = FxScript.new()
	fx_new.world = w
	root.add_child(fx_new)
	await process_frame

	# 1. Parity on cold scan (old single-frame vs sliced multi-frame)
	FxScript.scan_slice = false
	fx_old._scan(0.25)

	FxScript.scan_slice = true
	var slices := 0
	fx_new._scan_step(0.25)
	slices += 1
	while fx_new._sl_active and slices < 64:
		fx_new._scan_step(0.016)
		slices += 1
	_check(not fx_new._sl_active and slices >= 2,
		"fx-scan-slice: busy world sliced across multiple frames (%d slices)" % slices)
	_check(fx_new._states == fx_old._states and fx_old._states.size() > 50,
		"fx-scan-slice: _states parity (%d vs %d)" % [fx_new._states.size(), fx_old._states.size()])
	_check(fx_new._emitters.keys() == fx_old._emitters.keys(),
		"fx-scan-slice: _emitters parity")
	var keys_old: Dictionary = fx_old.sfx.active_loop_keys()
	var keys_new: Dictionary = fx_new.sfx.active_loop_keys()
	_check(keys_old.size() == 3 and keys_new == keys_old,
		"fx-scan-slice: top-K pre-cull selects identical active loops (%s vs %s)" % [keys_new.keys(), keys_old.keys()])

	# 2. KEEP_BONUS preservation: seed a currently-playing loop outside the nearest K and verify sliced scan preserves it
	var near_units: Array = w.working_near(Vector2.ZERO, 40.0)
	var far_unit := -1
	for u in near_units:
		var r = w.entities.get(u)
		if r == null:
			continue
		var d: float = (r.pos as Vector2).length()
		if d > 15.0 and d < 22.0 and not keys_old.has(u):
			far_unit = int(u)
			break
	if far_unit >= 0:
		# Place far_unit into voice 0 of both fx_old and fx_new as currently playing
		for fx_inst in [fx_old, fx_new]:
			var v0 = fx_inst.sfx._loops[0]
			v0.key = far_unit
			v0.path = test_path
			v0.wanted = true
			v0.volume = 0.5
		FxScript.scan_slice = false
		fx_old._scan(0.25)
		FxScript.scan_slice = true
		fx_new._scan_step(0.25)
		var s2 := 1
		while fx_new._sl_active and s2 < 64:
			fx_new._scan_step(0.016)
			s2 += 1
		_check(fx_new.sfx.active_loop_keys() == fx_old.sfx.active_loop_keys(),
			"fx-scan-slice: KEEP_BONUS hysteresis matches old (%s vs %s)" % [
				fx_new.sfx.active_loop_keys().keys(), fx_old.sfx.active_loop_keys().keys()])

	# 3. Entity vanishing mid-slice + reset() mid-slice safety
	FxScript.scan_slice = true
	fx_new._scan_step(0.25)
	_check(fx_new._sl_active, "fx-scan-slice: scan active after first slice")
	var gone_u: Variant = fx_new._sl_units[fx_new._sl_units.size() - 1]
	var saved_rec: Variant = w.entities.get(gone_u)
	w.entities.erase(gone_u)
	var s3 := 0
	while fx_new._sl_active and s3 < 64:
		fx_new._scan_step(0.016)
		s3 += 1
	_check(not fx_new._sl_active and not fx_new._states.has(gone_u),
		"fx-scan-slice: entity deleted mid-slice skipped cleanly")
	if saved_rec != null:
		w.entities[gone_u] = saved_rec

	fx_new._scan_step(0.25)
	_check(fx_new._sl_active, "fx-scan-slice: active before reset()")
	fx_new.reset()
	_check(not fx_new._sl_active and fx_new._sl_units.is_empty(),
		"fx-scan-slice: reset() clears mid-flight slice state")

	fx_old.burners.follow(null)
	fx_new.burners.follow(null)
	fx_old.queue_free()
	fx_new.queue_free()
	await process_frame
	SoundBank._streams.erase(stream_key)
	if had_asm:
		SoundBank._working["assembling-machine-2"] = old_asm
	else:
		SoundBank._working.erase("assembling-machine-2")
	SoundBank._ready = was_ready
	Sfx.loop_stagger = was_stagger
	FxScript.scan_slice = was_slice


## Regression: with MachinePlumes.enabled = true, sliced _scan_step() must skip non-thruster legacy CPU emitters
## while keeping thrusters, matching _scan().
func _fx_scan_slice_plumes_test(w) -> void:
	var was_slice: bool = FxScript.scan_slice
	var was_plumes: bool = MachinePlumes.enabled
	w.protos.add_entities([
		[6, "stone-furnace", "furnace", -1.0, -1.0, 1.0, 1.0, 150, 150, 150, 2, 2],
		[7, "thruster", "thruster", -1.5, -2.0, 1.5, 2.0, 150, 150, 200, 3, 4],
	])
	var u_furn := _next()
	var u_thru := _next()
	var c0 := Vector2i(0, 0)
	if not w._stated.has(c0):
		w._stated[c0] = {}
	w._add([u_furn, 6, 3 * 256 + 128, 3 * 256 + 128, 0])
	w._add([u_thru, 7, 6 * 256 + 128, 3 * 256 + 128, 0])
	w.working[u_furn] = 1
	w.working[u_thru] = 1
	w._stated[c0][u_furn] = true
	w._stated[c0][u_thru] = true

	var fx_old = FxScript.new()
	fx_old.world = w
	root.add_child(fx_old)
	var fx_new = FxScript.new()
	fx_new.world = w
	root.add_child(fx_new)
	await process_frame

	# With MachinePlumes.enabled = true: non-thruster emitter skipped, thruster kept (both _scan and _scan_step).
	MachinePlumes.enabled = true
	FxScript.scan_slice = false
	fx_old._scan(0.25)
	FxScript.scan_slice = true
	fx_new._scan_step(0.25)
	var slices := 1
	while fx_new._sl_active and slices < 64:
		fx_new._scan_step(0.016)
		slices += 1
	_check(not fx_new._sl_active, "fx-scan-slice plumes=on: sliced scan completed")
	_check(not fx_old._emitters.has(u_furn) and fx_old._emitters.has(u_thru),
		"fx-scan plumes=on: _scan() skips stone-furnace emitter and keeps thruster")
	_check(not fx_new._emitters.has(u_furn) and fx_new._emitters.has(u_thru),
		"fx-scan-slice plumes=on: _scan_step() skips stone-furnace emitter and keeps thruster")
	_check(fx_new._emitters.keys() == fx_old._emitters.keys(),
		"fx-scan-slice plumes=on: _emitters parity with _scan()")
	if fx_new._emitters.has(u_thru):
		_check(fx_new._emitters[u_thru].thrust_axis.is_equal_approx(Vector3.BACK),
			"fallback thruster sparks travel aft parallel to the deck")

	# With MachinePlumes.enabled = false: both legacy emitters spawned in both paths.
	MachinePlumes.enabled = false
	FxScript.scan_slice = false
	fx_old._scan(0.25)
	FxScript.scan_slice = true
	fx_new._scan_step(0.25)
	slices = 1
	while fx_new._sl_active and slices < 64:
		fx_new._scan_step(0.016)
		slices += 1
	_check(fx_new._emitters.has(u_furn) and fx_new._emitters.has(u_thru),
		"fx-scan-slice plumes=off: _scan_step() spawns both stone-furnace and thruster emitters")
	_check(fx_new._emitters.keys() == fx_old._emitters.keys(),
		"fx-scan-slice plumes=off: _emitters parity with _scan()")

	fx_old.burners.follow(null)
	fx_new.burners.follow(null)
	fx_old.queue_free()
	fx_new.queue_free()
	await process_frame
	w.entities.erase(u_furn)
	w.entities.erase(u_thru)
	w.working.erase(u_furn)
	w.working.erase(u_thru)
	w._stated[c0].erase(u_furn)
	w._stated[c0].erase(u_thru)
	MachinePlumes.enabled = was_plumes
	FxScript.scan_slice = was_slice


## (--sfx-loop-stagger=on|off) Starts <= 1 new loop voice per set_loops() call, Ogg starts at 0.0 (no seek),
## WAV keeps random offset, active voices update/stop immediately, off restores multi-start.
func _sfx_loop_stagger_test() -> void:
	var was_stagger: bool = Sfx.loop_stagger
	var ogg_path := "test/stagger-loop.ogg"
	var wav_path := "test/stagger-loop.wav"
	var ogg_key := "%s|1" % ogg_path
	var wav_key := "%s|1" % wav_path
	var ogg_stream := AudioStreamOggVorbis.load_from_buffer(SoundFixtures.bytes(SoundFixtures.LONG))
	_check(ogg_stream != null, "sfx-loop-stagger: loaded valid Ogg Vorbis test fixture")
	if ogg_stream != null:
		ogg_stream.loop = true
	var wav_stream := AudioStreamWAV.new()
	wav_stream.format = AudioStreamWAV.FORMAT_8_BITS
	wav_stream.mix_rate = 8000
	var pcm := PackedByteArray()
	pcm.resize(8000)  # 1.0 s WAV so random offset > 0.0 is possible
	wav_stream.data = pcm
	SoundBank._streams[ogg_key] = ogg_stream
	SoundBank._streams[wav_key] = wav_stream

	var sfx := Sfx.new()
	root.add_child(sfx)
	await process_frame
	sfx.set_listener(Vector2.ZERO, null, 30.0)

	var ogg_sources := [
		{"key": 101, "pos": Vector3(1, 1, 0), "path": ogg_path, "volume": 0.6, "reach": 1.0, "group": "asm", "per_group": 4},
		{"key": 102, "pos": Vector3(2, 1, 0), "path": ogg_path, "volume": 0.6, "reach": 1.0, "group": "asm", "per_group": 4},
		{"key": 103, "pos": Vector3(3, 1, 0), "path": ogg_path, "volume": 0.6, "reach": 1.0, "group": "asm", "per_group": 4},
	]
	Sfx.loop_stagger = true
	sfx.set_loops(ogg_sources)
	_check(sfx.active_loop_keys().size() == 1, "sfx-loop-stagger=on: call 1 starts 1 voice (%d)" % sfx.active_loop_keys().size())
	sfx.set_loops(ogg_sources)
	_check(sfx.active_loop_keys().size() == 2, "sfx-loop-stagger=on: call 2 starts 2nd voice (%d)" % sfx.active_loop_keys().size())
	sfx.set_loops(ogg_sources)
	_check(sfx.active_loop_keys().size() == 3, "sfx-loop-stagger=on: call 3 starts 3rd voice (%d)" % sfx.active_loop_keys().size())
	var all_zero := true
	for v in sfx._loops:
		if v.key != null and v.wanted:
			all_zero = all_zero and is_zero_approx(float(v.start_offset))
	_check(all_zero, "sfx-loop-stagger=on: AudioStreamOggVorbis voices start at offset 0.0")

	# Stopping unwanted voices and updating active voice position still happen immediately in 1 call
	var moved := [{"key": 101, "pos": Vector3(4, 1, 0), "path": ogg_path, "volume": 0.8, "reach": 1.0, "group": "asm", "per_group": 4}]
	sfx.set_loops(moved)
	_check(sfx.active_loop_keys().keys() == [101], "sfx-loop-stagger=on: unwanted voices stop immediately on 1 call")

	# AudioStreamWAV keeps random offset even when loop_stagger=on
	sfx.set_loops([])
	var saw_nonzero_wav := false
	for i in 8:
		sfx.set_loops([{"key": 200 + i, "pos": Vector3(1, 1, 0), "path": wav_path, "volume": 0.6, "reach": 1.0, "group": "w", "per_group": 8}])
		for v in sfx._loops:
			if v.key != null and v.wanted and float(v.start_offset) > 0.001:
				saw_nonzero_wav = true
	_check(saw_nonzero_wav, "sfx-loop-stagger=on: AudioStreamWAV keeps O(1) random start offset")

	# --sfx-loop-stagger=off restores starting all 3 voices in a single call
	sfx.stop_all()
	Sfx.loop_stagger = false
	sfx.set_loops(ogg_sources)
	_check(sfx.active_loop_keys().size() == 3, "sfx-loop-stagger=off: starts all 3 voices in 1 call (%d)" % sfx.active_loop_keys().size())

	sfx.queue_free()
	await process_frame
	SoundBank._streams.erase(ogg_key)
	SoundBank._streams.erase(wav_key)
	Sfx.loop_stagger = was_stagger
