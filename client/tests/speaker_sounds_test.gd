extends Node
## Programmable speakers (speaker_sounds.gd) from `spks` as the bridge sends it: a pulse of one tick is one note and rings
## out, a constant signal plays it again as it ends, polyphony several at once up to the most, "Stop playing sounds" cuts
## it short, a new volume is heard on what plays, a local one is heard near only, /mute-programmable-speaker leaves the
## local ones, the whole list, a paused game, a file not decoded yet. Played through a real Sfx node with the test's own
## tones (sound_fixtures.gd), never Factorio's.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> res://tests/speaker_sounds_test.tscn

const SpeakerSounds := preload("res://scripts/fx/speaker_sounds.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const Tones := preload("res://tests/sound_fixtures.gd")
const TestEnv := preload("res://tests/test_env.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const Console := preload("res://scripts/ui/factorio/console_commands.gd")

const SHORT := "base/sound/programmable-speaker/alarm-1.ogg"
const LONG := "base/sound/programmable-speaker/piano1-01.ogg"
const LATE := "base/sound/programmable-speaker/piano1-02.ogg"
const SCAN_MSEC := 10000  # the longest the look through the mods' files may take

var fails := 0
var speakers: SpeakerSounds
var _r := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _ready() -> void:
	_run.call_deferred()


func row(unit: int, state: int, x: int, mode: int, most: int, volume: int, file: String) -> Array:
	return [unit, state, x * 256, 0, 1, mode, most, 200, volume, file]


## A message as it comes off the wire, through the client's own way in (bridge.gd _handle), not the signal it may or may
## not reach: a `welcome` never comes as message_received.
func arrive(msg: Dictionary) -> void:
	Bridge.server_tick += 1
	msg["k"] = Bridge.server_tick
	Bridge._handle(msg)


func say(rows: Array, on: Variant = null) -> void:
	var msg := {"t": "spks", "l": rows}
	if on != null:
		msg["on"] = on
	arrive(msg)


func welcome(sid: String) -> void:
	_r += 1
	arrive({"t": "welcome", "r": _r, "v": Bridge.PROTOCOL, "sid": sid, "mod": "test", "si": 1, "x": 0, "y": 0})


## Waits `msec` with the game running (or paused). The most notes heard at once meanwhile.
func wait(msec: int, running := true) -> int:
	var until := Time.get_ticks_msec() + msec
	var most := 0
	while Time.get_ticks_msec() < until:
		if running:
			Bridge.server_tick += 1
		await get_tree().process_frame
		most = maxi(most, speakers.sounding())
	return most


func fresh() -> void:
	speakers.clear()
	speakers.started.clear()


func _run() -> void:
	TestEnv.isolate("speaker-sounds-test")
	var dir := ProjectSettings.globalize_path("user://speaker-sounds")
	DirAccess.make_dir_recursive_absolute(dir)
	for f: Array in [[SHORT, Tones.SHORT], [LONG, Tones.LONG], [LATE, Tones.SHORT]]:
		var file := dir.path_join(str(f[0]).replace("/", "_"))
		var out := FileAccess.open(file, FileAccess.WRITE)
		out.store_buffer(Tones.bytes(f[1]))
		out.close()
		SoundBank.register_file(f[0], file)
	SoundBank.stream(SHORT)
	SoundBank.stream(LONG)
	var sfx := Sfx.new()
	add_child(sfx)
	speakers = SpeakerSounds.new()
	speakers.sfx = sfx
	add_child(speakers)
	check(SpeakerSounds.on, "on by default")
	welcome("a-save")
	check(Bridge.connected, "(the client takes the test's messages)")
	await wait(50)
	# The welcome has the mods' files looked through on a worker, and the sounds decoded before its end are dropped: on a slow
	# PC that came after the first note, which then began late. So it is waited for, and the two are decoded again.
	var asked := Time.get_ticks_msec()
	while not ModFiles.is_ready() and Time.get_ticks_msec() - asked < SCAN_MSEC:
		await wait(10)
	check(ModFiles.is_ready(), "the mods' files weren't looked through within %d s of the welcome: the first notes can be late" % (SCAN_MSEC / 1000))
	SoundBank.stream(SHORT)
	SoundBank.stream(LONG)

	# A pulse of one tick, begun and ended before a frame is drawn: one note, which rings out.
	say([row(1, 1, 0, 0, 1, 100, LONG)])
	say([[1, 0]])
	var most := await wait(100)
	check(speakers.started == [[1, LONG]] and most == 1, "a pulse is one note, ringing out after its end: %s %d" % [speakers.started, most])
	await wait(500)
	check(speakers.sounding() == 0 and speakers.started.size() == 1 and speakers._active.is_empty(), "then nothing more: %s" % [speakers.started])
	# One it was told of before begins again by its volume alone (a song's pulses), or with another note.
	say([[1, 1, 60]])
	say([[1, 0], [1, 1, 60, SHORT], [1, 0]])
	check(speakers.started == [[1, LONG], [1, LONG]], "told of in short, one at a time without polyphony: %s" % [speakers.started])
	await wait(400)
	say([[1, 1, 60, SHORT], [1, 0]])
	await wait(150)  # (a sound not decoded yet starts a moment later: WAIT_MSEC)
	check(speakers.started.back() == [1, SHORT] and is_equal_approx(speakers._speakers[1].volume, 0.6), "and another note: %s" % [speakers.started])
	await wait(150)

	# A constant signal: again and again, one at a time.
	fresh()
	say([row(1, 1, 0, 0, 1, 100, SHORT)])
	most = await wait(600)
	check(most == 1 and speakers.started.size() >= 3, "a constant signal goes on, one note at a time: %d at once, %d played" % [most, speakers.started.size()])
	say([[1, 0]])
	await wait(300)
	var n := speakers.started.size()
	await wait(200)
	check(speakers.started.size() == n and speakers.sounding() == 0, "and stops as its signal goes")

	# The Esc menu pauses the game (moment_hold.gd): no note begins, not even in the first half second.
	fresh()
	say([row(1, 1, 0, 0, 1, 100, SHORT)])
	await wait(50)
	MomentHold.on = true
	n = speakers.started.size()
	await wait(400, false)
	check(n > 0 and speakers.started.size() == n and speakers.sounding() == 0, "paused: the note rings out and none follows: %d, %d" % [n, speakers.started.size()])
	MomentHold.on = false
	await wait(100)
	check(speakers.started.size() > n, "and after it the signal is heard again")

	# Polyphony: several at once, the most it may.
	fresh()
	say([row(1, 1, 0, 2, 3, 100, LONG)])
	most = await wait(400)
	check(most == 3, "with polyphony as many at once as it may: %d of 3" % most)
	# A new volume is heard on what plays; another note begins though the condition held all along.
	say([[1, 1, 25]])
	await wait(20)
	var voices: Array = speakers._speakers[1].voices
	check(not voices.is_empty() and absf(db_to_linear(voices[0].player.volume_db) - 0.25) < 0.01, "a new volume is heard on what plays")
	say([[1, 2]])
	check(speakers.sounding() == 0, "Stop playing sounds: silent at once")
	fresh()
	say([row(1, 1, 0, 2, 10, 100, LONG)])
	say([[1, 1, 100, SHORT]])
	check(speakers.started == [[1, LONG], [1, SHORT]], "a note after a note without a pause: both: %s" % [speakers.started])
	say([[9, 1, 50], [9, 0]])
	check(not speakers._speakers.has(9), "a change of one never heard of: nothing")

	# Local fades over its audible distance (80 tiles) and isn't begun past it; surface and universe are loud everywhere.
	fresh()
	say([row(1, 1, 200, 0, 1, 100, SHORT), row(2, 1, 200, 1, 1, 100, SHORT), row(3, 1, 200, 2, 1, 100, SHORT), row(4, 1, 30, 0, 1, 100, LONG)])
	check(speakers.started.map(func(s: Array) -> int: return s[0]) == [2, 3, 4], "200 tiles off a local one isn't heard: %s" % [speakers.started])
	check(speakers._loudness(speakers._speakers[4]) < 1.0 and is_equal_approx(speakers._loudness(speakers._speakers[2]), 1.0), "a local one is fainter with distance, a surface one not")
	# /mute-programmable-speaker: universe and surface only.
	var console := Console.new()
	check(await console.run("/mute-programmable-speaker mute local") == "Programmable speaker universe and surface sounds muted on local client.", "the command's own words")
	fresh()
	say([row(2, 1, 0, 1, 1, 100, SHORT), row(4, 1, 0, 0, 1, 100, SHORT)])
	check(speakers.started == [[4, SHORT]], "muted: only the local one: %s" % [speakers.started])
	check(await console.run("/mute-programmable-speaker unmute local") == "Programmable speaker universe and surface sounds unmuted on local client."
		and not SpeakerSounds.muted, "and unmuted")
	check((await console.run("/mute-programmable-speaker mute everyone")).contains("Factorio"), "everyone's is the game's to mute")

	# The whole list: one not in it is off. A paused game: nothing begins.
	say([], [4])
	check(not speakers._speakers[2].sounding and speakers._speakers[4].sounding, "those that are on: the others are off, an off that was lost too")
	await wait(700, false)
	n = speakers.started.size()
	await wait(300, false)
	check(speakers.started.size() == n and speakers.sounding() == 0, "a paused game: no note begins")
	await wait(150)
	check(speakers.started.size() > n, "and they go on with it")

	# A long list of those that are on comes in parts: judged with the last, not at all when one is missing.
	fresh()
	say([row(1, 1, 0, 2, 1, 100, LONG), row(2, 1, 0, 2, 1, 100, LONG), row(3, 1, 0, 2, 1, 100, LONG)])
	arrive({"t": "spks", "l": [], "on": [1], "p": 1, "ps": 2})
	check(speakers._speakers[3].sounding, "half a list: nothing yet")
	arrive({"t": "spks", "l": [], "on": [2], "p": 2, "ps": 2})
	check(speakers._speakers[1].sounding and speakers._speakers[2].sounding and not speakers._speakers[3].sounding, "the whole: the third is off")
	arrive({"t": "spks", "l": [], "on": [1], "p": 2, "ps": 2})
	check(speakers._speakers[2].sounding, "a part without the one before it counts for nothing")

	# A file not decoded yet: the note comes as soon as it is.
	fresh()
	say([row(5, 1, 0, 2, 1, 100, LATE)])
	say([[5, 0]])
	await wait(290)
	check(speakers.started == [[5, LATE]], "a first note waits for its file: %s" % [speakers.started])

	# Nothing goes on by itself. Another surface: what was heard on the last one only stops at once, the universe's not.
	fresh()
	say([row(1, 1, 0, 0, 1, 100, LONG), row(2, 1, 0, 1, 1, 100, LONG), row(3, 1, 0, 2, 1, 100, LONG)])
	_r += 1
	arrive({"t": "surface", "r": _r, "si": 2, "surface": "vulcanus", "x": 0, "y": 0})
	check(speakers._speakers.keys() == [3] and speakers.sounding() == 1, "another surface: only the universe's goes on: %s" % [speakers._speakers.keys()])
	# Another save, another server, a full resync: a welcome, by the way the client gets it.
	welcome("another-save")
	check(speakers._speakers.is_empty() and speakers.sounding() == 0, "a welcome: silent at once")
	await wait(300)
	check(speakers.sounding() == 0, "and it stays so")

	# All voices taken: the faintest gives way to a louder note, a fainter one doesn't begin.
	fresh()
	var many: Array = []
	for i in 50:
		many.append(row(100 + i, 1, 0, 2, 1, 5, LONG))
	say(many)
	say([row(1, 1, 0, 2, 1, 100, LONG)])
	check(speakers.sounding() == SpeakerSounds.MAX_VOICES and speakers.started.back() == [1, LONG], "a loud note among 50 faint ones is heard: %d" % speakers.sounding())
	say([row(2, 1, 0, 2, 1, 3, LONG)])
	check(speakers.started.back() == [1, LONG], "a fainter one doesn't begin")
	# Hundreds held on at once (an alarm everywhere): 50 sound, and the others don't search for a voice all the time.
	fresh()
	many.clear()
	for i in 400:
		many.append(row(100 + i, 1, 0, 2, 10, 100, LONG))
	say(many)
	speakers.searched = 0
	speakers.looked = 0
	var frames := Engine.get_process_frames()
	most = await wait(500)
	frames = Engine.get_process_frames() - frames
	check(most == SpeakerSounds.MAX_VOICES and speakers.searched <= (frames + 2) * SpeakerSounds.MAX_VOICES,
		"400 held on: %d sound, %d looked at in %d frames for the faintest" % [most, speakers.searched, frames])
	check(speakers.looked <= (frames + 2) * (SpeakerSounds.MAX_VOICES + 400 / SpeakerSounds.SILENT_EVERY),
		"the silent ones have their turn every fourth frame: %d in %d frames" % [speakers.looked, frames])

	print("SPEAKER SOUNDS FAILS: %d" % fails)
	TestEnv.clean()
	get_tree().quit(1 if fails > 0 else 0)
