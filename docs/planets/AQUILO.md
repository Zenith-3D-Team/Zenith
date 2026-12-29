# Aquilo in Zenith

What works on Aquilo and how it was tested, against Factorio 2.1 with Space Age. What is wrong or missing is in the plan
"Aquilo" on the Agent Board (`docs/tracker/plans/planet-aquilo.json`).

**How to read "how":** *real game* = a real Factorio server with the bridge, played through the bridge's own messages, no window;
*headless client* = Zenith without a window, joined to that server; *window* = seen beside Factorio's own picture of the same place,
1920x1080, Zenith model pack, default settings, muted; *read* = only read in the code, not tried.

## What works

| What | How |
| --- | --- |
| Arriving: gravity 15, pressure 300, magnetic field 10, solar power 1 %, robots using five times the energy, a day of 20 minutes, nights never quite dark | real game |
| Coming to Aquilo five times beside belt loops that feed into their own start (they once crashed Zenith on landing), 22 changes of planet in all, every station of the test base visited: no crash, no error | headless client |
| The ground: every tile of the start island and of 17 kinds of snow, ice, ocean and frozen paving, 13,146 tiles, as the game has it; paving laid later too (but not ground that thaws, see the plan) | real game |
| Everything that stands at 21 places of the test base and the start island (some 2,000 things) is there in Zenith too | headless client |
| Ammonia ocean and brash ice stop you; you can walk on smooth ice | real game |
| Building: 14 kinds of buildings on 8 kinds of ground, each allowed or refused as in the game (ice carries chests, solar panels, poles, lamps and rails; everything else needs concrete, snow or foundation) | real game |
| Laying ice platform on the ocean and on brash ice, concrete on ice; landfill, foundation and concrete on the ocean are refused as in the game | real game |
| Mining the big and the huge iceberg: ice, ice platforms and lithium | real game |
| Pumpjacks on lithium brine and fluorine vents; refused on oil that lies on bare ice | real game |
| Which machines are frozen: the same as the game's own answer on every station, in the remote view and for a second player (up to 2000 things, see the plan) | real game |
| A frozen machine's window says "Frozen" (cryogenic plant, inserter, roboport, railgun turret) | real game |
| Temperatures of heat pipes, towers and reactors within 24 tiles, 15 to 1000 °C | real game |
| The whole chain running at once: ammonia separation, solid fuel, lithium, fluoroketone hot and cold, science pack, fusion power cells, quantum processors, ice platforms, lithium plate | real game |
| Two fusion reactors with four generators: windows with coolant and plasma, the plasma's temperature in millions of degrees | real game |
| Windows of the heating tower, reactor, heat exchanger, railgun and tesla turret, rocket silo, landing pad and tanks show the game's state, liquids and temperatures | real game |
| Liquids arrive with the game's own colours and temperatures: ammonia, ammoniacal solution, brine, fluorine, both fluoroketones, plasma | real game |
| Railgun in the hand and railgun turret: their shots reach the client | real game |
| Saving and loading: the same machines frozen, warm and at work as before | real game |
| The base from Nauvis in the remote view and back; the map opens | real game, headless client |
| Speed in the (small) test base: 60.0 updates and 60 pictures a second over a whole tour of it, slowest second 50; a tick takes about 3 of its 16.7 ms, bridge and all. Runs on a busy PC (51.7 to 58.5 updates) don't count | window, real game |
| Items on a frozen belt stand and on a warm one go round; where a belt is warm only in part they pile up at the same bends as in the game | window |
| Dusk and midnight are as light as in the game | window |
| The pictures of all kinds of snow, ice and frozen paving lie in the right places, with the small ice flakes and stones on them (their colour and edges: see the plan) | window |
| Zenith's windows of the cryogenic plant, fusion reactor, heating tower and railgun turret; the map of the base | window |
| Tesla, laser, gun, rocket and railgun turrets fire and hit (the railgun's streak runs the wrong way, see the plan) | window |
| Every machine, turret, vent and iceberg of the planet has a model (most from the built-in Placeholders pack) | headless client |
| The planet's wind, cracking ice, gusts, its music, and steps on snow, icy snow, ice and smooth ice are wired to the game's own files | headless client; steps only read |
| Ground pictures for the planet's 11 kinds of snow, dust and ice (`planet_ground_test.gd`), layered music (`layered_music_test.gd`) | headless client |

## Already in other plans

- **Factorio accuracy, wave 1** ("Plants grow, machines freeze, heat range shows"): frozen machines look like warm ones, and the
  heated area isn't shown while you hold or point at a heat pipe. Both still true. Seen in a window: in Factorio every frozen machine
  and belt is white with frost, the most telling sight on this planet; Zenith gets the data and draws nothing.
- **Factorio accuracy, later:**
  - the snowflake over frozen machines: Factorio shows it **only in Alt-mode** (a light blue triangle on every one); without Alt-mode there
    is none, though its red "no ammunition" signs show in the same picture;
  - heat glow by temperature: Factorio's pipes at 600 and 1000 °C are a little more orange by day; at midnight 600 °C glows dimly and
    1000 °C brightly. Zenith's are the same full orange at both, day and night;
  - heat exchangers' temperature (still not sent, measured here); recipes a planet forbids.
- **Factorio accuracy, checks:** each planet's air (for Aquilo answered here: row "Snow and ice are bluer"); railguns and plasma (answered:
  two rows here); tesla turrets: Factorio's arc is thick, forked and jumps from enemy to enemy, Zenith's is a thin straight line.
- **Factorio accuracy, decisions:** tanks have a window with the liquid's colour in Factorio, Zenith's have none by default.
- **Release 0.3.4:** the dark borders round concrete and stone paths ("raised blocks and segmented borders").
- **Nauvis:** the planet page and the inventory show wrong values on every planet: Aquilo's gravity as 1.5 and 15.0 m/s² (right: 15), the
  magnetic field in μT (right: %), robot energy usage as 5 (right: ×5; the inventory leaves it out). Factorio's page also lists exclusive
  recipes, what is found there, asteroids, the evolution factor and what unlocks the planet; Zenith's doesn't.
- **Fixed before and still fixed:** the crash on landing beside a belt loop (docs/progress/done.md, "Crash going to Aquilo").

## The window run

Done twice: every place in both games, then again for what went wrong (night taken too early, a loop that wasn't warm all round).
`python tools/look/planet_aquilo.py pictures` repeats it in about five minutes. It needs the base (`... base` makes it in half a minute: a
new map with Space Age, seed 123456, 13 stations and the planet's own island, vents and ocean). Zenith joins a server with it and takes
each place in Factorio's view (F6) and from close by, some windows and encyclopedia pages; then a Factorio of its own loads the same save
and takes the same places itself. Pictures land in the git-ignored `art-src/planets/aquilo/window` (`pair-<place>.png`: left Factorio,
right Zenith; `close-<place>.png`: Zenith; they show Factorio's graphics and stay out of the repository).

- It waits for the shared window lock and for five minutes without mouse or keyboard, and closes both games at the first input.
- `--only island,thaw,rail,window,page,card`, `--skip-factorio`, `--skip-zenith`: a part of it. `--dry`: the same tour without windows and pictures.
- `python tools/look/planet_aquilo.py check [--only thaw,limit]`: the checks behind this page, no window, about three minutes.
  Today `thaw` and `limit` fail: they are rows of the plan. In `heat` the heat exchangers fail: a row of Factorio accuracy, later.
- Muted, 1920x1080, Zenith model pack, no add-ons, ports 36500 to 36504. No save is touched but its own.
- Factorio's hover cards and machine windows stay shut for a script: those pictures show only the place.

## Good to know

- Heat pipes, heating towers and reactors warm only one tile around themselves. The practice world (`tools/mock_server.py
  --planet aquilo`) says 12 tiles for the tower and too little sun: its numbers don't match the game's.
- Factorio's cliffs don't exist on Aquilo; what looks like them are the huge lithium icebergs.
- Foundation can't be laid on the ammonia ocean, and stone paths can't be laid on ice: that is Factorio's rule, not a fault.
- A fusion generator has no window in Factorio either.
