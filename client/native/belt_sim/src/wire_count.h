#pragma once
// Lengths inside a message's lists ([.., n, items x n]): checked before anything is multiplied by them or stepped over.

#include <cstdint>

namespace wirecount {

// Whether `count` items of `width` numbers each are there from index `at` on in a list of `size` numbers. As a division:
// a made-up count's product may not fit 64 bits (nothing left of it, or a step back to records already read).
inline bool fits(int64_t count, int64_t at, int64_t size, int64_t width) {
	return count >= 0 && at <= size && count <= (size - at) / width;
}

} // namespace wirecount
