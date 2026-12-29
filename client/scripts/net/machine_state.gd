extends RefCounted
## Whether this client asks for machines' status and speed (hello `mst`, docs/PROTOCOL.md): unless --machine-state=old, and
## only with a native library that reads the message: an older one drops such a frame and all that follows it in the
## datagram. What came is in world.gd (machine_state).

const Switches := preload("res://scripts/switches.gd")
const WireDecode := preload("res://scripts/net/wire_decode.gd")

## A small `mst` datagram (tick 7, r 3, unit 5 with no power at 2x), as a bridge sends it.
const SAMPLE := "f30c190112000000070000000300000001000000050000000620"

static var _reads := -1  # whether the native reader reads SAMPLE, -1: not asked yet


static func wanted() -> bool:
	if Switches.value("--machine-state") == "old":
		return false
	if _reads < 0:
		_reads = 1 if reads(WireDecode.native()) else 0
	return _reads == 1


static func reads(reader: RefCounted) -> bool:
	if reader == null:
		return false
	var got: Variant = reader.call("read", SAMPLE.hex_decode(), WireDecode.WIRE_VERSION)
	if not (got is Array) or (got as Array).size() < 4 or int(got[3]) != 0:
		return false
	var entries: Array = got[0]
	return entries.size() == 1 and entries[0] is Dictionary and str(entries[0].get("t")) == "mst" \
		and entries[0].get("l") == PackedInt64Array([5, 6 + 256 * 32])
