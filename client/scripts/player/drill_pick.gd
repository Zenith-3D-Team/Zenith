extends RefCounted
## Which mining drill the pipette (Q) puts in the hand over ore or crude oil: "For resources it will select
## the fastest available mining drill" (Factorio's own words for the control). Available: one the player has,
## else one whose recipe is unlocked.

const ProtoDB := preload("res://scripts/world/protos.gd")
const ResourceHints := preload("res://scripts/player/resource_hints.gd")


## The drills that mine `resource`: their resource categories (`eprops` `rk`) hold its own, and one that needs
## a fluid to be mined (`rf`, uranium ore) needs a drill that takes fluid in. [] when the bridge says no categories.
static func drills_for(resource: ProtoDB.EntityProto, protos: ProtoDB, eprops: Dictionary) -> Array[ProtoDB.EntityProto]:
	var out: Array[ProtoDB.EntityProto] = []
	var ore: Dictionary = ResourceHints._x(eprops, resource.id)
	var category := str(ore.get("rk", ""))
	if category == "":
		return out
	for id in protos.entities:
		var proto: ProtoDB.EntityProto = protos.entities[id]
		if proto.type != "mining-drill":
			continue
		var x: Dictionary = ResourceHints._x(eprops, proto.id)
		if ResourceHints._categories(x).has(category) and (not ore.has("rf") or ResourceHints._takes_fluid(x)):
			out.append(proto)
	return out


## Asks for the drills' Factoriopedia pages, which hold their mining speed (`mine_speed`), as the mouse comes
## over a resource, so that Q finds them there.
static func ask_speeds(resource: ProtoDB.EntityProto, protos: ProtoDB, model: Object) -> void:
	for proto in drills_for(resource, protos, model.eprops):
		model.pedia_page("entity", proto.name)


## The item of the fastest available drill for `resource`, or "". `item_of`: a prototype's item, or "".
static func pick(resource: ProtoDB.EntityProto, protos: ProtoDB, model: Object, item_of: Callable) -> String:
	var owned: Array = []
	var unlocked: Array = []
	for proto in drills_for(resource, protos, model.eprops):
		var item: String = item_of.call(proto)
		if item == "":
			continue
		if int(model.count_of(item)) > 0:
			owned.append([item, proto])
		elif _unlocked(item, model):
			unlocked.append([item, proto])
	return _fastest(owned if not owned.is_empty() else unlocked, model)


static func _unlocked(item: String, model: Object) -> bool:
	for r: Dictionary in model.recipes:
		if str(r["name"]) == item:
			return true
		for product in r["products"]:
			if product is Array and (product as Array).has(item):
				return true
	return false


## The fastest of [[item, prototype], ...]. While a speed is still on its way, the widest mining area stands in for it.
static func _fastest(drills: Array, model: Object) -> String:
	var speeds: Array[float] = []
	for d in drills:
		speeds.append(float((model.pedia_data("entity", d[1].name) as Dictionary).get("mine_speed", 0.0)))
	if speeds.has(0.0):
		for i in drills.size():
			speeds[i] = float(ResourceHints._x(model.eprops, drills[i][1].id).get("mr", 0.0))
	var best := ""
	var best_speed := -1.0
	for i in drills.size():
		if speeds[i] > best_speed:
			best = str(drills[i][0])
			best_speed = speeds[i]
	return best
