# Bridge test slice 26_belt_fullsim_mp.py
# Full-view belt simulation, wave W6: fs_cap is one total shared between the connected full-view clients
# (belt_sim_options.lua fs_cap_share). One client alone may hold all of it; with a second, each holds about an even
# share (what the other doesn't hold, never less than half), the two together within the cap's hysteresis; when the
# second leaves, the first grows back to the whole cap. A client without full-view takes no share.

fresh_world()

fm_bs = g.package.loaded["scripts.belt_sim"]
fm_opts = g.package.loaded["scripts.belt_sim_options"]
F.multiplayer = True

fm_x, fm_y = 20000.5, 20000.5
fm_port = CLIENT_PORT + 9
fm_hello_a = {"t": "hello", "v": 1, "sid": "fm-a", "w": 0, "z": 1, "bl": 1, "bs": 1}
fm_hello_b = {"t": "hello", "v": 1, "sid": "fm-b", "w": 0, "z": 1, "bl": 1, "bs": 1}


def fm_tick(n=1):
    for _ in range(n):
        if int(g.game.tick) % 200 == 0:
            send({**fm_hello_a, "w": 1})
            if fm_b_on:
                send({**fm_hello_b, "w": 1}, port=fm_port)
        tick(1)
        F.take_sent()


def fm_setup(port):
    send({"t": "focus", "x": fixed(fm_x), "y": fixed(fm_y), "r": 64}, port=port)
    send({"t": "bfar", "r": 0, "n": 96, "m": 0}, port=port)
    send({"t": "budget", "u": 2000}, port=port)


g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
g.storage.f3d_bs = lua.table_from({"fs_subs": False})
fm_opts.read_options()

uid = 26000
for gx in range(-12, 13):
    for gy in range(-12, 13):
        belt = spawn("transport-belt", fm_x + 32 * gx, fm_y + 32 * gy, force="player", direction=4)
        F.put_on_belt(belt, 1, "iron-plate", 0.25, uid)
        F.put_on_belt(belt, 1, "iron-plate", 0.75, uid + 1)
        uid += 2

lua.execute(r"""
function F_fm_cap(st)
  local out
  package.loaded["scripts.session"].serve(st, function()
    package.loaded["scripts.belt_sim_options"].read_options()
    out = package.loaded["scripts.belt_sim_options"].cap(6000)
  end)
  return out
end
""")

fm_b_on = False
send(fm_hello_a)
fm_setup(CLIENT_PORT)
lua.execute("storage.f3d.fs_r = 400")
fm_tick(600)
st_a = g.storage.f3d
used_alone = int(st_a.bs.fsu or 0)
check(used_alone > 0 and st_a.bs.edge is None,
      f"fullsim mp: one client alone holds its whole square ({used_alone} items + lanes, edge {st_a.bs.edge})")

# A cap of what one client holds: alone it has it all.
cap = used_alone
fm_bs.option_command(f"fs_cap {cap}")
fm_tick(120)
check(int(g.F_fm_cap(st_a)) == cap, f"fullsim mp: alone, the whole cap ({g.F_fm_cap(st_a)} of {cap})")

# A second client without full-view takes no share.
fm_b_on = True
st_b = None
for _ in range(10):
    send(fm_hello_b, port=fm_port)
    fm_tick(30)
    st_b = g.storage.f3d_extra and g.storage.f3d_extra[fm_port]
    if st_b is not None:
        break
fm_setup(fm_port)
fm_tick(60)
check(st_b is not None and int(g.F_fm_cap(st_a)) == cap, f"fullsim mp: a client without full-view takes no share ({g.F_fm_cap(st_a)})")

# With full-view, the two share it.
st_b.fs_r = 400
fm_tick(1500)
ca, cb = int(g.F_fm_cap(st_a)), int(g.F_fm_cap(st_b))
ua, ub = int(st_a.bs.fsu or 0), int(st_b.bs.fsu or 0)
print(f"  fullsim mp measured: cap {cap}, shares {ca} / {cb}, held {ua} / {ub}, edges {st_a.bs.edge} / {st_b.bs.edge}")
check(ca <= cap and cb <= cap and ca >= cap // 2 - cap // 32 and cb >= cap // 2 - cap // 32 and ca + cb <= cap * 1.1,
      f"fullsim mp: two full-view clients share the cap ({ca} + {cb} of {cap})")
check(ua + ub <= cap * 1.3 and st_a.bs.edge is not None and st_b.bs.edge is not None
      and int(st_a.bs.edge) >= 96 and int(st_b.bs.edge) >= 96,
      f"fullsim mp: together they hold {ua} + {ub} (cap {cap}, hysteresis 1.25), both edges past the draw window")

# The second leaves: the first grows back to all of it.
send({"t": "bye"}, port=fm_port)
fm_b_on = False
fm_tick(3000)
check(int(g.F_fm_cap(st_a)) == cap and st_a.bs.edge is None,
      f"fullsim mp: the other gone, the whole cap again and the whole square ({g.F_fm_cap(st_a)}, edge {st_a.bs.edge})")

lua.execute("storage.f3d.fs_r = nil")
g.storage.f3d_bs = None
fm_opts.read_options()
fm_bs.reset()
