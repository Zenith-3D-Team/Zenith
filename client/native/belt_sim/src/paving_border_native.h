// The raised border stones along paving's edges (api.terrain.set_paving_borders): small real stones just
// inside the higher tile of every edge to a lower kind of paving or to natural ground, in Factorio's three styles
// (rough little stones, hewn blocks, neat blocks between capped posts). TerrainMesherNative makes them with
// a chunk's ground; shaders/paving_border.gdshader draws them, and shaders/paving_border.gdshaderinc paints the
// same joints (border_joint, the same hash) on the ground far off.
// Everything about a stone comes from hashes of its place in the world, so chunks agree on the stones they share.
// GPL-3.0, like the rest of Zenith.
#pragma once

#include <cstdint>
#include <functional>
#include <vector>

#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

namespace godot {

// What the stones are made from: tiles by their place in the chunk, -1 to 32 (one tile past its edges).
struct PavingBorderInput {
	int32_t x0 = 0; // the chunk's north-west corner, world tiles
	int32_t z0 = 0;
	std::function<int(int, int)> tier; // 0 none, 1 natural ground, 2 stone path, 3 concrete, 4 refined
	std::function<int(int, int)> wet; // which neighbours are water (E W S N SE SW NE NW)
	std::function<bool(double, double)> hole; // a world point over a launch shaft
	std::function<Color(int, int)> tint; // a coloured floor's tint (sRGB); empty: none has one
	bool shore_ragged = true; // the coast's sloping bank (not --shore-bank=old)
};

// One surface, in the chunk's own space (its north-west corner at 0). Heights are in border heights: 1 is the
// setting, feet a little under the ground.
struct PavingBorderMesh {
	std::vector<Vector3> verts;
	std::vector<Vector3> normals; // for a border 0.045 tile high (the shader turns them for other heights)
	std::vector<Vector2> ends; // UV: tiles from the stone's start and its end, along the edge
	std::vector<Vector2> sides; // UV2: tiles from its outer and its inner side
	std::vector<float> custom0; // the stone's own random number, its tier (+ 0.25 a post, + 8 * its tile's `wet`, + 2048 laid on a bank whole), which way is out (x, z)
	std::vector<Color> colors; // its floor's tint, white for none
	std::vector<int32_t> indices;

	Array to_arrays() const;
};

void paving_border_build(const PavingBorderInput &in, PavingBorderMesh &out);

// A tile's border kind by its name (2 stone path, 3 concrete, 4 refined, hazard, coloured and frozen ones as
// their base; 0 anything else).
int paving_border_rank(const String &name);

} // namespace godot
