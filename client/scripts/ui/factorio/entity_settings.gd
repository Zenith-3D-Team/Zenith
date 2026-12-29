extends RefCounted
## Pieces of entity windows the others share (logic_windows.gd): a display panel's message row
## (its icon, text and condition, sent as gui.dp.msgs).

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const MenuKit := preload("res://scripts/menu/menu_kit.gd")
const LogicKit := preload("res://scripts/ui/factorio/logic_kit.gd")
const EntityPanels := preload("res://scripts/ui/factorio/entity_panels.gd")
const SignalKit := preload("res://scripts/ui/factorio/signal_kit.gd")


## A display panel message: its icon, text, the condition that shows it, and remove.
static func _message_row(screen, msgs: Array, i: int, send: Callable) -> Control:
	var m: Dictionary = msgs[i] if msgs[i] is Dictionary else {}
	msgs[i] = m
	var r := EntityPanels.row(4)
	var set_icon := func(sig: Dictionary) -> void:
		m["icon"] = sig
		send.call()
	r.add_child(EntityPanels.signal_slot(screen, m.get("icon"), SignalKit.kinds("icon"), set_icon, "Icon"))
	var text := MenuKit.textbox(str(m.get("text", "")), "Message")
	text.name = "MessageText"
	text.custom_minimum_size.x = Kit.px(150)
	var set_text := func(t: String) -> void:
		m["text"] = t
		send.call()
	# (Not while the icon chooser has the keyboard: the text is half written.)
	EntityPanels.send_text_when_left(text, set_text, Callable(),
		func() -> bool: return screen.picker != null and screen.picker.writes_into(text))
	LogicKit.icon_textbox(text, screen, "display_panel_message")
	r.add_child(text)
	var cond: Dictionary = (m.get("cond") as Dictionary).duplicate(true) if m.get("cond") is Dictionary else {"comparator": "<", "constant": 0}
	cond.erase("ful")
	var set_cond := func(c: Dictionary) -> void:
		m["cond"] = c
		send.call()
	r.add_child(EntityPanels._condition_editor(screen, cond, SignalKit.kinds("condition"), set_cond))
	var remove := func() -> void:
		if EntityPanels.take_out(msgs, m):
			send.call()
	r.add_child(EntityPanels.button("✕", remove, 32))
	return r
