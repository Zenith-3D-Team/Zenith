// The belt playback file's reader: see belt_playback.h. GPL-3.0 like the rest of Zenith.

#include "belt_playback.h"

#include <algorithm>
#include <cmath>
#include <utility>

namespace beltplay {

namespace {
constexpr uint32_t MAGIC = 0x3150425Au; // "ZBP1"
constexpr uint32_t VERSION = 1;
constexpr size_t HEAD = 8;

int64_t wide(uint32_t lo, uint32_t hi) {
	return int64_t(uint64_t(lo) | (uint64_t(hi) << 32));
}
} // namespace

bool Samples::load(std::vector<uint32_t> &&words) {
	*this = Samples();
	words_ = std::move(words);
	if (!parse()) {
		*this = Samples();
		return false;
	}
	rows_.resize(lanes.size());
	later_.resize(items.size());
	return true;
}

bool Samples::parse() {
	const std::vector<uint32_t> &w = words_;
	if (w.size() < HEAD || w[0] != MAGIC || w[1] != VERSION) {
		return false;
	}
	const size_t n_lanes = w[3], n_paths = w[4], n_items = w[5], n_samples = w[6];
	size_t at = HEAD;
	auto room = [&](size_t n) { return n <= w.size() - at; };
	for (size_t i = 0; i < n_lanes; ++i) {
		if (!room(5) || !room(5 + size_t(w[at + 4]) * 2) || w[at + 4] < 2) {
			return false;
		}
		Lane l;
		l.key = wide(w[at], w[at + 1]);
		l.length = std::max(1, int32_t(w[at + 2]));
		l.hidden = w[at + 3] != 0;
		const size_t n = size_t(w[at + 4]) * 2;
		l.pts.assign(w.begin() + at + 5, w.begin() + at + 5 + n);
		at += 5 + n;
		lanes.push_back(std::move(l));
	}
	for (size_t i = 0; i < n_paths; ++i) {
		if (!room(3) || !room(3 + size_t(w[at + 2]))) {
			return false;
		}
		Path p;
		p.from = int32_t(w[at]);
		p.to = int32_t(w[at + 1]);
		p.lanes.assign(w.begin() + at + 3, w.begin() + at + 3 + w[at + 2]);
		for (int32_t l : p.lanes) {
			if (l < 0 || size_t(l) >= n_lanes) {
				return false;
			}
		}
		at += 3 + p.lanes.size();
		paths_.push_back(std::move(p));
	}
	std::sort(paths_.begin(), paths_.end(), [](const Path &a, const Path &b) {
		return std::make_pair(a.from, a.to) < std::make_pair(b.from, b.to);
	});
	if (!room(n_items * 4)) {
		return false;
	}
	for (size_t i = 0; i < n_items; ++i, at += 4) {
		items.push_back(Item{ wide(w[at], w[at + 1]), int32_t(w[at + 2]), int32_t(w[at + 3]) });
	}
	for (size_t i = 0; i < n_samples; ++i) {
		if (!room(2) || !room(2 + size_t(w[at + 1]))) {
			return false;
		}
		const size_t end = at + 2 + w[at + 1];
		ticks_.push_back(int64_t(w[at]));
		word_at_.push_back(at + 2);
		at += 2;
		while (at < end) {
			if (end - at < 2 || w[at] >= n_lanes) {
				return false;
			}
			const size_t n = int32_t(w[at + 1]) < 0 ? 3 : 2 + size_t(w[at + 1]) * 2;
			if (n > end - at) {
				return false;
			}
			for (size_t q = 2; n > 3 && q < n; q += 2) {
				if (w[at + q] >= n_items) {
					return false;
				}
			}
			at += n;
		}
	}
	word_at_.push_back(at + 2); // (apply: a sample's words end two before the next one's start)
	return at == w.size() && !ticks_.empty();
}

int64_t Samples::at_or_before(double t) const {
	if (ticks_.empty() || t < double(ticks_.front()) || t > double(ticks_.back())) {
		return -1;
	}
	auto it = std::upper_bound(ticks_.begin(), ticks_.end(), int64_t(std::floor(t)));
	return int64_t(it - ticks_.begin()) - 1;
}

void Samples::apply(size_t i) {
	const size_t end = word_at_[i + 1] - 2;
	for (size_t at = word_at_[i]; at < end;) {
		Row &row = rows_[words_[at]];
		const int32_t n = int32_t(words_[at + 1]);
		if (n < 0) {
			const int32_t shift = int32_t(words_[at + 2]);
			for (size_t q = 1; q < row.size(); q += 2) {
				row[q] += shift;
			}
			at += 3;
			continue;
		}
		row.assign(words_.begin() + at + 2, words_.begin() + at + 2 + size_t(n) * 2);
		at += 2 + size_t(n) * 2;
	}
	row_i_ = int64_t(i);
}

int32_t Samples::path_of(int32_t from, int32_t to) const {
	auto it = std::lower_bound(paths_.begin(), paths_.end(), std::make_pair(from, to),
			[](const Path &p, const std::pair<int32_t, int32_t> &k) { return std::make_pair(p.from, p.to) < k; });
	return it != paths_.end() && it->from == from && it->to == to ? int32_t(it - paths_.begin()) : -1;
}

void Samples::seek(size_t i) {
	if (moves_i_ == int64_t(i)) {
		return;
	}
	if (row_i_ > int64_t(i)) { // (back in time: a replay started again)
		for (Row &r : rows_) {
			r.clear();
		}
		row_i_ = -1;
	}
	while (row_i_ < int64_t(i)) {
		apply(size_t(row_i_ + 1));
	}
	moves.clear();
	for (size_t j = 0; j < rows_.size(); ++j) {
		for (size_t q = 0; q + 1 < rows_[j].size(); q += 2) {
			moves.push_back(Move{ rows_[j][q], int32_t(j), rows_[j][q + 1], -1, 0 });
		}
	}
	moves_i_ = int64_t(i);
	if (i + 1 >= ticks_.size()) {
		return;
	}
	apply(i + 1);
	std::fill(later_.begin(), later_.end(), Place{ -1, 0.0 });
	for (size_t j = 0; j < rows_.size(); ++j) {
		for (size_t q = 0; q + 1 < rows_[j].size(); q += 2) {
			later_[size_t(rows_[j][q])] = Place{ int32_t(j), double(rows_[j][q + 1]) };
		}
	}
	for (Move &m : moves) {
		const Place &to = later_[size_t(m.item)];
		if (to.lane < 0) {
			continue; // (gone at the later reading: it stays until then)
		}
		m.along = m.place - int32_t(to.place);
		if (to.lane == m.lane) {
			continue;
		}
		m.path = path_of(m.lane, to.lane);
		if (m.path < 0) {
			m.along = 0;
			unjoined++;
			continue;
		}
		const std::vector<int32_t> &way = paths_[size_t(m.path)].lanes;
		for (size_t q = 1; q < way.size(); ++q) {
			m.along += lanes[size_t(way[q])].length;
		}
	}
}

Place Samples::place_of(const Move &m, double u) const {
	Place p{ m.lane, double(m.place) - double(m.along) * u };
	if (m.path < 0) {
		return p;
	}
	const std::vector<int32_t> &way = paths_[size_t(m.path)].lanes;
	for (size_t q = 1; q < way.size() && p.place < 0.0; ++q) {
		p.lane = way[q];
		p.place += double(lanes[size_t(p.lane)].length);
	}
	return p;
}

} // namespace beltplay
