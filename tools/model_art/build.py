"""Generate the optional Foundry pack and fail on disconnected loops or invalid faces.

The cliffs of Vulcanus, Gleba and Fulgora are not in it: cliffs_vulcanus.py, cliffs_gleba.py and cliffs_fulgora.py write
them into the built-in Placeholders pack, which is drawn where Foundry has no model. Only there can the client change
between them and the walls for ground with hills (model_library.gd cliff_piece).
"""
import argparse
import json
import math
from pathlib import Path

from fittings import DIRECTIONAL, PROFILES
import assemblers
import biolab
import boiler_power
import chemical
import circuits_signals
import combat_bots
import crash_site
import em_plant
import factory_utility
import foundry_machine
import fulgora_ruins
import fulgora_ruins_more
import fulgora_thermal
import gleba_aquilo_nature
import infra_logistics
import inline_pump
import lab
import logistic_chests
import nauvis_cliffs
import nauvis_rocks_vents
import orbital_grid
import orbital_infra
import orbital_rails
import power_grid
import press
import pump
import radar_dish
import rails_elevated
import rails_ground
import refinery
import space_industrial
import space_orbital
import steam
import thermal
import turbine
import turrets_nauvis
import turrets_space
import vehicles
import valves_crash
import vulcanus_rocks
import wube_core
from forge import cross, sub, dot

ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / 'model-packs/foundry'


def verify(m):
    stats = dict(seconds=m.seconds, triangles=0, vertices=0, surfaces=0, moving=[], materials=set())
    assert len({p.name for p in m.parts}) == len(m.parts)
    for p in m.parts:
        if p.motion:
            stats['moving'].append(p.name)
            d,a = p.motion(0)
            e,b = p.motion(1)
            assert math.dist(d,e)<1e-6 and abs(math.remainder(a-b, math.tau))<1e-6, p.name
            prev = a
            for i in range(1,round(m.seconds*60)+1):
                pos,angle = p.motion(i/round(m.seconds*60))
                assert all(math.isfinite(x) for x in pos)
                assert abs(math.remainder(angle-prev,math.tau))<.51, (p.name,angle-prev)
                prev = angle
        for key,(vertices,indices) in p.groups.items():
            stats['materials'].add(key)
            stats['surfaces'] += 1
            stats['triangles'] += len(indices)//3
            stats['vertices'] += len(vertices)
            for i in range(0,len(indices),3):
                a,b,c = [vertices[k][0] for k in indices[i:i+3]]
                n = cross(sub(b,a),sub(c,a))
                assert dot(n,n)>1e-20, (p.name,a,b,c)
            for xyz,n,uv in vertices:
                assert abs(dot(n,n)-1)<1e-5 and all(0<=v<=1 for v in uv)
    stats['materials'] = sorted(stats['materials'])
    return stats


TARGETS = (
    ('assembling-machine-1', press, press.build),
    ('steam-engine', steam, steam.build),
    ('electric-furnace', thermal, thermal.furnace),
    ('centrifuge', thermal, thermal.centrifuge),
    ('pumpjack', pump, pump.build),
    ('assembling-machine-2', assemblers, assemblers.build_am2),
    ('assembling-machine-3', assemblers, assemblers.build_am3),
    ('chemical-plant', chemical, chemical.build),
    ('oil-refinery', refinery, refinery.build),
    ('lab', lab, lab.build),
    ('foundry', foundry_machine, foundry_machine.build),
    ('electromagnetic-plant', em_plant, em_plant.build),
    ('boiler', boiler_power, boiler_power.build_boiler),
    ('heat-exchanger', boiler_power, boiler_power.build_heat_exchanger),
    ('steam-turbine', turbine, turbine.build),
    ('pump', inline_pump, inline_pump.build),
    ('radar', radar_dish, radar_dish.build),
    ('nuclear-reactor', power_grid, power_grid.build_nuclear_reactor),
    ('accumulator', power_grid, power_grid.build_accumulator),
    ('solar-panel', power_grid, power_grid.build_solar_panel),
    ('medium-electric-pole', power_grid, power_grid.build_medium_electric_pole),
    ('big-electric-pole', power_grid, power_grid.build_big_electric_pole),
    ('substation', infra_logistics, infra_logistics.build_substation),
    ('beacon', infra_logistics, infra_logistics.build_beacon),
    ('roboport', infra_logistics, infra_logistics.build_roboport),
    ('storage-tank', infra_logistics, infra_logistics.build_storage_tank),
    ('offshore-pump', infra_logistics, infra_logistics.build_offshore_pump),
    ('arithmetic-combinator', circuits_signals, circuits_signals.build_arithmetic_combinator),
    ('decider-combinator', circuits_signals, circuits_signals.build_decider_combinator),
    ('constant-combinator', circuits_signals, circuits_signals.build_constant_combinator),
    ('small-lamp', circuits_signals, circuits_signals.build_small_lamp),
    ('programmable-speaker', circuits_signals, circuits_signals.build_programmable_speaker),
    ('crusher', space_industrial, (space_industrial.build_crusher, space_industrial.build_crusher_east)),
    ('recycler', space_industrial, space_industrial.build_recycler),
    ('big-mining-drill', space_industrial, space_industrial.build_big_mining_drill),
    ('cryogenic-plant', space_industrial, space_industrial.build_cryogenic_plant),
    ('biochamber', space_industrial, space_industrial.build_biochamber),
    ('asteroid-collector', space_orbital, space_orbital.build_asteroid_collector),
    ('thruster', space_orbital, space_orbital.build_thruster),
    ('agricultural-tower', space_orbital, space_orbital.build_agricultural_tower),
    ('biolab', biolab, biolab.build_biolab),
    ('train-stop', space_orbital, space_orbital.build_train_stop),
    ('space-platform-hub', orbital_infra, orbital_infra.build_space_platform_hub),
    ('cargo-bay', orbital_infra, lambda: [orbital_infra.build_cargo_bay(), *orbital_infra.build_cargo_bay_variants()]),
    ('rail-signal', orbital_infra, orbital_infra.build_rail_signal),
    ('rail-chain-signal', orbital_infra, orbital_infra.build_rail_chain_signal),
    ('heat-pipe', orbital_infra, orbital_infra.build_all_heat_pipes),
    ('wooden-chest', wube_core, wube_core.build_wooden_chest),
    ('iron-chest', wube_core, wube_core.build_iron_chest),
    ('steel-chest', wube_core, wube_core.build_steel_chest),
    ('small-electric-pole', wube_core, wube_core.build_small_electric_pole),
    ('stone-furnace', wube_core, wube_core.build_stone_furnace),
    ('active-provider-chest', logistic_chests, logistic_chests.build_active_provider_chest),
    ('passive-provider-chest', logistic_chests, logistic_chests.build_passive_provider_chest),
    ('storage-chest', logistic_chests, logistic_chests.build_storage_chest),
    ('buffer-chest', logistic_chests, logistic_chests.build_buffer_chest),
    ('requester-chest', logistic_chests, logistic_chests.build_requester_chest),
    ('steel-furnace', fulgora_thermal, fulgora_thermal.build_steel_furnace),
    ('heating-tower', fulgora_thermal, fulgora_thermal.build_heating_tower),
    ('lightning-rod', fulgora_thermal, fulgora_thermal.build_lightning_rod),
    ('lightning-collector', fulgora_thermal, fulgora_thermal.build_lightning_collector),
    ('fusion-reactor', fulgora_thermal, fulgora_thermal.build_fusion_reactor),
    ('fusion-generator', orbital_grid, orbital_grid.build_fusion_generator),
    ('cargo-landing-pad', orbital_grid, orbital_grid.build_cargo_landing_pad),
    ('selector-combinator', orbital_grid, orbital_grid.build_selector_combinator),
    ('display-panel', orbital_grid, orbital_grid.build_display_panel),
    ('power-switch', orbital_grid, orbital_grid.build_power_switch),
    ('laser-turret', turrets_nauvis, turrets_nauvis.build_laser_turret),
    ('flamethrower-turret', turrets_nauvis, turrets_nauvis.build_flamethrower_turret),
    ('artillery-turret', turrets_nauvis, turrets_nauvis.build_artillery_turret),
    ('land-mine', turrets_nauvis, turrets_nauvis.build_land_mine),
    ('rocket-turret', turrets_space, turrets_space.build_rocket_turret),
    ('tesla-turret', turrets_space, turrets_space.build_tesla_turret),
    ('railgun-turret', turrets_space, turrets_space.build_railgun_turret),
    ('defender', combat_bots, combat_bots.build_defender),
    ('distractor', combat_bots, combat_bots.build_distractor),
    ('destroyer', combat_bots, combat_bots.build_destroyer),
    ('capture-robot', combat_bots, combat_bots.build_capture_robot),
    ('car', vehicles, vehicles.build_car),
    ('tank', vehicles, vehicles.build_tank),
    ('spidertron', vehicles, vehicles.build_spidertron),
    ('artillery-wagon', vehicles, vehicles.build_artillery_wagon),
    ('infinity-cargo-wagon', vehicles, vehicles.build_infinity_cargo_wagon),
    ('cargo-pod', orbital_rails, orbital_rails.build_cargo_pod),
    ('cargo-pod-container', orbital_rails, orbital_rails.build_cargo_pod_container),
    ('landing-pad-unloading-bay', orbital_rails, orbital_rails.build_landing_pad_unloading_bay),
    ('rail-ramp', orbital_rails, orbital_rails.build_rail_ramp),
    ('rail-support', orbital_rails, orbital_rails.build_rail_support),
    ('loader', factory_utility, factory_utility.build_loader),
    ('loader-1x1', factory_utility, factory_utility.build_loader_1x1),
    ('lane-splitter', factory_utility, factory_utility.build_lane_splitter),
    ('captive-biter-spawner', factory_utility, factory_utility.build_captive_biter_spawner),
    ('market', factory_utility, factory_utility.build_market),
    ('one-way-valve', valves_crash, valves_crash.build_one_way_valve),
    ('overflow-valve', valves_crash, valves_crash.build_overflow_valve),
    ('top-up-valve', valves_crash, valves_crash.build_top_up_valve),
    ('crash-site-chest-1', valves_crash, valves_crash.build_crash_site_chest_1),
    ('crash-site-chest-2', valves_crash, valves_crash.build_crash_site_chest_2),
    ('fulgoran-ruin-vault', fulgora_ruins, fulgora_ruins.build_fulgoran_ruin_vault),
    ('fulgoran-ruin-attractor', fulgora_ruins, fulgora_ruins.build_fulgoran_ruin_attractor),
    ('fulgoran-ruin-stonehenge', fulgora_ruins, lambda: fulgora_ruins.variants('fulgoran-ruin-stonehenge')),
    ('fulgoran-ruin-colossal', fulgora_ruins, lambda: fulgora_ruins.variants('fulgoran-ruin-colossal')),
    ('fulgoran-ruin-huge', fulgora_ruins, lambda: fulgora_ruins.variants('fulgoran-ruin-huge')),
    ('nauvis-cliffs', nauvis_cliffs, nauvis_cliffs.build_all_cliffs),
    ('rails-ground', rails_ground, rails_ground.build_all_rails),
    ('rails-elevated', rails_elevated, lambda: list(rails_elevated.build_all_elevated_rails().values())),
    ('crash-site', crash_site, lambda: [fn() for _, fn in crash_site.BUILDERS]),
    ('fulgora-ruins-more', fulgora_ruins_more, lambda: [fn() for fn in fulgora_ruins_more.BUILDERS.values()]),
    ('vulcanus-rocks', vulcanus_rocks, lambda: [fn() for fn in vulcanus_rocks.BUILDERS.values()]),
    ('nauvis-rocks-vents', nauvis_rocks_vents, lambda: [fn() for fn in nauvis_rocks_vents.BUILDERS.values()]),
    ('gleba-aquilo-nature', gleba_aquilo_nature, lambda: [fn() for fn in gleba_aquilo_nature.BUILDERS.values()]),
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,default=PACK)
    parser.add_argument('--report',type=Path)
    parser.add_argument('--models', help='comma-separated prototype names to build (default: all)')
    parser.add_argument('--profile',choices=PROFILES,default='zenith',
                        help='match the active pipe family, default is the artist pack')
    args = parser.parse_args()
    selected = set(args.models.split(',')) if args.models else None
    if args.profile != 'zenith' and args.out.resolve() == PACK:
        parser.error("Specify --out for alternate profiles to preserve the primary pack")
    if args.profile not in DIRECTIONAL and (args.out / "steam-engine-east.glb").exists():
        parser.error("Choose a fresh output directory to avoid mixing directional steam fittings")
    args.out.mkdir(exist_ok=True,parents=True)
    if args.out.resolve() != PACK:
        manifest = json.loads((PACK/'pack.json').read_bytes())
        if args.profile != 'zenith':
            manifest['name'] += ' ('+args.profile+' pipes)'
        (args.out/'pack.json').write_text(json.dumps(manifest,indent=2)+'\n',encoding='utf8')
    results = {}
    for key, mod, factory in TARGETS:
        if selected and key not in selected:
            continue
        if key == 'boiler':
            checked = mod.validate_boiler()
            models = (factory(i, args.profile) for i in range(4))
        elif key == 'heat-exchanger':
            checked = mod.validate_heat_exchanger()
            models = (factory(args.profile),)
        elif mod in (pump, chemical):
            checked = mod.validate()
            models = (factory(i, args.profile) for i in range(4))
        elif mod is steam:
            checked = mod.validate()
            models = (factory(args.profile, east=bool(i)) for i in range(2 if args.profile in DIRECTIONAL else 1))
        elif mod in (refinery, turbine, inline_pump, foundry_machine, em_plant):
            checked = mod.validate()
            models = (factory(args.profile),)
        elif key == 'offshore-pump':
            checked = mod.validate_offshore_pump()
            models = (factory(i, args.profile) for i in range(4))
        elif key == 'storage-tank':
            checked = {}
            models = (factory(args.profile),)
        elif key == 'crusher':
            checked = {}
            models = (fn() for fn in factory)
        elif key in ('one-way-valve', 'overflow-valve', 'top-up-valve'):
            checked = {}
            models = (factory(i, args.profile) for i in range(4))
        elif key in ('big-mining-drill', 'cryogenic-plant', 'biochamber', 'thruster', 'fusion-reactor', 'fusion-generator'):
            checked = {}
            models = (factory(args.profile),)
        elif key in ('cargo-bay', 'heat-pipe', 'nauvis-cliffs',
                     'fulgoran-ruin-stonehenge', 'fulgoran-ruin-colossal', 'fulgoran-ruin-huge',
                     'rails-ground', 'rails-elevated',
                     'crash-site', 'fulgora-ruins-more', 'vulcanus-rocks', 'nauvis-rocks-vents', 'gleba-aquilo-nature'):
            checked = {}
            models = tuple(factory())
        elif mod in (power_grid, infra_logistics, circuits_signals, space_industrial, space_orbital, orbital_infra,
                     wube_core, logistic_chests, fulgora_thermal, orbital_grid,
                     orbital_rails, factory_utility, valves_crash, fulgora_ruins):
            checked = {}
            models = (factory(),)
        else:
            checked = mod.validate()
            models = (factory(),)
        for m in models:
            stats = verify(m)
            stats['checks'] = checked
            m.save(args.out/(m.name+'.glb'))
            print(m.name,stats['triangles'],stats['surfaces'])
            results[m.name] = stats
    if args.report:
        args.report.parent.mkdir(exist_ok=True,parents=True)
        args.report.write_text(json.dumps(results,indent=2),encoding='utf-8')


if __name__ == '__main__':
    main()
