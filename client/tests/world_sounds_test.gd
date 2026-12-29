extends SceneTree
## v032-snd-w3: what building, mining out and turning things sounds like (world_sounds.gd), from an `eprops`
## as the bridge sends it: an `add` of a 3x3 plays build_large (a 1x1 small, a 2x2 medium, the silo's 9x9
## behemoth), a remnant nothing, a ghost by its size from the entity-ghost's own (`gb`), the ghost a death left
## nothing, a robot's deconstruction deconstruct_robot at the table's 0.25, a tree its own mined sound (not the
## axe's swing), a prototype's own build / rotated sound, tiles by how many went down, a stamp's one blueprint
## sound by area, raw fish, a car's engine and brakes; the install's thresholds (`ua`) move the classes; an older
## bridge (no lists) as before. Prototype sounds are played
## through a real Sfx node with the test's own tones (sound_fixtures.gd), never Factorio's; utility sounds are
## checked against the install's table when there is one (skipped without).
##   godot --headless --audio-driver Dummy --path client -s res://tests/world_sounds_test.gd
## Prints "WORLD SOUNDS FAILS: 0" when all pass; quits with 1 otherwise.

const WorldSounds := preload("res://scripts/fx/world_sounds.gd")
const UtilitySounds := preload("res://scripts/fx/utility_sounds.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Tones := preload("res://tests/sound_fixtures.gd")
const TestEnv := preload("res://tests/test_env.gd")
## (Loaded at run time: they name the Bridge autoload, there by then.)
var FxScript: Script
var WorldMirror: Script
var AvatarScript: Script

const ASM := 10  # 3x3
const CHEST := 11  # 1x1
const FURNACE := 12  # 2x2
const SILO := 13  # 9x9
const REMNANT := 14
const TREE := 15
const PLANT := 16
const CAR := 17
const REFINERY := 18  # 5x5
const CONCRETE := 3  # tile id
const GHOST := 19  # entity-ghost (1x1 box)
const TILE_GHOST := 20
const CHAR_CORPSE := 21

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func proto(id: int, name: String, type: String, w: int, h: int) -> ProtoDB.EntityProto:
	var p := ProtoDB.EntityProto.new()
	p.id = id
	p.name = name
	p.type = type
	p.tile_size = Vector2i(w, h)
	p.box_min = Vector2(-w, -h) * 0.5
	p.box_max = Vector2(w, h) * 0.5
	return p


## Frees a node never added to the tree, with the member nodes its vars made (they aren't its children).
func _free_tree(n: Node) -> void:
	for p in n.get_property_list():
		if int(p["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE:
			var v: Variant = n.get(str(p["name"]))
			if typeof(v) == TYPE_OBJECT and is_instance_valid(v) and v is Node and v != n 					and not (v as Node).is_inside_tree() and (v as Node).get_parent() == null:
				_free_tree(v as Node)
	n.free()


func what(choice: Variant) -> String:
	return "null" if choice == null else str(choice[1])


func _initialize() -> void:
	TestEnv.isolate("world-sounds-test")
	create_timer(120.0).timeout.connect(func() -> void:
		print("FAIL world_sounds_test: timed out")
		quit(1))
	_run.call_deferred()


func _run() -> void:
	FxScript = load("res://scripts/fx/fx.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	AvatarScript = load("res://scripts/player/avatar.gd")
	var dir := ProjectSettings.globalize_path("user://world-sounds")
	DirAccess.make_dir_recursive_absolute(dir)
	var tone := Tones.bytes(Tones.SHORT)
	for p: String in ["base/sound/particles/tree-mined-1.ogg", "base/sound/particles/tree-mined-2.ogg",
			"space-age/sound/entity/plants/build-organic.ogg", "core/sound/build-ghost-large.ogg",
			"core/sound/building-concrete-small.ogg", "base/sound/eat-1.ogg", "base/sound/car-engine-start.ogg"]:
		var file := dir.path_join(p.replace("/", "_"))
		var f := FileAccess.open(file, FileAccess.WRITE)
		f.store_buffer(tone)
		f.close()
		SoundBank.register_file(p, file)
	var sfx: Node = Sfx.new()
	root.add_child(sfx)
	await process_frame

	var asm := proto(ASM, "assembling-machine-1", "assembling-machine", 3, 3)
	var chest := proto(CHEST, "wooden-chest", "container", 1, 1)
	var furnace := proto(FURNACE, "stone-furnace", "furnace", 2, 2)
	var silo := proto(SILO, "rocket-silo", "rocket-silo", 9, 9)
	var refinery := proto(REFINERY, "oil-refinery", "assembling-machine", 5, 5)
	var remnant := proto(REMNANT, "assembling-machine-1-remnants", "corpse", 3, 3)
	var tree := proto(TREE, "tree-01", "tree", 1, 1)
	var plant := proto(PLANT, "yumako-tree", "plant", 1, 1)

	# 1. An older bridge (no lists): the area classes with the default thresholds, trees the swing as before.
	WorldSounds.reset()
	WorldSounds.take_eprops({"t": "eprops", "l": [[ASM, 0, 0, 0, {"ms": "base/sound/x"}]]})
	check(not WorldSounds.has_list and what(WorldSounds.mined_choice(tree)) == "core/sound/mining-wood",
		"an older bridge: a tree's mined sound as before (the swing)")
	check(what(WorldSounds.build_choice(asm, false, 0, 0, 0)) == "build_large", "a 3x3 builds large by default thresholds")
	check(what(WorldSounds.build_choice(asm, false, 0, 0, 0, true)) == "build_animated_large", "a space platform builds it with its animation's sound")

	# 2. The bridge's lists.
	var msg := {"t": "eprops", "l": [
		[TREE, 0, 0, 0, {"md": ["base/sound/particles/tree-mined", 40]}],
		[PLANT, 0, 0, 0, {"bd": ["space-age/sound/entity/plants/build-organic", 50]}],
		[FURNACE, 0, 0, 0, {"md": ["base/sound/deconstruct-bricks", 80], "rd": ["base/sound/furnace-turn", 30]}],
		[CAR, 0, 0, 0, {"vs": [["base/sound/car-engine-start", 67], ["base/sound/car-engine-stop", 67], 0, ["base/sound/car-breaks", 20], 150]}],
	], "gb": [["core/sound/build-ghost-small", 60], ["core/sound/build-ghost-medium", 70], ["core/sound/build-ghost-large", 70], 0],
		"ua": [1.5, 6.5, 15, 26], "ba": [50, 200, 400],
		"tsd": [[CONCRETE, ["core/sound/building-concrete-small", 100], ["core/sound/building-concrete-medium", 80],
			["core/sound/building-concrete-large", 50], ["base/sound/deconstruct-bricks", 80]]],
		"cu": {"raw-fish": ["base/sound/eat", 60]}}
	WorldSounds.take_eprops(msg)
	check(WorldSounds.has_list, "the lists taken")
	# Size classes: Factorio's area thresholds (a 3x3 is large, not medium as before).
	check(what(WorldSounds.build_choice(chest, false, 0, 0, 0)) == "build_small", "a 1x1 builds small")
	check(what(WorldSounds.build_choice(furnace, false, 0, 0, 0)) == "build_medium", "a 2x2 builds medium")
	var c3: Variant = WorldSounds.build_choice(asm, false, 0, 0, 0)
	check(what(c3) == "build_large" and str(c3[0]) == "u" and str(c3[3]) == "Effects", "a 3x3 builds large (utility, Effects): %s" % [c3])
	check(what(WorldSounds.build_choice(refinery, false, 0, 0, 0)) == "build_huge", "a 5x5 builds huge")
	check(what(WorldSounds.build_choice(silo, false, 0, 0, 0)) == "build_behemoth", "the silo builds behemoth")
	check(WorldSounds.old_class(asm) == "medium", "(the old rule had a 3x3 medium)")
	check(what(WorldSounds.mined_choice(asm)) == "deconstruct_large", "a 3x3 mined: deconstruct_large")
	check(what(WorldSounds.rotate_choice(asm)) == "rotated_large" and what(WorldSounds.rotate_choice(silo)) == "rotated_huge",
		"rotated by class, behemoth as huge")
	# A remnant: nothing. A ghost by size from the entity-ghost's own; huge missing falls back to large.
	check(WorldSounds.build_choice(remnant, false, 0, 0, 0) == null, "a remnant plays nothing")
	var g3: Variant = WorldSounds.build_choice(asm, true, 0, 0, 0)
	check(what(g3) == "core/sound/build-ghost-large" and is_equal_approx(float(g3[2]), 0.7) and str(g3[3]) == "UI",
		"a 3x3 ghost: the entity-ghost's large build sound at 0.7 on the UI bus: %s" % [g3])
	check(what(WorldSounds.build_choice(chest, true, 0, 0, 0)) == "core/sound/build-ghost-small", "a 1x1 ghost: small")
	check(what(WorldSounds.build_choice(refinery, true, 0, 0, 0)) == "core/sound/build-ghost-large", "a 5x5 ghost: huge missing -> large")
	# The ghost a death leaves: nothing (within the window), a later one at the same place builds again.
	WorldSounds.note_died(ASM, 2560, 2560, 1000)
	check(WorldSounds.build_choice(asm, true, 2560, 2560, 1500) == null, "the ghost a death leaves plays nothing")
	check(WorldSounds.build_choice(asm, true, 2816, 2560, 1500) != null, "another place's ghost still plays")
	check(WorldSounds.build_choice(asm, true, 2560, 2560, 1000 + WorldSounds.DIED_MS + 1) != null, "and one placed there later plays")
	WorldSounds._died.clear()
	# Prototypes' own sounds: a plant's build-organic, a tree's tree-mined at its 0.4, a furnace's own turn.
	var pb: Variant = WorldSounds.build_choice(plant, false, 0, 0, 0)
	check(what(pb) == "space-age/sound/entity/plants/build-organic" and is_equal_approx(float(pb[2]), 0.5), "a plant's own build_sound: %s" % [pb])
	var tm: Variant = WorldSounds.mined_choice(tree)
	check(what(tm) == "base/sound/particles/tree-mined" and is_equal_approx(float(tm[2]), 0.4), "a tree's own mined sound, not the swing: %s" % [tm])
	check(what(WorldSounds.rotate_choice(furnace)) == "base/sound/furnace-turn", "an entity's own rotated_sound")
	# A robot's deconstruction.
	check(what(WorldSounds.robot_choice()) == "deconstruct_robot", "a robot's deconstruction: deconstruct_robot")
	# Tiles by how many went down; mined.
	check(what(WorldSounds.tile_choice(CONCRETE, 1, false)) == "core/sound/building-concrete-small"
		and what(WorldSounds.tile_choice(CONCRETE, 4, false)) == "core/sound/building-concrete-medium"
		and what(WorldSounds.tile_choice(CONCRETE, 25, false)) == "core/sound/building-concrete-large"
		and what(WorldSounds.tile_choice(CONCRETE, 9, true)) == "base/sound/deconstruct-bricks", "tiles: by count, and mined")
	check(WorldSounds.tile_choice(99, 1, false) == null, "a tile without sounds: nothing")
	# A stamp by its ghosts' area; raw fish; a car's engine and brakes.
	check(what(WorldSounds.blueprint_choice(12.0)) == "build_blueprint_small" and what(WorldSounds.blueprint_choice(120.0)) == "build_blueprint_medium"
		and what(WorldSounds.blueprint_choice(300.0)) == "build_blueprint_large" and what(WorldSounds.blueprint_choice(900.0)) == "build_blueprint_huge",
		"a stamp: one blueprint sound by its area")
	check(what(WorldSounds.capsule_choice("raw-fish")) == "base/sound/eat" and WorldSounds.capsule_choice("grenade") == null, "raw fish eats")
	check(what(WorldSounds.vehicle_choice(CAR, 0)) == "base/sound/car-engine-start" and WorldSounds.vehicle_choice(CAR, 2) == null
		and is_equal_approx(WorldSounds.brake_speed(CAR), 0.15), "a car's engine start, no no-fuel sound given, brake speed")
	# The install's thresholds move the classes.
	var m2 := msg.duplicate()
	m2["ua"] = [1.5, 6.5, 10, 26]
	WorldSounds.take_eprops(m2)
	check(what(WorldSounds.build_choice(asm, false, 0, 0, 0)) == "build_large" and what(WorldSounds.build_choice(proto(30, "x", "x", 4, 3), false, 0, 0, 0)) == "build_huge",
		"ua's thresholds used (a 4x3 huge under large_area_size 10)")
	WorldSounds.take_eprops(msg)

	# 2b. Through fx._on_add as the wire sends them: a ghost's record is the entity-ghost's id with its entity in
	# `extra.gh`, so its size, a death's place and a stamp's area must be the entity's (review must-fix 1);
	# a dead character's corpse is silent; a tile ghost plays its own on UI; a stamp's ghosts count however far.
	var w = WorldMirror.new()
	for p: ProtoDB.EntityProto in [asm, chest, proto(GHOST, "entity-ghost", "entity-ghost", 1, 1),
			proto(TILE_GHOST, "tile-ghost", "tile-ghost", 1, 1), proto(CHAR_CORPSE, "character-corpse", "character-corpse", 1, 1)]:
		w.protos.entities[p.id] = p
	var m3 := msg.duplicate()
	m3["l"] = (msg["l"] as Array) + [[TILE_GHOST, 0, 0, 0, {"bd": ["core/sound/build-ghost-tile", 90]}]]
	WorldSounds.take_eprops(m3)
	var fx = FxScript.new()
	fx.world = w
	fx.avatar = AvatarScript.new()
	var info := WorldSounds.add_info(w.protos, [1, GHOST, 2560, 2560, 0, {"gh": ASM}])
	check(info.get("proto") == asm and bool(info.get("ghost")) and bool(info.get("ui")), "a wire ghost's sound prototype is its entity's")
	WorldSounds.played = []
	fx._on_add([1, GHOST, 2560, 2560, 0, {"gh": ASM}])
	check(WorldSounds.played.size() == 1 and what(WorldSounds.played[0]) == "core/sound/build-ghost-large",
		"fx: a 3x3 ghost on the wire plays build-ghost-large: %s" % [WorldSounds.played])
	WorldSounds.played = []
	WorldSounds.note_died(ASM, 1280, 1280, Time.get_ticks_msec())
	fx._on_add([2, GHOST, 1280, 1280, 0, {"gh": ASM}])
	check(WorldSounds.played.is_empty(), "fx: died, then its ghost on the wire: nothing: %s" % [WorldSounds.played])
	fx._on_add([3, CHAR_CORPSE, 512, 512, 0, {}])
	check(WorldSounds.played.is_empty(), "fx: a character's corpse plays nothing: %s" % [WorldSounds.played])
	fx._on_add([4, TILE_GHOST, 768, 768, 0])
	check(WorldSounds.played.size() == 1 and what(WorldSounds.played[0]) == "core/sound/build-ghost-tile" and str(WorldSounds.played[0][3]) == "UI",
		"fx: a tile ghost plays its own on the UI bus: %s" % [WorldSounds.played])
	# A stamp 40 tiles off: its ghosts are gathered by the entity's box, none played one by one.
	WorldSounds.played = []
	fx._on_command_sent({"t": "blueprint"})
	fx._on_add([5, GHOST, 40 * 256, 0, 0, {"gh": ASM}])
	fx._on_add([6, GHOST, 43 * 256, 0, 0, {"gh": ASM}])
	var sr: Variant = fx._stamp.get("rect")
	check(WorldSounds.played.is_empty() and sr is Rect2 and is_equal_approx((sr as Rect2).get_area(), 18.0),
		"fx: a far stamp's ghosts gathered by their entities' 3x3 boxes (6x3): %s" % [sr])
	var av: Node = fx.avatar
	fx.avatar = null
	fx.world = null
	_free_tree(fx)
	_free_tree(av)
	_free_tree(w)
	WorldSounds.take_eprops(msg)

	# 3. Played through Sfx: a prototype's own sound starts a voice at its volume; a utility one from the
	# install's table (when there is an install with it).
	WorldSounds.played = []
	var before := int(((Sfx.counts.get("Effects", {}) as Dictionary).get("asked", 0)))
	check(WorldSounds.play(tm, Vector3(0, 0.4, 0), "mined/tree-01"), "a tree's mined sound plays")
	check(WorldSounds.played.size() == 1 and what(WorldSounds.played[0]) == "base/sound/particles/tree-mined", "recorded")
	check(int(((Sfx.counts.get("Effects", {}) as Dictionary).get("asked", 0))) == before + 1, "asked for on the Effects bus")
	if UtilitySounds.has("deconstruct_robot") and UtilitySounds.has("build_large"):
		check(is_equal_approx(UtilitySounds.def("deconstruct_robot").volume_of(0), 0.25), "the install's deconstruct_robot is at 0.25")
		check(UtilitySounds.def("build_large").files[0].ends_with("build-large.ogg"), "the install's build_large file")
		# (Its first play may wait for the file's decode: asked for is what counts here.)
		var asked := int(((Sfx.counts.get("Effects", {}) as Dictionary).get("asked", 0)))
		WorldSounds.play(WorldSounds.robot_choice(), Vector3(1, 0.4, 0), "mined/x")
		check(int(((Sfx.counts.get("Effects", {}) as Dictionary).get("asked", 0))) == asked + 1, "deconstruct_robot asked for from the table on Effects")
	else:
		print("skip: no Factorio install with the utility sounds")

	print("WORLD SOUNDS FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
