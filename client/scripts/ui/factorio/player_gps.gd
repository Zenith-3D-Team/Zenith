extends RefCounted
## Factorio's place-ping and place-in-chat (QOL M1), shared by the world (player_input.gd) and the
## map (map_view.gd). Factorio's defaults are mouse clicks (wiki, Keyboard bindings): Ctrl+Alt+left
## click pings the place under the mouse for every player (a gps tag posted in the chat, which the
## chat window pings on each map as it arrives), and Shift+left click while the chat is open puts
## the place as a gps tag in the chat's line. The clicks are fixed, as the other mouse controls are
## (controls_info.gd FIXED); the actions place_ping and place_in_chat (controls.gd) start without a
## key, for a key to be bound to them. Factorio's "Add ping" panel is left out (owner's choice).
##
## --ping-clicks=off: the two clicks do what they did before (Ctrl+Alt+click fast transfer or
## Factoriopedia, Shift+click a ghost or pasting settings); bound keys still work.

const Switches := preload("res://scripts/switches.gd")

static var clicks := not Switches.has("--ping-clicks=off")


## "ping" for Ctrl+Alt+left press, "chat" for Shift+left press while the chat's line is open,
## else "".
static func click_kind(mb: InputEventMouseButton, chat_open: bool) -> String:
	if not clicks or mb == null or not mb.pressed or mb.button_index != MOUSE_BUTTON_LEFT:
		return ""
	if mb.ctrl_pressed and mb.alt_pressed and not mb.shift_pressed:
		return "ping"
	if chat_open and mb.shift_pressed and not mb.ctrl_pressed and not mb.alt_pressed:
		return "chat"
	return ""


## Factorio's gps tag for a position (tiles) on a surface (its name; "" leaves it out): the tile's
## whole coordinates, "[gps=12,-30,nauvis]".
static func tag(at: Vector2, surface: String) -> String:
	var text := "[gps=%d,%d" % [floori(at.x), floori(at.y)]
	if surface != "":
		text += "," + surface
	return text + "]"
