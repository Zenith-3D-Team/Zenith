extends SceneTree
## Zenith's side of tools/live/base_game_win.py: gets into the game, opens the rocket silo made beside the character, presses
## its Launch button and says what the interface tells of a win until well after the rocket has gone.
## --win-to=<dir>: a window; saves pictures of the silo's window, the launch and after it.

const WIN_WORDS: Array[String] = ["victory", "you win", "you won", "finished the game", "game finished", "has been launched"]
const WATCH_SEC := 32.0  # the rocket is out of sight, and counted, some 20 s after the button

var _main: Node = null
var _dir := ""
var _go := ""  # a file made when the rocket stands ready


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--win-to="):
			_dir = arg.get_slice("=", 1)
		elif arg.begins_with("--win-go="):
			_go = arg.get_slice("=", 1)
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	_run.call_deferred()


func _run() -> void:
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	var bridge := root.get_node("Bridge")
	if not await _until(func() -> bool: return bridge.world_ready, 90.0):
		print("base_game_win: launch no world")
		quit(1)
		return
	var ui = _main.hud.ui
	var world = _main.world
	print("base_game_win: in the world")
	var silo := {}
	var find := func() -> bool:
		for c in world.chunks:
			for u in world.chunks[c].entities:
				var rec = world.chunks[c].entities[u]
				var proto = world.protos.entity(rec.proto_id)
				if proto != null and proto.name == "rocket-silo":
					silo["rec"] = rec
					return true
		return false
	if not await _until(func() -> bool: return FileAccess.file_exists(_go) and find.call(), 90.0):
		print("base_game_win: launch no silo drawn")
		quit(1)
		return
	var rec = silo["rec"]
	var button: Button = null
	var end := Time.get_ticks_msec() + 45000
	while Time.get_ticks_msec() < end:  # opened again until its rocket is ready
		if not ui.screen.is_open():
			_main.input._request_open(rec.unit, {"t": "open", "u": rec.unit, "p": rec.proto_id, "x": rec.fixed.x, "y": rec.fixed.y})
		await create_timer(1.0).timeout
		button = _main.find_child("LaunchRocket", true, false) as Button
		if button != null and not button.disabled and button.is_visible_in_tree():
			break
	await _picture("silo")
	if button == null or button.disabled:
		print("base_game_win: launch %s" % ("no Launch button; the silo's window is %s; messages: %s" % ["open" if ui.screen.is_open() else "closed", _messages()] if button == null else "the Launch button stays off: " + button.tooltip_text))
		quit(1)
		return
	var won: Array = []
	ui.model.game_ended.connect(func(info: Dictionary) -> void: won.append(info))
	button.pressed.emit()
	print("base_game_win: launch pressed")
	ui.screen.close()
	var told := {}
	end = Time.get_ticks_msec() + roundi(WATCH_SEC * 1000.0)
	var next := 0
	while Time.get_ticks_msec() < end:
		await create_timer(0.25).timeout
		_find_words(root, told)
		if next % 32 == 31:
			print("base_game_win: watch")
			await _picture("after-%02d" % (next / 4))
		next += 1
	print("base_game_win: win %s" % ("none" if told.is_empty() else ", ".join(told.keys())))
	print("base_game_win: won %s" % JSON.stringify(won))
	var shown: bool = ui.win_screen.is_open()
	ui.win_screen.confirm()
	print("base_game_win: screen %s" % ("open" if shown and not ui.win_screen.is_open() else "closed"))
	quit()


## What the game last said on the screen (a refusal, usually).
func _messages() -> String:
	var said := PackedStringArray()
	for child in _main.hud._messages.get_children():
		if child is Label:
			said.append((child as Label).text)
	return "none" if said.is_empty() else " | ".join(said)


func _until(done: Callable, sec: float) -> bool:
	var end := Time.get_ticks_msec() + roundi(sec * 1000.0)
	while Time.get_ticks_msec() < end:
		if done.call():
			return true
		await process_frame
	return false


func _find_words(node: Node, told: Dictionary) -> void:
	var text := ""
	if node is Label:
		text = (node as Label).text
	elif node is RichTextLabel:
		text = (node as RichTextLabel).get_parsed_text()
	if text != "" and (node as Control).is_visible_in_tree():
		for word in WIN_WORDS:
			if word in text.to_lower():
				told[text.left(80)] = true
	for child in node.get_children():
		_find_words(child, told)


func _picture(what: String) -> void:
	if _dir == "":
		return
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png(_dir.path_join(what + ".png"))
