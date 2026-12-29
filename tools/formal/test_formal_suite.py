"""Comprehensive unittest suite for Zenith's formal & stateful verification tools."""

from __future__ import annotations

from contextlib import contextmanager
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import unittest

_THIS_DIR = Path(__file__).resolve().parent
_REPO_ROOT = _THIS_DIR.parent.parent
if str(_REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(_REPO_ROOT))

from tools.formal import verify_belt_v2, verify_protocol_sync, verify_render_staging  # noqa: E402
from tools.formal.engine import (  # noqa: E402
    Invariant,
    MutantSpec,
    Transition,
    VerifyResult,
    explore_stateful,
    format_counterexample,
    run_mutations,
    shrink_trace,
)
from tools.formal.registry import DEFAULT_MANIFEST, run_registry  # noqa: E402


class TestFormalEngine(unittest.TestCase):
    def test_shrink_trace_minimizes_padded_trace(self) -> None:
        # State is integer counter; "noop" leaves unchanged, "inc" increments, invariant forbids >= 2.
        invs = [Invariant("lt_2", lambda _p, _a, s: s < 2, "Counter reached >= 2.")]

        def step_fn(state: int, action: str):
            if action == "noop":
                return state, "idle"
            if action == "inc":
                return state + 1, "increment"
            return None

        padded = [
            Transition(1, "noop", 0, 0, "idle"),
            Transition(2, "inc", 0, 1, "increment"),
            Transition(3, "noop", 1, 1, "idle"),
            Transition(4, "noop", 1, 1, "idle"),
            Transition(5, "inc", 1, 2, "increment"),
        ]
        shrunk = shrink_trace(0, step_fn, padded, invs)
        self.assertIsNotNone(shrunk)
        assert shrunk is not None
        self.assertEqual([t.action for t in shrunk.trace], ["inc", "inc"])
        text = format_counterexample(shrunk)
        self.assertIn("Violated invariant: lt_2", text)
        self.assertIn("1. inc", text)
        self.assertIn("2. inc", text)
        self.assertIn("Harm: Counter reached >= 2.", text)

    def test_explore_stateful_deterministic_and_shrinks(self) -> None:
        invs = [Invariant("below_3", lambda _p, _a, s: s < 3, "Exceeded threshold 3.")]

        def init_fn(_rng) -> int:
            return 0

        def action_gen(state: int, rng):
            act = "noop" if rng.random() < 0.6 else "inc"
            nxt = state if act == "noop" else state + 1
            return act, nxt, f"val={nxt}"

        def step_fn(state: int, action: str):
            return (state, "idle") if action == "noop" else (state + 1, "inc")

        r1 = explore_stateful(init_fn, action_gen, invs, seed=7, episodes=10, steps=20, step_fn=step_fn)
        r2 = explore_stateful(init_fn, action_gen, invs, seed=7, episodes=10, steps=20, step_fn=step_fn)
        self.assertEqual(r1.status, "FAIL")
        self.assertEqual(r2.status, "FAIL")
        self.assertEqual([t.action for t in r1.violations[0].trace], ["inc", "inc", "inc"])
        self.assertEqual(r1.violations[0].trace, r2.violations[0].trace)

    def test_run_mutations_catches_escaped_mutant(self) -> None:
        def ok_base() -> VerifyResult:
            return VerifyResult("base", "ABSTRACT_MODEL", "PASS", 10, 10, 2)

        def escaped_mutant() -> VerifyResult:
            return VerifyResult("mut", "ABSTRACT_MODEL", "PASS", 10, 10, 2)

        all_caught, res = run_mutations(
            "demo",
            ok_base,
            [MutantSpec("mut_noop", "some_inv", "Should fail", escaped_mutant)],
        )
        self.assertFalse(all_caught)
        self.assertEqual(res[0].status, "MUTATION_ESCAPED")


class TestVerifiersAndRegistry(unittest.TestCase):
    def test_quick_mode_all_pass_under_budget_and_layers_labeled(self) -> None:
        t0 = time.perf_counter()
        proc = subprocess.run(
            [sys.executable, str(_THIS_DIR / "registry.py"), "--run-all", "--mode", "quick", "--mutate", "--check-drift"],
            cwd=str(_REPO_ROOT),
            capture_output=True,
            text=True,
            check=False,
        )
        elapsed = time.perf_counter() - t0
        self.assertEqual(proc.returncode, 0, msg=proc.stdout + "\n" + proc.stderr)
        self.assertLess(elapsed, 10.0, msg=f"Quick suite took too long: {elapsed:.2f}s")
        self.assertIn("VERIFICATION_LAYER: ABSTRACT_MODEL", proc.stdout)
        self.assertIn("VERIFICATION_LAYER: STRUCTURAL_SOURCE_CHECK", proc.stdout)
        self.assertIn("VERIFICATION_LAYER: PRODUCTION_DIFFERENTIAL", proc.stdout)
        self.assertIn("[NOT RUN]", proc.stdout)
        self._check_checkout_drift(proc.stdout)
        self.assertNotIn("MUTATION_ESCAPED", proc.stdout)
        self.assertIn("MUTATION_CAUGHT", proc.stdout)

    def test_temp_uid_cap_counts_new_items_only(self) -> None:
        src = Path("client", "native", "belt_sim", "src")
        wire = (_REPO_ROOT / src / "lines_v2_wire.cpp").read_text(encoding="utf-8")

        def probe(extra: str) -> VerifyResult:
            with tempfile.TemporaryDirectory() as td:
                (Path(td) / src).mkdir(parents=True)
                (Path(td) / src / "lines_v2_wire.cpp").write_text(wire + extra, encoding="utf-8")
                (Path(td) / src / "lines_v2.cpp").write_bytes((_REPO_ROOT / src / "lines_v2.cpp").read_bytes())
                old, verify_belt_v2.REPO_ROOT = verify_belt_v2.REPO_ROOT, Path(td)
                try:
                    return verify_belt_v2.probe_production_code()
                finally:
                    verify_belt_v2.REPO_ROOT = old

        self.assertEqual(probe("").status, "PASS")
        self.assertEqual(probe("\nuint64_t temp_uid();\n").status, "PASS")
        self.assertEqual(probe("\nif (JunctionCalls::relabel(eng, f(a, b), key,\n\t\tuid, temp_uid())) {}\n").status, "PASS")
        for grown in ("x.uid = temp_uid();", "JunctionCalls::relabel(eng, tick, key, temp_uid(), uid);",
                      "JunctionCalls::relabel(eng, tick, key, uid, wrap(temp_uid()));"):
            self.assertEqual(probe("\n" + grown + "\n").status, "FAIL", msg=grown)

    def test_json_output_contains_both_layers_and_all_mutants_caught(self) -> None:
        rc, payload = run_registry(run_all=True, mode="quick", mutate=True, check_drift=True)
        self.assertEqual(rc, 0)
        self.assertTrue(payload["ok"])
        self.assertEqual(payload["escaped_mutations"], 0)
        self.assertGreaterEqual(payload["total_mutations"], 16)
        for v in payload["verifiers"]:
            self.assertTrue(v["ok"], msg=f"Verifier failed: {v['name']}")
            self.assertEqual(v["abstract_results"][0]["layer"], "ABSTRACT_MODEL")
            self.assertGreater(v["abstract_results"][0]["explored_states"], 0)
            sc = v["structural_checks"][0]
            self.assertEqual(sc["layer"], "STRUCTURAL_SOURCE_CHECK")
            self.assertEqual(sc["check_kind"], "structural_source_inspection")
            self.assertIs(sc["proves_behavioral_equivalence"], False)
            self.assertEqual(sc["explored_states"], 0)
            self.assertGreater(sc["source_lines_scanned"], 0)
            pd = v["production_differential"][0]
            self.assertEqual(pd["layer"], "PRODUCTION_DIFFERENTIAL")
            self.assertEqual(pd["status"], "NOT RUN")
            self.assertIs(pd["proves_behavioral_equivalence"], False)
            for m in v["mutations"]:
                self.assertEqual(m["status"], "MUTATION_CAUGHT")

    def test_historical_belt_v2_reproductions_are_deterministic(self) -> None:
        r1 = verify_belt_v2.reproduce_historical_bugs()
        r2 = verify_belt_v2.reproduce_historical_bugs()
        self.assertEqual([x.name for x in r1], [
            "hist_end_sink_whole_wipe",
            "hist_line_1452_sparse_bypass",
            "hist_temp_uid_leak_or_collision",
        ])
        for a, b in zip(r1, r2):
            self.assertEqual(a.status, "FAIL")
            self.assertTrue(a.violations)
            self.assertEqual(a.violations[0].trace, b.violations[0].trace)
            formatted = format_counterexample(a.violations[0])
            self.assertIn("Steps:", formatted)
            self.assertIn("1.", formatted)
            self.assertIn("Harm:", formatted)

    def test_all_verifier_mutations_caught_individually(self) -> None:
        for fn in (
            verify_belt_v2.run_belt_mutations,
            verify_protocol_sync.run_protocol_mutations,
            verify_render_staging.run_render_mutations,
        ):
            ok, results = fn(mode="quick")
            self.assertTrue(ok, msg=f"Mutation escaped in {fn.__name__}: {results}")
            self.assertTrue(all(r.status == "MUTATION_CAUGHT" for r in results))

    def _check_checkout_drift(self, stdout: str) -> None:
        # Cross-check the live report independently. Covered edits are valid during
        # development and must remain visible in both warning and strict modes.
        manifest = json.loads(DEFAULT_MANIFEST.read_text(encoding="utf-8"))
        known = subprocess.run(["git", "cat-file", "-e", manifest["sync_commit"] + "^{commit}"], cwd=_REPO_ROOT, capture_output=True)
        shallow = subprocess.run(["git", "rev-parse", "--is-shallow-repository"], cwd=_REPO_ROOT, capture_output=True, text=True).stdout.strip() == "true"
        if known.returncode != 0 and (shallow or not (_REPO_ROOT / "AGENTS.md").exists()):
            print("NOT RUN: the drift since sync_commit, which isn't in this checkout's history (the public source, or a shallow one)")
            return
        changed: set[str] = set()
        for revisions in ((manifest["sync_commit"], "HEAD"), ("HEAD",), ("--cached", "HEAD")):
            paths = subprocess.check_output(
                ["git", "diff", "--name-only", "--no-renames", *revisions, "--"],
                cwd=_REPO_ROOT, text=True, stderr=subprocess.PIPE,
            )
            changed.update(paths.splitlines())
        expected: dict[str, list[str]] = {}
        for name, verifier in manifest["verifiers"].items():
            for path in changed.intersection(verifier["covered_files"]):
                expected.setdefault(path, []).append(name)
        status = "DRIFT_DETECTED" if expected else "IN_SYNC"
        self.assertEqual([s for s in stdout.splitlines() if s.startswith("DRIFT_STATUS:")],
                         [f"DRIFT_STATUS: {status}"])
        reported = [s.strip() for s in stdout.splitlines() if s.strip().startswith("changed covered file:")]
        self.assertCountEqual(reported, [
            f"changed covered file: {path} -> verifiers: {', '.join(names)}"
            for path, names in expected.items()
        ])
        rc, result = run_registry(check_drift=True, fail_on_drift=True)
        self.assertIsNone(result["drift"]["git_note"])
        self.assertEqual(result["drift"]["affected_verifiers"], expected)
        self.assertEqual(result["drift"]["status"], status)
        self.assertEqual(rc, int(bool(expected)))
        if expected:
            print(f"DRIFT_STATUS: {status} (strict exit {rc})", *reported, sep="\n")

    def test_simulated_drift_covered_vs_uncovered(self) -> None:
        with self._drift_repo() as (repo, mpath, _, _):
            self._check_simulated_drift(repo, mpath)

    def _check_simulated_drift(self, repo: Path, mpath: Path) -> None:
        # Uncovered file -> IN_SYNC
        rc_uncov, pay_uncov = run_registry(
            manifest_path=mpath, repo_root=repo, check_drift=True,
            fail_on_drift=True,
            simulate_drift=["README.md"],
        )
        self.assertEqual(rc_uncov, 0)
        self.assertEqual(pay_uncov["drift"]["status"], "IN_SYNC")

        # Covered file -> DRIFT_DETECTED, exit 0 without --fail-on-drift, non-zero with --fail-on-drift
        rc_warn, pay_cov = run_registry(
            manifest_path=mpath, repo_root=repo, check_drift=True,
            fail_on_drift=False,
            simulate_drift=["client/native/belt_sim/src/lines_v2_wire.cpp"],
        )
        self.assertEqual(rc_warn, 0)
        self.assertEqual(pay_cov["drift"]["status"], "DRIFT_DETECTED")
        self.assertIn("client/native/belt_sim/src/lines_v2_wire.cpp", pay_cov["drift"]["changed_covered_files"])
        self.assertIn("belt_v2", pay_cov["drift"]["affected_verifiers"]["client/native/belt_sim/src/lines_v2_wire.cpp"])

        rc_fail, _ = run_registry(
            manifest_path=mpath, repo_root=repo, check_drift=True,
            fail_on_drift=True,
            simulate_drift=["client/native/belt_sim/src/lines_v2_wire.cpp"],
        )
        self.assertEqual(rc_fail, 1)

    @contextmanager
    def _drift_repo(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            env = {
                "GIT_AUTHOR_NAME": "unjustodin",
                "GIT_AUTHOR_EMAIL": "unjustodin@users.noreply.github.com",
                "GIT_COMMITTER_NAME": "unjustodin",
                "GIT_COMMITTER_EMAIL": "unjustodin@users.noreply.github.com",
            }
            def git(*args: str) -> str:
                p = subprocess.run(
                    ["git", "-C", str(repo), *args],
                    capture_output=True,
                    text=True,
                    check=True,
                    env={**dict(__import__("os").environ), **env},
                )
                return p.stdout.strip()

            git("init")
            target = repo / "client" / "native" / "belt_sim" / "src" / "lines_v2_wire.cpp"
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text("// base\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "base")
            base_sha = git("rev-parse", "HEAD")

            manifest_data = json.loads(DEFAULT_MANIFEST.read_text(encoding="utf-8"))
            manifest_data["sync_commit"] = base_sha
            mpath = repo / "manifest.json"
            mpath.write_text(json.dumps(manifest_data), encoding="utf-8")

            yield repo, mpath, target, git

    def test_git_commit_drift_in_temp_repo(self) -> None:
        with self._drift_repo() as (repo, mpath, target, git):
            # Clean at base_sha -> IN_SYNC
            rc0, p0 = run_registry(manifest_path=mpath, repo_root=repo, check_drift=True, fail_on_drift=True)
            self.assertEqual(rc0, 0)
            self.assertEqual(p0["drift"]["status"], "IN_SYNC")
            self.assertIsNone(p0["drift"]["git_note"])

            # An unrelated tracked edit should not invalidate any verifier.
            (repo / "README.md").write_text("uncovered\n", encoding="utf-8")
            git("add", "README.md")
            git("commit", "-m", "modify uncovered file")
            rc, report = run_registry(manifest_path=mpath, repo_root=repo, check_drift=True, fail_on_drift=True)
            self.assertEqual(rc, 0)
            self.assertEqual(report["drift"]["status"], "IN_SYNC")
            self.assertEqual(report["drift"]["git_changed_count"], 1)

            # Commit a change to a covered file -> DRIFT_DETECTED
            target.write_text("// changed\n", encoding="utf-8")
            for stage in ("unstaged", "staged"):
                if stage == "staged":
                    git("add", str(target.relative_to(repo)))
                with self.subTest(stage=stage):
                    rc, report = run_registry(manifest_path=mpath, repo_root=repo,
                                              check_drift=True, fail_on_drift=True)
                    self.assertEqual(rc, 1)
                    self.assertEqual(report["drift"]["affected_verifiers"],
                                     {target.relative_to(repo).as_posix(): ["belt_v2"]})

            git("commit", "-m", "modify covered file")

            rc1, p1 = run_registry(manifest_path=mpath, repo_root=repo, check_drift=True, fail_on_drift=True)
            self.assertEqual(rc1, 1)
            self.assertEqual(p1["drift"]["status"], "DRIFT_DETECTED")
            rc, mixed = run_registry(manifest_path=mpath, repo_root=repo, check_drift=True,
                                     simulate_drift=["README.md"], fail_on_drift=True)
            self.assertEqual(rc, 1)
            self.assertEqual(mixed["drift"]["affected_verifiers"], p1["drift"]["affected_verifiers"])
            self.assertIn("client/native/belt_sim/src/lines_v2_wire.cpp", p1["drift"]["changed_covered_files"])

    def test_malformed_manifest_and_bad_args_exit_cleanly(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            bad_manifest = Path(tmp) / "bad_manifest.json"
            bad_manifest.write_text("{not valid json", encoding="utf-8")
            p_bad_json = subprocess.run(
                [sys.executable, str(_THIS_DIR / "registry.py"), "--check-drift", "--manifest", str(bad_manifest)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(p_bad_json.returncode, 0)
            self.assertIn("MANIFEST_ERROR", p_bad_json.stderr)

            bad_schema = Path(tmp) / "bad_schema.json"
            bad_schema.write_text(json.dumps({"sync_commit": "abc", "verifiers": {}}), encoding="utf-8")
            p_bad_schema = subprocess.run(
                [sys.executable, str(_THIS_DIR / "registry.py"), "--check-drift", "--manifest", str(bad_schema)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(p_bad_schema.returncode, 0)
            self.assertIn("MANIFEST_ERROR", p_bad_schema.stderr)

        p_bad_args = subprocess.run(
            [sys.executable, str(_THIS_DIR / "registry.py"), "--unknown-flag"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(p_bad_args.returncode, 0)

    def test_no_personal_paths_or_pii_in_formal_tools(self) -> None:
        parts = (
            "C:" + r"\\Users\\",
            "/" + "Users/",
            "/" + "home/",
            "@gmail" + ".com",
            "@yahoo" + ".com",
            "@hotmail" + ".com",
        )
        forbidden = re.compile("|".join(parts), re.I)
        for path in sorted(_THIS_DIR.iterdir()):
            if path.is_file() and path.suffix in (".py", ".json"):
                txt = path.read_text(encoding="utf-8")
                self.assertIsNone(forbidden.search(txt), msg=f"Forbidden path/PII pattern in {path.name}")


if __name__ == "__main__":
    unittest.main(verbosity=2)
