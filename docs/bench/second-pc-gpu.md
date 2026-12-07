# Second PC: walk, start-up and GPU at a zoomed-out view (main `b16b06e90`)

Asked by the desktop session for the owner: the walk bench as shipped (cold, then warm caches), `--build-walk-worker`
on vs off, and what drives GPU time and render-thread waits at a zoomed-out view, on a typical player PC. Measured
only: no code changes.

## The PC and how it ran

- **PC:** a 4-core / 4-thread desktop CPU (2015, 3.5 GHz class); an NVIDIA Pascal-generation (2016) upper-mid desktop
  GPU with 8 GB, so no DLSS; a 1920x1080 60 Hz screen. D3D12 (the project's default), Forward+.
- **Client:** this checkout run **from source** with Godot 4.7.2's console build: the editor binary, whose GDScript
  is a debug build, so main-thread times are higher than an exported build's. There is no exported build of this
  commit on this PC.
- **Profile:** `--profile shipped`, which resolves to "incomplete" here: the in-repo add-ons (cinematic-shaders
  0.6.3, immersive-enemies 0.1.3, immersive-weather 0.3.5), no Zenith pack (the built-in packs: Wube3DP, FUE5,
  Placeholders), no cinematic-camera, no terrain-elevation (except the Terrain Elevation runs below). The look in
  use was `cinematic-shaders/cinematic`.
- **Settings:** a fresh settings file (this PC's defaults: FSR 2.2 at 0.8 render scale, Distant Horizon 96, High
  shadows, SSAO on, SMAA) plus `window_mode="fullscreen"`, `resolution="1920x1080"`, `fps_cap=0`, `vsync=false`,
  render thread separate (`--render-thread separate`, `render_thread=true`).
- **Caches:** Godot's user folder (its shader and pipeline caches) in a scratch folder per series, so "cold" is
  an empty Godot cache. The graphics driver's own shader cache was not cleared.
- **Save:** the owner's Zenith Test world (the bus), started at -62,-26 as the bench does, on a headless Factorio
  2.1 server started by the bench.
- **Runs:** muted, full screen, one at a time. Another, idle Factorio server for the same world ran beside them at
  Idle priority (about half a core when it got the CPU).

## 1. Start-up: cold vs warm

| start | shader warm-up line | longest main-thread freezes | joined after |
|---|---|---|---|
| cold (empty Godot cache) | `73 shaders, 81 items set up in 174107 ms (359 pipelines; worst frame 30720 ms, 22 over 250 ms)` | 17 shader items frozen 5-31 s each (198 s in 20 freezes over 5 s), then 20.4 s at `main _ready: after add-ons` | 227 s |
| warm | `73 shaders, 81 items set up in 2460 ms (359 pipelines; worst frame 193 ms, 0 over 250 ms)` | none over 5 s | 21 s |

- **Cold, the freezes by item** (the stall watchdog's "no new frame" mark and how long until the next frame):
  `sprite_card_unlit` 30.6 s, `item_own_cut` 16.6, `decorative_bake` 13.3, `belt_reactive` 12.1,
  `factorio_material_clip` 11.3, `factorio_material_ore` 9.6, `decorative_sheet` 8.0, `item` 7.8,
  `factorio_material_mover` 7.1, `shadow_stand_in_leaf` 7.0, `factorio_material_ragdoll` 6.9,
  `factorio_material_robot` 6.3, `factorio_material_alpha` 6.1, `factorio_material` 5.9, `ghost_depth` 5.8,
  `lod_water` 5.8, `item_own` 5.3.
- **Then 20.4 s from `main _ready: after add-ons`:** the mark had reached `main _ready: done` by the watchdog's 20 s
  line. That is the game's start (`start_game()`, the bridge's connect) and its first frame, the first use of the
  game's own materials.
- **What runs in them:** each staged warm-up item holds the main thread (no frame drawn) until its shader's
  variants and pipelines exist: on 4 cores that is 5-31 s a shader. It is compile work (the warm start makes the
  same 359 pipelines from the cache in 2.5 s); these logs don't separate the compile on the main thread from the
  main thread waiting for the render thread or the worker pool to finish it. Either way the window is frozen.
- **`Terrain & far chunks` never froze the main thread for 5 s or more in either fully cold start** (this one or the
  stubbed one in section 7). Its 25.8 s was seen only in the half-cold start below.
- **The earlier "26 s" freezes at `Terrain & far chunks` and `main _ready: after add-ons`** were from a start
  whose cache was only half written: the first cold try was stopped by the bench at its 240 s join limit before
  the client could write its caches, so the next start was partly cold. On a properly warm start (the client
  quit cleanly the run before) there is no freeze over 5 s anywhere.
- **The bench's 240 s `--join-timeout` is too short for a cold first start on this PC** (227 s just to join,
  over 4 minutes in the warm-up's window before that): pass `--join-timeout 600` or more here.

## 2. The client that quit 8 s after joining

The first warm try joined after 76 s and its client exited 8 s later. The probe wrote nothing.

- **No crash record:** no Windows Application Error or Error Reporting event, and no display-driver event in the
  System log.
- **Logs:** `godot.log` and `client.out` end at `[stall-watchdog] the main thread moved again after 25.9 s` with no
  error line and no crash handler's backtrace. The bridge's log shows the client connected (`client on port
  35623`), then the bench's teleport commands, and no error. walk_bench doesn't keep the client's exit code.
- **It happened again, so it isn't a person closing the window:** the cold start with the stubbed height include
  (section 7) joined after 202 s and its client exited 3 s later, the same way:
  - no crash event, no error line, no backtrace;
  - its logs also end at a 20.1 s freeze at `main _ready: after add-ons`.
- **Pattern:** both quits came right after a 20-26 s freeze from `main _ready: after add-ons` (a partly cold or a
  cold cache). The cold start that worked had the same freeze (20.4 s), so the freeze alone doesn't explain it.
  None of the 12 warm starts quit early.
- **What leaves exactly these logs:** a window-close request (`front_end.gd` `NOTIFICATION_WM_CLOSE_REQUEST` ->
  `_quit(true)`, which prints nothing) or a hard crash that Godot's handler didn't catch.
- **Next:** keep the client's exit code in walk_bench, and print a line on a close request.
- **Seen in every run, not the cause:** the bridge tries to send an 84,198-byte datagram (over UDP's 65,507-byte
  limit) 2-4 times a run, an `eprops` message (`helpers.send_udp error: Sendto failed: Error code 10040`). That
  message never arrives: worth its own fix (split it).

## 3. Walk runs (`walk_bench.py`, route `fast`, 84-85 s each, the normal angled camera at its default zoom)

| run | frames | frame p50 / p90 / p99 / max ms | main | render wait | rt lag | frames over 16.7 / 33 / 50 ms | stalls 100-300 / over 300 ms |
|---|---|---|---|---|---|---|---|
| cold (empty Godot cache) | 4289 | 18.1 / 26.8 / 51.0 / 512.9 | 16.3 / 23.4 / 37.7 / 107.3 | 0.5 / 5.7 / 22.2 / 478.5 | 0.0 / 5.5 / 20.8 / 478.5 | 2659 / 179 / 44 | 10 / 1 |
| warm, worker off | 4002 | 19.4 / 28.8 / 57.0 / 884.9 | 17.4 / 25.5 / 42.7 / 108.8 | 1.7 / 4.9 / 23.6 / 838.4 | 0.0 / 4.2 / 20.0 / 838.2 | 2851 / 229 / 60 | 8 / 1 |
| warm, `--build-walk-worker=on` | 4304 | 18.1 / 27.0 / 49.1 / 222.5 | 16.2 / 24.1 / 38.4 / 217.3 | 0.6 / 5.5 / 15.9 / 176.6 | 0.0 / 5.3 / 14.8 / 176.4 | 2629 / 193 / 41 | 4 / 0 |
| warm, worker off | 4270 | 18.6 / 26.7 / 49.4 / 199.1 | 16.2 / 24.1 / 39.6 / 72.3 | 1.1 / 6.5 / 15.1 / 177.9 | 0.1 / 6.3 / 14.9 / 178.9 | 2758 / 174 / 40 | 1 / 0 |
| warm, `--build-walk-worker=on` | 4225 | 18.3 / 26.9 / 54.1 / 175.4 | 16.1 / 23.9 / 39.2 / 167.2 | 0.8 / 6.9 / 23.4 / 86.2 | 0.0 / 6.7 / 22.1 / 86.2 | 2672 / 186 / 58 | 5 / 0 |

- **This PC walks at about 52-55 fps, bound by the main thread:** frame p50 18-19 ms with main 16-17 ms
  (`_process` p50 14.4-15.7 ms); about two frames in three are over 16.7 ms. The cold walk is no worse than the
  warm ones: the warm-up made every pipeline the walk needed but 4 (`pl_draw`).
- **Script time in frames over 33 ms** (warm, worker off, ms over the walk): World itself 1117-1435, before the
  scene's scripts (autoloads: the bridge's handling) 1106-1488, BeltItems 393-447, World 300-406, Decoratives
  273-396, InserterArms 336-394, Movers 284-382, Input ~250, Hud 163-256, Rockets up to 261. Bridge message handling
  is 5.8-8.3 s over an 84 s walk; by type: `slots` 1.8 s, `rb` 1.5, `ents` 1.2, `ih` 1.2, `mv` 1.2, `lod` 0.9.
- **Streaming on this PC:** 124-193 chunks drawn while walking, wanted-to-drawn p50 1.8-2.6 s, p99 7.9-10.5 s;
  41-71 chunks came within 2 chunks of the character still not drawn.
- **`--build-walk-worker=on`: keep it off by default** (the owner's rule, streaming no slower and p99 better, is
  not met):
  - **Frame time:** p99 on 49.1 / 54.1 ms vs off 57.0 / 49.4, frames over 33 ms 193 / 186 vs 229 / 174. That's
    noise between runs, not a gain.
  - **Main thread:** the jobs ran (165-180 walk jobs a walk), and the native walk on the main thread fell from
    654-658 ms to 405-448 ms. But the snapshot (153-170 ms) and merge (80-82 ms) on the main thread add it back:
    about 640-700 ms either way, and `w_build` 3.6 s on vs 3.4-3.5 s off.
  - **Streaming:** no faster. Wanted-to-drawn p50 on 2.6 / 1.9 s vs off 2.5 / 1.8 s, near-and-not-drawn 66 / 41
    vs 71 / 43.
  - **Why:** on 4 cores the job pool has 1 thread (clamp(cores - 4, 1, 6)), so the job shares the CPU with
    everything else.

## 4. The render-thread waits

- **Not pipeline compiles.** The probe's per-frame pipeline counters, within 2 frames of each long wait:
  - **Warm walk:** 12 waits over 50 ms, and 1 had a compile nearby (one specialisation pipeline, at the 838 ms
    wait).
  - **Cold walk:** 12 waits over 50 ms, and 3 had compiles nearby (`pl_surface` 4-13), the 478 ms wait at the
    walk's start among them.
  - **Zoomed-out stand:** no pipeline was compiled in the whole 75 s, and the waits still reached 108 ms.
  - **Caches cold or warm:** the walk's numbers are much the same either way, so pipeline compiles don't cause
    20-64 ms waits on this PC.
- **Not the GPU's frame either, at the long ones.** At the zoomed-out stand the spike log's render part gives the
  viewport's own CPU / GPU time for each slow frame:
  - **The longest:** 487 ms waiting for the renderer with the viewport at 8.0 ms render CPU / 38.4 ms GPU; 301 ms
    with 7.0 / 39.0; 258 ms with 10.1 / 38.3.
  - **So:** the render thread spends 200-440 ms on something that isn't drawing that frame, and isn't a pipeline.
  - **Likely suspects, not yet confirmed:** resource work the main thread queued (meshes, multimesh buffers and
    textures made or uploaded), or uploads waiting for the GPU to finish queued frames. A frame that waits for a
    GPU that is 30-38 ms behind pays several frames of GPU time.
  - **Next:** a render-thread profile (PIX or Tracy) of one of these frames.
- **The ordinary waits at a zoomed-out view are the GPU:** at the stand the render wait p50 is 18.6 ms with main
  12.9 ms and the GPU at 30.6 ms. The main thread waits because the frame is GPU-bound.

## 5. GPU at the zoomed-out view (the owner's kind of view)

The normal angled camera (yaw 45, pitch 50) at the furthest default zoom, 140 tiles (`--camera 45,50,140`),
standing on the bus. Godot's `--gpu-profile` gives the passes (medians over the run), and the spike log
(`--spike-log=20`) its render part.

| run | frame p50 / p90 / p99 / max ms | main | render wait | rt lag | over 16.7 / 33 / 50 ms | GPU p50 | view draws / prims | shadow draws / prims |
|---|---|---|---|---|---|---|---|---|
| stand, Distant Horizon 96 | 31.4 / 36.6 / 61.4 / 122.9 | 12.9 / 16.9 / 21.9 / 77.7 | 18.6 / 21.5 / 44.4 / 107.8 | 18.8 / 21.7 / 44.5 / 107.9 | 2322 / 716 / 62 | ~30.5 | 1979 / 8.5 M | 772 / 5.4 M |
| stand, Distant Horizon off | 31.3 / 35.8 / 56.9 / 109.3 | 11.9 / 15.3 / 20.1 / 42.1 | 19.5 / 22.1 / 42.5 / 94.9 | 19.8 / 22.2 / 42.6 / 95.0 | 2321 / 702 / 47 | ~30.5 | 1968 / 8.5 M | 771 / 5.4 M |

**The passes (stand, Distant Horizon 96, p50 / p99 ms):** Opaque 18.92 / 19.17; Depth pre-pass 4.13 / 4.43;
Transparent 2.02 / 2.04; Sun shadows 1.92 / 2.12; FSR 2 1.57 / 1.57; Motion vectors 1.01 / 2.69; Glow 0.40;
Tonemap 0.27; Copy screen 0.19; Canvas (UI) 0.08; Copy depth 0.05. Total about 30.5 ms.

- **Split by kind:**
  - **Main view:** opaque + pre-pass + transparent + motion, about 26 ms.
  - **Shadows:** about 3.1 ms (the pass 1.9 ms plus 1.2 ms of shadow sampling in the opaque pass).
  - **Upscaler:** FSR 2, 1.6 ms.
  - **Post:** glow, tonemap and copies, about 0.9 ms.
  - **Distant Horizon:** nothing measurable at this view. Same GPU, draws and primitives with it at 96 or off;
    main 1 ms lower without it.
- **In all: about 32 fps, GPU-bound.** The opaque pass alone is 19 ms. The view has 8.5 M primitives on a
  1536x864 render (0.8 of 1080p), more triangles than pixels.
- **Cost is geometry more than pixels:** FSR 2 at 0.5 render scale (a quarter of the pixels) only takes the
  opaque pass from 19.0 to 14.2 ms. About 13 ms of it doesn't scale with resolution.

### Settings and contents (`--probe-variants`, render thread safe, 3 s settle + 8 s measured each)

GPU p50 against the mean of `base` and `base again` (30.61 ms, the two 0.6 ms apart: drift).

| variant | GPU p50 ms | vs base | opaque | pre-pass | shadows | transparent | FSR 2 | frame p50 / p99 | render CPU | view draws / prims | shadow draws / prims |
|---|---|---|---|---|---|---|---|---|---|---|---|
| base | 30.89 | +0.29 | 19.00 | 4.09 | 1.91 | 2.04 | 1.58 | 33.0 / 64.4 | 8.23 | 1969 / 8.4 M | 772 / 5.4 M |
| shadows off | 27.46 | -3.14 | 17.76 | 4.07 | - | 2.02 | 1.57 | 28.4 / 48.9 | 7.17 | 1963 / 8.4 M | 0 / 0 |
| shadow distance 100 | 30.03 | -0.57 | 19.13 | 4.08 | 1.06 | 2.02 | 1.57 | 32.0 / 50.3 | 7.49 | 1964 / 8.4 M | 111 / 4.1 M |
| shadow 2 splits | 31.70 | +1.09 | 19.08 | 4.07 | 2.85 | 2.03 | 1.57 | 33.1 / 51.7 | 8.28 | 1966 / 8.4 M | 833 / 9.3 M |
| hard shadows | 31.91 | +1.30 | 19.96 | 4.08 | 1.91 | 2.04 | 1.57 | 39.5 / 63.8 | 10.56 | 1961 / 8.4 M | 766 / 5.4 M |
| shadow atlas 4096 | 30.95 | +0.34 | 19.12 | 4.10 | 1.91 | 2.04 | 1.57 | 31.6 / 55.0 | 8.06 | 1959 / 8.4 M | 766 / 5.4 M |
| far chunks no shadow (0 nodes) | 30.77 | +0.16 | 19.19 | 4.10 | 1.66 | 2.03 | 1.57 | 32.1 / 52.4 | 7.89 | 1958 / 8.4 M | 606 / 4.9 M |
| SSAO off (no SSAO pass under this look) | 30.86 | +0.25 | 19.16 | 4.08 | 1.91 | 2.02 | 1.58 | 32.8 / 70.3 | 8.47 | 1958 / 8.4 M | 766 / 5.4 M |
| FSR 2 at 0.5 | 24.58 | -6.03 | 14.24 | 4.04 | 1.92 | 1.09 | 1.20 | 30.7 / 62.1 | 8.09 | 1960 / 8.4 M | 767 / 5.4 M |
| FSR 2 at 0.67 | 28.31 | -2.30 | 17.13 | 4.08 | 1.91 | 1.59 | 1.40 | 30.2 / 54.5 | 8.12 | 1960 / 8.4 M | 767 / 5.4 M |
| FSR 2 at 1.0 | 35.59 | +4.99 | 22.44 | 4.13 | 1.91 | 2.87 | 1.91 | 36.9 / 63.7 | 8.21 | 1963 / 8.4 M | 767 / 5.4 M |
| render scale 0.75, bilinear | 27.57 | -3.04 | 18.68 | 4.05 | 1.91 | 1.81 | - | 29.2 / 54.6 | 8.00 | 1916 / 8.4 M | 768 / 5.4 M |
| LOD low | 23.27 | -7.34 | 12.76 | 3.36 | 1.51 | 2.00 | 1.57 | 25.3 / 40.4 | 6.12 | 1049 / 6.5 M | 467 / 4.8 M |
| decoratives off | 30.01 | -0.59 | 18.54 | 3.99 | 1.89 | 1.98 | 1.57 | 32.1 / 52.4 | 7.85 | 1804 / 8.2 M | 736 / 5.4 M |
| clouds off | 30.36 | -0.25 | 18.59 | 4.05 | 1.89 | 2.02 | 1.57 | 32.8 / 58.5 | 7.93 | 1898 / 8.3 M | 736 / 5.4 M |
| trees hidden (hid 0 nodes: not measured) | 30.38 | -0.23 | 18.65 | 4.04 | 1.89 | 2.01 | 1.57 | 31.6 / 54.7 | 7.89 | 1899 / 8.3 M | 736 / 5.4 M |
| terrain hidden | 28.81 | -1.80 | 17.28 | 3.99 | 1.89 | 2.01 | 1.53 | 31.0 / 62.4 | 7.94 | 1861 / 8.2 M | 736 / 5.4 M |
| belts hidden (attribution only) | 29.99 | -0.62 | 18.45 | 4.01 | 1.87 | 2.04 | 1.57 | 31.6 / 56.7 | 7.78 | 1841 / 8.2 M | 704 / 5.4 M |
| entities hidden (attribution only) | 19.23 | -11.38 | 8.82 | 2.92 | 1.66 | 2.12 | 1.56 | 22.6 / 55.5 | 5.20 | 606 / 5.6 M | 491 / 5.0 M |
| preset Low | 18.41 | -12.20 | 10.78 | 2.63 | 0.69 | 0.87 | 1.55 | 25.4 / 41.2 | 5.72 | 999 / 5.7 M | 57 / 2.9 M |
| preset Medium | 28.46 | -2.14 | 17.85 | 3.75 | 1.06 | 1.97 | 1.57 | 34.7 / 70.2 | 7.73 | 1916 / 8.0 M | 216 / 3.8 M |
| base again | 30.32 | -0.29 | 18.50 | 4.11 | 1.87 | 2.00 | 1.57 | 34.1 / 71.8 | 8.11 | 1980 / 8.5 M | 737 / 5.3 M |

### Anti-aliasing (native 1080p: FSR 1 at 1.0, SMAA, the same view)

| variant | GPU p50 ms | vs base (34.70) | opaque | AA pass | frame p50 / p99 |
|---|---|---|---|---|---|
| SMAA (base) | 34.71 | 0 | 22.97 | SMAA 0.79 | 35.2 / 68.3 |
| no screen-space AA | 33.81 | -0.89 | 22.94 | - | 34.6 / 52.6 |
| TAA on (with SMAA) | 45.50 | +10.80 | 33.10 | TAA 0.77, SMAA 0.75 | 45.9 / 70.1 |
| FSR 2 at 1.0 (replaces TAA/SMAA) | 35.86 | +1.16 | 22.67 | FSR 2 1.91, motion 0.81 | 36.5 / 53.4 |
| FSR 2 at 0.67 | 28.38 | -6.32 | 17.34 | FSR 2 1.39 | 30.1 / 52.7 |
| render scale 0.75, bilinear (SMAA) | 28.54 | -6.16 | 18.81 | SMAA 0.54 | 30.5 / 55.0 |

- **MSAA:** not measurable with the shipped look: under a look with its own passes MSAA becomes SMAA
  (`Settings.MSAA_UNDER_LOOK`).
- **TAA:** turning it on adds 10 ms to the opaque pass on this GPU, not only its own 0.8 ms pass.
- **The default (FSR 2 at 0.8):** 4.1 ms cheaper than native with SMAA.

### Merged materials (`merged_materials=true`, the same stand)

- **Draws unchanged:** 1979 view draws / 8.9 M prims (off: 1979 / 8.5 M).
- **GPU no better:** opaque 19.19 ms (off 18.92), pre-pass 4.31 (4.13).
- **Frames worse:** frame p50 / p99 / max 31.9 / 74.8 / 242.3 ms (off 31.4 / 61.4 / 122.9).
- **Not a fix on this PC.** The owner's lower view-draw count (837) is likely the Zenith pack's models, not
  material merging.

## 6. Top causes at the zoomed-out view, and fixes ranked by GPU ms saved

Base 30.6 ms GPU on this PC; about 32 fps, GPU-bound. Looks change only behind switches, kept close to Factorio
(which shows less detail zoomed out too).

1. **Entities' geometry in the main view (about 11 ms of the 19 ms opaque pass, and most of the 4.1 ms pre-pass).**
   With entities hidden the opaque pass falls to 8.8 ms and view draws from 1969 to 606.
   - **Fix: a zoom-driven LOD for entities**, the LOD tier stepping down past a zoom distance (e.g. 80-100 tiles).
     `LOD low` everywhere saves **7.3 ms** GPU (opaque 19.0 -> 12.8, pre-pass 4.1 -> 3.4, shadows 1.9 -> 1.5),
     plus 2.1 ms of render-thread CPU (draws 3000 -> 1800).
   - **Behind a switch:** at 140 tiles the low models are a few pixels each.
2. **Render resolution at far zoom (pixels: about 6 ms of the opaque pass at 0.8).**
   - **Fix: scale render resolution with zoom** past the same distance. FSR 2 at 0.67 saves **2.3 ms**; at 0.5,
     **6.0 ms**.
   - **Keep FSR 2 at or under 0.8 on this class of GPU:** FSR 2 at 1.0 costs +5.0 ms.
3. **Sun shadows: about 3.1 ms** (the pass 1.9 ms + 1.2 ms sampling).
   - **Fix: a shorter shadow reach when zoomed out.** Shadow distance 100 saves **0.6 ms**; Medium's shadows (the
     preset) about 1.0 ms of the pass; off saves 3.1 ms.
   - **Don't use 2 splits:** +1.1 ms.
4. **Terrain Elevation's vertex lift, when the add-on is on: 2.5 ms** (section 7; `package.py` bundles it on).
   - **Fix:** skip or simplify the lift past a zoom distance, or for draws whose ground is flat.
   - **Cold start:** its include is also about 20 s of a cold warm-up here.
5. **Terrain: 1.8 ms.** A cheaper far terrain material at far zoom: up to **1.8 ms**.
6. **Small, under 0.6 ms each:** decoratives (0.6 ms), clouds (0.25), SSAO (0: no pass in this look), the shadow
   atlas size (0), Distant Horizon at this view (0). Belts are 0.6 ms but are the last thing to cut.
7. **TAA:** +10.8 ms on this GPU. Don't recommend TAA on Pascal-class cards (the default FSR 2 doesn't use it).

**On the render-thread waits (the owner's spike log):**
- **Ordinary waits at a zoomed-out view:** the GPU's frame. Fixes 1-3 shorten them directly.
- **Long waits (100-490 ms):** neither pipelines nor GPU time. Next: a render-thread capture of one, to see which
  resource commands it runs (see 4).

## 7. Terrain Elevation (`te-rework-rd` Task 0)

**The add-on used:** this PC has no Terrain Elevation checkout, so the runs used `terrain-elevation_0.1.4.zip`, the
copy bundled in a saved 0.3.0 dev build here, unpacked to a scratch folder and passed through `ZENITH_ADDON_DIRS`.
The profile line read `... terrain-elevation 0.1.4`, and the client logged `addons: Terrain Elevation 0.1.4
started`. It may be older than the version the R&D has in mind.

### (1) The walk with Terrain Elevation on vs off (warm, the same settings as section 3)

| run | frame p50 / p90 / p99 / max ms | main | render wait | over 16.7 / 33 / 50 ms | stalls 100-300 / over 300 | `_process` p50 / p99 | draw calls p50 | primitives p50 |
|---|---|---|---|---|---|---|---|---|
| off (worker off, 1st) | 19.4 / 28.8 / 57.0 / 884.9 | 17.4 / 25.5 / 42.7 / 108.8 | 1.7 / 4.9 / 23.6 / 838.4 | 2851 / 229 / 60 | 8 / 1 | 15.66 / 38.68 | 716 | 2.60 M |
| off (worker off, 2nd) | 18.6 / 26.7 / 49.4 / 199.1 | 16.2 / 24.1 / 39.6 / 72.3 | 1.1 / 6.5 / 15.1 / 177.9 | 2758 / 174 / 40 | 1 / 0 | 14.42 / 36.45 | 757 | 2.89 M |
| **on**, 1st | 21.0 / 32.9 / 70.9 / 527.7 | 18.9 / 28.5 / 56.8 / 223.7 | 1.6 / 5.5 / 37.0 / 470.0 | 2860 / 350 / 101 | 15 / 4 | 17.08 / 46.60 | 771 | 2.91 M |
| **on**, 2nd | 19.7 / 30.7 / 63.3 / 271.0 | 17.8 / 27.1 / 52.6 / 152.9 | 0.7 / 6.0 / 28.7 / 238.3 | 2837 / 288 / 86 | 14 / 0 | 15.96 / 46.01 | 771 | 2.98 M |

- **On costs about 1.3-1.5 ms of main thread a frame at p50 and 10-14 ms at p99.**
  - **Slow frames:** about 1.5x as many frames over 33 ms (288-350 vs 174-229) and over 50 ms (86-101 vs 40-60);
    100-300 ms stalls 14-15 vs 1-8.
  - **Draws and primitives:** about the same (771 vs 716-757 draws, 2.9-3.0 M vs 2.6-2.9 M primitives).
  - **Script time in frames over 33 ms, on vs off:** Addons 377-443 ms vs 131-175 (the add-on's own work);
    Decoratives 536-669 vs 273-396; World itself 1754-2342 vs 1117-1435.
  - **Over the walk:** the far chunks' main-thread part (`w_far`) 5.5-5.6 s vs 4.9 s.
- **GPU at the zoomed-out view (section 5's stand), on: about +2.5 ms (30.5 -> 33.0 ms, +8%).**
  - **Passes, on vs off:** opaque 20.36 vs 18.92, pre-pass 4.75 vs 4.13, transparent 2.29 vs 2.02, shadows 2.18 vs
    1.92.
  - **Same scene:** 1998 / 8.5 M view draws / prims vs 1979 / 8.5 M.
  - **So it is the vertex lift's texel reads** in every lifted vertex of every pass.
  - **Frames:** frame p50 / p99 34.3 / 67.2 ms vs 31.4 / 61.4, frames over 33 ms 1373 vs 716 of about 2,200, main
    p50 13.3 vs 12.9 ms.

### (2) The shader warm-up with `ground_height.gdshaderinc` stubbed

Every function in the include returns a constant (heights 0, the normal straight up, the lifts the vertex unchanged)
with the same names and global uniforms. It was swapped in for one cold start only (an empty Godot cache) and
put back with `git checkout` straight after: never committed.

| cold start | shader warm-up line | freezes over 5 s | joined after |
|---|---|---|---|
| the include as it is | `81 items set up in 174107 ms (359 pipelines; worst frame 30720 ms, 22 over 250 ms)` | 198.3 s in 20 | 227 s |
| the include stubbed | `81 items set up in 154415 ms (358 pipelines; worst frame 28113 ms, 17 over 250 ms)` | 163.2 s in 14 | 202 s |

- **The height include is about 20 s (11%) of a cold warm-up on this 4-core PC:** 174 -> 154 s, the join 227 ->
  202 s. That is one cold start each, so the error is several seconds.
  - **Per shader:** the freezes land on different items run to run, so the share per shader can't be read from one
    pair.
  - **Why it's that large:** it is included by 20-odd shaders (`factorio_material.gdshaderinc`, decoratives, belts,
    billboards, far merges, far tree crowns, contact shading), and every variant of each carries its texel reads
    and loops.
- **`Terrain & far chunks` was not a freeze of 5 s or more in either cold start.** The ~26 s at that item was only
  in the half-cold start of section 1, so its share there can't be sized from these runs. In the stubbed run's
  logs the `main _ready: after add-ons` freeze was still 20.1 s (20.4 s in the other).
- **That stubbed start's client is the second one that quit right after joining** (section 2). Its warm-up
  numbers were already written.

## Not done or not shown

- **No exported build:** main-thread times are from the editor binary's debug GDScript, so they are higher than a
  player's.
- **No Zenith pack and no cinematic-camera add-on on this PC:** the built-in packs' models, which may differ from
  the pack's in triangles and draws. The owner's view had 837 view draws; this one 1969.
- **No DLSS on this GPU.**
- **One run per setting:** the variants are single 8 s windows, and `base` / `base again` drift 0.6 ms.
- **The long render waits** are not yet attributed to a command (needs a render-thread capture).
- **Cold vs warm at the zoomed-out view:** measured only through the walk (cold and warm). The zoomed-out runs were
  warm.
- **The bench's own scratch folders and run outputs are not committed** (summaries, probe dumps, spike logs).
