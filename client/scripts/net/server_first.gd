extends RefCounted
## Settings > Graphics > Give the server the CPU first (main.gd _apply_priority): which Windows priority class
## the client's process takes while the server runs on this PC.
##
## `--server-first-class=normal|below` (fix/load-stall; default `normal`). Godot starts its process
## AboveNormal. `below` (before) took it to BelowNormal at the welcome: Windows runs a thread of a lower class
## only when no core has a higher one ready, so with every core busy at Normal (Factorio loading a save and
## catching up, the bridge's first load, other programs) the client's main thread, its render work and its
## worker threads got almost no CPU: loads from the menu stood still 5-52 s (laptop, a Normal-priority CPU
## burner on every core: 2 of 2 loads; the owner's 4-core desktop: 6 of 7 loads, 5.7-37.3 s). `normal` takes
## it to Normal instead: the server still comes before the client it used to be (AboveNormal), and the
## client's threads keep their turns beside Factorio's. Linux and macOS (renice) are unchanged.

const MODES := ["normal", "below"]


## The Windows class for the low side of the setting: "Normal", or "BelowNormal" with mode "below".
static func low_class(mode: String) -> String:
	return "BelowNormal" if mode.strip_edges().to_lower() == "below" else "Normal"
