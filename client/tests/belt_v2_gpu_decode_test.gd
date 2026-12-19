extends SceneTree
## Unit tests for client/tests/belt_v2_gpu_decode.gd:
## jump_hold (negative jump holds wa), blk1 < 0 hide sentinel hold, reset_gen kind clearing,
## and _apply_pages layer/size refusal accounting.

const GpuDecode := preload("res://tests/belt_v2_gpu_decode.gd")

var checks := 0
var fails := 0


func _ok(cond: bool, what: String) -> void:
	checks += 1
	if not cond:
		fails += 1
		push_error("belt_v2_gpu_decode_test: " + what)
		print("FAIL: " + what)


static func _make_rgba32f_img(w: int, h: int, texels: PackedFloat32Array) -> Image:
	var bytes := PackedByteArray()
	bytes.resize(w * h * 16)
	var fbytes := texels.to_byte_array()
	var n := mini(bytes.size(), fbytes.size())
	for i in n:
		bytes[i] = fbytes[i]
	return Image.create_from_data(w, h, false, Image.FORMAT_RGBAF, bytes)


static func _build_frame(clock_rel: float, item_texels: PackedFloat32Array, blk_texels: PackedFloat32Array,
		line_len: float, x0: float, x1: float, kind_key: int = 1, kind_top: int = 1, reset_gen: int = 0) -> Dictionary:
	var items_img := _make_rgba32f_img(512, 1, item_texels)
	var blocks_img := _make_rgba32f_img(256, 1, blk_texels)
	# Line 0: [pt_start=0, pt_n=1, len=line_len, drawn=1]
	var lines_img := _make_rgba32f_img(4, 1, PackedFloat32Array([0.0, 1.0, line_len, 1.0]))
	# Geo header at 0: [d0=0, dlen=line_len, pt_base=1 (since pts_start=1), n=2]; pt_base+0 at texel 1: [x0, 0, x1, 0]
	var geo_img := _make_rgba32f_img(4, 1, PackedFloat32Array([
		0.0, line_len, 1.0, 2.0,
		x0, 0.0, x1, 0.0,
	]))
	return {
		"reset_gen": reset_gen,
		"items_pages": {"all": true, "pages": [[0, items_img]]},
		"blocks_pages": {"all": true, "pages": [[0, blocks_img]]},
		"lines_img": lines_img,
		"geo_img": geo_img,
		"clock_rel": clock_rel,
		"height": 0.1,
		"pts_start": 1,
		"line_count": 1,
		"kinds": [[kind_key, 0, kind_top, 16]],
	}


func _test_jump_hold_and_step_modes() -> void:
	# Block 0 at t=10 -> place=0 (world x=0), and t=11 -> jump +3.0 tiles (place=768 -> world x=-3.0)
	# Distance = 3.0 tiles > jump_lim (0.5).
	var blk := PackedFloat32Array()
	blk.resize(32)
	# blk 0: [line=0, kf_n=2, ..., kf0=(10, 0, 0), kf1=(11, 768, 0)]
	blk[0] = 0.0
	blk[1] = 2.0
	blk[4] = 10.0
	blk[5] = 0.0
	blk[6] = 0.0
	blk[7] = 11.0
	blk[8] = 768.0
	blk[9] = 0.0
	# item 0: [from0=0, blk0=0, off0=0, ..., n_entries=1, uid20=42, lift=0, yaw=0]
	var itm := PackedFloat32Array()
	itm.resize(16)
	itm[0] = 0.0
	itm[1] = 0.0
	itm[2] = 0.0
	itm[12] = 1.0
	itm[13] = 42.0

	var gd_hold := _build_frame(10.75, itm, blk, 1024.0, 0.0, -4.0, 1, 1, 0)
	var dec := GpuDecode.new()
	_ok(is_equal_approx(dec.jump, -0.5), "default jump is -0.5 (jump_hold=on)")
	_ok(dec.apply(gd_hold), "apply(gd_hold) succeeded")
	var rows_hold: Array = dec.drawn_rows()
	_ok(rows_hold.size() == 1 and absf(float((rows_hold[0] as Array)[3]) - 0.0) < 1e-4,
		"jump=-0.5 holds wa (x=0.0) across >0.5t jump at frac=0.75 (got %s)" % str(rows_hold))

	# Positive jump = +0.5 steps to wb at frac >= 0.5
	dec.jump = 0.5
	dec.apply(gd_hold)
	var rows_step: Array = dec.drawn_rows()
	_ok(rows_step.size() == 1 and absf(float((rows_step[0] as Array)[3]) - (-3.0)) < 1e-4,
		"jump=+0.5 steps to wb (x=-3.0) at frac=0.75 (got %s)" % str(rows_step))

	# jump = 0.0 always lerps: 0.0 -> -3.0 at 0.75 = -2.25
	dec.jump = 0.0
	dec.apply(gd_hold)
	var rows_lerp: Array = dec.drawn_rows()
	_ok(rows_lerp.size() == 1 and absf(float((rows_lerp[0] as Array)[3]) - (-2.25)) < 1e-4,
		"jump=0.0 lerps across >0.5t jump at frac=0.75 (got %s)" % str(rows_lerp))


func _test_blk1_hide_sentinel_holds_wa_and_hides_at_from() -> void:
	# Block 0 moves linearly: t=10->p=256 (x=-1.0), t=11->p=512 (x=-2.0).
	# Item has entry0 (from=10, blk=0, off=0) and hide sentinel entry1 (from=11, blk=-1, off=0).
	var blk := PackedFloat32Array()
	blk.resize(16)
	blk[0] = 0.0
	blk[1] = 2.0
	blk[4] = 10.0
	blk[5] = 256.0
	blk[6] = 0.0
	blk[7] = 11.0
	blk[8] = 512.0
	blk[9] = 0.0
	var itm := PackedFloat32Array()
	itm.resize(16)
	itm[0] = 10.0
	itm[1] = 0.0
	itm[2] = 0.0
	itm[3] = 11.0
	itm[4] = -1.0
	itm[5] = 0.0
	itm[12] = 2.0
	itm[13] = 77.0

	var dec := GpuDecode.new()
	# Fractional tick t=10.5: blk1 < 0 must hold wa (x=-1.0) without gliding toward t=11
	dec.apply(_build_frame(10.5, itm, blk, 1024.0, 0.0, -4.0, 1, 1, 0))
	var rows_pre: Array = dec.drawn_rows()
	_ok(rows_pre.size() == 1 and absf(float((rows_pre[0] as Array)[3]) - (-1.0)) < 1e-4,
		"blk1 < 0 sentinel holds wa at t=10.5 (x=-1.0, got %s)" % str(rows_pre))

	# At ek.from=11.0: item must hide cleanly (0 visible drawn rows)
	dec.apply(_build_frame(11.0, itm, blk, 1024.0, 0.0, -4.0, 1, 1, 0))
	var rows_hide: Array = dec.drawn_rows()
	_ok(rows_hide.is_empty(),
		"blk1 < 0 sentinel hides item at ek.from=11.0 (got %d rows)" % rows_hide.size())


func _test_reset_gen_and_apply_pages_refused() -> void:
	var blk := PackedFloat32Array()
	blk.resize(16)
	blk[0] = 0.0
	blk[1] = 1.0
	blk[4] = 10.0
	blk[5] = 256.0
	var itm := PackedFloat32Array()
	itm.resize(16)
	itm[0] = 10.0
	itm[1] = 0.0
	itm[12] = 1.0
	itm[13] = 99.0

	var dec := GpuDecode.new()
	dec.apply(_build_frame(10.0, itm, blk, 1024.0, 0.0, -4.0, 1001, 1, 1))
	_ok(dec.kinds.has(1001) and not dec.kinds.has(2002),
		"initial reset_gen=1 registers kind 1001")

	# Apply new reset_gen=2 with only kind 2002 -> stale kind 1001 must be cleared!
	dec.apply(_build_frame(10.0, itm, blk, 1024.0, 0.0, -4.0, 2002, 1, 2))
	_ok(not dec.kinds.has(1001) and dec.kinds.has(2002),
		"reset_gen change clears previous kinds (kinds=%s)" % str(dec.kinds.keys()))

	# Out-of-range layer (layer=5), null image, and wrong image width (256 instead of 512) must increment dec.refused
	var bad_img := _make_rgba32f_img(256, 1, itm)
	var before_ref := dec.refused
	dec._apply_pages({"all": false, "pages": [[5, _make_rgba32f_img(512, 1, itm)], [0, null], [0, bad_img]]}, true)
	_ok(dec.refused == before_ref + 3,
		"_apply_pages refused counter increments on bad layer/null/dim (%d -> %d)" % [before_ref, dec.refused])


func _init() -> void:
	_test_jump_hold_and_step_modes()
	_test_blk1_hide_sentinel_holds_wa_and_hides_at_from()
	_test_reset_gen_and_apply_pages_refused()
	print("belt_v2_gpu_decode_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_gpu_decode_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)
