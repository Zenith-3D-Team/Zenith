#!/usr/bin/env python3
"""tools/run_folder.py without a window: where a speed test writes, and that its files always come back."""
import contextlib
import io
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
import run_folder as F  # noqa: E402
import safe_delete  # noqa: E402


class RunFolder(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = pathlib.Path(self.tmp.name).resolve()
        self.ssd, self.keep = base / "ssd", base / "disk" / "walk-1"
        self.ssd.mkdir()
        env = mock.patch.dict(os.environ, {"ZENITH_RUN_FOLDER": str(self.ssd)})
        env.start()
        self.addCleanup(env.stop)
        slow = mock.patch.object(F, "is_ssd", lambda p: False)
        slow.start()
        self.addCleanup(slow.stop)

    def run_it(self, work):
        with contextlib.redirect_stdout(io.StringIO()) as said:
            try:
                with F.fast(self.keep) as out:
                    work(out)
            finally:
                self.said = said.getvalue()

    def test_written_on_the_ssd_and_kept_where_people_look(self):
        def work(out):
            self.assertTrue(out.is_relative_to(self.ssd))
            self.assertEqual(out.name, "walk-1")
            (out / "a").mkdir()
            (out / "a" / "godot.log").write_text("x")
            (out / "run.json").write_text(json.dumps({"log": str(out / "a" / "godot.log")}))
            (out / "cmd.txt").write_text((out / "a").as_posix())
            self.assertFalse((self.keep / "run.json").exists())
            print("summary: %s" % (out / "run.json"))
        self.run_it(work)
        self.assertEqual(json.loads((self.keep / "run.json").read_text())["log"], str(self.keep / "a" / "godot.log"))
        self.assertEqual((self.keep / "cmd.txt").read_text(), (self.keep / "a").as_posix())
        self.assertEqual((self.keep / "a" / "godot.log").read_text(), "x")
        self.assertIn("summary: %s" % (self.keep / "run.json"), self.said)
        self.assertEqual(list(self.ssd.iterdir()), [])

    def test_a_run_that_fails_or_is_stopped_keeps_its_files(self):
        for error in (RuntimeError, KeyboardInterrupt, SystemExit):
            def work(out):
                (out / (error.__name__ + ".log")).write_text("x")
                raise error()
            with self.assertRaises(error):
                self.run_it(work)
            self.assertTrue((self.keep / (error.__name__ + ".log")).exists())
        self.assertEqual(list(self.ssd.iterdir()), [])

    def test_a_killed_runs_files_come_with_the_next_run(self):
        code = ("import os, sys; sys.path.insert(0, sys.argv[1]); import run_folder as F; F.is_ssd = lambda p: False\n"
                "with F.fast(sys.argv[2]) as out:\n (out / 'half.log').write_text('x'); sys.stdout.flush(); os._exit(9)")
        killed = self.keep.parent / "killed"
        self.assertEqual(subprocess.run([sys.executable, "-c", code, str(TOOLS), str(killed)], capture_output=True).returncode, 9)
        self.assertFalse((killed / "half.log").exists())
        self.run_it(lambda out: None)
        self.assertTrue((killed / "half.log").exists())
        self.assertIn(str(killed), self.said)
        self.assertEqual(list(self.ssd.iterdir()), [])

    def test_links_are_not_followed(self):
        far = self.keep.parent / "mod"
        far.mkdir(parents=True)
        (far / "control.lua").write_text("x")
        self.run_it(lambda out: safe_delete.make_link(out / "link", far))
        self.assertFalse((self.keep / "link").exists())
        self.assertTrue((far / "control.lua").exists())

    def test_files_that_cant_be_copied_stay_and_the_run_says_so(self):
        with mock.patch.object(F, "copy_back", side_effect=OSError("disk full")), self.assertRaises(OSError):
            self.run_it(lambda out: (out / "a.log").write_text("x"))
        self.assertIn("NOT COPIED", self.said)
        self.assertEqual(len(list(self.ssd.rglob("a.log"))), 1)

    def test_without_an_ssd_one_line_says_so(self):
        with mock.patch.dict(os.environ, {"ZENITH_RUN_FOLDER": ""}):
            self.run_it(lambda out: self.assertEqual(out, self.keep))
        self.assertEqual(self.said.strip(), F.NO_SSD)

    def test_an_ssd_or_off_writes_there_directly(self):
        with mock.patch.object(F, "is_ssd", lambda p: True):
            self.run_it(lambda out: self.assertEqual(out, self.keep))
        with mock.patch.dict(os.environ, {"ZENITH_RUN_FOLDER": "off"}):
            self.run_it(lambda out: self.assertEqual(out, self.keep))
        self.assertEqual(self.said, "")


class Disk(unittest.TestCase):
    def test_this_pc_answers_or_says_it_cant_tell(self):
        self.assertIn(F.is_ssd(TOOLS / "not" / "there"), (True, False, None))


if __name__ == "__main__":
    unittest.main()
