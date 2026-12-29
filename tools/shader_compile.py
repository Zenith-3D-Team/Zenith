#!/usr/bin/env python3
"""Compiles every shader of the client on the graphics card, in a small silent window: once a round, before anybody plays.

Without a screen Godot compiles no shader, so no other check sees one that the graphics card refuses, and Zenith ends at
its first start with it (an empty shader is a FATAL). This draws each of them once (client/tests/shader_compile.gd), with
an empty shader cache, and names the shader also when the program crashes. shader_names.py finds without a window the
locals that compile but reckon with a uniform.

  python tools/shader_compile.py [--driver d3d12|vulkan] [--only NAME,...] [--keep] [--shared]

Waits for the window lock (art-src/alt/runs/window.lock) and never opens a window while the owner is in a game. It measures
no times and needs no focus: started by the queue's with_lock.py it runs beside other checks (--shared: no lock of its own).
Exit code: 0 all compiled, 1 some did not, 75 not run.
"""
from __future__ import annotations

import argparse
import contextlib
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
import check  # noqa: E402
import owner_game  # noqa: E402

MOST_S = 420.0  # one round of Godot (--most-s): a slow card's next round goes on behind the batch it was in


def gone(path: pathlib.Path, wait_s: float = 30.0) -> None:
    """Deletes a file; one a stopped Godot still holds is asked for again until it lets go."""
    end = time.monotonic() + wait_s
    while True:
        try:
            path.unlink(missing_ok=True)
            return
        except PermissionError:
            if time.monotonic() > end:
                raise
            time.sleep(0.5)


def one(driver: str, folder: pathlib.Path, only: list[str] | None = None, leave: list[str] | None = None) -> tuple[list[str], int | str, str]:
    """The report's lines, how it ended and what the graphics card said last."""
    report, log = folder / "report.txt", folder / "godot.log"
    env = {**check.CHILD_ENV, "APPDATA": str(folder / "user")}  # an empty shader cache, and none of the player's files
    (folder / "user").mkdir(exist_ok=True)
    cmd = [check.godot_path(), "--rendering-driver", driver, "--audio-driver", "Dummy", "--windowed", "--resolution", "480x270",
           "--path", str(ROOT / "client"), "--log-file", str(log), "-s", "res://tests/shader_compile.gd", "--", f"--report={report.as_posix()}"]
    for name, those in (("only", only), ("not", leave)):
        if those:
            (folder / f"{name}.txt").write_text("\n".join(those), encoding="utf-8", newline="\n")
            cmd.append(f"--{name}={(folder / (name + '.txt')).as_posix()}")
    for old in (report, log):
        gone(old)
    proc = owner_game.open_window(cmd, cwd=ROOT, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                  creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    try:
        ended: int | str = proc.wait(MOST_S)
    except subprocess.TimeoutExpired:
        owner_game.end_tree(proc.pid)
        with contextlib.suppress(subprocess.TimeoutExpired):
            proc.wait(30.0)
        ended = f"stopped after {MOST_S:.0f} s"
    said = re.findall(r"^(?:ERROR: 0:|SHADER ERROR: ).*", log.read_text(encoding="utf-8", errors="replace"), re.M) if log.is_file() else []
    return (report.read_text(encoding="utf-8", errors="replace").splitlines() if report.is_file() else [], ended, said[0][:300] if said else "")


def left_open(lines: list[str]) -> list[str]:
    """The names of a batch that was begun and never ended: what it crashed on."""
    began = [x for x in lines if x.startswith("BEGIN ")]
    return began[-1][6:].split(",") if began and not lines[-1].startswith(("OK ", "FAIL ", "DONE ")) else []


def sweep(driver: str, folder: pathlib.Path, only: list[str]) -> tuple[list[str], int]:
    """What is wrong, a line each, and how many shaders were compiled. After a crash it goes on behind the batch it was in."""
    told: list[str] = []
    seen: list[str] = []
    suspects: list[str] = []
    while True:
        lines, ended, _said = one(driver, folder, only, seen)
        told += [x for x in lines if x.startswith(("ON ", "BEFORE ", "NOT CHECKED ")) and x not in told and not (seen and x.startswith("ON "))]
        batches = [x[6:].split(",") for x in lines if x.startswith("BEGIN ")]
        new = [n for b in batches for n in b if n not in seen]
        seen += new
        suspects += [n for x in lines if x.startswith("FAIL ") for n in x[5:].split(": ")[0].split(",")] + left_open(lines)
        if any(x.startswith("DONE ") for x in lines):
            break
        if not new:
            return [*told, f"FAIL no shader was tried: {ended}"], len(seen)
    # Of a batch only that one of it is wrong is known: each of those once more by itself.
    for name in dict.fromkeys(suspects):
        lines, ended, said = one(driver, folder, [name])
        wrong = [x for x in lines if x.startswith("FAIL ")][:1]
        if wrong or left_open(lines):
            told.append(f"FAIL {name}: {said or wrong[0].split(': ', 1)[1] if said or wrong else 'no reason given'}"
                        + (f" (Zenith ends with it: {ended})" if left_open(lines) else ""))
    return told, len(seen)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--driver", default="d3d12" if os.name == "nt" else "vulkan", choices=("d3d12", "vulkan"))
    ap.add_argument("--only", default="", help="names as the report has them, comma-separated")
    ap.add_argument("--most-s", type=float, default=MOST_S, help="the most seconds one round of Godot may take")
    ap.add_argument("--keep", action="store_true", help="keep the folder with the logs")
    ap.add_argument("--shared", action="store_true", help="the queue's shared hold is there already (with_lock.py)")
    a = ap.parse_args()
    globals()["MOST_S"] = a.most_s
    from belt_truth_run import WindowLock

    folder = pathlib.Path(tempfile.mkdtemp(prefix="zenith-shader-compile-"))
    t0 = time.monotonic()
    lock = WindowLock(owner="shader-compile", wait=3600.0)
    try:
        if not a.shared:
            lock.acquire()
    except SystemExit as e:
        print(f"NOT RUN: {e}")
        return 75
    try:
        told, count = sweep(a.driver, folder, [x for x in a.only.split(",") if x])
    finally:
        lock.release()
    print("\n".join(told))
    if not count:  # (a name with a slip in it, or without .gdshader: nothing was looked at, so nothing passed)
        print("NOT RUN: no shader compiled" + (f"; none is called {a.only} (names end in .gdshader)" if a.only else ""))
        shutil.rmtree(folder, ignore_errors=True)
        return 2
    bad = sum(x.startswith("FAIL ") for x in told)
    keep = bad > 0 or a.keep
    print(f"{f'{bad} FAILED' if bad else 'all compiled'}: {count} shaders with {a.driver}, {time.monotonic() - t0:.0f} s" + (f"; logs in {folder}" if keep else ""))
    if not keep:
        shutil.rmtree(folder, ignore_errors=True)
    return 1 if bad else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except owner_game.OwnerPlaying as e:
        print(f"NOT RUN: {e}")
        sys.exit(75)
