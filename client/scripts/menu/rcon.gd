extends RefCounted
## A Source RCON client (the protocol Factorio's --rcon-port speaks, like tools/rcon.py), for the
## server the menu started (saving, quitting) or, through a relay that carries RCON
## (server/relay.py --rcon-port), a server on another PC (pausing). Calls are awaited and give up
## after a timeout.
##
##   var rcon := Rcon.new()
##   if await rcon.open(tree, port, password): print(await rcon.run(tree, "/server-save"))
##   if await rcon.open(tree, 34200, password, "192.168.1.20", true): ...   # through the relay there

const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const NATIVE_CLASS := &"MenuCoreNative"

const AUTH := 3
const EXEC := 2
const AUTH_RESPONSE := 2
const TIMEOUT_MSEC := 10000
const MAX_PACKET_BYTES := 16 * 1024 * 1024
## What a relay's RCON pipe is asked for with, and answers when the server's RCON took it; or
## RELAY_REFUSED and a length-prefixed reason (docs/PROTOCOL.md, "Over the network").
const RELAY_RCON := "ZRC1"
const RELAY_REFUSED := "ZRL!"

signal _queue_advanced

var error := ""
var last_ok := false
var _tcp := StreamPeerTCP.new()
var _buffer := PackedByteArray()
var _next_id := 10
var _host := ""
var _port := 0
var _password := ""
var _relay := false
var _has_target := false
var _busy := false
var _queue: Array = []
var _next_ticket := 1
static var _nat: RefCounted = null


static func rcon_safe() -> bool:
	return Switches.on("--rcon-safe", true)


static func _native() -> RefCounted:
	if _nat == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(NATIVE_CLASS):
			_nat = ClassDB.instantiate(NATIVE_CLASS)
	return _nat


func is_open() -> bool:
	_tcp.poll()
	return _tcp.get_status() == StreamPeerTCP.STATUS_CONNECTED


func set_target(port: int, password: String, host := "127.0.0.1", relay := false) -> void:
	_port = port
	_password = password
	_host = host
	_relay = relay
	_has_target = port > 0 and host != ""


func can_reconnect() -> bool:
	return _has_target


func clear_target() -> void:
	_host = ""
	_port = 0
	_password = ""
	_relay = false
	_has_target = false


## Connects and logs in. False (and `error`) if the server isn't listening or refuses. `relay`: `port`
## is a Zenith relay's at `host`, which pipes the connection to the server's RCON.
func open(tree: SceneTree, port: int, password: String, host := "127.0.0.1", relay := false) -> bool:
	set_target(port, password, host, relay)
	if not rcon_safe():
		return await _open_unlocked(tree, port, password, host, relay)
	var ticket := await _acquire_turn()
	var ok := await _open_unlocked(tree, port, password, host, relay)
	_release_turn(ticket)
	return ok


func ensure_open(tree: SceneTree) -> bool:
	if is_open():
		return true
	if not rcon_safe() or not _has_target:
		return false
	var ticket := await _acquire_turn()
	var ok := await _ensure_open_unlocked(tree)
	_release_turn(ticket)
	return ok


func _ensure_open_unlocked(tree: SceneTree) -> bool:
	if is_open():
		return true
	if not _has_target:
		error = "RCON not connected"
		return false
	return await _open_unlocked(tree, _port, _password, _host, _relay)


func _open_unlocked(tree: SceneTree, port: int, password: String, host := "127.0.0.1", relay := false) -> bool:
	close()
	var where := "%s:%d" % [host, port] if relay else "port %d" % port
	if _tcp.connect_to_host(host, port) != OK:
		error = "Can't connect to RCON on %s" % where
		return false
	var started := Time.get_ticks_msec()
	while true:
		_tcp.poll()
		var status := _tcp.get_status()
		if status == StreamPeerTCP.STATUS_CONNECTED:
			break
		if status == StreamPeerTCP.STATUS_ERROR or status == StreamPeerTCP.STATUS_NONE or Time.get_ticks_msec() - started > TIMEOUT_MSEC:
			error = "RCON on %s doesn't answer" % where
			close()
			return false
		await tree.process_frame
	if relay and not await _through_relay(tree, where):
		close()
		return false
	if not _send(1, AUTH, password):
		close()
		return false
	while true:
		var packet: Array = await _read(tree)
		if packet.is_empty():
			if error == "":
				error = "RCON login timed out"
			close()
			return false
		if int(packet[1]) == AUTH_RESPONSE:
			if int(packet[0]) == -1:
				error = "RCON password rejected"
				close()
				return false
			error = ""
			return true
	return false


## Runs a console command; its reply ("" if none came in time, or on error). A long command
## (making ground, building the performance test's base) can wait longer than TIMEOUT_MSEC.
func run(tree: SceneTree, command: String, timeout_msec := TIMEOUT_MSEC) -> String:
	if not rcon_safe():
		last_ok = false
		if not is_open():
			error = "RCON not connected"
			return ""
		return await _run_unlocked(tree, command, timeout_msec)
	var ticket := await _acquire_turn()
	var ok := false
	var reply := ""
	if await _ensure_open_unlocked(tree):
		_drain_unlocked()
		if await _ensure_open_unlocked(tree):
			reply = await _run_unlocked(tree, command, timeout_msec)
			ok = last_ok
	last_ok = ok
	_release_turn(ticket)
	return reply


func _run_unlocked(tree: SceneTree, command: String, timeout_msec: int) -> String:
	last_ok = false
	_next_id += 1
	var id := _next_id
	if not _send(id, EXEC, command):
		return ""
	var deadline := Time.get_ticks_msec() + timeout_msec
	while true:
		var remaining := maxi(1, deadline - Time.get_ticks_msec()) if rcon_safe() else timeout_msec
		var packet: Array = await _read(tree, remaining)
		if packet.is_empty():
			return ""
		if int(packet[0]) == id:
			last_ok = true
			error = ""
			return str(packet[2])
		if rcon_safe() and Time.get_ticks_msec() >= deadline:
			error = "RCON timed out"
			close()
			return ""
	return ""


## Reads and discards complete idle packets while no request owns the stream.
func drain_idle() -> void:
	if not rcon_safe() or _busy or not is_open():
		return
	if _tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		return
	_drain_unlocked()


func _drain_unlocked() -> void:
	if not _poll_into_buffer():
		return
	while true:
		var res := _try_pop_packet()
		if bool(res.get("ok", false)):
			_buffer = _buffer.slice(int(res.get("consumed", 0)))
			continue
		if res.has("error"):
			error = str(res.get("error", ""))
			close()
		break


func _acquire_turn() -> int:
	var ticket := _next_ticket
	_next_ticket += 1
	_queue.append(ticket)
	while _busy or (not _queue.is_empty() and int(_queue[0]) != ticket):
		await _queue_advanced
	_busy = true
	return ticket


func _release_turn(ticket: int) -> void:
	var idx := _queue.find(ticket)
	if idx >= 0:
		_queue.remove_at(idx)
	_busy = false
	Callable(self, "_emit_queue_advanced").call_deferred()


func _emit_queue_advanced() -> void:
	_queue_advanced.emit()


func close() -> void:
	_tcp.disconnect_from_host()
	_buffer = PackedByteArray()


## Asks the relay for the server's RCON and waits for its answer: true once the pipe is open.
func _through_relay(tree: SceneTree, where: String) -> bool:
	_tcp.put_data(RELAY_RCON.to_ascii_buffer())
	var started := Time.get_ticks_msec()
	while Time.get_ticks_msec() - started < TIMEOUT_MSEC:
		_tcp.poll()
		if _tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			break
		var available := _tcp.get_available_bytes()
		if available > 0:
			var got: Array = _tcp.get_partial_data(available)
			if int(got[0]) == OK:
				_buffer.append_array(got[1])
		var nat := _native()
		if nat != null:
			var res: Dictionary = nat.call("rcon_parse_relay_header", _buffer)
			var st: String = str(res.get("state", ""))
			if st == "ok":
				_buffer = _buffer.slice(int(res.get("consumed", 4)))
				return true
			if st == "refused":
				error = "The relay at %s: %s" % [where, str(res.get("reason", ""))]
				return false
			if st == "not_relay":
				error = "%s isn't a Zenith relay" % where
				return false
		elif _buffer.size() >= 4:
			var said := _buffer.slice(0, 4).get_string_from_ascii()
			if said == RELAY_RCON:
				_buffer = _buffer.slice(4)
				return true
			if said != RELAY_REFUSED:
				error = "%s isn't a Zenith relay" % where
				return false
			if _buffer.size() >= 8:
				var size := (_buffer[4] << 24) | (_buffer[5] << 16) | (_buffer[6] << 8) | _buffer[7]
				if _buffer.size() >= 8 + size:
					error = "The relay at %s: %s" % [where, _buffer.slice(8, 8 + size).get_string_from_utf8()]
					return false
		await tree.process_frame
	error = "The relay at %s doesn't answer for RCON" % where
	return false


func _send(id: int, kind: int, body: String) -> bool:
	var bytes := PackedByteArray()
	var nat := _native()
	if nat != null:
		var v: Variant = nat.call("rcon_encode_packet", id, kind, body)
		if v is PackedByteArray:
			bytes = v
	else:
		var payload := StreamPeerBuffer.new()
		payload.put_32(id)
		payload.put_32(kind)
		payload.put_data(body.to_utf8_buffer())
		payload.put_u8(0)
		payload.put_u8(0)
		var packet := StreamPeerBuffer.new()
		packet.put_32(payload.data_array.size())
		packet.put_data(payload.data_array)
		bytes = packet.data_array
	if bytes.is_empty():
		if rcon_safe():
			error = "RCON packet too large"
		return false
	var err := _tcp.put_data(bytes)
	if err != OK:
		if rcon_safe():
			error = "RCON send failed (%d)" % err
			close()
		return false
	return true


func _poll_into_buffer() -> bool:
	_tcp.poll()
	if _tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		if rcon_safe():
			if error == "":
				error = "RCON disconnected"
			close()
		return false
	var available := _tcp.get_available_bytes()
	if available > 0:
		var got: Array = _tcp.get_partial_data(available)
		if int(got[0]) == OK:
			_buffer.append_array(got[1])
		else:
			if rcon_safe():
				error = "RCON socket read failed"
				close()
			return false
	return true


func _try_pop_packet() -> Dictionary:
	var nat := _native()
	if nat != null:
		var v: Variant = nat.call("rcon_try_pop_packet", _buffer)
		return v if v is Dictionary else {"ok": false, "error": "RCON native decode error"}
	if _buffer.size() < 4:
		return {"ok": false}
	var size := _buffer.decode_s32(0)
	if size < 10 or size > MAX_PACKET_BYTES:
		return {"ok": false, "error": "Invalid RCON packet size"}
	if _buffer.size() < 4 + size:
		return {"ok": false}
	var id := _buffer.decode_s32(4)
	var kind := _buffer.decode_s32(8)
	var body := _buffer.slice(12, 4 + size - 2).get_string_from_utf8()
	return {"ok": true, "id": id, "kind": kind, "body": body, "consumed": 4 + size}


## The next packet as [id, type, body], or [] after the timeout or when the connection drops.
func _read(tree: SceneTree, timeout_msec := TIMEOUT_MSEC) -> Array:
	var started := Time.get_ticks_msec()
	while Time.get_ticks_msec() - started < timeout_msec:
		if not _poll_into_buffer():
			return []
		var res := _try_pop_packet()
		if bool(res.get("ok", false)):
			_buffer = _buffer.slice(int(res.get("consumed", 0)))
			return [int(res.get("id", 0)), int(res.get("kind", 0)), str(res.get("body", ""))]
		if res.has("error"):
			error = str(res.get("error", ""))
			if rcon_safe():
				close()
			return []
		await tree.process_frame
	if rcon_safe():
		if error == "":
			error = "RCON timed out"
		close()
	return []
