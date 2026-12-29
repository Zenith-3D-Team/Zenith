# Bridge test slice 99: an ammo turret's `ts` as before, its magazine's prototype read once per item name.

fresh_world()
say()
tick(6)
lr_me = g.storage.f3d.puppet
lr_x, lr_y = lr_me.position.x, lr_me.position.y
send({"t": "focus", "x": fixed(lr_x), "y": fixed(lr_y), "r": 64})
tick(4)
take()

# Counts, by key, what is read of a turret's ammo stacks.
lua.execute("""
F.lr = {}
local function counted(t)
  return setmetatable({}, { __index = function(_, k)
    F.lr[k] = (F.lr[k] or 0) + 1
    return t[k]
  end })
end
function F.lr_ammo(e)
  local get = e.get_inventory
  rawset(e, "get_inventory", function(i)
    local inv = get(i)
    return inv and setmetatable({}, { __len = function() return #inv end,
      __index = function(_, k) return counted(inv[k]) end })
  end)
end
""")



def lr_count(key):
    return F.lr[key] or 0


def lr_fired(unit, msgs):
    return [rec[2] for m in of_type(msgs, "ts") for rec in m["l"] if rec[0] == unit]


lr_gun = spawn("gun-turret", lr_x + 6, lr_y + 6, force="player")
lr_mags = F.inventories[lr_gun]["turret_ammo"]
lr_mags.insert(lua.table_from({"name": "firearm-magazine", "count": 10}))
lr_gun.shooting_target = spawn("small-biter", lr_x + 12, lr_y + 6, force="enemy")
alive(130)  # found by the turret search
take()
F.lr_ammo(lr_gun)
lua.execute("F.lr = {}")
alive(60)
take()
check(lr_count("valid_for_read") >= 5, f"reads: the turret's ammo is still looked at every sweep: {lr_count('valid_for_read')}")
check(lr_count("prototype") == 0, f"reads: the magazine's size is not read again: {lr_count('prototype')} prototype reads")
lr_mags[1].count = 9  # a magazine gone: ten rounds
tick(6)
lr_got = lr_fired(lr_gun.unit_number, take())
check(lr_got and max(lr_got) == 1, f"ts: a magazine gone is told within one sweep (6 ticks): {lr_got}")
