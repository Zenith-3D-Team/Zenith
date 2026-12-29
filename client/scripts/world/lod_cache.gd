extends RefCounted
## Distant Horizon 16x16-chunk region memory + Zstd-compressed disk cache (`ZLOD` format).
## Keyed by sanitized save_id, surface_index, and palette proto_hash so stale/mod-mismatched
## caches invalidate cleanly without losing newer or finer-resolution chunks.

const RtMarks := preload("res://scripts/debug/rt_marks.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const LodData := preload("res://scripts/world/lod_data.gd")
const CacheTidy := preload("res://scripts/world/cache_tidy.gd")
const Workers := preload("res://scripts/world/workers.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const REGION := 16
const MAGIC := "ZLOD"
## 2: v1 regions dropped once (chunk counts by tick in the bridge, as chunk_disk_cache.gd VERSION 2).
## 3: v2 regions dropped once: their cells had lost narrow strips of land and rivers (the bridge's far_shore.lua).
const VERSION := 3

const _HEADER_BYTES := 32
const _CHUNK_HEADER_BYTES := 21
const _MAX_REGION_BYTES := 4 * 1024 * 1024
const MAX_READ_JOBS := 4

## --dh-async-io=off: fall back to synchronous main-thread region loads and flush encoding.
static var async_io := Switches.on("--dh-async-io")
## --dh-cache-slice=off: old single-frame flush_dirty_async and main-thread region file deletes.
static var cache_slice := Switches.on("--dh-cache-slice")
## --dh-prune-async=off: the disk cap's scan and deletes on the main thread at the join (every .zlod file of every save
## opened for its size: 3,493 files took 16.7 s with a virus scanner watching, 3.5 s on the owner's PC; cache_tidy.gd now).
static var prune_async := Switches.on("--dh-prune-async")
const FLUSH_SLICE_REGIONS := 2
const FLUSH_SLICE_USEC := 400
## The most the chunks held may take, counted as CHUNK_BYTES and their arrays: about twice what the default horizon
## (96 chunks, 30,000 of them) takes. Past it distant_horizon.gd drops the regions farthest from the camera (trim);
## those within the horizon stay whatever they take, or they would be read and dropped over and over.
const MEMORY_LIMIT := 64 * 1024 * 1024
## A chunk besides its arrays' contents: the object, three arrays and its places in two dictionaries.
const CHUNK_BYTES := 700

var _base_dir := "user://lod-cache"
var _save_id := "default"
var _surface_index := 0
var _proto_hash := 0
var _surface_dir := ""

var _regions := {}  # Vector2i(rx, ry) -> {Vector2i(cx, cy): LodData.LodChunk}
var _region_revs := {}  # Vector2i(rx, ry) -> int
var _min_region_rev := {}  # Vector2i(rx, ry) -> int (from invalidate_region)
var _dirty := {}  # Vector2i(rx, ry) -> true
var memory_limit := MEMORY_LIMIT
var _bytes := 0
var _region_bytes := {}  # Vector2i(rx, ry) -> int
var _queued: Array[WriteJob] = []  # surfaces left with regions not written yet, one job at a time
var _loaded := {}  # Vector2i(rx, ry) -> true
var _read_jobs := {}  # Vector2i(rx, ry) -> [task_id, ReadJob]
var _write_task := -1
var _write_pending: WriteJob = null
var _prune: CacheTidy = null
var _prune_task: int:  # its slice running now, -1: none
	get:
		return _prune.task if _prune != null else -1
## --dh-invalidate-wait=on: invalidate_region first waits for the write job running on the worker pool, as
## before (the main thread blocked for the whole write: a `lodr` message's handler took 3.0 s on a first
## join, where the job was encoding and writing the regions just received). Default: the region's books are
## cleared at once and its file removed when the job is done (_write_done), the job's stale copy with it.
static var invalidate_waits := Switches.has("--dh-invalidate-wait=on")
var _invalidated_pending := {}  # Vector2i region -> abs_path: its file to remove once the running write is done (legacy path)
var _pending_deletes := {}  # Vector2i region -> abs_path: String, executed serially on _write_task worker (--dh-cache-slice)


static func _ensure_native() -> Object:
	return ReadJob._ensure_native()


class ReadJob:
	static var _disk_native: Object = null
	static var _disk_native_mutex := Mutex.new()

	static func _ensure_native() -> Object:
		_disk_native_mutex.lock()
		if _disk_native == null:
			if OS.get_thread_caller_id() == OS.get_main_thread_id():
				NativeLibrary.ensure()
			if ClassDB.class_exists(&"DiskCacheNative"):
				_disk_native = ClassDB.instantiate(&"DiskCacheNative")
		var out: Object = _disk_native
		_disk_native_mutex.unlock()
		return out
	var rx := 0
	var ry := 0
	var proto_hash := 0
	var abs_path := ""
	var file_rev := -1
	var chunks := {}
	var valid := false

	func run() -> void:
		var parsed := read_region_file(abs_path, rx, ry, proto_hash)
		if not parsed.is_empty():
			file_rev = int(parsed[0])
			chunks = parsed[1]
			valid = true

	static func _wrap_decoded(parsed: Array) -> Array:
		if parsed.size() != 2:
			return []
		var rrev := int(parsed[0])
		var raw_list: Array = parsed[1]
		var out_chunks := {}
		for cd_v: Variant in raw_list:
			if not (cd_v is Dictionary):
				return []
			var cd := cd_v as Dictionary
			var chunk := LodData.LodChunk.new()
			chunk.cx = int(cd["cx"])
			chunk.cy = int(cd["cy"])
			chunk.res = int(cd["res"])
			chunk.rev = int(cd["rv"])
			chunk.tiles = cd["tiles"]
			chunk.protos = cd["protos"]
			chunk.flags = cd["flags"]
			out_chunks[Vector2i(chunk.cx, chunk.cy)] = chunk
		return [rrev, out_chunks]

	static func read_region_file(abs_path_in: String, expected_rx: int, expected_ry: int, expected_hash: int) -> Array:
		if abs_path_in == "" or not FileAccess.file_exists(abs_path_in) or SafeDelete.is_link(abs_path_in):
			return []
		var raw := FileAccess.open(abs_path_in, FileAccess.READ)
		if raw == null:
			return []
		var rlen := raw.get_length()
		if rlen < 20:
			raw.close()
			return []
		var bytes := raw.get_buffer(rlen)
		var ferr := raw.get_error()
		raw.close()
		if (ferr != OK and ferr != ERR_FILE_EOF) or bytes.size() != rlen:
			return []
		var nat := _ensure_native()
		if nat == null:
			return []
		return _wrap_decoded(nat.call("decode_zlod", bytes, expected_rx, expected_ry, expected_hash, true))

	static func read_header_with_hash(bytes: PackedByteArray, expected_rx: int, expected_ry: int, expected_hash: int) -> Array:
		var nat := _ensure_native()
		if nat == null:
			return []
		return nat.call("read_zlod_header", bytes, expected_rx, expected_ry, expected_hash, false)

	static func decode_region_bytes_with_hash(bytes: PackedByteArray, expected_rx: int, expected_ry: int, expected_hash: int) -> Array:
		var nat := _ensure_native()
		if nat == null:
			return []
		return _wrap_decoded(nat.call("decode_zlod", bytes, expected_rx, expected_ry, expected_hash, false))


class WriteJob:
	var abs_dir := ""
	var proto_hash := 0
	var deletes: Array = []  # Array[String] of abs_paths to remove on worker before writes
	var items: Array = []  # [[abs_path, PackedByteArray]]
	var snapshots: Array = []  # [[abs_path, rx, ry, rrev, Array[LodChunk]]]
	var written := 0

	## Whether this job writes or removes the file.
	func touches(abs_path: String) -> bool:
		if abs_path in deletes:
			return true
		for list: Array in [items, snapshots]:
			for entry: Array in list:
				if entry[0] == abs_path:
					return true
		return false

	func run() -> void:
		if abs_dir != "" and SafeDelete.is_link(abs_dir):
			return
		for del_v: Variant in deletes:
			var del_path := str(del_v)
			if del_path != "" and FileAccess.file_exists(del_path) and not SafeDelete.is_link(del_path):
				DirAccess.remove_absolute(del_path)
		if items.is_empty() and snapshots.is_empty():
			return
		if abs_dir == "" or DirAccess.make_dir_recursive_absolute(abs_dir) != OK:
			return
		for item: Array in items:
			if write_file(str(item[0]), item[1] as PackedByteArray):
				written += 1
		for snap: Array in snapshots:
			var rrev := int(snap[3])
			var chunks: Array = snap[4]
			# (A region that was never read in: its file's chunks are kept, by the same rule as a read's.)
			if snap.size() > 5:
				var disk := ReadJob.read_region_file(str(snap[0]), int(snap[1]), int(snap[2]), proto_hash)
				if not disk.is_empty() and int(disk[0]) >= int(snap[5]):
					var merged: Dictionary = disk[1]
					for c: LodData.LodChunk in chunks:
						var key := Vector2i(c.cx, c.cy)
						var old: LodData.LodChunk = merged.get(key)
						if old == null or not (old.rev > c.rev or (old.rev == c.rev and old.res < c.res)):
							merged[key] = c
					chunks = merged.values()
					rrev = maxi(rrev, int(disk[0]))
			var payload := encode_region_chunks(int(snap[1]), int(snap[2]), proto_hash, rrev, chunks)
			if not payload.is_empty() and write_file(str(snap[0]), payload):
				written += 1

	static func encode_region_chunks(rx: int, ry: int, p_hash: int, rrev: int, raw_chunks: Array) -> PackedByteArray:
		var nat := ReadJob._ensure_native()
		if nat == null:
			return PackedByteArray()
		return nat.call("encode_zlod", rx, ry, p_hash, rrev, raw_chunks, false)

	static func write_file(abs_path: String, payload: PackedByteArray) -> bool:
		if SafeDelete.is_link(abs_path):
			return false
		var nat := ReadJob._ensure_native()
		if nat == null:
			return false
		var framed: PackedByteArray = nat.call("compress_gcpf", payload)
		if framed.is_empty():
			return false
		var abs_tmp := abs_path + ".tmp.%d" % OS.get_process_id()
		var ok := false
		var f := FileAccess.open(abs_tmp, FileAccess.WRITE)
		if f != null:
			f.store_buffer(framed)
			ok = f.get_error() == OK
			f.close()
		if ok:
			var err := DirAccess.rename_absolute(abs_tmp, abs_path)
			if err != OK:
				if FileAccess.file_exists(abs_path) and not SafeDelete.is_link(abs_path):
					DirAccess.remove_absolute(abs_path)
					err = DirAccess.rename_absolute(abs_tmp, abs_path)
				if err != OK:
					ok = false
		if not ok:
			if FileAccess.file_exists(abs_tmp):
				DirAccess.remove_absolute(abs_tmp)
			var fd := FileAccess.open(abs_path, FileAccess.WRITE)
			if fd != null:
				fd.store_buffer(framed)
				ok = fd.get_error() == OK
				fd.close()
		return ok


static func region_of(cx: int, cy: int) -> Vector2i:
	return Vector2i(floori(float(cx) / float(REGION)), floori(float(cy) / float(REGION)))


static func _sanitize_save_id(save_id: String) -> String:
	var out := ""
	for i in save_id.length():
		var code := save_id.unicode_at(i)
		var ok := (code >= 48 and code <= 57) \
			or (code >= 65 and code <= 90) \
			or (code >= 97 and code <= 122) \
			or code == 95 or code == 45
		if ok:
			out += save_id.substr(i, 1)
	if out.length() > 64:
		out = out.substr(0, 64)
	return out if out != "" else "default"


func configure(save_id: String, surface_index: int, proto_hash: int, base_dir := "user://lod-cache") -> void:
	_hand_over()
	_discard_reads()
	_base_dir = base_dir
	_save_id = _sanitize_save_id(save_id)
	_surface_index = surface_index
	_proto_hash = proto_hash
	_surface_dir = _base_dir.path_join(_save_id).path_join("s%d" % _surface_index)
	_forget()


## The surface is left: all it has not written goes to a job of its own, after the one running. Nothing waits.
func _hand_over() -> void:
	if _surface_dir == "" or (_dirty.is_empty() and _pending_deletes.is_empty()):
		return
	var job := WriteJob.new()
	job.abs_dir = ProjectSettings.globalize_path(_surface_dir)
	job.proto_hash = _proto_hash
	job.deletes = _pending_deletes.values()
	for r: Vector2i in _dirty:
		var snap := [ProjectSettings.globalize_path(_region_path(r.x, r.y)), r.x, r.y, int(_region_revs.get(r, 0)),
			(_regions.get(r, {}) as Dictionary).values()]
		if not _loaded.get(r, false):
			snap.append(int(_min_region_rev.get(r, -1)))
		job.snapshots.append(snap)
	_pending_deletes.clear()
	_dirty.clear()
	_queued.append(job)
	_next_write()


func _next_write() -> void:
	if _write_task >= 0 or _queued.is_empty():
		return
	_write_pending = _queued.pop_front()
	_write_task = JobPool.task(Callable(_write_pending, "run"), JobPool.FAR, "lod_cache_write", _write_pending, "io")


## Whether a job still to finish writes or removes this region's file.
func _being_written(abs_path: String) -> bool:
	if _write_pending != null and _write_pending.touches(abs_path):
		return true
	for job in _queued:
		if job.touches(abs_path):
			return true
	return false


func _writing_in(abs_dir: String) -> bool:
	if _write_task >= 0 and (_write_pending == null or _write_pending.abs_dir == abs_dir):
		return true
	for job in _queued:
		if job.abs_dir == abs_dir:
			return true
	return false


func clear_memory() -> void:
	_discard_reads()
	wait_write()
	_forget()


func _forget() -> void:
	_bytes = 0
	_region_bytes.clear()
	_regions.clear()
	_region_revs.clear()
	_min_region_rev.clear()
	_dirty.clear()
	_loaded.clear()
	_pending_deletes.clear()


func memory_bytes() -> int:
	return _bytes


func _keep(r: Vector2i, reg: Dictionary, key: Vector2i, chunk: LodData.LodChunk) -> void:
	var more := _cost(chunk) - _cost(reg.get(key))
	reg[key] = chunk
	_bytes += more
	_region_bytes[r] = int(_region_bytes.get(r, 0)) + more


static func _cost(chunk: LodData.LodChunk) -> int:
	if chunk == null:
		return 0
	return CHUNK_BYTES + (chunk.tiles.size() + chunk.protos.size()) * 4 + chunk.flags.size()


## Over the limit: written regions farther than `keep_chunks` from `center` are let go, the farthest first, until a
## little under it. Returns them; they are read from disk when asked for again. One still to be written stays until it is.
func trim(center: Vector2i, keep_chunks: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if _bytes <= memory_limit or _surface_dir == "":
		return out
	var far: Array = []
	for r: Vector2i in _region_bytes:
		if _dirty.has(r) or _read_jobs.has(r):
			continue
		var near := center.clamp(r * REGION, r * REGION + Vector2i(REGION - 1, REGION - 1))
		var away := Vector2(near - center).length()
		if away > keep_chunks:
			far.append([away, r])
	far.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	for entry: Array in far:
		@warning_ignore("integer_division")
		if _bytes <= memory_limit - memory_limit / 8:
			break
		var r: Vector2i = entry[1]
		_drop_region(r)
		_loaded.erase(r)
		out.append(r)
	return out


func _drop_region(r: Vector2i) -> void:
	_bytes -= int(_region_bytes.get(r, 0))
	_region_bytes.erase(r)
	_regions.erase(r)


func is_region_loaded(rx: int, ry: int) -> bool:
	return bool(_loaded.get(Vector2i(rx, ry), false))


func request_region(rx: int, ry: int) -> void:
	var r := Vector2i(rx, ry)
	if _loaded.get(r, false) or _read_jobs.has(r):
		return
	if _surface_dir == "":
		_loaded[r] = true
		return
	if _read_jobs.size() >= MAX_READ_JOBS:
		return
	var abs_path := ProjectSettings.globalize_path(_region_path(rx, ry))
	if _being_written(abs_path):
		return  # asked again once it is written: read now, it would be half there or taken for absent
	if not FileAccess.file_exists(abs_path) or SafeDelete.is_link(abs_path):
		_loaded[r] = true
		return
	var job := ReadJob.new()
	job.rx = rx
	job.ry = ry
	job.proto_hash = _proto_hash
	job.abs_path = abs_path
	var tid := JobPool.task(Callable(job, "run"), JobPool.FAR, "lod_cache_read", job, "io")
	_read_jobs[r] = [tid, job]


func poll_reads() -> Array[Vector2i]:
	var ready: Array[Vector2i] = []
	for r: Vector2i in _read_jobs.keys():
		var entry: Array = _read_jobs[r]
		var tid := int(entry[0])
		if not JobPool.task_done(tid, "io"):
			continue
		JobPool.task_finish(tid, "io")
		_read_jobs.erase(r)
		if _apply_read_job(r, entry[1] as ReadJob):
			ready.append(r)
	return ready


func wait_reads() -> void:
	for r: Vector2i in _read_jobs.keys():
		var entry: Array = _read_jobs[r]
		JobPool.task_finish(int(entry[0]), "io")
		_apply_read_job(r, entry[1] as ReadJob)
	_read_jobs.clear()


func _discard_reads() -> void:
	for r: Vector2i in _read_jobs.keys():
		var entry: Array = _read_jobs[r]
		JobPool.task_finish(int(entry[0]), "io")
	_read_jobs.clear()


func _apply_read_job(r: Vector2i, job: ReadJob) -> bool:
	_loaded[r] = true
	if job == null or not job.valid:
		return false
	if _min_region_rev.has(r) and job.file_rev < int(_min_region_rev[r]):
		return false
	var cur_rev := int(_region_revs.get(r, -1))
	if not _region_revs.has(r) or job.file_rev > cur_rev:
		_region_revs[r] = job.file_rev
	var reg: Dictionary = _regions.get(r, {})
	if not _regions.has(r):
		_regions[r] = reg
	for key: Vector2i in job.chunks:
		var disk_c: LodData.LodChunk = job.chunks[key]
		var mem_c: LodData.LodChunk = reg.get(key)
		if mem_c == null or disk_c.rev > mem_c.rev or (disk_c.rev == mem_c.rev and disk_c.res < mem_c.res):
			_keep(r, reg, key, disk_c)
	return not job.chunks.is_empty()


func get_chunk(cx: int, cy: int) -> LodData.LodChunk:
	var r := region_of(cx, cy)
	if not _loaded.get(r, false):
		if async_io:
			request_region(r.x, r.y)
		else:
			load_region_sync(r.x, r.y)
	var reg: Dictionary = _regions.get(r, {})
	return reg.get(Vector2i(cx, cy))


func put_chunk(chunk: LodData.LodChunk, region_rev := -1) -> void:
	if chunk == null or not LodData.valid_res(chunk.res):
		return
	var r := region_of(chunk.cx, chunk.cy)
	if region_rev >= 0 and _min_region_rev.has(r) and region_rev < int(_min_region_rev[r]):
		return
	if not _loaded.get(r, false):
		if async_io:
			request_region(r.x, r.y)
		else:
			load_region_sync(r.x, r.y)
	var reg: Dictionary = _regions.get(r, {})
	if not _regions.has(r):
		_regions[r] = reg

	var cur_rrev := int(_region_revs.get(r, -1))
	var rrev_advanced := region_rev >= 0 and region_rev > cur_rrev
	if region_rev >= 0 and (not _region_revs.has(r) or region_rev > cur_rrev):
		_region_revs[r] = region_rev

	var key := Vector2i(chunk.cx, chunk.cy)
	var cur: LodData.LodChunk = reg.get(key)
	var replace := cur == null or rrev_advanced or chunk.rev > cur.rev
	if not replace and chunk.rev == cur.rev:
		replace = chunk.res <= cur.res
	if replace:
		_keep(r, reg, key, chunk)
		_pending_deletes.erase(r)
		_invalidated_pending.erase(r)
		_dirty[r] = true
	elif rrev_advanced:
		_pending_deletes.erase(r)
		_invalidated_pending.erase(r)
		_dirty[r] = true


func region_revs() -> Dictionary:
	wait_reads()
	var out := {}
	if _surface_dir == "":
		return out
	var abs_dir := ProjectSettings.globalize_path(_surface_dir)
	# Only for jobs writing this surface's files (switched away and back at once), not for the surface just left.
	while _writing_in(abs_dir):
		JobPool.task_finish(_write_task, "io")
		_write_done()
	if not DirAccess.dir_exists_absolute(abs_dir) or SafeDelete.is_link(abs_dir):
		return out
	var dir := DirAccess.open(abs_dir)
	if dir == null:
		return out
	var nat := _ensure_native()
	if nat == null:
		return out
	for fname: String in DirAccess.get_files_at(abs_dir):
		if not (fname.begins_with("r_") and fname.ends_with(".zlod")) or dir.is_link(fname):
			continue
		var coords := _parse_region_filename(fname)
		if coords.is_empty():
			continue
		var rx := int(coords[0])
		var ry := int(coords[1])
		var fpath := abs_dir.path_join(fname)
		var f := FileAccess.open(fpath, FileAccess.READ)
		if f == null:
			continue
		var flen := f.get_length()
		if flen < 20:
			f.close()
			continue
		var raw := f.get_buffer(flen)
		var ferr := f.get_error()
		f.close()
		if (ferr != OK and ferr != ERR_FILE_EOF) or raw.size() != flen:
			continue
		var parsed: Array = nat.call("read_zlod_header", raw, rx, ry, _proto_hash, true)
		if not parsed.is_empty():
			out[Vector2i(rx, ry)] = int(parsed[0])
	return out


func invalidate_region(rx: int, ry: int, new_rev: int) -> void:
	if invalidate_waits:
		wait_write()
	else:
		poll_write()  # over already: nothing to defer
	var r := Vector2i(rx, ry)
	if _read_jobs.has(r):
		var r_entry: Array = _read_jobs[r]
		JobPool.task_finish(int(r_entry[0]), "io")
		_read_jobs.erase(r)
	_drop_region(r)
	_dirty.erase(r)
	_loaded[r] = true
	_region_revs[r] = new_rev
	_min_region_rev[r] = new_rev
	if _surface_dir == "":
		return
	if invalidate_waits or not cache_slice:
		if _write_task >= 0:
			# (default legacy) The job may be writing this region now: its file goes once the job is done (_write_done).
			# The region's books are cleared above, so nothing loads the file meanwhile (`_loaded` says so).
			_invalidated_pending[r] = ProjectSettings.globalize_path(_region_path(rx, ry))
			return
		_remove_region_file(rx, ry)
		return
	# (--dh-cache-slice=on) Never run synchronous FileAccess/SafeDelete/DirAccess on the main thread:
	# queue onto _pending_deletes executed serially on the _write_task worker.
	_pending_deletes[r] = ProjectSettings.globalize_path(_region_path(rx, ry))
	if _write_task < 0:
		_start_delete_job()


func load_region_sync(rx: int, ry: int) -> Dictionary:
	var r := Vector2i(rx, ry)
	if _read_jobs.has(r):
		var r_entry: Array = _read_jobs[r]
		JobPool.task_finish(int(r_entry[0]), "io")
		_read_jobs.erase(r)
		var r_job := r_entry[1] as ReadJob
		_apply_read_job(r, r_job)
		return r_job.chunks if r_job != null and r_job.valid else {}
	if _surface_dir != "" and _being_written(ProjectSettings.globalize_path(_region_path(rx, ry))):
		wait_write()
	_loaded[r] = true
	if _surface_dir == "":
		return {}
	var abs_path := ProjectSettings.globalize_path(_region_path(rx, ry))
	var parsed := _read_region_file(abs_path, rx, ry, _proto_hash)
	if parsed.is_empty():
		return {}
	var file_rev := int(parsed[0])
	var chunks: Dictionary = parsed[1]
	var cur_rev := int(_region_revs.get(r, -1))
	if not _region_revs.has(r) or file_rev > cur_rev:
		_region_revs[r] = file_rev
	var reg: Dictionary = _regions.get(r, {})
	if not _regions.has(r):
		_regions[r] = reg
	for key: Vector2i in chunks:
		var disk_c: LodData.LodChunk = chunks[key]
		var mem_c: LodData.LodChunk = reg.get(key)
		if mem_c == null or disk_c.rev > mem_c.rev or (disk_c.rev == mem_c.rev and disk_c.res < mem_c.res):
			_keep(r, reg, key, disk_c)
	return chunks


func poll_write() -> void:
	poll_prune()
	if _write_task >= 0 and JobPool.task_done(_write_task, "io"):
		JobPool.task_finish(_write_task, "io")
		_write_done()


func wait_write() -> void:
	while _write_task >= 0:
		JobPool.task_finish(_write_task, "io")
		_write_done()


func _start_delete_job() -> void:
	if _write_task >= 0 or _pending_deletes.is_empty():
		return
	var job := WriteJob.new()
	if _surface_dir != "":
		job.abs_dir = ProjectSettings.globalize_path(_surface_dir)
	job.deletes = _pending_deletes.values()
	_pending_deletes.clear()
	_write_pending = job
	_write_task = JobPool.task(Callable(job, "run"), JobPool.FAR, "lod_cache_delete", job, "io")


## The write job is over: the files of the regions invalidated while it ran go (it may have written them).
func _write_done() -> void:
	_write_task = -1
	_write_pending = null
	if not _invalidated_pending.is_empty():
		for path: String in _invalidated_pending.values():
			if FileAccess.file_exists(path) and not SafeDelete.is_link(path):
				DirAccess.remove_absolute(path)
		_invalidated_pending.clear()
	_next_write()
	if not _pending_deletes.is_empty():
		_start_delete_job()


func has_pending_flush() -> bool:
	return not _dirty.is_empty() or not _pending_deletes.is_empty()


func _remove_region_file(rx: int, ry: int) -> void:
	if _surface_dir == "":
		return
	var abs_path := ProjectSettings.globalize_path(_region_path(rx, ry))
	if FileAccess.file_exists(abs_path) and not SafeDelete.is_link(abs_path):
		DirAccess.remove_absolute(abs_path)


func flush_dirty_async() -> void:
	if _write_task >= 0:
		poll_write()
	if _write_task >= 0 or _surface_dir == "" or (_dirty.is_empty() and _pending_deletes.is_empty()):
		return
	var abs_dir := ProjectSettings.globalize_path(_surface_dir)
	if not cache_slice and SafeDelete.is_link(abs_dir):
		return
	var deletes: Array = []
	if not _pending_deletes.is_empty():
		deletes = _pending_deletes.values()
		_pending_deletes.clear()
	var items: Array = []
	var snapshots: Array = []
	var t0 := Time.get_ticks_usec() if cache_slice else 0
	var taken := 0
	for r: Vector2i in _dirty.keys():
		if cache_slice and (taken >= FLUSH_SLICE_REGIONS or (taken >= 1 and Time.get_ticks_usec() - t0 >= FLUSH_SLICE_USEC)):
			break
		if async_io and not _loaded.get(r, false):
			request_region(r.x, r.y)
			continue
		var reg: Dictionary = _regions.get(r, {})
		var rrev := int(_region_revs.get(r, 0))
		var abs_path := ProjectSettings.globalize_path(_region_path(r.x, r.y))
		if not cache_slice and SafeDelete.is_link(abs_path):
			_dirty.erase(r)
			continue
		if async_io:
			var valid_chunks: Array = []
			for c_v: Variant in reg.values():
				if c_v is LodData.LodChunk:
					var c := c_v as LodData.LodChunk
					if LodData.valid_res(c.res) and region_of(c.cx, c.cy) == r:
						valid_chunks.append(c)
			_dirty.erase(r)
			if not valid_chunks.is_empty():
				snapshots.append([abs_path, r.x, r.y, rrev, valid_chunks])
				taken += 1
		else:
			var payload := _encode_region_bytes(r.x, r.y, rrev, reg)
			if payload.is_empty():
				continue
			items.append([abs_path, payload])
			_dirty.erase(r)
			taken += 1
	if deletes.is_empty() and items.is_empty() and snapshots.is_empty():
		return
	var job := WriteJob.new()
	job.abs_dir = abs_dir
	job.proto_hash = _proto_hash
	job.deletes = deletes
	job.items = items
	job.snapshots = snapshots
	_write_pending = job
	_write_task = JobPool.task(Callable(job, "run"), JobPool.FAR, "lod_cache_write", job, "io")


func flush_dirty() -> int:
	wait_reads()
	wait_write()
	if not _pending_deletes.is_empty():
		for del_v: Variant in _pending_deletes.values():
			var del_path := str(del_v)
			if del_path != "" and FileAccess.file_exists(del_path) and not SafeDelete.is_link(del_path):
				DirAccess.remove_absolute(del_path)
		_pending_deletes.clear()
	if _surface_dir == "" or _dirty.is_empty():
		return 0
	var abs_dir := ProjectSettings.globalize_path(_surface_dir)
	if SafeDelete.is_link(abs_dir) or DirAccess.make_dir_recursive_absolute(abs_dir) != OK:
		return 0
	var written := 0
	for r: Vector2i in _dirty.keys():
		if not _loaded.get(r, false):
			load_region_sync(r.x, r.y)
		var reg: Dictionary = _regions.get(r, {})
		var rrev := int(_region_revs.get(r, 0))
		var payload := _encode_region_bytes(r.x, r.y, rrev, reg)
		if payload.is_empty():
			continue
		var abs_path := ProjectSettings.globalize_path(_region_path(r.x, r.y))
		if SafeDelete.is_link(abs_path):
			continue
		if WriteJob.write_file(abs_path, payload):
			_dirty.erase(r)
			written += 1
	return written


## The disk cap as prune_disk, run on a worker with its result applied by poll_prune (--dh-prune-async=off:
## prune_disk here and now). One at a time; a second call while one runs does nothing.
func prune_disk_start(max_bytes := 268435456) -> void:
	if not prune_async:
		prune_disk(max_bytes)
		return
	if _prune != null:
		return
	var abs_base := ProjectSettings.globalize_path(_base_dir)
	if _base_dir == "" or not DirAccess.dir_exists_absolute(abs_base) or SafeDelete.is_link(abs_base):
		return
	_prune = CacheTidy.new(abs_base, ".zlod", max_bytes)
	_prune.start()


func poll_prune() -> void:
	if _prune != null and _prune.poll():
		_prune_done()


func wait_prune() -> void:
	if _prune != null:
		while not _prune.poll() and not Workers.quitting:
			JobPool.wait(_prune.task)
		_prune_done()


func _prune_done() -> void:
	var tidy := _prune
	_prune = null
	if tidy != null:
		_forget_removed(tidy.removed)


## Regions whose files the cap removed are no longer loaded (the current surface's only).
func _forget_removed(removed: Array) -> void:
	if _surface_dir == "":
		return
	var abs_sdir := ProjectSettings.globalize_path(_surface_dir).replace("\\", "/")
	for fpath_v: Variant in removed:
		var norm_path := str(fpath_v).replace("\\", "/")
		if norm_path.get_base_dir() == abs_sdir:
			var coords := _parse_region_filename(norm_path.get_file())
			if not coords.is_empty():
				_loaded.erase(Vector2i(int(coords[0]), int(coords[1])))


func prune_disk(max_bytes := 268435456) -> int:
	wait_reads()
	wait_write()
	wait_prune()
	var abs_base := ProjectSettings.globalize_path(_base_dir)
	if _base_dir == "" or not DirAccess.dir_exists_absolute(abs_base) or SafeDelete.is_link(abs_base):
		return 0
	var r: Array = _prune_files(abs_base, max_bytes)
	_forget_removed(r[1])
	return int(r[0])


## The cap itself: [bytes freed, the abs_paths removed]. Oldest files first.
static func _prune_files(abs_base: String, max_bytes: int) -> Array:
	var tidy := CacheTidy.new(abs_base, ".zlod", max_bytes)
	CacheTidy.whole(tidy)
	return [tidy.freed, tidy.removed]


func _region_path(rx: int, ry: int) -> String:
	return _surface_dir.path_join("r_%d_%d.zlod" % [rx, ry])


static func _parse_region_filename(fname: String) -> Array:
	if not (fname.begins_with("r_") and fname.ends_with(".zlod")):
		return []
	var stem := fname.substr(2, fname.length() - 7)
	var parts := stem.split("_")
	if parts.size() != 2:
		return []
	if not (parts[0].is_valid_int() and parts[1].is_valid_int()):
		return []
	return [int(parts[0]), int(parts[1])]


static func _read_region_file(abs_path: String, expected_rx: int, expected_ry: int, expected_hash: int) -> Array:
	return ReadJob.read_region_file(abs_path, expected_rx, expected_ry, expected_hash)


func _read_header(bytes: PackedByteArray, expected_rx: int, expected_ry: int) -> Array:
	return _read_header_with_hash(bytes, expected_rx, expected_ry, _proto_hash)


static func _read_header_with_hash(bytes: PackedByteArray, expected_rx: int, expected_ry: int, expected_hash: int) -> Array:
	return ReadJob.read_header_with_hash(bytes, expected_rx, expected_ry, expected_hash)


func _decode_region_bytes(bytes: PackedByteArray, expected_rx: int, expected_ry: int) -> Array:
	return _decode_region_bytes_with_hash(bytes, expected_rx, expected_ry, _proto_hash)


static func _decode_region_bytes_with_hash(bytes: PackedByteArray, expected_rx: int, expected_ry: int, expected_hash: int) -> Array:
	return ReadJob.decode_region_bytes_with_hash(bytes, expected_rx, expected_ry, expected_hash)


func _encode_region_bytes(rx: int, ry: int, rrev: int, reg: Dictionary) -> PackedByteArray:
	return _encode_region_chunks(rx, ry, _proto_hash, rrev, reg.values())


static func _encode_region_chunks(rx: int, ry: int, proto_hash: int, rrev: int, raw_chunks: Array) -> PackedByteArray:
	return WriteJob.encode_region_chunks(rx, ry, proto_hash, rrev, raw_chunks)
