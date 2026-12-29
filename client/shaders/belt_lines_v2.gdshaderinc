// Belt items of the Lines engine (v2, REDESIGN 2.7, PROGRESS.md#belt-v2-draw) placed on the GPU from
// BeltLinesDrawNative.gpu_frame() (belt_lines_draw_gpu.cpp, belt_lines_v2_gpu.gd): the shader twin of
// BeltLinesDrawNative::gpu_eval_slot(), reading the layered global tables directly.
//
// Global tables (RGBA32F, nearest via texelFetch; ticks counted from gpu_base_):
//   f3d_v2_items   Texture2DArray (512 x 1 = 128 slots/layer, 4 texels/slot, 8 KB/layer):
//                    primary: t0 [from0, blk0, off0, from1], t1 [blk1, off1, from2, blk2],
//                             t2 [off2, from3, blk3, off3],  t3 [n_entries (1..4), uid_low20, lift_y, yaw_unit]
//                    pile:    t0 [slot0 - slot_k, copy_k, pile_step, 0], t3 [16.0, 0, 0, 0]
//                    empty:   t3.x == 0.0
//   f3d_v2_blocks  Texture2DArray (256 x 1 = 64 blocks/layer, 4 texels/block, 4 KB/layer):
//                    t0 [line, n_kf, 0, 0], t1..t3: up to 4 keyframes (t_rel, p, v) x 4
//   f3d_v2_lines   Texture2D (width 1024, 1 texel/line): [first_piece, piece_count, length, blend]: blend 0 = line not drawn,
//                    else how far (1/256 tile) an item may get on along the line in the clock's tick and be blended
//                    (BeltLinesDrawNative::blend_limit_for(), --belt-blend-limit; 128 = every line's limit before, and
//                    so is 1, a library's from before the switch); backward at most 40 (BLEND_BACK), no belt moves so;
//                    a longer step on the line stands at the first tick's place till the next tick
//   f3d_v2_geo     Texture2D (width 1024): pieces [off, length, first_pt_texel, n_pts (+1024 hidden)]
//                    followed by even-aligned points, 2 points per texel [x0, z0, x1, z1]
//   f3d_v2_params  vec4(clock_rel, height, pts_start_texel, line_count)
//   f3d_v2_jump    float (v2-rebuild-frame, --belt-v2-draw-jump): an item's two ticks farther apart than this (tiles) are not
//                  blended through the world, the nearer tick is drawn (a relabel or re-lay on one tick); 0 = always blend

global uniform sampler2DArray f3d_v2_items;
global uniform sampler2DArray f3d_v2_blocks;
global uniform sampler2D f3d_v2_lines;
global uniform sampler2D f3d_v2_geo;
global uniform vec4 f3d_v2_params;
global uniform sampler2D f3d_v2_far_mask;
global uniform vec4 f3d_v2_far_bounds;
global uniform float f3d_v2_jump;
global uniform float f3d_v2_fast_fetch;

bool v2_far_owns(vec2 pos) {
	vec4 b = f3d_v2_far_bounds;
	if (b.w <= 0.0) {
		return false;
	}
	vec2 tile = floor(pos);
	ivec2 size_px = textureSize(f3d_v2_far_mask, 0);
	if (size_px.x < 32 || size_px.y < 32) {
		return false;
	}
	ivec2 cell = ivec2(tile - floor(b.xy / 32.0) * 32.0) + size_px / 2;
	if (any(lessThan(cell, ivec2(0))) || any(greaterThanEqual(cell, size_px))) {
		return false;
	}
	float m = texelFetch(f3d_v2_far_mask, cell, 0).r;
	if (m < 0.25) {
		return false;
	}
	if (m > 0.75) {
		return true;
	}
	vec2 d = abs(tile + vec2(0.5) - b.xy);
	return max(d.x, d.y) >= b.z && dot(d, d) <= b.w * b.w;
}

vec4 v2_texel(sampler2D t, int i) {
	return texelFetch(t, ivec2(i % 1024, i / 1024), 0);
}

vec4 v2_item_texel_sz(int slot, int k, int w, int per) {
	int t = slot * 4 + k;
	int layer = t / per;
	int within = t - layer * per;
	return texelFetch(f3d_v2_items, ivec3(within % w, within / w, layer), 0);
}

vec4 v2_item_texel(int slot, int k) {
	ivec3 s = textureSize(f3d_v2_items, 0);
	int w = max(s.x, 1);
	int per = max(w * s.y, 1);
	return v2_item_texel_sz(slot, k, w, per);
}

vec4 v2_block_texel_sz(int b, int k, int w, int per) {
	int t = b * 4 + k;
	int layer = t / per;
	int within = t - layer * per;
	return texelFetch(f3d_v2_blocks, ivec3(within % w, within / w, layer), 0);
}

vec4 v2_block_texel(int b, int k) {
	ivec3 s = textureSize(f3d_v2_blocks, 0);
	int w = max(s.x, 1);
	int per = max(w * s.y, 1);
	return v2_block_texel_sz(b, k, w, per);
}

vec2 v2_entry_at(vec4 t0, vec4 t1, vec4 t2, int n, float t) {
	if (n <= 0 || t < t0.x) {
		return vec2(-1.0, 0.0);
	}
	vec2 res = t0.yz;
	if (n > 1 && t0.w <= t) {
		res = t1.xy;
	}
	if (n > 2 && t1.z <= t) {
		res = vec2(t1.w, t2.x);
	}
	if (n > 3 && t2.y <= t) {
		res = t2.zw;
	}
	return res;
}

// Returns vec2(line, place) for draw block `b` at relative tick `t`.
vec2 v2_block_place(int b, float t) {
	vec4 bh = v2_block_texel(b, 0);
	int n = int(bh.y + 0.5);
	if (n <= 0) {
		return vec2(-1.0, 0.0);
	}
	vec4 b1 = v2_block_texel(b, 1);
	vec4 b2 = v2_block_texel(b, 2);
	vec4 b3 = v2_block_texel(b, 3);
	float kt = b1.x;
	float kp = b1.y;
	float kv = b1.z;
	if (n > 1 && b1.w <= t) {
		kt = b1.w;
		kp = b2.x;
		kv = b2.y;
	}
	if (n > 2 && b2.z <= t) {
		kt = b2.z;
		kp = b2.w;
		kv = b3.x;
	}
	if (n > 3 && b3.y <= t) {
		kt = b3.y;
		kp = b3.z;
		kv = b3.w;
	}
	return vec2(bh.x, t <= kt ? kp : kp + kv * (t - kt));
}

// The world point at line place d (x, y, z; w 1 shown, 0 under the ground), plus piece-interior sample.
vec4 v2_line_point_p(int line, float d, out vec2 piece_pos) {
	vec4 L = v2_texel(f3d_v2_lines, line);
	int count = int(L.y + 0.5);
	if (count <= 0) {
		piece_pos = vec2(-d / 256.0, float(line));
		return vec4(-d / 256.0, f3d_v2_params.y, float(line), 1.0);
	}
	int first = int(L.x + 0.5);
	int lo = 0;
	int hi = count - 1;
	int best = 0;
	float fd = floor(d);
	for (int it = 0; it < 16 && lo <= hi; it++) {
		int m = (lo + hi) / 2;
		if (v2_texel(f3d_v2_geo, first + m).x <= fd) {
			best = m;
			lo = m + 1;
		} else {
			hi = m - 1;
		}
	}
	vec4 P = v2_texel(f3d_v2_geo, first + best);
	float np = P.w;
	bool hidden = np >= 1023.5;
	int n = int(np + 0.5) - (hidden ? 1024 : 0);
	if (n < 2) {
		piece_pos = vec2(-d / 256.0, float(line));
		return vec4(-d / 256.0, f3d_v2_params.y, float(line), hidden ? 0.0 : 1.0);
	}
	float f = clamp((d - P.x) / max(P.y, 1.0), 0.0, 1.0);
	float s = f * float(n - 1);
	int i = min(int(s), n - 2);
	int pt_base = int(P.z + 0.5);
	vec4 tx0 = v2_texel(f3d_v2_geo, pt_base + i / 2);
	vec2 a;
	vec2 b;
	if ((i % 2) == 0) {
		a = tx0.xy;
		b = tx0.zw;
	} else {
		vec4 tx1 = v2_texel(f3d_v2_geo, pt_base + i / 2 + 1);
		a = tx0.zw;
		b = tx1.xy;
	}
	vec2 pt = mix(a, b, s - float(i));
	piece_pos = mix(a, b, clamp(s - float(i), 0.01, 0.99));
	return vec4(pt.x, f3d_v2_params.y, pt.y, hidden ? 0.0 : 1.0);
}

vec4 v2_line_point(int line, float d) {
	vec2 dummy_pos;
	return v2_line_point_p(line, d, dummy_pos);
}

vec4 v2_line_point_Lp(int line, vec4 L, float d, out vec2 piece_pos) {
	int count = int(L.y + 0.5);
	if (count <= 0) {
		piece_pos = vec2(-d / 256.0, float(line));
		return vec4(-d / 256.0, f3d_v2_params.y, float(line), 1.0);
	}
	int first = int(L.x + 0.5);
	vec4 P = vec4(0.0);
	if (count == 1) {
		P = v2_texel(f3d_v2_geo, first);
	} else {
		int lo = 0;
		int hi = count - 1;
		bool found = false;
		float fd = floor(d);
		for (int it = 0; it < 16 && lo <= hi; it++) {
			int m = (lo + hi) / 2;
			vec4 cand = v2_texel(f3d_v2_geo, first + m);
			if (cand.x <= fd) {
				P = cand;
				found = true;
				lo = m + 1;
			} else {
				hi = m - 1;
			}
		}
		if (!found) {
			P = v2_texel(f3d_v2_geo, first);
		}
	}
	float np = P.w;
	bool hidden = np >= 1023.5;
	int n = int(np + 0.5) - (hidden ? 1024 : 0);
	if (n < 2) {
		piece_pos = vec2(-d / 256.0, float(line));
		return vec4(-d / 256.0, f3d_v2_params.y, float(line), hidden ? 0.0 : 1.0);
	}
	float f = clamp((d - P.x) / max(P.y, 1.0), 0.0, 1.0);
	float s = f * float(n - 1);
	int i = min(int(s), n - 2);
	int pt_base = int(P.z + 0.5);
	vec4 tx0 = v2_texel(f3d_v2_geo, pt_base + i / 2);
	vec2 a;
	vec2 b;
	if ((i % 2) == 0) {
		a = tx0.xy;
		b = tx0.zw;
	} else {
		vec4 tx1 = v2_texel(f3d_v2_geo, pt_base + i / 2 + 1);
		a = tx0.zw;
		b = tx1.xy;
	}
	vec2 pt = mix(a, b, s - float(i));
	piece_pos = mix(a, b, clamp(s - float(i), 0.01, 0.99));
	return vec4(pt.x, f3d_v2_params.y, pt.y, hidden ? 0.0 : 1.0);
}

vec4 v2_line_point_L(int line, vec4 L, float d) {
	vec2 dummy_pos;
	return v2_line_point_Lp(line, L, d, dummy_pos);
}

vec2 v2_entry_at_lazy(int slot, int w, int per, vec4 t0, inout bool has_t1, inout vec4 t1, inout bool has_t2, inout vec4 t2, int n, float t) {
	if (n <= 0 || t < t0.x) {
		return vec2(-1.0, 0.0);
	}
	vec2 res = t0.yz;
	if (n > 1 && t0.w <= t) {
		if (!has_t1) {
			t1 = v2_item_texel_sz(slot, 1, w, per);
			has_t1 = true;
		}
		res = t1.xy;
		if (n > 2 && t1.z <= t) {
			if (!has_t2) {
				t2 = v2_item_texel_sz(slot, 2, w, per);
				has_t2 = true;
			}
			res = vec2(t1.w, t2.x);
			if (n > 3 && t2.y <= t) {
				res = t2.zw;
			}
		}
	}
	return res;
}

vec2 v2_block_place_lazy(int b, int w, int per, float t, out bool can_step, out float out_kv) {
	can_step = false;
	out_kv = 0.0;
	vec4 bh = v2_block_texel_sz(b, 0, w, per);
	int n = int(bh.y + 0.5);
	if (n <= 0) {
		return vec2(-1.0, 0.0);
	}
	vec4 b1 = v2_block_texel_sz(b, 1, w, per);
	float kt = b1.x;
	float kp = b1.y;
	float kv = b1.z;
	can_step = (t >= kt) && (n <= 1 || (t + 1.0) < b1.w);
	if (n > 1 && b1.w <= t) {
		vec4 b2 = v2_block_texel_sz(b, 2, w, per);
		kt = b1.w;
		kp = b2.x;
		kv = b2.y;
		can_step = (n <= 2 || (t + 1.0) < b2.z);
		if (n > 2 && b2.z <= t) {
			vec4 b3 = v2_block_texel_sz(b, 3, w, per);
			kt = b2.z;
			kp = b2.w;
			kv = b3.x;
			can_step = (n <= 3 || (t + 1.0) < b3.y);
			if (n > 3 && b3.y <= t) {
				kt = b3.y;
				kp = b3.z;
				kv = b3.w;
				can_step = true;
			}
		}
	}
	out_kv = kv;
	return vec2(bh.x, t <= kt ? kp : kp + kv * (t - kt));
}

bool v2_place_slot_fast(int slot, float item_yaw, float pile_turn, bool skip_pile_copy, out vec3 out_pos, out vec2 out_cs, out int out_uid20) {
	out_pos = vec3(0.0);
	out_cs = vec2(1.0, 0.0);
	out_uid20 = 0;
	int n_lines = int(f3d_v2_params.w + 0.5);
	if (n_lines <= 0) {
		return false;
	}
	ivec3 isz = textureSize(f3d_v2_items, 0);
	int iw = max(isz.x, 1);
	int iper = max(iw * isz.y, 1);
	vec4 t3 = v2_item_texel_sz(slot, 3, iw, iper);
	if (t3.x < 0.5) {
		return false;
	}
	float copy_k = 0.0;
	float pile_step = 0.0;
	if (t3.x > 8.0) {
		if (skip_pile_copy) {
			return false;
		}
		vec4 cp = v2_item_texel_sz(slot, 0, iw, iper);
		copy_k = cp.y;
		pile_step = cp.z;
		slot += int(round(cp.x));
		if (slot < 0) {
			return false;
		}
		t3 = v2_item_texel_sz(slot, 3, iw, iper);
		if (t3.x < 0.5 || t3.x > 8.0) {
			return false;
		}
	}
	int n_entries = int(t3.x + 0.5);
	vec4 t0 = v2_item_texel_sz(slot, 0, iw, iper);
	vec4 t1 = vec4(0.0);
	vec4 t2 = vec4(0.0);
	bool has_t1 = false;
	bool has_t2 = false;
	float clk = f3d_v2_params.x;
	float t0_f = floor(clk);
	float frac = clk - t0_f;
	vec2 e0 = v2_entry_at_lazy(slot, iw, iper, t0, has_t1, t1, has_t2, t2, n_entries, t0_f);
	if (e0.x < -0.5) {
		return false;
	}
	ivec3 bsz = textureSize(f3d_v2_blocks, 0);
	int bw = max(bsz.x, 1);
	int bper = max(bw * bsz.y, 1);
	int b0 = int(e0.x + 0.5);
	bool can_step = false;
	float step_kv = 0.0;
	vec2 bp0 = v2_block_place_lazy(b0, bw, bper, t0_f, can_step, step_kv);
	int line0 = int(bp0.x + 0.5);
	if (line0 < 0 || line0 >= n_lines) {
		return false;
	}
	vec4 L0 = v2_texel(f3d_v2_lines, line0);
	if (L0.w < 0.5) {
		return false;
	}
	float p0 = bp0.y + e0.y;
	vec4 w;
	vec2 ppos = vec2(0.0);
	if (frac > 0.0) {
		vec2 e1 = v2_entry_at_lazy(slot, iw, iper, t0, has_t1, t1, has_t2, t2, n_entries, t0_f + 1.0);
		if (e1.x > -0.5) {
			int b1 = int(e1.x + 0.5);
			int line1;
			float bp1_y;
			if (b1 == b0 && can_step) {
				line1 = line0;
				bp1_y = bp0.y + step_kv;
			} else {
				bool dummy_step = false;
				float dummy_kv = 0.0;
				vec2 bp1 = v2_block_place_lazy(b1, bw, bper, t0_f + 1.0, dummy_step, dummy_kv);
				line1 = int(bp1.x + 0.5);
				bp1_y = bp1.y;
			}
			if (line1 >= 0 && line1 < n_lines) {
				float p1 = bp1_y + e1.y;
				float gap = abs(p1 - p0);
				float limit = L0.w < 2.0 ? 128.0 : L0.w;
				float blend_reach = p1 > p0 && limit < 128.0 ? min(limit, 40.0) : limit;
				if (line1 == line0 && gap <= blend_reach) {
					w = v2_line_point_Lp(line0, L0, p0 + (p1 - p0) * frac, ppos);
				} else if (line1 == line0 && gap <= 128.0) {
					w = v2_line_point_Lp(line0, L0, p0, ppos);
				} else {
					vec2 ppos_a;
					vec2 ppos_b;
					vec4 wa = v2_line_point_Lp(line0, L0, p0, ppos_a);
					vec4 L1 = (line1 == line0) ? L0 : v2_texel(f3d_v2_lines, line1);
					vec4 wb = v2_line_point_Lp(line1, L1, p1, ppos_b);
					vec2 dj = wb.xz - wa.xz;
					float jlim = abs(f3d_v2_jump);
					if (line1 == line0 && limit < 128.0) {
						jlim = jlim > 0.0 ? min(jlim, limit / 256.0) : limit / 256.0;
					}
					if (jlim > 0.0 && dot(dj, dj) > jlim * jlim) {
						bool pick_b = (f3d_v2_jump > 0.0 && frac >= 0.5);
						w = pick_b ? wb : wa;
						ppos = pick_b ? ppos_b : ppos_a;
					} else {
						w = vec4(mix(wa.xyz, wb.xyz, frac), max(wa.w, wb.w));
						ppos = (frac >= 0.5) ? ppos_b : ppos_a;
					}
				}
			} else {
				w = v2_line_point_Lp(line0, L0, p0, ppos);
			}
		} else {
			w = v2_line_point_Lp(line0, L0, p0, ppos);
		}
	} else {
		w = v2_line_point_Lp(line0, L0, p0, ppos);
	}
	if (w.w < 0.5 || v2_far_owns(ppos)) {
		return false;
	}
	w.y += t3.z + pile_step * copy_k;
	float turn = t3.w * item_yaw + pile_turn * copy_k;
	out_pos = w.xyz;
	out_cs = vec2(cos(turn), sin(turn));
	out_uid20 = int(round(t3.y));
	return true;
}

// Evaluates slot `slot` from f3d_v2_items at f3d_v2_params.x.
// Returns true when visible, outputting world position `out_pos` (with lift + pile),
// `out_cs` = vec2(cos(turn), sin(turn)), and `out_uid20` (for lod_jitter).
bool v2_place_slot(int slot, float item_yaw, float pile_turn, out vec3 out_pos, out vec2 out_cs, out int out_uid20) {
	if (f3d_v2_fast_fetch > 0.5) {
		return v2_place_slot_fast(slot, item_yaw, pile_turn, false, out_pos, out_cs, out_uid20);
	}
	out_pos = vec3(0.0);
	out_cs = vec2(1.0, 0.0);
	out_uid20 = 0;
	int n_lines = int(f3d_v2_params.w + 0.5);
	if (n_lines <= 0) {
		return false;
	}
	vec4 t3 = v2_item_texel(slot, 3);
	if (t3.x < 0.5) {
		return false;
	}
	float copy_k = 0.0;
	float pile_step = 0.0;
	if (t3.x > 8.0) {
		vec4 cp = v2_item_texel(slot, 0);
		copy_k = cp.y;
		pile_step = cp.z;
		slot += int(round(cp.x));
		if (slot < 0) {
			return false;
		}
		t3 = v2_item_texel(slot, 3);
		if (t3.x < 0.5 || t3.x > 8.0) {
			return false;
		}
	}
	int n_entries = int(t3.x + 0.5);
	vec4 t0 = v2_item_texel(slot, 0);
	vec4 t1 = v2_item_texel(slot, 1);
	vec4 t2 = v2_item_texel(slot, 2);
	float clk = f3d_v2_params.x;
	float t0_f = floor(clk);
	float frac = clk - t0_f;
	vec2 e0 = v2_entry_at(t0, t1, t2, n_entries, t0_f);
	if (e0.x < -0.5) {
		return false;
	}
	int b0 = int(e0.x + 0.5);
	vec2 bp0 = v2_block_place(b0, t0_f);
	int line0 = int(bp0.x + 0.5);
	if (line0 < 0 || line0 >= n_lines) {
		return false;
	}
	vec4 L0 = v2_texel(f3d_v2_lines, line0);
	if (L0.w < 0.5) {
		return false;
	}
	float p0 = bp0.y + e0.y;
	vec4 w;
	vec2 ppos = vec2(0.0);
	if (frac > 0.0) {
		vec2 e1 = v2_entry_at(t0, t1, t2, n_entries, t0_f + 1.0);
		if (e1.x > -0.5) {
			int b1 = int(e1.x + 0.5);
			vec2 bp1 = v2_block_place(b1, t0_f + 1.0);
			int line1 = int(bp1.x + 0.5);
			if (line1 >= 0 && line1 < n_lines) {
				float p1 = bp1.y + e1.y;
				float gap = abs(p1 - p0);
				float limit = L0.w < 2.0 ? 128.0 : L0.w;
				float blend_reach = p1 > p0 && limit < 128.0 ? min(limit, 40.0) : limit;
				if (line1 == line0 && gap <= blend_reach) {
					w = v2_line_point_p(line0, p0 + (p1 - p0) * frac, ppos);
				} else if (line1 == line0 && gap <= 128.0) {
					w = v2_line_point_p(line0, p0, ppos);
				} else {
					vec2 ppos_a;
					vec2 ppos_b;
					vec4 wa = v2_line_point_p(line0, p0, ppos_a);
					vec4 wb = v2_line_point_p(line1, p1, ppos_b);
					vec2 dj = wb.xz - wa.xz;
					float jlim = abs(f3d_v2_jump);
					if (line1 == line0 && limit < 128.0) {
						jlim = jlim > 0.0 ? min(jlim, limit / 256.0) : limit / 256.0;
					}
					if (jlim > 0.0 && dot(dj, dj) > jlim * jlim) {
						bool pick_b = (f3d_v2_jump > 0.0 && frac >= 0.5);
						w = pick_b ? wb : wa;
						ppos = pick_b ? ppos_b : ppos_a;
					} else {
						w = vec4(mix(wa.xyz, wb.xyz, frac), max(wa.w, wb.w));
						ppos = (frac >= 0.5) ? ppos_b : ppos_a;
					}
				}
			} else {
				w = v2_line_point_p(line0, p0, ppos);
			}
		} else {
			w = v2_line_point_p(line0, p0, ppos);
		}
	} else {
		w = v2_line_point_p(line0, p0, ppos);
	}
	if (w.w < 0.5 || v2_far_owns(ppos)) {
		return false;
	}
	w.y += t3.z + pile_step * copy_k;
	float turn = t3.w * item_yaw + pile_turn * copy_k;
	out_pos = w.xyz;
	out_cs = vec2(cos(turn), sin(turn));
	out_uid20 = int(round(t3.y));
	return true;
}
