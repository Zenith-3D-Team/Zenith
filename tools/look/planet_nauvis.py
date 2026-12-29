#!/usr/bin/env python3
"""Nauvis in both games side by side: real Factorio builds one scene, a player in Factorio itself and Zenith picture it.

    python tools/look/planet_nauvis.py --out <dir> [--only ground,water] [--no-moving] [--no-windows] [-- client arguments]
    python tools/look/planet_nauvis.py --out <dir> --headless

The scene is 30 stations on a grid: every ground, paving, water and shore, trees and their states, rocks, ore from nearly gone
to rich, oil, every common machine working, idle, damaged, as a ghost and as remains, steam, solar and nuclear power, rails,
robots, the silo and landing pad, enemies and what they leave, turrets and walls, vehicles, pipes, lamps, and a small base under lamps. Then:

    still    each station at noon, and those with light or night looks at dusk and at night too
    wild     six places as the map made them (cliffs, shore, forest, desert, meadow, where grass meets dirt), the shore through the whole day
    moving   fire in trees, poison, a grenade, artillery, biters at a wall, a reactor going up, a rocket launch, the atomic bomb:
             three pictures of each while it happens
    windows  the common windows opened in both, and the cards of things pointed at

Each picture is saved as <name>-factorio.png and <name>-zenith.png, and beside each other as pairs/<name>.jpg. Zenith uses
Factorio's own view (F6) turned out until a whole station fits; its pictures are narrowed to Factorio's scale, so both show the same tiles.

--part 1 is the land by day and night, --part 2 everything else: two runs of ten minutes instead of one of twenty.

After a change only Zenith's side is new: --against <an earlier run's folder> takes Factorio's pictures and Zenith's old ones from there,
opens no Factorio window, and pictures in short turns (--turn-s, two minutes at most): each waits until nobody uses the PC and for the
window lock, ends at the first key or mouse movement and is taken up again later; the server waits in between. sheets/<name>.jpg then
shows Factorio, before and after beside each other.

    python tools/look/planet_nauvis.py --out <dir> --against <dir of an earlier run>[,<another>] [--only water,trees]

With --against, --headless goes through all of it without a window or a picture.

Without a window (--headless) there are no pictures: what Factorio has at each station is compared with what Zenith holds, by name
and place, and the moving scenes and windows are gone through all the same.

A new map each time, so no save is touched. Factorio's window is the owner's Steam copy with folders of its own, muted and off the
screen; Zenith's is muted and off the screen. The pictures show Factorio's graphics: keep --out in art-src/."""
import argparse
import collections
import ctypes
import json
import os
import pathlib
import shutil
import subprocess
import sys
import threading
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools"))
import frame_cap  # noqa: E402
import owner_game  # noqa: E402
import safe_delete  # noqa: E402
import test_profile  # noqa: E402
import test_telemetry  # noqa: E402
from belt_truth_run import WindowLock  # noqa: E402
from scratch_server import ScratchServer, link_mod  # noqa: E402

MAIN = test_profile.main_checkout(REPO)
HIDDEN = getattr(subprocess, "CREATE_NO_WINDOW", 0)
MOD = "/sc __factorio-3d-bridge__ "
SIZE = (1920, 1080)
ZENITH_X = 0.7431  # Zenith's Factorio view is 1 / sin(48°) wider a tile than high (tools/look/factorio_reference.py)
WIDE = 1.55  # how much further out than F6: 52 tiles down the picture, 68 across
TIMES = (("noon", 0.0), ("dusk", 0.36), ("night", 0.5))
THROUGH_THE_DAY = (0.25, 0.3, 0.35, 0.4, 0.45, 0.62, 0.7)  # one natural place through dusk and dawn as well
# The first run of two: the land. The second: everything else, what happens, windows and cards.
LAND = ("ground", "paving", "water", "trees", "tree-states", "rocks", "ores", "oil")
NIGHT = {"ground", "water", "trees", "ores", "machines", "steam", "nuclear", "silo", "defence", "vehicles", "lamps", "lamps-base", "robots", "tanks", "tanks-close"}
REFILLED = ("machines", "steam", "nuclear", "lamps-base")  # what runs dry, or has to happen just before the picture
NEAR = {"tanks": 2.0, "tanks-close": 5.0}  # stations pictured so many times nearer than the others

# --- the scene ---------------------------------------------------------------------------------------------------------------

STEP = (72, 44)     # tiles from one station's middle to the next
COLS = 7
ORIGIN = (40, 40)   # the first one's middle

PRELUDE = """local s=game.surfaces.nauvis local D=defines.direction local E,S,W,N=D.east,D.south,D.west,D.north
local X,Y=%d,%d local bad={}
local function mk(n,x,y,o) o=o or {} o.name=n o.position={X+x,Y+y} o.force=o.force or 'player' o.raise_built=true o.create_build_effect_smoke=false
 local ok,e=pcall(s.create_entity,o) if not ok or not e then bad[#bad+1]=n..(ok and '' or ': '..tostring(e):sub(1,80)) return nil end return e end
local function tiles(n,x,y,w,h) local t={} for i=0,w-1 do for j=0,h-1 do t[#t+1]={name=n,position={X+x+i,Y+y+j}} end end s.set_tiles(t) end
local function power(x,y) mk('electric-energy-interface',x,y) mk('substation',x+3,y) end
"""
DONE = " rcon.print('made '..table.concat(bad,'; '))"

GROUND = ["grass-1", "grass-2", "grass-3", "grass-4", "dry-dirt", "dirt-1", "dirt-2", "dirt-3", "dirt-4", "dirt-5", "dirt-6", "dirt-7",
          "sand-1", "sand-2", "sand-3", "red-desert-0", "red-desert-1", "red-desert-2", "red-desert-3", "nuclear-ground", "landfill"]
PAVING = ["stone-path", "concrete", "hazard-concrete-left", "hazard-concrete-right", "refined-concrete", "refined-hazard-concrete-left",
          "refined-hazard-concrete-right", "red-refined-concrete", "green-refined-concrete", "blue-refined-concrete", "yellow-refined-concrete",
          "landfill"]
TREES = ["tree-01", "tree-02", "tree-02-red", "tree-03", "tree-04", "tree-05", "tree-06", "tree-06-brown", "tree-07", "tree-08",
         "tree-08-brown", "tree-08-red", "tree-09", "tree-09-brown", "tree-09-red", "dry-tree", "dead-tree-desert", "dead-grey-trunk",
         "dead-dry-hairy-tree", "dry-hairy-tree"]
ORES = ["iron-ore", "copper-ore", "coal", "stone", "uranium-ore"]
AMOUNTS = [20, 100, 200, 600, 1800, 3800, 7000, 20000]
MACHINES = [("burner-mining-drill", 2), ("electric-mining-drill", 3), ("stone-furnace", 2), ("steel-furnace", 2), ("electric-furnace", 3),
            ("assembling-machine-1", 3), ("assembling-machine-2", 3), ("assembling-machine-3", 3), ("chemical-plant", 3), ("oil-refinery", 5),
            ("centrifuge", 3), ("lab", 3), ("beacon", 3), ("radar", 3), ("roboport", 4), ("biolab", 5), ("captive-biter-spawner", 5)]
SMALL = ["wooden-chest", "iron-chest", "steel-chest", "passive-provider-chest", "active-provider-chest", "storage-chest", "buffer-chest",
         "requester-chest", "small-lamp", "small-electric-pole", "medium-electric-pole", "constant-combinator", "display-panel",
         "programmable-speaker", "land-mine", "rail-signal", "rail-chain-signal", "pipe", "pipe-to-ground", "heat-pipe", "stone-wall", "gate",
         "burner-inserter", "inserter", "long-handed-inserter", "fast-inserter", "bulk-inserter", "stack-inserter",
         "arithmetic-combinator", "decider-combinator", "selector-combinator", "power-switch"]
UNITS = ["small-biter", "medium-biter", "big-biter", "behemoth-biter", "small-spitter", "medium-spitter", "big-spitter", "behemoth-spitter"]
WORMS = ["small-worm-turret", "medium-worm-turret", "big-worm-turret", "behemoth-worm-turret"]


def lua_list(names):
    return "{" + ",".join("'%s'" % n for n in names) + "}"


def recipes():
    return ("local function work(e) if not e then return end local n=e.name "
            "if n=='assembling-machine-1' or n=='assembling-machine-2' or n=='assembling-machine-3' then e.set_recipe('iron-gear-wheel') e.insert{name='iron-plate',count=100} "
            "elseif n=='chemical-plant' then e.set_recipe('sulfuric-acid') e.insert{name='iron-plate',count=50} e.insert{name='sulfur',count=100} e.insert_fluid{name='water',amount=2000} "
            "elseif n=='oil-refinery' then e.set_recipe('basic-oil-processing') e.insert_fluid{name='crude-oil',amount=2000} "
            "elseif n=='centrifuge' then e.set_recipe('uranium-processing') e.insert{name='uranium-ore',count=50} "
            "elseif n=='lab' or n=='biolab' then e.insert{name='automation-science-pack',count=100} e.insert{name='logistic-science-pack',count=100} "
            "elseif n:find('furnace') then e.insert{name='iron-ore',count=50} if n~='electric-furnace' then e.insert{name='coal',count=20} end "
            "elseif n=='burner-mining-drill' then e.insert{name='coal',count=20} "
            "elseif n=='beacon' then e.insert{name='speed-module',count=2} "
            "elseif n=='captive-biter-spawner' then e.insert{name='bioflux',count=20} end end ")


# Run out by the time a station is looked at: filled up again just before.
REFILL = ("for _,e in pairs(s.find_entities_filtered{area={{X-34,Y-20},{X+34,Y+20}},force='player'}) do pcall(work,e) "
          "if e.type=='generator' then pcall(e.insert_fluid,{name='steam',amount=200,temperature=e.name=='steam-turbine' and 500 or 165}) end "
          "if e.type=='boiler' then pcall(e.insert_fluid,{name='water',amount=200}) end end ")


def refill(i):
    return PRELUDE % centre(i) + recipes() + REFILL + (DRIVE if STATIONS[i][0] == "lamps-base" else "") + DONE


def grid(names_sizes, extra="", each="", per_row=8, gap=6, top=-14, left=-22):
    """Lua that puts the machines in rows."""
    rows = ",".join("{'%s',%d}" % (n, z) for n, z in names_sizes)
    return ("for i,r in ipairs({%s}) do local cx,cy=%d+((i-1)%%%d)*%d,%d+math.floor((i-1)/%d)*%d "
            "local off=(r[2]%%2==0) and 0 or 0.5 %s local e=mk(r[1],cx+off,cy+off%s) %s end "
            % (rows, left, per_row, gap, top, per_row, gap + 2, "", extra, each))


# Each station: its name and the Lua that builds it round its middle (X, Y), with `mk`, `tiles` and `power` from PRELUDE.
STATIONS = [
    ("ground", "for i,n in ipairs(%s) do tiles(n,-28+((i-1)%%7)*8,-16+math.floor((i-1)/7)*11,8,11) end" % lua_list(GROUND)),
    ("paving", "for i,n in ipairs(%s) do tiles(n,-24+((i-1)%%6)*8,-10+math.floor((i-1)/6)*10,6,7) end" % lua_list(PAVING)),
    ("water", "tiles('sand-1',-26,-15,26,30) tiles('dirt-3',0,-15,26,15) tiles('red-desert-1',0,0,26,15) tiles('water',-20,-10,40,20) tiles('deepwater',-12,-5,24,10) "
              "tiles('landfill',-3,-3,6,6) tiles('water-shallow',-20,-10,5,5) tiles('water-mud',15,-10,5,5) tiles('water-green',-20,5,8,5) "
              "mk('offshore-pump',-7.5,10,{direction=N}) mk('offshore-pump',8.5,-10,{direction=S}) mk('offshore-pump',-20,1.5,{direction=E}) mk('offshore-pump',20,3.5,{direction=W}) "
              "for i=1,6 do mk('fish',-16+i*5,7,{force='neutral'}) end"),
    ("trees", "for i,n in ipairs(%s) do for v=0,3 do local e=mk(n,-28+((i-1)%%10)*6,-15+math.floor((i-1)/10)*16+v*4,{force='neutral'}) if e then pcall(function() e.graphics_variation=v*2+1 end) end end end" % lua_list(TREES)),
    ("tree-states", "for i,n in ipairs({'tree-01','tree-02','tree-03','tree-04','tree-05','tree-06','tree-07','tree-08','tree-09'}) do for v=0,3 do local e=mk(n,-26+(i-1)*6,-12+v*5,{force='neutral'}) "
                    "if e then e.graphics_variation=1 if v==1 then pcall(function() e.tree_stage_index=math.ceil(e.tree_stage_index_max/2) end) elseif v==2 then pcall(function() e.tree_stage_index=e.tree_stage_index_max end) "
                    "elseif v==3 then pcall(function() e.tree_stage_index=e.tree_stage_index_max e.tree_gray_stage_index=e.tree_gray_stage_index_max end) end end end "
                    "mk(n..'-stump',-26+(i-1)*6,9,{force='neutral'}) end"),
    ("rocks", "for i,n in ipairs({'huge-rock','big-rock','big-sand-rock'}) do for v=0,7 do mk(n,-24+v*7,-10+(i-1)*9,{force='neutral'}) end end"),
    ("ores", "for r,n in ipairs(%s) do for a,c in ipairs({%s}) do for x=0,4 do for y=0,4 do mk(n,-26.5+(a-1)*7+x,-15.5+(r-1)*6+y,{amount=c,force='neutral'}) end end end end" % (lua_list(ORES), ",".join(map(str, AMOUNTS)))),
    ("oil", "power(-24,-10) for i,a in ipairs({30000,300000,1500000}) do mk('crude-oil',-18+i*8,-10,{amount=a,force='neutral'}) end "
            "for i=0,3 do mk('crude-oil',-16+i*9,0,{amount=600000,force='neutral'}) mk('pumpjack',-16+i*9,0,{direction=i*4}) mk('crude-oil',-16+i*9,9,{amount=600000,force='neutral'}) mk('pumpjack',-16+i*9,9,{direction=i*4,mirror=true}) "
            "mk('substation',-12+i*9,4) end "
            "for _,x in pairs({-15,-17}) do local p=mk('infinity-pipe',x,x==-15 and -2 or 7) if p then p.set_infinity_pipe_filter({name='crude-oil',percentage=0,mode='exactly'}) end end"),
    ("machines", "power(-28,-16) power(28,-16) for x=-20,20,10 do for y=-8,16,8 do mk('substation',x+2,y) end end "
                 "for x=-1,3 do for y=-1,3 do mk('iron-ore',-22+x,-14+y,{amount=5000,force='neutral'}) mk('iron-ore',-16+x,-14+y,{amount=5000,force='neutral'}) end end " + recipes()
                 + grid(MACHINES, each="work(e)") + " mk('steel-chest',-22.5,-15.5) mk('steel-chest',-15.5,-15.5)"),
    ("machines-idle", grid(MACHINES)),
    ("machines-hurt", grid(MACHINES[:16], each="if e then e.health=e.max_health*0.25 end")),
    ("machines-ghost", "for i,r in ipairs({%s}) do local cx,cy=-22+((i-1)%%8)*6,-14+math.floor((i-1)/8)*8 local off=(r[2]%%2==0) and 0 or 0.5 "
                       "mk('entity-ghost',cx+off,cy+off,{inner_name=r[1]}) end" % ",".join("{'%s',%d}" % m for m in MACHINES)),
    ("small", "for i,n in ipairs(%s) do for d=0,3 do mk(n,-30.5+((i-1)%%16)*4,-15.5+math.floor((i-1)/16)*16+d*3.5,{direction=d*4}) end end" % lua_list(SMALL)),
    ("steam", "tiles('water',-28,-16,8,32) mk('offshore-pump',-20,-0.5,{direction=E}) for x=-18,-11 do mk('pipe',x+0.5,-0.5) end "
              "for k,y in ipairs({-9,-1,7}) do local b=mk('boiler',-8.5,y+0.0,{direction=E}) if b then b.insert{name='coal',count=50} b.insert_fluid{name='water',amount=200} end "
              "local e1=mk('steam-engine',-5+0.5,y+0.5,{direction=E}) local e2=mk('steam-engine',0.5,y+0.5,{direction=E}) for _,e in pairs({e1,e2}) do e.insert_fluid{name='steam',amount=200,temperature=165} end end "
              "mk('substation',4,-4) mk('substation',4,6) mk('radar',8.5,-8.5) mk('electric-furnace',8.5,-3.5).insert{name='iron-ore',count=50} mk('electric-furnace',8.5,1.5).insert{name='iron-ore',count=50} "
              "for i=0,2 do for j=0,2 do mk('solar-panel',14.5+i*3,-10.5+j*3) end mk('accumulator',14+i*3,2) end mk('substation',23,-4) mk('substation',13,0) for i=0,3 do mk('small-lamp',10.5+i*3,8.5) end mk('substation',14,6)"),
    ("nuclear", "local function heat(e,t) if e then e.temperature=t end end for i,p in ipairs({{-6.5,-6.5},{-1.5,-6.5},{-6.5,-1.5},{-1.5,-1.5}}) do local r=mk('nuclear-reactor',p[1],p[2]) if r then r.insert{name='uranium-fuel-cell',count=10} heat(r,800) end end "
                "for x=1,14 do heat(mk('heat-pipe',x+0.5,-6.5),700) end for i=0,3 do local h=mk('heat-exchanger',2.5+i*4,-8.5,{direction=N}) if h then heat(h,650) h.insert_fluid{name='water',amount=200} end "
                "local t=mk('steam-turbine',2.5+i*4,-12.5,{direction=N}) if t then t.insert_fluid{name='steam',amount=200,temperature=500} end end mk('substation',19,-12) mk('substation',0,-12) mk('radar',22.5,-12.5) "
                "for i,t in ipairs({15,150,300,500,700,1000}) do for x=0,3 do heat(mk('heat-pipe',-20.5+(i-1)*7+x,8.5),t) end heat(mk('nuclear-reactor',-18.5+(i-1)*8,13.5),t) end"),
    ("rails", "for i=-14,13 do mk('straight-rail',i*2+1,-9,{direction=E}) mk('straight-rail',i*2+1,3,{direction=E}) end mk('train-stop',10,-11,{direction=E}) mk('rail-signal',-6.5,-7.5,{direction=W}) mk('rail-chain-signal',-14.5,-7.5,{direction=W}) "
              "local l=mk('locomotive',6,-9,{direction=E}) if l then l.insert{name='coal',count=50} end for i,n in ipairs({'cargo-wagon','fluid-wagon','artillery-wagon'}) do mk(n,6-7*i,-9,{direction=E}) end "
              "for i=0,3 do mk('locomotive',-20+i*12,3,{direction=E}) end"),
    ("rail-curves", "for i=0,3 do mk('curved-rail-a',-20+i*12,-10,{direction=i*4}) mk('curved-rail-b',-20+i*12,0,{direction=i*4}) mk('half-diagonal-rail',-20+i*12,8,{direction=i*4}) mk('straight-rail',-14+i*12,14,{direction=i*2}) end"),
    ("robots", "power(-20,-8) local r=mk('roboport',-8,-4) r.insert{name='logistic-robot',count=20} r.insert{name='construction-robot',count=20} mk('substation',-4,0) mk('roboport',10,-4).insert{name='construction-robot',count=5} mk('substation',6,0) "
               "local st=mk('storage-chest',-1.5,8.5) st.insert{name='iron-plate',count=2000} mk('passive-provider-chest',-14.5,8.5).insert{name='copper-plate',count=2000} "
               "local q=mk('requester-chest',14.5,8.5) q.get_logistic_point(defines.logistic_member_index.logistic_container).get_section(1).set_slot(1,{value='copper-plate',min=1000}) "
               "for i=0,3 do mk('entity-ghost',-4.5+i*3,-12.5,{inner_name='stone-furnace'}) end st.insert{name='stone-furnace',count=10}"),
    ("silo", "power(-26,-12) local r=mk('rocket-silo',-12.5,0.5) mk('substation',-18,-6) if r then r.rocket_parts=r.prototype.rocket_parts_required end mk('cargo-landing-pad',8,0) mk('cargo-bay',14,-2) mk('landing-pad-unloading-bay',8,-6) mk('rocket-silo',24.5,8.5)"),
    ("enemies", "for i,n in ipairs(%s) do for d=0,3 do local e=mk(n,-27+(i-1)*5,-15+d*4,{force='enemy',direction=d*4}) if e then e.disabled_by_script=true end end end "
                "for i,n in ipairs(%s) do local w=mk(n,-24+(i-1)*7,6,{force='enemy'}) if w then w.disabled_by_script=true end end for i,n in ipairs({'biter-spawner','spitter-spawner'}) do local e=mk(n,6+(i-1)*10,7,{force='enemy'}) if e then e.disabled_by_script=true end end"
                % (lua_list(UNITS), lua_list(WORMS))),
    ("corpses", "for i,n in ipairs(%s) do for d=0,3 do local e=mk(n,-27+(i-1)*5,-15+d*4,{force='enemy',direction=d*4}) if e then e.die() end end end "
                "for i,n in ipairs(%s) do local w=mk(n,-24+(i-1)*7,6,{force='enemy'}) if w then w.die() end end for i,n in ipairs({'biter-spawner','spitter-spawner'}) do local e=mk(n,6+(i-1)*10,7,{force='enemy'}) if e then e.die() end end"
                % (lua_list(UNITS), lua_list(WORMS))),
    ("remnants", grid([m for m in MACHINES if m[0] not in ("captive-biter-spawner",)] + [("gun-turret", 2), ("laser-turret", 2), ("steam-engine", 3), ("nuclear-reactor", 5), ("storage-tank", 3), ("solar-panel", 3)],
                      each="if e then e.die() end")),
    ("defence", "power(-26,-13) for i=0,4 do mk('substation',-18+i*9,-8) end for i=0,3 do mk('gun-turret',-20+i*4,-3,{direction=i*4}).insert{name='firearm-magazine',count=20} mk('laser-turret',-2+i*4,-3,{direction=i*4}) end "
                "for i=0,3 do local f=mk('flamethrower-turret',-20+i*6,4,{direction=i*4}) if f then f.insert_fluid{name='light-oil',amount=100} end end mk('artillery-turret',8.5,4.5).insert{name='artillery-shell',count=5} "
                "for x=-24,24 do if x~=0 and x~=1 then mk('stone-wall',x+0.5,11.5) end end mk('gate',0.5,11.5,{direction=E}) mk('gate',1.5,11.5,{direction=E}) for y=-1,8 do mk('stone-wall',24.5,y+0.5) end"),
    ("vehicles", "for i=0,3 do mk('car',-22+i*6,-8,{direction=i*4}) mk('tank',-22+i*6,0,{direction=i*4}) mk('spidertron',8+i*6,-4) end mk('car',-20,8).color={1,0.2,0.1} local t=mk('tank',-10,8) t.health=t.max_health*0.2"),
    ("fluids", "for i,f in ipairs({'water','crude-oil','heavy-oil','light-oil','petroleum-gas','sulfuric-acid','lubricant','steam'}) do local x=-26+(i-1)*7 local t=mk('storage-tank',x+0.5,-10.5) if t then t.insert_fluid{name=f,amount=15000,temperature=f=='steam' and 165 or nil} end "
               "for k=0,4 do local p=mk('pipe',x+0.5+2*0,-3.5+k) if p then p.insert_fluid{name=f,amount=100,temperature=f=='steam' and 165 or nil} end end mk('pump',x+0.5,4,{direction=S}) mk('pipe-to-ground',x+0.5,6.5,{direction=N}) mk('pipe-to-ground',x+0.5,11.5,{direction=S}) end"),
    ("flipped", "power(-28,-12) mk('substation',-10,-4) mk('substation',8,-4) mk('substation',8,8) for k=0,1 do local y,m=-8+k*14,(k==1) for d=0,3 do local x=-22+d*8 "
                "mk('crude-oil',x,y,{amount=600000,force='neutral'}) mk('pumpjack',x,y,{direction=d*4,mirror=m}) end "
                "for d=0,3 do mk('burner-mining-drill',8+d*6,y-3,{direction=d*4,mirror=m}) mk('recycler',8+d*6,y+3,{direction=d*4,mirror=m}) end end"),
    ("lamps", "power(-26,-12) for i,c in ipairs({{1,1,1},{1,0,0},{0,1,0},{0,0,1},{1,1,0},{1,0,1},{0,1,1},{1,0.5,0}}) do local l=mk('small-lamp',-22+(i-1)*6,-6) if l then l.always_on=true l.color={c[1],c[2],c[3],1} end mk('small-lamp',-22+(i-1)*6,2) end "
              "for x=-20,20,8 do mk('substation',x,-2) end for i=0,3 do mk('stone-furnace',-20+i*6,9).insert{name='coal',count=5} end"),
    # What stands under a lamp: one lamp alone on the left with everything at 2 to 16 tiles from it, a group of lamps on the right, a coloured
    # one at the far end; belts with items through all of it, machines, chests, poles, walls, trees, and a character walking against a wall.
    # (After `lamps`, which stays as it is: its Factorio pictures of earlier runs are used again.)
    ("lamps-base", "power(-31,-18) for x=-14,22,12 do mk('substation',x,-13) end mk('small-lamp',-19.5,0.5) for i=0,2 do mk('small-lamp',10.5+i*5,0.5) end "
                   "mk('substation',5,-1) mk('substation',24,-1) local g=mk('small-lamp',29.5,6.5) if g then g.always_on=true g.color={0.2,0.5,1,1} end mk('medium-electric-pole',-12.5,-6.5) mk('medium-electric-pole',-18.5,-2.5) "
                   "for x=-28,27 do local b=mk('transport-belt',x+0.5,3.5,{direction=E}) if b then b.get_transport_line(1).insert_at_back{name=x%2==0 and 'iron-gear-wheel' or 'iron-plate'} b.get_transport_line(2).insert_at_back{name='copper-plate'} end end "
                   "for _,x in ipairs({-15.5,-9.5,-3.5,8.5,14.5,20.5}) do local m=mk('assembling-machine-2',x,-3.5) if m then m.set_recipe('iron-gear-wheel') m.insert{name='iron-plate',count=100} end end "
                   "for _,x in ipairs({-17.5,-14.5,-10.5,-6.5,-3.5,11.5,15.5,19.5}) do mk('steel-chest',x,6.5) end for _,x in ipairs({-22,-8,17}) do mk('stone-furnace',x,-8).insert{name='coal',count=5} end "
                   "for x=-26,-4 do mk('stone-wall',x+0.5,9.5) end for i,x in ipairs({-25,-17,-9,-3,12,18}) do mk('tree-0'..i,x,13,{force='neutral'}) end mk('car',-13,16) mk('car',14,16) "
                   "mk('stone-wall',-15.5,1.5) local c=mk('character',-16.5,1.5) if c then c.walking_state={walking=true,direction=E} end mk('character',12.5,1.8) "
                   "for x=-26,-21 do for y=-6,-1 do mk('iron-ore',x+0.5,y+0.5,{amount=50000,force='neutral'}) end end mk('electric-mining-drill',-23.5,-3.5) for x=-27,-22 do mk('pipe',x+0.5,-0.5) end"),
    # From north to south a quarter full, half full, full; water, heavy oil, sulfuric acid, each in both directions; steam, an empty one, a lamp.
    ("tanks", "for r,part in ipairs({0.25,0.5,1}) do for c,f in ipairs({'water','heavy-oil','sulfuric-acid'}) do for d=0,1 do "
              "local t=mk('storage-tank',-13.5+(c-1)*8+d*4,-6.5+(r-1)*6,{direction=d*4}) if t then t.insert_fluid{name=f,amount=25000*part} end end end end "
              "local t=mk('storage-tank',10.5,-6.5) if t then t.insert_fluid{name='steam',amount=12500,temperature=165} end mk('storage-tank',10.5,-0.5) "
              "power(15,1) local l=mk('small-lamp',10.5,2.5) if l then l.always_on=true end"),
    ("tanks-close", "for i,f in ipairs({'water','heavy-oil'}) do local t=mk('storage-tank',-3.5+(i-1)*4,0.5,{direction=(i-1)*4}) if t then t.insert_fluid{name=f,amount=6250*(i+1)} end end "
                    "local t=mk('storage-tank',4.5,0.5) if t then t.insert_fluid{name='steam',amount=12500,temperature=165} end"),
]
# Before `lamps-base` is pictured: a car drives along its belt and rolls out, for the tracks and the dust behind it.
DRIVE = ("for _,e in pairs(s.find_entities_filtered{name='car',area={{X-34,Y+4},{X+34,Y+6}}}) do e.destroy() end "
         "local c=mk('car',-27,5,{direction=E}) if c then c.speed=0.4 end ")


def centre(i):
    return ORIGIN[0] + (i % COLS) * STEP[0], ORIGIN[1] + (i // COLS) * STEP[1]


def bounds():
    rows = (len(STATIONS) + COLS - 1) // COLS
    return ORIGIN[0] - 40, ORIGIN[1] - 26, ORIGIN[0] + (COLS - 1) * STEP[0] + 40, ORIGIN[1] + (rows - 1) * STEP[1] + 26


GROUND_LUA = """
if remote.interfaces.freeplay then remote.call('freeplay','set_skip_intro',true) remote.call('freeplay','set_disable_crashsite',true) end
storage.f3d.owner_pick=0 local s=game.surfaces.nauvis s.always_day=true s.peaceful_mode=true game.map_settings.enemy_expansion.enabled=false
local a={{%d,%d},{%d,%d}} s.request_to_generate_chunks({(a[1][1]+a[2][1])/2,(a[1][2]+a[2][2])/2},math.ceil((a[2][1]-a[1][1])/64)+1) s.force_generate_chunk_requests()
for _,e in pairs(s.find_entities_filtered{area=a}) do if e.valid and e.type~='character' then e.destroy() end end
for _,e in pairs(s.find_entities_filtered{force='enemy'}) do e.destroy() end
local t={} for x=a[1][1],a[2][1]-1 do for y=a[1][2],a[2][2]-1 do t[#t+1]={name='grass-1',position={x,y}} end end s.set_tiles(t) s.destroy_decoratives{area=a}
game.forces.player.research_all_technologies() rcon.print('ground')
"""


def build(lua, only=()):
    """`lua(text)` runs text in the bridge's state. Returns {station: what could not be made}."""
    lua(GROUND_LUA % bounds())
    said = {}
    for i, (name, code) in enumerate(STATIONS):
        if only and name not in only:
            continue
        x, y = centre(i)
        said[name] = lua(PRELUDE % (x, y) + code + DONE)
    return said


# What happens on ground of its own: the Lua that starts it, and the seconds after it at which both games are pictured.
WOOD = "for i=-5,5 do for j=-3,3 do mk('tree-0'..(1+(i+j+20)%5),i*2.5,j*2.5,{force='neutral'}) end end "
SHELL = "s.create_entity{name='%s',position={X-14,Y},target={X,Y},force='player',speed=%s,source=storage.f3d.puppet} "
MOVING = {
    "fire": (WOOD + "for i=-2,2 do mk('fire-flame',i*4,0,{initial_ground_flame_count=20}) end", (2.0, 8.0, 25.0)),
    "burnt": (WOOD + "for i=-5,5 do mk('fire-flame',i*2.5,0,{initial_ground_flame_count=20}) mk('fire-flame',i*2.5,5,{initial_ground_flame_count=20}) end", (45.0,)),
    "poison": ("for i=0,5 do mk('small-biter',-5+i*2,2,{force='enemy'}).disabled_by_script=true end mk('poison-cloud',0,0)", (1.0, 4.0, 9.0)),
    "grenade": ("for i=-4,4 do for j=-3,3 do s.create_decoratives{decoratives={{name='green-hairy-grass',position={X+i,Y+j},amount=2}}} end end " + SHELL % ("grenade", 0.4), (0.4, 0.9, 4.0)),
    "artillery": ("for i=0,3 do mk('medium-biter',-4+i*3,1,{force='enemy'}).disabled_by_script=true end " + SHELL % ("artillery-projectile", 1), (0.35, 0.7, 4.0)),
    "attack": ("s.peaceful_mode=false for i=-10,10 do mk('stone-wall',i+0.5,3.5) end for i=-2,2 do mk('gun-turret',i*4,7).insert{name='firearm-magazine',count=20} end mk('laser-turret',10,7) power(18,12) "
               "local g=s.create_unit_group{position={X,Y-14},force='enemy'} for i,n in ipairs({'small-biter','medium-biter','big-biter','small-spitter','medium-spitter','big-spitter'}) do for k=0,2 do "
               "local u=mk(n,-10+i*3,-16-k*2,{force='enemy'}) if u then g.add_member(u) end end end g.set_command{type=defines.command.attack_area,destination={X,Y+6},radius=12}", (2.0, 5.0, 10.0)),
    "remains": ("for i,n in ipairs({'assembling-machine-2','steel-furnace','steam-engine','solar-panel','gun-turret','storage-tank'}) do local e=mk(n,-15+(i-1)*6,0) if e then e.die('enemy') end end", (0.3, 1.5, 5.0)),
    "launch": ("local r=s.find_entities_filtered{name='rocket-silo',area={{X-20,Y-10},{X,Y+10}}}[1] local ok,e=pcall(r.launch_rocket,{type=defines.cargo_destination.orbit}) if not (ok and e) then bad[#bad+1]=tostring(e) end",
               (2.0, 6.0, 10.0, 14.0)),  # the finished rocket of the station "silo"
    "reactor": ("local r=mk('nuclear-reactor',0.5,0.5) r.temperature=1000 r.insert{name='uranium-fuel-cell',count=5} mk('heat-pipe',4.5,0.5) r.die('enemy')", (0.5, 2.0, 6.0)),
    "atomic": ("for i=-10,10 do for j=-10,10 do s.create_decoratives{decoratives={{name='green-hairy-grass',position={X+i,Y+j},amount=1}}} end end for i=0,4 do mk('stone-wall',-12+i*6,6) mk('tree-01',-12+i*6,-7,{force='neutral'}) end "
               + SHELL % ("atomic-rocket", 1), (0.6, 2.5, 12.0)),
}
# (With their events: Zenith hears of ground and trees a script changes only through them.)
FRESH = """local s=game.surfaces.nauvis local x,y=%d,%d local a={{x-40,y-40},{x+40,y+40}} s.request_to_generate_chunks({x,y},2) s.force_generate_chunk_requests()
for _,e in pairs(s.find_entities_filtered{area=a}) do if e.valid and e.type~='character' then e.destroy({raise_destroy=true}) end end
for _,e in pairs(s.find_entities_filtered{force='enemy',type='unit'}) do e.destroy() end
s.destroy_decoratives{area=a} local t={} for i=x-40,x+39 do for j=y-40,y+39 do t[#t+1]={name='grass-1',position={i,j}} end end s.set_tiles(t,true,true,true,true) rcon.print(1)"""
WINDOWS = (("machines", "assembling-machine-2"), ("machines", "electric-furnace"), ("machines", "electric-mining-drill"), ("machines", "chemical-plant"),
           ("machines", "roboport"), ("small", "steel-chest"), ("small", "requester-chest"), ("small", "programmable-speaker"), ("small", "inserter"),
           ("steam", "boiler"), ("steam", "accumulator"), ("nuclear", "nuclear-reactor"), ("rails", "train-stop"), ("rails", "locomotive"),
           ("defence", "gun-turret"), ("silo", "rocket-silo"), ("silo", "cargo-landing-pad"), ("fluids", "storage-tank"),
           ("steam", "steam-engine"), ("steam", "solar-panel"), ("silo", "cargo-bay"))
# Pointed at in both, for the card beside the screen.
CARDS = (("machines", "assembling-machine-2"), ("machines", "electric-mining-drill"), ("machines", "centrifuge"), ("machines-idle", "electric-furnace"),
         ("steam", "accumulator"), ("steam", "solar-panel"), ("steam", "small-lamp"), ("steam", "steam-engine"), ("nuclear", "heat-pipe"), ("nuclear", "nuclear-reactor"),
         ("rails", "rail-signal"), ("defence", "gate"), ("enemies", "big-worm-turret"), ("trees", "tree-01"), ("ores", "uranium-ore"))
# Places as the map made them, picked west of the scene: how well each square of 40 tiles fits.
PLACES = """
local s=game.surfaces.nauvis local best,used={},{}
local function far(x,y) for _,u in pairs(used) do if math.abs(u[1]-x)<80 and math.abs(u[2]-y)<80 then return false end end return true end
local function pick(what,score) local b,bs=nil,0 for cx=-13,-3 do for cy=-12,12 do local x,y=cx*32,cy*32 if far(x,y) then
local v=score({{x-30,y-20},{x+30,y+20}}) if v>bs then b,bs={x,y},v end end end end if b then used[#used+1]=b best[what]=b end end
local function tiles(a,n) return s.count_tiles_filtered{area=a,name=n} end local function things(a,t) return s.count_entities_filtered{area=a,type=t} end
pick('cliffs',function(a) return things(a,'cliff') end)
pick('shore',function(a) local w=s.count_tiles_filtered{area=a,collision_mask='water_tile'} return math.min(w,2400-w) end)
pick('forest',function(a) return things(a,'tree') end)
pick('desert',function(a) return tiles(a,{'red-desert-0','red-desert-1','red-desert-2','red-desert-3','sand-1','sand-2','sand-3'})-5*things(a,'tree') end)
pick('meadow',function(a) return tiles(a,{'grass-1','grass-2','grass-3','grass-4'})-10*things(a,{'tree','cliff'}) end)
pick('edges',function(a) local g=tiles(a,{'grass-1','grass-2','grass-3','grass-4'}) local d=tiles(a,{'red-desert-0','red-desert-1','dirt-1','dirt-2','dirt-3','dirt-4','dirt-5','dirt-6','dirt-7','dry-dirt','sand-1','sand-2','sand-3'}) return math.min(g,d)-5*things(a,'tree') end)
rcon.print(helpers.table_to_json(best))"""
WILD = """local s=game.surfaces.nauvis s.request_to_generate_chunks({-256,0},14) s.force_generate_chunk_requests()
for _,e in pairs(s.find_entities_filtered{force='enemy'}) do e.destroy() end rcon.print(1)"""
ENTITIES = """local s=game.surfaces.nauvis local o={} for _,e in pairs(s.find_entities_filtered{area={{%d,%d},{%d,%d}}}) do
if e.valid and e.type~='character' and e.type~='spider-leg' and not e.name:find('shadow') and (e.type~='corpse' or e.name:find('remnants')) then o[#o+1]=e.name..'|'..string.format('%%.1f|%%.1f',e.position.x,e.position.y) end end
helpers.write_file('station.txt',table.concat(o,'\\n'),false,0) rcon.print(#o)"""


# --- the clients -----------------------------------------------------------------------------------------------------------

# Zenith's side: runs the little scripts this tool hands it, one after another, and writes what each returns.
DRIVER = r'''extends SceneTree
var _dir := ""


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--live-to="):
			_dir = arg.get_slice("=", 1)
	if DisplayServer.get_name() != "headless":
		DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	_run.call_deferred()


func _run() -> void:
	var main: Node = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	var bridge := root.get_node("Bridge")
	var limit := Time.get_ticks_msec() + 180000
	while not bridge.world_ready:
		await process_frame
		if Time.get_ticks_msec() > limit:
			print("planet_nauvis: no world")
			quit(1)
			return
	print("planet_nauvis: here")
	var done := 0
	while true:
		var text := FileAccess.get_file_as_string(_dir.path_join("todo.txt"))
		var lines := text.left(text.rfind("\n") + 1).split("\n", false)
		if lines.size() <= done:
			await process_frame
			continue
		var line := lines[done]
		done += 1
		if line == "quit":
			break
		var s := GDScript.new()
		s.source_code = FileAccess.get_file_as_string(line.get_slice("|", 0))
		var out: Variant = {"error": "does not parse"}
		if s.reload() == OK:
			out = await (s.new() as Object).call("run", self, main, line.get_slice("|", 1))
		var f := FileAccess.open(_dir.path_join("out-%d.json" % done), FileAccess.WRITE)
		f.store_string(JSON.stringify(out))
		f.close()
		print("planet_nauvis: done %d" % done)
	quit()
'''

# "0": the player's own view with the interface; "1,<n>": Factorio's view, n times nearer than a whole station; "2": the angled view, clean.
VIEW = """
var on: bool = not arg.begins_with("0")
main.rig.leave_factorio_view()
if arg.begins_with("1"):
	main.rig.toggle_factorio_view()
	main.rig.distance *= WIDE / float(arg.get_slice(",", 1))
	main.rig._distance_goal = main.rig.distance
	main.rig._factorio_snap = [main.rig._yaw_goal, main.rig.pitch_degrees, main.rig._distance_goal]  # still Factorio's flat view, only wider
load("res://scripts/ui/interface_state.gd").set_hidden(&"clean_shot", on, tree)
main.hud.visible = not on
main.avatar.visible = not on
return main.rig.distance
"""

# Waits until everything in view is drawn (at most 12 s), then the picture.
SHOT = """
var limit := Time.get_ticks_msec() + int(float(arg.get_slice(",", 0)) * 1000.0)
var full = load("res://scripts/world/full_detail.gd")
await tree.create_timer(0.3).timeout
while Time.get_ticks_msec() < limit and not (full.settled(main) and main.decoratives.settled()):
	await tree.process_frame
var waited := Time.get_ticks_msec() >= limit
if DisplayServer.get_name() != "headless":
	await RenderingServer.frame_post_draw
	tree.root.get_texture().get_image().save_png(arg.get_slice(",", 1))
return {"fps": Engine.get_frames_per_second(), "gave_up": waited}
"""

HOLDS = """
var a: Array = JSON.parse_string(arg)
var w = main.world
var ents := []
for rec in w.entities_overlapping(Rect2(a[0], a[1], a[2], a[3])):
	var p = w.protos.entity(int(rec.proto_id))
	if p != null:
		ents.append([p.name, rec.pos.x, rec.pos.y])
var movers := []
for unit in main.movers._movers:
	var at = main.movers.position_of(unit)
	if at is Vector3 and Rect2(a[0], a[1], a[2], a[3]).has_point(Vector2(at.x, at.z)):
		movers.append(main.movers.proto_name_of(unit))
return {"ents": ents, "movers": movers}
"""

OPEN = """
var a: Array = JSON.parse_string(arg)
var ui: Node = main.hud.ui
for rec in main.world.entities_overlapping(Rect2(a[1] - 0.6, a[2] - 0.6, 1.2, 1.2)):
	var p = main.world.protos.entity(int(rec.proto_id))
	if p == null or p.name != a[0]:
		continue
	main.input._request_open(rec.unit, {"t": "open", "u": rec.unit, "p": rec.proto_id, "x": rec.fixed.x, "y": rec.fixed.y})
	var limit := Time.get_ticks_msec() + 3000
	while not ui.screen.is_open() and Time.get_ticks_msec() < limit:
		await tree.process_frame
	await tree.create_timer(0.7).timeout
	return ui.screen.title_text() if ui.screen.is_open() else ""
for unit in main.movers._movers:  # trains and vehicles
	var at = main.movers.position_of(unit)
	if main.movers.proto_name_of(unit) != a[0] or not at is Vector3 or Vector2(at.x, at.z).distance_to(Vector2(a[1], a[2])) > 1.5:
		continue
	main.input._request_open(unit, {"t": "open", "u": unit, "p": main.movers.proto_of(unit), "x": int(a[1] * 256.0), "y": int(a[2] * 256.0)})
	await tree.create_timer(1.5).timeout
	return ui.screen.title_text() if ui.screen.is_open() else ""
return "not there"
"""
# The card of the entity pointed at, for as long as the picture needs.
CARD = """
var a: Array = JSON.parse_string(arg)
var ui: Node = main.hud.ui
main.input.set_process(false)
if a.is_empty():
	ui.set_selected(null)
	main.input.set_process(true)
	return ""
for rec in main.world.entities_overlapping(Rect2(a[1] - 0.6, a[2] - 0.6, 1.2, 1.2)):
	var p = main.world.protos.entity(int(rec.proto_id))
	if p != null and p.name == a[0]:
		var limit := Time.get_ticks_msec() + 900
		while Time.get_ticks_msec() < limit:
			ui.set_selected(rec, false, false)
			await tree.process_frame
		return "shown"
return "not there"
"""
CLOSE = "main.hud.ui.screen.close()\nreturn true"


def one_line(lua):
    return " ".join(line.strip() for line in lua.strip().splitlines())


class Zenith:
    """One Zenith client, told what to do through a file."""

    def __init__(self, a, out, cap, rest, settings="", stop=None):
        self.stop = stop  # a threading.Event that ends every wait at once (closer_looks.py: a person is here)
        self.out, self.asked, self.done, self.here = out, 0, 0, threading.Event()
        for old in out.glob("out-*.json"):
            old.unlink()
        (out / "todo.txt").write_text("", encoding="utf-8")
        (out / "driver.gd").write_text(DRIVER, encoding="utf-8", newline="\n")
        (out / "appdata").mkdir(exist_ok=True)
        profile = test_profile.for_tool(a.profile, REPO)
        print(profile["line"], flush=True)
        cfg = test_profile.fresh_settings(out / "settings.cfg")
        cfg.write_text('[graphics]\n\nwindow_mode="windowed"\nresolution="1920x1080"\n' + settings, encoding="utf-8", newline="\n")
        view = ["--headless"] if a.headless else ["--position", "20000,20000", "--resolution", "1920x1080"]
        self.log = out / "godot.log"
        cmd = cap.apply([a.godot, "--path", str(REPO / "client"), "--audio-driver", "Dummy", "--log-file", str(self.log), *view,
                         "-s", (out / "driver.gd").as_posix(), "--", f"--factorio-port={a.port}", f"--port={a.port + 3}", "--no-menu",
                         "--factorio-player=", f"--settings-file={cfg}", f"--live-to={out.as_posix()}", *profile["args"], *rest])
        self.proc = owner_game.open_window(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8",
                                           errors="replace", creationflags=HIDDEN, env=dict(os.environ, APPDATA=str(out / "appdata"), LOCALAPPDATA=str(out / "appdata")))
        threading.Thread(target=self._listen, daemon=True).start()
        try:
            limit = time.time() + 200
            while not self.here.wait(0.2):
                self._stopped()
                if time.time() > limit or self.proc.poll() is not None:
                    raise RuntimeError("Zenith got no world (see client.log)")
        except BaseException:
            self.end()  # nobody else knows of it yet
            raise

    def _stopped(self):
        if self.stop is not None and self.stop.is_set():
            raise RuntimeError("stopped")

    def end(self):
        """At once, with all it started: Godot's console program has the real Zenith as its child."""
        owner_game.end_tree(self.proc.pid)
        try:
            self.proc.wait(10)
        except subprocess.TimeoutExpired:
            self.proc.kill()

    def _listen(self):
        with open(self.out / "client.log", "w", encoding="utf-8") as log:
            for line in self.proc.stdout:
                log.write(line)
                log.flush()
                if "SCRIPT ERROR" in line or "Parse Error" in line:
                    print("Zenith:", line.strip()[:260], flush=True)
                if "planet_nauvis: here" in line:
                    self.here.set()
                if "planet_nauvis: done " in line:
                    self.done = int(line.split("planet_nauvis: done ")[1])

    def start(self, code, arg=""):
        self.asked += 1
        body = "\n".join("\t" + line for line in code.strip("\n").splitlines())
        script = self.out / f"ask-{self.asked}.gd"
        script.write_text(f"extends RefCounted\nconst WIDE := {WIDE}\n\n\nfunc run(tree, main, arg):\n{body}\n", encoding="utf-8", newline="\n")
        with open(self.out / "todo.txt", "a", encoding="utf-8", newline="\n") as todo:
            todo.write(f"{script.as_posix()}|{arg}\n")
        return self.asked

    def answer(self, number, seconds=60.0):
        limit = time.time() + seconds
        while self.done < number:
            self._stopped()
            if self.proc.poll() is not None or time.time() > limit:
                raise RuntimeError(f"Zenith did not answer (see client.log and ask-{number}.gd)")
            time.sleep(0.03)
        got = json.loads((self.out / f"out-{number}.json").read_text(encoding="utf-8"))
        if got is None or isinstance(got, dict) and "error" in got:
            raise RuntimeError(f"ask-{number}.gd failed in Zenith (see client.log)")
        return got

    def ask(self, code, arg="", seconds=60.0):
        return self.answer(self.start(code, arg), seconds)

    def close(self):
        if self.proc.poll() is None:
            if self.stop is not None and self.stop.is_set():
                return self.end()
            with open(self.out / "todo.txt", "a", encoding="utf-8", newline="\n") as todo:
                todo.write("quit\n")
            try:
                self.proc.wait(25)
            except subprocess.TimeoutExpired:
                self.end()


class LastInput(ctypes.Structure):
    _fields_ = [("size", ctypes.c_uint), ("tick", ctypes.c_uint)]


def unused_for():
    """Seconds since a key or the mouse was last used on this PC."""
    last = LastInput(ctypes.sizeof(LastInput), 0)
    ctypes.windll.user32.GetLastInputInfo(ctypes.byref(last))
    return ((ctypes.windll.kernel32.GetTickCount() - last.tick) & 0xFFFFFFFF) / 1000.0


def used_since(began):
    return unused_for() < time.time() - began - 1.0


class Memory(ctypes.Structure):
    _fields_ = [("size", ctypes.c_ulong), ("load", ctypes.c_ulong)] + [(n, ctypes.c_ulonglong) for n in (
        "total", "free", "page_total", "page_free", "virtual_total", "virtual_free", "extended_free")]


def wait_for_memory(needed=4.0, seconds=120.0):
    """Two games and a server want some room: waits for so many GB free, then gives up."""
    limit = time.time() + seconds
    while True:
        m = Memory(ctypes.sizeof(Memory))
        ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(m))
        if m.free / 2**30 >= needed:
            return
        if time.time() > limit:
            raise RuntimeError(f"only {m.free / 2**30:.1f} GB of memory free: not run")
        time.sleep(5.0)


class WindowPlacement(ctypes.Structure):
    _fields_ = [("length", ctypes.c_uint), ("flags", ctypes.c_uint), ("show", ctypes.c_uint), ("min_x", ctypes.c_long), ("min_y", ctypes.c_long),
                ("max_x", ctypes.c_long), ("max_y", ctypes.c_long), ("left", ctypes.c_long), ("top", ctypes.c_long), ("right", ctypes.c_long),
                ("bottom", ctypes.c_long)]


def off_the_screen(pid):
    """That process's window past the screens' edge and shown, without the focus: a minimised Factorio may draw no pictures."""
    user = ctypes.WinDLL("user32")
    kind = ctypes.WINFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)
    found = []

    def each(window, _):
        owner = ctypes.c_ulong()
        user.GetWindowThreadProcessId(ctypes.c_void_p(window), ctypes.byref(owner))
        if owner.value == pid and user.IsWindowVisible(ctypes.c_void_p(window)):
            found.append(window)
        return True

    user.EnumWindows(kind(each), None)
    for window in found:
        place = WindowPlacement(ctypes.sizeof(WindowPlacement), 0, 4, -1, -1, -1, -1, 20000, 20000, 20000 + SIZE[0], 20000 + SIZE[1])  # 4: SW_SHOWNOACTIVATE
        user.SetWindowPlacement(ctypes.c_void_p(window), ctypes.byref(place))
    return bool(found)


class Player:
    """A player in Factorio itself, joined to the server, in folders of its own (as tools/look/two_teams_live.py)."""

    def __init__(self, server, out):
        self.home = out / "factorio-player"
        safe_delete.remove_tree(self.home)
        (self.home / "mods").mkdir(parents=True)
        data = (server.factorio_bin.parent.parent.parent / "data").resolve()
        volumes = "".join(f"{v}-volume=0\n" for v in ("master", "game-effects", "music", "ambient", "gui-effects", "alert", "environment", "walking-sound"))
        (self.home / "config.ini").write_text(
            f"[path]\nread-data={data}\nwrite-data={self.home}\n[sound]\n{volumes}[graphics]\nfull-screen=false\n"
            "minimize-on-focus-loss=false\ngraphics-quality=high\n[other]\ncheck-updates=false\nenable-blueprint-storage-cloud-sync=false\n"
            "[interface]\nshow-tips-and-tricks-notifications=false\n", encoding="ascii")
        (self.home / "player-data.json").write_text(json.dumps({"service-username": "Look"}), encoding="ascii")
        link_mod(self.home / "mods" / server.mod_dir.name, server.mod_dir)
        listed = server.mods_dir / "mod-list.json"
        if listed.exists():
            (self.home / "mods" / "mod-list.json").write_text(listed.read_text(encoding="utf-8"), encoding="utf-8")
        start = subprocess.STARTUPINFO()
        start.dwFlags, start.wShowWindow = subprocess.STARTF_USESHOWWINDOW, 7  # minimised and without the focus
        self.proc = owner_game.open_window(
            [str(server.factorio_bin), "--config", str(self.home / "config.ini"), "--mod-directory", str(self.home / "mods"),
             "--disable-audio", "--window-size", "%dx%d" % SIZE, "--mp-connect", f"127.0.0.1:{server.game_port}"],
            env=dict(os.environ, SteamAppId="427520", SteamGameId="427520"), startupinfo=start,
            stdout=open(self.home / "stdout.log", "wb"), stderr=subprocess.STDOUT)

    def wait(self, server, seconds=180.0):
        limit = time.time() + seconds
        while time.time() < limit and self.proc.poll() is None:
            if server.rcon("/sc local p=game.get_player(1) rcon.print(p and p.connected and p.character and 1 or 0)").strip() == "1":
                off_the_screen(self.proc.pid)
                return True
            time.sleep(1.0)
        print("Factorio's player didn't join (see factorio-player/factorio-current.log)", flush=True)
        return False

    def close(self):
        if self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(20)
            except subprocess.TimeoutExpired:
                self.proc.kill()
        safe_delete.remove_link(self.home / "mods" / "factorio-3d-bridge")


class Used(RuntimeError):
    """Somebody is at the PC: the window closes, the rest waits."""


def turn_wait(minutes, last=22 * 60 + 45):
    """Waits until a window may open: nobody at the PC for two minutes, no game, room in memory. False when the time is over
    or the night belongs to other runs."""
    limit, said = time.time() + minutes * 60, ""
    while True:
        now, m = time.localtime(), Memory(ctypes.sizeof(Memory))
        ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(m))
        why = ("it is night" if not 7 * 60 <= now.tm_hour * 60 + now.tm_min < last else "the PC is in use" if unused_for() < 120.0
               else "a game runs" if owner_game.playing() else "too little memory is free" if m.free / 2**30 < 5.0 else "")
        if not why:
            return True
        if why != said:
            print("waiting:", why, flush=True)
            said = why
        if why == "it is night" or time.time() > limit:
            return False
        time.sleep(5.0)


# --- the look ----------------------------------------------------------------------------------------------------------------

class Look:
    def __init__(self, a, out, server, cap):
        self.a, self.out, self.server, self.cap = a, out, server, cap
        self.zenith = self.player = None
        self.near = 1.0
        self.pairs, self.different, self.fps, self.began, self.day = [], 0, [], time.time(), None
        self.shot_names = set()  # --against: what this run has pictured

    def lua(self, text, timeout=60):
        return self.server.rcon(MOD + one_line(text), timeout=timeout).strip()

    def go(self, x, y):
        self.lua(f"storage.f3d.puppet.destructible=false storage.f3d.puppet.teleport({{{x},{y}}}) rcon.print(1)")

    def daytime(self, d):
        """Sets the time of day and waits until Zenith, told once a second and easing over, shows it."""
        if d == self.day:
            return
        self.day = d
        self.lua(f"local s=game.surfaces.nauvis s.always_day=false s.freeze_daytime=true s.daytime={d} rcon.print(1)")
        time.sleep(4.0)

    def factorio_shot(self, name, x, y, d=None, gui=False):
        if self.player is None:
            return
        where = "" if gui else f"position={{{x},{y}}},surface=game.surfaces.nauvis,zoom={self.near / WIDE:.4f},"
        size = (round(SIZE[0] * ZENITH_X), SIZE[1])
        size = "{game.get_player(1).display_resolution.width,game.get_player(1).display_resolution.height}" if gui else f"{{{size[0]},{size[1]}}}"  # (windows whole, whatever the screen's scaling)
        self.lua(f"game.take_screenshot{{player=1,by_player=1,{where}resolution={size},path='look/{name}.png',show_gui={str(gui).lower()},"
                 f"show_entity_info=false,hide_clouds=true,hide_fog=true,anti_alias=false,force_render=true{'' if d is None else f',daytime={d}'}}} rcon.print(1)")

    def pair(self, name, x, y, d=None, wait=12.0, gui=False):
        """Both games' picture of a place, at the same moment."""
        if self.a.against:
            return self.shot(name, d, wait, gui)
        self.factorio_shot(name, x, y, d, gui)
        if self.a.stop_if_used and used_since(self.began):
            raise Used("somebody is at the PC: stopped")
        got = self.zenith.ask(SHOT, f"{wait},{(self.out / (name + '-zenith.png')).as_posix()}", wait + 30)
        self.fps.append(got["fps"])
        self.pairs.append((name, gui))
        if got["gave_up"] and wait > 5:
            print(f"{name}: Zenith was still building after {wait:.0f} s", flush=True)

    def shot(self, name, d=None, wait=12.0, gui=False):
        """Zenith's picture alone (--against), unless this run has it already."""
        if name in self.shot_names:
            return
        if not self.a.headless and used_since(self.began):
            raise Used("somebody is at the PC: stopped")
        got = self.zenith.ask(SHOT, f"{wait},{(self.out / (name + '-zenith.png')).as_posix()}", wait + 30)
        self.fps.append(got["fps"])
        self.pairs.append((name, gui))
        self.shot_names.add(name)
        if got["gave_up"] and wait > 5:
            print(f"{name}: Zenith was still building after {wait:.0f} s", flush=True)

    def jobs(self, only, wild, happens, windows):
        """[(what, where, its pictures' names, does it)]: pieces short enough for a turn with the window."""
        out = []

        def station(name, x, y, tags, prefix="", refills=None):
            def do():
                self.go(x, y)
                if refills:
                    self.lua(refills)
                time.sleep(1.5 if not prefix else 3.0)
                for tag, d in tags:
                    if f"{prefix}{name}-{tag}" not in self.shot_names:
                        self.daytime(d)
                        self.shot(f"{prefix}{name}-{tag}", d)
            out.append((prefix + name, (x, y), [f"{prefix}{name}-{t}" for t, _ in tags], do))

        for i, (name, _) in enumerate(STATIONS):
            if not only or name in only:
                station(name, *centre(i), TIMES if name in NIGHT else TIMES[:1], "", refill(i) if name in REFILLED else None)
        if wild is not None:
            self.lua(WILD, 120)
            for name, (x, y) in json.loads(self.lua(PLACES, 120)).items():
                if not wild or name in wild:
                    station(name, x, y, TIMES, "wild-")
                    if name == "shore":
                        station(name, x, y, tuple(("%03d" % round(t * 100), t) for t in THROUGH_THE_DAY), "wild-")

        def event(i, name):
            lua, moments = MOVING[name]
            x, y = ORIGIN[0] + (i % 6) * 84, bounds()[3] + 40 + (i // 6) * 84
            if name == "launch":
                x, y = centre([n for n, _ in STATIONS].index("silo"))

            def do():
                self.daytime(0)
                self.go(x, y)
                self.shot_names -= {f"{name}-{n + 1}" for n in range(len(moments))}  # it happens again from the start
                if name != "launch":
                    self.lua(FRESH % (x, y))
                time.sleep(6.0)
                print(f"{name}: {self.lua(PRELUDE % (x, y) + lua + DONE)}", flush=True)
                began = time.time()
                for n, at in enumerate(moments):
                    time.sleep(max(0.0, at - (time.time() - began)))
                    self.shot(f"{name}-{n + 1}", None, 0.0)
            out.append((name, (x, y), [f"{name}-{n + 1}" for n in range(len(moments))], do))

        for i, name in enumerate(MOVING):
            if name in happens:
                event(i, name)
        for name in ("windows", "cards") if windows else ():
            out.append((name, centre(0), [f"{name[:-1]}-{n}" for _, n in (WINDOWS if name == "windows" else CARDS)], getattr(self, name)))
        return out

    def in_turns(self, a, cap, rest, jobs, window):
        """Does the jobs, each turn with a window of its own; what the owner's return or the end of a turn cut off comes again."""
        left, turns, failed = list(jobs), 0, 0
        while left:
            if not a.headless and not turn_wait(a.wait_min):
                break
            window.acquire()
            try:
                if not a.headless and (unused_for() < 120.0 or owner_game.playing()):
                    continue
                turns += 1
                self.day, self.began = None, time.time()
                self.go(*left[0][1])
                self.zenith = Zenith(a, self.out, cap, rest)
                self.zenith.ask(VIEW, "1")
                first = True
                while left and (first or time.time() - self.began < a.turn_s - 25.0):
                    gui, first = left[0][0] in ("windows", "cards"), False
                    if gui:
                        self.zenith.ask(VIEW, "0")
                    left[0][3]()
                    if gui:
                        self.zenith.ask(VIEW, "1")
                    print(f"{left[0][0]}: pictured", flush=True)
                    left.pop(0)
            except Used as why:
                print(f"{left[0][0]}: {why}, again later", flush=True)
            except RuntimeError as why:
                failed += 1
                print(f"{left[0][0]}: {why}", flush=True)
                if failed % 2 == 0:
                    print(f"{left[0][0]}: given up", flush=True)
                    left.pop(0)
            finally:
                if self.zenith is not None:
                    self.zenith.close()
                    self.zenith = None
                print(f"turn {turns}: window open for {time.time() - self.began:.0f} s, {len(left)} to do", flush=True)
                window.release()
        if left:
            print("NOT RUN: " + ", ".join(j[0] for j in left), flush=True)
        return not left

    def sheets(self, old):
        """sheets/<name>.jpg: Factorio, Zenith before (both from the earlier runs' folders) and Zenith now, at the same scale."""
        from PIL import Image
        (self.out / "sheets").mkdir(exist_ok=True)
        made = 0
        for name, gui in self.pairs:
            got = [next((f / f"{name}-{side}.png" for f in old if (f / f"{name}-{side}.png").exists()), None) for side in ("factorio", "zenith")]
            paths = [p for p in (*got, self.out / f"{name}-zenith.png") if p is not None and p.exists()]
            if len(paths) < 2:
                continue
            pictures = []
            for path in paths:
                p = Image.open(path).convert("RGB")
                factorio = path.name.endswith("-factorio.png")
                width = p.width * SIZE[1] / p.height * (1.0 if factorio or gui else ZENITH_X)
                pictures.append(p.resize((round(width), SIZE[1]), Image.LANCZOS))
            sheet = Image.new("RGB", (sum(p.width for p in pictures) + 8 * (len(pictures) - 1), SIZE[1]), (255, 0, 255))
            x = 0
            for p in pictures:
                sheet.paste(p, (x, 0))
                x += p.width + 8
            sheet.save(self.out / "sheets" / f"{name}.jpg", quality=86)
            made += 1
        print(f"{made} sheets (Factorio, before, now) in {self.out / 'sheets'}", flush=True)

    def compare(self, name, x, y):
        """What Factorio has at a station against what Zenith holds."""
        area = (x - 34, y - 20, x + 34, y + 20)
        self.lua(ENTITIES % area)
        text = (self.server.data_dir / "script-output" / "station.txt").read_text(encoding="utf-8")
        game = collections.Counter(tuple(line.split("|")) for line in text.splitlines())
        held = self.zenith.ask(HOLDS, json.dumps([area[0], area[1], 68, 40]))
        mine = collections.Counter((n, "%.1f" % px, "%.1f" % py) for n, px, py in held["ents"])
        lost = collections.Counter(k[0] for k in (game - mine).elements())
        lost -= collections.Counter(held["movers"])
        more = collections.Counter(k[0] for k in (mine - game).elements())
        self.different += bool(lost or more)
        print(f"{name}: {sum(game.values())} in Factorio, {sum(mine.values())} and {len(held['movers'])} moving in Zenith"
              + (f"; not in Zenith: {dict(lost)}" if lost else "") + (f"; only in Zenith: {dict(more)}" if more else ""), flush=True)

    def stations(self, only):
        self.zenith.ask(VIEW, "1,1")
        for i, (name, _) in enumerate(STATIONS):
            if only and name not in only:
                continue
            x, y = centre(i)
            self.go(x, y)
            if name in REFILLED:
                self.lua(refill(i))
            time.sleep(1.5)
            if self.a.headless:
                time.sleep(2.0)
                self.compare(name, x, y)
                continue
            if name in NEAR:
                self.near = NEAR[name]
                self.zenith.ask(VIEW, f"1,{self.near}")
            for tag, d in TIMES if name in NIGHT else TIMES[:1]:
                self.daytime(d)
                self.pair(f"{name}-{tag}", x, y, d)
                if name == "tanks-close":  # Zenith alone, from its angled view
                    self.zenith.ask(VIEW, "2")
                    time.sleep(1.5)
                    self.zenith.ask(SHOT, f"12,{(self.out / f'{name}-{tag}-angled.png').as_posix()}", 42)
                    self.zenith.ask(VIEW, f"1,{self.near}")
                    time.sleep(1.0)
            if name in NEAR:
                self.near = 1.0
                self.zenith.ask(VIEW, "1,1")
        self.daytime(0)

    def places(self, only):
        """Natural ground: every place at noon, dusk and night, the shore through the whole day."""
        self.lua(WILD, 120)
        for name, (x, y) in json.loads(self.lua(PLACES, 120)).items():
            if only and name not in only:
                continue
            self.go(x, y)
            time.sleep(4.0)
            if self.a.headless:
                self.compare(name, x, y)
                continue
            for tag, d in TIMES + (tuple(("%03d" % round(t * 100), t) for t in THROUGH_THE_DAY) if name == "shore" else ()):
                self.daytime(d)
                self.pair(f"wild-{name}-{tag}", x, y, d)
        self.daytime(0)

    def moving(self, only):
        """Things that happen, on ground of their own below the grid."""
        for i, (name, (lua, moments)) in enumerate(MOVING.items()):
            if name not in only:
                continue
            x, y = ORIGIN[0] + (i % 6) * 84, bounds()[3] + 40 + (i // 6) * 84
            if name == "launch":
                x, y = centre([n for n, _ in STATIONS].index("silo"))
            self.go(x, y)
            if name != "launch":
                self.lua(FRESH % (x, y))
            time.sleep(6.0)
            print(f"{name}: {self.lua(PRELUDE % (x, y) + lua + DONE)}", flush=True)
            began = time.time()
            for n, at in enumerate(moments):
                time.sleep(max(0.0, at - (time.time() - began)))
                self.pair(f"{name}-{n + 1}", x, y, None, 0.0)

    def find(self, station, name):
        """Where the station's first `name` stands ("" if none), with both characters beside it."""
        x, y = centre([s for s, _ in STATIONS].index(station))
        return self.lua("local e=game.surfaces.nauvis.find_entities_filtered{name='%s',area={{%d,%d},{%d,%d}}}[1] if not e then rcon.print('') return end "
                        "local p=e.surface.find_non_colliding_position('character',{e.position.x,e.position.y+3},8,0.5) if p then storage.f3d.puppet.teleport(p) end "
                        "local g=game.get_player(1) if g then g.teleport({e.position.x,e.position.y+4},e.surface) end rcon.print(e.position.x..','..e.position.y)"
                        % (name, x - 34, y - 20, x + 34, y + 20))

    def cards(self):
        for station, name in CARDS:
            if f"card-{name}" in self.shot_names:
                continue
            at = self.find(station, name)
            if not at:
                print(f"card {name}: not in the scene", flush=True)
                continue
            time.sleep(0.8)
            self.lua("local g=game.get_player(1) if g then g.update_selected_entity({%s}) end rcon.print(1)" % at)
            said = self.zenith.ask(CARD, json.dumps([name, *map(float, at.split(","))]))
            print(f"card {name}: {said}", flush=True)
            self.pair(f"card-{name}", 0, 0, None, 0.0, gui=True)
        self.zenith.ask(CARD, "[]")

    def windows(self):
        for station, name in WINDOWS:
            if f"window-{name}" in self.shot_names:
                continue
            at = self.find(station, name)
            if not at:
                print(f"window {name}: not in the scene", flush=True)
                continue
            time.sleep(1.2)
            px, py = at.split(",")
            theirs = self.lua("local g=game.get_player(1) if not g then rcon.print('no player') return end pcall(function() g.opened=game.surfaces.nauvis.find_entity('%s',{%s}) end) "
                              "rcon.print(tostring(g.opened and g.opened.object_name=='LuaEntity' and g.opened.name or false))" % (name, at))
            title = self.zenith.ask(OPEN, json.dumps([name, float(px), float(py)]))
            game = "" if theirs == "no player" else f"Factorio opens {'nothing' if theirs == 'false' else theirs}; "
            print(f"window {name}: {game}Zenith opens {title or 'nothing'}", flush=True)
            self.different += (theirs == "false") != (title == "") if theirs != "no player" else title == "not there"
            self.pair(f"window-{name}", 0, 0, None, 0.0, gui=True)
            self.zenith.ask(CLOSE)
            self.lua("local g=game.get_player(1) if g then g.opened=nil end rcon.print(1)")

    def side_by_side(self):
        """pairs/<name>.jpg: Factorio left, Zenith right, at the same scale."""
        from PIL import Image
        (self.out / "pairs").mkdir(exist_ok=True)
        made = 0
        for name, gui in self.pairs:
            theirs, ours = self.player.home / "script-output" / "look" / f"{name}.png", self.out / f"{name}-zenith.png"
            if not (theirs.exists() and ours.exists()):
                continue
            a, b = Image.open(theirs).convert("RGB"), Image.open(ours).convert("RGB")
            if gui:
                a = a.resize((round(a.width * b.height / a.height), b.height), Image.LANCZOS)
            else:
                b = b.resize((round(b.width * ZENITH_X * a.height / b.height), a.height), Image.LANCZOS)
            both = Image.new("RGB", (a.width + b.width + 8, max(a.height, b.height)), (255, 0, 255))
            both.paste(a, (0, 0))
            both.paste(b, (a.width + 8, 0))
            both.save(self.out / "pairs" / f"{name}.jpg", quality=88)
            shutil.copyfile(theirs, self.out / f"{name}-factorio.png")
            made += 1
        print(f"{made} of {len(self.pairs)} pairs in {self.out / 'pairs'}", flush=True)


def against(a, out, cap, only, rest, window):
    """--against: the scene once, then Zenith's pictures in turns. Holds the window lock while it builds and in each turn."""
    wild = {"cliffs", "shore", "forest", "desert", "meadow", "edges"}
    server = ScratchServer(udp_port=a.port, game_port=a.port + 1, rcon_port=a.port + 2, seed=123456)
    look = None
    try:
        server.start(wait_timeout=240)
        look = Look(a, out, server, cap)
        for _ in range(2):
            server.rcon("/sc rcon.print(1)")
        print(server.all_ground(), flush=True)  # the stations stand far from where the character has been
        happens = set() if a.no_moving else set(MOVING) if a.part == 2 or not only else only & set(MOVING)
        for name, said in build(look.lua, only | ({"silo"} if "launch" in only else set())).items():
            if said != "made":
                print(f"{name}: Factorio would not make {said[5:]}", flush=True)
        jobs = look.jobs(only, (only & wild) if not only or "wild" in only or only & wild else None, happens, not a.no_windows and (a.part == 2 or not only))
        window.release()
        whole = look.in_turns(a, cap, rest, jobs, window)
        look.sheets([pathlib.Path(f) for f in a.against.split(",") if f])
        if look.fps:
            print("pictures a second at each picture: %.0f at least, %.0f in the middle" % (min(look.fps), sorted(look.fps)[len(look.fps) // 2]), flush=True)
        return 0 if whole else 75
    finally:
        if look is not None and look.zenith is not None:
            look.zenith.close()
        server.cleanup()


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--out", required=True)
    ap.add_argument("--port", type=int, default=36120, help="the first of five")
    ap.add_argument("--only", default="", help="stations and moving scenes, by name")
    ap.add_argument("--headless", action="store_true", help="no windows and no pictures: what Zenith holds against what Factorio has")
    ap.add_argument("--part", type=int, choices=(1, 2), help="1: the land, by day and night; 2: everything else (default: both)")
    ap.add_argument("--stop-if-used", action="store_true", help="start only after two minutes without keyboard and mouse, and stop as soon as somebody uses them")
    ap.add_argument("--against", default="", help="earlier runs' folders, comma-separated: only Zenith is pictured, in short turns")
    ap.add_argument("--turn-s", type=float, default=110.0, help="--against: the longest a window is open")
    ap.add_argument("--wait-min", type=float, default=240.0, help="--against: how long to wait for a turn")
    ap.add_argument("--no-moving", action="store_true")
    ap.add_argument("--no-windows", action="store_true")
    ap.add_argument("--profile", choices=test_profile.PROFILES, default="bare", help="bare (the default): the Zenith model pack, no add-ons")
    ap.add_argument("--godot", default=str(MAIN / "art-src/godot-build/out/4.8-clang/godot_editor_x86_64.exe"))
    frame_cap.add_argument(ap, "look")
    a, rest = ap.parse_known_args()
    cap = frame_cap.choose("look", a.fps_cap)
    only = {s for s in a.only.split(",") if s}
    if a.part and not only:
        names = {n for n, _ in STATIONS}
        only = set(LAND) | {"wild"} if a.part == 1 else names - set(LAND)
    test_telemetry.refuse_if_locked()
    if not a.headless:
        owner_game.refuse()
    out = pathlib.Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    window = WindowLock(pathlib.Path(os.environ.get("ZENITH_WINDOW_LOCK", MAIN / "art-src/alt/runs/window.lock")), owner="planet-nauvis-look", wait=10800.0)
    window.acquire()
    server = look = None
    try:
        wait_for_memory()
        if a.against:
            return against(a, out, cap, only, [r for r in rest if r != "--"], window)
        if a.stop_if_used and unused_for() < 120.0:
            raise RuntimeError("somebody is at the PC: not started")
        server = ScratchServer(udp_port=a.port, game_port=a.port + 1, rcon_port=a.port + 2, seed=123456)
        server.start(wait_timeout=240)
        look = Look(a, out, server, cap)
        for _ in range(2):
            server.rcon("/sc rcon.print(1)")  # a map's first command only warns
        print(server.all_ground(), flush=True)  # the stations stand far from where the character has been
        for name, said in build(look.lua, only | ({"silo"} if "launch" in only else set())).items():
            if said != "made":
                print(f"{name}: Factorio would not make {said[5:]}", flush=True)
        if not a.headless:
            look.player = Player(server, out)
        look.zenith = Zenith(a, out, cap, [r for r in rest if r != "--"])
        if look.player is not None:
            if not look.player.wait(server):
                raise RuntimeError("no player in Factorio, so nothing to compare with")
            look.lua("local p=game.get_player(1) p.set_controller{type=defines.controllers.god} p.game_view_settings.show_entity_info=false rcon.print(1)")
        began, tick = time.time(), int(look.lua("rcon.print(game.tick)"))
        look.stations(only)
        wild = {"cliffs", "shore", "forest", "desert", "meadow", "edges"}
        if not only or "wild" in only or only & wild:
            look.places(only & wild)
        if not a.no_windows and (a.part == 2 or not only):
            look.zenith.ask(VIEW, "0")
            look.windows()
            look.cards()
            look.zenith.ask(VIEW, "1,1")
        happens = set(MOVING) if a.part == 2 or not only else only & set(MOVING)
        if happens and not a.no_moving:
            look.moving(happens)
        ups = (int(look.lua("rcon.print(game.tick)")) - tick) / (time.time() - began)
        print(f"UPS {ups:.1f} over {time.time() - began:.0f} s", flush=True)
        if look.player is not None:
            time.sleep(2.0)
            look.side_by_side()
            print(cap.result(log=look.zenith.log, ups=ups), flush=True)
        print("nothing missing" if look.different == 0 else f"{look.different} with a difference", flush=True)
        return 0
    finally:
        if look is not None and look.zenith is not None:
            look.zenith.close()
        if look is not None and look.player is not None:
            look.player.close()
        if server is not None:
            server.cleanup()
        window.release()


if __name__ == "__main__":
    sys.exit(main())
