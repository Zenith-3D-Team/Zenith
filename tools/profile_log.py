#!/usr/bin/env python3
"""Logs the bridge's per-module cost and the game's UPS every 10 s until stopped (or --minutes).

    python3 tools/profile_log.py out.jsonl [--port 34198] [--minutes 10]

Each line: {"unix": wall-clock time, "tick": game.tick, "ups": ticks per real second since the line
before, "modules": {name: ms per tick over the last 10 s}, "total": their sum}. Turns /f3d-profile
on at the start and off at the end. Match it to a client probe's windows by "unix".
A game too busy to answer (it loads, or a client joins) is asked again; the next line's "ups" then
covers the whole gap. Ends by itself after GIVE_UP seconds without an answer.
"""

import argparse
import json
import pathlib
import re
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import rcon  # noqa: E402

GIVE_UP = 300.0
LINE = re.compile(r"\[Zenith\] (\w+): Duration: ([0-9.]+)ms per tick")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("out")
    parser.add_argument("--port", type=int, default=rcon.PORT)
    parser.add_argument("--password-file", default=str(rcon.DEFAULT_PASSWORD_FILE))
    parser.add_argument("--minutes", type=float, default=60.0)
    args = parser.parse_args(argv)
    password = pathlib.Path(args.password_file).read_text().strip()

    heard = time.time()  # the last answer

    def cmd(c):
        """The game's answer, or None when it gave none in time."""
        nonlocal heard
        try:
            reply = rcon.run(c, port=args.port, password=password)
        except OSError as e:  # (a timeout, or a connection refused or closed)
            if isinstance(e, PermissionError):
                raise
            print("no answer to %s: %s" % (c.split()[0], e), file=sys.stderr, flush=True)
            if time.time() - heard > GIVE_UP:
                sys.exit("no answer for %d s: ending" % GIVE_UP)
            time.sleep(1.0)
            return None
        heard = time.time()
        return reply

    while cmd("/sc rcon.print(1)") is None:
        pass
    while True:  # (it turns the profile on or off: asked until an answer says on)
        said = cmd("/f3d-profile")
        if said is not None and "off" not in said:
            break
    end = time.time() + args.minutes * 60.0
    last = None
    try:
        while time.time() < end:
            time.sleep(10.0)
            said = cmd("/sc rcon.print(game.tick)")
            now = time.time()  # (after the answer: a busy game reads its tick late)
            if not (said or "").strip().isdigit():
                continue
            tick = int(said.strip())
            modules = {m.group(1): float(m.group(2)) for m in LINE.finditer(cmd("/f3d-status") or "")}
            row = {"unix": round(now, 1), "tick": tick, "modules": modules, "total": round(sum(modules.values()), 2)}
            if last:
                row["ups"] = round((tick - last[1]) / (now - last[0]), 2)
            last = (now, tick)
            with open(args.out, "a", encoding="utf-8") as f:
                f.write(json.dumps(row) + "\n")
    finally:
        cmd("/f3d-profile")


if __name__ == "__main__":
    main()
