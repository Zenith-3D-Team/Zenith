"""Live check that Factorio's permission groups apply to what a client does (permissions.lua): the Default group, which the
bridge's own character counts as in, loses an input action and gets it back. Puts the groups back as they were."""
from __future__ import annotations

from . import live_lib
from .live_lib import mod_lua, of_type, report


def check_permissions(c, hello):
    if not live_lib.clean_spot(c, hello, half=6):
        report(False, "permissions: no clean spot found", live_lib.SPOT_WHY)
        return
    x, y = int(c.me["x"] // 256) + 2, int(c.me["y"] // 256)

    def allow(action, on):
        mod_lua(f"local p = storage.f3d.puppet.player local g = p and p.permission_group or game.permissions.get_group(0) "
                f"g.set_allows_action(defines.input_action.{action}, {'true' if on else 'false'})")

    def send(cmd):
        c.send(cmd)
        return c.pump(1.0, every=(1.0, hello[1]))

    def chests():
        return int(mod_lua(f"rcon.print(#storage.f3d.puppet.surface.find_entities_filtered({{ position = {{ {x} + 0.5, {y} + 0.5 }}, "
                           f"radius = 0.4, name = 'wooden-chest' }}))") or -1)

    build = {"t": "build", "item": "wooden-chest", "x": x * 256 + 128, "y": y * 256 + 128, "d": 0}
    mod_lua("storage.f3d.puppet.insert({ name = 'wooden-chest', count = 2 })")
    try:
        allow("build", False)
        said = [m for m in of_type(send(build), "msg") if m.get("pm")]
        report(chests() == 0 and said and said[0]["pm"] == ["build"] and said[0].get("rf") == 1,
               "permissions: a group without Build builds nothing from Zenith, and is told so", str(said)[:300])
        perms = of_type(send({"t": "perms"}), "perms")
        report(perms and perms[-1].get("on") == 1 and perms[-1]["me"] != "", "permissions: perms names the group that counts",
               str(perms)[:200])
        allow("build", True)
        said = [m for m in of_type(send(build), "msg") if m.get("pm")]
        report(chests() == 1 and not said, "permissions: with Build again it is built", str(said)[:300])
        allow("start_walking", False)
        before = dict(c.me)
        said = []
        for _ in range(4):
            c.send({"t": "walk", "d": 8})
            said += [m for m in of_type(c.pump(0.15), "msg") if m.get("pm")]
        report(len(said) == 1 and abs(c.me["y"] - before["y"]) < 8, "permissions: a held key is refused once and the character stays",
               f"{said} {before.get('y')} -> {c.me.get('y')}")
    finally:
        allow("build", True)
        allow("start_walking", True)
        mod_lua(f"for _, e in pairs(storage.f3d.puppet.surface.find_entities_filtered({{ position = {{ {x} + 0.5, {y} + 0.5 }}, "
                f"radius = 0.4, name = 'wooden-chest' }})) do e.destroy() end")
    print("INFO permissions: what group 0 doesn't allow by itself: " + mod_lua(
        "local g, out = game.permissions.get_group(0), {} for n, a in pairs(defines.input_action) do "
        "if not g.allows_action(a) then out[#out + 1] = n end end table.sort(out) rcon.print(table.concat(out, ' '))"))
    print("INFO permissions: group 0 is '" + mod_lua("local g = game.permissions.get_group(0) rcon.print(g and g.name or 'none')")
          + "'; players without a group: " + mod_lua("local n = 0 for _, p in pairs(game.players) do if not p.permission_group then "
                                                    "n = n + 1 end end rcon.print(n)"))
