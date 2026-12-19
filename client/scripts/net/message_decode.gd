extends RefCounted
## Messages turned into what their handlers use, on the bridge's parsing thread (bridge.gd
## _parse_loop) instead of the main thread (client-cpu.md 15): pure work on the message alone.
##   chart   its pixels as an Image (`_img`, the palette indexes `px` dropped there): a chunk's
##           1,024 pixels were looked up one by one in GDScript on the main thread (ui_model.gd)
##   chunk   its tiles' runs as one id per tile (`_tiles`, a PackedInt32Array; chunk_view.gd)
##   lod     its tile and entity runs as one value per cell (`_lod`, in C++; lod_data.gd from_msg)
## A message whose fields aren't what they should be (the fuzz tests send anything) is left as it
## came, and its handler reads it the old way. `--decode-thread=off`: everything on the main thread.

const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")

const NATIVE_CLASS := "WireDecodeNative"
const CHUNK := 32

static var enabled := Switches.on("--decode-thread")
## `--native-lod-decode=off`: `lod` left to the main thread's GDScript (lod_data.gd); the parse thread's own
## WireDecodeNative (stateless, so not shared with the main thread's).
static var lod_native_enabled := Switches.on("--native-lod-decode")
## `--native-msg-decode=off`: a chart's pixels and a chunk's tile runs by the GDScript loops below, not
## WireDecodeNative.chart_pixels / tiles_from_runs (stateless: the parse thread and the main thread share one).
static var msg_native_enabled := Switches.on("--native-msg-decode")
static var _native_mutex := Mutex.new()
static var _native: RefCounted = null


## Makes the shared WireDecodeNative (main thread: bridge.gd calls it before its threads start).
static func warm() -> void:
	_nat()


static func _nat() -> RefCounted:
	if _native == null:
		_native_mutex.lock()
		if _native == null:
			NativeLibrary.ensure()
			if ClassDB.class_exists(NATIVE_CLASS):
				_native = ClassDB.instantiate(NATIVE_CLASS)
		_native_mutex.unlock()
	return _native


## The shared WireDecodeNative for chart_pixels / tiles_from_runs, or null when --native-msg-decode=off.
static func _msg_decoder() -> RefCounted:
	if not msg_native_enabled:
		return null
	return _nat()


## A datagram's text. The mod's JSON is ASCII but for names and text players typed (UTF-8), so ASCII
## is taken as it is. Anything can write to the client's port, and Godot's UTF-8 decoding prints an
## error for every byte that isn't valid (10-30 ms each on Windows): invalid bytes read as "?",
## handled in C++ by WireDecodeNative.packet_text.
static func packet_text(packet: PackedByteArray) -> String:
	return _nat().packet_text(packet)


## On the parsing thread, for each message read.
static func prepare(msg: Dictionary, t: Variant) -> void:
	if not enabled or not (t is String):
		return
	if t == "chart":
		_chart(msg)
	elif t == "chunk":
		_chunk(msg)
	elif t == "lod":
		_lod(msg)


## A Distant Horizon `lod` chunk's runs (`tl`, `el`) as one value per cell (`_lod`: [tiles, protos, flags],
## WireDecodeNative.lod_cells, C++), read by lod_data.gd LodChunk.from_msg. `--native-lod-decode=off` or no
## extension: left for from_msg's GDScript on the main thread, as before.
static func _lod(msg: Dictionary) -> void:
	msg.erase("_lod")
	if not lod_native_enabled or msg.get("none", false):
		return
	var res_v: Variant = msg.get("res", 0)
	if not _num(res_v) or (res_v is float and not is_finite(float(res_v))):
		return
	var r := int(res_v)
	if not (r == 2 or r == 4 or r == 8 or r == 16 or r == 32):
		return
	var nat := _nat()
	if nat == null:
		return
	var n := CHUNK / r
	var cells: Array = nat.lod_cells(msg.get("tl"), msg.get("el"), n * n)
	if not cells.is_empty():
		msg["_lod"] = cells


static func _num(v: Variant) -> bool:
	return v is float or v is int


static func _chart(msg: Dictionary) -> void:
	var n_v: Variant = msg.get("n")
	var pal_v: Variant = msg.get("pal")
	var px_v: Variant = msg.get("px")
	if not (_num(n_v) and pal_v is Array and px_v is Array):
		return
	var n := int(n_v)
	var data: PackedByteArray = _nat().chart_rgb(n, pal_v, px_v)
	if data.is_empty():
		return
	msg["_img"] = Image.create_from_data(n, n, false, Image.FORMAT_RGB8, data)
	msg.erase("px")  # (freed here, not on the main thread)


## A chart's pixels: palette indexes into [r, g, b] rows (0-255), unknown ones black.
static func chart_image(n: int, pal: Array, px: Array) -> Image:
	var nat := _msg_decoder()
	if nat != null and n > 0 and n <= 4096:
		var bytes: PackedByteArray = nat.chart_pixels(n, pal, px)
		return Image.create_from_data(n, n, false, Image.FORMAT_RGB8, bytes)
	return chart_image_gd(n, pal, px)


## chart_image as it was (`--native-msg-decode=off`).
static func chart_image_gd(n: int, pal: Array, px: Array) -> Image:
	var colours := PackedByteArray()
	colours.resize(pal.size() * 3)
	var known := PackedByteArray()
	known.resize(pal.size())
	for k in pal.size():
		var c: Array = pal[k] if pal[k] is Array else []
		if c.size() >= 3:
			colours[k * 3] = int(c[0])
			colours[k * 3 + 1] = int(c[1])
			colours[k * 3 + 2] = int(c[2])
			known[k] = 1
	var data := PackedByteArray()
	data.resize(n * n * 3)
	for i in px.size():
		var k := int(px[i])
		if k >= 0 and k < known.size() and known[k] == 1:
			data[i * 3] = colours[k * 3]
			data[i * 3 + 1] = colours[k * 3 + 1]
			data[i * 3 + 2] = colours[k * 3 + 2]
	return Image.create_from_data(n, n, false, Image.FORMAT_RGB8, data)


static func _chunk(msg: Dictionary) -> void:
	var ids: PackedInt32Array = _nat().tiles_from_runs(msg.get("tiles"), CHUNK)
	if not ids.is_empty():
		msg["_tiles"] = ids


## A chunk's tiles from their runs ([id, count, id, count...], an Array or a packed list), as chunk_view.gd
## set_tiles_rle reads them: CHUNK x CHUNK ids, those the runs don't reach 0.
static func tiles_from_runs(rle: Variant) -> PackedInt32Array:
	var nat := _msg_decoder()
	if nat != null:
		return nat.tiles_from_runs(rle, CHUNK)
	return tiles_from_runs_gd(rle)


## tiles_from_runs as it was (`--native-msg-decode=off`).
static func tiles_from_runs_gd(rle: Variant) -> PackedInt32Array:
	var ids := PackedInt32Array()
	ids.resize(CHUNK * CHUNK)
	var i := 0
	var n := 0
	while i + 1 < rle.size() and n < CHUNK * CHUNK:
		var id := int(rle[i])
		var count := mini(int(rle[i + 1]), CHUNK * CHUNK - n)
		for _k in count:
			ids[n] = id
			n += 1
		i += 2
	return ids
