extends CanvasLayer
## The debug menu's overlays (debug_menu.gd), each switched on there: a graph of the last frames'
## times with lines at 16.7 and 33.3 ms (60 and 30 fps), and counters of what is drawn and kept,
## twice a second: FPS, the renderer's draw calls, triangles and objects, nodes, chunks, entities,
## movers, items on belts and on the ground, and the 3D grass (decoratives.gd grass_stats(), what
## --grass-stats prints). Both read only what the engine and the layers count anyway.
## The spike log (--spike-log[=ms], or the debug menu's "Spike log"; off by default): every frame
## over the threshold (33 ms unless given) as one line in user://debug/spikes.log on this PC (nothing
## is sent anywhere): the frame split into scripts, deferred calls and freed nodes, the renderer's
## draw and the rest (presenting, input, physics), the 5 slowest scripts by the profiler's marks, and
## what happened in it (chunks built and filled from the disk cache, Distant Horizon palette
## refreshes, item models read, the slowest message, far merges, nodes made or freed, world.gd's
## slowest parts). It turns on the client's own timers while it runs (Probing.on, as --stutter-probe).
## The Addons bucket (the add-on host's node and every add-on's node under it) is split by add-on: a
## slow frame's line also says "addons <id> <ms>, ..." (the three slowest), each add-on's own node and
## what it runs under it in _process (its frame's work, the API calls it makes from there). Marks only
## exist while the spike log or the profiler is on.
## Each slow line also says what the renderer did (`render ...`): its draw calls (view and shadow passes) and
## the viewport's measured CPU and GPU times, and with Godot started with --gpu-profile (an engine option,
## before `--`) its stages' CPU/GPU ms (shadows, depth pre-pass, opaque, motion vectors, transparent, post,
## rest; the last frame the GPU finished, a frame or two behind). With "Render on a separate thread" (thread
## model 2) the draw runs on the render thread: the line has no draw bucket, and "wait for renderer" is the main
## thread waiting (RenderingServer.sync) for the render thread's last frame before it queues the next.
## `--spike-render=off`: neither, the line as before.
## Each slow line also says what the camera did (`cam <mode> <tiles/s> [cut]`, cam-spike F0: the player's
## view, first person, or taken by an add-on; its speed over the frame; a cut seen by view_ahead.gd), the
## pipelines compiled in the frame (`pipelines`), and the main thread's CPU ms beside its wall ms (`cpu`: a long
## frame with little CPU was the thread stood still, blocked or not scheduled, not working). The log's header
## names the client's process priority and whether the server runs on this PC. `--spike-cam=off`: none of it.

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const RenderStats := preload("res://scripts/debug/render_stats.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const PerfLog := preload("res://scripts/world/perf_log.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const Switches := preload("res://scripts/switches.gd")

const FRAMES := 300
const SCALE_MS := 50.0  # the graph's top
const COUNT_EVERY := 0.5
const SPIKE_PATH := "user://debug/spikes.log"
const SPIKE_DEFAULT_MS := 33.0
const SPIKE_MAX_BYTES := 8 * 1024 * 1024  # the log stops (one last line says so) past this
## `--spike-log-rotate=off`: the cap counts the whole file, earlier sessions' lines too (appended), as before. On
## (default): a log already over half the cap is moved to `<name>.1.log` (replacing the last one) when the log opens,
## and the cap counts only this session's bytes, so a session's join is always kept whole.
static var spike_rotate := Switches.on("--spike-log-rotate")
var _spike_base := 0  # (the file's length when this session opened it)
## `--spike-render=off`: no render stages or draw calls on a spike line, the draw bucket as before.
static var spike_render := Switches.on("--spike-render")
## `--spike-cam=off`: no camera, pipelines or CPU part on a spike line, no priority header (cam-spike F0).
static var spike_cam := Switches.on("--spike-cam")
const MARK_RESCAN := 5.0  # seconds between looks for new children of main and the game to mark
## A mark's label for one add-on's own time ("addon " + its id); the spike line sums them back into Addons.
const ADDON_MARK := "addon "
## The add-on host's node (main.gd's child) and the prefix of its add-ons' nodes (addon_host.gd start()).
const ADDON_HOST_NAME := "Addons"
const ADDON_NODE_PREFIX := "Addon_"


class _ProcMark:
	extends Node
	var label := ""
	var target: Node = null

	func _process(_delta: float) -> void:
		if target != null and is_instance_valid(target):
			target._proc_mark_hit(label)


var main = null:
	set(v):
		main = v
		if profiler and _proc_marks.is_empty():
			_setup_proc_marks()
var graph := false:
	set(v):
		graph = v
		_update()
var counters := false:
	set(v):
		counters = v
		_update()
var profiler := false:
	set(v):
		if v == profiler:
			return
		profiler = v
		if profiler:
			_seed_net()
			_setup_proc_marks()
			_sync_belt_prof(true)
		else:
			if not spike_log:
				_clear_proc_marks()
			_sync_belt_prof(false)
		_sync_measure()
		_update()
## The spike log on or off (see the top); `spike_ms` its threshold.
var spike_log := false:
	set(v):
		if v == spike_log:
			return
		spike_log = v
		if spike_log:
			_spike_open()
			_setup_proc_marks()
		else:
			_spike_close()
			if not profiler:
				_clear_proc_marks()
		_sync_measure()
		_update()
var spike_ms := SPIKE_DEFAULT_MS
var spike_path := SPIKE_PATH
## Lines written since the log was switched on (tests).
var spike_lines := 0

var _nat: RefCounted = null
var _last_usec := 0
var _plot := Control.new()
var _text := Label.new()
var _prof_panel := PanelContainer.new()
var _prof_text := Label.new()
var _count_left := 0.0
var _measured_here := false
var _prev_packets := 0
var _prev_bytes := 0
var _prev_net_msec := 0
var _pkt_rate := 0.0
var _kbps := 0.0

var _proc_marks: Array[Node] = []
var _proc_last_usec := 0
var _proc_frame: Dictionary = {}
var _proc_ema: Dictionary = {}
var _proc_total_ms := 0.0
var _proc_has_sample := false
## The scripts' own slowest frame (the marks' sum) in the last whole second, and in this one so far.
var _proc_peak_ms := 0.0
var _proc_peak_cur := 0.0
var _proc_peak_at := 0
var _marked := {}  # instance id -> true: nodes with a mark after them
var _rescan_left := MARK_RESCAN

var _spike_file: FileAccess = null
var _spike_started := 0
var _spike_prev_start := 0  # the last frame's __start__
var _spike_end := 0  # when its scripts ended (__end__)
var _spike_deferred := 0  # when its deferred calls ended
var _spike_pre := 0  # the renderer's frame_pre_draw and frame_post_draw after it
var _spike_post := 0
var _spike_scripts := {}  # its marks: label -> usec
var _spike_nodes := 0
var _spike_before := {}  # the counters at the last frame's start
var _probing_was_on := false
## --spike-log-all[=<path>] (measuring only, off by default): every frame's marks and timed parts summed
## over the run and written as a table (ms a frame, share of the scripts) to `spike_all_path`, rewritten every
## SPIKE_ALL_EVERY s and when the log stops; the spike line itself names only the top 5.
var spike_all_path := ""
var _all_frames := 0
var _all_frame_us := 0
var _all_scripts_us := 0
var _all_marks := {}  # label -> µs summed
var _all_parts := {}  # "pt.<key>" / "world.<key>" / "*.us_*" -> µs summed
var _all_counts := {}  # other counter deltas summed
var _all_written := 0
## --spike-log-all-skip=<s>: the sums start over once, this long after the log opened (the join's loading left out).
var spike_all_skip := 0.0
var _all_skipped := false
## --spike-log-all-slow=<ms> (12 when not given): the frames whose scripts took this long or longer are summed
## again on their own (the slow frames' table under the averages: what the slow frames spend their time on).
var spike_all_slow_ms := 12.0
var _slow_frames := 0
var _slow_frame_us := 0
var _slow_scripts_us := 0
var _slow_marks := {}
var _slow_parts := {}
var _slow_counts := {}
const SPIKE_ALL_EVERY := 10.0


func _probes() -> RefCounted:
	if _nat == null:
		_nat = RenderStats.new_probes_native()
	return _nat


func _ready() -> void:
	layer = 115
	_probes().ring_reset(FRAMES)
	_plot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_plot.position = Kit.pxv(12, 260)
	_plot.size = Kit.pxv(360, 120)
	_plot.draw.connect(_draw_graph)
	add_child(_plot)
	_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_text.position = Kit.pxv(12, 390)
	_text.add_theme_font_override("font", Kit.font("semibold"))
	_text.add_theme_font_size_override("font_size", Kit.px(14))
	_text.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	_text.add_theme_constant_override("outline_size", Kit.px(4))
	add_child(_text)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.06, 0.06, 0.07, 0.72)
	sb.set_border_width_all(1)
	sb.border_color = Color(0.25, 0.25, 0.28, 0.85)
	sb.content_margin_left = Kit.px(8)
	sb.content_margin_right = Kit.px(8)
	sb.content_margin_top = Kit.px(6)
	sb.content_margin_bottom = Kit.px(6)
	_prof_panel.add_theme_stylebox_override("panel", sb)
	_prof_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_prof_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_prof_panel.offset_left = -Kit.px(12)
	_prof_panel.offset_right = -Kit.px(12)
	_prof_panel.offset_top = Kit.px(12)
	_prof_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_prof_panel.visible = false
	_prof_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_prof_text.add_theme_font_override("font", Kit.font("semibold"))
	_prof_text.add_theme_font_size_override("font_size", Kit.px(13))
	_prof_text.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	_prof_text.add_theme_constant_override("outline_size", Kit.px(4))
	_prof_panel.add_child(_prof_text)
	add_child(_prof_panel)
	if profiler:
		_seed_net()
		_setup_proc_marks()
		_sync_belt_prof(true)
		_sync_measure()
	_update()


func _exit_tree() -> void:
	if spike_log:
		_spike_close()
	_clear_proc_marks(false)
	_sync_belt_prof(false)
	_disable_measure()


func _sync_measure() -> void:
	if not is_inside_tree():
		return
	if profiler or (spike_log and spike_render):
		var thread_model := int(ProjectSettings.get_setting("rendering/driver/threads/thread_model", 1))
		# Measured with the render thread too now its times are read on that thread (render_stats.gd).
		var can := thread_model != 2 or not RenderStats.old
		if not _measured_here and can and get_viewport() != null:
			RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
			_measured_here = true
	else:
		_disable_measure()


func _disable_measure() -> void:
	if not _measured_here:
		return
	_measured_here = false
	if not is_inside_tree() or get_viewport() == null:
		return
	var tree := get_tree()
	var bench_active := tree != null and tree.root != null and tree.root.find_child("Benchmark", true, false) != null
	if not bench_active:
		RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), false)


func _bridge_node() -> Node:
	if is_inside_tree():
		var tree := get_tree()
		if tree != null and tree.root != null:
			return tree.root.get_node_or_null(^"Bridge")
	var loop := Engine.get_main_loop() as SceneTree
	if loop != null and loop.root != null:
		return loop.root.get_node_or_null(^"Bridge")
	return null


func _seed_net() -> void:
	var br := _bridge_node()
	if br != null:
		var stats: Dictionary = br.get("stats") if br.get("stats") != null else {}
		_prev_packets = int(stats.get("packets", 0))
		_prev_bytes = int(stats.get("bytes", 0))
	else:
		_prev_packets = 0
		_prev_bytes = 0
	_prev_net_msec = Time.get_ticks_msec()


func _sample_net() -> void:
	var now_ms := Time.get_ticks_msec()
	var dt_ms := now_ms - _prev_net_msec
	var pkts := 0
	var bytes := 0
	var br := _bridge_node()
	if br != null:
		var stats: Dictionary = br.get("stats") if br.get("stats") != null else {}
		pkts = int(stats.get("packets", 0))
		bytes = int(stats.get("bytes", 0))
	if dt_ms > 0:
		var secs := dt_ms / 1000.0
		_pkt_rate = maxf(0.0, float(pkts - _prev_packets)) / secs
		_kbps = maxf(0.0, float(bytes - _prev_bytes)) / (1024.0 * secs)
	_prev_packets = pkts
	_prev_bytes = bytes
	_prev_net_msec = now_ms


func _sync_belt_prof(on: bool) -> void:
	if main != null and is_instance_valid(main):
		var bi: Variant = main.get("belt_items")
		if bi is Object and is_instance_valid(bi as Object) and (bi as Object).has_method("set_prof_detail"):
			(bi as Object).call("set_prof_detail", on)


func _create_mark(label: String, prio: int = 0) -> _ProcMark:
	var m := _ProcMark.new()
	m.name = "ProcMark_" + label.replace(" ", "_").replace("(", "").replace(")", "").replace("/", "_").replace(":", "_").replace(".", "_")
	m.label = label
	m.target = self
	m.process_priority = prio
	return m


func _setup_proc_marks() -> void:
	if not profiler and not spike_log:
		return
	if not _proc_marks.is_empty():
		return
	if main == null or not is_instance_valid(main) or main.world == null or not is_instance_valid(main.world):
		return

	# 1. self (prio -2000, "__start__")
	var m_start := _create_mark("__start__", -2000)
	add_child(m_start)
	_proc_marks.append(m_start)

	# 2. Bridge in tree.root ("Autoloads" before Bridge and "Bridge" after Bridge at Bridge.process_priority)
	var tree: SceneTree = get_tree() if is_inside_tree() else (Engine.get_main_loop() as SceneTree)
	var root: Node = tree.root if tree != null else null
	if root != null:
		var bridge_node: Node = root.get_node_or_null(^"Bridge")
		if bridge_node != null and bridge_node.get_parent() != null:
			var b_parent: Node = bridge_node.get_parent()
			var b_idx: int = bridge_node.get_index()
			var b_prio: int = int(bridge_node.process_priority)
			var m_auto := _create_mark("Autoloads", b_prio)
			b_parent.add_child(m_auto)
			b_parent.move_child(m_auto, b_idx)
			_proc_marks.append(m_auto)

			var m_bridge := _create_mark("Bridge", b_prio)
			b_parent.add_child(m_bridge)
			b_parent.move_child(m_bridge, bridge_node.get_index() + 1)
			_proc_marks.append(m_bridge)

	# 3. "Main" before main.get_child(0)
	if main.get_child_count() > 0:
		var m_main := _create_mark("Main", 0)
		main.add_child(m_main)
		main.move_child(m_main, 0)
		_proc_marks.append(m_main)

	# 4. each child of main and game = main.world.get_parent()
	var game: Node = main.world.get_parent() if main.world != null else null
	var parents: Array[Node] = []
	if main != null and is_instance_valid(main):
		parents.append(main)
	if game != null and is_instance_valid(game) and game != main:
		parents.append(game)
	for parent: Node in parents:
		var p: Node = parent
		var children: Array[Node] = p.get_children()
		for child: Node in children:
			if child is _ProcMark or str(child.name).begins_with("StutterMark") or str(child.name).begins_with("ProcMark_"):
				continue
			_marked[child.get_instance_id()] = true
			# The mark after the world counts its children after Animator (FarChunks, BehindCull,
			# the chunks' nodes...): its own bucket, so "World" is world.gd's _process alone (the
			# owner's spike log had World 27 ms with its timed parts 5).
			var label := "World children" if child == main.world else str(child.name)
			var mark := _create_mark(label, 0)
			p.add_child(mark)
			p.move_child(mark, child.get_index() + 1)
			_proc_marks.append(mark)

	# 4b. each add-on's node under the add-on host: its own bucket ("addon <id>")
	_mark_addons()
	# 4c. (--spike-log-all) the children of the busiest nodes too, a few levels down ("Hud>root>ui>Minimap")
	if spike_all_path != "":
		for parent: Node in parents:
			for child: Node in parent.get_children():
				if SPIKE_ALL_INSIDE.has(str(child.name)):
					_mark_inside(child, str(child.name) + ">", int(SPIKE_ALL_INSIDE[str(child.name)]))

	# 5. "World" before and "Animator" after Animator in main.world
	if main.world != null and is_instance_valid(main.world):
		var w: Node = main.world
		for child: Node in w.get_children():
			if child.name == "Animator":
				var m_world := _create_mark("World", 0)
				w.add_child(m_world)
				w.move_child(m_world, child.get_index())
				_proc_marks.append(m_world)

				var m_anim := _create_mark("Animator", 0)
				w.add_child(m_anim)
				w.move_child(m_anim, child.get_index() + 1)
				_proc_marks.append(m_anim)

	# 6. priority brackets on self
	var brackets: Array = [
		[1, "rest (p0)"],
		[3, "FX (p2)"],
		[999, "Shadows/Veh (p10)"],
		[1001, "Late (p1000)"],
		[(1 << 20) + 1, "World post"],
		[(1 << 20) + 2, "__end__"],
	]
	for b: Array in brackets:
		var prio: int = int(b[0])
		var label: String = str(b[1])
		var mb := _create_mark(label, prio)
		add_child(mb)
		_proc_marks.append(mb)

	_sync_belt_prof(true)


## `detach`: the marks taken out of their parents now (the profiler switched off), not only freed at the
## frame's end. Leaving the tree (quit) they are only freed: their parents are busy removing their own
## children then (remove_child() errors), and a deferred remove_child ran after the parents had dropped
## them ("p_child->data.parent != this").
func _clear_proc_marks(detach := true) -> void:
	for m: Node in _proc_marks:
		if m != null and is_instance_valid(m):
			var parent := m.get_parent()
			if detach and parent != null and not parent.is_queued_for_deletion() and parent.is_inside_tree():
				parent.remove_child(m)
			m.queue_free()
	_proc_marks.clear()
	_marked.clear()
	_proc_has_sample = false
	_proc_total_ms = 0.0
	_proc_ema.clear()
	_proc_frame.clear()
	_proc_last_usec = 0


func _proc_mark_hit(label: String) -> void:
	var now: int = Time.get_ticks_usec()
	if label == "__start__":
		if spike_log:
			_spike_frame_start(now)
		_proc_last_usec = now
		_proc_frame.clear()
		return

	if _proc_last_usec <= 0:
		_proc_last_usec = now
		return

	var elapsed_usec: int = maxi(0, now - _proc_last_usec)
	_proc_last_usec = now

	if label != "__end__":
		_proc_frame[label] = int(_proc_frame.get(label, 0)) + elapsed_usec
	else:
		var res: Dictionary = _probes().proc_end_frame(_proc_frame, _proc_ema, _proc_total_ms,
			_proc_has_sample, _proc_peak_ms, _proc_peak_cur, _proc_peak_at, now)
		var total_ms := float(res.get("total_ms", 0.0))
		_proc_total_ms = total_ms
		_proc_has_sample = bool(res.get("has_sample", true))
		_proc_peak_ms = float(res.get("peak_ms", 0.0))
		_proc_peak_cur = float(res.get("peak_cur", 0.0))
		_proc_peak_at = int(res.get("peak_at", 0))
		if spike_log:
			_spike_end = now
			_spike_scripts = _proc_frame.duplicate()
			(func() -> void: _spike_deferred = Time.get_ticks_usec()).call_deferred()


## --spike-log-all: nodes whose children get marks of their own, and how many levels down.
const SPIKE_ALL_INSIDE := {"Hud": 4, "Fx": 2, "Movers": 2, "Input": 2, "Avatar": 2}


## Marks after each process-priority-0 child of `node` (its subtree's time, less marks inside it), and one before the
## first labelled "<prefix>(own)" (the node's own _process); `depth` levels down.
func _mark_inside(node: Node, prefix: String, depth: int) -> void:
	if depth <= 0 or node.get_child_count() == 0 or node is _ProcMark:
		return
	var kids: Array[Node] = []
	for c: Node in node.get_children():
		if not (c is _ProcMark):
			kids.append(c)
	if kids.is_empty() or kids.size() > 200:
		return
	var own := _create_mark(prefix + "(own)", 0)
	node.add_child(own)
	node.move_child(own, kids[0].get_index())
	_proc_marks.append(own)
	for c: Node in kids:
		_mark_inside(c, prefix + str(c.name) + ">", depth - 1)
		var m := _create_mark(prefix + str(c.name), 0)
		node.add_child(m)
		node.move_child(m, c.get_index() + 1)
		_proc_marks.append(m)


## Marks for children of main and the game added since the marks were set up (added later in the
## join: rockets, add-ons' nodes), so the spike log names them too.
func _mark_new_children() -> void:
	if _proc_marks.is_empty() or main == null or not is_instance_valid(main) or main.world == null:
		return
	var game: Node = main.world.get_parent()
	for p: Node in [main, game]:
		if p == null or not is_instance_valid(p):
			continue
		for child: Node in p.get_children():
			if child is _ProcMark or _marked.has(child.get_instance_id()) or str(child.name).begins_with("StutterMark"):
				continue
			_marked[child.get_instance_id()] = true
			var mark := _create_mark(str(child.name), 0)
			p.add_child(mark)
			p.move_child(mark, child.get_index() + 1)
			_proc_marks.append(mark)
	_mark_addons()


## Marks round every add-on's node under the add-on host (main's "Addons"): one before it ("Addons": the
## host's own _process and its other children up to there) and one after it ("addon <id>": the add-on's
## node and its children). Add-ons started later are marked by the next rescan.
func _mark_addons() -> void:
	if main == null or not is_instance_valid(main):
		return
	var host: Node = main.get_node_or_null(NodePath(ADDON_HOST_NAME))
	if host == null:
		return
	for child: Node in host.get_children():
		if child is _ProcMark or _marked.has(child.get_instance_id()) or not str(child.name).begins_with(ADDON_NODE_PREFIX):
			continue
		if child.process_priority != 0 or child.process_mode == Node.PROCESS_MODE_DISABLED:
			continue  # runs out of the host's turn: left in whatever bucket it lands in
		_marked[child.get_instance_id()] = true
		var before := _create_mark(ADDON_HOST_NAME, 0)
		host.add_child(before)
		host.move_child(before, child.get_index())
		_proc_marks.append(before)
		var after := _create_mark(ADDON_MARK + addon_id_of(str(child.name)), 0)
		host.add_child(after)
		host.move_child(after, child.get_index() + 1)
		_proc_marks.append(after)


## An add-on's id from its node's name (addon_host.gd: "Addon_" + id with "-" as "_"): "terrain_elevation"
## back to "terrain-elevation" (ids are lower-case words joined by "-").
static func addon_id_of(node_name: String) -> String:
	return RenderStats.probes_native().addon_id_of(node_name)


# --- The spike log ------------------------------------------------------------------------------

## The threshold from --spike-log=<ms> (33 ms for --spike-log alone), or -1 when it isn't given.
static func spike_arg_ms(args: PackedStringArray = Switches.args()) -> float:
	return RenderStats.probes_native().spike_arg_ms(args, SPIKE_DEFAULT_MS)


## Custom path from --spike-log-path=<path>, or SPIKE_PATH when omitted/empty.
static func spike_arg_path(args: PackedStringArray = Switches.args()) -> String:
	return RenderStats.probes_native().spike_arg_path(args, SPIKE_PATH)


func _spike_open() -> void:
	var path := spike_path if spike_path != "" else SPIKE_PATH
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path).get_base_dir())
	if spike_rotate:
		spike_rotate_file(path, SPIKE_MAX_BYTES / 2)
	if FileAccess.file_exists(path):
		_spike_file = FileAccess.open(path, FileAccess.READ_WRITE)
		if _spike_file != null:
			_spike_file.seek_end()
	else:
		_spike_file = FileAccess.open(path, FileAccess.WRITE)
	_spike_base = _spike_file.get_length() if _spike_file != null and spike_rotate else 0
	_probing_was_on = Probing.on
	Probing.on = true
	Probing.per_message = spike_all_path != ""
	_spike_started = Time.get_ticks_usec()
	_spike_prev_start = 0
	_spike_before = _spike_counters()
	_spike_nodes = int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	if not RenderingServer.frame_pre_draw.is_connected(_on_pre_draw):
		RenderingServer.frame_pre_draw.connect(_on_pre_draw)
		RenderingServer.frame_post_draw.connect(_on_post_draw)
	spike_lines = 0
	_spike_write("# spike log on: frames over %.0f ms (Zenith %s, Godot %s, thread model %d)" % [spike_ms,
		str(ProjectSettings.get_setting("application/config/version", "")), Engine.get_version_info().get("string", ""),
		int(ProjectSettings.get_setting("rendering/driver/threads/thread_model", 1))])
	if spike_render:
		_spike_write(spike_header(RenderStats.threaded(), RenderingServer.get_rendering_device() != null))
	_spike_cam_prev = Vector3.INF
	_spike_cpu_prev = Probing.thread_cpu_usec()
	_spike_pipes_prev = _pipelines_now()
	_spike_cuts_prev = ViewAhead.cuts
	_spike_priority = ""
	if spike_cam:
		_spike_priority_line()


## The spike log's second line: what the render part and the buckets mean on this thread model.
static func spike_header(threaded: bool, has_rd: bool) -> String:
	return RenderStats.probes_native().spike_header(threaded, has_rd)


## (--spike-log-rotate) Moves a log over `keep` bytes to `<path without .log>.1.log`, replacing an older one; true if
## moved.
static func spike_rotate_file(path: String, keep: int) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var n := f.get_length()
	f.close()
	if n <= keep:
		return false
	var abs_path := ProjectSettings.globalize_path(path)
	var old_path := abs_path.get_basename() + ".1." + abs_path.get_extension()
	if FileAccess.file_exists(old_path):
		DirAccess.remove_absolute(old_path)
	return DirAccess.rename_absolute(abs_path, old_path) == OK


func _spike_close() -> void:
	if spike_all_path != "":
		_all_write()
	if RenderingServer.frame_pre_draw.is_connected(_on_pre_draw):
		RenderingServer.frame_pre_draw.disconnect(_on_pre_draw)
		RenderingServer.frame_post_draw.disconnect(_on_post_draw)
	if _spike_file != null:
		_spike_write("# spike log off (%d frames)" % spike_lines)
		_spike_file.close()
		_spike_file = null
	Probing.on = _probing_was_on
	Probing.per_message = false


func _on_pre_draw() -> void:
	_spike_pre = Time.get_ticks_usec()


func _on_post_draw() -> void:
	_spike_post = Time.get_ticks_usec()


func _spike_write(line: String) -> void:
	if _spike_file == null:
		return
	if _spike_file.get_length() - _spike_base > SPIKE_MAX_BYTES:
		_spike_file.store_line("# spike log full (%d MB): stopped" % (SPIKE_MAX_BYTES >> 20))
		_spike_file.close()
		_spike_file = null
		return
	_spike_file.store_line(line)
	_spike_file.flush()


## The cumulative counters a frame's share is taken from.
func _spike_counters() -> Dictionary:
	var out := {"chunk": ChunkView.counters.duplicate(), "probe": Probing.counts.duplicate(), "pt": Probing.prof.duplicate()}
	if main != null and is_instance_valid(main) and main.world != null:
		out["world"] = (main.world.prof as Dictionary).duplicate()
	return out


## The last frame (from its __start__ to this one) written out when it was over the threshold.
func _spike_frame_start(now: int) -> void:
	var prev := _spike_prev_start
	_spike_prev_start = now
	var nodes := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	var after := _spike_counters()
	var threaded := spike_render and RenderStats.threaded()
	var rs := {}
	var steps: Array = []
	if threaded:  # asked every frame: the render thread answers a frame later
		rs = RenderStats.read(get_viewport().get_viewport_rid() if get_viewport() != null else RID())
		steps = RenderStats.steps()
	var cam_part := _spike_cam_part(now - prev) if spike_cam and prev > 0 else ""
	if spike_all_path != "" and prev > 0 and _spike_end > prev:
		_all_add(now - prev, _spike_end - prev, _spike_scripts, _spike_deltas(_spike_before, after))
	if prev > 0 and _spike_end > prev and float(now - prev) >= spike_ms * 1000.0:
		spike_lines += 1
		var render := ""
		if spike_render:
			if not threaded:
				rs = RenderStats.read(get_viewport().get_viewport_rid() if get_viewport() != null else RID())
				steps = RenderStats.steps()
			render = spike_render_part(rs, RenderStats.stages(steps[0], steps[1]) if steps.size() >= 2 else [])
		_spike_write(spike_line(now - prev, _spike_end - prev,
			spike_split(_spike_end, _spike_deferred, _spike_pre, _spike_post, now, threaded), _spike_scripts,
			_spike_deltas(_spike_before, after), nodes - _spike_nodes, (now - _spike_started) / 1000000.0, threaded, render, cam_part))
	_spike_before = after
	_spike_nodes = nodes
	Probing.slowest_message = ["", 0]


## --spike-log-all's path (empty when not given; `--spike-log-all` alone: user://debug/spikes-all.txt).
static func spike_all_arg(args: PackedStringArray = Switches.args()) -> String:
	for a: String in args:
		if a == "--spike-log-all":
			return "user://debug/spikes-all.txt"
		if a.begins_with("--spike-log-all="):
			var p := a.substr(16).strip_edges()
			return p if p != "" else "user://debug/spikes-all.txt"
	return ""


## --spike-log-all-skip=<s> (0 when not given).
static func spike_all_skip_arg(args: PackedStringArray = Switches.args()) -> float:
	for a: String in args:
		if a.begins_with("--spike-log-all-skip="):
			return maxf(0.0, float(a.get_slice("=", 1)))
	return 0.0


## --spike-log-all-slow=<ms> (12 when not given).
static func spike_all_slow_arg(args: PackedStringArray = Switches.args()) -> float:
	for a: String in args:
		if a.begins_with("--spike-log-all-slow="):
			return maxf(0.1, float(a.get_slice("=", 1)))
	return 12.0


## One frame into --spike-log-all's sums (`frame_us` start to start, `scripts_us` start to the scripts' end).
func _all_add(frame_us: int, scripts_us: int, scripts: Dictionary, deltas: Dictionary) -> void:
	if not _all_skipped and spike_all_skip > 0.0 and Time.get_ticks_usec() - _spike_started >= int(spike_all_skip * 1000000.0):
		_all_skipped = true
		spike_all_reset()
	_all_frames += 1
	_all_frame_us += frame_us
	_all_scripts_us += scripts_us
	var slow := scripts_us >= int(spike_all_slow_ms * 1000.0)
	if slow:
		_slow_frames += 1
		_slow_frame_us += frame_us
		_slow_scripts_us += scripts_us
	for k in scripts:
		_all_marks[k] = int(_all_marks.get(k, 0)) + int(scripts[k])
		if slow:
			_slow_marks[k] = int(_slow_marks.get(k, 0)) + int(scripts[k])
	for k: String in deltas:
		var v := int(deltas[k])
		var part := k.begins_with("pt.") or k.begins_with("world.") or k.get_slice(".", 1).begins_with("us_")
		if part:
			_all_parts[k] = int(_all_parts.get(k, 0)) + v
		else:
			_all_counts[k] = int(_all_counts.get(k, 0)) + v
		if slow:
			if part:
				_slow_parts[k] = int(_slow_parts.get(k, 0)) + v
			else:
				_slow_counts[k] = int(_slow_counts.get(k, 0)) + v
	var now := Time.get_ticks_usec()
	if now - _all_written >= int(SPIKE_ALL_EVERY * 1000000.0):
		_all_written = now
		_all_write()


## Forgets the sums (a measuring tool's settle time over: `/spike-all-reset` in the belt truth commands or a test).
func spike_all_reset() -> void:
	_all_frames = 0
	_all_frame_us = 0
	_all_scripts_us = 0
	_all_marks.clear()
	_all_parts.clear()
	_all_counts.clear()
	_slow_frames = 0
	_slow_frame_us = 0
	_slow_scripts_us = 0
	_slow_marks.clear()
	_slow_parts.clear()
	_slow_counts.clear()


func _all_write() -> void:
	if spike_all_path == "":
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(spike_all_path).get_base_dir())
	var f := FileAccess.open(spike_all_path, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(spike_all_text(_all_frames, _all_frame_us, _all_scripts_us, _all_marks, _all_parts, _all_counts))
	f.store_string("\n# slow frames: scripts %.1f ms or more: %d of %d frames (%.2f%%); ms per slow frame below\n" % [
		spike_all_slow_ms, _slow_frames, _all_frames, 100.0 * _slow_frames / maxf(1.0, _all_frames)])
	var slow := spike_all_text(_slow_frames, _slow_frame_us, _slow_scripts_us, _slow_marks, _slow_parts, _slow_counts)
	f.store_string(slow.replace("\nmark\t", "\nslow-mark\t").replace("\npart\t", "\nslow-part\t"))
	f.close()


## The summary's text (static for the tests): per mark and per part ms a frame and share of the scripts' time,
## slowest first; counts a second. Parts are timed inside marks (a part's time is also in its mark's).
static func spike_all_text(frames: int, frame_us: int, scripts_us: int, marks: Dictionary, parts: Dictionary,
		counts: Dictionary) -> String:
	var n := maxi(1, frames)
	var secs := maxf(0.001, frame_us / 1000000.0)
	var out := "# spike-log-all: %d frames, %.1f s, frame %.3f ms, scripts %.3f ms a frame\n" % [frames, secs,
		frame_us / 1000.0 / n, scripts_us / 1000.0 / n]
	var lines: Array = []
	for k in marks:
		lines.append([str(k), int(marks[k])])
	lines.sort_custom(func(x: Array, y: Array) -> bool: return int(x[1]) > int(y[1]))
	out += "# marks (system buckets): ms/frame, share of scripts\n"
	var sum := 0
	for l: Array in lines:
		sum += int(l[1])
		out += "mark\t%s\t%.3f\t%.1f%%\n" % [l[0], int(l[1]) / 1000.0 / n, 100.0 * int(l[1]) / maxf(1.0, scripts_us)]
	out += "mark\t(sum)\t%.3f\t%.1f%%\n" % [sum / 1000.0 / n, 100.0 * sum / maxf(1.0, scripts_us)]
	var pl: Array = []
	for k in parts:
		pl.append([str(k), int(parts[k])])
	pl.sort_custom(func(x: Array, y: Array) -> bool: return int(x[1]) > int(y[1]))
	out += "# parts (timed inside the marks): ms/frame, share of scripts\n"
	for l: Array in pl:
		out += "part\t%s\t%.3f\t%.1f%%\n" % [l[0], int(l[1]) / 1000.0 / n, 100.0 * int(l[1]) / maxf(1.0, scripts_us)]
	var cl: Array = []
	for k in counts:
		cl.append([str(k), int(counts[k])])
	cl.sort_custom(func(x: Array, y: Array) -> bool: return int(x[1]) > int(y[1]))
	out += "# counts: per second\n"
	for l: Array in cl:
		out += "count\t%s\t%.1f\n" % [l[0], int(l[1]) / secs]
	return out


## [deferred calls and frees, draw, the rest] in µs after the scripts ended (`end`); draw -1 when the
## renderer didn't draw (headless: the frees are then in the rest). `threaded` (the render thread on, the
## spike log's render part on): [deferred calls and frees, wait for renderer, the rest]: the draw runs on the
## render thread (frame_post_draw comes a frame later), and from the deferred calls' end to frame_pre_draw
## the main thread waits for the render thread's last frame (RenderingServer.sync); the wait is -1 when
## nothing was drawn (headless).
static func spike_split(end: int, deferred: int, pre: int, post: int, now: int, threaded := false) -> Array:
	return RenderStats.probes_native().spike_split(end, deferred, pre, post, now, threaded)


const ViewAhead := preload("res://scripts/world/view_ahead.gd")
var _spike_cam_prev := Vector3.INF
var _spike_cpu_prev := -1
var _spike_pipes_prev := 0
var _spike_cuts_prev := 0
var _spike_priority := ""


static func _pipelines_now() -> int:
	var n := 0
	for m in [Performance.PIPELINE_COMPILATIONS_CANVAS, Performance.PIPELINE_COMPILATIONS_MESH, Performance.PIPELINE_COMPILATIONS_SURFACE,
			Performance.PIPELINE_COMPILATIONS_DRAW, Performance.PIPELINE_COMPILATIONS_SPECIALIZATION]:
		n += int(Performance.get_monitor(m))
	return n


## The header line naming the process priority (main.gd's last answer from Windows) and where the server runs;
## written again when the priority changes.
func _spike_priority_line() -> void:
	var pc := ""
	if main != null and is_instance_valid(main) and main.get("priority_class") != null:
		pc = str(main.get("priority_class"))
	if pc == _spike_priority and _spike_priority != "":
		return
	_spike_priority = pc if pc != "" else "?"
	var bridge := _bridge_node()
	var local := bridge != null and bridge.has_method("server_on_this_pc") and bool(bridge.call("server_on_this_pc"))
	_spike_write("# client priority %s; server %s" % [pc if pc != "" else "not asked (normal)",
		"on this PC" if local else "elsewhere or not joined"])


## The last frame's camera part (`frame_us` its length): every frame, so the speed and counts are the frame's.
func _spike_cam_part(frame_us: int) -> String:
	var cam := get_viewport().get_camera_3d() if get_viewport() != null else null
	var pos := cam.global_position if cam != null else Vector3.INF
	var speed := -1.0
	if pos != Vector3.INF and _spike_cam_prev != Vector3.INF and frame_us > 0:
		speed = pos.distance_to(_spike_cam_prev) / (frame_us / 1000000.0)
	_spike_cam_prev = pos
	var mode := "none"
	var rig = main.get("rig") if main != null and is_instance_valid(main) else null
	if rig != null and is_instance_valid(rig):
		mode = "taken" if rig.taken() else ("first" if bool(rig.get("first_person")) else "view")
	var cuts := ViewAhead.cuts - _spike_cuts_prev
	_spike_cuts_prev = ViewAhead.cuts
	var pipes := _pipelines_now()
	var pipes_d := pipes - _spike_pipes_prev
	_spike_pipes_prev = pipes
	var cpu := Probing.thread_cpu_usec()
	var cpu_ms := (cpu - _spike_cpu_prev) / 1000.0 if cpu >= 0 and _spike_cpu_prev >= 0 else -1.0
	_spike_cpu_prev = cpu
	if Engine.get_process_frames() % 60 == 0:
		_spike_priority_line()
	return spike_cam_text(mode, speed, cuts > 0, pipes_d, cpu_ms, frame_us / 1000.0)


## A spike line's camera part (static for the tests): `speed` tiles a second (-1 unknown), `cpu_ms` the main
## thread's CPU time over the frame (-1 without the native library; Windows counts it in scheduler ticks, about
## 15.6 ms, so a single frame's is coarse: 0 of a 113 ms frame is the thread stood still, 16 of 20 is working).
static func spike_cam_text(mode: String, speed: float, cut: bool, pipelines: int, cpu_ms: float, wall_ms: float) -> String:
	return RenderStats.probes_native().spike_cam_text(mode, speed, cut, pipelines, cpu_ms, wall_ms)


## A spike line's render part: `rs` RenderStats.read()'s numbers, `stages` RenderStats.stages() (empty
## without --gpu-profile).
static func spike_render_part(rs: Dictionary, stages: Array) -> String:
	return RenderStats.probes_native().spike_render_part(rs, stages)


func _spike_deltas(a: Dictionary, b: Dictionary) -> Dictionary:
	return _probes().spike_deltas(a, b)


## One spike's line (static for the tests): times in µs, `scripts` label -> µs, `deltas` the
## counters' changes ("chunk.*", "probe.*" counts; "pt.*", "world.*" µs).
## `threaded`: split's middle is the wait for the renderer (spike_split); `render` the render part, after the
## counts ("" for none).
static func spike_line(frame_us: int, scripts_us: int, split: Array, scripts: Dictionary, deltas: Dictionary,
		nodes: int, at_s: float, threaded := false, render := "", cam := "") -> String:
	return RenderStats.probes_native().spike_line(frame_us, scripts_us, split, scripts, deltas,
		nodes, at_s, threaded, render, cam, Probing.slowest_message)


func _top_scripts_line() -> String:
	return _probes().top_scripts_line(_proc_ema)


func _update() -> void:
	if not is_inside_tree():
		return
	_plot.visible = graph
	_text.visible = counters
	_prof_panel.visible = profiler
	if profiler:
		_prof_text.text = profiler_text()
	var active := graph or counters or profiler or spike_log
	if not active:
		_last_usec = 0
	set_process(active)


func _process(delta: float) -> void:
	if (profiler or spike_log) and _proc_marks.is_empty():
		_setup_proc_marks()
	_rescan_left -= delta
	if _rescan_left <= 0.0:
		_rescan_left = MARK_RESCAN
		_mark_new_children()
	var now := Time.get_ticks_usec()
	if _last_usec > 0:
		_probes().ring_push((now - _last_usec) / 1000.0)
	_last_usec = now
	if graph:
		_plot.queue_redraw()
	_count_left -= delta
	if (counters or profiler) and _count_left <= 0.0:
		_count_left = COUNT_EVERY
		_sample_net()
		if counters:
			_text.text = counter_text()
		if profiler:
			_prof_text.text = profiler_text()


func _draw_graph() -> void:
	var size := _plot.size
	_plot.draw_rect(Rect2(Vector2.ZERO, size), Color(0, 0, 0, 0.55))
	for line in [[16.7, Color(0.49, 0.77, 0.42, 0.8)], [33.3, Color(0.95, 0.6, 0.18, 0.8)]]:
		var y := size.y * (1.0 - float(line[0]) / SCALE_MS)
		_plot.draw_line(Vector2(0, y), Vector2(size.x, y), line[1], 1.0)
	var plot: Dictionary = _probes().ring_plot_data(size.x, size.y, SCALE_MS)
	var points: PackedVector2Array = plot.get("points", PackedVector2Array())
	if points.size() > 1:
		_plot.draw_polyline(points, Color(1.0, 0.9, 0.75), 1.5)
	if not bool(plot.get("has_data", false)):
		return
	var font := Kit.font("semibold")
	var text := str(plot.get("text", ""))
	_plot.draw_string(font, Vector2(Kit.px(6), Kit.px(16)), text, HORIZONTAL_ALIGNMENT_LEFT, -1, Kit.px(13), Color(1, 1, 1))


## The counters as lines of text (also for the UI test).
func counter_text() -> String:
	# The renderer's numbers without waiting for its thread (render_stats.gd): a frame or two old with it.
	var rs := RenderStats.read()
	var lines := [
		"%d fps | %.1f ms" % [Engine.get_frames_per_second(), 1000.0 / maxf(Engine.get_frames_per_second(), 1.0)],
		"draw calls %d | triangles %s | objects %d" % [int(rs.get("draws", 0)), _big(int(rs.get("prims", 0))), int(rs.get("objects", 0))],
		"nodes %d | video memory %.0f MB" % [int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)), float(rs.get("vmem", 0)) / 1048576.0],
	]
	if main != null and main.world != null:
		lines.append("chunks %d loaded of %d | entities %d | view %d chunks, entities %d tiles" % [main.world.loaded_chunk_count(), main.world.chunks.size(),
			main.world.entity_count(), main.world.view_radius, main.world.focus_radius])
		lines.append("movers %d | belt items %d | on the ground %d" % [main.movers.count(), main.belt_items.count(), main.ground_items.count()])
		if main.decoratives != null:
			var g: Dictionary = main.decoratives.grass_stats()
			lines.append("3D grass: %d chunks, %s triangles (%s in view)" % [g["chunks"], _big(g["triangles"]), _big(g["view_triangles"])])
		var br := _bridge_node()
		var server_tick := int(br.get("server_tick")) if br != null else 0
		var waiting_count := int(br.call("waiting_count")) if (br != null and br.has_method("waiting_count")) else 0
		lines.append("server tick %d | messages waiting %d" % [server_tick, waiting_count])
	return "\n".join(PackedStringArray(lines))


## Detailed live profiler text for the top-right profiler overlay.
func profiler_text() -> String:
	var fps := Engine.get_frames_per_second()
	var frame_ms := 1000.0 / maxf(float(fps), 1.0)
	var vp: Viewport = get_viewport() if is_inside_tree() else null
	var vp_rid := vp.get_viewport_rid() if vp != null else RID()
	var thread_model := int(ProjectSettings.get_setting("rendering/driver/threads/thread_model", 1))
	var unmeasured := "render thread" if thread_model == 2 and RenderStats.old else "off"
	var gpu_str := unmeasured
	var rcpu_str := unmeasured
	var rs := RenderStats.read(vp_rid) if vp_rid.is_valid() else {}
	if _measured_here and vp_rid.is_valid():
		gpu_str = "%.2f ms" % float(rs.get("gpu_ms", 0.0))
		rcpu_str = "%.2f ms" % float(rs.get("cpu_ms", 0.0))
	# Godot's "process" time: the main thread's whole frame (scripts, deferred calls, the draw), its
	# slowest in the last second; the scripts' own peak is from the marks (_note_peak).
	var loop_peak_ms: float = Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
	var scripts_str: String = ("Scripts %.1f ms (peak %.1f) | Main thread peak %.1f" % [_proc_total_ms,
		maxf(_proc_peak_ms, _proc_peak_cur), loop_peak_ms]) if _proc_has_sample else ("Scripts - | Main thread peak %.2f ms" % loop_peak_ms)
	var lines := PackedStringArray([
		"FPS %d (%.1f ms) | GPU %s | Render CPU %s | %s" % [fps, frame_ms, gpu_str, rcpu_str, scripts_str],
	])
	var top_line: String = _top_scripts_line()
	if top_line != "":
		lines.append(top_line)
	if main != null and is_instance_valid(main):
		var bi: Variant = main.get("belt_items")
		if bi is Object and is_instance_valid(bi as Object) and (bi as Object).has_method("prof_breakdown"):
			var b: String = str((bi as Object).call("prof_breakdown"))
			if b != "":
				lines.append("BeltItems (ms): " + b)
	if vp_rid.is_valid():
		var view_draws := int(rs.get("view_draws", 0))
		var view_prims := int(rs.get("view_prims", 0))
		var shad_draws := int(rs.get("shadow_draws", 0))
		var shad_prims := int(rs.get("shadow_prims", 0))
		lines.append("View %d draws, %s tris | Shadow %d draws, %s tris" % [
			view_draws, _big(view_prims), shad_draws, _big(shad_prims)])
	var br := _bridge_node()
	var loss_dict: Dictionary = br.get("loss") if (br != null and br.get("loss") != null) else {}
	var lost := int(loss_dict.get("lost", 0))
	var dgrams := int(loss_dict.get("datagrams", 0))
	var loss_pct := (100.0 * float(lost) / float(dgrams + lost)) if (dgrams + lost) > 0 else 0.0
	var update_rate := int(br.get("update_rate")) if br != null else 60
	var waiting_count := int(br.call("waiting_count")) if (br != null and br.has_method("waiting_count")) else 0
	lines.append("Net %.0f pkt/s, %.1f KB/s | loss %d (%.1f%%) | rate %d | queue %d | holds %d" % [
		_pkt_rate, _kbps, lost, loss_pct, update_rate, waiting_count, PerfLog.active().size()])
	if main != null and is_instance_valid(main):
		var ss: Variant = main.get("sun_shadows")
		var sun: Variant = main.get("_sun")
		if ss != null and is_instance_valid(ss):
			var split_str := "?"
			var sun_off := ""
			if sun != null and is_instance_valid(sun):
				var smode := _prop_int(sun, "directional_shadow_mode", -1)
				if smode == DirectionalLight3D.SHADOW_ORTHOGONAL:
					split_str = "1-map"
				elif smode == DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS:
					split_str = "2-split"
				elif smode == DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS:
					split_str = "4-split"
				if not _prop_bool(sun, "shadow_enabled", true):
					sun_off = " (off)"
			lines.append("Shadows %s%s | atlas %d | %.1f tex/t" % [
				split_str, sun_off, _prop_int(ss, "atlas"), _prop_float(ss, "texels")])
		var av: Variant = main.get("avatar")
		var rig: Variant = main.get("rig")
		var cam: Camera3D = vp.get_camera_3d() if vp != null else null
		var ref_pos := Vector3.ZERO
		var pos_parts := PackedStringArray()
		if av != null and is_instance_valid(av) and av.has_method("ground_position"):
			var gp: Vector2 = av.ground_position()
			ref_pos = Vector3(gp.x, 0.0, gp.y)
			pos_parts.append("Pos (%.1f, %.1f) ch(%d, %d)" % [gp.x, gp.y, floori(gp.x / 32.0), floori(gp.y / 32.0)])
		if rig != null and is_instance_valid(rig):
			if rig.has_method("focus_point"):
				var fp: Vector2 = rig.focus_point()
				ref_pos = Vector3(fp.x, 0.0, fp.y)
			pos_parts.append("Cam %.1ft %.0f°/%.0f°" % [
				_prop_float(rig, "distance"), _prop_float(rig, "pitch_degrees"), _prop_float(rig, "yaw_degrees")])
		if not pos_parts.is_empty():
			lines.append(" | ".join(pos_parts))
		var bi: Variant = main.get("belt_items")
		var bl: Variant = main.get("belt_lanes")
		if bi != null or bl != null:
			var lod_str := ItemCards.lod_mode
			if ItemCards.forced_lod_tier >= 0:
				lod_str = "forced LOD%d" % clampi(ItemCards.forced_lod_tier, 0, 2)
			elif ItemCards.lod_mode == "distance":
				lod_str = "dist (%s)" % ItemCards.lod_quality
			elif bi != null and is_instance_valid(bi) and bi.get("_cards") != null:
				var cards_obj: Variant = bi.get("_cards")
				lod_str = "global LOD%d" % _prop_int(cards_obj, "lod_tier")
			var vp_h := vp.get_visible_rect().size.y if vp != null else 1080.0
			var px_t := ItemCards.tile_pixels(cam, ref_pos, vp_h) if cam != null else 0.0
			var far_dist: float = _prop_float(bl, "far_3d_dist", 48.0) if (bl != null and is_instance_valid(bl)) else 48.0
			var far_3d_str := "all" if far_dist < 0.0 else ("off" if far_dist == 0.0 else "%.0ft" % far_dist)
			lines.append("Items %s | %.1f px/t | far3D %s | shad %.0ft" % [
				lod_str, px_t, far_3d_str, BeltItems.shadows_within])
		var dh: Variant = main.get("distant_horizon")
		var w: Variant = main.get("world")
		var fc: Variant = w.get("far_chunks") if (w != null and is_instance_valid(w)) else null
		if (dh != null and is_instance_valid(dh)) or (fc != null and is_instance_valid(fc)):
			var dh_str := "off"
			if dh != null and is_instance_valid(dh) and dh.has_method("stats"):
				var dh_stats: Dictionary = dh.stats()
				if bool(dh_stats.get("enabled", false)):
					dh_str = "%dch %d/%d sec %s tris" % [
						int(dh_stats.get("radius_chunks", 0)),
						int(dh_stats.get("visible_sections", 0)),
						int(dh_stats.get("sections", 0)),
						_big(int(dh_stats.get("triangles", 0)))]
			var far_str := "off"
			if fc != null and is_instance_valid(fc):
				var far_merged := _prop_int(fc, "_far_count")
				far_str = ("%d merged" % far_merged) if _prop_bool(fc, "enabled") else ("off (%d)" % far_merged)
			lines.append("Horizon %s | FarChunks %s" % [dh_str, far_str])
	return "\n".join(lines)


static func _prop_int(obj: Object, prop: String, fallback := 0) -> int:
	var v: Variant = obj.get(prop)
	return int(v) if v != null else fallback


static func _prop_float(obj: Object, prop: String, fallback := 0.0) -> float:
	var v: Variant = obj.get(prop)
	return float(v) if v != null else fallback


static func _prop_bool(obj: Object, prop: String, fallback := false) -> bool:
	var v: Variant = obj.get(prop)
	return bool(v) if v != null else fallback


static func _big(n: int) -> String:
	return RenderStats.probes_native().format_big(n)
