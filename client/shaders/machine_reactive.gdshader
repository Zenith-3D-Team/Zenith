shader_type spatial;
// Marks a working machine's turning parts in FSR 2.2's reactive mask (the colour buffer's alpha), as belt_reactive.gdshader
// marks belts: the parts turn in the vertex shader and give no motion vectors, so FSR 2.2 would drag their old pixels along.
// The model shader's own vertex() with a fragment() that only adds alpha (MACHINE_REACTIVE), so it lies exactly on the part.
// A material_overlay on the near chunks' parts that work (scripts/world/machine_reactive.gd), after LookReactiveClear (-101).
render_mode unshaded, blend_add, depth_draw_never, cull_back, fog_disabled, shadows_disabled;

#define MACHINE_REACTIVE
#include "res://shaders/factorio_material.gdshaderinc"
