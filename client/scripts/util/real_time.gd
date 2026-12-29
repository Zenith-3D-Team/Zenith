extends RefCounted
## While the Esc menu's game stands still (menu_pause.gd) the engine's clock is slowed to a stand,
## and every frame's `delta` with it. What goes on under the menu (sounds, music, the interface, the
## connection) asks here for the frame's length by the wall clock.

static var _still := false
static var _since := 0  # the process frame the clock was slowed in


## menu_pause.gd slows the clock or lets it go.
static func set_still(still: bool) -> void:
	_still = still
	_since = Engine.get_process_frames()


## `scaled` (a _process's delta) by the wall clock. In the frame the clock is slowed in, delta was
## worked out before that and is real already.
static func delta(scaled: float) -> float:
	if _still and Engine.get_process_frames() > _since and Engine.time_scale > 0.0:
		return scaled / Engine.time_scale
	return scaled
