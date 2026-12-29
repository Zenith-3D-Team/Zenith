# Bridge test slice 120_hit_fx_swept.py
# The last `afx` times of what was hit and lived don't stay in storage for good.

fresh_world()
send({"t": "hello", "v": 1, "sid": "hf", "w": 1})
tick(3)
send({"t": "focus", "x": 0, "y": 0, "r": 48})
tick(3)
take()
biter = spawn("small-biter", 4.5, 4.5, force="enemy")
lua.eval("""function() storage.f3d.hit_fx_ticks = storage.f3d.hit_fx_ticks or {}
  storage.f3d.hit_fx_ticks[987654] = game.tick - 100 storage.f3d.hit_fx_swept = nil end""")()
F["raise"]("on_entity_damaged", lua.table_from({"entity": biter, "final_damage_amount": 5}))
check(lua.eval("storage.f3d.hit_fx_ticks[987654]") is None, "an old afx time is dropped")
check(lua.eval("function(u) return storage.f3d.hit_fx_ticks[u] end")(biter.unit_number) is not None,
      "the time of the hit just made is kept")
