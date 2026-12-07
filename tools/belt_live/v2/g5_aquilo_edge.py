#!/usr/bin/env python3
"""Belt v2 G5 Experiment B2: Aquilo edge cases (exact temperature threshold,
non-aligned stop at frozen belt, middle belt cooling mid-stream, splitter
freeze/thaw 2-bit state, and zero-heating_energy belt entities).
"""
from __future__ import annotations

import argparse
import json
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import g5_server  # noqa: E402

SETUP_PAD = """
local s = surface_of("aquilo", 3)
clear_area(s, {{-30, -30}, {30, 30}})
local tiles = {}
for x = -25, 25 do
    for y = -20, 20 do
        tiles[#tiles + 1] = {name = "ice-platform", position = {x, y}}
    end
end
s.set_tiles(tiles)
"""


def run_edge_suite(data_dir: pathlib.Path | None = None, out_json: pathlib.Path | None = None) -> dict:
    results: dict = {}
    with g5_server.G5Server(data_dir=data_dir) as s:
        s.lua(SETUP_PAD)

        # 1. Zero-heating_energy belt types placed unheated on Aquilo
        zero_he = s.lua_json("""
            local s = game.get_surface("aquilo")
            local ld = s.create_entity{name="loader-1x1", position={0.5, 0.5}, direction=DIR.e, type="output", force=game.forces.player}
            local ls = s.create_entity{name="lane-splitter", position={2.5, 0.5}, direction=DIR.e, force=game.forces.player}
            local lb = s.create_entity{name="linked-belt", position={4.5, 0.5}, direction=DIR.e, force=game.forces.player}
            local tb = s.create_entity{name="transport-belt", position={6.5, 0.5}, direction=DIR.e, force=game.forces.player}
            return {
                loader_1x1 = {frozen = ld.frozen, status = STATUS_NAMES[ld.status] or ld.status},
                lane_splitter = {frozen = ls.frozen, status = ls.status},
                linked_belt = {frozen = lb.frozen, status = lb.status},
                transport_belt = {frozen = tb.frozen, status = STATUS_NAMES[tb.status] or tb.status},
            }
        """)
        results["zero_heating_entities"] = zero_he

        # 2. Exact steady-state temperature threshold check:
        # Hold heat-interface at 29.0, 30.0, 30.5, 31.0 for 120 ticks each (pipe directly adjacent to belt)
        thresh_steady = []
        for target_t in (29.0, 30.0, 30.5, 31.0, 32.0):
            s.lua(SETUP_PAD)
            s.lua(f"""
                local s = game.get_surface("aquilo")
                E.b = s.create_entity{{name="transport-belt", position={{0.5, 0.5}}, direction=DIR.e, force=game.forces.player}}
                E.hp = s.create_entity{{name="heat-pipe", position={{0.5, 1.5}}, force=game.forces.player}}
                E.hi = s.create_entity{{name="heat-interface", position={{0.5, 2.5}}, force=game.forces.player}}
                E.hi.temperature = {target_t}
                E.hp.temperature = {target_t}
            """)
            # Run 120 ticks
            s.lua("game.speed = 40")
            t_target = s.lua_json("return game.tick") + 120
            while s.lua_json("return game.tick") < t_target:
                pass
            s.lua("game.speed = 1")
            snap = s.lua_json("return {target=" + str(target_t) + ", frozen=E.b.frozen, pipe_temp=E.hp.temperature, hi_temp=E.hi.temperature}")
            thresh_steady.append(snap)
        results["steady_temp_check"] = thresh_steady

        # 3. Non-multiple-of-8 position approaching frozen belt + middle belt cooling down while carrying item
        s.lua(SETUP_PAD)
        t_mid = s.lua_json("""
            local s = game.get_surface("aquilo")
            -- 6-belt line x=0.5..5.5 at y=0.5 going East
            local belts = {}
            for i = 0, 5 do
                belts[#belts + 1] = s.create_entity{name="transport-belt", position={i + 0.5, 0.5}, direction=DIR.e, force=game.forces.player}
            end
            -- Heat b1..b2 from y=1.5 (reaches x=0..2 -> b1, b2, b3!) and b5..b6 from x=4..5?
            -- Wait: to isolate b4 (x=3.5), put heat pipes ONLY at (0.5, 1.5), (1.5, 1.5) -> heats b1..b3 (up to x=2.5)!
            -- And (5.5, 1.5) -> heats b5, b6 (x=4.5, 5.5)! Leave b4 (x=3.5) unheated!
            local hi1 = s.create_entity{name="heat-interface", position={0.5, 2.5}, force=game.forces.player}
            hi1.temperature = 100
            s.create_entity{name="heat-pipe", position={0.5, 1.5}, force=game.forces.player}
            s.create_entity{name="heat-pipe", position={1.5, 1.5}, force=game.forces.player}
            local hi2 = s.create_entity{name="heat-interface", position={5.5, 2.5}, force=game.forces.player}
            hi2.temperature = 100
            s.create_entity{name="heat-pipe", position={5.5, 1.5}, force=game.forces.player}

            -- Also put an isolated temporary pipe at (3.5, -0.5) at 31C so b4 starts thawed, then destroy it so b4 cools & freezes mid-run!
            E.tmp_hi = s.create_entity{name="heat-interface", position={3.5, -1.5}, force=game.forces.player}
            E.tmp_hi.temperature = 35
            E.tmp_hp = s.create_entity{name="heat-pipe", position={3.5, -0.5}, force=game.forces.player}
            E.tmp_hp.temperature = 35

            local now = game.tick
            at(now + 20, [[
                local s = game.get_surface("aquilo")
                -- b3 at x=2.5 (pos256 = 2/256 off multiple of 8: pos = 130/256)
                local b3 = s.find_entities_filtered{name="transport-belt", position={2.5, 0.5}}[1]
                -- b4 at x=3.5 (currently thawed, will freeze after tmp_hp destroyed!)
                local b4 = s.find_entities_filtered{name="transport-belt", position={3.5, 0.5}}[1]
                -- b5 at x=4.5 (stays heated)
                local b5 = s.find_entities_filtered{name="transport-belt", position={4.5, 0.5}}[1]
                b3.get_transport_line(1).insert_at(130 / 256, {name="iron-plate", count=1})
                b3.get_transport_line(2).insert_at(128 / 256, {name="iron-plate", count=1})
                b4.get_transport_line(1).insert_at(200 / 256, {name="copper-plate", count=1})
                b5.get_transport_line(1).insert_at(128 / 256, {name="steel-plate", count=1})
                -- Destroy temporary heat source for b4 so b4 freezes while b3 and b5 stay heated!
                E.tmp_hi.destroy()
                E.tmp_hp.destroy()
            ]])
            -- Also re-heat b3 at +20? No, b3 stays heated! Just wait for b4 to freeze and see b3's 130/256 item hit b4!
            return {t0 = now}
        """)
        rows_mid = s.record("g5_aq_mid_freeze.jsonl", 130, "aquilo", [[-1, -2], [7, 3]], speed=30)

        # 4. Splitter freeze/thaw + 2-bit state preservation:
        # Feed 1 item through left input of an east-facing splitter while heated -> note which output it takes (right by default).
        # Then freeze the splitter (destroy its heat pipe), try feeding 2nd item on heated left input (stops at input!),
        # then thaw the splitter -> verify 2nd item goes to LEFT output (meaning 2-bit state survived freeze->thaw!).
        s.lua(SETUP_PAD)
        t_sp = s.lua_json("""
            local s = game.get_surface("aquilo")
            -- Splitter at (3.5, 1.0) east-facing (occupies y=0..2 -> tiles (3.5, 0.5) and (3.5, 1.5))
            -- Inputs at (2.5, 0.5) and (2.5, 1.5); outputs at (4.5, 0.5) and (4.5, 1.5)
            local b_in = s.create_entity{name="transport-belt", position={2.5, 0.5}, direction=DIR.e, force=game.forces.player}
            local sp = s.create_entity{name="splitter", position={3.5, 1.0}, direction=DIR.e, force=game.forces.player}
            local b_out_l = s.create_entity{name="transport-belt", position={4.5, 0.5}, direction=DIR.e, force=game.forces.player}
            local b_out_r = s.create_entity{name="transport-belt", position={4.5, 1.5}, direction=DIR.e, force=game.forces.player}

            -- Heat b_in, b_out_l, b_out_r permanently? Wait: pipes at (2.5, -0.5) would touch (3.5, 0.5) diagonally!
            -- So keep b_in at (1.5, 0.5) -> (2.5, 0.5); actually heat b_in via (1.5, -0.5) and (1.5, 0.5) doesn't reach sp!
            -- Wait: if (2.5, 0.5) is heated from (1.5, 0.5)? No, distance 1 reaches (2.5, 0.5), NOT (3.5, 0.5)!
            -- Let's put b_in0 at (1.5, 0.5) -> b_in1 at (2.5, 0.5) -> sp at (3.5, 1.0) -> b_out at (4.5, 0.5)/(4.5, 1.5) -> b_out2 at (5.5, 0.5)/(5.5, 1.5)!
            -- Wait: if sp is heated from (3.5, 2.5), that touches sp's bottom tile (3.5, 1.5) AND diagonally touches (2.5, 1.5) and (4.5, 1.5), NOT (2.5, 0.5)!
            -- Actually, let's heat EVERYTHING first via (2.5, -0.5), (3.5, -0.5), (4.5, -0.5), send item #1 through sp,
            -- then destroy sp's pipe at (3.5, -0.5)? No, (2.5, -0.5) still touches (3.5, 0.5) diagonally!
            -- To isolate sp cleanly: put heat pipes ONLY at (1.5, -0.5), (1.5, 0.5)? No, (1.5, 0.5) is a belt.
            -- Put heat-pipe at (2.5, -0.5) -> heats (2.5, 0.5) AND (3.5, 0.5)! Put b_in at (2.5, 0.5)? Then (2.5, -0.5) touches sp!
            -- Solution: make b_in be an underground belt or just heat sp directly with a dedicated temp pipe at (3.5, 2.5),
            -- and heat b_in at (1.5, 0.5) -> b_in2 at (2.5, 0.5) (wait: (2.5, 0.5) needs heat without touching (3.5, 0.5): impossible since any pipe adjacent to (2.5, 0.5) is either at x=1.5 (doesn't reach x=3.5!), x=2.5 (touches x=3.5 diagonally!), or x=3.5!).
            -- YES! A pipe at (1.5, 1.5) or (1.5, -0.5) has Chebyshev distance 1 to (2.5, 0.5) AND Chebyshev distance 2 to (3.5, 0.5)!!
            local hi_in = s.create_entity{name="heat-interface", position={1.5, -1.5}, force=game.forces.player}
            hi_in.temperature = 100
            s.create_entity{name="heat-pipe", position={1.5, -0.5}, force=game.forces.player}

            -- Heat outputs at (4.5, 0.5) and (4.5, 1.5) from (5.5, -0.5) and (5.5, 2.5) (distance 2 from x=3.5!)
            local hi_out1 = s.create_entity{name="heat-interface", position={5.5, -1.5}, force=game.forces.player}
            hi_out1.temperature = 100
            s.create_entity{name="heat-pipe", position={5.5, -0.5}, force=game.forces.player}
            local hi_out2 = s.create_entity{name="heat-interface", position={5.5, 3.5}, force=game.forces.player}
            hi_out2.temperature = 100
            s.create_entity{name="heat-pipe", position={5.5, 2.5}, force=game.forces.player}

            -- Heat splitter initially via tmp pipe at (3.5, 2.5)
            E.sp_hi = s.create_entity{name="heat-interface", position={3.5, 3.5}, force=game.forces.player}
            E.sp_hi.temperature = 35
            E.sp_hp = s.create_entity{name="heat-pipe", position={3.5, 2.5}, force=game.forces.player}
            E.sp_hp.temperature = 35

            local now = game.tick
            -- t+20: send item #1 from b_in (2.5, 0.5) -> crosses warm splitter!
            at(now + 20, [[
                local b_in = game.get_surface("aquilo").find_entities_filtered{name="transport-belt", position={2.5, 0.5}}[1]
                b_in.get_transport_line(1).insert_at(0.5, {name="iron-plate", count=1})
            ]])
            -- t+60: remove sp heat so sp cools & freezes!
            at(now + 60, [[
                E.sp_hi.destroy()
                E.sp_hp.destroy()
            ]])
            -- t+120: send item #2 from b_in while splitter is frozen!
            at(now + 120, [[
                local b_in = game.get_surface("aquilo").find_entities_filtered{name="transport-belt", position={2.5, 0.5}}[1]
                b_in.get_transport_line(1).insert_at(0.5, {name="copper-plate", count=1})
            ]])
            -- t+180: re-heat splitter so it thaws -> watch which output item #2 takes!
            at(now + 180, [[
                local s = game.get_surface("aquilo")
                local hi = s.create_entity{name="heat-interface", position={3.5, 3.5}, force=game.forces.player}
                hi.temperature = 100
                s.create_entity{name="heat-pipe", position={3.5, 2.5}, force=game.forces.player}
            ]])
            return {t0 = now}
        """)
        rows_sp = s.record("g5_aq_splitter.jsonl", 260, "aquilo", [[1, -1], [6, 3]], speed=30)

        # 5. Gap preservation across heated -> frozen boundary
        s.lua(SETUP_PAD)
        s.lua("""
            local s = game.get_surface("aquilo")
            s.create_entity{name="transport-belt", position={2.5, 0.5}, direction=DIR.e, force=game.forces.player}
            s.create_entity{name="transport-belt", position={3.5, 0.5}, direction=DIR.e, force=game.forces.player}
            local hi = s.create_entity{name="heat-interface", position={1.5, -1.5}, force=game.forces.player}
            hi.temperature = 100
            s.create_entity{name="heat-pipe", position={1.5, -0.5}, force=game.forces.player}
            local now = game.tick
            at(now + 10, [[
                local s = game.get_surface("aquilo")
                local b3 = s.find_entities_filtered{name="transport-belt", position={2.5, 0.5}}[1]
                local b4 = s.find_entities_filtered{name="transport-belt", position={3.5, 0.5}}[1]
                b4.get_transport_line(1).insert_at(230 / 256, {name="copper-plate", count=1})
                b3.get_transport_line(1).insert_at(160 / 256, {name="iron-plate", count=1})
            ]])
        """)
        rows_gap = s.record("g5_aq_gap_freeze.jsonl", 45, "aquilo", [[1, -1], [5, 2]], speed=30)

    results["mid_freeze_and_unaligned_stop"] = analyze_mid_freeze(rows_mid)
    results["splitter_freeze_thaw"] = analyze_splitter(rows_sp)
    last_gap = [r for r in rows_gap if r.get("kind") == "tick"][-1]
    results["gap_across_frozen_boundary"] = [
        {"u": e["u"], "frozen": e["frozen"], "items": e["lines"][0]["items"]}
        for e in last_gap["ents"]
    ]

    if out_json:
        out_json.parent.mkdir(parents=True, exist_ok=True)
        out_json.write_text(json.dumps(results, indent=2), encoding="utf-8")
    return results


def analyze_mid_freeze(rows: list[dict]) -> dict:
    meta = [r for r in rows if r.get("kind") == "meta"][0]["entities"]
    pos_by_u = {m["unit_number"]: m["position"]["x"] for m in meta}
    tick_rows = [r for r in rows if r.get("kind") == "tick"]

    b4_freeze_tick = None
    tracks = {}
    for r in tick_rows:
        t = r["t"]
        for e in r["ents"]:
            x = pos_by_u[e["u"]]
            if abs(x - 3.5) < 0.1 and e["frozen"] and b4_freeze_tick is None and t > tick_rows[20]["t"]:
                b4_freeze_tick = t
            for l in e["lines"]:
                for it in l["items"]:
                    tracks.setdefault(it["uid"], []).append((t, it["name"], x, l["idx"], it["pos256"], e["frozen"]))

    out = {"b4_freeze_tick": b4_freeze_tick, "items": {}}
    for uid, hist in tracks.items():
        # Filter around b4_freeze_tick or where motion stops
        events = [hist[0]]
        for i in range(1, len(hist)):
            p, c = hist[i - 1], hist[i]
            moved = (c[2] != p[2] or c[4] != p[4])
            if not moved and (i == 1 or (hist[i - 1][2] != hist[i - 2][2] or hist[i - 1][4] != hist[i - 2][4])):
                events.append(("STOP_AT", c))
            elif b4_freeze_tick and abs(c[0] - b4_freeze_tick) <= 2:
                events.append(("NEAR_FREEZE", c))
        events.append(("LAST", hist[-1]))
        out["items"][str(uid)] = events
    return out


def analyze_splitter(rows: list[dict]) -> dict:
    meta = [r for r in rows if r.get("kind") == "meta"][0]["entities"]
    meta_by_u = {m["unit_number"]: m for m in meta}
    tick_rows = [r for r in rows if r.get("kind") == "tick"]

    sp_changes = []
    prev_fz = None
    tracks = {}
    for r in tick_rows:
        t = r["t"]
        for e in r["ents"]:
            m = meta_by_u[e["u"]]
            if m["name"] == "splitter":
                if e["frozen"] != prev_fz:
                    sp_changes.append((t, e["frozen"], e.get("status")))
                    prev_fz = e["frozen"]
            for l in e["lines"]:
                for it in l["items"]:
                    tracks.setdefault(it["uid"], []).append((t, it["name"], m["name"], m["position"], l["idx"], it["pos256"], e["frozen"]))

    item_paths = {}
    for uid, hist in tracks.items():
        pts = [hist[0]]
        for i in range(1, len(hist)):
            if hist[i][2] != hist[i - 1][2] or hist[i][3] != hist[i - 1][3]:
                pts.append(hist[i])
            elif (hist[i][5] == hist[i - 1][5]) != (i >= 2 and hist[i - 1][5] == hist[i - 2][5]):
                pts.append(hist[i])
        if pts[-1] != hist[-1]:
            pts.append(hist[-1])
        item_paths[str(uid)] = pts

    return {"splitter_frozen_transitions": sp_changes, "item_paths": item_paths}


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--data-dir", type=pathlib.Path, default=None)
    ap.add_argument("--out", type=pathlib.Path, default=None)
    args = ap.parse_args()
    out = args.out or (g5_server.default_data_dir().parent / "aquilo_edge_results.json")
    res = run_edge_suite(data_dir=args.data_dir, out_json=out)
    print(json.dumps(res, indent=2))


if __name__ == "__main__":
    main()
