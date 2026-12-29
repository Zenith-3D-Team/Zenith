// SPDX-License-Identifier: GPL-3.0-or-later
#include "disk_cache_native.h"

#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/json.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <algorithm>
#include <cstring>
#include <vector>

using namespace godot;

namespace {

constexpr uint32_t GCPF_MAGIC = 0x46504347u; // "GCPF" little-endian
constexpr uint32_t GCPF_BLOCK_SIZE = 4096u;
constexpr uint32_t GCPF_MODE_ZSTD = (uint32_t)FileAccess::COMPRESSION_ZSTD;

constexpr int DC_REGION = 16;
constexpr int ZCHK_VERSION = 7;
constexpr int ZCHK_HEADER_BYTES = 26;
constexpr int ZCHK_CHUNK_HEADER_BYTES = 35;
constexpr int ZCHK_TILES_COUNT = 1024;
constexpr int ZCHK_ENT_STRIDE = 5;
constexpr int64_t ZCHK_MAX_REGION_UNC = 32 * 1024 * 1024;

constexpr int ZLOD_VERSION = 3; // (lod_cache.gd VERSION)
constexpr int ZLOD_HEADER_BYTES = 32;
constexpr int ZLOD_CHUNK_HEADER_BYTES = 21;
constexpr int ZLOD_CHUNK_SIDE = 32;
constexpr int64_t ZLOD_MAX_REGION_UNC = 4 * 1024 * 1024;

inline int floor_div_i(int a, int b) {
	int q = a / b;
	return (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q;
}

inline Vector2i region_of_i(int cx, int cy) {
	return Vector2i(floor_div_i(cx, DC_REGION), floor_div_i(cy, DC_REGION));
}

inline bool valid_lod_res(int res) {
	return res == 2 || res == 4 || res == 8 || res == 16 || res == 32;
}

template <typename T>
inline T read_le(const uint8_t *p) {
	T v;
	std::memcpy(&v, p, sizeof(T));
	return v;
}

template <typename T>
inline void write_le(uint8_t *p, T v) {
	std::memcpy(p, &v, sizeof(T));
}

bool validate_gcpf_layout(const PackedByteArray &p_raw, int64_t p_min_unc, int64_t p_max_unc,
		uint32_t &out_block_size, uint32_t &out_unc_len, uint64_t &out_n_blocks, int64_t &out_data_off) {
	const int64_t rlen = p_raw.size();
	if (rlen < 20) {
		return false;
	}
	const uint8_t *rp = p_raw.ptr();
	if (read_le<uint32_t>(rp) != GCPF_MAGIC || read_le<uint32_t>(rp + rlen - 4) != GCPF_MAGIC) {
		return false;
	}
	const uint32_t mode = read_le<uint32_t>(rp + 4);
	const uint32_t blk = read_le<uint32_t>(rp + 8);
	const uint32_t unc_len = read_le<uint32_t>(rp + 12);
	if (mode != GCPF_MODE_ZSTD || blk == 0 || (int64_t)blk > p_max_unc) {
		return false;
	}
	if ((int64_t)unc_len < p_min_unc || (int64_t)unc_len > p_max_unc) {
		return false;
	}
	const uint64_t n_blocks = unc_len == 0 ? 1ULL : (((uint64_t)unc_len + (uint64_t)blk - 1ULL) / (uint64_t)blk);
	if (n_blocks > (uint64_t)(rlen - 20) / 4ULL) {
		return false;
	}
	const int64_t data_off = 16 + (int64_t)n_blocks * 4;
	const int64_t payload_avail = rlen - 4 - data_off;
	if (payload_avail < 0) {
		return false;
	}
	uint64_t total_comp = 0;
	for (uint64_t i = 0; i < n_blocks; i++) {
		const uint32_t csz = read_le<uint32_t>(rp + 16 + (int64_t)i * 4);
		if (csz == 0 || total_comp + (uint64_t)csz > (uint64_t)payload_avail) {
			return false;
		}
		total_comp += (uint64_t)csz;
	}
	if ((int64_t)total_comp != payload_avail) {
		return false;
	}
	out_block_size = blk;
	out_unc_len = unc_len;
	out_n_blocks = n_blocks;
	out_data_off = data_off;
	return true;
}

PackedByteArray decompress_gcpf_impl(const PackedByteArray &p_raw, int64_t p_limit_bytes,
		int64_t p_min_unc, int64_t p_max_unc) {
	uint32_t blk = 0;
	uint32_t unc_len = 0;
	uint64_t n_blocks = 0;
	int64_t data_off = 0;
	if (!validate_gcpf_layout(p_raw, p_min_unc, p_max_unc, blk, unc_len, n_blocks, data_off)) {
		return PackedByteArray();
	}
	if (unc_len == 0) {
		return PackedByteArray();
	}
	const int64_t target_len = (p_limit_bytes > 0 && p_limit_bytes < (int64_t)unc_len) ? p_limit_bytes : (int64_t)unc_len;
	PackedByteArray out;
	out.resize(target_len);
	uint8_t *out_p = out.ptrw();
	const uint8_t *rp = p_raw.ptr();

	int64_t comp_off = data_off;
	int64_t out_off = 0;
	for (uint64_t i = 0; i < n_blocks && out_off < target_len; i++) {
		const uint32_t csz = read_le<uint32_t>(rp + 16 + (int64_t)i * 4);
		const uint64_t rem = (uint64_t)unc_len - (uint64_t)i * (uint64_t)blk;
		const uint32_t expected_unc = (rem > (uint64_t)blk) ? blk : (uint32_t)rem;

		PackedByteArray comp_blk;
		comp_blk.resize((int64_t)csz);
		std::memcpy(comp_blk.ptrw(), rp + comp_off, csz);
		comp_off += (int64_t)csz;

		const PackedByteArray dec_blk = comp_blk.decompress((int64_t)expected_unc, FileAccess::COMPRESSION_ZSTD);
		if (dec_blk.size() != (int64_t)expected_unc) {
			return PackedByteArray();
		}
		const int64_t copy_n = std::min<int64_t>((int64_t)expected_unc, target_len - out_off);
		std::memcpy(out_p + out_off, dec_blk.ptr(), (size_t)copy_n);
		out_off += copy_n;
	}
	return out;
}

bool read_zlod_header_impl(const PackedByteArray &bytes, int expected_rx, int expected_ry,
		int64_t expected_hash, int64_t &out_rrev, uint16_t &out_count) {
	if (bytes.size() < ZLOD_HEADER_BYTES) {
		return false;
	}
	const uint8_t *p = bytes.ptr();
	if (std::memcmp(p, "ZLOD", 4) != 0) {
		return false;
	}
	const uint16_t ver = read_le<uint16_t>(p + 4);
	const int32_t rx_in = read_le<int32_t>(p + 6);
	const int32_t ry_in = read_le<int32_t>(p + 10);
	const int64_t phash = read_le<int64_t>(p + 14);
	const int64_t rrev = read_le<int64_t>(p + 22);
	const uint16_t count = read_le<uint16_t>(p + 30);
	if (ver != ZLOD_VERSION || rx_in != expected_rx || ry_in != expected_ry) {
		return false;
	}
	if (phash != expected_hash || count > DC_REGION * DC_REGION) {
		return false;
	}
	out_rrev = rrev;
	out_count = count;
	return true;
}

} // namespace

PackedByteArray DiskCacheNative::compress_gcpf(const PackedByteArray &p_payload) const {
	const int64_t unc_len = p_payload.size();
	if (unc_len < 0 || unc_len > 0x7FFFFFFFLL) {
		return PackedByteArray();
	}
	if (unc_len == 0) {
		const PackedByteArray comp = p_payload.compress(FileAccess::COMPRESSION_ZSTD);
		if (comp.is_empty()) {
			return PackedByteArray();
		}
		PackedByteArray out;
		out.resize(16 + 4 + comp.size() + 4);
		uint8_t *op = out.ptrw();
		write_le<uint32_t>(op + 0, GCPF_MAGIC);
		write_le<uint32_t>(op + 4, GCPF_MODE_ZSTD);
		write_le<uint32_t>(op + 8, GCPF_BLOCK_SIZE);
		write_le<uint32_t>(op + 12, 0u);
		write_le<uint32_t>(op + 16, (uint32_t)comp.size());
		std::memcpy(op + 20, comp.ptr(), (size_t)comp.size());
		write_le<uint32_t>(op + 20 + comp.size(), GCPF_MAGIC);
		return out;
	}

	const uint32_t n_blocks = (uint32_t)(((uint64_t)unc_len + GCPF_BLOCK_SIZE - 1ULL) / GCPF_BLOCK_SIZE);
	std::vector<PackedByteArray> blocks;
	blocks.reserve(n_blocks);
	int64_t total_comp = 0;
	const uint8_t *sp = p_payload.ptr();

	for (uint32_t i = 0; i < n_blocks; i++) {
		const int64_t off = (int64_t)i * (int64_t)GCPF_BLOCK_SIZE;
		const int64_t blk_sz = std::min<int64_t>((int64_t)GCPF_BLOCK_SIZE, unc_len - off);
		PackedByteArray slice;
		slice.resize(blk_sz);
		std::memcpy(slice.ptrw(), sp + off, (size_t)blk_sz);
		const PackedByteArray comp = slice.compress(FileAccess::COMPRESSION_ZSTD);
		if (comp.is_empty()) {
			return PackedByteArray();
		}
		total_comp += comp.size();
		blocks.push_back(comp);
	}

	const int64_t table_bytes = (int64_t)n_blocks * 4;
	PackedByteArray out;
	out.resize(16 + table_bytes + total_comp + 4);
	uint8_t *op = out.ptrw();
	write_le<uint32_t>(op + 0, GCPF_MAGIC);
	write_le<uint32_t>(op + 4, GCPF_MODE_ZSTD);
	write_le<uint32_t>(op + 8, GCPF_BLOCK_SIZE);
	write_le<uint32_t>(op + 12, (uint32_t)unc_len);

	int64_t data_pos = 16 + table_bytes;
	for (uint32_t i = 0; i < n_blocks; i++) {
		const PackedByteArray &b = blocks[i];
		const int64_t bsz = b.size();
		write_le<uint32_t>(op + 16 + (int64_t)i * 4, (uint32_t)bsz);
		std::memcpy(op + data_pos, b.ptr(), (size_t)bsz);
		data_pos += bsz;
	}
	write_le<uint32_t>(op + data_pos, GCPF_MAGIC);
	return out;
}

PackedByteArray DiskCacheNative::decompress_gcpf(const PackedByteArray &p_raw,
		int64_t p_min_unc, int64_t p_max_unc) const {
	return decompress_gcpf_impl(p_raw, 0, p_min_unc, p_max_unc);
}

PackedByteArray DiskCacheNative::decompress_gcpf_prefix(const PackedByteArray &p_raw, int64_t p_need_bytes,
		int64_t p_min_unc, int64_t p_max_unc) const {
	if (p_need_bytes <= 0) {
		return PackedByteArray();
	}
	return decompress_gcpf_impl(p_raw, p_need_bytes, p_min_unc, p_max_unc);
}

PackedByteArray DiskCacheNative::compress_zstd(const PackedByteArray &p_payload) const {
	return p_payload.compress(FileAccess::COMPRESSION_ZSTD);
}

PackedByteArray DiskCacheNative::decompress_zstd(const PackedByteArray &p_compressed, int64_t p_uncompressed_size) const {
	if (p_compressed.is_empty() || p_uncompressed_size <= 0) {
		return PackedByteArray();
	}
	const PackedByteArray out = p_compressed.decompress(p_uncompressed_size, FileAccess::COMPRESSION_ZSTD);
	if (out.size() != p_uncompressed_size) {
		return PackedByteArray();
	}
	return out;
}

PackedByteArray DiskCacheNative::encode_zchk(int p_rx, int p_ry, int64_t p_proto_hash,
		const Array &p_entries, bool p_compressed) const {
	struct EncEntry {
		int32_t cx, cy;
		uint32_t rv, n, saved;
		PackedInt32Array tiles;
		uint8_t width;
		PackedInt32Array e32;
		PackedInt64Array e64;
		uint32_t ent_ints;
		PackedInt32Array xi;
		PackedByteArray xt_bytes;
	};

	const Vector2i target_r(p_rx, p_ry);
	std::vector<EncEntry> valid;
	valid.reserve((size_t)std::min<int64_t>(p_entries.size(), DC_REGION * DC_REGION));
	int64_t total_size = ZCHK_HEADER_BYTES;

	const int64_t raw_n = p_entries.size();
	for (int64_t i = 0; i < raw_n; i++) {
		if (p_entries[i].get_type() != Variant::DICTIONARY) {
			continue;
		}
		const Dictionary d = p_entries[i];
		const int32_t cx = (int32_t)(int64_t)d.get("cx", 0);
		const int32_t cy = (int32_t)(int64_t)d.get("cy", 0);
		const Variant tiles_v = d.get("tiles", Variant());
		if (tiles_v.get_type() != Variant::PACKED_INT32_ARRAY) {
			continue;
		}
		const PackedInt32Array tiles = tiles_v;
		if (tiles.size() != ZCHK_TILES_COUNT || region_of_i(cx, cy) != target_r) {
			continue;
		}

		EncEntry ent;
		ent.cx = cx;
		ent.cy = cy;
		ent.rv = (uint32_t)(int64_t)d.get("rv", 0);
		ent.n = (uint32_t)(int64_t)d.get("n", 0);
		ent.saved = (uint32_t)(int64_t)d.get("saved", 0);
		ent.tiles = tiles;

		const Variant e_v = d.get("e", Variant());
		if (e_v.get_type() == Variant::PACKED_INT64_ARRAY) {
			ent.width = 8;
			ent.e64 = e_v;
			ent.ent_ints = (uint32_t)ent.e64.size();
		} else if (e_v.get_type() == Variant::PACKED_INT32_ARRAY) {
			ent.width = 4;
			ent.e32 = e_v;
			ent.ent_ints = (uint32_t)ent.e32.size();
		} else {
			ent.width = 4;
			ent.ent_ints = 0;
		}

		const Variant xi_v = d.get("xi", Variant());
		if (xi_v.get_type() == Variant::PACKED_INT32_ARRAY) {
			ent.xi = xi_v;
		}

		String xt_str = d.get("xt", String());
		if (xt_str.is_empty()) {
			const Variant xe_v = d.get("xe", Variant());
			if (xe_v.get_type() == Variant::ARRAY) {
				const Array xe_arr = xe_v;
				if (!xe_arr.is_empty()) {
					xt_str = JSON::stringify(xe_arr, String(), true, false);
				}
			}
		}
		if (!xt_str.is_empty()) {
			ent.xt_bytes = xt_str.to_utf8_buffer();
		}

		total_size += ZCHK_CHUNK_HEADER_BYTES
				+ (int64_t)ZCHK_TILES_COUNT * 4
				+ (int64_t)ent.ent_ints * (int64_t)ent.width
				+ (int64_t)ent.xi.size() * 4
				+ (int64_t)ent.xt_bytes.size();
		valid.push_back(std::move(ent));
		if (valid.size() > DC_REGION * DC_REGION) {
			return PackedByteArray();
		}
	}

	if (valid.empty() || valid.size() > DC_REGION * DC_REGION || total_size > ZCHK_MAX_REGION_UNC) {
		return PackedByteArray();
	}

	PackedByteArray buf;
	buf.resize(total_size);
	uint8_t *p = buf.ptrw();

	std::memcpy(p, "ZCHK", 4);
	write_le<uint16_t>(p + 4, (uint16_t)ZCHK_VERSION);
	write_le<int32_t>(p + 6, (int32_t)p_rx);
	write_le<int32_t>(p + 10, (int32_t)p_ry);
	write_le<int64_t>(p + 14, p_proto_hash);
	write_le<uint16_t>(p + 22, (uint16_t)valid.size());
	write_le<uint16_t>(p + 24, 0u);

	int64_t pos = ZCHK_HEADER_BYTES;
	for (const EncEntry &ent : valid) {
		write_le<int32_t>(p + pos + 0, ent.cx);
		write_le<int32_t>(p + pos + 4, ent.cy);
		write_le<uint32_t>(p + pos + 8, ent.rv);
		write_le<uint32_t>(p + pos + 12, ent.n);
		write_le<uint32_t>(p + pos + 16, ent.saved);
		write_le<uint16_t>(p + pos + 20, (uint16_t)ZCHK_TILES_COUNT);
		p[pos + 22] = ent.width;
		write_le<uint32_t>(p + pos + 23, ent.ent_ints);
		write_le<uint32_t>(p + pos + 27, (uint32_t)ent.xi.size());
		write_le<uint32_t>(p + pos + 31, (uint32_t)ent.xt_bytes.size());
		pos += ZCHK_CHUNK_HEADER_BYTES;

		const int64_t tbytes = (int64_t)ZCHK_TILES_COUNT * 4;
		std::memcpy(p + pos, ent.tiles.ptr(), (size_t)tbytes);
		pos += tbytes;

		if (ent.ent_ints > 0) {
			const int64_t ebytes = (int64_t)ent.ent_ints * (int64_t)ent.width;
			if (ent.width == 8) {
				std::memcpy(p + pos, ent.e64.ptr(), (size_t)ebytes);
			} else {
				std::memcpy(p + pos, ent.e32.ptr(), (size_t)ebytes);
			}
			pos += ebytes;
		}
		if (!ent.xi.is_empty()) {
			const int64_t xbytes = (int64_t)ent.xi.size() * 4;
			std::memcpy(p + pos, ent.xi.ptr(), (size_t)xbytes);
			pos += xbytes;
		}
		if (!ent.xt_bytes.is_empty()) {
			const int64_t sbytes = ent.xt_bytes.size();
			std::memcpy(p + pos, ent.xt_bytes.ptr(), (size_t)sbytes);
			pos += sbytes;
		}
	}

	if (p_compressed) {
		return compress_gcpf(buf);
	}
	return buf;
}

Dictionary DiskCacheNative::decode_zchk(const PackedByteArray &p_bytes, int p_expected_rx, int p_expected_ry,
		int64_t p_expected_hash, bool p_compressed) const {
	const PackedByteArray bytes = p_compressed
			? decompress_gcpf(p_bytes, ZCHK_HEADER_BYTES, ZCHK_MAX_REGION_UNC)
			: p_bytes;
	const int64_t len = bytes.size();
	if (len < ZCHK_HEADER_BYTES) {
		return Dictionary();
	}
	const uint8_t *p = bytes.ptr();
	if (std::memcmp(p, "ZCHK", 4) != 0) {
		return Dictionary();
	}
	const uint16_t ver = read_le<uint16_t>(p + 4);
	const int32_t rx = read_le<int32_t>(p + 6);
	const int32_t ry = read_le<int32_t>(p + 10);
	const int64_t phash = read_le<int64_t>(p + 14);
	const uint16_t count = read_le<uint16_t>(p + 22);
	if (ver != ZCHK_VERSION || rx != p_expected_rx || ry != p_expected_ry ||
			phash != p_expected_hash || count > DC_REGION * DC_REGION) {
		return Dictionary();
	}

	const Vector2i expected_r(p_expected_rx, p_expected_ry);
	int64_t pos = ZCHK_HEADER_BYTES;
	Dictionary out;

	for (uint16_t i = 0; i < count; i++) {
		if (pos + ZCHK_CHUNK_HEADER_BYTES > len) {
			return Dictionary();
		}
		const int32_t cx = read_le<int32_t>(p + pos + 0);
		const int32_t cy = read_le<int32_t>(p + pos + 4);
		const uint32_t rv = read_le<uint32_t>(p + pos + 8);
		const uint32_t n = read_le<uint32_t>(p + pos + 12);
		const uint32_t saved = read_le<uint32_t>(p + pos + 16);
		const uint16_t tiles_count = read_le<uint16_t>(p + pos + 20);
		const uint8_t width = p[pos + 22];
		const uint32_t ent_ints_count = read_le<uint32_t>(p + pos + 23);
		const uint32_t xi_count = read_le<uint32_t>(p + pos + 27);
		const uint32_t xt_len = read_le<uint32_t>(p + pos + 31);
		pos += ZCHK_CHUNK_HEADER_BYTES;

		if (tiles_count != ZCHK_TILES_COUNT || (width != 4 && width != 8) || region_of_i(cx, cy) != expected_r) {
			return Dictionary();
		}
		if (ent_ints_count % ZCHK_ENT_STRIDE != 0) {
			return Dictionary();
		}
		const uint64_t tiles_bytes = (uint64_t)tiles_count * 4ULL;
		const uint64_t ent_bytes = (uint64_t)ent_ints_count * (uint64_t)width;
		const uint64_t xi_bytes = (uint64_t)xi_count * 4ULL;
		const uint64_t need = tiles_bytes + ent_bytes + xi_bytes + (uint64_t)xt_len;
		if (need > (uint64_t)(len - pos)) {
			return Dictionary();
		}

		PackedInt32Array tiles;
		tiles.resize(tiles_count);
		std::memcpy(tiles.ptrw(), p + pos, (size_t)tiles_bytes);
		pos += (int64_t)tiles_bytes;

		Variant e_var;
		if (ent_bytes == 0) {
			e_var = PackedInt32Array();
		} else if (width == 4) {
			PackedInt32Array e32;
			e32.resize((int64_t)ent_ints_count);
			std::memcpy(e32.ptrw(), p + pos, (size_t)ent_bytes);
			e_var = e32;
			pos += (int64_t)ent_bytes;
		} else {
			PackedInt64Array e64;
			e64.resize((int64_t)ent_ints_count);
			std::memcpy(e64.ptrw(), p + pos, (size_t)ent_bytes);
			e_var = e64;
			pos += (int64_t)ent_bytes;
		}

		PackedInt32Array xi;
		if (xi_bytes > 0) {
			xi.resize((int64_t)xi_count);
			std::memcpy(xi.ptrw(), p + pos, (size_t)xi_bytes);
			pos += (int64_t)xi_bytes;
		}

		String xt;
		Array xe;
		if (xt_len > 0) {
			xt = String::utf8((const char *)(p + pos), (int)xt_len);
			pos += (int64_t)xt_len;
			const Variant parsed = JSON::parse_string(xt);
			if (parsed.get_type() != Variant::ARRAY) {
				return Dictionary();
			}
			xe = parsed;
			if (xe.size() != xi.size()) {
				return Dictionary();
			}
		} else if (!xi.is_empty()) {
			return Dictionary();
		}

		Dictionary cd;
		cd["cx"] = (int64_t)cx;
		cd["cy"] = (int64_t)cy;
		cd["rv"] = (int64_t)rv;
		cd["n"] = (int64_t)n;
		cd["saved"] = (int64_t)saved;
		cd["tiles"] = tiles;
		cd["e"] = e_var;
		cd["xi"] = xi;
		cd["xe"] = xe;
		cd["xt"] = xt;
		out[Vector2i(cx, cy)] = cd;
	}
	return out;
}

Array DiskCacheNative::read_zlod_header(const PackedByteArray &p_bytes, int p_expected_rx, int p_expected_ry,
		int64_t p_expected_hash, bool p_compressed) const {
	const PackedByteArray bytes = p_compressed
			? decompress_gcpf_prefix(p_bytes, ZLOD_HEADER_BYTES, ZLOD_HEADER_BYTES, ZLOD_MAX_REGION_UNC)
			: p_bytes;
	int64_t rrev = 0;
	uint16_t count = 0;
	if (!read_zlod_header_impl(bytes, p_expected_rx, p_expected_ry, p_expected_hash, rrev, count)) {
		return Array();
	}
	Array out;
	out.resize(2);
	out[0] = rrev;
	out[1] = (int64_t)count;
	return out;
}

PackedByteArray DiskCacheNative::encode_zlod(int p_rx, int p_ry, int64_t p_proto_hash, int64_t p_rrev,
		const Array &p_chunks, bool p_compressed) const {
	struct EncLodChunk {
		int32_t cx, cy;
		uint8_t res;
		int64_t rev;
		std::vector<int32_t> tl;
		std::vector<int32_t> el;
	};

	const Vector2i target_r(p_rx, p_ry);
	const StringName sn_cx("cx");
	const StringName sn_cy("cy");
	const StringName sn_res("res");
	const StringName sn_rev("rev");
	const StringName sn_tiles("tiles");
	const StringName sn_protos("protos");
	const StringName sn_flags("flags");

	std::vector<EncLodChunk> valid;
	valid.reserve((size_t)std::min<int64_t>(p_chunks.size(), DC_REGION * DC_REGION));
	int64_t total_bytes = ZLOD_HEADER_BYTES;

	const int64_t raw_n = p_chunks.size();
	for (int64_t i = 0; i < raw_n; i++) {
		const Variant &cv = p_chunks[i];
		int32_t cx = 0, cy = 0;
		int res = 0;
		int64_t rev = 0;
		PackedInt32Array tiles;
		PackedInt32Array protos;
		PackedByteArray flags;

		if (cv.get_type() == Variant::OBJECT) {
			Object *obj = cv;
			if (obj == nullptr) {
				continue;
			}
			cx = (int32_t)(int64_t)obj->get(sn_cx);
			cy = (int32_t)(int64_t)obj->get(sn_cy);
			res = (int)(int64_t)obj->get(sn_res);
			rev = (int64_t)obj->get(sn_rev);
			const Variant tv = obj->get(sn_tiles);
			const Variant pv = obj->get(sn_protos);
			const Variant fv = obj->get(sn_flags);
			if (tv.get_type() != Variant::PACKED_INT32_ARRAY || pv.get_type() != Variant::PACKED_INT32_ARRAY) {
				continue;
			}
			tiles = tv;
			protos = pv;
			if (fv.get_type() == Variant::PACKED_BYTE_ARRAY) {
				flags = fv;
			}
		} else if (cv.get_type() == Variant::DICTIONARY) {
			const Dictionary d = cv;
			cx = (int32_t)(int64_t)d.get("cx", 0);
			cy = (int32_t)(int64_t)d.get("cy", 0);
			res = (int)(int64_t)d.get("res", 0);
			rev = (int64_t)d.get("rev", d.get("rv", 0));
			const Variant tv = d.get("tiles", Variant());
			const Variant pv = d.get("protos", Variant());
			const Variant fv = d.get("flags", Variant());
			if (tv.get_type() != Variant::PACKED_INT32_ARRAY || pv.get_type() != Variant::PACKED_INT32_ARRAY) {
				continue;
			}
			tiles = tv;
			protos = pv;
			if (fv.get_type() == Variant::PACKED_BYTE_ARRAY) {
				flags = fv;
			}
		} else {
			continue;
		}

		if (!valid_lod_res(res) || region_of_i(cx, cy) != target_r) {
			continue;
		}

		EncLodChunk c;
		c.cx = cx;
		c.cy = cy;
		c.res = (uint8_t)res;
		c.rev = rev;

		// encode_tile_rle
		const int64_t tn = tiles.size();
		if (tn > 0) {
			const int32_t *tp = tiles.ptr();
			int32_t cur = tp[0];
			int32_t cnt = 1;
			for (int64_t k = 1; k < tn; k++) {
				if (tp[k] == cur) {
					cnt += 1;
				} else {
					c.tl.push_back(cur);
					c.tl.push_back(cnt);
					cur = tp[k];
					cnt = 1;
				}
			}
			c.tl.push_back(cur);
			c.tl.push_back(cnt);
		}

		// encode_ent_rle
		const int64_t pn = protos.size();
		const int64_t fn = flags.size();
		if (pn > 0) {
			const int32_t *pp = protos.ptr();
			const uint8_t *fp = flags.ptr();
			int32_t cur_p = pp[0];
			uint8_t cur_f = fn > 0 ? fp[0] : 0;
			int32_t cnt = 1;
			for (int64_t k = 1; k < pn; k++) {
				const uint8_t f = k < fn ? fp[k] : 0;
				if (pp[k] == cur_p && f == cur_f) {
					cnt += 1;
				} else {
					c.el.push_back(cur_p);
					c.el.push_back((int32_t)cur_f);
					c.el.push_back(cnt);
					cur_p = pp[k];
					cur_f = f;
					cnt = 1;
				}
			}
			c.el.push_back(cur_p);
			c.el.push_back((int32_t)cur_f);
			c.el.push_back(cnt);
		}

		if (c.tl.size() > 65535 || c.el.size() > 65535) {
			continue;
		}
		total_bytes += ZLOD_CHUNK_HEADER_BYTES + ((int64_t)c.tl.size() + (int64_t)c.el.size()) * 4;
		valid.push_back(std::move(c));
		if (valid.size() > DC_REGION * DC_REGION) {
			return PackedByteArray();
		}
	}

	if (total_bytes > ZLOD_MAX_REGION_UNC) {
		return PackedByteArray();
	}

	PackedByteArray buf;
	buf.resize(total_bytes);
	uint8_t *p = buf.ptrw();
	std::memcpy(p, "ZLOD", 4);
	write_le<uint16_t>(p + 4, (uint16_t)ZLOD_VERSION);
	write_le<int32_t>(p + 6, (int32_t)p_rx);
	write_le<int32_t>(p + 10, (int32_t)p_ry);
	write_le<int64_t>(p + 14, p_proto_hash);
	write_le<int64_t>(p + 22, p_rrev);
	write_le<uint16_t>(p + 30, (uint16_t)valid.size());

	int64_t pos = ZLOD_HEADER_BYTES;
	for (const EncLodChunk &c : valid) {
		write_le<int32_t>(p + pos + 0, c.cx);
		write_le<int32_t>(p + pos + 4, c.cy);
		p[pos + 8] = c.res;
		write_le<int64_t>(p + pos + 9, c.rev);
		write_le<uint16_t>(p + pos + 17, (uint16_t)c.tl.size());
		write_le<uint16_t>(p + pos + 19, (uint16_t)c.el.size());
		pos += ZLOD_CHUNK_HEADER_BYTES;
		if (!c.tl.empty()) {
			const int64_t b = (int64_t)c.tl.size() * 4;
			std::memcpy(p + pos, c.tl.data(), (size_t)b);
			pos += b;
		}
		if (!c.el.empty()) {
			const int64_t b = (int64_t)c.el.size() * 4;
			std::memcpy(p + pos, c.el.data(), (size_t)b);
			pos += b;
		}
	}

	if (p_compressed) {
		return compress_gcpf(buf);
	}
	return buf;
}

Array DiskCacheNative::decode_zlod(const PackedByteArray &p_bytes, int p_expected_rx, int p_expected_ry,
		int64_t p_expected_hash, bool p_compressed) const {
	const PackedByteArray bytes = p_compressed
			? decompress_gcpf(p_bytes, ZLOD_HEADER_BYTES, ZLOD_MAX_REGION_UNC)
			: p_bytes;
	int64_t rrev = 0;
	uint16_t count = 0;
	if (!read_zlod_header_impl(bytes, p_expected_rx, p_expected_ry, p_expected_hash, rrev, count)) {
		return Array();
	}

	const int64_t len = bytes.size();
	const uint8_t *p = bytes.ptr();
	const Vector2i expected_r(p_expected_rx, p_expected_ry);
	int64_t pos = ZLOD_HEADER_BYTES;

	Array out_chunks;
	out_chunks.resize((int64_t)count);

	for (uint16_t i = 0; i < count; i++) {
		if (pos + ZLOD_CHUNK_HEADER_BYTES > len) {
			return Array();
		}
		const int32_t cx = read_le<int32_t>(p + pos + 0);
		const int32_t cy = read_le<int32_t>(p + pos + 4);
		const int res = (int)p[pos + 8];
		const int64_t crev = read_le<int64_t>(p + pos + 9);
		const uint16_t tl_len = read_le<uint16_t>(p + pos + 17);
		const uint16_t el_len = read_le<uint16_t>(p + pos + 19);
		pos += ZLOD_CHUNK_HEADER_BYTES;

		if (!valid_lod_res(res) || region_of_i(cx, cy) != expected_r) {
			return Array();
		}
		const int n = ZLOD_CHUNK_SIDE / res;
		const int total = n * n;
		if (tl_len == 0 || (int)tl_len > total * 2 || (tl_len % 2) != 0 ||
				el_len == 0 || (int)el_len > total * 3 || (el_len % 3) != 0) {
			return Array();
		}
		const uint64_t need = ((uint64_t)tl_len + (uint64_t)el_len) * 4ULL;
		if (need > (uint64_t)(len - pos)) {
			return Array();
		}

		// Decode tile RLE directly from buffer.
		PackedInt32Array tiles;
		tiles.resize(total);
		int32_t *tp = tiles.ptrw();
		int tpos = 0;
		for (uint16_t k = 0; k < tl_len; k += 2) {
			const int32_t tid = read_le<int32_t>(p + pos + (int64_t)k * 4);
			const int32_t cnt = read_le<int32_t>(p + pos + (int64_t)(k + 1) * 4);
			if (tid < 0 || cnt <= 0 || cnt > total - tpos) {
				return Array();
			}
			for (int32_t j = 0; j < cnt; j++) {
				tp[tpos++] = tid;
			}
		}
		if (tpos != total) {
			return Array();
		}
		pos += (int64_t)tl_len * 4;

		// Decode ent RLE directly from buffer.
		PackedInt32Array protos;
		PackedByteArray flags;
		protos.resize(total);
		flags.resize(total);
		int32_t *pp = protos.ptrw();
		uint8_t *fp = flags.ptrw();
		int epos = 0;
		for (uint16_t k = 0; k < el_len; k += 3) {
			const int32_t pid = read_le<int32_t>(p + pos + (int64_t)k * 4);
			const int32_t flg = read_le<int32_t>(p + pos + (int64_t)(k + 1) * 4);
			const int32_t cnt = read_le<int32_t>(p + pos + (int64_t)(k + 2) * 4);
			if (pid < 0 || flg < 0 || flg > 255 || cnt <= 0 || cnt > total - epos) {
				return Array();
			}
			for (int32_t j = 0; j < cnt; j++) {
				pp[epos] = pid;
				fp[epos] = (uint8_t)flg;
				epos++;
			}
		}
		if (epos != total) {
			return Array();
		}
		pos += (int64_t)el_len * 4;

		Dictionary cd;
		cd["cx"] = (int64_t)cx;
		cd["cy"] = (int64_t)cy;
		cd["res"] = (int64_t)res;
		cd["rv"] = crev;
		cd["tiles"] = tiles;
		cd["protos"] = protos;
		cd["flags"] = flags;
		out_chunks[(int64_t)i] = cd;
	}

	Array out;
	out.resize(2);
	out[0] = rrev;
	out[1] = out_chunks;
	return out;
}

void DiskCacheNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("compress_gcpf", "payload"), &DiskCacheNative::compress_gcpf);
	ClassDB::bind_method(D_METHOD("decompress_gcpf", "raw", "min_unc", "max_unc"),
			&DiskCacheNative::decompress_gcpf, DEFVAL(0), DEFVAL(67108864));
	ClassDB::bind_method(D_METHOD("decompress_gcpf_prefix", "raw", "need_bytes", "min_unc", "max_unc"),
			&DiskCacheNative::decompress_gcpf_prefix, DEFVAL(0), DEFVAL(67108864));
	ClassDB::bind_method(D_METHOD("compress_zstd", "payload"), &DiskCacheNative::compress_zstd);
	ClassDB::bind_method(D_METHOD("decompress_zstd", "compressed", "uncompressed_size"), &DiskCacheNative::decompress_zstd);
	ClassDB::bind_method(D_METHOD("encode_zchk", "rx", "ry", "proto_hash", "entries", "compressed"),
			&DiskCacheNative::encode_zchk, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("decode_zchk", "bytes", "expected_rx", "expected_ry", "expected_hash", "compressed"),
			&DiskCacheNative::decode_zchk, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("read_zlod_header", "bytes", "expected_rx", "expected_ry", "expected_hash", "compressed"),
			&DiskCacheNative::read_zlod_header, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("encode_zlod", "rx", "ry", "proto_hash", "rrev", "chunks", "compressed"),
			&DiskCacheNative::encode_zlod, DEFVAL(false));
	ClassDB::bind_method(D_METHOD("decode_zlod", "bytes", "expected_rx", "expected_ry", "expected_hash", "compressed"),
			&DiskCacheNative::decode_zlod, DEFVAL(false));
}
