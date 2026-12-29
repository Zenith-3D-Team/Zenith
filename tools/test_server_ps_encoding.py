"""The Windows launchers in server/ with folders whose names aren't English (Jörg, 工場): run-server.ps1's config.ini as
Factorio reads it (UTF-8, no byte order mark), and factorio-with-zenith.ps1 starting the Zenith that launch.json names.

No Factorio and no window: both are a small program made here (Windows' own C# compiler) that only leaves a note of its
arguments and waits. The scripts run from a copy in a temporary folder; the launch port is changed in it, so that a real
helper running on this PC isn't disturbed.
"""
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
FOLDER = "J\u00f6rg \u5de5\u5834"
STAND_IN = """
using System; using System.IO; using System.Text; using System.Threading;
class P { static void Main(string[] a) {
  string me = System.Reflection.Assembly.GetExecutingAssembly().Location;
  File.WriteAllText(me + ".ran", string.Join("\\n", a), new UTF8Encoding(false));
  Thread.Sleep(int.Parse(Environment.GetEnvironmentVariable("STAND_IN_MS") ?? "0"));
} }
"""
HIDDEN = 0x08000000  # CREATE_NO_WINDOW
fails = 0


def ok(cond, what):
    global fails
    if not cond:
        fails += 1
        print("FAIL:", ascii(what))  # (a console may not have the letters)


def free_port():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def ps(*args, **kw):
    return subprocess.Popen(["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", *args],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, creationflags=HIDDEN, **kw)


def ran(exe):
    note = Path(str(exe) + ".ran")
    return note.read_text(encoding="utf-8").split("\n") if note.exists() else None


def run_server(base, stand_in):
    server = base / "server"
    (base / "mod" / "factorio-3d-bridge").mkdir(parents=True)
    fac = base / "game" / "bin" / "x64" / "factorio.exe"
    fac.parent.mkdir(parents=True)
    (base / "game" / "data").mkdir()
    shutil.copy(stand_in, fac)
    save = base / "world.zip"
    save.write_bytes(b"x")
    p = ps("-File", str(server / "run-server.ps1"), "-Save", str(save), "-Factorio", str(fac), "-CoreSplit", "Off")
    out = p.communicate(timeout=60)[0].decode("utf-8", "replace")
    ini = server / "data" / "config.ini"
    raw = ini.read_bytes() if ini.exists() else b""
    ok(raw != b"" and not raw.startswith(b"\xef\xbb\xbf"), "config.ini has no byte order mark: %r %s" % (raw[:20], out[-400:]))
    lines = raw.decode("utf-8", "replace").splitlines()
    ok(lines == ["[path]", "read-data=%s" % (base / "game" / "data"), "write-data=%s" % (server / "data")], "config.ini names the folders: %r" % lines)


def with_zenith(base, stand_in):
    script = base / "server" / "factorio-with-zenith.ps1"
    port, udp = free_port(), free_port()
    text = script.read_bytes()
    ok(text.count(b"$LaunchPort = 34209") == 1, "the launch port is where this test looks for it")
    script.write_bytes(text.replace(b"$LaunchPort = 34209", b"$LaunchPort = %d" % port))
    game, zenith = base / "game.exe", base / "Zenith.exe"
    shutil.copy(stand_in, game)
    shutil.copy(stand_in, zenith)
    info = base / "appdata" / "Godot" / "app_userdata" / "Zenith" / "launch.json"
    info.parent.mkdir(parents=True)
    info.write_bytes(json.dumps({"exe": str(zenith), "args": ["--path=" + FOLDER], "dir": str(base), "pid": 0}, ensure_ascii=False).encode("utf-8"))
    env = dict(os.environ, APPDATA=str(base / "appdata"), ZENITH_CORE_SPLIT="off", STAND_IN_MS="12000")
    p = ps("-File", str(script), str(game), "--enable-lua-udp", str(udp), env=env)
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            until = time.time() + 40
            while time.time() < until and ran(zenith) is None and p.poll() is None:
                try:
                    s.sendto(b'{"t":"launch"}', ("127.0.0.1", port))
                except OSError:
                    pass  # (nobody listens yet)
                time.sleep(0.5)
        got = ran(zenith)
        ok(got is not None and "--path=" + FOLDER in got and "--from-factorio" in got, "Ctrl+F9 starts the Zenith in %s: %r" % (base, got))
    finally:
        try:
            p.communicate(timeout=60)  # (it ends with its game)
        except subprocess.TimeoutExpired:
            p.kill()


def main():
    if os.name != "nt":
        print("test_server_ps_encoding: Windows only, nothing to do")
        return
    root = Path(tempfile.mkdtemp(prefix="zenith-ps-")).resolve()
    try:
        source = root / "p.cs"
        source.write_text(STAND_IN, encoding="utf-8")
        stand_in = root / "p.exe"
        csc = Path(os.environ["WINDIR"]) / "Microsoft.NET" / "Framework64" / "v4.0.30319" / "csc.exe"
        if not csc.exists():
            print("test_server_ps_encoding: NOT RUN, no C# compiler here")
            return
        r = subprocess.run([str(csc), "/nologo", "/target:winexe", "/out:%s" % stand_in, str(source)], capture_output=True, creationflags=HIDDEN)
        ok(r.returncode == 0, "the stand-in program is made: %r" % r.stdout[-300:])
        for name, test in (("a", run_server), ("b", with_zenith)):
            base = root / name / FOLDER
            (base / "server").mkdir(parents=True)
            for script in ("run-server.ps1", "factorio-with-zenith.ps1", "core_split.ps1", "server-settings.json"):
                shutil.copy(REPO / "server" / script, base / "server" / script)
            test(base, stand_in)
    finally:
        link = root / "a" / FOLDER / "server" / "data" / "mods" / "factorio-3d-bridge"
        if link.exists():
            os.rmdir(link)  # (a junction: only the link goes)
        time.sleep(0.5)
        shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    main()
    print("test_server_ps_encoding: %d failed" % fails)
    sys.exit(1 if fails else 0)
