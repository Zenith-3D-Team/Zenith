"""Deleting a folder that holds links never deletes the links' targets (tools/safe_delete.py and its users).

Builds a temp target folder and a temp "server data" folder whose mods/ links to it (a junction on Windows,
the way server/run-server.ps1 and the menu link the bridge mod; a symlink elsewhere), runs each cleanup and
checks the target still has its files. All in a temp folder; nothing of the repo or the player's is touched.
"""
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
import safe_delete  # noqa: E402

WINDOWS = os.name == "nt"
failures = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + (f": {detail}" if detail and not ok else ""), flush=True)
    if not ok:
        failures.append(name)


def link(at: pathlib.Path, to: pathlib.Path):
    at.parent.mkdir(parents=True, exist_ok=True)
    if WINDOWS:
        subprocess.run(["cmd", "/c", "mklink", "/J", str(at), str(to)], check=True, capture_output=True)
    else:
        os.symlink(to, at, target_is_directory=True)
    assert safe_delete.is_link(at), at


def make_target(base: pathlib.Path, name="target") -> pathlib.Path:
    t = base / name
    (t / "scripts").mkdir(parents=True)
    (t / "control.lua").write_text("-- control\n", encoding="utf-8")
    (t / "scripts" / "belt_sim.lua").write_text("-- belts\n", encoding="utf-8")
    return t


def intact(t: pathlib.Path) -> bool:
    return (t / "control.lua").is_file() and (t / "scripts" / "belt_sim.lua").is_file()


def main():
    with tempfile.TemporaryDirectory(prefix="zenith-safe-delete-") as tmp:
        base = pathlib.Path(tmp)

        # 1. A data folder with a linked mod (and one link deeper down), deleted whole.
        t = make_target(base, "t1")
        data = base / "data1"
        (data / "saves").mkdir(parents=True)
        (data / "saves" / "a.zip").write_bytes(b"zip")
        link(data / "mods" / "factorio-3d-bridge", t)
        link(data / "deep" / "er" / "again", t)
        safe_delete.remove_tree(data)
        check("remove_tree: the folder is gone", not os.path.lexists(data))
        check("remove_tree: the linked target keeps its files", intact(t))

        # 2. The path itself is the link.
        t = make_target(base, "t2")
        lk = base / "lk2"
        link(lk, t)
        safe_delete.remove_tree(lk)
        check("remove_tree on a link: the link is gone", not os.path.lexists(lk))
        check("remove_tree on a link: the target keeps its files", intact(t))

        # 3. A broken link (its target moved or deleted) is removed too.
        t = make_target(base, "t3")
        lk = base / "lk3"
        link(lk, t)
        shutil.rmtree(t)
        safe_delete.remove_link(lk)
        check("remove_link on a broken link", not os.path.lexists(lk))

        # 4. belt_view_check.sync_mod in a worktree whose server mod is a link to another checkout's mod
        #    with other contents: it must replace the link with a copy, not empty the other checkout.
        import belt_view_check  # noqa: E402
        other = make_target(base, "other-checkout-mod")
        wt = base / "wt"
        src = wt / "mod" / "factorio-3d-bridge"
        src.mkdir(parents=True)
        (src / "control.lua").write_text("-- the worktree's own\n", encoding="utf-8")
        dst = wt / "server" / "data" / "mods" / "factorio-3d-bridge"
        link(dst, other)
        belt_view_check.sync_mod(wt)
        check("sync_mod: the other checkout's mod keeps its files", intact(other)
              and (other / "control.lua").read_text(encoding="utf-8") == "-- control\n")
        check("sync_mod: the server mod is now a link to the worktree's own mod (not a copy)",
              safe_delete.links_to(dst, src) and (dst / "control.lua").read_text(encoding="utf-8") == "-- the worktree's own\n")

        # 4b. alt-broken: a plain copy an older sync_mod left (walk_bench in the main checkout) is replaced by a link,
        #     so the server runs the checkout's mod as it changes (the launchers keep a copy: they rmdir links only).
        safe_delete.remove_tree(dst)
        dst.mkdir(parents=True)
        (dst / "control.lua").write_text("-- a stale copy\n", encoding="utf-8")
        belt_view_check.sync_mod(wt)
        check("sync_mod: a stale copy becomes a link to the worktree's mod", safe_delete.links_to(dst, src))
        (src / "control.lua").write_text("-- edited after\n", encoding="utf-8")
        check("sync_mod: an edit to the worktree's mod is what the server reads",
              (dst / "control.lua").read_text(encoding="utf-8") == "-- edited after\n")
        belt_view_check.sync_mod(wt)
        check("sync_mod: a second run keeps the link", safe_delete.links_to(dst, src) and intact(other))

        if WINDOWS:
            # 5. server/run-server.ps1's and the menu's (server_launcher.gd _unlink) way: rmdir without /s.
            t = make_target(base, "t5")
            lk = base / "data5" / "mods" / "factorio-3d-bridge"
            link(lk, t)
            subprocess.run(["cmd", "/c", "rmdir", str(lk)], capture_output=True)
            check("cmd rmdir (no /s) removes the junction only", not os.path.lexists(lk) and intact(t))

            # 6. The safe pattern for moving folders off a drive: robocopy /MOVE with /XJ skips junctions.
            if shutil.which("robocopy"):
                t = make_target(base, "t6")
                srcdir = base / "move-src"
                (srcdir / "clips").mkdir(parents=True)
                (srcdir / "clips" / "a.mp4").write_bytes(b"x")
                link(srcdir / "srv" / "mods" / "factorio-3d-bridge", t)
                r = subprocess.run(["robocopy", str(srcdir), str(base / "move-dst"), "/MOVE", "/E", "/XJ",
                                    "/R:0", "/W:0", "/NFL", "/NDL", "/NP"], capture_output=True)
                check("robocopy /MOVE /XJ: the junction's target keeps its files", intact(t), f"exit {r.returncode}")
                check("robocopy /MOVE /XJ: the rest moved", (base / "move-dst" / "clips" / "a.mp4").is_file())
                # The junction stays behind in the source: remove it as a link before deleting that folder.
                safe_delete.remove_tree(srcdir)
                check("then remove_tree on what is left keeps the target", intact(t) and not srcdir.exists())

            # 7. alt-broken: server/run-server.ps1 (-LinkOnly, no Factorio needed) in a made-up checkout whose server
            #    mods folder holds a plain copy of the bridge (what walk_bench left in the main checkout): the copy is
            #    moved to data/mods-replaced, kept whole, and the mod linked; -KeepModCopy keeps a copy where it is.
            repo = pathlib.Path(__file__).resolve().parent.parent
            co = base / "checkout7"
            (co / "server").mkdir(parents=True)
            shutil.copy2(repo / "server" / "run-server.ps1", co / "server" / "run-server.ps1")
            mod = make_target(co / "mod", "factorio-3d-bridge")
            stale = co / "server" / "data" / "mods" / "factorio-3d-bridge"
            stale.mkdir(parents=True)
            (stale / "control.lua").write_text("-- a stale copy\n", encoding="utf-8")

            def run_server(*extra):
                return subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                                       str(co / "server" / "run-server.ps1"), "-LinkOnly", *extra],
                                      capture_output=True, text=True, timeout=60)

            r = run_server("-KeepModCopy")
            check("run-server.ps1 -KeepModCopy: the copy stays (the old behaviour)",
                  r.returncode == 0 and not safe_delete.is_link(stale)
                  and (stale / "control.lua").read_text(encoding="utf-8") == "-- a stale copy\n", r.stdout + r.stderr)
            r = run_server()
            aside = co / "server" / "data" / "mods-replaced" / "factorio-3d-bridge-1"
            check("run-server.ps1: a copy of the bridge in data/mods becomes a link to the checkout's mod",
                  r.returncode == 0 and safe_delete.links_to(stale, mod), r.stdout + r.stderr)
            check("run-server.ps1: the copy moved whole to data/mods-replaced",
                  (aside / "control.lua").read_text(encoding="utf-8") == "-- a stale copy\n" if aside.is_dir() else False)
            r = run_server()
            check("run-server.ps1: a second start keeps the link and moves nothing",
                  r.returncode == 0 and safe_delete.links_to(stale, mod) and intact(mod)
                  and not (aside.parent / "factorio-3d-bridge-2").exists(), r.stdout + r.stderr)

    print(f"{'FAILED: ' + ', '.join(failures) if failures else 'all passed'}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
