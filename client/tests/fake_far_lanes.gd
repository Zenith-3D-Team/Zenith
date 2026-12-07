extends Node
## Stands in for belt_lanes.gd in belt_items.gd's tests: far icons made for no chunk (`built_chunks()` empty), so an
## item on a dropped lane would wait for icons that never come (Job._go). A test may set `built` (chunks made) and
## `tiles` (chunk -> sorted tile keys with icons, belt_lanes.gd tiles_for) to say which icons exist.
var distance := 100
var near := 0
var chunks_ver := 1
var built := {}
var tiles := {}
## (--belt-fullsim, belt_lanes.gd sim_radius / draw_window) 0: off, as before; the last square handed over.
var fs_r := 0
var fs_draw := 0
var focus := Vector2.ZERO
var last_square := Vector3(0.0, 0.0, -1.0)
var heard := []  # [sim ms a tick, lanes + items] per job (fullsim_heard)
var figs := {}  # the last telemetry figures (fullsim_heard)


func sim_radius() -> int:
	return fs_r


func draw_window() -> int:
	return fs_draw if fs_r > 0 else near


func fullsim_heard(sim_ms: float, count: int, _now := -1, _figs := {}) -> bool:
	heard.append([sim_ms, count])
	if not _figs.is_empty():
		figs = _figs
	return false


func built_chunks() -> Dictionary:
	return built.duplicate()


func tiles_for(chunks: Dictionary) -> Dictionary:
	var out := {}
	for c in chunks:
		if built.has(c):
			out[c] = tiles.get(c, PackedInt64Array())
	return out


func hand_over(square: Vector3, _held: Dictionary, _unknown: Array) -> void:
	last_square = square


## (--far-static) What belt_items.gd handed over as lanes left the square (Job far_snap), all of it.
var snaps := PackedInt64Array()


func take_snapshots(s: PackedInt64Array) -> void:
	snaps.append_array(s)


func heard_work(_w: float, _ld: bool) -> void:
	pass
