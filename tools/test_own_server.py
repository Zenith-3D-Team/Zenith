#!/usr/bin/env python3
"""Test tools stop only the Factorio they started (tools/own_server.py). No Factorio: the process lists are made up, and
the only programs ended are sleeping pythons this test started."""
from __future__ import annotations

import os
import pathlib
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

TOOLS = pathlib.Path(__file__).resolve().parent
for p in (TOOLS, TOOLS / "bench", TOOLS / "look", TOOLS / "belt_live"):
    sys.path.insert(0, str(p))

SLEEP = "import time; time.sleep(60)"
FAKE_ID = 999999  # no such program


def sleeper():
    return subprocess.Popen([sys.executable, "-c", SLEEP], creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))


class Asked:
    """subprocess.run that starts nothing: it answers a process list with a stranger's server under `folder`."""

    def __init__(self, folder):
        self.line = "%d factorio.exe --start-server %s\\mine\\server\\saves\\world.zip" % (FAKE_ID, folder)
        self.said = []

    def __call__(self, cmd, *a, **kw):
        self.said.append(" ".join(str(c) for c in cmd))
        return subprocess.CompletedProcess(cmd, 0, stdout=self.line + "\n", stderr="")

    def ended(self):
        return [c for c in self.said if "taskkill" in c or "Stop-Process" in c]


class NotByFolderName(unittest.TestCase):
    """A server under the run's folder that the tool didn't start is left alone."""

    def check(self, call):
        with tempfile.TemporaryDirectory() as tmp:
            asked = Asked(pathlib.Path(tmp).resolve())
            with mock.patch("subprocess.run", asked), mock.patch.dict(sys.modules, {"psutil": None}), \
                    mock.patch("time.sleep"):
                call(pathlib.Path(tmp).resolve())
            self.assertEqual([], asked.ended())

    def test_belt_view_check(self):
        import belt_view_check
        self.check(belt_view_check.stop_server)

    def test_compare_builds(self):
        import compare_builds

        def call(tmp):
            build = compare_builds.Build("x", tmp)
            build.data.mkdir(parents=True)
            (build.data / "rcon-password.txt").write_text("fake")
            with mock.patch.object(compare_builds.rcon, "run") as said:
                compare_builds.stop_server(build, (1, 2, 3, 4))
            self.assertEqual(0, said.call_count, "/quit sent to a server this run didn't start")
        self.check(call)

    def test_hybrid_cost(self):
        import hybrid_cost
        self.check(hybrid_cost.stop_factorio)

    def test_factorio_reference(self):
        try:
            import factorio_reference
        except ImportError as e:
            self.skipTest("NOT RUN: %s" % e)
        self.check(factorio_reference.stop)


class Noted(unittest.TestCase):
    def setUp(self):
        import own_server
        self.o = own_server
        self.tmp = tempfile.TemporaryDirectory()
        self.note = own_server.note_path(self.tmp.name, "this_test")
        self.programs = []

    def tearDown(self):
        for p in self.programs:
            p.kill()
            p.wait()
        self.tmp.cleanup()

    def program(self):
        self.programs.append(sleeper())
        return self.programs[-1]

    def test_stops_what_it_noted_only(self):
        mine, other = self.program(), self.program()
        self.o.record(self.note, mine.pid)
        self.assertEqual([mine.pid], self.o.stop(self.note))
        self.assertIsNotNone(mine.wait(30))
        self.assertIsNone(other.poll())
        self.assertFalse(self.note.exists())

    def test_the_id_reused_by_another_program(self):
        other = self.program()
        self.assertFalse(self.o.end(other.pid, self.o.created(other.pid) + 1))
        self.assertIsNone(other.poll())

    def test_another_live_runs_server_and_a_leftover(self):
        server, writer = self.program(), self.program()
        self.note.write_text('[[%d, %d, %d, %d]]' % (server.pid, self.o.created(server.pid), writer.pid, self.o.created(writer.pid)))
        self.assertEqual([], self.o.stop(self.note), "its run still lives")
        self.assertIsNone(server.poll())
        writer.kill()
        writer.wait()
        self.assertEqual([server.pid], self.o.stop(self.note), "a leftover")

    @unittest.skipUnless(os.name == "nt", "the launch script is PowerShell")
    def test_what_a_launcher_started(self):
        other = self.program()
        # Like run-server.ps1: starts the server and returns at once.
        python = getattr(sys, "_base_executable", sys.executable)  # (a venv's python.exe is one program more in between)
        launcher = subprocess.Popen([python, "-c", "import subprocess,sys; subprocess.Popen([sys.executable,'-c',%r])" % SLEEP],
                                    creationflags=subprocess.CREATE_NO_WINDOW)
        launcher.wait(30)
        t0 = time.time()
        found = []
        while not found and time.time() - t0 < 30:
            found = self.o.record_children(self.note, launcher.pid, "python")
        self.assertTrue(found)
        self.assertNotIn(other.pid, found)
        self.assertTrue(set(self.o.stop(self.note)))
        self.assertIsNone(other.poll())
        self.assertEqual([], self.o.pids(self.note))


class Det(unittest.TestCase):
    def test_a_stale_state_file_ends_nothing(self):
        import det
        other = sleeper()
        try:
            cls = next(v for v in vars(det).values() if isinstance(v, type) and {"stop", "scene"} <= set(vars(v)))
            server = cls.__new__(cls)
            server.state = {"pid": other.pid, "password": "fake"}
            with tempfile.TemporaryDirectory() as tmp, mock.patch.object(det, "STATE", pathlib.Path(tmp) / "server.json"), \
                    mock.patch.object(cls, "cmd", side_effect=OSError), mock.patch("time.sleep"):
                server.stop()
            time.sleep(0.5)
            self.assertIsNone(other.poll(), "a program that only has the noted id was ended")
        finally:
            other.kill()
            other.wait()


PS = r'''
$ErrorActionPreference = "Stop"
$ast = [System.Management.Automation.Language.Parser]::ParseFile("@FILE@", [ref]$null, [ref]$null)
$want = "Get-ProcessStart", "Add-BuildServerNote", "Get-NotedServers", "Stop-BuildServer"
foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
  if ($want -contains $f.Name) { Invoke-Expression $f.Extent.Text }
}
# Fakes: nothing real is listed, spoken to or stopped.
function Get-CimInstance { [pscustomobject]@{ ProcessId = 999999; Name = "factorio.exe"; CommandLine = "factorio.exe --start-server @DATA@\saves\world.zip" } }
function Stop-Process { param($Id, [switch]$Force, $ErrorAction) Write-Output "ENDED $Id" | Out-Host }
function Send-FactorioRcon { Write-Host "QUIT" }
function Start-Sleep {}
Stop-BuildServer -Build ([pscustomobject]@{ server_dir = "@SERVER@" }) -RconPort 1
'''


@unittest.skipUnless(os.name == "nt", "PowerShell")
class Matrix(unittest.TestCase):
    def test_run_matrix_stops_nothing_it_did_not_note(self):
        with tempfile.TemporaryDirectory() as tmp:
            server = pathlib.Path(tmp).resolve() / "server"
            (server / "data").mkdir(parents=True)
            (server / "data" / "rcon-password.txt").write_text("fake")
            script = pathlib.Path(tmp) / "t.ps1"
            script.write_text(PS.replace("@FILE@", str(TOOLS / "bench" / "run_matrix.ps1")).replace("@DATA@", str(server / "data"))
                              .replace("@SERVER@", str(server)), encoding="utf-8-sig")
            r = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(script)],
                               capture_output=True, text=True, timeout=120, creationflags=subprocess.CREATE_NO_WINDOW)
            self.assertEqual(0, r.returncode, r.stdout + r.stderr)
            self.assertNotIn("ENDED", r.stdout)
            self.assertNotIn("QUIT", r.stdout)


if __name__ == "__main__":
    unittest.main()
