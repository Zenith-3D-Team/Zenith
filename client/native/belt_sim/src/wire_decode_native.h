// SPDX-License-Identifier: GPL-3.0-or-later
// WireDecodeNative: the bridge's binary frames and JSON lines read in C++, a twin of
// scripts/net/wire_decode.gd (docs/PROTOCOL.md, "Binary frames"). Stateless: any thread may call it.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/string.hpp>

#include <cstdint>

namespace godot {

class WireDecodeNative : public RefCounted {
	GDCLASS(WireDecodeNative, RefCounted)

public:
	// A binary datagram read: [entries, lengths, dg, bad] (wire_decode.gd read()). max_version: the highest
	// wire version read (WireDecode.WIRE_VERSION).
	Array read(const PackedByteArray &packet, int max_version);
	// MessageDecode.packet_text: a datagram's text, invalid UTF-8 bytes read as "?".
	String packet_text(const PackedByteArray &packet);
	// Single-pass JSON parser with Lua non-finite token repair (inf -> 1e18, -inf -> -1e18, nan/-nan -> 0.0).
	// Returns { "ok": bool, "data": Variant, "had_non_finite": bool }.
	Dictionary parse_json_packet(const String &text);
	// Same as parse_json_packet on raw datagram bytes, sanitizing invalid UTF-8 bytes as "?" (no Godot error spam).
	Dictionary parse_json_bytes(const PackedByteArray &packet);
	// Reads a non-binary JSON-lines datagram directly from raw bytes:
	// [msgs: Array, lengths: PackedInt32Array, bad: int, dg: int, bad_samples: Array].
	Array parse_json_datagram(const PackedByteArray &packet);
	// Parses a binary `ents` message's `xt` JSON array into `xe` (erasing `xt`).
	// Returns 0 on failure, 1 on ok, 2 on ok with non-finite numbers repaired.
	int ents_extras_status(const Dictionary &msg);
	// Boolean convenience wrapper for ents_extras_status(msg) != 0.
	bool ents_extras(const Dictionary &msg);
	// LodChunk._decode_tile_rle + _decode_ent_rle (lod_data.gd) in one: a Distant Horizon `lod` message's
	// `tl` ([tile, count, ...]) and `el` ([proto, flags, count, ...]) runs as one value per cell:
	// [tiles: PackedInt32Array, protos: PackedInt32Array, flags: PackedByteArray], or [] where the GDScript
	// refuses (odd sizes, counts past `total` or short of it, negative ids, flags past 255, non-numbers).
	// `tl`/`el`: PackedInt32Array, PackedInt64Array or an Array (JSON); anything else counts as empty.
	Array lod_cells(const Variant &tl, const Variant &el, int total);
	// MessageDecode.tiles_from_runs: chunk tile RLE ([id, count, ...]) expanded to chunk_size * chunk_size ids
	// (default chunk_size = 32 -> 1,024 ids). Returns empty PackedInt32Array if chunk_size <= 0 or any element of
	// `rle` is not a finite number.
	PackedInt32Array tiles_from_runs(const Variant &rle, int chunk_size = 32);
	// MessageDecode.chart_image pixel packing: n x n RGB8 bytes from palette `pal` and indices `px`.
	// Returns empty PackedByteArray if n/px/pal fail validation.
	PackedByteArray chart_rgb(int n, const Array &pal, const Array &px);
	// MessageDecode.chart_image's pixels: n*n RGB8 bytes from palette rows ([r, g, b] Arrays, unknown or short
	// rows black) and palette indexes `px` (Array or packed). The caller makes the Image (Image.create_from_data).
	PackedByteArray chart_pixels(int n, const Array &pal, const Variant &px);

protected:
	static void _bind_methods();
};

} // namespace godot
