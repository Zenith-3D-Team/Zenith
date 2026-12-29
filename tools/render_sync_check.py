#!/usr/bin/env python3
"""render_sync_check.py: does the client make the main thread wait for the render thread?

With "Render on a separate thread" (thread model 2) every RenderingServer call that returns something
(`Mesh.surface_get_arrays`, `Texture2D.get_image`, `get_instance_shader_parameter`, a MultiMesh's `buffer` or
`get_instance_*` read, ...) makes the main thread wait for the render thread's whole frame (10-15 ms;
art-src perf-rd-render). Two checks:

  --static (the default; check.py's fast suite): the scripts that had such reads (perf-w3-render, R1) keep
      them behind `--render-reads=old` (or the CPU-copy switches before it) or in load-time-only code marked
      "A renderer read". A new direct read in them fails.
      It also lists the materials copied with `duplicate()` on the play-time scripts (world/, fx/, ui/, player/,
      net/, addons/): a ShaderMaterial's copy reads every shader parameter back from the renderer (one round trip
      each: cliff_wall.gd's one copy was 87 waits, walk-stutter-rd2). Listed only (walk task 2 replaces them with
      RenderReads.copy_material); `--strict` fails on them too. A copy next to a GUARDS mark is not listed, nor
      a BaseMaterial3D's (StandardMaterial3D, ORMMaterial3D): its properties live on the scene side, so its
      duplicate() asks the renderer nothing (Godot's material.cpp: only ShaderMaterial's property list does).
  --run (check.py's godot suite): the mock's busy base on scratch ports, the client headless and muted on
      Godot's editor build (the console exe) with `--render-thread separate`, Alt-mode on, a belt in hand (its
      placement preview), an assembling machine's window with its 3D preview open, and the stutter probe's
      short walk. Godot's editor build prints "Call to <fn> causing RenderingServer synchronizations on every
      frame" when a blocking call repeats over more than 5 frames in a row (server_wrap_mt_common.h): any such
      line, or "can only be called from the render thread", fails. Headless still runs the (dummy) renderer
      on its own thread, so no window is needed. It catches per-frame reads only, not one now and then.
      APPDATA is moved into the run folder. The client runs "as shipped" (tools/test_profile.py: the Zenith
      pack, the release's add-ons, a fresh settings file; the pack's one unpacked copy is shared with every
      profile run through --pack-cache, so nothing unpacks into the run folder), so this run is also the
      suite's "does the shipped set start clean" check: a script error, or an add-on of the profile that did
      not start (the client's [profile] line), fails it. `--bare` runs without them. Only the processes it
      starts are stopped.

  python tools/render_sync_check.py [--static [--strict]] [--run [--godot <exe>] [--port 37320] [--profile shipped|bare | --bare]]
"""
from __future__ import annotations

import argparse
import os
import pathlib
import re
import subprocess
import sys
import time

REPO = pathlib.Path(__file__).resolve().parent.parent
EXIT_NOT_RUN = 75  # (check.py lists the check as NOT RUN)
SCRIPTS = REPO / "client" / "scripts"

# perf-w3-render's files (perf-rd-render plan R1): each blocking read in them is behind a switch or marked.
FILES = [
    "ui/factorio/model_preview.gd",
    "world/ghosts.gd",
    "world/render_warm.gd",
    "world/pipe_covers.gd",
    "world/decoratives.gd",
    "world/sprite_standins.gd",
    "world/model_library.gd",
    "world/terrain_textures.gd",
    "world/chunk_view.gd",
]
BLOCKING = re.compile(
    r"\.get_image\(\)|get_faces\(|get_shader_uniform_list\(|get_instance_shader_parameter\(|"
    r"\.get_instance_(transform|color|custom_data)\(|get_layer_data\(|surface_get_arrays\(|"
    r":= *\w+\.buffer\s*$|multimesh_get_buffer|global_shader_parameter_get|material_get_param\("
)
# A read is allowed when one of these is on its line or the few lines before it: the old way behind
# --render-reads=old (RenderReads.old, ChunkView.lod_no_readback) or --lod-cpu-copy=off, or a load-time read
# marked "A renderer read" with its reason.
GUARDS = ("--render-reads=old", "RenderReads.old", "lod_no_readback", "lod_cpu_copy", "A renderer read")
LOOK_BACK = 8

SYNC_PATTERNS = ("causing RenderingServer synchronizations", "can only be called from the render thread")


def static_scan(files: list[str] | None = None) -> list[str]:
    """[file:line: text] of blocking reads with no guard."""
    bad = []
    for rel in files or FILES:
        path = SCRIPTS / rel
        lines = path.read_text(encoding="utf-8").splitlines()
        for i, line in enumerate(lines):
            code = line.split("#", 1)[0] if not line.lstrip().startswith("##") else ""
            if not BLOCKING.search(code):
                continue
            near = "\n".join(lines[max(0, i - LOOK_BACK):i + 1])
            if not any(g in near for g in GUARDS):
                bad.append(f"{rel}:{i + 1}: {line.strip()}")
    return bad


# Play-time script folders (menu/ and debug/ run at the menu or by hand) and how a material copy is told apart:
# an inline cast `(x as ShaderMaterial).duplicate()`, a result cast `.duplicate() as ShaderMaterial`, a receiver
# that is a material getter (`material_override`, `get_active_material(i)`, ...), or a name declared in the file
# with a material type (`x: ShaderMaterial`, `x := ... as StandardMaterial3D`, `x := ShaderMaterial.new()`,
# `x := mi.get_active_material(i)`).
HOT_DIRS = ("world", "fx", "ui", "player", "net", "addons")
_DUP = re.compile(r"(\((?P<expr>[^()]*?)\s+as\s+(?P<cast>\w+)\)|(?P<name>[A-Za-z_][\w.]*(?:\([^()]*\))?))"
                  r"\.duplicate\((?:true|false)?\)(?:\s+as\s+(?P<result>\w+))?")
_GETTER = re.compile(r"(material(_override|_overlay)?|get_(active|surface_override)_material\([^()]*\)|"
                     r"surface_get_material\([^()]*\))$")


def _is_material(type_name: str | None) -> bool:
    return bool(type_name) and type_name.endswith(("Material", "Material3D"))


# Copies with no renderer read: BaseMaterial3D keeps every property on the scene side (material.cpp: only
# ShaderMaterial::_get_property_list asks the RenderingServer, for the shader's uniforms and their defaults).
SCENE_SIDE = ("BaseMaterial3D", "StandardMaterial3D", "ORMMaterial3D")


def _declared_material(name: str, text: str) -> str | None:
    """The material type `name` is declared with in `text` (or "Material" for a getter's result), else None."""
    n = re.escape(name)
    for pat in (rf"\b{n}\s*:\s*(\w+)", rf"\b{n}\s*:?=\s*[^\n]*\bas\s+(\w+)\s*$", rf"\b{n}\s*:?=\s*(\w+)\.new\("):
        m = re.search(pat, text, re.M)
        if m and _is_material(m.group(1)):
            return m.group(1)
    if re.search(rf"\b{n}\s*:?=\s*[^\n]*(get_(active|surface_override)_material\(|\.material_override\b)", text):
        return "Material"
    return None


def _scene_side_receiver(m: re.Match, lines: list[str], i: int) -> bool:
    """Whether the copied material itself is a BaseMaterial3D (SCENE_SIDE): by its inline cast, or by the last
    declaration of the receiver's name above line `i`. Never by the result's cast (`x.duplicate() as
    BaseMaterial3D` says nothing about what `x` is), nor by a declaration further down or elsewhere."""
    if m.group("cast"):
        return m.group("cast") in SCENE_SIDE
    name = m.group("name") or ""
    last = name.split(".")[-1]
    if not re.fullmatch(r"\w+", last) or _GETTER.search(name):
        return False
    n = re.escape(last)
    typed_at = re.compile(r"\b" + n + r"\s*:\s*(\w+)")  # `var x: T`, a parameter or a `for x: T in`
    decl_at = re.compile(r"\bvar\s+" + n + r"\s*:?=\s*(.*)$")  # `var x := ...`
    for line in reversed(lines[:i + 1]):
        code = line.split("#", 1)[0]
        t = typed_at.search(code)
        if t is not None and _is_material(t.group(1)):
            return t.group(1) in SCENE_SIDE
        d = decl_at.search(code)
        if d is None:
            continue
        cast = re.search(r"\bas\s+(\w+)\s*$", d.group(1))
        new = re.match(r"\s*(\w+)\.new\(", d.group(1))
        found = cast.group(1) if cast else (new.group(1) if new else None)
        return found in SCENE_SIDE
    return False


def material_duplicates(dirs: tuple[str, ...] = HOT_DIRS, root: pathlib.Path | None = None) -> list[str]:
    """[file:line: kind: text] of materials copied with duplicate() in the play-time scripts, unguarded."""
    base = root or SCRIPTS
    out = []
    for d in dirs:
        for path in sorted((base / d).rglob("*.gd")):
            text = path.read_text(encoding="utf-8")
            lines = text.splitlines()
            rel = path.relative_to(base).as_posix()
            for i, line in enumerate(lines):
                code = line.split("#", 1)[0] if not line.lstrip().startswith("##") else ""
                for m in _DUP.finditer(code):
                    kind = None
                    if m.group("cast"):
                        kind = m.group("cast") if _is_material(m.group("cast")) else None
                    if kind is None and _is_material(m.group("result")):
                        kind = m.group("result")
                    if kind is None and m.group("name"):
                        name = m.group("name")
                        if _GETTER.search(name):
                            kind = "Material"
                        elif re.fullmatch(r"\w+", name.split(".")[-1]):
                            kind = _declared_material(name.split(".")[-1], text)
                    if kind is None or _scene_side_receiver(m, lines, i):
                        continue
                    near = "\n".join(lines[max(0, i - LOOK_BACK):i + 1])
                    if any(g in near for g in GUARDS):
                        continue
                    out.append(f"{rel}:{i + 1}: {kind}: {line.strip()}")
                    break
    return out


def free_mb() -> float:
    if os.name != "nt":
        return 1e9
    out = subprocess.run(["powershell", "-NoProfile", "-Command",
                          "(Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory"],
                         capture_output=True, text=True, creationflags=subprocess.CREATE_NO_WINDOW).stdout.strip()
    try:
        return int(out) / 1024
    except ValueError:
        return 0.0


def profile_problems(profile: dict, text: str) -> list[str]:
    """What the client's [profile] line says against the profile asked for: add-ons that did not start."""
    line = next((ln.strip() for ln in text.splitlines() if ln.startswith("[profile]")), "")
    if not line:
        return ["no [profile] line: the client did not get through main.gd's start"]
    out = []
    if "NOT STARTED:" in line:
        out.append("add-on not started: " + line.split("NOT STARTED:", 1)[1].split("; look:", 1)[0].strip())
    packs = line.split("packs:", 1)[1].split("; add-ons:", 1)[0] if "packs:" in line else ""
    for pk in profile.get("packs", []):
        if f"{pk['name']} (" not in packs:
            out.append(f"the {pk['name']} pack is not in use")
    running = line.split("add-ons:", 1)[1].split(";", 1)[0] if "add-ons:" in line else ""
    running_set = {r.strip() for r in running.split(",")}
    for a in profile.get("addons", []):
        if f"{a['id']} {a['version']}" not in running_set:
            out.append(f"add-on {a['id']} {a['version']} not running")
    return out


def run_check(godot: str, port: int, out_dir: pathlib.Path, seconds: int, min_free_mb: float,
              profile_name: str | None = None) -> int:
    free = free_mb()
    if free < min_free_mb:
        print(f"NOT RUN: render_sync_check, free RAM {free:.0f} MB under {min_free_mb:.0f}")
        return EXIT_NOT_RUN  # (a busy PC is no code fault: not a failure, and not a pass)
    out_dir.mkdir(parents=True, exist_ok=True)
    appdata = out_dir / "appdata"
    appdata.mkdir(exist_ok=True)
    cfg = out_dir / "settings.cfg"
    if cfg.exists():
        cfg.unlink()  # a fresh copy each run: the client saves Alt-mode and other toggles into it
    for old in ("probe.json", "godot.out", "godot.log"):
        (out_dir / old).unlink(missing_ok=True)  # an earlier run's result must never stand for this one
    flags = (subprocess.CREATE_NO_WINDOW | subprocess.BELOW_NORMAL_PRIORITY_CLASS) if os.name == "nt" else 0
    py = sys.executable
    mock_out = open(out_dir / "mock.out", "w")
    mock = subprocess.Popen([py, str(REPO / "tools" / "mock_server.py"), "--busy", "--port", str(port)],
                            stdout=mock_out, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, creationflags=flags,
                            cwd=str(REPO))
    (out_dir / "pids.txt").write_text(f"{mock.pid} mock\n")
    time.sleep(3)
    log = out_dir / "godot.log"
    sys.path.insert(0, str(REPO / "tools"))
    import test_profile  # noqa: E402
    profile = test_profile.resolve(profile_name, REPO, settings_file=cfg)
    print(f"render_sync_check: {profile['line']}", flush=True)
    cmd = [godot, "--headless", "--audio-driver", "Dummy", "--path", str(REPO / "client"), "--log-file", str(log),
           "--render-thread", "separate", "--",
           f"--factorio-port={port}", f"--port={port + 1}", *profile["args"],
           f"--stutter-probe={out_dir / 'probe.json'}@short", "--probe-warmup=12",
           "--alt-mode", "--ui-hold=transport-belt", "--open=assembling-machine-1"]
    env = dict(os.environ, APPDATA=str(appdata))
    out_path = out_dir / "godot.out"
    g_out = open(out_path, "w", encoding="utf-8", errors="replace")
    t0 = time.time()
    g = subprocess.Popen(cmd, stdout=g_out, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, env=env,
                         creationflags=flags)
    with open(out_dir / "pids.txt", "a") as f:
        f.write(f"{g.pid} godot\n")
    stopped, low = "", False
    try:
        while g.poll() is None:
            time.sleep(2)
            if time.time() - t0 > seconds:
                stopped = f"stopped after {seconds} s"
                break
            if free_mb() < 2000:
                stopped, low = "stopped: free RAM under 2000 MB", True
                break
    finally:
        if g.poll() is None:
            g.kill()
        if mock.poll() is None:
            mock.kill()
        g_out.close()
        mock_out.close()
    text = out_path.read_text(encoding="utf-8", errors="replace")
    hits = [ln for ln in text.splitlines() if any(p in ln for p in SYNC_PATTERNS)]
    errors = sum(1 for ln in text.splitlines() if ln.startswith("SCRIPT ERROR"))
    joined = "joined" if "probe" in text.lower() or (out_dir / "probe.json").exists() else "probe output missing"
    print(f"render_sync_check: godot exit {g.returncode}, {time.time() - t0:.0f} s, {joined}, "
          f"{len(hits)} sync warnings, {errors} script errors{', ' + stopped if stopped else ''}")
    for h in hits:
        print("  " + h.strip())
    rc = 1 if hits else 0
    seen = next((ln.strip() for ln in text.splitlines() if ln.startswith("[profile]")), "")
    if seen:
        print("  " + seen)
    for problem in profile_problems(profile, text):
        print("  " + problem)
        rc = 1
    if errors:
        for ln in [ln for ln in text.splitlines() if ln.startswith("SCRIPT ERROR")][:10]:
            print("  " + ln.strip())
        rc = 1
    if low:
        if rc:
            return rc  # (a fault seen before the stop is still a fault)
        print(f"NOT RUN: render_sync_check, {stopped} while the client ran")
        return EXIT_NOT_RUN
    if stopped or g.returncode != 0:
        print(f"  the client didn't end by itself with exit code 0 ({stopped or 'exit code %s' % g.returncode}; see godot.out)")
        rc = 1
    if not (out_dir / "probe.json").exists():
        print("  the stutter probe wrote nothing: the client didn't get through the walk (see godot.out)")
        return 1
    return rc


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--static", action="store_true", help="scan the scripts (the default with no --run)")
    ap.add_argument("--strict", action="store_true",
                    help="--static also fails on material copies with duplicate() (listed otherwise)")
    ap.add_argument("--run", action="store_true", help="run the client headless with the render thread")
    ap.add_argument("--godot", help="Godot's editor console build (default: check.py's)")
    ap.add_argument("--port", type=int, default=37320)
    ap.add_argument("--seconds", type=int, default=300)
    ap.add_argument("--min-free-mb", type=float, default=4500.0)
    ap.add_argument("--out", help="run folder (default art-src/check-logs/render_sync)")
    ap.add_argument("--profile", choices=("shipped", "bare"), default=None,
                    help="the client as shipped (default; $ZENITH_TEST_PROFILE changes it) or bare (tools/test_profile.py)")
    ap.add_argument("--bare", action="store_true", help="the same as --profile bare")
    args = ap.parse_args()
    rc = 0
    if args.static or not args.run:
        bad = static_scan()
        print(f"render_sync_check --static: {len(FILES)} files, {len(bad)} unguarded renderer reads")
        for b in bad:
            print("  " + b)
        rc = 1 if bad else 0
        dups = material_duplicates()
        print(f"render_sync_check --static: {len(dups)} material copies with duplicate() on play-time scripts"
              f" ({'fail with --strict' if args.strict else 'listed, --strict fails on them'})")
        for d in dups:
            print("  " + d)
        if args.strict and dups:
            rc = 1
    if args.run:
        sys.path.insert(0, str(REPO / "tools"))
        from check import godot_path, main_checkout  # noqa: E402
        godot = args.godot or godot_path()
        if not godot:
            print("render_sync_check: Godot not found (--godot or GODOT)")
            return 2
        out = pathlib.Path(args.out) if args.out else main_checkout() / "art-src" / "check-logs" / "render_sync"
        ran = run_check(godot, args.port, out.resolve(), args.seconds, args.min_free_mb, "bare" if args.bare else args.profile)
        rc = rc if rc and ran == EXIT_NOT_RUN else max(rc, ran)  # (a static scan's failure stands)
    return rc


if __name__ == "__main__":
    sys.exit(main())
