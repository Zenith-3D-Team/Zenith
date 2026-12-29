# Bridge test slice 98_kept_objects.py
# Game objects the bridge keeps instead of asking for them every tick (each asked for anew is one more for the
# collector): the surface the client's world shows (world.surface) and each inserter's hand stack (inserters.lua).
# What a kept object can get wrong: the hand's item changing, the inserter removed, replaced or moved, the shown
# surface deleted. Module-local, so a loaded save starts without any.

fresh_world()
send({"t": "hello", "v": 1, "sid": "ko", "w": 1})
tick(3)
take()
ko_world = g.package.loaded["scripts.world"]


def ko_hands(ticks=12):
    send({"t": "focus", "x": 0, "y": 0, "r": 48})
    got = {}
    for i in range(ticks):
        tick(1)
        for m in of_type(take(), "ih"):
            l = m["l"]
            for k in range(0, len(l), 4):
                got[l[k]] = (l[k + 1], l[k + 2], l[k + 3])
    return got


ko_reads = lua.eval("""function(e)
  local d = F.datas[e]  -- (the fake's own table: the entity itself refuses the write)
  local real, n = d.held_stack, { 0 }
  d.held_stack = nil
  local meta = getmetatable(d)
  setmetatable(d, { __index = function(_, k) if k == "held_stack" then n[1] = n[1] + 1 return real end end })
  return n
end""")
a = spawn("inserter", 3.5, 3.5, force="player", direction=4)
F["raise"]("script_raised_built", lua.table_from({"entity": a}))
F.set_hand(a, 3.9, 3.5, "iron-plate")
ko_first = ko_hands(70)
ko_n = ko_reads(a)
F.set_hand(a, 3.1, 3.5, "copper-plate", 2)
ko_own = ko_n[1]  # (set_hand looks at the stack itself)
ko_second = ko_hands(20)
check(a.unit_number in ko_second and ko_second[a.unit_number][2] != ko_first[a.unit_number][2]
      and ko_second[a.unit_number][0] != ko_first[a.unit_number][0],
      f"a kept hand: a new item and place are sent ({ko_first.get(a.unit_number)} -> {ko_second.get(a.unit_number)})")
check(ko_n[1] == ko_own, f"the hand's stack is kept, not asked for again ({ko_n[1] - ko_own} reads in 20 ticks)")

# Replaced (an upgrade: the old one gone, another in its place, holding something else) and moved.
ko_old = a.unit_number
a.destroy()
b = spawn("fast-inserter", 3.5, 3.5, force="player", direction=4)
F["raise"]("script_raised_built", lua.table_from({"entity": b}))
F.set_hand(b, 3.9, 3.5, "iron-gear-wheel")
ko_third = ko_hands(70)
check(ko_old not in ko_third and b.unit_number in ko_third and ko_third[b.unit_number][2] != 0
      and ko_third[b.unit_number][2] != ko_second[ko_old][2],
      f"a replaced inserter: the new one's hand, nothing of the old one's ({ko_third})")
b.teleport(lua.table_from({"x": 7.5, "y": 3.5}))
F.set_hand(b, 7.9, 3.5, "iron-plate")
ko_fourth = ko_hands(70)
check(b.unit_number in ko_fourth and ko_fourth[b.unit_number][0] == ko_world.fixed(7.9)
      and ko_fourth[b.unit_number][2] == ko_first[ko_old][2], f"a moved inserter: its hand where it is now ({ko_fourth})")

# The shown surface: asked for once, and not kept past its deletion.
lua.execute("""
ko_asked = 0
local real = game.get_surface
ko_real_get = real
game.get_surface = function(id) ko_asked = ko_asked + 1 return real(id) end
ko_other = F.make_surface(#F.surface_list + 2, "kept-test")
ko_listed = ko_other
game.get_surface = function(id) ko_asked = ko_asked + 1 if id == ko_other.index then return ko_listed end return real(id) end
storage.f3d.view_si = ko_other.index
""")
for i in range(30):
    ko_surface = ko_world.surface()
check(ko_surface.index == g.ko_other.index and g.ko_asked <= 1,
      f"the viewed surface is kept ({g.ko_asked} asks in 30 calls)")
lua.execute("ko_other.valid = false ko_listed = nil")
check(ko_world.surface().index == 1, "a deleted surface is not given back: the character's instead")
lua.execute("game.get_surface = ko_real_get storage.f3d.view_si = nil")
check(ko_world.surface().index == 1, "the character's surface")
