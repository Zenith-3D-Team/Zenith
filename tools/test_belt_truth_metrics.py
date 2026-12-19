"""Belt truth metrics sidecar tests. No server or window needed."""
import json
import os
import pathlib
import sys
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_truth_run as R  # noqa: E402
import test_telemetry as telemetry  # noqa: E402


class BeltTruthMetrics(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.out = pathlib.Path(tmp.name)
        self.log = self.out / "metrics.jsonl"
        self.info = {"client_args": ["--belt-engine=v2"]}
        self.row = {"region": "save (walking)", "segment": "s0 (start)", "game_items": 42,
                    "valid": True, "verdict": "PASS (ideal)", "strict_pct": 99.5, "drawn_pct": 100,
                    "phantom_pct": 0, "gaps_min": 0, "split_motion": 0, "frozen_pct": None}
        self.gate = {"why": [], "ups": {"avg": 60}, "fps": {"low1": 55, "slow_pct": 0.1}}
        self.report = {"rows": [self.row], "stations": {"save": {"validity": self.gate}}}

    def record(self, **args):
        run = self.out / "run.json"
        run.write_text(json.dumps(self.info))
        os.utime(run, (1700000000, 1700000000))
        prov = {"commit": "012345678", "branch": "main", "dirty": True}
        with patch.dict(os.environ, ZENITH_TEST_TELEMETRY_DIR=str(self.out)), \
                patch.object(telemetry, "git_provenance", return_value=prov):
            R._record_metrics(self.out, self.info, self.report, True, SimpleNamespace(**args))
        if not self.log.exists():
            return {}
        records = [json.loads(line) for line in self.log.read_text(encoding="utf-8").splitlines()]
        return {r["key"]: r for r in records}

    def test_live_row_and_station(self):
        records = self.record()
        prefix = "belt_truth.save.v2.save_walking.s0."
        strict = records[prefix + "strict_pct"]
        self.assertEqual((strict["value"], strict["unit"], strict["status"]), (99.5, "%", "PASS"))
        self.assertEqual((strict["commit"], strict["branch"], strict["dirty"]), ("012345678", "main", True))
        self.assertEqual(strict["at"], "2023-11-14T22:13:20Z")
        self.assertEqual(strict["env"]["server"], "factorio")
        self.assertTrue(all(r["valid"] and r["qualifies_production"] for r in records.values()))
        self.assertEqual(records["belt_truth.save.v2.station_save.ups_avg"]["value"], 60)
        self.assertEqual(records[prefix + "gaps_min"]["value"], 0)
        self.assertEqual(records[prefix + "split_motion"]["value"], 0)
        self.assertNotIn(prefix + "frozen_pct", records)

    def test_valid_capture_can_fail_its_belt_gate(self):
        self.row.update(verdict="FAIL: 2 holes", holes=2)
        records = self.record()
        holes = records["belt_truth.save.v2.save_walking.s0.holes"]
        self.assertEqual((holes["status"], holes["value"]), ("FAIL", 2))
        self.assertFalse(holes["valid"])
        self.assertFalse(holes["qualifies_production"])
        self.assertEqual(records["belt_truth.save.v2.station_save.ups_avg"]["status"], "PASS")

    def test_lag_invalidates_row_and_station(self):
        self.row.update(valid=False, verdict="INVALID: lag")
        self.gate.update(why=["lag"], ups={"avg": 51})
        records = self.record()
        self.assertEqual(records["belt_truth.save.v2.station_save.ups_avg"]["value"], 51)
        self.assertTrue(all(r["status"] == "INVALID" and not r["qualifies_production"] for r in records.values()))

    def test_empty_row_has_no_accuracy(self):
        self.row.update(game_items=0, verdict="NO DATA")
        self.assertEqual(len(self.record()), 3)

    def test_fixture_from_recorded_metadata_is_diagnostic(self):
        self.info.update(recorded_validity={"save": self.gate})
        records = self.record()
        self.assertIn("belt_truth.diag.fixture.save.v2.save_walking.s0.strict_pct", records)
        self.assertTrue(all(r["env"]["server"] == "fixture" and not r["qualifies_production"]
                            for r in records.values()))

    def test_replay_never_qualifies(self):
        records = self.record(replay="stream.bin")
        self.assertIn("belt_truth.diag.replay.save.v2.station_save.ups_avg", records)
        self.assertTrue(all(r["env"]["execution"] == "replay" and not r["qualifies_production"]
                            for r in records.values()))

    def test_rescoring_does_not_publish_duplicate_or_new_provenance(self):
        self.assertFalse(self.record(analyze="saved"))
        self.assertFalse(self.record(from_run="saved"))


if __name__ == "__main__":
    unittest.main()
