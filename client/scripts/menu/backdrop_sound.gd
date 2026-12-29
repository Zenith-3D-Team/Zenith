extends RefCounted
## What the menu backdrop is heard as: the sounds of what it shows (machines, belts, weapons, explosions...), played by
## the game's own fx.gd and sfx.gd from the backdrop's messages (backdrop_layers.gd). No music, and nothing of the
## interface: the menu's clicks are front_end.gd's own Sfx.
##
## They go through buses of their own, one in front of each of the sound settings' (fx_settings.gd), so the player's
## volumes and mutes hold; on them are the fade (in as the backdrop appears, out when a game starts, the program closes
## or the option is switched off; another backdrop chosen starts anew) and Factorio's own quieting of what its menu shows.
## Off: the tick box in the Menu backdrop window ([interface] backdrop_sounds), or `--menu-backdrop-sounds=off`.

const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")

const PREFIX := "Backdrop "
## Factorio's "Simulation volume" as a new install has it, and its utility constants' weapons_, explosions_ and
## enemies_in_simulation_volume_modifier.
const SIMULATION_VOLUME := 0.5
const LEVELS := {"Effects": 1.0, "Walking": 1.0, "Environment": 1.0, "Weapons": 0.7, "Explosions": 0.5, "Enemies": 0.9,
	"Ambient": 1.0, "Wind": 1.0}
const FADE_IN := 2.0
const FADE_OUT := 0.5

static var wanted := Switches.on("--menu-backdrop-sounds")

## fx.gd of the backdrop.
var fx: Node = null
## Set false while a game starts or the program closes (front_end.gd).
var playing := true
var _on := false
var _gain := 0.0


func _init(fx_: Node) -> void:
	fx = fx_
	setup_buses()
	refresh()


## The option was changed.
func refresh() -> void:
	_on = wanted and bool(Settings.get_value("interface", "backdrop_sounds")) and SoundBank.available()


func on() -> bool:
	return _on and playing


## How far it is faded in, 0 to 1.
func gain() -> float:
	return _gain


## Each frame. A slow frame (the backdrop's first ones) doesn't cut the fade short.
func step(delta: float) -> void:
	var want := on()
	if want and fx.sfx.silent:
		fx.set_picture_sounds(true)
	var to := 1.0 if want else 0.0
	if _gain != to:
		_gain = move_toward(_gain, to, minf(delta, 0.1) / (FADE_IN if want else FADE_OUT))
		_apply()
	elif not want and not fx.sfx.silent:
		fx.set_picture_sounds(false)


static func setup_buses() -> void:
	FxSettings.load_settings()
	for bus: String in LEVELS:
		if AudioServer.get_bus_index(PREFIX + bus) < 0:
			AudioServer.add_bus()
			var index := AudioServer.bus_count - 1
			AudioServer.set_bus_name(index, PREFIX + bus)
			AudioServer.set_bus_send(index, bus)
			AudioServer.set_bus_volume_db(index, -80.0)


func _apply() -> void:
	for bus: String in LEVELS:
		AudioServer.set_bus_volume_db(AudioServer.get_bus_index(PREFIX + bus),
			linear_to_db(maxf(_gain * SIMULATION_VOLUME * float(LEVELS[bus]), 0.0001)))
