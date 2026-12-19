extends SceneTree
## (v2-worker-cost) Parity of belt v2's worker optimisations, headless: one seeded workload (several line groups, reads
## renaming items in place, reads naming new items the engine backdates through scoped replays, a drawing captured after
## each update) run with the optimisations off and on, and in the verify mode; every update's observe results, the
## engine's canon_hash and the drawing's tables_hash must be equal. Fails if any differ, if the workload never used the
## new paths (the group id list answering "on none", the capture's per-line undo index), or if verify saw a
## different answer.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_worker_cost_test.gd
##
## Switches covered: --belt-v2-group-uids (BeltLinesNative.set_group_uids), --belt-v2-line-at-index
## (BeltLinesDrawNative.set_line_at_index), and the capture's pooled sweep buffers (no switch: always on).

const NativeLibrary := preload("res://scripts/native_library.gd")

const OBS_READ := 0
const END_DEAD := 0
const SHAPE_STRAIGHT := 0
const GROUPS := 6

var checks := 0
var fails := 0


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative") or \
			not ClassDB.instantiate("BeltLinesNative").has_method("set_group_uids"):
		print("belt_v2_worker_cost_test: SKIP (no native library with BeltLinesNative.set_group_uids: rebuild belt_sim)")
		quit(0)
		return
	var old := _run(0, false)
	var new := _run(1, true)
	var ver := _run(2, true)
	_check(old["trace"].size() > 50, "the workload ran (%d updates)" % old["trace"].size())
	_same(old, new, "optimisations on")
	_same(old, ver, "verify mode")
	var so: Dictionary = old["stats"]
	var sn: Dictionary = new["stats"]
	var sv: Dictionary = ver["stats"]
	_check(int(sn.get("scoped_replays", 0)) > 0, "scoped replays ran (%s)" % sn.get("scoped_replays"))
	_check(int(sn.get("relabels", 0)) > 0, "relabels ran (%s)" % sn.get("relabels"))
	_check(int(sn.get("grp_uid_absent", 0)) > 0, "the group id list answered 'on none of the group's lines' (%s, %s builds)" % [
		sn.get("grp_uid_absent"), sn.get("grp_uid_builds")])
	_check(int(so.get("grp_uid_absent", 0)) == 0 and int(so.get("grp_uid_builds", 0)) == 0, "off: the list never used (%s)" % so.get("grp_uid_builds"))
	_check(int(sv.get("grp_uid_differ", -1)) == 0, "verify: the list and the scan always agree (%s differ)" % sv.get("grp_uid_differ"))
	_check(int(new["slow"]) > 0, "the capture took its slow path (%d), where line_at is read from the index" % new["slow"])
	print("belt_v2_worker_cost_test: %d checks, %d failures" % [checks, fails])
	print("belt_v2_worker_cost_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	quit(1 if fails > 0 else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


func _same(a: Dictionary, b: Dictionary, what: String) -> void:
	var ta: Array = a["trace"]
	var tb: Array = b["trace"]
	if not _check_ret(ta.size() == tb.size(), "%s: as many updates (%d vs %d)" % [what, ta.size(), tb.size()]):
		return
	for i in ta.size():
		if ta[i] != tb[i]:
			_check(false, "%s: update %d differs: %s vs %s" % [what, i, ta[i], tb[i]])
			return
	_check(true, what)


func _check_ret(ok: bool, what: String) -> bool:
	_check(ok, what)
	return ok


static func arr(a: Array) -> PackedInt64Array:
	var out := PackedInt64Array()
	for v in a:
		out.append(int(v))
	return out


func _read(key: int, tick: int, items: Array) -> Array:
	var r: Array = [OBS_READ, key, tick, items.size()]
	for it: Array in items:
		r.append_array(it)
	return r


## One run of the workload: [observe results hash, canon_hash, tables_hash] per update, the engine's stats at the end.
func _run(group_uids: int, line_ix: bool) -> Dictionary:
	ClassDB.instantiate("BeltLinesNative").call("set_group_uids", group_uids)
	var e: RefCounted = ClassDB.instantiate("BeltLinesNative")
	e.call("set_window", 32)
	var flat := PackedInt64Array()
	var its: Array = []
	for g in GROUPS:
		var base := 100 + g * 10
		# three pieces a group, base+2 -> base+1 -> base (its front, a dead end)
		flat.append_array(arr([base, 256, 8, -1, END_DEAD, SHAPE_STRAIGHT]))
		flat.append_array(arr([base + 1, 256, 8, base, END_DEAD, SHAPE_STRAIGHT]))
		flat.append_array(arr([base + 2, 256, 8, base + 1, END_DEAD, SHAPE_STRAIGHT]))
		for k in 3:
			its.append_array([base + 2, 10 + 70 * k, 1000 * (g + 1) + k, 1 + g % 3, 1])
	e.call("build", flat, arr(its), 0)
	e.call("set_new_backdate", 12)
	if e.has_method("set_scoped_replay"):
		e.call("set_scoped_replay", true)
	var d: RefCounted = ClassDB.instantiate("BeltLinesDrawNative")
	d.call("attach", e)
	d.call("set_height", 0.1)
	d.call("set_line_at_index", line_ix)
	d.call("capture")
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261208
	var next_uid := 50000
	var trace: Array = []
	var t := 4
	while t < 600:
		e.call("step_to", t)
		var obs: Array = []
		for n in rng.randi_range(1, 3):
			var g := rng.randi_range(0, GROUPS - 1)
			var key := 100 + g * 10 + rng.randi_range(0, 2)
			var cur: PackedInt64Array = e.call("piece_items", key)  # [uid, kind, stack, pos] x n
			var items: Array = []
			var rename := rng.randf() < 0.6
			for i in range(0, cur.size(), 4):
				var uid := int(cur[i])
				if rename and rng.randf() < 0.5:
					next_uid += 1
					uid = next_uid  # (another id on the same place: a relabel)
				items.append([uid, int(cur[i + 1]), int(cur[i + 3]), int(cur[i + 2])])
			if not rename:
				# a new item behind the piece's last one, or at its start: the engine backdates its put (a scoped replay)
				var pos := 4
				if cur.size() >= 4:
					pos = int(cur[cur.size() - 1]) - 72
				if pos >= 0:
					next_uid += 1
					items.append([next_uid, 1 + g % 3, pos, 1])
			obs.append_array(_read(key, t, items))
		var res: PackedInt64Array = e.call("observe", arr(obs), t + 2)
		d.call("capture")
		trace.append([hash(res), int(e.call("canon_hash")), int(d.call("tables_hash"))])
		t += rng.randi_range(2, 5)
	var ds: Dictionary = d.call("stats")
	return {"trace": trace, "stats": e.call("stats"), "slow": int(ds.get("slow_paths", 0))}
