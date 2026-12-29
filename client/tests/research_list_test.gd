extends Node
## v032-fo-t: the technology screen's list kept and updated in place (research_window.gd). Two windows on
## one model, one with --research-list=old (the list freed and made again on every change, tooltips at
## build), one as now (slots kept by technology, built hidden after `techs` arrive, tooltips on hover):
## the same order, states, looks and tooltips for several technology states; the same slot instances
## after a state change; an open adds no list nodes after the hidden build.
##   godot --headless --audio-driver Dummy --path client res://tests/research_list_test.tscn

const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const ResearchWindow := preload("res://scripts/ui/factorio/research_window.gd")
const TechSlot := preload("res://scripts/ui/factorio/tech_slot.gd")
const TestEnv := preload("res://tests/test_env.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


## A tech record as the bridge sends it (research.lua), 16 fields.
func _rec(name: String, order: String, pre: Array, state: int, trigger := "", essential := 1, level := 1, max_level := 1,
		effects: Array = []) -> Array:
	var pack := [["automation-science-pack", 1], ["logistic-science-pack", 1]] if trigger == "" else []
	return [name, order, pre, pack, 50, 15, state, trigger, effects, level, max_level,
		[["craft-item", "iron-plate"]] if trigger != "" else [], 0 if state != 1 else 250, "", essential, 0]


func _records(variant: int) -> Array:
	var out: Array = []
	for i in 40:
		# Shuffled orders (by name it would be another order), every third done, some locked.
		var order := "%c%02d" % [97 + (i * 7) % 5, (i * 13) % 40]
		var state := 2 if i % 3 == 0 else (1 if i % 3 == 1 else 0)
		if variant >= 1 and i % 5 == 1:
			state = 2  # researched since
		if variant >= 1 and i % 5 == 2 and state == 0:
			state = 1  # became available
		var pre: Array = [] if i < 2 else ["t%02d" % (i - 1)]
		out.append(_rec("t%02d" % i, order, pre, state, "", 1 if i % 4 != 0 else 0))
	out.append(_rec("trig", "a00", [], 1, "craft-item"))
	out.append(_rec("after-trig", "a01", ["trig"], 0))
	out.append(_rec("mining-productivity-3", "e00", ["t05"], 1, "", 1, 7, -1))
	out.append(_rec("steel-axe-2", "e01", [], 0, "", 1, 2, 3))
	out.append(_rec("automation-2", "e02", [], 1 if variant == 0 else 2, "", 1, 1, 1, [["unlock-recipe", "assembling-machine-2"]]))
	if variant == 0:
		out.append(_rec("gone-later", "a50", [], 1))
	else:
		out.append(_rec("new-later", "a49", [], 1))
	return out


func _send(m: UiModel, variant: int) -> void:
	m.handle({"t": "techs", "part": 1, "parts": 1, "l": _records(variant)})


## Everything a list slot shows, in the list's order.
func _look(w: ResearchWindow) -> Array:
	var out: Array = []
	for c in w._list.get_children():
		var s: TechSlot = c
		if s.is_queued_for_deletion():
			continue
		var tips: Array = s.tip_fn.call() if s.tip_fn.is_valid() else s.tip_lines
		out.append([s.tech, s.state, s.theme_type_variation, s.title, s.level, s.level_range, s.level_text, s.packs,
			str(tips), s.tooltip_text, s.visible, snappedf(s.modulate.a, 0.01), s.button_pressed,
			snappedf(s.progress, 0.001), s.queue_place, s.custom_minimum_size])
	return out


func _ids(w: ResearchWindow) -> Dictionary:
	var out := {}
	for t in w._slots:
		out[t] = (w._slots[t] as Object).get_instance_id()
	return out


func _same(a: ResearchWindow, b: ResearchWindow, what: String) -> void:
	var la := _look(a)
	var lb := _look(b)
	var first := -1
	for i in mini(la.size(), lb.size()):
		if la[i] != lb[i]:
			first = i
			break
	check(la.size() == lb.size() and first < 0, "%s: the same list as --research-list=old (%d vs %d slots; first differing %s / %s)"
		% [what, la.size(), lb.size(), la[first] if first >= 0 else "-", lb[first] if first >= 0 else "-"])
	check(a._slots.keys().size() == b._slots.keys().size(), "%s: as many slots kept as listed" % what)


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _ready() -> void:
	TestEnv.isolate("research-list-test")
	var m := UiModel.new()
	var old: ResearchWindow = ResearchWindow.new()
	old.list_old = true
	old.model = m
	var now: ResearchWindow = ResearchWindow.new()
	now.model = m
	add_child(old)
	add_child(now)
	await get_tree().process_frame

	# 1. The technologies arrive with both closed: the new one builds its list hidden, a few a frame.
	_send(m, 0)
	var count := m.techs.size()
	check(now._list.get_child_count() <= ResearchWindow.PREBUILD_STEP, "the hidden build makes at most %d slots in the message's frame: %d"
		% [ResearchWindow.PREBUILD_STEP, now._list.get_child_count()])
	check(old._list.get_child_count() == 0, "the old way builds nothing while closed")
	await _frames(ceili(float(count) / ResearchWindow.PREBUILD_STEP) + 2)
	check(now._pre_order.is_empty() and now._list.get_child_count() == count,
		"after %d frames the hidden list holds every technology: %d of %d" % [ceili(float(count) / ResearchWindow.PREBUILD_STEP), now._list.get_child_count(), count])
	check(now._list_sig == now._list_key(), "and its key is the open's, so the open builds nothing")
	var before_ids := _ids(now)
	var nodes_before := now._list.get_child_count()

	# 2. Open: no list nodes added, the same instances, the same list as the old build.
	old.open(true)
	now.open(true)
	check(now._list.get_child_count() == nodes_before and _ids(now) == before_ids, "an open after the hidden build adds no list nodes and keeps them: %d -> %d"
		% [nodes_before, now._list.get_child_count()])
	await get_tree().process_frame
	_same(old, now, "first open")
	var avail_first: TechSlot = now._list.get_child(0)
	check(avail_first.state == 1 and (now._list.get_child(now._list.get_child_count() - 1) as TechSlot).state == 2,
		"available first, researched last")

	# 3. A research finishes and the bridge resends the tree: kept slots, same list.
	m.handle({"t": "rs", "cur": "t04", "pr": 400, "q": ["t04", "t07"]})
	_same(old, now, "researching with a queue")
	_send(m, 1)
	await get_tree().process_frame
	_same(old, now, "after states changed (open)")
	var after := _ids(now)
	var kept := 0
	var moved := 0
	for t in before_ids:
		if after.has(t):
			moved += 1
			if after[t] == before_ids[t]:
				kept += 1
	check(moved > 30 and kept == moved, "every technology still listed keeps its slot instance: %d of %d" % [kept, moved])
	check(not after.has("gone-later") and after.has("new-later"), "a technology gone is freed, a new one made")

	# 4. While open an `rs` with nothing else changed touches only the research's progress.
	var look_before := _look(now)
	m.handle({"t": "rs", "cur": "t04", "pr": 650, "q": ["t04", "t07"]})
	var look_after := _look(now)
	var changed: Array = []
	for i in look_before.size():
		if look_before[i] != look_after[i]:
			changed.append(look_before[i][0])
	check(changed == ["t04"] and is_equal_approx((now._slots["t04"] as TechSlot).progress, 0.65),
		"an rs moves only the research's own slot: %s" % [changed])
	_same(old, now, "progress only")
	for w: ResearchWindow in [old, now]:
		(w._slots[w.selected] as TechSlot).set_pressed_no_signal(false)  # what a click on the selected one does
		w.select(w.selected)
	await get_tree().process_frame
	check((now._slots[now.selected] as TechSlot).button_pressed, "the selected slot clicked again stays pressed")
	_same(old, now, "the selected one clicked again")

	# 5. Closed again, a new tree arrives: built hidden into the same slots, the next open adds nothing.
	old.open(false)
	now.open(false)
	_send(m, 0)
	await _frames(ceili(float(m.techs.size()) / ResearchWindow.PREBUILD_STEP) + 2)
	var hidden_ids := _ids(now)
	var hidden_nodes := now._list.get_child_count()
	old.open(true)
	now.open(true)
	check(now._list.get_child_count() == hidden_nodes and _ids(now) == hidden_ids, "reopened after a hidden rebuild: no list nodes added")
	await get_tree().process_frame
	_same(old, now, "reopened after the techs came back")

	# 6. The switches and the essential filter, search.
	for w: ResearchWindow in [old, now]:
		w.essential_only = true
		w._list_sig = ""
		w._tree_key = ""
		w.refresh()
	_same(old, now, "essential only")
	for w: ResearchWindow in [old, now]:
		w.select("t09")
	_same(old, now, "essential only, a non-essential one selected")
	for w: ResearchWindow in [old, now]:
		w.essential_only = false
		w.orange_factorio = true
		w._list_sig = ""
		w.refresh()
	_same(old, now, "--research-orange=factorio")
	m.handle({"t": "rs", "cur": "t01", "pr": 100, "q": ["t01", "t02"]})
	_same(old, now, "--research-orange=factorio after the queue changed")
	for w: ResearchWindow in [old, now]:
		w.orange_factorio = false
		w.research_chain = false
		w._list_sig = ""
		w.refresh()
	_same(old, now, "--research-chain=off")
	for w: ResearchWindow in [old, now]:
		w.research_chain = true
		w._list_sig = ""
		w._search.text = "t1"
		w._refresh_tree()
	_same(old, now, "searching")
	for w: ResearchWindow in [old, now]:
		w._search.text = ""
		w._refresh_tree()
	_same(old, now, "search cleared")

	# 7. Tooltips: worked out on hover, the same lines as the old list's (its costs worked out at build).
	var s_old: TechSlot = old._slots["mining-productivity-3"]
	var s_now: TechSlot = now._slots["mining-productivity-3"]
	check(s_now.tip_lines.is_empty() and s_now.tip_fn.is_valid() and str(s_now.tip_fn.call()) == str(s_old.tip_fn.call()),
		"the tooltip worked out on hover equals the one made at build: %s" % [s_now.tip_fn.call()])
	var tip: Control = s_now._make_custom_tooltip("")
	check(tip != null, "and the slot's tooltip is made from it")
	if tip != null:
		tip.free()

	# 8. A hidden build started for another key, the key back to the open one before the open: the open
	# finishes it, the list holds every slot in order (it fails without `or not _pre_order.is_empty()`).
	for w: ResearchWindow in [old, now]:
		w.refresh()
		w.open(false)
	now.essential_only = true
	now._prebuild()
	check(not now._pre_order.is_empty() and now._list.get_child_count() < now._slots.size() + 1,
		"a hidden build for the essential-only key is under way")
	now.essential_only = false
	check(now._list_sig == now._list_key(), "the key is back to the shown one")
	for w: ResearchWindow in [old, now]:
		w.open(true)
	await get_tree().process_frame
	check(now._pre_order.is_empty(), "the open finished the hidden build")
	_same(old, now, "opened over an unfinished hidden build whose key came back")

	old.queue_free()
	now.queue_free()
	await get_tree().process_frame
	print("RESEARCH LIST FAILS: ", fails)
	get_tree().quit(1 if fails > 0 else 0)
