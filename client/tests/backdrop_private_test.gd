extends Node
## A backdrop file holds nothing from outside its picture (backdrop_private.gd), and the cleaning of an older file
## (backdrop_list.gd).
##   godot --headless --audio-driver Dummy --log-file <abs> --path client res://tests/backdrop_private_test.tscn
## Prints "BACKDROP PRIVATE FAILS: 0" when all pass; quits with 1 otherwise.

const TestEnv := preload("res://tests/test_env.gd")
const BackdropPrivate := preload("res://scripts/menu/backdrop_private.gd")
const BackdropList := preload("res://scripts/menu/backdrop_list.gd")
const BackdropRecorder := preload("res://scripts/menu/backdrop_recorder.gd")

var _fails := 0


func _ready() -> void:
	TestEnv.isolate("backdrop-private")
	_run()
	TestEnv.clean()
	print("BACKDROP PRIVATE FAILS: %d" % _fails)
	get_tree().quit(1 if _fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	print(("ok    " if ok else "FAIL  ") + what)
	if not ok:
		_fails += 1


## A picture of one chunk (0, 0): 0..8191 each way in 1/256 tile.
func _data() -> Dictionary:
	return {"v": 1, "center": [16.0, 16.0], "planet": "nauvis",
		"spin": {"k": 1, "l": [["nauvis", 1, 0, 0, 0], ["gleba", 1, 0, 0, 0]]},
		"messages": [{"t": "chunk", "cx": 0, "cy": 0, "dt": 0.0},
			{"t": "ents", "cx": 0, "cy": 0, "e": [[7, 1, 100, 100]], "dt": 0.0},
			{"t": "terr", "c": 3, "l": [[0, 0, 40, 40], [90, 90]], "dt": 0.0},
			{"t": "plat", "l": [{"i": 1, "from": "nauvis"}], "days": [["nauvis", 1, 0, 0], ["fulgora", 1, 0, 0]], "dt": 0.0},
			{"t": "died", "x": 10, "y": 10, "cx": 90000, "cy": 10, "dt": 0.0},
			{"t": "pj", "b": [1, 2, 4096, 4096, 90000, 4096], "dt": 0.0},
			{"t": "cp", "l": [[5, 1, 1, "", 90000, 0]], "dt": 0.0},
			{"t": "tr", "l": [[1, 0, 0, 0, 99, "", [7, 8], [1, 2]]], "dt": 0.0}]}


func _of(data: Dictionary, t: String) -> Dictionary:
	for m: Dictionary in data["messages"]:
		if m["t"] == t:
			return m
	return {}


func _run() -> void:
	var was := _data()
	var out := BackdropPrivate.cut(was)
	_check(_of(out, "terr")["l"] == [[0, 0]] and not _of(out, "terr").has("c"), "only the territory's chunks in the picture")
	_check(_of(out, "plat")["days"].size() == 1 and out["spin"]["l"].size() == 1, "no other planet's name")
	_check(not _of(out, "died").has("cx"), "not where the attacker stood")
	_check(_of(out, "pj")["b"][4] == 8191 and _of(out, "pj")["b"][5] == 4096, "a beam ends at the picture's edge")
	_check(_of(out, "cp")["l"][0].size() == 4, "not where a pod lands outside")
	var train: Array = _of(out, "tr")["l"][0]
	_check(train[4] == 0 and train[6] == [7] and train[7] == [1], "no stop or wagon from outside")
	_check(was == _data(), "what was given is untouched")
	BackdropList.dir = "user://backdrops-private"
	DirAccess.make_dir_recursive_absolute(BackdropList.dir)
	var file := BackdropList.dir + "/backdrop-20000101-000000.json.gz"
	_check(BackdropRecorder.write(file, was), "an older file written")
	BackdropList.clean(BackdropList.dir)
	var back: Dictionary = BackdropRecorder.read(file)
	_check(back.has(BackdropPrivate.MARK) and (_of(back, "terr")["l"] as Array).size() == 1, "and cleaned")
	DirAccess.remove_absolute(file)
