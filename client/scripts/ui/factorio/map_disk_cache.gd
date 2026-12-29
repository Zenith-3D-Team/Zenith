extends RefCounted
## Persistent disk cache for explored map/minimap page images, chunk stamps/resolutions, and
## clustered resource patch cell summaries under `user://map-cache/<save_id>/s<si>/`.
## Gated by `--map-disk-cache=off`.

const SafeFile := preload("res://scripts/util/safe_file.gd")
const SafeDelete := preload("res://scripts/safe_delete.gd")
const Switches := preload("res://scripts/switches.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")

const ROOT_DIR := "user://map-cache"
const CACHE_VERSION := 1
const PAGE_SIDE_PX := 256  # MapCache.PAGE (16) * MapCache.CHUNK_PX (16)
const PAGE_BYTES := PAGE_SIDE_PX * PAGE_SIDE_PX * 4
const MAX_SAVES := 16

static var async_flush := Switches.on("--map-disk-async")

var enabled := true
var base_dir := ROOT_DIR
var save_id := ""
var raw_save_id := ""
var graphics_fp := ""

var _dirty_pages := {}  # si -> {Vector2i: true}
var _dirty_meta := {}   # si -> true
var _write_job := -1
var _write_holder: Array = []


static func sanitize_save_id(raw_id: String) -> String:
	var clean := ""
	for i in raw_id.length():
		var code := raw_id.unicode_at(i)
		var is_alnum := (code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
		if is_alnum or code == 45 or code == 95:
			clean += raw_id.substr(i, 1)
		else:
			clean += "_"
	clean = clean.strip_edges()
	if clean.length() > 64:
		clean = clean.substr(0, 64)
	return clean


static func is_enabled() -> bool:
	return Switches.on("--map-disk-cache")


func configure(sid: String, _si: int = 0, gf := "", root := ROOT_DIR) -> void:
	wait_async()
	enabled = is_enabled()
	raw_save_id = sid
	save_id = sanitize_save_id(sid)
	graphics_fp = gf
	base_dir = root
	_dirty_pages.clear()
	_dirty_meta.clear()
	if not enabled or save_id == "" or base_dir == "":
		return
	var save_dir := base_dir.path_join(save_id)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(save_dir))
	_prune_old_saves()


func is_active() -> bool:
	return enabled and save_id != "" and base_dir != ""


func surface_dir(si: int) -> String:
	if not is_active() or si <= 0:
		return ""
	return base_dir.path_join(save_id).path_join("s%d" % si)


func mark_page_dirty(si: int, page_at: Vector2i) -> void:
	if not is_active() or si <= 0:
		return
	var set_map: Dictionary = _dirty_pages.get(si, {})
	set_map[page_at] = true
	_dirty_pages[si] = set_map


func mark_meta_dirty(si: int) -> void:
	if not is_active() or si <= 0:
		return
	_dirty_meta[si] = true


func has_dirty() -> bool:
	if not _dirty_meta.is_empty():
		return true
	for si in _dirty_pages:
		var set_map: Dictionary = _dirty_pages[si]
		if not set_map.is_empty():
			return true
	return false


func load_surface(si: int, surface_name := "") -> Dictionary:
	wait_async()
	var out: Dictionary = {
		"pages": {},
		"stamps": {},
		"stamp_res": {},
		"res_cells": {},
	}
	var sdir := surface_dir(si)
	if sdir == "":
		return out
	var abs_dir := ProjectSettings.globalize_path(sdir)
	if not DirAccess.dir_exists_absolute(abs_dir):
		return out
	var index_path := abs_dir.path_join("index.bin")
	var meta_v: Variant = _read_zstd(index_path)
	if not (meta_v is Dictionary):
		return out
	var meta: Dictionary = meta_v
	if int(meta.get("v", 0)) != CACHE_VERSION:
		return out
	if int(meta.get("si", 0)) != si:
		return out
	var saved_sn := str(meta.get("sn", ""))
	if surface_name != "" and saved_sn != "" and saved_sn != surface_name:
		return out
	var saved_gf := str(meta.get("gf", ""))
	if graphics_fp != "" and saved_gf != "" and saved_gf != graphics_fp:
		return out
	var stamps_out: Dictionary = out["stamps"]
	var res_out: Dictionary = out["stamp_res"]
	var chunks_v: Variant = meta.get("chunks", {})
	if chunks_v is Dictionary:
		var chunks_dict: Dictionary = chunks_v
		for key_v in chunks_dict:
			var c := _parse_chunk_key(key_v)
			var val: Variant = chunks_dict[key_v]
			if c.x == 0x7fffffff or not (val is Array):
				continue
			var arr: Array = val
			if arr.size() >= 2:
				stamps_out[c] = int(arr[0])
				res_out[c] = int(arr[1])
	var rc_out: Dictionary = out["res_cells"]
	var rc_v: Variant = meta.get("rc", {})
	if rc_v is Dictionary:
		var rc_dict: Dictionary = rc_v
		for key_v in rc_dict:
			var c := _parse_chunk_key(key_v)
			var cells_v: Variant = rc_dict[key_v]
			if c.x == 0x7fffffff or not (cells_v is Array):
				continue
			var cells: Array = (cells_v as Array).duplicate(true)
			if not cells.is_empty():
				rc_out[c] = cells
	var pages_out: Dictionary = out["pages"]
	var page_keys_v: Variant = meta.get("pages", [])
	if page_keys_v is Array:
		var page_keys: Array = page_keys_v
		for pk_v in page_keys:
			var page_at := _parse_chunk_key(pk_v)
			if page_at.x == 0x7fffffff:
				continue
			var ppath := abs_dir.path_join(_page_filename(page_at))
			var pdata_v: Variant = _read_zstd(ppath)
			if pdata_v is PackedByteArray:
				var pbytes: PackedByteArray = pdata_v
				if pbytes.size() == PAGE_BYTES:
					pages_out[page_at] = pbytes
	return out


func poll_async() -> void:
	if _write_job < 0:
		return
	if not JobPool.task_done(_write_job, "io"):
		return
	JobPool.task_finish(_write_job, "io")
	_write_job = -1
	_write_holder.clear()


func wait_async() -> void:
	if _write_job < 0:
		return
	JobPool.task_finish(_write_job, "io")
	_write_job = -1
	_write_holder.clear()


func is_writing_async() -> bool:
	poll_async()
	return _write_job >= 0


static func _extract_page_bytes(page_v: Variant) -> PackedByteArray:
	if not (page_v is Array):
		return PackedByteArray()
	var page_arr: Array = page_v
	if page_arr.size() >= 3 and page_arr[2] is PackedByteArray and (page_arr[2] as PackedByteArray).size() == PAGE_BYTES:
		return page_arr[2]
	if page_arr.size() >= 1 and page_arr[0] is Image:
		var img: Image = page_arr[0]
		if img.get_width() == PAGE_SIDE_PX and img.get_height() == PAGE_SIDE_PX:
			if img.get_format() != Image.FORMAT_RGBA8:
				var dup := img.duplicate()
				dup.convert(Image.FORMAT_RGBA8)
				return dup.get_data()
			return img.get_data()
	return PackedByteArray()


static func _build_meta_dict(raw_sid: String, gf: String, si: int, saved_at: int, stamps: Dictionary, stamp_res: Dictionary, res_cells: Dictionary, page_keys: Array, surface_name := "") -> Dictionary:
	var chunks_ser: Dictionary = {}
	for c_v in stamps:
		if c_v is Vector2i:
			var c: Vector2i = c_v
			chunks_ser["%d,%d" % [c.x, c.y]] = [int(stamps[c]), int(stamp_res.get(c, 2))]
	var rc_ser: Dictionary = {}
	for c_v in res_cells:
		if c_v is Vector2i:
			var c: Vector2i = c_v
			var arr_v: Variant = res_cells[c]
			if arr_v is Array and not (arr_v as Array).is_empty():
				rc_ser["%d,%d" % [c.x, c.y]] = arr_v
	var page_list: Array = []
	for p_v in page_keys:
		if p_v is Vector2i:
			var p: Vector2i = p_v
			page_list.append("%d,%d" % [p.x, p.y])
	return {
		"v": CACHE_VERSION,
		"sid": raw_sid,
		"gf": gf,
		"si": si,
		"sn": surface_name,
		"saved_at": saved_at,
		"chunks": chunks_ser,
		"rc": rc_ser,
		"pages": page_list,
	}


static func _write_surface_batch(abs_dir: String, page_jobs: Array, meta_job: Dictionary) -> int:
	DirAccess.make_dir_recursive_absolute(abs_dir)
	var written := 0
	for item_v in page_jobs:
		var item: Array = item_v
		if _write_zstd(abs_dir.path_join(str(item[0])), item[1]):
			written += 1
	if not meta_job.is_empty():
		var meta := _build_meta_dict(
			str(meta_job["sid"]),
			str(meta_job["gf"]),
			int(meta_job["si"]),
			int(meta_job["saved_at"]),
			meta_job["stamps"] as Dictionary,
			meta_job["stamp_res"] as Dictionary,
			meta_job["res_cells"] as Dictionary,
			meta_job["page_keys"] as Array,
			str(meta_job.get("sn", ""))
		)
		_write_zstd(abs_dir.path_join("index.bin"), meta)
	return written


## Snapshots up to `max_pages` dirty pages + metadata and writes them on an `"io"` worker thread.
func flush_surface_async(si: int, pages: Dictionary, stamps: Dictionary, stamp_res: Dictionary, res_cells: Dictionary, max_pages := 2, surface_name := "") -> int:
	poll_async()
	var sdir := surface_dir(si)
	if sdir == "":
		return 0
	var dirty_set: Dictionary = _dirty_pages.get(si, {})
	var meta_dirty := bool(_dirty_meta.get(si, false))
	if _write_job >= 0:
		return dirty_set.size()
	if dirty_set.is_empty() and not meta_dirty:
		return 0
	var page_jobs: Array = []
	var done_pages: Array = []
	for page_at_v in dirty_set:
		if max_pages >= 0 and page_jobs.size() >= max_pages:
			break
		var page_at: Vector2i = page_at_v
		var pbytes := _extract_page_bytes(pages.get(page_at))
		if pbytes.size() == PAGE_BYTES:
			page_jobs.append([_page_filename(page_at), pbytes.duplicate()])
		done_pages.append(page_at)
	for p in done_pages:
		dirty_set.erase(p)
	if dirty_set.is_empty():
		_dirty_pages.erase(si)
	var meta_job: Dictionary = {}
	if meta_dirty or not page_jobs.is_empty():
		_dirty_meta.erase(si)
		meta_job = {
			"sid": raw_save_id,
			"gf": graphics_fp,
			"si": si,
			"sn": surface_name,
			"saved_at": int(Time.get_unix_time_from_system()),
			"stamps": stamps.duplicate(),
			"stamp_res": stamp_res.duplicate(),
			"res_cells": res_cells.duplicate(true),
			"page_keys": pages.keys(),
		}
	var abs_dir := ProjectSettings.globalize_path(sdir)
	var holder := [page_jobs, meta_job]
	_write_holder = holder
	var work := func() -> void:
		_write_surface_batch(abs_dir, page_jobs, meta_job)
	_write_job = JobPool.task(work, JobPool.FAR, "map disk cache", holder, "io")
	return dirty_set.size()


## Writes dirty pages and metadata for surface `si`. Pass `max_pages = -1` for synchronous full flush.
func flush_surface(si: int, pages: Dictionary, stamps: Dictionary, stamp_res: Dictionary, res_cells: Dictionary, max_pages := -1, surface_name := "") -> int:
	wait_async()
	var sdir := surface_dir(si)
	if sdir == "":
		return 0
	var dirty_set: Dictionary = _dirty_pages.get(si, {})
	var meta_dirty := bool(_dirty_meta.get(si, false))
	if dirty_set.is_empty() and not meta_dirty:
		return 0
	var abs_dir := ProjectSettings.globalize_path(sdir)
	var page_jobs: Array = []
	var done_pages: Array = []
	for page_at_v in dirty_set:
		if max_pages >= 0 and page_jobs.size() >= max_pages:
			break
		var page_at: Vector2i = page_at_v
		var pbytes := _extract_page_bytes(pages.get(page_at))
		if pbytes.size() == PAGE_BYTES:
			page_jobs.append([_page_filename(page_at), pbytes])
		done_pages.append(page_at)
	for p in done_pages:
		dirty_set.erase(p)
	if dirty_set.is_empty():
		_dirty_pages.erase(si)
	var meta_job: Dictionary = {}
	if meta_dirty or not page_jobs.is_empty():
		meta_job = {
			"sid": raw_save_id,
			"gf": graphics_fp,
			"si": si,
			"sn": surface_name,
			"saved_at": int(Time.get_unix_time_from_system()),
			"stamps": stamps,
			"stamp_res": stamp_res,
			"res_cells": res_cells,
			"page_keys": pages.keys(),
		}
	_write_surface_batch(abs_dir, page_jobs, meta_job)
	if not meta_job.is_empty():
		_dirty_meta.erase(si)
	return dirty_set.size()


static func _page_filename(page_at: Vector2i) -> String:
	return "p_%d_%d.bin" % [page_at.x, page_at.y]


static func _parse_chunk_key(raw: Variant) -> Vector2i:
	if raw is Vector2i:
		return raw
	var s := str(raw)
	var parts := s.split(",")
	if parts.size() != 2:
		return Vector2i(0x7fffffff, 0x7fffffff)
	return Vector2i(int(parts[0]), int(parts[1]))


static func _read_zstd(abs_path: String) -> Variant:
	if not FileAccess.file_exists(abs_path) or SafeDelete.is_link(abs_path) or not SafeFile.is_whole_compressed(abs_path):
		return null
	var f := FileAccess.open_compressed(abs_path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return null
	return f.get_var(false)


static func _write_zstd(abs_path: String, value: Variant) -> bool:
	if SafeDelete.is_link(abs_path):
		return false
	var tmp := "%s.tmp.%d" % [abs_path, OS.get_process_id()]
	var f := FileAccess.open_compressed(tmp, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return false
	f.store_var(value, false)
	f.close()
	# (On a full disk Godot says OK for half of it: the old one stays then.)
	var err := DirAccess.rename_absolute(tmp, abs_path) if SafeFile.is_whole_compressed(tmp) else ERR_FILE_CANT_WRITE
	if err != OK:
		DirAccess.remove_absolute(tmp)
		return false
	return true


func _prune_old_saves() -> void:
	if base_dir == "":
		return
	var abs_root := ProjectSettings.globalize_path(base_dir)
	var dir := DirAccess.open(abs_root)
	if dir == null:
		return
	var entries: Array = []
	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		if dir.current_is_dir() and not name.begins_with("."):
			var sub := abs_root.path_join(name)
			if not SafeDelete.is_link(sub):
				entries.append([name, FileAccess.get_modified_time(sub)])
		name = dir.get_next()
	dir.list_dir_end()
	if entries.size() <= MAX_SAVES:
		return
	var by_mtime := func(a: Array, b: Array) -> bool:
		return int(a[1]) > int(b[1])
	entries.sort_custom(by_mtime)
	for i in range(MAX_SAVES, entries.size()):
		var victim := str(entries[i][0])
		if victim == save_id:
			continue
		SafeDelete.remove_tree(abs_root.path_join(victim))
