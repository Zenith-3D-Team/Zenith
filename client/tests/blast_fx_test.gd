extends SceneTree
## Blasts (weapon_fx.gd, screen_flash.gd, sprite_fx_native.cpp): effects that wait for their picture, the game's scorch
## marks, bits thrown and landing, a bomb's wave, tints, and the fullscreen flash and its setting.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/blast_fx_test.gd

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const SpriteFx := preload("res://scripts/fx/sprite_fx.gd")
const WeaponFx := preload("res://scripts/fx/weapon_fx.gd")
const ScreenFlash := preload("res://scripts/fx/screen_flash.gd")
const TreeBurns := preload("res://scripts/world/tree_burns.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const Creatures := preload("res://scripts/world/creatures.gd")
const GroundFire := preload("res://scripts/fx/ground_fire.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const MoverLayer := preload("res://scripts/world/movers.gd")


class Puffs extends Node:
	var made := 0

	func emit_muzzle_smoke(_pos: Vector3, _dir: Vector3, _strength := 1.0, _count := 1) -> void:
		made += 1


class Shooters extends MoverLayer:
	func position_of(_unit: int) -> Variant:
		return Vector3.ZERO


var Fx: GDScript = null  # needs the autoloads, which come after this script
var _fails := 0


func _check(ok: bool, what: String) -> void:
	if not ok:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	Fx = load("res://scripts/fx/fx.gd")
	TestWatchdog.watch(self)
	_run.call_deferred()


func _run() -> void:
	WeaponFx.blast_old = false
	var sprites := SpriteFx.new()
	root.add_child(sprites)
	var fx := WeaponFx.new()
	fx.sprites = sprites
	root.add_child(fx)
	_late(fx)
	_marks(fx, sprites)
	_wave_kinds(fx)
	_landing()
	_throwing()
	_tails()
	_deaths(fx)
	_fires(fx)
	_prewarmed(fx)
	_tree_back(fx)
	_effects_off_lights(fx)
	_turret_off_lights()
	_late_ground(fx, sprites)
	_tree_looked_at_again()
	_late_cloud(fx, sprites)
	_budget()
	_wave()
	_tints()
	_flash()
	_gun_smoke()
	_paused(fx)
	print("blast_fx_test: %d failures" % _fails)
	print("FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)


func _late(fx: Node) -> void:
	var drawn: Array = []
	var draw := func(pool: String) -> void: drawn.append(pool)
	fx._pending["a"] = []
	fx._when_ready("a", draw, 2.0)
	fx._draw_late()
	_check(drawn.is_empty() and fx._late.size() == 1, "waits while its picture is made")
	fx._pending.erase("a")
	fx._pools["a"] = "a"
	fx._draw_late()
	_check(drawn == ["a"] and fx._late.is_empty(), "drawn once when it is ready")
	fx._pending["b"] = []
	fx._when_ready("b", draw, 0.001)
	OS.delay_msec(20)
	fx._pending.erase("b")
	fx._pools["b"] = "b"
	fx._draw_late()
	_check(drawn == ["a"], "too late: not drawn")


func _marks(fx: Node, sprites: Node) -> void:
	# The mark's picture made up, so no install is needed.
	var layer := [["none.png"], 32, 32, 1, 1, 1.0, 1.0, [0, 0], 0, null, [0, 0], 0]
	fx.data["sc"] = {"small-scorchmark": {"a": [[layer]], "life": 36000}}
	fx._scorch_cache.clear()
	var key: String = WeaponFx._pool_key(layer, false, true)
	var image := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	sprites.add_pool(key, ImageTexture.create_from_image(image), Vector2.ONE, 1, 1.0, false, false, true, 8)
	fx._pools[key] = key
	var cards := func() -> int:
		sprites._nat.step_pool(sprites._pools[key].id, 0.001, RID(), false, true)
		return sprites._nat.pool_count(sprites._pools[key].id)
	var send := func(m: Array, more := {}) -> void:
		var msg := {"t": "gf", "l": [], "m": m, "mn": ["small-scorchmark"]}
		msg.merge(more)
		fx._on_ground(msg)
	# A grenade in the water, no mark anywhere near: the game makes none, and the bridge says so with the empty list it
	# sends then (shots.lua HIT_TICKS; tools/mod_tests/bridge_world/90_blast_marks.py has the very message).
	fx._impact([["small-scorchmark", 0]], Vector2(20, 20))
	_check(cards.call() == 1, "a projectile's end leaves a mark at once")
	fx._on_ground({"t": "gf", "l": [], "m": {}, "mn": {}, "ma": [0, 0, 12288]})
	_check(cards.call() == 1, "one put down this moment isn't taken back: the bridge may not have looked yet")
	fx._own_marks[0][3] = fx._clock - 1.5
	fx._on_ground({"t": "gf", "l": [], "m": {}, "mn": {}, "ma": [0, 0, 12288]})
	_check(cards.call() == 0 and fx._own_marks.is_empty(), "the game has none there: taken back")
	# The first grenade: its mark as it lands, then the bridge's word of the very same.
	fx._impact([["small-scorchmark", 0]], Vector2(1.2, 2.1))
	_check(cards.call() == 1 and fx._own_marks.size() == 1, "a mark is put down as the projectile ends")
	send.call([256, 512, 1])
	_check(cards.call() == 1 and fx._marks.size() == 1 and fx._own_marks.is_empty(), "and taken for the game's when the bridge tells of it, not drawn twice")
	fx._impact([["small-scorchmark", 0]], Vector2(1.2, 2.1))
	_check(cards.call() == 1, "nor when the end comes after the bridge's word")
	var card = fx._marks.values()[0][0]
	_check(card != null and is_equal_approx(card.life, 600.0), "it lies 10 minutes")
	send.call([])
	_check(fx._marks.size() == 1, "a list of what is new takes none away")
	send.call([], {"ma": [100000, 100000, 512]})
	_check(fx._marks.size() == 1, "nor a whole one of a square elsewhere")
	# Its card gone early (the game was paused, or the pool was full) while the game still has the mark.
	card.age = 601.0
	cards.call()
	send.call([256, 512, 1], {"ma": [0, 0, 12288]})
	_check(cards.call() == 1 and fx._marks.values()[0][0] != card, "a mark the game still lists comes back")
	# One the game never had, with a real one near (then the whole list says it).
	fx._impact([["small-scorchmark", 0]], Vector2(20, 20))
	fx._own_marks[0][3] = -10.0
	send.call([256, 512, 1], {"ma": [0, 0, 12288]})
	_check(cards.call() == 1 and fx._own_marks.is_empty(), "one put down here that the game doesn't have goes")
	send.call([], {"ma": [0, 0, 12288]})
	_check(fx._marks.is_empty() and fx._mark_cells.is_empty() and cards.call() == 0, "gone from the square looked at: taken away")
	# A long siege: over 300 near, so no whole list. This pool holds 8, so the older ones' cards make way.
	for i in 340:
		send.call([(i % 40) * 1024, i / 40 * 1024, 1])
	cards.call()
	_check(fx._marks.size() <= WeaponFx.SCORCH_CARDS + 1, "marks whose card is gone are forgotten: %d kept" % fx._marks.size())
	_check(fx._mark_near("small-scorchmark", Vector2(39 * 4, 7 * 4)) == fx._marks.has("small-scorchmark %d %d" % [39 * 1024, 7 * 1024]),
		"and what is kept is found by its place")
	fx._impact([["small-scorchmark", 0]], Vector2(-50, -50))
	fx._own_marks[0][3] = fx._clock - 6.0
	for i in WeaponFx.SCORCH_CARDS + 1:
		send.call([-1024 * i, -90000, 1])
	_check(fx._own_marks.is_empty(), "one of our own the bridge never tells of goes there too")


func _landing() -> void:
	var nat: RefCounted = ClassDB.instantiate("SpriteFxNative")
	_check(nat.has_method("pool_lands"), "the library has pool_lands (rebuild it)")
	if not nat.has_method("pool_lands"):
		return
	var pool: int = nat.add_pool(4, 1.0, 24, true, false, 0.0, 0.0)
	nat.call("pool_lands", pool, 12, -1.0)
	var h: int = nat.emit(pool, Vector3(0, 0.5, 0), 1.0, 10.0, Color.WHITE, 13.0, true)
	nat.set_v3(pool, h, 1, Vector3(1.0, 0.0, 0.0))
	nat.set_f(pool, h, 8, -14.4)
	for i in 120:
		nat.step_pool(pool, 1.0 / 60.0, RID(), false, true)
		var now := float(nat.pool_buffer(pool)[16])
		_check(now >= 12.0 and now < 24.0, "keeps to its own variation's frames")
	var at: Vector3 = nat.get_v3(pool, h, 0, Vector3.ZERO)
	var frame := float(nat.pool_buffer(pool)[16])
	nat.step_pool(pool, 0.5, RID(), false, true)
	_check(is_equal_approx(at.y, 0.03) and nat.get_v3(pool, h, 0, Vector3.ZERO) == at, "comes down on the ground and stays")
	_check(is_equal_approx(float(nat.pool_buffer(pool)[16]), frame), "and stops turning")


func _row(pool: int, count: float) -> PackedFloat32Array:
	var row := PackedFloat32Array([pool, 1, count, 0, 1, 0.5, 5.0, 1, 1, 1, 1, -14.4, 0, 0.5, 0, 1.0, 0, 2.0, 0, 30, 0, 0, -1, -1, 1, 1, 0])
	row.resize(WeaponFx.BIT_ROW)
	return row


func _throwing() -> void:
	var nat: RefCounted = ClassDB.instantiate("SpriteFxNative")
	if not nat.has_method("throw_bits"):
		_check(false, "the library has throw_bits (rebuild it)")
		return
	var small: int = nat.add_pool(20, 1.0, 24, true, false, 0.0, 0.0)
	var large: int = nat.add_pool(400, 1.0, 24, true, false, 0.0, 0.0)
	for p: int in [small, large]:
		nat.pool_lands(p, 12, -1.0)
	var ids := PackedInt32Array([small, large])
	nat.begin_frame(1000)
	_check(nat.throw_bits(ids, _row(1, 30), Vector3.ZERO, 1.0) == 30 and nat.pool_count(large) == 30, "one call throws a row's whole count")
	_check(nat.throw_bits(ids, _row(0, 15), Vector3.ZERO, 1.0) == 15 and nat.throw_bits(ids, _row(0, 15), Vector3.ZERO, 1.0) == 5
		and nat.throw_bits(ids, _row(0, 15), Vector3.ZERO, 1.0) == 0, "no pool gets more in a frame than it holds")
	nat.begin_frame(40)
	_check(nat.throw_bits(ids, _row(1, 30), Vector3.ZERO, 1.0) == 30 and nat.throw_bits(ids, _row(1, 30), Vector3.ZERO, 1.0) == 10
		and nat.throw_bits(ids, _row(1, 30), Vector3.ZERO, 1.0) == 0, "nor all together more than the frame's share")
	nat.begin_frame(1000)
	_check(nat.throw_bits(ids, _row(1, 40), Vector3.ZERO, 0.5) == 20, "half of them far off")
	# 300 dead biters in one frame, 27 pieces each: all calls together, as measured here.
	nat.begin_frame(2000)
	var t0 := Time.get_ticks_usec()
	var made := 0
	for i in 300:
		made += int(nat.throw_bits(ids, _row(1, 27), Vector3.ZERO, 1.0))
	var usec := Time.get_ticks_usec() - t0
	print("blast_fx_test: 300 deaths in one frame, %d pieces, %d us" % [made, usec])
	_check(made <= 400 and usec < 4000, "300 deaths in one frame stay cheap: %d pieces, %d us" % [made, usec])
	_check(nat.throw_bits(PackedInt32Array([99]), _row(0, 5), Vector3.ZERO, 1.0) == 0, "an unknown pool is left alone")


## The streak behind a drop: from where it is back along its flight, gone soon after it lies.
func _tails() -> void:
	var nat: RefCounted = ClassDB.instantiate("SpriteFxNative")
	if not nat.has_method("draw_tails"):
		_check(false, "the library has draw_tails (rebuild it)")
		return
	var pool: int = nat.add_pool(100, 1.0, 12, true, false, 0.0, 0.0)
	nat.pool_lands(pool, 12, -1.0)
	nat.begin_frame(1000)
	# One drop from the middle, 0.5 high, rising at 1 tile a second, 12 ticks of streak 3 pixels wide.
	var tail := PackedFloat32Array([12, 0, 3.0 / 32.0, 0.5, 0.1, 0.4, 1.0])
	_check(nat.throw_bits(PackedInt32Array([pool]), _row(0, 1), Vector3.ZERO, 1.0, tail) == 1, "a drop with a streak is thrown")
	nat.step_pool(pool, 0.0, RID(), false, true)
	var start := _drop_at(nat, pool)
	_check(nat.draw_tails(RID(), 64) == 0, "none before it has moved")
	for i in 6:
		nat.step_pool(pool, 1.0 / 60.0, RID(), false, true)
	var n: int = nat.draw_tails(RID(), 64)
	var ends := _tail_ends(nat, n)
	_check(n == 2 and ends[0].distance_to(_drop_at(nat, pool)) < 0.001, "after 6 ticks half of its four pieces, from the drop on: %d" % n)
	_check(ends[1].distance_to(start) < 0.05, "back to where it was thrown: %s, %s" % [ends[1], start])
	for i in 10:
		nat.step_pool(pool, 1.0 / 60.0, RID(), false, true)
	n = nat.draw_tails(RID(), 64)
	var buf: PackedFloat32Array = nat.tail_buffer()
	_check(n == 4 and is_equal_approx(buf[17], 1.0) and absf(buf[3 * 20 + 16]) < 0.001, "then all of it, full at the drop and nothing at its end")
	_check(is_equal_approx(buf[5], 3.0 / 32.0) and is_equal_approx(buf[12], 0.5), "as wide and of the colour asked for")
	_check(nat.draw_tails(RID(), 3) == 3, "never more than there is room for")
	nat.step_pool(pool, 0.0, RID(), true, true)
	_check(nat.draw_tails(RID(), 64) == 4, "a held moment keeps it")
	for i in 60:
		nat.step_pool(pool, 1.0 / 60.0, RID(), false, true)
	_check(is_equal_approx(_drop_at(nat, pool).y, 0.03) and nat.draw_tails(RID(), 64) == 0, "it lies: no streak left")
	_check(nat.throw_bits(PackedInt32Array([pool]), _row(0, 1), Vector3.ZERO, 1.0) == 1, "the old call still throws")
	for i in 6:
		nat.step_pool(pool, 1.0 / 60.0, RID(), false, true)
	_check(nat.draw_tails(RID(), 64) == 0, "without streaks")
	# The colour of a picture, whatever is in what can't be seen of it.
	var image := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	image.fill(Color(0, 1, 0, 0))
	image.fill_rect(Rect2i(2, 2, 4, 4), Color(0.4, 0.0, 0.2, 1.0))
	var mean: Color = WeaponFx._mean_of(image, Rect2i(0, 0, 8, 8))
	_check(absf(mean.r - 0.4) < 0.01 and mean.g < 0.01 and is_equal_approx(mean.a, 1.0), "its visible points' average: %s" % mean)
	var row: Array = ["blood", 1, 0, 1, [], [0, 0, 0, 0], 0, 0, 0, 0, 0, 0, 1, 0, 0, null]
	_check(WeaponFx._tail_row(row, mean, Color.WHITE)[0] == 0.0, "a row without a streak")
	var with := WeaponFx._tail_row(row + [12, 25, 3], mean, Color.WHITE)
	_check(with.size() == WeaponFx.TAIL_ROW and with[1] == 25.0 and is_equal_approx(with[2], 3.0 / 32.0), "and one with")


## One blood to a death: Zenith's stays out where an add-on drew its own.
func _deaths(weapons: Node) -> void:
	var creatures := Creatures.new()
	var tell := func(unit: int, says: Dictionary) -> bool:
		var info := {"unit": unit, "handled": false}
		info.merge(says, true)
		return creatures._taken_by_addon(info, "small-biter", Vector3.ZERO)
	_check(tell.call(1, {"handled": true}) and creatures.bled(1) and not creatures.bled(1), "it draws the body: the blood is its own too, asked once")
	_check(not tell.call(2, {}) and not creatures.bled(2), "it lets the death pass: the blood is Zenith's")
	_check(tell.call(3, {"handled": true, "blood": false}) and not creatures.bled(3), "the body alone")
	_check(not tell.call(4, {"blood": true}) and creatures.bled(4), "the blood alone")
	var fx : Node3D = Fx.new()
	var own: Node = fx.weapons
	fx.weapons = weapons
	weapons.data["dying"] = {"made-up-biter": "made-up-biter-die"}
	weapons.data["ex"]["made-up-biter-die"] = {}
	weapons.data["bits"]["made-up-biter-die"] = {"ex": [["made-up-blood", 1, 0, 1, [], [0, 0, 0, 0], 0, 0, 0, 0, 0, 0, 1, 0, 0, null]]}
	tell.call(5, {"handled": true})
	tell.call(6, {})
	weapons.played.clear()
	fx._falling = [[5, "made-up-biter", Vector3.ZERO, false], [6, "made-up-biter", Vector3(5, 0, 0), false]]
	fx._falling_now(creatures.bled)
	_check(int(weapons.played.get("bits made-up-biter-die", 0)) == 1, "of two dead one bleeds here: %s" % weapons.played)
	_check(fx._falling.is_empty() and not weapons.bloodless, "each once, and the next explosion throws its pieces again")
	fx.weapons = own
	for made: Object in [fx, creatures]:
		made.free()


## Fires on the ground: their flames end by the prototype's times, though the game lists them on.
func _fires(fx: Node) -> void:
	var life: Array = fx.data["fi"]["fire-flame"].get("life", [])
	_check(life == [120.0, 150.0, 4.0, 1800.0, 10.0], "the prototype's times: %s" % [life])
	_check(is_equal_approx(GroundFire.starts(life, true, false), 140.0 / 60.0) and is_equal_approx(GroundFire.starts(life, false, false), 320.0 / 60.0)
		and is_equal_approx(GroundFire.starts(life, true, true), 30.0), "a new one of a stream, one of many flames, one come upon")
	_check(is_equal_approx(GroundFire.fed(life, 1.0, 0.1), 1.0 + 1.5 * 2.5) and is_equal_approx(GroundFire.fed(life, 1.0, 10.0), 30.0)
		and is_equal_approx(GroundFire.fed(life, -5.0, 0.1), 3.75), "fuel lengthens it, half a minute at most, and lights it again")
	_check(GroundFire.starts([], true, false) == INF, "without the times it burns while it is listed")
	# In the world: one sprayed for a second, one left alone.
	fx.reset()
	fx._on_ground({"l": []})
	var st: Variant = WeaponFx.Stream.new()
	st.name = "flamethrower-fire-stream"
	st.to = Vector3(10, 0, 0)
	fx._streams[1] = st
	var list := {"l": [7, "fire-flame", 10 * 256, 256, -1, 8, "fire-flame", 40 * 256, 0, -1]}
	fx._ground[99] = WeaponFx.Ground.new()  # (else both count as come upon: the first list)
	fx._on_ground(list)
	var pass_time := func(seconds: float) -> void:
		for i in roundi(seconds * 60.0):
			fx._clock += 1.0 / 60.0
			fx._update_ground(1.0 / 60.0)
	pass_time.call(1.0)
	st.alive = false
	var fed: Variant = fx._ground[7]
	var alone: Variant = fx._ground[8]
	_check(fed.out - fx._clock > 29.0 and alone.out - fx._clock < 4.5, "the sprayed one burns on: %.1f s, the other %.1f s" % [fed.out - fx._clock, alone.out - fx._clock])
	pass_time.call(5.0)
	fx._on_ground(list)
	_check(GroundFire.strength(alone.out - fx._clock, alone.fade_out) == 0.0 and GroundFire.strength(fed.out - fx._clock, fed.fade_out) == 1.0
		and fx._ground.has(8), "six seconds on the other has no flames, though it is still on the list")
	for g: Variant in [alone, fed]:
		for entry: Array in g.cards:
			_check((entry[0].color.a == 0.0) == (g == alone), "and is drawn so")
	fx.reset()


## A fight's prewarm makes the pictures a puddle then asks for (acid lies flat: another pool).
func _prewarmed(fx: Node) -> void:
	var layer := [["none.png"], 32, 32, 1, 1, 1.0, 1.0, [0, 0], 0, null, [0, 0], 0]
	var had: Variant = fx.data["fi"]
	for name: String in ["acid-splash-fire-spitter-small", "fire-flame"]:
		fx.data["fi"] = {name: {"a": [[layer]]}}
		fx._pools.clear()
		fx._pending.clear()
		fx.prewarm([name])
		var made: Array = fx._pools.keys() + fx._pending.keys()
		var key: String = WeaponFx._pool_key(layer, true, name.begins_with("acid"))
		_check(made == [key], "prewarmed %s as it is drawn: %s, not %s" % [name, made, key])
	fx.data["fi"] = had
	fx._pools.clear()
	fx._pending.clear()


## A tree fire that left the list for a moment (`gf` holds 300, within 48 tiles) burns on when it is back.
func _tree_back(fx: Node) -> void:
	fx.reset()
	var list := {"l": [5, "fire-flame-on-tree", 2560, 2560, -1]}
	fx._on_ground(list)
	var g: Variant = fx._ground[5]
	TreeBurns.now += 1.0
	fx._on_ground({"l": []})
	TreeBurns.now += 0.5
	fx._update_ground(0.5)
	fx._on_ground(list)
	TreeBurns.now += 3.0
	_check(is_equal_approx(TreeBurns.flames(g.burn), 1.0), "back on the list, the tree burns on: flames %.2f" % TreeBurns.flames(g.burn))
	fx.reset()
	TreeBurns.reset()


## Effects off: what flashes and burns isn't drawn, and throws no light either.
func _effects_off_lights(fx: Node) -> void:
	var had: bool = FxSettings.effects_enabled
	var CombatLights: GDScript = load("res://scripts/fx/combat_lights.gd")
	var was_old: bool = CombatLights.old
	for old: bool in [false, true]:
		CombatLights.old = old
		for on: bool in [true, false]:
			FxSettings.effects_enabled = on
			fx.reset()
			fx._flashes.append([Vector3.ZERO, Color.WHITE, 4.0, 8.0, 0.0, 1.0, false, 0])
			fx._update_lights(0.01)
			var lit: int = fx._lights.filter(func(l: OmniLight3D) -> bool: return l.visible).size()
			_check(lit == (1 if on else 0), "a flash with effects %s (old lights %s) lights %d" % ["on" if on else "off", old, lit])
	CombatLights.old = was_old
	FxSettings.effects_enabled = had
	fx.reset()


## Effects off: a turret's shot and its stream's landing light nothing either.
func _turret_off_lights() -> void:
	var had: bool = FxSettings.effects_enabled
	var turrets: Node3D = load("res://scripts/world/turrets.gd").new()
	root.add_child(turrets)
	for on: bool in [false, true]:
		FxSettings.effects_enabled = on
		var st: Variant = turrets._state(10 if on else 11)
		turrets._flash(st, Color.WHITE, 2.0)
		turrets._light_landing(st)
		_check((st.light_energy > 0.0) == on and st.flame_active == on,
			"turret lights with effects %s: flash %.2f, landing %s" % ["on" if on else "off", st.light_energy, st.flame_active])
	FxSettings.effects_enabled = had
	turrets.free()


## A puddle that appears before its picture is made shows as soon as it is there.
func _late_ground(fx: Node, sprites: Node) -> void:
	fx.reset()
	var layer := [["late.png"], 32, 32, 1, 1, 1.0, 1.0, [0, 0], 0, null, [0, 0], 0]
	var had: Variant = fx.data["fi"]
	fx.data["fi"] = {"acid-splash-fire-late": {"a": [[layer]]}}
	var key: String = WeaponFx._pool_key(layer, true, true)
	fx._pending[key] = []  # being made
	fx._on_ground({"l": [3, "acid-splash-fire-late", 256, 256, -1]})
	var g: Variant = fx._ground[3]
	fx._update_ground(0.1)
	_check(g.cards.is_empty(), "nothing to show while its picture is made")
	fx._pending.erase(key)
	var image := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	sprites.add_pool(key, ImageTexture.create_from_image(image), Vector2.ONE, 1, 1.0, false, true, true, 8)
	fx._pools[key] = key
	for i in 3:
		fx._clock += 0.1
		fx._update_ground(0.1)
	_check(g.cards.size() == 1 and g.cards[0][0].color.a > 0.0, "shown once it is made: %d cards" % g.cards.size())
	fx.data["fi"] = had
	fx._pools.erase(key)
	fx.reset()


class LookedRec:
	var key := 1
	var fixed := Vector2i.ZERO
	var pos := Vector3.ZERO
	var extra := {"tv": 0}


class LookedWorld:
	extends Node
	var entities := {1: LookedRec.new()}


## A tree a look has let go while its fire was off the list loses its leaves on when the fire is back.
func _tree_looked_at_again() -> void:
	TreeBurns.reset()
	var had: bool = TreeBurns.looks
	TreeBurns.looks = true
	var world := LookedWorld.new()
	var b: Variant = TreeBurns.lit(Vector2i(2560, 2560), false)
	b.tree = 1
	TreeBurns.now += 1.0
	TreeBurns.gone(b)
	TreeBurns._look_at_young(world)
	TreeBurns.lit(Vector2i(2560, 2560), false)
	TreeBurns.lit(Vector2i(2560, 2560), false)
	_check(TreeBurns._young.count(b) == 1, "back on the list, its tree is looked at again, once: %d" % TreeBurns._young.count(b))
	TreeBurns.looks = had
	TreeBurns.reset()
	world.free()


## A cloud that appears before its picture is made shows as soon as it is there.
func _late_cloud(fx: Node, sprites: Node) -> void:
	fx.reset()
	var layer := [["cloud.png"], 32, 32, 1, 1, 1.0, 1.0, [0, 0], 0, null, [0, 0], 0]
	var had: Variant = fx.data.get("sw", {})
	fx.data["sw"] = {"late-cloud": {"a": [[layer]], "n": 3}}
	var key: String = WeaponFx._pool_key(layer, true, false)
	fx._pending[key] = []  # being made
	fx._on_ground({"l": [4, "late-cloud", 256, 256, -1]})
	var g: Variant = fx._ground[4]
	_check(g.cards.is_empty(), "nothing to show while its picture is made")
	fx._pending.erase(key)
	var image := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	sprites.add_pool(key, ImageTexture.create_from_image(image), Vector2.ONE, 1, 1.0, false, true, false, 32)
	fx._pools[key] = key
	for i in 3:
		fx._clock += 0.2
		fx._update_ground(0.2)
	_check(g.cards.size() == 3 and g.cards[0][0].color.a > 0.0, "shown once it is made: %d cards" % g.cards.size())
	fx.data["sw"] = had
	fx._pools.erase(key)
	fx.reset()


## Effects switched off while standing ones still have chunks to lay out: they no longer hold back time for them.
func _budget() -> void:
	var fx : Node3D = Fx.new()
	var had: bool = FxSettings.effects_enabled
	FrameBudget.effects(&"standing", 5)
	_check(FrameBudget._fx_waiting.has(&"standing"), "standing effects wait for their turn")
	FxSettings.effects_enabled = false
	fx._draw_effects(0.0)
	_check(not FrameBudget._fx_waiting.has(&"standing"), "effects off: nothing of theirs waits any more")
	FxSettings.effects_enabled = had
	fx.free()


## Where the pool's first card is drawn.
func _drop_at(nat: RefCounted, pool: int) -> Vector3:
	var buf: PackedFloat32Array = nat.pool_buffer(pool)
	return Vector3(buf[3], buf[7], buf[11])


## The newer end of the first piece and the older one of the last.
func _tail_ends(nat: RefCounted, n: int) -> Array[Vector3]:
	var buf: PackedFloat32Array = nat.tail_buffer()
	var o := (n - 1) * 20
	return [Vector3(buf[3] + buf[0] * 0.5, buf[7] + buf[4] * 0.5, buf[11] + buf[8] * 0.5),
		Vector3(buf[o + 3] - buf[o] * 0.5, buf[o + 7] - buf[o + 4] * 0.5, buf[o + 11] - buf[o + 8] * 0.5)]


## What the bomb's wave is made of, by the real data: each kind in pools of its own.
func _wave_kinds(fx: Node) -> void:
	var keys := {}
	var kinds := 0
	for row: Array in fx.data.get("wv", {}).get("nuke-explosion", []):
		kinds += 1
		var pools: Array = fx._wave_pools(row)
		_check(not pools.is_empty(), "%s has a picture" % str(row[0]))
		for p: Array in pools:
			_check(not keys.has(p[1]), "%s shares no pool with %s" % [str(row[0]), str(keys.get(p[1], ""))])
			keys[p[1]] = row[0]
	_check(kinds == 4 and keys.size() == 5, "four kinds of puff in five pictures: %d, %d" % [kinds, keys.size()])
	_check(WeaponFx._smoke_extra(0.2) != WeaponFx._smoke_extra(0.9), "nor do smokes that fade differently")
	fx._warm_hits("atomic-bomb-wave-spawns-cluster-nuke-explosion")
	var plain: String = WeaponFx._pool_key(fx.data["ex"]["cluster-nuke-explosion"]["v"][0][0], false, false)
	_check(not fx._pools.has(plain) and not fx._pending.has(plain), "and the wave's pictures aren't loaded a second time as plain explosions")
	# The crashed spaceship dies in the bomb's explosion, without the bomb's wave and flash.
	var flash := ScreenFlash.new()
	fx.flash = flash
	fx.explode("nuke-explosion", Vector3.ZERO, Vector3.ZERO, true)
	_check(fx._waves.is_empty() and flash._playing.is_empty(), "the explosion alone: no wave, no flash")
	fx.explode("nuke-explosion", Vector3.ZERO)
	_check(fx._waves.size() == 1 and flash._playing.size() == 1, "the bomb's: both")
	fx.flash = null
	flash.free()


func _wave() -> void:
	var nat: RefCounted = ClassDB.instantiate("SpriteFxNative")
	if not nat.has_method("send_wave"):
		_check(false, "the library has send_wave (rebuild it)")
		return
	var pool: int = nat.add_pool(1000, 1.0, 32, true, false, 0.0, 0.0)
	nat.pool_wave(pool, PackedFloat32Array([0.1, 10.0 / 60.0, 0.3, 40.0 / 60.0, 0.5, 0.0, 0.5, 30.0]), Color.WHITE, true)
	nat.set_view(Vector3.RIGHT, Vector3(0, 0, -1), Vector3.UP)  # from straight above
	# The bomb's shockwave: 1000 to a disc of 8 tiles at 0.325 a tick, going on to 19.33.
	var row := PackedFloat32Array([1000, 8, 0.325, 0.075, 0, 19.333, 2, 1, 0, 0, 64, 0.2, 1.4])
	_check(nat.send_wave(PackedInt32Array([pool]), row, PackedFloat32Array([6.2]), Vector3(100, 0, 50)) == 1000, "as many puffs as the data makes")
	_check(nat.count() == 1000 and nat.step_pool(pool, 1.0 / 60.0, RID(), false, true) < 20, "none is there before its projectile arrives")
	for i in 47:
		nat.step_pool(pool, 1.0 / 60.0, RID(), false, true)
	var n: int = nat.step_pool(pool, 1.0 / 60.0, RID(), false, true)
	var buf: PackedFloat32Array = nat.pool_buffer(pool)
	var least := INF
	var most := 0.0
	var quarters := [0, 0, 0, 0]
	var turned := true
	for i in n:
		var off := Vector2(buf[i * 20 + 3] - 100.0, buf[i * 20 + 11] - 50.0)
		least = minf(least, off.length())
		most = maxf(most, off.length())
		quarters[int(fposmod(off.angle(), TAU) / (TAU / 4.0)) % 4] += 1
		# Its lower side, turned by the spin (seen from above: up is north), points outward.
		var spin := buf[i * 20 + 18]
		turned = turned and Vector2(sin(spin), cos(spin)).dot(off.normalized()) > 0.99
	_check(n == 1000 and least > 13.0 and most < 18.5, "after 49 ticks one ring, 14 to 18 tiles out: %d from %.1f to %.1f" % [n, least, most])
	_check(quarters.min() > 180, "all the way round: %s" % [quarters])
	_check(turned, "each with its lower side outward")
	for i in 120:
		nat.step_pool(pool, 1.0 / 60.0, RID(), false, true)
	_check(nat.count() == 0, "and gone two seconds later")


func _tints() -> void:
	var c: Color = WeaponFx.straight([0.627, 0.478, 0.345, 0.5])
	_check(is_equal_approx(c.r * c.a, 0.627) and is_equal_approx(c.b * c.a, 0.345) and is_equal_approx(c.a, 0.5),
		"a tint of the prototypes adds its own colour, not that times its alpha again")
	WeaponFx.blast_old = true
	_check(is_equal_approx(WeaponFx.straight([0.6, 0.4, 0.2, 0.5]).r, 0.6), "--blast-fx=old: as before")
	WeaponFx.blast_old = false


## While the Esc menu pauses the game (moment_hold.gd): fires, trees on fire and a flash stand still.
## Gun smoke: Factorio's own at every shot; Zenith's extra puff only where a gun's shots are far enough apart.
func _gun_smoke() -> void:
	var fx := WeaponFx.new()
	var puffs := Puffs.new()
	var shooters := Shooters.new()
	var sprites := SpriteFx.new()
	root.add_child(sprites)
	fx.sprites = sprites
	root.add_child(fx)
	fx.plumes = puffs
	fx.movers = shooters
	var burst := func(gun: String, ammo: String, unit: int, apart: float) -> int:
		puffs.made = 0
		for i in 10:
			fx._clock += apart
			fx._on_shot({"t": "shot", "u": unit, "x": 2560, "y": 0, "g": gun, "a": ammo})
		return puffs.made
	var before := int(fx.played.get("explosion-gunshot", 0))
	_check(burst.call("submachine-gun", "firearm-magazine", 1, 0.1) == 0, "the submachine gun: no puff beside Factorio's smoke (%d)" % puffs.made)
	_check(int(fx.played.get("explosion-gunshot", 0)) == before + 10, "Factorio's own at each of its shots")
	_check(burst.call("vehicle-machine-gun", "firearm-magazine", 2, 0.07) == 0, "nor a car's machine gun (%d)" % puffs.made)
	_check(burst.call("pistol", "firearm-magazine", 3, 0.25) == 10, "the pistol keeps it (%d)" % puffs.made)
	_check(burst.call("shotgun", "shotgun-shell", 4, 0.67) == 10, "and the shotgun (%d)" % puffs.made)
	_check(burst.call("pistol", "firearm-magazine", 5, 0.12) == 1, "a pistol researched as fast as that: only at the first shot (%d)" % puffs.made)
	WeaponFx.blast_old = true
	_check(burst.call("submachine-gun", "firearm-magazine", 6, 0.1) == 10, "--blast-fx=old: at every shot (%d)" % puffs.made)
	WeaponFx.blast_old = false
	# Factorio's: one smoke-fast a shot, 50 pixels at 32 a tile, for 60 ticks.
	var sm: Array = fx.data["ex"]["explosion-gunshot"]["sm"]
	var own: Array = fx._smoke_cache.get("smoke-fast", [[]])[0]
	_check(sm == ["smoke-fast", 1.0] and own.size() > 4 and is_equal_approx(own[2], 50.0 / 32.0) and is_equal_approx(own[3], own[2])
		and is_equal_approx(own[4], 1.0), "Factorio's smoke at its own size and for as long (%s, %s)" % [sm, own.slice(2, 5)])
	fx.free()
	sprites.free()
	shooters.free()
	puffs.free()


func _paused(fx: WeaponFx) -> void:
	var world := Node.new()
	fx.world = world
	var flash := ScreenFlash.new()
	root.add_child(flash)
	flash.play([6.0, 60, 5, 60, 0, 200, 800], 0.0)
	MomentHold.on = true
	var was := [fx._clock, TreeBurns.now]
	fx._process(0.25)
	flash._process(0.25)
	_check([fx._clock, TreeBurns.now] == was, "paused: the effects' clock and the burning trees' stand: %s" % [[fx._clock, TreeBurns.now]])
	_check(is_zero_approx(flash._playing[0][4]), "paused: a flash doesn't fade: %.2f" % flash._playing[0][4])
	MomentHold.on = false
	fx._process(0.25)
	flash._process(0.25)
	_check(fx._clock > was[0] and TreeBurns.now > was[1] and is_equal_approx(flash._playing[0][4], 0.25), "and go on after it")
	fx.world = null
	TreeBurns.reset()
	flash.free()
	world.free()


func _flash() -> void:
	var cam := [6.0, 60, 5, 60, 0, 200, 800]
	_check(is_zero_approx(ScreenFlash.level(-0.1, 1.0, 0.1, 1.0)) and is_equal_approx(ScreenFlash.level(0.1, 1.0, 0.1, 1.0), 1.0)
		and is_zero_approx(ScreenFlash.level(1.0, 1.0, 0.1, 1.0)), "rises, falls and ends after its second")
	var flash := ScreenFlash.new()
	ScreenFlash.on = true
	flash.play(cam, 900.0)
	_check(flash._playing.is_empty(), "none beyond 800 tiles")
	flash.play(cam, 500.0)
	_check(is_equal_approx(flash._playing[0][0], 3.0), "half at 500")
	flash.play(cam, 150.0)
	flash.play(cam, 150.0)  # near by: from the picture's own data and from the bridge
	var most := 0.0
	for i in 70:
		most = maxf(most, flash.step(1.0 / 60.0))
	_check(most > 5.5 and most <= 6.0 and flash._playing.is_empty(), "in full up to 200, heard of twice no brighter, and over: %.2f" % most)
	# By night (screen_flash.gd): a bolt's 0.75 is light in the scene and nothing on the picture, a bomb's 6 both.
	_check(is_equal_approx(ScreenFlash.night_back(0.75, 1.0), 0.75) and is_zero_approx(ScreenFlash.over(0.75, 1.0)), "a bolt at midnight: three quarters of the day, no brighter picture")
	_check(is_zero_approx(ScreenFlash.night_back(0.75, 0.0)) and is_equal_approx(ScreenFlash.over(0.75, 0.0), 0.75), "at noon: the picture alone")
	_check(is_equal_approx(ScreenFlash.night_back(6.0, 1.0), 1.0) and is_equal_approx(ScreenFlash.over(6.0, 1.0), 5.0), "a bomb at midnight: all of the day and the rest on top")
	ScreenFlash.on = false
	flash.play(cam, 0.0)
	_check(flash._playing.is_empty(), "the setting turns it off")
	ScreenFlash.on = true
	flash.free()
