extends Node3D
## Plays Factorio's sounds by Factorio's rules (read from its prototypes by sound_bank.gd):
## positional one-shots (steps, shots, explosions, building) and the working loops of machines and
## vehicles near the listener, the windows' clicks, and, through ambience.gd, each planet's
## ambience and music.
##
## What it does as Factorio does:
## - each sound's own volume, a random variation (not the same one twice running) and pitch range;
## - distance: a sound fades out over the audible distance (AUDIBLE_DISTANCE tiles times its
##   `audible_distance_modifier`) along its attenuation curve, heard from the middle of the view,
##   and quieter the further the camera is zoomed out;
## - `aggregation`: at most `max_count` of one sound start at once (counting those still playing when
##   `count_already_playing`), the rest dropped (`remove`) or made quieter;
## - working loops: at most `max_sounds_per_prototype` machines of a kind heard at once (nearest and
##   loudest), faded in and out over the prototype's `fade_in_ticks`/`fade_out_ticks`, the idle
##   sound for idle machines;
## - a limit on sounds at once per category (CATEGORY_LIMITS), where a sound of higher `priority`
##   or a louder one takes the place of the weakest;
## - and, so a big base never clips, a limiter on the master output.
## The audible distance, the default curve and the category limits are the engine's, not in the
## data: the values here are chosen to sound like it.
##
## The UI calls the static helper: `Sfx.play_ui("gui-click")` (core/sound/<name>.ogg), with
## `const Sfx := preload("res://scripts/fx/sfx.gd")`. Without an instance or an install it does
## nothing. Factorio's utility sounds go by their name instead: `Sfx.play_utility("entity_settings_copied")`
## (utility_sounds.gd: the install's table, its volume, aggregation and sound category).
##
## `--sfx-log` prints every sound started and, every 5 s, how many voices are busy, the loudest
## peaks, and sounds started over the same file.
##
## Kinds (API 1.7, addon_sound.gd): the character's steps, swings, shots, the windows' clicks, building,
## rotating, picking up and explosions are played with a kind ("step/grass", "shot/pistol"), which
## add-ons may replace or mute. Each kind keeps a stack: the last add-on to replace it wins, and when it
## stops the one before comes back. `--addon-sounds=off` ignores every replace and mute.

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const RealTime := preload("res://scripts/util/real_time.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const Ambience := preload("res://scripts/fx/ambience.gd")
const Switches := preload("res://scripts/switches.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const UtilitySounds := preload("res://scripts/fx/utility_sounds.gd")
const UiSounds := preload("res://scripts/ui/factorio/ui_sounds.gd")

const ONE_SHOT_VOICES := 24
const UI_VOICES := 4
const MAX_ADDON_LOOPS := 16
## One-shots playing at once per category (bus). Machine and vehicle loops have their own voices
## (Settings: max_voices).
const CATEGORY_LIMITS := {"Effects": 10, "Walking": 3, "Weapons": 6, "Explosions": 6, "Enemies": 6, "Environment": 6}
## The same with `--combat-sound-limit` on (the default): Factorio limits each sound by its own aggregation,
## not a few voices for a whole fight, so combat has room (the roar a crowd made is held back per sound
## by COMBAT_AGGREGATION instead).
const COMBAT_LIMITS := {"Effects": 10, "Walking": 3, "Weapons": 12, "Explosions": 10, "Enemies": 10, "Environment": 6}
## Combat sounds whose prototype has no `aggregation`: at most this many of one file in COMBAT_WINDOW_MSEC,
## each extra one quieter (volume_reduction_rate 1, as Factorio's own gun sounds do), none past
## COMBAT_HARD_MAX.
const COMBAT_BUSES := ["Weapons", "Explosions", "Enemies"]
const COMBAT_FREE := 3
const COMBAT_HARD_MAX := 8
const COMBAT_WINDOW_MSEC := 60
## The voice pool (`--sound-pool`, on by default; `--sound-pool=old` is the 24 voices above with
## CATEGORY_LIMITS/COMBAT_LIMITS). Before it, one-shots had 24 voices for limits that add up to 51 and
## machines and vehicles 12, so whichever sounds started first held the voices: the busy-scene probe
## (tests/sound_pool_test.gd) lost most near gunshots, steps and explosions for want of a voice.
## Now POOL_VOICES one-shot voices, each category guaranteed its POOL_BUDGETS share (they add up to the
## pool) and free to use idle voices beyond it. With every voice busy:
## - the player's own sounds (own steps, own gun; `own` in play_at/play_def) take the voice heard least
##   of everything but other own sounds, so they always play;
## - a category under its share takes the voice heard least of a category over its share;
## - a category at its share takes its own voice heard least, if the new sound outranks it (Factorio's
##   `priority` first, then loudness at the listener, where a playing sound's loudness falls as it plays out).
## A file still decoding (its first ask) plays another decoded variation of the same sound, or waits
## up to PENDING_MSEC for its decode. No per-file thinning silences a sound: combat sounds without an
## aggregation of their own are only made quieter, and the 40 ms repeat check drops only a true double
## (the same file at the same spot).
const POOL_VOICES := 96
const POOL_BUDGETS := {"Walking": 8, "Effects": 20, "Weapons": 28, "Explosions": 14, "Enemies": 14, "Environment": 12}
## Machine and vehicle loops' voices with the pool: Settings' "Machine sounds at once" (max_voices), at least.
const POOL_MIN_LOOPS := 8
## How long a sound waits for its file's decode before it is given up, and how many may wait.
const PENDING_MSEC := 300
const PENDING_MAX := 48
## --fx-async-audio: UI event chimes (such as research_completed) decode off-thread via SoundBank.stream_soon().
static var async_flat := Switches.on("--fx-async-audio")
const PENDING_FLAT_MSEC := 2500
const PENDING_FLAT_MAX := 16
## Same file within REPEAT_MSEC closer than this (tiles) is a double with the pool on.
const REPEAT_SPOT := 1.0
## Categories where a new sound takes the oldest one's voice when they're all busy (I21: a step
## that came out quieter than the two still ringing was dropped, so running went quiet in patches).
const NEWEST_WINS := ["Walking"]
## Working loops of one prototype heard at once when its prototype doesn't say.
const DEFAULT_PER_PROTOTYPE := 4
## Tiles over which a sound with audible_distance_modifier 1 fades to nothing.
const AUDIBLE_DISTANCE := 40.0
## The camera distance (camera_rig.gd) of the default view: zooming out from it moves the
## listener up, away from everything, as zooming out quietens Factorio.
const DEFAULT_CAMERA_DISTANCE := 30.0
const LISTENER_HEIGHT := 3.0
## Same file again within this time is skipped when its definition has no aggregation (twenty
## biters dying in one tick).
const REPEAT_MSEC := 40
## A playing source keeps its voice unless another is this much louder, so voices don't hop
## between machines of about the same loudness.
const KEEP_BONUS := 1.4

## Spatial 3D sound (Settings > Sound "Spatial 3D sound", [sound] spatial_audio, on by default;
## `--spatial-audio=on|off` for one run; FxSettings.spatial). Off: Factorio's sound as above (heard
## from the middle of the screen, turned only with the camera's yaw, Factorio's fade curves). On, with
## Godot's own 3D mixing (no extra library):
## - the listener is the camera's ears: turned with its full orientation (pitch too), at the point
##   it looks at (ear height), pulled back towards the camera as it zooms out; in first person, the
##   camera itself;
## - loudness falls as 1/distance past SPATIAL_REF tiles (physical inverse distance), faded to nothing
##   at SPATIAL_RANGE times Factorio's audible distance so voices still free up;
## - air absorption: high frequencies (above SHELF_HZ) drop with distance, AIR_DB_PER_TILE up to
##   AIR_MAX_DB, by the players' high-shelf filter; sounds behind the listener lose up to REAR_DB more
##   (the head's shadow), so front and back differ on stereo too;
## - stronger panning (SPATIAL_PANNING), and surround speakers pan front/back by Godot's speaker mode;
## - Doppler: working loops of moving sources (trains, cars, tanks, spidertrons) rise in pitch as they
##   come near and fall as they go, from their speed between scans, which also glides their position
##   between scans. One-shots stay put.
const SPATIAL_REF := 5.0
const SPATIAL_RANGE := 1.25
const SPATIAL_PANNING := 1.6
const EAR_HEIGHT := 1.6
## The camera within this many tiles of the point it looks at: first person, it is the listener.
const FIRST_PERSON_NEAR := 4.0
const SHELF_HZ := 3000.0
const AIR_DB_PER_TILE := 0.3
const AIR_MAX_DB := 18.0
const REAR_DB := 5.0
## Tiles a second (1 tile = 1 m).
const SPEED_OF_SOUND := 343.0
const DOPPLER_MIN := 0.75
const DOPPLER_MAX := 1.35
## A source or the listener moving faster than this between two looks has jumped, not moved.
const MAX_SOUND_SPEED := 150.0
## Godot's AudioStreamPlayer3D defaults, put back when spatial sound is turned off.
const GODOT_PANNING := 1.0
const GODOT_FILTER_DB := -24.0
const GODOT_FILTER_HZ := 5000.0

static var instance = null  # the Sfx node, untyped so its own methods can be called

## The kinds an add-on can replace or mute (each also with a detail: "step/grass").
const KINDS := ["step", "rustle", "mine", "mined", "repair", "shot", "ui", "build", "rotate", "pickup", "explosion"]
## Add-ons' replaces and mutes: kind ("step" or "step/grass") -> its stack, the top last:
## {by (add-on id), mute, files (sound paths), volume (-1: the replaced sound's own)}.
static var kind_stack := {}
## Every add-on's api.sound (addon_sound.gd), and those whose `played` signal has a connection
## (refreshed each frame: a signal can't tell when it is connected).
static var listeners: Array = []
static var _hearing: Array = []
## Kinds are looked at at all: the one check a sound with a kind costs while no add-on uses them.
static var _kinds_on := false
## --addon-sounds=off: add-ons' replace() and mute() are ignored.
static var addon_sounds := Switches.on("--addon-sounds")
## --combat-sound-limit=old: the old category limits, no default combat aggregation (and fx.gd's old
## death and idle sounds).
static var combat_limits := not Switches.has("--combat-sound-limit=old")
## --sound-pool=old: the sound system's voices as before the pool (POOL_VOICES above).
static var pool := not Switches.has("--sound-pool=old")
## --sfx-loop-stagger=on|off (default on): starts at most 1 new working-loop voice per set_loops() call
## and starts AudioStreamOggVorbis loops at 0.0 (avoiding synchronous main-thread Ogg seek); off = old multi-start random seek.
static var loop_stagger := Switches.on("--sfx-loop-stagger")
## What became of each one-shot asked for, by bus: {bus: {asked, played, far, repeat, agg, thin, quieter,
## undecoded, waited, novoice, stolen, near, near_<what>}} ("near": heard at half volume or more;
## near_agg, near_novoice... what became of those), and of the working loops under "Loops" (asked:
## sources in hearing each scan, played: holding a voice, novoice: chosen but no voice, cut: over its
## prototype's max_sounds_per_prototype). Read by tests/sound_pool_test.gd and combat_sound_test.gd;
## cleared with reset_counts().
static var counts := {}


class LoopVoice:
	var player: AudioStreamPlayer3D
	var key = null  # whatever the caller identifies the source by; null when free
	var path := ""
	var group := ""
	var gain := 0.0  # the fade, 0 to 1
	var volume := 1.0
	var reach := 1.0
	var curve := ""
	var fade_in := 0.13
	var fade_out := 0.33
	var pitch := 1.0  # the source's "pitch" (a vehicle layer following its activity), 1 for the rest
	var doppler := true  # the source's "doppler" (WorkingSound.use_doppler_shift)
	var wanted := false
	var start_offset := 0.0
	# Spatial sound: where the scan last put its source, when, and its speed since (tiles a second).
	var src := Vector3.ZERO
	var seen_msec := 0
	var vel := Vector3.ZERO


class Shot:
	var idx := 0
	var player: AudioStreamPlayer3D
	var path := ""
	var key := ""  # the sound definition, for aggregation
	var bus := "Effects"
	var priority := 127
	var volume := 1.0  # before distance
	var reach := 1.0
	var curve := ""
	var started := 0
	var length := 1.0
	var own := false  # the player's own (own steps, own gun): never taken by others


class AddonLoop:
	var id := 0
	var owner := ""
	var path := ""
	var given: AudioStream = null
	var bus := "Effects"
	var positional := false
	var pos := Vector3.ZERO
	var volume := 1.0
	var target_volume := 1.0
	var pitch := 1.0
	var reach := 1.0
	var fade_in := 0.35
	var fade_out := 0.35
	var gain := 0.0
	var stopping := false
	var started := false
	var player: Node = null


## Plays nothing, and has no voices till it is first to play (set before _ready, then by set_silent).
var silent := false
## Before each bus's name (set before _ready): the menu backdrop's sounds have buses of their own (backdrop_sound.gd).
## With one this isn't the game's `instance`, which the clicks and everything else asked for by name go to.
var bus_prefix := ""
const STAND_FADE := 0.2  # seconds the loops take to fall silent as the game stands still, and to come back
## The game stands still (fx.gd): every loop fades to silence, as Factorio's do in a paused game, and plays on unheard.
var stands := false
var _stand_gain := 1.0
var listener := AudioListener3D.new()
var ambience := Ambience.new()
var _loops: Array = []  # LoopVoice
var _shots: Array = []  # Shot
var _ui: Array = []  # AudioStreamPlayer
var _ui_next := 0
var _ui_key: Array = []  # per UI voice: the definition it plays ("" none), for aggregation
var _ui_started := PackedInt64Array()  # per UI voice: msec it started
var _ui_length := PackedFloat32Array()  # per UI voice: seconds it lasts
var _utility_unknown := {}  # names asked for that the table hasn't: said once
var _addon_loops: Dictionary = {}  # id -> AddonLoop
var _next_addon_loop := 1
var _zoom_height := 0.0
## Spatial sound as applied to the players now (FxSettings.spatial is what was asked for).
var _spatial_on := false
## SfxNative: hearing math, batch voice stepping, loop scoring, voice pool selection, and playing-shot scan.
var _shot_players: Array = []  # _shots' players, in order (SfxNative.playing)
var _hear_focus := Vector3.ZERO  # spatial: the point looked at, which the scans go round
var _listener_vel := Vector3.ZERO
var _listener_last := Vector3.ZERO
var _listener_moved := false
var _last_played := {}  # path -> msec
var _last_spot := {}  # path -> where it last played (the pool's repeat check)
var _agg_victim: Shot = null  # _aggregate's: the voice a nearer sound of the same kind takes
var _pending: Array = []  # [msec, path, def, pos, volume, speed, bus, own]: waiting for a decode
var _pending_flat: Array = []  # [msec, path, volume, bus]: UI event sounds waiting for a decode
var _log_timer := 0.0
var _counts := {}  # what played since the last log line, by path
## --sfx-log measurements over each 5 s: the most voices at once, the loudest peaks (dB) on the
## Effects bus and the master output, sounds started while the same file was already playing, and
## the most voices playing one file at once.
var _stat_voices := 0
var _stat_peak_fx := -200.0
var _stat_peak_master := -200.0
var _stat_peak_env := -200.0
var _stat_peak_amb := -200.0
var _stat_dups := 0
var _stat_same := 0
var _stat_dropped := 0
var _nat: Object = null
var _shot_playing := PackedByteArray()
var _shot_bus_ids := PackedInt32Array()
var _shot_priorities := PackedInt32Array()
var _shot_owns := PackedByteArray()
var _shot_started := PackedInt64Array()
var _shot_lengths := PackedFloat32Array()
var _shot_volumes := PackedFloat32Array()
var _shot_reaches := PackedFloat32Array()
var _shot_curves := PackedInt32Array()
var _shot_key_hashes := PackedInt64Array()
var _shot_pos := PackedVector3Array()
var _pool_budgets_arr := PackedInt32Array()

const _BUS_IDS := {"Walking": 0, "Effects": 1, "Weapons": 2, "Explosions": 3, "Enemies": 4, "Environment": 5}


func _ensure_native() -> Object:
	if _nat == null and NativeLibrary.ensure() and ClassDB.class_exists(&"SfxNative"):
		_nat = ClassDB.instantiate(&"SfxNative")
	return _nat


static func _bus_id(bus: String) -> int:
	return int(_BUS_IDS.get(bus, 1))


static func _curve_id(curve: String) -> int:
	match curve:
		"":
			return 0
		"none":
			return 1
		"exponential":
			return 2
		"logarithmic":
			return 3
		"cosine":
			return 4
		"S-curve":
			return 5
	return 0


## A click or other window sound: "gui-click", "gui-tab", "inventory-move"... (Factorio's
## core/sound names), or a full path relative to Factorio's data folder. Its kind is "ui/<name>"
## unless given. A click name ("gui-click", "gui-back"...) goes through ui_sounds.gd's style table
## while a UI is hooked (--ui-clicks=on): played once with the clicked control's own at the frame's end.
static func play_ui(sound: String, volume := 1.0, kind := "", bus := "UI") -> void:
	if UiSounds.takes(sound):
		return
	if instance != null and is_instance_valid(instance):
		var path := sound if sound.ends_with(".ogg") else "core/sound/%s.ogg" % sound
		instance.play_flat(path, volume, kind if kind != "" else "ui/" + path.get_file().get_basename(), bus)


## Async variant of play_ui() for non-urgent event chimes (such as research-completed): when
## --fx-async-audio is on and no add-on override intercepts the kind, decodes off-thread via
## SoundBank.stream_soon() instead of stalling the main thread.
static func play_ui_async(sound: String, volume := 1.0, kind := "", bus := "UI") -> void:
	if not async_flat:
		play_ui(sound, volume, kind, bus)
		return
	if UiSounds.takes(sound):
		return
	if instance != null and is_instance_valid(instance):
		var path := sound if sound.ends_with(".ogg") else "core/sound/%s.ogg" % sound
		var resolved_kind := kind if kind != "" else "ui/" + path.get_file().get_basename()
		if instance.has_method("play_flat_async"):
			instance.play_flat_async(path, volume, resolved_kind, bus)
		else:
			instance.play_flat(path, volume, resolved_kind, bus)


## One of Factorio's utility sounds by its name ("entity_settings_pasted" or "entity-settings-pasted";
## utility_sounds.gd): GUI and alert ones not positional on the UI / Alerts bus, the others on their
## category's bus (Effects, Walking, Enemies) at `pos` (Vector3, or Vector2 in tiles), not positional
## without one. The table's volume and aggregation, a random variation; the settings' volumes are the
## buses'. GUI ones have the kind "ui/<file>" as play_ui's, the others `kind`. An unknown name (or one
## whose files aren't there) plays nothing and is said once in the log. True when it started. `gain`
## multiplies the table's volume (a utility constant's modifier, as clear_cursor_volume_modifier).
static func play_utility(name: String, pos: Variant = null, kind := "", gain := 1.0) -> bool:
	if instance == null or not is_instance_valid(instance):
		return false
	if gain != 1.0:
		return instance.utility(name, pos, kind, gain)
	return instance.utility(name, pos, kind)


## An add-on's replace (`files` non-empty) or mute (`files` empty) of `kind`, on top of its stack.
## An add-on's earlier one for the same kind is taken out first.
static func push_kind(kind: String, by: String, files: PackedStringArray, volume := -1.0) -> void:
	var stack: Array = kind_stack.get(kind, [])
	stack = stack.filter(func(e: Dictionary) -> bool: return e["by"] != by)
	stack.append({"by": by, "mute": files.is_empty(), "files": files, "volume": volume})
	kind_stack[kind] = stack
	_update_kinds_on()


## Takes add-on `by`'s replaces and mutes out: of `kind`, or of every kind ("").
static func pop_kinds(by: String, kind := "") -> void:
	for k: String in kind_stack.keys():
		if kind != "" and k != kind:
			continue
		var stack: Array = kind_stack[k].filter(func(e: Dictionary) -> bool: return e["by"] != by)
		if stack.is_empty():
			kind_stack.erase(k)
		else:
			kind_stack[k] = stack
	_update_kinds_on()


## The entry that decides `kind` now: the top of its own stack, else of its base kind's; {} for none.
static func kind_entry(kind: String) -> Dictionary:
	var stack: Array = kind_stack.get(kind, [])
	if stack.is_empty() and "/" in kind:
		stack = kind_stack.get(kind.get_slice("/", 0), [])
	return stack.back() if not stack.is_empty() else {}


## The add-on API's key for one of Zenith's buses ("Walking" -> "walking"), as api.sound's `bus` option
## and volume() take it; "effects" for one not in FxSettings.BUSES.
static func bus_key(bus: String) -> String:
	for key: String in FxSettings.BUSES:
		if FxSettings.BUSES[key][0] == bus:
			return key
	return "effects"


## Which listeners' `played` has a connection now.
static func refresh_hearing() -> void:
	var hearing: Array = []
	for l in listeners:
		if l.played.has_connections():
			hearing.append(l)
	if hearing != _hearing:
		_hearing = hearing
		_update_kinds_on()


static func _update_kinds_on() -> void:
	_kinds_on = not kind_stack.is_empty() or not _hearing.is_empty()


func _ready() -> void:
	add_child(listener)
	ambience.name = "Ambience"
	ambience.bus_prefix = bus_prefix
	add_child(ambience)
	if silent:
		ambience.process_mode = Node.PROCESS_MODE_DISABLED
		set_process(false)
		return
	_make_voices()


## Silent or not from now on.
func set_silent(on: bool) -> void:
	if on == silent:
		return
	silent = on
	set_process(not on)
	ambience.process_mode = Node.PROCESS_MODE_DISABLED if on else Node.PROCESS_MODE_INHERIT
	if on:
		stop_all()
		listener.clear_current()
	elif _shots.is_empty():
		_make_voices()
	else:
		listener.make_current()


func _make_voices() -> void:
	if bus_prefix == "":
		instance = self
	_ensure_native()
	FxSettings.load_settings()
	SoundBank.prepare()
	listener.make_current()
	for i in maxi(FxSettings.max_voices, POOL_MIN_LOOPS) if pool else (FxSettings.max_voices if FxSettings.voices_chosen() else 12):
		var v := LoopVoice.new()
		v.player = _player_3d()
		v.player.bus = bus_prefix + "Environment"  # Factorio: machines and vehicles
		_loops.append(v)
	var shot_count := POOL_VOICES if pool else ONE_SHOT_VOICES
	_shot_playing.resize(shot_count)
	_shot_bus_ids.resize(shot_count)
	_shot_priorities.resize(shot_count)
	_shot_owns.resize(shot_count)
	_shot_started.resize(shot_count)
	_shot_lengths.resize(shot_count)
	_shot_volumes.resize(shot_count)
	_shot_reaches.resize(shot_count)
	_shot_curves.resize(shot_count)
	_shot_key_hashes.resize(shot_count)
	_shot_pos.resize(shot_count)
	_pool_budgets_arr.resize(6)
	for bname in _BUS_IDS:
		var bid := int(_BUS_IDS[bname])
		_pool_budgets_arr[bid] = int(POOL_BUDGETS.get(bname, POOL_BUDGETS["Effects"]))
	for i in shot_count:
		var s := Shot.new()
		s.idx = i
		s.player = _player_3d()
		_shots.append(s)
		_shot_players.append(s.player)
		_shot_bus_ids[i] = 1
		_shot_priorities[i] = 127
		_shot_lengths[i] = 1.0
		_shot_volumes[i] = 1.0
		_shot_reaches[i] = 1.0
	for i in UI_VOICES:
		var p := AudioStreamPlayer.new()
		p.bus = "UI"
		add_child(p)
		_ui.append(p)
		_ui_key.append("")
		_ui_started.append(0)
		_ui_length.append(0.0)
	_sync_spatial()
	if FxSettings.log_sounds:
		print("sfx: Factorio sounds %s, %d loop voices, volumes %s" % [
			"from " + SoundBank.data_dir() if SoundBank.available() else "not found (silent)", _loops.size(), FxSettings.volumes])


func _exit_tree() -> void:
	if instance == self:
		instance = null
	# Playbacks still running at quit would be reported as leaked.
	stop_all()
	for v: LoopVoice in _loops:
		v.player.stream = null
	for s: Shot in _shots:
		s.player.stream = null
	for p: AudioStreamPlayer in _ui:
		p.stream = null


func _player_3d() -> AudioStreamPlayer3D:
	var p := AudioStreamPlayer3D.new()
	p.bus = bus_prefix + "Effects"
	# The distance fade is Factorio's (distance_gain), not Godot's.
	p.attenuation_model = AudioStreamPlayer3D.ATTENUATION_DISABLED
	p.max_distance = 0.0
	p.doppler_tracking = AudioStreamPlayer3D.DOPPLER_TRACKING_DISABLED
	add_child(p)
	return p


## Hears from above the point the camera looks at, turned like the camera, so sounds pan with
## the view. Factorio hears from the middle of the screen. `camera_distance` (camera_rig.gd's) zooms.
func set_listener(focus: Vector2, camera: Camera3D, camera_distance := DEFAULT_CAMERA_DISTANCE) -> void:
	_sync_spatial()
	if _spatial_on and camera != null:
		_zoom_height = maxf(0.0, camera_distance - DEFAULT_CAMERA_DISTANCE) * 0.5
		ambience.zoom = 54.0 / maxf(camera_distance, 1.0)
		_spatial_listener(focus, camera)
		return
	var basis := Basis.IDENTITY
	if camera != null:
		var forward := -camera.global_transform.basis.z
		forward.y = 0.0
		if forward.length() > 0.01:
			basis = Basis.looking_at(forward.normalized(), Vector3.UP)
	listener.global_transform = Transform3D(basis, Vector3(focus.x, LISTENER_HEIGHT, focus.y))
	_zoom_height = maxf(0.0, camera_distance - DEFAULT_CAMERA_DISTANCE) * 0.5
	ambience.zoom = 54.0 / maxf(camera_distance, 1.0)


## Spatial sound's listener: the camera's full turn, at the point looked at pulled back towards the
## camera by the zoom (or the camera itself in first person).
func _spatial_listener(focus: Vector2, camera: Camera3D) -> void:
	var cam := camera.global_transform.orthonormalized()
	var ground := Vector3(focus.x, EAR_HEIGHT, focus.y)
	_hear_focus = Vector3(focus.x, LISTENER_HEIGHT, focus.y)
	var ear := cam.origin if cam.origin.distance_to(ground) <= FIRST_PERSON_NEAR else ground + cam.basis.z * _zoom_height
	listener.global_transform = Transform3D(cam.basis, ear)


## The point the sound scans go round (fx.gd): the listener, or with spatial sound the point looked at.
func listener_position() -> Vector3:
	if _spatial_on:
		return _hear_focus
	return _ear().origin


## Where the listener is and how it is turned. Out of the tree (a test's effects, or while the scene
## closes) a global transform is an error.
func _ear() -> Transform3D:
	return listener.global_transform if listener.is_inside_tree() else listener.transform


## How loud a sound at `pos` is heard, 0 to 1: Factorio's fade over the audible distance, or with
## spatial sound spatial_gain.
func distance_gain(pos: Vector3, reach := 1.0, curve := "") -> float:
	var ear := _ear().origin
	return float(_ensure_native().gain(pos, ear, ear, _spatial_on, _zoom_height, reach, curve))


## Spatial sound's loudness at `pos`, 0 to 1: full within SPATIAL_REF tiles (more for a sound that
## carries further), then 1/distance from the listener's ears, faded to nothing at SPATIAL_RANGE
## times the audible distance. A sound with no fade ("none") stays whole within that range.
func spatial_gain(pos: Vector3, reach := 1.0, curve := "") -> float:
	var ear := _ear().origin
	return float(_ensure_native().gain(pos, ear, ear, true, _zoom_height, reach, curve))


## Spatial sound's high-frequency loss for a player heard at `heard` (its volume_db, linear): air
## absorption by distance, and more from behind. Godot's high shelf takes
## (1 - min(1, heard)) * attenuation_filter_db with attenuation off, so the filter's dB is set to give
## the wanted loss at this loudness.
func _shape(p: AudioStreamPlayer3D, heard: float) -> void:
	p.attenuation_filter_db = float(_ensure_native().filter_db(p.global_position, _ear(), heard))


## Doppler pitch for a source moving at `vel` (tiles a second) heard by the moving listener.
func doppler(pos: Vector3, vel: Vector3) -> float:
	return float(_ensure_native().doppler(pos, vel, _ear().origin, _listener_vel))


## Applies the asked-for spatial setting to every 3D player when it changed.
func _sync_spatial() -> void:
	if FxSettings.spatial != _spatial_on:
		_apply_spatial(FxSettings.spatial)


func _apply_spatial(on: bool) -> void:
	_spatial_on = on
	_listener_moved = false
	_listener_vel = Vector3.ZERO
	for v: LoopVoice in _loops:
		_dress(v.player)
		v.vel = Vector3.ZERO
		v.seen_msec = 0
		if not on:
			v.player.pitch_scale = 1.0
	for s: Shot in _shots:
		_dress(s.player)
	for l: AddonLoop in _addon_loops.values():
		if l.player is AudioStreamPlayer3D:
			_dress(l.player)


## A 3D player's panning and filter for spatial sound, or Godot's defaults without it.
func _dress(p: AudioStreamPlayer3D) -> void:
	p.panning_strength = SPATIAL_PANNING if _spatial_on else GODOT_PANNING
	p.attenuation_filter_cutoff_hz = SHELF_HZ if _spatial_on else GODOT_FILTER_HZ
	p.attenuation_filter_db = GODOT_FILTER_DB


## A positional one-shot of a file. The file's definition in Factorio's prototypes, when found,
## decides its volume, variations' pitch, reach, aggregation and priority; `volume`,
## `pitch_spread` and `reach` are used for files it doesn't define. `bus` is the sound settings
## category (fx_settings.gd BUSES). `kind` ("step/grass") lets add-ons replace or mute it. Quietly
## does nothing for "" or a missing file. `own`: the player's own sound (own steps, own gun), which
## the voice pool always plays.
func play_at(path: String, pos: Vector3, volume := 1.0, pitch_spread := 0.0, reach := 1.0, bus := "Effects", kind := "", own := false) -> void:
	if path == "" or volume <= 0.0 or silent:
		return
	var def := SoundBank.sound_for_file(path)
	if def != null:
		var i := def.files.find(path)
		volume = def.volume_of(i) if i >= 0 else volume
	else:
		def = _plain(path, volume, pitch_spread, reach)
	if kind != "" and _kinds_on:
		_play_kind(kind, path, def, pos, volume, bus, own)
	else:
		_play(path, def, pos, volume, def.speed(), bus, null, own)


func _plain(path: String, volume: float, pitch_spread: float, reach: float) -> SoundBank.SoundDef:
	var plain := SoundBank.SoundDef.single(path, volume)
	plain.reach = reach
	plain.min_speed = 1.0 - pitch_spread
	plain.max_speed = 1.0 + pitch_spread
	return plain


## A sound of `kind`: Zenith's own (`path`), or the add-on's that replaced it, or nothing when muted;
## then the add-ons listening hear of it. `pos` null: not positional (the windows').
func _play_kind(kind: String, path: String, def: SoundBank.SoundDef, pos: Variant, volume: float, bus: String, own := false) -> void:
	var e := kind_entry(kind)
	var by := ""
	if not e.is_empty():
		by = str(e["by"])
		if e["mute"]:
			if FxSettings.log_sounds:
				print("sfx: %s muted by %s" % [kind, by])
			return
		var file := _ready_file(e["files"], pos == null)
		if file == "":
			return  # still decoding: it plays next time, as Zenith's own first sounds
		if FxSettings.log_sounds:
			print("sfx: %s replaced by %s" % [kind, by])
		if float(e["volume"]) >= 0.0:
			volume = float(e["volume"])
		var mine := SoundBank.SoundDef.single(file, volume)
		if def != null:
			mine.reach = def.reach
			mine.attenuation = def.attenuation
			mine.priority = def.priority
			mine.min_speed = def.min_speed
			mine.max_speed = def.max_speed
		path = file
		def = mine
	var ok := _flat(path, volume, bus) if pos == null else _play(path, def, pos, volume, def.speed(), bus, null, own)
	if ok and not _hearing.is_empty():
		var info := {"at": pos, "path": path, "by": by, "bus": bus_key(bus)}
		for l in _hearing:
			l.played.emit(kind, info)


## One of `files` that can be played now: decoded (`now`: decoded on the spot, for the windows'), the
## others started; "" while none is.
func _ready_file(files: PackedStringArray, now: bool) -> String:
	if now:
		return files[randi() % files.size()] if files.size() > 0 else ""
	var ready := PackedStringArray()
	for f in files:
		if SoundBank.stream_soon(f) != null:
			ready.append(f)
	return ready[randi() % ready.size()] if ready.size() > 0 else ""


## An add-on's own one-shot (api.sound.play): a file's path, or a stream it made. `pos` null: not
## positional. False when it didn't play: not decoded yet, out of hearing, or no voice free. A bus the
## player muted still plays it, silently, as Zenith's own.
func play_addon(sound: Variant, pos: Variant, volume: float, pitch_spread: float, reach: float, bus: String) -> bool:
	var path := str(sound) if sound is String else "(stream)"
	var given: AudioStream = sound if sound is AudioStream else null
	if volume <= 0.0 or (given == null and path == ""):
		return false
	if pos == null:
		return _flat(path, volume, bus, given)
	var def := SoundBank.sound_for_file(path) if given == null else null
	if def == null:
		def = _plain(path, volume, pitch_spread, reach)
	return _play(path, def, pos, volume, def.speed(), bus, given)


## An add-on's looping sound (api.sound.loop, API 1.8): starts decoding if needed and fades in once
## ready. Returns its positive handle, or 0 when full/invalid.
func start_addon_loop(owner: String, sound: Variant, pos: Variant, volume: float, pitch: float, reach: float, bus: String, fade_in: float) -> int:
	if _addon_loops.size() >= MAX_ADDON_LOOPS or owner == "":
		return 0
	var given: AudioStream = sound if sound is AudioStream else null
	var path := str(sound) if sound is String else "(stream)"
	if given == null and path == "":
		return 0
	if given is AudioStreamOggVorbis:
		(given as AudioStreamOggVorbis).loop = true
	var l := AddonLoop.new()
	l.id = _next_addon_loop
	_next_addon_loop += 1
	l.owner = owner
	l.path = path
	l.given = given
	l.bus = bus
	l.volume = clampf(volume, 0.0, 1.0)
	l.target_volume = l.volume
	l.pitch = clampf(pitch, 0.25, 4.0)
	l.reach = maxf(reach, 0.05)
	l.fade_in = maxf(fade_in, 0.02)
	if pos is Vector3:
		var p3 := _player_3d()
		p3.bus = bus_prefix + bus
		p3.pitch_scale = l.pitch
		p3.volume_db = -80.0
		p3.global_position = pos
		_dress(p3)
		l.positional = true
		l.pos = pos
		l.player = p3
	else:
		var p2 := AudioStreamPlayer.new()
		p2.bus = bus_prefix + bus
		p2.pitch_scale = l.pitch
		p2.volume_db = -80.0
		add_child(p2)
		l.player = p2
	var stream := given if given != null else SoundBank.stream_soon(path, true)
	if stream != null:
		l.player.set("stream", stream)
		if given != null:
			l.player.call("play")
		else:
			l.player.call("play", randf() * maxf(0.0, stream.get_length() - 0.1))
		l.started = true
	_addon_loops[l.id] = l
	return l.id


func update_addon_loop(owner: String, id: int, options: Dictionary) -> bool:
	if not _addon_loops.has(id):
		return false
	var l: AddonLoop = _addon_loops[id]
	if l.owner != owner or l.stopping:
		return false
	if options.has("volume"):
		l.target_volume = clampf(float(options["volume"]), 0.0, 1.0)
	if options.has("pitch"):
		l.pitch = clampf(float(options["pitch"]), 0.25, 4.0)
	if options.has("reach"):
		l.reach = maxf(float(options["reach"]), 0.05)
	if l.positional and options.get("at") is Vector3:
		l.pos = options["at"]
		if l.player is AudioStreamPlayer3D:
			(l.player as AudioStreamPlayer3D).global_position = l.pos
	return true


func stop_addon_loop(owner: String, id: int, fade_out := 0.35) -> bool:
	if not _addon_loops.has(id):
		return false
	var l: AddonLoop = _addon_loops[id]
	if l.owner != owner:
		return false
	if fade_out <= 0.01:
		_free_addon_loop(l)
		_addon_loops.erase(id)
	else:
		l.stopping = true
		l.fade_out = maxf(fade_out, 0.02)
	return true


func stop_addon_loops(owner: String) -> void:
	for id in _addon_loops.keys():
		var l: AddonLoop = _addon_loops[id]
		if l.owner == owner:
			_free_addon_loop(l)
			_addon_loops.erase(id)


func addon_loop_count(owner := "") -> int:
	var n := 0
	for id in _addon_loops:
		var l: AddonLoop = _addon_loops[id]
		if not l.stopping and (owner == "" or l.owner == owner):
			n += 1
	return n


func _free_addon_loop(l: AddonLoop) -> void:
	if l.player != null and is_instance_valid(l.player):
		l.player.call("stop")
		l.player.set("stream", null)
		l.player.queue_free()
	l.player = null


## A positional one-shot of a whole definition: a random variation of it. `kind` and `own` as play_at's.
func play_def(def: SoundBank.SoundDef, pos: Vector3, bus := "Effects", scale := 1.0, kind := "", own := false) -> void:
	if def == null or def.files.is_empty() or silent:
		return
	var i := def.pick()
	if kind != "" and _kinds_on:
		_play_kind(kind, def.files[i], def, pos, def.volume_of(i) * scale, bus, own)
	else:
		_play(def.files[i], def, pos, def.volume_of(i) * scale, def.speed(), bus, null, own)


## True when it started. `given`: a stream to play instead of the file's (an add-on's own). `own` as
## play_at's. `waited`: a retry of a sound that waited for its decode (_pending).
func _play(path: String, def: SoundBank.SoundDef, pos: Vector3, volume: float, speed: float, bus: String, given: AudioStream = null, own := false, waited := false) -> bool:
	var gain := distance_gain(pos, def.reach, def.attenuation)
	var near := gain >= 0.5
	if not waited:
		_count(bus, "asked", near)
	if gain <= 0.0 or volume <= 0.0:
		_count(bus, "far", near)
		return false
	var now := Time.get_ticks_msec()
	if not waited and given == null and def.max_count <= 0 and not (combat_limits and bus in COMBAT_BUSES) and _repeat(path, pos, now):
		_stat_dropped += 1
		_count(bus, "repeat", near)
		return false
	_agg_victim = null
	var factor := _aggregate(def, now, volume * gain if pool and not own else -1.0)
	if factor <= 0.0:
		_count(bus, "agg", near)
	elif combat_limits and def.max_count <= 0 and given == null and bus in COMBAT_BUSES:
		factor = _combat_aggregate(path, now, def.key)
		if factor <= 0.0:
			_count(bus, "thin", near)
	if factor <= 0.0:
		_stat_dropped += 1
		return false
	if factor < 1.0:
		_count(bus, "quieter", false)
	volume *= factor
	var stream := given if given != null else SoundBank.stream_soon(path)
	if stream == null and given == null and pool and def.files.size() > 1:
		# The file asked for is still decoding (its first play): another variation of the same sound
		# that is ready plays instead, so a fight's first explosions and a walk's first steps aren't silent.
		var i0 := randi() % def.files.size()
		for k in def.files.size():
			var other: String = def.files[(i0 + k) % def.files.size()]
			stream = SoundBank.stream_soon(other)
			if stream != null:
				path = other
				break
	if stream == null:
		if pool and not waited and _pending.size() < PENDING_MAX:
			# None decoded yet: it waits for the decode the ask started (_process), as Factorio has it ready.
			_pending.append([now, path, def, pos, volume / factor, speed, bus, own])
			_count(bus, "waiting", near)
		else:
			_count(bus, "undecoded", near)
		return false
	var s: Shot = _agg_victim
	_agg_victim = null
	if s == null or s.own:
		s = _pool_voice(bus, def.priority, volume * gain, own, now) if pool else _shot_voice(bus, def.priority, volume * gain)
	if s == null:
		_stat_dropped += 1
		_count(bus, "novoice", near)
		return false
	if s.player.playing:
		_count(s.bus, "stolen", false)
	_count(bus, "played", false)
	if waited:
		_count(bus, "waited", false)
	_last_played[path] = now
	if pool:
		_last_spot[path] = pos
	if FxSettings.log_sounds and _playing_paths().has(path):
		_stat_dups += 1
	s.player.stop()
	s.player.stream = stream
	s.path = path
	s.key = def.key
	s.bus = bus
	s.priority = def.priority
	s.own = own
	s.volume = volume
	s.reach = def.reach
	s.curve = def.attenuation
	s.started = now
	s.length = maxf(stream.get_length(), 0.05) / maxf(speed, 0.05)
	s.player.global_position = pos
	s.player.volume_db = linear_to_db(maxf(volume * gain, 0.0001))
	if _spatial_on:
		_shape(s.player, volume * gain)
	s.player.pitch_scale = speed
	s.player.bus = bus_prefix + bus
	s.player.play()
	var si := s.idx
	if si >= 0 and si < _shot_playing.size():
		_shot_playing[si] = 1
		_shot_bus_ids[si] = _bus_id(bus)
		_shot_priorities[si] = def.priority
		_shot_owns[si] = 1 if own else 0
		_shot_started[si] = now
		_shot_lengths[si] = s.length
		_shot_volumes[si] = volume
		_shot_reaches[si] = def.reach
		_shot_curves[si] = _curve_id(def.attenuation)
		_shot_key_hashes[si] = hash(def.key)
		_shot_pos[si] = pos
	_played += 1
	_note(path, pos)
	return true


## The same file again within REPEAT_MSEC (twenty biters dying in one tick): a double to skip. With the
## pool only at the same spot, so two machines or two walkers using one file both play.
func _repeat(path: String, pos: Vector3, now: int) -> bool:
	if now - int(_last_played.get(path, -100000)) >= REPEAT_MSEC:
		return false
	if not pool:
		return true
	var at = _last_spot.get(path)
	return at is Vector3 and (at as Vector3).distance_to(pos) < REPEAT_SPOT


## Sounds that waited for their file's decode: played once it is ready, given up after PENDING_MSEC.
func _retry_pending() -> void:
	if _pending.is_empty() and _pending_flat.is_empty():
		return
	var now := Time.get_ticks_msec()
	if not _pending.is_empty():
		var keep: Array = []
		for p: Array in _pending:
			var path: String = p[1]
			if SoundBank.stream_soon(path) != null:
				_play(path, p[2], p[3], float(p[4]), float(p[5]), str(p[6]), null, bool(p[7]), true)
			elif now - int(p[0]) < PENDING_MSEC:
				keep.append(p)
			else:
				_count(str(p[6]), "undecoded", distance_gain(p[3], p[2].reach, p[2].attenuation) >= 0.5)
		_pending = keep
	if not _pending_flat.is_empty():
		var keep_flat: Array = []
		for entry: Array in _pending_flat:
			var fpath := str(entry[1])
			var fstream := SoundBank.stream_soon(fpath)
			if fstream != null:
				_flat(fpath, float(entry[2]), str(entry[3]), fstream)
			elif now - int(entry[0]) < PENDING_FLAT_MSEC:
				keep_flat.append(entry)
		_pending_flat = keep_flat


static func _count(bus: String, what: String, near: bool, n := 1) -> void:
	var c: Dictionary = counts.get(bus, {})
	if c.is_empty():
		counts[bus] = c
	c[what] = int(c.get(what, 0)) + n
	if near:
		var k := "near" if what == "asked" else "near_" + what
		c[k] = int(c.get(k, 0)) + n


static func reset_counts() -> void:
	counts.clear()


func _sync_shot_playing() -> void:
	_shot_playing.fill(0)
	var nat := _ensure_native()
	if nat != null:
		for i: int in nat.playing(_shot_players):
			_shot_playing[i] = 1
	else:
		for i in _shots.size():
			_shot_playing[i] = 1 if (_shots[i] as Shot).player.playing else 0


## Factorio's aggregation: the volume factor for one more of `def` now (0: don't play it).
## With the pool, `loudness` (>= 0: the new sound as heard) lets a nearer one take the place of the
## quietest counted one when `remove` would drop it (_agg_victim), so near beats far: ten turrets'
## shots kept the far ones' and dropped the near ones' only by which fired first.
func _aggregate(def: SoundBank.SoundDef, now: int, loudness := -1.0) -> float:
	if def.max_count <= 0:
		return 1.0
	var nat := _ensure_native()
	if nat != null:
		_sync_shot_playing()
		var res: PackedFloat32Array = nat.call("check_aggregate", hash(def.key), def.max_count,
			def.count_already_playing, def.progress_threshold, def.remove, def.volume_reduction_rate,
			loudness, now, _shot_playing, _shot_key_hashes, _shot_owns, _shot_started, _shot_lengths,
			_shot_volumes, _shot_reaches, _shot_curves, _shot_pos, _ear(), listener_position(),
			_zoom_height, _spatial_on)
		if res.size() >= 2:
			var vidx := int(res[1])
			if vidx >= 0 and vidx < _shots.size():
				_agg_victim = _shots[vidx]
			return float(res[0])
	var n := 0
	var quietest: Shot = null
	var quietest_now := 0.0
	for s: Shot in _shots:
		if s.key != def.key or not s.player.playing:
			continue
		if now - s.started <= 17 or (def.count_already_playing and (now - s.started) / 1000.0 / s.length < def.progress_threshold):
			n += 1  # started this tick, or still in its counted start
			if loudness >= 0.0 and not s.own:
				var heard := _heard_now(s, now)
				if quietest == null or heard < quietest_now:
					quietest = s
					quietest_now = heard
	if n < def.max_count:
		return 1.0
	if def.remove:
		if quietest != null and loudness > quietest_now * 1.25:
			_agg_victim = quietest
			return 1.0
		return 0.0
	return pow(n - def.max_count + 2.0, -def.volume_reduction_rate)


## Combat sounds without an aggregation of their own: how loud one more of `path` is now (0: skip it).
## With the pool (the default) counted over the whole sound (its definition, every variation) and
## never 0: the extra ones are only quieter, and the voice pool decides what is heard.
func _combat_aggregate(path: String, now: int, key := "") -> float:
	var n := 0
	for s: Shot in _shots:
		if (s.key == key if pool and key != "" else s.path == path) and s.player.playing and now - s.started <= COMBAT_WINDOW_MSEC:
			n += 1
	if n < COMBAT_FREE:
		return 1.0
	if n >= COMBAT_HARD_MAX and not pool:
		return 0.0
	return 1.0 / float(n - COMBAT_FREE + 2)


## A voice from the pool (POOL_VOICES) for a sound of `bus`, `priority` and `loudness` (as heard now),
## by the rules at POOL_BUDGETS; null when it doesn't get one.
func _pool_voice(bus: String, priority: int, loudness: float, own: bool, now: int) -> Shot:
	var nat := _ensure_native()
	if nat != null:
		_sync_shot_playing()
		var vidx := int(nat.call("select_pool_voice", _bus_id(bus), priority, loudness, own, now,
			_shot_playing, _shot_bus_ids, _shot_priorities, _shot_owns, _shot_started, _shot_lengths,
			_shot_volumes, _shot_reaches, _shot_curves, _shot_pos, _pool_budgets_arr, 0,
			_ear(), listener_position(), _zoom_height, _spatial_on))
		return _shots[vidx] if vidx >= 0 and vidx < _shots.size() else null
	var budget: int = POOL_BUDGETS.get(bus, POOL_BUDGETS["Effects"])
	var used := {}
	var free: Shot = null
	for s: Shot in _shots:
		if s.player.playing:
			used[s.bus] = int(used.get(s.bus, 0)) + 1
		elif free == null:
			free = s
	if free != null:
		return free
	var in_bus := int(used.get(bus, 0))
	var weakest: Shot = null  # of all, but own sounds
	var weakest_now := 0.0
	var weakest_over: Shot = null  # of the categories over their share
	var weakest_over_now := 0.0
	var weakest_bus: Shot = null  # of this category
	var weakest_bus_now := 0.0
	for s: Shot in _shots:
		if s.own:
			continue
		var heard := _heard_now(s, now)
		if weakest == null or _gives_way(s, heard, weakest, weakest_now):
			weakest = s
			weakest_now = heard
		if s.bus == bus:
			if weakest_bus == null or _gives_way(s, heard, weakest_bus, weakest_bus_now):
				weakest_bus = s
				weakest_bus_now = heard
		elif int(used.get(s.bus, 0)) > int(POOL_BUDGETS.get(s.bus, POOL_BUDGETS["Effects"])):
			if weakest_over == null or _gives_way(s, heard, weakest_over, weakest_over_now):
				weakest_over = s
				weakest_over_now = heard
	if own:
		return weakest
	if in_bus < budget and weakest_over != null:
		return weakest_over
	if bus in NEWEST_WINS and weakest_bus != null and in_bus >= budget:
		return weakest_bus
	if weakest_bus == null:
		return null
	if priority < weakest_bus.priority or (priority == weakest_bus.priority and loudness > weakest_bus_now):
		return weakest_bus
	return null


## True when `a` (heard `a_now`) should give way before `b`: lower priority (higher number), else quieter.
static func _gives_way(a: Shot, a_now: float, b: Shot, b_now: float) -> bool:
	if a.priority != b.priority:
		return a.priority > b.priority
	return a_now < b_now


## How loud a playing one-shot is heard now: its loudness faded by how much of it has played (a shot's
## tail is quieter than its start; a stand-in for the file's own envelope).
func _heard_now(s: Shot, now: int) -> float:
	var progress := clampf((now - s.started) / 1000.0 / maxf(s.length, 0.05), 0.0, 1.0)
	return _heard(s) * (1.0 - progress)


## A voice for a one-shot in `bus`: a free one while the category has room, else the weakest
## of the category (or of all) if the new sound outranks it, else null.
func _shot_voice(bus: String, priority: int, loudness: float) -> Shot:
	var limit: int = (COMBAT_LIMITS if combat_limits else CATEGORY_LIMITS).get(bus, ONE_SHOT_VOICES)
	var nat := _ensure_native()
	if nat != null:
		_sync_shot_playing()
		var vidx := int(nat.call("select_shot_voice", _bus_id(bus), priority, loudness,
			_shot_playing, _shot_bus_ids, _shot_priorities, _shot_started,
			_shot_volumes, _shot_reaches, _shot_curves, _shot_pos, limit, bus in NEWEST_WINS,
			_ear(), listener_position(), _zoom_height, _spatial_on))
		return _shots[vidx] if vidx >= 0 and vidx < _shots.size() else null
	var in_bus := 0
	var oldest_bus: Shot = null
	var weakest_bus: Shot = null
	var weakest: Shot = null
	var free: Shot = null
	for s: Shot in _shots:
		if not s.player.playing:
			if free == null:
				free = s
			continue
		if s.bus == bus:
			in_bus += 1
			if oldest_bus == null or s.started < oldest_bus.started:
				oldest_bus = s
			if weakest_bus == null or _outranks(weakest_bus, s):
				weakest_bus = s
		if weakest == null or _outranks(weakest, s):
			weakest = s
	var victim: Shot = null
	if in_bus >= limit:
		if bus in NEWEST_WINS:
			return oldest_bus
		victim = weakest_bus
	elif free != null:
		return free
	else:
		victim = weakest
	if victim == null:
		return null
	if priority < victim.priority or (priority == victim.priority and loudness > _heard(victim)):
		return victim
	return null


## True when `b` should give way before `a`: lower priority (higher number), else quieter.
func _outranks(a: Shot, b: Shot) -> bool:
	if a.priority != b.priority:
		return a.priority < b.priority
	return _heard(a) > _heard(b)


func _heard(s: Shot) -> float:
	return s.volume * distance_gain(s.player.global_position, s.reach, s.curve)


## play_utility's, on this instance.
func utility(name: String, pos: Variant = null, kind := "", gain := 1.0) -> bool:
	var def := UtilitySounds.def(name)
	if def == null:
		var k := UtilitySounds.key(name)
		if not _utility_unknown.has(k):
			_utility_unknown[k] = true
			print("sfx: no utility sound \"%s\" (not in the install's %s, or its files missing): not played" % [k, UtilitySounds.FILE])
		return false
	var bus := UtilitySounds.bus(name)
	var flat := UtilitySounds.flat(name)
	if not flat and (pos is Vector3 or pos is Vector2):
		var at: Vector3 = pos if pos is Vector3 else Vector3((pos as Vector2).x, 0.5, (pos as Vector2).y)
		var before := _played
		play_def(def, at, bus, gain, kind)
		return _played != before
	var now := Time.get_ticks_msec()
	var factor := _aggregate_flat(def, now)
	if factor <= 0.0:
		_count(bus, "agg", true)
		return false
	var i := def.pick()
	var path := def.files[i]
	var volume := def.volume_of(i) * factor * gain
	if kind == "" and UtilitySounds.category(name) == "gui-effect":
		kind = "ui/" + path.get_file().get_basename()
	_utility_key = def.key
	var ok := false
	if kind != "" and _kinds_on:
		_play_kind(kind, path, null, null, volume, bus)  # muted or replaced by an add-on
		ok = _utility_key == ""  # _flat started a voice (and took the key)
	else:
		ok = _flat(path, volume, bus)
	_utility_key = ""
	return ok


var _utility_key := ""  # the definition _flat's next voice plays (utility()), for aggregation
var _played := 0  # positional one-shots started, so utility() can tell whether play_def's started


## Factorio's aggregation for sounds not positional (the UI voices): the volume factor for one more of
## `def` now, 0 when it is dropped.
func _aggregate_flat(def: SoundBank.SoundDef, now: int) -> float:
	if def.max_count <= 0:
		return 1.0
	var n := 0
	for j in _ui.size():
		var p: AudioStreamPlayer = _ui[j]
		if _ui_key[j] != def.key or not p.playing:
			continue
		var age := now - _ui_started[j]
		if age <= 17 or (def.count_already_playing and age / 1000.0 / maxf(_ui_length[j], 0.05) < def.progress_threshold):
			n += 1
	if n < def.max_count:
		return 1.0
	if def.remove:
		return 0.0
	return pow(n - def.max_count + 2.0, -def.volume_reduction_rate)


## Not positional: the windows' sounds. `kind` ("ui/gui-click") lets add-ons replace or mute it.
func play_flat(path: String, volume := 1.0, kind := "", bus := "UI") -> void:
	if kind != "" and _kinds_on:
		_play_kind(kind, path, null, null, volume, bus)
	else:
		_flat(path, volume, bus)


func play_flat_async(path: String, volume := 1.0, kind := "", bus := "UI") -> void:
	if not async_flat or (kind != "" and _kinds_on and not kind_entry(kind).is_empty()):
		play_flat(path, volume, kind, bus)
		return
	var s := SoundBank.stream_soon(path)
	if s != null:
		_flat(path, volume, bus, s)
	elif _pending_flat.size() < PENDING_FLAT_MAX:
		_pending_flat.append([Time.get_ticks_msec(), path, volume, bus])


func _flat(path: String, volume: float, bus := "UI", given: AudioStream = null) -> bool:
	var stream := given if given != null else SoundBank.stream(path)
	if stream == null:
		return false
	var at := _ui_next
	var p: AudioStreamPlayer = _ui[at]
	_ui_next = (_ui_next + 1) % _ui.size()
	p.stream = stream
	p.bus = bus
	p.volume_db = linear_to_db(volume)
	p.play()
	_ui_key[at] = _utility_key
	_ui_started[at] = Time.get_ticks_msec()
	_ui_length[at] = stream.get_length()
	_utility_key = ""
	_note(path, null)
	return true


## The working loops that should be playing now: one Dictionary per source in hearing range:
## {key, pos (Vector3), path, volume, reach, curve, group (the prototype), per_group (its
## max_sounds_per_prototype, 0: default), fade_in, fade_out (seconds), own (optional: the player's
## own vehicle)}. The loudest get the voices, at most per_group of each group; voices that lose their
## source fade out. With the pool the player's own come first, whatever plays louder.
## Currently wanted working-loop source keys (for fx.gd sliced pre-cull KEEP_BONUS parity).
func active_loop_keys() -> Dictionary:
	var out := {}
	for v: LoopVoice in _loops:
		if v.key != null and v.wanted:
			out[v.key] = true
	return out


func set_loops(sources: Array) -> void:
	var playing := {}
	for v: LoopVoice in _loops:
		if v.key != null and v.wanted:
			playing[v.key] = true
	var chosen := {}
	var nat := _ensure_native()
	if nat != null and not sources.is_empty():
		var sn := sources.size()
		var pos_arr := PackedVector3Array()
		var vol_arr := PackedFloat32Array()
		var reach_arr := PackedFloat32Array()
		var curve_arr := PackedInt32Array()
		var gid_arr := PackedInt32Array()
		var glim_arr := PackedInt32Array()
		var play_arr := PackedByteArray()
		var own_arr := PackedByteArray()
		pos_arr.resize(sn)
		vol_arr.resize(sn)
		reach_arr.resize(sn)
		curve_arr.resize(sn)
		gid_arr.resize(sn)
		glim_arr.resize(sn)
		play_arr.resize(sn)
		own_arr.resize(sn)
		var gmap := {}
		var next_gid := 1
		for i in sn:
			var s: Dictionary = sources[i]
			pos_arr[i] = s["pos"]
			vol_arr[i] = float(s["volume"])
			reach_arr[i] = float(s.get("reach", 1.0))
			curve_arr[i] = _curve_id(str(s.get("curve", "")))
			var gname := str(s.get("group", s["path"]))
			var gid := int(gmap.get(gname, 0))
			if gid == 0:
				gid = next_gid
				next_gid += 1
				gmap[gname] = gid
			gid_arr[i] = gid
			glim_arr[i] = int(s.get("per_group", 0))
			play_arr[i] = 1 if playing.has(s["key"]) else 0
			own_arr[i] = 1 if bool(s.get("own", false)) else 0
		var sel: PackedInt32Array = nat.call("score_and_select_loops", pos_arr, vol_arr, reach_arr,
			curve_arr, gid_arr, glim_arr, play_arr, own_arr, _ear(), listener_position(),
			_zoom_height, _spatial_on, pool, _loops.size())
		if sel.size() >= 3:
			if sel[0] > 0:
				_count("Loops", "asked", false, sel[0])
			if sel[1] > 0:
				_count("Loops", "novoice", false, sel[1])
			if sel[2] > 0:
				_count("Loops", "cut", false, sel[2])
			for k in range(3, sel.size()):
				var s: Dictionary = sources[sel[k]]
				chosen[s["key"]] = s
	else:
		var scored: Array = []
		for s: Dictionary in sources:
			var g := distance_gain(s["pos"], float(s.get("reach", 1.0)), str(s.get("curve", "")))
			if g <= 0.0:
				continue
			var loudness := float(s["volume"]) * g * (KEEP_BONUS if playing.has(s["key"]) else 1.0)
			if pool and bool(s.get("own", false)):
				loudness += 1000.0
			scored.append([loudness, s])
		scored.sort_custom(func(a, b): return a[0] > b[0])
		_count("Loops", "asked", false, scored.size())
		var per_group := {}
		for entry in scored:
			if chosen.size() >= _loops.size():
				_count("Loops", "novoice", false)
				continue
			var s: Dictionary = entry[1]
			var group := str(s.get("group", s["path"]))
			var limit := int(s.get("per_group", 0))
			if limit <= 0:
				limit = DEFAULT_PER_PROTOTYPE
			var n: int = per_group.get(group, 0)
			if n >= limit and not (pool and bool(s.get("own", false))):
				_count("Loops", "cut", false)
				continue
			per_group[group] = n + 1
			chosen[s["key"]] = s
	for v: LoopVoice in _loops:
		v.wanted = v.key != null and chosen.has(v.key) and chosen[v.key]["path"] == v.path
		if v.wanted:
			var s: Dictionary = chosen[v.key]
			if _spatial_on:
				_seen(v, s["pos"])
			else:
				v.player.global_position = s["pos"]
			v.volume = float(s["volume"])
			v.pitch = float(s.get("pitch", 1.0))
			v.doppler = bool(s.get("doppler", true))
			v.player.pitch_scale = v.pitch
			chosen.erase(v.key)
	var started_new := 0
	for key in chosen:
		if loop_stagger and started_new >= 1:
			break
		var s: Dictionary = chosen[key]
		var voice := _free_voice()
		if voice == null:
			_count("Loops", "novoice", false)
			continue
		var stream := SoundBank.stream_soon(s["path"], true)
		if stream == null:
			_count("Loops", "undecoded", false)
			continue
		if FxSettings.log_sounds and _playing_paths().has(s["path"]):
			_stat_dups += 1
		voice.key = key
		voice.path = s["path"]
		voice.group = str(s.get("group", s["path"]))
		voice.volume = float(s["volume"])
		voice.reach = float(s.get("reach", 1.0))
		voice.curve = str(s.get("curve", ""))
		voice.fade_in = maxf(float(s.get("fade_in", 0.13)), 0.02)
		voice.fade_out = maxf(float(s.get("fade_out", 0.33)), 0.02)
		voice.wanted = true
		voice.gain = 0.0
		voice.pitch = float(s.get("pitch", 1.0))
		voice.doppler = bool(s.get("doppler", true))
		voice.player.pitch_scale = voice.pitch
		voice.player.stream = stream
		voice.player.global_position = s["pos"]
		voice.src = s["pos"]
		voice.seen_msec = Time.get_ticks_msec()
		voice.vel = Vector3.ZERO
		voice.player.volume_db = -80.0
		# (--sfx-loop-stagger) AudioStreamOggVorbis seeks synchronously on main thread; staggering 1/call at 0.0
		# desynchronizes identical machines naturally without Ogg decode spikes. WAV keeps O(1) random offset.
		var offset := _loop_offset(stream)
		voice.start_offset = offset
		voice.player.play(offset)
		started_new += 1
		_note(voice.path + " (loop)", s["pos"])
	var held := 0
	for v: LoopVoice in _loops:
		if v.wanted:
			held += 1
	_count("Loops", "played", false, held)


## Spatial sound: a kept loop's source seen again by a scan; its speed since the last look (a jump
## counts as standing), from which _process glides it until the next.
func _seen(v: LoopVoice, pos: Vector3) -> void:
	var now := Time.get_ticks_msec()
	var dt := (now - v.seen_msec) / 1000.0
	if v.seen_msec > 0 and dt > 0.02:
		var vel := (pos - v.src) / dt
		v.vel = vel if vel.length() <= MAX_SOUND_SPEED else Vector3.ZERO
	v.src = pos
	v.seen_msec = now
	v.player.global_position = pos


## Where a working loop starts (set_loops, one new voice a call, so the stagger de-phases identical machines): 0.0 for an Ogg stream (--sfx-loop-stagger: Ogg seeks synchronously on the main thread, and a
## start at 0.0 needs none), a random point for WAV (an O(1) offset); every loop random with the switch off.
static func _loop_offset(stream: AudioStream) -> float:
	if loop_stagger and stream is AudioStreamOggVorbis:
		return 0.0
	return randf() * maxf(0.0, stream.get_length() - 0.1)


func _free_voice() -> LoopVoice:
	var quietest: LoopVoice = null
	for v: LoopVoice in _loops:
		if v.key == null:
			return v
		if not v.wanted and (quietest == null or v.gain < quietest.gain):
			quietest = v
	if quietest != null:
		quietest.player.stop()
		quietest.key = null
	return quietest


func busy_loops() -> int:
	var n := 0
	for v: LoopVoice in _loops:
		if v.key != null:
			n += 1
	return n


func busy_shots() -> int:
	var n := 0
	for s: Shot in _shots:
		if s.player.playing:
			n += 1
	return n


## Moves every wanted loop voice that `where` places (called with the voice's key; a Vector3 moves it,
## anything else leaves it), between set_loops: fx.gd keeps a vehicle's layers on the vehicle as drawn each
## frame instead of where the last scan saw it (`--vehicle-sound-follow`).
func place_loops(where: Callable) -> void:
	for v: LoopVoice in _loops:
		if v.key == null or not v.wanted:
			continue
		var p: Variant = where.call(v.key)
		if p is Vector3:
			v.player.global_position = p


func stop_all() -> void:
	for v: LoopVoice in _loops:
		v.player.stop()
		v.key = null
		v.gain = 0.0
	for s: Shot in _shots:
		s.player.stop()
	_pending.clear()
	_pending_flat.clear()
	for id in _addon_loops.keys():
		_free_addon_loop(_addon_loops[id])
	_addon_loops.clear()
	ambience.stop()


func _process(delta: float) -> void:
	delta = RealTime.delta(delta)  # (goes on under a paused menu)
	var tq := Time.get_ticks_usec()
	if not listeners.is_empty():
		refresh_hearing()
	Probing.add("sfx_hearing", tq)
	tq = Time.get_ticks_usec()
	_retry_pending()
	_sync_spatial()
	if _spatial_on:
		_track_listener(delta)
	Probing.add("sfx_misc", tq)
	tq = Time.get_ticks_usec()
	var now := Time.get_ticks_msec()
	var nat := _ensure_native()
	var ear := _ear()
	var here := ear.origin
	_stand_gain = move_toward(_stand_gain, 0.0 if stands else 1.0, delta / STAND_FADE)
	var stand_db := linear_to_db(maxf(_stand_gain, 0.0001))
	var ln := _loops.size()
	if ln > 0:
		var l_act := PackedByteArray()
		var l_want := PackedByteArray()
		var l_gain := PackedFloat64Array()
		var l_vol := PackedFloat64Array()
		var l_fin := PackedFloat64Array()
		var l_fout := PackedFloat64Array()
		var l_reach := PackedFloat64Array()
		var l_curve := PackedInt32Array()
		var l_src := PackedVector3Array()
		var l_vel := PackedVector3Array()
		var l_seen := PackedInt64Array()
		var l_pos := PackedVector3Array()
		l_act.resize(ln)
		l_want.resize(ln)
		l_gain.resize(ln)
		l_vol.resize(ln)
		l_fin.resize(ln)
		l_fout.resize(ln)
		l_reach.resize(ln)
		l_curve.resize(ln)
		l_src.resize(ln)
		l_vel.resize(ln)
		l_seen.resize(ln)
		l_pos.resize(ln)
		var any_loop := false
		for i in ln:
			var v: LoopVoice = _loops[i]
			if v.key != null:
				any_loop = true
				l_act[i] = 1
				l_want[i] = 1 if v.wanted else 0
				l_gain[i] = v.gain
				l_vol[i] = v.volume
				l_fin[i] = v.fade_in
				l_fout[i] = v.fade_out
				l_reach[i] = v.reach
				l_curve[i] = _curve_id(v.curve)
				l_src[i] = v.src
				l_vel[i] = v.vel
				l_seen[i] = v.seen_msec
				l_pos[i] = v.player.global_position
		if any_loop:
			var lout: PackedFloat64Array = nat.call("step_loops", delta, now, ear, here, _listener_vel,
				_zoom_height, _spatial_on, l_act, l_want, l_gain, l_vol, l_fin, l_fout,
				l_reach, l_curve, l_src, l_vel, l_seen, l_pos)
			for i in ln:
				var v: LoopVoice = _loops[i]
				if v.key == null:
					continue
				var o := i * 7
				var ng := lout[o]
				if ng < 0.0:
					v.player.stop()
					v.key = null
					continue
				v.gain = ng
				if _spatial_on and v.vel != Vector3.ZERO:
					v.player.global_position = Vector3(lout[o + 1], lout[o + 2], lout[o + 3])
				v.player.volume_db = lout[o + 4] + stand_db
				if _spatial_on:
					v.player.attenuation_filter_db = lout[o + 5]
					v.player.pitch_scale = v.pitch * lout[o + 6] if v.doppler else v.pitch
	Probing.add("sfx_loops", tq)
	Probing.count("sfx_loop_voices", _loops.size())
	tq = Time.get_ticks_usec()
	# One-shots follow the listener too (the view moves while an explosion rings out).
	var playing_shots: PackedInt32Array = nat.playing(_shot_players)
	if not playing_shots.is_empty():
		_shot_playing.fill(0)
		for i: int in playing_shots:
			_shot_playing[i] = 1
			_shot_pos[i] = (_shots[i] as Shot).player.global_position
		var sout: PackedFloat32Array = nat.call("step_shots", ear, here, _zoom_height, _spatial_on,
			_shot_playing, _shot_pos, _shot_volumes, _shot_reaches, _shot_curves)
		for i: int in playing_shots:
			var s: Shot = _shots[i]
			s.player.volume_db = sout[i * 2]
			if _spatial_on:
				s.player.attenuation_filter_db = sout[i * 2 + 1]
	Probing.add("sfx_shots", tq)
	Probing.count("sfx_shot_voices", _shots.size())
	tq = Time.get_ticks_usec()
	for id in _addon_loops.keys():
		var l: AddonLoop = _addon_loops[id]
		if l.player == null or not is_instance_valid(l.player):
			_addon_loops.erase(id)
			continue
		if not l.started and l.given == null and not l.stopping:
			var stream := SoundBank.stream_soon(l.path, true)
			if stream != null:
				l.player.set("stream", stream)
				l.player.call("play", randf() * maxf(0.0, stream.get_length() - 0.1))
				l.started = true
		if l.stopping:
			l.gain -= delta / l.fade_out
			if l.gain <= 0.0:
				_free_addon_loop(l)
				_addon_loops.erase(id)
				continue
		elif l.started:
			l.gain = minf(1.0, l.gain + delta / l.fade_in)
		l.volume = move_toward(l.volume, l.target_volume, delta * 3.0)
		var heard_loop := l.gain * l.volume * (distance_gain(l.pos, l.reach) if l.positional else 1.0)
		l.player.set("volume_db", linear_to_db(maxf(heard_loop * _stand_gain, 0.0001)))
		if _spatial_on and l.positional:
			_shape(l.player, heard_loop)
		l.player.set("pitch_scale", l.pitch)
	Probing.add("sfx_addon", tq)
	if FxSettings.log_sounds:
		_measure()
		_log_timer += delta
		if _log_timer >= 5.0:
			_log_timer = 0.0
			print("sfx: voices %d/%d loops, %d/%d one-shots; played %s" % [busy_loops(), _loops.size(), busy_shots(), _shots.size(), _counts])
			print("sfx: 5 s: at most %d voices, peak %.1f dB effects / %.1f dB master (machines %.1f, ambience %.1f), %d started over the same file, at most %d of one file, %d held back" % [
				_stat_voices, _stat_peak_fx, _stat_peak_master, _stat_peak_env, _stat_peak_amb, _stat_dups, _stat_same, _stat_dropped])
			_counts.clear()
			_stat_voices = 0
			_stat_peak_fx = -200.0
			_stat_peak_master = -200.0
			_stat_peak_env = -200.0
			_stat_peak_amb = -200.0
			_stat_dups = 0
			_stat_same = 0
			_stat_dropped = 0


## Spatial sound: the listener's own speed, smoothed, for Doppler (a jump counts as standing).
func _track_listener(delta: float) -> void:
	var here := _ear().origin
	if _listener_moved and delta > 0.0:
		var raw := (here - _listener_last) / delta
		if raw.length() > MAX_SOUND_SPEED:
			raw = Vector3.ZERO
		_listener_vel = _listener_vel.lerp(raw, minf(1.0, delta * 8.0))
	_listener_last = here
	_listener_moved = true


## Paths of the voices playing now, with how many play each.
func _playing_paths() -> Dictionary:
	var out := {}
	for v: LoopVoice in _loops:
		if v.key != null and v.player.playing:
			out[v.path] = int(out.get(v.path, 0)) + 1
	for s: Shot in _shots:
		if s.player.playing:
			out[s.path] = int(out.get(s.path, 0)) + 1
	return out


func _measure() -> void:
	var playing := _playing_paths()
	var total := 0
	for path in playing:
		total += int(playing[path])
		_stat_same = maxi(_stat_same, int(playing[path]))
	_stat_voices = maxi(_stat_voices, total)
	_stat_peak_fx = maxf(_stat_peak_fx, _bus_peak("Effects"))
	_stat_peak_master = maxf(_stat_peak_master, _bus_peak("Master"))
	_stat_peak_env = maxf(_stat_peak_env, _bus_peak("Environment"))
	_stat_peak_amb = maxf(_stat_peak_amb, _bus_peak("Ambient"))


static func _bus_peak(bus: String) -> float:
	var i := AudioServer.get_bus_index(bus)
	if i < 0:
		return -200.0
	return maxf(AudioServer.get_bus_peak_volume_left_db(i, 0), AudioServer.get_bus_peak_volume_right_db(i, 0))


func _note(what: String, pos) -> void:
	if not FxSettings.log_sounds:
		return
	var short := what.get_file()
	_counts[short] = int(_counts.get(short, 0)) + 1
	if pos is Vector3:
		var p: Vector3 = pos
		print("sfx: play %s at (%.1f, %.1f), %.1f tiles away" % [what, p.x, p.z, p.distance_to(listener.global_position)])
	else:
		print("sfx: play %s" % what)
