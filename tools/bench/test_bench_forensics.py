#!/usr/bin/env python3
"""Unit and real-artifact tests for Zenith benchmarking, forensics, and hillclimbing tools."""
from __future__ import annotations

import json
import math
import pathlib
import re
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest

BENCH_DIR = pathlib.Path(__file__).resolve().parent
ROOT = BENCH_DIR.parents[1]
sys.path.insert(0, str(BENCH_DIR))

import bench_vet  # noqa: E402
import hillclimb_log  # noqa: E402
import trace_forensics  # noqa: E402

PYTHON = sys.executable


def _main_checkout() -> pathlib.Path:
    try:
        proc = subprocess.run(
            ["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
            cwd=ROOT,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=5,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            return pathlib.Path(proc.stdout.strip()).parent
    except (OSError, subprocess.SubprocessError):
        pass
    return ROOT


def _make_zenith_probe_row(
    frame_ms: float,
    *,
    process_ms: float = 4.0,
    subsystems: dict[str, float] | None = None,
    phases: dict[str, float] | None = None,
    tick: int = 1000,
) -> list:
    row = [0.0] * 21
    row[0] = frame_ms
    row[6] = 1.2
    row[7] = 3.5
    row[8] = 0
    row[9] = 10.0
    row[10] = -5.0
    row[11] = tick
    row[12] = process_ms
    row[13] = 0.05
    row[14] = subsystems or {"Movers": 1.2, "World itself": 2.0, "Hud": 0.2}
    row[15] = 0
    row[16] = 900
    row[17] = 500000
    row[18] = {"nodes": 5000, "objects": 20000}
    row[19] = phases or {
        "after_process": 3.0,
        "ap_deferred": 1.5,
        "flush": 1.8,
        "present": 2.5,
        "time_process": 8.0,
        "q_dirty": 0,
        "q_messages": 0,
        "w_mv_move": 0.9,
        "w_lods": 0.6,
    }
    row[20] = [300, 100000, 200, 90000]
    return row


class TestTraceForensics(unittest.TestCase):
    def test_list_and_dict_frames_ingest_summary_top_diff_sql(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            td = pathlib.Path(tmp)
            before_probe = {
                "frame_budget": "shared",
                "frames": [
                    _make_zenith_probe_row(12.0, subsystems={"Movers": 4.0, "Hud": 0.3}, tick=100),
                    _make_zenith_probe_row(14.0, subsystems={"Movers": 4.5, "Hud": 0.3}, tick=101),
                    _make_zenith_probe_row(20.0, subsystems={"Movers": 6.0, "Hud": 0.4}, tick=102),
                    _make_zenith_probe_row(
                        120.0,
                        subsystems={"Movers": 90.0, "Hud": 0.5},
                        phases={"flush": 10.0, "ap_deferred": 2.0, "present": 4.0, "w_mv_move": 80.0, "q_messages": 5},
                        tick=103,
                    ),
                ],
            }
            after_probe = {
                "frames": [
                    {"frame_ms": 10.0, "process_ms": 3.0, "subsystems": {"Movers": 2.0, "Hud": 0.3}, "phases": {"flush": 1.5, "ap_deferred": 1.2, "present": 2.0, "w_mv_move": 0.5}, "errors": 0, "dropped": 0},
                    {"frame_ms": 11.0, "process_ms": 3.2, "subsystems": {"Movers": 2.2, "Hud": 0.3}, "phases": {"flush": 1.5, "ap_deferred": 1.2, "present": 2.0, "w_mv_move": 0.6}, "errors": 0, "dropped": 0},
                    {"frame_ms": 13.0, "process_ms": 3.5, "subsystems": {"Movers": 2.5, "Hud": 0.3}, "phases": {"flush": 1.6, "ap_deferred": 1.3, "present": 2.1, "w_mv_move": 0.7}, "errors": 0, "dropped": 0},
                    {"frame_ms": 18.0, "process_ms": 5.0, "subsystems": {"Movers": 4.0, "Hud": 0.4}, "phases": {"flush": 2.0, "ap_deferred": 1.5, "present": 2.5, "w_mv_move": 1.1}, "errors": 0, "dropped": 0},
                ]
            }
            p_before = td / "before.json"
            p_after = td / "after.json"
            db_path = td / "trace.sqlite"
            p_before.write_text(json.dumps(before_probe), encoding="utf-8")
            p_after.write_text(json.dumps(after_probe), encoding="utf-8")

            res_ing = trace_forensics.ingest_file(p_before, db_path)
            self.assertEqual(res_ing["frames"], 4)
            self.assertEqual(res_ing["work_done"], 4)
            self.assertEqual(res_ing["errors"], 0)

            conn = trace_forensics._open_readonly_db(db_path)
            try:
                summary = trace_forensics.summarize_conn(conn)
                self.assertEqual(summary["frames_count"], 4)
                self.assertEqual(summary["stalls"]["100_300"], 1)
                self.assertEqual(summary["stalls"]["over_16_67"], 2)
                self.assertEqual(summary["top_subsystems"][0]["name"], "Movers")
                self.assertGreater(summary["top_subsystems"][0]["share_pct"], 50.0)
                contrib_names = [c["name"] for c in summary["top_contributors"]]
                self.assertIn("w_mv_move", contrib_names)
                self.assertIn("flush", contrib_names)

                top = trace_forensics.top_frames_conn(conn, 2)
                self.assertEqual(len(top), 2)
                self.assertEqual(top[0]["frame_idx"], 3)
                self.assertEqual(top[0]["frame_ms"], 120.0)
                self.assertEqual(top[0]["nonzero_queues"].get("q_messages"), 5.0)

                sql_ok = trace_forensics.run_readonly_sql(
                    conn,
                    "SELECT COUNT(*) AS n, MAX(frame_ms) AS worst FROM frames WHERE frame_ms > 16.67",
                )
                self.assertEqual(sql_ok["rows"], [[2, 120.0]])
            finally:
                conn.close()

            diff = trace_forensics.diff_probes(p_before, p_after)
            self.assertLess(diff["frame_deltas"]["p50"]["delta_ms"], 0.0)
            self.assertEqual(diff["stall_deltas"]["100_300"]["delta"], -1)
            self.assertEqual(diff["subsystem_deltas"][0]["name"], "Movers")

    def test_sql_injection_and_malformed_json_rejected_exit_2(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            td = pathlib.Path(tmp)
            p = td / "probe.json"
            db = td / "probe.sqlite"
            p.write_text(json.dumps({"frames": [_make_zenith_probe_row(15.0)]}), encoding="utf-8")
            trace_forensics.ingest_file(p, db)

            bad_sqls = [
                "INSERT INTO frames VALUES (99, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, NULL, 0, 0, 0)",
                "DELETE FROM frames",
                "DROP TABLE frames",
                "PRAGMA table_info(frames)",
                "SELECT * FROM frames; DROP TABLE frames",
                "WITH x AS (SELECT 1) DELETE FROM frames",
                "UPDATE frames SET frame_ms = 0",
            ]
            for sql in bad_sqls:
                proc = subprocess.run(
                    [PYTHON, str(BENCH_DIR / "trace_forensics.py"), "--sql", sql, "--db", str(db)],
                    capture_output=True,
                    text=True,
                )
                self.assertEqual(proc.returncode, 2, f"Expected exit 2 for SQL {sql!r}, got {proc.returncode}")

            # Verify DB was untouched
            conn = sqlite3.connect(str(db))
            try:
                self.assertEqual(conn.execute("SELECT COUNT(*) FROM frames").fetchone()[0], 1)
            finally:
                conn.close()

            # Missing and malformed JSON -> exit 2
            missing = subprocess.run(
                [PYTHON, str(BENCH_DIR / "trace_forensics.py"), "--summary", str(td / "missing.json")],
                capture_output=True,
                text=True,
            )
            self.assertEqual(missing.returncode, 2)

            bad_json = td / "bad.json"
            bad_json.write_text("{not valid json", encoding="utf-8")
            malformed = subprocess.run(
                [PYTHON, str(BENCH_DIR / "trace_forensics.py"), "--summary", str(bad_json)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(malformed.returncode, 2)


class TestBenchVet(unittest.TestCase):
    def _good_spec(self) -> dict:
        # 5 interleaved A/B pairs: A median 10.2, B median 8.2 (19.6% reduction, speedup 1.244x),
        # target_fraction=0.40 -> Amdahl max = 1/(1-0.4) = 1.667x.
        runs = [
            {"variant": "A", "value": 10.0, "work_done": 1000, "errors": 0},
            {"variant": "B", "value": 8.0, "work_done": 1005, "errors": 0},
            {"variant": "A", "value": 10.2, "work_done": 1002, "errors": 0},
            {"variant": "B", "value": 8.2, "work_done": 998, "errors": 0},
            {"variant": "A", "value": 10.1, "work_done": 995, "errors": 0},
            {"variant": "B", "value": 8.1, "work_done": 1001, "errors": 0},
            {"variant": "A", "value": 10.3, "work_done": 1004, "errors": 0},
            {"variant": "B", "value": 8.3, "work_done": 999, "errors": 0},
            {"variant": "A", "value": 10.4, "work_done": 1000, "errors": 0},
            {"variant": "B", "value": 8.4, "work_done": 1002, "errors": 0},
        ]
        return {
            "metric": "frame_ms",
            "limiter": "Movers",
            "limiter_evidence": "trace_forensics top subsystem 40% share",
            "tuned_parity": True,
            "target_fraction": 0.40,
            "runs": runs,
        }

    def test_known_good_ab_passes_vet_with_accurate_stats(self) -> None:
        res = bench_vet.vet_benchmark(self._good_spec(), mode="vet")
        self.assertEqual(res["verdict"], "PASS")
        self.assertEqual(res["reasons"], [])
        q5 = res["checks"]["Q5_repeatability"]
        self.assertAlmostEqual(q5["a"]["median"], 10.2, places=6)
        self.assertAlmostEqual(q5["b"]["median"], 8.2, places=6)
        self.assertAlmostEqual(q5["a"]["range"], 0.4, places=6)
        self.assertAlmostEqual(q5["b"]["range"], 0.4, places=6)
        self.assertEqual(q5["mann_whitney_u"], 0.0)
        # Exact two-sided Mann-Whitney U for n1=5, n2=5, U=0 is 2 / C(10,5) = 2/252
        self.assertAlmostEqual(q5["p_value"], 2.0 / 252.0, places=6)
        self.assertTrue(res["checks"]["Q3_amdahl"]["ok"])

    def test_amdahl_violation(self) -> None:
        spec = self._good_spec()
        # Only 10% in optimized component -> max speedup = 1/0.9 = 1.111x, measured = 1.244x (> 1.111 * 1.05)
        spec["target_fraction"] = 0.10
        res = bench_vet.vet_benchmark(spec, mode="vet")
        self.assertEqual(res["verdict"], "INVALID")
        self.assertIn("AMDAHL_VIOLATION", res["reasons"])

    def test_zero_work_done_and_work_mismatch(self) -> None:
        spec_zero = self._good_spec()
        spec_zero["runs"][3]["work_done"] = 0
        res_zero = bench_vet.vet_benchmark(spec_zero, mode="vet")
        self.assertEqual(res_zero["verdict"], "INVALID")
        self.assertIn("ZERO_WORK_DONE", res_zero["reasons"])

        spec_mismatch = self._good_spec()
        for r in spec_mismatch["runs"]:
            if r["variant"] == "B":
                r["work_done"] = 1200  # 20% higher than A's 1000 (> 5%)
        res_mis = bench_vet.vet_benchmark(spec_mismatch, mode="vet")
        self.assertEqual(res_mis["verdict"], "INVALID")
        self.assertIn("WORK_MISMATCH", res_mis["reasons"])

    def test_nonzero_errors(self) -> None:
        spec = self._good_spec()
        spec["runs"][2]["errors"] = 1
        res = bench_vet.vet_benchmark(spec, mode="vet")
        self.assertEqual(res["verdict"], "INVALID")
        self.assertIn("ERRORS_NONZERO", res["reasons"])

    def test_insufficient_samples_and_non_interleaved(self) -> None:
        spec_n4 = self._good_spec()
        spec_n4["runs"] = spec_n4["runs"][:8]  # 4 A + 4 B
        res_n4 = bench_vet.vet_benchmark(spec_n4, mode="vet")
        self.assertEqual(res_n4["verdict"], "INVALID")
        self.assertIn("INSUFFICIENT_SAMPLES", res_n4["reasons"])

        spec_blocked = self._good_spec()
        spec_blocked["runs"] = [r for r in spec_blocked["runs"] if r["variant"] == "A"] + [
            r for r in spec_blocked["runs"] if r["variant"] == "B"
        ]
        res_blk = bench_vet.vet_benchmark(spec_blocked, mode="vet")
        self.assertEqual(res_blk["verdict"], "INVALID")
        self.assertIn("NOT_INTERLEAVED", res_blk["reasons"])

        # Omitted sequence & synthetic interleaved flag must also fail Q5 in vet mode (never assumed).
        spec_unproven = {
            "metric": "frame_ms",
            "limiter": "Movers",
            "limiter_evidence": "trace_forensics",
            "tuned_parity": True,
            "interleaved": True,
            "a": [{"value": 10.0, "work_done": 1000} for _ in range(5)],
            "b": [{"value": 8.0, "work_done": 1000} for _ in range(5)],
        }
        res_unp = bench_vet.vet_benchmark(spec_unproven, mode="vet")
        self.assertEqual(res_unp["verdict"], "INVALID")
        self.assertIn("UNKNOWN_EXECUTION_ORDER", res_unp["reasons"])

        # build_spec_from_results must not invent interleaved=True without chronological evidence.
        with tempfile.TemporaryDirectory() as tmp:
            rp = pathlib.Path(tmp) / "results.json"
            rp.write_text(json.dumps({
                "laps": {
                    "base": [{"frame_p50": 12.0 + i * 0.1, "work_done": 1000} for i in range(5)],
                    "cand": [{"frame_p50": 8.0 + i * 0.1, "work_done": 1000} for i in range(5)],
                }
            }), encoding="utf-8")
            built = bench_vet.build_spec_from_results(rp, "laps", "base", "cand", metric="frame_p50")
            self.assertNotIn("interleaved", built)
            self.assertEqual(built["order_provenance"], "unknown")
            built.update({"limiter": "Movers", "limiter_evidence": "profiled", "tuned_parity": True})
            res_built = bench_vet.vet_benchmark(built, mode="vet")
            self.assertEqual(res_built["status"], "INVALID")
            self.assertIn("UNKNOWN_EXECUTION_ORDER", res_built["reasons"])
            res_quick = bench_vet.vet_benchmark(built, mode="quick")
            self.assertEqual(res_quick["status"], "BALLPARK_ONLY")

            # Recorded chronological run_index reconstructs B/A/B/A alternation and passes vet.
            rp2 = pathlib.Path(tmp) / "results_seq.json"
            rp2.write_text(json.dumps({
                "laps": {
                    "base": [{"frame_p50": 12.0 + i * 0.1, "work_done": 1000, "run_index": i * 2 + 1} for i in range(5)],
                    "cand": [{"frame_p50": 8.0 + i * 0.1, "work_done": 1000, "run_index": i * 2} for i in range(5)],
                }
            }), encoding="utf-8")
            built2 = bench_vet.build_spec_from_results(rp2, "laps", "base", "cand", metric="frame_p50")
            self.assertEqual(built2["sequence"], ["B", "A"] * 5)
            built2.update({"limiter": "Movers", "limiter_evidence": "profiled", "tuned_parity": True})
            self.assertEqual(bench_vet.vet_benchmark(built2, mode="vet")["status"], "PASS")

    def test_acceptance_matrix_all_13_scenarios(self) -> None:
        # Workstream 1.6 Required Benchmark Acceptance Matrix (13 scenarios).
        # 1. Correctly recorded valid interleaved comparison -> PASS
        self.assertEqual(bench_vet.vet_benchmark(self._good_spec(), mode="vet")["status"], "PASS")

        # 2. Empty frame recording -> handled in walk_bench.py (tested in test_walk_bench.py); also empty a/b -> INVALID
        empty_spec = self._good_spec()
        empty_spec["runs"] = []
        self.assertEqual(bench_vet.vet_benchmark(empty_spec, mode="vet")["status"], "INVALID")

        # 3. Missing requested metric -> INVALID
        miss_spec = self._good_spec()
        miss_spec["metric"] = "gpu_p99"
        for r in miss_spec["runs"]:
            del r["value"]
        self.assertEqual(bench_vet.vet_benchmark(miss_spec, mode="vet")["status"], "INVALID")

        # 4. p50 substituted for p99 -> INVALID
        sub_spec = self._good_spec()
        sub_spec["metric"] = "frame_p99"
        for r in sub_spec["runs"]:
            del r["value"]
            r["frame_p50"] = 10.0 if r["variant"] == "A" else 8.0
        self.assertEqual(bench_vet.vet_benchmark(sub_spec, mode="vet")["status"], "INVALID")

        # 5. Explicitly invalid samples -> INVALID
        inv_spec = self._good_spec()
        inv_spec["runs"][0]["valid"] = False
        inv_spec["runs"][0]["status"] = "INVALID"
        self.assertEqual(bench_vet.vet_benchmark(inv_spec, mode="vet")["status"], "INVALID")

        # 6. Unknown execution order -> INVALID in rigorous mode
        unk_spec = {
            "metric": "frame_ms", "limiter": "Movers", "limiter_evidence": "ok", "tuned_parity": True,
            "a": [{"frame_ms": 10.0 + i * 0.1, "work_done": 1000} for i in range(5)],
            "b": [{"frame_ms": 8.0 + i * 0.1, "work_done": 1000} for i in range(5)],
        }
        self.assertEqual(bench_vet.vet_benchmark(unk_spec, mode="vet")["status"], "INVALID")

        # 7. Grouped AAAAA-BBBBB comparison -> INVALID in rigorous mode
        grp_spec = dict(unk_spec, sequence=["A"] * 5 + ["B"] * 5)
        self.assertEqual(bench_vet.vet_benchmark(grp_spec, mode="vet")["status"], "INVALID")

        # 8. Insufficient samples -> INVALID in rigorous mode
        insuff = self._good_spec()
        insuff["runs"] = insuff["runs"][:8]
        self.assertEqual(bench_vet.vet_benchmark(insuff, mode="vet")["status"], "INVALID")

        # 9. NaN or Infinity -> INVALID
        nan_spec = self._good_spec()
        nan_spec["runs"][0]["value"] = float("nan")
        self.assertEqual(bench_vet.vet_benchmark(nan_spec, mode="vet")["status"], "INVALID")

        # 10. Zero or invalid denominator -> INVALID
        zero_spec = self._good_spec()
        for r in zero_spec["runs"]:
            if r["variant"] == "A":
                r["value"] = 0.0
        self.assertEqual(bench_vet.vet_benchmark(zero_spec, mode="vet")["status"], "INVALID")

        # 11. Valid measurable regression (B slower than A) -> FAIL (distinct from INVALID)
        reg_spec = self._good_spec()
        reg_spec["runs"] = []
        for i in range(5):
            reg_spec["runs"].append({"variant": "A", "value": 8.0 + i * 0.1, "work_done": 1000, "errors": 0})
            reg_spec["runs"].append({"variant": "B", "value": 12.0 + i * 0.1, "work_done": 1000, "errors": 0})
        reg_res = bench_vet.vet_benchmark(reg_spec, mode="vet")
        self.assertEqual(reg_res["status"], "FAIL")
        self.assertIn("REGRESSION", reg_res["reasons"])

        # 12. Valid inconclusive comparison -> NO_MEASURABLE_DIFF
        inc_spec = self._good_spec()
        inc_spec["runs"] = []
        for av, bv in zip([10.0, 10.5, 11.0, 11.5, 12.0], [9.6, 10.1, 10.6, 11.1, 11.6]):
            inc_spec["runs"].append({"variant": "A", "value": av, "work_done": 1000, "errors": 0})
            inc_spec["runs"].append({"variant": "B", "value": bv, "work_done": 1000, "errors": 0})
        self.assertEqual(bench_vet.vet_benchmark(inc_spec, mode="vet")["status"], "NO_MEASURABLE_DIFF")

        # 13. Missing input artifact -> BLOCKED (exit 2)
        with tempfile.TemporaryDirectory() as tmp:
            proc_miss = subprocess.run(
                [PYTHON, str(BENCH_DIR / "bench_vet.py"), "--input", str(pathlib.Path(tmp) / "missing.json"), "--json"],
                capture_output=True, text=True,
            )
            self.assertEqual(proc_miss.returncode, 2)
            self.assertEqual(json.loads(proc_miss.stderr)["status"], "BLOCKED")

    def test_nan_inf_and_nonpositive_latency_rejected(self) -> None:
        for bad_field, bad_val in [("value", float("nan")), ("work_done", float("nan")), ("value", float("inf"))]:
            spec = self._good_spec()
            spec["runs"][0][bad_field] = bad_val
            res = bench_vet.vet_benchmark(spec, mode="vet")
            self.assertEqual(res["status"], "INVALID")
            self.assertIn("NON_FINITE_VALUE", res["reasons"])

        for bad_b in (0.0, -5.0):
            spec_zero = self._good_spec()
            for r in spec_zero["runs"]:
                if r["variant"] == "B":
                    r["value"] = bad_b
            res = bench_vet.vet_benchmark(spec_zero, mode="vet")
            self.assertEqual(res["status"], "INVALID")
            self.assertIn("INVALID_DENOMINATOR", res["reasons"])

    def test_exact_metric_required_no_substitution(self) -> None:
        spec = self._good_spec()
        spec["metric"] = "frame_p99"
        for r in spec["runs"]:
            del r["value"]
            r["frame_p50"] = 10.0 if r["variant"] == "A" else 8.0
        res = bench_vet.vet_benchmark(spec, mode="vet")
        self.assertEqual(res["status"], "INVALID")
        self.assertIn("MISSING_METRIC", res["reasons"])
        self.assertIn("frame_p99", res["detail"]["error"])

        # Ambiguous value alongside frame_p50 when requesting frame_p99 must also be rejected.
        spec_amb = self._good_spec()
        spec_amb["metric"] = "frame_p99"
        for r in spec_amb["runs"]:
            r["frame_p50"] = r["value"]
        res_amb = bench_vet.vet_benchmark(spec_amb, mode="vet")
        self.assertEqual(res_amb["status"], "INVALID")
        self.assertIn("MISSING_METRIC", res_amb["reasons"])

        # Unit & direction mismatch rejected.
        spec_dir = self._good_spec()
        spec_dir["metric"] = "frame_p99"
        spec_dir["higher_is_better"] = True
        for r in spec_dir["runs"]:
            del r["value"]
            r["frame_p99"] = 12.0 if r["variant"] == "A" else 15.0
        res_dir = bench_vet.vet_benchmark(spec_dir, mode="vet")
        self.assertEqual(res_dir["status"], "INVALID")
        self.assertIn("DIRECTION_MISMATCH", res_dir["reasons"])

    def test_explicit_invalid_samples_and_statistical_edges(self) -> None:
        # Mixed valid/invalid samples: original reasons preserved and invalid sample set cannot PASS.
        spec_mix = self._good_spec()
        spec_mix["runs"][0]["valid"] = False
        spec_mix["runs"][0]["status"] = "INVALID"
        spec_mix["runs"][0]["reason"] = "ups_below_59"
        res_mix = bench_vet.vet_benchmark(spec_mix, mode="vet")
        self.assertEqual(res_mix["status"], "INVALID")
        self.assertIn("INVALID_SAMPLES", res_mix["reasons"])
        excl = res_mix["checks"]["sample_validity"]["excluded_samples"]
        self.assertEqual(len(excl), 1)
        self.assertIn("origin=ups_below_59", excl[0]["reasons"])
        self.assertEqual(res_mix["checks"]["sample_validity"]["raw_n_a"], 5)

        # Contradictory indicators (valid=True with status=INVALID).
        spec_con = self._good_spec()
        spec_con["runs"][1]["valid"] = True
        spec_con["runs"][1]["status"] = "INVALID"
        res_con = bench_vet.vet_benchmark(spec_con, mode="vet")
        self.assertEqual(res_con["status"], "INVALID")
        self.assertIn("CONTRADICTORY_STATUS", res_con["reasons"])

        # Duplicate run_id, negative errors canceling out, warmup contamination, config mismatch, subsystem-only claim.
        spec_dup = self._good_spec()
        for r in spec_dup["runs"]:
            r["run_id"] = "same-id"
        self.assertIn("DUPLICATE_RUN_ID", bench_vet.vet_benchmark(spec_dup, mode="vet")["reasons"])

        spec_neg_err = self._good_spec()
        spec_neg_err["runs"][0]["errors"] = -1
        spec_neg_err["runs"][1]["errors"] = 1
        self.assertIn("INVALID_ERROR_COUNT", bench_vet.vet_benchmark(spec_neg_err, mode="vet")["reasons"])

        spec_warm = self._good_spec()
        spec_warm["warmup_included"] = True
        self.assertIn("WARMUP_CONTAMINATION", bench_vet.vet_benchmark(spec_warm, mode="vet")["reasons"])

        spec_cfg = self._good_spec()
        spec_cfg["hardware_a"] = "RTX 4090"
        spec_cfg["hardware_b"] = "RTX 3060"
        self.assertIn("CONFIG_MISMATCH", bench_vet.vet_benchmark(spec_cfg, mode="vet")["reasons"])

        spec_sub = self._good_spec()
        spec_sub["scope"] = "subsystem"
        self.assertIn("SUBSYSTEM_WITHOUT_E2E", bench_vet.vet_benchmark(spec_sub, mode="vet")["reasons"])

    def test_spread_exceeds_delta_and_high_p_returns_no_measurable_diff(self) -> None:
        spec = self._good_spec()
        # Overlapping noisy spreads with delta inside spread (delta ~ 0.4, spread = 2.0)
        a_vals = [10.0, 10.5, 11.0, 11.5, 12.0]
        b_vals = [9.6, 10.1, 10.6, 11.1, 11.6]
        spec["runs"] = []
        for av, bv in zip(a_vals, b_vals):
            spec["runs"].append({"variant": "A", "value": av, "work_done": 1000, "errors": 0})
            spec["runs"].append({"variant": "B", "value": bv, "work_done": 1000, "errors": 0})
        res = bench_vet.vet_benchmark(spec, mode="vet")
        self.assertEqual(res["verdict"], "NO_MEASURABLE_DIFF")

    def test_unprofiled_limiter_and_parity_mismatch(self) -> None:
        spec = self._good_spec()
        spec["guessed"] = True
        res = bench_vet.vet_benchmark(spec, mode="vet")
        self.assertEqual(res["verdict"], "INVALID")
        self.assertIn("UNPROFILED_LIMITER", res["reasons"])

        spec2 = self._good_spec()
        spec2["flags_a"] = {"native": True}
        spec2["flags_b"] = {"native": False}
        res2 = bench_vet.vet_benchmark(spec2, mode="vet")
        self.assertEqual(res2["verdict"], "INVALID")
        self.assertIn("TUNED_PARITY_MISMATCH", res2["reasons"])

    def test_quick_mode_allows_n1_and_checks_q4_q7(self) -> None:
        spec_ok = {
            "a": [{"value": 12.0, "work_done": 500, "errors": 0}],
            "b": [{"value": 10.0, "work_done": 500, "errors": 0}],
        }
        res_ok = bench_vet.vet_benchmark(spec_ok, mode="quick")
        self.assertTrue(res_ok["verdict"].startswith("BALLPARK_ONLY"))
        self.assertEqual(res_ok["status"], "BALLPARK_ONLY")

        spec_bad = {
            "a": [{"value": 12.0, "work_done": 0, "errors": 1}],
            "b": [{"value": 10.0, "work_done": 500, "errors": 0}],
        }
        res_bad = bench_vet.vet_benchmark(spec_bad, mode="quick")
        self.assertTrue(res_bad["verdict"].startswith("BALLPARK_ONLY"))
        self.assertEqual(res_bad["status"], "INVALID")
        self.assertIn("ERRORS_NONZERO", res_bad["reasons"])
        self.assertIn("ZERO_WORK_DONE", res_bad["reasons"])

    def test_freeze_harness_and_tamper_detection(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            td = pathlib.Path(tmp)
            script = td / "harness.py"
            script.write_text("print('v1')\n", encoding="utf-8")
            freeze_json = td / "freeze.json"

            bench_vet.freeze_harness([str(script)], freeze_json)
            ok_res = bench_vet.check_freeze(freeze_json)
            self.assertTrue(ok_res["ok"])
            self.assertEqual(ok_res["status"], "OK")

            # Tamper with frozen file
            script.write_text("print('v2')\n", encoding="utf-8")
            proc = subprocess.run(
                [PYTHON, str(BENCH_DIR / "bench_vet.py"), "--check-freeze", str(freeze_json), "--json"],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(proc.returncode, 0)
            payload = json.loads(proc.stdout)
            self.assertEqual(payload["status"], "HARNESS_MODIFIED")

            # Passing tampered freeze alongside --mode vet also rejects
            vet_res = bench_vet.vet_benchmark(self._good_spec(), mode="vet", freeze_path=freeze_json)
            self.assertEqual(vet_res["verdict"], "HARNESS_MODIFIED")

    def test_malformed_and_missing_input_exit_2(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            td = pathlib.Path(tmp)
            bad = td / "bad.json"
            bad.write_text("{broken", encoding="utf-8")
            p1 = subprocess.run(
                [PYTHON, str(BENCH_DIR / "bench_vet.py"), "--input", str(bad)],
                capture_output=True,
                text=True,
            )
            p2 = subprocess.run(
                [PYTHON, str(BENCH_DIR / "bench_vet.py"), "--input", str(td / "nope.json")],
                capture_output=True,
                text=True,
            )
            self.assertEqual(p1.returncode, 2)
            self.assertEqual(p2.returncode, 2)


class TestHillclimbLog(unittest.TestCase):
    def test_formula_sanitization_summary_plateau_and_dateless_export(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            log_file = pathlib.Path(tmp) / "exp.tsv"
            hillclimb_log.init_log(log_file)

            r1 = hillclimb_log.append_row(
                log_file,
                phase="P1",
                hypothesis="=CMD('calc')",
                change="+evil\tchange\nline2",
                harness_sha="abc123",
                before="16.80",
                after="15.20",
                delta=None,
                errors="0",
                work_done="4800",
                tests="check --fast",
                verdict="KEEP",
                note="-@SUM(A1:A2)",
            )
            self.assertEqual(r1["delta"], "-1.6")
            self.assertTrue(r1["hypothesis"].startswith("'="))
            self.assertTrue(r1["change"].startswith("'+"))
            self.assertNotIn("\t", r1["change"])
            self.assertNotIn("\n", r1["change"])
            self.assertTrue(r1["note"].startswith("'-"))

            # Add 3 consecutive non-kept rows to trigger plateau check
            for idx, v in enumerate(("REVERT", "NO_MEASURABLE_DIFF", "REVERT"), start=2):
                hillclimb_log.append_row(
                    log_file,
                    phase="P2",
                    hypothesis=f"@attempt_{idx}",
                    change="tweak",
                    harness_sha="abc123",
                    before="15.20",
                    after="15.25",
                    delta=None,
                    errors="0",
                    work_done="4800",
                    tests="check --fast",
                    verdict=v,
                    note="no gain",
                )

            summary = hillclimb_log.summarize_log(log_file, plateau_window=3)
            self.assertEqual(summary["total"], 4)
            self.assertEqual(summary["kept"], 1)
            self.assertEqual(summary["reverted"], 3)
            self.assertAlmostEqual(summary["total_kept_delta"], -1.6, places=4)
            self.assertTrue(summary["plateau"])

            md = hillclimb_log.export_markdown(log_file)
            self.assertNotIn("ts_utc", md)
            self.assertIsNone(re.search(r"\b\d{4}-\d{2}-\d{2}\b", md))
            self.assertIn("'@attempt_2", md)

            # Leading double quote must not corrupt TSV column parsing
            hillclimb_log.append_row(
                log_file,
                phase="P2",
                hypothesis='"unclosed leading quote',
                change="quote test",
                harness_sha="abc123",
                before="15.20",
                after="15.10",
                delta=None,
                errors="0",
                work_done="4800",
                tests="check --fast",
                verdict="KEEP",
                note="ok",
                allow_path=True,
            )
            rows_after_quote = hillclimb_log.read_rows(log_file)
            self.assertEqual(len(rows_after_quote), 5)
            self.assertEqual(rows_after_quote[-1]["hypothesis"], '"unclosed leading quote')

    def test_refuses_tracked_git_path_without_allow_path(self) -> None:
        tracked_candidate = ROOT / "tools" / "bench" / "_unsafe_log_test.tsv"
        proc = subprocess.run(
            [PYTHON, str(BENCH_DIR / "hillclimb_log.py"), "init", "--log", str(tracked_candidate)],
            capture_output=True,
            text=True,
        )
        self.assertEqual(proc.returncode, 2)
        self.assertFalse(tracked_candidate.exists())


class TestDeterminismAndRealArtifact(unittest.TestCase):
    def test_determinism_across_repeated_runs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            td = pathlib.Path(tmp)
            p = td / "probe.json"
            p.write_text(
                json.dumps({
                    "frames": [
                        _make_zenith_probe_row(16.0, tick=1),
                        _make_zenith_probe_row(22.0, tick=2),
                        _make_zenith_probe_row(14.0, tick=3),
                    ]
                }),
                encoding="utf-8",
            )
            c1 = sqlite3.connect(":memory:")
            c2 = sqlite3.connect(":memory:")
            try:
                d = trace_forensics.load_probe_json(p)
                trace_forensics.ingest_probe_to_conn(d, c1, source_name="p")
                trace_forensics.ingest_probe_to_conn(d, c2, source_name="p")
                self.assertEqual(trace_forensics.summarize_conn(c1), trace_forensics.summarize_conn(c2))
                self.assertEqual(trace_forensics.top_frames_conn(c1, 3), trace_forensics.top_frames_conn(c2, 3))
            finally:
                c1.close()
                c2.close()

        u1, p1 = bench_vet.mann_whitney_u_two_sided([10.0, 10.2, 10.1, 10.3, 10.4], [8.0, 8.2, 8.1, 8.3, 8.4])
        u2, p2 = bench_vet.mann_whitney_u_two_sided([10.0, 10.2, 10.1, 10.3, 10.4], [8.0, 8.2, 8.1, 8.3, 8.4])
        self.assertEqual((u1, p1), (u2, p2))
        self.assertTrue(math.isfinite(p1))

    def test_real_artifact_probe_and_results_if_present(self) -> None:
        bench_dir = _main_checkout() / "art-src" / "bench" / "base-2ed43624-vs-perf-tier2"
        probe_path = bench_dir / "laps" / "gemini-perf-1" / "probe.json"
        results_path = bench_dir / "results.json"
        if not probe_path.is_file() or not results_path.is_file():
            self.skipTest("art-src benchmark artifact not present on this checkout")

        t0 = time.perf_counter()
        proc_sum = subprocess.run(
            [PYTHON, str(BENCH_DIR / "trace_forensics.py"), "--summary", str(probe_path), "--json"],
            capture_output=True,
            text=True,
        )
        elapsed = time.perf_counter() - t0
        self.assertEqual(proc_sum.returncode, 0, proc_sum.stderr)
        self.assertLess(elapsed, 2.0, f"trace_forensics took {elapsed:.3f}s (>= 2.0s budget)")
        summary = json.loads(proc_sum.stdout)
        self.assertEqual(summary["frames_count"], 4879)
        self.assertEqual(summary["work_done"], 4879)
        self.assertEqual(summary["stalls"]["100_300"], 1)
        self.assertEqual(len(summary["top_subsystems"]), 5)
        self.assertGreater(len(summary["top_contributors"]), 0)

        # Verify bench_vet against real results.json (N=2 fails vet with INSUFFICIENT_SAMPLES, passes quick BALLPARK_ONLY)
        proc_vet = subprocess.run(
            [
                PYTHON,
                str(BENCH_DIR / "bench_vet.py"),
                "--vet-results",
                str(results_path),
                "--group",
                "laps",
                "--base",
                "gemini-perf-base",
                "--cand",
                "gemini-perf",
                "--limiter",
                "World itself",
                "--before-probe",
                str(bench_dir / "laps" / "gemini-perf-base-1" / "probe.json"),
                "--tuned-parity",
                "--json",
            ],
            capture_output=True,
            text=True,
        )
        self.assertEqual(proc_vet.returncode, 1)
        vet_payload = json.loads(proc_vet.stdout)
        self.assertEqual(vet_payload["verdict"], "INVALID")
        self.assertIn("INSUFFICIENT_SAMPLES", vet_payload["reasons"])

        proc_quick = subprocess.run(
            [
                PYTHON,
                str(BENCH_DIR / "bench_vet.py"),
                "--mode",
                "quick",
                "--vet-results",
                str(results_path),
                "--group",
                "laps",
                "--base",
                "gemini-perf-base",
                "--cand",
                "gemini-perf",
                "--json",
            ],
            capture_output=True,
            text=True,
        )
        self.assertEqual(proc_quick.returncode, 0, proc_quick.stderr)
        quick_payload = json.loads(proc_quick.stdout)
        self.assertEqual(quick_payload["verdict"], "BALLPARK_ONLY")


if __name__ == "__main__":
    unittest.main(verbosity=2)
