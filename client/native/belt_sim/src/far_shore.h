// Which of the far ground's square cells (4 x 4 tiles in a coarse chunk, 2 to 8 in the distant horizon) is land and
// which water, so that the shore stays where it is close by and nothing narrow is lost: neither a strip of land you
// can walk along nor a river, straight or slanting, wherever it lies on the cells' grid
// (tests/shore_line_test.gd _test_far goes through all of them).
//
// A cell is land where at least half of it is, as drawn close by (the land reaches half a tile over the water,
// shaders/shore_bank.gdshaderinc). Then what that loses comes back: a run of tiles across a narrow strip none of whose
// tiles lies in a cell of its kind votes for the cell with most of it, and a cell with votes from half its rows or
// columns turns. Where a narrow strip of land and a narrow river both want a cell the land has it.
// Everything is worked out from the tiles alone, so two chunks agree on the cells at their border.
// The distant horizon's coarser rings put cells together again: there the "tiles" below are the finer cells
// (lod_mesher_native.cpp sample_grid), and a strip kept once is kept again.
// GPL-3.0, like the rest of Zenith.
#pragma once

#include <algorithm>
#include <cstdint>
#include <utility>
#include <vector>

namespace godot {

class FarShore {
public:
	static constexpr uint8_t LAND = 0;
	static constexpr uint8_t WATER = 1;
	static constexpr uint8_t OTHER = 2; // not loaded, or empty space
	static constexpr uint8_t NEITHER = 255; // a cell with no land and no water
	static constexpr int SIZE = 32;
	static constexpr int MARGIN = 17; // tiles looked at past the chunk

	// `res`: a cell's side, 2, 4 or 8 tiles. `around`: the 3 x 3 chunks' tiles row by row, null where not loaded;
	// `kind_of` by tile id: 0 land, 1 water, 2 empty space.
	FarShore(int res, const int32_t *const around[9], const uint8_t *kind_of, int64_t n_kind_of) :
			res_(res), widest_(res + 3), votes_(std::max(res / 2, 1)), wide_(WIDE), margin_(MARGIN), side_(WIDE / res + 2), kinds_((size_t)WIDE * WIDE) {
		for (int z = 0; z < WIDE; ++z) {
			for (int x = 0; x < WIDE; ++x) {
				const int tx = x - MARGIN, tz = z - MARGIN;
				const int32_t *src = around[(tz < 0 ? 0 : (tz >= SIZE ? 2 : 1)) * 3 + (tx < 0 ? 0 : (tx >= SIZE ? 2 : 1))];
				const int32_t id = src != nullptr ? src[(tz & (SIZE - 1)) * SIZE + (tx & (SIZE - 1))] : -1;
				const uint8_t kind = id >= 0 && id < n_kind_of ? kind_of[id] : LAND;
				kinds_[z * WIDE + x] = id < 0 || kind > WATER ? OTHER : kind;
			}
		}
		drawn_.assign((size_t)side_ * side_, NOT_YET);
	}

	// Cells of `res` x `res` finer cells: `kinds` of `wide` x `wide` of them, the first `margin` (a multiple of `res`)
	// rows and columns before cell 0. Whatever strip the finer cells show is shown again.
	FarShore(int res, std::vector<uint8_t> &&kinds, int wide, int margin) :
			res_(res), widest_(res + 3), votes_(std::max(res / 2, 1)), wide_(wide), margin_(margin), side_(wide / res + 2), half_tile_(false), kinds_(std::move(kinds)) {
		drawn_.assign((size_t)side_ * side_, NOT_YET);
	}

	// LAND, WATER or NEITHER for the cell at (cx, cz), the chunk's own from 0; one past them too for res up to 4.
	uint8_t cell(int cx, int cz) {
		const uint8_t as_drawn = drawn(cx, cz);
		if (as_drawn == NEITHER) {
			return as_drawn;
		}
		const uint8_t other = 1 - as_drawn;
		if (!has(cx, cz, other) || !narrow_votes(cx, cz, other, true)) {
			return as_drawn;
		}
		if (other == WATER && narrow_votes(cx, cz, LAND, false)) {
			return as_drawn;
		}
		return other;
	}

private:
	static constexpr int WIDE = SIZE + 2 * MARGIN;
	static constexpr int LONG = 4; // rows a strip must go on for: a rock or a puddle alone is none
	static constexpr uint8_t NOT_YET = 254;

	int res_;
	int widest_; // tiles across a strip that may need help: a wider one always fills half a cell
	int votes_;
	int wide_; // `kinds_`'s side
	int margin_; // its rows and columns before cell 0
	int side_;
	bool half_tile_ = true; // the land is drawn half a tile over the water (tiles, not cells)
	std::vector<uint8_t> kinds_;
	std::vector<uint8_t> drawn_;

	uint8_t kind(int x, int z) const {
		x += margin_;
		z += margin_;
		return x < 0 || z < 0 || x >= wide_ || z >= wide_ ? OTHER : kinds_[(size_t)z * wide_ + x];
	}

	// Along a row (`turned`: down a column): `a` the place in it, `b` which one.
	uint8_t at(int a, int b, bool turned) const { return turned ? kind(b, a) : kind(a, b); }

	int cell_of(int tile) const { return (tile >= 0 ? tile : tile - res_ + 1) / res_; }

	bool has(int cx, int cz, uint8_t what) const {
		for (int z = cz * res_; z < cz * res_ + res_; ++z) {
			for (int x = cx * res_; x < cx * res_ + res_; ++x) {
				if (kind(x, z) == what) {
					return true;
				}
			}
		}
		return false;
	}

	// How much of a water tile is drawn as land, in eighths (the masks of shore_bank.gdshaderinc's shore_line).
	int land_eighths(int x, int z) const {
		const int across = (kind(x + 1, z) == LAND) + (kind(x - 1, z) == LAND);
		const int down = (kind(x, z + 1) == LAND) + (kind(x, z - 1) == LAND);
		if (across + down == 0) {
			return (kind(x + 1, z + 1) == LAND) + (kind(x - 1, z + 1) == LAND) + (kind(x + 1, z - 1) == LAND) + (kind(x - 1, z - 1) == LAND);
		}
		if (across + down == 1) {
			return 4;
		}
		return (across == 0 || down == 0) ? 5 : 7;
	}

	uint8_t drawn(int cx, int cz) {
		const int from = cell_of(-margin_);
		const int ix = cx - from, iz = cz - from;
		if (ix < 0 || iz < 0 || ix >= side_ || iz >= side_) {
			return NEITHER;
		}
		uint8_t &kept = drawn_[(size_t)iz * side_ + ix];
		if (kept != NOT_YET) {
			return kept;
		}
		int land = 0, water = 0, share = 0;
		for (int z = cz * res_; z < cz * res_ + res_; ++z) {
			for (int x = cx * res_; x < cx * res_ + res_; ++x) {
				const uint8_t k = kind(x, z);
				if (k == LAND) {
					++land;
					share += 8;
				} else if (k == WATER) {
					++water;
					share += half_tile_ ? land_eighths(x, z) : 0;
				}
			}
		}
		if (land + water == 0) {
			kept = NEITHER;
		} else if (land == 0) {
			kept = WATER; // (never land without a tile of it)
		} else {
			kept = share * 2 >= 8 * (land + water) ? LAND : WATER;
		}
		return kept;
	}

	// The run of `what` through `a` in line `b`, if the other kind bounds it at both ends within `widest_`.
	bool run(int a, int b, uint8_t what, bool turned, int &from, int &to) const {
		from = to = a;
		while (to - from < widest_ && at(from - 1, b, turned) == what) {
			--from;
		}
		while (to - from < widest_ && at(to + 1, b, turned) == what) {
			++to;
		}
		return to - from < widest_ && at(from - 1, b, turned) == 1 - what && at(to + 1, b, turned) == 1 - what;
	}

	// Whether the strip that run is part of stays narrow over LONG lines.
	bool goes_on(int from, int to, int b, uint8_t what, bool turned) const {
		int lines = 1;
		for (int way = 1; way >= -1; way -= 2) {
			int lo = from, hi = to;
			for (int line = b + way; lines < LONG; line += way) {
				int a = lo - 1;
				while (a <= hi + 1 && at(a, line, turned) != what) {
					++a;
				}
				if (a > hi + 1 || !run(a, line, what, turned, lo, hi)) {
					break;
				}
				++lines;
			}
		}
		return lines >= LONG;
	}

	// Whether narrow strips of `what` cross enough of the cell's rows or of its columns. `lost`: only those with no
	// tile in a cell drawn as theirs, and with more of them in this cell than in the others (the first at a tie).
	bool narrow_votes(int cx, int cz, uint8_t what, bool lost) {
		for (int turned = 0; turned < 2; ++turned) {
			const int along = turned ? cz : cx, line = turned ? cx : cz;
			int votes = 0;
			for (int b = line * res_; b < line * res_ + res_; ++b) {
				for (int a = along * res_; a < along * res_ + res_; ++a) {
					if (at(a, b, turned) != what) {
						continue;
					}
					int from, to;
					if (!run(a, b, what, turned, from, to)) {
						while (a + 1 < along * res_ + res_ && at(a + 1, b, turned) == what) {
							++a;
						}
						continue;
					}
					if ((!lost || is_lost(from, to, line, along, what, turned)) && goes_on(from, to, b, what, turned)) {
						++votes;
						break;
					}
					a = to;
				}
			}
			if (votes >= votes_) {
				return true;
			}
		}
		return false;
	}

	bool is_lost(int from, int to, int line, int along, uint8_t what, bool turned) {
		int most = 0, most_in = along;
		for (int c = cell_of(from); c <= cell_of(to); ++c) {
			if ((turned ? drawn(line, c) : drawn(c, line)) == what) {
				return false;
			}
			const int tiles = std::min(to, c * res_ + res_ - 1) - std::max(from, c * res_) + 1;
			if (tiles > most) {
				most = tiles;
				most_in = c;
			}
		}
		return most_in == along;
	}
};

} // namespace godot
