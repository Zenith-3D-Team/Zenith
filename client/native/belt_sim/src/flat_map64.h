#pragma once
// (v2-worker-cost) A 64-bit key -> int32 hash map in one flat array (open addressing, linear probing, backward-shift
// erase), for the Lines engine's lookups that std::unordered_map made a heap node per entry (uid -> line, piece key ->
// index). The subset of std::unordered_map's interface those use: find / end / count / emplace / operator[] /
// erase(iterator) / erase(key) / clear / size / reserve. Iterators are pointers to entries, made invalid by any insert or
// erase (unlike std::unordered_map's); never iterated in order (the engine only looks keys up), so nothing depends on
// an order.

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <utility>
#include <vector>

namespace lines_v2 {

template <typename K>
class FlatMap64 {
public:
	struct Entry {
		K first;
		int32_t second;
	};
	using iterator = Entry *;
	using const_iterator = const Entry *;

	iterator end() { return nullptr; }
	const_iterator end() const { return nullptr; }
	size_t size() const { return n_; }
	bool empty() const { return n_ == 0; }

	void clear() {
		if (n_ == 0) {
			return;
		}
		std::fill(used_.begin(), used_.end(), uint8_t(0));
		n_ = 0;
	}
	void reserve(size_t n) {
		size_t cap = 16;
		while (cap < n * 2) {
			cap <<= 1;
		}
		if (cap > slots_.size()) {
			rehash(cap);
		}
	}
	iterator find(K k) {
		if (n_ == 0) {
			return nullptr;
		}
		size_t i = home(k);
		while (used_[i]) {
			if (slots_[i].first == k) {
				return &slots_[i];
			}
			i = (i + 1) & mask_;
		}
		return nullptr;
	}
	const_iterator find(K k) const { return const_cast<FlatMap64 *>(this)->find(k); }
	size_t count(K k) const { return find(k) ? 1 : 0; }
	// inserts (k, v) unless k is there; .second true when inserted
	std::pair<iterator, bool> emplace(K k, int32_t v) {
		grow_for_one();
		size_t i = home(k);
		while (used_[i]) {
			if (slots_[i].first == k) {
				return { &slots_[i], false };
			}
			i = (i + 1) & mask_;
		}
		used_[i] = 1;
		slots_[i] = { k, v };
		n_++;
		return { &slots_[i], true };
	}
	int32_t &operator[](K k) { return emplace(k, 0).first->second; }
	void erase(iterator it) {
		if (!it) {
			return;
		}
		size_t i = size_t(it - slots_.data());
		used_[i] = 0;
		n_--;
		// backward shift: entries after it whose home is at or before the hole move back
		size_t j = i;
		for (;;) {
			j = (j + 1) & mask_;
			if (!used_[j]) {
				return;
			}
			const size_t h = home(slots_[j].first);
			// (j's entry can fill the hole at i if its home is not in the cyclic range (i, j])
			const bool in_range = i <= j ? (h > i && h <= j) : (h > i || h <= j);
			if (!in_range) {
				slots_[i] = slots_[j];
				used_[i] = 1;
				used_[j] = 0;
				i = j;
			}
		}
	}
	size_t erase(K k) {
		iterator it = find(k);
		if (!it) {
			return 0;
		}
		erase(it);
		return 1;
	}

private:
	std::vector<Entry> slots_;
	std::vector<uint8_t> used_;
	size_t mask_ = 0;
	size_t n_ = 0;

	static uint64_t mix(uint64_t x) {
		x ^= x >> 30;
		x *= 0xbf58476d1ce4e5b9ULL;
		x ^= x >> 27;
		x *= 0x94d049bb133111ebULL;
		x ^= x >> 31;
		return x;
	}
	size_t home(K k) const { return size_t(mix(uint64_t(k))) & mask_; }
	void grow_for_one() {
		if (slots_.empty() || (n_ + 1) * 2 > slots_.size()) {
			rehash(slots_.empty() ? 1024 : slots_.size() * 2);
		}
	}
	void rehash(size_t cap) {
		std::vector<Entry> old = std::move(slots_);
		std::vector<uint8_t> oused = std::move(used_);
		slots_.assign(cap, Entry{ K(0), 0 });
		used_.assign(cap, 0);
		mask_ = cap - 1;
		n_ = 0;
		for (size_t q = 0; q < old.size(); ++q) {
			if (oused[q]) {
				size_t i = home(old[q].first);
				while (used_[i]) {
					i = (i + 1) & mask_;
				}
				used_[i] = 1;
				slots_[i] = old[q];
				n_++;
			}
		}
	}
};

} // namespace lines_v2
