shader_type canvas_item;
render_mode blend_mix, unshaded;
// Vulcanus' demolisher territories on the map (map_layers.gd, `territory` layer, --map-territory=new,
// the default): one quad a territory chunk (its ground) and one a border edge (its band, or the plain
// line far out), all in one mesh in tile coordinates drawn in one call. The stripes are worked out
// here the way the old path clipped them in GDScript: a stripe wherever x + y (tiles) lies in the
// first half of the period, the phase global so the stripes run on unbroken from chunk to chunk and
// edge to edge. Each colour below is the old path's two draws already put one over the other (a
// stripe over the wash, the red tape over its dark band), so one quad gives the same pixels; the
// border's quads come in the old order, so where bands overlap they blend as before.
// Per vertex: UV.x = x + y in tiles, UV.y = kind (0 ground, 1 striped border, 2 plain border line).

uniform float ground_period = 4.0;
uniform float border_period = 1.0;
uniform bool ground_striped = true;
// Plain vec4s, not source_color: the canvas draws in the colours' own (sRGB) values, as draw_rect.
uniform vec4 wash = vec4(0.9, 0.12, 0.08, 0.1);
uniform vec4 ground_stripe = vec4(0.9, 0.12, 0.08, 0.334);
uniform vec4 border_dark = vec4(0.12, 0.02, 0.01, 0.8);
uniform vec4 border_stripe = vec4(0.9, 0.12, 0.08, 0.97);
uniform vec4 border_line = vec4(0.9, 0.12, 0.08, 0.85);

void fragment() {
	vec4 c;
	if (UV.y < 0.5) {
		c = (ground_striped && fract(UV.x / ground_period) < 0.5) ? ground_stripe : wash;
	} else if (UV.y < 1.5) {
		c = fract(UV.x / border_period) < 0.5 ? border_stripe : border_dark;
	} else {
		c = border_line;
	}
	COLOR = c * COLOR;
}
