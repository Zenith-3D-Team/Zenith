# Ground surfaces plan (0.4.0): depth in the ground, brick and concrete on every planet

Draft for the owner. A plan only: nothing here is built yet. It follows the project bounds: Factorio's own tile
pictures stay the ground's look, read from the player's install at run time (nothing of Wube's committed), every
new effect sits behind a switch with today's ground kept (`--ground-depth=old`), and stylised changes that Factorio
doesn't have go in an add-on or a tile pack, not the core.

## The goal

1. **Depth in the ground.** The ground should read as a surface with relief, not a flat picture.
   - Stones stand out of the dirt, and sand lies in the hollows between them.
   - Cracks in basalt go down into the rock.
   - Ice has thickness, and snow lies in drifts.
   - A low sun shows all of this with real shadows.
2. **Brick and concrete on every surface.** Each built floor reads as what it is, on every planet:
   - **Stone path:** set bricks with mortar joints.
   - **Concrete:** slabs with sawn joints.
   - **Refined concrete:** polished, with fine seams.
   - **Hazard concrete:** worn paint on top of the concrete.
   - **The others:** landfill; foundation, the Space Age floor you can build on lava and water; the space
     platform's plates; Aquilo's frozen versions of all the floors; Gleba's artificial soils.
   - Every floor gets a kerb where it meets natural ground.

How I read "every surface": every floor tile, on every planet and on space platforms. If you meant something else
(for example, brick or concrete showing through the natural ground too), say so: that would be a departure from
Factorio and would go in an add-on.

## Where the ground is today

- **Shaders:** `client/shaders/terrain.gdshader` and `terrain_shore.gdshader`, with the shared code in
  `terrain_common.gdshaderinc`. Weather is in `weather_surface.gdshaderinc`.
- **What it draws:**
  - Factorio's own tile pictures (`terrain_textures.gd`, 64 px a tile, one texture array).
  - Ragged transitions between tile types.
  - A wet rim at the coast.
- **Depth today:**
  - The picture's brightness is used as a height (`relief_height` 0.03, floors get 0.4 of it). It only tilts the
    lighting; nothing actually rises.
  - Crevices are darkened (`crevice` 0.3).
  - Each tile has its own roughness and sheen (the `SURFACES` table).
- **Tile packs:** these can add normal, height and roughness maps per tile (`tiles/<name>-normal.png` and so on).
  Even with those, the height moves the picture by only one small step (`pbr_parallax` 0.025).
- **Level of detail Low:** turns the relief off.
- **Floor edges:** Factorio draws concrete and stone path with their own edge pictures (side, inner and outer
  corner, U and O pieces with masks). As far as I can see, Zenith instead uses its generic ragged spread. To confirm
  in step 0.
- **What's missing:**
  - Nothing has real depth.
  - Nothing casts a shadow inside the ground.
  - The edges between tile types don't take height into account.
  - Floors look like a slightly shinier picture on the dirt.

## The plan, in steps

Each step is its own branch and switch, tested in a window against real Factorio with before/after screenshots.
Steps 1 and 2 are the core of 0.4.0; steps 3 to 5 can come in later 0.4.x releases if time runs short.

### Step 0: R&D and a baseline (R&D, read-only, plus a measuring tool)

- **Screenshot tour:** a fixed camera at every tile type on every planet, plus space platforms. It is shot at noon
  and with a low sun, in angled view and in F6 Factorio view, so every later step is compared on the same pictures
  (`tools/ground_tour.py`, building on belt_truth's scratch server and window run).
- **Ground's GPU cost today:** per frame at 1080p and 4K, on the laptop and the second PC, with Godot's
  `--gpu-profile` stages.
- **Floor edges:** confirm how Factorio's edge pictures are used and whether Zenith draws them.
- **Plan check:** confirm the shader approach against Godot 4.7's limits (see "Risks").

### Step 1: Real depth in the shader (core)

- **Parallax occlusion mapping:** the ground's height is stepped through along the view (8 to 32 steps by angle and
  distance) instead of the one fixed shift. Stones then hide what is behind them, and holes look deep.
- **Self-shadowing:**
  - In the sun's direction, stones and kerbs cast short shadows on the ground near them.
  - This and parallax fade out with distance and are off on Distant Horizon and far chunks.
- **Height-aware transitions:** where two tile types meet, the higher material wins. Sand fills between Nauvis
  stones, ash fills basalt cracks, snow fills the hollows of rough ice. Today's noisy edge stays as the fallback.
- **Height for every tile:**
  - From the picture itself (a better brightness-to-height pass done once when the tile loads, cached on disk like
    the PBR maps today), with one setting table per material family.
  - A tile pack's own height map wins where there is one.
- **Graphics setting "Ground detail":**

  | Level | What it draws |
  |---|---|
  | Off | Flat |
  | Low | Today's relief |
  | Medium | Parallax |
  | High | Parallax + self-shadows |
  | Ultra | High + displacement near the camera (step 5) |

  Level of detail presets set it. `--ground-depth=old` brings back today's shader exactly.
- **Shader versions:** done with switches inside the shader, not new shader versions, so the 0.3.2 warm-up gains are
  kept. The ground's versions get registered in the warm-up list.

### Step 2: Brick and concrete floors (core)

- **Floor height from the picture:** a floor height map is worked out from Factorio's own floor picture at load,
  following its own joints. Nothing is invented on top of the picture:
  - **Stone path:** finds the mortar lines in the picture. Bricks get rounded edges, the mortar is set down, and a
    few bricks sit slightly proud or chipped (picked by a hash, the same every time).
  - **Concrete:** the slab seams sit a little down and the surface gets fine pitting. Roughness is high, with a
    little sheen.
  - **Refined concrete:** tight seams and lower roughness, so a low sun gives a soft sheen.
  - **Hazard concrete (both):** the stripes are paint on top, worn back at the edges and on the busy middle.
  - **Landfill:** packed earth with the faintest relief.
  - **Foundation:** heavy cast plates with deep joints.
  - **Space platform foundation:** riveted panels with seams.
  - **Aquilo's frozen floors:** the same floors with frost lying in the joints and pits.
  - **Gleba's artificial soils:** tilled, damp earth.
- **Floor edges as Factorio draws them:**
  - The concrete and stone-path edge pieces (side, corners, U, O) are used on the ground instead of the ragged
    spread.
  - Each edge gets a small kerb: the floor sits a few millimetres above the ground, with a bevelled lip that catches
    the light. It comes from the shader's height, so Off looks as today.
- **Every planet:**
  - The same floors appear on Nauvis, Vulcanus, Fulgora, Gleba, Aquilo and platforms.
  - Each planet's light and weather act on them: the existing wetness puts puddles in the joints first and dries
    them last; on Aquilo, snow settles in the joints.

### Step 3: Natural ground per planet (core, one branch per planet)

- **Material table:** one row per tile family, with height scale, crack depth, grain size, roughness and wetness.
  Nauvis is first, since it is the most seen.

  | Planet | Ground |
  |---|---|
  | Nauvis | Dirt clods and pebbles, sand ripples, rocky red desert. Grass tiles keep their flat picture under the 3D grass that is already drawn. |
  | Vulcanus | Basalt with deep cracks, soft ash, pumice holes. Cooled crust beside lava keeps a faint glow in its cracks. |
  | Fulgora | Dunes and dust. The ruins (paving, walls, conduit, machinery) get strong depth, since they are built surfaces. |
  | Gleba | Wet, glossy mud and blubber with soft relief. Lichen with crusty cracks. |
  | Aquilo | Smooth ice that looks deep and clear, rough ice in plates, snow in drifts with sparkle. Brash ice. |

### Step 4: Light and weather on the depth (core, small)

- **Wet ground:** water collects by height. Puddles fill hollows and joints first, and rain darkens high points last.
- **Snow and ash:** settle by height and slope (with Immersive Weather).
- **Shadow edges:** the sun's shadow edge follows the relief at a low sun.
- **Contact shading:** buildings' contact shading sits into the ground's hollows.

### Step 5: Real displacement near the camera (Ultra only)

- **What it does:**
  - A denser ground mesh in a ring round the camera (about 4x4 vertices a tile, within ~24 tiles) moved up by the
    same height maps.
  - Silhouettes are real: kerbs stand up at the screen's edge, and bricks show at a grazing view.
- **Cost:**
  - Godot 4.7 has no tessellation, so it is real vertices, built on Zenith's job pool.
  - It is costly, so it is off below Ultra and behind its own switch.
- **Fallback:** if it costs too much on the laptop, it moves to an add-on.

### Optional, outside the core (add-on or tile pack)

These are looks Factorio doesn't have, so they go in an add-on or a tile pack:
- Dirt and wear building up by busy belts and paths.
- Moss in brick joints.
- Cracked old concrete.
- Hand-made high-resolution PBR floor sets.

The core keeps Factorio's look. A "Zenith Ground" tile pack could ship such sets later through the existing tile
pack maps (`tiles/<name>-normal|height|roughness.png`).

## Performance budget

The ground covers most of the screen, so it has to stay cheap.

| Level | Budget (GPU, 1080p, laptop RTX 5060 at its normal power) |
|---|---|
| Medium | +0.6 ms at most |
| High | +1.0 ms at most |
| Ultra | +2.5 ms |

- **Cutoff:** past the distance where a tile is under ~6 px, parallax costs nothing.
- **Depth pre-pass:** the ground keeps its early depth test (no depth written from the pixel shader), so the 0.3.x
  depth pre-pass gain stays.
- **Measured** with `walk_bench` and the screenshot tour, A/B against `--ground-depth=old`, on the laptop and the
  second PC.

## Who does it (team flow)

| Step | Roles | Size |
|---|---|---|
| 0 | R&D (Fable, high effort: cross-cutting rendering design) + a tool task | 1 R&D, 1 coding |
| 1 | coding -> testing -> review | largest; split shader / height bake / settings |
| 2 | coding -> testing -> review | large; floors, then floor edges |
| 3 | one coding task per planet | 5 medium tasks, can run side by side after step 1 |
| 4 | coding -> testing | small |
| 5 | R&D first, then coding | medium-large, optional |

Testing is always in a window against real Factorio, with the screenshot tour before and after. Results are
reported as window or headless.

## Risks

- **Godot 4.7:**
  - No tessellation (hence step 5's mesh ring).
  - Parallax shadows need the sun's direction in the ground shader. This is available, but must be checked with
    the add-ons' sun changes.
- **Looks:** deriving height from the picture's brightness can put dark spots down that are only dark paint
  (hazard stripes, Fulgora's machinery). That is why each material family has its own settings, and a pack's
  height map wins.
- **Mods' tiles:** they get the generic family settings, with a pack override.
- **Shader warm-up:** new ground paths must not add shader versions; checked against the warm-up's count.
- **GPU-limited laptops:** the laptop's GPU is capped at 24 W today, so Medium has to be the default only if it
  stays inside budget there.

## Questions for the owner

1. Is "every surface" the floors on every planet (as planned above), or more?
2. Should floors stand slightly above the natural ground (a kerb), or stay perfectly flush as in Factorio?
3. Should Ultra's real displacement be in the core, or an add-on from the start?
4. Should a "Zenith Ground" tile pack with hand-made PBR floors be part of 0.4.0, or later?
