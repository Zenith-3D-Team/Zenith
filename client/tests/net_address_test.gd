extends SceneTree
## Which addresses Zenith connects to (net_address.gd), the question before a public one (front_end.gd), the guard under it
## (bridge.gd, menu/rcon.gd), and what is said at a relay's door (relay_door.gd). Nothing here leaves this computer: public
## addresses are only ever asked about, and no name is looked up.
##   godot --headless --audio-driver Dummy --path client -s res://tests/net_address_test.gd
## Prints "NET ADDRESS FAILS: 0" when all pass; quits with 1 otherwise.

const TestEnv := preload("res://tests/test_env.gd")
const NetAddress := preload("res://scripts/net/net_address.gd")
const RelayDoor := preload("res://scripts/net/relay_door.gd")

const SECRET := "correct-horse-battery"
## server/relay.py proof() of SECRET for ZRL2, 32 bytes 1 and 32 bytes 2 (tools/test_relay.py has the same two).
const PROOF_ZENITH := "a3b795e96a5cbb05282c541865aadc9e19d35cd069cb4b077ade09ba1b02d677"
const PROOF_RELAY := "93b24150c17360f818ccaad4e85e4206edf08b72e5bcb9bf35bdf23581f0f4ad"

var _fails := 0


func _initialize() -> void:
	TestEnv.isolate("net-address")
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print(("ok    " if ok else "FAIL  ") + what)
	if not ok:
		_fails += 1


func _until(done: Callable, seconds := 5.0) -> bool:
	var end := Time.get_ticks_msec() + int(seconds * 1000)
	while not done.call() and Time.get_ticks_msec() < end:
		await process_frame
	return done.call()


func _run() -> void:
	_kinds()
	_written()
	_picked()
	_door()
	await _bridge()
	await _rcon()
	await _menu()
	print("NET ADDRESS FAILS: %d" % _fails)
	quit(1 if _fails else 0)


func _kinds() -> void:
	var want := {
		"pc": ["127.0.0.1", "127.255.255.254", "::1", "::ffff:127.0.0.1", "0:0:0:0:0:0:0:1"],
		"private": ["10.0.0.1", "10.255.255.255", "172.16.0.1", "172.31.255.255", "192.168.0.1", "169.254.9.9", "100.64.0.1", "100.127.255.255",
			"::ffff:192.168.1.20", "::ffff:c0a8:0114", "fc00::1", "fd12:3456::7", "fe80::1", "febf::1"],
		"public": ["8.8.8.8", "9.255.255.255", "11.0.0.0", "172.15.255.255", "172.32.0.0", "192.167.1.1", "192.169.1.1", "169.253.1.1", "100.63.255.255",
			"100.128.0.0", "126.255.255.255", "128.0.0.1", "192.0.2.1", "203.0.113.9", "::ffff:8.8.8.8", "::ffff:808:808", "2001:db8::1", "fec0::1", "fbff::1",
			"64:ff9b::a00:1", "64:ff9b::10.0.0.1", "2002:a00:1::", "::10.0.0.1", "::2"],
		"": ["", "0.0.0.0", "::", "224.0.0.1", "255.255.255.255", "ff02::1", "256.1.1.1", "1.2.3", "1.2.3.4.5", "010.0.0.1", "10.0.0.01", "0x7f.0.0.1",
			"2130706433", "127.1", "localhost", "127.example.net", ":::1", "1::2::3", "1:2:3", "1:2:3:4:5:6:7:8:9", "::g", "::12345", "::1%eth0", " 10.0.0.1",
			"::+1", "1:2:3:4:5:6:7::8", "::1.2.3", "10.0.0.1/8"]}
	for kind: String in want:
		for ip: String in want[kind]:
			_check(NetAddress.kind(ip) == kind, "\"%s\" is %s: %s" % [ip, "no address to connect to" if kind == "" else kind, NetAddress.kind(ip)])


func _written() -> void:
	var good := {"192.168.1.20": ["192.168.1.20", 34200], " 192.168.1.20:35000 ": ["192.168.1.20", 35000], "34210": ["127.0.0.1", 34210],
		"localhost": ["127.0.0.1", 34200], "LocalHost:5": ["127.0.0.1", 5], "Pi.Local": ["pi.local", 34200], "my-pc_2:34200": ["my-pc_2", 34200],
		"[fd00::7]:34300": ["fd00::7", 34300], "[::1]": ["::1", 34200], "fd00::7": ["fd00::7", 34200], "[::ffff:8.8.8.8]:1": ["8.8.8.8", 1],
		"127.example.net": ["127.example.net", 34200], "0xcafe.example": ["0xcafe.example", 34200]}
	for text: String in good:
		_check(NetAddress.parse(text) == good[text], "\"%s\" is read as %s: %s" % [text, good[text], NetAddress.parse(text)])
	for text: String in ["", " ", "a b", "pc:", "pc:x", "pc:0", "pc:65536", "pc:-1", "pc:+1", "pc: 1", ":34200", "pc:1 --x", "0", "65536", "2130706433", "2130706433:34200",
			"0x7f000001", "0x7f.0.0.1", "0x7f000001:34200", "017700000001", "0177.0.0.1", "127.1", "10.1", "10.0.0", "192.168.1.020", "1.2.3.4.5", "256.0.0.1",
			"user@pc", "user@192.168.1.20", "me:secret@pc", "192.168.1.20@pc:1", "http://pc", "pc/x", "pc?x", "pc#x", "pc\\x", "pc\n", "a\nb", "a..b", ".a", "a.", "192.168.1.20.",
			"[pc]:1", "[]:1", "[::1", "[::1]x", "[::1]:", "[::1]:x", "::1]", "[1:2]:3", "fe80::1%eth0", "a:b:c", "p\u0430yp\u0430l.example", "\uff11\uff10.0.0.1", "--x"]:
		if text == "pc\n":  # (white space round it goes)
			continue
		_check(NetAddress.parse(text).is_empty() or text == "--x", "\"%s\" isn't an address: %s" % [text.c_escape(), NetAddress.parse(text)])
	_check(NetAddress.text_of("fd00::7", 5) == "[fd00::7]:5" and NetAddress.text_of("10.0.0.1", 5) == "10.0.0.1:5", "written with its port")


func _picked() -> void:
	_check(NetAddress.pick(["2001:db8::1", "203.0.113.9", "fe80::1", "fd00::7", "192.168.1.20"]) == "192.168.1.20", "a name with many addresses: the private IPv4 one")
	_check(NetAddress.pick(["2001:db8::1", "fe80::1", "fd00::7"]) == "fd00::7" and NetAddress.pick(["2001:db8::1", "fe80::1"]) == "fe80::1", "... then a private IPv6 one, a link-local one last")
	_check(NetAddress.pick(["2001:db8::1", "203.0.113.9"]) == "203.0.113.9", "only public ones: a public one, to be asked about")
	_check(NetAddress.pick(["::ffff:203.0.113.9"]) == "203.0.113.9", "an IPv4 address in IPv6's clothes is that address")
	_check(NetAddress.pick([]) == "" and NetAddress.pick(["", "0.0.0.0", "::", "nonsense"]) == "", "none that is any good: none")
	_check(NetAddress.look_up("192.0.2.1") == "192.0.2.1" and NetAddress.look_up("0.0.0.0") == "" and NetAddress.look_up("a b") == "", "an address isn't looked up")


func _filled(with: int) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(RelayDoor.NONCE)
	out.fill(with)
	return out


func _door() -> void:
	var door := RelayDoor.new(RelayDoor.GAME)
	_check(door.first() == "ZRL1".to_ascii_buffer() and door.read("ZRL".to_ascii_buffer()) == ["wait", 0] and door.read("ZRL1more".to_ascii_buffer()) == ["in", 4], "without a password as ever")
	door = RelayDoor.new(RelayDoor.GAME, SECRET)
	var first := door.first()
	_check(first.size() == 36 and first.slice(0, 4) == "ZRL2".to_ascii_buffer() and first != RelayDoor.new(RelayDoor.GAME, SECRET).first(), "with one: other random bytes each time")
	door._mine = _filled(1)
	var ask := "ZRL?".to_ascii_buffer() + _filled(2)
	_check(door.read(ask.slice(0, 20))[0] == "wait", "a part of the relay's question waits for the rest")
	var said := door.read(ask)
	_check(said[0] == "prove" and int(said[1]) == 36 and (said[2] as PackedByteArray).hex_encode() == PROOF_ZENITH, "the proof is the one the relay reckons")
	_check(door.read("ZRL1".to_ascii_buffer() + PROOF_RELAY.hex_decode())[0] == "in", "and the relay's own is taken")
	_check(door.read("ZRL1".to_ascii_buffer() + PROOF_ZENITH.hex_decode())[0] == "refused", "Zenith's own said back to it isn't")
	_check(door.read("ZRL1".to_ascii_buffer())[0] == "wait" and RelayDoor.new(RelayDoor.GAME, SECRET).read("ZRL1".to_ascii_buffer() + _filled(0))[0] == "not", "nor a relay that leaves the question out")
	var no := func(why: String, size := -1) -> Array:
		var bytes := why.to_utf8_buffer()
		var n := bytes.size() if size < 0 else size
		return RelayDoor.new().read("ZRL!".to_ascii_buffer() + PackedByteArray([n >> 24, (n >> 16) & 255, (n >> 8) & 255, n & 255]) + bytes)
	_check(no.call("needs a password (x)") == ["refused", 28, "needs a password (x)"] and no.call("ab", 5)[0] == "wait", "a refusal is read whole")
	_check(no.call("ab", 0xfffffff0)[0] == "not" and no.call("ab", RelayDoor.WHY_MAX + 1)[0] == "not", "one that says it has gigabytes to tell isn't waited for")
	_check(RelayDoor.asks_password("refused: needs a password (x)") and RelayDoor.asks_password("didn't take the password") and not RelayDoor.asks_password("refused: has no password: connect without one"), "which refusals ask for the password")


## The link itself against a stand-in relay.
func _bridge() -> void:
	var script: GDScript = load("res://scripts/net/bridge.gd")
	var b: Node = script.new()
	root.add_child(b)
	_check(b.is_this_pc("127.0.0.1") and b.is_this_pc("localhost") and b.is_this_pc("::1") and not b.is_this_pc("127.example.net") and not b.is_this_pc("192.168.1.20"),
		"a name that begins like this computer's address isn't this computer")
	b.connect_to("192.0.2.1", 34200, 0)
	await _until(func() -> bool: return b.relay_status().begins_with("refused"))
	_check(b.relay_status().contains("asks you first") and b._relay == null, "a public address nobody was asked about is refused: %s" % b.relay_status())
	b.public_ok = "192.0.2.2"
	b._relay_retry_at = 0
	await _until(func() -> bool: return b._relay_retry_at > 0)
	_check(b.relay_status().begins_with("refused") and b._relay == null, "... and so is another one than was agreed to")
	b.public_ok = ""
	b.disconnect_from()
	var server := TCPServer.new()
	var port := 35870
	while server.listen(port, "127.0.0.1") != OK and port < 35896:
		port += 1
	b.relay_forced = true
	b.relay_password = SECRET
	b.connect_to("127.0.0.1", port, 0)
	await _until(func() -> bool: return server.is_connection_available())
	var peer := server.take_connection()
	var first := await _read(peer, 36)
	await create_timer(1.3).timeout  # (a hello each second)
	peer.poll()
	_check(first.slice(0, 4) == "ZRL2".to_ascii_buffer() and peer.get_available_bytes() == 0, "nothing goes before the proof: %d bytes" % peer.get_available_bytes())
	peer.put_data("ZRL?".to_ascii_buffer() + _filled(2))
	var proof := await _read(peer, 32)
	var crypto := Crypto.new()
	var reckon := func(who: String) -> PackedByteArray:
		return crypto.hmac_digest(HashingContext.HASH_SHA256, SECRET.to_utf8_buffer(), ("zenith relay %s ZRL2" % who).to_ascii_buffer() + first.slice(4) + _filled(2))
	_check(proof == reckon.call("zenith"), "it shows that it knows the password")
	peer.put_data("ZRL1".to_ascii_buffer() + reckon.call("relay"))
	var head := await _read(peer, 4)
	var hello := (await _read(peer, (head[2] << 8) | head[3])).get_string_from_utf8() if head.size() == 4 else ""
	_check(hello.contains("\"hello\"") and await _until(func() -> bool: return b.relay_status() == "connected"), "then the hello goes, and it is connected")
	peer.disconnect_from_host()
	b.disconnect_from()
	# An old relay hangs up on what it doesn't know.
	b.connect_to("127.0.0.1", port, 0)
	await _until(func() -> bool: return server.is_connection_available())
	peer = server.take_connection()
	await _read(peer, 36)
	peer.disconnect_from_host()
	await _until(func() -> bool: return b.relay_status().begins_with("refused"))
	_check(b.relay_status().contains("too old to know passwords"), "a relay from before passwords: said, not waited for: %s" % b.relay_status())
	b.disconnect_from()
	server.stop()
	b.queue_free()


func _read(peer: StreamPeerTCP, count: int) -> PackedByteArray:
	var out := PackedByteArray()
	var end := Time.get_ticks_msec() + 5000
	while out.size() < count and Time.get_ticks_msec() < end:
		peer.poll()
		var n := mini(peer.get_available_bytes(), count - out.size())
		if n > 0:
			out.append_array(peer.get_data(n)[1])
		else:
			await process_frame
	return out


func _rcon() -> void:
	var rcon: RefCounted = (load("res://scripts/menu/rcon.gd") as GDScript).new()
	var ok: bool = await rcon.open(self, 34200, "x", "192.0.2.1", true)
	_check(not ok and str(rcon.error).contains("only for a home network") and not rcon.is_open(), "RCON never goes to a public address: %s" % rcon.error)


## The dialogs, with the ends of front_end.gd taken off: nothing connects.
func _menu() -> void:
	var front: GDScript = load("res://scripts/menu/front_end.gd")
	var stub := GDScript.new()
	stub.source_code = """extends "res://scripts/menu/front_end.gd"
var entered := []
var rcons := []
var told := []
func _ready() -> void:
	pass
func _process(_delta: float) -> void:
	pass
func _enter_game(host: String, port: int, _listen: int, _title: String) -> void:
	entered.append([host, port, Bridge.public_ok, Bridge.relay_password])
	state = State.CONNECTING
func _open_remote_rcon(host: String, _port: int, _password: String) -> void:
	rcons.append(host)
func _show_message(title: String, text: String) -> void:
	told.append(text)
func _leave_game(_save: bool) -> void:
	state = State.MENU
"""
	_check(stub.reload() == OK, "front_end.gd with its ends taken off")
	var fe: Node = stub.new()
	root.add_child(fe)
	fe.state = front.State.MENU
	fe._connect_address("192.168.1.20", 34200, "rcon")
	_check(fe.entered == [["192.168.1.20", 34200, "", ""]] and fe.rcons.is_empty(), "a home network's address connects at once, RCON not yet: %s %s" % [fe.entered, fe.rcons])
	fe._relay_let_in()
	fe._relay_let_in()
	_check(fe.rcons == ["192.168.1.20"], "... it is asked for once the relay has let the game in: %s" % [fe.rcons])
	for turn in 2:  # (agreed to once, asked about again all the same)
		await process_frame  # (the last dialog is gone, and its name free)
		fe.entered.clear()
		fe.rcons.clear()
		fe.state = front.State.MENU
		fe._connect_address("192.0.2.1", 34200, "rcon")
		var o: Node = fe._overlays.back() if not fe._overlays.is_empty() else null
		_check(fe.entered.is_empty() and o != null and o.name == "PublicAddress", "a public one is asked about first (%d)" % turn)
		if o == null:
			break
		var tick := o.find_child("Understood", true, false) as CheckBox
		var go := o.find_child("PublicConnect", true, false) as Button
		_check(not tick.button_pressed and go.disabled, "... with nothing ticked and no way on")
		go.pressed.emit()
		_check(fe.entered.is_empty(), "... not by the keyboard either")
		tick.button_pressed = true
		_check(not go.disabled, "ticked, it may go on")
		go.pressed.emit()
		_check(fe.entered == [["192.0.2.1", 34200, "192.0.2.1", ""]] and fe.rcons.is_empty(), "that address and no other, and never RCON: %s %s" % [fe.entered, fe.rcons])
	fe.entered.clear()
	fe.state = front.State.MENU
	fe._connect_address("0.0.0.0", 34200)
	_check(fe.entered.is_empty() and fe.state == front.State.MENU and fe.told.size() == 1, "no address at all: said")
	# The relay asks for its password.
	fe._connect_address("192.168.1.20", 34200)
	fe.entered.clear()
	await fe._ask_relay_password("refused: needs a password (x)")
	var ask: Node = fe._overlays.back()
	(ask.find_child("RelayPasswordEdit", true, false) as LineEdit).text = " %s " % SECRET
	(ask.find_child("RelayPasswordConnect", true, false) as Button).pressed.emit()
	_check(fe.entered == [["192.168.1.20", 34200, "", SECRET]], "the password goes with the next try: %s" % [fe.entered])
	fe.state = front.State.MENU
	fe._connect_address("192.168.1.21", 34200)
	_check(fe.entered.back() == ["192.168.1.21", 34200, "", ""], "but to no other computer: %s" % [fe.entered.back()])
	fe.state = front.State.MENU
	fe._connect_address("192.168.1.20", 34200)
	_check(fe.entered.back()[3] == SECRET, "it is known for the rest of this run")
	# A relay that suddenly has no password: said first.
	_check(RelayDoor.has_none("refused: has no password: connect without one") and not RelayDoor.has_none("refused: needs a password (x)"), "which refusal says that it has none")
	fe.state = front.State.MENU
	fe._connect_address("192.168.1.20", 34200, "rcon")
	fe.entered.clear()
	fe.rcons.clear()
	await fe._ask_no_password()
	var none: Node = fe._overlays.back()
	_check(fe.entered.is_empty() and none.name == "RelayNoPassword" and _words(none).contains("another computer may be answering"), "a relay without its password is told, not connected to in silence")
	(none.find_child("NoPasswordConnect", true, false) as Button).pressed.emit()
	_check(fe.entered == [["192.168.1.20", 34200, "", ""]], "then once more without one: %s" % [fe.entered])
	fe._relay_let_in()
	_check(fe.rcons.is_empty() and _words(none).contains("RCON password isn't sent"), "... and without the RCON password")
	# The words of the dialogs.
	fe._clear_overlays()
	fe._show_host({})
	var host: Node = fe._overlays.back()
	var warning := host.find_child("HostNoPassword", true, false) as Label
	_check(warning != null and warning.visible and warning.text.contains("password"), "hosting without a password says what that means")
	for e: LineEdit in host.find_children("*", "LineEdit", true, false):
		if e.secret:
			e.text = "abc"
			e.text_changed.emit("abc")
	_check(not warning.visible, "... with one no more")
	fe._clear_overlays()
	fe._show_connect()
	_check(_words(fe._overlays.back()).contains("Not over the internet"), "Connect to address says where it works")
	fe._clear_overlays()
	fe.queue_free()


func _words(at: Node) -> String:
	var out := PackedStringArray()
	for l: Label in at.find_children("*", "Label", true, false):
		out.append(l.text)
	return " ".join(out)
