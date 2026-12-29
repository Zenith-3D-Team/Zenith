extends SceneTree
## Belt v2's v1-wire adapter (belt_v2_adapter.gd, --belt-engine=v2) fed a belt truth fixture's recorded bridge stream
## and scored against the game's own items on the lanes routed to v2, headless:
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_v2_fixture_test.gd -- <fixture folder>
##       [--margin=<ticks>] [--stations=A,U,...] [--out=<file.json>] [--min-same=<pct>] [--compare-only]
##       [--key=<lane key>] [--lines=<n>] [--coherence] [--flag=<an adapter switch, e.g. --belt-v2-ring-seam=off>]
##       [--no-ie] (the recorded ie / pku left out; fed by default, as the live client)
##       [--fail-fast | --no-fail-fast] [--ff-warmup=<scored ticks, 300>] [--max-ticks=<scored ticks>]
##
## With a pass limit (--min-same) the run stops as soon as it has failed: at the first ledger break, or a same % that
## stays FF_MARGIN points under the limit for FF_HOLD scored ticks (counted once --ff-warmup ticks are scored and 500
## reads compared: the running total can still recover from less). At the end the exact limit decides.
## --no-fail-fast: the whole stream, for the full numbers. --fail-fast without a limit: stops on a ledger break. --max-ticks cuts the run short: INVALID (exit 3),
## never a pass.
##
## The fixture (tools/belt_truth.py --record, art-src/belt-fixtures/<name>, git-ignored): `stream.bin` (every datagram
## the bridge sent the recorded client), `fixture.json` (each station's tick window) and per station
## `bt_<s>_lanes.json` + `bt_<s>_truth.jsonl.gz` (the game's items on every lane in view, every tick). Every `bs`
## update goes through the adapter's route() as belt_items.gd hands it over (its parts gathered by `k`); v1 isn't run.
## Each station tick t is scored when the engine has reached t + margin (12: the drawn clock's margin, REDESIGN 2.5),
## by going back through the rewind window to t: an item-tick of a lane on v2 is "off" unless the engine has that
## item on that lane at the game's place. Printed: item-ticks scored and off by station, phantoms (engine items the
## game hasn't there), the share of compared reads that were the same, corrections by kind, ledger breaks.
## --compare-only: the engine runs free from its snapshots (reads classified, nothing written). --key: that lane's
## truth and engine items every 30 ticks. --lines=<n>: the n lines with the most item-ticks off.
## Nothing is drawn. Exit 0 also when the fixture isn't there (SKIP); 1 on a ledger break or, with --min-same, a
## same % under it; 3 when --max-ticks cut a run that had not failed.

const NativeLibrary := preload("res://scripts/native_library.gd")
const WireDecode := preload("res://scripts/net/wire_decode.gd")
const MessageDecode := preload("res://scripts/net/message_decode.gd")
const BeltV2 := preload("res://scripts/world/belt_v2_adapter.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltLinesDraw := preload("res://scripts/world/belt_lines_draw.gd")

var ad: RefCounted = null
## (--router-parity, round 16) two more adapters given every update's parts through table_route() alone: the lane table
## and router in GDScript and in C++ (BeltLaneRouterNative); after each update their tables, v2/v1 sets, dirty sets and
## link readers must be the same, in the same order
var par_rt: RefCounted = null
var par_n := [0, 0, 0, 0]
var par_us := [0, 0]
var par_max := [0, 0, 0, ""]
var margin := 12
var windows := {}  # station -> [t0, t1]
## Per station: its truth's lines by tick (raw JSON text, parsed as scored), the lane keys by recorder index, and the
## game's items as of the last tick read (key -> PackedInt64Array [uid, place, ...]).
var tr_lines := {}
var tr_keys := {}
var tr_chains := {}
var truth_failed := false
var tr_state := {}
var tr_at := {}
var scored_to := -1
var res := {}  # station -> {"ticks", "items", "off", "phantom", "v2_lanes", "lanes"}
var unscored := 0
var score_window := false
var score_from := -1
var score_to := -1
var score_win_scored := 0
var score_win_unscored := 0
var score_pre_scored := 0
var dkey := -1
var dkey_every := 30  # (--key-every=<ticks>)
var dline_n := 0  # (--line-off=<n>) the first n lane-ticks off on --key's line, with the game's and the engine's items
var show_lines := 0
var off_by_line := {}  # front piece key -> [off, items, line info]
## (--draw) the drawing scored too: each station tick drawn (BeltLinesDraw at the tick, the engine at it + margin) and
## the game's items on straight v2 lanes matched to the nearest drawn point; per station: within 0.25 tile, the median
## lead along the lane (+ = drawn ahead of the game, 1/256 tile).
var draw_on := false
var draw: Node = null
var draw_gen := -1
var draw_game := {}  # tick -> [station, {key: items}]
var draw_res := {}  # station -> {"n", "near", "leads": PackedInt32Array}
var draw_lane := -1  # (--draw-lane=<lane key>, with --draw) per scored tick: the drawn points on that lane, game's places
## (--causal=<ticks>) the drawing as the client draws it: after every update the tables captured and the items placed
## at the engine's tick minus <ticks> (corrections only from what has arrived), each item's place compared with the
## previous update's draw: a step back (same line, place up by more than 2) counted per station and per line.
var causal := -1
var cdraw: RefCounted = null
var cdraw2: RefCounted = null  # (--resync-check or --gpu-parity) a second drawing
var resync_check := false
var gpu_parity := false
var gp_frames := 3
var gp_max_ticks := 0
var gp_ticks_done := 0
## (the stop rules, the header above) scored ticks so far, and why the run stopped early
var fail_fast := false
var ff_warmup := 300
var ff_min_same := -1.0
var ff_reason := ""
var ff_under := -1  # the scored tick the same % has been clearly under the limit since (-1: it isn't)
const FF_MARGIN := 2.0
const FF_HOLD := 300
var max_ticks := 0
var max_cut := false
var scored_ticks := 0
var gp_watch_uid := -1
var gp_total_frames := 0
var gp_tp_checked_frames := 0
var gp_tp_exact_frames := 0
var gp_whole_items := 0
var gp_whole_gt0 := 0
var gp_whole_gt1 := 0
var gp_frac_items := 0
var gp_frac_gt0 := 0
var gp_frac_gt1 := 0
var gp_missing := 0
var gp_samples := 0
var gp_bytes := PackedInt64Array()
var gp_item_bytes := PackedInt64Array()
var gp_blk_bytes := PackedInt64Array()
var rc_n := 0
var rc_bad := 0
var rc_first := -1
var rc_bad_all := 0
var rc_frac := 0.5  # (--resync-check-whole: at whole ticks)
var rc_prev_gen := -1
var cgen := -1
var c_last := {}  # uid -> [line, place]
var c_res := {}  # station -> {"draws", "items", "back", "stand"}
var c_line := {}  # line front key -> back steps
## (--timing) each update's route() cost, apart for updates that made the engine again, and the drawing's re-attach
## (attach + set_pieces + lines_drawn) when the generation changed: p50 / p99 / max and the counts over 2 / 4 / 8 ms.
var timing_on := false
## (--lag, round 9) each update's worker time (the lockstep wait isolates it) and tick, played back at 60 UPS: how many
## ticks after an update comes the worker has it done (the drawn v2 tick is min(v1's drawn tick, the worker's tick)).
var lag_on := false
var lag_ticks := PackedInt64Array()
var lag_us := PackedInt64Array()
var _lag_job0 := 0
var t_route := PackedInt64Array()
var t_rebuild := PackedInt64Array()
var t_attach := PackedInt64Array()
var t_node_us := PackedInt64Array()  # (--timing with --causal-node) the drawing node's frame, capture included
var cls_lines := {}  # line -> items off by place (--classify)
var heads_at := -1  # (--heads=<tick>, round 20) lanes the game moved and the engine didn't at that tick, the downstream-most
var heads_prev := {}
var pack_acc := {}  # (--cause, round 22) standing/standing splitter-input lanes with off items: packing patterns
var pack_samples_on := false  # (--pack-samples) print PACK / PACKHEAD samples
var pack_samples := 0
var pack_head_samples := 0
var pack_t := 0
var split_lanes := 0  # (--split-lanes=<n>, round 21) scores the fixture's first n truth lines (the region) and the rest
var up_keys := {}  # (the upstream lines a --truth-upstream recording added) apart
var up_acc := {}  # "region"/"up" -> [items, off, id_only]
var side_trace: Array = []  # (--side-trace=<unit>,<side>,<t0>,<ticks>, round 20) a splitter side's inputs and outputs per tick,
## the bridge's rows / `sh` / reads of them as they arrive, and the engine's holds
var cause_tick_before := {}  # (--cause, round 19) lane key -> [game's items, engine's items] the tick before a sample
var cause_motion := {}  # (round 19) off/item-ticks on splitter-input chains by game/engine lane moving or standing
var cause_sign := {}  # (round 19) off items by where the engine has the id: same lane behind/ahead, other lane, none
var cause_every := 0  # (--cause=<ticks>, round 18) items off by place by cause class of their line chain (_cause)
var cause_acc := {}  # class -> [off by place, item-ticks]
var cause_role := {}  # line -> class (made again when the engine's lines change)
var cause_gen := -1
var cause_dist := {}  # line -> pieces between its front and the chain's last line's front (splitter-input chains)
var cause_dacc := {}  # distance band -> [off, item-ticks]
var cause_mv := {}  # "st"/"mv" (game lane changed since the last tick) -> [off, item-ticks]
var cause_prev := {}
var cause_t0 := -1
var cause_cnt := {}  # "short"/"same"/"extra" (engine items on the lane against the game's) -> [off, item-ticks]
var cause_edge := {}  # "edge-fed"/"inner" chain start -> [off, item-ticks]
var cause_start := {}  # line -> true when its chain's first line starts at the loaded square's edge (no feeder there)
var cause_time := {}  # window band (300 ticks) -> [off, item-ticks]
var classify_every := 0  # (--classify=<ticks>) every that many ticks each item off sorted by kind (_classify)
var cls := {}  # "<line end>/<moving>/<kind>" -> item-ticks
var tick_off_every := 0  # (--tick-off=<ticks>) item-ticks off per that many ticks of the window
var tick_acc := [0, 0]
var net_ticks := {}  # (--net=<t>,..  with --key) the lines downstream of --key's, engine vs game counts
var prov_every := 0  # (--prov=<ticks>) provisional (temporary) ids among the engine's items
var track_key := -1  # (--track-line=<key>) that key's line: count and ledger changes at every scored tick that changed
var track_prev := PackedInt64Array()
var track_uids := {}  # (--track-line) the line's uids at the last scored tick: uid -> piece key
var census_every := 0  # (--census=<ticks>) the ends past held splitter sides: end, free, game/engine moving
var census_prev := {}  # front key -> [game str, engine str]
var census_acc := {}
var census_ex := []
var census_ever := {}
var census_last := 0
var census_print := 0
var dump_ticks := {}  # (--dump-line=<t>,<t>.. with --key) --key's whole line at those ticks, game and engine, piece by piece
var diff_line := -1  # (--diff-line=<lane key>) place differences on that lane's line, by item-tick
var diff_hist := {}
## (on by default, as the live client: --no-ie = before, bs only) the recorded `ie` and `pku` messages handed to the
## adapter's route_ie / route_pku as belt_items.gd does (the hands' and Z drops' puts, F's takes, by --belt-v2-ie);
## counts printed: messages, puts, takes
var ie_on := true
var ie_n := [0, 0, 0]
var seam_key := -1  # (--seam=<lane key>) on that lane's ring: each item's advance across the ring's cut, game and engine
var seam_print := 30
var seam_ex := {}
var seam_dump := {}  # (--seam-dump=<t>,..)
var free_from := -1  # (--free-from=<tick>) from the first update past that tick the engine runs free (compare only)
var seam_last := {}  # "g"/"e" + uid -> [tick, line place]
var seam_hist := {"g": {}, "e": {}}
var diff_piece := {}  # (--diff-line) lane key -> [item-ticks, off by place], printed in the line's order
var diff_prev := {}
var diverge_n := 0  # (--diverge=<n>[,<from tick>]) the first n items on --diff-line's line going off the game's place
var diverge_from := 0
## (--sched-log=<file.json>) the adapter's drill plan and checks, and the game's first sight of every item on v2 lanes
## ([tick, key, pos] by uid), written as JSON for tools to join
var sched_log_path := ""
var first_seen := {}
var trace_uids: Array = []  # (--uid=<id>,<id>..) where the game and the engine have each, printed when it changes
var trace_last := {}
## (--answer-asks=reask|all[:<ticks>]) the bridge simulated: the adapter's asks (reask: only --belt-v2-load-reask's) answered
## by a read from the game's truth (kinds and stacks learnt from the stream) once the truth reaches the ask's tick + ticks
var answer_mode := ""
var answer_lat := 1
var answer_wait := {}  # key -> tick asked
var answer_out: Array = []  # [key, tick, PackedInt64Array sl items] ready for the next update
var uid_ks := {}  # uid -> kind * 65536 + stack, from every read
var truth_last := {}  # the newest scored truth state, and its tick
var truth_last_t := -1
var answered := 0
var trace_pieces: Array = []  # (--upiece=<key>,..) the engine's items on those pieces after each update that changed them
const PROV_BIT := 1125899906842624  # 2^50 (the adapter's drill puts and up)
## (--coherence, M2 plan 6.1 d) per v2 lane and tick, the engine's motion against the game's: of the items both have on
## the lane at the tick before and at this one, those the game moved (place changed) while the engine's item stood
## ("stood"), and those the engine moved while the game's stood ("moved"); `items` counts the pairs, per station.
var coherence := false
var coh_prev := {}  # lane key -> [tick, {uid: game place}, {uid: engine place}]
var coh_res := {}  # station -> {"items", "stood", "moved", "game_moved"}
var extra_flags: Array = []  # adapter switches given as --flag=<--belt-v2-...> (e.g. --flag=--belt-v2-ring-seam=off)


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		push_error("usage: -- <fixture folder> [--margin=12] [--stations=A,U] [--out=f.json] [--min-same=99]")
		quit(1)
		return
	var dir := args[0]
	var only := PackedStringArray()
	var out_path := ""
	var min_same := -1.0
	var compare_only := false
	var ff_asked := false
	var ff_off := false
	for a in args.slice(1):
		if a == "--router-parity":
			par_rt = RefCounted.new()  # (made below)
		elif a == "--draw":
			draw_on = true
		elif a == "--coherence":
			coherence = true
		elif a.begins_with("--obs-key="):
			obs_key = a.get_slice("=", 1).to_int()
		elif a == "--resync-check-whole":
			resync_check = true
			rc_frac = 0.0
		elif a == "--resync-check":
			resync_check = true
		elif a == "--gpu-parity":
			gpu_parity = true
		elif a.begins_with("--gpu-parity-frames="):
			gpu_parity = true
			gp_frames = maxi(1, a.get_slice("=", 1).to_int())
		elif a.begins_with("--gpu-parity-max-ticks="):
			gpu_parity = true
			gp_max_ticks = a.get_slice("=", 1).to_int()
		elif a.begins_with("--gpu-parity-watch="):
			gpu_parity = true
			gp_watch_uid = a.get_slice("=", 1).to_int()
		elif a == "--timing":
			timing_on = true
		elif a == "--lag":
			lag_on = true
		elif a.begins_with("--watch="):
			var wr := a.get_slice("=", 1)
			watch_from = wr.get_slice("-", 0).to_int()
			watch_to = wr.get_slice("-", 1).to_int()
		elif a == "--read-stats":
			rs_on = true
		elif a == "--line-off-every":
			line_off_on = true
		elif a.begins_with("--rw-line="):
			rw_key = a.get_slice("=", 1).to_int()
		elif a.begins_with("--causal-frames="):
			c_frames = maxi(1, a.get_slice("=", 1).to_int())
		elif a == "--causal-node":
			c_node = true
		elif a == "--causal-view":
			c_view = true
		elif a.begins_with("--causal="):
			causal = a.get_slice("=", 1).to_int()
		elif a.begins_with("--flag="):
			extra_flags.append(a.substr(7))
		elif a.begins_with("--line-off="):
			dline_n = a.get_slice("=", 1).to_int()
		elif a.begins_with("--key-every="):
			dkey_every = maxi(1, a.get_slice("=", 1).to_int())
		elif a.begins_with("--margin="):
			margin = a.get_slice("=", 1).to_int()
		elif a.begins_with("--stations="):
			only = a.get_slice("=", 1).split(",", false)
		elif a.begins_with("--out="):
			out_path = a.get_slice("=", 1)
		elif a.begins_with("--min-same="):
			min_same = a.get_slice("=", 1).to_float()
		elif a == "--compare-only":
			compare_only = true
		elif a == "--fail-fast":
			ff_asked = true
		elif a == "--no-fail-fast":
			ff_off = true
		elif a.begins_with("--ff-warmup="):
			ff_warmup = maxi(0, a.get_slice("=", 1).to_int())
		elif a.begins_with("--max-ticks="):
			max_ticks = maxi(0, a.get_slice("=", 1).to_int())
		elif a == "--score-window":
			score_window = true
		elif a.begins_with("--score-window="):
			var swv := a.get_slice("=", 1)
			if swv == "off" or swv == "false":
				score_window = false
			elif swv.contains("-"):
				score_from = swv.get_slice("-", 0).to_int()
				score_to = swv.get_slice("-", 1).to_int()
				score_window = true
			else:
				score_window = true
		elif a.begins_with("--sched-log="):
			sched_log_path = a.substr(12)
		elif a.begins_with("--diverge="):
			diverge_n = a.get_slice("=", 1).get_slice(",", 0).to_int()
			diverge_from = a.get_slice("=", 1).get_slice(",", 1).to_int()
		elif a.begins_with("--draw-lane="):
			draw_lane = a.get_slice("=", 1).to_int()
		elif a == "--ie":
			ie_on = true
		elif a == "--no-ie":
			ie_on = false
		elif a.begins_with("--free-from="):
			free_from = a.get_slice("=", 1).to_int()
		elif a.begins_with("--seam-dump="):
			for v in a.get_slice("=", 1).split(","):
				seam_dump[v.to_int()] = true
		elif a.begins_with("--seam="):
			seam_key = a.get_slice("=", 1).to_int()
		elif a.begins_with("--diff-line="):
			diff_line = a.get_slice("=", 1).to_int()
		elif a.begins_with("--key="):
			dkey = a.get_slice("=", 1).to_int()
		elif a.begins_with("--dump-key="):
			dump_key = a.get_slice("=", 1).to_int()
		elif a.begins_with("--ha-sample="):
			ha_lo = a.get_slice("=", 1).get_slice(",", 0).to_int()
			ha_hi = a.get_slice("=", 1).get_slice(",", 1).to_int()
		elif a == "--hold-audit":
			hold_audit = true
		elif a == "--lead-sign":
			lead_sign = true
		elif a == "--pack-samples":
			pack_samples_on = true
		elif a.begins_with("--heads="):
			heads_at = a.get_slice("=", 1).to_int()
		elif a.begins_with("--split-lanes="):
			split_lanes = a.get_slice("=", 1).to_int()
		elif a.begins_with("--side-trace="):
			var stv := a.get_slice("=", 1).split(",")
			side_trace = [stv[0].to_int(), stv[1].to_int(), stv[2].to_int(), stv[3].to_int()]
		elif a.begins_with("--cause="):
			cause_every = a.get_slice("=", 1).to_int()
		elif a.begins_with("--classify="):
			classify_every = a.get_slice("=", 1).to_int()
		elif a.begins_with("--tick-off="):
			tick_off_every = a.get_slice("=", 1).to_int()
		elif a.begins_with("--answer-asks="):
			var av := a.get_slice("=", 1)
			answer_mode = av.get_slice(":", 0)
			if av.contains(":"):
				answer_lat = av.get_slice(":", 1).to_int()
		elif a.begins_with("--upiece="):
			for tp in a.get_slice("=", 1).split(",", false):
				trace_pieces.append(tp.to_int())
		elif a.begins_with("--uid="):
			for tu in a.get_slice("=", 1).split(",", false):
				trace_uids.append(tu.to_int())
		elif a.begins_with("--net="):
			for tt in a.get_slice("=", 1).split(",", false):
				net_ticks[tt.to_int()] = true
		elif a.begins_with("--prov="):
			prov_every = a.get_slice("=", 1).to_int()
		elif a.begins_with("--track-line="):
			track_key = a.get_slice("=", 1).to_int()
		elif a.begins_with("--census="):
			census_every = a.get_slice("=", 1).to_int()
		elif a.begins_with("--dump-line="):
			for tt in a.get_slice("=", 1).split(",", false):
				dump_ticks[tt.to_int()] = true
		elif a.begins_with("--lines="):
			show_lines = a.get_slice("=", 1).to_int()
		elif a == "--no-sleep":
			pass
		elif a.begins_with("--belt-") or a.begins_with("--bridge"):
			# (round 8) an adapter switch given plain is not read by this test (only --flag=<switch> is): refused, so a
			# compare can't silently run the same thing on both sides
			push_error("belt_v2_fixture_test: %s is ignored here; give adapter switches as --flag=%s" % [a, a])
			print("belt_v2_fixture_test: REFUSED %s (use --flag=%s)" % [a, a])
			quit(2)
			return
		else:
			push_warning("belt_v2_fixture_test: unknown argument %s ignored" % a)
			print("belt_v2_fixture_test: WARNING unknown argument %s ignored" % a)
	fail_fast = not ff_off and (ff_asked or min_same >= 0.0)
	ff_min_same = min_same
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		print("belt_v2_fixture_test: SKIP (no native library with BeltLinesNative)")
		quit(0)
		return
	if not FileAccess.file_exists(dir.path_join("stream.bin")) or not FileAccess.file_exists(dir.path_join("fixture.json")):
		print("belt_v2_fixture_test: SKIP (no fixture at %s)" % dir)
		quit(0)
		return
	var fx: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join("fixture.json")))
	var tw: Variant = fx.get("ticks", {})
	if tw is Dictionary:
		for s: String in tw:
			if only.is_empty() or s in only:
				windows[s] = [int(tw[s][0]), int(tw[s][1])]
	var t_load := Time.get_ticks_msec()
	for s: String in windows:
		_read_truth(s, dir)
		if not res.has(s) or tr_lines[s].is_empty():
			push_error("Could not load belt truth for %s" % s)
			quit(1)
			return
	print("belt_v2_fixture_test: truth of %s read in %d ms" % [", ".join(PackedStringArray(windows.keys())), Time.get_ticks_msec() - t_load])
	BeltV2.read_flags(PackedStringArray(["--belt-engine=v2", "--belt-v2-log=off"] + extra_flags))
	ad = BeltV2.new()
	if par_rt != null:
		par_rt = BeltV2.new()
	ad.meta_sink = Callable(self, "_push_meta")
	if compare_only:
		ad.eng.call("set_compare_only", true)
	if sched_log_path != "":
		ad.sched_log_on = true
	if args.has("--no-sleep"):
		ad.eng.call("set_sleep", false)
	if draw_on:
		draw = BeltLinesDraw.new()
		(draw.get("native") as RefCounted).call("set_fast_capture", not extra_flags.has("--belt-v2-capture=old"))
		root.add_child(draw)
	if gpu_parity and causal < 0:
		causal = margin
	var t_run := Time.get_ticks_msec()
	var updates := _feed(dir.path_join("stream.bin"))
	var run_ms := Time.get_ticks_msec() - t_run
	if truth_failed or windows.is_empty():
		push_error("No valid belt truth comparison for this fixture")
		quit(1)
		return
	_report(fx, updates, run_ms, out_path, min_same, compare_only)
	if lag_on:
		_lag_report()
	if rs_on:
		var bs: Array = rs.keys()
		bs.sort()
		for b: int in bs:
			print("reads %d: %s" % [b, rs[b]])
	if resync_check:
		print("resync-check: %d compares, touched off the engine in %d, all (round 7) in %d" % [rc_n / 7, rc_bad, rc_bad_all])
	if gpu_parity:
		_gpu_parity_report()
	if diff_line >= 0:
		var ws2: Dictionary = ad.eng.call("wire_stats")
		print("drill fix: same %d, moved %d, late %d; spots learnt %s" % [int(ws2.get("drill_fix_same", 0)),
			int(ws2.get("drill_fix_moved", 0)), int(ws2.get("drill_fix_late", 0)), ad.sched_spots()])
	if sched_log_path != "":
		var fsj := {}
		for u: int in first_seen:
			fsj[str(u)] = first_seen[u]
		var slog: Array = ad.get_sched_log()
		var f := FileAccess.open(sched_log_path, FileAccess.WRITE)
		f.store_string(JSON.stringify({"log": slog, "first": fsj}))
		f.close()
		print("sched log: %d entries, %d items first seen -> %s" % [slog.size(), first_seen.size(), sched_log_path])
	if ie_on:
		print("ie: %d messages, %d puts, %d takes" % ie_n)
	if seam_key >= 0:
		for side: String in ["g", "e"]:
			var h: Dictionary = seam_hist[side]
			var hk: Array = h.keys()
			hk.sort()
			print("seam %s (advance past the speed, 1/256 tile: count): %s" % ["game" if side == "g" else "engine", h])
	if diff_line >= 0:
		var ks: Array = diff_hist.keys()
		ks.sort_custom(func(a2: String, b2: String) -> bool: return int(diff_hist[a2]) > int(diff_hist[b2]))
		var parts2 := PackedStringArray()
		for k2: String in ks.slice(0, 30):
			parts2.append("%s:%d" % [k2, diff_hist[k2]])
		print("diff-line %d: %s" % [diff_line, ", ".join(parts2)])
		var dlp: PackedInt64Array = ad.eng.call("line_pieces", int(ad.eng.call("line_of", diff_line)))
		var parts3 := PackedStringArray()
		for pk: int in dlp:
			if diff_piece.has(pk):
				parts3.append("%d:%d/%d" % [pk, diff_piece[pk][1], diff_piece[pk][0]])
		print("diff-line %d by piece, front first (off/item-ticks): %s" % [diff_line, " ".join(parts3)])
	if dkey >= 0:
		# (--key) the lane's line: its back piece and every lane that runs into it, with their meta and route
		var li := int(ad.eng.call("line_of", dkey))
		var lp: PackedInt64Array = ad.eng.call("line_pieces", li) if li >= 0 else PackedInt64Array()
		if lp.size() > 0:
			var back := lp[lp.size() - 1]
			print("line %d: front %s back %s" % [li, ad.lane_rec(lp[0]), ad.lane_rec(back)])
			for key: int in ad.lane_keys():
				var li2: PackedInt64Array = ad._rt.call("link_of", key)
				if int(li2[0]) == back:
					print("  into its back: %s on_v2 %s line %d" % [ad.lane_rec(key), ad.has_v2(key), int(ad.eng.call("line_of", key))])


## A station's truth: its lines kept by tick as text (the delta format of belt_truth_compare.read_truth), applied in
## tick order as the ticks are scored.
func _read_truth(s: String, dir: String) -> void:
	var meta: Variant = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join("bt_%s_lanes.json" % s)))
	var lines: Array = meta["lines"] if meta is Dictionary else meta
	var key_of := {}
	for m: Array in lines:
		key_of[int(m[0])] = int(m[1]) * 8 + int(m[2])
		if split_lanes > 0 and int(m[0]) > split_lanes:
			up_keys[int(m[1]) * 8 + int(m[2])] = true
	var raw := FileAccess.get_file_as_bytes(dir.path_join("bt_%s_truth.jsonl.gz" % s))
	var text := raw.decompress_dynamic(-1, FileAccess.COMPRESSION_GZIP).get_string_from_utf8()
	var by_tick := {}
	var chains: Array = []
	for line in text.split("\n", false):
		var at := line.find("\"t\":")
		if at < 0:
			if line.contains('"chains"'):
				var header: Dictionary = JSON.parse_string(line)
				if header.get("chains") is Array:
					chains = header["chains"]
			continue
		var end := line.find(",", at)
		by_tick[line.substr(at + 4, end - at - 4).to_int()] = line
	tr_lines[s] = by_tick
	tr_chains[s] = chains
	tr_keys[s] = key_of
	tr_state[s] = {}
	tr_at[s] = -1
	res[s] = {"ticks": 0, "items": 0, "off": 0, "phantom": 0, "v2_lanes": 0, "lanes": 0, "id_only": 0}


## The station's game items at tick t (its lines applied up to t; ticks only go forward). Null when t has no line.
func _truth_at(s: String, t: int) -> Variant:
	if truth_failed:
		return null
	# A decoding error must not turn an incomplete comparison into a PASS.
	truth_failed = true
	var by_tick: Dictionary = tr_lines[s]
	var key_of: Dictionary = tr_keys[s]
	var state: Dictionary = tr_state[s]
	var had := false
	for u in range(int(tr_at[s]) + 1, t + 1):
		if not by_tick.has(u):
			continue
		var d: Variant = JSON.parse_string(by_tick[u])
		by_tick.erase(u)
		if not (d is Dictionary) or not d.has("l"):
			continue
		if u == t:
			had = true
		var l: Array = d["l"]
		if int(d.get("d", 0)) != 1:
			state.clear()
		var i := 0
		while i + 1 < l.size():
			var key: int = key_of.get(int(l[i]), -1)
			var n := int(l[i + 1])
			if n == -3:
				# The recorder shifts a segment of connected 256-unit belts in one
				# record. Work front to back so each donor still has its old contents.
				var ci := int(l[i]) - 1
				if i + 4 >= l.size() or ci < 0 or ci >= tr_chains[s].size():
					push_error("Invalid chain delta for %s at tick %d" % [s, u])
					return null
				var chain: Array = tr_chains[s][ci]
				if not _shift_chain(state, key_of, chain, int(l[i + 2]) - 1, int(l[i + 3]), int(l[i + 4])):
					push_error("Invalid chain segment for %s at tick %d" % [s, u])
					return null
				i += 5
				continue
			if n < 0:
				var st := int(l[i + 2])
				var cur: PackedInt64Array = (state.get(key, PackedInt64Array()) as PackedInt64Array).duplicate()
				for q in range(1, cur.size(), 2):
					cur[q] += st
				state[key] = cur
				i += 3
				continue
			var items := PackedInt64Array()
			items.resize(n * 2)
			for q in n * 2:
				items[q] = int(l[i + 2 + q])
			state[key] = items
			i += 2 + 2 * n
	truth_failed = false
	tr_at[s] = maxi(int(tr_at[s]), t)
	return state if had else null


func _shift_chain(state: Dictionary, keys: Dictionary, chain: Array, first: int, end: int, step: int) -> bool:
	if first < 0 or end <= first or end >= chain.size():
		return false
	for k in range(first, end):
		var key: int = keys[int(chain[k])]
		var back: int = keys[int(chain[k + 1])]
		var here: PackedInt64Array = state.get(key, PackedInt64Array())
		var donor: PackedInt64Array = state.get(back, PackedInt64Array())
		var shifted := PackedInt64Array()
		for q in range(0, here.size(), 2):
			if here[q + 1] + step >= 0:
				shifted.append(here[q])
				shifted.append(here[q + 1] + step)
		for q in range(0, donor.size(), 2):
			if donor[q + 1] + step < 0:
				shifted.append(donor[q])
				shifted.append(256 + donor[q + 1] + step)
		state[key] = shifted
	return true


## The scored tick since which the same % has been clearly under the limit, or -1 (min_same < 0: no limit). `since`:
## what the call before returned. It counts only after the warm-up: the first reads after a load are not the run's.
static func under_since(since: int, min_same: float, warmup: int, scored: int, compared: int, same: float) -> int:
	if min_same < 0.0 or scored < warmup or compared < 500 or same >= min_same - FF_MARGIN:
		return -1
	return since if since >= 0 else scored


## Why a run with these numbers has already failed, or "".
static func stop_reason(breaks: int, since: int, min_same: float, scored: int, same: float) -> String:
	if breaks > 0:
		return "ledger_breaks %d at scored tick %d" % [breaks, scored]
	if since >= 0 and scored - since >= FF_HOLD:
		return "same %.2f%% under %.2f%% - %.0f since scored tick %d" % [same, min_same, FF_MARGIN, since]
	return ""


## Whether the rest of the stream is left out.
func _should_stop() -> bool:
	if gp_max_ticks > 0 and gp_ticks_done >= gp_max_ticks:
		return true
	if fail_fast and ff_reason == "":
		var same: float = ad.same_pct()
		ff_under = under_since(ff_under, ff_min_same, ff_warmup, scored_ticks, int(ad.counters.get("compared", 0)), same)
		ff_reason = stop_reason(int(ad.counters.get("ledger_breaks", 0)), ff_under, ff_min_same, scored_ticks, same)
	if max_ticks > 0 and scored_ticks >= max_ticks:
		max_cut = true
	return ff_reason != "" or max_cut


## The recorded stream through the adapter, as belt_items.gd hands `bs` over; scored as it goes. Returns the updates.
func _feed(path: String) -> int:
	var data := FileAccess.get_file_as_bytes(path)
	var o := 0
	var parts: Array = []
	var parts_k := -1
	var updates := 0
	while o + 16 <= data.size():
		if _should_stop():
			return updates
		var ln := data.decode_u32(o)
		if o + 16 + ln > data.size():
			break
		var packet := data.slice(o + 16, o + 16 + ln)
		o += 16 + ln
		for msg: Dictionary in _messages(packet):
			if msg.get("t") == "ie":
				ie_n[0] += 1
				ie_n[1] += ad.route_ie(msg)
				continue
			if msg.get("t") == "pku":
				ie_n[2] += ad.route_pku(msg)
				continue
			var k := int(msg.get("k", 0))
			var np := int(msg.get("parts", 1))
			if np <= 1:
				if not parts.is_empty():
					_update(parts)
					updates += 1
					parts = []
					if _should_stop():
						break
				_update([msg])
				updates += 1
				if _should_stop():
					break
				continue
			if k != parts_k and not parts.is_empty():
				_update(parts)
				updates += 1
				parts = []
				if _should_stop():
					break
			parts_k = k
			parts.append(msg)
			if parts.size() >= np:
				_update(parts)
				updates += 1
				parts = []
				if _should_stop():
					break
	if not parts.is_empty() and not _should_stop():
		_update(parts)
		updates += 1
	return updates


func _messages(packet: PackedByteArray) -> Array:
	var out: Array = []
	if WireDecode.is_binary(packet):
		var got := WireDecode.read(packet)
		for e: Variant in got[0]:
			if e is Dictionary:
				if (e as Dictionary).get("t") == "bs" or (ie_on and (e as Dictionary).get("t") in ["ie", "pku"]):
					out.append(e)
			elif e is String and ((e as String).contains("\"bs\"") or (ie_on and ((e as String).contains("\"ie\"") or (e as String).contains("\"pku\"")))):
				var m: Variant = JSON.parse_string(e)
				if m is Dictionary and (m.get("t") == "bs" or (ie_on and m.get("t") in ["ie", "pku"])):
					out.append(m)
		return out
	var text := MessageDecode.packet_text(packet)
	if not text.contains("\"bs\""):
		return out
	for line in text.split("\n", false):
		if line.contains("\"bs\""):
			var m: Variant = JSON.parse_string(line)
			if m is Dictionary and m.get("t") == "bs":
				out.append(m)
	return out


func _update(parts: Array) -> void:
	if obs_key >= 0:
		_obs_print(parts)
		var li0 := int(ad.eng.call("line_of", obs_key))
		if li0 >= 0:
			var inf: Array = Array(ad.eng.call("line_info", li0))
			var sf := int(inf[inf.size() - 1])
			if sf != sink_last:
				print("obs sink_free %d -> %d by engine tick %d (before update)" % [sink_last, sf, int(ad.eng.call("tick"))])
				sink_last = sf
	if rs_on:
		_read_stats(parts)
	if watch_to > 0:
		_watch("before", parts)
	if causal >= 0:
		_causal_before(parts)
	if answer_mode != "":
		for m: Dictionary in parts:
			var slx: Variant = m.get("sl")
			if slx is Array or slx is PackedInt64Array:
				var ix := 0
				while ix + 2 < slx.size():
					var cn2 := int(slx[ix + 2])
					for j in cn2:
						var o3 := ix + 3 + j * 4
						uid_ks[int(slx[o3])] = int(slx[o3 + 1]) * 65536 + int(slx[o3 + 3])
					ix += 3 + cn2 * 4
		if not answer_out.is_empty():
			var syn := PackedInt64Array()
			for ao: Array in answer_out:
				var its3: PackedInt64Array = ao[2]
				syn.append_array(PackedInt64Array([int(ao[0]), int(ao[1]), its3.size() / 4]))
				syn.append_array(its3)
			answer_out = []
			parts = parts.duplicate()
			parts.append({"k": int(parts[0].get("k", 0)) if parts.size() > 0 else 0, "sl": syn})
	var tr0 := Time.get_ticks_usec()
	var rb0 := int(ad.counters["rebuilds"])
	if free_from >= 0 and parts.size() > 0 and int(parts[0].get("k", 0)) >= free_from:
		free_from = -1
		ad.eng.call("set_compare_only", true)
		print("free from k %d" % int(parts[0].get("k", 0)))
	if par_rt != null:
		_parity(parts)
	if not side_trace.is_empty():
		_side_trace_parts(parts)
	if score_window and parts.size() > 0:
		var next_k := int((parts[0] as Dictionary).get("k", 0))
		if next_k > 0:
			var eng_now := int(ad.eng.call("tick"))
			var pre_lim := mini(eng_now, next_k - margin)
			if pre_lim > scored_to:
				score_pre_scored += _score(pre_lim)
	ad.route(parts)
	if lag_on and parts.size() > 0:
		ad.eng.call("tick")  # (waits for the worker)
		var js := int((ad.eng.call("async_stats") as Dictionary).get("job_us", 0))
		lag_ticks.append(int(parts[0].get("k", 0)))
		lag_us.append(js - _lag_job0)
		_lag_job0 = js
	if answer_mode != "":
		# take_wire_asks returns empty while the worker is busy. Synchronize before
		# collecting requests, as _rw_count already does below for the same update.
		if ad.eng.has_method("wait"):
			ad.eng.call("wait")
		var ak: PackedInt64Array = ad.take_asks()
		for key: int in ak:
			if answer_mode == "all" or ad.reask_sent.has(key):
				answer_wait[key] = int(ad.eng.call("tick"))
		ad.reask_sent.clear()
	if timing_on:
		_timing_note(Time.get_ticks_usec() - tr0, int(ad.counters["rebuilds"]) != rb0)
	_rw_count()
	if rs_on:
		var li1 := int(ad.eng.call("line_of", dkey))
		if li1 >= 0:
			var it1: PackedInt64Array = ad.eng.call("line_items", li1)
			var ov1 := []
			for q in range(3, it1.size(), 3):
				if it1[q + 1] - it1[q - 2] < 64:
					ov1.append([it1[q - 3], it1[q - 2], it1[q], it1[q + 1]])
			if not ov1.is_empty() and ov_last == 0:
				print("OVERLAP first after update k %d: %s" % [int(parts[0].get("k", 0)), ov1.slice(0, 4)])
			ov_last = ov1.size()
	if watch_to > 0:
		_watch("after", parts)
	for tp: int in trace_pieces:
		var hv5: PackedInt64Array = ad.eng.call("piece_items", tp)
		var e5 := []
		for q in range(0, hv5.size(), 4):
			e5.append([hv5[q], hv5[q + 3]])
		var s5 := str(e5)
		if str(trace_last.get("p%d" % tp, "")) != s5:
			print("upiece %d engine tick %d: %s" % [tp, int(ad.eng.call("tick")), s5])
			trace_last["p%d" % tp] = s5
	for tu: int in trace_uids:
		var el := int(ad.eng.call("find_uid", tu))
		var ps := str(parts)
		var named := ps.contains(str(tu))
		var lk := "u%d" % tu
		if named or int(trace_last.get(lk, -2)) != el:
			var at_s := ""
			if named:
				var ix := ps.find(str(tu))
				at_s = ps.substr(maxi(0, ix - 160), 260)
			print("uid %d update k %d engine tick %d: engine line %d%s %s" % [tu, int(parts[0].get("k", 0)) if parts.size() > 0 and parts[0] is Dictionary else -1,
				int(ad.eng.call("tick")), el, " NAMED" if named else "", at_s])
		trace_last[lk] = el
	if causal >= 0:
		_causal()
	if draw_on and draw != null and draw.call("available"):
		if ad.generation != draw_gen:
			draw_gen = ad.generation
			draw.call("attach", ad.eng)
			draw.call("set_pieces", BeltItems.v2_pieces_meta(ad, 0.234))
		(draw.get("native") as RefCounted).call("capture")
	_score()


var c_clock := -1
var c_node := false
var c_view := false
const C_AT := {"A": Vector2(0.5, -18.5), "L": Vector2(-17.5, -2.5), "S": Vector2(0.5, 28.5), "U": Vector2(0.5, 47.5),
	"D": Vector2(0.5, 66.5), "M": Vector2(0.5, 80.5)}
var cnode: Node = null
var c_frames := 1  # (--causal-frames=<n>) node frames a tick
var cnode_gen := -1
var rw_res := {}  # station -> {cause: lane rewrites} (the truth log's `rw` from v2, BeltLinesNative.take_rewrites)
## (as belt_truth_compare's untouched rewrites, per piece) changing rewrites [tick, lane key, cause, station] and, per scored
## tick, the pieces the game has full (items >= length / 64): a rewrite is untouched when its piece is full 2 ticks either side
var rw_list: Array = []
var full_at := {}


func _timing_note(us: int, rebuilt: bool) -> void:
	if rebuilt:
		t_rebuild.append(us)
		var inside := ""
		for s: String in windows:
			var w: Array = windows[s]
			if ad.newest >= int(w[0]) - 120 and ad.newest <= int(w[1]):
				inside = s
		print("timing: rebuild at k %d, %.2f ms, station %s" % [ad.newest, us / 1000.0, inside])
	else:
		t_route.append(us)
	if ad.generation != t_gen:
		t_gen = ad.generation
		var t0 := Time.get_ticks_usec()
		if t_node == null:
			t_node = BeltLinesDraw.new()
			root.add_child(t_node)
		t_node.call("attach", ad.eng)
		t_node.call("set_pieces", BeltItems.v2_pieces_meta(ad, 0.234))
		ad.lines_drawn()
		t_attach.append(Time.get_ticks_usec() - t0)
var t_gen := -1
var t_node: Node = null


static func _timing_line(name: String, v: PackedInt64Array) -> String:
	if v.is_empty():
		return "%s: none" % name
	var s := v.duplicate()
	s.sort()
	var over := [0, 0, 0]
	for x in s:
		for i in 3:
			if x > [2000, 4000, 8000][i]:
				over[i] += 1
	return "%s: n %d, p50 %.2f ms, p99 %.2f ms, max %.2f ms, over 2/4/8 ms %d/%d/%d" % [name, s.size(),
		s[s.size() / 2] / 1000.0, s[mini(s.size() - 1, int(s.size() * 0.99))] / 1000.0, s[s.size() - 1] / 1000.0,
		over[0], over[1], over[2]]


func _rw_count() -> void:
	if not ad.eng.has_method("take_rewrites"):
		return
	if ad.eng.has_method("wait"):
		ad.eng.call("wait")  # (--belt-v2-async: take_rewrites never waits for the worker)
	if not bool(ad.eng.call("get_rewrite_log_on")):
		ad.eng.call("set_rewrite_log_on", true)
		return
	var rw: PackedInt64Array = ad.eng.call("take_rewrites")
	var i := 0
	while i + 5 < rw.size():
		var t := rw[i]
		var cause := rw[i + 2]
		var n := 6 + 2 * (rw[i + 4] + rw[i + 5])
		if rw_key >= 0:
			_rw_print(rw, i)
		for s: String in windows:
			var w: Array = windows[s]
			if t >= int(w[0]) and t <= int(w[1]):
				var r: Dictionary = rw_res.get(s, {})
				r[cause] = int(r.get(cause, 0)) + 1
				rw_res[s] = r
				if rw[i + 3] == 0 and (rw[i + 4] > 0 or rw[i + 5] > 0):
					rw_list.append([t, rw[i + 1], cause, s])
		i += n
var sink_last := -9
var line_off_on := false  # (--line-off-every) items off on --key's whole line, summed every --key-every ticks
var lo_acc := [0, 0, -1]
var watch_from := -1  # (--watch=<from>-<to>, with --obs-key) that lane's line around every update in the ticks
var watch_to := -1


func _watch(when: String, parts: Array) -> void:
	var k := -1
	for m: Dictionary in parts:
		k = maxi(k, int(m.get("k", 0)))
	if k < watch_from or k > watch_to:
		return
	if ad.eng.has_method("wait"):
		ad.eng.call("wait")
	var li := int(ad.eng.call("line_of", obs_key))
	if li < 0:
		return
	var inf: Array = Array(ad.eng.call("line_info", li))
	var lp: PackedInt64Array = ad.eng.call("line_pieces", li)
	var fr := []
	for q in mini(3, lp.size()):
		fr.append([lp[q], ad.eng.call("piece_items", lp[q])])
	print("watch %s k %d: engine tick %d held %d sink_free %d items %d info %s; %s" % [when, k, int(ad.eng.call("tick")),
		int(ad.eng.call("held")), int(inf[inf.size() - 1]), int(inf[5]), inf, fr])


var rw_key := -1  # (--rw-line=<lane key>) every correction changing a piece of that lane's line: what moved, came, went


func _rw_print(rw: PackedInt64Array, i: int) -> void:
	var li := int(ad.eng.call("line_of", rw_key))
	if li < 0 or int(ad.eng.call("line_of", rw[i + 1])) != li:
		return
	var nb := int(rw[i + 4])
	var na := int(rw[i + 5])
	var bmap := {}
	for q in nb:
		bmap[rw[i + 6 + q * 2]] = rw[i + 7 + q * 2]
	var amap := {}
	for q in na:
		amap[rw[i + 6 + nb * 2 + q * 2]] = rw[i + 7 + nb * 2 + q * 2]
	var gone := []
	var came := []
	var moved := {}
	for u: int in bmap:
		if not amap.has(u):
			gone.append([u, bmap[u]])
		elif amap[u] != bmap[u]:
			var dd: int = amap[u] - bmap[u]
			moved[dd] = int(moved.get(dd, 0)) + 1
	for u: int in amap:
		if not bmap.has(u):
			came.append([u, amap[u]])
	print("rw t %d lane %d cause %d n %d->%d gone %s came %s moved %s (engine tick %d)" % [rw[i], rw[i + 1], rw[i + 2], nb, na,
		gone, came, moved, int(ad.eng.call("tick"))])
var c_ticks := {}  # (--obs-key with --causal) drawn tick -> steps back on that lane's line
var obs_key := -1  # (--obs-key=<lane key>) every record of that lane in the stream printed with its update's tick


var rs_on := false  # (--read-stats, with --key) reads / checks / walls of that lane's line per 300 ticks
var rs := {}
var ov_last := 0


func _read_stats(parts: Array) -> void:
	var li := int(ad.eng.call("line_of", dkey))
	if li < 0:
		return
	for m: Dictionary in parts:
		var b := int(m.get("k", 0)) / 300 * 300
		var r: Dictionary = rs.get(b, {"sl": 0, "pc": 0, "ew": 0, "fr": str(m.get("fr", "")), "sl_items": 0})
		var sl: Variant = m.get("sl")
		if sl is Array or sl is PackedInt64Array:
			var i := 0
			while i + 2 < sl.size():
				if int(ad.eng.call("line_of", int(sl[i]))) == li:
					r["sl"] += 1
					r["sl_items"] += int(sl[i + 2])
				i += 3 + int(sl[i + 2]) * 4
		var pc: Variant = m.get("pc")
		if pc is Array or pc is PackedInt64Array:
			for i in range(0, int(pc.size()) - 4, 5):
				if int(ad.eng.call("line_of", int(pc[i]))) == li:
					r["pc"] += 1
		var ew: Variant = m.get("ew")
		if ew is Array or ew is PackedInt64Array:
			for i in range(0, int(ew.size()) - 3, 4):
				if int(ad.eng.call("line_of", int(ew[i]))) == li:
					r["ew"] += 1
		if m.has("fr"):
			r["fr"] = "%s,%s r %s" % [m.get("fx"), m.get("fy"), m.get("fr")]
		var li_items: PackedInt64Array = ad.eng.call("line_items", li)
		var ov := 0
		var dup := {}
		var dups := 0
		for q in range(0, li_items.size(), 3):
			if dup.has(li_items[q]):
				dups += 1
			dup[li_items[q]] = true
			if q >= 3 and li_items[q + 1] - li_items[q - 2] < 64:
				ov += 1
		r["overlaps_max"] = maxi(int(r.get("overlaps_max", 0)), ov)
		r["dups_max"] = maxi(int(r.get("dups_max", 0)), dups)
		r["n_min"] = mini(int(r.get("n_min", 99999)), li_items.size() / 3)
		r["n_max"] = maxi(int(r.get("n_max", 0)), li_items.size() / 3)
		rs[b] = r


func _obs_print(parts: Array) -> void:
	for m: Dictionary in parts:
		var k := int(m.get("k", 0))
		var sl: Variant = m.get("sl")
		if sl is Array or sl is PackedInt64Array:
			var i := 0
			while i + 2 < sl.size():
				var cnt := int(sl[i + 2])
				if int(sl[i]) == obs_key:
					var ps := []
					for j in cnt:
						ps.append(int(sl[i + 3 + j * 4 + 2]))
					var ids := []
					for j in cnt:
						ids.append(int(sl[i + 3 + j * 4]))
					print("obs k %d sl t %d n %d pos %s ids %s; engine at %d: %s" % [k, int(sl[i + 1]), cnt, ps.slice(0, 4), ids.slice(0, 4),
						int(ad.eng.call("tick")), ad.eng.call("piece_items", obs_key)])
				i += 3 + cnt * 4
		var ew: Variant = m.get("ew")
		if ew is Array or ew is PackedInt64Array:
			for i in range(0, int(ew.size()) - 3, 4):
				if int(ew[i]) == obs_key:
					print("obs k %d ew t %d uid %d pos %d" % [k, int(ew[i + 1]), int(ew[i + 2]), int(ew[i + 3])])
		var pc: Variant = m.get("pc")
		if pc is Array or pc is PackedInt64Array:
			for i in range(0, int(pc.size()) - 4, 5):
				if int(pc[i]) == obs_key:
					print("obs k %d pc t %d n %d front %d back %d" % [k, int(pc[i + 1]), int(pc[i + 2]), int(pc[i + 3]), int(pc[i + 4])])


## (--causal) Frames as the client draws them, one a tick: the clock c runs to the update's tick k; before the update
## arrives the drawing is at min(c - causal, the engine's tick) on what the engine had, then the update is routed.
func _causal_before(parts: Array) -> void:
	var k := -1
	for m: Dictionary in parts:
		k = maxi(k, int(m.get("k", 0)))
	if c_clock < 0:
		c_clock = k
		return
	for c in range(c_clock + 1, k):
		_causal_draw(minf(float(c - causal), float(int(ad.eng.call("tick")))))
	c_clock = maxi(c_clock, k - 1)


func _causal() -> void:
	c_clock = maxi(c_clock, int(ad.eng.call("tick")))
	_causal_draw(float(int(ad.eng.call("tick")) - causal))


func _causal_draw(dt: float) -> void:
	if cdraw == null:
		cdraw = ClassDB.instantiate("BeltLinesDrawNative")
		cdraw.call("set_fast_capture", not extra_flags.has("--belt-v2-capture=old"))
		cdraw.call("set_back_hold", not extra_flags.has("--belt-v2-draw-back=old"))
		cdraw.call("set_sweep_first", not extra_flags.has("--belt-v2-sweep=old"))
		for fl: String in extra_flags:
			if fl.begins_with("--back-params="):
				var bp := fl.substr(14).split(",")
				cdraw.call("set_back_params", float(bp[0]), float(bp[1]), float(bp[2]))
		if cdraw.has_method("set_resync_touched"):
			cdraw.call("set_resync_touched", not extra_flags.has("--belt-v2-resync=all"))
		if gpu_parity:
			cdraw.call("set_draw_snap", true)
			cdraw.call("set_height", 0.2)
			cdraw2 = ClassDB.instantiate("BeltLinesDrawNative")
			cdraw2.call("set_fast_capture", not extra_flags.has("--belt-v2-capture=old"))
			cdraw2.call("set_back_hold", not extra_flags.has("--belt-v2-draw-back=old"))
			cdraw2.call("set_sweep_first", not extra_flags.has("--belt-v2-sweep=old"))
			if cdraw2.has_method("set_resync_touched"):
				cdraw2.call("set_resync_touched", not extra_flags.has("--belt-v2-resync=all"))
			cdraw2.call("set_draw_snap", true)
			cdraw2.call("set_gpu_snap", true)
			cdraw2.call("set_gpu_smooth_exact", true)
			cdraw2.call("set_gpu_mode", true)
			cdraw2.call("set_height", 0.2)
		elif resync_check:
			cdraw2 = ClassDB.instantiate("BeltLinesDrawNative")
			cdraw2.call("set_fast_capture", not extra_flags.has("--belt-v2-capture=old"))
			cdraw2.call("set_resync_touched", false)
			cdraw2.call("set_sweep_first", not extra_flags.has("--belt-v2-sweep=old"))
	if ad.generation != cgen:
		cgen = ad.generation
		cdraw.call("attach", ad.eng)
		cdraw.call("set_pieces", BeltItems.v2_pieces_meta(ad, 0.234))
		rc_prev_gen = int(ad.eng.call("tick"))  # (tables start again here: compared only after it)
		if cdraw2 != null:
			cdraw2.call("attach", ad.eng)
			cdraw2.call("set_pieces", BeltItems.v2_pieces_meta(ad, 0.234))
	if cdraw2 != null:
		# (--resync-check / --gpu-parity) keep both drawings synced to the exact same engine state
		cdraw2.call("capture")
	cdraw.call("capture")
	if resync_check and cdraw2 != null:
		var all_l := PackedInt64Array()
		for li2 in int(ad.eng.call("line_count")):
			all_l.append(li2)
		for back in [0, 6, 12]:
			var dtc := float(int(ad.eng.call("tick")) - back) - rc_frac
			if dtc < float(rc_prev_gen) + 1.0:
				continue
			var va: PackedFloat64Array = cdraw.call("items_at", dtc, all_l)
			var vb: PackedFloat64Array = cdraw2.call("items_at", dtc, all_l)
			rc_n += 1
			if rc_n % 7 != 0:
				continue
			# each drawing against the engine at that whole tick (place_at through the rewind window)
			for which in [0, 1]:
				var vv: PackedFloat64Array = va if which == 0 else vb
				for i in range(0, vv.size(), 7):
					var ep := int(ad.eng.call("place_at", int(vv[i + 1]), int(vv[i]), int(dtc)))
					if ep >= 0 and absf(float(ep) - vv[i + 2]) > 1.0e-3:
						if which == 0:
							rc_bad += 1
							if rc_bad <= 5:
								var now_t := int(ad.eng.call("tick"))
								ad.eng.call("rewind", now_t - int(dtc))
								var li_items: PackedInt64Array = ad.eng.call("line_items", int(vv[i + 1]))
								var rw_at := -1
								for q in range(0, li_items.size(), 3):
									if li_items[q] == int(vv[i]):
										rw_at = int(li_items[q + 1])
								ad.eng.call("step_to", now_t)
								print("resync-check: touched off the engine at %d: uid %d line %d drawn %.1f engine %d (rewound engine %d); engine t-2..t+2 %s, drawn %s, line %s" % [int(dtc), int(vv[i]), int(vv[i + 1]), vv[i + 2], ep, rw_at, _rc_engine_seq(int(vv[i + 1]), int(vv[i]), int(dtc)), _rc_drawn_seq(int(vv[i + 1]), int(vv[i]), int(dtc)), ad.eng.call("line_info", int(vv[i + 1]))])
								if cdraw.has_method("item_debug"):
									print("  item history: %s" % [cdraw.call("item_debug", int(vv[i]))])
						else:
							rc_bad_all += 1
						break
	var st := ""
	for s: String in windows:
		var w: Array = windows[s]
		if dt >= float(w[0]) and dt <= float(w[1]):
			st = s
	if st == "":
		return
	var want := PackedInt64Array()
	var seen := {}
	var keys_of: Dictionary = tr_keys[st]
	for kk: int in keys_of.values():
		if ad.has_v2(kk):
			var li := int(ad.eng.call("line_of", kk))
			if li >= 0 and not seen.has(li):
				seen[li] = true
				want.append(li)
	if want.is_empty():
		return
	if c_node:
		# (--causal-node) the drawing node as the client runs it (GDScript, ItemCards' uploads), timed, on the lines
		# the client draws (every line on v2 in the bridge's square)
		if cnode == null:
			cnode = BeltLinesDraw.new()
			(cnode.get("native") as RefCounted).call("set_fast_capture", not extra_flags.has("--belt-v2-capture=old"))
			(cnode.get("native") as RefCounted).call("set_resync_touched", not extra_flags.has("--belt-v2-resync=all"))
			(cnode.get("native") as RefCounted).call("set_frame_lean", not extra_flags.has("--belt-v2-frame-lean=off"))
			(cnode.get("native") as RefCounted).call("set_back_hold", not extra_flags.has("--belt-v2-draw-back=old"))
			(cnode.get("native") as RefCounted).call("set_sweep_first", not extra_flags.has("--belt-v2-sweep=old"))
			for fl: String in extra_flags:
				if fl.begins_with("--belt-v2-chunk="):
					(cnode.get("native") as RefCounted).call("set_chunk", 16384 if fl.ends_with("=old") else fl.substr(16).to_int())
			root.add_child(cnode)
		if ad.generation != cnode_gen:
			cnode_gen = ad.generation
			cnode.call("attach", ad.eng)
			cnode.call("set_pieces", BeltItems.v2_pieces_meta(ad, 0.234))
			cnode.call("set_height", 0.2)
		# (the tables brought up first, outside the timing: in game the engine's worker captures, --belt-v2-async)
		(cnode.get("native") as RefCounted).call("capture")
		var t0 := Time.get_ticks_usec()
		var cv := Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6)
		if c_view and C_AT.has(st):
			# (--causal-view) about the harness's view at the station: the camera 16 tiles up over the character
			var at: Vector2 = C_AT[st]
			cv = Vector4(at.x - 18.0, at.y - 12.0, at.x + 18.0, at.y + 12.0)
		for fi in c_frames:
			# (--causal-frames=<n>) n frames a tick at fractional clocks, as a client drawing faster than 60 fps
			cnode.call("frame", ad.lines_drawn(), dt + float(fi) / float(c_frames), null, cv)
		var us := (Time.get_ticks_usec() - t0) / c_frames
		if timing_on:
			t_node_us.append(us)
		var rr: Dictionary = c_res.get(st, {"draws": 0, "items": 0, "back": 0, "stand": 0, "back_items": {}})
		rr["node_us"] = int(rr.get("node_us", 0)) + us
		rr["node_n"] = int(rr.get("node_n", 0)) + 1
		c_res[st] = rr
	if gpu_parity and cdraw2 != null:
		_gpu_parity_step(dt, want, st)
	else:
		cdraw.call("frame", want, dt)
		if cdraw2 != null:
			cdraw2.call("frame", want, dt)
	var v: PackedFloat64Array = cdraw.call("items_at", dt, want)
	var r: Dictionary = c_res.get(st, {"draws": 0, "items": 0, "back": 0, "stand": 0, "back_items": {}})
	r["draws"] += 1
	var now := {}
	var bi: Dictionary = r["back_items"]
	for i in range(0, v.size(), 7):
		var uid := int(v[i])
		var li := int(v[i + 1])
		var pl := v[i + 2]
		now[uid] = [li, pl]
		r["items"] += 1
		var last: Variant = c_last.get(uid)
		if last == null or pl < 0.0 or float(last[1]) < 0.0 or int(last[0]) != li:
			continue
		var d := pl - float(last[1])
		if d > 2.0 and d < 1024.0:
			r["back"] += 1
			bi[uid] = true
			var lp: PackedInt64Array = ad.eng.call("line_pieces", li)
			var fk: int = lp[0] if lp.size() > 0 else -1
			c_line[fk] = int(c_line.get(fk, 0)) + 1
			if fk == obs_key:
				c_ticks[int(dt)] = int(c_ticks.get(int(dt), 0)) + 1
		elif d == 0.0:
			r["stand"] += 1
	c_last = now
	c_res[st] = r


## Station ticks up to the engine's tick - margin, each at its own tick (back through the rewind window, then on to
## where the engine was: the same events replay, so the same state).
func _score(upto_limit: int = -1) -> int:
	var eng: RefCounted = ad.eng
	var now := int(eng.call("tick"))
	var upto := (now - margin) if upto_limit < 0 else mini(upto_limit, now - margin if upto_limit >= now else upto_limit)
	if upto <= scored_to:
		return 0
	var first := scored_to + 1
	var want := {}
	for s: String in windows:
		var w: Array = windows[s]
		for t in range(maxi(first, int(w[0])), mini(upto, int(w[1])) + 1):
			want[t] = s
	scored_to = upto
	if want.is_empty():
		return 0
	var ts: Array = want.keys()
	ts.sort()
	var held := int(eng.call("held"))
	var reach := now - held
	var kept: Array = []
	for t: int in ts:
		if t >= reach:
			kept.append(t)
		else:
			unscored += 1
			if score_window and ((score_from < 0 and t > int(windows[want[t]][0]) + 40) or (score_from >= 0 and t >= score_from and t <= score_to)):
				score_win_unscored += 1
				print("  score-window UNSCORED t %d (< reach %d, now %d, held %d)" % [t, reach, now, held])
	if kept.is_empty():
		return 0
	eng.call("rewind", now - int(kept[0]))
	for t: int in kept:
		eng.call("step_to", t)
		if score_window and score_from >= 0 and t >= score_from and t <= score_to:
			score_win_scored += 1
		_score_tick(want[t], t)
		scored_ticks += 1
	eng.call("step_to", now)
	if draw_on:
		_draw_score(kept)
	return kept.size()


func _draw_score(kept: Array) -> void:
	if draw == null:
		draw = BeltLinesDraw.new()
		root.add_child(draw)
	if not draw.call("available"):
		return
	if ad.generation != draw_gen:
		draw_gen = ad.generation
		draw.call("attach", ad.eng)
		draw.call("set_pieces", BeltItems.v2_pieces_meta(ad, 0.234))
		draw.call("set_height", 0.2)
	for t: int in kept:
		var g: Variant = draw_game.get(t)
		draw_game.erase(t)
		if g == null:
			continue
		draw.call("frame", ad.lines_drawn(), float(t), null)
		var pts: Array = draw.call("truth_points", PackedFloat32Array([-1.0e6, -1.0e6, 1.0e6, 1.0e6]))
		var xs := PackedInt32Array()
		var zs := PackedInt32Array()
		var grid := {}  # cell (128 units) -> indices
		for kk: Array in pts:
			var xz: PackedInt32Array = kk[1]
			for q in range(0, xz.size() - 1, 2):
				var c := Vector2i(xz[q] >> 7, xz[q + 1] >> 7)
				if not grid.has(c):
					grid[c] = []
				(grid[c] as Array).append(xs.size())
				xs.append(xz[q])
				zs.append(xz[q + 1])
		var st: String = g[0]
		if draw_lane >= 0 and ad.has_lane(draw_lane):
			var lm: PackedInt64Array = ad.lane_rec(draw_lane)
			var x0 := mini(int(lm[4]), int(lm[8])) - 40
			var x1 := maxi(int(lm[4]), int(lm[8])) + 40
			var z0 := mini(int(lm[5]), int(lm[9])) - 40
			var z1 := maxi(int(lm[5]), int(lm[9])) + 40
			var on := []
			for i in xs.size():
				if xs[i] >= x0 and xs[i] <= x1 and zs[i] >= z0 and zs[i] <= z1:
					on.append(zs[i] if x1 - x0 < z1 - z0 else xs[i])
			on.sort()
			print("draw-lane t %d: drawn %s game %s" % [t, on, (g[1] as Dictionary).get(draw_lane)])
			if on.size() < 3:
				var pe: PackedInt64Array = ad.eng.call("piece_items", draw_lane)
				for q in range(0, pe.size(), 4):
					var dbg: Array = draw.call("item_debug", pe[q]) if draw.has_method("item_debug") else (draw.get("native") as Object).call("item_debug", pe[q])
					var last: Variant = dbg[dbg.size() - 1] if dbg.size() > 0 else null
					print("    engine item %d at %d (line %d): drawing hist n %d last %s" % [pe[q], pe[q + 3], int(ad.eng.call("find_uid", pe[q])), dbg.size(), last])
				var nat2: Object = draw.get("native")
				var ia: PackedFloat64Array = nat2.call("items_at", float(t), PackedInt64Array())
				var dl_line := int(ad.eng.call("line_of", draw_lane))
				var on_l := []
				for q in range(0, ia.size(), 7):
					if int(ia[q + 1]) == dl_line:
						on_l.append([int(ia[q]), int(ia[q + 2]), int(ia[q + 6])])
				print("    drawing items on line %d at %d: %s" % [dl_line, t, on_l])
		if not draw_res.has(st):
			var k0: int = (g[1] as Dictionary).keys()[0]
			var lm0: PackedInt64Array = ad.lane_rec(k0)
			var near_rows := []
			for i in xs.size():
				if absi(zs[i] - int(lm0[5])) < 200 and absi(xs[i] - int(lm0[4])) < 600:
					near_rows.append([xs[i], zs[i]])
			print("draw sample t %d: %d drawn, near the lane %s; game lane %s items %s meta %s" % [t, xs.size(),
				near_rows, k0, g[1][k0], lm0])
		var r: Dictionary = draw_res.get(st, {"n": 0, "near": 0, "leads": PackedInt32Array()})
		var lanes_t: Dictionary = g[1]
		for key: int in lanes_t:
			var m: PackedInt64Array = ad.lane_rec(key)
			var dx := float(m[8] - m[4])
			var dz := float(m[9] - m[5])
			var ln := maxf(1.0, Vector2(dx, dz).length())
			var tr: PackedInt64Array = lanes_t[key]
			for q in range(1, tr.size(), 2):
				var f := float(tr[q]) / maxf(1.0, float(m[2] - 1))
				var gx := float(m[4]) + dx * f
				var gz := float(m[5]) + dz * f
				var best := 1.0e9
				var bi := -1
				var gc := Vector2i(int(gx) >> 7, int(gz) >> 7)
				for ox in [-1, 0, 1]:
					for oz in [-1, 0, 1]:
						var cell: Variant = grid.get(gc + Vector2i(ox, oz))
						if cell == null:
							continue
						for i: int in cell:
							var dd := absf(xs[i] - gx) + absf(zs[i] - gz)
							if dd < best:
								best = dd
								bi = i
				r["n"] += 1
				if bi >= 0 and best <= 64.0:
					r["near"] += 1
					# lead: drawn minus game along the way to the exit (towards x0, z0)
					var lead := -((xs[bi] - gx) * dx + (zs[bi] - gz) * dz) / ln
					var ls: PackedInt32Array = r["leads"]
					ls.append(roundi(lead))
					r["leads"] = ls
		draw_res[st] = r


func _score_tick(s: String, t: int) -> void:
	if free_from >= 0 and t >= free_from:
		free_from = -1
		ad.eng.call("set_compare_only", true)
		print("free from t %d" % t)
	var lanes: Variant = _truth_at(s, t)
	if lanes == null:
		return
	var full_k := {}
	for fkey: int in (lanes as Dictionary):
		var flm: PackedInt64Array = ad.lane_rec(fkey)
		if flm.is_empty():
			continue
		var fn := maxi(1, int(flm[2]) / 64)
		if (lanes[fkey] as PackedInt64Array).size() / 2 >= fn:
			full_k[fkey] = true
	full_at[t] = full_k
	if answer_mode != "" and not answer_wait.is_empty():
		# (--answer-asks) the asks due by this tick answered from the truth at it, given to the next update as reads
		for key: int in answer_wait.keys():
			if int(answer_wait[key]) + answer_lat > t:
				continue
			answer_wait.erase(key)
			var gl: Variant = (lanes as Dictionary).get(key)
			if gl == null:
				continue
			var g4: PackedInt64Array = gl
			var its4 := PackedInt64Array()
			var ok := true
			for q in range(0, g4.size(), 2):
				var ks: Variant = uid_ks.get(g4[q])
				if ks == null:
					ok = false
					break
				its4.append_array(PackedInt64Array([g4[q], int(ks) / 65536, g4[q + 1], int(ks) % 65536]))
			if ok:
				answer_out.append([key, t, its4])
				answered += 1
	var r: Dictionary = res[s]
	r["ticks"] += 1
	var eng: RefCounted = ad.eng
	if line_off_on and lo_acc[1] > 0 and (t % dkey_every == 0):
		print("line-off t %d: %d of %d items off on --key's line" % [t, lo_acc[0], lo_acc[1]])
	if line_off_on and t % dkey_every == 0:
		lo_acc = [0, 0, -1]
	if dkey >= 0 and lanes is Dictionary and not net_ticks.is_empty() and int(net_ticks.keys().min()) <= t:
		net_ticks.erase(int(net_ticks.keys().min()))
		_net(eng, lanes, t, int(eng.call("line_of", dkey)))
	if prov_every > 0 and t % prov_every == 0:
		var al: PackedInt64Array = eng.call("items")
		var np := 0
		var np49 := 0
		for i in range(0, al.size(), 5):
			if (al[i] >> 51) & 1 == 1:
				np += 1
				if (al[i] >> 49) & 1 == 1:
					np49 += 1
		print("prov t %d: %d provisional of %d items (%d temporary)" % [t, np, al.size() / 5, np49])
	if track_key >= 0:
		var tl := int(eng.call("line_of", track_key))
		var lg: PackedInt64Array = eng.call("ledger", tl) if tl >= 0 else PackedInt64Array()
		if lg.size() > 0 and track_prev.size() == lg.size() and lg != track_prev:
			var d := []
			var names := ["n", "put", "hand", "inrb", "take", "ohand", "front", "outrb", "incr", "outcr", "inj", "outj", "inb", "outb"]
			for i in lg.size():
				if lg[i] != track_prev[i]:
					d.append("%s%+d" % [names[i], lg[i] - track_prev[i]])
			print("track t %d line %d count %d: %s" % [t, tl, lg[0], " ".join(d)])
		track_prev = lg
		# (round 7) the uids the line lost or gained since the last scored tick, and where the game has them now
		var now_u := {}
		if tl >= 0:
			for pk: int in (eng.call("line_pieces", tl) as PackedInt64Array):
				var hv: PackedInt64Array = eng.call("piece_items", pk)
				for q in range(0, hv.size(), 4):
					now_u[hv[q]] = pk
		if not track_uids.is_empty() and lanes is Dictionary:
			var gat := {}
			for gk: int in lanes:
				var gtr: PackedInt64Array = lanes[gk]
				for q in range(0, gtr.size(), 2):
					gat[gtr[q]] = [gk, gtr[q + 1]]
			for u: int in track_uids:
				if not now_u.has(u):
					var gw: Variant = gat.get(u)
					var wh := "game: not in view"
					if gw != null:
						var gl := int(eng.call("line_of", int(gw[0])))
						wh = "game: key %d pos %d (%s)" % [gw[0], gw[1], "this line" if gl == tl else "line %d" % gl]
					print("track-lost t %d uid %d from key %d; %s" % [t, u, track_uids[u], wh])
			for u: int in now_u:
				if not track_uids.has(u):
					var gw2: Variant = gat.get(u)
					print("track-gain t %d uid %d at key %d; game %s" % [t, u, now_u[u], "not in view" if gw2 == null else "key %d pos %d" % [gw2[0], gw2[1]]])
		if tl >= 0 and t % 30 == 0:
			for si5 in int(eng.call("side_count")):
				var sf5: PackedInt64Array = eng.call("side_info", si5)
				if sf5.size() > 5 and (int(sf5[4]) == tl or int(sf5[5]) == tl or int(sf5[2]) == tl or int(sf5[3]) == tl):
					var ins := []
					for ii5 in [2, 3]:
						if int(sf5[ii5]) >= 0:
							ins.append(eng.call("line_info", int(sf5[ii5])))
					var hl := []
					for q5 in range(19, sf5.size(), 4):
						if int(sf5[q5 + 2]) < 0 or int(sf5[q5 + 2]) >= t - 60:
							hl.append([sf5[q5], int(sf5[q5 + 1]) - t, -1 if int(sf5[q5 + 2]) < 0 else int(sf5[q5 + 2]) - t, sf5[q5 + 3]])
					print("track-s t %d side %d cross %d holds %s ins %s out-back %s" % [t, si5, sf5[13], hl, ins, (eng.call("piece_items", int((eng.call("line_pieces", tl) as PackedInt64Array)[-1])) as PackedInt64Array).size() / 4])
		if lanes is Dictionary and t % 300 == 0 and tl >= 0:
			var gin := 0
			var ein := 0
			var eout := 0
			var npv := 0
			var lp3: PackedInt64Array = eng.call("line_pieces", tl)
			for pk: int in lp3:
				var hv3: PackedInt64Array = eng.call("piece_items", pk)
				if lanes.has(pk):
					npv += 1
					gin += (lanes[pk] as PackedInt64Array).size() / 2
					ein += hv3.size() / 4
				else:
					eout += hv3.size() / 4
			if t % 1800 == 0 and lp3.size() > 0:
				var bk := int(lp3[lp3.size() - 1])
				var fe := []
				for k2: int in ad.lane_keys():
					if int((ad._rt.call("link_of", k2) as PackedInt64Array)[0]) == bk:
						fe.append([k2, ad.has_v2(k2), ad.lane_rec(k2)])
				for si3 in int(eng.call("side_count")):
					var sf: PackedInt64Array = eng.call("side_info", si3)
					if sf.size() > 5 and (int(sf[4]) == tl or int(sf[5]) == tl):
						print("track-side t %d side %d info %s" % [t, si3, sf])
						for ii in [2, 3]:
							var il := int(sf[ii])
							if il < 0:
								continue
							var ilp: PackedInt64Array = eng.call("line_pieces", il)
							var gi := 0
							var giv := 0
							var ei := 0
							for pk4: int in ilp:
								ei += (eng.call("piece_items", pk4) as PackedInt64Array).size() / 4
								if lanes.has(pk4):
									giv += 1
									gi += (lanes[pk4] as PackedInt64Array).size() / 2
							print("  in %d line %d info %s: pieces %d in view %d, game %d, engine %d, front lm %s" % [ii - 2, il, eng.call("line_info", il), ilp.size(), giv, gi, ei, ad.lane_rec(int(ilp[0])) if ilp.size() > 0 else null])
				print("track-back t %d back %d lm %s on_v2 %s game %s engine %s feeders-in %s" % [t, bk, ad.lane_rec(bk), ad.has_v2(bk), lanes.get(bk), eng.call("piece_items", bk), fe])
			print("track-count t %d line %d: pieces %d (%d in view), game in view %d, engine in view %d, engine out of view %d, feeders %s" % [t, tl, lp3.size(), npv, gin, ein, eout, eng.call("line_info", tl)])
		track_uids = now_u
	if census_every > 0 and lanes is Dictionary and t - census_last >= census_every:
		census_last = t
		_census(eng, lanes, t)
	if dkey >= 0 and dump_ticks.has(t):
		var dli := int(eng.call("line_of", dkey))
		var dlp: PackedInt64Array = eng.call("line_pieces", dli) if dli >= 0 else PackedInt64Array()
		print("dump t %d line %d info %s" % [t, dli, eng.call("line_info", dli)])
		var jn: PackedInt64Array = eng.call("line_junction", dli)
		if jn.size() > 0 and int(jn[0]) >= 0 and int((eng.call("line_info", dli) as PackedInt64Array)[2]) == 4:
			var si: PackedInt64Array = eng.call("side_info", int(jn[0]))
			print("  side %s" % [si])
			for oi in [2, 3, 4, 5]:
				var ol := int(si[oi])
				if ol < 0:
					continue
				var op: PackedInt64Array = eng.call("line_pieces", ol)
				print("  %s line %d info %s pieces %d" % ["in" if oi < 4 else "out", ol, eng.call("line_info", ol), op.size()])
				for pk2: int in [op[0], op[op.size() - 1]] if op.size() > 0 else []:
					var hv2: PackedInt64Array = eng.call("piece_items", pk2)
					var eo2 := []
					for q in range(0, hv2.size(), 4):
						eo2.append([hv2[q], hv2[q + 3]])
					print("    piece %d lm %s game %s engine %s" % [pk2, ad.lane_rec(pk2), lanes.get(pk2), eo2])
		var dinf: PackedInt64Array = eng.call("line_info", dli)
		var nl := int(dinf[3]) if dinf.size() > 3 and int(dinf[2]) == 3 else -1
		var hops := 0
		while nl >= 0 and hops < 12:
			# (an END_NEXT line) the lines it runs into, game and engine
			var np2: PackedInt64Array = eng.call("line_pieces", nl)
			var ninf: PackedInt64Array = eng.call("line_info", nl)
			print("  next line %d info %s" % [nl, ninf])
			for pk5: int in np2.slice(maxi(0, np2.size() - 3)):
				var hv6: PackedInt64Array = eng.call("piece_items", pk5)
				var e6 := []
				for q in range(0, hv6.size(), 4):
					e6.append([hv6[q], hv6[q + 3]])
				print("    piece %d lm %s game %s engine %s" % [pk5, ad.lane_rec(pk5), lanes.get(pk5), e6])
			nl = int(ninf[3]) if ninf.size() > 3 and int(ninf[2]) == 3 else -1
			hops += 1
		for pk: int in dlp:
			var g: Variant = lanes.get(pk)
			var hv: PackedInt64Array = eng.call("piece_items", pk)
			var eo := []
			for q in range(0, hv.size(), 4):
				eo.append([hv[q], hv[q + 3]])
			print("  piece %d lm %s game %s engine %s" % [pk, ad.lane_rec(pk), g, eo])
		# the game's items on this line that the engine has not on it: where the engine has them, where the game first had them
		var eng_on := {}
		for pk: int in dlp:
			var hv3: PackedInt64Array = eng.call("piece_items", pk)
			for q in range(0, hv3.size(), 4):
				eng_on[hv3[q]] = true
		var miss := PackedStringArray()
		for pk: int in dlp:
			var g3: Variant = lanes.get(pk)
			if g3 == null:
				continue
			var gt: PackedInt64Array = g3
			for q in range(0, gt.size(), 2):
				if not eng_on.has(gt[q]):
					var fl := int(eng.call("find_uid", gt[q]))
					miss.append("%d@%d:%d engine line %d %s first %s" % [gt[q], pk, gt[q + 1], fl,
						str(eng.call("line_info", fl)) if fl >= 0 else "-", str(first_seen.get(gt[q]))])
		print("  missing on the line (%d): %s" % [miss.size(), "; ".join(miss.slice(0, 20))])
	for tu: int in trace_uids:
		var gk := -1
		var gp := -1
		for lk: int in lanes:
			var lt: PackedInt64Array = lanes[lk]
			for q in range(0, lt.size(), 2):
				if lt[q] == tu:
					gk = lk
					gp = lt[q + 1]
					break
			if gk >= 0:
				break
		var el := int(eng.call("find_uid", tu))
		var ek := -1
		var ep := -1
		if el >= 0:
			var elp: PackedInt64Array = eng.call("line_pieces", el)
			for pk4: int in elp:
				var hv4: PackedInt64Array = eng.call("piece_items", pk4)
				for q in range(0, hv4.size(), 4):
					if hv4[q] == tu:
						ek = pk4
						ep = hv4[q + 3]
		var sig := "%d:%d|%d:%d:%d" % [gk, gp, el, ek, ep]
		var last: String = str(trace_last.get(tu, ""))
		# print a change of lane or of line, and every 30 ticks
		var sk := "%d|%d:%d" % [gk, el, ek]
		if last != sk or t % 30 == 0:
			print("uid %d t %d: game %d:%d engine line %d piece %d:%d" % [tu, t, gk, gp, el, ek, ep])
		trace_last[tu] = sk
		if sig == "":
			pass
	if seam_key >= 0:
		_seam(lanes, t)
	if tick_off_every > 0 and (t - int(windows[s][0])) % tick_off_every == 0:
		if tick_acc[1] > 0:
			print("tick-off t %d (+%d): %d of %d item-ticks off since the last" % [t, t - int(windows[s][0]), tick_acc[0], tick_acc[1]])
		tick_acc = [0, 0]
	if heads_at >= 0 and (t == heads_at - 1 or t == heads_at):
		_heads(lanes, t)
	if not side_trace.is_empty() and t >= int(side_trace[2]) and t < int(side_trace[2]) + int(side_trace[3]):
		_side_trace_tick(lanes, t)
	if cause_every > 0 and (t + 1) % cause_every == 0:
		cause_tick_before = {}
		for ck0: int in lanes:
			if ad.has_v2(ck0):
				cause_tick_before[ck0] = [lanes[ck0], ad.eng.call("piece_items", ck0)]
	if cause_every > 0 and t % cause_every == 0:
		_cause(lanes, t)
	if classify_every > 0 and t % classify_every == 0:
		_classify(lanes, t)
	if hold_audit:
		_hold_audit(lanes, t)
	if dump_key != 0 and t % 600 == 0:
		_dump_line(lanes, t)
	for key: int in lanes:
		r["lanes"] += 1
		if not ad.has_v2(key):
			continue
		r["v2_lanes"] += 1
		var tr: PackedInt64Array = lanes[key]
		if sched_log_path != "":
			for q in range(0, tr.size(), 2):
				if not first_seen.has(tr[q]):
					first_seen[tr[q]] = [t, key, tr[q + 1]]
		if draw_on and int(ad.lane_rec(key)[1]) == 1:
			if not draw_game.has(t):
				draw_game[t] = [s, {}]
			draw_game[t][1][key] = tr.duplicate()
		var have: PackedInt64Array = eng.call("piece_items", key)  # [uid, kind, stack, pos]
		var at := {}
		for q in range(0, have.size(), 4):
			at[have[q]] = have[q + 3]
		var seen := 0
		var id0: int = int(r["id_only"])
		var places := {}
		for q in range(3, have.size(), 4):
			places[have[q]] = true
		for q in range(0, tr.size(), 2):
			var p: Variant = at.get(tr[q])
			if p != null and int(p) == tr[q + 1]:
				seen += 1
			elif places.has(tr[q + 1]):
				r["id_only"] += 1  # the engine has an item at the game's place, by another id
		if coherence:
			_coherence_lane(s, key, t, tr, at)
		r["items"] += tr.size() / 2
		r["off"] += tr.size() / 2 - seen
		if split_lanes > 0:
			var part := "up" if up_keys.has(key) else "region"
			var ua: Array = up_acc.get(part, [0, 0, 0])
			ua[0] += tr.size() / 2
			ua[1] += tr.size() / 2 - seen
			ua[2] += int(r["id_only"]) - id0
			up_acc[part] = ua
		r["phantom"] += have.size() / 4 - seen
		if show_lines > 0:
			var li := int(eng.call("line_of", key))
			var lp: PackedInt64Array = eng.call("line_pieces", li)
			var fk: int = lp[0] if lp.size() > 0 else -1
			var e: Array = off_by_line.get(fk, [0, 0, str(eng.call("line_info", li))])
			e[0] += tr.size() / 2 - seen
			e[1] += tr.size() / 2
			off_by_line[fk] = e
		if dline_n > 0 and seen < tr.size() / 2 and int(eng.call("line_of", key)) == int(eng.call("line_of", dkey)):
			dline_n -= 1
			print("off: lane %d t %d\n  game   %s\n  engine %s" % [key, t, tr, have])
		if line_off_on and int(eng.call("line_of", key)) == int(eng.call("line_of", dkey)):
			lo_acc[0] += tr.size() / 2 - seen
			lo_acc[1] += tr.size() / 2
			if key == dkey:
				lo_acc[2] = t
		if diff_line >= 0 and int(eng.call("line_of", key)) == int(eng.call("line_of", diff_line)):
			# (--diff-line) each game item: the engine's place minus the game's on the same lane, or not there
			var ours := 0
			for q in range(0, have.size(), 4):
				if have[q] >= PROV_BIT:
					ours += 1
			diff_hist["ours"] = int(diff_hist.get("ours", 0)) + ours
			for q in range(0, tr.size(), 2):
				var p2: Variant = at.get(tr[q])
				var dk: String = "gone" if p2 == null else str(int(p2) - int(tr[q + 1]))
				diff_hist[dk] = int(diff_hist.get(dk, 0)) + 1
				var dp: Array = diff_piece.get(key, [0, 0])
				dp[0] += 1
				if dk != "0":
					dp[1] += 1
				diff_piece[key] = dp
				if diverge_n > 0 and p2 != null:
					var dd := int(p2) - int(tr[q + 1])
					var was := int(diff_prev.get(tr[q], 0))
					diff_prev[tr[q]] = dd
					if dd != 0 and was == 0 and t >= diverge_from:
						diverge_n -= 1
						print("diverge t %d lane %d uid %d: engine %d game %d\n  game   %s\n  engine %s" % [t, key, tr[q], int(p2),
							tr[q + 1], tr, have])
		if tick_off_every > 0:
			tick_acc[0] += tr.size() / 2 - seen
			tick_acc[1] += tr.size() / 2
		if key == dkey and t % dkey_every == 0:
			print("lane %d t %d\n  game   %s\n  engine %s (line info %s)" % [key, t, tr, have,
				eng.call("line_info", int(eng.call("line_of", key)))])


## (--seam) Each item's line place on --seam's ring, game and engine, and when it has come round the cut since it was
## last seen (its place rose): its advance (place before + length - place now) less the line's speed times the ticks.
func _seam(lanes: Dictionary, t: int) -> void:
	var eng: RefCounted = ad.eng
	var li := int(eng.call("line_of", seam_key))
	if li < 0:
		return
	var lp: PackedInt64Array = eng.call("line_pieces", li)
	var inf: PackedInt64Array = eng.call("line_info", li)
	var off := {}
	var o := 0
	for pk: int in lp:
		off[pk] = o
		o += int(ad.lane_rec(pk)[2])
	var ln := o
	var sp := int(inf[0])
	if seam_dump.has(t):
		var gl := []
		var el := []
		for key: int in lanes:
			if not off.has(key):
				continue
			var tr2: PackedInt64Array = lanes[key]
			for q in range(0, tr2.size(), 2):
				gl.append([int(off[key]) + int(tr2[q + 1]), tr2[q]])
		for pk: int in lp:
			var hv: PackedInt64Array = eng.call("piece_items", pk)
			for q in range(0, hv.size(), 4):
				el.append([int(off[pk]) + int(hv[q + 3]), hv[q]])
		gl.sort()
		el.sort()
		print("seam dump t %d game %s" % [t, gl])
		print("seam dump t %d engine %s" % [t, el])
	for key: int in lanes:
		if not off.has(key):
			continue
		var tr: PackedInt64Array = lanes[key]
		var have: PackedInt64Array = eng.call("piece_items", key)
		for side: String in ["g", "e"]:
			var n := tr.size() / 2 if side == "g" else have.size() / 4
			for q in n:
				var u := tr[q * 2] if side == "g" else have[q * 4]
				var pl := int(off[key]) + int(tr[q * 2 + 1] if side == "g" else have[q * 4 + 3])
				var sk := side + str(u)
				var was: Variant = seam_last.get(sk)
				if was != null and pl > int(was[1]) + 64 and t - int(was[0]) > 2:
					var ex := int(was[1]) + ln - pl - sp * (t - int(was[0]))
					var h: Dictionary = seam_hist[side]
					h[ex] = int(h.get(ex, 0)) + 1
					seam_ex[side + str(u)] = [ex, int(was[0]), int(was[1]), t, pl]
					var other: Variant = seam_ex.get(("e" if side == "g" else "g") + str(u))
					if other != null and int(other[0]) != ex and seam_print > 0:
						seam_print -= 1
						print("seam uid %d: %s extra %d (t %d place %d -> t %d place %d), other %s" % [u, side, ex, int(was[0]), int(was[1]), t, pl, other])
				seam_last[sk] = [t, pl]


## (--classify) Each game item of a v2 lane the engine hasn't at its place, by kind: `id` the engine has another item at
## that place on the lane, `phase` the item on the lane under a gap off, `slot` on the lane a gap or more off, `piece` on
## another lane of the same line, `line` on another line, `gone` nowhere; by the line's end (sink, dead, next, split,
## side, observed) and whether the game moved the lane since the tick before (`mv`, `st`). Phantoms apart.
var cls_prev := {}
var lead_sign := false  # (--lead-sign) piece/slot/phase classes split by the engine ahead (+) / behind (-)
var line_pcs := {}


## (--cause, round 18) Each line's cause class, from the chain of lines it is stitched into (END_NEXT): the chain's
## last line ends at a splitter input / a side-load / elsewhere (sink, dead, the loaded area's edge); a chain holding a
## line side-loaded onto, or starting at a splitter output, says so; lanes a drill or inserter puts onto (the adapter's
## learnt spots) are counted apart. Item-ticks off by place (no engine item at the game's place) by class.
func _cause_roles() -> void:
	var eng: RefCounted = ad.eng
	cause_role.clear()
	var n: int = eng.call("line_count")
	var split_in := {}
	var split_out := {}
	for si in int(eng.call("side_count")):
		var inf: PackedInt64Array = eng.call("side_info", si)
		if inf.size() >= 6:
			split_in[int(inf[2])] = true
			split_in[int(inf[3])] = true
			split_out[int(inf[4])] = true
			split_out[int(inf[5])] = true
	var side_line := {}
	var main_line := {}
	for ji in int(eng.call("join_count")):
		var jf: PackedInt64Array = eng.call("join_info", ji)
		if jf.size() >= 4:
			side_line[int(jf[2])] = true
			main_line[int(jf[3])] = true
	var nxt := {}
	var prev := {}
	for li in n:
		var inf: PackedInt64Array = eng.call("line_info", li)
		if inf.size() > 3 and int(inf[2]) == 3 and int(inf[3]) >= 0:
			nxt[li] = int(inf[3])
			prev[int(inf[3])] = int(prev.get(int(inf[3]), 0)) + 1
	for li in n:
		# forward to the chain's last line, back to its first (single feeders only)
		var chain := [li]
		var cur := li
		var guard := 0
		while nxt.has(cur) and guard < 64:
			cur = int(nxt[cur])
			chain.append(cur)
			guard += 1
		var last := cur
		var firsts := [li]
		var stack := [li]
		guard = 0
		while not stack.is_empty() and guard < 256:
			var c: int = stack.pop_back()
			guard += 1
			for lj: int in nxt:
				if int(nxt[lj]) == c and not firsts.has(lj):
					firsts.append(lj)
					stack.append(lj)
		var all := chain + firsts
		var edge := false
		for fl: int in firsts:
			var has_feed := false
			for lj: int in nxt:
				if int(nxt[lj]) == fl:
					has_feed = true
			if has_feed or split_out.has(fl):
				continue
			var fp: PackedInt64Array = eng.call("line_pieces", fl)
			if fp.is_empty():
				continue
			var rec: PackedInt64Array = ad.lane_rec(int(fp[fp.size() - 1]))
			if rec.size() > 9 and ad.square.z > 0.0:
				var ex := float(rec[8]) / 256.0
				var ey := float(rec[9]) / 256.0
				var dd := maxf(absf(ex - ad.square.x), absf(ey - ad.square.y))
				if dd >= ad.square.z - 3.0:
					edge = true
		cause_start[li] = edge
		var cls_name := ""
		var linf: PackedInt64Array = eng.call("line_info", last)
		var end := int(linf[2]) if linf.size() > 2 else -1
		var has_main := false
		var has_sout := false
		for x: int in all:
			has_main = has_main or main_line.has(x)
			has_sout = has_sout or split_out.has(x)
		if end == 4 or split_in.has(last):
			cls_name = "splitter input"
		elif end == 5 or side_line.has(last):
			cls_name = "side-loading"
		elif has_main:
			cls_name = "side-loaded onto"
		elif has_sout:
			cls_name = "splitter output"
		else:
			cls_name = ["edge/dead", "sink", "observed", "next", "split", "side"][clampi(end, 0, 5)]
		if chain.size() > 1 or firsts.size() > 1:
			cls_name += " (joined lines)"
		if li != last:
			cls_name += ", upstream"
		cause_role[li] = cls_name
		var dist := 0
		for ci in range(1, chain.size()):
			var pinf: PackedInt64Array = eng.call("line_info", int(chain[ci]))
			dist += int(pinf[4]) if pinf.size() > 4 else 0
		cause_dist[li] = dist


func _short(arr: PackedInt64Array, stride: int, pos_at: int) -> Array:
	var out := []
	for q in range(0, arr.size(), stride):
		out.append([arr[q] % 100000, arr[q + pos_at]])
	return out


func _side_keys() -> Array:
	var u := int(side_trace[0])
	var s := int(side_trace[1])
	return [u * 8 + 1 + s, u * 8 + 3 + s, u * 8 + 5 + s, u * 8 + 7 + s]


## (--side-trace) the bridge's evidence about the side as each update brings it
func _side_trace_parts(parts: Array) -> void:
	var keys := _side_keys()
	for m: Dictionary in parts:
		var k := int(m.get("k", 0))
		if k < int(side_trace[2]) - 120 or k > int(side_trace[2]) + int(side_trace[3]):
			continue
		var sx: Variant = m.get("sx")
		if sx is Array or sx is PackedInt64Array:
			for i in range(0, int(sx.size()) - 6, 7):
				if int(sx[i]) == int(side_trace[0]) and int(sx[i + 1]) == int(side_trace[1]):
					print("ST k %d sx %s" % [k, [sx[i + 2], sx[i + 3], sx[i + 4] % 100000, sx[i + 5] % 100000, sx[i + 6] % 100000]])
		var sh: Variant = m.get("sh")
		if sh is Array or sh is PackedInt64Array:
			for i in range(0, int(sh.size()) - 1, 2):
				if keys.has(int(sh[i])):
					print("ST k %d sh lane %d tick %d" % [k, int(sh[i]), int(sh[i + 1])])
		var sl: Variant = m.get("sl")
		if sl is Array or sl is PackedInt64Array:
			var i := 0
			while i + 2 < sl.size():
				var cnt := int(sl[i + 2])
				if keys.has(int(sl[i])):
					var its := []
					for q in cnt:
						its.append([int(sl[i + 3 + q * 4]) % 100000, int(sl[i + 3 + q * 4 + 2])])
					print("ST k %d sl lane %d tick %d %s" % [k, int(sl[i]), int(sl[i + 1]), its])
				i += 3 + cnt * 4


func _side_trace_tick(lanes: Dictionary, t: int) -> void:
	var parts := []
	for kk: int in _side_keys():
		parts.append("%d g%s e%s" % [kk, _short(lanes.get(kk, PackedInt64Array()), 2, 1),
				_short(ad.eng.call("piece_items", kk), 4, 3)])
	var holds := []
	var li := int(ad.eng.call("line_of", int(_side_keys()[0])))
	for si: int in int(ad.eng.call("side_count")):
		var sinf: PackedInt64Array = ad.eng.call("side_info", si)
		if int(sinf[0]) == int(side_trace[0]) and int(sinf[1]) == int(side_trace[1]):
			for q in range(19, sinf.size(), 4):
				if int(sinf[q + 2]) < 0 or int(sinf[q + 2]) >= t - 2:
					holds.append([sinf[q], sinf[q + 1], sinf[q + 2], sinf[q + 3] % 100000])
	print("ST t %d %s holds %s (line %d)" % [t, " | ".join(parts), holds, li])


## (--heads) at heads_at: the lanes the game moved since the tick before and the engine didn't, by line, and the
## downstream-most of them with their next line / splitter side
func _heads(lanes: Dictionary, t: int) -> void:
	if t == heads_at - 1:
		heads_prev = {}
		for k0: int in lanes:
			if ad.has_v2(k0):
				heads_prev[k0] = [lanes[k0], ad.eng.call("piece_items", k0)]
		return
	var moving := {}
	var lines_in := {}
	for k0: int in heads_prev:
		var e0: PackedInt64Array = ad.eng.call("piece_items", k0)
		if heads_prev[k0][0] != lanes.get(k0, PackedInt64Array()) and heads_prev[k0][1] == e0:
			moving[k0] = true
			lines_in[int(ad.eng.call("line_of", k0))] = true
	print("HEADS t %d: %d lanes game moving / engine standing, %d lines" % [t, moving.size(), lines_in.size()])
	for li0: int in lines_in:
		var inf: PackedInt64Array = ad.eng.call("line_info", li0)
		var lp0: PackedInt64Array = ad.eng.call("line_pieces", li0)
		var k0 := int(lp0[0])
		var down_in := int(inf[2]) == 3 and lines_in.has(int(inf[3]))
		if int(inf[2]) == 4:
			var u0 := (k0 - 1) / 8
			var s0 := (k0 - u0 * 8 + 1) % 2
			down_in = moving.has(u0 * 8 + 5 + s0) or moving.has(u0 * 8 + 7 + s0)
		if down_in:
			continue
		print("  head line %d info %s front lane %d (in truth %s): game %s engine %s" % [li0, inf, k0, lanes.has(k0),
				_short(lanes.get(k0, PackedInt64Array()), 2, 1), _short(ad.eng.call("piece_items", k0), 4, 3)])
		var cl := li0
		for _j in 12:
			var ci: PackedInt64Array = ad.eng.call("line_info", cl)
			var cp: PackedInt64Array = ad.eng.call("line_pieces", cl)
			if cl != li0:
				print("    then line %d info %s front lane %d (in truth %s): game %s engine %s" % [cl, ci, cp[0], lanes.has(cp[0]),
						_short(lanes.get(cp[0], PackedInt64Array()), 2, 1), _short(ad.eng.call("piece_items", cp[0]), 4, 3)])
			if int(ci[2]) == 4:
				var u1 := (int(cp[0]) - 1) / 8
				print("    splitter unit %d side %d (--side-trace=%d,%d,<t0>,<n>)" % [u1, (int(cp[0]) - u1 * 8 + 1) % 2, u1, (int(cp[0]) - u1 * 8 + 1) % 2])
				break
			if int(ci[2]) != 3 or int(ci[3]) < 0:
				break
			cl = int(ci[3])


func _cause_on_line(li: int, uid: int) -> bool:
	var lp: PackedInt64Array = ad.eng.call("line_pieces", li)
	for pk: int in lp:
		var its: PackedInt64Array = ad.eng.call("piece_items", pk)
		for q in range(0, its.size(), 4):
			if its[q] == uid:
				return true
	return false


## (round 22) one standing lane both sides with items off by place: front, gaps and order against the game's
func _pack_note(key: int, tr: PackedInt64Array, have: PackedInt64Array, dist := -1, lanes := {}) -> void:
	var g: Array = []
	for q in range(0, tr.size(), 2):
		g.append([int(tr[q + 1]), int(tr[q])])
	g.sort()
	var e: Array = []
	for q in range(0, have.size(), 4):
		e.append([int(have[q + 3]), int(have[q]), int(have[q + 2])])
	e.sort()
	var add := func(k: String, n: int) -> void:
		pack_acc[k] = int(pack_acc.get(k, 0)) + n
	add.call("lanes", 1)
	add.call("count " + ("same" if g.size() == e.size() else ("engine short" if e.size() < g.size() else "engine extra")), 1)
	if g.is_empty() or e.is_empty():
		return
	var fd: int = int(g[0][0]) - int(e[0][0])
	if dist == 0:
		add.call("head front g=%d e=%d" % [int(g[0][0]), int(e[0][0])], 1)
		if pack_samples_on and int(g[0][0]) != int(e[0][0]) and pack_head_samples < 30 and cause_t0 >= 0 and pack_t - cause_t0 > 1800 and pack_t % 120 == 0:
			pack_head_samples += 1
			var u := key / 8
			var ln := key % 8
			var s := (ln - 1) % 2
			var o1: int = u * 8 + 5 + s
			var o2: int = u * 8 + 7 + s
			print("PACKHEAD t %d key %d (line %d) piece %s game %s engine %s | out %d game %s engine %s | out %d game %s engine %s" % [pack_t, key, ln,
					str(ad.eng.call("line_info", int(ad.eng.call("line_of", key)))), g, e,
					o1, lanes.get(o1, []), ad.eng.call("piece_items", o1), o2, lanes.get(o2, []), ad.eng.call("piece_items", o2)])
			for oo: int in [o1, o2]:
				var oli := int(ad.eng.call("line_of", oo))
				var olp: PackedInt64Array = ad.eng.call("line_pieces", oli)
				var parts := PackedStringArray()
				for k2 in olp.slice(0, 4):
					parts.append("%d g%s e%s" % [k2, lanes.get(int(k2), []), ad.eng.call("piece_items", int(k2))])
				print("    out line %d %s: %s" % [oli, str(ad.eng.call("line_info", oli)), " | ".join(parts)])
				var cur := oli
				for hop in range(3):
					var ci: Array = Array(ad.eng.call("line_info", cur))
					if ci.size() < 4 or int(ci[2]) != 3 or int(ci[3]) < 0:
						break
					cur = int(ci[3])
					var nlp: PackedInt64Array = ad.eng.call("line_pieces", cur)
					if nlp.is_empty():
						break
					var p2 := PackedStringArray()
					for k3 in [nlp[0], nlp[nlp.size() - 1]]:
						p2.append("%d g%s e%s" % [k3, lanes.get(int(k3), []), ad.eng.call("piece_items", int(k3))])
					print("      next %d %s front/tail: %s" % [cur, str(ad.eng.call("line_info", cur)), " | ".join(p2)])
	add.call("front game-engine " + ("0" if fd == 0 else ("<0" if fd < 0 else ">0")), 1)
	add.call("front game at " + ("0" if int(g[0][0]) == 0 else ("<64" if int(g[0][0]) < 64 else ">=64")), 1)
	add.call("front engine at " + ("0" if int(e[0][0]) == 0 else ("<64" if int(e[0][0]) < 64 else ">=64")), 1)
	for i in range(1, g.size()):
		var d: int = int(g[i][0]) - int(g[i - 1][0])
		add.call("game gap " + ("64" if d == 64 else ("<64" if d < 64 else ">64")), 1)
	for i in range(1, e.size()):
		var d: int = int(e[i][0]) - int(e[i - 1][0])
		add.call("engine gap " + ("64" if d == 64 else ("<64" if d < 64 else ">64")), 1)
	var gi: Array = g.map(func(x: Array) -> int: return int(x[1]))
	var ei: Array = e.map(func(x: Array) -> int: return int(x[1]))
	add.call("order " + ("same ids same order" if gi == ei else "other"), 1)
	for x: Array in e:
		if int(x[1]) >= (1 << 51):
			add.call("engine provisional items", 1)
			if dist == 0:
				add.call("head provisional items", 1)
		if int(x[2]) > 1:
			add.call("engine stacked items", 1)
	var epos := {}
	for x: Array in e:
		epos[int(x[1])] = int(x[0])
	for x: Array in g:
		if epos.has(int(x[1])):
			var d: int = int(x[0]) - int(epos[int(x[1])])
			add.call("same id d=%d" % d if absi(d) <= 64 else ("same id d>64" if d > 0 else "same id d<-64"), 1)
		else:
			add.call("id not on engine lane", 1)
	if pack_samples_on and pack_samples < 25 and cause_t0 >= 0 and pack_t - cause_t0 > 1800:
		pack_samples += 1
		print("PACK key %d game %s engine %s" % [key, g, e])


func _cause(lanes: Dictionary, _t: int) -> void:
	pack_t = _t
	var eng: RefCounted = ad.eng
	var gen := int(ad.generation) * 1000003 + int(eng.call("line_count"))
	if gen != cause_gen:
		cause_gen = gen
		_cause_roles()
	for key: int in lanes:
		if not ad.has_v2(key):
			continue
		var tr: PackedInt64Array = lanes[key]
		if tr.is_empty():
			continue
		var have: PackedInt64Array = eng.call("piece_items", key)
		var places := {}
		for q in range(3, have.size(), 4):
			places[have[q]] = true
		var off := 0
		for q in range(1, tr.size(), 2):
			if not places.has(tr[q]):
				off += 1
		var li := int(eng.call("line_of", key))
		var c: String = cause_role.get(li, "?")
		if cause_t0 < 0:
			cause_t0 = _t
		var tb := (_t - cause_t0) / 300
		var te: Array = cause_time.get(tb, [0, 0])
		te[0] += off
		te[1] += tr.size() / 2
		cause_time[tb] = te
		var ne := have.size() / 4
		var ng := tr.size() / 2
		var ck := "same" if ne == ng else ("short" if ne < ng else "extra")
		var ce: Array = cause_cnt.get(ck, [0, 0])
		ce[0] += off
		ce[1] += ng
		cause_cnt[ck] = ce
		var ek := "edge-fed chain" if cause_start.get(li, false) else "inner chain"
		var ee: Array = cause_edge.get(ek, [0, 0])
		ee[0] += off
		ee[1] += ng
		cause_edge[ek] = ee
		var e: Array = cause_acc.get(c, [0, 0])
		e[0] += off
		e[1] += tr.size() / 2
		cause_acc[c] = e
		if c.begins_with("splitter input"):
			var lp: PackedInt64Array = eng.call("line_pieces", li)
			var d := int(cause_dist.get(li, 0)) + maxi(0, lp.find(key))
			var band := "0" if d == 0 else ("1-3" if d <= 3 else ("4-15" if d <= 15 else ("16-63" if d <= 63 else "64+")))
			var de: Array = cause_dacc.get(band, [0, 0])
			de[0] += off
			de[1] += tr.size() / 2
			cause_dacc[band] = de
			var mvk := "mv" if cause_prev.get(key) != null and cause_prev[key] != tr else "st"
			var tb1: Array = cause_tick_before.get(key, [])
			if tb1.size() == 2:
				var gm := "game moving" if tb1[0] != tr else "game standing"
				var em := "engine moving" if tb1[1] != have else "engine standing"
				var mk := gm + ", " + em
				var mo: Array = cause_motion.get(mk, [0, 0])
				mo[0] += off
				mo[1] += tr.size() / 2
				cause_motion[mk] = mo
				if off > 0 and mk == "game standing, engine standing":
					_pack_note(key, tr, have, d, lanes)
			if off > 0:
				var epos := {}
				for q in range(0, have.size(), 4):
					epos[have[q]] = have[q + 3]
				for q in range(0, tr.size(), 2):
					if places.has(tr[q + 1]):
						continue
					var sk2 := "engine has it nowhere here"
					if epos.has(tr[q]):
						var dd := int(epos[tr[q]]) - int(tr[q + 1])
						sk2 = ("same lane, engine behind " if dd > 0 else "same lane, engine ahead ") + ("<=16" if absi(dd) <= 16 else ("<=64" if absi(dd) <= 64 else ">64"))
					elif int(eng.call("line_of", key)) >= 0 and _cause_on_line(li, tr[q]):
						sk2 = "same line, another piece"
					cause_sign[sk2] = int(cause_sign.get(sk2, 0)) + 1
			cause_prev[key] = tr
			var me: Array = cause_mv.get(mvk, [0, 0])
			me[0] += off
			me[1] += tr.size() / 2
			cause_mv[mvk] = me


func _classify(lanes: Dictionary, t: int) -> void:
	var eng: RefCounted = ad.eng
	line_pcs.clear()
	var where := {}  # uid -> [key, pos, line]
	var have_by := {}
	for key: int in lanes:
		if not ad.has_v2(key):
			continue
		var have: PackedInt64Array = eng.call("piece_items", key)
		have_by[key] = have
		var li := int(eng.call("line_of", key))
		for q in range(0, have.size(), 4):
			where[have[q]] = [key, have[q + 3], li]
			if (have[q] & (1 << 51)) != 0 and (have[q] & (1 << 49)) != 0:
				cls["temp ids (phantoms)"] = int(cls.get("temp ids (phantoms)", 0)) + 1
	const ENDS := ["dead", "sink", "obs", "next", "split", "side"]
	for key: int in have_by:
		var tr: PackedInt64Array = lanes[key]
		var have: PackedInt64Array = have_by[key]
		var li := int(eng.call("line_of", key))
		var inf: PackedInt64Array = eng.call("line_info", li)
		var endn: String = ENDS[int(inf[2])] if inf.size() > 2 and int(inf[2]) < ENDS.size() else "?"
		var prev: Variant = cls_prev.get(key)
		var mv := "st"
		if prev != null and prev != tr:
			mv = "mv"
		cls_prev[key] = tr
		var places := {}
		for q in range(3, have.size(), 4):
			places[have[q]] = true
		for q in range(0, tr.size(), 2):
			var w: Variant = where.get(tr[q])
			var kind := ""
			if w != null and int(w[0]) == key:
				var d := absi(int(w[1]) - int(tr[q + 1]))
				if d == 0:
					continue
				kind = "phase" if d < 64 else "slot"
			elif places.has(tr[q + 1]):
				kind = "id"
				if lead_sign:
					# (--lead-sign) where the engine has this id: on the line, pieces ahead (+) / behind (-), or elsewhere
					if w == null:
						kind = "id@none"
					elif int(w[2]) != li:
						kind = "id@otherline"
					else:
						var lpk2: PackedInt64Array = line_pcs.get(li, PackedInt64Array())
						if lpk2.is_empty():
							lpk2 = eng.call("line_pieces", li)
							line_pcs[li] = lpk2
						var dp := lpk2.find(key) - lpk2.find(int(w[0]))
						kind = "id@%s%d" % ["+" if dp > 0 else "-", mini(absi(dp), 4)]
			elif w != null and int(w[2]) == li:
				kind = "piece"
			elif w != null:
				kind = "line"
			else:
				kind = "gone"
			var ck := "%s/%s/%s" % [endn, mv, kind]
			cls[ck] = int(cls.get(ck, 0)) + 1
			if lead_sign and (kind == "piece" or kind == "slot" or kind == "phase") and w != null:
				# (--lead-sign) the engine ahead (+) or behind (-) the game along the line (front piece first)
				var lpk: PackedInt64Array = line_pcs.get(li, PackedInt64Array())
				if lpk.is_empty():
					lpk = eng.call("line_pieces", li)
					line_pcs[li] = lpk
				var gi := lpk.find(key)
				var ei := lpk.find(int(w[0]))
				if gi >= 0 and ei >= 0:
					var ahead: bool = ei < gi or (ei == gi and int(w[1]) < int(tr[q + 1]))
					kind += "+" if ahead else "-"
			if not places.has(tr[q + 1]):
				# off by place (no engine item at the game's place: what the eye sees), with the engine's lead
				# (+ ahead / - behind the game, from its own id on this lane) where it has it
				var pk := "P %s/%s/%s" % [endn, mv, kind]
				cls[pk] = int(cls.get(pk, 0)) + 1
				cls_lines[li] = int(cls_lines.get(li, 0)) + 1


func _coherence_lane(s: String, key: int, t: int, tr: PackedInt64Array, at: Dictionary) -> void:
	var game := {}
	for q in range(0, tr.size(), 2):
		game[tr[q]] = tr[q + 1]
	var prev: Variant = coh_prev.get(key)
	coh_prev[key] = [t, game, at]
	if prev == null or int(prev[0]) != t - 1:
		return
	var c: Dictionary = coh_res.get(s, {"items": 0, "stood": 0, "moved": 0, "game_moved": 0})
	coh_res[s] = c
	var pg: Dictionary = prev[1]
	var pe: Dictionary = prev[2]
	for uid: Variant in game:
		if not pg.has(uid) or not at.has(uid) or not pe.has(uid):
			continue
		var gm: bool = int(game[uid]) != int(pg[uid])
		var em: bool = int(at[uid]) != int(pe[uid])
		c["items"] += 1
		c["game_moved"] += 1 if gm else 0
		c["stood"] += 1 if gm and not em else 0
		c["moved"] += 1 if em and not gm else 0


## (--hold-audit) Every tick, each splitter input half the engine holds open: does the game's input front stand,
## move along or cross? For a crossing: the ticks the front stood before it, the ticks since the half's last crossing and
## the next item's place then (a trickle: one item a time as the output frees room).
var hold_audit := false
var dump_key := 0  # (--dump-key=<piece>) every 600 ticks the line of that piece, game and engine, piece by piece


func _dump_line(lanes: Dictionary, t: int) -> void:
	var eng: RefCounted = ad.eng
	var li := int(eng.call("line_of", dump_key))
	if li < 0:
		return
	var lpk: PackedInt64Array = eng.call("line_pieces", li)
	print("dump t %d line %d info %s" % [t, li, str(eng.call("line_info", li))])
	for k in lpk:
		var g := PackedStringArray()
		var tr: PackedInt64Array = lanes.get(int(k), PackedInt64Array())
		for q in range(0, tr.size(), 2):
			g.append("%d@%d" % [tr[q] % 100000, tr[q + 1]])
		var e := PackedStringArray()
		var eh: PackedInt64Array = eng.call("piece_items", int(k))
		for q in range(0, eh.size(), 4):
			e.append("%d@%d" % [eh[q] % 100000, eh[q + 3]])
		print("  %d game %s | engine %s" % [k, " ".join(g), " ".join(e)])
var ha := {}  # counters
var ha_prev := {}  # hk -> [t, front uid, front pos, stood since, last crossing]
var ha_hist := {}  # name -> {bucket: n}
var ha_efront := {}
var ha_samples := 0
var ha_t0 := -1
var ha_lo := 16  # (--ha-sample=<lo>,<hi>) the engine-late ticks of held crossings printed as samples
var ha_hi := 40
var ha_ex := {}  # uid -> [tick the engine crossed it, held]
var ha_gx := {}  # uid -> [tick the game crossed it, held]


func _ha_lag(uid: int) -> void:
	if not ha_ex.has(uid) or not ha_gx.has(uid):
		return
	var d: int = int(ha_ex[uid][0]) - int(ha_gx[uid][0])
	var tag := "held" if bool(ha_gx[uid][1]) else "free"
	if d >= 0:
		_ha_add(tag + " engine-late", d)
		if tag == "held" and d >= ha_lo and d <= ha_hi and ha_samples < 8 and int(ha_gx[uid][0]) > ha_t0 + 600:
			ha_samples += 1
			print("hold-audit sample: uid %d game crossed t %d, engine t %d" % [uid, int(ha_gx[uid][0]), int(ha_ex[uid][0])])
	else:
		_ha_add(tag + " engine-early", -d)
	ha_ex.erase(uid)
	ha_gx.erase(uid)


func _ha_add(name: String, v: int) -> void:
	var b := v
	if v > 8:
		b = 8 * int(pow(2.0, floor(log(float(v) / 8.0) / log(2.0))))
	var h: Dictionary = ha_hist.get(name, {})
	h[b] = int(h.get(b, 0)) + 1
	ha_hist[name] = h


## (--hold-audit) Every 10 ticks, each line handing over into a next line with both ends seen: the gap from its front to
## the next line's hindmost, engine against game (with the next line's back the same, else counted apart).
func _ha_minmax(tr: PackedInt64Array, stride: int, off: int, want_max: bool) -> int:
	var v := -1
	for q in range(off, tr.size(), stride):
		if v < 0 or (int(tr[q]) > v if want_max else int(tr[q]) < v):
			v = int(tr[q])
	return v


func _handover_audit(lanes: Dictionary, t: int) -> void:
	var eng: RefCounted = ad.eng
	var nl_count := int(eng.call("line_count"))
	for li in nl_count:
		var inf: PackedInt64Array = eng.call("line_info", li)
		if inf.size() < 4 or int(inf[2]) != 3 or int(inf[3]) < 0:
			continue
		var lpk: PackedInt64Array = eng.call("line_pieces", li)
		var npk: PackedInt64Array = eng.call("line_pieces", int(inf[3]))
		if lpk.is_empty() or npk.is_empty():
			continue
		var fk := int(lpk[0])
		var bk := int(npk[npk.size() - 1])
		if not lanes.has(fk) or not lanes.has(bk):
			continue
		var gf := _ha_minmax(lanes[fk], 2, 1, false)
		var gb := _ha_minmax(lanes[bk], 2, 1, true)
		var ef := _ha_minmax(eng.call("piece_items", fk), 4, 3, false)
		var eb := _ha_minmax(eng.call("piece_items", bk), 4, 3, true)
		if gf < 0 or gb < 0 or ef < 0 or eb < 0:
			continue
		var d := (ef - eb) - (gf - gb)
		var tag := "ho back-same" if eb == gb else "ho back-differs"
		if d == 0:
			ha[tag + " gap equal"] = int(ha.get(tag + " gap equal", 0)) + 1
		elif d > 0:
			_ha_add(tag + " engine gap wider", d)
		else:
			_ha_add(tag + " engine gap narrower", -d)
		if eb == gb:
			_ha_add("ho game gap (front - back) back-same", clampi(gf - gb + 512, 0, 4096))


func _hold_audit(lanes: Dictionary, t: int) -> void:
	var eng: RefCounted = ad.eng
	if ha_t0 < 0:
		ha_t0 = t
	if t % 10 == 0:
		_handover_audit(lanes, t)
	var ns := int(eng.call("side_count"))
	for si in ns:
		var inf: PackedInt64Array = eng.call("side_info", si)
		if inf.size() < 19:
			continue
		for h in 2:
			var held := false
			for q in range(19, inf.size(), 4):
				if int(inf[q]) == h and int(inf[q + 1]) <= t and (int(inf[q + 2]) == -1 or int(inf[q + 2]) >= t):
					held = true
			var il := int(inf[2 + h])
			if il < 0:
				continue
			var lpk: PackedInt64Array = eng.call("line_pieces", il)
			if lpk.is_empty() or not lanes.has(int(lpk[0])):
				continue
			var tr: PackedInt64Array = lanes[int(lpk[0])]
			var fu := 0
			var fp := 1 << 40
			var np := 1 << 40
			for q in range(0, tr.size(), 2):
				if tr[q + 1] < fp:
					np = fp
					fp = tr[q + 1]
					fu = tr[q]
				elif tr[q + 1] < np:
					np = tr[q + 1]
			var hk := si * 2 + h
			var pv: Variant = ha_prev.get(hk)
			var since := t
			var lastx := -1
			if pv != null and int(pv[0]) == t - 1:
				since = int(pv[3])
				lastx = int(pv[4])
				var crossed: bool = int(pv[1]) != 0 and int(pv[1]) != fu and int(pv[2]) <= 64
				var moved: bool = not crossed and int(pv[1]) == fu and int(pv[2]) != fp
				var k := "crossed" if crossed else ("moved" if moved else ("stood" if fu != 0 and int(pv[1]) == fu else "other"))
				ha[("held " if held else "free ") + k] = int(ha.get(("held " if held else "free ") + k, 0)) + 1
				if crossed:
					var tag := "held" if held else "free"
					_ha_add(tag + " stood-before", t - since)
					if lastx >= 0:
						_ha_add(tag + " since-last-cross", t - lastx)
					_ha_add(tag + " next-pos", mini(int(np), 1024))
					lastx = t
				if crossed or moved or fu == 0:
					since = t
			ha_prev[hk] = [t, fu, fp, since, lastx]
			if held and h == 0 and t % 10 == 0:
				# the outputs' backs (their last piece, the item farthest from its end): game vs engine
				for oo in 2:
					var ol := int(inf[4 + oo])
					if ol < 0:
						ha["out none"] = int(ha.get("out none", 0)) + 1
						continue
					var opk: PackedInt64Array = eng.call("line_pieces", ol)
					var bk := int(opk[opk.size() - 1])
					var oinf: PackedInt64Array = eng.call("line_info", ol)
					var oend: String = ["dead", "sink", "obs", "next", "split", "side"][int(oinf[2])] if int(oinf[2]) < 6 else "?"
					if not lanes.has(bk):
						ha["out unseen " + oend] = int(ha.get("out unseen " + oend, 0)) + 1
						continue
					var gtr: PackedInt64Array = lanes[bk]
					var gb := -1
					for q in range(1, gtr.size(), 2):
						gb = maxi(gb, int(gtr[q]))
					var etr: PackedInt64Array = eng.call("piece_items", bk)
					var eb := -1
					for q in range(3, etr.size(), 4):
						eb = maxi(eb, int(etr[q]))
					var dk := "same" if eb == gb else ("engine roomier" if eb < gb else "engine fuller")
					ha["out " + oend + " " + dk] = int(ha.get("out " + oend + " " + dk, 0)) + 1
			# the engine's front on the same piece: when it changes, the engine crossed that item
			var eh: PackedInt64Array = eng.call("piece_items", int(lpk[0]))
			var eu := 0
			var ep := 1 << 40
			for q in range(0, eh.size(), 4):
				if eh[q + 3] < ep:
					ep = eh[q + 3]
					eu = eh[q]
			var pe: int = int(ha_efront.get(hk, 0))
			if pe != 0 and pe != eu:
				ha_ex[pe] = [t, held]
				_ha_lag(pe)
			ha_efront[hk] = eu
			if pv != null and int(pv[0]) == t - 1 and int(pv[1]) != 0 and int(pv[1]) != fu and int(pv[2]) <= 64:
				ha_gx[int(pv[1])] = [t, held]
				_ha_lag(int(pv[1]))


func _report(fx: Dictionary, updates: int, run_ms: int, out_path: String, min_same: float, compare_only: bool) -> void:
	var c: Dictionary = ad.counters
	var tot_items := 0
	var cz_off := 0
	print("belt_v2_fixture_test: fixture %s, %d bs updates, %d ms (adapter %.2f ms an update), margin %d%s" % [
		str(fx.get("name", "?")), updates, run_ms, float(c["usec"]) / 1000.0 / maxf(1.0, float(updates)), margin,
		", compare only" if compare_only else ""])
	if timing_on:
		print("timing " + _timing_line("route (no rebuild)", t_route))
		print("timing " + _timing_line("route with rebuild", t_rebuild))
		print("timing " + _timing_line("drawing re-attach", t_attach))
		print("timing " + _timing_line("drawing node frame", t_node_us))
		print("timing rebuild parts (ms total): gdscript %.1f, rebuild_keep %.1f, after %.1f; engine total %.1f, route total %.1f; %s" % [
			c["usec_rb_gd"] / 1000.0, c["usec_rb_keep"] / 1000.0, c["usec_rb_after"] / 1000.0, c["usec_engine"] / 1000.0,
			c["usec"] / 1000.0, ad.log_line()])
		var ws: Dictionary = ad.eng.call("wire_stats")
		print("timing observe (ms total): all %.1f, rewind %.1f, steps %.1f, tail %.1f; rewinds %d" % [
			int(ws.get("us_total", 0)) / 1000.0, int(ws.get("us_rewind", 0)) / 1000.0, int(ws.get("us_steps", 0)) / 1000.0,
			int(ws.get("us_tail", 0)) / 1000.0, int(ws.get("rewinds", 0))])
	if answer_mode != "":
		print("  answered asks (%s, +%d ticks): %d, re-asked by the adapter %d" % [answer_mode, answer_lat, answered,
			int(ad.counters.get("reasked", 0))])
	if not pack_acc.is_empty():
		var pk: Array = pack_acc.keys()
		pk.sort()
		print("  pack (standing/standing input lanes with off items): " + ", ".join(pk.map(func(k: String) -> String: return "%s %d" % [k, pack_acc[k]])))
	for part: String in ["region", "up"]:
		if up_acc.has(part):
			var ua: Array = up_acc[part]
			print("  split %s: item-ticks %d, off by place %d (%.3f%%)" % [part, ua[0], int(ua[1]) - int(ua[2]),
					100.0 * float(int(ua[1]) - int(ua[2])) / maxf(1.0, float(ua[0]))])
	var names: Array = res.keys()
	names.sort()
	for s: String in names:
		var r: Dictionary = res[s]
		tot_items += int(r["items"])
		cz_off += int(r["off"])
		# off by place: no engine item at the game's place at all (what the eye sees); off by id only: an item there, another id
		var by_place: int = int(r["off"]) - int(r["id_only"])
		print("  station %s: %d ticks, lane-ticks on v2 %d of %d, item-ticks %d, off %d (%.3f%%), phantoms %d, off by place %d (%.3f%%), off by id only %d (%.3f%%)" % [s,
			r["ticks"], r["v2_lanes"], r["lanes"], r["items"], r["off"], 100.0 * float(r["off"]) / maxf(1.0, float(r["items"])),
			r["phantom"], by_place, 100.0 * float(by_place) / maxf(1.0, float(r["items"])),
			r["id_only"], 100.0 * float(r["id_only"]) / maxf(1.0, float(r["items"]))])
	if not cls.is_empty():
		var ck: Array = cls.keys()
		ck.sort_custom(func(a2: String, b2: String) -> bool: return int(cls[a2]) > int(cls[b2]))
		for by_place in [false, true]:
			var tot := 0
			var sel: Array = []
			for cn: String in ck:
				if cn.begins_with("P ") == by_place:
					tot += int(cls[cn])
					sel.append(cn)
			var cp := PackedStringArray()
			for cn: String in sel.slice(0, 24):
				cp.append("%s %.1f%%" % [cn.trim_prefix("P "), 100.0 * float(cls[cn]) / maxf(1.0, float(tot))])
			if by_place and not cls_lines.is_empty():
				var ls: Array = cls_lines.keys()
				ls.sort_custom(func(a3: int, b3: int) -> bool: return int(cls_lines[a3]) > int(cls_lines[b3]))
				var lp := PackedStringArray()
				for l3: int in ls.slice(0, 12):
					var inf3: PackedInt64Array = ad.eng.call("line_info", l3)
					var lpc: PackedInt64Array = ad.eng.call("line_pieces", l3)
					lp.append("%d:%d %s keys %s..%s" % [l3, int(cls_lines[l3]), str(inf3), str(lpc[0]) if lpc.size() > 0 else "-",
						str(lpc[lpc.size() - 1]) if lpc.size() > 0 else "-"])
				print("  by place, top lines (line:items info): %s" % ", ".join(lp))
			print("  classify%s (every %d ticks, %d items off; line end / game lane moved / kind): %s" % [
				" by place" if by_place else "", classify_every, tot, ", ".join(cp)])
	if cause_every > 0:
		var cz2_off := 0
		var cz2_it := 0
		for cz_c: String in cause_acc:
			cz2_off += int(cause_acc[cz_c][0])
			cz2_it += int(cause_acc[cz_c][1])
		var cks: Array = cause_acc.keys()
		cks.sort_custom(func(a4: String, b4: String) -> bool: return int(cause_acc[a4][0]) > int(cause_acc[b4][0]))
		print("  cause (every %d ticks; off by place %d of %d item-ticks, %.3f%%):" % [cause_every, cz2_off, cz2_it, 100.0 * float(cz2_off) / maxf(1.0, float(cz2_it))])
		for cz_c: String in cks:
			var cz_e: Array = cause_acc[cz_c]
			print("    %-46s off %10d (%5.1f%% of all off; %6.2f%% of its %d item-ticks)" % [cz_c, int(cz_e[0]), 100.0 * float(cz_e[0]) / maxf(1.0, float(cz2_off)), 100.0 * float(cz_e[0]) / maxf(1.0, float(cz_e[1])), int(cz_e[1])])
	if cause_every > 0:
		var tbs := PackedStringArray()
		for tb2: int in cause_time:
			tbs.append("%d:%.1f%%" % [tb2 * 300, 100.0 * float(cause_time[tb2][0]) / maxf(1.0, float(cause_time[tb2][1]))])
		print("    engine items on the lane against the game's: %s; chain start: %s" % [cause_cnt, cause_edge])
		print("    off by place by 300-tick window: %s" % ", ".join(tbs))
		print("    splitter-input chains, lanes moving the tick before (off/item-ticks): %s" % [cause_motion])
		print("    splitter-input chains, off items by where the engine has the id: %s" % [cause_sign])
		print("    splitter-input chains by pieces from the splitter (off/item-ticks): %s; game lane standing/moving: %s" % [cause_dacc, cause_mv])
	if hold_audit:
		var hk2: Array = ha.keys()
		hk2.sort()
		var hp := PackedStringArray()
		for k2: String in hk2:
			hp.append("%s %d" % [k2, ha[k2]])
		print("  hold-audit: " + ", ".join(hp))
		var hn: Array = ha_hist.keys()
		hn.sort()
		for n2: String in hn:
			var hb: Dictionary = ha_hist[n2]
			var bk: Array = hb.keys()
			bk.sort()
			var bp := PackedStringArray()
			for b2: int in bk:
				bp.append("%d:%d" % [b2, hb[b2]])
			print("  hold-audit %s: %s" % [n2, " ".join(bp)])
	var est: Dictionary = ad.eng.call("stats")
	print("  engine: crossings %d, fate_past_hold %d (hints %d)" % [int(est.get("crossings", 0)), int(est.get("fate_past_hold", 0)),
		int(est.get("fate_past_hint", 0))])
	print("  all: item-ticks %d, off %d (%.3f%%), unscored ticks %d" % [tot_items, cz_off,
		100.0 * float(cz_off) / maxf(1.0, float(tot_items)), unscored])
	print("  " + ad.log_line())
	for st: String in coh_res:
		var ch: Dictionary = coh_res[st]
		print("  coherence %s: item-ticks %d (the game moved %d), engine stood while the game moved %d (%.3f%%), moved while it stood %d (%.3f%%)" % [
			st, ch["items"], ch["game_moved"], ch["stood"], 100.0 * float(ch["stood"]) / maxf(1.0, float(ch["items"])), ch["moved"],
			100.0 * float(ch["moved"]) / maxf(1.0, float(ch["items"]))])
	for st: String in draw_res:
		var r: Dictionary = draw_res[st]
		var leads: PackedInt32Array = r["leads"]
		leads.sort()
		print("  drawn %s: game items on straight v2 lanes %d, drawn within 0.25 tile %.2f%%, lead median %d p10 %d p90 %d (1/256 tile)" % [
			st, r["n"], 100.0 * float(r["near"]) / maxf(1.0, float(r["n"])), leads[leads.size() / 2] if leads.size() > 0 else 0,
			leads[leads.size() / 10] if leads.size() > 0 else 0, leads[leads.size() * 9 / 10] if leads.size() > 0 else 0])
	for st: String in rw_res:
		print("  rewrites %s (v2 corrections' lane changes, 11 port / 12 shift / 13 whole): %s" % [st, rw_res[st]])
	var unt := {}
	for e: Array in rw_list:
		var ok := true
		for d in range(-2, 3):
			var fd: Variant = full_at.get(int(e[0]) + d)
			ok = ok and fd != null and (fd as Dictionary).has(int(e[1]))
		if ok:
			var u: Dictionary = unt.get(e[3], {})
			u[e[2]] = int(u.get(e[2], 0)) + 1
			unt[e[3]] = u
			if rw_key == -2:
				print("  untouched rw t %d lane %d cause %d" % [e[0], e[1], e[2]])
	for st: String in unt:
		print("  untouched rewrites %s (changing a piece the game kept full; by cause): %s" % [st, unt[st]])
	for st: String in c_res:
		var r: Dictionary = c_res[st]
		print("  causal %s (drawn %d behind): %d draws, item-draws %d, steps back %d (%d items), standing %d" % [st, causal,
			r["draws"], r["items"], r["back"], (r["back_items"] as Dictionary).size(), r["stand"]])
		if r.has("node_n") and cnode != null:
			var ns: Dictionary = (cnode.get("native") as RefCounted).call("stats")
			print("  drawing node stats (all stations): %s" % ns)
			print("  drawing node %s: %.3f ms a frame (BeltLinesDraw.frame, %d frames)" % [st, float(r["node_us"]) / 1000.0 / float(r["node_n"]), r["node_n"]])
	if not c_ticks.is_empty():
		var tk: Array = c_ticks.keys()
		tk.sort()
		var parts := PackedStringArray()
		for t: int in tk:
			parts.append("%d:%d" % [t, c_ticks[t]])
		print("  causal steps back on the --obs-key line by drawn tick: %s" % ", ".join(parts))
	if not c_line.is_empty():
		var rows: Array = []
		for fk: int in c_line:
			rows.append([fk, c_line[fk]])
		rows.sort_custom(func(a: Array, b: Array) -> bool: return int(a[1]) > int(b[1]))
		for row: Array in rows.slice(0, 8):
			print("  causal back steps on the line with front %d: %d, front lm %s" % [row[0], row[1], ad.lane_rec(int(row[0]))])
	var ws: Dictionary = ad.eng.call("wire_stats")
	var es: Dictionary = ad.eng.call("stats")
	print("  engine time: rewinds %d (%d ticks), late refused %d, lines stepped %d, asleep %d; scoped replays %d (%d lines), fell back %d" % [
			int(es.get("rewinds", 0)), int(es.get("rewound_ticks", 0)), int(es.get("late_refused", 0)), int(es.get("lines_stepped", 0)),
			int(es.get("lines_asleep", 0)), int(es.get("scoped_replays", 0)), int(es.get("scoped_lines", 0)), int(es.get("scoped_fallbacks", 0))])
	if es.has("fwd_us"):
		var bc: PackedInt64Array = es.get("by_cause", PackedInt64Array())
		var rw_names := ["other", "add_event", "remove_event", "batch", "scope_fallback", "replay_from", "observe", "evidence", "sink", "scoped"]
		var bcs := PackedStringArray()
		for i in range(0, bc.size(), 3):
			if bc[i + 1] > 0 or bc[i] > 0:
				bcs.append("%s %.0f ms (%d rewinds, %d ticks)" % [rw_names[i / 3], float(bc[i]) / 1000.0, bc[i + 1], bc[i + 2]])
		var asy: Dictionary = ad.eng.call("async_stats")
		print("  worker profile: jobs %d, pre %.0f ms, observe %.0f ms, capture %.0f ms; step forward %.0f ms, scoped replays %.0f ms, rewind() %.0f ms; whole replays by cause: %s" % [
			int(asy.get("jobs", 0)), float(int(asy.get("job_pre_us", 0))) / 1000.0, float(int(asy.get("job_observe_us", 0))) / 1000.0,
			float(int(asy.get("job_capture_us", 0))) / 1000.0, float(int(es["fwd_us"])) / 1000.0, float(int(es["scoped_us"])) / 1000.0,
			float(int(es["rewind_us"])) / 1000.0, ", ".join(bcs)])
		print("  scoped replays broken by (none, kinds 0-12, sides; next-of/feeder/other): %s; relabel diag %s, kept %d; uid scans %d (none found %d), %.0f ms, unindexed found %d, by site %s" % [str(es.get("broken_by", [])), str(es.get("rl_diag", [])), int(es.get("scoped_relabel_kept", 0)), int(es.get("scans", 0)), int(es.get("scans_none", 0)), float(int(es.get("scan_us", 0))) / 1000.0, int(es.get("uid_unindexed", 0)), str(es.get("scan_site", []))])
	print("  scoped replay fell back: id writes %d, events with no line %d, big groups %d" % [int(es.get("scoped_fb_ids", 0)),
			int(es.get("scoped_fb_event", 0)), int(es.get("scoped_fb_big", 0))])
	print("  engine: events %d, rewinds %d, observed %d, sink holds %d (stand reads %d), lets go %d" % [ws["events"], ws["rewinds"],
		ws["observed"], ws["sink_holds"], int(ws.get("sink_stands", 0)), ws["sink_frees"]] + " shifts kept %d, quiet redos %d, puts back-dated %d of %d, new items back-dated %d of %d tries (%d batches)" % [int(ws.get("shift_kept", 0)), int(ws.get("quiet_redos", 0)), int(ws.get("puts_backdated", 0)), int(ws.get("puts_backdate_tried", 0)), int(ws.get("new_backdated", 0)), int(ws.get("new_backdate_tried", 0)), int(ws.get("new_backdate_batches", 0))])
	if show_lines > 0:
		var rows: Array = []
		for fk: int in off_by_line:
			rows.append([fk] + (off_by_line[fk] as Array))
		rows.sort_custom(func(a: Array, b: Array) -> bool: return int(a[1]) > int(b[1]))
		for row: Array in rows.slice(0, show_lines):
			print("  line with front piece %d: off %d of %d item-ticks, [speed, length, end, next, pieces, items, awake, sink free] %s, front lm %s" % [
				row[0], row[1], row[2], row[3], ad.lane_rec(int(row[0]))])
	_junction_report()
	if out_path != "":
		var f := FileAccess.open(out_path, FileAccess.WRITE)
		f.store_string(JSON.stringify({"fixture": fx.get("name", ""), "stations": res, "counters": c, "wire": ws,
			"same_pct": ad.same_pct(), "item_ticks": tot_items, "off": cz_off, "margin": margin}, " "))
	var fail: bool = int(c["ledger_breaks"]) > 0 or (min_same >= 0.0 and ad.same_pct() < min_same)
	if par_rt != null:
		print("router C++ check: %d updates, %d err; C++ %.1f ms in all; largest update %d lanes: %.2f ms; lanes %d" % [
			par_n[0], par_n[1], par_us[1] / 1000.0, par_max[0], par_max[2] / 1000.0, int(par_rt.call("lanes_count"))])
		fail = fail or par_n[1] > 0
	if score_window:
		print("  score-window [%d..%d]: pre-route scored %d, window scored %d, window unscored %d" % [
			score_from, score_to, score_pre_scored, score_win_scored, score_win_unscored])
		fail = fail or score_win_unscored > 0 or (score_from >= 0 and score_win_scored == 0)
	if ff_reason != "":
		print("  stopped early: %s (--no-fail-fast for the full numbers)" % ff_reason)
		fail = true
	elif max_cut:
		print("  stopped early: --max-ticks=%d (scored %d)" % [max_ticks, scored_ticks])
	print("belt_v2_fixture_test: %s" % ("FAIL" if fail else "INVALID" if max_cut else "PASS"))
	quit(1 if fail else 3 if max_cut else 0)

func _rc_engine_seq(line: int, uid: int, t: int) -> Array:
	var out := []
	for u in range(t - 2, t + 3):
		out.append(int(ad.eng.call("place_at", line, uid, u)))
	return out


func _rc_drawn_seq(line: int, uid: int, t: int) -> Array:
	var out := []
	for u in range(t - 2, t + 3):
		var v: PackedFloat64Array = cdraw.call("items_at", float(u), PackedInt64Array([line]))
		var got := -1.0
		for i in range(0, v.size(), 7):
			if int(v[i]) == uid:
				got = v[i + 2]
		out.append(got)
	return out


## (M2) The engine's junctions: splitter sides and joins, how many are wired to lines, and what they did (the cause
## counters plan 6.1 asks for), with the wire's decisions.
func _junction_report() -> void:
	if not ad.eng.has_method("side_count"):
		return
	var ns := int(ad.eng.call("side_count"))
	var wired := 0
	var half := 0
	var t := {"cross": 0, "fates": 0, "holds": 0, "taught": 0, "unsure": 0, "observed": 0}
	for i in ns:
		var si: PackedInt64Array = ad.eng.call("side_info", i)
		var ins := int(si[2] >= 0) + int(si[3] >= 0)
		var outs := int(si[4] >= 0) + int(si[5] >= 0)
		if ins > 0 and outs == 2:
			wired += 1
		elif ins > 0 or outs > 0:
			half += 1
		t["cross"] += int(si[13])
		t["fates"] += int(si[14])
		t["holds"] += int(si[15])
		t["taught"] += int(si[12])
		t["unsure"] += int(si[9] == 1)
		t["observed"] += int(si[9] == 2)
	var nj := int(ad.eng.call("join_count"))
	var jw := 0
	var jt := {"joins": 0, "fates": 0, "holds": 0, "contested": 0, "observed": 0}
	for i in nj:
		var ji: PackedInt64Array = ad.eng.call("join_info", i)
		jw += int(ji[2] >= 0 and ji[3] >= 0)
		jt["joins"] += int(ji[7])
		jt["fates"] += int(ji[8])
		jt["holds"] += int(ji[9])
		jt["contested"] += int(ji[10])
		jt["observed"] += int(ji[6] == 2)
	print("  junctions: splitter sides %d (wired %d, partly %d): %s; joins %d (wired %d): %s" % [ns, wired, half, t, nj, jw, jt])
	var ws: Dictionary = ad.eng.call("wire_stats")
	var keys := ["fates", "fates_refused", "holds", "holds_refused", "hold_ends", "sendbacks", "sendbacks_refused", "teleports",
		"relabels", "ev_hint", "ev_row", "ev_held", "ev_absent_out", "seen_out_ok", "front_ok", "sink_kept", "sink_start_held",
		"line_relabels", "line_relabel_items", "hold_kept_reads", "hold_kept_rows", "hold_end_timer", "hold_end_moved", "hold_end_other", "hold_end_row", "gone_more", "rekind_shifts", "rekind_shift_items", "rekind_ahead_n", "gone_backdated", "rekind_best", "rekind_best_weak", "rekind_best_none", "shift_front_kept", "shift_front_filled", "row_fates", "row_flow_finite", "hold_cancel_finite", "shift_packed", "shift_packed_relabel", "shift_packed_cap", "no_stack_drops", "packed_quiet_skips", "row_span"]
	var parts: PackedStringArray = []
	for k: String in keys:
		if ws.has(k):
			parts.append("%s %s" % [k, ws[k]])
	print("  wire: " + ", ".join(parts))


## (M2 step 6, --belt-v2-patch) The adapter patches its engine in place: the lanes' new pieces go to every drawing here that
## is attached to it, as belt_items.gd's _v2_push_meta does for the game's.
func _push_meta(keys: Array) -> void:
	var meta: PackedInt64Array = BeltItems.v2_pieces_meta_for(ad, 0.234, keys)
	for d: Variant in [draw, cdraw, cdraw2, cnode, t_node]:
		if d != null and is_instance_valid(d):
			d.call("update_pieces", meta)


## (--census) every side with holds open: each output followed through END_NEXT lines to its end; that end's front piece
## in the game and the engine against the last census (moved or not), counted by end kind / sink_free / game / engine.
func _census(eng: RefCounted, lanes: Variant, t: int) -> void:
	var ns := int(eng.call("side_count"))
	var seen := {}
	for si in ns:
		var inf: PackedInt64Array = eng.call("side_info", si)
		if inf.size() < 19 or int(inf[18]) == 0:
			continue
		for oi in [4, 5]:
			var ol := int(inf[oi])
			var hops := 0
			while ol >= 0 and hops < 40:
				var li: PackedInt64Array = eng.call("line_info", ol)
				if int(li[2]) != 3 or int(li[3]) < 0:
					break
				ol = int(li[3])
				hops += 1
			if ol < 0 or seen.has(ol):
				continue
			seen[ol] = true
			var li2: PackedInt64Array = eng.call("line_info", ol)
			var lp: PackedInt64Array = eng.call("line_pieces", ol)
			if lp.size() == 0:
				continue
			var fk := int(lp[0])
			var g: Variant = lanes.get(fk) if lanes is Dictionary else null
			var hv: PackedInt64Array = eng.call("piece_items", fk)
			if g != null:
				census_ever[fk] = true
			var es := str(hv)
			var gs := str(g)
			var hd := "-"
			if int(li2[2]) == 4:
				var lj: PackedInt64Array = eng.call("line_junction", ol)
				if lj.size() > 0 and int(lj[0]) >= 0:
					var si2: PackedInt64Array = eng.call("side_info", int(lj[0]))
					hd = "H%d" % mini(int(si2[18]), 9) if si2.size() > 18 else "?"
			var tag := "end%d free%d %s" % [int(li2[2]), int(li2[7]), hd]
			if census_prev.has(fk):
				var pv: Array = census_prev[fk]
				var gm := "g-mv" if pv[0] != gs else (("g-null" if census_ever.has(fk) else "g-never") if g == null else ("g-empty" if (g as Array).size() == 0 else "g-st"))
				var em := "e-mv" if pv[1] != es else ("e-empty" if hv.size() == 0 else "e-st")
				var k := "%s %s %s" % [tag, gm, em]
				census_acc[k] = int(census_acc.get(k, 0)) + 1
				if gm == "g-st" and em == "e-mv" and census_ex.size() < 12:
					census_ex.append("t %d side %d out line %d end %d info %s front %d game %s engine %s" % [t, si, ol, int(li2[2]), li2, fk, gs, es])
			census_prev[fk] = [gs, es]
	if t - census_print >= census_every * 10:
		census_print = t
		var ks := census_acc.keys()
		ks.sort_custom(func(x, y): return int(census_acc[x]) > int(census_acc[y]))
		var parts := []
		for k in ks:
			parts.append("%s:%d" % [k, census_acc[k]])
		print("census t %d: %s" % [t, ", ".join(parts)])
		for ex in census_ex:
			print("  census ex %s" % ex)
		census_ex.clear()


func _net(eng: RefCounted, lanes: Dictionary, t: int, l0: int) -> void:
	var q := [[l0, 0]]
	var seen := {l0: true}
	print("net t %d from line %d" % [t, l0])
	while not q.is_empty() and seen.size() < 600:
		var cur: Array = q.pop_front()
		var ln := int(cur[0])
		var li: PackedInt64Array = eng.call("line_info", ln)
		var lp: PackedInt64Array = eng.call("line_pieces", ln)
		var gc := 0
		var gk := 0
		for pk: int in lp:
			var g: Variant = lanes.get(pk)
			if g != null:
				gk += 1
				gc += (g as PackedInt64Array).size() / 2 if g is PackedInt64Array else (g as Array).size() / 2
		var extra := ""
		var outs := []
		if int(li[2]) == 3 and int(li[3]) >= 0:
			outs.append(int(li[3]))
		elif int(li[2]) == 4:
			var lj: PackedInt64Array = eng.call("line_junction", ln)
			if lj.size() > 0 and int(lj[0]) >= 0:
				var si: PackedInt64Array = eng.call("side_info", int(lj[0]))
				extra = " side %d in %d,%d out %d,%d mode %d prio %d/%d cross %d holds %d/%d" % [int(lj[0]), si[2], si[3], si[4], si[5], si[9], si[6], si[7], si[13], si[15], si[18]]
				outs.append(int(si[4]))
				outs.append(int(si[5]))
		var lg: PackedInt64Array = eng.call("ledger", ln)
		if int(lg[6]) + int(lg[4]) >= 20:
			print("  drain line %d depth %d end %d free %d count %d out_front %d out_take %d in_rebuild %d out_rebuild %d" % [ln, cur[1], li[2], li[7], lg[0], lg[6], lg[4], lg[3], lg[7]])
		if int(cur[1]) == 0:
			print("  ledger [count, in_put, in_hand, in_rebuild, out_take, out_hand, out_front, out_rebuild, in_cross, out_cross, in_join, out_join, in_back, out_back] %s" % [eng.call("ledger", ln)])
		if int(cur[1]) <= 1:
			print("%s line %d speed %d len %d end %d pieces %d engine %d game %d (%d of %d pieces in truth) free %d%s" % [
			"  ".repeat(mini(int(cur[1]), 10)), ln, li[0], li[1], li[2], li[4], li[5], gc, gk, lp.size(), li[7], extra])
		for o: int in outs:
			if o >= 0 and not seen.has(o):
				seen[o] = true
				q.append([o, int(cur[1]) + 1])


## (--lag) Updates arrive on their tick at 60 UPS; the worker takes each as it measured here, one at a time.
func _lag_report() -> void:
	var tick_us := 1000000.0 / 60.0
	var free_at := 0.0
	var lags := PackedFloat64Array()
	var behind := [0, 0, 0, 0]  # updates done more than 2, 4, 8, 12 ticks after they came
	for i in lag_ticks.size():
		var arrive := float(lag_ticks[i] - lag_ticks[0]) * tick_us
		var start := maxf(arrive, free_at)
		free_at = start + float(lag_us[i])
		var lt := (free_at - arrive) / tick_us
		lags.append(lt)
		for j in 4:
			if lt > [2.0, 4.0, 8.0, 12.0][j]:
				behind[j] += 1
	var sorted := lags.duplicate()
	sorted.sort()
	var us_sorted := lag_us.duplicate()
	us_sorted.sort()
	var n := sorted.size()
	if n == 0:
		return
	var gap := float(lag_ticks[n - 1] - lag_ticks[0]) / maxf(1.0, float(n - 1))
	print("lag: %d updates, one every %.1f ticks; worker ms p50 %.1f p99 %.1f max %.1f; done after (ticks) p50 %.1f p99 %.1f max %.1f; over 2/4/8/12 ticks: %d/%d/%d/%d" % [
		n, gap, us_sorted[n / 2] / 1000.0, us_sorted[mini(n - 1, n * 99 / 100)] / 1000.0, us_sorted[n - 1] / 1000.0,
		sorted[n / 2], sorted[mini(n - 1, n * 99 / 100)], sorted[n - 1], behind[0], behind[1], behind[2], behind[3]])
	var q := PackedStringArray()
	for part in 4:
		var hi := 0.0
		var over := 0
		for i in range(n * part / 4, n * (part + 1) / 4):
			hi = maxf(hi, lags[i])
			over += 1 if lags[i] > 12.0 else 0
		q.append("%.0f (%d over 12)" % [hi, over])
	print("lag by quarter of the run, worst ticks: " + ", ".join(q))


## (--router-parity) One update through C++ table_route(), checking C++ router invariants.
func _parity(parts: Array) -> void:
	var n := 0
	for m: Dictionary in parts:
		var lm: Variant = m.get("lm")
		if lm is Array or lm is PackedInt64Array:
			n += int(lm.size()) / 12
	var t1 := Time.get_ticks_usec()
	var b: Dictionary = par_rt.call("table_route", parts)
	var t2 := Time.get_ticks_usec()
	par_us[1] += t2 - t1
	if n > par_max[0]:
		par_max = [n, 0, t2 - t1, str(par_rt.get("last_rt_us"))]
	par_n[0] += 1
	var v2_n := int(par_rt.call("v2_count"))
	var v1_n := int(par_rt.call("v1_count"))
	var tot_n := int(par_rt.call("lanes_count"))
	if v2_n + v1_n != tot_n:
		par_n[1] += 1
		if par_n[1] <= 5:
			print("router parity: update k %d (%d lanes) invariant mismatch: v2=%d v1=%d tot=%d" % [
				int(parts[0].get("k", 0)) if parts.size() > 0 else -1, n, v2_n, v1_n, tot_n])
	(par_rt.get("_rt") as RefCounted).call("clear_pc_dirty")


func _gp_tp_map(tp: Array) -> Dictionary:
	var out := {}
	for e_v in tp:
		var e := e_v as Array
		var key := int(e[0])
		var pts := e[1] as PackedInt32Array
		var counts: Dictionary = out.get(key, {})
		for i in range(0, pts.size(), 2):
			var pk := (int(pts[i]) << 32) ^ (int(pts[i + 1]) & 0xFFFFFFFF)
			counts[pk] = int(counts.get(pk, 0)) + 1
		out[key] = counts
	return out


func _gpu_parity_step(dt: float, want: PackedInt64Array, st: String) -> void:
	if gp_max_ticks > 0 and gp_ticks_done >= gp_max_ticks:
		return
	gp_ticks_done += 1
	var draw_lines := want
	for fi in gp_frames:
		var clk := dt + float(fi) / float(gp_frames)
		cdraw.call("frame", draw_lines, clk)
		var gres: Dictionary = cdraw2.call("gpu_frame", draw_lines, clk, false, 0)
		var ib := 0
		var ipages: Array = (gres.get("items_pages", {}) as Dictionary).get("pages", [])
		for e_v in ipages:
			ib += ((e_v as Array)[1] as Image).get_data_size()
		var bb := 0
		var bpages: Array = (gres.get("blocks_pages", {}) as Dictionary).get("pages", [])
		for e_v in bpages:
			bb += ((e_v as Array)[1] as Image).get_data_size()
		var ob := 0
		var limg: Variant = gres.get("lines_img")
		if limg is Image:
			ob += (limg as Image).get_data_size()
		var gimg: Variant = gres.get("geo_img")
		if gimg is Image:
			ob += (gimg as Image).get_data_size()
		gp_bytes.append(ib + bb + ob)
		gp_item_bytes.append(ib)
		gp_blk_bytes.append(bb)
		gp_total_frames += 1

		# Check full truth_points() multiset parity on whole ticks
		if fi == 0:
			gp_tp_checked_frames += 1
			var tp_c: Array = cdraw.call("truth_points", PackedFloat32Array())
			var tp_g: Array = cdraw2.call("truth_points", PackedFloat32Array())
			if _gp_tp_map(tp_c) == _gp_tp_map(tp_g):
				gp_tp_exact_frames += 1

		# Item-by-item comparison on EVERY frame (whole + fractional) over the station's lines
		var ca: PackedFloat64Array = cdraw.call("items_at", clk, draw_lines)
		var ga: PackedFloat64Array = cdraw2.call("gpu_eval_items_at", clk, draw_lines)
		var cm := {}
		for i in range(0, ca.size(), 7):
			cm[int(ca[i])] = i
		var gm := {}
		for i in range(0, ga.size(), 7):
			gm[int(ga[i])] = i
		if gp_watch_uid >= 0 and (cm.has(gp_watch_uid) or gm.has(gp_watch_uid)):
			var ci_w: int = int(cm.get(gp_watch_uid, -1))
			var gi_w: int = int(gm.get(gp_watch_uid, -1))
			var cs_w: Variant = [int(ca[ci_w + 1]), ca[ci_w + 2], ca[ci_w + 3], ca[ci_w + 5], ca[ci_w + 6]] if ci_w >= 0 else null
			var gs_w: Variant = [int(ga[gi_w + 1]), ga[gi_w + 2], ga[gi_w + 3], ga[gi_w + 5], ga[gi_w + 6]] if gi_w >= 0 else null
			print("  WATCH uid=%d clk=%.3f cpu=%s gpu=%s hist=%s" % [
				gp_watch_uid, clk, cs_w, gs_w, cdraw2.call("item_debug", gp_watch_uid)])
		var is_whole := (fi == 0)
		for uid_v in cm:
			var uid := int(uid_v)
			var ci := int(cm[uid_v])
			if is_whole:
				gp_whole_items += 1
			else:
				gp_frac_items += 1
			if not gm.has(uid):
				gp_missing += 1
				if gp_samples < 5:
					gp_samples += 1
					print("gpu-parity DIFF #%d [%s clk=%.3f] uid=%d MISSING in GPU (cpu=[%d, %.2f, %.3f, %.3f]) cpu_hist=%s gpu_hist=%s" % [
						gp_samples, st, clk, uid, int(ca[ci + 1]), ca[ci + 2], ca[ci + 3], ca[ci + 5],
						cdraw.call("item_debug", uid), cdraw2.call("item_debug", uid)])
				continue
			var gi := int(gm[uid])
			var dx256 := absi(roundi(ca[ci + 3] * 256.0) - roundi(ga[gi + 3] * 256.0))
			var dz256 := absi(roundi(ca[ci + 5] * 256.0) - roundi(ga[gi + 5] * 256.0))
			var d256 := maxi(dx256, dz256)
			if d256 > 0:
				if is_whole:
					gp_whole_gt0 += 1
				else:
					gp_frac_gt0 += 1
			if d256 > 1:
				if is_whole:
					gp_whole_gt1 += 1
				else:
					gp_frac_gt1 += 1
				if gp_samples < 5:
					gp_samples += 1
					print("gpu-parity DIFF #%d [%s clk=%.3f] uid=%d line=%d cpu_p=%.2f gpu_p=%.2f dx256=%d dz256=%d cpu_hist=%s gpu_hist=%s" % [
						gp_samples, st, clk, uid, int(ca[ci + 1]), ca[ci + 2], ga[gi + 2], dx256, dz256,
						cdraw.call("item_debug", uid), cdraw2.call("item_debug", uid)])
		for uid_v in gm:
			if not cm.has(uid_v):
				var gi := int(gm[uid_v])
				gp_missing += 1
				if gp_samples < 5:
					gp_samples += 1
					print("gpu-parity DIFF #%d [%s clk=%.3f] uid=%d EXTRA in GPU (gpu=[%d, %.2f, %.3f, %.3f]) cpu_hist=%s gpu_hist=%s" % [
						gp_samples, st, clk, int(uid_v), int(ga[gi + 1]), ga[gi + 2], ga[gi + 3], ga[gi + 5],
						cdraw.call("item_debug", int(uid_v)), cdraw2.call("item_debug", int(uid_v))])


func _gpu_parity_report() -> void:
	if gp_total_frames == 0:
		print("gpu-parity: 0 frames evaluated")
		return
	var sb := Array(gp_bytes)
	sb.sort()
	var sib := Array(gp_item_bytes)
	sib.sort()
	var sbb := Array(gp_blk_bytes)
	sbb.sort()
	var sum_b := 0
	var zero_n := 0
	var sum_ib := 0
	var sum_bb := 0
	for b_v in gp_bytes:
		var b := int(b_v)
		sum_b += b
		if b == 0:
			zero_n += 1
	for b_v in gp_item_bytes:
		sum_ib += int(b_v)
	for b_v in gp_blk_bytes:
		sum_bb += int(b_v)
	var n := sb.size()
	var mean_kb := float(sum_b) / float(n) / 1024.0
	var med_kb := float(int(sb[n / 2])) / 1024.0
	var p95_kb := float(int(sb[mini(n - 1, int(float(n) * 0.95))])) / 1024.0
	var max_kb := float(int(sb[n - 1])) / 1024.0
	var zero_pct := 100.0 * float(zero_n) / float(n)
	var item_kb := float(sum_ib) / float(n) / 1024.0
	var blk_kb := float(sum_bb) / float(n) / 1024.0
	var item_med_kb := float(int(sib[n / 2])) / 1024.0
	var blk_med_kb := float(int(sbb[n / 2])) / 1024.0
	var tp_pct := (100.0 * float(gp_tp_exact_frames) / float(gp_tp_checked_frames)) if gp_tp_checked_frames > 0 else 100.0
	print("gpu-parity: %d frames (%d/tick), truth_points exact %d/%d (%.2f%%), missing/extra %d" % [
		gp_total_frames, gp_frames, gp_tp_exact_frames, gp_tp_checked_frames, tp_pct, gp_missing])
	print("gpu-parity items: whole %d (>0: %d, >1/256: %d); frac %d (>0: %d, >1/256: %d)" % [
		gp_whole_items, gp_whole_gt0, gp_whole_gt1, gp_frac_items, gp_frac_gt0, gp_frac_gt1])
	print("gpu-parity upload: mean %.1f KB/f (items %.1f, blocks %.1f), med %.1f KB/f (items %.1f, blocks %.1f), p95 %.1f KB/f, max %.1f KB/f, zero-upload %.1f%% (%d/%d)" % [
		mean_kb, item_kb, blk_kb, med_kb, item_med_kb, blk_med_kb, p95_kb, max_kb, zero_pct, zero_n, n])
