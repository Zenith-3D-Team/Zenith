extends RefCounted
## The ground's height under the flat Factorio world, drawn only (Factorio itself stays flat).
##
## Off by default: everything sits at y = 0 as before. Something (the Terrain Elevation add-on,
## through api.terrain) gives a height field, a grid of heights in tiles over a square of the
## map; then every shader that draws the world lifts its vertices by the height under them
## (shaders/ground_height.gdshaderinc), and the few things placed on the CPU (the mouse's ground
## point, the camera's focus) ask `at()`. Both read the same grid the same way (bilinear between
## texel centres, 0 outside the square), so a building, the belt beside it and the ground under
## both agree.
##
## Static: one field for the whole client, set on the main thread.

const RtMarks := preload("res://scripts/debug/rt_marks.gd")
const Switches := preload("res://scripts/switches.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const GLOBAL_TEX := &"f3d_ground"
const GLOBAL_RECT := &"f3d_ground_rect"
const GLOBAL_ON := &"f3d_ground_on"
const GLOBAL_PREV := &"f3d_ground_prev"
const GLOBAL_PREV_RECT := &"f3d_ground_prev_rect"
const GLOBAL_MIX := &"f3d_ground_mix"
const GLOBAL_FLIP := &"f3d_ground_flip"  # 1: the field shown is in f3d_ground_prev (--ground-set)
const GLOBAL_CLIFF_FIT := &"f3d_cliff_fit"
const GLOBAL_CLIFF_TINT := &"f3d_cliff_tint"
const GLOBAL_CLIFF_NORMAL := &"f3d_cliff_normal"
const GLOBAL_HW := &"f3d_ground_hw"  # 1: the shaders read the fields with the texture unit's bilinear filter (--ground-hw-filter)
## How much the ground near a cliff turns to its scree's colour, at the most (terrain_common.gdshaderinc).
const CLIFF_TINT := 0.55
## Where a cliff's terrace is looked for round a point (terrace_near): 8 points this far out, in tiles.
const CLIFF_TAP_REACH := 3.0
## Longest fade an image's `fade_in` meta may ask for (seconds).
const FADE_MAX := 3.0
## How far a fade comes between version()'s steps.
const FADE_VERSION_STEP := 0.2
## How far the hills may lift something while a new field's heights are still being measured (the
## first field only: later ones keep the last field's range until theirs is known), in tiles.
const REACH := 48.0
## The lift's range is rounded out to this (tiles), so a field moved with the character, its hills
## a little taller or lower, doesn't set every node's bounds again.
const RANGE_STEP := 0.5
## Giving every node room walks all of them on the main thread: 6-13 ms for the mock's 3,200 at a
## small base. Room that grows is given at once (nothing lifted may be culled meanwhile); a range
## that shrinks by up to SHRINK_SLACK tiles keeps the room it has (hills a little lower where the
## field moved to, then a little taller again, walk nothing), and room that shrinks by more is
## taken back WALK_USEC of the main thread a frame. Flat again (clear) is at once.
const SHRINK_SLACK := 1.0
const WALK_USEC := 1000
## Fields up to this many texels are measured at once; bigger ones on a worker thread (768 x 768
## texels of two channels take about 17 ms).
const MEASURE_NOW := 256 * 256
const META_FLAT := &"f3d_flat_aabb"  # a node's bounds without the hills (cull_box)
const META_MARGIN := &"f3d_hill_margin"  # the margin set here, to tell it from the node's own
const META_OWN := &"f3d_own_margin"  # the node's own margin under it
## Render priority for ground-level area showcases: over flat decoratives (-128..-33), under
## raised grass (-31..-2), contact shadows (-1), building glass (0) and ghosts (1..2).
const AREA_PRIORITY := -32
## Render priority for raised perimeter borders (roboport coverage edges): over fills and raised
## grass, still depth-tested under opaque buildings/models and below building glass (0).
const AREA_EDGE_PRIORITY := -1

static var _image: Image
static var _texture: ImageTexture
static var _floats := PackedFloat32Array()
static var _raw_data := PackedByteArray()
static var _channels := 1
static var _origin := Vector2.ZERO  # world x, z of the grid's first texel's corner
static var _step := 1.0  # tiles per texel
static var _size := Vector2i.ZERO
static var _on := false
## The lift the field gives anything, lowest and highest (tiles, rounded out to RANGE_STEP; 0
## included, since past the field nothing is lifted): what the nodes' bounds have room for. Zero
## while flat.
static var _lo := 0.0
static var _hi := 0.0
static var _watching := false
static var _on_added := Callable()
## Measurings on worker threads: [task id, [lowest, highest] the worker writes, field number]. Never
## waited for unfinished: the main thread waiting for one (each new field waited for the last) sat
## behind every low-priority job queued before it, for as long as those took or for ever. Each is
## taken once done (_poll); only the latest field's range is used.
static var _tasks: Array = []
static var _field := 0  # numbers the fields set, so an older field's measuring is only tidied up
static var _measured_field := -1  # the number of the latest field set and measured on a worker
static var _polling := false
## Nodes still to be given the range's room, from _walk_at on (a shrink, a slice a frame).
static var _walk: Array = []
static var _walk_at := 0
## A new field fading in over the one before it (an image's `fade_in` meta, seconds): the field
## before it (null image: flat ground before it), when the fade began and how long it lasts, and
## how far it has come (1: the new field alone). Shaders mix the two the same way (the include's
## f3d_ground_mix), and so does at(). version() moves on a few times during a fade.
static var _prev_image: Image
static var _prev_texture: ImageTexture
static var _prev_floats := PackedFloat32Array()
static var _prev_raw_data := PackedByteArray()
static var _prev_channels := 1
static var _prev_origin := Vector2.ZERO
static var _prev_step := 0.0
static var _prev_size := Vector2i.ZERO
static var _mix := 1.0
static var _fade_from := 0
static var _fade_usec := 0
static var _fading := false
static var _fade_ver_mix := 0.0  # the mix when version() last moved on during the fade
## While fading, the lift range the nodes keep room for besides the new field's (the old field's),
## and the new field's own, used alone once the fade ends.
static var _keep_range := Vector2.ZERO
static var _want_range := Vector2.ZERO
## The main thread's time a frame for that walk (µs); tests set 0 (64 nodes a frame).
static var walk_usec := WALK_USEC
## A growing range's walk, a slice a frame (µs; the owner's spike log: 39 ms in one frame of a field
## from Terrain Elevation, the whole tree searched and every node given room at once, and a 60 ms draw
## after it from every instance's new bounds). Nodes not reached yet may be culled at the screen's edge
## for a few frames. --ground-walk=old: the whole tree searched again and every node given room in the
## frame the range grows, as before.
static var walk_old := Switches.has("--ground-walk=old")
const GROW_USEC := 3000
const NATIVE_GROW_USEC := 1000
## --gh-native-apply=off: legacy _floats copy in _apply_field, unsliced _prune_blocks, and same-frame GROW_USEC walk.
static var native_apply := Switches.on("--gh-native-apply")
## The drawn nodes known (found once when the hills come, then each added one): walked in place of
## searching the whole tree each time the range moves. Freed ones dropped as a walk passes them.
static var _known: Array = []
static var _growing := false  # the walk running gives room for a grown range (a bigger slice)
## Cliffs seated in their terrace (cliff_seat; shaders' ground_lift_cliff). --cliff-fit=off: the rock on
## the low ground at its own height, as before.
static var cliff_fit := Switches.on("--cliff-fit")
## The ground near a cliff tinted towards its scree (a field's third channel). --cliff-ground-tint=off.
static var cliff_tint := Switches.on("--cliff-ground-tint")
## That tint as ragged scree, patchy at its edge and varied between the sprites' scree colours; with
## `--cliff-scree-look=old` the even band as before (the global's sign: negative, the old band).
static var cliff_scree_ragged := not (Switches.has("--cliff-scree-look=old"))
## The ground's shading normal (the shaders' ground_n) with the terraces' slope read where it is, not
## across the field's 2-tile texels: the flat ground in front of a cliff no longer shaded as a 33-degree
## slope (and bare of decoratives, which fade out on steep ground) a tile or two out from the rock.
## --cliff-ground-normal=old: as before.
static var cliff_normal := not (Switches.has("--cliff-ground-normal=old"))
## Each field's texture set into the shaders' globals once and then updated in place, a fade
## copying the field shown into the faded-from texture: setting a global texture again makes
## Godot update every material that reads it (the ground, every model lifted by the hills) on
## the render thread, and a fade swapped both, every time Terrain Elevation sent a field (each
## building or cliff it read). --ground-swap=old: the textures swapped as before.
static var swap_old := Switches.has("--ground-swap=old")
## Plan F7, a new field's main-thread cost (Terrain Elevation's 9-13 ms set_heights frames): "new" one texture
## upload a fade (the field goes into the texture not shown; the shaders' f3d_ground_flip says which is) and the
## block grid built on a worker while the textures are sent; "old" (--ground-set=old): as before.
static var set_mode := Switches.value("--ground-set", "new")
## Texture uploads made (update or create) for fields (tests).
static var uploads := 0

# --- blocks: heights by region ---------------------------------------------------------------------
## The world cut into BLOCK-tile squares lined up on 0 (one chunk each). For each block a field touches, its
## lowest and highest lift and a hash of the texels its reads can touch (GroundBlocksNative, made as a field is
## set). A node's box grows by its own blocks' range (the ground under one chunk spans ~1.7 tiles where the
## field's span is ~9), and a height read under something that stays put is read again only when its
## blocks' heights changed (version_in), not on every field.
const BLOCK := 32.0
## A node spanning more blocks than this (the Distant Horizon's sections) is grown by the field's range.
const BLOCK_NODE_MAX := 64
const META_BLOCKS := &"f3d_hill_blocks"  # the blocks a node was last held over (Rect2i)
const META_LOW := &"f3d_hill_low"  # the node sits on the low ground (a cliff's rock: ground_low), set by cull_box
## --hill-bounds-cliffs=own: cliff nodes boxed by their own blocks alone, as the first block boxes (=seat: room
## for the seat's stretch, read up to CLIFF_TAP_REACH tiles away, over their blocks and the ring round them).
static var hill_cliff_room := Switches.value("--hill-bounds-cliffs", "seat") != "own"
## --hill-bounds=field: every node grown by the whole field's range, as before (=chunk: by its own blocks').
static var hill_blocks := Switches.value("--hill-bounds", "chunk") != "field"
## --ground-version=field: version_in()/version_at() step with every field, as version() (=region: only where
## the heights changed).
static var version_blocks := Switches.value("--ground-version", "region") != "field"
static var _blocks_lib: Object = null
static var _blocks_looked := false
## The field shown's grid and, while fading, the one faded from (unpacked; empty: flat).
static var _g_b0 := Vector2i.ZERO
static var _g_n := Vector2i.ZERO
static var _g_range := PackedFloat32Array()
static var _g_grid := {}  # the grid as GroundBlocksNative.build gave it (for the next diff)
static var _p_b0 := Vector2i.ZERO
static var _p_n := Vector2i.ZERO
static var _p_range := PackedFloat32Array()
static var _p_on := false  # the fade is from a field (else from flat ground)
## Block Vector2i -> the version its heights last changed at (absent: never, 0).
static var _block_ver := {}
static var _ver_count := 0
## What a block missing from _block_ver reads: 0, or the last pruned version (so none goes back).
static var _ver_floor := 0
## Past this many blocks, those off both grids (and their 2-block ring) are dropped from _block_ver.
const BLOCK_VER_MAX := 4096
## Blocks whose heights differ between the fields a fade runs between: stepped with the fade.
static var _fade_blocks := {}
## Block Vector2i -> nodes held over it (freed and moved ones dropped as they are met).
static var _block_nodes := {}
## Nodes to hold again over their blocks, a slice a frame from _re_at (new ones, those over changed blocks).
static var _re: Array = []
static var _re_at := 0
static var _re_grow := false
## How many held nodes were given a new box over their blocks (tests).
static var block_reholds := 0


## Sets the field: `heights` an Image of FORMAT_RF (heights in tiles), FORMAT_RGF (red the
## ground, green the ground without its cliffs' terraces: what cliff models sit on) or FORMAT_RGBF
## (and blue how near a cliff, 0-1: the ground's tint there), its first
## texel's corner at `origin` (world x, z), `tiles_per_texel` tiles a texel. Replaces any field
## before it. An image may carry its own lowest and highest height as the meta `lift_range` (a
## Vector2, tiles): then it isn't measured (_measure), as the add-on that made it knows them.
static func set_field(heights: Image, origin: Vector2, tiles_per_texel: float) -> void:
	if heights == null or heights.is_empty():
		clear()
		return
	var given: Variant = heights.get_meta(&"lift_range") if heights.has_meta(&"lift_range") else null
	var fade: float = float(heights.get_meta(&"fade_in", 0.0)) if heights.has_meta(&"fade_in") else 0.0
	fade = clampf(fade, 0.0, FADE_MAX) if is_finite(fade) else 0.0
	var format := heights.get_format()
	if format != Image.FORMAT_RF and format != Image.FORMAT_RGF and format != Image.FORMAT_RGBF:
		heights = heights.duplicate()
		heights.convert(Image.FORMAT_RF)
	if async_grid and set_mode != "old":
		if _async_submit(heights, origin, tiles_per_texel, given, fade):
			return
	_async_drop()  # (a field still being built is older than this one)
	_apply_field(heights, origin, tiles_per_texel, given, fade, null)


## The field made shown: textures, globals, grid, range. `preset`: the block grid already built (async), else it is
## built here (a job waited for; the old way's on this thread).
static func _apply_field(heights: Image, origin: Vector2, tiles_per_texel: float, given: Variant, fade: float, preset: Variant, pre := -1, preset_data := PackedByteArray()) -> void:
	var t_apply := Time.get_ticks_usec() if Probing.on and Probing.stamps_on else 0
	var low_ground := _has_low(heights)
	var size := Vector2i(heights.get_width(), heights.get_height())
	var format := heights.get_format()
	var channels := 3 if format == Image.FORMAT_RGBF else (2 if format == Image.FORMAT_RGF else 1)
	var raw_data: PackedByteArray = preset_data if not preset_data.is_empty() else heights.get_data()
	var skip_floats := native_apply and _blocks() != null
	var floats := PackedFloat32Array() if skip_floats else raw_data.to_float32_array()
	var new_way := set_mode != "old"
	if not new_way and _flip:
		_unflip()  # (tests switch ways: the old way knows the field in f3d_ground only)
	var tp := Time.get_ticks_usec()
	var grid := {}
	var job := -1
	var job_out := [null]
	if new_way and preset is Dictionary:
		grid = preset
	elif new_way:
		job = _start_grid(heights, origin, maxf(tiles_per_texel, 0.001), size, job_out, raw_data)
	else:
		grid = _build_grid(heights, origin, maxf(tiles_per_texel, 0.001), size, raw_data)
	Probing.add("gh_grid", tp)
	tp = Time.get_ticks_usec()
	# The new way: a fade puts the new field into the texture not shown and flips which one the shaders read
	# as the field shown (one upload); without a fade the field shown's texture is updated in place.
	var into_other := new_way and fade > 0.0 and _on and _image != null and _texture != null
	if fade > 0.0:
		_begin_fade(fade, not native_apply)
	elif _fading:
		_end_fade()
	Probing.add("gh_fade", tp)
	tp = Time.get_ticks_usec()
	var reused := false
	if new_way:
		if pre >= 0:  # the texture was sent a frame ago (_pre_upload): only the flip is left
			_upload(heights, pre == 1, true)
		else:
			_upload(heights, _flip != into_other)
	else:
		var img := heights.duplicate() as Image
		if img != null and not img.is_empty():
			reused = (_texture != null and _texture.get_width() == size.x and _texture.get_height() == size.y
				and _texture.get_format() == img.get_format())
			if reused:
				_texture.update(img)
			else:
				_texture = ImageTexture.create_from_image(img)
			uploads += 1
	Probing.add("gh_tex", tp)
	tp = Time.get_ticks_usec()
	_image = heights
	_floats = floats
	_raw_data = raw_data
	_channels = channels
	_size = size
	_origin = origin
	_step = maxf(tiles_per_texel, 0.001)
	_on = true
	_sync_sampler()
	if not new_way and (not reused or (fade > 0.0 and swap_old)):  # (swap_old: a fade swaps the textures)
		RenderingServer.global_shader_parameter_set(GLOBAL_TEX, _texture)
	RenderingServer.global_shader_parameter_set(GLOBAL_RECT, Vector4(_origin.x, _origin.y, _step, 1.0 if low_ground else 0.0))
	RenderingServer.global_shader_parameter_set(GLOBAL_ON, 1.0)
	apply_cliff_switches()
	Probing.add("gh_glob", tp)
	if job >= 0:
		tp = Time.get_ticks_usec()
		JobPool.finish(job)
		grid = job_out[0] if job_out[0] is Dictionary else {}
		Probing.add("gh_wait", tp)
	tp = Time.get_ticks_usec()
	_set_grid(grid, fade > 0.0)  # (before the range's walk, which holds nodes over the new grid)
	Probing.add("gh_blocks", tp)
	tp = Time.get_ticks_usec()
	_measure(heights, given, raw_data)
	Probing.add("gh_range", tp)
	if t_apply > 0:
		Probing.stamp_count("ground_apply")
		Probing.stamp_add("ground_apply", t_apply)


## --gh-async-grid=off: the main thread waits for the block grid's job inside set_field (`w_gh_wait`, 12.8-21.9 ms
## in the audit's p99 spikes), as before. On: set_field submits the grid and returns; the previous field (heights,
## texture, grid) stays shown until the job is done, then everything of the new field is applied in one go
## (_gh_poll, a frame or a few later). One job at a time; while it runs a newer field waits (the latest only).
static var async_grid := Switches.on("--gh-async-grid")
static var _pend := {}  # the field whose grid is being built: heights, origin, tpt, given, fade, job, out
static var _queued := {}  # the newest field set meanwhile (same keys without job/out)
static var _gh_polling := false
## The finished grid's field sent into the texture slot not shown in one frame and flipped in the next (the spike
## split in two); false: all in the frame the grid is done.
static var pre_upload := true
## Fields applied after a wait (tests).
static var async_applied := 0


## Starts the grid's job for the field; false when it can't (no library, no grid wanted): the caller applies at once.
static func _async_submit(heights: Image, origin: Vector2, tiles_per_texel: float, given: Variant, fade: float) -> bool:
	var field := {"heights": heights, "origin": origin, "tpt": tiles_per_texel, "given": given, "fade": fade}
	if not _pend.is_empty():
		_queued = field
		return true
	var out := [null]
	var size := Vector2i(heights.get_width(), heights.get_height())
	var raw_data: PackedByteArray = heights.get_data() if native_apply else PackedByteArray()
	var job := _start_grid(heights, origin, maxf(tiles_per_texel, 0.001), size, out, raw_data)
	if job < 0:
		return false
	field["job"] = job
	field["out"] = out
	field["raw_data"] = raw_data
	_pend = field
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and not _gh_polling:
		_gh_polling = true
		tree.process_frame.connect(_gh_poll)
	return true


## Once a frame while a grid is built: the finished field applied (its grid, textures and range together).
static func _gh_poll() -> void:
	if not _pend.is_empty():
		if _pend.has("staged"):  # frame N+1: the flip, globals, grid and range together
			_gh_finish()
		elif JobPool.is_done(int(_pend["job"])):
			# frame N: the grid is in; the texture goes into the slot not shown (the 7 MB upload), unless the
			# field can't (a fade running, no slot of its size yet), then all of it now.
			JobPool.finish(int(_pend["job"]))
			var out: Array = _pend["out"]
			var grid: Variant = out[0]
			_pend["grid"] = grid if grid is Dictionary else {}
			var tp := Time.get_ticks_usec()
			var heights: Image = _pend["heights"]
			if pre_upload and not _fading and _on and _image != null and _texture != null:
				var into_b := not _flip
				var tex := _slot_b if into_b else _slot_a
				if (tex != null and tex.get_width() == heights.get_width() and tex.get_height() == heights.get_height()
						and tex.get_format() == heights.get_format()):
					_send(heights, into_b)
					_pend["staged"] = 1 if into_b else 0
					Probing.add("gh_async_pre", tp)
			if not _pend.has("staged"):
				_gh_finish()
	if _pend.is_empty():
		_gh_polling = false
		var tree := Engine.get_main_loop() as SceneTree
		if tree != null and tree.process_frame.is_connected(_gh_poll):
			tree.process_frame.disconnect(_gh_poll)


## Applies the pending field (its job done) at once and starts the next one waiting.
static func _gh_finish() -> void:
	var f := _pend
	_pend = {}
	var tp := Time.get_ticks_usec()
	var preset_data: PackedByteArray = f.get("raw_data", PackedByteArray())
	_apply_field(f["heights"], f["origin"], float(f["tpt"]), f["given"], float(f["fade"]), f["grid"], int(f.get("staged", -1)), preset_data)
	Probing.add("gh_async_apply", tp)
	async_applied += 1
	if not _queued.is_empty():
		var q := _queued
		_queued = {}
		if not _async_submit(q["heights"], q["origin"], float(q["tpt"]), q["given"], float(q["fade"])):
			_apply_field(q["heights"], q["origin"], float(q["tpt"]), q["given"], float(q["fade"]), null)


## Finishes every pending field now (waits for the grid job): for callers and tests that read the heights right
## after set_field. A no-op when nothing is pending.
static func flush() -> void:
	var guard := 0
	while not _pend.is_empty() and guard < 8:
		guard += 1
		if not _pend.has("staged"):
			JobPool.finish(int(_pend["job"]))
			var out: Array = _pend["out"]
			_pend["grid"] = out[0] if out[0] is Dictionary else {}
		_gh_finish()


## A field still being built is dropped (clear): its job let go, nothing applied.
static func _async_drop() -> void:
	if not _pend.is_empty() and not _pend.has("staged"):
		JobPool.release(int(_pend["job"]))
	_pend = {}
	_queued = {}


## Whether a field's grid is still being built (tests).
static func grid_pending() -> bool:
	return not _pend.is_empty()


## Whether the shaders read the field with the texture unit's bilinear filter (--ground-hw-filter, on by
## default): one textureLod instead of four texelFetch calls and a manual mix, the same sum within the
## filter's 1/256 weight steps. Only for fields of one or two 32-bit float channels (RF, RGF): a three-channel
## float picture (RGBF, an add-on's cliff-near channel) isn't filterable on every GPU, and a field fading in
## counts with the one it fades from.
static var hw_filter := not Switches.has("--ground-hw-filter=off")


static func hw_filter_ok() -> bool:
	if not hw_filter:
		return false
	for image: Image in [_image, _prev_image]:
		if image != null and image.get_format() != Image.FORMAT_RF and image.get_format() != Image.FORMAT_RGF:
			return false
	return true


## The cliff switches into the shaders' globals (set_field does it; tests after changing them).
static func apply_cliff_switches() -> void:
	RenderingServer.global_shader_parameter_set(GLOBAL_HW, 1.0 if hw_filter_ok() else 0.0)
	RenderingServer.global_shader_parameter_set(GLOBAL_CLIFF_FIT, 1.0 if cliff_fit else 0.0)
	RenderingServer.global_shader_parameter_set(GLOBAL_CLIFF_TINT, (CLIFF_TINT if cliff_scree_ragged else -CLIFF_TINT) if cliff_tint else 0.0)
	RenderingServer.global_shader_parameter_set(GLOBAL_CLIFF_NORMAL, 1.0 if cliff_normal else 0.0)


## The new way's two textures, each bound to its own global once (made again only when a field's size or format
## changes): slot a in f3d_ground, slot b in f3d_ground_prev. `_flip`: the field shown is in slot b (the shaders'
## f3d_ground_flip 1), the field faded from in slot a.
static var _slot_a: ImageTexture
static var _slot_b: ImageTexture
static var _flip := false


## `image` into slot b (`into_b`) or a, which then holds the field shown (_texture); the other slot's texture is
## the faded-from one (_prev_texture). One upload.
static func _upload(image: Image, into_b: bool, sent := false) -> void:
	var tex := _slot_b if into_b else _slot_a
	if sent:
		pass  # (_pre_upload did it)
	else:
		tex = _send(image, into_b)
	_texture = tex
	_prev_texture = _slot_a if into_b else _slot_b
	if into_b != _flip:
		_flip = into_b
		RenderingServer.global_shader_parameter_set(GLOBAL_FLIP, 1.0 if _flip else 0.0)


## `image` sent into slot b (`into_b`) or a: updated in place, or made again when the size or format changed.
static func _send(image: Image, into_b: bool) -> ImageTexture:
	var tex := _slot_b if into_b else _slot_a
	if image == null or image.is_empty():
		return tex
	var img := image.duplicate() as Image
	if img == null or img.is_empty():
		return tex
	if (tex != null and tex.get_width() == img.get_width() and tex.get_height() == img.get_height()
			and tex.get_format() == img.get_format()):
		tex.update(img)
	else:
		tex = ImageTexture.create_from_image(img)
		if into_b:
			_slot_b = tex
		else:
			_slot_a = tex
		RenderingServer.global_shader_parameter_set(GLOBAL_PREV if into_b else GLOBAL_TEX, tex)
	uploads += 1
	return tex


## Back to the field shown in f3d_ground (the old way's textures made again at the next field).
static func _unflip() -> void:
	_flip = false
	_texture = null
	_prev_texture = null
	_slot_a = null
	_slot_b = null
	RenderingServer.global_shader_parameter_set(GLOBAL_FLIP, 0.0)


## The new way's block grid built on a job thread (GroundBlocksNative.build_par, its rows over --terrain-threads
## threads) while the texture is sent; the job's id (-1: no grid wanted, or no library) and its grid in out[0].
static func _start_grid(heights: Image, origin: Vector2, step: float, size: Vector2i, out: Array, raw_data := PackedByteArray()) -> int:
	var lib := _blocks()
	if lib == null or not (hill_blocks or version_blocks):
		return -1
	var format := heights.get_format()
	var channels := 3 if format == Image.FORMAT_RGBF else (2 if format == Image.FORMAT_RGF else 1)
	var data: PackedByteArray = raw_data if not raw_data.is_empty() else heights.get_data()  # the job's own copy (copy on write)
	if not lib.has_method(&"build_par"):  # an older library: built here, as before
		out[0] = lib.call(&"build", data, channels, size, origin, step, BLOCK)
		return -1
	var job := func() -> void:
		out[0] = lib.call(&"build_par", data, channels, size, origin, step, BLOCK, 0)
	return JobPool.submit(job, JobPool.NEAR, "Ground height grid")


## Whether a field's green channel holds the low ground (two or three channels).
static func _has_low(image: Image) -> bool:
	return image.get_format() == Image.FORMAT_RGF or image.get_format() == Image.FORMAT_RGBF


## Back to flat ground.
static func clear() -> void:
	if _fading:
		_end_fade()
	_async_drop()
	_stop_prune_blocks()
	_on = false
	_image = null
	_floats = PackedFloat32Array()
	_raw_data = PackedByteArray()
	_prev_raw_data = PackedByteArray()
	_channels = 1
	_sync_sampler()
	_field += 1  # a measuring still running is for a field gone
	RenderingServer.global_shader_parameter_set(GLOBAL_ON, 0.0)
	_set_range(0.0, 0.0)
	_set_grid({}, false)  # (after: nodes are given their own bounds back by the range's walk)


# --- fading a new field in --------------------------------------------------------------------

## The field shown now becomes the one faded from (flat ground when none), and the texture it was
## in is kept for the fade; the new field goes into the spare texture (set_field). A fade begun
## while another runs starts from the field coming in (its last few frames skipped).
static func _begin_fade(seconds: float, sync_now := true) -> void:
	if _on and _image != null and _texture != null and set_mode != "old":
		# --ground-set (new): the field shown stays where it is and is faded from; set_field puts the new one
		# into the other texture and flips f3d_ground_flip. No copy, no global texture set again.
		_prev_image = _image
		_prev_floats = _floats
		_prev_raw_data = _raw_data
		_prev_channels = _channels
		_prev_origin = _origin
		_prev_step = _step
		_prev_size = _size
		RenderingServer.global_shader_parameter_set(GLOBAL_PREV_RECT, Vector4(_prev_origin.x, _prev_origin.y,
			_prev_step, 1.0 if _has_low(_prev_image) else 0.0))
	elif _on and _image != null and _texture != null and not swap_old:
		# The field shown now is faded from: copied into the faded-from texture (bound once), the new
		# one updated into the texture shown (set_field), neither global set again.
		var prev_img := _image.duplicate() as Image
		if prev_img != null and not prev_img.is_empty():
			if (_prev_texture != null and _prev_texture.get_width() == prev_img.get_width()
					and _prev_texture.get_height() == prev_img.get_height() and _prev_texture.get_format() == prev_img.get_format()):
				_prev_texture.update(prev_img)
				uploads += 1
			else:
				_prev_texture = ImageTexture.create_from_image(prev_img)
				uploads += 1
				RenderingServer.global_shader_parameter_set(GLOBAL_PREV, _prev_texture)
		_prev_image = _image
		_prev_floats = _floats
		_prev_raw_data = _raw_data
		_prev_channels = _channels
		_prev_origin = _origin
		_prev_step = _step
		_prev_size = _size
		RenderingServer.global_shader_parameter_set(GLOBAL_PREV_RECT, Vector4(_prev_origin.x, _prev_origin.y,
			_prev_step, 1.0 if _has_low(_prev_image) else 0.0))
	elif _on and _image != null and _texture != null:
		# The field shown now is faded from; the new one goes into the spare texture (set_field
		# updates it when its size and format fit, else makes a new one).
		var spare := _prev_texture
		_prev_texture = _texture
		_prev_image = _image
		_prev_floats = _floats
		_prev_raw_data = _raw_data
		_prev_channels = _channels
		_prev_origin = _origin
		_prev_step = _step
		_prev_size = _size
		_texture = spare
		RenderingServer.global_shader_parameter_set(GLOBAL_PREV, _prev_texture)
		RenderingServer.global_shader_parameter_set(GLOBAL_PREV_RECT, Vector4(_prev_origin.x, _prev_origin.y,
			_prev_step, 1.0 if _has_low(_prev_image) else 0.0))
	else:
		_prev_image = null
		_prev_floats = PackedFloat32Array()
		_prev_raw_data = PackedByteArray()
		_prev_channels = 1
		_prev_step = 0.0
		RenderingServer.global_shader_parameter_set(GLOBAL_PREV_RECT, Vector4(0.0, 0.0, 0.0, 0.0))
	# A fade begun while one runs jumps from its mix to the field coming in: the blocks it changed step now
	# (and stay in _fade_blocks till this fade ends).
	if _fading and not _fade_blocks.is_empty():
		_bump_blocks(_fade_blocks.keys())
	_p_on = _prev_image != null
	_p_b0 = _g_b0
	_p_n = _g_n if _p_on else Vector2i.ZERO
	_p_range = _g_range if _p_on else PackedFloat32Array()
	_keep_range = Vector2(_lo, _hi)
	_mix = 0.0
	_fade_ver_mix = 0.0
	_fade_from = Time.get_ticks_usec()
	_fade_usec = int(seconds * 1000000.0)
	RenderingServer.global_shader_parameter_set(GLOBAL_MIX, 0.0)
	if not _fading:
		_fading = true
		var tree := Engine.get_main_loop() as SceneTree
		if tree != null and not tree.process_frame.is_connected(_fade_on):
			tree.process_frame.connect(_fade_on)
	if sync_now:
		_sync_sampler()


## Once a frame while fading: how far the new field has come.
static func _fade_on() -> void:
	var t := float(Time.get_ticks_usec() - _fade_from) / float(maxi(_fade_usec, 1))
	if t >= 1.0:
		_end_fade()
		return
	# Eased: starts and ends gently, so nothing seems to jump.
	_mix = t * t * (3.0 - 2.0 * t)
	RenderingServer.global_shader_parameter_set(GLOBAL_MIX, _mix)
	# Heights read under things that stay put (lamps' lights, Alt-mode's icons) are read again
	# every FADE_VERSION_STEP of the fade, not every frame: a few steps, little work.
	if _mix - _fade_ver_mix >= FADE_VERSION_STEP:
		_fade_ver_mix = _mix
		_field += 1
		_bump_blocks(_fade_blocks.keys())


## The fade done (or cut short): the new field alone, room for its range alone.
static func _end_fade() -> void:
	_fading = false
	_mix = 1.0
	_prev_image = null
	_prev_floats = PackedFloat32Array()
	_prev_raw_data = PackedByteArray()
	_prev_channels = 1
	_prev_step = 0.0
	_sync_sampler()
	RenderingServer.global_shader_parameter_set(GLOBAL_MIX, 1.0)
	RenderingServer.global_shader_parameter_set(GLOBAL_PREV_RECT, Vector4(0.0, 0.0, 0.0, 0.0))
	_field += 1
	_p_on = false
	_p_n = Vector2i.ZERO
	_p_range = PackedFloat32Array()
	if not _fade_blocks.is_empty():
		var faded: Array = _fade_blocks.keys()
		_fade_blocks = {}
		_bump_blocks(faded)
		_requeue_blocks(faded, false)  # the old field's room given back
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.process_frame.is_connected(_fade_on):
		tree.process_frame.disconnect(_fade_on)
	if _on:
		_set_range(_want_range.x, _want_range.y)


## Whether a new field is fading in now (tests).
static func fading() -> bool:
	return _fading


## A field's range for the nodes' room: while fading, the old field's kept too.
static func _use_range(lo: float, hi: float) -> void:
	_want_range = Vector2(lo, hi)
	if _fading:
		_set_range(minf(lo, _keep_range.x), maxf(hi, _keep_range.y))
	else:
		_set_range(lo, hi)


# --- culling ------------------------------------------------------------------------------------
# Godot culls each node by its flat bounds and can't see a lift done in a shader, so ground and
# buildings the hills raise into view were left out along the screen's edges. The hills only move
# things up and down, and by no more than the field's own range: a node's bounds grow by that, in
# height alone where its bounds are known (cull_box), else by a margin that size. Nothing grows
# while the ground is flat. (A 48-tile margin on everything, as before, cost ten times the draw
# calls and two to three times the frame: the view and the sun's shadow passes culled almost
# nothing nearby, and models kept their finest level of detail further out.) The shadow passes
# cull by the same bounds.

## The lift's range the nodes have room for: Vector2(lowest, highest) in tiles, (0, 0) while flat.
static func lift_range() -> Vector2:
	return Vector2(_lo, _hi)


## The margin a node without bounds of its own gets: as far as the hills move anything. 0 while flat.
static func cull_margin() -> float:
	return maxf(_hi, -_lo)


## `box` (in a node's own space, the node neither tilted nor scaled in height) grown in height by
## what the hills can lift it; the same box while flat.
static func grow(box: AABB) -> AABB:
	if _lo == 0.0 and _hi == 0.0:
		return box
	return AABB(box.position + Vector3(0.0, _lo, 0.0), box.size + Vector3(0.0, _hi - _lo, 0.0))


## Sets a node's culling bounds (`custom_aabb`) to `flat`, grown in height by the hills while there
## are any and kept so as they change: for nodes whose bounds are known (a chunk's MultiMeshes), in
## place of the margin, which grows them every way. A node given bounds here gets them only here.
## An empty `flat` gives the node its own bounds back (and the margin).
static func cull_box(node: GeometryInstance3D, flat: AABB, known_low := -1) -> void:
	if flat.size == Vector3.ZERO:
		if not node.has_meta(META_FLAT):
			return
		node.remove_meta(META_FLAT)
		node.custom_aabb = AABB()
		if _watching:
			_set_margin(node, cull_margin())
		return
	node.set_meta(META_FLAT, flat)
	node.set_meta(META_LOW, (known_low > 0) if known_low >= 0 else _sits_low(node))
	_set_margin(node, 0.0)
	node.custom_aabb = _hill_box(node, flat)


## Whether the nodes have room for hills now: callers with bounds of their own give them through
## cull_box while this holds (and an empty box once it doesn't).
static func holding() -> bool:
	return _watching


## A MeshInstance3D's bounds from its mesh, grown by the hills (cull_box); its own again while flat.
## Called when its mesh changes.
## `known` is the mesh's bounds when the caller has them from a worker (no synchronous get_aabb on the main thread).
## `known_low`: 0 = known not ground_low (skips material scan), 1 = ground_low, -1 = inspect materials.
static func hold_mesh(node: MeshInstance3D, known := AABB(), known_low := -1) -> void:
	if holding() and node.mesh != null:
		cull_box(node, known if known.size != Vector3.ZERO else node.mesh.get_aabb(), known_low)
	else:
		cull_box(node, AABB(), known_low)


## Rounds the range out and, when that changed, gives every drawn node room for it: those made
## already and, while there are hills, those to come. Room that grows at once, room that shrinks
## (past SHRINK_SLACK) a slice a frame.
static func _set_range(lo: float, hi: float) -> void:
	lo = floorf(minf(lo, 0.0) / RANGE_STEP) * RANGE_STEP
	hi = ceilf(maxf(hi, 0.0) / RANGE_STEP) * RANGE_STEP
	var grows := lo < _lo or hi > _hi
	var flat := lo == 0.0 and hi == 0.0
	if not grows and not flat:
		if lo - _lo <= SHRINK_SLACK:
			lo = _lo
		if _hi - hi <= SHRINK_SLACK:
			hi = _hi
	if lo == _lo and hi == _hi:
		return
	_lo = lo
	_hi = hi
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	var on := lo != 0.0 or hi != 0.0
	var turned_on := false
	if on != _watching:
		_watching = on
		if on:
			turned_on = true
			_on_added = _hold_new
			tree.node_added.connect(_on_added)
		else:
			tree.node_added.disconnect(_on_added)
	if walk_old or turned_on or flat:
		_walk = tree.root.find_children("*", "GeometryInstance3D", true, false)
		_known = []
	else:
		# The nodes known, and those the last walk hadn't reached yet.
		var rest: Array = _walk.slice(_walk_at) if _walk_at < _walk.size() else []
		_walk = _known
		_walk.append_array(rest)
		_known = []
	_walk_at = 0
	_growing = grows
	if walk_old:
		_walk_step(grows or flat)
	else:
		var grow_budget := NATIVE_GROW_USEC if native_apply else GROW_USEC
		_walk_step(flat, grow_budget if grows else walk_usec)
	if _walk_at < _walk.size() and not tree.process_frame.is_connected(_walk_on):
		tree.process_frame.connect(_walk_on)


## Gives the walk's nodes room for the range, all of them (`all`) or `budget` µs' worth (walk_usec).
static func _walk_step(all: bool, budget := -1) -> void:
	if budget < 0:
		budget = walk_usec
	var t0 := Time.get_ticks_usec()
	var n := _walk.size()
	var keep := _watching and not walk_old
	while _walk_at < n:
		var node: Variant = _walk[_walk_at]
		_walk_at += 1
		if is_instance_valid(node):
			_hold(node)
			if keep:
				_known.append(node)
		if not all and (_walk_at & 63) == 0 and Time.get_ticks_usec() - t0 > budget:
			return
	_walk = []
	_walk_at = 0
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.process_frame.is_connected(_walk_on):
		tree.process_frame.disconnect(_walk_on)


static func _walk_on() -> void:
	var grow_budget := NATIVE_GROW_USEC if native_apply else GROW_USEC
	_walk_step(false, grow_budget if not walk_old and _walk_at < _walk.size() and _growing else walk_usec)


## A node added while there are hills: given room, and known for the next walk.
static func _hold_new(node: Node) -> void:
	if node is GeometryInstance3D:
		_hold(node, true)
		if node.has_meta(META_FLAT) and _blocks_hold():
			# Its own blocks' room next frame, once whoever added it has placed it (the field's room until then).
			_re.append(node)
			_re_start()
		if not walk_old:
			_known.append(node)
			if _known.size() > _known_prune_at:
				_prune_known()


## Nodes added keep coming while the range stays (chunks streamed in and out): past twice what the
## last prune kept, the freed are dropped and a node added twice (moved to another parent) kept once.
static var _known_prune_at := 4096


static func _prune_known() -> void:
	var seen := {}
	var kept: Array = []
	for node: Variant in _known:
		if is_instance_valid(node):
			var id := (node as Object).get_instance_id()
			if not seen.has(id):
				seen[id] = true
				kept.append(node)
	_known = kept
	_known_prune_at = maxi(4096, kept.size() * 2)


## Whether nodes are still being given room a slice a frame (tests).
static func walking() -> bool:
	return _walk_at < _walk.size()


## `just_added`: the field's room (a node may be placed after it joins the tree; its own blocks' next frame).
static func _hold(node: Node, just_added := false) -> void:
	var g := node as GeometryInstance3D
	if g == null:
		return
	if g.has_meta(META_FLAT):
		var box := grow(g.get_meta(META_FLAT)) if just_added else _hill_box(g, g.get_meta(META_FLAT))
		if g.custom_aabb != box:
			g.custom_aabb = box
	else:
		_set_margin(g, cull_margin())


## Gives a node `want` of margin for the hills over its own: a node with a bigger one of its own
## (full-screen quads) keeps it, and so does one that set its own since.
static func _set_margin(g: GeometryInstance3D, want: float) -> void:
	var own := g.extra_cull_margin
	if g.has_meta(META_MARGIN):
		if own == float(g.get_meta(META_MARGIN)):
			own = float(g.get_meta(META_OWN, 0.0))
		g.remove_meta(META_MARGIN)
		g.remove_meta(META_OWN)
	if want > own:
		g.set_meta(META_OWN, own)
		g.set_meta(META_MARGIN, want)
		g.extra_cull_margin = want
	elif g.extra_cull_margin != own:
		g.extra_cull_margin = own


## The field's lowest and highest lift: `given` (the image's `lift_range`) when it is a finite
## Vector2, else measured. Terrain Elevation gives it: its fields come every few seconds while the
## player builds, and each measuring was a 15 ms high-priority job beside the belts' own. The first
## field measured gives everything room for REACH until its heights are measured; a later one keeps
## the last field's range meanwhile.
static func _measure(heights: Image, given: Variant = null, raw_data := PackedByteArray()) -> void:
	_field += 1
	if given is Vector2 and is_finite(given.x) and is_finite(given.y):
		_use_range(given.x, given.y)
		return
	var data: PackedByteArray = raw_data if not raw_data.is_empty() else heights.get_data()
	var channels := 3 if heights.get_format() == Image.FORMAT_RGBF else 1
	if heights.get_width() * heights.get_height() <= MEASURE_NOW:
		var r := _range_of(data, channels)
		_use_range(r.x, r.y)
		return
	if _lo == 0.0 and _hi == 0.0:
		_use_range(-REACH, REACH)
	var out := [0.0, 0.0]
	var job := func() -> void:
		var r := _range_of(data, channels)
		out[0] = r.x
		out[1] = r.y
	# High priority: a few milliseconds of work, not queued behind the long low-priority jobs (models,
	# terrain, clutter, the add-on's own heights) that share the pool's few low-priority threads.
	_measured_field = _field
	_tasks.append([JobPool.task(job, JobPool.NEAR, "Ground height range", out, "world"), out, _field])
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and not _polling:
		_polling = true
		tree.process_frame.connect(_poll)


## Once a frame while measurings run: takes those done, the latest field's range used.
static func _poll() -> void:
	for i in range(_tasks.size() - 1, -1, -1):
		var entry: Array = _tasks[i]
		if not JobPool.task_done(entry[0], "world"):
			continue
		JobPool.task_finish(entry[0], "world")  # done: frees it at once
		_tasks.remove_at(i)
		if int(entry[2]) == _measured_field and _on:
			_use_range(float(entry[1][0]), float(entry[1][1]))
	if _tasks.is_empty() and _polling:
		_polling = false
		var tree := Engine.get_main_loop() as SceneTree
		if tree != null and tree.process_frame.is_connected(_poll):
			tree.process_frame.disconnect(_poll)


## Whether a field's heights are still being measured (tests).
static func measuring() -> bool:
	return not _tasks.is_empty()


## Lowest and highest of a field's floats (red and green: the cliffs' rock sits on the green one;
## with `channels` 3 the blue, how near a cliff, is no height and is skipped).
static func _range_of(data: PackedByteArray, channels := 1) -> Vector2:
	var lo := 0.0
	var hi := 0.0
	var f := data.to_float32_array()
	if channels == 3:
		for i in range(0, f.size(), 3):
			lo = minf(lo, minf(f[i], f[i + 1]))
			hi = maxf(hi, maxf(f[i], f[i + 1]))
		return Vector2(lo, hi)
	for v in f:
		if v < lo:
			lo = v
		elif v > hi:
			hi = v
	return Vector2(lo, hi)


static func is_on() -> bool:
	return _on


## Counts the fields set and cleared: a height read under something that stays put (a lamp, a
## furnace's fire, a turret) is still right while this hasn't changed, so it needn't be read again.
static func version() -> int:
	return _field


## Like version(), for the heights over `rect` (world x, z in tiles) alone: it moves only when a field changed
## the heights there (a field moved with the character, its overlap the same, moves it nowhere in the
## overlap), and never back to a value it had. --ground-version=field (or no native library): version().
static func version_in(rect: Rect2) -> int:
	if not version_blocks or _blocks() == null:
		return _field
	var x0 := floori(rect.position.x / BLOCK)
	var z0 := floori(rect.position.y / BLOCK)
	var x1 := maxi(floori((rect.end.x - 0.001) / BLOCK), x0)
	var z1 := maxi(floori((rect.end.y - 0.001) / BLOCK), z0)
	var v := 0
	for bz in range(z0, z1 + 1):
		for bx in range(x0, x1 + 1):
			v = maxi(v, int(_block_ver.get(Vector2i(bx, bz), _ver_floor)))
	return v


## version_in() at one point.
static func version_at(x: float, z: float) -> int:
	if not version_blocks or _blocks() == null:
		return _field
	return int(_block_ver.get(Vector2i(floori(x / BLOCK), floori(z / BLOCK)), _ver_floor))


## The lift anything over `rect` (world x, z in tiles) can get, lowest and highest (tiles, rounded out to
## RANGE_STEP; 0 only where a point there may be off the field): its blocks' range, both fields' while one
## fades in. (0, 0) while flat. --hill-bounds=field (or no native library): lift_range().
static func lift_range_in(rect: Rect2) -> Vector2:
	if not hill_blocks or _blocks() == null:
		return lift_range()
	if not _on:
		return Vector2.ZERO
	var x0 := floori(rect.position.x / BLOCK)
	var z0 := floori(rect.position.y / BLOCK)
	return _blocks_range(x0, z0, maxi(floori((rect.end.x - 0.001) / BLOCK), x0),
		maxi(floori((rect.end.y - 0.001) / BLOCK), z0))


## A world-space `box` grown in height by what the hills lift over it (lift_range_in).
static func grow_world(box: AABB) -> AABB:
	var r := lift_range_in(Rect2(box.position.x, box.position.z, box.size.x, box.size.z))
	if r.x == 0.0 and r.y == 0.0:
		return box
	return AABB(box.position + Vector3(0.0, r.x, 0.0), box.size + Vector3(0.0, r.y - r.x, 0.0))


static func _blocks_range(x0: int, z0: int, x1: int, z1: int) -> Vector2:
	var lo := INF
	var hi := -INF
	for bz in range(z0, z1 + 1):
		for bx in range(x0, x1 + 1):
			var lx := bx - _g_b0.x
			var lz := bz - _g_b0.y
			if lx < 0 or lz < 0 or lx >= _g_n.x or lz >= _g_n.y:
				lo = minf(lo, 0.0)
				hi = maxf(hi, 0.0)
			else:
				var k := (lz * _g_n.x + lx) * 2
				lo = minf(lo, _g_range[k])
				hi = maxf(hi, _g_range[k + 1])
			if _fading:
				lx = bx - _p_b0.x
				lz = bz - _p_b0.y
				if not _p_on or lx < 0 or lz < 0 or lx >= _p_n.x or lz >= _p_n.y:
					lo = minf(lo, 0.0)
					hi = maxf(hi, 0.0)
				else:
					var kp := (lz * _p_n.x + lx) * 2
					lo = minf(lo, _p_range[kp])
					hi = maxf(hi, _p_range[kp + 1])
	return Vector2(floorf(lo / RANGE_STEP) * RANGE_STEP, ceilf(hi / RANGE_STEP) * RANGE_STEP)


## GroundBlocksNative, or null (no native library: every node by the field's range, every version the field's).
static func _blocks() -> Object:
	if not _blocks_looked:
		_blocks_looked = true
		NativeLibrary.ensure()
		if ClassDB.class_exists(&"GroundBlocksNative"):
			_blocks_lib = ClassDB.instantiate(&"GroundBlocksNative")
	return _blocks_lib


static func _channels_of(image: Image) -> int:
	if image == null:
		return 1
	var fmt := image.get_format()
	return 3 if fmt == Image.FORMAT_RGBF else (2 if fmt == Image.FORMAT_RGF else 1)


static func _sync_sampler() -> void:
	var lib := _blocks()
	if lib == null:
		return
	if not _on or _image == null:
		lib.call(&"clear_field")
		return
	var has_prev := _prev_image != null
	var cur_data: PackedByteArray = _raw_data if not _raw_data.is_empty() else _image.get_data()
	var prev_data: PackedByteArray = PackedByteArray()
	if has_prev:
		prev_data = _prev_raw_data if not _prev_raw_data.is_empty() else _prev_image.get_data()
	lib.call(&"set_field", true, cur_data, _channels_of(_image), _origin, _step, _size,
		prev_data,
		_channels_of(_prev_image) if has_prev else 1,
		_prev_origin, _prev_step, _prev_size)


## Whether nodes are held over their own blocks now.
static func _blocks_hold() -> bool:
	return hill_blocks and _watching and _blocks() != null


## A field's block grid (empty when neither switch wants it or there is no library).
static func _build_grid(heights: Image, origin: Vector2, step: float, size: Vector2i, raw_data := PackedByteArray()) -> Dictionary:
	var lib := _blocks()
	if lib == null or not (hill_blocks or version_blocks):
		return {}
	var format := heights.get_format()
	var channels := 3 if format == Image.FORMAT_RGBF else (2 if format == Image.FORMAT_RGF else 1)
	var data: PackedByteArray = raw_data if not raw_data.is_empty() else heights.get_data()
	return lib.call(&"build", data, channels, size, origin, step, BLOCK)


## The field shown's grid becomes `grid` (empty: flat): blocks whose heights changed step their version and
## (a field fading in) step again with the fade; nodes over them are held again.
static func _set_grid(grid: Dictionary, fading_in: bool) -> void:
	var lib := _blocks()
	if lib == null or not (hill_blocks or version_blocks):
		return
	var tq := Time.get_ticks_usec()
	var changed: PackedInt32Array = lib.call(&"diff", _g_grid, grid)
	Probing.add("gh_b_diff", tq)
	_g_grid = grid
	if grid.is_empty():
		_g_b0 = Vector2i.ZERO
		_g_n = Vector2i.ZERO
		_g_range = PackedFloat32Array()
	else:
		_g_b0 = grid["b0"]
		_g_n = grid["n"]
		_g_range = grid["range"]
	if changed.is_empty():
		return
	tq = Time.get_ticks_usec()
	var keys: Array = []
	keys.resize(changed.size() / 2)
	for i in keys.size():
		keys[i] = Vector2i(changed[i * 2], changed[i * 2 + 1])
	_bump_blocks(keys)
	if fading_in and _fading:
		for k in keys:
			_fade_blocks[k] = true
	Probing.add("gh_b_bump", tq)
	Probing.count("gh_b_keys", keys.size())
	_requeue_blocks(keys, true)


static func _bump_blocks(keys: Array) -> void:
	if keys.is_empty():
		return
	_ver_count += 1
	for k in keys:
		_block_ver[k] = _ver_count
	if _block_ver.size() > BLOCK_VER_MAX:
		_prune_versions()


## Drops the versions of blocks off both grids and their 2-block ring (they grow as the player explores):
## those read _ver_floor from then on, the highest dropped, so no block's version goes back.
static func _prune_versions() -> void:
	var near := Rect2i(_g_b0 - Vector2i(2, 2), _g_n + Vector2i(4, 4))
	var near_p := Rect2i(_p_b0 - Vector2i(2, 2), _p_n + Vector2i(4, 4))
	for k: Vector2i in _block_ver.keys():
		if not near.has_point(k) and not (_fading and near_p.has_point(k)):
			_ver_floor = maxi(_ver_floor, int(_block_ver[k]))
			_block_ver.erase(k)


## A node's culling box: `flat` grown by its own blocks' range (cull_box); by the field's when it spans too
## many blocks, isn't in the tree, or --hill-bounds=field.
static func _hill_box(g: GeometryInstance3D, flat: AABB) -> AABB:
	if not hill_blocks or _blocks() == null or not g.is_inside_tree() or (_lo == 0.0 and _hi == 0.0):
		return grow(flat)
	var wb: AABB = g.global_transform * flat
	var x0 := floori(wb.position.x / BLOCK)
	var z0 := floori(wb.position.z / BLOCK)
	var x1 := maxi(floori((wb.end.x - 0.001) / BLOCK), x0)
	var z1 := maxi(floori((wb.end.z - 0.001) / BLOCK), z0)
	if (x1 - x0 + 1) * (z1 - z0 + 1) > BLOCK_NODE_MAX:
		return grow(flat)
	# A cliff's rock is seated by the terrace read CLIFF_TAP_REACH tiles out (cliff_seat), in the next
	# block maybe: its blocks and the ring round them, and room for the stretch.
	var low := cliff_fit and hill_cliff_room and bool(g.get_meta(META_LOW, false))
	if low:
		x0 -= 1
		z0 -= 1
		x1 += 1
		z1 += 1
	var rect := Rect2i(x0, z0, x1 - x0 + 1, z1 - z0 + 1)
	if not g.has_meta(META_BLOCKS) or g.get_meta(META_BLOCKS) != rect:
		g.set_meta(META_BLOCKS, rect)
		for bz in range(z0, z1 + 1):
			for bx in range(x0, x1 + 1):
				var k := Vector2i(bx, bz)
				var list: Variant = _block_nodes.get(k)
				if list == null:
					_block_nodes[k] = [g]
				else:
					(list as Array).append(g)
				_block_adds += 1
		if _block_adds > _block_prune_at:
			_prune_blocks()
	var r := _blocks_range(x0, z0, x1, z1)
	if r.x == 0.0 and r.y == 0.0:
		return flat
	var box := AABB(flat.position + Vector3(0.0, r.x, 0.0), flat.size + Vector3(0.0, r.y - r.x, 0.0))
	if low:
		# cliff_seat: low + y * max(1, terrace / 2), the terrace at most the range's height.
		var f := maxf(0.0, (r.y - r.x) * 0.5 - 1.0)
		var up := maxf(flat.end.y, 0.0) * f
		var down := maxf(-flat.position.y, 0.0) * f
		box.position.y -= down
		box.size.y += up + down
	return box


## Whether a node sits on the low ground (one of its materials, or a merged one's rows, has ground_low:
## a cliff's rock), as ModelLods.sits_low.
static func _sits_low(g: GeometryInstance3D) -> bool:
	if _low_material(g.material_override):
		return true
	var mesh: Mesh = null
	if g is MeshInstance3D:
		mesh = (g as MeshInstance3D).mesh
	elif g is MultiMeshInstance3D and (g as MultiMeshInstance3D).multimesh != null:
		mesh = (g as MultiMeshInstance3D).multimesh.mesh
	if mesh == null:
		return false
	for i in mesh.get_surface_count():
		if _low_material(mesh.surface_get_material(i)):
			return true
	return false


static func _low_material(m: Material) -> bool:
	if m == null:
		return false
	var all: Array = [m]
	if m.has_meta(&"f3d_rows"):
		all.append_array(m.get_meta(&"f3d_rows"))
	for row: Variant in all:
		if row is ShaderMaterial and (row as ShaderMaterial).get_shader_parameter("ground_low") == true:
			return true
	return false


## Chunks stream in and out over blocks whose heights stay: past twice what the last prune kept, the lists
## drop freed nodes, moved ones and repeats.
static var _block_adds := 0
static var _block_prune_at := 8192
const PRUNE_BLOCKS_USEC := 500
static var _prune_keys: Array = []
static var _prune_at := 0
static var _prune_total := 0


static func _prune_blocks() -> void:
	if native_apply:
		_start_prune_blocks()
		return
	var total := 0
	for k: Vector2i in _block_nodes.keys():
		total += _prune_one_block(k)
	_block_adds = total
	_block_prune_at = maxi(8192, total * 2)


static func _prune_one_block(k: Vector2i) -> int:
	var list: Variant = _block_nodes.get(k)
	if list == null:
		return 0
	var kept: Array = []
	var here := {}
	for node: Variant in list as Array:
		if not is_instance_valid(node):
			continue
		var r: Variant = (node as Node).get_meta(META_BLOCKS, null)
		var id := (node as Object).get_instance_id()
		if r is Rect2i and (r as Rect2i).has_point(k) and not here.has(id):
			here[id] = true
			kept.append(node)
	if kept.is_empty():
		_block_nodes.erase(k)
		return 0
	_block_nodes[k] = kept
	return kept.size()


static func _start_prune_blocks() -> void:
	if _prune_at < _prune_keys.size():
		return
	_prune_keys = _block_nodes.keys()
	_prune_at = 0
	_prune_total = 0
	if _prune_keys.is_empty():
		_block_adds = 0
		_block_prune_at = 8192
		return
	_block_prune_at = maxi(_block_prune_at, _block_adds + 4096)
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		_prune_blocks_step(1 << 30)
		return
	if not tree.process_frame.is_connected(_prune_blocks_on):
		tree.process_frame.connect(_prune_blocks_on)


static func _prune_blocks_on() -> void:
	_prune_blocks_step(PRUNE_BLOCKS_USEC)


static func _prune_blocks_step(budget_usec: int) -> void:
	var t0 := Time.get_ticks_usec()
	var n := _prune_keys.size()
	while _prune_at < n:
		var k: Vector2i = _prune_keys[_prune_at]
		_prune_at += 1
		_prune_total += _prune_one_block(k)
		if (_prune_at & 15) == 0 and Time.get_ticks_usec() - t0 >= budget_usec:
			return
	_block_adds = _prune_total
	_block_prune_at = maxi(8192, _prune_total * 2)
	_stop_prune_blocks()


static func _stop_prune_blocks() -> void:
	_prune_keys = []
	_prune_at = 0
	_prune_total = 0
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.process_frame.is_connected(_prune_blocks_on):
		tree.process_frame.disconnect(_prune_blocks_on)


## Whether a sliced _prune_blocks pass is still draining across frames (tests).
static func pruning_blocks() -> bool:
	return _prune_at < _prune_keys.size()


## Nodes over blocks `keys` held again, a slice a frame (`grows`: the bigger slice, their room may have grown).
static func _requeue_blocks(keys: Array, grows: bool) -> void:
	if not _blocks_hold():
		return
	if blocks_slice:
		# Sliced: the blocks' node lists are walked by _re_step, BLOCKS_SLICE_USEC a frame from the next frame on.
		_rk.append_array(keys)
		if grows:
			_re_grow = true
		_re_start()
		return
	var tw := Time.get_ticks_usec()
	var seen := {}
	for k in keys:
		_walk_block(k, seen, false)
	Probing.add("gh_b_walk", tw)
	Probing.count("gh_b_nodes", _re.size() - _re_at)
	if grows:
		_re_grow = true
	if _re_at < _re.size():
		tw = Time.get_ticks_usec()
		_re_step(GROW_USEC if _re_grow else walk_usec)
		Probing.add("gh_b_step", tw)
		_re_start()


## Block `k`'s node list tidied (freed, moved and repeated nodes dropped) and its nodes queued in _re. `seen`:
## instance id -> true (one call's nodes, not sliced) or -> the node's index in _re (`sliced`: queued again only
## when its last queueing was reheld already, since its block may have changed again after that).
static func _walk_block(k: Vector2i, seen: Dictionary, sliced: bool) -> void:
	var list: Variant = _block_nodes.get(k)
	if list == null:
		return
	var kept: Array = []
	var here := {}
	for node: Variant in list:
		if not is_instance_valid(node):
			continue
		var r: Variant = (node as Node).get_meta(META_BLOCKS, null)
		if not (r is Rect2i and (r as Rect2i).has_point(k)):
			continue  # held over other blocks since
		var id := (node as Object).get_instance_id()
		if here.has(id):
			continue
		here[id] = true
		kept.append(node)
		if sliced:
			if int(seen.get(id, -1)) < _re_at:
				seen[id] = _re.size()
				_re.append(node)
		elif not seen.has(id):
			seen[id] = true
			_re.append(node)
	if kept.is_empty():
		_block_nodes.erase(k)
	else:
		_block_nodes[k] = kept


## --gh-blocks-slice=on: a new field's changed blocks are not walked in set_field's frame (a 4K fly: 24-28 frames
## of 3-16 ms in `gh_blocks`, the blocks' node lists walked and the first 3 ms of reholds in the frame that also
## uploads the field); their lists are walked and their nodes held again from the next frame on,
## BLOCKS_SLICE_USEC a frame, keys first. The same boxes in the end (heights untouched: only when a node's
## culling box follows them). Off by default (night-perf iteration 7: the spikes went, worst 2.8 ms, but the
## slices' 1.5 ms frames added frames over 16.7 ms on the fly). Off: walked and the first GROW_USEC slice held in
## set_field's frame, as before.
static var blocks_slice := Switches.on("--gh-blocks-slice", native_apply)
const BLOCKS_SLICE_USEC := 1500
const NATIVE_BLOCKS_SLICE_USEC := 1000
## Changed blocks still to walk (sliced), from _rk_at on, and the ids queued from them (-> index in _re).
static var _rk: Array = []
static var _rk_at := 0
static var _rk_seen := {}


static func _re_start() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and (_re_at < _re.size() or _rk_at < _rk.size()) and not tree.process_frame.is_connected(_re_on):
		tree.process_frame.connect(_re_on)


static func _re_on() -> void:
	if blocks_slice and (_rk_at < _rk.size() or _re_grow):
		var tq := Time.get_ticks_usec()
		_re_step(NATIVE_BLOCKS_SLICE_USEC if native_apply else BLOCKS_SLICE_USEC)
		Probing.add("gh_b_slice", tq)
		return
	var grow_budget := NATIVE_GROW_USEC if native_apply else GROW_USEC
	_re_step(grow_budget if _re_grow else walk_usec)


static func _re_step(budget: int) -> void:
	var t0 := Time.get_ticks_usec()
	if _rk_at < _rk.size():
		while _rk_at < _rk.size():
			_walk_block(_rk[_rk_at], _rk_seen, true)
			_rk_at += 1
			if Time.get_ticks_usec() - t0 > budget:
				return
		_rk = []
		_rk_at = 0
	var n := _re.size()
	while _re_at < n:
		var node: Variant = _re[_re_at]
		_re_at += 1
		if is_instance_valid(node) and _watching:
			var g := node as GeometryInstance3D
			if g != null and g.has_meta(META_FLAT):
				var box := _hill_box(g, g.get_meta(META_FLAT))
				if g.custom_aabb != box:
					g.custom_aabb = box
					block_reholds += 1
		if (_re_at & 63) == 0 and Time.get_ticks_usec() - t0 > budget:
			return
	_re = []
	_re_at = 0
	_re_grow = false
	_rk_seen = {}
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.process_frame.is_connected(_re_on):
		tree.process_frame.disconnect(_re_on)


## Whether nodes are still being held over their blocks a slice a frame (tests).
static func reholding() -> bool:
	return _re_at < _re.size() or _rk_at < _rk.size()


## The square the field covers: Rect2(origin, size in tiles), or an empty Rect2 when off.
static func area() -> Rect2:
	if not _on:
		return Rect2()
	return Rect2(_origin, Vector2(_size) * _step)


## Tiles per texel of the active height field (1.0 when flat).
static func tile_step() -> float:
	return _step


## The height under a world point (x east, z south), in tiles. The same sum as the shaders'.
static func at(x: float, z: float) -> float:
	if not _on or _image == null:
		return 0.0
	var lib := _blocks()
	if lib != null:
		return float(lib.call(&"sample_at", x, z, _mix))
	if _floats.is_empty():
		return 0.0
	var h := _at_in_floats(_floats, _channels, _origin, _step, _size, x, z)
	if _mix < 1.0:
		var p := _at_in_floats(_prev_floats, _prev_channels, _prev_origin, _prev_step, _prev_size, x, z) if not _prev_floats.is_empty() else 0.0
		h = lerpf(p, h, _mix)
	return h


## What at() reads, for a native twin (AltIconsNative.set_field): [on, data, format, origin, step, size, prev data,
## prev format, prev origin, prev step, prev size] (prev data empty when there is no field faded from). The mix
## goes with each read (mix_now()), as it moves every frame of a fade without version() moving.
static func sample_state() -> Array:
	var on := _on and _image != null
	var prev := on and _prev_image != null
	var cur_data: PackedByteArray = PackedByteArray()
	if on:
		cur_data = _raw_data if not _raw_data.is_empty() else _image.get_data()
	var prev_data: PackedByteArray = PackedByteArray()
	if prev:
		prev_data = _prev_raw_data if not _prev_raw_data.is_empty() else _prev_image.get_data()
	return [on, cur_data, _image.get_format() if on else Image.FORMAT_RF,
		_origin, _step, _size, prev_data,
		_prev_image.get_format() if prev else Image.FORMAT_RF, _prev_origin, _prev_step, _prev_size]


## The fade's mix now (1 when no fade runs): at() blends the field faded from by it.
static func mix_now() -> float:
	return _mix


## The field's three channels under a world point, as the shaders' ground3_of: (the ground, the
## ground without its cliffs' terraces, how near a cliff 0-1). A field of one channel gives its
## height twice; one of one or two channels 0 for the third.
static func at3(x: float, z: float) -> Vector3:
	if not _on or _image == null:
		return Vector3.ZERO
	var lib := _blocks()
	if lib != null:
		var g_nat: Vector3 = lib.call(&"sample_at3", x, z, _mix)
		return g_nat
	if _floats.is_empty():
		return Vector3.ZERO
	var g := _at3_in_floats(_floats, _channels, _origin, _step, _size, x, z)
	if _mix < 1.0:
		var p := _at3_in_floats(_prev_floats, _prev_channels, _prev_origin, _prev_step, _prev_size, x, z) if not _prev_floats.is_empty() else Vector3.ZERO
		g = p.lerp(g, _mix)
	return g


## Half a tile: how far either side of a point the terraces' slope is read for the ground's normal
## (the shaders' GROUND_N_TERRACE).
const GROUND_N_TERRACE := 0.5


## The ground's shading normal at a world point, the CPU twin of the shaders' ground_n: the hills'
## slope across a texel either side; with a field's low ground and `cliff_normal`, the terraces' part
## half a tile either side (read a texel out, flat ground a tile or two in front of a cliff took the
## step's slope). Up when there is no field.
static func normal(x: float, z: float) -> Vector3:
	if not _on or _image == null:
		return Vector3.UP
	var e := maxf(_step, 0.5)
	if cliff_normal and _has_low(_image):
		var s := GROUND_N_TERRACE
		var xp := at3(x + e, z)
		var xm := at3(x - e, z)
		var zp := at3(x, z + e)
		var zm := at3(x, z - e)
		var xps := at3(x + s, z)
		var xms := at3(x - s, z)
		var zps := at3(x, z + s)
		var zms := at3(x, z - s)
		var sx := (xp.y - xm.y) / (2.0 * e) + ((xps.x - xps.y) - (xms.x - xms.y)) / (2.0 * s)
		var sz := (zp.y - zm.y) / (2.0 * e) + ((zps.x - zps.y) - (zms.x - zms.y)) / (2.0 * s)
		return Vector3(-sx, 1.0, -sz).normalized()
	var dx := at(x + e, z) - at(x - e, z)
	var dz := at(x, z + e) - at(x, z - e)
	return Vector3(-dx, 2.0 * e, -dz).normalized()


## The terrace's height near a point (the shaders' cliff_terrace_near): the most of the ground less
## the low ground at 8 points CLIFF_TAP_REACH tiles round it.
static func terrace_near(x: float, z: float) -> float:
	var d := 0.0
	for k in 8:
		var a := k * TAU / 8.0
		var g := at3(x + CLIFF_TAP_REACH * cos(a), z + CLIFF_TAP_REACH * sin(a))
		d = maxf(d, g.x - g.y)
	return d


## The shelf behind Nauvis's thin cliffs (the shaders' cliff_shelf, with the same three numbers), a model's part below
## CLIFF_SHELF_FROM: `y` is a code there, from CLIFF_SHELF_LIP (in the drawn ground) to CLIFF_SHELF_TOP (just under the
## level of the high ground). With next to no terrace it stays buried.
const CLIFF_SHELF_FROM := -0.5
const CLIFF_SHELF_TOP := -0.6
const CLIFF_SHELF_LIP := -1.0


static func cliff_shelf(y: float, high: float, low: float, terrace: float) -> float:
	var share := clampf((y - CLIFF_SHELF_LIP) / (CLIFF_SHELF_TOP - CLIFF_SHELF_LIP), 0.0, 1.0)
	var top := lerpf(high - 0.1 - 0.06 * terrace, maxf(high - 0.1, low + terrace - 0.03), share)
	return lerpf(low + y, top, smoothstep(0.1, 0.3, terrace))


## Where a cliff's vertex `y` tiles over its model's ground stands (the shaders' cliff_seat): on the
## low ground, grown with a terrace taller than 2 tiles (never smaller than Factorio's), never more
## than 0.1 tile under the high ground. Flat ground or no cliffs near: low + y, as before.
static func cliff_seat(y: float, high: float, low: float, terrace: float) -> float:
	if y < CLIFF_SHELF_FROM:
		return cliff_shelf(y, high, low, terrace)
	var f := maxf(1.0, terrace * 0.5)
	return maxf(low + y * f, high - 0.1)


## As cliff_seat for a cliff with a low scree foot (the shaders' cliff_wall_seat): 0 to 1 tile over the model's
## ground it rides just over the drawn ground, so a terrace's ramp in front of the face stays under it; not from 0.7
## of the way up the terrace on (rock buried behind the face).
static func cliff_wall_seat(y: float, high: float, low: float, terrace: float) -> float:
	if y < CLIFF_SHELF_FROM:
		return cliff_shelf(y, high, low, terrace)
	var f := maxf(1.0, terrace * 0.5)
	var over := 0.04 + 0.3 * y if y >= 0.0 and y <= 1.0 and high - low <= 0.7 * terrace else -0.1
	return maxf(low + y * f, high + over)


## The drawn height of a cliff model's point at world (x, z), `y` tiles over its model's ground: the
## CPU twin of the shaders' ground_lift_cliff (--cliff-fit=off: on the low ground, as before). `scree`: of
## ground_lift_cliff_wall (a material's cliff_wall: the generated wall, Placeholders' Nauvis pieces).
static func cliff_lift(x: float, y: float, z: float, scree := false) -> float:
	if not _on or _image == null:
		return y
	var g := at3(x, z)
	if not cliff_fit:
		return y + g.y
	return cliff_wall_seat(y, g.x, g.y, terrace_near(x, z)) if scree else cliff_seat(y, g.x, g.y, terrace_near(x, z))


## How near a cliff the ground is (0-1, a field's third channel), as the terrain's tint reads it.
static func cliff_near(x: float, z: float) -> float:
	return at3(x, z).z


## One channel (0 red, 1 green, 2 blue) under a point, bilinear: green is red where the image has
## none, blue 0 where it has none.
static func _at_in(image: Image, origin: Vector2, step: float, size: Vector2i, x: float, z: float, channel := 0) -> float:
	if image == null or image.is_empty():
		return 0.0
	var fmt := image.get_format()
	var ch := 3 if fmt == Image.FORMAT_RGBF else (2 if fmt == Image.FORMAT_RGF else 1)
	return _at_in_floats(image.get_data().to_float32_array(), ch, origin, step, size, x, z, channel)


static func _at_in_floats(floats: PackedFloat32Array, channels: int, origin: Vector2, step: float, size: Vector2i, x: float, z: float, channel := 0) -> float:
	if floats.is_empty() or size.x <= 0 or size.y <= 0:
		return 0.0
	if channel == 2 and channels < 3:
		return 0.0
	# Texel centres sit at origin + (i + 0.5) * step.
	var gx := (x - origin.x) / step - 0.5
	var gz := (z - origin.y) / step - 0.5
	if gx < -0.5 or gz < -0.5 or gx > size.x - 0.5 or gz > size.y - 0.5:
		return 0.0
	var ix := floori(gx)
	var iz := floori(gz)
	var fx := gx - ix
	var fz := gz - iz
	var x0 := clampi(ix, 0, size.x - 1)
	var x1 := clampi(ix + 1, 0, size.x - 1)
	var z0 := clampi(iz, 0, size.y - 1)
	var z1 := clampi(iz + 1, 0, size.y - 1)
	var c := 0 if (channel == 0 or (channel == 1 and channels < 2)) else channel
	var p00 := (z0 * size.x + x0) * channels + c
	var p10 := (z0 * size.x + x1) * channels + c
	var p01 := (z1 * size.x + x0) * channels + c
	var p11 := (z1 * size.x + x1) * channels + c
	var a := lerpf(floats[p00], floats[p10], fx)
	var b := lerpf(floats[p01], floats[p11], fx)
	return lerpf(a, b, fz)


static func _at3_in_floats(floats: PackedFloat32Array, channels: int, origin: Vector2, step: float, size: Vector2i, x: float, z: float) -> Vector3:
	if floats.is_empty() or size.x <= 0 or size.y <= 0:
		return Vector3.ZERO
	var gx := (x - origin.x) / step - 0.5
	var gz := (z - origin.y) / step - 0.5
	if gx < -0.5 or gz < -0.5 or gx > size.x - 0.5 or gz > size.y - 0.5:
		return Vector3.ZERO
	var ix := floori(gx)
	var iz := floori(gz)
	var fx := gx - ix
	var fz := gz - iz
	var x0 := clampi(ix, 0, size.x - 1)
	var x1 := clampi(ix + 1, 0, size.x - 1)
	var z0 := clampi(iz, 0, size.y - 1)
	var z1 := clampi(iz + 1, 0, size.y - 1)
	var i00 := (z0 * size.x + x0) * channels
	var i10 := (z0 * size.x + x1) * channels
	var i01 := (z1 * size.x + x0) * channels
	var i11 := (z1 * size.x + x1) * channels
	var r := lerpf(lerpf(floats[i00], floats[i10], fx), lerpf(floats[i01], floats[i11], fx), fz)
	var g := r if channels < 2 else lerpf(lerpf(floats[i00 + 1], floats[i10 + 1], fx), lerpf(floats[i01 + 1], floats[i11 + 1], fx), fz)
	var b := 0.0 if channels < 3 else lerpf(lerpf(floats[i00 + 2], floats[i10 + 2], fx), lerpf(floats[i01 + 2], floats[i11 + 2], fx), fz)
	return Vector3(r, g, b)


## A point lifted onto the ground: its y plus the height under it.
static func lift(p: Vector3) -> Vector3:
	return Vector3(p.x, p.y + at(p.x, p.z), p.z)


## Where a ray meets the ground: the flat ground's crossing, then walked onto the hills (a few
## steps along the ray, then halving back over the crossing). Null when it points away.
static func ray_hit(from: Vector3, dir: Vector3):
	var flat = Plane(Vector3.UP, 0.0).intersects_ray(from, dir)
	if not _on or flat == null or absf(dir.y) < 0.0001:
		return flat
	# Above ground at t = 0 (the camera); march until under it, then bisect.
	var d := dir.normalized()
	var t_flat: float = (flat - from).length()
	var lo := 0.0
	var hi := -1.0
	var t := maxf(t_flat - 64.0, 0.0)
	var step := 2.0
	var limit := t_flat + 64.0
	while t <= limit:
		var p := from + d * t
		if p.y <= at(p.x, p.z):
			hi = t
			break
		lo = t
		t += step
	if hi < 0.0:
		return flat
	for i in 12:
		var mid := (lo + hi) * 0.5
		var q := from + d * mid
		if q.y <= at(q.x, q.z):
			hi = mid
		else:
			lo = mid
	var hit := from + d * hi
	return Vector3(hit.x, 0.0, hit.z)


## A material for flat marks drawn over everything (no depth test), riding on the hills: the
## vertex colour, times `picture` when given. In place of an unshaded, see-through
## StandardMaterial3D with `no_depth_test`.
static func overlay_material(priority: int, picture: Texture2D = null) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = preload("res://shaders/ground_overlay.gdshader")
	m.render_priority = priority
	if picture != null:
		m.set_shader_parameter(&"picture", picture)
		m.set_shader_parameter(&"use_picture", true)
	return m


## A material for see-through marks on the ground that what stands in front hides, riding on the
## hills: `color`, times the vertex colour when `vertex_color`, at `priority`. In place of an
## unshaded, see-through StandardMaterial3D, which the hills' lift doesn't reach (the mark ends up
## inside raised ground).
static func mark_material(color: Color, vertex_color := true, priority := 0) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = preload("res://shaders/ground_mark.gdshader")
	m.render_priority = priority
	m.set_shader_parameter(&"tint", color)
	m.set_shader_parameter(&"vertex_color", vertex_color)
	return m
