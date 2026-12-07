#!/usr/bin/env python3
"""G6 census and output-priority splitter monitor on a scratch copy of Zenith Test Nauvis.

Runs a headless scratch Factorio 2.1 server on ports 38150-38159 using
art-src/belt-v2/G6/ (never touching server/saves/ in place).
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
REPO = HERE.parents[2]
sys.path.insert(0, str(REPO / "tools"))


def main_checkout() -> pathlib.Path:
    try:
        common = subprocess.run(
            ["git", "-C", str(REPO), "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True,
            text=True,
        ).stdout.strip()
        return pathlib.Path(common).parent if common else REPO
    except OSError:
        return REPO


MAIN_REPO = main_checkout()

import factorio_install  # noqa: E402
import rcon  # noqa: E402
import safe_delete  # noqa: E402
import scratch_server  # noqa: E402

WORK_DIR = MAIN_REPO / "art-src" / "belt-v2" / "G6"
DATA_DIR = WORK_DIR / "scratch-data"
SAVE_SRC = MAIN_REPO / "server" / "saves" / "Zenith Test Nauvis.zip"
SAVE_COPY = WORK_DIR / "Zenith Test Nauvis.zip"
MOD_SRC = HERE / "mod" / "belt-g6-census"

GAME_PORT = 38150
RCON_PORT = 38151

SERVER_SETTINGS = {
    "name": "g6-census-scratch",
    "description": "scratch census",
    "tags": [],
    "max_players": 0,
    "visibility": {"public": False, "lan": False},
    "username": "",
    "password": "",
    "token": "",
    "game_password": "",
    "require_user_verification": False,
    "allow_commands": "admins-only",
    "autosave_interval": 100000,
    "autosave_slots": 1,
    "afk_autokick_interval": 0,
    "auto_pause": False,
    "auto_pause_when_players_connect": False,
    "only_admins_can_pause_the_game": True,
    "autosave_only_on_server": True,
    "non_blocking_saving": False,
}

MOD_LIST = {
    "mods": [
        {"name": "base", "enabled": True},
        {"name": "elevated-rails", "enabled": True},
        {"name": "quality", "enabled": True},
        {"name": "recycler", "enabled": True},
        {"name": "space-age", "enabled": True},
        {"name": "belt-g6-census", "enabled": True},
    ]
}


class G6Server:
    """Context-managed scratch Factorio server for G6."""

    def __init__(self, reset_data: bool = False) -> None:
        self.exe = pathlib.Path(factorio_install.exe())
        self.pw = scratch_server._random_password()
        self.proc: subprocess.Popen[bytes] | None = None
        self.reset_data = reset_data

    def prepare(self) -> None:
        WORK_DIR.mkdir(parents=True, exist_ok=True)
        if not SAVE_COPY.is_file():
            if not SAVE_SRC.is_file():
                raise FileNotFoundError(f"Source save not found: {SAVE_SRC}")
            shutil.copy2(SAVE_SRC, SAVE_COPY)
        if self.reset_data and DATA_DIR.exists():
            safe_delete.remove_tree(DATA_DIR)
        mods_dir = DATA_DIR / "mods"
        saves_dir = DATA_DIR / "saves"
        mods_dir.mkdir(parents=True, exist_ok=True)
        saves_dir.mkdir(parents=True, exist_ok=True)

        read_data = (self.exe.parent.parent.parent / "data").resolve()
        (DATA_DIR / "config.ini").write_text(
            f"[path]\nread-data={read_data}\nwrite-data={DATA_DIR}\n",
            encoding="ascii",
        )
        (mods_dir / "mod-list.json").write_text(
            json.dumps(MOD_LIST, indent=2),
            encoding="utf-8",
        )
        scratch_server.link_mod(mods_dir / "belt-g6-census", MOD_SRC)
        (DATA_DIR / "server-settings.json").write_text(
            json.dumps(SERVER_SETTINGS, indent=2),
            encoding="utf-8",
        )

    def start(self, timeout: float = 120.0) -> None:
        self.prepare()
        cmd = [
            str(self.exe),
            "--config", str(DATA_DIR / "config.ini"),
            "--mod-directory", str(DATA_DIR / "mods"),
            "--start-server", str(SAVE_COPY),
            "--port", str(GAME_PORT),
            "--bind", "127.0.0.1",
            "--rcon-bind", f"127.0.0.1:{RCON_PORT}",
            "--rcon-password", self.pw,
            "--server-settings", str(DATA_DIR / "server-settings.json"),
        ]
        log_path = DATA_DIR / "stdout.log"
        flags = 0
        if os.name == "nt":
            flags = subprocess.CREATE_NO_WINDOW | subprocess.CREATE_NEW_PROCESS_GROUP
        with log_path.open("wb") as logf:
            self.proc = subprocess.Popen(
                cmd,
                stdout=logf,
                stderr=subprocess.STDOUT,
                stdin=subprocess.DEVNULL,
                creationflags=flags,
            )
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                tail = log_path.read_text(errors="replace")[-2000:]
                raise RuntimeError(f"Factorio exited early ({self.proc.returncode}):\n{tail}")
            try:
                with socket.create_connection(("127.0.0.1", RCON_PORT), timeout=0.5):
                    pass
                out = self.rcon("/sc rcon.print(1)", timeout=5.0)
                if "1" in out:
                    return
            except (OSError, ConnectionError):
                time.sleep(0.5)
        self.stop()
        raise TimeoutError("Timed out waiting for RCON")

    def rcon(self, cmd: str, timeout: float = 30.0) -> str:
        return rcon.run(cmd, host="127.0.0.1", port=RCON_PORT, password=self.pw, timeout=timeout)

    def lua(self, expr: str, timeout: float = 60.0) -> str:
        return self.rcon(f"/sc rcon.print(helpers.table_to_json({expr}))", timeout=timeout).strip()

    def stop(self) -> None:
        proc = self.proc
        if proc is None:
            return
        if proc.poll() is None:
            try:
                self.rcon("/quit", timeout=5.0)
                proc.wait(timeout=15.0)
            except Exception:
                proc.terminate()
                try:
                    proc.wait(timeout=5.0)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=5.0)
        self.proc = None

    def __enter__(self) -> G6Server:
        self.start()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.stop()


def run_monitor(srv: G6Server, ticks: int, speed: float, out_file: str) -> None:
    # Collect all output-priority splitters on nauvis (both unfiltered and filtered)
    units_json = srv.lua(
        "(function() local s=game.get_surface('nauvis') local u={} "
        "for _,e in ipairs(s.find_entities_filtered{type='splitter'}) do "
        "if e.splitter_output_priority ~= 'none' then u[#u+1]=e.unit_number end end "
        "table.sort(u) return u end)()"
    )
    units = json.loads(units_json)
    print(f"Found {len(units)} output-priority splitters on nauvis; running {ticks} ticks at game.speed={speed}...")
    lua_units = "{" + ",".join(str(u) for u in units) + "}"
    start_res = srv.lua(f"remote.call('g6', 'start_op_monitor', 'nauvis', {lua_units}, {ticks}, '{out_file}')")
    print("Started:", start_res)
    srv.rcon(f"/sc game.speed = {speed}")
    t0 = time.monotonic()
    while True:
        time.sleep(2.0)
        st = json.loads(srv.lua("remote.call('g6', 'op_status')"))
        elapsed = time.monotonic() - t0
        tr = st.get("ticks_run", 0)
        ups = tr / elapsed if elapsed > 0 else 0
        print(f"  ticks_run={tr}/{ticks} ({elapsed:.1f}s, ~{ups:.0f} UPS) done={st.get('done')}")
        if st.get("done"):
            break


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("action", choices=("probe", "dump", "monitor", "all"))
    ap.add_argument("--ticks", type=int, default=36000)
    ap.add_argument("--speed", type=float, default=64.0)
    args = ap.parse_args()
    with G6Server() as srv:
        if args.action == "probe":
            res = srv.lua("remote.call('g6', 'probe', 'nauvis')")
            print(res)
        elif args.action == "dump":
            res = srv.lua("remote.call('g6', 'dump', 'nauvis', 'g6_census.json')", timeout=120.0)
            print(res)
        elif args.action == "monitor":
            run_monitor(srv, args.ticks, args.speed, "g6_op_splitters.json")
        elif args.action == "all":
            res = srv.lua("remote.call('g6', 'dump', 'nauvis', 'g6_census.json')", timeout=120.0)
            print("Dump:", res)
            run_monitor(srv, args.ticks, args.speed, "g6_op_splitters.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
