#!/usr/bin/env python3
"""A stand-in for Factorio + the bridge mod, so the 3D client can be developed without the game.

    python3 tools/mock_server.py                 # listen on 127.0.0.1:34200
    python3 tools/mock_server.py --drop 0.05     # lose 5% of packets, to exercise resyncs

It speaks the same protocol as the mod (docs/PROTOCOL.md) over a generated world: grass,
lakes, forests, ore patches, a small starter factory, a rail line with a train, a car, robots
and wandering biters, and a few items lying on the ground next to the start. The inventory
is kept slot by slot, with a quickbar, recipe details, a crafting queue and a small research
tree. The character walks, mines, builds, rotates, crafts, picks items up (F), shoots (biters
bite back, die and respawn at their nest) and drives the car parked south-west of the start
(Enter, WASD), loosely. Chests, assemblers, furnaces and the lab open as machine screens with
made-up contents that recipes, take and put change. `--start X,Y` puts the character somewhere
else (in tiles; the default is -3,0.5), for example next to the chest (4,9) or an assembler (5,-1).
A space platform orbits the planet: plat_board goes up to it and back, `--travel` sends it on a
30-second trip, and `--platform` starts on it. `ride` (the silo screen's Ride button) flies the
character up to its hub on the 2.1.23 timeline, shortened, and `land` brings it down by cargo pod
(see RIDE_UP and RIDE_DOWN).
Python 3.9+, standard library only.
"""

import argparse
import base64
import contextlib
import copy
import functools
import json
import math
import os
import random
import socket
import struct
import time
import zlib

import mock_space
import mock_machines
import mock_vehicles
import mock_turrets
import mock_vehicle_showcase
import mock_creature_showcase
import mock_enemy_showcase
import mock_logistics
import mock_shots
import mock_mod_gfx
import mock_link
import mock_planets

import mock_info
import protocol

PROTOCOL = 1
TICKS_PER_SECOND = 60


def binary_version(v):
    """The binary wire version sent a client whose hello says `bin` (session.lua's binary_version), or None."""
    if isinstance(v, (int, float)) and not isinstance(v, bool) and v >= 1:
        return int(min(v, protocol.WIRE_VERSION))  # (min first: a hello's Infinity)
    return None


CHUNK = 32
BYTES_PER_TICK = 32768
CHUNKS_PER_TICK = 2
MAX_BACKLOG = 64
# Photo mode (`photo`, photo.lua): a screenshot loading reads this many times the chunks a tick, with a
# longer outbox, for 900 ticks after the client last said it.
PHOTO_FACTOR = 4
PHOTO_BACKLOG = 256
PHOTO_LAPSE = 900
# Chunks the client keeps (`kept`, world.lua MAX_KEPT, KEPT_PER_TICK): noted at most, counted a tick.
MAX_KEPT = 2048
KEPT_PER_TICK = 16
ENTITIES_PER_MESSAGE = 120
DECORATIVES_PER_MESSAGE = 1000  # 4 numbers each, as the mod
RECORDS_PER_MESSAGE = 80
LIST_PART_BYTES = 30000  # (transport.lua) records one part of a long list holds
MOVERS_PER_MESSAGE = 200
MAX_EXTRA_CLIENTS = 7
# What each client has of its own (MockGame.serving swaps these); the rest is the shared world.
PER_CLIENT = ("client", "rseq", "outbox", "nack_ring", "subs", "queue", "focus", "pip", "player", "guns_sig", "inv_sig", "layout",
              "slots_sig", "craftable_sig", "quickbar", "queue_sent", "queue_empty_tick", "screen", "char_logistics", "char_color", "map_queue", "map_have",
              "map_res", "tags_dirty", "map_si", "alt", "altc", "filters", "clipboard", "remote_view", "live_ir", "work_budget",
              "lod_queue", "lod_res", "lod_si")
EQUIPMENT_SHAPES = {"solar-panel-equipment": (1, 1), "battery-equipment": (1, 2), "energy-shield-equipment": (2, 2),
                    "personal-roboport-equipment": (2, 2)}
ITEMS_PER_MESSAGE = 300
BIG_AREA = 64 * 64  # as area_jobs.lua AT_ONCE
WORK_BUDGET, WORK_BUDGET_FLOOR, WORK_BUDGET_CEILING = 300, 50, 20000  # as budget.lua
BELT_ITEM_INTERVAL = 6
BELT_ITEM_RADIUS = 24
GROUND_ITEM_INTERVAL = 30
# The mod's rate.lua for the jobs the mock has: the level a job first slows down at, its longest
# period and the tick it runs on while stretched (the client's `rate` command, 0-3). After a
# slow-down movers and belt items also keep their old ticks for RATE_EASE_TICKS, as the mod's do.
RATE_JOBS = {"mv": (1, 16, 1), "bi": (1, 48, 1), "ih": (3, 24, 3), "rb": (3, 16, 9)}
RATE_EASE = {"mv", "bi"}
RATE_EASE_TICKS = 120
PICKUP_DISTANCE = 1.0  # the character's item_pickup_distance
PICKS_PER_TICK = 16  # puppet.lua's: every item in range a tick (on the ground and on belts), this many at most
BELT_SPEED = 0.03125  # tiles per tick, a yellow belt
SWING_TICKS = 80  # one inserter round trip
SKY_INTERVAL = 60
# Entity types the mod reports working states for (registry.lua ANIMATED_TYPES).
ANIMATED_TYPES = ("assembling-machine", "furnace", "mining-drill", "lab", "boiler", "generator", "reactor",
                  "radar", "rocket-silo", "pump", "offshore-pump", "beacon", "burner-generator", "fusion-reactor",
                  "fusion-generator", "agricultural-tower", "asteroid-collector", "lamp", "thruster",
                  "splitter", "lane-splitter", "train-stop")
TIMEOUT_TICKS = 600
HOLD_TICKS = 30
BATCH_BYTES = 60000  # a datagram of messages joined by newlines, for a client whose hello says b
MUX_BYTES = 60000  # a datagram on the relay's mux socket (--mux): frames of 6 header bytes and a client's datagram
WALK_SPEED = 0.15  # tiles per tick, like the Factorio character
# Combat, roughly a pistol with firearm magazines against small and medium biters.
GUN_RANGE = 15.0
SHOT_TICKS = 15
SHOT_DAMAGE = 5
ROUNDS_PER_MAGAZINE = 10
FIRING_TICKS = 20
BITER_HEALTH = {"small-biter": 15, "medium-biter": 75}
# K13: repair packs, as 2.1's: speed 2 health a unit of durability, 300 durability, a unit a tick; walls
# (repair_speed_modifier 2) mend twice as fast. Max health of what the mock starts damaged.
REPAIR_SPEED, REPAIR_DURABILITY = 2, 300
REPAIR_MODIFIER = {"stone-wall": 2}
BUILDING_HEALTH = {"stone-wall": 350, "gun-turret": 400}
BITE_RANGE = 1.5
BITE_DAMAGE = 0.2  # per tick
CHARACTER_HEALTH = 250
RESPAWN_TICKS = 600
HEALTH_INTERVAL = 10
GUNS_INTERVAL = 10
# The drivable car, roughly Factorio's: tiles per tick, and turns per tick at speed.
ENTER_DISTANCE = 3.0  # to its box, as driving.lua measures
CAR_HALF = (0.7, 1.0)  # half its collision box, facing north
CAR_ACCELERATION = 0.003
CAR_MAX_SPEED = 0.5
CAR_REVERSE_SPEED = 0.15
CAR_BRAKE = 0.01
CAR_FRICTION = 0.99
CAR_TURN = 0.006

# name, type, width, height (selection box), color, tile width, tile height
ENTITY_PROTOS = [
    ("character", "character", 0.4, 0.4, (255, 165, 0)),
    ("transport-belt", "transport-belt", 1, 1, (250, 200, 40)),
    ("fast-transport-belt", "transport-belt", 1, 1, (220, 70, 50)),
    ("entity-ghost", "entity-ghost", 1, 1, (120, 160, 220)),
    ("underground-belt", "underground-belt", 1, 1, (250, 200, 40)),
    ("splitter", "splitter", 2, 1, (250, 200, 40)),
    ("burner-inserter", "inserter", 1, 1, (120, 100, 60)),
    ("inserter", "inserter", 1, 1, (200, 180, 60)),
    ("wooden-chest", "container", 1, 1, (150, 110, 60)),
    ("iron-chest", "container", 1, 1, (140, 140, 150)),
    ("stone-furnace", "furnace", 2, 2, (170, 150, 120)),
    ("burner-mining-drill", "mining-drill", 2, 2, (120, 100, 80)),
    ("electric-mining-drill", "mining-drill", 3, 3, (90, 110, 140)),
    ("assembling-machine-1", "assembling-machine", 3, 3, (150, 160, 120)),
    ("assembling-machine-2", "assembling-machine", 3, 3, (110, 140, 170)),
    ("small-electric-pole", "electric-pole", 1, 1, (120, 90, 60)),
    ("small-lamp", "lamp", 1, 1, (230, 225, 160)),
    ("constant-combinator", "constant-combinator", 1, 1, (130, 130, 120)),
    ("arithmetic-combinator", "arithmetic-combinator", 1, 2, (130, 130, 120)),
    ("pipe", "pipe", 1, 1, (110, 130, 150)),
    ("lab", "lab", 3, 3, (200, 200, 255)),
    ("boiler", "boiler", 3, 2, (160, 100, 80)),
    ("steam-engine", "generator", 3, 5, (140, 140, 140)),
    ("stone-wall", "wall", 1, 1, (200, 200, 190)),
    ("gun-turret", "ammo-turret", 2, 2, (200, 120, 60)),
    ("tree-01", "tree", 1, 1, (40, 110, 40)),
    ("tree-02", "tree", 1, 1, (60, 130, 50)),
    ("dead-tree-desert", "tree", 1, 1, (120, 100, 70)),
    ("big-rock", "simple-entity", 2, 2, (130, 120, 110)),
    ("huge-rock", "simple-entity", 3, 3, (120, 110, 100)),
    ("cliff", "cliff", 3, 3, (144, 119, 87)),
    ("iron-ore", "resource", 1, 1, (105, 130, 150)),
    ("copper-ore", "resource", 1, 1, (205, 100, 60)),
    ("coal", "resource", 1, 1, (30, 30, 30)),
    ("stone", "resource", 1, 1, (175, 145, 100)),
    ("straight-rail", "straight-rail", 2, 2, (130, 120, 110)),
    ("small-biter", "unit", 0.6, 0.6, (180, 60, 60)),
    ("medium-biter", "unit", 0.9, 0.9, (170, 50, 70)),
    ("biter-spawner", "unit-spawner", 5, 5, (150, 40, 60)),
    ("car", "car", 1.4, 2, (200, 80, 40)),
    ("locomotive", "locomotive", 2, 6, (200, 50, 50)),
    ("cargo-wagon", "cargo-wagon", 2, 6, (150, 120, 80)),
    ("train-stop", "train-stop", 2, 2, (180, 40, 40)),
    ("heat-pipe", "heat-pipe", 1, 1, (150, 80, 60)),
    ("small-demolisher", "segmented-unit", 6, 6, (90, 60, 50)),
    ("big-volcanic-rock", "simple-entity", 3, 3, (70, 60, 55)),
    ("lightning-rod", "lightning-attractor", 1, 1, (140, 140, 150)),
    ("fulgoran-ruin-small", "simple-entity", 2, 2, (120, 100, 90)),
    ("yumako-tree", "plant", 2, 2, (150, 60, 80)),
    ("agricultural-tower", "agricultural-tower", 3, 3, (110, 120, 90)),
    ("small-stomper-pentapod", "spider-unit", 2, 2, (160, 120, 60)),
    ("gleba-spawner", "unit-spawner", 5, 5, (130, 110, 70)),
    ("heating-tower", "reactor", 3, 3, (160, 90, 70)),
    ("cargo-pod", "cargo-pod", 2, 2, (180, 180, 190)),
    ("logistic-robot", "logistic-robot", 0.5, 0.5, (230, 200, 90)),
    ("requester-chest", "logistic-container", 1, 1, (60, 120, 200)),
    ("storage-chest", "logistic-container", 1, 1, (210, 180, 60)),
    ("roboport", "roboport", 4, 4, (150, 150, 120)),
    ("space-platform-hub", "space-platform-hub", 8, 8, (127, 127, 127)),
    ("asteroid-collector", "asteroid-collector", 3, 3, (110, 110, 120)),
    ("thruster", "thruster", 4, 5, (120, 110, 100)),
    ("crusher", "assembling-machine", 2, 3, (115, 115, 110)),
    ("cargo-bay", "cargo-bay", 4, 4, (125, 125, 125)),
    ("medium-metallic-asteroid", "asteroid", 2, 2, (110, 90, 80)),
    ("small-carbonic-asteroid", "asteroid", 1, 1, (60, 60, 60)),
    ("decider-combinator", "decider-combinator", 1, 2, (130, 130, 120)),
    ("selector-combinator", "selector-combinator", 1, 2, (130, 130, 120)),
    ("programmable-speaker", "programmable-speaker", 1, 1, (120, 120, 110)),
    ("display-panel", "display-panel", 1, 1, (90, 90, 90)),
    ("pump", "pump", 1, 2, (110, 130, 150)),
    ("power-switch", "power-switch", 2, 2, (120, 110, 90)),
    # Tiles, the rail planner, drag building and capsules (tiles.lua, rail_planner.lua, capsules.lua).
    ("tile-ghost", "tile-ghost", 1, 1, (120, 160, 220)),
    ("half-diagonal-rail", "half-diagonal-rail", 2, 2, (130, 120, 110)),
    ("curved-rail-a", "curved-rail-a", 2, 2, (130, 120, 110)),
    ("curved-rail-b", "curved-rail-b", 2, 2, (130, 120, 110)),
    ("elevated-straight-rail", "elevated-straight-rail", 2, 2, (130, 120, 110)),
    ("elevated-half-diagonal-rail", "elevated-half-diagonal-rail", 2, 2, (130, 120, 110)),
    ("elevated-curved-rail-a", "elevated-curved-rail-a", 2, 2, (130, 120, 110)),
    ("elevated-curved-rail-b", "elevated-curved-rail-b", 2, 2, (130, 120, 110)),
    ("rail-ramp", "rail-ramp", 4, 16, (130, 120, 110)),
    ("rail-support", "rail-support", 2, 2, (120, 120, 120)),
    ("pipe-to-ground", "pipe-to-ground", 1, 1, (110, 130, 150)),
    ("land-mine", "land-mine", 1, 1, (90, 90, 70)),
    *mock_space.ENTITY_PROTOS,
    *mock_machines.ENTITY_PROTOS,
    *mock_vehicles.ENTITY_PROTOS,
    *mock_turrets.ENTITY_PROTOS,
    *mock_vehicle_showcase.ENTITY_PROTOS,
    *mock_creature_showcase.ENTITY_PROTOS,
    *mock_enemy_showcase.ENTITY_PROTOS,
    *mock_logistics.ENTITY_PROTOS,
    # Remnants (corpses buildings leave; extra.rm names what left them, 0 when shared).
    ("assembling-machine-1-remnants", "corpse", 3, 3, (100, 90, 80)),
    ("gun-turret-remnants", "corpse", 2, 2, (100, 90, 80)),
    ("small-remnants", "corpse", 1, 1, (100, 90, 80)),
    ("tree-01-stump", "corpse", 1, 1, (100, 90, 80)),
    ("small-biter-corpse", "corpse", 1, 1, (100, 90, 80)),
    ("big-electric-pole", "electric-pole", 2, 2, (120, 120, 130)),
    ("character-corpse", "character-corpse", 1.4, 1.4, (150, 90, 30)),
    ("mock-plane", "car", 2, 3, (170, 180, 190)),  # a mod's plane on the ground, and in the air (eprops `air`)
    ("mock-plane-flying", "car", 2, 3, (170, 180, 190)),
]
FLUID_PROTOS = [("water", (0, 87, 153)), ("steam", (128, 128, 128)), ("crude-oil", (25, 25, 25))]
FLUID_INTERVAL = 60
TILE_PROTOS = [
    ("grass-1", (60, 90, 30)), ("grass-2", (70, 95, 35)), ("dirt-1", (110, 85, 50)),
    ("sand-1", (190, 160, 100)), ("water", (50, 80, 120)), ("deepwater", (35, 60, 100)),
    ("stone-path", (110, 105, 95)), ("concrete", (120, 120, 120)),
    ("space-platform-foundation", (56, 56, 60)), ("empty-space", (0, 0, 0)),
    ("volcanic-ash-flats", (70, 55, 50)), ("lava", (200, 70, 20)), ("lava-hot", (240, 120, 30)),
    ("fulgoran-rock", (110, 80, 70)), ("oil-ocean-shallow", (30, 25, 30)),
    ("wetland-yumako", (110, 60, 90)), ("lowland-olive-blubber", (100, 110, 60)),
    ("snow-flat", (220, 225, 235)), ("ice-smooth", (170, 200, 220)), ("ammoniacal-ocean", (40, 70, 80)),
    ("hazard-concrete-left", (130, 120, 70)), ("hazard-concrete-right", (130, 120, 70)), ("landfill", (95, 85, 60)),
    # brick-depth experiment: the rest of Nauvis for the gallery (F3D_MOCK_GALLERY)
    ("grass-3", (80, 95, 40)), ("grass-4", (90, 90, 45)), ("dirt-2", (115, 88, 55)), ("dirt-3", (120, 92, 58)),
    ("dirt-4", (110, 80, 50)), ("dirt-5", (105, 80, 52)), ("dirt-6", (100, 78, 50)), ("dirt-7", (98, 75, 48)),
    ("dry-dirt", (130, 100, 65)), ("sand-2", (185, 155, 95)), ("sand-3", (180, 150, 90)), ("red-desert-0", (150, 110, 70)),
    ("red-desert-1", (145, 100, 60)), ("red-desert-2", (140, 95, 55)), ("red-desert-3", (135, 90, 50)),
    ("nuclear-ground", (60, 60, 55)), ("refined-concrete", (110, 110, 105)), ("refined-hazard-concrete-left", (140, 125, 60)),
]
GALLERY = ["grass-1", "grass-2", "grass-3", "grass-4", "dirt-1", "dirt-2", "dirt-3", "dirt-4", "dirt-5", "dirt-6",
           "dirt-7", "dry-dirt", "sand-1", "sand-2", "sand-3", "red-desert-0", "red-desert-1", "red-desert-2",
           "red-desert-3", "landfill", "nuclear-ground", "stone-path", "concrete", "refined-concrete",
           "hazard-concrete-left", "refined-hazard-concrete-left"]
GALLERY_AT = lambda i: (400 + (i % 6) * 40, -100 + (i // 6) * 40)  # each tile's patch centre
# Items laid as tiles (`iuse` "t"): item -> (tile, other direction's tile, may go on water).
TILE_ITEMS = {"stone-brick": ("stone-path", "", False), "concrete": ("concrete", "", False),
              "hazard-concrete": ("hazard-concrete-left", "hazard-concrete-right", False),
              "landfill": ("landfill", "", True)}
WATER_TILES = {"water", "deepwater", "oil-ocean-shallow", "ammoniacal-ocean"}
# Capsules (`iuse` "c"): item -> (action type, range, radius), as Factorio 2.1.23 has them; every
# one sent with the 30-tick cooldown they all have there (`CAPSULE_COOLDOWN`).
CAPSULES = {"grenade": ("throw", 15, 6.5), "cliff-explosives": ("destroy-cliffs", 10, 1.5), "raw-fish": ("use-on-self", 0, 0)}
CAPSULES.update({name: ("throw", 25 if "capsule" in name else 20, 0) for name in mock_shots.CAPSULES if name not in CAPSULES})
CAPSULE_COOLDOWN = 30
# Rails each rail planner piece costs.
RAIL_COST = {"straight-rail": 1, "half-diagonal-rail": 2, "curved-rail-a": 3, "curved-rail-b": 3}
# The mock's space platform: where it can go, how long a trip takes, its deck (rectangles of
# foundation in tiles, x1, y1, x2, y2) and what stands on it.
PLATFORM_SURFACE = "platform-1"
PLATFORM_DESTINATIONS = ["aquilo", "fulgora", "gleba", "nauvis", "vulcanus"]
PLATFORM_TRIP_TICKS = 30 * 60
PLATFORM_TRIP_KM = 15000
PLATFORM_DECK = [(-14, -12, 14, 16), (-21, -4, 21, 4)]
# Bays touch the hub, as Factorio requires: one in line with it, one half past its corner, one
# down its west side, so the cargo area's frame (the client's CARGO_PIECES) has joins to show.
PLATFORM_BUILDINGS = [("space-platform-hub", 0.0, 0.0, 0), ("cargo-bay", 0.0, -6.0, 0), ("cargo-bay", 4.0, -6.0, 0),
                      ("cargo-bay", -6.0, 2.0, 0),
                      ("asteroid-collector", -18.5, 0.5, 12), ("asteroid-collector", 18.5, 0.5, 4),
                      ("asteroid-collector", -6.5, -10.5, 0), ("asteroid-collector", 6.5, -10.5, 0),
                      ("crusher", -9.0, 4.5, 0), ("crusher", 9.0, 4.5, 0),
                      ("thruster", -5.0, 13.5, 0), ("thruster", 5.0, 13.5, 0)]
PLATFORM_START = (2.5, 6.5)
PLATFORM_DELETE_TICKS = 5 * 60 * 60  # platforms.lua DELETE_TICKS
# A few damaged tiles along the platform's east edge ([x, y, lost health]), and what the inserter there throws overboard.
PLATFORM_DAMAGE = [20, -3, 12, 20, -2, 25, 20, -1, 45, 19, -2, 8]
PLATFORM_THROW_EVERY = 90
PLATFORM_THROW_LIFE = 1500  # utility-constants ejected_item_lifetime
# Riding to the platform and back, as 2.1.23 does it but quicker: [(pod state, ticks), ...]. The
# pod's position runs north of its ground point by its height (Factorio's drawing), and `me` carries
# pod, ps, up, gx, gy meanwhile, then hub inside the hub. Measured in 2.1.23: up 450 / 1200 / 25 /
# 350 / 80 ticks, down 85 / 400 / 25 / 600.
RIDE_UP = [("awaiting_launch", 480), ("ascending", 1200), ("surface_transition", 10), ("descending", 150), ("parking", 50)]
RIDE_DOWN = [("awaiting_launch", 60), ("ascending", 180), ("surface_transition", 10), ("descending", 240)]
RIDE_CLIMB = 200.0     # tiles a rocket climbs before it changes surface
POD_CLIMB = 26.0       # off a hub
POD_DROP = 230.0       # onto a planet
HUB_DROP = 40.0        # onto a hub
HUB_HATCH = (0.5, -3.5)
# What the world keeps per surface; switch_surface swaps it.
SURFACE_STATE = ("entities", "by_chunk", "generated", "tile_overrides", "working", "movers", "belt", "inserters",
                 "fluids", "heat", "ground", "belt_lanes", "frozen", "belt_field", "lod_revs")
# The other planets (`--planet`, or `land` from the platform when it is stopped at one): a small
# surface each, with its tiles, a few of its buildings and its data. Surface properties and day
# lengths are close to Space Age's (day in ticks); mb and sol are min brightness and solar power
# in thousandths, as the mod sends them.
PLANETS = {
    "nauvis": {"props": {"gravity": 10, "pressure": 1000, "magnetic-field": 90, "solar-power": 100, "day-night-cycle": 25000},
               "day": 25000, "mb": 150, "sol": 1000},
    "vulcanus": {"props": {"gravity": 40, "pressure": 4000, "magnetic-field": 25, "solar-power": 400, "day-night-cycle": 5400},
                 "day": 5400, "mb": 200, "sol": 4000, "tiles": ("volcanic-ash-flats", "lava", "lava-hot"),
                 "buildings": [("big-volcanic-rock", 8.5, -6.5, 0), ("big-volcanic-rock", -9.5, 7.5, 0)]},
    "fulgora": {"props": {"gravity": 8, "pressure": 800, "magnetic-field": 99, "solar-power": 20, "day-night-cycle": 10800},
                "day": 10800, "mb": 100, "sol": 200, "tiles": ("fulgoran-rock", "oil-ocean-shallow"),
                "buildings": [("lightning-rod", 6.5, 4.5, 0), ("lightning-rod", -10.5, -8.5, 0), ("fulgoran-ruin-small", 3.0, -9.0, 0)]},
    "gleba": {"props": {"gravity": 20, "pressure": 2000, "magnetic-field": 10, "solar-power": 50, "day-night-cycle": 36000},
              "day": 36000, "mb": 200, "sol": 500, "tiles": ("wetland-yumako", "lowland-olive-blubber"),
              "buildings": [("agricultural-tower", 6.5, 6.5, 0), *[("yumako-tree", 3.0 + 2 * (i % 3), 10.0 + 2 * (i // 3), 0) for i in range(6)],
                            ("gleba-spawner", -16.5, -14.5, 0), ("wooden-chest", 2.5, 3.5, 0)]},
    "aquilo": {"props": {"gravity": 15, "pressure": 300, "magnetic-field": 10, "solar-power": 1, "day-night-cycle": 72000},
               "day": 72000, "mb": 50, "sol": 10, "tiles": ("snow-flat", "ice-smooth", "ammoniacal-ocean"),
               "buildings": [("heating-tower", 4.5, 4.5, 0), *[("heat-pipe", 6.5 + i, 4.5, 0) for i in range(4)],
                             ("inserter", 5.5, 7.5, 0), ("inserter", 20.5, 7.5, 0), ("inserter", 22.5, 7.5, 0)]},
}
SPACE = {"props": {"gravity": 0, "pressure": 0, "magnetic-field": 0, "solar-power": 300}, "day": 25000, "mb": 1000, "sol": 3000}
HEATING_RADII = {"heating-tower": 12, "heat-pipe": 1}
SPOILING = {"yumako", "jellynut"}
SEG_INTERVAL = 2
LIGHTNING_EVERY = 180
LEGS_INTERVAL = 4
ITEM_YIELD = {"tree": ("wood", 4), "simple-entity": ("stone", 20)}
MINING_SECONDS = {"tree": 1.0, "simple-entity": 2.0, "resource": 2.0}
# What the mining sweep (J26) leaves to the client's own `mine`: ghosts, vehicles and wagons.
SWEEP_SKIP = ("entity-ghost", "tile-ghost", "character", "car", "spider-vehicle", "locomotive", "cargo-wagon",
              "fluid-wagon", "artillery-wagon")
RECIPES = {
    "iron-gear-wheel": ({"iron-plate": 2}, ("iron-gear-wheel", 1)),
    "transport-belt": ({"iron-gear-wheel": 1, "iron-plate": 1}, ("transport-belt", 2)),
    "stone-furnace": ({"stone": 5}, ("stone-furnace", 1)),
    "wooden-chest": ({"wood": 2}, ("wooden-chest", 1)),
    "iron-chest": ({"iron-plate": 8}, ("iron-chest", 1)),
    "burner-mining-drill": ({"iron-gear-wheel": 3, "stone-furnace": 1, "iron-plate": 3}, ("burner-mining-drill", 1)),
}
# Machine screens: what assemblers can make (ingredients, product) on top of the hand recipes,
# what furnaces smelt, what burns.
MACHINE_RECIPES = {
    **RECIPES,
    "copper-cable": ({"copper-plate": 1}, ("copper-cable", 2)),
    "electronic-circuit": ({"iron-plate": 1, "copper-cable": 3}, ("electronic-circuit", 1)),
    "inserter": ({"electronic-circuit": 1, "iron-gear-wheel": 1, "iron-plate": 1}, ("inserter", 1)),
    "automation-science-pack": ({"copper-plate": 1, "iron-gear-wheel": 1}, ("automation-science-pack", 1)),
    **mock_machines.RECIPES,
}
SMELTING = {"iron-ore": "iron-plate", "copper-ore": "copper-plate", "stone": "stone-brick"}
FUELS = {"coal", "wood"}
CRAFT_TICKS = 60
SCREEN_INTERVAL = 30
RECIPE_LIST_EVERY = 10
MOD_WINDOW = False  # --mod-window: send a mod's window (mgui) once a second
DENIED_ACTION = {"mine": "begin_mining", "walk": "start_walking", "open": "open_gui", "shoot": "change_shooting_state"}  # --deny
REACH = 10.0  # to the entity's edge, like LuaControl::can_reach_entity
SCREEN_KINDS = {"container": "container", "character-corpse": "container", "assembling-machine": "crafter", "furnace": "furnace", "lab": "lab",
                "constant-combinator": "combinator", "arithmetic-combinator": "combinator",
                "decider-combinator": "combinator", "selector-combinator": "combinator", "lamp": "other", "pump": "other",
                "programmable-speaker": "other", "display-panel": "panel", "power-switch": "switch", "transport-belt": "other",
                "locomotive": "train", "cargo-wagon": "train", "train-stop": "stop",
                "inserter": "inserter", "splitter": "splitter", "loader": "loader", "ammo-turret": "turret", "electric-pole": "pole",
                "car": "vehicle", "logistic-container": "container", "infinity-container": "container", "linked-container": "container",
                "roboport": "roboport", **mock_space.SPACE_KINDS,
                **mock_vehicles.SCREEN_KINDS}
# Circuit connection settings by entity type, as circuit_settings.lua sends them (`gui.cc`):
# the behaviour type's name and its fields' defaults.
COND = {"comparator": "<", "constant": 0}
CC_ON_OFF = {"circuit_enable_disable": 0, "circuit_condition": COND, "connect_to_logistic_network": 0, "logistic_condition": COND}
CRAFTER_CC = {"circuit_read_contents": 0, "include_in_crafting": 0, "circuit_read_ingredients": 0,
              "circuit_read_recipe_finished": 0, "circuit_recipe_finished_signal": {}, "circuit_read_working": 0,
              "circuit_working_signal": {}, "read_fuel": 0}
CC_DEFAULTS = {
    "inserter": ("inserter", {**CC_ON_OFF, "circuit_set_filters": 0, "circuit_read_hand_contents": 0, "circuit_hand_read_mode": "pulse",
                              "circuit_set_stack_size": 0, "circuit_stack_control_signal": {}}),
    "transport-belt": ("transport_belt", {**CC_ON_OFF, "read_contents": 0, "read_contents_mode": "pulse"}),
    "assembling-machine": ("assembling_machine", {**CC_ON_OFF, "circuit_set_recipe": 0, **CRAFTER_CC}),
    "furnace": ("furnace", {**CC_ON_OFF, **CRAFTER_CC}),
    "lamp": ("lamp", {**CC_ON_OFF, "use_colors": 0, "color_mode": "color_mapping", "red_signal": {"type": "virtual", "name": "signal-red"},
                      "green_signal": {"type": "virtual", "name": "signal-green"}, "blue_signal": {"type": "virtual", "name": "signal-blue"},
                      "rgb_signal": {"type": "virtual", "name": "signal-white"}}),
    "mining-drill": ("mining_drill", {**CC_ON_OFF, "circuit_read_resources": 1, "resource_read_mode": "this_miner"}),
    "pump": ("pump", {**CC_ON_OFF, "set_filter": 0}),
    "power-switch": ("generic_on_off", dict(CC_ON_OFF)),
    "container": ("container", {"read_contents": 1, "read_empty_slots": 0, "empty_slots_signal": {}}),
    "logistic-container": ("logistic_container", {"read_contents": 1, "set_requests": 0, "circuit_condition_enabled": 0,
                                                  "circuit_condition": COND, "read_empty_slots": 0, "empty_slots_signal": {}}),
    "train-stop": ("train_stop", dict(CC_ON_OFF)),
    "ammo-turret": ("turret", {**CC_ON_OFF, "read_ammo": 1, "set_priority_list": 0, "set_ignore_unlisted_targets": 0,
                               "ignore_unlisted_targets_condition": COND}),
    "programmable-speaker": ("programmable_speaker", {"circuit_condition": COND}),
    "splitter": ("splitter", {"set_input_side": 0, "input_left_condition": COND, "input_right_condition": COND,
                              "set_output_side": 0, "output_left_condition": COND, "output_right_condition": COND, "set_filter": 0}),
    "roboport": ("roboport", {"read_logistics": 1, "read_items_mode": "logistics", "read_robot_stats": 0,
                              "available_logistic_output_signal": {"type": "virtual", "name": "signal-X"},
                              "total_logistic_output_signal": {"type": "virtual", "name": "signal-Y"},
                              "available_construction_output_signal": {"type": "virtual", "name": "signal-Z"},
                              "total_construction_output_signal": {"type": "virtual", "name": "signal-T"},
                              "roboport_count_output_signal": {"type": "virtual", "name": "signal-R"}}),
    "wall": ("wall", {"open_gate": 0, "circuit_condition": COND, "read_sensor": 0, "output_signal": {"type": "virtual", "name": "signal-G"}}),
}
# 2.1.7's wire choice per section (input_networks / output_networks), on the behaviours that have it.
BOTH_WIRES = {"red": 1, "green": 1}
for _type, (_o, _fields) in CC_DEFAULTS.items():
    if _o not in ("container", "roboport", "programmable_speaker"):
        _fields["input_networks"] = dict(BOTH_WIRES)
    if _o not in ("lamp", "pump", "generic_on_off", "splitter", "programmable_speaker"):
        _fields["output_networks"] = dict(BOTH_WIRES)
SPEAKER_INSTRUMENTS = [["alarms", ["alarm-1", "alarm-2", "buzzer-1", "buzzer-2", "buzzer-3", "ring", "siren"]],
                       ["miscellaneous", ["achievement-unlocked", "alert-destroyed", "armor-insert", "cannot-build", "console-message"]],
                       ["drum-kit", ["kick-1", "kick-2", "snare-1", "snare-2", "hat-1", "clap", "cowbell"]],
                       ["piano", ["F3", "F#3", "G3", "G#3", "A3", "A#3", "B3", "C4", "C#4", "D4", "D#4", "E4"]]]
# Where their sounds lie in the player's install (`spks`), by the note's name (%s) or number (%d).
SPEAKER_FILES = ["base/sound/programmable-speaker/%s.ogg", "core/sound/%s.ogg", "base/sound/programmable-speaker/kit-%02d.ogg",
                 "base/sound/programmable-speaker/piano1-%02d.ogg"]
# Factorio's world controls (ui_actions.lua): Alt-mode icons once a second, the statistics.
ALT_INTERVAL = 60
# A combinator's operation -> its record's extra.op (circuits.lua), and how long a mine takes to arm (ticks).
COMBINATOR_OPS = {
    "arithmetic-combinator": {k: i + 1 for i, k in enumerate(("+", "-", "*", "/", "%", "^", "<<", ">>", "AND", "OR", "XOR"))},
    "decider-combinator": {"=": 1, ">": 2, "<": 3, "\u2260": 4, "!=": 4, "\u2265": 5, ">=": 5, "\u2264": 6, "<=": 6},
    "selector-combinator": {"most": 1, "least": 2, "count": 3, "random": 4, "stack-size": 5, "rocket-capacity": 6,
                            "quality-transfer": 7, "quality-filter": 7, "quality-select": 7, "time": 8},
}
MINE_TIMEOUT = 120
FAST_INSERTERS = {"inserter"}  # filter slots in the mock: the plain inserter has five, for the screen
STATS = {"item": [["iron-plate", 42.0, 11.5, 2520, 690], ["iron-gear-wheel", 6.0, 4.0, 360, 240], ["copper-plate", 30.0, 0.0, 1800, 0]],
         "fluid": [["water", 1200.0, 1200.0, 72000, 72000], ["steam", 1200.0, 1150.0, 72000, 69000]],
         "kill": [["small-biter", 0.5, 0.0, 12, 0]],
         "electric": [["steam-engine", 0.0, 540.0, 0, 32400], ["assembling-machine-1", 75.0, 0.0, 4500, 0], ["inserter", 13.2, 0.0, 792, 0]]}
STATS.update(mock_info.STATS_MORE)
# The logistic network around the starter roboport: what its chests are, how far it reaches from
# the roboport (a square, like a logistic area), how often `ln` and `rc` go out.
LOGISTIC_MODES = {"requester-chest": "requester", "storage-chest": "storage", **mock_machines.LOGISTIC_MODES}
LOGISTIC_REACH = 25.0
NETWORK_INTERVAL = 60
CARGO_INTERVAL = 10
# The train shuttling along the rail line (movers 700-702) between two stops, and how often
# `tr` is sent.
TRAIN_UNITS = (700, 701, 702)
TRAIN_SPEED = 0.15
TRAIN_INTERVAL = 30
# What a pipe connects to on a neighbouring tile (extra.pc: 1 north, 2 east, 4 south, 8 west).
PIPE_TARGETS = {"pipe", "boiler", "generator", "storage-tank", "pump", "offshore-pump"}
PIPE_SIDES = ((0, -1, 1), (1, 0, 2), (0, 1, 4), (-1, 0, 8))
# What items build when it isn't the entity of the same name, and which entities fast-replace
# each other.
PLACE_RESULT = {"rail": "straight-rail"}
FAST_GROUP = {"transport-belt": "belt", "fast-transport-belt": "belt", "underground-belt": "belt"}
# The mock's one blueprint: two belts running east into a chest. (entity, dx, dy, direction)
BLUEPRINT = [("transport-belt", -1, 0, 4), ("transport-belt", 0, 0, 4), ("wooden-chest", 1, 0, 0)]
UPGRADES = {"transport-belt": "fast-transport-belt"}
# Factorio's exchange strings ("0" + base64 of zlib JSON), as the mod's export_stack writes them.
PLANNER_ITEMS = {"blueprint": "blueprint", "blueprint_book": "blueprint-book",
                 "deconstruction_planner": "deconstruction-planner", "upgrade_planner": "upgrade-planner"}
PLANNER_KEYS = {v: k for k, v in PLANNER_ITEMS.items()}
BP_PART = 16000
GAME_VERSION = (2 << 48) | (1 << 32) | (23 << 16)


def bp_encode(record):
    return "0" + base64.b64encode(zlib.compress(json.dumps(record, separators=(",", ":")).encode(), 9)).decode()


def bp_decode(text):
    try:
        return json.loads(zlib.decompress(base64.b64decode(text.strip()[1:])))
    except (ValueError, zlib.error, TypeError):
        return {}


def bp_kind(record):
    return next((k for k in PLANNER_ITEMS if isinstance(record, dict) and isinstance(record.get(k), dict)), "")


def bp_entities(rows):
    return [{"entity_number": n + 1, "name": name, "position": {"x": x + 0.5, "y": y + 0.5}, "direction": d}
            for n, (name, x, y, d) in enumerate(rows)]


def default_planner(item):
    """What a planner in the mock's inventory holds until the client writes another string."""
    kind = PLANNER_KEYS[item]
    body = {"item": item, "version": GAME_VERSION}
    if kind == "blueprint":
        body.update(label="Belts into a chest", entities=bp_entities(BLUEPRINT),
                    icons=[{"signal": {"name": "transport-belt"}, "index": 1}])
    elif kind == "upgrade_planner":
        body["settings"] = {"mappers": [{"from": {"type": "entity", "name": "transport-belt"},
                                         "to": {"type": "entity", "name": "fast-transport-belt"}, "index": 0}]}
    elif kind == "deconstruction_planner":
        body["settings"] = {}
    elif kind == "blueprint_book":
        body["blueprints"] = []
    return {kind: body}


# The game's library tab ("game blueprints"): a blueprint and a book of two pages.
GAME_LIBRARY = [
    {"blueprint": {"item": "blueprint", "label": "Chest row", "version": GAME_VERSION,
                   "icons": [{"signal": {"name": "wooden-chest"}, "index": 1}],
                   "entities": bp_entities([("wooden-chest", 0, 0, 0), ("wooden-chest", 1, 0, 0), ("wooden-chest", 2, 0, 0)])}},
    {"blueprint_book": {"item": "blueprint-book", "label": "Belts", "version": GAME_VERSION, "active_index": 0, "blueprints": [
        {"index": 0, "blueprint": {"item": "blueprint", "label": "Belt line", "version": GAME_VERSION,
                                   "entities": bp_entities([("transport-belt", x, 0, 4) for x in range(4)])}},
        {"index": 1, "blueprint": {"item": "blueprint", "label": "Belt corner", "version": GAME_VERSION,
                                   "entities": bp_entities([("transport-belt", 0, 0, 4), ("transport-belt", 1, 0, 8),
                                                            ("transport-belt", 1, 1, 8)])}}]}},
]
STARTING_ITEMS = {
    "fast-transport-belt": 10, "rail": 20, "blueprint": 1, "deconstruction-planner": 1, "upgrade-planner": 1,
    "iron-plate": 60, "wood": 10, "stone": 20, "transport-belt": 50, "wooden-chest": 5,
    "stone-furnace": 5, "inserter": 10, "burner-mining-drill": 2, "small-electric-pole": 10,
    "assembling-machine-1": 2, "speed-module": 4, "productivity-module": 2,
    "stone-brick": 100, "concrete": 100, "hazard-concrete": 50, "landfill": 50, "underground-belt": 10, "pipe": 50,
    "pipe-to-ground": 10, "grenade": 10, "cliff-explosives": 5, "land-mine": 10, "rail-support": 5, "repair-pack": 20,
}
# The UI data: inventory slots, the quickbar, hand-recipe details, a small technology tree.
MAIN_SLOTS = 80
QUICKBAR_SIZE = 100
# Entity types Factorio 2.1.23 opens no window for (entity_ui.lua NO_WINDOW).
# A cargo bay opens its hub's window (open_screen), one on its own nothing.
NO_WINDOW = {"fluid-wagon", "lightning-attractor", "fusion-generator", "thruster", "cargo-bay"}
# Modules (`iuse` "m") and their category; `modreq` asks for them (F6).
MODULES = {"speed-module": "speed", "productivity-module": "productivity"}

SLOT_SIZES = {"chest": 16, "input": 4, "output": 4, "fuel": 1, "burnt": 1, "modules": 2, "cargo": 40, "trash": 10, "robots": 7, "repair": 7,
              "turret_ammo": 1, "trunk": 20, "car_ammo": 1, "rocket": 10}
BIG_STACKS = {"iron-plate", "copper-plate", "iron-gear-wheel", "transport-belt", "wood", "copper-cable"}
RECIPE_GROUPS = {"transport-belt": ("logistics", "b", "belt", "b"), "wooden-chest": ("logistics", "b", "storage", "a"),
                 "iron-chest": ("logistics", "b", "storage", "a"), "stone-furnace": ("production", "c", "smelting-machine", "c"),
                 "burner-mining-drill": ("production", "c", "extraction-machine", "d")}
SCIENCE = [["automation-science-pack", 1]]
TECHS = {  # name: (prerequisites, ingredients, unit count, seconds per unit)
    "automation": ([], SCIENCE, 10, 10), "logistics": ([], SCIENCE, 25, 15), "electronics": (["automation"], SCIENCE, 30, 15),
    "steel-processing": ([], SCIENCE, 50, 5),
    "logistics-2": (["logistics", "electronics"], SCIENCE + [["logistic-science-pack", 1]], 200, 30),
    "steam-power": ([], [], 1, 0), "mining-productivity-3": (["steel-processing"], SCIENCE + [["logistic-science-pack", 1]], 250, 60),
}
# A deeper piece of Factorio's tree (its real prerequisites), for the technology screen's layout.
GREEN = SCIENCE + [["logistic-science-pack", 1]]
TECHS.update({
    "logistic-science-pack": (["automation"], SCIENCE, 75, 5), "fast-inserter": (["automation"], SCIENCE, 30, 15),
    "automation-2": (["electronics", "steel-processing", "logistic-science-pack"], GREEN, 40, 15),
    "advanced-material-processing": (["steel-processing", "logistic-science-pack"], GREEN, 75, 30),
    "engine": (["steel-processing", "logistic-science-pack"], GREEN, 100, 15),
    "fluid-handling": (["automation-2", "engine"], GREEN, 50, 15),
    "oil-processing": (["fluid-handling"], GREEN, 100, 30),
    "railway": (["logistics-2", "engine"], GREEN, 75, 30),
    "automobilism": (["logistics-2", "engine"], GREEN, 100, 30),
    "physical-projectile-damage-1": (["military"], SCIENCE, 10, 30), "military": ([], SCIENCE, 10, 15),
})
# Extras of the 14-value `techs` record: [effects, level, max level (-1 infinite), trigger detail, saved progress, formula].
TECH_EXTRAS = {
    "automation": [[["unlock-recipe", "iron-gear-wheel", 0]], 1, 1, [], 0, ""],
    "steam-power": [[["unlock-recipe", "boiler", 0], ["unlock-recipe", "steam-engine", 0]], 1, 1, ["craft-item", "iron-plate", 50], 0, ""],
    "mining-productivity-3": [[["mining-drill-productivity-bonus", "", 0.1]], 3, -1, [], 250, "250*(L-2)"],
    "logistics": [[["unlock-recipe", "underground-belt", 0], ["unlock-recipe", "splitter", 0]], 1, 1, [], 400, ""],
}
# Technologies Factorio marks essential (the 15th value).
ESSENTIAL = {"automation", "electronics", "logistics-2"}
RESEARCH_TICKS = 600  # every mock technology takes 10 s
UI_INTERVAL = 30


def stack_size(item):
    return 100 if item in BIG_STACKS else 50


def fill_slots(contents, size):
    """An inventory's slots from its totals ({item: count}), stack by stack, for display."""
    slots = [0] * size
    i = 0
    for item, count in contents.items():
        while count > 0 and i < size:
            n = min(count, stack_size(item))
            # Spoiling items (Gleba) carry their freshness; the mock's are part spoiled.
            slots[i], count, i = ([item, n, "normal", 640] if item in SPOILING else [item, n]), count - n, i + 1
    return slots


ORE_PATCHES = [("iron-ore", 30, -25, 10), ("copper-ore", -35, 15, 9), ("coal", 12, 38, 8), ("stone", -22, -36, 6)]
# --belt-field: a block of full belts for watching the client draw thousands of items.
BELT_FIELD_ITEMS = ("iron-plate", "copper-plate", "iron-gear-wheel", "electronic-circuit", "iron-ore", "copper-ore",
                    "coal", "stone", "copper-cable", "steel-plate", "advanced-circuit", "plastic-bar", "sulfur",
                    "automation-science-pack", "logistic-science-pack", "processing-unit", "stone-brick", "wood",
                    "battery", "engine-unit", "firearm-magazine", "transport-belt", "inserter", "pipe")
# The character's gear (`eq`): power armour with a 10x10 grid, some equipment in it and some in
# the inventory. name: (width, height, max energy J, max shield, movement bonus)
EQUIPMENT = {
    "fission-reactor-equipment": (4, 4, 0, 0, 0.0), "energy-shield-mk2-equipment": (2, 2, 360000, 150, 0.0),
    "energy-shield-equipment": (2, 2, 120000, 50, 0.0), "battery-mk2-equipment": (1, 2, 100000000, 0, 0.0),
    "battery-equipment": (1, 2, 20000000, 0, 0.0), "exoskeleton-equipment": (2, 4, 400000, 0, 0.3),
    "night-vision-equipment": (2, 2, 120000, 0, 0.0), "personal-roboport-mk2-equipment": (2, 2, 35000000, 0, 0.0),
    "solar-panel-equipment": (1, 1, 0, 0, 0.0),
}
ARMOR = "power-armor-mk2"
# --fly: the mech flies (`me` fl, fh), at Factorio 2.1's measured height and rates (tiles, tiles a tick).
FLY = ""
FLY_HEIGHT = 1.03
FLY_UP = 1 / 32
FLY_DOWN = 3 / 64
FLY_CYCLE = 600  # ticks: on the ground, then up, hovering, down
FLY_GROUND = 180
GEAR_START = [("fission-reactor-equipment", 0, 0), ("energy-shield-mk2-equipment", 4, 0), ("energy-shield-mk2-equipment", 6, 0),
              ("battery-mk2-equipment", 8, 0), ("battery-mk2-equipment", 9, 0), ("exoskeleton-equipment", 0, 4),
              ("exoskeleton-equipment", 2, 4), ("night-vision-equipment", 4, 2), ("personal-roboport-mk2-equipment", 6, 2)]
GEAR_ITEMS = {"energy-shield-equipment": 2, "battery-equipment": 2, "solar-panel-equipment": 4}
VEHICLE_GRIDS = {601: (4, 4)}  # the parked car has a grid, like a car with equipment in 2.x
MOCK_PLAYERS = [  # [index, name, connected, r, g, b, character mover unit, surface, admin, afk ticks, tag, armour]
    [1, "Engineer", 1, 255, 160, 40, 900, "nauvis", 1, 0, "", "power-armor"],
    [2, "Away", 0, 90, 140, 255, 0, "nauvis", 0, 0, "afk", ""],
]
CHARACTER_RESPAWN_TICKS = 600  # Factorio character respawn_time: 10 s
ITEM_PROTOS = sorted({"iron-plate", "copper-plate", "iron-gear-wheel", "coal", "iron-ore", "copper-ore", "stone", "wood",
                      "yumako", "jellynut", "spoilage", "stone-brick", *STARTING_ITEMS, *MACHINE_RECIPES, *BELT_FIELD_ITEMS,
                      *EQUIPMENT, ARMOR, *mock_space.ITEMS, *mock_shots.GUNS, *(a for a, _, _ in mock_shots.GUNS.values()),
                      *mock_shots.CAPSULES})

# The map (`chart`, `tags`): chunks within MAP_START_RADIUS of the origin start charted, and the
# player charts MAP_CHART_RADIUS chunks (or the hello's `chr`) around itself every MAP_CHART_INTERVAL ticks. Entities are
# drawn in their prototype colour (the mod uses Factorio's map colours); movers aren't drawn.
MAP_START_RADIUS = 4
MAP_CHART_RADIUS = 2
MAP_CHART_INTERVAL = 120
MAP_CHUNKS_PER_TICK = 4
MAP_MAX_CHUNKS = 1024
MAP_RESOLUTIONS = (2, 4, 8, 16, 32)
MAP_GHOST = (145, 97, 145)
MAP_LAYERS = {"resource": 1, "tree": 2, "simple-entity": 2}
MAP_SKIP = {"character", "unit", "car", "locomotive", "cargo-wagon", "logistic-robot"}
LOD_CHUNKS_PER_TICK = 16
LOD_NAUVIS_RADIUS = 256
LOD_REGION = 16
LOD_VALID_RES = (2, 4, 8, 16, 32)
LOD_EXCLUDED = MAP_SKIP | {
    "corpse", "item-entity", "item-request-proxy", "spider-vehicle", "fluid-wagon", "artillery-wagon",
    "construction-robot", "combat-robot", "capture-robot", "spider-unit", "segmented-unit", "segment",
    "asteroid", "cargo-pod", "rocket-silo-rocket", "projectile", "beam", "explosion", "fire",
}
LOD_GLOW_STRONG = {"lamp", "reactor", "fusion-reactor", "rocket-silo", "lab", "beacon", "electric-turret"}
LOD_GLOW_SOFT = {
    "furnace", "burner-generator", "heating-tower", "boiler", "generator", "fusion-generator",
    "radar", "roboport", "accumulator", "lightning-attractor", "heat-exchanger",
}
LOD_NATURE = {"tree", "plant"}
LOD_LOW = {
    "resource", "transport-belt", "underground-belt", "splitter", "lane-splitter", "loader",
    "loader-1x1", "linked-belt", "straight-rail", "half-diagonal-rail", "curved-rail-a",
    "curved-rail-b", "legacy-straight-rail", "legacy-curved-rail", "elevated-straight-rail",
    "elevated-half-diagonal-rail", "elevated-curved-rail-a", "elevated-curved-rail-b",
    "rail-ramp", "rail-support",
}
LOD_BUILDING = {
    "assembling-machine", "furnace", "mining-drill", "lab", "boiler", "generator", "reactor",
    "fusion-reactor", "fusion-generator", "accumulator", "radar", "roboport", "rocket-silo",
    "beacon", "ammo-turret", "electric-turret", "fluid-turret", "artillery-turret", "wall",
    "gate", "container", "logistic-container", "storage-tank", "pump", "offshore-pump",
    "pipe", "pipe-to-ground", "heat-pipe", "heat-exchanger", "lamp", "electric-pole",
    "train-stop", "rail-signal", "rail-chain-signal", "inserter", "arithmetic-combinator",
    "decider-combinator", "selector-combinator", "constant-combinator", "power-switch",
    "programmable-speaker", "display-panel", "cargo-bay", "cargo-landing-pad",
    "space-platform-hub", "asteroid-collector", "thruster", "agricultural-tower",
    "lightning-attractor", "heating-tower", "burner-generator", "unit-spawner",
}
EID = {p[0]: i + 1 for i, p in enumerate(ENTITY_PROTOS)}
mock_creature_showcase.EID.update(EID)
mock_enemy_showcase.EID.update(EID)
# `eprops`, as Factorio 2.1.23 sends them: reaches, and the overlays drawn on hover and while placing.
EPROPS = [
    [EID["underground-belt"], 5, 0, 0], [EID["small-electric-pole"], 0, 7.5, 2.5, {"cw": 7.5}],
    [EID["big-electric-pole"], 0, 32, 2, {"cw": 32}], [EID["pipe-to-ground"], 10, 0, 0],
    [EID["inserter"], 0, 0, 0, {"ip": [0, -1], "id": [0, 1.2], "cw": 9}],
    [EID["burner-inserter"], 0, 0, 0, {"ip": [0, -1], "id": [0, 1.2]}],
    [EID["roboport"], 0, 0, 0, {"lr": 25, "cr": 55}],
    [EID["mock-plane-flying"], 0, 0, 0, {"air": [0.4, 1.6, 0, EID["mock-plane"]]}],
    [EID["beacon"], 0, 0, 3, {}],  # its supply_area_distance
    [EID["electric-mining-drill"], 0, 0, 0, {"mr": 2.49, "vp": [0, -1.85],
                                             "fb": [[-1, 0, 12, "b"], [1, 0, 4, "b"], [0, 1, 8, "b"]], "fo": 1}],
    [EID["burner-mining-drill"], 0, 0, 0, {"mr": 0.99, "vp": [-0.35, -1.3]}],
    [EID["assembling-machine-2"], 0, 0, 0, {"fb": [[0, -1, 0, "i"], [0, 1, 8, "o"]], "fo": 1}],
    [EID["boiler"], 0, 0, 0, {"fb": [[-1, 0.5, 12, "b"], [1, 0.5, 4, "b"], [0, -0.5, 0, "o"]]}],
    [EID["steam-engine"], 0, 0, 0, {"fb": [[0, 2, 8, "b"], [0, -2, 0, "b"]]}],
    # A storage tank's pipeline joins (`fj`, N9's marks; no arrows), as 2.1's four connections.
    *([[EID["storage-tank"], 0, 0, 0, {"fj": [[-1, -1, 0, "b"], [1, 1, 4, "b"], [1, 1, 8, "b"], [-1, -1, 12, "b"]]}]]
      if "storage-tank" in EID else []),
    # Circuit wire reach (get_max_circuit_wire_distance) of what can take a circuit wire.
    *[[EID[n], 0, 0, 0, {"cw": 9}] for n in ("constant-combinator", "arithmetic-combinator", "decider-combinator",
                                             "selector-combinator", "small-lamp", "programmable-speaker", "display-panel",
                                             "pump", "transport-belt", "wooden-chest", "iron-chest", "gun-turret",
                                             "assembling-machine-1", "train-stop", "stone-wall")],
    [EID["power-switch"], 0, 0, 0, {"cw": 9, "ww": 10}],
    # Heat connections (`hc`), as 2.1's heat pipe and heating tower.
    *([[EID["heat-pipe"], 0, 0, 0, {"hc": [[0, 0, 0], [0, 0, 4], [0, 0, 8], [0, 0, 12]]}]] if "heat-pipe" in EID else []),
    *([[EID["heating-tower"], 0, 0, 0, {"hc": [[0, -1, 0], [1, 0, 4], [0, 1, 8], [-1, 0, 12]]}]] if "heating-tower" in EID else []),
    # Their own mining sounds (`ms`, J11), as 2.1's rocks and stone patch have them.
    *[[EID[n], 0, 0, 0, {"ms": "core/sound/axe-mining-stone"}] for n in ("big-rock", "huge-rock", "big-volcanic-rock", "stone")],
    # An offshore pump's tile rules (`tb`, as 2.1's prototype), when the mock has one.
    *([[EID["offshore-pump"], 0, 0, 0, {"tb": [[-0.4, -0.4, 0.4, 0.4, "g", "w"], [-1, -2, 1, -1, "w", ""]]}]]
      if "offshore-pump" in EID else []),
]


def _overlay(name):
    """The overlay dict of an EPROPS entry, made if it has none."""
    for rec in EPROPS:
        if rec[0] == EID[name] and len(rec) == 5:
            return rec[4]
    rec = [EID[name], 0, 0, 0, {}]
    EPROPS.append(rec)
    return rec[4]


# L8: what each drill mines and that it needs a resource under it, each ore's category (`rk`, `rr`), as 2.1 sends them.
for _n in ("electric-mining-drill", "burner-mining-drill"):
    _overlay(_n).update(rk=["basic-solid"], rr=1)
for _n in ("iron-ore", "copper-ore", "coal", "stone"):
    _overlay(_n)["rk"] = "basic-solid"
# B2: turrets' range, min range and turn range (`tr`, `tmr`, `ttr`), for the build cursor's range rings, as 2.1 has them.
for _n, _w in mock_turrets.WEAPONS.items():
    if _n in EID and isinstance(_w, tuple):
        _o = _overlay(_n)
        _o["tr"] = _w[0]
        if _w[1]:
            _o["tmr"] = _w[1]
        if _w[5] is not None and 0 < _w[5] < 1:
            _o["ttr"] = round(_w[5], 4)
_overlay("logistic-robot").update(spd=0.05, low=0.2, epm=5000, ept=50)
_overlay("construction-robot").update(spd=0.06, low=0.2, epm=5000, ept=50)


def alt_sequence(kind, width, shift=(0, 0.7), scale=0.5, per_row=None, rows=None, sep=1.1, lift=-0.1):
    """An `isq` row (alt_mode.lua's sequences): Factorio's IconSequencePositioning defaults where 2.1 sets none."""
    return [kind, shift[0], shift[1], scale, per_row or max(1, int(width / 0.75 + 1e-6)),
            rows or max(1, int(width / 1.5 + 1e-6)), sep, lift]


# Where Alt-mode draws an entity's icon and the rows of its modules and a lab's packs (K1, K2: eprops `ids`
# and `isq`), as 2.1's prototypes (with Space Age's lab) have them. The mock's assembling-machine-1 has module
# slots, unlike Factorio's.
ALT_LAYOUT = {
    "assembling-machine-1": ([0, -0.3, 1], [alt_sequence("m", 3)]),
    "assembling-machine-2": ([0, -0.3, 1], [alt_sequence("m", 3)]),
    "assembling-machine-3": ([0, -0.3, 1], [alt_sequence("m", 3)]),
    "chemical-plant": ([0, -0.3, 1], [alt_sequence("m", 3)]),
    "electric-furnace": ([0, -0.1, 1], [alt_sequence("m", 3, (0, 0.8))]),
    "electric-mining-drill": (None, [alt_sequence("m", 3)]),
    "pumpjack": (None, [alt_sequence("m", 3)]),
    "oil-refinery": ([0, -0.3, 2], [alt_sequence("m", 5, (0, 1.25))]),
    "lab": (None, [alt_sequence("m", 3, (0, 0.9)), alt_sequence("l", 3, (0, 0), per_row=6, sep=0.909)]),
    "beacon": (None, [alt_sequence("m", 3, (0, 0), per_row=2, lift=-0.3)]),
    # K1's leftover: an ammo turret's ammo and a locomotive's fuel (2.1's gun turret and locomotive list them).
    "gun-turret": (None, [alt_sequence("a", 2, (0, -0.25))]),
    "locomotive": (None, [alt_sequence("f", 2, (0, 0.3), per_row=3, rows=4)]),
    # A cargo wagon's most-stacked kinds in one row along it (alt_mode.lua's stock_sequences "c").
    "cargo-wagon": (None, [alt_sequence("c", 2, (0, 0), per_row=4, rows=1)]),
    "stone-furnace": ([0, -0.1, 0.66], None),
    "steel-furnace": ([0, -0.1, 0.66], None),
    "inserter": ([0, 0, 0.5], None),
    "burner-inserter": ([0, 0, 0.5], None),
    "fast-inserter": ([0, 0, 0.5], None),
    "wooden-chest": ([0, 0, 0.7], None),
    "iron-chest": ([0, 0, 0.7], None),
    "steel-chest": ([0, 0, 0.7], None),
}
for _name, (_ids, _isq) in ALT_LAYOUT.items():
    if _name not in EID:
        continue
    _row = next((r for r in EPROPS if r[0] == EID[_name]), None)
    if _row is None:
        _row = [EID[_name], 0, 0, 0]
        EPROPS.append(_row)
    if len(_row) == 4:
        _row.append({})
    if _ids:
        _row[4]["ids"] = _ids
    if _isq:
        _row[4]["isq"] = _isq
# K13: a stone wall's own repair sound (`rsd`), its hammering, as 2.1's prototype has it.
next(r for r in EPROPS if r[0] == EID["stone-wall"])[4]["rsd"] = "base/sound/manual-repair-simple"
# v032-open-sounds: entities' window sounds (`os`, `cs`: [prefix, volume x 100]) as 2.1's prototypes have
# them; one without (here the burner inserter) plays the UtilitySounds machine_gui_* (`ou`), a ghost the
# entity-ghost's own (`og`).
OPEN_SOUNDS = {
    "assembling-machine-1": (["base/sound/machine-open", 50], ["base/sound/machine-close", 29]),
    "stone-furnace": (["base/sound/machine-open", 50], ["base/sound/machine-close", 29]),
    "wooden-chest": (["base/sound/wooden-chest-open", 60], ["base/sound/wooden-chest-close", 60]),
    "iron-chest": (["base/sound/metallic-chest-open", 43], ["base/sound/metallic-chest-close", 30]),
    "inserter": (["base/sound/open-close/inserter-open", 60], ["base/sound/open-close/inserter-close", 50]),
    "transport-belt": (["base/sound/open-close/transport-belt-open", 70], ["base/sound/open-close/transport-belt-close", 60]),
}
for _name, (_o, _c) in OPEN_SOUNDS.items():
    _row = next((r for r in EPROPS if r[0] == EID[_name]), None)
    if _row is None:
        _row = [EID[_name], 0, 0, 0]
        EPROPS.append(_row)
    if len(_row) == 4:
        _row.append({})
    _row[4]["os"], _row[4]["cs"] = _o, _c
GUI_SOUNDS = [["core/sound/machine-gui-open", 50], ["core/sound/machine-gui-close", 29]]
# v032-snd-w3: entities' own build / mined / rotated sounds (`bd`, `md`, `rd`) and a vehicle's engine start,
# stop, no fuel, brakes and brake speed x 1000 (`vs`), as 2.1's prototypes have them; on the message the
# entity-ghost's build sounds by size (`gb`), UtilityConstants' thresholds (`ua`, `ba`), tiles' build sounds by
# size and mined sound (`tsd`) and raw fish's eat sound (`cu`).
WORLD_SOUNDS = {
    "tree-01": {"md": ["base/sound/particles/tree-mined", 40]},
    "tree-02": {"md": ["base/sound/particles/tree-mined", 40]},
    "stone-furnace": {"md": ["base/sound/deconstruct-bricks", 80]},
    "car": {"vs": [["base/sound/car-engine-start", 67], ["base/sound/car-engine-stop", 67],
                   ["base/sound/fight/car-no-fuel", 60], ["base/sound/car-breaks", 20], 150]},
}
for _name, _x in WORLD_SOUNDS.items():
    if _name not in EID:
        continue
    _row = next((r for r in EPROPS if r[0] == EID[_name]), None)
    if _row is None:
        _row = [EID[_name], 0, 0, 0]
        EPROPS.append(_row)
    if len(_row) == 4:
        _row.append({})
    _row[4].update(_x)
GHOST_BUILD = [["core/sound/build-ghost-small", 60], ["core/sound/build-ghost-medium", 70],
               ["core/sound/build-ghost-large", 70], ["core/sound/build-ghost-large", 70]]
AREA_SIZES = [1.5, 6.5, 15, 26]
BLUEPRINT_AREA_SIZES = [50, 200, 400]
EAT_SOUNDS = {"raw-fish": ["base/sound/eat", 60]}
GHOST_SOUNDS = [["base/sound/open-close/ghost-entity-open", 70], ["base/sound/open-close/ghost-entity-close", 70]]
ETYPE = {p[0]: p[1] for p in ENTITY_PROTOS}
ESIZE = {p[0]: (p[2], p[3]) for p in ENTITY_PROTOS}
TID = {p[0]: i + 1 for i, p in enumerate(TILE_PROTOS)}
TILE_NAMES = {v: k for k, v in TID.items()}
# A deconstruction planner's settings key for the depleted-drill filter (depleted_drills.lua, QOL U2).
DEPLETED_KEY = "zenith_depleted_drills"
# v032-snd-w3: tiles' [id, build small, medium, large, mined] (`eprops` `tsd`), as 2.1's tile-sounds.lua.
_CONCRETE = [["core/sound/building-concrete-small", 100], ["core/sound/building-concrete-medium", 80],
             ["core/sound/building-concrete-large", 50]]
TILE_SOUNDS = [[TID[name], *_CONCRETE, ["base/sound/deconstruct-bricks", 80]]
               for name in ("stone-path", "concrete", "hazard-concrete-left", "hazard-concrete-right")]
TILE_SOUNDS.append([TID["landfill"], ["core/sound/landfill-small", 100], ["core/sound/landfill-medium", 80],
                    ["core/sound/landfill-large", 50], 0])

# eprops-split: how many parts the mock splits `eprops` into (the bridge splits by bytes, 30,000 a part).
EPROPS_PARTS = 2


# A big copy's `clip` in parts of about this many bytes, as the bridge's (ui_actions.lua CLIP_PART_BYTES).
CLIP_PART_BYTES = 20000


def clip_number(q):
    return q if isinstance(q, int) and not isinstance(q, bool) and 0 < q <= 0x7fffffff else 0


def clip_parts(rows):
    """A copy's entities split as the bridge splits them, at least one part."""
    parts, size = [[]], 0
    for row in rows:
        b = len(json.dumps(row, separators=(",", ":"))) + 1
        if size and size + b > CLIP_PART_BYTES:
            parts.append([])
            size = 0
        parts[-1].append(row)
        size += b
    return parts


def eprops_messages(parts=EPROPS_PARTS):
    """`eprops` as the bridge sends it: `part`/`parts`, each a slice of `l`, the tables on part 1 only."""
    parts = max(1, min(parts, len(EPROPS)))
    size = math.ceil(len(EPROPS) / parts)
    out = []
    for i in range(parts):
        msg = {"t": "eprops", "part": i + 1, "parts": parts, "l": EPROPS[i * size:(i + 1) * size]}
        if i == 0:
            msg.update({"ou": GUI_SOUNDS, "og": GHOST_SOUNDS, "gb": GHOST_BUILD, "ua": AREA_SIZES,
                        "ba": BLUEPRINT_AREA_SIZES, "tsd": TILE_SOUNDS, "cu": EAT_SOUNDS})
        out.append(msg)
    return out


# Nauvis decoratives the mock scatters on grass and dirt (sent only to clients with `dc`).
DECORATIVE_PROTOS = ["green-carpet-grass", "green-hairy-grass", "green-small-grass", "brown-asterisk",
                     "red-asterisk", "green-bush-mini", "small-rock", "tiny-rock"]
DID = {name: i + 1 for i, name in enumerate(DECORATIVE_PROTOS)}
FID = {p[0]: i + 1 for i, p in enumerate(FLUID_PROTOS)}
IID = {name: i + 1 for i, name in enumerate(ITEM_PROTOS)}
# `steps` (step 5 task 3a): the steps' sounds as the bridge's data stage lists them from Factorio 2.1's own
# prototypes (vanilla with Space Age), for the mock's tiles, rails, ores and decoratives: [prefix, volume x 100,
# variations]. Water, deep water, lava and the ammoniacal ocean have no walking sound (0: silent).
STEP_SOUND_LIST = [
    ["base/sound/walking/grass", 80, 10], ["base/sound/walking/sand", 80, 9], ["base/sound/walking/concrete", 50, 11],
    ["space-age/sound/walking/soft-sand", 100, 10], ["space-age/sound/walking/rocky-stone", 80, 10],
    ["base/sound/walking/resources/oil", 100, 7], ["base/sound/walking/shallow-water", 100, 7],
    ["space-age/sound/walking/semi-wet-rock", 70, 10], ["space-age/sound/walking/icy-snow", 80, 10],
    ["space-age/sound/walking/smooth-ice", 80, 9], ["base/sound/walking/dirt-1", 80, 10],
    ["base/sound/walking/resources/ore", 70, 10], ["base/sound/walking/rails/rails", 60, 12],
    ["base/sound/walking/decorative-grass", 20, 10],
    ["base/sound/walking/decorative-grass", 30, 10], ["base/sound/walking/plant/plant", 40, 5],
    ["base/sound/walking/pebble/stones", 60, 9], ["core/sound/walking/transport-belt", 60, 9],
    ["core/sound/walking/heat-pipe", 70, 5],
    ["base/sound/nightvision-on", 50, 1], ["base/sound/nightvision-off", 50, 1],
    ["base/sound/gate-open", 55, 5], ["base/sound/gate-close", 55, 5], ["base/sound/creatures/biter-call", 57, 5],
    ["base/sound/creatures/biter-death", 50, 5], ["base/sound/roboport-door", 30, 1], ["base/sound/roboport-door-close", 20, 1],
    ["base/sound/robot-repair", 60, 6], ["base/sound/flying-robot", 48, 5], ["base/sound/train-tie", 40, 6],
]
STEP_TILES = {"grass-1": 1, "grass-2": 1, "dirt-1": 2, "sand-1": 2, "water": 0, "deepwater": 0, "stone-path": 3, "concrete": 3,
              "space-platform-foundation": 3, "empty-space": 0, "volcanic-ash-flats": 4, "lava": 0, "lava-hot": 0,
              "fulgoran-rock": 5, "oil-ocean-shallow": 6, "wetland-yumako": 7, "lowland-olive-blubber": 8, "snow-flat": 9,
              "ice-smooth": 10, "ammoniacal-ocean": 0, "hazard-concrete-left": 3, "hazard-concrete-right": 3, "landfill": 11}
STEP_ENTITIES = {"iron-ore": 12, "copper-ore": 12, "coal": 12, "stone": 12, "straight-rail": 13, "curved-rail-a": 13,
                 "curved-rail-b": 13}
STEP_DECORATIVES = {"green-carpet-grass": 14, "green-hairy-grass": 15, "green-small-grass": 14, "brown-asterisk": 16,
                    "red-asterisk": 1, "green-bush-mini": 16, "small-rock": 17, "tiny-rock": 17}
# Event sounds by prototype (`xl`), as the bridge lists them; every kind's codes are in docs/PROTOCOL.md.
STEP_EVENTS = {"gate": ["cl", 23, "op", 22], "small-biter": ["dy", 25, "wm", 2, "wp", 1389, "ws", 24],
               "roboport": ["cl", 27, "op", 26], "construction-robot": ["rp", 28, "wm", 20, "wp", 1667, "ws", 29],
               "logistic-robot": ["wm", 20, "wp", 1667, "ws", 29], "locomotive": ["ti", 30], "cargo-wagon": ["ti", 30]}
# Smoke as the bridge's data stage lists it (smoke_data.lua `smk`): the burners' and the steam engine's of Factorio
# 2.1.28, and an oil field's standing effect if the mock has one.
SMK_TRIVIAL = [[600, 0, 600, 600, 200, 1000, 400, 400, 400, 400, 1, 995, 1, 0], [600, 0, 600, 600, 200, 1000, 500, 500, 500, 300, 1, 995, 1, 0]]


def _smk_source(smoke, frequency, places, deviation=0, speed=8000):
    """One source: the same place in every direction (a pair), or one each for north, east, south and west."""
    at = list(places) * (8 // len(places))
    return [smoke, frequency, *at, deviation, deviation, 0, speed, 0, 965]


SMK_SOURCES = {"stone-furnace": _smk_source(1, 5000, (0, -800), 100), "steel-furnace": _smk_source(1, 10000, (700, -1200)),
               "burner-mining-drill": _smk_source(1, 3000, (0, 0), 100, 0),
               "burner-inserter": _smk_source(1, 9000, (0, 0), 100, 0),
               "boiler": _smk_source(1, 15000, (-1188, -1484, 625, -2188, 1203, -1000, -594, -266), 0, 0),
               "steam-engine": _smk_source(2, 313, (900, 0, -2000, -2000))}
SMK = {"part": 1, "parts": 1,
       "an": [["base/graphics/entity/smoke/smoke.png", 152, 120, 60, 5, 250, 1000, -531, -438, 1000, 1000, 1000, 1000, 0, 0, 0],
              ["base/graphics/entity/crude-oil/oil-smoke-outer.png", 90, 188, 47, 16, 300, 1500, -62, -4000, 60, 60, 60, 200, 0, 0, 0]],
       "sm": SMK_TRIVIAL, "vs": [{"a": [[2]]}],
       "e": [[EID[n], [s]] for n, s in SMK_SOURCES.items() if n in EID],
       "wp": [[EID[n]] for n in ("chemical-plant",) if n in EID],
       "v": [[EID[n], [[1]], 1] for n in ("crude-oil",) if n in EID], "dv": []}

STEPS = {"part": 1, "parts": 1, "s": STEP_SOUND_LIST, "u": [18, 19], "nv": [20, 21],
         "tl": [[TID[n], i] for n, i in STEP_TILES.items()],
         "el": [[EID[n], i] for n, i in STEP_ENTITIES.items() if n in EID],
         "dl": [[DID[n], i] for n, i in STEP_DECORATIVES.items()],
         "xl": [[EID[n]] + codes for n, codes in STEP_EVENTS.items() if n in EID],
         # A machine's accents, trees' and water's own sounds round the player (sounds of the list above).
         "ac": [[EID[n], 32, 500, 8, 30, 0] for n in ("assembling-machine-1",) if n in EID],
         "ap": [[EID[n], 24, 75, 4, 30, 100, 100, 0] for n in ("tree-01",) if n in EID],
         "at": [[TID[n], 24, 100, 20, 80, 50, 50, 0] for n in ("water",) if n in TID]}



def angle_step(walk):
    """The 8-way direction for this tick of a walk at an angle ([dir, until, thousandths, err]), as
    puppet.lua's angle_step: whichever neighbour brings the sideways drift back towards the line."""
    turn = walk[2] / 1000 * 8
    lo = math.floor(turn) % 8
    hi = (lo + 1) % 8
    rad = walk[2] / 1000 * 2 * math.pi
    slo, shi = (math.sin(e / 8 * 2 * math.pi - rad) for e in (lo, hi))
    pick, step = (hi, shi) if abs(walk[3] + shi) < abs(walk[3] + slo) else (lo, slo)
    walk[3] += step
    return pick * 2

def fixed(v):
    return int(math.floor(v * 256 + 0.5))


def square_chunks(msg):
    """A square `sub` (`o`, `r`, `w`: per row [cy, x, count, ...]) as the mod reads it
    (world.lua subscribe_square): the chunks within r of o, nearest o first, then row by row."""
    o, r, w = msg.get("o"), msg.get("r"), msg.get("w")
    if not (isinstance(o, list) and len(o) >= 2 and isinstance(r, (int, float)) and isinstance(w, list)):
        return []
    ox, oy, r = int(o[0]), int(o[1]), max(0, min(50, int(r)))
    got = set()
    for row in w:
        if not (isinstance(row, list) and row and isinstance(row[0], (int, float))) or abs(int(row[0]) - oy) > r:
            continue
        cy = int(row[0])
        for i in range(1, len(row) - 1, 2):
            if isinstance(row[i], (int, float)) and isinstance(row[i + 1], (int, float)) and row[i + 1] >= 1:
                for cx in range(max(int(row[i]), ox - r), min(int(row[i]) + int(min(row[i + 1], 2 * r + 1)), ox + r + 1)):
                    got.add((cx, cy))
    return sorted(got, key=lambda c: ((c[0] - ox) ** 2 + (c[1] - oy) ** 2, c[1], c[0]))


def hash01(x, y, salt):
    h = (x * 374761393 + y * 668265263 + salt * 2147483647) & 0xFFFFFFFF
    h = ((h ^ (h >> 13)) * 1274126177) & 0xFFFFFFFF
    return (h ^ (h >> 16)) / 0xFFFFFFFF


def noise(x, y, scale, salt):
    """Smooth value noise in 0..1."""
    fx, fy = x / scale, y / scale
    x0, y0 = math.floor(fx), math.floor(fy)
    tx, ty = fx - x0, fy - y0
    tx, ty = tx * tx * (3 - 2 * tx), ty * ty * (3 - 2 * ty)
    a, b = hash01(x0, y0, salt), hash01(x0 + 1, y0, salt)
    c, d = hash01(x0, y0 + 1, salt), hash01(x0 + 1, y0 + 1, salt)
    return (a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + d * tx) * ty


class Entity:
    def __init__(self, unit, name, x, y, direction=0, extra=None):
        self.unit, self.name, self.x, self.y, self.dir = unit, name, x, y, direction
        self.extra = extra or {}

    @property
    def type(self):
        return ETYPE[self.name]

    def key(self):
        return self.unit if self.unit else (EID[self.name], fixed(self.x), fixed(self.y))

    tv = False  # (the client's hello said `tv`)
    sick = {}  # tile -> leaves lost + 16 * greyed, for trees that changed since (Mock.trees_change)

    def record(self):
        rec = [self.unit, EID[self.name], fixed(self.x), fixed(self.y), self.dir]
        if Entity.tv and self.name.startswith("tree-"):
            # A tree's look (tree_looks.lua): any picture and colour, one in ten sick, one in a hundred bare.
            tx, ty = math.floor(self.x), math.floor(self.y)
            sick = hash01(tx, ty, 21)
            gone, grey = (15, 0) if sick < 0.01 else (5 * int(1 + 3 * hash01(tx, ty, 22)), 5) if sick < 0.1 else (0, 0)
            state = Entity.sick.get((tx, ty), min(gone, 15) | grey << 4)
            rec.append({**self.extra, "tv": int(10 * hash01(tx, ty, 23)) | int(7 * hash01(tx, ty, 24)) << 5 | state << 13})
        elif self.extra:
            rec.append(self.extra)
        return rec

    def box(self):
        w, h = ESIZE[self.name]
        if self.dir in (4, 12):
            w, h = h, w
        return self.x - w / 2, self.y - h / 2, self.x + w / 2, self.y + h / 2


def darkness_at(daytime):
    """Factorio's default day: light until dusk (0.25), dark from evening (0.45) to morning
    (0.55), light again from dawn (0.75). Full night is 0.85 dark."""
    if daytime <= 0.25 or daytime >= 0.75:
        return 0.0
    if daytime < 0.45:
        return 0.85 * (daytime - 0.25) / 0.2
    if daytime <= 0.55:
        return 0.85
    return 0.85 * (0.75 - daytime) / 0.2


class MockGame(mock_info.InfoMixin):
    travel_locked = False  # travelling to platforms isn't researched (the silo's `rk` tl): for tests to set
    conditions_ignored = False  # Factorio checks no conditions on this surface (`planet` ic): for tests to set
    # The commands a client of the relay never has (console.lua ADMIN; hello `rl`).
    ADMIN_COMMANDS = ("kick", "ban", "unban", "mute", "unmute", "promote", "demote")

    def __init__(self, seed, drop, day_length=25000, start=(-3.0, 0.5)):
        self.beacon_slots = {}  # unit -> the modules in its two slots, where `mst` says them apart from `machines`
        self.lanes = {}  # belt lanes a bl client holds: key -> [items, settled] (send_belt_lanes)
        self.seed, self.drop, self.day_length = seed, drop, day_length
        # /f3d-debug (console.lua): the time of day moved by, frozen at, the game's speed and pause.
        self.day_offset, self.day_frozen, self.speed, self.paused = 0.0, None, 1.0, False
        self.hold = None  # /f3d-debug hold: [the speed before, the tick it ends by itself]
        self.rng = random.Random(seed)
        self.tick = 0
        self.next_unit = 1000
        self.client = None  # {"addr", "sid", "last_seen"}
        self.rseq = 0
        self.dg_n = 0
        self.ie_events = []
        self.ie_last_sync = {}
        self.ie_prev_p = {}
        self.ie_last_hb = -100
        self.outbox = []
        self.nack_ring = [None] * protocol.NACK_RING_SIZE
        self.batches = {}  # client address -> [datagrams waiting to be joined, bytes] (send_raw)
        self.subs, self.queue, self.kept_queue = {}, [], []
        self.focus = (0.0, 0.0, 48.0)
        self.pip = None  # focus pa (Q28): (x, y, r) tiles, the second small view's square, or None
        self.live_ir = None  # focus ir: the live inserter radius the client's view wants (None: none sent)
        self.remote_view = False  # focus rv = 1: movers only where radars or the character see
        self.generated = set()
        self.entities = {}  # key -> Entity
        self.by_chunk = {}  # (cx, cy) -> set of keys
        self.tile_overrides = {}
        self.lod_revs = {}
        self.working = {}
        self.mst_sent = {}
        # K10: lamps showing a colour (unit -> colours it goes through, a step every 300 ticks), and what the
        # client was last told of each (st's lc). K13: buildings started damaged, unit -> health.
        self.lamp_colors, self.lamp_sent = {}, {}
        # K20: lamps set to Always on from the start (until set_lamp says otherwise), and what the client was
        # last told of each lamp (st's ao).
        self.always_on_lamps, self.lamp_ao_sent = set(), {}
        self.building_hp = {}
        self.always_working = False  # review.py: machines never stop, to watch their animation
        self.player = {"x": float(start[0]), "y": float(start[1]), "dir": 8, "walk": None, "mining": None, "mine_at": None,
                       "inventory": dict(STARTING_ITEMS), "craft": [], "unit": self._unit(), "pickup": None,
                       "hp": float(CHARACTER_HEALTH), "guns": [["pistol", "firearm-magazine", 10], ["", "", 0], ["", "", 0]],
                       "sel": 0, "rounds": ROUNDS_PER_MAGAZINE, "shoot": None, "fired": -1000,
                       "vehicle": None, "drive": None, "remote_drive": 0}
        self.guns_sig = None
        self.inv_sig = None
        self.layout = [None] * MAIN_SLOTS  # the main inventory's slots as the client arranged them
        self.pay_slot = 0  # L7: the slot (1-based) the client's hand held the last item spent from (`hs`)
        self.slots_sig = self.craftable_sig = None
        self.quickbar = {"page": 1, "sel": 0, "items": [""] * QUICKBAR_SIZE}
        self.researched, self.research, self.research_queue, self.research_progress = {"automation"}, None, [], 0
        self.disco_science = None  # tests: rs's `ds`, a world with the mod Disco Science
        self.tech_levels = {}  # an infinite technology -> the level being researched, once one is done
        self.research_saved = {}  # a technology moved off the front of the queue -> the ticks done of it
        self.queue_sent = False
        self.queue_empty_tick = None  # when the empty queue was last sent (it goes again every 5 s, as the mod)
        self.machines = {}  # unit -> {"recipe", "progress", "inv": {role: {item: count}}}, made on first open
        self.screen = None  # {"unit", "sent", "due"} while the client has a machine screen open
        self.movers = self._make_movers()
        mock_vehicles.machines(self)
        self.belt = []  # the starter base's belt, north to south
        self.belt_field = []  # --belt-field: columns of belts, each north to south
        self.belts_off = []  # --belts-off: belts the circuit network switches off and on every 5 s
        self.belts_empty = 0  # --belts-off: this many of the field's columns carry nothing
        self.belt_field_rect = None  # (x0, y0, x1, y1) kept clear of trees, with a margin
        self.inserters = []  # (entity, item it carries)
        self.wired = {}  # combinator unit -> the constant combinator feeding it (red)
        self.arming = {}  # key of a land mine just built -> the tick it is armed (its record's extra.lm)
        # The character's logistic requests (`clog`): its sections (space.lua's form) and the force's groups.
        self.char_logistics = {"on": 1, "trash": 0, "sec": [{"i": 1, "g": "", "on": 1, "m": 1, "man": 1, "f": []}],
                               "lgs": ["Main", "Mall"]}
        self.char_color = [255, 161, 66]  # Factorio's default player colour (`ccol`)
        self.roboport = self.storage_chest = None
        self.train = {"id": 1, "manual": False, "current": 1, "east": True,
                      "records": [{"station": "East", "wait_conditions": [{"type": "time", "compare_type": "or", "ticks": 300}]},
                                  {"station": "West", "wait_conditions": [{"type": "time", "compare_type": "or", "ticks": 300}]}]}
        # The force's interrupts in its other trains (`tr.ints`): interrupts are the force's, one per
        # name, so one added by name comes as it is here and a change made in the train is made here too.
        self.force_interrupts = {"Unload anything": {
            "name": "Unload anything", "inside_interrupt": False,
            "conditions": [{"type": "item_count", "compare_type": "and", "condition": {
                "first_signal": {"type": "virtual", "name": "signal-item-parameter"}, "comparator": ">", "constant": 0}}],
            "targets": [{"station": "[virtual-signal=signal-item-parameter] Unload", "wait_conditions": [
                {"type": "empty", "compare_type": "and"}]}]}}
        self.charted = {(cx, cy) for cx in range(-MAP_START_RADIUS, MAP_START_RADIUS + 1)
                        for cy in range(-MAP_START_RADIUS, MAP_START_RADIUS + 1)}
        self.map_queue, self.map_res, self.map_have = [], 4, {}
        self.lod_revs = {}
        self.lod_queue, self.lod_res, self.lod_si = [], 8, None
        self.work_budget = WORK_BUDGET  # units a tick (budget.lua); the mock only reports it in `wb`
        self.photo_until = None  # photo mode (`photo`) lapses at this tick
        self.gov_pressure = None  # --gov-pressure N: `wb` carries gv for a client reporting h 1
        # --mux: a client that said `mux` (the relay's one UDP socket, docs/PROTOCOL.md "The relay's mux socket") gets
        # its datagrams of a tick as frames [client port u16 LE][length u32 LE][bytes] in one datagram to that port.
        self.denied = set()  # --deny
        self.mux_on = False
        self.mux_ports = {}  # client address -> the mux port it said
        self.mux_bufs = {}  # mux port -> [frames]
        self.mux_sent = 0  # datagrams sent to a mux port
        # Tags by surface index: [id, x, y, text, icon type, icon name]. map_si: the surface the
        # map asked for (None: the character's).
        self.surface_tags, self.next_tag, self.tags_dirty, self.map_si = {1: [], 2: [], 3: []}, 0, False, None
        self.ground = []  # [item, x, y]: items lying on the ground
        self.surface = "nauvis"
        self.belt_lanes = ("iron-plate", "copper-plate")  # what the starter belt carries (Gleba's spoils)
        self.frozen = set()  # units of frozen machines (Aquilo)
        self.worlds = {}  # surface name -> its SURFACE_STATE while the character is elsewhere
        # `hold`: it never leaves its stop (--wait, --depart), for the travel panel's waiting states.
        self.platform = {"i": 1, "n": "Mock Orbiter", "loc": "nauvis", "from": None, "to": None, "d": 0.0,
                         "pa": 1, "sched": None, "hub": 0, "hold": False}
        # A ride in progress: {"legs", "leg", "t", "up", "ground", "unit", "to" (surface), "land"}, or
        # None; `hub` is set while the character sits in the platform's hub.
        self.trip = None
        self.fly_ramp = 0.0
        self.in_hub = False
        self.alt = False  # Alt-mode: `ai` once a second
        # J6: Alt-mode's chest contents (`altc` {on, g}): None while off, else {"g", "sent": {unit: names}}.
        self.altc = None
        self.filters = {}  # main inventory slot -> item filter (middle click)
        self.filter_clip = None  # I1: [the item] `filter_copy` kept ("" for none), for `filter_paste`
        self.clipboard = []  # [[proto id, dx, dy, direction]] from `copy`, relative to the area's centre (fixed)
        self.clip_q = 0  # the client's number for the copy in the clipboard (`copy`, `clip_cycle`: `q`), 0 none
        self.clip_history = []  # B3: the last 20 copies, newest last; clip_at: how far back the clipboard is
        self.clip_at = 0
        # Grids by owner: "char" (the armour's) and vehicle units. Each {"w", "h", "eq": [[name, x, y, energy, shield]],
        # "rb" (roboport on), "mvon" (exoskeletons on)}.
        self.grids = {"char": {"w": 10, "h": 10, "rb": True, "mvon": True,
                               "eq": [[n, x, y, EQUIPMENT[n][2] // 2, 0] for n, x, y in GEAR_START]}}
        for unit, (w, h) in VEHICLE_GRIDS.items():
            self.grids[unit] = {"w": w, "h": h, "rb": True, "mvon": True, "eq": []}
        for item, n in GEAR_ITEMS.items():
            self.player["inventory"][item] = n
        self.gear_sent = {}
        self.goal = self.goal_sent = None  # --goal
        self.die_after = None  # --die-at: ticks after the first handshake until the character dies
        self.die_at = None
        self.clear_areas = []  # [(x0, y0, x1, y1)] where nothing grows (mock_turrets' showcase)
        self.mortal = False  # --mortal: biters can kill the character
        self.dead = None  # {"until", "x", "y"} while the character is dead
        self.planner_data = {}  # main inventory slot -> exchange string written there (bp_set)
        self.planner_no = {}  # main inventory slot -> its planner's own number (LuaItemStack.item_number)
        self.next_planner_no = 700
        self.lib_cursor = None  # the library's stack in the cursor (slot -1)
        self.bp_upload = None  # a bp_set string arriving in parts
        self.bp_done = {}  # bp_set's id -> the answer it got (`a`)
        self.history, self.next_hist = {}, 0  # undo entries by id (history.lua)
        self.hist_stroke = None  # (st, what) of the drag the newest entry came from (history.lua record_stroke)
        self.sock = None
        self.space = mock_space.Space(self, PLATFORM_DESTINATIONS, PLANETS)  # Space Age's screens (mock_space.py)
        # Several clients, as the mod does it (session.lua): another client on its own address gets
        # a state of its own (PER_CLIENT) and a character, swapped in while it is served. The world
        # is shared; the second client stays on the first one's surface.
        self.extras = {}  # addr -> {attribute: value}
        self.fresh = {a: copy.deepcopy(getattr(self, a)) for a in PER_CLIENT}
        self.characters = {self.player["unit"]: self.player}  # unit -> player, for each other's movers

    # --- world ----------------------------------------------------------------------------

    def _unit(self):
        self.next_unit += 1
        return self.next_unit

    def tile_at(self, x, y):
        key = (x, y)
        if key in self.tile_overrides:
            return self.tile_overrides[key]
        if self.surface in PLANETS and self.surface != "nauvis":
            tiles = PLANETS[self.surface]["tiles"]
            if abs(x) < 24 and abs(y) < 24:
                return tiles[0]
            v = noise(x, y, 20, self.seed + 5)
            return tiles[-1] if v > 0.7 else tiles[1] if v > 0.6 and len(tiles) > 2 else tiles[0]
        if self.surface != "nauvis":
            on_deck = any(x1 <= x < x2 and y1 <= y < y2 for x1, y1, x2, y2 in PLATFORM_DECK)
            return "space-platform-foundation" if on_deck else "empty-space"
        if os.environ.get("F3D_MOCK_GALLERY") and 370 <= x < 650 and -130 <= y < 130:
            for i, name in enumerate(GALLERY):
                cx, cy = GALLERY_AT(i)
                if abs(x - cx) < 14 and abs(y - cy) < 14:
                    return name
            return "grass-1"
        if os.environ.get("F3D_MOCK_BRICKS") and -14 <= x < 14 and -9 <= y < 12:  # brick-depth experiment
            return "stone-path"
        if x * x + y * y < 30 * 30:
            return "grass-1" if hash01(x, y, 7) < 0.7 else "grass-2"
        lake = noise(x, y, 45, self.seed + 1)
        if lake > 0.78:
            return "deepwater"
        if lake > 0.72:
            return "water"
        if lake > 0.68:
            return "sand-1"
        if noise(x, y, 25, self.seed + 2) > 0.62:
            return "dirt-1"
        return "grass-1" if hash01(x, y, 7) < 0.7 else "grass-2"

    def add(self, entity, announce=False):
        key = entity.key()
        self.entities[key] = entity
        chunk = (math.floor(entity.x / CHUNK), math.floor(entity.y / CHUNK))
        self.by_chunk.setdefault(chunk, set()).add(key)
        self._bump_lod_rev(*chunk)
        if entity.type == "pipe":
            entity.extra["pc"] = self.pipe_mask(entity)
        self.refresh_alt(entity)
        self.refresh_op(entity)
        if entity.type == "land-mine" and announce:
            entity.extra["lm"] = MINE_TIMEOUT
            self.arming[key] = self.tick + MINE_TIMEOUT
        if announce and self.watched(entity):
            self.send_reliable({"t": "add", "e": entity.record()})
            if self.client and self.client.get("dc") and chunk in self.subs:
                self.send_decoratives(*chunk)  # building removes the decoratives under it
        self.refresh_pipes(entity, announce)
        return entity

    def remove(self, entity, announce=True, by=None):
        key = entity.key()
        self.entities.pop(key, None)
        chunk = (math.floor(entity.x / CHUNK), math.floor(entity.y / CHUNK))
        self.by_chunk.get(chunk, set()).discard(key)
        self._bump_lod_rev(*chunk)
        if announce and self.watched(entity):
            msg = {"t": "del", "u": entity.unit, "p": EID[entity.name], "x": fixed(entity.x), "y": fixed(entity.y)}
            if by:
                msg["by"] = by  # v032-snd-w3: "p" a player mined it, "r" a robot
            self.send_reliable(msg)
        self.refresh_pipes(entity, announce)

    def entities_at(self, x, y):
        for key in self.by_chunk.get((math.floor(x / CHUNK), math.floor(y / CHUNK)), ()):
            e = self.entities.get(key)
            if e is not None:
                x1, y1, x2, y2 = e.box()
                if x1 < x < x2 and y1 < y < y2:
                    yield e

    def in_way_of(self, pid, x, y, d):
        """What stands where a ghost of prototype `pid` would go (trees, rocks and buildings)."""
        w, h = ESIZE[ENTITY_PROTOS[pid - 1][0]]
        if d % 8 == 4:
            w, h = h, w
        out = []
        for e in self.entities.values():
            if e.type in ("resource", "entity-ghost", "tile-ghost"):
                continue
            x1, y1, x2, y2 = e.box()
            if x1 < x + w / 2 and x2 > x - w / 2 and y1 < y + h / 2 and y2 > y - h / 2:
                out.append(e)
        return out

    def pipe_mask(self, pipe):
        return sum(bit for dx, dy, bit in PIPE_SIDES
                   if any(e.type in PIPE_TARGETS for e in self.entities_at(pipe.x + dx, pipe.y + dy)))

    def refresh_pipes(self, entity, announce):
        """Pipes around an entity that can hold fluid connect to it, or stop connecting."""
        if entity.type not in PIPE_TARGETS:
            return
        x1, y1, x2, y2 = entity.box()
        for ty in range(math.floor(y1) - 1, math.ceil(y2) + 1):
            for tx in range(math.floor(x1) - 1, math.ceil(x2) + 1):
                for e in list(self.entities_at(tx + 0.5, ty + 0.5)):
                    if e.type == "pipe" and e is not entity:
                        mask = self.pipe_mask(e)
                        if e.extra.get("pc") != mask:
                            e.extra["pc"] = mask
                            if announce and self.watched(e):
                                self.send_reliable({"t": "upd", "e": e.record()})

    def watched(self, entity):
        return self.client is not None and (math.floor(entity.x / CHUNK), math.floor(entity.y / CHUNK)) in self.subs

    def generate_chunk(self, cx, cy):
        if (cx, cy) in self.generated:
            return
        self.generated.add((cx, cy))
        if self.surface != "nauvis":
            return  # nothing grows in space
        for ty in range(cy * CHUNK, cy * CHUNK + CHUNK):
            for tx in range(cx * CHUNK, cx * CHUNK + CHUNK):
                if self.tile_at(tx, ty) in ("water", "deepwater"):
                    continue
                if os.environ.get("F3D_MOCK_GALLERY") and 370 <= tx < 650 and -130 <= ty < 130:
                    continue  # brick-depth experiment: the tile gallery kept clear
                for name, ox, oy, r in ORE_PATCHES:
                    d = math.hypot(tx + 0.5 - ox, ty + 0.5 - oy)
                    if d < r:
                        amount = int(200 + 1500 * (1 - d / r))
                        self.add(Entity(0, name, tx + 0.5, ty + 0.5, 0, {"a": amount}))
                if (tx * tx + ty * ty < 28 * 28 or self._in_belt_field(tx, ty)
                        or (-34 <= tx < 6 and 8 <= ty < 54)
                        or any(x0 <= tx <= x1 and y0 <= ty <= y1 for x0, y0, x1, y1 in self.clear_areas)):
                    continue  # the starting area, the belt field, room round the cliffs (build_cliffs), showcases
                forest = noise(tx, ty, 30, self.seed + 3)
                roll = hash01(tx, ty, self.seed + 4)
                if forest > 0.55 and roll < (forest - 0.55) * 1.4:
                    name = "tree-01" if hash01(tx, ty, 9) < 0.6 else "tree-02"
                    jx, jy = hash01(tx, ty, 11) * 0.6 - 0.3, hash01(tx, ty, 12) * 0.6 - 0.3
                    self.add(Entity(0, name, tx + 0.5 + jx, ty + 0.5 + jy))
                elif roll > 0.9985:
                    self.add(Entity(0, "big-rock" if roll < 0.9995 else "huge-rock", tx + 1.0, ty + 1.0))
                elif forest < 0.2 and roll < 0.002:
                    self.add(Entity(0, "dead-tree-desert", tx + 0.5, ty + 0.5))

    def build_cliffs(self):
        """A plateau shaped like a plus south-west of the base, ringed by cliffs, and a short
        cliff with both ends free: every piece of a cliff chain. Factorio puts cliffs on a 4x4 grid
        (centres at 4i + 2, 4j + 2.5); each runs between two edges of its cell with the high
        ground on its left. Worked out from the high blocks round each grid point, like marching
        squares: block (i, j) has its corners on the grid points (i, j) to (i + 1, j + 1)."""
        high = {(-4, y) for y in range(3, 8)} | {(x, 5) for x in range(-6, -1)}
        # (NW, NE, SW, SE) high -> orientation; the rest (no edge, or a saddle) get no cliff.
        cases = {
            (1, 1, 0, 0): "west-to-east", (0, 0, 1, 1): "east-to-west",
            (0, 1, 0, 1): "north-to-south", (1, 0, 1, 0): "south-to-north",
            (1, 0, 0, 0): "west-to-north", (0, 1, 0, 0): "north-to-east",
            (0, 0, 0, 1): "east-to-south", (0, 0, 1, 0): "south-to-west",
            (1, 1, 1, 0): "west-to-south", (0, 1, 1, 1): "north-to-west",
            (1, 0, 1, 1): "east-to-north", (1, 1, 0, 1): "south-to-east",
        }
        for i in range(-8, 1):
            for j in range(1, 10):
                key = tuple(int(b in high) for b in ((i - 1, j - 1), (i, j - 1), (i - 1, j), (i, j)))
                if key in cases:
                    self.add(Entity(0, "cliff", 4 * i + 2, 4 * j + 2.5, 0, {"co": cases[key]}))
        for i, co in ((-7, "none-to-east"), (-6, "west-to-east"), (-5, "west-to-none")):
            self.add(Entity(0, "cliff", 4 * i + 2, 4 * 11 + 2.5, 0, {"co": co}))

    def build_alt_icons(self):
        """--alt-icons: machines with modules and a lab with packs north of the start (K1, K2), then two gun
        turrets with ammo and one without (the train's locomotive carries its fuel)."""
        row = [
            ("assembling-machine-3", 8.5, {"recipe": "iron-gear-wheel", "inv": {"input": {"iron-plate": 20}, "output": {},
                                                                           "modules": {"speed-module": 2, "productivity-module": 2}}, "mods": 4}),
            ("lab", 12.5, {"inv": {"input": {k: 5 for k in mock_machines.LAB_INPUTS},
                                   "modules": {"speed-module": 1, "productivity-module": 1}}, "mods": 2}),
            ("electric-mining-drill", 16.5, {"inv": {"modules": {"speed-module": 3}}, "mods": 3}),
            ("beacon", 20.5, {"inv": {"modules": {"speed-module": 2}}, "mods": 2}),
        ]
        for name, x, insides in row:
            e = Entity(self._unit(), name, x, -12.5, 0)
            self.add(e)
            m = {"recipe": None, "progress": 0}
            m.update(copy.deepcopy(insides))
            self.machines[e.unit] = m
            if name == "beacon":  # (`mst`: two tiers, though `am` shows the one item)
                self.beacon_slots[e.unit] = ["speed-module-2", "speed-module"]
        # A drill with a fluid box (the bridge's alt_mode.lua: its fluids_count, as over uranium ore's sulfuric acid):
        # `fa` 1, so the client draws a pack's `-wet` model over it.
        wet = Entity(self._unit(), "electric-mining-drill", 16.5, -16.5, 0, {"fa": 1})
        self.add(wet)
        self.machines[wet.unit] = {"recipe": None, "progress": 0}
        for x, ammo in ((24.0, {"firearm-magazine": 10}), (27.0, {"piercing-rounds-magazine": 6}), (30.0, {})):
            e = Entity(self._unit(), "gun-turret", x, -12.0, 0)
            self.add(e)
            self.machines[e.unit] = {"recipe": None, "progress": 0, "inv": {"turret_ammo": dict(ammo)}}

    def build_starter_base(self):
        add = lambda name, x, y, d=0, extra=None: self.add(Entity(self._unit(), name, x, y, d, extra))
        self.belt = [add("transport-belt", 5.5, -4.5 + i, 8, {"s": "s"}) for i in range(15)]
        add("wooden-chest", 5.5, 10.5)
        for i in range(3):
            add("assembling-machine-1", 8.5, -2.5 + 4 * i)
            self.inserters.append((add("inserter", 6.5, -2.5 + 4 * i, 4), "iron-plate"))
        for i in range(5):
            add("stone-furnace", 2.0, -4.0 + 2 * i)
            self.inserters.append((add("burner-inserter", 3.5, -4.5 + 2 * i, 4), "coal"))
        poles = []
        lamps = []
        for y in (-4.5, 2.5, 9.5):
            poles.append(add("small-electric-pole", 11.5, y))
            lamps.append(add("small-lamp", 13.5, y))
        # K10: one lamp coloured by its circuit (red, green, blue in turn), one by its window (amber).
        self.lamp_colors = {lamps[0].unit: [0xFF0000, 0x00FF00, 0x0000FF], lamps[1].unit: [0xFFA000]}
        # K20: the third set to Always on: the client lights it by day too.
        self.always_on_lamps = {lamps[2].unit}
        for e in lamps:
            e.extra["lp"] = 3 if e.unit in self.always_on_lamps else 1
            if e.unit in self.lamp_colors:
                e.extra["lc"] = self.lamp_colors[e.unit][0]
        # Copper wires along the line of poles; each pole lists its neighbours, like the mod.
        for i, pole in enumerate(poles):
            pole.extra = {"w": [other.unit for other in poles[max(0, i - 1):i + 2] if other is not pole]}
        self.low_power = self.entities[next(k for k, e in self.entities.items() if e.name == "assembling-machine-1")]
        add("lab", 16.5, 0.5)
        # A small logistic network: a roboport, a requester and a storage chest.
        self.roboport = add("roboport", 22.0, -6.0)
        add("requester-chest", 19.5, -2.5)
        self.storage_chest = add("storage-chest", 20.5, -2.5)
        # A constant combinator wired (red) into an arithmetic combinator that doubles its signal.
        const = add("constant-combinator", 14.5, 6.5)
        arith = add("arithmetic-combinator", 16.5, 6.0, 4)
        const.extra["r"], arith.extra["r"] = [arith.unit], [const.unit]
        self.wired = {arith.unit: const.unit}
        # More of the circuit network: a decider and a selector fed by the same constant, a
        # programmable speaker, a display panel, a pump and a power switch.
        decider = add("decider-combinator", 14.5, 9.0)
        add("selector-combinator", 16.5, 9.0)
        add("programmable-speaker", 18.5, 6.5)
        panel = add("display-panel", 18.5, 8.5)
        # What it shows over itself (extra.dpm): an icon and its text, always shown in Alt-mode.
        self.machine(panel)["dp"].update({"icon": {"type": "item", "name": "iron-plate"}, "text": "Iron plates", "show": 1})
        self.refresh_alt(panel)
        add("pump", 20.5, 9.0)
        add("power-switch", 20.0, 6.0)
        const.extra["r"].append(decider.unit)
        lamp = next(e for e in self.entities.values() if e.unit and e.name == "small-lamp" and (e.x, e.y) == (13.5, 9.5))
        decider.extra.update({"r": [const.unit], "g": [lamp.unit]})  # its output switches the lamp beside it
        lamp.extra["g"] = [decider.unit]
        decider.extra["wn"] = [9]  # from its output (docs/PROTOCOL.md, `wn`)
        self.set_wire(decider, decider, "g", True, 1, 0)  # and back into its own input, a memory cell
        self.wired[decider.unit] = const.unit
        boiler = add("boiler", -10.5, -10.0)
        engine = add("steam-engine", -10.5, -6.5)
        # Water piped in from the north; the boiler makes steam for the engine.
        self.fluids = {boiler.unit: [("water", 180, 200, 15), ("steam", 150, 200, 165)], engine.unit: [("steam", 120, 200, 165)]}
        for i in range(4):
            pipe = add("pipe", -10.5, -11.5 - i)
            self.fluids[pipe.unit] = [("water", 100 - 5 * i, 100, 15)]
        # N9: a pipeline over Factorio's extent (L11), standing in for a 340-tile one: its pipes answer hinfo
        # with pl [340, 320] and ox, and the alert's pipeline icon is on the one nearest the cut, so the
        # client's pipeline visualization draws it red without Factorio.
        self.overextended = [add("pipe", -24.5 + i, -17.5) for i in range(12)]
        self.overextended_cut = self.overextended[8]
        # Heat pipes cooling off away from a (missing) reactor, and a lamp nobody wired up.
        self.heat = {add("heat-pipe", -16.5 - i, -12.5).unit: 600 - 40 * i for i in range(4)}
        self.unplugged = add("small-lamp", -6.5, -14.5)
        walls = [add("stone-wall", 30.5, 10.5 + i) for i in range(20)]
        turret = add("gun-turret", 28.0, 18.0)
        # K13: something to mend with the repair packs: a few walls and a turret, damaged.
        self.building_hp = {w.unit: BUILDING_HEALTH["stone-wall"] * f for w, f in zip(walls, (0.3, 0.55, 0.8, 0.45))}
        self.building_hp[turret.unit] = BUILDING_HEALTH["gun-turret"] * 0.5
        add("gun-turret", 31.0, 18.0)
        add("splitter", 22.0, 4.5, 8)
        # What an attack on the defences left: remnants of an assembler, a turret and a chest.
        for name, x, y, rm in (("assembling-machine-1-remnants", 24.5, 13.5, "assembling-machine-1"),
                               ("gun-turret-remnants", 25.0, 18.0, "gun-turret"), ("small-remnants", 26.5, 10.5, None)):
            self.add(Entity(0, name, x, y, 0, {"rm": EID[rm] if rm else 0}))
        add("biter-spawner", 72.5, 62.5)
        # A little spill south-west of the start, as if a chest had been mined with a full inventory.
        for i in range(12):
            item = ("iron-plate", "copper-plate", "coal", "iron-gear-wheel")[i % 4]
            self.ground.append([item, -5.0 + (i % 4) * 0.45, 3.0 + (i // 4) * 0.4])
        for x in range(-100, 101, 2):
            self.add(Entity(self._unit(), "straight-rail", float(x), -48.0, 4))
        add("rail-signal", -2.5, -46.5, 4, {"sg": 1})
        add("rail-chain-signal", 2.5, -46.5, 4, {"sg": 4})
        add("train-stop", -82.0, -46.0, 12, {"n": "West", "col": [242, 0, 0]})
        add("train-stop", 82.0, -46.0, 4, {"n": "East", "col": [30, 140, 255]})
        self.space.build_nauvis(add)
        # The assembler's ghost over its remnants, for robots to rebuild (`wk`: what is destroyed leaves both).
        add("entity-ghost", 24.5, 13.5, 0, {"gh": EID["assembling-machine-1"], "wk": 1})
        # A power switch between two big poles, a copper wire on each side, and a pole 30 tiles on (`wf`).
        west, switch, east, last = (add(name, x, 90.0) for name, x in (("big-electric-pole", 56.0), ("power-switch", 61.0),
                                                                       ("big-electric-pole", 66.0), ("big-electric-pole", 96.0)))
        self.set_wire(west, switch, "w", True, 0, 0)
        self.set_wire(switch, east, "w", True, 1, 0)
        self.set_wire(east, last, "w", True)

    # --- space platform -------------------------------------------------------------------

    def surface_fields(self, msg):
        msg["surface"] = self.surface
        if self.surface in PLANETS:
            msg["si"], msg["planet"] = 1 if self.surface == "nauvis" else 3 + list(PLANETS).index(self.surface), self.surface
            if msg.get("t") in ("welcome", "surface") and self.client and self.client.get("lod") and self.client.get("fc"):
                fog = self._fog_runs(msg["x"] // protocol.FIXED_CHUNK, msg["y"] // protocol.FIXED_CHUNK)
                if fog:
                    msg["fog"] = fog
        else:
            msg["si"], msg["pf"] = 2, self.platform["i"]
        return msg

    def _fog_runs(self, cx, cy):
        """Pack the nearby part of the LOD chart as sorted [row, x, count] triples."""
        radius = protocol.FOG_RADIUS
        runs = []
        for y in range(cy - radius, cy + radius + 1):
            for x in range(cx - radius, cx + radius + 1):
                if not self._lod_is_charted(self.surface, x, y):
                    continue
                if runs and runs[-3] == y and runs[-2] + runs[-1] == x:
                    runs[-1] += 1
                else:
                    runs.extend((y, x, 1))
        return runs

    def switch_surface(self, name, x, y, view=False):
        """Moves the character to another surface, like the mod's change_surface: the world is
        swapped, subscriptions are dropped, and the client is told with `surface`."""
        self.worlds[self.surface] = {k: getattr(self, k) for k in SURFACE_STATE}
        self.surface = name
        if name in self.worlds:
            for k, v in self.worlds.pop(name).items():
                setattr(self, k, v)
        else:
            self.entities, self.by_chunk, self.generated, self.tile_overrides, self.working = {}, {}, set(), {}, {}
            self.mst_sent = {}
            self.lod_revs = {}
            self.belt, self.inserters, self.fluids, self.heat, self.ground = [], [], {}, {}, []
            self.belt_field = []
            self.belt_lanes, self.frozen = ("iron-plate", "copper-plate"), set()
            if name in PLANETS:
                self.build_planet(name)
            else:
                self.movers = self._make_asteroids()
            for bname, bx, by, d in (PLATFORM_BUILDINGS if name not in PLANETS else []):
                e = self.add(Entity(self._unit(), bname, bx, by, d))
                if bname == "space-platform-hub":
                    self.platform["hub"] = e.unit
        p = self.player
        p.update(x=float(x), y=float(y), walk=None, mining=None, mine_at=None, pickup=None, shoot=None)
        self.subs, self.queue, self.kept_queue = {}, [], []
        self.lod_queue = []
        self.screen = None
        if self.altc is not None:
            self.altc["sent"], self.altc["msent"] = {}, {}  # Alt-mode's icons are sent again on the new surface
        msg = self.surface_fields({"t": "surface", "x": fixed(x), "y": fixed(y)})
        if view:
            msg["view"] = 1
            msg.pop("fog", None)
        self.send_reliable(msg)
        self.send_platforms()
        self.send_planet()
        self.territories_due = True

    def _make_asteroids(self):
        rng = random.Random(self.seed + 5)
        out = []
        for i in range(14):
            side = -1 if i % 2 else 1
            out.append({"unit": 900 + i, "name": "medium-metallic-asteroid" if i % 3 else "small-carbonic-asteroid",
                        "kind": "drift", "x": side * rng.uniform(23.0, 45.0), "speed": rng.uniform(0.03, 0.08),
                        "phase": rng.uniform(0, 120), "dead_until": 0})
        return out

    def platform_state(self):
        pf = self.platform
        if pf["pa"]:
            return "paused"
        if not pf["sched"]:
            return "no_schedule"
        if pf["to"]:
            return "on_the_path"
        # Its stop is done and the next is elsewhere: Factorio holds it while cargo is on its way.
        sched = pf["sched"]
        return "waiting_for_departure" if sched["l"][sched["c"] - 1] != pf["loc"] else "waiting_at_station"

    def platform_record(self):
        pf = self.platform
        rec = {"i": pf["i"], "n": pf["n"], "st": self.platform_state(), "pa": pf["pa"], "hub": pf["hub"],
               "sp": 120.0 if pf["to"] and not pf["pa"] else 0.0, "w": 86600}
        if pf["to"]:
            rec.update({"from": pf["from"], "to": pf["to"], "d": int(pf["d"] * 1000), "len": PLATFORM_TRIP_KM})
        else:
            rec["loc"] = pf["loc"]
            nx = self.platform_next(pf)
            if nx:
                rec["nx"] = nx
        if pf["sched"]:
            rec["sch"] = {"c": pf["sched"]["c"], "l": list(pf["sched"]["l"])}
        return rec

    @staticmethod
    def platform_next(pf):
        """platforms.lua's next_stop: where a stopped platform's schedule takes it next, or None."""
        sched = pf["sched"]
        if not sched or not sched["l"]:
            return None
        names, cur = sched["l"], sched["c"]
        if names[cur - 1] != pf["loc"]:
            return names[cur - 1]
        for k in range(1, len(names)):
            name = names[(cur - 1 + k) % len(names)]
            if name != pf["loc"]:
                return name
        return None

    def send_platforms(self):
        # The remote view moves the mock's character to the viewed surface, the mod's stays put.
        on = self.platform["i"] if self.surface not in PLANETS and getattr(self, "viewing_from", None) is None else 0
        rec = self.platform_record()
        ends, by = self.platform.get("ends"), self.platform.get("by", "")
        dl = [[rec["i"], rec["n"], max(1, ends - self.tick), by]] if ends else []
        msg = {"t": "plat", "on": on, "l": [] if ends else [rec], "dl": dl, "dt": PLATFORM_DELETE_TICKS,
               "dest": PLATFORM_DESTINATIONS, "k": self.tick,
               "days": self.planet_days({rec.get(k) for k in ("loc", "from", "to")})}
        if self.surface == "nauvis":
            msg["here"] = "nauvis"
        self.send_now(msg)

    def planet_days(self, names):
        """platforms.lua's planet_days: [name, ticks per day, daytime (1/100000), frozen] per planet
        in the platforms' skies: the character's planet keeps its own time of day, the others count
        theirs from the tick."""
        out = []
        for name in sorted(n for n in names if n in PLANETS):
            here = name == self.surface
            day = int(self.day_length) if here else PLANETS[name]["day"]
            daytime = self.daytime() if here else (self.tick % day) / day
            frozen = 1 if here and self.day_frozen is not None else 0
            out.append([name, day, int(daytime * 100000 + 0.5) % 100000, frozen])
        return out

    # --- the other planets -------------------------------------------------------------------

    def send_planet(self):
        spec = PLANETS.get(self.surface)
        name = self.surface if spec else "space"
        spec = spec or SPACE
        # The colour table of the day, as planets.lua sends it: Nauvis' here (the others: the client's own list).
        lut = {"lut": [[0, ""], [150, ""], [200, ""], [450, "core/graphics/color_luts/lut-night.png"],
                       [550, "core/graphics/color_luts/lut-night.png"], [800, ""], [850, ""]]} if name == "nauvis" else {}
        self.send_reliable({"t": "planet", **lut, "name": name, "props": spec["props"], "day": spec["day"], "always": 0 if name != "space" else 1,
                            "mb": spec["mb"], "sol": spec["sol"], "dusk": 250, "evening": 450, "morning": 550, "dawn": 750,
                            "heat": [[EID[n], r] for n, r in HEATING_RADII.items()],
                            "nb": [] if self.conditions_ignored else self.space.blocked(name == "space", EID),
                            **({"ic": 1} if self.conditions_ignored else {})})

    def cant_craft(self, recipe):
        """Why this surface's conditions forbid a recipe (surface_conditions.lua), or None."""
        if self.conditions_ignored:
            return None
        props = PLANETS.get(self.surface, SPACE)["props"]
        for prop, lo, hi in mock_info.RECIPE_CONDITIONS.get(recipe, []):
            v = props.get(prop, 0)
            if not lo <= v <= hi:
                return f"Can't craft {recipe} here: {prop} is {v}, it needs at {'least' if v < lo else 'most'} {lo if v < lo else hi}"
        return None

    def send_territories(self):
        """Vulcanus' demolisher territories, as planets.lua sends them: one territory of chunks east
        of the start area (empty elsewhere, which clears them). Territories whose demolisher is dead
        are left out and counted in `c` (I16); the mock's never dies."""
        l = []
        if self.surface == "vulcanus":
            l.append([v for cx in range(2, 6) for cy in range(-2, 2) for v in (cx, cy)])
        self.send_now({"t": "terr", "part": 1, "parts": 1, "si": self.surface_index(), "l": l, "c": 0})

    def build_planet(self, name):
        spec = PLANETS[name]
        self.movers = []
        for bname, bx, by, d in spec.get("buildings", []):
            e = self.add(Entity(self._unit(), bname, bx, by, d))
            if bname == "heat-pipe":
                self.heat[e.unit] = 520
            elif bname == "inserter" and abs(bx - 4.5) > HEATING_RADII["heating-tower"]:
                self.frozen.add(e.unit)
            elif bname == "wooden-chest":
                self.machines[e.unit] = {"recipe": None, "progress": 0, "inv": {"chest": {"yumako": 40, "jellynut": 12}}}
        if name == "gleba":
            add = lambda bname, x, y, d=0, extra=None: self.add(Entity(self._unit(), bname, x, y, d, extra))
            self.belt = [add("transport-belt", -4.5, -4.5 + i, 8, {"s": "s"}) for i in range(8)]
            self.belt_lanes = ("yumako", "jellynut")
            self.movers.append({"unit": self._unit(), "name": "small-stomper-pentapod", "kind": "circle", "cx": -10.0, "cy": 10.0,
                                "r": 6.0, "speed": 0.01, "phase": 0})

    def demolisher(self):
        """Vulcanus' small demolisher crawling round the start area: [segment proto id, x, y,
        orientation, ...], head first (mock_creature_showcase's chain)."""
        return mock_creature_showcase.demolisher(self, "small", 0.0, 0.0, 30.0, 0.004)

    def tick_planet(self):
        if getattr(self, "territories_due", False) or self.tick % 3600 == 0:
            self.territories_due = False
            self.send_territories()
        if self.surface == "vulcanus" and self.tick % SEG_INTERVAL == 0:
            self.send_now({"t": "seg", "l": [[90000, EID["small-demolisher"], self.demolisher()]]})
        elif self.surface == "fulgora" and self.tick % LIGHTNING_EVERY == 0:
            # Every other strike hits a rod (caught), the rest land on open ground.
            rods = [e for e in self.entities.values() if e.name == "lightning-rod"]
            if (self.tick // LIGHTNING_EVERY) % 2 and rods:
                rod = rods[(self.tick // LIGHTNING_EVERY // 2) % len(rods)]
                strike = [fixed(rod.x), fixed(rod.y), 1]
            else:
                strike = [fixed(self.rng.uniform(-30, 30)), fixed(self.rng.uniform(-30, 30)), 0]
            # With lightning's own camera effect, as flashes.lua sends it.
            self.send_now({"t": "lt", "l": [strike], "f": [strike[0], strike[1], 750, 20, 10, 7, 0, 10, 70]})
        elif self.surface == "gleba":
            if self.tick % 60 == 0:
                growth = []
                for i, e in enumerate(e for e in self.entities.values() if e.name == "yumako-tree"):
                    growth += [e.unit, fixed(e.x), fixed(e.y), ((self.tick + i * 100) % 600) * 1000 // 600]
                self.send_now({"t": "pg", "l": growth})
                # A tree just grown: the tower cuts it and plants the next (event_sounds.lua).
                for i, x, y in zip(range(len(growth) // 4), growth[1::4], growth[2::4]):
                    if (self.tick + i * 100) % 600 < 60 and "agricultural-tower" in EID:
                        for code in ("hv", "pl"):
                            self.send_now({"t": "esnd", "p": EID["agricultural-tower"], "c": code, "x": x, "y": y})
                spawners = [e.unit for e in self.entities.values() if e.name == "gleba-spawner"]
                self.send_now({"t": "sp", "l": [v for u in spawners for v in (u, 2)]})
            if self.tick % LEGS_INTERVAL == 0:
                out = []
                for m in self.movers:
                    if m["name"] == "small-stomper-pentapod":
                        x, y, _ = self.mover_state(m)
                        # Five feet round the body; every other one steps forward in turn.
                        step = (self.tick // 20) % 2
                        feet = []
                        for k, (fx, fy) in enumerate(((-1.2, -1.2), (1.2, -1.2), (1.2, 1.2), (-1.2, 1.2), (0.0, 1.6))):
                            feet += [fixed(x + fx + (0.3 if (k + step) % 2 else 0.0)), fixed(y + fy)]
                        out.append([m["unit"], feet])
                self.send_now({"t": "legs", "l": out})
        elif self.surface == "aquilo" and self.tick % 60 == 0:
            cold = [(u, self.entities[u].x, self.entities[u].y) for u in self.frozen if u in self.entities]
            for msg in mock_planets.frozen_messages(cold, self.client.get("fz_cells") if self.client else None):
                self.send_now(msg)

    def tick_platform(self):
        pf = self.platform
        before = self.platform_state()
        self.tick_platform_motion()
        after = self.platform_state()
        if after != before:
            self.send_now({"t": "pst", "i": pf["i"], "st": after, "old": before, "loc": pf["loc"] or ""})
        if self.tick % 60 == 0:
            self.send_platforms()
        self.tick_overboard()

    def tick_overboard(self):
        """hull.lua's `ptd` and `pej`, while the client's world is the platform."""
        if self.surface in PLANETS:
            self.hull_told = None
            return
        told = getattr(self, "hull_told", None)
        if told is None or self.tick - told >= 600:
            self.hull_told = self.tick
            self.send_now({"t": "ptd", "si": self.surface_index(), "l": PLATFORM_DAMAGE})
            told = None
        if told is None or self.tick % PLATFORM_THROW_EVERY == 0:
            born = self.tick - self.tick % PLATFORM_THROW_EVERY
            rows = [[IID["iron-plate"], int(21.5 * 256), 640, 77, -4 + b // PLATFORM_THROW_EVERY % 9, b, b + PLATFORM_THROW_LIFE]
                    for b in range(max(0, self.tick - PLATFORM_THROW_LIFE) if told is None else born, born + 1)
                    if b % PLATFORM_THROW_EVERY == 0 and b + PLATFORM_THROW_LIFE > self.tick]
            if rows:
                self.send_now({"t": "pej", "si": self.surface_index(), "l": rows})

    def tick_platform_motion(self):
        pf = self.platform
        if pf["to"] and not pf["pa"]:
            pf["d"] += 1 / PLATFORM_TRIP_TICKS
            if pf["d"] >= 1:
                pf.update(loc=pf["to"], to=None, d=0.0)
                pf["from"] = None
        elif pf["sched"] and not pf["pa"] and not pf["hold"]:
            want = pf["sched"]["l"][pf["sched"]["c"] - 1]
            if want != pf["loc"]:
                pf.update({"from": pf["loc"], "to": want, "loc": None, "d": 0.0})

    def platform_command(self, t, msg):
        pf = self.platform
        if t != "plat_board" and msg.get("i") != pf["i"]:
            self.refuse_any("No such platform")
            return
        if t == "plat_del":
            if msg.get("c") == 1:
                pf.pop("ends", None)
            elif self.surface not in PLANETS and getattr(self, "viewing_from", None) is None:
                self.refuse_any("Space platforms can't be deleted while passengers are on board.")
                return
            elif not pf.get("ends"):
                pf["ends"], pf["by"] = self.tick + PLATFORM_DELETE_TICKS, "Mock"
            self.send_surfaces()
        elif t == "plat_name":
            name = msg.get("n")
            if not isinstance(name, str) or not name.strip() or len(name.encode("utf-8")) > 100 or any(ord(c) < 32 for c in name):
                self.refuse_any("A platform's name has 1 to 100 characters")
                return
            pf["n"] = name
            self.send_surfaces()
        elif t == "plat_pause":
            pf["pa"] = 1 if msg.get("p") in (1, True) else 0
        elif t == "plat_board":
            i = msg.get("i", 0)
            if i == 0:
                if self.surface == "nauvis":
                    self.refuse_any("You're not on a platform")
                elif pf["loc"] not in PLANETS:
                    self.refuse_any("The platform must be stopped at a planet to drop to it")
                else:
                    self.switch_surface(pf["loc"], 0.5, 0.5)
            elif i != pf["i"]:
                self.refuse_any("No such platform")
            elif self.surface in PLANETS and pf["loc"] != self.surface:
                self.refuse_any("That platform isn't in orbit here")
            elif self.surface in PLANETS:
                self.switch_surface(PLATFORM_SURFACE, *PLATFORM_START)
            return
        self.send_platforms()

    def _make_movers(self):
        movers = []
        for i in range(10):
            name = "small-biter" if i % 3 else "medium-biter"
            movers.append({"unit": 500 + i, "name": name, "hp": BITER_HEALTH[name], "dead_until": 0,
                           "kind": "circle", "cx": 72.0, "cy": 62.0, "r": 6 + i * 0.7, "speed": 0.02 + 0.004 * i, "phase": i})
        movers.append({"unit": 600, "name": "car", "kind": "circle", "cx": -15.0, "cy": 22.0, "r": 10.0, "speed": 0.012, "phase": 0, "oriented": True})
        movers.append({"unit": 601, "name": "car", "kind": "parked", "x": -8.0, "y": 6.0, "o": 0.25, "speed": 0.0, "oriented": True})
        for i, name in enumerate(["locomotive", "cargo-wagon", "cargo-wagon"]):
            movers.append({"unit": 700 + i, "name": name, "kind": "train", "offset": i * 7.0, "oriented": True})
        movers += mock_vehicles.movers()
        # Another player's character (MOCK_PLAYERS), walking round near the start.
        movers.append({"unit": 900, "name": "character", "kind": "circle", "cx": -10.0, "cy": -6.0, "r": 4.0, "speed": 0.01, "phase": 0})
        for i in range(3):
            movers.append({"unit": 800 + i, "name": "logistic-robot", "kind": "shuttle", "ax": 8.5, "ay": -2.5 + 4 * i, "bx": 16.5, "by": 0.5, "phase": i * 40})
        return movers

    def player_positions(self):
        """`plp`: the other connected players (MOCK_PLAYERS) where their character walks, on the shown surface."""
        out = []
        for row in MOCK_PLAYERS:
            m = next((m for m in self.movers if m["unit"] == row[6]), None) if row[2] == 1 and row[6] else None
            if m is not None and row[7] == self.surface:
                x, y, o = self.mover_state(m)
                out.append([row[0], int(round(x * 256)), int(round(y * 256)), int(round(o * 16)) % 16])
        return {"t": "plp", "si": self.surface_index(), "l": out}

    def mover_state(self, m):
        t = self.tick
        if m["kind"] == "drift":  # an asteroid passing the platform, north to south
            return m["x"], -60.0 + (m["phase"] + t * m["speed"]) % 120.0, 0.0
        if m["kind"] in ("parked", "spider"):
            return m["x"], m["y"], m["o"]
        if m["kind"] == "circle":
            a = m["phase"] + t * m["speed"]
            x, y = m["cx"] + math.cos(a) * m["r"], m["cy"] + math.sin(a) * m["r"]
            # moving counter-clockwise on screen: velocity direction gives the orientation
            vx, vy = -math.sin(a), math.cos(a)
            orientation = (math.atan2(vx, -vy) / (2 * math.pi)) % 1.0
            return x, y, orientation
        if m["kind"] == "train":
            span = 160.0
            p = (t * 0.15) % (2 * span)
            heading_east = p < span
            head = -80.0 + (p if heading_east else 2 * span - p)
            x = head - m["offset"] if heading_east else head + m["offset"]
            return x, -48.0, 0.25 if heading_east else 0.75
        p = ((t + m["phase"]) % 240) / 120.0
        f = p if p <= 1 else 2 - p
        return m["ax"] + (m["bx"] - m["ax"]) * f, m["ay"] + (m["by"] - m["ay"]) * f, 0.0

    def belt_items(self):
        """Items riding the starter belt south on both lanes, wrapping round at its end.
        An item that wraps gets a new id, like a new item put on the belt. Mined belt tiles
        lose their items. Returns [(unique id, item, x, y), ...]."""
        if not self.belt:
            return []
        length = len(self.belt)
        top = self.belt[0].y - 0.5
        out = []
        for lane, (dx, item) in enumerate(((0.25, self.belt_lanes[0]), (-0.25, self.belt_lanes[1]))):
            for i in range(length * 2):  # half-full lanes: 2 items per tile
                travelled = i * 0.5 + lane * 0.25 + self.tick * BELT_SPEED
                cycle, s = divmod(travelled, length)
                belt = self.belt[int(s)]
                if belt.key() not in self.entities:
                    continue
                name = "iron-gear-wheel" if i % 5 == 0 and item not in SPOILING else item
                out.append((lane * 10_000_000 + int(cycle) * length * 2 + i + 1, name, belt.x + dx, top + s))
        return self.not_taken(out)

    def not_taken(self, items):
        """Belt items less those F took (`pku`): an item's id is new each time round, so a taken one stays gone."""
        taken = getattr(self, "belt_taken", None)
        return [it for it in items if it[0] not in taken] if taken else items

    LANE_REFRESH = 64

    @staticmethod
    def lane_key(x, y):
        """belt_items.lua's lane key for an item at x, y on the mock's belts (all run north-south):
        its tile and which half of it."""
        tx, ty = math.floor(x), math.floor(y)
        return ((tx + 32768) * 65536 + (ty + 32768)) * 8 + (1 if x - tx < 0.5 else 2)

    PB_EVERY, PB_REFRESH, PB_LANES = 6, 10, 900

    def send_playback(self):
        """`pb` (belt_playback.lua) for a client whose hello says pb, every tick: the lanes of the mock's belts in the
        client's view, nearest first and whole belts, each read whole every PB_EVERY ticks. A column runs into itself only,
        so all its lanes have one phase. Listed: a lane whose items differ from its last reading, or did at the one
        before; every one each PB_REFRESH readings. An item's kind goes with it the first two times and on the refresh;
        a lane that left in `d` on the two next ticks of its phase. Simple: the set is chosen anew every tick."""
        fx, fy, fr = self.focus
        r = getattr(self, "focus_vr", None) or min(fr, 96)
        near = sorted((max(abs(math.floor(b.x) - math.floor(fx)) / 1.78, abs(math.floor(b.y) - math.floor(fy))), b.x, b.y)
                      for b in self.belt_tiles() if b.key() in self.entities and abs(b.x - fx) < r and abs(b.y - fy) < r / 1.78)
        chosen = {self.lane_key(x + dx, y) for _, x, y in near[:self.PB_LANES // 2] for dx in (-0.25, 0.25)}
        lanes, told, gone = self.pb  # key -> [last reading, changed then]; uid -> times told; key -> times still to tell
        phase = lambda key: (key // 8 // 65536) % self.PB_EVERY
        for key in [key for key in lanes if key not in chosen]:
            del lanes[key]
            gone[key] = 2
        for key in chosen:
            if key not in lanes:
                lanes[key] = [None, False]
                gone.pop(key, None)
        now = self.tick % self.PB_EVERY
        due = {key: [] for key in lanes if phase(key) == now}
        for uid, name, x, y in self.belt_items() + self.belt_field_items():
            key = self.lane_key(x, y)
            if key in due:
                due[key].append((min(65535, max(0, (key // 8 % 65536 - 32768 + 1) * 256 - fixed(y))), uid, IID[name]))
        n, l = [], []
        for key, items in sorted(due.items()):
            items.sort()
            reading = [(uid, pos) for pos, uid, _ in items]
            refresh = (self.tick // self.PB_EVERY + key) % self.PB_REFRESH == 0
            changed = reading != lanes[key][0]
            if changed or lanes[key][1] or refresh:
                l += [key, len(items)] + [v for it in reading for v in it]
                for _, uid, item in items:
                    if refresh or told.get(uid, 0) < 2:
                        told[uid] = told.get(uid, 0) + 1
                        n += [uid % 2 ** 32, item, min(4, self.belt_stack(uid))]
            lanes[key] = [reading, changed]
        d = sorted(key for key in gone if phase(key) == now)
        for key in d:
            gone[key] -= 1
            if not gone[key]:
                del gone[key]
        self.send_now({"t": "pb", "k": self.tick, "e": self.PB_EVERY, "on": 1, "part": 1, "parts": 1, "n": n, "l": l, "d": d})

    def send_belt_lanes(self, flat, extra):
        """bi for a client that says bl, as belt_items.lua sends it: a lane whose items didn't
        change since its last read is read again once (settled) and then held, not sent, until it
        changes, every LANE_REFRESH updates, or leaves the square (dl). ln says which lane each
        run of a part's items came from."""
        lanes = {}
        for i in range(0, len(flat), 4):
            lanes.setdefault(self.lane_key(flat[i + 2] / 256, flat[i + 3] / 256), []).append(flat[i:i + 4])
        self.lane_count = getattr(self, "lane_count", 0) + 1
        sent, emptied = [], []
        for key, items in sorted(lanes.items()):
            sig = tuple(tuple(it) for it in items)
            rec = self.lanes.get(key)
            refresh = not (key + self.lane_count) % self.LANE_REFRESH
            if rec and rec[0] == sig and rec[1] and not refresh:
                continue
            self.lanes[key] = [sig, bool(rec and rec[0] == sig)]
            sent.append((key, items))
        dropped = []
        for key in sorted(set(self.lanes) - set(lanes)):
            del self.lanes[key]
            tx, ty = key // 8 // 65536 - 32768, key // 8 % 65536 - 32768
            if (tx + 0.5 - self.focus[0]) ** 2 + (ty + 0.5 - self.focus[1]) ** 2 < (extra["fr"] + 1) ** 2 * 2 and \
                    any(b.x == tx + 0.5 and b.y == ty + 0.5 for b in self.belt_tiles()):
                emptied.append(key)  # its items moved on or were taken off: sent with none
            else:
                dropped.append(key)
        parts, part, ln = [], [], []
        for key, items in sent:
            for it in items:
                if len(part) == ITEMS_PER_MESSAGE * 4:
                    parts.append((part, ln))
                    part, ln = [], []
                part += it
                if ln and ln[-2] == key:
                    ln[-1] += 1
                else:
                    ln += [key, 1]
        parts.append((part, ln))
        for i, (items, ln) in enumerate(parts):
            more = dict(extra, ln=([k for key in emptied for k in (key, 0)] if i == 0 else []) + ln)
            if i == 0:
                more["dl"] = dropped
            st = self.stacks_in(items)
            if st:
                more["st"] = st
            self.send_list("bi", i + 1, len(parts), items, 4, more)

    BS_PC_EVERY = 32
    BS_PART_NUMBERS = 4000
    BS_LOAD_PER_UPDATE = 32  # lanes loaded a update, nearest ring first (belt_sim.lua's first loads)

    def send_belt_sim(self, flat, extra):
        """bs for a client that simulates belts (belt_sim.lua), kept simple: every lane of the
        mock's belts in the square (they all run south, line position 0 at a tile's south edge) is
        sent with its meta (lm) and items (sl) when it comes into the square, again in sl whenever
        the items on it are other items (the mock's belts wrap items round with new ids, as if put on
        and taken off: what a watched lane reports) or the client asked (bre); every other lane
        gets a drift check (pc) about every BS_PC_EVERY updates; lanes leaving go in dl.
        First loads go BS_LOAD_PER_UPDATE lanes an update, nearest ring first: meanwhile `fr` is the
        ring loading and `ld` is 1. A lane whose belt feeds a belt that isn't loaded leads out (lm
        next -1, sent again when that changes); when its items only moved on alike its new front goes
        in `ew` instead of sl."""
        fx, fy, r = extra["fx"] / 256, extra["fy"] / 256, extra["fr"]
        lanes, ring_of = {}, {}
        present = set()
        for b in self.belt_tiles():
            if b.key() in self.entities:
                present.add((b.x, b.y))
            if abs(b.x - fx) < r and abs(b.y - fy) < r:
                for dx in (-0.25, 0.25):
                    key = self.lane_key(b.x + dx, b.y)
                    lanes[key] = []
                    ring_of[key] = math.floor(max(abs(b.x - fx), abs(b.y - fy)))
        for i in range(0, len(flat), 4):
            uid, item, x, y = flat[i:i + 4]
            key = self.lane_key(x / 256, y / 256)
            if key in lanes:
                ty = key // 8 % 65536 - 32768
                lanes[key].append((min(256, max(0, (ty + 1) * 256 - y)), uid, item))
        self.bs_count = getattr(self, "bs_count", 0) + 1
        loaded = getattr(self, "bs_lanes", {})
        nexts = getattr(self, "bs_next", {})
        asked = getattr(self, "bs_bre", set())
        self.bs_bre = set()
        asked_lv = getattr(self, "bs_bre_lv", {})
        self.bs_bre_lv = {}
        # First loads, nearest ring first, at most BS_LOAD_PER_UPDATE an update.
        waiting = sorted((ring_of[key], key) for key in lanes if key not in loaded)
        load = {key for _, key in waiting[:self.BS_LOAD_PER_UPDATE]}
        rest = waiting[self.BS_LOAD_PER_UPDATE:]
        loading = bool(rest)
        if loading:
            r = min(r, rest[0][0])
        for key in list(lanes):
            if key not in loaded and key not in load:
                del lanes[key]
        step = round(BELT_SPEED * 256)
        lm, sl, pc, pf, ew = [], [], [], [], []
        k = self.tick
        for key, items in sorted(lanes.items()):
            items.sort()
            uids = tuple(it[1] for it in items)
            tx, ty = key // 8 // 65536 - 32768, key // 8 % 65536 - 32768
            # The lane it feeds: the same half of the belt to the south, when there is one.
            ahead = self.lane_key(tx + (0.25 if key % 8 == 1 else 0.75), ty + 1)
            out = (tx + 0.5, ty + 1.5) in present and ahead not in lanes
            nxt = -1 if out else 0
            new = key not in loaded
            lv_req = asked_lv.get(key, 5) if key in asked else None
            if new or (key in asked and lv_req > 3) or nexts.get(key) != nxt:
                x = fixed(tx + (0.25 if key % 8 == 1 else 0.75))
                lm += [key, 1, 256, step, x, fixed(ty + 1), x, fixed(ty + 0.5), x, fixed(ty), 0, nxt]
                sl += [key, k, len(items)]
                for pos, uid, item in items:
                    sl += [uid, item, pos, min(4, self.belt_stack(uid))]
            elif tuple(it[1] for it in loaded[key]) != uids:
                sl += [key, k, len(items)]
                for pos, uid, item in items:
                    sl += [uid, item, pos, min(4, self.belt_stack(uid))]
            elif out:
                # Leading out, the same items: moved on alike, its new wall alone (ew); otherwise read.
                moved = {old[0] - pos for old, (pos, _, _) in zip(loaded[key], items)}
                if len(moved) == 1 and min(moved) > 0:
                    ew += [key, k, items[0][1], items[0][0]]
                elif (moved and moved != {0}) or key in asked:
                    sl += [key, k, len(items)]
                    for pos, uid, item in items:
                        sl += [uid, item, pos, min(4, self.belt_stack(uid))]
            elif (key in asked and lv_req <= 3) or (key + self.bs_count) % self.BS_PC_EVERY == 0:
                pc += [key, k, len(items), items[0][0] if items else -1, items[-1][0] if items else -1]
                total = sum(min(4, self.belt_stack(uid)) for _, uid, _ in items)
                mid_pos = items[1 + ((k + key) % (len(items) - 2))][0] if len(items) >= 3 else -1
                h = 0
                if items:
                    fp_mod, fp_mul = 2147483647, 65599
                    h = 18652614
                    for pos, uid, item in items:
                        st = min(4, self.belt_stack(uid))
                        for v in (pos, uid, item, st):
                            h = (h * fp_mul + (v % fp_mod) + 1) % fp_mod
                    if h == 0:
                        h = 1
                pf += [key, k, total, mid_pos, h]
            loaded[key] = tuple((pos, uid) for pos, uid, _ in items)
            nexts[key] = nxt
        dl = sorted(set(loaded) - set(lanes))
        for key in dl:
            del loaded[key]
            nexts.pop(key, None)
        self.bs_lanes, self.bs_next = loaded, nexts
        lg = self.bs_lane_groups(lanes) if self.client and self.client.get("lg") and self.mock_groups else []
        sched = self.bs_schedule(lm, k) if self.client and self.client.get("ss") and self.mock_sched else {}
        if self.client and self.client.get("gs") and self.client.get("lg") and self.mock_groups:
            gs = self.bs_group_sums(lanes, k)
            if gs:
                sched["gs"] = gs
            gr = self.bs_group_reads(lanes, k) if self.client.get("gr") else []
            if gr:
                sched["gr"] = gr
        parts = [{}]
        size = 0
        for field, flat_list, width in (("dl", dl, 1), ("lm", lm, 12), ("ew", ew, 4)):
            for j in range(0, len(flat_list), width):
                if size and size + width > self.BS_PART_NUMBERS:
                    parts.append({})
                    size = 0
                parts[-1].setdefault(field, []).extend(flat_list[j:j + width])
                size += width
        for j in range(0, len(pc), 5):
            if size and size + 10 > self.BS_PART_NUMBERS:
                parts.append({})
                size = 0
            parts[-1].setdefault("pc", []).extend(pc[j:j + 5])
            parts[-1].setdefault("pf", []).extend(pf[j:j + 5])
            size += 10
        j = 0
        while j < len(sl):
            w = 3 + sl[j + 2] * 4
            if size and size + w > self.BS_PART_NUMBERS:
                parts.append({})
                size = 0
            parts[-1].setdefault("sl", []).extend(sl[j:j + w])
            size += w
            j += w
        j = 0
        while j < len(lg):
            w = 3 + lg[j + 2]
            if size and size + w > self.BS_PART_NUMBERS:
                parts.append({})
                size = 0
            parts[-1].setdefault("lg", []).extend(lg[j:j + w])
            size += w
            j += w
        for field, flat in sched.items():
            parts[-1].setdefault(field, []).extend(flat)
        for i, more in enumerate(parts):
            self.send_now({"t": "bs", "k": k, "part": i + 1, "parts": len(parts), "p": extra["p"], "w": extra["w"],
                           "fx": extra["fx"], "fy": extra["fy"], "fr": int(r), **({"ld": 1} if loading else {}), **more})

    # (--no-groups) The mock leaves `lg` out even for a client that reads it.
    mock_groups = True
    # The sources' schedule (belt_sim_sched.lua's twin, for a client whose hello says `ss`): the mock has no drills, so
    # one made-up source a lane, a drill putting every 120 ticks onto the first lane loaded (its ss with that lane's lm),
    # and the beat [id, seq] every 300 ticks. No sv: the mock puts nothing for it.
    mock_sched = True
    SCHED_UNIT = 999990

    def bs_schedule(self, lm, k):
        out = {}
        src = getattr(self, "bs_src", None)
        if src is None and lm:
            src = self.bs_src = {"lane": lm[0], "t0": k, "seq": 1}
        if src is None:
            return out
        if src["lane"] in lm[0::12]:
            sid = self.SCHED_UNIT * 8 + 1
            out["ss"] = [sid, 1, src["lane"], 128, 1, 1, 16777216 // 120, 0, src["t0"], src["seq"], 0]
        if k // 300 != getattr(self, "bs_beat_at", -1):
            self.bs_beat_at = k // 300
            out["sb"] = [self.SCHED_UNIT * 8 + 1, src["seq"]]
        return out
    GROUP_SOFT = 256  # belt_sim_group.lua's soft cut

    def bs_lane_groups(self, lanes):
        """belt_sim_group.lua's lane groups for the mock's belts (each half of a column one line, south its front):
        `lg` records [gid, flags, n, key x n] for the groups not sent as they are now (soft cut every 256 lanes,
        flags 2 front / 4 back). The groups sent are kept (bs_groups) and a new hello forgets them."""
        def ahead(key):
            tx, ty = key // 8 // 65536 - 32768, key // 8 % 65536 - 32768
            return self.lane_key(tx + (0.25 if key % 8 == 1 else 0.75), ty + 1)

        def behind(key):
            tx, ty = key // 8 // 65536 - 32768, key // 8 % 65536 - 32768
            return self.lane_key(tx + (0.25 if key % 8 == 1 else 0.75), ty - 1)

        groups = {}
        for key in sorted(lanes):
            if ahead(key) in lanes:
                continue
            chain = [key]
            while behind(chain[-1]) in lanes:
                chain.append(behind(chain[-1]))
            for at in range(0, len(chain), self.GROUP_SOFT):
                keys = chain[at:at + self.GROUP_SOFT]
                flags = (2 if at > 0 else 0) + (4 if at + self.GROUP_SOFT < len(chain) else 0)
                groups[keys[0]] = (flags, tuple(keys))
        sent = getattr(self, "bs_groups", {})
        out = []
        for gid, (flags, keys) in sorted(groups.items()):
            if sent.get(gid) != (flags, keys):
                out += [gid, flags, len(keys), *keys]
        self.bs_groups = groups
        return out

    GS_BEAT = 300  # belt_sim_group_sum.lua's default beat (grp_beat)

    def bs_group_sums(self, lanes, k):
        """belt_sim_group_sum.lua's full summaries for the mock's groups (bs_groups), each group once a beat, staggered
        by its id: `gs` [gid, tick, count, id hash, front pos, hash] over its lanes front first (hash: kinds and stacks,
        belt-predict P7; no light form: the mock reads every lane every update anyway)."""
        out = []
        per = max(1, self.GS_BEAT // 6)
        for gid, (_, keys) in sorted(getattr(self, "bs_groups", {}).items()):
            if (gid + k // 6) % per:
                continue
            n, ih, fp, h = 0, 0, -1, 0
            for j, key in enumerate(keys):
                for pos, uid, item in lanes.get(key, ()):
                    st = min(4, self.belt_stack(uid))
                    if n == 0:
                        fp = j * 256 + pos  # (along the group: the mock's lanes are 256 long)
                    n += 1
                    ih = (ih * 31 + uid * 4 + st) % 2 ** 31
                    h = (h * 31 + item * 8 + st) % 2 ** 31
            out += [gid, k, n, ih, fp, h]
        return out

    def bs_group_reads(self, lanes, k):
        """belt_sim_group_read.lua's answer to `gre` (a client whose hello says `gr`): each asked group still there,
        every lane read now, `gr` [gid, tick, lanes, seq, key, n, (uid, item, pos, stack) x n] (the mock's groups have
        no soft cuts)."""
        out = []
        asked = getattr(self, "bs_gre", [])
        self.bs_gre = []
        groups = getattr(self, "bs_groups", {})
        for gid in asked:
            if gid not in groups:
                continue
            keys = groups[gid][1]
            for seq, key in enumerate(keys):
                items = sorted(lanes.get(key, ()))
                out += [gid, k, len(keys), seq, key, len(items)]
                for pos, uid, item in items:
                    out += [uid, item, pos, min(4, self.belt_stack(uid))]
        return out

    def belt_tiles(self):
        return list(self.belt or []) + [b for column in getattr(self, "belt_field", []) for b in column]

    def send_far_belts(self):
        """belt_items.lua's far_tick: what each belt's two lanes carry (`bfar`), per subscribed chunk
        within far_r of the focus, when it changed."""
        fx, fy, _ = self.focus
        lanes = {}  # chunk -> [x, y, d, a, b, ...]
        counts = {}  # chunk -> [lane 1 count, lane 2 count, ...]: the starter belt is half full, the field full
        starter = [(b, IID[self.belt_lanes[1]], IID[self.belt_lanes[0]], 2, 1) for b in self.belt]
        field = [(b, IID[BELT_FIELD_ITEMS[(c * 2) % len(BELT_FIELD_ITEMS)]], IID[BELT_FIELD_ITEMS[(c * 2 + 1) % len(BELT_FIELD_ITEMS)]], 4,
                  4 if c % 4 == 1 else 1)
                 for c, column in enumerate(self.belt_field) if c >= self.belts_empty for b in column]
        piles = {}
        for belt, a, b, n, h in starter + field:
            if belt.key() not in self.entities:
                continue
            chunk = (math.floor(belt.x / 32), math.floor(belt.y / 32))
            if chunk not in self.subs or math.hypot(belt.x - fx, belt.y - fy) > self.far_r + 48:
                continue
            lanes.setdefault(chunk, []).extend([fixed(belt.x), fixed(belt.y), belt.dir, a, b])
            counts.setdefault(chunk, []).extend([n, n])
            piles.setdefault(chunk, []).extend([h, h])
        sent = self.__dict__.setdefault("far_sent", {})
        for chunk in list(sent):
            if chunk not in self.subs:  # sent again when it comes back, as world.lua's subscribe
                del sent[chunk]
        # far-static (`bfar` st 1, belt_items.lua far_static): a chunk once, then only when asked (`bfr`).
        static = getattr(self, "far_st", False)
        dirty = self.__dict__.setdefault("far_dirty", set())
        for chunk in set(lanes) | set(sent):
            l = lanes.get(chunk, [])
            if static and chunk in sent and chunk not in dirty:
                continue
            dirty.discard(chunk)
            if sent.get(chunk) != l and chunk in self.subs:
                sent[chunk] = l
                msg = {"t": "bfar", "cx": chunk[0], "cy": chunk[1], "l": l, "c": counts.get(chunk, [])}
                if any(h > 1 for h in piles.get(chunk, [])):
                    msg["h"] = piles[chunk]  # how high the lanes' stacks are piled
                self.send_now(msg)

    def build_belt_field(self, cols, rows, x0=12, y0=-16, tiers=False):
        """Full belts side by side running south (--belt-field), every lane its own item. With
        `tiers` (--belt-tiers) the columns go yellow, red, blue, green in blocks of four."""
        add = lambda name, x, y: self.add(Entity(self._unit(), name, x, y, 8, {"s": "s"}))
        name = lambda c: ("", "fast-", "express-", "turbo-")[(c // 4) % 4] + "transport-belt" if tiers else "transport-belt"
        self.belt_field_rect = (x0 - 12, y0 - 12, x0 + cols + 12, y0 + rows + 12)
        self.belt_field = [[add(name(c), x0 + c + 0.5, y0 + r + 0.5) for r in range(rows)] for c in range(cols)]

    def wire_belts_off(self, cols):
        """--belts-off: the belt field's first columns empty, every other one wired together and
        switched off and on every 5 s, to watch bare surfaces run and stop."""
        self.belts_empty = cols
        for column in self.belt_field[:cols:2]:
            for a, b in zip(column, column[1:]):
                a.extra.setdefault("r", []).append(b.unit)
                b.extra.setdefault("r", []).append(a.unit)
            self.belts_off += column

    def build_busy_base(self, cols=60, rows=40, x0=-150, y0=40, robots=300):
        """--busy: a factory of about 20,000 entities south of the base for measuring the bridge's
        traffic (tools/net_cost.py). Each 5x6 cell is an assembler fed by an inserter from a belt
        and a pole; logistic robots shuttle across it. Belts here are empty: --belt-field fills."""
        add = lambda name, x, y, d=0, extra=None: self.add(Entity(self._unit(), name, x, y, d, extra))
        for c in range(cols):
            for r in range(rows):
                cx, cy = x0 + c * 5, y0 + r * 6
                add("assembling-machine-1", cx + 1.5, cy + 1.5)
                self.inserters.append((add("inserter", cx + 1.5, cy + 3.5, 0), "iron-plate"))
                for i in range(5):
                    add("transport-belt", cx + i + 0.5, cy + 4.5, 4, {"s": "s"})
                add("small-electric-pole", cx + 4.5, cy + 0.5)
        for i in range(robots):
            ax, ay = x0 + (i * 37) % (cols * 5), y0 + (i * 53) % (rows * 6)
            self.movers.append({"unit": self._unit(), "name": "logistic-robot", "kind": "shuttle", "ax": ax, "ay": ay,
                                "bx": ax + 20 - (i % 40), "by": ay - 30 + (i % 7) * 9, "phase": i * 13})

    def build_robot_swarm(self, count, cx=-3.0, cy=0.5):
        """--robots N: N robots flying round the start (G3: the frame rate with many robots in view):
        logistic robots shuttling (carrying plates on the way out, `rc`), construction robots
        shuttling and one in twenty hovering in place, working."""
        for i in range(count):
            a = i * 2.39996  # the golden angle: an even spread
            r = 3.0 + 18.0 * math.sqrt((i + 0.5) / count)
            ax, ay = cx + math.cos(a) * r, cy + math.sin(a) * r * 0.7
            span = 4.0 + (i % 9)
            bx, by = ax + math.cos(a * 3.0) * span, ay + math.sin(a * 3.0) * span
            name = "logistic-robot" if i % 4 else "construction-robot"
            if i % 20 == 0:
                name, bx, by = "construction-robot", ax, ay
            self.movers.append({"unit": self._unit(), "name": name, "kind": "shuttle", "ax": ax, "ay": ay,
                                "bx": bx, "by": by, "phase": i * 13})

    def build_radar_outpost(self, x, y):
        """--radar: a radar at (x, y) and a row of assemblers on a belt running east past the edge of
        the 7 x 7 chunks it reveals, so the remote view shows covered and uncovered ground side by side."""
        add = lambda name, ax, ay, d=0, extra=None: self.add(Entity(self._unit(), name, ax, ay, d, extra))
        add("radar", math.floor(x) + 1.5, math.floor(y) + 1.5)
        edge = (math.floor(x / 32) + 4) * 32  # the first chunk east of the coverage
        for i in range(int(edge - x) - 40, int(edge - x) + 40, 4):
            add("assembling-machine-1", math.floor(x) + i + 1.5, math.floor(y) + 6.5)
            for k in range(4):
                add("transport-belt", math.floor(x) + i + k + 0.5, math.floor(y) + 9.5, 4, {"s": "s"})

    def lay_item_showcase(self, x0, y0, names, per_row=16, gap=0.6):
        """--item-showcase: one of every item in a grid on the ground, for looking at the item
        models (client/assets/models/packs/placeholders/items/) side by side."""
        for i, name in enumerate(names):
            self.ground.append([name, x0 + (i % per_row) * gap, y0 + (i // per_row) * gap])

    def _in_belt_field(self, tx, ty):
        r = self.belt_field_rect
        return r is not None and r[0] <= tx < r[2] and r[1] <= ty < r[3]

    @staticmethod
    def belt_stack(uid):
        """How many items the belt item `uid` stacks (2.1.23: a stack inserter puts stacks of up to 4
        on a belt, one entry each): every fourth column of the belt field, from the second, carries
        stacks of 4."""
        if uid < 20_000_000:
            return 1
        return 4 if (uid - 20_000_000) // 2_000_000 % 4 == 1 else 1

    def stacks_in(self, flat):
        """bi st for a part's items: [unique id, size, ...] for those of more than one."""
        out = []
        for i in range(0, len(flat), 4):
            n = self.belt_stack(flat[i])
            if n > 1:
                out += [flat[i], n]
        return out

    def belt_field_items(self):
        out = []
        n = len(BELT_FIELD_ITEMS)
        for c, column in enumerate(self.belt_field):
            if c < self.belts_empty:
                continue
            length = len(column)
            top = column[0].y - 0.5
            for lane, dx in enumerate((-0.25, 0.25)):
                item = BELT_FIELD_ITEMS[(c * 2 + lane) % n]
                base = 20_000_000 + (c * 2 + lane) * 1_000_000
                # Every third column stops for 6 s in every 12 (backed up), as most of a busy base's
                # lanes are: belt_items.lua then holds its lanes (bl) instead of sending them.
                t = self.tick if c % 3 != 2 else self.tick // 720 * 360 + min(self.tick % 720, 360)
                for i in range(length * 4):  # full lanes: 4 items per tile
                    cycle, s = divmod(i * 0.25 + t * BELT_SPEED, length)
                    belt = column[int(s)]
                    if belt.key() in self.entities:
                        out.append((base + (int(cycle) * length * 4 + i) % 1_000_000, item, belt.x + dx, top + s))
        return self.not_taken(out)

    def _inserter_hand_pos(self, e):
        """Return (p, x, y) for inserter entity `e` at the current tick."""
        a = e.dir / 16 * 2 * math.pi
        ux, uy = math.sin(a), -math.cos(a)  # towards the drop side
        vx, vy = uy, -ux  # 90 degrees to the left of it
        p = ((self.tick + e.unit * 7) % SWING_TICKS) / SWING_TICKS
        s = p * 2 if p < 0.5 else 2 - p * 2
        s = s * s * (3 - 2 * s)
        phi = math.pi * (1 - s)  # pi: over the pickup, 0: over the drop
        x = e.x + math.cos(phi) * ux + math.sin(phi) * vx
        y = e.y + math.cos(phi) * uy + math.sin(phi) * vy
        return p, x, y

    def inserter_hands(self):
        """Each inserter swings from the tile behind it to the tile in front (the way it
        faces), over its left side, carrying its item, then back empty. Returns
        [(unit, x, y, item or None), ...]."""
        out = []
        for e, item in self.inserters:
            if e.key() not in self.entities:
                continue
            p, x, y = self._inserter_hand_pos(e)
            out.append((e.unit, x, y, item if p < 0.5 else None))
        return out

    def _tick_inserter_events(self):
        """Record inserter hand events (`ie`: pick, drop, sync, gone) for visible inserters."""
        fx, fy, fr = self.focus
        r = min(BELT_ITEM_RADIUS, fr)
        seen_now = set()
        for e, item in self.inserters:
            if e.key() not in self.entities:
                continue
            p, x, y = self._inserter_hand_pos(e)
            if abs(x - fx) > r or abs(y - fy) > r:
                continue
            seen_now.add(e.unit)
            held = p < 0.5
            iid = IID[item]
            hx, hy = fixed(x), fixed(y)
            prev_p = self.ie_prev_p.get(e.unit)
            if e.unit not in self.ie_last_sync:
                self.ie_events.append((self.tick, [4, e.unit, self.tick, 1 if held else 0, iid if held else 0, 0, hx, hy, 0]))
                self.ie_last_sync[e.unit] = self.tick
            elif prev_p is not None and p < prev_p:
                self.ie_events.append((self.tick, [1, e.unit, self.tick, 1, iid, 0, hx, hy, 0]))
            elif prev_p is not None and prev_p < 0.5 <= p:
                self.ie_events.append((self.tick, [2, e.unit, self.tick, 0, iid, 0, hx, hy, 0]))
            elif self.tick - self.ie_last_sync[e.unit] >= 300:
                self.ie_events.append((self.tick, [4, e.unit, self.tick, 1 if held else 0, iid if held else 0, 0, hx, hy, 0]))
                self.ie_last_sync[e.unit] = self.tick
            self.ie_prev_p[e.unit] = p
        for unit in list(self.ie_last_sync):
            if unit not in seen_now:
                self.ie_events.append((self.tick, [5, unit, self.tick, 0, 0, 0, 0, 0, 0]))
                self.ie_last_sync.pop(unit, None)
                self.ie_prev_p.pop(unit, None)

    def daytime(self):
        if self.day_frozen is not None:
            return self.day_frozen
        return (0.15 + self.day_offset + self.tick / self.day_length) % 1.0

    def release_hold(self):
        if self.hold is not None and self.speed == 0.01:
            self.speed = self.hold[0]
        self.hold = None

    def debug_command(self, words):
        """console.lua's /f3d-debug: [lines, its dbg state]."""
        def num(i):
            try:
                v = float(words[i])
            except (IndexError, ValueError):
                return None
            return v if math.isfinite(v) else None
        what = words[0] if words else "state"
        lines = ["/f3d-debug [state | daytime <0-1> | freeze [on | off] | speed <x> | pause [on | off] | hold [on | off] | teleport <x> <y>]"]
        p = self.player
        if what == "state":
            lines = [f"Time of day {self.daytime():.3f}, speed {self.speed:g}x, on {self.surface}"]
        elif what == "daytime" and num(1) is not None:
            v = num(1) % 1.0
            if self.day_frozen is not None:
                self.day_frozen = v
            self.day_offset = v - (0.15 + self.tick / self.day_length)
            lines = [f"Time of day on {self.surface}: {v:.3f}"]
        elif what == "freeze":
            on = {"on": True, "off": False}.get(words[1] if len(words) > 1 else "", self.day_frozen is None)
            if on and self.day_frozen is None:
                self.day_frozen = self.daytime()
            elif not on and self.day_frozen is not None:
                self.day_offset = self.day_frozen - (0.15 + self.tick / self.day_length)
                self.day_frozen = None
            lines = [f"The day/night cycle on {self.surface} " + ("is frozen" if on else "runs")]
        elif what == "speed" and (words[1:2] == ["1/60"] or num(1) is not None):
            self.speed = 1/60 if words[1] == "1/60" else max(1/60, min(16.0, num(1)))
            lines = [f"Game speed {self.speed:g}x"]
        elif what == "pause":
            self.paused = {"on": True, "off": False}.get(words[1] if len(words) > 1 else "", not self.paused)
            lines = ["The game is paused" if self.paused else "The game runs"]
        elif what == "hold":
            # A screenshot's hold (console.lua): the slowest speed, the speed before back on off.
            if len(words) > 1 and words[1] in ("off", "0"):
                self.release_hold()
                lines = ["The game runs"]
            elif self.paused:
                lines = ["The game is paused already"]
            else:
                if self.hold is None:
                    self.hold = [self.speed, 0]
                    self.speed = 0.01
                self.hold[1] = self.tick + 30
                lines = ["The game is held for a screenshot"]
        elif what == "teleport" and num(1) is not None and num(2) is not None:
            p["x"], p["y"] = num(1), num(2)
            lines = [f"Moved the character to {p['x']:.1f}, {p['y']:.1f}"]
        elif what == "raise":
            self.send_raise()
            lines = ["Raised Zenith"]
        state = {"dt": round(self.daytime(), 3), "fz": 0 if self.day_frozen is None else 1, "sp": self.speed,
                 "pa": 1 if self.paused else 0, "hd": 0 if self.hold is None else 1, "ad": 0, "s": self.surface,
                 "x": fixed(p["x"]), "y": fixed(p["y"]), "sx": 0, "sy": 0}
        return lines, state

    def send_raise(self):
        """Sends the `raise` cue as Factorio does when the player presses Show in Zenith."""
        self.send_now({"t": "raise"})

    # --- networking -----------------------------------------------------------------------

    def _send_udp(self, addr, payload, binary):
        if self.client and self.client.get("dq") and self.client["addr"] == addr:
            self.dg_n += 1
            if binary:
                if len(payload) + 18 <= 65507:
                    payload = payload + protocol.encode_frame(
                        protocol.KIND_DG, struct.pack("<III", self.dg_n, self.tick, len(payload))
                    )
            else:
                dg_line = json.dumps(
                    {"t": "dg", "n": self.dg_n, "k": self.tick, "b": len(payload)},
                    separators=(",", ":"),
                ).encode()
                if len(payload) + 1 + len(dg_line) <= 65507:
                    payload = payload + b"\n" + dg_line
        if self.rng.random() >= self.drop:
            mux_port = self.mux_ports.get(addr) if self.mux_on else None
            if mux_port is not None and len(payload) + 6 <= MUX_BYTES:
                buf = self.mux_bufs.setdefault(mux_port, [])
                if sum(len(f) for f in buf) + len(payload) + 6 > MUX_BYTES:
                    self.flush_mux(mux_port)
                    buf = self.mux_bufs.setdefault(mux_port, [])
                buf.append(struct.pack("<HI", addr[1], len(payload)) + payload)
            else:
                self.sock.sendto(payload, addr)

    def flush_mux(self, only=None):
        """Sends what waits for each mux port (or `only`) as one datagram."""
        for mux_port in ([only] if only is not None else list(self.mux_bufs)):
            frames = self.mux_bufs.pop(mux_port, None)
            if frames:
                self.mux_sent += 1
                self.sock.sendto(b"".join(frames), ("127.0.0.1", mux_port))

    def send_raw(self, msg):
        if self.client is None:
            return 0
        msg["k"] = self.tick
        addr = self.client["addr"]
        # A client whose hello says bin gets binary frames, as from transport.lua: mv in binary (bs and bfar
        # too from wire version 2; chunk, ents, st and ih from 3; rb from 4; pb from 11; bs's crossing hints, sx, from 5, and their
        # packed rows for a hello with sxp: none here, the mock's belts have no splitters), anything else as its JSON text in a frame
        # (protocol.encode_message).
        binary = self.client.get("bin") or 0
        data = protocol.encode_message(msg, binary) if binary else json.dumps(msg, separators=(",", ":")).encode()
        if self.client.get("b") and len(data) < BATCH_BYTES:
            # A client whose hello says b gets the tick's messages joined by newlines, like the mod's
            # transport.lua (sending a datagram costs Factorio about a millisecond).
            batch = self.batches.get(addr)
            reserve = 64 if self.client.get("dq") else 0
            if batch and (batch[2] != binary or batch[1] + len(data) + 1 + reserve > BATCH_BYTES):
                self.send_batch(addr)
                batch = None
            if batch is None:
                batch = self.batches[addr] = [[], 2 if binary else 0, binary]
            batch[0].append(data)
            batch[1] += len(data) + (0 if binary else 1)
            return len(data)
        self.send_batch(addr)
        payload = protocol.encode_datagram([data], binary) if binary else data
        self._send_udp(addr, payload, binary)
        return len(data)

    def send_batch(self, addr):
        batch = self.batches.pop(addr, None)
        if batch:
            payload = protocol.encode_datagram(batch[0], batch[2]) if batch[2] else b"\n".join(batch[0])
            self._send_udp(addr, payload, batch[2])

    def send_now(self, msg):
        self.send_raw(msg)

    def rate_period(self, job, interval, level=None):
        """Ticks between runs of `job` at the client's `rate` level, as rate.lua works it out."""
        tier, longest, _ = RATE_JOBS[job]
        over = (getattr(self, "rate", 0) if level is None else level) - tier + 1
        return interval if over <= 0 else max(interval, min(interval * 2 ** over, longest))

    def photo_on(self):
        """A screenshot is loading its chunks (`photo`, photo.lua)."""
        if self.photo_until is not None and self.tick >= self.photo_until:
            self.photo_until = None
        return self.photo_until is not None

    def rate_due(self, job, interval):
        def on_ticks(level):
            p = self.rate_period(job, interval, level)
            return self.tick % p == (0 if p == interval else RATE_JOBS[job][2] % p)
        level = getattr(self, "rate", 0)
        old = getattr(self, "rate_from", 0)
        easing = job in RATE_EASE and old < level and self.tick < getattr(self, "rate_at", -10 ** 9) + RATE_EASE_TICKS
        return on_ticks(level) or (easing and on_ticks(old))

    def send_list(self, t, part, parts, l, width=None, extra=None):
        """One part of a bi, ih or mv update; delta-coded like the mod's transport.send_groups and
        send_records for a client whose hello says z: each number minus the same field of the
        record before it (flat groups of `width`, or a record's first four numbers)."""
        msg = {"t": t, "part": part, "parts": parts, **(extra or {})}
        if self.client and self.client.get("z"):
            msg["z"] = 1
            if width:
                l = l[:width] + [v - l[j] for j, v in enumerate(l[width:])]
            else:
                l = l[:1] + [[v - p[j] if j < 4 else v for j, v in enumerate(r)] for p, r in zip(l, l[1:])]
        msg["l"] = l
        self.send_now(msg)

    def send_long(self, send, msg, rows):
        """transport.lua send_list: `msg` with `rows` as `l`, in parts when they are too long for one message."""
        parts, size = [[]], 0
        for row in rows:
            n = len(json.dumps(row)) + 1
            if size + n > LIST_PART_BYTES and parts[-1]:
                parts.append([])
                size = 0
            parts[-1].append(row)
            size += n
        for i, part in enumerate(parts):
            send({**msg, "l": part, **({"part": i + 1, "parts": len(parts)} if len(parts) > 1 else {})})

    def send_reliable(self, msg):
        if self.client is None:
            return
        self.rseq += 1
        msg["r"] = self.rseq
        self.outbox.append(msg)

    def send_clip(self, g=0, l=None):
        """The clipboard (`clip`), in parts when it is big and the client joins them (hello `clp`)."""
        rows = self.clipboard if l is None else l
        parts = clip_parts(rows) if self.client and self.client.get("clp") else [rows]
        for i, part in enumerate(parts):
            msg = {"t": "clip", "l": part}
            if len(parts) > 1:
                msg["part"], msg["parts"] = i + 1, len(parts)
            if self.clip_q:
                msg["q"] = self.clip_q
            if g:
                msg["g"] = g
            self.send_reliable(msg)

    def flush(self):
        sent = 0
        while self.outbox and sent < BYTES_PER_TICK:
            msg = self.outbox.pop(0)
            r = msg.get("r")
            if isinstance(r, int) and not isinstance(r, bool) and r > 0:
                self.nack_ring[r % protocol.NACK_RING_SIZE] = dict(msg)
            sent += self.send_raw(msg)

    def send_drawings(self):
        """One of each kind of mods' drawings (drawings.lua) at the spawn."""
        head = [0, 80, 255, 160, 200, 0]  # flags, colour, no time limit
        def at(x, y):
            return [0, int(x * 256), int(y * 256)]
        self.send_reliable({"t": "rdr", "clear": 1})
        self.send_reliable({"t": "rdr", "a": [
            [1, 3, *head, *at(3, 0), 512, 16],
            [2, 2, *head, *at(-3, -2), *at(3, -2), 16, 128, 256, 0],
            [3, 4, *head, *at(-4, 2), *at(-2, 4), 16],
            [4, 1, *head, *at(0, -3), 1000, 1, 1, 0, "Mock drawing"]]})

    def send_smoke(self):
        """The prototypes' smoke, then the wind and the generators' loads (smoke_data.lua)."""
        self.send_reliable({"t": "smk", **SMK})
        self.send_reliable({"t": "smk", "w": [250, 2000], "ld": self.generator_loads()})

    def generator_loads(self):
        """`smk` ld: every engine here at a tenth of its most."""
        return [x for e in self.entities.values() if e.unit and e.type == "generator" for x in (e.unit, 10)]

    def smoke_again(self):
        """After a resync every load and the wind, as a whole list (`all`)."""
        if self.client.get("smk"):
            self.send_reliable({"t": "smk", "w": [250, 2000], "ld": self.generator_loads(), "all": 1})

    def handshake(self):
        self.rseq, self.outbox = 0, []
        self.nack_ring = [None] * protocol.NACK_RING_SIZE
        self.subs, self.queue, self.kept_queue = {}, [], []
        self.altc = None  # a client in Alt-mode says `altc` again after the welcome
        p = self.player
        welcome = self.surface_fields({"t": "welcome", "v": PROTOCOL, "mod": "mock", "pv": 1, "u": p["unit"],
                                       "x": fixed(p["x"]), "y": fixed(p["y"]), "mp": True, "sq": 50, "psi": 1, "ra": 1, "sid": "mock", "wid": "mock",
                                       "mods": {"base": "2.1.24", "factorio-3d-bridge": "mock"}})
        if getattr(self, "mod_gfx", None):
            self.mod_gfx.welcome_fields(welcome)
        mock_link.welcome_fields(welcome)
        if self.client and self.client.get("bin"):
            welcome["bin"] = self.client["bin"]
        if self.client and self.client.get("lod"):
            welcome["lod"] = 1
        if self.client and self.client.get("sf"):
            # (belt_sim_read.lua: the qualities an exact splitter filter's mask counts in; the mock has no splitters.)
            welcome["sfq"] = ["normal", "uncommon", "rare", "epic", "legendary"]
        if Entity.tv:
            welcome["tv"] = 1
        if getattr(self, "cue", -1) >= 0:
            welcome["cue"] = self.cue  # link.lua's set_cue, kept for a late joiner
        welcome["ct"] = 1  # chat_lines.lua: `chat` takes `to`
        if getattr(self, "intro", None):
            welcome["intro"] = self.intro  # intro.lua (--new-world)
        self.send_reliable(welcome)
        recs = []
        for name, etype, w, h, color in ENTITY_PROTOS:
            recs.append([EID[name], name, etype, -w / 2, -h / 2, w / 2, h / 2, *color, math.ceil(w), math.ceil(h)])
        self.send_parts("protos", recs)
        self.send_parts("tprotos", [[TID[name], name, *color] for name, color in TILE_PROTOS])
        self.send_parts("fprotos", [[FID[name], name, *color] for name, color in FLUID_PROTOS])
        if self.client and self.client.get("dc"):
            self.send_parts("dprotos", [[DID[name], name] for name in DECORATIVE_PROTOS])
        iprotos = []
        for name in ITEM_PROTOS:
            if name in SPOILING:
                iprotos.append([IID[name], name, PLACE_RESULT.get(name, ""), IID["spoilage"], 0])
            elif name in PLACE_RESULT:
                iprotos.append([IID[name], name, PLACE_RESULT[name]])
            else:
                iprotos.append([IID[name], name])
        self.send_parts("iprotos", iprotos)
        self.send_reliable({"t": "ready"})
        # eprops-split: in parts as the bridge sends it (Space Age's came to 84 KB, over a datagram), the
        # sounds' tables on part 1 only; the client joins them (parts_join.gd).
        for msg in eprops_messages(EPROPS_PARTS):
            self.send_reliable(msg)
        self.send_reliable({"t": "steps", **STEPS})
        if self.client and self.client.get("smk"):
            self.send_smoke()
        if self.client and self.client.get("dr"):
            self.send_drawings()
        # QOL E5 (mod_owners.lua): where prototypes come from, for tooltips' "Base mod › Space Age".
        self.send_parts("phist", [["base", ["space-age"], "entity", ["assembling-machine-2"]],
                                  ["space-age", [], "entity", ["agricultural-tower", "heating-tower"]],
                                  ["space-age", [], "item", ["yumako", "jellynut"]]])
        # Things' own names (registry.lua name_records), where their inner name's text isn't it.
        self.send_parts("names", [["entity", p[0], ["entity-name.tree"]] for p in ENTITY_PROTOS if p[0].startswith("tree-")])
        self.send_reliable({"t": "quals", "l": [["normal", 0, 1, "cccccc"], ["uncommon", 1, 1, "33e633"], ["rare", 2, 0, "1a66ff"],
                                                ["epic", 3, 0, "b23aff"], ["legendary", 5, 0, "ff7f00"]], "up": 1})
        self.send_item_uses()
        self.inv_sig = None
        self.guns_sig = None
        self.screen = None
        self.send_reliable({"t": "recipes", "l": sorted(RECIPES)})
        self.slots_sig = self.craftable_sig = None
        self.send_slots()
        self.send_quickbar()
        self.send_recipe_details()
        self.send_techs()
        self.map_queue, self.tags_dirty, self.map_si = [], False, None
        self.send_char_logistics()
        self.send_reliable({"t": "ccol", "c": self.char_color})
        self.send_surfaces()
        self.send_planet()
        self.send_clip()
        self.territories_due = True
        self.gear_sent = {}
        if self.die_after is not None:
            self.die_at, self.die_after = self.tick + self.die_after, None
        self.send_mod_shortcuts()
        self.goal_sent = None

    def send_mod_shortcuts(self):
        """mod_shortcuts.lua's `mshort`: none, but with --mod-window a mod's two buttons and two hotkeys."""
        shortcuts, hotkeys = [], []
        if MOD_WINDOW:
            shortcuts = [["mock-give-blueprint", "spawn-item", "blueprint", "", 0, "Mock blueprint", ""],
                         ["mock-overlay", "lua", "", "", 1, "Mock overlay", "mock-overlay"]]
            hotkeys = [["mock-overlay", "CONTROL + SHIFT + O", "", "Toggle the mock overlay"], ["mock-unset", "", "", "Mock without a key"]]
        self.send_reliable({"t": "mshort", "part": 1, "parts": 1, "s": shortcuts, "hk": hotkeys})

    def send_parts(self, kind, records, extra=None):
        parts = max(1, math.ceil(len(records) / RECORDS_PER_MESSAGE))
        for i in range(parts):
            msg = {"t": kind, "part": i + 1, "parts": parts,
                   "l": records[i * RECORDS_PER_MESSAGE:(i + 1) * RECORDS_PER_MESSAGE]}
            if extra:
                msg.update(extra)
            self.send_reliable(msg)

    def chunk_content(self, cx, cy):
        """(tiles run-length, records, surface index, rv) of a generated chunk."""
        rle, last, count = [], None, 0
        for ty in range(cy * CHUNK, cy * CHUNK + CHUNK):
            for tx in range(cx * CHUNK, cx * CHUNK + CHUNK):
                tid = TID[self.tile_at(tx, ty)]
                if tid == last:
                    count += 1
                else:
                    if last is not None:
                        rle += [last, count]
                    last, count = tid, 1
        rle += [last, count]
        records = [self.entities[k].record() for k in self.by_chunk.get((cx, cy), set())]
        # The mod counts changes per chunk (world.lua M.rev); the mock stands in with its content's
        # checksum, which changes whenever the chunk does. A client that kept it gets `same`.
        si = self.surface_index()
        rv = zlib.crc32(json.dumps([rle, records], sort_keys=True).encode()) & 0x7fffffff
        return rle, records, si, rv

    def snapshot(self, cx, cy):
        self.generate_chunk(cx, cy)
        rle, records, si, rv = self.chunk_content(cx, cy)
        have = getattr(self, "have", {}).pop((cx, cy), None)
        if have == (si, rv, len(records)):
            self.send_reliable({"t": "chunk", "cx": cx, "cy": cy, "rs": si, "same": rv})
            return
        parts = max(1, math.ceil(len(records) / ENTITIES_PER_MESSAGE))
        self.send_reliable({"t": "chunk", "cx": cx, "cy": cy, "tiles": rle, "parts": parts, "rs": si, "rv": rv, "n": len(records)})
        for i in range(parts):
            self.send_reliable({"t": "ents", "cx": cx, "cy": cy, "part": i + 1, "parts": parts,
                                "e": records[i * ENTITIES_PER_MESSAGE:(i + 1) * ENTITIES_PER_MESSAGE]})
        if self.client and self.client.get("dc"):
            self.send_decoratives(cx, cy)
        if self.client and self.client.get("cx"):
            self.send_remains(cx, cy)

    def trees_change(self, cx, cy):
        """The trees in the upper half of a chunk lose a third of their leaves, whole again after bare (`tv`, tree_watch.lua)."""
        l, any_tree = [], False
        for k in self.by_chunk.get((cx, cy), set()):
            e = self.entities[k]
            tx, ty = math.floor(e.x), math.floor(e.y)
            if not e.name.startswith("tree-") or ty - cy * CHUNK >= 16:
                continue
            any_tree = True
            state = (e.record()[5]["tv"] >> 13) + 5
            state = 0 if state % 16 < 5 else state
            Entity.sick[(tx, ty)] = state
            if state:
                l += [fixed(e.x) - cx * 8192, fixed(e.y) - cy * 8192, state]
        if any_tree:
            self.send_reliable({"t": "tv", "cx": cx, "cy": cy, "b": 15, "l": l})

    # What lies in a chunk for a client with `cx` (the bridge's remains.lua): a few stumps and dead biters by the start.
    REMAINS = {(-1, 0): [("tree-01-stump", "tree-01", -10.5, 6.5, 0), ("tree-01-stump", "tree-01", -13.5, 8.5, 0),
                         ("small-biter-corpse", "small-biter", -8.25, 12.5, 3), ("small-biter-corpse", "small-biter", -6.5, 13.75, 8)]}

    REMAINS_OFF = False  # the map setting f3d-corpses-streamed turned off (a test sets it)

    def send_remains(self, cx, cy):
        if self.REMAINS_OFF:  # what was told is taken back, marked `off`
            if (cx, cy) in self.REMAINS:
                self.send_reliable({"t": "crp", "cx": cx, "cy": cy, "l": [], "off": 1})
            return
        l = []
        for name, of, x, y, d in self.REMAINS.get((cx, cy), []):
            l += [EID[name], EID[of], round(x * 256), round(y * 256), d, 0]
        if l:
            self.send_reliable({"t": "crp", "cx": cx, "cy": cy, "l": l})

    def decoratives(self, cx, cy):
        """[id, x, y, amount, ...] for the chunk: a few per hundred tiles on Nauvis grass and dirt,
        none under entities, the same every time."""
        if self.surface != "nauvis":
            return []
        taken = set()
        for k in self.by_chunk.get((cx, cy), set()):
            e = self.entities[k]
            taken.add((math.floor(e.x), math.floor(e.y)))
        out = []
        for ly in range(CHUNK):
            for lx in range(CHUNK):
                x, y = cx * CHUNK + lx, cy * CHUNK + ly
                if (x, y) in taken or self.tile_at(x, y) not in ("grass-1", "grass-2", "dirt-1"):
                    continue
                if hash01(x, y, 31) < 0.06:
                    name = DECORATIVE_PROTOS[int(hash01(x, y, 32) * len(DECORATIVE_PROTOS))]
                    out += [DID[name], lx, ly, 1 + int(hash01(x, y, 33) * 3)]
        return out

    def send_decoratives(self, cx, cy):
        flat = self.decoratives(cx, cy)
        per = DECORATIVES_PER_MESSAGE * 4
        parts = max(1, math.ceil(len(flat) / per))
        for i in range(parts):
            self.send_reliable({"t": "dec", "cx": cx, "cy": cy, "part": i + 1, "parts": parts, "l": flat[i * per:(i + 1) * per]})

    def receive(self):
        while True:
            try:
                data, addr = self.sock.recvfrom(65536)
            except BlockingIOError:
                return
            except ConnectionResetError:
                continue  # Windows: an earlier send hit a closed port (client gone)
            if self.rng.random() < self.drop:
                continue
            try:
                msg = json.loads(data)
            except ValueError:
                continue
            if isinstance(msg, dict):
                self.on_message(msg, addr)

    def on_message(self, msg, addr):
        """Like the mod's session.on_packet, which runs each handler inside pcall: a command with
        fields of the wrong type answers with a "Bridge error" msg instead of stopping the mock."""
        if addr in self.extras:
            with self.serving(self.extras[addr]):
                return self.guarded(msg, addr)
        if msg.get("t") == "hello" and self.client is not None and self.client["addr"] != addr:
            return self.add_client(msg, addr)
        self.guarded(msg, addr)

    def guarded(self, msg, addr):
        try:
            self.handle_message(msg, addr)
        except (TypeError, ValueError, KeyError, IndexError, AttributeError, OverflowError) as e:
            print(f"error handling {str(msg.get('t'))[:40]!r}: {e!r}")
            if self.client is not None and self.client["addr"] == addr:
                self.send_now({"t": "msg", "text": f"Bridge error: {e}"[:300]})

    def handle_message(self, msg, addr):
        t = msg.get("t")
        if t in ("build", "drop", "tile", "throw", "fast", "repair"):
            hs = msg.get("hs", 0)  # the held stack's slot: what this spends leaves it first (main_slots)
            self.pay_slot = hs if isinstance(hs, int) and not isinstance(hs, bool) else 0
        if t in self.denied:
            action = DENIED_ACTION.get(t, t)
            self.send_now({"t": "msg", "text": "Your permission group \"Default\" doesn't allow this: " + action.replace("_", " "),
                           "s": "cannot_build", "rf": 1, "pm": [action]})
            return
        if "si" in msg and t in ("build", "blueprint", "decon", "upgrade", "copy", "paste", "tile", "rails"):
            # Planned on the 2D map (session.lua's MAP_OK): from afar, on the surface it shows. The mock has only its own.
            if msg["si"] != self.surface_index():
                return self.refuse_any("You can't build on that surface")
            if t in ("build", "tile", "rails"):
                msg["ghost"] = 1
        if t == "gfx":
            if getattr(self, "mod_gfx", None):
                self.mod_gfx.ask(msg)
            return
        if t == "mux":
            # Only a connected client's, and only with --mux (without it, as a bridge that does not know it: ignored).
            p = msg.get("p")
            if (self.mux_on and self.client is not None and self.client["addr"] == addr and isinstance(p, int)
                    and not isinstance(p, bool) and 1 <= p <= 65535):
                self.mux_ports[addr] = p
                self.client["rl"] = True  # (an older relay says no `rl`)
            return
        if t == "hello":
            Entity.tv = msg.get("tv") == 1  # each tree's own look in its record
            sid = str(msg.get("sid", ""))
            if self.client is None or self.client["sid"] != sid or self.client["addr"] != addr:
                print(f"client {addr[0]}:{addr[1]} connected (session {sid})")
                # (cid: the client's lasting id; the mock keeps no characters of clients that left, kept only)
                self.client = {"addr": addr, "sid": sid, "cid": msg.get("cid"), "last_seen": self.tick,
                               "handshake": self.tick, "resync": -1000,
                               "chat_at": self.tick + 240,
                               "z": msg.get("z") == 1, "dc": msg.get("dc") == 1, "b": msg.get("b") == 1,
                               "bl": msg.get("bl") == 1, "bs": msg.get("bs") == 1, "mg": msg.get("mg") != 0,
                               "lv": msg.get("lv") == 1, "dd": msg.get("dd"), "chr": msg.get("chr"), "bin": binary_version(msg.get("bin")),
                               "rb": msg.get("rb") == 1, "rb_snap": True,
                               "rci": msg.get("rci") == 1,
                               "ie": msg.get("ie") if msg.get("ie") in (1, 2) else 0,
                               "ho": msg.get("ho") == 1, "dq": msg.get("dq") == 1,
                               "lod": msg.get("lod") in (1, True), "fc": msg.get("fc") == 1, "lg": msg.get("lg") == 1,
                               # (sxp: reads packed splitter rows in bs.sx; none here: the mock's belts have no splitters.)
                               "sxp": msg.get("sxp") == 1, "sf": msg.get("sf") == 1, "ss": msg.get("ss") == 1, "gs": msg.get("gs") == 1,
                               "gr": msg.get("gr") == 1,
                               # (sp: predicts the drills' puts; the mock has no drills' schedule, kept only)
                               "sp": msg.get("sp") == 1,
                               # (spm: predicts the machine chains' too; no chains here, kept only)
                               "spm": msg.get("spm") == 1,
                               # (spl: runs the loaders itself; no loaders' schedule here, kept only)
                               "spl": msg.get("spl") == 1,
                               # (wlp: walk_load_prio; mock has no belt_sim walk priority, kept only)
                               "wlp": msg.get("wlp") == 1,
                               # (hp: goes by inserters' hands, `hsw`: False here, so the next hello sends the empty one.)
                               "hp": False,
                               # (sq: carries settled splitter sides on by the rule; the mock has no splitters, kept only)
                               "sq": msg.get("sq") == 1,
                               "cr": msg.get("cr") == 1,
                               # (ef: edge_flow runs; False here, so the next hello sends the empty one)
                               "ef": False, "gh": msg.get("gh") == 1, "pb": msg.get("pb") == 1,
                               "smk": msg.get("smk") == 1, "dr": msg.get("dr") == 1,
                               "sk": msg.get("sk") == 1, "skn": msg.get("skn") == 1, "cx": msg.get("cx") == 1, "spks": msg.get("spks") == 1,
                               "ha": msg.get("ha") == 1, "mst": msg.get("mst") == 1, "mt": msg.get("mt") == 1,
                               "fz_cells": set() if msg.get("fzc") == 1 else None}
                self.client["rl"] = msg.get("rl") == 1  # (through the relay)
                self.speakers_sent = {}
                self.mst_sent = {}
                self.pb = ({}, {}, {})
                self.lanes, self.bs_lanes, self.bs_next, self.bs_groups = {}, {}, {}, {}
                self.bs_src = None
                self.ie_events, self.ie_last_sync, self.ie_prev_p, self.ie_last_hb = [], {}, {}, -100
                self.rate, self.rate_from, self.rate_at = 0, 0, -10 ** 9
                self.photo_until = None
                self.client["clp"] = msg.get("clp") == 1
                self.handshake()
            else:
                self.client["last_seen"] = self.tick
                self.client["rl"] = self.client.get("rl") or msg.get("rl") == 1  # (it stays)
                self.client["z"] = msg.get("z") == 1
                self.client["b"] = msg.get("b") == 1
                self.client["ie"] = msg.get("ie") if msg.get("ie") in (1, 2) else 0
                self.client["ho"] = msg.get("ho") == 1
                self.client["dq"] = msg.get("dq") == 1
                self.client["lg"] = msg.get("lg") == 1
                self.client["ss"] = msg.get("ss") == 1
                self.client["gs"] = msg.get("gs") == 1
                self.client["gr"] = msg.get("gr") == 1
                self.client["gh"] = msg.get("gh") == 1
                self.client["sp"] = msg.get("sp") == 1  # predicts the drills' puts (bridge's sched_noread)
                self.client["spm"] = msg.get("spm") == 1  # and the machine chains' (sched_noread + sched_mach)
                self.client["spl"] = msg.get("spl") == 1  # and the loaders (sched_noread + sched_loader)
                self.client["wlp"] = msg.get("wlp") == 1  # walk_load_prio (kept only)
                self.client["spks"] = msg.get("spks") == 1  # programmable speakers (tick_speakers)
                self.client["calerts"] = msg.get("calerts") == 1  # mods' alerts in `al`; the mock raises none
                bs = msg.get("bs") == 1
                if self.client.get("bl") != (msg.get("bl") == 1) or self.client.get("bs") != bs:
                    self.lanes, self.bs_lanes, self.bs_next, self.bs_groups = {}, {}, {}, {}
                self.client["bl"] = msg.get("bl") == 1
                self.client["bs"] = bs
                self.client["lv"] = msg.get("lv") == 1  # told the counts of chunks it keeps (`kept`)
                self.client["sxp"] = msg.get("sxp") == 1  # reads packed splitter rows (bs.sx)
                self.client["sf"] = msg.get("sf") == 1  # predicts splitter filters with a quality rule
                self.client["clp"] = msg.get("clp") == 1  # joins a copy's parts (send_clip)
                # (hp: goes by inserters' hands. The mock's inserters put nothing on belts, so a client that newly says
                # hp gets one empty `hsw`: the message it must take, no swing in it; optional `bs` holds [unit, stack, ...] pairs.)
                hp = msg.get("hp") == 1
                if hp and not self.client.get("hp"):
                    self.send_now({"t": "hsw", "k": self.tick, "part": 1, "parts": 1, "l": []})
                self.client["hp"] = hp
                # (ef: the runs of the lanes leading out of the square, edge_flow. The mock's belts lead nowhere
                # unsimulated, so a client that newly says ef gets one empty `ef`: the message it must take, no run in it.)
                ef = msg.get("ef") == 1
                if ef and not self.client.get("ef"):
                    self.send_now({"t": "ef", "k": self.tick, "part": 1, "parts": 1, "l": []})
                self.client["ef"] = ef
                if self.client.get("pb") != (msg.get("pb") == 1):
                    self.pb = ({}, {}, {})
                self.client["pb"] = msg.get("pb") == 1  # belt playback (send_playback)
                self.client["sk"] = msg.get("sk") == 1  # stickers (tick_combat)
                self.client["skn"] = msg.get("skn") == 1  # their names as numbers in a list
                if self.client.get("mst") != (msg.get("mst") == 1) or self.client.get("mt") != (msg.get("mt") == 1):
                    self.mst_sent = {}
                self.client["mt"] = msg.get("mt") == 1  # beacons' module tiers
                self.client["mst"] = msg.get("mst") == 1  # machines' status and speed (send_machine_states)
                if (self.client.get("fz_cells") is None) != (msg.get("fzc") != 1):
                    self.client["fz_cells"] = set() if msg.get("fzc") == 1 else None  # frozen machines by cells
                self.client["sq"] = msg.get("sq") == 1  # split_quiet (kept only)
                self.client["ha"] = msg.get("ha") == 1  # an undo entry told again (tell_history), `clip` in parts
                self.client["cx"] = msg.get("cx") == 1  # stumps and corpses with the chunks from now on (send_remains)
                if msg.get("smk") == 1 and not self.client["smk"]:
                    self.send_smoke()  # (session.lua: one that says it later gets the list then)
                self.client["smk"] = msg.get("smk") == 1
                self.client["cr"] = msg.get("cr") == 1  # cert_reads (kept only)
                self.client["lod"] = msg.get("lod") in (1, True)
                self.client["fc"] = msg.get("fc") == 1
                self.client["bin"] = binary_version(msg.get("bin"))  # binary frames (send_raw)
                rb = msg.get("rb") == 1
                if self.client.get("rb") != rb:
                    self.client["rb"] = rb
                    self.client["rb_snap"] = rb
                rci = msg.get("rci") == 1
                if self.client.get("rci") != rci:
                    self.client["rci"] = rci
                    if rci:
                        self._send_robot_cargo()
                    elif self.altc is None:
                        self.send_now({"t": "rc", "l": []})
                # How far it draws decoratives (`dd`): the bridge leaves out the chunks past it (dec_distance);
                # the mock, whose world is small, sends every chunk's as a bridge before it did.
                self.client["dd"] = msg.get("dd")
                self.client["chr"] = msg.get("chr")
                # Mods' windows (mod_gui.lua): off only for a client that says so; the ones drawn go.
                if self.client.get("mg") and msg.get("mg") == 0:
                    self.send_now({"t": "mgui", "ids": [], "l": []})
                    self.mgui_button_sent = False
                self.client["mg"] = msg.get("mg") != 0
                if msg.get("dc") == 1 and not self.client.get("dc"):
                    self.client["dc"] = True
                    self.send_parts("dprotos", [[DID[name], name] for name in DECORATIVE_PROTOS])
                    self.queue = list(self.subs)
                elif msg.get("dc") != 1:
                    self.client["dc"] = False
                if msg.get("w") == 0 and self.tick - self.client["handshake"] > 120:
                    self.client["handshake"] = self.tick
                    self.handshake()
            return
        if self.client is None or self.client["addr"] != addr:
            return
        if t == "lg_info":
            self.send_reliable({"t": "lgd", "lgd": {g: [1, ["iron-plate"]] for g in self.char_logistics["lgs"]}})
            return
        if t == "set_section" and int(msg.get("u", 0) or 0) == 0:
            self.char_section(msg)
            return
        if mock_link.command(self, t, msg):
            return
        if mock_machines.command(self, t, msg):
            return
        if mock_vehicles.command(self, t, msg):
            return
        if self.space.command(t, msg):
            return
        p = self.player
        if t == "bye":
            print("client said bye")
            self.mux_ports.pop(addr, None)
            self.lod_queue = []
            self.nack_ring = [None] * protocol.NACK_RING_SIZE
            self.client = None
        elif t == "sub":
            # Same rules as the mod: newly subscribed chunks are queued nearest first.
            if "w" in msg:
                wanted = square_chunks(msg)
            else:
                wanted = [(int(c[0]), int(c[1])) for c in msg.get("c", []) if isinstance(c, list) and len(c) >= 2]
            old = self.subs
            self.subs = {c: True for c in wanted}
            # As world.lua's `kept` (I18): chunks that left, sent and not queued, noted now (at most
            # MAX_KEPT waiting) and counted KEPT_PER_TICK a tick (tick_kept), as the bridge spreads them:
            # counting a screenshot's 4,000 at once held the mock for seconds, past the client's timeout (L14).
            if self.client and self.client.get("lv"):
                queued = set(self.queue)
                for c in old:
                    if c not in self.subs and c not in queued and c in self.generated \
                            and len(self.kept_queue) < MAX_KEPT:
                        self.kept_queue.append((c, self.surface_index()))
            self.queue = [c for c in self.queue if c in self.subs]
            queued = set(self.queue)  # (a list looked through for each of a 101 x 101 square's chunks took seconds)
            for c in wanted:
                if c not in old and c not in queued:
                    self.queue.append(c)
                    queued.add(c)
            # The client's kept chunks it subscribes to again: [si, cx, cy, rv, n].
            self.have = {}
            for h in msg.get("h", []) if isinstance(msg.get("h"), list) else []:
                if isinstance(h, list) and len(h) >= 5 and all(isinstance(v, int) for v in h[:5]):
                    if (h[1], h[2]) in self.queue:
                        self.have[(h[1], h[2])] = (h[0], h[3], h[4])
        elif t == "focus":
            # As session.lua: 8 to f3d-max-focus-radius (192 by default); optional vr clamped 12..96.
            vr = msg.get("vr")
            self.focus_vr = max(12, min(int(round(float(vr))), 96)) if isinstance(vr, (int, float)) else None
            self.focus = (msg.get("x", 0) / 256, msg.get("y", 0) / 256, max(8.0, min(float(msg.get("r", 32)), 192.0)))
            # pa (Q28, optional): the second small view's square (the locomotive window's camera), [x, y, r] with
            # x, y fixed and r tiles (8..64, as session.lua): its movers go out with the focus's.
            pa = msg.get("pa")
            ok = isinstance(pa, list) and len(pa) >= 3 and all(isinstance(v, (int, float)) and not isinstance(v, bool) for v in pa[:3])
            self.pip = (pa[0] / 256, pa[1] / 256, max(8, min(int(pa[2]), 64))) if ok else None
            # ir (live inserter radius, optional): kept as session.lua does; the mock's hands ignore it.
            ir = msg.get("ir")
            self.live_ir = ir if isinstance(ir, int) and not isinstance(ir, bool) and 0 <= ir <= 128 else None
            was = self.remote_view
            self.remote_view = msg.get("rv") == 1
            if self.remote_view and not was:
                self.send_view_coverage()
        elif t == "resync":
            if msg.get("full") != 1 and isinstance(msg.get("c"), list):
                for c in msg["c"]:
                    if isinstance(c, list) and len(c) >= 2:
                        c = (int(c[0]), int(c[1]))
                        if c in self.subs and c not in self.queue:
                            self.queue.append(c)
                self.smoke_again()
            elif self.tick - self.client["resync"] >= 120:
                self.client["resync"] = self.tick
                if msg.get("full") == 1:
                    self.handshake()
                else:
                    self.queue = list(self.subs)
                    self.smoke_again()
        elif t == "nack":
            r_list = msg.get("r")
            if isinstance(r_list, list):
                seen = set()
                misses = 0
                for r in r_list[:protocol.NACK_MAX_R]:
                    if not (isinstance(r, int) and not isinstance(r, bool) and r > 0):
                        continue
                    if r in seen:
                        continue
                    seen.add(r)
                    entry = self.nack_ring[r % protocol.NACK_RING_SIZE]
                    if entry is not None and entry.get("r") == r:
                        self.send_raw(dict(entry))
                    else:
                        misses += 1
                if misses > 0 and isinstance(msg.get("c"), list):
                    for c in msg["c"]:
                        if isinstance(c, list) and len(c) >= 2 and isinstance(c[0], int) and not isinstance(c[0], bool) \
                                and isinstance(c[1], int) and not isinstance(c[1], bool):
                            cc = (c[0], c[1])
                            if cc in self.subs and cc not in self.queue:
                                self.queue.append(cc)
        elif self.trip and t in ("walk", "mine", "build", "pickup", "enter", "ride"):
            if t != "walk":
                self.refuse_any("Not while flying")
        elif self.in_hub and t in ("walk", "mine", "pickup", "enter", "ride", "plat_board"):
            if t != "walk":
                self.refuse_any("Not from inside the hub")
        elif t == "ride":
            self.start_ride(msg)
        elif t == "walk" and p["vehicle"] is not None:
            pass  # the character sits in a car
        elif t == "walk":
            d, a = msg.get("d", -1), msg.get("a")
            if isinstance(a, (int, float)) and 0 <= a < 1000 and not (isinstance(d, (int, float)) and d < 0):
                # B7: any angle, stepped between its two 8-way neighbours as the mod does
                w = p["walk"]
                err = w[3] if w and len(w) > 2 and self.tick <= w[1] else 0.0
                p["walk"] = [w[0] if w else 0, self.tick + HOLD_TICKS, int(a), err]
            else:
                p["walk"] = (int(d) // 2 * 2 % 16, self.tick + HOLD_TICKS) if isinstance(d, (int, float)) and d >= 0 else None
        elif t == "mine" and msg.get("gi") == 1:
            self.take_ground_item(msg)
        elif t == "mine":
            self.start_mining(msg)
        elif t == "mine_stop":
            p["mining"] = None
            p["mine_at"] = None
        elif t == "repair":
            self.repair_cmd(msg)
        elif t == "pickup":
            p["pickup"] = self.tick + HOLD_TICKS
        elif t == "pickup_stop":
            p["pickup"] = None  # F let go: picks nothing more (puppet.lua M.pickup_stop)
        elif t == "enter":
            self.enter()
        elif t == "couple":
            # connect-train / disconnect-train (driving.lua M.couple): the mock's only vehicle is a car. With `u`
            # (R2, the stock the client points at) one of its train's carriages: coupled already, and the
            # mock doesn't split its one moving train, so nothing changes either way.
            if msg.get("u"):
                target = self.mover_entity(int(msg.get("u", 0)))
                if target is not None and target.name in ("locomotive", "cargo-wagon"):
                    self.refuse_any("Nothing to connect to" if msg.get("c") == 1 else "Nothing to disconnect")
            elif p.get("remote_drive"):
                self.refuse_any("Nothing to connect to" if msg.get("c") == 1 else "Nothing to disconnect")
            else:
                self.refuse_any("Not in a train")
        elif t == "pin_q":
            # QOL M3 (pins.lua): where the pinned movers are now; the mock's are all the player's.
            found, gone = [], []
            for u in msg.get("l", [])[:100] if isinstance(msg.get("l"), list) else []:
                if not isinstance(u, (int, float)) or u <= 0:
                    continue
                e = self.mover_entity(int(u))
                if e is None:
                    gone.append(int(u))
                else:
                    found.append([int(u), int(round(e.x * 256)), int(round(e.y * 256)), self.surface_index()])
            self.send_now({"t": "pinp", "l": found, "g": gone})
        elif t == "drive":
            rd = msg.get("rd")
            if rd == 0:
                p["remote_drive"] = 0
                p["drive"] = None
                self.send_now({"t": "rd", "u": 0})
                return
            if rd == 1:
                unit = int(msg.get("u", 0) or 0)
                loco = next((m for m in self.movers if m["unit"] == unit and m["name"] == "locomotive"), None)
                if loco is None:
                    p["remote_drive"] = 0
                    self.send_now({"t": "rd", "u": 0})
                    return
                if p.get("remote_drive") != unit:
                    p["remote_drive"] = unit
                    self.train["manual"] = True
                    self.send_now({"t": "rd", "u": unit})
            a, steer = msg.get("a", 0), msg.get("s", 0)
            hd = msg.get("hd")
            hd = int(hd) if isinstance(hd, (int, float)) and 0 <= int(hd) < 1000 else None
            if rd == 1:
                hd = None  # as driving.lua: no heading mode for a locomotive
            if a in (1, 2, 3) or steer in (-1, 1) or hd is not None:
                prev = p["drive"]
                a = a if a in (1, 2, 3) else (1 if hd is not None else 0)
                h = msg.get("h") == 1
                # h: the opposite key brakes to a stop and holds there until let go (the mod's driving.lua)
                keep = prev is not None and prev["a"] == a and prev["h"] == h
                p["drive"] = {"a": a, "s": steer if steer in (-1, 1) else 0, "h": h, "hd": hd,
                              "braking": keep and prev["braking"], "held": keep and prev["held"],
                              "until": self.tick + HOLD_TICKS}
                # As driving.lua: a burner vehicle with nothing to burn says so once a drive, with its sound_no_fuel
                # for the client to play (`vsnd`, v032-snd-w3).
                v = p.get("vehicle")
                if prev is None and a in (1, 2) and isinstance(v, dict) and "fuel" in v.get("inv", {}) and not any(v["inv"]["fuel"].values()):
                    self.message("No fuel")
                    self.send_now({"t": "vsnd", "u": v.get("unit", 0), "s": "nf"})
            else:
                p["drive"] = None
        elif t == "build" and (msg.get("sf") == 1 or "si" in msg):
            # Ctrl+Shift+click: a ghost, and trees and rocks in the way marked for deconstruction. From the map: a ghost.
            name = PLACE_RESULT.get(str(msg.get("item", "")), str(msg.get("item", "")))
            if name in EID:
                rec = {"blueprint": {"entities": [{"name": name, "position": {"x": 0, "y": 0}, "direction": int(msg.get("d", 0))}]}}
                self.place_undoably(functools.partial(
                    self.place_blueprint, rec, msg.get("x", 0) / 256, msg.get("y", 0) / 256, 0, msg.get("sf") == 1), msg.get("st"))
        elif t == "build":
            self.build(msg)
        elif t == "rotate":
            target = self.find(msg)
            # R1: Factorio turns only rolling stock standing alone; the mock's carriages are one moving,
            # coupled train (and a car isn't turned by R), so a mover stays as it is.
            if target is not None and target.unit and self.mover_entity(target.unit) is None:
                target.dir = (target.dir + (12 if msg.get("rev") else 4)) % 16
                self._bump_lod_rev(math.floor(target.x / CHUNK), math.floor(target.y / CHUNK))
                self.send_reliable({"t": "upd", "e": target.record()})
                self.record_history({"what": "rotation", "e": target, "rev": bool(msg.get("rev"))})
        elif t in ("bp_get", "bp_set", "bp_page", "bp_lib", "bp_rec", "bp_del", "undo", "redo"):
            self.library_command(t, msg)
        elif t == "craft":
            self.craft(str(msg.get("recipe", "")), int(msg.get("n", 1)))
        elif t == "shoot":
            m = msg.get("m", -1)
            if isinstance(m, int) and m >= 0:
                old = p["shoot"] or {"next": 0}
                p["shoot"] = {"selected": m == 1, "x": msg.get("x", 0) / 256, "y": msg.get("y", 0) / 256,
                              "until": self.tick + HOLD_TICKS, "next": old["next"], "warned": old.get("warned", False)}
            else:
                p["shoot"] = None
        elif t == "gun":
            i = int(msg.get("i", 0)) - 1
            if 0 <= i < len(p["guns"]) and p["guns"][i][0]:
                p["sel"] = i
        elif t == "open":
            self.open_screen(msg)
        elif t == "close":
            self.screen = None
        elif t == "map":
            self.request_map(msg)
        elif t == "lod_sub":
            self.handle_lod_sub(msg)
        elif t == "cmd":
            # console.lua: the commands the bridge runs for its character; Lua never.
            words = str(msg.get("text", "")).lstrip("/").split()
            answers = {"version": ["2.1.23"], "seed": ["123456789"], "time": [f"{self.tick // 60} seconds"],
                       "players": ["Players (0):"], "admins": ["Admins (0):"],
                       "cheat": ["Researched every technology", "Cheat mode is a player's: the bridge's own character has none, so crafting still takes time"],
                       "f3d-status": ["[Zenith] the mock server"]}
            name = words[0] if words else ""
            reply = {"t": "cmdr", "id": int(msg.get("id", 0)), "l": answers.get(name, [])}
            if name == "f3d-debug":
                reply["l"], reply["dbg"] = self.debug_command(words[1:])
            elif name == "f3d-bs" and words[1:2] == ["viewer"]:
                # No simulated lane decisions in the mock. Never present synthetic checks as live.
                reply["l"] = ["Lane activity requires a Factorio bridge"]
                reply["ok"] = 0
            elif name in ("f3d-bs", "f3d-perf") and words[1:3] == ["launch", "reset"]:
                # The launch-session reset Zenith sends at every join (launch_session.lua): the mock keeps no switches.
                reply["l"] = [f"[Zenith] /{name} launch reset: 0 put back"]
            elif name == "f3d-cue":
                # The mock's stand-in for remote.call("zenith", "set_cue", tick): `f3d-cue` (now),
                # `f3d-cue <tick>`, `f3d-cue off`.
                arg = words[1] if len(words) > 1 else "now"
                self.cue = -1 if arg == "off" else (self.tick if arg == "now" else max(-1, int(arg)) if arg.lstrip("-").isdigit() else self.tick)
                self.send_reliable({"t": "cue", "c": self.cue})
                reply["l"] = [f"cue {self.cue}"]
            elif name in self.ADMIN_COMMANDS and self.client.get("rl"):
                reply["l"] = [f"/{name} needs RCON, or Factorio's own console: nobody has shown here to be an admin"]
            elif name not in answers:
                reply["ok"] = 0
            self.send_reliable(reply)
        elif t == "mpress":
            # mod_gui.lua presses a button of a mod with a remote interface (ck); the mock's turns the page.
            if int(msg.get("ix", 0)) == 918:
                self.mgui_page = getattr(self, "mgui_page", 1) + 1
        elif t == "mset":
            # mod_gui.lua sets a mod's element the player changed: the mock's checkbox (919, true/false)
            # and textfield (920, text); a wrong kind of value changes nothing, as in the bridge.
            ix, v = msg.get("ix"), msg.get("v")
            values = self.__dict__.setdefault("mgui_values", {919: False, 920: ""})
            if ix == 919 and isinstance(v, bool):
                values[919] = v
            elif ix == 920 and isinstance(v, str):
                values[920] = v[:200]
        elif t == "unghost":
            x, y = msg.get("x", 0) / 256, msg.get("y", 0) / 256
            hit = next((e for e in list(self.entities.values()) if e.type == "entity-ghost"
                        and e.box()[0] <= x <= e.box()[2] and e.box()[1] <= y <= e.box()[3]), None)
            if hit is not None:
                self.remove(hit)
            self.send_now({"t": "unghost", "q": int(msg.get("q", 0)), "n": 1 if hit is not None else 0})
        elif t == "pick":
            # map.lua's pick: the entity under a point of the map (nearest centre; the mock has no
            # selection priorities), or nothing.
            x, y = msg.get("x", 0) / 256, msg.get("y", 0) / 256
            r = min(12.0, max(0.05, msg.get("r", 0) / 256))
            map_only = int(msg.get("map", 0)) == 1
            hits = [e for e in list(self.entities.values()) if e.unit and e.type not in ("entity-ghost", "resource")
                    and (not map_only or e.type in ("train-stop", "locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon"))
                    and e.box()[0] <= x + r and x - r <= e.box()[2] and e.box()[1] <= y + r and y - r <= e.box()[3]]
            hit = min(hits, key=lambda e: (e.x - x) ** 2 + (e.y - y) ** 2, default=None)
            out = {"t": "pick", "q": int(msg.get("q", 0))}
            if hit is not None:
                out.update({"u": hit.unit, "p": EID[hit.name], "x": fixed(hit.x), "y": fixed(hit.y)})
            self.send_now(out)
        elif t == "hinfo":
            self.send_now(self.hover_info(msg))
        elif t == "rpatch":
            self.send_now(self.resource_patch(msg))
        elif t == "view":
            # session.lua's view: the remote view looks at another surface. The mock moves its one
            # world there (and the character with it, unlike the mod) and back on si 0.
            si = int(msg.get("si", 0) or 0)
            names = {1: "nauvis", 2: "platform"} | {3 + i: n for i, n in enumerate(PLANETS)}
            name = names.get(si)
            viewing = getattr(self, "viewing_from", None)
            if name and name != (viewing or (self.surface,))[0] and si != self.surface_index():
                if viewing is None:
                    self.viewing_from = (self.surface, self.player["x"], self.player["y"])
                self.switch_surface(name, msg.get("x", 0) / 256, msg.get("y", 0) / 256, view=True)
            elif viewing is not None and (si == 0 or name == viewing[0]):
                self.viewing_from = None
                self.switch_surface(*viewing)
        elif t == "rate":
            level = msg.get("l")
            level = max(0, min(3, int(level))) if isinstance(level, (int, float)) else 0
            if level != getattr(self, "rate", 0):
                self.rate_from, self.rate_at = getattr(self, "rate", 0), self.tick
            self.rate = level
        elif t == "bre":
            # belt_sim.lua's resend: lanes the client has otherwise are read (sent with lm) again,
            # or checked via pc/sl when optional lv <= 3.
            l = msg.get("l", []) if isinstance(msg.get("l"), list) else []
            lv = msg.get("lv") if isinstance(msg.get("lv"), list) else []
            bre_set = getattr(self, "bs_bre", set())
            bre_lv = getattr(self, "bs_bre_lv", {})
            for idx, key in enumerate(l[:512]):
                if isinstance(key, int) and not isinstance(key, bool):
                    level = lv[idx] if idx < len(lv) and isinstance(lv[idx], int) and not isinstance(lv[idx], bool) and 1 <= lv[idx] <= 5 else 5
                    bre_set.add(key)
                    bre_lv[key] = max(bre_lv.get(key, 0), level)
            self.bs_bre = bre_set
            self.bs_bre_lv = bre_lv
        elif t == "gre":
            # belt_sim_group_read.lua's ask: groups read whole in the next update (at most 32 a message, once each).
            q = self.__dict__.setdefault("bs_gre", [])
            for gid in [] if msg.get("u") == 1 else (msg.get("l", []) if isinstance(msg.get("l"), list) else [])[:32]:
                if isinstance(gid, int) and gid not in q and len(q) < 128:
                    q.append(gid)
        elif t == "bfar":
            self.far_r = max(0, min(1024, int(msg.get("r", 0) or 0)))
            n = msg.get("n")
            self.near_r = max(0, min(640, int(n))) if isinstance(n, (int, float)) else None  # belt_items.lua's MAX_NEAR
            m = msg.get("m")
            self.bi_cap = max(200, min(100000, int(m))) if isinstance(m, (int, float)) and m > 0 else None
            # --belt-fullsim: the simulated radius (0 or absent: off), never under n; the bridge's storage.f3d.fs_r.
            fs = msg.get("fs")
            self.fs_r = max(self.near_r or 0, min(640, int(fs))) if isinstance(fs, (int, float)) and fs > 0 else None
            self.far_st = msg.get("st") == 1  # far-static: each far chunk once (send_far_belts)
        elif t == "bfr":
            c = msg.get("c") if isinstance(msg.get("c"), list) else []
            dirty = self.__dict__.setdefault("far_dirty", set())
            for i in range(0, min(len(c), 512) - 1, 2):
                if isinstance(c[i], (int, float)) and isinstance(c[i + 1], (int, float)):
                    dirty.add((int(c[i]), int(c[i + 1])))
        elif t == "photo":
            self.photo_until = self.tick + PHOTO_LAPSE if msg.get("on") == 1 else None
        elif t == "ups":
            # The bridge governor's report (gov.lua): the last one, kept with this client.
            if self.client is not None:
                self.client["ups"] = {"h": 1 if msg.get("h") == 1 else 0, "tick": self.tick}
        elif t == "budget":
            u = msg.get("u")
            if isinstance(u, (int, float)) and u == u:
                self.work_budget = max(WORK_BUDGET_FLOOR, min(WORK_BUDGET_CEILING, int(u)))
        elif t == "mtr":
            si = msg.get("si") if isinstance(msg.get("si"), int) else self.surface_index()
            cars = []
            car_ids = []
            vehicles = []
            if si == self.surface_index():
                for m in self.movers:
                    if m["kind"] == "train":
                        x, y, o = self.mover_state(m)
                        colour = 0xEB1200 if m["name"] == "locomotive" else 0x9A9A9A
                        cars += [round(x * 256), round(y * 256), round(o * 1000) % 1000, round(5.8 * 256), round(1.8 * 256), colour]
                        car_ids.append(EID.get(m["name"], 0))
                    elif m["name"] in ("car", "tank", "spidertron"):
                        # map.lua's `v`: cars, tanks and spidertrons (sizes: their collision boxes).
                        x, y, o = self.mover_state(m)
                        length, width = {"car": (2.0, 1.4), "tank": (3.0, 1.8), "spidertron": (2.0, 2.0)}[m["name"]]
                        vehicles += [round(x * 256), round(y * 256), round(o * 1000) % 1000, round(length * 256),
                                     round(width * 256), EID.get(m["name"], 0)]
            # As map.lua: the surface's radars (the mock's world is the one shown), and on the
            # platform (surface 2 in send_surfaces) everything seen.
            reply = {"t": "mtr", "si": si, "part": 1, "parts": 1, "l": cars, "lp": car_ids, "v": vehicles,
                     "cov": self.radars() if si == self.surface_index() and self.surface != PLATFORM_SURFACE else []}
            if si == 2:
                reply["all"] = 1
            self.send_now(reply)
        elif t == "mrp":
            # map.lua's roboport listing (H13): every roboport on the surface, in one part here.
            si = msg.get("si") if isinstance(msg.get("si"), int) else self.surface_index()
            ports = []
            if si == self.surface_index():
                for x, y, lr, cr in self.roboports():
                    ports += [fixed(x), fixed(y), fixed(lr), fixed(cr)]
            self.send_now({"t": "mrp", "si": si, "q": (int(msg["q"]) if isinstance(msg.get("q"), int) else 0), "part": 1, "last": 1, "l": ports})
        elif t == "lpad":
            # Where the map centres on switching to a planet (H23): its landing pad.
            si = msg.get("si") if isinstance(msg.get("si"), int) else 0
            out = {"t": "lpad", "si": si, "q": (int(msg["q"]) if isinstance(msg.get("q"), int) else 0)}
            if si == self.surface_index():
                ents = self.entities
            elif si == 1:
                ents = self.worlds.get("nauvis", {}).get("entities", {})
            else:
                ents = {}
            pads = sorted((e for e in ents.values() if e.type == "cargo-landing-pad"), key=lambda e: e.unit)
            if pads:
                out["x"], out["y"] = fixed(pads[0].x), fixed(pads[0].y)
            self.send_now(out)
        elif t == "tag_add":
            x, y = msg.get("x"), msg.get("y")
            si = msg.get("si") if msg.get("si") in self.surface_tags else self.surface_index()
            self.surface_tags.setdefault(si, [])
            if isinstance(x, (int, float)) and isinstance(y, (int, float)):
                if si == self.surface_index() and (math.floor(x / 256 / CHUNK), math.floor(y / 256 / CHUNK)) not in self.charted:
                    self.refuse_any("Can't put a tag there (not charted yet?)")
                else:
                    icon = msg.get("icon") if isinstance(msg.get("icon"), list) and len(msg["icon"]) == 2 else ["", ""]
                    self.next_tag += 1
                    self.surface_tags[si].append([self.next_tag, int(x), int(y), str(msg.get("text", "")), str(icon[0]), str(icon[1])])
                self.tags_dirty = True
        elif t == "tag_del":
            for si, tags in self.surface_tags.items():
                self.surface_tags[si] = [tag for tag in tags if tag[0] != msg.get("id")]
            self.tags_dirty = True
        elif t == "tag_move":
            # map.lua's move_tag (M5): the same tag at the new place, onto charted ground only.
            x, y = msg.get("x"), msg.get("y")
            if isinstance(x, (int, float)) and isinstance(y, (int, float)):
                for si, tags in self.surface_tags.items():
                    for tag in tags:
                        if tag[0] == msg.get("id"):
                            if si == self.surface_index() and (math.floor(x / 256 / CHUNK), math.floor(y / 256 / CHUNK)) not in self.charted:
                                self.message("Can't put a tag there (not charted yet?)")
                            else:
                                tag[1], tag[2] = int(x), int(y)
            self.tags_dirty = True
        elif t == "msearch":
            self.send_now(self.map_search(msg))
        elif t in ("set_requests", "set_storage_filter"):
            self.chest_command(t, msg)
        elif t == "set_char_color":
            c = msg.get("c")
            if isinstance(c, list) and len(c) >= 3:
                self.char_color = [max(0, min(255, int(v))) for v in c[:3]]
                self.send_reliable({"t": "ccol", "c": self.char_color})
        elif t == "set_char_requests":
            cl = self.char_logistics
            if isinstance(msg.get("l"), list):
                target = next((sec for sec in cl["sec"] if not sec["g"]), None)
                if target is None:
                    target = {"i": len(cl["sec"]) + 1, "g": "", "on": 1, "m": 1, "man": 1, "f": []}
                    cl["sec"].append(target)
                for sec in cl["sec"]:
                    sec["f"] = []
                target["f"] = [[r[0], "normal", int(r[1]), int(r[2]), "", -1] for r in msg["l"]
                               if isinstance(r, list) and len(r) >= 3 and r[0] in ITEM_PROTOS]
            for key in ("on", "trash"):
                if key in msg:
                    cl[key] = 1 if msg[key] in (1, True) else 0
            self.send_char_logistics()
        elif t == "land":
            pf = self.platform
            if self.trip:
                self.refuse_any("You're already on your way")
            elif self.surface in PLANETS or pf["loc"] not in PLANETS:
                self.refuse_any("Land from a platform that is stopped at a planet")
            else:
                self.message(f"Going down to {pf['loc']} in a cargo pod")
                self.in_hub = False
                p = self.player
                p.update(x=HUB_HATCH[0] - 2.0, y=0.0)
                self.trip = {"legs": RIDE_DOWN, "leg": 0, "t": 0, "up": True, "ground": (0.0, 0.0), "unit": self._unit(),
                             "to": pf["loc"], "land": (0.5, 0.5), "start": (p["x"], p["y"])}
        elif t in ("plat_pause", "plat_board", "plat_del", "plat_name"):
            self.platform_command(t, msg)
        elif t in ("set_schedule", "train_go", "train_mode", "set_stop", "set_interrupts", "rename_interrupt", "train_temp",
                   "train_add_stop", "train_station", "train_access"):
            self.train_command(t, msg)
        elif t == "trains_list":
            self.send_train_list()
        elif t == "stations_list":
            self.send_station_list()
        elif t == "train_path":
            self.send_train_path(msg)
        elif t == "train_mode_id":
            if msg.get("id") == self.train["id"]:
                self.train["manual"] = msg.get("auto") not in (1, True)
                self.send_train_list()
            else:
                self.refuse_any("No such train")
        elif t in ("pedia_index", "sig_index", "pedia", "lnets", "lnet", "lnet_find", "set_lnet_name"):
            self.info_command(t, msg, (ENTITY_PROTOS, ITEM_PROTOS, FLUID_PROTOS, TILE_PROTOS, RECIPES, TECHS, PLANETS))
        elif t in ("drop", "fast", "paste_settings", "flip", "copy", "paste", "alt", "altc", "chat", "stats", "tile", "tile_mine", "throw", "rails"):
            self.world_control(t, msg)
        elif t == "toggle_entity":
            self.toggle_entity(msg)
        elif t == "pedia_locked":
            self.send_pedia_locked(msg)
        elif t == "clip_cycle":
            # B3: the next (1) or previous (-1) copy of the last 20, round at the ends, as the mod's history.
            if not self.clip_history:
                self.message("The clipboard is empty")
                if clip_number(msg.get("q")):
                    self.send_clip(clip_number(msg["q"]))
            else:
                self.clip_at = (self.clip_at + (1 if msg.get("s") == -1 else -1)) % len(self.clip_history)
                self.clipboard = self.clip_history[-1 - self.clip_at]
                self.clip_q = clip_number(msg.get("q"))
                self.send_clip()
        elif t == "clip_get":
            self.send_clip(clip_number(msg.get("q")))
        elif t == "alov":
            self.send_now(self.overview_message())
        elif t == "bonuses":
            self.send_now({"t": "bonus", "l": [["inserter_stack_size_bonus", 1, ["inserter", "fast-inserter"]],
                                               ["mining_drill_productivity_bonus", 0.2, ["electric-mining-drill", "burner-mining-drill"]],
                                               ["ammo_damage:bullet", 0.8, ["firearm-magazine", "piercing-rounds-magazine"]],
                                               ["gun_speed:bullet", 1.1, ["firearm-magazine", "piercing-rounds-magazine"]],
                                               ["turret_attack:gun-turret", 0.4, ["gun-turret"]],
                                               ["recipe_productivity:steel-plate", 0.2, ["steel-plate"]]]})
        elif t == "perms":
            self.send_now({"t": "perms", "me": "Default", "on": 1, "l": [["Default", ["Alice"]], ["Admin", []]]})
        elif t == "wfacts":
            if msg.get("m") == 1:
                self.send_now({"t": "wfacts", "part": 1, "parts": 1, "ml": [["base", "2.1.28"], ["space-age", "2.1.28"]]})
            self.send_now({"t": "wfacts", "tk": 5184000, "vis": ["nauvis"], "un": ["nauvis", "vulcanus"], "pf": 1, "rk": 3,
                           "rd": 87, "rt": 254, "rc": "rocket-silo", "won": 0,
                           "sp": [["automation-science-pack", 1], ["logistic-science-pack", 1], ["chemical-science-pack", 0]]})
        elif t in ("set_inserter", "set_splitter", "set_loader", "set_editor_entity", "set_bar", "set_switch", "set_panel", "set_cc", "set_color",
                   "set_speaker", "set_pump", "set_targets", "set_lamp", "set_desc"):
            self.entity_setting(t, msg)
        elif t in ("wire", "wire_clear"):
            self.wire_command(t, msg)
        elif t == "set_cb":
            sc = self.screen
            entity = self.entities.get(sc["unit"]) if sc and int(msg.get("u", 0)) == sc["unit"] else None
            m = self.machine(entity) if entity else None
            if m is None or "cb" not in m or not isinstance(msg.get("cb"), dict):
                self.refuse_any("That isn't a combinator")
            else:
                m["cb"] = msg["cb"]
                sc["due"] = self.tick
                if self.refresh_op(entity) and self.watched(entity):
                    self.send_reliable({"t": "upd", "e": entity.record()})
        elif t in ("set_recipe", "take", "put"):
            self.screen_command(t, msg)
        elif t == "modreq":
            self.module_request(msg)
        elif t == "move":
            self.move(msg)
        elif t == "xfer":
            self.xfer(msg)
        elif t in ("blueprint", "decon", "upgrade"):
            self.planner(t, msg)
        elif t in ("eq_put", "eq_take", "eq_move", "eq_toggle", "respawn"):
            self.gear_command(t, msg)
        elif t == "sort":
            role = str(msg.get("inv", "main"))
            if role == "main":
                old = self.main_slots()
                self.layout = [None] * MAIN_SLOTS
                inv = self.player["inventory"]
                self.player["inventory"] = dict(sorted(inv.items()))
                self.planners_moved(old, self.main_slots())
                self.send_slots()
            elif role in ("chest", "cargo", "trunk", "trash") and self.screen and int(msg.get("u", 0)) == self.screen["unit"]:
                entity = self.entities.get(self.screen["unit"])
                m = self.machine(entity) if entity is not None else None
                if m is not None and role in m["inv"]:
                    m["inv"][role] = dict(sorted(m["inv"][role].items()))
                    self.screen["due"] = self.tick
        elif t == "rblk":
            units = msg.get("u") or []
            rows = [[int(u), 1] for u in (units[:256] if isinstance(units, list) else []) if isinstance(u, (int, float))]
            self.send_now({"t": "rblk", "b": rows})
        elif t == "inv_filter":
            i, item = int(msg.get("i", 0)), str(msg.get("item", ""))
            if "u" in msg:
                self.filter_open_slot(msg, item)
            elif 1 <= i <= MAIN_SLOTS:
                if item:
                    self.filters[i] = item
                else:
                    self.filters.pop(i, None)
                self.slots_sig = None
                self.send_slots()
        elif t in ("filter_copy", "filter_paste"):
            # I1: the main inventory's, or an open wagon's or trunk's slot.
            i = int(msg.get("i", 0))
            if msg.get("inv") in ("cargo", "trunk"):
                if t == "filter_copy":
                    m = self.open_machine(msg)
                    if m is not None and msg["inv"] in m["inv"]:
                        self.filter_clip = [m.get("filters", {}).get(i, "")]
                elif self.filter_clip is not None:
                    self.filter_open_slot(msg, self.filter_clip[0])
            elif str(msg.get("inv", "main")) == "main" and 1 <= i <= MAIN_SLOTS:
                if t == "filter_copy":
                    self.filter_clip = [self.filters.get(i, "")]
                elif self.filter_clip is not None:
                    if self.filter_clip[0]:
                        self.filters[i] = self.filter_clip[0]
                    else:
                        self.filters.pop(i, None)
                    self.slots_sig = None
                    self.send_slots()
        elif t in ("qb_set", "qb_sel", "qb_page"):
            self.quickbar_command(t, msg)
        elif t == "cancel_craft":
            self.cancel_craft(int(msg.get("i", 0)), int(msg.get("n", 1)))
        elif t == "research":
            name = str(msg.get("name", ""))
            if name not in TECHS or name in self.researched:
                self.refuse_any(f"Can't research {name}")
            else:
                self.queue_research(name)
            self.send_research_status()
        elif t == "research_cancel":
            name = str(msg.get("name", ""))
            if name == self.research:
                self.research = self.research_queue.pop(0) if self.research_queue else None
                self.research_progress = 0
            elif name in self.research_queue:
                self.research_queue.remove(name)
            self.send_research_status()
        elif t == "research_move":
            self.move_research(msg.get("name"), msg.get("to"))
            self.send_research_status()

    # --- the character --------------------------------------------------------------------

    def toggle_entity(self, msg):
        """QOL E2 (ui_actions.lua M.toggle_entity): Factorio's "Toggle entity" over a constant combinator (its
        on/off), a power switch, or the mock's train's locomotive (automatic / manual); anything else stays."""
        target = self.find(msg)
        if target is None:
            return
        if target.name == "locomotive":
            self.train["manual"] = not self.train["manual"]
            return self.send_train_list()
        m = self.machine(target) if target.type in ("constant-combinator", "power-switch") else None
        if m is None:
            return
        if target.type == "power-switch":
            m["sw"] = 0 if m.get("sw") == 1 else 1
        elif isinstance(m.get("cb"), dict):
            m["cb"]["enabled"] = not m["cb"].get("enabled", True)
        if self.screen is not None and self.screen.get("unit") == target.unit:
            self.screen["due"] = self.tick

    def send_pedia_locked(self, msg):
        """QOL E5 (pedia.lua M.locked): Factoriopedia's "Show unresearched"; the mock's technologies not yet
        researched are what it hides (or lists when `all` is 1 so locked slots can be tinted red)."""
        if msg.get("hide") in (0, 1):
            self.pedia_hide = msg["hide"] == 1
        hide = getattr(self, "pedia_hide", False)
        want_all = msg.get("all") == 1
        l = [["technology", name] for name in sorted(TECHS) if name not in self.researched] if (hide or want_all) else []
        extra = {"hide": 1 if hide else 0}
        if want_all:
            extra["all"] = 1
        self.send_parts("plock", l, extra)

    def find(self, msg):
        unit = int(msg.get("u", 0))
        if unit:
            return self.entities.get(unit) or self.mover_entity(unit)
        return self.entities.get((int(msg.get("p", 0)), int(msg.get("x", 0)), int(msg.get("y", 0))))

    def message(self, text):
        self.send_now({"t": "msg", "text": text})

    def refuse(self, text, ls=None):
        """v032-snd-w2: a refused build or an action out of reach, as puppet.refuse: the `msg` with `s`, the
        utility sound the client plays with it, and `ls` Factorio's own words for it when there are any."""
        self.send_now({"t": "msg", "text": text, "s": "cannot_build", **({"ls": ls} if ls else {})})

    def refuse_any(self, text):
        """v032-snd-w2b: every other refused action, as puppet.refuse_any: `s` and `rf` = 1 (silent with the
        client's --action-sounds=build)."""
        self.send_now({"t": "msg", "text": text, "s": "cannot_build", "rf": 1})

    def take_ground_item(self, msg):
        """J18: the right button on an item lying on the ground picks it up at once, as the mod does: the
        one nearest the point within 0.25 tiles, in reach."""
        p = self.player
        x, y = msg.get("x"), msg.get("y")
        if not isinstance(x, (int, float)) or not isinstance(y, (int, float)):
            return
        x, y = x / 256, y / 256
        near = [g for g in self.ground if abs(g[1] - x) <= 0.25 and abs(g[2] - y) <= 0.25]
        if not near:
            return
        g = min(near, key=lambda g: math.hypot(g[1] - x, g[2] - y))
        if math.hypot(g[1] - p["x"], g[2] - p["y"]) > 11.5:
            self.message("Out of reach")
            return
        self.ground.remove(g)
        p["inventory"][g[0]] = p["inventory"].get(g[0], 0) + 1

    def start_mining(self, msg):
        p = self.player
        ox, oy = msg.get("ox"), msg.get("oy")
        swept = isinstance(ox, (int, float)) and isinstance(oy, (int, float)) and abs(ox) <= 64 * 256 and abs(oy) <= 64 * 256
        if swept:
            # J26: where the client's cursor is from the character; the sweep (tick_player) follows it.
            p["mine_at"] = (ox / 256, oy / 256, self.tick + HOLD_TICKS)
        target = None if msg.get("n") == 1 else self.find(msg)
        m = p["mining"]
        if target is None:
            if swept and m:
                m["until"] = self.tick + HOLD_TICKS
            elif not swept:
                p["mining"] = None
            return
        if m and (m["entity"] is target or (target.unit and m["entity"].unit == target.unit)):
            m["until"] = self.tick + HOLD_TICKS
            return
        at = self.sweep_point()
        if at and m and m["entity"].key() in self.entities and self.box_has(m["entity"], at) and not self.box_has(target, at):
            m["until"] = self.tick + HOLD_TICKS  # the client saw the one before; the point's stays
            return
        if math.hypot(target.x - p["x"], target.y - p["y"]) > (2.8 if target.type == "resource" else 11.5):
            self.message("Out of reach")
            return
        if target.type in ("entity-ghost", "tile-ghost"):
            # Removed at once, as the mod does (no mining time, nothing to the inventory).
            p["mining"] = None
            self.remove(target)
            return
        seconds = MINING_SECONDS.get(target.type, 0.5)
        p["mining"] = {"entity": target, "progress": 0, "time": int(seconds * TICKS_PER_SECOND), "until": self.tick + HOLD_TICKS}

    def sweep_point(self):
        p = self.player
        h = p.get("mine_at")
        if not h:
            return None
        if self.tick > h[2]:
            p["mine_at"] = None
            return None
        return (p["x"] + h[0], p["y"] + h[1])

    @staticmethod
    def box_has(e, at):
        x1, y1, x2, y2 = e.box()
        return x1 <= at[0] <= x2 and y1 <= at[1] <= y2

    def sweep(self):
        """J26, as the mod's sweep: while the button is held the target is what is under the cursor's
        point from the character, a new one from nothing, none keeping the progress but not mining."""
        p = self.player
        at = self.sweep_point()
        if not at:
            return
        m = p["mining"]
        if m and (m["entity"].type in SWEEP_SKIP or self.box_has(m["entity"], at)):
            m.pop("paused", None)
            return
        best = None
        for e in self.entities_at(at[0], at[1]):
            if e.type in SWEEP_SKIP:
                continue
            rank = (e.type == "resource", (e.box()[2] - e.box()[0]) * (e.box()[3] - e.box()[1]))
            if best is None or rank < best[0]:
                best = (rank, e)
        e = best[1] if best else None
        if e is not None and math.hypot(e.x - p["x"], e.y - p["y"]) <= (2.8 if e.type == "resource" else 11.5):
            seconds = MINING_SECONDS.get(e.type, 0.5)
            p["mining"] = {"entity": e, "progress": 0, "time": int(seconds * TICKS_PER_SECOND), "until": p["mine_at"][2]}
        elif m and m["entity"].key() in self.entities:
            m["paused"] = True
        else:
            p["mining"] = None

    def pick_items(self, p, inv):
        """F (`pickup`), as puppet.lua's tick_pick_items: every item within PICKUP_DISTANCE on the ground and on
        the belts, nearest first, at most PICKS_PER_TICK a tick, said at once (`pku`); a belt's lanes change with
        it (the next bs update sends them, their items being others now)."""
        x, y = p["x"], p["y"]
        cands = [(math.hypot(g[1] - x, g[2] - y), 0, 0, g) for g in self.ground]
        for uid, name, bx, by in self.belt_items() + self.belt_field_items():
            cands.append((math.hypot(bx - x, by - y), self.lane_key(bx, by), uid, (name, bx, by)))
        cands = sorted((c for c in cands if c[0] <= PICKUP_DISTANCE), key=lambda c: c[:3])[:PICKS_PER_TICK]
        if not cands:
            return
        taken = getattr(self, "belt_taken", set())
        self.belt_taken = taken
        l = []
        for _, key, uid, what in cands:
            name, ix, iy = what
            if key:
                taken.add(uid)
                n = self.belt_stack(uid)
            else:
                self.ground.remove(what)
                n = 1
            inv[name] = inv.get(name, 0) + n
            l.append([name, n, fixed(ix), fixed(iy), key, uid, 0, IID[name]])
        self.send_now({"t": "pku", "k": self.tick, "l": l[:32]})

    def finish_mining(self, target):
        """Mines `target` (returns whether to keep mining it), and says so at once as the mod's
        puppet.lua does (`mnd`, J20): where it was, whether it is gone, the items it gave."""
        before = dict(self.player["inventory"])
        keep = self._mine_one(target)
        inv = self.player["inventory"]
        gained = sorted(([k, v - before.get(k, 0)] for k, v in inv.items() if v > before.get(k, 0)), key=lambda r: -r[1])
        self.send_now({"t": "mnd", "u": target.unit, "p": EID[target.name], "x": fixed(target.x), "y": fixed(target.y),
                       "g": 0 if target.key() in self.entities else 1, "l": gained[:8]})
        return keep

    def _mine_one(self, target):
        inv = self.player["inventory"]
        if target.type == "resource":
            inv[target.name] = inv.get(target.name, 0) + 1
            target.extra["a"] -= 1
            if target.extra["a"] <= 0:
                self.remove(target, by="p")
                return False
            if self.watched(target):
                self.send_reliable({"t": "upd", "e": target.record()})
            return True
        item, count = ITEM_YIELD.get(target.type, (target.name, 1))
        inv[item] = inv.get(item, 0) + count
        if target.unit and self.entities.get(target.key()) is not target:
            # A train carriage or car (issue #10): it leaves the movers; the rails under it stay.
            self.movers = [m for m in self.movers if m["unit"] != target.unit]
            return False
        self.remove(target, by="p")
        return False

    def build_demo(self, x, y):
        """--build-demo: tiles and a rail to look at near (x, y), as tiles.lua and the planner lay them."""
        x0, y0 = math.floor(x) - 9, math.floor(y) + 3
        for dy in range(4):
            for dx in range(5):
                self.tile_overrides[(x0 + dx, y0 + dy)] = "concrete"
            self.tile_overrides[(x0 + 5, y0 + dy)] = "hazard-concrete-left"
            self.tile_overrides[(x0 - 1, y0 + dy)] = "stone-path"
        for dy in range(3):
            for dx in range(3):
                self.add(Entity(self._unit(), "tile-ghost", x0 + 7.5 + dx, y0 + 0.5 + dy, 0, {"tg": TID["concrete"]}))
        rx, ry = math.floor((x + 8) / 2) * 2 + 1, math.floor((y + 6) / 2) * 2 + 1
        for k in range(3):
            self.add(Entity(self._unit(), "straight-rail", rx, ry + 2 * k, 0))

    def send_item_uses(self):
        """`iuse`: tiles, capsules, the rail planner and the belts' and pipes' undergrounds."""
        uses = []
        for item, (tile, other, water) in sorted(TILE_ITEMS.items()):
            on = sorted(TID[n] for n, _ in TILE_PROTOS if n != tile and (n in WATER_TILES) == water)
            uses.append([item, "t", tile, other, on])
        for item, (kind, rng, radius) in sorted(CAPSULES.items()):
            uses.append([item, "c", kind, rng, radius, CAPSULE_COOLDOWN])
        uses += [["rail", "r", "rail-support", 1], ["transport-belt", "b", "underground-belt"],
                 ["fast-transport-belt", "b", "underground-belt"], ["pipe", "p", "pipe-to-ground"]]
        uses += [[item, "m", cat] for item, cat in sorted(MODULES.items())]
        uses.append(["repair-pack", "h", REPAIR_SPEED, REPAIR_DURABILITY])
        self.send_reliable({"t": "iuse", "part": 1, "parts": 1, "l": uses})

    @staticmethod
    def brush(x, y, n):
        if n % 2:
            x0, y0 = math.floor(x) - (n - 1) // 2, math.floor(y) - (n - 1) // 2
        else:
            x0, y0 = math.floor(x + 0.5) - n // 2, math.floor(y + 0.5) - n // 2
        return [(x0 + dx, y0 + dy) for dy in range(n) for dx in range(n)]

    def place_tiles(self, msg):
        """Like tiles.lua: the item's tile under the brush where it may go, one item each; ghosts
        are tile-ghost entities. Tiles laid over a placed tile hand that one's item back."""
        item = str(msg.get("item", ""))
        if item not in TILE_ITEMS:
            return self.refuse_any(f"Can't place {item} as tiles")
        tile, other, water = TILE_ITEMS[item]
        if msg.get("r") == 1 and other:
            tile = other
        n = max(1, min(32, int(msg.get("n", 1))))
        inv, p = self.player["inventory"], self.player
        changed, undo = [], []
        for tx, ty in self.brush(msg.get("x", 0) / 256, msg.get("y", 0) / 256, n):
            old = self.tile_at(tx, ty)
            if old == tile or (old in WATER_TILES) != water:
                continue
            if msg.get("ghost") == 1:
                self.add(Entity(self._unit(), "tile-ghost", tx + 0.5, ty + 0.5, 0, {"tg": TID[tile]}), announce=True)
                undo.append({"x": tx, "y": ty, "new": tile, "old": old, "ghost": True, "nm": tile})
                continue
            if inv.get(item, 0) < 1 or math.hypot(max(abs(tx + 0.5 - p["x"]) - 0.5, 0), max(abs(ty + 0.5 - p["y"]) - 0.5, 0)) > 10:
                continue
            inv[item] -= 1
            back = next((i for i, (t, o, _) in TILE_ITEMS.items() if old in (t, o)), None)
            if back:
                inv[back] = inv.get(back, 0) + 1
            self.tile_overrides[(tx, ty)] = tile
            changed.append((tx, ty))
            undo.append({"x": tx, "y": ty, "new": tile, "old": old, "nm": tile})
        self.send_tile_changes(changed)
        if undo:
            self.record_history({"what": "tiles", "list": undo}, msg.get("st"))

    def mine_tiles(self, msg):
        """Like tiles.lua: placed tiles under the brush back to the inventory, the ground back."""
        n = max(1, min(32, int(msg.get("n", 1))))
        inv, changed, undo = self.player["inventory"], [], []
        for tx, ty in self.brush(msg.get("x", 0) / 256, msg.get("y", 0) / 256, n):
            for e in list(self.entities_at(tx + 0.5, ty + 0.5)):
                if e.type == "tile-ghost":
                    self.remove(e)
                    name = TILE_NAMES.get(e.extra.get("tg"), "")
                    undo.append({"x": tx, "y": ty, "ghost": name, "nm": name})
            tile = self.tile_overrides.get((tx, ty))
            back = next((i for i, (t, o, _) in TILE_ITEMS.items() if tile in (t, o)), None)
            if back:
                del self.tile_overrides[(tx, ty)]
                inv[back] = inv.get(back, 0) + 1
                changed.append((tx, ty))
                undo.append({"x": tx, "y": ty, "old": tile, "under": self.tile_at(tx, ty), "nm": tile})
        self.send_tile_changes(changed)
        if undo:
            self.record_history({"what": "tile removal", "list": undo}, msg.get("st"))

    def send_tile_changes(self, changed):
        if changed:
            flat = []
            chunks = set()
            for tx, ty in changed:
                flat += [tx, ty, TID[self.tile_at(tx, ty)]]
                chunks.add((math.floor(tx / CHUNK), math.floor(ty / CHUNK)))
                for e in list(self.entities_at(tx + 0.5, ty + 0.5)):
                    if e.type == "tile-ghost" and e.extra.get("tg") == TID[self.tile_at(tx, ty)]:
                        self.remove(e, announce=False)  # robots don't say either
            for cx, cy in chunks:
                self._bump_lod_rev(cx, cy)
            self.send_reliable({"t": "tiles", "l": flat})

    def throw(self, msg):
        """Like capsules.lua: one of the item at the target if it is in range. (`q` is taken; the mock has no qualities here.)"""
        item = str(msg.get("item", ""))
        if msg.get("si", self.surface_index()) != self.surface_index():
            return self.refuse_any("That works only on the surface you are on")
        if item == "artillery-targeting-remote":  # (never in the inventory, no range)
            return mock_shots.flare(self, msg.get("x", 0) / 256, msg.get("y", 0) / 256)
        if item not in CAPSULES:
            return self.refuse_any(f"Can't use {item}")
        kind, rng, radius = CAPSULES[item]
        p, inv = self.player, self.player["inventory"]
        x, y = msg.get("x", 0) / 256, msg.get("y", 0) / 256
        if kind != "use-on-self" and math.hypot(x - p["x"], y - p["y"]) > rng + 0.5:
            return self.refuse_any("Out of range")
        if inv.get(item, 0) < 1:
            return self.refuse_any(f"You have no {item}")
        if kind == "destroy-cliffs":
            cliffs = [e for e in self.entities.values() if e.type == "cliff" and math.hypot(e.x - x, e.y - y) <= radius + 1]
            if not cliffs:
                return self.refuse_any("No cliff there")
            for e in cliffs:
                self.remove(e)
        inv[item] -= 1
        mock_shots.thrown(self, item, x, y)

    def build_rails(self, msg):
        """Like rail_planner.lua: the planner's pieces in order, from rails while they last and in
        reach, ghosts after that."""
        p, inv = self.player, self.player["inventory"]
        ghosts = 0
        for rec in msg.get("l", [])[:200]:
            name = str(rec[0])
            if name not in EID or not (name in RAIL_COST or name.startswith("elevated-") or name in ("rail-ramp", "rail-support")):
                return self.refuse_any("Can't build that with rail")
            x, y, d = rec[1] / 256, rec[2] / 256, int(rec[3]) % 16
            if any(e.name == name and e.dir == d for e in self.entities_at(x, y)):
                continue
            item = "rail-support" if name == "rail-support" else "rail-ramp" if name == "rail-ramp" else "rail"
            cost = 1 if item != "rail" else RAIL_COST.get(name.replace("elevated-", ""), 1)
            real = msg.get("ghost") != 1 and inv.get(item, 0) >= cost and math.hypot(x - p["x"], y - p["y"]) <= 11.5
            if real:
                inv[item] -= cost
                self.add(Entity(self._unit(), name, x, y, d), announce=True)
            else:
                ghosts += 1
                self.add(Entity(self._unit(), "entity-ghost", x, y, d, {"gh": EID[name]}), announce=True)
        if ghosts and msg.get("ghost") != 1:
            self.message(f"{ghosts} rail pieces placed as ghosts")

    def build(self, msg):
        """Like the mod: snapped to the grid (rails to the two-tile grid, centres on odd tiles),
        the same entity turned instead of built twice, and fast-replace within a group."""
        p, inv = self.player, self.player["inventory"]
        item = str(msg.get("item", ""))
        name = PLACE_RESULT.get(item, item)
        if name not in EID:
            return self.refuse(f"Can't build {item}")
        if inv.get(item, 0) < 1:
            return self.refuse_any(f"You have no {item}")
        d = int(msg.get("d", 0)) % 16
        w, h = ESIZE[name]
        tw, th = math.ceil(w), math.ceil(h)
        if d in (4, 12):
            tw, th = th, tw
        rail = ETYPE[name] == "straight-rail"
        if rail:
            snap = lambda v, n: math.floor(v / 2) * 2 + 1
        else:
            snap = lambda v, n: math.floor(v) + 0.5 if n % 2 else math.floor(v + 0.5)
        x, y = snap(msg.get("x", 0) / 256, tw), snap(msg.get("y", 0) / 256, th)
        if math.hypot(max(abs(x - p["x"]) - tw / 2, 0), max(abs(y - p["y"]) - th / 2, 0)) > 10:
            return self.refuse("Out of reach")
        why = None if self.conditions_ignored else self.space.cant_build(self.surface not in PLANETS, name)
        if why:
            return self.refuse(why)
        new = Entity(self._unit(), name, x, y, d, {"s": "s"} if ETYPE[name] == "transport-belt" else None)
        if ETYPE[name] == "underground-belt":
            # The exit of the nearest one behind facing the same way when that is an entrance.
            new.extra["u"] = "i"
            bx, by = {0: (0, 1), 4: (-1, 0), 8: (0, -1), 12: (1, 0)}.get(d, (0, 0))
            for i in range(1, 6):
                behind = [e for e in self.entities_at(x + bx * i, y + by * i) if e.name == name and e.dir == d]
                if behind:
                    new.extra["u"] = "o" if behind[0].extra.get("u") == "i" else "i"
                    break
        ax1, ay1, ax2, ay2 = new.box()
        blocking = []
        for k in list(self.by_chunk.get((math.floor(x / CHUNK), math.floor(y / CHUNK)), set())):
            other = self.entities[k]
            if other.type == "entity-ghost" and (other.x, other.y) == (x, y):
                self.remove(other)  # building over a ghost fills it in
                continue
            if other.type in ("resource", "entity-ghost") or (other.type == "straight-rail") != rail:
                continue
            bx1, by1, bx2, by2 = other.box()
            if ax1 < bx2 - 0.01 and ax2 > bx1 + 0.01 and ay1 < by2 - 0.01 and ay2 > by1 + 0.01:
                blocking.append(other)
        if len(blocking) == 1 and (blocking[0].x, blocking[0].y) == (x, y):
            old = blocking[0]
            if old.name == name:
                if old.dir != d:
                    old.dir = d
                    self.send_reliable({"t": "upd", "e": old.record()})
                return
            if FAST_GROUP.get(old.name) and FAST_GROUP.get(old.name) == FAST_GROUP.get(name):
                self.remove(old)
                inv[old.name] = inv.get(old.name, 0) + 1
                blocking = []
        if blocking:
            name = blocking[0].name
            return self.refuse(f"{name.replace('-', ' ').capitalize()} is in the way",
                               ["cant-build-reason.entity-in-the-way", [f"entity-name.{name}"]])
        inv[item] -= 1
        if new.type == "car":  # a mover: its record is `mv`, that it was placed `esnd` `bt`
            self.movers.append({"unit": new.unit, "name": name, "kind": "parked", "x": x, "y": y, "o": d / 16, "speed": 0.0, "oriented": True})
            return self.send_now({"t": "esnd", "p": EID[name], "c": "bt", "x": fixed(x), "y": fixed(y), "o": d * 1000 // 16})
        self.add(new, announce=True)

    def planner(self, t, msg):
        """blueprint: ghosts of BLUEPRINT at the cursor; decon / upgrade: mark (or unmark) an area."""
        i = int(msg.get("i", 0))
        slots = self.main_slots()
        item = slots[i - 1][0] if 1 <= i <= len(slots) and slots[i - 1] else ""
        if i == -1:
            item = PLANNER_ITEMS.get(bp_kind(bp_decode(self.lib_cursor or "")), "")
        if t == "blueprint":
            record = bp_decode(self.planner_string(i) or "")
            book = record.get("blueprint_book")
            if book:  # its active page
                pages = {p.get("index", 0): p for p in book.get("blueprints", [])}
                record = pages.get(book.get("active_index", 0), {})
            if "blueprint" not in record:
                return self.refuse_any("That isn't a blueprint")
            self.place_undoably(functools.partial(
                self.place_blueprint, record, msg.get("x", 0) / 256, msg.get("y", 0) / 256, int(msg.get("d", 0)) % 16,
                msg.get("sf") == 1, msg.get("m") == 1), msg.get("st"))
            return
        if t == "decon" and i != 0 and item != "deconstruction-planner":
            return self.refuse_any("That isn't a deconstruction planner")
        if t == "upgrade" and item != "upgrade-planner":
            return self.refuse_any("That isn't an upgrade planner")
        x1, x2 = sorted((msg.get("x1", 0) / 256, msg.get("x2", 0) / 256))
        y1, y2 = sorted((msg.get("y1", 0) / 256, msg.get("y2", 0) / 256))
        cancel = bool(msg.get("cancel"))
        # (decon's sf, super-forced, also takes tiles, which the mock can't mark: the same marks here.)
        # down: Factorio's right-drag downgrade, the mappings the other way round.
        mapping = {v: k for k, v in UPGRADES.items()} if msg.get("down") == 1 else UPGRADES
        # decon u: one entity by its unit number (planners.lua: a train mined from the remote view, not
        # the rail under it). The mock's trains are movers it can't mark, so that marks nothing.
        only = msg.get("u") if t == "decon" and isinstance(msg.get("u"), int) and msg.get("u") > 0 else 0
        settings = (bp_decode(self.planner_string(i) or "").get("deconstruction_planner") or {}).get("settings") or {} \
            if t == "decon" and i != 0 else {}
        depleted_only = settings.get(DEPLETED_KEY) is True and not settings.get("trees_and_rocks_only")
        if t == "decon" and not cancel and not only and not depleted_only:
            self.remove_ghosts(x1, y1, x2, y2)
        changed = []
        for e in list(self.entities.values()):
            if not (x1 <= e.x <= x2 and y1 <= e.y <= y2) or e.type in ("resource", "entity-ghost", "tile-ghost"):
                continue
            if only and e.unit != only:
                continue
            if depleted_only and not (e.type == "mining-drill" and self.depleted(e)):
                continue
            key = "d" if t == "decon" else "up"
            if t == "upgrade" and e.name not in mapping and not cancel:
                continue
            had = e.extra.get(key)
            if cancel:
                e.extra.pop(key, None)
                if key == "up":
                    e.extra.pop("upq", None)
            else:
                e.extra[key] = 1 if t == "decon" else EID[mapping[e.name]]
                if key == "up":
                    e.extra.pop("upq", None)
            if (had is not None) != (key in e.extra):
                changed.append((e, had if cancel else e.extra[key]))
                if self.watched(e):
                    self.send_reliable({"t": "upd", "e": e.record()})
        big = not only and (x2 - x1) * (y2 - y1) > BIG_AREA
        if changed or big:
            what = ("cancel " if cancel else "") + ("deconstruction" if t == "decon" else "upgrade")
            self.record_history({"what": what, "key": "d" if t == "decon" else "up", "cancel": cancel, "list": changed,
                                 **({"until": self.tick + 2} if big else {})})

    def depleted(self, drill):
        """A mining drill with no resource in its mining area (depleted_drills.lua)."""
        r = 2.49 if drill.name == "electric-mining-drill" else 0.99
        return not any(e.type == "resource" and abs(e.x - drill.x) <= r + 0.5 and abs(e.y - drill.y) <= r + 0.5
                       for e in self.entities.values())

    def remove_ghosts(self, x1, y1, x2, y2):
        """Deconstructing an area deletes its ghosts at once, as Factorio does (tracker.deconstructing)."""
        for e in list(self.entities.values()):
            if e.type in ("entity-ghost", "tile-ghost") and x1 <= e.x <= x2 and y1 <= e.y <= y2:
                self.remove(e)

    # --- exchange strings, the blueprint library, undo (planners.lua, history.lua) -----------

    def planner_string(self, i):
        """The exchange string of the planner at slot i (-1: library cursor, -2: clipboard)."""
        if i == -1:
            return self.lib_cursor
        if i == -2:
            if not self.clipboard:
                return None
            ents = [{"entity_number": n + 1, "name": ENTITY_PROTOS[row[0] - 1][0],
                     "position": {"x": row[1] / 256, "y": row[2] / 256}, "direction": row[3]}
                    for n, row in enumerate(self.clipboard) if 1 <= row[0] <= len(ENTITY_PROTOS)]
            if not ents:
                return None
            return bp_encode({"blueprint": {"item": "blueprint", "version": GAME_VERSION, "entities": ents}})
        slots = self.main_slots()
        item = slots[i - 1][0] if 1 <= i <= len(slots) and slots[i - 1] else ""
        if item not in PLANNER_KEYS:
            return None
        return self.planner_data.get(i) or bp_encode(default_planner(item))

    def planner_number(self, i):
        """The number of the planner in main slot i, as Factorio's item_number: the item's own; None elsewhere."""
        slots = self.main_slots()
        if not (1 <= i <= len(slots) and slots[i - 1] and slots[i - 1][0] in PLANNER_KEYS):
            return None
        if i not in self.planner_no:
            self.next_planner_no += 1
            self.planner_no[i] = self.next_planner_no
        return self.planner_no[i]

    def numbered_slot(self, msg, key="i"):
        """The slot a command is about: with `no` the one that planner is in now (0: gone), else the one named."""
        i, no = int(msg.get(key, 0)), int(msg.get("no", 0) or 0)
        if no <= 0 or i < 1 or self.planner_number(i) == no:
            return i
        return next((k for k in range(1, len(self.main_slots()) + 1) if self.planner_number(k) == no), 0)

    def planners_moved(self, old, new):
        """After a sort: each item's planners in their order, their strings and numbers with them."""
        data, numbers, self.planner_data, self.planner_no = self.planner_data, self.planner_no, {}, {}
        for item in PLANNER_KEYS:
            was = [k + 1 for k, s in enumerate(old) if s and s[0] == item]
            now = [k + 1 for k, s in enumerate(new) if s and s[0] == item]
            for a, b in zip(was, now):
                if a in data:
                    self.planner_data[b] = data[a]
                if a in numbers:
                    self.planner_no[b] = numbers[a]

    def send_string(self, q, data, item, i, **extra):
        n = max(1, math.ceil(len(data) / BP_PART))
        for k in range(n):
            self.send_reliable({"t": "bp", "q": q, "part": k + 1, "parts": n, "s": data[k * BP_PART:(k + 1) * BP_PART],
                                "item": item, "i": i, **extra})

    @staticmethod
    def history_summary(entry):
        """How many things an entry touched and, when all the same, their name (history.lua summary)."""
        if "until" in entry:
            return {"n": 0}  # (a big area's, not counted yet)
        if entry["what"] == "blueprint":
            names = [g.name if g.type != "entity-ghost" else ENTITY_PROTOS[g.extra.get("gh", 1) - 1][0] for g in entry["ghosts"]]
        elif entry["what"] == "rotation":
            names = [entry["e"].name]
        elif entry["what"] in ("wire", "wire removal", "tiles", "tile removal"):
            names = [rec["nm"] for rec in entry["list"]]
        else:
            names = [e.name for e, _ in entry["list"]]
        out = {"n": len(names)}
        if names and all(n == names[0] for n in names):
            out["nm"] = names[0]
        return out

    def tell_history(self, h, entry, again=False):
        """`hist` of an entry (history.lua tell): told again only to a client that knows `again` (hello `ha`), or while
        it is the newest."""
        if again and h != self.next_hist and not (self.client and self.client.get("ha")):
            return
        self.send_reliable({"t": "hist", "h": h, "what": entry["what"], **({"again": 1} if again else {}), **self.history_summary(entry)})

    def settle_history(self):
        """Marks of a big area are counted a moment later (area_jobs.lua): `n` 0 first, then again, 0 when it held nothing."""
        for h, entry in list(self.history.items()):
            if entry.get("until", self.tick + 1) <= self.tick:
                del entry["until"]
                self.tell_history(h, entry, True)
                if not entry["list"]:
                    del self.history[h]

    def record_history(self, entry, stroke=None):
        last = self.history.get(self.next_hist)
        if stroke is not None and last is not None and self.hist_stroke == (stroke, entry["what"]):
            # A drag's next piece joins its entry: tiles by their list, ghosts by the ghosts and how to place them again.
            keys = ("ghosts", "redo") if entry["what"] == "blueprint" else ("list",)
            if len(last[keys[0]]) + len(entry[keys[0]]) <= 10000:
                for key in keys:
                    last[key] = [*last[key], *entry[key]]
                return self.tell_history(self.next_hist, last, True)
        self.next_hist += 1
        self.history[self.next_hist] = entry
        self.history.pop(self.next_hist - 100, None)
        self.hist_stroke = (stroke, entry["what"]) if stroke is not None else None
        self.tell_history(self.next_hist, entry)

    def place_undoably(self, place, stroke):
        """The ghosts `place()` puts down as an undo entry, or part of its drag's (`stroke`, the command's `st`)."""
        ghosts = place()
        if ghosts:
            self.record_history({"what": "blueprint", "ghosts": ghosts, "redo": [place]}, stroke)

    def place_clip(self, rows, x, y, d, mode, mirror):
        """A clipboard's rows as ghosts around (x, y) in Factorio's build mode, flipped and turned; returns them."""
        turned = []
        for row in rows:
            pid, dx, dy, ed = row[:4]
            ox, oy = dx / 256, dy / 256
            if mirror:
                ox, ed = -ox, (16 - ed) % 16
            for _ in range(d // 4):
                ox, oy = -oy, ox
            turned.append((pid, ox, oy, (ed + d) % 16))
        # Moved as little as puts the first entity on the tile grid, as Factorio pastes.
        pid, ox, oy, ed = turned[0]
        w, h = ESIZE[ENTITY_PROTOS[pid - 1][0]]
        if ed % 8 == 4:
            w, h = h, w
        snap = lambda v, size: math.floor(v) + 0.5 if size % 2 == 1 else math.floor(v + 0.5)
        x, y = snap(x + ox, w) - ox, snap(y + oy, h) - oy
        made = []
        for pid, ox, oy, ed in turned:
            ghost = Entity(self._unit(), "entity-ghost", x + ox, y + oy, ed, {"gh": pid})
            in_way = self.in_way_of(pid, x + ox, y + oy, ed)
            if mode == 0 and in_way:
                continue
            for other in in_way:
                if (mode == 2 or other.type in ("tree", "simple-entity")) and "d" not in other.extra:
                    other.extra["d"] = 1
                    self.send_reliable({"t": "upd", "e": other.record()})
            made.append(self.add(ghost, announce=True))
        return made

    def place_blueprint(self, record, x, y, d, superforced=False, mirror=False):
        """A blueprint's entities as ghosts around (x, y), mirrored east-west with `mirror` (the
        mod's flip, without its rail and splitter cases), turned by d; returns them."""
        body = record.get("blueprint") or {}
        ents = [e for e in body.get("entities", []) if e.get("name") in EID]
        if not ents:
            return []
        cx = sum(e["position"]["x"] for e in ents) / len(ents)
        cy = sum(e["position"]["y"] for e in ents) / len(ents)
        made = []
        for e in ents:
            ox, oy = e["position"]["x"] - cx, e["position"]["y"] - cy
            ed = int(e.get("direction", 0))
            if mirror:
                ox, ed = -ox, (16 - ed) % 16
            for _ in range(d // 4):
                ox, oy = -oy, ox
            gx, gy = math.floor(x + ox) + 0.5, math.floor(y + oy) + 0.5
            if superforced:
                for other in list(self.entities_at(gx, gy)):
                    if other.type in ("tree", "simple-entity") and "d" not in other.extra:
                        other.extra["d"] = 1
                        self.send_reliable({"t": "upd", "e": other.record()})
            made.append(self.add(Entity(self._unit(), "entity-ghost", gx, gy, (ed + d) % 16,
                                        {"gh": EID[e["name"]]}), announce=True))
        return made

    def library_command(self, t, msg):
        q = int(msg.get("q", 0))
        if t == "bp_get":
            i = int(msg.get("i", 0))
            data = self.planner_string(i)
            if not data:
                return self.send_string(q, "", "", i, err="The clipboard is empty" if i == -2 else "Nothing to export there")
            item = PLANNER_ITEMS[bp_kind(bp_decode(data))]
            if "to" in msg and msg["to"] is not None:
                to = int(msg["to"])
                if to == -1:
                    self.lib_cursor = data
                    return self.send_reliable({"t": "bp_ok", "q": q, "i": -1, "item": item})
                slots = self.main_slots()
                inv = self.player["inventory"]
                if to == 0:
                    free = next((k + 1 for k, s in enumerate(slots) if not s), 0)
                    if not free:
                        self.refuse_any("Inventory full")
                        return self.send_string(q, "", "", i, err="Inventory full")
                    to = free
                elif not 1 <= to <= len(slots):
                    return self.send_string(q, "", "", i, err="Invalid slot")
                elif slots[to - 1]:
                    return self.send_string(q, "", "", i, err="That slot isn't empty")
                self.layout[to - 1] = [item, 1]
                inv[item] = inv.get(item, 0) + 1
                self.planner_data[to] = data
                self.send_inventory()
                self.send_slots()
                return self.send_reliable({"t": "bp_ok", "q": q, "i": to, "item": item})
            no = self.planner_number(i)
            self.send_string(q, data, item, i, **({"no": no} if no else {}))
        elif t == "bp_set":
            told = msg.get("a") == 1
            if told and msg.get("id") in self.bp_done:
                if msg.get("part") == msg.get("parts"):  # come twice: answered twice, written once
                    self.send_reliable(dict(self.bp_done[msg["id"]]))
                return
            if isinstance(msg.get("s"), str):
                data = msg["s"]
            else:
                up = self.bp_upload
                if up is None or up["id"] != msg.get("id"):
                    up = self.bp_upload = {"id": msg.get("id"), "parts": {}}
                part = int(msg.get("part", 0))
                up["parts"][part] = str(msg.get("d", ""))
                if len(up["parts"]) < int(msg.get("parts", 1)):
                    w = next(k for k in range(1, len(up["parts"]) + 2) if k not in up["parts"])
                    if told and (w % 4 == 1 or part != w - 1):
                        self.send_reliable({"t": "bp_up", "q": q, "id": msg["id"], "w": w})
                    return
                self.bp_upload = None
                data = "".join(up["parts"][k] for k in sorted(up["parts"]))
            record = bp_decode(data)
            kind = bp_kind(record)
            if not kind:
                self.refuse_any("That isn't a blueprint string Factorio can import")
                if "no" in msg or told:
                    self.send_string(q, "", "", int(msg.get("i", 0)), err="It couldn't be written there")
                return
            item, i = PLANNER_ITEMS[kind], self.numbered_slot(msg)
            if i == 0 and int(msg.get("i", 0)) > 0:
                return self.send_string(q, "", "", int(msg["i"]), err="That item isn't in the inventory any more")
            if i == -1:
                self.lib_cursor = data
            elif i == 0:
                inv = self.player["inventory"]
                taken = {k for k in self.planner_data}
                inv[item] = inv.get(item, 0) + 1
                slots = self.main_slots()
                i = next((k + 1 for k in range(len(slots) - 1, -1, -1) if slots[k] and slots[k][0] == item and k + 1 not in taken), 0)
                self.planner_data[i] = data
                self.send_slots()
            else:
                self.planner_data[i] = data
                self.send_slots()  # its icons (the mod notices within half a second)
            no = self.planner_number(i)
            answer = {"t": "bp_ok", "q": q, "i": i, "item": item, **({"no": no} if no else {})}
            if told:
                self.bp_done[msg["id"]] = dict(answer)
            self.send_reliable(answer)
        elif t == "bp_del":
            # The planner window's delete button: the planner at slot i is destroyed.
            i = self.numbered_slot(msg)
            if i == 0 and int(msg.get("i", 0)) > 0:
                return self.refuse_any("That item isn't in the inventory any more")
            if i == -1:
                self.lib_cursor = None
                return
            slots = self.main_slots()
            item = slots[i - 1][0] if 1 <= i <= len(slots) and slots[i - 1] else ""
            if item in PLANNER_KEYS:
                self.layout[i - 1] = None
                inv = self.player["inventory"]
                inv[item] = inv.get(item, 0) - 1
                if inv[item] <= 0:
                    inv.pop(item)
                self.planner_data.pop(i, None)
                self.planner_no.pop(i, None)
                self.send_slots()
        elif t == "bp_page":
            i = int(msg.get("i", 0))
            data = self.planner_string(i)
            record = bp_decode(data) if data else {}
            if "blueprint_book" in record:
                record["blueprint_book"]["active_index"] = int(msg.get("a", 1)) - 1
                data = bp_encode(record)
                if i == -1:
                    self.lib_cursor = data
                else:
                    self.planner_data[i] = data
        elif t == "bp_lib":
            self.send_reliable({"t": "bpl", "src": "game", "who": "", "l": [
                [ix + 1, PLANNER_ITEMS[bp_kind(r)], r[bp_kind(r)].get("label", ""), [["item", "transport-belt"]]]
                for ix, r in enumerate(GAME_LIBRARY)]})
        elif t == "bp_rec":
            ix = int(msg.get("ix", 0))
            if msg.get("src") != "game" or not 1 <= ix <= len(GAME_LIBRARY):
                return self.send_string(q, "", "", 0, err="That record can't be read")
            data = bp_encode(GAME_LIBRARY[ix - 1])
            if msg.get("to") == -1:
                self.lib_cursor = data
                return self.send_reliable({"t": "bp_ok", "q": q, "i": -1, "item": PLANNER_ITEMS[bp_kind(GAME_LIBRARY[ix - 1])]})
            self.send_string(q, data, "", 0, src="game", ix=ix)
        elif t in ("undo", "redo"):
            entry = self.history.get(int(msg.get("h", 0)))
            if entry is None:
                return self.refuse_any("That can no longer be undone" if t == "undo" else "That can no longer be redone")
            back = t == "undo"
            self.hist_stroke = None
            entry.pop("until", None)  # (undone before it was counted: it isn't told again)
            if entry["what"] in ("wire", "wire removal"):
                self.undo_wires(entry, back)
            elif entry["what"] in ("tiles", "tile removal"):
                self.undo_tiles(entry, back)
            elif entry["what"] == "blueprint":
                if back:
                    for g in entry["ghosts"]:
                        if g.key() in self.entities:
                            self.remove(g)
                else:
                    entry["ghosts"] = [g for place in entry["redo"] for g in place()]
            elif entry["what"] == "rotation":
                e = entry["e"]
                e.dir = (e.dir + (4 if entry["rev"] == back else 12)) % 16
                self.send_reliable({"t": "upd", "e": e.record()})
            else:
                key, add = entry["key"], entry["cancel"] == back
                for e, value in entry["list"]:
                    if add:
                        e.extra[key] = value
                    else:
                        e.extra.pop(key, None)
                        if key == "up":
                            e.extra.pop("upq", None)
                    if self.watched(e):
                        self.send_reliable({"t": "upd", "e": e.record()})

    def car_distance(self, m):
        """From the character to the car's box, turned by its orientation."""
        dx, dy, a = self.player["x"] - m["x"], self.player["y"] - m["y"], m["o"] * math.tau
        side, ahead = dx * math.cos(a) + dy * math.sin(a), dy * math.cos(a) - dx * math.sin(a)
        return math.hypot(max(abs(side) - CAR_HALF[0], 0), max(abs(ahead) - CAR_HALF[1], 0))

    def enter(self):
        """Into the parked car if it is near, or out of it, two tiles to its side."""
        p = self.player
        car = p["vehicle"]
        if car is not None:
            p["vehicle"], p["drive"] = None, None
            p["x"], p["y"] = car["x"] + 2.0, car["y"]
            return
        cars = [m for m in self.movers if m["kind"] == "parked" and self.car_distance(m) <= ENTER_DISTANCE]
        if not cars:
            return self.refuse_any("No vehicle nearby")
        p["vehicle"], p["walk"] = cars[0], None

    def tick_cars(self):
        """The parked car drives while the client holds a key, and coasts to a stop."""
        p = self.player
        for m in self.movers:
            if m["kind"] != "parked":
                continue
            d = p["drive"] if p["vehicle"] is m else None
            if d and self.tick > d["until"]:
                p["drive"] = d = None
            v = m["speed"]
            a = d["a"] if d else 0
            if d and d["h"] and a in (1, 3):
                against = (a == 3 and v > 0.002) or (a == 1 and v < -0.002)
                if d["held"]:
                    a = 0
                    v = 0.0
                elif against:
                    d["braking"] = True
                    a = 2
                elif d["braking"]:
                    d["braking"], d["held"] = False, True
                    a = 0
                    v = 0.0
            if a == 1:
                v = min(CAR_MAX_SPEED, v + CAR_ACCELERATION)
            elif a == 3:
                v = max(-CAR_REVERSE_SPEED, v - CAR_ACCELERATION) if v <= 0 else max(0.0, v - CAR_BRAKE)
            elif a == 2:
                v = max(0.0, abs(v) - CAR_BRAKE) * (1 if v >= 0 else -1)
            else:
                v *= CAR_FRICTION
                if abs(v) < 0.001:
                    v = 0.0
            steer = d["s"] if d else 0
            if d and d.get("hd") is not None:
                diff = ((d["hd"] / 1000.0 - m["o"] + 0.5) % 1.0) - 0.5
                steer = 1 if diff > 0.01 else (-1 if diff < -0.01 else 0)
                if v < -0.002:
                    steer = -steer
            if steer:
                m["o"] = (m["o"] + steer * CAR_TURN * min(1.0, abs(v) / 0.1) * (1 if v >= 0 else -1)) % 1.0
            m["speed"] = v
            angle = m["o"] * 2 * math.pi
            m["x"] += math.sin(angle) * v
            m["y"] -= math.cos(angle) * v
        if p["vehicle"] is not None:
            p["x"], p["y"] = p["vehicle"]["x"], p["vehicle"]["y"]

    def craft(self, recipe, n):
        if recipe not in RECIPES:
            return self.refuse_any(f"Recipe not available: {recipe}")
        if self.cant_craft(recipe):
            return self.refuse_any(self.cant_craft(recipe))
        self.player["craft"] += [recipe] * max(1, min(n, 100))

    # --- machine screens --------------------------------------------------------------------

    def machine(self, entity):
        """The made-up insides of an entity, or None if it has no screen."""
        if entity.type == "character-corpse":  # no unit number: by its window's
            return self.machines.setdefault(protocol.corpse_window(fixed(entity.x), fixed(entity.y)),
                                            {"recipe": None, "progress": 0, "inv": {"chest": {"iron-plate": 30, "coal": 5}}})
        if entity.unit in self.machines:
            return self.machines[entity.unit]
        space = self.space.machine(entity)
        if space is not None:
            self.machines[entity.unit] = space
            return space
        kind = SCREEN_KINDS.get(entity.type, "other")
        m = {"recipe": None, "progress": 0, "inv": {}}
        if kind == "container":
            m["inv"] = {"chest": {"iron-plate": 50, "copper-plate": 30, "coal": 10}}
            m["bar"] = SLOT_SIZES["chest"]
        elif kind == "crafter":
            m["recipe"] = "iron-gear-wheel"
            m["inv"] = {"input": {"iron-plate": 40}, "output": {"iron-gear-wheel": 3}, "modules": {}}
        elif kind == "furnace":
            m["recipe"] = "iron-plate"
            m["inv"] = {"input": {"iron-ore": 12}, "output": {"iron-plate": 7}, "fuel": {"coal": 4}}
        elif kind == "lab":
            m["inv"] = {"input": {"automation-science-pack": 6}, "modules": {}}
        elif kind == "combinator":
            if entity.type == "constant-combinator":
                m["cb"] = {"enabled": True, "signals": [["item", "iron-plate", 10]],
                           "sections": [{"g": "", "on": 1, "m": 1, "s": [["item", "iron-plate", 10]]}]}
            elif entity.type == "decider-combinator":
                m["cb"] = {"conditions": [{"first_signal": {"type": "item", "name": "iron-plate"}, "comparator": ">", "constant": 5,
                                           "first_signal_networks": {"red": True, "green": True}}],
                           "outputs": [{"signal": {"type": "virtual", "name": "signal-A"}, "copy_count_from_input": False, "constant": 1}]}
            elif entity.type == "selector-combinator":
                m["cb"] = {"operation": "select", "select_max": True, "index_constant": 0}
            else:
                m["cb"] = {"first_signal": {"type": "item", "name": "iron-plate"}, "second_constant": 2, "operation": "*",
                           "output_signal": {"type": "item", "name": "iron-plate"}}
            m["desc"] = ""
        elif kind == "roboport":
            m["inv"] = {"robots": {"logistic-robot": 3}, "repair": {}}
            m["lg"] = {"mode": "roboport"}
        elif kind == "train":
            m["inv"] = {"fuel": {"coal": 20}} if entity.type == "locomotive" else {"cargo": {"iron-plate": 400}}
            if entity.type == "locomotive":
                m["col"] = [242, 120, 0]
                m["bu"] = 640
            else:
                m["bar"] = SLOT_SIZES["cargo"]
        elif kind == "stop":
            m["stop"] = {"name": entity.extra.get("n", ""), "limit": -1, "pri": 50, "train": 0,
                         "cb": {"wired": 0, "en": 0, "send": 1, "read": 0, "stopped": 0, "limit": 0, "count": 0, "pri": 0}}
        elif kind == "inserter":
            n = 5 if entity.name in FAST_INSERTERS else 0
            m["ins"] = {"n": n, "f": [""] * n, "st": 0, "max": 3, "h": ["iron-plate", 1]}
            if entity.name == "burner-inserter":
                m["inv"] = {"fuel": {"coal": 2}}
                m["bu"] = 450
            if n:
                m["ins"].update({"use": 0, "m": "whitelist"})
        elif kind == "splitter":
            m["spl"] = {"i": "none", "o": "none", "f": ""}
        elif kind == "loader":
            m["ldr"] = {"n": 5, "f": [""] * 5, "m": "none"}
        elif entity.type == "infinity-container":
            m["inv"], m["inf"] = {"chest": {}}, {"f": [], "rm": 0}
        elif entity.type == "infinity-pipe":
            m["ipf"] = []
        elif entity.type == "linked-container":
            m["inv"], m["link"] = {"chest": {}}, 0
        elif entity.type == "electric-energy-interface":
            m["eei"] = {"prod": 500e9 / 60, "use": 0, "buf": 10e9}
        elif kind == "turret":
            # The second turret (east) has run out, for the alerts (`al`, no_ammo).
            m["inv"] = {"turret_ammo": {"firearm-magazine": 10} if entity.x < 30 else {}}
        elif kind == "vehicle":
            m["inv"] = {"fuel": {"coal": 5}, "trunk": {"iron-plate": 20}, "car_ammo": {}}
            m["guns"] = ["vehicle-machine-gun"]
            m["bu"] = 800
        elif kind == "pole":
            pass
        elif entity.name in ("burner-mining-drill", "boiler"):
            m["inv"] = {"fuel": {"coal": 5}}
        elif entity.type == "transport-belt":
            m["bl"] = [[{"name": "iron-plate", "count": 1}], [{"name": "copper-plate", "count": 1}]]
        elif entity.type in ("lamp", "pump", "programmable-speaker", "display-panel", "power-switch",
                             "pipe", "pipe-to-ground", "heat-pipe", "land-mine", "storage-tank"):
            pass
        else:
            return None
        self.circuit_defaults(entity, m)
        if entity.name in LOGISTIC_MODES:
            mode = LOGISTIC_MODES[entity.name]
            m["lg"] = {"mode": mode, **({"requests": []} if mode == "requester" else {"filter": ""})}
            m["inv"] = {"chest": {"iron-plate": 120, "copper-plate": 60}} if mode == "storage" else {"chest": {}, "trash": {}}
            if mode == "requester":  # its request sections and settings (machine_info.lua's lc)
                m["sec"] = [{"i": 1, "g": "", "on": 1, "m": 1, "man": 1, "f": [["iron-plate", "", 100, -1, "", -1]]}]
                m["tu"], m["rb"] = 0, 0
        self.machines[entity.unit] = m
        return m

    def circuit_defaults(self, entity, m):
        """The settings circuit_settings.lua and entity_ui.lua add for this entity's type."""
        if entity.type in CC_DEFAULTS and "cc" not in m:
            o, fields = CC_DEFAULTS[entity.type]
            m["cc"] = {"o": o, "f": json.loads(json.dumps(fields))}
        if entity.type in ("lamp", "train-stop") and "col" not in m:
            m["col"] = [255, 255, 255] if entity.type == "lamp" else [242, 0, 0]
        if entity.type == "lamp":
            m.setdefault("ao", 1 if entity.unit in self.always_on_lamps else 0)
        if entity.type == "pump":
            m.setdefault("pf", "")
        if entity.type == "programmable-speaker":
            m.setdefault("spk", {"vol": 1.0, "mode": "local", "poly": 0, "vctl": 0, "vsig": {}, "inst": 0, "note": 0,
                                 "pitch": 0, "stop": 0, "al": {"show": 0, "map": 1, "icon": {}, "msg": ""},
                                 "il": SPEAKER_INSTRUMENTS})
        if entity.type == "display-panel":
            m.setdefault("dp", {"text": "", "icon": {}, "show": 0, "chart": 0, "msgs": []})
        if entity.type == "power-switch":
            m.setdefault("sw", 0)
        if entity.type == "ammo-turret":
            m.setdefault("tgt", {"l": [], "ign": 0})

    def circuit_networks(self, entity):
        """Network ids for the entity's red and green wires: the smallest unit on that network."""
        ids = {}
        for wire in ("r", "g"):
            if not entity.extra.get(wire):
                continue
            seen, todo = set(), [entity.unit]
            while todo:
                u = todo.pop()
                if u in seen:
                    continue
                seen.add(u)
                e = self.entities.get(u)
                if e is not None:
                    todo += e.extra.get(wire, [])
            ids[wire] = min(seen)
        return ids

    def wire_command(self, t, msg):
        """wire / wire_clear (wiring.lua): connect or disconnect two ends, or a pole's cables."""
        kind = msg.get("k")
        if t == "wire_clear":
            pole = self.find(msg)
            if pole is None or pole.type != "electric-pole":
                return self.refuse_any("Only electric poles have cables to remove")
            removed = []
            others = {}
            had = False
            for k, name in ([("w", "copper")] if pole.extra.get("w") else [("r", "red"), ("g", "green")]):
                had = had or bool(pole.extra.get(k))
                for u in dict.fromkeys(pole.extra.get(k, [])):
                    other = self.entities.get(u)
                    if other is not None:
                        others[u] = other
                        for kind, unit, own, far in protocol.wire_ends(other.extra):
                            if kind == k and unit == pole.unit:
                                self.set_wire(pole, other, k, False, far, own)
                                removed.append({"a": pole, "b": other, "k": k, "nm": name, "sides": (far, own)})
                pole.extra.pop(k, None)  # an end the mock no longer has
            pole.extra.pop("wf", None)
            wf = self.wire_far_ends(pole)
            if wf:
                pole.extra["wf"] = wf
            for other in others.values():
                self.send_reliable({"t": "upd", "e": other.record()})
            self.send_reliable({"t": "upd", "e": pole.record()})
            if removed:
                self.record_history({"what": "wire removal", "list": removed})
            if had:
                self.send_now({"t": "ui_sfx", "s": "wire_disconnect"})
            return
        a = self.find(msg.get("a") or {}) if isinstance(msg.get("a"), dict) else None
        b = self.find(msg.get("b") or {}) if isinstance(msg.get("b"), dict) else None
        if kind not in ("r", "g", "w") or a is None or b is None or not a.unit or not b.unit:
            return self.refuse_any("Nothing to wire there")
        if not (self.in_reach(a) and self.in_reach(b)):
            return self.refuse("Out of reach")
        if kind == "w" and not all(e.type in ("electric-pole", "power-switch") for e in (a, b)):
            return self.refuse_any("Copper wire connects electric poles and power switches")
        if kind != "w" and not all(e.type in CC_DEFAULTS or SCREEN_KINDS.get(e.type) == "combinator"
                                   or e.type in ("electric-pole", "display-panel") for e in (a, b)):
            return self.refuse_any("That can't take a circuit wire")
        sides = [self.wire_side(e, kind, msg[k]) for e, k in ((a, "a"), (b, "b"))]
        if a is b and sides[0] == sides[1]:
            return self.refuse_any("That can't take a circuit wire")
        if math.hypot(a.x - b.x, a.y - b.y) > (7.5 if kind == "w" else 10):
            return self.refuse_any("Wire can't reach that far")
        added = not self.is_wired(a, b, kind, *sides)
        self.set_wire(a, b, kind, added, *sides)
        self.record_history({"what": "wire" if added else "wire removal",
                             "list": [{"a": a, "b": b, "k": kind, "nm": {"w": "copper", "r": "red", "g": "green"}[kind],
                                       "sides": sides}]})
        sound = "wire_connect_pole" if added else "wire_disconnect"
        for e in (a,) if a is b else (a, b):
            self.send_reliable({"t": "upd", "e": e.record()})
        self.send_now({"t": "ui_sfx", "s": sound})  # v032-snd-w2, as wiring.lua
        if self.screen:
            self.screen["due"] = self.tick

    @staticmethod
    def wire_side(e, kind, end):
        """wiring.lua connector_id: 1 when the click was on the entity's second connector's side."""
        x, y = end.get("mx", 0) / 256, end.get("my", 0) / 256
        if e.type == "power-switch":
            return int(kind == "w" and x >= e.x)
        if e.type not in protocol.TWO_CONNECTORS or kind == "w":
            return 0
        a = e.dir / 16 * 2 * math.pi
        return int((x - e.x) * math.sin(a) - (y - e.y) * math.cos(a) > 0)

    @staticmethod
    def _wire_end(x, y, kind, own, far):
        """What x lists for its wire to y: only a type with two connectors says which it is on."""
        return [kind, y.unit, own, far] if x.type in protocol.TWO_CONNECTORS else [kind, y.unit, 0, 0]

    def is_wired(self, a, b, kind, sa=0, sb=0):
        if a.type not in protocol.TWO_CONNECTORS:  # the end that tells its connectors apart, if either does
            a, b, sa, sb = b, a, sb, sa
        return self._wire_end(a, b, kind, sa, sb) in protocol.wire_ends(a.extra)

    def set_wire(self, a, b, kind, on, sa=0, sb=0):
        """Connects or disconnects a's connector sa and b's sb (0 the first, 1 the second)."""
        if self.is_wired(a, b, kind, sa, sb) == on:
            return
        for x, y, own, far in ((a, b, sa, sb), (b, a, sb, sa)):
            ends, end = protocol.wire_ends(x.extra), self._wire_end(x, y, kind, own, far)
            if on:
                ends.append(end)
            elif end in ends:
                ends.remove(end)
            for k in (*protocol.WIRE_KINDS, "wn", "wf"):
                x.extra.pop(k, None)
            x.extra.update(protocol.wire_extra(ends))
            wf = self.wire_far_ends(x)
            if wf:
                x.extra["wf"] = wf

    def wire_far_ends(self, e):
        """world_chunk.lua add_far_end: where a big pole's wires over 9 tiles into other chunks end."""
        out = []
        for i, kind in enumerate(protocol.WIRE_KINDS if e.name == "big-electric-pole" else ()):
            for at, unit in enumerate(e.extra.get(kind, [])):
                o = self.entities.get(unit)
                if o is not None and math.hypot(o.x - e.x, o.y - e.y) > 9 \
                        and (o.x // CHUNK, o.y // CHUNK) != (e.x // CHUNK, e.y // CHUNK):
                    out += [at * 3 + i, fixed(o.x) - fixed(e.x), fixed(o.y) - fixed(e.y), EID[o.name]]
        return out

    def undo_wires(self, entry, back):
        """wiring.lua reverse: undo of an addition and redo of a removal take the wires away."""
        on = (entry["what"] == "wire") != back
        touched = {}
        for w in entry["list"]:
            if w["a"].key() in self.entities and w["b"].key() in self.entities:
                self.set_wire(w["a"], w["b"], w["k"], on, *w.get("sides", (0, 0)))
                touched[w["a"].unit] = w["a"]
                touched[w["b"].unit] = w["b"]
        for e in touched.values():
            self.send_reliable({"t": "upd", "e": e.record()})

    def undo_tiles(self, entry, back):
        """tiles.lua reverse, without robots: the mock lays the tile undo or redo wants at once, and puts
        back or takes away the ghosts."""
        changed = []
        for rec in entry["list"]:
            tx, ty = rec["x"], rec["y"]
            if rec.get("ghost"):
                ghost_tile = rec["new"] if entry["what"] == "tiles" else rec["ghost"]
                want_ghost = (entry["what"] == "tiles") != back
                ghosts = [e for e in self.entities_at(tx + 0.5, ty + 0.5) if e.type == "tile-ghost" and e.extra.get("tg") == TID[ghost_tile]]
                if want_ghost and not ghosts:
                    self.add(Entity(self._unit(), "tile-ghost", tx + 0.5, ty + 0.5, 0, {"tg": TID[ghost_tile]}), announce=True)
                elif not want_ghost:
                    for g in ghosts:
                        self.remove(g)
                continue
            placed = entry["what"] == "tiles"
            want = (rec["old"] if back else rec["new"]) if placed else (rec["old"] if back else rec["under"])
            if self.tile_at(tx, ty) != want:
                if want in (t for t, _o, _w in TILE_ITEMS.values()) or want in (o for _t, o, _w in TILE_ITEMS.values()):
                    self.tile_overrides[(tx, ty)] = want
                else:
                    self.tile_overrides.pop((tx, ty), None)
                changed.append((tx, ty))
        self.send_tile_changes(changed)

    def repair_cmd(self, msg):
        """K13: `repair` {u, item, ...} while the client holds the button on it, as the mod's repair.lua; without
        a target it stops."""
        p = self.player
        e = self.entities.get(msg.get("u")) if isinstance(msg.get("u"), int) else None
        if e is None or msg.get("item") != "repair-pack" or e.unit not in self.building_hp:
            p["repair"] = None
            return
        r = p.get("repair")
        if r and r["unit"] == e.unit:
            r["until"] = self.tick + HOLD_TICKS
        elif not self.in_reach(e):
            p["repair"] = None
            self.message("Out of reach")
        else:
            p["repair"] = {"unit": e.unit, "until": self.tick + HOLD_TICKS}

    def tick_repair(self, p, inv):
        r = p.get("repair")
        if not r:
            return
        e = self.entities.get(r["unit"])
        if self.tick > r["until"] or e is None or r["unit"] not in self.building_hp or inv.get("repair-pack", 0) <= 0:
            p["repair"] = None
            return
        per = REPAIR_SPEED * REPAIR_MODIFIER.get(e.name, 1)
        hp = self.building_hp[e.unit]
        use = min(1.0, (BUILDING_HEALTH[e.name] - hp) / per)
        left = p.get("repair_left", REPAIR_DURABILITY) - use
        if left <= 0:
            inv["repair-pack"] -= 1
            left += REPAIR_DURABILITY
        p["repair_left"] = left
        r["at"] = self.tick
        if hp + use * per >= BUILDING_HEALTH[e.name] - 1e-6:
            del self.building_hp[e.unit]  # mended: its health bar goes
        else:
            self.building_hp[e.unit] = hp + use * per

    def in_reach(self, entity):
        x1, y1, x2, y2 = entity.box()
        p = self.player
        dx = max(x1 - p["x"], 0, p["x"] - x2)
        dy = max(y1 - p["y"], 0, p["y"] - y2)
        return math.hypot(dx, dy) <= REACH

    def radars(self):
        """[cx, cy, d, ...] for the radars in the mock's world (each reveals 3 chunks round its own)."""
        out = []
        for e in self.entities.values():
            if e.type == "radar":
                out += [math.floor(e.x / 32), math.floor(e.y / 32), 3]
        return out

    def roboports(self):
        """[(x, y, logistic radius, construction radius), ...] for the roboports in the mock's world."""
        return [(e.x, e.y, 25, 55) for e in self.entities.values() if e.type == "roboport"]

    def roboport_sees(self, cx, cy):
        """map.lua's roboport_sees: the chunk's centre in a roboport's construction area (H13)."""
        x, y = cx * 32 + 16, cy * 32 + 16
        return any(abs(x - rx) <= cr and abs(y - ry) <= cr for rx, ry, _, cr in self.roboports())

    def view_seen(self, x, y):
        """map.lua's view_filter: what the 3D remote view shows moving things in."""
        if not self.remote_view or self.surface == PLATFORM_SURFACE:
            return True
        cx, cy = math.floor(x / 32), math.floor(y / 32)
        if math.hypot(cx * 32 + 16 - self.player["x"], cy * 32 + 16 - self.player["y"]) <= 96 + 16:
            return True
        r = self.radars()
        if any(abs(cx - r[i]) <= r[i + 2] and abs(cy - r[i + 1]) <= r[i + 2] for i in range(0, len(r), 3)):
            return True
        return self.roboport_sees(cx, cy)

    def send_view_coverage(self):
        """`cov`, as map.lua sends it about once a second while the 3D remote view is on: on the
        platform everything is seen (`all`), elsewhere the radars and the character (on that surface)."""
        if self.surface == PLATFORM_SURFACE:
            self.send_now({"t": "cov", "si": self.surface_index(), "l": [], "all": 1})
            return
        self.send_now({"t": "cov", "si": self.surface_index(), "l": self.radars(),
                       "x": fixed(self.player["x"]), "y": fixed(self.player["y"]), "cr": 96})

    def covered(self, entity):
        """map.lua's covered: the ground round the character (96 tiles), radars' and roboports' chunks."""
        if math.hypot(entity.x - self.player["x"], entity.y - self.player["y"]) <= 96:
            return True
        cx, cy = math.floor(entity.x / 32), math.floor(entity.y / 32)
        r = self.radars()
        if any(abs(cx - r[i]) <= r[i + 2] and abs(cy - r[i + 1]) <= r[i + 2] for i in range(0, len(r), 3)):
            return True
        return self.roboport_sees(cx, cy)

    def open_screen(self, msg):
        self.screen = None  # screens.lua: opening another entity ends the open screen, even if it fails
        target = self.find(msg)
        if target is not None and target.type == "cargo-bay":  # a bay opens its hub's window, as in Factorio
            target = self.entities.get(self.platform.get("hub") or 0) or target
        if target is not None and target.type in NO_WINDOW:
            return  # entity_ui.lua: Factorio opens nothing for these
        if target is not None and target.type == "character-corpse":  # corpses.lua: with the hands only
            if msg.get("rv") or not self.in_reach(target):
                return self.refuse("Out of reach")
            self.screen = {"unit": protocol.corpse_window(fixed(target.x), fixed(target.y)), "sent": 0, "due": self.tick,
                           "remote": False, "corpse": target}
            return
        if target is None or not target.unit or self.machine(target) is None:
            return self.refuse_any("Nothing to open there")
        remote = False
        if not self.in_reach(target):
            if not (msg.get("rv") and self.covered(target)):
                return self.message("Not in radar or roboport coverage" if msg.get("rv") else "Out of reach")
            remote = True  # from the remote view: settings only
        self.screen = {"unit": target.unit, "sent": 0, "due": self.tick, "remote": remote}

    def screen_entity(self, msg=None):
        """The open screen's entity (if `msg` names it), or None."""
        sc = self.screen
        if sc is None or (msg is not None and int(msg.get("u", 0)) != sc["unit"]):
            return None
        return sc.get("corpse") or self.entities.get(sc["unit"]) or self.mover_entity(sc["unit"])

    def close_screen(self, why=None):
        unit = self.screen["unit"]
        self.screen = None
        if why:
            self.message(why)
        self.send_now({"t": "gui", "u": unit, "closed": True})

    def give(self, item, count):
        inv = self.player["inventory"]
        inv[item] = inv.get(item, 0) + count

    def module_request(self, msg):
        """`modreq`: a module or remote inventory item asked for or marked for removal."""
        entity = self.entities.get(int(msg.get("u", 0)))
        m = self.machine(entity) if entity else None
        role = str(msg.get("role", "modules") or "modules")
        if m is None or role not in m["inv"]:
            return self.refuse_any("That has no module slots" if role == "modules" else "That has no such inventory")
        slot = int(msg["s"]) - 1 if "s" in msg else None
        if role != "modules":
            irq = m.setdefault("irq", {})
            rrq = m.setdefault("rrq", {})
            if msg.get("clr") == 1:
                if slot is None:
                    irq.pop(role, None)
                    rrq.pop(role, None)
                else:
                    if role in irq:
                        irq[role] = [r for r in irq[role] if r[0] != slot + 1]
                        if not irq[role]:
                            irq.pop(role, None)
                    if role in rrq:
                        rrq[role] = [r for r in rrq[role] if r[0] != slot + 1]
                        if not rrq[role]:
                            rrq.pop(role, None)
            elif msg.get("rm") == 1 and slot is not None:
                arr = rrq.setdefault(role, [])
                kept = [r for r in arr if r[0] != slot + 1]
                if len(kept) == len(arr):
                    kept.append([slot + 1, max(1, int(msg.get("n", 1) or 1))])
                if kept:
                    rrq[role] = kept
                else:
                    rrq.pop(role, None)
            else:
                item = str(msg.get("item", ""))
                q = str(msg.get("q", "normal") or "normal")
                n = max(1, int(msg.get("n", 1) or 1))
                at = slot if slot is not None else 0
                arr = [r for r in irq.get(role, []) if r[0] != at + 1]
                arr.append([at + 1, item, n, q])
                irq[role] = arr
            if self.screen and self.screen["unit"] == entity.unit:
                self.screen["due"] = self.tick
            return
        n = SLOT_SIZES["modules"]
        mrq = m.setdefault("mrq", [""] * n)
        rrq = m.setdefault("rrq", {})
        if msg.get("clr") == 1:
            for i in range(n):
                if slot is None or i == slot:
                    mrq[i] = ""
            if slot is None:
                rrq.pop("modules", None)
            elif "modules" in rrq:
                rrq["modules"] = [r for r in rrq["modules"] if r[0] != slot + 1]
                if not rrq["modules"]:
                    rrq.pop("modules", None)
        elif msg.get("rm") == 1 and slot is not None:
            arr = rrq.setdefault("modules", [])
            kept = [r for r in arr if r[0] != slot + 1]
            if len(kept) == len(arr):
                kept.append([slot + 1, 1])
            if kept:
                rrq["modules"] = kept
            else:
                rrq.pop("modules", None)
        else:
            item = str(msg.get("item", ""))
            if item not in MODULES:
                return self.refuse_any("That isn't a module")
            inv = self.player["inventory"]
            if slot is None and self.in_reach(entity) and inv.get(item, 0) > 0 and sum(m["inv"]["modules"].values()) < n:
                inv[item] -= 1
                m["inv"]["modules"][item] = m["inv"]["modules"].get(item, 0) + 1
            else:
                free = [i for i in range(n) if not mrq[i] and i >= sum(m["inv"]["modules"].values())]
                at = slot if slot is not None else (free[0] if free else None)
                if at is None:
                    return self.refuse_any("The module slots are full")
                mrq[at] = item
                self.message("Module requested: %d of %d slots" % (sum(1 for r in mrq if r), n))
        if self.screen and self.screen["unit"] == entity.unit:
            self.screen["due"] = self.tick

    def screen_command(self, t, msg):
        sc, entity = self.screen, self.screen_entity(msg)
        if entity is None:
            return
        if t == "put" and sc.get("corpse"):
            return self.refuse_any("Can't put that in there")
        if not self.in_reach(entity):
            if not (sc.get("remote") and self.covered(entity)):
                return self.close_screen("Out of reach")
            if t in ("take", "put"):
                return self.message("Out of reach")
        sc["due"] = self.tick
        m, kind, inv = self.machine(entity), SCREEN_KINDS.get(entity.type, "other"), self.player["inventory"]
        item, n = str(msg.get("item", "")), max(1, int(msg.get("n", 1)))
        if t == "set_recipe":
            recipe = str(msg.get("recipe", ""))
            if kind != "crafter":
                return self.refuse_any("This machine's recipe can't be changed")
            if m.get("fixed_recipe"):
                return self.refuse_any("This machine's recipe can't be changed")
            if recipe and recipe not in MACHINE_RECIPES:
                return self.refuse_any(f"Can't make {recipe} here")
            if self.cant_craft(recipe):
                return self.refuse_any(self.cant_craft(recipe))
            for role in ("input", "output"):
                for k, v in m["inv"][role].items():
                    self.give(k, v)
                m["inv"][role] = {}
            m["recipe"], m["progress"] = recipe or None, 0
        elif t == "take":
            inv_role = msg.get("inv")
            if inv_role in (None, "hand") and "ins" in m and isinstance(m["ins"].get("h"), list) and len(m["ins"]["h"]) >= 2:
                h = m["ins"]["h"]
                if (not item or h[0] == item) and n > 0:
                    moved = min(n, int(h[1]))
                    if moved > 0:
                        self.give(h[0], moved)
                        n -= moved
                        rem = int(h[1]) - moved
                        if rem > 0:
                            h[1] = rem
                        else:
                            m["ins"].pop("h", None)
            if inv_role in (None, "belt_1", "belt_2") and "bl" in m:
                lanes = [0] if inv_role == "belt_1" else ([1] if inv_role == "belt_2" else [0, 1])
                for li in lanes:
                    kept = []
                    for entry in m["bl"][li]:
                        ename, ecnt = entry.get("name", ""), int(entry.get("count", 0))
                        if (not item or ename == item) and ecnt > 0 and n > 0:
                            moved = min(n, ecnt)
                            self.give(ename, moved)
                            n -= moved
                            ecnt -= moved
                        if ecnt > 0:
                            kept.append({"name": ename, "count": ecnt})
                    m["bl"][li] = kept
            for role, contents in m["inv"].items():
                if inv_role in (None, role) and contents.get(item, 0) > 0 and n > 0:
                    moved = min(n, contents[item])
                    contents[item] -= moved
                    if not contents[item]:
                        del contents[item]
                    self.give(item, moved)
                    n -= moved
        elif t == "put":
            moved = min(n, inv.get(item, 0))
            role = None
            if kind == "container":
                role = "chest"
            elif item in FUELS and "fuel" in m["inv"]:
                role = "fuel"
            elif kind == "furnace" and item in SMELTING:
                role = "input"
            elif kind == "crafter" and m["recipe"] and item in MACHINE_RECIPES[m["recipe"]][0]:
                role = "input"
            elif kind == "lab" and item.endswith("science-pack"):
                role = "input"
            if not moved or role is None:
                return self.refuse_any(f"Can't put {item} in there")
            inv[item] -= moved
            m["inv"][role][item] = m["inv"][role].get(item, 0) + moved
        self.send_inventory()

    def run_machine(self, m, kind):
        """Crafts the open machine's recipe while it has what it needs."""
        if m.get("gallery"):
            return  # the gallery's machines stay as they were made (mock_machines.py)
        inp, out = m["inv"].get("input", {}), m["inv"].get("output", {})
        if kind == "crafter" and m["recipe"]:
            needs, (product, count) = MACHINE_RECIPES[m["recipe"]]
        elif kind == "furnace":
            ore = next((k for k in inp if k in SMELTING and inp[k] > 0), None)
            fuel = m["inv"]["fuel"]
            if ore is None or not any(fuel.values()):
                return
            needs, (product, count) = {ore: 1}, (SMELTING[ore], 1)
            m["recipe"] = product
        else:
            return
        if not all(inp.get(k, 0) >= v for k, v in needs.items()):
            return
        m["progress"] += 1
        if m["progress"] >= CRAFT_TICKS:
            m["progress"] = 0
            m["finished"] = m.get("finished", 0) + 1
            for k, v in needs.items():
                inp[k] -= v
                if not inp[k]:
                    del inp[k]
            out[product] = out.get(product, 0) + count
            if kind == "furnace" and self.rng.random() < 0.25:
                fuel = m["inv"]["fuel"]
                k = next(k for k in fuel if fuel[k] > 0)
                fuel[k] -= 1
                if not fuel[k]:
                    del fuel[k]

    def tick_screen(self):
        sc = self.screen
        if sc is None:
            return
        entity = self.screen_entity()
        if sc.get("corpse") and not any(self.machine(entity)["inv"]["chest"].values()):
            self.remove(entity)  # its last thing was taken
            entity = None
        if entity is None:
            return self.close_screen()
        m, kind = self.machine(entity), SCREEN_KINDS.get(entity.type, "other")
        self.run_machine(m, kind)
        if self.tick < sc["due"]:
            return
        if not self.in_reach(entity) and not (sc.get("remote") and self.covered(entity)):
            return self.close_screen("Out of reach")
        sc["due"] = self.tick + SCREEN_INTERVAL
        msg = {"t": "gui", "u": sc["unit"], "p": EID[entity.name], "kind": kind,
               "inv": {role: [[k, v] for k, v in contents.items() if v > 0] for role, contents in m["inv"].items()},
               "slots": {role: fill_slots(contents, m.get("sizes", {}).get(role) or mock_machines.slot_count(m, role, SLOT_SIZES.get(role, 4), entity.type))
                         for role, contents in m["inv"].items()}}
        msg["status"] = "low_power" if entity is self.low_power and self.low_power_now() else "working"
        if "cb" in m:
            msg["cb"] = m["cb"]
        for field in ("ldr", "inf", "ipf", "link", "eei", "ins", "spl", "bar", "col", "pf", "spk", "dp", "sw", "tgt", "ao", "bu", "guns", "desc", "veh", "art", "pl", "bl"):
            if field in m:
                msg[field] = m[field]
        if "cargo" in m["inv"] or "trunk" in m["inv"]:
            msg["wfl"] = [[i, item] for i, item in sorted(m.get("filters", {}).items())]
        if any(m.get("mrq", [])):
            msg["mrq"] = m["mrq"]
        if m.get("irq"):
            msg["irq"] = m["irq"]
        if m.get("rrq"):
            msg["rrq"] = m["rrq"]
        if sc.get("remote") and not self.in_reach(entity):
            msg["far"] = 1
        if "cc" in m:
            nets = self.circuit_networks(entity)
            msg["cc"] = {"o": m["cc"]["o"], "w": 1 if nets else 0, "nets": {"r": nets.get("r", 0), "g": nets.get("g", 0)},
                         "f": m["cc"]["f"]}
            if "connect_to_logistic_network" in m["cc"]["f"]:
                msg["cc"]["ln"] = 1 if self.roboport is not None and abs(entity.x - self.roboport.x) <= LOGISTIC_REACH                     and abs(entity.y - self.roboport.y) <= LOGISTIC_REACH else 0
        if "lg" in m:
            msg["lg"] = dict(m["lg"], net=self.network_summary(True))
        if kind == "train":
            msg["tr"] = self.train_info()
        elif kind == "stop":
            # The mock's one train has every stop in its schedule; it heads for the current one.
            tr = self.train_info()
            here = tr["dest"] == m["stop"]["name"] and not self.train["manual"]
            named = sum(1 for e in self.entities.values() if e.type == "train-stop" and e.extra.get("n", "") == m["stop"]["name"])
            msg["stop"] = dict(m["stop"], count=1 if here else 0, named=max(1, named),
                               trs=[[tr["id"], tr["state"], 1 if here else 0, TRAIN_UNITS[0], tr.get("dist", -1), tr["dest"]]])
        # What a wired constant combinator puts on the entity's red network (and the network ids).
        nets = self.circuit_networks(entity)
        if nets:
            red = []
            for u in entity.extra.get("r", []):
                src = self.entities.get(u)
                if src is not None and src.type == "constant-combinator" and self.machine(src)["cb"].get("enabled", True):
                    red += [list(x[:3]) + [q for q in x[3:4] if q not in ("", "normal")] for x in self.machine(src)["cb"]["signals"]]
            msg["sig"] = {"r": red, "g": []}
            for wire in ("r", "g"):
                if wire in nets:
                    msg["sig"][wire + "i"] = nets[wire]
        if kind == "crafter":
            msg["pw"] = 400 if msg["status"] == "low_power" else 1000
        if entity.unit in self.fluids:
            msg["fb"] = [[name, amount, cap, temp] for name, amount, cap, temp in self.fluids[entity.unit]]
        if kind in ("crafter", "furnace"):
            if m["recipe"]:
                msg["recipe"] = m["recipe"]
            msg["pr"] = int(m["progress"] * 1000 / CRAFT_TICKS)
            if m["recipe"]:
                msg["ps"] = 1000 * TICKS_PER_SECOND // CRAFT_TICKS
        if kind == "crafter" and sc["sent"] % RECIPE_LIST_EVERY == 0:
            msg["rl"] = list(MACHINE_RECIPES)
        extra = self.space.gui_fields(entity, m, kind)
        quality_slot = extra.pop("quality_slot", None)
        if quality_slot and isinstance(msg["slots"].get(quality_slot[0], [0])[quality_slot[1]], list):
            msg["slots"][quality_slot[0]][quality_slot[1]] = msg["slots"][quality_slot[0]][quality_slot[1]][:2] + [quality_slot[2]]
        msg.update(extra)
        mock_machines.fill(msg, entity, m, kind, MACHINE_RECIPES, SMELTING, "rl" in msg or sc["sent"] % RECIPE_LIST_EVERY == 0)
        sc["sent"] += 1
        # (screens.lua split_lists) A list too long for the state goes ahead of it.
        if "rl" in msg and len(json.dumps([msg["rl"], msg.get("rg")])) > LIST_PART_BYTES:
            for k in ("rl", "rg"):
                self.send_long(self.send_now, {"t": "gl", "u": msg["u"], "lk": k}, msg.pop(k, []))
        self.send_now(msg)

    # --- Factorio's world controls and entity windows (ui_actions.lua, entity_ui.lua) --------

    def world_control(self, t, msg):
        p, inv = self.player, self.player["inventory"]
        if t == "drop":
            item = str(msg.get("item", ""))
            if inv.get(item, 0) < 1:
                return self.refuse_any(f"You have no {item}")
            x, y = msg.get("x", 0) / 256, msg.get("y", 0) / 256
            if math.hypot(x - p["x"], y - p["y"]) > 10:
                return self.refuse("Out of reach")
            inv[item] -= 1
            if self.tile_at(math.floor(x), math.floor(y)) in ("lava", "lava-hot"):  # it burns up, with a puff
                self.send_now({"t": "esnd", "p": 0, "c": "bd", "x": msg.get("x", 0), "y": msg.get("y", 0)})
            else:
                self.ground.append([item, x, y])
            self.send_inventory()
        elif t == "fast":
            target = self.find(msg)
            m = self.machine(target) if target is not None and target.unit else None
            if m is None:
                return
            if not self.in_reach(target):
                return self.message("Out of reach")
            item = msg.get("item")
            half = msg.get("half") == 1
            if item:
                n = min(inv.get(item, 0), int(msg.get("n", 0)) or stack_size(item))
                n = math.ceil(n / 2) if half else n
                role = "chest" if "chest" in m["inv"] else ("fuel" if item in FUELS and "fuel" in m["inv"] else "input")
                if n <= 0 or role not in m["inv"]:
                    return self.refuse_any(f"Can't put {item} in there")
                inv[item] -= n
                m["inv"][role][item] = m["inv"][role].get(item, 0) + n
            else:
                for role in ("output", "chest"):
                    for k, v in list(m["inv"].get(role, {}).items()):
                        n = math.ceil(v / 2) if half else v
                        m["inv"][role][k] = v - n
                        if not m["inv"][role][k]:
                            del m["inv"][role][k]
                        self.give(k, n)
            # `hs` (the held stack's slot, emptied first) needs nothing here: slots come from the totals.
            self.send_inventory()
            self.send_slots()  # at once, as the mod does: the client's hand and sound follow them
            if self.screen:
                self.screen["due"] = self.tick
        elif t == "paste_settings":
            f = msg.get("f")
            source = self.find({"u": f[0], "p": f[1], "x": f[2], "y": f[3]}) if isinstance(f, list) and len(f) == 4 else None
            target = self.find(msg)
            if source is None or target is None:
                if msg.get("drag") != 1:
                    self.send_now({"t": "ui_sfx", "s": "cannot-build"})
                    self.message("Nothing to paste to")
                return
            ms, mt = self.machine(source), self.machine(target)
            if ms is not None and mt is not None and SCREEN_KINDS.get(source.type) == SCREEN_KINDS.get(target.type) == "crafter":
                mt["recipe"], mt["progress"] = ms["recipe"], 0
            if source.type == target.type and source.dir != target.dir:
                target.dir = source.dir
                self.send_reliable({"t": "upd", "e": target.record()})
            self.send_now({"t": "ui_sfx", "s": "entity-settings-pasted"})
            self.message("Settings pasted")
        elif t == "flip":
            target = self.find(msg)
            if target is not None:
                if target.type in ("inserter", "mining-drill", "storage-tank"):
                    # B6: as 2.1's LuaEntity.flip, over the map's axis (H: east <-> west, V: north <-> south),
                    # the record's `mi` while flipped.
                    target.dir = (16 - target.dir) % 16 if msg.get("v") != 1 else (24 - target.dir) % 16
                    if target.extra.pop("mi", None) is None:
                        target.extra["mi"] = 1
                elif msg.get("v") == 1:  # the mock has no mirroring; a vertical flip still turns it
                    target.dir = (target.dir + 8) % 16
                self.send_reliable({"t": "upd", "e": target.record()})
        elif t == "copy":
            if msg.get("bp") != 1:
                self.clip_q = clip_number(msg.get("q"))
            x1, x2 = sorted((msg.get("x1", 0) / 256, msg.get("x2", 0) / 256))
            y1, y2 = sorted((msg.get("y1", 0) / 256, msg.get("y2", 0) / 256))
            cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
            found = [e for e in self.entities.values() if e.unit and x1 <= e.x <= x2 and y1 <= e.y <= y2
                     and e.type not in ("resource", "tree", "simple-entity", "entity-ghost", "unit-spawner")]
            if msg.get("cut") == 1:  # the mock doesn't copy ghosts, but cutting still deletes them
                self.remove_ghosts(x1, y1, x2, y2)
            if not found:
                self.send_clip(l=[])
                return self.refuse_any("Nothing to copy there")
            to = self.numbered_slot(msg, "to")
            gone = to == 0 and int(msg.get("to", 0)) > 0  # a new one keeps the selection
            if msg.get("bp") == 1 and to != 0:
                # Select new contents: into that blueprint, its name kept.
                old = bp_decode(self.planner_string(to) or "")
                if "blueprint" not in old:
                    return self.refuse_any("That isn't a blueprint")
                body = {"item": "blueprint", "version": GAME_VERSION,
                        "entities": [{"entity_number": n + 1, "name": e.name, "position": {"x": e.x - cx, "y": e.y - cy},
                                      "direction": e.dir} for n, e in enumerate(found)]}
                for k in ("label", "description", "icons"):
                    if k in old["blueprint"]:
                        body[k] = old["blueprint"][k]
                data = bp_encode({"blueprint": body})
                if to == -1:
                    self.lib_cursor = data
                else:
                    self.planner_data[to] = data
                self.send_reliable({"t": "bp_ok", "q": 0, "i": to, "item": "blueprint", "new": 1})
                return self.message("Blueprint contents replaced")
            if msg.get("bp") == 1:
                inv["blueprint"] = inv.get("blueprint", 0) + 1
                self.send_inventory()
                return self.message("That blueprint isn't in the inventory any more: a new one was added" if gone
                                    else "Blueprint added to the inventory")
            # Around the middle of the footprints, as the mod sends it (ui_actions.send_clip).
            boxes = [e.box() for e in found]
            mx = (min(b[0] for b in boxes) + max(b[2] for b in boxes)) / 2
            my = (min(b[1] for b in boxes) + max(b[3] for b in boxes)) / 2
            self.clipboard = [[EID[e.name], fixed(e.x - mx), fixed(e.y - my), e.dir] for e in found]
            self.clip_history = (self.clip_history + [self.clipboard])[-20:]
            self.clip_at = 0
            if (x2 - x1) * (y2 - y1) > BIG_AREA and not self.clip_q:
                self.send_clip(l=[])  # (area_jobs.lua: a big copy takes a while; a client that numbers its copies knows, for others the old one is gone at once)
            self.send_clip()
            if msg.get("cut") == 1:
                for e in found:
                    e.extra["d"] = 1
                    self.send_reliable({"t": "upd", "e": e.record()})
        elif t == "paste":
            if "q" in msg and clip_number(msg["q"]) != self.clip_q:  # the client draws another copy
                self.send_clip(clip_number(msg["q"]))
                return self.refuse_any("The clipboard has changed: click again to paste it")
            if not self.clipboard:
                return self.refuse_any("The clipboard is empty")
            self.place_undoably(functools.partial(
                self.place_clip, self.clipboard, msg.get("x", 0) / 256, msg.get("y", 0) / 256, int(msg.get("d", 0)) % 16,
                *protocol.paste_options(msg)), msg.get("st"))
        elif t == "alt":
            self.alt = msg.get("on") == 1
        elif t == "altc":
            # J6: the chests' contents while Alt-mode is on (alt_mode.lua's contents rounds).
            was_on = self.altc is not None
            self.altc = ({"g": int(msg.get("g", 0)), "sent": {}, "msent": {}, "lf": msg.get("lf") == 1}
                         if msg.get("on") == 1 else None)
            if self.client.get("rb"):
                if self.altc is not None and not was_on:
                    self._send_robot_cargo()
                elif self.altc is None and was_on:
                    self.send_now({"t": "rc", "l": []})
        elif t == "chat":
            text = str(msg.get("text", ""))[:500]
            if text:
                print(f"chat: {text}")
                said = {"t": "chat", "from": "Zenith", "text": text}
                if msg.get("to"):
                    said["to"] = str(msg["to"])
                self.send_now(said)
        elif t == "tile":
            self.place_tiles(msg)
        elif t == "tile_mine":
            self.mine_tiles(msg)
        elif t == "throw":
            self.throw(msg)
        elif t == "rails":
            self.build_rails(msg)
        elif t == "stats":
            kind = msg.get("kind") if msg.get("kind") in STATS else "item"
            prec = max(1, min(9, int(msg.get("prec", 2)))) if isinstance(msg.get("prec"), int) else 2
            scale = [1, 1, 1.1, 0.9, 1.2, 1.0, 0.8, 1.0, 1.0][prec - 1]
            q = msg.get("q") if isinstance(msg.get("q"), str) and msg.get("q") else "separate"
            raw = list(STATS[kind])
            if kind == "item":
                uncommon = ["iron-plate@uncommon", 4.0, 1.0, 240, 60]
                if q == "separate":
                    raw.append(uncommon)
                elif q == "merged":
                    raw[0] = [raw[0][0], raw[0][1] + uncommon[1], raw[0][2] + uncommon[2], raw[0][3] + uncommon[3], raw[0][4] + uncommon[4]]
                elif q == "uncommon":
                    raw = [uncommon]
                elif q != "normal":
                    raw = []
            elif kind in ("build", "kill", "electric") and q not in ("separate", "merged", "normal"):
                raw = []
            rows = [[r[0], round(r[1] * scale, 2), round(r[2] * scale, 2), r[3], r[4]] for r in raw]
            if prec == 9:  # "All": the rows by all-time totals
                rows.sort(key=lambda r: -max(r[3], r[4]))
            extra = self.stats_extra(kind, msg, rows, self.surface_index())
            if kind == "electric":
                # flow_last_tick in joules per tick: met, demand, used, available, stored, capacity
                demand = sum(r[1] for r in rows) / 60 / 60
                avail = sum(r[2] for r in rows) / 60 / 60
                extra["ef"] = [round(min(demand, avail), 2), round(demand, 2), round(min(demand, avail), 2),
                               round(avail, 2), 2500000.0, 5000000.0]
            self.send_now(dict({"t": "stats", "kind": kind, "prec": prec, "l": rows}, **extra))

    def open_machine(self, msg):
        """The insides of the open screen's entity if `u` names it, else None."""
        entity = self.screen_entity(msg)
        return self.machine(entity) if entity else None

    def filter_open_slot(self, msg, item):
        """screens.lua set_open_filter: a slot of the open wagon's cargo or vehicle's trunk."""
        m, i = self.open_machine(msg), int(msg.get("i", 0))
        role = next((r for r in ("cargo", "trunk") if m is not None and r in m["inv"]), None)
        if role is None or not 1 <= i <= SLOT_SIZES.get(role, 4):
            return
        filters = m.setdefault("filters", {})
        if item:
            filters[i] = item
        else:
            filters.pop(i, None)
        self.screen["due"] = self.tick

    def editor_setting(self, m, msg):
        """The map editor entities' settings (entity_ui.lua EDITOR_SET); each has only its own fields."""
        if not {"inf", "ipf", "link", "eei"} & set(m):
            return self.refuse_any("That has no such settings")
        if "inf" in m:
            if "inf" in msg:
                rows = [r for r in m["inf"]["f"] if r[0] != msg["inf"][0]]
                m["inf"]["f"] = sorted(rows + ([(msg["inf"] + ["normal"])[:5]] if msg["inf"][1] else []))
            m["inf"]["rm"] = msg.get("rm", m["inf"]["rm"])
        if "ipf" in m and "ipf" in msg:
            m["ipf"] = (msg["ipf"] + [15])[:4] if msg["ipf"][0] else []
        if "link" in m:
            m["link"] = msg.get("link", m["link"])
        if "eei" in m:
            m["eei"].update({k: msg[k] for k in ("prod", "use", "buf") if k in msg})

    def entity_setting(self, t, msg):
        m = self.open_machine(msg)
        if m is None:
            return
        sc = self.screen
        sc["due"] = self.tick
        if t == "set_inserter":
            if "ins" not in m:
                return self.refuse_any("That isn't an inserter")
            ins = m["ins"]
            if isinstance(msg.get("f"), list) and ins["n"]:
                was = list(zip(ins["f"], ins.get("q", []), ins.get("qc", [])))
                ins["f"] = [str(v) if isinstance(v, str) and v in IID else "" for v in (msg["f"] + [""] * ins["n"])[:ins["n"]]]
                # q and qc by slot, as entity_ui.lua: only when a filter is more than a name of normal quality.
                if isinstance(msg.get("q"), list):
                    q = [str(v) for v in (msg["q"] + [""] * ins["n"])[:ins["n"]]]
                    qc = msg.get("qc") if isinstance(msg.get("qc"), list) else []
                    qc = [str((qc + [""] * ins["n"])[i] or "=") if ins["f"][i] or q[i] else "" for i in range(ins["n"])]
                else:  # a client before q: a slot keeping its item keeps its quality
                    q, qc = ["normal" if f else "" for f in ins["f"]], ["=" if f else "" for f in ins["f"]]
                    for i, (name, old_q, old_qc) in enumerate(was[:ins["n"]]):
                        if name == ins["f"][i]:
                            q[i], qc[i] = old_q, old_qc
                if any((ins["f"][i] or q[i]) and (q[i], qc[i]) != ("normal", "=") for i in range(ins["n"])):
                    ins["q"], ins["qc"] = q, qc
                else:
                    ins.pop("q", None)
                    ins.pop("qc", None)
            if msg.get("m") in ("whitelist", "blacklist") and ins["n"]:
                ins["m"] = msg["m"]
            if msg.get("use") in (0, 1) and ins["n"]:
                ins["use"] = msg["use"]
            if msg.get("sp") in ("none", "fresh-first", "spoiled-first"):
                ins["sp"] = msg["sp"]
            if isinstance(msg.get("st"), int):
                ins["st"] = max(0, msg["st"])
        elif t == "set_loader":
            if "ldr" not in m:
                return self.refuse_any("That isn't a loader")
            ldr, i = m["ldr"], msg.get("i", 0)
            if isinstance(msg.get("f"), str) and 1 <= i <= ldr["n"]:
                ldr["f"][i - 1] = msg["f"] if msg["f"] in IID else ""
            if msg.get("m") in protocol.LOADER_MODES:
                ldr["m"] = msg["m"]
        elif t == "set_editor_entity":
            self.editor_setting(m, msg)
        elif t == "set_splitter":
            if "spl" not in m:
                return self.refuse_any("That isn't a splitter")
            for k in ("i", "o"):
                if msg.get(k) in ("left", "none", "right"):
                    m["spl"][k] = msg[k]
            if isinstance(msg.get("f"), str):
                m["spl"]["f"] = msg["f"] if msg["f"] in IID else ""
                q, qc = str(msg.get("q") or ""), str(msg.get("qc") or "=")
                if q and (q, qc) != ("normal", "="):
                    m["spl"]["q"], m["spl"]["qc"] = q, qc
                else:
                    m["spl"].pop("q", None)
                    m["spl"].pop("qc", None)
        elif t == "set_bar":
            if "bar" not in m:
                return self.refuse_any("This chest has no limit")
            role = "cargo" if "cargo" in m["inv"] else ("output" if m.get("kind") == "collector" else "chest")
            size = m.get("sizes", {}).get(role) or SLOT_SIZES.get(role, 39)
            m["bar"] = max(1, min(size, int(msg.get("n", size))))
        elif t == "set_lamp":
            if "ao" not in m:
                return self.refuse_any("That isn't a lamp")
            m["ao"] = 1 if msg.get("ao") == 1 else 0
        elif t == "set_desc":
            if "desc" not in m:
                return self.refuse_any("That isn't a combinator")
            m["desc"] = str(msg.get("text", ""))[:2000]
        elif t == "set_switch":
            if "sw" not in m:
                return self.refuse_any("That isn't a power switch")
            m["sw"] = 1 if msg.get("on") == 1 else 0
        elif t == "set_panel":
            if "dp" not in m:
                return self.refuse_any("That isn't a display panel")
            dp = m["dp"]
            if isinstance(msg.get("text"), str):
                dp["text"] = msg["text"][:500]
            if isinstance(msg.get("icon"), dict):
                dp["icon"] = msg["icon"]
            for k in ("show", "chart"):
                if msg.get(k) in (0, 1):
                    dp[k] = msg[k]
            if isinstance(msg.get("msgs"), list):
                dp["msgs"] = [{"text": str(r.get("text", ""))[:500], "icon": r.get("icon") if isinstance(r.get("icon"), dict) else {},
                               "cond": r.get("cond") if isinstance(r.get("cond"), dict) else dict(COND)}
                              for r in msg["msgs"] if isinstance(r, dict)]
        elif t == "set_cc":
            if "cc" not in m or not isinstance(msg.get("f"), dict):
                return self.refuse_any("Can't set that: No circuit settings here")
            for k, v in msg["f"].items():
                if k in m["cc"]["f"]:
                    m["cc"]["f"][k] = v
        elif t == "set_color":
            if "col" not in m or not (isinstance(msg.get("c"), list) and len(msg["c"]) == 3):
                return self.refuse_any("That has no colour to set")
            m["col"] = [max(0, min(255, int(v))) for v in msg["c"]]
            entity = self.screen_entity(msg)
            if entity.type == "train-stop":
                entity.extra["col"] = m["col"]
                self.send_reliable({"t": "upd", "e": entity.record()})
        elif t == "set_pump":
            if "pf" not in m:
                return self.refuse_any("That isn't a pump")
            m["pf"] = msg.get("f") if msg.get("f") in FID else ""
        elif t == "set_targets":
            if "tgt" not in m:
                return self.refuse_any("That isn't a turret")
            if isinstance(msg.get("l"), list):
                m["tgt"]["l"] = [n for n in msg["l"] if n in EID]
            if msg.get("ign") in (0, 1):
                m["tgt"]["ign"] = msg["ign"]
        elif t == "set_speaker":
            if "spk" not in m:
                return self.refuse_any("That isn't a programmable speaker")
            spk = m["spk"]
            for k in ("poly", "vctl", "pitch", "stop"):
                if msg.get(k) in (0, 1):
                    spk[k] = msg[k]
            if isinstance(msg.get("vol"), (int, float)):
                spk["vol"] = max(0.0, min(1.0, float(msg["vol"])))
            if msg.get("mode") in ("local", "surface", "global"):
                spk["mode"] = msg["mode"]
            if isinstance(msg.get("vsig"), dict):
                spk["vsig"] = msg["vsig"]
            if isinstance(msg.get("inst"), int) and 0 <= msg["inst"] < len(SPEAKER_INSTRUMENTS):
                if spk["inst"] != msg["inst"]:
                    spk["note"] = 0
                spk["inst"] = msg["inst"]
            if isinstance(msg.get("note"), int) and 0 <= msg["note"] < len(SPEAKER_INSTRUMENTS[spk["inst"]][1]):
                spk["note"] = msg["note"]
            if isinstance(msg.get("al"), dict):
                for k in ("show", "map"):
                    if msg["al"].get(k) in (0, 1):
                        spk["al"][k] = msg["al"][k]
                if isinstance(msg["al"].get("icon"), dict):
                    spk["al"]["icon"] = msg["al"]["icon"]
                if isinstance(msg["al"].get("msg"), str):
                    spk["al"]["msg"] = msg["al"]["msg"][:200]

    def alt_icon(self, e):
        """Alt-mode's icon of an entity, [kind, name, more?], or None (the mod's alt_mode.icon)."""
        m = self.machines.get(e.unit)
        kind = SCREEN_KINDS.get(e.type)
        if kind in ("crafter", "furnace"):
            # Unopened machines have the recipe their screen will show; one whose recipe was
            # cleared shows nothing, like the mod.
            recipe = m["recipe"] if m is not None else ("iron-gear-wheel" if kind == "crafter" else "iron-plate")
            return ["recipe", recipe] if recipe else None
        if kind == "inserter" and m and m["ins"]["n"] and any(m["ins"]["f"]):
            names = [f for f in m["ins"]["f"] if f]
            return ["item", names[0]] + ([names[1:]] if len(names) > 1 else [])
        if kind == "splitter" and m and m["spl"]["f"]:
            return ["item", m["spl"]["f"]]
        if e.type == "constant-combinator" and m and isinstance(m.get("cb"), dict):
            signals = [s for sec in m["cb"].get("sections") or [{"s": m["cb"].get("signals")}] if sec.get("on", 1)
                       for s in sec.get("s") or []]
            kinds = {}
            for s in signals:
                kinds.setdefault(s[1], s[0])
            names = list(kinds)[:4]
            return [kinds[names[0]], names[0]] + ([names[1:]] if len(names) > 1 else []) if names else None
        return None

    def panel_message(self, e):
        """A display panel's message as the mod's extra.dpm ([icon type, name, text, show]), None for none. The mock
        has no circuit network to judge the messages' conditions by: its panel's own icon and text."""
        m = self.machines.get(e.unit)
        dp = (m or {}).get("dp") if e.type == "display-panel" else None
        if not dp:
            return None
        icon = dp.get("icon") if isinstance(dp.get("icon"), dict) else {}
        name = str(icon.get("name") or "")
        text = str(dp.get("text") or "").encode("utf-8")[:200].decode("utf-8", "ignore")
        if not name and not text:
            return None
        return [str(icon.get("type") or "item") if name else "", name, text, 1 if dp.get("show") == 1 else 0]

    def refresh_alt(self, e):
        """Puts the entity's Alt-mode icon in its record (extra.ai, issue #9) and a display panel's message
        (extra.dpm); True if either changed."""
        if not e.unit:
            return False
        icon = self.alt_icon(e)
        spr = self.splitter_prio(e)
        dpm = self.panel_message(e)
        if icon == e.extra.get("ai") and spr == e.extra.get("spr") and dpm == e.extra.get("dpm"):
            return False
        for key, value in (("ai", icon), ("spr", spr), ("dpm", dpm)):
            if value:
                e.extra[key] = value
            else:
                e.extra.pop(key, None)
        return True

    def refresh_op(self, e):
        """Puts a combinator's operation in its record (extra.op, as circuits.lua); True if it changed."""
        if e.type not in COMBINATOR_OPS:
            return False
        cb = self.machine(e).get("cb") or {}
        if e.type == "decider-combinator":
            conditions = cb.get("conditions")
            first = conditions[0] if isinstance(conditions, list) and conditions else {}
            what = first.get("comparator", "<") if isinstance(first, dict) else ""
        elif e.type == "selector-combinator":
            what = cb.get("operation", "select")
            if what == "select":
                what = "least" if cb.get("select_max") is False else "most"
        else:
            what = cb.get("operation", "*")
        op = COMBINATOR_OPS[e.type].get(str(what))
        if op == e.extra.get("op"):
            return False
        if op:
            e.extra["op"] = op
        else:
            e.extra.pop("op", None)
        return True

    def tick_mines(self):
        """Mines whose time is up lose extra.lm; nothing is sent, as in the mod."""
        for key in [k for k, due in self.arming.items() if self.tick >= due]:
            del self.arming[key]
            if key in self.entities:
                self.entities[key].extra.pop("lm", None)

    def splitter_prio(self, e):
        """A splitter's priorities as the mod's extra.spr (input then output, l/n/r), None for none."""
        m = self.machines.get(e.unit)
        if not (m and "spl" in m):
            return None
        code = "".join({"left": "l", "right": "r"}.get(m["spl"].get(k), "n") for k in ("i", "o"))
        return None if code == "nn" else code

    def tick_alt(self):
        if self.tick % ALT_INTERVAL:
            return
        # The mod watches furnaces and wired machines; the mock looks at its opened machines (the only
        # ones whose recipe or filters change) and sends what changed (`aiu`).
        changed = []
        spr = []
        dpm = []
        for unit in list(self.machines):
            e = self.entities.get(unit)
            if e is not None and self.refresh_alt(e) and self.watched(e):
                icon = e.extra.get("ai")
                changed.append([unit] + (icon if icon else [""]))
                if "spl" in self.machines[unit]:
                    spr.append([unit, e.extra.get("spr", "")])
                if "dp" in self.machines[unit]:
                    dpm.append([unit] + (e.extra.get("dpm") or [""]))
        if changed:
            msg = {"t": "aiu", "l": changed}
            if spr:
                msg["spr"] = spr
            if dpm:
                msg["dpm"] = dpm
            self.send_reliable(msg)
        self.tick_alt_contents()
        if not self.alt:
            return
        # A client from before issue #9 asks with `alt`: the icons near the focus once a second.
        fx, fy, fr = self.focus
        icons = []
        for e in self.entities.values():
            if e.unit and abs(e.x - fx) <= fr and abs(e.y - fy) <= fr:
                icon = self.alt_icon(e)
                if icon:
                    icons.append([e.unit] + icon)
        self.send_now({"t": "ai", "l": icons[:400]})

    @staticmethod
    def chest_icons(m):
        """The kinds a chest holds most of, most first, up to four (alt_mode.lua's contents), or None."""
        chest = (m or {}).get("inv", {}).get("chest", {})
        names = sorted((k for k, v in chest.items() if v > 0), key=lambda k: (-chest[k], k))[:4]
        return names or None

    @staticmethod
    def machine_alt_icons(entity, m):
        """K1, K2: the modules in a machine (one icon each) and a lab's science packs (one a slot, in the lab's
        slot order), as alt_mode.lua's machine_icons; ([], []) for none. Where the packs go, a gun turret's
        ammo and a locomotive's fuel, a kind a slot."""
        seq = ALT_LAYOUT.get(entity.name, (None, None))[1]
        inv = (m or {}).get("inv", {})
        if not seq:
            return [], []
        kinds = {r[0] for r in seq}
        if "c" in kinds:  # a wagon: the four kinds it holds most of, most first
            held = inv.get("cargo", {})
            return [], sorted((k for k, v in held.items() if v > 0), key=lambda k: (-held[k], k))[:4]
        if kinds & {"a", "f"}:
            held = inv.get("turret_ammo" if "a" in kinds else "fuel", {})
            return [], sorted(k for k, v in held.items() if v > 0)
        modules = [k for k, v in inv.get("modules", {}).items() for _ in range(v)] if "m" in kinds else []
        packs = []
        if "l" in kinds:
            held = inv.get("input", {})
            order = mock_machines.LAB_INPUTS + [k for k in mock_machines.BIOLAB_INPUTS if k not in mock_machines.LAB_INPUTS]
            packs = [k for k in order if held.get(k, 0) > 0] + sorted(k for k in held if k not in order and held[k] > 0)
        return modules, packs

    def tick_alt_machines(self):
        """K1, K2: in the same rounds, `am` with the machines in the focus square whose modules or packs changed;
        the locomotives too, where they are now."""
        c = self.altc
        fx, fy, fr = self.focus
        seen, rows = set(), []
        sent = c.setdefault("msent", {})
        locomotives = [e for e in (self.mover_entity(m["unit"]) for m in self.movers if m["name"] == "cargo-wagon" or (m["name"] == "locomotive" and c.get("lf"))) if e]
        for e in list(self.entities.values()) + locomotives:
            if (not e.unit or not ALT_LAYOUT.get(e.name, (None, None))[1] or not self.watched(e)
                    or abs(e.x - fx) > fr or abs(e.y - fy) > fr):
                continue
            modules, packs = self.machine_alt_icons(e, self.machine(e))
            sig = (tuple(modules), tuple(packs)) if modules or packs else None
            if sig:
                seen.add(e.unit)
            if sig != sent.get(e.unit):
                if sig:
                    sent[e.unit] = sig
                    rows.append([e.unit, modules or 0] + ([packs] if packs else []))
                else:
                    sent.pop(e.unit, None)
                    rows.append([e.unit])
        for unit in [u for u in sent if u not in seen]:
            del sent[unit]
            rows.append([unit])
        if rows:
            self.send_reliable({"t": "am", "g": c["g"], "l": rows})

    def tick_alt_contents(self):
        """J6: once a second while `altc` is on, `ac` with the chests in the focus square whose icons changed."""
        c = self.altc
        if c is None:
            return
        self.tick_alt_machines()
        fx, fy, fr = self.focus
        seen, rows = set(), []
        for e in self.entities.values():
            if (not e.unit or SCREEN_KINDS.get(e.type) != "container" or not self.watched(e)
                    or abs(e.x - fx) > fr or abs(e.y - fy) > fr):
                continue
            names = self.chest_icons(self.machine(e))
            if names:
                seen.add(e.unit)
            if names != c["sent"].get(e.unit):
                if names:
                    c["sent"][e.unit] = names
                    rows.append([e.unit, names[0]] + ([names[1:]] if len(names) > 1 else []))
                else:
                    c["sent"].pop(e.unit, None)
                    rows.append([e.unit])
        for unit in [u for u in c["sent"] if u not in seen]:
            del c["sent"][unit]
            rows.append([unit])
        if rows:
            self.send_reliable({"t": "ac", "g": c["g"], "l": rows})

    # --- the UI data ------------------------------------------------------------------------

    def main_slots(self):
        """The main inventory slot by slot. The rest of the mock adds and removes totals in
        player["inventory"]; this keeps the layout the client arranged and fits changes into it."""
        inv, layout = self.player["inventory"], self.layout
        # L7: what a build, drop, tile or capsule spent leaves the stack the client's hand holds (`hs`) first.
        held = layout[self.pay_slot - 1] if 1 <= self.pay_slot <= len(layout) else None
        if held:
            extra = sum(s[1] for s in layout if s and s[0] == held[0]) - inv.get(held[0], 0)
            if extra > 0:
                held[1] -= min(extra, held[1])
                if held[1] == 0:
                    layout[self.pay_slot - 1] = None
        self.pay_slot = 0
        for i in range(len(layout) - 1, -1, -1):  # too much of something: take from the last stacks
            slot = layout[i]
            if slot:
                extra = sum(s[1] for s in layout if s and s[0] == slot[0]) - inv.get(slot[0], 0)
                if extra > 0:
                    slot[1] -= min(extra, slot[1])
                    if slot[1] == 0:
                        layout[i] = None
        for item, total in inv.items():  # too little: top up stacks, then fill empty slots
            missing = total - sum(s[1] for s in layout if s and s[0] == item)
            for i, slot in enumerate(layout):
                if missing > 0 and slot and slot[0] == item:
                    n = min(missing, stack_size(item) - slot[1])
                    slot[1], missing = slot[1] + n, missing - n
            for i, slot in enumerate(layout):
                if missing > 0 and slot is None:
                    n = min(missing, stack_size(item))
                    layout[i], missing = [item, n], missing - n
        return layout

    def planner_icons(self, slots):
        """The icons of the planners in the main inventory, as the mod's `ic` (inventory.lua)."""
        out = []
        for i, s in enumerate(slots, 1):
            if not s or s[0] not in PLANNER_ITEMS.values():
                continue
            if i in self.planner_data:
                record = bp_decode(self.planner_data[i]) or {}
            elif s[0] == "upgrade-planner":
                record = default_planner(s[0])
            else:
                continue
            body = next(iter(record.values()), {}) if record else {}
            icons = body.get("icons") or (body.get("settings") or {}).get("icons") or []
            icons = sorted((ic for ic in icons if isinstance(ic, dict) and "signal" in ic), key=lambda ic: ic.get("index", 0))
            if icons:
                out.append([i, [[ic["signal"].get("type", "item"), ic["signal"]["name"]] for ic in icons]])
            elif s[0] == "upgrade-planner":
                # Q3x (inventory.lua upgrade_to_icons): no icons of its own: what it upgrades to, marked 1.
                targets = []
                for m in (body.get("settings") or {}).get("mappers") or []:
                    to = m.get("to") if isinstance(m, dict) else None
                    if isinstance(to, dict) and to.get("name") and [to.get("type") == "item" and "item" or "entity", to["name"]] not in targets:
                        targets.append(["item" if to.get("type") == "item" else "entity", to["name"]])
                if targets:
                    out.append([i, targets[:4], 1])
        return out

    def send_slots(self):
        slots = [list(s) if s else 0 for s in self.main_slots()]
        # K13: the first stack of repair packs wears as they're used (the mock keeps one pack's durability).
        left = self.player.get("repair_left", REPAIR_DURABILITY)
        worn = next((s for s in slots if s and s[0] == "repair-pack"), None)
        if worn and left < REPAIR_DURABILITY:
            worn[2:] = ["normal", -1, min(999, int(left * 1000 / REPAIR_DURABILITY))]
        filters = [[i, item] for i, item in sorted(self.filters.items())]
        icons = self.planner_icons(slots)
        sig = json.dumps([slots, filters, icons])
        if sig != self.slots_sig:
            self.slots_sig = sig
            msg = {"t": "slots", "l": {"main": slots, "armor": [[ARMOR, 1] if ARMOR else 0]}}
            if filters:
                msg["fl"] = filters
            if icons:
                msg["ic"] = icons
            self.send_reliable(msg)

    def move(self, msg):
        """Like the mod's move: main to main by slot; to and from the open machine by totals."""
        inv, layout = self.player["inventory"], self.main_slots()
        src_role, dst_role = str(msg.get("from", "")), str(msg.get("to", ""))
        fi, ti, n = int(msg.get("fi", 0)) - 1, int(msg.get("ti", 0)) - 1, int(msg.get("n", 0))
        machine = None
        if "main" not in (src_role, dst_role):
            return
        if src_role != "main" or dst_role != "main":
            machine = self.open_machine(msg)
            if machine is not None and src_role == "main" and self.screen.get("corpse"):
                return self.refuse_any("Can't put that there")
            role = dst_role if src_role == "main" else src_role
            has_role = (
                (role in machine["inv"])
                or (role == "hand" and "ins" in machine)
                or (role in ("belt_1", "belt_2") and "bl" in machine)
            ) if machine is not None else False
            if machine is None or not has_role:
                return
        if src_role == "main":
            if not (0 <= fi < MAIN_SLOTS) or layout[fi] is None:
                return
            item, count = layout[fi]
            n = count if n <= 0 or n > count else n
            if machine is None:
                if not 0 <= ti < MAIN_SLOTS or fi == ti:
                    return
                dst = layout[ti]
                if dst is None or dst[0] == item:
                    moved = min(n, stack_size(item) - (dst[1] if dst else 0))
                    layout[ti] = [item, (dst[1] if dst else 0) + moved]
                    layout[fi][1] -= moved
                    if layout[fi][1] == 0:
                        layout[fi] = None
                elif n == count:
                    layout[fi], layout[ti] = layout[ti], layout[fi]
            elif dst_role == "hand":
                if ti != 0:
                    return
                h = machine["ins"].get("h")
                if h is None:
                    moved = min(n, stack_size(item))
                    if moved > 0:
                        machine["ins"]["h"] = [item, moved]
                elif isinstance(h, list) and len(h) >= 2 and h[0] == item:
                    moved = min(n, stack_size(item) - int(h[1]))
                    if moved > 0:
                        h[1] = int(h[1]) + moved
                else:
                    return
                if moved <= 0:
                    return
                inv[item] -= moved
                layout[fi][1] -= moved
                if layout[fi][1] == 0:
                    layout[fi] = None
                if self.screen:
                    self.screen["due"] = self.tick
            elif dst_role in ("belt_1", "belt_2"):
                return
            else:
                contents = machine["inv"][dst_role]
                contents[item] = contents.get(item, 0) + n
                inv[item] -= n
                layout[fi][1] -= n
                if layout[fi][1] == 0:
                    layout[fi] = None
        elif src_role == "hand":
            h = machine["ins"].get("h")
            if fi != 0 or not (isinstance(h, list) and len(h) >= 2) or not 0 <= ti < MAIN_SLOTS:
                return
            item, count = h[0], int(h[1])
            n = count if n <= 0 or n > count else n
            dst = layout[ti]
            if dst is not None and dst[0] != item:
                return
            moved = min(n, stack_size(item) - (dst[1] if dst else 0))
            if moved <= 0:
                return
            layout[ti] = [item, (dst[1] if dst else 0) + moved]
            inv[item] = inv.get(item, 0) + moved
            rem = count - moved
            if rem > 0:
                h[1] = rem
            else:
                machine["ins"].pop("h", None)
            if self.screen:
                self.screen["due"] = self.tick
        elif src_role in ("belt_1", "belt_2"):
            li = 0 if src_role == "belt_1" else 1
            lane = machine["bl"][li]
            if not (0 <= fi < len(lane)) or not 0 <= ti < MAIN_SLOTS:
                return
            entry = lane[fi]
            item, count = entry.get("name", ""), int(entry.get("count", 0))
            if not item or count <= 0:
                return
            n = count if n <= 0 or n > count else n
            dst = layout[ti]
            if dst is not None and dst[0] != item:
                return
            moved = min(n, stack_size(item) - (dst[1] if dst else 0))
            if moved <= 0:
                return
            layout[ti] = [item, (dst[1] if dst else 0) + moved]
            inv[item] = inv.get(item, 0) + moved
            rem = count - moved
            if rem > 0:
                entry["count"] = rem
            else:
                lane.pop(fi)
            if self.screen:
                self.screen["due"] = self.tick
        else:
            shown = fill_slots(machine["inv"][src_role], SLOT_SIZES.get(src_role, 4))
            if not (0 <= fi < len(shown)) or shown[fi] == 0 or not 0 <= ti < MAIN_SLOTS:
                return
            item, count = shown[fi]
            n = count if n <= 0 or n > count else n
            contents = machine["inv"][src_role]
            contents[item] -= n
            if not contents[item]:
                del contents[item]
            inv[item] = inv.get(item, 0) + n
            if layout[ti] is None:
                layout[ti] = [item, n]
            if self.screen:
                self.screen["due"] = self.tick
        self.send_slots()
        self.send_inventory()

    def xfer(self, msg):
        """Like the mod's xfer (Shift / Ctrl clicks): between the main inventory and the open
        machine, by totals through take and put. Without a machine the mock has no gun or ammo
        slots to send things to."""
        kind, role, fi = str(msg.get("k", "")), str(msg.get("from", "")), int(msg.get("fi", 0)) - 1
        if kind not in ("stack", "half", "all", "allhalf") or not self.screen or "u" not in msg:
            return
        half = kind in ("half", "allhalf")
        if role == "main":
            layout = self.main_slots()
            if not 0 <= fi < MAIN_SLOTS:
                return
            first = layout[fi]
            stacks = [layout[fi]] if kind in ("stack", "half") else [s for s in layout if s and (first is None or s[0] == first[0])]
            for st in [s for s in stacks if s]:
                n = max(1, st[1] // 2) if half else st[1]
                self.screen_command("put", {"u": msg["u"], "item": st[0], "n": n})
        else:
            m = self.open_machine(msg)
            if m is None:
                return
            if role == "hand":
                h = m.get("ins", {}).get("h")
                if fi != 0 or not (isinstance(h, list) and len(h) >= 2):
                    return
                n = max(1, int(h[1]) // 2) if half else int(h[1])
                self.screen_command("take", {"u": msg["u"], "inv": "hand", "item": h[0], "n": n})
            elif role in ("belt_1", "belt_2"):
                if "bl" not in m:
                    return
                li = 0 if role == "belt_1" else 1
                lane = m["bl"][li]
                if not 0 <= fi < len(lane):
                    return
                first_name = lane[fi].get("name", "")
                if not first_name:
                    return
                targets = [lane[fi]] if kind in ("stack", "half") else [e for e in lane if e.get("name") == first_name]
                for st in list(targets):
                    n = max(1, int(st["count"]) // 2) if half else int(st["count"])
                    self.screen_command("take", {"u": msg["u"], "inv": role, "item": first_name, "n": n})
            elif role not in m["inv"]:
                return
            else:
                shown = fill_slots(m["inv"][role], SLOT_SIZES.get(role, 4))
                if not 0 <= fi < len(shown):
                    return
                first = shown[fi] or None
                stacks = [shown[fi]] if kind in ("stack", "half") else [s for s in shown if s and (first is None or s[0] == first[0])]
                for st in [s for s in stacks if s]:
                    n = max(1, st[1] // 2) if half else st[1]
                    self.screen_command("take", {"u": msg["u"], "inv": role, "item": st[0], "n": n})
        self.send_slots()
        self.send_inventory()

    def quickbar_command(self, t, msg):
        qb = self.quickbar
        if t == "qb_set":
            i, item = int(msg.get("i", 0)), str(msg.get("item", ""))
            rec = msg.get("rec")
            if rec is not None:  # I3: a library record (the mod's clean_rec, shortened)
                ok = (isinstance(rec, dict) and rec.get("item") in ("blueprint", "blueprint-book", "deconstruction-planner", "upgrade-planner")
                      and ((rec.get("src") == "mine" and isinstance(rec.get("path"), list) and 1 <= len(rec["path"]) <= 8)
                           or (rec.get("src") in ("game", "player") and isinstance(rec.get("ix"), (int, float)) and rec["ix"] >= 1)))
                if not ok:
                    return
                item = ""
            if not 1 <= i <= QUICKBAR_SIZE or (item and item not in IID):
                return
            qb["items"][i - 1] = item
            recs = qb.setdefault("recs", {})
            recs.pop(i, None)
            quals = qb.setdefault("quals", {})
            quals.pop(i, None)
            if item and isinstance(msg.get("q"), str) and msg["q"]:
                quals[i] = msg["q"]
            if rec is not None:
                keep = {"src": rec["src"], "item": rec["item"], "label": str(rec.get("label", ""))[:200],
                        "ic": [list(map(str, c))[:2] for c in rec.get("ic", []) if isinstance(c, list)][:4]}
                if rec["src"] == "mine":
                    keep["path"] = [int(v) for v in rec["path"]]
                else:
                    keep["ix"] = int(rec["ix"])
                recs[i] = keep
        elif t == "qb_sel" and 0 <= int(msg.get("i", -1)) <= QUICKBAR_SIZE:
            qb["sel"] = int(msg["i"])
        elif t == "qb_page" and 1 <= int(msg.get("p", 0)) <= QUICKBAR_SIZE // 10:
            qb["page"] = int(msg["p"])
        else:
            return
        self.send_quickbar()

    def send_quickbar(self):
        qb = self.quickbar
        held = qb["items"][qb["sel"] - 1] if qb["sel"] else ""
        msg = {"t": "qb", "p": qb["page"], "sel": qb["sel"], "held": held, "l": list(qb["items"])}
        quals = qb.get("quals") or {}
        if quals:
            msg["lq"] = [[i, quals[i]] for i in sorted(quals)]
        recs = qb.get("recs") or {}
        if recs:
            msg["rec"] = [{"i": i, **recs[i]} for i in sorted(recs)]
        self.send_reliable(msg)

    def send_recipe_details(self):
        recs = []
        for name in sorted(RECIPES):
            needs, (product, count) = RECIPES[name]
            group, gorder, sub, sorder = RECIPE_GROUPS.get(name, ("intermediate-products", "d", "intermediate-product", "a"))
            recs.append([name, 0.5, ["crafting"], group, gorder, sub, sorder, "a[%s]" % name,
                         [["item", k, v] for k, v in needs.items()], [["item", product, count]]])
        # One whose results come by chance, by hand too: the eleventh value (products.lua detail).
        ings, prods, detail, seconds = mock_machines.CHANCE_RECIPES["scrap-recycling"]
        recs.append(["scrap-recycling", seconds, ["recycling", "hand-crafting"], "intermediate-products", "d", "fulgora-processes", "z",
                     "a[trash]-a[trash-recycling]", ings, prods, detail])
        maps = {"cm": {"crafting": ["assembling-machine-1", "assembling-machine-2"]},
                "sc": {r: c for r, c in mock_info.RECIPE_CONDITIONS.items() if r in RECIPES}}
        # (crafting.lua) A map too long to ride along follows the list.
        rows = {"cm": [[c, m] for c in sorted(maps["cm"]) for m in maps["cm"][c]], "sc": [[r, maps["sc"][r]] for r in sorted(maps["sc"])]}
        long = [k for k in rows if len(json.dumps(rows[k])) > LIST_PART_BYTES / 2]
        self.send_parts("rdet", recs, {"hc": ["crafting", "hand-crafting"], **{k: v for k, v in maps.items() if k not in long}})
        for k in long:
            self.send_long(self.send_reliable, {"t": "rmap", "lk": k}, rows[k])

    def send_craftable(self):
        inv = self.player["inventory"]
        counts = [[name, min(inv.get(k, 0) // v for k, v in needs.items())] for name, (needs, _) in sorted(RECIPES.items())]
        counts = [c for c in counts if c[1] > 0]
        sig = json.dumps(counts)
        if sig != self.craftable_sig:
            self.craftable_sig = sig
            self.send_reliable({"t": "craftable", "l": counts})

    def craft_queue(self):
        """[[index, recipe, count, 0], ...]: runs of the same recipe in the queue."""
        runs = []
        for recipe in self.player["craft"]:
            if runs and runs[-1][1] == recipe:
                runs[-1][2] += 1
            else:
                runs.append([len(runs) + 1, recipe, 1, 0])
        return runs

    def cancel_craft(self, index, n):
        queue, start = self.player["craft"], 0
        for i, recipe, count, _ in self.craft_queue():
            if i == index:
                del queue[start:start + min(n, count)]
                break
            start += count
        self.send_queue(force=True)

    def send_queue(self, force=False):
        runs = self.craft_queue()
        resend = self.queue_empty_tick is None or self.tick - self.queue_empty_tick >= 300
        if runs or self.queue_sent or force or resend:
            self.queue_sent = bool(runs)
            if not runs:
                self.queue_empty_tick = self.tick
            self.send_now({"t": "cq", "pr": int((self.tick % 30) * 1000 / 30) if runs else 0, "l": runs})

    def send_techs(self):
        recs = []
        for name, (pre, ings, count, seconds) in sorted(TECHS.items()):
            state = 2 if name in self.researched else 1 if all(p in self.researched for p in pre) else 0
            extra = list(TECH_EXTRAS.get(name, [[], 1, 1, [], 0, ""]))
            extra[1] = self.tech_levels.get(name, extra[1])
            if name in self.research_saved:
                extra[4] = int(self.research_saved[name] * 1000 / RESEARCH_TICKS)
            recs.append([name, "a-" + name, pre, ings, count, seconds, state, extra[3][0] if extra[3] else ""] + extra
                        + [1 if name in ESSENTIAL else 0])
        self.send_parts("techs", recs)

    def queue_research(self, name):
        """As research.lua (L12): the prerequisites neither researched nor queued go first, in order, then the
        technology; nothing when one of them is a trigger technology or the queue (7, the current one counted)
        can't hold them all."""
        have = set(self.research_queue) | ({self.research} if self.research else set())
        if name in have:
            return
        missing = []

        def visit(tech):
            for pre in sorted(TECHS[tech][0], key=lambda p: ("a-" + p, p)):
                if pre in TECHS and pre not in self.researched and pre not in have:
                    have.add(pre)
                    visit(pre)
                    missing.append(pre)

        visit(name)
        for pre in missing:
            if TECH_EXTRAS.get(pre, [[], 1, 1, []])[3]:
                self.refuse_any(f"Can't research {name} yet: {pre} is unlocked by doing its task")
                return
        queued = len(self.research_queue) + (1 if self.research else 0)
        if queued + len(missing) + 1 > 7:
            self.refuse_any("Research queue full")
            return
        for tech in missing + [name]:
            if self.research is None:
                self.research, self.research_progress = tech, 0
            else:
                self.research_queue.append(tech)

    def finish_game(self, won=1, level="freeplay"):
        """As ending.lua, once the first rocket has gone without Space Age (--first-rocket-wins)."""
        self.send_reliable({"t": "won", "w": won, "played": self.tick, "sa": 0, "lv": level})

    def move_research(self, name, to):
        """As research.lua's research_move; the current research is the first of the queue there."""
        order = ([self.research] if self.research else []) + self.research_queue
        if name not in order or type(to) is not int or not 1 <= to <= len(order):
            return
        order.remove(name)
        order.insert(to - 1, name)
        for i, tech in enumerate(order):
            for pre in sorted(TECHS[tech][0]):
                if pre in TECHS and pre not in self.researched and pre not in order[:i]:
                    self.refuse_any(f"Can't move {name} there: {tech} needs {pre} first")
                    return
        if self.research and order[0] != self.research:
            self.research_saved[self.research] = self.research_progress
            self.research, self.research_progress = order[0], self.research_saved.pop(order[0], 0)
            self.send_techs()
        self.research_queue = [tech for tech in order if tech != self.research]

    def send_research_status(self):
        msg = {"t": "rs", "cur": self.research or "", "pr": int(self.research_progress * 1000 / RESEARCH_TICKS),
               "q": list(self.research_queue)}
        if self.disco_science:  # the mod Disco Science: {"c": [r, g, b, ...], "q": 0|1, "l": [[lab, scale]]}
            msg["ds"] = self.disco_science
        self.send_now(msg)

    def speaking(self):
        """The mock's programmable speakers that sound: those whose "Show alert" is ticked (nothing is wired here)."""
        for e in self.entities.values():
            if e.type == "programmable-speaker":
                spk = self.machines.get(e.unit, {}).get("spk")
                if spk and spk["al"]["show"]:
                    yield e, spk

    def tick_speakers(self):
        """`spks`: what speakers play, as speakers.lua sends it: a row as one begins, changes or ends."""
        if not self.client.get("spks") or self.surface != "nauvis":
            return
        now = {}
        for e, spk in self.speaking():
            inst, note = spk["inst"], spk["note"]
            file = SPEAKER_FILES[inst] % (note + 1 if "%02d" in SPEAKER_FILES[inst] else SPEAKER_INSTRUMENTS[inst][1][note])
            now[e.unit] = [e.unit, 1, int(e.x * 256), int(e.y * 256), 1, ("local", "surface", "global").index(spk["mode"]),
                           10 if spk["poly"] else 1, 200, round(spk["vol"] * 100), file]
        rows = []
        for unit, row in now.items():
            was = self.speakers_sent.get(unit)
            if was is None or was[:8] != row[:8]:
                rows.append(row)
            elif was != row:  # only its volume or note
                rows.append([unit, 1, row[8]] + ([row[9]] if was[9] != row[9] else []))
        rows += [[unit, 0] for unit in self.speakers_sent if unit not in now]
        tell = self.tick % 300 == 0 and bool(self.speakers_sent or now)
        self.speakers_sent = now
        if rows or tell:
            self.send_reliable({"t": "spks", "l": rows, **({"on": list(now)} if tell else {})})

    def tick_ui(self):
        self.tick_speakers()
        if self.research:
            self.research_progress += 1
            if self.research_progress >= RESEARCH_TICKS:
                # As research.lua's `rdone`: an infinite technology goes on to its next level and names
                # the one done; a technology of one level is researched (level 0).
                name, extra = self.research, TECH_EXTRAS.get(self.research, [[], 1, 1])
                level = 0
                if extra[2] == -1:
                    level = self.tech_levels.get(name, extra[1])
                    self.tech_levels[name] = level + 1
                else:
                    self.researched.add(name)
                self.send_reliable({"t": "rdone", "l": [[name, level]], "tick": self.tick})
                self.research = self.research_queue.pop(0) if self.research_queue else None
                self.research_progress = self.research_saved.pop(self.research, 0)
                self.send_techs()
                self.send_research_status()
        if self.tick % UI_INTERVAL == 0:
            self.send_slots()
            self.send_craftable()
        if self.tick % 10 == 0:
            self.send_queue()
        if self.tick % 60 == 0:
            self.send_research_status()

    def send_inventory(self):
        items = [[k, v] for k, v in self.player["inventory"].items() if v > 0]
        sig = json.dumps(items)
        if sig != self.inv_sig:
            self.inv_sig = sig
            self.send_reliable({"t": "inv", "l": items})

    def start_ride(self, msg):
        """`ride` {u, to}: into the rocket of the silo the client has open (the mock has none, so the
        silo stands where the character is), up to the platform's hub."""
        pf, p = self.platform, self.player
        if msg.get("to") != pf["i"]:
            self.refuse_any("No such platform")
        elif self.surface not in PLANETS or pf["loc"] != self.surface:
            self.refuse_any("That platform isn't in orbit here")
        else:
            ground = (p["x"] + 6.0, p["y"])
            p.update(x=ground[0], y=ground[1] - 4.8, walk=None, mining=None, mine_at=None)
            self.trip = {"legs": RIDE_UP, "leg": 0, "t": 0, "up": True, "ground": ground, "unit": self._unit(),
                         "to": PLATFORM_SURFACE, "land": HUB_HATCH, "start": (p["x"], p["y"])}
            self.send_now({"t": "rk", "u": 0, "x": fixed(ground[0]), "y": fixed(ground[1]), "s": self.surface})

    def step_trip(self):
        """Moves the riding character along its pod's track; changes surface halfway."""
        tr, p = self.trip, self.player
        state, ticks = tr["legs"][tr["leg"]]
        tr["t"] += 1
        f = min(1.0, tr["t"] / ticks)
        gx, gy = tr["ground"]
        if state == "ascending":
            climb = RIDE_CLIMB * f ** 2.42 if tr["legs"] is RIDE_UP else POD_CLIMB * f * f
            p["x"], p["y"] = tr["start"][0] - (0.0 if tr["legs"] is RIDE_UP else 60.0 * f * f), tr["start"][1] - climb
        elif state == "descending":
            drop = (HUB_DROP if tr["legs"] is RIDE_UP else POD_DROP) * (1 - f) ** 2
            lx, ly = tr["land"]
            p["x"], p["y"] = lx - 40.0 * (1 - f) ** 2, ly - drop
        if tr["t"] < ticks:
            return
        tr["leg"] += 1
        tr["t"] = 0
        if tr["leg"] >= len(tr["legs"]):
            self.trip = None
            if tr["legs"] is RIDE_UP:
                self.in_hub = True
                p.update(x=0.0, y=0.0)
            else:
                p.update(x=tr["land"][0], y=tr["land"][1])
            return
        if tr["legs"][tr["leg"]][0] == "descending":
            # Through the surface: the world changes, the pod comes down onto its ground point.
            tr["up"] = False
            tr["ground"] = (0.0, 0.0) if tr["legs"] is RIDE_UP else tr["land"]
            lx, ly = tr["land"]
            drop = HUB_DROP if tr["legs"] is RIDE_UP else POD_DROP
            self.switch_surface(tr["to"], lx - 40.0, ly - drop)

    def ride_fields(self, msg):
        if self.trip:
            tr = self.trip
            gx, gy = tr["ground"]
            msg.update(pod=tr["unit"], ps=tr["legs"][tr["leg"]][0], up=1 if tr["up"] else 0, gx=fixed(gx), gy=fixed(gy))
        elif self.in_hub:
            msg["hub"] = self.platform["hub"] or 1

    def flight_height(self):
        """--fly: how high the mech-armoured character flies now (tiles; 0 on the ground). "loop" takes off
        and lands on a timer; "walk" flies while walking, as Factorio's mech does over water. Factorio 2.1's
        own rates (measured): up 1/32 tile a tick to about 1, down 3/64 a tick, `fl` 1 until it touches down."""
        if FLY == "loop":
            want = self.tick % FLY_CYCLE >= FLY_GROUND
        else:
            p = self.player
            want = bool(p["walk"] and self.tick <= p["walk"][1])
        rate = FLY_UP if want else -FLY_DOWN
        self.fly_ramp = min(FLY_HEIGHT, max(0.0, self.fly_ramp + rate))
        return self.fly_ramp

    def tick_player(self):
        p, inv = self.player, self.player["inventory"]
        if FLY:
            self.flight_height()
        if self.trip:
            self.step_trip()
        self.sweep()
        mining_now = p["mining"] is not None and p["mining"]["entity"].key() in self.entities and not p["mining"].get("paused")
        if p["walk"] and self.tick <= p["walk"][1] and mining_now:
            pass  # J10: the character stands while it mines, as the mod's does; the walk goes on after
        elif p["walk"] and self.tick <= p["walk"][1]:
            if len(p["walk"]) > 2:
                p["walk"][0] = angle_step(p["walk"])
            d = p["walk"][0]
            angle = d / 16 * 2 * math.pi
            p["x"] += math.sin(angle) * WALK_SPEED
            p["y"] -= math.cos(angle) * WALK_SPEED
            p["dir"] = d
        else:
            p["walk"] = None
        m = p["mining"]
        if m:
            if self.tick > m["until"] or m["entity"].key() not in self.entities:
                p["mining"] = None
            elif m.get("paused"):
                pass
            else:
                m["progress"] += 1
                if m["progress"] >= m["time"]:
                    keep = self.finish_mining(m["entity"])
                    m["progress"] = 0
                    if not keep:
                        p["mining"] = None
        if p["pickup"] is not None:
            if self.tick > p["pickup"]:
                p["pickup"] = None
            else:
                self.pick_items(p, inv)
        self.tick_repair(p, inv)
        if p["craft"] and self.tick % 30 == 0:
            recipe = p["craft"][0]
            needs, (product, count) = RECIPES[recipe]
            if all(inv.get(k, 0) >= v for k, v in needs.items()):
                for k, v in needs.items():
                    inv[k] -= v
                inv[product] = inv.get(product, 0) + count
            else:
                self.refuse_any(f"Missing ingredients for {recipe}")
            p["craft"].pop(0)
        if self.tick % 2 == 0:
            msg = {"t": "me", "u": p["unit"], "x": fixed(p["x"]), "y": fixed(p["y"]), "d": p["dir"],
                   "w": 1 if p["walk"] and not mining_now else 0, "hp": int(p["hp"]), "mhp": CHARACTER_HEALTH, "q": len(p["craft"]),
                   "sh": 1 if self.tick - p["fired"] <= FIRING_TICKS else 0}
            if p["walk"] and len(p["walk"]) > 2:
                msg["a"] = p["walk"][2]
            if FLY and p["vehicle"] is None:
                height = self.fly_ramp
                if height > 0.0:
                    msg.update(fl=1, fh=int(round(height * 1000)))
            sd, msd = self.shields()
            if msd:
                msg.update(sd=sd, msd=msd)
            if p["mining"]:
                e = p["mining"]["entity"]
                msg.update(m=int(p["mining"]["progress"] * 100 / p["mining"]["time"]), mx=fixed(e.x), my=fixed(e.y))
            r = p.get("repair")
            if r and r.get("at", -9) >= self.tick - 2 and r["unit"] in self.entities:
                e = self.entities[r["unit"]]
                msg.update(rp=1, rx=fixed(e.x), ry=fixed(e.y))
            if p["vehicle"] is not None:
                vo = int(round((p["vehicle"].get("o", 0.0) % 1.0) * 1000)) % 1000
                msg.update(v=p["vehicle"]["unit"], vs=int(round(p["vehicle"]["speed"] * 1000)), vo=vo)
            self.ride_fields(msg)
            self.send_now(msg)
        if self.tick % 30 == 0:
            self.send_inventory()

    # --- gear: equipment grids, character info, players, death -------------------------------

    def grid_owner(self, kind, unit=0):
        """The grid key a command or message names: "char", or a vehicle unit the client has open."""
        if kind == "veh":
            sc = self.screen
            v = self.player["vehicle"]
            open_unit = sc["unit"] if sc else (v["unit"] if v else 0)
            return open_unit if open_unit in self.grids and (not unit or unit == open_unit) else None
        return "char"

    def grid_message(self, kind):
        key = self.grid_owner(kind)
        msg = {"t": "eq", "kind": kind, "u": (self.player["unit"] if key == "char" else key) if key else 0, "w": 0, "h": 0, "l": []}
        g = self.grids.get(key) if key else None
        if g is None:
            return msg
        recs, sh, msh, bat, mbat, mv, nv = [], 0, 0, 0, 0, 0.0, 0
        for name, x, y, energy, shield in g["eq"]:
            w, h, emax, smax, move = EQUIPMENT[name]
            recs.append([name, x, y, w, h, "normal", int(energy), emax, int(shield), smax, 0])
            sh, msh = sh + int(shield), msh + smax
            if name.startswith("battery"):
                bat, mbat = bat + int(energy), mbat + emax
            if g["mvon"]:
                mv += move
            if name == "night-vision-equipment" and energy > 0:
                nv = 1
        gen = sum(750000 if n == "fission-reactor-equipment" else 30000 if n == "solar-panel-equipment" else 0 for n, *_ in g["eq"])
        msg.update(w=g["w"], h=g["h"], l=recs, sh=sh, msh=msh, bat=bat, mbat=mbat, gen=gen, mv=int(round(mv * 1000)), inv=0,
                   mvon=1 if g["mvon"] else 0, nv=nv, rb=1 if g["rb"] else 0)
        ports = sum(n == "personal-roboport-mk2-equipment" for n, *_ in g["eq"])
        if ports:
            msg["rp"] = [25 * ports, 4 * ports, 20]
        return msg

    def send_gear(self, force=False):
        for kind in ("char", "veh"):
            msg = self.grid_message(kind)
            sig = json.dumps([msg["u"], msg["l"] and [[r[0], r[1], r[2], r[6] * 100 // max(1, r[7]), r[8]] for r in msg["l"]],
                              msg.get("rb"), msg.get("mvon")])
            last = self.gear_sent.get(kind)
            if force or not last or last[0] != sig or self.tick - last[1] >= 300:
                self.gear_sent[kind] = (sig, self.tick)
                self.send_now(msg)

    def shields(self):
        g = self.grids["char"]
        return sum(int(e[4]) for e in g["eq"]), sum(EQUIPMENT[e[0]][3] for e in g["eq"])

    def hurt(self, amount):
        """Damage: the armour's shields take it first, as in Factorio."""
        for e in self.grids["char"]["eq"]:
            if amount > 0 and e[4] > 0:
                taken = min(e[4], amount)
                e[4], amount = e[4] - taken, amount - taken
        self.player["hp"] -= amount

    def character_info(self):
        g = self.grids["char"]
        mv = sum(EQUIPMENT[e[0]][4] for e in g["eq"]) if g["mvon"] else 0.0
        return {"t": "cinfo", "craft": 1000, "mine": 1500, "run": 1000, "speed": int(round(WALK_SPEED * (1 + mv) * 1000)),
                "eqmv": int(round(mv * 1000)), "reach": int(REACH * 10), "build": 100, "rreach": 27, "pick": 11, "loot": 20, "drop": 100,
                "invb": 10, "eqinv": 0, "trash": 10, "hp": CHARACTER_HEALTH, "hpb": 0, "robots": 0, "slots": MAIN_SLOTS, "mwf": 1, "cde": 1}

    def gear_command(self, t, msg):
        kind = str(msg.get("kind", "char"))
        key = self.grid_owner(kind, int(msg.get("u", 0) or 0))
        g = self.grids.get(key) if key else None
        if t == "respawn":
            return
        if g is None:
            return self.refuse_any("No equipment grid")

        def at(x, y):
            for e in g["eq"]:
                w, h = EQUIPMENT[e[0]][:2]
                if e[1] <= x < e[1] + w and e[2] <= y < e[2] + h:
                    return e
            return None

        def fits(name, x, y, skip=None):
            w, h = EQUIPMENT[name][:2]
            if x < 0 or y < 0 or x + w > g["w"] or y + h > g["h"]:
                return False
            return all(at(x + dx, y + dy) in (None, skip) for dx in range(w) for dy in range(h))

        if t == "eq_put":
            layout, fi = self.main_slots(), int(msg.get("fi", 0)) - 1
            item = layout[fi][0] if 0 <= fi < len(layout) and layout[fi] else None
            if item not in EQUIPMENT:
                return self.refuse_any("That isn't equipment")
            if "x" in msg and "y" in msg:
                spot = (int(msg["x"]), int(msg["y"])) if fits(item, int(msg["x"]), int(msg["y"])) else None
            else:
                spot = next(((x, y) for y in range(g["h"]) for x in range(g["w"]) if fits(item, x, y)), None)
            if spot is None:
                return self.refuse_any("No room for that in the grid")
            g["eq"].append([item, spot[0], spot[1], 0, 0])
            self.player["inventory"][item] -= 1
            layout[fi][1] -= 1
            if layout[fi][1] == 0:
                layout[fi] = None
        elif t == "eq_take":
            e = at(int(msg.get("x", -1)), int(msg.get("y", -1)))
            if e is None:
                return
            g["eq"].remove(e)
            inv = self.player["inventory"]
            inv[e[0]] = inv.get(e[0], 0) + 1
            ti = int(msg.get("ti", 0)) - 1
            if 0 <= ti < MAIN_SLOTS and self.layout[ti] is None:
                self.layout[ti] = [e[0], 1]
        elif t == "eq_move":
            e = at(int(msg.get("x", -1)), int(msg.get("y", -1)))
            tx, ty = int(msg.get("tx", -1)), int(msg.get("ty", -1))
            if e is None:
                return
            if not fits(e[0], tx, ty, e):
                return self.refuse_any("Can't put that there")
            e[1], e[2] = tx, ty
        elif t == "eq_toggle":
            on = msg.get("on") in (1, True)
            if msg.get("what") == "roboport":
                g["rb"] = on
            elif msg.get("what") == "movement":
                g["mvon"] = on
        self.send_gear(force=True)
        self.send_slots()
        self.send_inventory()

    def die(self):
        p = self.player
        self.dead = {"until": self.tick + CHARACTER_RESPAWN_TICKS, "x": p["x"], "y": p["y"]}
        p.update(walk=None, mining=None, mine_at=None, shoot=None, drive=None, remote_drive=0)
        self.screen = None
        print("the character died")

    def respawn(self):
        """A new character at the spawn: a new unit, so the client starts over (as the mod does)."""
        p = self.player
        self.dead = None
        p.update(x=0.5, y=0.5, hp=float(CHARACTER_HEALTH), unit=self._unit(), vehicle=None)
        for e in self.grids["char"]["eq"]:
            e[4] = 0
        self.handshake()

    def tick_gear(self):
        """Returns False while the character is dead (nothing else of it is sent)."""
        if self.dead is not None:
            if self.tick >= self.dead["until"]:
                self.respawn()
            elif self.tick % 30 == 0:
                self.send_now({"t": "dead", "left": self.dead["until"] - self.tick, "x": fixed(self.dead["x"]), "y": fixed(self.dead["y"])})
            return False
        if self.die_at is not None and self.tick >= self.die_at:
            self.die_at = None
            self.player["hp"] = 0
        if self.player["hp"] <= 0:
            self.die()
            return False
        # Shields recharge from the reactor (slowly: they start empty), batteries fill.
        for e in self.grids["char"]["eq"]:
            w, h, emax, smax, _ = EQUIPMENT[e[0]]
            if smax:
                e[4] = min(smax, e[4] + 0.02)
            if emax:
                e[3] = min(emax, e[3] + emax / 1800)
        if self.tick % 30 == 0:
            self.send_gear()
        if MOD_WINDOW and self.tick % 600 == 39:
            self.send_now({"t": "mshst", "l": [["mock-overlay", 1, 1]]})
        if self.tick % 60 == 33 and self.goal is not None and (self.goal != self.goal_sent or self.tick % 600 == 33):
            self.goal_sent = self.goal
            self.send_now({"t": "goal", "text": self.goal, "lv": "freeplay"})  # goal.lua (--goal)
        if self.tick % 60 == 0:
            self.send_now(self.character_info())
            self.send_now({"t": "pl", "me": 0, "u": self.player["unit"], "l": MOCK_PLAYERS})
            self.send_now(self.player_positions())
            if MOD_WINDOW and self.client.get("mg"):
                # mod_gui.lua's `mgui`: a mod's window on the player's screen and its top button, one
                # message per window, each with Factorio's window size and UI scale (ds). The window
                # changes every time (its tick); the button is sent first and then every 5 s, as all are.
                # Every element has its index (ix); "Next page" is one the bridge can press itself (ck,
                # as Informatron's menu: `mpress` turns the page), and the page's text is a label
                # Factorio wraps (ml, at mw pixels).
                page = getattr(self, "mgui_page", 1)
                values = getattr(self, "mgui_values", {919: False, 920: ""})
                windows = [{"i": 901, "r": "screen", "at": [240, 160], "e": {"t": "frame", "ix": 901, "d": "vertical", "a": [
                    {"t": "flow", "ix": 910, "dr": True, "a": [{"t": "label", "ix": 911, "c": "Mock mod", "st": "frame_title"},
                                                               {"t": "empty-widget", "ix": 912, "st": "draggable_space_header"}]},
                    {"t": "label", "ix": 913, "c": ["", "Tick ", self.tick]},
                    {"t": "label", "ix": 914, "ml": True, "mw": 400, "c": "Page %d. " % page + "A long paragraph that Factorio wraps at the label's width, as Informatron's pages do. " * 3},
                    {"t": "table", "ix": 915, "cc": 3, "a": [{"t": "sprite-button", "ix": 916, "sp": "item/iron-plate", "nu": 50},
                                                             {"t": "button", "ix": 917, "c": "Do the thing"},
                                                             {"t": "button", "ix": 918, "c": "Next page", "ck": True}]},
                    {"t": "flow", "ix": 921, "a": [{"t": "checkbox", "ix": 919, "c": "Mock option", "s": values[919]},
                                                   {"t": "textfield", "ix": 920, "tx": values[920]}]},
                    {"t": "flow", "ix": 922, "a": [
                        {"t": "minimap", "ix": 923, "sz": [128, 128, 128, 128], "po": [128, 128], "sf": self.surface_index(), "zm": 1},
                        {"t": "camera", "ix": 924, "sz": [128, 128, 128, 128], "po": [1280, 0], "sf": self.surface_index(), "zm": 0.25},
                        {"t": "entity-preview", "ix": 925, "sz": [128, 128, 128, 128], "ent": "assembling-machine-1"}]}]}}]
                if self.tick % 300 == 0 or not getattr(self, "mgui_button_sent", False):
                    self.mgui_button_sent = True
                    windows.append({"i": 902, "r": "top", "e": {"t": "sprite-button", "ix": 902, "sp": "item/iron-gear-wheel"}})
                for w in windows:
                    self.send_now({"t": "mgui", "ids": [901, 902], "l": [w], "ds": [1920, 1080, 1]})
        return True

    # --- combat ----------------------------------------------------------------------------

    def alive_enemies(self):
        for m in self.movers:
            if m["name"] in BITER_HEALTH and m["dead_until"] <= self.tick:
                x, y, _ = self.mover_state(m)
                yield m, x, y

    def tick_combat(self):
        p = self.player
        # Dead biters come back at their nest as new units.
        for m in self.movers:
            if m["name"] in BITER_HEALTH and m["dead_until"] and m["dead_until"] <= self.tick:
                m.update(dead_until=0, hp=BITER_HEALTH[m["name"]], unit=self._unit())
        near = [(m, x, y) for m, x, y in self.alive_enemies() if math.hypot(x - p["x"], y - p["y"]) <= BITE_RANGE]
        if near and self.tick % 10 == 0:
            # The biters biting are attacking the character (the mod's `en`).
            self.send_now({"t": "en", "l": [v for m, _, _ in near for v in (m["unit"], fixed(p["x"]), fixed(p["y"]))]})
        if near and self.tick % 20 == 0:
            # combat.lua's attack_cue: each biter's bite landing, for its attack roar.
            for m, x, y in near:
                self.send_now({"t": "atk", "u": m["unit"], "p": EID[m["name"]], "x": fixed(x), "y": fixed(y)})
        if near:
            self.hurt(BITE_DAMAGE * len(near))
            if not self.mortal:
                p["hp"] = max(1.0, p["hp"])  # the mock character dies only with --mortal
        else:
            p["hp"] = min(float(CHARACTER_HEALTH), p["hp"] + 0.05)
        sh = p["shoot"]
        if sh and self.tick > sh["until"]:
            p["shoot"] = sh = None
        gun = p["guns"][p["sel"]]
        if sh and self.tick >= sh["next"]:
            if not gun[1] or gun[2] <= 0:
                if not sh["warned"]:
                    sh["warned"] = True
                    self.refuse_any("Out of ammo")
            else:
                self.fire(sh, gun)
        if self.tick % GUNS_INTERVAL == 0:
            car = p.get("vehicle")
            if car is not None:
                # N3: in the car the tool bar shows its machine gun and ammo (a full magazine stock).
                rec = ["vehicle-machine-gun", "firearm-magazine", car.setdefault("ammo", 20), ROUNDS_PER_MAGAZINE, ROUNDS_PER_MAGAZINE]
                sig = json.dumps(["v", car["unit"], rec])
                if sig != self.guns_sig:
                    self.guns_sig = sig
                    self.send_reliable({"t": "guns", "sel": 1, "l": [rec], "v": car["unit"]})
            else:
                sig = json.dumps([p["sel"], p["guns"], p["rounds"]])
                if sig != self.guns_sig:
                    self.guns_sig = sig
                    self.send_reliable({"t": "guns", "sel": p["sel"] + 1, "l": [self.gun_record(i, g) for i, g in enumerate(p["guns"])]})
        if self.tick % HEALTH_INTERVAL == 0:
            fx, fy, fr = self.focus
            flat = []
            for m, x, y in self.alive_enemies():
                if m["hp"] < BITER_HEALTH[m["name"]] and abs(x - fx) <= fr and abs(y - fy) <= fr:
                    flat += [m["unit"], int(m["hp"] * 1000 / BITER_HEALTH[m["name"]])]
            if p["hp"] < CHARACTER_HEALTH:
                flat += [p["unit"], int(p["hp"] * 1000 / CHARACTER_HEALTH)]
            for unit, hp in self.building_hp.items():
                e = self.entities.get(unit)
                if e and abs(e.x - fx) <= fr and abs(e.y - fy) <= fr:
                    flat += [unit, int(hp * 1000 / BUILDING_HEALTH[e.name])]
            self.send_now({"t": "hp", "part": 1, "parts": 1, "l": flat, "s": [600, 400]})  # the driving car's shield
        if self.tick % 300 == 10:
            # The parked car painted red, the other the orange of a new spidertron (half laid on).
            self.send_now({"t": "vc", "l": [601, 0xFF331A, 255, 600, 0xFF8000, 128]})
        if self.client.get("sk") and self.tick % 15 == 0:
            # Every third biter burns, the next is slowed.
            stuck = [(m["unit"], ("fire-sticker", "slowdown-sticker")[m["unit"] % 3]) for m, _, _ in self.alive_enemies() if m["unit"] % 3 < 2]
            if self.client.get("skn"):
                names = sorted({name for _, name in stuck})
                self.send_now({"t": "sk", "l": [v for unit, name in stuck for v in (unit, names.index(name) + 1, 600)], "n": names})
            else:
                self.send_now({"t": "sk", "l": [v for unit, name in stuck for v in (unit, name, 600)]})

    def gun_record(self, i, g):
        """[gun, ammo, magazines, rounds left in the magazine in use, magazine size]: the mock tracks
        rounds for the selected gun only; the others' magazines are full."""
        p = self.player
        if not g[1] or g[2] <= 0:
            return [g[0], g[1], g[2], 0, 0]
        return [g[0], g[1], g[2], p["rounds"] if i == p["sel"] else ROUNDS_PER_MAGAZINE, ROUNDS_PER_MAGAZINE]

    def fire(self, sh, gun):
        """One shot: at the nearest biter in range (Space), or at the aim point and whatever is
        on it (C). Like the game, Space doesn't fire without a target."""
        p = self.player
        in_range = [(math.hypot(x - p["x"], y - p["y"]), m, x, y) for m, x, y in self.alive_enemies()]
        reach = mock_shots.gun_range(gun[0])
        in_range = [t for t in in_range if t[0] <= reach]
        if sh["selected"]:
            if math.hypot(sh["x"] - p["x"], sh["y"] - p["y"]) > reach:
                return
            hits = sorted((math.hypot(x - sh["x"], y - sh["y"]), m, x, y) for _, m, x, y in in_range)
            target = hits[0][1:] if hits and hits[0][0] <= 1.0 else None
        else:
            if not in_range:
                return
            target = min(in_range, key=lambda t: t[0])[1:]
        sh["next"] = self.tick + mock_shots.cooldown(gun[0])
        p["fired"] = self.tick
        mock_shots.fired(self, gun[0], gun[1], target[1:] if target else None, (sh["x"], sh["y"]))
        p["rounds"] -= 1
        if p["rounds"] <= 0:
            gun[2] -= 1
            p["rounds"] = ROUNDS_PER_MAGAZINE
            if gun[2] <= 0:
                gun[1], gun[2] = "", 0
        if target is None:
            return
        m, x, y = target
        m["hp"] -= SHOT_DAMAGE
        fx, fy, fr = self.focus
        cx, cy = fixed(p["x"]), fixed(p["y"])
        dt = "fire" if "flame" in gun[0] else ("explosion" if "rocket" in gun[0] else "physical")
        max_hp = BITER_HEALTH.get(m["name"], 15)
        dmg = int(round(SHOT_DAMAGE / max_hp * 1000))
        hp = max(0, min(1000, int(round(m["hp"] / max_hp * 1000))))
        src = gun[1] or gun[0]
        if abs(x - fx) <= fr and abs(y - fy) <= fr:
            # combat.lua's hit effect: blood, or burning from a flamethrower.
            self.send_now({
                "t": "afx",
                "fx": "burn" if "flame" in gun[0] else "blood",
                "u": m["unit"],
                "x": fixed(x),
                "y": fixed(y),
                "cx": cx,
                "cy": cy,
                "dt": dt,
                "dmg": dmg,
                "hp": hp,
                "src": src,
            })
        if m["hp"] <= 0:
            m["dead_until"] = self.tick + RESPAWN_TICKS
            if abs(x - fx) <= fr and abs(y - fy) <= fr:
                self.send_now({
                    "t": "died",
                    "u": m["unit"],
                    "p": EID[m["name"]],
                    "x": fixed(x),
                    "y": fixed(y),
                    "cx": cx,
                    "cy": cy,
                    "dt": dt,
                    "dmg": dmg,
                    "src": src,
                })

    # --- main loop ------------------------------------------------------------------------

    def step(self):
        self.tick += 1
        self.receive()
        self.update()
        for addr, state in list(self.extras.items()):
            with self.serving(state):
                self.update()
                gone = self.client is None
            if gone:
                print(f"client {addr[0]}:{addr[1]} dropped")
                del self.extras[addr]
                self.characters.pop(state["player"]["unit"], None)
        if getattr(self, "mod_gfx", None) and self.client:
            self.mod_gfx.tick(self.send_now)
        for addr in list(self.batches):
            self.send_batch(addr)
        self.flush_mux()

    @contextlib.contextmanager
    def serving(self, state):
        """Swaps an extra client's state in for the duration (like session.serve in the mod)."""
        saved = {a: getattr(self, a) for a in PER_CLIENT}
        for a in PER_CLIENT:
            setattr(self, a, state[a])
        try:
            yield
        finally:
            for a in PER_CLIENT:
                state[a] = getattr(self, a)
                setattr(self, a, saved[a])

    def add_client(self, msg, addr):
        """A second (third...) client: fresh state, its own character a little east of the first."""
        if len(self.extras) >= MAX_EXTRA_CLIENTS:
            return
        state = copy.deepcopy(self.fresh)
        state["player"]["unit"] = self._unit()
        state["player"]["x"] = self.player["x"] + 2.0 + len(self.extras)
        state["player"]["y"] = self.player["y"]
        self.extras[addr] = state
        self.characters[state["player"]["unit"]] = state["player"]
        with self.serving(state):
            self.handle_message(msg, addr)

    def update(self):
        """One tick of the world and everything sent (step() without the socket)."""
        if self.client is None:
            return
        if self.tick - self.client["last_seen"] > TIMEOUT_TICKS:
            print("client timed out")
            self.client = None
            return
        self.flush()
        self.tick_cars()
        mock_vehicles.tick(self)
        mock_turrets.tick(self)
        mock_vehicle_showcase.tick(self)
        mock_creature_showcase.tick(self, Entity)
        mock_enemy_showcase.tick(self)
        mock_logistics.tick(self)
        self.settle_history()
        if self.tick_gear():
            self.tick_player()
            self.tick_combat()
        mock_shots.tick(self)
        self.tick_ui()
        if self.tick % 60 == 0:
            self.send_now(self.alert_message())
            # What the bridge did each tick (budget.lua): the mock does its work in one go, so none.
            wb = {"t": "wb", "b": self.work_budget, "avg": 0, "max": 0, "over": 0, "n": 60,
                  "q": {"chunks": len(self.queue), "map": len(self.map_queue), "lod": len(self.lod_queue),
                        "reqs": 0, "radars": 0, "techs": 0}}
            if self.photo_on():
                wb["ph"] = 1
            # --gov-pressure N: the governor's `gv` for a client that reported h 1 in the last 5 s (300 ticks).
            rep = (self.client or {}).get("ups")
            if self.gov_pressure is not None and rep and rep["h"] == 1 and self.tick - rep["tick"] <= 300:
                n = self.gov_pressure
                wb["gv"] = [n, 9, min(n, 3), 0, 0, 0]
            if (self.client or {}).get("cr"):
                wb["cr"] = [0, 0, 0, 0, 0, 0, 0, 1000]
            self.send_now(wb)
            if self.remote_view:
                self.send_view_coverage()
        if self.tick == self.client.get("chat_at", -1):
            # A player's line with rich text, as Factorio's chat carries it.
            self.send_now({"t": "chat", "from": "Alice", "c": [1, 0.5, 0], "text":
                           "Iron ore at [gps=30,-25,nauvis] [item=iron-ore], [color=red]bring[/color] [font=default-bold]coal[/font]"})
        if self.tick == self.client.get("chat_at", -1) + 60:
            self.send_now({"t": "chat", "from": "", "ev": "join", "pi": 2, "ls": ["multiplayer.player-joined-game", "Bob"],
                           "text": "Bob has joined the game"})
        self.tick_screen()
        self.tick_mines()
        self.tick_alt()
        self.tick_map()
        self.tick_lod()
        self.tick_platform()
        self.tick_planet()
        self.space.tick()
        if self.surface == "nauvis":
            self.tick_trains()
            self.tick_logistics()
        self.tick_kept()
        photo = self.photo_on()
        budget = CHUNKS_PER_TICK * (PHOTO_FACTOR if photo else 1)
        backlog = PHOTO_BACKLOG if photo else MAX_BACKLOG
        while budget and self.queue and len(self.outbox) < backlog:
            c = self.queue.pop(0)
            if c in self.subs:
                self.snapshot(*c)
                budget -= 1
        if self.rate_due("mv", 2):
            fx, fy, fr = self.focus
            recs = []
            for m in self.movers:
                if m.get("dead_until", 0) > self.tick:
                    continue
                if self.client.get("rb") and m["name"] in ("logistic-robot", "construction-robot"):
                    continue
                x, y, o = self.mover_state(m)
                pip = self.pip
                in_pip = pip is not None and abs(x - pip[0]) <= pip[2] and abs(y - pip[1]) <= pip[2]
                if ((abs(x - fx) <= fr and abs(y - fy) <= fr) or in_pip) and self.view_seen(x, y):
                    rec = [m["unit"], EID[m["name"]], fixed(x), fixed(y)]
                    if m.get("oriented"):
                        rec.append(int(o * 1000 + 0.5))
                    recs.append(rec)
            for unit, other in self.characters.items():  # the other clients' characters
                if other is not self.player and abs(other["x"] - fx) <= fr and abs(other["y"] - fy) <= fr:
                    recs.append([unit, EID["character"], fixed(other["x"]), fixed(other["y"])])
            parts = max(1, math.ceil(len(recs) / MOVERS_PER_MESSAGE))
            for i in range(parts):
                self.send_list("mv", i + 1, parts, recs[i * MOVERS_PER_MESSAGE:(i + 1) * MOVERS_PER_MESSAGE], None,
                               {"p": self.rate_period("mv", 2)})
        if self.client.get("rb") and (self.client.get("rb_snap") or self.rate_due("rb", 20)):
            self.tick_robots()
        if self.tick % 60 == 30 and getattr(self, "far_r", 0) > 0:
            self.send_far_belts()
        if self.client.get("pb") and self.client.get("bs"):
            self.send_playback()
        near = getattr(self, "near_r", None)
        if self.rate_due("bi", BELT_ITEM_INTERVAL):
            fx, fy, fr = self.focus
            # belt_items.lua's near_radius: the client's distance as asked, else the map setting within the focus.
            # belt_sim.lua's radius (bs): the client's distance, else the map setting; its Belt updates (bfar m)
            # don't bound the square.
            bs = self.client.get("bs")
            r = (BELT_ITEM_RADIUS if bs else min(BELT_ITEM_RADIUS, fr)) if near is None else near
            if bs and getattr(self, "fs_r", None):
                r = self.fs_r  # (full-view) the simulated square: the client draws moving items only within n
            moving = self.belt_items() + self.belt_field_items()
            cap = None if bs else getattr(self, "bi_cap", None)
            if cap:
                # belt_items.lua: whole rings round the focus up to the client's cap (bfar m).
                rings = {}
                for _, _, x, y in moving:
                    ring = math.floor(max(abs(x - fx), abs(y - fy)))
                    if ring < r:
                        rings[ring] = rings.get(ring, 0) + 1
                total = 0
                for ring in sorted(rings):
                    total += rings[ring]
                    if total > cap:
                        r = ring
                        break
            flat = []
            fresh = []
            for uid, name, x, y in moving:
                if abs(x - fx) < r and abs(y - fy) < r:
                    flat += [uid, IID[name], fixed(x), fixed(y)]
                    if name in SPOILING:
                        fresh += [uid, 1000 - (self.tick + uid * 97) % 1000]
            if fresh:
                self.send_now({"t": "bf", "part": 1, "parts": 1, "l": fresh})
            self.space.belt_quality(flat[0::4])
            # w: the work the reading took (belt_items.lua's units: about 6 an item read and written).
            extra = {"fx": fixed(fx), "fy": fixed(fy), "fr": int(r), "p": self.rate_period("bi", BELT_ITEM_INTERVAL),
                     "w": len(flat) // 4 * 6}
            if self.client.get("bs"):
                self.send_belt_sim(flat, extra)
            elif self.client.get("bl"):
                self.send_belt_lanes(flat, extra)
            else:
                per = ITEMS_PER_MESSAGE * 4
                parts = max(1, math.ceil(len(flat) / per))
                for i in range(parts):
                    chunk = flat[i * per:(i + 1) * per]
                    st = self.stacks_in(chunk)
                    self.send_list("bi", i + 1, parts, chunk, 4, dict(extra, st=st) if st else extra)
        if self.client.get("ie"):
            self._tick_inserter_events()
        if self.rate_due("ih", BELT_ITEM_INTERVAL):
            fx, fy, fr = self.focus
            r = min(BELT_ITEM_RADIUS, fr)  # inserters.lua: the map's detail radius, not the client's belt distance
            period = self.rate_period("ih", BELT_ITEM_INTERVAL)
            ie_mode = self.client.get("ie") or 0
            if ie_mode in (1, 2):
                window = 6
                self.ie_events = [(tk, rec) for tk, rec in self.ie_events if tk > self.tick - window]
                flat_ie = [v for _, rec in self.ie_events for v in rec]
                if flat_ie or self.tick - self.ie_last_hb >= 30:
                    self.ie_last_hb = self.tick
                    self.send_list("ie", 1, 1, flat_ie, 9, {"n": window, "p": period})
            if ie_mode != 1:
                hands = []
                for unit, x, y, item in self.inserter_hands():
                    if abs(x - fx) <= r and abs(y - fy) <= r:
                        hands += [unit, fixed(x), fixed(y), IID[item] if item else 0]
                self.send_list("ih", 1, 1, hands, 4, {"p": period})
        if self.tick % (BELT_ITEM_INTERVAL if self.player["pickup"] is not None else GROUND_ITEM_INTERVAL) == 0:
            fx, fy, fr = self.focus
            r = min(BELT_ITEM_RADIUS, fr)
            flat = []
            for name, x, y in self.ground:
                if abs(x - fx) <= r and abs(y - fy) <= r:
                    flat += [IID[name], fixed(x), fixed(y)]
            self.send_now({"t": "gi", "part": 1, "parts": 1, "l": flat})
        if self.tick % FLUID_INTERVAL == 0:
            fx, fy, fr = self.focus
            r = min(BELT_ITEM_RADIUS, fr)
            flat = []
            for unit, boxes in self.fluids.items():
                e = self.entities.get(unit)
                if e and abs(e.x - fx) <= r and abs(e.y - fy) <= r:
                    for i, (name, amount, cap, temp) in enumerate(boxes):
                        flat += [unit, i + 1, FID[name], amount, cap, temp]
            self.send_now({"t": "fl", "part": 1, "parts": 1, "l": flat})
            heat = []
            for unit, temperature in self.heat.items():
                e = self.entities.get(unit)
                if e and abs(e.x - fx) <= r and abs(e.y - fy) <= r:
                    heat += [unit, temperature]
            self.send_now({"t": "ht", "part": 1, "parts": 1, "l": heat, **({"hr": [EID["heating-tower"], 50, 1000]} if heat else {})})
            low = self.low_power if self.low_power_now() and self.low_power.key() in self.entities else None
            power = [low.unit, 1] if low else []
            if self.unplugged.key() in self.entities:
                power += [self.unplugged.unit, 2]
            self.send_now({"t": "pw", "part": 1, "parts": 1, "l": power})
        if self.tick % SKY_INTERVAL == 0:
            # A platform's surface is always at noon (daytime 0, no darkness), as in 2.1.23.
            d = self.daytime() if self.surface == "nauvis" else (self.tick % PLANETS[self.surface]["day"]) / PLANETS[self.surface]["day"] \
                if self.surface in PLANETS else 0.0
            # (`ad`: always day, as send_planet's `always` says of a platform)
            self.send_now({"t": "sky", "d": int(d * 1000) % 1000, "n": int(darkness_at(d) * 1000 + 0.5),
                           **({"ad": 1} if self.surface not in PLANETS else {})})
        if self.tick % 300 == 53:
            # Chunks' pollution round the focus (pollution.lua): the charts' pollution round the start,
            # none on a platform's surface.
            fx, fy, fr = self.focus
            n = min(12, math.ceil(fr / 32) + 2)
            cx, cy = math.floor(fx / 32) - n, math.floor(fy / 32) - n
            w = 2 * n + 1
            l = [int(4000 / (1 + x * x + y * y)) for y in range(cy, cy + w) for x in range(cx, cx + w)]
            if self.surface != "nauvis" or not any(l):
                self.send_now({"t": "pol", "si": self.surface_index(), "w": 0})
            else:
                self.send_now({"t": "pol", "si": self.surface_index(), "cx": cx, "cy": cy, "w": w, "l": l, "md": 60})
        if self.tick % 600 == 90 and Entity.tv:
            self.trees_change(math.floor(self.focus[0] / 32), math.floor(self.focus[1] / 32))
        if self.tick % 300 == 150 and self.surface == "nauvis":
            fx, fy, fr = self.focus
            n = min(12, math.ceil(fr / 32) + 2)
            lcx, lcy = math.floor(fx / 32), math.floor(fy / 32)
            far_chunks = [(30, 0), (31, 0), (0, 30)]
            sparse = []
            for scx, scy in far_chunks:
                if abs(scx - lcx) > n or abs(scy - lcy) > n:
                    sparse += [scx, scy, int(4000 / (1 + scx * scx + scy * scy)) or 120]
            if sparse:
                self.send_now({"t": "pols", "si": self.surface_index(), "md": 60, "l": sparse})
        if self.belts_off and self.tick % 300 == 0:
            state = 5 if self.tick // 300 % 2 else 0
            self.send_reliable({"t": "st", "l": [v for b in self.belts_off for v in (b.unit, state)]})
        if self.tick % 30 == 0:
            changes, lc, ao = [], [], []
            for e in self.entities.values():
                if e.unit and e.type in ANIMATED_TYPES:
                    on = 1 if e.type == "lamp" or self.always_working or (self.tick // 300 + e.unit) % 3 else 0
                    if e.type == "rocket-silo" and self.surface == "nauvis":
                        on = self.space.silo_state(e) or on
                    if e.type == "train-stop":  # its lights: free, a train coming, one standing there, free, switched off
                        on = (1, 2, 3, 1, 4)[(self.tick // 300 + e.unit) % 5]
                    sent = self.working.get(e.unit) != on
                    if sent:
                        self.working[e.unit] = on
                        changes += [e.unit, on]
                    if e.type == "lamp":
                        # K10, as movers.lua: a lit lamp's colour with each state sent for it, else when it changes.
                        cols = self.lamp_colors.get(e.unit) or [-1]
                        col = cols[self.tick // 300 % len(cols)] if on == 1 else -1
                        if (sent and col != -1) or (not sent and on == 1 and self.lamp_sent.get(e.unit, -1) != col):
                            lc += [e.unit, col]
                        self.lamp_sent[e.unit] = col
                        # K20, as movers.lua: a lit lamp set to Always on says so with each state sent for it, else
                        # when that changes.
                        always = 1 if on == 1 and self.lamp_always_on(e) else 0
                        if (sent and always) or (not sent and on == 1 and self.lamp_ao_sent.get(e.unit, 0) != always):
                            ao += [e.unit, always]
                        self.lamp_ao_sent[e.unit] = always
            if changes or lc or ao:
                msg = {"t": "st", "l": changes}
                if lc:
                    msg["lc"] = lc
                if ao:
                    msg["ao"] = ao
                self.send_reliable(msg)
            if self.client.get("mst"):
                self.send_machine_states()
        if getattr(self, "btrace_demo", False):
            self.send_now({
                "t": "btrace", "part": 1, "parts": 1, "lost": 0, "missing": 0,
                "sp": 1, "totals": {"watch": 0}, "rows": [],
                "fr_meta": {"dc_total": 0, "dc_reused": 0, "dup_suppressed": 0, "reads_avoided": 0},
                "sp_bridge": {"checks_avoided": 0, "by_unit": {}},
            })

    # What a machine that stands still stands still for, in turn (machine_state.lua's codes).
    MST_CODES = (1, 2, 3, 4, 5, 6, 8, 9, 10, 13)
    MST_TYPES = ("lamp", "rocket-silo", "splitter", "lane-splitter", "train-stop")  # (their `st` means something else: never in `mst`)
    MST_ONLY = {"roboport": (0, 16, 7), "fluid-turret": (0, 13)}  # in `mst` without an `st`: their codes in turn

    BEACON_COLOURS = {"efficiency-module": 1, "speed-module": 2}  # (their places among mock_mod_gfx's `bt`)

    def beacon_colours(self, unit, tiers=False):
        """A beacon's second byte in `mst`: its first two slots' modules' colours, slot 1's low; with `tiers` their
        tiers above it (a name's -2 or -3; 1 otherwise)."""
        held = self.beacon_slots.get(unit)
        if held is None:
            inside = ((self.machines.get(unit) or {}).get("inv") or {}).get("modules") or {}
            held = [name for name, n in inside.items() for _ in range(n)][:2]
        v = 0
        for slot, name in enumerate(held):
            kind, _, tail = name.rpartition("-")
            if not tail.isdigit():
                kind, tail = name, "1"
            v += self.BEACON_COLOURS.get(kind, 15) << (4 * slot)
            if tiers:
                v += max(1, min(3, int(tail))) << (8 + 2 * slot)
        return v

    def send_machine_states(self):
        """`mst` (machine_state.lua) for a client whose hello says mst: status + 256 * speed in sixteenths, on change. The
        first working machine runs at 2x and the second at half speed."""
        speeds, out = [32, 8], []
        for e in self.entities.values():
            if e.unit and e.type in self.MST_ONLY:
                codes = self.MST_ONLY[e.type]
                v = codes[self.tick // 300 % len(codes)] + 256 * 16
                if self.mst_sent.get(e.unit) != v:
                    self.mst_sent[e.unit] = v
                    out += [e.unit, v]
                continue
            if not e.unit or e.type not in ANIMATED_TYPES or e.type in self.MST_TYPES:
                continue
            second = self.beacon_colours(e.unit, self.client.get("mt")) if e.type == "beacon" else 16
            if speeds and e.type in ("assembling-machine", "furnace", "mining-drill"):
                second = speeds.pop(0)
            code = 0 if self.working.get(e.unit) else self.MST_CODES[(self.tick // 300 + e.unit) % len(self.MST_CODES)]
            v = code + 256 * second
            if self.mst_sent.get(e.unit) != v:
                self.mst_sent[e.unit] = v
                out += [e.unit, v]
        if out:
            self.send_reliable({"t": "mst", "l": out})

    def lamp_always_on(self, e):
        """K20: whether a lamp is set to Always on (its window's `ao`, set_lamp)."""
        m = self.machines.get(e.unit)
        return (m.get("ao", 0) == 1) if m is not None else e.unit in self.always_on_lamps

    # --- map ------------------------------------------------------------------------------

    def request_map(self, msg):
        def num(k, default):
            v = msg.get(k, default)
            return math.floor(v) if isinstance(v, (int, float)) else default
        x1, y1 = num("cx1", 0), num("cy1", 0)
        x2, y2 = num("cx2", x1), num("cy2", y1)
        x1, x2, y1, y2 = min(x1, x2), max(x1, x2), min(y1, y2), max(y1, y2)
        mx, my = (x1 + x2) / 2, (y1 + y2) / 2
        half = int(math.sqrt(MAP_MAX_CHUNKS) / 2)
        x1, x2 = max(x1, math.floor(mx) - half + 1), min(x2, math.floor(mx) + half)
        y1, y2 = max(y1, math.floor(my) - half + 1), min(y2, math.floor(my) + half)
        chunks = [(cx, cy) for cy in range(y1, y2 + 1) for cx in range(x1, x2 + 1)]
        chunks.sort(key=lambda c: ((c[0] - mx) ** 2 + (c[1] - my) ** 2, c[1], c[0]))
        self.map_queue = chunks
        self.map_res = msg.get("res") if msg.get("res") in MAP_RESOLUTIONS else 4
        # h: the stamps of the pictures the client holds (map.lua chart_same): an unchanged one gets `same`.
        self.map_have = {}
        for e in msg.get("h") or []:
            if isinstance(e, list) and len(e) == 3 and all(isinstance(v, (int, float)) for v in e):
                self.map_have[(math.floor(e[0]), math.floor(e[1]))] = e[2]
        self.map_si = msg.get("si") if msg.get("si") in self.surface_tags else None
        self.tags_dirty = True

    # The beacon --beacon puts by the starter assemblers: two speed modules 3 (+50% speed, +70%
    # consumption each). Real 2.1.23 reports a beacon's effects before its distribution effectivity
    # (1.5) and a machine's after it.
    BEACON_EFFECT = {"sp": 1000, "co": 1400}
    # Factorio's energy use (W) of the mock's electric machines, for the hover panel's electricity.
    ELECTRIC_WATTS = {"assembling-machine-1": 75000, "assembling-machine-2": 150000, "assembling-machine-3": 375000,
                      "electric-furnace": 180000, "electric-mining-drill": 90000, "lab": 60000, "inserter": 13200,
                      "fast-inserter": 46000, "radar": 300000, "beacon": 480000, "small-lamp": 5000, "roboport": 50000,
                      "laser-turret": 2400000, "pump": 30000}

    def resource_patch(self, msg):
        """resource_patch.lua's `rpatch` (L6): the resource under the point and the rest of its patch, ores within 3
        tiles of each other, summed, its tiles as runs a row."""
        out = {"t": "rpatch", "q": int(msg.get("q", 0))}
        x, y = msg.get("x", 0) / 256, msg.get("y", 0) / 256
        start = next((e for e in self.entities.values() if e.type == "resource" and e.box()[0] <= x <= e.box()[2]
                      and e.box()[1] <= y <= e.box()[3]), None)
        if start is None:
            return out
        tiles = {(math.floor(e.x), math.floor(e.y)): e for e in self.entities.values() if e.name == start.name}
        seen, queue = {(math.floor(start.x), math.floor(start.y))}, [(math.floor(start.x), math.floor(start.y))]
        total = 0
        while queue:
            tx, ty = queue.pop()
            total += int(tiles[(tx, ty)].extra.get("a", 0))
            for dy in range(-3, 4):
                for dx in range(-3, 4):
                    k = (tx + dx, ty + dy)
                    if k in tiles and k not in seen:
                        seen.add(k)
                        queue.append(k)
        rows = []
        for ty in sorted({k[1] for k in seen}):
            xs = sorted(k[0] for k in seen if k[1] == ty)
            row, i = [ty], 0
            while i < len(xs):
                j = i
                while j + 1 < len(xs) and xs[j + 1] == xs[j] + 1:
                    j += 1
                row += [xs[i], j - i + 1]
                i = j + 1
            rows.append(row)
        out.update(n=start.name, a=total, c=len(seen), o=rows)
        return out

    def map_search(self, msg):
        """map_search.lua's `msearch` (M4): the shown world's crafting machines by recipe (in groups of machines within
        32 tiles), its resources in 8-tile cells (in patches) and its train stops by name, answered at once."""
        q = int(msg.get("q", 0)) if isinstance(msg.get("q"), int) else 0
        out = {"t": "msearch", "q": q, "si": msg.get("si") if isinstance(msg.get("si"), int) else self.surface_index(),
               "p": [], "res": [], "st": []}
        text = str(msg.get("s", "")).strip().lower()[:60]
        names = {n for n in msg.get("n", []) if isinstance(n, str)} if isinstance(msg.get("n"), list) else set()
        if out["si"] != self.surface_index() or not (text or names):
            return out
        dashed = "-".join(text.split())

        def hit(name):
            return name in names or (dashed != "" and dashed in name)

        def groups(cells, reach):
            seen, out_groups = set(), []
            for k in sorted(cells):
                if k in seen:
                    continue
                seen.add(k)
                group, i = [k], 0
                while i < len(group):
                    cx, cy = group[i]
                    i += 1
                    for dy in range(-reach, reach + 1):
                        for dx in range(-reach, reach + 1):
                            n = (cx + dx, cy + dy)
                            if n in cells and n not in seen:
                                seen.add(n)
                                group.append(n)
                out_groups.append(group)
            return out_groups

        recipes = {}
        for e in self.entities.values():
            if e.type in ("assembling-machine", "furnace", "rocket-silo"):
                m = self.machines.get(e.unit) or {}
                recipe = m.get("recipe") if "recipe" in m else {"assembling-machine": "iron-gear-wheel", "furnace": "iron-plate"}.get(e.type)
                if recipe and hit(recipe):
                    recipes.setdefault(recipe, {}).setdefault((math.floor(e.x / 32), math.floor(e.y / 32)), []).append(e)
            elif e.type == "train-stop" and text and text in str(e.extra.get("n", "")).lower():
                out["st"].append([str(e.extra.get("n", "")), fixed(e.x), fixed(e.y)])
        for recipe in sorted(recipes):
            for group in groups(recipes[recipe], 1):
                machines = [e for k in group for e in recipes[recipe][k]]
                boxes = []
                for e in machines:
                    boxes += [round(e.x * 2), round(e.y * 2), math.ceil(ESIZE[e.name][0])]
                out["p"].append([recipe, fixed(sum(e.x for e in machines) / len(machines)),
                                 fixed(sum(e.y for e in machines) / len(machines)), len(machines), boxes])
        ores = {}
        for e in self.entities.values():
            if e.type == "resource" and hit(e.name) and (math.floor(e.x / CHUNK), math.floor(e.y / CHUNK)) in self.charted:
                cell = ores.setdefault(e.name, {}).setdefault((math.floor(e.x / 8), math.floor(e.y / 8)), [0])
                cell[0] += 1
        for name in sorted(ores):
            for group in groups(ores[name], 1):
                n = sum(ores[name][k][0] for k in group)
                runs = []
                for cy in sorted({k[1] for k in group}):
                    xs = sorted(k[0] for k in group if k[1] == cy)
                    i = 0
                    while i < len(xs):
                        j = i
                        while j + 1 < len(xs) and xs[j + 1] == xs[j] + 1:
                            j += 1
                        runs += [cy, xs[i], j - i + 1]
                        i = j + 1
                cx = sum((k[0] + 0.5) * 8 * ores[name][k][0] for k in group) / n
                cy = sum((k[1] + 0.5) * 8 * ores[name][k][0] for k in group) / n
                out["res"].append([name, fixed(cx), fixed(cy), n, runs])
        for key in ("p", "res"):
            out[key].sort(key=lambda r: (-r[3], r[0], r[1]))
        return out

    def fluid_segment_for(self, e):
        """[fluid_or_empty, amount, capacity, temperature] across the connected fluid network in self.fluids."""
        if e.type in ("locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon"):
            return None
        boxes = self.fluids.get(e.unit)
        if not boxes:
            if e.type in ("pipe", "pipe-to-ground", "storage-tank", "infinity-pipe"):
                return ["", 0, 25000 if e.type == "storage-tank" else 100, 15]
            return None
        fname, _, _, temp = boxes[0]
        seen = {e.unit}
        queue = [e]
        total_amt = 0
        total_cap = 0
        fluid_ents = [o for o in self.entities.values() if o.unit and o.unit in self.fluids
                      and o.type not in ("locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon")
                      and self.fluids[o.unit][0][0] == fname]
        while queue:
            cur = queue.pop()
            b = self.fluids[cur.unit][0]
            total_amt += int(round(b[1]))
            total_cap += int(round(b[2]))
            cb = cur.box()
            for o in fluid_ents:
                if o.unit in seen:
                    continue
                ob = o.box()
                # Touching orthogonally (overlapping on one axis, touching/overlapping on the other).
                ox = min(cb[2], ob[2]) - max(cb[0], ob[0])
                oy = min(cb[3], ob[3]) - max(cb[1], ob[1])
                if (ox > 0.1 and oy >= -0.25) or (oy > 0.1 and ox >= -0.25):
                    seen.add(o.unit)
                    queue.append(o)
        return [fname, total_amt, total_cap, int(round(temp))]

    _HOVER_STATUS_MAP = {
        "working": "working", "normal": "working", "charging": "working", "discharging": "working",
        "full_output": "full", "full_burnt_result_output": "full",
        "waiting_for_space_in_destination": "full", "fully_charged": "full",
        "no_power": "power", "not_plugged_in_electric_network": "power",
        "no_recipe": "idle", "item_ingredient_shortage": "idle", "fluid_ingredient_shortage": "idle",
        "no_ingredients": "idle", "no_fuel": "idle", "no_minable_resources": "idle",
        "missing_required_fluid": "idle", "missing_science_packs": "idle",
        "no_research_in_progress": "idle", "no_input_fluid": "idle", "no_ammo": "idle",
        "no_modules_to_transmit": "idle", "waiting_for_source_items": "idle", "low_temperature": "idle",
    }

    def _hover_machine(self, out, e, m):
        for key in ("last", "hp", "maxhp", "rawq", "pollution", "bn"):
            if key in m:
                out[key] = m[key]
        reason = "no_power" if e is self.unplugged else m.get("status")
        if not reason and e.unit in self.working:
            reason = "working" if self.working[e.unit] else "no_ingredients"
        if reason:
            out["reason"] = reason
            status = self._HOVER_STATUS_MAP.get(reason)
            if status:
                out["st"] = status
        if e.type in ("ammo-turret", "electric-turret", "fluid-turret", "artillery-turret"):
            out["kills"] = int(m.get("kills", 0))
        if e.type == "inserter":
            held = next((item for ins, item in self.inserters if ins is e and item), None)
            if held:
                out["held"] = [held, 1]
        if "temp" in m:
            out["temp"] = [int(round(m["temp"] / 100.0)), int(m.get("tmax", 1000))]
            out["tc"] = int(m["temp"])
        elif e.unit in self.heat or e.type == "reactor":
            out["temp"] = [int(round(self.heat.get(e.unit, 500))), 1000]
            out["tc"] = int(round(self.heat.get(e.unit, 500) * 100))
        if e.type in ("generator", "burner-generator", "solar-panel", "fusion-generator"):
            max_w = 900000 if e.type == "generator" else (60000 if e.type == "solar-panel" else 100000000)
            out["pw"] = {"out": max_w if out.get("st") == "working" else 0, "max": max_w}
        elif e.type in ("accumulator", "lightning-attractor"):
            cap = 5000000 if e.type == "accumulator" else 1000000
            frac = m.get("pw", 1000) / 1000.0
            out["pw"] = {"e": int(round(cap * frac)), "b": cap, "out": 0, "max": 300000}
        if e.type == "mining-drill":
            speed = 250 if e.name == "burner-mining-drill" else (1000 if e.name == "pumpjack" else 500)
            out["cs"] = speed
            drill = m.get("drill")
            if isinstance(drill, dict) and drill.get("mt"):
                out["ms"] = int(round(1000 * 1000 / speed))
                out["pr"] = int(drill.get("mp", 0))
                out["ps"] = speed
                out["io"] = {"i": [], "o": [[("fluid" if drill["mt"] == "crude-oil" else "item"), drill["mt"], speed]]}
        elif e.type == "lab":
            out["cs"] = 1000
            out["ms"] = 15000
            out["pr"] = 400
            out["ps"] = 10
            out["io"] = {"i": [["item", "automation-science-pack", 67]], "o": []}
        elif e.type in ("offshore-pump", "pump"):
            out["cs"] = 1200000
            if e.type == "offshore-pump":
                out["io"] = {"i": [], "o": [["fluid", "water", 1200000]]}
        boxes = [{"fluid": name, "amount": amount, "capacity": cap, "temperature": temp}
                 for name, amount, cap, temp in m.get("fb", self.fluids.get(e.unit, [])) if name]
        if boxes:
            out["fl"] = boxes

    def _hover_crafter(self, out, e, m):
        out["finished"] = m.get("finished", 0)
        for key in ("last", "hp", "maxhp", "rawq", "pollution"):
            if key in m:
                out[key] = m[key]
        reason = "no_power" if e is self.unplugged else m.get("status")
        if not reason and not m.get("recipe"):
            reason = "no_recipe"
        if reason:
            out["reason"] = reason
            status = {"working": "working", "full_output": "full", "no_power": "power", "no_recipe": "idle",
                      "item_ingredient_shortage": "idle", "fluid_ingredient_shortage": "idle",
                      "no_ingredients": "idle"}.get(reason)
            if status:
                out["st"] = status
        elif e.unit in self.working:
            out["st"] = "working" if self.working[e.unit] else "idle"
        if not m.get("recipe"):
            return
        # Match run_machine's fixed clock and the screen's recipe details.
        crafts = TICKS_PER_SECOND / CRAFT_TICKS
        out["pr"] = int(m.get("progress", 0) * 1000 / CRAFT_TICKS)
        out["ps"] = round(1000 * crafts)
        out["ms"] = round(1000 / crafts)
        recipe = m["recipe"]
        details = mock_machines.recipe_details(recipe, MACHINE_RECIPES)
        if e.type == "furnace" and recipe in SMELTING.values():
            ore = next(k for k, v in SMELTING.items() if v == recipe)
            details = {"i": [["item", ore, 1]], "o": [["item", recipe, 1]], "e": 3.2}
        if details:
            out["cs"] = round(1000 * details["e"] * crafts)
            out["io"] = {k: [[kind, name, round(n * crafts * 1000)] for kind, name, n in details[k]]
                         for k in ("i", "o")}
            for row, (chance, *_) in zip(out["io"]["o"], details.get("od", [])):
                if chance < 1:
                    row.append(chance)
        boxes = []
        for name, amount, cap, temp in m.get("fb", self.fluids.get(e.unit, [])):
            if not name:
                continue
            box = {"fluid": name, "amount": amount, "capacity": cap, "temperature": temp}
            roles = [role for key, role in (("i", "input"), ("o", "output"))
                     if any(r[0] == "fluid" and r[1] == name for r in out.get("io", {}).get(key, []))]
            if len(roles) == 1:
                box["role"] = roles[0]
            boxes.append(box)
        if boxes:
            out["fl"] = boxes

    def roboport_links(self, e):
        """The roboports whose logistic squares meet this one's (H14; modules.lua reads the game's cells), [x, y, ...]."""
        return [v for o in self.entities.values() if o is not e and o.type == "roboport"
                and abs(o.x - e.x) <= 2 * LOGISTIC_REACH and abs(o.y - e.y) <= 2 * LOGISTIC_REACH
                for v in (int(o.x * 256), int(o.y * 256))]

    def _hover_combinator(self, out, e, m):
        """hover_details.lua's `cb` of a combinator, with its signals' types and qualities (`sg`)."""
        p, cb = m.get("cb") or {}, {"k": {"arithmetic-combinator": "a", "decider-combinator": "d", "selector-combinator": "s"}.get(e.type, "c")}

        def put(at, key, sig, constant=None):
            if isinstance(sig, dict) and sig.get("name"):
                at[key] = sig["name"]
                q = sig.get("quality")
                at.setdefault("sg", {})[key] = [sig.get("type") or "item"] + ([q] if q and q != "normal" else [])
            elif constant is not None:
                at["c" + key[1:]] = int(constant or 0)
        if cb["k"] == "a":
            cb["op"] = p.get("operation", "+")
            put(cb, "s1", p.get("first_signal"), p.get("first_constant", 0))
            put(cb, "s2", p.get("second_signal"), p.get("second_constant", 0))
            put(cb, "out", p.get("output_signal"))
        elif cb["k"] == "d":
            conds, outs = p.get("conditions") or [], p.get("outputs") or []
            if conds:
                c = {"cmp": conds[0].get("comparator", "<")}
                put(c, "s1", conds[0].get("first_signal"))
                put(c, "s2", conds[0].get("second_signal"))
                if "s2" not in c:
                    c["c"] = int(conds[0].get("constant", 0))
                cb.update(cn=len(conds), c=c)
            if outs:
                cb["on"] = len(outs)
                put(cb, "o", outs[0].get("signal"))
                cb["cp"] = 0 if outs[0].get("copy_count_from_input") is False else 1
        elif cb["k"] == "s":
            cb.update(op=p.get("operation", "select"), max=1 if p.get("select_max", True) else 0)
            put(cb, "s1", p.get("index_signal"), p.get("index_constant", 0))
            put(cb, "out", p.get("count_signal"))
        else:
            rows = [r for sec in p.get("sections") or [{"s": p.get("signals") or []}] if sec.get("on", 1) for r in sec.get("s", [])]
            cb.update(on=1 if p.get("enabled", True) else 0, n=len(rows))
            if rows:
                more = [[q for q in r[3:4] if q and q != "normal"] for r in rows[:6]]
                cb["s"] = [[r[1], int(r[2]), *q] for r, q in zip(rows, more)]
                cb["sg"] = {"s": [[r[0], *q] for r, q in zip(rows, more)]}
        out["cb"] = cb

    def hover_info(self, msg):
        """modules.lua's hover: a beacon's or a machine's effects, modules and the beacons between them."""
        out = {"t": "hinfo", "q": int(msg.get("q", 0)), "u": int(msg.get("u", 0))}
        e = self.entities.get(out["u"])
        if e is None:
            # L6: a resource (no unit number) by its place: its amount now.
            x, y = msg.get("x", 0), msg.get("y", 0)
            ore = next((o for o in self.entities.values() if o.type == "resource" and fixed(o.x) == x and fixed(o.y) == y), None)
            if ore is not None:
                out["ra"] = int(ore.extra.get("a", 0))
            return out
        if e.type in ("pipe", "pipe-to-ground", "storage-tank", "infinity-pipe"):
            # L11: its pipeline's extent and Factorio's limit (the mock's are short, but for N9's line).
            if e in getattr(self, "overextended", ()):
                out["pl"] = [340, 320]
                out["ox"] = 1
            else:
                out["pl"] = [3, 320]
            fseg = self.fluid_segment_for(e)
            if fseg is not None:
                out["fseg"] = fseg
            return out
        # H20: what draws electricity, as modules.lua's electricity(): the buffer (two ticks' worth here),
        # Max. consumption with the drain (a thirtieth of the use, Factorio's usual) and Min. consumption.
        watts = self.ELECTRIC_WATTS.get(e.name)
        if watts:
            drain = watts // 30 if e.type in ("assembling-machine", "furnace") else 0
            buffer = (watts + drain) // 30
            full = 0.0 if e is self.unplugged else (0.35 if e is self.low_power and self.low_power_now() else 1.0)
            out["el"] = {"e": int(buffer * full), "b": buffer, "mx": watts + drain, "mn": drain}
        if e.type == "roboport":
            out["rn"] = self.roboport_links(e)
        elif e.type == "logistic-container":
            # The nearest roboport of the network it is in, then that one's links (modules.lua chest_roboports).
            near = [o for o in self.entities.values() if o.type == "roboport"
                    and abs(o.x - e.x) <= LOGISTIC_REACH and abs(o.y - e.y) <= LOGISTIC_REACH]
            if near:
                port = min(near, key=lambda o: (o.x - e.x) ** 2 + (o.y - e.y) ** 2)
                out["rn"] = [int(port.x * 256), int(port.y * 256), *self.roboport_links(port)]
        if e.type in ("container", "logistic-container", "linked-container", "infinity-container"):
            m_inv = self.machine(e) or {}
            chest = m_inv.get("inv", {}).get("chest", {})
            used = sum(1 for v in chest.values() if v > 0)
            total = 48 if "steel" in e.name else (32 if "iron" in e.name else 16)
            out["slots"] = [min(used, total), total, total]
        elif e.type == "train-stop":
            out["ts"] = {"c": 0, "lim": -1, "pri": 50}
        elif e.type == "electric-pole":
            out["en"] = {"sat": 1000, "dem": 0, "prod": 0, "cap": 0, "ae": 0, "ac": 0}
        elif e.type == "radar":
            out["rad"] = {"nr": 3, "sr": 14}
        elif e.type in ("loader", "loader-1x1"):
            out["lt"] = "o"
        # I2: what is inside, by role, as modules.lua's hover_inventories (modules are `m`); I26: a
        # crafter's progress and how much of a craft a second makes, so the panel's bar runs on.
        m = self.machine(e) if SCREEN_KINDS.get(e.type, "other") != "other" or e.unit in self.machines else None
        if m is not None:
            inv = [[role, [[k, v] for k, v in contents.items() if v > 0]] for role, contents in m.get("inv", {}).items()
                   if role != "modules" and isinstance(contents, dict)]
            inv = [rec for rec in inv if rec[1]]
            if inv:
                out["inv"] = inv
            if e.type in ("assembling-machine", "furnace", "rocket-silo"):
                self._hover_crafter(out, e, m)
            elif e.type.endswith("-combinator"):
                self._hover_machine(out, e, m)
                self._hover_combinator(out, e, m)
            else:
                self._hover_machine(out, e, m)
        else:
            self._hover_machine(out, e, {})
        near = lambda types: [o for o in self.entities.values() if o is not e and o.type in types
                              and abs(o.x - e.x) <= 5.5 and abs(o.y - e.y) <= 5.5]
        if e.type == "beacon":
            if e.extra.get("mods") is None:
                out.update(eff=dict(self.BEACON_EFFECT), m=[["speed-module-3", 2]], de=1500)
            else:
                out["de"] = 1500
            out["n"] = len(near(("assembling-machine", "furnace", "mining-drill", "lab")))
        elif e.type in ("assembling-machine", "furnace", "mining-drill", "lab", "rocket-silo"):
            beacons = [b for b in near(("beacon",)) if b.extra.get("mods") is None]
            if beacons:
                out["b"] = len(beacons)
                out["eff"] = {k: v * 3 // 2 * len(beacons) for k, v in self.BEACON_EFFECT.items()}
        elif e.type == "fluid-wagon" and isinstance(e.extra.get("fl"), list) and e.extra["fl"]:
            out["fl"] = e.extra["fl"]
        fseg = self.fluid_segment_for(e)
        if fseg is not None:
            out["fseg"] = fseg
        # QOL E4 (modules.lua request_info): a machine's modules asked for and not in yet (`mrq`) are its
        # pending deliveries; a ghost in a roboport's construction area has a robot bringing its item.
        if m is not None and isinstance(m.get("mrq"), list):
            want = {}
            for item in m["mrq"]:
                if item:
                    want[item] = want.get(item, 0) + 1
            if want:
                out["rq"] = [[k, v] for k, v in want.items()]
        if e.type == "entity-ghost":
            gh = int(e.extra.get("gh", 0) or 0)
            name = ENTITY_PROTOS[gh - 1][0] if 0 < gh <= len(ENTITY_PROTOS) else ""
            if name and any(abs(e.x - rx) <= cr and abs(e.y - ry) <= cr for rx, ry, _, cr in self.roboports()):
                out["ow"] = [[name, 1]]
        return out

    def tick_kept(self):
        """world.lua kept_step: KEPT_PER_TICK of the chunks the client dropped counted, those not asked
        for again and still on this surface told in one `kept`."""
        out = []
        taken = 0
        while self.kept_queue and taken < KEPT_PER_TICK:
            c, si = self.kept_queue.pop(0)
            taken += 1
            if c not in self.subs and si == self.surface_index():
                _, records, si, rv = self.chunk_content(*c)
                out += [c[0], c[1], rv, len(records)]
        if out:
            self.send_reliable({"t": "kept", "rs": self.surface_index(), "l": out})

    def surface_index(self):
        """The same index surface_fields gives the client (on another planet its own, not the platform's)."""
        return self.surface_fields({})["si"]

    def send_surfaces(self):
        """The map's surface switcher (map.lua's `surfs`): Nauvis, the mock's platform and an "Other" surface."""
        platform = [] if self.platform.get("ends") else [[2, "platform-1", "", self.platform["n"], self.platform["i"]]]
        self.send_reliable({"t": "surfs", "l": [[1, "nauvis", "nauvis", "", 0], *platform, [3, "f3d-lab", "", "", 0]]})

    def _chart_pixels(self, cx, cy, res):
        n = CHUNK // res
        x0, y0 = cx * CHUNK, cy * CHUNK
        pal, index = [], {}

        def colour_index(c):
            c = tuple(c)
            if c not in index:
                index[c] = len(pal)
                pal.append(list(c))
            return index[c]
        tile_colour = dict(TILE_PROTOS)
        half = res // 2
        px = [colour_index(tile_colour[self.tile_at(x0 + i * res + half, y0 + j * res + half)])
              for j in range(n) for i in range(n)]
        layers = [0] * (n * n)
        colour = {p[0]: p[4] for p in ENTITY_PROTOS}
        for key in self.by_chunk.get((cx, cy), ()):
            e = self.entities.get(key)
            if e is None or e.type in MAP_SKIP:
                continue
            c = MAP_GHOST if e.type == "entity-ghost" else colour[e.name]
            layer = MAP_LAYERS.get(e.type, 3)
            bx1, by1, bx2, by2 = e.box()
            for j in range(max(0, math.floor((by1 - y0) / res)), min(n - 1, math.floor((by2 - y0 - 0.001) / res)) + 1):
                for i in range(max(0, math.floor((bx1 - x0) / res)), min(n - 1, math.floor((bx2 - x0 - 0.001) / res)) + 1):
                    if layer >= layers[j * n + i]:
                        px[j * n + i], layers[j * n + i] = colour_index(c), layer
        return n, pal, px

    def map_resources(self, cx, cy):
        cells = {}
        for key in self.by_chunk.get((cx, cy), ()):
            e = self.entities.get(key)
            if e is None or e.type != "resource":
                continue
            if not (cx * CHUNK <= e.x < (cx + 1) * CHUNK and cy * CHUNK <= e.y < (cy + 1) * CHUNK):
                continue
            cx8, cy8 = math.floor(e.x / 8), math.floor(e.y / 8)
            k = (e.name, cx8, cy8)
            if k not in cells:
                cells[k] = [e.name, cx8, cy8, 0, 0, 3, 0.0, 0.0]
            row = cells[k]
            row[3] += int(e.extra.get("a", 0))
            row[4] += 1
            row[6] += e.x
            row[7] += e.y
        out = []
        for k in sorted(cells):
            r = cells[k]
            out.append([r[0], r[1], r[2], r[3], r[4], r[5], fixed(r[6] / r[4]), fixed(r[7] / r[4])])
        return out

    def chart(self, cx, cy, res):
        si = self.map_si or self.surface_index()
        if si != self.surface_index():
            return self.chart_elsewhere(si, cx, cy, res)
        if (cx, cy) not in self.charted:
            self.send_now({"t": "chart", "cx": cx, "cy": cy, "n": 0, "si": si})
            return
        self.generate_chunk(cx, cy)
        n, pal, px = self._chart_pixels(cx, cy, res)
        # Canonical zoom-independent stamp at res=2 so zooming out keeps sharper cached tiles.
        _, spal, spx = (n, pal, px) if res == 2 else self._chart_pixels(cx, cy, 2)
        st = zlib.crc32(json.dumps([spal, spx]).encode()) & 0x7fffffff
        if getattr(self, "map_have", {}).get((cx, cy)) == st:
            msg = {"t": "chart", "cx": cx, "cy": cy, "si": si, "same": st}
        else:
            msg = {"t": "chart", "cx": cx, "cy": cy, "n": n, "pal": pal, "px": px, "si": si, "st": st}
            rc = self.map_resources(cx, cy)
            if rc:
                msg["rc"] = rc
        # Pollution round the start (the furnaces), fading with distance, as map.lua's pol.
        pol = int(4000 / (1 + cx * cx + cy * cy))
        if pol > 0 and si == self.surface_index():
            msg["pol"] = pol
        ov = self.map_overlay(cx, cy)
        if ov:
            msg["ov"] = ov
        self.send_now(msg)

    def chart_elsewhere(self, si, cx, cy, res):
        """A chart of the surface the character isn't on: the platform's deck (grey within 24 tiles
        of its middle), or Nauvis's charted chunks from the world kept for it."""
        n = CHUNK // res
        if si == 2:
            if not (-1 <= cx <= 0 and -1 <= cy <= 0):
                return self.send_now({"t": "chart", "cx": cx, "cy": cy, "n": 0, "si": si})
            px = [1 if abs(cx * CHUNK + i * res + res // 2) < 24 and abs(cy * CHUNK + j * res + res // 2) < 24 else 0
                  for j in range(n) for i in range(n)]
            return self.send_now({"t": "chart", "cx": cx, "cy": cy, "n": n, "pal": [[0, 0, 0], [96, 96, 100]], "px": px, "si": si})
        saved = {k: getattr(self, k) for k in SURFACE_STATE}
        here, self.surface = self.surface, "nauvis"
        for k, v in self.worlds.get("nauvis", {}).items():
            setattr(self, k, v)
        map_si, self.map_si = self.map_si, None
        try:
            self.chart(cx, cy, res)
        finally:
            self.surface, self.map_si = here, map_si
            for k, v in saved.items():
                setattr(self, k, v)

    def map_overlay(self, cx, cy):
        """The map view's layers in a chunk, as map.lua sends them: poles, turrets, train stops,
        machines' recipes."""
        out = []
        for key in self.by_chunk.get((cx, cy), ()):
            e = self.entities.get(key)
            if e is None or not (cx * CHUNK <= e.x < (cx + 1) * CHUNK and cy * CHUNK <= e.y < (cy + 1) * CHUNK):
                continue
            x, y = fixed(e.x), fixed(e.y)
            if e.type == "electric-pole":
                out.append(["e", x, y, 2.5])
                for other in self.entities.values():  # its copper wires, once each, as map.lua
                    if other.type == "electric-pole" and other.unit in (e.extra.get("w") or []) and other.unit > e.unit:
                        out.append(["w", x, y, fixed(other.x), fixed(other.y)])
            elif e.type == "ammo-turret":
                out.append(["t", x, y, 18])
            elif e.type == "artillery-turret":
                out.append(["a", x, y, 560])
            elif e.type == "train-stop":
                out.append(["s", x, y, str(e.extra.get("n", "Stop")), 0])  # 0: neither disabled nor full
            elif e.type in ("assembling-machine", "furnace") and self.machines.get(e.unit, {}).get("recipe"):
                out.append(["c", x, y, self.machines[e.unit]["recipe"]])
        return out

    def tick_map(self):
        if self.tick % MAP_CHART_INTERVAL == 0:
            pcx, pcy = math.floor(self.player["x"] / CHUNK), math.floor(self.player["y"] / CHUNK)
            reach = (self.client or {}).get("chr") or MAP_CHART_RADIUS
            self.charted |= {(pcx + dx, pcy + dy) for dx in range(-reach, reach + 1) for dy in range(-reach, reach + 1)}
        if self.tags_dirty:
            self.tags_dirty = False
            si = self.map_si or self.surface_index()
            self.send_now({"t": "tags", "l": self.surface_tags.get(si, []), "si": si})
        for _ in range(MAP_CHUNKS_PER_TICK):
            if not self.map_queue:
                break
            self.chart(*self.map_queue.pop(0), self.map_res)

    # --- distant horizon (lod) --------------------------------------------------------------

    def _bump_lod_rev(self, cx, cy):
        key = (math.floor(cx / LOD_REGION), math.floor(cy / LOD_REGION))
        self.lod_revs[key] = self.lod_revs.get(key, 0) + 1

    def _lod_int(self, v, default=None, lo=-2147483648, hi=2147483647):
        if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v):
            return default
        if v < lo or v > hi:
            return default
        return math.floor(v)

    def _lod_surface_name(self, si):
        planets = list(PLANETS)
        if si == 1:
            return "nauvis"
        if si == 2:
            return "platform-1"
        idx = si - 3
        if 1 <= idx < len(planets):
            return planets[idx]
        return None

    def _lod_resolve_si(self, msg):
        raw_si = msg.get("si")
        if raw_si is None:
            return self.surface_index()
        si = self._lod_int(raw_si)
        if si is None:
            return self.surface_index()
        return si if self._lod_surface_name(si) is not None else None

    def _lod_surface_state(self, sname):
        if sname == self.surface:
            return {
                "entities": self.entities,
                "by_chunk": self.by_chunk,
                "generated": self.generated,
                "tile_overrides": self.tile_overrides,
                "lod_revs": self.lod_revs,
            }
        return self.worlds.get(sname) or {}

    def _lod_is_charted(self, sname, cx, cy):
        if sname == "nauvis":
            if -LOD_NAUVIS_RADIUS <= cx <= LOD_NAUVIS_RADIUS and -LOD_NAUVIS_RADIUS <= cy <= LOD_NAUVIS_RADIUS:
                return True
            return sname == self.surface and (cx, cy) in self.charted
        if sname == "platform-1":
            return -1 <= cx <= 0 and -1 <= cy <= 0
        return -32 <= cx <= 32 and -32 <= cy <= 32

    def _lod_tile_at(self, sname, tx, ty):
        if sname == self.surface:
            return self.tile_at(tx, ty)
        saved_s, saved_ov = self.surface, self.tile_overrides
        self.surface = sname
        self.tile_overrides = (self.worlds.get(sname) or {}).get("tile_overrides", {})
        try:
            return self.tile_at(tx, ty)
        finally:
            self.surface, self.tile_overrides = saved_s, saved_ov

    @staticmethod
    def _lod_proto_meta(name):
        if name not in EID:
            return None
        etype = ETYPE[name]
        if etype in LOD_EXCLUDED:
            return None
        w, h = ESIZE[name]
        hw, hh = max(0.25, w * 0.5), max(0.25, h * 0.5)
        area = max(0.25, w * h)
        glow = 2 if etype in LOD_GLOW_STRONG else 1 if etype in LOD_GLOW_SOFT else 0
        cat = 1 if etype in LOD_BUILDING else 2 if etype in LOD_NATURE else 3 if etype in LOD_LOW else 0
        if cat == 1:
            prio = 300 + min(80, area) + glow * 10
        elif cat == 3:
            prio = 50 if etype == "resource" else 200 + min(40, area)
        elif cat == 2:
            prio = 150
        elif etype in ("entity-ghost", "tile-ghost"):
            prio = 10
        else:
            prio = 100
        return EID[name], hw, hh, area, glow, cat, prio

    def _lod_send_rev_pages(self, si, q, triples):
        if not triples:
            self.send_now({"t": "lodr", "si": si, "q": q, "l": []})
            return
        per = 800 * 3
        for i in range(0, len(triples), per):
            self.send_now({"t": "lodr", "si": si, "q": q, "l": triples[i:i + per]})

    def _lod_charted_rows(self, sname):
        if sname == "platform-1":
            return [[-1, -1, 2], [0, -1, 2]]
        r = LOD_NAUVIS_RADIUS if sname == "nauvis" else 32
        rows = {}
        for cy in range(-r, r + 1):
            rows[cy] = set(range(-r, r + 1))
        if sname == self.surface:
            for cx, cy in self.charted:
                rows.setdefault(cy, set()).add(cx)
        out = []
        for cy in sorted(rows):
            xs = sorted(rows[cy])
            row = [cy]
            start = cnt = None
            for cx in xs:
                if start is None:
                    start, cnt = cx, 1
                elif cx == start + cnt:
                    cnt += 1
                else:
                    row += [start, cnt]
                    start, cnt = cx, 1
            if start is not None:
                row += [start, cnt]
            out.append(row)
        return out

    def _lod_procedural_cell(self, sname, wx, wy, cx, cy, res):
        tile = self._lod_tile_at(sname, math.floor(wx), math.floor(wy))
        if tile in ("water", "deepwater", "empty-space", "lava", "lava-hot", "oil-ocean-shallow"):
            return None
        if sname == "platform-1":
            if abs(wx) < 20 and abs(wy) < 20 and hash01(math.floor(wx / 4), math.floor(wy / 4), 101) > 0.72:
                return ("cargo-bay" if hash01(cx, cy, 102) > 0.4 else "thruster"), 10
            return None
        if sname != "nauvis":
            choices = {
                "vulcanus": ("big-volcanic-rock", 5),
                "fulgora": ("lightning-rod" if hash01(math.floor(wx / 4), math.floor(wy / 4), 103) > 0.5 else "fulgoran-ruin-small", 6),
                "gleba": ("yumako-tree", 7),
                "aquilo": ("heating-tower", 6),
            }
            pick, dens = choices.get(sname, ("big-rock", 5))
            if noise(wx, wy, 28, self.seed + 19) > 0.66:
                return pick, dens
            return None
        mid_x, mid_y = cx * CHUNK + 16, cy * CHUNK + 16
        if (cx % 16 == 0 and abs(wx - mid_x) <= res) or (cy % 16 == 0 and abs(wy - mid_y) <= res):
            return "straight-rail", 5
        block_h = hash01(math.floor(cx / 2), math.floor(cy / 2), 91)
        if block_h > 0.72:
            if hash01(cx, cy, 97) > 0.90 and abs(wx - mid_x) <= res and abs(wy - mid_y) <= res:
                return "rocket-silo", 15
            factory_roster = (
                ("assembling-machine-2", 9), ("assembling-machine-1", 8), ("stone-furnace", 10),
                ("lab", 11), ("beacon", 10), ("small-lamp", 7), ("roboport", 12), ("accumulator", 11),
                ("radar", 10), ("laser-turret", 9), ("transport-belt", 12), ("transport-belt", 10),
                ("pipe", 7),
            )
            idx = int(hash01(math.floor(wx / 4), math.floor(wy / 4), 93) * len(factory_roster))
            return factory_roster[min(idx, len(factory_roster) - 1)]
        if noise(wx, wy, 40, self.seed + 11) > 0.72:
            ores = ("iron-ore", "copper-ore", "coal", "stone")
            return ores[int(noise(cx, cy, 3, self.seed + 17) * 4) % 4], 8
        if noise(wx, wy, 28, self.seed + 13) > 0.52:
            tname = "tree-01" if hash01(math.floor(wx), math.floor(wy), 95) > 0.4 else "tree-02"
            return tname, 6 + int(hash01(math.floor(wx / 2), math.floor(wy / 2), 96) * 6)
        return None

    def handle_lod_sub(self, msg):
        act = msg.get("act")
        if not isinstance(act, str):
            return
        if act == "stop":
            self.lod_queue = []
            return
        si = self._lod_resolve_si(msg)
        if si is None:
            return
        sname = self._lod_surface_name(si)
        q = self._lod_int(msg.get("q"), 0)
        if act == "map":
            rows = self._lod_charted_rows(sname)
            pages, page, page_bytes = [], [], 0
            for row in rows:
                sz = len(json.dumps(row, separators=(",", ":"))) + 2
                if page and page_bytes + sz > 27000:
                    pages.append(page)
                    page, page_bytes = [], 0
                page.append(row)
                page_bytes += sz
            if page or not pages:
                pages.append(page)
            parts = len(pages)
            for idx, w_rows in enumerate(pages, 1):
                self.send_now({"t": "lodm", "si": si, "q": q, "part": idx, "parts": parts, "w": w_rows})
            revs = self._lod_surface_state(sname).get("lod_revs", {})
            triples = []
            for (rx, ry), rev in sorted(revs.items(), key=lambda item: (item[0][1], item[0][0])):
                if rev > 0:
                    triples += [rx, ry, rev]
            self._lod_send_rev_pages(si, q, triples)
            return
        if act == "revs":
            rg = msg.get("rg")
            revs = self._lod_surface_state(sname).get("lod_revs", {})
            diff = []
            if isinstance(rg, list):
                for entry in rg[:512]:
                    if isinstance(entry, list) and len(entry) >= 3:
                        rx = self._lod_int(entry[0], lo=-4096, hi=4096)
                        ry = self._lod_int(entry[1], lo=-4096, hi=4096)
                        crev = self._lod_int(entry[2])
                        if rx is not None and ry is not None and crev is not None:
                            srev = revs.get((rx, ry), 0)
                            if srev != crev:
                                diff += [rx, ry, srev]
            self._lod_send_rev_pages(si, q, diff)
            return
        if act == "want":
            res = self._lod_int(msg.get("res"), 8)
            if res not in LOD_VALID_RES:
                res = 8
            raw_c = msg.get("c")
            queue, seen = [], set()
            if isinstance(raw_c, list):
                for entry in raw_c[:2048]:
                    if len(queue) >= 256:
                        break
                    if isinstance(entry, list) and len(entry) >= 2:
                        cx = self._lod_int(entry[0], lo=-31251, hi=31251)
                        cy = self._lod_int(entry[1], lo=-31251, hi=31251)
                        if cx is not None and cy is not None and (cx, cy) not in seen:
                            seen.add((cx, cy))
                            queue.append((cx, cy))
            self.lod_queue = queue
            self.lod_res = res
            self.lod_si = si

    def send_lod_chunk(self, si, cx, cy, res):
        sname = self._lod_surface_name(si)
        if sname is None or not self._lod_is_charted(sname, cx, cy):
            self.send_now({"t": "lod", "si": si, "cx": cx, "cy": cy, "res": res, "none": 1})
            return
        n = CHUNK // res
        cells = n * n
        x0, y0 = cx * CHUNK, cy * CHUNK
        half = res // 2
        tl, cur_tid, cur_cnt = [], None, 0
        for cy_i in range(n):
            ty = y0 + cy_i * res + half
            for cx_i in range(n):
                tx = x0 + cx_i * res + half
                tid = TID[self._lod_tile_at(sname, tx, ty)]
                if tid == cur_tid:
                    cur_cnt += 1
                else:
                    if cur_tid is not None:
                        tl += [cur_tid, cur_cnt]
                    cur_tid, cur_cnt = tid, 1
        tl += [cur_tid, cur_cnt]

        st = self._lod_surface_state(sname)
        revs = st.get("lod_revs", {})
        rv = revs.get((math.floor(cx / LOD_REGION), math.floor(cy / LOD_REGION)), 0)
        ep = [0] * cells
        ef = [0] * cells
        if (cx, cy) in st.get("generated", ()):
            ents = st.get("entities", {})
            keys = st.get("by_chunk", {}).get((cx, cy), ())
            prios = [0.0] * cells
            covs = [0.0] * cells
            for k in keys:
                e = ents.get(k)
                if e is None:
                    continue
                meta = self._lod_proto_meta(e.name)
                if meta is None:
                    continue
                pid, hw, hh, _area, glow, cat, prio = meta
                bx1, by1, bx2, by2 = e.x - hw, e.y - hh, e.x + hw, e.y + hh
                i1 = max(0, math.floor((bx1 - x0) / res))
                i2 = min(n - 1, math.floor((bx2 - x0 - 0.001) / res))
                j1 = max(0, math.floor((by1 - y0) / res))
                j2 = min(n - 1, math.floor((by2 - y0 - 0.001) / res))
                for j in range(j1, j2 + 1):
                    cy0 = y0 + j * res
                    oy = max(0.0, min(by2, cy0 + res) - max(by1, cy0))
                    for i in range(i1, i2 + 1):
                        cx0 = x0 + i * res
                        ox = max(0.0, min(bx2, cx0 + res) - max(bx1, cx0))
                        idx = j * n + i
                        covs[idx] += ox * oy if ox * oy > 0 else 0.25
                        if prio > prios[idx] or (prio == prios[idx] and (ep[idx] == 0 or pid < ep[idx])):
                            prios[idx] = prio
                            ep[idx] = pid
                            ef[idx] = glow * 16 + cat * 64
            cell_area = res * res
            for idx in range(cells):
                if ep[idx] != 0:
                    dens = max(1, min(15, math.floor(min(1.0, covs[idx] / cell_area) * 14 + 1)))
                    ef[idx] += dens
        else:
            for cy_i in range(n):
                wy = y0 + cy_i * res + res * 0.5
                for cx_i in range(n):
                    wx = x0 + cx_i * res + res * 0.5
                    pick = self._lod_procedural_cell(sname, wx, wy, cx, cy, res)
                    if pick is not None:
                        pname, dens = pick
                        meta = self._lod_proto_meta(pname)
                        if meta is not None:
                            idx = cy_i * n + cx_i
                            ep[idx] = meta[0]
                            ef[idx] = max(1, min(15, dens)) + meta[4] * 16 + meta[5] * 64

        el, cur_pid, cur_fl, cur_cnt = [], None, None, 0
        for idx in range(cells):
            pid, fl = ep[idx], ef[idx]
            if pid == cur_pid and fl == cur_fl:
                cur_cnt += 1
            else:
                if cur_pid is not None:
                    el += [cur_pid, cur_fl, cur_cnt]
                cur_pid, cur_fl, cur_cnt = pid, fl, 1
        el += [cur_pid, cur_fl, cur_cnt]
        msg = {"t": "lod", "si": si, "cx": cx, "cy": cy, "res": res, "rv": rv, "tl": tl, "el": el}
        if sname == "nauvis":
            pol = int(4000 / (1 + cx * cx + cy * cy))
            if pol > 0:
                msg["pol"] = pol
        self.send_now(msg)

    def tick_lod(self):
        si = self.lod_si or self.surface_index()
        for _ in range(LOD_CHUNKS_PER_TICK):
            if not self.lod_queue or len(self.outbox) >= MAX_BACKLOG:
                break
            cx, cy = self.lod_queue.pop(0)
            self.send_lod_chunk(si, cx, cy, self.lod_res)

    # --- trains -----------------------------------------------------------------------------

    def mover_entity(self, unit):
        """A train carriage or the parked car as an Entity where it is now, or None."""
        for m in self.movers:
            if m["unit"] == unit and m["kind"] in ("train", "parked", "spider"):
                x, y, _ = self.mover_state(m)
                return Entity(unit, m["name"], x, y, 4)
        return None

    def train_info(self):
        tr = self.train
        current = tr["records"][tr["current"] - 1] if 0 < tr["current"] <= len(tr["records"]) else {}
        front = self.mover_entity(TRAIN_UNITS[0])
        stops = sorted({e.extra.get("n", "") for e in self.entities.values() if e.type == "train-stop"} - {""})
        info = {"id": tr["id"], "state": "manual_control" if tr["manual"] else "on_the_path", "manual": 1 if tr["manual"] else 0,
                "station": "", "dest": current.get("station", ""), "name": "Mock train",
                "sched": {"current": tr["current"], "records": tr["records"], "group": "", "interrupts": tr.get("interrupts", [])},
                "cargo": [["iron-plate", 400]], "fluids": [], "fuel": [["coal", 20]], "stops": stops,
                "ints": sorted({i.get("name", "") for i in tr.get("interrupts", [])} | set(self.force_interrupts)),
                "speed": 0 if tr["manual"] else int(TRAIN_SPEED * 1000), "ctc": tr.get("ctc", 0)}
        # The schedule's stations no stop has (Factorio's red "No stops with this name exist."); no stop
        # of the mock's is ever disabled (no sd).
        missing = sorted({r["station"] for r in tr["records"] if isinstance(r.get("station"), str) and r["station"]} - set(stops))
        if missing:
            info["sx"] = missing
        if front is not None:
            info["pos"] = [fixed(front.x), fixed(front.y)]
            # S6: the tiles left to its stop (trains.lua: its LuaRailPath's; the mock has no rail paths,
            # so straight there). The mock's train never waits at a stop, so it never sends `wp` (S5).
            dest = next((e for e in self.entities.values() if e.type == "train-stop" and e.extra.get("n") == info["dest"]), None)
            if dest is not None and not tr["manual"]:
                info["dist"] = int(math.hypot(dest.x - front.x, dest.y - front.y))
        mock_vehicles.train_fields(self, info)
        return info

    def send_train_list(self):
        """The trains overview (`trl`): the mock's one train."""
        tr, info = self.train, self.train_info()
        front = self.mover_entity(TRAIN_UNITS[0])
        x, y = (fixed(front.x), fixed(front.y)) if front else (0, 0)
        route = [r["station"] for r in tr["records"] if r.get("station") and not r.get("temporary")]
        self.send_now({"t": "trl", "part": 1, "parts": 1, "l": [[tr["id"], info["state"], info["manual"], info["dest"], "",
                                                                 len(TRAIN_UNITS), TRAIN_UNITS[0], x, y, 1, info["speed"],
                                                                 [["iron-plate", 400]], [], info.get("dist", -1), route, len(route)]]})

    def send_station_list(self):
        """The overview's Stations tab (`tsl`): the mock's stops by name; the train heads for one."""
        dest = self.train_info()["dest"]
        names = {}
        for e in self.entities.values():
            if e.type == "train-stop":
                n = str(e.extra.get("n", "Stop"))
                names[n] = names.get(n, 0) + 1
        self.send_now({"t": "tsl", "part": 1, "parts": 1,
                       "l": [[1, n, c, 1 if n == dest else 0, -1, c, 0, 0] for n, c in sorted(names.items())]})

    def send_train_path(self, msg):
        """`tpath`: the mock train runs east-west on the rail at y = -48, from its front to the stop it heads for."""
        tr, info = self.train, self.train_info()
        stop = next((e for e in self.entities.values() if e.type == "train-stop" and e.extra.get("n") == info["dest"]), None)
        front = self.mover_entity(TRAIN_UNITS[0])
        if msg.get("id") not in (None, 0, tr["id"]):
            return
        if msg.get("u") and (stop is None or msg.get("u") != stop.unit):
            self.send_now({"t": "tpath", "id": 0, "u": int(msg.get("u")), "si": 1, "l": []})
            return
        path = [[tr["id"], fixed(front.x), fixed(-48.0), fixed(stop.x), fixed(-48.0)]] if front and stop and not tr["manual"] else []
        self.send_now({"t": "tpath", "id": int(msg.get("id") or 0), "u": int(msg.get("u") or 0), "si": 1, "l": path})

    # --- logistics --------------------------------------------------------------------------

    def send_char_logistics(self):
        cl = self.char_logistics
        requests = [[f[0], f[2], f[3]] for sec in cl["sec"] if sec["on"] for f in sec["f"]]
        self.send_reliable({"t": "clog", "on": cl["on"], "trash": cl["trash"], "l": requests, "sec": mock_space.counted(cl["sec"]),
                            "lgs": cl["lgs"]})

    def char_section(self, msg):
        """set_section with u = 0: the character's own sections (logistics.lua's set_char_section)."""
        secs = self.char_logistics["sec"]
        msg = mock_space.as_list(secs, msg)
        i = int(msg.get("i", 0))
        if msg.get("del") == 1:
            if 1 <= i <= len(secs):
                secs.pop(i - 1)
        else:
            if i == 0:
                g = msg.get("g") if isinstance(msg.get("g"), str) else ""
                secs.append({"i": 0, "g": g, "on": 1, "m": 1, "man": 1, "f": []})
                if g and g not in self.char_logistics["lgs"]:
                    self.char_logistics["lgs"].append(g)
                i = len(secs)
            if 1 <= i <= len(secs):
                sec = secs[i - 1]
                if isinstance(msg.get("f"), list):
                    def _clean_filter(f):
                        out = [str(f[0]), str(f[1] or "normal"), int(f[2]), int(f[3]), str(f[4]), int(f[5])]
                        if len(f) >= 7 and isinstance(f[6], str) and f[6] and f[6] != "=":
                            out.append(f[6])
                        return out
                    sec["f"] = [_clean_filter(f) for f in msg["f"] if isinstance(f, list) and len(f) >= 6 and f[0] in ITEM_PROTOS]
                if isinstance(msg.get("g"), str) and int(msg.get("i", 0)):
                    sec["g"] = msg["g"]
                    if msg["g"] and msg["g"] not in self.char_logistics["lgs"]:
                        self.char_logistics["lgs"].append(msg["g"])
                if msg.get("on") in (0, 1):
                    sec["on"] = msg["on"]
                if isinstance(msg.get("m"), (int, float)) and msg["m"] >= 0:
                    sec["m"] = msg["m"]
        for k, sec in enumerate(secs):
            sec["i"] = k + 1
        self.send_char_logistics()

    def network_summary(self, with_items):
        out = {"id": 1, "log": [3, 3], "con": [0, 0]}
        if with_items:
            contents = self.machine(self.storage_chest)["inv"]["chest"]
            out["items"] = sorted(([k, v] for k, v in contents.items() if v > 0), key=lambda r: (-r[1], r[0]))
        return out

    def chest_command(self, t, msg):
        sc = self.screen
        entity = self.entities.get(sc["unit"]) if sc and int(msg.get("u", 0)) == sc["unit"] else None
        lg = self.machine(entity).get("lg", {}) if entity else {}
        if t == "set_requests":
            if lg.get("mode") != "requester" or not isinstance(msg.get("l"), list):
                return self.refuse_any("That chest doesn't take requests")
            lg["requests"] = [[r[0], int(r[1]), int(r[2])] for r in msg["l"]
                              if isinstance(r, list) and len(r) >= 3 and r[0] in ITEM_PROTOS]
        else:
            if lg.get("mode") != "storage":
                return self.refuse_any("That isn't a storage chest")
            item = str(msg.get("item", ""))
            if item == "" or item in ITEM_PROTOS:
                lg["filter"] = item
                q = str(msg.get("q", "")) if item else ""
                if q and q != "normal":
                    lg["filter_q"] = q
                else:
                    lg.pop("filter_q", None)
        sc["due"] = self.tick

    def _send_robot_cargo(self):
        fx, fy, fr = self.focus
        r = min(BELT_ITEM_RADIUS, fr) if self.altc is not None else min(BELT_ITEM_RADIUS * 2, fr)
        flat = []
        # The shuttling robots carry plates on the way out (a to b) and come back empty.
        for m in self.movers:
            if m["kind"] == "shuttle" and ((self.tick + m["phase"]) % 240) < 120:
                x, y, _ = self.mover_state(m)
                if abs(x - fx) <= r and abs(y - fy) <= r:
                    flat += [m["unit"], IID["iron-plate"], 4]
        self.send_now({"t": "rc", "l": flat})

    def tick_logistics(self):
        p = self.player
        if self.tick % NETWORK_INTERVAL == 0:
            inside = self.roboport is not None and abs(p["x"] - self.roboport.x) <= LOGISTIC_REACH and abs(p["y"] - self.roboport.y) <= LOGISTIC_REACH
            self.send_now(dict(self.network_summary(False), t="ln") if inside else {"t": "ln", "id": 0})
        if self.tick % CARGO_INTERVAL == 0 and (not self.client.get("rb") or self.altc is not None or self.client.get("rci")):
            self._send_robot_cargo()

    def tick_robots(self):
        fx, fy, fr = self.focus
        snap = bool(self.client.pop("rb_snap", False))
        records = []
        robots_per_part = 120
        for m in self.movers:
            if m["name"] not in ("logistic-robot", "construction-robot") or m.get("dead_until", 0) > self.tick:
                continue
            x, y, _ = self.mover_state(m)
            if abs(x - fx) > fr or abs(y - fy) > fr or not self.view_seen(x, y):
                continue
            ax, ay, bx, by = m["ax"], m["ay"], m["bx"], m["by"]
            if ax == bx and ay == by:
                flags = 2 | 128 | (512 if snap else 0)
                tx, ty, nx, ny, ori_i = ax, ay, 0, 0, 0
            else:
                cycle = (self.tick + m["phase"]) % 240
                if cycle < 120:
                    tx, ty, nx, ny = bx, by, ax, ay
                    flags = 0 | 8 | 32 | (512 if snap else 0)
                else:
                    tx, ty, nx, ny = ax, ay, bx, by
                    flags = 0 | 32 | 64 | (512 if snap else 0)
                dx, dy = tx - x, ty - y
                ori_i = int(((math.atan2(dx, -dy) / (2 * math.pi)) % 1.0) * 1000 + 0.5) % 1000
            records += [
                m["unit"], EID[m["name"]], self.tick,
                fixed(x), fixed(y), fixed(tx), fixed(ty),
                0 if ax == bx and ay == by else fixed(nx),
                0 if ax == bx and ay == by else fixed(ny),
                ori_i, flags,
            ]
        nu = len(records) // 11
        parts = max(1, math.ceil(nu / robots_per_part))
        period = self.rate_period("rb", 20)
        for p_idx in range(parts):
            u_slice = records[p_idx * robots_per_part * 11:(p_idx + 1) * robots_per_part * 11]
            msg = {"t": "rb", "part": p_idx + 1, "parts": parts, "p": period, "sm": 1000, "u": u_slice}
            if snap and p_idx == 0:
                msg["snap"] = 1
            self.send_now(msg)

    def tick_trains(self):
        tr = self.train
        _, _, o = self.mover_state(next(m for m in self.movers if m["unit"] == TRAIN_UNITS[0]))
        east = o < 0.5
        if east != tr["east"] and tr["records"]:
            tr["east"], tr["current"] = east, tr["current"] % len(tr["records"]) + 1
        if self.tick % TRAIN_INTERVAL:
            return
        fx, fy, fr = self.focus
        near = False
        for unit in TRAIN_UNITS:
            e = self.mover_entity(unit)
            near = near or (abs(e.x - fx) <= fr and abs(e.y - fy) <= fr)
        info = self.train_info()
        speed = int(TRAIN_SPEED * 1000)
        cols = [0xEB1200, -1, -1][:len(TRAIN_UNITS)]
        self.send_now({"t": "tr", "l": [[tr["id"], info["state"], info["manual"], speed, 0, info["dest"], list(TRAIN_UNITS), cols]] if near else []})

    def train_command(self, t, msg):
        sc = self.screen
        entity = None
        if sc and int(msg.get("u", 0)) == sc["unit"]:
            entity = self.entities.get(sc["unit"]) or self.mover_entity(sc["unit"])
        kind = SCREEN_KINDS.get(entity.type) if entity else None
        if t == "set_stop":
            if kind != "stop":
                return self.refuse_any("That isn't a train stop")
            m = self.machine(entity)
            if isinstance(msg.get("name"), str) and msg["name"]:
                if msg.get("all") == 1:  # (trains.lua: the schedules follow then, and only then)
                    targets = [r for i in self.train.get("interrupts", []) for r in i.get("targets", [])]
                    for rec in self.train["records"] + targets:
                        if rec.get("station") == entity.extra["n"]:
                            rec["station"] = msg["name"]
                entity.extra["n"] = m["stop"]["name"] = msg["name"]
                if self.watched(entity):
                    self.send_reliable({"t": "upd", "e": entity.record()})
            if isinstance(msg.get("limit"), int):
                m["stop"]["limit"] = max(-1, msg["limit"])
            if isinstance(msg.get("pri"), int):
                m["stop"]["pri"] = max(0, min(255, msg["pri"]))
            if isinstance(msg.get("cb"), dict):
                m["stop"]["cb"].update({k: v for k, v in msg["cb"].items() if k != "wired"})
        elif kind != "train":
            return self.refuse_any("That isn't a train")
        elif t == "set_schedule":
            records = msg.get("records")
            if not (isinstance(records, list) and all(isinstance(r, dict) and (isinstance(r.get("station"), str) or "rail" in r)
                                                      for r in records)):
                return self.refuse_any("Can't set the schedule: bad records")
            # It goes on to the stop it was going to, wherever that is now (interrupts.lua, still_going_to).
            old, current = self.train["records"], self.train["current"]
            if 1 <= current <= len(old) and old[current - 1] in records and records[current - 1:current] != [old[current - 1]]:
                current = records.index(old[current - 1]) + 1
            self.train["records"] = records
            self.train["current"] = min(max(current, 1), max(len(records), 1))
        elif t == "train_go" and msg.get("keep") == 1:
            pass  # the stop it was going to anyway: set_schedule has seen to it
        elif t == "train_go":
            i = msg.get("i")
            if not (isinstance(i, int) and 1 <= i <= len(self.train["records"])):
                return self.refuse_any("Can't go there: no such record")
            self.train["current"] = i
        elif t == "train_mode":
            if "auto" in msg:
                self.train["manual"] = msg.get("auto") not in (1, True)
            if "ctc" in msg:
                self.train["ctc"] = 1 if msg.get("ctc") in (1, True) else 0
        elif t == "set_interrupts":
            ints = msg.get("interrupts")
            if not (isinstance(ints, list) and all(isinstance(i, dict) and isinstance(i.get("name", ""), str) for i in ints)):
                return self.refuse_any("Can't set the interrupts: bad interrupts")
            had = {i.get("name", ""): i for i in self.train.get("interrupts", [])}
            ints = [copy.deepcopy(self.force_interrupts[i.get("name", "")]) if i.get("name", "") not in had
                    and i.get("name", "") in self.force_interrupts else i for i in ints]
            for i in ints:
                if i.get("name", "") in had and i.get("name", "") in self.force_interrupts:
                    self.force_interrupts[i["name"]] = copy.deepcopy(i)
            self.train["interrupts"] = ints
        elif t == "rename_interrupt":
            old, new = msg.get("old"), msg.get("new")
            names = {i.get("name", "") for i in self.train.get("interrupts", [])} | set(self.force_interrupts)
            if not (isinstance(old, str) and isinstance(new, str)):
                return self.refuse_any("Rename which interrupt?")
            if new == "":
                return self.refuse_any("Interrupt name cannot be empty.")
            if len(new) > 200:
                return self.refuse_any("Interrupt name is too long.")
            if new != old and new in names:
                return self.refuse_any("Interrupt names must be unique.")
            for i in self.train.get("interrupts", []):
                if i.get("name") == old:
                    i["name"] = new
            if old in self.force_interrupts:
                self.force_interrupts[new] = self.force_interrupts.pop(old)
                self.force_interrupts[new]["name"] = new
        elif t == "train_temp":
            if not (isinstance(msg.get("station"), str) and msg["station"]) and not isinstance(msg.get("rail"), list):
                return self.refuse_any("Go where?")
            if "r" in msg:
                # A Ctrl+click on the map or the camera: a stop there, else the click itself as the rail
                # (the mock has no rails to look for: it never says "No rail nearby").
                stop = self.stop_near(msg["rail"], msg["r"])
                rec = {"station": stop} if stop else {"rail": msg["rail"]}
            else:
                rec = {"station": msg["station"]} if isinstance(msg.get("station"), str) and msg["station"] else {"rail": msg["rail"]}
            rec["temporary"] = True
            rec["wait_conditions"] = [{"type": "time", "compare_type": "and", "ticks": 300}]  # Factorio's 5 s
            at = min(self.train["current"] + 1, len(self.train["records"]) + 1)
            self.train["records"].insert(at - 1, rec)
            self.train["current"], self.train["manual"] = at, False
        elif t == "train_add_stop":
            name = msg.get("station") if isinstance(msg.get("station"), str) and msg["station"] else None
            if name is None and isinstance(msg.get("x"), int) and isinstance(msg.get("y"), int):
                name = self.stop_near([msg["x"], msg["y"]], msg.get("r", 512))
            if name:
                waits = msg.get("waits") if isinstance(msg.get("waits"), list) else []
                self.train["records"].append({"station": name, "wait_conditions": waits})
        elif t == "train_station":
            i, name = msg.get("i"), msg.get("station")
            if not (isinstance(i, int) and 1 <= i <= len(self.train["records"]) and isinstance(name, str) and name):
                return self.refuse_any("Can't change the station: no such record")
            rec = dict(self.train["records"][i - 1])
            rec.pop("rail", None)
            rec["station"] = name
            self.train["records"][i - 1] = rec
        elif t == "train_access":
            # The mock's pathfinder: every stop can be got to.
            self.send_now({"t": "tra", "u": sc["unit"], "l": []})
        sc["due"] = self.tick

    def stop_near(self, xy, r):
        """The name of the train stop within r (fixed) of [x, y] (fixed), or None."""
        best, best_d = None, None
        for e in self.entities.values():
            if e.type == "train-stop" and e.extra.get("n"):
                d = (e.x - xy[0] / 256) ** 2 + (e.y - xy[1] / 256) ** 2
                if d <= (r / 256) ** 2 and (best_d is None or d < best_d):
                    best, best_d = e.extra["n"], d
        return best

    def low_power_now(self):
        """One assembler runs short of power for 10 s out of every 20."""
        return (self.tick // 600) % 2 == 1

    def run(self, host, port):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind((host, port))
        self.sock.setblocking(False)
        if hasattr(socket, "SIO_UDP_CONNRESET"):
            # Windows reports "port unreachable" for an earlier send as an error on recvfrom.
            self.sock.ioctl(socket.SIO_UDP_CONNRESET, False)
        print(f"mock Factorio listening on {host}:{port} (drop rate {self.drop:.0%}). Start the client.")
        next_tick = time.perf_counter()
        paused_steps = 0
        while True:
            if self.paused:
                # Paused (/f3d-debug pause): the bridge still reads packets and the client still hears
                # from it twice a second, but the game stands still.
                self.receive()
                paused_steps += 1
                if paused_steps % 30 == 0 and self.client:
                    self.send_now({"t": "sky", "d": int(self.daytime() * 1000) % 1000, "n": int(darkness_at(self.daytime()) * 1000 + 0.5)})
                self.flush()  # the answers to commands meanwhile (resume)
                for addr in list(self.batches):
                    self.send_batch(addr)
                self.flush_mux()
            else:
                self.step()
                if self.hold is not None and (self.tick >= self.hold[1] or self.speed != 0.01):
                    self.release_hold()  # nobody let go of the screenshot's hold (console.lua's watchdog)
            next_tick += 1 / (TICKS_PER_SECOND * (1.0 if self.paused else self.speed))
            delay = next_tick - time.perf_counter()
            if delay > 0:
                time.sleep(delay)
            else:
                next_tick = time.perf_counter()


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=34200, help="port the client sends to (Factorio's --enable-lua-udp port)")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--mod-gfx", action="store_true",
                        help="send a graphics list pointing at the fixture mod's pictures (tools/mock_mod_gfx.py)")
    parser.add_argument("--drop", type=float, default=0.0, help="fraction of packets to lose, both ways")
    parser.add_argument("--day-length", type=int, default=25000, help="ticks per day; Factorio's is 25000 (about 7 minutes)")
    parser.add_argument("--gov-pressure", type=int, default=None, help="the bridge governor's pressure N: wb carries "
                        "gv [N, 9, min(N, 3), 0, 0, 0] for a client that reported h 1 (ups) in the last 5 seconds")
    parser.add_argument("--mux", action="store_true", help="answer a client that sent `mux` (server/relay.py) through its "
                        "mux socket, framed as docs/PROTOCOL.md says: one datagram a tick for all of them (default: "
                        "ignore `mux`, every client's datagrams go to its own port)")
    parser.add_argument("--start", default="-3,0.5", help="the character's starting position X,Y in tiles")
    parser.add_argument("--platform", action="store_true", help="start on the space platform (at --start when given)")
    parser.add_argument("--auto-launch", action="store_true", help="the rocket silo launches to the platform whenever "
                        "its rocket is ready (mock_space.py)")
    parser.add_argument("--first-rocket-wins", action="store_true", help="the game is won (`won`) when the first rocket "
                        "has gone, as in Factorio without Space Age")
    parser.add_argument("--goal", metavar="TEXT", help="a scenario's goal at the top left (`goal`), \\n for a new line")
    parser.add_argument("--new-world", action="store_true", help="the welcome has freeplay's first words (`intro`), as in "
                        "a world nobody has played")
    parser.add_argument("--item-showcase", action="store_true", help="every item that has a 3D model lying on the "
                        "ground in a grid west of the start (use --start=-20,8 to look at it)")
    parser.add_argument("--belt-field", metavar="COLSxROWS", help="a block of full belts east of the base (e.g. 40x30) "
                        "for watching thousands of items; use --start 32,0 to stand in it")
    parser.add_argument("--belts-off", type=int, default=0, metavar="COLS", help="the --belt-field's first COLS columns "
                        "empty, every other one switched off and on by the circuit network every 5 s")
    parser.add_argument("--belt-tiers", action="store_true", help="the --belt-field's columns yellow, red, blue and "
                        "green in blocks of four, for watching their surfaces (with --belts-off; items keep yellow speed)")
    parser.add_argument("--build-demo", action="store_true", help="concrete, hazard concrete, tile ghosts and a rail "
                        "south-west of the start, to look at tiles and the rail planner")
    parser.add_argument("--planet", choices=[p for p in PLANETS if p != "nauvis"], help="start on another planet's surface")
    parser.add_argument("--mortal", action="store_true", help="biters can kill the character (it respawns after 10 s)")
    parser.add_argument("--die-at", type=float, metavar="SECONDS", help="the character dies this long after the client "
                        "connects, to see the respawn screen")
    parser.add_argument("--busy", action="store_true", help="a 20,000-entity factory south of the base (assemblers, "
                        "inserters, belts, poles, 300 robots), for tools/net_cost.py")
    parser.add_argument("--robots", type=int, default=0, metavar="N", help="N logistic and construction robots "
                        "flying round the start (mock_server.build_robot_swarm), for measuring the client with many robots in view")
    parser.add_argument("--reach", type=float, help="the character's reach in tiles (default 10); a big one lets "
                        "tools/ui_reference/ours.py open any entity's screen without walking")
    parser.add_argument("--machine-gallery", action="store_true", help="every production machine whose window "
                        "tools/ui_reference compares, in rows south-west of the start (mock_machines.py; use --reach 200)")
    parser.add_argument("--armor", help="the armour the character wears instead of power armour MK2, or none (each "
                        "armour has its look: light-armor plain, heavy-armor and modular-armor level 2, power-armor level 3, "
                        "mech-armor the mech)")
    parser.add_argument("--fly", choices=["loop", "walk"], help="the character flies as in mech armour (me fl, fh): loop "
                        "takes off and lands every 10 s, walk flies while walking; use with --armor mech-armor")
    parser.add_argument("--other-armor", help="the armour the other player's character (walking round near the start) "
                        "wears instead of power armour, or none")
    parser.add_argument("--vehicles", action="store_true", help="a walking spidertron, a driving tank, working "
                        "construction robots, logistic and capture robots, a cargo pod going up and down and an infinity "
                        "cargo wagon on the train, in a field east of the start (mock_vehicle_showcase.py; look from about 30,16)")
    parser.add_argument("--creatures", action="store_true", help="Space Age's creatures west and south of the start: "
                        "walking pentapods with their feet, wrigglers, Gleba spawners (one dying and coming back), "
                        "demolishers crawling (mock_creature_showcase.py; look from about -45,28 and -45,95)")
    parser.add_argument("--enemies", action="store_true", help="Nauvis's biters, spitters and worms of every tier "
                        "attacking walls, others dying every 15 s, both spawners, north of the start "
                        "(mock_enemy_showcase.py; look from about 32,-62)")
    parser.add_argument("--logistics", action="store_true", help="splitters, loaders, belts of every tier, pumps, "
                        "a power switch, an accumulator, logistic chests with robots, lightning rods and signals, all "
                        "animating (mock_logistics.py; look from about 76,-26)")
    parser.add_argument("--turrets", action="store_true", help="every turret, a tank and a spidertron between the "
                        "start and the biter nest, aiming and firing (mock_turrets.py; look from about 70,45)")
    parser.add_argument("--wait", metavar="PLACE", help="the platform waits at Nauvis with PLACE next in its "
                        "schedule (and never leaves), for the travel panel's waiting state")
    parser.add_argument("--depart", metavar="PLACE", help="the platform is done at Nauvis and waits for its cargo "
                        "before leaving for PLACE (and never leaves): Factorio's waiting_for_departure")
    parser.add_argument("--travel", metavar="PLACE", help="the platform sets off for this place at the start "
                        "(a 30 s trip), for its journey in the map view and the platform panel")
    parser.add_argument("--mod-window", action="store_true", help="a mod's window and top button sent as mgui "
                        "(mod_gui.lua), its shortcut buttons and hotkeys as mshort, as a real player's mods would have")
    parser.add_argument("--beacon", action="store_true", help="a beacon with two speed modules north of the "
                        "starter assemblers, for the hover panel's effects")
    parser.add_argument("--alt-icons", action="store_true", help="a row north of the start for Alt-mode's modules and "
                        "science packs (K1, K2): an assembling machine 3 with four modules, a lab with seven packs and two "
                        "modules, an electric mining drill with three, a beacon with two (drawn while the mouse is on it)")
    parser.add_argument("--radar", action="append", metavar="X,Y", help="a working radar there with a row of "
                        "assemblers and belts across the edge of its coverage, for the 3D remote view (repeatable)")
    parser.add_argument("--guns", metavar="GUN,GUN,GUN", help="these guns with ammo in the character's gun slots, and "
                        "grenades and capsules in its inventory (mock_shots.py), e.g. shotgun,rocket-launcher,flamethrower")
    parser.add_argument("--deny", metavar="COMMAND,...", default="", help="commands the player's permission group doesn't "
                        "allow, e.g. build,mine: refused with msg pm")
    args = parser.parse_args()
    if args.reach:
        global REACH
        REACH = args.reach
    if args.armor:
        global ARMOR, FLY
        ARMOR = "" if args.armor == "none" else args.armor
    if args.fly:
        FLY = args.fly
    if args.other_armor:
        MOCK_PLAYERS[0][11] = "" if args.other_armor == "none" else args.other_armor
    for armor in (ARMOR, MOCK_PLAYERS[0][11]):
        if armor and armor not in IID:
            ITEM_PROTOS.append(armor)
            IID[armor] = len(ITEM_PROTOS)
    showcase = []
    if args.item_showcase:
        folder = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "client", "assets", "models", "items")
        showcase = sorted(f[:-4] for f in os.listdir(folder) if f.endswith(".glb"))
        for name in showcase:
            if name not in IID:
                ITEM_PROTOS.append(name)
                IID[name] = len(ITEM_PROTOS)
    start = tuple(float(v) for v in args.start.split(","))
    game = MockGame(args.seed, args.drop, args.day_length, start)
    game.build_starter_base()
    game.build_cliffs()
    game.gov_pressure = args.gov_pressure
    game.mux_on = args.mux
    game.denied = set(filter(None, args.deny.split(",")))
    game.mortal = args.mortal
    if args.mod_gfx:
        game.mod_gfx = mock_mod_gfx.Sender()
    if args.guns:
        mock_shots.arm(game, args.guns.split(","))
        for name in mock_shots.CAPSULES:
            game.player["inventory"][name] = 10
    if args.die_at is not None:
        game.die_after = int(args.die_at * 60)
    if showcase:
        game.lay_item_showcase(-25.0, 4.0, showcase)
    if args.build_demo:
        game.build_demo(*start)
    if args.belt_field:
        cols, rows = (int(v) for v in args.belt_field.lower().split("x"))
        game.build_belt_field(cols, rows, tiers=args.belt_tiers)
        game.wire_belts_off(args.belts_off)
    game.space.rocket_wins = args.first_rocket_wins
    game.intro = ["msg-intro"] if args.new_world else None
    game.goal = args.goal.replace("\\n", "\n") if args.goal else None
    if args.auto_launch:
        game.machine(game.space.silo)["auto"] = 1
    if args.busy:
        game.build_busy_base()
    if args.robots:
        game.build_robot_swarm(args.robots)
    if args.travel:
        game.platform["sched"], game.platform["pa"] = {"c": 1, "l": [args.travel]}, 0
    if args.wait or args.depart:
        # Waiting at its stop (H7): the schedule's current record is where it is and the next one
        # elsewhere; or done there, the current record the next stop, held for cargo on its way.
        game.platform["sched"] = {"c": 2 if args.depart else 1, "l": [game.platform["loc"], args.depart or args.wait]}
        game.platform["pa"], game.platform["hold"] = 0, True
    if args.mod_window:
        global MOD_WINDOW
        MOD_WINDOW = True
    if args.beacon:
        unit = game._unit()
        game.add(Entity(unit, "beacon", 8.5, -6.5))
        game.beacon_slots[unit] = ["speed-module-3", "efficiency-module"]  # (`mst`: a different one each side)
    if args.alt_icons:
        game.build_alt_icons()
    for spot in args.radar or []:
        game.build_radar_outpost(*(float(v) for v in spot.split(",")))
    if args.machine_gallery:
        mock_machines.build_gallery(game, Entity)
        mock_vehicles.build_gallery(game, Entity)
    if args.turrets:
        mock_turrets.build_showcase(game, Entity)
    if args.vehicles:
        mock_vehicle_showcase.build_showcase(game)
    if args.creatures:
        mock_creature_showcase.build_showcase(game, Entity)
    if args.enemies:
        mock_enemy_showcase.build_showcase(game, Entity)
    if args.logistics:
        mock_logistics.build_showcase(game, Entity)
    if args.platform:
        # no client yet: nothing is sent; --start puts the character elsewhere on the deck
        game.switch_surface(PLATFORM_SURFACE, *(start if args.start != parser.get_default("start") else PLATFORM_START))
    elif args.planet:
        game.platform["loc"] = args.planet  # the platform waits above it, so plat_board goes up
        game.switch_surface(args.planet, 0.5, 0.5)
    try:
        game.run(args.host, args.port)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
