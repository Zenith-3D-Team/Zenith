shader_type spatial;
// The electricity on a beacon's mast (beacon_lights.gd): one open sleeve round it, as wide at each height as the model's
// mast (the table `fit`, a pack's after another's; INSTANCE_CUSTOM.x says which). Only its front adds light.
// `legacy`: --beacon-module-tint=off, the model's former cyan bands, in their former shape.
render_mode unshaded, blend_add, depth_draw_never, cull_back, fog_disabled, shadows_disabled;

#include "res://shaders/ground_height.gdshaderinc"
#include "res://shaders/beacon_pulse.gdshaderinc"

const int FIT = 36;  // radii a pack, every 0.05 tile from 0.75 up
uniform float fit[72];
uniform float reach = 128.0;
uniform bool legacy = false;

varying flat float cycle;
varying flat float shown;
varying float height;
varying vec2 radial;

void vertex() {
	vec3 at = MODEL_MATRIX[3].xyz;
	cycle = beacon_cycle(at);
	radial = normalize(VERTEX.xz);
	float along = VERTEX.y * 0.5 + 0.5;
	float radius;
	if (legacy) {
		shown = 1.0;
		height = mix(0.23, 2.56, along);
		radius = mix(0.42, 0.24, smoothstep(0.25, 0.54, height));
		radius = mix(radius, 0.157, smoothstep(0.54, 0.87, height));
		radius -= 0.05 * smoothstep(1.0, 1.98, height);
		radius = mix(radius, 0.054, smoothstep(1.99, 2.10, height));
		radius -= 0.034 * smoothstep(2.10, 2.56, height);
	} else {
		shown = 1.0 - beacon_thin(at, CAMERA_POSITION_WORLD);
		height = mix(0.75, 2.5, along);
		float s = clamp((height - 0.75) / 0.05, 0.0, float(FIT - 1));
		int i = min(int(s), FIT - 2);
		int first = int(INSTANCE_CUSTOM.x + 0.5) * FIT;
		// (/ cos(PI / 16): the 16 flat sides clear the mast too)
		radius = mix(fit[first + i], fit[first + i + 1], s - float(i)) * 1.0196;
	}
	VERTEX = vec3(radial * radius, height).xzy;
	VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
	if (distance(at, CAMERA_POSITION_WORLD) > reach || shown <= 0.0) {
		VERTEX = vec3(0.0);
	}
}

// Distance to a repeating line around the sleeve, in turns.
float line_at(float turn) {
	return abs(fract(turn + 0.5) - 0.5);
}

float spark(float x, float step_no) {
	return fract(sin(x * 17.17 + step_no * 11.13) * 1357.19) - 0.5;
}

void fragment() {
	if (legacy) {
		// Same nine starts and reveal strokes as the former BeaconPulse clip.
		float ring = (height - 1.04) / 0.11;
		float k = floor(ring);
		float t = clamp((fract(f3d_anim_time.x / 1.5) - 0.018 - k * 0.078) / 0.266, 0.0, 1.0);
		float lift = sin(PI * t);
		float band = 1.0 - smoothstep(0.10, 0.21, abs(fract(ring) - 0.75));
		ALBEDO = COLOR.rgb;
		ALPHA = band * smoothstep(0.55, 0.95, lift * lift) * step(0.0, k) * step(k, 8.0);
	} else {
		float h = height - beacon_height(cycle);
		float needle = smoothstep(1.96, 2.16, height);
		float width = mix(0.19, 0.087, needle);
		float envelope = exp(-h * h / (width * width));
		float turn = atan(-radial.y, radial.x) / TAU;
		float ring = (height - 0.973) / 0.11;
		float winding = 1.0 - smoothstep(0.07, 0.25, line_at(ring - turn));
		// Three short arcs per turn, somewhere else four times a pulse (under three times a second).
		float step_no = floor(cycle * 4.0);
		float segment = ring * 3.0;
		float jitter = mix(spark(floor(segment), step_no), spark(floor(segment) + 1.0, step_no), fract(segment));
		float path = UV.x * 3.0 + 0.53 * jitter;
		float fork = 0.22 * sin(PI * fract(ring));
		float d = min(line_at(path), line_at(path + fork) + 0.016);
		float arc = 1.0 - smoothstep(0.009, 0.044 + min(fwidth(path), 0.09), d);
		float core = mix(max(winding, arc), 0.72 + 0.28 * arc, needle);
		vec3 edge = COLOR.rgb * (0.42 + 1.75 * core);
		ALBEDO = edge + vec3(1.22 * core * core);
		ALPHA = min(1.0, beacon_bright(cycle) * (envelope + 0.18 * exp(-abs(h) * 4.4))) * shown;
	}
}
