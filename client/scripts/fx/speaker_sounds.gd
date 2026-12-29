extends Node
## Factorio's programmable speakers: the notes the bridge says they play (`spks`, speakers.lua), from the player's
## install. While a speaker is on its note starts again whenever fewer than it may sound at once do (one, or its
## prototype's maximum with "Allow polyphony"), one more a tick at most; a pulse of one tick is one note, and a note
## that has begun rings out unless the bridge says it is cut short. A new volume is heard on what sounds already.
##
## "Local" is heard from where the speaker stands, fading over its audible distance as everything else (sfx.gd's
## distance_gain); "Surface" and "Universe" equally loud everywhere. These have voices of their own: sfx.gd's one-shots
## drop a file played twice at one spot and thin out crowds, which a song is.
##
## Nothing goes on sounding by itself: a welcome (another save, another server, a full resync) silences all, another
## surface what was heard on the last one only, the bridge says every few seconds which are on (`on`), and while the game
## stands still or is gone no note begins.
##
## /mute-programmable-speaker mute local (Factorio's: universe and surface sounds): `muted`, till Zenith closes.
## `--speakers=off`: the bridge isn't asked, so nothing sounds and no speaker's alert shows, as before.

const Switches := preload("res://scripts/switches.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Wire := preload("res://scripts/util/wire.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")

const MAX_VOICES := 50  # speakers' sounds at once (Factorio's limit, by its wiki)
const TICK_MSEC := 16
const WAIT_MSEC := 300  # a note whose file isn't decoded yet still starts within this
const STILL_MSEC := 500  # the game hasn't moved on for this long (paused, gone): no note starts
const HEARD := 0.0005
const FAINT_MSEC := 100  # a note held on that can't be heard now is tried again after this
const REFUSED_MSEC := 250  # and one that found no voice free
const SILENT_EVERY := 4  # frames from one look at a speaker without a voice to the next (only MAX_VOICES can have one)

static var on := Switches.on("--speakers")
static var muted := false

class Speaker:
	var at := Vector3.ZERO
	var si := 0
	var mode := 0  # 0 local, 1 surface, 2 universe
	var most := 1
	var reach := 1.0
	var volume := 1.0
	var file := ""
	var sounding := false
	var due := 0  # msec from which one more may start
	var waiting := 0  # msec until which a note begun waits for its file, 0 none
	var voices: Array = []  # Voice

class Voice:
	var player: Node  # AudioStreamPlayer3D, or AudioStreamPlayer for surface and universe
	var local := false

var sfx: Node  # sfx.gd
## Notes started since the start (tests): [unit number, file].
var started: Array = []
## Speakers looked at to find the faintest, since the start (tests).
var searched := 0
## Speakers gone through frame by frame, since the start (tests).
var looked := 0

var _speakers := {}  # unit number -> Speaker: all the bridge told of (it says in short that one it told of begins again)
var _active := {}  # of them those that are on or still sound: what a frame goes through
var _voiced := {}  # and those with a voice, MAX_VOICES at most: where the faintest is looked for
var _refused := 0.0  # this frame no voice gave way to a note this loud, so none does to a fainter one
var _refused_frame := -1
var _gathering: Array = []  # a long `on`, its parts so far
var _idle := {true: [], false: []}  # players free again: the 3D ones, the others
var _busy := 0
var _tick := -1
var _tick_msec := 0


func _ready() -> void:
	Bridge.message_received.connect(_on_message)
	Bridge.welcomed.connect(_on_welcome)  # (a welcome is no message_received)


func _on_welcome(_msg: Dictionary) -> void:
	clear()


func _on_message(msg: Dictionary) -> void:
	match str(msg.get("t", "")):
		"spks":
			take(msg)
		"surface":
			leave_surface(int(msg.get("si", 0)))


## The view is on surface `si` now: what was heard on another one only stops.
func leave_surface(si: int) -> void:
	for unit in _speakers.keys():
		var sp: Speaker = _speakers[unit]
		if sp.mode != 2 and sp.si != si:
			_cut(unit, sp)
			_active.erase(unit)
			_speakers.erase(unit)


## Everything stops: another world, or the bridge starts over (it says again what is on).
func clear() -> void:
	for unit in _voiced.keys():
		_cut(unit, _speakers[unit])
	_speakers.clear()
	_active.clear()
	_gathering.clear()


## How many notes sound now.
func sounding() -> int:
	return _busy


func take(msg: Dictionary) -> void:
	if not on:
		return
	var now := Time.get_ticks_msec()
	_tick_msec = now
	for r in Wire.array(msg.get("l")):
		if not (r is Array) or r.size() < 2:
			continue
		var unit := int(r[0])
		var state := int(r[1])
		var sp: Speaker = _speakers.get(unit)
		if sp != null and state & 2:
			_cut(unit, sp)
		if state & 1 == 0:
			if sp != null:
				sp.sounding = false
			continue
		var file := str(r[9]) if r.size() >= 10 else (str(r[3]) if r.size() == 4 else "")
		if r.size() >= 10:
			if sp == null:
				sp = Speaker.new()
				_speakers[unit] = sp
			sp.at = Vector3(int(r[2]) / 256.0, 1.0, int(r[3]) / 256.0)
			sp.si = int(r[4])
			sp.mode = int(r[5])
			sp.most = maxi(1, int(r[6]))
			sp.reach = int(r[7]) / 100.0
			sp.volume = int(r[8]) / 100.0
		elif sp == null or r.size() < 3:
			continue  # only its volume or note changed, and what it is was never heard
		else:
			sp.volume = int(r[2]) / 100.0
		var begins := not sp.sounding or state & 2 != 0 or (file != "" and file != sp.file)
		if file != "":
			sp.file = file
		sp.sounding = true
		_active[unit] = sp
		if begins:
			_begin(unit, sp, now)
	if msg.has("on"):
		_still_on(Wire.array(msg["on"]), int(msg.get("p", 1)), int(msg.get("ps", 1)))


## `on`, whole or part `part` of `parts`: every speaker not in it is off. A part missing (its message was lost, and the
## bridge will say all again): nothing.
func _still_on(units: Array, part: int, parts: int) -> void:
	if part == 1:
		_gathering.clear()
	if _gathering.size() != part - 1:
		_gathering.clear()
		return
	_gathering.append(units)
	if part < parts:
		return
	var still := {}
	for list: Array in _gathering:
		for unit in list:
			still[int(unit)] = true
	_gathering.clear()
	for unit in _active:
		if not still.has(unit):
			(_active[unit] as Speaker).sounding = false


func _process(_delta: float) -> void:
	if _active.is_empty():
		return
	var now := Time.get_ticks_msec()
	if Bridge.server_tick != _tick:
		_tick = Bridge.server_tick
		_tick_msec = now
	var going := now - _tick_msec < STILL_MSEC
	var turn := Engine.get_process_frames() % SILENT_EVERY
	for unit: int in _active.keys():
		var sp: Speaker = _active[unit]
		if sp.voices.is_empty() and sp.waiting == 0 and unit % SILENT_EVERY != turn:
			continue
		looked += 1
		for i in range(sp.voices.size() - 1, -1, -1):
			var v: Voice = sp.voices[i]
			if v.player.call("is_playing"):
				_set_loudness(sp, v)
			else:
				_free_voice(unit, sp, i)
		if sp.waiting > 0:
			_begin(unit, sp, now)
		elif sp.sounding and going and now >= sp.due and sp.voices.size() < sp.most:
			_begin(unit, sp, now)
		elif not sp.sounding and sp.voices.is_empty():
			_active.erase(unit)


## One more of its note, if one more may sound and it would be heard.
func _begin(unit: int, sp: Speaker, now: int) -> void:
	if MomentHold.on:
		return  # (the Esc menu's pause: at once, not only once STILL_MSEC have shown that the game stands)
	sp.due = now + TICK_MSEC
	if sp.voices.size() >= sp.most or sfx == null or bool(sfx.silent):
		sp.waiting = 0
		return
	var loudness := _loudness(sp)
	if loudness < HEARD:
		sp.waiting = 0
		sp.due = now + FAINT_MSEC
		return
	var stream := SoundBank.stream_soon(sp.file)
	if stream == null:
		if sp.waiting == 0:
			sp.waiting = now + WAIT_MSEC
		elif now > sp.waiting:
			sp.waiting = 0
			sp.due = now + WAIT_MSEC  # (a file that isn't there: asked for only now and then)
		return
	sp.waiting = 0
	if _busy >= MAX_VOICES and not _make_room(loudness):  # (only now: no voice gives way to a note that can't begin yet)
		sp.due = now + REFUSED_MSEC
		return
	var v := Voice.new()
	v.local = sp.mode == 0
	var spare: Array = _idle[v.local]
	if spare.is_empty():
		v.player = AudioStreamPlayer3D.new() if v.local else AudioStreamPlayer.new()
		add_child(v.player)
	else:
		v.player = spare.pop_back()
	var p := v.player
	p.set("bus", str(sfx.bus_prefix) + "Effects")
	if v.local:
		var p3 := p as AudioStreamPlayer3D
		# The fade is Factorio's, not Godot's (as sfx.gd's own players).
		p3.attenuation_model = AudioStreamPlayer3D.ATTENUATION_DISABLED
		p3.max_distance = 0.0
		p3.global_position = sp.at
		sfx._dress(p3)
	p.set("stream", stream)
	_set_loudness(sp, v)
	p.call("play")
	sp.voices.append(v)
	_voiced[unit] = sp
	_busy += 1
	started.append([unit, sp.file])
	if started.size() > 256:
		started.pop_front()


## All voices sound: the faintest gives way to a note at least twice as loud. Looked for among those with a voice only,
## and not again in a frame for a note no louder than one just refused: hundreds of speakers may ask.
func _make_room(loudness: float) -> bool:
	var frame := Engine.get_process_frames()
	if _refused_frame == frame and loudness <= _refused:
		return false
	var faintest: Variant = null
	var least := loudness * 0.5
	for unit in _voiced:
		searched += 1
		var heard := _loudness(_voiced[unit])
		if heard < least:
			faintest = unit
			least = heard
	if faintest == null:
		_refused = loudness
		_refused_frame = frame
		return false
	var sp: Speaker = _voiced[faintest]
	(sp.voices[0] as Voice).player.call("stop")
	_free_voice(faintest, sp, 0)
	return true


## How loud its notes are heard now.
func _loudness(sp: Speaker) -> float:
	if sp.mode == 0:
		return sp.volume * float(sfx.distance_gain(sp.at, sp.reach))
	return 0.0 if muted else sp.volume


func _set_loudness(sp: Speaker, v: Voice) -> void:
	var heard := _loudness(sp)
	v.player.set("volume_db", linear_to_db(maxf(heard, 0.0001)))
	if v.local and bool(sfx._spatial_on):
		sfx._shape(v.player, heard)


func _free_voice(unit: Variant, sp: Speaker, i: int) -> void:
	var v: Voice = sp.voices[i]
	sp.voices.remove_at(i)
	if sp.voices.is_empty():
		_voiced.erase(unit)
	v.player.set("stream", null)
	(_idle[v.local] as Array).append(v.player)
	_busy -= 1


func _cut(unit: Variant, sp: Speaker) -> void:
	sp.waiting = 0
	for i in range(sp.voices.size() - 1, -1, -1):
		(sp.voices[i] as Voice).player.call("stop")
		_free_voice(unit, sp, i)
