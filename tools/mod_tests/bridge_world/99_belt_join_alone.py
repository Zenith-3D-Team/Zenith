# Bridge test slice 99_belt_join_alone.py
# The scene of 99_belt_join.py (../belt_join_scene.py) on one peer alone.
import bridge_harness as bj_harness

fresh_world()
bj_scene = pathlib.Path(bj_harness.__file__).parent / "belt_join_scene.py"
exec(compile(bj_scene.read_text(encoding="utf-8"), str(bj_scene), "exec"), globals())
BJ_P2, BeltScene, JoinWorld = (globals()["BJ_P2"], globals()["BeltScene"], globals()["JoinWorld"])  # (made by the scene)

# Two of these straight, one peer alone: 99_belt_join.py's joins don't come to a difference by them.
# (1) A stack inserter's swing says the stacks it puts by the bonus as it is now, also when a script set it since the last.
bj_w = JoinWorld(globals())
bj_s = BeltScene(bj_w, (), 0, 4)
bj_stack = int(bj_s.hands[1][0].unit_number)


def bj_swing(most=400):
    """The belt stack told with the stack inserter's next swing (1: none told), None without a swing."""
    for _ in range(most):
        bj_s.run(1)
        for m in bj_w.of_type("hsw"):
            if any(m["l"][i] == 1 and m["l"][i + 1] == bj_stack for i in range(0, len(m["l"]), 11)):
                told = m.get("bs") or []
                return dict(zip(told[::2], told[1::2])).get(bj_stack, 1)
    return None


bj_told = [bj_swing()]
bj_s.bonus(3)
bj_told.append(bj_swing())
bj_s.bonus(1)
bj_told.append(bj_swing())
check(bj_told == [1, 4, 2], f"belt join: a stack inserter's swings go by the bonus a script set since ({bj_told}, [1, 4, 2] expected)")

# (2) An error in the middle of a walk leaves none of the module's marks: the next tick begins without them, as a joiner does.
BJ_FIND = r"""
-- (From M.tick by the names of what each function uses: { "H", "read_runs", ... }.)
function BJ.upvalue(path)
  local x = package.loaded["scripts.belt_sim"].tick
  for name in path:gmatch("[%w_]+") do
    local y = type(x) == "table" and rawget(x, name) or nil
    for i = 1, type(x) == "function" and 250 or 0 do
      local n, v = debug.getupvalue(x, i)
      if not n then break end
      if n == name then y = v break end
    end
    x = y or error("no " .. name .. " in " .. path)
  end
  return x
end
"""


def bj_marks(options, within, mark):
    """Marks left right after an error at `within`'s first calls, and after the next tick."""
    global bj_w, bj_s
    bj_w = JoinWorld(globals())
    bj_s = BeltScene(bj_w, options)
    lua.execute(BJ_FIND)
    bj_s.run(150)
    marks = g.BJ.upvalue(mark)
    n = lua.eval("function(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end")
    for nth in (1, 2, 3, 4, 5):
        for _ in range(40):
            if within == "rr_walk":
                bj_w.send({"t": "bre", "l": [int(bj_s.r3[11].unit_number) * 8 + 1]}, BJ_P2)
            if bj_s.breaks(within, nth):
                left = n(marks)
                if left:
                    bj_s.run(1)
                    return left, n(marks)
                break
    return 0, None


for bj_opts, bj_in, bj_mark in ((("det_split off", "sched_world off", "opt_034_master off"), "rr_walk", "H read_runs rr_walk rr_seen"), ((), "wake_upstream", "H wake_upstream wu_vis")):
    bj_left, bj_after = bj_marks(bj_opts, bj_in, bj_mark)
    check(bj_left > 0 and bj_after == 0, f"belt join: an error in {bj_in} leaves no marks for the next tick ({bj_mark.split()[-1]}: {bj_left}, then {bj_after})")
