extends RefCounted
## Far chunks' merged meshes kept (walk-stutter task 8, `--far-merge-cache`), as Distant Horizon keeps its region
## meshes (lod_cache.gd): a chunk coming near keeps its merged mesh here instead of letting it go, and going far
## again unchanged shows it with no gather, bake or merge (far_chunks.gd); a chunk gathered again whose merge
## would come out the same (the same key: its models' bakes and their places) takes the kept mesh, or the
## mesh's arrays from a Zstd file of its own on disk, read on the job pool's FAR lane.
##
## Memory: an LRU of ArrayMeshes by key, oldest dropped first past MAX_BYTES (`--far-merge-cache-mb=<n>`,
## default 192) or MAX_COUNT entries (`--far-merge-cache-count=<n>`, default 1024). Emptied whenever what a merge
## looks like can change for every chunk (`check_global`: pack choices, quality, packs' shading, far trees...).
## Disk: `user://far-merge-cache/<save>/s<surface>-<proto hash>/<cx>_<cy>_<key>.zfm`, one file a chunk (its
## newest merge), the key in the name so no file is opened to know it is stale; written and read on the job
## pool; a file that fails its checks is removed and the chunk merged afresh; past DISK_MAX_BYTES
## (`--far-merge-disk-mb=<n>`, default 512) the oldest files go when the folder is first listed.

const Switches := preload("res://scripts/switches.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const FreeLater := preload("res://scripts/world/free_later.gd")
const LodCache := preload("res://scripts/world/lod_cache.gd")

const MAGIC := "ZFMC"
## 1: the 13 arrays of far_chunks.gd Merge._finish (keep_arrays) as var_to_bytes, after the key and their MD5.
const VERSION := 1
const EXT := ".zfm"
const MAX_FILE_BYTES := 64 * 1024 * 1024
## Each array's type, in Merge.arrays' order: [verts, colors, indices] for solid, nature, low ground; crown
## [verts, colors, uvs, indices].
const TYPES := [TYPE_PACKED_VECTOR3_ARRAY, TYPE_PACKED_COLOR_ARRAY, TYPE_PACKED_INT32_ARRAY,
	TYPE_PACKED_VECTOR3_ARRAY, TYPE_PACKED_COLOR_ARRAY, TYPE_PACKED_INT32_ARRAY,
	TYPE_PACKED_VECTOR3_ARRAY, TYPE_PACKED_COLOR_ARRAY, TYPE_PACKED_INT32_ARRAY,
	TYPE_PACKED_VECTOR3_ARRAY, TYPE_PACKED_COLOR_ARRAY, TYPE_PACKED_VECTOR2_ARRAY, TYPE_PACKED_INT32_ARRAY]

## `off`: as before (merged meshes let go). `memory` (default): kept in memory only. `disk`: memory and disk.
static var mode := Switches.value("--far-merge-cache", "memory")
static var max_bytes := _mb_arg("--far-merge-cache-mb=", 192)
static var max_count := _int_arg("--far-merge-cache-count=", 1024)
static var disk_max_bytes := _mb_arg("--far-merge-disk-mb=", 512)


static func _int_arg(prefix: String, fallback: int) -> int:
	for a in Switches.args():
		if a.begins_with(prefix):
			return maxi(int(a.substr(prefix.length())), 0)
	return fallback


static func _mb_arg(prefix: String, fallback: int) -> int:
	return _int_arg(prefix, fallback) * 1024 * 1024


## --cache-free-later=off: evicted meshes are dropped on the spot, as before.
static var free_later_on := Switches.on("--cache-free-later")


static func on() -> bool:
	return mode == "memory" or mode == "disk"


static func disk_on() -> bool:
	return mode == "disk"


## A merged mesh kept: what far_chunks.gd's State takes from a merge's install.
class Entry:
	var key := ""
	var mesh: ArrayMesh
	var triangles := 0
	var counts := {}
	var placeholders := false
	var bytes := 0
	var aabb := AABB()


var _mem := {}  # key -> Entry, least recently used first
var bytes := 0
var _global: Array = []
## Counters (tests, the bench): entries let go past the caps, files that failed their checks.
var evicted := 0
var disk_bad := 0
var disk_writes := 0
## Tests: the arrays of every write, by chunk.
var remember_writes := false
var written := {}

var _dir := ""  # absolute folder, "" with no disk cache
var _conf: Array = []
var _index := {}  # Vector2i -> key of its file on disk
var _listing := -1  # job id of the folder's listing
var _list_job: ListJob = null
var _jobs: Array = []  # write/remove job ids, finished once done


## Everything kept let go when `g` (what every merge's look depends on) changed.
func check_global(g: Array) -> void:
	if g != _global:
		if not _global.is_empty():
			clear()
		_global = g


func clear() -> void:
	if free_later_on:
		for k: String in _mem:
			FreeLater.resource((_mem[k] as Entry).mesh)
	_mem.clear()
	bytes = 0


func size() -> int:
	return _mem.size()


func has(key: String) -> bool:
	return key != "" and _mem.has(key)


## The kept entry for `key` (made the newest), or null.
func take(key: String) -> Entry:
	if key == "" or not _mem.has(key):
		return null
	var e: Entry = _mem[key]
	_mem.erase(key)
	_mem[key] = e
	return e


func put(e: Entry) -> void:
	if e.key == "" or max_count <= 0 or max_bytes <= 0:
		return
	if _mem.has(e.key):
		bytes -= (_mem[e.key] as Entry).bytes
		_mem.erase(e.key)
	_mem[e.key] = e
	bytes += e.bytes
	while not _mem.is_empty() and (_mem.size() > max_count or bytes > max_bytes):
		var oldest := ""
		if free_later_on:
			for k: String in _mem:  # the first key: O(1), not a copy of all of them
				oldest = k
				break
		else:
			oldest = _mem.keys()[0]
		var old: Entry = _mem[oldest]
		bytes -= old.bytes
		_mem.erase(oldest)
		if free_later_on:
			FreeLater.resource(old.mesh)  # its buffers go in a later frame's slice (the mesh lives on while a chunk still draws it)
		evicted += 1


## Bytes a merge's mesh holds, near enough: compressed vertices (position, colour) and 32-bit indices.
static func mesh_bytes(vertices: int, triangles: int) -> int:
	return vertices * 16 + triangles * 12 + 256


# --- Disk ----------------------------------------------------------------------------------------------

## Folder for this save's surface and prototypes (nothing changes for the same three); listed on a job.
func configure(save_id: String, surface_index: int, proto_hash: int, base_dir := "user://far-merge-cache") -> void:
	var conf := [save_id, surface_index, proto_hash, base_dir]
	if conf == _conf:
		return
	finish_all()
	_conf = conf
	_index = {}
	if save_id == "" or surface_index < 0 or proto_hash == 0:
		_dir = ""
		return
	var dir := ProjectSettings.globalize_path(base_dir).path_join(LodCache._sanitize_save_id(save_id)) \
		.path_join("s%d-%x" % [surface_index, proto_hash & 0xffffffff])
	_dir = dir
	_list_job = ListJob.new()
	_list_job.dir = dir
	_list_job.max_bytes = disk_max_bytes
	_listing = JobPool.submit(_list_job.run, JobPool.FAR, "far merge cache list", _list_job)


func disk_ready() -> bool:
	return _dir != "" and _listing < 0


func disk_has(c: Vector2i, key: String) -> bool:
	return disk_ready() and key != "" and str(_index.get(c, "")) == key


func path_for(c: Vector2i, key: String) -> String:
	return _dir.path_join("%d_%d_%s%s" % [c.x, c.y, key, EXT])


## A merge's arrays to its chunk's file (the chunk's older file removed), on the job pool.
func write(c: Vector2i, key: String, arrays: Array) -> void:
	if not disk_ready() or key == "" or arrays.size() != TYPES.size():
		return
	var job := WriteJob.new()
	job.dir = _dir
	job.path = path_for(c, key)
	var old: String = str(_index.get(c, ""))
	if old != "" and old != key:
		job.old_path = path_for(c, old)
	job.key = key
	job.arrays = arrays
	if remember_writes:
		written[c] = arrays
	_index[c] = key
	disk_writes += 1
	_jobs.append(JobPool.submit(job.run, JobPool.FAR, "far merge cache write", job))


## A file that failed its checks (or a stale one): out of the index and off the disk.
func drop_file(c: Vector2i, key: String) -> void:
	if str(_index.get(c, "")) == key:
		_index.erase(c)
	if _dir == "":
		return
	var job := WriteJob.new()
	job.old_path = path_for(c, key)
	_jobs.append(JobPool.submit(job.run, JobPool.FAR, "far merge cache drop", job))


## Done jobs let go (main thread), the folder's listing taken in.
func poll() -> void:
	if _listing >= 0 and JobPool.is_done(_listing):
		JobPool.finish(_listing)
		_listing = -1
		if _list_job != null and _list_job.dir == _dir:
			var found := _list_job.found
			for c: Vector2i in _index:
				found[c] = _index[c]  # written since the listing began
			_index = found
		_list_job = null
	var i := 0
	while i < _jobs.size():
		if JobPool.is_done(_jobs[i]):
			JobPool.finish(_jobs[i])
			_jobs.remove_at(i)
		else:
			i += 1


## Every disk job waited for (leaving the world, tests).
func finish_all() -> void:
	if _listing >= 0:
		JobPool.finish(_listing)
		_listing = -1
		if _list_job != null and _list_job.dir == _dir:
			var found := _list_job.found
			for c: Vector2i in _index:
				found[c] = _index[c]
			_index = found
		_list_job = null
	for id: int in _jobs:
		JobPool.finish(id)
	_jobs.clear()


## The file format (static, so jobs use it without the cache).
class Codec:
	static func encode(key: String, arrays: Array) -> PackedByteArray:
		var buf := StreamPeerBuffer.new()
		buf.big_endian = false
		buf.put_data(MAGIC.to_ascii_buffer())
		buf.put_u16(VERSION)
		var kb := key.to_ascii_buffer()
		buf.put_u16(kb.size())
		buf.put_data(kb)
		var body := var_to_bytes(arrays)
		buf.put_u32(body.size())
		buf.put_data(_md5(body))
		buf.put_data(body)
		return buf.data_array

	static func _md5(data: PackedByteArray) -> PackedByteArray:
		var ctx := HashingContext.new()
		ctx.start(HashingContext.HASH_MD5)
		ctx.update(data)
		return ctx.finish()


	## The 13 arrays from `payload` if it is a whole, sound file for `key`; [] otherwise.
	static func decode(payload: PackedByteArray, key: String) -> Array:
		if payload.size() < 12 or payload.slice(0, 4).get_string_from_ascii() != MAGIC:
			return []
		var buf := StreamPeerBuffer.new()
		buf.big_endian = false
		buf.data_array = payload
		buf.seek(4)
		if buf.get_u16() != VERSION:
			return []
		var kl := buf.get_u16()
		if kl > 64 or buf.get_position() + kl + 4 > payload.size():
			return []
		if buf.get_data(kl)[1].get_string_from_ascii() != key:
			return []
		var bl := buf.get_u32()
		if buf.get_position() + 16 + bl != payload.size():
			return []
		var sum: PackedByteArray = buf.get_data(16)[1]
		var body := payload.slice(buf.get_position())
		# The body's MD5 as written: a damaged file is never decoded (nor its indices trusted).
		if _md5(body) != sum:
			return []
		var v: Variant = bytes_to_var(body)
		if not (v is Array) or (v as Array).size() != TYPES.size():
			return []
		var arrays: Array = v
		for i in TYPES.size():
			if typeof(arrays[i]) != TYPES[i]:
				return []
		# Each surface's arrays agree in size (the indices were the merge's own: the MD5 above holds them).
		for s: Array in [[0, 1, 2], [3, 4, 5], [6, 7, 8], [9, 10, 12]]:
			var n: int = (arrays[s[0]] as PackedVector3Array).size()
			if (arrays[s[1]] as PackedColorArray).size() != n or (arrays[s[2]] as PackedInt32Array).size() % 3 != 0:
				return []
		if (arrays[11] as PackedVector2Array).size() != (arrays[9] as PackedVector3Array).size():
			return []
		return arrays


	## A file's arrays for `key` ([] when missing, foreign, truncated or not ours).
	static func read_arrays(path: String, key: String) -> Array:
		if path == "" or not FileAccess.file_exists(path) or SafeDelete.is_link(path):
			return []
		var raw := FileAccess.open(path, FileAccess.READ)
		if raw == null:
			return []
		var rlen := raw.get_length()
		var hdr := raw.get_buffer(16) if rlen >= 16 else PackedByteArray()
		raw.close()
		# Godot's compressed file header ("GCPF", mode, block size, whole size): checked before it is opened.
		if rlen < 16 or hdr.slice(0, 4) != PackedByteArray([0x47, 0x43, 0x50, 0x46]):
			return []
		var unc := hdr.decode_u32(12)
		if unc < 12 or unc > MAX_FILE_BYTES:
			return []
		if not SafeFile.is_whole_compressed(path):
			return []
		var f := FileAccess.open_compressed(path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
		if f == null:
			return []
		var payload := f.get_buffer(f.get_length())
		var err := f.get_error()
		f.close()
		if err != OK and err != ERR_FILE_EOF:
			return []
		return decode(payload, key)


## Lists the folder: chunk -> key of its file; removes leftovers (.tmp, older keys of a chunk) and the oldest
## files past `max_bytes`.
class ListJob:
	var dir := ""
	var max_bytes := 0
	var found := {}

	func run() -> void:
		var d := DirAccess.open(dir)
		if d == null:
			return
		var files: Array = []  # [modified, size, name, coord, key]
		d.list_dir_begin()
		var name := d.get_next()
		while name != "":
			if not d.current_is_dir():
				var path := dir.path_join(name)
				if not name.ends_with(EXT):
					if name.contains(".tmp.") and not SafeDelete.is_link(path):
						DirAccess.remove_absolute(path)
				else:
					var parts := name.trim_suffix(EXT).split("_")
					if parts.size() == 3 and parts[0].is_valid_int() and parts[1].is_valid_int():
						var f := FileAccess.open(path, FileAccess.READ)
						var size := f.get_length() if f != null else 0
						if f != null:
							f.close()
						files.append([FileAccess.get_modified_time(path), size, name, Vector2i(int(parts[0]), int(parts[1])), parts[2]])
			name = d.get_next()
		d.list_dir_end()
		files.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) > int(b[0]))  # newest first
		var total := 0
		for f: Array in files:
			var path := dir.path_join(str(f[2]))
			var c: Vector2i = f[3]
			total += int(f[1])
			if found.has(c) or (max_bytes > 0 and total > max_bytes):
				if not SafeDelete.is_link(path):
					DirAccess.remove_absolute(path)
				continue
			found[c] = str(f[4])


## Writes one chunk's file (and/or removes its older one).
class WriteJob:
	var dir := ""
	var path := ""
	var old_path := ""
	var key := ""
	var arrays: Array = []

	func run() -> void:
		if path != "" and DirAccess.make_dir_recursive_absolute(dir) == OK:
			LodCache.WriteJob.write_file(path, Codec.encode(key, arrays))
		arrays = []
		if old_path != "" and FileAccess.file_exists(old_path) and not SafeDelete.is_link(old_path):
			DirAccess.remove_absolute(old_path)
