extends Node3D
## Audit F072: a tile laid while a chunk's ground job runs is not drawn with the picture slot the job worked out for the
## tile before it: the finished job's slots are dropped, so the next build works them out again.

const TestEnv := preload("res://tests/test_env.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")

var fails := 0
var w: WorldMirror
var cv: ChunkView


func check(cond: bool, msg: String) -> void:
	if not cond:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


## Runs the chunk's ground job to the end, `during` (a tile change) happening while it is out; the slots it brought.
## (A headless run has no tile pictures, so the slots a job with them brings are put in.)
func _build(during := Callable()) -> PackedInt32Array:
	w._dirty_terrain[Vector2i.ZERO] = true
	w._start_terrain_jobs()
	check(w._terrain_jobs.has(Vector2i.ZERO), "a ground job runs")
	var entry: Array = w._terrain_jobs[Vector2i.ZERO]
	while not JobPool.task_done(entry[0], "terrain"):
		OS.delay_msec(2)
	var job = entry[1]
	var slots := PackedInt32Array()
	slots.resize(32 * 32)
	slots.fill(7)
	job.slots = slots
	job.missing = PackedInt32Array()
	if during.is_valid():
		during.call()
	for i in 30:
		w._finish_terrain_jobs()
		if not w._terrain_jobs.has(Vector2i.ZERO):
			break
		await get_tree().process_frame
	return slots


func _run() -> void:
	TestEnv.isolate("ground_job_stale_test")
	w = WorldMirror.new()
	add_child(w)
	w.set_process(false)
	w.surface_index = 1
	w.protos.add_tiles([[0, "grass-1", 80, 120, 60], [1, "concrete", 90, 90, 90]])
	cv = ChunkView.new()
	cv.coord = Vector2i.ZERO
	w.add_child(cv)
	w.chunks[Vector2i.ZERO] = cv
	var ids := PackedInt32Array()
	ids.resize(32 * 32)
	cv.set_tiles(ids)

	var slots := await _build()
	check(cv.slots == slots, "a job nothing changed under keeps its slots for the next build")

	var other := ids.duplicate()
	other[500] = 1
	cv.set_tiles(other)  # (slots cleared; other ground, so none is kept for it)
	slots = await _build(func() -> void: w._on_tiles([3, 4, 1]))
	check(w.tile_at(3, 4) == 1, "the tile was laid")
	check(cv.slots.is_empty(), "a job a tile was laid under leaves no slots (%d left)" % cv.slots.size())
	check(w._dirty_terrain.has(Vector2i.ZERO), "and the chunk is built again")

	print("GROUND JOB STALE FAILS: %d" % fails)
	get_tree().quit(1 if fails > 0 else 0)
