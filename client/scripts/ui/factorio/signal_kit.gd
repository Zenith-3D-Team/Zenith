extends RefCounted
## Signals in the windows. A signal is Factorio's SignalID as the bridge sends it: {"type", "name", "quality"?}, {} for
## none, its type one of the chooser's kinds below ("virtual" for a virtual signal). Here: which kinds each chooser
## offers, and a signal's picture and name by its type, since a recipe or an entity may be named like an item.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")

## The kinds beside items, fluids and virtual signals; the chooser has them only from the bridge's signal index (`sigx`).
const MORE := ["recipe", "entity", "space-location", "asteroid-chunk", "quality"]
## What each chooser offers beside items and fluids: [its virtual signals (item_picker.gd _virtual_skip), MORE too?].
## Factorio has one signal type for all of them, so the likeliest rule is every kind everywhere; not compared with the
## game's choosers yet. Everything, Anything and Each go where the game takes them: an arithmetic combinator only Each,
## a decider's second signal and a constant combinator none of them. The last three stay as they were: what they fill is drawn or written by the name alone.
const CHOOSERS := {
	"condition": ["virtual", true],  # a condition's first signal, a decider's too
	"condition_second": ["virtual", true],
	"decider_second": ["virtual:plain", true],
	"output": ["virtual", true],  # a decider's outputs, a selector's, what an entity's control behaviour sends or reads
	"arithmetic": ["virtual:each", true],  # its operands and its output
	"constant": ["virtual:plain", true],  # a constant combinator's
	"icon": ["virtual", true],  # a display panel's, a speaker's alert's
	"train": ["virtual", true],  # a schedule's circuit condition
	"mod_button": ["virtual", true],  # a mod's choose-elem-button for signals
	"text": ["virtual", false],  # a rich text icon in a name or a chat line
	"map_tag": ["virtual", false],
	"blueprint_icon": ["virtual", false],
}
const SPECIAL := ["signal-everything", "signal-each", "signal-anything"]
## The kinds that come in qualities.
const WITH_QUALITY := ["item", "virtual", "recipe", "entity"]
## The prototypes' icon kinds of the types read on a worker for the chooser; items are found by name alone.
const ICON_KINDS := {"item": "", "fluid": "fluid", "virtual": "virtual-signal", "recipe": "recipe", "entity": "entity", "asteroid-chunk": "asteroid-chunk"}

## "type/name" -> [task, holder [kind's picture, ItemIcons.load_any_images_uncached()], graphics list, packs' version]
static var _icon_jobs := {}


## The kinds item_picker.gd's choose() takes for a chooser of CHOOSERS.
static func kinds(chooser: String) -> Array:
	var row: Array = CHOOSERS[chooser]
	var out: Array = ["item", "fluid", str(row[0])]
	if bool(row[1]):
		out.append_array(MORE)
	return out


## A SignalID; {} without a name.
static func id(type: String, name: String, quality := "") -> Dictionary:
	if name == "":
		return {}
	var out := {"type": type, "name": name}
	if quality != "" and quality != "normal":
		out["quality"] = quality
	return out


## Whether a signal picked with the chooser's quality row takes that quality.
static func takes_quality(type: String, name: String) -> bool:
	return WITH_QUALITY.has(type) and not SPECIAL.has(name) and not name.ends_with("-parameter")


## A field of a SignalID: "" when missing, the name when the game gave a prototype for it.
static func _field(sig, field: String) -> String:
	var v = sig.get(field) if sig is Dictionary else null
	if v is Dictionary:
		v = v.get("name")
	return str(v) if v != null else ""


static func name_of(sig) -> String:
	return _field(sig, "name")


## Items read without a type.
static func type_of(sig) -> String:
	var t := _field(sig, "type")
	return t if t != "" else "item"


## "" for normal.
static func quality_of(sig) -> String:
	var q := _field(sig, "quality")
	return q if q != "normal" else ""


## Tells two signals apart: an iron plate and a rare one, an item and the recipe of its name.
static func key(type: String, name: String, quality := "") -> String:
	return "%s/%s/%s" % [type, name, quality if quality != "normal" else ""]


static func key_of(sig) -> String:
	return key(type_of(sig), name_of(sig), quality_of(sig))


static func icon(type: String, name: String) -> Texture2D:
	var t: Texture2D = null
	match type:
		"virtual":
			t = ItemIcons.texture_for_kind("virtual-signal", name)
		"fluid", "recipe", "entity", "asteroid-chunk":
			t = ItemIcons.texture_for_kind(type, name)
		"quality":
			t = ItemIcons.texture_for_kind(type, name)
			if t == null:
				t = ItemIcons.texture_for("quality-" + name)
		"space-location":
			t = ItemIcons.texture_for_kind(type, name)
			if t == null:
				t = ItemIcons.texture_for(name)
	# (A recipe with its product's picture, an entity with its item's.)
	return t if t != null else Kit.item_icon(name)


## Whether icon() answers without reading a file; if not, a worker reads it (a barrel's recipe is composed pixel by
## pixel, too slow for a grid of them in one frame) and poll_icons() puts it in the caches.
static func icon_request(type: String, name: String) -> bool:
	if not ICON_KINDS.has(type):
		return true  # a quality's or a place's: a few plain files
	var kind := str(ICON_KINDS[type])
	if kind != "" and ItemIcons.kind_ready(kind, name) and ItemIcons.texture_for_kind(kind, name) != null:
		return true
	if (kind == "" or ItemIcons.kind_ready(kind, name)) and ItemIcons.any_ready(name):
		return true
	var job := type + "/" + name
	if not _icon_jobs.has(job):
		ItemIcons.prepare_for_threads()
		var holder := [null, null]
		var read := func() -> void:
			if kind != "":
				holder[0] = ItemIcons.load_kind_image_uncached(kind, name)
			if holder[0] == null:
				holder[1] = ItemIcons.load_any_images_uncached(name)
		_icon_jobs[job] = [JobPool.task(read, JobPool.FAR, "signal icon", holder, "tex"), holder, ItemIcons.ModGraphics.generation,
			ItemIcons.ModelPacks.icons_version]
	return false


## The pictures read since, into the caches. One read under an older graphics list is dropped: asked for again.
static func poll_icons() -> void:
	for key_name: String in _icon_jobs.keys():
		var job: Array = _icon_jobs[key_name]
		if not JobPool.task_done(job[0], "tex"):
			continue
		JobPool.task_finish(job[0], "tex")
		_icon_jobs.erase(key_name)
		if int(job[2]) != ItemIcons.ModGraphics.generation or int(job[3]) != ItemIcons.ModelPacks.icons_version:
			continue
		var kind := str(ICON_KINDS[key_name.get_slice("/", 0)])
		var name := key_name.substr(key_name.find("/") + 1)
		var holder: Array = job[1]
		if kind != "":
			ItemIcons.store_kind(kind, name, ItemIcons.texture_of(holder[0]))
		if holder[0] == null and not ItemIcons.any_ready(name):
			ItemIcons.store_any(name, ItemIcons.textures_of_any(holder[1]) if holder[1] is Array else [null, {}])


static func label(type: String, name: String) -> String:
	match type:
		"recipe":
			return LocaleNames.recipe(name)
		"entity":
			return LocaleNames.entity(name)
		"space-location":
			return LocaleNames.space_location(name)
		"quality", "asteroid-chunk", "virtual":
			var text := LocaleNames.lookup("virtual-signal-name" if type == "virtual" else type + "-name", name)
			if text != "":
				return text
	return Kit.pretty(name)


## Factoriopedia's kind for a signal's page.
static func pedia_kind(type: String) -> String:
	return type if type in ["fluid", "recipe", "entity", "space-location", "quality"] else "item"
