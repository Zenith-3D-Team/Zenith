shader_type spatial;
// Cracks over a space platform's damaged foundation (platform_edge.gd): one flat square a tile, its damage (0 to 1) in
// INSTANCE_CUSTOM.x and a number of its own in .y, so that no two tiles crack alike. The lines are the borders of a
// cell noise: with little damage a few thin ones near the tile's middle, with much a web across it and darker pieces.
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

#include "res://shaders/ground_height.gdshaderinc"

varying flat vec2 tile;

void vertex() {
	tile = INSTANCE_CUSTOM.xy;
	VERTEX = ground_lift(VERTEX, MODEL_MATRIX);
}

vec2 cell_point(vec2 cell) {
	vec2 p = vec2(dot(cell, vec2(127.1, 311.7)), dot(cell, vec2(269.5, 183.3))) + tile.y * 17.0;
	return 0.1 + 0.8 * fract(sin(p) * 43758.5453);
}

// x: the distance to the nearest border between two cells, y: a number of the cell.
vec2 cells(vec2 p) {
	vec2 base = floor(p);
	vec2 f = p - base;
	vec2 nearest = vec2(0.0);
	vec2 its_cell = vec2(0.0);
	float best = 8.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 c = vec2(float(x), float(y));
			vec2 to = c + cell_point(base + c) - f;
			float d = dot(to, to);
			if (d < best) {
				best = d;
				nearest = to;
				its_cell = c;
			}
		}
	}
	float border = 8.0;
	for (int y = -2; y <= 2; y++) {
		for (int x = -2; x <= 2; x++) {
			vec2 c = its_cell + vec2(float(x), float(y));
			vec2 to = c + cell_point(base + c) - f;
			vec2 across = to - nearest;
			if (dot(across, across) > 0.0001) {
				border = min(border, dot(0.5 * (nearest + to), normalize(across)));
			}
		}
	}
	return vec2(border, fract(sin(dot(base + its_cell, vec2(41.3, 289.1)) + tile.y) * 951.135));
}

void fragment() {
	float damage = clamp(tile.x, 0.0, 1.0);
	vec2 c = cells(UV * 3.0);
	float width = mix(0.02, 0.09, damage);
	float soft = max(fwidth(c.x), 0.004);
	float line = 1.0 - smoothstep(width, width + soft + 0.02, c.x);
	// Little damage: only what lies near the middle.
	float reach = mix(0.28, 0.95, damage);
	float inside = 1.0 - smoothstep(reach * 0.75, reach, length(UV - 0.5) * 1.42);
	float dark = step(0.75 - 0.4 * damage, c.y) * damage * 0.35;
	ALBEDO = vec3(0.015, 0.014, 0.013);
	ALPHA = max(line * mix(0.75, 0.95, damage), dark) * inside;
}
