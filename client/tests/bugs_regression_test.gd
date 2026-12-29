extends Node
## Focused headless regression tests for the 10-bug batch (Bugs 1-9; Bug 10 lives in belt_lines_draw_test.gd).
##   godot --headless --audio-driver Dummy --path client res://tests/bugs_regression_test.tscn

const NativeLibrary := preload("res://scripts/native_library.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const Ghosts := preload("res://scripts/world/ghosts.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const MapLayers := preload("res://scripts/ui/factorio/map_layers.gd")
const MapCache := preload("res://scripts/ui/factorio/map_cache.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const ItemPicker := preload("res://scripts/ui/factorio/item_picker.gd")
const MachineScreen := preload("res://scripts/ui/factorio/machine_screen.gd")
const FactorioUi := preload("res://scripts/ui/factorio/factorio_ui.gd")
const Ride := preload("res://scripts/world/ride.gd")
const SurfaceCover := preload("res://scripts/ui/factorio/surface_cover.gd")
const BugReport := preload("res://scripts/menu/bug_report.gd")

var fails := 0
var checks := 0


func _ok(cond: bool, what: String) -> void:
	checks += 1
	if not cond:
		fails += 1
		push_error("bugs_regression_test: " + what)
		print("FAIL: " + what)


func _ready() -> void:
	_test_bug2_world_reset()
	_test_bug3_map_surface_clear()
	_test_bugs4_to_8_ui()
	_test_own_hub_window()
	_test_bug9_upgrade_icon()
	_test_surface_cover()
	_test_cover_waits_for_ground_pictures()
	_test_request_marks_redraw()
	_test_bug_report_address()
	print("bugs_regression_test: %d checks, %d failures" % [checks, fails])
	print("bugs_regression_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	get_tree().quit(1 if fails > 0 else 0)


## GitHub has the form's address before anything is posted: nothing about the PC may be in it. It is in the zip.
func _test_bug_report_address() -> void:
	var text := BugReport.issue_url("a.zip").uri_decode()
	var lines := BugReport.system_text(true).strip_edges().split("\n")
	_ok(lines.size() >= 5 and text.contains(lines[0] + ",") and text.contains("a.zip"), "bug report: Zenith's version and the zip's name are in the form")
	for line in lines.slice(1):
		_ok(not text.contains(line), "bug report: not in the form's address: " + line.get_slice(" ", 0))
	_ok(not text.contains(OS.get_processor_name()) and not text.contains("Factorio 2"), "bug report: neither the processor nor Factorio's version is in the address")


func _test_bug2_world_reset() -> void:
	var w := WorldMirror.new()
	w._sub_grid_valid = true
	w._sub_grid_center = Vector2i(0, 0)
	w._sub_grid_radius = 4
	w._wanted_center = Vector2i(0, 0)
	w._wanted_radius = 4
	w._sub_timer = 0.0
	w._stream_timer = 0.0
	w.reset(true, 2, false, false)
	_ok(not w._sub_grid_valid, "bug2: world.reset clears _sub_grid_valid")
	_ok(w._sub_grid_radius == -1, "bug2: world.reset clears _sub_grid_radius")
	_ok(w._wanted_radius == -1, "bug2: world.reset clears _wanted_radius")
	_ok(w._sub_grid_center.x != 0, "bug2: world.reset resets _sub_grid_center")
	_ok(w._wanted_center.x != 0, "bug2: world.reset resets _wanted_center")
	_ok(w._sub_rows.is_empty(), "bug2: world.reset clears _sub_rows")
	w.free()


func _test_bug3_map_surface_clear() -> void:
	var model := UiModel.new()
	model.character_si = 1
	model.map_surfaces = [
		{"si": 1, "name": "nauvis", "planet": "nauvis", "platform": "", "pf": 0},
		{"si": 2, "name": "platform-1", "planet": "", "platform": "Ship", "pf": 1},
	]
	model.map_trains = PackedInt32Array([1, 2, 3, 4, 5, 6])
	model.map_vehicles = PackedInt32Array([1, 2, 3, 4, 5, 6])
	model.map_train_protos = PackedInt32Array([99])
	model._map_train_parts = PackedInt32Array([10, 20])
	model._map_train_proto_parts = PackedInt32Array([99])
	model._map_trains_asked = 999999
	model.map_patch = {"n": "iron-ore", "a": 500}
	model.train_path = {"si": 1, "id": 7, "paths": [], "at": 1}
	model.stop_paths = {"si": 1, "u": 8, "paths": [], "at": 1}
	model.ping(Vector2(10, 20), 1)
	_ok(model.live_pings(1).size() == 1, "bug3: ping visible on surface 1")
	_ok(model.live_pings(2).is_empty(), "bug3: ping hidden on surface 2")

	var old_cs := model.character_si
	model.character_si = 0
	_ok(not model._shown_surface({"si": 1}), "bug3: _shown_surface rejects mismatched si when shown_surface()==0")
	model.character_si = old_cs

	var layers := MapLayers.new()
	layers.model = model
	layers._veh_rows = PackedInt32Array([1, 2, 3, 4, 5, 6])
	layers._veh_info = [[0, null, Color.WHITE, false]]
	layers._coverage_sig = 42
	layers._near_sig = 99
	layers._on_surface()
	_ok(layers._veh_rows.is_empty(), "bug3: MapLayers._on_surface clears _veh_rows")
	_ok(layers._veh_info.is_empty(), "bug3: MapLayers._on_surface clears _veh_info")
	_ok(layers._coverage_sig == 0 and layers._near_sig == 0, "bug3: MapLayers._on_surface clears coverage/near sigs")
	_ok(layers._surface_redraw, "bug3: MapLayers._on_surface sets _surface_redraw")

	var cache := MapCache.new(model)
	cache._si = 1
	var img := Image.create(MapCache.PAGE * MapCache.CHUNK_PX, MapCache.PAGE * MapCache.CHUNK_PX, false, Image.FORMAT_RGBA8)
	img.fill(Color(1, 0, 0, 1))
	cache._pages[Vector2i.ZERO] = [img, null, img.get_data()]
	cache._charted[Vector2i.ZERO] = 1.0
	model.map_charts[Vector2i.ZERO] = null
	model.map_chart_same = false
	model.map_chart_preserved = false
	cache._on_chart(Vector2i.ZERO)
	_ok((cache._pages[Vector2i.ZERO][0] as Image).get_pixel(0, 0).a == 0.0, "bug3: n==0 chart clears stale page pixels")
	_ok(not cache._charted.has(Vector2i.ZERO), "bug3: n==0 chart erases chunk from _charted")
	# A chart that has arrived but isn't uploaded yet outlives an uncharted answer for its page: neither a chunk that
	# never had a picture nor one that loses its own may bring the page's older image back.
	var green := Image.create(MapCache.CHUNK_PX, MapCache.CHUNK_PX, false, Image.FORMAT_RGBA8)
	green.fill(Color(0, 1, 0, 1))
	for at: Vector2i in [Vector2i(1, 0), Vector2i(2, 0)]:
		model.map_charts[at] = green
		cache._on_chart(at)
	model.map_charts[Vector2i(3, 0)] = null
	cache._on_chart(Vector2i(3, 0))
	model.map_charts[Vector2i(2, 0)] = null
	cache._on_chart(Vector2i(2, 0))
	cache.flush()
	var shown_img := cache._pages[Vector2i.ZERO][0] as Image
	_ok(shown_img.get_pixel(MapCache.CHUNK_PX + 1, 1).g > 0.9, "bug3: a fresh chart survives an uncharted chunk in its page")
	_ok(shown_img.get_pixel(MapCache.CHUNK_PX * 2 + 1, 1).a == 0.0, "bug3: the chunk no longer charted is cleared")
	_ok(cache._charted.has(Vector2i(1, 0)) and not cache._charted.has(Vector2i(2, 0)), "bug3: only the charted chunk stays charted")

	model.set_map_surface(2)
	_ok(model.map_trains.is_empty(), "bug3: set_map_surface clears map_trains")
	_ok(model.map_vehicles.is_empty(), "bug3: set_map_surface clears map_vehicles")
	_ok(model.map_train_protos.is_empty(), "bug3: set_map_surface clears map_train_protos")
	_ok(model._map_train_parts.is_empty(), "bug3: set_map_surface clears _map_train_parts")
	_ok(model.map_patch.is_empty(), "bug3: set_map_surface clears map_patch")
	_ok(model.train_path.is_empty() and model.stop_paths.is_empty(), "bug3: set_map_surface clears train/stop paths")
	_ok(model._map_trains_asked == -1000000, "bug3: set_map_surface resets _map_trains_asked")
	layers.free()


func _test_bugs4_to_8_ui() -> void:
	# Bug 1 helper
	var ui := FactorioUi.new()
	ui.model = UiModel.new()
	ui.model.planners.qualities = [["normal", 0, true], ["uncommon", 1, true], ["rare", 2, false]]
	_ok(ui._unlocked_qualities() == ["normal", "uncommon"], "remote view's item window: the force's qualities, " + str(ui._unlocked_qualities()))
	ui.model.character_si = 1
	ui.model.map_surfaces = [
		{"si": 1, "name": "nauvis", "planet": "nauvis", "platform": "", "pf": 0},
		{"si": 2, "name": "platform-1", "planet": "", "platform": "Ship", "pf": 1},
	]
	_ok(not ui._is_space_platform(1), "bug1: planet is not space platform")
	_ok(ui._is_space_platform(2), "bug1: pf!=0 surface is space platform")
	# Bug 7 machine slot discrimination
	_ok(ui._is_machine_slot("trash", 42), "bug7: unit>0 trash is machine slot")
	_ok(not ui._is_machine_slot("trash", 0), "bug7: unit==0 trash is character slot")
	# A stack picked up from the hub's trash was dropped at once: looked for in the character's trash.
	ui.screen = MachineScreen.new()
	ui.screen.unit = 42
	ui.screen._last = {"slots": {"trash": [["iron-plate", 7]]}}
	ui.hand = {"role": "trash", "index": 1, "n": 0, "unit": 42}
	ui._check_hand("iron-plate")
	_ok(not ui.hand.is_empty() and int(ui._hand_stack().get("count", 0)) == 7, "hub trash: a stack picked up there stays in the cursor")
	ui._check_hand("copper-plate")
	_ok(ui.hand.is_empty(), "hub trash: let go once something else lies there")
	ui.screen.free()
	ui.free()

	# Bug 5 & 8: MachineScreen remote view & slot requests
	var scr := MachineScreen.new()
	var protos := ProtoDB.new()
	var hub_p := ProtoDB.EntityProto.new()
	hub_p.id = 1
	hub_p.name = "space-platform-hub"
	hub_p.type = "space-platform-hub"
	protos.entities[1] = hub_p
	protos.entities_by_name["space-platform-hub"] = hub_p
	var chest_p := ProtoDB.EntityProto.new()
	chest_p.id = 2
	chest_p.name = "wooden-chest"
	chest_p.type = "container"
	protos.entities[2] = chest_p
	protos.entities_by_name["wooden-chest"] = chest_p
	scr.protos = protos
	scr.proto_name = "wooden-chest"
	scr.target = {"rv": 1}
	_ok(scr.is_remote_view(), "bug5: rv=1 target is remote view")
	_ok(not scr.shows_inventory(), "bug5: remote-view chest hides player inventory")
	scr.target = {}
	_ok(scr.shows_inventory(), "bug5: local chest shows player inventory")
	scr.proto_name = "space-platform-hub"
	scr.target = {"rv": 1}
	_ok(not scr.shows_inventory(), "bug4: a space-platform-hub opened from the remote view hides player inventory")
	scr._last = {"irq": {"chest": [[3, "iron-plate", 50, "rare"]]}, "rrq": {"modules": [[1, 1]]}}
	var irq := scr.slot_insert_request("chest", 3)
	_ok(str(irq.get("item", "")) == "iron-plate" and int(irq.get("count", 0)) == 50 and str(irq.get("quality", "")) == "rare",
		"bug8: slot_insert_request parses irq")
	_ok(scr.slot_removal_request("modules", 1), "bug8: slot_removal_request parses rrq")
	_ok(not scr.slot_removal_request("modules", 2), "bug8: slot_removal_request false on unmarked slot")
	scr.free()

	# Bug 8: Slot ghost delivery & removal visuals state
	var sl := Slot.new()
	sl.set_ghost_request("speed-module", 4, "uncommon")
	_ok(sl.ghost_req_item == "speed-module" and sl.ghost_req_count == 4 and sl.ghost_req_quality == "uncommon", "bug8: Slot.set_ghost_request stores state")
	sl.set_removing(true)
	_ok(sl.removing, "bug8: Slot.set_removing stores state")
	sl.free()

	# Bug 8: ItemPicker docked mode
	var picker := ItemPicker.new()
	picker.set_docked_mode(true)
	_ok(picker._docked_mode, "bug8: ItemPicker supports docked mode")
	picker.free()


## The hub the character sits in, though opened from the remote view round it (`rv`): the character's inventory is
## beside it, and Shift+click moves stacks between the two. A hub elsewhere: the hub alone, its stacks to its own trash.
func _test_own_hub_window() -> void:
	var ui := FactorioUi.new()
	ui.model = UiModel.new()
	var scr := MachineScreen.new()
	ui.screen = scr
	scr.model = ui.model
	scr.protos = ProtoDB.new()
	var hub_p := ProtoDB.EntityProto.new()
	hub_p.id = 1
	hub_p.name = "space-platform-hub"
	hub_p.type = "space-platform-hub"
	scr.protos.entities[1] = hub_p
	scr.protos.entities_by_name["space-platform-hub"] = hub_p
	scr.proto_name = "space-platform-hub"
	scr.visible = true
	scr.unit = 44
	scr.target = {"rv": 1}
	scr._last = {"kind": "hub", "slots": {"chest": [["iron-plate", 40]], "trash": [0]}}
	var ride := Ride.new()
	ride.ui = ui
	ride.state = Ride.IN_HUB
	ride.handle_me({"t": "me", "x": 0, "y": 0, "hub": 44})
	var was: Variant = Bridge.capture
	var clicked := func() -> Dictionary:
		Bridge.capture = []
		ui._transfer("chest", 1, {"item": "iron-plate", "count": 40}, MOUSE_BUTTON_LEFT, false, scr.unit)
		var out: Variant = JSON.parse_string(Bridge.capture[0]) if Bridge.capture.size() == 1 else null
		return out if out is Dictionary else {}
	_ok(not scr.is_remote_view() and scr.shows_inventory(), "own hub: the character's inventory is beside it")
	var cmd: Dictionary = clicked.call()
	_ok(str(cmd.get("t", "")) == "xfer" and int(cmd.get("u", 0)) == 44 and not cmd.has("trash"), "own hub: Shift+click takes the stack to the character: %s" % [cmd])
	scr._last["far"] = 1
	_ok(not scr.shows_inventory(), "own hub: not when the bridge says it is out of reach")
	scr._last.erase("far")
	ride.handle_me({"t": "me", "x": 0, "y": 0, "hub": 45})
	_ok(scr.is_remote_view() and not scr.shows_inventory(), "own hub: another platform's hub is shown alone")
	cmd = clicked.call()
	_ok(str(cmd.get("t", "")) == "xfer" and int(cmd.get("trash", 0)) == 1, "own hub: Shift+click there goes to that hub's trash: %s" % [cmd])
	Bridge.capture = was
	ui.model.own_hub = 44
	ride.state = Ride.IDLE
	ride.handle_me({"t": "me", "x": 0, "y": 0})
	_ok(ui.model.own_hub == 0 and scr.is_remote_view(), "own hub: out of it, it is a remote one again")
	ride.free()
	scr.free()
	ui.free()


func _test_bug9_upgrade_icon() -> void:
	var g := Ghosts.new()
	var w := WorldMirror.new()
	var protos := ProtoDB.new()
	var fast_p := ProtoDB.EntityProto.new()
	fast_p.id = 36
	fast_p.name = "fast-transport-belt"
	fast_p.type = "transport-belt"
	protos.entities[36] = fast_p
	protos.entities_by_name["fast-transport-belt"] = fast_p
	w.protos = protos
	g.world = w
	var m_norm := g._upgrade_material(36, "")
	var m_unc := g._upgrade_material(36, "uncommon")
	_ok(m_norm != null and m_norm.shader == Ghosts.UpgradeMarkShader, "bug9: upgrade material uses upgrade_mark.gdshader")
	_ok(m_unc != null and m_unc != m_norm, "bug9: distinct cached material per quality")
	_ok(g._upgrade_material(36, "") == m_norm, "bug9: upgrade material is cached")
	g.free()
	w.free()
	if NativeLibrary.ensure() and ClassDB.class_exists(&"ChunkBuildNative"):
		var cb: Object = ClassDB.instantiate(&"ChunkBuildNative")
		if cb.has_method("shape_key"):
			var rec_a := WorldMirror.Rec.new()
			rec_a.proto_id = 10
			rec_a.dir = 0
			rec_a.extra = {"s": "s", "up": 36, "upq": "uncommon"}
			var rec_b := WorldMirror.Rec.new()
			rec_b.proto_id = 10
			rec_b.dir = 0
			rec_b.extra = {"s": "s", "up": 36}
			var ka := int(cb.call("shape_key", rec_a, 1, false))
			var kb := int(cb.call("shape_key", rec_b, 1, false))
			_ok(ka >= 0 and ka == kb, "bug9: ChunkBuildNative ignores upq for fast shape key (%d vs %d)" % [ka, kb])


class CoverWorld:
	var surface_index := 1
	var drawn := true
	var settled := 0
	var coloured := false

	func square_shown(_rings: int) -> bool:
		return drawn

	func ground_in_map_colours(_rings: int) -> bool:
		return coloured

	func finish_ground_fades() -> void:
		settled += 1


## The owner's play-test: the screen went black when switching planets, longest when going back before the other
## planet had come, and leaving a remote view that was still loading put you back in it.
func _test_surface_cover() -> void:
	var w := CoverWorld.new()
	var at := {"si": 1}
	var c := SurfaceCover.new()
	c.world_of = func(): return w
	c.wanted = func() -> int: return at["si"]
	add_child(c)
	# To a planet: the last picture stays until its ground is drawn, not only until its message.
	at["si"] = 2
	c.ask({"t": "view", "si": 2})
	_ok(c.visible and c._picture.texture != null, "cover: the last picture holds while the planet comes")
	w.surface_index = 2
	w.drawn = false
	c.arrived(2)
	c.step(0.1)
	_ok(c.visible, "cover: still held while the planet's ground isn't drawn")
	w.drawn = true
	c.step(0.1)
	_ok(c.visible and w.settled == 1, "cover: the distant ground's stand-in goes first, still under the picture")
	c.step(0.1)
	_ok(not c.visible and c._shot == null, "cover: gone, its picture freed, once the planet is drawn")
	# A base that takes longer than the limit is shown as far as it is; not while its ground is in map colours.
	for coloured: bool in [false, true]:
		w.surface_index = 1
		w.drawn = false
		w.coloured = coloured
		c.ask({"t": "view", "si": 2})
		w.surface_index = 2
		c.arrived(2)
		for i in 23:
			c.step(0.1)
		_ok(c.visible == coloured, "cover: after 2.3 s %s" % ["still held over ground in map colours" if coloured else "gone, the last chunks still coming"])
	for i in 9:
		c.step(0.1)
	_ok(not c.visible, "cover: not held for good over map colours")
	w.drawn = true
	w.coloured = false
	# On to another and straight back, before it came: this world is already the right one.
	at["si"] = 3
	c.ask({"t": "view", "si": 3})
	at["si"] = 2
	c.ask({"t": "view", "si": 2})
	_ok(not c.visible, "cover: back before the other planet came: nothing to wait for")
	# The other planet comes all the same: not the place asked for, so covered until that is back.
	w.surface_index = 3
	_ok(c.late(3) and not c.late(2), "cover: the planet left is a late answer")
	c.arrived(3)
	c.step(0.1)
	_ok(c.visible, "cover: a late planet is never shown")
	c.step(0.3)
	_ok(c._tries == 1, "cover: asks for the right place again while a late one is there")
	w.surface_index = 2
	c.arrived(2)
	c.step(0.1)
	c.step(0.1)
	_ok(not c.visible and c._cmd.is_empty(), "cover: back where the player is")
	# The character went to another surface with nothing asked: never late.
	at["si"] = 2
	_ok(not c.late(5), "cover: a surface nobody asked for is not late")
	# Nothing comes at all: it doesn't stay up for good.
	at["si"] = 4
	c.ask({"t": "view", "si": 4})
	for i in 25:
		c.step(0.1)
	_ok(not c.visible and c._cmd.is_empty() and c._tries == 2, "cover: gives up after a while, having asked twice more")
	# The map opens over the world: no cover, though the way back is still asked for again if it gets lost.
	at["si"] = 1
	c.ask({"t": "view", "si": 0}, false)
	_ok(not c.visible, "cover: none under the map")
	c.step(0.4)
	_ok(c._tries == 1, "cover: under the map the way back is asked for again")
	SurfaceCover.hold = false
	w.surface_index = 1
	at["si"] = 2
	c.ask({"t": "view", "si": 2})
	var black: bool = c.visible and c._picture.texture == null
	w.surface_index = 2
	w.drawn = false
	c.arrived(2)
	SurfaceCover.hold = true
	_ok(black and not c.visible, "cover: --surface-hold=off is black until the planet's message")
	c.free()


## Gleba's jellynut soil was bright purple (its map colour) for half a second after the held picture went.
func _test_cover_waits_for_ground_pictures() -> void:
	var world = WorldMirror.new()
	for y in range(-1, 2):
		for x in range(-1, 2):
			var cv = WorldMirror.ChunkView.new()
			cv.loaded = true
			cv.revealed = true
			world.chunks[Vector2i(x, y)] = cv
	world.chunks[Vector2i(1, 0)].map_coloured = true
	_ok(world.square_drawn(1) and not world.square_shown(1), "cover: ground still in map colours isn't shown, though drawn")
	_ok(world.ground_in_map_colours(1), "cover: and is known to be")
	world.chunks[Vector2i(1, 0)].map_coloured = false
	# A busy base: a chunk that was whole is being built again when the last one gets there.
	world._dirty[Vector2i(-1, 0)] = true
	_ok(not world.square_drawn(1) and world.square_shown(1), "cover: each chunk whole once is enough")
	world._dirty.clear()
	world.chunks[Vector2i(0, 0)].whole_once = false
	world._dirty[Vector2i(0, 0)] = true
	_ok(not world.square_shown(1), "cover: a chunk that was never whole is waited for")
	world._dirty.clear()
	for cv in world.chunks.values():
		cv.free()
	world.chunks.clear()
	world.free()


## A robot's request or removal mark is on its slot with the message that says so (the window compared all but them).
func _test_request_marks_redraw() -> void:
	var scr := MachineScreen.new()
	var msg := {"t": "gui", "u": 1, "irq": {}, "rrq": {}, "mrq": []}
	var none := scr._panel_sig(msg)
	for change in [{"irq": {"chest": [[3, "iron-plate", 50, "normal"]]}}, {"rrq": {"chest": [[1, 1]]}}, {"mrq": [["speed-module", 1]]}]:
		_ok(scr._panel_sig(msg.merged(change, true)) != none, "marks: %s changes what the window draws" % [change.keys()])
	_ok(scr._panel_sig(msg.duplicate(true)) == none, "marks: the same again redraws nothing")
	scr.free()
