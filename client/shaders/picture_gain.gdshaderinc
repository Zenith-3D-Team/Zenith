// Factorio shows its pictures unlit; under this scene's sun and sky they come out brighter, so everything that lies on
// the ground with one of its pictures is drawn at this share of it: the tiles (terrain_common.gdshaderinc,
// terrain_old.gdshader) and the decoratives on them alike. At different shares the plants and stones stand out from
// the ground: measured in a picture of Vulcanus, 1.35 to 1.5 times as bright against it as in Factorio.
// (terrain_textures.gd WATER_GAIN is the water's; lod_data.gd PICTURE_GAIN the far ground's, which is worked out in
// GDScript: decor_test.gd compares it with this.)
#ifndef PICTURE_GAIN
#define PICTURE_GAIN 0.8
#endif
