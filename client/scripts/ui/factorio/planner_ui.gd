extends Control
## Blueprints and planners in the UI: owns the blueprint library window (B), the blueprint window,
## the book window and the deconstruction / upgrade planner window, the import and export string
## box, and connects them to the game through planner_model.gd and to the cursor through
## player_input.gd. factorio_ui.gd creates it and asks it is_open / close_all. As in Factorio, the
## book, planner and library windows are the right half of one window with the character's
## inventory (character_window.gd show_side); the blueprint window is a frame of its own.
##
## Where a record goes and comes from:
##   the library (bp_library.gd, user://) -> the cursor: written into the mod's cursor stack
##     (`bp_set` -1) and held from there, as Factorio's library records are held without being in
##     the inventory;
##   the game's and the player's library tabs -> the cursor: `bp_rec` with to = -1 (no round trip);
##   an inventory stack -> its window: `bp_get`, and Save writes it back with `bp_set`, by the item's own
##     number (`no`): the slot may hold another by then (sorting). The item gone: a copy in My blueprints;
##   Alt+B's selection: the new blueprint's window opens, as Factorio's setup window does.
##   a page of a book in the inventory -> the hand: a blueprint of its own in a free inventory slot, held from there
##     (_take_page), and back into such a book it leaves the inventory (_put_into_book); a page of a library's
##     book: a copy, as any library record.
## Also here: the cached record of the held planner (book pages for cycling, a planner's filters
## for the selection highlight), and handing the mod's undo entries to player_input.gd.
##
## Debug options (after `--`): --ui=library opens the library after 2 s (--ui-library-tab=game or
## player picks a tab); --ui-import=<file> imports the exchange string in that file into My
## blueprints at start; --ui-take=<n> takes My blueprints' n-th record into the cursor after 4 s;
## --ui-planner=<slot> opens the window of the planner in that inventory slot after 4 s;
## --ui-game-record=<n> opens the game library's record n (the mock's 2 is a book) after 4 s;
## --ui-place clicks the held blueprint down where the mouse is after 7 s.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const BpString := preload("res://scripts/ui/factorio/bp_string.gd")
const BpLibrary := preload("res://scripts/ui/factorio/bp_library.gd")
const LibraryWindow := preload("res://scripts/ui/factorio/library_window.gd")
const BlueprintWindow := preload("res://scripts/ui/factorio/blueprint_window.gd")
const PlannerWindow := preload("res://scripts/ui/factorio/planner_window.gd")
const BookWindow := preload("res://scripts/ui/factorio/book_window.gd")
const BlueprintPicture := preload("res://scripts/ui/factorio/blueprint_picture.gd")
const UndoConfirm := preload("res://scripts/ui/factorio/undo_confirm.gd")
const Switches := preload("res://scripts/switches.gd")
const ItemSounds := preload("res://scripts/fx/item_sounds.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const Wire := preload("res://scripts/util/wire.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")

const PLANNER_ITEMS := ["blueprint", "blueprint-book", "deconstruction-planner", "upgrade-planner"]
## A record's kind -> its item, whose open_sound / close_sound its window plays (W4).
const KIND_ITEMS := {"blueprint": "blueprint", "blueprint_book": "blueprint-book",
	"deconstruction_planner": "deconstruction-planner", "upgrade_planner": "upgrade-planner"}

## factorio_ui.gd (its model, player, picker, hand and messages). Untyped: no preload cycle.
var ui
var model  # planner_model.gd (ui.model.planners)
var library := BpLibrary.new()
var library_window := LibraryWindow.new()
var bp_window := BlueprintWindow.new()
var planner_window := PlannerWindow.new()
var book_window := BookWindow.new()
## Factorio's undo confirmation for an action more than a minute old (player_input.gd asks it).
var undo_confirm := UndoConfirm.new()
## The held planner's record (slot it came from: -1 the cursor's stack, else the main slot), {}
## until the mod has sent it.
var held_record := {}
var held_slot := 0
## That stack's own number (planner_model.gd write), 0 until known.
var held_no := 0
## The number the held stack must have (_hold_stack), 0 once looked at or when any will do.
var _held_want := 0
## I3: the library record take() put in the cursor, as a quickbar pin (ui_model.gd quickbar_recs), {}
## when the cursor's library stack came from elsewhere (a copy, a book's page).
var _held_pin := {}

var _preview_of := {}
## The prototypes _preview was made with: another game's (or a test's other world) makes it again.
var _preview_protos: Object = null
var _preview: Array = []
var _preview_tiles: Array = []
var _preview_shift := Vector2.ZERO
## The middle held_preview's offsets are from, in the blueprint's own positions (B4).
var _preview_mid := Vector2.ZERO
## Goes up whenever held_preview's list is made again (blueprint_preview.gd lays it out again).
var preview_version := 0
## held_preview's list being made (held_preview_step): what is listed now (0: nothing, the list is whole; 1: the
## entities; 2: the tiles; 3: their positions moved to the middle), how far, and the bounds so far.
const LIST_STEP := 32
var _list_stage := 0
var _list_i := 0
var _list_ents: Array = []
var _list_tiles: Array = []
var _list_lo := Vector2.ZERO
var _list_hi := Vector2.ZERO
var _list_plo := Vector2.ZERO  # the entities' positions alone: where the absolute snapping's middle was taken
var _list_phi := Vector2.ZERO
## A page is on its way out of a book (_take_page): until this time (ms), or its answer, no other is taken. (The answer
## comes in any case, planner_model.gd write; a big page goes in parts and takes seconds.)
const PAGE_WAIT := 60000
var _page_wait := 0
## The same for a blueprint on its way into a book (_put_into_book).
var _put_wait := 0
## Called once when the next write into an inventory slot (_on_saved) is answered: whether it was written.
var _slot_saved := Callable()
var _leaving := false
## Inventory blueprints' records for their tooltips' pictures (K11), asked of the bridge as a
## tooltip opens: slot -> [what the slot held then, the record ({} until it comes)].
var _slot_records := {}

var _string_box: Control
var _string_text: TextEdit
var _string_title: Label
var _string_ok: Button
var _string_mode := ""
## Select new contents in progress: the blueprint's slot (-1 the library one) and, for the library one, where
## it came from, so its window opens again on what was selected (one in the inventory is asked for anew).
var _reselect_slot := 0
var _reselect_source := {}
## The main slot of a new blueprint while it goes into the hand: open_slot asks for its record, held_changed doesn't.
var _opening_slot := 0
## W4: each window's item while it is open (window -> item), so it closes with the sound it opened with.
var _open_items := {}


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	model = ui.model.planners
	library_window.model = model
	library_window.library = library
	library_window.close_requested.connect(func() -> void: library_window.open(false))
	library_window.closed.connect(func() -> void: ui.window.hide_side(library_window))
	library_window.take_requested.connect(take)
	library_window.open_requested.connect(open_source)
	library_window.add_held_requested.connect(add_held)
	add_child(library_window)
	library.reread.connect(_on_library_reread)
	library.not_deleted.connect(_say_not_deleted)
	for w in [bp_window, planner_window, book_window]:
		if "picker" in w:
			w.picker = ui.picker
		w.close_requested.connect(w.close)
		w.saved.connect(_on_saved)
		w.deleted.connect(_on_deleted)
		w.export_requested.connect(func(r: Dictionary) -> void: show_string("export", BpString.encode(r)))
		w.copy_requested.connect(func(r: Dictionary) -> void:
			take_record_of(r)
			ui.hud_message("Copied %s into the cursor" % BpString.title(r)))
		add_child(w)
	for w in [planner_window, book_window]:
		w.closed.connect(func() -> void: ui.window.hide_side(w))
	bp_window.add_to_library.connect(func(r: Dictionary) -> void:
		library.add([], r)
		ui.hud_message("Added to My blueprints"))
	bp_window.reselect_requested.connect(reselect)
	for w in [bp_window, book_window]:
		w.upgrade_requested.connect(func() -> void: _with_upgrade_planner(func(planner: Dictionary) -> void:
			var n: int = w.apply_upgrade(planner)
			if w == book_window and bp_window.is_open() and str(bp_window.source.get("kind", "")) == "page" and is_same(bp_window.source.get("book"), w.source):
				BpString.upgrade(bp_window.source["was"], planner)  # the page an open window is of: found by its contents
			ui.hud_message("Upgraded %d entities with %s" % [n, BpString.title(planner)])))
	for w in [bp_window, planner_window, book_window]:
		w.visibility_changed.connect(_window_sound.bind(w))
	book_window.add_held_page.connect(_add_held_page)
	book_window.page_taken.connect(_take_page)
	book_window.page_open_requested.connect(func(page: Dictionary, i: int) -> void:
		book_window.source["now"] = book_window.record.duplicate(true)
		edit(page, {"kind": "page", "page": i, "was": page, "book": book_window.source}))
	_build_string_box()
	add_child(undo_confirm)
	model.stack_written.connect(_on_stack_written)
	model.sending.connect(func(title: String, share: float) -> void:
		if share >= 1.0:
			ui.hud_message("%s has arrived in the game" % title)
		elif share > 0.0:
			ui.hud_message("%s is still on its way to the game: %d%%" % [title, int(share * 100.0)])
		else:
			ui.hud_message("%s is still on its way to the game" % title))
	model.history_added.connect(func(h: int, what: String) -> void:
		if ui.player != null and ui.player.has_method("remember_mod"):
			ui.player.remember_mod(h, what))
	model.history_removed.connect(func(h: int) -> void:
		if ui.player != null and ui.player.has_method("forget_mod"):
			ui.player.forget_mod(h))
	_debug_options()


func _debug_options() -> void:
	for arg in Switches.args():
		var value := arg.get_slice("=", 1)
		if arg == "--ui=library":
			get_tree().create_timer(2.0).timeout.connect(func() -> void: open_library(true))
		elif arg.begins_with("--ui-library-tab="):
			get_tree().create_timer(2.5).timeout.connect(func() -> void: library_window.show_tab(value))
		elif arg.begins_with("--ui-import="):
			import_string(FileAccess.get_file_as_string(value))
		elif arg.begins_with("--ui-take="):
			get_tree().create_timer(4.0).timeout.connect(func() -> void: take({"kind": "library", "path": [int(value) - 1]}))
		elif arg == "--ui-place":
			get_tree().create_timer(7.0).timeout.connect(func() -> void:
				if ui.player != null and ui.player.has_ground:
					ui.player.place_blueprint(ui.player.blueprint_anchor(ui.player.ground), 1))
		elif arg.begins_with("--ui-planner="):
			get_tree().create_timer(4.0).timeout.connect(func() -> void: open_slot(int(value)))
		elif arg.begins_with("--ui-game-record="):
			get_tree().create_timer(4.0).timeout.connect(func() -> void: open_source({"kind": "game", "ix": int(value)}))


func _process(_delta: float) -> void:
	model.poll()


func _exit_tree() -> void:
	if Bridge.capture == null:  # (a test's commands went nowhere: nothing of it goes into My blueprints)
		leave()


## The world is being left: an open window's changes and what the game hasn't confirmed go into My blueprints.
func leave() -> void:
	_leaving = true
	library.set_block_signals(true)  # the quickbar and the library's window are going too
	planner_window.flush()
	book_window.flush()
	model.abandon("The game was left")
	library.finish()
	library.set_block_signals(false)
	_leaving = false


## W4: a blueprint's, book's or planner's window plays its item's open_sound as it opens and close_sound as
## it closes (Factorio's item-open / item-close); only its own showing and hiding, not the UI's around it.
## `--inv-move-sfx=off`: silent as before.
func _window_sound(w: Control) -> void:
	if w.visible == _open_items.has(w):
		return
	var item := str(KIND_ITEMS.get(BpString.kind(w.record), "")) if w.visible else str(_open_items[w])
	if w.visible:
		_open_items[w] = item
	else:
		_open_items.erase(w)
	if not ItemSounds.sounds_on or item == "":
		return
	var sound := ItemSounds.open_sound(item) if w.visible else ItemSounds.close_sound(item)
	if not sound.is_empty():
		Sfx.play_ui(str(sound[0]), float(sound[1]))


func is_open() -> bool:
	return library_window.is_open() or bp_window.is_open() or planner_window.is_open() or book_window.is_open() \
		or _string_box.visible or undo_confirm.is_open()


func close_all() -> void:
	library_window.open(false)
	bp_window.close()
	planner_window.close()
	book_window.close()
	_string_box.visible = false
	undo_confirm.close()


## Esc: the topmost of these first.
func escape() -> bool:
	if undo_confirm.is_open():
		undo_confirm.close()
	elif _string_box.visible:
		_string_box.visible = false
	elif bp_window.is_open():
		bp_window.close()
	elif planner_window.is_open():
		planner_window.close()
	elif book_window.is_open():
		book_window.close()
	elif library_window.is_open():
		library_window.open(false)
	else:
		return false
	return true


## A blueprint's, planner's or book's window is open: its changes go back to where it came from.
func editing() -> bool:
	return bp_window.is_open() or planner_window.is_open() or book_window.is_open()


## A window with a confirm button is open.
func has_confirm() -> bool:
	return undo_confirm.is_open() or _string_box.visible or bp_window.is_open()


## E: the confirm button of the topmost of them.
func confirm() -> void:
	if undo_confirm.is_open():
		undo_confirm.confirm()
	elif _string_box.visible:
		_on_string_ok()
	elif bp_window.is_open():
		bp_window.confirm()


func toggle_library() -> void:
	open_library(not library_window.is_open())


## The library joins the character's inventory as Factorio's window does.
func open_library(on: bool) -> void:
	if on:
		bp_window.close()
		library.catch_up()  # what another Zenith on this PC has added
		library_window.open(true)
		ui.window.show_side(library_window, library_window.title_text())
	else:
		library_window.open(false)


# --- the cursor -------------------------------------------------------------------------------

## A library record (or a game / player library record) into the cursor.
func take(source: Dictionary) -> void:
	_held_pin = {}
	var pin := pin_of(source)
	var hold_it := func(_r: Dictionary, _t: String, info: Dictionary) -> void:
		if str(info.get("err", "")) != "":
			_not_taken(str(info["err"]))
		elif str(info.get("item", "")) != "" and ui.player != null:
			ui.hand = {}
			ui.player.hold(str(info["item"]), -1)
			_held_pin = pin
	match str(source.get("kind", "")):
		"library":
			var r := library.record_at(source["path"])
			if not r.is_empty():
				model.write(-1, r, hold_it)
		"game", "player":
			model.take_record(str(source["kind"]), int(source["ix"]), hold_it)


## A new empty planner in the cursor (the upgrade planner shortcut without one in the inventory).
func give_new(kind: String) -> void:
	if ItemSounds.sounds_on:
		Sfx.play_utility("item_spawned")  # W4: Factorio's spawn-item for a planner made from nothing
	take_record_of(model.empty(kind))


## `keep`: there is no other copy of it (an imported string), so it goes into My blueprints when the game doesn't take it.
func take_record_of(r: Dictionary, keep := false) -> void:
	_held_pin = {}
	model.write(-1, r, func(_r: Dictionary, _t: String, info: Dictionary) -> void:
		if str(info.get("err", "")) != "":
			if keep:
				_keep_in_library(r, str(info["err"]))
			else:
				_not_taken(str(info["err"]))
		elif ui.player != null:
			ui.player.hold(str(info.get("item", "")), -1))


## A record didn't get into the cursor (it is still where it was taken from).
func _not_taken(why: String) -> void:
	if not _leaving:
		ui.hud_refuse(why)


## A click on a page of the open book. Factorio's hand owns the blueprint then and gives it to the inventory when it
## is emptied. The bridge's character has no cursor and slot -1 is no inventory (what is there is lost with the next
## take), so the page goes into a free inventory slot and is held from there, as a stack taken from a chest is
## (factorio_ui.gd _pick_up, I7): however the hand is emptied, the blueprint is in the inventory. The book loses the
## page once the bridge has answered that it is there. With no free slot the page stays, and the cursor gets a copy.
## What the player has picked up meanwhile stays in the hand.
func _take_page(page: Dictionary, i: int) -> void:
	var source: Dictionary = book_window.source
	if not _in_inventory(source):
		take_record_of(page)
		return
	if page_on_its_way():
		return
	if ui.model.knows_slots("main") and ui._slot_of("") == 0:
		_page_stays(page, "Inventory full")
		return
	var until := Time.get_ticks_msec() + PAGE_WAIT
	_page_wait = until
	var hand_then := _hand_now()
	var done := func(_r: Dictionary, _t: String, info: Dictionary) -> void:
		if _page_wait == until:
			_page_wait = 0
		var same_hand := _hand_now() == hand_then
		if str(info.get("err", "")) != "":
			if same_hand:
				_page_stays(page, str(info["err"]))
			elif not _leaving:
				ui.hud_message("%s: %s stays in the book" % [str(info["err"]), BpString.title(page)])
			return
		if is_same(book_window.source, source):  # still that book's window, or the last it showed
			book_window.take_out(page, i)
		if same_hand:
			_hold_stack(int(info.get("i", 0)), str(info.get("item", "")), int(info.get("no", 0)))
		else:
			ui.hud_message("%s is in the inventory" % BpString.title(page))
	model.write(0, page, done, 0)


## Whether a page is on its way into the inventory: it will be held from the slot the bridge names, so nothing is
## to be sorted meanwhile (factorio_ui.gd _auto_sort).
func page_on_its_way() -> bool:
	return Time.get_ticks_msec() < _page_wait


## Whether a book's window shows one in the inventory (or one inside such a book).
func _in_inventory(source: Dictionary) -> bool:
	var root := source
	while str(root.get("kind", "")) == "page":
		root = root.get("book", {})  # a book in a book
	return str(root.get("kind", "")) == "slot"


## What the player holds, to tell whether they have picked up something else since.
func _hand_now() -> Array:
	if ui.player == null:
		return []
	return [ui.held_item(), str(ui.player.get("cursor_tool")), str(ui.player.get("cursor_slot")), str(ui.hand.get("role", "")),
		int(ui.hand.get("index", 0))]


func _page_stays(page: Dictionary, why: String) -> void:
	if _leaving:
		return
	take_record_of(page)
	ui.hud_message("%s: %s stays in the book, the cursor has a copy" % [why, BpString.title(page)])


## A blueprint just written into main slot `slot`: held from there, also before the slots' next message shows it.
## `no`, its number (0: not known): held_changed lets go of it when that slot has another by then.
func _hold_stack(slot: int, item: String, no := 0) -> void:
	if ui.player == null or slot <= 0 or item == "":
		return
	_held_pin = {}
	ui.hand = {"role": "main", "index": slot, "n": 0, "unit": 0, "await": Time.get_ticks_msec(), "count": 1}
	ui.player.hold(item)
	_held_want = no


# --- I3: library records on the quickbar -------------------------------------------------------------

## A library source ({"kind": "library", "path"} or {"kind": "game" / "player", "ix", "item"}) as a
## quickbar pin: {"src", "path" | "ix", "item", "label", "ic"} ({} when it isn't there).
func pin_of(source: Dictionary) -> Dictionary:
	match str(source.get("kind", "")):
		"library":
			var path: Array = Wire.array(source.get("path")).map(func(v: Variant) -> int: return int(v))
			var r := library.record_at(path)
			if r.is_empty():
				return {}
			return {"src": "mine", "path": path, "item": BpString.item_of(r), "label": BpString.label(r), "ic": BpString.icons(r).slice(0, 4)}
		"game", "player":
			var kind := str(source["kind"])
			var ix := int(source.get("ix", 0))
			for e in (model.game_library if kind == "game" else model.player_library):
				if e is Array and (e as Array).size() >= 4 and int(e[0]) == ix:
					return {"src": kind, "ix": ix, "item": str(e[1]), "label": str(e[2]), "ic": Wire.array(e[3]).slice(0, 4)}
			if str(source.get("item", "")) != "":
				return {"src": kind, "ix": ix, "item": str(source["item"]), "label": "", "ic": []}
	return {}


## The pin of the library record the cursor holds, or {} (nothing from the library in the cursor).
func held_pin() -> Dictionary:
	if _held_pin.is_empty() or ui.player == null or ui.player.get("cursor_slot") == null:
		return {}
	if int(ui.player.get("cursor_slot")) != -1 or str(ui.player.get("cursor_item")) != str(_held_pin.get("item", "")):
		return {}
	return _held_pin


## Where a pin's record is now: its source for take(), {} when it is gone. A record of the client's
## library is looked for at its place, then by its kind and name anywhere in it (records moved since);
## at its place, one of its kind renamed since is taken as it.
func pin_source(rec: Dictionary) -> Dictionary:
	var item := str(rec.get("item", ""))
	var label := str(rec.get("label", ""))
	match str(rec.get("src", "")):
		"mine":
			var path: Array = Wire.array(rec.get("path")).map(func(v: Variant) -> int: return int(v))
			var r := library.record_at(path)
			if not r.is_empty() and BpString.item_of(r) == item and BpString.label(r) == label:
				return {"kind": "library", "path": path}
			for found in library.search(""):
				if BpString.item_of(found[1]) == item and BpString.label(found[1]) == label:
					return {"kind": "library", "path": found[0]}
			if not r.is_empty() and BpString.item_of(r) == item:
				return {"kind": "library", "path": path}
		"game", "player":
			var kind := str(rec["src"])
			var list: Array = model.game_library if kind == "game" else model.player_library
			if list.is_empty():
				return {"kind": kind, "ix": int(rec.get("ix", 0)), "item": item}  # not listed yet: as pinned
			for e in list:
				if e is Array and (e as Array).size() >= 3 and int(e[0]) == int(rec.get("ix", 0)) and str(e[1]) == item:
					return {"kind": kind, "ix": int(e[0]), "item": item}
			for e in list:
				if e is Array and (e as Array).size() >= 3 and str(e[1]) == item and str(e[2]) == label:
					return {"kind": kind, "ix": int(e[0]), "item": item}
	return {}


## What a pin's slot shows: the record as it is now ({"item", "label", "ic", "found"}).
func pin_view(rec: Dictionary) -> Dictionary:
	var source := pin_source(rec)
	var now := pin_of(source) if not source.is_empty() else {}
	if now.is_empty():
		return {"item": str(rec.get("item", "")), "label": str(rec.get("label", "")), "ic": Wire.array(rec.get("ic")), "found": not source.is_empty()}
	return {"item": str(now["item"]), "label": str(now["label"]), "ic": now["ic"], "found": true}


## Whether the cursor holds a pin's record.
func holds_pin(rec: Dictionary) -> bool:
	var held := held_pin()
	if held.is_empty():
		return false
	var source := pin_source(rec)
	return not source.is_empty() and UiModel.same_record(pin_of(source), held)


## The player picked up or put down a planner: fetches its record (book pages, filters).
func held_changed(item: String, slot: int) -> void:
	if slot != held_slot:
		_held_want = 0
	held_record = {}
	held_slot = slot
	held_no = 0
	if not PLANNER_ITEMS.has(item) or slot == 0 or slot == _opening_slot:
		return
	model.export_stack(slot, func(r: Dictionary, _t: String, info: Dictionary) -> void:
		if held_slot != slot:
			return
		held_record = r
		held_no = int(info.get("no", 0))
		var want := _held_want
		_held_want = 0
		if want > 0 and held_no != want and cursor_slot() == slot:
			held_record = {}  # moved away before it was in the hand: it is in the inventory, and this is another
			ui._drop_hand()
			ui.hud_message("The blueprint is in the inventory"))


## The held planner's record changed (blueprint_nudge.gd): into the stack it is held from.
func write_held(r: Dictionary) -> void:
	var done := func(_r: Dictionary, _t: String, info: Dictionary) -> void:
		if str(info.get("err", "")) != "" and not bool(info.get("over", false)):  # (a later change has this one in it)
			_keep_in_library(r, str(info["err"]))
	model.write(held_slot, r, done, held_no)


## An order that uses the held stack: after a change of it that is still on its way.
func use_held(slot: int, cmd: Dictionary) -> void:
	model.use(slot, cmd, held_no if held_slot == slot else 0)


## Shift+mouse wheel with a book held: the next (or previous) page becomes the active one.
func cycle_book(slot: int, step: int) -> void:
	if BpString.kind(held_record) != "blueprint_book" or slot == 0:
		return
	var pages := BpString.pages(held_record)
	if pages.is_empty():
		return
	var b := BpString.body(held_record)
	var at := 0
	for i in pages.size():
		if int(pages[i][0]) == int(b.get("active_index", 0)):
			at = i
	at = posmod(at + step, pages.size())
	b["active_index"] = int(pages[at][0])
	model.set_page(slot, int(pages[at][0]) + 1)  # (the book's slot: it can have empty ones)
	ui.hud_message("%s: %d / %d  %s" % [BpString.title(held_record), at + 1, pages.size(), BpString.title(pages[at][1])])


## The active page of the held book, or the held blueprint itself: {} when not known.
func held_blueprint() -> Dictionary:
	if BpString.kind(held_record) == "blueprint_book":
		var active := int(BpString.body(held_record).get("active_index", 0))
		for p in BpString.pages(held_record):
			if int(p[0]) == active:
				return p[1]
		return {}
	return held_record


## The held blueprint's snapping: {} without snap to grid, else {"grid": size, "absolute": bool,
## "offset": position-relative-to-grid} (Vector2s, tiles).
func held_snap() -> Dictionary:
	var b := BpString.body(held_blueprint())
	var snap = b.get("snap-to-grid")
	if not (snap is Dictionary):
		return {}
	var rel = b.get("position-relative-to-grid")
	return {"grid": Vector2(maxf(1.0, float(snap.get("x", 1))), maxf(1.0, float(snap.get("y", 1)))),
		"absolute": bool(b.get("absolute-snapping", false)),
		"offset": Vector2(float(rel.get("x", 0)), float(rel.get("y", 0))) if rel is Dictionary else Vector2.ZERO}


## How far a drag moves between two placements of the held blueprint (tiles, turned with the
## cursor's direction): its snap grid, else the size of what it holds, as Factorio's drag-building
## of blueprints spaces them.
func held_step(protos, dir: int) -> Vector2i:
	var snap := held_snap()
	if snap.is_empty():
		return entries_step(protos, held_preview(protos), dir)
	var size := Vector2i(snap["grid"])
	if posmod(dir, 8) == 4:
		size = Vector2i(size.y, size.x)
	return size


## The same for a list of entities ([{"p", "at", "d"}], held_preview's or the clipboard's): their footprint.
static func entries_step(protos, entries: Array, dir: int) -> Vector2i:
	var lo := Vector2(INF, INF)
	var hi := -lo
	for e in entries:
		var proto = protos.entity(int(e["p"]))
		var half := Vector2(proto.tile_size) * 0.5 if proto != null else Vector2(0.5, 0.5)
		if int(e["d"]) % 8 == 4:
			half = Vector2(half.y, half.x)
		lo = lo.min(e["at"] - half)
		hi = hi.max(e["at"] + half)
	if lo.x == INF:
		return Vector2i.ZERO
	var size := Vector2i((hi - lo).round())
	if posmod(dir, 8) == 4:
		size = Vector2i(size.y, size.x)
	return size


## A blueprint entity's direction (16-way). Rolling stock has an orientation instead (0-1,
## clockwise from north), so without this every train in a blueprint faced north (issue #13).
static func entity_direction(e: Dictionary) -> int:
	if e.has("orientation") and not e.has("direction"):
		return posmod(roundi(float(e["orientation"]) * 16.0), 16)
	return int(e.get("direction", 0))


## The held blueprint's (or book's active page's) entities for the cursor's preview
## (blueprint_preview.gd), as the clipboard's (ui_actions.lua send_clip): [{"p": proto id, "at":
## offset from the middle of what it covers (tiles), "d", "x": the model's extra (an underground's
## end), "f": Factorio's `mirror` on a machine}, ...], every entity. The middle is that of the
## entities' footprints and the tiles together, where Factorio holds a blueprint at the cursor
## (#21's clipboard measured in 2.1.23; tiles counted too, not measured).
func held_preview(protos) -> Array:
	held_preview_step(protos, -1)
	return _preview if not held_blueprint().is_empty() else []


## Whether held_preview has its whole list already (nothing held: nothing to list).
func held_preview_ready(protos) -> bool:
	var bp := held_blueprint()
	return bp.is_empty() or (_list_stage == 0 and _preview_is_of(bp, protos))


## How many of the held blueprint's entities and tiles are still to be listed.
func held_preview_left() -> int:
	return _list_ents.size() + _list_tiles.size() - (_list_i if _list_stage == 1 else 0)


## held_preview's list made for up to `allow` µs (-1: to its end); true once it is whole. 4,000 entities take
## 15 ms and more, so the cursor's preview has them listed over its frames; whoever needs the list now (a click)
## asks held_preview, which does the rest at once.
func held_preview_step(protos, allow: int) -> bool:
	var bp := held_blueprint()
	if bp.is_empty():
		return true
	var t0 := Time.get_ticks_usec()
	if not _preview_is_of(bp, protos):
		_list_begin(bp, protos)
	while _list_stage != 0:
		match _list_stage:
			1:
				_list_entities(protos)
			2:
				_list_corners()
			3:
				_list_centre()
		if allow >= 0 and _list_stage != 0 and Time.get_ticks_usec() - t0 > allow:
			return false
	return true


func _preview_is_of(bp: Dictionary, protos) -> bool:
	return (is_same(bp, _preview_of) or bp == _preview_of) and is_same(protos, _preview_protos)


func _list_begin(bp: Dictionary, protos) -> void:
	_preview_of = bp
	_preview_protos = protos
	_preview = []
	_preview_tiles = []
	_preview_shift = Vector2.ZERO
	preview_version += 1
	var b := BpString.body(bp)
	var ents = b.get("entities")
	var tiles = b.get("tiles")
	_list_ents = ents if ents is Array else []
	_list_tiles = tiles if tiles is Array else []
	_list_lo = Vector2(INF, INF)
	_list_hi = -_list_lo
	_list_plo = _list_lo
	_list_phi = _list_hi
	_list_i = 0
	_list_stage = 1


## The next LIST_STEP entities, their positions still the blueprint's own.
func _list_entities(protos) -> void:
	var end := mini(_list_i + LIST_STEP, _list_ents.size())
	for i in range(_list_i, end):
		if not (_list_ents[i] is Dictionary):
			continue
		var e: Dictionary = _list_ents[i]
		var proto = protos.entities_by_name.get(str(e.get("name", "")))
		var p = e.get("position")
		if proto == null or not (p is Dictionary):
			continue
		var at := Vector2(float(p.get("x", 0)), float(p.get("y", 0)))
		var d := entity_direction(e)
		var half := Vector2(proto.tile_size) * 0.5
		if posmod(roundi(d / 4.0), 2) == 1:
			half = Vector2(half.y, half.x)
		_list_lo = _list_lo.min(at - half)
		_list_hi = _list_hi.max(at + half)
		_list_plo = _list_plo.min(at)
		_list_phi = _list_phi.max(at)
		var entry := {"p": proto.id, "at": at, "d": d}
		var extra := {}
		if proto.type == "underground-belt" or proto.type == "linked-belt":
			extra["u"] = "o" if str(e.get("type", "input")) == "output" else "i"
		for key: String in ["recipe", "filters", "filter", "request_filters", "items"]:
			if e.has(key) and e[key] != null:
				extra[key] = e[key]
		if not extra.is_empty():
			entry["x"] = extra
		if bool(e.get("mirror", false)):
			entry["f"] = true
		_preview.append(entry)
	_list_i = end
	if end >= _list_ents.size():
		_list_i = 0
		_list_stage = 2


## The next LIST_STEP tiles' corners; after the last, the middle of it all.
func _list_corners() -> void:
	var end := mini(_list_i + LIST_STEP, _list_tiles.size())
	for i in range(_list_i, end):
		var p = _list_tiles[i].get("position") if _list_tiles[i] is Dictionary else null
		if not (p is Dictionary):
			continue
		var at := Vector2(float(p.get("x", 0)), float(p.get("y", 0)))
		_list_lo = _list_lo.min(at)
		_list_hi = _list_hi.max(at + Vector2.ONE)
		_preview_tiles.append(at)
	_list_i = end
	if end < _list_tiles.size():
		return
	_list_i = 0
	_list_ents = []
	_list_tiles = []
	_list_stage = 0 if _list_lo.x == INF else 3
	if _list_stage == 0:
		return
	_preview_mid = (_list_lo + _list_hi) * 0.5
	if _list_plo.x != INF:
		_preview_shift = _preview_mid - ((_list_plo + _list_phi) * 0.5).round()


## Positions from the middle: LIST_STEP * 4 of the entities, then of the tiles (little work each).
func _list_centre() -> void:
	var n := _preview.size()
	var end := mini(_list_i + LIST_STEP * 4, n + _preview_tiles.size())
	for i in range(_list_i, end):
		if i < n:
			_preview[i]["at"] = (_preview[i]["at"] as Vector2) - _preview_mid
		else:
			_preview_tiles[i - n] = (_preview_tiles[i - n] as Vector2) - _preview_mid
	_list_i = end
	if end >= n + _preview_tiles.size():
		_list_stage = 0


## The held blueprint's tiles for the preview: their corners, offsets from the middle (held_preview
## first).
func held_preview_tiles() -> Array:
	return _preview_tiles


## With absolute snapping (player_input.gd blueprint_preview_centre): how far the middle held_preview's
## offsets are from lies from the one its anchor was worked out for (the entities' positions' middle,
## rounded), so the preview stands where it stood before K11.
func held_shift() -> Vector2:
	return _preview_shift


## Where held_preview's offsets are from in the blueprint's own positions (B4: an absolutely snapped
## blueprint is drawn with this middle at the grid cell's corner plus it, as 2.1.24 builds it).
func held_mid() -> Vector2:
	return _preview_mid


## A blueprint's or book's picture for an inventory or quickbar slot's tooltip (slot.gd
## picture_for, K11): the inventory stack's record (a quickbar pin's: the first stack of its item),
## drawn once the bridge has sent it; null for slots elsewhere (a chest's: no export for them).
func tip_picture(s) -> Control:
	if s.has_meta("pin_rec"):  # I3: a quickbar slot's library record (the client's own library's only)
		var source := pin_source(s.get_meta("pin_rec"))
		if str(source.get("kind", "")) != "library":
			return null
		var path: Array = source["path"]
		var pin_picture := BlueprintPicture.new()
		pin_picture.protos = ui._protos()
		pin_picture.source = func() -> Dictionary: return library.record_at(path)
		return pin_picture
	var index := 0
	if str(s.slot_role) == "main":
		index = int(s.slot_index)
	elif str(s.slot_role) == "":
		index = _first_slot_of(str(s.item))
	if index <= 0:
		return null
	var picture := BlueprintPicture.new()
	picture.protos = ui._protos()
	picture.source = func() -> Dictionary: return slot_record(index)
	return picture


## The record of the blueprint or book in main slot `index` (1-based), or {} until the bridge has
## sent it: asked once per stack the slot holds (kept until the slot holds another, or the bridge
## says it was written).
func slot_record(index: int) -> Dictionary:
	var slots: Array = ui.model.main_slots
	if index < 1 or index > slots.size() or not (slots[index - 1] is Dictionary):
		return {}
	var stack: Dictionary = slots[index - 1]
	if not PLANNER_ITEMS.has(str(stack.get("item", ""))):
		return {}
	if held_slot == index and not held_record.is_empty():
		return held_record
	var held_now := "%s|%s|%s" % [stack.get("item", ""), stack.get("count", 0), str(stack.get("icons", []))]
	var got: Array = _slot_records.get(index, [])
	if not got.is_empty() and str(got[0]) == held_now:
		return got[1]
	_slot_records[index] = [held_now, {}]
	model.export_stack(index, func(r: Dictionary, _t: String, _info: Dictionary) -> void:
		var now: Array = _slot_records.get(index, [])
		if not now.is_empty() and str(now[0]) == held_now:
			_slot_records[index] = [held_now, r])
	return {}


func _first_slot_of(item: String) -> int:
	var slots: Array = ui.model.main_slots
	for i in slots.size():
		if slots[i] is Dictionary and str((slots[i] as Dictionary).get("item", "")) == item:
			return i + 1
	return 0


# --- windows ----------------------------------------------------------------------------------

## Right click on an inventory planner (or after Alt+B): its window, with what the mod exports.
func open_slot(slot: int) -> void:
	model.export_stack(slot, func(r: Dictionary, _t: String, info: Dictionary) -> void:
		if r.is_empty():
			ui.hud_refuse(str(info.get("err", "Nothing to open")))
		else:
			if slot == held_slot:
				held_record = r
				held_no = int(info.get("no", 0))
			edit(r, {"kind": "slot", "slot": slot, "no": int(info.get("no", 0))}))


func open_source(source: Dictionary) -> void:
	match str(source.get("kind", "")):
		"library":
			edit(library.record_at(source["path"]), source)
		"game", "player":
			model.export_record(str(source["kind"]), int(source["ix"]), func(r: Dictionary, _t: String, info: Dictionary) -> void:
				if r.is_empty():
					ui.hud_refuse(str(info.get("err", "That record can't be read")))
				else:
					edit(r, source))


func edit(r: Dictionary, source: Dictionary) -> void:
	if ui.window == null:
		return
	if bp_window.protos == null:
		bp_window.protos = ui._protos()
	match BpString.kind(r):
		"blueprint":
			# Over the book (a page) or on its own.
			if str(source.get("kind", "")) != "page":
				planner_window.close()
				book_window.close()
			bp_window.edit(r, source)
		"blueprint_book":
			bp_window.close()
			planner_window.close()
			book_window.edit(r, source)
			ui.window.show_side(book_window, book_window.title_text())
		"deconstruction_planner", "upgrade_planner":
			bp_window.close()
			if str(source.get("kind", "")) == "page":
				# The book's changes so far go with the page's (see _on_saved).
				book_window.flush()
			book_window.close()
			planner_window.edit(r, source)
			ui.window.show_side(planner_window, planner_window.title_text())


## A book's source has the book as it was last written, or as it was when a page's window opened (`now`): a page
## saved after the book's window has closed goes into that.
func _on_saved(r: Dictionary, source: Dictionary) -> void:
	if BpString.kind(r) == "blueprint_book":
		source["now"] = r
	match str(source.get("kind", "")):
		"slot":
			var then := _slot_saved
			_slot_saved = Callable()
			var done := func(_r: Dictionary, _t: String, info: Dictionary) -> void:
				if bool(info.get("over", false)):
					_keep_in_library(r, str(info["err"]))  # the window's later changes are on their way to the item
				elif str(info.get("err", "")) != "":
					_keep_copy(r, source, str(info["err"]))
				elif int(info.get("no", 0)) > 0:
					source["slot"] = int(info["i"])  # where it is now, and the number it has now
					source["no"] = int(info["no"])
				if then.is_valid():
					then.call(str(info.get("err", "")) == "")
			model.write(int(source["slot"]), r, done, int(source.get("no", 0)))
		"library":
			source["path"] = library.set_record(source["path"], r)
		"page":
			# A book's page: into the open book, or into the book's record written back.
			var i := int(source["page"])
			var book: Dictionary = source.get("book", {})
			if book_window.is_open() and is_same(book_window.source, book):
				book_window.set_page(i, r, source.get("was", {}))
			elif book.has("now"):
				var whole: Dictionary = book["now"].duplicate(true)
				BookWindow.put_page(whole, i, r, source.get("was", {}))
				_on_saved(whole, book)
			source["was"] = r  # what it is found by the next time
		_:
			# The game's and the player's tabs can be read but not written through the API: keep a copy.
			library.add([], r)
			ui.hud_message("Saved a copy to My blueprints")


## An edit that couldn't be written back (its item left the inventory while the window was open): kept in My
## blueprints. The window, if it is still open, goes on with that copy.
func _keep_copy(r: Dictionary, source: Dictionary, why: String) -> void:
	if str(source.get("kind", "")) == "library":
		source["path"] = library.set_record(source["path"], r)  # kept already, by the write before this one
		return
	var path := _keep_in_library(r, why)
	var now: Dictionary = source.get("now", {})
	source.clear()
	source["kind"] = "library"
	source["path"] = path
	if not now.is_empty():
		source["now"] = now


func _keep_in_library(r: Dictionary, why: String) -> Array:
	var path := library.add([], r)
	if not _leaving:
		ui.hud_message("%s: your changes are kept as a copy in My blueprints (%s)" % [why, BpString.title(r)])
	return path


## Another Zenith on this PC wrote My blueprints: what the open windows show is looked up in what is there now. A
## record that is gone or changed there has no place ([]): saving it adds it again. The library's window and the quickbar
## show the new list at once: what is clicked or deleted next goes by its places.
func _on_library_reread(where: Callable) -> void:
	var done: Array = []
	for from: Dictionary in [bp_window.source, planner_window.source, book_window.source, _reselect_source]:
		var source := from
		while str(source.get("kind", "")) == "page":
			source = source.get("book", {})
		if str(source.get("kind", "")) == "library" and not done.any(func(d: Dictionary) -> bool: return is_same(d, source)):
			done.append(source)
			var at: Variant = where.call(source["path"], true)
			source["path"] = at if at is Array else []
	var place: Variant = where.call(library_window.path, false)
	library_window.path = place if place is Array else []
	library.changed.emit()


func _say_not_deleted() -> void:
	ui.hud_message("Another Zenith has changed or deleted it: nothing was deleted here")


func _on_deleted(source: Dictionary) -> void:
	match str(source.get("kind", "")):
		"library":
			var path: Array = source["path"]
			if path.is_empty():
				_say_not_deleted()
				return
			library.remove(path.slice(0, path.size() - 1), int(path[-1]))
		"slot":
			# Factorio's red trash button destroys the item, in the hand too: no other one takes its place there.
			var slot := int(source["slot"])
			var no := int(source.get("no", 0))
			if cursor_slot() == slot and (no == 0 or held_no == 0 or held_no == no):
				ui._drop_hand()
			model.delete(slot, no)
			if ItemSounds.sounds_on:
				Sfx.play_utility("item_deleted")  # W4


## The mod wrote a stack. A fresh one (Alt+B's selection made a blueprint, or Select new contents
## filled one) opens its window.
func _on_stack_written(_q: int, slot: int, item: String, fresh: bool) -> void:
	_slot_records.erase(slot)
	if fresh and slot != 0 and item == "blueprint":
		ui.hold_sorting()
		var again := slot == _reselect_slot and not _reselect_source.is_empty()
		if again and slot > 0:
			# (New contents for one in the inventory: its window again, with the number the item has now.)
			_reselect_slot = 0
			_reselect_source = {}
			open_slot(slot)
		elif again:
			var from := _reselect_source
			_reselect_slot = 0
			_reselect_source = {}
			model.export_stack(slot, func(r: Dictionary, _t: String, _info: Dictionary) -> void:
				if not r.is_empty():
					edit(r, from))
		elif slot > 0:
			_opening_slot = slot  # the window's request serves the hand too
			ui.hold_new_blueprint(slot)
			_opening_slot = 0
			open_slot(slot)
			return
	if slot == held_slot and slot != 0:
		held_changed(item, slot)


## Factorio's "Select new contents": the blueprint goes into the cursor as the blueprint tool, and
## the area dragged becomes its contents (`copy` with `to`); its window then opens again. A
## blueprint that isn't in the inventory goes through the library stack (-1).
func reselect(r: Dictionary, source: Dictionary) -> void:
	bp_window.close()
	if ui.player == null:
		return
	var start := func(slot: int, no: int) -> void:
		_reselect_slot = slot
		_reselect_source = source
		ui.close_all()
		ui.player.hold_tool("blueprint")
		ui.player.reselect_slot = slot
		ui.player.set("reselect_no", no)
		ui.hud_message("Select the new contents for %s" % BpString.title(r))
	if str(source.get("kind", "")) == "slot":
		start.call(int(source["slot"]), int(source.get("no", 0)))
	else:
		model.write(-1, r, func(_r: Dictionary, _t: String, info: Dictionary) -> void:
			if str(info.get("err", "")) == "":
				start.call(-1, 0)
			elif not _leaving:
				edit(r, source)  # its window again, with what was changed in it
				ui.hud_refuse(str(info["err"])))


## The upgrade planner for "Upgrade items and entities": the one in the cursor, else the first in
## the inventory.
func _with_upgrade_planner(then: Callable) -> void:
	if BpString.kind(held_record) == "upgrade_planner":
		then.call(held_record)
		return
	var slot := 0
	for i in ui.model.main_slots.size():
		if ui.model.main_slots[i].get("item", "") == "upgrade-planner":
			slot = i + 1
			break
	if slot == 0:
		ui.hud_refuse("No upgrade planner: hold one or keep one in the inventory")
		return
	model.export_stack(slot, func(r: Dictionary, _t: String, _info: Dictionary) -> void:
		if BpString.kind(r) == "upgrade_planner":
			then.call(r))


## The slot of the planner in the cursor: the clipboard (-2), the library's (-1), the one picked
## up, or the first of that item; 0 for none.
func cursor_slot() -> int:
	var p = ui.player
	if p == null:
		return 0
	var tool = p.get("cursor_tool")
	if tool != null and str(tool) == "paste":
		return -2
	if tool != null and str(tool) != "":
		return 0
	if not PLANNER_ITEMS.has(str(p.cursor_item)):
		return 0
	var held = p.get("cursor_slot")
	if held != null and int(held) != 0:
		return int(held)
	if not ui.hand.is_empty() and ui.hand["role"] == "main":
		return int(ui.hand["index"])
	for i in ui.model.main_slots.size():
		if ui.model.main_slots[i].get("item", "") == p.cursor_item:
			return i + 1
	return 0


## Saves the clipboard's copied selection (Ctrl+C) into main inventory slot `to` (0: first empty
## slot) as a blueprint item, playing the inventory sound and clearing the cursor.
func save_clipboard(to := 0) -> bool:
	if cursor_slot() != -2:
		return false
	var on_saved := func(_r: Dictionary, _t: String, info: Dictionary) -> void:
		var err := str(info.get("err", ""))
		if err != "":
			ui.hud_refuse(err)
	model.save_stack(-2, to, on_saved)
	ui._play_move_sfx("blueprint")
	ui._drop_hand()
	return true


## A click on the library's grid: the held planner is added there (a copy).
func add_held(path: Array) -> void:
	var slot := cursor_slot()
	if slot == 0:
		return
	var was_paste := slot == -2
	var on_exported := func(r: Dictionary, _t: String, _info: Dictionary) -> void:
		if not r.is_empty():
			library.add(path, r)
			ui.hud_message("Added %s to the library" % BpString.title(r))
			if was_paste:
				ui._play_move_sfx("blueprint")
				if ui.player != null and str(ui.player.get("cursor_tool")) == "paste":
					ui._drop_hand()
	model.export_stack(slot, on_exported)


func _add_held_page() -> void:
	var slot := cursor_slot()
	if slot == 0 or (slot != -2 and str(ui.player.cursor_item) != "blueprint"):
		return
	if slot > 0 and _in_inventory(book_window.source):
		_put_into_book(slot)
		return
	var was_paste := slot == -2
	var on_exported := func(r: Dictionary, _t: String, _info: Dictionary) -> void:
		if BpString.kind(r) == "blueprint":
			book_window.add_page(r)
			if was_paste:
				ui._play_move_sfx("blueprint")
				if ui.player != null and str(ui.player.get("cursor_tool")) == "paste":
					ui._drop_hand()
	model.export_stack(slot, on_exported)


## The held inventory blueprint goes into the open book, as in Factorio: the book is written with it at once, and once
## the bridge has answered that it is, the stack is destroyed, by its number. A mod that knows no numbers: a copy, as before.
func _put_into_book(slot: int) -> void:
	if Time.get_ticks_msec() < _put_wait:
		return
	_put_wait = Time.get_ticks_msec() + PAGE_WAIT
	var source: Dictionary = book_window.source
	model.export_stack(slot, func(r: Dictionary, _t: String, info: Dictionary) -> void:
		_put_wait = 0
		if BpString.kind(r) != "blueprint" or not is_same(book_window.source, source):
			return
		book_window.add_page(r)
		var no := int(info.get("no", 0))
		if no <= 0:
			return
		_put_wait = Time.get_ticks_msec() + PAGE_WAIT
		_slot_saved = func(written: bool) -> void:
			_put_wait = 0
			if not written:
				return  # the book with the page is in My blueprints, the stack stays
			if cursor_slot() == slot:
				ui._play_move_sfx("blueprint")
				ui._drop_hand()
			model.delete(slot, no)
		book_window.flush()
		if _slot_saved.is_valid():  # it went elsewhere (the book is a copy in My blueprints by now)
			_slot_saved = Callable()
			_put_wait = 0)


# --- import and export strings ----------------------------------------------------------------

func _build_string_box() -> void:
	var w: Array = MenuKit.window("Import string", true)
	_string_box = w[0]
	_string_box.name = "StringBox"
	_string_box.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_string_box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_string_box.grow_vertical = Control.GROW_DIRECTION_BOTH
	_string_box.z_index = 10
	_string_box.visible = false
	_string_title = (w[1] as VBoxContainer).get_child(0).get_child(0)
	(w[2] as Button).pressed.connect(func() -> void: _string_box.visible = false)
	_string_text = TextEdit.new()
	_string_text.custom_minimum_size = Kit.pxv(520, 220)
	_string_text.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	(w[1] as VBoxContainer).add_child(_string_text)
	var buttons: Array = MenuKit.dialog_buttons("Cancel", "Import")
	(buttons[1] as Button).pressed.connect(func() -> void: _string_box.visible = false)
	_string_ok = buttons[2]
	_string_ok.name = "Import"
	_string_ok.pressed.connect(_on_string_ok)
	(w[1] as VBoxContainer).add_child(buttons[0])
	add_child(_string_box)


## "import": an empty box for a string; "export": the string, selected and copied.
func show_string(mode: String, text: String) -> void:
	_string_mode = mode
	_string_title.text = "Import string" if mode == "import" else "Export string"
	_string_ok.text = "Import" if mode == "import" else "Close"
	_string_text.text = text
	_string_text.editable = mode == "import"
	_string_box.visible = true
	_string_box.reset_size()
	if mode == "export":
		DisplayServer.clipboard_set(text)
		_string_text.select_all()
		ui.hud_message("Copied to the clipboard")
	_string_text.grab_focus.call_deferred()


func _on_string_ok() -> void:
	if _string_mode == "import":
		import_to_cursor(_string_text.text)
	_string_box.visible = false


## Factorio's Import string (the shortcut): the blueprint, book or planner goes into the cursor.
func import_to_cursor(text: String) -> bool:
	var r := BpString.decode(text)
	if r.is_empty():
		ui.hud_refuse("That isn't a blueprint string")
		return false
	if BpString.version_of(r) != 0:
		model.version = maxi(model.version, BpString.version_of(r))
	take_record_of(r, true)
	return true


## Adds a pasted exchange string to My blueprints, where the library shows (--ui-import).
func import_string(text: String) -> bool:
	var r := BpString.decode(text)
	if r.is_empty():
		ui.hud_refuse("That isn't a blueprint string")
		return false
	if BpString.version_of(r) != 0:
		model.version = maxi(model.version, BpString.version_of(r))
	var path: Array = library_window.path if library_window.tab == "mine" else []
	library.add(path, r)
	if library_window.tab != "mine":
		library_window.show_tab("mine")
	ui.hud_message("Imported %s" % BpString.title(r))
	return true
