"""server/core_split.ps1 (the launchers' core split) and run-headless.sh's twin of it.

Windows: the mask rule on made-up CPU sets (-Classes, -DryRun), the PC's own CPU sets read, a real split and
restore on a process this test starts (a sleeping PowerShell, ended after), a refused split (no such process),
Off, and run-server.ps1 / factorio-with-zenith.ps1 wiring. Elsewhere: run-headless.sh's syntax and switch.
"""
import os
import shutil
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
PS1 = REPO / "server" / "core_split.ps1"
fails = 0


def ok(cond, what):
    global fails
    if not cond:
        fails += 1
        print("FAIL:", what)


def ps(*args):
    r = subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                        "-File", str(PS1), *args], capture_output=True, text=True, timeout=60)
    return r.stdout.strip()


def windows():
    laptop = ",".join("%d:%d" % (i, 1 if i < 8 else 0) for i in range(24))
    ok(ps("-DryRun", "-Classes", laptop) == "applied 0xff of 0xffffff", "laptop mask")
    ok(ps("-DryRun", "-Classes", "0:0,1:0,2:2,3:2,4:1") == "applied 0xc of 0x1f", "highest of three classes")
    ok(ps("-DryRun", "-Classes", "0:0,1:0,2:0").startswith("skipped one core class"), "one class skipped")
    ok(ps("-DryRun", "-Classes", "0:1,1:0,2:0") == "skipped only one big core", "one big core skipped")
    ok(ps("-DryRun", "-Classes", "0:1,1:1,2:0,many") == "skipped more than 64 logical CPUs", "many groups skipped")
    ok(ps("-DryRun", "-Mode", "Restore", "-Classes", "0:1,1:1,2:0") == "restored 0x7 of 0x7", "restore mask")
    ok(ps("-ProcessId", "1", "-Mode", "Off") == "skipped off", "off does nothing")
    q = ps("-Query")
    ok(q.startswith("classes ") and ":" in q, "the PC's CPU sets read: %s" % q[:60])
    ok(ps("-ProcessId", "999999").startswith(("error", "skipped")), "a missing process is refused")
    hybrid = len({c.split(":")[1] for c in q[8:].split(",") if ":" in c}) > 1
    # A real split on a process of this test's own: a sleeping PowerShell.
    child = subprocess.Popen(["powershell.exe", "-NoProfile", "-Command", "Start-Sleep 60"])
    try:
        out = ps("-ProcessId", str(child.pid))
        if hybrid:
            ok(out.startswith("applied "), "applied on a hybrid CPU: %s" % out)
            mask = out.split()[1]
            seen = subprocess.run(["powershell.exe", "-NoProfile", "-Command",
                                   "'0x{0:x}' -f [int64](Get-Process -Id %d).ProcessorAffinity" % child.pid],
                                  capture_output=True, text=True).stdout.strip()
            ok(seen == mask, "Windows reports the mask (%s vs %s)" % (seen, mask))
            back = ps("-ProcessId", str(child.pid), "-Mode", "Restore")
            ok(back.startswith("restored "), "restored: %s" % back)
        else:
            ok(out.startswith("skipped"), "not hybrid: skipped (%s)" % out)
    finally:
        child.kill()
    rs = (REPO / "server" / "run-server.ps1").read_text(encoding="utf-8")
    ok('[string]$CoreSplit = "Auto"' in rs and "Set-ZenithCoreSplit -ProcessId $PID" in rs, "run-server.ps1 -CoreSplit Auto")
    fz = (REPO / "server" / "factorio-with-zenith.ps1").read_text(encoding="utf-8")
    ok("Set-ZenithCoreSplit -ProcessId $game.Id" in fz and "ZENITH_CORE_SPLIT" in fz, "factorio-with-zenith.ps1 splits")


def shell():
    sh = REPO / "server" / "run-headless.sh"
    text = sh.read_text(encoding="utf-8")
    ok("F3D_CORE_SPLIT" in text and "taskset -c" in text, "run-headless.sh taskset")
    bash = shutil.which("bash")
    if bash:
        r = subprocess.run([bash, "-n", str(sh)], capture_output=True, text=True)
        ok(r.returncode == 0, "run-headless.sh syntax: %s" % r.stderr)


if __name__ == "__main__":
    if os.name == "nt":
        windows()
    shell()
    print("test_core_split_ps: %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
    sys.exit(1 if fails else 0)
