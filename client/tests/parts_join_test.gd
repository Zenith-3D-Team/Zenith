extends SceneTree
## eprops-split: the bridge sends `eprops` in parts (Space Age's whole message was 84 KB, over UDP's 65,507-byte
## datagram, and never arrived); bridge.gd joins them (parts_join.gd) so every receiver sees one message.
## 1) Parts 1..n through Bridge._handle: one message emitted, after the last part, with the whole list, the
##    sounds' tables of part 1 and no part/parts; the same as the message sent whole.
## 2) A whole message (a bridge before) passes unchanged; parts out of order still join; a handshake's new
##    parts drop a half-received earlier set.
## 3) The joined message equals the whole one key for key (but `k`), so every receiver reads the same.

const BridgeScript := preload("res://scripts/net/bridge.gd")
const PartsJoin := preload("res://scripts/net/parts_join.gd")

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _records(n: int) -> Array:
	var out: Array = []
	for i in n:
		var x := {"ms": "base/sound/mining/axe-mining-ore"} if i % 3 == 0 else {"rsd": "base/sound/manual-repair-simple"}
		out.append([1000 + i, float(i % 5), 7.5, 2.5, x])
	return out


func _split(records: Array, parts: int) -> Array:
	var out: Array = []
	var size := ceili(records.size() / float(parts))
	for i in parts:
		var msg := {"t": "eprops", "k": 10 + i, "r": 5 + i, "part": i + 1, "parts": parts,
			"l": records.slice(i * size, (i + 1) * size)}
		if i == 0:
			msg["ou"] = [["core/sound/machine-gui-open", 50], ["core/sound/machine-gui-close", 29]]
			msg["ua"] = [1.5, 6.5, 15, 26]
		out.append(msg)
	return out


func _initialize() -> void:
	var recs := _records(25)
	var whole := {"t": "eprops", "k": 10, "l": recs,
		"ou": [["core/sound/machine-gui-open", 50], ["core/sound/machine-gui-close", 29]], "ua": [1.5, 6.5, 15, 26]}

	# 1) Through the bridge.
	var b: Node = BridgeScript.new()
	root.add_child(b)
	b.connected = true
	b.world_ready = true
	var got: Array = []
	var on_msg := func(m: Dictionary) -> void:
		if str(m.get("t", "")) == "eprops":
			got.append(m)
	b.message_received.connect(on_msg)
	var parts := _split(recs, 3)
	for i in parts.size():
		b._handle(parts[i], true)
		check(got.size() == (1 if i == parts.size() - 1 else 0), "part %d: emitted %d messages" % [i + 1, got.size()])
	var joined: Dictionary = got[0] if got.size() > 0 else {}
	check(joined.get("l") == recs, "joined list equals the whole list (%d records)" % (joined.get("l", []) as Array).size())
	check(joined.get("ou") == whole["ou"] and joined.get("ua") == whole["ua"], "part 1's sounds' tables kept")
	check(not joined.has("part") and not joined.has("parts") and not joined.has("r"), "no part/parts/r on the joined message")
	got.clear()
	b._handle(whole.duplicate(true), true)
	check(got.size() == 1 and got[0].get("l") == recs, "a whole eprops (older bridge) passes through")
	b.queue_free()

	# 2) The joiner alone.
	var j := PartsJoin.new()
	var p2 := _split(recs, 3)
	check(j.add(p2[1]).is_empty() and j.add(p2[0]).is_empty(), "out of order: waits for the rest")
	var oo := j.add(p2[2])
	check(oo.get("l") == recs, "out of order: joined in part order")
	var p3 := _split(recs, 4)
	j.add(p3[0])
	j.add(p3[1])
	var fresh := _split(recs, 4)
	var last: Dictionary = {}
	for m in fresh:
		last = j.add(m)
	check(last.get("l") == recs, "a new set of parts drops a half-received earlier one")
	var single := j.add({"t": "eprops", "part": 1, "parts": 1, "l": recs})
	check(single.get("l") == recs and not single.has("parts"), "a single part passes through without part/parts")

	# 3) What the receivers read is the same.
	var a := joined.duplicate()
	var w := whole.duplicate()
	a.erase("k")
	w.erase("k")
	check(a == w, "the joined message equals the whole one (%s vs %s)" % [str(a.keys()), str(w.keys())])

	print("parts_join_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)
