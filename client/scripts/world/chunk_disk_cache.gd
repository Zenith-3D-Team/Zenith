extends RefCounted
## Persistent Zstd-compressed 16x16-chunk disk cache (`ZCHK` v1) under `user://chunk-cache/`.
## Stores complete wire-truth chunk terrain + entity snapshots keyed by sanitized save_id,
## surface_index, and prototype-table hash so revisiting areas or restarting loads instantly
## before the server reconciles (`same` or double-buffered refresh).

const RtMarks := preload("res://scripts/debug/rt_marks.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const WireDecode := preload("res://scripts/net/wire_decode.gd")
const Switches := preload("res://scripts/switches.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const CacheTidy := preload("res://scripts/world/cache_tidy.gd")
const JobCrumbs := preload("res://scripts/debug/job_crumbs.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const REGION := 16
const MAGIC := "ZCHK"
## 2: copies from v1 dropped once, as the bridge's chunk counts now go by tick (world.lua next_rev): a v1 copy
## may hold another play of the save that matched by count (a mined pole drawn as a stick, inserter-stick).
## 3: copies from v2 dropped once: they were made before the bridge sent splitters' priorities (`extra.spr`,
## splitter-ui), so an unchanged chunk drawn from one showed no splitter priority arrows (the bridge answers `same`).
## 4: copies from v3 dropped once: the owner's server kept running an old bridge copy without `extra.spr`
## (alt-broken: a test tool's copy in server/data/mods), so v3 copies made since hold splitters without priorities.
## 5: copies from v4 dropped once: they have no `extra.wn` / `wf` (which connector a wire is on, where a long
## one ends).
## 6: older copies dropped once: their flipped recyclers and assemblers don't say so (`extra.mi`), nor ghosts that they
## stand on a wreck (`extra.wk`).
## 7: the 5 and the 6 above were two branches', each without what the other's copies have.
const VERSION := 7
const HEADER_BYTES := 26
const MAX_REGION_UNCOMPRESSED := 32 * 1024 * 1024
const TILES_COUNT := 1024
const MAX_READ_JOBS := 2
const FLUSH_INTERVAL := 10.0
const DEFAULT_MAX_BYTES := 512 * 1024 * 1024

## --chunk-disk-cache-async=off: stringify entity extras and encode region bytes on the main thread.
static var async_encode := Switches.on("--chunk-disk-cache-async")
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

var enabled := true
var max_bytes := DEFAULT_MAX_BYTES

var _base_dir := "user://chunk-cache"
var _save_id := ""
var _surface_index := -1
var _proto_hash := 0
var _surface_dir := ""
var _configured := false

var _regions := {}  # Vector2i(rx, ry) -> {Vector2i(cx, cy): Dictionary}
var _loaded := {}  # Vector2i(rx, ry) -> true (loaded from disk or known absent/created)
var _dirty := {}  # Vector2i(rx, ry) -> true
var _read_jobs := {}  # Vector2i(rx, ry) -> [task_id, ReadResult]
var _write_task := -1
var _write_state: WriteResult = null
var _flush_timer := 0.0
## All saves' copies kept under max_bytes together (cache_tidy.gd): once a session on a job thread, FLUSH_INTERVAL after the
## join, and again when what was written since could be past it. Never while closing or in a frame: nothing waits for it.
var _tidy: CacheTidy = null
var _open_for := 0.0
static var _tidied := {}  # base folder -> [bytes it held after the last tidying, _written_bytes then]
static var _written_bytes := 0
## The flush's region snapshots taken a slice a frame (FLUSH_SLICE_USEC, at least a few chunks) instead
## of every dirty region's chunks copied in one frame (x_disk_cache 11.7 ms in the owner's spike log);
## --disk-flush-sliced=off: all in the frame the flush starts, as before.
static var flush_sliced := Switches.on("--disk-flush-sliced")
const FLUSH_SLICE_USEC := 1000
var _snapping := false
var _snap_regions: Array = []  # the dirty regions when the flush started
var _snap_ri := 0
var _snap_cur: Array = []  # [region, keys, next index, entries] or empty
var _snap_out: Array = []  # finished [abs_path, rx, ry, entries]
## The sliced flush's clock checked after every chunk (it was every 8: a busy region's eight chunks of 500 extras each
## were 12-24 ms, x_disk_cache in the owner's mega base) and a chunk's extras deep-copied FLUSH_XE_BATCH at a time, the
## copy carried on next frame (_snap_xe); the flush's snapshots let go on the write worker (it empties st.snapshots and
## st.items), not in the frame poll() sees it done. `--stutter-probe` parts `dc_snap` (the copies) and `dc_free`.
## --disk-flush-fine=off: the clock every 8 chunks, each chunk's extras in one copy and freed on the main thread, as before.
static var flush_fine := Switches.on("--disk-flush-fine")
const FLUSH_XE_BATCH := 64
var _snap_xe: Array = []  # a chunk's extras part-way copied: [snap, source xe, copied so far] or empty
## For tests: what the last _snap_step did ([chunks, extras copied]).
var snap_last := [0, 0]


class ReadResult:
	var rx := 0
	var ry := 0
	var proto_hash := 0
	var abs_path := ""
	var chunks := {}  # Vector2i -> Dictionary
	var ok := false


class WriteResult:
	var abs_dir := ""
	var proto_hash := 0
	var items: Array = []  # [[abs_path, PackedByteArray]]
	var snapshots: Array = []  # [[abs_path, rx, ry, Array[Dictionary]]]
	var written := 0
	var free_here := false  # (flush_fine) the task empties items and snapshots itself


## --belt-replay-chunks=<folder>: a belt recording's own chunk copies (s<surface>/r_<x>_<y>.zchk, of any copy version). Read in place of
## user://chunk-cache and never written: what another run of the save left there would decide the replay.
static var replay_dir := Switches.value("--belt-replay-chunks")


static func from_args() -> int:
	for arg: String in Switches.args():
		if arg.begins_with("--chunk-disk-cache-mb="):
			var mb := clampi(int(arg.get_slice("=", 1)), 16, 4096)
			return mb * 1024 * 1024
	return DEFAULT_MAX_BYTES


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
	return out


## Deterministic 64-bit FNV-1a over entity and tile prototype name tables. `looks`: the bridge says how each tree looks
## (welcome `tv`), so copies with and without it are kept apart: the bridge answers `same` for either.
static func compute_proto_hash(protos: ProtoDB, looks := false) -> int:
	if protos == null or (protos.tile_names.is_empty() and protos.entities.is_empty()):
		return 0
	var h: int = -3750763034362895579  # 0xCBF29CE484222325 signed 64-bit
	var prime: int = 1099511628211
	for name_str: String in protos.tile_names:
		var utf := name_str.to_utf8_buffer()
		for b in utf:
			h = (h ^ int(b)) * prime
		h = (h ^ 0xFF) * prime
	h = (h ^ 0xFE) * prime
	var ent_ids: Array = protos.entities.keys()
	ent_ids.sort()
	for eid: Variant in ent_ids:
		var ep: ProtoDB.EntityProto = protos.entities[eid]
		var utf := ("%d:%s" % [int(eid), ep.name]).to_utf8_buffer()
		for b in utf:
			h = (h ^ int(b)) * prime
		h = (h ^ 0xFF) * prime
	h = (h ^ 0xFE) * prime
	if looks:
		h = (h ^ 0xFD) * prime
	if h == 0:
		h = 1
	return h


## (far-static, belt_lanes.gd) Far belt icons per chunk, with the chunk's change count when they were made (`rv`,
## world.chunk_rev): Vector2i -> [rv, l, c, h] (PackedInt32Arrays as `bfar` has them). A copy whose chunk now has
## another count is not used (its entities changed since). One file a surface (FAR_FILE: FAR_MAGIC, FAR_VERSION,
## then var_to_bytes, Zstd as the regions), read when first asked for, written with flush_sync (quit, surface or
## save change) and on a worker every FAR_FLUSH_SEC while it changed.
const FAR_FILE := "far-icons.bin"
const FAR_MAGIC := "ZFAR"
const FAR_VERSION := 1
const FAR_FLUSH_SEC := 30.0
const FAR_MAX_CHUNKS := 20000
var _far := {}
var _far_loaded := false
var _far_dirty := false
var _far_timer := 0.0
var _far_task := -1


func far_get(c: Vector2i) -> Array:
	if not is_configured():
		return []
	_far_load()
	return _far.get(c, [])


func far_put(c: Vector2i, entry: Array) -> void:
	if not is_configured():
		return
	_far_load()
	if entry.is_empty():
		if _far.erase(c):
			_far_dirty = true
		return
	if _far.size() >= FAR_MAX_CHUNKS and not _far.has(c):
		return
	_far[c] = entry
	_far_dirty = true


func _far_path() -> String:
	return ProjectSettings.globalize_path(_surface_dir.path_join(FAR_FILE))


func _far_load() -> void:
	if _far_loaded:
		return
	_far_loaded = true
	_far = {}
	var path := _far_path()
	if not FileAccess.file_exists(path) or not SafeFile.is_whole_compressed(path):
		return
	var f := FileAccess.open_compressed(path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return
	var bytes := f.get_buffer(f.get_length())
	f.close()
	_far = far_decode(bytes)


static func far_encode(d: Dictionary) -> PackedByteArray:
	var out := FAR_MAGIC.to_ascii_buffer()
	var v := PackedByteArray()
	v.resize(4)
	v.encode_u32(0, FAR_VERSION)
	out.append_array(v)
	out.append_array(var_to_bytes(d))
	return out


## {} for anything but this version's file (an older format is dropped).
static func far_decode(bytes: PackedByteArray) -> Dictionary:
	if bytes.size() < 8 or bytes.slice(0, 4).get_string_from_ascii() != FAR_MAGIC or bytes.decode_u32(4) != FAR_VERSION:
		return {}
	var v: Variant = bytes_to_var(bytes.slice(8))
	return v if v is Dictionary else {}


func _far_wait() -> void:
	if _far_task >= 0:
		JobPool.task_finish(_far_task, "io")
		_far_task = -1


## Writes the far icons if they changed: now (sync) or on a worker.
func _far_write(sync: bool) -> void:
	_far_wait()
	if not _far_dirty or not is_configured() or replay_dir != "":
		return
	_far_dirty = false
	_far_timer = 0.0
	var dir := ProjectSettings.globalize_path(_surface_dir)
	var path := _far_path()
	var copy := _far.duplicate()  # (entries are replaced, never changed: a shallow copy is safe on a worker)
	var write := func() -> void:
		DirAccess.make_dir_recursive_absolute(dir)
		_write_region_file(path, far_encode(copy))
	if sync:
		write.call()
	else:
		_far_task = JobPool.task(write, JobPool.FAR, "far icons cache", null, "io")


func configure(save_id: String, surface_index: int, proto_hash: int, base_dir := "user://chunk-cache") -> void:
	wait_all()
	_far_wait()
	_far = {}
	_far_loaded = false
	_far_dirty = false
	_base_dir = base_dir
	_save_id = _sanitize_save_id(save_id)
	_surface_index = surface_index
	_proto_hash = proto_hash
	clear_memory()
	if not enabled or _save_id == "" or _surface_index < 0 or _proto_hash == 0 or _base_dir == "":
		_surface_dir = ""
		_configured = false
		return
	_surface_dir = _base_dir.path_join(_save_id).path_join("s%d" % _surface_index)
	if replay_dir != "":
		_surface_dir = replay_dir.path_join("s%d" % _surface_index)
	_configured = true
	_open_for = 0.0


func is_configured() -> bool:
	return _configured and enabled


func clear_memory() -> void:
	wait_reads()
	_snap_reset()
	_regions.clear()
	_loaded.clear()
	_dirty.clear()


func has_region_loaded(cx: int, cy: int) -> bool:
	return _loaded.has(region_of(cx, cy))


func get_loaded_chunk(cx: int, cy: int) -> Dictionary:
	var r := region_of(cx, cy)
	if not _loaded.has(r):
		return {}
	var reg: Dictionary = _regions.get(r, {})
	var got: Variant = reg.get(Vector2i(cx, cy))
	return got if got is Dictionary else {}


## Synchronously fetches a chunk, loading its region from disk if needed (tests or immediate paths).
func get_chunk_sync(cx: int, cy: int) -> Dictionary:
	if not is_configured():
		return {}
	var r := region_of(cx, cy)
	if not _loaded.has(r):
		load_region_sync(r.x, r.y)
	return get_loaded_chunk(cx, cy)


## Queues an asynchronous region read if the region isn't in memory or already reading.
func request_chunk(cx: int, cy: int) -> void:
	if not is_configured():
		return
	var r := region_of(cx, cy)
	if _loaded.has(r) or _read_jobs.has(r) or _read_jobs.size() >= MAX_READ_JOBS:
		return
	var abs_path := ProjectSettings.globalize_path(_region_path(r.x, r.y))
	if not FileAccess.file_exists(abs_path) or SafeDelete.is_link(abs_path):
		_loaded[r] = true
		return
	var res := ReadResult.new()
	res.rx = r.x
	res.ry = r.y
	res.proto_hash = _proto_hash
	res.abs_path = abs_path
	var task_fn := func() -> void:
		res.chunks = _read_region_file(res.abs_path, res.rx, res.ry, res.proto_hash)
		res.ok = true
	var tid := JobPool.task(task_fn, JobPool.NEAR, "chunk_disk_read", null, "io")
	_read_jobs[r] = [tid, res]


## Polls finished async read/write tasks and steps periodic background flushing.
## Returns array of Vector2i region coords newly loaded into memory this frame.
func poll(delta: float) -> Array[Vector2i]:
	var ready: Array[Vector2i] = []
	if _far_dirty:
		_far_timer += delta
		if _far_timer >= FAR_FLUSH_SEC and (_far_task < 0 or JobPool.task_done(_far_task, "io")):
			_far_write(false)
	for r: Vector2i in _read_jobs.keys():
		var entry: Array = _read_jobs[r]
		var tid := int(entry[0])
		if not JobPool.task_done(tid, "io"):
			continue
		JobPool.task_finish(tid, "io")
		_read_jobs.erase(r)
		var res: ReadResult = entry[1]
		_loaded[r] = true
		if not res.chunks.is_empty():
			var reg: Dictionary = _regions.get(r, {})
			if not _regions.has(r):
				_regions[r] = reg
			for ck: Vector2i in res.chunks:
				if not reg.has(ck):
					reg[ck] = res.chunks[ck]
			ready.append(r)
	if _write_task >= 0 and JobPool.task_done(_write_task, "io"):
		JobPool.task_finish(_write_task, "io")
		_write_task = -1
		var tf := Time.get_ticks_usec() if Probing.on else 0
		_write_state = null  # (flush_fine: its snapshots already let go on the worker)
		if tf > 0:
			Probing.add("dc_free", tf)
	_tidy_step(delta)
	if _snapping:
		flush_async()  # the snapshots' next slice
	elif is_configured():
		_flush_timer += delta
		if _flush_timer >= FLUSH_INTERVAL and _write_task < 0 and not _dirty.is_empty():
			_flush_timer = 0.0
			flush_async()
	return ready


func put_chunk(cx: int, cy: int, rv: int, n: int, tiles: PackedInt32Array, e: Variant, xi: PackedInt32Array, xt: String, xe: Array = []) -> void:
	if not is_configured() or tiles.size() != TILES_COUNT:
		return
	var r := region_of(cx, cy)
	var reg: Dictionary = _regions.get(r, {})
	if not _regions.has(r):
		_regions[r] = reg
	var key := Vector2i(cx, cy)
	var cur: Variant = reg.get(key)
	if cur is Dictionary and int((cur as Dictionary).get("rv", -1)) == rv and int((cur as Dictionary).get("n", -1)) == n:
		return
	reg[key] = {
		"cx": cx,
		"cy": cy,
		"rv": rv,
		"n": n,
		"saved": int(Time.get_unix_time_from_system()),
		"tiles": tiles,
		"e": e,
		"xi": xi,
		"xe": xe,
		"xt": xt,
	}
	_dirty[r] = true
	if not _loaded.has(r):
		request_chunk(cx, cy)


func update_counts(cx: int, cy: int, rv: int, n: int) -> void:
	if not is_configured():
		return
	var r := region_of(cx, cy)
	if not _loaded.has(r):
		return
	var reg: Dictionary = _regions.get(r, {})
	var cur: Variant = reg.get(Vector2i(cx, cy))
	if cur is Dictionary:
		var d := cur as Dictionary
		if int(d.get("rv", -1)) != rv or int(d.get("n", -1)) != n:
			d["rv"] = rv
			d["n"] = n
			d["saved"] = int(Time.get_unix_time_from_system())
			_dirty[r] = true


func load_region_sync(rx: int, ry: int) -> Dictionary:
	var r := Vector2i(rx, ry)
	_loaded[r] = true
	if not is_configured():
		return {}
	var abs_path := ProjectSettings.globalize_path(_region_path(rx, ry))
	if not FileAccess.file_exists(abs_path) or SafeDelete.is_link(abs_path):
		return {}
	var disk := _read_region_file(abs_path, rx, ry, _proto_hash)
	if disk.is_empty():
		return {}
	var reg: Dictionary = _regions.get(r, {})
	if not _regions.has(r):
		_regions[r] = reg
	for ck: Vector2i in disk:
		if not reg.has(ck):
			reg[ck] = disk[ck]
	return reg


func _prepare_write_items(sync_load := false) -> Array:
	if not is_configured() or _dirty.is_empty():
		return []
	var abs_dir := ProjectSettings.globalize_path(_surface_dir)
	if DirAccess.make_dir_recursive_absolute(abs_dir) != OK:
		return []
	var items: Array = []
	for r: Vector2i in _dirty.keys():
		if not _loaded.has(r):
			if not sync_load:
				request_chunk(r.x * REGION, r.y * REGION)
				continue
			load_region_sync(r.x, r.y)
		var reg: Dictionary = _regions.get(r, {})
		if reg.is_empty():
			_dirty.erase(r)
			continue
		var payload := _encode_region_bytes(r.x, r.y, _proto_hash, reg)
		if payload.is_empty():
			continue
		var abs_path := ProjectSettings.globalize_path(_region_path(r.x, r.y))
		items.append([abs_path, payload])
		_dirty.erase(r)
	return items


func _prepare_write_snapshots() -> Array:
	if not is_configured() or _dirty.is_empty():
		return []
	var snapshots: Array = []
	for r: Vector2i in _dirty.keys():
		if not _loaded.has(r):
			request_chunk(r.x * REGION, r.y * REGION)
			continue
		var reg: Dictionary = _regions.get(r, {})
		if reg.is_empty():
			_dirty.erase(r)
			continue
		var entries: Array = []
		for d_v: Variant in reg.values():
			if not (d_v is Dictionary):
				continue
			var d := d_v as Dictionary
			var snap := d.duplicate(false)
			var xe_v: Variant = snap.get("xe")
			if str(snap.get("xt", "")) == "" and xe_v is Array and not (xe_v as Array).is_empty():
				snap["xe"] = (xe_v as Array).duplicate(true)
			entries.append(snap)
		if entries.is_empty():
			_dirty.erase(r)
			continue
		var abs_path := ProjectSettings.globalize_path(_region_path(r.x, r.y))
		snapshots.append([abs_path, r.x, r.y, entries])
		_dirty.erase(r)
	return snapshots


## The snapshots' next slice of `usec`; true when every region the flush started with is copied.
func _snap_step(usec: int) -> bool:
	var t0 := Time.get_ticks_usec()
	snap_last = [0, 0]
	if flush_fine and not _snap_xe.is_empty():
		if not _snap_xe_step(t0, usec) or Time.get_ticks_usec() - t0 > usec:
			return false  # (one batch past the slice at most)
	var n := 0
	while true:
		if _snap_cur.is_empty():
			if _snap_ri >= _snap_regions.size():
				return true
			var r: Vector2i = _snap_regions[_snap_ri]
			_snap_ri += 1
			if not _dirty.has(r):
				continue
			if not _loaded.has(r):
				request_chunk(r.x * REGION, r.y * REGION)
				continue
			var reg0: Dictionary = _regions.get(r, {})
			_dirty.erase(r)  # a chunk put from here on dirties it again for the next flush
			if reg0.is_empty():
				continue
			_snap_cur = [r, reg0.keys(), 0, []]
		var r2: Vector2i = _snap_cur[0]
		var keys: Array = _snap_cur[1]
		var entries: Array = _snap_cur[3]
		var reg: Dictionary = _regions.get(r2, {})
		var i := int(_snap_cur[2])
		while i < keys.size():
			var d_v: Variant = reg.get(keys[i])
			i += 1
			n += 1
			snap_last[0] += 1
			if d_v is Dictionary:
				var snap := (d_v as Dictionary).duplicate(false)
				var xe_v: Variant = snap.get("xe")
				var copying := false
				if str(snap.get("xt", "")) == "" and xe_v is Array and not (xe_v as Array).is_empty():
					if flush_fine:
						# Its extras copied FLUSH_XE_BATCH at a time, the clock checked between batches; it joins the
						# entries once copied (_snap_xe_step).
						_snap_xe = [snap, xe_v, []]
						_snap_cur[2] = i
						if not _snap_xe_step(t0, usec):
							return false
						copying = true
					else:
						snap["xe"] = (xe_v as Array).duplicate(true)
				if not copying:
					entries.append(snap)
			if (flush_fine or (n & 7) == 0) and Time.get_ticks_usec() - t0 > usec:
				_snap_cur[2] = i
				return false
		if not entries.is_empty():
			_snap_out.append([ProjectSettings.globalize_path(_region_path(r2.x, r2.y)), r2.x, r2.y, entries])
		_snap_cur = []
	return true


## The chunk whose extras are part-way copied (_snap_xe) carried on; false when the slice ran out first. Done, it joins
## its region's entries. Each extra copied as Array.duplicate(true) copies it (a Dictionary or Array deep, else as is).
func _snap_xe_step(t0: int, usec: int) -> bool:
	var src: Array = _snap_xe[1]
	var out: Array = _snap_xe[2]
	var j := out.size()
	while j < src.size():
		var j0 := j
		var end := mini(j + FLUSH_XE_BATCH, src.size())
		while j < end:
			var v: Variant = src[j]
			if v is Dictionary:
				out.append((v as Dictionary).duplicate(true))
			elif v is Array:
				out.append((v as Array).duplicate(true))
			else:
				out.append(v)
			j += 1
		snap_last[1] += end - j0
		if j < src.size() and Time.get_ticks_usec() - t0 > usec:
			return false
	var snap: Dictionary = _snap_xe[0]
	snap["xe"] = out
	(_snap_cur[3] as Array).append(snap)
	_snap_xe = []
	return true


## A sliced flush given up (a sync flush, a new save): its regions dirty again.
func _snap_abort() -> void:
	if not _snapping:
		return
	for snap: Array in _snap_out:
		_dirty[Vector2i(int(snap[1]), int(snap[2]))] = true
	if not _snap_cur.is_empty():
		_dirty[_snap_cur[0]] = true
	_snap_reset()


func _snap_reset() -> void:
	_snap_xe = []
	_snapping = false
	_snap_regions = []
	_snap_ri = 0
	_snap_cur = []
	_snap_out = []


func flush_async() -> void:
	if _write_task >= 0 or not is_configured() or replay_dir != "":
		return
	var abs_dir := ProjectSettings.globalize_path(_surface_dir)
	var items: Array = []
	var snapshots: Array = []
	if async_encode and flush_sliced:
		if not _snapping:
			_snapping = true
			_snap_regions = _dirty.keys()
			_snap_ri = 0
			_snap_cur = []
			_snap_out = []
		var ts := Time.get_ticks_usec() if Probing.on else 0
		var done := _snap_step(FLUSH_SLICE_USEC)
		if ts > 0:
			Probing.add("dc_snap", ts)
		if not done:
			return
		snapshots = _snap_out
		_snap_reset()
	elif async_encode:
		var ts2 := Time.get_ticks_usec() if Probing.on else 0
		snapshots = _prepare_write_snapshots()
		if ts2 > 0:
			Probing.add("dc_snap", ts2)
	else:
		items = _prepare_write_items(false)
	if items.is_empty() and snapshots.is_empty():
		return
	var st := WriteResult.new()
	st.abs_dir = abs_dir
	st.proto_hash = _proto_hash
	st.items = items
	st.snapshots = snapshots
	_write_state = st
	var task_fn := func() -> void:
		if not st.snapshots.is_empty() and not SafeDelete.is_link(st.abs_dir):
			if DirAccess.make_dir_recursive_absolute(st.abs_dir) == OK:
				for snap: Array in st.snapshots:
					var payload := _encode_region_entries(int(snap[1]), int(snap[2]), st.proto_hash, snap[3] as Array)
					if not payload.is_empty() and _write_region_file(str(snap[0]), payload):
						st.written += 1
		for item: Array in st.items:
			if _write_region_file(str(item[0]), item[1] as PackedByteArray):
				st.written += 1
		if st.free_here:
			st.snapshots = []  # the copies let go here, not on the main thread (poll's _write_state = null)
			st.items = []
	st.free_here = flush_fine
	snapshots = []
	items = []
	_write_task = JobPool.task(task_fn, JobPool.FAR, "chunk_disk_write", null, "io")


## What isn't on disk yet written here and now; only that, no tidying: closing the program waits for it.
func flush_sync() -> int:
	wait_writes()
	_snap_abort()
	if not is_configured() or replay_dir != "":
		return 0
	_far_write(true)
	var items := _prepare_write_items(true)
	var written := 0
	for item: Array in items:
		if _write_region_file(str(item[0]), item[1] as PackedByteArray):
			written += 1
	return written


func wait_reads() -> void:
	for r: Vector2i in _read_jobs.keys():
		var entry: Array = _read_jobs[r]
		JobPool.let_go(int(entry[0]))  # (closing: one still queued isn't read at all)
		_loaded[r] = true
	_read_jobs.clear()


func wait_writes() -> void:
	if _write_task >= 0:
		JobPool.task_finish(_write_task, "io")
		_write_task = -1
		_write_state = null


func wait_all() -> void:
	wait_reads()
	wait_writes()
	_far_wait()


func clear_disk() -> void:
	wait_all()
	if _tidy != null:
		_tidy.stop()
		_tidy = null
	_tidied.erase(ProjectSettings.globalize_path(_base_dir))
	_far = {}
	_far_dirty = false
	_snap_reset()
	_regions.clear()
	_loaded.clear()
	_dirty.clear()
	if _base_dir == "":
		return
	var abs_base := ProjectSettings.globalize_path(_base_dir)
	if DirAccess.dir_exists_absolute(abs_base) and not SafeDelete.is_link(abs_base):
		SafeDelete.remove_tree(abs_base)


## The tidying's turn: started when due, carried on a slice a frame.
func _tidy_step(delta: float) -> void:
	if _tidy != null:
		if _tidy.poll():
			_tidied[_tidy.get_meta("base")] = [_tidy.total, _tidy.get_meta("written")]
			_tidy = null
		return
	_open_for += delta
	if _open_for < FLUSH_INTERVAL or not is_configured() or max_bytes <= 0 or replay_dir != "":
		return
	_open_for = 0.0
	var base := ProjectSettings.globalize_path(_base_dir)
	var last: Array = _tidied.get(base, [])
	if not last.is_empty() and int(last[0]) + _written_bytes - int(last[1]) <= max_bytes:
		return
	if not DirAccess.dir_exists_absolute(base) or SafeDelete.is_link(base):
		return
	# (some room made, or a full cache would be tidied again after every write)
	_tidy = CacheTidy.new(base, ".zchk", max_bytes - max_bytes / 20)
	_tidy.set_meta("base", base)
	_tidy.set_meta("written", _written_bytes)
	_tidy.start()


static func prune_disk_dir(abs_base: String, limit_bytes: int) -> int:
	if abs_base == "" or limit_bytes <= 0 or not DirAccess.dir_exists_absolute(abs_base) or SafeDelete.is_link(abs_base):
		return 0
	var tidy := CacheTidy.new(abs_base, ".zchk", limit_bytes)
	CacheTidy.whole(tidy)
	return tidy.freed


func _region_path(rx: int, ry: int) -> String:
	return _surface_dir.path_join("r_%d_%d.zchk" % [rx, ry])


static func _write_region_file(abs_path: String, payload: PackedByteArray) -> bool:
	var nat := _ensure_native()
	if nat == null:
		return false
	var framed: PackedByteArray = nat.call("compress_gcpf", payload)
	if framed.is_empty():
		return false
	_disk_native_mutex.lock()
	_written_bytes += framed.size()
	_disk_native_mutex.unlock()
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


static func _read_region_file(abs_path: String, expected_rx: int, expected_ry: int, expected_hash: int) -> Dictionary:
	JobCrumbs.at("reading " + abs_path.get_file())
	JobCrumbs.disk()
	var raw := FileAccess.open(abs_path, FileAccess.READ)
	if raw == null:
		return {}
	var rlen := raw.get_length()
	if rlen < 20:
		raw.close()
		return {}
	var bytes := raw.get_buffer(rlen)
	var ferr := raw.get_error()
	raw.close()
	if (ferr != OK and ferr != ERR_FILE_EOF) or bytes.size() != rlen:
		return {}
	var nat := _ensure_native()
	if nat == null:
		return {}
	if replay_dir != "":  # (the recording's client may have been of another copy version, and its names' hash another build's)
		bytes = nat.call("decompress_gcpf", bytes, HEADER_BYTES, MAX_REGION_UNCOMPRESSED)
		if bytes.size() < HEADER_BYTES or bytes.slice(0, 4).get_string_from_ascii() != MAGIC:
			return {}
		bytes.encode_u16(4, VERSION)
		bytes.encode_s64(14, expected_hash)
		return nat.call("decode_zchk", bytes, expected_rx, expected_ry, expected_hash, false)
	return nat.call("decode_zchk", bytes, expected_rx, expected_ry, expected_hash, true)


static func _decode_region_bytes(bytes: PackedByteArray, expected_rx: int, expected_ry: int, expected_hash: int) -> Dictionary:
	var nat := _ensure_native()
	if nat == null:
		return {}
	return nat.call("decode_zchk", bytes, expected_rx, expected_ry, expected_hash, false)


static func _encode_region_bytes(rx: int, ry: int, proto_hash: int, reg: Dictionary) -> PackedByteArray:
	return _encode_region_entries(rx, ry, proto_hash, reg.values())


static func _encode_region_entries(rx: int, ry: int, proto_hash: int, raw_entries: Array) -> PackedByteArray:
	var nat := _ensure_native()
	if nat == null:
		return PackedByteArray()
	return nat.call("encode_zchk", rx, ry, proto_hash, raw_entries, false)
