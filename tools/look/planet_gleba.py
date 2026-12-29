#!/usr/bin/env python3
"""Gleba in both games side by side: real Factorio builds one scene, a player in Factorio itself and Zenith picture it.

    python tools/look/planet_gleba.py --out <dir> [--only yumako,nests] [--no-moving] [--no-windows] [-- client arguments]
    python tools/look/planet_gleba.py --out <dir> --headless

    still    every ground, the wetlands and their puddles, a shore, the soils, cliffs, yumako and jellystem at every growth, the
             other plants, the small decoratives, stromatolites, a farm, every machine of the planet at work and in every other
             state, its goods, creatures, nests, remains, and five places of the map as the game made it
    air      three of those places again with the planet's fog, clouds and rain, which the other pictures leave out
    moving   a harvest, attacks by each kind of pentapod, each of them dying, eggs that hatch, a boompuff going up, a nest captured
    windows  the planet's machines, a chest of spoiling goods, Factoriopedia and technology pages; in Zenith alone also the map with spores

Each picture is saved as <name>-factorio.png and <name>-zenith.png, and beside each other as pairs/<name>.jpg. Zenith uses
Factorio's own view (F6) turned out until a whole station fits; its pictures are narrowed to Factorio's scale, so both show the
same tiles. --headless has no windows and no pictures: what Factorio has at each station is compared with what Zenith holds, by
name and place, and everything that moves or opens is gone through all the same.

A new map each time, so no save is touched. Both windows are muted and off the screen, each with folders of its own.
The pictures show Factorio's graphics: keep --out in art-src/. The parts that drive the two games are as in planet_nauvis.py."""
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
GUI = (2880, 1620)  # for Factorio's pictures with its interface, which follows Windows' own magnification: here all of a window is on it
ZENITH_X = 0.7431  # Zenith's Factorio view is 1 / sin(48°) wider a tile than high (tools/look/factorio_reference.py)
WIDE = 1.55  # how much further out than F6: 52 tiles down the picture, 68 across
TIMES = (("noon", 0.0), ("dusk", 0.36), ("night", 0.5))

# --- the scene ---------------------------------------------------------------------------------------------------------------

STEP = (72, 44)     # tiles from one station's middle to the next
COLS = 6
ORIGIN = (1040, 40)  # the first one's middle: far from where the map's own places are looked for
WILD = 10           # chunks round 0,0 in which they are
BASE = "lowland-brown-blubber"

# Every command carries this: a player's own Factorio joins the server, so nothing may be kept in the mod's Lua state.
PRELUDE = """local s=game.surfaces.gleba local D=defines.direction local E,S,W,N=D.east,D.south,D.west,D.north
local X,Y=%d,%d local bad={}
local function mk(n,x,y,o) o=o or {} o.name=n o.position={X+x,Y+y} o.force=o.force or 'player' o.raise_built=true o.create_build_effect_smoke=false
 local ok,e=pcall(s.create_entity,o) if not ok or not e then bad[#bad+1]=n..(ok and '' or ': '..tostring(e):sub(1,80)) return nil end return e end
local function wild(n,x,y,o) o=o or {} o.force='neutral' return mk(n,x,y,o) end
local function foe(n,x,y,o) o=o or {} o.force='enemy' return mk(n,x,y,o) end
local function still(e) if e then e.disabled_by_script=true end return e end
local function tiles(n,x,y,w,h) if not prototypes.tile[n] then bad[#bad+1]=n return end local t={} for i=0,w-1 do for j=0,h-1 do t[#t+1]={name=n,position={X+x+i,Y+y+j}} end end s.set_tiles(t) end
local function round(n,x,y,rx,ry) local t={} for i=-rx,rx do for j=-ry,ry do if (i/rx)^2+(j/ry)^2<=1 then t[#t+1]={name=n,position={X+x+i,Y+y+j}} end end end s.set_tiles(t) end
local function power(x,y) mk('electric-energy-interface',x,y) mk('substation',x+3,y) end
local function grow(e,share) if e then e.tick_grown=game.tick+math.floor(prototypes.entity[e.name].growth_ticks*(1-share)) end end
local function near(o) o.area={{X-34,Y-20},{X+34,Y+20}} return s.find_entities_filtered(o) end
"""
DONE = " rcon.print('made '..table.concat(bad,'; '))"

LOWLAND = ["lowland-olive-blubber", "lowland-olive-blubber-2", "lowland-olive-blubber-3", "lowland-brown-blubber", "lowland-pale-green",
           "lowland-cream-cauliflower", "lowland-cream-cauliflower-2", "lowland-dead-skin", "lowland-dead-skin-2", "lowland-cream-red",
           "lowland-red-vein", "lowland-red-vein-2", "lowland-red-vein-3", "lowland-red-vein-4", "lowland-red-vein-dead", "lowland-red-infection"]
UPLAND = ["midland-turquoise-bark", "midland-turquoise-bark-2", "midland-cracked-lichen", "midland-cracked-lichen-dull", "midland-cracked-lichen-dark",
          "midland-yellow-crust", "midland-yellow-crust-2", "midland-yellow-crust-3", "midland-yellow-crust-4", "highland-dark-rock",
          "highland-dark-rock-2", "highland-yellow-rock", "pit-rock"]
WETLAND = ["wetland-yumako", "wetland-jellynut", "wetland-blue-slime", "wetland-light-green-slime", "wetland-green-slime", "wetland-light-dead-skin",
           "wetland-dead-skin", "wetland-pink-tentacle", "wetland-red-tentacle", "gleba-deep-lake"]
CLIFFS = ["west-to-east", "north-to-south", "east-to-west", "south-to-north", "west-to-north", "north-to-east", "east-to-south", "south-to-west",
          "west-to-south", "north-to-west", "east-to-north", "south-to-east", "west-to-none", "none-to-east", "north-to-none", "none-to-south",
          "east-to-none", "none-to-west", "south-to-none", "none-to-north"]
ON_WATER = ["cuttlepop", "water-cane", "lickmaw", "stingfrond"]
ON_LAND = ["slipstack", "funneltrunk", "hairyclubnub", "teflilly", "boompuff", "sunnycomb"]
DECOR = [["yellow-lettuce-lichen-1x1", "yellow-lettuce-lichen-3x3", "yellow-lettuce-lichen-6x6", "yellow-lettuce-lichen-cups-1x1", "yellow-lettuce-lichen-cups-3x3",
          "yellow-lettuce-lichen-cups-6x6", "green-lettuce-lichen-1x1", "green-lettuce-lichen-3x3", "green-lettuce-lichen-6x6", "pale-lettuce-lichen-1x1",
          "pale-lettuce-lichen-3x3", "pale-lettuce-lichen-6x6", "pale-lettuce-lichen-cups-1x1", "pale-lettuce-lichen-cups-3x3", "pale-lettuce-lichen-cups-6x6",
          "honeycomb-fungus", "honeycomb-fungus-1x1", "honeycomb-fungus-decayed", "split-gill-1x1", "split-gill-2x2", "split-gill-dying-1x1", "split-gill-dying-2x2",
          "split-gill-red-1x1", "split-gill-red-2x2", "veins", "veins-small", "mycelium", "coral-land"],
         ["black-sceptre", "pink-phalanges", "pink-lichen-decal", "red-lichen-decal", "green-cup", "brown-cup", "blood-grape", "blood-grape-vibrant", "brambles",
          "polycephalum-slime", "polycephalum-balloon", "fuchsia-pita", "wispy-lichen", "grey-cracked-mud-decal", "barnacles-decal", "coral-stunted",
          "coral-stunted-grey", "red-nerve-roots-veins-dense", "red-nerve-roots-veins-sparse", "purple-nerve-roots-veins-dense",
          "purple-nerve-roots-veins-sparse", "cream-nerve-roots-veins-dense", "cream-nerve-roots-veins-sparse", "yellow-coral", "solo-barnacle",
          "curly-roots-orange", "knobbly-roots", "knobbly-roots-orange", "matches-small", "white-carpet-grass", "gleba-spawner-slime", "nerve-roots-dense"],
         ["green-lettuce-lichen-water-1x1", "green-lettuce-lichen-water-3x3", "green-lettuce-lichen-water-6x6", "pale-lettuce-lichen-water-1x1",
          "pale-lettuce-lichen-water-3x3", "pale-lettuce-lichen-water-6x6", "coral-water"]]
MACHINES = [("agricultural-tower", 3), ("biochamber", 3), ("heating-tower", 3), ("biolab", 5), ("rocket-turret", 3), ("captive-biter-spawner", 5), ("stack-inserter", 1)]
GOODS = ["yumako", "jellynut", "yumako-seed", "jellynut-seed", "yumako-mash", "jelly", "nutrients", "bioflux", "spoilage", "copper-bacteria", "iron-bacteria",
         "pentapod-egg", "carbon-fiber", "agricultural-science-pack", "biter-egg", "artificial-yumako-soil", "overgrowth-yumako-soil", "artificial-jellynut-soil",
         "overgrowth-jellynut-soil", "capture-robot-rocket", "biochamber", "agricultural-tower", "heating-tower", "stack-inserter", "rocket-turret", "biolab", "tree-seed"]
SPOILS = GOODS[:2] + GOODS[4:8] + GOODS[9:12] + ["agricultural-science-pack"]
WALKERS = ["small-wriggler-pentapod", "medium-wriggler-pentapod", "big-wriggler-pentapod", "small-strafer-pentapod", "medium-strafer-pentapod",
           "big-strafer-pentapod", "small-stomper-pentapod", "medium-stomper-pentapod", "big-stomper-pentapod"]
RECIPES = {  # what a biochamber is given for each
    "yumako-processing": {"yumako": 50}, "jellynut-processing": {"jellynut": 50}, "bioflux": {"yumako-mash": 45, "jelly": 36},
    "nutrients-from-bioflux": {"bioflux": 20}, "iron-bacteria-cultivation": {"iron-bacteria": 10, "bioflux": 10},
    "copper-bacteria-cultivation": {"copper-bacteria": 10, "bioflux": 10}, "agricultural-science-pack": {"bioflux": 10, "pentapod-egg": 10},
    "pentapod-egg": {"pentapod-egg": 5, "nutrients": 90}}


def lua_list(names):
    return "{" + ",".join(f"'{n}'" for n in names) + "}"


def patches(names, w, h, per_row):
    left, top = -per_row * w // 2, -((len(names) + per_row - 1) // per_row) * h // 2
    return "for i,n in ipairs(%s) do tiles(n,%d+((i-1)%%%d)*%d,%d+math.floor((i-1)/%d)*%d,%d,%d) end " % (lua_list(names), left, per_row, w, top, per_row, h, w, h)


def row(machines, top, each="", made="mk(r[1],-24+(i-1)*8,%d+(r[2]%%2)/2)"):
    return "for i,r in ipairs({%s}) do local e=%s %s end " % (",".join("{'%s',%d}" % m for m in machines), made % top, each)


FEED = "".join("if n=='%s' then %s end " % (n, " ".join("e.insert{name='%s',count=%d}" % x for x in given.items())) for n, given in RECIPES.items())
WORK = ("local n=e and e.name or '' if n=='agricultural-tower' then e.insert{name='yumako-seed',count=20} "
        "elseif n=='biochamber' then e.set_recipe('yumako-processing') e.insert{name='yumako',count=50} e.get_fuel_inventory().insert{name='nutrients',count=50} "
        "elseif n=='heating-tower' then e.insert{name='spoilage',count=50} e.temperature=700 "
        "elseif n=='biolab' then e.insert{name='agricultural-science-pack',count=50} e.insert{name='automation-science-pack',count=50} "
        "elseif n=='rocket-turret' then still(e).insert{name='rocket',count=10} elseif n=='captive-biter-spawner' then e.insert{name='bioflux',count=20} end")
PLANTS = ("for v=0,%d do for g=0,4 do local e=wild('%s',-24+v*7,-14+g*7) if e then pcall(function() e.graphics_variation=v+1 end) end end end ")
STAGES = "for _,e in pairs(near{type='plant'}) do grow(e,math.floor((e.position.y-Y+14)/7+0.5)/4) end"
CLEAR = "for _,e in pairs(near{type='unit'}) do e.destroy() end"  # the young ones that nests and dying pentapods let out
CREATURES = "for i,n in ipairs(%s) do for d=0,2 do %s end end "

# Each station: its name, the hours it is pictured at, the Lua that builds it round its middle (X, Y), and Lua run just before the picture.
STATIONS = [
    ("lowland", 1, patches(LOWLAND, 15, 9, 4), ""),
    ("upland", 1, patches(UPLAND, 15, 9, 4), ""),
    ("wetland", 3, patches(WETLAND, 15, 11, 4), ""),
    ("shore", 3, "tiles('wetland-blue-slime',-34,-20,68,40) tiles('lowland-olive-blubber',-34,-20,68,8) tiles('midland-turquoise-bark',-34,12,68,8) round('wetland-yumako',-14,0,16,12) "
              "round('wetland-jellynut',14,0,16,12) round('gleba-deep-lake',0,0,18,9) round('natural-yumako-soil',-26,-9,6,5) round('natural-jellynut-soil',26,-9,6,5) "
              "mk('offshore-pump',-18.5,-0.5,{direction=W}) for i=0,3 do wild('fish',-9+i*6,1) end", ""),
    ("soils", 1, "tiles('wetland-yumako',-34,-18,34,36) tiles('wetland-jellynut',0,-18,34,36) for i,k in ipairs({'natural','artificial','overgrowth'}) do tiles(k..'-yumako-soil',-31+(i-1)*10,-14,8,8) "
              "tiles(k..'-jellynut-soil',3+(i-1)*10,-14,8,8) end tiles('landfill',-31,0,8,8) for i,n in ipairs({'stone-path','concrete','refined-concrete','foundation'}) do tiles('landfill',-21+(i-1)*12,-1,10,10) tiles(n,-20+(i-1)*12,0,8,8) end", ""),
    ("cliffs", 1, "tiles('highland-dark-rock',-34,-20,68,40) for i,o in ipairs(%s) do wild('cliff-gleba',-26+((i-1)%%7)*8.5,-13+math.floor((i-1)/7)*12,{cliff_orientation=o}) end" % lua_list(CLIFFS), ""),
    ("yumako", 1, "tiles('natural-yumako-soil',-30,-18,60,36) " + PLANTS % (7, "yumako-tree"), STAGES),
    ("jellystem", 1, "tiles('natural-jellynut-soil',-30,-18,60,36) " + PLANTS % (7, "jellystem"), STAGES),
    ("plants-wet", 3, "tiles('wetland-light-green-slime',-34,-20,68,40) for i,n in ipairs(%s) do for v=0,8 do wild(n,-28+v*7,-14+(i-1)*9) end end" % lua_list(ON_WATER), ""),
    ("plants-dry", 3, "tiles('midland-yellow-crust',-34,-20,68,40) for i,n in ipairs(%s) do for v=0,7 do wild(n,-27+v*7.5,-15+(i-1)*6.5) end end" % lua_list(ON_LAND), ""),
    *[(f"small-{k + 1}", 1, ("tiles('wetland-light-green-slime',-34,-20,68,40) " if k == 2 else "") +
       "for i,n in ipairs(%s) do if prototypes.decorative[n] then for d=0,2 do s.create_decoratives{decoratives={{name=n,position={X-29+((i-1)%%8)*8+(d%%2)*3,Y-15+math.floor((i-1)/8)*9+d*2},amount=2}}} end else bad[#bad+1]=n end end"
       % lua_list(names), "") for k, names in enumerate(DECOR)],
    ("stromatolites", 1, "tiles('midland-cracked-lichen',-34,-20,68,20) tiles('highland-yellow-rock',-34,0,68,20) for i,n in ipairs({'iron-stromatolite','copper-stromatolite'}) do for v=0,12 do "
                      "local e=wild(n,-30+v*5,-12+(i-1)*8) if e then pcall(function() e.graphics_variation=v+1 end) end local f=wild(n,-30+v*5,4+(i-1)*8) end end", ""),
    ("farm", 3, "tiles('natural-yumako-soil',-24,-11,21,21) tiles('natural-jellynut-soil',2,-11,21,21) power(-30,-2) mk('substation',-11,-2) mk('substation',0,-2) mk('substation',15,-2) for i,p in ipairs({{'yumako',-13.5,'yumako-tree'},{'jellynut',12.5,'jellystem'}}) do "
             "local t=mk('agricultural-tower',p[2],-0.5) t.insert{name=p[1]..'-seed',count=20} for a=-3,3 do for b=-3,3 do if a~=0 or b~=0 then wild(p[3],p[2]+a*3,-0.5+b*3,{register_plant=true}) end end end end "
             "mk('agricultural-tower',28.5,12.5)", "for i,e in ipairs(near{type='plant'}) do grow(e,(i%5)/4.2) end"),
    ("biochambers", 3, "power(-30,-15) mk('substation',-14,0) mk('substation',2,0) mk('substation',18,0) for i,n in ipairs(%s) do local e=mk('biochamber',-21.5+((i-1)%%4)*13,-8.5+math.floor((i-1)/4)*15) if e then e.set_recipe(n) %s "
                    "e.get_fuel_inventory().insert{name='nutrients',count=50} mk('small-lamp',e.position.x-X+3,e.position.y-Y+3) end end" % (lua_list(RECIPES), FEED),
     "for _,e in pairs(near{name='biochamber'}) do local r=e.get_recipe() local n=r and r.name " + FEED + "end"),
    ("machines", 3, "power(-31,-17) for x=-20,20,10 do mk('substation',x,-7) end " + row(MACHINES, -13, WORK) + row(MACHINES, -1) + row(MACHINES, 11, "if e then e.health=e.max_health*0.2 end"), ""),
    ("ghosts", 1, row(MACHINES, -10, "", "mk('entity-ghost',-24+(i-1)*8,%d+(r[2]%%2)/2,{inner_name=r[1]})") + row(MACHINES, 3, "if e then e.die() end")
     + "for i,k in ipairs({'artificial-yumako-soil','overgrowth-yumako-soil','artificial-jellynut-soil'}) do tiles('wetland-yumako',-24+i*8,10,6,6) for a=0,3 do for b=0,3 do mk('tile-ghost',-23+i*8+a,11+b,{inner_name=k}) end end end", ""),
    ("heat", 3, "for i,t in ipairs({15,300,500,700,1000}) do local e=mk('heating-tower',-26.5+(i-1)*12,-5.5) if e then e.temperature=t if i>1 then e.insert{name=i%2==0 and 'spoilage' or 'coal',count=50} end end "
             "for k=0,3 do local p=mk('heat-pipe',-24.5+(i-1)*12+k,-5.5) if p then p.temperature=t end end local h=mk('heat-exchanger',-22.5+(i-1)*12,-2.5,{direction=S}) if h then h.temperature=t h.insert_fluid{name='water',amount=200} end end", ""),
    ("goods", 1, "for i,n in ipairs(%s) do local x,y=-28+((i-1)%%9)*7,-15+math.floor((i-1)/9)*12 for k=0,2 do wild('item-on-ground',x+k*0.8,y,{stack={name=n,count=1}}) end "
              "for k=0,4 do local b=mk('transport-belt',x+k,y+2.5,{direction=E}) if b then for l=1,2 do local t=b.get_transport_line(l) t.insert_at(0.2,{name=n}) t.insert_at(0.6,{name=n}) end end end "
              "local c=mk('steel-chest',x+1.5,y+5) if c then c.insert{name=n,count=20} end end" % lua_list(GOODS), ""),
    ("creatures", 3, CREATURES % (lua_list(WALKERS), "still(foe(n,-29+(i-1)*7,-12+d*11,{direction=d*5}))"), ""),
    ("nests", 3, "tiles('wetland-blue-slime',-34,-20,34,40) for i=0,2 do still(foe('gleba-spawner',-26+i*11,-9)) still(foe('gleba-spawner-small',-26+i*11,8)) end still(foe('gleba-spawner',10,-9)) still(foe('gleba-spawner-small',22,-9)) "
              "mk('captive-biter-spawner',10.5,8.5).insert{name='bioflux',count=20} mk('captive-biter-spawner',22.5,8.5)", CLEAR),
    ("corpses", 3, CREATURES % (lua_list(WALKERS), "local e=foe(n,-29+(i-1)*7,-12+d*9,{direction=d*5}) if e then e.die() end") + "for i,n in ipairs({'gleba-spawner','gleba-spawner-small'}) do local e=foe(n,-12+(i-1)*20,16) if e then e.die() end end", CLEAR),
    ("defence", 1, "power(-30,-15) for i=0,7 do local t=mk('rocket-turret',-24.5+i*7,-4.5,{direction=i*2}) if t then still(t).insert{name=i%2==0 and 'rocket' or 'explosive-rocket',count=10} end end for i=0,7 do mk('rocket-turret',-24.5+i*7,6.5,{direction=i*2}) end "
                "for x=-28,28 do mk('stone-wall',x+0.5,14.5) end", ""),
]
# Looked at first, in case the time runs out.
FIRST = ("wetland", "shore", "lowland", "yumako", "jellystem", "farm", "corpses", "creatures", "nests", "biochambers", "machines", "heat", "goods")
# Places of the map as the game made it: the tiles or things nearest to the start that show them.
PLACES = (("wild-lake", "tile", ["gleba-deep-lake"]), ("wild-yumako", "entity", ["yumako-tree"]), ("wild-jellystem", "entity", ["jellystem"]),
          ("wild-cliffs", "entity", ["cliff-gleba"]), ("wild-upland", "tile", ["midland-turquoise-bark", "midland-cracked-lichen", "midland-yellow-crust"]))
AIR = ("wild-lake", "wild-yumako", "wild-upland")


def stage(i):
    """The middle of a moving scene's own ground, below the grid."""
    return ORIGIN[0] + (i % 5) * 84, bounds()[3] + 60 + (i // 5) * 84


def centre(i):
    return ORIGIN[0] + (i % COLS) * STEP[0], ORIGIN[1] + (i // COLS) * STEP[1]


def bounds():
    rows = (len(STATIONS) + COLS - 1) // COLS
    return ORIGIN[0] - 40, ORIGIN[1] - 26, ORIGIN[0] + (COLS - 1) * STEP[0] + 40, ORIGIN[1] + (rows - 1) * STEP[1] + 26


SETUP = """
if remote.interfaces.freeplay then remote.call('freeplay','set_skip_intro',true) remote.call('freeplay','set_disable_crashsite',true) end
local s=game.planets.gleba.create_surface() storage.f3d.owner_pick=0 s.always_day=true s.peaceful_mode=true game.map_settings.enemy_expansion.enabled=false
game.forces.player.research_all_technologies() s.request_to_generate_chunks({0,0},%d) s.force_generate_chunk_requests() rcon.print('ground')
"""
FLAT = """local s=game.surfaces.gleba local a={{%d,%d},{%d,%d}} s.request_to_generate_chunks({(a[1][1]+a[2][1])/2,(a[1][2]+a[2][2])/2},math.ceil((a[2][1]-a[1][1])/64)+1) s.force_generate_chunk_requests()
for _,e in pairs(s.find_entities_filtered{area=a}) do if e.valid and e.type~='character' then e.destroy() end end
local t={} for x=a[1][1],a[2][1]-1 do for y=a[1][2],a[2][2]-1 do t[#t+1]={name='""" + BASE + """',position={x,y}} end end s.set_tiles(t) s.destroy_decoratives{area=a} rcon.print(1)"""
FIND = """local s=game.surfaces.gleba local p for r=32,%d,32 do for _,e in pairs(s.find_%s_filtered{position={0,0},radius=r,name=%s,limit=1}) do p=e.position end if p then break end end
rcon.print(p and math.floor(p.x)..','..math.floor(p.y) or '')"""


def build(lua, only=(), moving=True):
    """`lua(text)` runs text in the bridge's state. Returns {station: what could not be made}, {wild place: where}."""
    lua(SETUP % WILD)
    x0, y0, x1, y1 = bounds()
    for y in range(y0, y1, 64):  # a strip at a time: the game stands still for each command
        lua(FLAT % (x0, y, x1, min(y + 64, y1)))
    for i, name in enumerate(MOVING):
        if moving and (not only or name in only):
            x, y = stage(i)
            lua(FLAT % (x - 42, y - 42, x + 42, y + 42))
    said = {}
    for i, (name, _, code, _) in enumerate(STATIONS):
        if not only or name in only:
            said[name] = lua(PRELUDE % centre(i) + code + DONE)
    places = {}
    for name, kind, what in PLACES:
        at = lua(FIND % (WILD * 32, {"tile": "tiles", "entity": "entities"}[kind], lua_list(what)))
        if at and (not only or name in only):
            places[name] = tuple(map(int, at.split(",")))
    return said, places


# What happens on ground of its own: the Lua that starts it, and the seconds after it at which both games are pictured.
WALL = "for i=-12,12 do mk('stone-wall',i+0.5,3.5) end for i=-2,2 do mk('gun-turret',i*5,7).insert{name='firearm-magazine',count=20} end mk('rocket-turret',-14.5,7.5).insert{name='rocket',count=20} mk('rocket-turret',14.5,7.5).insert{name='rocket',count=20} "
RAID = WALL + "s.peaceful_mode=false for i,n in ipairs(%s) do local u=foe(n,%s) if u then u.commandable.set_command{type=defines.command.attack_area,destination={X,Y+6},radius=14} end end"
DYING = "for i,n in ipairs(%s) do local u=still(foe(n,-14+(i-1)*14,0)) if u then u.die('player') end end"
MOVING = {
    "harvest": ("tiles('natural-yumako-soil',-10,-11,21,21) power(-16,-6) mk('substation',3,-2) local t=mk('agricultural-tower',0.5,-0.5) t.insert{name='yumako-seed',count=20} "
                "for a=-3,3 do for b=-3,3 do if a~=0 or b~=0 then grow(wild('yumako-tree',0.5+a*3,-0.5+b*3,{register_plant=true}),1) end end end", (1.0, 3.0, 5.0, 8.0, 12.0)),
    "wrigglers": (RAID % (lua_list(WALKERS[:3] * 4), "-14+(i-1)*2.5,-16"), (1.5, 4.0, 7.0)),
    "strafers": (RAID % (lua_list(WALKERS[3:6]), "-14+(i-1)*14,-19"), (1.5, 4.0, 8.0)),
    "stompers": (RAID % (lua_list(WALKERS[6:9]), "-14+(i-1)*14,-19"), (1.5, 4.0, 7.0, 11.0)),
    "wrigglers-die": (DYING % lua_list(WALKERS[:3]), (0.2, 1.0, 5.0)),
    "strafers-die": (DYING % lua_list(WALKERS[3:6]), (0.2, 1.0, 5.0)),
    "stompers-die": (DYING % lua_list(WALKERS[6:9]), (0.2, 1.0, 5.0)),
    "eggs": ("local c=mk('steel-chest',-6.5,0.5) c.insert{name='pentapod-egg',count=5} c.get_inventory(defines.inventory.chest)[1].spoil_tick=game.tick+90 for i=0,3 do local e=wild('item-on-ground',2+i*3,0,{stack={name='pentapod-egg',count=1}}) "
             "if e then e.stack.spoil_tick=game.tick+90 end end", (1.0, 2.0, 4.0)),
    "boompuff": ("for i=0,3 do wild('boompuff',-9+i*6,0) end for _,e in pairs(near{name='boompuff'}) do e.die() end", (0.2, 0.8, 3.0)),
    "capture": ("still(foe('biter-spawner',0,0)) s.create_entity{name='capture-robot-rocket',position={X-14,Y+10},target={X,Y},force='player',speed=0.4}", (1.0, 6.0, 15.0, 26.0)),
    "hunger": ("power(-14,-8) local e=mk('biochamber',0.5,0.5) e.set_recipe('yumako-processing') e.insert{name='yumako',count=50} e.get_fuel_inventory().insert{name='nutrients',count=1} e.get_fuel_inventory()[1].spoil_tick=game.tick+60", (0.7, 5.0, 14.0)),
}
STALE = "for k,n in ipairs(%s) do e.insert{name=n,count=20} end local v=e.get_inventory(defines.inventory.chest) for k=1,#v do if v[k].valid_for_read then v[k].spoil_percent=(k*0.13)%%1 end end " % lua_list(SPOILS)
# Station, the thing in it, the picture's name, and Lua for the thing `e` first.
WINDOWS = (("biochambers", "biochamber", "biochamber", ""),
           ("biochambers", "biochamber", "biochamber-hungry", "e.get_fuel_inventory().clear() "),
           ("biochambers", "biochamber", "biochamber-spoiled", "e.get_fuel_inventory().insert{name='nutrients',count=10} local v=e.get_inventory(defines.inventory.crafter_input) if v[1].valid_for_read then v[1].spoil_tick=game.tick+2 end "),
           ("farm", "agricultural-tower", "agricultural-tower", ""), ("heat", "heating-tower", "heating-tower", ""), ("machines", "captive-biter-spawner", "captive-biter-spawner", ""),
           ("machines", "biolab", "biolab", ""), ("defence", "rocket-turret", "rocket-turret", ""), ("goods", "steel-chest", "chest-spoiling", STALE))
PAGES = (("item", "yumako"), ("item", "pentapod-egg"), ("item", "artificial-yumako-soil"), ("entity", "yumako-tree"), ("entity", "agricultural-tower"), ("entity", "biochamber"),
         ("entity", "big-stomper-pentapod"), ("tile", "wetland-yumako"))
TECHS = ("yumako", "agriculture", "biochamber")
# What the pointer shows at a station: the picture's name, the item in the hand, where it points from the station's middle, and what is there.
POINTS = (("plant", "farm", "", -19.5, -3.5, "yumako-tree"), ("tower", "farm", "", -13.5, -0.5, "agricultural-tower"), ("hold-tower", "farm", "agricultural-tower", -13.5, 13.5, ""),
          ("hold-seed-wrong", "farm", "yumako-seed", -0.5, 14.5, ""), ("hold-seed-right", "soils", "yumako-seed", -16.5, -9.5, ""),
          ("nest", "nests", "", -4.5, -9.5, "gleba-spawner"), ("biochamber", "biochambers", "", -21.5, -8.5, "biochamber"))
ENTITIES = """local s=game.surfaces.gleba local o={} for _,e in pairs(s.find_entities_filtered{area={{%d,%d},{%d,%d}}}) do
local k=e.valid and e.type if k and k~='character' and k~='corpse' and k~='spider-leg' and k~='item-entity' then o[#o+1]=e.name..'|'..string.format('%%.3f|%%.3f',e.position.x,e.position.y) end end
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
			print("planet_gleba: no world")
			quit(1)
			return
	print("planet_gleba: here")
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
		var out: Variant = null
		if s.reload() == OK:
			out = await (s.new() as Object).call("run", self, main, line.get_slice("|", 1))
		var f := FileAccess.open(_dir.path_join("out-%d.json" % done), FileAccess.WRITE)
		f.store_string(JSON.stringify(out))
		f.close()
		print("planet_gleba: done %d" % done)
	quit()
'''

# Factorio's view (F6): "far" as wide as a station and nothing else on the picture, "near" as in play, with the interface.
VIEW = """
var far: bool = arg == "far"
if main.rig.in_factorio_view():
	main.rig.toggle_factorio_view()
main.rig.toggle_factorio_view()
if far:
	main.rig.distance *= WIDE
	main.rig._distance_goal = main.rig.distance
load("res://scripts/ui/interface_state.gd").set_hidden(&"clean_shot", far, tree)
main.hud.visible = not far
main.avatar.visible = not far
return main.rig.distance
"""

# Waits until everything in view is drawn (at most the seconds given), then the picture.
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
		if not p.name.ends_with("-remnants"):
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
return "not there"
"""
CLOSE = "main.hud.ui.close_all()\nreturn true"
PEDIA = "main.hud.ui.open_pedia(arg.get_slice(\",\", 0), arg.get_slice(\",\", 1))\nawait tree.create_timer(1.5).timeout\nreturn true"
RESEARCH = "main.hud.ui.open_research(true)\nmain.hud.ui.research.select(arg)\nawait tree.create_timer(1.5).timeout\nreturn true"
# The client's own pointer for pictures (factorio_ui.gd, --ui-hover): it stays at a place of the world.
POINT = """
var a: Array = JSON.parse_string(arg)
var ui: Node = main.hud.ui
ui._drop_hand()
if a[0] != "":
	ui._debug_hold(a[0])
ui._hover_unit = 0
ui._hover_at = tree.root.get_camera_3d().unproject_position(Vector3(a[1], 0.3, a[2]))
ui._hover()
await tree.create_timer(2.0).timeout
var on = main.input.hovered
return {"hand": ui.held_item(), "on": main.world.protos.entity(int(on.proto_id)).name if on != null else ""}
"""
UNPOINT = "main.hud.ui._drop_hand()\nmain.hud.ui._hovering = false\nreturn true"
MAP = """
var ui: Node = main.hud.ui
load("res://scripts/ui/ui_settings.gd").shared().set_value("map/show_pollution", true, false)
ui.open_map(true)
await tree.create_timer(3.0).timeout
return {"open": ui.map_view.is_open(), "spores": ui.model.map_pollution.size()}
"""


def one_line(lua):
    return " ".join(line.strip() for line in lua.strip().splitlines())


class Zenith:
    """One Zenith client, told what to do through a file."""

    def __init__(self, a, out, cap, rest):
        self.out, self.asked, self.done, self.here = out, 0, 0, threading.Event()
        for old in [*out.glob("out-*.json"), *out.glob("ask-*.gd")]:
            old.unlink()
        (out / "todo.txt").write_text("", encoding="utf-8")
        (out / "driver.gd").write_text(DRIVER, encoding="utf-8", newline="\n")
        (out / "appdata").mkdir(exist_ok=True)
        profile = test_profile.for_tool(a.profile, REPO)
        print(profile["line"], flush=True)
        cfg = test_profile.fresh_settings(out / "settings.cfg")
        cfg.write_text('[graphics]\n\nwindow_mode="windowed"\nresolution="1920x1080"\n', encoding="utf-8", newline="\n")
        view = ["--headless"] if a.headless else ["--position", "20000,20000", "--resolution", "1920x1080"]
        self.log = out / "godot.log"
        cmd = cap.apply([a.godot, "--path", str(REPO / "client"), "--audio-driver", "Dummy", "--log-file", str(self.log), *view,
                         "-s", (out / "driver.gd").as_posix(), "--", f"--factorio-port={a.port}", f"--port={a.port + 3}", "--no-menu",
                         "--factorio-player=", f"--settings-file={cfg}", f"--live-to={out.as_posix()}", *profile["args"], *rest])
        self.proc = owner_game.open_window(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8",
                                           errors="replace", creationflags=HIDDEN, env=dict(os.environ, APPDATA=str(out / "appdata")))
        threading.Thread(target=self._listen, daemon=True).start()
        if not self.here.wait(200):
            raise RuntimeError("Zenith got no world (see client.log)")

    def _listen(self):
        with open(self.out / "client.log", "w", encoding="utf-8") as log:
            for line in self.proc.stdout:
                log.write(line)
                log.flush()
                if "SCRIPT ERROR" in line or "Parse Error" in line:
                    print("Zenith:", line.strip()[:260], flush=True)
                if "planet_gleba: here" in line:
                    self.here.set()
                if "planet_gleba: done " in line:
                    self.done = int(line.split("planet_gleba: done ")[1])

    def ask(self, code, arg="", seconds=60.0):
        self.asked += 1
        body = "\n".join("\t" + line for line in code.strip("\n").splitlines())
        script = self.out / f"ask-{self.asked}.gd"
        script.write_text(f"extends RefCounted\nconst WIDE := {WIDE}\n\n\nfunc run(tree, main, arg):\n{body}\n", encoding="utf-8", newline="\n")
        with open(self.out / "todo.txt", "a", encoding="utf-8", newline="\n") as todo:
            todo.write(f"{script.as_posix()}|{arg}\n")
        limit = time.time() + seconds
        while self.done < self.asked:
            if self.proc.poll() is not None or time.time() > limit:
                raise RuntimeError(f"Zenith did not answer (see client.log and ask-{self.asked}.gd)")
            time.sleep(0.03)
        return json.loads((self.out / f"out-{self.asked}.json").read_text(encoding="utf-8"))

    def close(self):
        if self.proc.poll() is None:
            with open(self.out / "todo.txt", "a", encoding="utf-8", newline="\n") as todo:
                todo.write("quit\n")
            try:
                self.proc.wait(25)
            except subprocess.TimeoutExpired:
                self.proc.kill()


class WindowPlacement(ctypes.Structure):
    _fields_ = [("length", ctypes.c_uint), ("flags", ctypes.c_uint), ("show", ctypes.c_uint), ("min_x", ctypes.c_long), ("min_y", ctypes.c_long),
                ("max_x", ctypes.c_long), ("max_y", ctypes.c_long), ("left", ctypes.c_long), ("top", ctypes.c_long), ("right", ctypes.c_long),
                ("bottom", ctypes.c_long)]


def off_the_screen(pid):
    """That process's window past the screens' edge and shown, without the focus: a minimised Factorio may draw no pictures."""
    user = ctypes.WinDLL("user32")
    kind = ctypes.WINFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)

    def each(window, _):
        owner = ctypes.c_ulong()
        user.GetWindowThreadProcessId(ctypes.c_void_p(window), ctypes.byref(owner))
        if owner.value == pid and user.IsWindowVisible(ctypes.c_void_p(window)):
            place = WindowPlacement(ctypes.sizeof(WindowPlacement), 0, 4, -1, -1, -1, -1, 20000, 20000, 20000 + SIZE[0], 20000 + SIZE[1])  # 4: SW_SHOWNOACTIVATE
            user.SetWindowPlacement(ctypes.c_void_p(window), ctypes.byref(place))
        return True

    user.EnumWindows(kind(each), None)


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
            "minimize-on-focus-loss=false\ngraphics-quality=high\n[other]\ncheck-updates=false\n"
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


# --- the look ----------------------------------------------------------------------------------------------------------------

class Look:
    def __init__(self, a, out, server):
        self.a, self.out, self.server = a, out, server
        self.zenith = self.player = None
        self.pairs, self.different, self.fps = [], 0, []
        self.until = time.time() + a.minutes * 60

    def lua(self, text, timeout=90):
        return self.server.rcon(MOD + one_line(text), timeout=timeout).strip()

    def go(self, x, y):
        """The bridge's character there, safe from what goes on, and Factorio's own player too: rain and fog are round a player."""
        self.lua(f"local p={{{x},{y}}} local c=storage.f3d.puppet c.destructible=false c.teleport(p,game.surfaces.gleba) local g=game.get_player(1) if g and not g.character then g.teleport(p,game.surfaces.gleba) end rcon.print(1)")

    def daytime(self, d):
        self.lua(f"local s=game.surfaces.gleba s.always_day=false s.freeze_daytime=true s.daytime={d} rcon.print(1)")

    def factorio_shot(self, name, x, y, d=None, gui=False, air=False):
        if self.player is None:
            return
        where = "" if gui else f"position={{{x},{y}}},surface=game.surfaces.gleba,zoom={1 / WIDE:.4f},"
        size = GUI if gui else (round(SIZE[0] * ZENITH_X), SIZE[1])
        clear = str(not air).lower()
        self.lua(f"game.take_screenshot{{player=1,by_player=1,{where}resolution={{{size[0]},{size[1]}}},path='look/{name}.png',show_gui={str(gui).lower()},"
                 f"show_entity_info=false,hide_clouds={clear},hide_fog={clear},anti_alias=false,force_render=true{'' if d is None else f',daytime={d}'}}} rcon.print(1)")

    def pair(self, name, x, y, d=None, wait=12.0, gui=False, air=False):
        """Both games' picture of a place, at the same moment."""
        self.factorio_shot(name, x, y, d, gui, air)
        got = self.zenith.ask(SHOT, f"{wait},{(self.out / (name + '-zenith.png')).as_posix()}", wait + 30)
        self.fps.append(got["fps"])
        self.pairs.append((name, gui))
        if got["gave_up"] and wait > 5:
            print(f"{name}: Zenith was still building after {wait:.0f} s", flush=True)

    def compare(self, name, x, y):
        """What Factorio has at a station against what Zenith holds."""
        area = (x - 34, y - 20, x + 34, y + 20)
        self.lua(ENTITIES % area)
        text = (self.server.data_dir / "script-output" / "station.txt").read_text(encoding="utf-8")
        # to the nearest half tile: a plant's place may be rounded otherwise in the two
        near = lambda n, px, py: (n, round(float(px) * 2), round(float(py) * 2))  # noqa: E731
        game = collections.Counter(near(*line.split("|")) for line in text.splitlines())
        held = self.zenith.ask(HOLDS, json.dumps([area[0], area[1], 68, 40]))
        mine = collections.Counter(near(*e) for e in held["ents"])
        lost = collections.Counter(k[0] for k in (game - mine).elements())
        lost -= collections.Counter(held["movers"])
        more = collections.Counter(k[0] for k in (mine - game).elements())
        self.different += bool(lost or more)
        print(f"{name}: {sum(game.values())} in Factorio, {sum(mine.values())} and {len(held['movers'])} moving in Zenith"
              + (f"; not in Zenith: {dict(lost)}" if lost else "") + (f"; only in Zenith: {dict(more)}" if more else ""), flush=True)

    def late(self, name):
        """The PC is lent for a while only: past --minutes the rest is left out."""
        if time.time() < self.until:
            return False
        print(f"out of time before {name}", flush=True)
        return True

    def stations(self, only, places):
        self.zenith.ask(VIEW, "far")
        stops = [(name, hours, before, *centre(i)) for i, (name, hours, _, before) in enumerate(STATIONS)]
        stops += [(name, 3, "", *at) for name, at in places.items()]
        stops.sort(key=lambda s: FIRST.index(s[0]) if s[0] in FIRST else len(FIRST))
        # One hour of the day after the other: Zenith's light takes some seconds to follow a jump.
        for hour, (tag, d) in enumerate(TIMES[:1] if self.a.headless else TIMES):
            self.daytime(d)
            time.sleep(0.0 if hour == 0 else 8.0)
            for name, hours, before, x, y in stops:
                if hours <= hour or (only and name not in only):
                    continue
                if self.late(f"{name}-{tag}"):
                    break
                if before:
                    said = self.lua(PRELUDE % (x, y) + before + DONE)
                    if said != "made":
                        print(f"{name}: {said}", flush=True)
                self.go(x, y)
                time.sleep(1.5)
                if self.a.headless:
                    self.compare(name, x, y)
                    continue
                self.pair(f"{name}-{tag}", x, y, d)
                if name in AIR and hour == 0:
                    self.pair(f"{name}-air", x, y, d, air=True)
        self.daytime(0)
        time.sleep(0.0 if self.a.headless else 8.0)

    def moving(self, only):
        """Things that happen, on ground of their own below the grid."""
        for i, (name, (lua, moments)) in enumerate(MOVING.items()):
            if only and name not in only:
                continue
            if self.late(name):
                break
            x, y = stage(i)
            self.go(x, y)
            self.lua("for _,e in pairs(game.surfaces.gleba.find_entities_filtered{force='enemy',type={'unit','spider-unit'}}) do e.destroy() end rcon.print(1)")
            time.sleep(3.0)
            print(f"{name}: {self.lua(PRELUDE % (x, y) + lua + DONE)}", flush=True)
            began = time.time()
            for n, at in enumerate(moments[:1] if self.a.headless else moments):
                time.sleep(max(0.0, at - (time.time() - began)))
                self.pair(f"{name}-{n + 1}", x, y, None, 0.0)
            self.lua("game.surfaces.gleba.peaceful_mode=true rcon.print(1)")

    def windows(self):
        self.zenith.ask(VIEW, "near")
        names = [s[0] for s in STATIONS]
        for station, thing, name, first in WINDOWS:
            x, y = centre(names.index(station))
            at = self.lua("local e=game.surfaces.gleba.find_entities_filtered{name='%s',area={{%d,%d},{%d,%d}}}[1] if not e then rcon.print('') return end %s"
                          "local p=e.surface.find_non_colliding_position('character',{e.position.x,e.position.y+3},8,0.5) if p then storage.f3d.puppet.teleport(p,e.surface) end "
                          "local g=game.get_player(1) if g then g.teleport({e.position.x,e.position.y+4},e.surface) g.opened=e end rcon.print(e.position.x..','..e.position.y)"
                          % (thing, x - 34, y - 20, x + 34, y + 20, first))
            if "," not in at:
                print(f"window {name}: not in the scene {at}", flush=True)
                self.different += 1
                continue
            time.sleep(1.2)
            title = self.zenith.ask(OPEN, json.dumps([thing, *map(float, at.split(","))]))
            print(f"window {name}: {title or 'did not open'}", flush=True)
            self.different += title in ("", "not there")
            self.pair(f"window-{name}", 0, 0, None, 0.0, gui=True)
            self.zenith.ask(CLOSE)
            self.lua("local g=game.get_player(1) if g then g.opened=nil end rcon.print(1)")
        self.pointing(names)
        for kind, name in PAGES:
            self.lua(f"local g=game.get_player(1) if g then g.open_factoriopedia_gui(prototypes.{kind}['{name}']) end rcon.print(1)")
            self.zenith.ask(PEDIA, f"{kind},{name}")
            self.pair(f"page-{kind}-{name}", 0, 0, None, 0.0, gui=True)
            self.zenith.ask(CLOSE)
            self.lua("local g=game.get_player(1) if g then g.close_factoriopedia_gui() end rcon.print(1)")
        for name in TECHS:
            self.lua(f"local g=game.get_player(1) if g then g.open_technology_gui('{name}') end rcon.print(1)")
            self.zenith.ask(RESEARCH, name)
            self.pair(f"technology-{name}", 0, 0, None, 0.0, gui=True)
            self.zenith.ask(CLOSE)
            self.lua("local g=game.get_player(1) if g then g.opened=nil end rcon.print(1)")
        x, y = centre(names.index("farm"))  # the game has no picture of its map from a script, so Zenith's alone
        self.go(x, y + 14)
        self.lua(f"game.surfaces.gleba.pollute({{{x},{y}}},20000,'agricultural-tower') game.forces.player.chart_all(game.surfaces.gleba) rcon.print(1)")
        time.sleep(6.0)
        got = self.zenith.ask(MAP)
        print(f"map: {got}", flush=True)
        self.pair("map-spores", 0, 0, None, 0.0, gui=True)
        self.zenith.ask(CLOSE)

    def pointing(self, names):
        """What the pointer brings up: the card of a thing, and what an item in the hand shows on the ground."""
        self.lua("local v=storage.f3d.puppet.get_main_inventory() v.insert{name='agricultural-tower',count=1} v.insert{name='yumako-seed',count=5} rcon.print(1)")
        for name, station, item, dx, dy, thing in POINTS:
            x, y = centre(names.index(station))
            self.go(x + dx, y + dy + 4)
            self.lua(f"local g=game.get_player(1) if g then local at={{{x + dx},{y + dy}}} g.cursor_stack.clear() if '{item}'~='' then g.cursor_stack.set_stack{{name='{item}'}} end "
                     f"g.selected=g.surface.find_entities_filtered{{position=at,radius=1,name='{thing}'}}[1] end rcon.print(1)" if thing else
                     f"local g=game.get_player(1) if g then g.selected=nil g.cursor_stack.clear() if '{item}'~='' then g.cursor_stack.set_stack{{name='{item}'}} end end rcon.print(1)")
            time.sleep(1.5)
            got = self.zenith.ask(POINT, json.dumps([item, x + dx, y + dy]))
            print(f"point {name}: {got}", flush=True)
            self.pair(f"point-{name}", 0, 0, None, 0.0, gui=True)
        self.zenith.ask(UNPOINT)
        self.lua("local g=game.get_player(1) if g then g.cursor_stack.clear() end rcon.print(1)")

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
                a = a.resize(SIZE, Image.LANCZOS)
            else:
                b = b.resize((round(b.width * ZENITH_X * a.height / b.height), a.height), Image.LANCZOS)
            both = Image.new("RGB", (a.width + b.width + 8, max(a.height, b.height)), (255, 0, 255))
            both.paste(a, (0, 0))
            both.paste(b, (a.width + 8, 0))
            both.save(self.out / "pairs" / f"{name}.jpg", quality=88)
            shutil.copyfile(theirs, self.out / f"{name}-factorio.png")
            made += 1
        print(f"{made} of {len(self.pairs)} pairs in {self.out / 'pairs'}", flush=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--out", required=True)
    ap.add_argument("--port", type=int, default=36410, help="the first of four")
    ap.add_argument("--only", default="", help="stations, wild places and moving scenes, by name")
    ap.add_argument("--headless", action="store_true", help="no windows and no pictures: what Zenith holds against what Factorio has")
    ap.add_argument("--build-only", action="store_true", help="only let Factorio build the scene and say what it would not make")
    ap.add_argument("--minutes", type=float, default=17, help="no new picture after this long")
    ap.add_argument("--no-moving", action="store_true")
    ap.add_argument("--no-windows", action="store_true")
    ap.add_argument("--profile", choices=test_profile.PROFILES, default="bare", help="bare (the default): the Zenith model pack, no add-ons")
    ap.add_argument("--godot", default=str(MAIN / "art-src/godot-build/out/4.8-clang/godot_editor_x86_64.exe"))
    frame_cap.add_argument(ap, "look")
    a, rest = ap.parse_known_args()
    cap = frame_cap.choose("look", a.fps_cap)
    only = {s for s in a.only.split(",") if s}
    test_telemetry.refuse_if_locked()
    pictures = not (a.headless or a.build_only)
    if pictures:
        owner_game.refuse()
    out = pathlib.Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    window = WindowLock(pathlib.Path(os.environ.get("ZENITH_WINDOW_LOCK", MAIN / "art-src/alt/runs/window.lock")), owner="planet-gleba", wait=7200.0)
    window.acquire()
    server = look = None
    try:
        server = ScratchServer(udp_port=a.port, game_port=a.port + 1, rcon_port=a.port + 2, seed=123456)
        server.start(wait_timeout=240)
        look = Look(a, out, server)
        for _ in range(2):
            server.rcon("/sc rcon.print(1)")  # a map's first command only warns
        print(server.all_ground(), flush=True)  # the stations stand far from where the character has been
        said, places = build(look.lua, only, not a.no_moving)
        for name, text in said.items():
            if text != "made":
                print(f"{name}: Factorio would not make {text[5:]}", flush=True)
        print("the map's own places: " + ", ".join(f"{n} at {x},{y}" for n, (x, y) in places.items()), flush=True)
        if a.build_only:
            for i, (name, (lua, _)) in enumerate(MOVING.items()):
                if not only or name in only:
                    print(f"{name}: {look.lua(PRELUDE % stage(i) + lua + DONE)}", flush=True)
            return 0
        if pictures:
            look.player = Player(server, out)
        look.zenith = Zenith(a, out, cap, [r for r in rest if r != "--"])
        if look.player is not None:
            if not look.player.wait(server):
                raise RuntimeError("no player in Factorio, so nothing to compare with")
            look.lua("local p=game.get_player(1) p.set_controller{type=defines.controllers.god} p.game_view_settings.show_entity_info=false rcon.print(1)")
        look.go(*centre(0))
        began, tick = time.time(), int(look.lua("rcon.print(game.tick)"))
        look.stations(only, places)
        if not a.no_moving:
            look.moving(only)
        if not (a.no_windows or only) and not look.late("windows"):
            look.windows()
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
