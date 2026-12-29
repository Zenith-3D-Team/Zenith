# Credits and licences

Zenith's own code, scripts, shaders, docs and the models it generates are under the GNU GPL,
version 3 ([LICENSE](LICENSE); [LICENSING.md](LICENSING.md) has the add-on exception). A few things in or used by this project aren't ours, and keep
their own terms:

## Orbital machinery and deck

Zenith contributors created the Foundry and built-in thruster, space platform hub and cargo bay,
the exhaust shader and the foundation material
(`client/assets/models/packs/placeholders/tiles/space-platform-foundation*.png`) under GPL-3.0.
The original procedural sources are `tools/model_art/space_orbital.py`,
`tools/model_art/orbital_infra.py` and `tools/model_art/orbital_deck.py`.

The built-in pack's buffer stops (`rail-ending`, `elevated-rail-ending`) and the pump's arm to a fluid wagon
(`pump-wagon-arm-*`) are Zenith contributors' too, under GPL-3.0, built by `tools/model_art/building_ends.py`; they
contain no game images.

The beacon's module cases (`client/assets/models/parts/beacon-module.glb`) are Zenith contributors' too, under GPL-3.0,
built by `tools/model_art/beacon_module.py`; they contain no game images.

## Nauvis scenery and planet ground

Zenith contributors created Nauvis's trees, rocks, cliffs and stumps and their procedural PBR textures in
the built-in Placeholders pack (`client/assets/models/packs/placeholders/`) under GPL-3.0. Their sources are `tools/models/nature/build_nauvis.py`,
`tools/models/nature/wilds_stumps.py` and the accompanying `nauvis_*.py` modules. They contain no game images.

Its `tiles/` and `decoratives/` folders hold original terrain maps for every planet,
meadow sprites and understorey meshes by Zenith contributors under GPL-3.0. Their procedural sources are
`tools/models/nature/wilds_ground.py`, `tools/models/nature/wilds_planets.py`, `tools/models/nature/wilds_path.py`,
`tools/models/nature/wilds_concrete.py`,
`tools/models/nature/wilds_cover.py` and
`tools/models/nature/wilds_plants.py`.

## The built-in pack's machines, planets and creatures

The built-in Placeholders pack's machines, items, Gleba creatures, Fulgora ruins, Vulcanus and Aquilo rocks and demolisher remains
are Zenith contributors' own work under GPL-3.0, built by the scripts in `tools/model_art/` and `tools/models/`; they contain no
game images.

## The Foundry pack's items

The 168 item models of the Foundry pack (`model-packs/foundry/items/`) are by the Zenith contributors, under GPL-3.0 as the
rest of that pack is.

## The launcher's pictures of models for Factorio's mods

The pictures in `launcher/app/assets/mods/` are renders of Zenith's own placeholder models, made by the Zenith contributors
and under GPL-3.0. They show nothing of the mods themselves: no picture, sound or code. The mods' authors neither made nor
approved them. The models are made for:

- [Aircraft](https://mods.factorio.com/mod/Aircraft-space-age) by MeteorSwarm, and its
  [old version](https://mods.factorio.com/mod/Aircraft) by Thomasnotused
- [Cargo Ships](https://mods.factorio.com/mod/cargo-ships) and
  [Cargo Ships Graphics](https://mods.factorio.com/mod/cargo-ships-graphics) by schnurrebutz (rude_grass),
  [Cargo Ships: Oil Rig](https://mods.factorio.com/mod/cargo-ships-oil-rig) and
  [Cargo Ships: Floating Electric Pole](https://mods.factorio.com/mod/cargo-ships-floating-electric-pole) by robot256
- [Flare Stack](https://mods.factorio.com/mod/Flare%20Stack) by GotLag, pepoluan and others
- [Fluid Must Flow](https://mods.factorio.com/mod/FluidMustFlow) by raiguard, Linver and Krastor
- [HelicopterRevival](https://mods.factorio.com/mod/HelicopterRevival) by kumpuu, twilightthepony, TheKingJo and contributors
- [KS Power](https://mods.factorio.com/mod/KS_Power) by Klonan
- [Mining Drones](https://mods.factorio.com/mod/Mining_Drones) by Klonan

## Disco Science (the mod's labs)

With the mod [Disco Science](https://mods.factorio.com/mod/DiscoScience) by Daniel Brauer in the game, Zenith lights
the labs as it does: the colour patterns in `client/scripts/world/disco_storm.gd` and
`client/shaders/disco_storm.gdshader` follow the mod's `core/labColoring.lua` and `utils/colorMath.lua`. Its storm
picture and pack colours are read from the installed mod at run time; neither is in this repository. Its licence (MIT):

> Copyright (c) Daniel Brauer
>
> Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
> documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
> rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
> permit persons to whom the Software is furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or substantial portions of
> the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO
> THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF
> CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
> IN THE SOFTWARE.

## Factorio (Wube Software)

Factorio and its graphics, sounds, fonts, map data and prototype definitions are © Wube
Software. **None of its graphics, sounds, fonts, maps or prototype files are in this repository or the
downloads.** What they do hold is lists of names and numbers taken from its prototypes, named below. The client reads the rest at runtime from the
player's own Factorio install (item icons, terrain, GUI atlas and fonts, sounds and effects,
and the sprites when a model is set to wear them). Indexes made from its prototypes (`client/data/weapon_fx.json`,
`decoratives.json`, `icons.json`, `entity_pictures.json`, `sprite_projection.json`, `nature_looks.json`,
`rail_extensions.json` and `remnant_tones.json`) hold only names (of prototypes and of such files), and the numbers to draw
them by: sizes, places, tints and measured average colours. The main menu's two backdrops (`menu_world.json`,
`menu_world_aquilo.json`) are recordings of worlds played in Factorio for Zenith; they hold what stood and moved there,
and the names, types, sizes and map colours of the prototypes. The models' part colours are sampled from
Factorio's sprites when a model is built; only the numbers are stored in the `.glb`. Never commit files from a Factorio install, extracted frames,
or reference renders: references for modelling live in the git-ignored `art-src/`.

"Factorio" is a trademark of Wube Software. This is an unofficial fan project, not made,
endorsed or supported by Wube. You need your own copy of Factorio to play it.

## Models converted from Wube's printable release

Wube published 3D-printable models of some Factorio entities on Printables
(https://www.printables.com/@WubeSoftware/models, FFF #447). Their licence is listed there as
**CC BY-NC 4.0** (https://creativecommons.org/licenses/by-nc/4.0/): attribution, non-commercial, which is not an
open-source licence. Every `.glb` converted from
those files (belts, undergrounds, chests, furnaces, assembling machine 1, inserters, the small
pole, walls, the electric mining drill, the character, biters, spitters and the biter spawner)
keeps Wube's licence, not the GPL. They are the Wube3DP model pack, each listed with its source
files in [client/assets/models/packs/wube3dp/CREDITS.md](client/assets/models/packs/wube3dp/CREDITS.md).
Check each model's page for its exact terms before converting it.

## Models converted from FUE5

FUE5 (https://github.com/FUE5BASE/FUE5), a fan project that rebuilt Factorio in Unreal Engine 5,
by Hurricane and Nuke, publishes its 3D models and textures under **CC BY-NC-SA 3.0**
(https://creativecommons.org/licenses/by-nc-sa/3.0/): non-commercial, share-alike. The models in
[client/assets/models/packs/fue5/](client/assets/models/packs/fue5/README.md), the FUE5 model pack,
were converted from its FBX files and textures by `tools/models/fue5.py` (scaled to tiles, turned to
face north, cut at the ground, decimated, their textures baked into one atlas each). They keep that
licence, not the GPL. By default the client draws them in place of our own models of the same name,
the Wube3DP pack's included; the Model packs window changes that. The original files aren't in this
repository.

## Logo, icon and models by David (Vasillo)

David ([u/Vasillo](https://www.reddit.com/user/Vasillo/) on Reddit) made Zenith's logo and its
gear icon: the wordmark in the main menu, the application's icon and the gear in the launcher, with the other versions in
[client/assets/branding/](client/assets/branding/). They're his, used with his permission, and not
under the GPL (the folder's README). He also makes Zenith's 3D
models: the textured transport belts (with their curves and start and end pieces), splitters,
underground belts, inserters, burner and electric mining drills, assembling machine 1, gun turret,
pipes, stone walls, gate, ores, item models, and the engineer character (with his armour, pickaxe,
pistol, submachine gun and the clips for it) in the downloads' Zenith model pack (`models/Zenith.zip`) are his, used with
his permission, and not under the GPL.

## Weather audio (Immersive Weather add-on)

The wind, rain and thunder `.ogg` clips in the Immersive Weather add-on's `sounds/` (its own repo,
[Zenith-Immersive-Weather](https://github.com/Zenith-3D-Team/Zenith-Immersive-Weather), bundled in the downloads as `addons/immersive-weather_<version>.zip`) are from
**Weather Elements** (https://heltonyan.itch.io/weatherelements) by **Helton Yan**, licensed under
**CC BY 4.0** (https://creativecommons.org/licenses/by/4.0/). Selected stereo 44.1 kHz WAV files
were trimmed, crossfaded or faded out, loudness-normalized, and encoded to Ogg Vorbis; each
file's source clip mapping is listed in
that repo's [CREDITS.md](https://github.com/Zenith-3D-Team/Zenith-Immersive-Weather/blob/main/CREDITS.md). They keep CC BY 4.0,
not the GPL.

## Upscaling libraries (Windows downloads)

- **AMD FSR** (FSR SDK): © Advanced Micro Devices, Inc., under the licence in `vendor/amd/license.md`.
  AMD, Radeon and FSR are trademarks of Advanced Micro Devices, Inc. Zenith is not sponsored or
  endorsed by AMD.
- **NVIDIA Streamline** (v2.14.16): © NVIDIA Corporation, MIT licence (`vendor/nvidia/license.txt`).
  The Windows download ships Zenith's own build of its open part, `sl.interposer.dll`, with its updater
  taken out and nothing of NVIDIA's closed-source code in it ([tools/dlss](tools/dlss/README.md)). It holds
  JSON for Modern C++ (MIT), and was built with the headers of NVIDIA NVAPI (MIT) and Vulkan (Apache 2.0):
  `vendor/nvidia/THIRD-PARTY-NOTICES.txt`.
- **NVIDIA DLSS** uses three files of NVIDIA's own (`sl.common.dll`, `sl.dlss.dll`, `nvngx_dlss.dll`), which
  you install yourself in `vendor/nvidia/`; Zenith does not ship them. NVIDIA, GeForce RTX and DLSS are trademarks of NVIDIA
  Corporation. Zenith is not sponsored or endorsed by NVIDIA.

AMD's and NVIDIA's DLSS libraries are closed-source, are not part of Zenith and are not under its GPL
([LICENSING.md](LICENSING.md), vendor upscaler exception). Zenith never asks them to download updates.
NVIDIA's graphics driver, though, runs its own DLSS updater (`nvngx_update.exe`, which may contact NVIDIA)
whenever DLSS starts, so Zenith asks the player before turning DLSS on ([docs/USER-GUIDE.md](docs/USER-GUIDE.md)).

## Tools and libraries

- [Godot Engine](https://godotengine.org) (MIT), the client and the launcher. Its licence and those of the parts in it are in
  GODOT-COPYRIGHT.txt in the downloads ([tools/release/GODOT-COPYRIGHT.txt](tools/release/GODOT-COPYRIGHT.txt) here).
- [godot-cpp](https://github.com/godotengine/godot-cpp) (MIT, © 2017-present Godot Engine contributors), linked into
  the native libraries (`client/native/`). The same MIT permission text as Godot's applies.
- The Godot patches in `tools/godot-patches/` are MIT like Godot; `0001` is rebased from Godot
  [PR #114670](https://github.com/godotengine/godot/pull/114670), by its author.
- Python packages used by the tools: lupa (MIT), gdtoolkit (MIT), numpy (BSD), scipy (BSD),
  scikit-image (BSD), trimesh (MIT), fast-simplification (MIT), Pillow (MIT-CMU), psutil (BSD), jsonschema (MIT).
- [Blender](https://www.blender.org) (GPL) runs the model scripts; the models it outputs are ours.
- The launcher's Discord, GitHub and YouTube icons are the shapes of [Simple Icons](https://simpleicons.org) (CC0). The marks are
  trademarks of their owners and stand only for the links to Zenith's pages there; none of them sponsors or endorses Zenith.
- The launcher's video player for Windows is built with Microsoft's
  [WebView2 SDK](https://www.nuget.org/packages/Microsoft.Web.WebView2) (BSD-style licence); its loader is linked in.
  WebView2 itself is Windows' own and isn't part of Zenith. The videos play in YouTube's own embedded player.
