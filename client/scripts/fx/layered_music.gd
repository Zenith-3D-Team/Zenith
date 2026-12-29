extends Node

const RealTime := preload("res://scripts/util/real_time.gd")
## Space Age's layered music tracks (ambient-sound `variable_sound`), read from the player's own
## install and played on the Music bus. ambience.gd owns one; sound_bank.gd parses the tracks.
## Fields as in https://lua-api.factorio.com/latest/types/VariableAmbientSoundVariableSound.html
## and its linked pages. The scheduling (begin(), advance()) is a pure function of the parsed track,
## a seeded generator, the time asked for and the samples' lengths; the node only plays its events.
##
## Where the docs leave something open, the simplest reading, said once here or beside the code:
## pauses, sample_length and sublayer offsets count steps of the alignment grid (aquilo-5's own
## comment: a start_pause of 70 at 12600 samples is 20 seconds).

signal finished

const VOICES := 32
const LOOKAHEAD := 5.0  # seconds ahead a sample is chosen, so it is loaded by its time
const END_FADE := 4.0  # the last seconds of length_seconds fade out
const GIVE_UP := 10.0  # a sample that hasn't loaded in this long is left out
const MAX_CHANGES := 64  # state changes in one call, against a loop of zero-length states

## path -> AudioStream, or null while it loads (ambience.gd gives SoundBank's).
var load_stream := Callable()
var paused := false
var active := false

var _run: Dictionary = {}
var _clock := 0.0
var _queue: Array = []  # [time, path, volume] not started yet
var _players: Array = []
var _asked := {}  # path -> clock when first asked for
var _fade_left := -1.0
var _fade_time := 1.0


# --- Parsing ---------------------------------------------------------------------------------------

static var _TOKEN := RegEx.create_from_string("--\\[\\[[\\s\\S]*?\\]\\]|--[^\\n]*|\"[^\"\\n]*\"|-?\\d+(?:\\.\\d+)?|[A-Za-z_]\\w*|[{}()=,;]")


## One prototype file (`return {type = "ambient-sound", ... variable_sound = {...}}`) as a track,
## or {} when it isn't one. No Lua is run: tables, literals, `local` names and sound_variations().
static func parse(text: String) -> Dictionary:
	var tokens: Array = []
	for m in _TOKEN.search_all(text):
		if not m.get_string().begins_with("--"):
			tokens.append(m.get_string())
	var at := [0]
	var names := {}
	while at[0] < tokens.size():
		var word := str(tokens[at[0]])
		at[0] += 1
		if word == "local" and at[0] + 2 < tokens.size():
			var name := str(tokens[at[0]])
			at[0] += 2  # the name and "="
			names[name] = _value(tokens, at, names)
		elif word == "return":
			var raw: Variant = _value(tokens, at, names)
			return _track(raw) if raw is Dictionary else {}
	return {}


static func _value(tokens: Array, at: Array, names: Dictionary) -> Variant:
	if at[0] >= tokens.size():
		return null
	var t := str(tokens[at[0]])
	at[0] += 1
	if t == "{":
		return _table(tokens, at, names)
	if t.begins_with("\""):
		return t.substr(1, t.length() - 2)
	if t.is_valid_float():
		return t.to_float()
	if t == "true" or t == "false":
		return t == "true"
	if at[0] < tokens.size() and str(tokens[at[0]]) == "(":
		at[0] += 1
		var args: Array = []
		while at[0] < tokens.size() and str(tokens[at[0]]) != ")":
			if str(tokens[at[0]]) == ",":
				at[0] += 1
				continue
			args.append(_value(tokens, at, names))
		at[0] += 1
		return _variations(args) if t == "sound_variations" else null
	return names.get(t)


## A table: a Dictionary when it has keys (or is empty), an Array otherwise.
static func _table(tokens: Array, at: Array, names: Dictionary) -> Variant:
	var keyed := {}
	var listed: Array = []
	while at[0] < tokens.size():
		var t := str(tokens[at[0]])
		if t == "}":
			at[0] += 1
			break
		if t == "," or t == ";":
			at[0] += 1
		elif at[0] + 1 < tokens.size() and str(tokens[at[0] + 1]) == "=":
			at[0] += 2
			keyed[t] = _value(tokens, at, names)
		else:
			listed.append(_value(tokens, at, names))
	if listed.is_empty():
		return keyed
	return listed


static func _variations(args: Array) -> Array:
	var out: Array = []
	if args.size() < 2:
		return out
	var volume := float(args[2]) if args.size() > 2 else 0.5
	for i in range(1, int(args[1]) + 1):
		out.append({"filename": "%s-%d.ogg" % [str(args[0]), i], "volume": volume})
	return out


## A Sound (or a list of them) as [[path, volume], ...].
static func _samples(v: Variant) -> Array:
	var out: Array = []
	if v is Array:
		for e: Variant in v:
			out.append_array(_samples(e))
	elif v is String:
		out.append([_path(str(v)), 1.0])
	elif v is Dictionary and v.has("filename"):
		out.append([_path(str(v["filename"])), float(v.get("volume", 1.0))])
	elif v is Dictionary and v.has("variations"):
		out = _samples(v["variations"])
	return out


static func _path(file: String) -> String:
	if file.begins_with("__"):
		var end := file.find("__/", 2)
		if end > 0:
			return file.substr(2, end - 2) + file.substr(end + 2)
	return file


static func _list(v: Variant) -> Array:
	var out: Array = []
	if v is Array:
		out = v
	return out


static func _track(raw: Dictionary) -> Dictionary:
	var vs: Variant = raw.get("variable_sound")
	if not (vs is Dictionary):
		return {}
	var layers: Array = []
	var layer_names: Array = []
	for l: Dictionary in _list(vs.get("layers")):
		layer_names.append(str(l.get("name", "")))
	for l: Dictionary in _list(vs.get("layers")):
		layers.append(_layer(l, layer_names))
	var states: Array = []
	var state_names: Array = []
	for s: Dictionary in _list(vs.get("states")):
		state_names.append(str(s.get("name", "")))
	for s: Dictionary in _list(vs.get("states")):
		states.append(_state(s, state_names, layer_names))
	if layers.is_empty() or states.is_empty() or float(vs.get("length_seconds", 0)) <= 0.0:
		return {}
	var planets: Array = _list(raw.get("planets")).duplicate()
	if raw.has("planet"):
		planets.append(str(raw["planet"]))
	if raw.get("play_on_all_surfaces", false):
		planets.append("*")
	var inter := _samples(vs.get("intermezzo"))
	return {"name": str(raw.get("name", "")), "planets": planets,
		"kind": str(raw.get("track_type", "main-track")), "weight": float(raw.get("weight", 1.0)),
		"length": float(vs["length_seconds"]), "grid": float(vs.get("alignment_samples", 12600)) / 44100.0,
		"layers": layers, "states": states, "intermezzo": inter[0] if not inter.is_empty() else []}


static func _layer(l: Dictionary, layer_names: Array) -> Dictionary:
	var variants: Array = []
	for v: Variant in _list(l.get("variants")):
		variants.append(_samples(v))
	return {"name": str(l.get("name", "")), "variants": variants,
		"mode": str(l.get("composition_mode", "randomized")),
		"control": layer_names.find(str(l.get("control_layer", ""))),
		"mapping": _list(l.get("control_layer_sample_mapping")),
		"has_start": bool(l.get("has_start_sample", false)), "has_end": bool(l.get("has_end_sample", false)),
		"sublayers": int(l.get("number_of_sublayers", 1)), "start_offset": l.get("sublayer_starting_offset"),
		"offset": l.get("sublayer_offset"), "sample_length": l.get("sample_length")}


static func _state(s: Dictionary, state_names: Array, layer_names: Array) -> Dictionary:
	var next: Array = []
	if s.has("next_state"):
		next.append({"to": state_names.find(str(s["next_state"])), "weight": 1.0})
	for n: Dictionary in _list(s.get("next_states")):
		var c: Dictionary = n.get("conditions", {})
		var item := {"to": state_names.find(str(n.get("state", ""))), "weight": float(c.get("weight", 1.0))}
		if c.has("previous_state"):
			item["previous"] = state_names.find(str(c["previous_state"]))
		var playing := _list(c.get("layer_sample"))
		if playing.size() == 2:
			item["layer"] = layer_names.find(str(playing[0]))
			item["sample"] = int(playing[1]) - 1
		next.append(item)
	var done_layers: Array = []
	for name: Variant in _list(s.get("next_state_layers_finished_layers")):
		done_layers.append(layer_names.find(str(name)))
	var kind := str(s.get("type", "regular"))
	var trigger := str(s.get("next_state_trigger", "duration" if kind == "intermezzo" else ""))
	return {"name": str(s.get("name", "")), "type": kind, "next": next, "trigger": trigger,
		"finished": done_layers, "duration": float(s.get("state_duration_seconds", -1.0)),
		"props": _list(s.get("layers_properties")), "enabled_count": s.get("number_of_enabled_layers"),
		"start_pause": s.get("start_pause"), "end_pause": s.get("end_pause")}


# --- Scheduling ------------------------------------------------------------------------------------

## A RandomRange (number or {min, max}) or a ProbabilityTable ({{value, weight}, ...}).
static func draw(rng: RandomNumberGenerator, spec: Variant, fallback: int) -> int:
	if spec is float or spec is int:
		return int(spec)
	if not (spec is Array) or spec.is_empty():
		return fallback
	if not (spec[0] is Array):
		return rng.randi_range(int(spec[0]), int(spec[spec.size() - 1]))
	var weights: Array = []
	for e: Array in spec:
		weights.append(float(e[1]))
	return int(spec[_weighted(rng, weights)][0])


static func _weighted(rng: RandomNumberGenerator, weights: Array) -> int:
	var total := 0.0
	for w: float in weights:
		total += w
	var r := rng.randf() * total
	for i in weights.size():
		r -= float(weights[i])
		if r < 0.0:
			return i
	return weights.size() - 1


## A new run of the track at time 0, in its first state.
static func begin(track: Dictionary, rng: RandomNumberGenerator) -> Dictionary:
	var layers: Array = []
	for i in track["layers"].size():
		layers.append({"lanes": [], "sample": -1, "from": 0.0, "until": 0.0, "last": -1, "bag": []})
	var run := {"track": track, "rng": rng, "layers": layers, "state": -1, "previous": -1,
		"state_at": 0.0, "now": 0.0, "inter": {}, "done": false}
	_enter(run, 0, 0.0)
	return run


## The samples starting up to `until` seconds into the track, [time, path, volume] in time order.
## `length_of` gives a sample's seconds, or below 0 while it isn't known: the run waits there.
static func advance(run: Dictionary, until: float, length_of: Callable) -> Array:
	var events: Array = []
	var changes := 0
	var changed_at := -1.0
	var length: float = run["track"]["length"]
	while not run["done"]:
		if run["state_at"] != changed_at:
			changed_at = run["state_at"]
			changes = 0
		elif changes >= MAX_CHANGES:
			run["done"] = true
			break
		var state: Dictionary = run["track"]["states"][run["state"]]
		if state["trigger"] == "layers-finished" and _all_finished(run, state["finished"]):
			changes += 1
			_leave(run, run["now"])
			continue
		var next := _next_lane(run)
		var at: float = next[1]["at"] if not next.is_empty() else INF
		var ends := INF
		if state["trigger"] == "duration" and state["duration"] >= 0.0:
			ends = run["state_at"] + state["duration"]
		var t := minf(at, ends)
		if t > until or t >= length:
			break
		run["now"] = t
		if ends <= at:
			changes += 1
			_leave(run, ends)
		elif next[0] < 0:
			if not _step_intermezzo(run, next[1], length_of, events):
				break
		elif not _step(run, next[0], next[1], length_of, events):
			break
	return events


## [layer index (-1: the intermezzo), lane] of the earliest thing to do, or [].
static func _next_lane(run: Dictionary) -> Array:
	var best: Array = []
	var inter: Dictionary = run["inter"]
	if not inter.is_empty() and not inter["done"]:
		best = [-1, inter]
	for i in run["layers"].size():
		for lane: Dictionary in run["layers"][i]["lanes"]:
			if not lane["done"] and (best.is_empty() or lane["at"] < best[1]["at"]):
				best = [i, lane]
	return best


static func _all_finished(run: Dictionary, layers: Array) -> bool:
	for i: int in layers:
		for lane: Dictionary in run["layers"][i]["lanes"]:
			if not lane["done"]:
				return false
	return true


## The state's trigger at time t: the next state by weight among those whose conditions hold. With
## none holding, a timed state goes on and counts again; any other has nowhere to go and ends.
static func _leave(run: Dictionary, t: float) -> void:
	var state: Dictionary = run["track"]["states"][run["state"]]
	var open: Array = []
	var weights: Array = []
	for n: Dictionary in state["next"]:
		if n.has("previous") and n["previous"] != run["previous"]:
			continue
		if n.has("layer"):
			var layer: Dictionary = run["layers"][n["layer"]]
			# The sample just ending at the change still counts as playing.
			if layer["sample"] != n["sample"] or t > layer["until"] + 0.001:
				continue
		open.append(n["to"])
		weights.append(n["weight"])
	if open.is_empty():
		run["state_at"] = t
		run["done"] = state["trigger"] != "duration" or state["duration"] <= 0.0
		return
	_enter(run, open[_weighted(run["rng"], weights)], t)


static func _enter(run: Dictionary, index: int, t: float) -> void:
	run["previous"] = run["state"]
	run["state"] = index
	run["state_at"] = t
	run["now"] = t
	run["inter"] = {}
	var track: Dictionary = run["track"]
	var state: Dictionary = track["states"][maxi(index, 0)]
	for layer: Dictionary in run["layers"]:
		layer["lanes"] = []
	if index < 0 or state["type"] == "stop":
		run["done"] = true
	elif state["type"] == "intermezzo":
		var wait: float = draw(run["rng"], state["start_pause"], 0) * track["grid"]
		run["inter"] = {"at": t + wait, "done": track["intermezzo"].is_empty(), "ending": false}
	else:
		var on := _enabled(run, state)
		for i in run["layers"].size():
			if on[i]:
				run["layers"][i]["lanes"] = _lanes(run, i, t)


static func _enabled(run: Dictionary, state: Dictionary) -> Array:
	var rng: RandomNumberGenerator = run["rng"]
	var count: int = run["layers"].size()
	var on: Array = []
	on.resize(count)
	var props: Array = state["props"]
	if state["enabled_count"] == null:
		for i in count:
			on[i] = i >= props.size() or bool(props[i].get("enabled", true))
		return on
	on.fill(false)
	var left: Array = range(count)
	for n in mini(draw(rng, state["enabled_count"], count), count):
		on[left.pop_at(rng.randi_range(0, left.size() - 1))] = true
	return on


static func _props(run: Dictionary, i: int) -> Dictionary:
	var props: Array = run["track"]["states"][run["state"]]["props"]
	var out: Dictionary = {}
	if i < props.size():
		out = props[i]
	return out


## The layer's lanes for a state starting at t: one, or one per sublayer when sublayers start at an
## offset. A sample still running from the state before finishes first (the docs don't say).
static func _lanes(run: Dictionary, i: int, t: float) -> Array:
	var layer: Dictionary = run["track"]["layers"][i]
	var rng: RandomNumberGenerator = run["rng"]
	var grid: float = run["track"]["grid"]
	var p := _props(run, i)
	var count: int = layer["sublayers"] if layer["start_offset"] != null else 1
	var start := maxf(t + draw(rng, p.get("start_pause"), 0) * grid, run["layers"][i]["until"])
	var out: Array = []
	for n in count:
		if n > 0:
			start += draw(rng, layer["start_offset"], 1) * grid
		out.append({"at": _aligned(start, grid), "done": false, "ending": false, "pos": 0, "length": 1,
			"reps": draw(rng, p.get("number_of_repetitions"), -1), "played": 0, "pick": -2, "memory": []})
	return out


static func _aligned(t: float, grid: float) -> float:
	return ceilf(t / grid - 0.0001) * grid


## One lane's turn: its next sample (or silence), then when the one after is due.
static func _step(run: Dictionary, i: int, lane: Dictionary, length_of: Callable, events: Array) -> bool:
	if lane["ending"]:
		lane["done"] = true
		return true
	var layer: Dictionary = run["track"]["layers"][i]
	var state_layer: Dictionary = run["layers"][i]
	var rng: RandomNumberGenerator = run["rng"]
	var grid: float = run["track"]["grid"]
	var p := _props(run, i)
	var variant := clampi(int(p.get("variant", 1)) - 1, 0, layer["variants"].size() - 1)  # unset: the first
	var samples: Array = layer["variants"][variant]
	if lane["pick"] == -2:  # not chosen yet (it stays while its length is awaited)
		if lane["pos"] == 0:
			lane["length"] = maxi(1, draw(rng, p.get("sequence_length"), 1))
		lane["pick"] = _choose(run, i, lane, samples.size(), p)
		lane["silent"] = rng.randf() < float(p.get("silence_instead_of_sample_probability", 0.0))
	var pick: int = lane["pick"]
	var sample: Array = samples[pick] if pick >= 0 else []
	var seconds := grid
	if layer["sample_length"] != null or layer["offset"] != null:
		var spec: Variant = layer["offset"] if layer["offset"] != null else layer["sample_length"]
		seconds = maxi(1, draw(rng, spec, 1)) * grid
	elif not sample.is_empty():
		var known: float = length_of.call(sample[0])
		if known < 0.0:
			return false
		seconds = maxf(grid, _aligned(known, grid))
	var t: float = lane["at"]
	if not sample.is_empty():
		state_layer["sample"] = pick
		state_layer["from"] = t
		state_layer["until"] = t + seconds
		state_layer["last"] = pick
		if not lane["silent"]:
			events.append([t, sample[0], sample[1]])
	lane["pick"] = -2
	lane["played"] += 1
	lane["at"] = t + seconds + _pause_after(run, lane, p) * grid
	return true


## The pause in grid steps after the sample just played. A repetition is a whole sequence where
## sequence_length is set (the tracks' "long" and "short" states), else one sample.
static func _pause_after(run: Dictionary, lane: Dictionary, p: Dictionary) -> int:
	var rng: RandomNumberGenerator = run["rng"]
	lane["pos"] += 1
	if lane["pos"] < lane["length"]:
		return draw(rng, p.get("pause_between_samples"), 0)
	lane["pos"] = 0
	if lane["reps"] > 0:
		lane["reps"] -= 1
	if lane["reps"] == 0:
		lane["ending"] = true
		if p.has("end_pause"):
			return draw(rng, p["end_pause"], 0)
	return draw(rng, p.get("pause_between_repetitions"), 0)


## The index of the lane's next sample in its variant, or -1 for none.
static func _choose(run: Dictionary, i: int, lane: Dictionary, count: int, p: Dictionary) -> int:
	var layer: Dictionary = run["track"]["layers"][i]
	var state_layer: Dictionary = run["layers"][i]
	var rng: RandomNumberGenerator = run["rng"]
	if count <= 0:
		return -1
	# Without a sequence_length the whole state is one sequence, for the start sample.
	var first: bool = lane["pos"] == 0 and (p.has("sequence_length") or lane["played"] == 0)
	if layer["has_start"] and first:
		return 0
	if layer["has_end"] and lane["length"] > 1 and lane["pos"] == lane["length"] - 1:
		return count - 1
	var pool: Array = range(1 if layer["has_start"] else 0, count - 1 if layer["has_end"] else count)
	if layer["mode"] == "layer-controlled" and layer["control"] >= 0:
		pool = _controlled(run, layer, lane["at"], pool)
	elif layer["mode"] == "semi-randomized" and lane["memory"].size() >= lane["length"]:
		return lane["memory"][lane["pos"]]
	elif layer["mode"] == "shuffled":
		# The bag is the layer's: a state with another variant may allow fewer samples than it holds.
		var bag: Array = state_layer["bag"].filter(func(n: int) -> bool: return pool.has(n))
		if bag.is_empty():
			bag = pool.duplicate()
		state_layer["bag"] = bag
		if bag.is_empty():
			return -1
		return bag.pop_at(rng.randi_range(0, bag.size() - 1))
	if pool.size() > 1:
		pool.erase(state_layer["last"])  # never the same twice in a row
	if pool.is_empty():
		return -1
	var pick: int = pool[rng.randi_range(0, pool.size() - 1)]
	if layer["mode"] == "semi-randomized":
		lane["memory"].append(pick)
	return pick


## What the control layer's sample at time t allows. With the control layer not playing, any sample
## (two layers that control each other would otherwise never start).
static func _controlled(run: Dictionary, layer: Dictionary, t: float, pool: Array) -> Array:
	var by: Dictionary = run["layers"][layer["control"]]
	if by["sample"] < 0 or t < by["from"] - 0.001 or t >= by["until"] - 0.001:
		return pool
	var out: Array = []
	if by["sample"] < layer["mapping"].size():
		for n: Variant in layer["mapping"][by["sample"]]:
			if pool.has(int(n) - 1):
				out.append(int(n) - 1)
	return out


## The intermezzo state: its one sound after start_pause; without a duration the state ends with it.
static func _step_intermezzo(run: Dictionary, inter: Dictionary, length_of: Callable, events: Array) -> bool:
	var state: Dictionary = run["track"]["states"][run["state"]]
	if inter["ending"]:
		inter["done"] = true
		if state["duration"] < 0.0:
			_leave(run, inter["at"])
		return true
	var sample: Array = run["track"]["intermezzo"]
	var known: float = length_of.call(sample[0])
	if known < 0.0:
		return false
	events.append([inter["at"], sample[0], sample[1]])
	var grid: float = run["track"]["grid"]
	inter["at"] += maxf(grid, _aligned(known, grid)) + draw(run["rng"], state["end_pause"], 0) * grid
	inter["ending"] = true
	return true


# --- Playing ---------------------------------------------------------------------------------------

func _ready() -> void:
	for i in VOICES:
		var p := AudioStreamPlayer.new()
		p.bus = "Music"
		add_child(p)
		_players.append(p)


func _exit_tree() -> void:
	stop()


func play(track: Dictionary, seed_value := -1) -> void:
	stop()
	var rng := RandomNumberGenerator.new()
	if seed_value < 0:
		rng.randomize()
	else:
		rng.seed = seed_value
	_run = begin(track, rng)
	_clock = 0.0
	active = true


func stop() -> void:
	active = false
	paused = false
	_fade_left = -1.0
	_run = {}
	_queue.clear()
	_asked.clear()
	for p: AudioStreamPlayer in _players:
		p.stop()
		p.stream = null
		p.stream_paused = false


func set_paused(on: bool) -> void:
	paused = on
	for p: AudioStreamPlayer in _players:
		p.stream_paused = on


## Fades to silence over `seconds`, then stops and reports finished.
func fade_out(seconds: float) -> void:
	_fade_time = maxf(seconds, 0.01)
	_fade_left = _fade_time


## The fade is off: the track plays on.
func fade_cancel() -> void:
	_fade_left = -1.0


## Seconds into the track.
func position() -> float:
	return _clock


func _process(delta: float) -> void:
	delta = RealTime.delta(delta)  # (goes on under a paused menu)
	tick(delta)


func tick(delta: float) -> void:
	if not active or paused:
		return
	_clock += delta
	var length: float = _run["track"]["length"]
	if _fade_left >= 0.0:
		_fade_left = maxf(0.0, _fade_left - delta)
	if _clock >= length or _fade_left == 0.0:
		_finish()
		return
	for e: Array in advance(_run, _clock + LOOKAHEAD, _length_of):
		_load(e[1])
		_queue.append(e)
	_start_due()
	var gain := clampf((length - _clock) / END_FADE, 0.0, 1.0)
	if _fade_left >= 0.0:
		gain *= _fade_left / _fade_time
	var sounding := false
	for p: AudioStreamPlayer in _players:
		if p.playing:
			sounding = true
			p.volume_db = linear_to_db(maxf(float(p.get_meta("volume", 1.0)) * gain, 0.0001))
	if _run["done"] and _queue.is_empty() and not sounding:
		_finish()


func _finish() -> void:
	stop()
	finished.emit()


func _load(path: String) -> AudioStream:
	var stream: AudioStream = load_stream.call(path) if load_stream.is_valid() else null
	if stream == null and not _asked.has(path):
		_asked[path] = _clock
	return stream


func _length_of(path: String) -> float:
	var stream := _load(path)
	if stream != null:
		return stream.get_length()
	return 0.0 if _clock - float(_asked[path]) > GIVE_UP else -1.0


## Starts what is due; one that loaded late joins at the point it would be at, staying on the grid.
func _start_due() -> void:
	for i in range(_queue.size() - 1, -1, -1):
		var e: Array = _queue[i]
		var late: float = _clock - float(e[0])
		if late < 0.0:
			continue
		var stream := _load(e[1])
		if stream == null:
			if late > GIVE_UP:
				_queue.remove_at(i)
			continue
		_queue.remove_at(i)
		if late < 0.1:
			late = 0.0
		if late == 0.0 or late < stream.get_length():
			_start_voice(stream, float(e[2]), late)


func _start_voice(stream: AudioStream, volume: float, from: float) -> void:
	if _players.is_empty():
		return
	var voice: AudioStreamPlayer = null
	for p: AudioStreamPlayer in _players:
		if not p.playing:
			voice = p
			break
	if voice == null:  # all busy: the one started longest ago
		voice = _players[0]
	_players.erase(voice)
	_players.append(voice)
	voice.stream = stream
	voice.set_meta("volume", volume)
	voice.volume_db = linear_to_db(maxf(volume, 0.0001))
	voice.play(from)
