extends RefCounted
## What this run draws with, as one line once the add-ons have started (main.gd): the model packs in
## use in their order with each one's model count (one still unpacking or being checked marked so), the add-ons
## running with their versions (and any switched on that did not start, with why), the look and how
## many model families have a chosen pack. Printed as `[profile] ...` and kept in `last`, which the stutter probe writes as its JSON's
## `setup`, so every result says what it ran with whichever launcher made it
## (tools/test_profile.py gives the "as shipped" or bare arguments).

const ModelPacks := preload("res://scripts/world/model_packs.gd")
const AddonLoader := preload("res://scripts/addons/addon_loader.gd")
const Settings := preload("res://scripts/menu/settings.gd")

## The last describe()'s result ({} before main.gd made one).
static var last := {}


## `host`: main.gd's AddonHost (null: no add-ons).
static func describe(host: Node) -> Dictionary:
	var packs: Array = []
	ModelPacks.active()  # configured (the built-in ones only, before main.gd's configure)
	# Every pack in its order of use, those still unpacking or being checked too (in use once ready).
	for p: Dictionary in ModelPacks.packs:
		if not bool(p.get("on", true)) or str(p.get("problem", "")) != "":
			continue
		packs.append({"id": str(p["id"]), "title": str(p.get("short", p["title"])), "kind": str(p["kind"]), "models": int(p.get("count", 0)),
			"pending": "unpacking" if bool(p.get("unpacking", false)) else "checking" if bool(p.get("checking", false)) else ""})
	var running: Array = []
	var not_started: Array = []
	if host != null:
		for m: Dictionary in host.get("addons"):
			if m.has("node"):
				running.append({"id": str(m["id"]), "version": str(m["version"]), "source": str(m.get("source", ""))})
			elif bool(m.get("ok", false)) and AddonLoader.enabled(m):
				not_started.append({"id": str(m["id"]), "version": str(m["version"]), "error": str(m.get("error", m.get("problem", "")))})
			elif not bool(m.get("ok", false)) and str(m.get("source", "")) == "command line":
				not_started.append({"id": str(m["id"]), "version": str(m.get("version", "")), "error": str(m.get("problem", ""))})
	var chosen: Variant = Settings.get_value("model_packs", "choices")
	last = {"packs": packs, "addons": running, "addons_not_started": not_started,
		"look": str(Settings.get_value("graphics", "look")), "model_choices": (chosen as Dictionary).size() if chosen is Dictionary else 0}
	return last


static func line(d: Dictionary) -> String:
	var packs := PackedStringArray()
	for p: Dictionary in d.get("packs", []):
		var pending := str(p.get("pending", ""))
		packs.append("%s (%d%s)" % [p["title"], int(p["models"]), (", " + pending) if pending != "" else ""])
	var addons := PackedStringArray()
	for a: Dictionary in d.get("addons", []):
		addons.append("%s %s" % [a["id"], a["version"]])
	var text := "[profile] packs: %s; add-ons: %s" % [", ".join(packs) if not packs.is_empty() else "none",
		", ".join(addons) if not addons.is_empty() else "none"]
	var failed: Array = d.get("addons_not_started", [])
	if not failed.is_empty():
		var bits := PackedStringArray()
		for a: Dictionary in failed:
			bits.append("%s (%s)" % [a["id"], a["error"]])
		text += "; NOT STARTED: " + ", ".join(bits)
	text += "; look: %s; model choices: %d" % [d.get("look", ""), int(d.get("model_choices", 0))]
	return text
