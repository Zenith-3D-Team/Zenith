extends SceneTree
## client_id.gd: the lasting id a server gives a player's own character back by, and that the hello says it (`cid`).

const TestEnv := preload("res://tests/test_env.gd")
const ClientId := preload("res://scripts/net/client_id.gd")

var fails := 0
var passes := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: " + what)


func _initialize() -> void:
	TestEnv.isolate("client-id")
	var id := ClientId.mine()
	check(id.length() == 32 and id.is_valid_hex_number(), "an id of 16 random bytes is made")
	check(ClientId.mine() == id, "and stays the same at every start")
	var before := FileAccess.get_file_as_string(ClientId.path)
	check(before == id, "it is kept in the user folder, and nothing else with it")
	var f := FileAccess.open(ClientId.path, FileAccess.WRITE)
	f.store_string(id.left(10))
	f.close()
	var fresh := ClientId.mine()
	check(fresh.length() == 32 and fresh != id and ClientId.mine() == fresh, "a file cut short gets a new id, kept again")
	var kept_path := ClientId.path
	ClientId.path = "user://no-such-folder/client-id.txt"
	check(ClientId.mine() == "", "where no file can be kept there is none")
	ClientId.path = kept_path
	_hello(fresh)
	_forgets_load()
	TestEnv.clean()
	print("client_id_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)


## The last world's load report (`wb`) goes with the link.
func _forgets_load() -> void:
	var bridge: Node = (load("res://scripts/net/bridge.gd") as GDScript).new()
	bridge.work_budget = {"t": "wb", "over": 9, "b": 60}
	bridge.work_budget_msec = 1000
	bridge.disconnect_from()
	check(bridge.work_budget.is_empty() and bridge.work_budget_msec == 0, "disconnect_from forgets the last world's load report: %s" % [bridge.work_budget])
	bridge.free()


func _hello(id: String) -> void:
	var bridge: Node = (load("res://scripts/net/bridge.gd") as GDScript).new()
	var said: Array = []
	for with: String in ["", id]:
		bridge.client_id = with
		bridge.capture = []
		bridge._send_hello()
		for text: String in bridge.capture:
			var hello: Variant = JSON.parse_string(text)
			if hello is Dictionary and str((hello as Dictionary).get("t", "")) == "hello":
				said.append(str((hello as Dictionary).get("cid", "-")))
	check(said == ["-", id], "the hello says the id (cid), and nothing when there is none")
	bridge.free()
