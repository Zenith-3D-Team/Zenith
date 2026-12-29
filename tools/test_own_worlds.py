"""Every World3D of the client's is made through client/scripts/world/own_world.gd, which waits for the render thread first:
one made beside a frame being drawn can crash Godot 4.8 (that file says how). Reads the sources only, no Godot.
    python tools/test_own_worlds.py [folder ...]    (more folders: add-ons' clones, looked through the same way)
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
HELPER = "client/scripts/world/own_world.gd"
KINDS = {".gd", ".tscn", ".tres", ".cpp", ".h", ".hpp"}
SKIP = {".godot", "tests", "build", ".git", ".claude"}
MAKES = re.compile(r"World3D\s*\.\s*new\b|\bscenario_create\b|own_world_3d\s*=(?!=)(?!\s*false\b)|set_use_own_world_3d\s*\(|"
                   r"set\s*\(\s*&?\"own_world_3d\"|\[sub_resource type=\"World3D\"|instantiate<World3D>|memnew\(World3D\)")


def makes(text: str, kind: str = ".gd") -> list:
    """The lines that make a world, without comments."""
    mark = "#" if kind == ".gd" else ("//" if kind in (".cpp", ".h", ".hpp") else ";")
    found = []
    for number, line in enumerate(text.splitlines(), 1):
        if MAKES.search(line.split(mark, 1)[0]):
            found.append((number, line.strip()))
    return found


def look(folder: pathlib.Path, base: pathlib.Path) -> tuple:
    bad, seen = [], 0
    for path in sorted(folder.rglob("*")):
        if path.suffix not in KINDS or SKIP & set(path.relative_to(folder).parts):
            continue
        name = path.relative_to(base).as_posix()
        if name == HELPER:
            continue
        seen += 1
        for number, line in makes(path.read_text(encoding="utf-8", errors="replace"), path.suffix):
            bad.append("%s:%d: %s" % (name, number, line))
    return bad, seen


def main() -> int:
    fails = 0

    def check(ok: bool, what: str) -> None:
        nonlocal fails
        fails += not ok
        print(("ok   " if ok else "FAIL ") + what)

    bad, seen = look(ROOT / "client", ROOT)
    for line in bad:
        print("  " + line)
    check(not bad and seen > 300, "worlds are made in own_world.gd only (%d files read)" % seen)
    for folder in sys.argv[1:]:
        bad, seen = look(pathlib.Path(folder), pathlib.Path(folder))
        for line in bad:
            print("  " + line)
        check(not bad and seen > 0, "%s: makes no world of its own (%d files read)" % (folder, seen))
    helper = (ROOT / HELPER).read_text(encoding="utf-8")
    bodies = {m.group(1): m.group(2) for m in re.finditer(r"^static func (\w+)\(.*?\n((?:\t.*\n?|\n)+)", helper.replace("\r\n", "\n"), re.M)}
    check("RenderingServer.force_sync()" in bodies.get("_wait", ""), "the helper waits for the render thread")
    for name in ("make", "give"):
        check(bodies.get(name, "").lstrip().startswith("_wait()"), "%s(): the wait comes first" % name)
    made = ["var w := World3D.new()", "vp.own_world_3d = true", "vp.own_world_3d = on", "RenderingServer.scenario_create()", 'vp.set("own_world_3d", true)']
    left = ["# World3D.new()", "vp.own_world_3d = false", "if vp.own_world_3d == true:", "vp.world_3d = get_viewport().find_world_3d()"]
    check(all(makes(line) for line in made) and not any(makes(line) for line in left), "the search itself")
    print("OWN WORLDS FAILS: %d" % fails)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
