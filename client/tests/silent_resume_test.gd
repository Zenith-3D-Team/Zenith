extends Node
## Regression tests for keeping the world across a brief game standstill (--silent-resume):
## 1) Standing still 8 s: connection_lost fires at 5 s, hello keeps w=1, continuing dg resumes
##    with welcomes staying 1, world_ready returning without `ready`, and no duplicate snapshot.
## 2) Standing still 30 s with lost reliable packets: resumes and recovers via NACK.
## 3) Older save loaded (dg resets to 1, older tick): falls back to w=0 and starts over.
## 4) Save from a longer session loaded (higher tick/r, dg resets to 1; and large dg/r jumps):
##    falls back to w=0 and starts over.
## 5) Game closed and started again (fresh welcome): starts over cleanly (welcomes 1 -> 2).
## 6) Another player's world (welcome with new sid/wid): starts over and updates save_id/cache_id.
## 7) Through the relay (via_relay=true): always falls back to w=0 and starts over on timeout.
## 8) Without datagram numbers (never numbered, or unnumbered after silence): falls back to w=0.
## 9) Binary frames (KIND_DG): continuing dg resumes, reset dg rejects.
## 10) Add-on link recovery (AddonHost + Bridge autoload): link_changed false -> true,
##     api.game.available(), mod(), and send() recover without a second welcome.
## 11) Status line / "Lost connection" behavior: world_ready false at 5 s, true on resume.
## 12) Switch for the old way (--silent-resume=off): always asks w=0 on timeout.
## 13) Silence before world_ready (mid-handshake): falls back to w=0.

const BridgeScript := preload("res://scripts/net/bridge.gd")
const AddonHost := preload("res://scripts/addons/addon_host.gd")
const WireDecode := preload("res://scripts/net/wire_decode.gd")
const TestEnv := preload("res://tests/test_env.gd")

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	TestEnv.isolate("silent_resume_test")
	var cap_was: Variant = Bridge.capture
	Bridge.capture = []

	if "--verify-off" in OS.get_cmdline_user_args():
		_test_cli_off_flag()
		Bridge.capture = cap_was
		TestEnv.clean()
		await get_tree().process_frame
		print("silent_resume_test (--verify-off): %d passed, %d failed" % [passes, fails])
		print("FAILS: %d" % fails)
		get_tree().quit(1 if fails > 0 else 0)
		return

	_test_standstill_8s()
	_test_standstill_30s_nack()
	_test_older_save_loaded()
	_test_longer_session_save_loaded()
	_test_game_restarted()
	_test_another_players_world()
	_test_relay_starts_over()
	_test_without_numbers()
	_test_binary_dg_frames()
	await _test_addon_link_recovery()
	_test_old_way_switch()
	_test_silence_before_world_ready()
	_test_receive_path_and_repeated_standstill()
	await _test_live_udp_threads_roundtrip()
	_test_tick_upper_bound()
	_test_loss_before_silence(true)
	_test_loss_before_silence(false)
	_test_off_leaves_the_rest()
	_test_loss_books_dropped(true)
	_test_loss_books_dropped(false)

	Bridge.disconnect_from()
	Bridge.capture = cap_was
	TestEnv.clean()
	await get_tree().process_frame
	print("silent_resume_test: %d passed, %d failed" % [passes, fails])
	print("FAILS: %d" % fails)
	get_tree().quit(1 if fails > 0 else 0)


func _make_bridge() -> Node:
	var b: Node = BridgeScript.new()
	add_child(b)
	b.capture = []
	b.priority_queue = true
	b.coalesce_updates = true
	b.nack_enabled = true
	b.reliable_reorder = true
	b.resync_guard = true
	b.belt_messages_first = true
	return b


func _make_datagram_bytes(msgs: Array, dg_n: int = -1, dg_k: int = 100) -> PackedByteArray:
	var lines: PackedStringArray = PackedStringArray()
	for m: Dictionary in msgs:
		lines.append(JSON.stringify(m))
	var payload := "\n".join(lines)
	if dg_n >= 0:
		payload += "\n" + JSON.stringify({"t": "dg", "n": dg_n, "k": dg_k, "b": payload.length()})
	return payload.to_utf8_buffer()


func _make_binary_datagram(msgs: Array, dg_n: int, dg_k: int) -> PackedByteArray:
	var out := PackedByteArray([WireDecode.WIRE_MAGIC, WireDecode.WIRE_VERSION])
	var raw_len := 2
	for m: Dictionary in msgs:
		var body := JSON.stringify(m).to_utf8_buffer()
		var hdr := PackedByteArray()
		hdr.resize(6)
		hdr[0] = WireDecode.KIND_JSON
		hdr[1] = 0
		hdr.encode_u32(2, body.size())
		out.append_array(hdr)
		out.append_array(body)
		raw_len += 6 + body.size()
	if dg_n >= 0:
		var dg_frame := PackedByteArray()
		dg_frame.resize(18)
		dg_frame[0] = WireDecode.KIND_DG
		dg_frame[1] = 0
		dg_frame.encode_u32(2, 12)
		dg_frame.encode_u32(6, dg_n)
		dg_frame.encode_u32(10, dg_k)
		dg_frame.encode_u32(14, raw_len)
		out.append_array(dg_frame)
	return out


func _deliver(b: Node, packet: PackedByteArray) -> void:
	var entry: Array = b._parse_entry(null, null, packet, Time.get_ticks_usec())
	b._route_entry(entry)
	b._drain()


func _join_world(b: Node, sid: String = "save-100", wid: String = "world-100", tick: int = 1000, numbered: bool = true) -> void:
	var welcome := {"t": "welcome", "r": 1, "v": 1, "k": tick, "sid": sid, "wid": wid, "ext": 1,
		"mods": {"companion-mod": "1.2.3"}}
	var ready := {"t": "ready", "r": 2, "k": tick + 1}
	var chunk := {"t": "chunk", "r": 3, "k": tick + 2, "cx": 0, "cy": 0, "parts": 1, "tiles": []}
	var me := {"t": "me", "k": tick + 10, "x": 0, "y": 0}
	_deliver(b, _make_datagram_bytes([welcome], 1 if numbered else -1, tick))
	_deliver(b, _make_datagram_bytes([ready, chunk], 2 if numbered else -1, tick + 2))
	_deliver(b, _make_datagram_bytes([me], 3 if numbered else -1, tick + 10))


func _captured_cmds(b: Node, kind: String = "") -> Array:
	var out: Array = []
	var cap: Array = b.capture
	for raw: Variant in cap:
		var parsed: Variant = JSON.parse_string(str(raw))
		if parsed is Dictionary:
			var d: Dictionary = parsed
			if kind == "" or str(d.get("t", "")) == kind:
				out.append(d)
	return out


func _simulate_silence(b: Node, silence_msec: int) -> void:
	b._last_packet_msec = Time.get_ticks_msec() - silence_msec
	b._check_timeout()


func _test_standstill_8s() -> void:
	var b := _make_bridge()
	var counts := {"welcomes": 0, "lost": 0, "resumed": 0, "chunks": 0, "me": 0}
	b.welcomed.connect(func(_m: Dictionary) -> void: counts["welcomes"] += 1)
	b.connection_lost.connect(func() -> void: counts["lost"] += 1)
	if b.has_signal("connection_resumed"):
		b.connect("connection_resumed", func() -> void: counts["resumed"] += 1)
	b.message_received.connect(func(m: Dictionary) -> void:
		var mt := str(m.get("t", ""))
		if mt == "chunk":
			counts["chunks"] += 1
		elif mt == "me":
			counts["me"] += 1
	)

	_join_world(b, "save-100", "world-100", 1000, true)
	check(b.connected and b.world_ready and counts["welcomes"] == 1 and counts["chunks"] == 1,
		"8s standstill: initial join ready (welcomes=%d chunks=%d)" % [counts["welcomes"], counts["chunks"]])

	b.capture.clear()
	_simulate_silence(b, 8000)
	check(counts["lost"] == 1, "8s standstill: connection_lost emitted after 5 s silence")
	check(not b.connected and not b.world_ready,
		"8s standstill: connected and world_ready false during silence (status line shows)")

	b._send_hello()
	var hellos := _captured_cmds(b, "hello")
	check(not hellos.is_empty() and int((hellos[-1] as Dictionary).get("w", -1)) == 1,
		"8s standstill: hello keeps w=1 during silence (got %s)" % [hellos])

	# Game unfreezes: next datagram carries on at dg=4, k=1011, r=4 (no welcome, no ready, no second chunk).
	b.capture.clear()
	var next_pkt := _make_datagram_bytes([
		{"t": "me", "k": 1011, "x": 256, "y": 0},
		{"t": "add", "r": 4, "k": 1011, "e": [1, 1, 256, 0, 0]},
	], 4, 1011)
	_deliver(b, next_pkt)

	check(counts["welcomes"] == 1, "8s standstill: welcomes stays 1 (got %d)" % counts["welcomes"])
	check(counts["chunks"] == 1, "8s standstill: no snapshot twice (chunks=%d)" % counts["chunks"])
	check(b.connected and b.world_ready, "8s standstill: connected and world_ready return without ready")
	check(counts["resumed"] == 1, "8s standstill: connection_resumed emitted once (got %d)" % counts["resumed"])
	check(counts["me"] == 2, "8s standstill: post-silence messages handled normally (me=%d)" % counts["me"])
	check(b._expected_r == 5, "8s standstill: reliable sequence advances cleanly (expected_r=%d)" % b._expected_r)
	var post_hellos := _captured_cmds(b, "hello")
	check(post_hellos.is_empty(), "8s standstill: no w=0 hello sent on resume (got %s)" % [post_hellos])
	b.queue_free()


func _test_standstill_30s_nack() -> void:
	var b := _make_bridge()
	var counts := {"welcomes": 0, "lost": 0, "resumed": 0}
	var order: Array = []
	b.welcomed.connect(func(_m: Dictionary) -> void: counts["welcomes"] += 1)
	b.connection_lost.connect(func() -> void: counts["lost"] += 1)
	if b.has_signal("connection_resumed"):
		b.connect("connection_resumed", func() -> void: counts["resumed"] += 1)
	b.message_received.connect(func(m: Dictionary) -> void:
		if m.has("r"):
			order.append(int(m["r"]))
	)

	_join_world(b, "save-30", "world-30", 5000, true)
	order.clear()
	b.capture.clear()
	_simulate_silence(b, 30000)
	check(counts["lost"] == 1 and not b.connected and not b.world_ready,
		"30s standstill: connection_lost fires and state clears")
	b._send_hello()
	var hellos := _captured_cmds(b, "hello")
	check(not hellos.is_empty() and int((hellos[-1] as Dictionary).get("w", -1)) == 1,
		"30s standstill: hello keeps w=1 after 30 s")

	# Two datagrams (dg=4,5 with r=4,5) were dropped right as the game unfroze; dg=6 arrives with r=6.
	b.capture.clear()
	_deliver(b, _make_datagram_bytes([{"t": "add", "r": 6, "k": 5020, "e": [6, 1, 0, 0, 0]}], 6, 5020))
	check(counts["welcomes"] == 1 and b.connected and b.world_ready and counts["resumed"] == 1,
		"30s standstill: resumes cleanly with welcomes=1 and world_ready=true")
	var nacks := _captured_cmds(b, "nack")
	check(not nacks.is_empty() and (nacks[0] as Dictionary).get("r") == [4.0, 5.0] or (not nacks.is_empty() and (nacks[0] as Dictionary).get("r") == [4, 5]),
		"30s standstill: lost reliable packets recovered via NACK (nacks=%s)" % [nacks])

	# Retransmits for r=4 and r=5 arrive: r=4,5,6 are delivered in order.
	_deliver(b, _make_datagram_bytes([
		{"t": "add", "r": 4, "k": 5021, "e": [4, 1, 0, 0, 0]},
		{"t": "add", "r": 5, "k": 5021, "e": [5, 1, 0, 0, 0]},
	], 7, 5021))
	check(order == [4, 5, 6], "30s standstill: NACK retransmits deliver 4,5,6 in order (got %s)" % [order])
	b.queue_free()


func _test_older_save_loaded() -> void:
	var b := _make_bridge()
	var welcomes := [0]
	var resumed := [0]
	b.welcomed.connect(func(_m: Dictionary) -> void: welcomes[0] += 1)
	if b.has_signal("connection_resumed"):
		b.connect("connection_resumed", func() -> void: resumed[0] += 1)

	_join_world(b, "save-old", "world-old", 10000, true)
	_simulate_silence(b, 8000)
	b.capture.clear()

	# Older save loaded: mod reloaded (dg=1 < _dg_expected=4) AND tick is older (k=2000 < 10010).
	_deliver(b, _make_datagram_bytes([{"t": "me", "k": 2000, "x": 0, "y": 0}], 1, 2000))
	var hellos := _captured_cmds(b, "hello")
	check(not b.connected and not b.world_ready and resumed[0] == 0,
		"older save loaded: does not resume (connected=%s world_ready=%s resumed=%d)" % [b.connected, b.world_ready, resumed[0]])
	check(not hellos.is_empty() and int((hellos[-1] as Dictionary).get("w", -1)) == 0,
		"older save loaded: immediately sends hello with w=0 (hellos=%s)" % [hellos])

	# Bridge responds with a fresh welcome + ready.
	_deliver(b, _make_datagram_bytes([{"t": "welcome", "r": 1, "v": 1, "k": 2001, "sid": "save-old"}], 2, 2001))
	_deliver(b, _make_datagram_bytes([{"t": "ready", "r": 2, "k": 2002}], 3, 2002))
	check(welcomes[0] == 2 and b.connected and b.world_ready,
		"older save loaded: starts over cleanly with welcome #2 (welcomes=%d)" % welcomes[0])
	b.queue_free()


func _test_longer_session_save_loaded() -> void:
	# 4a: Realistic Factorio load of a save from a LONGER session (higher tick and r, dg resets to 1).
	var b := _make_bridge()
	var welcomes := [0]
	var resumed := [0]
	b.welcomed.connect(func(_m: Dictionary) -> void: welcomes[0] += 1)
	if b.has_signal("connection_resumed"):
		b.connect("connection_resumed", func() -> void: resumed[0] += 1)

	_join_world(b, "save-long", "world-long", 2000, true)
	_simulate_silence(b, 8000)
	b.capture.clear()

	_deliver(b, _make_datagram_bytes([
		{"t": "me", "k": 50000, "x": 100, "y": 0},
		{"t": "add", "r": 501, "k": 50000, "e": [99, 1, 0, 0, 0]},
	], 1, 50000))
	var hellos := _captured_cmds(b, "hello")
	check(not b.connected and not b.world_ready and resumed[0] == 0,
		"longer session save (dg=1, higher k/r): does not resume")
	check(not hellos.is_empty() and int((hellos[-1] as Dictionary).get("w", -1)) == 0,
		"longer session save (dg=1, higher k/r): sends hello with w=0")
	_deliver(b, _make_datagram_bytes([{"t": "welcome", "r": 1, "v": 1, "k": 50001, "sid": "save-long"}], 2, 50001))
	check(welcomes[0] == 2 and b.connected and not b.world_ready,
		"longer session save (dg=1): starts over with welcome #2")
	b.queue_free()

	# 4b: Even if dg numbers also jumped far ahead (past NACK window), reject and send w=0.
	var b2 := _make_bridge()
	var resumed2 := [0]
	if b2.has_signal("connection_resumed"):
		b2.connect("connection_resumed", func() -> void: resumed2[0] += 1)
	_join_world(b2, "save-long2", "world-long2", 2000, true)
	_simulate_silence(b2, 8000)
	b2.capture.clear()
	_deliver(b2, _make_datagram_bytes([{"t": "me", "k": 50000, "x": 0, "y": 0}], 250, 50000))
	var hellos2 := _captured_cmds(b2, "hello")
	check(not b2.connected and not b2.world_ready and resumed2[0] == 0,
		"longer session save (huge dg jump): does not resume")
	check(not hellos2.is_empty() and int((hellos2[-1] as Dictionary).get("w", -1)) == 0,
		"longer session save (huge dg jump): sends hello with w=0")
	b2.queue_free()

	# 4c: Continuing dg, higher k, but reliable r jumped past NACK_MAX_GAP -> reject and send w=0.
	var b3 := _make_bridge()
	var resumed3 := [0]
	if b3.has_signal("connection_resumed"):
		b3.connect("connection_resumed", func() -> void: resumed3[0] += 1)
	_join_world(b3, "save-long3", "world-long3", 2000, true)
	_simulate_silence(b3, 8000)
	b3.capture.clear()
	_deliver(b3, _make_datagram_bytes([{"t": "add", "r": 501, "k": 50000, "e": [1, 1, 0, 0, 0]}], 4, 50000))
	var hellos3 := _captured_cmds(b3, "hello")
	check(not b3.connected and not b3.world_ready and resumed3[0] == 0,
		"longer session save (huge r jump): does not resume")
	check(not hellos3.is_empty() and int((hellos3[-1] as Dictionary).get("w", -1)) == 0,
		"longer session save (huge r jump): sends hello with w=0")
	b3.queue_free()


func _test_game_restarted() -> void:
	var b := _make_bridge()
	var welcomes := [0]
	var resumed := [0]
	b.welcomed.connect(func(_m: Dictionary) -> void: welcomes[0] += 1)
	if b.has_signal("connection_resumed"):
		b.connect("connection_resumed", func() -> void: resumed[0] += 1)

	_join_world(b, "save-r1", "world-r1", 3000, true)
	_simulate_silence(b, 8000)

	# Restarted game doesn't recognize client -> immediately sends a fresh welcome (dg=1, r=1).
	_deliver(b, _make_datagram_bytes([{"t": "welcome", "r": 1, "v": 1, "k": 100, "sid": "save-r2", "wid": "world-r2"}], 1, 100))
	check(welcomes[0] == 2 and resumed[0] == 0 and b.connected and not b.world_ready,
		"game restarted: fresh welcome starts over (welcomes=%d resumed=%d)" % [welcomes[0], resumed[0]])
	_deliver(b, _make_datagram_bytes([{"t": "ready", "r": 2, "k": 101}], 2, 101))
	check(b.world_ready, "game restarted: ready completes new handshake")
	b.queue_free()


func _test_another_players_world() -> void:
	var b := _make_bridge()
	var welcomes := [0]
	b.welcomed.connect(func(_m: Dictionary) -> void: welcomes[0] += 1)

	_join_world(b, "my-save", "my-world", 3000, true)
	check(b.save_id == "my-world" and b.cache_id == "my-save", "another player's world: initial ids set")
	_simulate_silence(b, 8000)

	# Another player's bridge responds to our hello with its own welcome.
	_deliver(b, _make_datagram_bytes([{"t": "welcome", "r": 1, "v": 1, "k": 9000, "sid": "other-save", "wid": "other-world"}], 1, 9000))
	check(welcomes[0] == 2 and b.save_id == "other-world" and b.cache_id == "other-save" and not b.world_ready,
		"another player's world: starts over with new ids (welcomes=%d sid=%s wid=%s)" % [welcomes[0], b.cache_id, b.save_id])
	b.queue_free()


func _test_relay_starts_over() -> void:
	var b := _make_bridge()
	var welcomes := [0]
	var resumed := [0]
	b.welcomed.connect(func(_m: Dictionary) -> void: welcomes[0] += 1)
	if b.has_signal("connection_resumed"):
		b.connect("connection_resumed", func() -> void: resumed[0] += 1)

	b.via_relay = true
	_join_world(b, "relay-save", "relay-world", 4000, true)
	b.capture.clear()
	_simulate_silence(b, 8000)
	b._send_hello()
	var hellos := _captured_cmds(b, "hello")
	check(not hellos.is_empty() and int((hellos[-1] as Dictionary).get("w", -1)) == 0,
		"relay: timeout sends w=0 immediately (hellos=%s)" % [hellos])

	# Even if a continuing datagram arrives before the welcome, relay must NOT silent-resume.
	_deliver(b, _make_datagram_bytes([{"t": "me", "k": 4011, "x": 0, "y": 0}], 4, 4011))
	check(not b.connected and not b.world_ready and resumed[0] == 0,
		"relay: does not silent-resume on continuing datagram")
	_deliver(b, _make_datagram_bytes([{"t": "welcome", "r": 1, "v": 1, "k": 4012, "sid": "relay-save"}], 5, 4012))
	check(welcomes[0] == 2 and b.connected and not b.world_ready,
		"relay: starts over on fresh welcome (welcomes=%d)" % welcomes[0])
	b.queue_free()


func _test_without_numbers() -> void:
	# 8a: Bridge never sent dg numbers -> timeout falls back to w=0 immediately.
	var b1 := _make_bridge()
	_join_world(b1, "unnum-1", "unnum-1", 1000, false)
	b1.capture.clear()
	_simulate_silence(b1, 8000)
	b1._send_hello()
	var h1 := _captured_cmds(b1, "hello")
	check(not h1.is_empty() and int((h1[-1] as Dictionary).get("w", -1)) == 0,
		"without numbers (never numbered): hello says w=0")
	b1.queue_free()

	# 8b: Numbered before silence, then unnumbered datagram arrives -> rejects and sends w=0.
	var b2 := _make_bridge()
	var resumed2 := [0]
	if b2.has_signal("connection_resumed"):
		b2.connect("connection_resumed", func() -> void: resumed2[0] += 1)
	_join_world(b2, "unnum-2", "unnum-2", 1000, true)
	_simulate_silence(b2, 8000)
	b2.capture.clear()
	_deliver(b2, _make_datagram_bytes([{"t": "me", "k": 1020, "x": 0, "y": 0}], -1, 1020))
	var h2 := _captured_cmds(b2, "hello")
	check(not b2.connected and not b2.world_ready and resumed2[0] == 0,
		"without numbers (unnumbered after silence): does not resume")
	check(not h2.is_empty() and int((h2[-1] as Dictionary).get("w", -1)) == 0,
		"without numbers (unnumbered after silence): sends hello with w=0")
	b2.queue_free()


func _test_binary_dg_frames() -> void:
	var b := _make_bridge()
	var welcomes := [0]
	var resumed := [0]
	b.welcomed.connect(func(_m: Dictionary) -> void: welcomes[0] += 1)
	if b.has_signal("connection_resumed"):
		b.connect("connection_resumed", func() -> void: resumed[0] += 1)

	_deliver(b, _make_binary_datagram([{"t": "welcome", "r": 1, "v": 1, "k": 500, "sid": "bin-1"}], 1, 500))
	_deliver(b, _make_binary_datagram([{"t": "ready", "r": 2, "k": 501}], 2, 501))
	_simulate_silence(b, 8000)
	_deliver(b, _make_binary_datagram([{"t": "me", "k": 502, "x": 0, "y": 0}], 3, 502))
	check(welcomes[0] == 1 and resumed[0] == 1 and b.connected and b.world_ready,
		"binary KIND_DG: continuing dg resumes without welcome (welcomes=%d resumed=%d)" % [welcomes[0], resumed[0]])

	# Second silence followed by binary dg=1 (loaded save): must reject and send w=0.
	_simulate_silence(b, 8000)
	b.capture.clear()
	_deliver(b, _make_binary_datagram([{"t": "me", "k": 900, "x": 0, "y": 0}], 1, 900))
	var h := _captured_cmds(b, "hello")
	check(not b.connected and not b.world_ready and resumed[0] == 1,
		"binary KIND_DG: reset dg=1 rejects resume")
	check(not h.is_empty() and int((h[-1] as Dictionary).get("w", -1)) == 0,
		"binary KIND_DG: reset dg=1 sends hello with w=0")
	b.queue_free()


func _test_addon_link_recovery() -> void:
	Bridge.disconnect_from()
	Bridge.capture = []
	Bridge.priority_queue = true
	Bridge.nack_enabled = true
	Bridge.resync_guard = true
	if Bridge.get("silent_resume") != null:
		Bridge.set("silent_resume", true)

	var host := AddonHost.new()
	host.autoload = false
	add_child(host)
	await get_tree().process_frame

	# Start a minimal test add-on via a fake manifest entry so we can watch api.game.link_changed and send().
	var tmp_dir := "user://silent_resume_addon"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(tmp_dir))
	var f_man := FileAccess.open(tmp_dir.path_join("addon.json"), FileAccess.WRITE)
	f_man.store_string(JSON.stringify({"id": "sr-test", "name": "SR Test", "version": "1.0.0", "api": 1.7, "entry": "entry.gd"}))
	f_man.close()
	var f_scr := FileAccess.open(tmp_dir.path_join("entry.gd"), FileAccess.WRITE)
	f_scr.store_string("extends Node\nvar api\nvar link_events: Array = []\nfunc addon_start(a):\n\tapi = a\n\tapi.game.open('companion-mod/ping')\n\tapi.game.link_changed.connect(func(on: bool): link_events.append(on))\n")
	f_scr.close()
	host.load_all([[ProjectSettings.globalize_path(tmp_dir), "command line"]])
	var m: Dictionary = host.find("sr-test")
	if not m.has("node"):
		host.set_enabled("sr-test", true)
		m = host.find("sr-test")
	check(m.has("node"), "addon link: test add-on started")
	var addon_node: Node = m.get("node")
	var addon_api: Variant = m.get("object")

	# Join through Bridge autoload with ext=1 and companion-mod.
	_join_world(Bridge, "addon-save", "addon-world", 2000, true)
	check(host.link_on() and host.game_mod("companion-mod") == "1.2.3",
		"addon link: active after initial welcome (link_on=%s mod=%s)" % [host.link_on(), host.game_mod("companion-mod")])
	check(addon_api != null and bool(addon_api.game.send("companion-mod/ping", {"seq": 1})),
		"addon link: api.game.send works before silence")

	# 8 s standstill -> connection_lost fires -> link drops!
	_simulate_silence(Bridge, 8000)
	check(not host.link_on() and host.game_mod("companion-mod") == "",
		"addon link: drops during 5 s silence (link_on=%s)" % host.link_on())
	check(addon_api != null and not bool(addon_api.game.send("companion-mod/ping", {"seq": 2})),
		"addon link: api.game.send returns false during silence")

	# Status line visibility matches factorio_ui.gd (`debug_overlay or not Bridge.world_ready`).
	var status_visible_during_silence: bool = not Bridge.world_ready
	check(status_visible_during_silence, "status line: visible while world_ready is false during silence")

	# Continuing datagram -> resumes WITHOUT a second welcome -> add-on link and status line recover!
	_deliver(Bridge, _make_datagram_bytes([{"t": "me", "k": 2011, "x": 0, "y": 0}], 4, 2011))
	check(Bridge.connected and Bridge.world_ready,
		"addon link: Bridge.world_ready returns without ready (status line hides again)")
	check(host.link_on(), "addon link: host.link_on() recovers after silent resume")
	check(host.game_mod("companion-mod") == "1.2.3",
		"addon link: host.game_mod() recovers after silent resume (got '%s')" % host.game_mod("companion-mod"))
	check(addon_api != null and bool(addon_api.game.send("companion-mod/ping", {"seq": 3})),
		"addon link: api.game.send() succeeds after silent resume")
	var events: Array = addon_node.get("link_events") if addon_node != null else []
	check(events == [true, false, true], "addon link: link_changed fired [true, false, true] (got %s)" % [events])

	host.queue_free()
	await get_tree().process_frame


func _test_old_way_switch() -> void:
	var b := _make_bridge()
	if b.get("silent_resume") != null:
		b.set("silent_resume", false)
	var welcomes := [0]
	var resumed := [0]
	b.welcomed.connect(func(_m: Dictionary) -> void: welcomes[0] += 1)
	if b.has_signal("connection_resumed"):
		b.connect("connection_resumed", func() -> void: resumed[0] += 1)

	_join_world(b, "old-way", "old-way", 1000, true)
	b.capture.clear()
	_simulate_silence(b, 8000)
	b._send_hello()
	var h := _captured_cmds(b, "hello")
	check(not h.is_empty() and int((h[-1] as Dictionary).get("w", -1)) == 0,
		"old-way switch (silent_resume=false): timeout immediately asks w=0")
	_deliver(b, _make_datagram_bytes([{"t": "me", "k": 1011, "x": 0, "y": 0}], 4, 1011))
	check(not b.connected and not b.world_ready and resumed[0] == 0,
		"old-way switch (silent_resume=false): does not silent-resume")
	b.queue_free()


func _test_cli_off_flag() -> void:
	var b := _make_bridge()
	check(b.get("silent_resume") == false,
		"--silent-resume=off CLI flag disables silent_resume (got %s)" % [b.get("silent_resume")])
	b.queue_free()


func _test_silence_before_world_ready() -> void:
	var b := _make_bridge()
	# Only welcome arrived (world_ready is still false): silence must fall back to w=0.
	_deliver(b, _make_datagram_bytes([{"t": "welcome", "r": 1, "v": 1, "k": 100, "sid": "mid-hs"}], 1, 100))
	check(b.connected and not b.world_ready, "mid-handshake: connected=true, world_ready=false")
	b.capture.clear()
	_simulate_silence(b, 8000)
	b._send_hello()
	var h := _captured_cmds(b, "hello")
	check(not h.is_empty() and int((h[-1] as Dictionary).get("w", -1)) == 0,
		"mid-handshake silence: falls back to w=0 (hellos=%s)" % [h])
	b.queue_free()


func _test_receive_path_and_repeated_standstill() -> void:
	var b := _make_bridge()
	var welcomes := [0]
	var resumed := [0]
	b.welcomed.connect(func(_m: Dictionary) -> void: welcomes[0] += 1)
	b.connection_resumed.connect(func() -> void: resumed[0] += 1)

	b.receive(_make_datagram_bytes([{"t": "welcome", "r": 1, "v": 1, "k": 200, "sid": "rx"}], 1, 200))
	b.receive(_make_datagram_bytes([{"t": "ready", "r": 2, "k": 201}], 2, 201))
	# Standstill #1 via receive()
	_simulate_silence(b, 8000)
	b.receive(_make_datagram_bytes([{"t": "me", "k": 205, "x": 0, "y": 0}], 3, 205))
	check(welcomes[0] == 1 and resumed[0] == 1 and b.connected and b.world_ready,
		"receive() standstill #1 resumes without welcome")
	# Standstill #2 via receive()
	_simulate_silence(b, 30000)
	b.receive(_make_datagram_bytes([{"t": "me", "k": 210, "x": 10, "y": 0}], 4, 210))
	check(welcomes[0] == 1 and resumed[0] == 2 and b.connected and b.world_ready,
		"receive() standstill #2 resumes cleanly a second time")
	# Loaded save via receive()
	_simulate_silence(b, 8000)
	b.capture.clear()
	b.receive(_make_datagram_bytes([{"t": "me", "k": 9000, "x": 0, "y": 0}], 1, 9000))
	var h := _captured_cmds(b, "hello")
	check(not b.connected and not b.world_ready and not h.is_empty() and int((h[-1] as Dictionary).get("w", -1)) == 0,
		"receive() loaded save rejects resume and sends w=0")
	b.queue_free()


func _test_live_udp_threads_roundtrip() -> void:
	# Exercises real connect_to(), _io_thread, _parse_thread, and _process() over localhost UDP.
	var fake := PacketPeerUDP.new()
	check(fake.bind(0, "127.0.0.1") == OK, "live UDP: fake bridge bound")
	var fake_port := fake.get_local_port()

	var b: Node = BridgeScript.new()
	add_child(b)
	var counts := {"welcomes": 0, "lost": 0, "resumed": 0, "chunks": 0}
	b.welcomed.connect(func(_m: Dictionary) -> void: counts["welcomes"] += 1)
	b.connection_lost.connect(func() -> void: counts["lost"] += 1)
	b.connection_resumed.connect(func() -> void: counts["resumed"] += 1)
	b.message_received.connect(func(m: Dictionary) -> void:
		if str(m.get("t", "")) == "chunk":
			counts["chunks"] += 1
	)
	b.connect_to("127.0.0.1", fake_port, 0)
	check(b.bind_error == OK, "live UDP: bridge connected to fake port %d" % fake_port)

	var client_port := 0
	var got_hello: Dictionary = {}
	for _i in 60:
		await get_tree().process_frame
		while fake.get_available_packet_count() > 0:
			var pkt := fake.get_packet()
			client_port = fake.get_packet_port()
			var parsed: Variant = JSON.parse_string(pkt.get_string_from_utf8())
			if parsed is Dictionary and str((parsed as Dictionary).get("t", "")) == "hello":
				got_hello = parsed
		if not got_hello.is_empty():
			break
	check(client_port > 0 and int(got_hello.get("w", -1)) == 0,
		"live UDP: initial hello arrived with w=0 (port=%d)" % client_port)

	fake.set_dest_address("127.0.0.1", client_port)
	var sent := Time.get_ticks_msec()
	fake.put_packet(_make_datagram_bytes([
		{"t": "welcome", "r": 1, "v": 1, "k": 1000, "sid": "udp-save", "wid": "udp-world"},
		{"t": "ready", "r": 2, "k": 1001},
		{"t": "chunk", "r": 3, "k": 1001, "cx": 0, "cy": 0, "parts": 1, "tiles": []},
	], 1, 1001))
	for _i in 60:
		await get_tree().process_frame
		if b.connected and b.world_ready and counts["chunks"] == 1:
			break
	check(b.connected and b.world_ready and counts["welcomes"] == 1 and counts["chunks"] == 1,
		"live UDP: initial world ready via real I/O + parse threads")
	# (What a long frame's silence check goes by: without it a waiting datagram counts for nothing.)
	check(b._arrived_msec >= sent, "live UDP: the I/O thread notes when a datagram came (%d, sent at %d)" % [b._arrived_msec, sent])

	# Drain any pending packets on fake bridge, then simulate 8 s standstill.
	while fake.get_available_packet_count() > 0:
		fake.get_packet()
	b._last_packet_msec = Time.get_ticks_msec() - 8000
	b._arrived_msec = b._last_packet_msec
	for _i in 20:
		await get_tree().process_frame
		if counts["lost"] == 1:
			break
	check(counts["lost"] == 1 and not b.connected and not b.world_ready,
		"live UDP: _process() fired connection_lost after 8 s silence")
	# Drain any pre-timeout hello, then trigger a post-timeout hello while connected == false.
	while fake.get_available_packet_count() > 0:
		fake.get_packet()
	b._hello_msec = -100000
	got_hello = {}
	for _i in 60:
		await get_tree().process_frame
		while fake.get_available_packet_count() > 0:
			var parsed: Variant = JSON.parse_string(fake.get_packet().get_string_from_utf8())
			if parsed is Dictionary and str((parsed as Dictionary).get("t", "")) == "hello":
				got_hello = parsed
		if not got_hello.is_empty():
			break
	check(int(got_hello.get("w", -1)) == 1,
		"live UDP: real UDP hello after connection_lost kept w=1 (got %s)" % [got_hello.get("w")])

	# Fake bridge resumes with continuing dg=2 -> real threads resume without welcome!
	fake.put_packet(_make_datagram_bytes([{"t": "me", "k": 1005, "x": 128, "y": 0}], 2, 1005))
	for _i in 60:
		await get_tree().process_frame
		if b.connected and b.world_ready:
			break
	check(b.connected and b.world_ready and counts["welcomes"] == 1 and counts["resumed"] == 1 and counts["chunks"] == 1,
		"live UDP: real threads resumed without second welcome or chunk snapshot")

	# Second silence followed by loaded save (dg=1, higher tick 50000) -> client sends w=0 over UDP!
	while fake.get_available_packet_count() > 0:
		fake.get_packet()
	b._last_packet_msec = Time.get_ticks_msec() - 8000
	b._arrived_msec = b._last_packet_msec
	for _i in 20:
		await get_tree().process_frame
		if counts["lost"] == 2:
			break
	while fake.get_available_packet_count() > 0:
		fake.get_packet()
	fake.put_packet(_make_datagram_bytes([{"t": "me", "k": 50000, "x": 0, "y": 0}], 1, 50000))
	var w0_hello: Dictionary = {}
	for _i in 60:
		await get_tree().process_frame
		while fake.get_available_packet_count() > 0:
			var parsed: Variant = JSON.parse_string(fake.get_packet().get_string_from_utf8())
			if parsed is Dictionary and str((parsed as Dictionary).get("t", "")) == "hello" and int((parsed as Dictionary).get("w", -1)) == 0:
				w0_hello = parsed
		if not w0_hello.is_empty():
			break
	check(not w0_hello.is_empty() and not b.connected and not b.world_ready,
		"live UDP: loaded longer save (dg=1) triggered real UDP hello with w=0")

	b.disconnect_from()
	b.queue_free()
	fake.close()
	await get_tree().process_frame


func _test_tick_upper_bound() -> void:
	for late: int in [600, 601]:
		var b := _make_bridge()
		var resumed := [0]
		b.connection_resumed.connect(func() -> void: resumed[0] += 1)
		_join_world(b, "ub", "ub", 1000, true)
		_simulate_silence(b, 8000)
		b.capture.clear()
		var k: int = b._silent_tick + late
		_deliver(b, _make_datagram_bytes([{"t": "me", "k": k, "x": 0, "y": 0}], 4, k))
		if late == 600:
			check(resumed[0] == 1, "tick bound: 600 ticks on still resumes")
		else:
			var h := _captured_cmds(b, "hello")
			check(resumed[0] == 0 and not h.is_empty() and int((h[-1] as Dictionary).get("w", -1)) == 0,
				"tick bound: 601 ticks on starts over (resumed=%d)" % resumed[0])
		b.queue_free()


func _test_loss_before_silence(reorder: bool) -> void:
	# The datagram with r=4 is lost, r=5 comes, the game stands still, then r=4 is sent again.
	var label := "loss before silence (reorder %s)" % ("on" if reorder else "off")
	var b := _make_bridge()
	b.reliable_reorder = reorder
	var order: Array = []
	var resumed := [0]
	b.connection_resumed.connect(func() -> void: resumed[0] += 1)
	b.message_received.connect(func(m: Dictionary) -> void:
		if m.has("r"):
			order.append(int(m["r"]))
	)
	_join_world(b, "loss", "loss", 1000, true)
	order.clear()
	_deliver(b, _make_datagram_bytes([{"t": "add", "r": 5, "k": 1012, "e": [5, 1, 0, 0, 0]}], 5, 1012))
	check(b._nack_pending.has(4), "%s: r=4 asked for again" % label)
	_simulate_silence(b, 8000)
	for key: int in b._nack_pending:
		b._nack_pending[key] = Time.get_ticks_msec() - 8000  # (as old as the silence: the request went out before it)
	b._reorder_since = Time.get_ticks_msec() - 8000
	b.capture.clear()
	_deliver(b, _make_datagram_bytes([{"t": "add", "r": 4, "k": 1013, "e": [4, 1, 0, 0, 0]}], 6, 1013))
	b._check_nack_timeouts()
	check(resumed[0] == 1 and b.connected and b.world_ready, "%s: resumes (resumed=%d)" % [label, resumed[0]])
	check(_captured_cmds(b, "resync").is_empty(), "%s: no resync (got %s)" % [label, _captured_cmds(b, "resync")])
	var want: Array = [4, 5] if reorder else [5, 4]
	check(order == want, "%s: both delivered (got %s)" % [label, order])
	b.queue_free()


func _test_off_leaves_the_rest() -> void:
	var b := _make_bridge()
	b.silent_resume = false
	_join_world(b, "off", "off", 1000, true)
	b._keepalive = PackedByteArray([1])
	b._hello_msec = 12345
	_simulate_silence(b, 8000)
	check(b._seq_connected and b._seq_world_ready and not b._keepalive.is_empty() and b._hello_msec == 12345,
		"off: a timeout resets no more than before the switch")
	var was: int = b._dg_expected
	b.receive(_make_datagram_bytes([{"t": "me", "k": 1020, "x": 0, "y": 0}], 9, 1020))
	check(b._dg_expected == was, "off: receive() counts no datagram, as before the switch")
	b.queue_free()


## A resume keeps what was asked for again; another world (a welcome, or a loaded save) must not.
func _test_loss_books_dropped(welcome: bool) -> void:
	var label := "lost packets after %s" % ("a new welcome" if welcome else "a loaded save")
	var b := _make_bridge()
	_join_world(b, "bk", "bk", 1000, true)
	_deliver(b, _make_datagram_bytes([{"t": "add", "r": 5, "k": 1012, "e": [5, 1, 0, 0, 0]}], 5, 1012))
	check(b._nack_pending.has(4), "%s: r=4 asked for again" % label)
	_simulate_silence(b, 8000)
	if welcome:
		_deliver(b, _make_datagram_bytes([{"t": "welcome", "r": 1, "v": 1, "k": 5000, "sid": "bk2", "wid": "bk2"}], 1, 5000))
	else:
		_deliver(b, _make_datagram_bytes([{"t": "me", "k": 9000, "x": 0, "y": 0}], 1, 9000))
	check(not b._nack_pending.has(4) and not b._nack_expired.has(4),
		"%s: the old world's r=4 is no longer asked for (%s, %s)" % [label, b._nack_pending, b._nack_expired])
	b.queue_free()
