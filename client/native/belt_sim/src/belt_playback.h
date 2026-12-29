#pragma once
// Belt playback (--belt-v2-playback=<file>, an Experimental side-by-side test, group belt-playback): the items' places
// drawn between two recorded readings instead of from Belt v2's prediction. This is the file and the readings either
// side of the drawn tick (tools/belt_playback_make.py describes the format); BeltLinesDrawNative puts them on its lanes
// and into its buffers (belt_lines_draw_playback.cpp). Owned by the drawing's frame: one thread at a time, no lock.
// GPL-3.0 like the rest of Zenith.

#include <cstddef>
#include <cstdint>
#include <vector>

namespace beltplay {

struct Lane {
	int64_t key = 0; // belt unit x 8 + line index, as the bridge's lanes
	int32_t length = 256;
	bool hidden = false; // under the ground: never drawn
	std::vector<int32_t> pts; // x, y in 1/256 tile, from the lane's front
};

struct Item {
	int64_t uid = 0;
	int32_t kind = 0, stack = 1;
};

// An item from one reading to the next: `along` 1/256 tile over `path`, or standing where it was read (path < 0).
struct Move {
	int32_t item = 0;
	int32_t lane = 0, place = 0; // at the earlier reading
	int32_t path = -1; // index in paths, -1: stays on its lane
	int32_t along = 0;
};

struct Place {
	int32_t lane = 0;
	double place = 0.0;
};

class Samples {
public:
	std::vector<Lane> lanes;
	std::vector<Item> items;
	std::vector<Move> moves; // between the readings seek() found
	int64_t unjoined = 0; // items read on two lanes with no way between them known: standing until the later reading

	// False (and empty) when the words are not a whole file of this version.
	bool load(std::vector<uint32_t> &&words);
	size_t count() const { return ticks_.size(); }
	int64_t tick(size_t i) const { return ticks_[i]; }
	// The last reading at or before `t`, -1 when `t` is before the first or past the last.
	int64_t at_or_before(double t) const;
	// Readings i and i + 1 (the last: i alone) made into `moves`.
	void seek(size_t i);
	// Where a move is, u of the way (0..1) to the later reading.
	Place place_of(const Move &m, double u) const;

private:
	struct Path {
		int32_t from = 0, to = 0;
		std::vector<int32_t> lanes;
	};
	using Row = std::vector<int32_t>; // item, place, ...
	std::vector<uint32_t> words_;
	std::vector<Path> paths_; // sorted by (from, to)
	std::vector<int64_t> ticks_;
	std::vector<size_t> word_at_; // each sample's first lane word
	std::vector<Row> rows_; // by lane, at reading row_i_
	int64_t row_i_ = -1;
	int64_t moves_i_ = -1;
	std::vector<Place> later_; // by item, at the reading after

	bool parse();
	void apply(size_t i);
	int32_t path_of(int32_t from, int32_t to) const;
};

} // namespace beltplay
