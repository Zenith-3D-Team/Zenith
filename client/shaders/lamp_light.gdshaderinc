// Shared sampler for Zenith's far lamp & machine lightmap (`lamp_lights.gd`): 2D HDR light grid
// centred around the camera, sampled once per world fragment in surface shaders so distant lit
// areas glow warmly onto terrain and buildings at O(1) GPU cost without spending clustered light slots.

global uniform sampler2D f3d_lamp_light;
// xy = world origin (x, z) of UV (0, 0); z = tiles per texel; w = strength scale (<= 0.001 off).
global uniform vec4 f3d_lamp_light_rect;
// The map of Factorio's circles (lamp_lights.gd, `--lamp-circle`), read instead of the other while it counts: shares of
// the day, same place and size; rgb from coloured lamps, fires and glows, a from white lamps, which alone take
// f3d_lamp_tint. LAMP_ON_GROUND, defined before this include: what is drawn on Visuals.GROUND_LAYER, which the lamps'
// real lights leave out. f3d_lamp_day: rgb how much of noon's light is left on flat ground (linear), w noon's strength.
// f3d_lamp_tint: rgb a white lamp's light (linear; white as in Factorio, or warm), w 1 while this map counts.
// Noon itself, for what stands on the ground (looks.gd _put_lamp_day): f3d_lamp_sun and f3d_lamp_fill xyz towards the
// light (world), w its energy; f3d_lamp_shine x, y the strength of their highlights; f3d_lamp_shape x, y the light on
// an upright side and on a top over flat ground's, as a mean, for what has no true normals; z, w the light from above
// and from below.
global uniform sampler2D f3d_lamp_ground;
global uniform vec4 f3d_lamp_day;
global uniform vec4 f3d_lamp_tint;
global uniform vec4 f3d_lamp_shape;
global uniform vec4 f3d_lamp_sun;
global uniform vec4 f3d_lamp_fill;
global uniform vec4 f3d_lamp_shine;

vec3 lamp_light_sample(vec2 xz) {
	if (f3d_lamp_light_rect.w <= 0.001) {
		return vec3(0.0);
	}
	vec2 span = max(f3d_lamp_light_rect.z * vec2(textureSize(f3d_lamp_light, 0)), vec2(1.0));
	vec2 uv = (xz - f3d_lamp_light_rect.xy) / span;
	if (uv.x <= 0.0 || uv.y <= 0.0 || uv.x >= 1.0 || uv.y >= 1.0) {
		return vec3(0.0);
	}
	vec3 raw = max(texture(f3d_lamp_light, uv).rgb, vec3(0.0)) * f3d_lamp_light_rect.w;
	// Soft shoulder keeps overlapping lamp grids warm without blowing out to solid white.
	return raw / (vec3(1.0) + raw * 0.22);
}

// The lamps' shares of the day at a place, added up: rgb coloured ones, a white ones.
vec4 lamp_circles(vec2 xz) {
	if (f3d_lamp_light_rect.w <= 0.001) {
		return vec4(0.0);
	}
	vec2 span = max(f3d_lamp_light_rect.z * vec2(textureSize(f3d_lamp_ground, 0)), vec2(1.0));
	vec2 uv = (xz - f3d_lamp_light_rect.xy) / span;
	if (uv.x <= 0.0 || uv.y <= 0.0 || uv.x >= 1.0 || uv.y >= 1.0) {
		return vec4(0.0);
	}
	return max(texture(f3d_lamp_ground, uv), vec4(0.0));
}

// How much of the day the lamps bring back there, 0 to 1 (0 while the other map counts).
float lamp_day_share(vec2 xz) {
	if (f3d_lamp_tint.w <= 0.5) {
		return 0.0;
	}
	vec4 lamps = lamp_circles(xz);
	return min(max(lamps.r, max(lamps.g, lamps.b)) + lamps.a, 1.0);
}

// Factorio shows the ground that share of the way from its night to its day, on the screen; this is the light that
// does it. Nothing by day, and never more than the day.
vec3 lamp_ground_light(vec2 xz) {
	vec4 lamps = lamp_circles(xz);
	vec3 total = lamps.rgb + vec3(lamps.a);
	// No lamp reaches here (by day none does): nothing to work out, and this runs for every pixel of the world.
	if (max(total.r, max(total.g, total.b)) <= 0.0) {
		return vec3(0.0);
	}
	vec3 share = min(total, vec3(1.0));
	vec3 left = clamp(f3d_lamp_day.rgb, vec3(0.0), vec3(1.0));
	vec3 was = pow(left, vec3(1.0 / 2.2));
	vec3 lamp_tint = mix(vec3(1.0), f3d_lamp_tint.rgb, lamps.a / max(total, vec3(0.0001)));
	return max(pow(mix(was, vec3(1.0), share), vec3(2.2)) - left, vec3(0.0)) * f3d_lamp_day.w * lamp_tint;
}

// The same for what stands on the ground: in Factorio all of it shows its day under a lamp. For cards and plants,
// whose normals say little, by `up` alone; the rest has LAMP_DAY_EMISSION. Nothing while the other map counts.
vec3 lamp_day_emission(vec3 albedo, vec2 xz, float up) {
	if (f3d_lamp_tint.w <= 0.5) {
		return vec3(0.0);
	}
	return albedo * lamp_ground_light(xz) * mix(f3d_lamp_shape.x, f3d_lamp_shape.y, clamp(up, 0.0, 1.0));
}

// A light's highlight on metal, times its energy, as Godot's own (GGX, scene_forward_lights_inc.glsl; pi taken out on
// both sides): `alpha` the roughness squared.
float lamp_highlight(vec3 n, vec3 v, vec3 l, float alpha) {
	float nl = max(dot(n, l), 0.0);
	float nv = max(dot(n, v), 0.0001);
	vec3 h = normalize(l + v);
	float nh = clamp(dot(n, h), 0.0, 1.0);
	float a = nh * alpha;
	float k = alpha / max(1.0 - nh * nh + a * a, 0.0001);
	float seen = clamp(0.5 / max(mix(2.0 * nl * nv, nl + nv, alpha), 0.0001), 0.0, 1.0);
	return nl * k * k * seen;
}

// What a surface sends to the eye at noon in this look, for as much of the day as the lamps bring back: noon's sun, fill
// and sky on it as Godot adds them up (without shadows). A metal has no light of its own colour from all round, only
// highlights and the sky and ground in it. `n` its normal and `v` towards the eye, both in the world.
vec3 lamp_day_surface(vec3 albedo, float metal, float rough, vec2 xz, vec3 n, vec3 v) {
	if (f3d_lamp_tint.w <= 0.5) {
		return vec3(0.0);
	}
	vec3 light = lamp_ground_light(xz) / max(f3d_lamp_day.w, 0.001);
	if (light.r + light.g + light.b <= 0.00001) {
		return vec3(0.0);
	}
	float matte = f3d_lamp_sun.w * max(dot(n, f3d_lamp_sun.xyz), 0.0) + f3d_lamp_fill.w * max(dot(n, f3d_lamp_fill.xyz), 0.0)
		+ mix(f3d_lamp_shape.w, f3d_lamp_shape.z, 0.5 + 0.5 * n.y);
	vec3 seen = albedo * matte;
	if (metal > 0.01) {
		float r = clamp(rough, 0.05, 1.0);
		float nv = clamp(dot(n, v), 0.0001, 1.0);
		// The share of the surroundings a rough surface mirrors (Karis' fit of what Godot looks up in a table).
		vec4 c = r * vec4(-1.0, -0.0275, -0.572, 0.022) + vec4(1.0, 0.0425, 1.04, -0.04);
		float edge = min(c.x * c.x, exp2(-9.28 * nv)) * c.x + c.y;
		float tinted = -1.04 * edge + c.z;
		float plain = 1.04 * edge + c.w;
		vec3 mirror = albedo * tinted + vec3(plain);
		vec3 again = vec3(1.0) + albedo * (1.0 / max(tinted + plain, 0.05) - 1.0);
		float up = 2.0 * dot(n, v) * n.y - v.y;
		float around = mix(f3d_lamp_shape.w, f3d_lamp_shape.z, smoothstep(-max(r, 0.08), max(r, 0.08), up));
		float highlight = f3d_lamp_sun.w * f3d_lamp_shine.x * lamp_highlight(n, v, f3d_lamp_sun.xyz, r * r)
			+ f3d_lamp_fill.w * f3d_lamp_shine.y * lamp_highlight(n, v, f3d_lamp_fill.xyz, r * r);
		seen = mix(seen, (albedo * highlight + mirror * around) * again, clamp(metal, 0.0, 1.0));
	}
	return seen * light;
}

// The line every lit shader of the world ends its fragment() with, once ALBEDO, METALLIC, ROUGHNESS and NORMAL are what
// they will be: `EMISSION += LAMP_DAY_EMISSION;` (tools/test_lamp_light.py finds the ones that forget it).
#define LAMP_DAY_EMISSION lamp_day_surface(ALBEDO, METALLIC, ROUGHNESS, (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xz, normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz), normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz))

vec3 lamp_light_emission(vec3 albedo, vec2 xz, float height, float up) {
	if (f3d_lamp_tint.w > 0.5) {
#ifdef LAMP_ON_GROUND
		return albedo * lamp_ground_light(xz);
#else
		return lamp_day_emission(albedo, xz, up);
#endif
	}
	vec3 l = lamp_light_sample(xz);
	if (dot(l, vec3(1.0)) <= 1e-5) {
		return vec3(0.0);
	}
	float h_fade = 1.0 / (1.0 + max(height, 0.0) * 0.42);
	float dir_weight = mix(1.05, 1.0, clamp(up, 0.0, 1.0));
	return albedo * l * h_fade * dir_weight;
}
