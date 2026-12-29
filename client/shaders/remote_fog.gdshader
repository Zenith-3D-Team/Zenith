// The remote view's fog where no radar sees (scripts/world/remote_fog.gd), in one full-screen pass
// after everything else in the world: each pixel's ground position comes from the depth buffer (or,
// where nothing was drawn, from where its view ray meets the ground) and picks its chunk in a small
// texture (one texel a chunk, 1 where radars or the character see). Seen chunks are left alone, in
// full colour; elsewhere a dark, slowly drifting fog covers everything, as Factorio's remote view
// shows what it doesn't see, with a soft, ragged edge that starts at the coverage's border and lies
// wholly outside it. In normal play the edge is reversed: mist rolls onto the last charted
// ground. The unexplored side never samples scene colour and never fades to transparency.
shader_type spatial;
render_mode unshaded, depth_draw_never, depth_test_disabled, cull_disabled, fog_disabled, shadows_disabled;

#include "res://shaders/ground_height.gdshaderinc"
global uniform vec4 f3d_weather_wind;

#include "res://shaders/mist_chart.gdshaderinc"
uniform bool use_noise_tex = true;
// Tiles from the border to full fog (under a chunk, so the 3 x 3 chunks round a pixel are enough).
uniform float edge = 10.0;
uniform vec3 fog_dark : source_color = vec3(0.010, 0.011, 0.014);
uniform vec3 fog_light : source_color = vec3(0.060, 0.062, 0.070);
// True (default): discard sky pixels above the horizon and feather cleanly at the horizon so
// undiscovered/unseen fog covers ground only and never paints the sky black (Q13; --uncharted-fog=old: false).
uniform bool clip_sky = true;
uniform bool exploration = false;
uniform bool wisps = true;
uniform bool canopy_mist = true;
uniform bool full_chunk_mist = true;

void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}

// Without sin(): the GPU's sin of big arguments repeats in streaks, which showed as blocks in the fog.
float hash(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), f.x), mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), f.x), f.y);
}

float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 4; i++) {
		v += a * noise(p);
		p = mat2(vec2(1.6, 1.2), vec2(-1.2, 1.6)) * p + vec2(17.0, 9.0);  // turned, so no grid shows
		a *= 0.5;
	}
	return v;
}

// Two smaller curls, about three tiles and one tile wide. Bend both with the broad
// wind field so their repeats break up. Mipmaps smooth the fine layer in the distance.
vec2 mist_wisps(vec2 floor_tile, vec2 drift, float n, float m) {
	vec2 bend = vec2(n, m) - vec2(0.46);
	vec2 p = floor_tile + drift * 0.83 + bend * 4.5;
	vec2 q = floor_tile + drift * 1.07 - bend * 2.2;
	vec2 fold = vec2(0.8 * p.x - 0.6 * p.y, 0.6 * p.x + 0.8 * p.y) / 3.2;
	vec2 tuft = vec2(0.6 * q.x + 0.8 * q.y, -0.8 * q.x + 0.6 * q.y) / 1.15;
	if (use_noise_tex) {
		return vec2(texture(noise_tex, fold / 8.0).r, texture(noise_tex, tuft / 8.0).r);
	}
	return vec2(noise(fold), noise(tuft));
}

// The colour of the opaque mist is shared across the chart edge. It must never
// pick up the silhouette or depth of something the player hasn't discovered.
// Lose fine contrast on grazing rays where one pixel covers many ground tiles.
vec3 mist_tint(vec2 plane, vec2 wind, float down) {
	vec2 a = (plane - wind * 0.87) / 13.0;
	vec2 b = (plane - wind) / 4.1;
	b = vec2(b.x * 0.8 + b.y * 0.6, b.y * 0.8 - b.x * 0.6);
	float cloud = use_noise_tex ? texture(noise_tex, a / 8.0).r : fbm(a);
	float ripple = use_noise_tex ? texture(noise_tex, b / 8.0).r : fbm(b);
	float contrast = smoothstep(0.055, 0.48, down);
	float tone = smoothstep(0.26, 0.69, 0.54 * cloud + 0.46 * ripple);
	return mist_color(mix(0.5, tone, contrast), mix(0.5, ripple, contrast), down);
}

// Choose a mip from the projected size of one pixel. Depth jumps between
// leaves and distant ground would give the hardware derivatives a huge footprint.
float mist_density(vec2 pos, float scale, float pixel_span) {
	if (!use_noise_tex) {
		return noise(pos / scale);
	}
	float lod = log2(max(1.0, 32.0 * pixel_span / scale));
	return textureLod(noise_tex, pos / (8.0 * scale), lod).r;
}

// Ease in over the entire final chunk. The wind bends the curve only in the
// middle, so the two ends stay exactly opaque and exactly clear on every frame.
float ground_clear(float dist, float billow) {
	if (!full_chunk_mist) {
		return smoothstep(0.0, mix(9.0, 16.0, billow), dist);
	}
	float u = clamp(dist / 32.0, 0.0, 1.0);
	u += mix(0.70, 0.10, billow) * u * (1.0 - u);
	return smoothstep(0.0, 1.0, u);
}

// Only the explored side samples actual geometry. Keep wind coherent with
// cloud shadows. Sampling the ground ray behind a crown would stretch a
// single wisp into horizontal stripes and change its opacity on every turn.
float surface_clear(vec2 tile, float height, vec2 wind, float pixel_span, float dist, float previous, float fade) {
	float rise = max(0.0, height - ground_h(tile));
	float crown = smoothstep(0.65, 3.4, rise);
	vec2 pos = tile + vec2(0.16, -0.09) * rise;
	float broad = mist_density(pos - 0.87 * wind, 10.0, pixel_span);
	vec2 curl = vec2(2.8, -3.6) * (broad - 0.46);
	vec2 p = pos - wind + curl;
	float fold = mist_density(vec2(0.8 * p.x - 0.6 * p.y, 0.6 * p.x + 0.8 * p.y), 3.2, pixel_span);
	float tuft = mist_density(pos - 1.07 * wind - curl * 0.46, 1.15, pixel_span);
	float billow = smoothstep(0.26, 0.68, 0.46 * broad + 0.38 * fold + 0.16 * tuft);
	float low = mix(ground_clear(previous, billow), ground_clear(dist, billow), fade);
	low += (0.46 - tuft) * low * (1.0 - low);
	// Mist settles around trunks. A broad, quieter fade lets the crown emerge
	// as a whole, with no transparency at or beyond the chart boundary.
	// Clear only high explored surfaces sooner. The ground profile, trunks
	// and fully opaque uncharted side keep their existing response.
	float lift = clear_crowns ? smoothstep(2.15, 3.45, rise) : 0.0;
	float top = mix(3.0, 3.9, broad) * (1.0 - 0.40 * lift);
	float high = mix(smoothstep(0.0, top, previous), smoothstep(0.0, top, dist), fade);
	return mix(low, high, mix(0.81 * crown, 0.96, lift));
}

void fragment() {
	// The view ray, worked out in view space and then turned into the world: two points near the
	// camera subtracted in world space lose too much precision far from the map's origin. Reverse
	// depth: 1 is the near plane; 0.5 stays finite for a perspective camera too.
	vec3 near_v = view_point(SCREEN_UV, 1.0, INV_PROJECTION_MATRIX);
	vec3 dir = mat3(INV_VIEW_MATRIX) * (view_point(SCREEN_UV, 0.5, INV_PROJECTION_MATRIX) - near_v);
	vec3 rdir = normalize(dir);
	vec3 origin = (INV_VIEW_MATRIX * vec4(near_v, 1.0)).xyz;
	// Where the ray meets the ground (y = 0). The fog's pattern lies there, so it doesn't trace the
	// outlines of what stands under it. Above the horizon: far beyond anything a radar sees.
	bool ground = rdir.y < -1e-6;
	// Whatever is drawn here decides whether it is seen (a tall machine in a seen chunk stays in view
	// in front of the fog); where nothing is (the sky, or a chunk hidden under the fog), the ground.
	float depth = texture(depth_texture, SCREEN_UV).r;
	bool has_geometry = depth > 0.0;
	if (clip_sky && !has_geometry && !ground) {
		discard;
	}
	vec2 floor_tile = ground ? (origin + dir * (-origin.y / dir.y)).xz : origin.xz + normalize(dir.xz + vec2(1e-6)) * 1e5;
	vec2 tile = floor_tile;
	float height = 0.0;
	float pixel_span = 0.0;
	if (has_geometry) {
		vec3 view_hit = view_point(SCREEN_UV, depth, INV_PROJECTION_MATRIX);
		vec3 hit = (INV_VIEW_MATRIX * vec4(view_hit, 1.0)).xyz;
		float span = PROJECTION_MATRIX[3][3] == 0.0 ? -view_hit.z : 1.0;
		pixel_span = 2.0 * abs(INV_PROJECTION_MATRIX[1][1]) * span / VIEWPORT_SIZE.y;
		tile = hit.xz;
		height = hit.y;
		ground = true;
	}
	float dist = 1e9;
	float previous = 0.0;
	if (exploration) {
		float reach = canopy_mist && full_chunk_mist ? 32.0 : 16.0;
		dist = canopy_mist ? mist_distance(seen_texture, tile, rdir, reach) : inside_chart(seen_texture, tile, reach);
		previous = dist;
		if (reveal < 1.0 && dist > 0.0) {
			previous = min(dist, canopy_mist ? mist_distance(previous_seen, tile, rdir, reach)
				: inside_chart(previous_seen, tile, reach));
		}
		if (previous >= reach) {
			discard;
		}
	} else if (ground) {
		vec2 chunk = floor(tile / 32.0);
		if (covered(seen_texture, chunk) > 0.5) {
			discard;
		}
		for (int i = -1; i <= 1; i++) {
			for (int j = -1; j <= 1; j++) {
				vec2 c = chunk + vec2(float(i), float(j));
				if ((i != 0 || j != 0) && covered(seen_texture, c) > 0.5) {
					vec2 q = max(max(c * 32.0 - tile, tile - (c * 32.0 + 32.0)), vec2(0.0));
					dist = min(dist, length(q));
				}
			}
		}
	}
	if (exploration && canopy_mist) {
		vec2 wind = 0.36 * (f3d_weather_wind.w > 0.5 ? f3d_weather_wind.xy : vec2(0.9, 0.3) * TIME);
		ALBEDO = mist_tint(floor_tile, wind, -rdir.y);
		ALPHA = 1.0;
		if (dist > 0.0) {
			ALPHA -= surface_clear(tile, height, wind, pixel_span, dist, previous, smoothstep(0.0, 1.0, reveal));
		}
		if (!has_geometry) {
			ALPHA *= smoothstep(0.0, 0.052, -rdir.y);
		}
	} else {
		vec2 drift = vec2(TIME * 0.35, TIME * 0.12);
		float n;
		float m;
		if (use_noise_tex) {
			// Tileable FBM noise texture replacing 8-octave ALU fbm when --volumetrics-halfres is on.
			vec2 p_n = (floor_tile + drift) * (1.0 / 176.0);
			vec2 d_m = floor_tile - drift * (22.0 / 15.0) + vec2(360.0, 117.0);
			vec2 p_m = vec2(d_m.x * 0.8 + d_m.y * 0.6, -d_m.x * 0.6 + d_m.y * 0.8) * (1.0 / 72.0);
			n = texture(noise_tex, p_n).r;
			m = texture(noise_tex, p_m).r;
		} else {
			n = fbm(floor_tile / 22.0 + drift / 22.0);
			m = fbm(floor_tile / 9.0 - drift / 15.0 + vec2(40.0, 13.0));
		}
		if (exploration) {
			// Wind is anchored to the ground plane, never the depth of an unseen object.
			float bank = smoothstep(0.31, 0.69, 0.72 * n + 0.28 * m);
			float fine = m;
			float curl = 0.0;
			if (wisps) {
				vec2 detail = mist_wisps(floor_tile, drift, n, m);
				float eddy = 0.64 * detail.x + 0.36 * detail.y;
				bank = smoothstep(0.32, 0.63, 0.28 * n + 0.24 * m + 0.48 * eddy);
				fine = mix(detail.x, detail.y, 0.65);
				curl = 0.68 * (1.0 - 2.0 * smoothstep(0.23, 0.69, eddy));
			}
			float veil = mix(9.0, 16.0, bank);
			// High ground and crowns emerge a little sooner on the explored side only.
			float crest = smoothstep(1.2, 5.5, height) * (1.0 - 0.45 * bank);
			float inner = veil * (1.0 - 0.46 * crest);
			float clear = mix(smoothstep(0.0, inner, previous), smoothstep(0.0, inner, dist),
				smoothstep(0.0, 1.0, reveal));
			// Break up the edge only inside the fade. Zero and one stay exact and the
			// curve stays monotone because abs(curl) is less than one.
			clear += curl * clear * (1.0 - clear);
			ALBEDO = mist_color(bank, fine, -rdir.y);
			ALPHA = 1.0 - clear;
			if (!has_geometry) {
				// Only empty sky can show through where the view grazes the horizon.
				ALPHA *= smoothstep(0.0, 0.052, -rdir.y);
			}
		} else {
			float a = smoothstep(0.0, edge, dist - (n - 0.5) * edge * 0.8);
			if (clip_sky && !has_geometry) {
				a *= smoothstep(0.0, 0.004, -rdir.y);
			}
			ALBEDO = mix(fog_dark, fog_light, smoothstep(0.25, 0.85, n * 0.6 + m * 0.4));
			ALPHA = a;
		}
	}
}
