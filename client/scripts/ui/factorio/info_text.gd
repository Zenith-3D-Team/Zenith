extends RefCounted
## Factorio's numbers as its tooltips and Factoriopedia write them ("150 kW", "4 MJ", "3/m"), and the
## stat lines of items, entities, recipes and technologies from Factoriopedia's data (the mod's
## `pedia` pages, ui_model.pedia_data). Lines are Kit.tooltip's: [text], [text, icon item] or
## [text, icon item or "", Color].

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Switches := preload("res://scripts/switches.gd")
const UiCore := preload("res://scripts/ui/factorio/ui_core_native.gd")

## Technology effects whose value is a count, not a percentage ("Bulk inserter capacity: +1").
const EFFECT_COUNTS := ["bulk-inserter-capacity-bonus", "inserter-stack-size-bonus", "worker-robot-storage",
	"maximum-following-robots-count", "character-logistic-trash-slots", "character-inventory-slots-bonus",
	"character-health-bonus", "character-build-distance", "character-reach-distance", "character-resource-reach-distance",
	"character-item-pickup-distance", "character-item-drop-distance", "character-loot-pickup-distance",
	"max-failed-attempts-per-tick-per-construction-queue", "max-successful-attempts-per-tick-per-construction-queue",
	"deconstruction-time-to-live", "beacon-distribution", "max-cargo-bay-unloading-distance"]
## core's [modifier-description] lines for the effects with no value (core's locale isn't read).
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
## LuaSpaceLocationPrototype surface properties: name, unit, scale.
const PROPERTIES := {"gravity": ["Gravity", "m/s²", 0.1], "pressure": ["Pressure", "hPa", 1.0],
	"magnetic-field": ["Magnetic field", "μT", 1.0], "solar-power": ["Solar power", "%", 1.0],
	"day-night-cycle": ["Day/night cycle", "min", 1.0 / 3600.0]}


static func si(v: float, unit: String) -> String:
	return UiCore.get_instance().info_si(v, unit)


## Up to two decimals, without trailing zeros.
static func num(v: float) -> String:
	return UiCore.get_instance().info_num(v)


## A product's amount in a Factoriopedia row: "2 × ", "24-50 × ", "0.7% × " (a chance; the 1 left out).
## fine: [probability, lowest, highest] from the mod when the amount isn't a plain fixed one.
static func amount_text(amount: float, fine: Array = []) -> String:
	return UiCore.get_instance().info_amount_text(amount, fine)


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
		"space-location": ["space-location-description"], "quality": ["quality-description"]}.get(kind, [])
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
		"tile":
			return LocaleNames._first(name, ["tile-name"])
		"quality":
			return LocaleNames._first(name, ["quality-name"])
	return Kit.pretty(name)


## Whether an item's tooltip lists its entity's health and resistances (d: the entity's page data).
static func tooltip_health(d: Dictionary) -> bool:
	return UiCore.get_instance().info_tooltip_health(d, tooltip_full)


## An entity's stats (d: a page's data, or an item page's "entity"), Factorio's order. `tooltip`: for
## an item's tooltip, where Factorio leaves out health and resistances but for military buildings.
static func entity_lines(d: Dictionary, tooltip := false) -> Array:
	return _with_turret(UiCore.get_instance().info_entity_lines(d, tooltip, tooltip_full, Kit.pretty), d)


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
	return _with_turret(lines, e) if e is Dictionary else lines


## What a technology's trigger asks for ("Craft 50 Iron plate").
static func trigger_text(detail: Array, trigger: String) -> String:
	return UiCore.get_instance().info_trigger_text(detail, trigger, Kit.pretty, Kit.entity_name)


static func _mod_desc_lookup(key: String) -> String:
	LocaleNames._load()
	return LocaleNames._lookup("modifier-description", key)


## A technology effect as Factorio lists it: [text, icon item].
static func effect_line(e: Array) -> Array:
	return UiCore.get_instance().info_effect_line(e, Kit.recipe_name, Kit.pretty, _mod_desc_lookup)
