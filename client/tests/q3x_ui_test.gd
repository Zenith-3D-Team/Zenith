extends SceneTree
## Headless checks for the Q3x UI items:
## 1. Turret tooltips (info_text.gd): a turret's page `tur` adds Factorio's attack lines after its Range
##    (shooting speed, minimum and manual range, an electric turret's damage with its modifier, ammo
##    categories, a fluid turret's fluids), in the item tooltip too; none with `--turret-tooltip=old`.
## 2. Upgrade planner icons (ui_model.gd): `slots` `ic` entries marked 1 (an upgrade planner's targets)
##    land on the slot like given icons; `--upgrade-icons=old` drops only the marked ones.
## 3. Ghost cursor marker (cursor_stack.gd ghost_mark_for / ghost_shown): Shift, an empty hand's ghost
##    or the remote view with a building or tile; Ctrl+Shift super-forced; never over a window or off.
## 4. Factorio's pointer (game_cursor.gd): made from the install at 15 x 23 at scale 1 (30 x 45 at 0.5),
##    tip at 0, 0; the selection cross 32 x 32 with its hot pixel 16, 16; scaled with the UI scale
##    (skipped without an install).
## 5. Boot screen countdown (boot.gd): one count over warm-ahead's two phases, the shaders left and
##    the time left never rise; menu_warmup's time left neither.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/q3x_ui_test.gd
## Prints "Q3X UI FAILS: 0" when all pass; quits with 1 otherwise.

const TestEnv := preload("res://tests/test_env.gd")
const Info := preload("res://scripts/ui/factorio/info_text.gd")
const CursorStack := preload("res://scripts/ui/factorio/cursor_stack.gd")
const GameCursor := preload("res://scripts/ui/factorio/game_cursor.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const Boot := preload("res://scripts/menu/boot.gd")
var UiModel: Script

var _passes := 0
var _fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		_passes += 1
	else:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("q3x_ui_test")
	UiModel = load("res://scripts/ui/factorio/ui_model.gd")
	var give_up := func() -> void:
		print("FAIL: timed out (a script error in _run?)")
		quit(1)
	create_timer(60.0).timeout.connect(give_up)
	_run.call_deferred()


func _texts(lines: Array) -> Array:
	var out: Array = []
	for l in lines:
		out.append(str(l[0]))
	return out


func _run() -> void:
	_turrets()
	_upgrade_icons()
	_ghost_cursor()
	_game_cursor()
	_countdown()
	print("Q3X UI PASSES: %d" % _passes)
	print("Q3X UI FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)


func _turrets() -> void:
	var gun := {"type": "ammo-turret", "hp": 400, "hres": 1, "range": 18, "size": [2, 2],
		"tur": {"rate": 10, "cats": ["bullet"]}}
	var t := _texts(Info.entity_lines(gun, true))
	var r := t.find("Range: 18")
	check(r >= 0 and t.find("Shooting speed: 10/s") == r + 1 and str(t[r + 2]).begins_with("Ammo: "),
		"gun turret: Range, then Shooting speed and Ammo: %s" % [t])
	var laser := {"type": "electric-turret", "range": 24, "tur": {"rate": 1.5, "dmg": [["laser", 10]], "dmod": 2}}
	t = _texts(Info.entity_lines(laser, true))
	check(t.has("Shooting speed: 1.5/s") and t.any(func(s): return str(s).begins_with("Damage: 20 ")),
		"laser turret: its beam's 10 times its modifier 2 = Damage: 20: %s" % [t])
	check(not t.any(func(s): return str(s).begins_with("Damage bonus")), "an electric turret's modifier is in its damage, no bonus line")
	var arty := {"type": "artillery-turret", "range": 224, "tur": {"rate": 0.3, "minr": 32, "mrange": 560, "cats": ["artillery-shell"]}}
	t = _texts(Info.entity_lines(arty, true))
	check(t.has("Minimum range: 32") and t.has("Manual range: 560") and t.has("Shooting speed: 0.3/s"),
		"artillery turret: minimum and manual range, shooting speed: %s" % [t])
	var flame := {"type": "fluid-turret", "range": 30, "tur": {"rate": 15, "minr": 6, "dmg": [["fire", 3]],
		"fluids": [["crude-oil", 1], ["light-oil", 1.1]]}}
	t = _texts(Info.entity_lines(flame, true))
	check(t.has("Ammo:") and t.any(func(s): return str(s).ends_with("+10% damage")) and t.any(func(s): return str(s).begins_with("Damage: 3 ")),
		"flamethrower turret: its fluids and what they add, its stream's damage: %s" % [t])
	# The item's tooltip: the entity's lines come after the item's.
	var item := {"stack": 10, "entity": gun}
	t = _texts(Info.item_lines(item, true))
	check(t.has("Shooting speed: 10/s"), "the turret's item tooltip lists its attack: %s" % [t])
	# A belt (no tur) is unchanged; --turret-tooltip=old leaves only Range.
	var belt := {"type": "transport-belt", "belt": 15, "size": [1, 1]}
	check(not _texts(Info.entity_lines(belt, true)).any(func(s): return str(s).begins_with("Shooting")), "not a turret: no attack lines")
	Info.turret_old = true
	t = _texts(Info.entity_lines(gun, true))
	check(t.has("Range: 18") and not t.has("Shooting speed: 10/s"), "--turret-tooltip=old: Range only: %s" % [t])
	Info.turret_old = false


func _upgrade_icons() -> void:
	var m = UiModel.new()
	var lists := {"main": [["upgrade-planner", 1], ["blueprint", 1], ["iron-plate", 50]]}
	var msg := {"t": "slots", "l": lists, "ic": [[1, [["entity", "fast-transport-belt"]], 1], [2, [["item", "iron-plate"]]]]}
	m.handle(msg)
	check(m.icons_of("upgrade-planner") == [["entity", "fast-transport-belt"]], "an upgrade planner's targets on its slot: %s" % [m.icons_of("upgrade-planner")])
	check(m.icons_of("blueprint") == [["item", "iron-plate"]], "a blueprint's own icons as before")
	UiModel.upgrade_icons_old = true
	var m2 = UiModel.new()
	m2.handle(msg)
	check(m2.icons_of("upgrade-planner").is_empty() and m2.icons_of("blueprint") == [["item", "iron-plate"]],
		"--upgrade-icons=old: targets dropped, given icons kept")
	UiModel.upgrade_icons_old = false
	var c := CursorStack.new()
	c.icons = [["entity", "fast-transport-belt"]]
	check(c.icons.size() == 1, "the cursor stack holds a held planner's icons")
	c.free()


func _ghost_cursor() -> void:
	check(CursorStack.ghost_mark_for(true, false, true, false, 10, false) == "ghost", "Shift with a building: ghost")
	check(CursorStack.ghost_mark_for(true, false, true, true, 10, false) == "force", "Ctrl+Shift: super-forced")
	check(CursorStack.ghost_mark_for(false, true, true, false, 10, false) == "tile", "Shift with a tile: tile ghost")
	check(CursorStack.ghost_mark_for(false, true, true, true, 10, false) == "force_tile", "Ctrl+Shift with a tile")
	check(CursorStack.ghost_mark_for(true, false, false, false, 0, false) == "ghost", "a ghost in the hand (none left)")
	check(CursorStack.ghost_mark_for(true, false, false, false, 5, true) == "ghost", "the remote view places ghosts")
	check(CursorStack.ghost_mark_for(true, false, false, false, 5, false) == "", "plain building: no marker")
	check(CursorStack.ghost_mark_for(false, false, true, false, 5, false) == "", "an item that builds nothing: no marker")
	var c := CursorStack.new()
	c.ghost_mark = "ghost"
	c.over_gui = true
	check(not c.ghost_shown(), "no marker over a window")
	c.over_gui = false
	check(c.ghost_shown() == (Input.mouse_mode == Input.MOUSE_MODE_VISIBLE), "the marker over the world")
	CursorStack.ghost_cursor_on = false
	check(not c.ghost_shown(), "--ghost-cursor=off: never")
	CursorStack.ghost_cursor_on = true
	c.free()


func _game_cursor() -> void:
	if ItemIcons.find_data_dir() == "":
		print("SKIP: no Factorio install found: the pointer's images aren't checked")
		return
	var arrow := GameCursor.make(GameCursor.arrow_spec(), 1.0)
	check(arrow.size() == 2 and arrow[0] is Texture2D, "Factorio's pointer made from the install")
	if arrow.size() == 2 and OS.get_name() != "macOS":
		var tex: Texture2D = arrow[0]
		check(tex.get_width() == 15 and tex.get_height() == 23 and arrow[1] == Vector2.ZERO,
			"30 x 45 at scale 0.5: 15 x 23, tip at 0, 0: %d x %d %s" % [tex.get_width(), tex.get_height(), arrow[1]])
	var big := GameCursor.make(GameCursor.arrow_spec(), 2.0)
	check(big.size() == 2 and (big[0] as Texture2D).get_width() == 30, "UI scale 2: twice the size")
	var cross := GameCursor.make(GameCursor.CROSS_SPEC, 1.0)
	check(cross.size() == 2 and (cross[0] as Texture2D).get_width() == 32 and cross[1] == Vector2(16, 16),
		"the selection tool's cross: 32 px, hot pixel 16, 16")
	var half := GameCursor.make(GameCursor.CROSS_SPEC, 0.5)
	check(half.size() == 2 and half[1] == Vector2(8, 8), "the hot pixel scales with it")
	# Headless: apply() leaves the system pointer alone.
	GameCursor.apply(1.0)
	check(GameCursor._arrow_tex == null, "headless: no pointer set")


func _countdown() -> void:
	# warm-ahead's phases as one rising count
	check(Boot.warm_steps("arrive", 0, 40, 0, 78) == Vector2i(40, 156), "arrive: arrived of twice the shaders")
	check(Boot.warm_steps("show", 78, 78, 5, 78) == Vector2i(83, 156), "show: all arrived plus shown")
	check(Boot.warm_steps("", 12, 0, 0, 78) == Vector2i(12, 78), "paced: done of total")
	# The old phase counts went 78/78 -> 0/78 at "Building pipelines": left 0 -> 78. Now:
	var left := -1
	var seen: Array = []
	for step in [["arrive", 30, 0], ["arrive", 78, 0], ["show", 78, 0], ["show", 78, 40], ["show", 78, 78]]:
		var s := Boot.warm_steps(step[0], 0, step[1], step[2], 78)
		left = Boot.left_down(left, s.x, s.y)
		seen.append(left)
	var rises := false
	for i in range(1, seen.size()):
		rises = rises or int(seen[i]) > int(seen[i - 1])
	check(not rises and int(seen[-1]) == 0, "shaders left only count down across the phases: %s" % [seen])
	check(Boot.left_down(10, 5, 20) == 10, "a total that grows doesn't raise the count left")
	check(Boot.left_down(10, 15, 20) == 5, "and work done lowers it")
	# Time left: an estimate that rises (a stall, a slow shader) doesn't move it up.
	var eta := -1.0
	var shown: Array = []
	for est in [-1.0, 60.0, 55.0, 70.0, 50.0, -1.0, 80.0, 10.0]:
		eta = Boot.eta_down(eta, est)
		shown.append(eta)
	var up := false
	for i in range(1, shown.size()):
		up = up or (float(shown[i - 1]) >= 0.0 and float(shown[i]) > float(shown[i - 1]))
	check(not up and is_equal_approx(float(shown[-1]), 10.0), "time left never rises: %s" % [shown])
