extends RefCounted
## The bridge's belt playback readings (`pb`, docs/PROTOCOL.md; hello `pb` with --belt-playback=live) on their way to the
## drawing: BeltPlaybackLive (belt_playback_live_native.cpp) judges and counts them and hands on those that hold,
## belt_lines_draw.gd draws from it (`source`). One `pb` comes every tick while it is on, also when nothing changed, so a
## tick without one is a reading lost. Main thread only (Bridge._handle), about 60 calls a second. In Bridge.stats:
##   pb_msgs     messages read (parts)
##   pb_lanes    lanes listed in them
##   pb_ticks    ticks judged, once 30 newer ones came
##   pb_missing  those of them with no message, or with a part missing
##   pb_late     messages for a tick already judged, or from before the last stop
##   pb_stops    times the bridge stopped playing back
##   pb_forgot   times a lane came on another phase than it has: a start missed, everything known is forgotten
## and what the drawing did with them (docs/SWITCHES.md, --belt-playback), a few times a second. Every LOG_EVERY messages
## (ten seconds) a line in the log says it in short: a run's own proof that the readings came and were drawn.

const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const WireDecode := preload("res://scripts/net/wire_decode.gd")

## A small `pb` datagram (one item, one lane, one lane gone, tick 7), as a bridge sends it.
const SAMPLE := ("f30b18002e00000007000000060101010100000001000000010000000500000002000142000000000041000000000001"
	+ "050000008000")

const LOG_EVERY := 600

static var _reads := -1  # whether the native reader reads SAMPLE, -1: not asked yet

var _taken := 0  # messages since the start, for LOG_EVERY
## The native reader of the messages, null in a library without it; what the drawing is given. Made when it is first asked
## for: Bridge makes this object before the native library is loaded.
var source: RefCounted = null:
	get:
		if source == null:
			NativeLibrary.ensure()
			if ClassDB.class_exists("BeltPlaybackLive"):
				source = ClassDB.instantiate("BeltPlaybackLive")
		return source


static func wanted() -> bool:
	if Switches.value("--belt-playback") != "live":
		return false
	if _reads < 0:
		_reads = 1 if reads_pb(WireDecode.native()) and ClassDB.class_exists("BeltPlaybackLive") else 0
	return _reads == 1


## Whether a native reader knows `pb`: an older library drops such a frame and all that follows it in the datagram.
static func reads_pb(reader: RefCounted) -> bool:
	if reader == null:
		return false
	var got: Variant = reader.call("read", SAMPLE.hex_decode(), WireDecode.WIRE_VERSION)
	if not (got is Array) or (got as Array).size() < 4 or _int(got[3]) != 0:
		return false
	var entries: Variant = got[0]
	if not (entries is Array) or (entries as Array).size() != 1 or not (entries[0] is Dictionary):
		return false
	var msg: Dictionary = entries[0]
	return str(msg.get("t")) == "pb" and _int(msg.get("k")) == 7 and _lanes(msg.get("l")) == 1


func take(msg: Dictionary, stats: Dictionary) -> void:
	if source == null:
		return
	source.call("take", msg, stats)
	_taken += 1
	if _taken % LOG_EVERY == 1:
		print(summary(stats))


## The counters in one line: "[belt-playback] 1201 messages (0 ticks missed, ...): 900 lanes covered, 3000 items by readings ...".
static func summary(stats: Dictionary) -> String:
	var n := func(key: String) -> int: return _int(stats.get(key, 0))
	return ("[belt-playback] %d messages (%d ticks missed, %d late, %d stops): %d lanes covered, %d items by readings and %d by Belt v2 "
		+ "in the last frame; %d change-overs (%d over a tile), %d frames") % [n.call("pb_msgs"), n.call("pb_missing"), n.call("pb_late"),
		n.call("pb_stops"), n.call("pb_lanes_covered"), n.call("pb_drawn"), n.call("pb_drawn_v2"), n.call("pb_swaps"),
		n.call("pb_over_tile"), n.call("pb_frames")]


## How many lanes a message's `l` lists: [lane, count, uid, place, ...], packed or JSON's.
static func _lanes(list: Variant) -> int:
	if not (list is PackedInt64Array or list is Array):
		return 0
	var n := 0
	var i := 0
	while i + 1 < list.size():
		n += 1
		i += 2 + 2 * maxi(0, _int(list[i + 1]))
	return n


static func _int(v: Variant) -> int:
	return int(v) if (v is int or v is float) and is_finite(float(v)) else 0
