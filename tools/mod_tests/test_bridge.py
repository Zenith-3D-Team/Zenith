"""Runs the bridge mod's control.lua against fake_factorio.lua and checks what it sends.

    pip install lupa
    python3 tools/mod_tests/test_bridge.py [--binary]
    python3 tools/mod_tests/test_bridge.py --list
    python3 tools/mod_tests/test_bridge.py --only 22_eprops_parts --timings
    python3 tools/mod_tests/test_bridge.py --area sched,mp --timings
    python3 tools/mod_tests/test_bridge.py --shard 2/6 [--binary]

Lupa embeds Lua 5.2, the version Factorio uses. The fake API raises on unknown keys like the
real one, so wrong property reads show up here instead of as an in-game crash.
"""
from __future__ import annotations

import argparse
import ast
import fnmatch
import functools
import json
import pathlib
import re
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

BRIDGE_AREAS: dict[str, tuple[str, ...]] = {
    "world": (
        "01_world_belts_inserters", "08_fresh_worlds_link", "19_world_sounds",
        "22_eprops_parts", "53_alt_now", "53_pip_area", "57_cliff_destroy", "57_turret_color",
        "68_fg_cache_resume", "72_bridge_034_machines_events", "73_bridge_034_streaming_inval",
        "74_bridge_034_corrective_events", "78_display_panel", "79_shared_revs", "80_rev_extra_events", "79_event_sounds",
        "80_team_sight", "81_team_sight_world", "82_team_sight_streams", "83_nests_seen", "94_speakers", "94_speakers_peers",
        "95_tree_looks",
        "98_smoke_data", "94_surface_outbox",
        "84_blasts", "85_remains", "93_building_joins", "96_heat_temperatures", "97_mover_looks", "99_far_shore",
        "108_platform_delete", "112_second_look_world",
        "84_save_back", "92_opt_in_lists", "93_machine_state", "93_new_worlds", "94_wire_connectors", "96_combinators_mines", "99_pipe_gui_closed",
        "97_combinator_two_clients", "100_train_stop_lights", "103_frozen_cells", "104_status_icons", "106_worms_beacons", "107_stickers",
        "109_chart_gate", "113_walls_constants", "123_planes", "115_version_step", "116_mod_drawings", "117_every_client",
        "91_module_lookups", "91_chart_join", "91_two_client_chart", "91_world_facts", "92_save_name", "99_thruster_fluids",
    ),
    "gameplay": (
        "02_walking_combat_mining", "03_research_circuits_map", "04_ui_logistics_space", "92_own_hub_window",
        "05_gear_console_audit", "10_regression_bugs", "13_train_stop_picks", "18_*",
        "50_remote_drive_guard", "53_pip_area", "57_turret_color", "59_belt_v2_spaceage", "91_hands_rules", "90_blast_marks",
        "99_map_planning", "84_blasts", "85_remains", "84_save_back", "89_hands_keep_items", "90_hand_craft_counts",
        "92_recipe_chances", "99_permissions", "101_signal_index", "91_paste_modes", "93_ending", "93_food_icons",
        "94_queue_order_clients", "95_mod_settings", "97_surface_conditions", "102_mod_shortcuts", "103_super_decon_loaders",
        "105_trunks_corpses", "107_chat_lines", "110_second_look_commands", "114_reach_goal",
        "91_books_by_number", "91_whose_trash", "91_replace_keeps_items", "93_only_what_changed",
        "93_requests_and_schedules", "93_save_back_seats", "93_paste_keeps_items", "95_big_books",
        "95_planner_filter_update", "95_ui_machines", "96_long_lists", "99_mod_alerts", "124_lnet_quality_missing", "125_disco_science", "126_section_delete_shifted", "127_old_radar_lists", "95_vehicle_equipment_requests", "96_carriage_ghosts", "96_other_mods_items",
        "96_vehicle_ghosts", "119_schedule_edits", "92_played_in_factorio",
        "96_vehicle_ghosts", "97_craftable_dirty", "98_kept_objects", "99_wall_fight",
        "118_cancel_and_mine", "119_quickbar_quality", "120_hit_fx_swept", "122_old_client_note",
        "123_capsules_two_players",
    ),
    "belts": (
        "06_belt_sim_core", "07_belt_sim_switches", "13_belts_ups_budget", "15_splitter_fixes",
        "20_belt_graph_sleep", "23_far_static", "24_belt_fullsim_*", "25_belt_fullsim_*",
        "26_belt_fullsim_*", "27_belt_fullsim_*", "33_*", "34_belt_bytes", "42_belt_group_sum",
        "43_belt_group_read", "44_belt_bridge_gating", "45_belt_walk_prio", "47_hand_puts",
        "48_split_quiet", "49_cert_reads", "51_belt_pace", "56_belt_edge_flow", "56_edge_flow_end", "70_belt_logic_viewer",
        "57_belt_mach_anchor", "58_belt_v2_perf_r2", "59_belt_v2_spaceage", "62_belt_actors_index", "63_ug_geom_cache", "63_loader_geom_cache",
        "64_team_b_queues", "65_scan_chunk_idx", "66_anchor_chest_and_prod", "67_pflow_shadow_and_skip", "81_loader_shape_early_pick",
        "70_det_split_optin", "71_bridge_034_belts_splitters", "72_bridge_034_machines_events",
        "73_bridge_034_streaming_inval", "74_bridge_034_corrective_events", "75_bridge_budgets", "76_launch_session",
        "77_bridge_proportionality", "83_belt_playback", "84_hand_counts", "87_splitter_ahead", "87_told_again",
        "91_module_lookups", "92_anchor_queue",
        "99_belt_join*",
        "77_bridge_proportionality", "83_belt_playback", "84_hand_counts", "61_split_hrun_cert", "84_split_turns", "85_cert_view", "85_view_turn",
        "86_view_pace", "87_splitter_screen", "88_bre_flood", "91_module_lookups", "91_anchor_view", "122_belts_after",
    ),
    "sched": (
        "60_sched_craft_swing", "91_anchor_view",
        "34_belt_sched", "35_belt_sched_mach", "36_belt_sched_loader", "36_two_peer_sched",
        "37_sched_shed_lean", "38_sched_plain_reads", "39_belt_sched_noread",
        "40_belt_sched_mach_noread", "41_belt_sched_loader_noread", "46_belt_sched_world",
        "49_cert_reads", "57_belt_mach_anchor", "62_belt_actors_index", "64_team_b_queues", "66_anchor_chest_and_prod",
        "72_bridge_034_machines_events", "74_bridge_034_corrective_events", "75_bridge_budgets",
        "77_bridge_proportionality", "92_anchor_queue",
    ),
    "robots": ("09_robots_resp_ups", "12_robots_ins_mov_budget", "14_robot_sched", "69_obs_share", "121_robots_home",
               "122_robot_cargo_jump", "123_robot_hidden_speed"),
    "budget": (
        "10_gc_churn_ups", "11_budget_core_ups", "12_robots_ins_mov_budget",
        "13_belts_ups_budget", "20_event_gated_polling", "29_mp_floor_split_idle",
        "51_belt_pace", "52_gc_short", "58_belt_v2_perf_r2", "68_fg_cache_resume", "69_obs_share",
        "73_bridge_034_streaming_inval", "74_bridge_034_corrective_events", "75_bridge_budgets", "99_pollution_spread",
        "73_bridge_034_streaming_inval", "74_bridge_034_corrective_events", "75_bridge_budgets", "94_pace",
        "84_blasts", "85_remains", "84_split_turns", "85_cert_view", "85_view_turn", "88_bre_flood", "99_map_planning", "91_anchor_view", "99_luatick_ammo", "99_luatick_movers",
    ),
    "mp": (
        "16_two_peer_determinism", "21_status_other_clients", "26_belt_fullsim_mp",
        "28_two_client_inserters", "29_mp_floor_split_idle", "30_gov_pressure",
        "31_gov_wire", "32_relay_mux", "36_two_peer_sched",
        "71_bridge_034_belts_splitters", "72_bridge_034_machines_events", "74_bridge_034_corrective_events",
        "80_team_sight", "81_team_sight_world", "82_team_sight_streams", "83_nests_seen", "91_own_character_back", "95_who_plays", "91_chart_join", "99_roboport_cells_peers", "99_z_join_in_step", "99_z_join_trains", "99_z_join_inserters",
        "99_belt_join*",
        "80_team_sight", "81_team_sight_world", "82_team_sight_streams", "83_nests_seen", "94_speakers_peers",
        "95_tree_looks", "94_pace", "94_pace_peers", "84_blasts", "85_remains", "99_map_planning",
        "99_permissions", "107_chat_lines", "93_ending", "93_new_worlds", "94_queue_order_clients", "97_combinator_two_clients",
        "109_chart_gate", "112_second_look_world", "115_version_step", "117_every_client",
        "91_own_character_back", "95_who_plays", "91_chart_join", "91_two_client_chart", "92_played_in_factorio",
        "79_shared_revs", "80_rev_extra_events",
    ),
    "qol": ("17_live_inserter_radius", "18_*", "19_world_sounds", "22_eprops_parts", "53_alt_now", "57_cliff_destroy",
            "91_big_copy"),
}

# Standalone slices that reuse Python test classes/helpers from earlier standalone slices.
SLICE_REQUIRES: dict[str, tuple[str, ...]] = {
    "36_two_peer_sched": ("34_belt_sched", "35_belt_sched_mach"),
    "37_sched_shed_lean": ("34_belt_sched", "35_belt_sched_mach"),
    "38_sched_plain_reads": ("34_belt_sched", "35_belt_sched_mach", "36_belt_sched_loader"),
    "39_belt_sched_noread": ("34_belt_sched",),
    "40_belt_sched_mach_noread": ("35_belt_sched_mach",),
    "41_belt_sched_loader_noread": ("36_belt_sched_loader",),
    "44_belt_bridge_gating": ("34_belt_sched", "35_belt_sched_mach", "36_belt_sched_loader"),
    "46_belt_sched_world": ("34_belt_sched", "35_belt_sched_mach", "36_belt_sched_loader"),
    "47_hand_puts": ("35_belt_sched_mach",),
    "109_chart_gate": ("82_team_sight_streams",),
    "91_chart_join": ("16_two_peer_determinism",),
    "99_belt_join": ("34_belt_sched", "35_belt_sched_mach"),
    "99_belt_join_alone": ("34_belt_sched", "35_belt_sched_mach"),
    "99_belt_join_options": ("34_belt_sched", "35_belt_sched_mach"),
}


def _starts_fresh(src: str) -> bool:
    """True when a slice resets the Lua world before mutating or asserting world state."""
    tree = ast.parse(src)
    fresh_fns: set[str] = set()
    for node in tree.body:
        if isinstance(node, ast.FunctionDef):
            seg = ast.get_source_segment(src, node) or ""
            if "fresh_world(" in seg:
                fresh_fns.add(node.name)
    state_tokens = ("send(", "tick(", "spawn(", "F.", "g.storage", "g.settings", "take(")
    for node in tree.body:
        if isinstance(node, (ast.FunctionDef, ast.ClassDef, ast.Import, ast.ImportFrom)):
            continue
        if isinstance(node, ast.Expr) and isinstance(node.value, ast.Constant) and isinstance(node.value.value, str):
            continue
        segment = ast.get_source_segment(src, node) or ""
        if "fresh_world(" in segment or any(f"{fn}(" in segment for fn in fresh_fns):
            return True
        if segment.strip() == "mp_was = F.multiplayer":
            continue
        if any(tok in segment for tok in state_tokens):
            return False
    return "fresh_world(" in src


@functools.lru_cache(maxsize=None)
def slice_files() -> list[pathlib.Path]:
    """The slices by number: a slice may go on in the world of the one before it, and as text 102_ comes before 10_."""
    found = (HERE / "bridge_world").glob("[0-9][0-9]*_*.py")
    return sorted(found, key=lambda p: (int(re.match(r"\d+", p.stem)[0]), p.stem))


@functools.lru_cache(maxsize=None)
def _fresh(path: pathlib.Path) -> bool:
    return _starts_fresh(path.read_text(encoding="utf-8"))


def _areas_for(stem: str) -> list[str]:
    return [area for area, patterns in BRIDGE_AREAS.items() if any(fnmatch.fnmatch(stem, pat) for pat in patterns)]


def _match_only(stem: str, patterns: list[str]) -> bool:
    for pat in patterns:
        p = pat.strip()
        if not p:
            continue
        if p.endswith(".py"):
            p = p[:-3]
        if stem == p or stem.startswith(p + "_") or fnmatch.fnmatch(stem, p):
            return True
    return False


def _chain_root(slices: list[pathlib.Path], fresh_flags: dict[str, bool], idx: int) -> str:
    for j in range(idx, -1, -1):
        if fresh_flags[slices[j].stem]:
            return slices[j].stem
    return slices[0].stem


def _resolve(all_slices: list[pathlib.Path], chosen: list[str]) -> list[str]:
    """The chosen slices and every one they need: the world they go on in, and helpers; in the suite's order."""
    fresh_flags = {p.stem: _fresh(p) for p in all_slices}
    by_stem = {p.stem: p for p in all_slices}
    index_of = {p.stem: i for i, p in enumerate(all_slices)}
    needed: set[str] = set(chosen)
    queue = list(chosen)
    while queue:
        stem = queue.pop(0)
        for req in SLICE_REQUIRES.get(stem, ()):
            if req in by_stem and req not in needed:
                needed.add(req)
                queue.append(req)
        if not fresh_flags[stem]:
            i = index_of[stem]
            for j in range(i - 1, -1, -1):
                prev_stem = all_slices[j].stem
                if prev_stem not in needed:
                    needed.add(prev_stem)
                    queue.append(prev_stem)
                if fresh_flags[prev_stem]:
                    break

    return [p.stem for p in all_slices if p.stem in needed]


def resolve_slices(
    all_slices: list[pathlib.Path],
    only_patterns: list[str] | None = None,
    area_names: list[str] | None = None,
) -> tuple[list[pathlib.Path], list[str], list[str]]:
    """Return (ordered_slices_to_run, explicitly_selected_stems, auto_included_prereq_stems)."""
    if area_names:
        unknown = [a for a in area_names if a not in BRIDGE_AREAS]
        if unknown:
            raise SystemExit(f"unknown bridge area(s): {', '.join(unknown)} (valid: {', '.join(sorted(BRIDGE_AREAS))})")
    if not only_patterns and not area_names:
        stems = [p.stem for p in all_slices]
        return list(all_slices), stems, []

    area_patterns = [pat for a in (area_names or []) for pat in BRIDGE_AREAS[a]]

    selected: list[str] = []
    for p in all_slices:
        hit_only = bool(only_patterns) and _match_only(p.stem, only_patterns)
        hit_area = bool(area_patterns) and any(fnmatch.fnmatch(p.stem, pat) for pat in area_patterns)
        if hit_only or hit_area:
            selected.append(p.stem)
    if not selected:
        raise SystemExit("no bridge_world slices matched --only / --area (use --list to inspect slices)")

    needed = set(_resolve(all_slices, selected))
    ordered = [p for p in all_slices if p.stem in needed]
    prereqs = [p.stem for p in ordered if p.stem not in set(selected)]
    return ordered, selected, prereqs


BINARY_KINDS_PART = "13_belts_ups_budget"  # its shard checks that every binary kind came: its group's slices make them all
UPS_TESTS = "bridge_ups_tests"  # run_bridge_ups_tests() below, run after the slices

# Seconds each part takes (`--timings`, the plain run, on the owner's PC; GitHub's machine takes near five times as long),
# from one second up: only to give the shards about the same work. A part that isn't here counts as one second; update it when `check.py`'s shards drift apart.
PART_SECONDS: dict[str, float] = {
    "01_world_belts_inserters": 1.5, "02_walking_combat_mining": 4.4, "03_research_circuits_map": 1.8,
    "04_ui_logistics_space": 3.0, "05_gear_console_audit": 1.4, "06_belt_sim_core": 4.3, "07_belt_sim_switches": 4.5,
    "08_fresh_worlds_link": 3.3, "09_robots_resp_ups": 1.7, "16_two_peer_determinism": 1.6, "23_far_static": 2.2,
    "24_belt_fullsim_bands": 4.7, "25_belt_fullsim_load": 5.5, "26_belt_fullsim_mp": 2.0, "30_gov_pressure": 5.6,
    "33_split_far_crossing": 1.2, "33_split_release": 1.2, "34_belt_sched": 6.0, "35_belt_sched_mach": 5.6,
    "36_belt_sched_loader": 6.2, "36_two_peer_sched": 18.6, "37_sched_shed_lean": 2.9, "38_sched_plain_reads": 8.7,
    "39_belt_sched_noread": 4.3, "40_belt_sched_mach_noread": 5.4, "41_belt_sched_loader_noread": 2.7,
    "44_belt_bridge_gating": 3.6, "46_belt_sched_world": 8.2, "47_hand_puts": 7.7, "48_split_quiet": 9.2,
    "49_cert_reads": 2.4, "52_gc_short": 3.8, "56_belt_edge_flow": 13.1, "56_edge_flow_end": 4.9, "58_belt_v2_perf_r2": 1.6,
    "60_sched_craft_swing": 2.3, "61_split_hrun_cert": 1.2, "67_pflow_shadow_and_skip": 1.8, "70_det_split_optin": 1.1,
    "71_bridge_034_belts_splitters": 1.4, "72_bridge_034_machines_events": 1.5, "73_bridge_034_streaming_inval": 2.2,
    "74_bridge_034_corrective_events": 1.2, "77_bridge_proportionality": 5.4, "80_rev_extra_events": 3.2,
    "80_team_sight": 1.6, "81_team_sight_world": 1.1, "82_team_sight_streams": 5.9, "83_belt_playback": 14.3,
    "84_blasts": 1.8, "84_hand_counts": 1.4, "85_remains": 2.4, "85_view_turn": 14.7, "87_splitter_ahead": 2.3,
    "87_told_again": 6.6, "91_anchor_view": 1.2, "91_big_copy": 2.2, "91_chart_join": 2.6, "91_own_character_back": 1.9,
    "92_anchor_queue": 2.8, "92_played_in_factorio": 2.2, "93_machine_state": 3.0, "93_new_worlds": 2.0,
    "93_requests_and_schedules": 1.8, "93_save_back_seats": 1.1, "94_pace": 3.5, "94_pace_peers": 3.0,
    "94_speakers_peers": 15.3, "95_tree_looks": 2.9, "95_who_plays": 10.4, "99_belt_join": 31.8, "99_belt_join_alone": 40.5,
    "99_belt_join_options": 30.0, "99_far_shore": 5.3, "99_map_planning": 1.9, "99_pollution_spread": 2.4,
    "99_z_join_in_step": 20.6, "99_z_join_trains": 1.1, "103_frozen_cells": 1.9, "106_worms_beacons": 1.5,
    "108_platform_delete": 5.3, "109_chart_gate": 4.0, "112_second_look_world": 1.6,
}


def shard_units(all_slices: list[pathlib.Path]) -> list[tuple[str, ...]]:
    """The suite's parts in groups that must run in one process, in order: a slice that goes on in the world of the one
    before it stays with it. Every part is in one group."""
    groups: list[list[str]] = []
    for path in all_slices:
        if groups and not _fresh(path):
            groups[-1].append(path.stem)
        else:
            groups.append([path.stem])
    return [*(tuple(g) for g in groups), (UPS_TESTS,)]


def _helpers(parts: list[str]) -> set[str]:
    """The slices whose Python helpers these parts use, and those they use."""
    out: set[str] = set()
    queue = list(parts)
    while queue:
        new = set(SLICE_REQUIRES.get(queue.pop(), ())) - out
        out |= new
        queue += new
    return out


def needed_before(all_slices: list[pathlib.Path], parts: list[str]) -> list[str]:
    """The slices these parts need run before them and aren't among them: the ones whose world they go on in, and helpers."""
    slices = [s for s in parts if s != UPS_TESTS]
    return [s for s in _resolve(all_slices, slices) if s not in parts] if slices else []


def deal(all_slices: list[pathlib.Path], parts: list[str], n: int) -> list[list[str]]:
    """Chosen parts in at most n runs of about the same length; what needs the same slices before it stays together."""
    def seconds(some: list[str]) -> float:
        return sum(PART_SECONDS.get(s, 1.0) for s in [*some, *needed_before(all_slices, some)])

    groups = [[s for s in g if s in parts] for g in shard_units(all_slices)]
    out: list[list[str]] = [[] for _ in range(n)]
    for group in sorted((g for g in groups if g), key=lambda g: (-seconds(g), g)):
        min(out, key=lambda o: seconds([*o, *group])).extend(group)
    return [o for o in out if o]


def shards(all_slices: list[pathlib.Path], n: int) -> list[tuple[list[str], list[str]]]:
    """Each of n shards: (its parts, the slices it runs besides, only for their helpers: they are another shard's parts).
    The longest group first, always to the shard that is the shortest with it."""
    def seconds(parts) -> float:
        return sum(PART_SECONDS.get(s, 1.0) for s in parts)

    order = {p.stem: i for i, p in enumerate(all_slices)}
    own: list[list[str]] = [[] for _ in range(n)]
    for group in sorted(shard_units(all_slices), key=lambda g: (-seconds(g), g)):
        i = min(range(n), key=lambda k: seconds({*own[k], *group} | _helpers([*own[k], *group])))
        own[i] += group

    def in_order(parts) -> list[str]:
        return sorted(parts, key=lambda s: order.get(s, len(order)))

    return [(in_order(parts), in_order(_helpers(parts) - set(parts))) for parts in own]


def _parse_shard(raw: str) -> tuple[int, int]:
    try:
        i, n = (int(v) for v in raw.split("/"))
    except ValueError:
        i, n = 0, 0
    if not 1 <= i <= n:
        raise SystemExit(f"--shard {raw!r}: expected i/n with 1 <= i <= n, such as 2/6")
    return i, n


def _print_list(all_slices: list[pathlib.Path]) -> None:
    fresh_flags = {p.stem: _fresh(p) for p in all_slices}
    width = max(len(p.stem) for p in all_slices)
    print(f"bridge_world slices ({len(all_slices)} total); areas: {', '.join(sorted(BRIDGE_AREAS))}\n")
    for i, p in enumerate(all_slices):
        stem = p.stem
        areas = ",".join(_areas_for(stem)) or "-"
        if fresh_flags[stem]:
            reqs = SLICE_REQUIRES.get(stem, ())
            dep = "standalone" + (f" (helpers: {','.join(reqs)})" if reqs else "")
        else:
            dep = f"needs {_chain_root(all_slices, fresh_flags, i)}..{stem}"
        print(f"  {stem:<{width}}  [{areas:<16}]  {dep}")


def run_bridge_ups_tests(ns: dict) -> None:
    """Unit, parity, and two-peer determinism tests for all 5 bridge UPS optimizations."""
    import json
    import math

    fresh_world = ns["fresh_world"]
    fresh_world()

    lua = ns["lua"]
    g = ns["g"]
    F = ns["F"]
    MOD = ns["MOD"]
    CLIENT_PORT = ns["CLIENT_PORT"]
    protocol = ns["protocol"]
    check = ns["check"]
    tick = ns["tick"]
    send = ns["send"]
    take = ns["take"]
    spawn = ns["spawn"]
    fixed = ns["fixed"]
    of_type = ns["of_type"]
    sent_data = ns["sent_data"]

    lua.execute("""
    if not F_load_peer then
      function F_load_peer(control_path)
        local saved = {}
        for k, v in pairs(package.loaded) do
          if type(k) == "string" and k:sub(1, 8) == "scripts." then saved[k] = v end
        end
        for k in pairs(saved) do package.loaded[k] = nil end
        local function req(name)
          local v = package.loaded[name]
          if v ~= nil then return v end
          for _, searcher in ipairs(package.searchers) do
            local loader, extra = searcher(name)
            if type(loader) == "function" then
              local r = loader(name, extra)
              if package.loaded[name] == nil then package.loaded[name] = r == nil and true or r end
              return package.loaded[name]
            end
          end
          error("F_load_peer: no module " .. tostring(name))
        end
        local old_require = require
        local old_handlers, old_on_init, old_on_load, old_on_config = F.handlers, F.on_init, F.on_load, F.on_config
        local old_commands, old_command, old_zenith = F.commands, F.command, F.remote.zenith
        F.handlers, F.commands, F.remote.zenith = {}, {}, nil
        require = req
        assert(loadfile(control_path))()
        require = old_require
        local peer = { handlers = F.handlers, on_load = F.on_load, loaded = {} }
        for k, v in pairs(package.loaded) do
          if type(k) == "string" and k:sub(1, 8) == "scripts." then peer.loaded[k] = v end
        end
        peer.loaded["scripts.barrier"].rethrow = true
        for k in pairs(peer.loaded) do package.loaded[k] = saved[k] end
        F.handlers, F.on_init, F.on_load, F.on_config = old_handlers, old_on_init, old_on_load, old_on_config
        F.commands, F.command, F.remote.zenith = old_commands, old_command, old_zenith
        return peer
      end
      local function is_object(v) return type(v) == "table" and getmetatable(v) ~= nil end
      function F_deep_copy(v, memo)
        memo = memo or {}
        if type(v) ~= "table" or is_object(v) then return v end
        if memo[v] then return memo[v] end
        local out = {}
        memo[v] = out
        for k, x in pairs(v) do out[F_deep_copy(k, memo)] = F_deep_copy(x, memo) end
        return out
      end
      local function key_str(k)
        if is_object(k) then return "<obj " .. tostring(k) .. ">"
        elseif type(k) == "number" then return string.format("%.17g", k) end
        return type(k) .. ":" .. tostring(k)
      end
      local function val_str(v)
        if is_object(v) then return "<obj " .. tostring(v) .. ">"
        elseif type(v) == "number" then return string.format("%.17g", v) end
        return type(v) .. ":" .. tostring(v)
      end
      function F_flatten(root)
        local lines, stack = {}, {}
        local function walk(t, path)
          if stack[t] then lines[#lines + 1] = path .. " = <cycle>"; return end
          stack[t] = true
          local any = false
          for k, v in pairs(t) do
            any = true
            local p = path .. "/" .. key_str(k)
            if type(v) == "table" and not is_object(v) then walk(v, p) else lines[#lines + 1] = p .. " = " .. val_str(v) end
          end
          if not any then lines[#lines + 1] = path .. " = {}" end
          stack[t] = nil
        end
        walk(root, "")
        table.sort(lines)
        return table.concat(lines, "\\n")
      end
      local function raise_on(handlers, id, data)
        local f = handlers[id]
        if f then data.name = id; data.tick = game.tick; f(data) end
      end
      function F_two_tick(peer_a, peer_b)
        game.tick = game.tick + 1
        local queue = F.destroyed_queue
        F.destroyed_queue = {}
        for _, p in ipairs({ peer_a, peer_b }) do
          storage = p.storage
          for _, n in ipairs(queue) do
            raise_on(p.handlers, defines.events.on_object_destroyed, { registration_number = n, useful_id = 0, type = 1 })
          end
          raise_on(p.handlers, defines.events.on_tick, {})
          p.storage = storage
        end
        storage = peer_a.storage
      end
      function F_two_packet(peer_a, peer_b, payload, port)
        for _, p in ipairs({ peer_a, peer_b }) do
          storage = p.storage
          raise_on(p.handlers, defines.events.on_udp_packet_received, { payload = payload, source_port = port, player_index = 0 })
          p.storage = storage
        end
        storage = peer_a.storage
      end
    end
    """)

    def set_perf(**switches):
        if not switches:
            g.storage.f3d_perf = None
        else:
            g.storage.f3d_perf = lua.table_from(switches)

    # 0. /f3d-perf switch registration, defaults (all on), runtime toggling, and listing.
    perf_mod = g.package.loaded["scripts.perf"]
    switches = ("lod_one_search", "rc_spatial", "single_pass_states", "count_backoff", "batch_pack_tight")
    for sw in switches:
        check(bool(perf_mod.OPTIONS[sw]) is True, f"bridge-ups: {sw} defaults to true in perf.OPTIONS")
        check(sw in list(perf_mod.ORDER.values()), f"bridge-ups: {sw} listed in perf.ORDER")
        check(bool(perf_mod.on(sw)) is True, f"bridge-ups: perf.on('{sw}') defaults on")
        F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": f"{sw} off"}))
        check(bool(perf_mod.on(sw)) is False, f"bridge-ups: /f3d-perf {sw} off disables switch")
        F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": f"{sw} on"}))
        check(bool(perf_mod.on(sw)) is True, f"bridge-ups: /f3d-perf {sw} on enables switch")
        F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": f"{sw} default"}))
        check(bool(perf_mod.on(sw)) is True, f"bridge-ups: /f3d-perf {sw} default restores default on")
    cmd_text = str(perf_mod.command("")[1])
    for sw in switches:
        check(f"{sw} on" in cmd_text, f"bridge-ups: /f3d-perf lists {sw} on: {sw}")

    # 1. lod.sample_macro_chunk 16x -> 1x search (lod_one_search ON vs OFF parity + search count).
    send({"t": "hello", "v": 1, "sid": "ups-lod", "w": 0, "b": 1})
    send({"t": "budget", "u": 2000})
    tick(4)
    take()
    lcx, lcy = 2, 3
    lx0, ly0 = lcx * 32, lcy * 32
    # Clear any fresh_world() entities in (2,3) and (3,3) so empty-chunk parity is deterministic.
    lua.execute(f"""
    local s = game.surfaces[1]
    for _, box in ipairs({{ {{ {{{lx0}, {ly0}}}, {{{lx0 + 32}, {ly0 + 32}}} }}, {{ {{{(lcx + 1) * 32}, {ly0}}}, {{{(lcx + 2) * 32}, {ly0 + 32}}} }} }}) do
      for _, e in pairs(s.find_entities_filtered({{ area = box }})) do e.destroy() end
    end
    """)
    F.charted[f"{lcx},{lcy}"] = True
    F.charted[f"{lcx + 1},{lcy}"] = True  # empty charted chunk
    lod_ents = [
        spawn("small-lamp", lx0 + 2.5, ly0 + 2.5, force="player"),
        spawn("stone-furnace", lx0 + 11.0, ly0 + 3.0, force="player"),
        spawn("tree-01", lx0 + 19.5, ly0 + 3.5, force="neutral"),
        spawn("iron-ore", lx0 + 27.5, ly0 + 3.5, force="neutral"),
        spawn("transport-belt", lx0 + 3.5, ly0 + 11.5, force="player"),
        spawn("assembling-machine-1", lx0 + 8.0, ly0 + 8.0, force="player"),  # straddles 4 cells at res=8
        spawn("fish", lx0 + 25.0, ly0 + 25.0, force="neutral"),
    ]

    def run_lod_macro(one_search_on, res_v):
        set_perf(lod_one_search=one_search_on)
        lua.execute("""
        local s = game.surfaces[1]
        local lod = package.loaded["scripts.lod"]
        F._ups_in_lod = false
        F._ups_orig_find = s.find_entities_filtered
        F._ups_orig_count = s.count_entities_filtered
        F._ups_orig_lod_tick = lod.tick
        F._ups_find_calls = 0
        F._ups_count_calls = 0
        -- Wrap sample_macro_chunk's surface calls by hooking lod.tick via F.handlers[defines.events.on_tick]
        -- Note: control.lua captured lod.tick in STEPS/STEPS_FAST, so count only while inside lod module.
        s.find_entities_filtered = function(f)
          if debug.getinfo(2, "S").short_src:find("lod.lua", 1, true) then
            F._ups_find_calls = F._ups_find_calls + 1
          end
          return F._ups_orig_find(f)
        end
        s.count_entities_filtered = function(f)
          if debug.getinfo(2, "S").short_src:find("lod.lua", 1, true) then
            F._ups_count_calls = F._ups_count_calls + 1
          end
          return F._ups_orig_count(f)
        end
        """)
        try:
            send({"t": "lod_sub", "si": 1, "res": res_v, "act": "want", "c": [[lcx, lcy], [lcx + 1, lcy]]})
            got = {}
            for _ in range(10):
                tick(1)
                for m in of_type(take(), "lod"):
                    got[(m["cx"], m["cy"])] = m
                if len(got) >= 2:
                    break
            finds = int(g.F._ups_find_calls)
            counts = int(g.F._ups_count_calls)
            return got, finds, counts
        finally:
            lua.execute("""
            local s = game.surfaces[1]
            if F._ups_orig_find then s.find_entities_filtered = F._ups_orig_find; F._ups_orig_find = nil end
            if F._ups_orig_count then s.count_entities_filtered = F._ups_orig_count; F._ups_orig_count = nil end
            """)

    for rv in (8, 16):
        on_got, on_finds, on_counts = run_lod_macro(True, rv)
        off_got, off_finds, off_counts = run_lod_macro(False, rv)
        check((lcx, lcy) in on_got and (lcx + 1, lcy) in on_got, f"lod_one_search res={rv}: got both chunks")
        check(on_got.get((lcx, lcy)) and off_got.get((lcx, lcy))
              and on_got[(lcx, lcy)]["el"] == off_got[(lcx, lcy)]["el"]
              and on_got[(lcx, lcy)]["tl"] == off_got[(lcx, lcy)]["tl"],
              f"lod_one_search res={rv}: exact el/tl parity ON vs OFF: {on_got.get((lcx, lcy))} vs {off_got.get((lcx, lcy))}")
        check(on_got.get((lcx + 1, lcy)) and on_got[(lcx + 1, lcy)]["el"] == off_got[(lcx + 1, lcy)]["el"],
              f"lod_one_search res={rv}: empty chunk parity ON vs OFF")
        expected_off_finds = 16 if rv == 8 else 4
        check(on_finds == 2 and on_counts == 0 and off_finds == expected_off_finds and off_counts == 2,
              f"lod_one_search res={rv}: 1 search/chunk (finds={on_finds}, counts={on_counts}) vs OFF (finds={off_finds}, counts={off_counts})")

    for e in lod_ents:
        e.destroy()
    set_perf()

    # 2. Spatial robots.send_rc (rc_spatial ON vs OFF parity + add/move/remove updates).
    saved_max_r = int(g.settings["global"]["f3d-max-focus-radius"].value)
    saved_det_r = int(g.settings["global"]["f3d-detail-radius"].value)
    g.settings["global"]["f3d-max-focus-radius"] = lua.table_from({"value": 160})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 24})
    rx, ry = 11000.5, 11000.5
    rc_bots = []
    # Near robots inside detail radius (24t), with cargo + quality
    for i in range(6):
        b = spawn("logistic-robot", rx - 8.0 + i * 3.0, ry + (i % 2) * 3.0, force="player")
        b.energy = 1500000
        if i % 2 == 0:
            b.get_inventory(g.defines.inventory.robot_cargo)[1].set_stack(
                lua.table_from({"name": "iron-plate", "count": 2 + i, **({"quality": "rare"} if i == 2 else {})}))
        rc_bots.append(b)
    # Outer robots outside detail radius (80..120t away, inside focus radius 140)
    for i in range(20):
        b = spawn("construction-robot", rx + 80.0 + (i % 5) * 8.0, ry + 80.0 + (i // 5) * 8.0, force="player")
        b.energy = 1500000
        b.get_inventory(g.defines.inventory.robot_cargo)[1].set_stack(
            lua.table_from({"name": "copper-plate", "count": 1}))
        rc_bots.append(b)

    def rc_payload(m):
        l = m.get("l") or []
        q = m.get("q") or []
        items = {l[i]: (l[i + 1], l[i + 2]) for i in range(0, len(l), 3)}
        quals = {q[i]: q[i + 1] for i in range(0, len(q), 2)}
        return items, quals

    def run_rc_test(spatial_on):
        send({"t": "bye"})
        tick(1)
        set_perf(rc_spatial=spatial_on)
        send({"t": "hello", "v": 1, "sid": "ups-rc", "w": 0, "b": 1, "rb": 1, "rci": 1})
        send({"t": "budget", "u": 2000})
        send({"t": "focus", "x": fixed(rx), "y": fixed(ry), "r": 140})
        send({"t": "altc", "on": 1, "g": 1})
        tick(20)
        rc_msgs = of_type(take(), "rc")
        return rc_msgs[-1] if rc_msgs else None

    rc_on = run_rc_test(True)
    rc_off = run_rc_test(False)
    check(rc_on is not None and rc_off is not None and rc_payload(rc_on) == rc_payload(rc_off),
          f"rc_spatial: exact l & q parity ON vs OFF: {rc_on} vs {rc_off}")
    check(int(rc_bots[0].unit_number) in rc_payload(rc_on)[0]
          and rc_payload(rc_on)[1].get(int(rc_bots[2].unit_number)) == "rare"
          and int(rc_bots[6].unit_number) not in rc_payload(rc_on)[0],
          f"rc_spatial: includes near cargo bots + quality and excludes outer bots: {rc_payload(rc_on)}")

    # Move an outer robot across chunk boundaries into detail radius -> picked up by send_rc; move out & destroy -> removed.
    set_perf(rc_spatial=True)
    mover_bot = rc_bots[6]
    mover_bot.position = lua.table_from({"x": rx + 4.0, "y": ry + 4.0})
    tick(45)
    take()
    send({"t": "altc", "on": 1, "g": 1})
    tick(12)
    rc_moved_in = of_type(take(), "rc")
    check(rc_moved_in and int(mover_bot.unit_number) in rc_payload(rc_moved_in[-1])[0],
          f"rc_spatial: robot moving across chunks into detail radius appears in rc: {rc_moved_in[-1] if rc_moved_in else None}")

    mover_bot.position = lua.table_from({"x": rx + 90.0, "y": ry + 90.0})
    tick(45)
    take()
    send({"t": "altc", "on": 1, "g": 1})
    tick(12)
    rc_moved_out = of_type(take(), "rc")
    check(rc_moved_out and int(mover_bot.unit_number) not in rc_payload(rc_moved_out[-1])[0],
          f"rc_spatial: robot moving out of detail radius drops from rc")

    mover_unit = int(mover_bot.unit_number)
    mover_bot.destroy()
    tick(45)
    take()
    has_chunk_ref = lua.eval(f"""(function()
      local rb = package.loaded["scripts.robots"]
      for i = 1, 255 do
        local n, v = debug.getupvalue(rb.tick, i)
        if n == "state_of" then
          local st = v(storage.f3d)
          for _, col in pairs(st.rc_chunks or {{}}) do
            for _, cell in pairs(col) do
              if cell[{mover_unit}] then return true end
            end
          end
          return false
        end
      end
      return false
    end)()""")
    check(not has_chunk_ref, "rc_spatial: destroyed robot removed cleanly from st.rc_chunks")
    lua.eval("""(function()
      local rb = package.loaded["scripts.robots"]
      for i = 1, 255 do
        local n, v = debug.getupvalue(rb.tick, i)
        if n == "state_of" then
          local st = v(storage.f3d)
          st.rc_chunks = nil
          return
        end
      end
    end)()""")
    send({"t": "altc", "on": 1, "g": 1})
    tick(12)
    rc_rebuilt = of_type(take(), "rc")
    rebuilt_ok = lua.eval("""(function()
      local rb = package.loaded["scripts.robots"]
      for i = 1, 255 do
        local n, v = debug.getupvalue(rb.tick, i)
        if n == "state_of" then
          local st = v(storage.f3d)
          return st.rc_chunks ~= nil
        end
      end
      return false
    end)()""")
    check(rebuilt_ok and len(rc_rebuilt) > 0, "rc_spatial: lazily rebuilds nil st.rc_chunks for older same-version saves")
    for e in rc_bots:
        if e.valid:
            e.destroy()
    g.settings["global"]["f3d-max-focus-radius"] = lua.table_from({"value": saved_max_r})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": saved_det_r})
    set_perf()

    # 3. Single-pass movers.state_region + prepare_splitters (single_pass_states ON vs OFF).
    sx, sy = 12000.5, 12000.5

    def run_states_pass(single_pass_on):
        st_ents = []
        for i in range(4):
            asm = spawn("assembling-machine-1", sx - 6.0 + i * 3.5, sy - 4.0, force="player")
            asm.status = g.defines.entity_status.working if i % 2 == 0 else g.defines.entity_status.no_ingredients
            st_ents.append(asm)
        lp = spawn("small-lamp", sx + 4.0, sy + 2.0, force="player")
        lp.status = g.defines.entity_status.working
        lp.always_on = True
        lp.color = lua.table_from({"r": 0.1, "g": 0.8, "b": 0.4, "a": 1.0})
        st_ents.append(lp)
        sig = spawn("rail-signal", sx - 8.0, sy + 4.0, force="player")
        sig.signal_state = g.defines.signal_state.reserved
        st_ents.append(sig)
        # >16 splitters so pick_splitters throttling (>SPLITTER_PER_PASS=16) exercises sorting/throttling too.
        spls = []
        for i in range(20):
            sp = spawn("splitter", sx - 18.0 + (i % 10) * 3.0, sy + 8.0 + (i // 10) * 3.0, force="player", direction=4)
            if i % 3 == 0:
                F.put_on_belt(sp, 1, "iron-plate", 0.25, 9500 + i)
            spls.append(sp)
            st_ents.append(sp)
        try:
            send({"t": "bye"})
            tick(1)
            while int(g.game.tick) % 30 != 0:
                tick(1)
            set_perf(single_pass_states=single_pass_on, splitter_throttle=True, st_working_slice=True)
            send({"t": "hello", "v": 1, "sid": "ups-st", "w": 0, "b": 1})
            send({"t": "budget", "u": 4000})
            send({"t": "focus", "x": fixed(sx), "y": fixed(sy), "r": 48})
            g.package.loaded["scripts.movers"].reset()
            lua.execute('storage.f3d.st_spl_tick = nil; package.loaded["scripts.movers"].counts.splitter_throttled = 0')
            tick(1)
            take()
            # Tick enough for 2 region-0 rounds (65t) + far strips; advance items on splitters halfway through
            all_st = []
            for step in range(65):
                if step == 15:
                    for idx_s, sp in enumerate(spls):
                        if idx_s % 3 == 0:
                            F.put_on_belt(sp, 2, "copper-plate", 0.5, 9700 + idx_s)
                tick(1)
                all_st.extend(of_type(take(), "st"))
            st_map = {}
            lc_map = {}
            for m in all_st:
                l = m.get("l") or []
                for j in range(0, len(l), 2):
                    st_map[l[j]] = l[j + 1]
                lc = m.get("lc") or []
                for j in range(0, len(lc), 2):
                    lc_map[lc[j]] = lc[j + 1]
            snap = lua.eval("""(function()
              local s = storage.f3d
              local mv = package.loaded["scripts.movers"]
              return {
                working = s.working,
                split_sig = s.split_sig,
                st_spl_tick = s.st_spl_tick,
                throttled = mv.counts.splitter_throttled,
              }
            end)()""")
            # Normalize unit numbers to relative spawn order (0..25) so two fresh spawns compare 1:1
            uid_idx = {int(e.unit_number): idx for idx, e in enumerate(st_ents)}
            st_norm = {uid_idx[u]: v for u, v in st_map.items() if u in uid_idx}
            lc_norm = {uid_idx[u]: v for u, v in lc_map.items() if u in uid_idx}
            spl_count = len(list(snap["st_spl_tick"].keys()))
            return st_norm, lc_norm, int(snap["throttled"]), spl_count
        finally:
            for e in st_ents:
                e.destroy()

    st_on, lc_on, thr_on, spl_cnt_on = run_states_pass(True)
    st_off, lc_off, thr_off, spl_cnt_off = run_states_pass(False)
    check(st_on == st_off and lc_on == lc_off and len(st_on) >= 24,
          f"single_pass_states: st and lamp color parity ON vs OFF ({len(st_on)} ents): {st_on} vs {st_off}")
    check(spl_cnt_on == spl_cnt_off == 20 and thr_on == thr_off,
          f"single_pass_states: splitter tick tracking & throttle count parity ON=({spl_cnt_on}, {thr_on}) vs OFF=({spl_cnt_off}, {thr_off})")

    # Also verify single_pass_states when belt_sim tracks a splitter (bs_splitter_moving hit path in single pass).
    bs_spl = spawn("lane-splitter", sx + 10.0, sy + 10.0, force="player", direction=4)
    F["raise"]("script_raised_built", lua.table_from({"entity": bs_spl}))

    def run_bs_states(single_pass_on):
        send({"t": "bye"})
        tick(1)
        set_perf(single_pass_states=single_pass_on, splitter_throttle=True)
        send({"t": "hello", "v": 1, "sid": "ups-st-bs", "w": 0, "b": 1, "bs": 1, "bl": 1})
        send({"t": "budget", "u": 4000})
        send({"t": "focus", "x": fixed(sx), "y": fixed(sy), "r": 48})
        tick(15)
        g.package.loaded["scripts.movers"].reset()
        lua.execute('storage.f3d.working = {}; package.loaded["scripts.movers"].counts.splitter_bs_skips = 0')
        take()
        tick(32)
        msgs = of_type(take(), "st")
        skips = int(g.package.loaded["scripts.movers"].counts.splitter_bs_skips)
        uid = int(bs_spl.unit_number)
        vals = [m["l"][j + 1] for m in msgs for j in range(0, len(m.get("l") or []), 2) if m["l"][j] == uid]
        return vals, skips

    bs_vals_on, bs_skips_on = run_bs_states(True)
    bs_vals_off, bs_skips_off = run_bs_states(False)
    check(bs_vals_on == bs_vals_off and bs_skips_on >= 1 and bs_skips_on == bs_skips_off,
          f"single_pass_states with belt_sim bs_splitter_moving parity: vals {bs_vals_on} vs {bs_vals_off}, skips {bs_skips_on} vs {bs_skips_off}")
    bs_spl.destroy()
    set_perf()

    # 4. Adaptive world.count_check backoff (count_backoff ON vs OFF + reset on edit).
    def run_count_backoff(backoff_on, chunks, ticks_quiet, **extra):
        send({"t": "bye"})
        tick(1)
        set_perf(count_backoff=backoff_on, **extra)
        send({"t": "hello", "v": 1, "sid": "ups-cb", "w": 0, "b": 1})
        send({"t": "budget", "u": 4000})
        send({"t": "sub", "c": chunks})
        tick(15)  # finish initial snapshots
        take()
        lua.execute("""
        local s = game.surfaces[1]
        F._cb_orig_count = s.count_entities_filtered
        F._cb_calls = 0
        s.count_entities_filtered = function(f)
          F._cb_calls = F._cb_calls + 1
          return F._cb_orig_count(f)
        end
        """)
        try:
            tick(ticks_quiet)
            take()
            return int(g.F._cb_calls)
        finally:
            lua.execute("""
            local s = game.surfaces[1]
            if F._cb_orig_count then s.count_entities_filtered = F._cb_orig_count; F._cb_orig_count = nil end
            """)

    # Case A: small subscription (n <= 8 -> per-chunk backoff 4 -> 8 -> 16 -> 32)
    calls_small_off = run_count_backoff(False, [[3, 3]], 160)
    calls_small_on = run_count_backoff(True, [[3, 3]], 160)
    check(calls_small_on < calls_small_off * 0.4,
          f"count_backoff (n=1): quiet counts drop sharply ON={calls_small_on} vs OFF={calls_small_off}")
    check(g.storage.f3d.count_bo is not None and g.storage.f3d.count_bo["3,3"] is not None
          and int(g.storage.f3d.count_bo["3,3"].s) >= 6,
          f"count_backoff (n=1): deterministic storage backoff streak reached max tier")
    # Chunk edit resets backoff immediately
    cb_tree = spawn("tree-01", 3 * 32 + 5.5, 3 * 32 + 5.5, force="neutral")
    F["raise"]("script_raised_built", lua.table_from({"entity": cb_tree}))
    check(g.storage.f3d.count_bo["3,3"] is None, "count_backoff (n=1): M.bump resets chunk backoff in storage")
    cb_tree.destroy()

    # Case B: large subscription (n > 8 -> global cadence backoff 4 -> 8 -> 16 -> 32)
    big_chunks = [[cx, cy] for cx in range(-1, 3) for cy in range(-1, 2)]
    # (Legacy map invalidation: map_inval_034 off, the "Zenith (belt v1)" launch file's setting.)
    calls_big_off = run_count_backoff(False, big_chunks, 160, map_inval_034=False)
    calls_big_on = run_count_backoff(True, big_chunks, 160, map_inval_034=False)
    check(calls_big_on < calls_big_off * 0.4 and int(g.storage.f3d.count_iv or 0) == 32,
          f"count_backoff (n=12): quiet counts drop ON={calls_big_on} vs OFF={calls_big_off}, iv={g.storage.f3d.count_iv}")
    cb_tree2 = spawn("tree-01", -1 * 32 + 5.5, -1 * 32 + 5.5, force="neutral")
    F["raise"]("script_raised_built", lua.table_from({"entity": cb_tree2}))
    check(g.storage.f3d.count_iv is None and g.storage.f3d.count_qstreak is None,
          "count_backoff (n=12): chunk edit resets global backoff in storage")
    cb_tree2.destroy()
    # map_inval_034 (0.3.3 default): an edit seen through its event bumps the chunk's revision (the client is told) but
    # keeps the global quiet cadence (world.lua narrow invalidation).
    run_count_backoff(True, big_chunks, 160)
    rev0 = g.storage.f3d.revs and g.storage.f3d.revs[1] and g.storage.f3d.revs[1]["-1,-1"]
    cb_tree3 = spawn("tree-01", -1 * 32 + 5.5, -1 * 32 + 5.5, force="neutral")
    F["raise"]("script_raised_built", lua.table_from({"entity": cb_tree3}))
    rev1 = g.storage.f3d.revs[1]["-1,-1"]
    check(int(rev1 or 0) != int(rev0 or 0) and int(g.storage.f3d.count_iv or 0) == 32
          and int(g.storage.f3d.count_qstreak or 0) > 0,
          f"count_backoff (n=12) + map_inval_034: chunk edit bumps the chunk ({rev0}->{rev1}) and keeps the global "
          f"quiet cadence (iv={g.storage.f3d.count_iv})")
    cb_tree3.destroy()
    set_perf()

    # 5. Tighten transport.lua single-datagram batch packing (batch_pack_tight ON vs OFF).
    def run_batch_pack(tight_on):
        send({"t": "bye"})
        tick(1)
        set_perf(batch_pack_tight=tight_on)
        send({"t": "hello", "v": 1, "sid": "ups-bp", "w": 0, "b": 1, "dq": 1})
        tick(4)
        take()
        lua.execute("""
        settings.global["f3d-bytes-per-tick"].value = 131072
        local tr = package.loaded["scripts.transport"]
        local pad = string.rep("1,", 1500) .. "1"
        for i = 1, 28 do
          tr.send_reliable_text("chunk", ',"cx":' .. i .. ',"cy":0,"tiles":[' .. pad .. '],"parts":1,"rs":1,"rv":1,"n":0', i .. ",0")
        end
        """)
        # Tick 1: flush bulk + queue an immediate mover-sized message in the same tick
        F.take_sent()
        lua.execute("""
        local tr = package.loaded["scripts.transport"]
        tr.send_now({ t = "mv", part = 1, parts = 1, l = { { 1, 1, 100, 100 } } })
        """)
        tick(1)
        raw_t1 = [sent_data(item) for item in F.take_sent().values()]
        # Drain remaining reliable messages and verify all arrive cleanly with monotonic r & dg
        msgs = []
        for d in raw_t1:
            msgs.extend(protocol.split_datagram(d))
        for _ in range(10):
            tick(1)
            for item in F.take_sent().values():
                d = sent_data(item)
                check(len(d) <= 60000, f"batch_pack_tight={tight_on}: datagram <= 60000 bytes ({len(d)})")
                msgs.extend(protocol.split_datagram(d))
        return raw_t1, msgs

    dgs_on, msgs_on = run_batch_pack(True)
    dgs_off, msgs_off = run_batch_pack(False)
    chunks_on = [m for m in msgs_on if m.get("t") == "chunk"]
    chunks_off = [m for m in msgs_off if m.get("t") == "chunk"]
    check(len(dgs_on) == 1 and len(dgs_on[0]) <= 60000 and len(dgs_off) >= 2,
          f"batch_pack_tight: steady-state bulk stays in 1 datagram when ON ({len(dgs_on)} dgs, {len(dgs_on[0])}B) vs spills when OFF ({len(dgs_off)} dgs)")
    check(len(chunks_on) == 28 and len(chunks_off) == 28,
          f"batch_pack_tight: all 28 bulk chunks delivered ({len(chunks_on)} vs {len(chunks_off)})")

    # Binary dg packing boundary: 2 wire header + 2 frames totaling 59,972 bytes + 18-byte binary dg = 59,990 <= 60000
    # packs both messages into 1 datagram when batch_pack_tight=True, vs spills into 2 datagrams under 64-byte DG_BYTES when False.
    def run_bin_dg_bound(tight_on):
        send({"t": "bye"})
        tick(1)
        set_perf(batch_pack_tight=tight_on)
        send({"t": "hello", "v": 1, "sid": "ups-bin-dg", "w": 0, "b": 1, "dq": 1, "bin": protocol.WIRE_VERSION})
        tick(4)
        F.take_sent()
        lua.execute("""
        local tr = package.loaded["scripts.transport"]
        tr.send_now({ t = "msg", text = string.rep("a", 29950) })
        tr.send_now({ t = "msg", text = string.rep("b", 29950) })
        tr.end_tick()
        """)
        dgs = [sent_data(item) for item in F.take_sent().values()]
        return dgs

    bin_on = run_bin_dg_bound(True)
    bin_off = run_bin_dg_bound(False)
    check(len(bin_on) == 1 and len(bin_on[0]) <= 60000 and len(bin_off) == 2,
          f"batch_pack_tight binary dg boundary: ON={len(bin_on)} dg ({len(bin_on[0])}B) vs OFF={len(bin_off)} dgs")
    set_perf()

    # 6. Two-peer determinism across all 5 optimizations active together.
    tp_raw_next, tp_raw_pairs = g.next, g.pairs
    lua.execute("""
    local raw_next = next
    local function kcmp(a, b)
      local ta, tb = type(a), type(b)
      if ta ~= tb then return ta < tb end
      if ta == "number" or ta == "string" then return a < b end
      if ta == "boolean" then return (not a) and b end
      return tostring(a) < tostring(b)
    end
    local function sorted_keys(t)
      local ks = {}
      for k in raw_next, t do ks[#ks + 1] = k end
      table.sort(ks, kcmp)
      return ks
    end
    function next(t, k)
      if raw_next(t) == nil then return nil end
      local ks = sorted_keys(t)
      local i = 0
      if k ~= nil then
        for j = 1, #ks do if rawequal(ks[j], k) then i = j; break end end
      end
      local nk = ks[i + 1]
      if nk == nil then return nil end
      return nk, rawget(t, nk)
    end
    function pairs(t)
      local mt = getmetatable(t)
      if mt and mt.__pairs then return mt.__pairs(t) end
      local ks = sorted_keys(t)
      local i = 0
      return function()
        while true do
          i = i + 1
          local k = ks[i]
          if k == nil then return nil end
          local v = rawget(t, k)
          if v ~= nil then return k, v end
        end
      end, t, nil
    end
    """)
    try:
        control_path = str(MOD / "control.lua")
        peer_a = g.F_load_peer(control_path)
        tp_handlers0 = F.handlers
        F.handlers = peer_a.handlers
        peer_a.on_load()

        ux, uy = 16.5, 16.5
        ucx, ucy = math.floor(ux / 32), math.floor(uy / 32)
        F.charted[f"{ucx},{ucy}"] = True
        u_ents = [
            spawn("assembling-machine-1", ux + 4.0, uy + 2.0, force="player"),
            spawn("splitter", ux - 4.0, uy + 4.0, force="player", direction=4),
            spawn("small-lamp", ux + 2.0, uy - 2.0, force="player"),
            spawn("logistic-robot", ux + 1.5, uy + 1.5, force="player"),
            spawn("construction-robot", ux + 60.0, uy + 60.0, force="player"),
        ]
        u_ents[0].status = g.defines.entity_status.working
        u_ents[2].status = g.defines.entity_status.working
        u_ents[3].energy = 1500000
        u_ents[4].energy = 1500000
        u_ents[3].get_inventory(g.defines.inventory.robot_cargo)[1].set_stack(
            lua.table_from({"name": "iron-plate", "count": 4}))

        u_hello = {"t": "hello", "v": 1, "sid": "ups-2p", "w": 0, "b": 1, "rb": 1, "rci": 1, "dq": 1}
        send(u_hello)
        send({"t": "budget", "u": 2000})
        send({"t": "focus", "x": fixed(ux), "y": fixed(uy), "r": 96})
        send({"t": "sub", "c": [[ucx, ucy], [ucx + 1, ucy]]})
        send({"t": "altc", "on": 1, "g": 1})
        tick(30)
        take()

        peer_b = g.F_load_peer(control_path)
        peer_a.storage = g.storage
        peer_b.storage = g.F_deep_copy(g.storage)
        peer_b.on_load()

        ups_diff = None
        for step in range(120):
            if step == 20:
                g.F_two_packet(peer_a, peer_b, json.dumps({"t": "lod_sub", "si": 1, "res": 8, "act": "want", "c": [[ucx, ucy]]}), CLIENT_PORT)
            if step == 50:
                u_ents[4].position = lua.table_from({"x": ux + 3.0, "y": uy + 3.0})
                F.put_on_belt(u_ents[1], 1, "copper-plate", 0.3, 9801)
            if step == 80:
                extra_t = spawn("tree-01", ucx * 32 + 12.5, ucy * 32 + 12.5, force="neutral")
                u_ents.append(extra_t)
                g.F_two_packet(peer_a, peer_b, json.dumps({"t": "altc", "on": 1, "g": 1}), CLIENT_PORT)
            if int(g.game.tick) % 180 == 0:
                g.F_two_packet(peer_a, peer_b, json.dumps({**u_hello, "w": 1}), CLIENT_PORT)
            g.F_two_tick(peer_a, peer_b)
            if step % 10 == 9 or step == 119:
                a_t, b_t = g.F_flatten(peer_a.storage), g.F_flatten(peer_b.storage)
                if a_t != b_t:
                    ups_diff = f"tick {int(g.game.tick)}: storage diverged"
                    break
        F.take_sent()
        check(ups_diff is None, f"bridge-ups two-peer determinism across all 5 optimizations: {ups_diff}")

        g.storage = peer_a.storage
        F.handlers = tp_handlers0
        for e in u_ents:
            if e.valid:
                e.destroy()
    finally:
        g.next, g.pairs = tp_raw_next, tp_raw_pairs
        F.on_load()


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Run bridge Lua 5.2 tests against fake_factorio.lua.")
    ap.add_argument("--binary", action="store_true", help="request binary frames on every hello")
    ap.add_argument("--ups-only", action="store_true", help="run only the 5 bridge-ups optimization tests")
    ap.add_argument("--only", help="comma-separated slice names, prefixes, or globs")
    ap.add_argument("--area", help=f"comma-separated bridge areas ({', '.join(sorted(BRIDGE_AREAS))})")
    ap.add_argument("--shard", metavar="I/N", help="run the I-th of N parts of about the same length (all N together: the whole suite)")
    ap.add_argument("--parts", help="exactly these parts, comma-separated full names, and what they need run before them (check.py)")
    ap.add_argument("--list", action="store_true", help="list all slices, areas, and dependency status")
    ap.add_argument("--record", metavar="FILE", help="write every check (slice, place, result, text), one a line, for compare_records.py")
    ap.add_argument("--timings", action="store_true", help="print per-slice timings after the run")
    args = ap.parse_args(argv)
    import bridge_harness  # (here: check.py reads this file's lists with a Python that may lack lupa)

    all_slices = slice_files()
    if not all_slices:
        raise RuntimeError("no bridge_world slices found")

    if args.list:
        _print_list(all_slices)
        return 0

    only_patterns = [s for s in args.only.split(",") if s.strip()] if args.only else None
    area_names = [s.strip() for s in args.area.split(",") if s.strip()] if args.area else None
    if (args.shard or args.parts) and (only_patterns or area_names or args.ups_only) or args.shard and args.parts:
        ap.error("--shard and --parts choose the parts themselves: not with each other, --only, --area or --ups-only")
    shard: list[str] | None = None
    shard_helpers: list[str] = []
    if args.shard:
        i, n = _parse_shard(args.shard)
        shard, shard_helpers = shards(all_slices, n)[i - 1]
    if args.parts:
        shard = args.parts.split(",")
        unknown = set(shard) - {p.stem for p in all_slices} - {UPS_TESTS}
        if unknown:
            raise SystemExit(f"--parts: no such part: {', '.join(sorted(unknown))}")
        shard_helpers = needed_before(all_slices, shard)
    filtered = bool(only_patterns or area_names)
    ns = vars(bridge_harness)
    timings: list[tuple[float, str]] = []

    now = [""]
    recorded: list[str] = []
    if args.record:
        def record(ok: bool, what: str) -> None:
            if now[0]:  # (not a slice that runs only for its helpers)
                at = sys._getframe(2)
                recorded.append(json.dumps([now[0], f"{pathlib.Path(at.f_code.co_filename).name}:{at.f_lineno}", ok, str(what)]))

        bridge_harness.record = record

    if args.ups_only:
        t0 = time.monotonic()
        run_bridge_ups_tests(ns)
        timings.append((time.monotonic() - t0, UPS_TESTS))
    else:
        slices, selected, prereqs = resolve_slices(all_slices, only_patterns, area_names)
        if shard is not None:
            slices = [p for p in slices if p.stem in shard or p.stem in shard_helpers]
            print(f"{'shard ' + args.shard if args.shard else 'chosen parts'}: {', '.join(shard)}"
                  + (f"; only because those need them: {', '.join(shard_helpers)}" if shard_helpers else ""), flush=True)
        if prereqs:
            print(f"selected {len(selected)} slice(s) + {len(prereqs)} prerequisite(s): {', '.join(prereqs)}", flush=True)
        elif filtered:
            print(f"running {len(slices)} standalone slice(s): {', '.join(p.stem for p in slices)}", flush=True)

        for path in slices:
            t0 = time.monotonic()
            now[0] = path.stem if path.stem not in shard_helpers else ""
            src = path.read_text(encoding="utf-8")
            exec(compile(src, str(path), "exec"), ns)
            bridge_harness.check_swallowed(path.stem)
            timings.append((time.monotonic() - t0, path.stem))

        if not filtered and (shard is None or UPS_TESTS in shard):
            now[0] = UPS_TESTS
            t0 = time.monotonic()
            run_bridge_ups_tests(ns)
            bridge_harness.check_swallowed(UPS_TESTS)
            timings.append((time.monotonic() - t0, UPS_TESTS))

    if bridge_harness.BINARY and not filtered and not args.ups_only and not args.parts and (shard is None or BINARY_KINDS_PART in shard):
        now[0] = "--binary"
        bridge_harness.check(
            {
                bridge_harness.protocol.KIND_MV,
                bridge_harness.protocol.KIND_BS,
                bridge_harness.protocol.KIND_BFAR,
                bridge_harness.protocol.KIND_RB,
            } <= bridge_harness.binary_kinds,
            f"--binary: mv, bs, bfar and rb came as binary frames: kinds {sorted(bridge_harness.binary_kinds)}",
        )

    if args.record:
        pathlib.Path(args.record).write_text("\n".join(recorded) + "\n", encoding="utf-8")

    if args.timings:
        print("\nSlice timings (slowest first):")
        for secs, stem in sorted(timings, reverse=True):
            print(f"  {secs:6.2f}s  {stem}")

    if bridge_harness.failures:
        print(f"\n{len(bridge_harness.failures)} check(s) failed")
        return 1
    passes = bridge_harness.passes
    print(f"{passes} bridge checks passed" + (" (binary frames)" if bridge_harness.BINARY else ""))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
