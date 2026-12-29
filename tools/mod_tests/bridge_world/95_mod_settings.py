# Bridge test slice 95_mod_settings.py
# `/f3d-setting list` and `get` (save_back.lua): every mod's settings for Zenith's Mod settings page.

fresh_world()


def rcon_cmd(name, parameter=""):
    before = len(F.printed)
    F.commands[name](lua.table_from({"name": name, "parameter": parameter}))
    said = [str(l) for l in list(F.printed.values())[before:]]
    return "\n".join(l[5:] for l in said if l.startswith("RCON "))


def console(text):
    send({"t": "cmd", "id": 1, "text": text})


send({"t": "hello", "v": 1, "sid": "ms1", "w": 1})
tick(4)
take()
was = g.settings["global"]["f3d-chunks-per-tick"].value
lua.execute('''F.add_mod_setting({ name = "zz-own", mod = "zz-mod", type = "bool-setting", setting_type = "runtime-per-user", default_value = true })''')
alone = json.loads(rcon_cmd("f3d-setting", "list"))
check("pi" not in alone and alone["l"][0]["d"] is True and "v" not in alone["l"][0], f"setting list: without a player no per-player value: {alone}")
lua.execute('''F.mod_settings["zz-own"] = nil''')
F.make_offline_player(1, "owner", 20.5, 5.5)
rcon_cmd("f3d-player", "owner")
tick(2)

# Every mod's settings, read: by mod and the mods' order, hidden ones left out, a per-player one's value only with a player.
lua.execute("""
local function add(spec) F.add_mod_setting(spec) end
add({ name = "zz-count", mod = "zz-mod", type = "int-setting", setting_type = "runtime-global", default_value = 5, minimum_value = 1, maximum_value = 9, order = "b" })
add({ name = "zz-mode", mod = "zz-mod", type = "string-setting", setting_type = "runtime-global", default_value = "slow", allowed_values = { "slow", "fast" }, order = "a" })
add({ name = "zz-secret", mod = "zz-mod", type = "bool-setting", setting_type = "runtime-global", default_value = true, hidden = true })
add({ name = "aa-big", mod = "aa-mod", type = "bool-setting", setting_type = "startup", default_value = false, localised_name = { "", "Big things" } })
add({ name = "aa-tint", mod = "aa-mod", type = "color-setting", setting_type = "runtime-per-user", default_value = { r = 1, g = 0, b = 0, a = 1 }, order = "z" })
add({ name = "f3d-zenith-button", mod = "factorio-3d-bridge", type = "bool-setting", setting_type = "runtime-per-user", default_value = true })
""")
listed = json.loads(rcon_cmd("f3d-setting", "list 1"))
rows = {r["n"]: r for r in listed["l"]}
check(listed["n"] == 5 and [r["n"] for r in listed["l"]] == ["aa-big", "aa-tint", "f3d-zenith-button", "zz-mode", "zz-count"],
      f"setting list: every mod's, by mod and order, without the hidden one: {listed}")
check(rows["zz-count"] == {"n": "zz-count", "m": "zz-mod", "k": "map", "t": "int", "d": 5, "v": 5, "min": 1, "max": 9}
      and rows["zz-mode"]["a"] == ["slow", "fast"] and rows["aa-big"]["k"] == "startup" and rows["aa-big"]["v"] is False
      and rows["aa-big"]["ln"] == ["", "Big things"], f"setting list: what a row says: {rows}")
check(listed["pi"] == 1 and rows["aa-tint"]["k"] == "player" and rows["aa-tint"]["v"] == {"r": 1, "g": 0, "b": 0, "a": 1},
      f"setting list: a per-player value is the played player's: {listed}")
part = json.loads(rcon_cmd("f3d-setting", "list 4 1"))
check(part["n"] == 5 and [r["n"] for r in part["l"]] == ["zz-mode"] and not json.loads(rcon_cmd("f3d-setting", "list 6"))["l"],
      f"setting list: in pages, empty past the end: {part}")
check(json.loads(rcon_cmd("f3d-setting", "get zz-count"))["v"] == 5 and "no setting" in rcon_cmd("f3d-setting", "get nope"), "setting get: one row")
check(rcon_cmd("f3d-setting", "f3d-zenith-button false") == "" and F.player_settings[1]["f3d-zenith-button"].value is False,
      "setting: the bridge's own per-player one is changed")
rcon_cmd("f3d-setting", "zz-count 7")
check(g.settings["global"]["zz-count"].value == 5, "setting: another mod's isn't written by the bridge")
take()
console("/f3d-setting list 1 2")
console("/f3d-setting f3d-chunks-per-tick 9")
tick(1)
said = [m for m in take() if m["t"] == "cmdr"]
check(len(said) == 2 and [r["n"] for r in json.loads(said[0]["l"][0])["l"]] == ["aa-big", "aa-tint"]
      and g.settings["global"]["f3d-chunks-per-tick"].value == was, f"setting: from a packet the list is read, nothing written: {said}")
fresh_world()
