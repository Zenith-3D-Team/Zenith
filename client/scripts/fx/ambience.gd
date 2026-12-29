extends Node
## A planet's own background sound and music, as its prototype has them (sound_bank.gd reads
## `persistent_ambient_sounds` and the ambient-sound prototypes from the player's install):
## the base ambience and the wind, crossfaded by zoom (zoomed out, the wind; close up, the
## ambience; Gleba's day and night ambiences by darkness); now and then one of the planet's distant
## sounds (Vulcanus' rumbles, Fulgora's thunder, Aquilo's cracking ice, Gleba's birds and rain);
## and the music written for the planet (space platforms: the space tracks), only while the music
## can be heard; muted it is held, and leaving the planet fades its track out. Not positional: they play on the Ambient and Music buses.
##
## sfx.gd owns it; fx.gd tells it the planet (set_planet) and how dark it is; sfx.gd the zoom.
##
## H4: Factorio's music controls, "Play the next music track", "Play the previous music track" and
## "Pause/Resume music" (core.cfg's play-next-track, play-previous-track, pause-resume-music; 2.0's
## changelog: "Added controls to skip current music track, go back to previous one and to pause/resume
## music"). Factorio binds no key to them; Settings → Controls lists them unbound, under Miscellaneous.
## Up to 5 tracks before are remembered, as in Factorio. `--music-keys=off`: the keys do nothing.

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const RealTime := preload("res://scripts/util/real_time.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const Controls := preload("res://scripts/player/controls.gd")
const Switches := preload("res://scripts/switches.gd")
const LayeredMusic := preload("res://scripts/fx/layered_music.gd")

static var music_keys := Switches.on("--music-keys")
## --fx-async-audio=off: decode ambience, music, and FX streams synchronously on the main thread.
static var async_audio := Switches.on("--fx-async-audio")
## How many tracks back "Play the previous music track" goes (Factorio's keyboard bindings page: "Up to 5
## previous tracks are remembered").
const MUSIC_HISTORY := 5

const FADE := 2.0  # seconds to fade the ambience in or out when the planet changes
const MUSIC_GAP := Vector2(40.0, 120.0)

## Before each bus's name, and with one no music (sfx.gd bus_prefix: the menu backdrop's).
var bus_prefix := ""
## Factorio's zoom: about 1.8 at the default view, smaller further out (sfx.gd sets it).
var zoom := 1.8
var darkness := 0.0

var _planet := ""
var _space := false
var _amb: Dictionary = {}
var _base: Array = []  # [AudioStreamPlayer, SoundDef, darkness threshold]
var _wind: AudioStreamPlayer = null
var _wind_def: SoundBank.SoundDef = null
var _semi: Array = []  # [SoundDef, mean, variance, zoom fade, seconds to the next, AudioStreamPlayer or null, darkness threshold]
var _fade := 0.0
var _pending := false
var _music := AudioStreamPlayer.new()
var _music_wait := 8.0
var _last_track := ""
var _oneshot := AudioStreamPlayer.new()
## The tracks ([file, volume, ...]) played before the one playing, oldest first (MUSIC_HISTORY at most),
## and the one playing (or last played).
var _played: Array = []
var _last_entry: Array = []
## Paused with "Pause/Resume music": the track holds where it is and no new one starts.
var music_paused := false
## The music is held because it can't be heard (volume 0, or its box or the master's unticked).
var _muted := false
## Seconds left of the fade of a planet's track after leaving that planet, -1: none.
var _music_leaving := -1.0
var _music_leaving_db := 0.0
## The planet's tracks ([file, volume, ..., weight]) and a track's stream (tests put their own).
var tracks_for := func(planet: String) -> Array: return SoundBank.music_for(planet)
var stream_for := func(path: String) -> AudioStream: return SoundBank.stream(path)
var _default_stream_for: Callable
## A layered track's parsed form, {} for an ordinary one (tests put their own).
var layered_for := func(path: String) -> Dictionary: return SoundBank.layered_track(path)
var _layered := LayeredMusic.new()  # Space Age's layered tracks play here instead of on _music
var _pending_loops: Array = []
var _pending_oneshot: Array = []
var _pending_music: Array = []


func _init() -> void:
	_default_stream_for = stream_for


func _using_async_audio() -> bool:
	return async_audio and stream_for == _default_stream_for


func _ready() -> void:
	_music.bus = "Music"
	_music.finished.connect(func(): _music_wait = randf_range(MUSIC_GAP.x, MUSIC_GAP.y))
	add_child(_music)
	_layered.load_stream = _layer_stream
	_layered.finished.connect(func(): _music_wait = randf_range(MUSIC_GAP.x, MUSIC_GAP.y))
	add_child(_layered)
	_oneshot.bus = bus_prefix + "Wind"
	add_child(_oneshot)


func _exit_tree() -> void:
	stop()
	_music.stream = null
	_layered.stop()
	_oneshot.stream = null


## The planet the character is on ("" or `space` on a platform).
func set_planet(planet: String, space := false) -> void:
	if planet == _planet and space == _space and not _pending:
		return
	if planet != _planet or space != _space:
		_leave_music("" if space else planet)
	_planet = planet
	_space = space
	_pending = true  # built once the prototypes are read (and after the old one faded)


## Another planet (or a platform, `here` ""): the track playing fades out unless it is also one of there's.
func _leave_music(here: String) -> void:
	_pending_music.clear()
	if not (_music.playing or _music.stream_paused or _layered.active):
		return
	for t: Array in tracks_for.call(here):
		if str(t[0]) == _last_track:
			_stay_music()
			return
	if music_paused or _muted:
		_music.stop()
		_layered.stop()
		return
	if _layered.active:
		_layered.fade_out(FADE)
	if _music.playing:
		_music_leaving = FADE
		_music_leaving_db = _music.volume_db


## Back before the fade ran out: the track goes on, as loud as it was.
func _stay_music() -> void:
	if _music_leaving >= 0.0:
		_music.volume_db = _music_leaving_db
		_music_leaving = -1.0
	_layered.fade_cancel()


func stop() -> void:
	_pending_loops.clear()
	_pending_oneshot.clear()
	_pending_music.clear()
	for b: Array in _base:
		(b[0] as AudioStreamPlayer).stop()
		(b[0] as AudioStreamPlayer).stream = null
		(b[0] as Node).queue_free()
	_base.clear()
	if _wind != null:
		_wind.stop()
		_wind.stream = null
		_wind.queue_free()
		_wind = null
	for s: Array in _semi:
		if s[5] != null:
			(s[5] as AudioStreamPlayer).stream = null
			(s[5] as Node).queue_free()
	_semi.clear()
	_oneshot.stop()
	_fade = 0.0
	# Built again for the same planet (fx.gd resets on every welcome and surface change).
	_pending = _planet != "" or _space


func _build() -> void:
	stop()
	_pending = false
	_amb = {} if _space else SoundBank.planet_ambience(_planet)
	if _amb.is_empty():
		return
	for b: Array in _amb.get("base", []):
		var def: SoundBank.SoundDef = b[0]
		var p := _loop_player(def, "Ambient", "base", float(b[1]))
		if p != null:
			_base.append([p, def, float(b[1])])
	_wind_def = _amb.get("wind")
	if _wind_def != null:
		_wind = _loop_player(_wind_def, "Wind", "wind", 0.0)
	for s: Array in _amb.get("semi", []):
		var def: SoundBank.SoundDef = s[0]
		var idx := _semi.size()
		_semi.append([def, float(s[1]), float(s[2]), s[3], randf_range(2.0, maxf(3.0, float(s[1]))), null, float(s[4])])
		if float(s[1]) <= 0.0:
			var loop := _loop_player(def, "Wind", "semi", idx)  # no delay: it plays all the time (Gleba's rain)
			if loop != null:
				_semi[idx][5] = loop


func _start_loop_player(stream: AudioStream, bus: String) -> AudioStreamPlayer:
	var p := AudioStreamPlayer.new()
	p.bus = bus_prefix + bus
	p.stream = stream
	p.volume_db = -80.0
	add_child(p)
	p.play(randf() * maxf(0.0, stream.get_length() - 0.1))
	return p


func _loop_player(def: SoundBank.SoundDef, bus := "Wind", kind := "", extra: Variant = 0.0) -> AudioStreamPlayer:
	if def == null or def.files.is_empty():
		return null
	if _using_async_audio():
		var astream := SoundBank.stream_soon(def.files[0], true)
		if astream == null:
			if kind != "":
				_pending_loops.append([def, bus, kind, extra])
			return null
		return _start_loop_player(astream, bus)
	var stream := SoundBank.stream(def.files[0], true)
	if stream == null:
		return null
	return _start_loop_player(stream, bus)


func _poll_pending_audio() -> void:
	if not _pending_loops.is_empty():
		for i in range(_pending_loops.size() - 1, -1, -1):
			var item: Array = _pending_loops[i]
			var def: SoundBank.SoundDef = item[0]
			var stream := SoundBank.stream_soon(def.files[0], true)
			if stream == null:
				continue
			_pending_loops.remove_at(i)
			var p := _start_loop_player(stream, str(item[1]))
			var kind := str(item[2])
			if kind == "base":
				_base.append([p, def, float(item[3])])
			elif kind == "wind":
				_wind = p
			elif kind == "semi":
				var idx := int(item[3])
				if idx >= 0 and idx < _semi.size():
					_semi[idx][5] = p
	if not _pending_oneshot.is_empty():
		if _oneshot.playing:
			_pending_oneshot.clear()
		else:
			var stream := SoundBank.stream_soon(str(_pending_oneshot[0]))
			if stream != null:
				_oneshot.stream = stream
				_oneshot.volume_db = linear_to_db(float(_pending_oneshot[1]))
				_oneshot.pitch_scale = float(_pending_oneshot[2])
				_pending_oneshot.clear()
				_oneshot.play()
	if not _pending_music.is_empty():
		if not _music_on() or _music.playing or _layered.active:
			_pending_music.clear()
		else:
			var t: Array = _pending_music[0]
			var back := bool(_pending_music[1])
			var stream := SoundBank.stream_soon(str(t[0]))
			if stream != null:
				_pending_music.clear()
				_start_track(t, stream, back)


func _process(delta: float) -> void:
	delta = RealTime.delta(delta)  # (goes on under a paused menu)
	if _pending and SoundBank.ready():
		_build()
	_poll_pending_audio()
	_fade = minf(1.0, _fade + delta / FADE)
	# Wind when zoomed out, the ambience close up; Factorio's cosine crossfade over its zoom.
	var cross: Array = _amb.get("crossfade", [])
	var ambience_share := 1.0
	if cross.size() == 4:
		var t := clampf((zoom - float(cross[0])) / maxf(float(cross[2]) - float(cross[0]), 0.01), 0.0, 1.0)
		t = 0.5 - 0.5 * cos(PI * t)
		ambience_share = lerpf(float(cross[1]), float(cross[3]), t) / 100.0
	for b: Array in _base:
		var def: SoundBank.SoundDef = b[1]
		var v := def.max_volumes[0] * ambience_share * _darkness_gain(float(b[2])) * _fade
		(b[0] as AudioStreamPlayer).volume_db = linear_to_db(maxf(v, 0.0001))
	if _wind != null:
		var v := _wind_def.max_volumes[0] * (1.0 - ambience_share) * _fade
		_wind.volume_db = linear_to_db(maxf(v, 0.0001))
	for s: Array in _semi:
		var def: SoundBank.SoundDef = s[0]
		var gain := _zoom_gain(s[3]) * _darkness_gain(float(s[6])) * _fade
		if s[5] != null:
			(s[5] as AudioStreamPlayer).volume_db = linear_to_db(maxf(def.max_volumes[0] * gain, 0.0001))
			continue
		s[4] = float(s[4]) - delta
		if float(s[4]) > 0.0:
			continue
		s[4] = maxf(1.0, float(s[1]) + randf_range(-1.0, 1.0) * float(s[2]))
		if gain <= 0.01 or _oneshot.playing:
			continue
		var i := def.pick()
		if _using_async_audio():
			var astream := SoundBank.stream_soon(def.files[i])
			if astream == null:
				_pending_oneshot = [def.files[i], maxf(def.volume_of(i) * gain, 0.0001), def.speed()]
			else:
				_oneshot.stream = astream
				_oneshot.volume_db = linear_to_db(maxf(def.volume_of(i) * gain, 0.0001))
				_oneshot.pitch_scale = def.speed()
				_oneshot.play()
		else:
			var stream := SoundBank.stream(def.files[i])
			if stream != null:
				_oneshot.stream = stream
				_oneshot.volume_db = linear_to_db(maxf(def.volume_of(i) * gain, 0.0001))
				_oneshot.pitch_scale = def.speed()
				_oneshot.play()
	_update_music(delta)


## advanced_volume_control.darkness_threshold: a night sound (> 0) grows with darkness up to the
## threshold, a day sound (< 0) fades out as it gets dark.
func _darkness_gain(threshold: float) -> float:
	if threshold > 0.0:
		return clampf(darkness / threshold, 0.0, 1.0)
	if threshold < 0.0:
		return clampf(1.0 - darkness / -threshold, 0.0, 1.0)
	return 1.0


## advanced_volume_control.fades.fade_in by zoom: [from zoom, from %, to zoom, to %].
func _zoom_gain(fade) -> float:
	if not (fade is Array) or fade.size() != 4:
		return 1.0
	var t := clampf((zoom - float(fade[0])) / maxf(float(fade[2]) - float(fade[0]), 0.01), 0.0, 1.0)
	t = 0.5 - 0.5 * cos(PI * t)
	return lerpf(float(fade[1]), float(fade[3]), t) / 100.0


## The planet's music, one track at a time with a pause between, when the music volume is above 0.
func _update_music(delta: float) -> void:
	# Music nobody can hear is held where it is, not decoded on.
	if _muted == _audible():
		_muted = not _muted
		_music.stream_paused = music_paused or _muted
		_layered.set_paused(music_paused or _muted)
	if _music_leaving >= 0.0:
		_music_leaving = maxf(0.0, _music_leaving - delta)
		_music.volume_db = _music_leaving_db + linear_to_db(maxf(_music_leaving / FADE, 0.0001))
		if _music_leaving == 0.0:
			_music_leaving = -1.0
			_music.stop()
	if _muted or _music.playing or _layered.active or _pending or not _pending_music.is_empty() or (_planet == "" and not _space) or music_paused:
		return
	_music_wait -= delta
	if _music_wait > 0.0:
		return
	_music_wait = randf_range(MUSIC_GAP.x, MUSIC_GAP.y)
	_play_track(_pick_track())


## A track of the planet's other than the last one, by the tracks' weights; [] when there is none.
func _pick_track() -> Array:
	var tracks: Array = tracks_for.call("" if _space else _planet)
	var total := 0.0
	for t: Array in tracks:
		if t[0] != _last_track:
			total += float(t[3])
	var r := randf() * total
	for t: Array in tracks:
		if t[0] == _last_track:
			continue
		r -= float(t[3])
		if r <= 0.0:
			return t
	return []


## Plays a track ([file, volume, ...]) now; the one before is remembered for "previous" unless `back`.
func _play_track(t: Array, back := false) -> bool:
	if t.is_empty():
		return false
	var layered: Dictionary = layered_for.call(str(t[0]))
	if not layered.is_empty():
		return _start_layered(t, layered, back)
	if _using_async_audio():
		var astream := SoundBank.stream_soon(str(t[0]))
		if astream == null:
			_pending_music = [t, back]
			return true
		return _start_track(t, astream, back)
	var stream: AudioStream = stream_for.call(str(t[0]))
	if stream == null:
		return false
	return _start_track(t, stream, back)


func _layer_stream(path: String) -> AudioStream:
	return SoundBank.stream_soon(path) if async_audio else SoundBank.stream(path)


## The track played before is kept for "previous", unless this is going back to it.
func _remember(t: Array, back: bool) -> void:
	if not back and not _last_entry.is_empty() and _last_track != str(t[0]):
		_played.append(_last_entry)
		while _played.size() > MUSIC_HISTORY:
			_played.pop_front()
	_last_track = str(t[0])
	_last_entry = t


func _start_layered(t: Array, track: Dictionary, back: bool) -> bool:
	_remember(t, back)
	_pending_music.clear()
	_music.stop()
	_music_leaving = -1.0
	music_paused = false
	_layered.play(track)
	if FxSettings.log_sounds:
		print("sfx: music %s" % t[0])
	return true


func _start_track(t: Array, stream: AudioStream, back := false) -> bool:
	_remember(t, back)
	_layered.stop()
	_music_leaving = -1.0
	_music.stream = stream
	_music.volume_db = linear_to_db(maxf(float(t[1]), 0.0001))
	_music.stream_paused = false
	music_paused = false
	_music.play()
	if FxSettings.log_sounds:
		print("sfx: music %s" % t[0])
	return true


func _audible() -> bool:
	for key: String in ["music", "master"]:
		if FxSettings.volumes[key] <= 0.0 or not bool(FxSettings.enabled.get(key, true)):
			return false
	return true


## Whether the music can play at all here: it can be heard and a planet (or a platform) to play for.
func _music_on() -> bool:
	return bus_prefix == "" and _audible() and not (_planet == "" and not _space)


## "Play the next music track": another of the planet's tracks now, the pause between left out.
func next_track() -> bool:
	if not _music_on():
		return false
	return _play_track(_pick_track())


## "Play the previous music track": the one before, up to MUSIC_HISTORY back.
func previous_track() -> bool:
	if not _music_on() or _played.is_empty():
		return false
	return _play_track(_played.pop_back(), true)


## "Pause/Resume music": the track holds where it is (and none starts) until pressed again.
func pause_resume_music() -> void:
	music_paused = not music_paused
	_music.stream_paused = music_paused or _muted
	_layered.set_paused(music_paused or _muted)


func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if not music_keys or bus_prefix != "" or key == null or not key.pressed or key.echo:
		return
	if Controls.pressed(event, "play_next_track"):
		next_track()
	elif Controls.pressed(event, "play_previous_track"):
		previous_track()
	elif Controls.pressed(event, "pause_resume_music"):
		pause_resume_music()
	else:
		return
	get_viewport().set_input_as_handled()
