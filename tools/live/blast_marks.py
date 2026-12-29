#!/usr/bin/env python3
"""Scorch marks and the fullscreen flash against real Factorio without a window: does the bridge tell of every mark the
game makes, and of a bomb far away?

    python tools/live/blast_marks.py --port-base 37150

Its own scratch server. Fires grenades, a cluster grenade, cliff explosives, 6 plain and 6 explosive tank shells and an
artillery shell on bare grass, compares `gf.m` with the game's own corpses, then a bomb 400 tiles off (`lt.f`), and says what
an atomic bomb costs the game's speed. Exit code 1 when a check fails."""
from __future__ import annotations

import argparse
import pathlib
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE))
import live_lib  # noqa: E402
import rcon  # noqa: E402
import scratch_server  # noqa: E402

FIELD = ("local s = game.surfaces[1] s.request_to_generate_chunks({0, 0}, 4) s.request_to_generate_chunks({400, 0}, 2) s.force_generate_chunk_requests() "
         "s.peaceful_mode = true local a = {{-64, -64}, {64, 64}} for _, e in pairs(s.find_entities_filtered({ area = a })) do if e.type ~= 'character' then e.destroy() end end "
         "local t = {} for y = -64, 63 do for x = -64, 63 do t[#t + 1] = { name = 'grass-1', position = {x, y} } end end s.set_tiles(t, true, true, true, false) "
         "s.destroy_decoratives({ area = a }) storage.f3d.puppet.destructible = false rcon.print('ok')")
SHOTS = [("a grenade", "grenade", 1, 0.3), ("a cluster grenade", "cluster-grenade", 1, 0.3), ("cliff explosives", "cliff-explosives", 1, 0.3),
         ("6 plain tank shells", "cannon-projectile", 6, 1), ("6 explosive tank shells", "explosive-cannon-projectile", 6, 1),
         ("an artillery shell", "artillery-projectile", 1, 1)]


def lua(code):
    return rcon.mod_lua(code, timeout=20.0)


def marks_in_game():
    text = lua("local o = {} for _, e in pairs(game.surfaces[1].find_entities_filtered({ type = 'corpse', area = {{-47, -47}, {47, 47}} })) do "
               "if e.name:find('scorchmark', 1, true) then o[#o + 1] = e.name .. ',' .. math.floor(e.position.x * 256 + 0.5) .. ',' .. math.floor(e.position.y * 256 + 0.5) end end "
               "rcon.print(table.concat(o, ';'))")
    return {(p.split(",")[0], int(p.split(",")[1]), int(p.split(",")[2])) for p in text.split(";") if p}


def take(told, msgs):
    for m in live_lib.of_type(msgs, "gf"):
        l, names = m.get("m") or [], m.get("mn") or []
        here = {(names[l[i + 2] - 1], l[i], l[i + 1]) for i in range(0, len(l), 3)}
        if m.get("ma"):
            told.clear()
        told |= here


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--port-base", type=int, required=True)
    b = ap.parse_args().port_base
    report = live_lib.report
    with scratch_server.ScratchServer(udp_port=b, game_port=b + 2, rcon_port=b + 3, seed=7) as s:
        rcon.PORT, rcon.PASSWORD = s.rcon_port, s.rcon_password
        lua("rcon.print('warm')")
        print("   ", s.all_ground())  # one bomb goes off 400 tiles away, where nobody has been
        c = live_lib.Client(b, b + 1)
        c.hello = {"t": "hello", "v": 1, "sid": c.sid, "w": 1}
        c.send(c.hello)
        c.pump(6, until=lambda m: m.get("t") == "ready", every=(1.0, dict(c.hello, w=0)))
        print("   ", lua(FIELD))
        c.send({"t": "focus", "x": 0, "y": 0, "r": 64})
        told = set()
        take(told, c.pump(2, every=(1.0, c.hello)))
        x = -40.5
        for name, what, n, speed in SHOTS:
            before = marks_in_game()
            for i in range(n):
                # From 12 tiles off: a shell at a tile a tick lands between two of the bridge's quiet looks.
                lua(f"game.surfaces[1].create_entity({{ name = '{what}', position = {{ {x}, {-20 + i * 7} }}, target = {{ {x + 12}, {-20 + i * 7} }}, speed = {speed}, force = 'player' }})")
                take(told, c.pump(1.2, every=(1.0, c.hello)))
            take(told, c.pump(2, every=(1.0, c.hello)))
            now = marks_in_game()
            new = now - before
            report(len(new) >= n, f"{name}: the game made its marks", f"{len(new)}")
            report(new <= told, f"{name}: the bridge told of each", f"missing {sorted(new - told)[:4]}")
            x += 13
        take(told, c.pump(11, every=(1.0, c.hello)))
        report(told == marks_in_game(), "the whole list ten seconds later is the game's", f"{len(told)} told, {len(marks_in_game())} there")

        # Into the water, where the game makes no mark: the bridge says that there is none (or the whole list says it).
        lua("local s = game.surfaces[1] local t = {} for y = 38, 46 do for x = 30, 46 do t[#t + 1] = { name = 'water', position = {x, y} } end end s.set_tiles(t) "
            "for _, e in pairs(s.find_entities_filtered({ type = 'corpse' })) do e.destroy() end")
        take(told, c.pump(4, every=(1.0, c.hello)))
        lua("game.surfaces[1].create_entity({ name = 'grenade', position = { 36, 30 }, target = { 38, 42 }, speed = 0.3, force = 'player' })")
        msgs = c.pump(7, every=(1.0, c.hello))
        ends = [m for m in live_lib.of_type(msgs, "pj") if m.get("e")]
        none = [m for m in live_lib.of_type(msgs, "gf") if m.get("ma") and not m.get("m")]
        report(bool(ends) and not marks_in_game(), "a grenade ended in the water and left no mark in the game")
        report(len(none) == 2, "the bridge said twice that there is none", str(len(none)))

        def bomb(bx, by, seconds):
            lua(f"game.surfaces[1].create_entity({{ name = 'atomic-rocket', position = {{ {bx}, {by - 1} }}, target = {{ {bx}, {by} }}, speed = 1, force = 'player' }})")
            n0, t0 = int(lua("rcon.print(game.tick)")), time.time()
            msgs = c.pump(seconds, every=(1.0, c.hello))
            return msgs, (int(lua("rcon.print(game.tick)")) - n0) / (time.time() - t0)

        msgs, _ = bomb(400, 0, 2)
        far = [m["f"] for m in live_lib.of_type(msgs, "lt") if m.get("f")]
        report(len(far) == 1 and abs(far[0][0] / 256 - 400) < 3 and far[0][2:] == [6000, 60, 5, 60, 0, 200, 800], "a bomb 400 tiles off is told once, with its numbers", str(far))
        msgs, ups = bomb(0, 25, 4)
        names = [m["x"][i] for m in live_lib.of_type(msgs, "pj") for i in range(0, len(m.get("x") or []), 3)]
        size = sum(len(str(m)) for m in live_lib.of_type(msgs, "pj"))
        print(f"    a bomb near by: {ups:.1f} ticks a second over 4 s, {size // 1000} KB of pj, explosions told: { {n: names.count(n) for n in sorted(set(names))} }")
        report("nuke-explosion" in names, "the bomb's own explosion is told, which starts the wave in Zenith")
        report(not c.invalid, "every message as docs/PROTOCOL.md has it", str(c.invalid[:3]))
        live_lib.report_step_errors()
        print("   ", *[l.strip() for l in (s.data_dir / "stdout.log").read_text(errors="replace").splitlines() if "fullscreen flashes" in l or "Error" in l][:5], sep="\n    ")
    bad = live_lib.results.count(False)
    print(f"{len(live_lib.results) - bad} passed, {bad} failed")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
