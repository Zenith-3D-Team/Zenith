#pragma once
// SPDX-License-Identifier: GPL-3.0-or-later
// DiskCacheNative: C++ binary encode/decode and GCPF/Zstd framing for chunk_disk_cache.gd (ZCHK)
// and lod_cache.gd (ZLOD). Stateless and const: safe to call from WorkerThreadPool tasks.

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>

#include <cstdint>

namespace godot {

class DiskCacheNative : public RefCounted {
	GDCLASS(DiskCacheNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// Godot FileAccessCompressed ("GCPF") Zstd framing using PackedByteArray::compress / decompress.
	PackedByteArray compress_gcpf(const PackedByteArray &p_payload) const;
	PackedByteArray decompress_gcpf(const PackedByteArray &p_raw, int64_t p_min_unc = 0, int64_t p_max_unc = 67108864) const;
	PackedByteArray decompress_gcpf_prefix(const PackedByteArray &p_raw, int64_t p_need_bytes,
			int64_t p_min_unc = 0, int64_t p_max_unc = 67108864) const;

	// Raw single-frame Zstd helpers.
	PackedByteArray compress_zstd(const PackedByteArray &p_payload) const;
	PackedByteArray decompress_zstd(const PackedByteArray &p_compressed, int64_t p_uncompressed_size) const;

	// ZCHK (chunk_disk_cache.gd) binary encode/decode. When p_compressed is true, wraps/unwraps GCPF+Zstd.
	PackedByteArray encode_zchk(int p_rx, int p_ry, int64_t p_proto_hash,
			const Array &p_entries, bool p_compressed = false) const;
	Dictionary decode_zchk(const PackedByteArray &p_bytes, int p_expected_rx, int p_expected_ry,
			int64_t p_expected_hash, bool p_compressed = false) const;

	// ZLOD (lod_cache.gd) header check, binary encode (with RLE), and decode (with RLE).
	Array read_zlod_header(const PackedByteArray &p_bytes, int p_expected_rx, int p_expected_ry,
			int64_t p_expected_hash, bool p_compressed = false) const;
	PackedByteArray encode_zlod(int p_rx, int p_ry, int64_t p_proto_hash, int64_t p_rrev,
			const Array &p_chunks, bool p_compressed = false) const;
	Array decode_zlod(const PackedByteArray &p_bytes, int p_expected_rx, int p_expected_ry,
			int64_t p_expected_hash, bool p_compressed = false) const;
};

} // namespace godot
