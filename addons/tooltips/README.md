# Tooltips

Requires Zenith add-on API 1.98. Place the tooltips folder or ZIP in the Zenith addons directory and enable Tooltips in Add-ons. The menu saves changes automatically. Disable it to restore both standard views.

The cursor covers all Factorio 2.1 and Space Age machines and buildings (assemblers, furnaces, recyclers, rocket silos, mining drills, pumpjacks, offshore pumps, labs/biolabs, agricultural towers, asteroid collectors, thrusters, captive biter spawners, resources, boilers/heat exchangers, steam/burner/fusion generators, nuclear/fusion reactors, heat pipes/interfaces, solar panels, accumulators, lightning attractors, electric poles, pipes/tanks/infinity pipes, pumps, chests/logistic/linked/infinity containers, roboports, landing pads, space platform hubs, cargo bays, inserters, loaders, belts/undergrounds/splitters, train stops, rail/chain signals, locomotives/wagons, cars/spidertrons, beacons, radars, all turrets, walls/gates/land mines, all 4 combinators, lamps, power switches, display panels, programmable speakers, and entity ghosts). Each building family shows concise visual icons, metrics, and status/fill bars with optional fluid temperature (off by default), a transport belt tooltip toggle (off by default), and a toggle for expanded buildings. The machine side panel keeps detailed stats for machines. Each section can be customized independently.

Run test.gd as a headless SceneTree script with Zenith's client project. Pass the ZIP path after -- to exercise the packaged add-on.

GPL-3.0. Uses Zenith UI helpers and the local player's game assets at runtime. No game assets are included.
