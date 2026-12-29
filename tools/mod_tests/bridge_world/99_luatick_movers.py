# Bridge test slice 99: a mover's `mv` record as before, its type read once per search, not at each send.

fresh_world()
say()
tick(6)
lr_me = g.storage.f3d.puppet
lr_x, lr_y = lr_me.position.x, lr_me.position.y
send({"t": "focus", "x": fixed(lr_x), "y": fixed(lr_y), "r": 64})
tick(4)
take()

# Counts, by key, what is read of an entity's own `type`.
lua.execute("""
F.lr = {}
local function counted(t)
  return setmetatable({}, { __index = function(_, k)
    F.lr[k] = (F.lr[k] or 0) + 1
    return t[k]
  end })
end
function F.lr_type(e)
  local value, mt = e.type, getmetatable(e)
  rawset(e, "type", nil)
  setmetatable(e, { __index = function(t, k)
    if k == "type" then
      F.lr.type = (F.lr.type or 0) + 1
      return value
    end
    local i = mt.__index
    if type(i) == "function" then return i(t, k) end
    return i[k]
  end, __newindex = mt.__newindex })
end
""")


def lr_count(key):
    return F.lr[key] or 0


# Movers: a biter's type is read at its first send after a search, not at each one.
lr_biter = spawn("small-biter", lr_x + 10, lr_y - 8, force="enemy")
alive(60)
take()
F.lr_type(lr_biter)
lr_biter.position = lua.table_from({"x": lr_x + 11, "y": lr_y - 8})
lua.execute("F.lr = {}")
alive(60)
lr_recs = [rec for m in of_type(take(), "mv") for rec in m["l"] if rec[0] == lr_biter.unit_number]
check(lr_recs and lr_recs[-1][2:4] == [fixed(lr_x + 11), fixed(lr_y - 8)], f"mv: the biter's record as before: {lr_recs[-1:]}")
check(lr_count("type") < len(lr_recs), f"reads: fewer type reads than sends: {lr_count('type')} for {len(lr_recs)}")
