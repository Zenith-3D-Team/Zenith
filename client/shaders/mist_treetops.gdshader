// Decorative silhouettes over opaque unexplored mist. No tree, entity, terrain,
// pollution or seed input. Only the chart can suppress a grove on discovery.
shader_type spatial;
render_mode unshaded, depth_draw_never, depth_test_disabled, cull_disabled, fog_disabled, shadows_disabled;

#include "res://shaders/mist_chart.gdshaderinc"

uniform int grid_side;
global uniform vec4 f3d_weather_wind;

varying flat vec4 crown;
varying flat vec3 shade;
varying flat float count;

// Stable per-cell offsets. Keep both the cell and its drawing order when the camera moves.
vec3 jitter(vec2 cell) {
	vec3 p = fract(cell.xyx * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.xxy + p.yzz) * p.zyx);
}

float field(vec2 pos, float scale) {
	return textureLod(noise_tex, pos / (8.0 * scale), 1.0).r;
}

float chart_fade(vec2 pos) {
	vec2 cell = floor(pos / 32.0);
	if (covered(seen_texture, cell) < 0.5) {
		return 1.0;
	}
	if (reveal < 1.0 && covered(previous_seen, cell) < 0.5) {
		return 1.0 - smoothstep(0.0, 1.0, reveal);
	}
	return 0.0;
}

void vertex() {
	// Distant crowns first. Cross-fade the rings before a cell wraps to the far side.
	int ring = INSTANCE_ID / (grid_side * grid_side);
	float spacing = ring == 0 ? 14.0 : (ring == 1 ? 5.8 : 2.5);
	vec2 id = vec2(float(INSTANCE_ID % grid_side), float((INSTANCE_ID / grid_side) % grid_side));
	float side = float(grid_side);
	vec2 start = floor(CAMERA_POSITION_WORLD.xz / spacing) - 0.5 * side;
	vec2 cell = start + mod(id - start, vec2(side));
	vec3 seed = jitter(cell + 23.0 * float(ring));
	vec2 pos = (cell + 0.5 + (seed.xy - 0.5) * 1.18) * spacing;
	float d = distance(pos, CAMERA_POSITION_WORLD.xz);
	float weight = 1.0 - smoothstep(side * spacing * 0.34, side * spacing * 0.48, d);
	float inner = ring == 0 ? 5.8 : 2.5;
	weight *= ring == 2 ? smoothstep(10.0, 28.0, length(vec2(d, CAMERA_POSITION_WORLD.y))) : smoothstep(side * inner * 0.34, side * inner * 0.48, d);
	if (weight > 0.0) {
		weight *= chart_fade(pos);
	}
	float ridge = 0.0;
	if (weight > 0.0) {
		float hill = field(pos, 68.0);
		float patch = field(pos + vec2(135.0, -47.0), 21.0);
		ridge = smoothstep(0.49, 0.69, 0.48 * hill + 0.52 * patch);
		weight *= ridge;
	}
	if (weight < 0.004) {
		POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	} else {
		float species = field(pos.yx + 231.0, 39.0);
		float pine = step(0.635, species + 0.08 * seed.z);
		count = ring == 0 ? 4.0 : (ring == 1 ? 2.0 : 1.0);
		float size = (0.81 + 0.64 * seed.z) * spacing;
		float width = size * mix(1.42, 1.15, pine);
		float height = size * mix(1.36, 1.74, pine) / count;
		float lift = 0.62 + height * 0.54 + (2.15 + 0.28 * spacing) * ridge;
		vec3 center = vec3(pos.x, lift, pos.y);
		float down = (CAMERA_POSITION_WORLD.y - lift) / max(1.0, distance(CAMERA_POSITION_WORLD, center));
		// Tilt the crowns with the view so their tops are still visible from above.
		height = mix(height, width / count, smoothstep(0.48, 0.96, down));
		vec3 view = (VIEW_MATRIX * vec4(center, 1.0)).xyz;
		view.xy += VERTEX.xy * vec2(width, height);
		POSITION = PROJECTION_MATRIX * vec4(view, 1.0);

		vec2 wind = 0.36 * (f3d_weather_wind.w > 0.5 ? f3d_weather_wind.xy : vec2(0.9, 0.3) * TIME);
		float bank = field(pos - wind, 13.0);
		// Keep richer crowns in the near and middle banks. Converge to the
		// same pale skyline so the outer ring never becomes a dark stripe.
		float range_to_eye = length(vec2(d, CAMERA_POSITION_WORLD.y));
		float boost = clear_crowns ? 1.0 - smoothstep(190.0, 630.0, range_to_eye) : 0.0;
		float strength = mix(0.93, 1.0, boost) / (1.0 + range_to_eye / mix(184.0, 425.0, boost));
		vec3 gold = mix(vec3(0.73, 0.39, 0.046), vec3(0.68, 0.122, 0.026), seed.y);
		vec3 leaves = mix(gold, vec3(0.29, 0.34, 0.084), smoothstep(0.34, 0.68, species + 0.18 * (seed.x - 0.5)));
		leaves = mix(leaves, vec3(0.105, 0.16, 0.15), pine);
		leaves = mix(leaves, vec3(0.18, 0.21, 0.22), smoothstep(118.0, 500.0, d));
		shade = mix(mist_color(0.5, 0.5, down), leaves * horizon, strength);
		float density = 1.12 - mix(0.61, 0.25, boost) * bank;
		crown = vec4(weight * density, seed.x, pine * (1.0 - smoothstep(0.6, 0.94, down)), down);
	}
}

void fragment() {
	// Never depth-test against unknown geometry. A hidden structure must not
	// punch its silhouette into the crowns. Only explored foreground can occlude.
	float depth = texture(depth_texture, SCREEN_UV).r;
	float occlusion = 1.0;
	if (depth > 0.0) {
		vec3 surface = view_point(SCREEN_UV, depth, INV_PROJECTION_MATRIX);
		vec3 hit = (INV_VIEW_MATRIX * vec4(surface, 1.0)).xyz;
		vec3 ray = mat3(INV_VIEW_MATRIX) * (PROJECTION_MATRIX[3][3] == 0.0 ? normalize(surface) : vec3(0.0, 0.0, -1.0));
		float d = mist_distance(seen_texture, hit.xz, ray, 16.0);
		if (reveal < 1.0 && d > 0.0) {
			d = mix(min(d, mist_distance(previous_seen, hit.xz, ray, 16.0)), d, smoothstep(0.0, 1.0, reveal));
		}
		occlusion = 1.0 - smoothstep(0.0, 3.5, d);
		if (occlusion <= 0.0) {
			discard;
		}
	}
	float u = UV.x * count;
	float variation = fract(5.67 * crown.y + floor(u) * 0.61);
	vec2 p = vec2(fract(u) * 2.0 - 1.0, (1.0 - UV.y) * (1.0 + 0.35 * variation * step(1.5, count)));
	float detail = texture(noise_tex, vec2(u, UV.y) * 2.7 + crown.y).r - 0.5;
	float lobes = texture(noise_tex, vec2(u, UV.y) * 0.85 - crown.y).r - 0.5;
	float broadleaf = 0.87 - length(vec2(p.x, (p.y - 0.48) * 2.0)) + 0.48 * lobes;
	float conifer = (0.96 - p.y) * 1.13 - abs(p.x) + 0.095 * sin(26.0 * p.y + crown.y * 3.0) * (1.0 - p.y) + 0.27 * lobes;
	float edge = mix(broadleaf, conifer, crown.z) + detail * 0.28;
	float aa = clamp(fwidth(edge), 0.025, 0.18);
	float mask = smoothstep(-aa, aa, edge);
	float veil = smoothstep(0.06, clear_crowns ? 0.46 : 0.62, p.y + 0.31 * lobes + 0.07 * detail);
	ALBEDO = shade * (1.0 + (0.27 * lobes + 0.15 * detail) * crown.x);
	ALPHA = 0.88 * mask * veil * crown.x * occlusion * smoothstep(-0.025, 0.018, crown.w);
}
