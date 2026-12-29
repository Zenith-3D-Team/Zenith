# Zenith model pack standard

**Version 1.0**

How to make a model pack for Zenith: what goes in it, what every file and field means, and what Zenith does with it. Written for 3D artists and modders. You need no access to Zenith's code and no permission from anyone.

- New here? Make your first model with the [quick start](MODELLERS.md), then come back for the details.
- Looking for a name? [Model pack entities](MODEL-PACK-ENTITIES.md) lists every entity a pack can replace, with its size, pieces and triangle budget.
- Finished? Run the [validator](#33-the-validator). It names the file and the rule number for everything it finds.

## Contents

1. [Scope and words](#1-scope-and-words)
2. [The pack](#2-the-pack)
3. [Conformance levels and the validator](#3-conformance-levels-and-the-validator)
4. [pack.json](#4-packjson)
5. [Geometry](#5-geometry)
6. [Textures and UVs](#6-textures-and-uvs)
7. [Materials](#7-materials)
8. [Moving parts](#8-moving-parts)
9. [Tilesets and variants](#9-tilesets-and-variants)
10. [Effects](#10-effects)
11. [Fallback and load order](#11-fallback-and-load-order)
12. [Licence and credits](#12-licence-and-credits)
13. [Packaging and publishing](#13-packaging-and-publishing)
14. [Compatibility and changes](#14-compatibility-and-changes)
15. [Known gaps](#15-known-gaps)

Appendices: [A. Export settings](#appendix-a-export-settings) · [B. Change log](#appendix-b-change-log)

---

## 1. Scope and words

### 1.1 What a pack is

A model pack changes how Zenith draws Factorio. It is a folder or a zip of [glTF 2.0](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html) models named after Factorio's own entities, plus a `pack.json` that describes it. A pack is data only: it holds no scripts and no shaders, and it cannot change the game. Factorio decides what an entity does; the pack decides what it looks like.

### 1.2 Formats

| For | Format |
|---|---|
| Models | glTF 2.0 binary (`.glb`) |
| Materials | glTF metallic-roughness PBR |
| Pictures in models | PNG, JPEG or WebP, embedded |
| Pack description | JSON, with a [JSON Schema](https://github.com/Zenith-3D-Team/Zenith/blob/main/tools/models/pack.schema.json) (draft 2020-12) |
| Icons | PNG |
| Sounds | Ogg Vorbis |
| Pack version | `major.minor.patch` |
| Package | zip |

### 1.3 Words

**Must**, **should** and **may** have the meanings of [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119). Rules are numbered by section (`R5.4` is in section 5) and keep their number for good.

Each rule table has two short columns:

- **Level**: the lowest conformance level that needs the rule (section 3). *Advice* rules are *should* rules: breaking one never fails a pack.
- **Check**: `tool` when the validator checks it, `eye` when only you can.

*Entity*: anything Factorio places in the world. *Prototype name*: its internal name, such as `assembling-machine-1`. *Piece*: one model of an entity drawn from several, such as a belt's left curve. *Tile*: Factorio's unit of length, one metre.

### 1.4 The starter pack

[`model-packs/starter/`](https://github.com/Zenith-3D-Team/Zenith/tree/main/model-packs/starter) is a small pack that follows every rule here. Its models are CC0: copy them, change them, publish them.

| File | An example of |
|---|---|
| `pack.json` | The fields a published pack has |
| `stone-furnace.glb` | A building that stands still, with a fire that lights while it works |
| `assembling-machine-1.glb` | The three ways to move a part: a named node, a node bound in `pack.json`, and a glTF clip |
| `pipe*.glb`, `pipe-to-ground.glb` | A complete tileset |
| `items/iron-gear-wheel.glb` | An item for belts and inserters |

---

## 2. The pack

### 2.1 Layout

```text
my-pack/
├── pack.json                     the pack's description (section 4)
├── LICENSE.txt                   the licence text (section 12)
├── preview.png                   a picture of the pack (section 4.2)
├── stone-furnace.glb             a model: <prototype name>.glb
├── pipe-corner-up-right.glb      a piece: <prototype name>-<piece>.glb
├── items/
│   └── iron-plate.glb            an item on belts, on the ground and in inserters
├── icons/
│   └── iron-plate.png            an icon (section 9.11)
├── sounds/
│   └── base/sound/…              a sound (section 9.12)
├── tiles/
│   └── grass-1.png               a ground texture (section 9.9)
└── decoratives/
    └── green-bush-mini.glb       a small plant or stone (section 9.10)
```

Everything but the models is optional. You may sort models into folders of your own (`power/`, `logistics/`): Zenith looks in every folder and reads the file name only. Five folder names are taken: `items`, `icons`, `sounds`, `tiles` and `decoratives` have the meanings above. `items` works at any depth; the other four must be at the top, or one folder down.

| Rule | Level | What | Check |
|---|---|---|---|
| **R2.1** | Basic | A pack must hold at least one model, item, icon, sound, tile or decorative that Zenith reads. Zenith refuses an empty one | tool |
| **R2.2** | Basic | `pack.json` must be at the top of the pack, or in the single folder at its top | tool |
| **R2.3** | Advice | A model's name should be in [the entity list](MODEL-PACK-ENTITIES.md). Names of entities from Factorio mods also work (the wiki's *Internal name*; for a mod, the `name` in its prototype data): the validator asks, and stops when [`sizes`](#42-for-publishing) has the name | tool |
| **R2.4** | Standard | Two files of the same kind must not share a name. The one nearest the top wins, then `.glb` over `.gltf`; the others are never read | tool |
| **R2.5** | Basic | File names must be safe on every system: no `\ : * ? " < > \|`, no `..`, no dot or space at the end, no Windows device names (`con`, `aux`, `nul`…) | tool |
| **R2.6** | Standard | File names must be lower case, as Factorio's are | tool |
| **R2.7** | Basic | A pack must not hold programs, scripts or scenes (`.exe`, `.dll`, `.py`, `.gd`, `.tscn`…). Zenith never runs them, and pack lists refuse them | tool |
| **R2.8** | Basic | A pack must not hold a copy of any of Factorio's own files. Zenith compares packs with the player's install and refuses the whole pack over one copied file of 1 KB or more | tool, with `--factorio` |
| **R2.9** | Advice | Files Zenith never reads (`.blend`, `.fbx`, `.psd`, Substance files…) should stay out of the published pack | tool |

Limits: models are found up to 12 folders deep, sounds 8, tiles and decoratives 4. Folders whose name starts with a dot are skipped.

### 2.2 Names

The file name is the only link between your model and the game: `steel-chest.glb` is Factorio's `steel-chest`. Pieces add a suffix from the entity list. If your files must have other names, [`aliases`](#43-look-and-fit) translates them.

### 2.3 The pack's id

A published pack has an `id` in `pack.json`. It never changes, whatever you do to the name or version, and the published zip is `<id>.zip`. Lists and the launcher use it to tell your pack's updates from other packs.

---

## 3. Conformance levels and the validator

### 3.1 Levels

| Level | For | What it promises |
|---|---|---|
| **Basic** | Your own use, or work in progress. One model is enough | It loads, stands in the right place at the right size, and says who made it and under which licence |
| **Standard** | A pack you publish | Basic, and: it has an id, version, preview and licence text, stays within budget, and every tileset it touches is complete |
| **Complete** | A pack that replaces everything | Standard, and: it covers every entity of the base game. `Complete + Space Age` covers that set too |

Each level includes the ones before it. Say the level in your description if you like: "Zenith model pack standard 1.0, Standard level".

| Rule | Level | What | Check |
|---|---|---|---|
| **R3.1** | Complete | The pack must have a model of every entity in the *Base game* set, or of the entity it is drawn from | tool |
| **R3.2** | Space Age | The same for the *Space Age and Elevated Rails* set. This is the level *Complete + Space Age* | tool |

### 3.2 What the levels don't say

A level is about files, not taste. Good packs also match each other's scale and colour, and read well from Factorio's camera: seen from the south, 45° down.

### 3.3 The validator

You need Python 3.9 or newer and three files from [`tools/models/`](https://github.com/Zenith-3D-Team/Zenith/tree/main/tools/models), kept together: `validate_pack.py`, `pack.schema.json` and `pack_entities.json`. Nothing else to install.

```bash
python validate_pack.py my-pack
python validate_pack.py my-pack.zip --level standard
```

```text
error     stone-furnace.glb: R5.5 it is 192.00 x 192.00 tiles, the footprint is 2 x 2. Exported in centimetres? 1 unit is 1 tile
standard  pack.json: R4.6 add "id": a short name that never changes, such as "my-pack"
advice    pipe.glb: R6.5 a 2048 px picture on a model 1.0 tiles wide: 512 px is plenty

my-pack: below Basic (1 error, 1 to fix for Standard, 1 piece of advice)
2 models, 0 items. Base game: 2 of 109 entities. Space Age: 0 of 51.
```

The first word is what the finding costs: `error` fails Basic, `standard`, `complete` and `space-age` fail that level only, `advice` fails nothing. The exit code is 1 when the pack is below `--level` (Basic when you don't say). `--factorio <folder>` also compares the pack with your Factorio install (R2.8). `--json` prints the findings for other tools.

The validator can't see. Rules marked *eye* need a look in the game: turn on the pack, build the entity in all four directions, and look at it from the default camera and in the `F6` view.

---

## 4. pack.json

UTF-8 JSON, one object. Put this line first and editors such as VS Code complete and check the fields for you:

```json
"$schema": "https://raw.githubusercontent.com/Zenith-3D-Team/Zenith/main/tools/models/pack.schema.json"
```

A complete example for a published pack:

```json
{
  "id": "rusty-machines",
  "name": "Rusty Machines",
  "version": "1.2.0",
  "author": "Your name",
  "licence": "CC-BY-4.0",
  "summary": "Weathered smelters and assemblers",
  "description": "Hand-painted machines with heavy wear, for old factories.",
  "homepage": "https://example.com/rusty-machines",
  "zenith_min": "0.3.0",
  "standard": "1.0",
  "preview": ["preview.png"],
  "icon": "stone-furnace",
  "shading": "pbr"
}
```

| Rule | Level | What | Check |
|---|---|---|---|
| **R4.1** | Basic | `pack.json` must be valid JSON with one object at its top. Zenith ignores a broken file without a message | tool |
| **R4.2** | Basic | It must have `name`, `author` and `licence` | tool |
| **R4.3** | Basic | Every field must have the type and range given here. Zenith skips or limits a wrong value without a message | tool |
| **R4.4** | Advice | Fields not in this standard should not be there: usually a spelling mistake | tool |
| **R4.5** | Standard | It must have a `version` of three numbers: `1.2.0` | tool |
| **R4.6** | Standard | It must have an `id` of 2 to 64 characters: `a-z`, `0-9`, `-`, `_`, starting with a letter or digit. `zenith`, `default`, `cozy`, `grimindustrial` and `grim-industrial` are taken | tool |
| **R4.7** | Standard | It must have a `summary` or a `description` | tool |
| **R4.8** | Standard | It must have at least one `preview` picture: PNG, JPEG or WebP in the pack, at most 4 MB and 4096 px a side | tool |
| **R4.9** | Standard | Files named in `pack.json` must be in the pack | tool |
| **R4.10** | Standard | Names in `sizes` must be models in the pack | tool |

### 4.1 Who and what

| Field | Type | Default | Meaning |
|---|---|---|---|
| `name` | text | the folder or zip name | The pack's name on its card in *Model packs* |
| `short_name` | text | `name` | A shorter one for buttons |
| `version` | text | none | `major.minor.patch`: digits and dots only |
| `author` | text | none | Who made it |
| `licence` or `license` | text | none | The licence's name, best as an [SPDX id](https://spdx.org/licenses/) such as `CC-BY-4.0` |
| `credit` | text | none | One line shown on the card, such as `© Your name, CC BY 4.0` |
| `description` | text | none | A few sentences for the card |
| `icon` | name | the first model | The entity whose model is shown on the card |
| `icon_image` | path | none | A picture for the card instead: a PNG in the pack |

### 4.2 For publishing

These are for pack lists, the launcher and the validator, which read the same `pack.json`. Of them, Zenith's *Model packs* window shows only `homepage`: a button beside the pack's name that opens it in the browser.

| Field | Type | Meaning |
|---|---|---|
| `id` | text | The pack's permanent id (section 2.3) |
| `summary` | text, up to 120 characters | One line for a list |
| `homepage` | https address | The pack's page: your website, a Patreon, a repository or anything else. The launcher and Zenith show it at the top for the pack |
| `source` | https address | Where its source files are |
| `zenith_min`, `zenith_max` | version | The oldest and newest Zenith it works with. Leave `zenith_max` out unless you know it breaks |
| `standard` | text | The version of this standard it follows: `"1.0"` |
| `preview` | list of paths | Pictures in the pack. The first is the main one; 1920 × 1080 is a good size |
| `sizes` | model → two numbers | For a mod's entities: the footprint in tiles facing north, east-west first |

**Packs for a mod.** The validator knows the sizes of Factorio and Space Age only. Write down the size of everything the mod adds or makes another size: `"sizes": {"burner-generator": [3, 2], "wind-turbine-2": [2, 2]}`. Use the model's name, without patterns. The `-south` model and numbered variants follow it, and `-east` and `-west` ones with the two numbers swapped. Give the mod's own size (its `collision_box`, rounded up to whole tiles), not your model's. It changes only what the validator expects: in the game 1 unit is always 1 tile. An entity that isn't in the entity list may stand one tile over its size and have 40,000 triangles. The report lists every size it took from here.

### 4.3 Look and fit

| Field | Type | Default | Meaning |
|---|---|---|---|
| `shading` | `"pbr"` or `"factorio"` | `"factorio"` | `pbr` lights your materials as the file says: use it for textured models. `factorio` applies Zenith's own light balance, with much less shine on metal, and adds wear to materials without a picture |
| `shading_models` | names → `"pbr"` or `"factorio"` | `{}` | `shading` for some models: `{"transport-belt*": "factorio", "items/iron-plate": "pbr"}` |
| `tones` | names → one number or `[red, green, blue]`, 0.05 – 6 | `{}` | How much brighter (over 1) or darker a model is drawn than its file says, in linear light: `{"lab": 1.5, "cliff-*": [1.2, 1.1, 0.9]}`. For a model that is right but for its brightness; numbered variants have their plain model's. Measure it with the `shading` you ask for |
| `own_paint` | list of names | `[]` | Turrets a player's colour isn't laid on. Factorio tints every turret but the artillery turret |
| `belt_item_height` | number > 0 | the belt model's top | Height in tiles at which items lie on your belts |
| `belt_lane_offset` | 0.05 – 0.234 | 0.234 | How far each lane's middle is from the belt's middle |
| `ore_scatter` | true or false | true | Scatter numbered ore rocks over a tile (section 9.7) |
| `rocket_sink` | 0 – 64 | 15.5 | How far a raised rocket's base stays below the silo's deck. Set it in the pack that has `rocket-silo-rocket.glb` |
| `no_pipe_covers` | list of names | `[]` | Entities that get no pipe covers while your pack draws them: `["ship-loading-pump"]`. For a machine Factorio draws none on, whose model closes its own ends. Exact names, no `*` |
| `aliases` | name → name | `{}` | Your name for a model → Factorio's: `{"coal-ore": "coal"}`. Pieces follow: `coal-ore-1` becomes `coal-1` |
| `look` | text | none | Show the pack's content only with this Zenith look, such as `"cinematic-shaders/cinematic"` |
| `animations` | names → profile | `{}` | How parts move (section 8.4) |
| `tiles` | names → settings | `{}` | Ground textures (section 9.9) |
| `decoratives` | names → settings | `{}` | Small plants and stones (section 9.10) |

Where a field takes *names*, each key is an entity's name or a pattern with `*`. An exact name wins. In `shading_models` and `animations` the first pattern that fits is used, alone; in `tones` the longest. In `tiles` and `decoratives` every pattern that fits is applied, shortest first.

---

## 5. Geometry

### 5.1 Units, axes, origin and facing

- **1 unit is 1 tile.** A Factorio tile is a metre, so metres in Blender are right.
- **+Y is up, north is −Z, east is +X**, as glTF exporters write it. In Blender that means: north is **+Y**, east is +X, up is +Z, and the exporter's *+Y Up* option is on.
- **The origin is the middle of the footprint, on the ground.** A 2 × 2 building runs from −1 to +1.
- **The model faces north.** Zenith turns it for the other three directions. Entities that never turn (chests, furnaces, labs) have their front to the south, where the camera is.
- **Positions on this page are (x, y, z): east, height, south.** In Blender's own numbers that point is (x, −z, y).

Leave a small margin so neighbours stay apart: 0.05 tiles a side reads well. Belts, pipes, walls and rails run to the very edge, ±0.5, so lines join.

| Rule | Level | What | Check |
|---|---|---|---|
| **R5.1** | Basic | Each model must be a readable glTF 2.0 file, and what it says of itself must be true: its lists as long as they claim and inside the file, triangles with corners that are there, bones with weights, nodes in a tree, clip times in order, a clip's values as many as its times (and shapes) need. A file also holds at most 500 clips, 2,500 nodes, 2,500 parts of meshes and 16 pictures of 4096 × 4096 or as many pixels in others. Zenith checks this before it reads a model, and leaves a damaged one out | tool |
| **R5.2** | Standard | Models must be `.glb` with everything inside. `.gltf` loads, but Zenith can't prepare its pictures (section 6.1). A file a model keeps apart (a `.bin`, a PNG, JPEG, WebP or KTX2 picture) is read only from the model's own folder or one inside it | tool |
| **R5.3** | Basic | A model must not *require* a glTF extension Zenith can't read (section 7.5). Such a file doesn't load at all | tool |
| **R5.4** | Basic | A model must have triangles. Points, lines, strips and fans are not drawn | tool |
| **R5.5** | Basic | It must be the right size: between about a third and one and a half times its footprint. That is the entity list's, or for a mod the one in [`sizes`](#42-for-publishing) | tool |
| **R5.6** | Basic | It must stand at the origin, on the ground: within half a tile | tool |
| **R5.7** | Standard | It must fit its footprint: not over the edge by more than the entity list's tolerance, middle on the origin, lowest point at 0 | tool |
| **R5.8** | Basic | It must face the way section 5.1 says | eye |
| **R5.9** | Standard | It must stay within its triangle budget | tool |
| **R5.10** | Standard | No node may be mirrored (a negative scale). Zenith draws it inside out. In Blender: apply the scale, then recalculate the normals | tool |
| **R5.11** | Advice | Root nodes should not be turned or scaled: apply transforms before export | tool |
| **R5.12** | Standard | A file must hold one level of detail and no collision meshes. Everything in the file is drawn, all at once | tool |
| **R5.13** | Standard | Open ends and hollow shapes must have inside faces. Opaque faces are seen from the front only | eye |
| **R5.14** | Advice | Meshes should have normals | tool |

Trees, rocks and ores may go 0.2 tiles into the ground, for slopes.

### 5.2 Triangle budgets

The number for each entity is in the [entity list](MODEL-PACK-ENTITIES.md). In short:

| Kind | At most | Good to aim for |
|---|---:|---:|
| Items | 500 | 50 – 250 |
| Belts, pipes, walls, chests, inserters | 1,500 | 200 – 1,000 |
| Decoratives | 250 | 30 – 120 |
| Trees, rocks, ores | 3,000 | 300 – 1,500 |
| Machines, turrets | 10,000 – 16,000 | 2,000 – 8,000 |
| Rocket silo, refinery, reactor | 40,000 | 16,000 – 20,000 |

A factory shows thousands of belts and items and a few dozen reactors. Spend triangles in that order.

### 5.3 Levels of detail

Export one mesh. Zenith makes its own lighter levels when it loads the model: up to four, for meshes over 200 triangles. Models with a skin keep their full mesh at every distance, so keep those light. You can't supply levels of your own yet ([gap G1](#15-known-gaps)).

A tree can have a crown for far away. Name its one leaf material `leafcard-canopy-<anything>`, and put two things in that mesh: normal leaf cards with UVs from 0 to 1, and a closed low crown under 200 triangles with every UV at −1. Far away only the crown is drawn. A leaf material named `leafcard…` gets one made for it. Make the trunk and every branch a round tube of its own, with the same number of corners in each ring: Zenith thins such tubes by itself for shadows and far views.

### 5.4 Shadows

Every model casts and receives shadows. There is nothing to set: no shadow mesh, no baked shadow plane under the model. Zenith adds a soft contact shadow round the parts that touch the ground.

---

## 6. Textures and UVs

### 6.1 Pictures

| Map | Colour space | Channels |
|---|---|---|
| Base colour | sRGB | RGB, A for transparency |
| Metallic-roughness | linear | **G** roughness, **B** metal |
| Occlusion | linear | **R**. Share one picture with metallic-roughness (*ORM*) |
| Normal | linear | OpenGL, **+Y up** |
| Emission | sRGB | RGB |

Blender writes a base colour as linear values, much too dark in every glTF reader, when it is a 16-bit picture joined with a separate alpha picture. Save such a picture as 8-bit before the export; `tools/models/pack_srgb.py` repaired the seven of the Zenith pack.

| Rule | Level | What | Check |
|---|---|---|---|
| **R6.1** | Basic | Pictures must be PNG, JPEG or WebP. KTX2 goes through another reader, without Zenith's mipmaps and compression, and is untested; a model that uses a picture of any other kind is damaged (R5.1), and one that nothing uses, such as a DDS or AVIF beside a PNG, is left out | tool |
| **R6.2** | Standard | Pictures must be inside the `.glb` | tool |
| **R6.3** | Advice | Sides should be a power of two: 256, 512, 1024, 2048. Other sizes load, but look less clean at a distance | tool |
| **R6.4** | Standard | Sides must be at most 2048 px | tool |
| **R6.5** | Advice | Pictures should fit the model's size on screen (section 6.2) | tool |
| **R6.6** | Basic | A mesh with a picture must have UVs (`TEXCOORD_0`) | tool |
| **R6.7** | Standard | All maps must use the first UV set, without a texture transform. Zenith ignores `KHR_texture_transform`: bake offset, rotation and tiling into the UVs | tool |
| **R6.8** | Standard | The normal map must be a real one, not the base colour picture | tool |
| **R6.9** | Advice | Normal maps should be OpenGL (+Y). A DirectX map lights bumps from below: invert its green channel | eye |

### 6.2 Texel density

At Factorio's closest zoom a tile is 64 pixels of its sharpest sprites. **128 px per tile** is plenty, and 64 is fine for plain surfaces. In practice:

| Model | One picture of |
|---|---:|
| Item, belt, pipe, chest | 128 – 512 |
| 3 × 3 machine | 512 – 1024 |
| 5 × 5 and larger | 1024 – 2048 |

### 6.3 UVs

Pictures repeat outside 0–1, so you may tile them in the UVs. Keep 4 px between islands, or colours bleed at a distance. Clamp and mirror wrap modes are ignored. A second UV set is read only for Zenith's own baked shading (section 7.4).

### 6.4 Sharp or smooth

Zenith follows the picture's *magnification filter* for base colour and metallic-roughness. *Linear* is smooth and is compressed on the graphics card. *Closest* (`NEAREST`) keeps hard pixels for hand-painted art, uncompressed. This holds for buildings, items, the character, its tools and its guns. A normal map stays smooth. Both are mipmapped, so nothing flickers far off.

### 6.5 Sharing

Pictures with the same bytes are kept in memory once, across all your models. One sheet for a whole family of small models is the cheapest pack you can make: the starter pack does this.

---

## 7. Materials

### 7.1 What is read

glTF metallic-roughness: base colour factor and picture, metal and roughness factors and picture, normal map and its scale, occlusion picture, emission factor and picture, `KHR_materials_emissive_strength`, alpha mode and cutoff, and *double sided*. The occlusion *strength* is not read: bake it into the picture.

With `"shading": "pbr"` the result is close to a normal glTF viewer. Under `"factorio"` metal looks duller on purpose and the top faces brighter.

| Rule | Level | What | Check |
|---|---|---|---|
| **R7.1** | Standard | Materials must be metallic-roughness, not specular-glossiness | tool |
| **R7.2** | Advice | Effects Zenith ignores should be left out or baked (section 7.5) | tool |
| **R7.3** | Standard | Use *Blend* only for things you see through. On a solid surface it sorts badly and loses shadows | tool |
| **R7.4** | Standard | Only what gives light may have emission. Leave the socket empty elsewhere | eye |
| **R7.5** | Advice | No vertex colours together with a second UV set, unless you mean section 7.4 | tool |

### 7.2 Transparency

| Mode | Use it for | How it is drawn |
|---|---|---|
| Opaque | Everything solid | Front faces only |
| Mask (alpha clip) | Grilles, fences, leaves, notched belts. Cutoff 0.5 | Both sides, with cut-out shadows. In a `pbr` pack a single-sided material shows its front only |
| Blend | Glass, at 0.5 – 0.7 alpha, and fading light | Front faces only, after everything solid |

Zenith repairs common mistakes: a *Blend* material whose picture is fully opaque becomes *Opaque*, and one that is at least 95 % opaque becomes *Mask*.

### 7.3 Emission and working glow

**An emissive material is lit only while the machine works.** When the machine stops, the light fades out in about 1.5 s and leaves the base colour, lit by the sun like any other. So paint a cold fire or a dark lamp in the base colour, and the light in the emission. With the light's colour in both, an idle lamp looks dimmed, not off.

- Entities without a working state (chests, poles, walls) glow all the time.
- A material with `fire`, `flame` or `molten` in its name flickers.
- An emission factor of 0, or an all-black emission picture, counts as no emission.
- `KHR_materials_emissive_strength` makes it brighter. 1 – 5 is usual.

Some lights have a look of their own. Put the mesh under a node named `anim_glow_<style>`: `fire`, `lab`, `heatex`, `chem_lamp`, `biochamber`, `biolab`, `cryo_gauge`, `plasma`, `plume`, `cockpit` or `panel`. `anim_glow` alone is a plain working light. These nodes don't move.

### 7.4 Special names

| Material name | What it does |
|---|---|
| contains `belt_surface` | Scrolls along the belt (section 9.1) |
| `tier_paint` | The part that changes colour when Zenith makes a faster belt from your yellow one (section 9.1) |
| ends in `_ore` | Matt ore, darker in rain (`pbr` packs) |
| `leafcard…` | A leaf card, which moves in the wind (section 5.3) |
| `cliff-…` | A cliff's rock, which hills seat in their terrace. What of it lies deeper than 0.5 tiles below the ground is lifted to the level of the high ground behind the face, as a shelf: end the base above that (section 9.6) |

**Vertex colours** are ignored, so vertex painting left over in Blender does no harm. The exception is a mesh that also has a second UV set: there RGB tints the model and A darkens it, which is how Zenith's own tools bake shading. Use an occlusion picture instead.

### 7.5 glTF extensions

*Used* is fine anywhere. *Ignored* loads and has no effect. *Refused* applies when the file lists it in `extensionsRequired`: the whole model then fails to load and the next pack's is drawn. Any extension not in this table is refused when required and ignored when not.

| Extension | Zenith |
|---|---|
| `KHR_materials_emissive_strength` | Used |
| `EXT_texture_webp` | Used |
| `KHR_node_visibility` | Loads; don't rely on it |
| `KHR_texture_transform` | Ignored |
| `KHR_materials_unlit` | Ignored: the material is lit |
| `KHR_lights_punctual` | Ignored: a model can't bring lights |
| `KHR_animation_pointer` | Loads; only moving, turning and scaling objects is shown. A pointer at something else that is there, such as a camera or a light, is left out; one at a node, material or other thing that isn't there makes the file damaged (R5.1) |
| `KHR_materials_pbrSpecularGlossiness` | Converted, roughly, for each material anew: the file is damaged (R5.1) when the pictures of all that name both have more pixels than two of 4096 × 4096, where one that names a single picture counts a 64th of it and each picture named counts as at least 131,072 pixels, so all of them name at most 256. Don't use it (R7.1) |
| `KHR_texture_basisu` (KTX2) | Not tested; use WebP (R6.1) |
| `KHR_materials_clearcoat`, `_transmission`, `_sheen`, `_ior`, `_specular`, `_volume`, `_anisotropy`, `_iridescence` | Ignored when optional, refused when required |
| `KHR_draco_mesh_compression` | **Refused** |
| `EXT_meshopt_compression` | **Refused** |
| `KHR_mesh_quantization` | **Refused** |
| `OMI_physics_body`, `OMI_physics_shape`, `OMI_collider` | **Refused**, required or not |
| `MSFT_texture_dds`, `EXT_texture_avif` | Ignored beside a PNG, JPEG or WebP; **refused** when required |

Mesh compression makes smaller downloads but the zip already does that. Turn off *Compression* in the exporter.

---

## 8. Moving parts

### 8.1 Two ways

| | Named parts | A clip |
|---|---|---|
| What it is | A separate object with a name Zenith knows, such as `anim_spin_fan`, or a name you bind in `pack.json` | A normal glTF animation: objects or bones |
| Good for | Fans, gears, drills, wheels, doors, turrets | Presses, arms, anything with several joints |
| Speed | From Zenith, and from `pack.json` | The clip's own length |
| Follows the game | Yes: turrets aim, wheels roll with the speed, doors open for robots | Plays while the machine works, or as the vehicle drives |
| On vehicles and trains | Yes | Yes, by the distance driven or by the clock ([8.6](#86-vehicles-and-trains)) |
| On robots | Yes | **No**: it stands still |

Use both in one model if you like. Both start and stop gently with the machine: up to speed in about a second, and coasting to a stop in about three. They stay where they stop, so a clip can stand still in the middle of its stroke.

*While it works* needs an entity with a working state: assemblers, furnaces, drills, labs, boilers, engines and turbines, reactors, radars, silos, pumps, beacons, agricultural towers, asteroid collectors, thrusters, lamps, signals, accumulators, power switches and splitters. Parts of other entities stand still unless you set [`always`](#84-profiles-in-packjson).

| Rule | Level | What | Check |
|---|---|---|---|
| **R8.1** | Standard | Every `anim_` name must be one from sections 8.2 – 8.12, start with `anim_spin_`, or have an entry in `pack.json`. Any other spins round its Y axis too, which is rarely what you meant. The strokes of the parts in Zenith's own models (the entity list's *Moves* column) are there for you too | tool |
| **R8.2** | Standard | A part's origin must be on the axle it turns about | tool, when it is far off |
| **R8.3** | Standard | A named part must not be inside another. It moves with the outer part and its own name is ignored | tool |
| **R8.4** | Basic | When two actions move the same object, `pack.json` must pick with `clip` or `clips`. Otherwise nothing moves | tool |
| **R8.5** | Standard | At most four bones per vertex. A mesh with more stands still | tool |
| **R8.6** | Standard | A clip must be from 0.05 to 136 seconds long | tool |
| **R8.7** | Advice | A looping clip should end as it begins | tool |
| **R8.8** | Standard | No shape keys (morph targets): they are ignored | tool |
| **R8.9** | Standard | Models, objects and clips named in `animations` must exist | tool |
| **R8.13** | Standard | No clip on a robot: it stands still in the game (section 8.6) | tool |
| **R8.14** | Advice | An `anim_spin_` name shouldn't be a letter away from one Zenith knows | tool |

### 8.2 Named parts

Put the object's **origin on its axle** and its axes straight. Zenith turns it about the object's own axis, clockwise seen from above (about X: seen from the east; about Z: seen from the south). Endings like `.001`, `_2` or `2` are dropped, so `anim_spin_fan.001` is a second fan, with its own origin.

| Name | Moves | When |
|---|---|---|
| `anim_spin_drill`, `_arms`, `_rotor`, `_fan`, `_gear`, `_crane`… | Turns about **Y** | While it works |
| `anim_spin_flywheel` | Turns about **X** (`anim_spin_flywheel_ns`: **Z**) | While it works |
| `anim_spin_crank` | Turns about **Z** | While it works |
| `anim_rock_beam` | Rocks 0.2 rad each way about **Z**, in step with the crank | While it works |
| `anim_bob_a`, `anim_bob_b` | Up and down in turn | Pumps and offshore pumps, while they work |
| `anim_upright_…` | As the rest of the name says, but always faces north | |
| `anim_switch` | Slides over in 0.5 s | Power switch, when on |
| `anim_door_n`, `anim_door_s` | Slide open | Roboport, when a robot is within 3 tiles |
| `anim_hatch_e`, `anim_hatch_w` | Slide open | When a robot is within 1.2 tiles |
| `anim_gate_door` | Slides down, in 0.25 s | Gate, when it opens |
| `anim_lit_green`, `_yellow`, `_red`, `_blue` | Shown | Signals: the state with that colour |
| `anim_lit_charge`, `_discharge` | Shown | Accumulators, charging or discharging |
| `anim_lit_strike` | Shown | Lightning rods and collectors, when struck |
| `anim_glow…` | Doesn't move: it gives light (section 7.3) | While it works |
| `anim_spin_<your name>` | Turns about **Y** at half a turn a second | While it works |

Speeds in turns a second: drill 0.45, arms 0.3, flywheel 1.6, crank 0.75, radar 0.6, crane 0.04, gear 0.94, others 0.5. Change them in `pack.json`.

### 8.3 Clips

Animate objects, or bones with a skinned mesh, or both, and export the actions with the model.

- All the actions in the file play together, as one loop as long as the longest. Two actions that move the same thing clash: pick one (R8.4).
- Zenith samples the clip at 30 – 60 frames a second, up to 4,096 frames. Keep spinning things under 5 turns a second, and end each loop on a whole turn.
- A bone that turns more than 30° between two frames jumps instead of blending.
- *Linear* and *Step* keys are read. *Bezier* keys (`CUBICSPLINE`) are read as straight lines: tick *Always sample animations*.
- Key the **resting rotation** of every animated object that isn't a bone, or it snaps to its unturned pose.
- One skin per file. Bones that never move cost nothing.
- The first moment is also the still picture: the Model packs window and pictures of your pack show a model as it stands when its clips begin. Make that a whole, natural pose.

Some entities play their clip by the game's state instead of in a loop:

| Entity | Clip |
|---|---|
| Belts and loaders | Always runs. So do objects named `Roller…` on splitters |
| `gate` | Start = closed, end = open |
| `gun-turret` | See section 8.5 |
| Mining drills | Loops while working. Dust puffs follow the lowest bone's plunge |
| Cars, tanks and trains | Runs with the distance driven: see section 8.6 |
| Spidertrons and cargo pods | Always runs, by the clock: see section 8.6 |

### 8.4 Profiles in pack.json

`animations` changes how parts move without touching the model. The key is a model's name or a pattern; one profile is used per model.

```json
{
  "animations": {
    "assembling-machine-1": {
      "nodes": { "Pinion": "spin_pinion", "Press": "press" },
      "parts": {
        "spin_gear": { "period": 3.5 },
        "spin_pinion": { "mode": "spin", "axis": [0, 1, 0], "period": 1.5, "speed": -1 },
        "press": { "mode": "cycle", "wave": "out", "slide": [0, -0.26, 0], "period": 1.6 }
      }
    }
  }
}
```

- `nodes` gives your own objects a part name, so you needn't rename anything: *object in the file* → *part*. Names are case-sensitive.
- `parts` says how each part moves. The most exact name wins: `gear.001`, then `gear`, then `gear*`.
- `clip` (one name) or `clips` (a list) choose which actions play. If one of them isn't in the file, all actions are used.
- `spin` turns clockwise, seen from the end the `axis` points to. A `cycle` with a positive `angle` goes the other way.
- `axis` and `slide` are in the object's own axes, written as in the file: x east, **y up**, z south. When its rotation is applied, down is `[0, -1, 0]`, whatever Blender's Z says.
- Lengths are tiles, times seconds, angles radians, `phase` turns. A value outside its range is skipped, and the default is used.

**Part settings**

| Field | Values | Meaning |
|---|---|---|
| `mode` | `default`, `spin`, `cycle`, `hatch`, `baked`, `still` | `spin` turns, `cycle` repeats a stroke, `hatch` opens and closes by the game's state, `baked` plays the clip, `still` stands |
| `enabled` | true, false | `false` is the same as `still` |
| `axis` | 3 numbers | The axis to turn about, through the part's own origin. Without it: the name's (section 8.2), else Y |
| `pivot` | 3 numbers, ±256 | Another origin, in the model's space |
| `slide` | 3 numbers, ±256 | How far and which way it slides. With a `slide` it doesn't turn |
| `angle` | ±100.5 | How far it turns in a `cycle` or when open. In a `cycle` without it: 1, or a full turn with the wave `spin` |
| `period` | 0.01 – 3600 | Seconds a cycle. Without it: 1 for a `cycle`, the name's speed (section 8.2) for a `spin` |
| `speed` | −64 – 64 | Multiplies the rate. Negative runs backwards |
| `phase` | −100 – 100 | Where in the cycle it starts, in turns |
| `wave` | `out`, `swing`, `spin` | `out` goes there and back, `swing` goes to both sides, `spin` runs evenly. Without it: `out` |
| `always` | true, false | Moves whether the entity works or not |
| `scatter` | true, false | Each building starts at its own moment. Keep it off for gears that mesh |
| `upright` | true, false | Always faces north |
| `flicker` | true, false | Its light flickers |
| `drive` | `distance`, `clock` | What runs a clip on a vehicle (section 8.6) |
| `time` | 0.01 – 3600 | Seconds to open fully |
| `open` | 0 – 8 | How far it opens: 1 is the full `slide` or `angle` |
| `types`, `reach` | names, 0.01 – 32 | For a `hatch` that opens for things nearby: which entity types, and how close |

For gears that mesh, use the same `period` and set `speed` by the teeth: a 14-tooth gear at 1 turns a 6-tooth pinion at −14/6. Turn one of them half a tooth in the model. For linkages with several joints use a clip: separate strokes can't keep a rod the same length.

**Other settings in a profile**

| Group | Fields (range) |
|---|---|
| `belt` | `speed` (−16 – 16) scales the scrolling; `chevron_period` (0.01 – 64) the arrow spacing |
| `arm` | `close_scale`, `grip_scale` (0 – 2): how far an inserter's hand closes, empty and full |
| `robot` | `bob` (0 – 1), `bob_rate` (0 – 16), `grip` (0 – π) |
| `gait` | Creatures: `stride` (0.05 – 64 tiles a step cycle), `idle_rate` (0 – 16), `swing`, `lift` (0 – 2) |
| `walker` | Spidertrons and pentapods: `bob_idle`, `bob_walk` (0 – 1), `bob_rate` (0 – 16), `knee_at` (0.05 – 0.95), `step_size` (0.05 – 12) |
| `chassis` | Cars and tanks: `pitch`, `roll`, `heave` (0 – 3) |
| `pod` | Cargo pod: `open_height` (0 – 500), `open_time` (0.01 – 60), `antenna_rise` (0 – 8), `antenna_fraction` (0.01 – 0.99), `panel_angle` (±π), `thrust_speed` (0 – 64) |
| `launch` | Rocket silo: section 8.11 |
| `actions` | Character: section 8.9 |

To compare with Zenith's own motion, start the client with `-- --pack-animations=off`.

### 8.5 Turrets

| Part | Origin | Moves |
|---|---|---|
| `anim_turret_head` | On the ring's middle, barrels north | Turns to aim |
| `anim_turret_barrel`, `anim_turret_coax` | On the same axis as the head | Turn with it and recoil |

A folding gun turret is one skinned model with one clip: from 0 to *ready* it unfolds, from *ready* to *end* it fires. Give the two times in the glTF's top-level `extras` (scene custom properties in Blender): `"zenith_action_seconds": [1.0, 1.1]`. Name the turning bone `Rotation_Plate`; everything below it aims. A bone `Muzzle_Flash` is hidden except while firing, and marks where shots start. A `Gun_Turret_Mask.webp` beside the model colours it for the player: white takes the colour, black doesn't.

### 8.6 Vehicles and trains

Each wheel is its own object with its **origin on its axle**. `.001` copies are fine. Its radius is taken from its height.

| Part | Origin | Moves |
|---|---|---|
| `anim_wheel_front` | On the axle, in the wheel's middle | Rolls about X with the speed, and steers |
| `anim_wheel_rear` | On the axle | Rolls about X |
| `anim_wheel_rail` | On the axle | Rolls about X: locomotives and wagons |
| `anim_wheel_track` | On the axle | A tank's road wheels, each side at its own speed |
| `anim_door_wagon_w`, `anim_door_wagon_e` | On the shoulder, where the open door ends up | A cargo wagon's left and right doors, seen facing north: open while the train waits at a station |
| `anim_steer_front` | On the steering pivot | Steers without rolling: forks, hubs, mudguards |
| `anim_engine_fan` | On the shaft | Turns about Z, faster with the engine |
| `anim_tread_l`, `anim_tread_r` | Anywhere | A tank's tracks |
| `anim_headlight` | On the lamp | Lit at night |
| `anim_turret_head`, `anim_turret_barrel`, `anim_turret_coax` | On the turret ring's axis | Aim |
| `anim_heli_rotor`, `anim_heli_tail` | On the shaft | The mod HelicopterRevival's helicopters (`heli-entity-_-`): the main rotor turns about Y, the tail rotor about X, as fast as the mod turns its own |

Other `anim_wheel_` names turn about the wrong axis: use these. Any other named part on a vehicle moves only with an entry in `pack.json`, by the clock. To follow the driving, use a clip.

**Wagon doors.** Only `cargo-wagon` and `infinity-cargo-wagon` have doors in Factorio. Each side has one door: half the roof and the slope under it, for the whole length. To add them to your wagon:

1. Cut the two doors out of the body, as `anim_door_wagon_w` (west, x below 0) and `anim_door_wagon_e` (east). Doors for each bay are fine too: `anim_door_wagon_w.001`, `.002`.
2. Give the body an inside: a dark floor, dark walls and a bar along each shoulder (the edge between roof and slope), because you look into it when the doors are open.
3. Put each door's **origin on its shoulder**, at x and height of that edge.

Without settings a door **folds up** across the wagon towards its origin in one second, as Factorio's pictures show it: it opens from the middle of the roof and from the foot of the slope. To slide or turn it instead, say so in `pack.json`; `time` and `open` work too:

```json
{ "animations": { "cargo-wagon": { "parts": {
  "door_wagon_w": { "mode": "hatch", "slide": [-0.3, -0.6, 0], "time": 1 },
  "door_wagon_e": { "mode": "hatch", "axis": [0, 0, 1], "angle": -1.6 }
} } } }
```

Every wagon part has the wagon's own axes: x east, y up, z south. A wagon without these parts looks as before. The *Model packs* preview shows folding doors shut; doors with a `slide` or `angle` play there.

**Clips.** A glTF clip plays on cars, tanks, trains, spidertrons and cargo pods. In `pack.json` it is the part `baked`.

- On cars, tanks and trains it runs with the **distance driven**: it stops when the vehicle stops and runs backwards in reverse. At 3 tiles a second it has the speed you gave it, as in the *Model packs* preview. So a clip of 1 second repeats every 3 tiles, and one with a `period` of 4 every 12.
- Vehicles drive much faster than 3 tiles a second. Give the clip a long way per loop, or it becomes a blur.
- On spidertrons and cargo pods it runs by the **clock**, all the time.
- `"drive": "clock"` or `"drive": "distance"` picks the other one. `speed`, `period`, `phase` and `mode: "still"` work as in section 8.4.
- What the clip moves leans with a car's or tank's body.
- **Wheels, `anim_steer_front` and the tracks of the table above keep rolling and steering** when the clip moves them too, or something they hang from. They ignore what the clip does to them.
- Don't key any other part of that table: the clip takes it, and a turret no longer aims, a fan no longer follows the engine, a headlight no longer lights.
- On robots a clip stands still ([gap G13](#15-known-gaps)).

```json
{ "animations": {
  "car": { "parts": { "baked": { "period": 4 } } },
  "locomotive": { "parts": { "baked": { "drive": "clock" } } }
} }
```

**Suspension.** Zenith already leans a car's or tank's body when it speeds up, brakes and turns, and shakes it a little as it drives, while the wheels stay on the ground. So keep wheels and hubs in the parts above, and the rest in the body. A clip can add springs and arms that work as it drives, but it repeats the same way every loop and doesn't feel the ground. Set how much the body moves with `chassis` (1 is Zenith's own, 0 is stiff):

```json
{ "animations": { "car": { "chassis": { "pitch": 1.5, "roll": 1.5, "heave": 2 } } } }
```

### 8.7 Inserters

An inserter has no clip. Zenith bends its arm to where the game says the hand is. There are two ways to make one.

**A rigged arm**: one skinned mesh with one material. The bones, whatever their case, spaces or underscores:

| Bone | Needed | |
|---|---|---|
| `Lower Arm` | yes | From the shoulder to the elbow. Its parent is the turntable |
| `Upper Arm` | yes | From the elbow to the wrist |
| `Pincer1`, `Pincer2`… | yes | The fingers. Zenith closes them on the item |

**Separate parts**: `inserter.glb` is the base, and `inserter-arm-<kind>-upper.glb`, `-hand-open.glb` and `-hand-closed.glb` are the arm, drawn along −Z from their joint. The kinds are `basic`, `long`, `bulk` and `stack`. Upper arm and hand are this long in tiles: basic 0.792 and 0.604, long 1.152 and 0.964, bulk 0.792 and 0.504, stack 0.792 and 0.584. `inserter`, `burner-inserter` and `fast-inserter` use `basic`; the others the kind in their name.

| Rule | Level | What | Check |
|---|---|---|---|
| **R8.10** | Basic | A skinned inserter must have the bones above. Without them its arm doesn't move | tool |
| **R8.11** | Standard | A rigged inserter must be one mesh with one material: only the first is cut into an arm | tool |
| **R8.15** | Advice | An inserter without a rigged arm should bring all three arm parts of its kind, or its arm comes from another pack | tool |

### 8.8 Walkers

`spidertron` and the pentapods have `anim_leg_upper` (origin on the hip), `anim_leg_lower` (origin on the knee) and `anim_torso`. Model each of the two leg pieces once: Zenith draws all the legs, and puts the feet where the game says.

### 8.9 The character

`character.glb` is a skinned mesh with these clips. Loops: `Idle1`, `Idle2`, `Idle3`, `Movement_Forwards`, `Pistol Movement`, `Mining`. Played once: `Pistol_Aim`, `Pistol_Fire`. For a submachine gun: `SMG_Movement` (loop), `SMG_Aim` and `SMG_Fire` (one shot, 0.1 s, looped while firing). While it fires on the run, the client takes only the legs and hips from `SMG_Movement`; the spine, arms and gun come from `SMG_Aim` and `SMG_Fire`, turned to the target (`smg_run_aim.gd`).

- Bones Zenith uses: `Pelvis`, `Spine.003`, `Head`, `Hand.L`, `Hand.R`, `Foot.L`, `Foot.R`, and the holders `Weapon` (in the hand), `Pickaxe_Attach` and `Weapon_Attach` (on the back).
- `character-pickaxe.glb` is the pickaxe.
- `character-smg.glb` is the submachine gun, in the hand while the player shoots one. It needs all three `SMG_` clips in `character.glb`; without them Zenith draws its plain gun. Barrel along −Z, an empty node `Muzzle` at its end (without one: (0, 0.150, −0.599)), its own clip `SMG_Arm` played on each shot. The Zenith pack's also has the meshes `Body`, `Magazine`, `Bolt` and `Trigger` and the empty nodes `GripRight`, `GripLeft`, `Eject`, `Sight` and `FrontSight`, for add-ons that show it close up. Use `MASK`, not `BLEND`, for cut-outs. A material with the extra `"zenith_linear_base_color": true` has linear values in its base colour texture (as Vasillo's gun was baked) and is drawn so; without it the texture is sRGB, as glTF says.
- `level_1_armour` is the plain engineer's helmet and backpack. It is always shown, as in Factorio.
- Armour is meshes in the same file, shown as the player wears it: `zenith_level_2_armour` (light), `zenith_level_3_armour` (heavy and up).
- Player colour comes from masks beside the model: `char_level_0_Mask.png`, `level_1_mask.png` and `Armour_Mask.webp`.
- Clips with other names are mapped in `pack.json`: `"character": {"actions": {"Movement_Forwards": {"clip": "Walk", "speed": 0.9}}}`.
- The mech armour, `character-mech-armor.glb`, uses a rig built into Zenith that packs can't bring yet ([gap G5](#15-known-gaps)).

### 8.10 Robots

`anim_arms` closes round the cargo. `anim_lamp_cargo` shows while the robot carries something and `anim_lamp_empty` while it doesn't. `anim_thrusters` lights in flight. `anim_lamp_nozzle` is the construction robot's welding light.

### 8.11 Rocket silo, pod and thruster

The silo's doors are `anim_door_silo_e` and `anim_door_silo_w`; Zenith measures the shaft from them, so keep them tight round it. The rocket is `rocket-silo-rocket.glb`, origin at its base, with no named parts. Set `rocket_sink` so it stands right. A pack with a silo should have the rocket too.

`"animations": {"rocket-silo": {"launch": {…}}}` sets the launch:

| Fields | Range |
|---|---|
| `door_time`, `rise_time`, `blink_time`, `elevator_return_time` | 0.1 – 30 s |
| `sink`, `rise_depth`, `clearance` | 0 – 64, 0.1 – 64, 0 – 10 tiles: depth when raised, further depth when stowed, height that clears the doors |
| `ignite_after`, `engine_start`, `lift_after` | 0 – 30, 0.05 – 30, 0.1 – 45 s |
| `climb_scale`, `climb_power` | 0.01 – 10, 1 – 4: height = scale × seconds ^ power |
| `clamp_count`, `clamp_angle`, `clamp_radius`, `clamp_height` | 0 – 12 (whole), ±2π, 0.1 – 1.5 of the shaft, −16 – 1 |
| `clamp_open_pitch`, `clamp_closed_pitch`; `clamp_open_scale`, `clamp_closed_scale` | ±π; 0.1 – 6 |
| `clamp_engage_time`, `clamp_release_time` | 0.05 – 15 s |
| `smoke_intensity`, `plume_scale`, `shake_scale` | 0 – 3 |

The game's own phases don't get longer. If your doors need more time than the phase, the next one starts before they are open.

A cargo pod has `anim_antenna`, `anim_panel` (origin on its hinge) and `anim_flame`. A thruster's pumps are normal `anim_spin_…` parts.

### 8.12 Creatures

Biters, spitters, worms and wrigglers need no rig: Zenith moves them. Supply the **big** one of each family and it is scaled and coloured for the rest: `big-biter`, `big-spitter`, `big-worm-turret`, `big-wriggler-pentapod`, `biter-spawner`.

Zenith finds the limbs by the UVs, so for a model without its limb layout keep every U **under 0.5** and it moves as one solid body. Making legs of your own move isn't possible yet ([gap G5](#15-known-gaps)). `<name>-corpse.glb`, `-corpse-1`… are the dead ones.

| Rule | Level | What | Check |
|---|---|---|---|
| **R8.12** | Standard | Creature models must have a name Zenith reads: `small-biter.glb` and `medium-biter.glb` never are | tool |

---

## 9. Tilesets and variants

Zenith looks for each piece in every pack, one by one. If yours has `transport-belt.glb` but no curves, the player gets *your* straight belts with *another pack's* curves. So complete every set you start.

| Rule | Level | What | Check |
|---|---|---|---|
| **R9.1** | Standard | A pack with one piece of a set must have all its pieces (the *Pieces* column of the entity list) | tool |
| **R9.2** | Standard | Give the north model alone, or all the directions in the list, never some of them | tool |
| **R9.3** | Standard | The moving surface of belts, undergrounds and splitters must be a material with `belt_surface` in its name, with UVs | tool |
| **R9.4** | Standard | Pipes, belts and walls must reach the tile's edge (±0.5) where they join a neighbour | tool, for pipes |
| **R9.5** | Standard | Numbered variants must start at 1 without gaps, beside the plain model | tool |

**Directions.** Some buildings look different from each side, like boilers and pumpjacks. For those in the entity list you may add `-east`, `-south` and `-west` models, each modelled as it stands in the world. With only the north model, Zenith turns it.

**Which side is what.** To see where fluids and items go in and out, hold the building in the game: Factorio draws arrows. For a model that faces north:

| Building | Sides |
|---|---|
| `boiler`, `heat-exchanger` | Water: west and east ends, in the southern row (z = 0.5). Steam: north, in the middle |
| `steam-engine`, `steam-turbine` | The middle of the north and south ends |
| `assembling-machine-2`, `-3` | Fluid in: north, middle. Out: south, middle |
| `chemical-plant` | In: north, at x = −1 and 1. Out: south, at x = −1 and 1 |
| `oil-refinery` | In: south, at x = −1 and 1. Out: north, at x = −2, 0 and 2 |
| `storage-tank` | The north-west and south-east corner tiles, each on both of its outer sides |
| `pump` | The north and south ends |
| `electric-mining-drill` | Ore drops out north, in the middle. Fluid: west, east and south, in the middle |
| `burner-mining-drill` | Ore drops out north, at x = −0.35 |
| `flamethrower-turret` | West and east, in the southern row |

### 9.1 Belts

| Piece | Modelled |
|---|---|
| `transport-belt` | Running north |
| `-curve-left` | In from the west, out to the north |
| `-curve-right` | In from the east, out to the north |
| `-start`, `-end` | The rounded ends of a line, **running east**. Optional |
| `underground-belt-input`, `-output` | Facing north: the belt comes in from the south. The exit is turned round by Zenith |
| `splitter` | Facing north, two tiles wide |

- The material with `belt_surface` in its name scrolls at the belt's speed: 1.875, 3.75, 5.625 or 7.5 tiles a second. Without a picture Zenith paints the arrows, and `chevron_period` spaces them.
- **UVs.** Lay them along the way the belt runs. Along U or V, either way round, is fine: Zenith measures it. What counts is that the picture's arrows point the way the belt runs (north on the straight piece), that the picture repeats that way, and that it has the same scale on every piece: once a tile, or another whole number of eighths. A curve counts as one tile long.
- **Shape.** The built-in belts have their surface 0.2 – 0.23 tiles above the ground and 0.83 – 0.93 wide. Stay near that, so belts of different packs meet. A curve turns about the corner of its tile, its middle line half a tile from that corner.
- Model the underside of the loop facing down at about 0.006 above the ground, or leave it out and Zenith mirrors the top.
- **Faster belts need their own models**: `fast-…`, `express-…` and `turbo-…`, also for undergrounds and splitters. Zenith's built-in packs have them, so without yours the player sees your yellow belts beside another pack's red ones ([gap G12](#15-known-gaps)). Only when the player picks your pack for belts does Zenith recolour your yellow model for the rest; a material named `tier_paint` is then the part that changes colour.
- Set `belt_item_height` to the height of the surface when your rails stand above it: items lie at the model's highest point otherwise. `belt_lane_offset` moves the two rows of items closer to the middle.
- The Model packs window puts your `-start` and `-end` on the piece it shows. Under any other name they are left out, there and in the world.
- **It is right when** the arrows go along with the items, without a jump from one piece to the next, and the items lie on the surface.

### 9.2 Pipes

Sixteen shapes, named by where they connect. `up` is north.

| Shapes | Connect |
|---|---|
| `-straight-vertical`, `-straight-horizontal` | North and south; east and west |
| `-corner-up-right`, `-up-left`, `-down-right`, `-down-left` | The two sides named |
| `-t-up`, `-t-down`, `-t-left`, `-t-right` | All but the side opposite the one named: `-t-up` is north, east and west |
| `-cross` | All four |
| `-ending-up`, `-down`, `-left`, `-right` | One: the side named |
| `-straight-vertical-single` | None: a pipe on its own |

`heat-pipe` has the same sixteen. `pipe-straight-vertical-window` and `-horizontal-window` are straight pipes with a glass window, used for every second one. `pipe-to-ground` is one model facing north, its open end north.

### 9.3 Walls and gates

`stone-wall` pieces are named by the sides that connect, in the order n, e, s, w: `-n`, `-ns`, `-ne`, `-nes`, `-nesw`… Four have a `-fill` for a solid block: `-es-fill`, `-nes-fill`, `-esw-fill`, `-nesw-fill`. Beside a gate: `-gate-n`… `-gate-ns`, `-gate-ew` and `-gate-single-n`… `gate` is one model across an east-west wall, with `anim_gate_door` or a clip.

### 9.4 Rails

`straight-rail`, `half-diagonal-rail`, `curved-rail-a` and `curved-rail-b`, each with a plain model (north) and `-ne`. Zenith turns those two for the other directions. The `elevated-` versions are the same at 4.45 tiles up, on a deck at 4.5. A track's open end gets `rail-ending` (`elevated-rail-ending`): the buffer stop, its origin the rail's end point, the track to its south.

### 9.5 Cargo bays

`cargo-bay`, and 2 × 2 pieces for its edge: `-wall-n…`, `-corner-ne…` and `-inner-ne…`.

### 9.6 Cliffs

`-sides`, `-outer`, `-inner`, `-exit` and `-entrance`, each in a 4 × 4 cell and turned by quarter turns. `cliff-vulcanus-…`, `cliff-gleba-…` and `cliff-fulgora-…` are those planets'. With a material named `cliff-…` a base may go at most 0.5 tiles into the ground: hills take what lies deeper for the shelf behind the cliff (section 7.4).

### 9.7 Ores

Two ways. **Rocks**: `iron-ore-1`, `iron-ore-2`… are single rocks up to 0.6 tiles wide. Zenith scatters 3 to 14 a tile by how much ore is left, at sizes from 0.8 to 1.9. **Heaps**: with `"ore_scatter": false`, `iron-ore` is a whole tile, with `-rich` and `-sparse` versions if you like.

### 9.8 Items

`items/<item>.glb`, lying flat, with its middle at the origin seen from above. Its height doesn't matter. Items lie on belts by the thousand, so they are the most important models to keep light.

| Rule | Level | What | Check |
|---|---|---|---|
| **R9.6** | Standard | An item must be one mesh object: only the first in the file is drawn | tool |
| **R9.7** | Standard | At most 500 triangles, and between 0.1 and 0.6 tiles wide. 0.25 – 0.35 is right for belts | tool |

Items don't animate, and their occlusion picture isn't read. Zenith lifts an item so that its lowest point is on the belt.

### 9.9 Ground textures

`tiles/<tile>.png` (or `.webp`, `.jpg`), 64 px a tile, repeating without a seam. Beside it, optionally, `-normal`, `-height` (or `-bump`) and `-roughness`. Players turn pack ground on in *Settings > Graphics > World & models > Ground textures from model packs*; it is off by default. A pack whose `look` names the look in use has its ground on without that, until the player chooses otherwise.

Settings in `pack.json`, under `"tiles": {"<tile or pattern>": {…}}`:

| Field | Range (default) | Meaning |
|---|---|---|
| `size` | 1 – 16, or [w ≤ 32, h ≤ 16] | Tiles the picture covers |
| `count` | 1 – 64 | Pictures side by side in the file |
| `roughness`, `specular` | 0.01 – 1, 0 – 0.99 | Without a roughness picture |
| `normal_strength`, `height_strength` | 0 – 4 (1) | |
| `normal_flip_x`, `normal_flip_y` | true, false | For DirectX normal maps |
| `prefer_pbr` | true, false | Use the full material |
| `relief_depth` | 0 – 0.12 | Depth in tiles, traced from the height picture. Needs `prefer_pbr` and one picture up to 16 × 8 tiles |
| `relief_anchor` | 0 – 1 (0.5) | The height that stays level with the ground |
| `paving_edge` | true, false | Shows the side of paving next to this ground |

A painted concrete with only a base picture shares the plain slab's other maps.

### 9.10 Decoratives

`decoratives/<name>.glb`, or a picture. Settings under `"decoratives"`:

| Field | Range (default) | Meaning |
|---|---|---|
| `scale` | 0.05 – 8 (1) | |
| `size` | 0.05 – 32, or [w, h] | A picture's size in tiles. A picture lying on the ground is drawn at 0.8 of its brightness, as the ground's own tiles are (`--ground-plants=old`: at its full brightness); a model without `model_colour` at 0.85 |
| `shift` | [x, y], ±16 | |
| `layer` | `decals`, `ground-layer-1` … `-5`, `floor`, `decorative`, `object` | What it lies on top of |
| `grass` | true, false | Counts as grass: thinned out by the grass setting |
| `grass_height`, `grass_style` | 0.05 – 2; `auto`, `tuft`, `bush`, `carpet`, `meadow` | For pictures drawn as grass. In a `meadow` picture the top three quarters are the patch from above and the bottom quarter is four side views |
| `ground` | `factorio` | Factorio's own pictures of the plant lie on the ground, from the player's install, and the pack's stand over them: a `meadow` picture gives its four side views, in the colour of Factorio's plant; of the other styles only a model is drawn. The pack's own ground picture is for a player without an install |
| `model_colour` | [r, g, b], 0 – 1 | A `grass` model's mean colour in linear light (`tools/models/nature/model_colour.py` prints it). With it the model is brought to the colour of Factorio's plant, which lies on the ground under it. Without it the model keeps its own colours |
| `cast_shadow` | true, false (false) | Keep it for the big ones |
| `model_triangles` | 1 – 1,000,000 | The model's triangles, so the grass budget is right before it loads |
| `hide` | true, false | Don't draw it at all |

### 9.11 Icons

`icons/<name>.png`, or `icons/<kind>/<name>.png` with the kind `item`, `fluid`, `recipe`… when two things share a name.

| Rule | Level | What | Check |
|---|---|---|---|
| **R9.8** | Standard | Icons must be PNG, square, with a side from 32 to 512 px | tool |
| **R9.9** | Basic | Sounds must be Ogg **Vorbis**. Ogg Opus and WAV don't play | tool |

### 9.12 Sounds

`sounds/<mod>/<path>.ogg`, at the same path as the sound it replaces, such as `sounds/base/sound/walking/grass-3.ogg`. The file must be your own recording or one you may pass on.

### 9.13 Random variants

`stone-furnace-1.glb`, `stone-furnace-2.glb`… beside `stone-furnace.glb` are used at random, always the same one on the same spot. Entities whose own name ends in a number, such as `assembling-machine-2`, are never taken for variants.

---

## 10. Effects

Don't model smoke, steam, sparks or fire, and don't put lights in the file. Zenith adds them while the machine works. What you do is leave them room.

### 10.1 Smoke and steam

| Building | Where it comes out (x east, z south, for a model facing north) |
|---|---|
| `steel-furnace`, `oil-refinery`, `chemical-plant` | The highest part of your model near Factorio's chimney. Make the chimney the tallest part |
| `stone-furnace` | (0, −0.25), just under the top |
| `boiler` | (−1.09, −0.63), at the top |
| `burner-mining-drill` | (0.45, 0.15) |
| `steam-engine` | (0.12, −1.65), (0.12, 0), (0.12, 1.55) |
| `steam-turbine` | Over `anim_spin_turbine_fan`, or (0, 0.45) |
| `heat-exchanger` (0, −0.28), `burner-generator` (0, −0.3), `heating-tower` (0, −0.4), `foundry` (0, −0.6) | As given |
| `burner-inserter` | The middle of the base |

### 10.2 Fire

Leave the fire door **open** on the south side: Zenith puts a flame picture and a flickering light in it. The picture always faces the camera and is brightest below its middle. So from above, the foot of a stone furnace's flame reaches past the front of the building, to about z = 1. It does that with every pack.

| Building | Middle of the flame (x, y, z) | Width |
|---|---|---:|
| `stone-furnace` | (0, 0.30, 0.74) | 0.36 |
| `steel-furnace` | (0, 0.42, 0.72) | 0.5 |
| `boiler`, facing north | (−0.13, 1.11, 0.62) | 0.3 |

An emissive grille on `burner-inserter` also gets a wisp of smoke and a crackle.

### 10.3 Dust and wires

Drills blow dust at the ground, coloured by the tile. Electric poles must put their insulators where Factorio's are, or the wires hang in the air: compare with your pole in the game.

| Rule | Level | What | Check |
|---|---|---|---|
| **R10.1** | Standard | Chimneys and fire doors must be where sections 10.1 and 10.2 say | eye |
| **R10.2** | Standard | Poles' insulators must meet the wires | eye |

---

## 11. Fallback and load order

### 11.1 When a model is missing

Every entity has a model whatever your pack leaves out. For each piece Zenith takes the first of:

1. the packs the player turned on, top to bottom in *Model packs*;
2. Zenith's built-in packs: FUE5, then Wube3DP, then Placeholders;
3. Factorio's own sprite, standing up as a card.

Some entities share a model: a small biter is the big one scaled down. The entity list says *Drawn from* where that is so. If no pack has the piece at all, the entity's plain model is drawn.

A model that doesn't load counts as missing. A new pack starts at the top of the list. The player can also choose a pack for one family, or turn off a single model.

### 11.2 What you can't rely on

- **Another pack's files.** A pack must be complete in itself.
- **Order.** The player decides it.
- **Destroyed buildings.** Zenith breaks up your model for the wreck. There is no file for it.

---

## 12. Licence and credits

You keep all rights to your work. The licence you choose tells players and other packs what they may do.

| Rule | Level | What | Check |
|---|---|---|---|
| **R12.1** | Basic | `licence` must name a licence that lets people download and use the pack. "All rights reserved", "TBD" or "unknown" doesn't | tool |
| **R12.2** | Standard | The pack must hold the licence's text or a link to it, in a file named `LICENSE`, `LICENCE` or `COPYING` | tool |
| **R12.3** | Basic | Work by others must be allowed by its licence, and named with its author, source and licence, in the licence file or a `CREDITS` file | eye |
| **R12.4** | Basic | Nothing may be taken from Factorio: no graphics, sounds, or meshes made from its files. Look at the game for reference, and model your own | eye, and R2.8 |

Good choices: `CC0-1.0` (anything goes), `CC-BY-4.0` (name me), `CC-BY-SA-4.0` (name me, share alike), `CC-BY-NC-4.0` (not for sale). Licences are for you to choose: this isn't legal advice.

If your work builds on others', theirs limits yours. A share-alike source makes your version share-alike. Models from stores often may not be passed on, even when bought. "Free download" isn't a licence.

Factorio and its names belong to Wube Software. Don't use their logo as your pack's picture, and don't suggest that they made or approved it.

---

## 13. Packaging and publishing

1. Set `version` in `pack.json`.
2. Zip the folder. `pack.json` goes at the top of the zip, or in one folder at the top.
3. Name it `<id>.zip`.
4. Check the **zip**: `python validate_pack.py my-pack.zip --level standard`.
5. Put it in Zenith's `models/` folder, turn it on in *Model packs*, and look at it in the game.
6. Upload the same file wherever you like: a GitHub release, a mod site, your own page.

| Rule | Level | What | Check |
|---|---|---|---|
| **R13.1** | Basic | The zip must use plain *Store* or *Deflate*, without a password. Others don't open | tool |
| **R13.2** | Advice | It should be named `<id>.zip` | tool |
| **R13.3** | Standard | At most 20,000 files and 6 GiB unpacked, and no file that unpacks to more than 200 times its size | tool |

For a smaller download, `python tools/models/compress_pack.py <in.zip> <out.zip>` (in Zenith's repository) turns the pictures into WebP: about a quarter of the size, with no visible change.

**The preview picture** is best rendered in Blender: several of your models on a plain ground, seen from the south at 45°.

**Installing.** The player drops the zip or folder in `models/` beside the Zenith program. While you work, skip the zip and start Zenith with `-- --models=<your folder> --models-first`.

**Versions.** `1.0.1`: fixes. `1.1.0`: new models. `2.0.0`: something players may not expect, such as a new style or a dropped model.

---

## 14. Compatibility and changes

### 14.1 Zenith versions

`zenith_min` is the oldest Zenith you tested. The version is in the corner of Zenith's main menu. Newer versions keep loading packs made for this standard. A field or name that a Zenith doesn't know is ignored, so a pack may use new features and still load in an old version.

### 14.2 How this standard changes

- **1.1, 1.2…** add fields, names and advice. A pack that passed 1.0 still passes, with one exception: a rule may be corrected when it turns out not to describe what Zenith does.
- **2.0** may break packs. It would come with a list of what to change, and Zenith would go on loading 1.x packs.
- Rule numbers are never used again for something else.
- Each change is in [Appendix B](#appendix-b-change-log).

Zenith and this page are kept in step by tests that load small models and check what happens. Where they differ, the program is right and the page has a mistake: please report it.

---

## 15. Known gaps

What an artist may expect from a modern pack format that Zenith doesn't do today. None of these is promised.

| Gap | Today | What could be done |
|---|---|---|
| **G1** Your own levels of detail | Made automatically; extra meshes in the file are all drawn | Read `MSFT_lod`, or `_LOD0`… names |
| **G2** Compressed meshes | Draco, meshopt and quantized files are refused | Read `KHR_mesh_quantization` and meshopt |
| **G3** KTX2 pictures | Not tested, and at best without Zenith's mipmaps, compression and sharing | Read them the fast way |
| **G4** `KHR_texture_transform`, wrap modes, occlusion strength | Ignored | Apply them when the model loads |
| **G5** Your own rigs for creatures and mech armour | Limb rigs are built in | Read skins for them |
| **G6** Mirrored objects | Drawn inside out | Turn the faces round when loading |
| **G7** Messages | A broken `pack.json`, an unknown field or a refused model is skipped without a word in the game | Show it on the pack's card |
| **G8** Smoke and flame positions | Fixed for most buildings | Read named empty nodes, such as `fx_smoke` |
| **G9** Clear coat, transmission, sheen | Ignored | Nothing planned: they cost too much for thousands of machines |
| **G10** Preview, id and `zenith_min` | Not read by the *Model packs* window | Show the picture, and warn when Zenith is too old |
| **G11** Entities without a working state | Named parts and clips can't follow the game; `always` works | Send more states from the game |
| **G12** Recoloured faster belts | A pack with only yellow belts gets the built-in packs' fast, express and turbo ones | Recolour the yellow belts of the pack that comes first |
| **G13** Clips on robots | They play in the preview and stand still in the game, where all robots of a kind are drawn at once by a shader of their own | Play them in that shader |

---

## Appendix A. Export settings

### Blender

Tested with 5.2; the names are the same since 4.2. *File > Export > glTF 2.0*:

| Setting | Value |
|---|---|
| Format | **glTF Binary (.glb)** |
| Include > Limit to | *Visible Objects*, *Selected Objects* or *Active Collection*: one entity a file |
| Include > Data | *Custom Properties* only for a gun turret; *Cameras* and *Punctual Lights* off |
| Transform > +Y Up | **On** |
| Data > Mesh > Apply Modifiers | **On** |
| Data > Mesh > UVs, Normals | On |
| Data > Mesh > Tangents | Off |
| Data > Material > Images | *Automatic* |
| Data > Shape Keys | Off |
| Data > Compression | **Off** |
| Animation | On. It does nothing for a model without a clip |
| Animation > Animation mode | *Actions* |
| Animation > Always Sample Animations | On |

[`zenith.py`](https://github.com/Zenith-3D-Team/Zenith/blob/main/tools/models/blender/zenith.py) sets all this and exports every visible object. Copy it to `scripts/presets/operator/export_scene.gltf/` in Blender's user folder and pick *Zenith* under *Operator Presets* at the top of the export window. It also works from a command line: `blender -b boiler.blend -P zenith.py -- boiler.glb`.

Before you export:

1. *Ctrl+A > All Transforms* on everything that doesn't move. For a moving part apply only rotation and scale, and set its origin on the axle.
2. Turn on *Viewport Overlays > Face Orientation*. Blue is outside; red faces won't be seen.
3. North is up in the top view (*Numpad 7*): +Y.
4. Materials: one *Principled BSDF* each. Roughness from the green channel and Metallic from the blue of one *Non-Color* picture, through a *Separate Color* node. For occlusion, use the exporter's *glTF Material Output* group.
5. The *Alpha* socket decides the alpha mode, not *Render Method*. Leave it at 1 for *Opaque*. For *Mask*, put a *Math: Greater Than 0.5* node between the picture's alpha and the socket. Anything else plugged in, or a value under 1, exports as *Blend*.

### Other programs

| Program | Notes |
|---|---|
| **Maya, 3ds Max** | Set the units to metres, or scale by 0.01. Export with Babylon.js Exporter as `.glb`, Draco off, or go through Blender by FBX |
| **Substance Painter** | Export with *glTF PBR Metal Roughness*. Project normal map format: OpenGL |
| **Blockbench** | Its unit is a sixteenth of a block: export glTF with *model scale* 16, so a full block is one tile. Set the filter to *Nearest* |
| **Houdini, Cinema 4D, Modo** | Their glTF exporters are fine. Check scale, +Y normals, and that compression is off |
| **SketchUp, CAD, 3D printing files** | Bring them into Blender first: they have far too many triangles and no UVs |
| **glTF-Transform, gltfpack** | Good for resizing and WebP. Don't use `draco`, `meshopt` or `quantize`; with gltfpack use `-noq` |

These notes other than Blender's come from the programs' documentation, not from a test.

---

## Appendix B. Change log

### 1.0

- First version. It replaces the *Zenith Model Standard* and *Animation overrides for model packs* pages, and corrects them where the program does something else:
  - the steam engine and the crusher have a north and an east model, not four;
  - a pack with only yellow belts doesn't get recoloured faster ones, unless the player picks it for belts;
  - `anim_spin_gear` turns while the machine works, not always;
  - when two actions move the same object, nothing moves unless `pack.json` picks one;
  - the inserter needs only the bones for its two arms and its pincers;
  - a clip plays on cars, tanks, trains, spidertrons and cargo pods, where it used to stand still;
  - *Closest* filtering applies to base colour and metallic-roughness, not to normal maps.
