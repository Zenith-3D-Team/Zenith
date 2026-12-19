extends RefCounted
## Texture mip streaming bridge for Godot 4.8's `TextureStreaming` singleton with
## distance-tiered mip-0 eviction/reload for runtime chunk and prototype textures
## (`--tex-mip-stream=off` disables all eviction).

const Switches := preload("res://scripts/switches.gd")

const TIER0_DISTANCE := 48.0
const TIER1_DISTANCE := 96.0
const HYSTERESIS := 8.0
const MAX_TIER := 2

const STREAMING_ENABLED_SETTING := "rendering/textures/streaming/enabled"

var _entries: Dictionary = {}
var evictions: int = 0
var reloads: int = 0


## True unless `--tex-mip-stream=off` is set.
static func enabled() -> bool:
	return Switches.on("--tex-mip-stream")


## Godot 4.8's `TextureStreaming` engine singleton.
static func streaming_singleton() -> Object:
	return Engine.get_singleton(&"TextureStreaming")


## True when `--tex-mip-stream` is on and Godot's texture streaming project setting is on.
static func streaming_active() -> bool:
	if not enabled():
		return false
	return bool(ProjectSettings.get_setting(STREAMING_ENABLED_SETTING, true))


## Bytes currently used by Godot 4.8's `TextureStreaming`.
static func memory_budget_bytes_used() -> int:
	return int(streaming_singleton().call(&"get_memory_budget_bytes_used"))


## Overrides Godot 4.8's `TextureStreaming` memory budget (MB); no-op when disabled.
static func set_memory_budget_mb(mb: int) -> bool:
	if not streaming_active():
		return false
	streaming_singleton().set(&"memory_budget_mb_override", maxi(0, mb))
	return true


## Overrides Godot 4.8's `TextureStreaming` min/max mip LOD (`-1` clears override); no-op when disabled.
static func set_lod_override(min_lod: int, max_lod: int = -1) -> bool:
	if not streaming_active():
		return false
	var s := streaming_singleton()
	s.set(&"min_lod_override", clampi(min_lod, -1, 13))
	s.set(&"max_lod_override", clampi(max_lod, -1, 13))
	return true


## Flushes Godot 4.8's `TextureStreaming`; no-op when disabled.
static func flush() -> void:
	if not streaming_active():
		return
	streaming_singleton().call(&"flush_texture_streaming")


## Computes distance-based mip tier (`0` = full mip 0, `1` = mip 1+, `2` = mip 2+) with hysteresis.
## Always returns `0` when `--tex-mip-stream=off`.
static func tier_for_distance(distance: float, current_tier: int = 0, tier0_dist: float = TIER0_DISTANCE, tier1_dist: float = TIER1_DISTANCE, hysteresis: float = HYSTERESIS) -> int:
	if not enabled():
		return 0
	if current_tier <= 0:
		if distance > tier1_dist:
			return 2
		if distance > tier0_dist:
			return 1
		return 0
	if current_tier == 1:
		if distance > tier1_dist:
			return 2
		if distance < tier0_dist - hysteresis:
			return 0
		return 1
	if distance < tier0_dist - hysteresis:
		return 0
	if distance < tier1_dist - hysteresis:
		return 1
	return 2


## Tracks a texture at `world_pos` for distance-tiered mip-0 eviction/reload.
func track(key: Variant, texture: Texture2D, world_pos: Vector2, full_image: Image = null, reload_cb: Callable = Callable()) -> void:
	if texture == null:
		return
	var img: Image = full_image
	if img == null and texture is ImageTexture:
		img = (texture as ImageTexture).get_image()
	_entries[key] = {
		"texture": texture,
		"pos": world_pos,
		"full_image": img,
		"reload_cb": reload_cb,
		"tier": 0,
	}


func untrack(key: Variant) -> void:
	_entries.erase(key)


func clear() -> void:
	_entries.clear()


func entry_tier(key: Variant) -> int:
	if not _entries.has(key):
		return -1
	var entry: Dictionary = _entries[key]
	return int(entry.get("tier", 0))


## Evicts mip 0 on `key` down to `target_tier` (`1..MAX_TIER`). Returns true when tier changed.
func evict_mip0(key: Variant, target_tier: int = 1) -> bool:
	if not enabled() or not _entries.has(key):
		return false
	var entry: Dictionary = _entries[key]
	return _apply_tier(entry, clampi(target_tier, 1, MAX_TIER))


## Reloads mip 0 on `key` back to full resolution (`tier 0`). Returns true when tier changed.
func reload_mip0(key: Variant) -> bool:
	if not _entries.has(key):
		return false
	var entry: Dictionary = _entries[key]
	return _apply_tier(entry, 0)


## Updates every tracked texture's mip tier from `focus_pos`. Returns number of textures whose tier changed.
func update_tiers(focus_pos: Vector2, tier0_dist: float = TIER0_DISTANCE, tier1_dist: float = TIER1_DISTANCE, hysteresis: float = HYSTERESIS) -> int:
	var changed: int = 0
	for key: Variant in _entries:
		var entry: Dictionary = _entries[key]
		var pos: Vector2 = entry["pos"]
		var prev_tier: int = int(entry.get("tier", 0))
		var want_tier: int = tier_for_distance(focus_pos.distance_to(pos), prev_tier, tier0_dist, tier1_dist, hysteresis)
		if want_tier != prev_tier and _apply_tier(entry, want_tier):
			changed += 1
	return changed


func _apply_tier(entry: Dictionary, want_tier: int) -> bool:
	var prev_tier: int = int(entry.get("tier", 0))
	if want_tier == prev_tier:
		return false
	var tex: Texture2D = entry["texture"]
	if tex == null:
		return false
	if "min_lod_override" in tex:
		tex.set(&"min_lod_override", want_tier)
	elif tex is ImageTexture:
		var img_tex: ImageTexture = tex as ImageTexture
		var full_img: Image = entry.get("full_image")
		if want_tier <= 0:
			if full_img == null:
				var cb: Callable = entry.get("reload_cb", Callable())
				if cb.is_valid():
					var loaded: Variant = cb.call()
					if loaded is Image:
						full_img = loaded as Image
						entry["full_image"] = full_img
			if full_img == null or full_img.is_empty():
				return false
			img_tex.set_image(full_img)
		else:
			if full_img == null:
				full_img = img_tex.get_image()
				if full_img != null:
					entry["full_image"] = full_img
			if full_img == null or full_img.is_empty():
				return false
			var mip_img := _image_for_tier(full_img, want_tier)
			if mip_img == null or mip_img.is_empty():
				return false
			img_tex.set_image(mip_img)
	else:
		return false
	entry["tier"] = want_tier
	if prev_tier == 0 and want_tier > 0:
		evictions += 1
	elif prev_tier > 0 and want_tier == 0:
		reloads += 1
	return true


static func _image_for_tier(full_img: Image, tier: int) -> Image:
	if full_img == null or tier <= 0:
		return full_img
	var w: int = maxi(1, full_img.get_width() >> tier)
	var h: int = maxi(1, full_img.get_height() >> tier)
	var copy: Image = full_img.duplicate() as Image
	if copy == null:
		return null
	if copy.is_compressed():
		copy.decompress()
	copy.resize(w, h, Image.INTERPOLATE_BILINEAR)
	if full_img.has_mipmaps():
		copy.generate_mipmaps()
	return copy


func stats() -> Dictionary:
	var t0: int = 0
	var t1: int = 0
	var t2: int = 0
	for key: Variant in _entries:
		var entry: Dictionary = _entries[key]
		var t: int = int(entry.get("tier", 0))
		if t <= 0:
			t0 += 1
		elif t == 1:
			t1 += 1
		else:
			t2 += 1
	return {
		"tracked": _entries.size(),
		"tier0": t0,
		"tier1": t1,
		"tier2": t2,
		"evictions": evictions,
		"reloads": reloads,
		"streaming_active": streaming_active(),
		"memory_budget_bytes_used": memory_budget_bytes_used(),
	}
