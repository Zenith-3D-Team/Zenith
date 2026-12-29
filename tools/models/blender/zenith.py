# Blender's glTF export settings for Zenith models (docs/MODEL-PACK-STANDARD.md, appendix A).
#
# As a preset: copy this file to scripts/presets/operator/export_scene.gltf/ in Blender's user folder, then pick
# "Zenith" under Operator Presets in File > Export > glTF 2.0.
# From a command line, without a window:  blender -b boiler.blend -P zenith.py -- boiler.glb
#
# Made for Blender 4.2 and newer.
import sys

import bpy

SETTINGS = dict(
    export_format='GLB',
    export_yup=True,
    export_apply=True,
    export_texcoords=True,
    export_normals=True,
    export_tangents=False,
    export_materials='EXPORT',
    export_image_format='AUTO',
    export_draco_mesh_compression_enable=False,
    export_cameras=False,
    export_lights=False,
    export_extras=False,
    export_morph=False,
    export_skins=True,
    export_all_influences=False,
    export_animations=True,
    export_animation_mode='ACTIONS',
    export_force_sampling=True,
    export_optimize_animation_size=True,
    use_selection=False,
    use_visible=True,
)

if bpy.app.background and "--" in sys.argv:
    bpy.ops.export_scene.gltf(filepath=sys.argv[sys.argv.index("--") + 1], **SETTINGS)
else:
    op = bpy.context.active_operator
    for key, value in SETTINGS.items():
        setattr(op, key, value)
