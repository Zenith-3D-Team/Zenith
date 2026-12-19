// belt_records.gd in C++ (belt_native_common.h Records): shared by BeltDrawNative and BeltLatticeNative.
#include "belt_native_common.h"

#include <godot_cpp/variant/packed_byte_array.hpp>

#include <algorithm>
#include <cstring>

using namespace godot;
using namespace godot::beltn;

// belt_records.gd `small`: pages of 4 rows, 8 at the start (else 16 rows, one at the start). Only before the
// first alloc.
void Records::set_small(bool small) {
	if (pages > 0 || top > 0) {
		return;
	}
	row_w = ROW;
	rows = small ? SMALL_ROWS : PAGE_ROWS;
	start_pages = small ? START_PAGES : 1;
	per_page = row_w * rows / TEXELS;
	page_floats = per_page * FLOATS;
}

void Records::set_layout(int p_rows, int p_start_pages) {
	set_layout(ROW, p_rows, p_start_pages);
}

void Records::set_layout(int p_row_w, int p_rows, int p_start_pages) {
	if (pages > 0 || top > 0) {
		return;
	}
	row_w = std::max(TEXELS, (p_row_w / TEXELS) * TEXELS);
	rows = std::max(1, p_rows);
	start_pages = std::max(1, p_start_pages);
	per_page = row_w * rows / TEXELS;
	page_floats = per_page * FLOATS;
}

void Records::clear() {
	data.clear();
	pages = 0;
	dirty.clear();
	dirty_f.clear();
	all_dirty = false;
	top = 0;
	free.clear();
}

void Records::grow(int n) {
	int need = (n + per_page - 1) / per_page;
	if (need <= pages && (max_layers <= 0 || pages <= max_layers)) {
		return;
	}
	int p = std::max(start_pages, pages);
	while (p < need) {
		p *= 2;
	}
	if (max_layers > 0 && p > max_layers) {
		// (layer cap) taller pages: the slots held now and the n asked for, in at most max_layers layers (a texture's
		// height stays within 16384 rows)
		const int64_t slots = std::max<int64_t>(int64_t(n), int64_t(pages) * per_page);
		while (rows < 16384) {
			rows *= 2;
			per_page = row_w * rows / TEXELS;
			page_floats = per_page * FLOATS;
			p = std::max(1, std::min(start_pages, int((slots + per_page - 1) / per_page)));
			while (int64_t(p) * per_page < slots) {
				p *= 2;
			}
			if (p <= max_layers) {
				break;
			}
		}
		relayouts++;
		dirty.clear();
		std::fill(dirty_f.begin(), dirty_f.end(), 0);
	}
	pages = p;
	data.resize((size_t)pages * page_floats, 0.0f);
	all_dirty = true;
}

void Records::ensure_top(int32_t min_top) {
	if (min_top > top) {
		top = min_top;
	}
	grow(top);
}

void Records::set_max_layers(int n) {
	max_layers = std::max(0, n);
	if (max_layers > 0 && pages > max_layers) {
		grow(pages * per_page);
	}
}

void Records::mark(int page) {
	if (page < 0 || page >= pages) {
		return;
	}
	if (page >= (int)dirty_f.size()) {
		dirty_f.resize(page + 1, 0);
	}
	if (!dirty_f[page]) {
		dirty_f[page] = 1;
		dirty.push_back(page);
	}
}

void Records::mark_range(int start, int n) {
	if (per_page <= 0 || pages <= 0) {
		return;
	}
	const int p0 = std::max(0, start / per_page);
	const int p1 = std::min(pages - 1, (start + std::max(n, 1) - 1) / per_page);
	for (int p = p0; p <= p1; p++) {
		mark(p);
	}
}

int Records::alloc(int n) {
	int size = MIN_RUN;
	while (size < n) {
		size *= 2;
	}
	auto f = free.find(size);
	if (f != free.end() && !f->second.empty()) {
		int r = f->second.back();
		f->second.pop_back();
		return r;
	}
	int start = top;
	top += size;
	grow(top);
	return start;
}

void Records::release(int start, int size) {
	if (size <= 0) {
		return;
	}
	free[size].push_back(start);
}

void Records::copy(int from, int to, int n) {
	if (n <= 0 || from < 0 || to < 0) {
		return;
	}
	const size_t total = (size_t)n * FLOATS;
	if ((size_t)from * FLOATS + total > data.size() || (size_t)to * FLOATS + total > data.size()) {
		return;
	}
	for (size_t k = 0; k < total; k++) {
		data[(size_t)to * FLOATS + k] = data[(size_t)from * FLOATS + k];
	}
	mark_range(to, n);
}

void Records::hide(int r) {
	if (r < 0) {
		return;
	}
	size_t o = (size_t)r * FLOATS;
	if (o + FLOATS > data.size()) {
		return;
	}
	bool already = (data[o + 11] == HIDDEN);
	if (already) {
		for (int k = 0; k < FLOATS; k++) {
			if (k != 11 && data[o + k] != 0.0f) {
				already = false;
				break;
			}
		}
	}
	if (already) {
		return;
	}
	for (int k = 0; k < FLOATS; k++) {
		data[o + k] = 0.0f;
	}
	data[o + 11] = HIDDEN;
	mark(r / per_page);
}

Dictionary Records::take_pages() {
	Array list;
	bool all = all_dirty;
	std::vector<int> which;
	if (all) {
		for (int p = 0; p < pages; p++) {
			which.push_back(p);
		}
	} else {
		which = dirty;
	}
	Ref<Image> zero_img;
	for (int p : which) {
		if (p < 0 || p >= pages || (size_t)(p + 1) * page_floats > data.size()) {
			continue;
		}
		Array e;
		e.push_back(p);
		const bool is_dirty = (p >= 0 && p < (int)dirty_f.size() && dirty_f[p] != 0);
		if (all && p * per_page >= top && !is_dirty) {
			if (zero_img.is_null()) {
				PackedByteArray zbytes;
				zbytes.resize((int64_t)page_floats * 4);
				memset(zbytes.ptrw(), 0, (size_t)page_floats * 4);
				zero_img = Image::create_from_data(row_w, rows, false, Image::FORMAT_RGBAF, zbytes);
			}
			e.push_back(zero_img);
		} else {
			PackedByteArray bytes;
			bytes.resize((int64_t)page_floats * 4);
			memcpy(bytes.ptrw(), &data[(size_t)p * page_floats], (size_t)page_floats * 4);
			e.push_back(Image::create_from_data(row_w, rows, false, Image::FORMAT_RGBAF, bytes));
		}
		list.push_back(e);
	}
	dirty.clear();
	std::fill(dirty_f.begin(), dirty_f.end(), 0);
	all_dirty = false;
	Dictionary d;
	d["all"] = all;
	d["pages"] = list;
	return d;
}
