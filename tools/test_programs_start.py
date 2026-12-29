"""A Zenith started inside another program's job (a launcher, a remote shell, a scheduler) can start Factorio.

Godot 4.8 without a console starts every program but itself with CREATE_BREAKAWAY_FROM_JOB. In a job that forbids leaving it Windows
refuses that ("Could not create child process"), and no world started: neither the bridge's link (cmd.exe) nor Factorio.
The client starts what a world needs through client/scripts/menu/programs.gd, whose native half (programs_native.cpp) tries once
more without that flag. Here the windowed Godot (never the console one,
which hasn't got the problem), headless, in such a job. Windows only.
"""
import ctypes
import json
import pathlib
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import check  # noqa: E402

CREATE_SUSPENDED = 0x4
CREATE_NO_WINDOW = 0x08000000


def run_in_job(command: list, log: pathlib.Path) -> str:
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.CreateJobObjectW.restype = ctypes.c_void_p
    k.AssignProcessToJobObject.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    k.CloseHandle.argtypes = [ctypes.c_void_p]
    job = k.CreateJobObjectW(None, None)  # (no limits: also none that lets a program out)
    with open(log, "wb") as out:
        p = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT,
                             creationflags=CREATE_SUSPENDED | CREATE_NO_WINDOW)
        try:
            if not k.AssignProcessToJobObject(job, int(p._handle)):
                raise ctypes.WinError(ctypes.get_last_error())
            ctypes.WinDLL("ntdll").NtResumeProcess(ctypes.c_void_p(int(p._handle)))
            p.wait(90)
        finally:
            if p.poll() is None:
                p.kill()
            k.CloseHandle(job)
    return log.read_text(encoding="utf-8", errors="replace")


def main() -> int:
    if sys.platform != "win32":
        print("SKIPPED: only Windows has jobs")
        return 0
    godot = pathlib.Path(check.godot_path())
    windowed = godot.with_name(godot.name.replace("_console", "").replace(".console", ""))
    if windowed == godot or not windowed.is_file():
        print(f"SKIPPED: no windowed Godot beside {godot.name}")
        return 0
    with tempfile.TemporaryDirectory(prefix="zenith-programs-") as tmp:
        text = run_in_job([str(windowed), "--headless", "--audio-driver", "Dummy", "--path", str(ROOT / "client"),
                           "--log-file", str(pathlib.Path(tmp) / "godot.log"), "-s", "res://tests/programs_start_probe.gd"],
                          pathlib.Path(tmp) / "out.log")
    line = next((s for s in text.splitlines() if s.startswith("PROBE ")), "")
    if not line:
        print("FAIL: the probe said nothing\n" + text[-2000:])
        return 1
    got = json.loads(line[6:])
    print(got)
    if not got["new"]:
        print("SKIPPED: the native library is older than programs_native.cpp; rebuild it (client/native/belt_sim/build.bat)")
        return 0
    failed = [what for what, ok in {
        "a program runs and is read": got["run"] == 0 and got["out"] == "read",
        "a program runs beside Zenith and is seen running": got["started"],
        "and is ended": got["stopped"],
        "one that isn't there still fails": got["nothing"] == -1,
    }.items() if not ok]
    if got["godot"] == 0:
        print("(Godot itself starts programs in such a job now: programs_native.cpp may no longer be needed)")
    for what in failed:
        print("FAIL: " + what)
    print(f"test_programs_start: {4 - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
