extends Node
## --quit-probe=<seconds>: quits that long after the start (get_tree().quit(), as the probes do)
## without the exit guard, so a shutdown that never ends stays visible to whoever started the
## client (tools/quit_soak.py times it). Prints what of ours still runs on worker threads then, how many pipelines Godot
## has been asked for since the start, and whether a task of low priority put in QUEUE_LOOK before still waits: Godot's
## queue of them was not empty then, and that is what can hang the end (workers.gd).

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const Workers := preload("res://scripts/world/workers.gd")

const QUEUE_LOOK := 0.3

var main: Node
var seconds := 30.0
var _left := 0.0
var _done := false
var _look := -1


func _ready() -> void:
	_left = seconds
	preload("res://scripts/menu/exit_guard.gd").off = true
	Workers.say_msec = 0


func _process(delta: float) -> void:
	if _done:
		return
	_left -= delta
	if _look < 0 and _left <= QUEUE_LOOK:
		_look = Workers.add_frame(func() -> void: pass, false, "queue look")
	if _left > 0.0:
		return
	_done = true
	var models := 0
	for name in ModelLibrary._job_order:
		var entry: Array = ModelLibrary._jobs[name]
		if int(entry[0]) >= 0 and not JobPool.is_done(int(entry[0])):
			models += 1
	var decor := 0
	var decoratives = main.get("decoratives")
	if decoratives != null:
		decor = (decoratives.get("_jobs") as Array).size()
	var terrain := 0
	var world = main.get("world")
	if world != null:
		terrain = (world.get("_terrain_jobs") as Dictionary).size()
	print("QUITPROBE quitting at %d ms: models %d, lods %d, decoratives %d, terrain %d, %.0f fps" % [Time.get_ticks_msec(), models,
		ModelLods._running.size(), decor, terrain, Engine.get_frames_per_second()])
	var asked := PackedStringArray()
	for kind: Array in [["mesh", RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_MESH], ["surface", RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SURFACE],
			["draw", RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_DRAW], ["specialization", RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SPECIALIZATION]]:
		asked.append("%s %d" % [kind[0], RenderingServer.get_rendering_info(kind[1])])
	print("QUITPROBE pipelines asked for: %s; low-priority queue: %s; %s" % [", ".join(asked),
		"empty" if WorkerThreadPool.is_task_completed(_look) else "WAITING", Workers.in_flight()])
	preload("res://scripts/menu/exit_guard.gd").arm()  # (off: it only notes the time)
	get_tree().quit()
