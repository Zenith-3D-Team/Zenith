extends Node3D
## Headless checks of combinators' displays (combinator_displays.gd, anim.gd POWER_STATE_TYPES) and of land mines
## that sink as they arm (mine_arming.gd, chunk_view.gd _placed).

const WorldMirror := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const Anim := preload("res://scripts/world/anim.gd")
const CombinatorDisplays := preload("res://scripts/world/combinator_displays.gd")
const MineArming := preload("res://scripts/world/mine_arming.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const AltArrows := preload("res://scripts/world/alt_arrows.gd")
const AltOverlay := preload("res://scripts/ui/factorio/alt_overlay.gd")
const WireTool := preload("res://scripts/player/wire_tool.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const TestEnv := preload("res://tests/test_env.gd")

const ARITHMETIC := 51
const DECIDER := 52
const SELECTOR := 53
const MINE := 54
const CONSTANT := 55
const WALL := 56
const GATE := 57
const CHUNK := Vector2i.ZERO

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
	TestEnv.isolate("combinators_mines")
	_test_displays()
	_test_symbols()
	_test_mod_symbols()
	_test_light_of_the_model()
	_test_mines()
	_test_arrows()
	_test_constant_signals()
	_test_wire_on_walls()
	TestEnv.clean()
	await get_tree().process_frame
	print("combinators_mines_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)


func _world() -> WorldMirror:
	var world := WorldMirror.new()
	add_child(world)
	world.set_process(false)
	world.protos.add_entities([
		[ARITHMETIC, "arithmetic-combinator", "arithmetic-combinator", -0.5, -1, 0.5, 1, 120, 120, 120, 1, 2],
		[DECIDER, "decider-combinator", "decider-combinator", -0.5, -1, 0.5, 1, 120, 120, 120, 1, 2],
		[SELECTOR, "selector-combinator", "selector-combinator", -0.5, -1, 0.5, 1, 120, 120, 120, 1, 2],
		[MINE, "land-mine", "land-mine", -0.5, -0.5, 0.5, 0.5, 90, 90, 70, 1, 1],
		[CONSTANT, "constant-combinator", "constant-combinator", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[WALL, "stone-wall", "wall", -0.5, -0.5, 0.5, 0.5, 200, 200, 190, 1, 1],
		[GATE, "gate", "gate", -0.5, -0.5, 0.5, 0.5, 128, 128, 128, 1, 1]])
	world.chunks[CHUNK] = ChunkView.new()
	return world


func _add(world: WorldMirror, unit: int, proto: int, x: float, dir: int, extra: Dictionary) -> void:
	world._add([unit, proto, int(x * 256.0), 4 * 256, dir, extra])


## A frame of its own for the shared slice of time (the engine's own frames count for nothing here).
func _step(node: Node, delta: float) -> void:
	FrameBudget.test_next_frame()
	node.call(&"_process", delta)


func _test_displays() -> void:
	var world := _world()
	var displays := CombinatorDisplays.new()
	displays.world = world
	add_child(displays)
	_step(displays, 0.0)  # (the models' versions noted, so the spots below stay)
	displays._layers = {"arithmetic-combinator": 1, "decider-combinator": 12, "selector-combinator": 18}
	var spots: Dictionary = CombinatorDisplays.SPOTS["builtin:placeholders"]
	displays._spots = {[ARITHMETIC, ""]: spots["arithmetic-combinator"], [DECIDER, ""]: spots["decider-combinator"],
		[SELECTOR, ""]: []}
	for op in range(1, 12):
		_add(world, 100 + op, ARITHMETIC, 2.0 * op, 0, {"op": op})
	world.entities_changed.emit(CHUNK)
	_step(displays, 0.0)
	check(int(FrameBudget.used.get(&"effects", 0)) > 0, "chunks are read in the effects' slice of the frame")
	var shown: PackedFloat32Array = displays.drawn[CHUNK][0]
	var layers: Array = []
	for i in shown.size() / 16:
		layers.append(int(shown[i * 16 + 12]))
	check(layers == range(1, 12), "each arithmetic operation shows its own picture, lit: %s" % [layers])
	check((displays.drawn[CHUNK][1] as PackedFloat32Array).size() == 11 * 12 and displays._lights.visible, "each has its activity light")
	check(is_equal_approx(shown[3], 2.0) and is_equal_approx(shown[11], 4.0 - 0.06) and shown[7] > 0.5,
		"the display is on top of the combinator: %s" % [shown.slice(0, 12)])

	# Turned: the display goes round with the model, its picture stays upright.
	world.chunks[CHUNK].entities.clear()
	world.entities.clear()
	_add(world, 121, DECIDER, 4.0, 0, {"op": 1})
	_add(world, 122, DECIDER, 8.0, 4, {"op": 6})
	_add(world, 123, DECIDER, 12.0, 8, {"op": 2})
	_add(world, 124, DECIDER, 16.0, 0, {})  # an older bridge
	_add(world, 125, DECIDER, 20.0, 0, {"op": 7})  # not known here
	_add(world, 126, SELECTOR, 24.0, 0, {"op": 1})  # a model whose display isn't known
	world.entities_changed.emit(CHUNK)
	_step(displays, 0.0)
	shown = displays.drawn[CHUNK][0]
	check(shown.size() == 3 * 16, "none without an operation, with an unknown one or on an unknown model: %d" % (shown.size() / 16))
	check(is_equal_approx(shown[0], 0.4) and is_equal_approx(shown[10], 0.35) and is_equal_approx(shown[16], 0.35)
		and is_equal_approx(shown[26], 0.4), "facing east the display's sides change places")
	check(is_equal_approx(shown[16 + 3], 8.06) and is_equal_approx(shown[32 + 11], 4.06),
		"and its place turns with the model: %f %f" % [shown[16 + 3], shown[32 + 11]])
	check(shown[1] == 0.0 and shown[17] == 0.0 and shown[33] == 0.0 and shown[32] > 0.0, "the picture itself is never turned")

	# Power: no power and not connected are dark, low power isn't.
	world.animator.power_changed({121: 0, 122: 1, 123: 2})
	_step(displays, 0.0)
	shown = displays.drawn[CHUNK][0]
	check([shown[13], shown[29], shown[45]] == [0.0, 1.0, 0.0] and int(shown[12]) == 0,
		"without power the display is empty: %s" % [[shown[13], shown[29], shown[45]]])
	check((displays.drawn[CHUNK][1] as PackedFloat32Array).size() == 12, "and the activity light is off")
	world.animator.power_changed({})
	_step(displays, 0.0)
	check((displays.drawn[CHUNK][1] as PackedFloat32Array).size() == 36, "both come back with the power")
	displays._read_chunk(CHUNK)
	check(not displays._refill, "a chunk told of again with the same displays uploads nothing")

	# Frozen (Aquilo): dark too, though the network has power. Its chunk is drawn again, which reads it anew.
	world._dirty.clear()
	world.looks.heard_frozen({122: true})
	check(world._dirty.has(CHUNK), "frozen: its chunk is drawn again")
	world.entities_changed.emit(CHUNK)
	_step(displays, 0.0)
	shown = displays.drawn[CHUNK][0]
	check([shown[13], shown[29], shown[45]] == [1.0, 0.0, 1.0] and (displays.drawn[CHUNK][1] as PackedFloat32Array).size() == 24,
		"a frozen one's display and light are dark, the others' lit: %s" % [[shown[13], shown[29], shown[45]]])
	world.looks.heard_frozen({})
	world.entities_changed.emit(CHUNK)
	_step(displays, 0.0)
	check((displays.drawn[CHUNK][1] as PackedFloat32Array).size() == 36, "thawed: lit again")

	world.chunks.erase(CHUNK)
	world.entities_changed.emit(CHUNK)
	_step(displays, 0.0)
	check(displays.drawn.is_empty() and not displays._displays.visible and not displays._lights.visible, "a chunk gone takes them with it")
	# Another world's prototype ids are other buildings: nothing noted by id is kept.
	displays.reset()
	check(displays._spots.is_empty(), "another world: the displays' places are asked again, not kept by the old ids")
	displays.queue_free()
	world.queue_free()


## The pictures from the install, where there is one.
func _test_symbols() -> void:
	if ModFiles.load_image(CombinatorDisplays.SHEET) == null:
		print("combinators_mines_test: no Factorio install, the display pictures NOT RUN")
		return
	var world := _world()
	var displays := CombinatorDisplays.new()
	displays.world = world
	add_child(displays)
	check(displays._load_symbols(), "the display pictures load from the install")
	check(displays._layers == {"arithmetic-combinator": 1, "decider-combinator": 12, "selector-combinator": 18},
		"a picture for each operation after the empty one: %s" % [displays._layers])
	displays.queue_free()
	world.queue_free()


## A mod's combinator shows its own pictures, from the game's list; one the list says nothing of, Factorio's.
func _test_mod_symbols() -> void:
	var file := OS.get_user_data_dir().path_join("test-symbols.png")
	var sheet := Image.create_empty(40, 10, false, Image.FORMAT_RGBA8)
	for i in 4:
		sheet.fill_rect(Rect2i(i * 10, 0, 10, 10), [Color.RED, Color.GREEN, Color.BLUE, Color.WHITE][i])
	sheet.save_png(file)
	ModFiles.prepare()
	ModFiles._found["symbol-mod"] = {"version": "1.0.0", "dir": OS.get_user_data_dir()}
	ModGraphics.ents = {"modded": {"n": [], "sy": [["__symbol-mod__/test-symbols.png", 0, 0, 10, 10], [10, 0], [20, 0], [30, 0], [0, 0], [10, 0]],
		"sp": [0.5, 0, -9, 0, -27, 0, -9, 0, -27]}}
	check(CombinatorDisplays._symbol_cells("modded")[3] == ["__symbol-mod__/test-symbols.png", 30, 0, 10, 10],
		"a short entry takes the sheet and size of the one before")
	# On a combinator drawn as its picture: Factorio's size and place there, the picture's right side up.
	var sp: Array = ModGraphics.ents["modded"]["sp"]
	var squash := sin(deg_to_rad(48.0))
	for dir: int in [0, 4]:
		var on: Transform3D = CombinatorDisplays.on_card(sp, Vector2(30, 22), dir, Vector2(5.0, 7.0), 0.5)
		var local: Vector3 = CombinatorDisplays.SpriteStandins.transform(Vector2(5.0, 7.0)).affine_inverse() * on.origin
		check(local.is_equal_approx(Vector3(0.0, (9.0 if dir == 0 else 27.0) / 64.0 * squash, 0.51)), "the symbol's place on the card, facing %d: %s" % [dir, local])
		check(is_equal_approx(on.basis.x.x, 30.0 / 64.0) and is_equal_approx(on.basis.z.length(), 22.0 / 64.0 * squash)
			and on.basis.z.y < 0.0 and on.basis.y.y > 0.0 and on.basis.y.z > 0.0 and on.basis.determinant() > 0.0, "its size, upright, facing the camera")
	var world := _world()
	world.protos.add_entities([
		[61, "modded", "decider-combinator", -0.5, -1, 0.5, 1, 120, 120, 120, 1, 2],
		[62, "unlisted", "decider-combinator", -0.5, -1, 0.5, 1, 120, 120, 120, 1, 2]])
	var displays := CombinatorDisplays.new()
	displays.world = world
	add_child(displays)
	_step(displays, 0.0)
	displays._layers = {"arithmetic-combinator": 0, "decider-combinator": 1, "selector-combinator": 7}
	for i in 8:
		displays._images.append(CombinatorDisplays._cell_image(sheet, Rect2i(0, 0, 10, 10)))
	displays._own_images = 8
	check(displays._first_layer(world.protos.entity(61)) == 8 and displays._images.size() == 14, "its six pictures are added")
	check(displays._images[10].get_pixel(5, 5).b > 0.9 and displays._images[10].get_size() == CombinatorDisplays.CELL,
		"the third is its own third, as big as Factorio's: %s" % [displays._images[10].get_pixel(5, 5)])
	check(displays._first_layer(world.protos.entity(62)) == 1 and displays._images.size() == 14, "without any, Factorio's")
	ModGraphics.clear()
	displays._models_in = 0.0
	_step(displays, 0.0)
	check(displays._images.size() == 8 and not displays._layers.has("modded") and displays._layers.has("decider-combinator"),
		"another list: the mods' go")
	ModFiles._found.erase("symbol-mod")
	DirAccess.remove_absolute(file)
	displays.queue_free()
	world.queue_free()


## A model's own glowing parts (the placeholders' lens) follow the power too.
func _test_light_of_the_model() -> void:
	check(Anim.state_source("decider-combinator") == Anim.STATE_POWER and Anim.state_source("constant-combinator") == 0,
		"a combinator's glow follows its power, a constant combinator needs none")
	var world := _world()
	var anim: Anim = world.animator
	_add(world, 201, DECIDER, 4.0, 0, {"op": 1})
	var group := Anim.Group.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.instance_count = 1
	group.mm = mm
	group.keys.append(201)
	group.units.append(201)
	group.bases.append(Transform3D())
	group.stateful.append(Anim.state_source("decider-combinator"))
	group.customs.append(Anim.custom_for(world.entities[201], 1.0))
	Anim.place(group, anim, {})
	(world.chunks[CHUNK] as ChunkView).anim_groups.append(group)
	var glowing := func() -> bool:
		return floori(-group.customs[0].b - 1.0) & 4 != 0
	check(glowing.call(), "lit while nothing says it has no power")
	anim.power_changed({201: 0})
	check(not glowing.call(), "dark without power")
	anim.heat_changed({900: 500})
	anim.power_changed({})
	check(glowing.call(), "lit again with it")
	anim.heat_changed({})
	check(glowing.call() and anim.heat_working.has(201), "heat pipes' temperatures don't put it out")
	# --heat-glow=onoff makes heat's list anew with each `ht`: the powered ones have not changed by that.
	var whole := Anim.heat_whole
	Anim.heat_whole = true
	var left := Color(123.0, 0.0, group.customs[0].b, 1.0)
	group.customs[0] = left
	anim.heat_changed({900: 500})
	check(group.customs[0] == left and anim.heat_working.has(201), "--heat-glow=onoff: nor are they written again: %s" % group.customs[0])
	Anim.heat_whole = whole
	world.queue_free()


func _test_mines() -> void:
	var world := _world()
	var cv: ChunkView = world.chunks[CHUNK]
	var arming := MineArming.new()
	arming.world = world
	add_child(arming)
	var tick_before: int = Bridge.server_tick
	Bridge.server_tick = 1000
	_add(world, 301, MINE, 2.0, 0, {"lm": 120.0})  # (a JSON number)
	_add(world, 302, MINE, 4.0, 0, {})
	_add(world, 303, MINE, 6.0, 0, {"lm": -121})
	_add(world, 304, MINE, 8.0, 0, {"lm": -1})
	world.entities_changed.emit(CHUNK)
	var depth := func(unit: int) -> float:
		var r: WorldMirror.Rec = world.entities[unit]
		return cv._model_transform(world.protos.entity(MINE), r).origin.y
	check(depth.call(301) == 0.0 and depth.call(303) == 0.0, "a mine not armed stands on the ground")
	check(is_equal_approx(depth.call(302), -ChunkView.MINE_ARMED), "an armed one sits in it: %f" % depth.call(302))
	check(is_equal_approx(depth.call(304), -ChunkView.MINE_ENEMY_ARMED), "an enemy's armed one deeper: %f" % depth.call(304))
	Bridge.server_tick = 1119
	world.entities_changed.emit(CHUNK)  # (its chunk built again: the count goes on)
	arming._process(0.0)
	check(depth.call(301) == 0.0, "still not armed a tick before")
	world._dirty.erase(CHUNK)
	var rev: int = cv.content_rev
	Bridge.server_tick = 1120
	arming._process(0.0)
	check(is_equal_approx(depth.call(301), -ChunkView.MINE_ARMED) and not world.entities[301].extra.has("lm"), "armed when its time is up")
	check(is_equal_approx(depth.call(303), -ChunkView.MINE_ENEMY_ARMED), "an enemy's too, into an enemy's look")
	check(world._dirty.has(CHUNK), "its chunk is drawn again")
	check(cv.content_rev > rev, "and counts as changed, for what keeps something by its content")
	check(arming._due.is_empty(), "nothing left to count")
	var was: bool = ChunkView.mine_arming
	ChunkView.mine_arming = false
	check(depth.call(301) == 0.0, "--mine-arming=off: all stand on the ground")
	ChunkView.mine_arming = was
	Bridge.server_tick = tick_before
	arming.queue_free()
	world.queue_free()

## Alt-mode's arrows at a combinator's input (its back) and output, both the way it faces.
func _test_arrows() -> void:
	var ends := AltArrows.combinator_arrows(Vector2(4.5, 6.0), 4, 2.0)
	check(ends.size() == 2 and (ends[0][1] as Vector2).is_equal_approx(Vector2(3.5, 6.0)) and (ends[1][1] as Vector2).is_equal_approx(Vector2(5.5, 6.0))
		and (ends[0][2] as Vector2).is_equal_approx(Vector2.RIGHT) and (ends[1][2] as Vector2).is_equal_approx(Vector2.RIGHT),
		"facing east: in at the west end, out at the east one: %s" % [ends])
	var world := _world()
	_add(world, 401, ARITHMETIC, 4.0, 0, {})
	_add(world, 402, DECIDER, 8.0, 4, {})
	_add(world, 403, SELECTOR, 12.0, 8, {})
	_add(world, 404, CONSTANT, 16.0, 0, {})
	var arrows := AltArrows.new()
	arrows.world = world
	var got: Array = arrows.chunk_arrows(world.chunks[CHUNK])
	check((got[AltArrows.INDICATION] as Array).size() == 6 and (got[AltArrows.FLUID] as Array).is_empty(),
		"two at each of the three kinds, none at a constant combinator: %s" % [got])
	AltArrows.combinator_arrows_on = false
	check(arrows.chunk_arrows(world.chunks[CHUNK]).is_empty(), "--combinator-arrows=off: none")
	AltArrows.combinator_arrows_on = true
	arrows.free()
	world.queue_free()


## A constant combinator's signals in Alt-mode follow Factorio's setting, off by default.
func _test_constant_signals() -> void:
	check(Settings.DEFAULTS["interface"]["alt_combinators"] == false, "combinators' settings are not shown by default, as in Factorio")
	var before: Variant = Settings.get_value("interface", "alt_combinators")
	Settings.set_value("interface", "alt_combinators", false, false)
	var world := _world()
	_add(world, 411, CONSTANT, 4.0, 0, {"ai": ["virtual", "signal-A", ["iron-plate"]]})
	_add(world, 412, GATE, 8.0, 0, {"ai": ["item", "coal"]})  # (any other type)
	var overlay := AltOverlay.new()
	add_child(overlay)
	overlay._sync_world(world)
	var constant: WorldMirror.Rec = world.entities[411]
	check(overlay._icon_shown(world, constant).is_empty() and overlay._icon_shown(world, world.entities[412]) == ["item", "coal"],
		"off: nothing over a constant combinator, the others as ever")
	overlay._dirty_alt_chunks.clear()
	var rev: int = overlay._alt_rev
	Settings.set_value("interface", "alt_combinators", true, false)
	check(overlay._icon_shown(world, constant) == ["virtual", "signal-A", "iron-plate"], "on: its signals")
	check(overlay._dirty_alt_chunks.has(CHUNK) and overlay._alt_rev > rev, "and the icons are worked out again at once")
	Settings.set_value("interface", "alt_combinators", before, false)
	overlay.queue_free()
	world.queue_free()


## A wall takes a circuit wire only beside a gate.
func _test_wire_on_walls() -> void:
	var world := _world()
	_add(world, 421, WALL, 4.5, 0, {})
	_add(world, 422, WALL, 8.5, 0, {})
	_add(world, 423, GATE, 9.5, 4, {})
	var tool := WireTool.new()
	tool.world = world
	check(not tool.takes(world.entities[421], "r") and not tool.takes(world.entities[421], "g"), "a lone wall takes no wire")
	check(tool.takes(world.entities[422], "r"), "one beside a gate does")
	check(not tool.takes(world.entities[422], "w"), "but never copper")
	tool.free()
	world.queue_free()
