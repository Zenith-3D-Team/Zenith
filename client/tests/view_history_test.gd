extends SceneTree
## view_history.gd: back and forward through a window's views.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/view_history_test.gd


func _initialize() -> void:
	var History = load("res://scripts/ui/factorio/view_history.gd")
	var h = History.new()
	h.push(["Trains", "", -1])
	h.push(["Trains", "", -1])
	h.push(["Stations", "", -1])
	var ok: bool = h.can_back() and not h.can_forward() and h.go(-1) == ["Trains", "", -1] and h.can_forward() \
		and h.go(-1) == [] and h.go(1) == ["Stations", "", -1]
	h.go(-1)
	h.push(["Groups", "", -1])
	ok = ok and not h.can_forward() and h.go(-1) == ["Trains", "", -1]
	print(("PASS" if ok else "FAIL") + ": the overview's back and forward")
	quit(0 if ok else 1)
