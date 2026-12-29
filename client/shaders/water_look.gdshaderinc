// Water as Factorio draws it, for the near water (water.gdshader) and the far (lod_common.gdshaderinc LOD_WATER): from above
// an even colour without sky or sun in it, with fine streaks and tiny sparks; looking along it, the sky and the sun's glitter.
// Needs noise.gdshaderinc.

// 0 from above (over about 40 degrees down), 1 looking along the water; `up` how steeply the eye sees it (1: straight down).
float water_along(float up) {
	return 1.0 - smoothstep(0.25, 0.65, up);
}

// The sky's share in the water's colour (`facing` the ripples' normal to the eye). Nothing from above, so the colour
// stays Factorio's own; as much as ever at a glance.
float water_sky(float facing) {
	return clamp(0.6 * pow(1.0 - facing, 4.0), 0.0, 0.4);
}

// Factorio's water is not flat: streaks a few pixels high, lying east to west, about 6 in 100 lighter and darker
// (measured), drifting. `pixel` is how many tiles one pixel shows; the streaks go before they shimmer.
float water_streaks(vec2 p, float t, float pixel) {
	if (pixel > 0.22) {
		return 1.0;
	}
	float broad = vnoise(p * vec2(1.5, 4.7) + vec2(t * 0.23, -t * 0.09)) - 0.5;
	float fine = vnoise(p * vec2(4.1, 13.0) + vec2(-t * 0.31, t * 0.21) + 31.7) - 0.5;
	return 1.0 + 0.22 * broad * (1.0 - smoothstep(0.08, 0.22, pixel)) + 0.24 * fine * (1.0 - smoothstep(0.03, 0.09, pixel));
}

// The sparks: 0, or up to 1 on one. Each quarter tile has one place that lights up for a moment in its own time, with the
// chance `share`; about 0.07 tiles wide and half as high (measured: two pixels at 32 a tile).
float water_sparks(vec2 p, float t, float share, float pixel) {
	float near = 1.0 - smoothstep(0.05, 0.12, pixel);
	if (near <= 0.0) {
		return 0.0;
	}
	vec2 cell = floor(p * 4.0);
	float clock = t * 0.9 + 7.0 * hash12(cell + 5.3);
	float turn = mod(floor(clock), 512.0);
	if (hash12(cell + turn * 3.17) > share) {
		return 0.0;
	}
	vec2 at = 0.3 + 0.4 * vec2(hash12(cell + turn * 1.31 + 17.9), hash12(cell + turn * 2.23 + 71.3));
	vec2 off = (p * 4.0 - cell - at) * 0.25 * vec2(1.0, 2.0);
	float size = max(0.05, 0.7 * pixel);
	float shape = 1.0 - smoothstep(0.35 * size, size, length(off));
	return shape * near * sin(3.14159265 * fract(clock)) * min(1.0, 0.05 / size);
}

// The share of the water that is spark, on average (the shape above summed up over a cell and a spark's life). `near`,
// `size`: as in water_sparks.
float water_spark_cover(float share, float pixel) {
	float near = 1.0 - smoothstep(0.05, 0.12, pixel);
	float size = max(0.05, 0.7 * pixel);
	return 0.01907 * share * near * size / 0.05;
}

// The water beside the land, as measured in Factorio's picture of a pond at noon (32 pixels a tile, 0-255): under a dirt
// bank facing south green is 50 at its foot, 87 after four pixels, 104 after eight (open water there 106); at one facing
// sideways 70, over seven pixels; at one facing north no darker. Over sand red is 83 near the line and 16 after eleven,
// whichever way it faces. `past`: tiles past the shore line; `room`: how far it goes before the tile beyond, which knows nothing of the land;
// `south`: 1 where the bank faces south, -1 north; `bank`: tile_bank of the land there.
// Under a steep bank the water is dark, most where it faces south, not at all where it faces north.
float water_bank_shade(float past, float room, float south) {
	float strength = south > 0.0 ? mix(0.63, 0.85, south) : mix(0.63, 0.0, -south);
	return 1.0 - strength * (1.0 - smoothstep(0.0, min(mix(0.2, 0.3, max(south, 0.0)), room), past));
}

// Over a beach its sand shows through, less and less.
float water_beach(float past, float room) {
	float k = 1.0 - clamp(past / min(0.35, room), 0.0, 1.0);
	return 0.33 * k * k;
}

// The foam: broken white dashes on the line itself, a pixel or two high, coming and going; about a tenth of the shore.
float water_foam(vec2 p, float t, float past, float pixel) {
	float dash = smoothstep(0.64, 0.78, vnoise(p * 4.5 + vec2(t * 0.23, -t * 0.17)));
	return dash * (1.0 - smoothstep(0.03, 0.07, past)) * (1.0 - smoothstep(0.06, 0.16, pixel));
}
