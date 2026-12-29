# Fulgora in Zenith

What was tested on Fulgora against Factorio 2.1 with Space Age, how, and what works. What is wrong is in the plan
(`docs/tracker/plans/planet-fulgora.json`), not here.

## How to test it again

`tools/look/planet_fulgora.py` does all of it, on a map of its own (seed 123456) on ports 36300 to 36304:

| Command | What it does | Window |
|---|---|---|
| `base` | makes the map and the base, `art-src/planets/fulgora/fulgora-base.zip` | no |
| `check` | what the bridge says against what the game does (`--only surface,chances,oil,...`) | no |
| `client` | the real client on that base: what it draws and knows | no |
| `pictures` | Factorio's pictures of every place and Zenith's from the same spots; `--dry` goes through it without a window | yes, muted, only after five quiet minutes |
| `sheets` | the pictures side by side | no |

## What works

Real Factorio 2.1.28. "Seen" means both games' pictures of the same place next to each other, in a window at 1920x1080 with the
Zenith pack and default settings; the rest was measured without a window, the bridge played by the check script.

| What | How it was tested |
|---|---|
| Pressure, gravity, magnetic field, solar power and day length are told as the game has them | `check --only surface` |
| Everything Factorio doesn't let you build on Fulgora is known to the client | `check --only surface` |
| An offshore pump you click at the shore is built and pumps heavy oil | `check --only oil` |
| You wade at 0.8 of your speed through the shallow oil and at 0.5 through the deep | `check --only oil` |
| A chest on the deep oil is refused, with a message | `check --only oil` |
| Foundation goes on both oils; concrete and landfill don't | `check --only floors` |
| A rail support stands on the deep oil with its research and is refused without | `check --only floors` |
| Every bolt the game makes near you is told once, from sunset to sunrise only (54 of 54 in one storm) | `check --only storm` |
| A strike comes with a bolt, a flash of light on the ground and in the sky, and the rod it hits lights up | seen, `play-storm-12-*`; its sound is chosen, not heard |
| The vault, the colossal ruin, an old lightning rod, fulgurite, the big rock and a sunken ruin are mined and give Factorio's loot | `check --only ruins` |
| 60.0 updates a second over the base, by day and in a night storm in turns, with and without Zenith connected (an old figure of 2 came from an overloaded PC, not from the storm) | `check --only time`, with nothing else running under the window lock; a small base, no frames measured |
| A recycler that is stuck stands still, and its window gives the game's own reason and shows every full slot | `check --only jam` |
| From a platform over Fulgora a cargo pod brings you down onto your landing pad | `check --only land` |
| The whole chain runs: scrap, recyclers one into the other, holmium solution and plate, electrolyte, superconductor, supercapacitor, science pack, tesla ammunition | `base`, in the game itself |
| Ruins from small to the vault, both fulgurites, cliffs, scrap, rods, collectors, recycler, electromagnetic plant, tesla turret, elevated rails, ramps and supports all have a model | seen; how they differ is in the plan |
| The oil, dust and machinery grounds have their own step sounds | `client`; not heard |
| Noon and dusk are as bright as in Factorio, in Fulgora's violet light (34 and 35 of 255 at noon) | seen, `coast-0.00` to `coast-0.40`; the night isn't, see the plan |
| Eight kinds of ground, their patterns and where they meet | seen, `tiles-land`; the tone is redder, see the plan |
| Machines, rods and turrets marked for removal, as ghosts and without power show it | seen, `states-top` and `states-bottom` |
| Rails on the ground, up the ramp and across the oil, with their shadow on it | seen, `rails` and `rails-ramp` |
| A train with a cargo and a fluid wagon stands on the elevated track over the oil, from above and from the side | seen, `train`; standing, not driving |
| The 2D map of Fulgora with its islands, oil and your base | seen, `play-map`, without Factorio's map beside it |
| 60 frames and 60 updates a second through the whole round, storm included | the window runs themselves: 60.0 updates, 60 frames with the cap at 60 (the slowest second 21 while a new place loaded, 60 in the fight); a small base on the desktop |
| The planet's data on arriving, a strike on a rod and one on open ground | `tools/live_check.py --only planets` |

## Known from the game itself

So that nobody has to look it up again:

- The character walks through all of the oil, only slower. It isn't blocked there.
- In the shallow only rail supports, vehicles and the character may stand; in the deep not even supports, until the research
  "Rail support foundations". Chests, belts, machines and ground rails: nowhere on the oil.
- An offshore pump stands on the land beside the oil.
- Lightning starts right after sunset (daytime 0.25), grows with the darkness and ends at 0.75. By day there is none.
- A strike goes to a collector before a rod, and to either before a ruin (`priority_rules` in planet.lua).
- Reach added by a rod is 15 tiles, by a collector 25, by a ruin's old rod 20; at legendary quality 37.5 and 62.5.
- Lightning rods and collectors can't be built on a planet without lightning.
- Ruins and rocks can be mined only from close by: 3 to 6 tiles past their edge the game itself says out of reach.
- The shallow oil is oily sand in Factorio's own files, drawn like ground. Only the deep oil is drawn as a moving liquid.
