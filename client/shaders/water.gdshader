shader_type spatial;
// Water tiles: Factorio's water from above (water_look.gdshaderinc), the sky and the sun's glitter looking along it,
// drifting ripples in the normal. --water-look=old (`water_old`): as before the Nauvis review.
// Vertex alpha is 1 at tile corners that touch land. The colour is Factorio's own water picture
// when there is an install (`textured`; CUSTOM0 = (own layer, the other water type nearby, that
// type's share at this corner), so water and deep water blend instead of meeting in squares),
// else the tile's map colour (vertex colour).
// Opaque on purpose: transparent water would need sorting and a sea bed.

render_mode cull_back, specular_schlick_ggx;

#include "res://shaders/noise.gdshaderinc"
#include "res://shaders/pollution.gdshaderinc"
#define LAMP_ON_GROUND
#include "res://shaders/lamp_light.gdshaderinc"
#include "res://shaders/weather_surface.gdshaderinc"
#include "res://shaders/water_look.gdshaderinc"
#include "res://shaders/shore_bank.gdshaderinc"

uniform vec3 sky_tint : source_color = vec3(0.50, 0.62, 0.72);
uniform vec3 foam_color : source_color = vec3(0.86, 0.90, 0.90);
uniform float ripple = 1.0;
uniform float speed = 1.0;

uniform bool textured = false;
uniform sampler2DArray tiles : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform vec4 tile_info[96];  // terrain_textures.gd MAX_LAYERS
uniform float texture_brightness = 0.8;  // terrain_textures.gd WATER_GAIN
uniform bool water_old = false;
// How much sky each layer reflects: 1 for water, less for Gleba's swamps and Aquilo's brash ice,
// which Factorio draws murky with no sky in them.
uniform float tile_reflect[96];
uniform float tile_spark[96];  // how much each layer sparkles, 0 to 1 (terrain_textures.gd TileGfx.spark)
uniform vec4 tile_bank[96];  // the land's banks, as terrain_shore.gdshader's
// The shore lies in the water tiles along shore_line() (shore_bank.gdshaderinc), so the water can follow it. Off with the
// older shores (visuals.gd water_material) and --water-look=old: no foam or shade, as before.
uniform bool shore_in_water = false;

const vec2 SLOT = vec2(1.0 / 32.0, 1.0 / 16.0);

varying vec3 world_pos;
varying flat vec2 water_layers;
varying float other_share;
varying flat vec2 tile_origin;
varying flat vec2 land_by;  // the land beside a water tile: which neighbours (E W S N SE SW NE NW), its layer

void vertex() {
	land_by = CUSTOM1.xy;
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	water_layers = CUSTOM0.xy;
	other_share = CUSTOM0.z;
	tile_origin = UV2;
}

// Same as the terrain shader's: a layer's picture at a world position, variant per block.
vec3 layer_color(int layer, vec2 w, vec2 dx, vec2 dy) {
	vec4 info = tile_info[layer];
	vec2 size = max(info.yz, vec2(1.0));
	vec2 block = floor(w / size);
	float v = floor(hash12(block + float(layer) * 37.0) * max(info.w, 1.0));
	float per_row = floor(32.0 / size.x);
	vec2 slot = vec2(mod(v, per_row) * size.x, info.x + floor(v / per_row) * size.y);
	vec2 uv = (slot + (w - block * size)) * SLOT;
	return textureGrad(tiles, vec3(uv, float(layer)), dx * SLOT, dy * SLOT).rgb;
}

void fragment() {
	vec2 p = world_pos.xz;
	float t = TIME * speed;

	// Three layers drifting in different directions; summing their gradients (scaled by the
	// sampling frequency) gives the ripple normal.
	vec3 a = noised(p * 0.45 + vec2(t * 0.11, t * 0.07));
	vec3 b = noised(p * 1.3 + vec2(-t * 0.17, t * 0.12) + 13.1);
	vec3 c = noised(p * 3.4 + vec2(t * 0.31, -t * 0.23) + 47.9);
	vec2 grad = ripple * (a.yz * 0.45 * 0.30 + b.yz * 1.3 * 0.11 + c.yz * 3.4 * 0.035);
	// From above the ripples would only shade the colour in clouds; Factorio's water is even.
	float along = water_old ? 1.0 : water_along(normalize(CAMERA_POSITION_WORLD - world_pos).y);
	grad *= mix(0.3, 1.0, along);
	grad += weather_water_ripples(p, length(VERTEX)) * 0.55;
	vec3 n = normalize(vec3(-grad.x, 1.0, -grad.y));
	NORMAL = normalize((VIEW_MATRIX * vec4(n, 0.0)).xyz);

	float shore = COLOR.a;
	vec3 water = COLOR.rgb;
	float wobble = 0.62 + 0.2 * (a.x * 0.6 + b.x * 0.4);
	int own = int(round(water_layers.x));
	float sky_share = 1.0;
	float tile_murk = 1.0;  // the tile's own share of sky, before pollution's
	if (textured && own >= 0) {
		vec2 dx = dFdx(p);
		vec2 dy = dFdy(p);
		// Which tile this pixel is in from the tile's corner, not from p, so no line of pixels
		// along a tile edge picks the neighbouring block's variant.
		vec2 pt = tile_origin + clamp(p - tile_origin, 0.001, 0.999);
		water = layer_color(own, pt, dx, dy);
		int other = int(round(water_layers.y));
		if (other >= 0) {
			// Deep and shallow water meet along a slow, soft, wandering line.
			float wander = fbm3(p * 0.35 + 5.1) - 0.5;
			if (water_old) {
				water = mix(water, layer_color(other, pt, dx, dy), smoothstep(0.35, 0.65, other_share + 0.35 * wander));
			} else {
				// The same line from both of its sides (the wandering turned round on one of them, and gone where the
				// neighbouring tile knows nothing of the other water), as softly as Factorio's.
				float bend = 4.0 * wander * other_share * (1.0 - other_share) * (own < other ? 1.0 : -1.0);
				water = mix(water, layer_color(other, pt, dx, dy), smoothstep(0.0, 1.0, other_share + bend));
			}
		}
		water *= texture_brightness;
		sky_share = tile_reflect[own];
		tile_murk = sky_share;
		wobble = 0.85 + 0.15 * (a.x * 0.6 + b.x * 0.4);
	}
	float pixel = max(length(dFdx(p)), length(dFdy(p)));
	float foam_here = 0.0;
	if (shore_in_water && !water_old) {
		// The line is the same from tile to tile, so its slope can be read across them.
		int land = int(round(land_by.x));
		float line = land != 0 ? shore_line(land, clamp(p - tile_origin, 0.0, 1.0)) : 0.5;
		vec2 slope = vec2(dFdx(line), dFdy(line));
		vec2 wx = dFdx(p);
		vec2 wy = dFdy(p);
		int bank_layer = int(round(land_by.y));
		if (textured && land != 0 && bank_layer >= 0 && tile_bank[bank_layer].a != 0.0) {
			vec4 bank = tile_bank[bank_layer];
			float wander = shore_wander(p);
			float past = line - wander;
			float room = 0.5 - wander;
			float turn = wx.x * wy.y - wy.x * wx.y < 0.0 ? -1.0 : 1.0;
			vec2 to_water = turn * vec2(slope.x * wy.y - slope.y * wx.y, slope.y * wx.x - slope.x * wy.x);
			if (bank.a > 0.0) {
				water *= water_bank_shade(past, room, to_water.y / max(length(to_water), 1e-12));
			} else {
				water = mix(water, bank.rgb * texture_brightness, water_beach(past, room));
			}
			foam_here = water_foam(p, t, past, pixel) * (bank.a < 0.0 ? 0.7 : 0.3);
		}
	}
	// Polluted chunks' lakes turn a murky algae green (scripts/world/pollution.gd, the same level that
	// kills the trees there), reflecting less sky as the water thickens.
	float fouled = pollution_at(p).x;
	if (fouled > 0.0) {
		float lum = dot(water, vec3(0.3, 0.59, 0.11));
		vec3 algae = lum * vec3(0.8, 1.25, 0.45) + vec3(0.015, 0.04, 0.0);
		water = mix(water, algae, 0.8 * smoothstep(0.0, 0.7, fouled));
		sky_share *= 1.0 - 0.5 * fouled;
	}
	// Sparks: 4 to 5 a tile on water, up to 4.5 times its colour, 8 to 9 on swamps, about 14 times theirs (measured in
	// Factorio's pictures); half as bright on deep water, none on shallow and muddy water and on brash ice. The
	// colours are those pictures' averages, which have their sparks in them: what is between is darker by as much, so
	// that the water is as bright close by as far off, where none are drawn.
	// None on swamps: seen from close by, their many bright ones stood on them as an even grid of dots.
	float spark_share = 0.0;
	float spark_light = 1.0;
	if (!water_old) {
		float murky = 1.0 - smoothstep(0.3, 0.9, tile_murk);
		float shine = textured && own >= 0 ? tile_spark[own] : 1.0;
		spark_share = shine > 0.0 ? mix(0.42, 0.0, murky) : 0.0;
		spark_light = mix(1.0, mix(4.5, 14.0, murky), shine);
		water /= 1.0 + (spark_light - 1.0) * water_spark_cover(spark_share, pixel);
	}
	vec3 base = water * (water_old ? wobble : water_streaks(p, t, pixel));
	// Faint bright lines along the ridges of the middle layer, like wave crests, fading in and
	// out with the broad layer so they don't form an even net.
	// (Clamped: b.x can round a hair past 1, and pow() of a negative is NaN.)
	if (water_old) base += sky_share * vec3(0.06, 0.08, 0.09) * pow(clamp(1.0 - abs(2.0 * b.x - 1.0), 0.0, 1.0), 8.0) * smoothstep(0.25, 0.75, a.x);
	// Shallow water by the bank is lighter and a little greener.
	base = mix(base, water * 1.1 + vec3(0.0, 0.04, 0.02), shore * shore * (textured ? 0.0 : 0.6));

	// Schlick with a raised floor: the camera looks down steeply, so plain Schlick would give
	// almost no sky reflection anywhere on screen.
	float facing = clamp(dot(NORMAL, VIEW), 0.0, 1.0);
	float fresnel = 0.08 + 0.92 * pow(1.0 - facing, 4.0);
	vec3 col = mix(base, sky_tint, (water_old ? clamp(fresnel * 0.6, 0.0, 0.4) : water_sky(facing)) * sky_share);
	if (!water_old) {
		if (spark_share > 0.0) {
			col = mix(col, min(water * spark_light, vec3(0.9)), water_sparks(p, t, spark_share, pixel));
		}
		col = mix(col, foam_color, foam_here);
	}

	// Factorio's shores have no surf; with textures the wet shelf of the bank makes the edge,
	// and anything following the tile corners would show the grid.
	float foam = 0.0;
	if (!textured) {
		float foam_noise = vnoise(p * 2.2 + vec2(t * 0.21, -t * 0.16));
		float lap = 0.07 * sin(t * 1.4 + (p.x + p.y) * 0.8);
		foam = smoothstep(0.7, 0.95, shore - 0.45 * foam_noise + lap + 0.15);
	}

	ALBEDO = mix(col, foam_color, foam * 0.65);
	EMISSION = lamp_light_emission(ALBEDO, p, 0.0, 1.0) * 0.85;
	// Specular anti-aliasing (Tokuyoshi and Kaplanyan): where the ripples' normal changes faster than
	// a pixel shows, the highlight widens instead of the sun glinting off one pixel at hundreds of
	// times the water's brightness, which sparkled and, through the looks' sharpening, left black
	// boxes round the specks (B-roll, Aquilo and Gleba). Calm water close by keeps its sharp glint.
	vec3 ndx = dFdx(n);
	vec3 ndy = dFdy(n);
	float kernel = min(0.5 * (dot(ndx, ndx) + dot(ndy, ndy)), 0.18);
	float r = mix(0.07, 0.6, foam);
	ROUGHNESS = sqrt(sqrt(clamp(r * r * r * r + kernel, 0.0, 1.0)));
	// No sun or sky glints from above: Factorio has its sparks, and on a dark ocean the sun left a field of white blocks.
	// Nor on swamps, which show little sky (white splinters at any height).
	SPECULAR = water_old ? 0.6 : 0.6 * along * sky_share;
	METALLIC = 0.0;
}
