"""Does Factorio's console, over RCON, really write another mod's settings? A headless scratch server with the bridge and
a small test mod: the same commands Zenith's Mod settings page sends (client/scripts/menu/other_mod_settings.gd).

    python tools/ui_reference/mod_settings_probe.py [--port 34630] [--save <a COPY of a save with a player>]

A new map has no player, so per-player settings are then tried through settings.player_default only. The bridge's port is
--port, the game's +1, RCON's +2. Prints one PASS, FAIL or NOT RUN line per question.
"""
import argparse
import json
import pathlib
import shutil
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import safe_delete  # noqa: E402
from scratch_server import DEFAULT_MOD_DIR, ScratchServer  # noqa: E402

MOD = "f3d-settings-probe"
SETTINGS = """data:extend({
  { type = "int-setting", name = "zp-count", setting_type = "runtime-global", default_value = 5, minimum_value = 1, maximum_value = 9 },
  { type = "string-setting", name = "zp-text", setting_type = "runtime-global", default_value = "x" },
  { type = "string-setting", name = "zp-mode", setting_type = "runtime-global", default_value = "slow", allowed_values = { "slow", "fast" } },
  { type = "bool-setting", name = "zp-hidden", setting_type = "runtime-global", default_value = true, hidden = true },
  { type = "color-setting", name = "zp-tint", setting_type = "runtime-per-user", default_value = { r = 1, g = 0, b = 0, a = 1 } },
  { type = "bool-setting", name = "zp-start", setting_type = "startup", default_value = false },
})
"""
# The mod corrects one value at once, as mods may.
CONTROL = """script.on_event(defines.events.on_runtime_mod_setting_changed, function(e)
  if e.setting == "zp-count" and settings.global["zp-count"].value == 9 then
    settings.global["zp-count"] = { value = 8 }
  end
end)
"""


def write(where: str, name: str, value) -> str:
    """other_mod_settings.gd lua_command."""
    return ("/sc local v = helpers.json_to_table(%s)[1] local ok, err = pcall(function() %s[%s] = {value = v} end) "
            "rcon.print(ok and \"__zran\" or tostring(err))" % (json.dumps(json.dumps([value]), ensure_ascii=False), where, json.dumps(name)))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", type=int, default=34630)
    ap.add_argument("--save", type=pathlib.Path)
    args = ap.parse_args()
    work = pathlib.Path(tempfile.mkdtemp(prefix="zenith-settings-probe-"))
    mod = work / MOD
    mod.mkdir()
    (mod / "info.json").write_text(json.dumps({"name": MOD, "version": "0.1.0", "title": "settings probe", "author": "Zenith",
                                               "factorio_version": "2.1", "dependencies": ["base"]}), encoding="utf-8")
    (mod / "settings.lua").write_text(SETTINGS, encoding="utf-8")
    (mod / "control.lua").write_text(CONTROL, encoding="utf-8")
    save = None
    if args.save:
        save = work / "copy.zip"
        shutil.copyfile(args.save, save)
    server = ScratchServer(mod_dir=DEFAULT_MOD_DIR, extra_mods=[mod], save_path=save, udp_port=args.port, game_port=args.port + 1,
                           rcon_port=args.port + 2, seed=123456)
    fails = 0

    def say(ok: bool, what: str) -> None:
        nonlocal fails
        fails += not ok
        print(("PASS " if ok else "FAIL ") + what)

    def ask(command: str) -> str:
        return server.rcon(command, timeout=20).strip()

    def value(name: str):
        return json.loads(ask("/f3d-setting get " + name)).get("v")

    try:
        server.start(wait_timeout=90)
        listed = json.loads(ask("/f3d-setting list 1"))
        rows = {r["n"]: r for r in listed["l"]}
        print("list:", json.dumps([r for r in listed["l"] if r["m"] == MOD]))
        say(rows["zp-count"]["t"] == "int" and rows["zp-mode"]["a"] == ["slow", "fast"] and rows["zp-start"]["k"] == "startup"
            and "zp-hidden" not in rows, "the list has another mod's settings, without the hidden one")
        first = ask(write("settings.global", "zp-count", 7))
        print("first Lua command answered:", repr(first), "value", value("zp-count"))
        say(first == "" and value("zp-count") == 5, "a save's first Lua command is held back and answers nothing")
        second = ask(write("settings.global", "zp-count", 7))
        say(second == "__zran" and value("zp-count") == 7, f"sent again it writes another mod's map setting: {second!r}, {value('zp-count')}")
        said = ask(write("settings.global", "zp-count", 9))
        say(said == "__zran" and value("zp-count") == 8, f"a value its mod corrects at once: {said!r}, {value('zp-count')}")
        said = ask(write("settings.global", "zp-count", 99))
        print("over the maximum:", repr(said), "value", value("zp-count"))
        said = ask(write("settings.global", "zp-mode", "nope"))
        print("a value that isn't allowed:", repr(said), "value", value("zp-mode"))
        text = "a\"b\\c]] end \u00e4"
        said = ask(write("settings.global", "zp-text", text))
        say(said == "__zran" and value("zp-text") == text, f"text with quotes, backslashes and brackets: {said!r}, {value('zp-text')!r}")
        tint = {"r": 0, "g": 0.5, "b": 1, "a": 1}
        said = ask(write("settings.player_default", "zp-tint", tint))
        print("the default for new players:", repr(said))
        if listed.get("pi"):
            said = ask(write(f"settings.get_player_settings({listed['pi']})", "zp-tint", tint))
            got = value("zp-tint")
            say(said == "__zran" and abs(got["g"] - 0.5) < 0.01 and got["b"] == 1, f"another mod's per-player setting: {said!r}, {got}")
        else:
            print("NOT RUN another mod's per-player setting: no player in this save (--save)")
    except (TimeoutError, ConnectionError, ValueError, KeyError) as err:
        print(f"FAIL {type(err).__name__}: {err}")
        fails += 1
    finally:
        server.cleanup()
        safe_delete.remove_tree(work)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
