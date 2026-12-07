#!/usr/bin/env python3
"""Belt v2 G5 Experiment A: Spoilage on belts in Factorio 2.1 Space Age.

Measures per-tick spoilage behavior on Gleba (plus cross-surface checks on Nauvis
and Aquilo) using the published Lua API in tools/belt_live/v2/mod/belt-g5.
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


def run_spoilage_suite(data_dir: pathlib.Path | None = None, out_json: pathlib.Path | None = None) -> dict:
    results: dict = {}
    with g5_server.G5Server(data_dir=data_dir) as s:
        mods = s.lua_json("return script.active_mods")
        assert "space-age" in mods, f"space-age not active: {mods}"

        protos = s.lua_json("""
            local out = {}
            for name, p in pairs(prototypes.item) do
                local ok, ticks = pcall(function() return p.get_spoil_ticks() end)
                if ok and ticks and ticks > 0 then
                    local ok_sr, sr = pcall(function() return p.spoil_result and p.spoil_result.name end)
                    local ok_tr, tr = pcall(function() return p.spoil_to_trigger_result ~= nil end)
                    local q = {}
                    for qn, qp in pairs(prototypes.quality) do
                        local okq, qt = pcall(function() return p.get_spoil_ticks(qp) end)
                        if okq then q[qn] = qt end
                    end
                    out[#out + 1] = {
                        name = name,
                        ticks = ticks,
                        spoil_result = ok_sr and sr or nil,
                        has_trigger = ok_tr and tr or false,
                        stack_size = p.stack_size,
                        quality_ticks = q,
                    }
                end
            end
            table.sort(out, function(a, b) return a.name < b.name end)
            return out
        """)
        results["spoilable_prototypes"] = protos

        # Scene 1: Standing packed belt on Gleba covering all 10 spoil_result items,
        # stacked counts (1..4), and quality variants.
        t_setup = s.lua_json("""
            local s = surface_of("gleba", 3)
            clear_area(s, {{-30, -30}, {30, 30}})
            local b = {}
            for i = 0, 5 do
                b[#b + 1] = s.create_entity{
                    name = "transport-belt",
                    position = {i + 0.5, 0.5},
                    direction = DIR.e,
                    force = game.forces.player,
                    create_build_effect_smoke = false,
                }
            end
            local l1_front = b[6].get_transport_line(1)
            local l2_front = b[6].get_transport_line(2)
            local l1_mid = b[5].get_transport_line(1)
            local l2_mid = b[5].get_transport_line(2)
            local l1_back = b[4].get_transport_line(1)

            -- Pack tightly at multiples of 0.25 (64/256) from the front so nothing slides!
            local specs = {
                {line = l1_front, pos = 0.00, name = "yumako", count = 1, ticks_left = 15},
                {line = l1_front, pos = 0.25, name = "jellynut", count = 1, ticks_left = 18},
                {line = l1_front, pos = 0.50, name = "nutrients", count = 1, ticks_left = 21},
                {line = l1_front, pos = 0.75, name = "iron-plate", count = 1, ticks_left = nil},
                {line = l1_mid,   pos = 0.00, name = "yumako-mash", count = 1, ticks_left = 24},
                {line = l1_mid,   pos = 0.25, name = "bioflux", count = 1, ticks_left = 27},
                {line = l1_mid,   pos = 0.50, name = "jelly", count = 1, ticks_left = 30},
                {line = l1_mid,   pos = 0.75, name = "raw-fish", count = 1, ticks_left = 33},
                {line = l1_back,  pos = 0.00, name = "iron-bacteria", count = 1, ticks_left = 36},
                {line = l1_back,  pos = 0.25, name = "copper-bacteria", count = 3, ticks_left = 39},
                {line = l2_front, pos = 0.00, name = "yumako", count = 4, ticks_left = 20},
                {line = l2_front, pos = 0.25, name = "nutrients", count = 4, ticks_left = 25},
                {line = l2_front, pos = 0.50, name = "yumako", count = 1, quality = "uncommon", ticks_left = 28},
                {line = l2_front, pos = 0.75, name = "yumako", count = 1, quality = "legendary", ticks_left = 31},
                {line = l2_mid,   pos = 0.00, name = "agricultural-science-pack", count = 2, ticks_left = 34},
            }
            local now = game.tick
            local initial = {}
            for _, sp in ipairs(specs) do
                local stack_spec = {name = sp.name, count = 1}
                if sp.quality then stack_spec.quality = sp.quality end
                local ok = sp.line.insert_at(sp.pos, stack_spec)
                if not ok then error("insert_at failed for " .. sp.name) end
                -- Find the inserted item at sp.pos
                local matched = nil
                for _, it in ipairs(sp.line.get_detailed_contents()) do
                    if math.abs(it.position - sp.pos) < 0.01 and it.stack.name == sp.name then
                        matched = it
                        break
                    end
                end
                if not matched then error("could not find inserted item " .. sp.name) end
                if sp.count > 1 then
                    matched.stack.count = sp.count
                end
                if sp.ticks_left then
                    matched.stack.spoil_tick = now + sp.ticks_left
                end
                initial[#initial + 1] = {
                    uid = matched.unique_id,
                    name = matched.stack.name,
                    count = matched.stack.count,
                    quality = matched.stack.quality.name,
                    pos256 = math.floor(matched.position * 256 + 0.5),
                    spoil_tick = sp.ticks_left and matched.stack.spoil_tick or nil,
                    spoil_percent = sp.ticks_left and matched.stack.spoil_percent or nil,
                }
            end
            set_spy(true)
            return {t0 = now, initial = initial}
        """)
        rows_standing = s.record("g5_spoil_standing.jsonl", 50, "gleba", [[-5, -5], [10, 5]], speed=20)
        s.lua("set_spy(false)")

        # Scene 2: Moving belts (yellow=8/256, red=16/256, blue=24/256, turbo=32/256)
        # with stacked & unstacked items + iron-plate reference on lane 2.
        t_moving = s.lua_json("""
            local s = surface_of("gleba", 3)
            clear_area(s, {{-30, -30}, {40, 40}})
            local tiers = {
                {"transport-belt", 0.5},
                {"fast-transport-belt", 2.5},
                {"express-transport-belt", 4.5},
                {"turbo-transport-belt", 6.5},
            }
            local now = game.tick
            local initial = {}
            for ti, tinfo in ipairs(tiers) do
                local bname, y = tinfo[1], tinfo[2]
                local belts = {}
                for i = 0, 29 do
                    belts[#belts + 1] = s.create_entity{
                        name = bname, position = {i + 0.5, y},
                        direction = DIR.e, force = game.forces.player, create_build_effect_smoke = false,
                    }
                end
                local l1 = belts[2].get_transport_line(1)
                local l2 = belts[2].get_transport_line(2)
                l1.insert_at(0.10, {name = "yumako", count = 1})
                l1.insert_at(0.50, {name = "yumako-mash", count = 1})
                l2.insert_at(0.10, {name = "iron-plate", count = 1})
                l2.insert_at(0.50, {name = "iron-plate", count = 1})
                local items1 = l1.get_detailed_contents()
                items1[1].stack.spoil_tick = now + 15 + ti * 2
                items1[2].stack.count = 4
                items1[2].stack.spoil_tick = now + 22 + ti * 2
                local items2 = l2.get_detailed_contents()
                items2[2].stack.count = 4
                for _, it in ipairs(items1) do
                    initial[#initial + 1] = {
                        tier = bname, uid = it.unique_id, name = it.stack.name,
                        count = it.stack.count, spoil_tick = it.stack.spoil_tick,
                    }
                end
            end
            set_spy(true)
            return {t0 = now, initial = initial}
        """)
        rows_moving = s.record("g5_spoil_moving.jsonl", 45, "gleba", [[-2, -2], [35, 9]], speed=20)
        s.lua("set_spy(false)")

        # Scene 3: spoil_to_trigger_result items:
        # - pentapod-egg (count=1)
        # - pentapod-egg (count=4, stacked!)
        # - biter-egg (count=1)
        # - captive-biter-spawner (count=1)
        t_eggs = s.lua_json("""
            local s = surface_of("gleba", 3)
            clear_area(s, {{-30, -30}, {30, 30}})
            local belts = {}
            for i = 0, 12 do
                belts[#belts + 1] = s.create_entity{
                    name = "transport-belt", position = {i + 0.5, 0.5},
                    direction = DIR.e, force = game.forces.player, create_build_effect_smoke = false,
                }
            end
            local now = game.tick
            local l1 = belts[1].get_transport_line(1)
            local l2 = belts[1].get_transport_line(2)
            local l3 = belts[6].get_transport_line(1)
            l1.insert_at(0.10, {name = "pentapod-egg", count = 1})
            l1.insert_at(0.60, {name = "biter-egg", count = 1})
            l2.insert_at(0.10, {name = "pentapod-egg", count = 1})
            l3.insert_at(0.10, {name = "captive-biter-spawner", count = 1})

            for _, it in ipairs(l1.get_detailed_contents()) do
                if it.stack.name == "pentapod-egg" then
                    it.stack.spoil_tick = now + 15
                elseif it.stack.name == "biter-egg" then
                    it.stack.spoil_tick = now + 28
                end
            end
            local egg4 = l2.get_detailed_contents()[1]
            egg4.stack.count = 4
            egg4.stack.spoil_tick = now + 40

            local cap = l3.get_detailed_contents()[1]
            cap.stack.spoil_tick = now + 52

            set_spy(true)
            return {t0 = now}
        """)
        rows_eggs = s.record(
            "g5_spoil_eggs.jsonl",
            65,
            "gleba",
            [[-10, -10], [20, 10]],
            speed=20,
            opts={"track_units": True},
        )
        s.lua("set_spy(false)")

        # Scene 4: Quality natural spoil_percent -> spoil_tick verification across all 5 qualities
        quality_check = s.lua_json("""
            local s = surface_of("gleba", 2)
            clear_area(s, {{-10, -10}, {10, 10}})
            local b = s.create_entity{
                name = "transport-belt", position = {0.5, 0.5},
                direction = DIR.e, force = game.forces.player, create_build_effect_smoke = false,
            }
            local l = b.get_transport_line(1)
            local out = {}
            local now = game.tick
            for idx, qname in ipairs({"normal", "uncommon", "rare", "epic", "legendary"}) do
                l.clear()
                l.insert_at(0.5, {name = "yumako", count = 1, quality = qname, spoil_percent = 0.999})
                local it = l.get_detailed_contents()[1]
                local qticks = it.stack.prototype.get_spoil_ticks(it.stack.quality)
                out[#out + 1] = {
                    quality = qname,
                    tick = now,
                    qticks = qticks,
                    spoil_tick = it.stack.spoil_tick,
                    spoil_percent = it.stack.spoil_percent,
                    formula_tick = now + qticks * (1 - it.stack.spoil_percent),
                }
            end
            return out
        """)
        results["quality_formula"] = quality_check

        # Scene 5: Natural spoil_percent = 0.9995 tick-exact verification (no manual spoil_tick write!)
        t_nat = s.lua_json("""
            local s = surface_of("gleba", 2)
            clear_area(s, {{-10, -10}, {10, 10}})
            local b = s.create_entity{
                name = "transport-belt", position = {0.5, 0.5},
                direction = DIR.e, force = game.forces.player, create_build_effect_smoke = false,
            }
            local l = b.get_transport_line(1)
            -- iron-bacteria: 3600 ticks total; spoil_percent = 0.995 -> 18 ticks left!
            l.insert_at(0.25, {name = "iron-bacteria", count = 1, spoil_percent = 0.995})
            -- uncommon iron-bacteria: 4679 ticks total; spoil_percent = 0.995 -> ~23.395 ticks left!
            l.insert_at(0.75, {name = "iron-bacteria", count = 1, quality = "uncommon", spoil_percent = 0.995})
            local init = {}
            for _, it in ipairs(l.get_detailed_contents()) do
                init[#init + 1] = {
                    uid = it.unique_id,
                    quality = it.stack.quality.name,
                    spoil_tick = it.stack.spoil_tick,
                    spoil_percent = it.stack.spoil_percent,
                }
            end
            set_spy(true)
            return {t0 = game.tick, init = init}
        """)
        rows_nat = s.record("g5_spoil_natural.jsonl", 35, "gleba", [[-2, -2], [3, 3]], speed=20)
        s.lua("set_spy(false)")

        # Scene 6: Quality preservation + intra-tick order (spoilage vs belt movement)
        t_order = s.lua_json("""
            local s = surface_of("gleba", 2)
            clear_area(s, {{-10, -10}, {10, 10}})
            local b = s.create_entity{
                name = "transport-belt", position = {0.5, 0.5},
                direction = DIR.e, force = game.forces.player, create_build_effect_smoke = false,
            }
            local l1 = b.get_transport_line(1)
            local l2 = b.get_transport_line(2)
            local now = game.tick
            -- Lane 1: quality preservation test
            l1.insert_at(0.10, {name = "yumako", count = 1, quality = "legendary"})
            l1.insert_at(0.50, {name = "iron-bacteria", count = 1, quality = "uncommon"})
            for _, it in ipairs(l1.get_detailed_contents()) do
                it.stack.spoil_tick = now + 10
            end
            -- Lane 2: packed behind pentapod-egg (front iron-plate at 0, egg at 64, iron-plate at 128, iron-plate at 192)
            l2.insert_at(0.00, {name = "iron-plate", count = 1})
            l2.insert_at(0.25, {name = "pentapod-egg", count = 1})
            l2.insert_at(0.50, {name = "iron-plate", count = 1})
            l2.insert_at(0.75, {name = "iron-plate", count = 1})
            for _, it in ipairs(l2.get_detailed_contents()) do
                if it.stack.name == "pentapod-egg" then
                    it.stack.spoil_tick = now + 10
                end
            end
            return {t0 = now, spoil_tick = now + 10}
        """)
        rows_order = s.record("g5_spoil_order.jsonl", 18, "gleba", [[-2, -2], [3, 3]], speed=20)

        # Scene 7: Spoilage inside underground belt & splitter, plus Aquilo frozen belt spoilage
        t_ug = s.lua_json("""
            local s = surface_of("gleba", 3)
            clear_area(s, {{-20, -20}, {20, 20}})
            local ug_in = s.create_entity{name="underground-belt", position={1.5, 0.5}, direction=DIR.e, type="input", force=game.forces.player, create_build_effect_smoke=false}
            local ug_out = s.create_entity{name="underground-belt", position={5.5, 0.5}, direction=DIR.e, type="output", force=game.forces.player, create_build_effect_smoke=false}
            local sp = s.create_entity{name="splitter", position={7.0, 1.0}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
            local now = game.tick
            local l_ug = ug_in.get_transport_line(1)
            l_ug.insert_at(0.10, {name="yumako", count=1})
            l_ug.get_detailed_contents()[1].stack.spoil_tick = now + 20
            local l_sp = sp.get_transport_line(1)
            l_sp.insert_at(0.05, {name="nutrients", count=1})
            l_sp.get_detailed_contents()[1].stack.spoil_tick = now + 10
            return {t0 = now}
        """)
        rows_ug = s.record("g5_spoil_ug.jsonl", 30, "gleba", [[-1, -1], [10, 3]], speed=20)

        t_aq = s.lua_json("""
            local s = surface_of("aquilo", 2)
            clear_area(s, {{-10, -10}, {10, 10}})
            local b = s.create_entity{name="transport-belt", position={0.5, 0.5}, direction=DIR.e, force=game.forces.player, create_build_effect_smoke=false}
            local l = b.get_transport_line(1)
            l.insert_at(0.5, {name="yumako", count=1})
            local now = game.tick
            l.get_detailed_contents()[1].stack.spoil_tick = now + 15
            return {t0 = now, frozen = b.frozen, spoil_tick = now + 15}
        """)
        rows_aq = s.record("g5_spoil_aquilo.jsonl", 22, "aquilo", [[-2, -2], [3, 3]], speed=20)

    results["standing_transitions"] = analyze_by_uid(rows_standing, t_setup["initial"])
    results["moving_transitions"] = analyze_moving_spoil(rows_moving)
    results["egg_trigger_transitions"] = analyze_egg_spoil(rows_eggs)
    results["natural_spoil_percent_run"] = analyze_by_uid(rows_nat, t_nat["init"])
    results["quality_and_order"] = analyze_order(rows_order, t_order["spoil_tick"])
    results["ug_split_transitions"] = analyze_by_uid(rows_ug, [])
    results["aquilo_frozen_spoil"] = analyze_by_uid(rows_aq, [])
    results["aquilo_frozen_flag"] = t_aq["frozen"]

    if out_json:
        out_json.parent.mkdir(parents=True, exist_ok=True)
        out_json.write_text(json.dumps(results, indent=2), encoding="utf-8")
    return results


def _iter_items(tick_row: dict):
    for ent in tick_row.get("ents", []):
        if not ent.get("valid", True):
            continue
        for line in ent.get("lines", []):
            for it in line.get("items", []):
                yield ent["u"], ent["name"], line["idx"], it


def analyze_by_uid(rows: list[dict], initial: list[dict]) -> dict:
    tick_rows = [r for r in rows if r.get("kind") == "tick"]
    by_uid: dict[int, list[tuple[int, int, int, dict]]] = {}
    events_seen = []
    for r in tick_rows:
        t = r["t"]
        if r.get("events"):
            events_seen.extend(
                e for e in r["events"] if e.get("name") != "on_console_command"
            )
        for u, ename, lidx, it in _iter_items(r):
            by_uid.setdefault(it["uid"], []).append((t, u, lidx, it))

    transitions = []
    for uid, hist in sorted(by_uid.items()):
        first_it = hist[0][3]
        if first_it["name"] == "iron-plate":
            continue
        prev_t, prev_u, prev_l, prev_it = hist[0]
        found = None
        for t, u, lidx, it in hist[1:]:
            if it["name"] != prev_it["name"]:
                found = {
                    "uid": uid,
                    "uid_kept": True,
                    "old_name": prev_it["name"],
                    "new_name": it["name"],
                    "quality": prev_it["quality"],
                    "old_count": prev_it["count"],
                    "new_count": it["count"],
                    "old_pos256": prev_it["pos256"],
                    "new_pos256": it["pos256"],
                    "old_u": prev_u,
                    "new_u": u,
                    "spoil_tick": prev_it["spoil_tick"],
                    "spoil_tick_at_prev": prev_it["spoil_percent"],
                    "changed_on_tick": t,
                    "delta_from_spoil_tick": t - prev_it["spoil_tick"] if prev_it["spoil_tick"] else None,
                }
                break
            prev_t, prev_u, prev_l, prev_it = t, u, lidx, it
        transitions.append(found or {"uid": uid, "name": first_it["name"], "unspoiled": True})

    return {
        "n_items": len(transitions),
        "transitions": transitions,
        "non_console_events": events_seen,
    }


def analyze_moving_spoil(rows: list[dict]) -> dict:
    tick_rows = [r for r in rows if r.get("kind") == "tick"]
    events_seen = []
    by_uid: dict[int, list[tuple[int, str, int, dict]]] = {}
    for r in tick_rows:
        t = r["t"]
        if r.get("events"):
            events_seen.extend(
                e for e in r["events"] if e.get("name") != "on_console_command"
            )
        for u, ename, lidx, it in _iter_items(r):
            by_uid.setdefault(it["uid"], []).append((t, ename, u, it))

    transitions = []
    for uid, hist in sorted(by_uid.items()):
        if hist[0][3]["name"] == "iron-plate":
            continue
        for idx in range(1, len(hist)):
            pt, pename, pu, pit = hist[idx - 1]
            ct, cename, cu, cit = hist[idx]
            if cit["name"] != pit["name"]:
                # Compute belt step on this tick vs tick before
                step_before = None
                if idx >= 2:
                    _, _, pu2, pit2 = hist[idx - 2]
                    if pu2 == pu:
                        step_before = pit2["pos256"] - pit["pos256"]
                step_at_spoil = (pit["pos256"] - cit["pos256"]) if pu == cu else None
                transitions.append({
                    "uid": uid,
                    "uid_kept": True,
                    "tier": cename,
                    "old_name": pit["name"],
                    "new_name": cit["name"],
                    "old_count": pit["count"],
                    "new_count": cit["count"],
                    "spoil_tick": pit["spoil_tick"],
                    "changed_on_tick": ct,
                    "delta_from_spoil_tick": ct - pit["spoil_tick"] if pit["spoil_tick"] else None,
                    "old_u": pu,
                    "new_u": cu,
                    "old_pos256": pit["pos256"],
                    "new_pos256": cit["pos256"],
                    "step_before": step_before,
                    "step_at_spoil": step_at_spoil,
                })
                break
    return {"n_transitions": len(transitions), "transitions": transitions, "non_console_events": events_seen}


def analyze_egg_spoil(rows: list[dict]) -> dict:
    tick_rows = [r for r in rows if r.get("kind") == "tick"]
    timeline = []
    prev_items = {}
    prev_unit_ids = set()
    all_events = []
    for r in tick_rows:
        t = r["t"]
        if r.get("events"):
            all_events.extend(
                e for e in r["events"] if e.get("name") != "on_console_command"
            )
        cur_items = {}
        for u, ename, lidx, it in _iter_items(r):
            cur_items[it["uid"]] = (u, lidx, it)
        cur_units = {u["unit_number"]: u for u in (r.get("units") or [])}
        new_units = [cur_units[uid] for uid in sorted(set(cur_units) - prev_unit_ids)]
        gone_items = [prev_items[uid] for uid in sorted(set(prev_items) - set(cur_items))]
        added_items = [cur_items[uid] for uid in sorted(set(cur_items) - set(prev_items))]
        if gone_items or new_units or added_items or t == tick_rows[0]["t"]:
            timeline.append({
                "tick": t,
                "gone": [{"u": u, "l": l, **it} for u, l, it in gone_items],
                "added": [{"u": u, "l": l, **it} for u, l, it in added_items],
                "new_units": new_units,
                "item_count": len(cur_items),
                "unit_count": len(cur_units),
            })
        prev_items = cur_items
        prev_unit_ids = set(cur_units)
    return {"timeline": timeline, "non_console_events": all_events}


def analyze_order(rows: list[dict], spoil_tick: int) -> list[dict]:
    out = []
    for r in rows:
        if r.get("kind") == "tick":
            t = r["t"]
            if abs(t - spoil_tick) <= 3:
                lines = r["ents"][0]["lines"]
                out.append({
                    "tick": t,
                    "dt": t - spoil_tick,
                    "lane1": [(it["uid"], it["name"], it["quality"], it["pos256"]) for it in lines[0]["items"]],
                    "lane2": [(it["uid"], it["name"], it["pos256"]) for it in lines[1]["items"]],
                })
    return out


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--data-dir", type=pathlib.Path, default=None)
    ap.add_argument("--out", type=pathlib.Path, default=None)
    args = ap.parse_args()
    out = args.out or (g5_server.default_data_dir().parent / "spoilage_results.json")
    res = run_spoilage_suite(data_dir=args.data_dir, out_json=out)
    print(json.dumps({
        "quality_and_order": res["quality_and_order"],
        "ug_split": res["ug_split_transitions"],
        "aquilo_frozen_flag": res["aquilo_frozen_flag"],
        "aquilo_frozen_spoil": res["aquilo_frozen_spoil"],
    }, indent=2))


if __name__ == "__main__":
    main()
