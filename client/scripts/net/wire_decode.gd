extends RefCounted
## Binary frames from the bridge (docs/PROTOCOL.md, "Binary frames"; tools/protocol.py decode_frames is the
## same reader in Python). For a client whose hello says `bin`, a datagram is WIRE_MAGIC (a byte JSON text
## never starts with), the wire version, then frames: kind u8, flags u8, length u32, the body, little-endian.
##   kind 0    a JSON message as its text: everything not written in binary rides this way
##   kind 1    the datagram's number (`dg`): n, k, b as u32
##   kind 16   `mv`: k, part, parts, p as u32, then one block of movers, MV_STRIDE numbers a record
##   kind 17   `bs` (wire version 2): k, part, parts, p, w, fx, fy, fr, ld, then a block a list (BS_FIELDS), each
##             lane key as two numbers (unit number, line index), then qu: a block of ids and their names
##   kind 18   `bfar` (wire version 2): k u32, cx, cy i32, then blocks l, c, h (h empty: none)
##   kind 19   `chunk` (wire version 3, reliable): k, r, cx, cy (i32), parts, rs, rv, n, then the tiles' runs
##   kind 20   `ents` (wire version 3, reliable): k, r, cx, cy (i32), part, parts, then the records (ENT_STRIDE
##             numbers each), the indexes of those with extras, and their extras as one JSON array's text
##   kind 21   `st` (wire version 3, reliable): k, r, then blocks l, lc, ao (empty: absent)
##   kind 22   `ih` (wire version 3): k, part, parts, p, then one block of hands (IH_STRIDE numbers, whole)
##   kind 23   `rb` (wire version 4): k, part, parts, p, sm, snap, then blocks u (RB_STRIDE numbers each), g
##   kind 24   `pb` (wire version 11): k u32, e, on, part, parts u8, the counts of items, lanes and gone lanes u32,
##             then n (u32, u16, u8 each), d (u48 each), l (key u48, count u8, then u32, u16 an item) and qu's text
##   kind 25   `mst` (wire version 12, reliable): k, r, count u32, then unit u32, status u8, second byte u8 a machine
## A block is width u8 (4 or 8), count u32, then `count` signed numbers, read with one call
## (PackedByteArray.to_int32_array: no GDScript loop over them). Every length is checked against the
## datagram: a bad frame drops the rest of it (counted in Bridge.stats "bad_frames").

const NativeLibrary := preload("res://scripts/native_library.gd")

const NATIVE_CLASS := "WireDecodeNative"
static var _native_mutex := Mutex.new()
static var _native: RefCounted = null

const WIRE_MAGIC := 0xF3
## The highest wire version read (the hello's `bin`): 1 mv; 2 bs and bfar too; 3 chunk, ents, st and ih too;
## 4 rb too; 5 bs's crossing hints (`sx`: a block after qu's text, only in a part that has some); 6 bs's lane
## groups (`lg`: a block after sx's, which a part with groups always has, maybe empty); 7 bs's sources' schedule
## (`ss`, `sv`, `sb`: three blocks after lg's, which a part with them always has, maybe empty; belt_sched.gd). A
## 8 bs's lane groups' summaries (`gs`: a block after sb's, which a part with them always has, sx's to sb's maybe
## empty; belt_groups.gd); 9 bs's item spoilage ticks (`sp`: a block after gr's, maybe empty); 10 bs's piece
## fingerprints (`pf`: a block after sp's, `[unit, line, tick, total, mid_pos, hash]` joined to stride 5
## `[key, tick, total, mid_pos, hash]`); 11 pb too; 12 mst too. A datagram's second byte is the version the bridge answered.
const WIRE_VERSION := 12
const KIND_JSON := 0
const KIND_DG := 1
const KIND_MV := 16
const KIND_BS := 17
const KIND_BFAR := 18
const KIND_CHUNK := 19
const KIND_ENTS := 20
const KIND_ST := 21
const KIND_IH := 22
const KIND_RB := 23
const KIND_PB := 24
const KIND_MST := 25
const RB_STRIDE := 11
## An `ents` record in its block: unit, prototype id, x, y (1/256 tile), direction. Its extras, when it has
## any, are in the message's `xe` (Bridge parses the frame's JSON text, `xt`) at the same place as its index
## in `xi`.
const ENT_STRIDE := 5
## An `ih` hand: unit, hand x, hand y (1/256 tile), item id.
const IH_STRIDE := 4
## bs's lists in their blocks' order; a lane key (each record's first number, and lm's next) comes as the
## belt's unit number and the line index, signed as the key (lm's next -1: 0, -1).
const BS_FIELDS := ["lm", "sl", "ew", "sh", "pc", "pu", "dl", "of"]
## Numbers a record as JSON has them (sl: by its count), and whether it starts with a lane key.
const BS_STRIDE := {"lm": 12, "ew": 4, "sh": 2, "pc": 5, "pu": 3, "dl": 1, "of": 2}
## A `bs` crossing hint (wire version 5): unit, side, tick, out0, out1, in0, in1 (unique ids, 0: none).
const SX_STRIDE := 7
## The sources' schedule (wire version 7, belt_sim_sched.lua): numbers a record of ss, sv and sb.
const SCHED_FIELDS := ["ss", "sv", "sb"]
const SCHED_STRIDE := {"ss": 11, "sv": 12, "sb": 2}
## A lane group's summary (wire version 8, belt_sim_group_sum.lua): gid, tick, count (< 0 light), front uid, front pos, hash.
const GS_STRIDE := 6
## A piece fingerprint (wire version 10, belt_sim_watch.lua): key, tick, total, mid_pos, hash (binary block splits key to unit, line: stride 6).
const PF_STRIDE := 5
## Homogeneous full belt run summary (wire version 10, belt_sim_group_sum.lua): gid, tick, state_stack, kind, total_n, front_uid, front_pos, back_pos.
const GH_STRIDE := 8
const LANE_KEYS := 8
const FLAG_RELIABLE := 1
## An `mv` record: unit, prototype id, x, y (1/256 tile), orientation x 1000 (NO_ORIENTATION: none).
const MV_STRIDE := 5
const NO_ORIENTATION := -1


static func is_binary(packet: PackedByteArray) -> bool:
	return packet.size() > 0 and packet[0] == WIRE_MAGIC


## A binary datagram read: [entries, lengths, dg, bad]. `entries` in order: a JSON frame's text (a String,
## parsed by the caller as a line is) or a binary message (a Dictionary, its list packed); `lengths` their
## bytes; `dg` the datagram's number (-1 without one); `bad` 1 when a frame was bad and the rest dropped.
static func read(packet: PackedByteArray) -> Array:
	return native().read(packet, WIRE_VERSION)


## The native reader (`WireDecodeNative`).
static func native() -> RefCounted:
	if _native == null:
		_native_mutex.lock()
		if _native == null:
			NativeLibrary.ensure()
			if ClassDB.class_exists(NATIVE_CLASS):
				_native = ClassDB.instantiate(NATIVE_CLASS)
		_native_mutex.unlock()
	return _native


## A binary `ents` message's extras parsed (`xt`, a JSON array's text, one for each index in `xi`) into `xe`, by
## `parse` (text -> the parsed value or null, or omitted to parse natively in C++). False when they don't match.
static func ents_extras(msg: Dictionary, parse: Callable = Callable()) -> bool:
	if not parse.is_valid():
		return native().ents_extras(msg)
	var xi: Variant = msg.get("xi", PackedInt32Array())
	var text: Variant = msg.get("xt")
	msg.erase("xt")
	if not (text is String):
		msg["xe"] = []
		return xi.is_empty()
	var got: Variant = parse.call(text)
	if not (got is Array) or (got as Array).size() != xi.size():
		return false
	msg["xe"] = got
	return true


## Parses `ents` `xt` JSON extras natively in C++: 0 on failure, 1 on ok, 2 on ok with non-finite repair.
static func ents_extras_status(msg: Dictionary) -> int:
	return native().ents_extras_status(msg)


## Single-pass C++ JSON parser with Lua inf/-inf/nan repair: { "ok": bool, "data": Variant, "had_non_finite": bool }.
static func parse_json_packet(text: String) -> Dictionary:
	return native().parse_json_packet(text)


## Same as parse_json_packet on raw datagram bytes (invalid UTF-8 bytes read as "?").
static func parse_json_bytes(packet: PackedByteArray) -> Dictionary:
	return native().parse_json_bytes(packet)


## Parses a non-binary JSON-lines datagram natively: [msgs, lengths, bad, dg, bad_samples].
static func parse_json_datagram(packet: PackedByteArray) -> Array:
	return native().parse_json_datagram(packet)


## A binary `ents` message's records as JSON gives them ([unit, proto, x, y, direction, extras?]).
static func ents_records(msg: Dictionary) -> Array:
	var list: Variant = msg.get("e")
	if not packed(list):
		return list if list is Array else []
	var extras: Dictionary = {}
	var xi: Variant = msg.get("xi", PackedInt32Array())
	var xe: Variant = msg.get("xe", [])
	if xe is Array and xi.size() == (xe as Array).size():
		for j in xi.size():
			extras[int(xi[j])] = xe[j]
	var out: Array = []
	var n: int = list.size() / ENT_STRIDE
	for i in n:
		var a := i * ENT_STRIDE
		var rec := [int(list[a]), int(list[a + 1]), int(list[a + 2]), int(list[a + 3]), int(list[a + 4])]
		if extras.has(i):
			rec.append(extras[i])
		out.append(rec)
	return out


## Records in an `ents` message, packed or not (the chunk cache's byte estimate, counts).
static func ents_count(msg: Dictionary) -> int:
	var list: Variant = msg.get("e")
	if packed(list):
		return list.size() / ENT_STRIDE
	return (list as Array).size() if list is Array else 0


## A message with its packed lists as Arrays, as its JSON text gives them (the capture, the recorders,
## the overlay: readers that keep or cut the lists rather than walk them).
static func plain(msg: Dictionary) -> Dictionary:
	var out := msg
	if msg.get("t") is String and msg["t"] == "ents" and packed(msg.get("e")):
		out = msg.duplicate()
		out["e"] = ents_records(msg)
		out.erase("xi")
		out.erase("xe")
		out.erase("xt")
	for key: Variant in out:
		if packed(out[key]):
			if out == msg:
				out = msg.duplicate()
			out[key] = Array(out[key])
	return out


## Whether a message's list `l` came packed (a binary frame) rather than as JSON's arrays.
static func packed(list: Variant) -> bool:
	return list is PackedInt32Array or list is PackedInt64Array


## An `mv` message's records as JSON gives them ([unit, proto, x, y] or with the orientation), for readers
## that don't walk the packed list themselves (the debug overlay, the backdrop recorder): `l` itself when
## it is JSON's (a `z` one still delta-coded), the packed records whole otherwise.
static func mv_records(msg: Dictionary) -> Variant:
	var list: Variant = msg.get("l")
	if not packed(list):
		return list
	var out: Array = []
	var n: int = list.size()
	for i in range(0, n - MV_STRIDE + 1, MV_STRIDE):
		var rec := [int(list[i]), int(list[i + 1]), int(list[i + 2]), int(list[i + 3])]
		if int(list[i + 4]) != NO_ORIENTATION:
			rec.append(int(list[i + 4]))
		out.append(rec)
	return out

