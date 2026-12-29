extends RefCounted
## The player's own actions' sounds (v032-snd-w2, sound wave W2): Factorio's utility sounds for the cursor,
## tools, wires and planners through Sfx.play_utility (utility_sounds.gd, the install's table and volumes),
## the selection tools' started/ended sounds, and cannot_build with a refused build or an action out of
## reach (the client's own refusals here, the bridge's as `msg` `s`).
##
## `--action-sounds=off`: all of these silent, as before W2.
##
## Refusals: refuse() is the one place a refusal gets its sound (the bridge's: `msg` `s`). v032-snd-w2b:
## every refused action, not only building and reach: refuse(hud, text) for the client's own, the bridge's
## puppet.refuse_any (`msg` `rf` = 1). `--action-sounds=build`: only W2's building and reach refusals (and the
## other W2 sounds), the rest said silently as before W2b. A refusal's sound starts at most once in
## REFUSE_GAP_MS (a drag over many refused tiles: one sound, not one a tile).

const Sfx := preload("res://scripts/fx/sfx.gd")
const Switches := preload("res://scripts/switches.gd")

## Factorio's sound for a refused build or an action out of reach.
const REFUSE := "cannot_build"
## utility-constants.lua `clear_cursor_volume_modifier`: what Factorio plays clear_cursor at.
const CLEAR_CURSOR_GAIN := 0.6
## The `ui_sfx` names W2 added (the bridge's wire results): silent with the switch off too. The paste
## refusals' cannot-build (`ui_sfx`, before W2) plays either way, as before.
const BRIDGE_NAMES := ["wire_connect_pole", "wire_disconnect"]
## The shortest time between two refusal sounds (about 6 frames): cannot_build has no aggregation in the
## table, so Sfx's 40 ms repeat check alone would let a drag play it every few frames.
const REFUSE_GAP_MS := 100

## The same refusal text again within this plays no sound: held commands are resent every 0.15 s
## (player_input.gd REPEAT), so a held refused mine would otherwise sound 6-7 times a second.
const REPEAT_GAP_MS := 500

static var _refused_at := -100000
static var _refused_text := ""
static var _refused_text_at := -100000

## The selection tools' sounds, as base/prototypes/item.lua gives them (`select`, `alt_select`,
## `reverse_select`: [started_sound, ended_sound], files in the install's core/sound). Shift is the
## alternative select; an upgrade planner's right drag the reverse one.
const SELECTION := {
	"blueprint": {"select": ["blueprint-select", "blueprint-create"], "alt": ["blueprint-select", "blueprint-create"]},
	"copy": {"select": ["blueprint-select", "blueprint-create"], "alt": ["blueprint-select", "blueprint-create"]},
	"cut": {"select": ["blueprint-select", "blueprint-create"], "alt": ["blueprint-select", "blueprint-create"]},
	"decon": {"select": ["deconstruct-select-start", "deconstruct-select-end"],
		"alt": ["deconstruct-cancel-start", "deconstruct-cancel-end"]},
	"upgrade": {"select": ["upgrade-select-start", "upgrade-select-end"],
		"alt": ["upgrade-cancel-start", "upgrade-cancel-end"], "reverse": ["upgrade-select-start", "upgrade-select-end"]},
}


static func on() -> bool:
	return Switches.on("--action-sounds", true)


## Whether every refusal plays its sound (W2b, the default), or only building and reach
## (`--action-sounds=build`); false with the switch off.
static func every_refusal() -> bool:
	return on() and Switches.value("--action-sounds", "on").to_lower() != "build"


## One of Factorio's utility sounds by name, unless the switch is off. True when it started.
static func play(name: String, gain := 1.0) -> bool:
	if not on() or name == "":
		return false
	return Sfx.play_utility(name, null, "", gain)


## Whether a bridge `ui_sfx` name may play: W2's names follow the switch, the rest always.
static func allows(name: String) -> bool:
	return on() or not BRIDGE_NAMES.has(name)


## A refusal the client makes itself: the message, and cannot_build. `wide` true for the refusals W2b
## added (silent with `--action-sounds=build`), false for W2's building and reach ones.
static func refuse(hud, text: String, wide := true) -> void:  # hud: a Node in play, a test's stand-in in rail_avoid_test
	if hud.has_method("show_refusal"):
		hud.show_refusal(text)
	else:
		hud.show_message(text)
	refuse_sound(REFUSE, wide, text)


## A refusal's sound (`name` a utility sound, the bridge's `msg` `s`), at most once in REFUSE_GAP_MS, and the
## same `text` (when given) at most once in REPEAT_GAP_MS (a held command refused again at every resend).
## True when it started.
static func refuse_sound(name: String, wide := true, text := "") -> bool:
	if not on() or name == "" or (wide and not every_refusal()):
		return false
	var now := Time.get_ticks_msec()
	if now - _refused_at < REFUSE_GAP_MS:
		return false
	if text != "" and text == _refused_text and now - _refused_text_at < REPEAT_GAP_MS:
		return false
	_refused_at = now
	if text != "":
		_refused_text = text
		_refused_text_at = now
	return play(name)


## Tests: forget the last refusal's time and text, so the next one plays.
static func reset_refuse_gap() -> void:
	_refused_at = -100000
	_refused_text = ""
	_refused_text_at = -100000


## A selection tool's started (`start` true) or ended sound; `mode` "select", "alt" or "reverse".
## Nothing for a kind without them (a spidertron remote, mods' tools).
static func selection(kind: String, mode: String, start: bool) -> bool:
	if not on():
		return false
	var modes: Dictionary = SELECTION.get(kind, {})
	if not modes.has(mode):
		return false
	var pair: Array = modes[mode]
	Sfx.play_ui(str(pair[0] if start else pair[1]), 1.0, "", "UI")
	return true
