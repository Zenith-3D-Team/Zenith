#!/usr/bin/env python3
"""What a blast does to the ground, and the stumps and corpses of a chunk, against real Factorio without a window.

    python tools/live/blasts_and_remains.py --port-base 37160 [--only ground|remains|cost] [--off]

Its own scratch server (tools/scratch_server.py) and a client that keeps what Zenith would draw: a grenade, an artillery
shell, an atomic bomb beside cliffs and a reactor that goes up, each compared with the game tile by tile, cliff by cliff and plant by
plant; the same after leaving and coming back with old copies; corpses and stumps (`crp`); and what a barrage costs the
bridge. --off: with /f3d-perf blast_ground off (what it was). Exit code 1 when a check fails."""
from __future__ import annotations

import argparse
import pathlib
import re
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE))
import live_lib  # noqa: E402
import rcon  # noqa: E402
import scratch_server  # noqa: E402

R = 48  # half the field made ready, tiles


def fx(v):
    return int(v * 256)


class World:
    """The field as a client has it from `chunk`, `ents`, `tiles`, `dec`, `del`, `crp`."""

    def __init__(self):
        self.tiles, self.cliffs, self.dec, self.crp, self.kept = {}, {}, {}, {}, {}
        self.said = []  # chunk answers: (chunk, "same" or "whole")
        self.starts = 0  # sessions begun: a dead character's successor begins a new one, without any chunk subscribed

    def take(self, msgs, cliff_ids):
        for m in msgs:
            t = m.get("t")
            if t == "welcome":
                self.starts += 1
            elif t == "chunk":
                c = (m["cx"], m["cy"])
                if "same" in m:
                    self.said.append((c, "same"))
                    continue
                if "tiles" not in m:
                    continue
                self.said.append((c, "whole"))
                self.kept[c] = (m.get("rs"), m.get("rv"), m.get("n"))
                i = 0
                run = m["tiles"]
                for k in range(0, len(run), 2):
                    for _ in range(run[k + 1]):
                        self.tiles[(c[0] * 32 + i % 32, c[1] * 32 + i // 32)] = run[k]
                        i += 1
                for p in [p for p in self.cliffs if (p[0] // 8192, p[1] // 8192) == c]:
                    del self.cliffs[p]
            elif t == "ents":
                for e in m["e"]:
                    if e[1] in cliff_ids:
                        self.cliffs[(e[2], e[3])] = True
            elif t in ("add", "upd") and m["e"][1] in cliff_ids:
                self.cliffs[(m["e"][2], m["e"][3])] = True
            elif t == "del" and m["p"] in cliff_ids:
                self.cliffs.pop((m["x"], m["y"]), None)
            elif t == "tiles":
                for k in range(0, len(m["l"]), 3):
                    self.tiles[(m["l"][k], m["l"][k + 1])] = m["l"][k + 2]
            elif t == "dec":
                c = (m["cx"], m["cy"])
                if m["part"] == 1:
                    self.dec[c] = []
                self.dec[c] += [tuple(m["l"][k:k + 4]) for k in range(0, len(m["l"]), 4)]
            elif t == "crp":
                self.crp[(m["cx"], m["cy"])] = [tuple(m["l"][k:k + 6]) for k in range(0, len(m["l"]), 6)]


def lua(code, timeout=20.0):
    return rcon.mod_lua(code, timeout=timeout)


def truth(r=R):
    """(tiles, cliffs, decoratives) of the field in the game."""
    tiles, cliffs, dec = {}, set(), set()
    for y0 in range(-r, r, 8):
        text = lua(f"local s, R = game.surfaces[1], package.loaded['__factorio-3d-bridge__/scripts/registry.lua'] local o = {{}} for y = {y0}, {y0 + 7} do for x = {-r}, {r - 1} do "
                   "o[#o + 1] = R.tile_id(s.get_tile(x, y).name) end end rcon.print(table.concat(o, ','))")
        for i, v in enumerate(text.split(",")):
            tiles[(-r + i % (2 * r), y0 + i // (2 * r))] = int(v)
    text = lua(f"local o = {{}} for _, e in pairs(game.surfaces[1].find_entities_filtered({{ type = 'cliff', area = {{{{{-r},{-r}}},{{{r},{r}}}}} }})) do "
               "o[#o + 1] = math.floor(e.position.x * 256 + 0.5) .. ',' .. math.floor(e.position.y * 256 + 0.5) end rcon.print(table.concat(o, ';'))")
    cliffs = {tuple(int(v) for v in p.split(",")) for p in text.split(";") if p}
    for y0 in range(-r, r, 8):  # (an RCON answer of a few KB at a time)
        text = lua(f"local R, o = package.loaded['__factorio-3d-bridge__/scripts/registry.lua'], {{}} for _, d in pairs(game.surfaces[1].find_decoratives_filtered({{ area = {{{{{-r},{y0}}},{{{r},{y0 + 8}}}}} }})) do "
                   "o[#o + 1] = R.decorative_id(d.decorative.name) .. ',' .. d.position.x .. ',' .. d.position.y .. ',' .. d.amount end rcon.print(table.concat(o, ';'))")
        dec |= {tuple(int(v) for v in p.split(",")) for p in text.split(";") if p}
    return tiles, cliffs, dec


def differ(w, r=R):
    tiles, cliffs, dec = truth(r)
    mine = {(d[0], c[0] * 32 + d[1], c[1] * 32 + d[2], d[3]) for c, l in w.dec.items() for d in l
            if -r <= c[0] * 32 + d[1] < r and -r <= c[1] * 32 + d[2] < r}
    here = {p for p in w.cliffs if abs(p[0]) < r * 256 and abs(p[1]) < r * 256}
    return (sum(1 for p, v in tiles.items() if w.tiles.get(p) != v), len(here ^ cliffs), len(mine ^ dec), len(tiles), len(cliffs), len(dec))


FIELD = ("local s = game.surfaces[1] s.request_to_generate_chunks({0, 0}, 4) s.force_generate_chunk_requests() "
         "game.forces.enemy.set_evolution_factor(0, s) s.peaceful_mode = true "
         "local a = {{-%d, -%d}, {%d, %d}} for _, e in pairs(s.find_entities_filtered({ area = a })) do "
         "if e.type ~= 'character' then e.destroy() end end "
         "local t = {} for y = -%d, %d do for x = -%d, %d do t[#t + 1] = { name = 'grass-1', position = {x, y} } end end s.set_tiles(t, true, true, true, false) "
         "s.destroy_decoratives({ area = a }) local d = {} for y = -%d, %d do for x = -%d, %d do if (x * 7 + y * 13) %% 3 == 0 then "
         "d[#d + 1] = { name = 'green-carpet-grass', position = {x, y}, amount = 1 } end end end s.create_decoratives({ check_collision = false, decoratives = d }) "
         "for i = 0, 7 do s.create_entity({ name = 'cliff', position = { 4 + i * 4, -8 }, cliff_orientation = 'west-to-east' }) "
         "s.create_entity({ name = 'cliff', position = { -28 + i * 4, 30 }, cliff_orientation = 'west-to-east' }) end rcon.print('ok')"
         % (R + 8, R + 8, R + 8, R + 8, R, R - 1, R, R - 1, R, R - 1, R, R - 1))


def shoot(what, x, y, extra=""):
    lua(f"game.surfaces[1].create_entity({{ name = '{what}', position = {{ {x}, {y - 1} }}, target = {{ {x}, {y} }}, speed = 1, force = 'player' {extra} }})")


def settle(c, w, ids, seconds):
    msgs = c.pump(seconds, every=(1.0, c.hello))
    w.take(msgs, ids)
    return msgs


def ground(c, w, ids, field_sub):
    report = live_lib.report
    settle(c, w, ids, 3)
    d = differ(w)
    report(d[:3] == (0, 0, 0), "to begin with the client has the field as the game has it", f"wrong tiles {d[0]} of {d[3]}, cliffs {d[1]} of {d[4]}, plants {d[2]} of {d[5]}")
    # Does our effect's event come before the trigger does its work? (blasts.lua relies on it.)
    for name, what, x, y, wait in (("a grenade", "grenade", -20.5, -20.5, 1.5), ("an artillery shell", "artillery-projectile", -30.5, 10.5, 2.0),
                                   ("an atomic bomb beside a cliff", "atomic-rocket", 14.5, -3.5, 2.5)):
        before = truth()
        shoot(what, x, y)
        t0 = time.time()
        gone = None
        while time.time() - t0 < wait:
            w.take(c.pump(0.1, every=(1.0, c.hello)), ids)
        after = truth()
        changed = (sum(1 for p in before[0] if before[0][p] != after[0][p]), len(before[1] - after[1]), len(before[2] ^ after[2]))
        d = differ(w)
        report(sum(changed) > 0, f"{name} changed the ground in the game", f"{changed[0]} tiles, {changed[1]} cliffs, {changed[2]} plants")
        report(d[:3] == (0, 0, 0), f"{name}: the client has it {wait} s later", f"wrong tiles {d[0]}, cliffs {d[1]}, plants {d[2]}")
    # Away: the client drops the chunks, a bomb falls there, and it comes back with its old copies.
    kept = dict(w.kept)
    c.send({"t": "sub", "c": [[40, 40]]})
    settle(c, w, ids, 1)
    before = truth()
    shoot("atomic-rocket", -14.5, 26.5)
    settle(c, w, ids, 3)
    after = truth()
    report(before[0] != after[0], "a bomb while away changed the ground", f"{sum(1 for p in before[0] if before[0][p] != after[0][p])} tiles, {len(before[1] - after[1])} cliffs")
    w.said.clear()
    back = dict(field_sub, h=[[v[0], k[0], k[1], v[1], v[2]] for k, v in kept.items() if None not in v])
    c.send(back)
    settle(c, w, ids, 5)
    d = differ(w)
    report(d[:3] == (0, 0, 0), "back with old copies: the ground as it is now", f"wrong tiles {d[0]}, cliffs {d[1]}, plants {d[2]}; {sum(1 for s in w.said if s[1] == 'same')} chunks answered same, {sum(1 for s in w.said if s[1] == 'whole')} sent")
    # A reactor over nine tenths of its 1000 degrees dies (ReactorPrototype.meltdown_action, which makes an atomic-rocket): the
    # same blast. Once shot down in the game's own update, as in play, once by a script's die().
    for how, x, y, act in (("a reactor shot down", -34.5, -34.5, "e.health = 1"), ("a reactor a script kills", 20.5, 24.5, "e.die()")):
        lua(f"local e = game.surfaces[1].create_entity({{ name = 'nuclear-reactor', position = {{ {x}, {y} }}, force = 'player', raise_built = true }}) e.temperature = 990 {act}")
        if "shot" in how:
            settle(c, w, ids, 0.5)
            shoot("grenade", x, y)
        settle(c, w, ids, 4)
        left, n = lua(f"local s, n = game.surfaces[1], 0 for ty = {y} - 14.5, {y} + 14.5 do for tx = {x} - 14.5, {x} + 14.5 do "
                      "if s.get_tile(tx, ty).name == 'nuclear-ground' then n = n + 1 end end end "
                      f"rcon.print(s.count_entities_filtered({{ name = 'nuclear-reactor', position = {{ {x}, {y} }}, radius = 3 }}) .. ' ' .. n)").split(" ")
        report(left == "0" and int(n) > 200, f"{how} blew up in the game", f"{left} left, {n} burnt tiles")
        d = differ(w)
        report(d[:3] == (0, 0, 0), f"{how}: the client has its ground 4 s later", f"wrong tiles {d[0]}, cliffs {d[1]}, plants {d[2]}")


def remains(c, w, ids, field_sub):
    report = live_lib.report
    lua("local s = game.surfaces[1] for i = 0, 15 do s.create_entity({ name = i % 2 == 0 and 'small-biter' or 'medium-spitter', position = { -20 + i * 2.5, 2 }, direction = i }) end "
        "for i = 1, 9 do s.create_entity({ name = 'tree-0' .. i, position = { -20 + i * 4, 8 } }) end "
        "s.create_entity({ name = 'biter-spawner', position = { 30, 40 } }) s.create_entity({ name = 'small-worm-turret', position = { 36, 40 } })")
    settle(c, w, ids, 1)
    lua("local s = game.surfaces[1] for _, e in pairs(s.find_entities_filtered({ type = { 'unit', 'tree', 'unit-spawner', 'turret' }, area = {{-40, -10}, {42, 44}} })) do e.die() end")
    settle(c, w, ids, 7)
    facts = lua("local o = {} for _, e in pairs(game.surfaces[1].find_entities_filtered({ type = 'corpse', area = {{-40, -10}, {42, 44}} })) do "
                "local ok, v = pcall(function() return e.graphics_variation end) o[#o + 1] = e.name .. ' ' .. math.floor(e.position.x * 256 + 0.5) .. ' ' .. math.floor(e.position.y * 256 + 0.5) "
                ".. ' ' .. e.direction .. ' ' .. tostring(ok and v or 'none') .. ' ' .. tostring(e.orientation) end rcon.print(table.concat(o, '|'))")
    rows = [f.split(" ") for f in facts.split("|") if f]
    want = {(r[0], int(r[1]), int(r[2])) for r in rows if r[0].endswith(("-corpse", "-stump"))}
    print("    corpses in the game:", *sorted(" ".join(r) for r in rows), sep="\n      ")
    got = {(c.protos[r[0]][0], r[2], r[3]) for l in w.crp.values() for r in l}
    report(want and got == want, "crp has every stump and corpse the game has, where they lie", f"{len(got)} of {len(want)}; missing {sorted(want - got)[:4]}, too many {sorted(got - want)[:4]}")
    # What a chunk full of them costs: the whole look, and its dearest tick (two slices a tick at most).
    for n in (0, 96, 256, 1000):
        out = lua("local s = game.surfaces[1] for _, e in pairs(s.find_entities_filtered({ type = 'corpse' })) do e.destroy() end "
                  f"for i = 0, {n - 1} do s.create_entity({{ name = 'medium-biter-corpse', position = {{ 0.5 + i % 31, 0.5 + math.floor(i / 31) % 31 }} }}) end "
                  "local rem, st = package.loaded['__factorio-3d-bridge__/scripts/remains.lua'], storage.f3d local see = function() return true end "
                  "local all, worst = helpers.create_profiler(true), nil local ticks = 0 "
                  "for _ = 1, 20 do rem.forget(st) st.crp_on = true rem.ask('0,0') all.restart() repeat st.bud.used = 0 st.bud.jobs.remains = 0 rem.tick(s, see) ticks = ticks + 1 "
                  "until not st.crp_job and not (st.crp_due and next(st.crp_due)) or ticks > 2000 all.stop() end all.divide(20) "
                  "rcon.print({ '', all, ' ticks ', ticks / 20 })")
        print(f"    a chunk with {n} corpses: the whole look {out}")
        ms = re.search(r"([\d.]+) ?ms", out)
        ticks = re.search(r"ticks ([\d.]+)", out)
        if n == 256:
            each = float(ms[1]) / max(1.0, float(ticks[1])) if ms and ticks else 99.0
            report(each < 0.5, "a full chunk's look takes less than half a millisecond a tick", f"{each:.3f} ms over {ticks and ticks[1]} ticks")


def cost(c, w, ids, field_sub):
    """A barrage: 20 grenades and 6 artillery shells a second for 12 s all over the field, the bridge's own times."""
    lua("game.surfaces[1].create_entity({ name = 'wooden-chest', position = { 47, 47 } })")
    rcon.run("/f3d-profile")
    n0 = int(lua("rcon.print(game.tick)"))
    t0 = time.time()
    i = 0
    sizes = 0
    while time.time() - t0 < 12:
        lua("local s = game.surfaces[1] for k = 1, 5 do local x, y = math.random(-44, 44), math.random(-44, 44) "
            "s.create_entity({ name = 'grenade', position = { x, y - 1 }, target = { x, y }, speed = 1, force = 'player' }) end "
            + ("local x, y = math.random(-40, 40), math.random(-40, 40) s.create_entity({ name = 'artillery-projectile', position = { x, y - 1 }, target = { x, y }, speed = 1, force = 'player' })" if i % 2 else ""))
        i += 1
        msgs = c.pump(0.2, every=(1.0, c.hello))
        w.take(msgs, ids)
        sizes += sum(len(m.get("l", [])) for m in msgs if m.get("t") in ("dec", "tiles"))
    n1 = int(lua("rcon.print(game.tick)"))
    status = rcon.run("/f3d-status")
    print(f"    {i * 5} grenades, {i // 2} shells in {time.time() - t0:.1f} s; {(n1 - n0) / (time.time() - t0):.1f} ticks a second; numbers sent in dec and tiles: {sizes}")
    print("   ", "\n    ".join(l for l in status.splitlines() if any(k in l for k in ("blast", "tracker", "world", "on_script", "bridge", "profile")))[:3000])
    settle(c, w, ids, 3)
    d = differ(w)
    live_lib.report(d[:3] == (0, 0, 0), "after the barrage the client has the field as the game has it", f"wrong tiles {d[0]}, cliffs {d[1]}, plants {d[2]} of {d[5]}")
    live_lib.report((n1 - n0) / (time.time() - t0) > 55, "the game kept its speed")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port-base", type=int, required=True)
    ap.add_argument("--only", choices=("ground", "remains", "cost"))
    ap.add_argument("--off", action="store_true")
    a = ap.parse_args()
    b = a.port_base
    with scratch_server.ScratchServer(udp_port=b, game_port=b + 2, rcon_port=b + 3, seed=7) as s:
        rcon.PORT, rcon.PASSWORD = s.rcon_port, s.rcon_password
        lua("rcon.print('warm')")  # (the first /c only warns that it ends achievements)
        print("   ", lua(FIELD))
        print("    package.loaded['scripts.belt_sim'] in the game:", lua("rcon.print(tostring(package.loaded['scripts.belt_sim'] ~= nil))"))
        if a.off:
            rcon.run("/f3d-perf blast_ground off")
        c = live_lib.Client(b, b + 1)
        c.hello = {"t": "hello", "v": 1, "sid": c.sid, "w": 1, "dc": 1, "cx": 1}
        c.send(c.hello)
        w = World()
        msgs = c.pump(6, until=lambda m: m.get("t") == "ready", every=(1.0, dict(c.hello, w=0)))
        live_lib.report(bool(live_lib.of_type(msgs, "ready")), "handshake")
        ids = {i for i, (_, t) in c.protos.items() if t == "cliff"}
        # The bombs would kill the character (their wave reaches 35 tiles): 10 s later its successor started the session
        # over, the subscriptions were gone, and the reactor's blast seemed not to arrive.
        print("    the character can't be hurt:", lua("local p = storage.f3d.puppet p.destructible = false rcon.print(tostring(p.valid and not p.destructible))"))
        c.send({"t": "focus", "x": 0, "y": 0, "r": 64})
        sub = {"t": "sub", "c": [[x, y] for x in range(-2, 2) for y in range(-2, 2)]}
        c.send(sub)
        for name, fn in (("ground", ground), ("remains", remains), ("cost", cost)):
            if a.only in (None, name):
                print(name)
                fn(c, w, ids, sub)
        live_lib.report(w.starts == 0, "one session all the way through", f"{w.starts} begun again")
        live_lib.report(not c.invalid, "every message as docs/PROTOCOL.md has it", str(c.invalid[:3]))
        live_lib.report_step_errors()
        log = (s.data_dir / "stdout.log").read_text(errors="replace")
        print("   ", *[l.strip() for l in log.splitlines() if "ground-changing" in l or "Error" in l][:5], sep="\n    ")
    bad = live_lib.results.count(False)
    print(f"{len(live_lib.results) - bad} passed, {bad} failed")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
