#pragma once
// Items keep their speed round curves (--belt-curve-speed, belt_lane_inset.gd curve_profile: the GDScript twin,
// the same steps). A pack's narrower lanes (belt_lane_offset) draw a curve's inner lane longer than the game's
// (136 vs 106 steps at 0.16) and its outer lane shorter (266 vs 295), while the simulation keeps the game's
// lengths and timing: drawn as a plain arc, items ran ~29% faster on inner curves, ~10% slower on outer ones,
// and the speed jumped at each curve's ends. Drawing only:
// - the lane's radius blends from the pack's at the curve's ends towards the one its real length asks for
//   (Factorio's lane) in the middle, by `blend` (0..1), along sin^2(pi u): no kink at the ends;
// - what length is left over is eased along the curve: the drawn distance from the entry is
//   L fr + (D - L) E(fr), E a plateau with smoothstep ramps (EASE_Q of the curve each end), so an item is drawn
//   where the game has it at both ends and at the straight belts' speed there.
// A curve whose radius already matches its length (Factorio's own lanes) keeps the plain arc, exactly.

#include <algorithm>
#include <cmath>

namespace beltcurve {

constexpr int N = 64;  // drawn-length table: lengths at u = i / N
constexpr double EASE_Q = 0.2;  // the speed's ramps, a share of the curve at each end
constexpr double SAME = 2.0;  // (1/256 tile) radius already right: the plain arc
constexpr double PI_D = 3.14159265358979323846;

struct Profile {
	bool on = false;
	double r0 = 0.0;  // the drawn (pack's) radius at the ends
	double dr = 0.0;  // the radius's change at the middle
	double sweep = 0.0;  // radians turned (signed)
	double len = 0.0;  // the lane's real length (the simulation's)
	double drawn = 0.0;  // the drawn path's length
	double tab[N + 1] = {};
	double sp[N + 1] = {};  // |dP/du| at u = i / N (the inverse is a cubic Hermite: the speed has no steps)
};

inline double bump(double u) {
	double s = std::sin(PI_D * u);
	return s * s;
}

// |dP/du| at u: P = r(u) (cos, sin)(a0 + sweep u).
inline double _speed(const Profile &p, double u) {
	double r = p.r0 + p.dr * bump(u);
	double rd = p.dr * PI_D * std::sin(2.0 * PI_D * u);
	return std::sqrt(rd * rd + r * r * p.sweep * p.sweep);
}

// The profile of a curve whose drawn arc has radius `r0` and turns `sweep`, for a lane `len` long; off where
// blend <= 0 or the radius already fits.
inline Profile build(double r0, double sweep, double len, double blend) {
	Profile p;
	double a = std::fabs(sweep);
	if (blend <= 0.0 || a < 1e-6 || r0 <= 0.0 || len <= 0.0) {
		return p;
	}
	double rt = len / a;
	if (std::fabs(rt - r0) < SAME) {
		return p;
	}
	p.on = true;
	p.r0 = r0;
	p.dr = std::min(blend, 1.0) * (rt - r0);
	p.sweep = sweep;
	p.len = len;
	p.tab[0] = 0.0;
	double h = 1.0 / N;
	for (int i = 0; i <= N; i++) {
		p.sp[i] = _speed(p, i * h);
	}
	for (int i = 0; i < N; i++) {
		double u0 = i * h;
		// (Simpson's rule on each piece.)
		p.tab[i + 1] = p.tab[i] + h / 6.0 * (p.sp[i] + 4.0 * _speed(p, u0 + 0.5 * h) + p.sp[i + 1]);
	}
	p.drawn = p.tab[N];
	return p;
}

// The eased share of the leftover length at `fr`: 0 at 0, 1 at 1, flat slope at both ends.
inline double ease(double fr) {
	const double q = EASE_Q;
	double s;
	if (fr <= 0.0) {
		return 0.0;
	}
	if (fr >= 1.0) {
		return 1.0;
	}
	if (fr < q) {
		double t = fr / q;
		s = q * (t * t * t - 0.5 * t * t * t * t);
	} else if (fr <= 1.0 - q) {
		s = 0.5 * q + (fr - q);
	} else {
		double t = (1.0 - fr) / q;
		s = (1.0 - q) - q * (t * t * t - 0.5 * t * t * t * t);
	}
	return s / (1.0 - q);
}

// Where along the curve (u, 0..1 of its sweep) and how far from its centre (r) line share `fr` is drawn.
inline void at(const Profile &p, double fr, double &u, double &r) {
	fr = std::min(std::max(fr, 0.0), 1.0);
	double s = p.len * fr + (p.drawn - p.len) * ease(fr);
	const double *b = p.tab;
	int i = (int)(std::upper_bound(b, b + N + 1, s) - b) - 1;
	i = std::min(std::max(i, 0), N - 1);
	double w = b[i + 1] - b[i];
	double t = w > 0.0 ? std::min(std::max((s - b[i]) / w, 0.0), 1.0) : 0.0;
	// (u over the piece by cubic Hermite: u's slope du/ds = 1 / |dP/du| at both knots.)
	double t2 = t * t;
	double t3 = t2 * t;
	double du = (-2.0 * t3 + 3.0 * t2) / N;
	if (w > 0.0 && p.sp[i] > 0.0 && p.sp[i + 1] > 0.0) {
		du += (t3 - 2.0 * t2 + t) * w / p.sp[i] + (t3 - t2) * w / p.sp[i + 1];
	}
	u = std::min(std::max((double)i / N + du, 0.0), 1.0);
	r = p.r0 + p.dr * bump(u);
}

}  // namespace beltcurve
