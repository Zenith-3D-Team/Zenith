extends RefCounted
## White or warm: the one place that says how a white light shines in Zenith, for lamps (lamp_lights.gd), the character's
## torch and round light (avatar.gd) and the spidertron's (vehicle_lights.gd).
## Factorio's are all plain white: the small lamp's (intensity 0.9, size 40), the character's round light (0.4, 25) and its cone
## (0.6), the spidertron's (0.4, 25), every one {1, 1, 1}; a car's and a tank's cones have colours of their own.
## WHITE_BY_DEFAULT is the owner's word: true, white as in Factorio; `--lamp-light=warm` gives the yellow-orange from before.

const Switches := preload("res://scripts/switches.gd")
const WHITE_BY_DEFAULT := true


static func white() -> bool:
	return Switches.value("--lamp-light", "white" if WHITE_BY_DEFAULT else "warm") == "white"


## What a light that would be `warm` shines in.
static func of(warm: Color) -> Color:
	return Color.WHITE if white() else warm
