extends RefCounted
## Keeps a disk cache under its size: the oldest files of all saves together go first (chunk_disk_cache.gd's .zchk,
## lod_cache.gd's .zlod). Housekeeping, so nobody waits for it: it runs on a job thread in slices of SLICE_MSEC, models and
## the like in between, and stops at once when the program closes; the next session does it then.
##
## Looking at every file means opening it, and thousands of them cold take a hard disk 10 to 20 ms each: closing Zenith
## stood still for that long. So what each folder holds is kept in INDEX beside the folders, and a folder whose date hasn't
## changed since (a file made, renamed or removed in it changes it) isn't read again: one look a folder, not one a file.

const JobPool := preload("res://scripts/world/job_pool.gd")
const JobCrumbs := preload("res://scripts/debug/job_crumbs.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")
const Workers := preload("res://scripts/world/workers.gd")

const INDEX := "tidy-index.bin"
const VERSION := 1
const SLICE_MSEC := 50
const SAY_MSEC := 250  # a tidying that took this long gets a line in the log
## Dates are whole seconds: a folder changed this shortly before it was read may have changed again since.
const DATE_SLACK_SEC := 2

var limit := 0
var finished := false
var freed := 0
var removed: Array = []  # paths deleted
var total := 0  # bytes left once finished
var files := 0  # and files
var folders_read := 0  # folders whose files were looked at one by one (tests)
var msec := 0  # what it took, slices only
var task := -1
var _base := ""
var _ext := ""
var _known := {}  # the index: folder ("" the base) -> [its date, names, sizes, dates, the folders in it]
var _now := {}  # the same, made by this look
var _left: Array = []  # folders still to look at
var _begun := false
var _stop := false


func _init(abs_base: String, ext: String, max_bytes: int) -> void:
	_base = abs_base
	_ext = ext
	limit = max_bytes
	_left = [""]


## All of it here and now.
static func whole(tidy: Object) -> Object:
	while not bool(tidy.get("finished")) and not Workers.quitting:
		tidy.call("run")
	return tidy


func start() -> void:
	if task < 0 and not finished:
		task = JobPool.task(run, JobPool.FAR, "tidying " + _base.get_file(), self, "io")


## Main thread, each frame: the next slice asked for; true once all is done.
func poll() -> bool:
	if task >= 0:
		if not JobPool.task_done(task, "io"):
			return false
		JobPool.task_finish(task, "io")
		task = -1
	if not finished:
		start()
	elif msec >= SAY_MSEC:
		print("[%s] tidied in the background in %d ms: %d files, %d MB, %d folders read, %d files removed" % [
			_base.get_file(), msec, files, total >> 20, folders_read, removed.size()])
	return finished


## No slice runs after this; what is left isn't done.
func stop() -> void:
	_stop = true
	if task >= 0:
		JobPool.task_finish(task, "io")
		task = -1


## The next slice, on a job thread (or here: whole()).
func run() -> void:
	var t0 := Time.get_ticks_msec()
	if not _begun:
		_begun = true
		_read_index()
	while not _left.is_empty() and not _stop and not Workers.quitting:
		_look(str(_left.pop_back()))
		if Time.get_ticks_msec() - t0 >= SLICE_MSEC:
			break
	if _left.is_empty() and not finished and not _stop and not Workers.quitting:
		_remove_oldest()
	msec += Time.get_ticks_msec() - t0


func _path(folder: String) -> String:
	return _base.path_join(folder) if folder != "" else _base


func _look(folder: String) -> void:
	var path := _path(folder)
	JobCrumbs.at("looking at " + folder)
	JobCrumbs.disk()
	if SafeDelete.is_link(path):
		return
	var date := FileAccess.get_modified_time(path)
	var entry: Array = _known.get(folder, [])
	if entry.is_empty() or int(entry[0]) != date or date == 0:
		entry = _read_folder(path, date)
		if entry.is_empty():
			return
	_now[folder] = entry
	for sub: String in entry[4]:
		_left.append(folder.path_join(sub) if folder != "" else sub)


## The folder's entry for the index; [] when it can't be read or the program closes meanwhile.
func _read_folder(path: String, date: int) -> Array:
	var dir := DirAccess.open(path)
	if dir == null:
		return []
	folders_read += 1
	var looked_at := int(Time.get_unix_time_from_system())
	var names := PackedStringArray()
	var sizes := PackedInt64Array()
	var dates := PackedInt64Array()
	var subs := PackedStringArray()
	for sub: String in dir.get_directories():
		if not dir.is_link(sub):
			subs.append(sub)
	for name: String in dir.get_files():
		if _stop or Workers.quitting:
			return []
		if not name.ends_with(_ext) or dir.is_link(name):
			continue
		JobCrumbs.disk()
		var file := path.path_join(name)
		names.append(name)
		sizes.append(maxi(0, FileAccess.get_size(file)))
		dates.append(FileAccess.get_modified_time(file))
	return [date if looked_at - date > DATE_SLACK_SEC else 0, names, sizes, dates, subs]


func _remove_oldest() -> void:
	JobCrumbs.at("removing the oldest")
	var all: Array = []  # [date, size, path, folder]
	for folder: String in _now:
		var entry: Array = _now[folder]
		for i in (entry[1] as PackedStringArray).size():
			all.append([entry[3][i], entry[2][i], _path(folder).path_join(entry[1][i]), folder])
			total += int(entry[2][i])
	files = all.size()
	if total > limit and limit > 0:
		var older := func(a: Array, b: Array) -> bool:
			return int(a[0]) < int(b[0]) if int(a[0]) != int(b[0]) else str(a[2]) < str(b[2])
		all.sort_custom(older)
		for file: Array in all:
			if total <= limit or _stop or Workers.quitting:
				break
			(_now[file[3]] as Array)[0] = 0  # read again next time
			if FileAccess.get_modified_time(str(file[2])) != int(file[0]):
				continue  # written again since it was looked at: not old any more
			if DirAccess.remove_absolute(str(file[2])) == OK:
				freed += int(file[1])
				total -= int(file[1])
				files -= 1
				removed.append(file[2])
	_write_index()
	finished = true


func _read_index() -> void:
	if not SafeFile.is_whole_compressed(_base.path_join(INDEX)):
		return
	var f := FileAccess.open_compressed(_base.path_join(INDEX), FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return
	var v: Variant = f.get_var()
	f.close()
	if not (v is Dictionary and int((v as Dictionary).get("version", 0)) == VERSION and (v as Dictionary).get("folders") is Dictionary):
		return
	var folders: Dictionary = v["folders"]
	for folder: Variant in folders:
		var e: Variant = folders[folder]
		if folder is String and e is Array and (e as Array).size() == 5 and e[1] is PackedStringArray and e[2] is PackedInt64Array \
				and e[3] is PackedInt64Array and e[4] is PackedStringArray and e[1].size() == e[2].size() and e[1].size() == e[3].size():
			_known[folder] = e


## Written whole beside it first; without one the next look reads every folder, no more. The base's own date changes with
## it, so its entry is never trusted: it holds only the saves' folders.
func _write_index() -> void:
	if _now.is_empty():
		return
	(_now[""] as Array)[0] = 0
	var path := _base.path_join(INDEX)
	var tmp := "%s.tmp.%d" % [path, OS.get_process_id()]
	var f := FileAccess.open_compressed(tmp, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return
	f.store_var({"version": VERSION, "folders": _now})
	var ok := f.get_error() == OK
	f.close()
	if not ok or not SafeFile.is_whole_compressed(tmp) or DirAccess.rename_absolute(tmp, path) != OK:
		DirAccess.remove_absolute(tmp)
