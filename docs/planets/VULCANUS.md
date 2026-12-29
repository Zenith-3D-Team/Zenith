# Vulcanus in Zenith

What works on Vulcanus and how it was tested, against Factorio 2.1 with Space Age. What is wrong or missing is in the plan
"Vulcanus" on the Agent Board (`docs/tracker/plans/planet-vulcanus.json`).

**How to read "how":** *real game* = a real Factorio server with the bridge, played through the bridge's own messages, no window;
*headless client* = Zenith without a window; *seen* = pictures of both games from the same place, looked at side by side (1920x1080,
Zenith model pack, default settings); *read* = only read in the code, not tried.

## What works

| What | How |
| --- | --- |
| Arriving: gravity 40, pressure 4000, magnetic field 25, solar power 400 %, a day of 1.5 minutes, its own dusk and darkness | real game |
| All 19 kinds of ground, the natural things (chimneys, rocks, craters, cliffs, trees, vents, ores) and 28 kinds of small decorations reach the client | real game |
| Lava stops you at its edge, and walking along it does no harm | real game |
| Nothing but foundations can be laid on lava; a chest on bare lava is refused with a message | real game |
| Foundations on lava and a chest on them (taking them up again was not tried) | real game |
| An offshore pump on the lava's shore goes only where Factorio allows it | real game |
| An inserter gets rid of things by throwing them into lava | real game |
| Solar panels really give four times as much (240 kW at noon) | real game |
| Chimneys, rocks, burning trees, calcite and a demolisher's remains can be mined, with what they give in Factorio | real game |
| Demolishers: all parts arrive 30 times a second; being hurt wakes them; they burst the ground, throw ash clouds and hurt you | real game |
| Shooting one with Space or C: rockets do full damage to the head and almost none to the body, as Factorio's armour has it | real game |
| Killing one frees its territory: Zenith is told to take the red border away | real game |
| Every one of the foundry's 31 recipes: set as its window does, fed, made (both molten metals, all castings, turbo belts, big mining drill, tungsten plate, science pack) | real game |
| Coal liquefaction, acid neutralisation to steam, carbon, tungsten carbide, artillery shells and turrets | real game |
| Windows and cards of the foundry: recipe, liquids with their amounts, its own 50 % productivity, state | real game |
| Encyclopedia pages of the planet, demolishers, foundry, big mining drill, lava, molten iron, vents, chimneys | real game |
| A rocket silo here: up into a platform in orbit, and down again by cargo pod onto the landing pad | real game |
| Looking at Vulcanus from Nauvis: planet, territories, light | real game |
| A second player on Vulcanus: gets the planet, the same demolisher and the territories | real game |
| A big Vulcanus base (10,800 buildings there): loads, runs at 60 updates a second with the bridge sending, saves, loads again | real game |
| At 17 places of the test scene Zenith holds exactly what the game has: machines, pipes, plants, rocks, ores, cliffs, remains laid out beforehand, every part of demolishers of three sizes | headless client |
| Ground pictures of the planets in the built-in pack (`planet_ground_test`) | headless client |
| Everything stands where it stands in Factorio: 17 places, 43 pictures from each game | seen |
| All 19 kinds of ground have the right pattern and can be told apart (their colour is off: plan) | seen |
| A demolisher's attack: the ground cracks open, lava shoots up, turrets fire back, buildings break | seen |
| Rocket silo, landing pad with cargo bay, solar panels, steam turbine, chemical plant, assembler, tank, big mining drill: right shape and place | seen |
| A foundry at work swings its ladle and glows in the right places | seen |
| Lava and sulfuric acid have the right colour in pipes | seen |
| Windows of the foundry and the big mining drill: same layout as Factorio's, with the planet's figures added | seen |
| Zenith drew 60 pictures a second at the machines, the demolisher and a territory's edge, with the game at 59.6 updates | seen |
| The planet's wind, rumbles and music, lava and vent sounds, demolishers' grinding and roar are wired to the game's own files | read |

## The window run

`python tools/look/planet_vulcanus.py` builds one scene in both games and takes the same pictures of each: the kinds of ground and
their edges, small decorations, lava and its shore, plants, rocks, vents and ores, natural cliffs, shores and chimneys, machines in
every state, liquids in tanks and pipes, rocket silo and landing pad, demolishers of three sizes, an attack and a death step by step,
remains and a territory's border; noon and midnight. Pictures land in the git-ignored `art-src/planets/vulcanus/window`
(`pair-<place>.png`: left Factorio, right Zenith; they show Factorio's graphics and stay out of the repository). `close-` and `far-`
pictures are Zenith's own view, `player-` what a player of Factorio sees. All of it takes about five minutes.

- `--headless`: no windows and no pictures; builds the scene and compares what each side holds at every place. Passed.
- `--only lava,machines`, `--skip-factorio`, `--skip-zenith`: a part of it.
- Muted, 1920x1080, Zenith model pack, no add-ons, ports 36210 to 36213, on a new map each time. It ends by itself when somebody uses
  the PC (`--while-used` goes on).

## Good to know

- Factorio itself tells the bridge of a demolisher's parts as entities (`segment`, `segmented-unit`), so health and picking can go
  through them.
- Factorio's map stripes a territory only where the ground is explored.
- Factorio draws no line on the ground round a demolisher's territory, neither in its own pictures nor for a player standing there.
- `game.take_screenshot` is drawn after the tick: change the time of day or close a window some ticks later, not in the same one.
- The foundry's glow is orange for every recipe in Factorio too.
- Lava's still tile pictures (`lava.png`, `lava-hot.png`) are never shown bare in Factorio: its water-like effect covers them with
  the pictures in `lava-textures`.
