shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_premul_alpha, fog_disabled;

#include "res://shaders/pollution.gdshaderinc"
#include "res://shaders/lamp_light.gdshaderinc"
#include "res://shaders/smoke_light.gdshaderinc"
#include "res://shaders/smoke_over.gdshaderinc"

// GPU-simulated rising machine smoke plumes, clean white steam, and ground-level mining drill dust.
// Driven by a ring-buffer MultiMeshInstance3D (client/scripts/fx/machine_plumes.gd) so existing puffs
// continue climbing, drifting, and fading smoothly even when a machine winds down or stops.

uniform float sim_time = 0.0;
// The same clock never turned back (machine_plumes.gd), for the swirl and the noise.
uniform float anim_time = 0.0;
uniform float height_scale = 1.0;
uniform float width_scale = 1.0;
uniform float opacity_scale = 1.0;
uniform float rise_speed_scale = 1.0;
uniform float wind_bend = 1.0;
uniform float fade_dist = 180.0;
uniform vec3 wind_dir = vec3(0.92, 0.0, 0.39);
uniform vec3 sun_dir = vec3(-0.42, 0.48, -0.77);
uniform float night_factor = 0.0;
// What is left of noon's light on the smoke (scene_light.gd). Negative: as before, dimmed to 0.28 of its daylight
// colour by night_factor (--smoke-data=old).
uniform vec3 scene_light = vec3(-1.0);

uniform vec3 coal_dark : source_color = vec3(0.08, 0.078, 0.075);
uniform vec3 coal_lit : source_color = vec3(0.28, 0.27, 0.25);
uniform vec3 industrial_dark : source_color = vec3(0.22, 0.21, 0.20);
uniform vec3 industrial_lit : source_color = vec3(0.50, 0.48, 0.45);
uniform vec3 steam_tint : source_color = vec3(0.95, 0.97, 0.99);
uniform vec3 ember_color : source_color = vec3(0.65, 0.20, 0.04);
uniform float ember_strength = 0.35;

uniform float pollution_dynamic = 0.0;
uniform float pollution_sensitivity = 1.15;
uniform float pollution_floor = 0.0;
uniform float pollution_boost = 0.0;

varying vec2 v_uv;
varying float v_t;
varying float v_style;
varying float v_ember;
varying float v_seed;
varying float v_alpha_w;
varying float v_pol;
varying vec3 v_tint;
varying vec3 v_light;

float p_hash(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float p_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = p_hash(i);
	float b = p_hash(i + vec2(1.0, 0.0));
	float c = p_hash(i + vec2(0.0, 1.0));
	float d = p_hash(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float p_fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	mat2 rot = mat2(vec2(0.80, 0.60), vec2(-0.60, 0.80));
	for (int i = 0; i < 4; i++) {
		v += a * p_noise(p);
		p = rot * p * 2.06 + vec2(11.3, 27.1);
		a *= 0.5;
	}
	return v;
}

// The two of a source's puff, half the work for nearly the same clouds (as bright on average as p_fbm).
float p_few(vec2 p) {
	return (0.5 * p_noise(p) + 0.25 * p_noise(mat2(vec2(0.80, 0.60), vec2(-0.60, 0.80)) * p * 2.06 + vec2(11.3, 27.1))) * 1.25;
}

void vertex() {
	vec3 birth_pos = MODEL_MATRIX[3].xyz;
	float r0 = MODEL_MATRIX[0].x;
	float r1 = MODEL_MATRIX[0].y;
	float life = MODEL_MATRIX[0].z;
	vec3 vel = MODEL_MATRIX[1].xyz;
	float wind_s = MODEL_MATRIX[2].x;
	float accel_y = MODEL_MATRIX[2].y;
	float swirl_a = MODEL_MATRIX[2].z;

	float birth_time = INSTANCE_CUSTOM.x;
	float style_kind = INSTANCE_CUSTOM.y;
	float ember_amt = INSTANCE_CUSTOM.z;
	float seed = INSTANCE_CUSTOM.w;

	float is_dust = step(0.85, style_kind);
	// A puff of a prototype's own smoke source (machine_plumes.gd STYLE_SOURCE): size, life and rise are its numbers.
	bool is_source = style_kind > 0.39 && style_kind < 0.46;
	v_light = scene_light;
	float is_steam = step(0.50, style_kind) * (1.0 - is_dust);
	float is_smoke = clamp(1.0 - is_dust - is_steam, 0.0, 1.0);

	float h_s = mix(1.0, max(height_scale, 0.25), 1.0 - is_dust);
	float spd_s = mix(1.0, max(rise_speed_scale, 0.30), 1.0 - is_dust);
	float stack_pol = 1.0;
	if (pollution_boost > 0.01 && is_smoke > 0.5) {
		if (pollution_dynamic > 0.5) {
			vec3 pv = pollution_vol_at(birth_pos.xz);
			float p = max(pv.x * 0.75, max(pv.y * 1.08, pv.z * 0.55)) * pollution_sensitivity;
			stack_pol = clamp(max(p, pollution_floor), 0.0, 1.0);
		}
	} else {
		stack_pol = 0.0;
	}
	float has_pol = is_smoke * step(0.01, pollution_boost);
	float pol_h = mix(1.0, mix(0.68, 1.0 + 0.45 * pollution_boost, stack_pol), has_pol);
	float pol_r = mix(1.0, mix(0.72, 1.0 + 0.38 * pollution_boost, stack_pol), has_pol);

	float height_mult = mix(1.0, clamp(h_s * pol_h, 0.40, 2.50), 1.0 - is_dust);
	float eff_life = is_source ? life : (life * height_mult) / spd_s;
	float age = sim_time - birth_time;

	if (life <= 0.001 || eff_life <= 0.001 || age < -0.05 || age >= eff_life || COLOR.a <= 0.001) {
		POSITION = vec4(0.0, 0.0, 2.0, 1.0);
		v_uv = vec2(0.0);
		v_t = 1.0;
		v_style = style_kind;
		v_ember = 0.0;
		v_seed = 0.0;
		v_alpha_w = 0.0;
		v_pol = 0.0;
		v_tint = vec3(0.0);
	} else {
		age = max(age, 0.0);
		float t = age / eff_life;

		vec2 wxz = length(wind_dir.xz) > 0.001 ? normalize(wind_dir.xz) : vec2(0.92, 0.39);
		vec3 puff_center;
		float radius;

		if (is_dust > 0.5) {
			float drag_t = (1.0 - exp(-age * 1.8)) / 1.8;
			float y_off = max(0.0, vel.y * drag_t - 0.14 * age * age);
			vec2 drift = vel.xz * drag_t + wxz * (wind_s * 0.35 * age * max(wind_bend, 0.25));
			puff_center = birth_pos + vec3(drift.x, y_off, drift.y);
			radius = mix(r0, r1, pow(t, 0.70)) * mix(0.88, 1.14, seed);
		} else if (is_source) {
			// accel_y: what a tick leaves of the rise; ember_amt: the share of the life it grows in.
			float k = clamp(accel_y, 0.0, 1.0);
			float rise = k < 0.99999 ? (1.0 - pow(k, age * 60.0)) / (60.0 * (1.0 - k)) : age;
			puff_center = birth_pos + vec3(wxz.x * wind_s * max(wind_bend, 0.0) * age + vel.x * age, vel.y * spd_s * rise,
				wxz.y * wind_s * max(wind_bend, 0.0) * age + vel.z * age);
			radius = mix(r0, r1, ember_amt > 0.001 ? min(t / ember_amt, 1.0) : 1.0) * max(width_scale, 0.3);
		} else {
			float y_off = vel.y * spd_s * age + 0.5 * accel_y * spd_s * age * age;
			vec2 drift = wxz * (wind_s * max(wind_bend, 0.0) * pow(t, 1.45) * (1.8 + y_off * 0.42)) + vel.xz * age;
			float sp = t * 3.8 + seed * 37.0 + anim_time * 0.35;
			float sa = swirl_a * pow(t, 0.9) * max(width_scale, 0.3) * pol_r;
			vec2 swirl = vec2(sin(sp), cos(sp * 0.87 + 1.3)) * sa;
			puff_center = birth_pos + vec3(drift.x + swirl.x, y_off, drift.y + swirl.y);
			radius = mix(r0, r1, pow(t, 0.85)) * max(width_scale, 0.3) * pol_r * mix(0.86, 1.15, seed);
		}

		vec3 cam_right = normalize(INV_VIEW_MATRIX[0].xyz);
		vec3 cam_up = normalize(INV_VIEW_MATRIX[1].xyz);
		float spin = seed * 6.2831853 + (seed > 0.5 ? 1.0 : -1.0) * t * 0.9;
		float cs = cos(spin);
		float sn = sin(spin);
		vec2 qxy = vec2(VERTEX.x * cs - VERTEX.y * sn, VERTEX.x * sn + VERTEX.y * cs);
		vec3 world_pos = puff_center + (cam_right * qxy.x + cam_up * qxy.y) * radius;
		POSITION = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(world_pos, 1.0));

		float cam_dist = length(CAMERA_POSITION_WORLD - puff_center);
		float mouth_fade = smoothstep(0.0, is_dust > 0.5 ? 0.08 : 0.06, t);
		float end_fade = 1.0 - smoothstep(is_dust > 0.5 ? 0.32 : 0.28, 1.0, t);
		float near_fade = smoothstep(1.2, 4.0, cam_dist);
		float fade_end = max(fade_dist, 40.0);
		float far_fade = 1.0 - smoothstep(fade_end * 0.78, fade_end * 1.12, cam_dist);
		float pol_alpha = mix(1.0, mix(0.50, 1.0, stack_pol), has_pol);
		float vis_scale = mix(max(opacity_scale, 0.0), 1.0, is_dust);

		if (is_source) {
			// swirl_a: the fades, whole hundredths in and the rest away (shares of the life).
			float fade_in = floor(swirl_a) / 100.0;
			float fade_out = fract(swirl_a) / 0.99;
			mouth_fade = fade_in > 0.001 ? min(t / fade_in, 1.0) : 1.0;
			end_fade = fade_out > 0.001 ? min((1.0 - t) / fade_out, 1.0) : 1.0;
			pol_alpha = 1.0;
		}
		if (scene_light.x >= 0.0) {
			v_light = smoke_light(scene_light, puff_center);
		}

		v_uv = VERTEX.xy;
		v_t = t;
		v_style = style_kind;
		v_ember = is_source ? 0.0 : ember_amt;
		v_seed = seed * 37.0 + COLOR.r * 19.0 + COLOR.b * 43.0;
		v_alpha_w = mouth_fade * end_fade * near_fade * far_fade * COLOR.a * vis_scale * pol_alpha;
		if (is_source) {
			// The last faint breath of a puff is its largest and hardly shows: a fiftieth is taken off all of it.
			v_alpha_w = max(v_alpha_w - 0.02, 0.0) * 1.02;
			if (v_alpha_w <= 0.0) {
				POSITION = vec4(0.0, 0.0, 2.0, 1.0);
			}
		}
		v_pol = stack_pol;
		v_tint = COLOR.rgb;
	}
}

void fragment() {
	float r = length(v_uv);
	if (r > 1.0 || v_alpha_w <= 0.004) {
		discard;
	}

	float is_dust = step(0.85, v_style);
	float is_steam = step(0.50, v_style) * (1.0 - is_dust);

	float n_scale = mix(2.35, 3.35, is_dust);
	vec2 np = v_uv * n_scale + vec2(v_seed, v_seed * 0.63 - anim_time * (0.08 + 0.08 * is_dust));
	bool is_source = v_style > 0.39 && v_style < 0.46;
	vec2 np2 = np * 1.9 + vec2(4.2, -anim_time * 0.12);
	float n = is_source ? p_few(np) : p_fbm(np);
	float n2 = is_source ? p_few(np2) : p_fbm(np2);

	float edge = r + (n - 0.5) * mix(0.56, 0.70, is_dust) + (n2 - 0.5) * 0.22 + smoothstep(0.60, 1.0, v_t) * 0.34;
	float mask = 1.0 - smoothstep(0.18, 0.92, edge);
	if (mask < 0.004) {
		discard;
	}
	float lobes = smoothstep(0.24, 0.78, n * 0.65 + n2 * 0.35);
	float core = (1.0 - smoothstep(0.08, 0.96, edge)) * mix(0.60, 1.15, lobes);

	vec3 nrm = normalize(vec3(
		v_uv.x + (n - 0.5) * 0.95,
		-v_uv.y + (n2 - 0.5) * 0.95 + 0.28,
		sqrt(max(1.0 - r * r, 0.05))
	));
	vec3 s_dir = normalize(vec3(sun_dir.x, max(sun_dir.y, 0.35), sun_dir.z));
	float top_lit = clamp(nrm.y * 0.58 + 0.42, 0.0, 1.0);
	float sun_lit = clamp(dot(nrm, s_dir) * 0.5 + 0.5, 0.0, 1.0);
	float crease = mix(0.45, 1.15, lobes);
	float shade_w = clamp((top_lit * 0.55 + sun_lit * 0.45) * crease, 0.0, 1.0);
	float alt_lift = smoothstep(0.05, 0.85, v_t);

	vec3 base_col = vec3(0.0);
	float hot = 0.0;
	float style_alpha = 1.0;
	if (is_dust > 0.5) {
		base_col = mix(v_tint * 0.70, v_tint * 1.14, shade_w);
		style_alpha = 1.12;
	} else if (v_style > 0.20 && v_style < 0.30) {
		// A recipe's colour (machine_plumes.gd STYLE_TINTED): the puff's own, shaded as the other smoke is.
		base_col = mix(v_tint * 0.70, v_tint * 1.14, shade_w);
		style_alpha = 1.18;
	} else if (is_steam > 0.5) {
		// Clean white steam stays crisp white regardless of industrial smoke darkening.
		base_col = mix(steam_tint * 0.80, steam_tint * 1.06, shade_w);
		core *= 0.88;
	} else if (v_style < 0.18) {
		// Deep coal soot (boiler, burner inserter, burner drill, furnaces).
		vec3 c_dark = mix(coal_dark * 0.55, coal_dark * 0.40, step(0.01, pollution_boost) * v_pol);
		base_col = mix(c_dark, coal_lit * 1.18, shade_w * mix(0.32, 0.72, alt_lift));
		style_alpha = 1.05;
		hot = (1.0 - smoothstep(0.0, 0.06, v_t)) * v_ember * ember_strength * (0.28 + night_factor * 1.05);
	} else if (is_source) {
		// The prototype's own colour (v_tint, as on the screen), light above and dark in the folds as Factorio's
		// smoke picture is, laid over as Factorio lays it.
		vec4 over = smoke_over(min(v_tint * mix(0.70, 1.35, shade_w), vec3(2.0)), clamp(mask * core * v_alpha_w * 0.84, 0.0, 0.84));
		if (max(over.a, max(over.r, max(over.g, over.b))) < 0.0008) {
			discard;
		}
		ALBEDO = over.rgb * (v_light.x < 0.0 ? vec3(1.0) : v_light);
		ALPHA = over.a;
	} else {
		// Industrial grey/ash smoke, shifting dirtier with heavy pollution when an add-on requests it.
		vec3 i_col = mix(industrial_dark * 0.75, industrial_lit, shade_w * mix(0.42, 0.82, alt_lift));
		vec3 c_col = mix(coal_dark * 0.60, coal_lit, shade_w * mix(0.32, 0.70, alt_lift));
		base_col = mix(i_col, c_col, step(0.01, pollution_boost) * smoothstep(0.15, 0.90, v_pol) * 0.65);
		style_alpha = 1.18;
		hot = (1.0 - smoothstep(0.0, 0.06, v_t)) * v_ember * ember_strength * (0.25 + night_factor * 0.95);
	}

	base_col *= v_light.x < 0.0 ? vec3(mix(1.0, 0.28, clamp(night_factor, 0.0, 1.0))) : v_light;
	base_col += ember_color * hot * core;

	float alpha = clamp(mask * core * v_alpha_w * 0.68 * style_alpha, 0.0, 0.78);
	if (!is_source) {
		if (alpha < 0.002) {
			discard;
		}
		ALBEDO = base_col * alpha;  // (blend_premul_alpha)
		ALPHA = alpha;
	}
}
