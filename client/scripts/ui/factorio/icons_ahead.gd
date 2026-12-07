extends Node
## Icons read ahead on worker threads, so the first open of the technology window (T) and the inventory (E)
## no longer reads them from disk inside the slots' first draw (R&D v032-first-open: T's first open was
## 669-804 ms, 602-609 of it 277 technology icons read at 2.2 ms each on the main thread; E's 106 item icons
## 27.8 ms of a 58-82 ms open).
##
## - Technologies: once `techs` arrive, every technology's icon (ItemIcons.texture_for_kind("technology"),
##   what GuiAssets.tech_icon() draws) is read on the WorkerThreadPool a few at a time and stored on the main
##   thread, with the caches' stamps (ModGraphics.generation, ModelPacks.icons_version) as Kit.icon_request
##   does: a read made under an older graphics list or pack order is dropped and read again. An icon asked
##   for while its read is running waits for that one read (finish(), from GuiAssets.tech_icon); one not
##   started yet is read at once as before. Never a blank or a late icon.
## - Items: the inventory's items, the recipes' icons and the science packs the technologies cost, read the
##   same way (ItemIcons.load_any_images_uncached, what Kit.icon_request reads) and stored with store_any(), so
##   Kit.item_icon() answers from the caches; a name Kit is already reading is left to Kit.
## Workers make only the pictures; the textures are made on the main thread as each read is stored (the headless
## renderer's texture store isn't thread-safe: textures made on workers there broke other textures).
##
## Owner's choice: plain read-ahead at full size (~92 MB of technology textures held from join instead of
## from the first T open); smaller list textures are a later step.
## `--icons-ahead=off`: nothing read ahead, every icon read when first drawn, as before.

const ItemIcons := preload("res://scripts/world/item_icons.gd")
const Switches := preload("res://scripts/switches.gd")
## Loaded, not preloaded: kit.gd preloads gui_assets.gd, which preloads this file.
const KIT_PATH := "res://scripts/ui/factorio/kit.gd"

## Reads running at once (a technology's 2-3 ms of one worker, an item's ~0.3 ms).
const TECH_IN_FLIGHT := 3
const ITEM_IN_FLIGHT := 4

static var enabled := not Switches.has("--icons-ahead=off")
## "technology:<name>" or "any:<name>" -> [task, holder [picture(s)], ModGraphics.generation, ModelPacks.icons_version]
static var _jobs := {}
## Icons read ahead and stored since start (tests and the probe).
static var tech_stored := 0
static var items_stored := 0

var model: Object = null
var _kit = null  # kit.gd (untyped: its static members read by name)
var _tech_queue: Array = []  # technology names still to read
var _item_queue: Array = []  # item names still to ask Kit for
var _techs_dirty := false
var _items_dirty := false
var _stamps := [-1, -1]  # ModGraphics.generation, ModelPacks.icons_version of the last scan


func _init(ui_model: Object = null) -> void:
	model = ui_model
	name = "IconsAhead"


func _ready() -> void:
	if not enabled or model == null:
		set_process(false)
		return
	_kit = load(KIT_PATH)
	model.research_changed.connect(func() -> void: _techs_dirty = true)
	model.inventory_changed.connect(func() -> void: _items_dirty = true)
	model.recipes_changed.connect(func() -> void: _items_dirty = true)
	_techs_dirty = true
	_items_dirty = true


## Waits for a technology's read if one is running and stores it (GuiAssets.tech_icon, before it reads the icon
## itself): the icon is then in the caches unless the read was stale, when the caller reads it as before.
static func finish(kind: String, name: String) -> void:
	var key := kind + ":" + name
	if not _jobs.has(key):
		return
	var job: Array = _jobs[key]
	_jobs.erase(key)
	WorkerThreadPool.wait_for_task_completion(job[0])
	_store(key, job)


## Whether any read of ours is running or queued (tests).
func busy() -> bool:
	return _techs_dirty or _items_dirty or not _jobs.is_empty() or not _tech_queue.is_empty() or not _item_queue.is_empty()


## A finished read into the caches, its texture(s) made here on the main thread.
static func _store(key: String, job: Array) -> void:
	if int(job[2]) != ItemIcons.ModGraphics.generation or int(job[3]) != ItemIcons.ModelPacks.icons_version:
		return  # read under another graphics list or pack order: the next scan reads it again
	if key.begins_with("technology:"):
		ItemIcons.store_kind("technology", key.substr(11), ItemIcons.texture_of(job[1][0]))
		tech_stored += 1
	else:
		var name := key.substr(4)
		if not ItemIcons.any_ready(name):
			ItemIcons.store_any(name, ItemIcons.textures_of_any(job[1][0]))
		items_stored += 1


func _process(_delta: float) -> void:
	var stamps := [ItemIcons.ModGraphics.generation, ItemIcons.ModelPacks.icons_version]
	if stamps != _stamps:
		_stamps = stamps
		_techs_dirty = true
		_items_dirty = true
	if _techs_dirty:
		_techs_dirty = false
		_scan_techs()
	if _items_dirty:
		_items_dirty = false
		_scan_items()
	_pump()


func _scan_techs() -> void:
	_tech_queue.clear()
	var techs: Dictionary = model.get("techs")
	for t in techs:
		var tech := str(t)
		if not _jobs.has("technology:" + tech) and not ItemIcons.kind_ready("technology", tech):
			_tech_queue.append(tech)
	# The window's list shows technologies by their order: those first.
	var by_order := func(a: String, b: String) -> bool:
		return str(techs[a].get("order", "")) < str(techs[b].get("order", ""))
	_tech_queue.sort_custom(by_order)
	_items_dirty = true  # the science packs they cost


func _scan_items() -> void:
	var names := {}
	for s in model.get("main_slots"):
		if s is Dictionary and not s.is_empty():
			names[str(s.get("item", ""))] = true
	var others: Dictionary = model.get("other_slots")
	for role in others:
		for s in others[role]:
			if s is Dictionary and not s.is_empty():
				names[str(s.get("item", ""))] = true
	for r in model.get("recipes"):
		if not r is Dictionary:
			continue
		names[str(r.get("name", ""))] = true  # a recipe's own icon (crafting_panel.gd _icon_item)
		var products = r.get("products", [])
		if products is Array and products.size() == 1 and products[0] is Array and not (products[0] as Array).is_empty():
			names[str(products[0][0])] = true
	var techs: Dictionary = model.get("techs")
	for t in techs:
		for ing in techs[t].get("ingredients", []):
			if ing is Array and not ing.is_empty():
				names[str(ing[0])] = true
	names.erase("")
	_item_queue.clear()
	for n: String in names:
		if not ItemIcons.any_ready(n) and not _jobs.has("any:" + n):
			_item_queue.append(n)


## Stores finished reads and starts new ones, technologies first.
func _pump() -> void:
	var techs := 0
	for key: String in _jobs.keys():
		var job: Array = _jobs[key]
		if WorkerThreadPool.is_task_completed(job[0]):
			WorkerThreadPool.wait_for_task_completion(job[0])
			_jobs.erase(key)
			_store(key, job)
		elif key.begins_with("technology:"):
			techs += 1
	while techs < TECH_IN_FLIGHT and not _tech_queue.is_empty():
		var tech: String = _tech_queue.pop_front()
		if ItemIcons.kind_ready("technology", tech):
			continue  # drawn (and read on the main thread) meanwhile
		_start("technology", tech)
		techs += 1
	var kit_jobs: Dictionary = _kit._icon_jobs
	while _jobs.size() - techs < ITEM_IN_FLIGHT and not _item_queue.is_empty():
		var item: String = _item_queue.pop_front()
		if ItemIcons.any_ready(item) or kit_jobs.has(item):
			continue  # read meanwhile, or Kit reading it already
		_start("any", item)


func _start(kind: String, name: String) -> void:
	ItemIcons.prepare_for_threads()
	var holder := [null]
	var read: Callable
	if kind == "technology":
		read = func() -> void: holder[0] = ItemIcons.load_kind_image_uncached("technology", name)
	else:
		read = func() -> void: holder[0] = ItemIcons.load_any_images_uncached(name)
	_jobs[kind + ":" + name] = [WorkerThreadPool.add_task(read, false, "icon ahead"), holder,
		ItemIcons.ModGraphics.generation, ItemIcons.ModelPacks.icons_version]


## A quit or a disconnect while reads run: wait for them, so no worker is left reading into freed state.
func _exit_tree() -> void:
	_tech_queue.clear()
	_item_queue.clear()
	for key: String in _jobs.keys():
		WorkerThreadPool.wait_for_task_completion((_jobs[key] as Array)[0])
	_jobs.clear()
