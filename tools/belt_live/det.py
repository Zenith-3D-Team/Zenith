#!/usr/bin/env python3
"""Belt determinism probe: a scratch headless Factorio 2.1 server with the measurement mod
(tools/belt_live/mod/belt-det), driven over RCON. Measurement only; nothing of a release uses it.

    python tools/belt_live/det.py start            a fresh small map, its own data folder (art-src/belt-det/data),
                                                   ports 36607 (game) / 36608 (RCON), bound to 127.0.0.1
    python tools/belt_live/det.py lua "<code>"     run Lua in the mod's state with its helpers (control.lua)
    python tools/belt_live/det.py scene <file.lua> --ticks N --out rec.jsonl [--speed 40] [--warm N]
                                                   wipe the test surface, build the scene, let it run --warm ticks,
                                                   record every lane every tick for N ticks
    python tools/belt_live/det.py save <copy.zip>  /server-save, then copy the save
    python tools/belt_live/det.py stop

A recording is JSON lines: {"kind":"meta","lanes":[...]} (as tools/belt_sim/record.py's lanes), one
[tick, lane, uid, pos, count, name id, ...] row a tick (lane is 1-based into lanes, pos in 1/256), then
{"kind":"end","names":[...],"marks":[[tick, text], ...]}. Read with det.load(path).

Never the owner's saves or server: its own config, mods folder and save; Python 3.9+ standard library.
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import shutil
import socket
import subprocess
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import rcon  # noqa: E402
import factorio_install  # noqa: E402
import scratch_server  # noqa: E402

BASE = ROOT / "art-src" / "belt-det"
DATA = BASE / "data"
STATE = BASE / "server.json"
MOD = HERE / "mod" / "belt-det"
GAME_PORT, RCON_PORT = 36607, 36608
# (Set to a UDP port: the bridge mod is loaded too and listens there, for a stand-in client; hand.py stream.)
BRIDGE_UDP = None
SETTINGS = {
    "name": "belt-det", "description": "scratch", "tags": [], "max_players": 0,
    "visibility": {"public": False, "lan": False}, "username": "", "password": "", "token": "",
    "game_password": "", "require_user_verification": False, "allow_commands": "admins-only",
    "autosave_interval": 100000, "autosave_slots": 1, "afk_autokick_interval": 0, "auto_pause": False,
    "auto_pause_when_players_connect": False, "only_admins_can_pause_the_game": True,
    "autosave_only_on_server": True, "non_blocking_saving": False,
}


# Helpers (re)defined in the mod's state before every scene, so that a server started with an older
# control.lua has them too: feeds seeded by their key, schedules counted from the tick they were made.
HELPERS = r"""
rnd = function(key, n)
  local v = D.vars
  local x = v[key]
  if not x then
    x = 12345
    for i = 1, #key do x = (x * 31 + string.byte(key, i)) % 2147483648 end
  end
  x = (x * 1103515245 + 12345) % 2147483648
  v[key] = x
  return math.floor(x / 65536) % n
end
every = function(n, code, from, to, phase)
  table.insert(D.sched, {every = n, phase = phase or game.tick, from = from or 0, to = to or 4000000000, code = code})
end
return "ok"
"""


def one_line(lua: str) -> str:
    return " ".join(l.strip() for l in lua.splitlines() if l.strip() and not l.strip().startswith("--"))


class Server:
    def __init__(self):
        self.state = json.loads(STATE.read_text()) if STATE.is_file() else None

    # ------------------------------------------------------------ process
    def start(self, save: str | None = None, fresh: bool = False):
        if self.alive():
            return
        exe = pathlib.Path(factorio_install.exe())
        (DATA / "mods").mkdir(parents=True, exist_ok=True)
        (DATA / "saves").mkdir(parents=True, exist_ok=True)
        cfg = DATA / "config.ini"
        cfg.write_text("[path]\nread-data=%s\nwrite-data=%s\n" % ((exe.parent.parent.parent / "data").resolve(), DATA), encoding="ascii")
        link = DATA / "mods" / "belt-det"
        if not link.exists():
            scratch_server.link_mod(link, MOD)
        bridge = DATA / "mods" / "factorio-3d-bridge"
        if BRIDGE_UDP and not bridge.exists():
            scratch_server.link_mod(bridge, ROOT / "mod" / "factorio-3d-bridge")
        settings = DATA / "server-settings.json"
        settings.write_text(json.dumps(SETTINGS, indent=1))
        save_path = pathlib.Path(save) if save else DATA / "saves" / "det.zip"
        if fresh and not save and save_path.is_file():
            save_path.unlink()
        if not save_path.is_file():
            subprocess.run([str(exe), "--config", str(cfg), "--mod-directory", str(DATA / "mods"), "--create", str(save_path)],
                           check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        pw = scratch_server._random_password()
        log = open(DATA / "stdout.log", "wb")
        flags = 0
        if os.name == "nt":
            flags = subprocess.CREATE_NO_WINDOW | subprocess.CREATE_NEW_PROCESS_GROUP
        proc = subprocess.Popen([str(exe), "--config", str(cfg), "--mod-directory", str(DATA / "mods"),
                                 "--start-server", str(save_path), "--port", str(GAME_PORT), "--bind", "127.0.0.1",
                                 "--rcon-bind", "127.0.0.1:%d" % RCON_PORT, "--rcon-password", pw,
                                 "--server-settings", str(settings)]
                                + (["--enable-lua-udp", str(BRIDGE_UDP)] if BRIDGE_UDP else []),
                                stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, creationflags=flags)
        log.close()
        self.state = {"pid": proc.pid, "password": pw, "save": str(save_path)}
        BASE.mkdir(parents=True, exist_ok=True)
        STATE.write_text(json.dumps(self.state))
        deadline = time.time() + 120
        while time.time() < deadline:
            if proc.poll() is not None:
                raise SystemExit("the server ended: see %s" % (DATA / "stdout.log"))
            try:
                if "1" in self.cmd("/sc rcon.print(1)", timeout=2):
                    return
            except (OSError, ConnectionError):
                time.sleep(0.5)
        raise SystemExit("no RCON from the server")

    def alive(self) -> bool:
        if not self.state:
            return False
        try:
            return "1" in self.cmd("/sc rcon.print(1)", timeout=2)
        except (OSError, ConnectionError):
            return False

    def stop(self):
        if not self.state:
            return
        pid = self.state["pid"]
        try:
            self.cmd("/quit", timeout=5)
        except (OSError, ConnectionError):
            pass
        for _ in range(60):
            if not _pid_alive(pid):
                break
            time.sleep(0.5)
        else:
            if os.name == "nt":
                subprocess.run(["taskkill", "/PID", str(pid), "/F"], capture_output=True)
        STATE.unlink(missing_ok=True)
        self.state = None

    # ------------------------------------------------------------ commands
    def cmd(self, command: str, timeout: float = 30.0) -> str:
        return rcon.run(command, port=RCON_PORT, password=self.state["password"], timeout=timeout)

    def lua(self, code: str, timeout: float = 60.0) -> str:
        code = one_line(code)
        if "]==]" in code:
            raise ValueError("the snippet holds ]==]")
        if len(code) < 3000:
            out = self.cmd("/sc __belt-det__ RUN([==[" + code + "]==])", timeout=timeout)
        else:
            for i in range(0, len(code), 3000):
                self.cmd("/sc __belt-det__ CHUNKS[#CHUNKS + 1] = [==[" + code[i:i + 3000] + "]==]", timeout=timeout)
            out = self.cmd("/sc __belt-det__ RUN_CHUNKS()", timeout=timeout)
        out = out.strip()
        if out.startswith("ERR") or "Cannot execute command" in out:
            raise RuntimeError(out)
        return out

    def tick(self) -> int:
        return int(self.lua("return game.tick"))

    def wait_tick(self, t: int):
        while self.tick() < t:
            time.sleep(0.05)

    def scene(self, scene: str, ticks: int, out: str | os.PathLike, speed: float = 40, warm: int = 0, pre: str = "",
              area: str = "nil", reset: bool = True) -> pathlib.Path:
        """Builds a scene (Lua text) and records it; returns the recording's path."""
        self.lua("game.speed = 1")
        if reset:
            self.lua("surface(true)")
        self.lua(HELPERS)
        if pre:
            self.lua(pre)
        if scene:
            self.lua(scene)
        return self.record(ticks, out, speed=speed, warm=warm, area=area)

    def record(self, ticks: int, out: str | os.PathLike, speed: float = 40, warm: int = 0, area: str = "nil") -> pathlib.Path:
        name = "det_%d.jsonl" % int(time.time() * 1000)
        so = DATA / "script-output"
        if warm:
            self.lua("game.speed = %g" % speed)
            self.wait_tick(self.tick() + warm)
            self.lua("game.speed = 1")
        self.lua('return record("%s", %d, %s)' % (name, ticks, area))
        self.lua("game.speed = %g" % speed)
        done = so / (name + ".done")
        deadline = time.time() + ticks / 60.0 * 3 + 120
        while not done.exists():
            if time.time() > deadline:
                raise SystemExit("no recording from the game")
            time.sleep(0.2)
        self.lua("game.speed = 1")
        time.sleep(0.2)
        out = pathlib.Path(out)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.unlink(missing_ok=True)
        shutil.move(str(so / name), str(out))
        done.unlink()
        return out

    def save(self, copy_to: str | os.PathLike) -> pathlib.Path:
        """Saves the game where it stands (paused meanwhile) and copies the save."""
        self.lua("game.tick_paused = true")
        src = pathlib.Path(self.state["save"])
        before = src.stat().st_mtime if src.exists() else 0
        self.cmd("/server-save", timeout=60)
        for _ in range(300):
            if src.exists() and src.stat().st_mtime != before:
                break
            time.sleep(0.1)
        time.sleep(1.0)
        copy_to = pathlib.Path(copy_to)
        copy_to.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, copy_to)
        self.lua("game.tick_paused = false")
        return copy_to


def _pid_alive(pid: int) -> bool:
    if os.name == "nt":
        out = subprocess.run(["tasklist", "/FI", "PID eq %d" % pid, "/NH"], capture_output=True, text=True).stdout
        return str(pid) in out
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


# ---------------------------------------------------------------- recordings
class Rec:
    """A recording: lanes (meta rows), names, marks, and per tick {lane: [(uid, pos, count, name id), ...]}
    sorted front first (smallest pos)."""

    def __init__(self, path):
        self.ticks: list[int] = []
        self.rows: list[dict[int, list[tuple[int, int, int, int]]]] = []
        self.names: list[str] = []
        self.marks: list = []
        with open(path, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                if line[0] == "{":
                    o = json.loads(line)
                    if o["kind"] == "meta":
                        self.lanes = o["lanes"]
                        self.t0 = o["tick"]
                    else:
                        self.names = o["names"]
                        self.marks = o.get("marks") or []
                        if isinstance(self.marks, dict):
                            self.marks = []
                    continue
                r = json.loads(line)
                d: dict[int, list] = {}
                for i in range(1, len(r), 5):
                    d.setdefault(r[i], []).append((r[i + 1], r[i + 2], r[i + 3], r[i + 4]))
                for v in d.values():
                    v.sort(key=lambda it: it[1])
                self.ticks.append(r[0])
                self.rows.append(d)
        # lane lookup: (unit, line index) -> lane number (1-based)
        self.lane_of = {(m[0], m[5]): j + 1 for j, m in enumerate(self.lanes)}

    def to_sim(self, out, first=0, count=None):
        """Writes the recording (or `count` ticks of it from tick index `first`) as tools/belt_sim/record.py's JSON
        (for tools/belt_sim/sim.py and client/tests/belt_sim_replay.gd)."""
        ticks = []
        last = len(self.ticks) if count is None else first + count
        for t, d in list(zip(self.ticks, self.rows))[first:last]:
            row = [t]
            for j in sorted(d):
                for uid, pos, cnt, nid in d[j]:
                    row += [j, uid, pos, cnt, nid]
            ticks.append(row)
        pathlib.Path(out).write_text(json.dumps({"sample": "tick", "lanes": self.lanes, "ticks": ticks,
                                                 "names": self.names, "rows": len(ticks)}, separators=(",", ":")))


def load(path) -> Rec:
    return Rec(path)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("start")
    p.add_argument("--save", default=None)
    p.add_argument("--fresh", action="store_true")
    sub.add_parser("stop")
    p = sub.add_parser("lua")
    p.add_argument("code")
    p = sub.add_parser("scene")
    p.add_argument("file")
    p.add_argument("--ticks", type=int, default=600)
    p.add_argument("--out", required=True)
    p.add_argument("--speed", type=float, default=40)
    p.add_argument("--warm", type=int, default=0)
    p = sub.add_parser("save")
    p.add_argument("copy")
    a = ap.parse_args()
    s = Server()
    if a.cmd == "start":
        s.start(save=a.save, fresh=a.fresh)
        print("server up: RCON 127.0.0.1:%d, data %s" % (RCON_PORT, DATA))
    elif a.cmd == "stop":
        s.stop()
    elif a.cmd == "lua":
        code = pathlib.Path(a.code).read_text() if os.path.isfile(a.code) else a.code
        print(s.lua(code))
    elif a.cmd == "scene":
        out = s.scene(pathlib.Path(a.file).read_text(), a.ticks, a.out, speed=a.speed, warm=a.warm)
        print("wrote", out)
    elif a.cmd == "save":
        print("saved", s.save(a.copy))


if __name__ == "__main__":
    main()
