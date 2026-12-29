#include "res://shaders/noise.gdshaderinc"

global uniform vec2 f3d_anim_time;
global uniform float f3d_time;
instance uniform float f3d_glow : instance_index(0) = -1.0;
instance uniform float f3d_lod_fade : instance_index(3) = 1.0;

// Same coordinates as the flared bell in space_orbital.py, in Godot axes.
const vec3 MOUTH = vec3(0.0, -0.25, 5.07);
const vec3 AXIS = vec3(0.0, 0.0, 1.0);
const float EXHAUST_LENGTH = 12.4;

// anim.gd's timed MultiMesh data. c.a is the brightness at the most recent
// change. Sample it later downstream as the last puff travels away.
float burn_level(vec4 c, float delay) {
	if (f3d_glow >= 0.0) return f3d_glow;
	if (c.b >= -0.5) return c.a;
	int flags = int(floor(-c.b - 1.0));
	float stamp = (flags & 2) != 0 ? f3d_anim_time.y : f3d_anim_time.x;
	float goal = (flags & 4) != 0 ? 1.0 : 0.0;
	return goal + (c.a - goal) * exp(-max(stamp - c.r - delay, 0.0) / (goal > 0.5 ? 0.25 : 0.9));
}

// Match the instance fade clock used by the solid parts of the engine.
float exhaust_lod() {
	float lod = f3d_lod_fade;
	if (abs(lod) >= 10.0) {
		float t = clamp(mod(f3d_time - (abs(lod) - 10.0) + 3600.0, 3600.0) / 0.4, 0.0, 1.0);
		lod = lod > 0.0 ? t : 1.0 - t;
	} else if (lod >= 1.5) {
		lod = 3.0 - lod;
	}
	return clamp(lod, 0.0, 1.0);
}
