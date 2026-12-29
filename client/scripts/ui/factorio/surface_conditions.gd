extends RefCounted
## Surface conditions (Space Age): what a recipe or a building asks of a surface's gravity, pressure, magnetic field...,
## as the bridge sends them ([[property, min, max], ...]; an open side is +-OPEN), in Factorio's own words where its
## locale is there. Properties' names and values are written as everywhere else (info_text.gd).

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const Info := preload("res://scripts/ui/factorio/info_text.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const Wire := preload("res://scripts/util/wire.gd")

const OPEN := 1000000000.0


## From the wire: rows that can't be read are left out.
static func parse(v: Variant) -> Array:
	var out: Array = []
	for r: Variant in Wire.array(v):
		if r is Array and (r as Array).size() >= 3:
			out.append([str(r[0]), float(r[1]), float(r[2])])
	return out


static func property_name(property: String) -> String:
	return Info.property_name(property)


## A property's value with its unit: "10 m/s²".
static func amount(property: String, value: float) -> String:
	return Info.property_value(property, value)


## What a condition allows: "1000 hPa", "≥ 0.1 m/s²", "0 % – 10 %".
static func range_text(c: Array) -> String:
	var property := str(c[0])
	if c[1] == c[2]:
		return amount(property, c[1])
	if c[2] >= OPEN:
		return "≥ " + amount(property, c[1])
	if c[1] <= -OPEN:
		return "≤ " + amount(property, c[2])
	return "%s – %s" % [amount(property, c[1]), amount(property, c[2])]


static func _fails(c: Array, props: Dictionary) -> bool:
	if not props.has(c[0]):
		return false
	var value := float(props[c[0]])
	return value < c[1] or value > c[2]


## The first condition a surface with `props` fails, or [].
static func failed(conditions: Array, props: Dictionary) -> Array:
	for c: Array in conditions:
		if _fails(c, props):
			return c
	return []


## Tooltip lines [text, icon item, colour] under Factorio's heading `title` ("crafting-surface-conditions",
## "construction-surface-conditions"); red what a surface with `props` fails. None without conditions.
static func tip_lines(title: String, conditions: Array, props := {}) -> Array:
	if conditions.is_empty():
		return []
	var out: Array = [[heading(title)]]
	for c: Array in conditions:
		out.append(["%s: %s" % [property_name(c[0]), range_text(c)], "", Kit.RED_TEXT if _fails(c, props) else Kit.WHITE])
	return out


static func heading(title: String) -> String:
	var text := LocaleNames.core_text("tooltip-category." + title)
	return text if text != "" else title.replace("-", " ").capitalize()


## Why a recipe can't be crafted where `props` hold, or "" when it can.
static func recipe_reason(recipe: String, conditions: Array, props: Dictionary) -> String:
	var c := failed(conditions, props)
	if c.is_empty():
		return ""
	var low := float(props[c[0]]) < float(c[1])
	var property := property_name(c[0])
	var what := LocaleNames.core_text("bad-surface-condition-recipe")
	var why := LocaleNames.core_text("surface-condition-too-low" if low else "surface-condition-too-high")
	if what == "" or why == "":
		return "%s can't be crafted here: %s is too %s" % [Kit.recipe_name(recipe), property.to_lower(), "low" if low else "high"]
	return "%s %s" % [what.replace("__1__", Kit.recipe_name(recipe)), why.replace("__1__", property)]


## Why a building can't be built where `props` hold; `row`: its `planet.nb` entry.
static func build_reason(row: Array, props: Dictionary) -> String:
	var property := str(row[0])
	if property == "lightning" and not props.has(property):
		var text := LocaleNames.core_text("cant-build-reason.surface-lightnings-required")
		return text if text != "" else "Can't build here: this surface has no lightning"
	var value := float(props.get(property, 0.0))
	var low := value < float(row[1])
	return "Can't build here: %s is %s, it needs at %s %s" % [property_name(property).to_lower(), amount(property, value),
		"least" if low else "most", amount(property, float(row[1]) if low else float(row[2]))]
