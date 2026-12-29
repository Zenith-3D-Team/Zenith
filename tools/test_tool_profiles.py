"""The measured tools' client commands "as shipped" (the default) and bare (tools/test_profile.py).

For each of compare_builds, hybrid_cost, mem_ab, soak, quit_soak, belt_view_check, belt_walk_check and
belt_sim_suite: the command builder in both profiles, --profile / --bare parsed, soak's --dry-run run. The
Zenith pack is a fake zip in a temp folder (ZENITH_MODELS_DIR) and Cinematic shaders a fake add-on there
(ZENITH_ADDON_DIRS, as tools/fetch_addons.py lays them out), so the test is the same on any PC and in CI; the other
add-ons' clones may be missing (incomplete is fine). No Godot, server or client is started.
"""
import argparse
import os
import pathlib
import subprocess
import sys
import tempfile

TOOLS = pathlib.Path(__file__).resolve().parent
ROOT = TOOLS.parent
for p in (TOOLS, TOOLS / "bench", TOOLS / "bench" / "soak"):
    sys.path.insert(0, str(p))

failures = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + (f": {detail}" if detail and not ok else ""), flush=True)
    if not ok:
        failures.append(name)


def shipped_ok(name, cmd, models):
    after = cmd[cmd.index("--") + 1:] if "--" in cmd else cmd
    adds = [x for x in after if x.startswith("--addons=")]
    check(f"{name} shipped: --models-dir is the pack's folder", f"--models-dir={models.as_posix()}" in after, str(after))
    check(f"{name} shipped: one --addons= with the release's add-ons", len(adds) == 1 and "fake-addons/cinematic-shaders" in adds[0],
          str(adds))
    check(f"{name} shipped: no bare switches", "--no-custom-models" not in after and "--no-addons" not in after, str(after))
    check(f"{name} shipped: profile arguments after `--`", "--" in cmd and all(cmd.index(x) > cmd.index("--") for x in adds))


def bare_ok(name, cmd, tool_addon=None):
    """Bare keeps the Zenith pack (owner: every test runs with it) and drops the add-ons."""
    after = cmd[cmd.index("--") + 1:] if "--" in cmd else cmd
    check(f"{name} bare: no --no-custom-models", "--no-custom-models" not in after, str(after))
    check(f"{name} bare: the Zenith pack's --models-dir", any(x.startswith("--models-dir=") for x in after), str(after))
    if tool_addon is None:
        check(f"{name} bare: --no-addons and no --addons=", "--no-addons" in after
              and not any(x.startswith("--addons=") for x in after), str(after))
    else:
        adds = [x for x in after if x.startswith("--addons=")]
        check(f"{name} bare: only the tool's own add-on", adds == ["--addons=" + pathlib.Path(tool_addon).as_posix()]
              and "--no-addons" not in after, str(adds))


def parse_ok(name, add):
    ap = argparse.ArgumentParser()
    add(ap)
    import test_profile as tp
    check(f"{name}: --bare parsed", tp.chosen(ap.parse_args(["--bare"])) == "bare")
    check(f"{name}: --profile shipped parsed", tp.chosen(ap.parse_args(["--profile", "shipped"])) == "shipped")


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="tool-profiles-") as tmp:
        base = pathlib.Path(tmp).resolve()
        models = base / "models"
        models.mkdir()
        (models / "Zenith.zip").write_bytes(b"PK" + b"\0" * 100)
        os.environ["ZENITH_MODELS_DIR"] = str(models)
        os.environ["ZENITH_PACK_CACHE"] = str(base / "cache")
        for add_id in ("cinematic-shaders", "immersive-enemies", "immersive-weather"):
            fake = base / "fake-addons" / add_id
            fake.mkdir(parents=True)
            (fake / "addon.json").write_text('{"id": "%s", "version": "0.0.1", "entry": "main.gd"}' % add_id, encoding="utf-8")
        os.environ["ZENITH_ADDON_DIRS"] = str(base / "fake-addons")
        os.environ.pop("ZENITH_TEST_PROFILE", None)
        os.environ.pop("ZENITH_TEST_EXTRA_PACKS", None)
        import test_profile as tp
        # Every builder gets ROOT, and a checkout's own models/ outranks the env var: expect what the helper picks.
        want = next(x for x in tp.resolve(None, ROOT)["args"] if x.startswith("--models-dir="))
        models = pathlib.Path(want.split("=", 1)[1])

        # compare_builds: a checkout gets the profile and a fresh settings file; a release build keeps its own.
        import compare_builds as cb
        b = cb.Build("checkout", ROOT).set_profile(None)
        cmd = b.client_cmd(["--x"], base / "g.log", base / "s.cfg")
        shipped_ok("compare_builds", cmd, models)
        check("compare_builds: fresh settings file first after `--`", cmd[cmd.index("--") + 1] == f"--settings-file={(base / 's.cfg').as_posix()}")
        check("compare_builds: the bench's own arguments last", cmd[-1] == "--x")
        bare_ok("compare_builds", cb.Build("checkout", ROOT).set_profile("bare").client_cmd([], base / "g.log", base / "s.cfg"))
        b = cb.Build("checkout", ROOT).set_profile("bare", settings="owner")
        check("compare_builds --settings owner: no --settings-file (the client's own)",
              not any(x.startswith("--settings-file") for x in b.client_cmd([], base / "g.log", base / "s.cfg")))
        rel = base / "release"
        rel.mkdir()
        (rel / "Zenith.exe").write_bytes(b"")
        r = cb.Build("v0.3.1", rel).set_profile(None)
        rcmd = r.client_cmd([], base / "g.log", base / "s.cfg")
        check("compare_builds release: no profile arguments", r.profile is None and not any(
            x.startswith(("--models-dir", "--addons", "--no-")) for x in rcmd), str(rcmd))
        check("compare_builds release: says so", "release build" in r.profile_line())
        check("compare_builds release: fresh settings too", f"--settings-file={(base / 's.cfg').as_posix()}" in rcmd)

        # hybrid_cost
        import hybrid_cost as hc
        shipped_ok("hybrid_cost", hc.client_cmd(["--x"], base / "g.log", tp.for_tool(None, ROOT), base / "s.cfg"), models)
        bare_ok("hybrid_cost", hc.client_cmd(["--x"], base / "g.log", tp.for_tool("bare", ROOT), base / "s.cfg"))

        # mem_ab: each variant's own checkout; --profile old as before.
        import mem_ab
        ns = argparse.Namespace(window=False, minutes=1.0, profile=None, bare=False)
        out = base / "mem"
        out.mkdir()
        shipped_ok("mem_ab", mem_ab.client_cmd(ROOT, ["--sw"], out, ns, 36900, mem_ab.variant_profile(ROOT, ns)), models)
        ns.bare = True
        bare_ok("mem_ab", mem_ab.client_cmd(ROOT, [], out, ns, 36900, mem_ab.variant_profile(ROOT, ns)))
        ns.bare, ns.profile = False, "old"
        old = mem_ab.client_cmd(ROOT, [], out, ns, 36900, mem_ab.variant_profile(ROOT, ns))
        check("mem_ab --profile old: the three add-ons (their clones now), no pack", not any(x.startswith("--models-dir") for x in old)
              and any(x.startswith("--addons=") and x.count(",") == 2 for x in old), str(old))
        (out / "settings.cfg").write_text("old", encoding="utf-8")
        mem_ab.client_cmd(ROOT, [], out, ns, 36900, mem_ab.variant_profile(ROOT, ns))
        check("mem_ab: settings file made fresh", not (out / "settings.cfg").exists())

        # soak: the driver joins the profile's add-ons; bare keeps only the driver; --dry-run prints the line.
        import soak
        driver = os.path.join(os.path.dirname(soak.__file__), "driver")
        sa = argparse.Namespace(profile=None, bare=False, addons="", godot="godot", godot_arg=[], udp=1, client_port=2,
                                python="python", rcon=3, client_arg=[])
        sa.client_profile = soak.soak_profile(sa)
        cmd = soak.client_cmd(sa, str(base), str(base / "s.cfg"), "st.json", "fr.jsonl")
        shipped_ok("soak", cmd, models)
        adds = [x for x in cmd if x.startswith("--addons=")]
        check("soak shipped: the driver last in --addons=", adds and adds[0].endswith(pathlib.Path(driver).as_posix()), str(adds))
        sa.bare = True
        sa.client_profile = soak.soak_profile(sa)
        bare_ok("soak", soak.client_cmd(sa, str(base), str(base / "s.cfg"), "st.json", "fr.jsonl"), tool_addon=driver)
        sa.bare, sa.addons = False, str(base / "zips")
        sa.client_profile = soak.soak_profile(sa)
        adds = [x for x in soak.client_cmd(sa, str(base), "s", "st", "fr") if x.startswith("--addons=")]
        check("soak --addons: replaces the profile's add-ons", adds == ["--addons=" + ",".join([str(base / "zips"), driver])], str(adds))
        for extra, want in (([], "profile: shipped"), (["--bare"], "profile: bare")):
            r = subprocess.run([sys.executable, str(TOOLS / "bench" / "soak" / "soak.py"), "--out", str(base / "soak"), "--dry-run",
                                "--godot", "godot"] + extra, capture_output=True, text=True, encoding="utf-8", errors="replace",
                               env=dict(os.environ), timeout=120)
            lines = (r.stdout or "").splitlines()
            check(f"soak --dry-run {extra or 'default'}: the profile line first", r.returncode == 0 and lines and lines[0].startswith(want),
                  (r.stdout or "")[:300] + (r.stderr or "")[-300:])
            check(f"soak --dry-run {extra or 'default'}: the client command", any(ln.startswith("client: ") and "--soak=" in ln for ln in lines))

        # Elsewhere than on Windows (CI) it can be loaded and says its command line too: no Windows library is asked for.
        code = ("import ctypes, runpy, sys\n"
                "import subprocess, asyncio  # (what the standard library makes of the platform is this one's)\n"
                "sys.path[:0] = [%r, %r]\n"
                "import frame_cap, owner_game, stop_on, test_profile, test_telemetry\n"
                "del ctypes.WinDLL\nsys.platform = 'linux'\nimport soak\nprint('LOADED')" % (str(TOOLS), str(TOOLS / "bench" / "soak")))
        code = code.replace("del ctypes.WinDLL", "vars(ctypes).pop('WinDLL', None)")
        r = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True)
        check("soak loads without Windows' libraries", r.returncode == 0 and "LOADED" in r.stdout, r.stderr[-300:])

        # quit_soak
        import quit_soak
        qa = argparse.Namespace(godot="godot", safe=False, factorio_port=1, port=2, settings_file="user://q.cfg",
                                headless=False, settle="on", client_arg=[])
        shipped_ok("quit_soak", quit_soak.build_cmd(qa, 5.0, tp.for_tool(None, ROOT)), models)
        bare_ok("quit_soak", quit_soak.build_cmd(qa, 5.0, tp.for_tool("bare", ROOT)))

        # belt_view_check, belt_walk_check
        import belt_view_check as bvc
        va = argparse.Namespace(godot_arg=[], client_port=4, client_arg=["--y"], daytime="0", draw_dump="on",
                                settle_max=10, first_bs=10, seconds=1)
        cmd, shots = bvc.client_cmd(va, "godot", ROOT, [1, 2, 3], base, "", base / "s.cfg", "0,90,40,ortho", True, tp.for_tool(None, ROOT))
        shipped_ok("belt_view_check", cmd, models)
        check("belt_view_check: capture, camera and screenshots still given", any(x.startswith("--belt-capture=") for x in cmd)
              and "--camera=0,90,40,ortho" in cmd and len(shots) > 0 and "--y" in cmd)
        cmd, _ = bvc.client_cmd(va, "godot", ROOT, [1, 2, 3], base, "", base / "s.cfg", None, False, tp.for_tool("bare", ROOT))
        bare_ok("belt_view_check", cmd)
        import belt_walk_check as bwc
        wa = argparse.Namespace(client_port=4, route="fast", client_arg=[])
        cmd = bwc.client_cmd(wa, "godot", ROOT, [1, 2, 3], base, base / "s.cfg", "top", 60, [20], tp.for_tool(None, ROOT))
        shipped_ok("belt_walk_check", cmd, models)
        check("belt_walk_check: probe and dump still given", any(x.startswith("--stutter-probe=") for x in cmd)
              and any(x.startswith("--belt-draw-dump=") for x in cmd))
        bare_ok("belt_walk_check", bwc.client_cmd(wa, "godot", ROOT, [1, 2, 3], base, base / "s.cfg", "top", 60, [], tp.for_tool("bare", ROOT)))

        # belt_sim_suite: its --profile handed to belt_walk_check (none given: walk_check's own default).
        import belt_sim_suite as bss
        spot = {"id": "s", "at": [1, 2], "size": 32}
        w = bss.walk_cmd(ROOT, base / "save.zip", (1, 2, 3), spot, base, [], "bare")
        check("belt_sim_suite walk: --profile=bare passed on", "--profile=bare" in w, str(w))
        w = bss.walk_cmd(ROOT, base / "save.zip", (1, 2, 3), spot, base, [], None)
        check("belt_sim_suite walk: no profile given, none passed", not any(x.startswith("--profile") for x in w))

        parse_ok("test_profile.add_arguments", tp.add_arguments)
        # Every tool's own parser has --profile and --bare.
        for rel in ("bench/compare_builds.py", "bench/hybrid_cost.py", "bench/mem_ab.py", "bench/soak/soak.py", "quit_soak.py",
                    "belt_view_check.py", "belt_walk_check.py", "belt_sim_suite.py"):
            r = subprocess.run([sys.executable, str(TOOLS / rel), "--help"], capture_output=True, text=True, encoding="utf-8",
                               errors="replace", timeout=60)
            check(f"{rel} --help: --profile and --bare", r.returncode == 0 and "--profile" in r.stdout and "--bare" in r.stdout,
                  (r.stdout or "")[-200:] + (r.stderr or "")[-300:])
        check("record() of a tool's profile holds no folder", "folder" not in str(tp.record(tp.for_tool(None, ROOT))))

        # Fake repo with extra packs: for_tool isolates Zenith.zip and record() keeps excluded pack names with no folders.
        fake = base / "fake_repo"
        (fake / "models" / "Cozy").mkdir(parents=True)
        (fake / "models" / "Zenith.zip").write_bytes(b"PK" + b"\0" * 100)
        (fake / "models" / "Rustic.zip").write_bytes(b"PK")
        fp = tp.for_tool(None, fake, env={})
        zonly = fake.joinpath(*tp.ZENITH_ONLY_REL)
        check("for_tool with extra packs uses models-zenith/ + shared pack-cache",
              f"--models-dir={zonly.as_posix()}" in fp["args"]
              and f"--pack-cache={fake.joinpath(*tp.CACHE_REL).as_posix()}" in fp["args"], str(fp["args"]))
        frec = tp.record(fp)
        check("record() keeps excluded packs and no folder path",
              frec.get("models_excluded") == ["Cozy", "Rustic.zip"]
              and "excluded packs: Cozy, Rustic.zip" in frec["line"]
              and "folder" not in str(frec) and base.name not in str(frec), str(frec))
        fp_extra = tp.for_tool(None, fake, env={tp.ENV_EXTRA_PACKS: "1"})
        check("for_tool with ZENITH_TEST_EXTRA_PACKS=1 keeps full models/",
              f"--models-dir={(fake / 'models').as_posix()}" in fp_extra["args"]
              and "models_excluded" not in fp_extra, str(fp_extra["args"]))

    print("all passed" if not failures else f"{len(failures)} failed: {', '.join(failures)}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
