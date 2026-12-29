extends RefCounted
## Factorio's numbers as its tooltips and Factoriopedia write them ("150 kW", "4 MJ", "3/m"), and the
## stat lines of items, entities, recipes and technologies from Factoriopedia's data (the mod's
## `pedia` pages, ui_model.pedia_data). Lines are Kit.tooltip's: [text], [text, icon item] or
## [text, icon item or "", Color].

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Switches := preload("res://scripts/switches.gd")
const UiCore := preload("res://scripts/ui/factorio/ui_core_native.gd")
const SurfaceConditions := preload("res://scripts/ui/factorio/surface_conditions.gd")

## Technology effects whose value is a count, not a percentage ("Bulk inserter capacity: +1").
const EFFECT_COUNTS := ["bulk-inserter-capacity-bonus", "inserter-stack-size-bonus", "worker-robot-storage",
	"maximum-following-robots-count", "character-logistic-trash-slots", "character-inventory-slots-bonus",
	"character-health-bonus", "character-build-distance", "character-reach-distance", "character-resource-reach-distance",
	"character-item-pickup-distance", "character-item-drop-distance", "character-loot-pickup-distance",
	"max-failed-attempts-per-tick-per-construction-queue", "max-successful-attempts-per-tick-per-construction-queue",
	"deconstruction-time-to-live", "beacon-distribution", "max-cargo-bay-unloading-distance"]
## core's [modifier-description] lines for the effects with no value, without an install's locale.
const EFFECT_WORDS := {"unlock-circuit-network": "Unlocks circuit network.",
	"cliff-deconstruction-enabled": "Allows the deconstruction planner, rail planner and forced building mode to mark cliffs for deconstruction.",
	"mining-with-fluid": "Allows the usage of fluid in mining drills.", "vehicle-logistics": "Unlocks vehicle logistics."}
const STAT := Color(0.85, 0.85, 0.85)
## Entity types whose tooltips list health and resistances when a page has no `hres` (the bridge's
## pedia.lua MILITARY_TYPES, the same list): Factorio shows them where the prototype's hide_resistances
## is false, as the base game's walls, gates and turrets have it.
const MILITARY_TYPES := {"wall": true, "gate": true, "ammo-turret": true, "electric-turret": true, "fluid-turret": true,
	"artillery-turret": true, "turret": true, "car": true, "spider-vehicle": true, "character": true}
## `--recipe-tooltip=full`: items' tooltips list every entity's health and resistances, as before.
static var tooltip_full := Switches.has("--recipe-tooltip=full")
const ROBOT_EFFECTS := {"speed": "Speed", "productivity": "Productivity", "consumption": "Energy consumption",
	"pollution": "Pollution", "quality": "Quality"}
## Surface properties (gravity, pressure...) without an install's locale: the base game's own English
## [surface-property-name] and [surface-property-unit].
const PROPERTIES := {"gravity": ["Gravity", "__1__ m/s²"], "pressure": ["Pressure", "__1__ hPa"],
	"magnetic-field": ["Magnetic field", "__1__ %"], "solar-power": ["Solar power in atmosphere", "__1__ %"],
	"solar-power-in-space": ["Solar power in space", "__1__ %"], "day-night-cycle": ["Day night cycle", ""],
	"robot-energy-usage": ["Robot energy usage", "×__1__"]}


static func si(v: float, unit: String) -> String:
	return UiCore.get_instance().info_si(v, unit)


## Up to two decimals, without trailing zeros.
static func num(v: float) -> String:
	return UiCore.get_instance().info_num(v)


## A product's amount in a Factoriopedia row: "2 × ", "24-50 × ", "0.7% × " (a chance; the 1 left out).
## fine: [chance, lowest, highest, chance of one more?] from the mod when the amount isn't a plain fixed one.
static func amount_text(amount: float, fine: Array = []) -> String:
	return UiCore.get_instance().info_amount_text(amount, fine)


## A surface property's name as the game's locale has it ("Magnetic field").
static func property_name(prop: String) -> String:
	LocaleNames._load()
	var text := LocaleNames._lookup("surface-property-name", prop)
	if text != "":
		return text
	return str(PROPERTIES[prop][0]) if PROPERTIES.has(prop) else LocaleNames._tidy(prop)


## Its value with the unit the game's locale gives it: "40 m/s²", "25 %", "×5"; a day (ticks) as Factorio's
## planet pages write it, "20 minutes"; `time`: another property counted in ticks (its prototype's is_time).
static func property_value(prop: String, v: float, time := false) -> String:
	if time or prop == "day-night-cycle":
		var secs := v / 60.0
		var word := "seconds" if secs < 60.0 else "minutes"
		var shown := num(secs if secs < 60.0 else secs / 60.0)
		var text := LocaleNames.localise([word, shown])
		return "%s %s" % [shown, word.trim_suffix("s") if shown == "1" else word] if text.begins_with("Unknown key") else text
	LocaleNames._load()
	var unit := LocaleNames._lookup("surface-property-unit", prop)
	if unit == "":
		unit = str(PROPERTIES[prop][1]) if PROPERTIES.has(prop) else "__1__"
	return unit.replace("__1__", num(v))


## Factorio's words for a product of which one more may come ("0-1 × Iron plate"), from `fine`'s fourth value; "" without.
static func extra_text(fine: Array) -> String:
	if fine.size() <= 3:
		return ""
	var chance := num(float(fine[3]) * 100.0)
	var text := LocaleNames.localise(["description.extra-count-factor", chance])
	return "%s%% chance of additional product" % chance if text.begins_with("Unknown key") else text


static func watts(w: float) -> String:
	return si(w, "W")


static func joules(j: float) -> String:
	return si(j, "J")


static func seconds(s: float) -> String:
	return UiCore.get_instance().info_seconds(s)


## A prototype's description from the locale files ("" without one).
static func description(kind: String, name: String) -> String:
	LocaleNames._load()
	var sections: Array = {"item": ["item-description", "entity-description"], "fluid": ["fluid-description"],
		"entity": ["entity-description", "item-description"], "recipe": ["recipe-description", "item-description"],
		"technology": ["technology-description"], "tile": ["tile-description"], "planet": ["space-location-description"],
		"space-location": ["space-location-description"], "space-connection": ["space-connection-description"],
		"quality": ["quality-description"]}.get(kind, [])
	for section in sections:
		var text := LocaleNames._lookup(section, name)
		if text != "":
			return text.replace("\\n", "\n")
	return ""


## A display name for any kind Factoriopedia lists.
static func display_name(kind: String, name: String) -> String:
	match kind:
		"entity":
			return Kit.entity_name(name)
		"recipe":
			return Kit.recipe_name(name)
		"technology":
			return Kit.tech_name(name)
		"planet", "space-location":
			return LocaleNames.space_location(name)
		"space-connection":
			return LocaleNames._first(name, ["space-connection-name"])
		"tile":
			return LocaleNames.tile(name)
		"quality":
			return LocaleNames._first(name, ["quality-name"])
	return Kit.pretty(name)


## Whether an item's tooltip lists its entity's health and resistances (d: the entity's page data).
static func tooltip_health(d: Dictionary) -> bool:
	return UiCore.get_instance().info_tooltip_health(d, tooltip_full)


## An entity's stats (d: a page's data, or an item page's "entity"), Factorio's order. `tooltip`: for
## an item's tooltip, where Factorio leaves out health and resistances but for military buildings.
## `conditions`: with its surface conditions (Factoriopedia has them in a section of their own; a building that stands
## has none listed).
static func entity_lines(d: Dictionary, tooltip := false, conditions := true) -> Array:
	var lines := _with_turret(UiCore.get_instance().info_entity_lines(d, tooltip, tooltip_full, Kit.pretty), d)
	if conditions:
		lines.append_array(construction_lines(d))
	return lines


## An entity's surface conditions (its page's `sc`) under their heading, or [].
static func construction_lines(d: Dictionary) -> Array:
	return SurfaceConditions.tip_lines("construction-surface-conditions", SurfaceConditions.parse(d.get("sc")))


## A turret's attack goes right after its (last) Range line, as Factorio's turret tooltips list it;
## d: the entity's page data. Lines unchanged for anything not a turret or with `--turret-tooltip=old`.
static func _with_turret(lines: Array, d: Dictionary) -> Array:
	if turret_old or not (d.get("tur") is Dictionary):
		return lines
	var at := lines.size()
	for i in range(lines.size() - 1, -1, -1):
		var row = lines[i]
		if row is Array and not row.is_empty() and str(row[0]).begins_with("Range: "):
			at = i + 1
			break
	var extra := turret_lines(d["tur"])
	for i in extra.size():
		lines.insert(at + i, extra[i])
	return lines


## `--turret-tooltip=old`: turrets' tooltips list only Range, as before.
static var turret_old := Switches.value("--turret-tooltip") == "old"


## A turret's attack lines from its page's `tur` (pedia.lua turret_attack), in Factorio's words
## (core's [description] minimum-range, manual-range, shooting-speed, damage, damage-bonus, ammo):
## the damage an electric or fluid turret's own shot does (its damage modifier applied: the laser
## turret's 10 x 2 = 20 Laser), the ammo categories an ammo or artillery turret takes, a fluid turret's
## fluids and how much each adds to the damage.
static func turret_lines(t: Dictionary) -> Array:
	var out: Array = []
	if t.has("minr"):
		out.append(["Minimum range: " + num(float(t["minr"]))])
	if t.has("mrange"):
		out.append(["Manual range: " + num(float(t["mrange"]))])
	if t.has("rate"):
		out.append(["Shooting speed: " + num(float(t["rate"])) + "/s"])
	var dmod := float(t.get("dmod", 1.0))
	var dmg = t.get("dmg")
	if dmg is Array:
		for hit in dmg:
			if hit is Array and hit.size() >= 2:
				out.append(["Damage: " + num(float(hit[1]) * dmod) + " " + LocaleNames._first(str(hit[0]), ["damage-type-name"])])
	elif not is_equal_approx(dmod, 1.0):
		out.append(["Damage bonus: " + ("+" if dmod > 1.0 else "") + num((dmod - 1.0) * 100.0) + "%"])
	var cats = t.get("cats")
	if cats is Array and not cats.is_empty():
		var names := PackedStringArray()
		for c in cats:
			names.append(LocaleNames._first(str(c), ["ammo-category-name"]))
		out.append(["Ammo: " + ", ".join(names)])
	var fluids = t.get("fluids")
	if fluids is Array and not fluids.is_empty():
		out.append(["Ammo:"])
		for f in fluids:
			if f is Array and f.size() >= 2:
				var m := float(f[1])
				var row := "  " + LocaleNames._first(str(f[0]), ["fluid-name"])
				if not is_equal_approx(m, 1.0):
					row += ": " + ("+" if m > 1.0 else "") + num((m - 1.0) * 100.0) + "% damage"
				out.append([row, "", STAT])
	return out


## An item's own stats (stack size, fuel, weight, spoiling, module effects), then its entity's.
## `tooltip`: for its tooltip (entity_lines).
static func item_lines(d: Dictionary, tooltip := false) -> Array:
	var lines: Array = UiCore.get_instance().info_item_lines(d, tooltip, tooltip_full, Kit.pretty)
	var e = d.get("entity")
	if not (e is Dictionary):
		return lines
	lines = _with_turret(lines, e)
	if tooltip:
		lines.append_array(construction_lines(e))
	return lines


## What a technology's trigger asks for ("Craft 50 Iron plate").
static func trigger_text(detail: Array, trigger: String) -> String:
	return UiCore.get_instance().info_trigger_text(detail, trigger, Kit.pretty, Kit.entity_name)


## core's [modifier-description] lines that name a thing: effect type -> [key, what names its target].
const EFFECT_NAMES := {"unlock-quality": ["unlock-quality", "quality"], "unlock-space-location": ["space-location-discovery", "space-location"],
	"change-recipe-productivity": ["change-recipe-productivity", "recipe"]}


static func _mod_desc_lookup(key: String) -> String:
	if EFFECT_NAMES.has(key):
		return ""  # (effect_line writes them; the native line knows only the number)
	LocaleNames._load()
	return LocaleNames._lookup("modifier-description", key)


## A technology effect as Factorio lists it: [text, icon item].
static func effect_line(e: Array) -> Array:
	if e.size() >= 2 and EFFECT_NAMES.has(str(e[0])) and str(e[1]) != "":
		var spec: Array = EFFECT_NAMES[str(e[0])]
		var v := float(e[2]) * 100.0 if e.size() > 2 else 0.0
		var text := LocaleNames.localise(["modifier-description." + str(spec[0]), display_name(str(spec[1]), str(e[1])), ("+" if v >= 0.0 else "") + num(v) + "%"])
		if not text.begins_with("Unknown key"):
			return [text, ""]
	return UiCore.get_instance().info_effect_line(e, Kit.recipe_name, Kit.pretty, _mod_desc_lookup)
