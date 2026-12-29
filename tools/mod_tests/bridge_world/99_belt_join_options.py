# Bridge test slice 99_belt_join_options.py
# 99_belt_join.py's course at a small budget, and with the older reads (../belt_join_scene.py).
import bridge_harness as bj_harness

fresh_world()
bj_scene = pathlib.Path(bj_harness.__file__).parent / "belt_join_scene.py"
exec(compile(bj_scene.read_text(encoding="utf-8"), str(bj_scene), "exec"), globals())
BJ_BREAKS_OLD, bj_joins_of = (globals()["BJ_BREAKS_OLD"], globals()["bj_joins_of"])  # (made by the scene)

bj_joins_of(", rate level 3 (Hold 60's small budget)", {"level": 3})
bj_joins_of(", det_split, sched_world and opt_034_master off",
            {"options": ("det_split off", "sched_world off", "opt_034_master off"), "breaks": BJ_BREAKS_OLD})
