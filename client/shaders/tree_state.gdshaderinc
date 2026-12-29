// A tree's own look as the game has it (scripts/world/nature_looks.gd `stamp`, the bridge's `tv`), carried in its
// instance's transform where nothing else is: the y of the basis' z axis, 0 in every tree's transform. The number is
// at most 2^17 in steps of 2^-30, a lean of a ten-thousandth, so it moves nothing, and a float holds it exactly.
//   bit 0: there is one, bits 1-8 colour, 9-12 leaves lost (0-15), 13-16 greyed (0-15).
// A charred tree has the same number as its height over the ground too (0 for every other tree): two equal ones there
// happen nowhere else, so any model's shader can ask.

int tree_code(mat4 m) {
	float v = m[2].y;
	return v > 0.0 && v < 0.00013 ? int(v * 1073741824.0 + 0.5) : 0;
}

bool tree_charred(mat4 m) {
	return m[2].y > 0.0 && m[2].y < 0.00013 && m[3].y == m[2].y;
}

// The share of its leaves a tree has lost. Factorio has three leaf pictures and bare: the second keeps 0.58 of the
// first's leaves and the third 0.22 (measured over the nine trees' pictures).
float tree_gone(int code) {
	float s = float((code >> 9) & 15) / 5.0;
	return s <= 1.0 ? 0.42 * s : (s <= 2.0 ? mix(0.42, 0.78, s - 1.0) : mix(0.78, 1.0, s - 2.0));
}

float tree_grey(int code) {
	return float((code >> 13) & 15) / 15.0;
}

// The prototypes' darkness_of_burnt_tree, 0.5 on screen, in linear light.
#define TREE_CHAR 0.2140
