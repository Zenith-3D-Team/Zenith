extends SceneTree
## icons_ahead.gd (v032-first-open task S): technology icons read on worker threads after `techs` arrive and
## the inventory's/recipes' item icons asked of Kit, so the first T/E open draws from the caches.
##  - a worker-read technology icon is the same picture GuiAssets.tech_icon() makes on the main thread;
##  - the items, recipes' icons and science packs end up in Kit's caches;
##  - a tech_icon() asked while its read runs waits for that read (no second read);
##  - a read under an older graphics list is dropped and read again;
##  - --icons-ahead=off (enabled = false): nothing read before the window draws;
##  - leaving the tree mid-read (a quit, a disconnect) leaves no read running.
## With a Factorio install in reach real icons; without one (CI) the same paths with null icons. Run headless:
##   godot --headless --path client -s res://tests/icons_ahead_test.gd
## Prints "ICONS AHEAD FAILS: 0" when all pass; quits with 1 otherwise.

const IconsAhead := preload("res://scripts/ui/factorio/icons_ahead.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")

## Plain icons, a levelled one with its bonus badge (composed), and one the index doesn't know.
const TECHS := ["automation", "logistics-2", "mining-productivity-1", "steel-processing", "no-such-tech-xyz"]

var _fails := 0


## The parts of ui_model.gd icons_ahead.gd reads (ui_model.gd itself needs the Bridge autoload).
class FakeModel:
	extends RefCounted
	signal research_changed
	signal inventory_changed
	signal recipes_changed
	var techs := {}
	var techs_rev := 0
	var main_slots: Array = []
	var other_slots := {}
	var recipes: Array = []


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	_run.call_deferred()


func _model(techs: Array) -> FakeModel:
	var m := FakeModel.new()
	var d := {}
	var i := 0
	for t: String in techs:
		d[t] = {"order": "a%03d" % i, "state": 1, "ingredients": [["automation-science-pack", 1]], "prerequisites": []}
		i += 1
	m.techs = d
	m.main_slots = [{"item": "iron-plate", "count": 50}, {}, {"item": "copper-cable", "count": 7}]
	m.recipes = [{"name": "iron-gear-wheel", "products": [["iron-gear-wheel", 1]]},
		{"name": "basic-oil-processing", "products": [["heavy-oil", 1], ["petroleum-gas", 1]]}]
	return m


## Bytes of a texture's picture (the CPU copy when kept, else read back), or [] for none.
func _pixels(t: Texture2D) -> PackedByteArray:
	if t == null:
		return PackedByteArray()
	var img: Image = t.get_meta(ItemIcons.CPU_IMAGE_META) if t.has_meta(ItemIcons.CPU_IMAGE_META) else t.get_image()
	return img.get_data() if img != null else PackedByteArray([1])


## Kit.item_icon(n)'s texture made on the main thread past the caches (its item, else other kinds' icon).
func _main_item(n: String) -> Texture2D:
	var t := ItemIcons.load_uncached(n)
	if t == null:
		var kinds: Dictionary = ItemIcons.load_any_uncached(n)[1]
		for k: String in kinds:
			if kinds[k] != null:
				return kinds[k]
	return t


func _run_until_idle(node: Node) -> bool:
	for i in 600:
		await process_frame
		if not node.busy():
			return true
	return false


func _run() -> void:
	ItemIcons.factorio_data_dir()
	var have_install := ItemIcons.data_dir != ""
	IconsAhead.enabled = true

	# 1. Read ahead: every technology and item ends up in the caches, without a draw.
	var model := _model(TECHS)
	for t: String in TECHS:
		_check(not ItemIcons.kind_ready("technology", t), "%s not cached at the start" % t)
	var node: Node = IconsAhead.new(model)
	root.add_child(node)
	var t0 := Time.get_ticks_msec()
	_check(await _run_until_idle(node), "the reads end")
	print("read ahead: %d technologies, %d items in %d ms" % [IconsAhead.tech_stored, IconsAhead.items_stored, Time.get_ticks_msec() - t0])
	for t: String in TECHS:
		_check(ItemIcons.kind_ready("technology", t), "%s read ahead" % t)
	for n in ["iron-plate", "copper-cable", "iron-gear-wheel", "basic-oil-processing", "automation-science-pack"]:
		_check(ItemIcons.any_ready(n), "%s read ahead (Kit)" % n)
	_check(IconsAhead._jobs.is_empty() and Kit._icon_jobs.is_empty(), "nothing left reading")

	# 2. The worker's pictures equal the main thread's (the same path GuiAssets.tech_icon() takes).
	for t: String in TECHS:
		var ahead := ItemIcons.texture_for_kind("technology", t)
		var main_read := ItemIcons.load_kind_uncached("technology", t)
		_check((ahead == null) == (main_read == null), "%s: worker and main thread agree on having an icon" % t)
		_check(_pixels(ahead) == _pixels(main_read), "%s: the same picture" % t)
		_check(GuiAssets.tech_icon(t) == ahead if ahead != null else true, "%s: tech_icon draws the read-ahead texture" % t)
	# (Without an install there is no picture to compare: Kit draws a colour swatch where _main_item has none.)
	if not have_install:
		print("skip: no Factorio install: the worker's item icons against the main thread's not checked")
	for n in ["iron-plate", "iron-gear-wheel", "basic-oil-processing"]:
		if have_install:
			_check(_pixels(Kit.item_icon(n)) == _pixels(_main_item(n)), "%s: the worker's item icon is the main thread's" % n)
	if have_install:
		_check(ItemIcons.texture_for_kind("technology", "automation") != null, "the install's automation icon")
		_check(ItemIcons.texture_for_kind("technology", "mining-productivity-1") != null, "a composed (badged) icon")
		_check(_pixels(ItemIcons.texture_for_kind("technology", "logistics-2")).size() >= 256 * 256 * 4,
			"the picture compared is the real one (not an unreadable stand-in)")
	model.techs = {}  # nothing more to queue below
	node.queue_free()
	await process_frame

	# 3. Asked for while its read runs: tech_icon waits for that one read.
	var probe: Node = IconsAhead.new(_model([]))
	root.add_child(probe)
	await process_frame
	probe._start("technology", "electronics")
	var job: Array = IconsAhead._jobs["technology:electronics"]
	var before := IconsAhead.tech_stored
	var drawn := GuiAssets.tech_icon("electronics")
	_check(not IconsAhead._jobs.has("technology:electronics"), "the running read taken, not left")
	_check(IconsAhead.tech_stored == before + 1, "the running read stored (not read a second time)")
	var job_image: Image = job[1][0]
	_check(_pixels(drawn) == (job_image.get_data() if job_image != null else PackedByteArray()), "tech_icon gives the worker's picture")
	probe.queue_free()
	await process_frame

	# 4. A read finished under an older graphics list is dropped (the next scan reads it again).
	var stale: Node = IconsAhead.new(_model([]))
	root.add_child(stale)
	await process_frame
	stale._start("technology", "optics")
	var sjob: Array = IconsAhead._jobs["technology:optics"]
	ItemIcons.ModGraphics.generation += 1
	WorkerThreadPool.wait_for_task_completion(sjob[0])
	IconsAhead._jobs.erase("technology:optics")
	IconsAhead._store("technology:optics", sjob)
	_check(not ItemIcons.kind_ready("technology", "optics"), "a stale read not stored")
	stale.model.techs = {"optics": {"order": "a", "ingredients": []}}
	_check(await _run_until_idle(stale), "the read again ends")
	_check(ItemIcons.kind_ready("technology", "optics"), "read again under the new list")
	stale.queue_free()
	await process_frame

	# 5. --icons-ahead=off: nothing read before the window draws.
	IconsAhead.enabled = false
	var off_techs := ["military", "turrets", "stone-wall"]
	var off_model := _model(off_techs)
	off_model.main_slots = [{"item": "stone", "count": 1}]
	off_model.recipes = []
	var off: Node = IconsAhead.new(off_model)
	root.add_child(off)
	var stored0 := IconsAhead.tech_stored
	for i in 30:
		await process_frame
	for t: String in off_techs:
		_check(not ItemIcons.kind_ready("technology", t), "off: %s not read before it is drawn" % t)
	_check(IconsAhead._jobs.is_empty() and IconsAhead.tech_stored == stored0, "off: no read started")
	_check(not ItemIcons.any_ready("stone"), "off: no item read")
	off.queue_free()
	await process_frame
	IconsAhead.enabled = true

	# 6. Leaving the tree mid-read leaves nothing running.
	var many: Array = ["military", "turrets", "stone-wall", "logistics", "electronics-2", "fast-inserter",
		"oil-processing", "plastics", "advanced-circuit", "sulfur-processing"]
	var quit_node: Node = IconsAhead.new(_model(many))
	root.add_child(quit_node)
	await process_frame
	_check(not IconsAhead._jobs.is_empty() or not have_install, "mid-read: reads running")
	root.remove_child(quit_node)
	_check(IconsAhead._jobs.is_empty(), "after leaving: no technology read left")
	_check(Kit._icon_jobs.is_empty(), "after leaving: no item read left")
	quit_node.free()

	# 7. (lt-main-trim-s5, --icons-ahead-scan) Research progress (research_changed with the same technology list) scans
	# nothing again; a new list (techs_rev) does; `old` scans on every research_changed as before.
	for old in [false, true]:
		IconsAhead.scan_old = old
		var sm := _model(TECHS)
		var sn: Node = IconsAhead.new(sm)
		root.add_child(sn)
		await _run_until_idle(sn)
		var t_scans := IconsAhead.tech_scans
		var i_scans := IconsAhead.item_scans
		for i in 20:
			sm.research_changed.emit()
			await process_frame
		var mode := "old" if old else "list"
		if old:
			_check(IconsAhead.tech_scans - t_scans == 20 and IconsAhead.item_scans - i_scans == 20,
				"old: every research_changed scans again (%d, %d)" % [IconsAhead.tech_scans - t_scans, IconsAhead.item_scans - i_scans])
		else:
			_check(IconsAhead.tech_scans == t_scans and IconsAhead.item_scans == i_scans,
				"list: research progress scans nothing (%d, %d)" % [IconsAhead.tech_scans - t_scans, IconsAhead.item_scans - i_scans])
		sm.techs_rev += 1
		sm.techs["no-such-tech-new"] = {"order": "z", "state": 1, "ingredients": [], "prerequisites": []}
		t_scans = IconsAhead.tech_scans
		sm.research_changed.emit()
		await process_frame
		_check(IconsAhead.tech_scans == t_scans + 1, "%s: a new technology list scans again" % mode)
		sm.inventory_changed.emit()
		i_scans = IconsAhead.item_scans
		await process_frame
		_check(IconsAhead.item_scans == i_scans + 1, "%s: an inventory change scans the items" % mode)
		root.remove_child(sn)
		sn.free()
	IconsAhead.scan_old = false

	print("ICONS AHEAD FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
