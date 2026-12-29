extends SceneTree
## Headless check that what Zenith says about things is what Factorio says (Nauvis round, "facts"):
## 1. results with a chance (uranium-235 0.7%) in the crafting tooltip, from `rdet` and from a Factoriopedia page, on
##    the pointer's card and in a machine's product slot; half a plate from a recycled gear wheel;
## 2. a planet's values with the game's own units (Vulcanus 40 m/s², 4000 hPa, 25 %; robot energy ×5) on its page, in
##    the strip under the character and in "Can't build here"; the page's own recipes, contents, asteroids, technology;
## 3. things' own localised names from `names` (tree-02-red is a "Red tree") through locale files read from a folder laid
##    out as Factorio's data, core's and English for the gaps too; the same with the real files when Factorio is on this
##    PC, skipped with a word when not; forgotten with a bridge that sends none;
## 4. an old bridge's Factoriopedia pages are not read from the disk for a new one.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/facts_text_test.gd
## Prints "FACTS TEXT FAILS: 0" when all pass; quits with 1 otherwise.

const TestWatchdog := preload("res://tests/test_watchdog.gd")
const TestEnv := preload("res://tests/test_env.gd")
const Info := preload("res://scripts/ui/factorio/info_text.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const SurfaceConditions := preload("res://scripts/ui/factorio/surface_conditions.gd")
const PediaCache := preload("res://scripts/ui/factorio/pedia_cache.gd")

const URANIUM := [["item", "uranium-235", 0.007], ["item", "uranium-238", 0.993]]
const CHANCES := [[0.007, 1, 1], [0.993, 1, 1]]

var _passes := 0
var _fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		_passes += 1
	else:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestWatchdog.watch(self)
	TestEnv.isolate("facts_text_test")
	_run.call_deferred()


func _first(lines: Array) -> Array:
	return lines.map(func(l): return str(l[0]))


## The texts of every label under a node, in order.
func _texts(node: Node) -> Array:
	var out: Array = []
	for c in node.get_children():
		if c is Label:
			out.append((c as Label).text)
		out.append_array(_texts(c))
	return out


## The things of every slot under a node: "kind/name".
func _things(node: Node) -> Array:
	var out: Array = []
	for c in node.get_children():
		if c is Button and c.get("thing") != null and c.get("kind") != null:
			out.append("%s/%s" % [c.get("kind"), c.get("thing")])
		out.append_array(_things(c))
	return out


## What the bridge sends for a red tree, a floor, a barrel's recipe and mods' things.
const NAMES := [["entity", "tree-01", ["entity-name.tree"]], ["entity", "tree-02-red", ["entity-name.tree-red"]],
	["recipe", "water-barrel", ["recipe-name.fill-barrel", ["fluid-name.water"]]],
	["tile", "red-refined-concrete", ["", ["color.red"], " ", ["tile-name.refined-concrete"]]],
	["item", "parameter-3", ["parameter-x", "3"]],
	["entity", "my-tree", "Oak"], ["fluid", "my-fluid", ["", "Glowing ", ["fluid-name.water"]]],
	["entity", "my-chest", ["", "[quality=rare] ", "Big [color=red]chest[/color]"]], ["entity", "tree-09", ["entity-name.no-such-text"]]]


## The locale read anew from `data` (a folder as Factorio's data; "" none) in `language`.
func _locale_from(data: String, language: String) -> void:
	ItemIcons.data_dir = data
	ItemIcons._searched = true
	LocaleNames.language = language
	LocaleNames.forget_texts()
	LocaleNames._load()


func _write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _names_with_own_files(m: Object) -> void:
	var data := ProjectSettings.globalize_path("user://facts-data")
	_write(data + "/core/locale/en/core.cfg", "minutes=__1__ __plural_for_parameter__1__{1=minute|rest=minutes}__\n[color]\nred=Red\n[description]\n"
		+ "extra-count-factor=__1__% chance of additional product\n[modifier-description]\nunlock-quality=Unlocks the __1__ quality.\n"
		+ "change-recipe-productivity=__1__ productivity: __2__\nspace-location-discovery=Discovers the location __1__.\n"
		+ "[gui-alert-tooltip]\ndestroyed=__1__ __plural_for_parameter__1__{1=thing|rest=things}__ gone\n[alerts-config-gui]\nname-custom=Own alert\n"
		+ "[gui-rocket-silo]\nplatform-needs-starter-pack=[img=x] __1__ isn't there\n[factoriopedia]\nused-in=Goes into\n")
	_write(data + "/base/locale/en/base.cfg", "parameter-x=Parameter __1__\n[equipment-name]\nmy-belt=Belt of mine\n[entity-name]\ntree=Tree\ntree-red=Red tree\n[fluid-name]\nwater=Water\n"
		+ "[recipe-name]\nfill-barrel=Fill __1__ barrel\nsteel-plate=Steel plate\n[tile-name]\nrefined-concrete=Refined concrete\n[quality-name]\nrare=Rare\n"
		+ "[space-location-name]\nvulcanus=Vulcanus\n")
	# A language with gaps: no fill-barrel, no tree-red.
	_write(data + "/core/locale/xx/core.cfg", "minutes=__1__ __plural_for_parameter__1__{1=Minute|rest=Minuten}__\n[color]\nred=Rot\n[description]\nextra-count-factor=__1__% mehr\n"
		+ "[gui-alert-tooltip]\ndestroyed=__1__ __plural_for_parameter__1__{ends in 11,12,13,14=viele|ends in 1=eins|ends in 2,3,4=paar|rest=viele}__\n")
	_write(data + "/base/locale/xx/base.cfg", "[entity-name]\ntree=Baum\n[fluid-name]\nwater=Wasser\n[tile-name]\nrefined-concrete=Stahlbeton\n")
	LocaleNames.forget_names()
	m.handle({"t": "names", "part": 1, "parts": 2, "l": NAMES.slice(0, 5)})
	m.handle({"t": "names", "part": 2, "parts": 2, "l": NAMES.slice(5)})
	_locale_from(data, "en")
	check(LocaleNames.entity("tree-01") == "Tree" and LocaleNames.entity("tree-02-red") == "Red tree" and LocaleNames.entity("my-tree") == "Oak",
		"trees by their own names: %s, %s, %s" % [LocaleNames.entity("tree-01"), LocaleNames.entity("tree-02-red"), LocaleNames.entity("my-tree")])
	check(LocaleNames.tile("red-refined-concrete") == "Red Refined concrete" and Info.display_name("tile", "red-refined-concrete") == "Red Refined concrete",
		"a coloured floor's, the colour from core's file: %s" % LocaleNames.tile("red-refined-concrete"))
	check(LocaleNames.recipe("water-barrel") == "Fill Water barrel" and LocaleNames.item("water-barrel") == "Water barrel"
		and LocaleNames.item("parameter-3") == "Parameter 3", "a recipe's, not its item's; a text before the first header: %s, %s"
		% [LocaleNames.recipe("water-barrel"), LocaleNames.item("parameter-3")])
	check(LocaleNames.recipe("my-belt") == "Belt of mine" and LocaleNames.item("my-belt") == "Belt of mine", "equipment's recipe is called as the equipment")
	check(LocaleNames.item("my-fluid") == "Glowing Water" and Info.display_name("fluid", "my-fluid") == "Glowing Water",
		"a fluid's own name, where items and fluids are named alike: %s" % LocaleNames.item("my-fluid"))
	check(LocaleNames.entity("my-chest") == "Big chest", "no rich text marks in a name: %s" % LocaleNames.entity("my-chest"))
	check(LocaleNames.entity("tree-09") == "Tree 09", "a name no locale has falls back: %s" % LocaleNames.entity("tree-09"))
	check(LocaleNames.names_containing(["entity-name"], "oak") == ["my-tree"] and LocaleNames.names_containing(["recipe-name"], "fill water") == ["water-barrel"]
		and LocaleNames.names_containing(["item-name"], "oak").is_empty(), "the map search finds things by their own names")
	check(Info.effect_line(["unlock-quality", "rare", 0])[0] == "Unlocks the Rare quality."
		and Info.effect_line(["change-recipe-productivity", "steel-plate", 0.1])[0] == "Steel plate productivity: +10%"
		and Info.effect_line(["unlock-space-location", "vulcanus", 0])[0] == "Discovers the location Vulcanus.",
		"core's technology effects name their thing: %s" % [Info.effect_line(["change-recipe-productivity", "steel-plate", 0.1])])
	var Alerts: Variant = load("res://scripts/ui/factorio/alerts.gd")
	check(Alerts.sentence_of("destroyed", 1) == "1 thing gone" and Alerts.sentence_of("destroyed", 2) == "2 things gone",
		"an alert's sentence in the game's words: %s" % Alerts.sentence_of("destroyed", 2))
	check(Alerts.sentence_of("attack", 2) == "2 entities are being damaged." and Alerts.sentence_of("launch", 1) == "1 rocket silo can't launch.",
		"ours where the game has none: %s" % Alerts.sentence_of("attack", 2))
	check(Alerts.title_of("custom|coal||") == "Own alert" and Alerts.title_of("custom|coal||Out of coal") == "Out of coal" and Alerts.title_of("fire") == "Turret fire",
		"and its name, but a speaker's own message: %s" % Alerts.title_of("custom|coal||"))
	check(LocaleNames.words("gui-rocket-silo.platform-needs-starter-pack", "x", ["Ship 7"]) == "Ship 7 isn't there"
		and LocaleNames.words("gui-rocket-silo.none", "ours", ["Ship 7"]) == "ours", "a text with a name put in, its picture left out: %s"
		% LocaleNames.words("gui-rocket-silo.platform-needs-starter-pack", "x", ["Ship 7"]))
	var page: Control = (load("res://scripts/ui/factorio/factoriopedia.gd") as Script).new()
	page.model = m
	root.add_child(page)
	page._section("Used in")
	page._section("Mined from")
	var heads := _texts(page._page)
	check(heads.has("Goes into") and heads.has("Mined from") and not heads.has("Used in"), "a page's headings in the game's words, ours where it has none: %s" % [heads])
	page.queue_free()
	_locale_from(data, "xx")
	check([1, 3, 5, 11, 12, 23, 121].map(func(n: int) -> String: return Alerts.sentence_of("destroyed", n))
		== ["1 eins", "3 paar", "5 viele", "11 viele", "12 viele", "23 paar", "121 eins"], "numbers that end in one of several: %s"
		% [[1, 3, 5, 11, 12, 23, 121].map(func(n: int) -> String: return Alerts.sentence_of("destroyed", n))])
	check(LocaleNames.entity("tree-01") == "Baum" and LocaleNames.entity("tree-02-red") == "Red tree" and LocaleNames.recipe("water-barrel") == "Fill Wasser barrel"
		and LocaleNames.tile("red-refined-concrete") == "Rot Stahlbeton", "another language, English for its gaps: %s, %s, %s, %s" % [LocaleNames.entity("tree-01"),
		LocaleNames.entity("tree-02-red"), LocaleNames.recipe("water-barrel"), LocaleNames.tile("red-refined-concrete")])
	check(LocaleNames.core_text("minutes").contains("Minuten") and LocaleNames.core_text("description.extra-count-factor") == "__1__% mehr"
		and LocaleNames.core_text("factoriopedia.used-in") == "Goes into" and LocaleNames.core_text("factoriopedia.none") == "",
		"core's texts are those of the same reading, as written: %s" % LocaleNames.core_text("minutes"))
	check(SurfaceConditions.property_name("gravity") == Info.property_name("gravity") and SurfaceConditions.amount("day-night-cycle", 72000.0) == "20 Minuten",
		"a surface condition names and writes a property as a planet's page does: %s" % SurfaceConditions.amount("day-night-cycle", 72000.0))
	check(Info.property_value("day-night-cycle", 72000.0) == "20 Minuten" and Info.property_value("my-time", 3600.0, true) == "1 Minute"
		and Info.extra_text([1, 0, 1, 0.5]) == "50% mehr", "times and chances in that language: %s" % Info.property_value("day-night-cycle", 72000.0))
	_locale_from("", "en")
	check(LocaleNames.entity("tree-02-red") == "Tree 02 red" and LocaleNames.tile("red-refined-concrete") == "Red refined concrete"
		and Info.property_value("day-night-cycle", 3600.0) == "1 minute" and Info.extra_text([1, 0, 1, 0.5]) == "50% chance of additional product",
		"without Factorio's files: the inner names, English words: %s" % LocaleNames.entity("tree-02-red"))


## The same names by the files of the Factorio on this PC: this is what a player sees.
func _names_with_install(install: String) -> void:
	if install == "":
		print("NOT RUN: names by Factorio's own locale files (no Factorio install)")
		return
	var t0 := Time.get_ticks_usec()
	_locale_from(install, "en")
	print("Factorio's locale read in %.1f ms" % ((Time.get_ticks_usec() - t0) / 1000.0))
	var got := [LocaleNames.entity("tree-01"), LocaleNames.entity("tree-02-red"), LocaleNames.recipe("water-barrel"),
		LocaleNames.tile("red-refined-concrete"), LocaleNames.item("parameter-3")]
	check(got == ["Tree", "Red tree", "Fill Water barrel", "Red Refined concrete", "Parameter 3"], "by the game's own files: %s" % [got])
	check(Info.property_value("day-night-cycle", 72000.0) == "20 minutes" and Info.property_value("gravity", 40.0) == "40 m/s²"
		and Info.extra_text([1, 0, 1, 0.5]) == "50% chance of additional product", "and its words for a day, a unit, a chance")
	check(Info.effect_line(["change-recipe-productivity", "steel-plate", 0.1])[0] == "Steel plate productivity: +10%",
		"and for a recipe's productivity: %s" % [Info.effect_line(["change-recipe-productivity", "steel-plate", 0.1])])
	# Every text of the game's that these windows ask for by its key is there.
	var Alerts: Variant = load("res://scripts/ui/factorio/alerts.gd")
	var Config: Variant = load("res://scripts/ui/factorio/alerts_config.gd")
	var keys: Array = ["gui-alert.title", "gui-permissions-names.AddPin", "gui-permissions-names.RemovePin", "gui-logistic.title-requests",
		"trash-not-requested-items", "gui-rocket-silo.platform-needs-starter-pack", "gui-rocket-silo.send-to-orbit-automatically-tooltip",
		"gui.not-in-logistic-network", "gui-bonus.productivity-bonus", "description.temperature", "description.rocket-launch-products",
		"gui-technology-preview.effects", "factoriopedia.surface", "command-output.programmable-speaker-muted-local",
		"command-output.programmable-speaker-unmuted-local", "alerts-config-gui.title", "alerts-config-gui.time-never", "alerts-config-gui.time-ago"]
	for column: String in ["icon", "name", "muted", "disabled", "time"]:
		keys.append("alerts-config-gui.column-" + column)
	for heading: String in ["exclusive-recipes", "exclusive-recipes-tooltip", "exclusive-entities", "exclusive-entities-tooltip", "contains", "asteroids",
			"unlocked-by", "connections", "used-in", "can-craft", "can-mine", "made-in", "ingredients", "products", "alternative-recipes",
			"recycling-recipes", "accepted-science-packs", "extracted-by"]:
		keys.append("factoriopedia." + heading)
	for name: String in Config.KEYS:
		keys.append("alerts-config-gui.name-" + name)
	for kind: String in Alerts.WORDS:
		keys.append("alerts-config-gui.name-" + str(Alerts.WORDS[kind][0]))
		keys.append("gui-alert-tooltip." + str(Alerts.WORDS[kind][1]))
	var missing := keys.filter(func(key: String) -> bool: return LocaleNames.words(key, "") == "")
	check(missing.is_empty(), "the game has all the texts asked for: %s" % [missing])
	check(Alerts.sentence_of("no_material", 144) == "144 entities are missing the material for construction."
		and Alerts.sentence_of("fire", 1) == "1 turret is engaged with the enemy.", "an alert as the game says it: %s" % Alerts.sentence_of("fire", 1))
	if not DirAccess.dir_exists_absolute(install.path_join("core/locale/de")):
		print("NOT RUN: names by Factorio's German files (not in this install)")
		return
	_locale_from(install, "de")
	got = [LocaleNames.entity("tree-02-red"), LocaleNames.tile("red-refined-concrete"), LocaleNames.recipe("water-barrel")]
	check(got == ["Roter Baum", "Rot Stahlbeton", "Fülle Wasser in Fass"], "in German: %s" % [got])


## A new game: its bridge's own names and pages, never the last one's.
func _games(m: Object) -> void:
	var now := {"t": "welcome", "gf": "00aa", "mod": "0.3.3", "pv": 1}
	var old := {"t": "welcome", "gf": "00aa", "mod": "0.3.3"}  # the same mods and version number, a bridge before `pv`
	m.new_welcome(now, false)
	m.handle({"t": "names", "part": 1, "parts": 1, "l": NAMES})
	m.new_welcome(now, true)
	check(LocaleNames.entity("my-tree") == "Oak", "the same save again keeps its names meanwhile")
	m.new_welcome(old, true)
	check(LocaleNames.entity("my-tree") == "My tree", "a bridge that sends none: no name of the last game's stays: %s" % LocaleNames.entity("my-tree"))
	m.handle({"t": "names", "part": 1, "parts": 1, "l": NAMES})
	m.new_welcome({"t": "welcome", "gf": "", "mod": "0.3.3"}, false)
	check(LocaleNames.entity("my-tree") == "My tree", "nor in a game without a graphics list")
	# Factoriopedia's pages on the disk.
	PediaCache.enabled = true
	var UiModel: Script = load("res://scripts/ui/factorio/ui_model.gd")
	var before: Object = UiModel.new()
	before.new_welcome(old, false)
	before.handle({"t": "pedia", "kind": "planet", "name": "nauvis", "found": 1, "d": {"props": {"day-night-cycle": 25200}}})
	before.flush_pedia_cache(true)
	var again: Object = UiModel.new()
	again.new_welcome(old, false)
	check(again.pedia_pages.has("planet/nauvis"), "a bridge's pages come back from the disk: %s" % [again.pedia_pages.keys()])
	var after: Object = UiModel.new()
	after.new_welcome(now, false)
	check(after.pedia_pages.is_empty(), "an old bridge's are not the new one's: %s" % [after.pedia_pages.keys()])
	after.new_welcome({"t": "welcome", "gf": "00aa", "mod": "0.3.4", "pv": 1}, false)
	check(PediaCache.key_of(now) != PediaCache.key_of({"gf": "00aa", "mod": "0.3.4", "pv": 1}) and PediaCache.key_of({"mod": "0.3.4", "pv": 1}) == "",
		"nor another version's; none without a graphics list")
	PediaCache.enabled = false


func _run() -> void:
	PediaCache.enabled = false
	# With Factorio on this PC its own "Uranium-235", without (CI) the tidied inner name "Uranium 235".
	var u235: String = LocaleNames.item("uranium-235")
	var u238: String = LocaleNames.item("uranium-238")
	var UiModel: Script = load("res://scripts/ui/factorio/ui_model.gd")
	var CraftingPanel: Script = load("res://scripts/ui/factorio/crafting_panel.gd")
	var m: Object = UiModel.new()

	# --- 1. chances ---
	m.handle({"t": "rdet", "part": 1, "parts": 1, "hc": ["crafting"], "l": [
		["uranium-processing", 12, ["centrifuging"], "intermediate-products", "c", "uranium-processing", "k", "a",
			[["item", "uranium-ore", 10]], URANIUM, CHANCES],
		["iron-gear-wheel", 0.5, ["crafting"], "intermediate-products", "c", "intermediate-product", "g", "a",
			[["item", "iron-plate", 2]], [["item", "iron-gear-wheel", 1]]]]})
	var tip := _first(CraftingPanel.recipe_tip_lines(m, m.recipe("uranium-processing")))
	check(tip.has("0.7% × " + u235) and tip.has("99.3% × " + u238), "the crafting tooltip says the chances: %s" % [tip])
	tip = _first(CraftingPanel.recipe_tip_lines(m, m.recipe("iron-gear-wheel")))
	check(tip.has("1 × Iron gear wheel"), "a certain product as before: %s" % [tip])
	var m2: Object = UiModel.new()
	m2.handle({"t": "pedia", "kind": "recipe", "name": "uranium-processing", "found": 1, "d": {"ing": [["item", "uranium-ore", 10]],
		"prod": URANIUM, "prod_detail": CHANCES, "time": 12}})
	m2.handle({"t": "pedia", "kind": "recipe", "name": "iron-gear-wheel-recycling", "found": 1, "d": {
		"ing": [["item", "iron-gear-wheel", 1]], "prod": [["item", "iron-plate", 0.5]], "prod_detail": [[1, 0, 1, 0.5]], "time": 0.03}})
	tip = _first(CraftingPanel.recipe_tip_lines(m2, m2.recipe_info("uranium-processing"), false))
	check(tip.has("0.7% × " + u235), "so does a recipe chooser's, from the recipe's page: %s" % [tip])
	tip = _first(CraftingPanel.recipe_tip_lines(m2, m2.recipe_info("iron-gear-wheel-recycling"), false))
	check(tip.has("0-1 × Iron plate") and tip.has("  50% chance of additional product"), "half a plate from a recycled gear wheel: %s" % [tip])
	# The pointer's card.
	var info: Dictionary = m._parse_hinfo_msg({"u": 7, "io": {"i": [["item", "uranium-ore", 833]],
		"o": [["item", "uranium-235", 1, 0.007], ["item", "uranium-238", 83, 0.993]]}})
	var panel: Node = (load("res://scripts/ui/factorio/entity_info.gd") as Script).new()
	panel.model = m
	root.add_child(panel)
	await process_frame
	panel._rates(info["io"])
	var card := _texts(panel)
	check(card.has("0.7% × " + u235) and card.has("<0.01/s") and card.has("99.3% × " + u238) and card.has("0.08/s")
		and card.has("Uranium ore"), "the card says the chance beside the rate: %s" % [card])
	panel.queue_free()
	# A machine's product slot.
	var screen_script := GDScript.new()
	screen_script.source_code = "extends RefCounted\nvar _last := {}\nvar model = null\nfunc knows_slots(_r): return false\nfunc _slot_list(_r): return []\n" \
		+ "func _stack_slot(_r, _i, _s): return preload(\"res://scripts/ui/factorio/slot.gd\").new()\n"
	screen_script.reload()
	var Panels: Script = load("res://scripts/ui/factorio/production_panels.gd")
	var slot: Control = Panels.recipe_slot(screen_script.new(), "output", URANIUM[0], true, CHANCES[0])
	check(_first(slot.tip_lines) == ["0.7% per craft"], "a machine's empty product slot: %s" % [slot.tip_lines])
	slot.free()

	# --- 2. planets ---
	check(Info.property_value("gravity", 40.0) == "40 m/s²" and Info.property_value("pressure", 4000.0) == "4000 hPa"
		and Info.property_value("magnetic-field", 25.0) == "25 %" and Info.property_value("robot-energy-usage", 5.0) == "×5"
		and Info.property_value("day-night-cycle", 72000.0) == "20 minutes" and Info.property_value("day-night-cycle", 5400.0) == "1.5 minutes",
		"values and units as the game's locale has them")
	m.pedia_index = [{"kind": "planet", "name": "vulcanus", "group": "space", "sub": "planets", "order": "a"},
		{"kind": "item", "name": "metallic-asteroid-chunk", "group": "space", "sub": "x", "order": "a"}]
	m.handle({"t": "pedia", "kind": "planet", "name": "vulcanus", "found": 1, "d": {"kind": "planet", "solar": 600,
		"props": {"gravity": 40, "pressure": 4000, "magnetic-field": 25, "solar-power": 400, "day-night-cycle": 5400, "robot-energy-usage": 1},
		"only_recipes": ["tungsten-carbide"], "only_entities": {}, "contains": [["entity", "calcite"], ["fluid", "lava"]],
		"asteroids": [["entity", "medium-metallic-asteroid"], ["item", "metallic-asteroid-chunk"]], "unlocked": ["planet-discovery-vulcanus"]}})
	var pedia: Control = (load("res://scripts/ui/factorio/factoriopedia.gd") as Script).new()
	pedia.model = m
	root.add_child(pedia)
	await process_frame
	pedia.show_page("planet", "vulcanus")
	var page := "|".join(PackedStringArray(_texts(pedia._page)))
	check(page.contains("Day night cycle:| 1.5 minutes|Gravity:| 40 m/s²|Magnetic field:| 25 %|Pressure:| 4000 hPa|Robot energy usage:| ×1|"
		+ "Solar power in atmosphere:| 400 %|Solar power in space:| 600 %"), "Vulcanus' page, in Factorio's order: %s" % page)
	var at := -1
	var in_order := true
	for heading in ["Exclusive recipes", "Contains", "Asteroids", "Unlocked by"]:
		in_order = in_order and page.find(heading) > at
		at = page.find(heading)
	check(in_order and not page.contains("Exclusive entities"), "its sections in Factorio's order, none empty: %s" % page)
	var things := _things(pedia._page)
	check(["recipe/tungsten-carbide", "entity/calcite", "fluid/lava", "item/metallic-asteroid-chunk", "entity/medium-metallic-asteroid"].all(
		func(t): return things.has(t)), "and what is in them: %s" % [things])
	# The evolution factor: asked for while the page is open, never kept with it.
	check(not page.contains("Evolution"), "no evolution factor before the bridge says one")
	pedia.visible = true
	m._pedia_version = 1
	m._pedia_fp = "x"
	m._pedia_dirty = false
	m.handle({"t": "pedia", "kind": "planet", "name": "vulcanus", "found": 1, "ev": 1234})
	pedia._process(0.0)
	page = "|".join(PackedStringArray(_texts(pedia._page)))
	check(page.contains(LocaleNames.words("gui-space-locations.evolution-factor", "Evolution factor") + ":| 0.1234"), "the evolution factor: %s" % page)
	check(not m._pedia_dirty and not m.pedia_pages["planet/vulcanus"].has("ev") and m.pedia_pages["planet/vulcanus"]["d"].has("props"),
		"it is not written to the disk with the page, and the page stays")
	m.handle({"t": "pedia", "kind": "planet", "name": "vulcanus", "found": 1, "ev": 1300})
	pedia._process(0.0)
	check("|".join(PackedStringArray(_texts(pedia._page))).contains("0.1300"), "and goes on as the bridge says it")
	m.new_welcome({"t": "welcome", "pv": 1}, false)
	check(m.evolution.is_empty(), "another game's isn't this one's")
	pedia.queue_free()
	# The strip under the character, and a refused building.
	m.handle({"t": "planet", "name": "vulcanus", "props": {"gravity": 40, "pressure": 4000, "magnetic-field": 25, "solar-power": 400},
		"day": 5400, "always": 0, "mb": 200, "sol": 4000, "dusk": 250, "evening": 450, "morning": 550, "dawn": 750, "heat": [],
		"nb": [[9, "magnetic-field", 99, 99]]})
	var strip: Control = (load("res://scripts/ui/factorio/planet_info.gd") as Script).new()
	strip.model = m
	root.add_child(strip)
	await process_frame
	var row := _texts(strip)
	check(row.has("40 m/s²") and row.has("4000 hPa") and row.has("25 %") and row.has("400 %") and row.has("1.5 minutes"),
		"the strip under the character: %s" % [row])
	strip.queue_free()
	check(m.cant_build_reason(9) == "Can't build here: magnetic field is 25 %, it needs at least 99 %",
		"a refused building names the same unit: %s" % m.cant_build_reason(9))

	# --- 3. names, by locale files read as the client reads the player's ---
	var install: String = ItemIcons.factorio_data_dir()
	_names_with_own_files(m)
	_names_with_install(install)
	_locale_from(install, "en")
	_games(m)
	await process_frame

	print("FACTS TEXT passes: %d" % _passes)
	print("FACTS TEXT FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
