extends Node
## One quit with work still waiting for one of Godot's worker threads; tools/test_quit_waiting.py starts this once for each
## way, with four threads, and looks whether the program ends (scripts/world/workers.gd tells why it might not).
##   godot --headless --audio-driver Dummy --path client --log-file <abs> res://tests/quit_waiting_case.tscn -- <way> <file>
## Ways: godots (tasks that don't go through workers.gd, as Godot's own don't), loads (resources asked for), ours (models
## and the like, left out, and a file, written), quit-after (as godots, closed by Godot's own --quit-after), model (a model read as
## the program closes gives up: no pictures made or written), open (nothing waits), chunks (a world left while a big model is
## read on the only job thread, from a slow disk that holds many other saves' chunks: its own chunk is written, the rest is
## neither read nor tidied), chunks-read (what that wrote), tidy (housekeeping under way), asks (jobs that ask
## the renderer something while the main thread waits for them), slow (a job that takes 4 s: the
## log names it).

const EACH_MSEC := 300
const OLD_SAVES := 200
const CACHE := "user://chunk-cache"


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var way: String = args[0] if args.size() > 0 else "godots"
	print("threads %d" % int(ProjectSettings.get_setting("threading/worker_pool/max_threads", -1)))
	match way:
		"godots", "quit-after":
			for i in 4:
				WorkerThreadPool.add_task(OS.delay_msec.bind(EACH_MSEC))
		"loads":
			var workers: GDScript = load("res://scripts/world/workers.gd")
			for f in DirAccess.get_files_at("res://shaders"):
				if f.ends_with(".gdshader"):
					workers.load_request("res://shaders/" + f, "Shader")
		"ours":
			var workers: GDScript = load("res://scripts/world/workers.gd")
			for i in 40:
				workers.add_droppable(OS.delay_msec.bind(EACH_MSEC), false, "model")
			workers.add(_write.bind(args[1]), false, "a file")
			print("in flight: ", workers.in_flight())
		"model":
			_read_models()
		"chunks":
			await _leave_a_world(false)
		"tidy":
			await _leave_a_world(true)
		"chunks-read":
			var cache: RefCounted = (load("res://scripts/world/chunk_disk_cache.gd") as GDScript).new()
			cache.configure("this-save", 1, 5, CACHE)
			for at: Array in [[1, 0, 7], [2, 0, 9]]:
				var got: Dictionary = cache.get_chunk_sync(at[0], at[1])
				print("chunk %d: rv %d, tiles %d" % [at[0], int(got.get("rv", -1)), (got.get("tiles", PackedInt32Array()) as PackedInt32Array).count(at[2])])
			var n := 0
			for i in OLD_SAVES:
				n += DirAccess.get_files_at(CACHE.path_join("old-%d/s1" % i)).size()
			print("old saves' files: %d" % n)
		"asks":
			# Jobs that ask the renderer something while the main thread waits for them (JobPool.wait, then its quit).
			var pool: GDScript = load("res://scripts/world/job_pool.gd")
			pool.set_mode("1")
			var ask := func() -> void:
				OS.delay_msec(200)
				var shader := Shader.new()
				shader.code = "shader_type spatial; uniform float a;"
				shader.get_shader_uniform_list()
			var id: int = pool.submit(ask, 0, "asks")
			OS.delay_msec(100)
			pool.finish(id)
			print("the first is done")
			pool.submit(ask, 0, "asks")
			pool.fire(ask, 0, "asks, nobody waiting")
			OS.delay_msec(100)
		"slow":
			var watchdog: GDScript = load("res://scripts/debug/stall_watchdog.gd")
			watchdog.start()
			var crumbs: GDScript = load("res://scripts/debug/job_crumbs.gd")
			var pool: GDScript = load("res://scripts/world/job_pool.gd")
			pool.set_mode("1")
			pool.submit(func() -> void:
				crumbs.at("its long step")
				OS.delay_msec(4000), 0, "a slow job")
			pool.submit(func() -> void: pass, 1, "never started")
			OS.delay_msec(100)
			print("now: ", "; ".join(crumbs.lines()))
			(load("res://scripts/world/workers.gd") as GDScript).asked()
	print("quitting")
	if way != "quit-after":
		get_tree().quit()


## Leaves the scene as main.gd does: the job threads joined, then the watchdog.
func _exit_tree() -> void:
	if "slow" in OS.get_cmdline_user_args() or "asks" in OS.get_cmdline_user_args():
		(load("res://scripts/world/job_pool.gd") as GDScript).quit()
		(load("res://scripts/debug/stall_watchdog.gd") as GDScript).stop()


## world.gd's own end (_exit_tree), with a chunk to save beside one of the last session; `tidying`: the cache's tidying runs.
func _leave_a_world(tidying: bool) -> void:
	for i in OLD_SAVES:
		var dir := ProjectSettings.globalize_path(CACHE.path_join("old-%d/s1" % i))
		DirAccess.make_dir_recursive_absolute(dir)
		FileAccess.open(dir.path_join("r_0_0.zchk"), FileAccess.WRITE).store_string("old")
	var pool: GDScript = load("res://scripts/world/job_pool.gd")
	pool.set_mode("1")
	var tiles := PackedInt32Array()
	tiles.resize(1024)
	tiles.fill(7)
	var before: RefCounted = (load("res://scripts/world/chunk_disk_cache.gd") as GDScript).new()
	before.configure("this-save", 1, 5, CACHE)
	before.put_chunk(1, 0, 7, 0, tiles, PackedInt32Array(), PackedInt32Array(), "")
	before.flush_sync()
	var big := FileAccess.open("user://big.glb", FileAccess.WRITE)
	for i in 60:
		big.store_buffer(_mb())
	big.close()
	var world: Node = (load("res://scripts/world/world.gd") as GDScript).new()
	add_child(world)
	var cache: RefCounted = world.get("_disk_cache")
	cache.configure("this-save", 1, 5, CACHE)
	tiles.fill(9)
	cache.put_chunk(2, 0, 9, 0, tiles, PackedInt32Array(), PackedInt32Array(), "")
	if tidying:
		cache.poll(60.0)
		cache.poll(60.0)
	else:
		var reader: GDScript = (load("res://scripts/world/model_library.gd") as GDScript).get("Load")
		pool.submit(func() -> void: reader.read_model(ProjectSettings.globalize_path("user://big.glb"), false), 0, "model big")
	OS.delay_msec(300)
	await get_tree().process_frame
	(load("res://scripts/world/workers.gd") as GDScript).asked()


static func _mb() -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(1 << 20)
	return out


func _read_models() -> void:
	var workers: GDScript = load("res://scripts/world/workers.gd")
	var textures: GDScript = load("res://scripts/world/model_textures.gd")
	var reader: GDScript = (load("res://scripts/world/model_library.gd") as GDScript).get("Load")
	var dir := "res://assets/models/packs/fue5/"
	var before: Dictionary = reader.read_model(dir + "transport-belt.glb", false)
	var written := int(textures.cache_writes)
	print("open: read %s, pictures written %s" % [before["state"] != null, written > 0])
	workers.quit_began()
	var after: Dictionary = reader.read_model(dir + "pipe-to-ground.glb", false)
	print("closing: read %s, pictures written %s" % [after["state"] != null, int(textures.cache_writes) > written])


static func _write(path: String) -> void:
	OS.delay_msec(EACH_MSEC)
	FileAccess.open(path, FileAccess.WRITE).store_string("whole")
