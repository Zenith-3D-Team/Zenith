# Godot 4.8 patches

Zenith's changes to Godot `4.8-stable` (`6b1d9928daae3867beddb1110a99468b4b09cf34`), as `git diff` patch
files (`NNNN-short-name.patch`), applied in name order by `tools/godot/build_template.ps1 -GodotVersion 4.8`
on top of the pinned tag. Only patches go here, never a copy of Godot's source. Each patch is MIT-licensed like
Godot, vendor-free (no AMD or NVIDIA code or headers), and says at its top what it does and why.

| Patch | What and why | Upstream status in 4.8-stable |
| --- | --- | --- |
| `0001-custom-upscaler-pr114670.patch` | `Viewport.SCALING_3D_MODE_CUSTOM` (`6`, pushing `SCALING_3D_MODE_MAX` to `7`; `SCALING_3D_MODE_NEAREST` is `5`), `ViewportUpscaler` resource, and `RenderingServer.viewport_upscaler_*`: render callback where FSR 2.2 would run, upscaled texture, motion vectors, jitter phase count, mipmap bias | Inspected `4.8-stable` (`6b1d9928daae3867beddb1110a99468b4b09cf34`): PR #114670 did **not** merge into `4.8-stable`, so `0001` is kept and rebased |
| `0002-native-callback.patch` | `RenderingDevice.native_callback_add(callback, userdata, textures, usages)` and `native_callback_get_version()`: binds `driver_callback_add` for extensions on Direct3D 12 | Zenith's own; rebased onto `4.8-stable` |
| `0003-upscale-inputs.patch` | `RenderData.get_upscale_inputs()` during a `ViewportUpscaler`'s callback (colour, depth, velocity, output, exposure, sizes, jitter, reset, near/far, fovy, orthogonal, delta_time, reprojection) | Zenith's own; rebased onto `4.8-stable` (`render_forward_clustered.cpp`, `render_scene_buffers_rd.{cpp,h}`) |
| `0004-disabled-scene-variants.patch` | Project setting `rendering/shader_compiler/disabled_scene_variants` (flags, `0` = stock): `1` Lightmap colour (16), `2` VoxelGI depth (4), `4` Material Pass (2), `8` SDF Pass (2), `16` Multiview depth/colour (22, XR/Stereo). No separate Decal shader variants exist in 4.8 `SceneShaderForwardClustered`. Uses `is_variant_enabled()` guard so overlapping flags (e.g. VoxelGI + Multiview) never double-count | Zenith's own; rebased onto `4.8-stable` and extended with bit `16` (`Multiview`) |
| `0006-custom-upscaler-null-jitter.patch` | `_configure_3d_render_buffers` counts no jitter while a custom-mode viewport has no upscaler yet (the server takes an upscaler only after the custom mode, and a detach may clear it first) instead of asking the empty RID and logging `Parameter "viewport_upscaler" is null` at each NVIDIA DLSS / AMD FSR start and stop | Zenith's own; rebased onto `4.8-stable` |

Updating or checking patches against `4.8-stable`:

```powershell
powershell -ExecutionPolicy Bypass -File tools\godot\build_template.ps1 -GodotVersion 4.8 -DryRun
python tools\godot\test_build_template.py
```
