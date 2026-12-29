"""tools/test_profile.py: the "as shipped" and bare client arguments, found from a fake main checkout and worktree.

Builds, in a temp folder, a main checkout (git repo with models/Zenith.zip, the release's package.py lists and
in-repo add-ons), a worktree of it (no models/), sibling folders for the outside add-ons, then checks the
arguments with env vars, the git-ignored config and missing parts. Nothing of the repo or the player's is touched.
"""
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
import test_profile as tp  # noqa: E402

failures = []

PACKAGE = '''
IN_REPO_ADDONS = {
    "cinematic-shaders": {"path": "addons-src/cinematic-shaders", "default_on": True},
    "immersive-weather": {"path": "addons-src/immersive-weather", "default_on": True},
    "extra-example": {"path": "addons-src/extra-example", "default_on": False},
}
BUNDLED = [
    {"repo": "someone/Zenith-Cinematic-Camera", "tag": "", "on": True},
    {"repo": "someone/Terrain-Elevation", "tag": "", "on": True},
]
'''


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + (f": {detail}" if detail and not ok else ""), flush=True)
    if not ok:
        failures.append(name)


def git(cwd, *args):
    subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *args], cwd=str(cwd), check=True,
                   capture_output=True)


def addon(folder: pathlib.Path, add_id: str, version: str):
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "addon.json").write_text(json.dumps({"id": add_id, "version": version, "entry": "main.gd"}), encoding="utf-8")


def make_world(base: pathlib.Path):
    main = base / "Main Checkout"  # a space, as on the owner's PC
    (main / "tools" / "release").mkdir(parents=True)
    (main / "tools" / "release" / "package.py").write_text(PACKAGE, encoding="utf-8")
    addon(main / "addons-src" / "cinematic-shaders", "cinematic-shaders", "0.6.3")
    addon(main / "addons-src" / "immersive-weather", "immersive-weather", "0.3.5")
    addon(main / "addons-src" / "extra-example", "extra-example", "0.1.0")
    (main / ".gitignore").write_text("models/\nart-src/\n", encoding="utf-8")
    git(main, "init", "-q")
    git(main, "add", "-A")
    git(main, "commit", "-q", "-m", "init")
    (main / "models").mkdir()
    (main / "models" / "Zenith.zip").write_bytes(b"PK" + b"\0" * 1000)
    wt = base / "wt"
    git(main, "worktree", "add", "-q", str(wt), "-b", "wt")
    addon(base / "Zenith-Cinematic-Camera", "cinematic-camera", "0.3.3")
    addon(base / "Terrain-Elevation", "terrain-elevation", "0.1.12")
    return main, wt


def arg(p, prefix):
    return next((a[len(prefix):] for a in p["args"] if a.startswith(prefix)), None)


def same(a, b) -> bool:
    return os.path.normcase(os.path.realpath(str(a))) == os.path.normcase(os.path.realpath(str(b)))


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="test-profile-") as tmp:
        base = pathlib.Path(tmp).resolve()
        main_repo, wt = make_world(base)
        env: dict = {}
        for name in (tp.ENV_MODELS, tp.ENV_CACHE, tp.ENV_ADDONS, tp.ENV_EXTRA_PACKS):  # tp.main() below reads the real environment
            os.environ.pop(name, None)

        # Main checkout found from the worktree.
        check("main checkout found from a worktree", same(tp.main_checkout(wt), main_repo), str(tp.main_checkout(wt)))
        check("main checkout of the main checkout is itself", same(tp.main_checkout(main_repo), main_repo))

        # Worktree, nothing configured: the main checkout's models, in-repo add-ons from the worktree, siblings.
        p = tp.resolve("shipped", wt, env=env)
        check("shipped from a worktree is complete", p["complete"], str(p["missing"]))
        check("--models-dir is the main checkout's models", same(arg(p, "--models-dir="), main_repo / "models"), str(p["args"]))
        check("only Zenith.zip in models/: models-zenith not created",
              not (main_repo.joinpath(*tp.ZENITH_ONLY_REL)).exists())
        check("--pack-cache shared under the main checkout's art-src",
              same(arg(p, "--pack-cache="), main_repo / "art-src" / "test-profile" / "model-packs"), str(p["args"]))
        addons = (arg(p, "--addons=") or "").split(",")
        check("four add-ons: default_on in-repo + BUNDLED", len(addons) == 4, str(addons))
        check("in-repo add-ons from the checkout under test (the worktree)",
              all(same(a, wt / "addons-src" / n) for a, n in zip(addons[:2], ("cinematic-shaders", "immersive-weather"))), str(addons))
        check("extra-example (default_on False) left out", not any("extra-example" in a for a in addons))
        check("outside add-ons from folders beside the main checkout",
              same(addons[2], base / "Zenith-Cinematic-Camera") and same(addons[3], base / "Terrain-Elevation"), str(addons))
        ids = [(a["id"], a["version"]) for a in p["addons"]]
        check("versions read from addon.json", ids == [("cinematic-shaders", "0.6.3"), ("immersive-weather", "0.3.5"),
                                                         ("cinematic-camera", "0.3.3"), ("terrain-elevation", "0.1.12")], str(ids))
        check("in-repo add-ons carry a commit", all(a["commit"] for a in p["addons"][:2]), str(p["addons"]))
        check("line says shipped, the pack and the add-ons",
              p["line"].startswith("profile: shipped: Zenith pack") and "terrain-elevation 0.1.12" in p["line"], p["line"])
        check("no --no-custom-models or --no-addons in shipped", "--no-custom-models" not in p["args"] and "--no-addons" not in p["args"])

        # The worktree's own models folder wins when it holds anything.
        (wt / "models").mkdir()
        (wt / "models" / "Zenith.zip").write_bytes(b"PK")
        p = tp.resolve("shipped", wt, env=env)
        check("a checkout's own models folder wins", same(arg(p, "--models-dir="), wt / "models"))
        check("a checkout's own models folder keeps the user folder's cache (no shared --pack-cache)",
              arg(p, "--pack-cache=") is None, str(p["args"]))
        p = tp.resolve("shipped", main_repo, env=env)
        check("the main checkout itself keeps the shared --pack-cache",
              same(arg(p, "--pack-cache="), main_repo / "art-src" / "test-profile" / "model-packs"), str(p["args"]))
        (wt / "models" / "Zenith.zip").unlink()
        (wt / "models").rmdir()

        # Env vars.
        other_models = base / "elsewhere" / "models"
        other_models.mkdir(parents=True)
        (other_models / "Zenith.zip").write_bytes(b"PK")
        alt_te = base / "te-copy"
        addon(alt_te, "terrain-elevation", "0.1.99")
        env = {tp.ENV_MODELS: str(other_models), tp.ENV_CACHE: str(base / "cache"), tp.ENV_ADDONS: str(alt_te)}
        p = tp.resolve("shipped", wt, env=env)
        check("ZENITH_MODELS_DIR", same(arg(p, "--models-dir="), other_models))
        check("ZENITH_PACK_CACHE", same(arg(p, "--pack-cache="), base / "cache"))
        check("ZENITH_ADDON_DIRS matched by addon.json's id", any(a["id"] == "terrain-elevation" and a["version"] == "0.1.99"
                                                                  for a in p["addons"]), str(p["addons"]))
        check("ZENITH_ADDON_DIRS leaves the other outside add-on to its sibling",
              any(a["id"] == "cinematic-camera" and a["from"] == "beside the main checkout" for a in p["addons"]))

        # The git-ignored config file.
        cfg_te = base / "te-config"
        addon(cfg_te, "terrain-elevation", "0.1.50")
        (main_repo / "art-src").mkdir(exist_ok=True)
        (main_repo / "art-src" / "test-profile.json").write_text(json.dumps(
            {"models_dir": str(other_models), "pack_cache": str(base / "cfg-cache"), "addons": {"terrain-elevation": str(cfg_te)}}),
            encoding="utf-8")
        p = tp.resolve("shipped", wt, env={})
        check("config models_dir", same(arg(p, "--models-dir="), other_models))
        check("config pack_cache", same(arg(p, "--pack-cache="), base / "cfg-cache"))
        check("config add-on folder", any(a["version"] == "0.1.50" and a["from"] == "config" for a in p["addons"]), str(p["addons"]))
        p = tp.resolve("shipped", wt, env={tp.ENV_ADDONS: str(alt_te)})
        check("env beats config", any(a["version"] == "0.1.99" for a in p["addons"]))
        (main_repo / "art-src" / "test-profile.json").unlink()

        # Extra packs in main/models: isolated into art-src/test-profile/models-zenith/ via hard link.
        zenith_only = main_repo.joinpath(*tp.ZENITH_ONLY_REL)
        (main_repo / "models" / "Cozy").mkdir()
        (main_repo / "models" / "Rustic.zip").write_bytes(b"PK")
        p = tp.resolve("shipped", wt, env={})
        check("extra packs in main/models: --models-dir uses models-zenith/",
              same(arg(p, "--models-dir="), zenith_only), str(p["args"]))
        check("extra packs in main/models: --pack-cache stays on shared pack cache",
              same(arg(p, "--pack-cache="), main_repo / "art-src" / "test-profile" / "model-packs"), str(p["args"]))
        check("extra packs in main/models: Zenith.zip is hard-linked and alone in models-zenith/",
              (zenith_only / "Zenith.zip").is_file()
              and os.path.samefile(main_repo / "models" / "Zenith.zip", zenith_only / "Zenith.zip")
              and [x.name for x in zenith_only.iterdir()] == ["Zenith.zip"])
        check("extra packs recorded sorted in models_excluded and named on line",
              p.get("models_excluded") == ["Cozy", "Rustic.zip"]
              and "excluded packs: Cozy, Rustic.zip" in p["line"], p["line"])
        p_main = tp.resolve("shipped", main_repo, env={})
        check("extra packs when run from main checkout: also uses models-zenith/ + shared cache",
              same(arg(p_main, "--models-dir="), zenith_only)
              and same(arg(p_main, "--pack-cache="), main_repo / "art-src" / "test-profile" / "model-packs"))

        # ZENITH_TEST_EXTRA_PACKS=1 restores full models folder.
        shutil.rmtree(zenith_only)
        p = tp.resolve("shipped", wt, env={tp.ENV_EXTRA_PACKS: "1"})
        check("ZENITH_TEST_EXTRA_PACKS=1 keeps full main/models folder",
              same(arg(p, "--models-dir="), main_repo / "models") and not zenith_only.exists(), str(p["args"]))
        check("ZENITH_TEST_EXTRA_PACKS=1 keeps models_extra and no models_excluded",
              "models_excluded" not in p and p.get("models_extra") == ["Cozy", "Rustic.zip"]
              and "+2 other file(s) in the models folder" in p["line"], p["line"])

        # Explicit ZENITH_MODELS_DIR and config["models_dir"] win unchanged even with extra packs.
        (other_models / "Cozy").mkdir()
        (other_models / "Extra.zip").write_bytes(b"PK")
        p = tp.resolve("shipped", wt, env={tp.ENV_MODELS: str(other_models)})
        check("ZENITH_MODELS_DIR with extra packs stays untouched",
              same(arg(p, "--models-dir="), other_models) and not zenith_only.exists()
              and "models_excluded" not in p and p.get("models_extra") == ["Cozy", "Extra.zip"], p["line"])
        (main_repo / "art-src" / "test-profile.json").write_text(json.dumps({"models_dir": str(other_models)}), encoding="utf-8")
        p = tp.resolve("shipped", wt, env={})
        check("config models_dir with extra packs stays untouched",
              same(arg(p, "--models-dir="), other_models) and not zenith_only.exists()
              and "models_excluded" not in p, p["line"])
        (main_repo / "art-src" / "test-profile.json").unlink()
        (other_models / "Cozy").rmdir()
        (other_models / "Extra.zip").unlink()

        # A worktree's own models/ with extra packs is NOT isolated into the shared folder and keeps the user cache.
        (wt / "models").mkdir()
        (wt / "models" / "Zenith.zip").write_bytes(b"PK")
        (wt / "models" / "Cozy").mkdir()
        p = tp.resolve("shipped", wt, env={})
        check("extra packs in a worktree's own models/: used as is, not isolated",
              same(arg(p, "--models-dir="), wt / "models") and not zenith_only.exists()
              and "models_excluded" not in p and p.get("models_extra") == ["Cozy"]
              and "excluded packs" not in p["line"], p["line"])
        check("extra packs in a worktree's own models/: no shared --pack-cache", arg(p, "--pack-cache=") is None, str(p["args"]))
        shutil.rmtree(wt / "models")

        # Re-linking when source Zenith.zip size or mtime changes.
        p = tp.resolve("shipped", wt, env={})
        src_zip = main_repo / "models" / "Zenith.zip"
        dst_zip = zenith_only / "Zenith.zip"
        check("initial link matches source", os.path.samefile(src_zip, dst_zip))
        tmp_zip = base / "new_zenith.zip"
        tmp_zip.write_bytes(b"PK" + b"\1" * 2048)
        os.replace(tmp_zip, src_zip)
        tp.resolve("shipped", wt, env={})
        check("re-links when source size changes",
              os.path.samefile(src_zip, dst_zip) and dst_zip.stat().st_size == 2050)
        old_st = src_zip.stat()
        tmp_zip.write_bytes(b"PK" + b"\2" * 2048)
        os.utime(tmp_zip, (old_st.st_atime, old_st.st_mtime + 10))
        os.replace(tmp_zip, src_zip)
        tp.resolve("shipped", wt, env={})
        check("re-links when source mtime changes (same size)",
              os.path.samefile(src_zip, dst_zip) and dst_zip.read_bytes() == b"PK" + b"\2" * 2048)

        # _ensure_zenith_only_dir: no-op twice, stale replaced, failed replace keeps the old file, threaded race.
        sd = base / "ens"
        sd.mkdir()
        esrc = sd / "src.zip"
        esrc.write_bytes(b"PK" + b"" * 500)
        edst_dir = sd / "dst"
        tp._ensure_zenith_only_dir(esrc, edst_dir)
        ez = edst_dir / "Zenith.zip"
        ino = ez.stat().st_ino
        tp._ensure_zenith_only_dir(esrc, edst_dir)
        check("ensure: second call is a no-op", ez.stat().st_ino == ino and os.path.samefile(esrc, ez)
              and [x.name for x in edst_dir.iterdir()] == ["Zenith.zip"])
        ez.unlink()
        ez.write_bytes(b"stale")
        tp._ensure_zenith_only_dir(esrc, edst_dir)
        check("ensure: a stale destination is replaced", ez.read_bytes() == esrc.read_bytes()
              and [x.name for x in edst_dir.iterdir()] == ["Zenith.zip"])
        ez.unlink()
        ez.write_bytes(b"stale")
        real_replace = tp.os.replace

        def deny_replace(_a, _b):
            raise PermissionError("in use")

        tp.os.replace = deny_replace
        try:
            tp._ensure_zenith_only_dir(esrc, edst_dir)
        finally:
            tp.os.replace = real_replace
        check("ensure: a refused replace keeps the old file and leaves no temp",
              ez.read_bytes() == b"stale" and [x.name for x in edst_dir.iterdir()] == ["Zenith.zip"],
              str([x.name for x in edst_dir.iterdir()]))
        import threading
        ez.unlink()
        errs = []

        def worker():
            try:
                tp._ensure_zenith_only_dir(esrc, edst_dir)
            except BaseException as e:  # noqa: BLE001
                errs.append(repr(e))

        threads = [threading.Thread(target=worker) for _ in range(8)]
        for th in threads:
            th.start()
        for th in threads:
            th.join()
        check("ensure: 8 threads at once: no exception, one valid file",
              not errs and ez.read_bytes() == esrc.read_bytes() and [x.name for x in edst_dir.iterdir()] == ["Zenith.zip"],
              f"{errs} {[x.name for x in edst_dir.iterdir()]}")
        # Fallback to shutil.copy2 when os.link raises OSError, and refresh on size/mtime drift without unnecessary copies.
        shutil.rmtree(zenith_only)
        real_link = tp.os.link
        real_copy2 = tp.shutil.copy2
        copy_calls = [0]

        def fail_link(_src, _dst):
            raise OSError("hard link unsupported")

        def counted_copy2(s, d):
            copy_calls[0] += 1
            return real_copy2(s, d)

        tp.os.link = fail_link
        tp.shutil.copy2 = counted_copy2
        try:
            tp.resolve("shipped", wt, env={})
            check("fallback copy when os.link raises OSError",
                  dst_zip.is_file() and not os.path.samefile(src_zip, dst_zip)
                  and dst_zip.read_bytes() == src_zip.read_bytes() and copy_calls[0] == 1)
            tp.resolve("shipped", wt, env={})
            check("fallback copy skips re-copy when size and mtime match", copy_calls[0] == 1, str(copy_calls[0]))
            src_zip.write_bytes(b"PK" + b"\3" * 3000)
            tp.resolve("shipped", wt, env={})
            check("fallback copy refreshes when source size changes",
                  copy_calls[0] == 2 and dst_zip.read_bytes() == src_zip.read_bytes())
            cur_st = src_zip.stat()
            src_zip.write_bytes(b"PK" + b"\4" * 3000)
            os.utime(src_zip, (cur_st.st_atime, cur_st.st_mtime + 15))
            tp.resolve("shipped", wt, env={})
            check("fallback copy refreshes when source mtime changes (same size)",
                  copy_calls[0] == 3 and dst_zip.read_bytes() == src_zip.read_bytes())
        finally:
            tp.os.link = real_link
            tp.shutil.copy2 = real_copy2

        # Folder with extra files but no Zenith.zip reports missing Zenith pack cleanly.
        shutil.rmtree(zenith_only)
        src_zip.unlink()
        p = tp.resolve("shipped", wt, env={})
        check("extra files without Zenith.zip: incomplete and missing reported cleanly",
              not p["complete"] and not p.get("zenith") and "no Zenith.zip in the models folder" in p["missing"]
              and not zenith_only.exists() and "models_excluded" not in p, str(p))
        try:
            tp.for_tool("shipped", wt, env={})
            check("extra files without Zenith.zip: for_tool stops cleanly", False)
        except SystemExit as e:
            check("extra files without Zenith.zip: for_tool stops cleanly", "Zenith" in str(e), str(e))
        (main_repo / "models" / "Cozy").rmdir()
        (main_repo / "models" / "Rustic.zip").unlink()

        # Missing parts: incomplete, never raises.
        (main_repo / "models").rmdir()
        (base / "Terrain-Elevation" / "addon.json").unlink()
        p = tp.resolve("shipped", wt, env={})
        check("missing pack and add-on: incomplete", not p["complete"] and "no Zenith pack" in p["missing"]
              and "no terrain-elevation" in p["missing"], str(p["missing"]))
        check("incomplete line names what is missing", "incomplete: no Zenith pack, no terrain-elevation" in p["line"], p["line"])
        check("no --models-dir without a pack", arg(p, "--models-dir=") is None)
        check("the rest still given", len((arg(p, "--addons=") or "").split(",")) == 3, str(p["args"]))
        r = tp.main(["--repo", str(wt), "--line"])
        check("command line: incomplete exits 0", r == 0)
        r = tp.main(["--repo", str(wt), "--line", "--require-full"])
        check("--require-full: incomplete exits 1", r == 1)

        # No git at all (a copied folder): the folder itself is its main checkout, nothing raises.
        lone = base / "lone"
        (lone / "tools" / "release").mkdir(parents=True)
        p = tp.resolve("shipped", lone, env={})
        check("no git and no lists: incomplete, no raise", not p["complete"], str(p["missing"]))

        # Bare, and the profile override (the pack from ZENITH_MODELS_DIR: the main checkout's is gone by now).
        penv = {tp.ENV_MODELS: str(other_models), tp.ENV_CACHE: str(base / "cache")}
        p = tp.resolve("bare", wt, env=penv)
        check("bare keeps the Zenith pack's folder and drops add-ons", "--no-addons" in p["args"]
              and "--no-custom-models" not in p["args"] and any(x.startswith("--models-dir=") for x in p["args"]), str(p["args"]))
        p = tp.resolve("builtin", wt, env={})
        check("builtin: the old bare (no Zenith pack)", p["args"] == ["--no-custom-models", "--no-addons"], str(p["args"]))
        p = tp.resolve(None, wt, env={tp.ENV_PROFILE: "bare"})
        check("ZENITH_TEST_PROFILE=bare changes the default", p["profile"] == "bare")
        p = tp.resolve("shipped", wt, env={tp.ENV_PROFILE: "bare"})
        check("an explicit profile wins over ZENITH_TEST_PROFILE", p["profile"] == "shipped")
        p = tp.resolve(None, wt, env={tp.ENV_PROFILE: "nonsense"})
        check("an unknown ZENITH_TEST_PROFILE falls back to shipped", p["profile"] == "shipped")
        try:
            tp.resolve("nonsense", wt, env={})
            check("an unknown explicit profile raises", False)
        except ValueError:
            check("an unknown explicit profile raises", True)

        # Settings file: given as an argument, made fresh.
        cfg = base / "run" / "settings.cfg"
        cfg.parent.mkdir()
        cfg.write_text("[graphics]\nlook=\"cinematic\"\n", encoding="utf-8")
        tp.fresh_settings(cfg)
        check("fresh_settings removes an old file", not cfg.exists())
        p = tp.resolve("bare", wt, env=penv, settings_file=cfg)
        check("--settings-file given first", p["args"][0] == f"--settings-file={cfg.as_posix()}", str(p["args"]))

        # A tool's own add-ons (a soak driver) join the profile's; bare then loads only them.
        drv = base / "driver"
        p = tp.for_tool("shipped", wt, extra_addons=[drv], env=penv)
        adds = [x for x in p["args"] if x.startswith("--addons=")]
        check("for_tool: one --addons= with the tool's own last", len(adds) == 1 and adds[0].endswith("/driver"), str(p["args"]))
        check("for_tool: line says the tool's own", "(+1 of the tool's own)" in p["line"], p["line"])
        p = tp.for_tool("bare", wt, extra_addons=[drv], env=penv)
        check("for_tool bare + driver: no --no-addons, only the driver",
              "--no-addons" not in p["args"] and p["args"][-1] == "--addons=" + drv.as_posix()
              and "--no-custom-models" not in p["args"], str(p["args"]))
        p = tp.for_tool("bare", wt, env=penv)
        check("for_tool bare alone: the pack, no add-ons", "--no-addons" in p["args"]
              and any(x.startswith("--models-dir=") for x in p["args"]), str(p["args"]))
        # No Zenith pack: a measured run stops, unless the packaging escape is given.
        nopack = base / "nopack"
        (nopack / "tools" / "release").mkdir(parents=True)
        try:
            tp.for_tool("bare", nopack, env={})
            check("for_tool without the Zenith pack stops the tool", False)
        except SystemExit as e:
            check("for_tool without the Zenith pack stops the tool", "Zenith" in str(e), str(e))
        p = tp.for_tool("bare", nopack, env={}, allow_no_zenith_pack=True)
        check("--allow-no-zenith-pack lets it run", not p.get("zenith"))
        # The client's own [profile] line after a run.
        check("client line with the Zenith pack", tp.zenith_in_client_log(
            "x\n[profile] packs: Zenith (108), FUE5 (142); add-ons: none\n") is True)
        check("client line without it", tp.zenith_in_client_log(
            "[profile] packs: FUE5 (142), Wube3DP (94), Placeholders (378), Factorio (369); add-ons: none\n") is False)
        check("no client line", tp.zenith_in_client_log("nothing\n") is None)
        lg = base / "godot.log"
        lg.write_text("[profile] packs: FUE5 (142), Placeholders (378); add-ons: none\n", encoding="utf-8")
        try:
            tp.require_zenith_in_log(lg)
            check("require_zenith_in_log fails a run without the pack", False)
        except SystemExit:
            check("require_zenith_in_log fails a run without the pack", True)
        check("require_zenith_in_log with allow", "FUE5" in tp.require_zenith_in_log(lg, allow=True))
        rec = json.dumps(tp.record(tp.resolve("shipped", wt, env={})))
        check("record() holds no folder", "folder" not in rec and base.name not in rec, rec)
        import argparse
        ap = argparse.ArgumentParser()
        tp.add_arguments(ap)
        check("add_arguments: --bare", tp.chosen(ap.parse_args(["--bare"])) == "bare")
        try:
            tp.chosen(ap.parse_args(["--profile", "builtin"]))
            check("--profile builtin needs --allow-no-zenith-pack", False)
        except SystemExit:
            check("--profile builtin needs --allow-no-zenith-pack", True)
        check("--profile builtin --allow-no-zenith-pack", tp.chosen(ap.parse_args(["--profile", "builtin", "--allow-no-zenith-pack"])) == "builtin")
        check("add_arguments: --profile shipped", tp.chosen(ap.parse_args(["--profile", "shipped"])) == "shipped")
        check("add_arguments: none given -> None (env/default)", tp.chosen(ap.parse_args([])) is None)

        # An older checkout's client (no --models-dir switch): incomplete, said so.
        (wt / "client" / "scripts").mkdir(parents=True, exist_ok=True)
        (wt / "client" / "scripts" / "switches.gd").write_text('const S := {"--addons": true}\n', encoding="utf-8")
        p = tp.resolve("shipped", wt, env={})
        check("an older client: incomplete", any("older than 0.3.2" in m for m in p["missing"]), str(p["missing"]))
        (wt / "client" / "scripts" / "switches.gd").write_text('const S := {"--models-dir": true}\n', encoding="utf-8")
        p = tp.resolve("shipped", wt, env={})
        check("a client with --models-dir: not flagged", not any("older" in m for m in p["missing"]), str(p["missing"]))

        check("bundled_id", tp.bundled_id("x/Zenith-Cinematic-Camera") == "cinematic-camera"
              and tp.bundled_id("x/Terrain-Elevation") == "terrain-elevation")
        git(main_repo, "worktree", "remove", "--force", str(wt))

    # The real package.py's lists parse (the release stays the only list).
    in_repo, bundled = tp.release_addons(TOOLS.parent)
    bundled_ids = [tp.bundled_id(e["repo"]) for e in bundled]
    check("the repo's package.py lists read", in_repo == {}
          and "tooltips" in bundled_ids and "cinematic-shaders" in bundled_ids and "terrain-elevation" in bundled_ids, f"{in_repo} {bundled}")
    known = [tp.bundled_id(e["repo"]) for e in tp.known_repos(TOOLS.parent)]
    looks = ["cozy-shaders", "grim-industrial", "cell-shaded-shaders"]
    check("known repos: the bundled ones, then the three looks, which aren't in the downloads",
          sorted(known) == sorted(bundled_ids + looks) and not set(looks) & set(bundled_ids), str(known))
    check("repo_name_for: from the lists and by the convention",
          tp.repo_name_for("terrain-elevation", TOOLS.parent) == "Zenith-3D-Team/Terrain-Elevation"
          and tp.repo_name_for("new-thing", TOOLS.parent) == "Zenith-New-Thing")

    # The client tests' helper lists the same repos' odd names as package.py (client/tests/addon_sources.gd).
    gd = (TOOLS.parent / "client" / "tests" / "addon_sources.gd").read_text(encoding="utf-8")
    odd = {tp.bundled_id(e["repo"]): e["repo"].rsplit("/", 1)[-1] for e in tp.known_repos(TOOLS.parent)
           if e["repo"].rsplit("/", 1)[-1] != "Zenith-" + "-".join(w.capitalize() for w in tp.bundled_id(e["repo"]).split("-"))}
    check("addon_sources.gd REPOS has every repo not named Zenith-<Id>",
          all(f'"{i}": "{n}"' in gd for i, n in odd.items()), str(odd))

    # No machine path in the module (the privacy rule).
    src = (TOOLS / "test_profile.py").read_text(encoding="utf-8")
    check("no machine path in test_profile.py", not re.search(r"[A-Za-z]:[\\/]|/home/|Users[\\/]", src))

    new_layout()

    print(f"{'FAILED: ' + ', '.join(failures) if failures else 'all passed'}")
    return 1 if failures else 0


NEW_PACKAGE = '''
IN_REPO_ADDONS = {}
BUNDLED = [
    {"repo": "Zenith-3D-Team/Zenith-Cinematic-Shaders", "tag": "v0.6.3", "on": True},
    {"repo": "Zenith-3D-Team/Zenith-Immersive-Weather", "tag": "v0.3.5", "on": True},
    {"repo": "Zenith-3D-Team/Zenith-Cinematic-Camera", "tag": "v0.3.3", "on": True},
    {"repo": "Zenith-3D-Team/Terrain-Elevation", "tag": "v0.1.13", "on": True},
]
OTHER_ADDONS = [
    {"repo": "Zenith-3D-Team/Zenith-Extra-Example", "tag": "v0.1.0", "on": False},
]
'''


def new_layout():
    """Every add-on in its own repo (IN_REPO_ADDONS empty): all from clones beside the main checkout, ZENITH_ADDON_DIRS
    as add-on folders or a folder of <id>/ folders (tools/fetch_addons.py), addons-src/<id> kept for local work."""
    with tempfile.TemporaryDirectory(prefix="test-profile-new-") as tmp:
        base = pathlib.Path(tmp).resolve()
        main = base / "Main Checkout"
        (main / "tools" / "release").mkdir(parents=True)
        (main / "tools" / "release" / "package.py").write_text(NEW_PACKAGE, encoding="utf-8")
        (main / ".gitignore").write_text("models/\nart-src/\n", encoding="utf-8")
        git(main, "init", "-q")
        git(main, "add", "-A")
        git(main, "commit", "-q", "-m", "init")
        (main / "models").mkdir()
        (main / "models" / "Zenith.zip").write_bytes(b"PK" + b"\0" * 1000)
        wt = base / "wt"
        git(main, "worktree", "add", "-q", str(wt), "-b", "wt")
        for name, add_id, v in (("Zenith-Cinematic-Shaders", "cinematic-shaders", "0.6.3"),
                                ("Zenith-Immersive-Weather", "immersive-weather", "0.3.5"),
                                ("Zenith-Cinematic-Camera", "cinematic-camera", "0.3.3"),
                                ("Terrain-Elevation", "terrain-elevation", "0.1.13"),
                                ("Zenith-Extra-Example", "extra-example", "0.1.0")):
            addon(base / name, add_id, v)
        p = tp.resolve("shipped", wt, env={})
        ids = [(a["id"], a["from"]) for a in p["addons"]]
        check("new layout: the on BUNDLED add-ons from clones beside the main checkout, in BUNDLED's order",
              p["complete"] and ids == [(i, "beside the main checkout") for i in
                                        ("cinematic-shaders", "immersive-weather", "cinematic-camera", "terrain-elevation")],
              str(ids) + str(p["missing"]))
        check("new layout: OTHER_ADDONS (extra-example) not in the shipped profile", not any(a["id"] == "extra-example" for a in p["addons"]))

        folder, how = tp.addon_folder("extra-example", wt, env={})
        check("addon_folder: an OTHER_ADDONS clone found", folder is not None and same(folder, base / "Zenith-Extra-Example")
              and how == "beside the main checkout", f"{folder} {how}")
        fetched = base / "fetched"
        addon(fetched / "cinematic-shaders", "cinematic-shaders", "9.0.0")
        folder, how = tp.addon_folder("cinematic-shaders", wt, env={tp.ENV_ADDONS: str(fetched)})
        check("addon_folder: ZENITH_ADDON_DIRS may be a folder of <id>/ folders (fetch_addons.py)",
              folder is not None and same(folder, fetched / "cinematic-shaders") and how == "env", f"{folder} {how}")
        p = tp.resolve("shipped", wt, env={tp.ENV_ADDONS: str(fetched)})
        check("resolve: the fetched copy wins over the clone",
              [a["version"] for a in p["addons"] if a["id"] == "cinematic-shaders"] == ["9.0.0"], str(p["addons"]))

        # A clone missing: a local addons-src/<id> (work in progress) is the fallback, else a clear miss.
        (base / "Zenith-Immersive-Weather" / "addon.json").unlink()
        p = tp.resolve("shipped", wt, env={})
        check("a missing clone: the profile says so", not p["complete"] and "no immersive-weather" in p["missing"], str(p["missing"]))
        folder, _how = tp.addon_folder("immersive-weather", wt, env={})
        check("a missing clone: addon_folder gives None", folder is None)
        note = tp.missing_addon_note("immersive-weather", wt)
        check("the skip note names the repo and ZENITH_ADDON_DIRS", note.startswith("SKIP:") and "Zenith-Immersive-Weather" in note
              and tp.ENV_ADDONS in note, note)
        addon(wt / "addons-src" / "immersive-weather", "immersive-weather", "0.3.6")
        p = tp.resolve("shipped", wt, env={})
        got = [(a["version"], a["from"]) for a in p["addons"] if a["id"] == "immersive-weather"]
        check("a missing clone: the checkout's own addons-src/<id> is the fallback", p["complete"] and got == [("0.3.6", "checkout")],
              str(got))
        folder, _how = tp.addon_folder("extra-example", wt, env={tp.ENV_ADDONS_ONLY: "1"})
        check("ZENITH_ADDON_ONLY_ENV=1: nothing beside the checkout looked at", folder is None, str(folder))
        r = subprocess.run([sys.executable, str(TOOLS / "test_profile.py"), "--repo", str(wt), "--addon-dir", "nothing-here"],
                           capture_output=True, text=True)
        check("--addon-dir: exit 1 and the note for an add-on not found", r.returncode == 1 and "SKIP:" in r.stderr, r.stderr)


if __name__ == "__main__":
    sys.exit(main())
