extends Node
## Recipe tooltips' item stats asked for ahead, in the background after join (owner: "it shouldn't need
## to make a call for a recipe that is always the same").
##
## A recipe slot's tooltip is its recipe's lines (ingredients, time, products, total raw: all from the
## `recipes` list the client already holds, the have/need counts from the inventory) and then its
## product's stats (Slot.info -> factorio_ui.item_info), which come from the product's Factoriopedia item
## page. Before, that page was asked for on the first hover, so the first tooltip of every recipe came
## without its stats. Here every recipe's products' pages are asked for once the recipes are known, two at a
## time (the bridge answers them under its work budget, requests.lua, whose queue holds 32), the
## hand-craftable ones first. Pages are prototype data: kept for the session in ui_model.pedia_pages and on
## disk by PediaCache under the mod-graphics fingerprint (`gf`), so a later session with the same mods asks
## for none, and a mod change (a new fingerprint) empties them and they are asked for again.
## `--recipe-cache=off`: nothing asked ahead, each page on the first hover as before.

const Switches := preload("res://scripts/switches.gd")

## Pages asked for and not answered at once (ours and the player's), at most.
const IN_FLIGHT := 2
## An ask older than this is taken as lost (ui_model.pedia_page asks again after 3 s).
const LOST_MSEC := 3000
## Without a fingerprint (no `gf`: an old bridge, the mock) start this long after the recipes came.
const NO_FP_WAIT_MSEC := 5000

static var enabled := Switches.on("--recipe-cache")
## Pages asked for ahead since start (tests and the probe).
static var asked_total := 0

var model: Object = null
var _queue: Array = []  # item names still to ask for
var _dirty := false
var _fp := ""  # the fingerprint the queue was made under
var _recipes_msec := -1


func _init(ui_model: Object = null) -> void:
	model = ui_model
	name = "RecipeAhead"


func _ready() -> void:
	if not enabled or model == null:
		set_process(false)
		return
	model.recipes_changed.connect(_on_recipes)
	model.pedia_index_changed.connect(func() -> void: _dirty = true)
	if not model.recipes.is_empty():
		_on_recipes()


func _on_recipes() -> void:
	_dirty = true
	if _recipes_msec < 0:
		_recipes_msec = Time.get_ticks_msec()


## Whether anything is still to be asked for (tests).
func busy() -> bool:
	return _dirty or not _queue.is_empty()


func _process(_delta: float) -> void:
	var fp := str(model.get("_pedia_fp"))
	if fp == "" and (_recipes_msec < 0 or Time.get_ticks_msec() - _recipes_msec < NO_FP_WAIT_MSEC):
		return  # the disk cache for this game's mods may still be loading: don't ask for what it holds
	if fp != _fp:
		_fp = fp
		_dirty = true
	if _dirty:
		_dirty = false
		_fill()
	if _queue.is_empty():
		return
	var waiting: int = model.pedia_waiting(LOST_MSEC)
	while waiting < IN_FLIGHT and not _queue.is_empty():
		var item := str(_queue.pop_front())
		if model.pedia_pages.has("item/" + item):
			continue
		model.pedia_page("item", item)
		asked_total += 1
		waiting += 1


## The products of every recipe, the hand-craftable ones' first, without the pages already held; only
## items once Factoriopedia's index is known (a fluid has no item page).
func _fill() -> void:
	var items := {}
	for e in model.pedia_index:
		if e is Dictionary and str(e.get("kind", "")) == "item":
			items[str(e["name"])] = true
	var seen := {}
	var first: Array = []
	var later: Array = []
	for r in model.recipes:
		if not (r is Dictionary):
			continue
		for p in r.get("products", []):
			if not (p is Array and (p as Array).size() >= 1):
				continue
			var item := str(p[0])
			if seen.has(item) or model.pedia_pages.has("item/" + item) or (not items.is_empty() and not items.has(item)):
				continue
			seen[item] = true
			(first if bool(r.get("hand", true)) else later).append(item)
	_queue = first + later
