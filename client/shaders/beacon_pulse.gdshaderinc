// A beacon's pulse, shared by the electricity on its mast (beacon_light.gdshader) and its glow (beacon_glow.gdshader).
// It climbs the mast once in 1.5 s with one smooth swell: no brightness here changes more often than that, for players
// sensitive to flashing. It runs on the clock the machines' moving parts run on (anim.gd).
global uniform vec2 f3d_anim_time;

const float BEACON_PERIOD = 1.5;

// 0 to 1 through the pulse, each beacon at its own place in it (`at`: its place in the world).
float beacon_cycle(vec3 at) {
	float phase = fract(dot(at.xz, vec2(0.381966, 0.618731)) + fract(at.x * 0.1031) * fract(at.z * 0.3571));
	return fract(f3d_anim_time.x / BEACON_PERIOD + phase);
}

// The height of the light, tiles.
float beacon_height(float u) {
	return mix(0.75, 2.5, smoothstep(0.1, 0.95, u));
}

float beacon_bright(float u) {
	return smoothstep(0.0, 0.3, u) * (1.0 - smoothstep(0.6, 1.0, u));
}

// 0 near, 1 where the mast's electricity is too thin to see and the steady glow stands in for it.
float beacon_thin(vec3 at, vec3 camera) {
	return smoothstep(24.0, 34.0, distance(vec3(at.x, 0.0, at.z), camera));
}
