extends RefCounted
## GPU driver for Belt v2 drawing (`--belt-v2-draw=gpu`, belt_lines_draw_gpu.cpp, belt_lines_v2.gdshaderinc):
## uploads BeltLinesDrawNative's incremental layered GPU tables (`f3d_v2_items`, `f3d_v2_blocks`, `f3d_v2_lines`,
## `f3d_v2_geo`, `f3d_v2_params`), syncs ItemCards (`record_tex = 2`, zero-upload identity MultiMeshes), drives
## native sliced LOD re-banding, and optionally runs Band <= mv_max_band CPU MV buffers (`--belt-v2-gpu-mv=auto|off`).

const ItemCards := preload("res://scripts/world/item_cards.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")
const BeltMv := preload("res://scripts/world/belt_mv.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const Switches := preload("res://scripts/switches.gd")

const LOD_EVERY := 0.25

## --belt-v2-gpu-mv=auto|off (default auto): Band <= mv_max_band moving kinds use ItemCards.put_mv when TAA/FSR2 is active.
static var mv_mode := Switches.value("--belt-v2-gpu-mv", "auto")
## --belt-v2-gpu-layer-cap=on|off (default on): the items' and blocks' tables (Texture2DArray) keep their layers within the
## device's most (RenderingDevice LIMIT_MAX_TEXTURE_ARRAY_LAYERS, 2048 on many GPUs) by taller pages past it; off = before
## (pages of one row whatever their number: past the limit the texture is refused and nothing is drawn)
static var layer_cap := Switches.on("--belt-v2-gpu-layer-cap")

var _native: RefCounted = null
var _cards: Node = null
var _kind_cb: Callable
var _reset_kinds_cb: Callable

var _active_keys := {}  # kind key -> [base, top, cap] (kept synced for epoch rebuilds & tests)
var _undressed_kinds := {}  # base item id -> true while waiting for async model/icon dress
var _bounds := AABB()
var _cards_epoch := -1
var _reset_gen_sent := -1

var _lod_timer := LOD_EVERY
var _lod_split_sent := false
var _lod_d1_sent := -1.0
var _lod_d2_sent := -1.0
var _lod_jit_sent := Vector2.ZERO
var _lod_anchor_sent := Vector3.INF

var _env_mv_on := false
var _env_anchor := Vector3.INF
var _env_use_char := false
var _env_casts_shadow := false
var _env_shadow_ref := Vector3.ZERO
var _env_shadow_within := 0.0

var last_upload_bytes := 0
var last_rebanded := 0
var last_skipped := false


func _init(native: RefCounted, cards: Node, kind_cb: Callable = Callable(), reset_kinds_cb: Callable = Callable()) -> void:
	_native = native
	_cards = cards
	_kind_cb = kind_cb
	_reset_kinds_cb = reset_kinds_cb
	if _cards != null:
		_cards_epoch = int(_cards.get("epoch"))
	if _native != null:
		ItemCards.apply_band_hyst(_native)
		if _native.has_method("set_band_ready_guard"):
			_native.call("set_band_ready_guard", ItemCards.band_ready_guard)
		if _native.has_method("set_band_readiness_active"):
			_native.call("set_band_readiness_active", ItemCards.band_ready_guard)
	if layer_cap and _native != null and _native.has_method("set_gpu_max_layers"):
		var layers := max_texture_layers()
		if layers > 0:
			_native.call("set_gpu_max_layers", layers)
			print("[belt-v2] GPU tables capped at %d texture array layers" % layers)


## The device's most texture array layers, 0 when there is no RenderingDevice (headless, Compatibility).
static func max_texture_layers() -> int:
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		return 0
	return int(rd.limit_get(RenderingDevice.LIMIT_MAX_TEXTURE_ARRAY_LAYERS))


func set_env(mv_on: bool, anchor: Vector3, use_char: bool, casts_shadow: bool, shadow_ref: Vector3, shadow_within: float) -> void:
	_env_mv_on = mv_on
	_env_anchor = anchor
	_env_use_char = use_char
	_env_casts_shadow = casts_shadow
	_env_shadow_ref = shadow_ref
	_env_shadow_within = shadow_within
	if _cards != null:
		if bool(_cards.get("casts_shadow")) != casts_shadow:
			_cards.set("casts_shadow", casts_shadow)
		if shadow_ref != Vector3.INF and shadow_within >= 0.0:
			_cards.call("update_shadow_cam", shadow_ref, shadow_within)


func on_attach() -> void:
	if _native != null:
		if _native.has_method("set_band_readiness_active"):
			_native.call("set_band_readiness_active", ItemCards.band_ready_guard)
	_active_keys.clear()
	_undressed_kinds.clear()
	_bounds = AABB()
	_reset_gen_sent = -1
	_lod_timer = LOD_EVERY
	_lod_d1_sent = -1.0
	_lod_d2_sent = -1.0
	_lod_anchor_sent = Vector3.INF
	last_upload_bytes = 0
	last_rebanded = 0
	last_skipped = false


func undressed_items() -> PackedInt64Array:
	var out := PackedInt64Array()
	for id_v in _undressed_kinds.keys():
		out.append(int(id_v))
	return out


func clear() -> void:
	var cards_arg: Variant = _cards if _cards != null and is_instance_valid(_cards) else null
	if _native != null and _native.has_method("gpu_upload_reset"):
		_native.call("gpu_upload_reset", cards_arg, true)
	else:
		RenderingServer.global_shader_parameter_set(&"f3d_v2_params", Vector4.ZERO)
		RenderingServer.global_shader_parameter_set(&"f3d_v2_items", null)
		RenderingServer.global_shader_parameter_set(&"f3d_v2_blocks", null)
		RenderingServer.global_shader_parameter_set(&"f3d_v2_lines", null)
		RenderingServer.global_shader_parameter_set(&"f3d_v2_geo", null)
	if _native != null and _native.has_method("set_band_readiness_active"):
		_native.call("set_band_readiness_active", ItemCards.band_ready_guard)
	_active_keys.clear()
	_undressed_kinds.clear()
	_bounds = AABB()
	_reset_gen_sent = -1
	_lod_timer = LOD_EVERY
	_lod_d1_sent = -1.0
	_lod_d2_sent = -1.0
	_lod_anchor_sent = Vector3.INF
	last_upload_bytes = 0
	last_rebanded = 0
	last_skipped = false


func apply_debug_item_settings(rebuild_kinds: bool) -> void:
	if rebuild_kinds and _cards != null:
		_active_keys.clear()
		_undressed_kinds.clear()
		_cards_epoch = int(_cards.get("epoch"))
	_lod_timer = 999.0
	_lod_d1_sent = -1.0
	_lod_d2_sent = -1.0
	_lod_anchor_sent = Vector3.INF


func prepare_frame(camera: Camera3D, dt: float) -> Dictionary:
	if _native == null or _cards == null:
		return {}
	var cur_epoch := int(_cards.get("epoch"))
	if cur_epoch != _cards_epoch:
		_cards_epoch = cur_epoch
		if _reset_kinds_cb.is_valid():
			_reset_kinds_cb.call()
		_undressed_kinds.clear()
		for key_v in _active_keys.keys():
			var meta: Array = _active_keys[key_v]
			var k := int(key_v)
			var base_id := ItemCards.item_of(k)
			if _kind_cb.is_valid():
				_kind_cb.call(base_id)
				if not bool(_cards.call("dressed", base_id)):
					_undressed_kinds[base_id] = true
			elif not bool(_native.call("sync_kind_info", base_id, _cards)):
				_undressed_kinds[base_id] = true
			var kb: AABB = (meta[3] as AABB) if meta.size() > 3 else _bounds
			_cards.call("put_records", k, int(meta[0]), int(meta[1]), int(meta[2]), kb)
	elif not _undressed_kinds.is_empty():
		for id_v in _undressed_kinds.keys():
			var base_id := int(id_v)
			if bool(_cards.call("dressed", base_id)):
				_undressed_kinds.erase(id_v)
				if _kind_cb.is_valid():
					_kind_cb.call(base_id)
				else:
					_native.call("sync_kind_info", base_id, _cards)

	# 1. Push LOD thresholds & anchor to native before gpu_frame so new/migrated items land in the right band
	_lod_timer += dt
	var want_lod := _lod_timer >= LOD_EVERY or _lod_d1_sent < -0.5
	var use_split := bool(_cards.get("allow_lod")) and bool(_cards.get("split_bands")) \
			and ItemCards.lod_split and ItemCards.lod_mode == "distance" and ItemModels.item_geom_lod
	var cam_ok := camera != null and is_instance_valid(camera)
	var anchor := _env_anchor if (_env_use_char and _env_anchor != Vector3.INF) else (camera.global_position if cam_ok else Vector3.ZERO)
	if want_lod:
		_lod_timer = 0.0
		var vp: Viewport = camera.get_viewport() if cam_ok else null
		var vp_h := vp.get_visible_rect().size.y if vp != null else 1080.0
		var th: Vector2
		if ItemCards.forced_lod_tier >= 0:
			th = ItemCards._forced_thresholds(ItemCards.forced_lod_tier)
		elif _env_use_char and _env_anchor != Vector3.INF:
			th = ItemCards.zoom_character_thresholds(camera if cam_ok else null, vp_h, _env_anchor)
		else:
			th = ItemCards.distance_thresholds(camera if cam_ok else null, vp_h)
		var jit := ItemCards._lod_jitters(th.x, th.y)
		if use_split != _lod_split_sent or not ItemCards._same_dist(th.x, _lod_d1_sent) \
				or not ItemCards._same_dist(th.y, _lod_d2_sent) or jit != _lod_jit_sent \
				or anchor.distance_squared_to(_lod_anchor_sent) > 0.25:
			_lod_split_sent = use_split
			_lod_d1_sent = th.x
			_lod_d2_sent = th.y
			_lod_jit_sent = jit
			_lod_anchor_sent = anchor
			_native.call("set_lod_bands", use_split, anchor, th.x, th.y, jit)
	elif use_split and anchor.distance_squared_to(_lod_anchor_sent) > 0.25:
		_lod_anchor_sent = anchor
		_native.call("set_lod_bands", use_split, anchor, _lod_d1_sent, _lod_d2_sent, _lod_jit_sent)

	var want_mv := _env_mv_on and mv_mode != "off"
	var mv_band := BeltMv.max_band
	return {"want_mv": want_mv, "mv_band": mv_band, "want_lod": want_lod, "anchor": anchor}


func apply_staged(staged_ok: bool, camera: Camera3D, prep: Dictionary, nat_us: int) -> PackedInt64Array:
	if not staged_ok or _native == null or _cards == null:
		last_upload_bytes = 0
		last_skipped = true
		return PackedInt64Array([nat_us, 0, 0])
	var want_mv := bool(prep.get("want_mv", false))
	var mv_band := int(prep.get("mv_band", BeltMv.max_band))
	var want_lod := bool(prep.get("want_lod", false))
	var anchor: Vector3 = prep.get("anchor", Vector3.ZERO) as Vector3

	var tu0 := Time.get_ticks_usec()
	var res: Dictionary = _native.call("gpu_apply_staged", _cards, want_mv, mv_band, GroundHeight._lo, GroundHeight._hi)
	if bool(res.get("reset_triggered", false)):
		_active_keys.clear()
		_undressed_kinds.clear()
	# Only an applied frame can take coverage from far icons. Missing snapshots
	# return ok=false even when staging succeeded. Real zero-item frames return ok=true.
	last_skipped = not bool(res.get("ok", false))
	if last_skipped:
		last_upload_bytes = 0
		return PackedInt64Array([nat_us, 0, 0])
	_reset_gen_sent = int(res.get("reset_gen", 0))
	last_rebanded = int(res.get("rebanded", 0))
	var up_bytes := int(res.get("up_bytes", 0))
	ItemCards.upload_bytes += up_bytes
	last_upload_bytes = up_bytes
	_bounds = res.get("bounds", AABB()) as AABB
	var kind_metas: Array = res.get("kind_metas", [])
	for km_v in kind_metas:
		var km := km_v as Array
		var key := int(km[0])
		var top := int(km[2])
		if top > 0:
			var kb: AABB = (km[4] as AABB) if km.size() > 4 else _bounds
			_active_keys[key] = [int(km[1]), top, int(km[3]), kb]
		else:
			_active_keys.erase(key)
	var undressed: Array = res.get("undressed", [])
	for id_v in undressed:
		_undressed_kinds[int(id_v)] = true
	var tu1 := Time.get_ticks_usec()
	Probing.add("v2d_gpu_upload", tu0)

	# 6. Update ItemCards distance LOD uniforms/proxies on LOD tick
	var tl0 := Time.get_ticks_usec()
	if want_lod and camera != null and is_instance_valid(camera):
		var vp: Viewport = camera.get_viewport()
		var vp_h := vp.get_visible_rect().size.y if vp != null else 1080.0
		_cards.call("update_distance_lod", camera, vp_h, _bounds, anchor, _env_use_char)
		Probing.add("v2d_gpu_lod", tl0)
	var tl1 := Time.get_ticks_usec()
	return PackedInt64Array([nat_us, tu1 - tu0, tl1 - tl0])


func frame(line_ids: PackedInt64Array, drawn_tick: float, camera: Camera3D, dt: float) -> PackedInt64Array:
	var prep := prepare_frame(camera, dt)
	if prep.is_empty():
		return apply_staged(false, camera, prep, 0)
	# 2. Native incremental GPU table update (synchronous path)
	var t0 := Time.get_ticks_usec()
	var ok := bool(_native.call("gpu_stage_frame", line_ids, drawn_tick, bool(prep["want_mv"]), int(prep["mv_band"])))
	var t1 := Time.get_ticks_usec()
	Probing.add("v2d_gpu_native", t0)
	return apply_staged(ok, camera, prep, t1 - t0)
