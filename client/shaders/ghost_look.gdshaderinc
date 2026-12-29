// A ghost's colour as Factorio draws it, for ghost.gdshader and ghost_card.gdshader.
//
// Measured on 47,000 pixels of the same machines built and as ghosts, seen from the same spot in Factorio 2.1 at noon:
// whatever a sprite's own colour, its ghost shows one blue-green that goes from (19, 54, 70) where the sprite is black
// up by (72, 120, 143) where it is white (straight lines within a few steps, 0 to 255 on the screen). The ground hardly
// shows through: in a ghost's darkest twentieth red is 16 on grass that has 82, so at least nine tenths cover it.

// 0 with --ghost-look=old; else what makes up for the look's exposure, which darkens the picture after this (1 over it,
// looks.gd). The player's saturation slider works on ghosts as on everything else.
global uniform float f3d_ghost_look;

const vec3 GHOST_DARK = vec3(0.075, 0.212, 0.275);
const vec3 GHOST_RISE = vec3(0.282, 0.471, 0.561);
const float GHOST_ALPHA = 0.92;

// A tint that means "a ghost" and not the build preview's green (it fits) or red (it doesn't).
bool ghost_blue(vec4 tint) {
	return f3d_ghost_look > 0.0 && tint.b > tint.r * 1.1 && tint.b > tint.g * 1.1;
}

// `seen`: how bright the sprite is there on the screen (sRGB, 0 to 1).
vec3 ghost_rgb(float seen) {
	vec3 c = GHOST_DARK + GHOST_RISE * clamp(seen, 0.0, 1.0);
	return mix(c / 12.92, pow((c + vec3(0.055)) / 1.055, vec3(2.4)), step(vec3(0.04045), c)) * f3d_ghost_look;
}
