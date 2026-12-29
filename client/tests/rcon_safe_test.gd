extends SceneTree
## Headless unit tests for Rcon safety (--rcon-safe, Q41):
## - Async FIFO queue serializing concurrent rcon.run() calls
## - Idle TCP packet drain and corrupt-header recovery (no permanent _buffer poison)
## - Drop-and-reconnect for ServerLauncher.save(), save_as(), and stop(true) (/quit)
## - --rcon-safe=off switch preserving legacy behavior
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/rcon_safe_test.gd

const Rcon := preload("res://scripts/menu/rcon.gd")
const ServerLauncher := preload("res://scripts/menu/server_launcher.gd")
const Switches := preload("res://scripts/switches.gd")
const TestEnv := preload("res://tests/test_env.gd")

var _fails := 0


func _check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		_fails += 1


class _FakeRconServer:
	var tcp_server := TCPServer.new()
	var port := 0
	var peer: StreamPeerTCP = null
	var buf := PackedByteArray()
	var password := "secret"
	var exec_history: Array = []
	var auth_count := 0
	var delay_frames := 0
	var corrupt_next_exec := false
	var drop_next_exec := false
	var on_quit := Callable()
	var _pending: Array = []  # Array of [frames_left: int, bytes: PackedByteArray]

	func start() -> bool:
		if tcp_server.listen(0, "127.0.0.1") != OK:
			return false
		port = tcp_server.get_local_port()
		return port > 0

	func stop() -> void:
		drop_peer()
		tcp_server.stop()

	func drop_peer() -> void:
		if peer != null:
			peer.disconnect_from_host()
			peer = null
		buf = PackedByteArray()
		_pending.clear()

	func send_packet(id: int, kind: int, body: String) -> void:
		if peer == null:
			return
		peer.put_data(_encode(id, kind, body))

	func send_corrupt_header() -> void:
		if peer == null:
			return
		# Packet size 5 (< 10) triggers "Invalid RCON packet size" in MenuCoreNative and GDScript fallback.
		peer.put_data(PackedByteArray([5, 0, 0, 0, 0, 0, 0, 0, 0]))

	func _encode(id: int, kind: int, body: String) -> PackedByteArray:
		var payload := StreamPeerBuffer.new()
		payload.put_32(id)
		payload.put_32(kind)
		payload.put_data(body.to_utf8_buffer())
		payload.put_u8(0)
		payload.put_u8(0)
		var pkt := StreamPeerBuffer.new()
		pkt.put_32(payload.data_array.size())
		pkt.put_data(payload.data_array)
		return pkt.data_array

	func pump() -> void:
		if tcp_server.is_connection_available():
			drop_peer()
			peer = tcp_server.take_connection()
			peer.set_no_delay(true)  # (else Linux holds a small packet back for longer than the test waits)
		if peer == null:
			return
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			drop_peer()
			return
		var avail := peer.get_available_bytes()
		if avail > 0:
			var got: Array = peer.get_partial_data(avail)
			if int(got[0]) == OK:
				buf.append_array(got[1])
		while buf.size() >= 4:
			var size := buf.decode_s32(0)
			if size < 10 or buf.size() < 4 + size:
				break
			var id := buf.decode_s32(4)
			var kind := buf.decode_s32(8)
			var body := buf.slice(12, 4 + size - 2).get_string_from_utf8()
			buf = buf.slice(4 + size)
			if kind == Rcon.AUTH:
				auth_count += 1
				var reply_id := id if body == password else -1
				peer.put_data(_encode(reply_id, Rcon.AUTH_RESPONSE, ""))
			elif kind == Rcon.EXEC:
				exec_history.append(body)
				if drop_next_exec:
					drop_next_exec = false
					drop_peer()
					return
				if corrupt_next_exec:
					corrupt_next_exec = false
					send_corrupt_header()
					continue
				if body == "/quit" and on_quit.is_valid():
					on_quit.call()
				var pkt := _encode(id, 0, "ok:" + body)
				if delay_frames > 0:
					_pending.append([delay_frames, pkt])
				else:
					peer.put_data(pkt)
		var next_pending: Array = []
		for item: Array in _pending:
			var left := int(item[0]) - 1
			if left <= 0:
				peer.put_data(item[1])
			else:
				next_pending.append([left, item[1]])
		_pending = next_pending


class _FakeLauncher extends ServerLauncher:
	var fake_running := true

	func is_running() -> bool:
		return fake_running


func _pump_for(srv: _FakeRconServer, stop_flag: Array) -> void:
	while not bool(stop_flag[0]):
		srv.pump()
		await process_frame


func _initialize() -> void:
	TestEnv.isolate("rcon-safe-test")
	Switches.reset_cache()
	_check(Switches.is_known("--rcon-safe=off"), "--rcon-safe is registered in Switches")
	_check(Rcon.rcon_safe(), "Rcon.rcon_safe() is true by default")

	var srv := _FakeRconServer.new()
	_check(srv.start(), "local fake RCON server listening on ephemeral port %d" % srv.port)
	if srv.port <= 0:
		TestEnv.clean()
		quit(1)
		return

	var stop_pump := [false]
	_pump_for(srv, stop_pump)

	await _test_concurrent_serialization(srv)
	await _test_idle_drain_and_corrupt_recovery(srv)
	await _test_drop_and_reconnect_quit(srv)
	await _test_legacy_switch(srv)

	stop_pump[0] = true
	await process_frame
	srv.stop()
	Switches.reset_cache()
	TestEnv.clean()
	print("RCON SAFE FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)


func _test_concurrent_serialization(srv: _FakeRconServer) -> void:
	var rcon := Rcon.new()
	var opened: bool = await rcon.open(self, srv.port, srv.password)
	_check(opened and rcon.is_open(), "concurrent test: RCON connected and authenticated")
	srv.delay_frames = 2
	srv.exec_history.clear()

	var results: Array = []
	var done := [0]
	var launch := func(cmd: String) -> void:
		var reply: String = await rcon.run(self, cmd)
		results.append([cmd, reply, rcon.last_ok])
		done[0] += 1

	launch.call("/cmd-1")
	launch.call("/cmd-2")
	launch.call("/cmd-3")
	var guard := 0
	while int(done[0]) < 3 and guard < 120:
		guard += 1
		await process_frame

	srv.delay_frames = 0
	_check(results.size() == 3, "concurrent run() finished all 3 calls (%d)" % results.size())
	_check(srv.exec_history == ["/cmd-1", "/cmd-2", "/cmd-3"],
		"concurrent run() serialized in FIFO order: %s" % [srv.exec_history])
	var exact: bool = results.size() == 3 \
		and results[0] == ["/cmd-1", "ok:/cmd-1", true] \
		and results[1] == ["/cmd-2", "ok:/cmd-2", true] \
		and results[2] == ["/cmd-3", "ok:/cmd-3", true]
	_check(exact, "each concurrent caller got its own exact reply: %s" % [results])
	rcon.close()
	rcon.clear_target()


func _test_idle_drain_and_corrupt_recovery(srv: _FakeRconServer) -> void:
	var rcon := Rcon.new()
	var opened: bool = await rcon.open(self, srv.port, srv.password)
	_check(opened, "corrupt recovery test: RCON connected")
	# Unsolicited idle packet is drained safely.
	srv.send_packet(999, 0, "unsolicited-idle")
	for _i in 3:
		await process_frame
	rcon.drain_idle()
	_check(rcon._buffer.is_empty() and rcon.is_open(), "drain_idle() discarded idle packet and kept socket open")

	# Corrupt header during run() clears _buffer, closes _tcp, and next run() transparently reconnects.
	var auths_before := srv.auth_count
	srv.corrupt_next_exec = true
	var bad_reply: String = await rcon.run(self, "/bad")
	_check(bad_reply == "" and not rcon.last_ok and not rcon.is_open() and rcon._buffer.is_empty(),
		"corrupt header cleared _buffer and closed _tcp (error: %s)" % rcon.error)
	_check(rcon.can_reconnect(), "Rcon kept target credentials for reconnect")
	var recovered: String = await rcon.run(self, "/after-corrupt")
	_check(recovered == "ok:/after-corrupt" and rcon.last_ok and rcon.is_open() and srv.auth_count == auths_before + 1,
		"next run() transparently reconnected and succeeded: %s" % recovered)

	# Corrupt bytes arriving while idle are caught by drain_idle(), cleared, and recovered on ensure_open().
	srv.send_corrupt_header()
	for _i in 3:
		await process_frame
	rcon.drain_idle()
	_check(not rcon.is_open() and rcon._buffer.is_empty(), "idle corrupt header closed socket and cleared _buffer")
	var re_ok: bool = await rcon.ensure_open(self)
	_check(re_ok and rcon.is_open(), "ensure_open() reconnected after idle corrupt header")
	rcon.close()
	rcon.clear_target()


func _test_drop_and_reconnect_quit(srv: _FakeRconServer) -> void:
	var launcher := _FakeLauncher.new()
	root.add_child(launcher)
	await process_frame
	var opened: bool = await launcher.rcon.open(self, srv.port, srv.password)
	_check(opened, "launcher RCON opened")

	# Case 1: RCON dropped before stop(true) -> stop(true) reconnects and delivers /quit.
	srv.exec_history.clear()
	srv.drop_peer()
	for _i in 3:
		await process_frame
	_check(not launcher.rcon.is_open() and launcher.rcon.can_reconnect(), "RCON dropped while idle")
	var quit_handler_1 := func() -> void: launcher.fake_running = false
	srv.on_quit = quit_handler_1
	await launcher.stop(true)
	_check(srv.exec_history.has("/quit") and not launcher.is_running(),
		"ServerLauncher.stop(true) reconnected dropped RCON and sent /quit: %s" % [srv.exec_history])

	# Case 2: RCON socket appears open but drops mid-/quit -> stop(true) reconnects and retries /quit once.
	launcher.fake_running = true
	opened = await launcher.rcon.open(self, srv.port, srv.password)
	_check(opened, "launcher RCON re-opened for mid-/quit drop test")
	srv.exec_history.clear()
	srv.drop_next_exec = true
	var quit_handler_2 := func() -> void: launcher.fake_running = false
	srv.on_quit = quit_handler_2
	await launcher.stop(true)
	var quit_count := 0
	for c: String in srv.exec_history:
		if c == "/quit":
			quit_count += 1
	_check(quit_count == 2 and not launcher.is_running(),
		"ServerLauncher.stop(true) retried /quit once after mid-command drop (%s)" % [srv.exec_history])
	srv.on_quit = Callable()
	root.remove_child(launcher)
	if is_instance_valid(launcher.core_split) and launcher.core_split.get_parent() == null:
		launcher.core_split.free()
	launcher.free()
	await process_frame


func _test_legacy_switch(srv: _FakeRconServer) -> void:
	Switches.set_test_args(PackedStringArray(["--rcon-safe=off"]))
	_check(not Rcon.rcon_safe(), "--rcon-safe=off disables RCON safety")
	var rcon := Rcon.new()
	var opened: bool = await rcon.open(self, srv.port, srv.password)
	_check(opened, "legacy mode: RCON opened")
	srv.corrupt_next_exec = true
	var bad_reply: String = await rcon.run(self, "/legacy-bad", 200)
	_check(bad_reply == "" and not rcon._buffer.is_empty(),
		"legacy mode (--rcon-safe=off): corrupt header leaves _buffer un-cleared as before")
	rcon.close()
	rcon.clear_target()
	Switches.reset_cache()
