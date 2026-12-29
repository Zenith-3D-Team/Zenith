"""Headless unit and Lua-bridge tests for tools/request_spikes.py and the Row 0.2 trace sections.

Verifies:
  1. parse_trace_text / read_trace (Duration/Elapsed, optional space before ms, byte offset, path arg)
  2. is_section classification (modules + transport.* vs world.*/bs.*/cb.* sub-sections)
  3. top_worst_ticks (ordering, module share % summing to ~100%, bridge wrapper handling,
     duplicate per-tick entries summed, distinct sections list, fallback without TOTAL)
  4. summarise (backwards-compatible keys + p95/p99 + top_ticks)
  5. --read-log / --top / --json CLI behavior without a live server
  6. Live Lua bridge execution (fake_factorio.lua): zero profiler overhead when profile.active is
     false, and real emission of world.count_check, world.snap_count, world.snap_tiles,
     world.snap_strip, world.snap_frame, world.kept_chunks, and bs.prune under /f3d-profile trace.
"""
from __future__ import annotations

import json
import pathlib
import subprocess
import sys
import tempfile

TOOLS = pathlib.Path(__file__).resolve().parent
ROOT = TOOLS.parent
sys.path.insert(0, str(TOOLS))
import request_spikes as rs  # noqa: E402

failures: list[str] = []
passes = 0


def check(name: str, ok: bool, detail: str = "") -> None:
    global passes
    if ok:
        passes += 1
        print(f"ok   {name}", flush=True)
    else:
        failures.append(name)
        print(f"FAIL {name}" + (f": {detail}" if detail else ""), flush=True)


def _make_tick_lines(
    tick: int,
    entries: list[tuple[str, float]],
    *,
    spaced_ms: bool = False,
    label: str = "Duration",
) -> list[str]:
    unit = " ms" if spaced_ms else "ms"
    out = []
    for name, ms in entries:
        out.append(
            f"  12.345 Script @__factorio-3d-bridge__/scripts/profile.lua:522: "
            f"f3dtrace {tick} {name} {label}: {ms:.3f}{unit}"
        )
    return out


def test_parse_and_read_trace() -> None:
    lines = [
        "   0.001 Factorio 2.1.0",
        "  12.300 f3dgc 100 2 128 0 1 4096 0",
        *_make_tick_lines(100, [("world", 1.50), ("world.snap_strip", 0.90), ("TOTAL", 1.50)], spaced_ms=False),
        *_make_tick_lines(101, [("belt_items", 2.25), ("bs.prune", 0.40), ("TOTAL", 2.25)], spaced_ms=True),
        *_make_tick_lines(102, [("poll", 0.10), ("TOTAL", 0.10)], label="Elapsed"),
    ]
    text = "\n".join(lines) + "\n"
    ticks = rs.parse_trace_text(text)
    check("parse_trace_text parses 3 ticks (ms, ' ms', Elapsed)", sorted(ticks.keys()) == [100, 101, 102], str(ticks))
    check("parse_trace_text preserves section row values", ("world.snap_strip", 0.9) in ticks[100], str(ticks[100]))
    check("parse_trace_text parses spaced ms", ("bs.prune", 0.4) in ticks[101], str(ticks[101]))

    with tempfile.TemporaryDirectory() as td:
        log_path = pathlib.Path(td) / "factorio-current.log"
        log_path.write_text(text, encoding="utf-8")
        full = rs.read_trace(0, path=log_path)
        check("read_trace(0, path=...) reads whole log", sorted(full.keys()) == [100, 101, 102], str(full))
        offset = text.encode("utf-8").index(b"f3dtrace 101")
        tail = rs.read_trace(offset, path=log_path)
        check("read_trace(start, path=...) respects byte offset", sorted(tail.keys()) == [101, 102], str(tail))


def test_is_section_classification() -> None:
    modules = [
        "world", "belt_items", "movers", "gc", "poll", "transport", "bridge", "pkt:sub", "pkt:move",
        "transport.flush", "transport.flush_priority", "transport.end_tick",
    ]
    sections = [
        "world.count_check", "world.snap_count", "world.snap_tiles", "world.snap_strip",
        "world.snap_frame", "world.kept_chunks", "bs.prune", "bs.watch", "bs.load", "bs.scan",
        "belt_sim.kept", "bsc.drop", "bsq.actors", "bse.build", "map.strip", "cb.on_built_entity",
    ]
    bad_mods = [m for m in modules if rs.is_section(m)]
    bad_secs = [s for s in sections if not rs.is_section(s)]
    check("is_section treats top/step/transport.*/pkt:* as modules", not bad_mods, str(bad_mods))
    check("is_section treats world.*/bs.*/belt_sim.*/cb.* as sections", not bad_secs, str(bad_secs))


def test_top_worst_ticks_and_shares() -> None:
    ticks: dict[int, list[tuple[str, float]]] = {}
    # 25 ticks so we can verify default top=20 truncation and strict descending sort.
    for i in range(25):
        t = 1000 + i
        world_ms = 0.50 + i * 0.20
        belt_ms = 0.40 + i * 0.15
        movers_ms = 0.30
        tf_ms = 0.15
        te_ms = 0.10
        gc_ms = 0.25
        poll_ms = 0.05
        total_ms = world_ms + belt_ms + movers_ms + tf_ms + te_ms + gc_ms + poll_ms
        bridge_ms = world_ms + belt_ms + movers_ms + tf_ms + 0.02
        ticks[t] = [
            ("poll", poll_ms),
            ("transport.flush", tf_ms),
            ("world", world_ms),
            ("world.snap_count", round(world_ms * 0.10, 3)),
            ("world.snap_tiles", round(world_ms * 0.15, 3)),
            ("world.snap_strip", round(world_ms * 0.45, 3)),
            ("world.snap_frame", round(world_ms * 0.20, 3)),
            ("world.kept_chunks", round(world_ms * 0.05, 3)),
            ("world.count_check", round(world_ms * 0.03, 3)),
            ("belt_items", belt_ms),
            ("bs.watch", round(belt_ms * 0.50, 3)),
            ("bs.load", round(belt_ms * 0.30, 3)),
            ("bs.prune", round(belt_ms * 0.12, 3)),
            ("movers", movers_ms),
            ("bridge", bridge_ms),
            ("transport.end_tick", te_ms),
            ("gc", gc_ms),
            ("cb.on_built_entity", 0.08),
            ("TOTAL", total_ms),
        ]

    top20 = rs.top_worst_ticks(ticks)
    check("top_worst_ticks defaults to 20 entries", len(top20) == 20, str(len(top20)))
    totals_out = [e["total_ms"] for e in top20]
    check("top_worst_ticks sorted descending by total_ms", totals_out == sorted(totals_out, reverse=True), str(totals_out[:5]))
    worst = top20[0]
    check("worst tick is tick 1024", worst["tick"] == 1024, str(worst["tick"]))
    mod_names = [m["name"] for m in worst["modules"]]
    sec_names = [s["name"] for s in worst["sections"]]
    check("bridge wrapper excluded from modules when children traced", "bridge" not in mod_names, str(mod_names))
    check("bridge wrapper excluded from sections", "bridge" not in sec_names, str(sec_names))
    check("transport.flush and transport.end_tick kept in modules",
          "transport.flush" in mod_names and "transport.end_tick" in mod_names, str(mod_names))
    check("cb.* kept out of modules and in sections",
          "cb.on_built_entity" not in mod_names and "cb.on_built_entity" in sec_names, str(sec_names))
    expected_sections = {
        "world.snap_count", "world.snap_tiles", "world.snap_strip",
        "world.snap_frame", "world.kept_chunks", "world.count_check", "bs.prune",
    }
    check("new trace sections present in sections and absent from modules",
          expected_sections.issubset(set(sec_names)) and not (expected_sections & set(mod_names)),
          f"secs={sec_names} mods={mod_names}")
    share_sum = sum(m["share_pct"] for m in worst["modules"])
    check("module shares sum cleanly to ~100% of TOTAL", 99.5 <= share_sum <= 100.5, f"share_sum={share_sum:.2f}")

    # Duplicate module & section entries in the same tick (e.g. prof034 off: 3x transport, 2x world.snap_strip).
    dup_ticks = {
        2000: [
            ("poll", 0.10),
            ("transport", 0.20),
            ("world", 3.00),
            ("world.snap_strip", 0.80),
            ("world.snap_strip", 0.70),
            ("transport", 0.10),
            ("bridge", 3.35),
            ("transport", 0.20),
            ("gc", 0.40),
            ("TOTAL", 4.00),
        ]
    }
    dup_top = rs.top_worst_ticks(dup_ticks, top=5)
    dup_mods = {m["name"]: m for m in dup_top[0]["modules"]}
    dup_secs = {s["name"]: s for s in dup_top[0]["sections"]}
    check("duplicate transport calls summed in tick",
          dup_mods["transport"]["ms"] == 0.5 and dup_mods["transport"]["share_pct"] == 12.5, str(dup_mods))
    check("duplicate section calls summed in tick",
          dup_secs["world.snap_strip"]["ms"] == 1.5 and dup_secs["world.snap_strip"]["share_pct"] == 37.5, str(dup_secs))
    dup_share = sum(m["share_pct"] for m in dup_top[0]["modules"])
    check("duplicate-call tick module shares sum to 100%", abs(dup_share - 100.0) <= 0.2, str(dup_share))

    # Idle tick with no connected client (bridge has no children -> included in TOTAL and modules).
    idle_ticks = {
        3000: [
            ("poll", 0.10),
            ("bridge", 0.20),
            ("transport.end_tick", 0.05),
            ("gc", 0.15),
            ("TOTAL", 0.50),
        ]
    }
    idle_top = rs.top_worst_ticks(idle_ticks, top=5)
    idle_mods = {m["name"]: m for m in idle_top[0]["modules"]}
    check("idle tick without children retains bridge in modules",
          "bridge" in idle_mods and idle_mods["bridge"]["share_pct"] == 40.0, str(idle_mods))

    # Missing TOTAL fallback.
    no_total = {4000: [("world", 2.0), ("world.snap_frame", 0.8), ("gc", 0.5)]}
    nt_top = rs.top_worst_ticks(no_total, top=5)
    check("missing TOTAL falls back to sum of module ms", nt_top[0]["total_ms"] == 2.5, str(nt_top))

    # summarise includes top_ticks and legacy fields.
    summary = rs.summarise(ticks, top=10)
    for k in ("module_max", "ticks", "worst_ms", "worst_tick", "p50_ms", "p95_ms", "p99_ms",
              "over_5ms", "over_16ms", "top", "top_ticks"):
        check(f"summarise has key '{k}'", k in summary, str(summary.keys()))
    check("summarise respects top arg", len(summary["top_ticks"]) == 10, str(len(summary["top_ticks"])))
    check("summarise empty returns ticks=0 and empty top_ticks",
          rs.summarise({}) == {"ticks": 0, "top_ticks": []}, str(rs.summarise({})))
    check("top_worst_ticks with top=0 returns []", rs.top_worst_ticks(ticks, top=0) == [])


def test_cli_read_log() -> None:
    lines = [
        "   0.001 Factorio 2.1.0",
        *_make_tick_lines(500, [
            ("poll", 0.05), ("transport.flush", 0.20), ("world", 4.50),
            ("world.snap_count", 0.35), ("world.snap_tiles", 0.65),
            ("world.snap_strip", 2.10), ("world.snap_frame", 1.15),
            ("world.kept_chunks", 0.20), ("world.count_check", 0.05),
            ("belt_items", 3.00), ("bs.watch", 1.60), ("bs.prune", 0.40),
            ("bridge", 7.75), ("transport.end_tick", 0.15), ("gc", 0.35),
            ("TOTAL", 8.25),
        ]),
        *_make_tick_lines(501, [
            ("poll", 0.04), ("world", 0.40), ("belt_items", 1.20),
            ("bridge", 1.65), ("gc", 0.16), ("TOTAL", 1.80),
        ]),
    ]
    with tempfile.TemporaryDirectory() as td:
        td_path = pathlib.Path(td)
        log_path = td_path / "walk.log"
        out_json = td_path / "out.json"
        log_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

        proc = subprocess.run(
            [sys.executable, str(TOOLS / "request_spikes.py"),
             "--read-log", str(log_path), "--top", "1", "--json", str(out_json)],
            capture_output=True, text=True, check=False,
        )
        check("CLI --read-log exits 0", proc.returncode == 0, proc.stderr)
        check("CLI prints Top 1 worst ticks table", "Top 1 worst ticks:" in proc.stdout, proc.stdout)
        check("CLI prints worst tick with world share",
              "500" in proc.stdout and "world 4.50 (54.5%)" in proc.stdout, proc.stdout)
        check("CLI prints new sections breakdown",
              "sections:" in proc.stdout and "world.snap_strip" in proc.stdout and "world.snap_frame" in proc.stdout,
              proc.stdout)
        data = json.loads(out_json.read_text(encoding="utf-8"))
        check("CLI --json writes valid summary with top_ticks",
              data["ticks"] == 2 and len(data["top_ticks"]) == 1 and data["top_ticks"][0]["tick"] == 500,
              str(data))

        empty_log = td_path / "empty.log"
        empty_json = td_path / "empty.json"
        empty_log.write_text("0.001 no trace lines here\n", encoding="utf-8")
        proc_empty = subprocess.run(
            [sys.executable, str(TOOLS / "request_spikes.py"),
             "--read-log", str(empty_log), "--json", str(empty_json)],
            capture_output=True, text=True, check=False,
        )
        check("CLI --read-log on empty log exits 0", proc_empty.returncode == 0, proc_empty.stderr)
        check("CLI --read-log on empty log reports no trace lines",
              "No f3dtrace lines found" in proc_empty.stdout, proc_empty.stdout)
        check("CLI --read-log on empty log writes ticks=0 JSON",
              json.loads(empty_json.read_text(encoding="utf-8")) == {"ticks": 0, "top_ticks": []})

        proc_missing = subprocess.run(
            [sys.executable, str(TOOLS / "request_spikes.py"),
             "--read-log", str(td_path / "does_not_exist.log")],
            capture_output=True, text=True, check=False,
        )
        check("CLI --read-log on missing file exits 1", proc_missing.returncode == 1, proc_missing.stdout)


def test_lua_bridge_trace_sections() -> None:
    """Boots the real bridge Lua under fake_factorio.lua to verify zero overhead when off and
    exact f3dtrace emission of every new section when /f3d-profile trace is active."""
    sys.path.insert(0, str(TOOLS / "mod_tests"))
    import bridge_harness as bh  # noqa: E402

    bh.fresh_world()
    lua = bh.lua
    g = bh.g
    F = bh.F

    # Spawn a small patch of buildings and belts in chunks (0, 0) and (1, 0) so snapshots,
    # count_check, kept_step, and belt_sim prune_step all have real work.
    for i in range(12):
        bh.spawn("assembling-machine-1", 4 + (i % 6) * 3, 4 + (i // 6) * 3)
    for i in range(6):
        bh.spawn("transport-belt", 2 + i, 18, direction=4)
    bh.spawn("transport-belt", 34, 4, direction=4)

    # Disable count_backoff so count_check runs deterministically every count_interval ticks.
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "count_backoff off"}))
    bh.send({"t": "hello", "v": 1, "sid": "trace-test", "w": 0, "z": 0, "bl": 1, "bs": 1, "lv": 1})
    bh.tick(30)

    # 1) Zero-overhead check while profile.active is false.
    prof_active = bool(lua.eval('package.loaded["scripts.profile"].active'))
    check("lua: profile.active is false by default", not prof_active)
    profs_before = int(F.profilers)
    bh.send({"t": "focus", "x": 16 * 256, "y": 16 * 256, "r": 64})
    bh.send({"t": "sub", "c": [[0, 0], [1, 0]]})
    bh.tick(15)
    # Drop (1, 0) so kept_step runs, and shift focus far away so belt_sim prunes belts.
    bh.send({"t": "sub", "c": [[0, 0]]})
    bh.send({"t": "focus", "x": 500 * 256, "y": 500 * 256, "r": 64})
    bh.tick(20)
    profs_after = int(F.profilers)
    check("lua: zero profilers created when profile.active is false",
          profs_after == profs_before, f"before={profs_before} after={profs_after}")

    # 2) Capture raw f3dtrace entries emitted by profile.flush_trace while /f3d-profile trace runs.
    lua.execute("""
      _TEST_TRACE_LINES = {}
      local orig_log = log
      log = function(msg)
        if type(msg) == "table" and msg[2] == "f3dtrace " then
          _TEST_TRACE_LINES[#_TEST_TRACE_LINES + 1] =
            "f3dtrace " .. tostring(msg[3]) .. " " .. tostring(msg[5]) .. " Duration: 0.250ms"
        end
        return orig_log(msg)
      end
    """)

    # Move back, load belts & chunk (1, 0), snapshot (1, 0)'s rev & count, then enable tracing
    # and subscribe with fresh chunk (0, 0) + cached chunk (1, 0) (`same`), then drop (0, 0)
    # for kept_step and walk away so belt_sim runs prune_step (bs.prune).
    bh.send({"t": "focus", "x": 16 * 256, "y": 16 * 256, "r": 64})
    bh.send({"t": "sub", "c": [[1, 0]]})
    bh.tick(20)
    have_info = bh.to_py(lua.eval("""
      (function()
        local s = storage.f3d
        local sent = s and s.sent and s.sent["1,0"]
        if sent then return {sent.si, 1, 0, sent.rv, sent.n} end
        return nil
      end)()
    """))
    check("lua: captured sent revision/count for same-check test", have_info is not None, str(have_info))
    bh.send({"t": "sub", "c": []})
    bh.tick(2)
    bh.take()
    storage_keys_before = set(bh.to_py(lua.eval("""
      (function()
        local out = {}
        for k in pairs(storage) do out[#out + 1] = tostring(k) end
        return out
      end)()
    """)))

    F.commands["f3d-profile"](lua.table_from({"name": "f3d-profile", "parameter": "trace 120"}))
    sub_msg: dict = {"t": "sub", "c": [[0, 0], [1, 0]]}
    if have_info:
        sub_msg["h"] = [have_info]
    bh.send(sub_msg)
    bh.tick(25)
    msgs_after_sub = bh.take()
    check("lua: cached chunk answered with 'same' under world.snap_count",
          any(m.get("t") == "chunk" and m.get("cx") == 1 and m.get("cy") == 0 and "same" in m for m in msgs_after_sub),
          str([m for m in msgs_after_sub if m.get("t") == "chunk"]))
    # Drop (0, 0) -> triggers world.kept_chunks on the next tick.
    bh.send({"t": "sub", "c": [[1, 0]]})
    # Move focus far away -> triggers belt_sim scan + take_scan + prune_step (bs.prune).
    bh.send({"t": "focus", "x": 600 * 256, "y": 600 * 256, "r": 64})
    bh.tick(30)
    F.commands["f3d-profile"](lua.table_from({"name": "f3d-profile", "parameter": "trace 0"}))
    storage_keys_after = set(bh.to_py(lua.eval("""
      (function()
        local out = {}
        for k in pairs(storage) do out[#out + 1] = tostring(k) end
        return out
      end)()
    """)))
    check("lua: profiling trace adds no top-level storage keys",
          storage_keys_after == storage_keys_before, f"added={storage_keys_after - storage_keys_before}")

    trace_lines = bh.to_py(g._TEST_TRACE_LINES)
    text = "\n".join(trace_lines) + "\n"
    parsed = rs.parse_trace_text(text)
    seen_names = {name for rows in parsed.values() for name, _ in rows}
    required_sections = [
        "world.count_check",
        "world.snap_count",
        "world.snap_tiles",
        "world.snap_strip",
        "world.snap_frame",
        "world.kept_chunks",
        "bs.prune",
    ]
    for sec in required_sections:
        check(f"lua: f3dtrace emits section '{sec}'", sec in seen_names, f"seen={sorted(seen_names)}")

    # End-to-end: request_spikes.top_worst_ticks classifies all emitted new sections under `sections`
    # and never under `modules`.
    top = rs.top_worst_ticks(parsed, top=len(parsed))
    all_mod_names = {m["name"] for entry in top for m in entry["modules"]}
    all_sec_names = {s["name"] for entry in top for s in entry["sections"]}
    check("lua->python: all new sections classified under sections only",
          set(required_sections).issubset(all_sec_names) and not (set(required_sections) & all_mod_names),
          f"overlap={set(required_sections) & all_mod_names}")


def main() -> int:
    test_parse_and_read_trace()
    test_is_section_classification()
    test_top_worst_ticks_and_shares()
    test_cli_read_log()
    test_lua_bridge_trace_sections()
    print(f"\n{passes} passed, {len(failures)} failed", flush=True)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
