"""Build self-contained, offline review pages and unified multi-batch hub."""
import argparse
import csv
import json
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

# Original and candidate marks by identity, mechanics, finish, animation, efficiency, integration.
BATCH_001_NOTES = {
    "pumpjack": ("Pumpjack", [19, 7, 10, 5, 8, 7], [22, 19, 11, 14, 13, 9],
        "The old crank and beam moved against stationary rods. A reducer now turns a counterbalanced crank. Twin pitmans rock the beam and a captured roller guides the well rod.",
        "The four-bar solve gives 0.651 tile of stroke. The polished rod stays at least 0.158 tile inside the guide. The largest measured pin separation is 0.000203 tile.",
        "Green enamel, dark iron bearings, oxide-red counterweights and a polished rod. Each outlet has its own supported flow line, valve body and full-size reducer.",
        "The rigid crosshead replaces a flexible bridle. The green is brighter than the old model and the narrow braces stretch the grain. One more moving part adds a draw per chunk."),
    "assembling-machine-1": ("Assembling machine 1", [19, 9, 10, 7, 8, 8], [20, 19, 11, 14, 13, 9],
        "The original gear rims overlapped and the tooling moved separately. A motor drives a 12-tooth pinion into a 24-tooth wheel. Its eccentric pushes a guided die across the south feed bed.",
        "The wheel turns at half speed in reverse. Its 0.14-tile throw produces 0.28 tile of travel. Sampled tooth edges stay 0.00387 tile apart or more.",
        "Riveted grey-green panels, polished guides, blackened die blocks, copper lines and a working lamp.",
        "The horizontal press replaces the sprite's upright hammer. The cleaner, more open work bed exposes the motion. Recipe items remain simulation-controlled."),
    "electric-furnace": ("Electric furnace", [16, 11, 10, 7, 10, 7], [22, 17, 12, 13, 13, 9],
        "The old heater nearly disappeared into its sloping mount. Three resistance loops now follow that plane. The rear bus feeds the insulated terminals and two direct-drive fans draw air through open wells.",
        "Swept blade envelopes leave 0.00877 tile of radial margin. The heater goes dark at idle and glows with the working flag.",
        "Teal sheet steel, ceramic insulators, copper contacts, refractory brick and a separate heat surface.",
        "The glowing coils indicate operation, not temperature. The blades catch bright periodic reflections. The new body retains more triangles at some distant zoom levels."),
    "steam-engine": ("Steam engine", [19, 6, 10, 5, 6, 8], [21, 19, 11, 14, 11, 9],
        "The old flywheel spun beside a stationary piston. Steam now enters at the end ports. A guided piston drives a crank wheel and a smaller dynamo pinion through a constant-length rod.",
        "A 0.42-tile stroke drives the 24 and 12 tooth pair at a -2 ratio. The exported rod deviates by at most 0.000147 tile at the sampled poses.",
        "Weathered grey jackets, dark cast feet and gunmetal gearing. The bronze is confined to the crank bearings. Both end fittings match the selected pipe family.",
        "The top relief valves stay fixed. The moving gear teeth add three draws per chunk and retain detail at distance. The wider factory view costs more GPU time despite the near-view reduction."),
    "centrifuge": ("Centrifuge", [19, 10, 9, 9, 7, 8], [21, 17, 12, 13, 14, 9],
        "The old drums used 126 small boxes for holes. A machined jacket now encloses each motor-driven basket. The retaining cones and drive keys turn under fixed yellow supports.",
        "The three rotors share a three-second clip. Their swept envelopes clear the rims by at least 0.0484 tile. The jacket holes use the surface maps.",
        "Perforated ivory shell, yellow support frames, polished bearing rings and a copper manifold.",
        "The holes give an opaque relief effect. The jacket pattern repeats at close range. The drive system is mostly enclosed.")
}

BATCH_003_NOTES = {
    "assembling-machine-2": ("Assembling machine 2", [18, 9, 10, 8, 8, 8], [23, 19, 14, 14, 14, 9],
        "Replaces the mismatched 0.29/0.24 placeholder ratio with an exposed 12-tooth pinion (-7 turns) driving a 14-tooth crank wheel (+6 turns) over 6.0s, linked via constant-length connecting rod to a guided tool carriage plus open-gantry vertical punch.",
        "Exact -12/14 gear ratio, 0.0040 tile min tooth gap, 1.11e-16 tile max connecting-rod error across 160 samples, and 0.050 tile minimum vertical punch clearance.",
        "Desaturated steel-blue ('vessel') slanted armour skirts, bolted cast-iron corner gussets, twin ribbed patina rear drums, chrome guide rails, and gated amber status lamp.",
        "Triangles cut 34.2% (7,232 -> 4,760), 225-machine GPU median 1.078 -> 0.941 ms, texture payload 12,288 -> 784 KiB. Front centre pocket stays low for dynamic pipe_covers."),
    "assembling-machine-3": ("Assembling machine 3", [18, 9, 10, 8, 8, 8], [23, 19, 14, 14, 14, 9],
        "Matches Factorio 2.1's muted olive-green chassis with bolted corner gussets, a 3-gear 12:14:12 front train (-7:+6:-7 turns over 6.0s), horizontal crank-slider carriage, and opposing front + rear guided vertical tool heads.",
        "Exact -12/14 mesh ratio across both tooth interfaces, 0.0040 tile min tooth gap, 1.11e-16 tile max rod-length error, and 0.050 tile minimum punch clearance.",
        "Muted olive armour skirts, oxidized steel interior deck, twin patina rear drums, copper service conduit, chrome guide posts, and gated working lamp.",
        "Triangles cut 31.9% (7,940 -> 5,404), 225-machine GPU median 1.168 -> 1.038 ms, texture payload 12,288 -> 818 KiB."),
    "chemical-plant": ("Chemical plant", [18, 8, 9, 4, 9, 8], [23, 19, 14, 14, 12, 9],
        "Replaces the lamp-only placeholder across all four directional variants with a top 12:24 agitator gear train (-2:+1 turns over 2.4s), constant-length dosing piston plunger, four full-size Zenith fluid couplings, and shutoff valve handwheels.",
        "All 16 port faces (4 directions x 4 ports) pass check_ports.py against Zenith.zip (axis error <= 1.5e-7, radius delta 1.8e-7). Max dosing-rod error 1.11e-16 tile; exhaust tip at z=2.74 leads next static z=2.02 for auto-chimney.",
        "Muted yellow-ochre reaction column, brown lower mixing vat with dark sight-glass window, cast-iron manifolds, red valve handwheels, and gated status lamp.",
        "Triangles 5,338 -> 5,540 (+3.8% from 12-bolt couplings and exposed gear train), texture payload 3,072 -> 710 KiB. 225-machine GPU median 0.689 -> 1.127 ms due to full bolted flanges and animated gears."),
    "oil-refinery": ("Oil refinery", [19, 8, 9, 6, 9, 8], [23, 19, 14, 14, 13, 9],
        "Replaces mismatched placeholder gears with a front-skid 12:24 charge-pump drive (-2:+1 turns over 2.4s), constrained crank-slider plunger, shrouded cooling fan, diagonal sight-glass condenser, service ladder/catwalk, and 5 full-size fluid couplings.",
        "All 5 ports (2 south inputs, 3 north outputs) pass check_ports.py against Zenith.zip (axis error <= 1.5e-7). Max pump-rod error 1.11e-16 tile, fan radial clearance 0.055 tile, flare crown z=3.92 clears tower z=3.36.",
        "Weathered steel jacket upper tower, brown/rust scrubbers, muted green hydrotreater vessel, dark glass condenser, refractory reboiler viewport with gated 'hot' glow, and status lamp.",
        "Triangles cut 6.8% (7,630 -> 7,110) despite adding 5 bolted 12-fastener couplings, texture payload 3,072 -> 717 KiB. 225-machine GPU median 1.272 -> 1.758 ms."),
    "lab": ("Lab", [19, 9, 9, 6, 10, 8], [23, 18, 14, 14, 12, 9],
        "Rebuilds the closed blue-box placeholder into an octagonal gunmetal-buttress plinth supporting an open-ribbed weathered-enamel geodesic dome, exposing an internal 12:24 carousel drive, 3 copper emitter arms, and counter-rotating upper collector ring.",
        "Exact -12/24 carousel gear ratio, 0.0040 tile min tooth gap, 0.343 tile emitter-to-dome clearance, and 0.134 tile collector vertical clearance.",
        "Weathered enamel geodesic struts, gunmetal buttresses, rust-oxide recessed vents, copper induction windings, and gated cyan research core.",
        "Triangles 2,616 -> 4,620 (+76.6% for open structural dome + internal mechanism), texture payload 3,072 -> 708 KiB. 225-machine GPU median 0.629 -> 0.997 ms."),
}

BATCH_004_NOTES = {
    "foundry": ("Foundry", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 14, 9],
        "Factorio-faithful 5x5 buttressed terracotta plinth and tall 2-stage blast furnace stack with bustle pipe & 4 blowpipes, top ore skip-hoist + twin tall vent towers (z=3.88), NE caged verdigris vessel, domed west cupola + cream awning + cast-plate shuttle, SW vent drum, twin front crucibles, and pre-canted SE tilting molten-metal PourLadle driven by a 12:24 gear train.",
        "Exact -12/24 gear ratio, 0.0040 tile min tooth gap, 0.52-tile linear cast-plate stroke, and canted ladle pour stream aligned over the right crucible.",
        "Factorio-matched weathered terracotta steel, verdigris housings, dark gunmetal hoist drum, two-tone rust blooms, soot streaks, and gated molten metal glow.",
        "Cut triangles 28.3% vs placeholder (10,826 -> 7,762 tris) while matching Factorio 2.1 tall blast-stack, skip-hoist, west cupola, and pouring ladle geometry."),
    "electromagnetic-plant": ("Electromagnetic plant", [16, 7, 9, 7, 6, 8], [24, 19, 14, 14, 14, 9],
        "4x4 dark plinth ringed by a corrugated rust-brown perimeter hose, NW finned heatsink + stepped North ribbed transformer + twin pressure pots, front toothed pit rail with 6 bogie clamps & 4 exposed rim cogs, 12:24 carousel drive, 5-ring copper pillar + smooth curved slate-blue & cream twin gantry arches + 3 staggered spires, glowing molten core inside 3 intersecting copper torus coils, and counter-rotating 3-arm FluxPods.",
        "Exact -12/24 carousel gear ratio, 0.0040 tile min tooth gap, and verified 3-arm FluxPods clearance inside the rotating twin arches across full rotation.",
        "Muted slate Fulgoran blue, dirty cream collector towers, tarnished copper windings, brass capacitors, moss side tank, and gated molten/arc emissives.",
        "Cut triangles 32.2% vs placeholder (14,502 -> 9,832 tris) while eliminating flat arch steps and matching Factorio 2.1 Fulgora gantry curvature and coil density."),
    "chemical-plant": ("Chemical plant", [18, 8, 9, 4, 9, 8], [24, 19, 14, 14, 14, 9],
        "4-direction Factorio geometry overhaul across all four orientations: central steel pump-valve turret, bolted upper vat collector pipe ring, compact flanged tee bridges across all 4 quadrants + ochre dome crown, compact central 12:24 agitator drive with constant-length dosing plunger, and wide unobstructed south-facing curved glass belly window in every direction.",
        "All 16 port faces (4 directions x 4 ports) pass check_ports.py against Zenith.zip; exact -12/24 gear ratio and constant-length dosing rod across 160 samples; chimney peak z=2.76 leads static z=2.48.",
        "Smooth ochre reaction vessel, weathered steel pipework, dark cast-iron saddles, smoky sight-glass pane, red shutoff handwheels, rust/soot grime, and gated status lamp.",
        "Clean 7,312 tris per variant (-26.9% below 10,000 budget) while eliminating corner pillar clutter and opening the south belly window."),
    "oil-refinery": ("Oil refinery", [19, 8, 9, 6, 9, 8], [24, 19, 14, 14, 14, 9],
        "4-direction Factorio geometry overhaul: slimmer taller distillation tower with external reflux risers, crenellated 8-fin flare burner crown + gallery ring, iron-strapped perimeter copper & green scrubbers, East porthole condenser, compact 12:24 front skid drive with twin rocker links, 5 Zenith couplings, and 12 multi-level pipe bridges across all four quadrants.",
        "All 5 fluid ports (2 south inputs, 3 north outputs) pass check_ports.py against Zenith.zip; exact -12/24 gear ratio, constant-length pump rod, fan radial clearance, and flare crown z=3.96.",
        "Weathered steel jacket tower, tarnished crossover ducts, rust-smooth scrubbers, muted moss tanks, soot/rust streaks, brass bushings, and gated 'hot' viewport & status lamp.",
        "Balanced 8,930 tris (-10.7% below 10,000 budget) with high pipe density and faithful North/East/South/West silhouettes."),
}

BATCH_005_NOTES = {
    "boiler": ("Boiler", [17, 6, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "4-directional 3x2 riveted weathered tarnish/grey horizontal thermal drum with domed end bells, iconic NW tapered smokestack chimney, sloping cast-iron south firebox over molten embers, SE header riser, copper feed lines, 3 Zenith couplings, and a 12:24 draft-damper linkage.",
        "All 12 directional fluid ports (4 dirs x W/E/N) pass check_ports.py; exact -12/24 gear ratio and constant-length draft-damper crank slider.",
        "Muted weathered tarnish boiler plate, dull cast-iron cradle/grate, grey dome caps, copper feed lines, and gated molten firebox glow.",
        "Cut triangles 21.0% vs placeholder (7,136 -> 5,638 tris) cleanly inside 3x2 overhang with authentic directional variants."),
    "heat-exchanger": ("Heat exchanger", [17, 6, 8, 4, 8, 8], [24, 19, 14, 14, 15, 9],
        "3x2 weathered tarnish/grey thermal pressure drum sharing Factorio's boiler silhouette, NW pressure accumulator dome + braided blue & yellow sensor cables, raised twin copper serpentine radiator windows, SE sight cap, 3 Zenith couplings, central twin-tube copper heat-pipe interface matching nuclear.py, and 12:24 relief valve gear.",
        "All 3 fluid ports (W/E water + N steam) pass check_ports.py; twin south copper heat pipes align at (0, -1.0, 0.075); exact -12/24 regulator gear ratio.",
        "Tarnish/grey drum plate, cast-iron saddles, bare copper heat-pipe & serpentine coils, blue/ochre cables, and gated thermal glow.",
        "Cut triangles 13.5% vs placeholder (7,332 -> 6,342 tris) with raised serpentine windows and true heat-pipe seating."),
    "steam-turbine": ("Steam turbine", [18, 7, 9, 6, 9, 8], [24, 19, 14, 14, 14, 9],
        "3x5 Factorio turbine hall with weathered cream intake shroud ring housing a 20-blade dark iron rotor fan, pale cream/tarnish midsection flanked by twin corrugated copper cooling loops, East finned cabinet, West governor 12:24 gear train, 3 stepped concentric exhaust cones, and opposed N/S Zenith couplings.",
        "Both N/S fluid ports pass check_ports.py; verified 0.08-tile fan blade tip clearance inside cowl wall and exact -12/24 governor gear mesh.",
        "Weathered cream shroud/casing, desaturated tarnish stator cones, corrugated copper manifolds, oiled iron blades, and cast-iron cradle.",
        "Cut triangles 5.4% vs placeholder (6,252 -> 5,916 tris) matching Factorio 2.1 HR steam-turbine-V/H geometry."),
    "pump": ("Pump", [16, 7, 8, 7, 8, 8], [23, 19, 14, 14, 15, 9],
        "Compact 1x2 inline reciprocating pump with heavy cast-iron base frame inside the exact tile footprint, twin slotted cylinder barrels with unobstructed top inspection slots revealing opposing brass/copper pistons stroking 180 degrees out of phase, twin fat corrugated copper bypass loops, lower side 12:24 crank drive, and opposed N/S Zenith couplings.",
        "Both N/S fluid ports pass check_ports.py; opposing crank-slider pistons verified constant-length inside cylinder bores with side 12:24 gear mesh.",
        "Cast-iron saddle, weathered steel barrels, brass/copper pistons, corrugated copper loops, and oiled frame rails.",
        "Cut triangles 7.4% vs placeholder (3,384 -> 3,132 tris) cleanly within 1x2 footprint with unobstructed piston view."),
    "radar": ("Radar", [17, 7, 8, 7, 7, 9], [24, 19, 14, 14, 15, 9],
        "3x3 radar tower on 4 splayed riveted steel spider legs with X-truss side aprons, armored octagonal deck, East twin transformer drums, stationary 12-tooth azimuth pinion driving a 36-tooth turntable ring gear, curved parabolic slatted dish with muted bronze-gold bezel frame, feedhorn + 3 tension guy-rods, and gated arc beacon.",
        "Exact -12/36 azimuth gear ratio (+1 turn turret / -3 turns pinion) with verified pitch mesh and full 360-degree seamless sweep.",
        "Charcoal riveted trusswork, muted tarnish/grey reflector panels, weathered bronze-gold dish border, copper transformer bus, and gated arc beacon.",
        "Cut triangles 58.1% vs placeholder (9,714 -> 4,068 tris) while exposing true azimuth gear drive and parabolic dish structure."),
}

BATCH_006_NOTES = {
    "nuclear-reactor": ("Nuclear reactor", [18, 7, 9, 6, 8, 8], [24, 19, 14, 14, 14, 9],
        "5x5 riveted olive-khaki spherical containment dome seated low on an octagonal cast-iron plinth with 12 low-profile twin copper perimeter heat ports, twin fat corrugated brown east hoses with bolted steel collars, three snug crimson front hoses, two emerald-green west viewport hatches, SE steel containment tank, and exposed south 10:20 coolant pump gears.",
        "Exact -10/20 coolant pump gear ratio, seam-free triangle-wave dome UV mapping, zero halo ring, and ground-level heat-pipe junction alignment matching reactor-pipes.png.",
        "Factorio-calibrated olive-khaki hull plating, oxidized dark brown corrugated hoses, muted crimson front lines, cast-iron base, and gated emerald-green viewport glow.",
        "Cut triangles 14.6% vs placeholder (9,330 -> 7,972 tris) while replacing cyan halo artifacts with riveted steel weld seams, bolted hose flanges, and live pump gears."),
    "accumulator": ("Accumulator", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 14, 9],
        "2x2 low diagonal-truss cast-iron crate cradling four brushed blue-grey steel capacitor cans with stepped turret caps, central riveted bus bridge carrying twin ceramic blocks, four arched muted-yellow jumpers, perimeter-routed red/blue wires to four braced corner ceramic insulator posts, and gated active HV charge arc.",
        "Exact corner post height step (rear taller than front per Factorio HR sprite), clean red/blue perimeter routing without top crossings, and pulsing HV arc filament clearance.",
        "Brushed blue-grey capacitor steel, dark cast-iron truss crate, ceramic insulators, muted ochre jumpers, copper/brass studs, and gated electric arc emissive.",
        "Matched Factorio 2.1 HR silhouette cleanly at 3,664 tris (+4.8% vs placeholder 3,496 tris for full individual jumper/wire tubes and HV arc)."),
    "solar-panel": ("Solar panel", [17, 7, 8, 4, 9, 8], [24, 19, 14, 14, 15, 9],
        "3x3 array of four parallel north-south solar louvers side-by-side (14.7 deg tilt, 36.0 deg bank), each divided by six cross-mullions into seven deep ocean-blue photovoltaic wafer panes inside brushed steel rails on bolted ground stanchions, south claw brackets, and tucked torque-tube drive gear.",
        "All 4 louvers preserve exact R(X, 14.7) * R(Y, -36) Factorio silhouette at t=0 within 2.72 x 2.78 tiles (< 3x3), rocking smoothly +/-4.2 deg over 2.0s.",
        "Deep ocean-blue photovoltaic wafer texture with diagonal gridlines, brushed steel mullions, charcoal rear spines, and dark cast-iron anchor brackets.",
        "Lean 1,488 tris (+24.0% vs flat 1,200-tri placeholder) adding 7-cell steel mullions, grounded torque stanchions, and active sun-tracking drive."),
    "medium-electric-pole": ("Medium electric pole", [18, 7, 8, 4, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 tall leaning diamond-section lattice tower in dark weathered rust-brown iron with inner dark shadow core, east triangular base gusset plate, diamond head cage, exact POLE_POINTS double-shed ceramic insulators, and wind-swaying draped red/green/copper under-head jumper loops.",
        "Ceramic insulators hit exact client/scripts/world/wires.gd POLE_POINTS: w=(0.234,0,4.947), r=(0.672,0,4.480), g=(-0.234,0,4.620); rigid tower keeps world wire anchor points stationary.",
        "Heavy rust-weathered iron lattice, dark shadow core, charcoal footing & gusset, white ceramic insulator sheds, copper caps, and red/green jumper insulation.",
        "2,052 tris (+15.5% vs 1,776-tri static placeholder) adding full 4-way Factorio HR jumper harness and animated harmonic damper."),
    "big-electric-pole": ("Big electric pole", [18, 7, 8, 4, 8, 8], [24, 19, 14, 14, 15, 9],
        "2x2 tall splayed four-leg transmission pylon in weathered dark blue-grey oxidized steel with corner gusset feet, lower knee X-trusses, tapered upper X-braced shaft, twin ladder crossarms with vertical end hangers, exact POLE_POINTS insulators, and swaying draped upper jumpers.",
        "Ceramic insulators hit exact wires.gd POLE_POINTS: w=(0.0,0,5.784), r=(0.906,0,4.967), g=(-0.906,0,4.967); swaying jumper loops preserve rigid tower & wire endpoints.",
        "Oxidized blue-grey pylon steel, brushed steel crossarms, charcoal anchor plates, white ceramic sheds, and red/green/copper jumper cables.",
        "2,568 tris (+10.3% vs 2,328-tri static placeholder) recovering cool blue-steel Factorio contrast, lower arm tie-rods, and articulated jumpers."),
}

BATCH_007_NOTES = {
    "substation": ("Substation", [18, 7, 9, 4, 8, 8], [24, 19, 14, 14, 15, 9],
        "2x2 weathered slate-blue transformer block with dark front radiator grille, three stepped horizontal coils, west oil drums, NW exposed CoolerFan intake, NE finned cooler cabinet, colorful orange/green/red feeder cables, 4-leg oxidized steel tower, and exact POLE_POINTS ceramic insulators.",
        "Insulators match exact wires.gd POLE_POINTS: w=(0.0,0,4.316), r=(0.688,0,4.083), g=(-0.656,0,4.130); rotating CoolerFan and swaying HeadJumpers preserve fixed insulator tips.",
        "Slate Fulgora-blue transformer steel, brushed cap_steel drums, oxidized pylon_steel lattice, charcoal radiator grille, and white ceramic sheds.",
        "2,584 tris (+25.0% vs 2,068-tri static placeholder) adding active cooler fan, full R/G/O cable harnesses, and articulated jumpers."),
    "beacon": ("Beacon", [18, 7, 8, 6, 7, 8], [24, 19, 14, 14, 15, 9],
        "3x3 low asymmetric octagonal steel pit packed with 8 swirling corrugated bronze-brown hoses, 4 tan cable bundles, 5 crimson feeder loops arching over the rim, central hub under 8 arched steel spider fins, recessed counter-rotating cyan emitter collar, and rotating ribbed spire mast.",
        "Exact octagonal footprint (2.93 x 2.84 <= 3x3) eliminating the off-model green trapezoid placeholder; mast and recessed emitter rotate continuously with zero fin interference.",
        "Weathered collar/steel pit walls, corrugated dark bronze-brown hoses, muted crimson leads, dark black pit floor, and gated cyan emitter core.",
        "Cut triangles 42.3% vs placeholder (8,220 -> 4,744 tris) while filling the open pit with dense corrugated Factorio hoses and animated ribbed emitter mast."),
    "roboport": ("Roboport", [18, 7, 9, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "4x4 octagonal weathered grey/ochre body with sloped shoulder, open bolted bronze-ochre top hatch pit framing two articulated recessed sliding split hatch doors (DoorNorth/DoorSouth), SW louvered cabinet & front compressor drum/copper lines, rear lattice antenna mast, and 4 folded corner blue charging-arm trusses.",
        "Open annular top deck cleanly exposes recessed hatch bay and +/-0.26-tile sliding split doors; four blue arm trusses stay within 3.71 x 3.49 <= 4x4 + 0.3 overhang.",
        "Weathered tarnish grey hull, ochre_smooth industrial trim bands, bolted brass bezel, slate fulgora_blue corner channel arms, steel A-frames, and gated arc tips.",
        "Cut triangles 36.1% vs placeholder (5,344 -> 3,412 tris) while faithfully matching Factorio 2.1 HR octagonal bay doors and corner charging arms."),
    "storage-tank": ("Storage tank", [18, 7, 8, 4, 8, 8], [24, 19, 14, 14, 15, 9],
        "3x3 weathered grey-bronze cylindrical drum on dark charcoal skirt with shallow riveted conical lid (planar UV mapped to avoid radial streaks), central hatch + top FlowVane, asymmetric steel breather pipes to NW/SE manifold columns, south sight-glass window, and 4 Zenith pipe couplings.",
        "All 4 fluid ports (N/W/S/E) pass check_ports.py and art_ports.gd against Zenith.zip; rotating NW/SE shutoff handwheels and top FlowVane remain inside 3.00 x 3.00 footprint.",
        "Oxidized tank_steel body & planar lid, cast-iron weld bands and riser manifolds, glass sight window, and red shutoff valve handwheels.",
        "4,272 tris (replacing 2,684-tri placeholder with full 12-bolt Zenith couplings, NW/SE valve risers, planar-mapped conical roof, and live valves)."),
    "offshore-pump": ("Offshore pump", [18, 7, 9, 6, 7, 8], [24, 19, 14, 14, 15, 9],
        "4-directional shoreline reciprocating pump (offshore-pump{,-east,-south,-west}) with twin tarnished slotted cylinder barrels exposing 180-deg out-of-phase brass/ivory pistons, exposed 10:14 side drive gears, corrugated brown intake/outlet hoses, curved yellow horseshoe intake collar, and exact south/land Zenith outlet coupling.",
        "All 4 directional GLBs pass check_ports.py and art_ports.gd (including _port_axis ground-link alignment) against Zenith.zip; exact -10/14 gear mesh ratio with 0.11-tile opposing piston stroke.",
        "Tarnished dark barrel steel, cast-iron bands and side plates, corrugated hose_brown manifolds, weathered ochre_smooth intake guard, and brass/ivory pistons.",
        "Cut triangles 65.8% vs placeholder (7,036 -> 2,406 tris per directional GLB) with clean gear mesh, open piston slots, and zero port overhang."),
}

BATCH_008_NOTES = {
    "arithmetic-combinator": ("Arithmetic combinator", [17, 7, 9, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x2 Factorio slate-blue sloped housing with dual front terminal pods, angled R/G ceramic insulators, 4x4 top logic pin array under steel strap clamps, louvered vent plate, cyan indicator dome, west brass bellows hose, rear crossbar R/G insulators, and pulsing StatusPulse LEDs.",
        "Matched Factorio 2.1 HR arithmetic-combinator silhouette across all 4 directions within [1.00, 0.69, 1.41] bounds with 2.0s scattered 'always' StatusPulse.",
        "Weathered vessel slate-blue body, gunmetal clamps, brass bellows conduit, ceramic insulators, and gated cyan/signal_red/lime LEDs.",
        "Cut triangles 46.7% vs placeholder (2,628 -> 1,402 tris) while adding full 4x4 pin matrix and dual terminal insulators."),
    "decider-combinator": ("Decider combinator", [17, 7, 9, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x2 weathered ochre comparator chassis with dual front terminal pods, 4x4 comparator pin matrix, east relay cabinet with clamped brass bellows conduit, cyan dome, rear crossbar R/G ceramic insulators, and pulsing ComparatorPulse indicator LEDs.",
        "Matched Factorio 2.1 HR decider-combinator proportions within [0.98, 0.81, 1.47] bounds with 2.0s scattered 'always' ComparatorPulse.",
        "Ochre_smooth comparator hull, tarnish/iron base hardware, brass conduit, ceramic insulators, and gated signal_red/lime/cyan LEDs.",
        "Cut triangles 51.9% vs placeholder (2,820 -> 1,356 tris) with crisp top pin array and east relay detail."),
    "constant-combinator": ("Constant combinator", [17, 7, 9, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 crimson sloped switch housing with louvered side plates, slotted top deck with studs, clamped arched ochre bellows across south slope, cyan status dome, rear crossbar R/G posts, and pulsing SignalPulse.",
        "Matched Factorio 2.1 HR constant-combinator geometry within 1x1 [0.91, 0.79, 0.92] footprint and 2.0s SignalPulse cycle.",
        "Weathered red casing, steel side louvers, ochre bellows tube, ceramic wire posts, and gated signal_red/lime/cyan lamps.",
        "Cut triangles 42.4% vs placeholder (1,416 -> 816 tris) with crisp beveled switch deck and clamped conduit."),
    "small-lamp": ("Small lamp", [17, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 chamfered cast-iron & steel pedestal with 8 tapered vertical buttress ribs, wide flat mounting flange with 4 corner copper bolts, charcoal dome gasket, east terminal box with vertical copper wire post, and smoothly lofted frosted rounded-square glass dome reaching exact 0.60 height for lamp_lights.gd.",
        "Exact 0.60 height match for client/scripts/world/lamp_lights.gd (which handles live night/always-on white and colored glow cards) with smooth outward vertex normals and planar crown UVs.",
        "Cast-iron recessed core, weathered steel flange and ribs, copper corner bolts and wire pin, charcoal gasket, and unrusted frosted concrete-grey glass dome.",
        "Single-surface 606 tris (+26.2% vs crude 480-tri box placeholder; drops to 302 at 32 px and 100 at <= 4 px LODs) for clean Factorio 2.1 HR rounded-dome silhouette."),
    "programmable-speaker": ("Programmable speaker", [17, 7, 9, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 two-tier riveted iron/tarnish cylinder pedestal with four cast buttresses and terminal cabinet supporting a tall tapered steel mast wrapped in R/G spirals to three radial flared acoustic horns with charcoal throats and oscillating HornPulse diaphragms.",
        "Tall 3.55-tile acoustic mast with 3-horn cluster and phase-plug/cap HornPulse cycle matching Factorio 2.1 programmable-speaker HR sprite.",
        "Weathered tarnish/iron base, steel mast, flared tarnish horn bells, charcoal throats, and gated signal_red beacon cap.",
        "1,016 tris (-0.4% vs 1,020-tri placeholder) replacing crude box mast with true 3-horn acoustic array with solid dark horn bell cavities."),
}

BATCH_009_NOTES = {
    "crusher": ("Crusher", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "Directional 2x3 (crusher) & 3x2 (crusher-east) Space Age armored off-white frame exposing twin counter-rotating spiked iron crusher rollers (DrumN/DrumS), exposed 12:12 drum gears meshing into a 12:18 side flywheel DriveGear, and corrugated brown exhaust arch.",
        "Exact -12/12 opposite drum rotation and -12/18 side DriveGear mesh over 1.6s loop with tooth clearance; crusher and crusher-east variants fit exact 2x3 / 3x2 bounds.",
        "Weathered fulgora_cream/enamel frame, cast-iron spiked drums, oxidized bronze gears, and hose_brown exhaust arch.",
        "Clean 3,276 tris (crusher) / 2,974 tris (crusher-east) with true meshing drive gears and exposed rock-crushing cavity."),
    "recycler": ("Recycler", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "2x4 angled weathered steel/cream reverse-assembler shredder housing with three counter-rotating shredder shafts, crank-slider reciprocating discharge drum and panel, exposed side drive gear, corrugated exhaust duct, and gated cyan status lamp.",
        "Matched Factorio 2.1 recycler N-direction sprite within [2.13, 2.44, 3.98] footprint; crank-slider RecyclerDrum & triple shredder rollers cycle seamlessly over 1.2s.",
        "Weathered fulgora_cream/tarnish casing, dark iron shredder teeth, hose_brown chute duct, and gated cyan working lamp.",
        "Cut triangles 28.2% vs placeholder (5,794 -> 4,162 tris) with grounded crank-slider discharge mechanism."),
    "big-mining-drill": ("Big mining drill", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "Massive 5x5 Vulcanus gunmetal/tarnish gantry drill on four heavy tracked wheel bogies, arched overhead tungsten truss, north aggregate output chute, exposed 12:24 top planetary drive driving a multi-flute conical DrillHead, and 4 Zenith fluid couplings.",
        "All 4 fluid ports (W, E, SW, SE) pass check_ports.py against Zenith.zip (40 pairs); exact -12/24 pinion-to-drillhead rotation over 2.0s loop.",
        "Dark iron/tarnish tracked armor, steel truss frames, copper/brass hydraulic lines, tungstite flute cones, and bolted pipe couplings.",
        "Cut triangles 15.1% vs placeholder (8,612 -> 7,308 tris) including full 12-bolt Zenith couplings, drum structural ribs, and four tracked bogies."),
    "cryogenic-plant": ("Cryogenic plant", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "5x5 Aquilo cream/slate reactor plant with frosted cap_steel & cyan heat-exchanger towers, frosted overhead manifold pipes, reciprocating CryoDrawer/CryoHatch access doors, 12:24 compressor flywheel drive, central glowing gauge, and 6 Zenith fluid couplings.",
        "All 6 fluid ports (3 North + 3 South) pass check_ports.py against Zenith.zip (60 pairs); 12:24 flywheel mesh and drawer stroke synchronize cleanly over 3.2s.",
        "Weathered cream hull panels, frosted cap_steel cryogenic drums, tarnished copper loops, glass gauge bezel, and gated cyan thermal indicator.",
        "Cut triangles 44.7% vs placeholder (13,994 -> 7,736 tris) with full 6-port Zenith compliance and animated compressor mechanism."),
    "biochamber": ("Biochamber", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "3x3 Gleba chitin-bronze and olive pentagonal incubator cradling a translucent glass dome over a glowing lime/reactor_glow agitator core, dual pulsing peristaltic bellows (BioBellowsW/E), top ventilation BioFan louver, and 4 Zenith fluid couplings.",
        "All 4 fluid ports (2 North + 2 South) pass check_ports.py against Zenith.zip (40 pairs); BioAgitator, BioFan, and opposing BioBellows cycle cleanly over 2.4s.",
        "Olive/moss biomechanical hull, terracotta chitin trim, smoked glass dome, peristaltic hose_brown tubes, and gated reactor_glow/lime chamber.",
        "Cut triangles 47.3% vs placeholder (10,470 -> 5,520 tris) while eliminating mesh bloat on the incubator dome and bellows."),
}

BATCH_010_NOTES = {
    "asteroid-collector": ("Asteroid collector", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "3x3 octagonal gimbal platform turret with cream/gunmetal hinged collector head, articulated dual pincer jaws, 4-link segmented reach boom preserving exact anim_reach_collector_* node pivots for collectors.gd, cable umbilical, and armored hopper chute.",
        "Exact preservation of all client/scripts/world/collectors.gd reach pivots (head [0.02,1.15,-1.5], claw_l/r, link_a..x) within [2.86, 4.69, 3.81] bounds.",
        "Weathered fulgora_cream arm shields, dark iron platform deck, cap_steel actuator links, ochre hazard cuffs, and copper cable harness.",
        "Cut triangles 49.8% vs placeholder (9,978 -> 5,004 tris) while sharpening articulated claw/boom silhouette and armored cheek shrouds."),
    "thruster": ("Thruster", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "4x5 space-platform propulsion assembly with overhanging south nozzle apron, dense turbopump spine, copper/brown propellant manifolds, gimbal pistons, ribbed regenerative bell nozzle with heat-blued petaled skirt, inner flame/plume glow hooks, and 4 side Zenith couplings.",
        "All 4 fuel/oxidizer fluid ports pass check_ports.py against Zenith.zip (40 pairs); exact south overhang to Z=+9.19 and preserved anim_glow_flame/plume nodes.",
        "Cream turbopump armor, oxidized cap_steel heat-blued bell petals, dark iron ribs, hose_brown propellant lines, and gated molten/arc nozzle glow.",
        "Cut triangles 46.7% vs placeholder (13,702 -> 7,310 tris) while resolving fine turbopump manifolds, bell nozzle throat, and 4 bolted couplings."),
    "agricultural-tower": ("Agricultural tower", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "3x3 Gleba hexagonal moss/bronze anchor pedestal, perimeter hydraulic stabilizer jacks, rotating 360-deg lattice gantry tower (CraneTurret), cantilevered articulated planter boom arm, suspended grabber head, soil light sensor, and slow 16.0s harvest sweep.",
        "Clean 360-deg CraneTurret harvest rotation over 16.0s inside [3.16, 4.68, 3.18] envelope matching Factorio 2.1 Gleba agricultural tower HR silhouette.",
        "Moss/olive painted truss tower, weathered bronze-iron stabilizer base, gunmetal boom pistons, and gated lime planter beacon.",
        "Cut triangles 59.3% vs placeholder (12,308 -> 5,012 tris) replacing dense blocky placeholder with crisp crane lattice."),
    "biolab": ("Biolab", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "5x5 Gleba armored octagonal research complex with pulsing central organic-metallic chamber bellows, 4 orbiting oscillating bio-sample vials (VialFW/FE/BW/BE), roof CoolerFan turbine, perimeter peristaltic pipes, and gated bio-luminescent dome core.",
        "Exact [4.84, 2.44, 5.36] Factorio 2.1 footprint with synchronized 2.667s Bellows pump, 4 vertical vial strokes, and CoolerFan rotation.",
        "Chitinous cream/moss carapace plates, iron struts, frosted glass vials, hose_brown conduits, and gated lime/cyan bio-luminescence.",
        "Cut triangles 50.4% vs placeholder (12,318 -> 6,114 tris) with cleaner orbital vial rigs and animated central bellows."),
    "train-stop": ("Train stop", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "2x2 east-mounted railway control cabinet with pressure gauges & R/G indicators supporting a riveted vertical lattice mast and cantilevered overhead gantry arm spanning west (X=-2.84) over the rails with hanging station nameboard, twin lamps, and beacon.",
        "Exact placeholder envelope X:[-2.84, 0.70] Y:[0, 4.75] Z:[-0.78, 1.28] preserving track clearance and overhead signal lamp visibility.",
        "Weathered tarnish gantry steel, faded safety yellow accent stripes, cast-iron base box, ceramic beacon insulators, and gated lamp/signal_red indicators.",
        "Cut triangles 6.5% vs placeholder (3,124 -> 2,920 tris) with sharp open lattice gantry and cabinet instrumentation."),
}

BATCH_011_NOTES = {
    "space-platform-hub": ("Space platform hub", [16, 7, 8, 5, 6, 8], [24, 19, 14, 14, 15, 9],
        "8x8 asymmetric Factorio aerospace command hub with NW elevated glass-view cockpit & antennas (anim_glow_cockpit), NE deep recessed circular cargo pit lined with copper conduits, SE radar dish & console deck (anim_glow_panel), and SW yellow-trimmed cargo pit with 3 hatch lids.",
        "Preserves exact HubUpperLid, HubLowerLidNE, and HubLowerLidSW hatch pivots triggered by cargo-pod proximity plus anim_glow_cockpit/panel hooks.",
        "Aerospace fulgora_cream hull plating, dark recessed iron cargo pit, ochre hatch safety rims, copper/crimson conduits, and gated blue cockpit glow.",
        "Cut triangles 56.3% vs placeholder (19,146 -> 8,364 tris) while adding deep recessed cargo bay interiors and dish telemetry."),
    "cargo-bay": ("Cargo bay", [17, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "4x4 Factorio modular cargo storage bay (plus all 12 autotile wall/corner/inner connection GLBs) with weathered cream/ochre octagonal armor deck, recessed cargo pit, sliding BayHatch panel triggered by cargo-pod proximity, and seamless neighbor skirts.",
        "All 13 modular GLBs (cargo-bay + 4 wall + 4 corner + 4 inner) match Factorio tile seams and preserve sliding BayHatch animation trigger.",
        "Weathered fulgora_cream hull deck, muted ochre hazard borders, dark cast-iron pit walls, gunmetal rails, and cyan dock lights.",
        "Cut base triangles 48.9% vs placeholder (4,252 -> 2,172 tris) with full 13-piece modular seam continuity."),
    "rail-signal": ("Rail signal", [17, 7, 9, 5, 9, 8], [24, 19, 14, 14, 15, 9],
        "Compact bolted cast-iron trackside post cradling a hooded 3-aspect vertical railway signal head with recessed visor cowls and preserved anim_lit_green, anim_lit_yellow, and anim_lit_red lens meshes driven live by Zenith's block state.",
        "Exact [0.77, 1.25, 0.46] footprint and all 3 anim_lit_* mesh nodes verified intact for live block-aspect switching.",
        "Weathered cast iron pedestal, charcoal signal hoods, steel mounting bracket, and high-contrast lime/lamp/signal_red aspect lenses.",
        "912 tris (-30.9% vs 1,320-tri placeholder) giving crisp hooded lenses at railside zoom."),
    "rail-chain-signal": ("Rail chain signal", [17, 7, 9, 5, 9, 8], [24, 19, 14, 14, 15, 9],
        "Low-profile diagonal/quad hooded cast-iron chain-signal housing mounted on bolted trackside plinth preserving anim_lit_blue, anim_lit_green, anim_lit_yellow, and anim_lit_red lens meshes for live Zenith multi-aspect path signaling.",
        "Exact [0.71, 0.68, 0.39] footprint and all 4 anim_lit_* mesh nodes verified intact for live chain-signal aspect states.",
        "Cast iron plinth, charcoal visor cowls, steel fasteners, and gated arc/lime/lamp/signal_red aspect lenses.",
        "Cut triangles 8.3% vs placeholder (772 -> 708 tris) with clean four-lens hooded bezel."),
    "heat-pipe": ("Heat pipe", [17, 8, 8, 5, 9, 8], [24, 19, 14, 14, 15, 9],
        "Complete 17-piece modular Factorio thermal bus kit (heat-pipe + straight/ending/corner/t/cross variants) featuring twin square-section copper conductors under riveted diamond treadplates, 0.40-wide seam collars, and recessed 'hot' thermal glow fins for HEAT_STATE_TYPES.",
        "All 17 pieces span exact [-0.5, +0.5] tile seams with aligned conductor profiles and preserved 'hot' material group for live temperature glow.",
        "Conductive copper plates, weathered iron seam collars, brass rivets, and heat-responsive 'hot' inner copper fins.",
        "Compact 184-440 tris per variant preserving high-count nuclear thermal bus batching performance."),
}

BATCH_012_NOTES = {
    "wooden-chest": ("Wooden chest", [18, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 weathered timber crate replacing Wube3DP with flat low-pitched twin plank lid bays, riveted iron corner bands, ridge hinges, and south brass latch clasp.",
        "Static 1x1 footprint [-0.47, 0.47], height 0.58-0.61, single-surface alloy PBR atlas matching Factorio 2.1 HR wooden-chest.",
        "Weathered wood and brown planks with iron straps, steel bolt heads, and brass latch hardware.",
        "Lean 772 tris (-46.9% vs Wube3DP 1,454 tris) with low-profile timber silhouette."),
    "iron-chest": ("Iron chest", [18, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 riveted dark industrial iron/steel storage chest replacing Wube3DP with tapered armor walls, recessed framed lid, corner brackets, and top carry handle.",
        "Static 1x1 footprint [-0.486, 0.486], height 0.656, single-surface alloy PBR atlas matching Factorio 2.1 HR iron-chest.",
        "Dark weathered iron body, brushed steel bevel rails, copper base studs, and oxidized tarnish panels.",
        "Lean 752 tris (-48.3% vs Wube3DP 1,454 tris) for high-count factory buffers."),
    "steel-chest": ("Steel chest", [18, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 heavy ribbed steel strongbox replacing Wube3DP with raised corner armor rails, vertical stiffening ribs, cap_steel lid bars, and brass front lock clasp.",
        "Static 1x1 footprint [-0.488, 0.492], height 0.760, single-surface alloy PBR atlas matching Factorio 2.1 HR steel-chest.",
        "Weathered steel frame, blue-grey cap_steel ribs, iron base armor, and brass lock hardware.",
        "960 tris (-34.0% vs Wube3DP 1,454 tris) with bold Factorio HR vertical rib read."),
    "small-electric-pole": ("Small electric pole", [18, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 weathered timber utility pole replacing Wube3DP with cast-iron anchor footing, sloped knee braces, north crossarm, R/G/copper jumper leads, and 3 double-shed ceramic insulators.",
        "Rigid static tie grooves match exact client/scripts/world/wires.gd POLE_POINTS Z-up: w=(0.02,0.18,3.98), r=(0.46,0.18,3.98), g=(-0.38,0.18,3.98).",
        "Weathered wood/ochre timber shaft, iron base collar, steel crossarm straps, and white ceramic insulator sheds.",
        "1,100 tris (-24.2% vs Wube3DP 1,452 tris) with zero degenerate insulator cap triangles."),
    "stone-furnace": ("Stone furnace", [18, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "2x2 tapered stone-masonry kiln pyramid replacing Wube3DP with coursed weathered ashlar blocks, lower moss weathering, battered corner buttresses, charcoal chimney rim, and open south firebox mouth.",
        "Firebox aligned cleanly with working_glow.gd Z-up (0.0, -0.74, 0.30) with recessed hot/molten ember coals inside the tunnel.",
        "Muted tarnish/patina/scale stone masonry, lower moss/olive courses, charcoal flue lining, and gated ember glow.",
        "1,054 tris (-89.1% vs Wube3DP 9,698 tris) preserving classic Factorio stone kiln silhouette."),
}

BATCH_013_NOTES = {
    "active-provider-chest": ("Active provider chest", [18, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 heavy tapered steel logistic chassis replacing Wube3DP with deep purple rain-louvered walls, planar-mapped top deck, corner brass bolts, side grab handles, and split iris hatches.",
        "Preserves anim_hatch_w and anim_hatch_e nodes split strictly at x=0 with no baked looping clip; planar top UVs eliminate radial spoke seams.",
        "Deep Factorio purple (#642c78), weathered steel pillars, tarnish corner armor, brass rivets, and charcoal iris well.",
        "1,232 tris (-15.0% vs Wube3DP 1,450 tris) cleanly inside [-0.472, 0.472] x 0.76."),
    "passive-provider-chest": ("Passive provider chest", [18, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 heavy tapered steel logistic chassis replacing Wube3DP with muted red rain-louvered walls, planar-mapped top deck, corner brass bolts, side grab handles, and split iris hatches.",
        "Preserves anim_hatch_w and anim_hatch_e nodes split strictly at x=0 with no baked looping clip; planar top UVs eliminate radial spoke seams.",
        "Weathered industrial red, steel corner pillars, tarnish armor brackets, brass rivets, and charcoal iris well.",
        "1,232 tris (-15.0% vs Wube3DP 1,450 tris) cleanly inside [-0.472, 0.472] x 0.76."),
    "storage-chest": ("Storage chest", [18, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 heavy tapered steel logistic chassis replacing Wube3DP with ochre_smooth rain-louvered walls, planar-mapped top deck, corner brass bolts, side grab handles, and split iris hatches.",
        "Preserves anim_hatch_w and anim_hatch_e nodes split strictly at x=0 with no baked looping clip; planar top UVs eliminate radial spoke seams.",
        "Muted ochre_smooth panels, steel corner pillars, tarnish armor brackets, brass rivets, and charcoal iris well.",
        "1,232 tris (-15.0% vs Wube3DP 1,450 tris) cleanly inside [-0.472, 0.472] x 0.76."),
    "buffer-chest": ("Buffer chest", [18, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 heavy tapered steel logistic chassis replacing Wube3DP with muted green rain-louvered walls, planar-mapped top deck, corner brass bolts, side grab handles, and split iris hatches.",
        "Preserves anim_hatch_w and anim_hatch_e nodes split strictly at x=0 with no baked looping clip; planar top UVs eliminate radial spoke seams.",
        "Muted Factorio green panels, steel corner pillars, tarnish armor brackets, brass rivets, and charcoal iris well.",
        "1,232 tris (-15.0% vs Wube3DP 1,450 tris) cleanly inside [-0.472, 0.472] x 0.76."),
    "requester-chest": ("Requester chest", [18, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 heavy tapered steel logistic chassis replacing Wube3DP with muted blue rain-louvered walls, planar-mapped top deck, corner brass bolts, side grab handles, and split iris hatches.",
        "Preserves anim_hatch_w and anim_hatch_e nodes split strictly at x=0 with no baked looping clip; planar top UVs eliminate radial spoke seams.",
        "Muted Factorio blue panels, steel corner pillars, tarnish armor brackets, brass rivets, and charcoal iris well.",
        "1,232 tris (-15.0% vs Wube3DP 1,450 tris) cleanly inside [-0.472, 0.472] x 0.76."),
}

BATCH_014_NOTES = {
    "steel-furnace": ("Steel furnace", [18, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "2x2 riveted smelting furnace replacing Wube3DP with dark cast-iron plinth, bulbous east chimney stack, twin weathered west preheater drums, sweeping brass ducts, and barred south firebox.",
        "South firebox grate aligned with working_glow.gd Z-up (0.0, -0.72, 0.42) with recessed hot/molten ember bed behind iron bars.",
        "Weathered iron/tarnish steel drums and stack, charcoal plinth, muted brass manifold ducts, and gated molten firebox glow.",
        "2,644 tris (-72.7% vs Wube3DP 9,698 tris) with authentic industrial Factorio silhouette."),
    "heating-tower": ("Heating tower", [17, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "3x3 Space Age thermal burner tower with open-top flared exhaust crown, copper-ribbed glowing exchanger neck, muted tarnish side economizer drum, secondary SE stack with porthole, and 4 heat-pipe junctions.",
        "All 4 twin-copper heat-pipe junctions sit flush at N/E/S/W tile edges matching heat-pipe; top chimney collar is cleanly open (no cap obstruction).",
        "Weathered tarnish/steel/iron cladding, copper ribs and manifold pipes, oxide bellows, charcoal flue, and gated hot/molten glow.",
        "4,428 tris (-37.2% vs placeholder 7,050 tris) with crisp heat-exchanger silhouette."),
    "lightning-rod": ("Lightning rod", [17, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 tall Fulgora lightning arrester spire (~7.12 tiles) with bolted cast-iron drum base, muted tarnish bushing dome, 3-leg steel cage with spark-gap coils, 4 ceramic disc sheds, and copper spearhead finial.",
        "Preserves anim_lit_strike discharge tip, 5-bar charge gauge, and spark-gap collars for live lightning strike animation.",
        "Weathered iron/tarnish base, fulgora_blue surge coils, steel mast, white ceramic sheds, copper spearhead, and gated arc tip.",
        "2,056 tris (-30.9% vs placeholder 2,976 tris) keeping slender Fulgora spire profile."),
    "lightning-collector": ("Lightning collector", [17, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "2x2 heavy Fulgora collector tower (~8.28 tiles) with 4-leg plinth, fulgora_blue capacitor drums, weathered tarnish upper deck, X-braced lattice mast, steel mid charge pod, copper rings, and finial.",
        "Preserves anim_lit_strike discharge finial, induction crown ring, 5-bar mid charge gauge, spark-gaps, and base status lamp.",
        "Fulgora_blue capacitor drums, weathered steel/tarnish deck and mid pod, oxide bellows lead, ceramic sheds, and gated arc glow.",
        "3,136 tris (-23.8% vs placeholder 4,116 tris) with muted Factorio Fulgora finish."),
    "fusion-reactor": ("Fusion reactor", [17, 7, 8, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "6x6 Aquilo toroidal tokamak fusion reactor in fulgora_blue/cream cryostat armor with central solenoid tower, 4 side cryo pots, 4 N/S plasma transfer housings, recessed CryoFan rotor, and 4 Zenith coolant ports.",
        "All 4 coolant ports pass check_ports.py and art_ports.gd against Zenith.zip (40 pairs, axis_error <= 1.6e-7, 12 bolts/face); CryoFan spins smoothly over 2.4s.",
        "Desaturated fulgora_blue and fulgora_cream cladding, iron/tarnish toroidal ribs, copper bus bars, and gated plasma glow core.",
        "9,288 tris (-30.8% vs placeholder 13,424 tris) with exact 6x6 footprint and full Zenith port compliance."),
}

BATCH_015_NOTES = {
    "fusion-generator": ("Fusion generator", [17, 7, 8, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "3x5 Aquilo plasma-turbine generator with wide north coil drum, spinning CoilRotor driving a 12:8 external gear mesh, tapered south turbine cowling, twin plasma intakes, and 2 north Zenith coolant ports.",
        "Both north coolant ports pass check_ports.py and art_ports.gd against Zenith.zip (20 pairs, axis_error <= 8e-8, 12 bolts/face); gear ratio error 0.0, min tooth gap 0.004001.",
        "Fulgora_blue/cap_steel turbine cowling, copper coil windings, iron/tarnish frame, and gated plasma nozzle glow.",
        "5,926 tris (-26.0% vs placeholder 8,004 tris) cleanly inside 3x5 footprint."),
    "cargo-landing-pad": ("Cargo landing pad", [16, 7, 8, 5, 6, 8], [24, 19, 14, 14, 15, 9],
        "8x8 planetary drop hub matching Factorio 2.1 HR planet-hub with NE deep circular cargo pit, NW red-and-steel command module + antenna, SW moss rotor bay with spinning PadTurbine, and SE console deck + sweeping RadarDish.",
        "Preserves continuous 4.0s 'always' PadTurbine spin and RadarDish sweep with open NE recessed cargo bay flanked by retracted hatch leaves.",
        "Weathered moss/gunmetal/tarnish armor decks, dark iron/tarnish pit interior, red command rim, ochre corner fins, and gated indicator LEDs.",
        "5,332 tris (-69.3% vs placeholder 17,384 tris) slashing megabase planetary hub triangle count."),
    "selector-combinator": ("Selector combinator", [17, 7, 9, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x2 Factorio muted teal selector housing sharing Batch 008 combinator architecture: dual south pods, top pin matrix, east bellows hose, rear crossbar R/G ceramic insulators, and pulsing StatusPulse LEDs.",
        "Matched Factorio 2.1 HR selector-combinator silhouette across all 4 directions within 1x2 bounds with 2.0s scattered 'always' StatusPulse.",
        "Weathered teal casing, steel clamps, brass bellows, ceramic wire posts, and gated signal_red/lime/cyan LEDs.",
        "1,504 tris (-48.2% vs placeholder 2,904 tris) matching Batch 008 combinator family."),
    "display-panel": ("Display panel", [17, 7, 8, 5, 8, 8], [24, 19, 14, 14, 15, 9],
        "1x1 angled dark industrial monitor stand matching display-panel.png: bolted iron base, muted moss pedestal with grille and brass flex hose, twin yoke arms, dark charcoal CRT bezel, deep black screen, and R/G posts.",
        "Static 1x1 footprint [-0.382, 0.406] x [-0.36, 0.32], height 1.009, single-surface alloy PBR atlas matching Factorio 2.1 HR display-panel.",
        "Dark charcoal/iron CRT bezel, deep black recessed screen, moss pedestal, brass flex hose, and ceramic R/G wire posts.",
        "852 tris (-32.2% vs placeholder 1,256 tris) with crisp dark monitor silhouette."),
    "power-switch": ("Power switch", [17, 7, 9, 6, 8, 8], [24, 19, 14, 14, 15, 9],
        "2x2 heavy industrial knife-switch pedestal with twin angled fulgora_blue housings across an air gap, top ceramic insulator stalks, copper receiver jaws, R/G terminal box, status LEDs, and hinged SwitchBlade lever.",
        "Hinged SwitchBlade oscillates cleanly between closed (0.0 rad) and open (-0.72 rad) over a 2.0s scattered 'always' loop with no frame clipping.",
        "Weathered fulgora_blue housings, copper knife blades and jaws, dark iron plinth, ceramic stalks, and gated lime/signal_red LEDs.",
        "1,368 tris (-15.1% vs placeholder 1,612 tris) with crisp mechanical knife-switch readability."),
}

BATCH_016_NOTES = {
    "laser-turret": ("Laser turret", [17, 8, 9, 8, 9, 8], [24, 19, 14, 14, 15, 9],
        "2x2 heavy bolted cast-iron pedestal with slewing ring, rear relay box, looped rubber cable, twin capacitor banks with copper busbars, and articulated emitter head matching Factorio 2.1 HR laser-turret.",
        "Preserves exact anim_turret_head pivot (0, 0.45, 0) in Godot with zero degenerate faces and clean north (-Z) orientation.",
        "Weathered gunmetal/cast-iron pedestal, tarnished steel shroud, copper busbars, brass collars, and restrained signal_red/arc lens.",
        "5,248 tris cleanly within 10,000 budget and 2x2 overhang."),
    "flamethrower-turret": ("Flamethrower turret", [17, 8, 9, 8, 9, 8], [24, 19, 14, 14, 15, 9],
        "2x3 armored welded-steel base with twin Zenith pipe couplings at the rear ports, twin pressurized fuel tanks with straps/gauges, corrugated fuel hose, armored gun shield, and flamethrower nozzle + pilot tip.",
        "Preserves exact anim_turret_head pivot (0, 0.86, -0.19) in Godot and full-size Zenith pipe couplings at (-1, -1) and (+1, -1).",
        "Muted gunmetal/charcoal armor, brown/patina fuel drums, hose_brown corrugated line, copper fittings, and gated amber pilot glow.",
        "5,252 tris cleanly within 10,000 budget and 2x3 overhang."),
    "artillery-turret": ("Artillery turret", [17, 8, 9, 8, 9, 8], [24, 19, 14, 14, 15, 9],
        "3x3 massive octagonal reinforced concrete/iron bunker base with ochre buttresses and crisp hazard plates, toothed slewing ring, riveted turret casemate, and elevated rifled howitzer barrel with twin recoil recuperators and muzzle brake.",
        "Preserves exact anim_turret_head pivot (0, 1.44, 0) in Godot with north-facing barrel and zero degenerate triangles.",
        "Weathered iron/concrete bunker, ochre buttresses, crisp hazard plates, brass fittings, gunmetal barrel, and amber hatch indicator.",
        "5,376 tris cleanly within 10,000 budget and 3x3 artillery overhang."),
    "land-mine": ("Land mine", [16, 8, 8, 10, 9, 8], [23, 19, 14, 14, 15, 9],
        "1x1 low circular cast-iron mine casing with bolted retaining ring, cross-hatch pressure plate ribs, recessed grip ring, and subtle signal_red arming indicator.",
        "Static body-only mesh (no anim_* nodes), grounded cleanly within 1x1 footprint.",
        "Cast iron casing, steel bolts, faded ochre/charcoal plate, and restrained signal_red trigger cap.",
        "1,016 tris cleanly under the 1,500 logistics budget."),
}

BATCH_017_NOTES = {
    "rocket-turret": ("Rocket turret", [17, 8, 9, 8, 9, 8], [24, 19, 14, 14, 15, 9],
        "3x3 armored octagonal plinth with corner tie-downs, 20-tooth slewing ring, east olive canister, west hydraulic reservoir, domed casemate, twin 2x2 missile pods with blast deflectors, hydraulic elevation rams, and optics.",
        "Preserves exact anim_turret_head pivot (0, 0.74, 0) in Godot with zero degenerate faces and clean north (-Z) orientation.",
        "Weathered gunmetal/olive/iron armor, muted yellow pod bands, copper/brass hydraulic lines, and restrained red warhead tips.",
        "6,766 tris cleanly within 10,000 budget and 3x3 footprint."),
    "tesla-turret": ("Tesla turret", [17, 8, 9, 8, 9, 8], [24, 19, 14, 14, 15, 9],
        "4x4 Fulgora stepped circular base with 4 A-frame buttresses, asymmetric capacitor/transformer bays, ceramic insulator pylons, 3 stacked copper coil toroids, hooded dome head with curved cables, top discharge collar, and north electrode probes.",
        "Preserves exact anim_turret_head pivot (0, 2.30, 0) in Godot with zero degenerate faces.",
        "Muted fulgora_blue/fulgora_cream housings, bare copper coils, ceramic insulators, rubber cables, and crisp arc discharge tips.",
        "7,266 tris cleanly within 10,000 budget and 4x4 overhang."),
    "railgun-turret": ("Railgun turret", [17, 8, 9, 8, 9, 8], [24, 19, 14, 14, 15, 9],
        "3x5 Aquilo cryogenic sled base with sloped north glacis, flank cryo tanks, rear capacitor bank/ammo hopper, trunnion yoke, twin parallel electromagnetic accelerator rails with cooling fins, copper busbars, side hot charge cells, and muzzle brake.",
        "Preserves exact anim_turret_head pivot (0, 0.85, 0.10) in Godot with zero degenerate faces.",
        "Cap_steel/pylon_steel/fulgora_blue armor, copper busbars, hot charge cells, cyan sight gauge/inner rails, and arc spark nodes.",
        "6,058 tris cleanly within 10,000 budget and 3x5 overhang."),
}

BATCH_018_NOTES = {
    "defender": ("Defender", [16, 8, 8, 10, 9, 8], [23, 19, 14, 14, 15, 9],
        "1x1 compact armored combat drone with muted blue/gunmetal faceted carapace, bolted rim ring, underslung twin-barrel rotary gun, rear thruster shroud, and cyan sensor eye.",
        "Static hovering combat bot mesh within 1x1 footprint, facing north (-Z).",
        "Muted blue/steel carapace, dark gunmetal gun barrels, brass collar, and crisp cyan eye.",
        "1,140 tris cleanly under the 1,500 budget."),
    "distractor": ("Distractor", [16, 8, 8, 10, 9, 8], [23, 19, 14, 14, 15, 9],
        "1x1 compact hovering tri-lobe laser drone with muted ochre/grey armored housing, cast-iron ribs, 3 laser emitter pods, cooling vents, and thruster ring.",
        "Static hovering combat bot mesh within 1x1 footprint, facing north (-Z).",
        "Muted ochre/charcoal armor, iron ribs, and restrained signal_red emitter lenses.",
        "1,292 tris cleanly under the 1,500 budget."),
    "destroyer": ("Destroyer", [16, 8, 8, 10, 9, 8], [23, 19, 14, 14, 15, 9],
        "1x1 heavier quad-emitter electric combat drone with dark gunmetal dome core, waist trim bands, 4 radial copper-wound arc emitter arms, and underslung thruster bell.",
        "Static hovering combat bot mesh (`1.29 x 1.29`) within 1x1 overhang 0.6.",
        "Gunmetal/charcoal dome, muted red/blue trim, copper coils, and localized arc tips.",
        "1,292 tris cleanly under the 1,500 budget."),
    "capture-robot": ("Capture robot", [16, 8, 9, 8, 8, 8], [24, 19, 14, 14, 15, 9],
        "2x2 Space Age Gleba bio-capture pod with armored top dome, exposed glowing lime/reactor_glow bio-chamber between cap_steel bellows rings, stabilizer fins, injector nozzle, and 8 articulated cable nodes.",
        "Preserves all 8 anim_cable..anim_cable.007 node names and pivots matching placeholders/capture-robot.glb (max_err < 5e-7).",
        "Dark steel/olive dome, cap_steel bellows, brass fittings, and glowing lime/reactor_glow bio-chamber.",
        "3,820 tris cleanly under the 4,500 budget."),
}

BATCH_019_NOTES = {
    "car": ("Car", [17, 8, 9, 9, 8, 9], [24, 19, 14, 14, 15, 9],
        "Rugged off-road armored buggy with sloped hood grille, exposed rear engine fan bay, armored fenders, roll-cage and seats, chunky treaded tires, twin headlights, and roof-mounted machine gun turret.",
        "Preserves all 11/11 node names and pivots (max_pivot_err = 0.000000) for movers.gd/vehicle_anim.gd steering, rolling, fan, lights, and turret.",
        "Muted ochre/brown/iron chassis, charcoal rubber tires, steel roll-cage, brass trim, and lamp headlights.",
        "7,494 tris cleanly within 10,000 budget and 1.4x2.0 overhang."),
    "tank": ("Tank", [17, 8, 9, 9, 8, 9], [24, 19, 14, 14, 15, 9],
        "Heavy sloped-armor tracked tank with olive/grey-brown hull, armored track sponsons, exhaust stacks, cast turret with cupola, long cannon barrel with bore evacuator, coax MG/flamer, and twin headlights.",
        "Preserves all 21/21 node names and pivots (max_pivot_err = 0.000000) and anim_tread_l/r Cleat #0 filter compatibility for vehicle_anim.gd.",
        "Weathered olive/gunmetal/patina armor, charcoal track pads, steel rims, brass fittings, and lamp headlights.",
        "8,412 tris cleanly within 10,000 budget and 1.8x2.6 overhang."),
    "spidertron": ("Spidertron", [17, 8, 9, 9, 8, 9], [24, 19, 14, 14, 15, 9],
        "Faceted armored arachnid mech with glowing visor cockpit, 4-tube rocket launcher bay, and 8 articulated riveted hydraulic truss legs with chrome pistons, brass joints, and armored footpads.",
        "Preserves all 18/18 node names and hip/knee pivots (max_pivot_err = 0.000000) for IK leg stepping.",
        "Muted steel/ochre/charcoal carapace, chrome hydraulic rods, brass joints, and cyan cockpit visor.",
        "6,180 tris cleanly within 10,000 budget and 2x2 spidertron overhang."),
    "artillery-wagon": ("Artillery wagon", [17, 8, 9, 9, 8, 9], [24, 19, 14, 14, 15, 9],
        "2x6 heavy riveted flatcar chassis with end buffers/couplers, twin 2-axle flanged steel bogies, armored recoil stabilizer deck, and massive rotating railway howitzer turret.",
        "Preserves all 6/6 node names and pivots (max_pivot_err = 0.000000) including 4 rail axles at y=+-2.5, +-1.5, z=0.36 and anim_turret_head.",
        "Weathered iron/gunmetal chassis, ochre/tarnish turret trim, brass details, and steel rail wheel treads.",
        "7,758 tris cleanly within 10,000 budget and 2x6 wagon overhang."),
    "infinity-cargo-wagon": ("Infinity cargo wagon", [17, 8, 9, 9, 9, 9], [24, 19, 14, 14, 15, 9],
        "2x6 industrial steel freight wagon in Factorio's muted purple and dark gunmetal infinity trim with riveted sliding cargo doors, ribbed roof hatches, end ladders, buffers/couplers, and twin 2-axle bogies.",
        "Preserves all 5/5 node names and pivots (max_pivot_err = 0.000000) for rail axle rolling.",
        "Muted purple infinity panels, dark gunmetal frame, iron door hardware, and steel rail wheels.",
        "6,036 tris cleanly within 10,000 budget and 2x6 wagon overhang."),
}

BATCHES = {
    "001": (BATCH_001_NOTES, ["pumpjack", "steam-engine"], [("pumpjack", "Pumpjack"), ("steam-engine", "Steam engine")]),
    "003": (BATCH_003_NOTES, ["chemical-plant", "oil-refinery"], [("chemical-plant", "Chemical plant"), ("oil-refinery", "Oil refinery")]),
    "004": (BATCH_004_NOTES, ["chemical-plant", "oil-refinery"], [("chemical-plant", "Chemical plant"), ("oil-refinery", "Oil refinery")]),
    "005": (BATCH_005_NOTES, ["boiler", "heat-exchanger", "steam-turbine", "pump"], [("boiler", "Boiler"), ("heat-exchanger", "Heat exchanger"), ("steam-turbine", "Steam turbine"), ("pump", "Pump")]),
    "006": (BATCH_006_NOTES, [], []),
    "007": (BATCH_007_NOTES, ["storage-tank", "offshore-pump"], [("storage-tank", "Storage tank"), ("offshore-pump", "Offshore pump")]),
    "008": (BATCH_008_NOTES, [], []),
    "009": (BATCH_009_NOTES, ["big-mining-drill", "cryogenic-plant", "biochamber"], [("big-mining-drill", "Big mining drill"), ("cryogenic-plant", "Cryogenic plant"), ("biochamber", "Biochamber")]),
    "010": (BATCH_010_NOTES, ["thruster"], [("thruster", "Thruster")]),
    "011": (BATCH_011_NOTES, [], []),
    "012": (BATCH_012_NOTES, [], []),
    "013": (BATCH_013_NOTES, [], []),
    "014": (BATCH_014_NOTES, ["fusion-reactor"], [("fusion-reactor", "Fusion reactor")]),
    "015": (BATCH_015_NOTES, ["fusion-generator"], [("fusion-generator", "Fusion generator")]),
    "016": (BATCH_016_NOTES, ["flamethrower-turret"], [("flamethrower-turret", "Flamethrower turret")]),
    "017": (BATCH_017_NOTES, [], []),
    "018": (BATCH_018_NOTES, [], []),
    "019": (BATCH_019_NOTES, [], []),
}


def read(path):
    return json.loads(path.read_text(encoding='utf8'))


def _find_ref_sprite(folder: Path):
    """Return local Factorio sprite reference path (`ref-north.png` or `local-reference.png`)."""
    for name in ('ref-north.png', 'local-reference.png'):
        p = folder / name
        if p.is_file():
            return p
    return None


def _fit_sprite(path: Path, w: int, h: int) -> Image.Image:
    """Fit a Factorio sprite centered inside (w, h) using its own backdrop colour."""
    src = Image.open(path)
    if src.mode in ('RGBA', 'LA') or 'transparency' in src.info:
        rgba = src.convert('RGBA')
        bbox = rgba.getbbox() or (0, 0, rgba.width, rgba.height)
        bg = (24, 26, 25)
        canvas = Image.new('RGBA', rgba.size, bg + (255,))
        im = Image.alpha_composite(canvas, rgba).convert('RGB')
    else:
        im = src.convert('RGB')
        bg = im.getpixel((2, 2))
        px = im.load()
        iw, ih = im.size
        x0, y0, x1, y1 = iw, ih, 0, 0
        for yy in range(ih):
            for xx in range(iw):
                p = px[xx, yy]
                if max(p[0] - bg[0], p[1] - bg[1], p[2] - bg[2]) > 16:
                    if xx < x0:
                        x0 = xx
                    if xx > x1:
                        x1 = xx
                    if yy < y0:
                        y0 = yy
                    if yy > y1:
                        y1 = yy
        bbox = (0, 0, iw, ih) if x1 <= x0 or y1 <= y0 else (x0, y0, x1 + 1, y1 + 1)
    bx0, by0, bx1, by1 = bbox
    bw = max(1, bx1 - bx0)
    bh = max(1, by1 - by0)
    scale = min((w * 0.84) / bw, (h * 0.82) / bh, 2.6 * (h / 352.0))
    nw = max(1, round(im.width * scale))
    nh = max(1, round(im.height * scale))
    resized = im.resize((nw, nh), Image.Resampling.LANCZOS)
    cx = 0.5 * (bx0 + bx1) * scale
    cy = 0.5 * (by0 + by1) * scale
    out = Image.new('RGB', (w, h), bg)
    out.paste(resized, (round(w * 0.5 - cx), round(h * 0.5 - cy)))
    return out


def plate(out, rows, batch):
    # Keep the same crop for the pair, with labels outside the evidence.
    board = Image.new('RGB', (1860, len(rows) * 360 + 88), '#181918')
    d = ImageDraw.Draw(board)
    def font(n):
        for f in ('segoeuib.ttf', 'DejaVuSans-Bold.ttf'):
            try:
                return ImageFont.truetype(f, n)
            except OSError:
                pass
        return ImageFont.load_default(n)
    d.text((28, 24), f'ZENITH    /    {batch}', font=font(26), fill='#ecb561')
    for x, title in [(495, 'ORIGINAL'), (1032, 'FOUNDRY'), (1569, 'FACTORIO')]:
        d.text((x, 30), title, font=font(19), fill='#f4ecde', anchor='mt')
    for i, r in enumerate(rows):
        y = 82 + i * 360
        label = (r['title']
                 .replace('Assembling machine', 'Assembling\nmachine')
                 .replace('Electric furnace', 'Electric\nfurnace')
                 .replace('Chemical plant', 'Chemical\nplant')
                 .replace('Oil refinery', 'Oil\nrefinery')
                 .replace('Electromagnetic plant', 'Electromagnetic\nplant')
                 .replace('Heat exchanger', 'Heat\nexchanger')
                 .replace('Steam turbine', 'Steam\nturbine')
                 .replace('Nuclear reactor', 'Nuclear\nreactor')
                 .replace('Medium electric pole', 'Medium\nelectric pole')
                 .replace('Big electric pole', 'Big\nelectric pole')
                 .replace('Storage tank', 'Storage\ntank')
                 .replace('Offshore pump', 'Offshore\npump')
                 .replace('Arithmetic combinator', 'Arithmetic\ncombinator')
                 .replace('Decider combinator', 'Decider\ncombinator')
                 .replace('Constant combinator', 'Constant\ncombinator')
                 .replace('Programmable speaker', 'Programmable\nspeaker')
                 .replace('Big mining drill', 'Big mining\ndrill')
                 .replace('Cryogenic plant', 'Cryogenic\nplant')
                 .replace('Asteroid collector', 'Asteroid\ncollector')
                 .replace('Agricultural tower', 'Agricultural\ntower')
                 .replace('Space platform hub', 'Space platform\nhub')
                 .replace('Rail chain signal', 'Rail chain\nsignal')
                 .replace('Small electric pole', 'Small electric\npole')
                 .replace('Active provider chest', 'Active provider\nchest')
                 .replace('Passive provider chest', 'Passive provider\nchest')
                 .replace('Storage chest', 'Storage\nchest')
                 .replace('Buffer chest', 'Buffer\nchest')
                 .replace('Requester chest', 'Requester\nchest')
                 .replace('Heating tower', 'Heating\ntower')
                 .replace('Lightning rod', 'Lightning\nrod')
                 .replace('Lightning collector', 'Lightning\ncollector')
                 .replace('Fusion reactor', 'Fusion\nreactor')
                 .replace('Fusion generator', 'Fusion\ngenerator')
                 .replace('Cargo landing pad', 'Cargo landing\npad')
                 .replace('Selector combinator', 'Selector\ncombinator')
                 .replace('Display panel', 'Display\npanel')
                 .replace('Power switch', 'Power\nswitch'))
        d.multiline_text((28, y + 97), label, font=font(23), fill='#efeae0', spacing=2)
        d.text((28, y + 180), f"{r['before']['tris']:,}  /  {r['after']['tris']:,}", font=font(17), fill='#bcbcb1')
        s = r['saving']
        delta_txt = (f"−{s:.1f}%" if s >= 0 else f"+{-s:.1f}%")
        d.text((28, y + 212), delta_txt, font=font(24), fill='#e9b365')
        ref_path = _find_ref_sprite(out / r['id'])
        if ref_path is not None:
            pair = Image.new('RGB', (2400, 800), '#090a0c')
            for j, key in enumerate(('before', 'after')):
                im = Image.open(out / r['id'] / (key + '.png')).convert('RGB')
                pair.paste(im.crop((420, 0, 1500, 1080)).resize((800, 800), Image.Resampling.LANCZOS), (j * 800, 0))
                board.paste(im.crop((150, 0, 1770, 1080)).resize((528, 352), Image.Resampling.LANCZOS), (231 + j * 537, y))
            pair.paste(_fit_sprite(ref_path, 800, 800), (1600, 0))
            board.paste(_fit_sprite(ref_path, 528, 352), (1305, y))
        else:
            pair = Image.new('RGB', (2160, 1080))
            for j, key in enumerate(('before', 'after')):
                im = Image.open(out / r['id'] / (key + '.png')).convert('RGB')
                pair.paste(im.crop((420, 0, 1500, 1080)), (j * 1080, 0))
                board.paste(im.crop((150, 0, 1770, 1080)).resize((528, 352), Image.Resampling.LANCZOS), (231 + j * 537, y))
        pair.save(out / r['id'] / 'pair.jpg', quality=96)
    plate_name = f'Batch-{batch}.jpg'
    board.save(out / plate_name, quality=94)
    return plate_name


def pipe_views(out, batch, port_models):
    """Expose only complete sets, so an interrupted render cannot mislabel a port."""
    fits = {}
    shapes = ['straight', 'elbow', 'elbow-reverse', 'tee', 'tee-left', 'tee-right', 'cross', 'end', 'ground', 'window', 'cover']
    kits = ['zenith', 'fue5', 'cozy', 'placeholders'] if batch == '001' else ['zenith']
    for kit in kits:
        base = Path('ports') if kit == 'zenith' else Path('ports') / kit
        report = out / 'ports' / (kit + '.json')
        if not report.exists():
            continue
        opts = [shape for shape in shapes if all(
            (out / base / f'{model}-{side}-{shape}.png').is_file()
            for model in port_models for side in ['north', 'east', 'south', 'west'])]
        if not opts:
            continue
        filename = f'Foundry-{batch}' + ('' if kit == 'zenith' else '-' + kit) + '.zip'
        fits[kit] = dict(options=opts, base=base.as_posix(), count=read(report)['pairs_checked'],
                         archive=filename if (out / filename).is_file() else None)
    return fits


def write_hub(review_root):
    prog_path = review_root / 'catalogue-progress.json'
    if not prog_path.exists():
        return
    prog = read(prog_path)
    s = prog['summary']
    cards = [
        ("Batch 001", "batch-001/index.html", "batch-001/Batch-001.jpg",
         "Assembling machine 1, Steam engine, Pumpjack, Electric furnace, Centrifuge (5 models + 4 pipe kits)."),
        ("Batch 002", "batch-002/index.html", "batch-002/First-launch.jpg",
         "Foundry Orbital: Rocket silo & Rocket with staged launch animation overrides."),
        ("Batch 003", "batch-003/index.html", "batch-003/Batch-003.jpg",
         "Assembling machine 2 & 3, Chemical plant (4 dirs), Oil refinery (5 ports), Lab."),
        ("Batch 004", "batch-004/index.html", "batch-004/Batch-004.jpg",
         "Factorio 4-dir fidelity rework: Foundry, Electromagnetic plant, Chemical plant (4 dirs), Oil refinery."),
        ("Batch 005", "batch-005/index.html", "batch-005/Batch-005.jpg",
         "Power, Thermal & Radar wave: Boiler (4 dirs), Heat exchanger, Steam turbine, Pump, Radar."),
        ("Batch 006", "batch-006/index.html", "batch-006/Batch-006.jpg",
         "Power Grid: Nuclear reactor, Accumulator, Solar panel, Medium electric pole, Big electric pole."),
        ("Batch 007", "batch-007/index.html", "batch-007/Batch-007.jpg",
         "Infrastructure & Fluid Logistics: Substation, Beacon, Roboport, Storage tank, Offshore pump (4 dirs)."),
        ("Batch 008", "batch-008/index.html", "batch-008/Batch-008.jpg",
         "Circuits & Signals: Arithmetic combinator, Decider combinator, Constant combinator, Small lamp, Programmable speaker."),
        ("Batch 009", "batch-009/index.html", "batch-009/Batch-009.jpg",
         "Space Age Industrial: Crusher (2 dirs), Recycler, Big mining drill (4 ports), Cryogenic plant (6 ports), Biochamber (4 ports)."),
        ("Batch 010", "batch-010/index.html", "batch-010/Batch-010.jpg",
         "Space Age Orbital & Rail Stop: Asteroid collector, Thruster (4 ports), Agricultural tower, Biolab, Train stop."),
        ("Batch 011", "batch-011/index.html", "batch-011/Batch-011.jpg",
         "Orbital Hub, Cargo Bay & Rail/Heat Infra: Space platform hub, Cargo bay (13), Rail signal, Rail chain signal, Heat pipe (17)."),
        ("Batch 012", "batch-012/index.html", "batch-012/Batch-012.jpg",
         "Wube3DP Core Replacements: Wooden chest, Iron chest, Steel chest, Small electric pole (wires.gd), Stone furnace."),
        ("Batch 013", "batch-013/index.html", "batch-013/Batch-013.jpg",
         "Wube3DP Logistic Chests: Active provider, Passive provider, Storage, Buffer, Requester chests (anim_hatch_w/e)."),
        ("Batch 014", "batch-014/index.html", "batch-014/Batch-014.jpg",
         "Fulgora & Thermal Power: Steel furnace, Heating tower, Lightning rod, Lightning collector, Fusion reactor (4 ports)."),
        ("Batch 015", "batch-015/index.html", "batch-015/Batch-015.jpg",
         "Orbital & Grid Infra: Fusion generator (2 ports), Cargo landing pad, Selector combinator, Display panel, Power switch."),
    ]
    rows_html = []
    for m_id, info in prog['models'].items():
        if not info.get('batch'):
            continue
        tb = info.get('tris_before') or 0
        ta = info.get('tris_after') or 0
        red = f"{100*(1 - ta/tb):+.1f}%" if tb and ta else "—"
        rows_html.append(
            f"<tr><td>{m_id}</td><td>{info['batch']}</td>"
            f"<td>{info.get('score_before') or '—'} → {info.get('score_after') or '—'}</td>"
            f"<td>{tb:,}</td><td>{ta:,}</td><td>{red}</td>"
            f"<td>{'Yes' if info.get('mechanical_validated') else 'No'}</td>"
            f"<td>{'Yes' if info.get('ports_validated') else '—'}</td>"
            f"<td>{info.get('status','pending')}</td></tr>"
        )
    html = f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Zenith · Foundry Model Review Hub</title>
<style>
:root{{color-scheme:dark;--bg:#141616;--panel:#202322;--line:#393c38;--muted:#b1b5af;--gold:#ecb363;--ink:#f4f2e9}}
*{{box-sizing:border-box}}body{{margin:0;background:var(--bg);color:var(--ink);font:15px/1.55 "Segoe UI",sans-serif}}
main,header{{max-width:1380px;margin:auto;padding:18px 3vw}}
header{{border-bottom:1px solid var(--line);display:flex;justify-content:space-between;align-items:center}}
.kpis{{display:grid;grid-template-columns:repeat(5,1fr);gap:12px;margin:20px 0}}
.kpi{{background:var(--panel);border:1px solid var(--line);border-radius:7px;padding:14px}}
.kpi small{{color:var(--muted);font:600 11px Consolas,monospace;text-transform:uppercase}}
.kpi b{{display:block;font-size:24px;color:var(--gold);margin-top:4px}}
.batches{{display:grid;grid-template-columns:repeat(2,1fr);gap:16px;margin:20px 0}}
.card{{background:var(--panel);border:1px solid var(--line);border-radius:8px;overflow:hidden;text-decoration:none;color:inherit;display:flex;flex-direction:column}}
.card:hover{{border-color:var(--gold)}}
.card img{{width:100%;aspect-ratio:16/9;object-fit:cover;background:#111}}
.card .pad{{padding:14px}}.card h2{{margin:0 0 6px;font-size:19px;color:var(--gold)}}.card p{{margin:0;color:var(--muted);font-size:14px}}
table{{width:100%;border-collapse:collapse;background:var(--panel);border:1px solid var(--line);margin:16px 0}}
th,td{{padding:9px 12px;border-bottom:1px solid var(--line);text-align:right}}
th:first-child,td:first-child{{text-align:left}}th{{color:var(--muted);font-size:13px}}
@media(max-width:900px){{.kpis{{grid-template-columns:repeat(2,1fr)}}.batches{{grid-template-columns:1fr}}}}
</style></head><body>
<header><div><b style="color:var(--gold)">ZENITH</b> · Foundry Model Overhaul &amp; Animation Review</div>
<small style="color:var(--muted)">Private local gallery · Artist Zenith.zip preserved</small></header>
<main>
<div class="kpis">
<div class="kpi"><small>Total GLBs Audited</small><b>{s['total_glbs_discovered']:,}</b></div>
<div class="kpi"><small>Protected Artist Entities</small><b>{s['protected_artist_entities']}</b></div>
<div class="kpi"><small>Completed Batches</small><b>{', '.join(s['batches_completed'])}</b></div>
<div class="kpi"><small>Awaiting Review</small><b>{s['awaiting_review_models']}</b></div>
<div class="kpi"><small>Remaining Families</small><b>{s['remaining_pending_families']}</b></div>
</div>
<div class="batches">
{"".join(f'<a class="card" href="{href}"><img src="{img}" alt="{title}"><div class="pad"><h2>{title}</h2><p>{desc}</p></div></a>' for title, href, img, desc in cards)}
</div>
<h2>Overhauled Models</h2>
<table><thead><tr><th>Model</th><th>Batch</th><th>Score</th><th>Old tris</th><th>New tris</th><th>Diff</th><th>Mechanics</th><th>Ports</th><th>Status</th></tr></thead>
<tbody>{"".join(rows_html)}</tbody></table>
</main></body></html>"""
    (review_root / 'index.html').write_text(html, encoding='utf-8')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('folder', type=Path)
    p.add_argument('--batch', choices=sorted(BATCHES))
    p.add_argument('--hub', action='store_true', help='Also regenerate parent model-review/index.html')
    args = p.parse_args()
    out = args.folder
    batch = args.batch or (out.name.removeprefix('batch-') if out.name.startswith('batch-') and out.name.removeprefix('batch-') in BATCHES else '001')
    notes, port_models, port_units = BATCHES[batch]
    rows = []
    queue = list(csv.DictReader((out / 'backlog.csv').open(encoding='utf-8-sig')))
    checks = read(out / 'validation.json')
    for key, (title, old, new, desc, proof, finish, limit) in notes.items():
        folder = out / key
        bench = read(folder / 'metrics.json')
        mem = read(folder / 'memory.json')
        ref_path = _find_ref_sprite(folder)
        row = dict(id=key, title=title, desc=desc, proof=proof, finish=finish, limit=limit,
                   has_4dir=(folder / f'{key}-4dir-compare.jpg').is_file(),
                   ref_img=ref_path.name if ref_path else '',
                   rank=next(a['rank'] for a in queue if a['model'] == key), seconds=checks[key]['seconds'])
        for ver, pts in [('before', old), ('after', new)]:
            report = read(folder / (ver + '-import.json'))
            surfaces = report['surfaces']
            row[ver] = dict(score=sum(pts), points=pts, tris=sum(v['triangles'] for v in surfaces),
                            verts=sum(v['vertices'] for v in surfaces), surfaces=len(surfaces), parts=len(report['parts']),
                            bench=bench[ver], mem=mem[ver], materials=len(checks[key]['materials']) if ver == 'after'
                            else (2 if key in ('electric-furnace', 'assembling-machine-1') else 1))
        row['saving'] = 100 * (1 - row['after']['tris'] / row['before']['tris'])
        rows.append(row)
    plate_name = plate(out, rows, batch)
    html = Path(__file__).with_name('review.html').read_text(encoding='utf8')
    data = dict(batch=batch, plate=plate_name, port_units=port_units,
                models=rows, backlog=queue, mem=read(out / 'memory.json'),
                pipes=pipe_views(out, batch, port_models),
                steam_revision=(out / 'Steam-revision.jpg').is_file())
    (out / 'index.html').write_text(html.replace('/*DATA*/', json.dumps(data).replace('</', '<\\/')), encoding='utf8')
    if args.hub:
        write_hub(out.parent)


if __name__ == '__main__':
    main()
