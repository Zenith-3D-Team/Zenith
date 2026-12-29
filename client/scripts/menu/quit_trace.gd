extends RefCounted
## One line when the client quits, and why: "[quit] <reason>; uptime 12.3 s; game joined: yes".
## Every quit path of ours calls note() right before get_tree().quit(); a quit that doesn't (a test's or probe's own
## get_tree().quit(), the engine ending) is caught by Bridge's _exit_tree through note_unrecorded().
## Mod-less, no files, only one line, written as errors are: on the disk at once, for the launcher, which tells a crash by its absence.

static var _noted := false


## True when a game was joined: the bridge got its welcome (a session started, not only the menu).
static func joined() -> bool:
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		var bridge: Node = (loop as SceneTree).root.get_node_or_null("Bridge")
		if bridge != null:
			return bool(bridge.get("connected")) or bool(bridge.get("world_ready"))
	return false


static func line(reason: String) -> String:
	return "[quit] %s; uptime %.1f s; game joined: %s" % [reason, Time.get_ticks_msec() / 1000.0, "yes" if joined() else "no"]


## Prints the line once (the first reason stands: a later path of the same quit adds nothing).
static func note(reason: String) -> void:
	if _noted:
		return
	_noted = true
	printerr(line(reason))  # (what print() writes stays in memory in a download, and is gone when the program is ended by force)


## For Bridge._exit_tree: the tree is leaving and nobody gave a reason.
static func note_unrecorded() -> void:
	note("tree left with no recorded reason (a script's or test's own get_tree().quit(), or the engine ending)")
