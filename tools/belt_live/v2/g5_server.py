#!/usr/bin/env python3
"""Isolated Space Age scratch Factorio 2.1 server helper for Belt v2 G5 experiments.

Uses ports 38140 (game) and 38141 (RCON) by default and stores temporary server
state under art-src/belt-v2/G5/scratch-data (resolved via git common dir when
running inside a worktree). Never touches %APPDATA%\\Factorio or owner saves.
"""
from __future__ import annotations

import json
import os
import pathlib
import shutil
import subprocess
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parent.parent.parent
TOOLS = REPO / "tools"
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

import factorio_install  # noqa: E402
import rcon  # noqa: E402
import safe_delete  # noqa: E402
import scratch_server  # noqa: E402

MOD_DIR = HERE / "mod" / "belt-g5"
DEFAULT_GAME_PORT = 38140
DEFAULT_RCON_PORT = 38141

SERVER_SETTINGS = {
    "name": "belt-g5",
    "description": "scratch G5 Space Age probe",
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
        {"name": "space-age", "enabled": True},
        {"name": "belt-g5", "enabled": True},
    ]
}


def default_data_dir() -> pathlib.Path:
    """Resolve git-ignored scratch-data directory in the main repo root."""
    try:
        out = subprocess.check_output(
            ["git", "rev-parse", "--git-common-dir"],
            cwd=str(REPO),
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        common = pathlib.Path(out)
        if not common.is_absolute():
            common = (REPO / common).resolve()
        root = common.parent if common.name == ".git" else REPO
    except Exception:
        root = REPO
    return root / "art-src" / "belt-v2" / "G5" / "scratch-data"


def one_line(lua: str) -> str:
    return " ".join(l.strip() for l in lua.splitlines() if l.strip() and not l.strip().startswith("--"))


class G5Server:
    """Context-managed headless Factorio 2.1 Space Age scratch server."""

    def __init__(
        self,
        data_dir: pathlib.Path | None = None,
        game_port: int = DEFAULT_GAME_PORT,
        rcon_port: int = DEFAULT_RCON_PORT,
        fresh: bool = True,
        keep_data: bool = False,
    ) -> None:
        self.data_dir = pathlib.Path(data_dir) if data_dir else default_data_dir()
        self.game_port = int(game_port)
        self.rcon_port = int(rcon_port)
        if not (38140 <= self.game_port <= 38149 and 38140 <= self.rcon_port <= 38149):
            raise ValueError("G5 ports must stay within 38140-38149")
        self.fresh = fresh
        self.keep_data = keep_data
        self.password = scratch_server._random_password()
        self.proc: subprocess.Popen[bytes] | None = None
        self.exe = pathlib.Path(factorio_install.exe())
        if not self.exe.is_file():
            raise FileNotFoundError(f"Factorio binary not found: {self.exe}")

    def prepare(self) -> pathlib.Path:
        if self.fresh and self.data_dir.exists():
            safe_delete.remove_tree(self.data_dir)
        mods_dir = self.data_dir / "mods"
        saves_dir = self.data_dir / "saves"
        mods_dir.mkdir(parents=True, exist_ok=True)
        saves_dir.mkdir(parents=True, exist_ok=True)

        read_data = (self.exe.parent.parent.parent / "data").resolve()
        cfg = self.data_dir / "config.ini"
        cfg.write_text(f"[path]\nread-data={read_data}\nwrite-data={self.data_dir}\n", encoding="ascii")

        (mods_dir / "mod-list.json").write_text(json.dumps(MOD_LIST, indent=2), encoding="utf-8")
        scratch_server.link_mod(mods_dir / "belt-g5", MOD_DIR)

        settings = self.data_dir / "server-settings.json"
        settings.write_text(json.dumps(SERVER_SETTINGS, indent=2), encoding="utf-8")

        save_path = saves_dir / "g5.zip"
        if not save_path.is_file():
            res = subprocess.run(
                [
                    str(self.exe),
                    "--config", str(cfg),
                    "--mod-directory", str(mods_dir),
                    "--create", str(save_path),
                    "--map-gen-seed", "424242",
                ],
                capture_output=True,
                text=True,
            )
            if res.returncode != 0:
                raise RuntimeError(f"--create failed ({res.returncode}): {res.stderr}\n{res.stdout}")
        return save_path

    def start(self, timeout: float = 90.0) -> None:
        save_path = self.prepare()
        cfg = self.data_dir / "config.ini"
        mods_dir = self.data_dir / "mods"
        settings = self.data_dir / "server-settings.json"
        log_path = self.data_dir / "stdout.log"

        flags = 0
        if os.name == "nt":
            flags = subprocess.CREATE_NO_WINDOW | subprocess.CREATE_NEW_PROCESS_GROUP

        with log_path.open("wb") as logf:
            self.proc = subprocess.Popen(
                [
                    str(self.exe),
                    "--config", str(cfg),
                    "--mod-directory", str(mods_dir),
                    "--start-server", str(save_path),
                    "--port", str(self.game_port),
                    "--bind", "127.0.0.1",
                    "--rcon-bind", f"127.0.0.1:{self.rcon_port}",
                    "--rcon-password", self.password,
                    "--server-settings", str(settings),
                ],
                stdout=logf,
                stderr=subprocess.STDOUT,
                stdin=subprocess.DEVNULL,
                creationflags=flags,
            )

        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                tail = log_path.read_text(encoding="utf-8", errors="replace")[-2000:]
                raise RuntimeError(f"Factorio exited early ({self.proc.returncode}):\n{tail}")
            try:
                out = rcon.run("/sc rcon.print(1)", host="127.0.0.1", port=self.rcon_port,
                               password=self.password, timeout=2.0)
                if "1" in out:
                    return
            except (OSError, ConnectionError):
                time.sleep(0.4)
        self.stop()
        raise TimeoutError(f"G5Server RCON on 127.0.0.1:{self.rcon_port} timed out")

    def cmd(self, command: str, timeout: float = 30.0) -> str:
        return rcon.run(command, host="127.0.0.1", port=self.rcon_port,
                        password=self.password, timeout=timeout)

    def lua(self, code: str, timeout: float = 60.0) -> str:
        code = one_line(code)
        if "]==]" in code:
            raise ValueError("snippet contains ]==]")
        if len(code) < 3000:
            out = self.cmd("/sc __belt-g5__ RUN([==[" + code + "]==])", timeout=timeout)
        else:
            for i in range(0, len(code), 3000):
                self.cmd("/sc __belt-g5__ CHUNKS[#CHUNKS+1] = [==[" + code[i:i+3000] + "]==]", timeout=timeout)
            out = self.cmd("/sc __belt-g5__ RUN_CHUNKS()", timeout=timeout)
        out = out.strip()
        if out.startswith("ERR") or "Cannot execute command" in out:
            raise RuntimeError(out)
        return out

    def lua_json(self, code: str, timeout: float = 60.0):
        return json.loads(self.lua(code, timeout=timeout))

    def record(self, file_name: str, ticks: int, surface_name: str, area: list,
               speed: float = 30.0, opts: dict | None = None) -> list[dict]:
        opts_lua = "nil" if not opts else f"helpers.json_to_table([=[{json.dumps(opts)}]=])"
        area_lua = f"{{{{{area[0][0]}, {area[0][1]}}}, {{{area[1][0]}, {area[1][1]}}}}}"
        self.lua("game.speed = 1")
        self.lua(f'return start_record("{file_name}", {ticks}, "{surface_name}", {area_lua}, {opts_lua})')
        self.lua(f"game.speed = {speed}")
        so = self.data_dir / "script-output"
        done = so / (file_name + ".done")
        deadline = time.monotonic() + max(60.0, ticks / 60.0 * 4 + 30.0)
        while not done.exists():
            if self.proc and self.proc.poll() is not None:
                raise RuntimeError("Factorio exited during recording")
            if time.monotonic() > deadline:
                raise TimeoutError(f"Recording {file_name} timed out")
            time.sleep(0.15)
        self.lua("game.speed = 1")
        time.sleep(0.1)
        rows = []
        rec_path = so / file_name
        with rec_path.open("r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if line:
                    rows.append(json.loads(line))
        done.unlink(missing_ok=True)
        rec_path.unlink(missing_ok=True)
        return rows

    def stop(self, timeout: float = 10.0) -> None:
        proc = self.proc
        if proc is None:
            return
        if proc.poll() is None:
            try:
                self.cmd("/quit", timeout=3.0)
                proc.wait(timeout=timeout)
            except Exception:
                proc.terminate()
                try:
                    proc.wait(timeout=5.0)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=5.0)
        self.proc = None

    def cleanup(self) -> None:
        self.stop()
        if not self.keep_data and self.data_dir.exists():
            safe_delete.remove_tree(self.data_dir)

    def __enter__(self) -> G5Server:
        self.start()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.cleanup()
