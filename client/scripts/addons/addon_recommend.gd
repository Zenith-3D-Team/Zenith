extends RefCounted
## "Recommended add-ons" (docs/ADDONS.md "Model add-ons and recommendations"): when the world's mods
## are ones an installed, switched-off add-on names in its addon.json "recommends_for", a small window
## offers to switch it on ("Enable" / "Not now", "Don't ask again"). Nothing is ever switched on
## without that click. "Enable" and "Don't ask again" are kept
## (settings.cfg [interface] addon_recommend_done), "Not now" until Zenith closes. Off with Settings >
## Interface "Recommend add-ons for a world's mods" or --addon-recommend=off; test, bench and headless
## runs show none unless --addon-recommend=on. Owned by addon_host.gd.
##
## Zenith's own placeholder model packs (data/mod_placeholder_packs.json) are named as placeholders,
## and one that is out and isn't installed is offered for download: unofficial, the mod's authors
## credited, the page of their one repository opened in the browser only on a click (Zenith itself
## downloads nothing). Out is what the file says ("published"), or what GitHub says when the player lets
## Zenith check for updates by itself (placeholder_check.gd); else nothing is asked and nothing said.
## --addon-placeholders=off offers no download; =all takes unpublished entries too (testing).

const AddonLoader := preload("res://scripts/addons/addon_loader.gd")
const PlaceholderCheck := preload("res://scripts/addons/placeholder_check.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")

## Arguments that mark a test, probe or bench run.
const RUN_MARKS := ["--settings-file=", "--screenshot=", "--stutter-probe"]
const PACKS_PATH := "res://data/mod_placeholder_packs.json"
## Before a download offer's id in the answers ("Not now" and addon_recommend_done).
const DOWNLOAD_KEY := "download:"
const UNOFFICIAL := "Unofficial placeholder models, not made or endorsed by the mod's author. Zenith's launcher has them too, under Model packs > Mods."

## Opens a web page in the player's browser (tests replace it).
static var open_url := Callable(OS, "shell_open")
static var _packs: Array = []
static var _packs_read := false

## The window is up: the mouse shows for it (player_input.gd, addon_host.gd windows_open()).
static var window_open := false

var host = null  # addon_host.gd
## The window, or null.
var window: Control = null
var _asked := false  # a world was loaded and hasn't been looked at
var _later := {}  # ids answered "Not now" (until Zenith closes)
var _check: PlaceholderCheck = null  # made when it first asks
var _waiting := false  # a world's offers wait for its answer
## Whether GitHub may be asked which packs are out, and where (tests replace both).
var may_ask := func() -> bool: return PlaceholderCheck.allowed()
var ask_at := PlaceholderCheck.URL


func setup(of) -> void:
	host = of


## A world's welcome: looked at once the game's nodes are there and no menu covers them.
func world_loaded() -> void:
	_asked = true


## addon_host.gd _process, in a game.
func tick() -> void:
	if not _asked or window != null or host.menu_open():
		return
	_asked = false
	if allowed(Switches.args(), Switches.value("--addon-recommend"), bool(Settings.get_value("interface", "addon_recommend")),
			DisplayServer.get_name() == "headless"):
		offer(host._game_mods(), Switches.value("--addon-placeholders", "on"))


## The window for a world with these mods, when there is something to offer. GitHub is asked first when it may be and
## one of the packs would be offered if it is out: then tick() comes here again with the answer (update_check.gd's time
## limit at most).
func offer(mods: Dictionary, mode: String) -> void:
	if mode == "on" and (_check == null or _check.busy) \
			and not downloads(host.addons, mods, done_ids(), _later, placeholder_packs(), "all").is_empty():
		if _check == null and may_ask.call():
			_check = PlaceholderCheck.new()
			_check.url = ask_at
			host.add_child(_check)
			_check.done.connect(func() -> void:
				_asked = _asked or _waiting
				_waiting = false)
			_check.ask()
		if _check != null:
			_waiting = true
			return
	show_for(offers_for(host.addons, mods, done_ids(), _later, _known_packs(), mode))


## The packs with "published" as GitHub said, where it did.
func _known_packs() -> Array:
	if _check == null or not _check.known:
		return placeholder_packs()
	return placeholder_packs().map(func(p: Dictionary) -> Dictionary:
		return p.merged({"published": _check.ids.has(str(p.get("id", "")))}, true))


## Whether this run offers add-ons at all: the switch wins (=off never, =on even in a test run);
## else the setting, and no headless, test or bench run.
static func allowed(args: PackedStringArray, forced: String, setting: bool, headless: bool) -> bool:
	if forced == "off":
		return false
	if forced == "on":
		return true
	if not setting or headless:
		return false
	for arg: String in args:
		for mark: String in RUN_MARKS:
			if arg.begins_with(mark):
				return false
	return true


static func done_ids() -> Array:
	var saved: Variant = Settings.get_value("interface", "addon_recommend_done")
	return saved if saved is Array else []


## The placeholder packs Zenith knows of (PACKS_PATH), read once; [] when it can't be read.
static func placeholder_packs() -> Array:
	if not _packs_read:
		_packs_read = true
		var j: Variant = JSON.parse_string(FileAccess.get_file_as_string(PACKS_PATH))
		if j is Dictionary and (j as Dictionary).get("packs") is Array:
			_packs = (j["packs"] as Array).filter(func(p: Variant) -> bool: return p is Dictionary)
			for p: Dictionary in _packs:
				p.merge({"download_url": str(j.get("download_url", "")), "published": bool(j.get("published", false))})
	return _packs


## Everything the window lists for a world: installed add-ons to enable, then packs to download.
static func offers_for(addons: Array, mods: Dictionary, done: Array, later: Dictionary, packs: Array,
		mode: String) -> Array:
	var placeholder_ids: Array = packs.map(func(p: Dictionary) -> String: return str(p.get("id", "")))
	return matches(addons, mods, done, later, placeholder_ids) + downloads(addons, mods, done, later, packs, mode)


## Published placeholder packs for the world's mods that aren't installed (mode "all": unpublished
## ones too; "off": none). [{id, name, mods, authors, pages, url, download: true}].
static func downloads(addons: Array, mods: Dictionary, done: Array, later: Dictionary, packs: Array,
		mode: String) -> Array:
	var out: Array = []
	if mode == "off":
		return out
	var installed := {}
	for m: Dictionary in addons:
		installed[str(m["id"])] = true
	for p: Dictionary in packs:
		var id := str(p.get("id", ""))
		var url := str(p.get("download_url", ""))
		if id == "" or installed.has(id) or done.has(id) or done.has(DOWNLOAD_KEY + id) \
				or later.has(DOWNLOAD_KEY + id) or not url.begins_with("https://"):
			continue
		if mode != "all" and not bool(p.get("published", false)):
			continue
		var names: Array = p.get("mods", [])
		var authors: Array = p.get("mod_authors", [])
		var links: Array = p.get("mod_urls", [])
		var titles: Array = p.get("mod_titles", [])
		var offer := {"id": id, "name": str(p.get("name", id)), "mods": [], "titles": [], "authors": [],
			"pages": [], "page_authors": [], "url": url, "download": true}
		var paged := {}  # [title, author] with a page button: one for mods that share both
		for i in names.size():
			if not mods.has(names[i]):
				continue
			offer["mods"].append(str(names[i]))
			var title := str(titles[i]) if i < titles.size() else str(names[i])
			var author := str(authors[i]) if i < authors.size() else ""
			if not offer["titles"].has(title):
				offer["titles"].append(title)
			if author != "" and not offer["authors"].has(author):
				offer["authors"].append(author)
			if i < links.size() and str(links[i]).begins_with("https://") and not paged.has([title, author]):
				paged[[title, author]] = true
				offer["pages"].append(str(links[i]))
				offer["page_authors"].append(author)
		if not offer["mods"].is_empty():
			out.append(offer)
	return out


## The names the window shows for the mods the placeholder packs know: {mod name: name} (`mod_titles`).
## Display names, not always the portal's titles: the four Cargo Ships mods are all "Cargo Ships", so
## the window names the set once.
static func mod_titles(packs: Array) -> Dictionary:
	var out := {}
	for p: Dictionary in packs:
		var names: Array = p.get("mods", [])
		var titles: Array = p.get("mod_titles", [])
		for i in mini(names.size(), titles.size()):
			out[str(names[i])] = str(titles[i])
	return out


## What to offer: [{id, name, mods: [the world's mods it names]}], for add-ons that load, are off
## and weren't answered. An id in `placeholder_ids` is named "(placeholder)".
static func matches(addons: Array, mods: Dictionary, done: Array, later: Dictionary,
		placeholder_ids: Array = []) -> Array:
	var out: Array = []
	for m: Dictionary in addons:
		var id := str(m["id"])
		if not bool(m["ok"]) or done.has(id) or later.has(id) or AddonLoader.enabled(m):
			continue
		var named: Array = (m.get("recommends_for", []) as Array).filter(func(mod: Variant) -> bool: return mods.has(mod))
		if not named.is_empty():
			var title := str(m["name"])
			if placeholder_ids.has(id) and not title.to_lower().contains("placeholder"):
				title += " (placeholder)"
			out.append({"id": id, "name": title, "mods": named})
	return out


## The window for `offers` (nothing for none).
func show_for(offers: Array) -> void:
	if offers.is_empty() or window != null:
		return
	var made: Array = MenuKit.window("Add-ons for this world's mods", true)
	var frame: Control = made[0]
	var box: VBoxContainer = made[1]
	frame.name = "AddonRecommendWindow"
	var installed := false
	var placeholders := false
	# The offers scroll (_fit) so the answers under them stay on the screen.
	var scroll := ScrollContainer.new()
	scroll.name = "addon-recommend-scroll"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	# The bar's room is kept even when it isn't shown: a list that got wider without it wrapped into fewer
	# lines, which changed the height _fit gave, which brought the bar back, for ever (the client crashed).
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_RESERVE
	var list := VBoxContainer.new()
	list.add_theme_constant_override("separation", Kit.px(8))
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(list)
	box.add_child(scroll)
	var titles := mod_titles(placeholder_packs())
	for offer: Dictionary in offers:
		if offer.has("download"):
			placeholders = true
			_download_rows(list, offer)
			continue
		installed = true
		var shown := PackedStringArray()
		for mod: Variant in offer["mods"]:
			var title := str(titles.get(str(mod), mod))
			if not shown.has(title):
				shown.append(title)
		var line := _wrapped("%s, for %s" % [offer["name"], ", ".join(shown)])
		line.name = "addon-offer-" + str(offer["id"])
		list.add_child(line)
	if placeholders:
		var note := _wrapped(UNOFFICIAL)
		note.name = "addon-placeholder-note"
		list.add_child(note)
	var never := MenuKit.checkbox("Don't ask again", false)
	never.name = "addon-recommend-never"
	box.add_child(never)
	var row: Array = MenuKit.dialog_buttons("Not now", "Enable" if installed else "")
	var not_now: Button = row[1]
	var enable: Button = row[2]
	not_now.name = "addon-recommend-later"
	box.add_child(row[0])
	var later := func() -> void:
		Sfx.play_ui("gui-back")
		answer(offers, false, never.button_pressed)
	not_now.pressed.connect(later)
	(made[2] as Button).pressed.connect(later)  # the title bar's cross: the same as "Not now"
	if enable != null:
		enable.name = "addon-recommend-enable"
		enable.pressed.connect(func() -> void:
			Sfx.play_ui("gui-click")
			answer(offers, true, never.button_pressed))
	window = frame
	window_open = true
	host.ui_root.add_child(frame)
	# Top right, clear of the middle of the view and the quickbar.
	frame.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	frame.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	frame.offset_top = Kit.px(120)
	frame.offset_right = -Kit.px(16)
	frame.offset_left = frame.offset_right
	# Wrapped lines know their height only once laid out, and the screen can change.
	var fit := _fit.bind(frame, scroll, list)
	list.minimum_size_changed.connect(fit, CONNECT_DEFERRED)
	host.ui_root.resized.connect(fit, CONNECT_DEFERRED)
	frame.tree_exiting.connect(func() -> void: host.ui_root.resized.disconnect(fit))
	fit.call_deferred()
	host.windows_changed()


## The list as tall as its offers, or as what the screen leaves under the window's top.
func _fit(frame, scroll, list) -> void:  # untyped: a queued call can come after the window is freed
	if not is_instance_valid(frame) or not frame.is_inside_tree():
		return
	var around: float = frame.get_combined_minimum_size().y - scroll.get_combined_minimum_size().y
	var room: float = host.ui_root.size.y - frame.offset_top - around - Kit.px(16)
	var height: float = minf(list.get_combined_minimum_size().y, maxf(room, Kit.px(80)))
	if not is_equal_approx(height, scroll.custom_minimum_size.y):
		scroll.custom_minimum_size.y = height
		frame.reset_size()


## A pack to download: what it is for and whose mod, then its download page and the mod pages.
func _download_rows(box: VBoxContainer, offer: Dictionary) -> void:
	var id := str(offer["id"])
	var mods := ", ".join(PackedStringArray(offer["titles"]))
	var by := "" if offer["authors"].is_empty() else " by %s" % "; ".join(PackedStringArray(offer["authors"]))
	var line := _wrapped("%s: you can download these placeholder models for %s%s." % [offer["name"], mods, by])
	line.name = "addon-offer-" + id
	box.add_child(line)
	var row := HFlowContainer.new()
	row.add_theme_constant_override("h_separation", Kit.px(8))
	row.add_theme_constant_override("v_separation", Kit.px(4))
	var get_it := MenuKit.button("Download")
	get_it.name = "addon-download-" + id
	get_it.tooltip_text = str(offer["url"])
	get_it.pressed.connect(_open.bind(str(offer["url"])))
	row.add_child(get_it)
	var pages: Array = offer["pages"]
	for i in pages.size():
		# With more than one, each says whose mod it opens.
		var who := str(offer["page_authors"][i]).get_slice(" (", 0)
		var page := MenuKit.button("Mod page" if pages.size() == 1 else "Mod page (%s)" % who)
		page.name = "addon-modpage-" + id + ("" if i == 0 else "-%d" % (i + 1))
		page.tooltip_text = str(pages[i])
		page.pressed.connect(_open.bind(str(pages[i])))
		row.add_child(page)
	box.add_child(row)


static func _wrapped(text: String) -> Label:
	var label := Kit.label(text)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = Kit.px(420)
	return label


func _open(url: String) -> void:
	Sfx.play_ui("gui-click")
	open_url.call(url)


## A button's answer: `enable` switches the offered add-ons on (the player's consent).
func answer(offers: Array, enable: bool, never: bool) -> void:
	var done: Array = done_ids().duplicate()
	for offer: Dictionary in offers:
		# A download's answer is kept apart: once installed, the add-on is still offered to Enable.
		var id := (DOWNLOAD_KEY if offer.has("download") else "") + str(offer["id"])
		# Enable says nothing about a download: that one is only kept with "Don't ask again".
		if never or (enable and not offer.has("download")):
			if not done.has(id):
				done.append(id)
		else:
			_later[id] = true
	if enable or never:
		Settings.set_value("interface", "addon_recommend_done", done)
	close()
	if enable:
		for offer: Dictionary in offers:
			if not offer.has("download"):
				host.set_enabled(str(offer["id"]), true)


## Also when the game ends.
func close() -> void:
	_asked = false
	_waiting = false
	window_open = false
	if window != null and is_instance_valid(window):
		window.queue_free()
		host.windows_changed()
	window = null
