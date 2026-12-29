extends RefCounted
## The map's pictures and the requests behind them, shared by the minimap and the map view.
##
## Charts (ui_model.gd's `map_charts`, one small Image per chunk) are copied into pages of 16 x 16
## chunks as they arrive, at 2 tiles per pixel (the finest the mod sends); a page's texture is
## updated at most once a frame (flush), so drawing is a few textured rectangles whatever the zoom.
##
## The mod charts one rectangle at a time (a new `map` request replaces the old) and sends 4 chunks
## a tick, at most 32 x 32 chunks per request. So the view says what it wants (want()) and this
## sends it in blocks of up to 32 x 32 chunks, nearest the middle first, the next once the last has
## arrived (or nothing more came for a while: charts are sent unreliably, and a busy game sends them
## slower), and asks again for the same area only every `refresh` seconds. Charts that didn't arrive
## are asked for once more straight away. Ground known to be uncharted is skipped (only its edge
## next to charted ground is asked again, where the map grows), except in a full pass every
## FULL_PASS seconds, which finds what radars charted far away.

signal updated

const Kit := preload("res://scripts/ui/factorio/kit.gd")
const RichText := preload("res://scripts/ui/factorio/rich_text.gd")
const GuiAssets := preload("res://scripts/ui/factorio/gui_assets.gd")
const Alerts := preload("res://scripts/ui/factorio/alerts.gd")
const AlertIcons := preload("res://scripts/ui/factorio/alert_icons.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Probing := preload("res://scripts/debug/probing.gd")

## Factorio's default player colour (the character's map marker).
const MapDiskCache := preload("res://scripts/ui/factorio/map_disk_cache.gd")
const PLAYER_COLOR := Color(0.869, 0.5, 0.130)
const CHUNK := 32
## Page pixels per chunk: 2 tiles per pixel.
const CHUNK_PX := 16
## Chunks per page side.
const PAGE := 16
const PAGE_TILES := PAGE * CHUNK
## The mod's limit per request (map.lua: MAX_CHUNKS = 1024).
const MAX_BLOCK := 32
const RESOLUTIONS := [2, 4, 8, 16, 32]
## A block is taken as finished when no chart of it came for this long.
const QUIET := 1.5
## Requests are at least this far apart, so dragging the map doesn't send one every frame.
const MIN_GAP := 0.3
## Seconds between passes that ask for uncharted ground too.
const FULL_PASS := 60.0
## Chunks of uncharted ground asked for around charted ground (the force charts 2 to 5 around the character, a chunk at a
## time as it walks).
const FRONTIER := 3

var model
var _pages := {}  # Vector2i page -> [Image, ImageTexture or null]
var _dirty := {}  # page -> true
var _charted := {}  # chunk -> when (seconds) its last picture arrived
var _uncharted := {}  # chunk -> true when it came back uncharted (and never charted)

var _goal := Rect2i()  # chunks wanted (position = first chunk, size in chunks)
var _goal_res := 0
var _goal_refresh := 5.0
var _goal_started := -1e9  # when the current pass over _goal began
var _blocks: Array = []  # [Rect2i, ...] still to send this pass
var _pending := {}  # chunk -> true, in the block in flight
var _retried := false  # the block in flight is already a retry
var _last_full := -1e9
var _last_arrival := -1e9
var _last_send := -1e9
## Requests sent, for tests and the F4 line.
var requests_sent := 0
## Stretches every view's refresh (the UPS governor raises it when the game runs slow: each chart
## costs the mod time in the game's tick).
var refresh_scale := 1.0
## Small areas others want charted (train cards for trains far away), asked for by the minimap one
## at a time when nothing else is (minimap.gd _ask).
var spots: Array[Rect2i] = []
## The surface the pictures are of (model.shown_surface()), and the others seen while the map was
## switched to them: si -> [pages, charted, uncharted].
var _si := 0
var _stash := {}
var _nat: Object = null
var _nat_synced_counts := Vector2i(-1, -1)
var _disk_cache := MapDiskCache.new()
var _save_id := ""
var _graphics_fp := ""
var _disk_loaded_si := {}
var _last_disk_flush := -1e9


func _ensure_nat() -> bool:
	if _nat == null:
		if NativeLibrary.ensure() and ClassDB.class_exists(&"MapLayersNative"):
			_nat = ClassDB.instantiate(&"MapLayersNative")
	return _nat != null


func _sync_nat_cache() -> void:
	if not _ensure_nat():
		return
	var now_counts := Vector2i(_charted.size(), _uncharted.size())
	if now_counts != _nat_synced_counts:
		_nat.call("cache_sync_state", _charted, _uncharted)
		_nat_synced_counts = now_counts


func _init(ui_model) -> void:
	model = ui_model
	model.map_kept = _charted
	model.map_changed.connect(_on_chart)
	model.map_surfaces_changed.connect(_on_surface)


## The map shows another surface (the map view's switcher): keep this one's pictures for when it
## comes back, and start from that one's.
func _on_surface() -> void:
	var si: int = model.shown_surface()
	if si == _si:
		return
	if _si == 0:  # the first surface named (welcome): the pictures so far are its own
		_si = si
		_load_surface_from_disk(si)
		return
	if not _dirty.is_empty():
		flush()
	if MapDiskCache.async_flush:
		_flush_surface_disk_async(_si, _pages, -1)
	else:
		_flush_surface_disk(_si, _pages, -1)
	_stash[_si] = [_pages, _charted, _uncharted]
	var had_stash := _stash.has(si)
	var back: Array = _stash.get(si, [{}, {}, {}])
	_stash.erase(si)
	_pages = back[0]
	_charted = back[1]
	model.map_kept = _charted
	_uncharted = back[2]
	_si = si
	_dirty.clear()
	_blocks.clear()
	_pending.clear()
	_goal = Rect2i()
	_goal_res = 0
	_last_full = -1e9
	if _nat != null:
		_nat.call("cache_reset")
		_nat.call("cache_sync_state", _charted, _uncharted)
		_nat_synced_counts = Vector2i(_charted.size(), _uncharted.size())
	else:
		_nat_synced_counts = Vector2i(-1, -1)
	if not had_stash:
		_load_surface_from_disk(si)
	updated.emit()


## Configures the persistent disk cache for `(sid, si)` and immediately loads saved pages, stamps,
## and resource patches for `si` so the explored map renders on join.
func configure_disk(sid: String, si: int, gf := "", base_dir := MapDiskCache.ROOT_DIR) -> void:
	if _save_id != "" and (_save_id != sid or _graphics_fp != gf or base_dir != _disk_cache.base_dir):
		flush_disk(true)
	_save_id = sid
	_graphics_fp = gf
	_disk_loaded_si.clear()
	_disk_cache.configure(sid, si, gf, base_dir)
	if si > 0:
		_si = si
		_load_surface_from_disk(si)


func flush_disk(synchronous := true, max_pages := -1) -> void:
	if not _disk_cache.is_active():
		return
	var t0 := Time.get_ticks_usec()
	if synchronous or not MapDiskCache.async_flush:
		var lim := -1 if synchronous else max_pages
		if _si > 0:
			_flush_surface_disk(_si, _pages, lim)
		if synchronous:
			for other_si_v in _stash:
				var other_si := int(other_si_v)
				var entry: Array = _stash[other_si]
				if not entry.is_empty():
					_flush_surface_disk(other_si, entry[0], -1)
	elif _si > 0:
		_flush_surface_disk_async(_si, _pages, max_pages)
	Probing.add("map_disk_flush", t0)


func wait_disk_flush() -> void:
	_disk_cache.wait_async()


func _surface_name(si: int) -> String:
	return str(model.map_surface(si).get("name", "")) if model != null else ""


func _flush_surface_disk(si: int, pages: Dictionary, max_pages: int) -> void:
	if not _disk_cache.is_active() or si <= 0:
		return
	var stamps: Dictionary = model.map_stamps.get(si, {})
	var res_map: Dictionary = model.map_stamp_res.get(si, {})
	var rc_map: Dictionary = model.map_resource_cells.get(si, {})
	_disk_cache.flush_surface(si, pages, stamps, res_map, rc_map, max_pages, _surface_name(si))


func _flush_surface_disk_async(si: int, pages: Dictionary, max_pages: int) -> void:
	if not _disk_cache.is_active() or si <= 0:
		return
	var stamps: Dictionary = model.map_stamps.get(si, {})
	var res_map: Dictionary = model.map_stamp_res.get(si, {})
	var rc_map: Dictionary = model.map_resource_cells.get(si, {})
	_disk_cache.flush_surface_async(si, pages, stamps, res_map, rc_map, max_pages, _surface_name(si))


func _load_surface_from_disk(si: int) -> void:
	if si <= 0 or not _disk_cache.is_active() or _disk_loaded_si.has(si):
		return
	_disk_loaded_si[si] = true
	var loaded := _disk_cache.load_surface(si, _surface_name(si))
	var disk_pages: Dictionary = loaded["pages"]
	var disk_stamps: Dictionary = loaded["stamps"]
	var disk_res: Dictionary = loaded["stamp_res"]
	var disk_rc: Dictionary = loaded["res_cells"]
	if disk_pages.is_empty() and disk_stamps.is_empty() and disk_rc.is_empty():
		return
	var side := PAGE * CHUNK_PX
	for page_at_v in disk_pages:
		var page_at: Vector2i = page_at_v
		var pbytes: PackedByteArray = disk_pages[page_at]
		if pbytes.size() == side * side * 4 and not _pages.has(page_at):
			var img := Image.create_from_data(side, side, false, Image.FORMAT_RGBA8, pbytes)
			_pages[page_at] = [img, null, pbytes]
			_dirty[page_at] = true
	if not disk_stamps.is_empty():
		var stamps: Dictionary = model.map_stamps.get(si, {})
		var res_map: Dictionary = model.map_stamp_res.get(si, {})
		for chunk_v in disk_stamps:
			var chunk: Vector2i = chunk_v
			if not stamps.has(chunk):
				stamps[chunk] = int(disk_stamps[chunk])
				res_map[chunk] = int(disk_res.get(chunk, 2))
			if not _charted.has(chunk):
				_charted[chunk] = -1e6
		model.map_stamps[si] = stamps
		model.map_stamp_res[si] = res_map
	if not disk_rc.is_empty():
		var si_rc: Dictionary = model.map_resource_cells.get(si, {})
		for chunk_v in disk_rc:
			var chunk: Vector2i = chunk_v
			if not si_rc.has(chunk):
				si_rc[chunk] = (disk_rc[chunk] as Array).duplicate(true)
		model.map_resource_cells[si] = si_rc
		model.mark_resources_dirty(si)
	_nat_synced_counts = Vector2i(-1, -1)
	if not _dirty.is_empty():
		flush()
	else:
		updated.emit()


## Forgets every chart and tag (the character moved to another surface, which has its own map);
## the views ask for the new surface's charts on their next want().
func reset() -> void:
	flush_disk(true)
	_stash.clear()
	_disk_loaded_si.clear()
	_si = model.shown_surface()
	_pages = {}
	_dirty.clear()
	_charted = {}
	model.map_kept = _charted
	_uncharted = {}
	_blocks.clear()
	_pending.clear()
	_goal = Rect2i()
	_goal_res = 0
	_last_full = -1e9
	model.map_charts.clear()
	model.map_stamps.clear()
	model.map_stamp_res.clear()
	model.map_overlays.clear()
	model.map_tags.clear()
	model.map_resource_cells.clear()
	model.map_resource_patches.clear()
	model._map_resources_dirty.clear()
	_nat_synced_counts = Vector2i(-1, -1)
	if _nat != null:
		_nat.call("cache_reset")
	model.tags_changed.emit()
	model.map_resources_changed.emit()
	updated.emit()


## The chunks covering a rectangle of tiles.
static func chunks_of(tiles: Rect2) -> Rect2i:
	var a := Vector2i(floori(tiles.position.x / CHUNK), floori(tiles.position.y / CHUNK))
	var b := Vector2i(floori(tiles.end.x / CHUNK), floori(tiles.end.y / CHUNK))
	return Rect2i(a, b - a + Vector2i.ONE)


## Something was changed from the map itself: the view is asked for again in `seconds`, not at its next refresh.
func soon(seconds: float) -> void:
	_goal_started = minf(_goal_started, _now() - _goal_refresh * refresh_scale + seconds)


## Whether the land at a place (tiles) is known not to be charted.
func is_uncharted(at: Vector2) -> bool:
	return _uncharted.has(Vector2i(floori(at.x / CHUNK), floori(at.y / CHUNK)))


## The coarsest chart that still gives about a pixel per screen pixel at `scale` screen pixels per tile.
static func resolution_for(scale: float) -> int:
	for res in RESOLUTIONS:
		if res * scale >= 1.0:
			return res
	return RESOLUTIONS[-1]


## The area a view shows, at the chart resolution it needs; call every frame. Charts are
## snapshots, so the same area is asked for again every `refresh` seconds.
func want(chunks: Rect2i, res: int, refresh: float) -> void:
	_disk_cache.poll_async()
	var now := _now()
	if chunks != _goal or res != _goal_res:
		# The same view moved (the minimap following the character): only the chunks it hasn't had
		# a picture of within its refresh, not its whole area again (on a busy save that was most of
		# the bridge's cost while walking: 4 ms a tick).
		var moved := res == _goal_res and refresh == _goal_refresh and chunks.intersects(_goal)
		_goal = chunks
		_goal_res = res
		_goal_refresh = refresh
		_start_pass(now, moved)
	elif _blocks.is_empty() and _idle(now) and now - _goal_started >= _goal_refresh * refresh_scale:
		_start_pass(now)
	if not _blocks.is_empty() or not _idle(_now()):
		pass
	if _disk_cache.has_dirty() and now - _last_disk_flush >= 2.0:
		_last_disk_flush = now
		flush_disk(false, 2)
	if not _idle(now) or now - _last_send < MIN_GAP:
		return
	if not _pending.is_empty() and not _retried:
		_send(_bounds(_pending.keys()), now, true)
	elif not _blocks.is_empty():
		_send(_blocks.pop_front(), now)


## Queues a small area to chart when the cache is otherwise idle, unless it is all known already.
func ask_spot(chunks: Rect2i) -> void:
	if spots.has(chunks) or spots.size() >= 64:
		return
	for y in range(chunks.position.y, chunks.end.y):
		for x in range(chunks.position.x, chunks.end.x):
			var c := Vector2i(x, y)
			if not _charted.has(c) and not _uncharted.has(c):
				spots.append(chunks)
				return


## Still sending or waiting for the current area's blocks.
func busy() -> bool:
	return not _blocks.is_empty() or not _idle(_now())


## Nothing is coming any more for the last request.
func _idle(now: float) -> bool:
	return _pending.is_empty() or now - maxf(_last_arrival, _last_send) >= QUIET


func _start_pass(now: float, moved := false) -> void:
	if not moved:
		_goal_started = now
	_blocks.clear()
	var full := not moved and now - _last_full >= FULL_PASS
	if full:
		_last_full = now
	var centre := Vector2(_goal.position) + Vector2(_goal.size) / 2.0
	var y := _goal.position.y
	while y < _goal.end.y:
		var x := _goal.position.x
		while x < _goal.end.x:
			var block := Rect2i(x, y, mini(MAX_BLOCK, _goal.end.x - x), mini(MAX_BLOCK, _goal.end.y - y))
			if moved:
				_blocks.append_array(_stale(block, now - _goal_refresh * refresh_scale))
				block = Rect2i()
			elif not full:
				block = _trim(block)
			if block.has_area():
				_blocks.append(block)
			x += MAX_BLOCK
		y += MAX_BLOCK
	var nearest := func(a: Rect2i, b: Rect2i) -> bool:
		return (Vector2(a.get_center()) - centre).length_squared() < (Vector2(b.get_center()) - centre).length_squared()
	_blocks.sort_custom(nearest)
	# A new area replaces the request in flight at once (the mod does the same).
	_pending.clear()


## The part of a block worth asking for: chunks not known to be uncharted, and the uncharted ones
## within FRONTIER of charted ground. Empty when it is all known uncharted ground.
func _trim(block: Rect2i) -> Rect2i:
	if _ensure_nat():
		_sync_nat_cache()
		return _nat.call("trim_block", block, FRONTIER)
	var wanted: Array = []
	for y in range(block.position.y, block.end.y):
		for x in range(block.position.x, block.end.x):
			var c := Vector2i(x, y)
			if not _uncharted.has(c):
				wanted.append(c)
	if wanted.is_empty():
		return Rect2i()
	return _bounds(wanted).grow(FRONTIER).intersection(block)


## The parts of a block not charted since `since` (known uncharted ground left to the periodic
## passes): what a moved view lacks, a strip or two. Rows of the same span join into one rectangle,
## so a diagonal move asks for an L as two pieces, not the whole block.
func _stale(block: Rect2i, since: float) -> Array:
	if _ensure_nat():
		_sync_nat_cache()
		return _nat.call("stale_runs", block, since)
	var out: Array = []
	var run := Rect2i()
	for y in range(block.position.y, block.end.y):
		var lo := block.end.x
		var hi := block.position.x - 1
		for x in range(block.position.x, block.end.x):
			var c := Vector2i(x, y)
			if float(_charted.get(c, -1e9)) < since and not _uncharted.has(c):
				lo = mini(lo, x)
				hi = maxi(hi, x)
		if hi < lo:
			if run.has_area():
				out.append(run)
			run = Rect2i()
		elif run.has_area() and run.position.x == lo and run.end.x == hi + 1:
			run.size.y += 1
		else:
			if run.has_area():
				out.append(run)
			run = Rect2i(lo, y, hi - lo + 1, 1)
	if run.has_area():
		out.append(run)
	return out


## The smallest rectangle holding these chunks.
static func _bounds(chunks: Array) -> Rect2i:
	var lo: Vector2i = chunks[0]
	var hi: Vector2i = chunks[0]
	for c in chunks:
		lo = lo.min(c)
		hi = hi.max(c)
	return Rect2i(lo, hi - lo + Vector2i.ONE)


func _send(block: Rect2i, now: float, retry := false) -> void:
	_retried = retry
	_pending.clear()
	for y in range(block.position.y, block.end.y):
		for x in range(block.position.x, block.end.x):
			_pending[Vector2i(x, y)] = true
	_last_send = now
	requests_sent += 1
	model.request_map(block.position, block.end - Vector2i.ONE, _goal_res)


func _on_chart(chunk: Vector2i) -> void:
	if _pending.erase(chunk):
		_last_arrival = _now()
	if model.map_chart_same or model.map_chart_preserved:
		# The picture held is still the chunk's (`same`) or already at a finer resolution: keep pixels.
		if _charted.has(chunk):
			var now_t := _now()
			_charted[chunk] = now_t
			if _nat != null:
				_nat.call("cache_set_charted", chunk, now_t)
				_nat_synced_counts = Vector2i(_charted.size(), _uncharted.size())
		updated.emit()
		return
	var image: Image = model.map_charts.get(chunk)
	if image == null:
		# Not charted (yet): stays black. Only a chunk that had a picture has one to clear: the edge of the
		# charted map answers with hundreds of these.
		var had_picture := _charted.erase(chunk)
		_uncharted[chunk] = true
		if had_picture:
			_clear_picture(chunk)
		if _nat != null:
			if had_picture:
				_nat.call("cache_sync_state", _charted, _uncharted)
			else:
				_nat.call("cache_set_uncharted", chunk)
			_nat_synced_counts = Vector2i(_charted.size(), _uncharted.size())
		return
	if image.is_empty():
		return
	_uncharted.erase(chunk)
	var page_at := Vector2i(floori(chunk.x / float(PAGE)), floori(chunk.y / float(PAGE)))
	var page: Array = _page(page_at)
	if _ensure_nat():
		var src_fmt := image.get_format()
		if src_fmt == Image.FORMAT_RGB8 or src_fmt == Image.FORMAT_RGBA8 or src_fmt == Image.FORMAT_L8 or src_fmt == Image.FORMAT_LA8:
			if page.size() < 3:
				var img0 := page[0] as Image
				if img0.get_format() != Image.FORMAT_RGBA8:
					img0.convert(Image.FORMAT_RGBA8)
				page.append(img0.get_data())
			var rel := chunk - page_at * PAGE
			page[2] = _nat.call("blit_chart_to_page", page[2], PAGE * CHUNK_PX, image.get_data(),
				image.get_width(), image.get_height(), src_fmt, rel.x, rel.y, CHUNK_PX)
			_dirty[page_at] = true
			_disk_cache.mark_page_dirty(_si, page_at)
			_disk_cache.mark_meta_dirty(_si)
			var t_ch := _now()
			_charted[chunk] = t_ch
			_nat.call("cache_set_charted", chunk, t_ch)
			_nat_synced_counts = Vector2i(_charted.size(), _uncharted.size())
			return
	var src := image
	if src.get_width() != CHUNK_PX or src.get_height() != CHUNK_PX or src.get_format() != Image.FORMAT_RGBA8:
		src = image.duplicate()
		src.convert(Image.FORMAT_RGBA8)
		src.resize(CHUNK_PX, CHUNK_PX, Image.INTERPOLATE_NEAREST)
	(page[0] as Image).blit_rect(src, Rect2i(0, 0, CHUNK_PX, CHUNK_PX), (chunk - page_at * PAGE) * CHUNK_PX)
	page[2] = (page[0] as Image).get_data()
	_dirty[page_at] = true
	_disk_cache.mark_page_dirty(_si, page_at)
	_disk_cache.mark_meta_dirty(_si)
	var t_now := _now()
	_charted[chunk] = t_now
	if _nat != null:
		_nat.call("cache_set_charted", chunk, t_now)
		_nat_synced_counts = Vector2i(_charted.size(), _uncharted.size())


## Clears a chunk's picture from its page. The page's bytes (page[2]) are the newest: charts are drawn into
## them, and the image (page[0]) only follows in flush.
func _clear_picture(chunk: Vector2i) -> void:
	var page_at := Vector2i(floori(chunk.x / float(PAGE)), floori(chunk.y / float(PAGE)))
	if not _pages.has(page_at):
		return
	var page: Array = _pages[page_at]
	var side := PAGE * CHUNK_PX
	if page.size() >= 3 and (page[2] as PackedByteArray).size() == side * side * 4:
		page[0] = Image.create_from_data(side, side, false, Image.FORMAT_RGBA8, page[2])
	var img := page[0] as Image
	img.fill_rect(Rect2i((chunk - page_at * PAGE) * CHUNK_PX, Vector2i(CHUNK_PX, CHUNK_PX)), Color(0, 0, 0, 0))
	if page.size() >= 3:
		page[2] = img.get_data()
	_dirty[page_at] = true
	_disk_cache.mark_page_dirty(_si, page_at)
	_disk_cache.mark_meta_dirty(_si)


func _page(at: Vector2i) -> Array:
	if not _pages.has(at):
		var side := PAGE * CHUNK_PX
		var image := Image.create(side, side, false, Image.FORMAT_RGBA8)
		image.fill(Color(0, 0, 0, 0))
		var buf := PackedByteArray()
		buf.resize(side * side * 4)
		buf.fill(0)
		_pages[at] = [image, null, buf]
	return _pages[at]


func is_charted(chunk: Vector2i) -> bool:
	return _charted.has(chunk)


## Uploads the pages that changed since the last call; emits `updated` if any did.
func flush() -> void:
	if _dirty.is_empty():
		return
	# Each upload gets its own copy of the page: with the renderer on its own thread the upload
	# happens later, there, while new charts are drawn into the page here (the render thread then
	# read a page half-written, or empty: "p_image->is_empty()" in texture_2d_update).
	for at in _dirty:
		var page: Array = _pages[at]
		var img: Image = null
		if page.size() >= 3:
			var side := PAGE * CHUNK_PX
			var pbytes := page[2] as PackedByteArray
			if pbytes.size() == side * side * 4:
				img = Image.create_from_data(side, side, false, Image.FORMAT_RGBA8, pbytes)
				page[0] = img
		var upload: Image = (img.duplicate() if img != null else (page[0] as Image).duplicate()) as Image
		if upload == null or upload.is_empty():
			continue
		if page[1] == null:
			page[1] = ImageTexture.create_from_image(upload)
		else:
			(page[1] as ImageTexture).update(upload)
	_dirty.clear()
	updated.emit()


## Draws the charted map into `area` of a canvas item, `centre` (tiles) in the middle, at `scale`
## screen pixels per tile. Uncharted ground is left as it is (draw black under it).
func draw(canvas: CanvasItem, area: Rect2, centre: Vector2, scale: float) -> void:
	var middle := area.position + area.size / 2.0
	var half := area.size / 2.0 / scale
	var first := Vector2i(floori((centre.x - half.x) / PAGE_TILES), floori((centre.y - half.y) / PAGE_TILES))
	var last := Vector2i(floori((centre.x + half.x) / PAGE_TILES), floori((centre.y + half.y) / PAGE_TILES))
	for py in range(first.y, last.y + 1):
		for px in range(first.x, last.x + 1):
			var page: Array = _pages.get(Vector2i(px, py), [])
			if page.is_empty() or page[1] == null:
				continue
			# Rounded corners so neighbouring pages meet without a seam.
			var a := (middle + (Vector2(px, py) * PAGE_TILES - centre) * scale).round()
			var b := (middle + (Vector2(px + 1, py + 1) * PAGE_TILES - centre) * scale).round()
			canvas.draw_texture_rect(page[1], Rect2(a, b - a), false)


## The character on the map: an arrow in Factorio's default player colour, pointing `heading`
## (radians clockwise from north), `size` screen pixels long.
static func draw_player(canvas: CanvasItem, at: Vector2, heading: float, size: float, color := PLAYER_COLOR) -> void:
	var fwd := Vector2(sin(heading), -cos(heading))
	var side := Vector2(-fwd.y, fwd.x)
	var tip := at + fwd * size * 0.55
	var back := at - fwd * size * 0.45
	var notch := at - fwd * size * 0.18
	var points := PackedVector2Array([tip, back + side * size * 0.4, notch, back - side * size * 0.4])
	var outline := PackedVector2Array(points)
	outline.append(tip)
	canvas.draw_colored_polygon(points, color)
	canvas.draw_polyline(outline, Color(0, 0, 0, 0.9), maxf(1.0, size / 10.0), true)


## Factorio's train path colours (utility-constants.lua `chart`): the path white, the current
## path's outline red (the preview's, Ctrl over the rails, green: not drawn here).
const TRAIN_PATH := Color(1, 1, 1)
const TRAIN_PATH_OUTLINE := Color(1, 0, 0)


## Train paths (ui_model.shown_train_paths: PackedVector2Arrays of tiles) as Factorio's map draws
## the open train's: a white line along the rails in a red outline, about a rail's width (at
## least a few pixels). Only paths that reach into `area`. Returns how many it drew (tests).
static func draw_train_paths(canvas: CanvasItem, paths: Array, to_screen: Callable, scale: float, area: Rect2) -> int:
	var drawn := 0
	var inner := clampf(0.5 * scale, 2.0, 10.0)
	var outline := clampf(0.2 * scale, 1.0, 3.0)
	for line: PackedVector2Array in paths:
		var pts := PackedVector2Array()
		pts.resize(line.size())
		var box := Rect2()
		for i in line.size():
			pts[i] = to_screen.call(line[i])
			box = Rect2(pts[i], Vector2.ZERO) if i == 0 else box.expand(pts[i])
		if pts.size() < 2 or not box.grow(inner + outline).intersects(area):
			continue
		canvas.draw_polyline(pts, TRAIN_PATH_OUTLINE, inner + outline * 2.0, true)
		canvas.draw_polyline(pts, TRAIN_PATH, inner, true)
		drawn += 1
	return drawn


## A player's name centred above their arrow in their colour with a dark outline (as Factorio's map).
static func draw_player_name(canvas: CanvasItem, at: Vector2, size: float, name: String, color: Color, font: Font, font_size: int) -> void:
	if font == null or name == "":
		return
	var w := font.get_string_size(name, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	var pos := at + Vector2(-w / 2.0, -size * 0.7)
	canvas.draw_string_outline(font, pos, name, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, maxi(2, font_size / 5), Color(0, 0, 0, 0.9))
	canvas.draw_string(font, pos, name, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)


## The other players (ui_model.others_on: [[position (tiles), heading, colour, name], ...]): each
## one's arrow in their player colour at to_screen(position), inside `area` grown by `size`, and with
## a font their name above it in that colour, as Factorio's map shows them (the minimap without
## names). Returns how many it drew (tests).
static func draw_others(canvas: CanvasItem, others: Array, to_screen: Callable, size: float, area: Rect2, font: Font = null, font_size := 0) -> int:
	var drawn := 0
	for o in others:
		var at: Vector2 = to_screen.call(o[0])
		if not area.grow(size).has_point(at):
			continue
		draw_player(canvas, at, float(o[1]), size, o[2])
		drawn += 1
		draw_player_name(canvas, at, size, str(o[3]), o[2], font, font_size)
	return drawn


## A map tag: its icon (or Factorio's green pin when it has none) and, if `show_text`, its text to
## the right in white with a dark outline, as on Factorio's map.
static func draw_tag(canvas: CanvasItem, at: Vector2, tag: Dictionary, size: float, show_text: bool, font: Font, font_size: int) -> void:
	var icon_name := str(tag.get("icon_name", ""))
	var icon: Texture2D = null
	if icon_name != "":
		icon = Kit.item_icon(icon_name)
		canvas.draw_texture_rect(icon, Rect2(at - Vector2(size, size) / 2.0, Vector2(size, size)), false)
	else:
		var pin := tag_pin()
		if pin != null:
			var w := size * pin.get_width() / pin.get_height()
			canvas.draw_texture_rect(pin, Rect2(at - Vector2(w / 2.0, size), Vector2(w, size)), false)
		else:
			canvas.draw_circle(at, size * 0.3, Color(0.75, 1.0, 0.0))
	var text := str(tag.get("text", ""))
	if show_text and text != "" and font != null:
		var pos := at + Vector2(size * 0.6, font_size * 0.35 - (size * 0.5 if icon == null else 0.0))
		RichText.draw(canvas, font, pos, text, font_size, Color.WHITE, maxi(2, font_size / 5))


const FLARE_COLOUR := Color(1.0, 0.5, 0.0)  # artillery-flare's map_color


## The force's artillery flares (tiles) in the orange Factorio's map gives them, a tile big and never under `least` pixels.
## How many were in view.
static func draw_flares(canvas: CanvasItem, flares: PackedVector2Array, to_screen: Callable, scale: float, least: float, area: Rect2) -> int:
	var drawn := 0
	var side := maxf(least, scale)
	for f in flares:
		var at: Vector2 = to_screen.call(f)
		if area.grow(side).has_point(at):
			canvas.draw_rect(Rect2(at - Vector2(side, side) / 2.0, Vector2(side, side)), FLARE_COLOUR)
			drawn += 1
	return drawn


## Map pings ([[position (tiles), 0..1 of their time], ...]): Factorio's expanding rings, at
## to_screen(position).
static func draw_pings(canvas: CanvasItem, pings: Array, to_screen: Callable, size: float) -> void:
	for p in pings:
		var at: Vector2 = to_screen.call(p[0])
		var t := float(p[1])
		for ring in 2:
			var f := fposmod(t * 3.0 + ring * 0.5, 1.0)
			canvas.draw_arc(at, size * (0.3 + f), 0.0, TAU, 32, Color(1.0, 0.85, 0.2, (1.0 - f) * (1.0 - t)), maxf(1.0, size * 0.08))
		canvas.draw_circle(at, size * 0.18, Color(1.0, 0.85, 0.2, 1.0 - t))


## A fixed clock for the alerts' blink in draw_alerts (tests), or -1: the real one.
static var alerts_clock_msec := -1


## The alert bar's alerts (alerts.gd map_marks, least important first) on the shown surface `shown_si`:
## Factorio's own alert picture as a `size` square centred on to_screen(position), each mark inside
## `area` grown by `size`; a mark's "grow" times larger (the hovered alert's). They blink as over the
## entities (alert_icons.gd: a 1 s period, on 55% of it, the kinds steady there steady here), on the clock, so the maps and the world blink together;
## Zenith has no "Enable warning icons blinking" option, so they always blink. Returns what it
## placed, [[kind, screen point, side], ...] (tests).
static func draw_alerts(canvas: CanvasItem, marks: Array, to_screen: Callable, size: float, area: Rect2, shown_si: int) -> Array:
	var placed: Array = []
	var blink_on := alerts_blink_on(alerts_clock_msec if alerts_clock_msec >= 0 else Time.get_ticks_msec())
	for mark in marks:
		var si := int(mark["si"])
		if shown_si != 0 and si != 0 and si != shown_si:
			continue
		var kind := str(mark["kind"])
		if not blink_on and alert_blinks(kind):
			continue
		var at: Vector2 = to_screen.call(mark["position"])
		var side := size * float(mark.get("grow", 1.0))
		if not area.grow(side).has_point(at):
			continue
		var t := Alerts.texture(kind)
		if t != null:
			canvas.draw_texture_rect(t, Rect2(at - Vector2(side, side) / 2.0, Vector2(side, side)), false)
		else:
			canvas.draw_circle(at, side * 0.35, Color(0.9, 0.25, 0.15))
		placed.append([kind, at, side])
	return placed


## Whether a kind blinks (alert_icons.gd's DRAWN; the kinds it doesn't draw blink).
static func alert_blinks(kind: String) -> bool:
	return bool(AlertIcons.DRAWN[kind][1]) if AlertIcons.DRAWN.has(kind) else true


## The blink's phase at `msec`, as billboard_icon_cut.gdshader's (off the first 45% of each period).
static func alerts_blink_on(msec: int) -> bool:
	return fposmod(msec / 1000.0 / AlertIcons.BLINK, 1.0) >= 0.45


## core/graphics/custom-tag-in-map-view.png from the install (null without one).
static func tag_pin() -> Texture2D:
	return GuiAssets.core_sprite("custom-tag-in-map-view.png")


func _now() -> float:
	return Time.get_ticks_msec() / 1000.0
