# Bridge test slice 99_belt_join.py
# A player who joins in the middle of a belt update stays in step (../belt_join_scene.py): today's reads, with a stacking
# bonus set by a script and errors in the middle of a read. The other ways to run: 99_belt_join_options.py.
import bridge_harness as bj_harness

fresh_world()
bj_scene = pathlib.Path(bj_harness.__file__).parent / "belt_join_scene.py"
exec(compile(bj_scene.read_text(encoding="utf-8"), str(bj_scene), "exec"), globals())
BJ_BREAKS, bj_joins_of = (globals()["BJ_BREAKS"], globals()["bj_joins_of"])  # (made by the scene)

bj_joins_of("", {"bonus": True, "breaks": BJ_BREAKS})
