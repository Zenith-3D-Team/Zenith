"""What Zenith writes down about a world (client/scripts/menu/world_facts.gd, the bridge's `wfacts`) with real Factorio, no window:
every number compared with what Factorio itself says.

  python tools/world_facts_check.py [zenith] [age] [base] [--port 47000] [--launcher <launcher/app>] [--keep]

  zenith   the real Zenith plays a save made here: the file after the join, after a save, after leaving without saving; then
           read by the launcher's own reader, where there is one (launcher/app/scripts/core/world_facts.gd)
  age      the bridge alone with Space Age: a planet with only a surface, one built on by robots, platforms, two forces, a win,
           what an answer costs
  base     the bridge alone without Space Age and quality

Nothing of the player's is used: folders, ports and saves of its own (saves_in_place_check.py, scratch_server.py). Not in
check.py: it needs Factorio.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tools"), str(ROOT / "tools" / "live")]
import check as checks  # noqa: E402
import live_lib  # noqa: E402
import safe_delete  # noqa: E402
import saves_in_place_check as sip  # noqa: E402
import scratch_server  # noqa: E402
import test_telemetry  # noqa: E402

CASES = ("zenith", "age", "base")
EXPANSION = ("space-age", "quality", "elevated-rails", "recycler")

# Factorio's own numbers for the force `f`, read in another way than the bridge does.
TRUTH = """
local out = { ticks = game.ticks_played, rockets = f.rockets_launched, done = 0, total = 0, unlocked = {}, platforms = 0,
  used = {}, packs = {}, current = f.current_research and f.current_research.name or "", over = game.finished_but_continuing, mods = {} }
for name, t in pairs(f.technologies) do
  local endless = t.prototype.max_level == 4294967295
  for _, i in pairs(not t.prototype.hidden and t.research_unit_ingredients or {}) do
    out.packs[i.name] = true
    if t.researched or t.level > t.prototype.level then out.used[i.name] = true end
  end
  if t.enabled and not t.prototype.hidden and not endless then
    out.total = out.total + 1
    if t.researched then out.done = out.done + 1 end
  end
end
for name in pairs(prototypes.space_location) do
  if f.is_space_location_unlocked(name) then out.unlocked[#out.unlocked + 1] = name end
end
for _, p in pairs(f.platforms) do out.platforms = out.platforms + 1 end
for name, version in pairs(script.active_mods) do out.mods[#out.mods + 1] = name .. " " .. version end
rcon.print(helpers.table_to_json(out))
"""


class Case:
    def __init__(self, name: str):
        self.name, self.passed, self.failed = name, 0, 0

    def check(self, ok: bool, what: str) -> bool:
        self.passed += bool(ok)
        self.failed += not ok
        print(f"  {'ok  ' if ok else 'FAIL'} {self.name}: {what}", flush=True)
        return bool(ok)


def truth(lua, force: str = "storage.f3d.puppet.force") -> dict:
    t = json.loads(lua(f"local f = {force} " + TRUTH))
    t["unlocked"] = sorted(t["unlocked"] or [])
    t["mods"] = sorted(m for m in t["mods"] if not m.startswith("factorio-3d-bridge "))
    return t


def a_new_world(exe: pathlib.Path, top: pathlib.Path) -> pathlib.Path:
    """A world Factorio makes. (saves_in_place_check.py's has no level-init.dat, by which worlds are told apart: no file then.)"""
    maker = scratch_server.ScratchServer(factorio_bin=exe, seed=7)
    try:
        mod_list(maker, False)
        maker.prepare()
        return pathlib.Path(shutil.copyfile(maker.save_path, top / "new.zip"))
    finally:
        maker.cleanup()


def mod_list(server: scratch_server.ScratchServer, age: bool) -> None:
    server.mods_dir.mkdir(parents=True, exist_ok=True)
    (server.mods_dir / "mod-list.json").write_text(json.dumps({"mods": [{"name": "base", "enabled": True}, {"name": "factorio-3d-bridge", "enabled": True}]
                                                                + [{"name": n, "enabled": age} for n in EXPANSION]}), encoding="utf-8")


# --- the real Zenith --------------------------------------------------------------------------------------------------

def zenith_case(c: Case, top: pathlib.Path, exe: pathlib.Path, port: int, launcher: pathlib.Path | None) -> None:
    folder = top / "zenith"
    plain = a_new_world(exe, top)
    s = sip.Case("zenith", {"godot": checks.godot_path(), "factorio": exe, "plain": plain}, folder, port)
    try:
        save = s.world("My Factory")
        z = s.zenith()
        z.play(save)

        def facts() -> tuple[dict, str, pathlib.Path | None]:
            found = [p for p in (folder / "user").rglob("world-facts/*.json")]
            if len(found) != 1:
                return {}, "", None
            text = found[0].read_text(encoding="utf-8")
            return json.loads(text), text, found[0]

        def wait(until, seconds=30.0) -> tuple[dict, str, pathlib.Path | None]:
            end = time.time() + seconds
            while time.time() < end:
                got = facts()
                if got[0] and until(got[0]):
                    return got
                time.sleep(0.2)
            return facts()

        def compare(d: dict, t: dict, what: str, ticks_apart: int) -> None:
            c.check(d.get("research") == {"done": t["done"], "total": t["total"]} and d.get("current", "") == t["current"],
                    f"{what}: research {d.get('research')}, {d.get('current')}; Factorio: {t['done']} of {t['total']}, {t['current']}")
            c.check(d.get("rockets") == t["rockets"] and d.get("platforms") == t["platforms"] and d.get("unlocked", []) == t["unlocked"],
                    f"{what}: rockets {d.get('rockets')}, platforms {d.get('platforms')}, unlocked {d.get('unlocked')}; Factorio: {t['rockets']}, {t['platforms']}, {t['unlocked']}")
            c.check([f"{m['name']} {m['version']}" for m in d.get("mods", [])] == t["mods"], f"{what}: mods {d.get('mods')}; Factorio: {t['mods']}")
            c.check(0 <= t["ticks"] - d.get("ticks", -1) <= ticks_apart, f"{what}: ticks {d.get('ticks')}; Factorio, asked later: {t['ticks']}")
            c.check(d.get("won") is t["over"], f"{what}: won {d.get('won')}; Factorio: {t['over']}")

        d, text, path = wait(lambda d: True)
        if not c.check(path is not None, "a file is there after the join"):
            print(z.tail())
            return
        compare(d, truth(z.lua), "joined", 3600)
        c.check(d["name"] == "My Factory" and d["save"] == "My Factory.zip" and path.stem == d["id"] and re.fullmatch("[0-9a-f]{8}", d["id"]) is not None
                and d["planets"] == ["nauvis"] and str(top).replace("\\", "/") not in text.replace("\\\\", "/"), f"whose it is, and no path: {d['name']}, {d['id']}, {d['planets']}")
        c.check(not path.read_bytes().startswith(b"\xef\xbb\xbf") and not re.search(r": \d+\.\d", text), "UTF-8 without a BOM, whole numbers")
        joined = d["ticks"]

        z.lua("""local f = storage.f3d.puppet.force f.technologies['oil-processing'].research_recursive() f.rockets_launched = 14
                 for n in pairs(f.technologies) do if f.add_research(n) then break end end game.set_game_state{game_finished = true, player_won = true, can_continue = true} rcon.print(1)""")
        z.save("backup")
        d, text, path = wait(lambda d: d.get("rockets") == 14)
        t = truth(z.lua)
        compare(d, t, "saved", 3600)
        c.check(t["rockets"] == 14 and t["done"] > 1 and t["over"] and t["current"] and d["ticks"] > joined, "and there was something to see")
        saved = d

        z.lua("storage.f3d.puppet.force.rockets_launched = 99 rcon.print(1)")
        time.sleep(3)
        asked = z.do("begin", "exit")
        z.do("press", "DontSave")
        z.do("settled")
        d, text, path = wait(lambda d: d["zenith_seconds"] > saved["zenith_seconds"])
        c.check(asked["window"] != "" and d["rockets"] == 14 and d["ticks"] == saved["ticks"] and d["zenith_seconds"] > saved["zenith_seconds"],
                f"left without saving: still the save's facts, and more time played: {d['rockets']}, {saved['zenith_seconds']} s -> {d['zenith_seconds']} s")
        print("       the file:\n" + "\n".join("         " + line for line in text.splitlines()), flush=True)
        z.end()
        if launcher is None:
            print("  NOT RUN zenith: the launcher's reader (no launcher/app/scripts/core/world_facts.gd here: --launcher)")
        else:
            by_the_launcher(c, launcher, path, d, top)
    finally:
        s.close()


def by_the_launcher(c: Case, app: pathlib.Path, path: pathlib.Path, d: dict, top: pathlib.Path) -> None:
    """The launcher's reader on the file Zenith wrote: every fact comes through its rules."""
    script = top / "read_facts.gd"
    script.write_text("extends SceneTree\nfunc _initialize() -> void:\n\tvar facts: Script = load(\"res://scripts/core/world_facts.gd\")\n"
                      f"\tvar got: Dictionary = facts.read(\"{path.stem}\")\n\tprint(\"READ \" + JSON.stringify([got, facts.lines(got)]))\n\tquit()\n", encoding="utf-8")
    out = subprocess.run([checks.godot_path(), "--headless", "--audio-driver", "Dummy", "--path", str(app), "--log-file", str(top / "launcher.log"), "-s", str(script),
                          "--", f"--scratch={top}", f"--zenith-user-dir={path.parents[1]}"], env=sip.own_env(top / "launcher-user"), capture_output=True, timeout=120,
                         creationflags=sip.HIDDEN).stdout.decode("utf-8", "replace")
    m = re.search(r"^READ (.*)$", out, re.M)
    if not c.check(m is not None, "the launcher's reader runs" + ("" if m else ": " + out[-800:])):
        return
    got, lines = json.loads(m.group(1))
    c.check(all(got.get(k) == d.get(k) for k in ("ticks", "zenith_seconds", "platforms", "rockets", "written", "factorio"))
            and got.get("won", False) == d["won"]
            and re.sub("[- ]", "", got.get("current", "")).lower() == d.get("current", "").replace("-", "") and got.get("research") == [d["research"]["done"], d["research"]["total"]] and set(m[0] for m in got.get("mods", [])) == {m["name"] for m in d["mods"]} - {"base", *EXPANSION}
            and [p.lower() for p in got.get("planets", [])] == d["planets"], f"the launcher reads all of it: {[line[:2] for line in lines]}")


# --- the bridge alone -------------------------------------------------------------------------------------------------

def bridge_case(c: Case, exe: pathlib.Path, port: int, age: bool) -> None:
    server = scratch_server.ScratchServer(factorio_bin=exe, udp_port=port, game_port=port + 1, rcon_port=port + 2, seed=7)
    mod_list(server, age)
    try:
        server.start(120)

        def lua(code: str) -> str:
            return server.rcon("/sc __factorio-3d-bridge__ " + " ".join(code.split()), timeout=30).strip()

        lua("rcon.print(1)")
        client = live_lib.Client(port, port + 3)
        hello = {"t": "hello", "v": 1, "sid": client.sid, "w": 0}
        client.pump(20, until=lambda m: m.get("t") == "ready", every=(1.0, hello))
        hello = dict(hello, w=1)

        def ask(mods=False) -> tuple[dict, list]:
            client.send({"t": "wfacts", "m": 1} if mods else {"t": "wfacts"})
            got = live_lib.of_type(client.pump(5, until=lambda m: m.get("t") == "wfacts" and "tk" in m, every=(1.0, hello)), "wfacts")
            return next((m for m in got if "tk" in m), {}), [f"{n} {v}" for m in got for n, v in m.get("ml", [])]

        def compare(what: str, force="storage.f3d.puppet.force") -> dict:
            m, mods = ask(True)
            t = truth(lua, force)
            c.check((m.get("rd"), m.get("rt"), m.get("rc", "")) == (t["done"], t["total"], t["current"]), f"{what}: research {m.get('rd')} of {m.get('rt')}, {m.get('rc')}; Factorio: {t['done']} of {t['total']}, {t['current']}")
            c.check(m.get("rk") == t["rockets"] and m.get("un", []) == t["unlocked"] and mods == t["mods"], f"{what}: rockets {m.get('rk')}, unlocked {m.get('un')}, mods {mods}; Factorio: {t['rockets']}, {t['unlocked']}, {t['mods']}")
            sp = m.get("sp", [])
            c.check(sorted(p for p, _ in sp) == sorted(t["packs"]) and sorted(p for p, on in sp if on) == sorted(t["used"]), f"{what}: science packs {sp}; Factorio: {list(t['used'])} of {len(t['packs'])}")
            c.check(0 <= t["ticks"] - m.get("tk", -1) < 600, f"{what}: ticks {m.get('tk')}; Factorio, asked later: {t['ticks']}")
            return dict(m, truth=t)

        m = compare("a new world")
        c.check(m.get("vis") == ["nauvis"] and m.get("pf") == 0 and m.get("won") == 0, f"a new world: {m.get('vis')}, {m.get('pf')} platforms, won {m.get('won')}")
        lua("""local f = storage.f3d.puppet.force f.technologies['oil-processing'].research_recursive() f.rockets_launched = 5
               for n in pairs(f.technologies) do if f.add_research(n) then break end end rcon.print(1)""")
        if age:
            age_things(c, lua, ask, compare)
        m = compare("further on")
        c.check(m.get("rk") == 5 and m.get("rd", 0) > 1 and m.get("rc"), "and there was something to see")
        lua("game.set_game_state{game_finished = true, player_won = true, can_continue = true} rcon.print(1)")
        c.check(ask()[0].get("won") == 1, "won in free play")
        lua("""game.create_force('red') local red = game.forces.red red.technologies['automation'].research_recursive() red.rockets_launched = 2
               storage.f3d.puppet.force = red rcon.print(1)""")
        m = compare("two forces, the character in the second", "game.forces.red")
        c.check(m.get("rk") == 2, f"its own numbers, not the first force's: {m.get('rk')}, {m.get('rd')}")
        cost(c, lua)
        c.check(lua("rcon.print(tostring(storage.f3d.wfacts))") == "nil", "nothing left in storage")
    finally:
        server.cleanup()


def age_things(c: Case, lua, ask, compare) -> None:
    lua("""local f = storage.f3d.puppet.force f.unlock_space_platforms() f.unlock_space_location('fulgora') f.unlock_space_location('vulcanus')
           for _, n in pairs({'A', 'B'}) do f.create_space_platform{name = n, planet = 'nauvis', starter_pack = 'space-platform-starter-pack'}.apply_starter_pack() end rcon.print(1)""")
    lua("for _, p in pairs(storage.f3d.puppet.force.platforms) do if p.name == 'A' then p.space_location = 'fulgora' end end rcon.print(1)")
    time.sleep(2)
    c.check(lua("rcon.print(game.planets.fulgora.surface ~= nil)") == "true", "a platform over Fulgora made its surface")
    m = compare("two platforms, one over Fulgora")
    c.check(m.get("pf") == 2 and m.get("vis") == ["nauvis"], f"nobody was on Fulgora: {m.get('vis')}, {m.get('pf')} platforms")
    lua("for _, p in pairs(storage.f3d.puppet.force.platforms) do if p.name == 'B' then p.destroy(3600) end end rcon.print(1)")
    c.check(ask()[0].get("pf") == 1, "a platform being deleted isn't counted")
    # Built on Vulcanus by robots, with the character on Nauvis: the build statistics have it.
    lua("""local s = game.planets.vulcanus.create_surface() local f = storage.f3d.puppet.force s.request_to_generate_chunks({0, 0}, 2) s.force_generate_chunk_requests()
           for _, e in pairs(s.find_entities({{-20, -20}, {20, 20}})) do e.destroy() end
           local t = {} for x = -20, 20 do for y = -20, 20 do t[#t + 1] = {name = 'refined-concrete', position = {x, y}} end end s.set_tiles(t)
           local r = s.create_entity{name = 'roboport', position = {0, 0}, force = f} r.energy = r.electric_buffer_size
           s.create_entity{name = 'electric-energy-interface', position = {8, 8}, force = f} s.create_entity{name = 'substation', position = {5, 5}, force = f}
           r.insert{name = 'construction-robot', count = 5}
           s.create_entity{name = 'passive-provider-chest', position = {-6, 0}, force = f}.insert{name = 'iron-chest', count = 5}
           s.create_entity{name = 'entity-ghost', inner_name = 'iron-chest', position = {-8, 6}, force = f} rcon.print(1)""")
    c.check(ask()[0].get("vis") == ["nauvis"], "what a script put on Vulcanus is no visit")
    built = ""
    for _ in range(60):
        built = lua("rcon.print(game.planets.vulcanus.surface.count_entities_filtered{name = 'iron-chest'})")
        if built == "1":
            break
        time.sleep(0.5)
    c.check(built == "1" and ask()[0].get("vis") == ["nauvis", "vulcanus"], f"robots built there ({built} chest): visited: {ask()[0].get('vis')}")
    lua("local c = storage.f3d.puppet local s = game.planets.gleba.create_surface() s.request_to_generate_chunks({0, 0}, 1) s.force_generate_chunk_requests() "
        "c.teleport(s.find_non_colliding_position('character', {0, 0}, 60, 0.5) or {0, 0}, s) rcon.print(1)")
    m = ask()[0]
    c.check("gleba" in m.get("vis", []), f"the character is on Gleba: {m.get('vis')}")
    c.check(m.get("tk", 0) > 0, "and the answer still comes")


def cost(c: Case, lua) -> None:
    """What each tick of an answer with the mods takes, 200 answers over: the reading alone, and with the sending as Zenith gets
    it (joined to the tick's batch; a client without batches pays a send_udp of its own for every message, whatever it is)."""
    for what, sends in (("reading alone", False), ("with the sending", True)):
        said = lua("""local M = package.loaded['__factorio-3d-bridge__/scripts/world_facts.lua'] local T = package.loaded['__factorio-3d-bridge__/scripts/transport.lua']
            local client, send, each, n = storage.f3d.client, T.send_now, {}, 0 local b = client.b client.b = true %s
            for i = 1, 200 do M.ask({m = 1}) local k = 0 while storage.f3d.wfacts and k < 50 do k = k + 1 each[k] = each[k] or helpers.create_profiler(true)
              each[k].restart() M.tick() each[k].stop() end n = k end
            T.send_now = send client.b = b
            rcon.print({'', n, ' ticks an answer'}) for k = 1, n do each[k].divide(200) rcon.print({'', each[k]}) end""" % ("" if sends else "T.send_now = function() end"))
        times = [float(x) for x in re.findall(r"([\d.]+)\s*ms", said)]
        c.check(len(times) > 2 and max(times) < 0.1, f"each tick of an answer under 0.1 ms, {what}: {times} ms" + ("" if times else f" ({said})"))


# --- the run ----------------------------------------------------------------------------------------------------------

def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("cases", nargs="*", metavar="case", help=", ".join(CASES))
    ap.add_argument("--port", type=int, default=47000)
    ap.add_argument("--launcher", help="the launcher's Godot project, for its reader (this checkout's when it has one)")
    ap.add_argument("--factorio", help="factorio.exe (found by itself otherwise)")
    ap.add_argument("--keep", action="store_true", help="keep the folder with the worlds and logs")
    a = ap.parse_args()
    if any(x not in CASES for x in a.cases):
        ap.error(f"cases: {', '.join(CASES)}")
    test_telemetry.refuse_if_locked()
    exe = scratch_server.find_factorio(a.factorio)
    if exe is None:
        print("SKIPPED: no Factorio found (--factorio=<factorio.exe>)")
        return 0
    app = pathlib.Path(a.launcher) if a.launcher else ROOT / "launcher" / "app"
    launcher = app if (app / "scripts/core/world_facts.gd").is_file() else None
    before = sip.player_folders()
    top = pathlib.Path(tempfile.mkdtemp(prefix="zenith-world-facts-"))
    failed = 0
    try:
        for name in a.cases or CASES:
            c = Case(name)
            try:
                if name == "zenith":
                    zenith_case(c, top, exe, a.port, launcher)
                else:
                    bridge_case(c, exe, a.port + 200 + 10 * CASES.index(name), name == "age")
            except (sip.Failed, subprocess.SubprocessError, OSError, ValueError, KeyError) as e:
                c.check(False, f"stopped: {type(e).__name__}: {e}")
            failed += c.failed
            print(f"{name}: {c.passed} passed, {c.failed} failed", flush=True)
    finally:
        if a.keep or failed:
            print(f"kept: {top}")
        else:
            time.sleep(1)
            safe_delete.remove_tree(top)  # (the bridge's junction in it only unlinked)
    print("the player's own folders: " + ("as they were" if before == sip.player_folders() else "changed (by a program of theirs?)"))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
