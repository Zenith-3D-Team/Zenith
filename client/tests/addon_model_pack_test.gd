extends Node
## Add-ons of models (addon.json "model_pack" and "recommends_for", docs/ADDONS.md): a models-only
## add-on loads without an entry, its models come and go with its switch (modded names with -, _
## and spaces too), its pack sits above the sprite cards and under the player's packs and keeps its
## place; recommendations match the world's mods only for add-ons that are off and unanswered, and
## the window's buttons do what they say.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> res://tests/addon_model_pack_test.tscn
## Prints "ADDON MODEL PACK FAILS: 0" when all pass; quits with 1 otherwise.

const AddonHost := preload("res://scripts/addons/addon_host.gd")
const AddonLoader := preload("res://scripts/addons/addon_loader.gd")
const AddonRecommend := preload("res://scripts/addons/addon_recommend.gd")
const PlaceholderCheck := preload("res://scripts/addons/placeholder_check.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const PipeCovers := preload("res://scripts/world/pipe_covers.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const TestEnv := preload("res://tests/test_env.gd")

## Stand-in modded prototypes (a ship, a vehicle, rolling stock, a pipe) with -, _ and spaces.
const NAMES := ["cargo-ship", "mining_drone", "Flare Stack", "ks power-pole_2", "my-mod pipe"]

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _ready() -> void:
	TestEnv.isolate("addon-model-pack-test")
	Settings.use_file("user://addon_model_pack_test.cfg")
	ModelPacks.configure(ProjectSettings.globalize_path("user://models"), [], [])
	await _run()
	await _real_addons()
	ModelPacks.set_addon_packs({})
	ModelPacks.configure("", [], [])
	TestEnv.clean()
	print("ADDON MODEL PACK FAILS: %d" % fails)
	get_tree().quit(1 if fails > 0 else 0)


func _write(path: String, data: PackedByteArray) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(data)
	f.close()


func _manifest(id: String, extra: Dictionary) -> PackedByteArray:
	var m := {"id": id, "name": "Models " + id, "version": "1.0.0", "api": 1, "model_pack": "models",
		"recommends_for": ["cargo-ships", "Mining_Drones"]}
	m.merge(extra, true)
	return JSON.stringify(m).to_utf8_buffer()


func _frames(n := 3) -> void:
	for i in n:
		await get_tree().process_frame


## Until the add-ons' packs are in (the built-in ones are checked on a worker first).
func _settled(host: Node) -> void:
	await _frames()
	var until := Time.get_ticks_msec() + 60000
	while (bool(host.get("_model_packs_pending")) or not ModelPacks.is_ready() or ModelLibrary._pending_apply_packs) \
			and Time.get_ticks_msec() < until:
		await get_tree().process_frame


func _run() -> void:
	var model := FileAccess.get_file_as_bytes(ProjectSettings.globalize_path("res://assets/models/packs/wube3dp/wooden-chest.glb"))
	check(model.size() > 1000, "the fixture model was read")
	var root := ProjectSettings.globalize_path("user://fixtures")
	var dir := root.path_join("fixture-ships")
	_write(dir.path_join("addon.json"), _manifest("fixture-ships", {}))
	_write(dir.path_join("models/pack.json"), JSON.stringify({"name": "Fixture ships", "version": "1.0"}).to_utf8_buffer())
	for n: String in NAMES:
		_write(dir.path_join("models/%s.glb" % n), model)
	_write(root.path_join("broken-missing/addon.json"), _manifest("broken-missing", {}))
	_write(root.path_join("broken-outside/addon.json"), _manifest("broken-outside", {"model_pack": "../fixture-ships/models"}))
	_write(root.path_join("broken-empty/addon.json"), _manifest("broken-empty", {"model_pack": ""}))
	var zip := ZIPPacker.new()
	zip.open(root.path_join("fixture-zipped_1.0.0.zip"))
	for pair: Array in [["fixture-zipped/addon.json", _manifest("fixture-zipped", {"recommends_for": ["warehousing"]})],
			["fixture-zipped/models/warehouse-basic.glb", model]]:
		zip.start_file(pair[0])
		zip.write_file(pair[1])
		zip.close_file()
	zip.close()

	AddonLoader.cache_root = "user://addons-cache"
	var found := {}
	for m: Dictionary in AddonLoader.scan([[root, "test"]]):
		found[m["id"]] = m
	check(bool(found["fixture-ships"]["ok"]), "a models-only add-on loads without an entry: %s" % found["fixture-ships"]["problem"])
	check(found["fixture-ships"]["recommends_for"] == ["cargo-ships", "Mining_Drones"], "recommends_for is read")
	check(bool(found["fixture-zipped"]["ok"]), "a zipped one too: %s" % found["fixture-zipped"]["problem"])
	check(str(found["broken-missing"]["problem"]).contains("missing"), "a missing model folder is said")
	check(str(found["broken-outside"]["problem"]).contains("inside"), "a model folder outside the add-on is refused")
	check(str(found["broken-empty"]["problem"]).contains("entry"), "no model_pack and no entry is still refused")

	var host := AddonHost.new()
	host.autoload = false
	add_child(host)
	host.load_all([[root, "test"]])
	await _frames()
	check(ModelPacks.pack("addon:fixture-ships").is_empty(), "an add-on off gives no models")

	# Recommendations.
	var mods := {"base": "2.1.0", "cargo-ships": "1.0.0", "warehousing": "0.5.0"}
	var offers := AddonRecommend.matches(host.addons, mods, [], {})
	var ids: Array = offers.map(func(o: Dictionary) -> String: return o["id"])
	ids.sort()
	check(ids == ["fixture-ships", "fixture-zipped"], "off add-ons for the world's mods are offered: %s" % [ids])
	check(AddonRecommend.matches(host.addons, {"base": "2.1.0"}, [], {}).is_empty(), "no matching mod, nothing")
	check(AddonRecommend.matches(host.addons, mods, ["fixture-ships"], {"fixture-zipped": true}).is_empty(),
		"answered ones aren't offered")
	check(not AddonRecommend.allowed(PackedStringArray(), "", true, true), "headless runs show none")
	check(not AddonRecommend.allowed(PackedStringArray(["--settings-file=x"]), "", true, false), "test and bench runs show none")
	check(not AddonRecommend.allowed(PackedStringArray(), "", false, false), "the setting off shows none")
	check(not AddonRecommend.allowed(PackedStringArray(), "off", true, false), "--addon-recommend=off shows none")
	check(AddonRecommend.allowed(PackedStringArray(), "", true, false), "a player's run does")

	var rec: RefCounted = host.get("_recommend")
	await _placeholders(host, rec)
	rec.call("show_for", offers)
	check(rec.get("window") != null and AddonRecommend.window_open, "the window shows")
	(rec.get("window") as Control).find_child("addon-recommend-later", true, false).emit_signal("pressed")
	await _frames()
	check(rec.get("window") == null and not AddonRecommend.window_open, "Not now closes it")
	check(not AddonLoader.enabled(host.find("fixture-ships")), "Not now switches nothing on")
	check(AddonRecommend.done_ids().is_empty(), "Not now isn't kept for the next start")
	# "Don't ask again" with "Not now": kept, and still nothing switched on.
	rec.call("show_for", offers)
	((rec.get("window") as Control).find_child("addon-recommend-never", true, false) as BaseButton).button_pressed = true
	(rec.get("window") as Control).find_child("addon-recommend-later", true, false).emit_signal("pressed")
	await _frames()
	check(AddonRecommend.done_ids().has("fixture-ships") and not AddonLoader.enabled(host.find("fixture-ships")),
		"Don't ask again is kept and switches nothing on")
	check(AddonRecommend.matches(host.addons, mods, AddonRecommend.done_ids(), {}).is_empty(), "and isn't offered again")
	Settings.set_value("interface", "addon_recommend_done", [])
	rec.call("show_for", offers)
	(rec.get("window") as Control).find_child("addon-recommend-enable", true, false).emit_signal("pressed")
	await _settled(host)
	check(AddonLoader.enabled(host.find("fixture-ships")) and host.find("fixture-ships").has("node"), "Enable switches it on")
	check(AddonRecommend.done_ids().has("fixture-ships"), "and the answer is kept")
	check(AddonRecommend.matches(host.addons, mods, [], {}).is_empty(), "an add-on on isn't offered")

	# The models.
	check(not ModelPacks.pack("addon:fixture-ships").is_empty(), "its models are a pack")
	check(not ModelPacks.pack("addon:fixture-zipped").is_empty(), "the zipped one's too")
	var order: Array = ModelPacks.active().map(func(p: Dictionary) -> String: return str(p["id"]))
	check(order.find("addon:fixture-ships") < order.find(ModelPacks.FACTORIO_ID)
		and order.find("addon:fixture-ships") > order.find(ModelPacks.LAST_ID),
		"above the sprite cards, under the packs already there: %s" % [order])
	for n: String in NAMES:
		check(ModelPacks.find(n, true).ends_with(n + ".glb"), "%s is found" % n)
		check(ModelLibrary.mesh_for(n) != null, "%s has a mesh" % n)
	for name: String in ModelLibrary.entity_models("my-mod pipe", "pipe", {"pc": 5}):
		if name == "my-mod pipe":
			check(ModelLibrary.mesh_for(name) != null, "a modded pipe's shape falls back to its model")
	check(ModelLibrary.entity_models("my-mod pipe", "pipe", {"pc": 5}).has("my-mod pipe"), "and the pipe asks for it")

	# The rollback switch (--addon-models=off).
	ModelPacks.addon_models_on = false
	check(host.model_pack_dirs().is_empty(), "--addon-models=off: no add-on's models")
	ModelPacks.addon_models_on = true

	# The player's place for it, kept while it is off.
	var saved: Array = (Settings.get_value("model_packs", "order") as Array).duplicate()
	saved.erase("addon:fixture-ships")
	saved.insert(0, "addon:fixture-ships")
	Settings.set_value("model_packs", "order", saved)
	ModelLibrary.apply_packs()
	check(str(ModelPacks.active()[0]["id"]) == "addon:fixture-ships", "the player's order wins")
	host.set_enabled("fixture-ships", false)
	await _settled(host)
	check(ModelPacks.pack("addon:fixture-ships").is_empty() and ModelLibrary.mesh_for("cargo-ship") == null,
		"switched off, its models are gone")
	check((Settings.get_value("model_packs", "order") as Array).find("addon:fixture-ships") == 0, "its place is kept")
	host.set_enabled("fixture-ships", true)
	await _settled(host)
	check(str(ModelPacks.active()[0]["id"]) == "addon:fixture-ships", "and it comes back there")
	await _off_and_on(host)
	host.set_enabled("fixture-ships", false)
	host.set_enabled("fixture-zipped", false)
	await _settled(host)
	host.queue_free()
	await _frames()
	await _look_pack(model)
	await _cozy_lamp(model)
	await _hidden_packs(model)


## main.gd's part: the packs follow the look in use (here `look`, with no look registered).
class FakeMain:
	extends Node
	var look := "factorio"

	func _sync_look_packs(_id := "") -> void:
		preload("res://scripts/world/model_library.gd").sync_look_packs(look, {})

	func _process(_delta: float) -> void:
		var lib := preload("res://scripts/world/model_library.gd")
		if lib._pending_apply_packs and lib.ModelPacks.is_ready():
			lib._pending_apply_packs = false
			lib.apply_packs()


## The electric drill's status lamp is on the Cozy model's control panel, from the add-on's models and an older Cozy.zip.
func _cozy_lamp(model: PackedByteArray) -> void:
	var lights: GDScript = load("res://scripts/world/signal_lights.gd")
	var proto: RefCounted = load("res://scripts/world/protos.gd").new()
	proto.add_entities([[8, "electric-mining-drill", "mining-drill", -1.5, -1.5, 1.5, 1.5, 90, 90, 40, 3, 3]])
	var root := ProjectSettings.globalize_path("user://lamp-addons")
	_write(root.path_join("cozy-shaders/addon.json"), _manifest("cozy-shaders", {"recommends_for": []}))
	_write(root.path_join("cozy-shaders/models/electric-mining-drill.glb"), model)
	_write(root.path_join("cozy-shaders/models/pack.json"), JSON.stringify({"name": "Cozy", "look": "cozy-shaders/cozy"}).to_utf8_buffer())
	var fake := FakeMain.new()
	fake.look = "cozy-shaders/cozy"
	add_child(fake)
	var host := AddonHost.new()
	host.autoload = false
	host.main = fake
	add_child(host)
	host.load_all([[root, "test"]])
	host.set_enabled("cozy-shaders", true)
	await _settled(host)
	var drawn := str(ModelLibrary.drawing_pack("electric-mining-drill", "mining-drill", {}, 0).get("id", ""))
	var north: Vector3 = lights.machine_lamp(proto.entity(8), 0, {}, Vector3.ZERO)
	var east: Vector3 = lights.machine_lamp(proto.entity(8), 4, {}, Vector3.ZERO)
	var panel := AABB(Vector3(-0.3, 1.6, 0.6), Vector3(0.6, 0.2, 0.4))
	check(drawn == "addon:cozy-shaders" and panel.has_point(north), "Cozy's drill lamp is on its panel: %s (%s)" % [north, drawn])
	check(is_equal_approx(east.x, -north.z) and is_equal_approx(east.z, north.x), "and turns with it: %s" % east)
	check(lights.MACHINE_LAMPS.get("zip:Cozy.zip") == lights.MACHINE_LAMPS.get("addon:cozy-shaders"), "an older Cozy.zip's too")
	host.set_enabled("cozy-shaders", false)
	await _settled(host)
	host.queue_free()
	fake.queue_free()
	await _frames()


## An add-on whose pack.json names a look (Cozy): its models are on under that look alone, however the add-on was
## switched on, and of it and an older zip of the same pack in the models folder the newer is used.
func _look_pack(model: PackedByteArray) -> void:
	Settings.use_file("user://addon_look_pack_test.cfg")
	Settings.set_value("graphics", "look_packs", true)
	var root := ProjectSettings.globalize_path("user://look-addons")
	var dir := root.path_join("fixture-cozy")
	_write(dir.path_join("addon.json"), _manifest("fixture-cozy", {"recommends_for": []}))
	_write(dir.path_join("models/pack.json"), JSON.stringify({"name": "Fixture look", "version": "1.1.1",
		"look": "fixture-cozy/cozy"}).to_utf8_buffer())
	_write(dir.path_join("models/wooden-chest.glb"), model)
	var models := ProjectSettings.globalize_path("user://look-models")
	DirAccess.make_dir_recursive_absolute(models)
	ModelPacks.configure(models, [], [])
	var fake := FakeMain.new()
	add_child(fake)
	var host := AddonHost.new()
	host.autoload = false
	host.main = fake
	add_child(host)
	host.load_all([[root, "test"]])
	var id := "addon:fixture-cozy"
	host.set_enabled("fixture-cozy", true)
	await _settled(host)
	check(_found(id) and not _in_use(id), "switched on under another look: its pack is off")
	fake.look = "fixture-cozy/cozy"
	fake._sync_look_packs()
	await _settled(host)
	check(_in_use(id), "under its look: on")
	fake.look = "factorio"
	fake._sync_look_packs()
	await _settled(host)
	check(not _in_use(id), "back under Factorio's: off")
	host.set_enabled("fixture-cozy", false)
	await _settled(host)
	fake.look = "fixture-cozy/cozy"
	host.set_enabled("fixture-cozy", true)
	await _settled(host)
	check(_in_use(id), "switched on while its look is in use: on at once")

	# An older download's Cozy.zip still in the models folder.
	for pair: Array in [["1.0.0", id, "zip:Fixture look.zip"], ["2.0.0", "zip:Fixture look.zip", id], ["1.1.1", id, "zip:Fixture look.zip"]]:
		var zip := ZIPPacker.new()
		zip.open(models.path_join("Fixture look.zip"))
		for file: Array in [["pack.json", JSON.stringify({"name": "Fixture look", "version": pair[0], "look": "fixture-cozy/cozy"}).to_utf8_buffer()],
				["wooden-chest.glb", model]]:
			zip.start_file(file[0])
			zip.write_file(file[1])
			zip.close_file()
		zip.close()
		ModelLibrary.apply_packs()
		await _settled(host)
		fake._sync_look_packs()
		await _settled(host)
		check(_in_use(pair[1]) and not _in_use(pair[2]) and _found(pair[2]),
			"zip %s beside the add-on's 1.1.1: %s drawn alone (in use: %s)" % [pair[0], pair[1],
				ModelPacks.active().map(func(p: Dictionary) -> String: return str(p["id"]))])
		DirAccess.remove_absolute(models.path_join("Fixture look.zip"))
		ModelLibrary.apply_packs()
		await _settled(host)
	host.set_enabled("fixture-cozy", false)
	await _settled(host)
	host.queue_free()
	fake.queue_free()
	await _frames()


## An add-on's pack switched off comes back when it is switched on again: in the Model packs window, and with its
## look. One whose add-on is off meanwhile stays among those off.
func _off_and_on(host: Node) -> void:
	var id := "addon:fixture-ships"
	var other := "addon:fixture-zipped"
	var win: Control = load("res://scripts/menu/model_packs_window.gd").new()
	add_child(win)
	await _frames()
	win.call("set_pack_on", other, false)
	await _settled(host)
	host.set_enabled("fixture-zipped", false)
	await _settled(host)
	win.call("_refresh")
	for on: bool in [false, true, false, true]:
		win.call("set_pack_on", id, on)
		await _settled(host)
		check(_in_use(id) == on and _saved_off().has(id) != on, "the window's switch: its pack is %s (in use %s, saved off %s)" % ["on" if on else "off", _in_use(id), _saved_off()])
		check((ModelLibrary.mesh_for("cargo-ship") != null) == on, "and its models %s" % ["are back" if on else "are gone"])
		check(_saved_off().has(other), "a pack whose add-on is off stays off (saved off %s)" % [_saved_off()])
	win.queue_free()
	await _frames()
	host.set_enabled("fixture-zipped", true)
	await _settled(host)
	check(not _in_use(other) and _saved_off().has(other), "and is off still when its add-on comes back")

	# Paired with a look: off with another one, back with its own.
	var follow: Variant = Settings.get_value("graphics", "look_packs")
	Settings.set_value("graphics", "look_packs", true)
	for step: Array in [["factorio", false], ["fixture/look", true], ["factorio", false], ["fixture/look", true]]:
		ModelLibrary.sync_look_packs(step[0], {"fixture/look": "Fixture ships"})
		await _settled(host)
		check(_in_use(id) == step[1] and _saved_off().has(id) != step[1],
			"look %s: its pack is %s (in use %s, saved off %s)" % [step[0], "on" if step[1] else "off", _in_use(id), _saved_off()])
	Settings.set_value("graphics", "look_packs", follow)
	ModelPacks.set_look_pack_ids([] as Array[String])


## There, on or off (ModelPacks.pack() gives only the ones on).
func _found(id: String) -> bool:
	return ModelPacks.packs.any(func(p: Dictionary) -> bool: return str(p["id"]) == id)


func _in_use(id: String) -> bool:
	return ModelPacks.active().any(func(p: Dictionary) -> bool: return str(p["id"]) == id)


func _saved_off() -> Array:
	return Settings.get_value("model_packs", "off")


## The placeholder packs' data file, and the window's download offers (never the network: the
## browser call is replaced).
func _placeholders(host: Node, rec: RefCounted) -> void:
	var packs := AddonRecommend.placeholder_packs()
	check(packs.size() == 8, "the placeholder list is read: %d" % packs.size())
	for p: Dictionary in packs:
		var id := str(p["id"])
		check(str(p["name"]).ends_with(" Models (placeholder)"), "%s is named a placeholder" % id)
		check(p.get("mod_titles", []).size() == p["mods"].size(), "%s titles every mod" % id)
		check(REAL.values().any(func(r: Array) -> bool: return r[0] == p["mods"]), "%s: the mods of its pack" % id)
		check(p["mod_urls"].size() == p["mods"].size() and p["mod_authors"].size() == p["mods"].size(),
			"%s credits every mod" % id)
		check(p["download_url"] == "https://github.com/Zenith-3D-Team/Zenith-Mod-Models/releases/latest", "%s: the page of their one repository" % id)
	var world := {"base": "2.1", "Aircraft": "1", "KS_Power": "1"}
	check(AddonRecommend.downloads(host.addons, world, [], {}, packs, "on").is_empty(),
		"unpublished packs are never offered to players")
	var forced := AddonRecommend.downloads(host.addons, world, [], {}, packs, "all")
	check(forced.size() == 2 and forced[0]["authors"] == ["Thomasnotused (copyright Stifling_Bossness)"], "=all offers them, credited: %s" % [forced])
	check(AddonRecommend.downloads(host.addons, world, [], {}, packs, "off").is_empty(), "=off offers none")
	var one: Dictionary = (packs[3] as Dictionary).duplicate(true)
	one["published"] = true
	check(AddonRecommend.downloads(host.addons, world, [], {}, [one], "on").size() == 1, "a published one is offered")
	check(AddonRecommend.downloads(host.addons, {"base": "2.1"}, [], {}, [one], "on").is_empty(), "not without its mod")
	check(AddonRecommend.downloads(host.addons, world, ["aircraft-models"], {}, [one], "on").is_empty(),
		"Don't ask again covers it")
	check(AddonRecommend.downloads([{"id": "aircraft-models"}], world, [], {}, [one], "on").is_empty(),
		"installed: nothing to download")
	var bad: Dictionary = one.duplicate(true)
	bad["download_url"] = "file:///C:/x.exe"
	check(AddonRecommend.downloads(host.addons, world, [], {}, [bad], "on").is_empty(), "only https pages")
	var named := AddonRecommend.matches(host.addons, {"cargo-ships": "1"}, [], {}, ["fixture-ships"])
	check(named.size() == 1 and str(named[0]["name"]).ends_with("(placeholder)"), "an installed one says placeholder")

	var opened: Array = []
	var real := AddonRecommend.open_url
	AddonRecommend.open_url = func(url: String) -> void: opened.append(url)
	var offers := AddonRecommend.downloads(host.addons, world, [], {}, [one], "on")
	rec.call("show_for", offers)
	var win := rec.get("window") as Control
	check(win != null and win.find_child("addon-recommend-enable", true, false) == null, "nothing to Enable")
	check(win.find_child("addon-placeholder-note", true, false) != null, "it says they are unofficial")
	check(opened.is_empty(), "no page is opened by showing the window")
	win.find_child("addon-download-aircraft-models", true, false).emit_signal("pressed")
	win.find_child("addon-modpage-aircraft-models", true, false).emit_signal("pressed")
	check(opened == [one["download_url"], "https://mods.factorio.com/mod/Aircraft"], "clicks open the pages: %s" % [opened])
	win.find_child("addon-recommend-later", true, false).emit_signal("pressed")
	await _frames()
	check(AddonRecommend.done_ids().is_empty(), "Not now isn't kept")
	await _out_or_not(host)
	AddonRecommend.open_url = real
	await _long_offers(host, rec, packs)


## A stand-in for GitHub: answers everything with `code` and `body`, to this computer only.
class Site extends Node:
	var code := 200
	var body := ""
	var asked := 0
	var port := 0
	var _tcp := TCPServer.new()
	var _open: Array = []

	func _ready() -> void:
		for p in range(35700, 35800):
			if _tcp.listen(p, "127.0.0.1") == OK:
				port = p
				return

	func _process(_delta: float) -> void:
		while _tcp.is_connection_available():
			_open.append(_tcp.take_connection())
		for peer: StreamPeerTCP in _open.duplicate():
			peer.poll()
			if peer.get_available_bytes() > 0 and peer.get_utf8_string(peer.get_available_bytes()).contains("GET "):
				asked += 1
				var bytes := body.to_utf8_buffer()
				peer.put_data(("HTTP/1.1 %d X\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % [code, bytes.size()]).to_utf8_buffer() + bytes)
				peer.disconnect_from_host()
				_open.erase(peer)


## Which packs are out, as GitHub says (placeholder_check.gd): offered when released, and quiet when they aren't, the
## repository is private, there is no connection, or the player doesn't let Zenith ask.
func _out_or_not(host: Node) -> void:
	var site := Site.new()
	add_child(site)
	var world := {"base": "2.1", "Flare Stack": "1", "KS_Power": "1"}
	var release := JSON.stringify({"tag_name": "v1", "assets": [{"name": "flare-stack-models_0.2.0.zip"}, {"name": "cargo-ships-models_0.3.0.zip"},
		{"name": "ks-power-models.txt"}, {"name": "ks-power-models_x.zip"}, 5]})
	var here := "http://127.0.0.1:%d/latest" % site.port
	var shown := func(rec: RefCounted) -> Array:
		var win := rec.get("window") as Control
		return [] if win == null else win.find_children("addon-download-*", "", true, false).map(func(b: Node) -> String: return str(b.name).trim_prefix("addon-download-"))

	var rec: RefCounted = await _look(host, world, here, false)
	check(site.asked == 0 and rec.get("window") == null, "not allowed: nothing is asked and nothing shown (asked %d)" % site.asked)
	check(not PlaceholderCheck.allowed(), "a run without a window never asks")

	for quiet: Array in [["no repository, or a private one", 404, "{}"], ["GitHub's limit", 403, release], ["an answer that makes no sense", 200, "<html>"],
			["a release without zips", 200, '{"assets": []}'], ["one with nothing in it", 200, "{}"], ["a release without packs for this world", 200, '{"assets": [{"name": "cargo-ships-models_0.3.0.zip"}]}']]:
		site.asked = 0
		site.code = quiet[1]
		site.body = quiet[2]
		rec = await _look(host, world, here)
		check(site.asked == 1 and rec.get("window") == null, "%s: asked once, nothing shown (asked %d)" % [quiet[0], site.asked])
	rec = await _look(host, world, "http://127.0.0.1:9/latest")
	check(rec.get("window") == null and not rec.get("_check").known, "no connection: nothing shown")
	rec = await _look(host, {"base": "2.1", "cargo-ships": "1"}, "http://127.0.0.1:9/latest", true, [host.find("fixture-ships")])
	check(rec.get("window") != null and (rec.get("window") as Control).find_child("addon-offer-fixture-ships", true, false) != null, "no connection: an add-on that is there is offered all the same")
	rec.call("close")

	site.asked = 0
	site.code = 200
	site.body = release
	rec = await _look(host, {"base": "2.1", "space-age": "2.1"}, here)
	check(site.asked == 0, "a world with none of these mods asks nothing")
	rec = await _look(host, world, here, true, [{"id": "flare-stack-models", "ok": false}, {"id": "ks-power-models", "ok": false}])
	check(site.asked == 0, "nor one whose packs are all installed")
	rec = await _look(host, world, here)
	check(site.asked == 1 and shown.call(rec) == ["flare-stack-models"], "released: only the pack that is in the release is offered: %s" % [shown.call(rec)])
	var opened: Array = []
	AddonRecommend.open_url = func(url: String) -> void: opened.append(url)
	(rec.get("window") as Control).find_child("addon-download-flare-stack-models", true, false).emit_signal("pressed")
	check(opened == ["https://github.com/Zenith-3D-Team/Zenith-Mod-Models/releases/latest"], "Download opens the page of the one repository: %s" % [opened])
	rec.call("close")
	await _frames()
	rec.call("offer", world, "on")
	check(site.asked == 1 and shown.call(rec) == ["flare-stack-models"], "another world in the same run isn't asked for again")
	rec.call("close")

	# The game ends while GitHub is asked: the answer is kept, and no window comes.
	rec = _new_look(host, here, true, [])
	rec.call("offer", world, "on")
	check(rec.get("_waiting"), "it waits for the answer")
	rec.call("close")
	await _answer_of(rec)
	check(not rec.get("_asked") and rec.get("window") == null and rec.get("_check").known, "the game ended meanwhile: no window")

	# A Zenith made after the first release knows it without asking.
	var known: Array = AddonRecommend.placeholder_packs()
	for p: Dictionary in known:
		p["published"] = true
	rec = await _look(host, world, here, false)
	check(shown.call(rec) == ["flare-stack-models", "ks-power-models"], "published: offered without asking: %s" % [shown.call(rec)])
	rec.call("close")
	site.code = 404
	rec = await _look(host, world, here)
	check(rec.get("window") == null, "but not when GitHub says the repository is gone")
	for p: Dictionary in known:
		p["published"] = false
	await _frames()
	site.queue_free()


## A recommender of its own for this world, after GitHub's answer when it asks. `there`: the add-ons that are installed.
func _look(host: Node, world: Dictionary, url: String, may := true, there: Array = []) -> RefCounted:
	var rec := _new_look(host, url, may, there)
	rec.call("offer", world, "on")
	if rec.get("_check") != null:
		await _answer_of(rec)
		if rec.get("_asked"):  # as tick() does then
			rec.call("offer", world, "on")
	return rec


func _new_look(host: Node, url: String, may: bool, there: Array) -> RefCounted:
	var stand_in := StandIn.new()
	stand_in.addons = there
	stand_in.ui_root = host.ui_root
	add_child(stand_in)
	var rec := AddonRecommend.new()
	rec.setup(stand_in)
	rec.may_ask = func() -> bool: return may
	rec.ask_at = url
	return rec


func _answer_of(rec: RefCounted) -> void:
	var until := Time.get_ticks_msec() + 12000
	while rec.get("_check").busy and Time.get_ticks_msec() < until:
		await get_tree().process_frame
	check(not rec.get("_check").busy, "the answer came or was given up")


## What addon_recommend.gd uses of the add-on host.
class StandIn extends Node:
	var addons: Array = []
	var ui_root: Control

	func windows_changed() -> void:
		pass


## Every pack offered at once: the list scrolls and the answers stay on the screen; titles as the
## portal's; a button for each author's mod page; a download's "Don't ask again" keeps only itself.
func _long_offers(host: Node, rec: RefCounted, packs: Array) -> void:
	var world := {}
	for p: Dictionary in packs:
		for mod: String in p["mods"]:
			world[mod] = "1"
	var offers := AddonRecommend.downloads(host.addons, world, [], {}, packs, "all")
	check(offers.size() == packs.size(), "every pack offered: %d" % offers.size())
	check(offers[0]["titles"] == ["Cargo Ships"] and offers[0]["pages"].size() == 2,
		"four Cargo Ships mods are one title, a page for each author: %s" % [offers[0]])
	check(offers[1]["titles"] == ["Fluid Must Flow"], "titles as the portal's: %s" % [offers[1]["titles"]])
	var root: Control = host.ui_root
	root.set_anchors_preset(Control.PRESET_TOP_LEFT)
	root.size = Vector2(1600, 500)
	rec.call("show_for", offers)
	await _frames(6)
	var win := rec.get("window") as Control
	var scroll := win.find_child("addon-recommend-scroll", true, false) as ScrollContainer
	var later := win.find_child("addon-recommend-later", true, false) as Control
	check(scroll != null and scroll.get_child(0).size.y > scroll.size.y, "a long list scrolls")
	check(later.get_global_rect().end.y <= 500.0 and win.get_global_rect().end.y <= 500.0,
		"the answers stay on the screen: %s" % [win.get_global_rect()])
	check(win.find_child("addon-modpage-aircraft-models", true, false) != null
		and win.find_child("addon-modpage-aircraft-models-2", true, false) != null, "both Aircraft mods have a button")
	later.emit_signal("pressed")
	await _frames()
	await _fit_settles(rec, offers, root)
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# "Don't ask again" on a download, then installed: still offered to Enable.
	rec.set("_later", {})
	rec.call("answer", [{"id": "fixture-ships", "download": true}], false, true)
	var ids: Array = AddonRecommend.matches(host.addons, {"cargo-ships": "1"}, AddonRecommend.done_ids(),
		rec.get("_later")).map(func(o: Dictionary) -> String: return o["id"])
	check(ids.has("fixture-ships"), "installed after a refused download, Enable is still offered: %s" % [ids])
	var one: Dictionary = (packs[3] as Dictionary).duplicate(true)
	one["id"] = "not-installed"
	check(AddonRecommend.downloads(host.addons, world, ["download:not-installed"], {}, [one], "all").is_empty(),
		"and the download isn't offered again")
	Settings.set_value("interface", "addon_recommend_done", [])
	rec.set("_later", {})

	# A pack's "no_pipe_covers": none on those prototypes, the rest as before.
	var info := {"id": "no-such", "info": {"no_pipe_covers": ["ship-loading-pump"]}}
	check(PipeCovers.model_for(info, "ship-loading-pump") == "", "no_pipe_covers: no cover on it")
	var folder := ProjectSettings.globalize_path("user://covers-pack")
	_write(folder.path_join("pack.json"), JSON.stringify({"name": "c", "no_pipe_covers": ["Ship-Loading-Pump"]}).to_utf8_buffer())
	check(ModelPacks._read_info(folder, 0).get("no_pipe_covers") == ["ship-loading-pump"], "read from pack.json")
	_write(folder.path_join("pipe-cover.glb"), FileAccess.get_file_as_bytes(
		ProjectSettings.globalize_path("res://assets/models/packs/wube3dp/wooden-chest.glb")))
	await _settled(host)  # (the add-ons started above: the host's own packs would come over these)
	ModelPacks.set_addon_packs({"covers": {"dir": folder, "name": "c"}})
	ModelLibrary.apply_packs()
	await _settled(host)
	var covered := ModelPacks.pack("addon:covers")
	check(not covered.is_empty() and PipeCovers.model_for(covered, "pump") != "", "other prototypes keep their covers")
	check(PipeCovers.model_for(covered, "ship-loading-pump") == "", "the named one has none")
	ModelPacks.set_addon_packs({})
	ModelLibrary.apply_packs()
	await _settled(host)


## At every screen height the list's size settles. A scrollbar that came and went changed the wrapping,
## and so the height, for ever: the client crashed as the window came up.
func _fit_settles(rec: RefCounted, offers: Array, root: Control) -> void:
	var unsettled: Array = []
	for height in range(600, 1500, 10):
		root.size = Vector2(1920, height)
		rec.call("show_for", offers)
		var scroll := (rec.get("window") as Control).find_child("addon-recommend-scroll", true, false) as ScrollContainer
		var list := scroll.get_child(0) as Control
		var changes := [0]
		list.minimum_size_changed.connect(func() -> void:
			changes[0] += 1
			if changes[0] == 50:  # cut every tie, or the test never gets its frame
				unsettled.append(height)
				for c: Dictionary in list.minimum_size_changed.get_connections():
					list.minimum_size_changed.disconnect(c["callable"]))
		await _frames(4)
		rec.call("close")
		await _frames(1)
	check(unsettled.is_empty(), "the list's size settles at every height, not: %s" % [unsettled])


## Zenith's own model add-ons, when they are about: ZENITH_ADDON_REPOS=<the clone of Zenith-Mod-Models, or the folder
## holding the Zenith-*-Models ones they are made in> (else skipped: they aren't in this repository). The prototype names and
## types are the ones Factorio 2.1 itself lists for each mod (prototypes.entity).
## repo -> [mods that ask for it, {prototype: type}, directions a rail-like or turned one is drawn with]
const REAL := {
	"Cargo-Ships": [["cargo-ships", "cargo-ships-graphics", "cargo-ships-oil-rig",
		"cargo-ships-floating-electric-pole"], {"bridge_gate": "gate", "bridge_base": "train-stop",
		"port": "train-stop", "buoy": "rail-signal", "chain_buoy": "rail-chain-signal",
		"invisible-chain-signal": "rail-chain-signal", "ship-loading-pump": "pump", "ship-unloading-pump": "pump",
		"invisible-rail": "straight-rail", "straight-waterway": "straight-rail",
		"legacy-invisible-rail": "legacy-straight-rail", "legacy-straight-waterway": "legacy-straight-rail",
		"half-diagonal-waterway": "half-diagonal-rail", "curved-waterway-a": "curved-rail-a",
		"curved-waterway-b": "curved-rail-b", "legacy-curved-waterway": "legacy-curved-rail", "boat": "cargo-wagon",
		"cargo_ship": "cargo-wagon", "indep-boat": "car", "oil_tanker": "fluid-wagon", "boat_engine": "locomotive",
		"cargo_ship_engine": "locomotive"}],
	"Fluid-Must-Flow": [["FluidMustFlow"], {"duct": "storage-tank", "duct-long": "storage-tank",
		"duct-small": "storage-tank", "duct-t-junction": "storage-tank", "duct-curve": "storage-tank",
		"duct-cross": "storage-tank", "duct-underground": "pipe-to-ground", "non-return-duct": "pump",
		"duct-intake": "pump", "duct-exhaust": "pump"}],
	"Flare-Stack": [["Flare Stack"], {"flare-stack": "furnace", "incinerator": "furnace",
		"electric-incinerator": "furnace"}],
	"Aircraft": [["Aircraft", "Aircraft-space-age"], {"gunship": "car", "cargo-plane": "car", "jet": "car",
		"flying-fortress": "car"}],
	"KS-Power": [["KS_Power"], {"wind-turbine-2": "electric-energy-interface", "burner-generator": "burner-generator",
		"big-burner-generator": "burner-generator", "petroleum-generator": "generator", "oil-steam-boiler": "boiler"}],
	"Mining-Drones": [["Mining_Drones"], {"mining-depot": "assembling-machine"}],
	"Helicopter": [["HelicopterRevival"], {"helicopter": "car", "scout-helicopter": "car",
		"helicopter-pad": "simple-entity-with-force", "heli-pad-entity": "simple-entity-with-force"}],
	# The last three are helpers the mod keeps out of sight: a crumb each, or Zenith would show their icons.
	"Krastorio-2": [["Krastorio2"], {"kr-spaceship-reactor": "electric-energy-interface",
		"kr-spaceship-research-computer": "lab", "kr-spaceship-material-fabricator-1": "assembling-machine",
		"kr-spaceship-material-fabricator-2": "assembling-machine", "kr-shelter-container": "container",
		"kr-inactive-shelter": "simple-entity-with-owner", "kr-wind-turbine": "solar-panel", "kr-crusher": "furnace",
		"kr-greenhouse": "assembling-machine", "kr-sentinel": "radar", "kr-loader": "loader-1x1",
		"kr-fast-loader": "loader-1x1", "kr-express-loader": "loader-1x1", "kr-advanced-loader": "loader-1x1",
		"kr-superior-loader": "loader-1x1", "kr-strongbox": "container",
		"kr-passive-provider-strongbox": "logistic-container", "kr-storage-strongbox": "logistic-container",
		"kr-active-provider-strongbox": "logistic-container", "kr-requester-strongbox": "logistic-container",
		"kr-buffer-strongbox": "logistic-container", "kr-warehouse": "container",
		"kr-passive-provider-warehouse": "logistic-container", "kr-storage-warehouse": "logistic-container",
		"kr-active-provider-warehouse": "logistic-container", "kr-requester-warehouse": "logistic-container",
		"kr-buffer-warehouse": "logistic-container", "kr-wind-turbine-collision": "simple-entity",
		"kr-shelter": "electric-energy-interface", "kr-shelter-light": "lamp"}],
}
const HELI_PARTS := ["heli-entity", "heli-body-entity", "heli-shadow-entity", "rotor-entity", "rotor-shadow-entity",
	"heli-burner-entity", "heli-floodlight-entity", "heli-flying-collision-entity",
	"heli-landed-collision-end-entity", "heli-landed-collision-side-entity"]


## Every prototype `repo` should draw: the list above, and the ones made in numbers.
func _real_names(repo: String) -> Dictionary:
	var out: Dictionary = (REAL[repo][1] as Dictionary).duplicate()
	if repo == "Aircraft":
		for n: String in (REAL[repo][1] as Dictionary):
			for more: String in ["-flying", "-carbon-fiber", "-carbon-fiber-flying"]:
				out[n + more] = "car"
	if repo == "Mining-Drones":
		for ore: String in ["coal", "copper-ore", "iron-ore", "stone", "uranium-ore", "calcite", "tungsten-ore",
				"scrap"]:
			for i in range(1, 21):
				out["%smining-drone%d" % [ore, i]] = "unit"
			out["mining-drone-attack-proxy-new" + ore] = "unit"
		out["mining-drone"] = "unit"
	if repo == "Helicopter":
		for prefix: String in ["", "scout-"]:
			for part: String in HELI_PARTS:
				out[prefix + part + "-_-"] = "car"
	return out


var _repo_root := ""


func _folder(repo: String) -> String:
	var pack := _repo_root.path_join("packs/%s-models" % repo.to_lower())
	return pack if DirAccess.dir_exists_absolute(pack) else _repo_root.path_join("Zenith-%s-Models" % repo)


func _real_addons() -> void:
	_repo_root = OS.get_environment("ZENITH_ADDON_REPOS").replace("\\", "/")
	if _repo_root == "":
		print("addon_model_pack_test: ZENITH_ADDON_REPOS not set, the real add-ons are not checked")
		return
	Settings.set_value("interface", "addon_recommend_done", [])
	Settings.set_value("model_packs", "order", [])
	Settings.set_value("model_packs", "off", [])
	var where: Array = []
	for repo: String in REAL:
		where.append([_folder(repo), "test"])
	var host := AddonHost.new()
	host.autoload = false
	add_child(host)
	host.load_all(where)
	await _settled(host)
	check(host.addons.size() == REAL.size(), "every add-on folder is found: %d" % host.addons.size())
	var id_of := {}
	for m: Dictionary in host.addons:
		check(bool(m["ok"]), "%s loads: %s" % [m["id"], m["problem"]])
		for repo: String in REAL:
			if str(m["dir"]).trim_suffix("/") == _folder(repo):
				id_of[repo] = str(m["id"])
				check(m["recommends_for"] == REAL[repo][0], "%s recommends_for: %s" % [repo, m["recommends_for"]])
	for p: Dictionary in AddonRecommend.placeholder_packs():
		var m: Dictionary = host.find(str(p["id"]))
		check(not m.is_empty() and m["name"] == p["name"] and m["recommends_for"] == p["mods"],
			"the list matches the pack %s" % p["id"])
	# Each mod alone offers its own add-on alone; a world with none of them, nothing.
	for repo: String in REAL:
		for mod: String in REAL[repo][0]:
			var ids: Array = AddonRecommend.matches(host.addons, {"base": "2.1", mod: "1"}, [], {}).map(
				func(o: Dictionary) -> String: return o["id"])
			check(ids == [id_of.get(repo, "?")], "a world with %s offers %s: %s" % [mod, repo, ids])
	check(AddonRecommend.matches(host.addons, {"base": "2.1", "space-age": "2.1", "bobplates": "2.1.0",
		"lex-aircraft": "1.4.0", "cargo_crates": "0.12.1", "factorio-3d-bridge": "mock"}, [], {}).is_empty(),
		"a world with none of those mods offers nothing")
	for repo: String in REAL:
		var id := str(id_of.get(repo, "?"))
		var names := _real_names(repo)
		host.set_enabled(id, true)
		await _settled(host)
		var pack := ModelPacks.pack("addon:" + id)
		check(not pack.is_empty(), "%s: its pack is there" % repo)
		var missing: Array = []
		for n: String in names:
			var path := ModelPacks.find(n, true)
			if not path.begins_with(_folder(repo) + "/") or ModelLibrary.mesh_for(n) == null \
					or not ModelLibrary.entity_models(n, str(names[n]), {}).has(n):
				missing.append(n)
		check(missing.is_empty(), "%s: %d of %d prototypes drawn by its models; not: %s" % [repo,
			names.size() - missing.size(), names.size(), missing.slice(0, 20)])
		print("%s: %d prototypes checked, %d missing" % [repo, names.size(), missing.size()])
		if repo == "Cargo-Ships":
			for n: String in names:
				if str(names[n]).contains("rail") and not str(names[n]).contains("signal"):
					var drawn := ModelLibrary.model_name(n, str(names[n]), {}, 2)
					if n.contains("waterway"):
						check(ModelLibrary.mesh_for(drawn) != null, "%s turned diagonal has a mesh" % drawn)
		if repo == "KS-Power":
			check(ModelLibrary.mesh_for(ModelLibrary.model_name("burner-generator", "burner-generator", {}, 4)) != null,
				"the burner generator facing east has a mesh")
		if repo == "Helicopter":
			for n: String in ["heli-entity-_-", "scout-heli-entity-_-"]:
				var kinds: Array = []
				for part: Variant in ModelLibrary.parts_for_entity(n, "car", {}):
					kinds.append(str(part.kind))
				print("%s moving parts: %s" % [n, kinds])
				check(kinds.any(func(k: String) -> bool: return k.begins_with("heli_rotor")), "%s has a main rotor" % n)
				check(kinds.any(func(k: String) -> bool: return k.begins_with("heli_tail")), "%s has a tail rotor" % n)
		check(AddonRecommend.matches(host.addons, {str(REAL[repo][0][0]): "1"}, [], {}).is_empty(),
			"%s on: not offered" % repo)
		host.set_enabled(id, false)
		await _settled(host)
		check(ModelPacks.pack("addon:" + id).is_empty(), "%s off: its pack is gone" % repo)
		var left: Array = names.keys().filter(func(n: String) -> bool:
			return ModelPacks.find(n, true).begins_with(_folder(repo) + "/"))
		check(left.is_empty(), "%s off: no model of its left: %s" % [repo, left.slice(0, 5)])
	host.queue_free()
	await _frames()


func _zip_pack(path: String, info: Dictionary, model: PackedByteArray) -> void:
	var zip := ZIPPacker.new()
	zip.open(path)
	for file: Array in [["pack.json", JSON.stringify(info).to_utf8_buffer()], ["wooden-chest.glb", model]]:
		zip.start_file(file[0])
		zip.write_file(file[1])
		zip.close_file()
	zip.close()


## The ids the Model packs window lists.
func _listed(dir: String) -> Array:
	return ModelPacks.listed(dir, ModelLibrary._pack_ids(Settings, "order"), ModelLibrary._pack_ids(Settings, "off")) \
		.map(func(p: Dictionary) -> String: return str(p["id"]))


## The packs 0.3.2 and 0.3.3 left in models/ (Cozy.zip, GrimIndustrial.zip: paired with an add-on's look) are listed
## nowhere while that add-on is off or not installed; a player's own pack is. Their place, switch and per-model choices
## stay. The launcher's page does the same (launcher/app/tests/community_test.gd).
func _hidden_packs(model: PackedByteArray) -> void:
	Settings.use_file("user://addon_hidden_pack_test.cfg")
	Settings.set_value("graphics", "look_packs", false)  # the player's own switch, not the look's
	ModelPacks.addons_on = null
	var root := ProjectSettings.globalize_path("user://grim-addons")
	var dir := root.path_join("grim-industrial")
	_write(dir.path_join("addon.json"), JSON.stringify({"id": "grim-industrial", "name": "Grim", "version": "1.0.0", "api": 1, "entry": "main.gd"}).to_utf8_buffer())
	_write(dir.path_join("main.gd"), "extends Node\n".to_utf8_buffer())
	var models := ProjectSettings.globalize_path("user://hidden-models")
	DirAccess.make_dir_recursive_absolute(models)
	var id := "zip:GrimIndustrial.zip"
	var none := "zip:Elsewhere.zip"  # its add-on isn't installed at all
	_zip_pack(models.path_join("GrimIndustrial.zip"), {"name": "GrimIndustrial", "look": "grim-industrial/grim-static"}, model)
	_zip_pack(models.path_join("Elsewhere.zip"), {"name": "Elsewhere", "look": "not-installed/a"}, model)
	_zip_pack(models.path_join("Own.zip"), {"name": "Own"}, model)
	Settings.set_value("model_packs", "choices", {"wooden-chest": id})
	ModelPacks.configure(models, ModelLibrary._pack_ids(Settings, "order"), ModelLibrary._pack_ids(Settings, "off"))
	var fake := FakeMain.new()
	add_child(fake)
	var host := AddonHost.new()
	host.autoload = false
	host.main = fake
	add_child(host)
	host.load_all([[root, "test"]])
	await _settled(host)
	check(not _found(id) and not _listed(models).has(id), "its add-on off: not listed: %s" % [_listed(models)])
	check(not _found(none) and not _listed(models).has(none), "its add-on not installed: not listed")
	check(_found("zip:Own.zip") and _listed(models).has("zip:Own.zip"), "a player's own pack is")
	host.set_enabled("grim-industrial", true)
	await _settled(host)
	check(_found(id) and _listed(models).has(id) and not _found(none), "on: listed again: %s" % [_listed(models)])
	var order: Array = _listed(models)
	order.erase(id)
	order.insert(1, id)
	Settings.set_value("model_packs", "order", order)
	Settings.set_value("model_packs", "off", [])
	ModelLibrary.apply_packs()
	await _settled(host)
	check(_in_use(id) and ModelPacks.choice("wooden-chest") == id, "its chosen model is drawn: '%s'" % ModelPacks.choice("wooden-chest"))
	ModelLibrary.mesh_for("wooden-chest")
	host.set_enabled("grim-industrial", false)
	await _settled(host)
	check(not _found(id) and ModelLibrary.mesh_for("wooden-chest") != null and ModelPacks.choice("wooden-chest") == "" \
		and not ModelPacks.find("wooden-chest", true).contains("GrimIndustrial"),
		"switched off while in use: the next pack's model at once: %s" % ModelPacks.find("wooden-chest", true))
	# Saved again while it is away, as the window and the start-up do.
	var win: Control = load("res://scripts/menu/model_packs_window.gd").new()
	add_child(win)
	await _frames()
	check(not (win.get("_packs") as Array).any(func(p: Dictionary) -> bool: return str(p["id"]) == id), "the window doesn't list it")
	win.call("_save_order")
	win.queue_free()
	ModelLibrary.apply_packs()
	var saved: Array = Settings.get_value("model_packs", "order")
	check(saved.find(id) == 1 and not (Settings.get_value("model_packs", "off") as Array).has(id), "its place and switch stay saved: %s" % [saved])
	check(str((Settings.get_value("model_packs", "choices") as Dictionary).get("wooden-chest", "")) == id, "and the choice of a model")
	host.set_enabled("grim-industrial", true)
	await _settled(host)
	check(_listed(models).find(id) == 1 and ModelPacks.choice("wooden-chest") == id,
		"on again: the same place and choice: %s" % [_listed(models)])
	ModelPacks.hide_look_packs = false
	host.set_enabled("grim-industrial", false)
	await _settled(host)
	ModelLibrary.apply_packs()
	check(_listed(models).has(id) and _listed(models).has(none), "--hide-look-packs=off: always listed")
	ModelPacks.hide_look_packs = true
	host.queue_free()
	fake.queue_free()
	ModelPacks.addons_on = null
	Settings.set_value("model_packs", "choices", {})
	await _frames()
