extends Node
## Single player: the game pauses while the Esc menu is open, as in Factorio (front_end.gd's child). Only a world this
## Zenith plays alone on its own server; `--pause-in-menu=off` or Settings, Interface: it runs on behind the menu.
##
## A paused game runs no mod code: the bridge reads and sends nothing, so only RCON can let the game go again. So:
## - It pauses only where RCON works, with the bridge's own command (save_back.lua `/f3d-pause`; a Lua command would cost the
##   save its achievements), and only when the bridge says it paused. Someone else playing, a pause that isn't ours, a
##   bridge without the command: the game runs on behind the menu.
## - One command is out at a time, and _process compares what is with what should be: a menu closed before the answer has
##   come ends in a running game too.
## - An answer that got lost counts as paused, and the game is let go.
## - Letting go is asked for until the bridge says so, and again until something is heard from the bridge.

const GamePause := preload("res://scripts/net/game_pause.gd")
const RealTime := preload("res://scripts/util/real_time.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const Rcon := preload("res://scripts/menu/rcon.gd")

const REASON := "game menu"
const ASK := "/f3d-pause menu"
const CHECK := "/f3d-pause check"
## Two ticks from the menu opening: the character's "stand still" is on its way before the game stops listening.
const SETTLE_MSEC := 34
const AGAIN_MSEC := 2000
const BUSY_MSEC := 1000
const ANSWER_MSEC := 4000
## Leaving the game waits this long at most: a server that answers nothing is ended after it.
const LEAVE_MSEC := 15000
## A server that has loaded and says nothing for this long may have a world saved while paused.
const SILENT_MSEC := 3000

var fe: Node = null
## The game stands still because of the menu, as far as is known (after a lost answer: it may).
var paused := false
## let_go() is waiting.
var letting_go := false
var _open := false
var _jobs := 0  # what needs the game running (a save, leaving)
var _asking := false
## Not again until the menu is opened anew: someone plays along, another pause, no such command.
var _refused := false
var _next_at := 0
var _let_go_at := 0
var _listen_at := 0
var _paused_at := 0
var _failed := 0
## While the menu's game stands still, the engine's clock runs this slowly: everything drawn by shader time
## (water, belts, smoke, grass, machines) stands with it, and picks up where it stood. Not 0: what divides
## a move by a frame's length would get no number.
const STILL_SCALE := 0.0001
## No tick from the game for this long with the menu open: it stands still, whoever paused it (as
## event_sounds.gd's).
const STILL_MSEC := 500

var _still := false
var _scale_was := 1.0
var _tick := -1
var _tick_msec := 0
## When the game was let go, until the bridge has been heard since; 0: nothing to wait for.
var _released_at := 0
var _woken := false


static func on() -> bool:
	var arg := Switches.value("--pause-in-menu")
	return arg != "off" if arg != "" else bool(Settings.get_value("interface", "pause_in_menu"))


## Whether the drawn world stands still with a paused game (--pause-still=on|off, Settings, Interface).
static func still_on() -> bool:
	var arg := Switches.value("--pause-still")
	return arg != "off" if arg != "" else bool(Settings.get_value("interface", "pause_still"))


## The engine's clock slowed to a stand while the menu's game stands, and back as it was after. The
## interface goes on: what of it counts time asks for unscaled time.
func _keep_time() -> void:
	var stands := false
	if paused or (_open and _jobs == 0 and _playing()):
		var now := Time.get_ticks_msec()
		if Bridge.server_tick != _tick:
			_tick = Bridge.server_tick
			_tick_msec = now
		stands = (paused or (Bridge.world_ready and now - _tick_msec >= STILL_MSEC)) and still_on()
	if stands == _still:
		return
	_still = stands
	if stands:
		_scale_was = Engine.time_scale
		Engine.time_scale = STILL_SCALE
	else:
		Engine.time_scale = _scale_was
	RealTime.set_still(stands)


## The Esc menu was opened or closed.
func want(open: bool) -> void:
	if open and not _open:
		_refused = false
		_next_at = Time.get_ticks_msec() + SETTLE_MSEC
		_tick_msec = Time.get_ticks_msec()
	_open = open


## Until the game runs (at once when it isn't paused): before the server is left or ended.
func let_go() -> void:
	_jobs += 1
	letting_go = true
	var until := Time.get_ticks_msec() + LEAVE_MSEC
	while (paused or _asking) and _playing() and is_inside_tree() and Time.get_ticks_msec() < until:
		await get_tree().process_frame
	letting_go = false
	_jobs -= 1
	if paused and not _playing():
		_forget()


## `job` (a save by Factorio's own command, which a paused game doesn't write) with the game running; paused again after it
## if the menu is still open.
func while_running(job: Callable) -> bool:
	_jobs += 1
	await let_go()
	var ok: bool = await job.call()
	_jobs -= 1
	return ok


## Something under the open menu needs the game running (`on`, awaited until it does), or no longer (settings_window.gd
## measuring what this PC manages).
func run_under_menu(running: bool) -> void:
	_jobs += 1 if running else -1
	if running:
		await let_go()


## The game goes on behind this menu: the player's own Factorio is joining, which a paused game wouldn't let in.
func let_run() -> void:
	_refused = _open


## While the client waits for the welcome of a server it started, `waited` ms so far: a save written while the game was
## paused loads paused, and its bridge would never answer.
func wake_loaded(waited: int) -> void:
	if waited < SILENT_MSEC:
		_woken = false
		return
	if _woken or _asking or not _playing() or not _can_ask():
		return
	_woken = true
	_asking = true
	await _say(GamePause.RESUME)
	_asking = false
	_woken = fe.launcher.rcon.last_ok


func _exit_tree() -> void:
	if paused:
		_forget()
	if _still:
		_still = false
		Engine.time_scale = _scale_was
		RealTime.set_still(false)


func _process(_delta: float) -> void:
	_keep_time()
	if not (_open or paused or _released_at > 0):
		return
	if not _playing():
		_forget()
		return
	if paused and not MomentHold.on:
		MomentHold.begin()  # (a screenshot's end lets the picture go too)
	if _asking or fe.launcher.saving > 0:
		return  # (`/f3d-save` lets the game run for the file and pauses it again: in order after that)
	var now := Time.get_ticks_msec()
	if paused:
		if not _wanted():
			if now >= _let_go_at:
				_let_game_go()
		elif now >= _next_at:
			_check()
	elif now >= _next_at and _wanted() and Bridge.world_ready and _can_ask() and not fe._join_loading():
		_pause()
	elif _released_at > 0 and now >= _listen_at:
		_listen()


## A server of ours is running this game.
func _playing() -> bool:
	return fe != null and fe.session == "launched" and fe.launcher.is_running()


func _wanted() -> bool:
	return _open and _jobs == 0 and not _refused and fe.plays_alone() and on()


func _can_ask() -> bool:
	return fe.launcher.rcon.is_open() or (Rcon.rcon_safe() and fe.launcher.rcon.can_reconnect())


func _say(line: String) -> String:
	return str(await fe.launcher.rcon.run(get_tree(), line, ANSWER_MSEC)).strip_edges()


func _pause() -> void:
	_asking = true
	Bridge.expect_quiet(REASON, true)
	var said: String = await _say(ASK)
	_asking = false
	var lost: bool = not fe.launcher.rcon.last_ok
	var now := Time.get_ticks_msec()
	if said == "paused" or lost:
		_refused = _refused or lost
		paused = true
		_failed = 0
		_paused_at = now
		_let_go_at = 0
		_next_at = now + AGAIN_MSEC
		_released_at = 0
		MomentHold.begin()
		Bridge.hold_sends(true)
		return
	Bridge.expect_quiet(REASON, false)
	if said == "busy":
		_next_at = now + BUSY_MSEC
	else:
		_refused = true


func _let_game_go() -> void:
	_asking = true
	var said: String = await _say(GamePause.RESUME)
	_asking = false
	if not paused:
		return
	# Without RCON the bridge itself can show that the game runs.
	if said == GamePause.RESUMED or said.begins_with(GamePause.UNKNOWN) or Bridge.heard_since(_paused_at + BUSY_MSEC):
		_runs_again()
		return
	_let_go_at = Time.get_ticks_msec() + AGAIN_MSEC
	_failed += 1
	if _failed == 2 and fe.main != null and fe.main.get("hud") != null:
		fe.main.hud.show_message(GamePause.STAYS_PAUSED)


## Every 2 s: whether it is still paused (a command may have let it go: then it stays so), and still nobody else there.
func _check() -> void:
	_asking = true
	var said: String = await _say(CHECK)
	_asking = false
	_next_at = Time.get_ticks_msec() + AGAIN_MSEC
	if not paused or fe.launcher.saving > 0:
		return
	if said.begins_with("running"):
		_refused = true
		_runs_again()
	elif said.begins_with("paused ") and int(said.get_slice(" ", 1)) > 0:
		_refused = true


func _runs_again() -> void:
	_forget()
	_released_at = Time.get_ticks_msec()
	_listen_at = _released_at + AGAIN_MSEC
	var governor: Variant = fe.main.get("ups_governor") if fe.main != null else null
	if governor != null and is_instance_valid(governor):
		governor.measure_afresh()


## Let go and nothing heard from the bridge yet: said once more. Another pause meanwhile (the debug menu's) is left alone.
func _listen() -> void:
	if Bridge.heard_since(_released_at + SETTLE_MSEC) or Bridge.quiet_expected():
		_released_at = 0
		return
	_asking = true
	await _say(GamePause.RESUME)
	_asking = false
	_listen_at = Time.get_ticks_msec() + AGAIN_MSEC


## The client's own side as in a running game.
func _forget() -> void:
	_released_at = 0
	if not paused:
		return
	paused = false
	_tick_msec = Time.get_ticks_msec()  # (the game has half a second to send a tick again)
	_keep_time()
	MomentHold.end()
	Bridge.expect_quiet(REASON, false)
	Bridge.hold_sends(false)
