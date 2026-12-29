#!/usr/bin/env python3
"""tools/weapon_fx_index.py on made-up prototypes shaped like Factorio's, and what client/data/weapon_fx.json holds.

    python tools/test_weapon_fx_index.py
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import weapon_fx_index as index  # noqa: E402

FAILS = []


def check(ok, what):
    if not ok:
        FAILS.append(what)
        print("FAIL:", what)


def picture(name):
    return {"filename": "__base__/graphics/%s.png" % name, "width": 32, "height": 24, "frame_count": 1}


def instant(kind, effects, **more):
    return dict({"type": kind, "action_delivery": {"type": "instant", "target_effects": effects}}, **more)


def made(name, **more):
    return dict({"type": "create-entity", "entity_name": name}, **more)


CAMERA = {"type": "camera-effect", "duration": 60, "ease_in_duration": 5, "ease_out_duration": 60, "strength": 6,
          "full_strength_max_distance": 200, "max_distance": 800}
BLOOD = {"type": "create-particle", "particle_name": "blood", "repeat_count": 3, "repeat_count_deviation": 2,
         "offsets": [[0, 0.5]], "offset_deviation": [[-0.5, -0.5], [0.5, 0.5]], "initial_height": 0.9,
         "initial_vertical_speed": 0.03, "speed_from_center": 0.05, "tail_length": 12, "tail_length_deviation": 25}
RAW = {
    "explosion": {
        "boom": {"animations": picture("boom")}, "each": {"animations": picture("each")},
        "ground": {"animations": picture("ground")}, "nuke": {"animations": picture("nuke")},
        "biter-die": {"animations": picture("empty"), "created_effect": instant("direct", [BLOOD])},
        "hurt": {"animations": picture("empty"), "created_effect": instant("direct", [
            made("fountain"), {"type": "create-trivial-smoke", "smoke_name": "dust", "repeat_count": 10}])},
        "puff": {"animations": picture("puff"), "rotate": True, "scale_initial": 0.1, "scale_in_duration": 10, "fade_out_duration": 30},
    },
    "corpse": {"small-scorchmark": {"ground_patch": picture("scorch"), "time_before_removed": 36000}},
    "projectile": {
        # Several actions, as the grenade has: the list was skipped whole.
        "grenade": {"action": [instant("direct", [made("boom"), made("small-scorchmark")]),
                               instant("area", [made("each")], radius=6.5)]},
        "bomb": {"action": instant("direct", [made("ground", check_buildability=True), made("nuke"), CAMERA, {
            "type": "nested-result", "action": {"type": "area", "target_entities": False, "repeat_count": 1000, "radius": 8, "action_delivery": {
                "type": "projectile", "projectile": "unseen", "starting_speed": 0.325, "starting_speed_deviation": 0.075}}}])},
        "unseen": {"action": instant("direct", [{"type": "create-explosion", "entity_name": "puff", "max_movement_distance": 19}])},
    },
    "optimized-particle": {"blood": {"life_time": 180, "movement_modifier_when_on_ground": 0,
                                     "pictures": {"sheet": dict(picture("blood"), frame_count=12, line_length=12, variation_count=7)}}},
    "particle-source": {"fountain": {"particle": "blood", "time_to_live": 10, "height": 0.3, "horizontal_speed": 0.07, "vertical_speed": 0.02}},
    "trivial-smoke": {"dust": {"animation": picture("dust")}},
    "tree": {"tree": {"colors": [{"r": 100, "g": 200, "b": 50}, {"r": 200, "g": 200, "b": 50}], "variations": [{"leaf_generation": dict(BLOOD), "leaves_when_destroyed": 35}]}},
}


def main():
    out = index.build(RAW)
    names = [n for n, _ in out["pr"]["grenade"]["hit"]]
    check(names == ["boom", "small-scorchmark"], "a grenade's effects where it lands, not at each thing it hits: %s" % names)
    check(out["sc"]["small-scorchmark"]["life"] == 36000, "a mark lies as long as its prototype says")
    check(out["cam"] == {"nuke": [6, 60, 5, 60, 0, 200, 800]}, "the camera effect goes with the explosion beside it: %s" % out["cam"])
    check(out["bits"]["biter-die"]["ex"][0][:3] == ["blood", 3, 2], "a biter's blood: %s" % out["bits"].get("biter-die"))
    check(out["bits"]["biter-die"]["ex"][0][16:] == [12, 25, 1.0], "and its streak, as wide as the docs' default: %s" % out["bits"]["biter-die"]["ex"][0][16:])
    check(len(out["bits"]["hurt"]["ex"][0]) == 16, "a particle source's particles have none")
    check(out["bits"]["tree"]["die"][0][1] == 35, "a tree's leaves, as many as when destroyed")
    check(out["bits"]["tree"]["die"][0][15] == [0.588, 0.784, 0.196, 1.0], "in the middle of the tree's colours: %s" % out["bits"]["tree"]["die"][0][15])
    check(out["bits"]["hurt"]["ex"][0][:2] == ["blood", 10] and out["bits"]["hurt"]["ex"][0][14] == 10, "a hit's fountain of blood: a particle a tick")
    check(out["puff"]["hurt"][0][:2] == ["dust", 10], "the smoke an explosion makes beside its own")
    check(out["wv"]["nuke"] == [["puff", "ex", 1000, 8, 0.325, 0.075, 0, 19, 0, 1, 0, 0]], "a bomb's unseen projectiles: %s" % out["wv"])
    check(out["lk"]["puff"]["s0"] == 0.1 and out["lk"]["puff"]["fo"] == 30, "and how their puffs grow and fade")
    pt = out["pt"]["blood"]
    check(pt["n"] == 12 and pt["a"][0][3] == 84 and pt["life"] == 180 and pt["mg"] == 0, "a particle's sheet and life: %s" % pt)
    with open(index.OUT, encoding="utf-8") as f:
        data = json.load(f)
    for name in ("grenade", "cliff-explosives"):
        hit = [n for n, _ in data["pr"][name]["hit"]]
        check(any("scorchmark" in n for n in hit), "weapon_fx.json: %s leaves a mark: %s" % (name, hit))
    check("nuke-explosion" in data.get("cam", {}), "weapon_fx.json: the atomic bomb has its camera effect")
    check(sum(r[2] * r[9] for r in data.get("wv", {}).get("nuke-explosion", [])) == 5700, "weapon_fx.json: the bomb's wave, 5700 puffs")
    check(data["fi"]["fire-flame"].get("life") == [120, 150, 4, 1800, 10], "weapon_fx.json: how long a fire on the ground burns")
    check(data.get("sk") and data.get("sb"), "weapon_fx.json: the stickers' part is there still")
    for name in ("medium-biter-die", "assembling-machine-1-explosion", "enemy-damaged-explosion"):
        check(data.get("bits", {}).get(name, {}).get("ex"), "weapon_fx.json: %s throws bits about" % name)
    check(all(len(r) == 19 for r in data["bits"]["big-biter-die"]["ex"] if "blood" in r[0]), "weapon_fx.json: a big biter's blood has its streaks")
    print("test_weapon_fx_index: %s" % ("PASS" if not FAILS else "%d failures" % len(FAILS)))
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
