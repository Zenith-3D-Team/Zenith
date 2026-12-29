"""The client's "[quit] <reason>; uptime N s; game joined: yes|no" line, through each quit path that can run headless
(client/tests/quit_trace_case.tscn starts one path per run). Needs Godot (GODOT, PATH or check.py's search); skipped without it.
Run: python tools/test_quit_trace.py
"""
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import check  # noqa: E402

CASES = {
    "note": r"test note",
    "unrecorded": r"tree left with no recorded reason",
    "boot-close": r"window close request on the boot screen",
    "boot-cancel": r"boot screen Cancel",
    "menu-close": r"window close request \(WM_CLOSE_REQUEST",
}
LINE = r"\[quit\] (?P<why>.*); uptime \d+\.\d s; game joined: (yes|no)"


def run_case(godot: str, name: str, tmp: pathlib.Path) -> str:
    cmd = [godot, "--headless", "--audio-driver", "Dummy", "--path", str(ROOT / "client"), "--log-file",
           str(tmp / ("godot-%s.log" % name)), "res://tests/quit_trace_case.tscn", "--", name]
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, text=True,
                         encoding="utf-8", errors="replace")
    try:
        out, _ = p.communicate(timeout=90)  # headless the renderer-thread wait of a menu quit never ends: the exit guard's 8 s
    except subprocess.TimeoutExpired:
        p.kill()
        out, _ = p.communicate()
    return out


def killed(godot: str, tmp: pathlib.Path) -> tuple[bool, str]:
    """The line is in the log of a client ended by force right after it. A download keeps what print() writes in memory
    (flush_stdout_on_print is on in debug builds only), so that is switched off here."""
    user = tmp / "Godot" / "app_userdata" / "Zenith"
    for folder in (user, tmp / "godot" / "app_userdata" / "Zenith", tmp / "Library" / "Application Support" / "Godot" / "app_userdata" / "Zenith"):
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "engine.cfg").write_text("[application]\n\nrun/flush_stdout_on_print=false\nrun/flush_stdout_on_print.debug=false\n", encoding="utf-8")
    log = tmp / "killed.log"
    subprocess.run([godot, "--headless", "--audio-driver", "Dummy", "--path", str(ROOT / "client"), "--log-file", str(log),
                    "res://tests/quit_trace_case.tscn", "--", "killed"], stdin=subprocess.DEVNULL, capture_output=True, timeout=90,
                   env={**os.environ, "APPDATA": str(tmp), "XDG_DATA_HOME": str(tmp), "HOME": str(tmp)})
    text = log.read_text(encoding="utf-8", errors="replace") if log.is_file() else ""
    return re.search(r"^" + LINE, text, re.M) is not None, text


def main() -> int:
    godot = check.godot_path()
    if not godot:
        print("skip: no Godot found")
        return 0
    failures = []
    tmp = pathlib.Path(tempfile.mkdtemp())
    for name, why in CASES.items():
        out = run_case(godot, name, tmp)
        lines = [m for m in re.finditer(LINE, out)]
        ok = len(lines) == 1 and re.search(why, lines[0].group("why")) is not None
        print(("ok   " if ok else "FAIL ") + "quit path %s: one [quit] line with its reason" % name)
        if not ok:
            failures.append(name)
            print(out[-600:])
    ok, text = killed(godot, tmp)
    print(("ok   " if ok else "FAIL ") + "ended by force right after it: the [quit] line is in the log")
    if not ok:
        failures.append("killed")
        print(text[-600:])
    print("all passed" if not failures else "%d failed: %s" % (len(failures), ", ".join(failures)))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
