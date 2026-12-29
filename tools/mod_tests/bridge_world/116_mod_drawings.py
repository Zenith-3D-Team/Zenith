# Bridge test slice 116_mod_drawings.py
# Mods' drawings in the world (drawings.lua, hello `dr` 1, `rdr`): sent once, told when removed, nothing without `dr`.

fresh_world()
send({"t": "hello", "v": 1, "sid": "md1", "w": 1, "dr": 1})
tick(20)
send({"t": "sub", "c": [[0, 0]]})
tick(10)
take()
lua.execute("""
md_far = F.add_drawing{ type = "circle", surface = F.surface, radius = 2, target = { position = { x = 5000, y = 5000 } } }
md_text = F.add_drawing{ type = "text", surface = F.surface, text = "hi", target = { position = { x = 1, y = 2 } } }
""")
tick(20)
md_got = of_type(take(), "rdr")
md_added = [rec for m in md_got for rec in m.get("a", [])]
check(len(md_added) == 1 and md_added[0][1] == 1 and md_added[0][-1] == "hi", "drawings: the near text is sent, the far circle isn't")
check(md_added and md_added[0][8:11] == [0, 256, 512], "drawings: the position is in 1/256 tile")
tick(120)
check(not [rec for m in of_type(take(), "rdr") for rec in m.get("a", [])], "drawings: not resent unchanged")
md_id = lua.eval("md_text.id")
lua.execute("md_text.destroy()")
tick(20)
md_del = [i for m in of_type(take(), "rdr") for i in m.get("x", [])]
check(md_del == [md_id], "drawings: a destroyed one is listed in x")

# A drawing for one player, whose character Zenith holds (no c.player then).
fresh_world()
send({"t": "hello", "v": 1, "sid": "md3", "w": 1, "dr": 1})
tick(20)
send({"t": "sub", "c": [[0, 0]]})
tick(10)
take()
md_p = F.make_player(spawn("character", 3.5, 3.5, force="player"))
g.storage.f3d.held_for = md_p.index
lua.globals().md_p = md_p
lua.execute("""
md_mine = F.add_drawing{ type = "text", surface = F.surface, text = "mine", players = { md_p }, time_to_live = 600,
  target = { position = { x = 1, y = 2 } } }
""")
tick(20)
md_added = [rec for m in of_type(take(), "rdr") for rec in m.get("a", [])]
check(len(md_added) == 1, "drawings: one for the held character's player is sent")

fresh_world()
send({"t": "hello", "v": 1, "sid": "md2", "w": 1})
lua.execute('F.add_drawing{ type = "text", surface = F.surface, text = "no", target = { position = { x = 1, y = 2 } } }')
tick(20)
check(not of_type(take(), "rdr"), "drawings: nothing for a client that doesn't say dr")
fresh_world()
