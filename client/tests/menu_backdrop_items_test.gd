extends Node
## The menu backdrop's items (menu_background.gd, item_cards.gd near_look), headless: every item in the picture is
## drawn as near the player in a game, its model or its card, never a far box, and while a model is still read its
## card. Prints what is submitted to draw them (instances, triangles, draw calls), from the nodes.
##
##   godot --headless --path client res://tests/menu_backdrop_items_test.tscn -- [--models-dir=... --pack-cache=...]
##       [--backdrop=<a recording's file>] [--builtin=default-aquilo] [--detail=balanced|light]
## Without a Factorio install (--no-factorio, CI) there are no icons: the checks of cards and blocks print NOT RUN.

const TestEnv := preload("res://tests/test_env.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const BackdropList := preload("res://scripts/menu/backdrop_list.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")

var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


static func _arg(name: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with(name):
			return a.substr(name.length())
	return ""


func _ready() -> void:
	TestEnv.isolate("menu_backdrop_items_test")
	if not NativeLibrary.ensure():
		print("NOT RUN: no native library")
		get_tree().quit(0)
		return
	await get_tree().process_frame
	get_window().size = Vector2i(1920, 1080)  # (headless has 64 x 64: every item past every distance)
	await get_tree().process_frame
	var MenuBackground: Script = load("res://scripts/menu/menu_background.gd")
	load("res://scripts/world/model_library.gd").configure_from_command_line()  # (--models-dir=, as main.gd)
	var id := _arg("--builtin=")
	if _arg("--backdrop=") != "":
		MenuBackground.snapshot_path = _arg("--backdrop=")
		id = BackdropList.OLD_SETTING
	Settings.hold("interface", {"backdrop": id if id != "" else "default", "backdrop_sounds": false, "backdrop_turn": true})
	var detail := _arg("--detail=") if _arg("--detail=") != "" else "full"
	var icons := ItemIcons.factorio_data_dir() != ""
	var limited := detail != "full" and icons  # (no icons, no cards: models everywhere)
	Settings.hold("graphics", {"lod_quality": "medium", "lod_distance": 0, "item_models_max": 20500, "item_icons": true,
		"geometry_detail": detail})
	var statics: Script = ItemCards
	var near_was: Variant = statics.get("near_look")  # (get(): the test reads the code from before too)
	var reach_was: Variant = statics.get("near_reach")
	var lod2_was := ItemModels.lod2_mode
	var models_script: Script = ItemModels
	var packed := _arg("--models-dir=") != ""
	models_script.set("held_for_tests", true)  # (the first seconds of a slow PC: no model read yet)
	var bg: Node = MenuBackground.new()
	add_child(bg)

	# While no model is read: every kind with items shows its card (never hidden while its icon is there).
	var standins := 0
	var hidden := 0  # (kinds with items in them, hidden though their icon is read)
	var cards_shown := 0
	var t0 := Time.get_ticks_msec()
	var settled := 0
	while Time.get_ticks_msec() - t0 < 40000 and settled < 60:
		await get_tree().process_frame
		var reading := 0
		var items := 0
		hidden = 0
		cards_shown = 0
		standins = 0
		for cards: Node in _cards_of(bg):
			var waiting: Dictionary = cards.get("_standin") if cards.get("_standin") != null else {}
			standins += waiting.size()
			reading += cards._loading.size()
			for key: int in cards._kinds:
				var mmi: MultiMeshInstance3D = cards._kinds[key]
				var n := mmi.multimesh.visible_instance_count
				items += maxi(n, 0)
				if n <= 0:
					continue
				if mmi.visible:
					cards_shown += 1
				else:
					var item := str(cards.protos.item_name(ItemCards.item_of(key)))
					if item != "" and ItemIcons.is_cached(item) and ItemIcons.texture_for(item) != null:
						hidden += 1
		settled = settled + 1 if items > 0 and (cards_shown > 0 and hidden == 0 and standins > 0) else 0
	print("[items] no model read yet: %d kinds shown, %d stood in by their card, %d hidden with their icon there" % [cards_shown, standins, hidden])
	if packed and icons:
		check(standins > 0 and cards_shown > 0 and hidden == 0, "while the models are read their items show their cards")
	models_script.set("held_for_tests", false)
	settled = 0
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 60000 and settled < 120:
		await get_tree().process_frame
		var reading := 0
		for cards: Node in _cards_of(bg):
			reading += cards._loading.size()
			reading += (cards.get("_standin") as Dictionary).size() if cards.get("_standin") != null else 0
		settled = settled + 1 if reading == 0 else 0
	for i in 30:
		await get_tree().process_frame

	var counted := {"tris": 0, "draws": 0}
	var blocks: Array = []
	var by_stage := _stages(bg, counted, blocks)
	var total := 0
	for n: int in by_stage.values():
		total += n
	var models := int(by_stage.get("model", 0))
	var tris: int = counted["tris"]
	var draws: int = counted["draws"]
	var far: Array = []
	var cam := get_viewport().get_camera_3d()
	for cards: Node in _cards_of(bg):
		if cards.allow_lod and not cards._split_lods.is_empty():
			far.append([cards.name, cards._lod_d1, cards._lod_d2])

	# How far the belts stand from the camera, and the distances the lighter kinds begin at.
	var away: Array[float] = []
	for r: Variant in bg.world.entities.values():
		var proto: Variant = bg.world.protos.entity(r.proto_id)
		if proto != null and str(proto.type) == "transport-belt":
			away.append(cam.global_position.distance_to(Vector3(r.pos.x, 0.0, r.pos.y)))
	away.sort()
	print("[items] camera %s, fov %.0f, picture %s; %d belts, nearest %.0f, median %.0f, furthest %.0f tiles" % [cam.global_position,
		cam.fov, get_viewport().get_visible_rect().size, away.size(), away[0] if away else 0.0,
		away[away.size() / 2] if away else 0.0, away[-1] if away else 0.0])
	for f: Array in far:
		print("[items] %s: lighter from %.1f tiles, far kind from %.1f" % [f[0], f[1], f[2]])
	print("[items] submitted: %d instances, %d triangles, %d draw calls; by stage %s" % [total, tris, draws, by_stage])

	check(total > 0, "the backdrop draws items")
	if limited and packed and icons:
		check(int(by_stage.get("far card", 0)) > 0 and models > 0, "%s: models in the middle, cards further out: %s" % [detail, by_stage])
	if icons:
		check(blocks.is_empty(), "no item is a plain block: %s" % [blocks])
	else:
		print("NOT RUN: cards, blocks and stand-ins (no Factorio install: no item icons)")
	check(hidden == 0, "no kind stayed hidden while its card could show: %d kind-frames" % hidden)
	check(statics.get("near_look") == true, "the menu draws items as near the player")
	for f: Array in far:
		check(is_inf(float(f[1])) != limited, "%s: no lighter kinds by distance: %.1f, %.1f" % f)
	check(int(by_stage.get("far box", 0)) == 0, "no item is a far box: %s" % [by_stage])
	if packed:
		check(models > 0, "with a pack: models drawn (%d kinds)" % models)
	else:
		print("NOT RUN: models and their stand-in cards (no --models-dir=)")
	# Geometry detail changed with the menu up: the items are chosen again.
	for to: String in ["light", "balanced", "full"]:
		Settings.hold("graphics", {"geometry_detail": to})
		bg._on_setting("graphics", "geometry_detail")
		for i in 180:
			await get_tree().process_frame
		var now := _stages(bg)
		var want: float = {"full": INF, "balanced": 40.0, "light": 30.0}[to] if icons else INF
		print("[items] switched to %s: reach %.0f, %s" % [to, statics.get("near_reach"), now])
		check(statics.get("near_reach") == want, "switched to %s: items' reach is %.0f" % [to, want])
		var shown := 0
		for n: int in now.values():
			shown += n
		check(shown > total * 9 / 10 and int(now.get("far box", 0)) == 0, "switched to %s: every item still drawn, none a far box: %s" % [to, now])
		if packed and icons:
			check((int(now.get("far card", 0)) > 0) == (to != "full") and int(now.get("model", 0)) > 0, "switched to %s: cards further out only where limited: %s" % [to, now])
	remove_child(bg)
	check(statics.get("near_look") == near_was and statics.get("near_reach") == reach_was and ItemModels.lod2_mode == lod2_was,
		"leaving the menu puts a game's item distances back")
	bg.queue_free()
	await get_tree().process_frame
	# --menu-backdrop-items=far: as before.
	var menu_statics: Script = MenuBackground
	menu_statics.set("items_far", true)
	bg = MenuBackground.new()
	add_child(bg)
	check(statics.get("near_look") == false and statics.get("lod_share") == 0.5, "=far: items turn into far kinds as before")
	remove_child(bg)
	check(statics.get("lod_share") == 1.0, "=far: leaving puts a game's distances back")
	bg.queue_free()
	menu_statics.set("items_far", false)
	await get_tree().process_frame
	print("menu_backdrop_items_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)


static func _cards_of(node: Node, out: Array = []) -> Array:
	if node.get_script() == ItemCards:
		out.append(node)
	for c in node.get_children():
		_cards_of(c, out)
	return out


## The instances drawn, by the stage they are drawn at; their triangles and draw calls into `counted`.
static func _stages(bg: Node, counted := {}, blocks: Array = []) -> Dictionary:
	var by_stage := {}
	for cards: Node in _cards_of(bg):
		for key: int in cards._kinds:
			var mmi: MultiMeshInstance3D = cards._kinds[key]
			var n := mmi.multimesh.visible_instance_count
			if n < 0:
				n = mmi.multimesh.instance_count
			if n <= 0 or not mmi.visible or mmi.multimesh.mesh == null:
				continue
			var mesh: Mesh = mmi.multimesh.mesh
			var t := 0
			for s in mesh.get_surface_count():
				var arr := mesh.surface_get_arrays(s)
				var idx: Variant = arr[Mesh.ARRAY_INDEX]
				t += ((idx as PackedInt32Array).size() if idx != null and not (idx as PackedInt32Array).is_empty() else (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()) / 3
			counted["tris"] = int(counted.get("tris", 0)) + n * t
			counted["draws"] = int(counted.get("draws", 0)) + mesh.get_surface_count()
			var item := str(cards.protos.item_name(ItemCards.item_of(key)))
			var entry: Dictionary = cards._split_lods.get(key, {})
			var band := ItemCards.band_of(key)
			var stage := "model" if cards.turns(key) else "card"
			if not cards.turns(key) and (not ItemIcons.is_cached(item) or ItemIcons.texture_for(item) == null):
				stage = "block"
				blocks.append(item)
			if band == 2 and not entry.is_empty():
				var m := mesh.surface_get_material(0) as ShaderMaterial
				stage = "far card" if m != null and m.shader == ItemCards.CardShader else "far box"
			elif band == 1:
				stage = "lighter model"
			by_stage[stage] = int(by_stage.get(stage, 0)) + n
	return by_stage
