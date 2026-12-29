#!/usr/bin/env python3
"""The client arguments for a test or bench run "as shipped" or bare (standard library only).

A release ships the Zenith model pack and the release's add-ons, all on. A source run gets neither unless
told: a worktree has no `models/` folder (git-ignored, the main checkout's alone) and add-ons load only
with `--addons=`. This module finds them and gives the arguments, so a measured run draws what a player's
does.

Profiles:
  shipped  the Zenith pack (`--models-dir=`, one shared unpacked copy with `--pack-cache=`), the release's
           add-ons (`--addons=`, read from tools/release/package.py: IN_REPO_ADDONS that are default_on
           from the checkout under test (an older checkout's addons-src/), then BUNDLED's that are on, each
           from its local clone). The caller gives a fresh
           `--settings-file` (fresh_settings()), so the look and model choices are a new player's.
  bare     the Zenith pack as shipped, no add-on (`--no-addons`). (Owner: every test runs with the Zenith pack,
           always: its belts have narrower lanes, other curves and item spacing, so other models skew results.
           Before, bare was `--no-custom-models --no-addons` and dropped the pack.)
  builtin  `--no-custom-models --no-addons`: Zenith's built-in packs only (the old bare): only with
           allow_no_zenith_pack / `--allow-no-zenith-pack`, for the packaging and piece tests that need it.

A measured run needs the Zenith pack: for_tool() stops the tool (SystemExit) when the pack isn't found, and
zenith_in_client_log() / require_zenith_in_log() read the client's own `[profile]` line after the run, so a pack
lost on the way (a settings file, a worktree without the zip) fails the run instead of skewing it.

The default is `shipped`; `ZENITH_TEST_PROFILE=bare|shipped` changes the default; an explicit profile
wins over both.

Where the parts come from (first hit wins; no machine path is in this file):
  models folder   <checkout>/models if it holds anything, ZENITH_MODELS_DIR, the config's "models_dir",
                  <main checkout>/models. When found in the main checkout's own models/ and it
                  holds Zenith.zip plus any other entry (e.g. Cozy, other zips), test_profile
                  isolates Zenith.zip into <main checkout>/art-src/test-profile/models-zenith/ (hard link,
                  falling back to copy; swapped in atomically, refreshed on size/mtime drift; a worktree's own models/ is never isolated) and names the excluded entries on the
                  profile line. Set ZENITH_TEST_EXTRA_PACKS=1 to keep the full models folder; explicit
                  ZENITH_MODELS_DIR and config["models_dir"] also stay untouched.
  pack cache      ZENITH_PACK_CACHE, the config's "pack_cache", <main checkout>/art-src/test-profile/model-packs
  add-on          ZENITH_ADDON_DIRS (folders, os.pathsep apart: an add-on folder matched by addon.json's id, or a
                  folder holding <id>/ folders, as tools/fetch_addons.py writes), the config's "addons"
                  {id: folder}, the add-on's clone beside the main checkout named after its repo in
                  package.py's BUNDLED / OTHER_ADDONS (<main checkout>/../Zenith-Cinematic-Shaders), then the
                  checkout's own addons-src/<id> (a local work in progress, or an older checkout);
                  ZENITH_ADDON_ONLY_ENV=1 looks in ZENITH_ADDON_DIRS alone
  config          <main checkout>/art-src/test-profile.json (git-ignored):
                  {"models_dir": "...", "pack_cache": "...", "addons": {"terrain-elevation": "..."}}

A missing part never fails: the description says "incomplete: no ..." (CI has no pack and no add-on clones
unless it fetches the pinned release zips with tools/fetch_addons.py). `--require-full` exits 1 instead, for
release numbers.

  python tools/test_profile.py --addon-dir cinematic-shaders   # one add-on's folder (exit 1 when not found)

  python tools/test_profile.py --line            # profile: shipped (Zenith pack 1.66 GB; add-ons: ...)
  python tools/test_profile.py --args            # one client argument a line (PowerShell: $a = python ...)
  python tools/test_profile.py --json            # everything, versions and commits included
  python tools/test_profile.py --profile bare --args
"""
from __future__ import annotations

import argparse
import ast
import json
import os
import pathlib
import shutil
import threading
import subprocess
import sys

PROFILES = ("shipped", "bare", "builtin")
DEFAULT_PROFILE = "shipped"
ENV_PROFILE = "ZENITH_TEST_PROFILE"
ENV_MODELS = "ZENITH_MODELS_DIR"
ENV_CACHE = "ZENITH_PACK_CACHE"
ENV_ADDONS = "ZENITH_ADDON_DIRS"
ENV_EXTRA_PACKS = "ZENITH_TEST_EXTRA_PACKS"
ENV_ADDONS_ONLY = "ZENITH_ADDON_ONLY_ENV"  # "1": add-ons from ZENITH_ADDON_DIRS alone (as CI sees it)
CONFIG_REL = ("art-src", "test-profile.json")
CACHE_REL = ("art-src", "test-profile", "model-packs")
ZENITH_ONLY_REL = ("art-src", "test-profile", "models-zenith")
PACK_FILE = "Zenith.zip"
PACKAGE_REL = ("tools", "release", "package.py")
BARE_ARGS = ["--no-custom-models", "--no-addons"]
HERE = pathlib.Path(__file__).resolve().parent.parent


def _git(cwd: pathlib.Path, *args: str) -> str:
    try:
        r = subprocess.run(["git", *args], cwd=str(cwd), capture_output=True, text=True, encoding="utf-8",
                           errors="replace", timeout=30)
    except (OSError, subprocess.SubprocessError):
        return ""
    return r.stdout.strip() if r.returncode == 0 else ""


def main_checkout(repo: pathlib.Path) -> pathlib.Path:
    """The main checkout (git's common folder is its .git), also from a worktree; `repo` itself without git."""
    common = _git(repo, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if not common:
        return repo
    p = pathlib.Path(common)
    return p.parent if p.name == ".git" else p


def _package_lists(repo: pathlib.Path) -> dict:
    """package.py's add-on tables (IN_REPO_ADDONS, BUNDLED, OTHER_ADDONS), read as literals."""
    out: dict = {}
    path = repo.joinpath(*PACKAGE_REL)
    try:
        tree = ast.parse(path.read_text(encoding="utf-8"))
    except (OSError, SyntaxError):
        return out
    for node in tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            name = node.targets[0].id
            if name in ("IN_REPO_ADDONS", "BUNDLED", "OTHER_ADDONS"):
                try:
                    out[name] = ast.literal_eval(node.value)
                except ValueError:
                    continue
    return out


def release_addons(repo: pathlib.Path) -> tuple[dict, list]:
    """package.py's IN_REPO_ADDONS and BUNDLED, read as literals (the release stays the only list)."""
    lists = _package_lists(repo)
    return lists.get("IN_REPO_ADDONS", {}), lists.get("BUNDLED", [])


def known_repos(repo: pathlib.Path) -> list:
    """Every add-on repo package.py knows: BUNDLED, then OTHER_ADDONS."""
    lists = _package_lists(repo)
    return [e for e in list(lists.get("BUNDLED", [])) + list(lists.get("OTHER_ADDONS", [])) if isinstance(e, dict)]


def repo_name_for(add_id: str, repo: pathlib.Path) -> str:
    """The repo holding an add-on id ("Zenith-3D-Team/Zenith-Cinematic-Shaders"), from package.py's lists, else
    the name the convention gives (Zenith-<Title-Cased-Id>)."""
    for e in known_repos(repo):
        if bundled_id(str(e.get("repo", ""))) == add_id:
            return str(e["repo"])
    return "Zenith-" + "-".join(w.capitalize() for w in add_id.split("-"))


def bundled_id(repo_name: str) -> str:
    """The add-on id a BUNDLED repo holds: its name in lower case without a leading "Zenith-"."""
    name = repo_name.rsplit("/", 1)[-1].lower()
    return name[len("zenith-"):] if name.startswith("zenith-") else name


def _manifest(folder: pathlib.Path) -> dict:
    try:
        m = json.loads((folder / "addon.json").read_text(encoding="utf-8"))
        return m if isinstance(m, dict) else {}
    except (OSError, ValueError):
        return {}


def _commit(folder: pathlib.Path, rel: str = "") -> str:
    """The folder's last commit (short, "+dirty" with changes); "" outside git."""
    args = ["log", "-1", "--format=%h"] + (["--", rel] if rel else [])
    h = _git(folder, *args)
    if h and _git(folder, "status", "--porcelain", "--", rel or "."):
        h += "+dirty"
    return h


def load_config(main: pathlib.Path) -> dict:
    try:
        c = json.loads(main.joinpath(*CONFIG_REL).read_text(encoding="utf-8"))
        return c if isinstance(c, dict) else {}
    except (OSError, ValueError):
        return {}


def _has_anything(folder: pathlib.Path) -> bool:
    try:
        return folder.is_dir() and any(True for _ in folder.iterdir())
    except OSError:
        return False


def models_dir(repo: pathlib.Path, main: pathlib.Path, env: dict, config: dict) -> tuple[pathlib.Path | None, str]:
    """The models folder and where it was found ("checkout", "env", "config", "main checkout")."""
    own = repo / "models"
    if _has_anything(own):
        return own, "checkout"
    for value, how in ((env.get(ENV_MODELS, ""), "env"), (str(config.get("models_dir", "") or ""), "config")):
        if value and pathlib.Path(value).is_dir():
            return pathlib.Path(value), how
    if _has_anything(main / "models"):
        return main / "models", "main checkout"
    return None, ""


def pack_cache(main: pathlib.Path, env: dict, config: dict) -> pathlib.Path:
    for value in (env.get(ENV_CACHE, ""), str(config.get("pack_cache", "") or "")):
        if value:
            return pathlib.Path(value)
    return main.joinpath(*CACHE_REL)


def outside_addon(add_id: str, repo_name: str, main: pathlib.Path, env: dict, config: dict) -> tuple[pathlib.Path | None, str]:
    for value in (env.get(ENV_ADDONS, "") or "").split(os.pathsep):
        value = value.strip()
        if not value:
            continue
        if str(_manifest(pathlib.Path(value)).get("id", "")) == add_id:
            return pathlib.Path(value), "env"
        inner = pathlib.Path(value) / add_id
        if str(_manifest(inner).get("id", "")) == add_id:
            return inner, "env"
    if env.get(ENV_ADDONS_ONLY, "") == "1":
        return None, ""
    given = config.get("addons", {})
    if isinstance(given, dict) and given.get(add_id):
        p = pathlib.Path(str(given[add_id]))
        if _manifest(p):
            return p, "config"
    sibling = main.parent / repo_name.rsplit("/", 1)[-1]
    if _manifest(sibling):
        return sibling, "beside the main checkout"
    return None, ""


def addon_folder(add_id: str, repo=None, env: dict | None = None) -> tuple[pathlib.Path | None, str]:
    """One add-on's folder for a test or tool, and where it was found: ZENITH_ADDON_DIRS, the config's "addons",
    its clone beside the main checkout, then the checkout's own addons-src/<id> (a work in progress or an older
    checkout). (None, "") when none has it: the caller skips and says so."""
    env = dict(os.environ) if env is None else env
    repo = pathlib.Path(repo).resolve() if repo is not None else HERE
    main = main_checkout(repo)
    folder, how = outside_addon(add_id, repo_name_for(add_id, repo), main, env, load_config(main))
    if folder is not None:
        return folder, how
    in_repo, _ = release_addons(repo)
    spec = in_repo.get(add_id)
    if isinstance(spec, dict) and env.get(ENV_ADDONS_ONLY, "") != "1":
        in_repo_dir = repo / str(spec.get("path", f"addons/{add_id}"))
        if _manifest(in_repo_dir):
            return in_repo_dir, "checkout"
    own = repo / "addons-src" / add_id
    if _manifest(own) and env.get(ENV_ADDONS_ONLY, "") != "1":
        return own, "checkout"
    return None, ""


def missing_addon_note(add_id: str, repo=None) -> str:
    """The one line a test prints when it skips for a missing add-on."""
    name = repo_name_for(add_id, pathlib.Path(repo).resolve() if repo is not None else HERE)
    return (f"SKIP: add-on {add_id} not found: clone {name} beside the main checkout, list it in "
            f"art-src/test-profile.json \"addons\", or set {ENV_ADDONS} (tools/fetch_addons.py fetches the pinned releases)")


def _fmt_size(n: int) -> str:
    return f"{n / 1e9:.2f} GB" if n >= 1e9 else f"{n / 1e6:.0f} MB"


def _same_path(a, b) -> bool:
    return os.path.normcase(os.path.realpath(str(a))) == os.path.normcase(os.path.realpath(str(b)))


def _ensure_zenith_only_dir(src_zip: pathlib.Path, dst_dir: pathlib.Path) -> pathlib.Path:
    """Make `dst_dir/Zenith.zip` the same file as `src_zip` (hard link, copy only if linking is impossible).

    Safe for concurrent runs (and on Windows, where a zip a client has open can't be removed): the new file is built
    under a unique temp name in `dst_dir`, then swapped in with `os.replace`; the live name is never unlinked. If the
    swap is refused (another run has the zip open) the existing zip stays and the temp file is removed.
    """
    dst_dir.mkdir(parents=True, exist_ok=True)
    dst_zip = dst_dir / PACK_FILE
    try:
        if dst_zip.exists():
            if os.path.samefile(src_zip, dst_zip):
                return dst_dir
            s_st, d_st = src_zip.stat(), dst_zip.stat()
            if d_st.st_size == s_st.st_size and d_st.st_mtime_ns == s_st.st_mtime_ns:
                return dst_dir
    except OSError:
        pass
    tmp = dst_dir / f"{PACK_FILE}.{os.getpid()}.{threading.get_ident()}.tmp"
    try:
        try:
            tmp.unlink()
        except OSError:
            pass
        try:
            os.link(src_zip, tmp)
        except FileExistsError:
            raise
        except OSError:
            print(f"test_profile: could not hard-link {PACK_FILE}, copying it to {dst_dir.name}/")
            shutil.copy2(src_zip, tmp)
        try:
            os.replace(tmp, dst_zip)
        except OSError as e:
            if dst_zip.exists():
                print(f"test_profile: kept the existing {dst_dir.name}/{PACK_FILE} (in use by another run: {e})")
            else:
                raise
    finally:
        try:
            tmp.unlink()
        except OSError:
            pass
    return dst_dir


def resolve(profile: str | None = None, repo: pathlib.Path | str | None = None, env: dict | None = None,
            settings_file: pathlib.Path | str | None = None) -> dict:
    """The profile's client arguments and what they hold. `profile` None: ZENITH_TEST_PROFILE, else shipped.

    {"profile", "args": [...], "complete": bool, "missing": [...], "line": str, "packs": [...], "addons": [...]}
    """
    env = dict(os.environ) if env is None else env
    if profile is None:
        profile = (env.get(ENV_PROFILE, "") or DEFAULT_PROFILE).strip().lower()
        if profile not in PROFILES:
            profile = DEFAULT_PROFILE
    if profile not in PROFILES:
        raise ValueError(f"unknown profile {profile!r} (one of {', '.join(PROFILES)})")
    repo = pathlib.Path(repo).resolve() if repo is not None else HERE
    out: dict = {"profile": profile, "args": [], "complete": True, "missing": [], "packs": [], "addons": [],
                 "repo": str(repo)}
    if settings_file is not None:
        out["args"].append(f"--settings-file={pathlib.Path(settings_file).as_posix()}")
    if profile == "builtin":
        out["args"] += BARE_ARGS
        out["line"] = "profile: builtin (built-in packs only, NO Zenith pack, no add-ons)"
        return out
    main = main_checkout(repo)
    config = load_config(main)
    out["main_checkout"] = str(main)
    # The Zenith pack.
    mdir, how = models_dir(repo, main, env, config)
    if mdir is not None:
        zp = mdir / PACK_FILE
        others = sorted(p.name for p in mdir.iterdir() if p.name != PACK_FILE) if mdir.is_dir() else []
        keep_extra = (env.get(ENV_EXTRA_PACKS, "") or "").strip() == "1"
        own_main = how == "main checkout" or (how == "checkout" and _same_path(repo, main))
        if own_main and zp.is_file() and others and not keep_extra:
            mdir = _ensure_zenith_only_dir(zp, main.joinpath(*ZENITH_ONLY_REL))
            zp = mdir / PACK_FILE
            out["models_excluded"] = others
        elif others:
            out["models_extra"] = others
        out["args"].append(f"--models-dir={mdir.as_posix()}")
        if how != "checkout" or _same_path(repo, main):
            # One unpacked copy shared by every run on that folder's zip. A checkout's own models/ (a copied zip,
            # another mtime) keeps the user folder's cache, so it and the shared one never remove each other's copy.
            cache = pack_cache(main, env, config)
            out["args"].append(f"--pack-cache={cache.as_posix()}")
            out["pack_cache"] = str(cache)
        if zp.is_file():
            out["packs"].append({"name": "Zenith", "file": str(zp), "bytes": zp.stat().st_size, "from": how})
        else:
            out["missing"].append(f"no {PACK_FILE} in the models folder")
    else:
        out["missing"].append("no Zenith pack")
    switches = repo / "client" / "scripts" / "switches.gd"
    try:
        if switches.is_file() and '"--models-dir"' not in switches.read_text(encoding="utf-8", errors="replace"):
            out["missing"].append("this checkout's client has no --models-dir (older than 0.3.2)")
    except OSError:
        pass
    out["zenith"] = bool(out["packs"])
    if profile == "bare":
        out["args"].append("--no-addons")
        out["complete"] = not out["missing"]
        out["line"] = describe(out)
        return out
    # The release's add-ons.
    in_repo, bundled = release_addons(repo)
    if not in_repo and not bundled:
        out["missing"].append("no add-on list (tools/release/package.py unreadable)")
    folders: list[str] = []
    for add_id, spec in in_repo.items():
        if not isinstance(spec, dict) or not spec.get("default_on", False):
            continue
        folder = repo / str(spec.get("path", f"addons-src/{add_id}"))
        m = _manifest(folder)
        if not m:
            out["missing"].append(f"no {add_id}")
            continue
        folders.append(folder.as_posix())
        out["addons"].append({"id": str(m.get("id", add_id)), "version": str(m.get("version", "")), "folder": str(folder),
                              "commit": _commit(repo, str(spec.get("path", ""))), "from": "checkout"})
    for spec in bundled:
        if not isinstance(spec, dict) or not spec.get("on", True):
            continue
        repo_name = str(spec.get("repo", ""))
        add_id = bundled_id(repo_name)
        folder, how = outside_addon(add_id, repo_name, main, env, config)
        if folder is None and _manifest(repo / "addons-src" / add_id) and env.get(ENV_ADDONS_ONLY, "") != "1":
            folder, how = repo / "addons-src" / add_id, "checkout"
        if folder is None:
            out["missing"].append(f"no {add_id}")
            continue
        m = _manifest(folder)
        folders.append(folder.as_posix())
        out["addons"].append({"id": str(m.get("id", add_id)), "version": str(m.get("version", "")), "folder": str(folder),
                              "commit": _commit(folder), "from": how})
    if folders:
        out["args"].append("--addons=" + ",".join(folders))
    else:
        out["args"].append("--no-addons")
    out["complete"] = not out["missing"]
    out["line"] = describe(out)
    return out


def describe(p: dict) -> str:
    if p["profile"] == "builtin":
        return "profile: builtin (built-in packs only, NO Zenith pack, no add-ons)"
    bits = []
    for pk in p["packs"]:
        bits.append(f"{pk['name']} pack {_fmt_size(int(pk['bytes']))}")
    adds = []
    for a in p["addons"]:
        adds.append(f"{a['id']} {a['version']}" + (f" @{a['commit']}" if a.get("commit") else ""))
    if p.get("models_excluded"):
        bits.append("excluded packs: " + ", ".join(p["models_excluded"]))
    elif p.get("models_extra"):
        bits.append(f"+{len(p['models_extra'])} other file(s) in the models folder")
    bits.append("add-ons: " + (", ".join(adds) if adds else "none"))
    head = f"profile: {p['profile']}" + ("" if p["complete"] else f" (incomplete: {', '.join(p['missing'])})")
    return f"{head}: {'; '.join(bits)}"


def fresh_settings(path: pathlib.Path | str) -> pathlib.Path:
    """A settings file path with nothing in it yet (an old one removed): a new player's settings."""
    path = pathlib.Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        path.unlink()
    return path


def add_arguments(ap) -> None:
    """A tool's --profile / --bare (measured client runs; see the module's doc)."""
    ap.add_argument("--profile", choices=PROFILES, default=None,
                    help=f"the client as shipped (the Zenith pack, the release's add-ons; the default) or bare "
                         f"(built-in packs, no add-ons); ${ENV_PROFILE} changes the default (tools/test_profile.py)")
    ap.add_argument("--bare", action="store_true", help="the same as --profile bare")
    ap.add_argument("--allow-no-zenith-pack", action="store_true",
                    help="run without the Zenith model pack (packaging tests only: every measured run needs it)")


def chosen(a) -> str | None:
    """The profile a tool's parsed arguments ask for (None: ZENITH_TEST_PROFILE, else shipped)."""
    p = "bare" if getattr(a, "bare", False) else getattr(a, "profile", None)
    if p == "builtin" and not getattr(a, "allow_no_zenith_pack", False):
        raise SystemExit("--profile builtin drops the Zenith model pack: add --allow-no-zenith-pack (packaging tests only)")
    return p


def for_tool(profile: str | None = None, repo=None, extra_addons=(), env: dict | None = None,
             allow_no_zenith_pack: bool = False, without=()) -> dict:
    """resolve() for a tool that gives its own --settings-file and may need add-ons of its own (a soak
    driver): `extra_addons` folders join the profile's in one --addons= (bare then loads only them). `without`: ids of
    the profile's add-ons to leave out (the tool also switches them off in the run's own settings file)."""
    p = resolve(profile, repo, env=env)
    if p["profile"] != "builtin" and not p.get("zenith") and not allow_no_zenith_pack:
        raise SystemExit("FAIL: no Zenith model pack for this run (%s). Every measured run needs it (owner); give the "
                         "models folder (ZENITH_MODELS_DIR or art-src/test-profile.json, see tools/test_profile.py) or "
                         "--allow-no-zenith-pack for a packaging test." % ", ".join(p["missing"]) or "not found")
    if without:
        ids = [a["id"] for a in p["addons"]]
        unknown = [x for x in without if x not in ids]
        if unknown:
            raise SystemExit("FAIL: no add-on %s in this run's profile (it has: %s)" % (", ".join(unknown), ", ".join(ids) or "none"))
        p["addons"] = [a for a in p["addons"] if a["id"] not in without]
        folders = ",".join(pathlib.Path(a["folder"]).as_posix() for a in p["addons"])
        p["args"] = [x for x in p["args"] if not x.startswith("--addons=")] + (["--addons=" + folders] if folders else ["--no-addons"])
        p["left_out"] = list(without)
        p["line"] = describe(p) + "; left out: " + ", ".join(without)
    extra = [pathlib.Path(x).as_posix() for x in extra_addons if x]
    if extra:
        folders: list[str] = []
        args = []
        for x in p["args"]:
            if x.startswith("--addons="):
                folders += [f for f in x[len("--addons="):].split(",") if f]
            elif x != "--no-addons":
                args.append(x)
        p["args"] = args + ["--addons=" + ",".join(folders + extra)]
        p["line"] += f" (+{len(extra)} of the tool's own)"
    return p


def record(p: dict) -> dict:
    """What a results file keeps of a profile: the line, ids, versions, commits and sizes, no folders."""
    rec = {"profile": p["profile"], "line": p["line"], "complete": p.get("complete", True),
           "missing": list(p.get("missing", [])),
           "packs": [{"name": k["name"], "bytes": k["bytes"], "from": k.get("from", "")} for k in p.get("packs", [])],
           "addons": [{"id": a["id"], "version": a["version"], "commit": a.get("commit", ""), "from": a.get("from", "")}
                      for a in p.get("addons", [])]}
    if p.get("models_excluded"):
        rec["models_excluded"] = list(p["models_excluded"])
    if p.get("left_out"):
        rec["left_out"] = list(p["left_out"])
    return rec


def args_for(profile: str | None = None, repo=None, settings_file=None) -> list[str]:
    return resolve(profile, repo, settings_file=settings_file)["args"]


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    ap.add_argument("--profile", choices=PROFILES, default=None,
                    help=f"shipped or bare (default: ${ENV_PROFILE}, else {DEFAULT_PROFILE})")
    ap.add_argument("--bare", action="store_true", help="the same as --profile bare")
    ap.add_argument("--repo", default=None, help="the checkout under test (default: this one)")
    ap.add_argument("--settings-file", default=None, help="add --settings-file=<path> (made fresh)")
    ap.add_argument("--require-full", action="store_true", help="exit 1 when a part of the shipped set is missing")
    ap.add_argument("--addon-dir", metavar="ID", help="print one add-on's folder (its clone; exit 1 with a note when none)")
    out = ap.add_mutually_exclusive_group()
    out.add_argument("--args", action="store_true", help="the client arguments, one a line (default)")
    out.add_argument("--json", action="store_true", help="everything as JSON")
    out.add_argument("--line", action="store_true", help="the one-line description")
    a = ap.parse_args(argv)
    if a.addon_dir:
        folder, _how = addon_folder(a.addon_dir, a.repo)
        if folder is None:
            print(missing_addon_note(a.addon_dir, a.repo), file=sys.stderr)
            return 1
        print(folder.as_posix())
        return 0
    settings = fresh_settings(a.settings_file) if a.settings_file else None
    p = resolve("bare" if a.bare else a.profile, a.repo, settings_file=settings)
    if a.json:
        print(json.dumps(p, indent=1))
    elif a.line:
        print(p["line"])
    else:
        print("\n".join(p["args"]))
    if a.require_full and not p["complete"]:
        print(f"test_profile: {p['line']}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())


def zenith_in_client_log(text: str) -> bool | None:
    """Whether the client's own `[profile] packs: ...` line (run_profile.gd) lists the Zenith pack; None when the
    log has no such line (a client that didn't get that far)."""
    lines = [l for l in text.splitlines() if l.startswith("[profile]")]
    if not lines:
        return None
    packs = lines[-1].split("packs:", 1)[-1].split(";", 1)[0]
    return any(p.strip().startswith("Zenith ") or p.strip() == "Zenith" for p in packs.split(","))


def require_zenith_in_log(log_path, allow: bool = False) -> str:
    """The client's `[profile]` line; SystemExit (FAIL) when it doesn't list the Zenith pack, unless `allow`."""
    try:
        text = pathlib.Path(log_path).read_text(encoding="utf-8", errors="replace")
    except OSError:
        text = ""
    ok = zenith_in_client_log(text)
    line = ([l for l in text.splitlines() if l.startswith("[profile]")] or [""])[-1]
    if ok is False and not allow:
        raise SystemExit("FAIL: the client ran WITHOUT the Zenith model pack (%s): results with other models are skewed; "
                         "fix the profile (tools/test_profile.py) or pass --allow-no-zenith-pack" % line)
    return line
