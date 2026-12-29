#!/usr/bin/env python3
"""tools/live_check.py sends nothing to a server unless --scratch-world says its world may be torn up. No server:
RCON and the UDP client are stand-ins."""
from __future__ import annotations

import contextlib
import io
import pathlib
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import live_check  # noqa: E402
import test_telemetry  # noqa: E402


class Guard(unittest.TestCase):
    def run_with(self, *argv):
        touched = mock.Mock(side_effect=RuntimeError("touched the server"))
        with mock.patch.object(sys, "argv", ["live_check.py", *argv]), mock.patch.object(live_check.rcon, "run", touched), \
                mock.patch.object(live_check, "Client", touched), mock.patch.object(test_telemetry, "refuse_if_locked"), \
                mock.patch.object(test_telemetry, "start_telemetry", return_value=None), \
                contextlib.redirect_stdout(io.StringIO()):
            try:
                live_check.main()
            except SystemExit as e:
                return e.code, touched.call_count
            except RuntimeError:
                return "ran", touched.call_count

    def test_without_the_flag_nothing_is_sent(self):
        self.assertEqual((2, 0), self.run_with())
        self.assertEqual((2, 0), self.run_with("--only", "ui"))

    def test_with_the_flag_it_runs(self):
        self.assertEqual("ran", self.run_with("--scratch-world")[0])


if __name__ == "__main__":
    unittest.main()
