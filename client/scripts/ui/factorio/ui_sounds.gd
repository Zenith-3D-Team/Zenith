extends Node
## Factorio's GUI clicks (W1 of the v032 sound wave): every button, tab, checkbox, slider, switch and
## list in Factorio's windows (factorio_ui.gd) and in the menus (front_end.gd) plays the sound its
## Factorio style gives it: the style's `left_click_sound` in the player's install's
## `core/prototypes/style.lua` (or its dropdown's `opened_sound`), through the style's `parent`s and,
## without one, its type's default style (a button_style's is `button`). An empty `{}` is Factorio's
## "no sound": inventory slots, weapon slots and the like stay silent, as in the game (an item's own
## pick/move sound is item_sounds.gd's). Nothing of Factorio's is kept here: only style names.
##
## One hook (SceneTree.node_added, for the nodes under the roots install() was given): a control is
## matched to a style by its theme_type_variation (VARIATIONS), else by its class (Button -> button,
## CheckBox -> checkbox or radiobutton, HSlider -> slider, TabBar -> tab, OptionButton -> dropdown,
## ItemList -> the utility sound list_box_click). A control can name its own with the meta `ui_click`
## (a style name, "utility:<name>", or a file "core/sound/x.ogg"), or opt out with `ui_click = ""`
## (it plays its own, or none); the meta `ui_click_on` names the signal that is its click
## ("gui_input": a left mouse press), for controls of Zenith's own (switch.gd, notched_slider.gd).
##
## One sound a click, never two: what a frame clicked is played once, at the frame's end. The menus'
## and Zenith's own windows' explicit `Sfx.play_ui("gui-click")`-style calls (LEGACY) under a root are
## held until then too: a control's style wins over them (a menu's Back is back_button's, gui-click,
## as Factorio's style data has it), alone they play their style's sound. Right and middle clicks
## don't click (Factorio's is the *left* click sound).
##
## --ui-clicks=on (default) as above; =old: as before (the menus' own calls only, the in-game windows
## silent, the menus' Back gui-back); =off: no clicks at all. Chat and console: console_message for
## a chat line, console_player_joined / console_player_left as a player connects or leaves (watch()).

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Switches := preload("res://scripts/switches.gd")

const FILE := "core/prototypes/style.lua"
## Zenith's theme type variations (kit.gd, menu_kit.gd) -> Factorio's style.
const VARIATIONS := {
	"FGreenButton": "green_button", "FRedButton": "red_button", "FFrameAction": "frame_action_button",
	"FDarkButton": "dark_button", "FSlot": "inventory_slot", "FSlotButton": "slot_button",
	"FRedSlotButton": "red_slot_button", "FTab": "tab", "FPageButton": "slot_sized_button",
	"FBluePageButton": "slot_sized_button_blue", "FRedPageButton": "slot_sized_button_red",
	"FGreenPageButton": "slot_sized_button_green", "FGreenSlot": "green_slot", "FYellowSlot": "yellow_slot",
	"FRedSlot": "red_slot", "FSideButton": "side_menu_button", "FConfirmButton": "confirm_button",
	"FBackButton": "back_button", "FRedBackButton": "red_back_button", "FQueueSlot": "crafting_queue_slot",
	"FTechAvailable": "technology_slot", "FTechResearched": "technology_slot", "FTechUnavailable": "technology_slot",
	"FTechConditional": "technology_slot", "FToolSlot": "tool_equip_ammo_slot", "FMenuButton": "menu_button",
	"FMenuButtonGreen": "menu_button_continue", "FListItem": "utility:list_box_click",
	"FListItemSelected": "utility:list_box_click",
}
## The menus' and Zenith's own windows' explicit sounds (Sfx.play_ui names) -> the style they stand for.
const LEGACY := {
	"gui-click": "button", "gui-back": "back_button", "gui-checkbox-click": "checkbox", "gui-tab": "tab",
	"gui-slider": "slider", "gui-green-confirm": "green_button", "gui-radio-button": "radiobutton",
	"gui-switch": "switch",
}

## "on", "old" or "off" (--ui-clicks).
static var mode := Switches.value("--ui-clicks", "on")
## Plays a resolved sound ({"path", "volume"} or {"utility"}); tests swap it for a recorder.
static var player := Callable()
## Clicks played since the start (tests, probes).
static var played := 0

static var _hook: Node = null
static var _roots: Array = []
static var _styles := {}  # style name -> {"type", "parent", "click"?, "opened"?}; "click" {} = none
static var _loaded_from := "\u0001"
static var _sound_cache := {}  # "click:<style>" / "opened:<style>" -> resolved sound
static var _has_pending := false
static var _pending := {}
static var _pending_control := false
static var _flush_queued := false
static var _players := {}  # watch(): player index -> connected
static var _players_seen := false
static var _watched: WeakRef = null  # watch()'s model

static var _FILE_RE := RegEx.create_from_string("\"__([a-z0-9-]+)__/([^\"]+\\.(?:ogg|wav))\"")
static var _VOL_RE := RegEx.create_from_string("volume\\s*=\\s*([0-9.]+)")
static var _STR_KEY := {}


## Starts the clicks for every control under `root` (the Factorio UI, the menus). Again for the same
## root does nothing. Off for --ui-clicks=old/off.
static func install(root: Node) -> void:
	if mode != "on" or root == null or not root.is_inside_tree():
		return
	_roots = _roots.filter(func(r) -> bool: return is_instance_valid(r))
	if root in _roots:
		return
	_roots.append(root)
	var tree := root.get_tree()
	if _hook == null or not is_instance_valid(_hook):
		_hook = (load("res://scripts/ui/factorio/ui_sounds.gd") as GDScript).new()
		_hook.name = "UiSounds"
		tree.root.add_child.call_deferred(_hook)
	# Connected to the hook node's own method: the connection goes with the node at shutdown (a
	# static method's outlived the script's unload and crashed Godot on quit).
	if not tree.node_added.is_connected(_hook._node_added):
		tree.node_added.connect(_hook._node_added)
	var walk: Array = [root]
	while not walk.is_empty():
		var n: Node = walk.pop_back()
		_attach(n)
		walk.append_array(n.get_children(true))


## Chat lines (console_message) and players connecting or leaving (console_player_joined/left) of a
## ui_model.gd.
static func watch(model: Object) -> void:
	if mode != "on" or model == null:
		return
	if model.has_signal("chat_received") and not model.chat_received.is_connected(_on_chat):
		model.chat_received.connect(_on_chat)
	# Held weakly: a callable binding the model on the model's own signal would keep it (RefCounted) for ever.
	_watched = weakref(model)
	_players_seen = false
	if model.has_signal("players_changed") and not model.players_changed.is_connected(_on_players):
		model.players_changed.connect(_on_players)


## Sfx.play_ui's question: is `sound` a click this hook plays (or silences) instead? True: don't play it.
static func takes(sound: String) -> bool:
	if mode == "old" or not LEGACY.has(sound):
		return false
	if mode == "off":
		return true
	_roots = _roots.filter(func(r) -> bool: return is_instance_valid(r))
	if _roots.is_empty():
		return false  # no UI hooked (a test's Sfx alone): as before
	_queue(style_sound(str(LEGACY[sound])), false)
	return true


## The sound a control's click plays now: {"path", "volume"}, {"utility"} or {} (none).
static func sound_of(c: Node) -> Dictionary:
	var own := str(c.get_meta("ui_click", "\u0001"))
	if own != "\u0001":
		return _named(own)
	if c is Control:
		var v := str((c as Control).theme_type_variation)
		if VARIATIONS.has(v):
			return _named(str(VARIATIONS[v]))
	if c is OptionButton:
		return opened_sound("dropdown")
	if c is CheckBox:
		return style_sound("radiobutton" if (c as CheckBox).button_group != null else "checkbox")
	if c is CheckButton:
		return style_sound("checkbox")
	if c is BaseButton:
		return style_sound("button")
	if c is Slider:
		return style_sound("slider")
	if c is TabBar:
		return style_sound("tab")
	if c is ItemList:
		return {"utility": "list_box_click"}
	return {}


## A style's left_click_sound through its parents: {"path", "volume"} or {} (none, or no such style).
static func style_sound(style: String) -> Dictionary:
	return _resolve("click", style)


## A style's opened_sound (dropdowns).
static func opened_sound(style: String) -> Dictionary:
	return _resolve("opened", style)


## Read style.lua again on the next ask (a test's install).
static func reset() -> void:
	_styles.clear()
	_sound_cache.clear()
	_loaded_from = "\u0001"


## Forgets the hooked roots and anything pending (tests).
static func uninstall() -> void:
	_roots.clear()
	_has_pending = false
	_pending = {}
	_pending_control = false


## The file's text -> style name -> {"type", "parent", "click"?, "opened"?} ("click" {} = none). Tests too.
static func parse(text: String) -> Dictionary:
	var out := {}
	var lt := SoundBank.LuaText.new(_without_comments(text), FILE)
	var at := lt.text.find("\"gui-style\"")
	if at < 0:
		return out
	var open := lt.enclosing(at)
	if open < 0:
		return out
	for child: Array in lt.children(open):
		var name := str(child[1])
		if name == "":
			continue
		var s_open := int(child[0])
		var own := lt.top_level(s_open)
		var entry := {"type": _str_value(own, "type"), "parent": _str_value(own, "parent")}
		var subs := lt.children(s_open)
		var click: Variant = _sound_value(lt, own, subs, "left_click_sound")
		if click == null:
			# A switch's or slider's sound is its button sub-style's (style.lua's switch_style, slider_style).
			click = _nested_sound(lt, subs, "left_click_sound")
		if click != null:
			entry["click"] = click
		var opened: Variant = _sound_value(lt, own, subs, "opened_sound")
		if opened != null:
			entry["opened"] = opened
		out[name] = entry
	return out


# --- the hook --------------------------------------------------------------------------------

func _node_added(n: Node) -> void:
	_on_node_added(n)


func _exit_tree() -> void:
	var tree := get_tree()
	if tree != null and tree.node_added.is_connected(_node_added):
		tree.node_added.disconnect(_node_added)
	if _hook == self:
		_hook = null
		_roots.clear()
		_has_pending = false
		_pending = {}
		_pending_control = false
		_flush_queued = false


static func _on_node_added(n: Node) -> void:
	if _roots.is_empty():
		return
	if not (n is BaseButton or n is Slider or n is TabBar or n is ItemList or n.has_meta("ui_click_on")):
		return
	for r in _roots:
		if is_instance_valid(r) and (r == n or (r as Node).is_ancestor_of(n)):
			_attach(n)
			return


static func _attach(n: Node) -> void:
	if n.has_meta("_ui_click_hooked"):
		return
	if str(n.get_meta("ui_click", "\u0001")) == "":
		return
	var on := str(n.get_meta("ui_click_on", ""))
	if on == "gui_input" and n is Control:
		(n as Control).gui_input.connect(_on_input.bind(n))
	elif on != "":
		if not n.has_signal(on):
			return
		n.connect(on, _on_signal.bind(n))
	elif n is OptionButton:
		(n as OptionButton).pressed.connect(_on_click.bind(n))
		(n as OptionButton).item_selected.connect(_on_list_pick)
	elif n is BaseButton:
		var b := n as BaseButton
		b.pressed.connect(_on_click.bind(n))
		if b.button_mask != MOUSE_BUTTON_MASK_LEFT:
			b.gui_input.connect(_on_button_input.bind(n))
	elif n is Slider:
		(n as Slider).drag_started.connect(_on_click.bind(n))
	elif n is TabBar:
		(n as TabBar).tab_clicked.connect(_on_tab.bind(n))
	elif n is ItemList:
		(n as ItemList).item_clicked.connect(_on_item_clicked.bind(n))
	else:
		return
	n.set_meta("_ui_click_hooked", true)


static func _on_click(n: Node) -> void:
	if n.get_meta("_ui_click_button", MOUSE_BUTTON_LEFT) != MOUSE_BUTTON_LEFT:
		return  # a right or middle click on a slot: Factorio's is the left click's sound
	_queue(sound_of(n), true)


## A signal of the control's own (`ui_click_on`), whatever it carries.
static func _on_signal(a0 = null, a1 = null, a2 = null, a3 = null) -> void:
	# bind() puts the control last: find it among the arguments.
	for a in [a3, a2, a1, a0]:
		if a is Node:
			_queue(sound_of(a), true)
			return


static func _on_input(e: InputEvent, n: Node) -> void:
	var mb := e as InputEventMouseButton
	if mb != null and mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
		if n is Control and n.get_parent() != null and n.get_parent().get("enabled") == false:
			return  # a disabled notched slider
		_queue(sound_of(n), true)


static func _on_button_input(e: InputEvent, n: Node) -> void:
	var mb := e as InputEventMouseButton
	if mb != null and mb.pressed:
		n.set_meta("_ui_click_button", mb.button_index)


static func _on_tab(_tab: int, n: Node) -> void:
	_queue(sound_of(n), true)


static func _on_item_clicked(_index: int, _at: Vector2, button: int, n: Node) -> void:
	if button == MOUSE_BUTTON_LEFT:
		_queue(sound_of(n), true)


static func _on_list_pick(_index: int) -> void:
	_queue({"utility": "list_box_click"}, true)


static func _on_chat(from: String, _text: String) -> void:
	# The game's own lines (research, ...) have no sender and their own sounds, not the chat one.
	if mode == "on" and from != "":
		_play({"utility": "console_message"})


static func _on_players() -> void:
	var model: Object = _watched.get_ref() if _watched != null else null
	if mode != "on" or model == null:
		return
	var now := {}
	for p in model.get("players"):
		if p is Dictionary:
			now[int(p.get("index", 0))] = bool(p.get("connected", false))
	var me := int(model.get("me_player"))
	if _players_seen:
		for i: int in now:
			if i == me:
				continue
			var was := bool(_players.get(i, false))
			if now[i] and not was:
				_play({"utility": "console_player_joined"})
			elif was and not now[i]:
				_play({"utility": "console_player_left"})
		for i: int in _players:
			if not now.has(i) and _players[i] and i != me:
				_play({"utility": "console_player_left"})
	_players = now
	_players_seen = true


## What a frame clicked: the first control's sound, else the first explicit call's; played at its end.
static func _queue(sound: Dictionary, from_control: bool) -> void:
	if mode != "on":
		return
	if from_control:
		if _pending_control:
			return
		_pending = sound
		_pending_control = true
		_has_pending = true
	elif not _has_pending:
		_pending = sound
		_has_pending = true
	if not _flush_queued:
		_flush_queued = true
		if _hook != null and is_instance_valid(_hook):
			_hook.call_deferred("_flush")
		else:
			_flush.call_deferred()


static func _flush() -> void:
	_flush_queued = false
	if not _has_pending:
		return
	var s := _pending
	_has_pending = false
	_pending = {}
	_pending_control = false
	_play(s)


static func _play(s: Dictionary) -> void:
	if s.is_empty():
		return
	played += 1
	if player.is_valid():
		player.call(s)
		return
	var sfx: Script = load("res://scripts/fx/sfx.gd")
	if s.has("utility"):
		sfx.call("play_utility", str(s["utility"]))
	else:
		var path := str(s["path"])
		sfx.call("play_ui", path, float(s.get("volume", 1.0)), "ui/" + path.get_file().get_basename())


# --- style.lua -------------------------------------------------------------------------------

static func _named(own: String) -> Dictionary:
	if own == "":
		return {}
	if own.begins_with("utility:"):
		return {"utility": own.trim_prefix("utility:")}
	if own.ends_with(".ogg") or own.ends_with(".wav"):
		return {"path": own, "volume": 1.0}
	return style_sound(own)


static func _resolve(what: String, style: String) -> Dictionary:
	_ensure()
	var key := what + ":" + style
	if _sound_cache.has(key):
		return _sound_cache[key]
	var out := {}
	var name := style
	var seen := {}
	while name != "" and not seen.has(name) and _styles.has(name):
		seen[name] = true
		var e: Dictionary = _styles[name]
		if e.has(what):
			out = e[what]
			break
		var parent := str(e.get("parent", ""))
		if parent == "":
			# Without a parent, a style inherits its type's default style (button_style -> button).
			parent = str(e.get("type", "")).trim_suffix("_style")
			if parent == name:
				parent = ""
		name = parent
	_sound_cache[key] = out
	return out


static func _ensure() -> void:
	var dir := SoundBank.data_dir()
	if dir == _loaded_from:
		return
	_loaded_from = dir
	_styles.clear()
	_sound_cache.clear()
	if dir == "":
		return
	var path := dir.path_join(FILE)
	if not FileAccess.file_exists(path):
		print("ui_sounds: no %s in the install: no GUI clicks" % FILE)
		return
	_styles = parse(FileAccess.get_file_as_string(path))


## `key = "x"` among a table's own keys, or "".
static func _str_value(own: String, key: String) -> String:
	if not _STR_KEY.has(key):
		_STR_KEY[key] = RegEx.create_from_string("(?:^|[^a-z_])" + key + "\\s*=\\s*\"([^\"]*)\"")
	var m: RegExMatch = (_STR_KEY[key] as RegEx).search(own)
	return m.get_string(1) if m != null else ""


## A sound key among a table's own: a file string, a table (`{filename, volume}`, `{{...}}`, `{}` none);
## null when the key isn't there.
static func _sound_value(lt, own: String, subs: Array, key: String) -> Variant:
	var s := _str_value(own, key)
	if s != "":
		var m := _FILE_RE.search("\"" + s + "\"")
		return {"path": "%s/%s" % [m.get_string(1), m.get_string(2)], "volume": 1.0} if m != null else {}
	for c: Array in subs:
		if str(c[1]) == key:
			var body: String = lt.body(int(c[0]))
			var f := _FILE_RE.search(body)
			if f == null:
				return {}
			var v := _VOL_RE.search(body)
			return {"path": "%s/%s" % [f.get_string(1), f.get_string(2)], "volume": float(v.get_string(1)) if v != null else 1.0}
	return null


## The first button sub-style's sound (a switch's `button`, a slider's `button`), or null.
static func _nested_sound(lt, subs: Array, key: String) -> Variant:
	for c: Array in subs:
		if not str(c[1]).ends_with("button"):
			continue  # graphical sets, labels...: the button sub-styles only
		var open := int(c[0])
		var own: String = lt.top_level(open)
		if not own.contains("_style\""):
			continue
		var s = _sound_value(lt, own, lt.children(open), key)
		if s != null:
			return s
	return null


## Lua comments blanked (a brace in one would unbalance the tables), strings kept.
static func _without_comments(text: String) -> String:
	if not text.contains("--"):
		return text
	var lines := text.split("\n")
	for i in lines.size():
		var l := lines[i]
		var at := l.find("--")
		if at < 0:
			continue
		# a "--" inside a string stays (count the quotes before it)
		if l.substr(0, at).count("\"") % 2 == 1:
			continue
		lines[i] = l.substr(0, at)
	return "\n".join(lines)
