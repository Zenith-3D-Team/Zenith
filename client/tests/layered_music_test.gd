extends SceneTree
## Space Age's layered music (fx/layered_music.gd): the track files' parsing, the schedule (grid
## alignment, sequences and pauses, states, enabled layers, the end) and ambience.gd playing one,
## with a made-up track in the same shape and silent streams. Then, when there is an install, every
## layered track in it parses and every sample it names is there (skipped without).
##   godot --headless --audio-driver Dummy --path client -s res://tests/layered_music_test.gd
## Prints "LAYERED MUSIC FAILS: 0" when all pass; quits with 1 otherwise.

const Layered := preload("res://scripts/fx/layered_music.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Ambience := preload("res://scripts/fx/ambience.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const TestEnv := preload("res://tests/test_env.gd")

## A grid of 1 s (44100 samples). Made up: no names or numbers of a real track.
const TRACK := """
local reps = { {2, 50}, {2, 50} }
return
{
  type = "ambient-sound", name = "made-up", track_type = "main-track", planets = {"moon"}, weight = 7,
  variable_sound =
  {
    length_seconds = 100,
    alignment_samples = 44100,
    layers =
    {
      { name = "seq", composition_mode = "randomized", -- a comment with { a brace
        variants = { sound_variations("__m__/sound/a", 3, 1.5) } },
      { name = "follow", composition_mode = "layer-controlled", control_layer = "seq",
        control_layer_sample_mapping = { {1}, {2}, {3} },
        variants = { sound_variations("__m__/sound/b", 3) } },
      { name = "wide", composition_mode = "randomized", number_of_sublayers = 2,
        sublayer_offset = 4, variants = { {"__m__/sound/c.ogg"} } },
    },
    intermezzo = {filename = "__m__/sound/i.ogg", volume = 0.5,},
    states =
    {
      { name = "one", next_state = "two", next_state_trigger = "layers-finished",
        next_state_layers_finished_layers = {"seq"},
        layers_properties = {
          { start_pause = 2, sequence_length = 3, pause_between_samples = 1,
            number_of_repetitions = reps, pause_between_repetitions = 5 },
          {}, {enabled = false} } },
      { name = "two", next_state = "rest", next_state_trigger = "duration", state_duration_seconds = 10,
        layers_properties = { {enabled = false}, {enabled = false}, {} } },
      { name = "rest", type = "intermezzo", next_state = "last", start_pause = 3 },
      { name = "last", type = "final", number_of_enabled_layers = {2, 2},
        layers_properties = { {}, {}, {} } },
    },
  },
}
"""

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("layered-music-test")
	create_timer(90.0).timeout.connect(func() -> void:
		print("FAIL layered_music_test: timed out")
		quit(1))
	_run.call_deferred()


func _run() -> void:
	var track := Layered.parse(TRACK)
	_parsing(track)
	_schedule(track)
	await _playing(track)
	await _install()
	print("LAYERED MUSIC FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)


func _parsing(track: Dictionary) -> void:
	check(not track.is_empty(), "the track parses")
	check(track["planets"] == ["moon"] and track["weight"] == 7.0 and track["kind"] == "main-track", "planets, weight, kind")
	check(track["length"] == 100.0 and is_equal_approx(track["grid"], 1.0), "length and grid")
	check(track["layers"].size() == 3 and track["states"].size() == 4, "layers and states")
	check(track["layers"][0]["variants"][0][2] == ["m/sound/a-3.ogg", 1.5], "sound_variations")
	check(track["layers"][2]["variants"][0] == [["m/sound/c.ogg", 1.0]], "a list of file names")
	check(track["layers"][1]["control"] == 0, "control layer by name")
	check(track["intermezzo"] == ["m/sound/i.ogg", 0.5], "intermezzo")
	check(track["states"][0]["props"][0]["number_of_repetitions"] is Array, "a local name's table")
	check(Layered.parse("return {type = \"ambient-sound\"}").is_empty(), "no variable_sound: not a track")


## Every sample lasts 2.5 s, so 3 grid steps.
func _events(track: Dictionary, seed_value: int, until: float) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var run := Layered.begin(track, rng)
	return Layered.advance(run, until, func(_p: String) -> float: return 2.5)


func _of(events: Array, letter: String, from := 0.0, to := 1000.0) -> Array:
	var out: Array = []
	for e: Array in events:
		if str(e[1]).get_file().begins_with(letter) and e[0] >= from and e[0] < to:
			out.append(e)
	return out


func _times(events: Array) -> Array:
	return events.map(func(e: Array) -> float: return e[0])


func _schedule(track: Dictionary) -> void:
	var events := _events(track, 1, 200.0)
	check(events == _events(track, 1, 200.0), "the same seed gives the same events")
	for e: Array in events:
		check(is_equal_approx(e[0], roundf(e[0])), "on the grid: %s" % [e])
	# start_pause 2; three samples of 3 steps with 1 between; pause 5 after the sequence; twice.
	var seq := _of(events, "a", 0.0, 34.0)
	check(_times(seq) == [2.0, 6.0, 10.0, 18.0, 22.0, 26.0], "sequences and pauses: %s" % [_times(seq)])
	for i in range(1, seq.size()):
		check(seq[i][1] != seq[i - 1][1], "no sample twice in a row")
	# The controlled layer follows the sample playing: a-N allows b-N only.
	for e: Array in _of(events, "b", 0.0, 29.0):
		for a: Array in seq:
			if e[0] >= a[0] and e[0] < a[0] + 3.0:
				check(str(e[1]).get_file().get_slice("-", 1) == str(a[1]).get_file().get_slice("-", 1), "layer-controlled: %s under %s" % [e, a])
	check(_of(events, "c", 0.0, 34.0).is_empty(), "a disabled layer is silent")
	# The last repetition's pause ends at 29 + 5 = 34: state two, 10 s, one sample every 4.
	check(_times(_of(events, "c", 34.0, 44.0)) == [34.0, 38.0, 42.0], "layers-finished, then sublayer offsets: %s" % [_times(_of(events, "c", 34.0, 44.0))])
	check(_of(events, "a", 34.0, 44.0).is_empty(), "the next state's layers")
	# 44: the intermezzo after its start pause; it ends the state; the final one has 2 of 3 layers.
	check(_times(_of(events, "i")) == [47.0], "intermezzo: %s" % [_times(_of(events, "i"))])
	var on := 0
	for letter: String in ["a", "b", "c"]:
		on += 1 if not _of(events, letter, 50.0).is_empty() else 0
	check(on == 2, "number_of_enabled_layers: %d" % on)
	check(events.back()[0] < 100.0 and events.back()[0] >= 90.0, "nothing starts after length_seconds")
	var rng := RandomNumberGenerator.new()
	var waiting := Layered.begin(track, rng)
	check(Layered.advance(waiting, 50.0, func(_p: String) -> float: return -1.0).is_empty(), "waits for a sample's length")
	var shuffled: Dictionary = track.duplicate(true)
	shuffled["layers"][0]["mode"] = "shuffled"
	var run := Layered.begin(shuffled, rng)
	var lane := {"pos": 1, "played": 1, "length": 3, "at": 0.0, "memory": []}
	run["layers"][0]["bag"] = [5, 6]  # left over from a variant with more samples
	var pick: int = Layered._choose(run, 0, lane, 2, {})
	check(pick == 0 or pick == 1, "shuffled: a smaller variant's pick is one of its own (%d)" % pick)
	shuffled["layers"][0]["has_start"] = true
	check(Layered._choose(run, 0, lane, 1, {}) == -1, "shuffled: only the start sample: none")


func _tone() -> AudioStreamWAV:
	var s := AudioStreamWAV.new()
	s.mix_rate = 8000
	var data := PackedByteArray()
	data.resize(40000)  # 2.5 s of silence, 8 bit mono
	s.data = data
	return s


func _sounding(node: Node) -> int:
	var n := 0
	for p: AudioStreamPlayer in node.get_children():
		n += 1 if p.playing and not p.stream_paused else 0
	return n


func _playing(track: Dictionary) -> void:
	var node := Layered.new()
	var tone := _tone()
	node.load_stream = func(_p: String) -> AudioStream: return tone
	root.add_child(node)
	node.set_process(false)
	var ends := [0]
	node.finished.connect(func() -> void: ends[0] += 1)
	node.play(track, 1)
	for i in 30:
		node.tick(0.1)
	await process_frame
	check(node.get_child_count() == Layered.VOICES and _sounding(node) > 0, "a voice sounds at 2 s")
	node.set_paused(true)
	var held: float = node.position()
	node.tick(5.0)
	check(node.position() == held and _sounding(node) == 0, "paused: the clock and voices hold")
	node.set_paused(false)
	node.tick(0.1)
	check(node.position() > held and node.active, "resumed")
	for i in 1000:
		node.tick(0.1)
	check(not node.active and ends[0] == 1 and _sounding(node) == 0, "ends after length_seconds, once")
	node.play(track, 1)
	node.fade_out(1.0)
	node.tick(2.0)
	check(not node.active and ends[0] == 2, "fade out stops it")
	node.queue_free()
	await _ambience(track, tone)


func _ambience(track: Dictionary, tone: AudioStream) -> void:
	FxSettings.volumes["music"] = 1.0
	var amb := Ambience.new()
	amb.tracks_for = func(_planet: String) -> Array: return [["layered", 1.0, "main-track", 1.0]]
	amb.layered_for = func(path: String) -> Dictionary: return track if path == "layered" else {}
	root.add_child(amb)
	amb.set_process(false)
	amb.set_planet("moon")
	check(amb.next_track() and amb._layered.active and not amb._music.playing, "ambience plays a layered track")
	amb.pause_resume_music()
	check(amb._layered.paused and amb.music_paused, "the pause control holds it")
	amb.pause_resume_music()
	check(not amb._layered.paused, "and lets it go on")
	amb._music_wait = -1.0
	amb._layered.finished.emit()
	check(amb._music_wait >= Ambience.MUSIC_GAP.x, "a pause before the next one")
	amb._start_track(["plain", 1.0], tone)
	check(not amb._layered.active and amb._music.playing, "an ordinary track takes over")
	await _leaving(amb, track, tone)
	amb.queue_free()
	await process_frame


## The track stops with its planet, and is held while the music can't be heard.
func _leaving(amb: Node, track: Dictionary, tone: AudioStream) -> void:
	amb.tracks_for = func(planet: String) -> Array: return [["layered" if planet == "moon" else "other", 1.0, "main-track", 1.0]]
	amb.stream_for = func(_path: String) -> AudioStream: return tone
	amb._layered.set_process(false)
	amb._last_track = ""
	amb.next_track()
	FxSettings.enabled["music"] = false
	amb._update_music(0.1)
	check(amb._layered.paused, "the music box unticked: the track is held")
	amb._music_wait = -1.0
	check(not amb.next_track(), "and no track starts")
	FxSettings.enabled["music"] = true
	FxSettings.volumes["master"] = 0.0
	amb._update_music(0.1)
	check(amb._layered.paused, "master at 0: held")
	FxSettings.volumes["master"] = 0.8
	amb._update_music(0.1)
	check(not amb._layered.paused and amb._layered.active, "heard again: it goes on")
	amb.set_planet("moon")
	amb._layered.tick(3.0)
	check(amb._layered.active, "the same planet again: the track goes on")
	amb.set_planet("mars")
	amb._layered.tick(3.0)
	check(not amb._layered.active, "another planet: the layered track ends")
	amb._last_track = ""
	amb.set_planet("moon")
	amb._start_track(["plain-moon", 1.0], tone)
	amb.set_planet("mars")
	amb._pending = false
	amb._music_wait = 100.0
	amb._update_music(3.0)
	check(not amb._music.playing, "another planet: an ordinary track ends too")


func _install() -> void:
	if not SoundBank.available():
		print("no Factorio install: the real tracks are not checked")
		return
	SoundBank.prepare()
	while not SoundBank.ready():
		await process_frame
	var found := {}
	for planet: String in ["", "nauvis", "vulcanus", "gleba", "fulgora", "aquilo"]:
		for t: Array in SoundBank.music_for(planet):
			if not SoundBank.layered_track(str(t[0])).is_empty():
				found[str(t[0])] = SoundBank.layered_track(str(t[0]))
	if not DirAccess.dir_exists_absolute(SoundBank.data_dir().path_join("space-age/sound/ambient")):
		print("no Space Age: the real tracks are not checked")
		return
	var samples := {}
	for file: String in found:
		var t: Dictionary = found[file]
		for layer: Dictionary in t["layers"]:
			check(layer["control"] >= 0 or layer["mode"] != "layer-controlled", "%s: control layer" % file)
			for v: Array in layer["variants"]:
				check(not v.is_empty(), "%s: an empty variant" % file)
				for s: Array in v:
					samples[s[0]] = true
		if not t["intermezzo"].is_empty():
			samples[t["intermezzo"][0]] = true
		for state: Dictionary in t["states"]:
			for n: Dictionary in state["next"]:
				check(n["to"] >= 0 and n.get("previous", 0) >= 0 and n.get("layer", 0) >= 0, "%s: %s names something unknown" % [file, state["name"]])
			check(not state["finished"].has(-1), "%s: unknown layer" % file)
		_whole(file, t)
	var missing := 0
	for path: String in samples:
		missing += 0 if SoundBank.exists(path) else 1
	print("layered tracks parsed: %d, samples named: %d, missing: %d" % [found.size(), samples.size(), missing])
	check(found.size() == 29 and missing == 0, "all 29 tracks and their samples")


## The whole of a real track scheduled (samples taken as 20 s): it sounds, and doesn't end early
## unless a state says stop.
func _whole(file: String, track: Dictionary) -> void:
	for seed_value in 5:
		var rng := RandomNumberGenerator.new()
		rng.seed = seed_value
		var run := Layered.begin(track, rng)
		var events := Layered.advance(run, track["length"], func(_p: String) -> float: return 20.0)
		var stopped: bool = run["done"] and (run["state"] < 0 or track["states"][run["state"]]["type"] == "stop")
		check(events.size() > 3, "%s seed %d: %d events" % [file, seed_value, events.size()])
		check(not run["done"] or stopped, "%s seed %d: stuck in '%s' at %.0f" % [file, seed_value, track["states"][maxi(0, run["state"])]["name"], run["now"]])
