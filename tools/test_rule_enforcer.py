#!/usr/bin/env python3
"""Comprehensive unit tests for tools/rule_enforcer.py."""
from __future__ import annotations

import contextlib
import io
import json
import pathlib
import re
import subprocess
import sys
import tempfile
import time
import unittest

TOOLS_DIR = pathlib.Path(__file__).resolve().parent
REPO_ROOT = TOOLS_DIR.parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

import rule_enforcer as re_mod  # noqa: E402


# A fixed slice of pure-Python work like the scanner's (regex over GDScript-like lines, splitting): its CPU time
# on the idle reference desktop, and a measure of it now, so timing budgets follow the machine's current speed.
REFERENCE_CPU_IDLE = 0.36


def _reference_cpu() -> float:
    pat = re.compile(r"^\s*(var|const)\s+(\w+)\s*:=\s*(.+)$", re.M)
    text = "\n".join(f"\tvar name_{i} := d[\"k{i}\"]  # note {i}" if i % 3 else f"func f_{i}() -> void:"
                     for i in range(4000))
    t0 = time.process_time()
    n = 0
    for _ in range(300):
        n += len(pat.findall(text))
        n += sum(len(line.split()) for line in text.splitlines())
    assert n > 0
    return time.process_time() - t0


def _write(base: pathlib.Path, rel: str, content: str) -> pathlib.Path:
    p = base / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(content, encoding="utf-8", newline="\n")
    return p


class RuleEnforcerTests(unittest.TestCase):
    def _assert_round_trip(
        self,
        rule_id: str,
        good_files: dict[str, str],
        bad_files: dict[str, str],
        allow_files: dict[str, str],
        expected_bad_count: int = 1,
    ) -> None:
        # 1. Known-good pass
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            for rel, content in good_files.items():
                _write(root, rel, content)
            v = re_mod.run_rules(root, [rule_id])
            self.assertEqual(v, [], f"{rule_id} good fixture unexpectedly flagged: {v}")

        # 2. Known-bad fail with exact replacement hint
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            for rel, content in bad_files.items():
                _write(root, rel, content)
            v = re_mod.run_rules(root, [rule_id])
            self.assertEqual(len(v), expected_bad_count, f"{rule_id} bad fixture count mismatch: {v}")
            for item in v:
                self.assertEqual(item.rule_id, rule_id)
                self.assertEqual(item.replacement, re_mod.REPLACEMENTS[rule_id])

            # 4. Baseline allows legacy (exit 0) & fails strictly on net-new violation (exit 1)
            baseline_path = root / "baseline.json"
            self.assertEqual(
                re_mod.main(["--root", str(root), "--rules", rule_id, "--write-baseline", str(baseline_path)]),
                0,
            )
            self.assertEqual(
                re_mod.main(["--root", str(root), "--rules", rule_id, "--baseline", str(baseline_path)]),
                0,
            )
            self.assertEqual(
                re_mod.main(["--root", str(root), "--rules", rule_id, "--baseline", str(baseline_path), "--strict"]),
                1,
            )

            # Add one net-new violation by duplicating an existing bad file under a second name
            first_rel, first_content = next(iter(bad_files.items()))
            extra_rel = first_rel.replace(".", "_extra.", 1) if "." in first_rel else first_rel + "_extra"
            if rule_id == "status_dates":
                _write(root, "docs/decisions/extra.md", first_content)
            elif rule_id == "switch_taxonomy":
                _write(
                    root,
                    "client/scripts/switches.gd",
                    first_content.replace("}", '\t"--new-undocumented-flag": true,\n}'),
                )
            else:
                _write(root, extra_rel, first_content)
            self.assertEqual(
                re_mod.main(["--root", str(root), "--rules", rule_id, "--baseline", str(baseline_path)]),
                1,
            )

        # 3. Inline milestone allowlist pass
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            for rel, content in allow_files.items():
                _write(root, rel, content)
            v = re_mod.run_rules(root, [rule_id])
            self.assertEqual(v, [], f"{rule_id} allowlisted fixture unexpectedly flagged: {v}")

    def test_rule_1_gd_variant_walrus(self) -> None:
        good = {
            "client/scripts/ok.gd": (
                "extends Node\n"
                "const ARR := [\"a\", \"b\"]\n"
                "func f(d: Dictionary, cfg: ConfigFile, s: String) -> void:\n"
                "\tvar a := int(d.get(\"x\", 0))\n"
                "\tvar b := str(d[\"name\"])\n"
                "\tvar c := d[\"k\"] as String\n"
                "\tvar e: Variant = JSON.parse_string(s)\n"
                "\tvar f2 := bool(cfg.get_value(\"sec\", \"flag\", false))\n"
                "\tvar g := float(str_to_var(s))\n"
                "\tvar h := s in [\"hit\", \"miss\"]\n"
                "\tvar m := {\"x\": d[\"k\"]}\n"
            )
        }
        bad = {
            "client/scripts/bad.gd": (
                "extends Node\n"
                "func f(d: Dictionary, cfg: ConfigFile, s: String) -> void:\n"
                "\tvar a := JSON.parse_string(s)\n"
                "\tvar b := d.get(\"k\")\n"
                "\tvar c := str_to_var(s)\n"
                "\tvar e := cfg.get_value(\"sec\", \"key\")\n"
                "\tvar g := d[\"key\"]\n"
                "\tvar h := d[ 'spaced' ]\n"
            )
        }
        allow = {
            "client/scripts/allow.gd": (
                "extends Node\n"
                "func f(d: Dictionary) -> void:\n"
                "\tvar a := d.get(\"k\")  # zenith-allow: gd_variant_walrus milestone=0.3.4 reason=legacy bridge\n"
                "\t# zenith-allow: gd_variant_walrus milestone=0.3.4 reason=preceding line tag\n"
                "\tvar b := d[\"k\"]\n"
            )
        }
        self._assert_round_trip("gd_variant_walrus", good, bad, allow, expected_bad_count=6)

    def test_rule_2_gd_class_name(self) -> None:
        good = {
            "client/scripts/ok.gd": (
                "extends RefCounted\n"
                "# class_name FakeComment\n"
                "const Foo := preload(\"res://scripts/foo.gd\")\n"
            )
        }
        bad = {
            "client/scripts/bad.gd": "class_name BadGlobalClass\nextends RefCounted\n"
        }
        allow = {
            "client/scripts/allow.gd": (
                "class_name LegacyClass  # zenith-allow: gd_class_name milestone=0.3.4 reason=plugin compat\n"
                "extends RefCounted\n"
            )
        }
        self._assert_round_trip("gd_class_name", good, bad, allow, expected_bad_count=1)

    def test_gd_worker_task(self) -> None:
        good = {
            "client/scripts/world/workers.gd": "extends RefCounted\nfunc f() -> void:\n\tWorkerThreadPool.add_task(f)\n",
            "client/scripts/ok.gd": "extends Node\n# WorkerThreadPool.add_task(x)\nfunc f() -> void:\n\tWorkers.add(f)\n",
        }
        bad = {
            "client/scripts/bad.gd": (
                "extends Node\nfunc f() -> void:\n\tWorkerThreadPool.add_task(f)\n\tWorkerThreadPool.add_group_task(f, 2)\n"
                "\tResourceLoader.load_threaded_request(\"res://a.tscn\")\n"
            )
        }
        allow = {
            "client/scripts/allow.gd": (
                "extends Node\nfunc f() -> void:\n"
                "\tWorkerThreadPool.add_task(f)  # zenith-allow: gd_worker_task milestone=0.3.4 reason=a probe\n"
            )
        }
        self._assert_round_trip("gd_worker_task", good, bad, allow, expected_bad_count=3)

    def test_rule_3_junction_unsafe_delete(self) -> None:
        good = {
            "tools/safe_delete.py": "import shutil\n# robocopy /MOVE without /XJ\n",
            "tools/ok.py": (
                "import subprocess\n"
                "def move_safe(src, dst):\n"
                "    # never use Remove-Item -Recurse or rm -rf\n"
                "    subprocess.run(['robocopy', src, dst, '/MOVE', '/E', '/XJ'])\n"
            ),
            "tools/ok.ps1": "# Do not use Remove-Item -Recurse\nrobocopy $a $b /MIR /XJ\n",
        }
        bad = {
            "tools/bad.ps1": "Remove-Item -Path $tmp -Recurse -Force\n",
            "server/bad.ps1": "robocopy $a $b /MIR\n",
            ".agents/bad.py": "import subprocess\nsubprocess.run(['rm', '-rf', 'build'])\n",
        }
        allow = {
            ".agents/allow.ps1": (
                "# zenith-allow: junction_unsafe_delete milestone=0.3.4 reason=plain scratch dir only\n"
                "Remove-Item -Path $tmp -Recurse -Force\n"
            )
        }
        self._assert_round_trip("junction_unsafe_delete", good, bad, allow, expected_bad_count=3)

    def test_rule_4_status_dates(self) -> None:
        good = {
            "STATUS.md": (
                "# Status\n"
                "- Target milestone: 0.3.4\n"
                "- 13 Decoratives updated without false-positive date match\n"
                "```text\n"
                "2026-12-01 inside fenced code block\n"
                "```\n"
            ),
            "docs/tracker/roadmap.json": '{"version": "0.3.4", "updated_at": "2026-01-02T00:00:00Z"}\n',
        }
        bad = {
            "STATUS.md": "- Released on 2026-05-10\n",
            "docs/SESSION-LOG.md": "- 14 Dec: tested bridge\n",
            "docs/decisions/adr.md": "- Decided Dec 14, 2026\n",
        }
        allow = {
            "STATUS.md": "- Historical note 2026-05-10  <!-- zenith-allow: status_dates milestone=0.3.4 reason=archive -->\n"
        }
        self._assert_round_trip("status_dates", good, bad, allow, expected_bad_count=3)

    def test_rule_5_switch_taxonomy(self) -> None:
        good = {
            "client/scripts/switches.gd": 'const REGISTRY: Dictionary = {\n\t"--alpha-mode": true,\n\t"--beta-flag": true,\n}\n',
            "docs/SWITCHES.md": "# Switches\n`--alpha-mode` (Permanent)\n",
            "docs/RUNNING.md": "# Running\n`--beta-flag` (Experimental)\n",
        }
        bad = {
            "client/scripts/switches.gd": 'const REGISTRY: Dictionary = {\n\t"--alpha-mode": true,\n\t"--undoc-flag": true,\n}\n',
            "docs/SWITCHES.md": "# Switches\n`--alpha-mode`\n",
        }
        allow = {
            "client/scripts/switches.gd": (
                'const REGISTRY: Dictionary = {\n'
                '\t"--undoc-flag": true,  # zenith-allow: switch_taxonomy milestone=0.3.4 reason=internal\n'
                '}\n'
            ),
            "docs/SWITCHES.md": "# Switches\n",
        }
        self._assert_round_trip("switch_taxonomy", good, bad, allow, expected_bad_count=1)

        # Missing switches.gd skips cleanly
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(re_mod.run_rules(pathlib.Path(tmp), ["switch_taxonomy"]), [])

    def test_rule_6_mod_lua_global(self) -> None:
        good = {
            "mod/factorio-3d-bridge/control.lua": (
                "-- global.old_style in comment\n"
                "local msg = 'global.in_string'\n"
                "local dr = settings.global['f3d-detail-radius'].value\n"
                "storage.f3d = storage.f3d or {}\n"
            )
        }
        bad = {
            "mod/factorio-3d-bridge/bad.lua": (
                "global.players = global.players or {}\n"
                "local x = global['state']\n"
            )
        }
        allow = {
            "mod/factorio-3d-bridge/allow.lua": (
                "local x = global.legacy  -- zenith-allow: mod_lua_global milestone=0.3.4 reason=compat shim\n"
            )
        }
        self._assert_round_trip("mod_lua_global", good, bad, allow, expected_bad_count=2)

    def test_rule_mod_module_lookup(self) -> None:
        good = {
            "mod/factorio-3d-bridge/control.lua": (
                "-- package.loaded[\"scripts.belt_sim\"] finds nothing in the game\n"
                "local belt_sim = require(\"scripts.belt_sim\")\n"
                "local text = 'package.loaded[x]'\n"
                "local n = item.package.loaded\n"
            )
        }
        bad = {
            "mod/factorio-3d-bridge/scripts/bad.lua": (
                "local bs = package.loaded[\"scripts.belt_sim\"]\n"
                "local all = package.loaded\n"
                "local one = package['loaded']['scripts.session']\n"
            )
        }
        allow = {
            "mod/factorio-3d-bridge/allow.lua": (
                "local x = package.loaded  -- zenith-allow: mod_module_lookup milestone=0.3.4 reason=lists them\n"
            )
        }
        self._assert_round_trip("mod_module_lookup", good, bad, allow, expected_bad_count=3)

    def test_rule_7_godot_log_isolation(self) -> None:
        good = {
            "tools/run_ok.py": (
                "import subprocess\n"
                "def run_godot(godot, log_path):\n"
                "    cmd = [godot, '--headless']\n"
                "    cmd += ['--audio-driver', 'Dummy', '--log-file', str(log_path), '--path', 'client']\n"
                "    subprocess.run(cmd)\n"
                "FLAGS = frozenset({'--headless', '--path'})\n"
            ),
            "tools/test_fixture_ignored.py": (
                "import subprocess\n"
                "def fake():\n"
                "    subprocess.run(['godot', '--headless'])\n"
            ),
        }
        bad = {
            "tools/bad_audio.py": (
                "import subprocess\n"
                "subprocess.run(['godot', '--headless', '--path', 'client', '--log-file', 'x.log'])\n"
            ),
            "tools/bad_log.py": (
                "import subprocess\n"
                "subprocess.run(['godot', '--headless', '--audio-driver', 'Dummy', '--path', 'client'])\n"
            ),
        }
        allow = {
            "tools/allow.py": (
                "import subprocess\n"
                "# zenith-allow: godot_log_isolation milestone=0.3.4 reason=probe tool\n"
                "subprocess.run(['godot', '--headless', '--path', 'client'])\n"
            )
        }
        self._assert_round_trip("godot_log_isolation", good, bad, allow, expected_bad_count=2)

    def test_allowlist_requires_milestone_reason_and_matching_rule(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(
                root,
                "client/scripts/bad_allow.gd",
                (
                    "class_name MissingMeta  # zenith-allow: gd_class_name milestone=0.3.4\n"
                    "class_name WrongRule  # zenith-allow: status_dates milestone=0.3.4 reason=wrong\n"
                ),
            )
            v = re_mod.run_rules(root, ["gd_class_name"])
            self.assertEqual(len(v), 2)

    def test_compare_rev_mode_in_temp_git_repo(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(root, "client/scripts/legacy.gd", "class_name LegacyAllowed\n")
            subprocess.run(["git", "init"], cwd=root, check=True, capture_output=True)
            subprocess.run(["git", "config", "user.name", "test-bot"], cwd=root, check=True, capture_output=True)
            subprocess.run(["git", "config", "user.email", "test@example.invalid"], cwd=root, check=True, capture_output=True)
            subprocess.run(["git", "add", "."], cwd=root, check=True, capture_output=True)
            subprocess.run(["git", "commit", "-m", "baseline"], cwd=root, check=True, capture_output=True)

            # Working tree still matches HEAD -> exit 0 in compare-rev mode
            self.assertEqual(re_mod.main(["--root", str(root), "--compare-rev", "HEAD"]), 0)
            # Strict still fails on legacy violation
            self.assertEqual(re_mod.main(["--root", str(root), "--compare-rev", "HEAD", "--strict"]), 1)

            # Introduce net-new violation -> exit 1
            _write(root, "client/scripts/new.gd", "class_name NetNew\n")
            self.assertEqual(re_mod.main(["--root", str(root), "--compare-rev", "HEAD"]), 1)

    def test_malformed_and_missing_inputs_exit_2(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            missing_dir = root / "does_not_exist"
            missing_base = root / "no_base.json"
            bad_json = _write(root, "bad.json", "{not valid json")
            bad_schema = _write(root, "bad_schema.json", '{"wrong": []}')

            self.assertEqual(re_mod.main(["--root", str(missing_dir)]), 2)
            self.assertEqual(re_mod.main(["--root", str(root), "--rules", "no_such_rule"]), 2)
            self.assertEqual(re_mod.main(["--root", str(root), "--baseline", str(missing_base)]), 2)
            self.assertEqual(re_mod.main(["--root", str(root), "--baseline", str(bad_json)]), 2)
            self.assertEqual(re_mod.main(["--root", str(root), "--baseline", str(bad_schema)]), 2)
            self.assertEqual(re_mod.main(["--root", str(REPO_ROOT), "--compare-rev", "bad-rev-xyz-999"]), 2)
            self.assertEqual(
                re_mod.main(["--root", str(root), "--baseline", str(bad_schema), "--compare-rev", "HEAD"]),
                2,
            )

    def test_deterministic_output(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _write(root, "client/scripts/a.gd", "class_name A\n")
            _write(root, "mod/factorio-3d-bridge/a.lua", "global.x = 1\n")
            p1 = subprocess.run(
                [sys.executable, str(TOOLS_DIR / "rule_enforcer.py"), "--root", str(root), "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            p2 = subprocess.run(
                [sys.executable, str(TOOLS_DIR / "rule_enforcer.py"), "--root", str(root), "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(p1.returncode, 1)
            self.assertEqual(p1.stdout, p2.stdout)

    def test_real_repo_performance_and_baseline_counts(self) -> None:
        # The budget is 3 s of CPU on an idle reference desktop, where _reference_cpu() takes ~0.36 s; it scales with
        # how fast this machine runs pure Python right now (measured before and after the scan). Wall clock and
        # plain CPU time both swell under a parallel check.py run (5 s wall, 4.3 s CPU at 2x oversubscription) and
        # say nothing about the scan itself; the ratio stays put (7.1 idle, 6.3 loaded). An in-process --json run
        # starts no subprocesses, so all its work is counted.
        ref = _reference_cpu()
        out = io.StringIO()
        t0 = time.process_time()
        with contextlib.redirect_stdout(out):
            rc = re_mod.main(["--root", str(REPO_ROOT), "--json"])
        cpu = time.process_time() - t0
        ref = (ref + _reference_cpu()) / 2.0
        budget = 3.0 * ref / REFERENCE_CPU_IDLE
        self.assertLess(cpu, budget, f"rule_enforcer took too long: {cpu:.2f}s of CPU, budget {budget:.2f}s "
                        f"(3 s at reference speed; reference work took {ref:.2f}s here, {REFERENCE_CPU_IDLE}s idle)")
        self.assertIn(rc, (0, 1))
        data = json.loads(out.getvalue())
        self.assertEqual(set(data["counts_by_rule"].keys()), set(re_mod.ALL_RULES))
        self.assertIsInstance(data["violations"], list)

    def test_adversarial_edge_cases_regression(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # Mid-line triple-quoted string should NOT trigger; multiline parenthesized walrus SHOULD trigger.
            _write(
                root,
                "client/scripts/edge.gd",
                'var s = """\n\tvar fake := d["x"]\n\tclass_name FakeClass\n"""\n'
                'var real := (\n\td["x"]\n)\n',
            )
            # Trailing "# avoid stale" comment on real unsafe command must still trigger; PROGRESS.md date triggers.
            _write(root, "tools/bad_ps.ps1", "Remove-Item $foo -Recurse -Force # avoid stale files\n")
            _write(root, "tools/bad_py_var.py", 'import subprocess\ncmd = ["robocopy", "a", "b", "/MIR"]\nsubprocess.run(cmd)\n')
            _write(root, "PROGRESS.md", "- Date leak: 2026-12-14\n")
            # Godot edge cases: keyword args=, --log-file after --, and unsafe command before later safe reassignment.
            _write(
                root,
                "tools/godot_edge.py",
                "import subprocess\n"
                "def f():\n"
                "    subprocess.run(args=['godot', '--headless', '--path', 'client'])\n"
                "    subprocess.run(['godot', '--headless', '--audio-driver', 'Dummy', '--path', 'client', '--', '--log-file', 'x.log'])\n"
                "    c = ['godot', '--headless', '--path', 'client']\n"
                "    subprocess.run(c)\n"
                "    c = ['godot', '--headless', '--audio-driver', 'Dummy', '--log-file', 'ok.log']\n"
                "    subprocess.run(c)\n",
            )
            viols = re_mod.run_rules(root)
            by_rule = re_mod.counts_by_rule(viols)
            self.assertEqual(by_rule["gd_class_name"], 0)
            self.assertEqual(by_rule["gd_variant_walrus"], 1)
            self.assertEqual(by_rule["junction_unsafe_delete"], 2)
            self.assertEqual(by_rule["status_dates"], 1)
            self.assertEqual(by_rule["godot_log_isolation"], 3)


if __name__ == "__main__":
    unittest.main()
