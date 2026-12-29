# Make your first Zenith model

A quick start: your own stone furnace in the game in about ten minutes. Everything else is in the [model pack standard](MODEL-PACK-STANDARD.md), and every name and size is in the [entity list](MODEL-PACK-ENTITIES.md).

You need [Zenith](https://github.com/Zenith-3D-Team/Zenith/releases), Factorio, and [Blender](https://www.blender.org/download/) 4.2 or newer. Any other program that exports glTF 2.0 works too ([notes](MODEL-PACK-STANDARD.md#other-programs)).

## 1. Make a pack

A pack is a folder in the `models` folder beside the Zenith program:

```text
models/
  my-pack/
    pack.json
    stone-furnace.glb      (you make this in step 3)
```

Put this in `pack.json`:

```json
{
  "name": "My pack",
  "author": "Your name",
  "licence": "CC-BY-4.0",
  "shading": "pbr"
}
```

## 2. Make the model

In a new Blender file:

1. Select the default cube. Press `N` and set its dimensions to **1.8 × 1.8 × 1.5 m** and its location to **0, 0, 0.75**. One metre is one tile, and a stone furnace is 2 × 2 tiles.
2. Press `Ctrl+A` and choose *All Transforms*.
3. Shape it as you like. Keep the bottom at height 0 and the middle over the origin. North is `+Y`. A furnace's mouth looks south, `-Y`, towards the player.
4. Give it a material: a *Principled BSDF* with a colour, or with pictures of 256, 512 or 1024 px.

Match Factorio's shape and colours, so players know the building at a glance. Look at the game for reference, but never copy its files into your pack: Zenith refuses such a pack.

## 3. Export it

*File > Export > glTF 2.0*, with these settings:

- *Format*: **glTF Binary (.glb)**
- *Transform*: **+Y Up**
- *Data > Mesh*: **Apply Modifiers**
- *Data > Compression*: **off**

Save it as `stone-furnace.glb` in your pack. The file name is Factorio's own name for the building, and that is how Zenith finds it. ([All settings, and a preset](MODEL-PACK-STANDARD.md#appendix-a-export-settings).)

## 4. See it

1. Start Zenith and open **Model packs**. *My pack* is under **Selected**, at the top. If it isn't, move it there.
2. Click your pack to see the model turning.
3. Load a game and build a stone furnace.

After you export again, move the pack to *Available* and back, or restart Zenith. While you work you can also start Zenith with your folder on top of all others:

```powershell
.\Zenith.exe -- --models="D:\my-pack" --models-first
```

## 5. Check it

With [Python](https://www.python.org/downloads/) 3.9 or newer, download `validate_pack.py`, `pack.schema.json` and `pack_entities.json` from [Zenith's `tools/models` folder](https://github.com/Zenith-3D-Team/Zenith/tree/main/tools/models) into one folder. Then:

```powershell
python validate_pack.py "D:\my-pack"
```

It names the file and the rule for everything it finds. *Meets Basic* means it will load and look right in size and place. Before you publish, aim for *Standard*: `--level standard`.

## When something is wrong

| You see | Do this |
|---|---|
| The old model, or none | Check the file name against the [entity list](MODEL-PACK-ENTITIES.md), and that your pack is at the top of *Selected*. Then run the check of step 5: the game skips a damaged file and says so only in its log (`[models] <pack>: <file> left out: ...`), and draws the next pack's model |
| The old model, for a lab, electric furnace, storage chest or active provider chest | These start with a choice of their own, which beats the order. Open the building in the game, press **Model** in its title bar, pick your pack and **Every one** |
| A huge or tiny model | 1 metre is 1 tile. Apply the scale, and export with a unit scale of 1 |
| It stands beside its place, or in the ground | Put the origin in the middle of the footprint, at height 0 |
| Holes, or you see the inside | Turn on *Face Orientation* in Blender and flip the red faces. Apply negative scales |
| Dull grey metal, or colours too dark | Add `"shading": "pbr"` to `pack.json` |
| Black patches in the light | The *Normal* socket has the colour picture in it |
| A solid model that sorts oddly | Unplug the *Alpha* socket and set it to 1 |
| A car's or train's animation runs too fast, or stops when it stops | It follows the distance driven. Set [`period` or `drive`](MODEL-PACK-STANDARD.md#86-vehicles-and-trains) |
| A robot's animation plays in *Model packs* but not in the game | Clips don't play on robots. Use [named parts](MODEL-PACK-STANDARD.md#82-named-parts) |
| It shines when it should be off | Take the picture out of the *Emission* socket |

## Go on

| You want | Read |
|---|---|
| Something to copy from | The [starter pack](https://github.com/Zenith-3D-Team/Zenith/tree/main/model-packs/starter): a furnace, an assembler with moving parts, a pipe set and an item, free to use (CC0) |
| Moving parts | [Section 8](MODEL-PACK-STANDARD.md#8-moving-parts): name an object `anim_spin_fan` and it turns while the machine works |
| Light, glass, special materials | [Section 7](MODEL-PACK-STANDARD.md#7-materials) |
| Belts, pipes, walls, items, ground, icons, sounds | [Section 9](MODEL-PACK-STANDARD.md#9-tilesets-and-variants) |
| Smoke and fire | [Section 10](MODEL-PACK-STANDARD.md#10-effects). Zenith makes them: don't model them |
| To publish | [Section 13](MODEL-PACK-STANDARD.md#13-packaging-and-publishing) |
| To give a model to Zenith itself | [CONTRIBUTING.md](https://github.com/Zenith-3D-Team/Zenith/blob/main/CONTRIBUTING.md) |
