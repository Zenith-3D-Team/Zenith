#!/usr/bin/env python3
"""Belt v2 G5 Experiment B: Frozen belts & heating/thawing on Aquilo in Factorio 2.1 Space Age.

Measures per-tick freezing, partial-line freezing, undergrounds, splitters,
exact temperature thresholds, restart behavior, and Lua events/API state.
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


SETUP_AQUILO_PAD = """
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


def run_aquilo_suite(data_dir: pathlib.Path | None = None, out_json: pathlib.Path | None = None) -> dict:
    results: dict = {}
    with g5_server.G5Server(data_dir=data_dir) as s:
        mods = s.lua_json("return script.active_mods")
        assert "space-age" in mods, f"space-age not active: {mods}"

        # 1. Prototype heating_energy audit for all belt-like entities
        belt_protos = s.lua_json("""
            local types = {"transport-belt", "underground-belt", "splitter", "loader", "loader-1x1", "linked-belt", "lane-splitter"}
            local out = {}
            for name, p in pairs(prototypes.entity) do
                for _, tp in ipairs(types) do
                    if p.type == tp then
                        local ok_he, he = pcall(function() return p.heating_energy end)
                        out[#out + 1] = {
                            name = name,
                            type = p.type,
                            heating_energy_j_per_tick = ok_he and he or nil,
                            heating_energy_kw = (ok_he and he) and (he * 60 / 1000) or nil,
                        }
                        break
                    end
                end
            end
            table.sort(out, function(a, b) return a.name < b.name end)
            return out
        """)
        results["belt_heating_prototypes"] = belt_protos

        # 2. Freeze & Thaw temperature threshold + exact tick of item stop & restart
        # Place 1 belt + 1 heat-pipe adjacent + 1 heat-interface.
        # First keep heat-interface at 15C (belt starts frozen), then raise heat-interface slowly (16..40C)
        # to observe exact thaw temperature & tick; then drop heat-interface to 15C and destroy it so the
        # heat-pipe cools naturally by the belt's heating_energy until the belt re-freezes!
        s.lua(SETUP_AQUILO_PAD)
        t_thresh = s.lua_json("""
            local s = game.get_surface("aquilo")
            local b1 = s.create_entity{name="transport-belt", position={0.5, 0.5}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
            local b2 = s.create_entity{name="transport-belt", position={1.5, 0.5}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
            -- Loop or long run? Make an 8-belt straight run with heat pipes under all 8 so we can see items move when thawed!
            local belts = {b1, b2}
            for i = 2, 7 do
                belts[#belts + 1] = s.create_entity{name="transport-belt", position={i + 0.5, 0.5}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
            end
            local pipes = {}
            for i = 0, 7 do
                pipes[#pipes + 1] = s.create_entity{name="heat-pipe", position={i + 0.5, 1.5}, force=game.forces.player, create_build_effect_smoke=false}
            end
            local hi = s.create_entity{name="heat-interface", position={0.5, 2.5}, force=game.forces.player, create_build_effect_smoke=false}
            hi.temperature = 25
            E.hi = hi
            E.pipe = pipes[1]
            E.b1 = belts[1]
            -- Put 1 item on b1
            belts[1].get_transport_line(1).insert_at(0.9, {name="iron-plate", count=1})
            -- Schedule temperature ramp: 25 -> 28 -> 30 -> 31 -> 32 -> 35 -> 50 -> destroy hi to watch cool-down!
            local now = game.tick
            at(now + 10, "E.hi.temperature = 29")
            at(now + 20, "E.hi.temperature = 30")
            at(now + 30, "E.hi.temperature = 31")
            at(now + 40, "E.hi.temperature = 35")
            -- After thawing and running a bit, set hi to 32 then destroy hi at +70 so pipes cool down naturally!
            at(now + 55, "E.hi.temperature = 31")
            at(now + 65, "E.hi.destroy()")
            set_spy(true)
            return {t0 = now, init_frozen = b1.frozen, init_pipe_temp = pipes[1].temperature}
        """)
        rows_thresh = s.record(
            "g5_aq_thresh.jsonl",
            220,
            "aquilo",
            [[-1, -1], [10, 4]],
            speed=30,
            opts={"extra_types": ["heat-pipe", "heat-interface"]},
        )
        s.lua("set_spy(false)")

        # 3. Partial-line freezing: 10-belt straight line going East (b1..b10), all items flowing East.
        # Test 3a: Middle belt b5 UNHEATED (frozen=true), b1..b4 and b6..b10 HEATED (hi=100C)!
        # Note: heat pipe radius in Space Age is 1 tile (adjacent, including diagonals? Let's verify!).
        # Put heat pipes at y=1.5 ONLY for x=0..2 (heats b1..b3? check!) and x=6..9 (heats b7..b10) — wait:
        # if diagonal heats, x=3 at y=1.5 could touch x=4 at y=0.5! Leave a 2-tile gap around b5 (x=4.5, y=0.5)
        # or test heat pipe reach directly first!
        reach_check = s.lua_json("""
            local s = surface_of("aquilo", 3)
            clear_area(s, {{-30, -30}, {30, 30}})
            local tiles = {}
            for x = -25, 25 do for y = -20, 20 do tiles[#tiles+1] = {name="ice-platform", position={x, y}} end end
            s.set_tiles(tiles)
            local hi = s.create_entity{name="heat-interface", position={0.5, 0.5}, force=game.forces.player, create_build_effect_smoke=false}
            hi.temperature = 100
            local hp = s.create_entity{name="heat-pipe", position={1.5, 0.5}, force=game.forces.player, create_build_effect_smoke=false}
            -- Place belts around hp at offsets dx=1..3, dy=-2..2
            local placed = {}
            for dx = -2, 3 do
                for dy = -2, 2 do
                    local x, y = 1 + dx + 0.5, 0 + dy + 0.5
                    if not (dx == 0 and dy == 0) and not (dx == -1 and dy == 0) then
                        local b = s.create_entity{name="transport-belt", position={x, y}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
                        placed[#placed + 1] = {dx=dx, dy=dy, b=b}
                    end
                end
            end
            return {n = #placed}
        """)
        # Wait 5 ticks for heat to propagate and read frozen flags around hp
        rows_reach = s.record("g5_aq_reach.jsonl", 6, "aquilo", [[-2, -3], [6, 4]], speed=10, opts={"extra_types": ["heat-pipe"]})

        # Now Scene 3a: 10-belt line b[1..10] going East at y=0.5 (x=0.5..9.5).
        # Heat pipes ONLY at y=1.5 for x=0..2 (Wait: we'll see exact heat reach from rows_reach,
        # let's heat x=0..2 -> warms b1..b4? Wait: put heat pipes at y=2.5? No, if reach is 1 tile cardinal/diagonal,
        # let's make a 12-belt line b[1..12] and heat b[1..4] and b[8..12] so b[6] is strictly unheated, or check!)
        # Actually, let's place heat-pipes at y=1.5 for x=0..2 and x=7..11, leaving x=3..6 without pipes -> b5 & b6 guaranteed unheated!
        t_partial = s.lua_json("""
            local s = surface_of("aquilo", 3)
            clear_area(s, {{-30, -30}, {30, 30}})
            local tiles = {}
            for x = -25, 25 do for y = -20, 20 do tiles[#tiles+1] = {name="ice-platform", position={x, y}} end end
            s.set_tiles(tiles)

            local belts = {}
            for i = 0, 11 do
                belts[#belts + 1] = s.create_entity{name="transport-belt", position={i + 0.5, 0.5}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
            end
            -- Heat source A (left): pipes under x=0..2 (y=1.5) + hi at (-0.5, 1.5)
            local hi_a = s.create_entity{name="heat-interface", position={-0.5, 1.5}, force=game.forces.player, create_build_effect_smoke=false}
            hi_a.temperature = 100
            for x = 0, 2 do
                s.create_entity{name="heat-pipe", position={x + 0.5, 1.5}, force=game.forces.player, create_build_effect_smoke=false}
            end
            -- Heat source B (right): pipes under x=7..11 (y=1.5) + hi at (12.5, 1.5)
            local hi_b = s.create_entity{name="heat-interface", position={12.5, 1.5}, force=game.forces.player, create_build_effect_smoke=false}
            hi_b.temperature = 100
            for x = 7, 11 do
                s.create_entity{name="heat-pipe", position={x + 0.5, 1.5}, force=game.forces.player, create_build_effect_smoke=false}
            end
            -- Wait 5 ticks before inserting items? No, let's schedule item insertion at now + 5 after heat settles!
            local now = game.tick
            at(now + 5, [[
                local s = game.get_surface("aquilo")
                -- Insert 1 iron-plate on b[1], b[5] (frozen middle!), and b[9] (heated front!)
                local b1 = s.find_entities_filtered{name="transport-belt", position={0.5, 0.5}}[1]
                local b5 = s.find_entities_filtered{name="transport-belt", position={4.5, 0.5}}[1]
                local b9 = s.find_entities_filtered{name="transport-belt", position={8.5, 0.5}}[1]
                b1.get_transport_line(1).insert_at(0.5, {name="iron-plate", count=1})
                b5.get_transport_line(1).insert_at(0.5, {name="copper-plate", count=1})
                b9.get_transport_line(1).insert_at(0.5, {name="steel-plate", count=1})
            ]])
            -- At now + 180, bridge the gap with heat pipes so frozen middle thaws and watch restart!
            at(now + 180, [[
                local s = game.get_surface("aquilo")
                for x = 3, 6 do
                    s.create_entity{name="heat-pipe", position={x + 0.5, 1.5}, force=game.forces.player, create_build_effect_smoke=false}
                end
            ]])
            set_spy(true)
            return {t0 = now}
        """)
        rows_partial = s.record(
            "g5_aq_partial.jsonl",
            280,
            "aquilo",
            [[-1, -1], [13, 3]],
            speed=30,
            opts={"extra_types": ["heat-pipe"]},
        )
        s.lua("set_spy(false)")

        # 4. Underground belts & Splitters on Aquilo:
        # 4a: Underground input heated, output frozen (4-tile span)
        # 4b: Underground input frozen, output heated
        # 4c: Splitter heated on left half only vs unheated; frozen splitter between heated belts
        t_ug_sp = s.lua_json("""
            local s = surface_of("aquilo", 3)
            clear_area(s, {{-30, -30}, {30, 30}})
            local tiles = {}
            for x = -25, 25 do for y = -20, 20 do tiles[#tiles+1] = {name="ice-platform", position={x, y}} end end
            s.set_tiles(tiles)

            -- Row y=0.5: UG_A: b_in(0.5) -> ug_in(1.5, heated) ... ug_out(5.5, FROZEN) -> b_out(6.5, heated)
            local b_a_in = s.create_entity{name="transport-belt", position={0.5, 0.5}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
            local ug_a_in = s.create_entity{name="underground-belt", position={1.5, 0.5}, direction=DIR.e, type="input", force=game.forces.player, create_build_effect_smoke=false}
            local ug_a_out = s.create_entity{name="underground-belt", position={5.5, 0.5}, direction=DIR.e, type="output", force=game.forces.player, create_build_effect_smoke=false}
            local b_a_out = s.create_entity{name="transport-belt", position={6.5, 0.5}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}

            local hi_a1 = s.create_entity{name="heat-interface", position={0.5, 2.5}, force=game.forces.player, create_build_effect_smoke=false}
            hi_a1.temperature = 100
            s.create_entity{name="heat-pipe", position={0.5, 1.5}, force=game.forces.player, create_build_effect_smoke=false}
            s.create_entity{name="heat-pipe", position={1.5, 1.5}, force=game.forces.player, create_build_effect_smoke=false}
            -- Heat b_a_out WITHOUT heating ug_a_out? Wait: heat pipe at (6.5, -0.5) would be diagonal to (5.5, 0.5)!
            -- Put heat pipe at (7.5, 0.5)? No, (7.5, 0.5) blocks belt output; put heat pipe at (6.5, -1.5)? Distance 2 won't reach.
            -- If diagonal reaches 1 tile, test (7.5, 1.5) -> wait: test reach first, or put a 2nd belt at (7.5, 0.5) heated from (7.5, 1.5).
            local b_a_out2 = s.create_entity{name="transport-belt", position={7.5, 0.5}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}

            -- Row y=5.5: UG_B: ug_b_in(1.5, FROZEN) ... ug_b_out(5.5, HEATED)
            local ug_b_in = s.create_entity{name="underground-belt", position={1.5, 5.5}, direction=DIR.e, type="input", force=game.forces.player, create_build_effect_smoke=false}
            local ug_b_out = s.create_entity{name="underground-belt", position={5.5, 5.5}, direction=DIR.e, type="output", force=game.forces.player, create_build_effect_smoke=false}
            local b_b_out = s.create_entity{name="transport-belt", position={6.5, 5.5}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
            local hi_b = s.create_entity{name="heat-interface", position={5.5, 7.5}, force=game.forces.player, create_build_effect_smoke=false}
            hi_b.temperature = 100
            s.create_entity{name="heat-pipe", position={5.5, 6.5}, force=game.forces.player, create_build_effect_smoke=false}
            s.create_entity{name="heat-pipe", position={6.5, 6.5}, force=game.forces.player, create_build_effect_smoke=false}

            -- Row y=10..11: Splitter at (4.0, 10.5) (occupies y=10..11, x=3.5..4.5 -> actually 1x2 North-South! Wait: direction=east splitter is 1 tile in x, 2 tiles in y!)
            -- With centre {4.0, 10.5}? No! Direction east splitter has box width=1 (x=3.5..4.5 -> x=4.0? Wait: 1 tile in x means centre x=4.5, y=11.0!)
            local b_sp_in = s.create_entity{name="transport-belt", position={3.5, 10.5}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
            local sp = s.create_entity{name="splitter", position={4.5, 11.0}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
            local b_sp_out = s.create_entity{name="transport-belt", position={5.5, 10.5}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
            -- Heat b_sp_in from (2.5, 10.5) & heat pipe at (2.5, 11.5), (3.5, 9.5)? Wait: (3.5, 9.5) is adjacent to sp's top half (4.5, 10.5) diagonally!
            -- Heat b_sp_in strictly from (2.5, 10.5) -> no, (2.5, 10.5) is 2 tiles from sp at (4.5, 10.5).
            local b_sp_in0 = s.create_entity{name="transport-belt", position={2.5, 10.5}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
            local hi_sp = s.create_entity{name="heat-interface", position={1.5, 10.5}, force=game.forces.player, create_build_effect_smoke=false}
            hi_sp.temperature = 100
            s.create_entity{name="heat-pipe", position={2.5, 11.5}, force=game.forces.player, create_build_effect_smoke=false}

            local now = game.tick
            at(now + 5, [[
                local s = game.get_surface("aquilo")
                -- Put items in ug_a_in, ug_b_in, and b_sp_in0
                local ug_a_in = s.find_entities_filtered{name="underground-belt", position={1.5, 0.5}}[1]
                local ug_b_in = s.find_entities_filtered{name="underground-belt", position={1.5, 5.5}}[1]
                local b_sp_in0 = s.find_entities_filtered{name="transport-belt", position={2.5, 10.5}}[1]
                ug_a_in.get_transport_line(1).insert_at(0.5, {name="iron-plate", count=1})
                ug_b_in.get_transport_line(1).insert_at(0.5, {name="copper-plate", count=1})
                b_sp_in0.get_transport_line(1).insert_at(0.5, {name="steel-plate", count=1})
            ]])
            -- At now + 120, heat sp only on bottom tile (4.5, 12.5) to test if one-half heating thaws whole splitter!
            at(now + 120, [[
                local s = game.get_surface("aquilo")
                local hi = s.create_entity{name="heat-interface", position={4.5, 13.5}, force=game.forces.player, create_build_effect_smoke=false}
                hi.temperature = 100
                s.create_entity{name="heat-pipe", position={4.5, 12.5}, force=game.forces.player, create_build_effect_smoke=false}
            ]])
            return {t0 = now}
        """)
        rows_ug_sp = s.record(
            "g5_aq_ug_sp.jsonl",
            170,
            "aquilo",
            [[-1, -2], [10, 15]],
            speed=30,
            opts={"extra_types": ["heat-pipe"]},
        )

    results["threshold_run"] = analyze_threshold(rows_thresh)
    results["heat_reach"] = analyze_reach(rows_reach)
    results["partial_line"] = analyze_partial(rows_partial)
    results["ug_and_splitter"] = analyze_ug_splitter(rows_ug_sp)

    if out_json:
        out_json.parent.mkdir(parents=True, exist_ok=True)
        out_json.write_text(json.dumps(results, indent=2), encoding="utf-8")
    return results


def analyze_threshold(rows: list[dict]) -> dict:
    tick_rows = [r for r in rows if r.get("kind") == "tick"]
    events = []
    transitions = []
    prev_frozen = None
    prev_pos = None
    item_moves = []
    for r in tick_rows:
        t = r["t"]
        if r.get("events"):
            events.extend(e for e in r["events"] if e.get("name") != "on_console_command")
        b1 = r["ents"][0]
        pipe = r["extra"][0] if r.get("extra") else {}
        hi = r["extra"][1] if r.get("extra") and len(r["extra"]) > 1 else {}
        # Find item across all belts in this row
        item = None
        for e in r["ents"]:
            for l in e["lines"]:
                if l["items"]:
                    item = (e["u"], l["items"][0]["pos256"])
        moved = (prev_pos is not None and item != prev_pos)
        if prev_frozen is None or b1["frozen"] != prev_frozen:
            transitions.append({
                "tick": t,
                "frozen": b1["frozen"],
                "status": b1.get("status"),
                "pipe_temp": pipe.get("temp"),
                "hi_temp": hi.get("temp") if hi.get("valid", True) else None,
                "item": item,
                "moved_on_this_tick": moved,
            })
        item_moves.append((t, b1["frozen"], pipe.get("temp"), item, moved))
        prev_frozen = b1["frozen"]
        prev_pos = item

    # Find first and last ticks of motion vs frozen flag
    move_ticks = [x for x in item_moves if x[4]]
    return {
        "transitions": transitions,
        "non_console_events": events,
        "first_move": move_ticks[0] if move_ticks else None,
        "last_move": move_ticks[-1] if move_ticks else None,
        "sample_around_transitions": [
            x for x in item_moves
            if any(abs(x[0] - tr["tick"]) <= 3 for tr in transitions)
        ],
    }


def analyze_reach(rows: list[dict]) -> list[dict]:
    last = [r for r in rows if r.get("kind") == "tick"][-1]
    out = []
    for e in last["ents"]:
        # heat-pipe was at (1.5, 0.5)
        out.append({
            "u": e["u"],
            "frozen": e["frozen"],
            "status": e["status"],
        })
    # Better: return counts of frozen vs unfrozen; exact positions are in meta!
    meta = [r for r in rows if r.get("kind") == "meta"][0]["entities"]
    pos_by_u = {m["unit_number"]: m["position"] for m in meta}
    grid = []
    for e in last["ents"]:
        p = pos_by_u[e["u"]]
        grid.append({"dx": round(p["x"] - 1.5), "dy": round(p["y"] - 0.5), "frozen": e["frozen"]})
    grid.sort(key=lambda g: (g["dy"], g["dx"]))
    return grid


def analyze_partial(rows: list[dict]) -> dict:
    meta = [r for r in rows if r.get("kind") == "meta"][0]["entities"]
    pos_by_u = {m["unit_number"]: m["position"]["x"] for m in meta}
    tick_rows = [r for r in rows if r.get("kind") == "tick"]
    events = []
    for r in tick_rows:
        if r.get("events"):
            events.extend(e for e in r["events"] if e.get("name") != "on_console_command")

    # Summarize initial belt state once items are placed (tick index 6), mid-run, before thaw, at thaw, and after thaw
    def snap(r):
        belts = []
        items = []
        for e in sorted(r["ents"], key=lambda x: pos_by_u[x["u"]]):
            x = pos_by_u[e["u"]]
            belts.append((x, e["frozen"], e.get("status"), e["lines"][0]["seg_len"]))
            for it in e["lines"][0]["items"]:
                items.append((it["uid"], it["name"], x, it["pos256"]))
        return {"tick": r["t"], "belts": belts, "items": items}

    # Find ticks where item positions or frozen flags change
    item_history = {}
    frozen_transitions = []
    prev_fz = None
    for r in tick_rows:
        t = r["t"]
        cur_fz = [(pos_by_u[e["u"]], e["frozen"]) for e in sorted(r["ents"], key=lambda x: pos_by_u[x["u"]])]
        if cur_fz != prev_fz:
            frozen_transitions.append({"tick": t, "frozen_map": cur_fz})
            prev_fz = cur_fz
        for e in r["ents"]:
            x = pos_by_u[e["u"]]
            for it in e["lines"][0]["items"]:
                item_history.setdefault(it["uid"], []).append((t, it["name"], x, it["pos256"], e["frozen"]))

    item_summaries = {}
    for uid, hist in item_history.items():
        # Summarize segments of motion vs standstill
        moves = []
        for i in range(1, len(hist)):
            pt, _, px, ppos, pfz = hist[i - 1]
            ct, nm, cx, cpos, cfz = hist[i]
            moved = (cx != px or cpos != ppos)
            moves.append((ct, cx, cpos, cfz, moved))
        moving_ticks = [m for m in moves if m[4]]
        stopped_ticks = [m for m in moves if not m[4]]
        item_summaries[str(uid)] = {
            "name": hist[0][1],
            "first": hist[0],
            "last": hist[-1],
            "moving_count": len(moving_ticks),
            "stopped_count": len(stopped_ticks),
            "first_move": moving_ticks[0] if moving_ticks else None,
            "first_stop": stopped_ticks[0] if stopped_ticks else None,
            "resume_after_stop": next((m for m in moving_ticks if stopped_ticks and m[0] > stopped_ticks[0][0]), None),
        }

    return {
        "frozen_transitions": frozen_transitions,
        "item_summaries": item_summaries,
        "non_console_events": events,
        "snap_tick_10": snap(tick_rows[10]) if len(tick_rows) > 10 else None,
    }


def analyze_ug_splitter(rows: list[dict]) -> dict:
    meta = [r for r in rows if r.get("kind") == "meta"][0]["entities"]
    meta_by_u = {m["unit_number"]: m for m in meta}
    tick_rows = [r for r in rows if r.get("kind") == "tick"]

    item_tracks = {}
    ent_frozen_changes = []
    prev_fz = {}
    for r in tick_rows:
        t = r["t"]
        for e in r["ents"]:
            u = e["u"]
            if prev_fz.get(u) != e["frozen"]:
                m = meta_by_u[u]
                ent_frozen_changes.append({
                    "tick": t,
                    "u": u,
                    "name": m["name"],
                    "pos": m["position"],
                    "frozen": e["frozen"],
                    "status": e.get("status"),
                })
                prev_fz[u] = e["frozen"]
            for l in e["lines"]:
                for it in l["items"]:
                    item_tracks.setdefault(it["uid"], []).append({
                        "tick": t,
                        "name": it["name"],
                        "u": u,
                        "ent": meta_by_u[u]["name"],
                        "ent_pos": meta_by_u[u]["position"],
                        "line": l["idx"],
                        "pos256": it["pos256"],
                        "frozen": e["frozen"],
                    })

    summary = {}
    for uid, hist in item_tracks.items():
        # Find where item changed entity or stopped or resumed
        key_points = [hist[0]]
        for i in range(1, len(hist)):
            p, c = hist[i - 1], hist[i]
            moved = (c["u"] != p["u"] or c["line"] != p["line"] or c["pos256"] != p["pos256"])
            p_moved = i >= 2 and (p["u"] != hist[i - 2]["u"] or p["line"] != hist[i - 2]["line"] or p["pos256"] != hist[i - 2]["pos256"])
            if c["u"] != p["u"] or c["line"] != p["line"] or moved != p_moved:
                key_points.append(c)
        if key_points[-1] != hist[-1]:
            key_points.append(hist[-1])
        summary[str(uid)] = key_points

    return {
        "ent_frozen_changes": ent_frozen_changes,
        "item_key_points": summary,
    }


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--data-dir", type=pathlib.Path, default=None)
    ap.add_argument("--out", type=pathlib.Path, default=None)
    args = ap.parse_args()
    out = args.out or (g5_server.default_data_dir().parent / "aquilo_results.json")
    res = run_aquilo_suite(data_dir=args.data_dir, out_json=out)
    print(json.dumps(res, indent=2))


if __name__ == "__main__":
    main()
