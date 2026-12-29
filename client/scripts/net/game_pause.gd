extends RefCounted
## Pausing the Factorio game from Zenith: the debug menu's Pause (debug_menu.gd); a screenshot's
## pause (addons/shot_pause.gd) takes the same steps.
##
## A tick-paused game runs no mod code: the bridge neither reads nor sends until it resumes (real
## 2.1.24; RCON still runs). So:
## - Zenith pauses only where it can resume: over RCON (a server Zenith's menu started, or a server
##   on another PC whose relay carries RCON, server/relay.py --rcon-port). Single-player (hybrid) and
##   other servers have none, and a game paused there would be one Zenith couldn't leave.
## - The pause goes through the bridge's `/f3d-debug pause on`, so the console's rule applies (in
##   multiplayer only admins may); its answer waits until the game resumes, unless it was refused.
## - The connection's timeout is held off meanwhile (Bridge.expect_quiet): the silence is the pause.
## - It resumes over RCON, never through the bridge, which a paused game doesn't run.
## - The bridge has a command for it (save_back.lua), so the save keeps its achievements. A bridge from before 0.3.4 doesn't:
##   then it is a Lua command. Factorio doesn't run a save's first one (it only warns that achievements go off, and sends
##   nothing over RCON), so one that doesn't answer RESUMED is sent once more.

const RESUMED := "resumed"
const RESUME := "/f3d-pause off"
const UNKNOWN := "Unknown command"  # Factorio 2.1.28 over RCON
const RESUME_OLD := "/sc game.tick_paused = false rcon.print('" + RESUMED + "')"
const NO_RCON := "Pausing needs RCON, which only a server Zenith's menu started has, or a server on another PC whose relay carries RCON (its password given when connecting): a paused game runs no mod code, so Zenith couldn't resume it. Pause in Factorio itself (Ctrl+F9)"
const STAYS_PAUSED := "The game stays paused: press Ctrl+F9 and type /f3d-pause off in Factorio"


## Whether a game Zenith pauses can be resumed: `main` is main.gd, or a stand-in with _has_rcon().
static func can_resume(main) -> bool:
	return main != null and is_instance_valid(main) and main.has_method("_has_rcon") and main._has_rcon()


## Holds the connection's timeout off for `reason` and asks the bridge to pause, through `model`
## (ui_model.gd). Returns the command's id.
static func pause(model, reason: String) -> int:
	Bridge.expect_quiet(reason, true)
	return model.command("/f3d-debug pause on")


## Resumes the game over RCON (await it) and lets the timeout run again. False when RCON was gone or
## the game didn't say it resumed.
static func resume(main, reason: String) -> bool:
	var ran := false
	if can_resume(main):
		var reply := str(await main._run_command(RESUME)).strip_edges()
		if reply.begins_with(UNKNOWN) and can_resume(main):
			reply = str(await main._run_command(RESUME_OLD)).strip_edges()
			if reply == "" and can_resume(main):
				reply = str(await main._run_command(RESUME_OLD)).strip_edges()
		ran = reply == RESUMED
	Bridge.expect_quiet(reason, false)
	return ran


## Whether a `cmdr` answer to the pause says it didn't pause (refused, or the game runs): a paused
## game's answer only comes once it resumes, so one that comes while paused means it never paused.
static func refused(msg: Dictionary) -> bool:
	return int(msg.get("na", 0)) == 1 or int(msg.get("ok", 1)) == 0 \
		or (msg.get("dbg") is Dictionary and int(msg["dbg"].get("pa", 0)) == 0)
