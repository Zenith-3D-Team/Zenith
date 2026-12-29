#!/usr/bin/env python3
"""The bridge's sound list (`steps`) for the menu's built-in backdrop, from a vanilla Factorio.

A backdrop recorded before the recorder kept `steps` has none, and without it nothing but the machines, weapons
and explosions can be heard (docs/PROTOCOL.md `steps`, fx/step_sounds.gd). vanilla_list() starts a headless
Factorio on a new map in a folder of its own (tools/scratch_server.py: this PC only, its own ports, no
other mods), says hello as a client does and returns the list with the names its numbers stand for. trimmed()
renumbers it for one backdrop and keeps only what that backdrop has. The list holds the names of
Factorio's sound files, never a sound: those are read from the player's install.
"""
import json
import socket
import time

import protocol
from scratch_server import ScratchServer

PORTS = {"udp_port": 34410, "game_port": 34499, "rcon_port": 34498}
CLIENT_PORT = 34411
## By the prototype's number; the rest of a list is for who walks there, which nobody does in a menu.
BY_ENTITY = ("xl", "ac", "ap")
BY_TILE = ("at",)


def vanilla_list(factorio=None, seconds=30.0):
    """{"protos": {id: name}, "tiles": {id: name}, "steps": [messages]}"""
    names = {"protos": {}, "tprotos": {}}
    parts = {}
    with ScratchServer(factorio_bin=factorio, **PORTS):
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 * 1024 * 1024)
            sock.bind(("127.0.0.1", CLIENT_PORT))
            sock.settimeout(0.05)
            # A new `sid` starts the handshake; the bridge answers the port the hello came from or its default.
            hello = {"t": "hello", "v": 1, "sid": "menu-sounds", "w": 0}
            end, due = time.time() + seconds, 0.0
            while time.time() < end:
                if time.time() >= due:
                    sock.sendto(json.dumps(hello).encode(), ("127.0.0.1", PORTS["udp_port"]))
                    due = time.time() + 1.0
                try:
                    data, _ = sock.recvfrom(65536)
                except (socket.timeout, ConnectionResetError):
                    continue
                for m in protocol.split_datagram(data):
                    if m.get("t") in names:
                        names[m["t"]].update({int(r[0]): r[1] for r in m["l"]})
                    elif m.get("t") == "steps":
                        parts[int(m["part"])] = m
                        if len(parts) == int(m["parts"]):
                            return {"protos": names["protos"], "tiles": names["tprotos"],
                                    "steps": [{k: v for k, v in parts[i].items() if k not in ("n", "k", "seq")} for i in sorted(parts)]}
        finally:
            sock.close()
    raise SystemExit("no whole sound list came from Factorio in %d s (parts %s)" % (seconds, sorted(parts)))


def trimmed(listed, protos, tiles):
    """One `steps` message for a backdrop whose used prototypes are `protos` and `tiles` ({name: its id}).
    A sound no kept row can mean is 0 in its place, so that the numbers stay the bridge's."""
    out = {"t": "steps", "part": 1, "parts": 1, "s": []}
    for m in listed["steps"]:
        out["s"] += m.get("s", [])
    used = set()
    for keys, names, ids in ((BY_ENTITY, listed["protos"], protos), (BY_TILE, listed["tiles"], tiles)):
        for key in keys:
            rows = []
            for m in listed["steps"]:
                for r in m.get(key, []):
                    name = names.get(int(r[0]), names.get(str(r[0])))
                    if name in ids:
                        rows.append([int(ids[name])] + r[1:])
                        # Not every number in a row is a sound's: a few too many are kept, none too few.
                        used.update(int(v) for v in r[1:] if isinstance(v, (int, float)))
            if rows:
                out[key] = rows
    last = max((i for i in used if 0 < i <= len(out["s"])), default=0)
    out["s"] = [s if i + 1 in used else 0 for i, s in enumerate(out["s"][:last])]
    return out
