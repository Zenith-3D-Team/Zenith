// SPDX-License-Identifier: GPL-3.0-or-later
// Factorio's colour tables for look_luts.gd (LightCullNative's look_lut_*). A table is the bytes of a 256 x 16 RGB8
// picture: 16 slices of blue side by side, red across, green down; no bytes at all is the identity.
//
// Factorio sends its finished picture through the table of the moment, and a lamp takes the table away again where it
// shines. Zenith's lamps are real lights, added to the scene before any table, so the night is split in two:
//   look_lut_ratio  how much darker a table is than the planet's noon table, one number a channel: with it the scene's
//                   sun and ambient are dimmed (look_luts.gd gain_at()), and a lamp's light brings the day back by adding;
//   look_lut_build  the rest: what the dimmed scene still lacks to be Factorio's picture exactly.
// The rest has to tell ground in the dimmed light from ground under a lamp by its brightness alone. Two numbers decide
// how well that goes, how far the light is dimmed and from where on a colour counts as lit, and both are found by
// trying them on the table itself (try_split): none is set by hand, and a mod's table gets its own.
// Here too: pack_lamp_ground, the lamps' side of it, how much of the day each brings back (lamp_lights.gd).
//
// A look with a film of its own between the light and the screen (a grade pass and AgX, the Zenith look with
// --zenith-nights=factorio) is handed over as `film` (look_luts.gd film_of()): then "the noon picture" is that look's,
// what the light becomes on the screen is the film's sum, and the lookup works out backwards what light a colour was.
#include "light_cull_native.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <memory>
#include <mutex>
#include <vector>

using namespace godot;

namespace {

constexpr int TABLE_N = 16;
constexpr int64_t TABLE_BYTES = TABLE_N * TABLE_N * TABLE_N * 3;
// The colours the ratio is fitted on: the table's own nodes from 1/15 to 10/15, every mix of them. Brighter ones are
// highlights, black says nothing.
constexpr int FIT_FROM = 1;
constexpr int FIT_TO = 10;
// What a split is tried on: every other node of the table whose channels lie within a third of each other (ground,
// buildings and snow do; a neon colour may come out a little off), under no lamp's light, all of it, and between.
constexpr int TRY_STEP = 2;
constexpr int TRY_SPREAD = 5;
constexpr int TRY_LIGHTS = 8;
// A colour counts as lit from `from` times the brightest the dimmed light can show, in full LIT_WIDTH further on.
constexpr int LIT_TRIES = 8;
constexpr double LIT_FIRST = 0.3;
constexpr double LIT_STEP = 0.1;
constexpr double LIT_WIDTH = 0.5;
// More light must never show darker: a dark ring round every lamp. A step of 255 can't be seen.
constexpr double DIP_ALLOWED = 1.0 / 255.0;

struct Rgb {
	double r = 0.0;
	double g = 0.0;
	double b = 0.0;
};

inline double clamp01(double p_v) {
	return std::min(std::max(p_v, 0.0), 1.0);
}

inline double to_linear(double p_c) {
	return p_c <= 0.04045 ? p_c / 12.92 : std::pow((p_c + 0.055) / 1.055, 2.4);
}

inline double to_srgb(double p_c) {
	return p_c <= 0.0031308 ? p_c * 12.92 : 1.055 * std::pow(p_c, 1.0 / 2.4) - 0.055;
}

inline const uint8_t *table_data(const PackedByteArray &p_table) {
	return p_table.size() == TABLE_BYTES ? p_table.ptr() : nullptr;
}

inline const uint8_t *node(const uint8_t *p_table, int p_r, int p_g, int p_b) {
	return p_table + (int64_t(p_g) * TABLE_N * TABLE_N + p_b * TABLE_N + p_r) * 3;
}

Rgb sample(const uint8_t *p_table, const Rgb &p_c) {
	if (p_table == nullptr) {
		return p_c;
	}
	const double at[3] = { clamp01(p_c.r) * (TABLE_N - 1), clamp01(p_c.g) * (TABLE_N - 1), clamp01(p_c.b) * (TABLE_N - 1) };
	int lo[3];
	double f[3];
	for (int i = 0; i < 3; i++) {
		lo[i] = std::min(int(at[i]), TABLE_N - 2);
		f[i] = at[i] - lo[i];
	}
	double out[3] = { 0.0, 0.0, 0.0 };
	for (int k = 0; k < 8; k++) {
		const int dr = k & 1;
		const int dg = (k >> 1) & 1;
		const int db = (k >> 2) & 1;
		const double w = (dr ? f[0] : 1.0 - f[0]) * (dg ? f[1] : 1.0 - f[1]) * (db ? f[2] : 1.0 - f[2]);
		const uint8_t *px = node(p_table, lo[0] + dr, lo[1] + dg, lo[2] + db);
		for (int i = 0; i < 3; i++) {
			out[i] += w * px[i] / 255.0;
		}
	}
	return { out[0], out[1], out[2] };
}

// Godot's saturation (the environment's adjustments): away from the plain mean of the three, in sRGB.
inline Rgb saturated(const Rgb &p_c, double p_by) {
	const double mean = (p_c.r + p_c.g + p_c.b) / 3.0;
	return { clamp01(mean + (p_c.r - mean) * p_by), clamp01(mean + (p_c.g - mean) * p_by), clamp01(mean + (p_c.b - mean) * p_by) };
}

inline Rgb mixed(const Rgb &p_a, const Rgb &p_b, double p_t) {
	return { p_a.r + (p_b.r - p_a.r) * p_t, p_a.g + (p_b.g - p_a.g) * p_t, p_a.b + (p_b.b - p_a.b) * p_t };
}

// The player's contrast, as Godot applies it: away from the middle grey, before the saturation.
inline Rgb contrasted(const Rgb &p_c, double p_by) {
	return { 0.5 + (p_c.r - 0.5) * p_by, 0.5 + (p_c.g - 0.5) * p_by, 0.5 + (p_c.b - 0.5) * p_by };
}

inline double brightness(const Rgb &p_c) {
	return 0.2126 * p_c.r + 0.7152 * p_c.g + 0.0722 * p_c.b;
}

// What is left of the light when a mid grey keeps `p_ratio` of its value on the screen.
inline double dimmed(double p_ratio) {
	return std::min(std::max(to_linear(std::max(p_ratio, 0.0) * 0.5) / to_linear(0.5), 0.001), 1.0);
}

// How much a colour counts as lit, when its brightest channel is `p_top` times what the dimmed light can show.
inline double lit_share(double p_top, double p_from) {
	const double w = clamp01((p_top - p_from) / LIT_WIDTH);
	return w * w * (3.0 - 2.0 * w);
}

inline double luma(const Rgb &p_c) {
	return brightness(p_c);
}

inline double smooth(double p_from, double p_to, double p_x) {
	const double t = clamp01((p_x - p_from) / (p_to - p_from));
	return t * t * (3.0 - 2.0 * t);
}

// What a look makes of a light on its way to the screen, a colour at a time. Off: the plain picture.
struct Film {
	bool on = false;
	double exposure = 1.0;
	// The Cinematic add-on's grade (its shaders/cinematic_grade.gdshader): the film curve round mid grey, the
	// saturation, the split tone. Its local contrast, vignette and grain change no flat colour.
	double contrast = 1.0;
	double saturation = 1.0;
	double vibrance = 0.0;
	double split = 0.0;
	Rgb shadow;
	Rgb highlight;
	// Godot's AgX (tonemap.glsl tonemap_agx, allenwp_curve; environment_storage.cpp environment_get_tonemap_parameters).
	double toe_power = 1.25;
	double toe = 0.0;
	double slope = 1.0;
	double shoulder = 1.0;
	double white = 1.0; // what a white picture sends at this look's noon: the most the ground's light can be

	explicit Film(const PackedFloat64Array &p_film) {
		if (p_film.size() < 14) {
			return;
		}
		const double *f = p_film.ptr();
		on = true;
		exposure = f[0];
		contrast = f[1];
		saturation = f[2];
		vibrance = f[3];
		split = f[4];
		shadow = { f[5], f[6], f[7] };
		highlight = { f[8], f[9], f[10] };
		toe_power = f[11];
		const double clip = std::max(f[12], 2.0);
		white = std::max(f[13], 0.01);
		const double at = std::pow(CROSSOVER, toe_power);
		toe = (1.0 / CROSSOVER - 1.0) * at;
		slope = toe_power * std::pow(CROSSOVER, toe_power - 1.0) * toe / ((at + toe) * (at + toe));
		shoulder = (clip - CROSSOVER) * (clip - CROSSOVER) / (1.0 - CROSSOVER) * slope;
	}

	double curve(double p_x) const {
		if (p_x < CROSSOVER) {
			const double t = std::pow(std::max(p_x, 0.0), toe_power);
			return t / (t + toe);
		}
		const double s = p_x - CROSSOVER;
		const double sloped = slope * s;
		return std::min(sloped * (1.0 + s / shoulder) / (1.0 + sloped / (1.0 - CROSSOVER)) + CROSSOVER, 1.0);
	}

	// A light (linear) as the screen shows it (sRGB, 0 to 1), before the player's sliders and any table.
	Rgb shown(const Rgb &p_light) const {
		if (!on) {
			return { to_srgb(clamp01(p_light.r)), to_srgb(clamp01(p_light.g)), to_srgb(clamp01(p_light.b)) };
		}
		Rgb c = { std::max(p_light.r, 0.0), std::max(p_light.g, 0.0), std::max(p_light.b, 0.0) };
		const double before = std::max(luma(c), 1e-5);
		const double l = 0.18 * std::pow(before / 0.18, contrast);
		c = { c.r * l / before, c.g * l / before, c.b * l / before };
		const double most = std::max(c.r, std::max(c.g, c.b));
		const double least = std::min(c.r, std::min(c.g, c.b));
		const double more = saturation + vibrance * (1.0 - (most - least) / std::max(most, 1e-4));
		c = { l + (c.r - l) * more, l + (c.g - l) * more, l + (c.b - l) * more };
		const Rgb lean = tone(l);
		const Rgb in = times(INSET, { std::max(c.r * lean.r, 0.0) * exposure, std::max(c.g * lean.g, 0.0) * exposure,
				std::max(c.b * lean.b, 0.0) * exposure });
		const Rgb out = times(OUTSET, { curve(in.r), curve(in.g), curve(in.b) });
		return { to_srgb(clamp01(out.r)), to_srgb(clamp01(out.g)), to_srgb(clamp01(out.b)) };
	}

	// The light that shows as `p_shown`: shown() backwards, exact but for what the screen cuts off at 0 or 1.
	Rgb light(const Rgb &p_shown) const {
		const Rgb want = { to_linear(clamp01(p_shown.r)), to_linear(clamp01(p_shown.g)), to_linear(clamp01(p_shown.b)) };
		if (!on) {
			return want;
		}
		const Rgb out = times(out_of, want);
		const Rgb in = times(out_of_inset, { uncurve(out.r), uncurve(out.g), uncurve(out.b) });
		const Rgb toned = { std::max(in.r, 0.0) / exposure, std::max(in.g, 0.0) / exposure, std::max(in.b, 0.0) / exposure };
		// The split tone goes by the brightness before it, which it changes a little: found in a few rounds.
		Rgb c = toned;
		double l = std::max(luma(c), 1e-7);
		for (int i = 0; i < 6; i++) {
			const Rgb lean = tone(l);
			c = { toned.r / lean.r, toned.g / lean.g, toned.b / lean.b };
			l = std::max(luma(c), 1e-7);
		}
		// The saturation goes by the colour before it: a quadratic equation.
		const double most = std::max(c.r, std::max(c.g, c.b));
		const double least = std::min(c.r, std::min(c.g, c.b));
		const double full = saturation + vibrance;
		const double over = std::max(most - l, 0.0);
		const double half = over - full * l;
		const double root = half * half + 4.0 * l * (full * over - vibrance * (most - least));
		const double more = std::max(std::min((std::sqrt(std::max(root, 0.0)) - half) / (2.0 * l), full), std::max(saturation, 0.01));
		const double before = 0.18 * std::pow(l / 0.18, 1.0 / contrast) / l;
		return { std::max(l + (c.r - l) / more, 0.0) * before, std::max(l + (c.g - l) / more, 0.0) * before,
			std::max(l + (c.b - l) / more, 0.0) * before };
	}

private:
	static constexpr double CROSSOVER = 0.18;

	struct Matrix {
		double m[3][3];
	};
	// AgX's two matrices (tonemap.glsl), written by rows, and what undoes them.
	static constexpr Matrix INSET = { { { 0.544814746488245, 0.373787398372697, 0.0813978551390581 },
			{ 0.140416948464053, 0.754137554567394, 0.105445496968552 }, { 0.0888104196149096, 0.178871756420858, 0.732317823964232 } } };
	static constexpr Matrix OUTSET = { { { 1.96488741169489, -0.855988495690215, -0.108898916004672 },
			{ -0.299313364904742, 1.32639796461980, -0.0270845997150571 }, { -0.164352742528393, -0.238183969428088, 1.40253671195648 } } };
	Matrix out_of_inset = undone(INSET);
	Matrix out_of = undone(OUTSET);

	static Rgb times(const Matrix &p_m, const Rgb &p_c) {
		const double(&m)[3][3] = p_m.m;
		return { m[0][0] * p_c.r + m[0][1] * p_c.g + m[0][2] * p_c.b, m[1][0] * p_c.r + m[1][1] * p_c.g + m[1][2] * p_c.b,
			m[2][0] * p_c.r + m[2][1] * p_c.g + m[2][2] * p_c.b };
	}

	static Matrix undone(const Matrix &p_m) {
		const double(&m)[3][3] = p_m.m;
		Matrix out = {};
		for (int i = 0; i < 3; i++) {
			for (int j = 0; j < 3; j++) {
				const int a = (j + 1) % 3, b = (j + 2) % 3, c = (i + 1) % 3, d = (i + 2) % 3;
				out.m[i][j] = m[a][c] * m[b][d] - m[a][d] * m[b][c];
			}
		}
		const double det = m[0][0] * out.m[0][0] + m[0][1] * out.m[1][0] + m[0][2] * out.m[2][0];
		for (double(&row)[3] : out.m) {
			for (double &v : row) {
				v /= det;
			}
		}
		return out;
	}

	// The split tone at a brightness, a factor a channel.
	Rgb tone(double p_l) const {
		const Rgb t = mixed(shadow, highlight, smooth(0.2, 0.8, p_l / (p_l + 0.18)));
		const double even = std::max(luma(t), 1e-4);
		const double lean = split * 0.35;
		return { 1.0 + (t.r / even - 1.0) * lean, 1.0 + (t.g / even - 1.0) * lean, 1.0 + (t.b / even - 1.0) * lean };
	}

	double uncurve(double p_y) const {
		const double y = clamp01(p_y);
		if (y < CROSSOVER) {
			return std::pow(y * toe / (1.0 - y), 1.0 / toe_power);
		}
		const double d = y - CROSSOVER;
		const double a = slope / shoulder;
		const double b = slope - d * slope / (1.0 - CROSSOVER);
		return (std::sqrt(b * b + 4.0 * a * d) - b) / (2.0 * a) + CROSSOVER;
	}
};

// Every texel's light, for a film: as dear as the rest of a lookup and the same at every hour, so the last is kept.
struct FilmBack {
	PackedFloat64Array film;
	double saturation = -1.0;
	int size = 0;
	std::vector<float> light;
};

struct Tables {
	const uint8_t *day = nullptr;
	const uint8_t *a = nullptr;
	const uint8_t *b = nullptr;
	double t = 0.0;

	Rgb now(const Rgb &p_c) const {
		return a == b ? sample(a, p_c) : mixed(sample(a, p_c), sample(b, p_c), t);
	}
};

struct Split {
	double from = LIT_FIRST;
	double error = 0.0; // unlit and lit ground against Factorio's, each the root of the mean square, added up
	double dip = 0.0;
};

// The best place for `from` with the light dimmed by `p_gain`: the highest without a dark ring (so that the most of
// the unlit ground, snow too, is the table's exactly), or the one with the faintest.
Split try_split(const Tables &p_tables, const Film &p_film, const double p_gain[3]) {
	double unlit[LIT_TRIES] = {};
	double lit[LIT_TRIES] = {};
	double dip[LIT_TRIES] = {};
	int colours = 0;
	for (int b = TRY_STEP; b < TABLE_N - 1; b += TRY_STEP) {
		for (int g = TRY_STEP; g < TABLE_N - 1; g += TRY_STEP) {
			for (int r = TRY_STEP; r < TABLE_N - 1; r += TRY_STEP) {
				if (std::max(r, std::max(g, b)) - std::min(r, std::min(g, b)) > TRY_SPREAD) {
					continue;
				}
				colours++;
				const Rgb c = { r / double(TABLE_N - 1), g / double(TABLE_N - 1), b / double(TABLE_N - 1) };
				const Rgb full = { to_linear(c.r) * p_film.white, to_linear(c.g) * p_film.white, to_linear(c.b) * p_film.white };
				const Rgb picture = p_film.on ? p_film.shown(full) : c;
				const double night = brightness(p_tables.now(picture));
				const double noon = brightness(sample(p_tables.day, picture));
				double top[LIT_TRIES] = {};
				for (int step = 0; step <= TRY_LIGHTS; step++) {
					const double light = step / double(TRY_LIGHTS);
					const Rgb seen = { full.r * (p_gain[0] + light * (1.0 - p_gain[0])), full.g * (p_gain[1] + light * (1.0 - p_gain[1])),
						full.b * (p_gain[2] + light * (1.0 - p_gain[2])) };
					const Rgb as_noon = { seen.r / p_gain[0], seen.g / p_gain[1], seen.b / p_gain[2] };
					const double most = std::max(as_noon.r, std::max(as_noon.g, as_noon.b)) / p_film.white;
					const double by_table = brightness(p_tables.now(p_film.shown({ std::min(as_noon.r, p_film.white), std::min(as_noon.g, p_film.white), std::min(as_noon.b, p_film.white) })));
					const double by_day = brightness(sample(p_tables.day, p_film.shown(seen)));
					for (int i = 0; i < LIT_TRIES; i++) {
						const double w = lit_share(most, LIT_FIRST + LIT_STEP * i);
						const double shown = by_table + (by_day - by_table) * w;
						dip[i] = std::max(dip[i], top[i] - shown);
						top[i] = std::max(top[i], shown);
						if (step == 0) {
							const double off = (shown - night) / (night + 0.02);
							unlit[i] += off * off;
						} else if (step == TRY_LIGHTS) {
							const double off = (shown - noon) / (noon + 0.02);
							lit[i] += off * off;
						}
					}
				}
			}
		}
	}
	int best = 0;
	for (int i = 1; i < LIT_TRIES; i++) {
		if (dip[i] <= DIP_ALLOWED || dip[i] < dip[best]) {
			best = i;
		}
	}
	Split out;
	out.from = LIT_FIRST + LIT_STEP * best;
	out.error = std::sqrt(unlit[best] / colours) + std::sqrt(lit[best] / colours);
	out.dip = dip[best];
	return out;
}

inline uint8_t to_byte(double p_v) {
	return uint8_t(std::lround(clamp01(p_v) * 255.0));
}

} // namespace

// How much of the noon table's colour is left in `p_table`, a channel at a time, in sRGB: least squares over the nodes
// above, then as much more as makes the two halves of the split agree best (up to 1.4 times; none on Nauvis, a quarter
// on Gleba, whose night takes far more from dark ground than from bright). Of a mix of two tables it is the same mix.
// A film deepens what is dark by itself, so its light is dimmed less: up to 2.6 times the ratio.
Vector3 LightCullNative::look_lut_ratio(const PackedByteArray &p_day, const PackedByteArray &p_table, const PackedFloat64Array &p_film) const {
	const Film film(p_film);
	Tables tables;
	tables.day = table_data(p_day);
	tables.a = table_data(p_table);
	tables.b = tables.a;
	double both[3] = { 0.0, 0.0, 0.0 };
	double own[3] = { 0.0, 0.0, 0.0 };
	for (int b = FIT_FROM; b <= FIT_TO; b++) {
		for (int g = FIT_FROM; g <= FIT_TO; g++) {
			for (int r = FIT_FROM; r <= FIT_TO; r++) {
				const Rgb c = { r / double(TABLE_N - 1), g / double(TABLE_N - 1), b / double(TABLE_N - 1) };
				const Rgb d = sample(tables.day, c);
				const Rgb n = sample(tables.a, c);
				both[0] += d.r * n.r;
				both[1] += d.g * n.g;
				both[2] += d.b * n.b;
				own[0] += d.r * d.r;
				own[1] += d.g * d.g;
				own[2] += d.b * d.b;
			}
		}
	}
	double best_cost = -1.0;
	Vector3 best;
	for (int i = 0; i <= (film.on ? 16 : 8); i++) {
		double ratio[3];
		double gain[3];
		for (int k = 0; k < 3; k++) {
			ratio[k] = std::min(both[k] / std::max(own[k], 1e-9) * (1.0 + (film.on ? 0.1 : 0.05) * i), 1.0);
			gain[k] = dimmed(ratio[k]);
		}
		const Split split = try_split(tables, film, gain);
		const double cost = split.error + 20.0 * std::max(0.0, split.dip - DIP_ALLOWED);
		if (best_cost < 0.0 || cost < best_cost - 1e-9) {
			best_cost = cost;
			best = Vector3(real_t(ratio[0]), real_t(ratio[1]), real_t(ratio[2]));
		}
	}
	return best;
}

// The light a ratio of look_lut_ratio's leaves, linear, a channel at a time.
Vector3 LightCullNative::look_lut_gain(const Vector3 &p_ratio) const {
	return Vector3(real_t(dimmed(p_ratio.x)), real_t(dimmed(p_ratio.y)), real_t(dimmed(p_ratio.z)));
}

// The colour correction for a scene whose light was dimmed by `p_gain` (look_lut_gain's): p_size^3 RGB8, red fastest,
// then green, then blue. A colour the dimmed light can make is brought back to what it is at noon, and goes through the
// table of the moment (`p_a` to `p_b` by `p_t`) as Factorio's picture does; one too bright for that light has a lamp, a
// fire or its own glow on it, and gets the noon table alone; in between the two are mixed.
// `p_saturation` and `p_contrast` are the player's own sliders. Godot applies the saturation before this, so it is
// taken off here and put back where it belongs, on the noon picture; a contrast before this would crush a night to
// black for good, so the environment's stays at 1 and the player's is applied here (look_luts.gd).
// Texel i stands for the colour (i + 0.5) / size, as Godot samples a texture; beyond the outermost ones' middles the
// texture is flat, so the last stands for 1 and the very first corner for black, which would come out grey.
PackedByteArray LightCullNative::look_lut_build(const PackedByteArray &p_day, const PackedByteArray &p_a, const PackedByteArray &p_b,
		double p_t, const Vector3 &p_gain, double p_saturation, double p_contrast, int p_size, const PackedFloat64Array &p_film) const {
	const Film film(p_film);
	PackedByteArray out;
	const int n = std::min(std::max(p_size, 2), 128);
	out.resize(int64_t(n) * n * n * 3);
	uint8_t *w = out.ptrw();
	Tables tables;
	tables.day = table_data(p_day);
	tables.a = table_data(p_a);
	tables.b = table_data(p_b);
	tables.t = clamp01(p_t);
	const double gain[3] = { std::max(double(p_gain.x), 1e-4), std::max(double(p_gain.y), 1e-4), std::max(double(p_gain.z), 1e-4) };
	const double sat = p_saturation >= 0.25 ? p_saturation : 1.0;
	const double from = try_split(tables, film, gain).from;
	double texel[128];
	for (int i = 0; i < n; i++) {
		texel[i] = i == n - 1 ? 1.0 : (i + 0.5) / n;
	}
	std::shared_ptr<const FilmBack> back;
	if (film.on) {
		static std::mutex lock;
		static std::shared_ptr<const FilmBack> kept;
		std::lock_guard<std::mutex> hold(lock);
		if (kept == nullptr || kept->film != p_film || kept->saturation != sat || kept->size != n) {
			std::shared_ptr<FilmBack> made = std::make_shared<FilmBack>();
			made->film = p_film;
			made->saturation = sat;
			made->size = n;
			made->light.resize(size_t(n) * n * n * 3);
			float *l = made->light.data();
			for (int b = 0; b < n; b++) {
				for (int g = 0; g < n; g++) {
					for (int r = 0; r < n; r++) {
						const Rgb c = film.light(r + g + b == 0 ? Rgb() : saturated({ texel[r], texel[g], texel[b] }, 1.0 / sat));
						*l++ = float(c.r);
						*l++ = float(c.g);
						*l++ = float(c.b);
					}
				}
			}
			kept = made;
		}
		back = kept;
	}
	const float *light = back != nullptr ? back->light.data() : nullptr;
	for (int b = 0; b < n; b++) {
		for (int g = 0; g < n; g++) {
			for (int r = 0; r < n; r++) {
				const Rgb shown = r + g + b == 0 ? Rgb() : Rgb{ texel[r], texel[g], texel[b] };
				const Rgb plain = saturated(shown, 1.0 / sat);
				Rgb seen;
				if (light != nullptr) {
					seen = { light[0], light[1], light[2] };
					light += 3;
				} else {
					seen = { to_linear(plain.r), to_linear(plain.g), to_linear(plain.b) };
				}
				const Rgb noon = { seen.r / gain[0], seen.g / gain[1], seen.b / gain[2] };
				const double lit = lit_share(std::max(noon.r, std::max(noon.g, noon.b)) / film.white, from);
				// (Unsaturated and saturated again is `shown` itself but for what was cut off at 0 or 1.)
				Rgb c = sample(tables.day, p_contrast == 1.0 ? shown : saturated(contrasted(plain, p_contrast), sat));
				if (lit < 1.0) {
					const Rgb was = film.shown(noon);
					c = mixed(tables.now(saturated(contrasted(was, p_contrast), sat)), c, lit);
				}
				*w++ = to_byte(c.r);
				*w++ = to_byte(c.g);
				*w++ = to_byte(c.b);
			}
		}
	}
	return out;
}

// The light of every lit lamp (cull_lamps()' order), for a MultiMesh of round pictures drawn into a map of the ground
// (lamp_ground_splat.gdshader): 12 floats each, its place and size, then its share of the day: a coloured lamp's a
// channel at a time (its intensity times its colour), a white one's alone in the fourth. The map adds them up as
// Factorio does.
// Fires and glows (`p_extra_*`, energies as the far map takes them) come along, as wide at half their light as there
// and as bright in their middle: `p_left` is what is left of noon's light `p_noon` on flat ground, so the share can be
// worked out that lamp_light.gdshaderinc makes the same light of again.
PackedFloat32Array LightCullNative::pack_lamp_ground(const PackedVector2Array &p_pos, const PackedColorArray &p_colors,
		const PackedByteArray &p_flags, double p_intensity, double p_dim_intensity, double p_radius,
		const PackedVector2Array &p_extra_pos, const PackedColorArray &p_extra_col, const PackedFloat32Array &p_extra_energy,
		const PackedFloat32Array &p_extra_rng, const Vector3 &p_left, double p_noon, const Vector2 &p_origin, double p_step,
		int p_map_size) const {
	PackedFloat32Array out;
	const double step = std::max(p_step, 1e-4);
	const int64_t lamps = std::min(p_pos.size(), std::min(p_colors.size(), p_flags.size()));
	const int64_t extras = std::min(std::min(p_extra_pos.size(), p_extra_col.size()), std::min(p_extra_energy.size(), p_extra_rng.size()));
	out.resize((order_.size() + extras) * 12);
	float *w = out.ptrw();
	int64_t kept = 0;
	auto put = [&](const Vector2 &p_at, double p_r, double p_g, double p_b, double p_white, double p_reach) {
		const double x = (p_at.x - p_origin.x) / step;
		const double y = (p_at.y - p_origin.y) / step;
		const double radius = p_reach / step;
		if (radius <= 0.0 || x + radius < 0.0 || x - radius > p_map_size || y + radius < 0.0 || y - radius > p_map_size) {
			return;
		}
		const float row[12] = { float(radius), 0.0f, 0.0f, float(x), 0.0f, float(radius), 0.0f, float(y), float(p_r), float(p_g), float(p_b), float(p_white) };
		std::copy(row, row + 12, w + kept * 12);
		kept++;
	};
	for (int64_t i = 0; i < order_.size(); i++) {
		const int32_t at = order_[i];
		if (at < 0 || at >= lamps) {
			continue;
		}
		const double e = (p_flags[at] & 1) != 0 ? p_dim_intensity : p_intensity;
		if ((p_flags[at] & 2) != 0) {
			const Color c = p_colors[at];
			put(p_pos[at], c.r * e, c.g * e, c.b * e, 0.0, p_radius);
		} else {
			put(p_pos[at], 0.0, 0.0, 0.0, e, p_radius);
		}
	}
	const double left[3] = { clamp01(p_left.x), clamp01(p_left.y), clamp01(p_left.z) };
	const double noon = std::max(p_noon, 1e-4);
	for (int64_t i = 0; i < extras; i++) {
		const Color c = p_extra_col[i].srgb_to_linear();
		const double lin[3] = { c.r * p_extra_energy[i], c.g * p_extra_energy[i], c.b * p_extra_energy[i] };
		double share[3];
		for (int k = 0; k < 3; k++) {
			const double was = std::pow(left[k], 1.0 / 2.2);
			share[k] = was >= 0.999 ? 0.0 : clamp01((std::pow(left[k] + lin[k] / noon, 1.0 / 2.2) - was) / (1.0 - was));
		}
		// The far map's light is half as strong at 0.69 of its range, light-medium.png's at 0.54 of its radius.
		put(p_extra_pos[i], share[0], share[1], share[2], 0.0, p_extra_rng[i] * 0.69 / 0.54);
	}
	out.resize(kept * 12);
	return out;
}
