extends "res://tests/ui_test_base.gd"
## UI test sections: parity.

const SafeFile := preload("res://scripts/util/safe_file.gd")


## Two Zeniths on one PC, both in a world: what each does to My blueprints is a change to what is in the file now.
func _two_libraries(blueprint: Dictionary) -> void:
	var named := func(label: String, kind := "") -> Dictionary:
		var r: Dictionary = blueprint.duplicate(true) if kind == "" else BpString.empty(kind)
		BpString.body(r)["label"] = label
		return r
	var labels := func(list: Array) -> Array: return list.map(func(r: Dictionary) -> String: return BpString.label(r))
	DirAccess.remove_absolute(BpLibrary.save_path)
	var first := BpLibrary.new()
	first.add([], named.call("a"))
	first.add([], named.call("book", "blueprint_book"))
	first.add([1], named.call("p1"))
	var second := BpLibrary.new()
	first.add([], named.call("c"))
	second.add([], named.call("d"))
	check(labels.call(BpLibrary.new().records) == ["a", "book", "c", "d"], "two Zeniths each add a blueprint: both are kept: %s" % [labels.call(BpLibrary.new().records)])
	first.add([1], named.call("p2"))
	second.add([1], named.call("p3"))
	check(labels.call(BpLibrary.new().list_at([1])) == ["p1", "p2", "p3"], "and a page each into the same book: %s" % [labels.call(BpLibrary.new().list_at([1]))])
	# The first takes "a" away; the second still shows it, so its places are one off.
	first.remove([], 0)
	var moved: Array = []
	second.reread.connect(func(where: Callable) -> void: moved.append_array([where.call([2], true), where.call([0], true), where.call([1, 2], true)]))
	check(second.set_record([3], named.call("d2")) == [2] and labels.call(BpLibrary.new().records) == ["book", "c", "d2"],
		"an edit goes to its record, wherever it is by now: %s" % [labels.call(BpLibrary.new().records)])
	check(moved == [[1], null, [0, 2]], "and an open window learns where its record is: %s" % [moved])
	first.catch_up()
	second.set_record([1], named.call("c, by the second"))
	var at := first.set_record([1], named.call("c, by the first"))
	check(at == [3] and labels.call(BpLibrary.new().records) == ["book", "c, by the second", "d2", "c, by the first"],
		"both edit one record: both versions are there: %s" % [labels.call(BpLibrary.new().records)])
	second.remove([], 1)
	first.catch_up()
	second.set_record([1], named.call("d3"))
	first.remove([], 1)
	check(labels.call(BpLibrary.new().records) == ["book", "d3", "c, by the first"], "a record the other has changed isn't deleted unseen: %s" % [labels.call(BpLibrary.new().records)])
	second.catch_up()
	first.move([], 2, 0)
	second.into_book([], 1, 0)
	check(labels.call(BpLibrary.new().records) == ["c, by the first", "book"] and labels.call(BpLibrary.new().list_at([1])) == ["p1", "p2", "p3", "d3"],
		"moved by one, put into a book by the other: %s" % [labels.call(BpLibrary.new().records)])
	first.catch_up()
	second.remove([], 1)
	check(first.add([1], named.call("late")) == [1] and labels.call(BpLibrary.new().records) == ["c, by the first", "late"], "a page for a book that is gone goes to the top")


## The library's file is locked as the game starts and free again by the time an edit is kept in it: the window goes on
## with its copy, not with one of the file's own records.
func _copy_into_held(pl, blueprint: Dictionary) -> void:
	var labels := func(list: Array) -> Array: return list.map(func(r: Dictionary) -> String: return BpString.label(r))
	var named := func(label: String) -> Dictionary:
		var r: Dictionary = blueprint.duplicate(true)
		BpString.body(r)["label"] = label
		return r
	var was: String = BpLibrary.save_path
	BpLibrary.save_path = "user://test-held-library.json"
	DirAccess.remove_absolute(BpLibrary.save_path)
	var full := BpLibrary.new()
	for label: String in ["A", "B", "C"]:
		full.add([], named.call(label))
	SafeFile.locked_for_test = SafeFile.real_path(BpLibrary.save_path)
	pl.library.load_file()
	SafeFile.locked_for_test = ""
	var source := {"kind": "slot", "slot": 3, "no": 5}
	pl._keep_copy(named.call("copy"), source, "The item is gone")
	pl._on_saved(named.call("copy, changed"), source)
	check(labels.call(BpLibrary.new().records) == ["A", "B", "C", "copy, changed"], "a copy kept in a library that was locked takes nobody's place: %s" % [labels.call(BpLibrary.new().records)])
	pl._on_deleted(source)
	check(labels.call(BpLibrary.new().records) == ["A", "B", "C"], "and Delete takes only the copy: %s" % [labels.call(BpLibrary.new().records)])
	SafeFile.untold()
	for beside: String in ["", SafeFile.SPARE]:
		DirAccess.remove_absolute(BpLibrary.save_path + beside)
	BpLibrary.save_path = was
	pl.library.load_file()


## A string of 160,000 characters: a few parts at a time, as they arrive, whatever is asked meanwhile behind it.
func _big_upload(m) -> void:
	var pm = m.planners
	pm._writes.clear()
	sent()
	var heard: Array = []
	var numbers := func(out: Array) -> Array: return out.map(func(c): return int(c.get("part", 0)))
	var text := "0" + "x".repeat(pm.PART * 20 - 1)
	m.handle({"t": "quals", "l": [["normal", 0, 1]], "up": 1})
	var q: int = pm.write(5, text, func(_r, _t, info): heard.append(info), 70)
	pm.export_stack(5, Callable())
	pm.delete(6)
	var out := sent()
	check(numbers.call(out) == [1, 2, 3, 4, 5, 6, 7, 8] and out.all(func(c): return c.get("t") == "bp_set" and c.get("a") == 1 and c.get("no") == 70),
		"a big book goes 8 parts at a time, and what is asked meanwhile waits: %s" % [numbers.call(out)])
	var up := {"t": "bp_up", "q": q, "id": int(out[0].get("id", 0))}
	up["w"] = 5
	m.handle(up)
	check(numbers.call(sent()) == [9, 10, 11, 12], "the next go as the first arrive")
	pm.advance(0.0, 600.0)
	check(sent().is_empty() and heard.is_empty(), "a game that is paused or saving isn't sent more, nor given up")
	pm.advance(pm.STILL + 0.1, 2.1)
	check(numbers.call(sent()) == [5, 6, 7, 8, 9, 10, 11, 12], "parts that got lost go again")
	up["w"] = 1
	m.handle(up)
	check(numbers.call(sent()) == [1, 2, 3, 4, 5, 6, 7, 8], "an older save loaded meanwhile: from its first missing part")
	up["w"] = 17
	m.handle(up)
	check(numbers.call(sent()) == [17, 18, 19, 20], "up to the last")
	m.handle({"t": "bp_ok", "q": q, "i": 5, "item": "blueprint-book", "no": 71})
	out = sent()
	check(heard.size() == 1 and heard[0].get("no") == 71 and not heard[0].has("err") and out.map(func(c): return c.get("t")) == ["bp_get", "bp_del"],
		"answered: the writer hears of it, and the line goes on in its order: %s %s" % [heard, out])
	# Never answered: whoever wrote it hears that it failed, and the line goes on.
	heard.clear()
	pm.write(5, text, func(_r, _t, info): heard.append(info), 71)
	pm.set_page(7, 2)
	for i in pm.TRIES + 1:
		pm.advance(pm.STILL + 0.1, 2.1)
	out = sent()
	check(heard.size() == 1 and str(heard[0].get("err", "")) != "" and str(out[-1].get("t")) == "bp_page", "no answer: it has failed, and is said to")
	# An older bridge says nothing of parts: as fast as it reads them, and all again when no answer comes.
	m.handle({"t": "quals", "l": [["normal", 0, 1]]})
	heard.clear()
	q = pm.write(5, text, func(_r, _t, info): heard.append(info))
	var got: Array = numbers.call(sent())
	check(got.size() == 8, "an older bridge: 8 parts at first: %s" % [got])
	for i in 12:
		pm.advance(1.0 / 60.0, 1.0 / 60.0)
	check(got + numbers.call(sent()) == range(1, 21), "then two a tick")
	pm.advance(pm.STILL_BLIND + 0.1, 5.1)
	check(numbers.call(sent()) == [1, 2, 3, 4, 5, 6, 7, 8], "and all of them again when it doesn't answer")
	m.handle({"t": "bp_ok", "q": q, "i": 5, "item": "blueprint-book"})
	check(heard.size() == 1 and not heard[0].has("err") and pm._line.is_empty(), "its answer ends it")


## Another Zenith changes My blueprints behind an open library window: what is dragged, deleted or clicked is what the
## window shows, and never another record.
func _library_behind_window(pl, blueprint: Dictionary) -> void:
	var lib = pl.library
	var win = pl.library_window
	var named := func(label: String, note := "") -> Dictionary:
		var r: Dictionary = blueprint.duplicate(true)
		BpString.body(r)["label"] = label
		BpString.body(r)["description"] = note
		return r
	var notes := func(list: Array) -> Array: return list.map(func(r: Dictionary) -> String: return str(BpString.body(r).get("description", "")))
	var fresh := func(list: Array) -> void:
		DirAccess.remove_absolute(BpLibrary.save_path)
		lib.load_file()
		for r: Dictionary in list:
			lib.add([], r)
	var was: String = BpLibrary.save_path
	BpLibrary.save_path = "user://test-shown-library.json"
	fresh.call([named.call("First"), named.call("Second"), named.call("Third")])
	pl.open_library(true)
	check(win.record_slots().size() == 3 and _texts(win).has("First"), "(the library's window shows three)")
	BpLibrary.new().remove([], 0)
	win._dropped(1, win._owner, 0)  # "Second" onto "First", which is gone: it is the first already
	check(win.record_slots().size() == 2 and not _texts(win).has("First") and _texts(win).has("Second"),
		"a drag that moves nothing: the window shows what the other Zenith left all the same: %s" % [_texts(win)])
	# Three without a name, the last deleted by the other: the drag of it takes none of the others.
	fresh.call([named.call("", "1"), named.call("", "2"), named.call("", "3")])
	BpLibrary.new().remove([], 2)
	lib.move([], 2, 1)
	check(notes.call(lib.records) == ["1", "2"], "a nameless blueprint that is gone is dragged: the others stay in their order: %s" % [notes.call(lib.records)])
	fresh.call([named.call("", "1"), named.call("", "2"), BpString.empty("blueprint_book")])
	BpLibrary.new().remove([], 1)
	check(not lib.into_book([], 1, 2) and lib.records.size() == 2 and lib.list_at([1]).is_empty(), "or onto a book: none of the others goes into it")
	# Deleted here after the other changed it: it stays, and that is said.
	var said: Array = []
	var hear := func() -> void: said.append(1)
	lib.not_deleted.connect(hear)
	BpLibrary.new().set_record([0], named.call("", "changed"))
	pl._on_deleted({"kind": "library", "path": [0]})
	check(notes.call(lib.records)[0] == "changed" and said.size() == 1, "a record the other has changed isn't deleted, and the player hears of it")
	lib.not_deleted.disconnect(hear)
	pl.open_library(false)
	DirAccess.remove_absolute(BpLibrary.save_path)
	BpLibrary.save_path = was
	lib.load_file()
	sent()


## Orders that use a stack (a click with a blueprint, a planner's drag, Select new contents) while a big book is on its
## way: after what is still to happen to that stack, and at once when that is nothing.
func _orders_behind_upload(pl, input) -> void:
	var pm = pl.model
	var m = pl.ui.model
	_forget_writes(pm)
	sent()
	m.handle({"t": "quals", "l": [["normal", 0, 1]], "up": 1})
	var big := "0" + "x".repeat(pm.PART * 20 - 1)
	var kinds := func(out: Array) -> Array: return out.map(func(c: Dictionary) -> Array: return [c.get("t"), int(c.get("to", c.get("i", 0)))])
	var hold := func(item: String, slot: int) -> void:
		input.hold("")
		input.cursor_item = item
		input.cursor_slot = slot
	var q: int = pm.write(5, big, Callable(), 70)
	pm.set_page(7, 2)
	pm.write(3, "0filters", Callable(), 30)
	sent()
	hold.call("blueprint", 9)
	input.place_blueprint(Vector2(10, 5), 0)
	check(kinds.call(sent()) == [["blueprint", 9]], "a blueprint nothing is on its way to is placed at once")
	hold.call("blueprint-book", 7)
	input.place_blueprint(Vector2(10, 5), 0)
	hold.call("deconstruction-planner", 3)
	input._drag_from = Vector2(1, 1)
	input.ground = Vector2(6, 4)
	input._use_planner(false)
	hold.call("blueprint", 5)
	input.place_blueprint(Vector2(10, 5), 0)
	input.hold_tool("blueprint")
	input.reselect_slot = 5
	input.reselect_no = 70
	input._use_tool(false)
	check(sent().is_empty(), "a book just turned to page 2, a planner with new filters, the book itself: their orders wait")
	m.handle({"t": "bp_ok", "q": q, "i": 5, "item": "blueprint-book", "no": 71})
	var out: Array = kinds.call(sent()).filter(func(c: Array) -> bool: return c[0] != "bp_get")  # (what is held is looked at)
	check(out == [["bp_page", 7], ["bp_set", 3], ["blueprint", 7], ["decon", 3], ["blueprint", 5], ["copy", 5]],
		"and go in the order they were given: %s" % [out])
	# The game refuses the change: the old one isn't built instead. After a later one that did arrive it is.
	q = pm.write(5, big, Callable(), 71)
	hold.call("blueprint", 5)
	input.place_blueprint(Vector2(10, 5), 0)
	var later: int = pm.write(5, big, Callable(), 71)
	input.place_blueprint(Vector2(20, 5), 0)
	sent()
	m.handle({"t": "bp", "q": q, "part": 1, "parts": 1, "s": "", "item": "", "i": 5, "err": "gone"})
	var refused: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "blueprint")
	m.handle({"t": "bp_ok", "q": later, "i": 5, "item": "blueprint", "no": 72})
	var placed: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "blueprint")
	check(refused.is_empty() and placed.size() == 1 and placed[0].get("x") == 20 * 256, "an order for a change that failed isn't given: %s %s" % [refused, placed])
	input.hold("")
	_forget_writes(pm)
	sent()


func _forget_writes(pm) -> void:
	pm._writes.clear()
	pm._line.clear()
	pm._asked.clear()


## Short strings the game doesn't answer: which are sent again, and which are a later version of another.
func _unanswered_writes(m) -> void:
	var pm = m.planners
	_forget_writes(pm)
	sent()
	m.handle({"t": "quals", "l": [["normal", 0, 1]], "up": 1})
	var heard := {}
	var write := func(name: String, slot: int, no: int) -> int:
		return pm.write(slot, "0" + name, func(_r: Dictionary, _t: String, info: Dictionary) -> void: heard[name] = info, no)
	var names := func(out: Array) -> Array: return out.map(func(c: Dictionary) -> String: return str(c.get("s", "")).substr(1))
	# x was in slot 5 and has moved; y lies there now.
	write.call("x", 5, 70)
	write.call("y", 5, 80)
	sent()
	pm.advance(pm.STILL + 0.1, 2.1)
	check(names.call(sent()) == ["x", "y"] and heard.is_empty(), "two items that were in one slot: both changes are sent again")
	var q: int = write.call("y2", 5, 80)
	sent()
	pm.advance(pm.STILL + 0.1, 2.1)
	check(names.call(sent()) == ["x", "y2"] and heard.keys() == ["y"] and heard["y"].get("over") == true, "of two changes to one item the later: %s" % [heard])
	# The item has a new number once a change is in it, which the next change names.
	write.call("y3", 5, 80)
	m.handle({"t": "bp_ok", "q": q, "i": 5, "item": "blueprint", "no": 81})
	write.call("y4", 5, 81)
	sent()
	pm.advance(pm.STILL + 0.1, 2.1)
	check(names.call(sent()) == ["x", "y4"] and heard.has("y3") and heard["y3"].get("over") == true, "also when its number has changed between them")
	_forget_writes(pm)
	# The cursor's stack: another record taken into it isn't a later version of the change, and is not written over.
	heard.clear()
	write.call("nudged", -1, 90)
	write.call("taken", -1, -1)
	sent()
	pm.advance(pm.STILL + 0.1, 2.1)
	check(names.call(sent()) == ["taken"] and heard.has("nudged") and heard["nudged"].get("over") == false, "another record taken into the cursor: the change before it is kept, not sent again: %s" % [heard])
	_forget_writes(pm)
	# An older bridge doesn't answer a refusal.
	m.handle({"t": "quals", "l": [["normal", 0, 1]]})
	heard.clear()
	write.call("old", 5, 0)
	write.call("cursor", -1, 0)
	sent()
	pm.advance(pm.STILL_BLIND + 0.1, 5.1)
	check(names.call(sent()) == ["cursor"] and str(heard.get("old", {}).get("err", "")) != "", "an older bridge: a change for a slot isn't sent again, whatever lies there by now")
	_forget_writes(pm)
	sent()


func _planners(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var m = ui.model
	var pl = ui.planners
	ui.close_all()
	player.cursor_item = ""
	ui.hand = {}
	sent()

	# --- exchange strings: one Factorio 2.1.23 wrote (export_stack), decoded and written again --------
	var decoded := BpString.decode(FACTORIO_STRING)
	check(BpString.kind(decoded) == "blueprint" and BpString.label(decoded) == "Belt to chest"
		and BpString.icons(decoded) == [["item", "transport-belt"], ["item", "iron-chest"]], "a string from Factorio decodes: label, icons")
	check(BpString.components(decoded) == [["transport-belt", 3, "entity"], ["stone-path", 2, "tile"], ["inserter", 1, "entity"],
		["iron-chest", 1, "entity"]], "its components, most first: %s" % [BpString.components(decoded)])
	var again := BpString.decode(BpString.encode(decoded))
	check(BpString._plain(again) == BpString._plain(decoded) and BpString.encode(decoded).begins_with("0e"), "and encodes back to the same record (zlib, base64, version 0)")
	check(BpString.decode("not a string").is_empty() and BpString.decode("0" + Marshalls.utf8_to_base64("x")).is_empty(), "anything else decodes to nothing")
	var trimmed := decoded.duplicate(true)
	BpString.remove_component(trimmed, "transport-belt", "entity")
	check(BpString.components(trimmed).size() == 3 and not BpString.components(trimmed).any(func(c): return c[0] == "transport-belt"),
		"taking a component out removes every one of it")

	# --- the library: add, books, move, search, keep in user:// -----------------------------------
	BpLibrary.save_path = "user://test-blueprint-library.json"
	DirAccess.remove_absolute(BpLibrary.save_path)
	pl.library.load_file()
	var lib = pl.library
	check(lib.records.is_empty(), "a fresh library is empty")
	check(pl.import_string(FACTORIO_STRING), "Import string adds a pasted Factorio string to My blueprints")
	lib.add([], m.planners.empty("blueprint_book"))
	lib.add([], BpString.empty("deconstruction_planner"))
	check(lib.records.size() == 3 and BpString.kind(lib.records[1]) == "blueprint_book", "new book and planner from the library's buttons")
	check(lib.into_book([], 0, 1) and lib.records.size() == 2 and lib.list_at([0]).size() == 1, "a blueprint dropped on a book goes in as a page")
	lib.add([0], decoded)
	check(lib.list_at([0]).size() == 2 and int(BpString.pages(lib.records[0])[1][0]) == 1, "pages are numbered in order")
	check(lib.search("chest").size() == 2 and lib.search("chest")[0][0] == [0, 0], "search finds labels inside books: %s" % [lib.search("chest").map(func(e): return e[0])])
	lib.move([], 1, 0)
	check(BpString.kind(lib.records[0]) == "deconstruction_planner", "drag moves a record")
	lib.out_of_book([1], 0)
	check(lib.records.size() == 3 and lib.list_at([1]).size() == 1, "a page dragged out of the book goes up a level")
	var reloaded := BpLibrary.new()
	check(reloaded.records.size() == 3 and BpString.label(reloaded.records[2]) == "Belt to chest", "the library is kept in user:// and read back")
	_two_libraries(decoded)
	lib.save()
	_library_behind_window(pl, decoded)

	# --- the window (B): tabs, take into the cursor, open books, the game's tab ---------------------
	var ev := Controls.key_event(KEY_B)
	ev.pressed = true
	get_viewport().push_input(ev)
	await get_tree().process_frame
	check(pl.library_window.is_open() and ui.is_open(), "B opens the blueprint library")
	check(sent_one("bp_lib").size() > 0, "and asks the mod for the game's and the player's libraries")
	m.handle({"t": "bpl", "src": "game", "who": "", "l": [[1, "blueprint", "Smelter", [["item", "stone-furnace"]]]]})
	m.handle({"t": "bpl", "src": "player", "who": "owner", "l": [[1, "blueprint-book", "Trains", []], [2, "upgrade-planner", "", []]]})
	await get_tree().process_frame
	check(m.planners.game_library.size() == 1 and m.planners.player_name == "owner" and _find_button(pl.library_window, "owner's blueprints") != null,
		"a taken-over player's library gets its own tab")
	check(ui.window.side == pl.library_window and ui.window._char_caption.text == "Blueprint library",
		"the library is the right half of one window with the inventory, titled Blueprint library")
	var grid_slots: Array = pl.library_window.record_slots()
	check(grid_slots.size() == 3, "My blueprints lists its three records")
	check(_texts(pl.library_window).has("Belt to chest"), "the list view shows each record's name beside its picture")
	grid_slots[2].clicked.emit(MOUSE_BUTTON_LEFT, false)
	var written := sent_one("bp_set")
	check(written.get("i") == -1 and BpString.label(BpString.decode(str(written.get("s", "")))) == "Belt to chest",
		"clicking a record writes it into the mod's cursor stack (bp_set -1)")
	m.handle({"t": "bp_ok", "q": int(written.get("q", 0)), "i": -1, "item": "blueprint"})
	check(player.cursor_item == "blueprint" and player.cursor_slot == -1, "and holds it from there")
	player.cursor_item = ""
	grid_slots[1].clicked.emit(MOUSE_BUTTON_RIGHT, false)
	await get_tree().process_frame
	check(pl.library_window.path == [1] and pl.library_window.record_slots().size() == 1,
		"right click on a book opens it in place")
	pl.library_window._go_back()
	check(pl.library_window.path == [] and not pl.library_window._forward.disabled, "back returns from the book, forward is offered")
	pl.library_window._go_forward()
	check(pl.library_window.path == [1], "and forward goes into it again")
	pl.library_window._go_up()
	pl.library_window.view = "grid"
	pl.library_window.refresh()
	check(pl.library_window.record_slots().size() == 3 and pl.library_window.find_child("View_grid", true, false) != null,
		"the small icons view lists the same records")
	pl.library_window.view = "list"
	pl.library_window.show_tab("game")
	await get_tree().process_frame
	var game_slots: Array = pl.library_window.record_slots()
	game_slots[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	var rec := sent_one("bp_rec")
	check(rec.get("src") == "game" and rec.get("ix") == 1 and rec.get("to") == -1, "a game record goes straight into the cursor (bp_rec to -1)")
	pl.library_window.show_tab("mine")
	pl.library_window.open(false)
	check(ui.window.side == null and not ui.window.visible, "closing the library closes its window")

	# --- the mod's string in parts, and its answers ---------------------------------------------------
	var got := []
	var q: int = m.planners.export_stack(7, func(r, _t, info): got.append([r, info]))
	check(sent_one("bp_get").get("i") == 7, "bp_get asks for slot 7")
	m.handle({"t": "bp", "q": q, "part": 2, "parts": 2, "s": FACTORIO_STRING.substr(100), "item": "blueprint", "i": 7})
	check(got.is_empty(), "a string waits for all its parts")
	m.handle({"t": "bp", "q": q, "part": 1, "parts": 2, "s": FACTORIO_STRING.substr(0, 100), "item": "blueprint", "i": 7})
	check(got.size() == 1 and BpString.label(got[0][0]) == "Belt to chest" and m.planners.version == 562954249895938,
		"then decodes, and the game's version is kept for new records")
	var long_label := ""
	for i in 3000:  # digits that don't compress much
		long_label += str(hash(i))
	var big := decoded.duplicate(true)
	BpString.body(big)["label"] = long_label
	m.planners.write(0, big)
	var parts: Array = sent().filter(func(c): return c.get("t") == "bp_set")
	check(parts.size() >= 2 and parts.all(func(c): return c.has("d") and int(c["parts"]) == parts.size()), "a long string goes to the mod in parts")
	m.handle({"t": "bp_ok", "q": int(parts[0].get("q", 0)), "i": 80, "item": "blueprint"})
	_big_upload(m)
	_unanswered_writes(m)
	m.handle({"t": "quals", "l": [["normal", 0, 1], ["uncommon", 1, 1], ["rare", 2, 0]]})
	check(m.planners.unlocked_qualities() == ["normal", "uncommon"], "quals: the qualities the force has")
	m.handle({"t": "hist", "h": 12, "what": "blueprint"})
	check(player.remembered == [[12, "blueprint"]], "hist: the mod's undo entry goes on the player's undo list")

	# --- the blueprint window: from an inventory slot, edited, saved back ---------------------------------
	m.set_inventory_slots([["blueprint", 1], ["deconstruction-planner", 1], ["upgrade-planner", 1], ["blueprint-book", 1]], 80)
	ui.window.open_crafting(true)
	click_main(ui, 1, MOUSE_BUTTON_RIGHT)
	var get_cmd := sent_one("bp_get")
	check(get_cmd.get("i") == 1 and player.cursor_item == "", "right click on a blueprint in the inventory asks for it (no half stack picked up)")
	m.handle({"t": "bp", "q": int(get_cmd.get("q", 0)), "part": 1, "parts": 1, "s": FACTORIO_STRING, "item": "blueprint", "i": 1})
	await get_tree().process_frame
	var bw = pl.bp_window
	check(bw.is_open() and bw._title.text == "Blueprint item" and (bw._sub["caption"] as Label).text == "Belt to chest"
		and _texts(bw).has("Components ⓘ") and _texts(bw).has("Preview"),
		"its window (Blueprint item) opens with the name, components and preview")
	var comps: Array = bw.find_child("Components", true, false).get_children().filter(func(c): return c is Slot)
	check(comps.size() == 4 and comps[0].item == "transport-belt" and comps[0].count == 3, "the components show with their counts")
	comps[2].clicked.emit(MOUSE_BUTTON_LEFT, false)  # the inserter
	(bw._sub["pencil"] as Button).pressed.emit()
	check((bw._sub["edit"] as LineEdit).visible, "the pencil turns the name into a text box")
	# Its icon button: the chooser takes the keyboard, which must not end the renaming.
	await get_tree().process_frame
	var name_icon := bw.find_child("BlueprintNameIconButton", true, false) as Button
	check(name_icon != null, "the blueprint's name box has the icon button")
	if name_icon != null:
		name_icon.pressed.emit()
		await get_tree().process_frame
		await get_tree().process_frame
		check(ui.picker.is_open() and (bw._sub["edit"] as LineEdit).visible, "the name stays a text box under the chooser")
		var chosen: Callable = ui.picker._callback
		ui.picker.close()
		chosen.call("virtual", "signal-A")
		await get_tree().process_frame
		check((bw._sub["edit"] as LineEdit).visible and (bw._sub["edit"] as LineEdit).text.contains("[virtual-signal=signal-A]"),
			"and gets the picked icon's tag: %s" % (bw._sub["edit"] as LineEdit).text)
	(bw._sub["edit"] as LineEdit).text = "Edited"
	(bw._sub["edit"] as LineEdit).text_submitted.emit("Edited")
	check((bw._sub["caption"] as Label).text == "Edited", "Enter renames it")
	var belt_no := int(BpString._list(BpString.body(bw.record).get("entities"))[0].get("entity_number", 0))
	bw.preview_clicked(belt_no, MOUSE_BUTTON_RIGHT)
	check(bw.removed.has(belt_no) and BpString.components(bw.result())[0][1] == 2, "right click in the preview removes an entity")
	bw.preview_clicked(belt_no, MOUSE_BUTTON_LEFT)
	check(not bw.removed.has(belt_no), "left click restores it")
	(bw.find_child("SnapToGrid", true, false) as CheckBox).button_pressed = true
	(bw.find_child("SnapX", true, false) as LineEdit).text = "6"
	(bw.find_child("SnapX", true, false) as LineEdit).text_changed.emit("6")
	(bw.find_child("AbsoluteSnapping", true, false) as CheckBox).button_pressed = true
	await get_tree().process_frame
	(bw.find_child("Save", true, false) as Button).pressed.emit()
	var saved := sent_one("bp_set")
	var out := BpString.decode(str(saved.get("s", "")))
	var body: Dictionary = BpString._plain(BpString.body(out))
	check(saved.get("i") == 1 and BpString.label(out) == "Edited" and not BpString.components(out).any(func(c): return c[0] == "inserter")
		and body.get("snap-to-grid") == {"x": 6, "y": 1} and body.get("absolute-snapping") == true,
		"Save writes it back to its slot: label, a component taken out, snap to grid, absolute snapping: %s" % [body.keys()])
	check(not bw.is_open(), "and closes the window")

	# --- the book window: pages, the active one, reorder, open a page --------------------------------------
	var book: Dictionary = m.planners.empty("blueprint_book")
	var page_b := decoded.duplicate(true)
	BpString.body(page_b)["label"] = "Second"
	BpString.set_pages(book, [decoded, page_b])
	pl.edit(book, {"kind": "slot", "slot": 4})
	await get_tree().process_frame
	var bk = pl.book_window
	var pages: Array = _slots_named(bk, "Page")
	check(bk._sub["edit"].has_node("BookNameIconButton") and pl.planner_window._sub["edit"].has_node("PlannerNameIconButton")
		and bk.picker == ui.picker, "a book's and a planner's name box have the icon button")
	check(bk.is_open() and ui.window.side == bk and ui.window._char_caption.text == "Blueprint book" and pages.size() == 2 and pages[0].marked,
		"a book is the right half of one window with the inventory, its pages listed, the active one framed")
	check(_texts(bk).has("Second") and bk.find_child("AddPage", true, false) != null, "each page with its name, and an empty slot to add one")
	bk._page_dropped(1, bk._owner, 0)
	check(BpString.label(BpString.pages(bk.record)[0][1]) == "Second", "dragging a page reorders the book")
	check(int(BpString.body(bk.record)["active_index"]) == 1, "the active page stays the same one when a page is dragged over it")
	# A book with an empty slot: its active_index is the slot, not the place in the list.
	var gappy: Dictionary = {"blueprint_book": {"item": "blueprint-book", "active_index": 2, "blueprints": [
		{"index": 0, "blueprint": {"item": "blueprint", "label": "A"}},
		{"index": 2, "blueprint": {"item": "blueprint", "label": "B"}}]}}
	check(bk.active_at(gappy) == 1, "a book with an empty slot: the active page is found by its slot")
	var real: Dictionary = bk.record
	bk.record = gappy
	bk.add_page({"blueprint": {"item": "blueprint", "label": "C"}})
	check(BpString.pages(gappy).map(func(p: Array) -> int: return int(p[0])) == [0, 2, 3]
		and int(BpString.body(gappy)["active_index"]) == 2, "a book written back keeps its empty slot")
	bk.record = real
	bk._show()
	pages = _slots_named(bk, "Page")
	pages[1].clicked.emit(MOUSE_BUTTON_RIGHT, false)
	check(bw.is_open() and bk.is_open() and str(bw.source.get("kind")) == "page" and (bw._sub["caption"] as Label).text == "Belt to chest",
		"right click opens a page in the blueprint window, over the book")
	bw._set_label("Page edited")
	(bw.find_child("Save", true, false) as Button).pressed.emit()
	check(not bw.is_open() and BpString.label(BpString.pages(bk.record)[1][1]) == "Page edited", "saving the page puts it back into the book")
	check(sent_one("bp_set").is_empty(), "the book isn't written while it is open")
	# Another page taken out while a page's window is open: the edit goes to its own page, not to the one now at its place.
	var three: Dictionary = m.planners.empty("blueprint_book")
	var page_c := decoded.duplicate(true)
	BpString.body(page_c)["label"] = "Third"
	BpString.set_pages(three, [decoded, page_b, page_c])
	var two: Dictionary = bk.record
	bk.record = three
	bk._show()
	_slots_named(bk, "Page")[1].clicked.emit(MOUSE_BUTTON_RIGHT, false)
	bk.remove_page(0)
	bw._set_label("Second edited")
	(bw.find_child("Save", true, false) as Button).pressed.emit()
	var labels: Array = BpString.pages(bk.record).map(func(p: Array) -> String: return BpString.label(p[1]))
	check(labels == ["Second edited", "Third"], "a page saved after the pages moved goes back to its own place: %s" % [labels])
	bk.record = two
	bk.view = "slots"
	bk._show()
	check(_slots_named(bk, "Page").size() == 2, "the large icons view shows the same pages")
	ui.close_all()
	check(sent_one("bp_set").get("i") == 4 and ui.window.side == null, "closing the book writes it to its slot, as Factorio keeps every change")
	# A click on a page takes it out of the book into the cursor; the active page stays the same page.
	var book2: Dictionary = m.planners.empty("blueprint_book")
	BpString.set_pages(book2, [decoded, page_b])
	BpString.body(book2)["active_index"] = 1
	pl.edit(book2, {"kind": "slot", "slot": 4})
	await get_tree().process_frame
	sent()
	_slots_named(bk, "Page")[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	var writes: Array = sent().filter(func(c): return c.get("t") == "bp_set")
	check(writes.size() == 1 and writes[0].get("i") == 0 and BpString.label(BpString.decode(str(writes[0].get("s", "")))) == "Belt to chest"
		and BpString.pages(bk.record).size() == 2,
		"click on a page: it goes into a free inventory slot (bp_set 0), and stays in the book until it is there")
	_slots_named(bk, "Page")[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(sent_one("bp_set").is_empty(), "a second click meanwhile makes no second one")
	m.handle({"t": "bp_ok", "q": int(writes[0].get("q", 0)), "i": 5, "item": "blueprint", "no": 60})
	var book_write := sent_one("bp_set")
	check(BpString.pages(bk.record).size() == 1 and BpString.label(BpString.pages(bk.record)[0][1]) == "Second"
		and int(BpString.body(bk.record)["active_index"]) == 1 and book_write.get("i") == 4
		and BpString.pages(BpString.decode(str(book_write.get("s", "")))).size() == 1,
		"then the book loses it and is written back, its slot left empty; the active page stays \"Second\"")
	check(player.cursor_item == "blueprint" and player.cursor_slot == 0 and str(ui.hand.get("role", "")) == "main" and int(ui.hand.get("index", 0)) == 5,
		"and the hand holds that inventory stack, not the library's (-1): %s" % [ui.hand])
	# However the hand is emptied, the stack stays in the inventory: Q, an empty slot, another item, closing the window.
	var with_page := [["blueprint", 1], ["deconstruction-planner", 1], ["upgrade-planner", 1], ["blueprint-book", 1], ["blueprint", 1]]
	m.set_inventory_slots(with_page, 80)
	ui._check_hand("blueprint")
	var no_loss := func() -> bool:
		return not sent().any(func(c): return c.get("t") in ["bp_del", "bp_set", "drop"])
	var hold_page := func() -> void:
		pl._hold_stack(5, "blueprint")
		sent()
	check(int(ui.hand.get("index", 0)) == 5 and not ui.hand.has("await"), "held on as the slots show it: %s" % [ui.hand])
	ui.clear_cursor()
	check(player.cursor_item == "" and ui.hand.is_empty() and no_loss.call(), "Q puts it back in its slot: nothing is destroyed")
	hold_page.call()
	click_main(ui, 12, MOUSE_BUTTON_LEFT)
	var put_down := sent_one("move")
	check(put_down.get("from") == "main" and put_down.get("fi") == 5 and put_down.get("to") == "main" and put_down.get("ti") == 12 and player.cursor_item == "",
		"a click on an empty slot puts it there: %s" % [put_down])
	hold_page.call()
	click_main(ui, 2, MOUSE_BUTTON_LEFT)
	check(player.cursor_item == "deconstruction-planner" and no_loss.call(), "picking up something else leaves it in its slot")
	hold_page.call()
	bk.close()
	ui.close_all()
	check(no_loss.call(), "and so does closing the window")
	ui.clear_cursor()
	# No free slot: the page stays in the book, the cursor gets a copy.
	var full: Array = []
	full.resize(80)
	full.fill(["iron-plate", 100])
	m.set_inventory_slots(full, 80)
	pl.edit(book2, {"kind": "slot", "slot": 4})
	sent()
	_slots_named(bk, "Page")[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	writes = sent().filter(func(c): return c.get("t") == "bp_set")
	check(writes.size() == 1 and writes[0].get("i") == -1 and BpString.pages(bk.record).size() == 2,
		"with the inventory full the page stays in the book and the cursor gets a copy")
	# The bridge says it could not (its last slot went meanwhile): the same.
	m.set_inventory_slots(with_page, 80)
	_slots_named(bk, "Page")[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	m.handle({"t": "bp", "q": int(sent_one("bp_set").get("q", 0)), "part": 1, "parts": 1, "s": "", "item": "", "i": 0, "err": "It couldn't be written there"})
	check(sent_one("bp_set").get("i") == -1 and BpString.pages(bk.record).size() == 2, "nor does it leave the book when the bridge couldn't write it")
	# A library's book (opened from the search): a copy, the book keeps its page.
	pl.edit(book2, {"kind": "library", "path": [99]})
	sent()
	_slots_named(bk, "Page")[0].clicked.emit(MOUSE_BUTTON_LEFT, false)
	writes = sent().filter(func(c): return c.get("t") == "bp_set")
	check(writes.size() == 1 and writes[0].get("i") == -1 and BpString.pages(bk.record).size() == 2, "a page of a library's book is a copy")
	bk.close()
	m.set_inventory_slots(with_page.slice(0, 4), 80)
	ui.hand = {}
	player.hold("")
	bk.remove_page(0)
	sent()
	# The book's upgrade button: an upgrade planner's mappings applied to every page.
	var planner := {"upgrade_planner": {"item": "upgrade-planner", "settings": {"mappers": [
		{"index": 0, "from": {"type": "entity", "name": "transport-belt"}, "to": {"type": "entity", "name": "fast-transport-belt"}}]}}}
	var changed: int = bk.apply_upgrade(planner)
	check(changed > 0 and BpString.components(BpString.pages(bk.record)[0][1]).any(func(c): return c[0] == "fast-transport-belt"),
		"the book's upgrade button maps every page's entities (%d)" % changed)
	# The blueprint window's header: Factorio's six buttons; select new contents, upgrade.
	pl.edit(decoded, {"kind": "slot", "slot": 1})
	await get_tree().process_frame
	check(bw.find_child("ReselectButton", true, false) != null and bw.find_child("UpgradeButton", true, false) != null
		and (bw.find_child("ParametriseButton", true, false) as Button).disabled and bw.find_child("DeleteButton", true, false) != null
		and _find_checkbox(bw, "Tiles") == null, "the blueprint window's header has Factorio's six buttons (parametrise can't be used), and no Include section")
	bw.apply_upgrade(planner)
	check(BpString.components(bw.result()).any(func(c): return c[0] == "fast-transport-belt"), "upgrade: the planner's mappings applied to the blueprint")
	(bw.find_child("ReselectButton", true, false) as Button).pressed.emit()
	check(not bw.is_open() and player.cursor_tool == "blueprint" and player.reselect_slot == 1, "select new contents: the blueprint tool, aimed at this blueprint")
	m.handle({"t": "bp_ok", "q": 0, "i": 1, "item": "blueprint", "new": 1})
	check(sent_one("bp_get").get("i") == 1, "and when the mod has filled it, its window opens again")
	player.cursor_tool = ""
	player.reselect_slot = 0
	ui.close_all()
	# Import string and a new book are on the shortcut bar, as in Factorio (not in the library).
	check(ui.shortcuts._buttons.has("import") and ui.shortcuts._buttons.has("book") and pl.library_window.find_child("ImportString", true, false) == null,
		"Import string and New blueprint book are shortcut bar buttons; the library has no buttons of its own")
	sent()
	ui._on_shortcut("book")
	var nb := sent_one("bp_set")
	check(nb.get("i") == -1 and BpString.kind(BpString.decode(str(nb.get("s", "")))) == "blueprint_book", "the book shortcut puts a new book in the cursor")
	ui._on_shortcut("import")
	check(pl._string_box.visible and pl._string_mode == "import", "the import shortcut opens the string box")
	pl._string_text.text = FACTORIO_STRING
	pl._on_string_ok()
	var imp := sent_one("bp_set")
	check(imp.get("i") == -1 and BpString.label(BpString.decode(str(imp.get("s", "")))) == "Belt to chest", "Import puts the blueprint in the cursor, as Factorio does")

	# --- the deconstruction and upgrade planners ------------------------------------------------------------
	var pw = pl.planner_window
	pl.edit(BpString.empty("deconstruction_planner"), {"kind": "slot", "slot": 2})
	await get_tree().process_frame
	check(pw.is_open() and ui.window.side == pw and ui.window._char_caption.text == "Deconstruction planner"
		and pw._title.text == "Deconstruction planner" and pw.find_child("EntityFilters", true, false).get_child_count() == 30,
		"the deconstruction planner joins the inventory: its Entities tab has 30 filters")
	check(_texts(pw).has("Trees/rocks only") and _find_button(pw, "Whitelist") != null and _find_button(pw, "Tiles") != null,
		"Trees/rocks only, the Whitelist / Blacklist switch and the Tiles tab")
	pw.set_filter("entity_filters", 0, "wooden-chest")
	pw.set_filter("entity_filters", 3, "iron-chest")
	# Factorio's filters are entity and tile prototypes, not items: the choosers list those (an item like iron-plate has no entity).
	pw._filter_clicked("entity_filters", 5, MOUSE_BUTTON_LEFT)
	var entity_kinds: Array = pw.picker._kinds.duplicate()
	pw.picker.close()
	_find_button(pw, "Blacklist").pressed.emit()
	await get_tree().process_frame
	(pw.find_child("Tab_tiles", true, false) as Button).pressed.emit()
	check(pw.find_child("TileFilters", true, false) != null and pw.find_child("EntityFilters", true, false) == null, "the Tiles tab: tile filters")
	pw._filter_clicked("tile_filters", 5, MOUSE_BUTTON_LEFT)
	check(entity_kinds == ["map_entity"] and pw.picker._kinds == ["tile"], "the filter choosers list entities and tiles, not items: %s, %s" % [entity_kinds, pw.picker._kinds])
	pw.picker.close()
	(pw.find_child("TileSelectionMode", true, false) as OptionButton).item_selected.emit(3)
	check(sent_one("bp_set").is_empty(), "nothing is written while the window is open")
	pw.close()
	var st: Dictionary = BpString._plain(BpString.body(BpString.decode(str(sent_one("bp_set").get("s", ""))))["settings"])
	check(st.get("entity_filters") == [{"name": "wooden-chest", "index": 0}, {"name": "iron-chest", "index": 3}]
		and st.get("entity_filter_mode") == 1 and st.get("tile_selection_mode") == 3,
		"closing it writes the filters (0-based, as 2.x writes them), blacklist and tile mode: %s" % [st])
	check(ui.window.side == null, "and takes it out of the window")
	# U2: Factorio 2.1.25's depleted-drill filter (the mod does it, depleted_drills.lua), greyed under Trees/rocks only.
	pl.edit(BpString.empty("deconstruction_planner"), {"kind": "slot", "slot": 2})
	await get_tree().process_frame
	var dd_box := pw.find_child("DepletedDrillsOnly", true, false) as CheckBox
	check(dd_box != null and not dd_box.disabled and dd_box.text == "Depleted mining drills only",
		"U2: the deconstruction planner has Depleted mining drills only")
	if dd_box != null:
		dd_box.toggled.emit(true)
	await get_tree().process_frame
	pw.close()
	var dd_st: Dictionary = BpString._plain(BpString.body(BpString.decode(str(sent_one("bp_set").get("s", ""))))["settings"])
	check(dd_st.get("zenith_depleted_drills") == true, "U2: ticked, the planner's settings carry it (the mod keeps it): %s" % [dd_st])
	var dd_trees := BpString.empty("deconstruction_planner")
	BpString.body(dd_trees)["settings"] = {"trees_and_rocks_only": true}
	pl.edit(dd_trees, {"kind": "slot", "slot": 2})
	await get_tree().process_frame
	dd_box = pw.find_child("DepletedDrillsOnly", true, false) as CheckBox
	check(dd_box != null and dd_box.disabled, "U2: greyed while Trees/rocks only is ticked")
	pw.close()
	sent()
	pl.edit(BpString.empty("upgrade_planner"), {"kind": "slot", "slot": 3})
	await get_tree().process_frame
	check(pw._title.text == "Upgrade planner" and _texts(pw).count("From") == 4 and pw.find_child("Mapper15_from", true, false) != null
		and pw.find_child("Mapper16_from", true, false) == null, "an empty upgrade planner: four From / To pairs, four rows")
	pw.set_mapper(0, "from", "transport-belt")
	pw.set_mapper(0, "to", "fast-transport-belt")
	pw.set_mapper(15, "from", "inserter")
	check(pw.find_child("Mapper16_from", true, false) != null, "filling the last row adds the next")
	pw.set_mapper(1, "from", "inserter", "rare", "<")
	pw.set_mapper(1, "to", "fast-inserter", "epic")
	check(pw.mapper_side(1, "from") == {"type": "entity", "name": "inserter", "quality": "rare", "comparator": "<"}
		and pw.mapper_side(1, "to") == {"type": "entity", "name": "fast-inserter", "quality": "epic"}, "a rule's qualities are kept")
	pw.set_mapper(1, "from", "inserter", "rare", "")
	check(not pw.mapper_side(1, "from").has("quality"), "any quality writes no quality")
	pw.set_mapper(1, "from", "")
	pw.set_mapper(1, "to", "")
	ui.close_all()
	st = BpString._plain(BpString.body(BpString.decode(str(sent_one("bp_set").get("s", ""))))["settings"])
	check((st.get("mappers") as Array).size() == 2 and st.get("mappers")[0] == {"index": 0, "from": {"type": "entity", "name": "transport-belt"}, "to": {"type": "entity", "name": "fast-transport-belt"}},
		"the mapper rules are written when it closes: %s" % [st.get("mappers")])

	# --- Alt+B's area: the new blueprint's window opens; the upgrade shortcut gives a new planner ------------
	player.hold("")
	player.cursor_tool = ""
	ui.hand = {}
	sent()
	m.handle({"t": "bp_ok", "q": 0, "i": 5, "item": "blueprint", "new": 1})
	check(sent_one("bp_get").get("i") == 5, "a blueprint made from an area opens its window (asks for it)")
	check(player.cursor_item == "blueprint" and pl.cursor_slot() == 5 and ui.hand_count() == 1, "A5: and it is in the hand, from its slot: %s" % [ui.hand])
	ui._check_hand("blueprint")
	var kept_waiting: bool = player.cursor_item == "blueprint" and pl.cursor_slot() == 5
	m.set_inventory_slots([["blueprint", 1], 0, 0, 0, ["blueprint", 1]], 80)
	ui._check_hand("blueprint")
	check(kept_waiting and player.cursor_item == "blueprint" and pl.cursor_slot() == 5 and not ui.hand.has("await"),
		"A5: it stays there while and after the inventory catches up, beside an older blueprint: %s" % [ui.hand])
	pl._on_deleted({"kind": "slot", "slot": 5})
	ui._check_hand(player.cursor_item)
	check(player.cursor_item == "" and ui.hand.is_empty(), "A5: trashing it empties the hand, the older blueprint stays out of it: %s" % [ui.hand])
	player.hold("iron-plate")
	m.handle({"t": "bp_ok", "q": 0, "i": 5, "item": "blueprint", "new": 1})
	check(player.cursor_item == "iron-plate" and ui.hand.is_empty(), "A5: something taken into the hand meanwhile is kept")
	player.hold("")
	Settings.set_value("interface", "new_blueprint_in_hand", false, false)
	m.handle({"t": "bp_ok", "q": 0, "i": 5, "item": "blueprint", "new": 1})
	check(player.cursor_item == "" and ui.hand.is_empty(), "A5: with interface/new_blueprint_in_hand off the hand stays empty")
	Settings.set_value("interface", "new_blueprint_in_hand", true, false)
	sent()
	ui.close_all()
	m.set_inventory_slots([], 80)
	ui._on_shortcut("upgrade")
	var up := sent_one("bp_set")
	check(up.get("i") == -1 and BpString.kind(BpString.decode(str(up.get("s", "")))) == "upgrade_planner",
		"the upgrade planner shortcut without one gives a new one in the cursor")

	# --- player_input: which stack, undo entries, quality, the selection highlight, book pages ---------------
	var world := WorldMirror.new()
	world.protos.add_entities([
		[1, "wooden-chest", "container", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
		[2, "tree-01", "tree", -0.4, -0.4, 0.4, 0.4, 40, 110, 40, 1, 1],
		[3, "transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
		[4, "assembling-machine-1", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 200, 200, 200, 3, 3],
		[5, "small-electric-pole", "electric-pole", -0.5, -0.5, 0.5, 0.5, 150, 100, 50, 1, 1],
		[6, "big-electric-pole", "electric-pole", -1.0, -1.0, 1.0, 1.0, 150, 100, 50, 2, 2],
	])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([70, 1, 2 * 256 + 128, 2 * 256 + 128, 0])
	world._add([0, 2, 3 * 256 + 128, 2 * 256 + 128, 0])
	world._add([71, 3, 4 * 256 + 128, 2 * 256 + 128, 0, {"d": 1}])
	world._add([72, 4, 8 * 256 + 128, 2 * 256 + 128, 0])
	world._add([73, 5, 3 * 256 + 128, 8 * 256 + 128, 0])
	world._add([74, 6, 25 * 256 + 128, 8 * 256 + 128, 0])
	var input := PlayerInput.new()
	input.world = world
	input.hud = hud
	input.rail_planner.pi = input  # (as its _ready does)
	# The build reach is the character's own (cinfo's build: research and other mods add to it).
	var info_before: Dictionary = hud.ui.model.character_info.duplicate()
	hud.ui.model.character_info = {"build": 250}
	check(is_equal_approx(input.build_reach(), 25.0), "a far-reach bonus (cinfo build 250) gives 25 tiles of build reach")
	hud.ui.model.character_info = {}
	check(is_equal_approx(input.build_reach(), 10.0), "without cinfo yet: Factorio's base 10 tiles")
	hud.ui.model.character_info = info_before
	# E on a blueprint's window saves it; with the setting off it closes and the change is lost.
	var e_ev := Controls.key_event(KEY_E)
	e_ev.pressed = true
	var e_results: Array = []
	for on: bool in [true, false]:
		Settings.set_value("interface", "e_confirms", on, false)
		pl.edit({"blueprint": {"item": "blueprint", "label": "old", "entities": [{"entity_number": 1, "name": "wooden-chest", "position": {"x": 0.5, "y": 0.5}}]}},
			{"kind": "slot", "slot": 1})
		pl.bp_window._set_label("new")
		sent()
		input._unhandled_input(e_ev)
		var written_back := sent_one("bp_set")
		e_results.append([pl.bp_window.is_open(), BpString.label(BpString.decode(str(written_back["s"]))) if not written_back.is_empty() else ""])
	Settings.set_value("interface", "e_confirms", true, false)
	check(e_results == [[false, "new"], [false, ""]], "A5: E saves the blueprint's window, off: closes it unsaved: %s" % [e_results])
	ui.close_all()
	sent()
	# Alt+B's new blueprint asks for its record once; the answer is the window's and the held one's.
	ui.hand = {}
	input.hold("")
	ui.player = input
	sent()
	m.handle({"t": "bp_ok", "q": 0, "i": 5, "item": "blueprint", "new": 1})
	var gets: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "bp_get")
	check(gets.size() == 1 and gets[0].get("i") == 5 and input.cursor_item == "blueprint" and input.planner_slot() == 5,
		"A5: a new blueprint in the hand is asked for once: %s" % [gets])
	if not gets.is_empty():
		m.handle({"t": "bp", "q": int(gets[0].get("q", 0)), "part": 1, "parts": 1, "s": FACTORIO_STRING, "item": "blueprint", "i": 5})
	check(pl.bp_window.is_open() and BpString.kind(pl.held_record) == "blueprint", "A5: that answer opens its window and is the held blueprint")
	ui.close_all()
	ui.hand = {}
	input.hold("")
	ui.player = player
	sent()
	input.hold("deconstruction-planner", -1)
	check(input.planner_slot() == -1 and sent_one("bp_get").get("i") == -1, "a planner held from the library is slot -1; its settings are fetched")
	var area := Rect2(1, 1, 5, 3)
	check(input.selected_by("decon", area, false).size() == 3, "a planner without filters takes everything in the box")
	pl.held_record = {"deconstruction_planner": {"settings": {"trees_and_rocks_only": true}}}
	check(input.selected_by("decon", area, false).map(func(e): return e.proto_id) == [2], "trees and rocks only: the tree")
	pl.held_record = {"deconstruction_planner": {"settings": {"entity_filters": [{"name": "wooden-chest", "index": 0}]}}}
	check(input.selected_by("decon", area, false).map(func(e): return e.proto_id) == [1], "a whitelist: the chest")
	check(input.selected_by("decon", area, true).map(func(e): return e.proto_id) == [3], "Shift (cancel): what is marked")
	# U2: with the depleted-drill filter, only the mining drills the alerts say have nothing left to mine.
	world.protos.add_entities([[7, "burner-mining-drill", "mining-drill", -1.0, -1.0, 1.0, 1.0, 120, 100, 80, 2, 2]])
	world._add([75, 7, 15 * 256, 15 * 256, 0])
	world._add([76, 7, 19 * 256, 15 * 256, 0])
	world._add([77, 1, 22 * 256 + 128, 15 * 256 + 128, 0])
	var alerts_was: Array = hud.ui.model.alerts.duplicate(true)
	hud.ui.model.alerts = [{"kind": "depleted", "count": 1, "entities": [{"position": Vector2(15, 15), "si": 1,
		"name": "burner-mining-drill", "unit": 75, "subject": ""}]}]
	var dd_area := Rect2(13, 13, 11, 4)
	pl.held_record = {"deconstruction_planner": {"settings": {}}}
	check(input.selected_by("decon", dd_area, false).size() == 3, "without the filter the planner takes both drills and the chest")
	pl.held_record = {"deconstruction_planner": {"settings": {"zenith_depleted_drills": true}}}
	check(input.selected_by("decon", dd_area, false).map(func(e): return e.unit) == [75], "U2: the depleted-drill filter: only the drill with nothing to mine")
	PlannerWindow.depleted_filter = false
	check(input.selected_by("decon", dd_area, false).size() == 3, "--depleted-drill-filter=off: as before")
	PlannerWindow.depleted_filter = true
	hud.ui.model.alerts = alerts_was
	pl.held_record = {"upgrade_planner": {"settings": {"mappers": [{"from": {"type": "entity", "name": "transport-belt"}, "index": 0}]}}}
	check(input.selected_by("upgrade", area, false).map(func(e): return e.proto_id) == [3], "an upgrade planner: what it maps")
	check(input.selected_by("blueprint", area, false).map(func(e): return e.proto_id).has(1)
		and not input.selected_by("blueprint", area, false).map(func(e): return e.proto_id).has(2), "a blueprint selection: buildings, not trees")
	# What the game takes (live-checked: tools/live_check.py --only plannerdiff): the selection box overlapping the area, a 3x3
	# machine whose middle is outside it, and a click on a point. (An upgrade planner with no mappings upgrades everything with a
	# next tier in the game, so it keeps highlighting everything.)
	pl.held_record = {"deconstruction_planner": {"settings": {}}}
	check(input.selected_by("decon", Rect2(6.5, 1, 1, 3), false).map(func(e): return e.proto_id) == [4]
		and input.selected_by("decon", Rect2(8.4, 2.4, 0, 0), false).map(func(e): return e.proto_id) == [4]
		and input.selected_by("decon", Rect2(6.0, 1, 0.5, 3), false).is_empty(),
		"a planner's box takes what it overlaps, not only what has its middle inside: a 3x3 machine at its edge, a click on a point")
	# A held pole's wires go to the poles within the shorter of the two reaches: a big pole (30) held 8.5 tiles from a small
	# one (7.5) wires only the big pole at 13.5, not the small one.
	var eprops_was: Dictionary = m.eprops.duplicate()
	m.eprops[5] = {"under": 0.0, "wire": 7.5, "supply": 2.5, "x": {}}
	m.eprops[6] = {"under": 0.0, "wire": 30.0, "supply": 2.0, "x": {}}
	input._update_reach(world.protos.entity(6), Vector2(11.5, 8.5))
	var big_lines: int = (input._reach_mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	input._update_reach(world.protos.entity(5), Vector2(8.5, 8.5))
	var small_lines: int = (input._reach_mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	check(big_lines == 2 and small_lines == 2, "a pole's build preview wires only to poles within both reaches (vertices: big pole %d, small pole %d)" % [big_lines, small_lines])
	m.eprops = eprops_was
	input.hold("wooden-chest")
	input.cycle_quality(1)
	check(input.cursor_quality == "uncommon", "the next quality the force has")
	input.cycle_quality(1)
	check(input.cursor_quality == "uncommon", "and no further than it has")
	input.hold("transport-belt")
	check(input.cursor_quality == "normal", "another item starts at normal")
	input.remember_mod(40, "deconstruction")
	sent()
	input.undo()
	check(sent_one("undo").get("h") == 40, "Ctrl+Z on a mod entry sends undo with its id")
	input.redo()
	check(sent_one("redo").get("h") == 40, "Ctrl+Y redo")
	input._remember({"do": "build", "item": "wooden-chest", "x": 2.5, "y": 2.5, "d": 0})
	input.undo()
	check(sent_one("decon").get("nh") == 1, "undoing a build marks it with nh, so the mod doesn't remember the undo itself")
	# Factorio 2.0: undoing (or redoing) an action more than a minute old asks first (Settings → Interface →
	# Show undo/redo confirmation dialogs, on), in Factorio's words with what it was (`hist` n, nm).
	pl.model.handle({"t": "hist", "h": 41, "what": "tiles", "n": 40, "nm": "concrete"})
	pl.model.handle({"t": "hist", "h": 41, "what": "tiles", "n": 41, "nm": "concrete"})
	check(pl.model.history_info.get(41, {}).get("n") == 41, "a drag's entry sent again updates its count")
	input.remember_mod(41, "tiles")
	(input._undo.back() as Dictionary)["at"] = Time.get_ticks_msec() - 3 * 60000 - 500
	sent()
	input.undo()
	var uc = pl.undo_confirm
	check(uc.is_open() and sent_one("undo").is_empty()
		and uc.question_text() == "Are you sure you want to undo an action from 3 minutes ago?\n\nUndo placement of Concrete (× 41)",
		"undo of an action 3 minutes old asks first, in Factorio's words: %s" % uc.question_text())
	input.undo()
	check(uc.is_open() and sent_one("undo").is_empty(), "Ctrl+Z again while it asks does nothing more")
	uc.confirm()
	check(not uc.is_open() and sent_one("undo").get("h") == 41, "Undo undoes it")
	input.redo()
	check(sent_one("redo").get("h") == 41 and not uc.is_open(), "redo right after doesn't ask (it was undone just now)")
	(input._undo.back() as Dictionary)["at"] = Time.get_ticks_msec() - 2 * 60000
	input.undo()
	check(uc.is_open(), "an old one asks again")
	check(pl.escape() and not uc.is_open() and sent_one("undo").is_empty() and int((input._undo.back() as Dictionary).get("h", 0)) == 41,
		"Esc (as Cancel) closes it, nothing undone")
	(input._undo.back() as Dictionary)["at"] = Time.get_ticks_msec() - 30000
	input.undo()
	check(not uc.is_open() and sent_one("undo").get("h") == 41, "half a minute old: no question")
	(input._redo.back() as Dictionary)["at"] = Time.get_ticks_msec() - 61000
	input.redo()
	check(uc.is_open() and uc.question_text().begins_with("Are you sure you want to redo an action from 1 minute ago?")
		and uc.question_text().ends_with("Redo placement of Concrete (× 41)"), "redo asks too: %s" % uc.question_text())
	uc.close()
	Settings.set_value("interface", "undo_confirm", false)
	input.redo()
	check(not uc.is_open() and sent_one("redo").get("h") == 41, "with Show undo/redo confirmation dialogs off, at once")
	Settings.set_value("interface", "undo_confirm", true)
	check(UndoConfirm.describe(true, "wire", 1, "red") == "Undo addition of red wire"
		and UndoConfirm.describe(false, "wire removal", 3, "copper") == "Redo removal of copper wires (× 3)"
		and UndoConfirm.describe(true, "blueprint", 12, "") == "Undo construction of 12 entities"
		and UndoConfirm.describe(true, "mine", 1, "wooden-chest") == "Undo deconstruction of Wooden chest"
		and UndoConfirm.describe(true, "tile removal", 5, "") == "Undo removal of 5 tiles"
		and UndoConfirm.age_text(3 * 3600 * 1000) == "3 hours", "the undo tooltip's words for wires, entities and tiles")
	input.hold("blueprint-book", -1)
	pl.held_record = book
	BpString.body(pl.held_record)["active_index"] = 0
	sent()
	input._cycle_book(1)
	check(sent_one("bp_page").get("a") == 2 and int(BpString.body(pl.held_record)["active_index"]) == 1, "Shift+wheel: the book's next page")
	input._cycle_book(1)
	check(sent_one("bp_page").get("a") == 1, "round to the first again")
	# Factorio's selection colours (item.lua's border_color): select, Shift, right-drag.
	check(PlayerInput.selection_color("decon", false) == Color8(255, 24, 24) and PlayerInput.selection_color("decon", true) == Color8(239, 153, 34)
		and PlayerInput.selection_color("upgrade", false) == Color8(71, 255, 73) and PlayerInput.selection_color("upgrade", false, true) == Color8(246, 255, 0)
		and PlayerInput.selection_color("blueprint", false) == Color8(57, 156, 251) and PlayerInput.selection_color("copy", false) == Color(1, 1, 1),
		"selection boxes in Factorio's colours: deconstruct red, cancel orange, upgrade green, downgrade yellow, blueprint blue, copy white")
	# Owner's #21: the copied buildings follow the mouse where Factorio pastes them. A clipboard real
	# Factorio 2.1.23 sent (three chests and an assembler) and where its paste put them.
	world.protos.add_entities([[4, "assembling-machine-1", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 150, 150, 150, 3, 3]])
	var clip := [{"p": 1, "at": Vector2(-3, -1), "d": 0}, {"p": 1, "at": Vector2(-2, -1), "d": 0},
		{"p": 1, "at": Vector2(-1, -1), "d": 0}, {"p": 4, "at": Vector2(2, 0), "d": 0}]
	for c in [[Vector2(20.3, 20.6), 0, [Vector2(17.5, 19.5), Vector2(22.5, 20.5)]], [Vector2(40.7, 20.2), 0, [Vector2(37.5, 19.5), Vector2(42.5, 20.5)]],
			[Vector2(60.2, 20.9), 4, [Vector2(61.5, 17.5), Vector2(60.5, 22.5)]]]:
		input.ground = c[0]
		input.build_dir = c[1]
		var centre := input._paste_centre(clip[0], c[1] / 4)
		var first: Vector2 = clip[0]["at"]
		var asm: Vector2 = clip[3]["at"]
		if c[1] == 4:
			first = Vector2(-first.y, first.x)
			asm = Vector2(-asm.y, asm.x)
		check((centre + first).is_equal_approx(c[2][0]) and (centre + asm).is_equal_approx(c[2][1]),
			"pasting at %s turned %d: the preview's chest and assembler where Factorio puts them: %s %s" % [c[0], c[1], centre + first, centre + asm])
	input.build_dir = 0
	input._box_edges()
	check(input._drag_box.mesh == null and input._drag_box.get_child_count() == 4, "the selection box is only its border (four edges), as Factorio draws it")
	# A held blueprint: placed as the button goes down, with Factorio's build modes, and again along a drag.
	input.hold("blueprint", 1)
	pl.held_slot = 1
	pl.held_record = decoded.duplicate(true)
	sent()
	input.place_blueprint(Vector2(10, 5), 1)
	var bpc := sent_one("blueprint")
	check(bpc.get("bm") == 1 and bpc.get("i") == 1 and bpc.get("x") == 2560 and not bpc.has("sf"), "Shift+click places it forced (bm 1)")
	input.place_blueprint(Vector2(10, 5), 2)
	check(sent_one("blueprint").get("sf") == 1, "Ctrl+Shift+click super-forced")
	var step: Vector2i = pl.held_step(world.protos, 0)
	check(step.x >= 1 and step.y >= 1, "the blueprint's drag step is its size: %s" % [step])
	input._lmb_down = true
	input.has_ground = true
	input._bp_mode = 0
	input._bp_axis = Vector2.ZERO
	input._bp_last = Vector2(10, 5)
	input.ground = Vector2(10 + step.x * 2.2, 5.2)
	input._update_blueprint_drag()
	var placed: Array = sent().filter(func(c): return c.get("t") == "blueprint")
	check(placed.size() == 2 and placed[0].get("x") == int((10 + step.x) * 256) and placed[1].get("x") == int((10 + step.x * 2) * 256)
		and placed[0].get("y") == 5 * 256 and placed[0].get("bm") == 0, "dragging places it again every step along the drag: %s" % [placed])
	input._lmb_down = false
	input._bp_last = Vector2.INF
	# The upgrade planner's right-drag downgrades.
	input.hold("upgrade-planner", 3)
	input._reverse_from = Vector2(1, 1)
	input.ground = Vector2(6, 4)
	input._use_planner(false, true)
	var down := sent_one("upgrade")
	check(down.get("down") == 1 and down.get("i") == 3 and down.get("x1") == 256 and down.get("cancel") == 0, "right-drag with an upgrade planner: downgrade (down 1)")
	input._reverse_from = Vector2.INF
	# Ctrl+Shift with a deconstruction planner marks (sf 1), Shift alone cancels; the keys are held to the end.
	var shift_key := InputEventKey.new()
	shift_key.keycode = KEY_SHIFT
	shift_key.physical_keycode = KEY_SHIFT
	shift_key.pressed = true
	Input.parse_input_event(shift_key)
	Input.flush_buffered_events()
	var decons: Array = []
	var box_red: Array = []  # whether the box while dragging has the colour of marking, not of cancelling
	for ctrl: bool in [true, false]:
		for tool_held: bool in [false, true]:
			if tool_held:
				input.hold_tool("decon")
			else:
				input.hold("deconstruction-planner", 2)
			sent()
			var down_at := InputEventMouseButton.new()
			down_at.button_index = MOUSE_BUTTON_LEFT
			down_at.pressed = true
			down_at.shift_pressed = true
			down_at.ctrl_pressed = ctrl
			input.ground = Vector2(1, 1)
			input.has_ground = true
			input._mouse_button(down_at)
			input.ground = Vector2(6, 4)
			box_red.append(input.selection_color("decon", input.selecting_alt()) == PlayerInput.SELECT_COLORS["decon"])
			var up_at := down_at.duplicate() as InputEventMouseButton
			up_at.pressed = false
			input._input(up_at)
			var marked := sent_one("decon")
			decons.append([int(marked.get("i", -9)), int(marked.get("cancel", -1)), int(marked.get("sf", 0))])
	var shift_up := shift_key.duplicate() as InputEventKey
	shift_up.pressed = false
	Input.parse_input_event(shift_up)
	Input.flush_buffered_events()
	check(box_red == [true, true, false, false], "A5: and the box shows which while dragging, though Ctrl was let go: %s" % [box_red])
	check(decons == [[2, 0, 1], [0, 0, 1], [2, 1, 0], [0, 1, 0]],
		"A5: Ctrl+Shift+drag is super-forced deconstruction, Shift+drag cancels, planner and shortcut: %s" % [decons])
	input.hold("")
	input.has_ground = false
	# The red delete button destroys an inventory planner (bp_del).
	pl.edit(BpString.empty("deconstruction_planner"), {"kind": "slot", "slot": 2})
	(pw.find_child("DeleteButton", true, false) as Button).pressed.emit()
	check(sent_one("bp_del").get("i") == 2 and not pw.is_open(), "the planner's delete button destroys it (bp_del) and closes the window")

	# --- Other #2: Saving Ctrl+C clipboard as blueprint into inventory, library, and books ----------
	player.cursor_item = ""
	player.cursor_slot = 0
	player.cursor_tool = "paste"
	check(pl.cursor_slot() == -2, "Other #2: PlannerUi.cursor_slot() returns -2 when cursor_tool == 'paste'")
	player.cursor_tool = "blueprint"
	check(pl.cursor_slot() == 0, "Other #2: PlannerUi.cursor_slot() returns 0 for non-paste tools")
	# Clicking an empty main inventory slot while holding clipboard saves clipboard to that slot (bp_get i=-2, to=slot).
	player.cursor_tool = "paste"
	ui.hand = {}
	sent()
	ui.window.open_crafting(true)
	click_main(ui, 12, MOUSE_BUTTON_LEFT)
	var clip_save := sent_one("bp_get")
	check(int(clip_save.get("i", 0)) == -2 and int(clip_save.get("to", -99)) == 12 and player.cursor_tool == "",
		"Other #2: clicking empty main slot 12 with clipboard sends bp_get(i=-2, to=12) and clears cursor_tool: %s" % [clip_save])
	# Direct save_clipboard(0) requests first empty slot.
	player.cursor_tool = "paste"
	sent()
	var saved_ok: bool = pl.save_clipboard(0)
	var clip_save0 := sent_one("bp_get")
	check(saved_ok and int(clip_save0.get("i", 0)) == -2 and int(clip_save0.get("to", -99)) == 0 and player.cursor_tool == "",
		"Other #2: save_clipboard(0) sends bp_get(i=-2, to=0) and drops cursor_tool: %s" % [clip_save0])
	# Adding clipboard into blueprint library via add_held([]).
	var lib_before: int = lib.records.size()
	player.cursor_tool = "paste"
	sent()
	pl.add_held([])
	var clip_lib_get := sent_one("bp_get")
	check(int(clip_lib_get.get("i", 0)) == -2 and not clip_lib_get.has("to"),
		"Other #2: add_held([]) with clipboard exports slot -2: %s" % [clip_lib_get])
	m.handle({"t": "bp", "q": int(clip_lib_get.get("q", 0)), "part": 1, "parts": 1, "s": FACTORIO_STRING, "item": "blueprint", "i": -2})
	check(lib.records.size() == lib_before + 1 and player.cursor_tool == "",
		"Other #2: clipboard exported into library adds blueprint (%d -> %d) and clears cursor_tool" % [lib_before, lib.records.size()])
	# Adding clipboard as a page into an open blueprint book via _add_held_page().
	var clip_book: Dictionary = m.planners.empty("blueprint_book")
	pl.edit(clip_book, {"kind": "slot", "slot": 4})
	await get_tree().process_frame
	player.cursor_tool = "paste"
	sent()
	pl._add_held_page()
	var clip_page_get := sent_one("bp_get")
	check(int(clip_page_get.get("i", 0)) == -2, "Other #2: _add_held_page() with clipboard exports slot -2: %s" % [clip_page_get])
	m.handle({"t": "bp", "q": int(clip_page_get.get("q", 0)), "part": 1, "parts": 1, "s": FACTORIO_STRING, "item": "blueprint", "i": -2})
	check(BpString.pages(bk.record).size() == 1 and player.cursor_tool == "",
		"Other #2: clipboard added as book page (pages=%d) and clears cursor_tool" % BpString.pages(bk.record).size())
	# Must-fix #3: stale non-empty hand + cursor_item='blueprint' + cursor_tool='paste' still saves clipboard to empty main slot.
	player.cursor_item = "blueprint"
	player.cursor_tool = "paste"
	ui.hand = {"role": "main", "index": 1, "n": 1, "unit": 0}
	ui._check_hand("blueprint")
	var hand_cleared: bool = ui.hand.is_empty()
	ui.hand = {"role": "main", "index": 1, "n": 1, "unit": 0}
	sent()
	click_main(ui, 12, MOUSE_BUTTON_LEFT)
	var clip_stale_save := sent_one("bp_get")
	var clip_stale_move := sent_one("move")
	check(hand_cleared and int(clip_stale_save.get("i", 0)) == -2 and int(clip_stale_save.get("to", -99)) == 12
		and clip_stale_move.is_empty() and player.cursor_tool == "",
		"Other #2: non-empty hand clears under cursor_tool and empty-slot click saves clipboard instead of move: save=%s move=%s" % [
			clip_stale_save, clip_stale_move])
	ui.close_all()
	sent()

	# --- an open window saves and deletes by its item's own number (`no`), not by the slot it was in ------------
	var own_book: Dictionary = m.planners.empty("blueprint_book")
	BpString.set_pages(own_book, [decoded])
	var open_book := func(no: int) -> void:
		pl.open_slot(8)
		var asked := sent_one("bp_get")
		m.handle({"t": "bp", "q": int(asked.get("q", 0)), "part": 1, "parts": 1, "s": BpString.encode(own_book), "item": "blueprint-book", "i": 8, "no": no})
	open_book.call(71)
	bk.add_page(decoded)
	bk.flush()
	var by_no := sent_one("bp_set")
	check(bk.is_open() and by_no.get("i") == 8 and by_no.get("no") == 71, "a book's changes go to the item of its number (bp_set no): %s %s" % [by_no.get("i"), by_no.get("no")])
	m.handle({"t": "bp_ok", "q": int(by_no.get("q", 0)), "i": 7, "item": "blueprint-book", "no": 90})
	bk.add_page(decoded)
	bk.flush()
	by_no = sent_one("bp_set")
	check(by_no.get("i") == 7 and by_no.get("no") == 90, "the next ones to where it is now, under the number it has now: %s %s" % [by_no.get("i"), by_no.get("no")])
	bk._delete.pressed.emit()
	var del_no := sent_one("bp_del")
	check(del_no.get("i") == 7 and del_no.get("no") == 90 and not bk.is_open(), "Delete names the item too: %s" % [del_no])
	# The item is gone: the edit is kept as a copy in My blueprints, once, and the window goes on with the copy.
	open_book.call(72)
	var kept_before: int = lib.records.size()
	bk.add_page(decoded)
	bk.flush()
	by_no = sent_one("bp_set")
	var gone := func(cmd: Dictionary) -> void:
		m.handle({"t": "bp", "q": int(cmd.get("q", 0)), "part": 1, "parts": 1, "s": "", "item": "", "i": 8, "err": "That item isn't in the inventory any more"})
	gone.call(by_no)
	check(lib.records.size() == kept_before + 1 and BpString.pages(lib.records[-1]).size() == 2,
		"with the item gone the edited book is kept in My blueprints (%d -> %d)" % [kept_before, lib.records.size()])
	bk.add_page(decoded)
	ui.close_all()
	check(sent_one("bp_set").is_empty() and lib.records.size() == kept_before + 1 and BpString.pages(lib.records[-1]).size() == 3,
		"and further changes go into that copy")
	lib.remove([], lib.records.size() - 1)
	# A mod from before the numbers: by slot, as before.
	open_book.call(0)
	bk.add_page(decoded)
	ui.close_all()
	by_no = sent_one("bp_set")
	m.handle({"t": "bp_ok", "q": int(by_no.get("q", 0)), "i": 8, "item": "blueprint-book"})
	check(by_no.get("i") == 8 and by_no.get("no") == 0 and lib.records.size() == kept_before, "an older mod gets the slot, and nothing is copied")
	# Select new contents names the blueprint, and a held blueprint's changes (blueprint_nudge.gd) its item.
	input.hold_tool("blueprint")
	input.reselect_slot = 8
	input.reselect_no = 73
	input._use_tool(false)
	var into := sent_one("copy")
	check(into.get("to") == 8 and into.get("no") == 73 and input.reselect_no == 0, "Select new contents: copy with the blueprint's number: %s" % [into])
	pl.held_slot = 8
	pl.held_no = 74
	pl.write_held(decoded)
	check(sent_one("bp_set").get("no") == 74, "a held blueprint's change goes to its item")
	_orders_behind_upload(pl, input)
	# The game never answers: the edit is sent again a few times, then kept in My blueprints; so is one still
	# unconfirmed, or still in its window, when the world is left.
	m.planners._writes.clear()
	m.handle({"t": "quals", "l": [["normal", 0, 1]], "up": 1})
	kept_before = lib.records.size()
	open_book.call(75)
	bk.add_page(decoded)
	bk.flush()
	var times := 0
	for i in 12:
		times += sent().filter(func(c): return c.get("t") == "bp_set" and c.get("no") == 75).size()
		m.planners.advance(2.1, 2.1)
	check(times > 1 and lib.records.size() == kept_before + 1 and BpString.pages(lib.records[-1]).size() == 2,
		"an edit the game doesn't answer is sent again (%d times) and then kept in My blueprints (%d -> %d)" % [times, kept_before, lib.records.size()])
	ui.close_all()
	pl.held_slot = 9
	pl.held_no = 76
	pl.write_held(decoded)
	open_book.call(77)
	bk.add_page(decoded)
	pl.leave()
	check(lib.records.size() == kept_before + 3 and BpString.kind(lib.records[-2]) == "blueprint" and BpString.kind(lib.records[-1]) == "blueprint_book",
		"leaving the world keeps what the game hasn't confirmed, and an open book's changes: %d -> %d" % [kept_before, lib.records.size()])
	ui.close_all()
	while lib.records.size() > kept_before:
		lib.remove([], lib.records.size() - 1)
	# An imported string the game doesn't take is in My blueprints; a record taken from there isn't doubled.
	pl.import_to_cursor(FACTORIO_STRING)
	m.planners.abandon("The game didn't answer")
	check(lib.records.size() == kept_before + 1 and BpString.label(lib.records[-1]) == "Belt to chest", "a refused import is kept")
	player.cursor_item = ""
	pl.take({"kind": "library", "path": [lib.records.size() - 1]})
	m.planners.abandon("The game didn't answer")
	check(lib.records.size() == kept_before + 1 and player.cursor_item == "", "a record that isn't taken stays where it is, and nothing is held")
	lib.remove([], lib.records.size() - 1)
	_copy_into_held(pl, decoded)
	sent()
	_book_pages(ui, player, decoded)

	input.hold("")
	input.free()
	world.chunks[Vector2i.ZERO].free()
	world.free()
	ui.close_all()
	DirAccess.remove_absolute(BpLibrary.save_path)


## The pages of a book in the inventory: one on its way into the hand and back again, and a page's own window while the
## book changes behind it.
func _book_pages(ui, player: Node, decoded: Dictionary) -> void:
	var m = ui.model
	var pl = ui.planners
	var bk = pl.book_window
	var bw = pl.bp_window
	var lib = pl.library
	var second := decoded.duplicate(true)
	BpString.body(second)["label"] = "Second"
	var book: Dictionary = m.planners.empty("blueprint_book")
	BpString.set_pages(book, [decoded, second])
	var labels := func(r: Dictionary) -> Array:
		return BpString.pages(r).map(func(p: Array) -> String: return BpString.label(p[1]))
	var in_cmd := func(cmd: Dictionary) -> Array: return labels.call(BpString.decode(str(cmd.get("s", ""))))
	var empty_hand := func() -> void:
		player.hold("")
		player.cursor_tool = ""
		ui.hand = {}
	var open := func() -> void:
		ui.close_all()
		empty_hand.call()
		pl._page_wait = 0
		pl._put_wait = 0
		pl.edit(book, {"kind": "slot", "slot": 3, "no": 30})
		sent()
	var wrote := func(cmd: Dictionary, slot: int, no: int, item: String) -> void:
		m.handle({"t": "bp_ok", "q": int(cmd.get("q", 0)), "i": slot, "item": item, "no": no})
	var click_page := func(i: int, button: int) -> void: _slots_named(bk, "Page")[i].clicked.emit(button, false)
	var click_empty := func() -> void: bk.find_child("AddPage", true, false).clicked.emit(MOUSE_BUTTON_LEFT, false)
	var gave := func(cmd: Dictionary, no: int) -> void:
		m.handle({"t": "bp", "q": int(cmd.get("q", 0)), "part": 1, "parts": 1, "s": BpString.encode(decoded), "item": "blueprint", "i": 5, "no": no})
	var slots := [["blueprint", 1], ["iron-plate", 10], ["blueprint-book", 1]]
	var slots_with := [["blueprint", 1], ["iron-plate", 10], ["blueprint-book", 1], 0, ["blueprint", 1]]

	# The slots show the page before its answer is here: nothing is sorted, or the answer names another's slot.
	var sorting: bool = ui.auto_sort
	var sorts_due := func() -> bool:
		ui.auto_sort = true
		ui._sort_due = true
		ui._sort_pending = false
		ui._sort_sent_ms = -100000
		ui._sort_hold_until = 0  # (Alt+B's three seconds, from the checks before)
		ui._auto_sort()
		ui.auto_sort = sorting
		ui._sort_pending = false
		return not sent_one("sort").is_empty()
	m.set_inventory_slots(slots, 80)
	open.call()
	click_page.call(0, MOUSE_BUTTON_LEFT)
	var out := sent_one("bp_set")
	m.set_inventory_slots(slots_with, 80)
	check(out.get("i") == 0 and not sorts_due.call(), "a page on its way: the inventory isn't sorted until it is in the hand")
	wrote.call(out, 5, 60, "blueprint")
	sent()
	check(int(ui.hand.get("index", 0)) == 5 and not sorts_due.call(), "nor while it is held")
	# The slot has another blueprint by the time it is looked at: that one isn't held.
	pl.held_changed("blueprint", 5)
	gave.call(sent_one("bp_get"), 60)
	check(int(ui.hand.get("index", 0)) == 5 and pl.held_no == 60, "the page's own number: held on")
	empty_hand.call()
	check(not sorts_due.call(), "nor while the book is open: its window writes it back to its slot")
	bk.close()
	check(sorts_due.call(), "(and with the hand empty and the book closed it is sorted)")
	pl._hold_stack(5, "blueprint", 60)
	pl.held_changed("blueprint", 5)
	gave.call(sent_one("bp_get"), 61)
	check(ui.hand.is_empty() and player.cursor_item == "" and sent().is_empty(), "another number: the hand lets go of it, nothing is moved")

	# The player picks up something else before the answer: that stays in the hand.
	m.set_inventory_slots(slots, 80)
	open.call()
	click_page.call(0, MOUSE_BUTTON_LEFT)
	out = sent_one("bp_set")
	click_main(ui, 2, MOUSE_BUTTON_LEFT)
	check(pl._page_wait > Time.get_ticks_msec() + 30000, "a slow answer is waited for, no second page is made")
	wrote.call(out, 5, 60, "blueprint")
	check(player.cursor_item == "iron-plate" and int(ui.hand.get("index", 0)) == 2 and labels.call(bk.record) == ["Second"],
		"a late answer leaves the hand alone; the book has lost the page all the same: %s" % [ui.hand])

	# Out of the book and back into it: one blueprint, in the book.
	open.call()
	click_page.call(0, MOUSE_BUTTON_LEFT)
	wrote.call(sent_one("bp_set"), 5, 60, "blueprint")
	wrote.call(sent_one("bp_set"), 3, 31, "blueprint-book")
	m.set_inventory_slots(slots_with, 80)
	ui._check_hand("blueprint")
	sent()
	click_empty.call()
	var asked := sent_one("bp_get")
	click_empty.call()
	check(asked.get("i") == 5 and sent().is_empty(), "put into the book: the held blueprint is asked for, once")
	gave.call(asked, 60)
	var cmds := sent()
	var book_write: Dictionary = cmds[0] if cmds.size() == 1 else {}
	check(book_write.get("t") == "bp_set" and book_write.get("no") == 31 and in_cmd.call(book_write) == ["Second", "Belt to chest"],
		"the book is written with it first, its stack is still there: %d" % cmds.size())
	wrote.call(book_write, 3, 32, "blueprint-book")
	var gone := sent_one("bp_del")
	check(gone.get("i") == 5 and gone.get("no") == 60 and ui.hand.is_empty() and player.cursor_item == "",
		"then the stack goes, by its number, and the hand is empty: %s" % [gone])
	# The book could not be written: the stack stays.
	open.call()
	pl._hold_stack(5, "blueprint", 60)
	var kept: int = lib.records.size()
	click_empty.call()
	gave.call(sent_one("bp_get"), 60)
	m.handle({"t": "bp", "q": int(sent_one("bp_set").get("q", 0)), "part": 1, "parts": 1, "s": "", "item": "", "i": 3, "err": "gone"})
	check(sent_one("bp_del").is_empty() and player.cursor_item == "blueprint" and lib.records.size() == kept + 1,
		"a book that couldn't be written: the blueprint stays in the inventory and in the hand")
	while lib.records.size() > kept:
		lib.remove([], lib.records.size() - 1)
	# A mod that knows no numbers: a copy, as before.
	open.call()
	pl._hold_stack(5, "blueprint")
	click_empty.call()
	gave.call(sent_one("bp_get"), 0)
	ui.close_all()
	check(sent_one("bp_del").is_empty(), "without a number nothing is destroyed")

	# A page's window saved after the book's has closed: into the book as it is by then.
	open.call()
	click_page.call(1, MOUSE_BUTTON_RIGHT)
	bk.remove_page(0)
	bk.close()
	wrote.call(sent_one("bp_set"), 3, 33, "blueprint-book")
	bw._set_label("Second edited")
	(bw.find_child("Save", true, false) as Button).pressed.emit()
	book_write = sent_one("bp_set")
	check(book_write.get("no") == 33 and in_cmd.call(book_write) == ["Second edited"],
		"a page saved after its book was closed: the page taken out before stays out: %s" % [in_cmd.call(book_write)])

	# The book's upgrade while a page's window is open: the page is still found.
	open.call()
	click_page.call(0, MOUSE_BUTTON_RIGHT)
	pl.held_record = {"upgrade_planner": {"item": "upgrade-planner", "settings": {"mappers": [
		{"index": 0, "from": {"type": "entity", "name": "transport-belt"}, "to": {"type": "entity", "name": "fast-transport-belt"}}]}}}
	bk.upgrade_requested.emit()
	pl.held_record = {}
	bw._set_label("First edited")
	(bw.find_child("Save", true, false) as Button).pressed.emit()
	check(labels.call(bk.record) == ["First edited", "Second"], "a page saved after the book's upgrade replaces its page: %s" % [labels.call(bk.record)])
	ui.close_all()
	empty_hand.call()
	m.planners._asked.clear()  # what was left unanswered here isn't asked again among the next checks' commands
	sent()


## Factorio parity: the controls, windows and entity screens added for it.


func _parity(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var m = ui.model
	ui.close_all()
	player.cursor_item = ""
	ui.hand = {}
	sent()

	# --- controls: InputMap actions with modifiers, exact matching, rebinding ------------------
	var shift_r := Controls.key_event(KEY_R | KEY_MASK_SHIFT)
	shift_r.pressed = true
	var plain_r := Controls.key_event(KEY_R)
	plain_r.pressed = true
	check(Controls.pressed(shift_r, "reverse_rotate") and not Controls.pressed(shift_r, "rotate") and Controls.pressed(plain_r, "rotate"),
		"R and Shift+R are different controls")
	var ctrl_c := Controls.key_event(KEY_C | KEY_MASK_CTRL)
	ctrl_c.pressed = true
	check(Controls.pressed(ctrl_c, "copy") and not Controls.pressed(ctrl_c, "shoot_cursor"), "Ctrl+C copies, it doesn't shoot")
	# Stored in the settings as text ("Ctrl+Shift+V") and read back from it (settings.gd bind / keys_for).
	var ctrl_shift_v := KEY_V | KEY_MASK_CTRL | KEY_MASK_SHIFT
	# A test action of its own (add-ons' way in), so no real control's binding changes.
	Settings.add_action("ui_test_binding", [KEY_F12, 0])
	Settings.bind_slot("ui_test_binding", 1, ctrl_shift_v)
	var test_keys := Settings.keys_for("ui_test_binding")
	Settings.bind("ui_test_binding", [])
	# Gone again, or _help (run after) finds a bound control the help doesn't name.
	Settings.remove_action("ui_test_binding")
	check(test_keys == [KEY_F12, ctrl_shift_v], "a binding with modifiers survives being saved as text: %s" % [test_keys])
	check(ControlsInfo.name_of("drop_item") == "Drop item" and ControlsInfo.group_of("quickbar_page_3") == "Quickbar"
		and ControlsInfo.name_of("give_blueprint") == "Blueprint",
		"actions carry Factorio's names for the Controls tab")
	# The add-on author's reload key exists only while --addons is given (Settings.apply_bindings drops it otherwise).
	var unnamed: Array = ControlsInfo.ACTIONS.keys().filter(func(a: String) -> bool: return not InputMap.has_action(a) and not Controls.ADDON_AUTHOR_ONLY.has(a))
	check(unnamed.is_empty() and ControlsInfo.group_of("toggle_factoriopedia") == "Panels",
		"every action the Controls tab names exists (F2 under Panels): %s" % [unnamed])

	# --- quickbar pages (Shift+1-0, X) ------------------------------------------------------------
	var qb_swap: Array = []
	qb_swap.resize(100)
	qb_swap.fill("")
	qb_swap[12] = "iron-chest"
	qb_swap[21] = "wooden-chest"
	qb_swap[60] = "transport-belt"
	m.handle({"t": "qb", "p": 2, "sel": 0, "held": "", "l": qb_swap})
	sent()
	key(KEY_3, true)
	await get_tree().process_frame
	check(sent_one("qb_page").get("p") == 3 and m.quickbar_page == 3 and str(ui.quickbar._pages[1].text) == "3",
		"Shift+3 shows quickbar page 3")
	ui.quickbar.open_chooser(0, true)
	ui.quickbar.pick_page(7)
	player.cursor_item = "transport-belt"
	await get_tree().process_frame
	check(m.quickbar_upper_page() == 7 and m.quickbar_page == 3
		and str(ui.quickbar._pages[0].text) == "7" and str(ui.quickbar._pages[1].text) == "3"
		and ui.quickbar._second[0].item == "transport-belt" and ui.quickbar._slots[1].item == "wooden-chest"
		and ui.quickbar._second[0].button_pressed and not ui.quickbar._slots[0].button_pressed,
		"the two quickbar rows show pages 7 (upper) and 3 (lower)")
	ui.quickbar.open_chooser(1, true)
	check(ui.quickbar._pages[1].button_pressed and (ui.quickbar._chooser_pages[3] as Button).button_pressed
		and not (ui.quickbar._chooser_pages[7] as Button).button_pressed,
		"the open chooser highlights the row's page button")
	key(KEY_X)
	await get_tree().process_frame
	check(sent_one("qb_page").get("p") == 7 and m.quickbar_page == 7 and m.quickbar_upper_page() == 3
		and str(ui.quickbar._pages[0].text) == "3" and str(ui.quickbar._pages[1].text) == "7"
		and ui.quickbar._slots[0].item == "transport-belt" and ui.quickbar._second[1].item == "wooden-chest"
		and ui.quickbar._slots[0].button_pressed and not ui.quickbar._second[0].button_pressed,
		"X swaps the two active quickbar rows")
	check(ui.quickbar._pages[1].button_pressed and (ui.quickbar._chooser_pages[7] as Button).button_pressed
		and not (ui.quickbar._chooser_pages[3] as Button).button_pressed,
		"and the highlighted page button follows")
	ui.quickbar.open_chooser(0, true)
	check(ui.quickbar._pages[0].button_pressed and (ui.quickbar._chooser_pages[3] as Button).button_pressed,
		"the second row's chooser highlights its swapped page")
	key(KEY_X)
	await get_tree().process_frame
	check(sent_one("qb_page").get("p") == 3 and m.quickbar_page == 3 and m.quickbar_upper_page() == 7
		and str(ui.quickbar._pages[0].text) == "7" and str(ui.quickbar._pages[1].text) == "3"
		and (ui.quickbar._chooser_pages[7] as Button).button_pressed
		and not (ui.quickbar._chooser_pages[3] as Button).button_pressed,
		"X again swaps the two rows back and the chooser highlight follows")
	ui.quickbar.open_chooser(0, false)
	player.cursor_item = ""
	await get_tree().process_frame
	PlayerInput.define_actions()
	Settings.apply_bindings()
	Settings.bind_slot("rotate_quickbars", 0, KEY_Y)
	key(KEY_X)
	await get_tree().process_frame
	# Only the page: another command may go out in the same frame.
	var swapped := sent_one("qb_page")
	check(m.quickbar_page == 3 and m.quickbar_upper_page() == 7 and swapped.is_empty(),
		"once rotate_quickbars is rebound, X no longer swaps (%s)" % [swapped])
	key(KEY_Y)
	await get_tree().process_frame
	check(sent_one("qb_page").get("p") == 7 and m.quickbar_page == 7 and m.quickbar_upper_page() == 3,
		"the rebound rotate_quickbars key swaps the two rows")
	Settings.bind("rotate_quickbars", [])
	check(Settings.keys_for("rotate_quickbars") == [KEY_X, 0], "rotate_quickbars binding restored to default")
	qb_swap[21] = ""
	qb_swap[60] = ""
	m.quickbar_upper = 0
	m.handle({"t": "qb", "p": 2, "sel": 0, "held": "", "l": qb_swap})
	sent()

	# --- statistics (P, K), chat (`, /), research progress, Alt-mode --------------------------
	key(KEY_P)
	await get_tree().process_frame
	var st := sent_one("stats")
	check(ui.stats.is_open() and st.get("kind") == "item" and st.get("prec") == 1, "P opens production statistics on 5s and asks for them")
	m.handle({"t": "stats", "kind": "item", "prec": 1, "l": [["iron-plate", 42.0, 11.5, 2520, 690]]})
	await get_tree().process_frame
	check(_texts(ui.stats).has("42/m") and _texts(ui.stats).has("11.5/m"), "the rows show the rates per minute: %s" % [_texts(ui.stats)])
	key(KEY_K)
	await get_tree().process_frame
	check(ui.stats.is_open() and ui.stats.kind == "kill" and sent_one("stats").get("kind") == "kill" and ui.stats._tabs.visible
		and (ui.stats._tabs.get_child(4) as Button).button_pressed, "K switches to the production window's Kills tab")
	key(KEY_ESCAPE)
	await get_tree().process_frame
	check(not ui.stats.is_open(), "Esc closes statistics")
	key(KEY_SLASH)
	await get_tree().process_frame
	check(ui.chat.is_open() and ui.typing(), "/ opens the console line, which takes the keys")
	ui.chat._submit("hello factory")
	check(sent_one("chat").get("text") == "hello factory", "Enter says it in the game's chat")
	check(not ui.chat.is_open(), "and closes the line")
	m.handle({"t": "chat", "from": "Player", "text": "hi 3D"})
	await get_tree().process_frame
	ui.chat._refresh()
	check(_texts(ui.chat).has("Player: hi 3D"), "the game's chat shows: %s" % [_texts(ui.chat)])
	m.handle({"t": "rs", "cur": "automation", "pr": 500, "q": []})
	check(ui.research_hud.visible and _texts(ui.research_hud).size() > 0, "the research in progress shows (top right, in the side menu)")
	ui.set_alt_mode(true)
	var alt_turn: int = Bridge.alt_contents
	check(sent_one("alt").is_empty() and ui.alt_overlay.on and alt_turn > 0,
		"Alt-mode on asks the mod for no icons (they come with the records, #9), only the chests' contents (altc, J6)")
	ui.set_alt_mode(false)
	ui.set_alt_mode(true)
	check(Bridge.alt_contents == alt_turn, "fast Alt toggle preserves Bridge.alt_contents within the debounce window")
	ui.set_alt_mode(false)
	Bridge._process(Bridge.ALTC_OFF_DEBOUNCE_SEC + 0.1)
	check(not ui.alt_overlay.on and Bridge.alt_contents == 0, "and goes off after the debounce expires")
	ui.set_alt_mode(true)
	check(Bridge.alt_contents > alt_turn, "J6: turning Alt-mode on after altc cleared gets a new turn for the chests' contents")
	ui.set_alt_mode(false)
	Bridge.flush_alt_contents()
	check(not ui.alt_overlay.on and Bridge.alt_contents == 0, "and flush_alt_contents clears it immediately")
	Settings.flush_save()
	# Settings > Interface > Alt-mode switches it in the game too (it only saved the setting before).
	Settings.set_value("interface", "alt_mode", true)
	check(ui.alt_mode and ui.alt_overlay.on, "the Alt-mode setting turns Alt-mode on in the game")
	Settings.set_value("interface", "alt_mode", false)
	check(not ui.alt_mode and not ui.alt_overlay.on and Settings.get_value("interface", "alt_mode") == false, "and off")
	m.handle({"t": "clip", "l": [[5, 256, -512, 4]]})
	check(m.clipboard.size() == 1 and m.clipboard[0]["at"] == Vector2(1, -2) and m.clipboard[0]["d"] == 4, "clip message")
	m.handle({"t": "eprops", "r": 1, "l": [[7, 5, 0, 0], [8, 0, 7.5, 2.5]]})
	check(m.eprops.get(7, {}).get("under") == 5.0 and m.eprops.get(8, {}).get("supply") == 2.5, "eprops message")

	# --- the shortcut bar ------------------------------------------------------------------------
	ui._on_shortcut("alt")
	check(ui.alt_mode and ui.alt_overlay.on, "the Alt-mode shortcut toggles it")
	ui._on_shortcut("alt")
	sent()

	# --- crafting search ---------------------------------------------------------------------------
	key(KEY_F, false, true)
	await get_tree().process_frame
	var crafting = ui.window._crafting
	check(ui.window.is_open() and crafting.search.visible and crafting.search.has_focus(), "Ctrl+F opens crafting and its search")
	crafting.search.text = "gear"
	crafting._fill_grid()
	var found_gear := _find_recipe_slot(ui, "iron-gear-wheel") != null
	crafting.search.text = "nothing like this"
	crafting._fill_grid()
	check(found_gear and _find_recipe_slot(ui, "iron-gear-wheel") == null, "search filters recipes by name")
	crafting.search.text = ""
	crafting.search.release_focus()
	crafting._fill_grid()
	ui.model.char_logistics = true  # researched (a `clog` came)
	ui.window.show_tab("Logistics")
	check(_texts(ui.window._logistics).size() >= 1, "the Logistics tab shows something (its switches and sections)")
	ui.window.show_tab("Crafting")
	ui.close_all()
	await get_tree().process_frame
	# Shut, the crafting grid isn't built again for a new recipe list (16-27 ms on the owner's
	# save each time); it is when it next shows.
	crafting._rebuild_stale = false
	ui.model.recipes_changed.emit()
	var stale_while_shut: bool = crafting._rebuild_stale
	ui.window.open_crafting(true)
	await get_tree().process_frame
	check(stale_while_shut and ui.window.is_open() and not crafting._rebuild_stale and _find_recipe_slot(ui, "iron-gear-wheel") != null,
		"a shut crafting panel only notes a new recipe list, and builds it when it shows")
	ui.close_all()

	# --- inventory slot filters (middle click) ------------------------------------------------------
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 10], 0, 0]}})
	sent()
	click_main(ui, 1, MOUSE_BUTTON_MIDDLE)
	var fl := sent_one("inv_filter")
	check(fl.get("i") == 1 and fl.get("item") == "iron-plate", "middle click filters a slot to its item")
	m.handle({"t": "slots", "l": {"main": [0, 0, 0]}, "fl": [[1, "iron-plate"]]})
	ui.toggle_inventory()
	await get_tree().process_frame
	check(m.main_filters.get(1) == "iron-plate" and ui.window._grid.get_child(0).filter_item == "iron-plate", "the filter shows in the empty slot")
	click_main(ui, 1, MOUSE_BUTTON_MIDDLE)
	check(sent_one("inv_filter").get("item") == "", "middle click on a filtered empty slot clears it")
	ui.close_all()

	# --- machine screens: inserter, splitter, chest bar, combinator, train stop -----------------
	var screen: MachineScreen = hud.screen
	var old_protos = screen.protos
	screen.protos = _logic_protos()
	screen.request(900, {"t": "open", "u": 900, "p": 1, "x": 0, "y": 0})
	sent()
	screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "inserter", "inv": {}, "ins": {"n": 5, "f": ["", "", "", "", ""], "m": "whitelist", "use": 0, "st": 0, "max": 3}})
	await get_tree().process_frame
	var mode_switch = screen.find_child("FilterMode", true, false)
	check(mode_switch != null and mode_switch.left_label.text == "Whitelist", "an inserter shows Factorio's whitelist / blacklist switch")
	if mode_switch != null:
		mode_switch.pick("right")
	check(sent_one("set_inserter").get("m") == "blacklist", "switching to blacklist sends it")
	player.cursor_item = "iron-plate"
	var filter_slot := _find_slot_tip(screen, "Filter")
	if filter_slot != null:
		filter_slot.clicked.emit(MOUSE_BUTTON_LEFT, false)
	var si := sent_one("set_inserter")
	check(si.get("f", [])[0] == "iron-plate" and si.get("use") == 1, "a filter slot clicked with an item held sets that filter (and uses filters)")
	player.cursor_item = ""
	if filter_slot != null:
		filter_slot.clicked.emit(MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	check(ui.picker.is_open(), "with nothing held it opens Factorio's item chooser")
	ui.picker._callback.call("item", "copper-plate")
	ui.picker.close()
	check(sent_one("set_inserter").get("f", [])[0] == "copper-plate", "and the chosen item becomes the filter")
	screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "splitter", "inv": {}, "spl": {"i": "none", "o": "none", "f": ""}})
	await get_tree().process_frame
	# Factorio 2.1's splitter window: no checkboxes, three-way switches in the middle for "none".
	check(_find_checkbox(screen, "Input priority") == null, "a splitter's priorities have no checkboxes (Factorio 2.1)")
	var in_sw = screen.find_child("Priority_i", true, false)
	var out_sw = screen.find_child("Priority_o", true, false)
	check(in_sw != null and out_sw != null and in_sw.state == "none" and out_sw.state == "none" and in_sw.enabled,
		"both priority switches start in the middle for \"none\" and can be clicked")
	if in_sw != null and out_sw != null:
		in_sw.pick(in_sw.click_target("left"))
		check(sent_one("set_splitter").get("i") == "left", "clicking Left on the input switch sends left")
		in_sw.pick(in_sw.click_target("right"))
		check(sent_one("set_splitter").get("i") == "right", "then Right sends right")
		in_sw.pick(in_sw.click_target("right"))
		check(sent_one("set_splitter").get("i") == "none" and in_sw.state == "none", "clicking the side it is on goes back to the middle, none")
		out_sw.pick(out_sw.click_target("right"))
		check(sent_one("set_splitter").get("o") == "right", "the output switch sends right")
	screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "splitter", "inv": {}, "spl": {"i": "left", "o": "right", "f": ""}})
	await get_tree().process_frame
	in_sw = screen.find_child("Priority_i", true, false)
	out_sw = screen.find_child("Priority_o", true, false)
	check(in_sw != null and in_sw.state == "left" and out_sw.state == "right", "the switches show the splitter's sides")
	# Alt-mode: arrows on the picked halves, the filter icon on the output priority's half.
	var turns := [[0, Vector2(0, -1), Vector2(-1, 0)], [4, Vector2(1, 0), Vector2(0, -1)],
		[8, Vector2(0, 1), Vector2(1, 0)], [12, Vector2(-1, 0), Vector2(0, 1)]]
	var sides := {"left": 1.0, "none": 0.0, "right": -1.0}
	var spl_ok := true
	for tn in turns:
		var dir: int = tn[0]
		var fwd: Vector2 = tn[1]
		var lft: Vector2 = tn[2]
		for inp in sides:
			for outp in sides:
				var arrows: Array = AltArrowsScript.splitter_arrows("splitter", Vector2(10, 10), dir, inp, outp)
				var want: Array = []
				if inp != "none":
					want.append(Vector2(10, 10) + lft * 0.5 * float(sides[inp]) - fwd * 0.25)
				if outp != "none":
					want.append(Vector2(10, 10) + lft * 0.5 * float(sides[outp]) + fwd * 0.25)
				if arrows.size() != want.size():
					spl_ok = false
					continue
				for k in arrows.size():
					if (arrows[k][1] as Vector2).distance_to(want[k]) > 0.001 or (arrows[k][2] as Vector2).distance_to(fwd) > 0.001:
						spl_ok = false
				var rec := WorldMirror.Rec.new()
				rec.dir = dir
				var code: String = (inp as String).substr(0, 1) + (outp as String).substr(0, 1)
				if code != "nn":
					rec.extra["spr"] = code
				var at := WorldMirror.splitter_icon_centre("splitter", rec, Vector2(10, 10))
				if at.distance_to(Vector2(10, 10) + lft * 0.5 * float(sides[outp])) > 0.001:
					spl_ok = false
	check(spl_ok, "Alt-mode: splitter priority arrows on the picked half (input back, output front) and the filter on the output side, all four turns")
	screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "container", "inv": {"chest": [["iron-plate", 5]]},
		"slots": {"chest": [["iron-plate", 5], 0, 0, 0, 0, 0, 0, 0]}, "bar": 8})
	await get_tree().process_frame
	var limit := _find_slot_tip(screen, "Limit")
	check(limit != null, "a chest with a bar shows the limit button")
	if limit != null:
		limit.clicked.emit(MOUSE_BUTTON_LEFT, false)
		await get_tree().process_frame
		screen._stack_slot("chest", 4, {}).clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(sent_one("set_bar").get("n") == 3, "the X then slot 4 limits the chest to 3 slots")
	screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "container", "inv": {"chest": []},
		"slots": {"chest": [0, 0, 0, 0, 0, 0, 0, 0]}, "bar": 3})
	await get_tree().process_frame
	check(screen._stack_slot("chest", 5, {}).blocked and not screen._stack_slot("chest", 2, {}).blocked, "slots past the bar are red")
	screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "combinator", "inv": {}, "cb": {"enabled": true, "signals": [["item", "iron-plate", 10]]},
		"sig": {"r": [["item", "iron-plate", 10]], "g": [], "ri": 7}})
	await get_tree().process_frame
	check(_texts(screen).has("Connected to:") and _texts(screen).has("7"), "a combinator's strip says which network it is connected to")
	var out = screen.find_child("OutputSwitch", true, false)
	if out != null:
		out.pick("left")
	check(sent_one("set_cb").get("cb", {}).get("enabled") == false, "a constant combinator's Off/On switch")
	await _circuit_screens(screen, ui)
	screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "stop", "inv": {}, "stop": {"name": "Iron", "limit": -1, "count": 1}})
	await get_tree().process_frame
	var lim := _find_checkbox(screen, "Enable train limit")
	if lim != null:
		lim.button_pressed = true
	check(sent_one("set_stop").get("limit") == 1, "a train stop's limit")
	# (X1: as the bridge sends it, with the generic cc beside stop.cb: every entity's behaviour is made
	# when its screen opens. The stop's own modes must show all the same.)
	screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "stop", "inv": {}, "stop": {"name": "Iron", "limit": -1, "count": 1, "pri": 50,
		"train": 0, "named": 1, "cb": {"wired": 1, "en": 0, "send": 1, "read": 0, "stopped": 1, "limit": 0, "count": 0, "pri": 0,
		"stopped_sig": {"type": "virtual", "name": "signal-T"}}},
		"cc": {"o": "train_stop", "w": 1, "nets": {"r": 5, "g": 0}, "ln": 0, "f": {"circuit_enable_disable": 0,
		"circuit_condition": {"comparator": "<", "constant": 0, "ful": 0}, "connect_to_logistic_network": 0,
		"logistic_condition": {"comparator": "<", "constant": 0, "ful": 0}, "input_networks": {"red": 1, "green": 1},
		"output_networks": {"red": 1, "green": 0}}},
		"sig": {"r": [["item", "iron-plate", 4]], "g": [], "ri": 5}})
	await get_tree().process_frame
	var dock = screen.circuit_dock
	var read := _find_checkbox(dock, "Read train contents")
	if read != null:
		read.button_pressed = true
	var stop_cmd := sent_one("set_stop")
	check(read != null and _find_checkbox(dock, "Send to train").button_pressed and stop_cmd.get("cb", {}).get("read") == 1,
		"a train stop's circuit settings: in the docked circuit window, they show and send cb")
	check(_find_slot_tip(dock, "Signal-T") != null or _find_slot_tip(dock, Kit.pretty("signal-T")) != null, "and the stopped train's signal")
	check(dock.logistic_button.visible, "the stop's logistic connection still comes from its cc")
	# P2: each section's R / G choose its wires (2.1.7's input_networks / output_networks).
	var stop_in := dock.find_child("WiresInput", true, false) as BoxContainer
	var stop_out := dock.find_child("WiresOutput", true, false) as BoxContainer
	var in_r: CheckBox = stop_in.find_child("NetR", false, false) as CheckBox if stop_in != null else null
	var in_g: CheckBox = stop_in.find_child("NetG", false, false) as CheckBox if stop_in != null else null
	var out_g: CheckBox = stop_out.find_child("NetG", false, false) as CheckBox if stop_out != null else null
	check(in_r != null and in_r.button_pressed and not in_r.disabled and in_g != null and in_g.button_pressed and out_g != null
		and not out_g.button_pressed and not _texts(dock).has("Input Networks"),
		"a stop's Input reads both wires and its Output sends to the red one only, as cc says (no plain rows for them)")
	check(in_r != null and in_r.tooltip_text == "Toggle red network filter" and in_g.tooltip_text == "Green network not connected",
		"Factorio's tooltips: the red wire toggles, the green one isn't connected: %s / %s" % [in_r.tooltip_text if in_r else "", in_g.tooltip_text if in_g else ""])
	if in_g != null:
		in_g.button_pressed = false
	var wires_of := func(f: Dictionary) -> Array:
		var w: Dictionary = f.get("input_networks") if f.size() == 1 and f.get("input_networks") is Dictionary else {}
		return [int(w.get("red", -1)), int(w.get("green", -1))]
	var nets_f: Dictionary = sent_one("set_cc").get("f", {})
	check(wires_of.call(nets_f) == [1, 0], "unticking G sends the Input's wires as set_cc: %s" % [nets_f])
	if in_r != null:
		in_r.button_pressed = false
	nets_f = sent_one("set_cc").get("f", {})
	check(wires_of.call(nets_f) == [0, 0], "a second click before the bridge answers keeps the first: %s" % [nets_f])
	check(dock.is_open("circuit") and dock.circuit_button.visible and dock.circuit_button.button_pressed,
		"a wired stop opens its circuit window, its title bar button lit")
	dock.circuit_button.button_pressed = false
	check(not dock.is_open("circuit") and not dock.visible, "the title bar button closes it")
	dock.circuit_button.button_pressed = true
	screen.handle({"t": "gui", "u": 900, "p": 14, "kind": "train", "inv": {}, "tr": {"id": 1, "state": "wait_station", "manual": false,
		"station": "", "dest": "", "sched": {"current": 1, "records": [{"station": "Iron", "wait_conditions": [{"type": "time", "compare_type": "or", "ticks": 600}]}]}}})
	await get_tree().process_frame
	# (S8: Factorio's "10 s" button opening the slider, then "passed"; typed seconds with --wait-slider=off.)
	var waits_shown: bool = (_find_button(screen, "10 s") != null and _texts(screen).has("passed")) if ScheduleDialogs.slider else _texts(screen).has("seconds passed")
	check(_texts(screen).has("Iron") and waits_shown, "a train's schedule shows its stops and waits, in Factorio's words")
	var go := screen.find_child("Go1", true, false) as Button
	if go != null:
		go.pressed.emit()
	check(sent_one("train_go").get("i") == 1, "Go sends the train to that stop")
	# The full train window: every wait condition, interrupts, go to station, cargo, fuel, camera.
	screen.handle({"t": "gui", "u": 900, "p": 14, "kind": "train", "inv": {}, "tr": {"id": 1, "state": "on_the_path", "manual": 0,
		"station": "", "dest": "Iron", "speed": 200, "pos": [2560, 2560], "cargo": [["iron-plate", 400]], "fluids": [], "fuel": [["coal", 20]],
		"stops": ["Copper", "Iron"], "sched": {"current": 1, "group": "", "records": [{"station": "Iron", "wait_conditions": [
			{"type": "item_count", "compare_type": "and", "condition": {"first_signal": {"type": "item", "name": "iron-plate"}, "comparator": ">", "constant": 100}},
			{"type": "inactivity", "compare_type": "or", "ticks": 300}]}],
			"interrupts": [{"name": "Refuel", "conditions": [{"type": "fuel_item_count_any", "compare_type": "and"}],
				"targets": [{"station": "Copper", "wait_conditions": []}], "inside_interrupt": false}]}}})
	await get_tree().process_frame
	var inactivity_shown: bool = (_find_button(screen, "5 s") != null and _texts(screen).has("of inactivity")) if ScheduleDialogs.slider else _texts(screen).has("seconds of inactivity")
	check(_texts(screen).has("Cargo") and inactivity_shown and _find_button(screen, "OR") != null,
		"wait conditions show their words and the AND/OR button")
	check(_texts(screen).has("Refuel") and not _texts(screen).has("Fuel (any)"), "interrupts start folded to their name")
	var fold := screen.find_child("Fold1", true, false) as Button
	if fold != null:
		fold.pressed.emit()
	await get_tree().process_frame
	check(_texts(screen).has("Fuel (any)") and _texts(screen).has("When:") and _find_button(screen, "+ Add interrupt station") != null,
		"opening one shows its conditions and targets")
	check((screen.get_node_or_null("InterruptEditDialog") != null) == ScheduleEditor.interrupt_window, "in a window of its own")
	fold = screen.find_child("Fold1", true, false) as Button
	if fold != null:
		fold.pressed.emit()
	await get_tree().process_frame
	check(screen.get_node_or_null("InterruptEditDialog") == null, "the fold button closes the interrupt's window")
	check(screen.has_meta("train_camera") and (screen.get_meta("train_camera") as Camera3D).position.x == 10.0, "a camera above the train")
	var first_wait: Node = screen.find_child("Schedule", true, false).find_children("*", "PanelContainer", true, false).filter(func(n): return n.has_meta("drop"))[1]
	first_wait.get_meta("drop").call(Vector2.ZERO, {"f3d_schedule": "stations:0", "from": 1})
	var sched_cmd := sent_one("set_schedule")
	check(sched_cmd.get("records", [{}])[0].get("wait_conditions", [{}, {}])[0].get("type") == "inactivity", "dragging a condition onto another moves it")
	var moved_list := ScheduleEditor.reorder(["a", "b", "c"], 2, 0)
	check(moved_list == ["c", "a", "b"], "reordering moves the entry to the other's place: %s" % [moved_list])
	var add_station := screen.find_child("AddStation", true, false)
	if add_station != null:
		add_station.get_meta("pick").call(0, true)
	check(sent_one("train_temp").get("station") == "Copper", "Ctrl+click on a station in + Add station sends a temporary stop")
	if add_station != null:
		add_station.get_meta("pick").call(1, false)
	if ScheduleDialogs.picker:
		# (S3: the train's own schedule adds through the bridge, with the new record's 30 s wait.)
		var add_cmd := sent_one("train_add_stop")
		check(add_cmd.get("station") == "Iron" and add_cmd.get("waits", [{}])[0].get("ticks") == 1800, "a plain click adds the station to the schedule: %s" % [add_cmd])
	else:
		var added: Array = sent_one("set_schedule").get("records", [])
		check(added.size() == 2 and added[1].get("station") == "Iron", "a plain click adds the station to the schedule")
	await _interrupts(screen, ui, player)
	# Removing a station before the one the train is heading for keeps it heading for that stop.
	screen.handle({"t": "gui", "u": 900, "p": 14, "kind": "train", "inv": {}, "tr": {"id": 1, "state": "on_the_path", "manual": 0,
		"station": "", "dest": "Iron", "speed": 0, "stops": ["Copper", "Iron"], "sched": {"current": 2, "group": "", "records": [
			{"station": "Copper", "wait_conditions": []}, {"station": "Iron", "wait_conditions": []}], "interrupts": []}}})
	await get_tree().process_frame
	sent()
	var remove_first := screen.find_child("Remove1", true, false) as Button
	if remove_first != null:
		remove_first.pressed.emit()
	var removed := sent()
	check(removed.size() == 2 and removed[0].get("t") == "set_schedule" and removed[0].get("records", [1, 2]).size() == 1
		and removed[1].get("t") == "train_go" and removed[1].get("i") == 1 and removed[1].get("keep") == 1,
		"removing a station before the current one sends the train to the same stop at its new place: %s" % [removed])
	check(ui.open_locomotive_train() == 1, "O3: the open locomotive's train is the one whose path the map draws: %d" % ui.open_locomotive_train())
	await _train_dialogs(screen, ui)
	await _wait_progress(screen)
	# The overview's lists as before (`--trains-overview=old`: All and the stations); Factorio's lists below.
	Switches.set_test_args(PackedStringArray(["--trains-overview=old"]))
	ui.trains_window.open(true)  # the side menu's Trains button
	check(sent_one("trains_list").get("t") == "trains_list" and ui.trains_window.is_open(),
		"the train overview opens and asks for the trains at once (it showed none for 3 s)")
	m.handle({"t": "trl", "part": 1, "parts": 1, "l": [[1, "wait_station", 0, "Iron", "", 3, 700, 2560, 2560, 1, 0, [["iron-plate", 400]], []],
		[2, "manual_control", 1, "", "", 2, 710, 0, 0, 1, 0, [], []]]})
	await get_tree().process_frame
	var row2: Node = ui.trains_window.find_child("Train2", true, false)
	check(ui.trains_window.find_child("Train1", true, false) != null and row2 != null and _texts(ui.trains_window).has("Waiting at Iron"),
		"the overview lists every train with its state")
	var texts := [ui.trains_window.state_text({"state": "manual_control", "stop": ""}), ui.trains_window.state_text({"state": "manual_control_stop", "stop": ""}),
		ui.trains_window.state_text({"state": "no_path", "stop": "Iron"}), ui.trains_window.state_text({"state": "destination_full", "stop": "Iron"})]
	check(texts == ["Manually driving", "Manually stopped", "No path to Iron", "Destination full Iron"],
		"the card's state in Factorio's words (gui-train-state): %s" % [texts])
	var heading_texts := [ui.trains_window.state_text({"state": "on_the_path", "stop": "Iron", "dist": 123}),
		ui.trains_window.state_text({"state": "wait_signal", "stop": "Iron", "dist": 40}),
		ui.trains_window.state_text({"state": "on_the_path", "stop": "Iron", "dist": 123}, true),
		ui.trains_window.state_text({"state": "arrive_station", "stop": "Iron", "dist": -1})]
	check(heading_texts[0] == "Heading to Iron [123m]" and heading_texts[1] == "Heading to Iron [40m]"
		and heading_texts[2] == "Heading to Iron [color=34,181,255][123m][/color]" and heading_texts[3] == "Heading to Iron",
		"S6: Heading to X [N m] (core.cfg's heading-to, N in the remark colour), a train at a signal heading there too: %s" % [heading_texts])
	var view: Node = row2.find_child("View", true, false) if row2 != null else null
	check(view != null and view.unit == 710 and _find_button(row2, "Manual") == null and _find_button(row2, "Automatic") == null,
		"a card shows a live view of the train from above (its locomotive), and no automatic / manual switch (Factorio's has none)")
	# Owner's C8: a train the client isn't drawing (far away) gets no 3D view, only the chart, asked for.
	var no_view: bool = view != null and view.find_children("*", "SubViewport", true, false).is_empty()
	if view != null:
		view._asked_at = -1e9
		view._ask_chart()
	check(no_view and ui.map_cache.spots.size() > 0, "a far train's card makes no 3D view; it asks for the chart around the train (C8): %s" % [ui.map_cache.spots])
	ui.map_cache.spots.clear()
	if view != null:
		view._make_view()
	var vp: SubViewport = view.find_children("*", "SubViewport", true, false)[0] if view != null else null
	check(vp != null and vp.world_3d == ui.get_viewport().world_3d and vp.render_target_update_mode != SubViewport.UPDATE_ALWAYS,
		"near, the view shares the client's world and renders only now and then")
	var tw = ui.trains_window
	check(_texts(tw).has("Train overview") and (tw._tab_buttons["Trains"] as Button).text == "Trains  2"
		and not tw._banner.visible, "Factorio's Train overview: tabs with counts, a card per train")
	var by_stop: Button = tw.find_child("List_Iron", true, false)
	var found_stop := by_stop != null
	if found_stop:
		by_stop.pressed.emit()
	await get_tree().process_frame
	check(found_stop and tw.find_child("Train1", true, false) != null and tw.find_child("Train2", true, false) == null,
		"the list on the left filters the cards (trains for Iron)")
	tw.show_tab("Groups")
	await get_tree().process_frame
	check(tw.filter == "" and tw._banner.visible == false, "the Groups tab lists every train under All")
	tw.show_tab("Trains")
	var look_at := []
	var catch_look := func(at: Vector2) -> void: look_at.append(at)
	tw.show_at.connect(catch_look)
	var card_click := InputEventMouseButton.new()
	card_click.button_index = MOUSE_BUTTON_LEFT
	card_click.pressed = true
	(tw.find_child("Train1", true, false) as Control).gui_input.emit(card_click)
	tw.show_at.disconnect(catch_look)
	check(look_at == [Vector2(10, 10)], "clicking a train's card looks at it: %s" % [look_at])
	check(ui.map_view.is_open() and ui.screen.unit == 700, "clicking a train's card opens the 2D map and requests its locomotive screen")
	ui.open_map(false)
	screen.request(900, {"t": "open", "u": 900, "p": 1, "x": 0, "y": 0})
	sent()
	tw.open(true)
	m.handle({"t": "trl", "part": 1, "parts": 1, "l": []})
	await get_tree().process_frame
	check(tw._banner.visible, "no trains: Factorio's red \"No Trains found.\" banner")
	# A stop may be called "All": its row filters to it, not to every train; fluids in the tooltip.
	m.handle({"t": "trl", "part": 1, "parts": 1, "l": [[1, "wait_station", 0, "All", "", 2, 700, 0, 0, 1, 0, [], [["water", 25000]]],
		[2, "wait_station", 0, "Iron", "", 2, 710, 0, 0, 1, 0, [], []]]})
	await get_tree().process_frame
	var all_stop: Button = null
	for row in tw._list.get_children():
		if row is Button and (row as Button).text.begins_with("All ("):
			all_stop = row
	var found_all := all_stop != null
	if found_all:
		all_stop.pressed.emit()  # the list is rebuilt: the button is freed
	await get_tree().process_frame
	var all_card := tw.find_child("Train1", true, false) as Control
	check(found_all and tw.filter == "All" and all_card != null and tw.find_child("Train2", true, false) == null
		and all_card.tooltip_text.contains("Water"), "a stop called All filters to its trains; a train's fluid is in its tooltip")
	# The Stations tab follows the search too: a train-less station that doesn't match is gone.
	var stops_player := Node.new()  # stands in for the player: stop_names() reads world.entities' names
	var stops_script := GDScript.new()
	stops_script.source_code = "extends Node\nvar world := {\"entities\": {1: {\"extra\": {\"n\": \"Idle stop\"}}}}\n"
	stops_script.reload()
	stops_player.set_script(stops_script)
	var old_player = ui.player
	ui.player = stops_player
	tw.search = "nomatch"
	var found_none: Array = tw._entries_for("Stations", tw._trains())
	tw.search = "iro"
	var found_iron: Array = tw._entries_for("Stations", tw._trains())
	tw.search = ""
	ui.player = old_player
	stops_player.free()
	check(found_none.is_empty() and found_iron.any(func(e: Array) -> bool: return e[0] == "Iron")
		and not found_iron.any(func(e: Array) -> bool: return e[0] == "Idle stop"),
		"the Stations tab's list follows the search box: %s / %s" % [found_none, found_iron])
	var ctrl_f := InputEventKey.new()
	ctrl_f.keycode = KEY_F
	ctrl_f.ctrl_pressed = true
	ctrl_f.pressed = true
	tw._unhandled_key_input(ctrl_f)
	check(tw._search_box.visible, "Ctrl+F opens the overview's search, as its button says")
	tw.toggle_search()
	# S6: trl's 14th field, the tiles left, on the card.
	tw.filter = ""
	m.handle({"t": "trl", "part": 1, "parts": 1, "l": [[3, "on_the_path", 0, "Iron", "", 2, 720, 0, 0, 1, 50, [], [], 120]]})
	await get_tree().process_frame
	var heading_card: Node = tw.find_child("Train3", true, false)
	var heading_state = heading_card.find_child("State", true, false) if heading_card != null else null
	check(int(m.trains_overview[0].get("dist", -2)) == 120 and heading_state is RichTextLabel
		and (heading_state as RichTextLabel).get_parsed_text() == "Heading to Iron [120m]",
		"S6: the overview's card says how far the train still has to go: %s" % [(heading_state as RichTextLabel).get_parsed_text() if heading_state is RichTextLabel else heading_state])
	Switches.reset_cache()
	await _trains_overview_lists(ui, m)
	ui.trains_window.open(false)
	await _logic_windows(screen, ui)
	await _logic2_windows(screen, ui)
	await _kept_changes(screen, ui)
	screen.close()
	screen.protos = old_protos

	# --- splitting transfers with a machine open ------------------------------------------------
	screen.request(901, {"t": "open", "u": 901, "p": 1, "x": 0, "y": 0})
	screen.handle({"t": "gui", "u": 901, "p": 1, "kind": "container", "inv": {"chest": [["coal", 9]]}, "slots": {"chest": [["coal", 9], 0]}})
	await get_tree().process_frame
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 100], ["iron-plate", 50], 0]}})
	sent()
	click_main(ui, 1, MOUSE_BUTTON_RIGHT, true)
	check(sent_one("xfer").get("k") == "half", "Shift+right click puts half the stack in")
	click_main(ui, 1, MOUSE_BUTTON_RIGHT, false, true)
	check(sent_one("xfer").get("k") == "allhalf", "Ctrl+right click puts half of each stack of the item in")
	ui._on_machine_slot("chest", 1, "coal", 9, MOUSE_BUTTON_RIGHT, true, false)
	var half_take := sent_one("xfer")
	check(half_take.get("k") == "half" and half_take.get("from") == "chest", "Shift+right click on the machine takes half the stack")
	await _input_rules(hud, player, screen)
	screen.close()
	ui.close_all()


## TRAIN-GAPS S3, S4, S7, S8 (schedule_dialogs.gd): Factorio's station picker ("Add station", "Change
## station", "Add temporary station") with its order, search, typed name and the stops' accessibility;
## red stations; the time slider; Shift / Ctrl clicks on the map and on the locomotive's camera.
func _train_dialogs(screen: MachineScreen, ui) -> void:
	var m = ui.model
	var tr := {"id": 1, "state": "on_the_path", "manual": 0, "station": "", "dest": "iron 9", "speed": 0, "pos": [2560, 2560],
		"stops": ["iron 10", "Copper", "[item=coal] Coal", "iron 9"], "sx": ["Nowhere"], "sd": {"Copper": [2, 2]},
		"sched": {"current": 1, "group": "", "records": [
			{"station": "iron 9", "wait_conditions": [{"type": "time", "compare_type": "or", "ticks": 600}]},
			{"station": "Nowhere", "wait_conditions": [{"type": "inactivity", "compare_type": "or", "ticks": 300}]},
			{"station": "Copper", "wait_conditions": []}], "interrupts": []}}
	var show := func() -> void:
		screen.handle({"t": "gui", "u": 900, "p": 14, "kind": "train", "inv": {}, "tr": tr.duplicate(true)})
	show.call()
	await get_tree().process_frame
	sent()
	if not ScheduleDialogs.picker:
		return
	# S7: the bridge's sx / sd make a record's name red, with Factorio's words.
	var missing := screen.find_child("Station2", true, false) as Control
	var all_off := screen.find_child("Station3", true, false) as Control
	var fine := screen.find_child("Station1", true, false) as Control
	check(missing != null and missing.get_meta("ink", Color.BLACK) == ScheduleDialogs.STOP_RED and missing.tooltip_text == "No stops with this name exist."
		and all_off != null and all_off.get_meta("ink", Color.BLACK) == ScheduleDialogs.STOP_RED and all_off.tooltip_text == "Both stops are disabled."
		and fine != null and not fine.has_meta("ink") and fine.tooltip_text == "Change station",
		"S7: a station no stop has is red ('No stops with this name exist.'), one whose stops are all disabled too ('Both stops are disabled.')")
	# S3: "+ Add station" opens Factorio's window, which asks which stops the train can get to.
	var add := screen.find_child("AddStation", true, false) as Button
	if add != null:
		add.pressed.emit()
	var pop := screen.get_node_or_null("StationPicker") as Control
	check(pop != null and pop.get_meta("title") == "Add station" and int(sent_one("train_access").get("u", 0)) == 900,
		"S3: + Add station opens the Add station window, and asks the bridge for the stops' accessibility (train_access)")
	var list: Node = pop.find_child("StationList", true, false) if pop != null else null
	var rows := func() -> Array:
		return list.get_children().filter(func(b): return not b.is_queued_for_deletion()).map(func(b): return b.get_meta("stop")) if list != null else []
	check(rows.call() == ["[item=coal] Coal", "Copper", "iron 9", "iron 10"], "S3: the stops in Factorio's natural, case-insensitive order: %s" % [rows.call()])
	m.handle({"t": "tra", "u": 900, "l": [["Copper", 0, 2], ["iron 10", 1, 3]]})
	var row_of := func(n: String) -> Button:
		for b in (list.get_children() if list != null else []):
			if str(b.get_meta("stop", "")) == n and not b.is_queued_for_deletion():
				return b
		return null
	var copper: Button = row_of.call("Copper")
	var iron10: Button = row_of.call("iron 10")
	var iron9: Button = row_of.call("iron 9")
	check(copper != null and copper.get_theme_color("font_color") == ScheduleDialogs.INACCESSIBLE
		and copper.tooltip_text == "Both stops are inaccessible from current position.\nBoth stops are disabled."
		and iron10 != null and iron10.get_theme_color("font_color") == ScheduleDialogs.PARTLY and iron10.tooltip_text == "Only 1 out of 3 stops is accessible."
		and iron9 != null and iron9.tooltip_text == "",
		"S3: the answer (tra) turns a stop the train can't get to red, one only partly blue, in Factorio's words")
	var field := pop.find_child("StationField", true, false) as LineEdit if pop != null else null
	if field != null:
		field.text = "IRON"
		field.text_changed.emit("IRON")
	check(rows.call() == ["iron 9", "iron 10"], "S3: typing filters the list: %s" % [rows.call()])
	if field != null:
		field.text = "Gold"
		field.text_changed.emit("Gold")
	check(field != null and field.tooltip_text == "No stops with this name exist." and rows.call().is_empty(),
		"S3: a typed name no stop has says 'No stops with this name exist.'")
	if field != null:
		field.text_submitted.emit("Gold")
	var typed := sent_one("train_add_stop")
	check(typed.get("station") == "Gold" and typed.get("waits", [{}])[0].get("ticks") == 1800 and (pop == null or pop.is_queued_for_deletion()),
		"S3: Enter adds the typed name (with the new record's wait) and closes the window: %s" % [typed])
	await get_tree().process_frame
	if add != null:
		add.pressed.emit()
	pop = screen.get_node_or_null("StationPicker") as Control
	if pop != null:
		pop.get_meta("pick").call("Copper", true)
	check(sent_one("train_temp").get("station") == "Copper", "S3: Ctrl+click on a stop in Add station inserts it as a temporary stop")
	await get_tree().process_frame
	# Ctrl held on "+ Add station" opens "Add temporary station".
	var ctrl_down := InputEventKey.new()
	ctrl_down.keycode = KEY_CTRL
	ctrl_down.pressed = true
	Input.parse_input_event(ctrl_down)
	Input.flush_buffered_events()
	if add != null:
		add.pressed.emit()
	var ctrl_up := ctrl_down.duplicate() as InputEventKey
	ctrl_up.pressed = false
	Input.parse_input_event(ctrl_up)
	Input.flush_buffered_events()
	pop = screen.get_node_or_null("StationPicker") as Control
	var temp_title := str(pop.get_meta("title", "")) if pop != null else ""
	if pop != null:
		pop.get_meta("pick").call("iron 9", false)
	check(temp_title == "Add temporary station" and sent_one("train_temp").get("station") == "iron 9",
		"S3: Ctrl+click on + Add station opens Add temporary station, whose pick is a temporary stop: %s" % temp_title)
	await get_tree().process_frame
	# S3: a record's station opens "Change station"; the bridge changes it, keeping its waits.
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	if fine != null:
		fine.gui_input.emit(click)
	pop = screen.get_node_or_null("StationPicker") as Control
	var change_field := pop.find_child("StationField", true, false) as LineEdit if pop != null else null
	check(pop != null and pop.get_meta("title") == "Change station" and change_field != null and change_field.text == "iron 9",
		"S3: clicking a record's station opens Change station with its name")
	screen._rebuild_now()
	await get_tree().process_frame
	check(pop != null and screen.get_node_or_null("StationPicker") == pop and not pop.is_queued_for_deletion(), "the window stays open as the train's window refreshes")
	if pop != null:
		pop.get_meta("pick").call("Copper", false)
	var change := sent_one("train_station")
	check(change.get("i") == 1 and change.get("station") == "Copper" and int(change.get("u", 0)) == 900, "S3: picking sends train_station for that record: %s" % [change])
	await get_tree().process_frame
	# S8: the time button opens the slider; a drag sets it on release, a typed number past its end is kept.
	var wait_button := _find_button(screen, "10 s")
	if wait_button != null:
		wait_button.pressed.emit()
	var tp := screen.get_node_or_null("WaitTimePopup") as Control
	var slider := tp.find_child("WaitSlider", true, false) as HSlider if tp != null else null
	var secs := tp.find_child("WaitSeconds", true, false) as LineEdit if tp != null else null
	check(slider != null and secs != null and slider.value == 10 and slider.max_value == ScheduleDialogs.SLIDER_MAX and secs.text == "10",
		"S8: the time wait's button opens a slider and the seconds")
	if slider != null:
		slider.value = 45
		slider.drag_ended.emit(true)
	var dragged := sent_one("set_schedule")
	check(secs != null and secs.text == "45" and dragged.get("records", [{}])[0].get("wait_conditions", [{}])[0].get("ticks") == 2700,
		"S8: dragging the slider shows and sets the seconds: %s" % [dragged.get("records", [{}])[0]])
	if secs != null:
		secs.text = "900"
		secs.text_submitted.emit("900")
	var typed_wait := sent_one("set_schedule")
	check(typed_wait.get("records", [{}])[0].get("wait_conditions", [{}])[0].get("ticks") == 54000 and slider != null and slider.value == ScheduleDialogs.SLIDER_MAX
		and tp.is_queued_for_deletion(), "S8: a typed 900 s is kept past the slider's end, and Enter closes it")
	await get_tree().process_frame
	# S4: Shift / Ctrl+left click on the map with the locomotive's window open.
	var shift_click := click.duplicate() as InputEventMouseButton
	shift_click.shift_pressed = true
	var ctrl_click := click.duplicate() as InputEventMouseButton
	ctrl_click.ctrl_pressed = true
	var ping_click := ctrl_click.duplicate() as InputEventMouseButton
	ping_click.alt_pressed = true
	var on_map: Callable = ui.map_view.schedule_click
	check(on_map.is_valid() and bool(on_map.call(shift_click, Vector2(12.5, -3.25), 2.0)), "S4: Shift+click on the map with a locomotive open is taken")
	var add_at := sent_one("train_add_stop")
	check(add_at.get("x") == 3200 and add_at.get("y") == -832 and add_at.get("r") == 512 and add_at.get("waits", [{}])[0].get("ticks") == 1800,
		"S4: ... and asks the bridge to add the stop there: %s" % [add_at])
	var temp_rail: Array = sent_one("train_temp").get("rail", []) if bool(on_map.call(ctrl_click, Vector2(12.5, -3.25), 2.0)) else []
	check(temp_rail.map(func(v): return int(v)) == [3200, -832],
		"S4: Ctrl+click asks for a temporary stop there (train_temp with r)")
	check(not bool(on_map.call(click, Vector2(1, 1), 2.0)) and not bool(on_map.call(ping_click, Vector2(1, 1), 2.0)) and nothing_sent(),
		"S4: a plain click and Ctrl+Alt (Factorio's ping) are left to the map")
	# The locomotive's camera: the ground under the click.
	var holder := screen.find_child("TrainCamera", true, false) as SubViewportContainer
	var cam = screen.get_meta("train_camera") if screen.has_meta("train_camera") else null
	var ground = ScheduleDialogs.camera_ground(holder, cam as Camera3D, holder.size / 2.0) if holder != null else null
	check(ground is Vector2 and (ground as Vector2).distance_to(Vector2(10, 10)) < 0.5,
		"S4: the middle of the train's camera is the ground under the train: %s" % [ground])
	if holder != null:
		var cam_click := shift_click.duplicate() as InputEventMouseButton
		cam_click.position = holder.size / 2.0
		holder.gui_input.emit(cam_click)
	var cam_add := sent_one("train_add_stop")
	check(absi(int(cam_add.get("x", 0)) - 2560) < 128 and absi(int(cam_add.get("y", 0)) - 2560) < 128, "S4: Shift+click on the camera adds the stop there: %s" % [cam_add])
	# The switches: the drop-down again, typed seconds.
	ScheduleDialogs.picker = false
	ScheduleDialogs.slider = false
	screen._rebuild_now()
	await get_tree().process_frame
	var off_station := screen.find_child("Station2", true, false) as Control
	check(screen.find_child("AddStation", true, false) is MenuButton and _texts(screen).has("seconds passed")
		and off_station != null and not off_station.has_meta("ink"),
		"--station-picker=off / --wait-slider=off: the drop-down and typed seconds, no red")
	ScheduleDialogs.picker = true
	ScheduleDialogs.slider = true
	screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "stop", "inv": {}, "stop": {"name": "Iron", "limit": -1, "count": 1}})
	await get_tree().process_frame
	check(not bool(on_map.call(shift_click, Vector2(1, 1), 2.0)), "S4: with a train stop's window open, Shift+click is the map's again")
	sent()


## Slot rules recorded from Factorio 2.1.23 itself (tools/ui_reference/f3d-ui-capture/rules.lua:
## cursor_transfer, cursor_split, stack_transfers, clear_cursor, pipette): merging what fits, a full
## stack left alone, one into the hand's own slot, dragging a stack across slots (left spreads it,
## right puts one in each), the middle click's item chooser, the pipette's biggest stack, Q
## putting a machine's stack into the inventory, and how the hand's slot is drawn.


func _input_rules(hud: Hud, player: Node, screen: MachineScreen) -> void:
	var ui = hud.ui
	var m = ui.model
	screen.close()
	ui.close_all()
	ui.hand = {}
	player.cursor_item = ""
	ui.toggle_inventory()
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 80], ["iron-plate", 50], 0, 0, 0, 0, 0, 0, 0, 0]}})
	await get_tree().process_frame
	sent()
	click_main(ui, 1)
	await get_tree().process_frame
	var whole: Slot = ui.window._grid.get_child(0)
	check(whole.hand and whole.hand_left == -1, "a stack picked up whole leaves Factorio's hand alone on its slot")
	click_main(ui, 2)
	var mv := sent_one("move")
	check(mv.get("fi") == 1 and mv.get("ti") == 2 and player.cursor_item == "iron-plate" and ui.hand.has("merge"),
		"a click onto the same item moves what fits and keeps holding until the mod answers")
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 30], ["iron-plate", 100], 0, 0, 0, 0, 0, 0, 0, 0]}})
	await get_tree().process_frame
	check(player.cursor_item == "iron-plate" and ui.hand.get("index") == 1 and ui.hand_count() == 30 and not ui.hand.has("merge"),
		"what didn't fit stays in the cursor (2.1.23: 80 onto 50 leaves 30 held)")
	click_main(ui, 3)
	sent()
	m.handle({"t": "slots", "l": {"main": [0, ["iron-plate", 100], ["iron-plate", 30], 0, 0, 0, 0, 0, 0, 0]}})
	await get_tree().process_frame
	check(player.cursor_item == "" and ui.hand.is_empty(), "a put-down that empties the hand's slot empties the cursor (no refill)")

	# right click on the hand's own slot puts one back
	click_main(ui, 3)
	click_main(ui, 3, MOUSE_BUTTON_RIGHT)
	await get_tree().process_frame
	var own: Slot = ui.window._grid.get_child(2)
	check(sent_one("move").is_empty() and ui.hand_count() == 29 and own.hand_left == 1,
		"right click on the hand's slot puts one back there (2.1.23: 1 in the slot, 36 of 37 held)")
	click_main(ui, 3)
	check(ui.hand.is_empty(), "and a click there puts the rest back")

	# dragging: the right button puts one in each slot crossed
	click_main(ui, 3)
	click_main(ui, 5, MOUSE_BUTTON_RIGHT)
	ui._spread_to("main", 6, 0)
	ui._spread_to("main", 6, 0)
	ui._spread_to("main", 2, 0)
	var ones := sent().filter(func(c): return c.get("t") == "move" and int(c.get("n", 0)) == 1)
	check(ones.size() == 3 and ones[1].get("ti") == 6 and ones[2].get("ti") == 2,
		"right drag puts one in each slot crossed, once each, onto the same item too")
	ui._spread = {}
	ui.clear_cursor()
	# the left button spreads the stack evenly; what doesn't divide stays held
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 50], 0, 0, 0, 0, 0, 0, 0, 0, 0]}})
	await get_tree().process_frame
	sent()
	click_main(ui, 1)
	click_main(ui, 5)
	ui._spread_to("main", 6, 0)
	var moves := sent()
	check(moves.size() == 2 and moves[1].get("fi") == 5 and moves[1].get("ti") == 6 and int(moves[1].get("n")) == 25,
		"left drag over a second slot: half of the 50 goes on")
	ui._spread_to("main", 7, 0)
	moves = sent()
	var to7 := 0
	var back := 0
	for c in moves:
		if c.get("ti") == 7:
			to7 += int(c["n"])
		elif c.get("ti") == 1:
			back += int(c["n"])
	check(to7 == 16 and back == 2 and player.cursor_item == "iron-plate" and ui.hand.get("index") == 1,
		"a third slot: 16 each, the 2 left over back in the cursor")
	ui._spread = {}
	# the same through mouse motion over a slot with the button held
	ui.clear_cursor()
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 50], 0, 0, 0, 0, 0, 0, 0, 0, 0]}})
	await get_tree().process_frame
	sent()
	click_main(ui, 1)
	click_main(ui, 5)
	var target: Control = ui.window._grid.get_child(7)
	var motion := InputEventMouseMotion.new()
	motion.position = target.get_global_rect().get_center()
	motion.button_mask = MOUSE_BUTTON_MASK_LEFT
	ui._input(motion)
	moves = sent()
	check(moves.size() == 2 and moves[1].get("ti") == 8, "dragging over a slot with the left button held spreads onto it")
	motion.button_mask = 0
	ui._input(motion)
	check(ui._spread.is_empty(), "letting go ends the spreading")
	ui.clear_cursor()

	# middle click: an empty slot with nothing held asks which item to filter it to
	ui._on_character_slot("main", 9, MOUSE_BUTTON_MIDDLE, false, false)
	check(ui.picker.is_open(), "middle click on an empty slot opens the item chooser for its filter")
	ui.picker.close()

	# the pipette takes the biggest stack; Q puts a machine's stack into the inventory
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 5], ["transport-belt", 30], ["transport-belt", 100], 0, 0, 0, 0, 0, 0, 0]}})
	await get_tree().process_frame
	check(ui.pick_from_inventory("transport-belt") and ui.hand.get("index") == 3 and ui.hand_count() == 100,
		"pipette: the biggest stack of the item, with its hand (2.1.23 takes a full stack)")
	ui.clear_cursor()
	# A full inventory: the chest's stack stays in the chest while held (with a free slot it would
	# move into the inventory at once, I7, _play).
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 5], ["transport-belt", 30], ["transport-belt", 100], ["coal", 50],
		["coal", 50], ["coal", 50], ["coal", 50], ["coal", 50], ["coal", 50], ["coal", 50]]}})
	await get_tree().process_frame
	screen.unit = 78
	screen.handle({"t": "gui", "u": 78, "p": 0, "kind": "container", "inv": {"chest": [["coal", 10]]},
		"slots": {"chest": [["coal", 10], 0, 0, 0]}, "status": "working"})
	await get_tree().process_frame
	sent()
	screen.slot_clicked.emit("chest", 1, "coal", 10, MOUSE_BUTTON_LEFT, false, false)
	await get_tree().process_frame
	check(ui.window.hand_slot.is_empty() and screen.hand_slot.size() == 3, "a stack from a chest: the hand array carries the count")
	ui.clear_cursor()
	var back_in := sent_one("xfer")
	check(back_in.get("from") == "chest" and back_in.get("k") == "stack" and int(back_in.get("u", 0)) == 78 and player.cursor_item == "",
		"Q with a chest's stack puts it in the inventory (2.1.23's clear_cursor)")
	screen.close()
	ui.close_all()


## The character's gear: the armour's equipment grid in the character window (picking up, moving,
## putting from the inventory, Shift+click both ways), Alt+F / Alt+E and the shortcuts, the
## Character tab, the shield and energy bars, the damage flash and low-health tint, the respawn
## screen, the players window and the names over other players' characters.


func _gear(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var m = ui.model
	ui.close_all()
	player.cursor_item = ""
	ui.hand = {}
	m.forget_pedia_page("item", "power-armor-mk2")
	ui._prefetched_items.erase("power-armor-mk2")
	sent()
	m.handle({"t": "slots", "l": {"main": [["energy-shield-equipment", 2], 0, ["iron-plate", 10], 0], "armor": [["power-armor-mk2", 1]]}})
	# The worn armour's page is asked for as it is put on: the first hover over its slot has the stats.
	await get_tree().process_frame
	check(sent().any(func(c: Dictionary) -> bool: return c.get("t") == "pedia" and c.get("kind") == "item" and c.get("name") == "power-armor-mk2"),
		"the worn armour's stats are asked for before its slot is pointed at")
	m.handle({"t": "pedia", "kind": "item", "name": "power-armor-mk2", "found": 1, "d": {"stack": 1, "grid": [10, 10], "bonus": 30, "res": [["physical", 10, 40], ["acid", 0, 70]]}})
	var worn_tip: Control = ui.weapons._armor._make_custom_tooltip("")
	var worn_texts: String = "|".join(_texts(worn_tip))
	check(worn_texts.contains("10/40%") and worn_texts.contains("10×10"), "the worn armour's tooltip has its resistances and grid: %s" % worn_texts)
	worn_tip.free()
	m.handle({"t": "eq", "kind": "char", "u": 77, "w": 10, "h": 10, "sh": 30, "msh": 150, "bat": 5000000, "mbat": 100000000,
		"gen": 750000, "mv": 300, "inv": 0, "mvon": 1, "nv": 1, "rb": 1, "l": [
			["fission-reactor-equipment", 0, 0, 4, 4, "normal", 0, 0, 0, 0, 0],
			["energy-shield-mk2-equipment", 4, 0, 2, 2, "normal", 1000, 360000, 30, 150, 0],
			["exoskeleton-equipment", 6, 0, 2, 4, "normal", 400000, 400000, 0, 0, 0],
			["personal-roboport-equipment", 8, 0, 2, 2, "normal", 1, 35000000, 0, 0, 0]]})
	check(m.grid("char")["w"] == 10 and m.equipment_at("char", Vector2i(7, 3)).get("name") == "exoskeleton-equipment"
		and m.equipment_at("char", Vector2i(5, 5)).is_empty(), "eq message: the grid and what covers each cell")
	ui.toggle_inventory()
	await get_tree().process_frame
	check(not ui.window._armor_frame.visible, "the armour's grid stays shut with the inventory, as in Factorio")
	ui._on_character_slot("armor", 1, MOUSE_BUTTON_RIGHT, false, false)
	check(ui.window.armor_open, "right click on the armour opens its grid")
	await get_tree().process_frame
	check(ui.window._armor_frame.visible and ui.window.side == ui.window._armor_frame
		and ui.window.armor_grid.custom_minimum_size == Vector2(10, 10) * float(Kit.px(40)) and not ui.window._crafting_frame.visible,
		"the armour opens as its own window: the inventory and the whole 10x10 grid, no crafting")
	check(_texts(ui.window).has("Power armor MK2") or _texts(ui.window).has("Power armor mk2"), "titled with the armour's name")
	check(_texts(ui.window).has("Equipment grid") and _texts(ui.window).has("Equipment grid size:") and _texts(ui.window).has("10×10")
		and _texts(ui.window).has("Shield capacity:") and _texts(ui.window).has("150") and _texts(ui.window).has("100 MJ")
		and _texts(ui.window).has("• Max. robots:") and _texts(ui.window).has("10"),
		"with Factorio's summary under it: grid size, battery and shield capacity, the roboport's robots")
	sent()
	# Click a piece: it is picked up; click an empty cell: it moves there.
	ui._on_grid_clicked("char", Vector2i(7, 2), MOUSE_BUTTON_LEFT, false)
	check(player.cursor_item == "exoskeleton-equipment" and ui.hand.get("role") == "grid" and ui.hand.get("cell") == Vector2i(6, 0),
		"a click on a piece picks it up (by any of its cells)")
	ui._process(0.0)
	check(ui.window.armor_grid.grabbed == Vector2i(6, 0) and ui.window.armor_grid.held_size == Vector2i(2, 4),
		"the grid shows it grabbed, and where it would go")
	ui._on_grid_clicked("char", Vector2i(0, 5), MOUSE_BUTTON_LEFT, false)
	var mv := sent_one("eq_move")
	check(mv.get("x") == 6 and mv.get("y") == 0 and mv.get("tx") == 0 and mv.get("ty") == 5 and mv.get("kind") == "char"
		and player.cursor_item == "", "a click elsewhere in the grid moves it there (eq_move)")
	# Pick up, then click an empty inventory slot: back into the inventory there.
	ui._on_grid_clicked("char", Vector2i(8, 1), MOUSE_BUTTON_LEFT, false)
	click_main(ui, 2)
	var tk := sent_one("eq_take")
	check(tk.get("x") == 8 and tk.get("y") == 0 and tk.get("ti") == 2 and ui.hand.is_empty(), "and onto an empty inventory slot (eq_take into it)")
	# A stack of equipment from the inventory onto the grid.
	click_main(ui, 1)
	check(player.cursor_item == "energy-shield-equipment" and ui.hand.get("role") == "main", "equipment picked up in the inventory")
	ui._process(0.0)
	check(ui.window.armor_grid.held_item == "energy-shield-equipment", "the grid shows where the held equipment would go")
	ui._on_grid_clicked("char", Vector2i(4, 4), MOUSE_BUTTON_LEFT, false)
	var put := sent_one("eq_put")
	check(put.get("fi") == 1 and put.get("x") == 4 and put.get("y") == 4 and put.get("kind") == "char", "clicked into the grid at that cell (eq_put)")
	ui._drop_hand()
	# Shift+click both ways.
	click_main(ui, 1, MOUSE_BUTTON_LEFT, true)
	put = sent_one("eq_put")
	check(put.get("fi") == 1 and not put.has("x"), "Shift+click on equipment in the inventory puts it where it fits")
	click_main(ui, 3, MOUSE_BUTTON_LEFT, true)
	check(sent_one("eq_put").is_empty(), "but not iron plates")
	ui._on_grid_clicked("char", Vector2i(5, 1), MOUSE_BUTTON_LEFT, true)
	tk = sent_one("eq_take")
	check(tk.get("x") == 4 and tk.get("y") == 0 and not tk.has("ti"), "Shift+click on a piece takes it to the inventory")
	# Alt+F and Alt+E, and their shortcuts.
	for code in [KEY_F, KEY_E]:
		var ev := InputEventKey.new()
		ev.physical_keycode = code
		ev.keycode = code
		ev.alt_pressed = true
		ev.pressed = true
		get_viewport().push_input(ev)
		await get_tree().process_frame
	var toggles: Array = sent().filter(func(c): return c.get("t") == "eq_toggle")
	check(toggles.size() == 2 and toggles[0].get("what") == "roboport" and toggles[0].get("on") == 0
		and toggles[1].get("what") == "movement" and toggles[1].get("on") == 0, "Alt+F and Alt+E switch the roboport and exoskeletons off")
	ui._process(0.0)
	ui.shortcuts.update_unlocks({"personal-roboport-equipment": {"state": 2}, "exoskeleton-equipment": {"state": 2}})
	check(ui.shortcuts._buttons["roboport"].visible and ui.shortcuts._buttons["roboport"].button_pressed
		and ui.shortcuts._buttons["exoskeleton"].visible, "the shortcut bar has both switches while the armour has the equipment")
	ui._on_shortcut("exoskeleton")
	check(sent_one("eq_toggle").get("what") == "movement", "the exoskeleton shortcut switches it")
	# The artillery and discharge remotes: the shortcut puts the remote in the cursor, a click uses it (the mod's capsule).
	ui._on_shortcut("artillery")
	check(player.cursor_tool == "artillery", "the artillery remote shortcut holds the remote tool")
	ui._on_shortcut("discharge")
	check(player.cursor_tool == "discharge", "the discharge remote shortcut holds the remote tool")
	player.cursor_tool = ""
	var pi = load("res://scripts/player/player_input.gd").new()
	pi.cursor_tool = "artillery"
	pi.ground = Vector2(12.5, -3.0)
	pi.has_ground = true
	pi._lmb_down = true
	var up := InputEventMouseButton.new()
	up.button_index = MOUSE_BUTTON_LEFT
	up.pressed = false
	pi._input(up)
	var thrown := sent_one("throw")
	check(thrown.get("item") == "artillery-targeting-remote" and thrown.get("x") == 3200 and thrown.get("y") == -768, "a click with the remote sends its capsule use at the cursor (throw)")
	pi.free()
	var cb := _find_checkbox(ui.window, "Personal roboport")
	check(cb == null or not cb.is_visible_in_tree(), "the armour window has no switches (Factorio has them on the shortcut bar)")
	# The Character tab.
	m.handle({"t": "cinfo", "craft": 1000, "mine": 1500, "run": 1000, "speed": 195, "eqmv": 300, "reach": 100, "build": 100,
		"rreach": 27, "pick": 11, "loot": 20, "drop": 100, "invb": 10, "eqinv": 20, "trash": 10, "hp": 250, "hpb": 0, "robots": 4, "slots": 110})
	if ui.window.side != null:
		ui.window.hide_side(ui.window.side)  # the armour's grid has the right half: the tab shows without it
	ui.window.open_crafting(true)
	ui.window.show_tab("Character")
	var info: Array = _texts(ui.window)
	check(info.has("Mining speed") and info.has("150%  (+50%)") and info.has("2.7") and info.has("110  (+10 bonus, +20 armor)")
		and info.has("100%  (+30% equipment)"), "the Character tab: bonuses, distances, slots, the equipment's running bonus")
	ui.window.show_tab("Crafting")
	ui.close_all()
	m.handle({"t": "eq", "kind": "char", "u": 77, "w": 0, "h": 0, "l": []})
	ui._process(0.0)
	check(not ui.window._armor_frame.visible and not ui.shortcuts._buttons["roboport"].visible, "without a grid: no armour panel, no switches")
	# Shield, energy, damage.
	hud.set_health(250, 250)
	hud.set_shield(150, 150)
	check(not hud.shield_bar.visible, "a full shield isn't shown")
	hud.set_shield(90, 150)
	check(hud.shield_bar.visible and hud.shield_bar.value == 90 and hud.damage.flash > 0.9, "a hit on the shield shows it over the health bar, with a red flash")
	hud.damage.flash = 0.0
	m.handle({"t": "eq", "kind": "char", "u": 77, "w": 2, "h": 2, "sh": 0, "msh": 0, "bat": 10, "mbat": 100, "gen": 0, "mv": 0, "inv": 0,
		"mvon": 1, "nv": 0, "l": [["battery-equipment", 0, 0, 1, 2, "normal", 10, 100, 0, 0, 0]]})
	check(not hud.energy_bar.visible and ui.weapons._energy.visible and is_equal_approx(ui.weapons._energy.value, 0.1),
		"batteries show their charge beside the armour slot, not over the quickbar")
	m.handle({"t": "eq", "kind": "char", "u": 77, "w": 2, "h": 2, "sh": 0, "msh": 0, "bat": 100, "mbat": 100, "gen": 0, "mv": 0, "inv": 0,
		"mvon": 1, "nv": 0, "l": [["battery-equipment", 0, 0, 1, 2, "normal", 100, 100, 0, 0, 0]]})
	check(not hud.energy_bar.visible and ui.weapons._energy.visible and is_equal_approx(ui.weapons._energy.value, 1.0),
		"full batteries stay shown beside the armour slot and hidden over the quickbar")
	hud.set_health(200, 250)
	check(hud.health_bar.visible and hud.health_bar.value == 200 and is_equal_approx(ui.weapons._energy.value, 1.0),
		"losing health shows the middle health bar without changing the armour power bar")
	check(hud.damage.flash > 0.9 and hud.damage.low == 0.0 and hud.damage.visible, "losing health flashes the screen's edges")
	m.handle({"t": "eq", "kind": "char", "u": 77, "w": 0, "h": 0, "l": []})
	check(not ui.weapons._energy.visible and not hud.energy_bar.visible, "without batteries, the armour power bar hides")
	Switches.set_test_args(PackedStringArray(["--power-bar=middle"]))
	m.handle({"t": "eq", "kind": "char", "u": 77, "w": 2, "h": 2, "sh": 0, "msh": 0, "bat": 10, "mbat": 100, "gen": 0, "mv": 0, "inv": 0,
		"mvon": 1, "nv": 0, "l": [["battery-equipment", 0, 0, 1, 2, "normal", 10, 100, 0, 0, 0]]})
	hud.set_health(125, 250)
	check(hud.energy_bar.visible and hud.energy_bar.value == 10 and is_equal_approx(ui.weapons._energy.value, 0.5),
		"--power-bar=middle restores the middle energy bar and health beside the armour")
	Switches.reset_cache()
	m.handle({"t": "eq", "kind": "char", "u": 77, "w": 0, "h": 0, "l": []})
	hud.set_health(25, 250)
	check(hud.damage.low > 0.5, "low health tints the screen red")
	hud.set_health(250, 250)
	hud.damage.flash = 0.0
	hud.damage._process(0.0)
	check(hud.damage.low == 0.0 and not hud.damage.visible, "healed: no tint")
	# The respawn screen.
	ui.window.open_crafting(true)
	m.handle({"t": "dead", "left": 600, "x": 256, "y": 512})
	await get_tree().process_frame
	check(not ui.window.crafting_open, "dying closes the character's window")
	check(ui.death_screen.visible and _texts(ui.death_screen).has("You died. Bad luck. Respawn in 10 seconds.")
		and not ui.death_screen._button.visible and ui.death_screen.died_at == Vector2(1, 2), "dead: Factorio's respawn screen counts down")
	m.handle({"t": "dead", "left": 0})
	ui.death_screen._process(0.0)
	check(ui.death_screen._button.visible, "with nothing left to wait for, the Respawn button")
	ui.death_screen._button.pressed.emit()
	check(not sent_one("respawn").is_empty(), "which asks for the respawn")
	ui.death_screen.alive()
	check(not ui.death_screen.visible, "the new character's `me` closes it")
	# Players.
	m.handle({"t": "pl", "me": 1, "u": 77, "l": [[1, "engineer", 1, 0, 55, 255, 77, "nauvis", 1, 0, ""],
		[2, "friend", 1, 255, 120, 0, 900, "vulcanus", 0, 0, "[builder]"], [3, "gone", 0, 90, 90, 90, 0, "nauvis", 0, 0, ""]]})
	ui.players_window.toggle()
	await get_tree().process_frame
	var names: Array = _texts(ui.players_window)
	check(ui.players_window.visible and names.has("engineer  (you)") and names.has("friend [builder]") and names.has("Offline")
		and names.has("Player management") and names.has("2 online"), "the players window lists everyone, online first, with tags")
	check(m.player_of_unit(900).get("name") == "friend", "a player by their character")
	key(KEY_ESCAPE)
	await get_tree().process_frame
	check(not ui.players_window.visible, "Esc closes the players window")
	var movers := MoverLayer.new()
	var protos := ProtoDB.new()
	protos.add_entities([[3, "character", "character", -0.2, -0.2, 0.2, 0.2, 1, 1, 1, 1, 1]])
	movers.protos = protos
	add_child(movers)
	movers.handle({"t": "mv", "k": 1, "part": 1, "parts": 1, "l": [[900, 3, 2560, 2560], [77, 3, 0, 0]]})
	var tags := PlayerTags.new()
	tags.movers = movers
	tags.model = m
	add_child(tags)
	movers.puppet_unit = 77
	tags._process(0.0)
	var label: Label3D = tags.get_child(0) if tags.get_child_count() > 0 else null
	check(tags.count() == 1 and label != null and label.text == "friend [builder]" and label.position.y > 2.0,
		"another player's name floats over their character, not over our own")
	tags.queue_free()
	movers.queue_free()
	sent()
## Circuit settings (gui.cc), combinators in full and the entity settings of entity_settings.gd.


func _circuit_screens(screen: MachineScreen, ui) -> void:
	var gui := func(kind: String, extra: Dictionary) -> void:
		var msg := {"t": "gui", "u": 900, "p": 1, "kind": kind, "inv": {}}
		msg.merge(extra, true)
		screen.handle(msg)
	# Constant combinator sections.
	gui.call("combinator", {"cb": {"enabled": true, "signals": [["item", "iron-plate", 10]],
		"sections": [{"g": "", "on": 1, "m": 1, "s": [["item", "iron-plate", 10]]}]}})
	await get_tree().process_frame
	var add_section := _find_button(screen, "Add section")
	if add_section != null:
		add_section.pressed.emit()
	var cb: Dictionary = sent_one("set_cb").get("cb", {})
	check(cb.get("sections", []).size() == 2 and cb["sections"][1].get("on") == 1, "a constant combinator gets a second section")
	# A signal's value: Factorio's "Set request" popup (the chooser, the number, a slider, the tick).
	gui.call("combinator", {"cb": {"enabled": true, "signals": [["item", "iron-plate", 10]],
		"sections": [{"g": "", "on": 1, "m": 1, "s": [["item", "iron-plate", 10]]}]}})
	await get_tree().process_frame
	var sig_grid = screen.find_child("Signals", true, false)
	if sig_grid != null:
		(sig_grid.get_child(0) as Slot).clicked.emit(MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	var vbox := ui.picker.find_child("ConstantBox", true, false) as LineEdit
	var vtick := ui.picker.find_child("ValueOk", true, false) as Button
	check(ui.picker.is_open() and ui.picker._title.text == "Set request" and vbox != null and vbox.text == "10" and vtick != null and vtick.visible,
		"clicking a signal opens Set request with its value")
	if vbox != null:
		vbox.text = "25"
		vtick.pressed.emit()
	cb = sent_one("set_cb").get("cb", {})
	check(not ui.picker.is_open() and int(cb.get("sections", [{}])[0].get("s", [[0, 0, 0]])[0][2]) == 25, "the tick sets the signal's value")
	# Decider: conditions with and/or and networks, outputs.
	gui.call("combinator", {"cb": {"conditions": [{"first_signal": {"type": "item", "name": "iron-plate"}, "comparator": ">", "constant": 5}],
		"outputs": [{"signal": {"type": "virtual", "name": "signal-A"}, "copy_count_from_input": true}]}})
	await get_tree().process_frame
	var add_cond := _find_button(screen, "+ Add condition")
	if add_cond != null:
		add_cond.pressed.emit()
	cb = sent_one("set_cb").get("cb", {})
	check(cb.get("conditions", []).size() == 2 and cb["conditions"][1].get("compare_type") == "or", "a decider gets a second condition (or)")
	gui.call("combinator", {"cb": {"conditions": [{"first_signal": {"type": "item", "name": "iron-plate"}, "comparator": ">", "constant": 5},
		{"first_signal": {"type": "virtual", "name": "signal-B"}, "comparator": "<", "constant": 3, "compare_type": "or"}],
		"outputs": [{"signal": {"type": "virtual", "name": "signal-A"}, "copy_count_from_input": true}]}})
	await get_tree().process_frame
	var andor := screen.find_child("AndOr", true, false) as Button
	if andor != null:
		andor.pressed.emit()
	cb = sent_one("set_cb").get("cb", {})
	check(cb.get("conditions", [{}, {}])[1].get("compare_type") == "and", "and/or between conditions")
	var green := screen.find_child("NetG", true, false) as CheckBox
	if green != null:
		green.button_pressed = false
	cb = sent_one("set_cb").get("cb", {})
	check(cb.get("conditions", [{}])[0].get("first_signal_networks", {}) == {"red": true, "green": false}, "a condition's signal read from the red network only")
	var const_out := screen.find_child("OutConst", true, false) as CheckBox
	if const_out != null:
		const_out.button_pressed = true
	cb = sent_one("set_cb").get("cb", {})
	check(cb.get("outputs", [{}])[0].get("copy_count_from_input") == false, "an output switches from the input count to a constant")
	# Arithmetic: the first operand is a signal or a constant, as the second.
	gui.call("combinator", {"cb": {"first_constant": 7, "operation": "+", "second_constant": 2, "output_signal": {"type": "virtual", "name": "signal-A"}}})
	await get_tree().process_frame
	await get_tree().process_frame
	var first_op := screen.find_child("FirstOperand", true, false) as Button
	check(first_op != null and first_op.text == "7", "an arithmetic combinator's first constant shows on its operand button")
	if first_op != null:
		first_op.pressed.emit()
	await get_tree().process_frame
	var fbox := ui.picker.find_child("ConstantBox", true, false) as LineEdit
	if fbox != null:
		fbox.text = "9"
		fbox.text_submitted.emit("9")
	cb = sent_one("set_cb").get("cb", {})
	check(cb.get("first_constant") == 9 and not cb.has("first_signal"), "the first operand's constant is sent")
	# Selector: every mode.
	gui.call("combinator", {"cb": {"operation": "select", "select_max": true, "index_constant": 0}})
	await get_tree().process_frame
	var mode := screen.find_child("SelectorMode", true, false) as OptionButton
	check(mode != null and mode.item_count == CircuitPanel.SELECTOR_MODES.size(), "the selector lists every mode")
	var no_quality := {"base": "2.1.0"}
	var base_ops: Array = CircuitPanel.selector_modes(no_quality, "select").map(func(m): return m[0])
	check(base_ops == ["select", "count", "random", "stack-size", "rocket-capacity", "time"],
		"without the quality mod the selector hides the quality modes, keeps rocket capacity: %s" % [base_ops])
	var kept: Array = CircuitPanel.selector_modes(no_quality, "quality-transfer").map(func(m): return m[0])
	check(kept.has("quality-transfer") and not kept.has("quality-filter") and kept.size() == 7,
		"a combinator already on a quality mode still shows that mode: %s" % [kept])
	check(CircuitPanel.selector_modes({}, "select").size() == 9 and CircuitPanel.selector_modes({"quality": "2.1.0"}, "select").size() == 9,
		"unknown mods or the quality mod active: all nine modes")
	if mode != null:
		mode.item_selected.emit(6)
	check(sent_one("set_cb").get("cb", {}).get("operation") == "quality-transfer", "choosing a selector mode sends it")
	gui.call("combinator", {"cb": {"operation": "quality-transfer", "quality_destination_signal": {"type": "virtual", "name": "signal-each"}}})
	await get_tree().process_frame
	check(_find_button(screen, "Quality from a signal") != null and _texts(screen).has("Output signal"), "quality transfer shows its settings")
	# The circuit connection of an inserter, with its network id.
	gui.call("inserter", {"ins": {"n": 0, "f": [], "st": 0, "max": 3, "sp": "none"}, "cc": {"o": "inserter", "w": 1, "nets": {"r": 5, "g": 0},
		"f": {"circuit_enable_disable": 0, "circuit_condition": {"comparator": "<", "constant": 0}, "circuit_read_hand_contents": 1,
		"circuit_hand_read_mode": "pulse", "circuit_set_stack_size": 0, "circuit_stack_control_signal": {}, "connect_to_logistic_network": 0,
		"logistic_condition": {"comparator": "<", "constant": 0}}, "ln": 1}, "sig": {"r": [["item", "iron-plate", 4]], "g": [], "ri": 5}})
	await get_tree().process_frame
	var dock = screen.circuit_dock
	check(_texts(dock).has("Circuit connection") and _texts(dock).has("Red network 5") and _texts(dock).has("Logistic connection")
		and _texts(dock).has("Input") and _texts(dock).has("Output"),
		"an inserter's circuit and logistic connection are in the docked windows, Input and Output apart, with the network id")
	check(dock.logistic_button.visible and not dock.is_open("logistic"), "the logistic window opens from its own title bar button")
	var enable := _find_checkbox(dock, "Enable if")
	if enable != null:
		enable.button_pressed = true
	var en_f: Dictionary = sent_one("set_cc").get("f", {})
	check(en_f.size() == 1 and int(en_f.get("circuit_enable_disable", 0)) == 1, "Enable/disable sends set_cc")
	var hold := _find_button(dock, "Hold")
	if hold != null:
		hold.button_pressed = true
	check(sent_one("set_cc").get("f", {}).get("circuit_hand_read_mode") == "hold", "the hand read mode")
	var spoiled := _find_button(screen, "Spoiled first")
	check(spoiled != null and spoiled.disabled, "Spoiled first / Fresh first are greyed until Spoiled priority is ticked")
	var spoil := _find_checkbox(screen, "Spoiled priority")
	if spoil != null:
		spoil.button_pressed = true
	check(sent_one("set_inserter").get("sp") == "spoiled-first", "an inserter's spoil priority")
	# A lamp's colour.
	gui.call("other", {"p": 11, "ao": 0, "col": [255, 255, 255], "cc": {"o": "lamp", "w": 1, "nets": {"r": 0, "g": 2}, "f": {"circuit_enable_disable": 0,
		"circuit_condition": {"comparator": "<", "constant": 0}, "use_colors": 1, "color_mode": "components",
		"red_signal": {"type": "virtual", "name": "signal-red"}, "rgb_signal": {"type": "virtual", "name": "signal-white"}}}})
	await get_tree().process_frame
	check(_texts(dock).has("Red") and not _texts(dock).has("RGB"), "a lamp in components mode shows its red signal, not the packed one")
	# docs/UI-DIFFERENCES.md, Lamp: the frame's entity preview, between the status line and the lamp's own rows.
	var lamp_always := _find_checkbox(screen, "Always on")
	check(screen._preview != null and screen._preview_proto == "small-lamp" and screen._preview.get_parent() == screen._body
		and lamp_always != null and screen._preview.get_index() < _child_of(screen._body, lamp_always).get_index(),
		"a lamp's window has the entity preview under its status line, over Always on")
	var always := _find_checkbox(screen, "Always on")
	if always != null:
		always.button_pressed = true
	check(sent_one("set_lamp").get("ao") == 1, "a lamp's Always on")
	var picker := screen.find_child("ColorPicker", true, false) as ColorPickerButton
	if picker != null:
		picker.color = Color8(255, 0, 0)
		picker.popup_closed.emit()
	check(sent_one("set_color").get("c", []).map(func(v): return int(v)) == [255, 0, 0], "a lamp's colour")
	# Programmable speaker.
	gui.call("other", {"p": 12, "spk": {"vol": 0.5, "mode": "local", "poly": 0, "vctl": 0, "vsig": {}, "inst": 0, "note": 0, "pitch": 0, "stop": 0,
		"al": {"show": 0, "map": 0, "icon": {}, "msg": ""}, "il": [["alarms", ["alarm-1", "alarm-2"]], ["piano", ["C4", "D4", "E4"]]]}})
	await get_tree().process_frame
	check(screen._preview != null and screen._preview_proto == "programmable-speaker" and screen._preview.get_parent() == screen._body
		and screen._preview.get_index() == 2 and screen._preview.get_index() < screen._body.get_child_count() - 1,
		"a programmable speaker's window has the entity preview under its network strip and status line, over its settings: child %d of %d"
			% [screen._preview.get_index() if screen._preview != null else -1, screen._body.get_child_count()])
	check(screen.find_child("SpeakerMessageIconButton", true, false) != null, "a speaker's alert message has the icon button")
	var inst := screen.find_child("Instrument", true, false) as OptionButton
	if inst != null:
		inst.item_selected.emit(1)
	check(sent_one("set_speaker").get("inst") == 1, "a speaker's instrument")
	var show := _find_checkbox(screen, "Show alert")
	if show != null:
		show.button_pressed = true
	check(sent_one("set_speaker").get("al", {}).get("show") == 1, "a speaker's alert")
	var glob := _find_button(screen, "Universe")
	if glob != null:
		glob.button_pressed = true
	check(sent_one("set_speaker").get("mode") == "global", "a speaker's playback")
	# Pump filter and turret targets go through the chooser.
	gui.call("other", {"p": 13, "pf": "", "fb": [["water", 50, 100]]})
	await get_tree().process_frame
	var fluid_slot := _find_slot_tip(screen, "Fluid filter")
	if fluid_slot != null:
		fluid_slot.clicked.emit(MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	check(ui.picker.is_open() and ui.picker._kinds == ["fluid"], "a pump's filter opens the chooser for fluids")
	check(not _texts(screen).has("Fluids"), "a pump shows no fluid box rows, as in Factorio")
	ui.picker._callback.call("fluid", "water")
	ui.picker.close()
	check(sent_one("set_pump").get("f") == "water", "a pump's fluid filter")
	gui.call("turret", {"tgt": {"l": ["small-biter"], "ign": 0}})
	await get_tree().process_frame
	var add_target := _find_slot_tip(screen, "Add a priority target")
	if add_target != null:
		add_target.clicked.emit(MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	check(ui.picker.is_open() and ui.picker._kinds == ["entity"], "a turret's targets open the chooser for entities")
	ui.picker._callback.call("entity", "medium-biter")
	ui.picker.close()
	check(sent_one("set_targets").get("l") == ["small-biter", "medium-biter"], "a priority target is added")
	var ign := _find_checkbox(screen, "Ignore unlisted targets")
	if ign != null:
		ign.button_pressed = true
	check(sent_one("set_targets").get("ign") == 1, "ignore unprioritised targets")
	# Display panel messages.
	gui.call("panel", {"p": 18, "dp": {"text": "Hi", "icon": {}, "show": 0, "chart": 0, "msgs": []}, "sig": {"r": [], "g": [], "ri": 3}})
	await get_tree().process_frame
	var add_msg := _find_button(screen, "+ Add message")
	if add_msg != null:
		add_msg.pressed.emit()
	check(sent_one("set_panel").get("msgs", []).size() == 1, "a display panel gets a message with a condition")
	var message: Control = (load("res://scripts/ui/factorio/entity_settings.gd") as GDScript).call("_message_row", screen, [{}], 0, Callable())
	check(message.find_child("DisplayPanelMessageIconButton", true, false) != null, "a display panel's message has the icon button")
	message.free()
	var chart := _find_checkbox(screen, "Show tag in chart")
	if chart != null:
		chart.button_pressed = true
	check(sent_one("set_panel").get("chart") == 1, "a display panel's Show tag in chart")
	var text_box := screen.find_child("PanelText", true, false) as TextEdit
	var panel_icon := screen.find_child("DisplayPanelIconButton", true, false) as Button
	check(panel_icon != null, "a display panel's text has the icon button")
	if panel_icon != null and text_box != null:
		text_box.text = "Ore "
		text_box.set_caret_column(4)
		panel_icon.pressed.emit()
		await get_tree().process_frame
		check(screen._editing(), "the panel's text counts as being typed while the chooser is open (a rebuild would lose it)")
		panel_icon.get_meta("put").call("item", "iron-ore")
		ui.picker.close()
		await get_tree().process_frame
		check(screen._editing(), "and after the pick, with the keyboard back in it")
		check(text_box.text == "Ore [item=iron-ore]", "the pick goes into the panel's text: %s" % text_box.text)
	if text_box != null:
		text_box.text = "Two lines"
	var confirm := screen.find_child("Confirm", true, false) as Button
	if confirm != null:
		confirm.pressed.emit()
	check(sent_one("set_panel").get("text") == "Two lines", "a display panel's text is sent with the green tick")
	check(not screen._editing(), "and the tick ends the typing")


## The wire tools: what a click sends, reach, letting go, removing a pole's cables, drawing.


func _slots_named(node: Node, prefix: String) -> Array:
	var out: Array = []
	for child in node.get_children():
		if child is Slot and str(child.name).begins_with(prefix) and str(child.name).substr(prefix.length()).is_valid_int() \
				and not child.is_queued_for_deletion():
			out.append(child)
		else:
			out.append_array(_slots_named(child, prefix))
	return out


func _child_of(parent: Node, node: Node) -> Node:
	var n := node
	while n != null and n.get_parent() != parent:
		n = n.get_parent()
	return n if n != null else node


## The HUD's pieces stay on screen and apart at common window sizes, both at Factorio's automatic UI
## scale and at 200%. The HUD is laid out in a smaller area at this test's scale instead of
## rebuilding it at each scale: the same layout, divided by the scale.


func _modded_planets(hud: Hud) -> void:
	var ui = hud.ui
	var m = ui.model
	var Files = load("res://scripts/world/mod_files.gd")
	var Graphics = load("res://scripts/world/mod_graphics.gd")
	var Panels = load("res://scripts/ui/factorio/space_panels.gd")
	var MainScript = load("res://scripts/main.gd")
	var dirs_were: Array[String] = Files.extra_dirs.duplicate()
	var mods_were: Dictionary = Files.active_mods().duplicate()
	var locations_were: Array = m.space_locations.duplicate()
	var dirs: Array[String] = [ProjectSettings.globalize_path("res://").path_join("../tools/mod_tests/fixtures").simplify_path()]
	Files.extra_dirs = dirs
	Files.set_mods({"zenith-gfx-test": "1.0.0"})
	var until := Time.get_ticks_msec() + 5000
	while not Files.is_ready() and Time.get_ticks_msec() < until:
		await get_tree().process_frame
	var icon := [["__zenith-gfx-test__/graphics/icons/gizmo.png", 64, null, null, null]]
	# (mod_graphics.gd's use() went in the code review: what it did, by hand.)
	Graphics._want = "ui-test-planets"
	Graphics._apply("ui-test-planets", {"icons": {"space-location": {"zenith-test-planet": icon, "zenith-test-edge": icon}}})
	check(Panels.planet_icon("zenith-test-planet") != null and ui.space_map._planet_texture("zenith-test-planet") != null
		and ui.stats._planet_texture("zenith-test-planet") != null and SpaceSkyScript.planet_picture("zenith-test-planet") != null
		and ui.map_view._surface_icon("zenith-test-planet") != null,
		"another mod's planet has its icon on the space map, the platform panel, the statistics, the map's surfaces and below a platform")
	var main = MainScript.new()
	main.hud = hud
	m.space_locations = []  # the solar system not here yet
	sent()
	main.space_sky.show_planet("zenith-test-planet")
	var before = main._space_material.get_shader_parameter("planet_on")
	var asked := sent_one("smap")
	m.handle({"t": "smap", "loc": [["zenith-test-planet", "planet", 0, 0, 1, 1], ["zenith-test-edge", "space-location", 0, 0, 1, 0]], "con": []})
	main.space_sky.show_planet("zenith-test-planet")
	var planet_on = main._space_material.get_shader_parameter("planet_on")
	var tex_on = main._space_material.get_shader_parameter("planet_tex_on")
	main.space_sky.show_planet("zenith-test-edge")
	var edge_on = main._space_material.get_shader_parameter("planet_on")
	check(before == 0.0 and asked.get("t") == "smap" and planet_on == 1.0 and tex_on == 1.0 and edge_on == 0.0,
		"a modded planet shows below a platform once smap says it is a planet, a space location doesn't: %s %s %s %s %s"
		% [before, asked, planet_on, tex_on, edge_on])
	main.free()
	m.space_locations = locations_were
	Graphics.clear()
	Files.extra_dirs = dirs_were
	Files.set_mods(mods_were)


## Space Age's screens (space_panels.gd, space_map.gd, planet_info.gd): the hub, a silo, a landing
## pad, a collector, quality and freshness in slots, the space map, the planet panel.


func _space(hud: Hud, player: Node) -> void:
	var ui = hud.ui
	var m = ui.model
	ui.close_all()
	player.cursor_item = ""
	sent()
	var screen: MachineScreen = hud.screen

	# --- slots: quality icons and the freshness bar, everywhere slots are drawn -------------------
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 100, "rare"], ["yumako", 10, "normal", 250], 0]}})
	ui.toggle_inventory()
	await get_tree().process_frame
	var rare := _find_slot_tip(ui.window, "Iron plate")
	check(rare != null and rare.quality == "rare" and rare.freshness < 0.0, "an inventory slot knows its stack's quality")
	var fruit := _find_slot_tip(ui.window, "Yumako")
	check(fruit != null and is_equal_approx(fruit.freshness, 0.25), "and a spoiling stack's freshness (the bar)")
	check(fruit != null and fruit.tip_lines.any(func(l): return str(l[0]) == "Freshness: 25%"), "the tooltip says how fresh it is")
	ui.close_all()

	# --- the hub: the platform, its schedule, its requests from planets --------------------------
	var hub_msg := {"t": "gui", "u": 600, "p": 0, "kind": "hub", "inv": {"chest": [["iron-plate", 40]], "trash": []},
		"slots": {"chest": [["iron-plate", 40, "uncommon"], 0], "trash": [0]}, "status": "working", "ql": ["normal", "uncommon", "rare"],
		"hub": {"i": 1, "n": "Mock Orbiter", "st": "on_the_path", "pa": 0, "sp": 120.0, "w": 1250000, "from": "nauvis", "to": "vulcanus",
			"d": 400, "len": 15000, "th": [2, 2], "fuel": [["thruster-fuel", 1600, 2000]], "prov": 0, "dest": ["nauvis", "vulcanus"],
			"sched": {"current": 1, "group": "", "records": [{"station": "vulcanus", "wait_conditions": [{"type": "all_requests_satisfied", "compare_type": "and"}]}],
				"interrupts": []},
			"sec": [{"i": 1, "g": "", "on": 1, "m": 1, "man": 1, "f": [["iron-plate", "normal", 200, -1, "nauvis", -1]]}]}}
	screen.request(600, {"t": "open", "u": 600, "p": 0, "x": 0, "y": 0})
	sent()
	screen.handle(hub_msg)
	await get_tree().process_frame
	check(screen.is_open() and _texts(screen).has("Travelling: Nauvis → Vulcanus"), "a hub's screen shows the platform's trip")
	check(_texts(screen).has("Orbital drop slots") and not _texts(screen).has("Trash slots"), "a hub's trash slots are Factorio's Orbital drop slots")
	check(_texts(screen).any(func(t): return str(t).contains("Weight 1250 t") and str(t).contains("Thrusters 2 / 2 working")),
		"its speed, weight and thrusters")
	var pause := _find_button(screen, "Pause")
	if pause != null:
		pause.pressed.emit()
	check(sent_one("set_hub").get("pa") == 1, "Pause pauses the platform")
	var go := screen.find_child("Go1", true, false) as Button
	if go != null:
		go.pressed.emit()
	var tg := sent_one("train_go")
	check(_texts(screen).has("Vulcanus") and _texts(screen).has("All requests satisfied") and _texts(screen).has("Unload")
		and _find_button(screen, "+ Add fly condition") != null, "a platform's schedule is the same list as a train's, with Unload and fly conditions")
	check(tg.get("i") == 1 and int(tg.get("u", 0)) == 600, "Go sends the platform to that stop (the hub takes the train commands)")
	var prov := _find_checkbox(screen, "Provide materials to other platforms")
	if prov != null:
		prov.button_pressed = true
	check(sent_one("set_hub").get("prov") == 1, "provide to other platforms")
	var hub_columns := screen._columns.get_children().filter(func(c): return c.has_meta("extra_column"))
	check(hub_columns.size() == 1 and screen.find_child("HubLogisticsTab", true, false) != null
		and screen.find_child("HubScheduleTab", true, false) != null,
		"the hub's window has two columns with Logistics and Schedule tabs (Bug 4)")
	var req: Node = null
	for b in _all_buttons(screen):
		if b.get("tip_title") == "Iron plate" and b.get("count") == 200:
			req = b
	check(req != null, "a request from a planet shows as a slot with its minimum")
	if req != null:
		req.clicked.emit(MOUSE_BUTTON_LEFT, false)
		await get_tree().process_frame
	var set_button := _find_button(screen, "Set")
	if set_button != null:
		set_button.pressed.emit()
	var sec := sent_one("set_section")
	var f0: Array = sec.get("f", [[]])[0] if sec.get("f") is Array else []
	check(int(sec.get("i", 0)) == 1 and f0.size() == 6 and f0[0] == "iron-plate" and int(f0[2]) == 200 and int(f0[3]) == -1
		and f0[4] == "nauvis" and int(f0[5]) == -1,
		"editing a request sends its section, import from planet and minimum delivery included")
	var add_section := _find_button(screen, "Add section")
	if add_section != null:
		add_section.pressed.emit()
	check(sent_one("set_section").get("i") == 0, "Add section")
	var moving: Dictionary = hub_msg.duplicate(true)
	moving["hub"]["d"] = 700
	screen.handle(moving)
	check(_texts(screen).any(func(t): return str(t).contains("10k / 15k km")), "the trip moves on without rebuilding the window")
	# Owner's G6: a long schedule scrolled down stays where it is when the screen is rebuilt (the
	# hub's inventory changes every second on a busy platform).
	var long_msg: Dictionary = moving.duplicate(true)
	var stops: Array = []
	for i in 16:
		stops.append({"station": "vulcanus" if i % 2 == 0 else "nauvis", "wait_conditions": [{"type": "time", "compare_type": "and", "ticks": 1800}]})
	long_msg["hub"]["sched"]["records"] = stops
	screen.handle(long_msg)
	for i in 3:
		await get_tree().process_frame
	var hub_scroll := func() -> ScrollContainer:
		var col: Node = screen._columns.get_children().filter(func(c): return c.has_meta("extra_column")).back()
		var found := col.find_children("*", "ScrollContainer", true, false)
		return found[0] if not found.is_empty() else null
	var before: ScrollContainer = hub_scroll.call()
	var room := before.get_v_scroll_bar().max_value - before.get_v_scroll_bar().page if before != null else 0.0
	if before != null:
		before.scroll_vertical = 150
	var refilled: Dictionary = long_msg.duplicate(true)
	refilled["slots"]["chest"] = [["iron-plate", 41, "uncommon"], 0]
	screen.handle(refilled)
	for i in 3:
		await get_tree().process_frame
	var after: ScrollContainer = hub_scroll.call()
	check(room > 150.0 and after != null and after != before and after.scroll_vertical == 150,
		"the hub's schedule keeps its scroll place when the screen is rebuilt (G6): %s of %s" % [after.scroll_vertical if after != null else -1, room])
	screen.close()
	sent()

	# --- a silo: parts, automatic launch, launch to a platform: --silo-window=old, then Factorio's -------
	var silo_new: bool = ProductionPanels.silo_as_factorio
	ProductionPanels.silo_as_factorio = false
	screen.request(601, {"t": "open", "u": 601, "p": 0, "x": 0, "y": 0})
	sent()
	screen.handle({"t": "gui", "u": 601, "p": 0, "kind": "silo", "inv": {"input": [], "rocket": [["space-platform-starter-pack", 1]]},
		"slots": {"input": [0, 0, 0], "rocket": [["space-platform-starter-pack", 1], 0]}, "status": "working",
		"rk": {"parts": 50, "need": 50, "st": "rocket_ready", "auto": 0, "to": [[2, "Platform 2", "waiting_for_starter_pack"]]}})
	await get_tree().process_frame
	check(_texts(screen).has("Rocket parts: 50 / 50") and _texts(screen).has("Rocket inventory"), "a silo shows its parts and the rocket's inventory")
	check(_texts(screen).has("Rocket progress") and _texts(screen).count("100%") >= 2 and _texts(screen).has("Trash unrequested"),
		"a silo: Rocket progress with its two bars, and its requests in the second column")
	var auto := _find_checkbox(screen, "Send to orbit automatically")
	if auto != null:
		auto.button_pressed = true
	check(sent_one("set_silo").get("auto") == 1, "automatic launches")
	var tr_cb := _find_checkbox(screen, "Automatic requests from space platforms")
	check(tr_cb != null and not tr_cb.button_pressed, "Automatic requests from space platforms checkbox shown")
	if tr_cb != null:
		tr_cb.button_pressed = true
	check(sent_one("set_silo").get("tr") == 1, "automatic requests from space platforms toggles set_silo.tr")
	var launch := _find_button(screen, "Launch")
	check(launch != null and not launch.disabled, "Launch, with the rocket ready")
	if launch != null:
		launch.pressed.emit()
	check(sent_one("silo_launch").get("to") == 2, "launches to the platform waiting for its starter pack")
	var build_plat := _find_button(screen, "Build new space platform")
	check(build_plat != null and not build_plat.disabled, "Build new space platform enabled when rocket ready with starter pack")
	if build_plat != null:
		build_plat.pressed.emit()
	var plat_cmd := sent_one("plat_new")
	check(int(plat_cmd.get("u", 0)) == 601, "Build new space platform sends plat_new with silo unit: %s" % [plat_cmd])
	var no_ride := _find_button(screen, "Ride")
	check(no_ride != null and no_ride.disabled, "no ride to a platform still waiting for its starter pack (#10)")
	# Space Age with none in orbit (pf 1), and a mod too old to say which silo it is: nothing to launch to, no button.
	for more: Dictionary in [{"pf": 1}, {}]:
		var rk := {"parts": 50, "need": 50, "st": "rocket_ready", "auto": 0, "sp": 0, "to": []}
		rk.merge(more)
		screen.handle({"t": "gui", "u": 601, "p": 0, "kind": "silo", "inv": {"input": [], "rocket": [["iron-plate", 100]]},
			"slots": {"input": [0, 0, 0], "rocket": [["iron-plate", 100], 0]}, "status": "working", "rk": rk})
		await get_tree().process_frame
		check(_find_button(screen, "Launch") == null and _texts(screen).has("No platform in orbit here"),
			"no platform in orbit, the rocket ready (%s): no Launch without a destination" % [more])
	# Base game (pf 0): no platform to aim at, so one plain Launch button sends silo_launch with no `to`.
	screen.handle({"t": "gui", "u": 601, "p": 0, "kind": "silo", "inv": {"input": [], "rocket": []},
		"slots": {"input": [0, 0, 0], "rocket": [0, 0]}, "status": "working",
		"rk": {"parts": 50, "need": 50, "st": "rocket_ready", "auto": 0, "sp": 0, "pf": 0, "to": []}})
	await get_tree().process_frame
	var plain := _find_button(screen, "Launch")
	check(plain != null and not plain.disabled, "no platform: a plain Launch button, enabled with the rocket ready")
	if plain != null:
		plain.pressed.emit()
	var plain_cmd := sent_one("silo_launch")
	check(int(plain_cmd.get("u", 0)) == 601 and not plain_cmd.has("to"), "plain Launch sends silo_launch without a platform: %s" % [plain_cmd])
	screen.handle({"t": "gui", "u": 601, "p": 0, "kind": "silo", "inv": {"input": [], "rocket": []},
		"slots": {"input": [0, 0, 0], "rocket": [0, 0]}, "status": "working",
		"rk": {"parts": 10, "need": 50, "st": "building_rocket", "auto": 0, "sp": 0, "pf": 0, "to": []}})
	await get_tree().process_frame
	var plain_off := _find_button(screen, "Launch")
	check(plain_off != null and plain_off.disabled, "no platform: Launch disabled while the rocket isn't ready")
	screen.handle({"t": "gui", "u": 601, "p": 0, "kind": "silo", "inv": {"input": [], "rocket": []},
		"slots": {"input": [0, 0, 0], "rocket": [0, 0]}, "status": "working",
		"rk": {"parts": 50, "need": 50, "st": "rocket_ready", "auto": 0, "sp": 0, "to": [[3, "Orbiter", "waiting_at_station"]]}})
	await get_tree().process_frame
	var no_build := _find_button(screen, "Build new space platform")
	check(no_build != null and no_build.disabled, "Build new space platform disabled without a starter pack in rocket")
	var ride_button := _find_button(screen, "Ride")
	check(ride_button != null and not ride_button.disabled, "Ride, with the rocket ready and a platform with a hub in orbit (#10)")
	if ride_button != null:
		ride_button.pressed.emit()
	var rode := sent()
	check(rode.any(func(m): return m.get("t") == "ride" and m.get("u") == 601 and m.get("to") == 3) and screen.unit == 0,
		"Ride sends ride to the platform and closes the silo's screen: %s" % [rode])
	screen.close()
	sent()
	ProductionPanels.silo_as_factorio = true
	await _silo_as_factorio(screen)
	ProductionPanels.silo_as_factorio = silo_new

	# --- a landing pad, a collector, a crafter's recipe quality and effects ---------------------------
	screen.request(602, {"t": "open", "u": 602, "p": 0, "x": 0, "y": 0})
	sent()
	screen.handle({"t": "gui", "u": 602, "p": 0, "kind": "pad", "inv": {"chest": [], "trash": []}, "slots": {"chest": [0], "trash": [0]},
		"pad": {"sec": [], "cb": {"read": 1, "req": 0, "empty": 0}}})
	await get_tree().process_frame
	var set_req := _find_checkbox(screen, "Set requests")
	if set_req != null:
		set_req.button_pressed = true
	check(sent_one("set_pad").get("req") == 1, "a landing pad's circuit settings")
	screen.close()
	sent()
	# With gui.cc the settings are only in the docked circuit connection window.
	screen.request(602, {"t": "open", "u": 602, "p": 0, "x": 0, "y": 0})
	sent()
	screen.handle({"t": "gui", "u": 602, "p": 0, "kind": "pad", "inv": {"chest": [], "trash": []}, "slots": {"chest": [0], "trash": [0]},
		"pad": {"sec": [], "cb": {"read": 1, "req": 0, "empty": 0}},
		"cc": {"o": "cargo_landing_pad", "w": 1, "nets": {"r": 1, "g": 0}, "f": {"read_contents": true, "set_requests": false}}})
	await get_tree().process_frame
	var copies: Array = (screen.find_children("*", "CheckBox", true, false) + screen.circuit_dock.find_children("*", "CheckBox", true, false)).filter(
		func(c: Node) -> bool: return (c as CheckBox).text == "Set requests" and not c.is_queued_for_deletion())
	check(copies.size() == 1, "the pad's circuit settings show once: %d" % copies.size())
	screen.close()
	sent()
	screen.request(603, {"t": "open", "u": 603, "p": 0, "x": 0, "y": 0})
	sent()
	screen.handle({"t": "gui", "u": 603, "p": 0, "kind": "collector", "inv": {"output": []}, "slots": {"output": [0]},
		"col": {"n": 3, "f": ["", "", ""]}})
	await get_tree().process_frame
	var chunk_filter := _find_slot_tip(screen, "No filter")
	if chunk_filter != null:
		chunk_filter.clicked.emit(MOUSE_BUTTON_LEFT, false)
	var sc := sent_one("set_collector")
	check(str(sc.get("f", [""])[0]).ends_with("-asteroid-chunk"), "a collector's filter slot picks an asteroid chunk")
	screen.close()
	sent()
	screen.request(604, {"t": "open", "u": 604, "p": 0, "x": 0, "y": 0})
	sent()
	screen.handle({"t": "gui", "u": 604, "p": 0, "kind": "crafter", "inv": {}, "recipe": "iron-gear-wheel", "rq": "rare",
		"ql": ["normal", "uncommon", "rare"], "eff": {"q": 25, "sp": -50}, "rl": ["iron-gear-wheel", "transport-belt"]})
	await get_tree().process_frame
	check(_texts(screen).has("Quality +2.5%") and _texts(screen).has("Speed -5.0%"), "module effects, quality among them")
	screen._picking = true
	screen._rebuild_now()
	await get_tree().process_frame
	var uncommon: Button = null
	for b in _all_buttons(screen):
		if b.tooltip_text == "Uncommon":
			uncommon = b
	if uncommon != null:
		uncommon.pressed.emit()
	var belt_recipe := _find_slot_tip(screen, "Transport belt (Recipe)")
	if belt_recipe != null:
		belt_recipe.clicked.emit(MOUSE_BUTTON_LEFT, false)
	var sr := sent_one("set_recipe")
	check(sr.get("recipe") == "transport-belt" and sr.get("q") == "uncommon", "the recipe picker sets the recipe's quality")
	screen.close()
	sent()

	# --- the space map, the planet panel, "can't build here", chunks and belt quality --------------
	m.handle({"t": "smap", "loc": [["nauvis", "planet", 0, -5000, 1, 1], ["vulcanus", "planet", 9000, 4000, 1, 0],
		["aquilo", "planet", 2000, 20000, 0, 0]], "con": [["nauvis", "vulcanus", 15000, 120], ["vulcanus", "aquilo", 30000, 900]]})
	check(m.space_locations.size() == 3 and m.space_connections[1]["danger"] == 0.9 and m.space_locations[0]["position"] == Vector2(0, -5),
		"smap message")
	ui.open_space_map(true)
	check(ui.space_map.is_open() and sent_one("smap").get("t") == "smap", "the space map opens and asks for the solar system")
	m.map_surfaces = [{"si": 1, "name": "nauvis", "planet": "nauvis", "platform": "", "pf": 0},
		{"si": 3, "name": "vulcanus", "planet": "vulcanus", "platform": "", "pf": 0}]
	await get_tree().process_frame
	await get_tree().process_frame
	check(ui.remote_frame.visible and ui.remote_frame.mode == "space" and ui.space_map.size.x > 0.0 and not ui.minimap.visible
		and ui.map_view.surfaces_panel.visible and (ui.map_view.surfaces_panel.find_child("SpaceMap", true, false) as Button).theme_type_variation == "FListItemSelected",
		"the space map is full screen in the Remote view frame, its row chosen in the Surfaces panel, the minimap hidden")
	# Owner's B6: hovering a route between planets highlights it and tells its distance and danger.
	var map_scale_was: float = ui.space_map.view_scale
	ui.space_map.view_center = Vector2(4.5, -0.5)
	ui.space_map.view_scale = 40.0  # the test's window is tiny: zoom in so the planets don't cover the route
	var route_ends: Array = ui.space_map._route_ends(0)
	var on_route: Vector2 = (route_ends[0] + route_ends[1]) * 0.5
	var hovered: Dictionary = ui.space_map.pick(on_route)
	var route_tip: String = ui.space_map._get_tooltip(on_route)
	check(hovered.get("route") == 0 and route_tip.contains("15 000 km") and route_tip.contains("Asteroids: Low") and route_tip.contains("—"),
		"a route on the space map: hover shows both ends, the distance and the asteroid danger: %s" % [route_tip])
	ui.space_map.view_scale = map_scale_was
	check(ui.space_map.km(1234567) == "1 234 567" and ui.space_map.danger_text(0.9) == "High", "distances written in full, danger in words")
	# A platform: parked at Nauvis, then selected on the map (its panel), then looked at.
	var pf_script := GDScript.new()
	pf_script.source_code = "extends Control\nvar platforms := {}\nvar on := 0\n"
	pf_script.reload()
	var pf_stub: Control = pf_script.new()
	pf_stub.platforms = {5: {"i": 5, "n": "Orbiter", "st": "waiting_at_station", "pa": 0, "hub": 9, "sp": 0.0, "w": 86600, "loc": "nauvis"}}
	add_child(pf_stub)
	var old_panel = ui.platform_panel
	ui.platform_panel = pf_stub
	m.map_surfaces = [{"si": 1, "name": "nauvis", "planet": "nauvis", "platform": "", "pf": 0},
		{"si": 3, "name": "vulcanus", "planet": "vulcanus", "platform": "", "pf": 0},
		{"si": 4, "name": "platform-5", "planet": "", "platform": "Orbiter", "pf": 5}, {"si": 6, "name": "f3d-lab", "planet": "", "platform": "", "pf": 0}]
	m.map_surfaces_changed.emit()
	await get_tree().process_frame
	await get_tree().process_frame
	var spots: Array = ui.space_map._platform_spots()
	check(spots.size() == 1 and _texts(ui.map_view.surfaces_panel).has("Other") and _texts(ui.map_view.surfaces_panel).has("f3d-lab")
		and ui.map_view.surfaces_panel.find_child("Surface4", true, false).find_child("At", true, false) != null,
		"the platform is drawn by its planet; the Surfaces panel has Other and the platform row its planet: %s" % [_texts(ui.map_view.surfaces_panel)])
	if not spots.is_empty():
		ui.space_map.click(spots[0][0])
	await get_tree().process_frame
	await get_tree().process_frame
	check(ui.space_map.selected == 5 and ui.remote_frame.info_panel.visible and _texts(ui.remote_frame.info_panel).has("Stopped at Nauvis")
		and _texts(ui.remote_frame.info_panel).has(" 86.6 tons"),
		"a click selects a platform: Factorio's panel under the tag icons (where, speed, mass): %s" % [_texts(ui.remote_frame.info_panel)])
	var pf_rig_script := GDScript.new()
	pf_rig_script.source_code = "extends Node3D\nvar target: Node3D = null\nvar in_remote := false\n"
	pf_rig_script.reload()
	var pf_rp_script := GDScript.new()
	pf_rp_script.source_code = "extends Node\nvar rig: Node3D = null\nvar avatar: Node3D = null\nvar cursor_item := \"\"\nvar cursor_tool := \"\"\n"
	pf_rp_script.reload()
	var pf_real_player = ui.player
	var pf_real_anchor = ui._remote_anchor
	var pf_player: Node = pf_rp_script.new()
	var pf_holder := Node3D.new()
	add_child(pf_holder)
	pf_player.rig = pf_rig_script.new()
	pf_player.avatar = Node3D.new()
	pf_holder.add_child(pf_player.rig)
	pf_holder.add_child(pf_player.avatar)
	add_child(pf_player)
	ui.player = pf_player
	if not spots.is_empty():
		ui.space_map.click(spots[0][0])
	check(not ui.space_map.is_open() and ui.remote and not ui.map_view.is_open() and m.map_si == 4,
		"a second click opens the platform in 3D remote view automatically (Bug 1)")
	check(int(ui._surface_cover._cmd.get("si", -1)) == 4, "the view asked for is sent again until the platform arrives")
	ui._toggle_map_view_mode()
	check(ui.map_view.is_open() and m.map_si == 4, "toggling view mode switches platform to 2D map")
	check(int(ui._surface_cover._cmd.get("si", -1)) != 4, "leaving before the platform arrives drops the view asked for")
	ui.player = pf_real_player
	ui._remote_anchor = pf_real_anchor if is_instance_valid(pf_real_anchor) else null
	pf_player.queue_free()
	pf_holder.queue_free()
	await get_tree().process_frame
	await get_tree().process_frame
	check(ui.remote_frame.info_panel.visible, "the map of a platform shows its panel too")
	# G1, as Factorio 2.1.23 draws it (capture.py --only platform_panel): travelling, the strip holds the
	# planet it left, the bar of the way done with the distance come at its end, and the next planet;
	# under it the speed and mass. The panel sits under the map view settings.
	pf_stub.platforms[5] = {"i": 5, "n": "Orbiter", "st": "on_the_path", "pa": 0, "hub": 9, "sp": 150.0, "w": 86600,
		"from": "nauvis", "to": "vulcanus", "d": 250, "len": 15000}
	await get_tree().process_frame
	await get_tree().process_frame
	var info_p: Control = ui.remote_frame.info_panel
	var jtexts := "|".join(PackedStringArray(_texts(info_p)))
	var jbar := info_p.find_child("JourneyBar", true, false) as ProgressBar
	var jfrom := info_p.find_child("JourneyFrom", true, false) as Button
	var jto := info_p.find_child("JourneyTo", true, false) as Button
	# The planets' icons come from a Factorio install (none in CI).
	var icons_ok := SoundBank.data_dir() == "" or (jfrom != null and jfrom.icon != null)
	check(jbar != null and jbar.value == 250 and jfrom != null and jfrom.tooltip_text == "Nauvis" and icons_ok
		and jto != null and jto.tooltip_text == "Vulcanus" and jtexts.contains("3 750 km") and jtexts.contains(" 150.00 km/s")
		and jtexts.contains(" 86.6 tons") and not jtexts.contains("Stopped at"),
		"the map of a travelling platform shows Factorio's strip: planet left, bar with the distance come, next planet (G1): %s" % jtexts)
	var settings_r: Rect2 = ui.map_view.panel.get_global_rect()
	check(ui.map_view.panel.is_visible_in_tree() and info_p.get_global_rect().position.y >= settings_r.end.y - 0.5,
		"the platform's panel sits under the map view settings, as Factorio's: %s under %s" % [info_p.get_global_rect(), settings_r])
	# Stopped (paused, waiting at its stop, or done and waiting for cargo before it leaves) Factorio says
	# "Stopped at Nauvis" with the planet's icon; ours adds where it goes next (H7), with that planet's icon.
	pf_stub.platforms[5] = {"i": 5, "n": "Orbiter", "st": "waiting_for_departure", "pa": 0, "hub": 9, "sp": 0.0, "w": 60000,
		"loc": "nauvis", "nx": "vulcanus"}
	await get_tree().process_frame
	await get_tree().process_frame
	var wtexts := "|".join(PackedStringArray(_texts(info_p)))
	var next_row := info_p.find_child("NextStop", true, false)
	check(wtexts.contains("Stopped at Nauvis") and wtexts.contains(" 60 tons") and wtexts.contains(" 0.00 km/s") and next_row != null
		and _texts(next_row).has("Next stop:") and _texts(next_row).has(" Vulcanus") and info_p.find_child("JourneyBar", true, false) == null,
		"waiting for its cargo before leaving: Factorio's Stopped at Nauvis, and the next stop with its icon (H7): %s" % wtexts)
	pf_stub.platforms[5] = {"i": 5, "n": "Orbiter", "st": "paused", "pa": 1, "hub": 9, "sp": 0.0, "w": 1000, "loc": "nauvis"}
	await get_tree().process_frame
	await get_tree().process_frame
	wtexts = "|".join(PackedStringArray(_texts(info_p)))
	check(wtexts.contains("Stopped at Nauvis") and wtexts.contains(" 1 ton") and info_p.find_child("NextStop", true, false) == null,
		"paused, Factorio still says Stopped at (no Paused at), one ton: %s" % wtexts)
	# H3: zoomed into the platform's world from Nauvis (the remote view of another surface), its panel
	# shows under the minimap (the HUD's platform panel, watching that platform), the frame's goes.
	pf_stub.platforms[5] = {"i": 5, "n": "Orbiter", "st": "on_the_path", "pa": 0, "hub": 9, "sp": 150.0, "w": 86600,
		"from": "nauvis", "to": "vulcanus", "d": 250, "len": 15000}
	var hud_pp := PlatformPanel.new()
	hud.add_child(hud_pp)
	hud_pp.handle({"on": 0, "here": "nauvis", "dest": ["nauvis", "vulcanus"], "l": [pf_stub.platforms[5]]})
	ui.platform_panel = hud_pp
	ui.open_map(false)
	ui.remote = true
	ui.viewing_si = 4
	await get_tree().process_frame
	await get_tree().process_frame
	var corner: Rect2 = ui.side_menu.get_global_rect()
	var hud_r := hud_pp.get_global_rect()
	# under the minimap, or beside it on a window too short for that (F2)
	var placed := absf(hud_r.position.y - corner.end.y) < 1.0 or (absf(hud_r.position.y - corner.position.y) < 1.0 and hud_r.end.x <= corner.position.x)
	check(hud_pp.visible and hud_pp.find_child("JourneyBar", true, false) != null and not ui.remote_frame.info_panel.is_visible_in_tree()
		and placed and absf(hud_r.size.x - corner.size.x) < 1.0
		and not (hud_pp.find_child("DropRow", true, false) as Control).visible,
		"the remote view of a platform shows its panel under the minimap, as wide as the column (H3): %s under %s" % [hud_r, corner])
	ui.viewing_si = 0
	ui.remote = false
	await get_tree().process_frame
	check(not hud_pp.visible, "back to the character on Nauvis, the panel goes")
	# On board: Factorio's "Drop to a planet" with the character's icon, and the red cross that cancels.
	var aboard := {"i": 5, "n": "Orbiter", "st": "on_the_path", "pa": 0, "hub": 9, "sp": 150.0, "w": 86600,
		"from": "nauvis", "to": "vulcanus", "d": 250, "len": 15000}
	hud_pp.handle({"on": 5, "dest": ["nauvis", "solar-system-edge", "vulcanus"], "l": [aboard]})
	await get_tree().process_frame
	var drop_b := hud_pp.find_child("Drop", true, false) as Button
	var cancel_b := hud_pp.find_child("CancelDrop", true, false) as Button
	check(hud_pp.visible and drop_b != null and drop_b.is_visible_in_tree() and drop_b.text == "Drop to a planet" and cancel_b.disabled,
		"on board the panel has Factorio's Drop to a planet, the cross unlit")
	sent()
	drop_b.pressed.emit()
	var choices := hud_pp.find_child("DropChoices", true, false) as Control
	check(choices.visible and choices.find_child("DropTo_vulcanus", true, false) != null
		and choices.find_child("DropTo_solar-system-edge", true, false) == null, "it lists the planets to drop to: %s" % [_texts(choices)])
	(choices.find_child("DropTo_vulcanus", true, false) as Button).pressed.emit()
	check(not choices.visible and drop_b.text == "Dropping to Vulcanus" and not cancel_b.disabled and sent_one("land").is_empty(),
		"travelling, a drop to Vulcanus waits for the platform to get there (Dropping to Vulcanus)")
	aboard = {"i": 5, "n": "Orbiter", "st": "waiting_at_station", "pa": 0, "hub": 9, "sp": 0.0, "w": 86600, "loc": "vulcanus"}
	hud_pp.handle({"on": 5, "dest": ["nauvis", "vulcanus"], "l": [aboard]})
	check(sent_one("land").get("t") == "land" and hud_pp.dropping_to == "" and drop_b.text == "Drop to a planet",
		"stopped at Vulcanus, it drops (land)")
	drop_b.pressed.emit()
	(hud_pp.find_child("DropTo_nauvis", true, false) as Button).pressed.emit()
	cancel_b.pressed.emit()
	check(hud_pp.dropping_to == "" and cancel_b.disabled and sent_one("land").is_empty(), "the red cross cancels a planned drop")
	ui.platform_panel = pf_stub
	hud_pp.queue_free()
	ui.open_map(false)
	ui.open_space_map(true)
	var planet_at: Vector2 = ui.space_map.to_screen(m.space_locations[1]["position"])
	ui.space_map.click(planet_at)
	check(not ui.space_map.is_open() and ui.map_view.is_open() and m.map_si == 3, "clicking a planet shows it in remote view (the map's surface switcher)")
	ui.platform_panel = old_panel
	pf_stub.queue_free()
	ui.open_map(false)
	sent()
	m.handle({"t": "planet", "name": "space", "props": {"gravity": 0, "pressure": 0, "solar-power": 300}, "day": 25000, "always": 1,
		"heat": [], "nb": [[42, "gravity", 0.1, 1000000000]]})
	check(m.cant_build_reason(42) == "Can't build here: gravity is 0 m/s², it needs at least 0.1 m/s²" and m.cant_build_reason(7) == "",
		"planet.nb: why something can't be built here")
	ui.toggle_inventory()
	await get_tree().process_frame
	check(_texts(ui.window).has("Space") and _texts(ui.window).has("Gravity") and _texts(ui.window).has("300 %"),
		"the character screen shows the planet's properties")
	ui.close_all()
	m.handle({"t": "ach", "l": [["metallic-asteroid-chunk", 2560, -512, 0, 768]]})
	check(m.asteroid_chunks.size() == 1 and m.asteroid_chunks[0]["velocity"] == Vector2(0, 3), "ach message")
	m.handle({"t": "bq", "l": [[77, "rare"]]})
	check(m.belt_quality.get(77) == "rare", "bq message")
	m.handle({"t": "ach", "l": []})
	m.handle({"t": "bq", "l": []})
	var MainScript = load("res://scripts/main.gd")
	var sky_main = MainScript.new()
	var sky_pp := PlatformPanel.new()
	sky_main.hud = hud
	sky_main.platform_panel = sky_pp
	sky_main._env = Environment.new()
	sky_main._planet_sky_res = Sky.new()
	var plat_recs := [{"i": 1, "loc": "nauvis"}, {"i": 2, "loc": "vulcanus"}]
	sky_pp.handle({"on": 0, "here": "nauvis", "dest": ["nauvis", "vulcanus", "gleba"], "l": plat_recs})
	sky_main._space_platform = 1
	sky_main._set_space(true)
	sky_pp.handle({"on": 0, "here": "nauvis", "dest": ["nauvis", "vulcanus", "gleba"], "l": plat_recs})
	sky_main.space_sky.show_for(sky_main._sky_platform())
	var remote_planet_on = sky_main._space_material.get_shader_parameter("planet_on")
	check(remote_planet_on == 1.0 and sky_main._sky_planet == "nauvis" and sky_pp.on == 0,
		"remote viewing a platform from a planet keeps its planet in space even after plat arrives: on=%s sky=%s pp=%d"
		% [remote_planet_on, sky_main._sky_planet, sky_pp.on])
	sky_pp.handle({"on": 1, "dest": ["nauvis", "vulcanus", "gleba"], "l": plat_recs})
	sky_pp.plan_drop("gleba")
	sky_main._space_platform = 2
	sky_main._set_space(true)
	sky_pp.handle({"on": 1, "dest": ["nauvis", "vulcanus", "gleba"], "l": plat_recs})
	sky_main.space_sky.show_for(sky_main._sky_platform())
	var other_planet_on = sky_main._space_material.get_shader_parameter("planet_on")
	check(other_planet_on == 1.0 and sky_main._sky_planet == "vulcanus" and sky_pp.on == 1 and sky_pp.dropping_to == "gleba",
		"remote viewing another platform while boarded shows the viewed platform's planet and preserves board state: on=%s sky=%s pp=%d drop=%s"
		% [other_planet_on, sky_main._sky_planet, sky_pp.on, sky_pp.dropping_to])
	sky_pp.free()
	sky_main.free()
	for loc in ["nauvis", "vulcanus"]:
		if SpaceSkyScript._tasks.has(loc):
			JobPool.task_finish(int(SpaceSkyScript._tasks[loc]), "world")
			SpaceSkyScript._tasks.erase(loc)
		SpaceSkyScript._lock.lock()
		SpaceSkyScript._images.erase(loc)
		SpaceSkyScript._lock.unlock()
		SpaceSkyScript._maps.erase(loc)
	var space_fog := RemoteFog.new()
	add_child(space_fog)
	space_fog.handle({"t": "cov", "si": 1, "l": [0, 0, 1], "x": 0, "y": 0, "cr": 32})
	space_fog.update(true, Vector2.ZERO)
	var was_hiding: bool = space_fog.hiding()
	space_fog.reset()
	var space_fog_quad := space_fog.get_node("RemoteFog") as MeshInstance3D
	check(was_hiding and not space_fog.hiding() and not space_fog_quad.visible,
		"switching surfaces resets remote_fog so stale planet fog never hides space")
	space_fog.free()
	sent()


## The decider conditions the real game was asked (tools/live/circuit_diff.py, section circdiff, on the combinator's real inputs):
## the green behind a condition (`condition_holds`, worked out from `gui.sig`) is what the game's combinator did.
func _decider_live_cases() -> void:
	var f := FileAccess.open("res://tests/fixtures/decider_live_cases.json", FileAccess.READ)
	check(f != null, "the recorded decider cases fixture opens")
	if f == null:
		return
	var data = JSON.parse_string(f.get_as_text())
	var cases: Array = data["cases"] if data is Dictionary else []
	check(not cases.is_empty(), "the recorded decider cases load")
	var wrong: Array = []
	for r in cases:
		var cfg: Dictionary = data["configs"][int(r["i"])]
		if CircuitPanel.condition_holds(r["c"], cfg["sig"]) != bool(r["g"]):
			wrong.append("%s | red %s green %s | game %s" % [JSON.stringify(r["c"]), JSON.stringify(cfg["red"]), JSON.stringify(cfg["green"]), r["g"]])
	check(wrong.is_empty(), "the green behind a decider condition is what the game's combinator did (%d of %d differ): %s" % [wrong.size(), cases.size(), wrong.slice(0, 6)])


const ItemPicker := preload("res://scripts/ui/factorio/item_picker.gd")
const SignalKit := preload("res://scripts/ui/factorio/signal_kit.gd")
const SIGNAL_GROUPS := [["intermediate-products", "c"], ["signals", "y"], ["other", "z"]]
## `sigx` rows: [type, name, group, subgroup, order].
const SIGNAL_ROWS := [["item", "iron-plate", "intermediate-products", "raw-material", "a"], ["fluid", "water", "intermediate-products", "fluid", "a"],
	["recipe", "uranium-processing", "intermediate-products", "uranium", "a"], ["virtual", "signal-everything", "signals", "special", "a"],
	["virtual", "signal-each", "signals", "special", "b"], ["virtual", "signal-A", "signals", "letter", "a"], ["virtual", "my-mod-signal", "signals", "letter", "b"],
	["virtual", "signal-item-parameter", "other", "parameters", "z"], ["quality", "rare", "other", "qualities", "c"]]
const UndoConfirm := preload("res://scripts/ui/factorio/undo_confirm.gd")
const PlannerWindow := preload("res://scripts/ui/factorio/planner_window.gd")
const EntityPanels := preload("res://scripts/ui/factorio/entity_panels.gd")


## The signal chooser lists the game's whole virtual-signal set in its order (base game: 149 in the Signals tab; tools/live circdiff
## compares the list with `prototypes.virtual_signal`), each subgroup starting a row, and leaves the hidden items out.
## S1 and S2: the force's interrupts in Factorio's "Add interrupt" dialog, renaming one, and the
## wildcard signals in an interrupt's choosers and its typed target stop (and nowhere else).
func _interrupts(screen: MachineScreen, ui, player: Node) -> void:
	player.cursor_item = ""
	get_viewport().gui_release_focus()
	var refuel := {"name": "Refuel", "conditions": [{"type": "item_count", "compare_type": "and",
		"condition": {"first_signal": {"type": "item", "name": "copper-plate"}, "comparator": ">", "constant": 0}}],
		"targets": [{"station": "Copper", "wait_conditions": []}], "inside_interrupt": false}
	var train_msg := func(ints: Array, names: Array) -> Dictionary:
		return {"t": "gui", "u": 900, "p": 14, "kind": "train", "inv": {}, "tr": {"id": 1, "state": "on_the_path", "manual": 0,
			"station": "", "dest": "Iron", "speed": 0, "stops": ["Copper", "Iron"], "ints": names, "sched": {"current": 1, "group": "",
			"records": [{"station": "Iron", "wait_conditions": [{"type": "item_count", "compare_type": "and",
				"condition": {"first_signal": {"type": "item", "name": "iron-plate"}, "comparator": ">", "constant": 100}}]}],
			"interrupts": ints}}}
	ScheduleEditor.open_interrupts.clear()
	screen.handle(train_msg.call([refuel], ["Depot", "Refuel"]))
	await get_tree().process_frame
	sent()
	(screen.find_child("AddInterrupt", true, false) as Button).pressed.emit()
	var dialog := screen.get_node_or_null("InterruptDialog")
	var rows: Node = dialog.find_child("Interrupts", true, false) if dialog != null else null
	var picks: Array = rows.get_children() if rows != null else []
	var listed := picks.map(func(b: Node) -> String: return str(b.get_meta("interrupt", "")))
	var greyed := picks.filter(func(b: Node) -> bool: return b is Button and (b as Button).disabled)
	check(listed == ["Depot", "Refuel"] and greyed.size() == 1 and str(greyed[0].get_meta("interrupt")) == "Refuel"
		and (greyed[0] as Button).tooltip_text == "This interrupt is already present in the schedule.",
		"S2: + Add interrupt lists the force's interrupts, the schedule's own greyed: %s" % [listed])
	var field := dialog.find_child("InterruptNameField", true, false) as LineEdit if dialog != null else null
	var problem := dialog.find_child("InterruptProblem", true, false) as Label if dialog != null else null
	var words: Array = []
	if field != null:
		for typed in ["Refuel", "", "x".repeat(201)]:
			field.text_submitted.emit(typed)
			words.append(problem.text if problem.visible else "")
	check(nothing_sent() and words == ["This interrupt is already present in the schedule.", "Interrupt name cannot be empty.",
		"Interrupt name is too long."], "one already in the schedule, an empty and a too long name are refused in Factorio's words: %s" % [words])
	if field != null:
		field.text = "dep"
		field.text_changed.emit("dep")
	picks = rows.get_children().filter(func(b: Node) -> bool: return not b.is_queued_for_deletion()) if rows != null else []
	check(picks.size() == 1 and str(picks[0].get_meta("interrupt", "")) == "Depot", "typing filters the list")
	if picks.size() == 1:
		(picks[0] as Button).pressed.emit()
	var ints: Array = sent_one("set_interrupts").get("interrupts", [])
	check(ints.size() == 2 and ints[1] == {"name": "Depot", "conditions": [], "targets": [], "inside_interrupt": false}
		and screen.get_node_or_null("InterruptDialog") == null,
		"a click adds the force's interrupt by its name (the bridge brings its conditions and targets) and closes the dialog: %s" % [ints])
	screen.handle(train_msg.call([], []))
	await get_tree().process_frame
	(screen.find_child("AddInterrupt", true, false) as Button).pressed.emit()
	dialog = screen.get_node_or_null("InterruptDialog")
	check(dialog != null and _texts(dialog).has("No interrupts found."), "with none it says No interrupts found.")
	field = dialog.find_child("InterruptNameField", true, false) as LineEdit if dialog != null else null
	if field != null:
		field.text_submitted.emit("Mine")
	check(sent_one("set_interrupts").get("interrupts", []) == [{"name": "Mine", "conditions": [], "targets": [], "inside_interrupt": false}],
		"a new name makes a new interrupt")
	# Renaming: the pencil after the name, refused for a name the force uses.
	screen.handle(train_msg.call([refuel], ["Depot", "Refuel"]))
	await get_tree().process_frame
	sent()
	var pencil := screen.find_child("RenameInterrupt1", true, false) as Button
	if pencil != null:
		pencil.pressed.emit()
	var rename := screen.find_child("InterruptRename1", true, false) as LineEdit
	check(rename != null and rename.visible and rename.text == "Refuel", "the pencil opens the interrupt's name to edit")
	if rename != null:
		rename.text_submitted.emit("Depot")
	check(nothing_sent() and rename != null and rename.tooltip_text == "Interrupt names must be unique.",
		"a rename to a name the force uses is refused: Interrupt names must be unique.")
	if rename != null:
		rename.text_submitted.emit("Refuel 2")
	var rn := sent_one("rename_interrupt")
	check(rn.get("u") == 900 and rn.get("old") == "Refuel" and rn.get("new") == "Refuel 2", "rename_interrupt renames it for every train: %s" % [rn])
	# S1: the wildcards in an interrupt's choosers, not in the schedule's own.
	ScheduleEditor.open_interrupts.clear()
	ScheduleEditor.open_interrupts["Refuel"] = true
	get_viewport().gui_release_focus()
	screen.handle(train_msg.call([refuel], ["Refuel"]))
	await get_tree().process_frame
	sent()
	var kinds_of := func(item: String) -> Array:
		var slot := _slot_with(screen, item)
		if slot == null:
			return []
		slot.clicked.emit(MOUSE_BUTTON_LEFT, false)
		return ui.picker._kinds.duplicate() if ui.picker.is_open() else []
	var record_kinds: Array = kinds_of.call("iron-plate")
	ui.picker.close()
	var interrupt_kinds: Array = kinds_of.call("copper-plate")
	check(record_kinds == ["item"] and interrupt_kinds == ["item", "parameter:item"] and ui.picker._title.text == "Select an item",
		"S1: an interrupt's cargo condition offers the Item parameter, the schedule's own doesn't: %s %s" % [record_kinds, interrupt_kinds])
	ui.picker._search.text = "parameter"
	ui.picker._search.text_changed.emit("parameter")
	var wild := _slot_with(ui.picker, "signal-item-parameter")
	check(wild != null and _slot_with(ui.picker, "signal-fuel-parameter") == null and wild.tip_title == "Item parameter",
		"the chooser shows it as Factorio names it")
	if wild != null:
		wild.clicked.emit(MOUSE_BUTTON_LEFT, false)
	ints = sent_one("set_interrupts").get("interrupts", [])
	var first: Variant = ints[0]["conditions"][0]["condition"].get("first_signal") if ints.size() == 1 else null
	check(first == {"type": "virtual", "name": "signal-item-parameter"}, "picking it sends the wildcard as the game stores it: %s" % [first])
	check(ScheduleEditor.signal_kinds("fluid_count", {"wildcards": true}) == ["fluid", "parameter:fluid"]
		and ScheduleEditor.signal_kinds("fuel_item_count_any", {"wildcards": true}) == ["item", "parameter:fuel"]
		and ScheduleEditor.signal_kinds("circuit", {"wildcards": true}) == SignalKit.kinds("train") + ["parameters"]
		and ScheduleEditor.signal_kinds("circuit", {}) == SignalKit.kinds("train"), "fluid, fuel and circuit conditions take theirs")
	# A target stop typed with a wildcard's icon, as Factorio's station dialog takes a name.
	var tfield := screen.find_child("InterruptStationName", true, false) as LineEdit
	var icon := screen.find_child("InterruptStationIcon", true, false) as Button
	if icon != null:
		icon.pressed.emit()
	check(ui.picker.is_open() and ui.picker._kinds.has("parameters") and ui.picker._kinds.has("item"), "the icon button opens the chooser with the wildcards")
	ui.picker.close()
	if tfield != null and icon != null:
		icon.get_meta("put").call("virtual", "signal-item-parameter")
		tfield.insert_text_at_caret(" Unload")
		tfield.text_submitted.emit(tfield.text)
	ints = sent_one("set_interrupts").get("interrupts", [])
	var targets: Array = ints[0].get("targets", []) if ints.size() == 1 else []
	check(targets.size() == 2 and targets[1].get("station") == "[virtual-signal=signal-item-parameter] Unload"
		and targets[1].get("wait_conditions", [{}])[0].get("type") == "time", "a typed target stop with the wildcard's icon: %s" % [targets])
	var ikind := ScheduleEditor.interrupt_kind(ScheduleEditor.train_kind(["Iron"]), {"targets": [{"station": "[virtual-signal=signal-item-parameter] Unload"}]})
	var platform := ScheduleEditor.interrupt_kind({"unload": true, "stops": ["nauvis"]}, {})
	check(ikind.get("wildcards") == true and ikind["stops"] == ["Iron", "[virtual-signal=signal-item-parameter] Unload"]
		and not platform.has("wildcards"), "its station conditions can name the wildcard stops; a platform's interrupts take no wildcards")
	# The switches: --interrupt-params=off and --interrupt-list=off.
	ScheduleEditor.wildcards = false
	var off_kinds := ScheduleEditor.signal_kinds("item_count", ScheduleEditor.interrupt_kind(ScheduleEditor.train_kind([]), {}))
	ScheduleEditor.wildcards = true
	ScheduleEditor.shared_list = false
	screen._rebuild_now()
	await get_tree().process_frame
	var old_ok := screen.find_child("RenameInterrupt1", true, false) == null
	(screen.find_child("AddInterrupt", true, false) as Button).pressed.emit()
	ScheduleEditor.shared_list = true
	var inline: LineEdit = null
	for e in screen.find_children("*", "LineEdit", true, false):
		if (e as LineEdit).placeholder_text == "Name" and (e as LineEdit).visible:
			inline = e
	get_viewport().gui_release_focus()
	check(off_kinds == ["item"] and old_ok and inline != null and screen.get_node_or_null("InterruptDialog") == null,
		"--interrupt-params=off offers no wildcards; --interrupt-list=off asks for a new name in the list, no dialog, no rename")
	ScheduleEditor.open_interrupts.clear()
	screen._rebuild_now()
	await get_tree().process_frame
	sent()


## The first Slot showing `item` under a node.
func _slot_with(node: Node, item: String) -> Slot:
	for child in node.get_children():
		if child is Slot and (child as Slot).item == item and not child.is_queued_for_deletion():
			return child
		var found := _slot_with(child, item)
		if found != null:
			return found
	return null


func _picker_signals() -> void:
	var names: Array = []
	for group in ItemPicker.VIRTUAL_GROUPS:
		names.append_array(group)
	var seen := {}
	for n in names:
		seen[n] = true
	check(names.size() == 149 and seen.size() == 149, "the chooser lists the base game's 149 virtual signals once each: %d" % names.size())
	check(names.slice(0, 3) == ["signal-everything", "signal-each", "signal-anything"] and names.has("signal-info") and names.has("signal-heart")
		and names.has("up-arrow") and names.has("signal-skull"), "Everything, Each, Anything first; the symbols, arrows and pictographs too")
	var picker := ItemPicker.new()
	picker.items = func() -> Array: return ["iron-plate", "coin", "loader", "infinity-chest", "copper-plate"]
	add_child(picker)
	picker.choose(["item"], func(_t: String, _n: String) -> void: pass)
	var shown: Array = []
	for slot in picker._grid.get_children():
		if slot is Slot:
			shown.append(slot.item)
	check(shown == ["copper-plate", "iron-plate"], "the chooser leaves out hidden items (coin, loaders, infinity chests): %s" % [shown])
	picker.choose(["virtual"], func(_t: String, _n: String) -> void: pass)
	var cells := 0
	for slot in picker._grid.get_children():
		if slot is Slot:
			cells += 1
	check(cells == 149, "the chooser's grid holds all of them: %d" % cells)
	var counts := []
	for kind in ["virtual:plain", "virtual:each", "virtual:no-anything"]:
		picker.choose([kind], func(_t: String, _n: String) -> void: pass)
		var n := 0
		for slot in picker._grid.get_children():
			if slot is Slot:
				n += 1
		counts.append(n)
	check(counts == [146, 147, 148], "constant combinators take no Each / Anything / Everything, arithmetic operands Each only: %s" % [counts])
	# S1: the wildcards only where a kind asks for them (an interrupt's conditions), in a row of their own.
	picker.choose(["item", "parameter:item"], func(_t: String, _n: String) -> void: pass)
	var with_wild: Array = []
	for slot in picker._grid.get_children():
		if slot is Slot:
			with_wild.append(slot.item)
	var title_wild: String = picker._title.text
	var own_row: bool = picker._grid.get_child(Kit.COLUMNS) is Slot and (picker._grid.get_child(Kit.COLUMNS) as Slot).item == "signal-item-parameter"
	picker.choose(["item", "fluid", "virtual", "parameters"], func(_t: String, _n: String) -> void: pass)
	var all_wild := 0
	for slot in picker._grid.get_children():
		if slot is Slot and ItemPicker.PARAMETERS.has(slot.item):
			all_wild += 1
	check(with_wild == ["copper-plate", "iron-plate", "signal-item-parameter"] and title_wild == "Select an item" and all_wild == 4 and own_row,
		"S1: a cargo condition's chooser adds the Item parameter in a row of its own, a circuit's all four: %s %d" % [with_wild, all_wild])
	var got := []
	var box := EntityPanels.number_box(0, func(v: int) -> void: got.append(v))
	add_child(box)
	box.text_submitted.emit("99999999999")
	box.text_submitted.emit("-99999999999")
	check(got == [2147483647, -2147483648], "a signal value clamps to 32 bits, as Factorio's box does (the game refuses more): %s" % [got])
	box.queue_free()
	# Batch 2 #10: Factorio-style tabbed ItemPicker + --item-picker-tabs=off.
	var was_tabs := ItemPicker.use_tabs
	ItemPicker.use_tabs = true
	picker.pedia_groups = func() -> Array: return [["logistics", "a"], ["production", "b"]]
	picker.pedia_index = func() -> Array: return [
		{"kind": "item", "name": "transport-belt", "group": "logistics", "sub": "belt", "order": "a"},
		{"kind": "item", "name": "assembling-machine-1", "group": "production", "sub": "asm", "order": "a"},
	]
	picker.items = func() -> Array: return ["transport-belt", "assembling-machine-1"]
	picker.choose(["item"], func(_t: String, _n: String) -> void: pass)
	var tab_items := func() -> Array:
		var out: Array = []
		for slot in picker._grid.get_children():
			if slot is Slot:
				out.append(slot.item)
		return out
	var log_items: Array = tab_items.call()
	var tabs_shown := picker._tab_strip.visible and picker._tabs.get_child_count() == 2
	if picker._tabs.get_child_count() >= 2:
		(picker._tabs.get_child(1) as Button).pressed.emit()
	var prod_items: Array = tab_items.call()
	picker._search.text = "belt"
	picker._search.text_changed.emit("belt")
	var search_hides_tabs: bool = not picker._tab_strip.visible and tab_items.call() == ["transport-belt"]
	picker._search.text = ""
	ItemPicker.use_tabs = false
	picker.choose(["item"], func(_t: String, _n: String) -> void: pass)
	var flat_no_tabs: bool = not picker._tab_strip.visible and tab_items.call() == ["assembling-machine-1", "transport-belt"]
	check(tabs_shown and log_items == ["transport-belt"] and prod_items == ["assembling-machine-1"]
		and search_hides_tabs and flat_no_tabs,
		"B2#10: tabbed ItemPicker groups by tab, searches across tabs, and --item-picker-tabs=off flattens (tabs=%s log=%s prod=%s search=%s flat=%s)"
		% [tabs_shown, log_items, prod_items, search_hides_tabs, flat_no_tabs])
	ItemPicker.use_tabs = true
	picker.choose(["item", "parameter:item"], func(_t: String, _n: String) -> void: pass)
	var tab_count := picker._tabs.get_child_count()
	if tab_count == 3:
		(picker._tabs.get_child(2) as Button).pressed.emit()
	var other_tab: Array = tab_items.call()
	check(tab_count == 3 and other_tab == ["signal-item-parameter"] and (picker._tabs.get_child(2) as Button).tooltip_text == Kit.group_name("other"),
		"S1: in tabs, the wildcards are in the last tab, Unsorted, as in Factorio: %d %s" % [tab_count, other_tab])
	ItemPicker.use_tabs = was_tabs
	picker.queue_free()


## The chooser on the bridge's signal index (`sigx`): tabs and rows as sent, the new kinds, the quality row; without an index
## and with `--item-picker-signals=old` as before.
func _signal_index_chooser() -> void:
	var was := [ItemPicker.use_tabs, ItemPicker.use_index]
	ItemPicker.use_tabs = true
	ItemPicker.use_index = true
	var rows: Array = []
	var asked := []
	var picker := ItemPicker.new()
	picker.items = func() -> Array: return ["iron-plate", "copper-plate"]
	picker.fluids = func() -> Array: return ["water"]
	picker.entities = func() -> Array: return ["small-biter"]
	picker.signal_index = func() -> Array: return rows
	picker.signal_groups = func() -> Array: return SIGNAL_GROUPS
	picker.ask_signals = func() -> void: asked.append(1)
	picker.qualities = func() -> Array: return ["normal", "rare"]
	add_child(picker)
	var got: Array = []
	var take_signal := func(sig: Dictionary) -> void: got.append(sig)
	var shown := func() -> Array:
		var out: Array = []
		for c in picker._grid.get_children():
			if c is Slot:
				out.append((c as Slot).item)
		return out
	var pick := func(item: String) -> void:
		for c in picker._grid.get_children():
			if c is Slot and (c as Slot).item == item:
				(c as Slot).clicked.emit(MOUSE_BUTTON_LEFT, false)
				return
	picker.choose(["item", "fluid", "virtual"], func(_t: String, _n: String) -> void: pass)
	var before: Array = shown.call()
	picker.choose_signal(SignalKit.kinds("condition"), take_signal)
	check(shown.call() == before and not picker.offers_quality() and asked.size() == 2,
		"signal index: without one the chooser is as before (no enemies, no quality row) and asks for it: %d and %d slots" % [before.size(), shown.call().size()])
	picker.choose(["item"], func(_t: String, _n: String) -> void: pass)
	check(asked.size() == 2, "signal index: a chooser for items alone doesn't ask")
	picker.choose_signal(SignalKit.kinds("condition"), take_signal)
	for r in SIGNAL_ROWS:
		rows.append({"type": r[0], "name": r[1], "group": r[2], "sub": r[3]})
	picker.refresh()
	check(picker.offers_quality() and picker._tabs.get_child_count() == 3 and shown.call() == ["iron-plate", "water", "uranium-processing"],
		"signal index: as it arrives the open chooser has its tabs and the quality row: %d %s" % [picker._tabs.get_child_count(), shown.call()])
	if picker._tabs.get_child_count() == 3:
		(picker._tabs.get_child(1) as Button).pressed.emit()
	var letters := [picker._grid.get_child(Kit.COLUMNS), picker._grid.get_child(Kit.COLUMNS + 1)]
	check(shown.call() == ["signal-everything", "signal-each", "signal-A", "my-mod-signal"] and letters.all(func(c) -> bool: return c is Slot)
		and (letters[1] as Slot).item == "my-mod-signal", "signal index: a mod's signal is in its subgroup's row: %s" % [shown.call()])
	if picker._tabs.get_child_count() == 3:
		(picker._tabs.get_child(2) as Button).pressed.emit()
	check(shown.call() == ["rare"], "signal index: the interrupts' wildcards stay out: %s" % [shown.call()])
	pick.call("rare")
	check(got == [{"type": "quality", "name": "rare"}] and not picker.visible, "signal index: a quality picked is a signal: %s" % [got])
	got.clear()
	# The quality row's choice goes with the signal, but not with what has no qualities.
	for item: String in ["iron-plate", "water"]:
		picker.choose_signal(SignalKit.kinds("condition"), take_signal)
		picker._search.text = item.get_slice("-", 0)
		picker._search.text_changed.emit(picker._search.text)
		for b in picker._quality_host.find_children("*", "Button", true, false):
			if (b as Button).tooltip_text == "Rare":
				(b as Button).pressed.emit()
				break
		pick.call(item)
	check(got == [{"type": "item", "name": "iron-plate", "quality": "rare"}, {"type": "fluid", "name": "water"}], "signal index: Rare, then iron plate: %s" % [got])
	picker.choose_signal(SignalKit.kinds("condition"), take_signal, "", "rare")
	check(picker.quality() == "rare", "signal index: the chooser opens at the signal's quality")
	picker.choose_signal(SignalKit.kinds("constant") + ["parameters"], take_signal)
	picker._search.text = "signal"
	picker._search.text_changed.emit("signal")
	check(shown.call().count("signal-item-parameter") == 1 and not shown.call().has("signal-each"), "signal index: a kind's own rules hold: %s" % [shown.call()])
	ItemPicker.use_index = false
	picker.choose_signal(SignalKit.kinds("condition"), take_signal)
	check(shown.call() == before and not picker.offers_quality(), "--item-picker-signals=old: the chooser as before")
	# A picture not read yet is read on a worker: the slot waits without it, and gets the swatch when there is none.
	ItemPicker.use_index = true
	rows.append({"type": "recipe", "name": "si-no-such-recipe", "group": "other", "sub": "qualities"})
	picker.choose_signal(SignalKit.kinds("condition"), take_signal)
	picker._search.text = "si-no-such"
	picker._search.text_changed.emit("si-no-such")
	var late := _slot_with(picker._grid, "si-no-such-recipe")
	var waited: bool = late != null and late.picture_later
	for i in 300:
		if late == null or not late.picture_later:
			break
		await get_tree().process_frame
	check(waited and not late.picture_later and late._picture() != null, "a chooser's picture comes from a worker, a swatch when there is none")
	ItemPicker.use_tabs = was[0]
	ItemPicker.use_index = was[1]
	picker.queue_free()
	# A signal's picture follows its type, not only its name.
	ItemIcons.texture_for("si-test")
	var pictures := [ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGBA8)), ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGBA8))]
	ItemIcons._textures["si-test"] = pictures[0]
	ItemIcons._kinds["recipe:si-test"] = pictures[1]
	var slot := Slot.new()
	slot.set_signal({"type": "recipe", "name": "si-test", "quality": "rare"})
	check(slot._picture() == pictures[1] and slot.quality == "rare" and SignalKit.icon("item", "si-test") == pictures[0],
		"a recipe's signal has the recipe's picture, the item of its name the item's")
	slot.free()
	ItemIcons._textures.erase("si-test")
	ItemIcons._kinds.erase("recipe:si-test")
	if ItemIcons.factorio_data_dir() != "":
		check(SignalKit.icon("quality", "rare") != Kit.item_icon("rare") and SignalKit.label("quality", "rare") == "Rare", "a quality's picture comes from the install")
	var holds := func(sig: Dictionary) -> bool: return CircuitPanel.condition_holds({"first_signal": sig, "comparator": "=", "constant": 2},
		{"r": [["item", "iron-plate", 5], ["item", "iron-plate", 2, "rare"], ["recipe", "iron-plate", 9]]})
	check(holds.call({"type": "item", "name": "iron-plate", "quality": "rare"}) and not holds.call({"name": "iron-plate"}),
		"the green behind a condition tells a rare iron plate from a normal one and from the recipe")


## The same in a decider's and a constant combinator's window: what is picked is what is sent.
func _signal_index_windows(screen: MachineScreen, ui, gui: Callable) -> void:
	var m = ui.model
	var search := func(text: String) -> void:
		ui.picker._search.text = text
		ui.picker._search.text_changed.emit(text)
	m.signal_index = []
	m._signal_index_asked = -100000
	gui.call("combinator", {"p": 26, "cb": {"conditions": [{"comparator": "<", "constant": 0}], "outputs": []}})
	await get_tree().process_frame
	var first := _find_slot_tip(screen, "Signal")
	check(first != null, "signal index: the decider's first signal slot")
	if first == null:
		return
	sent()
	first.clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(sent().filter(func(c) -> bool: return c.get("t") == "sig_index").size() == 1, "opening a signal chooser asks for the signal index")
	m.handle({"t": "sigx", "part": 1, "parts": 2, "g": SIGNAL_GROUPS, "l": SIGNAL_ROWS.slice(0, 4)})
	check(m.signal_index.is_empty(), "signal index: nothing until every part is there")
	m.handle({"t": "sigx", "part": 2, "parts": 2, "l": SIGNAL_ROWS.slice(4)})
	search.call("uranium")
	var recipe := _slot_with(ui.picker._grid, "uranium-processing")
	check(m.signal_index.size() == SIGNAL_ROWS.size() and recipe != null, "signal index: a recipe can be found in the open chooser")
	if recipe != null:
		recipe.clicked.emit(MOUSE_BUTTON_LEFT, false)
	var cb: Dictionary = sent_one("set_cb").get("cb", {})
	check(cb.get("conditions", [{}])[0].get("first_signal") == {"type": "recipe", "name": "uranium-processing"}, "a recipe picked on a decider is sent as one: %s" % [cb])
	# A constant combinator's rare iron plate swapped for another signal keeps the quality its chooser shows.
	var was_qualities: Callable = ui.picker.qualities
	ui.picker.qualities = func() -> Array: return ["normal", "rare"]
	gui.call("combinator", {"p": 39, "cb": {"enabled": true, "sections": [{"g": "", "on": 1, "m": 1, "s": [["item", "iron-plate", 10, "rare"]]}]}})
	await get_tree().process_frame
	var plate := _slot_with(screen, "iron-plate")
	check(plate != null and plate.quality == "rare", "signal index: the constant combinator's slot has its quality")
	if plate != null:
		plate.clicked.emit(MOUSE_BUTTON_LEFT, false)
		check(ui.picker.quality() == "rare", "signal index: its chooser opens at that quality")
		search.call("my-mod")
		var letter := _slot_with(ui.picker._grid, "my-mod-signal")
		if letter != null:
			letter.clicked.emit(MOUSE_BUTTON_LEFT, false)
		cb = sent_one("set_cb").get("cb", {})
		check(cb.get("sections", [{}])[0].get("s") == [["virtual", "my-mod-signal", 10.0, "rare"]], "signal index: the swapped signal goes out with it: %s" % [cb])
	ui.picker.close()
	# Water has no quality, also where the chooser shows none (an older bridge) and the plate's would be kept.
	m.signal_index = []
	gui.call("combinator", {"p": 39, "cb": {"enabled": true, "sections": [{"g": "", "on": 1, "m": 1, "s": [["item", "iron-plate", 11, "rare"]]}]}})
	await get_tree().process_frame
	plate = _slot_with(screen, "iron-plate")
	if plate != null:
		plate.clicked.emit(MOUSE_BUTTON_LEFT, false)
		sent()
		ui.picker._callback.call("fluid", "water")
		ui.picker.close()
		cb = sent_one("set_cb").get("cb", {})
		check(cb.get("sections", [{}])[0].get("s") == [["fluid", "water", 11.0]], "a rare plate swapped for water goes out without a quality: %s" % [cb])
	var signal_slot := Slot.new()
	signal_slot.set_signal({"type": "recipe", "name": "iron-plate"})
	check(not ui.pipette_slot(signal_slot), "Q over a recipe's signal takes no item of its name")
	signal_slot.free()
	ui.picker.qualities = was_qualities
	m.signal_groups = []


func _logic2_windows(screen: MachineScreen, ui) -> void:
	const LogicWindows := preload("res://scripts/ui/factorio/logic_windows.gd")
	const SpiderRemote := preload("res://scripts/player/spider_remote.gd")
	var gui := func(kind: String, extra: Dictionary) -> void:
		var msg := {"t": "gui", "u": 900, "p": 1, "kind": kind, "inv": {}}
		msg.merge(extra, true)
		screen.handle(msg)
	sent()
	# Tank: three guns over three ammo slots, then the equipment grid button.
	LogicWindows.vehicle_grid_open = false
	gui.call("vehicle", {"p": 28, "inv": {"fuel": [["solid-fuel", 20]], "trunk": [], "car_ammo": []},
		"slots": {"fuel": [["solid-fuel", 20], 0], "car_ammo": [0, 0, 0], "trunk": [0, 0, 0, 0]},
		"guns": ["tank-cannon", "tank-machine-gun", "tank-flamethrower"], "bu": 700, "veh": {"grid": 1}})
	await get_tree().process_frame
	var guns = screen.find_child("Guns", true, false)
	var grid_button := screen.find_child("EquipmentGrid", true, false) as Button
	check(guns != null and guns.get_child(0).get_child_count() == 3 and grid_button != null and screen.find_child("SpiderTargeting", true, false) == null,
		"a tank: its three guns over their ammo slots and the equipment grid button")
	if grid_button != null:
		grid_button.button_pressed = true
	check(LogicWindows.vehicle_grid_open, "the grid button shows the vehicle's equipment grid")
	LogicWindows.vehicle_grid_open = false
	# Spidertron: the name strip (rename, colour) and Auto targeting.
	gui.call("vehicle", {"p": 29, "col": [229, 113, 0], "inv": {"trunk": [], "car_ammo": []}, "slots": {"car_ammo": [0, 0, 0, 0], "trunk": [0, 0]},
		"guns": ["spidertron-rocket-launcher-1", "spidertron-rocket-launcher-2", "spidertron-rocket-launcher-3", "spidertron-rocket-launcher-4"],
		"veh": {"grid": 1, "lbl": "Spidey", "at": [1, 0]}})
	await get_tree().process_frame
	check(_texts(screen).has("Spidey") and screen.find_child("ColorPicker", true, false) != null and _texts(screen).has("Auto targeting"),
		"a spidertron: its name and colour in the strip, Auto targeting")
	var with_gunner := screen.find_child("WithGunner", true, false) as CheckBox
	if with_gunner != null:
		with_gunner.button_pressed = true
	check(sent_one("set_vehicle").get("wi") == 1, "With gunner sends set_vehicle wi")
	var rename := screen.find_child("Rename", true, false) as Button
	var field := screen.find_child("VehicleNameField", true, false) as LineEdit
	check(field != null and field.has_node("VehicleNameIconButton"), "a spidertron's name box has the icon button")
	if rename != null and field != null:
		rename.pressed.emit()
		field.text = "Spider 2"
		field.text_submitted.emit("Spider 2")
	check(sent_one("set_vehicle").get("lbl") == "Spider 2", "the pencil renames the spidertron")
	if rename != null and field != null:
		rename.pressed.emit()
		field.text = "Spider 3"
		field.release_focus()
	check(sent_one("set_vehicle").get("lbl") == "Spider 3", "a name typed and left without Enter is kept")
	# Artillery: Auto targeting, no target priorities; the wagon too.
	gui.call("turret", {"p": 30, "inv": {"turret_ammo": []}, "slots": {"turret_ammo": [0]}, "tgt": {"l": [], "ign": 0}, "art": 1})
	await get_tree().process_frame
	var auto := screen.find_child("AutoTargeting", true, false) as CheckBox
	check(auto != null and auto.button_pressed and not _texts(screen).has("Target priorities"), "an artillery turret: Auto targeting, no target priorities")
	if auto != null:
		auto.button_pressed = false
	check(sent_one("set_artillery").get("on") == 0, "unticking Auto targeting sends set_artillery")
	gui.call("train", {"p": 31, "inv": {"ammo": []}, "slots": {"ammo": [0]}, "art": 0,
		"tr": {"id": 1, "state": "on_the_path", "manual": 0, "station": "", "dest": "", "sched": {"current": 1, "group": "", "records": []}}})
	await get_tree().process_frame
	auto = screen.find_child("AutoTargeting", true, false) as CheckBox
	check(auto != null and not auto.button_pressed, "an artillery wagon: Auto targeting over its shells")
	# Storage tank and pipe: the contents, the pipeline and the flush buttons (temperature omitted unless --pipe-fluid-temp=on).
	var pft_was: bool = LogicWindows.pipe_fluid_temp
	LogicWindows.pipe_fluid_temp = false
	gui.call("other", {"p": 16, "fb": [["crude-oil", 25000, 25000, 25]], "pl": ["crude-oil", 106100, 106100]})
	await get_tree().process_frame
	var tank_texts := _texts(screen)
	check(tank_texts.has("Storage tank contents:") and tank_texts.has("Pipeline contents:") and tank_texts.has("106100 of 106100")
		and not tank_texts.has("Temperature:") and not tank_texts.has("25 °C"),
		"a storage tank: its contents and the pipeline's (fluid temp hidden by default)")
	var flush_pipe = screen.find_child("Flush1", true, false)
	var flush_button = flush_pipe.find_child("FlushButton", true, false) as Button if flush_pipe != null else null
	if flush_button != null:
		flush_button.pressed.emit()
	check(sent_one("flush").get("pipe") == 1, "the pipeline's red button flushes the pipeline")
	var visualize := _find_checkbox(screen, "Visualize pipeline")
	check(visualize != null and LogicWindows.visualized_unit() == 0, "a storage tank has Visualize pipeline, unticked")
	if visualize != null:
		visualize.button_pressed = true
		check(LogicWindows.visualized_unit() == screen.unit, "ticked, the world is asked for this tank's pipeline")
		visualize.button_pressed = false
	gui.call("other", {"p": 32, "fb": [["", 0, 100, 0]], "pl": ["", 0, 4800]})
	await get_tree().process_frame
	var empty_flush = screen.find_child("Flush0", true, false)
	var empty_button = empty_flush.find_child("FlushButton", true, false) as Button if empty_flush != null else null
	var pipe_texts := _texts(screen)
	check(pipe_texts.has("No fluid") and not pipe_texts.has("Temperature:") and not pipe_texts.has("N/A") and pipe_texts.has("0.00 of 100") and pipe_texts.has("Pipe contents:")
		and empty_button != null and empty_button.disabled, "an empty pipe: No fluid, 0.00 of 100, its flush button greyed (temp hidden by default)")
	LogicWindows.pipe_fluid_temp = true
	gui.call("other", {"p": 16, "fb": [["crude-oil", 25000, 25000, 25]], "pl": ["crude-oil", 106100, 106100]})
	await get_tree().process_frame
	var tank_on_texts := _texts(screen)
	gui.call("other", {"p": 32, "fb": [["", 0, 100, 0]], "pl": ["", 0, 4800]})
	await get_tree().process_frame
	var pipe_on_texts := _texts(screen)
	LogicWindows.pipe_fluid_temp = pft_was
	check(tank_on_texts.has("Temperature:") and tank_on_texts.has("25 °C") and pipe_on_texts.has("Temperature:") and pipe_on_texts.has("N/A"),
		"--pipe-fluid-temp=on shows Temperature on storage-tank and pipe windows")
	gui.call("other", {"p": 33, "temp": 656, "tc": 65613, "tmax": 1000})
	await get_tree().process_frame
	check(_texts(screen).has("Temperature: 656.13 °C"), "a heat pipe: its temperature in the red bar")
	# Decider: a condition that holds is green, worked out from the input signals.
	var cond_cb := {"conditions": [{"first_signal": {"type": "virtual", "name": "signal-T"}, "comparator": "<", "constant": 1100},
		{"first_signal": {"type": "virtual", "name": "signal-X"}, "comparator": "=", "constant": 0, "compare_type": "and"}], "outputs": []}
	gui.call("combinator", {"p": 26, "cb": cond_cb, "sig": {"r": [], "g": [["virtual", "signal-T", 1300]], "gi": 26}})
	await get_tree().process_frame
	var c1 = screen.find_child("Condition1", true, false)
	var c2 = screen.find_child("Condition2", true, false)
	check(c1 != null and c2 != null and not c1.get_meta("holds") and c2.get_meta("holds"),
		"T(1300) < 1100 doesn't hold, X = 0 does: the second condition is green")
	check(CircuitPanel.condition_holds({"first_signal": {"type": "virtual", "name": "signal-anything"}, "comparator": ">", "constant": 5},
		{"r": [["item", "iron-plate", 3], ["item", "coal", 9]]}) and not CircuitPanel.condition_holds(
		{"first_signal": {"type": "virtual", "name": "signal-everything"}, "comparator": ">", "constant": 5},
		{"r": [["item", "iron-plate", 3], ["item", "coal", 9]]}), "Anything and Everything over the input signals")
	check(not CircuitPanel.condition_holds({"first_signal": {"type": "item", "name": "coal"}, "comparator": ">", "constant": 5,
		"first_signal_networks": {"red": false, "green": true}}, {"r": [["item", "coal", 9]]}), "an operand reads only the networks ticked beside it")
	_decider_live_cases()
	_picker_signals()
	await _signal_index_chooser()
	await _signal_index_windows(screen, ui, gui)
	gui.call("combinator", {"p": 26, "cb": cond_cb, "sig": {"r": [], "g": [["virtual", "signal-T", 1300]], "gi": 26}})
	await get_tree().process_frame
	# The second operand is one signal-or-constant button: the chooser with its Constant row.
	var operand := screen.find_child("SecondOperand", true, false) as Button
	check(operand != null and operand.text == "1.1k", "the constant shows on the operand button, as Factorio writes it: %s" % [operand.text if operand != null else ""])
	if operand != null:
		operand.pressed.emit()
	await get_tree().process_frame
	var crow = ui.picker.find_child("ConstantRow", true, false)
	var cbox := ui.picker.find_child("ConstantBox", true, false) as LineEdit
	check(ui.picker.is_open() and crow != null and crow.visible and cbox != null and cbox.text == "1100", "clicking it opens the chooser with the constant")
	if cbox != null:
		cbox.text = "42"
		cbox.text_submitted.emit("42")
	var dcb: Dictionary = sent_one("set_cb").get("cb", {})
	check(not ui.picker.is_open() and dcb.get("conditions", [{}])[0].get("constant") == 42, "Enter sets the constant")
	# Locomotive in a group: "[2]", the Change train group popup, the camera into remote view.
	var followed: Array = []
	var old_follow: Callable = screen.remote_follow
	screen.remote_follow = func(unit: int, at: Vector2) -> void: followed.append([unit, at])
	gui.call("train", {"p": 14, "col": [242, 120, 0], "inv": {"fuel": []}, "slots": {"fuel": [0, 0, 0]},
		"tr": {"id": 1, "state": "on_the_path", "manual": 0, "station": "", "dest": "Iron", "name": "Loco", "stops": ["Iron"], "pos": [2560, 512],
			"gc": 2, "groups": [["Copper", 2], ["Iron", 3]], "sched": {"current": 1, "group": "Copper", "records": []}}})
	await get_tree().process_frame
	check(_texts(screen).has("Copper") and _texts(screen).has("[2]"), "a train in a group: the group's name and its count")
	var change := screen.find_child("ChangeGroup", true, false) as Button
	if change != null:
		change.pressed.emit()
	await get_tree().process_frame
	var group_field := screen.find_child("GroupField", true, false) as LineEdit
	check(group_field != null and group_field.text == "Copper" and screen.find_child("Groups", true, false) != null, "the pencil opens Change train group")
	check(group_field != null and group_field.has_node("TrainGroupIconButton"), "its name box has the icon button")
	if group_field != null:
		group_field.text = "Iron"
		group_field.text_submitted.emit("Iron")
	var sg := sent_one("set_train_group")
	check(sg.get("g") == "Iron" and sg.get("all") == 0, "Enter moves the train to that group")
	var cam := screen.find_child("TrainCamera", true, false) as Control
	if cam != null:
		var click := InputEventMouseButton.new()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = true
		cam.gui_input.emit(click)
	check(followed.size() == 1 and followed[0][0] == 900 and followed[0][1] == Vector2(10, 2), "clicking the camera follows the train in remote view: %s" % [followed])
	screen.remote_follow = old_follow
	# R4: Drive remotely button is enabled, starts remote driving, toggles to "Stop driving", and Esc/Enter stop it.
	var drive_btn := screen.find_child("DriveRemotely", true, false) as Button
	check(drive_btn != null and not drive_btn.disabled and drive_btn.text == "Drive remotely",
		"R4: Drive remotely button is enabled in the locomotive window")
	var driven: Array = []
	var old_rd: Callable = screen.remote_drive
	screen.remote_drive = func(unit: int, at: Vector2) -> void: driven.append([unit, at])
	if drive_btn != null:
		drive_btn.pressed.emit()
	check(driven.size() == 1 and driven[0][0] == 900 and driven[0][1] == Vector2(10, 2),
		"R4: clicking Drive remotely starts remote driving on unit 900 at (10, 2): %s" % [driven])
	screen.remote_drive = old_rd
	await get_tree().process_frame  # the popup Enter closed is gone
	if change != null:
		change.pressed.emit()
	var popup_open := screen.get_node_or_null("TrainGroupDialog") != null
	screen.close_local()
	check(popup_open and screen.get_node_or_null("TrainGroupDialog") == null,
		"closing the window takes Change train group with it (it showed over the next screen and moved that one's train)")
	var rd_rig_script := GDScript.new()
	rd_rig_script.source_code = "extends Node3D\nvar target: Node3D = null\n"
	rd_rig_script.reload()
	var rd_rp_script := GDScript.new()
	rd_rp_script.source_code = "extends Node\nvar rig: Node3D = null\nvar avatar: Node3D = null\nvar movers = null\nvar cursor_item := \"\"\nvar cursor_tool := \"\"\n"
	rd_rp_script.reload()
	var rd_real_player = ui.player
	var rd_player: Node = rd_rp_script.new()
	var rd_holder := Node3D.new()
	add_child(rd_holder)
	rd_player.rig = rd_rig_script.new()
	rd_player.avatar = Node3D.new()
	rd_holder.add_child(rd_player.rig)
	rd_holder.add_child(rd_player.avatar)
	add_child(rd_player)
	ui.player = rd_player
	sent()
	ui.start_remote_drive(900, Vector2(10, 2))
	var rd_sent := sent_one("drive")
	check(ui.remote_drive_unit == 900 and ui.remote and ui._remote_follow == 900 and not screen.is_open()
		and int(rd_sent.get("rd", 0)) == 1 and int(rd_sent.get("u", 0)) == 900,
		"R4: start_remote_drive follows unit 900 in remote view, closes window, and sends rd=1: %s" % [rd_sent])
	sent()
	check(ui.escape() and ui.remote_drive_unit == 0 and int(sent_one("drive").get("rd", -1)) == 0 and ui.remote,
		"R4: Esc stops remote driving while staying in remote view")
	ui.model.remote_drive_changed.emit(900)
	var rd_late := sent_one("drive")
	check(int(rd_late.get("rd", -1)) == 0 and ui.remote_drive_unit == 0, "a drive the bridge began after this side stopped is ended: %s" % [rd_late])
	ui.model.remote_drive_changed.emit(0)
	check(sent_one("drive").is_empty(), "and one that has ended is not answered")
	# A space platform chosen in the Surfaces panel while driving: the drive and the follow end first, and the
	# view stays where it opens instead of going to the train's coordinates in empty space.
	var rd_surfaces_was: Array = ui.model.map_surfaces
	var rd_charts_was: Dictionary = ui.model.map_charts.duplicate()
	var rd_tags_was: Array = ui.model.map_tags.duplicate()
	var rd_pf_si: int = ui.model.character_si + 5
	ui.model.map_surfaces = [{"si": rd_pf_si, "name": "platform-5", "planet": "", "platform": "Orbiter", "pf": 5}]
	var rd_movers_script := GDScript.new()
	rd_movers_script.source_code = "extends RefCounted\nfunc position_of(_unit: int) -> Variant:\n\treturn Vector3(300, 0, 200)\n"
	rd_movers_script.reload()
	rd_player.movers = rd_movers_script.new()
	ui.start_remote_drive(900, Vector2(300, 200))
	ui._follow_remote()
	var rd_followed: bool = ui._remote_anchor.position == Vector3(300, 0, 200)
	sent()
	ui.map_view.surface_chosen.emit(rd_pf_si)
	var rd_pf_sent: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") in ["drive", "view"])
	ui._follow_remote()
	check(rd_followed and ui.remote_drive_unit == 0 and screen.remote_drive_unit == 0 and ui._remote_follow == 0 and ui.remote
		and ui.viewing_si == rd_pf_si and ui._remote_anchor.position == Vector3.ZERO and rd_pf_sent.size() == 2
		and rd_pf_sent[0].get("t") == "drive" and int(rd_pf_sent[0].get("rd", -1)) == 0 and int(rd_pf_sent[1].get("si", 0)) == rd_pf_si,
		"a space platform chosen while driving a train remotely ends the drive, and the view opens on the platform: %s %s"
		% [ui._remote_anchor.position, rd_pf_sent])
	ui.end_remote_view()
	ui._surface_cover._cmd = {}  # no surface comes here: nothing asked again, nothing covered in the checks after
	ui._surface_cover.lift()
	ui.model.map_surfaces = rd_surfaces_was
	ui.model.map_charts = rd_charts_was
	ui.model.map_tags = rd_tags_was
	ui.model.map_surfaces_changed.emit()
	sent()
	ui.player = rd_real_player
	rd_player.queue_free()
	rd_holder.queue_free()
	# The spidertron remote: a click sends the selection, Shift queues; spd draws the waypoints.
	var remote := SpiderRemote.new()
	check(remote.left(null, Vector2(5, 5), Vector2(5, 5), false) != "" and sent_one("spider_go").is_empty(), "with nothing selected a click only says so")
	remote.selected = [610]
	remote.left(null, Vector2(5, 5), Vector2(5.1, 5), true)
	var go := sent_one("spider_go")
	check(go.get("l", []).map(func(v): return int(v)) == [610] and int(go.get("q", 0)) == 1 and int(go.get("x", 0)) == int(5.1 * 256),
		"Shift+click queues a waypoint for the selection: %s" % [go])
	remote._on_message({"t": "spd", "l": [[610, [[1280, 256], [2560, 512]]]]})
	check(remote.waypoints.get(610) == [Vector2(5, 1), Vector2(10, 2)], "spd: each spidertron's waypoints")
	remote._on_message({"t": "spd", "l": [[610, {}]]})
	check(remote.waypoints.get(610) == [], "spd: a spidertron's last waypoint reached clears its markers (Factorio writes the empty list as {})")
	remote.left(null, Vector2(0, 0), Vector2(20, 20), false)
	check(remote.selected.is_empty(), "a drag over no spidertron empties the selection")
	check(PlayerInput.OPENABLE_TYPES.has("pipe") and PlayerInput.OPENABLE_TYPES.has("land-mine") and not PlayerInput.OPENABLE_TYPES.has("generator")
		and not PlayerInput.OPENABLE_MOVERS.has("fluid-wagon"), "what opens a window is 2.1.23's list (rules_openable)")
	sent()


## Prototypes for the entity windows that go by type (ids as the screen tests send them).


func _logic_protos() -> ProtoDB:
	var p := ProtoDB.new()
	var rows: Array = []
	for e in [[1, "wooden-chest", "container"], [11, "small-lamp", "lamp"], [12, "programmable-speaker", "programmable-speaker"],
			[13, "pump", "pump"], [14, "locomotive", "locomotive"], [15, "cargo-wagon", "cargo-wagon"],
			[16, "storage-tank", "storage-tank"], [17, "train-stop", "train-stop"], [18, "display-panel", "display-panel"],
			[19, "rail-signal", "rail-signal"], [20, "car", "car"], [21, "burner-inserter", "inserter"], [22, "gun-turret", "ammo-turret"],
			[23, "roboport", "roboport"], [24, "small-electric-pole", "electric-pole"], [25, "power-switch", "power-switch"],
			[26, "decider-combinator", "decider-combinator"], [27, "arithmetic-combinator", "arithmetic-combinator"],
			[28, "tank", "car"], [29, "spidertron", "spider-vehicle"], [30, "artillery-turret", "artillery-turret"],
			[31, "artillery-wagon", "artillery-wagon"], [32, "pipe", "pipe"], [33, "heat-pipe", "heat-pipe"],
			[34, "loader", "loader"], [35, "infinity-chest", "infinity-container"], [36, "infinity-pipe", "infinity-pipe"],
			[37, "linked-chest", "linked-container"], [38, "electric-energy-interface", "electric-energy-interface"],
			[39, "constant-combinator", "constant-combinator"]]:
		rows.append([e[0], e[1], e[2], -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1])
	p.add_entities(rows)
	return p


## The logistics, logic, train and vehicle windows in Factorio's layout (logic_windows.gd,
## train_window.gd, circuit_panel.gd, circuit_window.gd): what each control sends.


## The machine windows' own faults (a review of 0.3.4): one check or two each.
func _machine_windows(hud: Hud) -> void:
	var ui = hud.ui
	var screen: MachineScreen = hud.screen
	var old_protos = screen.protos
	var held_was: Callable = screen.held_item
	screen.protos = _logic_protos()
	screen.held_item = func() -> String: return ""
	# 2: a request's editor stays through the window's next states.
	var chest := {"slots": {"chest": [0, 0]}, "lg": {"mode": "requester"},
		"lc": {"sec": [{"i": 1, "g": "", "on": 1, "m": 1, "man": 1, "f": [["iron-plate", "normal", 100, -1, "", -1]]}]}}
	await _machine_open(screen, 953, 1, "container", chest)
	var req := _machine_slot(screen, "iron-plate")
	check(req != null, "M2: a requester chest shows its request")
	if req != null:
		req.clicked.emit(MOUSE_BUTTON_LEFT, false)
	var editor := screen.find_child("RequestEditor", true, false) as Control
	var moved := chest.duplicate(true)
	moved["slots"] = {"chest": [["coal", 1], 0]}
	_machine_state(screen, 953, 1, "container", moved)
	await get_tree().process_frame
	await get_tree().process_frame
	check(is_instance_valid(editor) and editor.is_visible_in_tree(), "M2: the open request editor is not rebuilt away by a delivery")
	if is_instance_valid(editor):
		(editor.find_child("CloseRequest", true, false) as Button).pressed.emit()
		_machine_state(screen, 953, 1, "container", moved)
		await get_tree().process_frame
		check(_machine_slot(screen, "coal") != null, "M2: closed, the window catches up")
	# 3: a chooser opened from one entity's slot goes with that entity.
	await _machine_open(screen, 954, 34, "loader", {"ldr": {"n": 1, "f": [""], "m": "none"}})
	var filter := _find_slot_tip(screen, "Filter")
	if filter != null:
		filter.clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(ui.picker.is_open(), "M3: a loader's filter slot opens the chooser")
	screen.request(955, {"t": "open", "u": 955, "p": 34, "x": 0, "y": 0})
	check(not ui.picker.is_open(), "M3: another entity's window closes the chooser, so its pick can't go there")
	ui.picker.close()
	_machine_state(screen, 955, 34, "loader", {"ldr": {"n": 1, "f": [""], "m": "none"}})
	await get_tree().process_frame
	filter = _find_slot_tip(screen, "Filter")
	if filter != null:
		filter.clicked.emit(MOUSE_BUTTON_LEFT, false)
	screen.close()
	check(not ui.picker.is_open(), "M3: closing the window closes the chooser")
	var other := LineEdit.new()
	add_child(other)
	await _machine_open(screen, 956, 1, "container", {"slots": {"chest": [0]}})
	ui.picker.choose(["item"], func(_t: String, _n: String) -> void: pass)
	ui.picker.typing_in = other
	screen.close()
	check(ui.picker.is_open(), "M3: a chooser for another text field (the chat's) stays")
	ui.picker.typing_in = null
	ui.picker.close()
	other.queue_free()
	# 12: a platform with no destinations: Lua's empty table arrives as {}.
	await _machine_open(screen, 957, 1, "hub", {"slots": {"chest": [0]}, "hub": {"n": "Nauvis One", "dest": {}, "sec": []}})
	check(screen.find_child("HubScheduleTab", true, false) != null, "M12: a hub whose dest is an empty table builds its window")
	# 21: a decider output switched to a constant and back before the game answers.
	await _machine_open(screen, 958, 26, "combinator", {"cb": {"conditions": [{"first_signal": {"type": "item", "name": "iron-plate"}, "comparator": ">", "constant": 5}],
		"outputs": [{"signal": {"type": "virtual", "name": "signal-A"}, "copy_count_from_input": true}]}})
	var out_const := screen.find_child("OutConst", true, false) as CheckBox
	var out_input := screen.find_child("OutInput", true, false) as CheckBox
	check(out_const != null and out_input != null, "M21: a decider's output radios")
	if out_const != null and out_input != null:
		out_const.button_pressed = true
		var first: Dictionary = sent_one("set_cb").get("cb", {})
		out_input.button_pressed = true
		var back: Dictionary = sent_one("set_cb").get("cb", {})
		check(first.get("outputs", [{}])[0].get("copy_count_from_input") == false and back.get("outputs", [{}])[0].get("copy_count_from_input") == true,
			"M21: Input count clicked right after Constant is sent: %s" % [back])
		out_const.button_pressed = true
		check(sent_one("set_cb").get("cb", {}).get("outputs", [{}])[0].get("copy_count_from_input") == false, "M21: and Constant again")
	# 22: the remote items panel closed by its own button lets go of the window's Items button.
	await _machine_open(screen, 959, 1, "container", {"slots": {"chest": [0]}}, {"rv": 1})
	var panel = ui.window.remote_items_panel
	screen.items_button.button_pressed = true
	check(panel.is_open(), "M22: Items opens the panel")
	panel.close()
	check(not screen.items_button.button_pressed, "M22: closing the panel unpresses Items, so one click opens it again")
	# 23: the game left in the two frames a rebuilt window waits to put its scrolling back.
	var lone := MachineScreen.new()
	var holder := Control.new()
	add_child(holder)
	holder.add_child(lone)
	await get_tree().process_frame
	var scroll := ScrollContainer.new()
	holder.add_child(scroll)
	var bar := scroll.get_v_scroll_bar()
	var before := bar.changed.get_connections().size()
	lone._keep_scrolls([scroll], [5])
	holder.remove_child(lone)
	for i in 3:
		await get_tree().process_frame
	check(bar.changed.get_connections().size() == before, "M23: a window gone from the tree while it waits still lets the scroll bar go")
	lone.free()
	holder.queue_free()
	# 2b: two requests removed one after the other with an editor open, no state in between: the first stays removed.
	var iron := ["iron-plate", "normal", 100, -1, "", -1]
	var coal := ["coal", "normal", 50, -1, "", -1]
	var state := func(f: Array) -> Dictionary:
		return {"slots": {"chest": [0]}, "lg": {"mode": "requester"}, "rk": {"st": "building", "parts": 0, "need": 50},
			"lc": {"sec": [{"i": 1, "g": "", "on": 1, "m": 1, "man": 1, "n": f.size(), "f": f}]}}
	var u := 960
	for kind in ["container", "silo"]:
		await _machine_open(screen, u, 1, kind, state.call([iron, coal]))
		var a := _machine_slot(screen, "iron-plate")
		var b := _machine_slot(screen, "coal")
		check(a != null and b != null, "M2b %s: two requests" % kind)
		if a != null and b != null:
			a.clicked.emit(MOUSE_BUTTON_LEFT, false)
			a.clicked.emit(MOUSE_BUTTON_RIGHT, false)
			sent()
			b.clicked.emit(MOUSE_BUTTON_RIGHT, false)
			var second := sent_one("set_section")
			check(not second.has("f") and str(second.get("was", [""])[0]) == "coal", "M2b %s: the second removal sends that request alone: %s" % [kind, second])
			_machine_state(screen, u, 1, kind, state.call([]))
			await get_tree().process_frame
			await get_tree().process_frame
			check(_machine_slot(screen, "iron-plate") == null and _machine_slot(screen, "coal") == null, "M2b %s: the window redraws after a removal" % kind)
		u += 1
	screen.close()
	ui.picker.close()
	screen.held_item = held_was
	screen.protos = old_protos


## Opens entity `u` of prototype `p` and hands the screen its first state.
func _machine_slot(node: Node, item: String) -> Slot:
	for s in node.find_children("*", "", true, false):
		if s is Slot and s.item == item and not s.is_queued_for_deletion():
			return s
	return null


func _machine_open(screen: MachineScreen, u: int, p: int, kind: String, extra := {}, cmd := {}) -> void:
	var open := {"t": "open", "u": u, "p": p, "x": 0, "y": 0}
	open.merge(cmd, true)
	screen.request(u, open)
	_machine_state(screen, u, p, kind, extra)
	await get_tree().process_frame
	await get_tree().process_frame
	sent()


func _machine_state(screen: MachineScreen, u: int, p: int, kind: String, extra := {}) -> void:
	var msg := {"t": "gui", "u": u, "p": p, "kind": kind, "inv": {}}
	msg.merge(extra, true)
	screen.handle(msg)


## A loader's window and the map editor's entities' (editor_windows.gd): what each control sends.
func _editor_windows(screen: MachineScreen, gui: Callable) -> void:
	const EditorWindows := preload("res://scripts/ui/factorio/editor_windows.gd")
	var held_was: Callable = screen.held_item
	screen.held_item = func() -> String: return "iron-plate"
	# (A drop-down list has a search field of Godot's own.)
	var typed_fields := func() -> Array:
		return screen._body.find_children("*", "LineEdit", true, false).filter(func(e: Node) -> bool: return e.has_meta("editor_field"))
	# Types into the nth field of the open window and presses Enter; what that sends.
	var type_in := func(field: int, text: String) -> Dictionary:
		var fields: Array = typed_fields.call()
		sent()
		if field >= fields.size():
			return {}
		(fields[field] as LineEdit).text = text
		(fields[field] as LineEdit).text_submitted.emit(text)
		return sent_one("set_editor_entity")
	sent()
	gui.call("loader", {"p": 34, "ldr": {"n": 5, "f": ["", "coal", "", "", ""], "m": "none"}})
	await get_tree().process_frame
	var empty := _find_slot_tip(screen, "Filter")
	if empty != null:
		empty.clicked.emit(MOUSE_BUTTON_LEFT, false)
	var set_slot := sent_one("set_loader")
	check(set_slot.get("i") == 1 and set_slot.get("f") == "iron-plate" and set_slot.get("m") == "whitelist" and not screen.shows_inventory(),
		"U6: a loader opens alone; a filter slot sets its item alone, and turns the filters on: %s" % [set_slot])
	var mode_switch = screen.find_child("FilterMode", true, false)
	if mode_switch != null:
		mode_switch.pick("right")
	check(sent_one("set_loader").get("m") == "blacklist", "U6: its Blacklist")
	gui.call("container", {"p": 35, "slots": {"chest": [0, 0]}, "inf": {"f": [[2, "coal", 5, "at-most", "normal"]], "rm": 0}})
	await get_tree().process_frame
	check(screen.find_child("InfinityFilters", true, false) != null and type_in.call(0, "100").get("inf") == [2.0, "coal", 100.0, "at-most", "normal"],
		"U6: an infinity chest's filter row; a count typed sends that one filter")
	check(type_in.call(0, "many").is_empty(), "U6: what is no number is not sent")
	var new_row := _find_slot_tip(screen, "Infinity filter")
	if new_row != null:
		new_row.clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(sent_one("set_editor_entity").get("inf") == [3.0, "iron-plate", 1.0, "at-least"], "U6: the empty row makes a new filter, in the next slot")
	# The row is rebuilt while the chooser is open; what is picked then still counts.
	screen.held_item = func() -> String: return ""
	if new_row != null:
		new_row.clicked.emit(MOUSE_BUTTON_LEFT, false)
	gui.call("container", {"p": 35, "slots": {"chest": [["coal", 1], 0]}, "inf": {"f": [], "rm": 1}})
	await get_tree().process_frame
	await get_tree().process_frame
	sent()
	screen.picker._callback.call("item", "copper-plate")
	screen.picker.close()
	check(sent_one("set_editor_entity").get("inf") == [3.0, "copper-plate", 1.0, "at-least"], "U6: an item picked after the window was rebuilt is set")
	screen.held_item = func() -> String: return "iron-plate"
	gui.call("other", {"p": 36, "ipf": ["water", 50, "at-least", 15]})
	await get_tree().process_frame
	check(type_in.call(0, "12.5").get("ipf") == ["water", 12.5, "at-least", 15.0], "U6: an infinity pipe's percent")
	check(type_in.call(0, "101").is_empty() and type_in.call(1, "90").get("ipf") == ["water", 12.5, "at-least", 90.0],
		"U6: not over 100; its temperature, with the percent set just before (no answer came between)")
	# A number still being typed isn't lost to the mode picked next, nor to closing the window.
	var percent := typed_fields.call()[0] as LineEdit
	percent.grab_focus()
	percent.text = "60"
	sent()
	(screen.find_child("Mode", true, false) as OptionButton).item_selected.emit(2)
	var both: Array = sent().map(func(c: Dictionary) -> Variant: return c.get("ipf"))
	check(both == [["water", 60.0, "at-least", 90.0], ["water", 60.0, "exactly", 90.0]], "U6: a number typed, then a mode picked: both are kept: %s" % [both])
	percent.grab_focus()
	percent.text = "70"
	screen.close()
	var order: Array = sent().map(func(c: Dictionary) -> String: return str(c.get("t")))
	check(order.slice(0, 2) == ["set_editor_entity", "close"], "U6: closing the window sends the number being typed first: %s" % [order])
	screen.request(900, {"t": "open", "u": 900, "p": 1, "x": 0, "y": 0})
	sent()
	gui.call("container", {"p": 37, "slots": {"chest": [0, 0]}, "link": 4000000000})
	await get_tree().process_frame
	check(type_in.call(0, "4294967296").is_empty() and type_in.call(0, "7").get("link") == 7.0, "U6: a linked chest's link, 32 bits")
	gui.call("other", {"p": 38, "eei": {"prod": 5e11 / 60.0, "use": 0, "buf": 1e10}})
	await get_tree().process_frame
	var shown: Array = screen._body.find_children("*", "LineEdit", true, false).map(func(e: LineEdit) -> String: return e.text)
	check(shown == ["10G", "500G", "0"] and type_in.call(2, "60 MW").get("use") == 1000000.0 and not screen.shows_inventory(),
		"U6: an electric energy interface's buffer, production and usage, a second as shown and a tick as sent: %s" % [shown])
	check(EditorWindows.energy_of("20mj") == 2e7 and EditorWindows.energy_of("5") == 5.0 and EditorWindows.energy_of("-1") < 0.0
		and EditorWindows.energy_of("x") < 0.0 and EditorWindows.energy_text(1500.0) == "1.5k", "U6: energies typed and shown")
	screen.held_item = held_was
	sent()


func _logic_windows(screen: MachineScreen, ui) -> void:
	var gui := func(kind: String, extra: Dictionary) -> void:
		var msg := {"t": "gui", "u": 900, "p": 1, "kind": kind, "inv": {}}
		msg.merge(extra, true)
		screen.handle(msg)
	await _editor_windows(screen, gui)
	sent()
	# A burner inserter: the hand, the fuel slot and its bar, updated without a rebuild.
	gui.call("inserter", {"p": 21, "inv": {"fuel": [["coal", 2]]}, "slots": {"fuel": [["coal", 2]]}, "bu": 400,
		"ins": {"n": 0, "f": [], "st": 0, "max": 3, "h": ["iron-plate", 1]}})
	await get_tree().process_frame
	var hand = screen.find_child("Hand", true, false)
	var burner = screen.find_child("BurnerBar", true, false)
	check(hand != null and hand.item == "iron-plate" and burner != null and int(burner.value) == 400, "an inserter shows its hand, its fuel and the burning bar")
	gui.call("inserter", {"p": 21, "inv": {"fuel": [["coal", 2]]}, "slots": {"fuel": [["coal", 2]]}, "bu": 200,
		"ins": {"n": 0, "f": [], "st": 0, "max": 3}})
	await get_tree().process_frame
	check(screen.find_child("Hand", true, false) == hand and hand.item == "" and int(burner.value) == 200,
		"the hand and the bar change in place, without rebuilding the window")
	var size = screen.find_child("HandSize", true, false)
	check(size != null and not size.enabled, "the hand size slider is greyed until Override hand size is ticked")
	var override := _find_checkbox(screen, "Override hand size")
	if override != null:
		override.button_pressed = true
	check(int(sent_one("set_inserter").get("st", 0)) == 3, "ticking Override hand size sends the slider's value")
	gui.call("inserter", {"p": 21, "ins": {"n": 0, "f": [], "st": 3, "max": 3}})
	await get_tree().process_frame
	size = screen.find_child("HandSize", true, false)
	if size != null:
		size.commit(2)
	check(int(sent_one("set_inserter").get("st", 0)) == 2, "moving the notched slider sends the hand size")
	# No capacity bonus (max 1): the hand size can't be set above what the force allows.
	gui.call("inserter", {"p": 21, "ins": {"n": 0, "f": [], "st": 0, "max": 1}})
	await get_tree().process_frame
	size = screen.find_child("HandSize", true, false)
	check(size != null and size.max_value == 1, "the hand size slider goes no higher than the force's capacity (1 with no bonus)")
	if size != null:
		size.enabled = true
		size.commit(2)
		check(size.value == 1, "a hand size over the force's capacity is clamped")
	# A power switch: State, Off / On.
	gui.call("switch", {"p": 25, "sw": 0})
	await get_tree().process_frame
	var power = screen.find_child("PowerSwitch", true, false)
	if power != null:
		power.pick("right")
	check(sent_one("set_switch").get("on") == 1, "a power switch's Off / On switch")
	# A rail signal: the status line only, in a window of its own.
	gui.call("other", {"p": 19, "status": "working"})
	await get_tree().process_frame
	check(_texts(screen).has("Working") and not screen.shows_inventory(), "a rail signal opens alone with its status")
	# Arithmetic combinator: Input / Output, the signal strips, the description.
	gui.call("combinator", {"p": 27, "cb": {"operation": "*", "first_signal": {"type": "item", "name": "iron-plate"}, "second_constant": 2},
		"sig": {"r": [["item", "iron-plate", 5]], "g": [], "ri": 3, "out": {"r": [["item", "iron-plate", -10]], "g": [], "ri": 4}}, "desc": ""})
	await get_tree().process_frame
	var ins_strip = screen.find_child("InputSignals", true, false)
	check(_texts(screen).has("Input:") and _texts(screen).has("Output:") and ins_strip != null and _texts(screen).has("-10"),
		"an arithmetic combinator: the Input / Output strip, the signal strips (negative counts too)")
	var add_desc := screen.find_child("AddDescription", true, false) as Button
	if add_desc != null:
		add_desc.pressed.emit()
	var desc_text := screen.find_child("DescriptionText", true, false) as TextEdit
	check(desc_text != null and desc_text.has_node("CombinatorDescriptionIconButton"), "a description has the icon button")
	if desc_text != null:
		desc_text.text = "Doubles iron"
	var desc_ok := screen.find_child("ConfirmDescription", true, false) as Button
	if desc_ok != null:
		desc_ok.pressed.emit()
	check(sent_one("set_desc").get("text") == "Doubles iron", "Add description sends the combinator's description")
	# Decider: + Add else.
	gui.call("combinator", {"p": 26, "cb": {"conditions": [{"comparator": "<", "constant": 0}], "outputs": []}})
	await get_tree().process_frame
	var add_else := screen.find_child("AddElseOutputs", true, false) as Button
	if add_else != null:
		add_else.pressed.emit()
	await get_tree().process_frame
	if ui.picker.is_open():
		ui.picker._callback.call("virtual", "signal-A")
		ui.picker.close()
	var dc: Dictionary = sent_one("set_cb").get("cb", {})
	check(dc.get("else_outputs", [{}])[0].get("signal", {}).get("name") == "signal-A", "+ Add else adds an else output")
	# Train stop: rename, train limit slider, priority, the train cards.
	gui.call("stop", {"p": 17, "col": [242, 0, 0], "stop": {"name": "Iron", "limit": 2, "count": 1, "pri": 50, "train": 0, "named": 3,
		"trs": [[4, "on_the_path", 1, 700], [5, "wait_station", 0, 710]]}})
	await get_tree().process_frame
	check(not screen.shows_inventory() and screen.find_child("Train4", true, false) != null and screen.find_child("Train5", true, false) == null,
		"a train stop opens alone; Trains on the way shows the train heading there")
	var stop_count := screen.find_child("StopCount", true, false) as Label
	check(stop_count != null and stop_count.text == "[3]" and stop_count.tooltip_text == "The number of stops with this name.",
		"P4: \"[3]\" after the stop's name, Factorio's number of stops with this name")
	var with_tab := screen.find_child("TabTrainswiththisstop(2)", true, false) as Button
	if with_tab != null:
		with_tab.pressed.emit()
	await get_tree().process_frame
	check(screen.find_child("Train5", true, false) != null, "Trains with this stop shows every train with it in its schedule")
	var lim = screen.find_child("TrainLimit", true, false)
	if lim != null:
		lim.commit(4)
	check(sent_one("set_stop").get("limit") == 4, "the train limit slider")
	var pri = screen.find_child("Priority", true, false)
	if pri != null:
		pri.commit(80)
	check(sent_one("set_stop").get("pri") == 80, "the priority slider")
	# The card's arrow: the way a train has moved between two lists.
	const TrainView := preload("res://scripts/ui/factorio/train_view.gd")
	TrainView.heard(987, Vector2(0, 0))
	TrainView.heard(987, Vector2(3, 0))
	var view := TrainView.new()
	view.unit = 987
	check(view.marker_heading() == Vector2(1, 0) and TrainView.arrow_points(Vector2.ZERO, Vector2(1, 0), 10.0)[0] == Vector2(8, 0),
		"a train card's arrow points the way the train went")
	view.free()
	# A locomotive's remote view, gone on to another entity: that window's closing is still to go back.
	ui._loco_remote = 5
	ui._loco_window_remote(false)
	check(ui._loco_remote == 5, "another entity clicked from the locomotive's view keeps the way back")
	ui._loco_remote = 0
	# The stop's map button: remote view where the stop was opened.
	var was_follow: Callable = screen.remote_follow
	var was_target: Dictionary = screen.target
	var looked: Array = []
	screen.target = {"x": 2560, "y": 512}
	screen.remote_follow = func(u: int, p: Vector2) -> void: looked.append([u, p])
	screen._rebuild_now()
	await get_tree().process_frame
	var show_map := screen.find_child("ShowOnMap", true, false) as Button
	if show_map != null:
		show_map.pressed.emit()
	check(looked == [[0, Vector2(10, 2)]], "a train stop's map button looks at the stop: %s" % [looked])
	screen.remote_follow = was_follow
	screen.target = was_target
	var rename := screen.find_child("Rename", true, false) as Button
	var name_field := screen.find_child("StopNameField", true, false) as LineEdit
	check(name_field != null and name_field.has_node("TrainStopNameIconButton"), "a train stop's name box has the icon button")
	if rename != null and name_field != null:
		rename.pressed.emit()
		name_field.text = "Copper"  # (typed: the box sends what it holds again as it is left)
		name_field.text_submitted.emit("Copper")
	check(sent_one("set_stop").get("name") == "Copper", "the pencil renames the stop")
	check(not sent_one("set_stop").has("all"), "a plain rename renames only this stop")
	if rename != null and name_field != null:
		rename.pressed.emit()
		name_field.text = "Tin"
		name_field.release_focus()
	check(sent_one("set_stop").get("name") == "Tin", "a stop's name typed and left without Enter is kept")
	# Wired, with "Set train limit" and "Set priority" on, the circuit rules: Factorio greys both controls out.
	gui.call("stop", {"p": 17, "col": [242, 0, 0], "stop": {"name": "Iron", "limit": 3, "count": 1, "pri": 70, "train": 0, "trs": [],
		"cb": {"wired": 1, "limit": 1, "pri": 1}}})
	await get_tree().process_frame
	lim = screen.find_child("TrainLimit", true, false)
	pri = screen.find_child("Priority", true, false)
	check(lim != null and pri != null and not lim.enabled and not pri.enabled,
		"a train stop whose limit and priority the circuit network sets has both sliders disabled")
	gui.call("stop", {"p": 17, "col": [242, 0, 0], "stop": {"name": "Iron", "limit": 3, "count": 1, "pri": 70, "train": 0, "trs": [],
		"cb": {"wired": 0, "limit": 1, "pri": 1}}})
	await get_tree().process_frame
	lim = screen.find_child("TrainLimit", true, false)
	check(lim != null and lim.enabled, "the circuit flags without a wire change nothing")
	# Locomotive: alone, its name and colour, the Fuel tab.
	gui.call("train", {"p": 14, "col": [242, 120, 0], "inv": {"fuel": [["coal", 20]]}, "slots": {"fuel": [["coal", 20], 0, 0]}, "bu": 500,
		"tr": {"id": 1, "state": "on_the_path", "manual": 0, "station": "", "dest": "Iron", "name": "Copper", "stops": ["Iron"], "ctc": 0,
			"sched": {"current": 1, "group": "", "records": [{"station": "Iron", "wait_conditions": []}]}}})
	await get_tree().process_frame
	check(not screen.shows_inventory() and _texts(screen).has("Copper") and screen.find_child("ColorPicker", true, false) != null,
		"a locomotive opens alone with its name and colour")
	var mode = screen.find_child("TrainMode", true, false)
	if mode != null:
		mode.pick("right")
	check(sent_one("train_mode").get("auto") == 0, "the Automatic / Manual switch sends manual")
	var use_color := screen.find_child("UseStopColor", true, false) as CheckBox
	if use_color != null:
		use_color.button_pressed = true
	var copy_sent := sent_one("train_mode")
	check(use_color != null and copy_sent.get("ctc") == 1 and not copy_sent.has("auto"),
		"a locomotive's \"Use destination train stop color\" sends ctc: %s" % [copy_sent])
	var fuel_tab := screen.find_child("TabFuel", true, false) as Button
	if fuel_tab != null:
		fuel_tab.pressed.emit()
	await get_tree().process_frame
	check(screen.find_child("Slots_fuel", true, false) != null and screen.find_child("Schedule", true, false) == null, "the Fuel tab shows the fuel slots")
	var sched_tab := screen.find_child("TabSchedule", true, false) as Button
	if sched_tab != null:
		sched_tab.pressed.emit()
	await get_tree().process_frame
	var add_wait = screen.find_child("AddWait", true, false)
	if add_wait != null:
		add_wait.get_meta("pick").call(0, false)
	var recs: Array = sent_one("set_schedule").get("records", [])
	check(recs.size() == 1 and recs[0].get("wait_conditions", []).size() == 1 and recs[0]["wait_conditions"][0].get("type") == "time",
		"+ Add wait condition adds the chosen condition")
	# G8: rich text icons in names players write: a stop's name, a schedule's stations and the
	# "+ Add station" list, a train group's name, a logistic group's name and the overview's cards.
	var g8_plain = RichText.text_label("Iron")
	var g8_rich = RichText.text_label("[item=iron-plate] Iron", "FHeading")
	var g8_split: Array = RichText.icon_and_text("[item=iron-plate] Iron [virtual-signal=signal-A]")
	check(g8_plain is Label and g8_rich is RichTextLabel and (g8_rich as RichTextLabel).get_parsed_text().contains("Iron")
		and not (g8_rich as RichTextLabel).get_parsed_text().contains("[item") and g8_split[0] != null and str(g8_split[1]).begins_with("Iron [") and not str(g8_split[1]).contains("item="),
		"names with rich text icons get a label that draws them; one icon and plain text where only one fits (G8): %s" % [g8_split])
	g8_plain.free()
	g8_rich.free()
	gui.call("stop", {"p": 17, "col": [242, 0, 0], "stop": {"name": "[item=iron-plate] Iron", "limit": 2, "count": 1, "pri": 50, "train": 0, "trs": []}})
	await get_tree().process_frame
	var g8_stop = screen.find_child("StopName", true, false)
	check(g8_stop is RichTextLabel and (g8_stop as RichTextLabel).get_parsed_text().strip_edges() == "Iron",
		"a train stop's name draws its icon (G8): %s" % [g8_stop])
	gui.call("train", {"p": 14, "col": [242, 120, 0], "inv": {"fuel": []}, "slots": {"fuel": [0, 0, 0]}, "bu": 500,
		"tr": {"id": 1, "state": "on_the_path", "manual": 0, "station": "", "dest": "", "name": "", "stops": ["[item=copper-plate] Copper", "Iron"],
			"sched": {"current": 1, "group": "[item=coal] Coal run", "records": [{"station": "[item=copper-plate] Copper", "wait_conditions": []}]}}})
	await get_tree().process_frame
	var g8_station = screen.find_child("Station1", true, false)
	var g8_group = screen.find_child("TrainName", true, false)
	var g8_add := screen.find_child("AddStation", true, false) as Button
	# (S3: the list is the Add station window's, its rows the stops; the drop-down's with --station-picker=off.)
	var g8_rows: Array = []
	if g8_add is MenuButton:
		var g8_popup := (g8_add as MenuButton).get_popup()
		for i in g8_popup.get_item_count():
			g8_rows.append([g8_popup.get_item_text(i), g8_popup.get_item_icon(i)])
	elif g8_add != null:
		g8_add.pressed.emit()
		var g8_list: Node = screen.find_child("StationList", true, false)
		for b in (g8_list.get_children() if g8_list != null else []):
			g8_rows.append([(b as Button).text, (b as Button).icon])
		var g8_pop: Node = screen.get_node_or_null("StationPicker")
		if g8_pop != null:
			g8_pop.free()
	check(g8_station is RichTextLabel and (g8_station as RichTextLabel).get_parsed_text().strip_edges() == "Copper" and g8_group is RichTextLabel
		and g8_rows.size() == 2 and g8_rows[0][0] == "Copper" and g8_rows[0][1] != null and g8_rows[1][0] == "Iron",
		"a schedule's station, the train group and + Add station's list draw their icons (G8): %s" % [g8_rows])
	var g8_card: Button = ui.trains_window._station_card("[item=iron-plate] Iron", 2)
	check(g8_card.text == "Iron\n2 trains" and g8_card.icon == RichText.icon("item", "iron-plate"),
		"the train overview's station card shows the name's icon (G8): %s" % g8_card.text)
	g8_card.free()
	# Cargo wagon: only its cargo and the red X.
	gui.call("train", {"p": 15, "inv": {"cargo": [["iron-plate", 50]]}, "slots": {"cargo": [["iron-plate", 50], 0, 0, 0]}, "bar": 4,
		"tr": {"id": 1, "state": "on_the_path", "manual": 0, "station": "", "dest": "Iron", "sched": {"current": 1, "group": "", "records": []}}})
	await get_tree().process_frame
	check(screen.shows_inventory() and screen.find_child("Schedule", true, false) == null and _find_slot_tip(screen, "Limit") != null,
		"a cargo wagon shows its cargo and the limit button, not the train's schedule")
	_find_slot_tip(screen, "Limit").clicked.emit(MOUSE_BUTTON_RIGHT, false)
	check(sent_one("set_bar").get("n") == 4, "right click on the red X: no limit on the wagon")
	# Middle click on a wagon's slot filters it (LuaInventory.set_filter on the wagon), clicking again clears it.
	ui._on_machine_slot("cargo", 1, "iron-plate", 50, MOUSE_BUTTON_MIDDLE, false, false)
	var wf := sent_one("inv_filter")
	check(wf.get("i") == 1 and wf.get("item") == "iron-plate" and int(wf.get("u", 0)) == screen.unit, "middle click on a cargo wagon's slot filters it to its item: %s" % str(wf))
	gui.call("train", {"p": 15, "inv": {"cargo": [["iron-plate", 50]]}, "slots": {"cargo": [["iron-plate", 50], 0, 0, 0]}, "bar": 4, "wfl": [[1, "iron-plate"]],
		"tr": {"id": 1, "state": "on_the_path", "manual": 0, "station": "", "dest": "Iron", "sched": {"current": 1, "group": "", "records": []}}})
	await get_tree().process_frame
	check(screen.slot_filter(1) == "iron-plate" and screen.slot_filter(2) == "", "a cargo wagon's filters (wfl) are read per slot")
	ui._on_machine_slot("cargo", 1, "iron-plate", 50, MOUSE_BUTTON_MIDDLE, false, false)
	check(sent_one("inv_filter").get("item") == "", "middle click on the filtered slot clears it")
	# Car: fuel and its bar, the gun over its ammo slot, the trunk.
	gui.call("vehicle", {"p": 20, "inv": {"fuel": [["coal", 5]], "trunk": [], "car_ammo": []}, "slots": {"fuel": [["coal", 5]], "car_ammo": [0],
		"trunk": [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]}, "guns": ["vehicle-machine-gun"], "bu": 800})
	await get_tree().process_frame
	var guns = screen.find_child("Guns", true, false)
	check(guns != null and guns.get_child(0).get_child(0).item == "vehicle-machine-gun" and _texts(screen).has("Trunk") and screen.find_child("BurnerBar", true, false) != null,
		"a car: fuel with its bar, the gun over its ammo, the trunk")
	# Its trunk's slots take filters as a wagon's do, shown in the slots; Factorio gives a trunk no limit (no red X).
	sent()
	ui._on_machine_slot("trunk", 2, "coal", 5, MOUSE_BUTTON_MIDDLE, false, false)
	wf = sent_one("inv_filter")
	check(wf.get("i") == 2 and wf.get("item") == "coal" and int(wf.get("u", 0)) == screen.unit, "middle click on a trunk's slot filters it to its item: %s" % str(wf))
	gui.call("vehicle", {"p": 20, "inv": {"fuel": [["coal", 5]], "trunk": [], "car_ammo": []}, "slots": {"fuel": [["coal", 5]], "car_ammo": [0],
		"trunk": [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]}, "guns": ["vehicle-machine-gun"], "bu": 800, "wfl": [[2, "coal"]]})
	await get_tree().process_frame
	var trunk_slots: Array = screen.find_children("*", "", true, false).filter(func(n: Node) -> bool: return n is Slot and (n as Slot).slot_role == "trunk")
	var trunk_filters: Array = trunk_slots.map(func(n: Node) -> String: return str((n as Slot).filter_item))
	check(trunk_filters.size() == 10 and trunk_filters[1] == "coal" and trunk_filters.count("") == 9 and _find_slot_tip(screen, "Limit") == null,
		"a trunk's filter shows in its slot alone, and there is no limit button: %s" % [trunk_filters])
	sent()
	ui._on_machine_slot("trunk", 2, "", 0, MOUSE_BUTTON_MIDDLE, false, false)
	check(sent_one("inv_filter").get("item") == "", "middle click on the filtered trunk slot clears it")
	ui._on_machine_slot("fuel", 1, "coal", 5, MOUSE_BUTTON_MIDDLE, false, false)
	check(sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "inv_filter").is_empty(), "the fuel slot's middle click sends no trunk filter")
	# Gun turret: the ammo row and target priorities; roboport rows.
	gui.call("turret", {"p": 22, "inv": {"turret_ammo": []}, "slots": {"turret_ammo": [0]}, "tgt": {"l": [], "ign": 0}})
	await get_tree().process_frame
	check(screen.find_child("Slots_turret_ammo", true, false) != null and _texts(screen).has("Target priorities"), "a turret: its ammo row and target priorities")
	gui.call("roboport", {"p": 23, "inv": {"robots": [], "repair": []}, "slots": {"robots": [0, 0, 0, 0, 0, 0, 0], "repair": [0, 0, 0, 0, 0, 0, 0]}})
	await get_tree().process_frame
	check(screen.find_child("Slots_robots", true, false) != null and screen.find_child("Slots_repair", true, false) != null
		and not _texts(screen).has("Robots"), "a roboport: two rows of slots without headings")
	# Storage tank: its fluid row.
	gui.call("other", {"p": 16, "fb": [["crude-oil", 12500, 25000, 25]]})
	await get_tree().process_frame
	check(_texts(screen).has("50%") and _texts(screen).has("12500 of 25000"), "a storage tank: fill in percent and its contents")
	# A pole opens the electric network statistics instead of a window.
	var opened: Array = []
	var old_stats: Callable = screen.open_stats
	screen.open_stats = func(kind: String, target: Dictionary) -> void: opened.append([kind, target])
	gui.call("pole", {"p": 24})
	await get_tree().process_frame
	check(opened.size() == 1 and opened[0][0] == "electric" and not screen.is_open(), "a pole opens Factorio's electric network info")
	screen.open_stats = old_stats
	screen.request(900, {"t": "open", "u": 900, "p": 1, "x": 0, "y": 0})
	# Batch 3 C5: entity-ghost opens with "Ghost: " title prefix.
	gui.call("crafter", {"p": 1, "gh": 1, "far": 1, "recipe": "iron-gear-wheel", "slots": {"modules": [0, 0]}})
	await get_tree().process_frame
	check(screen._title.text.begins_with("Ghost: "),
		"C5: entity-ghost gui prefixes title with 'Ghost: ' (%s)" % screen._title.text)
	screen.close()
	# Batch 2 #10: MMB on an empty quickbar slot opens the shared ItemPicker and pins the pick.
	var qb_idx: int = ui.model.quickbar_page * 10 + 4
	ui.model.unpin(qb_idx)
	sent()
	ui._on_quickbar_clicked(4, MOUSE_BUTTON_MIDDLE)
	var mmb_opened: bool = ui.picker.is_open()
	if mmb_opened and ui.picker._callback.is_valid():
		ui.picker._callback.call("item", "iron-plate")
		ui.picker.close()
	var qb_cmds: Array = sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "qb_set")
	check(mmb_opened and not ui.picker.is_open() and qb_cmds.size() == 1 and str(qb_cmds[0].get("item", "")) == "iron-plate",
		"B2#10: MMB on quickbar slot opens ItemPicker and pins selected item: %s" % [qb_cmds])
	ui.model.unpin(qb_idx)
	screen.request(900, {"t": "open", "u": 900, "p": 1, "x": 0, "y": 0})
	sent()


## Owner's play-test icons (#13 books' and blueprints' icons, #24 technologies). The index is
## checked always; the pictures only with a Factorio install (they're never in the repo).


func _wires(hud: Hud) -> void:
	var m: UiModel = hud.ui.model
	var world := WorldMirror.new()
	world.protos.add_entities([
		[1, "constant-combinator", "constant-combinator", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
		[2, "decider-combinator", "decider-combinator", -0.5, -1, 0.5, 1, 200, 180, 0, 1, 2],
		[3, "small-electric-pole", "electric-pole", -0.25, -0.25, 0.25, 0.25, 120, 90, 60, 1, 1],
		[4, "small-lamp", "lamp", -0.5, -0.5, 0.5, 0.5, 200, 200, 160, 1, 1],
	])
	m.handle({"t": "eprops", "l": [[1, 0, 0, 0, {"cw": 9}], [2, 0, 0, 0, {"cw": 9}], [3, 0, 7.5, 2.5, {"cw": 7.5}], [4, 0, 0, 0, {"cw": 9}]]})
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([60, 1, 2 * 256 + 128, 2 * 256 + 128, 0])
	world._add([61, 2, 4 * 256 + 128, 2 * 256, 0])
	world._add([62, 3, 0 * 256 + 128, 6 * 256 + 128, 0])
	world._add([63, 3, 20 * 256 + 128, 6 * 256 + 128, 0])
	world._add([64, 4, 6 * 256 + 128, 2 * 256 + 128, 0, {"g": [61]}])
	var tool := WireTool.new()
	tool.world = world
	tool.model = m
	add_child(tool)
	sent()
	var alt_r := Controls.key_event(KEY_R | KEY_MASK_ALT)
	alt_r.pressed = true
	check(Controls.pressed(alt_r, "give_red_wire") and not Controls.pressed(alt_r, "rotate"), "Alt+R gives red wire (not rotate)")
	var e: Dictionary = world.entities
	check(tool.click("red-wire", e[60], Vector2(2.5, 2.5)) == "" and nothing_sent() and not tool.from.is_empty(),
		"a first click takes the wire from the entity")
	tool.update("red-wire", null, Vector2(3.5, 3.5), true)
	check(tool._mesh.get_surface_count() == 1 and tool._ring_mesh.get_surface_count() == 1,
		"the wire is drawn to the mouse with its ground reach ring")
	tool.click("red-wire", e[61], Vector2(4.5, 2.6))
	var w := sent_one("wire")
	check(w.get("k") == "r" and w.get("a", {}).get("u") == 60 and w.get("b", {}).get("u") == 61 and int(w.get("b", {}).get("my", 0)) == roundi(2.6 * 256),
		"the second click connects them, with where it landed (the combinator's side)")
	check((tool.from["rec"] as WorldMirror.Rec).unit == 61, "the wire then hangs from the second entity")
	tool.click("red-wire", e[61], Vector2(4.5, 2.6))
	check(tool.from.is_empty() and nothing_sent(), "clicking it again lets go")
	check(tool.click("copper-wire", e[64], Vector2(6.5, 2.5)) != "", "copper wire doesn't go on a lamp")
	tool.click("copper-wire", e[62], Vector2(0.5, 6.5))
	check(tool.click("copper-wire", e[63], Vector2(20.5, 6.5)) == "Wire can't reach that far" and nothing_sent(), "a pole out of reach is refused")
	check(tool.cancel() and tool.from.is_empty() and tool._ring_mesh.get_surface_count() == 0,
		"right click lets go of the wire and clears its reach ring")
	# The game measures from one connection point to the other (live: two constant combinators 10 tiles apart take a 9-tile wire,
	# tools/live circdiff), so a click a little past the reach is the game's to refuse; one nothing could reach is the client's.
	world._add([65, 1, 2 * 256 + 128, 12 * 256 + 128, 0])
	world._add([66, 1, 12 * 256 + 128, 12 * 256 + 128, 0])
	world._add([67, 1, 14 * 256 + 128, 12 * 256 + 128, 0])
	tool.click("red-wire", e[65], Vector2(2.5, 12.5))
	check(tool.click("red-wire", e[66], Vector2(12.5, 12.5)) == "" and sent_one("wire").get("b", {}).get("u") == 66, "10 tiles apart: sent to the game to decide")
	tool.cancel()
	tool.click("red-wire", e[65], Vector2(2.5, 12.5))
	check(tool.click("red-wire", e[67], Vector2(14.5, 12.5)) == "Wire can't reach that far" and nothing_sent(), "12 tiles apart: refused")
	tool.cancel()
	tool.clear_cables(e[62])
	check(sent_one("wire_clear").get("u") == 62, "Shift+click on a pole removes its cables")
	var input := PlayerInput.new()
	input.world = world
	check(input._openable(e[64]), "a wired lamp opens (anything on a circuit network does)")
	input.free()
	tool.free()
	_free_world(world)


## The slots of the Logistics tab's sections that hold a request, and the first empty one.
func _request_slots_of(w) -> Array:
	return w._logistics.find_children("*", "Button", true, false).filter(func(b): return b is Slot and not b.is_queued_for_deletion())


func _slot_of(w, item: String) -> Slot:
	for s: Slot in _request_slots_of(w):
		if s.item == item:
			return s
	return null


## A change to one request sends that request alone (`was`, `now`) to a bridge that counts a section's requests (`n`);
## a section cut to what an older bridge shows can't be changed.
func _request_changes(hud: Hud) -> void:
	var ui = hud.ui
	var m: UiModel = ui.model
	var w = ui.window
	var clog := func(filters: Array, n: int) -> void:
		var sec := {"i": 1, "g": "Main", "on": 1, "m": 1, "man": 1, "f": filters}
		if n >= 0:
			sec["n"] = n
		m.handle({"t": "clog", "on": 1, "trash": 0, "lgs": ["Main"], "l": [], "sec": [sec]})
	var iron := ["iron-plate", "normal", 100, -1, "", -1]
	var wood := ["wood", "", 0, 0, "", -1]
	clog.call([iron, wood], 450)
	ui.toggle_inventory()
	await get_tree().process_frame
	(w._tab_buttons["Logistics"] as Button).pressed.emit()
	await get_tree().process_frame
	check(_texts(w._logistics).any(func(t): return str(t).begins_with("448 more requests")), "a section says how many of its requests it doesn't show")
	sent()
	_slot_of(w, "wood").clicked.emit(MOUSE_BUTTON_RIGHT, false)
	var gone := sent_one("set_section")
	check(not gone.has("f") and not gone.has("now") and str(gone.get("was", [""])[0]) == "wood" and str(gone.get("was", ["", "x"])[1]) == "",
		"removing a request sends that one alone: %s" % [gone])
	_slot_of(w, "iron-plate").clicked.emit(MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	(w._logistics.find_child("MinBox", true, false) as LineEdit).text = "250"
	_find_button(w._logistics, "Set").pressed.emit()
	var changed := sent_one("set_section")
	check(not changed.has("f") and int(changed.get("was", [0, 0, 0])[2]) == 100 and int(changed.get("now", [0, 0, 0])[2]) == 250,
		"changing an amount sends that request before and after: %s" % [changed])
	# A group shared with a combinator: its signal and its fluid are counted, but aren't requests.
	clog.call([iron, wood], 4)
	await get_tree().process_frame
	await get_tree().process_frame
	check(_texts(w._logistics).any(func(t): return str(t).begins_with("2 more requests or signals")), "a section counts a shared group's signals and fluids")
	_slot_of(w, "wood").clicked.emit(MOUSE_BUTTON_RIGHT, false)
	gone = sent_one("set_section")
	check(not gone.has("f") and str(gone.get("was", [""])[0]) == "wood", "and a request taken away there is sent alone: %s" % [gone])
	var add_was = w.screen.held_item
	w.screen.held_item = func() -> String: return "coal"
	clog.call([iron], 1)
	await get_tree().process_frame
	_slot_of(w, "").clicked.emit(MOUSE_BUTTON_LEFT, false)
	var added := sent_one("set_section")
	check(not added.has("f") and not added.has("was") and str(added.get("now", [""])[0]) == "coal", "adding one sends the new one alone: %s" % [added])
	w.screen.held_item = add_was

	# An open editor holds the tab's refresh: a request added, a group joined or the tab left closes it.
	await get_tree().process_frame
	_slot_of(w, "iron-plate").clicked.emit(MOUSE_BUTTON_LEFT, false)
	var coal := ["coal", "normal", 50, -1, "", -1]
	clog.call([iron, coal], 2)
	await get_tree().process_frame
	check(w._logistics_editing() and _slot_of(w, "coal") == null, "an open request editor holds the tab's refresh")
	(w._logistics.find_child("CloseRequest", true, false) as Button).pressed.emit()
	await get_tree().process_frame
	await get_tree().process_frame
	check(not w._logistics_editing() and _slot_of(w, "coal") != null, "its close button closes it, and what came meanwhile is drawn")
	w.screen.held_item = func() -> String: return "wood"
	clog.call([iron], 1)
	await get_tree().process_frame
	_slot_of(w, "iron-plate").clicked.emit(MOUSE_BUTTON_LEFT, false)
	_slot_of(w, "").clicked.emit(MOUSE_BUTTON_LEFT, false)
	clog.call([iron, coal], 2)
	await get_tree().process_frame
	check(not w._logistics_editing() and _slot_of(w, "coal") != null, "a request added with an editor open: the answer is drawn")
	w.screen.held_item = add_was
	_slot_of(w, "iron-plate").clicked.emit(MOUSE_BUTTON_LEFT, false)
	(w._logistics.find_child("GroupButton", true, false) as Button).pressed.emit()
	_find_button(w._logistics.find_child("GroupEditor", true, false), "Main").pressed.emit()
	w._logistics.get_viewport().gui_release_focus()
	check(not w._logistics_editing(), "a group chosen closes an open request editor: it can't write the old requests over the group's")
	_slot_of(w, "iron-plate").clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(w._logistics_editing(), "(an editor is open again)")
	w.show_tab("Crafting")
	w.show_tab("Logistics")
	check(not w._logistics_editing(), "leaving the tab closes the editor")
	sent()

	# An older bridge: the whole list as before, but not when it may be cut.
	clog.call([iron, wood], -1)
	await get_tree().process_frame
	_slot_of(w, "wood").clicked.emit(MOUSE_BUTTON_RIGHT, false)
	check(sent_one("set_section").get("f", []).size() == 1, "an older bridge gets the section's whole list")
	var many: Array = []
	for i in 100:
		many.append(["iron-plate", "normal", i, -1, "", -1])
	clog.call(many, -1)
	await get_tree().process_frame
	_slot_of(w, "iron-plate").clicked.emit(MOUSE_BUTTON_RIGHT, false)
	check(nothing_sent(), "a list an older bridge may have cut isn't written back")
	ui.close_all()


## Phases 1-4 Logistics Network & Logistic Requests parity: character logistics tab, spidertron,
## roboport robot requests & open-network jump, ghost requester, storage filter quality, constant
## combinator groups/multiplier/quality, L window (rename/search/tabs/locate), --logistic-status=off,
## and empty `{}` / malformed array handling.
func _logistics_parity(hud: Hud, player: Node) -> void:
	const SpacePanels := preload("res://scripts/ui/factorio/space_panels.gd")
	const Wire := preload("res://scripts/util/wire.gd")
	var ui = hud.ui
	var m: UiModel = ui.model
	var w = ui.window
	var screen: MachineScreen = ui.screen
	ui.close_all()
	player.cursor_item = ""
	ui.hand = {}
	sent()

	# Save state we temporarily adjust.
	var old_protos = screen.protos
	var had_quals: Array = m.planners.qualities.duplicate(true)
	m.handle({"t": "quals", "l": [["normal", 0, 1], ["uncommon", 1, 1], ["rare", 2, 1]]})

	# --- 1. Character Logistics tab: quality, comparator, multiplier, auto-trash, tints, man==0 ---
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 2, "rare"], ["wood", 5], 0, 0]}})
	m.handle({
		"t": "clog", "on": 1, "trash": 0, "lgs": ["Personal", "Mall"],
		"l": [["iron-plate", 10, 20, "rare", "≥"]],
		"del": [["iron-plate", 15, "rare"]],
		"pick": [["wood", 5]],
		"sec": [
			{"i": 1, "g": "Personal", "on": 1, "m": 2, "man": 1, "f": [
				["iron-plate", "rare", 10, 20, "", -1, "≥"],
				["wood", "normal", 0, 0, "", -1],
			]},
			{"i": 2, "g": "", "on": 1, "m": 1.5, "man": 0, "f": [
				["copper-plate", "uncommon", 5, -1, "", -1, "<"],
			]},
		],
	})
	m.handle({"t": "ln", "id": 4, "log": [10, 20], "con": [5, 8]})
	ui.toggle_inventory()
	await get_tree().process_frame
	(w._tab_buttons["Logistics"] as Button).pressed.emit()
	await get_tree().process_frame
	check(w.current_tab() == "Logistics" and w._logistics.is_visible_in_tree(), "Character Logistics tab opens")

	var char_slots: Array = w._logistics.find_children("*", "Button", true, false).filter(func(b): return b is Slot)
	var iron_slot: Slot = null
	var wood_slot: Slot = null
	var copper_slot: Slot = null
	for cs in char_slots:
		var s: Slot = cs
		if s.item == "iron-plate":
			iron_slot = s
		elif s.item == "wood":
			wood_slot = s
		elif s.item == "copper-plate":
			copper_slot = s
	check(iron_slot != null and iron_slot.quality == "rare" and iron_slot.quality_comparator == "≥"
		and iron_slot.max_count == 20 and iron_slot.status_tint.is_equal_approx(SpacePanels.TINT_UNSATISFIED),
		"character request slot shows quality, comparator >=, max count, and unsatisfied tint (2+15 < 20)")
	check(wood_slot != null and wood_slot.status_tint.is_equal_approx(SpacePanels.TINT_TRASHING),
		"character 0-0 auto-trash request gets trashing tint")
	check(copper_slot != null and copper_slot.theme_type_variation == "FSlot" and copper_slot.quality_comparator == "<"
		and _texts(w._logistics).has("Automatic requests") and _texts(w._logistics).has("Circuit / Automatic"),
		"non-manual (man=0) section renders read-only FSlot and automatic heading")

	# Non-manual section has no editable controls and ignores clicks.
	sent()
	if copper_slot != null:
		copper_slot.clicked.emit(MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	check(nothing_sent(), "clicking a man=0 read-only request slot sends nothing")

	# On-the-way tint when have + del >= eff_min, and satisfied tint when have >= eff_min.
	m.handle({"t": "clog", "on": 1, "trash": 0, "lgs": ["Personal", "Mall"], "l": [],
		"del": [["iron-plate", 18, "rare"]], "pick": [],
		"sec": [{"i": 1, "g": "Personal", "on": 1, "m": 2, "man": 1, "f": [["iron-plate", "rare", 10, 20, "", -1, "≥"]]}]})
	await get_tree().process_frame
	var iron_on_way: Slot = null
	for cs in w._logistics.find_children("*", "Button", true, false):
		if cs is Slot and (cs as Slot).item == "iron-plate":
			iron_on_way = cs as Slot
			break
	check(iron_on_way != null and iron_on_way.status_tint.is_equal_approx(SpacePanels.TINT_ON_WAY),
		"character request turns yellow (on the way) when have + del >= eff_min")

	m.handle({"t": "slots", "l": {"main": [["iron-plate", 25, "rare"], ["wood", 5], 0, 0]}})
	m.logistics_changed.emit()
	await get_tree().process_frame
	await get_tree().process_frame
	var iron_sat: Slot = null
	for cs in w._logistics.find_children("*", "Button", true, false):
		if cs is Slot and not cs.is_queued_for_deletion() and (cs as Slot).item == "iron-plate":
			iron_sat = cs as Slot
			break
	check(iron_sat != null and iron_sat.status_tint.is_equal_approx(SpacePanels.TINT_SATISFIED),
		"character request turns blue (satisfied) when inventory meets eff_min")

	# Inline section multiplier edit in Character Logistics tab.
	var char_mult := w._logistics.find_child("SectionMultiplier", true, false) as LineEdit
	check(char_mult != null and char_mult.text == "2", "character section multiplier box shows 2")
	if char_mult != null:
		char_mult.text = "3"
		char_mult.text_submitted.emit("3")
	var mult_cmd := sent_one("set_section")
	check(int(mult_cmd.get("u", -1)) == 0 and int(mult_cmd.get("i", 0)) == 1 and is_equal_approx(float(mult_cmd.get("m", 0)), 3.0),
		"editing character section multiplier sends set_section u=0 m=3: %s" % [mult_cmd])

	# Open request editor on iron_sat, change comparator and click Auto-trash (0-0).
	sent()
	if iron_sat != null:
		iron_sat.clicked.emit(MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	var cmp_pick := w._logistics.find_child("QualityComparator", true, false) as OptionButton
	var auto_trash_btn := _find_button(w._logistics, "Auto-trash (0–0)")
	check(cmp_pick != null and auto_trash_btn != null, "request editor shows QualityComparator and Auto-trash (0-0)")
	if cmp_pick != null:
		cmp_pick.select(1)  # "≠"
		cmp_pick.item_selected.emit(1)
	if auto_trash_btn != null:
		auto_trash_btn.pressed.emit()
	var edit_cmd := sent_one("set_section")
	var edit_f: Array = edit_cmd.get("f", [])
	check(edit_f.size() >= 1 and int(edit_f[0][2]) == 0 and int(edit_f[0][3]) == 0 and str(edit_f[0][6]) == "≠",
		"Auto-trash (0-0) with comparator sends min=0, max=0, cmp=≠: %s" % [edit_cmd])

	# Delete section while a request editor is still open: sends the delete, and the answer (a clog
	# without the section) is drawn instead of being held back by the open editor.
	sent()
	if iron_sat != null and not iron_sat.is_queued_for_deletion():
		iron_sat.clicked.emit(MOUSE_BUTTON_LEFT, false)
		await get_tree().process_frame
	check(w._logistics.find_child("RequestEditor", true, false) != null and w._logistics_editing(),
		"request editor open before the section delete")
	var del_btn: Button = null
	for db in w._logistics.find_children("*", "Button", true, false):
		if (db as Button).tooltip_text == "Delete section":
			del_btn = db as Button
	check(del_btn != null, "character section has a Delete section button")
	if del_btn != null:
		del_btn.pressed.emit()
	var del_cmd := sent_one("set_section")
	check(int(del_cmd.get("u", -1)) == 0 and int(del_cmd.get("i", 0)) == 1 and int(del_cmd.get("del", 0)) == 1,
		"Delete section sends set_section u=0 i=1 del=1: %s" % [del_cmd])
	check(not w._logistics_editing(), "Delete section closes the open request editor")
	m.handle({"t": "clog", "on": 1, "trash": 0, "lgs": ["Personal", "Mall"], "l": [], "del": [], "pick": [], "sec": []})
	await get_tree().process_frame
	await get_tree().process_frame
	var left_del := 0
	for db2 in w._logistics.find_children("*", "Button", true, false):
		if (db2 as Button).tooltip_text == "Delete section" and not db2.is_queued_for_deletion():
			left_del += 1
	check(left_del == 0, "after the delete's clog the section is gone from the Logistics tab")

	# Shift+click on main inventory while Logistics tab is open sends xfer trash=1.
	sent()
	ui._transfer("main", 2, {"item": "wood", "count": 5}, MOUSE_BUTTON_LEFT, false, 0)
	var xfer_cmd := sent_one("xfer")
	check(int(xfer_cmd.get("trash", 0)) == 1 and str(xfer_cmd.get("from", "")) == "main",
		"Shift+click on main slot while Logistics tab open sends xfer trash=1: %s" % [xfer_cmd])
	ui.close_all()
	await _request_changes(hud)

	# --- 2. Screen tests: Spidertron, Roboport, Ghost requester, Storage quality, Constant comb ---
	var p := _logic_protos()
	p.add_entities([
		[34, "storage-chest", "logistic-container", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
		[35, "constant-combinator", "constant-combinator", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
		[36, "requester-chest", "logistic-container", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
	])
	screen.protos = p
	screen.request(910, {"t": "open", "u": 910, "p": 1, "x": 0, "y": 0})
	var gui := func(kind: String, extra: Dictionary) -> void:
		var msg := {"t": "gui", "u": 910, "p": 1, "kind": kind, "inv": {}}
		msg.merge(extra, true)
		screen.handle(msg)

	# 2a. Spidertron Logistics tab (on/mv/tu, requester sections, trunk/trash).
	sent()
	gui.call("vehicle", {
		"p": 29, "col": [229, 113, 0],
		"inv": {"trunk": [["rocket", 5]], "car_ammo": [], "trash": [["wood", 3]]},
		"slots": {"car_ammo": [0, 0, 0, 0], "trunk": [["rocket", 5], 0], "trash": [["wood", 3], 0]},
		"guns": ["spidertron-rocket-launcher-1", "spidertron-rocket-launcher-2", "spidertron-rocket-launcher-3", "spidertron-rocket-launcher-4"],
		"veh": {"grid": 1, "lbl": "Spider", "at": [1, 0]},
		"lg": {"mode": "requester", "net": {"id": 4}},
		"lc": {"on": 1, "mv": 1, "tu": 0, "in_net": 1, "sec": [{"i": 1, "g": "", "on": 1, "m": 1, "man": 1, "f": [["rocket", "normal", 20, 40, "", -1]]}]},
	})
	await get_tree().process_frame
	var tab_inv := screen.find_child("SpiderTab_Inventory", true, false) as Button
	var tab_log := screen.find_child("SpiderTab_Logistics", true, false) as Button
	check(tab_inv != null and tab_log != null and _texts(screen).has("Trunk"),
		"spidertron opens on Inventory tab with Trunk and Logistics tab")
	if tab_log != null:
		tab_log.pressed.emit()
	await get_tree().process_frame
	var sp_on := _find_checkbox(screen, "Enable logistics")
	var sp_mv := _find_checkbox(screen, "Enable logistics while moving")
	var sp_tu := _find_checkbox(screen, "Trash unrequested")
	check(sp_on != null and sp_mv != null and sp_tu != null and _texts(screen).has("Trash slots"),
		"spidertron Logistics tab shows on/mv/tu checkboxes, sections, and trash slots")
	if sp_on != null:
		sp_on.button_pressed = false
	check(int(sent_one("set_chest_logistics").get("on", -1)) == 0, "spidertron Enable logistics sends on=0")
	if sp_mv != null:
		sp_mv.button_pressed = false
	check(int(sent_one("set_chest_logistics").get("mv", -1)) == 0, "spidertron Enable logistics while moving sends mv=0")
	if sp_tu != null:
		sp_tu.button_pressed = true
	check(int(sent_one("set_chest_logistics").get("tu", -1)) == 1, "spidertron Trash unrequested sends tu=1")

	# 2b. Roboport robot requests + "Open logistic network" jump to Networks window.
	var rig_script := GDScript.new()
	rig_script.source_code = "extends Node3D\nvar target: Node3D = null\n"
	rig_script.reload()
	var rp_script := GDScript.new()
	rp_script.source_code = "extends Node\nvar rig: Node3D = null\nvar avatar: Node3D = null\nvar cursor_item := \"\"\nvar cursor_tool := \"\"\n"
	rp_script.reload()
	var real_player = ui.player
	var rig_player: Node = rp_script.new()
	var world_holder := Node3D.new()
	add_child(world_holder)
	rig_player.rig = rig_script.new()
	rig_player.avatar = Node3D.new()
	world_holder.add_child(rig_player.rig)
	world_holder.add_child(rig_player.avatar)
	add_child(rig_player)
	ui.player = rig_player

	sent()
	gui.call("roboport", {
		"p": 23,
		"inv": {"robots": [["logistic-robot", 12]], "repair": []},
		"slots": {"robots": [["logistic-robot", 12], 0, 0, 0, 0, 0, 0], "repair": [0, 0, 0, 0, 0, 0, 0]},
		"lg": {"mode": "roboport", "net": {"id": 4, "name": "Main", "log": [10, 20], "con": [5, 8]}, "cell": {"sl": 12, "sc": 4, "ch": 2, "tc": 1}},
		"lc": {"tu": 0, "no_tu": 1, "on": 1, "in_net": 1, "sec": [{"i": 1, "g": "", "on": 1, "m": 1, "man": 1, "f": [["logistic-robot", "normal", 25, -1, "", -1]]}]},
	})
	await get_tree().process_frame
	var rp_texts := _texts(screen)
	var open_net_btn := screen.find_child("OpenNetwork", true, false) as Button
	check(rp_texts.has("Main") and rp_texts.has("Logistic: 10 / 20 · Construction: 5 / 8")
		and rp_texts.has("Stationed: 12 logistic, 4 construction · Charging: 2 (1 waiting)")
		and _find_checkbox(screen, "Trash unrequested") == null and open_net_btn != null,
		"roboport renders network header, cell stats, robot request sections, no Trash unrequested, and OpenNetwork")
	if open_net_btn != null:
		open_net_btn.pressed.emit()
	await get_tree().process_frame
	var lnet_asks := sent().filter(func(c: Dictionary) -> bool: return c.get("t") == "lnet" and int(c.get("id", 0)) == 4)
	check(not screen.visible and ui.networks.is_open() and ui.networks.selected == 4 and not lnet_asks.is_empty(),
		"Open logistic network closes roboport screen, jumps to L window on network 4, and requests lnet")
	ui.networks.open(false)
	await get_tree().process_frame

	# 2c. Ghost requester chest.
	screen.request(910, {"t": "open", "u": 910, "p": 1, "x": 0, "y": 0})
	sent()
	gui.call("container", {
		"p": 36, "gh": 1, "far": 1,
		"inv": {"chest": [], "trash": []}, "slots": {"chest": [], "trash": []},
		"lg": {"mode": "requester"},
		"lc": {"tu": 0, "rb": 1, "in_net": 0, "sec": [{"i": 1, "g": "", "on": 1, "m": 1, "man": 1, "f": [["iron-plate", "uncommon", 50, -1, "", -1, "≥"]]}]},
	})
	await get_tree().process_frame
	check(screen._title.text.begins_with("Ghost: ") and _texts(screen).has("Logistic requests")
		and not _texts(screen).has("Trash slots"),
		"ghost requester chest renders Ghost title and requests without trash slots")

	# 2d. Storage chest filter quality.
	sent()
	gui.call("container", {
		"p": 34,
		"inv": {"chest": []}, "slots": {"chest": [0, 0]},
		"lg": {"mode": "storage", "filter": "iron-plate", "filter_q": "rare", "net": {"id": 4}},
		"ql": ["normal", "uncommon", "rare"],
	})
	await get_tree().process_frame
	var sto_slots: Array = screen.find_children("*", "Button", true, false).filter(func(b): return b is Slot and (b as Slot).item == "iron-plate")
	var unc_btn := screen.find_children("*", "Button", true, false).filter(func(b): return (b as Button).tooltip_text == "Uncommon")
	check(sto_slots.size() >= 1 and (sto_slots[0] as Slot).quality == "rare" and unc_btn.size() >= 1,
		"storage chest filter slot shows rare quality and unlocked quality row")
	if not unc_btn.is_empty():
		(unc_btn[0] as Button).pressed.emit()
	var ssf := sent_one("set_storage_filter")
	check(str(ssf.get("item", "")) == "iron-plate" and str(ssf.get("q", "")) == "uncommon",
		"clicking quality button on storage chest sends set_storage_filter with q: %s" % [ssf])

	# 2e. Constant combinator group chips, multiplier, and signal quality.
	sent()
	gui.call("combinator", {
		"p": 35,
		"cb": {"enabled": true, "sections": [{"g": "Mall", "on": 1, "m": 2, "s": [["item", "iron-plate", 10, "rare"]]}]},
		"lgs": ["Mall", "Science"],
		"ql": ["normal", "uncommon", "rare"],
	})
	await get_tree().process_frame
	var cc_group_btn := screen.find_child("GroupButton", true, false) as Button
	var cc_editor := screen.find_child("GroupEditor", true, false) as Control
	var cc_mult := screen.find_child("SectionMultiplier", true, false) as LineEdit
	check(cc_group_btn != null and cc_editor != null and cc_mult != null and cc_mult.text == "2",
		"constant combinator shows GroupButton, GroupEditor, and SectionMultiplier")
	if cc_group_btn != null:
		cc_group_btn.pressed.emit()
	var sci_chip := _find_button(cc_editor, "Science") if cc_editor != null else null
	check(cc_editor != null and cc_editor.visible and sci_chip != null, "constant combinator GroupEditor shows logistic group chips")
	if sci_chip != null:
		sci_chip.pressed.emit()
	var cb_grp: Dictionary = sent_one("set_cb").get("cb", {})
	check(cb_grp.get("sections", [{}])[0].get("g") == "Science", "clicking group chip updates constant combinator section group")
	if cc_mult != null:
		cc_mult.text = "3.5"
		cc_mult.text_submitted.emit("3.5")
	var cb_mult: Dictionary = sent_one("set_cb").get("cb", {})
	check(is_equal_approx(float(cb_mult.get("sections", [{}])[0].get("m", 0)), 3.5),
		"editing constant combinator multiplier sends set_cb m=3.5")
	check(not cb_grp.get("sections", [{}])[0].has("s") and not cb_mult.get("sections", [{}])[0].has("s") and not cb_mult.has("signals"),
		"a section that joined a group sends no signals until the game's answer shows the group's: %s" % [cb_mult])
	gui.call("combinator", {
		"p": 35,
		"cb": {"enabled": true, "sections": [{"g": "Science", "on": 1, "m": 3.5, "s": [["item", "iron-plate", 10, "rare"]]}]},
		"lgs": ["Mall", "Science"],
		"ql": ["normal", "uncommon", "rare"],
	})
	await get_tree().process_frame

	var sig_grid := screen.find_child("Signals", true, false)
	var sig0: Slot = sig_grid.get_child(0) as Slot if sig_grid != null and sig_grid.get_child_count() > 0 else null
	check(sig0 != null and sig0.quality == "rare", "constant combinator signal slot renders rare quality")
	if sig0 != null:
		sig0.clicked.emit(MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	if ui.picker.is_open():
		ui.picker.close()
	var q_ed := screen.find_child("SignalQualityEditor", true, false) as Control
	var sig_unc := q_ed.find_children("*", "Button", true, false).filter(func(b): return (b as Button).tooltip_text == "Uncommon") if q_ed != null else []
	check(q_ed != null and q_ed.visible and not sig_unc.is_empty(), "clicking constant combinator signal opens SignalQualityEditor")
	if not sig_unc.is_empty():
		(sig_unc[0] as Button).pressed.emit()
	var cb_q: Dictionary = sent_one("set_cb").get("cb", {})
	var sig_out: Array = cb_q.get("sections", [{}])[0].get("s", [[]])[0]
	check(sig_out.size() >= 4 and str(sig_out[0]) == "item" and str(sig_out[1]) == "iron-plate"
		and int(sig_out[2]) == 10 and str(sig_out[3]) == "uncommon",
		"picking quality in SignalQualityEditor sends updated signal quality in set_cb: %s" % [cb_q])
	screen.close_local()

	# --- 3. Logistic Networks L window: rename, search, sub-tabs, quality, locate cycling ---
	sent()
	ui.networks.open_network(4)
	m.handle({"t": "lnets", "l": [[4, 1, "nauvis", [10, 12], [5, 6], 2, 1, 1, 2, 2560, 512, "Old Net"]]})
	m.handle({
		"t": "lnet", "id": 4, "found": 1, "log": [10, 12], "con": [5, 6],
		"ch": [3, 2],
		"members": [["roboport", 2], ["requester-chest", 2], ["storage-chest", 1]],
		"items": [["iron-plate", 100, "rare"], ["copper-cable", 50]],
		"req": [["iron-plate", 200, 100, "rare"], ["wood", 10, 0]],
		"transit": [["iron-plate", 25, "rare"]],
	})
	await get_tree().process_frame
	var ch_lbl := ui.networks.find_child("ChargingLabel", true, false) as Label
	check(ch_lbl != null and ch_lbl.visible and ch_lbl.text == "Charging: 3, waiting: 2",
		"L window displays charging and waiting counts")

	# Rename network
	var ren_btn := ui.networks.find_child("Rename", true, false) as Button
	var ren_field := ui.networks.find_child("RenameField", true, false) as LineEdit
	if ren_btn != null:
		ren_btn.pressed.emit()
	check(ren_field != null and ren_field.visible, "Rename button reveals RenameField")
	if ren_field != null:
		ren_field.text = "Base Alpha"
		ren_field.text_submitted.emit("Base Alpha")
	var ren_cmd := sent_one("set_lnet_name")
	check(int(ren_cmd.get("id", 0)) == 4 and str(ren_cmd.get("name", "")) == "Base Alpha",
		"RenameField submits set_lnet_name: %s" % [ren_cmd])

	# Search filtering on Contents tab
	var lnet_search := ui.networks.find_child("SearchBox", true, false) as LineEdit
	check(lnet_search != null, "L window has SearchBox")
	if lnet_search != null:
		lnet_search.text = "iron"
		lnet_search.text_changed.emit("iron")
	await get_tree().process_frame
	var first_item := ui.networks._items.get_child(0) as Slot
	var second_child: Node = ui.networks._items.get_child(1)
	check(first_item != null and first_item.item == "iron-plate" and first_item.quality == "rare"
		and not (second_child is Slot),
		"L window search filters Contents and keeps quality badge")
	if lnet_search != null:
		lnet_search.text = ""
		lnet_search.text_changed.emit("")
	await get_tree().process_frame

	# Requests & In transit sub-tabs
	var req_tab := ui.networks.find_child("RequestsTab", true, false) as Button
	var tr_tab := ui.networks.find_child("TransitTab", true, false) as Button
	if req_tab != null:
		req_tab.pressed.emit()
	await get_tree().process_frame
	var req_s0 := ui.networks._items.get_child(0) as Slot
	var req_s1 := ui.networks._items.get_child(1) as Slot
	check(req_s0 != null and req_s0.item == "iron-plate" and req_s0.quality == "rare" and req_s0.status_tint.a > 0.0
		and req_s1 != null and req_s1.item == "wood" and req_s1.status_tint.a == 0.0,
		"L window Requests tab tints missing requests and leaves fulfilled untinted")

	if tr_tab != null:
		tr_tab.pressed.emit()
	await get_tree().process_frame
	var tr_s0 := ui.networks._items.get_child(0) as Slot
	check(tr_s0 != null and tr_s0.item == "iron-plate" and tr_s0.count == 25 and tr_s0.quality == "rare",
		"L window In transit tab shows transit items and quality badge")

	# Click-to-locate + LocateBar cycling
	sent()
	if tr_s0 != null:
		tr_s0.clicked.emit(MOUSE_BUTTON_LEFT, false)
	var find_cmd := sent_one("lnet_find")
	check(int(find_cmd.get("id", 0)) == 4 and str(find_cmd.get("item", "")) == "iron-plate"
		and str(find_cmd.get("q", "")) == "rare" and str(find_cmd.get("role", "")) == "transit",
		"clicking item in L window sends lnet_find: %s" % [find_cmd])

	var jumped: Array = []
	var on_jump := func(at: Vector2, si: int) -> void: jumped.append([at, si])
	ui.networks.show_at.connect(on_jump)
	m.handle({"t": "lnet_locs", "id": 4, "si": 1, "l": [[512, 256, "requester-chest", 15], [1024, 512, "requester-chest", 10]]})
	await get_tree().process_frame
	var loc_bar := ui.networks.find_child("LocateBar", true, false) as Control
	var loc_cnt := ui.networks.find_child("LocCount", true, false) as Label
	var loc_next := ui.networks.find_child("LocNext", true, false) as Button
	var loc_prev := ui.networks.find_child("LocPrev", true, false) as Button
	check(loc_bar != null and loc_bar.visible and loc_cnt != null and loc_cnt.text == "1 / 2"
		and jumped == [[Vector2(2, 1), 1]], "lnet_locs shows LocateBar 1 / 2 and jumps to first entity")
	if loc_next != null:
		loc_next.pressed.emit()
	check(loc_cnt != null and loc_cnt.text == "2 / 2" and jumped.size() == 2 and jumped[1] == [Vector2(4, 2), 1],
		"LocNext cycles to 2 / 2")
	if loc_prev != null:
		loc_prev.pressed.emit()
	check(loc_cnt != null and loc_cnt.text == "1 / 2" and jumped.size() == 3 and jumped[2] == [Vector2(2, 1), 1],
		"LocPrev cycles back to 1 / 2")
	m.handle({"t": "lnet_locs", "id": 4, "si": 1, "l": {}})
	await get_tree().process_frame
	check(loc_cnt != null and loc_cnt.text == "0 / 0" and loc_prev != null and loc_prev.disabled and loc_next != null and loc_next.disabled,
		"empty {} lnet_locs shows 0 / 0 and disables cycling buttons")
	# The network shown merges away while it is being renamed: the name typed must not go to another one.
	ui.networks._start_rename()
	m.handle({"t": "lnets", "l": [[9, 1, "nauvis", [1, 1], [1, 1], 1, 0, 0, 0, 0, 0, ""]]})
	await get_tree().process_frame
	check(ui.networks.selected == 9 and not ui.networks._renaming and loc_bar != null and not loc_bar.visible,
		"a network that is gone takes its rename and found places with it")
	ui.networks.show_at.disconnect(on_jump)
	ui.networks.open(false)
	await get_tree().process_frame
	ui.player = real_player
	rig_player.queue_free()
	world_holder.queue_free()

	# --- 4. --logistic-status=off switch fallback ---
	Switches.set_test_args(PackedStringArray(["--logistic-status=off"]))
	check(not Switches.on("--logistic-status", true), "--logistic-status=off disables logistic status tint switch")
	var test_slot := Slot.new()
	test_slot.custom_minimum_size = Vector2(40, 40)
	test_slot.size = Vector2(40, 40)
	test_slot.set_logistic_state(-1, Color(1.0, 0.0, 0.0, 1.0))
	add_child(test_slot)
	await get_tree().process_frame
	Switches.set_test_args(PackedStringArray(["--logistic-status=on"]))
	check(Switches.on("--logistic-status", true), "--logistic-status=on re-enables logistic status tint switch")
	test_slot.queue_redraw()
	await get_tree().process_frame
	Switches.reset_cache()
	test_slot.queue_free()

	# --- 5. Edge cases: empty Lua {} dicts & malformed/missing arrays handled cleanly ---
	m.handle({"t": "clog", "on": 1, "trash": 0, "l": {}, "sec": {}, "lgs": {}, "del": {}, "pick": {}})
	m.handle({"t": "lnet", "id": 4, "found": 1, "log": {}, "con": {}, "items": {}, "members": {}, "req": {}, "transit": {}, "ch": {}})
	check(m.char_sections is Array and (m.char_sections as Array).is_empty()
		and m.char_deliver.is_empty() and m.char_pickup.is_empty() and m.logistic_groups.is_empty()
		and m.lnet[4]["items"] is Array and (m.lnet[4]["items"] as Array).is_empty()
		and m.lnet[4]["members"] is Array and m.lnet[4]["req"] is Array and m.lnet[4]["transit"] is Array,
		"empty Lua {} tables in clog and lnet convert cleanly to empty Arrays")
	# Malformed/non-array payloads do not crash Wire.array or UI screens.
	check(Wire.array("bad").is_empty() and Wire.array(123).is_empty() and Wire.array(null).is_empty(),
		"Wire.array safely rejects malformed non-array values")
	m.handle({"t": "lnet", "id": 4, "found": 1, "log": "bad", "con": null, "items": [123, ["iron-plate"]],
		"members": ["bad"], "req": [["only-one"]], "transit": [null], "ch": [1]})
	ui.networks._refresh_details()
	screen.request(910, {"t": "open", "u": 910, "p": 1, "x": 0, "y": 0})
	gui.call("container", {"p": 36, "inv": {}, "slots": {}, "lg": {"mode": "requester"},
		"lc": {"tu": 0, "rb": 0, "sec": {}, "del": "bad", "pick": null}})
	await get_tree().process_frame
	check(screen.is_open(), "malformed/empty lc and lnet payloads render cleanly without crash")
	screen.close_local()

	await _machine_windows_parity(ui, screen, m)

	# Restore shared test state.
	ui.close_all()
	screen.protos = old_protos
	m.planners.qualities = had_quals
	m.lnet.erase(4)
	m.lnets.clear()
	m.handle({"t": "clog", "on": 1, "trash": 0, "l": []})
	sent()


## Machine-window parity checks (gem-ui-machines): title bar Factoriopedia/search, red uncraftable/non-quality
## recipes, empty mining drill productivity bar, vehicle trunk empty rows & blue filter tint, tank third-column
## logistics panel, asteroid collector red X limit bar, preview pipe arrows & spawner health pips, and floating
## Factorio logistic group / request popups.
func _machine_windows_parity(ui, screen: MachineScreen, m) -> void:
	var mp := _logic_protos()
	mp.add_entities([
		[40, "assembling-machine-1", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 120, 120, 120, 3, 3],
		[41, "electric-mining-drill", "mining-drill", -1.5, -1.5, 1.5, 1.5, 120, 120, 120, 3, 3],
		[42, "asteroid-collector", "asteroid-collector", -1.5, -1.5, 1.5, 1.5, 120, 120, 120, 3, 3],
		[43, "captive-biter-spawner", "assembling-machine", -2.5, -2.5, 2.5, 2.5, 120, 120, 120, 5, 5],
	])
	screen.protos = mp
	var open_gui := func(kind: String, extra: Dictionary) -> void:
		var msg := {"t": "gui", "u": 920, "p": 40, "kind": kind, "inv": {}}
		msg.merge(extra, true)
		screen.request(920, {"t": "open", "u": 920, "p": int(msg["p"]), "x": 0, "y": 0})
		screen.handle(msg)

	# 1. Title bar Factoriopedia & Search buttons + highlighting across machine & character inventory.
	var pedia_calls: Array = []
	var old_pedia: Callable = screen.open_pedia
	screen.open_pedia = func(pname: String) -> void: pedia_calls.append(pname)
	m.handle({"t": "slots", "l": {"main": [["iron-plate", 50], ["coal", 20], 0]}})
	open_gui.call("crafter", {"p": 40, "recipe": "iron-gear-wheel",
		"inv": {"input": [["iron-plate", 10]], "output": [["iron-gear-wheel", 5]]},
		"slots": {"input": [["iron-plate", 10], 0], "output": [["iron-gear-wheel", 5]]},
		"rl": ["iron-gear-wheel", "heavy-oil-cracking", "rocket-part"],
		"ru": ["heavy-oil-cracking"], "rnq": ["rocket-part"],
		"ql": ["normal", "rare"]})
	await get_tree().process_frame
	var pedia_btn := screen.find_child("PediaButton", true, false) as Button
	var search_btn := screen.find_child("SearchButton", true, false) as Button
	var search_box := screen.find_child("EntitySearch", true, false) as LineEdit
	check(pedia_btn != null and pedia_btn.visible and search_btn != null and search_btn.visible
		and search_box != null and not search_box.visible,
		"entity window title bar has PediaButton and SearchButton with inline EntitySearch hidden")
	if pedia_btn != null:
		pedia_btn.pressed.emit()
	check(pedia_calls == ["assembling-machine-1"], "clicking PediaButton opens Factoriopedia on open entity: %s" % [pedia_calls])
	screen.open_pedia = old_pedia
	if search_btn != null:
		search_btn.pressed.emit()
	check(search_box != null and search_box.visible, "clicking SearchButton reveals EntitySearch")
	if search_box != null:
		search_box.text = "plate"
		search_box.text_changed.emit("plate")
	await get_tree().process_frame
	var m_iron := _slot_with(screen, "iron-plate")
	var m_gear := _slot_with(screen, "iron-gear-wheel")
	var c_iron := _slot_with(ui.window._grid, "iron-plate")
	var c_coal := _slot_with(ui.window._grid, "coal")
	check(m_iron != null and m_iron.search_state == 1 and m_gear != null and m_gear.search_state == -1
		and c_iron != null and c_iron.search_state == 1 and c_coal != null and c_coal.search_state == -1,
		"EntitySearch highlights matching slots and dims non-matching slots in both machine and character inventory (%s/%s/%s/%s)" % [
			m_iron.search_state if m_iron != null else -9, m_gear.search_state if m_gear != null else -9,
			c_iron.search_state if c_iron != null else -9, c_coal.search_state if c_coal != null else -9])
	var esc := InputEventKey.new()
	esc.physical_keycode = KEY_ESCAPE
	esc.keycode = KEY_ESCAPE
	esc.pressed = true
	if search_box != null:
		search_box.gui_input.emit(esc)
	await get_tree().process_frame
	check(search_box != null and search_box.text == "" and m_iron != null and m_iron.search_state == 0
		and c_coal != null and c_coal.search_state == 0,
		"Esc clears EntitySearch and restores slot highlights")
	if search_box != null:
		search_box.gui_input.emit(esc)
	check(search_box != null and not search_box.visible, "second Esc hides EntitySearch")

	# 2. Red tint on uncraftable (`ru`) and non-quality (`rnq`) recipes in the recipe chooser.
	screen._picking = true
	screen._pick_quality = "normal"
	screen._rebuild_now()
	await get_tree().process_frame
	var gear_slot := _slot_with(screen, "iron-gear-wheel")
	var oil_slot := _slot_with(screen, "heavy-oil-cracking")
	var rocket_slot := _slot_with(screen, "rocket-part")
	check(gear_slot != null and gear_slot.theme_type_variation != "FRedSlotButton"
		and oil_slot != null and oil_slot.theme_type_variation == "FRedSlotButton" and oil_slot.ghost
		and rocket_slot != null and rocket_slot.theme_type_variation != "FRedSlotButton",
		"recipe chooser tints uncraftable (ru) recipes red and leaves normal craftable recipes untinted")
	sent()
	if oil_slot != null:
		oil_slot.clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(sent_one("recipe").is_empty(), "clicking a red uncraftable recipe refuses to send recipe")
	screen._pick_quality = "rare"
	screen._rebuild_now()
	await get_tree().process_frame
	var rocket_rare := _slot_with(screen, "rocket-part")
	check(rocket_rare != null and rocket_rare.theme_type_variation == "FRedSlotButton",
		"non-quality recipe (rnq) turns red when a non-normal quality is selected")
	sent()
	if rocket_rare != null:
		rocket_rare.clicked.emit(MOUSE_BUTTON_LEFT, false)
	check(sent_one("recipe").is_empty(), "clicking a red non-quality recipe refuses to send recipe")
	screen._picking = false
	screen._pick_quality = "normal"

	# 3. Empty productivity bar on mining drills.
	var old_techs: Dictionary = m.techs.duplicate(true)
	m.techs.clear()
	open_gui.call("other", {"p": 41, "mp": 250})
	await get_tree().process_frame
	check(screen.find_child("BonusBar", true, false) == null,
		"mining drill omits BonusBar when no productivity bonus or research exists")
	open_gui.call("other", {"p": 41, "mp": 250, "pb": 0, "bp": 0})
	await get_tree().process_frame
	check(screen.find_child("BonusBar", true, false) != null,
		"mining drill shows empty BonusBar when bridge sends pb=0")
	m.techs["mining-productivity-1"] = {"state": 2}
	open_gui.call("other", {"p": 41, "mp": 250})
	await get_tree().process_frame
	check(screen.find_child("BonusBar", true, false) != null,
		"mining drill shows empty BonusBar when mining-productivity tech is researched")
	m.techs = old_techs

	# 4. Vehicle trunk empty rows, partial-row padding & blue filter tint.
	open_gui.call("vehicle", {"p": 20, "inv": {"fuel": [], "trunk": [["coal", 5]], "car_ammo": []},
		"slots": {"fuel": [0], "car_ammo": [0], "trunk": [0, ["coal", 5], 0, 0, 0]},
		"guns": ["vehicle-machine-gun"], "wfl": [[2, "coal"]]})
	await get_tree().process_frame
	var empty_rows := screen.find_child("TrunkEmptyRows", true, false) as Control
	var coal_trunk := _slot_with(screen, "coal")
	check(empty_rows != null and coal_trunk != null and coal_trunk.filtered and coal_trunk.filter_item == "coal",
		"car trunk renders TrunkEmptyRows and filtered slots keep blue filtered tint when occupied")

	# 5. Tank third-column Vehicle logistics panel + 8. Floating GroupEditor and RequestEditor popups.
	open_gui.call("vehicle", {"p": 28, "inv": {"fuel": [], "trunk": [], "car_ammo": [], "trash": []},
		"slots": {"fuel": [0], "car_ammo": [0, 0, 0], "trunk": [0, 0, 0, 0], "trash": [0, 0]},
		"guns": ["tank-cannon", "tank-machine-gun", "tank-flamethrower"], "veh": {"grid": 1},
		"lgs": ["Supply"], "lgd": {"Supply": [2, ["iron-plate", "coal"]]},
		"lc": {"on": 1, "tu": 0, "in_net": 1, "sec": [{"i": 1, "g": "", "on": 1, "m": 1, "man": 1, "f": [["iron-plate", "normal", 100, -1, "=", -1]]}]}})
	await get_tree().process_frame
	var v_log := screen.find_child("VehicleLogistics", true, false) as Control
	check(v_log != null and screen.find_child("SpiderTab_Logistics", true, false) == null
		and _texts(v_log).has("Vehicle logistics"),
		"tank shows third VehicleLogistics column beside trunk instead of spidertron tabs")
	var en_cb := _find_checkbox(v_log, "Enable logistics")
	var tu_cb := _find_checkbox(v_log, "Trash unrequested")
	sent()
	if en_cb != null:
		en_cb.button_pressed = false
	check(int(sent_one("set_chest_logistics").get("on", -1)) == 0, "tank Enable logistics sends set_chest_logistics on=0")
	if tu_cb != null:
		tu_cb.button_pressed = true
	check(int(sent_one("set_chest_logistics").get("tu", -1)) == 1, "tank Trash unrequested sends set_chest_logistics tu=1")

	# Floating GroupEditor popup (Factorio "Select a logistic group")
	var grp_btn := v_log.find_child("GroupButton", true, false) as Button
	if grp_btn != null:
		grp_btn.pressed.emit()
	await get_tree().process_frame
	var grp_pop := screen.find_child("GroupEditor", true, false) as Control
	check(grp_pop != null and grp_pop.visible and grp_pop.top_level
		and _texts(grp_pop).has("Select a logistic group") and _texts(grp_pop).has("[2]")
		and screen._editing(),
		"GroupEditor opens as a floating Factorio popup with title, member count [2], and pauses rebuilds")
	var supply_btn := _find_button(grp_pop, "Supply") if grp_pop != null else null
	sent()
	if supply_btn != null:
		supply_btn.pressed.emit()
	await get_tree().process_frame
	var sec_cmd := sent_one("set_section")
	check(str(sec_cmd.get("g", "")) == "Supply" and grp_pop != null and not grp_pop.visible,
		"clicking Supply in GroupEditor sends set_section g=Supply and closes popup: %s" % [sec_cmd])

	# Floating RequestEditor popup (Factorio "Set request")
	var req_slot := _slot_with(v_log, "iron-plate")
	if req_slot != null:
		req_slot.clicked.emit(MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	var req_pop := screen.find_child("RequestEditor", true, false) as Control
	var req_close := req_pop.find_child("CloseRequest", true, false) as Button if req_pop != null else null
	check(req_pop != null and req_pop.visible and req_pop.top_level
		and _texts(req_pop).has("Set request") and _texts(req_pop).has("Auto-trash (0–0)")
		and req_close != null and screen._editing(),
		"RequestEditor opens as a floating Factorio popup titled Set request with Auto-trash and close button")
	if req_close != null:
		req_close.pressed.emit()
	await get_tree().process_frame
	check(req_pop != null and not req_pop.visible, "CloseRequest hides floating RequestEditor")

	# 6. Asteroid collector red X limit bar.
	var col_slots: Array = []
	for _i in 20:
		col_slots.append(0)
	open_gui.call("collector", {"p": 42, "inv": {"output": []}, "slots": {"output": col_slots},
		"bar": 20, "col": {"n": 3, "f": ["", "", ""]}})
	await get_tree().process_frame
	var lim_btn := screen.find_child("LimitButton", true, false) as Slot
	check(lim_btn != null, "asteroid collector shows red X LimitButton")
	sent()
	if lim_btn != null:
		lim_btn.clicked.emit(MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	var is_out_slot := func(n: Node) -> bool:
		return n is Slot and (n as Slot).name != "LimitButton" and (n as Slot).tip_title != "Asteroid chunk"
	var out_slots: Array = _all_buttons(screen).filter(is_out_slot)
	if out_slots.size() >= 12:
		(out_slots[10] as Slot).clicked.emit(MOUSE_BUTTON_LEFT, false)
	var bar_cmd := sent_one("set_bar")
	check(not bar_cmd.is_empty() and int(bar_cmd.get("n", 0)) > 0, "clicking a collector output slot after LimitButton sends set_bar: %s" % [bar_cmd])
	open_gui.call("collector", {"p": 42, "inv": {"output": []}, "slots": {"output": col_slots},
		"bar": 5, "col": {"n": 3, "f": ["", "", ""]}})
	await get_tree().process_frame
	var blocked_count := 0
	for s_node in _all_buttons(screen):
		if s_node is Slot and (s_node as Slot).blocked:
			blocked_count += 1
	check(blocked_count == 15, "collector bar=5 marks the remaining 15 slots blocked (got %d)" % blocked_count)

	# 7. Preview pipe connection arrows & captive biter spawner health pips.
	var old_eprops: Dictionary = m.eprops.duplicate(true)
	m.eprops[40] = {"x": {"fb": [[0, -1, 0, "i"], [0, 1, 8, "o"]]}}
	open_gui.call("crafter", {"p": 40, "recipe": "heavy-oil-cracking",
		"rd": {"i": [["fluid", "water", 30]], "o": [["fluid", "light-oil", 30]]},
		"inv": {}, "slots": {"input": [0], "output": [0]}})
	await get_tree().process_frame
	var pa: Array = screen._preview.get_meta("pipe_arrows", []) if screen._preview != null else []
	check(pa.size() == 2, "assembler preview stores pipe connection arrows from eprops (got %d)" % pa.size())
	m.eprops = old_eprops

	open_gui.call("crafter", {"p": 43, "recipe": "biter-egg", "fixed": 1, "hp": [210, 350],
		"inv": {"input": [], "output": []}, "slots": {"input": [0], "output": [0]}})
	await get_tree().process_frame
	var hp_bar := screen._preview.find_child("PreviewHealth", true, false) as Control if screen._preview != null else null
	check(hp_bar != null and hp_bar.visible and int(hp_bar.get("hp")) == 210 and int(hp_bar.get("max_hp")) == 350,
		"captive biter spawner preview shows segmented PreviewHealth pips at 210/350")
	screen.handle({"t": "gui", "u": 920, "p": 43, "kind": "crafter", "recipe": "biter-egg", "fixed": 1, "hp": [350, 350],
		"inv": {"input": [], "output": []}, "slots": {"input": [0], "output": [0]}})
	await get_tree().process_frame
	var hp_bar2 := screen._preview.find_child("PreviewHealth", true, false) as Control if screen._preview != null else null
	check(hp_bar2 != null and int(hp_bar2.get("hp")) == 350 and int(hp_bar2.get("max_hp")) == 350,
		"PreviewHealth updates live on incoming gui hp packets")

	screen.close_local()




## S5 / S6 (TRAIN-GAPS): a train waiting at its stop. The current record's wait conditions go green as
## the bridge says they are fulfilled (`tr.wp`), the partly fulfilled colour filling them on the way,
## the station bar's strip by Factorio's AND / OR, updated in place; the status line says what the
## train does in Factorio's words with the distance left; the stop's cards too.
func _wait_progress(screen: MachineScreen) -> void:
	const TrainWindowScript := preload("res://scripts/ui/factorio/train_window.gd")
	var t_or := {"type": "time", "compare_type": "or", "ticks": 600}
	var t_and := {"type": "time", "compare_type": "and", "ticks": 600}
	var dnf := [ScheduleEditor.overall([t_or, t_and], [1000, -1]), ScheduleEditor.overall([t_or, t_or], [1000, -1]),
		ScheduleEditor.overall([t_or, t_and, t_or], [300, 800, 600]), ScheduleEditor.overall([t_and, t_or], [200, 400]),
		ScheduleEditor.overall([t_or, t_or], [200, -1]), ScheduleEditor.overall([], [])]
	check(dnf == [-1.0, 1.0, 0.6, 0.4, -1.0, -1.0],
		"the wait's progress by AND / OR: AND binds tighter, a group goes as its least, the wait as its best group; unknown stays unknown: %s" % [dnf])
	var waits := [{"type": "time", "compare_type": "or", "ticks": 600},
		{"type": "item_count", "compare_type": "and", "condition": {"first_signal": {"type": "item", "name": "iron-plate"}, "comparator": ">", "constant": 10}},
		{"type": "inactivity", "compare_type": "or", "ticks": 300}, {"type": "passenger_present", "compare_type": "or"}]
	var sched := {"current": 2, "group": "", "records": [{"station": "Copper", "wait_conditions": [{"type": "time", "compare_type": "or", "ticks": 60}]},
		{"station": "Iron", "wait_conditions": waits}], "interrupts": []}
	var tr := {"id": 1, "state": "wait_station", "manual": 0, "station": "Iron", "dest": "", "speed": 0, "stops": ["Copper", "Iron"],
		"sched": sched, "wp": [500, 1000, 1000, 0]}
	screen.handle({"t": "gui", "u": 900, "p": 14, "kind": "train", "inv": {}, "status": "waiting_at_stop", "tr": tr})
	await get_tree().process_frame
	var frames: Array = []
	for i in 4:
		frames.append(screen.find_child("Wait%d" % (i + 1), true, false))
	var bar := screen.find_child("StopRow2", true, false) as Control
	var looks: Array = frames.map(func(f) -> String: return (f as PanelContainer).theme_type_variation if f is PanelContainer else "")
	check(looks == ["FShallowFrame", "FFulfilledCondition", "FFulfilledCondition", "FShallowFrame"]
		and frames[1].has_meta("grip") and frames[1].has_meta("delete")
		and is_equal_approx(float(frames[0].get_meta("progress", -1.0)), 0.5)
		and (frames[1].get_meta("grip") as PanelContainer).theme_type_variation == "FFulfilledDraggable"
		and (frames[1].get_meta("delete") as Button).has_theme_stylebox_override("normal")
		and bar != null and is_equal_approx(float(bar.get_meta("progress", -1.0)), 1.0),
		"S5: the current stop's fulfilled conditions are green (with their drag space and ×), a half-passed time half filled, the bar's strip full by AND / OR: %s" % [looks])
	var state := screen.find_child("TrainState", true, false) as RichTextLabel
	check(state != null and state.get_parsed_text() == "Waiting at Iron" and screen.find_child("Wait1", true, false) != null
		and screen.find_children("Wait*", "PanelContainer", true, false).size() == 4,
		"S6: the status line says what the train does (Waiting at Iron); only the current stop's conditions are coloured: %s"
		% [state.get_parsed_text() if state != null else null])
	var later := tr.duplicate(true)
	later["wp"] = [500, 1000, 200, 0]
	screen.handle({"t": "gui", "u": 900, "p": 14, "kind": "train", "inv": {}, "status": "waiting_at_stop", "tr": later})
	await get_tree().process_frame
	check(frames[2] is PanelContainer and screen.find_child("Wait3", true, false) == frames[2]
		and (frames[2] as PanelContainer).theme_type_variation == "FShallowFrame"
		and is_equal_approx(float(frames[2].get_meta("progress", -1.0)), 0.2) and bar != null and is_equal_approx(float(bar.get_meta("progress", -1.0)), 0.5),
		"and follows the bridge's progress in place, without rebuilding the window")
	var heading := {"id": 1, "state": "on_the_path", "manual": 0, "station": "", "dest": "Copper", "speed": 200, "stops": ["Copper", "Iron"],
		"sched": {"current": 1, "group": "", "records": sched["records"], "interrupts": []}, "dist": 321}
	screen.handle({"t": "gui", "u": 900, "p": 14, "kind": "train", "inv": {}, "status": "working", "tr": heading})
	await get_tree().process_frame
	state = screen.find_child("TrainState", true, false) as RichTextLabel
	var first_text := state.get_parsed_text() if state != null else ""
	var nearer := heading.duplicate(true)
	nearer["dist"] = 300
	screen.handle({"t": "gui", "u": 900, "p": 14, "kind": "train", "inv": {}, "status": "working", "tr": nearer})
	await get_tree().process_frame
	check(first_text == "Heading to Copper [321m]" and screen.find_child("TrainState", true, false) == state
		and state.get_parsed_text() == "Heading to Copper [300m]"
		and (screen.find_child("Wait1", true, false) as PanelContainer).theme_type_variation == "FShallowFrame",
		"S6: heading somewhere, Factorio's \"Heading to X [N m]\", the distance kept up in place; no progress on the way: %s / %s"
		% [first_text, state.get_parsed_text() if state != null else null])
	TrainWindowScript.stop_tab = "on_the_way"
	screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "stop", "inv": {}, "stop": {"name": "Iron", "limit": -1, "count": 1, "pri": 50,
		"train": 0, "trs": [[4, "on_the_path", 1, 700, 57, "Iron"]]}})
	await get_tree().process_frame
	var card := screen.find_child("Train4", true, false)
	var card_state = card.find_child("State", true, false) if card != null else null
	check(card_state is RichTextLabel and (card_state as RichTextLabel).get_parsed_text() == "Heading to Iron [57m]",
		"S6: a stop's train cards say Heading to X [N m] too: %s" % [(card_state as RichTextLabel).get_parsed_text() if card_state is RichTextLabel else card_state])

## O1, O2: the train overview's lists as Factorio's: the Trains tab by route ("Coal Base → Coal Mine
## [2]", "[Empty]", "Manual mode", no "All trains" row) and the Stations tab from the mod's `tsl`.
func _trains_overview_lists(ui, m) -> void:
	var tw = ui.trains_window
	sent()
	tw.open(true)
	var asked := sent()
	check(asked.any(func(c: Dictionary) -> bool: return c.get("t") == "trains_list") and asked.any(func(c: Dictionary) -> bool: return c.get("t") == "stations_list"),
		"O2: the overview asks for the trains and the stations (stations_list): %s" % [asked])
	tw.show_tab("Trains")
	m.handle({"t": "trl", "part": 1, "parts": 1, "l": [
		[1, "on_the_path", 0, "Coal Mine", "", 3, 700, 0, 0, 1, 0, [], [], -1, ["Coal Base", "Coal Mine"], 2],
		[2, "wait_station", 0, "Coal Base", "", 3, 710, 0, 0, 1, 0, [], [], -1, ["Coal Base", "Coal Mine"], 2],
		[3, "no_schedule", 0, "", "", 1, 720, 0, 0, 1, 0, [], [], -1, {}, 0],
		[4, "manual_control", 1, "", "", 1, 730, 0, 0, 1, 0, [], [], -1, ["Coal Base"], 1],
		[5, "on_the_path", 0, "A", "", 1, 740, 0, 0, 1, 0, [], [], -1, ["A", "B"], 5]]})
	await get_tree().process_frame
	var rows: Array = tw._list.get_children().filter(func(r: Node) -> bool: return str(r.name).begins_with("Route_"))
	var names: Array = rows.map(func(r: Node) -> String: return str(r.name))
	check(names == ["Route_A → B → …", "Route_Coal Base → Coal Mine", "Route_[Empty]", "Route_Manual mode"],
		"O1: the Trains tab lists the routes (stops joined by arrows, … where cut short), then [Empty] and Manual mode: %s" % [names])
	var coal: Node = tw.find_child("Route_Coal Base → Coal Mine", true, false)
	var count: Label = coal.find_child("Count", true, false) if coal != null else null
	check(count != null and count.text == "[2]" and count.get_theme_color("font_color") == Color8(34, 181, 255)
		and not _texts(tw._list).any(func(t: String) -> bool: return t.begins_with("All trains")),
		"O1: a route's row has how many trains share it, \"[2]\" in Factorio's remark blue; no All trains row")
	check(tw._grid.find_child("Train3", false, false) != null and tw._grid.find_child("Train4", false, false) != null,
		"O1: no route chosen: every train's card")
	if coal != null:
		(coal as Button).pressed.emit()
	await get_tree().process_frame
	check(tw.filter == "Coal Base → Coal Mine" and tw._grid.find_child("Train1", false, false) != null and tw._grid.find_child("Train2", false, false) != null
		and tw._grid.find_child("Train3", false, false) == null and tw._grid.find_child("Train4", false, false) == null,
		"O1: choosing a route shows its trains")
	coal = tw.find_child("Route_Coal Base → Coal Mine", true, false)
	if coal != null:
		(coal as Button).pressed.emit()
	await get_tree().process_frame
	check(tw.filter == "" and tw._grid.find_child("Train3", false, false) != null, "O1: clicking the chosen route again shows every train")
	check(tw.route_text({"manual": false, "route": ["[item=coal] Coal"], "route_n": 1}) == "[item=coal] Coal"
		and tw.route_text({"manual": false, "route": [], "route_n": 0}) == "[Empty]" and tw.route_text({"manual": true, "route": [], "route_n": 0}) == "Manual mode",
		"O1: route_text in Factorio's words")
	tw.search = "coal mine"
	tw._rebuild()
	names = tw._list.get_children().filter(func(r: Node) -> bool: return str(r.name).begins_with("Route_")).map(func(r: Node) -> String: return str(r.name))
	check(names == ["Route_Coal Base → Coal Mine"], "O1: the search finds a route by its stops: %s" % [names])
	tw.search = ""
	# O2: the Stations tab from `tsl`: per name its stops, trains, limits and circuit flags, on the shown surface.
	tw.surface = 1
	m.handle({"t": "tsl", "part": 1, "parts": 1, "l": [[1, "Coal Base", 2, 1, 3, 1, 1, 0], [1, "Coal Mine", 1, 1, -1, 1, 0, 1],
		[2, "Elsewhere", 1, 0, -1, 1, 0, 0]]})
	tw.show_tab("Stations")
	await get_tree().process_frame
	var base: Node = tw._grid.find_child("Station_Coal Base", false, false)
	var mine: Node = tw._grid.find_child("Station_Coal Mine", false, false)
	var base_row: Node = tw._list.find_child("List_Coal Base", false, false)
	check(base != null and mine != null and tw._grid.find_child("Station_Elsewhere", false, false) == null
		and (tw._tab_buttons["Stations"] as Button).text == "Stations  2"
		and base_row != null and (base_row.find_child("Count", true, false) as Label).text == "[2]",
		"O2: the Stations tab lists the shown surface's stations by name, \"[2]\" stops, from tsl")
	var base_trains: Label = base.find_child("Trains", true, false) if base != null else null
	var mine_trains: Label = mine.find_child("Trains", true, false) if mine != null else null
	var limit_icon: Control = base.find_child("CircuitLimit", true, false) if base != null else null
	var off_icon: Control = mine.find_child("CircuitDisabled", true, false) if mine != null else null
	check(base_trains != null and base_trains.text == "Trains: 1 / 3" and mine_trains != null and mine_trains.text == "Trains: 1",
		"O2: a station card says \"Trains: n / limit\" (no limit anywhere: the trains alone)")
	check(limit_icon != null and limit_icon.tooltip_text == "Train limit set by circuit network." and off_icon != null
		and off_icon.tooltip_text == "Train stop disabled by circuit network."
		and base.find_child("CircuitDisabled", true, false) == null and mine.find_child("CircuitLimit", true, false) == null,
		"O2: the circuit network's limit and disabled icons with Factorio's tooltips")
	var note: Label = base.find_child("LimitNote", true, false) if base != null else null
	check(note != null and note.text == "(Note: Some stops do not have a train limit set)" and mine.find_child("LimitNote", true, false) == null,
		"O2: Factorio's limit note where only some of the stops have a limit")
	if base != null:
		(base as Button).pressed.emit()
	await get_tree().process_frame
	check(tw.filter == "Coal Base" and tw._grid.find_child("Train2", false, false) != null and tw._grid.find_child("Train1", false, false) == null,
		"O2: a station's card shows its trains")
	# --trains-overview=old: All and the stations, as before.
	Switches.set_test_args(PackedStringArray(["--trains-overview=old"]))
	tw.show_tab("Trains")
	await get_tree().process_frame
	check(_texts(tw._list).has("All trains (5)") and tw._list.find_child("Route_Coal Base → Coal Mine", false, false) == null,
		"--trains-overview=old lists All and the stations, as before")
	Switches.reset_cache()
	tw.surface = -1
	tw.show_tab("Trains")
	m.stations_overview.clear()
	m.stations_known = false


## v032-open-sounds: a machine window plays its entity's open sound when the bridge's answer opens it, not on the
## request (a refused open, "Out of reach", never opens: nothing plays), not again on its updates; opening another
## from an open window plays only the new one's open; closing plays the open one's close; a ghost's window the
## entity-ghost's own. The files are the test's tones as add-on files (open_sounds_test.gd plays them on the UI bus).
func _open_sounds(hud: Hud) -> void:
	var screen: MachineScreen = hud.screen
	var dir := ProjectSettings.globalize_path("user://open-sounds-ui")
	DirAccess.make_dir_recursive_absolute(dir)
	var paths := ["base/sound/wooden-chest-open.ogg", "base/sound/wooden-chest-close.ogg", "core/sound/machine-gui-open.ogg",
		"core/sound/machine-gui-close.ogg", "base/sound/open-close/ghost-entity-open.ogg", "base/sound/open-close/ghost-entity-close.ogg"]
	for p: String in paths:
		var file := dir.path_join(p.replace("/", "_"))
		var f := FileAccess.open(file, FileAccess.WRITE)
		f.store_buffer(OpenSoundTones.bytes(OpenSoundTones.SHORT))
		f.close()
		SoundBank.register_file(p, file)
	OpenSounds.take_eprops({"t": "eprops", "l": [[1, 0, 0, 0, {"os": ["base/sound/wooden-chest-open", 60], "cs": ["base/sound/wooden-chest-close", 60]}]],
		"ou": [["core/sound/machine-gui-open", 50], ["core/sound/machine-gui-close", 29]],
		"og": [["base/sound/open-close/ghost-entity-open", 70], ["base/sound/open-close/ghost-entity-close", 70]]})
	screen.close_local()
	OpenSounds.last = []
	screen.request(910, {"t": "open", "u": 910, "p": 1, "x": 0, "y": 0})
	sent()
	await get_tree().process_frame
	check(OpenSounds.last.is_empty() and not screen.visible, "open sounds: nothing on the request, nor while the bridge refuses it")
	var gui := {"t": "gui", "u": 910, "p": 1, "kind": "container", "inv": {"chest": []}}
	screen.handle(gui)
	check(OpenSounds.last == ["base/sound/wooden-chest-open.ogg", 0.6, "UI"], "open sounds: the chest's own as its window opens: %s" % [OpenSounds.last])
	OpenSounds.last = []
	screen.handle(gui)
	check(OpenSounds.last.is_empty(), "open sounds: not again on the window's updates")
	screen.request(911, {"t": "open", "u": 911, "p": 2, "x": 0, "y": 0})
	sent()
	check(OpenSounds.last.is_empty(), "open sounds: opening another from an open window plays no close")
	screen.handle({"t": "gui", "u": 911, "p": 2, "kind": "container", "inv": {"chest": []}})
	check(OpenSounds.last == ["core/sound/machine-gui-open.ogg", 0.5, "UI"], "open sounds: one without its own plays machine_gui_open: %s" % [OpenSounds.last])
	screen.close()
	sent()
	check(OpenSounds.last == ["core/sound/machine-gui-close.ogg", 0.29, "UI"] and not screen.visible, "open sounds: closing plays the open one's close: %s" % [OpenSounds.last])
	OpenSounds.last = []
	screen.close()
	sent()
	check(OpenSounds.last.is_empty(), "open sounds: closing a closed window plays nothing")
	screen.request(912, {"t": "open", "u": 912, "p": 1, "x": 0, "y": 0})
	sent()
	screen.handle({"t": "gui", "u": 912, "p": 1, "gh": 1, "kind": "container", "inv": {"chest": []}})
	check(OpenSounds.last == ["base/sound/open-close/ghost-entity-open.ogg", 0.7, "UI"], "open sounds: a ghost's window plays the entity-ghost's open: %s" % [OpenSounds.last])
	screen.handle({"t": "gui", "u": 912, "closed": true})
	check(OpenSounds.last == ["base/sound/open-close/ghost-entity-close.ogg", 0.7, "UI"], "open sounds: the bridge closing it plays its close: %s" % [OpenSounds.last])
	for p: String in paths:
		SoundBank.register_file(p, "")
	OpenSounds.take_eprops({"t": "eprops", "l": []})
	OpenSounds.last = []



## smooth-progress: every bar of a machine window runs on between the bridge's states through one
## SmoothBar (smooth_bar.gd): each kind's update pattern on its own, then the windows (an assembler's
## craft and bonus bars, a lab's research and pack pies) moved in place, and `--smooth-bars=old`.
func _smooth_bars(hud: Hud) -> void:
	var screen: MachineScreen = hud.screen
	var near := func(a: float, b: float, tol: float) -> bool: return absf(a - b) <= tol
	SmoothBar.clock_ms = 100000
	SmoothBar.tick_now = 6000
	var step := func(bar, seconds: float) -> float:
		var v := -1.0
		for i in roundi(seconds * 60.0):
			v = bar.advance(1.0 / 60.0)
		return v
	var later := func(ms: int) -> void:
		SmoothBar.clock_ms += ms
		SmoothBar.tick_now += roundi(ms * 0.06)
	# 1. A crafter at its given speed (`ps`: half a craft a second) runs on every frame.
	var craft = SmoothBar.new(true, 1000)
	craft.report(0.2, 0.5, true)
	var a: float = craft.advance(1.0 / 60.0)
	var b: float = craft.advance(1.0 / 60.0)
	check(b > a and a > 0.2, "smooth bars: a crafter's bar moves every frame (%.4f -> %.4f)" % [a, b])
	check(near.call(step.call(craft, 0.5), 0.2 + 2.0 / 60.0 * 0.5 + 0.25, 0.005), "smooth bars: at its given rate (%.3f)" % craft.value)
	# 2. A craft ending between two states comes round to the next and agrees with the next state.
	craft = SmoothBar.new(true, 1000)
	craft.report(0.9, 0.5, true)
	var wrapped: float = step.call(craft, 0.4)
	check(near.call(wrapped, 0.1, 0.005), "smooth bars: a craft ending between states starts the next (%.3f)" % wrapped)
	later.call(400)
	craft.report(0.1, 0.5, true)
	check(near.call(step.call(craft, 0.1), 0.15, 0.005), "smooth bars: and the next state agrees, no jump (%.3f)" % craft.value)
	# 3. A power dip (low power: no given rate) runs at the rate learnt from the states.
	var dip = SmoothBar.new(true, 1000)
	dip.report(0.0, -1.0, true)
	later.call(500)
	dip.report(0.1, -1.0, true)
	check(near.call(step.call(dip, 0.5), 0.2, 0.01), "smooth bars: low power runs at the learnt rate (%.3f)" % dip.value)
	# 4. A stopped machine (no power, no ingredients, output full) holds what the bridge says.
	var stopped = SmoothBar.new(true, 1000)
	later.call(500)
	stopped.report(0.4, 0.5, false)
	check(near.call(step.call(stopped, 1.0), 0.4, 0.0001), "smooth bars: a stopped machine's bar holds (%.3f)" % stopped.value)
	# 5. A speed module put in: the next state's rate is taken at once.
	var sped = SmoothBar.new(true, 1000)
	sped.report(0.1, 0.5, true)
	step.call(sped, 0.2)
	later.call(200)
	sped.report(0.2, 1.0, true)
	check(near.call(step.call(sped, 0.3), 0.5, 0.02), "smooth bars: a module's new speed is taken at once (%.3f)" % sped.value)
	# 6. No state for longer than its wait (the game paused): the bar waits.
	var paused = SmoothBar.new(true, 1000)
	paused.report(0.3, 0.5, true)
	later.call(1500)
	check(near.call(step.call(paused, 0.5), 0.3, 0.0001), "smooth bars: with no states (paused) it waits (%.3f)" % paused.value)
	# 7. Fuel burns down at its learnt rate; research only fills, learnt from rising states, and stops at 1.
	var fuel = SmoothBar.new(false, 1000)
	fuel.report(0.8, -1.0, true)
	later.call(500)
	fuel.report(0.7, -1.0, true)
	check(near.call(step.call(fuel, 0.5), 0.6, 0.01), "smooth bars: fuel burns down at its learnt rate (%.3f)" % fuel.value)
	var research = SmoothBar.new(false, 2500, true)
	research.report(0.30, -1.0, true)
	later.call(1000)
	research.report(0.31, -1.0, true)
	check(near.call(step.call(research, 0.5), 0.315, 0.002), "smooth bars: research fills at its learnt rate (%.4f)" % research.value)
	research.report(0.995, -1.0, true)
	check(step.call(research, 1.0) <= 1.0, "smooth bars: and stops at full (%.4f)" % research.value)

	# The windows: an assembler's craft and purple bonus bars move in place between states.
	var old_protos = screen.protos
	var pp := ProtoDB.new()
	pp.add_entities([[1, "assembling-machine-2", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 3, 3],
		[5, "lab", "lab", -1.5, -1.5, 1.5, 1.5, 1, 1, 1, 3, 3]])
	screen.protos = pp
	var asm := func(pr: int, bp: int) -> Dictionary:
		return {"t": "gui", "u": 950, "p": 1, "kind": "crafter", "recipe": "iron-gear-wheel", "pr": pr, "ps": 1000,
			"inv": {"input": [["iron-plate", 10]], "output": [], "modules": []},
			"slots": {"input": [["iron-plate", 10]], "output": [0], "modules": [0, 0]},
			"rd": {"i": [["item", "iron-plate", 2]], "o": [["item", "iron-gear-wheel", 1]], "e": 0.5},
			"pb": 500, "bp": bp, "status": "working"}
	screen.close_local()
	screen.request(950, {"t": "open", "u": 950, "p": 1, "x": 0, "y": 0})
	sent()
	screen.handle(asm.call(200, 100))
	var bonus: ProgressBar = screen.find_child("BonusBar", true, false)
	var progress: ProgressBar = screen._progress
	check(bonus != null and progress != null, "smooth bars: the assembler window has its progress and bonus bars")
	if bonus == null or progress == null:
		screen.protos = old_protos
		SmoothBar.clock_ms = -1
		SmoothBar.tick_now = -1
		return
	screen._draw_bars(0.25)
	check(near.call(progress.value, 450.0, 10.0), "smooth bars: the craft bar ran on a quarter second at 1 craft/s (%.0f)" % progress.value)
	check(near.call(bonus.value, 225.0, 10.0), "smooth bars: the bonus bar at the craft rate x the 50%% bonus (%.0f)" % bonus.value)
	later.call(500)
	screen.handle(asm.call(700, 350))
	check(screen.find_child("BonusBar", true, false) == bonus, "smooth bars: a bonus 5% step no longer rebuilds the window")
	# `--smooth-bars=old`: the bonus bar as the state says, rebuilt at each 5%.
	MachineScreen.smooth_more = false
	screen.request(950, {"t": "open", "u": 950, "p": 1, "x": 0, "y": 0})
	sent()
	screen.handle(asm.call(200, 100))
	var old_bonus: ProgressBar = screen.find_child("BonusBar", true, false)
	screen._draw_bars(0.25)
	check(old_bonus != null and near.call(old_bonus.value, 100.0, 0.5), "smooth bars old: the bonus bar holds the state's value (%.0f)" % (old_bonus.value if old_bonus else -1.0))
	later.call(500)
	screen.handle(asm.call(700, 350))
	check(screen.find_child("BonusBar", true, false) != old_bonus, "smooth bars old: and a 5% step rebuilds the window, as before")
	MachineScreen.smooth_more = true

	# A lab: the research bar and its % run on from `rs`, the packs' pies burn down, all in place.
	var m = screen.model
	var was_research = m.research
	var was_progress: float = m.research_progress
	m.research = "automation"
	m.research_progress = 0.30
	var lab := func(ld: Array) -> Dictionary:
		return {"t": "gui", "u": 951, "p": 5, "kind": "lab", "status": "working",
			"inv": {"input": [["automation-science-pack", 3]], "modules": []},
			"slots": {"input": [["automation-science-pack", 3], 0], "modules": [0, 0]}, "ld": ld}
	screen.request(951, {"t": "open", "u": 951, "p": 5, "x": 0, "y": 0})
	sent()
	screen.handle(lab.call([[1, 800]]))
	var rbar: ProgressBar = screen.find_child("ResearchBar", true, false)
	later.call(500)
	screen.handle(lab.call([[1, 780]]))  # `rs` not yet again: the research isn't reported, the pie is
	later.call(500)
	m.research_progress = 0.31
	screen.handle(lab.call([[1, 760]]))
	check(rbar != null and screen.find_child("ResearchBar", true, false) == rbar, "smooth bars: research and `ld` changes no longer rebuild a lab's window")
	screen._draw_bars(0.5)
	check(rbar != null and near.call(rbar.value, 315.0, 3.0), "smooth bars: the research bar runs on at its learnt rate (%.1f)" % (rbar.value if rbar else -1.0))
	var packs: Control = screen.get_meta("lab_packs") if screen.has_meta("lab_packs") else null
	var pie: float = (packs.get_child(0) as Slot).progress if packs != null else -1.0
	check(near.call(pie, 0.74, 0.01), "smooth bars: the pack's pie burns down between states (%.3f)" % pie)
	later.call(500)
	screen.handle(lab.call([]))  # the pack used up, the next one full: no pie
	check(packs != null and (packs.get_child(0) as Slot).progress < 0.0, "smooth bars: a full pack's pie goes")
	m.research = was_research
	m.research_progress = was_progress
	screen.close_local()
	screen.protos = old_protos
	SmoothBar.clock_ms = -1
	SmoothBar.tick_now = -1

const OpenSounds := preload("res://scripts/fx/open_sounds.gd")
const SmoothBar := preload("res://scripts/ui/factorio/smooth_bar.gd")
const OpenSoundTones := preload("res://tests/sound_fixtures.gd")


## The rocket silo's window as Factorio 2.1's (picture window-rocket-silo of the Nauvis review): the launch's bar over
## the parts', a green lamp, three buttons with their reasons when grey, no Trash unrequested; without Space Age Launch.
func _silo_as_factorio(screen: MachineScreen) -> void:
	# As the real game sends it (picture run, logs/windows.json): one section, the platforms' own, not manual, box off too.
	var one := {"sec": [{"i": 1, "g": "", "man": 0, "on": 1, "m": 1, "f": []}], "tu": 0, "in_net": 0}
	var silo := func(rocket: Array, rk: Dictionary, status := "waiting_to_launch_rocket", lc: Dictionary = one) -> void:
		var all := {"parts": 0, "need": 50, "st": "rocket_ready", "auto": 0, "tr": 0, "sp": 0, "pl": 1, "to": []}
		all.merge(rk, true)
		screen.handle({"t": "gui", "u": 601, "p": 0, "kind": "silo", "recipe": "rocket-part", "inv": {"input": [], "rocket": []},
			"slots": {"input": [0, 0, 0], "rocket": rocket, "trash": [0, 0]}, "status": status,
			"rd": {"i": [["item", "copper-cable", 1]], "o": [["item", "rocket-part", 1]], "e": 3},
			"lc": lc, "rk": all})
	screen.request(601, {"t": "open", "u": 601, "p": 0, "x": 0, "y": 0})
	sent()
	silo.call([["iron-plate", 100], 0], {"to": [[2, "New one", "waiting_for_starter_pack"], [3, "Orbiter", "waiting_at_station"]]})
	await get_tree().process_frame
	var words := _texts(screen)
	check(words.has("Waiting to launch rocket") and MachineScreen.status_color("waiting_to_launch_rocket") == "green"
		and not words.has("Trash unrequested") and not words.has("Launch to") and not words.has("Rocket parts: 0 / 50"),
		"the silo's window: a green lamp for the rocket waiting, none of the old lines: %s" % [words])
	var up := screen.find_child("LaunchBar", true, false) as ProgressBar
	var parts := screen.find_child("PartsBar", true, false) as ProgressBar
	check(up != null and parts != null and up.get_index() < parts.get_index() and up.value == 1000.0 and parts.value == 0.0,
		"the silo's window: the launch's bar (full) over the rocket parts' (empty)")
	var red := func(n: Node) -> bool: return n is Control and (n as Control).theme_type_variation == "FRedSlot"
	var reds := screen.find_children("*", "", true, false).filter(red)
	check(reds.is_empty(), "a silo with its rocket waiting has no red ingredient slots (%d)" % reds.size())
	var cargo := _find_button(screen, "Deliver cargo")
	var build := _find_button(screen, "Build new space platform")
	check(cargo != null and not cargo.disabled and build != null and build.disabled and build.tooltip_text.contains("starter pack"),
		"Deliver cargo with something in the rocket; Build new space platform grey without a starter pack")
	if cargo != null:
		cargo.pressed.emit()
	await get_tree().process_frame
	var waits := screen.find_child("Destination2", true, false) as Button
	var goal := screen.find_child("Destination3", true, false) as Button
	check(waits != null and waits.disabled and goal != null and not goal.disabled, "Deliver cargo lists the platforms overhead, one without a hub grey")
	if goal != null:
		goal.pressed.emit()
	await get_tree().process_frame
	check(int(sent_one("silo_launch").get("to", 0)) == 3 and screen.find_child("Destination3", true, false) == null,
		"a platform chosen: the rocket goes there and the list closes")
	silo.call([["space-platform-starter-pack", 1], 0], {"sp": 1, "to": [[2, "New one", "waiting_for_starter_pack"]]})
	await get_tree().process_frame
	build = _find_button(screen, "Build new space platform")
	check(build != null and not build.disabled, "Build new space platform with a starter pack in the rocket")
	if build != null:
		build.pressed.emit()
	check(int(sent_one("plat_new").get("u", 0)) == 601, "Build new space platform sends plat_new with the silo")
	silo.call([0, 0], {"to": [[3, "Orbiter", "waiting_at_station"]]})
	await get_tree().process_frame
	cargo = _find_button(screen, "Deliver cargo")
	check(cargo != null and cargo.disabled and cargo.tooltip_text == "Rocket inventory is empty.", "Deliver cargo grey with an empty rocket")
	# Asking by hand with the box off: the slots take a click, and the first request adds a section (i 0).
	var slots_of := func(name_of: String) -> Array:
		var strip := screen.find_child(name_of, true, false)
		return strip.find_children("*", "", true, false).filter(func(n: Node) -> bool: return n is Slot) if strip != null else []
	var hand: Array = slots_of.call("SiloRequests")
	var held_before: Callable = screen.held_item
	screen.held_item = func() -> String: return "iron-plate"
	sent()
	if not hand.is_empty():
		(hand[0] as Slot).clicked.emit(MOUSE_BUTTON_LEFT, false)
	screen.held_item = held_before
	var asked := sent_one("set_section")
	check(hand.size() == 10 and not (hand[0] as Slot).disabled and int(asked.get("i", -1)) == 0 and int(asked.get("u", 0)) == 601
		and str(asked.get("f", [[""]])[0][0]) == "iron-plate", "a silo's request by hand adds a section: %d slots, %s" % [hand.size(), asked])
	# A second one before the section is there: kept, and sent to that section, not another section asked for.
	await get_tree().process_frame
	hand = slots_of.call("SiloRequests")
	screen.held_item = func() -> String: return "copper-plate"
	sent()
	if hand.size() > 1:
		(hand[1] as Slot).clicked.emit(MOUSE_BUTTON_LEFT, false)
	screen.held_item = held_before
	check(hand.size() == 10 and (hand[0] as Slot).item == "iron-plate" and sent_one("set_section").is_empty(),
		"a second request at once asks for no second section")
	var with_new := {"sec": [one["sec"][0],
		{"i": 2, "g": "", "man": 1, "on": 1, "m": 1, "f": [["iron-plate", "normal", 100, -1, "", -1]]}], "tu": 0, "in_net": 0}
	silo.call([0, 0], {}, "waiting_to_launch_rocket", with_new)
	await get_tree().process_frame
	asked = sent_one("set_section")
	check(int(asked.get("i", -1)) == 2 and (asked.get("f", []) as Array).size() == 2 and str(asked["f"][1][0]) == "copper-plate",
		"the section there, both requests go to it: %s" % [asked])
	var with_both := with_new.duplicate(true)  # (what the game answers then)
	with_both["sec"][1]["f"].append(["copper-plate", "normal", 50, -1, "", -1])
	silo.call([0, 0], {}, "waiting_to_launch_rocket", with_both)
	await get_tree().process_frame
	hand = slots_of.call("SiloRequests")
	check(hand.size() == 10 and (hand[0] as Slot).item == "iron-plate" and screen.find_child("SiloAutomatic", true, false) == null
		and _find_button(screen, "Add section") == null, "then it stands in the same row, the platforms' empty section hidden")
	if not hand.is_empty():
		(hand[0] as Slot).clicked.emit(MOUSE_BUTTON_RIGHT, false)
	asked = sent_one("set_section")
	check(int(asked.get("i", -1)) == 2 and (asked.get("f", []) as Array).size() == 1 and str(asked["f"][0][0]) == "copper-plate",
		"a right click takes it out of that section, the other stays: %s" % [asked])
	silo.call([0, 0], {"tr": 1}, "waiting_to_launch_rocket",
		{"sec": [{"i": 1, "g": "", "man": 0, "on": 1, "m": 1, "f": [["rocket-fuel", "normal", 50, -1, "", -1]]}], "tu": 0, "in_net": 0})
	await get_tree().process_frame
	var auto_slots: Array = slots_of.call("SiloAutomatic")
	check(auto_slots.size() == 10 and (auto_slots[0] as Slot).item == "rocket-fuel" and (auto_slots[1] as Slot).disabled
		and screen.find_child("SiloRequests", true, false) == null, "with the box on: what the platforms ask, read only")
	build = _find_button(screen, "Build new space platform")
	check(build != null and not build.disabled, "with automatic requests on a new platform needs no pack in the rocket")
	silo.call([0, 0], {"tl": 1, "to": [[3, "Orbiter", "waiting_at_station"]]})
	await get_tree().process_frame
	var locked := screen.find_child("TravelToPlatform", true, false) as Button
	check(locked != null and locked.disabled and locked.tooltip_text.begins_with("Not available yet"), "no travel before it is researched")
	silo.call([0, 0], {"st": "launch_started", "to": [[3, "Orbiter", "waiting_at_station"]]}, "launching_rocket")
	await get_tree().process_frame
	check(ProductionPanels.rocket_stands({"rk": {"st": "launch_started"}}) and not ProductionPanels.rocket_stands({"rk": {"st": "building_rocket"}}),
		"the rocket stays in the picture through the launch's countdown")
	silo.call([0, 0], {"to": [[3, "Orbiter", "waiting_at_station"]]})
	await get_tree().process_frame
	var tr_box := screen.find_child("AutomaticRequests", true, false) as CheckBox
	if tr_box != null:
		tr_box.button_pressed = true
	check(tr_box != null and int(sent_one("set_silo").get("tr", 0)) == 1, "Automatic requests from space platforms sets tr")
	# What the earlier window could set and Factorio's lacks stays reachable where it is set.
	silo.call([0, 0], {"to": [[3, "Orbiter", "waiting_at_station"]]}, "waiting_to_launch_rocket",
		{"sec": [one["sec"][0], {"i": 2, "g": "", "man": 1, "on": 1, "m": 1, "f": []}, {"i": 3, "g": "Fuel", "man": 1, "on": 1, "m": 1, "f": []}],
			"tu": 1, "in_net": 0})
	await get_tree().process_frame
	var trash_box := _find_checkbox(screen, "Trash unrequested")
	check(trash_box != null and trash_box.button_pressed and _texts(screen).has("Fuel") and _find_button(screen, "Add section") != null,
		"a silo with Trash unrequested on or several sections shows them, to change them")
	if trash_box != null:
		trash_box.button_pressed = false
	check(int(sent_one("set_chest_logistics").get("tu", -1)) == 0, "and Trash unrequested can be turned off")
	silo.call([0, 0], {"to": [[3, "Orbiter", "waiting_at_station"]]})
	await get_tree().process_frame
	var travel := screen.find_child("TravelToPlatform", true, false) as Button
	check(travel != null and not travel.disabled, "Travel to space platform with the rocket ready")
	if travel != null:
		travel.pressed.emit()
	await get_tree().process_frame
	goal = screen.find_child("Destination3", true, false) as Button
	if goal != null:
		goal.pressed.emit()
	var rode := sent()
	var is_ride := func(m: Dictionary) -> bool: return m.get("t") == "ride" and int(m.get("to", 0)) == 3
	check(rode.any(is_ride) and screen.unit == 0,
		"Travel to a platform sends ride and closes the window: %s" % [rode])
	# Not ready, and a game without space platforms.
	screen.request(601, {"t": "open", "u": 601, "p": 0, "x": 0, "y": 0})
	sent()
	silo.call([0, 0], {"st": "building_rocket", "parts": 10, "pl": 0}, "working", {})
	await get_tree().process_frame
	var launch := _find_button(screen, "Launch")
	check(launch != null and launch.disabled and _find_button(screen, "Deliver cargo") == null
		and _find_checkbox(screen, "Send to orbit automatically") != null, "without Space Age: Launch, grey until the rocket is ready, and Send to orbit automatically")
	silo.call([0, 0], {"pl": 0}, "waiting_to_launch_rocket", {})
	await get_tree().process_frame
	launch = _find_button(screen, "Launch")
	check(launch != null and launch.disabled and launch.tooltip_text == "Can't send an empty rocket.", "Launch grey with nothing in the rocket")
	silo.call([["satellite", 1], 0], {"pl": 0}, "waiting_to_launch_rocket", {})
	await get_tree().process_frame
	launch = _find_button(screen, "Launch")
	check(launch != null and not launch.disabled, "Launch with something in it")
	if launch != null:
		launch.pressed.emit()
	var plain := sent_one("silo_launch")
	check(int(plain.get("u", 0)) == 601 and not plain.has("to"), "without Space Age Launch names no platform: %s" % [plain])
	screen.close()
	sent()
	await _bay_window(screen)


## A cargo bay's click: the bridge answers with the landing pad it is joined to, and that window opens.
func _bay_window(screen: MachineScreen) -> void:
	var old_db = screen.protos
	var db := ProtoDB.new()
	db.add_entities([[7, "cargo-bay", "cargo-bay", -2.0, -2.0, 2.0, 2.0, 130, 130, 150, 4, 4],
		[8, "cargo-landing-pad", "cargo-landing-pad", -4.0, -4.0, 4.0, 4.0, 130, 130, 150, 8, 8],
		[9, "steel-chest", "container", -0.35, -0.35, 0.35, 0.35, 130, 130, 150, 1, 1]])
	screen.protos = db
	var pad := {"t": "gui", "u": 620, "p": 8, "kind": "pad", "inv": {"chest": [], "trash": []}, "slots": {"chest": [0], "trash": [0]},
		"pad": {"sec": []}}
	screen.request(619, {"t": "open", "u": 619, "p": 7, "x": 0, "y": 0})
	screen.handle(pad)
	await get_tree().process_frame
	check(screen.is_open() and screen.unit == 620 and screen.title_text().to_lower().contains("landing pad"),
		"a cargo bay opens its landing pad's window: open %s, unit %d, '%s'" % [screen.is_open(), screen.unit, screen.title_text()])
	# A chest clicked: another window's late message still doesn't open.
	screen.request(630, {"t": "open", "u": 630, "p": 9, "x": 0, "y": 0})
	screen.handle(pad)
	check(not screen.is_open() and screen.unit == 630, "only a cargo bay's window goes over to another's")
	# From one pad's window to a bay: that pad's late message isn't taken for the bay's answer.
	screen.request(620, {"t": "open", "u": 620, "p": 8, "x": 0, "y": 0})
	screen.handle(pad)
	screen.request(619, {"t": "open", "u": 619, "p": 7, "x": 0, "y": 0})
	screen.handle(pad)
	check(not screen.is_open(), "a late message of the window before isn't the bay's answer")
	screen.close()
	screen.protos = old_db
	sent()


## A left click there, as the mouse makes it.
func _click_at(at: Vector2) -> void:
	for down in [true, false]:
		var e := InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.pressed = down
		e.button_mask = MOUSE_BUTTON_MASK_LEFT if down else 0
		e.position = at
		e.global_position = at
		get_viewport().push_input(e)
		await get_tree().process_frame


func _press_key(code: int, letter := 0) -> void:
	for down in [true, false]:
		var e := InputEventKey.new()
		e.keycode = code as Key
		e.physical_keycode = code as Key
		e.unicode = letter if down else 0
		e.pressed = down
		get_viewport().push_input(e)
	await get_tree().process_frame


## Types over what is in the box, key by key; `click`: gets into it by the mouse (where nothing of this test's lies above).
func _type_in(box: LineEdit, text: String, click := false) -> void:
	if click:
		await _click_at(box.get_global_transform_with_canvas() * (box.size / 2.0))
	else:
		box.grab_focus()
	box.select_all()
	for ch in text:
		await _press_key(ch.to_upper().unicode_at(0), ch.unicode_at(0))


## The window's boxes for a number: those that send it when they are left.
func _number_boxes(root: Node) -> Array:
	return root.find_children("*", "LineEdit", true, false).filter(func(e: Node) -> bool: return e.has_meta("sends_when_left") and e.is_visible_in_tree())


## A number typed without Enter reaches the game: by a click beside the box, by closing the window and by opening
## another (before the message that does it: the bridge takes settings only for the entity it has open), once and for
## the entity it was typed for. Escape sends none, nor does an entity that is gone.
func _typed_numbers(screen: MachineScreen, ui) -> void:
	var cond := func(name: String) -> Dictionary: return {"first_signal": {"type": "item", "name": name}, "comparator": ">", "constant": 100}
	var train := {"id": 1, "state": "on_the_path", "manual": 0, "station": "", "dest": "Iron", "speed": 0, "stops": ["Iron"],
		"sched": {"current": 1, "group": "", "records": [{"station": "Iron", "wait_conditions": [
			{"type": "item_count", "compare_type": "and", "condition": cond.call("iron-plate")}]}], "interrupts": []}}
	var windows := {
		"a lamp's condition": [{"p": 11, "kind": "other", "ao": 0, "cc": {"o": "lamp", "w": 1, "nets": {"r": 0, "g": 2},
			"f": {"circuit_enable_disable": 1, "circuit_condition": cond.call("iron-plate")}}}, "set_cc"],
		"a train's wait": [{"p": 14, "kind": "train", "tr": train}, "set_schedule"],
		"a decider's output": [{"p": 1, "kind": "combinator", "cb": {"conditions": [cond.call("iron-plate")],
			"outputs": [{"signal": {"type": "item", "name": "iron-plate"}, "copy_count_from_input": false, "constant": 100}]}}, "set_cb"],
		"a train stop's priority": [{"p": 1, "kind": "stop", "stop": {"name": "Iron", "limit": -1, "n": 0, "pri": 50, "train": 0, "named": 1}}, "set_stop"],
	}
	for what in windows:
		for way in ["beside", "close", "another", "escape", "gone"]:
			screen.request(900, {"t": "open", "u": 900, "p": 1, "x": 0, "y": 0})
			var msg: Dictionary = {"t": "gui", "u": 900, "inv": {}}
			msg.merge(windows[what][0].duplicate(true))
			screen.handle(msg)
			for i in 3:
				await get_tree().process_frame
			var boxes := _number_boxes(screen) + _number_boxes(screen.circuit_dock)
			check(not boxes.is_empty(), "%s has a number box" % what)
			if boxes.is_empty():
				continue
			var box: LineEdit = boxes[-1]
			await _type_in(box, "77", what == "a lamp's condition")
			sent()
			check(box.has_focus() and box.text == "77", "%s: typed into its box (%s)" % [what, box.text])
			if way == "beside":
				await _click_at(box.get_global_transform_with_canvas() * Vector2(box.size.x / 2.0, -3.0))
				check(not box.has_focus(), "%s: a click beside the box leaves it" % what)
			elif way == "close":
				screen.close()
			elif way == "escape":
				for i in 2:  # (the first may only end the typing)
					if screen.is_open():
						await _press_key(KEY_ESCAPE)
				if screen.is_open():
					ui.escape()
				check(not screen.is_open(), "%s: Escape closes the window" % what)
			elif way == "gone":
				screen.handle({"t": "gui", "u": 900, "closed": true})
				check(not screen.is_open(), "%s: the window of an entity that is gone closes" % what)
			else:
				screen.request(901, {"t": "open", "u": 901, "p": 1, "x": 0, "y": 0})
			var out := sent()
			if way in ["beside", "another"]:
				screen.close()
				out += sent()
			# (What the mouse rests on asks for its page again every 3 s: that sets nothing, and when it falls due is chance.)
			out = out.filter(func(m: Dictionary) -> bool: return m.get("t") != "pedia")
			var sets := out.filter(func(m: Dictionary) -> bool: return not str(m.get("t")) in ["close", "open"])
			if way in ["escape", "gone"]:
				check(sets.is_empty(), "%s: nothing is sent (%s): %s" % [what, way, out])
				continue
			var right: bool = sets.size() == 1 and sets[0].get("t") == windows[what][1] and sets[0].get("u") == 900 and "77" in JSON.stringify(sets[0])
			var others := out.filter(func(m: Dictionary) -> bool: return m.get("t") in ["close", "open"])
			check(right and (others.is_empty() or out[0] == sets[0]), "%s: the number typed goes out once, first (%s): %s" % [what, way, out])


## A display panel's message typed without Enter goes to the game when its box is left, once.
func _typed_messages(screen: MachineScreen) -> void:
	const EntitySettingsScript := preload("res://scripts/ui/factorio/entity_settings.gd")
	var msgs: Array = [{"text": "Empty", "icon": {}, "cond": {"comparator": "<", "constant": 0}}]
	var got: Array = []
	var row: Control = EntitySettingsScript._message_row(screen, msgs, 0, func() -> void: got.append(str(msgs[0]["text"])))
	add_child(row)
	await get_tree().process_frame
	var box := row.find_child("MessageText", true, false) as LineEdit
	box.grab_focus()
	box.release_focus()
	check(got.is_empty(), "leaving a message's box unchanged sends nothing: %s" % [got])
	box.grab_focus()
	box.text = "Full"
	box.release_focus()
	box.grab_focus()
	box.release_focus()
	check(got == ["Full"], "a message typed without Enter is sent as its box is left, once: %s" % [got])
	var icons := row.find_child("DisplayPanelMessageIconButton", true, false) as Button
	check(icons != null, "the message's box has the icon button")
	if icons != null:
		box.grab_focus()
		box.text = "Half"
		icons.pressed.emit()
		box.release_focus()  # (the chooser takes the keyboard)
		check(got == ["Full"], "opening the icon chooser sends nothing half typed: %s" % [got])
		screen.picker.close()
	remove_child(row)
	row.queue_free()


## A change made before the game's answer to the one before it (or while a number box being typed in holds
## the window back) keeps it: every list and condition is sent as set by then, not as first drawn.
func _kept_changes(screen: MachineScreen, ui) -> void:
	const EntityPanelsScript := preload("res://scripts/ui/factorio/entity_panels.gd")
	screen.request(900, {"t": "open", "u": 900, "p": 1, "x": 0, "y": 0})
	# A condition: the number typed, then the comparator.
	var got: Array = []
	var cond := {"first_signal": {"type": "item", "name": "iron-plate"}, "comparator": ">", "constant": 100}
	var editor: Control = EntityPanelsScript._condition_editor(screen, cond.duplicate(true), ["item"], func(c: Dictionary) -> void: got.append(c))
	add_child(editor)
	await get_tree().process_frame
	# (Its own children only: the comparator's menu has a search box of its own, and it comes first in the tree.)
	var box: LineEdit = null
	var cmp: OptionButton = null
	for c in editor.get_children():
		box = c as LineEdit if c is LineEdit else box
		cmp = c as OptionButton if c is OptionButton else cmp
	await _type_in(box, "500")
	check(box.text == "500" and box.has_focus() and got.is_empty(), "a number typed into a condition's box: %s, sent %s" % [box.text, got])
	await _press_key(KEY_ENTER)
	check(got.size() == 1 and got[0].get("constant") == 500 and not box.has_focus(), "Enter sends the typed number and leaves the box: %s" % [got])
	cmp.get_popup().index_pressed.emit(1)
	box.grab_focus()
	box.release_focus()
	check(got.size() == 2 and got[0].get("constant") == 500 and got[0].get("comparator") == ">"
		and got[1].get("constant") == 500 and got[1].get("comparator") == "<",
		"a condition's typed number stays when its comparator is picked next, and leaving the box sends nothing again: %s" % [got])
	box.grab_focus()
	await _press_key(KEY_ENTER)
	check(got.size() == 3 and got[2].get("constant") == 500, "Enter sends it again (the first may have been lost)")
	got.clear()
	await _type_in(box, "600")
	cmp.get_popup().index_pressed.emit(0)
	check(got.size() == 2 and got[0].get("constant") == 600 and got[1].get("constant") == 600 and got[1].get("comparator") == ">" and not box.has_focus(),
		"the comparator picked straight after typing goes out with the typed number: %s" % [got])
	await _type_in(box, "-7e0-")
	check(box.text == "-70" and box.caret_column == 3, "a number box takes only a whole number's characters: %s" % box.text)
	remove_child(editor)
	editor.queue_free()
	await _typed_numbers(screen, ui)
	await _typed_messages(screen)
	screen.request(900, {"t": "open", "u": 900, "p": 1, "x": 0, "y": 0})
	# A train's schedule: a station out, then a wait on the one left; the station doesn't come back.
	var train := {"id": 1, "state": "on_the_path", "manual": 0, "station": "", "dest": "Iron", "speed": 0, "stops": ["Copper", "Iron", "Coal"],
		"sched": {"current": 2, "group": "", "records": [{"station": "Copper", "wait_conditions": []}, {"station": "Iron", "wait_conditions": []},
			{"station": "Coal", "wait_conditions": []}], "interrupts": []}}
	screen.handle({"t": "gui", "u": 900, "p": 14, "kind": "train", "inv": {}, "tr": train})
	await get_tree().process_frame
	sent()
	var stations := func(cmd: Dictionary) -> Array: return cmd.get("records", []).map(func(r): return r.get("station"))
	(screen.find_child("Remove1", true, false) as Button).pressed.emit()
	var out := sent()
	check(out.size() == 2 and stations.call(out[0]) == ["Iron", "Coal"] and out[1].get("t") == "train_go" and out[1].get("i") == 1,
		"removing a station keeps the train on its stop: %s" % [out])
	(screen.find_child("Go2", true, false) as Button).pressed.emit()
	out = sent()
	check(out.size() == 1 and out[0].get("t") == "train_go" and not out[0].has("keep"), "only the player's own Go starts a manual train: %s" % [out])
	(screen.find_children("AddWait*", "", true, false)[1] as Node).get_meta("pick").call(0, false)
	out = sent()
	check(out.size() == 1 and stations.call(out[0]) == ["Iron", "Coal"] and out[0]["records"][0].get("wait_conditions", []).size() == 1,
		"a wait added next doesn't bring the station back: %s" % [out])
	var third := screen.find_child("StopRow3", true, false) as Control
	if third != null and third.has_meta("drop"):
		third.get_meta("drop").call(Vector2.ZERO, {"f3d_schedule": "stations", "from": 1})
	out = sent()
	check(out.size() == 2 and stations.call(out[0]) == ["Coal", "Iron"] and out[1].get("i") == 2,
		"nor does dragging another, and the train still keeps its stop: %s" % [out])
	# A manual train: the bridge keeps its stop itself, and one before 0.3.4 would take the command as Go.
	var standing := train.duplicate(true)
	standing["manual"] = 1
	screen.handle({"t": "gui", "u": 900, "p": 14, "kind": "train", "inv": {}, "tr": standing})
	await get_tree().process_frame
	sent()
	(screen.find_child("Remove1", true, false) as Button).pressed.emit()
	out = sent()
	check(out.size() == 1 and out[0].get("t") == "set_schedule", "a manual train is sent nowhere when a station is removed: %s" % [out])
	# An interrupt added, then another changed before the game's answer: the new one stays, and is new to the bridge
	# again (sent as the empty one it still is here, it would be emptied for every train that has it).
	var with_int := train.duplicate(true)
	with_int["ints"] = ["Depot", "Refuel"]
	with_int["sched"]["interrupts"] = [{"name": "Refuel", "conditions": [], "targets": [], "inside_interrupt": false}]
	var was_open: Dictionary = ScheduleEditor.open_interrupts.duplicate()
	ScheduleEditor.open_interrupts["Refuel"] = true
	screen.handle({"t": "gui", "u": 900, "p": 14, "kind": "train", "inv": {}, "tr": with_int})
	await get_tree().process_frame
	sent()
	(screen.find_child("AddInterrupt", true, false) as Button).pressed.emit()
	(screen.get_node("InterruptDialog").find_child("InterruptNameField", true, false) as LineEdit).text_submitted.emit("Depot")
	var int_names := func(cmd: Dictionary) -> Array: return cmd.get("interrupts", []).map(func(r): return r.get("name"))
	out = sent()
	check(out.size() == 1 and int_names.call(out[0]) == ["Refuel", "Depot"], "an interrupt of the force's is added by its name: %s" % [out])
	_find_checkbox(screen, "Allow interrupting other interrupts").button_pressed = true
	out = sent()
	check(out.size() == 2 and int_names.call(out[0]) == ["Refuel"] and int_names.call(out[1]) == ["Refuel", "Depot"]
		and out[1]["interrupts"][0].get("inside_interrupt") == true, "the next change keeps it, taken out and added again: %s" % [out])
	ScheduleEditor.open_interrupts = was_open
	# A wired display panel's text: a signal that changes leaves what is being typed, and so does another setting.
	var panel := func(count: int) -> void:
		screen.handle({"t": "gui", "u": 900, "p": 18, "kind": "panel", "inv": {}, "dp": {"text": "Hi", "icon": {}, "show": 0, "chart": 0, "msgs": []},
			"sig": {"r": [["item", "iron-plate", count]], "g": [], "ri": 3}})
	panel.call(1)
	await get_tree().process_frame
	var panel_text := screen.find_child("PanelText", true, false) as TextEdit
	panel_text.grab_focus()
	panel_text.text = "Iron for the mall"
	panel.call(2)
	await get_tree().process_frame
	check(screen.find_child("PanelText", true, false) == panel_text and panel_text.text == "Iron for the mall" and panel_text.has_focus(),
		"a signal that changes doesn't take a display panel's text away while it is typed")
	_find_checkbox(screen, "Show tag in chart").button_pressed = true
	var chart_only := sent_one("set_panel")
	check(chart_only.get("chart") == 1 and not chart_only.has("text"), "another setting is sent without the text")
	panel.call(3)
	screen._rebuild_now()
	await get_tree().process_frame
	panel_text = screen.find_child("PanelText", true, false) as TextEdit
	check(panel_text.text == "Iron for the mall" and not panel_text.has_focus(), "and the text not confirmed yet is still there after it")
	(screen.find_child("Confirm", true, false) as Button).pressed.emit()
	check(sent_one("set_panel").get("text") == "Iron for the mall", "until the tick sends it")
	screen._rebuild_now()
	await get_tree().process_frame
	check((screen.find_child("PanelText", true, false) as TextEdit).text == "Hi", "from then on the box shows the game's text")
	# The icon's chooser stays open while a signal that changes rebuilds the window under it: the pick still counts.
	var old_picker = screen.picker
	var chooser := FakePicker.new()
	screen.picker = chooser
	var icon_slot: Slot = null
	for s in (screen.find_child("PanelText", true, false) as Node).get_parent().find_children("*", "Button", true, false):
		if s is Slot and icon_slot == null:
			icon_slot = s
	icon_slot.clicked.emit(MOUSE_BUTTON_LEFT, false)
	panel_text = screen.find_child("PanelText", true, false) as TextEdit
	panel.call(4)
	await get_tree().process_frame
	await get_tree().process_frame
	check(not is_instance_valid(panel_text) and chooser.callback.is_valid(), "the window was rebuilt while the chooser was open")
	chooser.callback.call("item", "coal")
	check(sent_one("set_panel").get("icon") == {"type": "item", "name": "coal"}, "an icon picked after that is sent")
	screen.picker = old_picker
	# A combinator's description, the same.
	var combinator := func(count: int) -> void:
		screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "combinator", "inv": {}, "desc": "", "cb": {"first_constant": 7, "operation": "+",
			"second_constant": 2}, "sig": {"r": [["item", "iron-plate", count]], "g": [], "ri": 3}})
	combinator.call(1)
	await get_tree().process_frame
	(screen.find_child("AddDescription", true, false) as Button).pressed.emit()
	(screen.find_child("DescriptionText", true, false) as TextEdit).text = "Doubles"
	get_viewport().gui_release_focus()
	combinator.call(2)
	screen._rebuild_now()
	await get_tree().process_frame
	var desc_text := screen.find_child("DescriptionText", true, false) as TextEdit
	check(desc_text.text == "Doubles" and desc_text.is_visible_in_tree(), "a combinator's description being typed stays, its box open")
	(screen.find_child("AddDescription", true, false) as Button).pressed.emit()
	get_viewport().gui_release_focus()
	combinator.call(3)
	screen._rebuild_now()
	await get_tree().process_frame
	desc_text = screen.find_child("DescriptionText", true, false) as TextEdit
	check(desc_text.text == "Doubles" and not desc_text.is_visible_in_tree(), "closed by its button it stays closed, the text kept")
	(screen.find_child("AddDescription", true, false) as Button).pressed.emit()
	(screen.find_child("ConfirmDescription", true, false) as Button).pressed.emit()
	check(sent_one("set_desc").get("text") == "Doubles", "and is sent by its button")
	sent()
	# Combinators: two changes one after the other, and the output switch against a later number.
	screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "combinator", "inv": {}, "cb": {"first_constant": 7, "operation": "+",
		"second_constant": 2, "output_signal": {"type": "virtual", "name": "signal-A"}}})
	await get_tree().process_frame
	(screen.find_child("Operation", true, false) as OptionButton).item_selected.emit(EntityPanelsScript.ARITHMETIC_OPS.find("-"))
	sent()
	(screen.find_child("NetG", true, false) as CheckBox).button_pressed = false
	var cb: Dictionary = sent_one("set_cb").get("cb", {})
	check(cb.get("operation") == "-" and cb.get("first_signal_networks", {}).get("green") == false,
		"an arithmetic combinator's operation stays when a wire is unticked next: %s" % [cb])
	(screen.find_child("NetR", true, false) as CheckBox).button_pressed = false
	cb = sent_one("set_cb").get("cb", {})
	check(cb.get("first_signal_networks") == {"red": false, "green": false}, "and the first wire stays unticked with the second: %s" % [cb])
	screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "combinator", "inv": {}, "cb": {"enabled": true, "sections": [
		{"g": "", "on": 1, "m": 1, "s": [["item", "iron-plate", 10]]}, {"g": "", "on": 1, "m": 1, "s": [["item", "coal", 5]]}]}})
	await get_tree().process_frame
	screen.find_child("OutputSwitch", true, false).pick("left")
	sent()
	(screen.find_child("SectionMultiplier", true, false) as LineEdit).text_submitted.emit("4")
	cb = sent_one("set_cb").get("cb", {})
	check(cb.get("enabled") == false and cb.get("sections", [{}])[0].get("m") == 4,
		"a constant combinator's output stays off when a number is set next: %s" % [cb])
	# A slot clicked twice before the answer: the second right click finds it empty, as in Factorio.
	var constants := func(sections: Array) -> void:
		screen.handle({"t": "gui", "u": 900, "p": 1, "kind": "combinator", "inv": {}, "lgs": ["Mall"], "cb": {"enabled": true, "sections": sections}})
		screen._rebuild_now()
		await get_tree().process_frame
		sent()
	var plates := [["item", "iron-plate", 10], ["item", "coal", 5], ["item", "stone", 1]]
	await constants.call([{"g": "", "on": 1, "m": 1, "s": plates}])
	var first_slot := screen.find_child("Signals", true, false).get_child(0) as Slot
	first_slot.clicked.emit(MOUSE_BUTTON_RIGHT, false)
	first_slot.clicked.emit(MOUSE_BUTTON_RIGHT, false)
	out = sent()
	check(out.size() == 1 and out[0]["cb"]["sections"][0]["s"].map(func(e): return e[1]) == ["coal", "stone"],
		"a second right click on a removed signal removes no other: %s" % [out])
	# Two sections in one group: a change in one is sent with both, so that the other doesn't undo it.
	await constants.call([{"g": "Mall", "on": 1, "m": 1, "s": plates}, {"g": "Mall", "on": 1, "m": 2, "s": plates}, {"g": "", "on": 1, "m": 1, "s": plates}])
	(screen.find_child("Signals", true, false).get_child(0) as Slot).clicked.emit(MOUSE_BUTTON_RIGHT, false)
	var secs: Array = sent_one("set_cb").get("cb", {}).get("sections", [])
	check(secs.map(func(x): return x["s"].size()) == [2, 2, 3], "a group's signals are changed in all its sections, no other's: %s" % [secs])
	# The first leaves the group and is changed next: the one still in it sends no signals.
	var name_field := screen.find_child("GroupName", true, false) as LineEdit
	name_field.text_submitted.emit("")
	(screen.find_child("Signals", true, false).get_child(1) as Slot).clicked.emit(MOUSE_BUTTON_RIGHT, false)
	out = sent()
	secs = out[1]["cb"]["sections"] if out.size() == 2 else []
	check(secs.size() == 3 and secs[0].get("g") == "" and secs[0].get("s", []).size() == 1 and secs[1].get("g") == "Mall" and not secs[1].has("s"),
		"a section that left its group changes its own signals alone: %s" % [out])
	# A section joins a group: its old signals aren't sent with the next change, whatever that is.
	await constants.call([{"g": "", "on": 1, "m": 1, "s": []}, {"g": "", "on": 1, "m": 1, "s": plates}])
	(screen.find_child("GroupName", true, false) as LineEdit).text_submitted.emit("Mall")
	(screen.find_child("SectionMultiplier", true, false) as LineEdit).text_submitted.emit("3")
	screen.find_child("OutputSwitch", true, false).pick("left")
	out = sent()
	var no_old := out.size() == 3
	for msg in out:
		secs = msg["cb"]["sections"]
		no_old = no_old and secs[0].get("g") == "Mall" and not secs[0].has("s") and not msg["cb"].has("signals") and secs[1]["s"].size() == 3
	check(no_old, "a section that joined a group never sends its old signals: %s" % [out])


## A chooser that only keeps what it would call.
class FakePicker:
	extends RefCounted
	var callback := Callable()

	func choose(_kinds: Array, on_set: Callable, _title := "") -> void:
		callback = on_set

	func choose_signal(_kinds: Array, on_signal: Callable, _title := "", _quality_now := "") -> void:
		callback = func(type_name: String, name: String) -> void: on_signal.call(SignalKit.id(type_name, name))

	func writes_into(_node: Node) -> bool:
		return false
