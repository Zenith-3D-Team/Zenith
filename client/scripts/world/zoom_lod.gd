extends RefCounted
## Zoom-based level of detail in normal play (`--zoom-lod`, on by default; `--zoom-lod=off` = the
## character-anchored distance LODs as before).
##
## In normal play (the angled view round the character) levels of detail were measured from the
## character: model levels from a point above it at the zoom's height in 12-tile steps
## (world.gd _update_lods, --char-lod-zoom), far chunks' merges at 140 / 98 / 70 tiles from it by
## three zoom tiers (far_chunks.gd CHAR_ZOOM_SCALE, over --far-merge-sooner's 1.3). Zoomed out that
## kept full detail on everything within ~43-54 tiles of the character, however small it was on
## screen (12 px a tile at the furthest default zoom): on the second PC there entities were ~11 ms
## of a 19 ms opaque pass (Pascal, 1080p, 140 tiles in view). With this on both go by the size
## things are drawn at:
##
## - Far merges (far_chunks.gd, the chunk as one simplified mesh, the coarsest level an entity has)
##   by the pixels a tile is drawn at, measured from the camera to the chunk's nearest point:
##   merged below `merge_px()` (MERGE_PX, --zoom-lod-px=<n>, times the Level of detail's merge
##   scale), whole again above `full_px()` (FULL_SHARE more: the hysteresis band). At 1080 lines
##   and the camera's 35 degrees that is 95 / 76 tiles from the camera, so the default zoom (whose
##   farthest ground is ~43 tiles away) and views up to ~65 tiles out never merge; at the furthest
##   default zoom (ground 116-199 tiles away, 9-15 px a tile) all of the view but the circle below does.
## - The circle round the character that never merges (far_chunks.gd NEAR_FOCUS, 40 tiles) shrinks
##   as its tiles get small on screen (near_radius: 40 tiles at 27 px a tile and up, NEAR_MIN 16 at
##   18 px and below, --zoom-lod-near=<tiles>), its edge's band a quarter of it, so the furthest zoom
##   keeps 16-20 tiles round the character whole, not 28-34, much as Level of detail Low does.
## - Model levels (chunk_view.gd update_lods) from the camera, a pixel's size at each chunk's
##   nearest point, as the Cinematic camera and first person already pick them; chunks within
##   NEAR_GUARD tiles of the character take the finer of that and the old character measure, so
##   close views keep the detail they had.
##
## Pixels are counted on the picture's lines up to MAX_LINES (the window, not the render scale, so
## a lower render scale or an upscaler doesn't merge sooner, and 1440p/4K merge where 1080p does).
##
## Seamless: a merge or unmerge cross-fades (`--zoom-lod-fade=off`: switched at once as before)
## through the same 4x4 screen door the model levels use (f3d_lod_fade), timed by the shaders'
## f3d_time clock so the main thread sets each MultiMesh's fade twice a switch (start, end), not every
## frame: fade values past FADE_TIMED encode the start time (fade_in_value / fade_out_value).
## Shadows: the merged mesh casts from the fade's start and the whole MultiMeshes until its end
## (a shadow map is a union, nothing doubles), so the shadow changes shape once, under the fade.

const Switches := preload("res://scripts/switches.gd")

## Pixels a tile at the chunk's nearest point below which a far chunk merges (at Medium's scale 1):
## 18 px is 95 tiles from the camera at 35 degrees and 1080 lines (76 whole again).
const MERGE_PX := 18.0
## The band above it before a merged chunk is whole again: FULL_SHARE times merge_px().
const FULL_SHARE := 1.25
## Lines a picture is counted as at most (far_chunks.gd and BeltLods count the same).
const MAX_LINES := 1080.0
## Tiles round the character where model levels keep at least their old (character-anchored) detail.
const NEAR_GUARD := 40.0
## The circle round the character never merged (far_chunks.gd NEAR_FOCUS, 40 tiles) shrinks to this
## once its tiles are merge_px() on screen (--zoom-lod-near=<tiles>), whole from NEAR_SHARE times that.
const NEAR_MIN := 16.0
const NEAR_SHARE := 1.5
## The hysteresis band at the circle's edge: NEAR_SLACK_SHARE of its radius, at least NEAR_SLACK_MIN tiles
## (far_chunks.gd's own band, up to 12 tiles, otherwise kept a 16-tile circle 28 wide).
const NEAR_SLACK_SHARE := 0.25
const NEAR_SLACK_MIN := 4.0
## A merge's or unmerge's cross-fade (seconds); the shaders' F3D_ZFADE_SECONDS is the same.
const FADE_SECONDS := 0.4
## f3d_lod_fade values from here up (or down from its negative) are a timed fade.
const FADE_TIMED := 10.0
## The shaders' clock wraps here (rendering/limits/time/time_rollover_secs, 3600 by default).
const ROLLOVER := 3600.0

static var on := Switches.on("--zoom-lod")
static var fade_on := Switches.on("--zoom-lod-fade")
static var px := _px_arg()
static var near_min := _near_arg()


static func _near_arg() -> float:
	var v := Switches.value("--zoom-lod-near", "")
	if v == "" or not v.is_valid_float():
		return NEAR_MIN
	return clampf(float(v), 0.0, 256.0)


static func _px_arg() -> float:
	var v := Switches.value("--zoom-lod-px", "")
	if v == "" or not v.is_valid_float():
		return MERGE_PX
	return clampf(float(v), 1.0, 64.0)


## Re-reads the switches (tests).
static func reload() -> void:
	on = Switches.on("--zoom-lod")
	fade_on = Switches.on("--zoom-lod-fade")
	px = _px_arg()
	near_min = _near_arg()


## Pixels a tile below which a chunk merges, for the Level of detail's merge scale.
static func merge_px(scale := 1.0) -> float:
	return px * clampf(scale, 0.35, 3.5)


static func full_px(scale := 1.0) -> float:
	return merge_px(scale) * FULL_SHARE


## The circle round the character kept whole (tiles) when its tiles are `focus_px` on screen: `full`
## (far_chunks.gd NEAR_FOCUS) from NEAR_SHARE times merge_px() up, near_min at merge_px() and below.
static func near_radius(focus_px: float, full: float, scale := 1.0) -> float:
	var lo := minf(near_min, full)
	var t := smoothstep(merge_px(scale), merge_px(scale) * NEAR_SHARE, focus_px)
	return lerpf(lo, full, t)


## The lines a picture `lines` tall is counted as.
static func counted(lines: float) -> float:
	return clampf(lines, 1.0, MAX_LINES)


## The picture's lines for the camera's viewport (its window's height, not the render scale's).
static func picture_lines(vp: Viewport) -> float:
	if vp == null:
		return MAX_LINES
	if vp is Window:
		return float((vp as Window).size.y)
	return vp.get_visible_rect().size.y


## Pixels a tile at `distance` tiles from a perspective camera of `fov` degrees, `lines` tall.
static func px_at(distance: float, fov: float, lines: float) -> float:
	var focal := counted(lines) / maxf(2.0 * tan(deg_to_rad(clampf(fov, 1.0, 179.0)) * 0.5), 0.001)
	return focal / maxf(distance, 0.001)


## Pixels a tile in an orthographic view `size` tiles tall, `lines` tall.
static func px_ortho(size: float, lines: float) -> float:
	return counted(lines) / maxf(size, 0.001)


## [merge distance, whole-again distance] from a perspective camera (tiles).
static func distances(fov: float, lines: float, scale := 1.0) -> Vector2:
	var focal := counted(lines) / maxf(2.0 * tan(deg_to_rad(clampf(fov, 1.0, 179.0)) * 0.5), 0.001)
	return Vector2(focal / merge_px(scale), focal / full_px(scale))


## Whether a chunk at `tile_px` pixels a tile is merged, from `was_far` (the band keeps it).
static func merged_at(tile_px: float, was_far: bool, scale := 1.0) -> bool:
	if tile_px < merge_px(scale):
		return true
	if tile_px > full_px(scale):
		return false
	return was_far


## f3d_lod_fade for a fade in (0 -> shown) starting at the shaders' clock `now`.
static func fade_in_value(now: float) -> float:
	return FADE_TIMED + fposmod(now, ROLLOVER)


## f3d_lod_fade for a fade out (shown -> gone) starting at `now`.
static func fade_out_value(now: float) -> float:
	return -(FADE_TIMED + fposmod(now, ROLLOVER))


## What a timed fade value shows at clock `now`, as the shaders work it out: [0, 1] fading in
## (1 whole), [2, 3] fading out (2 whole, 3 gone); other values as they are.
static func shown(value: float, now: float) -> float:
	if value >= FADE_TIMED:
		return clampf(fposmod(now - (value - FADE_TIMED), ROLLOVER) / FADE_SECONDS, 0.0, 1.0)
	if value <= -FADE_TIMED:
		return 2.0 + clampf(fposmod(now - (-value - FADE_TIMED), ROLLOVER) / FADE_SECONDS, 0.0, 1.0)
	return value
