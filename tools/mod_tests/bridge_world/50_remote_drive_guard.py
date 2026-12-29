# Bridge test slice 50: remote driving (R4) is refused outside the remote view and never takes over a
# locomotive another driver sits in; no heading mode for a locomotive. (A slice of its own: spawning here
# in slice 02 moved the unit numbers the belt slices' drift timing depends on.)

def same(a, b):  # as slice 08's: Lua objects through lupa compare as Python objects
    return a is not None and b is not None and a.valid and b.valid and a.unit_number == b.unit_number


fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
rg_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
rg_me = g.storage.f3d.puppet
rg_x, rg_y = math.floor(rg_me.position.x / 2) * 2 + 1, math.floor(rg_me.position.y / 2) * 2 + 1
for dx in range(-6, 8, 2):
    spawn("straight-rail", rg_x + 40 + dx, rg_y + 3, force="player", direction=4)
rg_loco = spawn("locomotive", rg_x + 38, rg_y + 3, force="player", orientation=0.25)
take()


def rg_cmd(**kw):
    m = {"t": "drive", "rd": 1, "u": rg_loco.unit_number, "x": fixed(rg_loco.position.x), "y": fixed(rg_loco.position.y),
         "a": 1, "s": 0}
    m.update(kw)
    return m


rg_loco.train.manual_mode = False
# Out of reach and no remote view: refused, nothing made.
send(rg_cmd())
tick(2)
check(rg_loco.get_driver() is None and g.storage.f3d.remote_drive is None and rg_loco.train.manual_mode is False
      and any(m["text"] == "Out of reach" for m in of_type(take(), "msg")),
      "R4: rd=1 without the remote view is refused")
# Someone else in the seat: not taken over, even from the remote view.
rg_other = spawn("character", rg_x + 38, rg_y + 6, force="player")
rg_loco.set_driver(rg_other)
send(rg_cmd(rv=1))
tick(2)
check(same(rg_loco.get_driver(), rg_other) and g.storage.f3d.remote_drive is None and rg_loco.train.manual_mode is False,
      "R4: a locomotive another driver sits in is not taken over by rd=1")
rg_loco.set_driver(None)
take()
# From the remote view: it drives, as plain steering whatever hd says (no heading mode for a locomotive).
send(rg_cmd(rv=1, hd=750))
tick(2)
rg_driver = rg_loco.get_driver()
check(rg_driver is not None and g.storage.f3d.remote_drive is not None and rg_driver.riding_state.acceleration == 1
      and g.storage.f3d.drive.hd is None,
      "R4/R5: remote driving from the remote view works and ignores hd")
send({"t": "drive", "rd": 0, "a": 0, "s": 0})
tick(2)
