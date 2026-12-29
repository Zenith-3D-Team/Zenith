# Nauvis in Zenith

What works on Nauvis, and in what every planet shares, and how it was tested against Factorio 2.1. What is wrong, missing or
different is in the plan "Planet Nauvis" on the Agent Board (`docs/tracker/plans/planet-nauvis.json`). The first list is what the
comparison measured; what was put right after it, and what is left, follows below.

**How to read "how":** *real game* = a real Factorio server with the bridge, played through Zenith's own messages, no window;
*headless client* = the real Zenith without a window, connected to that game, and what it holds compared with what the game has;
*window* = pictures of both games from the same place, looked at in pairs; *data* = compared with Factorio's prototypes; *read* = only
read in the code.

## What works

| What | How |
| --- | --- |
| The bridge's whole check against the real game (`live_check.py --binary`: walking, building, mining, crafting, inventories, machines, planners, circuits, trains, robots, research, combat, vehicles, saves, platforms) | real game, all passed |
| All 26 stations of the scene (below): every building, ghost, tree, rock, ore, rail, vehicle and what is left of a destroyed building arrives in Zenith with its place and has a model or picture | headless client, 1,952 things of 166 kinds, none missing but stumps and enemy corpses (both come along since: row `corpses-stumps`) |
| Machines: working, idle, out of power and damaged, for 17 machine kinds; the working state is the game's | headless client |
| Trees dying in a fire: 343 trees, one by one over a minute, gone in Zenith as in the game | headless client |
| Ore under a drill: the amounts per tile follow the game's as the patch shrinks | headless client |
| Fish: they keep their place in Factorio too, so standing still is right | real game |
| Holding Z drops items beside each other, on the very same places as the game's own spilling | real game |
| Every small plant and stone Nauvis places by itself has its picture in Zenith | data |
| Ore pictures change at the same amounts as Factorio's | data |
| 82 windows opened one after another (machines, chests, combinators, signals, turrets, tanks, pipes, silo, landing pad): the state each names is Factorio's own word for it in 80 of 81; one furnace ran dry between the two looks | headless client |
| How dark it is: ten times of day from noon through dusk and midnight to morning, the same darkness as the game to a thousandth | headless client |
| Enemies of all eight sizes, four worms and both nests arrive and have a model; a dead one goes at once | headless client |
| Buildings, trees and rocks that are destroyed go at once and leave their remains (stumps apart) | headless client |
| A gate opens as the character comes and shuts behind them | real game |
| The scene in a window at 1920x1080, default settings, Zenith pack: 60 pictures (slowest second 50) and 59.9 updates a second, in the other two runs 59.8 and 59.9 | window |
| The brightness of all 21 kinds of ground at noon and dusk, and the course of a whole day in ten steps; only full night was too dark (row `night-too-dark`) | window |
| How rich an ore tile is, in all eight steps and five ores | window |
| 21 windows opened in both games: the same parts in the same places, the same state; what differs is in the plan | window |
| Trains, signals, robots, the landing pad and silo, pipes with their liquids, coloured lamps, vehicles' and enemies' shapes: the right thing in the right place | window |
| Poison: a cloud of the same size and nearly the same colour, with fewer and softer patches | window |
| The ground a lamp lights is as bright as by day in both games (its colour is in the plan) | window |
| The atomic bomb's mushroom cloud and its ring of dark patches; an attack on a wall with turrets, the dead and their puddles | window |
| Pollution, evolution, armour with shields: the numbers arrive as they are | real game |
| The cards of 118 things pointed at: recipe with items a second, speed, power, fuel, contents, resistances, range, reach, pipeline length (the state line and the temperature are in the plan) | headless client |
| From hand mining to the rocket by Zenith's own commands on a new map, 29 steps, with and without Space Age: ore, wood and stone by hand, a furnace made by hand, burner drill, plates out of the furnace, offshore pump, boiler, lab, first research, the recipe of every science pack, gears, pumpjack and refinery making petroleum, a robot building a ghost, a turret killing a biter, a train driving its schedule to a stop, a reactor heating up, the silo, its parts, and the launch (power, water and some items were given; with Space Age the rocket starts a platform) | real game |
| Three real saves loaded as copies: `Zenith Test Nauvis` (121,000 buildings) 59.9 updates a second with Zenith connected, `Zenith Test Playthrough` 60.1, `Lets Play Nauvis` 60.0; at five busy places in each everything that stands there is in Zenith but enemy corpses (items lying on the ground travel apart and were not compared) | headless client |
| Tests of the launch without Space Age exist (`tools/live/base_game_win.py`); what it misses is in the 0.3.4 plan | see there |
| Small plants and stones on the ground: 1,646 of 1,646 in a piece of 40 by 40 tiles, kind by kind | headless client |
| A pumpjack's window and card: 30 oil a second for a field of 200 % with 50 % mining productivity, as the game makes | real game |
| Scorch marks of artillery shells (9 of 9) and explosive rockets (6 of 6); grenades and tank shells are in the plan | headless client |

## Put right after the comparison

What the program does now. How each point was proven stands in its row of the plan; how to get the old way back in
[SWITCHES.md](../SWITCHES.md#the-nauvis-review).

| | Now | Rows |
| --- | --- | --- |
| Ground and water | Narrow strips of land and rivers stay whole and slanting shores are smooth, near, far and at the horizon. Where two grounds meet the upper one fades over the lower. Water has the colours of the game's own data, is even from above with small sparks, and has dark banks, foam and beaches. Coloured refined concrete has its eleven colours, its borders too | `land-bridges`, `ground-edges`, `water-look`, `coloured-concrete` |
| Grass, stones, trees | Small plants stand anywhere on their tile, all of them and in all their pictures, on Factorio's own ground pictures. Every tree has the shape, colour, leaves and grey of its own picture in the game, fallen ones too. Rocks are dark brown; cliffs too, and as thin and jagged as Factorio's, on flat ground and on hills | `grass-carpets`, `plants-in-rows`, `trees-look`, `cliffs-and-rocks` |
| Day and night | In the Factorio look day and night come from Factorio's colour tables on every planet: white light by day, bluish nights, and lamps, fires and lightning bring the day's colours back. A bolt or a bomb flashes once, in every look, and "Show fullscreen flash" turns that off. A lamp shines plain white; its circle is even and ends softly, and all that stands in it is lit alike | `night-too-dark`, `lamp-light` |
| Machines | Flipped pumpjacks, burner drills and recyclers stand mirrored. Heat pipes join reactors and exchangers. Open ends of track have buffer stops. A pump's arm reaches a standing fluid wagon, on elevated rails too where the game joins the two. Roboport doors open only for robots that land or start. Reactors, centrifuges and uranium ore glow, hot pipes by their temperature. Built-in models have the brightness of Factorio's sprites, turrets their brass | `flipped-buildings`, `heat-pipe-ends`, `rail-ends`, `pump-wagon`, `fly-by-doors`, `reactor-look`, `centrifuge-glow`, `uranium-glow`, `model-brightness` |
| Smoke | Where it comes out, how much and in what colour is read from the game's data; it drifts with the game's wind, is dark by night and lit by lamps. Free oil fields bubble. A rocket stands in the fire of its silo without a white cloud | `engine-steam`, `furnace-smoke`, `oil-smoke`, `launch-smoke` |
| Fights | Blasts change ground, cliffs and plants at once. Every weapon leaves the game's own scorch mark for ten minutes. The first blast and the first dead of each kind are there. Enemies bleed, each drop with its streak, and fall apart (with an add-on that draws its own blood there is only that one), spitters lie burst open, biters curled up, wrecks are as dark as Factorio's and carry the small yellow mark while they wait for robots. Burning trees turn black under black smoke, and fires on the ground die down when Factorio's do, as near as that can be reckoned. The atomic bomb has a round wave and the white flash. Stumps and earlier dead come with the ground, up to 256 a chunk | `atomic-ground`, `blast-plants`, `grenade-marks`, `first-of-its-kind`, `blood-and-parts`, `wreck-under-ghost`, `burning-trees`, `blast-wave`, `atomic-shake`, `corpses-stumps` |
| What moves | Resting enemies look where the game has them look. Cars, tanks and spidertrons wear their colour. Health bars are Factorio's blocks, with a blue row for shields | `enemies-face-north`, `vehicle-colours`, `health-bars` |
| Playing by hand | The hand reaches 2.7 tiles for ore, trees and rocks and 10 for the rest, to the thing's edge, walking no further than standing; F picks up from one tile. Ore mined by hand is counted. Enter seats you in wagons. What can't be built says why in Factorio's words, pipes that would mix two liquids too, but names nothing your team can't see. Ghosts are blue-green with every detail, in the hand too | `mining-reach`, `hand-mined-counts`, `wagon-seat`, `cant-build-why`, `ghost-colour` |
| Windows and texts | Results with a chance say so everywhere. Cards name the game's own state and temperature. Planet pages have the game's values and units, and the evolution factor as it is now. Trees and mods' things have their own names. Full machines keep a full bar, cargo bays open their pad, the silo's window has Factorio's buttons | `recipe-chances`, `card-status`, `card-heat`, `planet-values`, `tree-names`, `progress-full`, `cargo-bay-window`, `silo-window` |
| Map and alerts | Blueprints, ghosts and all planners work on the map. A landing pad lights up the map round it. Programmable speakers play and alert. A click on an alert opens Factorio's Alert overview | `map-planning`, `pad-sight`, `speaker`, `alert-window` |

## What is left

- **As a download starts.** The colour tables, the white daylight and the lamps' circles are the Factorio look's. A download starts
  with the Zenith look, which keeps its own light. Factorio's lamps and nights are written for it, each behind a switch and off
  (`--zenith-lamps=circles`, `--zenith-nights=factorio`). The owner decides.
- **Rocks, cliffs and the grass on the ground** are one set for every look: the brown rocks, the thin cliffs and Factorio's grass pictures
  took the place of what was made for the Zenith look there too. The owner decides.
- **Trees** are shaped for Factorio's view: seen from elsewhere, two with the same picture face the same way. Dead trees have one shape
  a kind.
- **Cliffs on hills:** the last piece of a chain can stand up to half a tile over the ground behind it.
- **The map** doesn't show what is marked for deconstruction (row `map-marks`). Wires and remotes don't work on it, and a rail path starts only where the
  world is loaded.
- **With Immersive Enemies** two kinds of blood show on hits, and on deaths past its limit of bodies.
- **Sand** stays a little too orange because of the setting Saturation, 125 % by default, which the owner chose.
- **The spidertron, the laser turret and rail signals** are still too dark or too light by calculation.
- **A shared menu background** still names a few things from outside its picture (row `backdrop-square`).
- **Why something can't be built:** when several reasons apply, ours may not be the one Factorio names first.
- **The other planets' nights** follow the same tables, but Vulcanus' rock and Gleba's shore are off by day already.

## Rows of the earlier Nauvis review settled here

`docs/NAUVIS-MECHANICS.md` and `docs/tracker/plans/nauvis-mechanics.json` left five rows open, and a few finished ones untried.

| Row | Now |
| --- | --- |
| Programmable speaker: does it sound, does its alert show | It did neither; it plays its notes and shows its alert now. Row `speaker` |
| Cargo landing pad: map vision without a radar or roboport | It was missing on a server nobody has joined with Factorio itself; the bridge counts its four chunks now. Row `pad-sight` |
| Roboport and chest doors open on a fly-by | Only for robots that land, start, take or bring now. Row `fly-by-doors` |
| Pump: no connector to a stopped fluid wagon | An arm reaches over now. Row `pump-wagon` |
| Pipe overlay without a flow direction | Stays as decided; no row |
| Launch without Space Age, display panel, selector combinator without Quality (finished, never tried) | The launch works in the real game by Zenith's own command; the panel's and the combinator's windows open with their settings, seen without a window only and with Quality on |

## Read by the way, for `factorio-accuracy`

- Fish don't change place by themselves (25 fish, 20 seconds). "Do fish move" can be closed: no.
- An ore tile's amount falls in Zenith as in the game, so its picture can thin out while mined; how that looks waits for the window.
- A damaged tree keeps its leaves in Factorio; a polluted one loses them and turns grey within minutes (stage 3 of 4, grey 9 of 15).
- A gate opens for the character from about 1.5 tiles away and closes again; Zenith is told each time.
- What the first notes had wrong about Factorio: its reactor puts no light on the ground, its atomic bomb doesn't shake the screen (the
  camera effect is the white flash), some of its trees are called "Red tree" and "Brown tree", a gate has no state to show, and since
  1.1.15 its planners take only what is in sight on the map.
- Factorio measures reach to the edge of a thing's collision box, not to its middle: 2.7 tiles for ore, trees and rocks, 3 for Enter.

## The window runs

`python tools/look/planet_nauvis.py --out art-src/planets/nauvis/<folder>` builds one scene in both games and pictures the same places at the
same moment, all muted and off the screen: 28 stations at noon, 13 of them at dusk and at night too, six places as the map made them
(one through a whole day), ten things that happen, up to four pictures each, 21 windows and 15 cards. Pairs land in `pairs/` (left
Factorio, right Zenith, at the same scale); they show Factorio's graphics, so keep the folder in `art-src/`.

- `--part 1` is the land, `--part 2` everything else; each takes under ten minutes. `--only water,trees`: some of it only.
- `--stop-if-used` starts only after two minutes without keyboard and mouse and ends the run as soon as somebody touches them; every
  run waits for its turn at the window lock.
- `--headless`: no windows and no pictures; compares what each side holds at every station.

How midnight was measured: the mean brightness (0 to 255) of the left and right fifth of each picture, where no torch shines, for all five
planets with the same script (`art-src/planets/nauvis/midnight.py`, on this PC).

What three runs taught: Zenith is told the time of day once a second and eases over to it, so wait four seconds after changing it; ground
and trees a script changes reach Zenith only with their events; the screen's scaling makes Factorio's own window larger than asked, so
windows are pictured at the size the game says; Factorio shows a card only under a real mouse. The first run's noon pictures of enemies,
silo, vehicles, pipes and trains are too dark on Zenith's side for the first reason; `window1` has the right ones, and `window3` the events on
proper ground.

What looking closer at the pairs taught: they draw everything upright on Zenith's side 1.35 times too tall, so compare colours, places and
shapes on the ground, not heights; a cloud's shadow over a building makes it look too dark; and a character nobody has given a colour
counts as black, which took the brass off the turrets.

## Not tested

- Sound, the cards beside each other, pictures a second in a big base: rows under "Still to test".
- The pairs show the Factorio look with the Zenith pack and no add-ons. A download starts with the Zenith look, hills and the enemies'
  add-on; `--profile shipped` pictures that, but hills shift things, so those pictures can't be measured against the pairs.
- Achievements: whether things counted by mistake (`hand-made-counts`) reach them needs a player in Factorio.
- The rims round concrete and stone paths are missing; that is planned already (`paving-borders-034`).
