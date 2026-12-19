extends Node

const Cursor := preload("cursor.gd")
const Machine := preload("machine_hover.gd")
const Switches := preload("res://scripts/switches.gd")
const GROUPS := {
	"Machine cursor": {"machines": "Show machine tooltip", "buildings": "Buildings, chests, belts & trains",
		"belts": "Transport belt tooltip",
		"inputs": "Ingredient / input icons",
		"input_counts": "Input quantities", "output_counts": "Output / metric quantities",
		"speed": "Speed", "progress": "Progress bar", "time": "Bar label",
		"percent": "Progress percentage"},
	"Fluids": {"fluids": "Compact fluid tooltip", "capacity": "Fluid capacity", "temperature": "Fluid temperature"},
	"Machine side panel": {"details": "Use detailed panel", "owners": "Mod names", "status": "Machine status",
		"panel_speed": "Speed", "rates": "Production rates", "quality": "Quality", "pollution": "Pollution",
		"finished": "Products / kills", "contents": "Inventory", "last": "Last user", "health": "Health", "electricity": "Energy"},
}
## Building types outside MACHINE_TYPES that get concise visual cursor cards (and need hinfo,
## except purely local types like transport-belt and splitter which read rec.extra / pedia_data).
const HINFO_BUILDING_TYPES := [
	"heat-pipe", "electric-pole", "pipe", "pipe-to-ground", "storage-tank", "infinity-pipe",
	"container", "logistic-container", "linked-container", "infinity-container",
	"cargo-landing-pad", "space-platform-hub", "cargo-bay",
	"underground-belt", "linked-belt",
	"train-stop", "rail-signal", "rail-chain-signal",
	"locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon",
	"car", "spider-vehicle",
	"wall", "gate", "land-mine",
	"entity-ghost", "resource",
]
const LOCAL_BUILDING_TYPES := ["transport-belt", "splitter", "lane-splitter"]

var options := {}
var _ui
var _legacy := Switches.has("--entity-tooltip=legacy")


func addon_start(api) -> void:
	_ui = api.ui
	options.size_pct = api.settings.add("size_pct", "number", 100, "Tooltip size",
		{"section": "Cursor", "min": 75, "max": 150, "step": 5, "unit": "%"})
	options.offset = api.settings.add("offset", "number", 18, "Distance from pointer",
		{"section": "Cursor", "min": 4, "max": 48, "unit": "px"})
	for section in GROUPS:
		for key in GROUPS[section]:
			options[key] = api.settings.add(key, "bool", not (key in ["temperature", "belts"]), GROUPS[section][key], {"section": section})
	api.settings.changed.connect(_changed)
	if not _ui.set_hover_provider(self):
		api.note("Another add-on already controls hover tooltips.")


func _changed(id: String, value: Variant) -> void:
	options[id] = value
	_ui.set_hover_provider(self)


func addon_stop() -> void:
	_ui.set_hover_provider(null)
	_ui = null


func create_cursor() -> Control:
	if Switches.value("--fluid-cursor-label").to_lower() == "styled":
		return null
	return Cursor.new(options) if options.machines or options.buildings or options.belts or options.fluids else null


func wants_hinfo(kind: String) -> bool:
	if (options.details or options.machines) and kind in Machine.MACHINE_TYPES:
		return true
	return options.buildings and kind in HINFO_BUILDING_TYPES


func handles_entity(kind: String, _info: Dictionary) -> bool:
	return options.details and not _legacy and kind in Machine.MACHINE_TYPES


func draw_entity(panel, stats, info, owners, power, working, health) -> void:
	var reason := str(info.get("reason", ""))
	if power >= 0:
		reason = ["no_power", "low_power", "not_plugged_in_electric_network"][power]
	elif reason == "" and working >= 0:
		reason = "working" if working == 1 else "not_working"
	Machine.present(panel, stats, info, owners, reason, health, options)
