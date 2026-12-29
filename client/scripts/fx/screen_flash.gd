extends CanvasLayer
## Factorio's fullscreen flash (the prototypes' camera effect: an atomic bomb, Fulgora's lightning): the whole picture,
## under the interface, is brightened for a moment, less the further away it goes off. weapon_fx.gd plays those near by from
## data/weapon_fx.json `cam`, fx.gd those the bridge tells of from anywhere (`lt.f`); the same one heard of twice shows
## once, as the strongest of all counts. The setting "Show fullscreen flash" turns it off, and with it the red one when the
## player is hurt (ui/damage_overlay.gd), as Factorio's setting does.
##
## The docs give the effect's times and distances but no unit for its strength. Measured from Factorio's own pictures:
## grass of (82, 70, 15) was (244, 228, 51) just after a bomb (strength 6), about 3.2 times as much in every channel.
##
## By night it is light and not a brighter picture. Two of Factorio's pictures of Fulgora's night with a bolt about are the
## night's picture 22 and 43 hundredths of the way to noon's, every channel alike, within a step or two of 255: up to a
## strength of 1 the flash fills in the light the night took, as a lamp does, and only what is over brightens the picture.
## In a look that has its nights from Factorio's tables (looks.gd table_light) sky.gd therefore gives the scene that light
## back (night_back()), and only the rest is laid on the picture here: at noon all of it, a bolt's quarter more, at
## midnight none of a bolt's 0.75 and most of a bomb's 6. One flash, one setting. The other looks: all of it here.
## The setting is for people who can't stand flashes, so with it off the sky's stop too, in every look: a bolt's, a storm's
## own (sky.gd) and a weather add-on's (weather_state.gd flash()).

const FlashShader := preload("res://shaders/screen_flash.gdshader")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const GAIN := 2.2 / 6.0  # a strength's part of the picture's own brightness laid on top

## Settings > Graphics (main.gd's apply).
static var on := true
## How much of the day the night has taken, 0 to 1, in a look whose light sky.gd gives back; 0 in the others.
static var night := 0.0
static var strength_now := 0.0  # the strongest effect of the moment

var _playing: Array = []  # [strength here, seconds, ease-in, ease-out, age (below 0: delayed)]
var _material := ShaderMaterial.new()


func _init() -> void:
	layer = -10  # over the world, under every part of the interface
	visible = false
	var sheet := ColorRect.new()
	sheet.set_anchors_preset(Control.PRESET_FULL_RECT)
	sheet.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_material.shader = FlashShader
	sheet.material = _material
	add_child(sheet)


## Camera effect `cam` ([strength, ticks, ease-in, ease-out, delay, tiles seen in full, tiles it ends at]) `away` tiles off.
func play(cam: Array, away: float) -> void:
	if not on or cam.size() < 7:
		return
	var full := float(cam[5])
	var far := maxf(float(cam[6]), full)
	var near := 1.0 if away <= full else clampf((far - away) / maxf(far - full, 0.001), 0.0, 1.0)
	if near > 0.0 and _playing.size() < 64:
		_playing.append([float(cam[0]) * near, maxf(float(cam[1]), 1.0) / 60.0, float(cam[2]) / 60.0, float(cam[3]) / 60.0, -float(cam[4]) / 60.0])


## How strong an effect of `seconds` is at `age` (0 to 1).
static func level(age: float, seconds: float, ease_in: float, ease_out: float) -> float:
	if age < 0.0 or age >= seconds:
		return 0.0
	var up := age / ease_in if age < ease_in else 1.0
	var down := minf(ease_out, seconds - ease_in)
	return minf(up, (seconds - age) / down if down > 0.0 and seconds - age < down else 1.0)


## The strongest effect now, after `delta` more seconds.
func step(delta: float) -> float:
	var strength := 0.0
	for i in range(_playing.size() - 1, -1, -1):
		var f: Array = _playing[i]
		f[4] = float(f[4]) + delta
		if float(f[4]) >= float(f[1]) or not on:
			_playing.remove_at(i)
		else:
			strength = maxf(strength, float(f[0]) * level(float(f[4]), float(f[1]), float(f[2]), float(f[3])))
	return strength


## How far a flash of `strength` brings a night (`dark` of the day gone) back to its day, 0 to 1.
static func night_back(strength: float, dark: float) -> float:
	return clampf(strength / dark, 0.0, 1.0) if dark > 0.001 else 0.0


## What of it is over the full day, for the picture.
static func over(strength: float, dark: float) -> float:
	return maxf(strength - maxf(dark, 0.0), 0.0)


func clear() -> void:
	_playing.clear()
	strength_now = 0.0
	visible = false


func _exit_tree() -> void:
	strength_now = 0.0
	night = 0.0


func _process(delta: float) -> void:
	if _playing.is_empty():
		strength_now = 0.0
		visible = false
		return
	strength_now = step(0.0 if MomentHold.on else delta)
	var gain := over(strength_now, night) * GAIN
	visible = gain > 0.001
	if visible:
		_material.set_shader_parameter("gain", 1.0 + gain)
