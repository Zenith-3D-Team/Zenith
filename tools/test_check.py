#!/usr/bin/env python3
"""Verify tools/check.py's unified TESTS/MANUAL registry covers every test file and key plan() triggers.

    python tools/test_check.py
"""
from __future__ import annotations

import builtins
import contextlib
import io
import json
import os
import pathlib
import symtable
import sys
import tempfile
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import check  # noqa: E402

failures: list[str] = []


def globals_of(source: str) -> tuple[set[str], set[str]]:
    """(the globals this code reads, those it makes), its functions' too."""
    reads: set[str] = set()
    makes: set[str] = set()

    def walk(table: symtable.SymbolTable) -> None:
        module = table.get_type() == "module"
        for symbol in table.get_symbols():
            if module or symbol.is_global():
                if symbol.is_referenced():
                    reads.add(symbol.get_name())
                if symbol.is_assigned() or symbol.is_imported() or module and symbol.is_namespace():
                    makes.add(symbol.get_name())
        for child in table.get_children():
            walk(child)

    walk(symtable.symtable(source, "slice", "exec"))
    return reads, makes


def verify(cond: bool, what: str) -> None:
    if cond:
        print(f"ok   {what}")
    else:
        failures.append(what)
        print(f"FAIL {what}")


def main() -> int:
    # 0. Every Godot test pinned to Geometry detail Full unless its entry sets its own (no PC settings in results).
    pinned = check.pin_godot_args(["-s", "res://tests/x_test.gd"])
    verify(pinned[-2:] == ["--", "--geometry-detail=full"], f"a Godot test without user args gets -- --geometry-detail=full ({pinned})")
    pinned = check.pin_godot_args(["-s", "res://tests/x_test.gd", "--", "--only=a"])
    verify(pinned == ["-s", "res://tests/x_test.gd", "--", "--only=a", "--geometry-detail=full"], f"after its own user args ({pinned})")
    pinned = check.pin_godot_args(["-s", "res://tests/x_test.gd", "--", "--geometry-detail=light"])
    verify(pinned.count("--geometry-detail=light") == 1 and "--geometry-detail=full" not in pinned, f"its own detail kept ({pinned})")

    # 1. Registry shape & uniqueness across --all both
    all_both = check.all_checks("both")
    names = [c.name for c in all_both]
    verify(len(names) == len(set(names)), f"unique check names in all_checks('both') ({len(names)} checks)")

    manual_keys = {str(k) for k in check.MANUAL}
    gd_tests = sorted(p.name for p in (ROOT / "client" / "tests").glob("*_test.gd"))
    py_tests = sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / "tools").rglob("test_*.py"))

    # Every Godot test must be accounted for in TESTS (target stem) or MANUAL.
    godot_targets = {
        pathlib.Path(e.target).stem
        for e in check.TESTS
        if e.suite == "godot" and e.kind in ("godot_script", "godot_scene")
    }
    unaccounted_gd = [
        g for g in gd_tests
        if g[:-3] not in godot_targets and g not in manual_keys and g[:-3] not in manual_keys
    ]
    verify(not unaccounted_gd, f"all {len(gd_tests)} client/tests/*_test.gd accounted for (missing: {unaccounted_gd})")

    # No MANUAL test may leak into all_checks("godot").
    all_gd_cmds = " ".join(" ".join(c.command) for c in check.all_checks("godot"))
    leaked_manual = [m for m in sorted(manual_keys) if m in all_gd_cmds or pathlib.Path(m).stem in all_gd_cmds]
    verify(not leaked_manual, f"no MANUAL test in all_checks('godot') (leaked: {leaked_manual})")

    # Every MANUAL entry must still exist on disk.
    missing_manual = [
        m for m in sorted(manual_keys)
        if not ((ROOT / "client" / "tests" / m).exists() or (ROOT / m).exists())
    ]
    verify(not missing_manual, f"all MANUAL entries exist on disk (missing: {missing_manual})")

    # Every Python test under tools/**/test_*.py must be in TESTS or MANUAL.
    py_targets = {e.target for e in check.TESTS if e.kind == "py"}
    unaccounted_py = [p for p in py_tests if p not in py_targets and p not in manual_keys]
    verify(not unaccounted_py, f"all {len(py_tests)} tools/**/test_*.py accounted for (missing: {unaccounted_py})")

    all_fast_or_gd = {c.name for c in check.all_checks("both")}
    expected_auto_py = {
        e.name for e in check.TESTS
        if e.kind == "py" and e.suite in ("fast", "godot") and (ROOT / e.target).exists() and not check.not_here(e)
    }
    verify(expected_auto_py <= all_fast_or_gd, f"all existing Python tests appear in all_checks('both'): missing {sorted(expected_auto_py - all_fast_or_gd)}")

    # CI's job for the fast suites has no Godot: what needs one is in the other job.
    without = [e.name for e in check.TESTS if e.kind == "py" and e.suite == "fast" and (ROOT / e.target).is_file()
               and "needs Godot" in "".join((ROOT / e.target).read_text(encoding="utf-8").splitlines(True)[:40])]
    verify(not without, f"no fast suite needs Godot ({without})")

    # What isn't published is skipped in the public source with a line that says so, and is a failure in the working repository.
    private = [e for e in check.TESTS if e.private]
    # One that needs a window is run by hand alone: every run it belongs to says so, everywhere.
    windows = [f"skipped {e.name}: NOT RUN, it needs a window: python {e.target}" for e in check.TESTS if e.window]
    verify(any("shader_compile" in line for line in windows) and set(windows) <= set(check.skipped_checks("both"))
           and not {e.name for e in check.TESTS if e.window} & {c.name for c in check.all_checks("both")}, f"a check with a window is said to be not run ({windows})")
    _checks, told = check.plan(["client/shaders/water.gdshader"], None, False)
    verify(any("shader_compile" in str(line) for line in told), f"also when only a shader changed ({told})")
    verify({"launcher", "test_agent_skills", "test_eval_instructions", "test_run_tests_skill"} <= {e.name for e in private}, "checks of unpublished files are marked")
    with tempfile.TemporaryDirectory() as tmp, mock.patch.object(check, "REPO", pathlib.Path(tmp)), \
            mock.patch.object(check, "python_path", return_value="python"):
        said = check.skipped_checks("both")
        here = {c.name for c in check.all_checks("both")}
        verify(len(said) == len(private) + len(windows) and all(any(line.startswith(f"skipped {e.name}: ") and e.private in line for line in said) for e in private),
               f"public source: each is skipped with its reason ({said})")
        verify(here == {e.name for e in check.TESTS if not e.private and not e.window and e.suite in ("fast", "godot")}, "public source: nothing else is skipped, also when its file is gone")
        checks, notes = check.select_by_name("launcher")
        verify(checks == [] and notes == [line for line in said if line.startswith("skipped launcher:")], f"asked for by name it says why ({notes})")
        for e in private:
            (pathlib.Path(tmp) / e.private).parent.mkdir(parents=True, exist_ok=True)
            (pathlib.Path(tmp) / e.private).write_text("")
        verify(check.skipped_checks("both") == windows, "public source: one whose file is there runs")
        for e in private:
            (pathlib.Path(tmp) / e.private).unlink()
        (pathlib.Path(tmp) / "AGENTS.md").write_text("")
        verify(check.skipped_checks("both") == windows and {e.name for e in private} <= {c.name for c in check.all_checks("both")},
               "working repository: nothing is skipped, a missing file fails")
    out = io.StringIO()
    with contextlib.redirect_stdout(out), mock.patch.dict(os.environ):
        os.environ.pop("GITHUB_ACTIONS", None)
        os.environ.pop("GITHUB_STEP_SUMMARY", None)
        check.report_all("both", [(check.Check("a", []), "passed", 1.0, ""), (check.Check("b", []), "failed", 1.0, "FAIL x")], 2.0, ["skipped c: why"])
    verify(check.parts_not_run("a\nNOT RUN: the real files, no install\n is NOT RUN\nPASS") == "NOT RUN: the real files, no install",
           "what a passed check left out is read from its lines")
    left_out = io.StringIO()
    with contextlib.redirect_stdout(left_out), mock.patch.dict(os.environ):
        os.environ.pop("GITHUB_ACTIONS", None)
        os.environ.pop("GITHUB_STEP_SUMMARY", None)
        check.report_all("both", [(check.Check("a", []), "passed", 1.0, "NOT RUN: the real files"), (check.Check("b", []), "passed", 1.0, "")], 2.0)
    verify("2 of 2 passed in 2 s; partly NOT RUN: a\n" in left_out.getvalue() and "NOT RUN: the real files" in left_out.getvalue(),
           f"a passed check's left out part stands in the table and the last line ({left_out.getvalue()!r})")
    verify("skipped c: why" in out.getvalue() and "1 of 2 passed in 2 s, 1 skipped: failed b" in out.getvalue(), f"the table has both the skipped and the failed ({out.getvalue()!r})")

    wants = {line.split("==")[0].strip().lower() for line in (ROOT / "requirements-dev.txt").read_text(encoding="utf-8").splitlines()}
    verify({"lupa", "gdtoolkit", "numpy", "pillow"} <= wants, f"requirements-dev.txt has what the checks import ({sorted(wants)})")

    # 2. Key changed-file triggers in plan()
    def planned(files: list[str], *, done: bool = False) -> set[str]:
        checks, _ = check.plan(files, None, done)
        return {c.name for c in checks}

    wire_plan = planned(["client/scripts/net/wire_decode.gd"])
    verify(
        {"gdparse", "bridge_fuzz_test", "bridge_queue_stress_test", "wire_decode_native_test", "test_protocol_sync"} <= wire_plan,
        f"wire_decode.gd plan: {sorted(wire_plan)}",
    )

    msg_plan = planned(["client/scripts/net/message_decode.gd"])
    verify(
        {"gdparse", "bridge_fuzz_test", "bridge_queue_stress_test"} <= msg_plan,
        f"message_decode.gd plan: {sorted(msg_plan)}",
    )

    native_plan = planned(["client/native/belt_sim/src/belt_sim_native.cpp"])
    verify(
        {
            "belt_sim_native_test",
            "belt_sim_replay split_wait hints on",
            "belt_sim_replay split_wait hints off",
        } <= native_plan,
        f"belt_sim_native.cpp plan: {sorted(native_plan)}",
    )

    session_plan = planned(["mod/factorio-3d-bridge/scripts/session.lua"])
    verify(
        {"test_bridge", "test_bridge --binary", "test_fuzz", "test_binary", "test_protocol_sync"} <= session_plan,
        f"session.lua plan: {sorted(session_plan)}",
    )

    health_plan = planned(["tools/code_health.py"])
    verify("test_code_health" in health_plan, f"tools/code_health.py plan: {sorted(health_plan)}")

    check_plan = planned(["tools/check.py"])
    verify({"test_check", "test_godot_logs"} <= check_plan, f"tools/check.py plan: {sorted(check_plan)}")

    # 3. Repaired tests moved out of MANUAL into --all godot, and AREAS plan() mappings.
    verify(
        manual_keys == {"udp_burst_test.gd", "belt_quick_test.gd", "tools/test_profile.py", "tools/test_telemetry.py"},
        f"MANUAL holds only udp_burst_test.gd, belt_quick_test.gd and helpers tools/test_profile.py, tools/test_telemetry.py (got {sorted(manual_keys)})",
    )
    verify(
        {"char_lod_zoom_test", "cliff_fit_test", "profiler_overlay_test"} <= godot_targets,
        f"repaired tests in --all godot: {sorted({'char_lod_zoom_test', 'cliff_fit_test', 'profiler_overlay_test'} & godot_targets)}",
    )
    verify("char_lod_zoom_test" in planned(["client/scripts/world/ao_zoom.gd"]), "ao_zoom.gd -> char_lod_zoom_test")
    verify("cliff_fit_test" in planned(["client/scripts/world/ground_height.gd"]), "ground_height.gd -> cliff_fit_test")
    verify("profiler_overlay_test" in planned(["client/scripts/debug/debug_overlay.gd"]), "debug_overlay.gd -> profiler_overlay_test")

    verify(hasattr(check, "AREAS") and len(check.AREAS) >= 8, f"AREAS mapping defined ({len(getattr(check, 'AREAS', []))} areas)")
    verify("ui_test map" in planned(["client/scripts/ui/factorio/map_view.gd"]), "map_view.gd -> ui_test map")
    verify("ui_test space" in planned(["client/scripts/ui/factorio/space_map.gd"]), "space_map.gd -> ui_test space")
    verify("ui_test planners" in planned(["client/scripts/ui/factorio/planner_ui.gd"]), "planner_ui.gd -> ui_test planners")
    verify("ui_test circuits" in planned(["client/scripts/ui/factorio/circuit_panel.gd"]), "circuit_panel.gd -> ui_test circuits")
    verify("ui_test ui" in planned(["client/scripts/ui/factorio/crafting_panel.gd"]), "crafting_panel.gd -> ui_test ui")
    verify("inventory_first_open_test" in planned(["client/scripts/ui/factorio/crafting_panel.gd"]),
           "crafting_panel.gd -> inventory_first_open_test too (with_area)")
    verify("ui_test ui" in planned(["client/scripts/ui/hud.gd"]), "hud.gd -> ui_test ui")
    verify("ui_test backdrop" in planned(["client/scripts/menu/menu_background.gd"]), "menu_background.gd -> ui_test backdrop")
    verify("ui_test menu" in planned(["client/scripts/menu/front_end.gd"]), "front_end.gd -> ui_test menu")
    # (A version number set back left 115_version_step red on main: the run of what changed had not picked it.)
    verify(any(n.startswith("test_bridge") for n in planned(["mod/factorio-3d-bridge/info.json"])), "info.json -> test_bridge")
    verify("ui_test player" in planned(["client/scripts/player/camera_rig.gd"]), "camera_rig.gd -> ui_test player")
    verify("ui_test debug" in planned(["client/scripts/debug/render_stats.gd"]), "render_stats.gd -> ui_test debug")
    verify("ui_test fx" in planned(["client/scripts/fx/lightning.gd"]), "lightning.gd -> ui_test fx")
    verify("ui_test world" in planned(["client/scripts/world/behind_cull.gd"]), "behind_cull.gd -> ui_test world")
    verify("ui_test shaders" in planned(["client/shaders/water.gdshader"]), "water.gdshader -> ui_test shaders")
    verify("ui_test contact" in planned(["client/scripts/world/contact_shade.gd"]), "contact_shade.gd -> ui_test contact")
    verify("belt_sim_native_test" in planned(["client/scripts/native_library.gd"]), "native_library.gd -> belt_sim_native_test")
    verify("ui_test world" not in planned(["client/scripts/world/far_chunks.gd"]), "far_chunks.gd uses dedicated tests without ui_test world fallback")

    import pathlib as _pl
    import re as _re
    ui_test_src = (_pl.Path(__file__).resolve().parent.parent / "client" / "tests" / "ui_test.gd").read_text(encoding="utf-8")
    order_match = _re.search(r"const\s+SECTION_ORDER[^=]*=\s*\[(.*?)\]", ui_test_src, _re.S)
    verify(order_match is not None, "SECTION_ORDER found in client/tests/ui_test.gd")
    if order_match is not None:
        valid_sections = set(_re.findall(r'"([^"]+)"', order_match.group(1)))
        for label, _globs, only, _full in check.AREAS:
            if not label.startswith("ui_test") or not only:
                continue
            for sec in only.split(","):
                verify(sec in valid_sections, f"AREAS {label!r} section {sec!r} in ui_test.gd SECTION_ORDER")

    # 4. SYSTEM_AREAS coverage, serial/slow classification, downstream expansion, --fast, --area, --name, --bridge-only
    valid_areas = set(check.SYSTEM_AREAS)
    verify(len(valid_areas) == 16, f"SYSTEM_AREAS defines 16 areas (got {len(valid_areas)})")
    untagged = [e.name for e in check.TESTS if not e.areas]
    verify(not untagged, f"every TestEntry has >= 1 area tag (missing: {untagged})")
    bad_areas = [(e.name, [a for a in e.areas if a not in valid_areas]) for e in check.TESTS if any(a not in valid_areas for a in e.areas)]
    verify(not bad_areas, f"all TestEntry area tags exist in SYSTEM_AREAS (bad: {bad_areas})")
    empty_areas = [a for a in sorted(valid_areas) if not any(a in e.areas for e in check.TESTS)]
    verify(not empty_areas, f"every SYSTEM_AREA has >= 1 test (empty: {empty_areas})")

    # All wall-clock / flaky / non-isolated checks must stay serial=True so -j never corrupts timing or user://.
    by_name = {e.name: e for e in check.TESTS}
    must_be_serial = [
        "alt_perf_test", "anim_sweep_perf_test", "bridge_coalesce_scan_test", "bridge_fuzz_test",
        "chunk_build_native_test", "hover_first_build_test", "inserter_ingest_native_test",
        "item_scene_reads_test", "job_pool_test", "lod_cache_invalidate_test", "lod_mesher_test",
        "model_load_test", "model_make_steps_test", "mover_burst_perf_test", "rail_avoid_test",
        "slots_lag_test", "sound_decode_test", "stutter_probe_reads_test",
        "mover_skip_still_test", "megabase_prio_test", "fluids_burner_scan_test", "dh_sections_test",
        "ui_test", "factorio_keys_test", "switches_test", "robot_items_test",
    ]
    non_serial = [n for n in must_be_serial if not by_name[n].serial]
    verify(not non_serial, f"timing/flaky/non-isolated checks are marked serial=True (missing: {non_serial})")

    proto_checks, _ = check.select_by_area("protocol")
    verify({"test_protocol_sync", "bridge_fuzz_test", "wire_decode_native_test"} <= {c.name for c in proto_checks},
           "select_by_area('protocol') includes protocol sync, fuzz, and wire decode")
    belt_fast, belt_notes = check.select_by_area("belts", fast=True)
    verify("belt_sim_native_test" not in {c.name for c in belt_fast} and any("deferred" in n for n in belt_notes),
           "select_by_area('belts', fast=True) defers slow belt_sim_native_test")
    glob_checks, _ = check.select_by_name("test_check,test_protocol_sync")
    verify({c.name for c in glob_checks} == {"test_check", "test_protocol_sync"},
           "select_by_name('test_check,test_protocol_sync') matches exact subset")

    world_down, world_notes = check.plan(["client/scripts/world/world.gd"], None, False, downstream=True)
    world_down_names = {c.name for c in world_down}
    verify({"chunk_build_native_test", "zoom_lod_test", "inserter_rest_index_test"} <= world_down_names
           and any("downstream" in n for n in world_notes),
           f"plan(world.gd, downstream=True) expands downstream consumers: {sorted(world_down_names)}")

    bridge_checks, bridge_notes = check.plan(
        ["mod/factorio-3d-bridge/scripts/session.lua"], None, False,
        downstream=True, fast=True, bridge_only="22_eprops_parts",
    )
    tb = next((c for c in bridge_checks if c.name == "test_bridge"), None)
    verify(tb is not None and tb.command[-2:] == ["--only", "22_eprops_parts"] and not tb.slow,
           f"--bridge-only injects --only and marks test_bridge fast: {tb}")
    verify("bridge_fuzz_test" in {c.name for c in bridge_checks},
           "session.lua + --downstream expands to bridge_fuzz_test")

    # 5. Modular test_bridge.py slice resolution
    sys.path.insert(0, str(ROOT / "tools" / "mod_tests"))
    import test_bridge  # noqa: E402
    all_slices = test_bridge.slice_files()
    numbers = [int(p.stem.split("_")[0]) for p in all_slices]
    verify(numbers == sorted(numbers) and numbers[-1] >= 100, f"test_bridge runs the parts by number, 100 and up too: {numbers[-3:]}")
    no_area = [p.stem for p in all_slices if not test_bridge._areas_for(p.stem)]
    verify(not no_area, f"every bridge slice stands in an area of BRIDGE_AREAS, or --area never runs it: {no_area}")
    s_only, s_sel, s_pre = test_bridge.resolve_slices(all_slices, ["22_eprops_parts"], None)
    verify([p.stem for p in s_only] == ["22_eprops_parts"] and s_pre == [],
           f"test_bridge 22_eprops_parts is standalone: {[p.stem for p in s_only]}")
    s_sched, _, s_sched_pre = test_bridge.resolve_slices(all_slices, ["39_belt_sched_noread"], None)
    verify([p.stem for p in s_sched] == ["34_belt_sched", "39_belt_sched_noread"] and s_sched_pre == ["34_belt_sched"],
           f"test_bridge 39_belt_sched_noread pulls helper prereq 34_belt_sched: {[p.stem for p in s_sched]}")

    # 6. The bridge suite's shards: together exactly the unsplit run's parts, each in one shard, what goes on in another
    # part's world in the same one and what uses another's helpers with that slice, whatever the number of shards.
    whole = [p.stem for p in all_slices] + [test_bridge.UPS_TESTS]
    fresh = {p.stem: test_bridge._fresh(p) for p in all_slices}
    for n in (1, 2, check.BRIDGE_SHARDS, 40, 200):
        with_helpers = test_bridge.shards(all_slices, n)
        parts = [own for own, _helpers in with_helpers]
        got = [s for part in parts for s in part]
        verify(len(parts) == n and sorted(got) == sorted(whole),
               f"{n} bridge shard(s) hold every part once: missing {sorted(set(whole) - set(got))}, more than once {sorted({s for s in got if got.count(s) > 1})}")
        verify(all([s for s in whole if s in part] == part for part in parts), f"{n} bridge shard(s): each in the suite's order")
        at = {s: i for i, part in enumerate(parts) for s in part}
        apart = [s for before, s in zip(whole, whole[1:-1]) if not fresh[s] and at.get(s) != at.get(before)]
        verify(not apart, f"{n} bridge shard(s): a part away from the one it goes on from: {apart}")
        lacking = [f"{s}: {h}" for own, helpers in with_helpers for s in own for h in test_bridge.SLICE_REQUIRES.get(s, ())
                   if h not in own and h not in helpers]
        verify(not lacking, f"{n} bridge shard(s): a part without the slice whose helpers it uses: {lacking}")
    # A name a slice takes from one before it that a shard may lack: it would stop there (or, worse, find another value).
    made = globals_of((ROOT / "tools" / "mod_tests" / "bridge_harness.py").read_text(encoding="utf-8"))[1] | set(dir(builtins)) | {"__file__"}
    names = {p.stem: globals_of(p.read_text(encoding="utf-8")) for p in all_slices}
    group_of = {s: group for group in test_bridge.shard_units(all_slices) for s in group}
    borrowed = []
    for stem, (reads, own_makes) in names.items():
        before = [s for s in whole[:whole.index(stem)] if s in names]
        with_it = {*group_of[stem], *test_bridge._helpers([stem])}
        for name in sorted(reads - own_makes):
            makers = [s for s in before if name in names[s][1]]
            here = [s for s in makers if s in with_it]
            if not here and name not in made or here and makers[-1] != here[-1]:
                borrowed.append(f"{stem} reads {name}, which {makers[-1] if makers else 'no slice before it'} makes")
    verify(not borrowed, "bridge slices use only the harness's names, their group's and their helpers' (else put the name in "
                         f"bridge_harness.py or the slice in SLICE_REQUIRES): {borrowed}")
    unknown = sorted({*test_bridge.PART_SECONDS, test_bridge.BINARY_KINDS_PART} - set(whole))
    verify(not unknown, f"test_bridge.PART_SECONDS and BINARY_KINDS_PART name parts that are gone: {unknown}")

    py_checks = [e.to_check("py") for e in check.TESTS if e.name.startswith("test_bridge")]
    split = check.bridge_shards(py_checks, 4)
    n = check.BRIDGE_SHARDS
    for extra in ([], ["--binary"]):
        want = [["py", "tools/mod_tests/test_bridge.py", *extra, "--shard", f"{i}/{n}"] for i in range(1, n + 1)]
        verify([c.command for c in split if "--shard" in c.command and ("--binary" in c.command) == bool(extra)] == want,
               f"with --jobs the bridge suite {extra} runs as all of its {n} shards")
    verify([c.name for c in check.bridge_shards(py_checks, 1)] == [c.name for c in py_checks], "one check at a time: the bridge suite whole")
    check._apply_bridge_only(py_checks, "22_eprops_parts")
    verify(not any("--shard" in c.command for c in check.bridge_shards(py_checks, 4)), "--bridge-only: chosen slices aren't split")

    # A change of the mod runs the slices that can reach it (bridge_cover.py): by a made-up file and its map, then the real one.
    import bridge_cover
    old = """local M = {}
local LIMIT = 5
M.OPTIONS = { a = 1 }

local function inner(x)
  return x < LIMIT
end

function M.first(x)
  local y = x
  return inner(y)
end

function M.second()
  return 2
end

return M
"""
    kept = {"functions": [[5, 7, "3"], [9, 12, "1"], [14, 16, "4"]]}
    for name, a, b, want in (
            ("a line of a function", "return 2", "return 3", 4),
            ("a line put into one", "  local y = x\n", "  local y = x\n  y = y + 1\n", 1),
            ("a line taken out", "  local y = x\n", "", 1),
            ("the constant a function names", "LIMIT = 5", "LIMIT = 6", 3),
            ("a table of options", "a = 1", "a = 2", None),
            ("a comment", "  return 2\n", "  -- two\n  return 2\n", 0),
            ("a new function nobody calls", "function M.second()", "local function new(v)\n  return v\nend\n\nfunction M.second()", 0),
            ("a new function after another", "  return 2\nend\n", "  return 2\nend\n\nfunction M.third()\n  return 3\nend\n", 0),
            ("a new function in the place of one there", "return M\n", "function M.first()\n  return 0\nend\nreturn M\n", None),
            ("another line outside the functions", "return M\n", "M.OPTIONS.a = 7\nreturn M\n", None)):
        verify(old.count(a) == 1, f"bridge_cover test: {a!r} is there once")
        got = bridge_cover._file_reach(kept, old, old.replace(a, b), old)
        verify(got == want, f"bridge_cover: {name} is reached by slices {want} (bits): {got}")
    since = old.replace("local M = {}\n", "local M = {}\nlocal added = 1\n\n")  # (the file has changed since the map was made)
    verify(bridge_cover._file_reach(kept, since, since.replace("return 2", "return 3"), old) == 4, "bridge_cover: a line that moved since the map")
    verify(bridge_cover._file_reach(kept, since, since.replace("added = 1", "added = 2"), old) == 0, "bridge_cover: a constant nobody names")
    kept_now = json.loads(bridge_cover.MAP.read_text(encoding="utf-8"))
    verify(kept_now["parts"] == sorted(kept_now["parts"]) and test_bridge.UPS_TESTS in kept_now["parts"], "bridge_cover.json names its parts")
    for files, want in ((["tools/mod_tests/fake_factorio.lua"], None), (["mod/factorio-3d-bridge/settings.lua"], []),
                        (["tools/mod_tests/bridge_world/53_alt_now.py"], ["53_alt_now", "53_pip_area"])):
        got, why = bridge_cover.parts_for(files, "HEAD", {**kept_now, "slices": {p.stem: bridge_cover.blob_of(bridge_cover.text_of(p)) for p in all_slices}})
        verify(got == want, f"bridge_cover.parts_for({files}): {want}: {got} ({why})")
    runs = test_bridge.deal(all_slices, ["53_pip_area", "47_hand_puts", "40_belt_sched_mach_noread", test_bridge.UPS_TESTS], 3)
    verify(sorted(sum(runs, [])) == ["40_belt_sched_mach_noread", "47_hand_puts", "53_pip_area", test_bridge.UPS_TESTS], f"deal() keeps every chosen part once: {runs}")

    with mock.patch.object(check, "git", lambda *a: "docs/RUNNING.md" if a[0] == "diff" else "client/tests/belt_v2_x_test.gd.uid\ntools/new.py"):
        verify(check.changed_files("HEAD") == ["docs/RUNNING.md", "tools/new.py"], "changed_files: not the .uid files Godot's import made")

    # 7. with_lock.py's shared hold is no window test: check.py started through it ran "beside" itself, one check at a time.
    with tempfile.TemporaryDirectory() as tmp:
        lock = pathlib.Path(tmp) / "art-src" / "alt" / "runs" / "window.lock"
        lock.parent.mkdir(parents=True)
        for text, held in ((f"perf-shared t0=1 pid {os.getpid()}", False), (f"belt-truth pid {os.getpid()}", True)):
            lock.write_text(text)
            verify(check.window_lock_held(pathlib.Path(tmp)) is held, f"window_lock_held with {text.split()[0]!r} in the lock: {held}")

    # 8. A failed check's log names the case that failed, not only how many did.
    for output, want in (
        ("...E\nERROR: test_x (t.Runners.test_x)\nTraceback (most recent call last):\n  File \"x\"\nPermissionError: [WinError 32] held\n\nFAILED (errors=1)",
         ["ERROR: test_x (t.Runners.test_x)", "PermissionError: [WinError 32] held", "FAILED (errors=1)"]),
        ("ok    core_test  8 s\nFAIL  speed_test  43.2 s  36 passed, 1 failed\n      FAIL  closing doesn't wait\nERROR: Invalid Task ID\n1 failed in 90 s",
         ["FAIL  speed_test  43.2 s  36 passed, 1 failed", "      FAIL  closing doesn't wait"]),
        ("one\ntwo", ["one", "two"])):
        verify(check.why_failed(output) == want, f"why_failed names the case: {check.why_failed(output)}")

    if failures:
        print(f"{len(failures)} check registry test(s) failed")
        return 1
    print(f"all check registry tests passed ({len(gd_tests)} GD, {len(py_tests)} PY, {len(manual_keys)} MANUAL)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
