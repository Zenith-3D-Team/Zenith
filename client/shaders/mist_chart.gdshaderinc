// Shared by the opaque fog and the decorative treetop pass.
uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform sampler2D seen_texture : filter_nearest, repeat_disable;
uniform sampler2D noise_tex : hint_default_white, filter_linear_mipmap, repeat_enable;
// The chunk at the texture's first texel, and the texture's size in chunks.
uniform vec2 origin_chunk = vec2(0.0);
uniform float chart_size = 256.0;
uniform vec3 horizon : source_color = vec3(0.7, 0.8, 0.88);
uniform sampler2D previous_seen : filter_nearest, repeat_disable;
uniform float reveal = 1.0;
uniform bool clear_crowns = true;

float covered(sampler2D chart, vec2 chunk) {
	vec2 p = chunk - origin_chunk;
	if (p.x < 0.0 || p.y < 0.0 || p.x >= chart_size || p.y >= chart_size) {
		return 0.0;
	}
	return texelFetch(chart, ivec2(p), 0).r;
}

// Warm diffuse haze near the horizon, cooler rolling banks below it. Both follow the
// planet's current horizon, so night, sunset and weather need no separate fog palette.
vec3 mist_color(float bank, float fine, float down) {
	float light = dot(horizon, vec3(0.2126, 0.7152, 0.0722));
	float day = smoothstep(0.03, 0.55, light);
	float low = smoothstep(0.0, 0.09, down);
	vec3 pearl = mix(horizon, vec3(light), 0.50 * day);
	vec3 haze = pearl * mix(vec3(1.0), vec3(1.15, 1.045, 0.925), day);
	vec3 cloud = mix(haze * 0.79, pearl * vec3(1.09, 1.13, 1.17), bank);
	cloud *= 1.0 + (fine - 0.5) * 0.075;
	return mix(horizon, mix(haze, cloud, 0.35 + 0.65 * smoothstep(0.02, 0.32, down)), low);
}

vec3 view_point(vec2 uv, float depth, mat4 inv_projection) {
	vec4 p = inv_projection * vec4(uv * 2.0 - 1.0, depth, 1.0);
	return p.xyz / p.w;
}

// Nearest unknown chunk, measured from inside explored land. The three near
// neighbours suffice up to 16 tiles. Only a wider fade can reach the far five.
float inside_chart(sampler2D chart, vec2 tile, float reach) {
	vec2 c = floor(tile / 32.0);
	if (covered(chart, c) < 0.5) {
		return 0.0;
	}
	vec2 offset = tile - (c * 32.0 + 16.0);
	vec2 side = step(vec2(0.0), offset) * 2.0 - 1.0;
	vec2 d = 16.0 - abs(offset);
	vec2 x = vec2(side.x, 0.0);
	vec2 z = vec2(0.0, side.y);
	float dx = mix(d.x, reach, covered(chart, c + x));
	float dz = mix(d.y, reach, covered(chart, c + z));
	float corner = mix(length(d), reach, covered(chart, c + side));
	float best = min(min(dx, dz), corner);
	if (best <= 16.0) {
		return best;
	}
	// Include the opposite sides and all remaining corners. Euclidean corner
	// distances keep the banks continuous across centre lines and chunk seams.
	vec2 opposite = 32.0 - d;
	best = min(best, mix(opposite.x, reach, covered(chart, c - x)));
	best = min(best, mix(opposite.y, reach, covered(chart, c - z)));
	best = min(best, mix(length(vec2(opposite.x, d.y)), reach, covered(chart, c - x + z)));
	best = min(best, mix(length(vec2(d.x, opposite.y)), reach, covered(chart, c + x - z)));
	return min(best, mix(length(opposite), reach, covered(chart, c - side)));
}

// Looking back into explored land from the fog, a low unknown object can
// replace a partly clear patch of ground behind it. Keep both pixels in the
// same opaque bank. The short camera-side segment only matters at entry.
float mist_distance(sampler2D chart, vec2 tile, vec3 ray, float reach) {
	float d = inside_chart(chart, tile, reach);
	if (d <= 0.0 || d >= 16.0) {
		return d;
	}
	vec2 front = tile - ray.xz * min(10.0, 2.6 / max(0.01, -ray.y));
	float entry = inside_chart(chart, front, 16.0);
	return mix(min(d, entry), d, smoothstep(10.0, 16.0, d));
}
