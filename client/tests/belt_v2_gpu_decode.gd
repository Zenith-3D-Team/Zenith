extends RefCounted
## (v2-rebuild-frame) What the GPU draws of belt v2, from what is uploaded: keeps a copy of the tables exactly as
## BeltLinesDrawNative.gpu_apply_staged() hands them to the RenderingServer (`f3d_v2_items` / `f3d_v2_blocks` layers,
## `f3d_v2_lines`, `f3d_v2_geo`, `f3d_v2_params`, each kind's record range) from gpu_frame()'s dictionary, and places
## every slot as belt_lines_v2.gdshaderinc's v2_place_slot() does (a line-for-line twin of the shader, float32 as there).
## Used by belt_lab_runner.gd (`--belt-lab-draw=gpu`) and belt_v2_gpu_decode_test.gd. A layer update the texture
## would refuse (no such layer, another size) is dropped as the GPU would drop it and counted in `refused`.

var items: Array = []  # [PackedFloat32Array] a layer each
var items_w := 0
var items_h := 0
var blocks: Array = []
var blocks_w := 0
var blocks_h := 0
var lines := PackedFloat32Array()
var geo := PackedFloat32Array()
var params := Vector4.ZERO
var kinds := {}  # key -> [base, top, cap]
var jump := -0.5  # f3d_v2_jump (--belt-v2-draw-jump): <0 holds wa across jumps > abs(jump), >0 steps at frac>=0.5, 0 = always lerp
var reset_gen := -1
var refused := 0
var frames := 0


func clear() -> void:
	items.clear()
	blocks.clear()
	items_w = 0
	items_h = 0
	blocks_w = 0
	blocks_h = 0
	lines = PackedFloat32Array()
	geo = PackedFloat32Array()
	params = Vector4.ZERO
	kinds.clear()
	reset_gen = -1
	refused = 0
	frames = 0


## Applies one gpu_frame() answer as gpu_apply_staged() uploads it; false when the frame uploads nothing.
func apply(d: Dictionary) -> bool:
	if d.is_empty() or bool(d.get("skipped", false)):
		return false
	if bool(d.get("empty", false)):
		return false
	frames += 1
	var rg := int(d.get("reset_gen", 0))
	if reset_gen >= 0 and rg != reset_gen:
		kinds.clear()  # (gpu_upload_reset: every kind's records put to 0)
	reset_gen = rg
	_apply_pages(d.get("items_pages", {}) as Dictionary, true)
	_apply_pages(d.get("blocks_pages", {}) as Dictionary, false)
	var li: Variant = d.get("lines_img")
	if li is Image:
		lines = (li as Image).get_data().to_float32_array()
	var gi: Variant = d.get("geo_img")
	if gi is Image:
		geo = (gi as Image).get_data().to_float32_array()
	params = Vector4(float(d.get("clock_rel", 0.0)), float(d.get("height", 0.0)), float(d.get("pts_start", 0)),
		float(d.get("line_count", 0)))
	for k_v in d.get("kinds", []):
		var k := k_v as Array
		var key := int(k[0])
		if int(k[2]) > 0:
			kinds[key] = [int(k[1]), int(k[2]), int(k[3])]
		else:
			kinds.erase(key)
	return true


func _apply_pages(pd: Dictionary, is_items: bool) -> void:
	var list: Array = pd.get("pages", [])
	if list.is_empty():
		return
	var layers: Array = items if is_items else blocks
	var all := bool(pd.get("all", false)) or layers.is_empty()
	if all:
		layers.clear()
		var w := 0
		var h := 0
		for e_v in list:
			var img := (e_v as Array)[1] as Image
			if img == null:
				continue
			w = img.get_width()
			h = img.get_height()
			layers.append(img.get_data().to_float32_array())
		if is_items:
			items_w = w
			items_h = h
		else:
			blocks_w = w
			blocks_h = h
		return
	var lw := items_w if is_items else blocks_w
	var lh := items_h if is_items else blocks_h
	for e_v in list:
		var e := e_v as Array
		var img := e[1] as Image
		var li := int(e[0])
		if img == null or li < 0 or li >= layers.size() or img.get_width() != lw or img.get_height() != lh:
			refused += 1  # (Texture2DArray.update_layer refuses it: the GPU keeps the layer it had)
			continue
		layers[li] = img.get_data().to_float32_array()


static func _layer_texel(layers: Array, w: int, h: int, i: int) -> Vector4:
	var per := maxi(w * h, 1)
	var layer := i / per
	if layer < 0 or layer >= layers.size():
		return Vector4.ZERO
	var within := i - layer * per
	var a: PackedFloat32Array = layers[layer]
	var o := within * 4
	if o + 3 >= a.size():
		return Vector4.ZERO
	return Vector4(a[o], a[o + 1], a[o + 2], a[o + 3])


func _item_texel(slot: int, k: int) -> Vector4:
	return _layer_texel(items, items_w, items_h, slot * 4 + k)


func _block_texel(b: int, k: int) -> Vector4:
	return _layer_texel(blocks, blocks_w, blocks_h, b * 4 + k)


static func _texel(a: PackedFloat32Array, i: int) -> Vector4:
	var o := i * 4
	if i < 0 or o + 3 >= a.size():
		return Vector4.ZERO
	return Vector4(a[o], a[o + 1], a[o + 2], a[o + 3])


static func _entry_at(t0: Vector4, t1: Vector4, t2: Vector4, n: int, t: float) -> Vector2:
	if n <= 0 or t < t0.x:
		return Vector2(-1.0, 0.0)
	var res := Vector2(t0.y, t0.z)
	if n > 1 and t0.w <= t:
		res = Vector2(t1.x, t1.y)
	if n > 2 and t1.z <= t:
		res = Vector2(t1.w, t2.x)
	if n > 3 and t2.y <= t:
		res = Vector2(t2.z, t2.w)
	return res


func _block_place(b: int, t: float) -> Vector2:
	var bh := _block_texel(b, 0)
	var n := int(bh.y + 0.5)
	if n <= 0:
		return Vector2(-1.0, 0.0)
	var b1 := _block_texel(b, 1)
	var b2 := _block_texel(b, 2)
	var b3 := _block_texel(b, 3)
	var kt := b1.x
	var kp := b1.y
	var kv := b1.z
	if n > 1 and b1.w <= t:
		kt = b1.w
		kp = b2.x
		kv = b2.y
	if n > 2 and b2.z <= t:
		kt = b2.z
		kp = b2.w
		kv = b3.x
	if n > 3 and b3.y <= t:
		kt = b3.y
		kp = b3.z
		kv = b3.w
	return Vector2(bh.x, kp if t <= kt else kp + kv * (t - kt))


## vec4(x, y, z, shown) at line place d (v2_line_point).
func _line_point(line: int, d: float) -> Vector4:
	var L := _texel(lines, line)
	var count := int(L.y + 0.5)
	if count <= 0:
		return Vector4(-d / 256.0, params.y, float(line), 1.0)
	var first := int(L.x + 0.5)
	var lo := 0
	var hi := count - 1
	var best := 0
	var fd := floorf(d)
	var it := 0
	while it < 16 and lo <= hi:
		var m := (lo + hi) / 2
		if _texel(geo, first + m).x <= fd:
			best = m
			lo = m + 1
		else:
			hi = m - 1
		it += 1
	var P := _texel(geo, first + best)
	var hidden := P.w >= 1023.5
	var n := int(P.w + 0.5) - (1024 if hidden else 0)
	if n < 2:
		return Vector4(-d / 256.0, params.y, float(line), 0.0 if hidden else 1.0)
	var f := clampf((d - P.x) / maxf(P.y, 1.0), 0.0, 1.0)
	var s := f * float(n - 1)
	var i := mini(int(s), n - 2)
	var pt_base := int(P.z + 0.5)
	var tx0 := _texel(geo, pt_base + i / 2)
	var a: Vector2
	var b: Vector2
	if i % 2 == 0:
		a = Vector2(tx0.x, tx0.y)
		b = Vector2(tx0.z, tx0.w)
	else:
		var tx1 := _texel(geo, pt_base + i / 2 + 1)
		a = Vector2(tx0.z, tx0.w)
		b = Vector2(tx1.x, tx1.y)
	var pt := a.lerp(b, s - float(i))
	return Vector4(pt.x, params.y, pt.y, 0.0 if hidden else 1.0)


## [shown, x, y, z] of slot `slot` at the uploaded clock (v2_place_slot; piles' copies skipped: they stand on their slot).
func place_slot(slot: int) -> Vector4:
	var none := Vector4(0.0, 0.0, 0.0, 0.0)
	var n_lines := int(params.w + 0.5)
	if n_lines <= 0:
		return none
	var t3 := _item_texel(slot, 3)
	if t3.x < 0.5 or t3.x > 8.0:
		return none
	var n_entries := int(t3.x + 0.5)
	var t0 := _item_texel(slot, 0)
	var t1 := _item_texel(slot, 1)
	var t2 := _item_texel(slot, 2)
	var clk := params.x
	var t0_f := floorf(clk)
	var frac := clk - t0_f
	var e0 := _entry_at(t0, t1, t2, n_entries, t0_f)
	if e0.x < -0.5:
		return none
	var bp0 := _block_place(int(e0.x + 0.5), t0_f)
	var line0 := int(bp0.x + 0.5)
	if line0 < 0 or line0 >= n_lines:
		return none
	var limit := _texel(lines, line0).w  # (--belt-blend-limit) 0 = not drawn, else the longest step blended along the line
	if limit < 0.5:
		return none
	var p0 := bp0.y + e0.y
	var w: Vector4
	var e1 := _entry_at(t0, t1, t2, n_entries, t0_f + 1.0) if frac > 0.0 else Vector2(-1.0, 0.0)
	if frac > 0.0 and e1.x > -0.5:
		var bp1 := _block_place(int(e1.x + 0.5), t0_f + 1.0)
		var line1 := int(bp1.x + 0.5)
		if line1 >= 0 and line1 < n_lines:
			var p1 := bp1.y + e1.y
			if limit < 2.0:
				limit = 128.0
			var reach := minf(limit, 40.0) if p1 > p0 and limit < 128.0 else limit
			if line1 == line0 and absf(p1 - p0) <= reach:
				w = _line_point(line0, p0 + (p1 - p0) * frac)
			elif line1 == line0 and absf(p1 - p0) <= 128.0:
				w = _line_point(line0, p0)
			else:
				var wa := _line_point(line0, p0)
				var wb := _line_point(line1, p1)
				var dj := Vector2(wb.x - wa.x, wb.z - wa.z)
				var jump_lim := absf(jump)
				if line1 == line0 and limit < 128.0:
					jump_lim = minf(jump_lim, limit / 256.0) if jump_lim > 0.0 else limit / 256.0
				if jump_lim > 0.0 and dj.length_squared() > jump_lim * jump_lim:
					w = wb if (jump > 0.0 and frac >= 0.5) else wa
				else:
					var m := Vector3(wa.x, wa.y, wa.z).lerp(Vector3(wb.x, wb.y, wb.z), frac)
					w = Vector4(m.x, m.y, m.z, maxf(wa.w, wb.w))
		else:
			w = _line_point(line0, p0)
	else:
		w = _line_point(line0, p0)
	if w.w < 0.5:
		return none
	return Vector4(1.0, w.x, w.y + t3.z, w.z)


## Every shown item as Belt Lab's drawn rows [uid -1, line -1, 0, x, y, z, 1] (by position only).
func drawn_rows() -> Array:
	var out: Array = []
	for key_v in kinds.keys():
		var k: Array = kinds[key_v]
		var base := int(k[0])
		for s in int(k[1]):
			var p := place_slot(base + s)
			if p.x > 0.5:
				out.append([-1, -1, 0.0, p.y, p.z, p.w, 1])
	return out


## Every shown GPU slot matched to its authoritative UID from BeltLinesDrawNative.gpu_slot_uids().
func drawn_rows_slotted(slot_uids: PackedInt64Array) -> Array:
	var umap := {}
	var i := 0
	while i + 1 < slot_uids.size():
		umap[int(slot_uids[i])] = int(slot_uids[i + 1])
		i += 2
	var out: Array = []
	for key_v in kinds.keys():
		var k: Array = kinds[key_v]
		var base := int(k[0])
		for s in int(k[1]):
			var slot := base + s
			var p := place_slot(slot)
			if p.x > 0.5:
				out.append([int(umap.get(slot, -1)), -1, 0.0, p.y, p.z, p.w, 1])
	return out
