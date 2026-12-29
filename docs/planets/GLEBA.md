# Gleba in Zenith

What works on Gleba and how it was tested, against Factorio 2.1 with Space Age. What is wrong or missing is in the plan
"Gleba" on the Agent Board (`docs/tracker/plans/planet-gleba.json`).

**How to read "how":** *window* = seen in Zenith's window beside Factorio's own picture of the same place; *real game* = a real
Factorio server with the bridge, played through the bridge's own messages, no window; *headless client* = Zenith without a
window; *read* = only read in the code, not tried.

## What works

| What | How |
| --- | --- |
| Arriving, also by cargo pod: gravity 20, pressure 2000, magnetic field 25, solar power 50 %, a day of ten minutes | real game |
| Going to and fro between Gleba and Nauvis three times: the client is told of the right planet each time | real game |
| Looking at Gleba from Nauvis: ground, buildings, plants and nests come | real game |
| Walking on all 46 grounds: four fifths of the speed in the swamps, full speed elsewhere, no way into the deep lake | real game |
| Mining a yumako tree or a jellystem by hand gives 50 fruit and unlocks the yumako or jellynut technology | real game |
| Mining an iron stromatolite gives stone, iron ore and iron bacteria and unlocks agriculture; like rocks in Factorio you must stand close | real game |
| Seeds planted by hand grow, and the agricultural tower in reach takes them over | real game |
| Seeds are refused off their own soils, and tree seeds on Gleba altogether, with a message | real game |
| Landfill on swamps and deep lakes; artificial and overgrowth soils only on the ground Factorio allows; stone paths not on swamp | real game |
| The biochamber: every one of its 26 recipes set as its window does, fed and made (mash, jelly, bioflux, all nutrients, both bacteria, eggs, science pack, carbon fibre, rocket fuel, plastic, sulfur, lubricant, fish) | real game |
| The biochamber's window and card: ingredients, nutrients, its own 50 % productivity, state | real game, window |
| Crafting by hand from half-spoiled fruit makes half-spoiled mash | real game |
| Heating tower: both fuel slots, burnt spoilage, temperature | real game |
| Rocket turret, biolab: their windows and what hovering them says | real game |
| A pentapod egg hatches into a wriggler in a chest, in the character's pockets, on the ground and on a belt, and the client sees it | real game |
| Pentapods of every kind come for the character | real game |
| Freshness is kept when a whole stack is moved in a window or to the trash, a chest with goods is mined, goods are picked up with F from the ground or a belt, and an inventory is sorted (it averages, as in Factorio) | real game |
| The freshness bar in the character's, chest, landing pad and machine slots | real game |
| Spores: how much each part of the map holds | real game |
| Everything the game has at 24 built and five natural places of the planet is there in the client: plants, cliffs, stromatolites, machines, ghosts, belts, nests, creatures | headless client |
| The windows of the biochamber, agricultural tower, heating tower, captive spawner, biolab, rocket turret and a chest open | headless client |
| The game holds 60 updates a second in the busiest place and in the biggest nest of a big Gleba save, with a client connected | real game |
| Saving and loading on Gleba: same place, pockets, plants and buildings | real game |
| The dry grounds (lowland, midland, highland, soils, landfill, paving) and their edges look as in Factorio but for a yellow cast and the puddles | window |
| Small decorations: lettuces, fungi, corals, roots, grasses, lichens | window |
| Stromatolites, biochamber, heating tower, biolab, rocket turret, captive spawner: shape and place | window |
| Wrigglers, strafers and stompers: shape, size, stance, all three sizes of each | window |
| The windows of the planet's machines are laid out as Factorio's, but for the tower's seeds and spoiled goods | window |
| A fight: turrets and pentapods hit each other, walls break, dead wrigglers stay | window |
| All goods of the planet on belts, on the ground and in slots | window |
| 60 pictures a second in the test scene, with 60 updates | window |
| Eggs that drop from a killed nest, stomper shells | window |
| No purple ground, right water edges and nests after coming from another planet (faults of earlier versions) | window |
| The planet's colours change by day and night | window |
| Music, ambience, footsteps and creature sounds of the planet | read |
| Inserters: spoiled first or fresh first | read |

## The window run

`python tools/look/planet_gleba.py --out art-src/planets/gleba/window2` builds one scene in both games and takes the same pictures
of each, about 130 in ten minutes: every ground, a shore, soils, cliffs, plants at every growth, small decorations, a farm, all
machines at work, idle, damaged, as ghosts and remains, goods, creatures, nests, five natural places; noon, dusk and night; the
mist; a harvest, attacks, deaths, hatching eggs, a nest captured; windows, what the pointer shows, Factoriopedia, technologies,
the map. Pairs land in `pairs/` (left Factorio, right Zenith). They show Factorio's graphics and stay out of the repository.

- `--headless`: no windows and no pictures; compares what each side holds at every place and goes through everything that moves.
- `--build-only`: only lets Factorio build the scene. `--only yumako,nests`: a part of it.
- Muted, 1920x1080, Zenith model pack, no add-ons, ports 36410 to 36413, a new map each time.

## Good to know

- Rocks and stromatolites need the character's short reach (2.7 tiles), trees and plants the long one, as in Factorio.
- Factorio 2.1 raises no event when a nest is captured.
- An item's freshness survives only when the stack itself is handed over; a stack made of name and count is fresh.
- Factorio covers each swamp's picture with its water shader and tints it (`effect_color`); the bare picture is never seen there.
