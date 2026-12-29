"""tools/bench/walk_bench.py without a server or client: its arguments (views, cameras, the exported build,
the refusals), the client's command and settings lines, and the summary maths on made-up probe frames
(percentiles as the probe takes them, main = scripts + after them, render wait = `flush`, the render thread's
lag, the 100-300 ms stalls and their spacing, the worst frames' parts)."""
import contextlib
import io
import json
import pathlib
import subprocess
import sys
import tempfile

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
sys.path.insert(0, str(TOOLS / "bench"))
import compare_builds as cb  # noqa: E402
import governor_log  # noqa: E402
import test_profile  # noqa: E402
import walk_bench as wb  # noqa: E402

failures = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + (f": {detail}" if detail and not ok else ""), flush=True)
    if not ok:
        failures.append(name)


def refused(argv):
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            wb.parse_args(argv)
    except SystemExit as e:
        return e.code != 0
    return False


def frame(ms, process, phases=None, segs=None, tick=0, pipelines=0):
    """A probe frame row: [0] frame ms ... [11] server_tick, [12] _process ms, [14] subtrees, [15] pipelines, [19] phases."""
    row = [ms] + [0.0] * 10 + [tick, process, 0.0, segs or {}, pipelines, 0, 0, {}, phases or {}, [0, 0, 0, 0]]
    return row


# Lines as ups_governor.gd prints them (client/tests/ups_governor_v2_test.gd checks the same form).
GOVERNOR = """[governor] 31.0 s: step 0 -> 3 of 19 (updates slowed to level 0 -> 2, minimap refreshes 1 -> 2x apart): game at 41.0 UPS for 2 s
[governor] 40.0 s: server step 0 -> 2 of 16 (updates slowed to level 0 -> 2): the server holds 60 UPS, game at 55.0 UPS here
STUTTER something else
[governor] 95.5 s: step 3 -> 2 of 19 (minimap refreshes 2 -> 1x apart): back at 60 for 30 s
[governor] 140.0 s: step 2 -> 1 of 19 (updates slowed to level 2 -> 1): back at 60 for 30 s
"""


def governor_checks(d: pathlib.Path) -> None:
    log = d / "client.out"
    log.write_text(GOVERNOR, encoding="utf-8")
    walk = {"clock": {"walk_from_s": 80.0, "walk_to_s": 110.0}}
    rec = governor_log.measured(walk, [log])
    check("governor: a level from the warm-up counts at the start; one step while measured",
          (rec["client"], rec["server"], rec["steps"]) == ({"start": 3, "end": 2}, {"start": 2, "end": 2}, 1), str(rec))
    calm = governor_log.measured(walk, [d / "none.log"])
    check("governor: no lines: nothing held back", calm["steps"] == 0 and calm["client"] == {"start": 0, "end": 0}, str(calm))
    check("governor: an older client's probe: not known", governor_log.measured({"frames": []}, [log]) is None)
    check("governor: the same in both runs: no warning", governor_log.warning({"a": calm, "b": calm}) == "")
    check("governor: another level: a warning", "WARNING" in governor_log.warning({"a": calm, "b": rec}))
    check("governor: known for one run only: a warning", "not known" in governor_log.warning({"a": calm, "b": None}))
    warn = cb.governor_warning({"stand": {"v1": [{"governor": calm}], "v2": [{"governor": rec}]}, "laps": {"v1": [{"governor": calm}], "v2": [{"governor": calm}]}})
    check("compare_builds: warns for the scenario that differs only", warn.startswith("stand: WARNING") and "v2 run 1" in warn and "laps" not in warn, warn)
    probe = {"summary": {"walk": dict.fromkeys(("p50", "p99", "worst", "over16", "over33", "frames", "gpu_p50"), 1)}, **walk}
    (d / "probe.json").write_text(json.dumps(probe), encoding="utf-8")
    (d / "client.log").write_text(GOVERNOR, encoding="utf-8")
    (d / "factorio.log").write_text("", encoding="utf-8")
    check("compare_builds: a run's figures hold it", cb.measure(d).get("governor") == rec)

    frames = [frame(10.0, 5.0) for _ in range(600)]
    run = {"route": "short", "client_quit": True, "client_exit_code": 0}
    for name, setup, rc_want in (("left out", ["cozy-shaders"], 0), ("still running", ["immersive-weather"], 1)):
        (d / "probe.json").write_text(json.dumps({"frames": frames, **walk, "setup": {"addons": [{"id": x} for x in setup]}}), encoding="utf-8")
        said = io.StringIO()
        with contextlib.redirect_stdout(said):
            rc = wb.finish(wb.parse_args(["--route", "short", "--diagnostic", "--without-addon", "immersive-weather"]), d, dict(run))
        s = json.loads((d / "summary.json").read_text(encoding="utf-8"))
        check("--without-addon, %s: exit %d" % (name, rc_want), rc == rc_want and ("ADDON_NOT_LEFT_OUT" in str(s.get("invalid_reasons"))) == bool(rc), str(s.get("validation")))
        check("a held level doesn't make the run invalid; summary and text say it (%s)" % name,
              s["governor"] == rec and "Hold 60 UPS: client level 3 -> 2" in said.getvalue(), said.getvalue()[-400:])


def without_checks(d: pathlib.Path) -> None:
    ids = ["cozy-shaders", "immersive-weather"]
    fake = {"profile": "shipped", "zenith": True, "complete": True, "missing": [], "packs": [], "line": "x",
            "addons": [{"id": x, "version": "1", "folder": "a/" + x} for x in ids], "args": ["--models-dir=m", "--addons=a/cozy-shaders,a/immersive-weather"]}
    real = test_profile.resolve
    test_profile.resolve = lambda *a, **k: json.loads(json.dumps(fake))
    try:
        p = test_profile.for_tool(without=["immersive-weather"])
        check("without: its folder is gone, the rest stays", p["args"] == ["--models-dir=m", "--addons=a/cozy-shaders"], str(p["args"]))
        check("without: the profile's line and record say so", p["line"].endswith("left out: immersive-weather")
              and "immersive-weather 1" not in p["line"] and test_profile.record(p)["left_out"] == ["immersive-weather"], p["line"])
        check("without: none left: --no-addons", test_profile.for_tool(without=ids)["args"] == ["--models-dir=m", "--no-addons"])
        try:
            test_profile.for_tool(without=["wether"])
            check("without: a wrong name stops the run", False)
        except SystemExit as e:
            check("without: a wrong name stops the run", "wether" in str(e) and "immersive-weather" in str(e), str(e))
    finally:
        test_profile.resolve = real
    cfg = d / "settings.cfg"
    wb.write_settings(cfg, wb.parse_args(["--without-addon", "immersive-weather"]))
    text = cfg.read_text()
    check("without: off in the run's own settings, [meta] still last", "[addons]\n\nimmersive-weather=false\n\n[meta]" in text and text.count("[meta]") == 1, text)
    wb.write_settings(cfg, wb.parse_args([]))
    check("without: nothing about add-ons otherwise", "[addons]" not in cfg.read_text())


LOG = pathlib.Path(tempfile.mkdtemp()) / "client.out"


def main() -> int:
    LOG.write_text("D3D12 12_0 - Forward+ - Using Device #0: X\nUpscaling: NVIDIA DLSS through the engine hook (a)\n")
    import test_telemetry
    kept_metrics, test_telemetry.record_metrics = test_telemetry.record_metrics, lambda *a, **k: None
    try:
        governor_checks(pathlib.Path(tempfile.mkdtemp()))
    finally:
        test_telemetry.record_metrics = kept_metrics
    without_checks(pathlib.Path(tempfile.mkdtemp()))
    a = wb.parse_args([])
    check("defaults: window view, render thread separate, route fast", (a.view, a.render_thread, a.route) == ("window", "separate", "fast"))
    check("defaults: the walk's ortho test camera", a.camera == "top" and wb.camera_value(a) == "0,85,92.31,ortho", str(wb.camera_value(a)))
    check("defaults: three ports and the bus start", a.port_list == [35620, 35621, 35622] and a.at_xy == (-62.0, -26.0))
    out = pathlib.Path("run")
    cmd = wb.client_command(a, "godot.exe", out, out / "settings.cfg", ["--models-dir=x"])
    before, after = cmd[:cmd.index("--")], cmd[cmd.index("--") + 1:]
    check("source: --path the checkout's client, muted, the render thread, before --",
          "--path" in before and "Dummy" in before and before[before.index("--render-thread") + 1] == "separate", str(before))
    check("source: the profile's arguments and the probe after --", "--models-dir=x" in after and any(x.startswith("--stutter-probe=") and x.endswith("@fast") for x in after))
    check("no capture, dump or screenshots", not any(x.startswith(("--belt-capture", "--belt-draw-dump", "--screenshot")) for x in cmd))
    check("window view: windowed 1920x1080 in the run's settings", wb.settings_lines(a)[:2] == ['window_mode="windowed"', 'resolution="1920x1080"'])

    d = wb.parse_args(["--view", "4k-dlss", "--exe", "Z/Zenith.exe"])
    lines = wb.settings_lines(d)
    check("4k-dlss: full screen 3840x2160, DLSS at 0.66, consent, no fps cap or vsync, render thread",
          all(x in lines for x in ['window_mode="fullscreen"', 'resolution="3840x2160"', 'upscaler="dlss"', "render_scale=0.66",
                                   "dlss_consent=true", "fps_cap=0", "vsync=false", "render_thread=true"]), str(lines))
    check("4k-dlss: the normal angled view (no --camera)", d.camera == "free" and wb.camera_value(d) is None)
    dc = wb.client_command(d, "Z/Zenith.exe", out, out / "settings.cfg", [])
    check("exported build: no --path, --dlss-consent=yes, no --camera", "--path" not in dc and "--dlss-consent=yes" in dc
          and not any(x.startswith("--camera=") for x in dc), str(dc))
    cfg = pathlib.Path(tempfile.mkdtemp()) / "settings.cfg"
    wb.write_settings(cfg, d)
    text = cfg.read_text()
    meta = text.split("[meta]", 1)[1] if "[meta]" in text else ""
    check("settings file: [meta] full_screen_resolution=true (the resolution kept in full screen)",
          "full_screen_resolution=true" in meta and 'resolution="3840x2160"' in text.split("[meta]", 1)[0] and text.count("[meta]") == 1, text)
    check("--driver pins --rendering-driver before --", (lambda c: "--rendering-driver" in c[:c.index("--")] and "vulkan" in c)(
        wb.client_command(wb.parse_args(["--driver", "vulkan"]), "g.exe", out, out / "s.cfg", [])))
    check("--camera passes through", wb.camera_value(wb.parse_args(["--camera", "30,40,50"])) == "30,40,50")
    check("--render-thread safe", wb.parse_args(["--render-thread", "safe"]).render_thread == "safe")
    check("refused: 4k-dlss with the render thread safe", refused(["--view", "4k-dlss", "--render-thread", "safe"]))
    check("refused: --exe with --profile", refused(["--exe", "Z.exe", "--profile", "bare"]))
    check("refused: two ports", refused(["--ports", "1,2"]))
    check("--client-setting joins the view's lines", wb.settings_lines(wb.parse_args(["--client-setting", "grass_3d=\"off\""]))[-1] == 'grass_3d="off"')

    # Bad --client-setting values: the client refuses the whole file on one (it starts on its defaults), so the
    # harness quotes a bare word and refuses what would still not load (cfg_check.py).
    import cfg_check

    def written(*settings):
        c = pathlib.Path(tempfile.mkdtemp()) / "settings.cfg"
        argv = []
        for x in settings:
            argv += ["--client-setting", x]
        try:
            wb.write_settings(c, wb.parse_args(argv))
        except SystemExit as e:
            return "refused: %s" % e
        return c.read_text()

    w = written("shadows=medium", "ssao=true", "render_scale=0.8", 'look="factorio"')
    check("a bare word is written quoted", 'shadows="medium"' in w and "ssao=true" in w and "render_scale=0.8" in w
          and 'look="factorio"' in w, w)
    check("the written file loads", cfg_check.check_text(w) == [], str(cfg_check.check_text(w)))
    check("refused: an unclosed string", written('look="factorio').startswith("refused:"))
    check("refused: two words", written("look=factorio look").startswith("refused:"))
    check("refused: no key=value", written("ssao").startswith("refused:"))
    check("refused: text after the string", written('look="a"b').startswith("refused:"))
    check("cfg_check: an unquoted string fails", cfg_check.check_text("[graphics]\nshadows=medium\n") != [])
    check("cfg_check: Godot literals and a value over lines load", cfg_check.check_text(
        '[a]\nv=Vector2(1, 2)\nl=[1, "x"]\nd={\n"k": 1\n}\ns=&"n"\nn=-1.5e3\nz=null\n') == [],
        str(cfg_check.check_text('[a]\nv=Vector2(1, 2)\nl=[1, "x"]\nd={\n"k": 1\n}\ns=&"n"\nn=-1.5e3\nz=null\n')))
    check("cfg_check: a key before any section fails", cfg_check.check_text("a=1\n") != [])

    # The maths.
    check("pct: the probe's ceil(p*n)-th", wb.pct([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.9) == 9 and wb.pct([5], 0.99) == 5 and wb.pct([], 0.5) == 0.0)
    frames = []
    for i in range(100):
        # As the probe has them: after_process (end of _process to the next frame) holds flush, which holds
        # the deferred calls (ap_deferred) that run first in it.
        frames.append(frame(10.0, 6.0, {"after_process": 3.0, "flush": 2.0, "ap_deferred": 0.5, "rt_lag": 3.0}))
    # Stalls: 150 ms frames after frames 20, 50 and 80 (gaps: 29 x 10 ms + 150 = 0.44 s each), one over 300 ms.
    for at in (80, 50, 20):
        frames.insert(at, frame(150.0, 6.0, {"after_process": 141.0, "flush": 140.0, "ap_deferred": 0.5, "w_cliff_wall": 120.0}, {"World itself": 121.0}))
    frames.append(frame(400.0, 380.0, {"after_process": 2.0, "flush": 1.0, "ap_deferred": 0.0, "rt_behind": 1}))
    s = wb.summarize({"frames": frames})
    check("frames counted", s["frames"] == 104, str(s["frames"]))
    check("frame percentiles", s["frame"]["p50"] == 10.0 and s["frame"]["p99"] == 150.0 and s["frame"]["max"] == 400.0, str(s["frame"]))
    check("made-up frames as the probe's: after_process >= flush >= ap_deferred",
          all(r[19]["after_process"] >= r[19]["flush"] >= r[19]["ap_deferred"] for r in frames))
    check("render wait = flush - ap_deferred", s["render_wait"]["p50"] == 1.5 and s["render_wait"]["max"] == 139.5, str(s["render_wait"]))
    check("main = frame - render wait (the wait not counted twice)", s["main"]["p50"] == 8.5 and s["main"]["max"] == 399.0
          and s["worst"][1]["main"] == 10.5, str(s["main"]))
    check("rt lag from the frames that have it", s["rt_lag"]["n"] == 100 and s["rt_lag"]["p50"] == 3.0, str(s["rt_lag"]))
    check("frames still behind", s["rt_behind_frames"] == 1)
    check("stalls: three of 100-300 ms, one over", s["stalls"]["100_300"] == 3 and s["stalls"]["over_300"] == 1, str(s["stalls"]))
    check("stalls: their median gap", abs(s["stalls"]["gap_p50_s"] - 0.45) < 1e-6, str(s["stalls"]))
    check("over 33 ms", s["over"]["33"] == 4)
    check("worst frames: ten, longest first", len(s["worst"]) == 10 and s["worst"][0]["frame"] == 400.0)
    w = s["worst"][1]
    check("a worst frame's parts: probe phases and subtrees", w["parts"].get("flush") == 140.0 and w["parts"].get("w_cliff_wall") == 120.0
          and w["parts"].get("seg:World itself") == 121.0, str(w))
    check("a wait never below 0", wb.frame_parts(frame(5.0, 4.0, {"flush": 0.2, "ap_deferred": 0.3}))["render_wait"] == 0.0)
    eng = wb.engine_conditions({"engine": {"driver": "d3d12", "render_thread": "separate"}}, [LOG])
    check("engine: the probe's record, the API without the device, the Upscaling lines, DLSS ran",
          eng["driver"] == "d3d12" and eng["api"] == "D3D12 12_0 - Forward+" and len(eng["upscaling"]) == 1 and eng["dlss_ran"], str(eng))
    LOG.write_text("Vulkan 1.4.0 - Forward+ - Using Device #0: X\nUpscaling: dlss can't run here (no runtime): FSR 2.2 this run\n")
    check("engine: a fallback is not DLSS", not wb.engine_conditions({}, [LOG])["dlss_ran"])
    check("no rt lag without it", wb.summarize({"frames": [frame(10.0, 5.0)]})["rt_lag"] is None)
    check("format prints the three lines", all(k in wb.format_summary(s) for k in ("frame ", "main ", "render wait", "rt lag", "stalls")))

    # A fake client that prints 30 lines and quits with code 3 before any walk: the exit code and the last 20 lines are kept.
    fake_out = LOG.parent
    fake = subprocess.Popen([sys.executable, "-c", "import sys; [print('line %d' % i) for i in range(30)]; sys.exit(3)"],
                            stdout=open(fake_out / "client.out", "w", encoding="utf-8"), stderr=subprocess.STDOUT)
    fake.wait()
    run_info: dict = {}
    wb.record_client_end(run_info, fake, fake_out)
    check("fake client: exit code kept", run_info.get("client_exit_code") == 3, str(run_info.get("client_exit_code")))
    check("fake client: last 20 lines kept", run_info.get("client_last_lines") == ["line %d" % i for i in range(10, 30)],
          str(run_info.get("client_last_lines"))[:120])
    running = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"])
    still: dict = {}
    wb.record_client_end(still, running, fake_out)
    running.kill()
    running.wait()
    check("a client still running records nothing", "client_exit_code" not in still)
    wb.write_early_summary(run_info, fake_out, "the walk wasn't finished")
    early = json.loads((fake_out / "summary.json").read_text(encoding="utf-8"))
    check("early summary.json: why, exit code and tail", early["incomplete"] and early["run"]["client_exit_code"] == 3
          and len(early["run"]["client_last_lines"]) == 20, str(early)[:120])

    # cam-spike F0: route fly against the mock, headless; the summary by leg.
    f = wb.parse_args(["--route", "fly", "--mock", "--headless", "--fly-speed", "128"])
    fcmd = wb.client_command(f, "godot.exe", out, out / "settings.cfg", [])
    fbefore, fafter = fcmd[:fcmd.index("--")], fcmd[fcmd.index("--") + 1:]
    check("fly: headless before --, free camera, the speed and --te-timers after", "--headless" in fbefore and f.camera == "free"
          and "--probe-fly-speed=128" in fafter and "--te-timers" in fafter and not any(x.startswith("--camera=") for x in fafter), str(fcmd))
    rows = [frame(10.0, 5.0, {"leg": 0, "cam_v": 0.0}), frame(12.0, 5.0, {"leg": 0}),
            frame(40.0, 30.0, {"leg": 1, "cam_v": 128.0, "cut": 1, "lod_sw": 900, "c_lod_fades": 4, "c_surfaces": 10, "pl_draw": 2,
                               "pre_process": 1.0, "after_process": 9.0, "cpu": 3.0}),
            frame(20.0, 10.0, {"leg": 1, "cam_v": 130.0, "lod_sw": 16})]
    fs = wb.summarize({"frames": rows, "legs": ["0 stand", "1 fly"], "fly_speed": 128})
    legs = fs.get("legs") or []
    check("fly summary: two legs by name, frames and seconds", [g["name"] for g in legs] == ["0 stand", "1 fly"]
          and legs[1]["frames"] == 2 and legs[1]["seconds"] == 0.06, str(legs)[:200])
    check("fly summary: scripts = frame less pre/after-process, cuts, switches, fades, surfaces, pipelines in slow frames",
          legs[1]["scripts"]["max"] == 30.0 and legs[1]["cuts"] == 1 and legs[1]["lod_switches_max"] == 900
          and legs[1]["pipelines_in_slow"] == 2 and legs[1]["cam_speed"]["max"] == 130.0 and legs[1]["worst"][0]["cpu"] == 3.0,
          str(legs[1])[:300])
    check("fly summary: printed by leg", "1 fly" in wb.format_summary(fs) and "cuts 1" in wb.format_summary(fs))
    check("a walk without legs has no leg table", "legs" not in wb.summarize({"frames": rows[:2]}))

    r = subprocess.run([sys.executable, str(TOOLS / "bench" / "walk_bench.py"), "--help"], capture_output=True, text=True,
                       encoding="utf-8", errors="replace", timeout=60)
    check("--help: --view, --exe, --render-thread, --profile, --diagnostic", r.returncode == 0 and all(
        x in r.stdout for x in ("--view", "--exe", "--render-thread", "--profile", "--camera", "--diagnostic")), (r.stderr or "")[-300:])

    # Workstream 1.1: empty, malformed, non-finite, and incomplete probe rejection.
    import test_telemetry as _tt
    recorded_metrics = []
    orig_record_metrics = _tt.record_metrics

    def _capture_metrics(prefix, values, **kwargs):
        recorded_metrics.append((prefix, dict(values), dict(kwargs)))
        return len(values)

    _tt.record_metrics = _capture_metrics
    try:
        tdir = pathlib.Path(tempfile.mkdtemp())

        # 1. Empty frames -> INVALID, rc=1, no valid=True metric emitted.
        d_empty = tdir / "empty"
        d_empty.mkdir()
        (d_empty / "probe.json").write_text(json.dumps({"frames": []}), encoding="utf-8")
        recorded_metrics.clear()
        rc_empty = wb.finish(wb.parse_args([]), d_empty, {"route": "fast", "client_quit": True, "client_exit_code": 0})
        s_empty = json.loads((d_empty / "summary.json").read_text(encoding="utf-8"))
        check("empty frames: rc=1, INVALID, valid=False, no production metric",
              rc_empty == 1 and s_empty["status"] == "INVALID" and not s_empty["valid"]
              and "EMPTY_FRAMES" in s_empty["validation"]["reasons"] and not recorded_metrics, str(s_empty))

        # 2. Malformed JSON -> INVALID, rc=1, summary.json keeps diagnostic info.
        d_bad_json = tdir / "bad_json"
        d_bad_json.mkdir()
        (d_bad_json / "probe.json").write_text("{not valid json", encoding="utf-8")
        rc_bad = wb.finish(wb.parse_args([]), d_bad_json, {"route": "fast", "client_exit_code": 2})
        s_bad = json.loads((d_bad_json / "summary.json").read_text(encoding="utf-8"))
        check("malformed probe.json: rc=1, INVALID",
              rc_bad == 1 and s_bad["status"] == "INVALID" and "MALFORMED_PROBE" in s_bad["validation"]["reasons"], str(s_bad))

        # 3. Non-finite and negative timing values -> INVALID, rc=1, not silently dropped.
        v_nan = wb.validate_probe({"frames": [frame(10.0, 5.0), frame(float("nan"), 5.0)]}, diagnostic=True)
        v_neg = wb.validate_probe({"frames": [frame(-1.0, 5.0)]}, diagnostic=True)
        v_neg_phase = wb.validate_probe({"frames": [frame(10.0, 5.0, {"flush": -2.0})]}, diagnostic=True)
        check("non-finite and negative timing rejected",
              not v_nan["valid"] and "NON_FINITE_TIMING" in v_nan["reasons"]
              and not v_neg["valid"] and "INVALID_TIMING" in v_neg["reasons"]
              and not v_neg_phase["valid"] and "INVALID_TIMING" in v_neg_phase["reasons"],
              str((v_nan, v_neg, v_neg_phase)))

        # 4. Incomplete run (client timeout / short duration on full route) -> INVALID.
        d_inc = tdir / "incomplete"
        d_inc.mkdir()
        (d_inc / "probe.json").write_text(json.dumps({"frames": [frame(10.0, 5.0), frame(11.0, 5.0)]}), encoding="utf-8")
        recorded_metrics.clear()
        rc_inc = wb.finish(wb.parse_args(["--route", "fast"]), d_inc, {"route": "fast", "client_quit": False})
        s_inc = json.loads((d_inc / "summary.json").read_text(encoding="utf-8"))
        check("incomplete fast run: rc=1, INVALID, telemetry valid=False",
              rc_inc == 1 and s_inc["status"] == "INVALID"
              and "CLIENT_TIMEOUT" in s_inc["validation"]["reasons"]
              and "INCOMPLETE_DURATION" in s_inc["validation"]["reasons"]
              and all(m[2].get("valid") is False for m in recorded_metrics), str(s_inc))

        # 5. Explicit --diagnostic short run -> PASS (diagnostic=True, qualifies_production=False, telemetry valid=False).
        d_diag = tdir / "diag"
        d_diag.mkdir()
        (d_diag / "probe.json").write_text(json.dumps({"frames": [frame(10.0, 5.0), frame(11.0, 5.0)]}), encoding="utf-8")
        recorded_metrics.clear()
        rc_diag = wb.finish(wb.parse_args(["--route", "fast", "--diagnostic"]), d_diag, {"route": "fast", "client_quit": True, "client_exit_code": 0})
        s_diag = json.loads((d_diag / "summary.json").read_text(encoding="utf-8"))
        check("diagnostic short run: rc=0, diagnostic=True, qualifies_production=False",
              rc_diag == 0 and s_diag["status"] == "PASS" and s_diag["diagnostic"] is True
              and s_diag["qualifies_production"] is False
              and len(recorded_metrics) == 1
              and recorded_metrics[0][0].startswith("walk_bench.diag.")
              and recorded_metrics[0][2].get("qualifies_production") is False, str((s_diag, recorded_metrics)))

        # 6. Valid production-like run -> PASS, qualifies_production=True, telemetry valid=True.
        d_ok = tdir / "valid_short"
        d_ok.mkdir()
        short_frames = [frame(10.0, 5.0) for _ in range(600)]  # 6.0 s matches route "short"
        for i, row in enumerate(short_frames):
            row[11] = 1000 + int(i * 0.6)  # the game ticks it saw: 60 a second
        (d_ok / "probe.json").write_text(json.dumps({"frames": short_frames}), encoding="utf-8")
        recorded_metrics.clear()
        rc_ok = wb.finish(wb.parse_args(["--route", "short"]), d_ok, {"route": "short", "client_quit": True, "client_exit_code": 0})
        s_ok = json.loads((d_ok / "summary.json").read_text(encoding="utf-8"))
        check("valid run: rc=0, PASS, qualifies_production=True, telemetry valid=True",
              rc_ok == 0 and s_ok["status"] == "PASS" and s_ok["qualifies_production"] is True
              and len(recorded_metrics) == 1 and recorded_metrics[0][2].get("valid") is True, str(s_ok))

        # The verdict (audit F045): speed held and the frame-time limit, not only well formed.
        def walk(name, ms, ups, count):
            d = tdir / name
            d.mkdir()
            rows = [frame(ms, 5.0) for _ in range(count)]
            for i, row in enumerate(rows):
                row[11] = 1000 + int(i * ms / 1000.0 * ups)
            (d / "probe.json").write_text(json.dumps({"frames": rows}), encoding="utf-8")
            recorded_metrics.clear()
            code = wb.finish(wb.parse_args(["--route", "short"]), d, {"route": "short", "client_quit": True, "client_exit_code": 0})
            return code, json.loads((d / "summary.json").read_text(encoding="utf-8"))

        rc_slow, s_slow = walk("ups40", 10.0, 40.0, 600)
        check("40 UPS: INVALID, rc=1, no figures saved as valid",
              rc_slow == 1 and s_slow["status"] == "INVALID" and not s_slow["valid"] and not s_slow["qualifies_production"]
              and "UPS_NOT_HELD" in s_slow["validation"]["reasons"]
              and all(m[2].get("valid") is False and not m[2].get("qualifies_production") for m in recorded_metrics),
              str((rc_slow, s_slow["validation"], recorded_metrics)))
        rc_long, s_long = walk("p99", 25.0, 60.0, 240)
        check("p99 25 ms at 60 UPS: FAIL with its own exit code, the figures still a valid measurement",
              rc_long == wb.EXIT_OVER_LIMIT and s_long["status"] == "FAIL" and s_long["valid"]
              and "FRAME_P99_OVER_LIMIT" in s_long["validation"]["reasons"], str((rc_long, s_long["validation"])))

        # compare_builds (audit F047): a run that doesn't count stays out of the table, which says how many did.
        import compare_builds as cb
        ok_run = {"frame_p50": 10.0, "frame_p99": 15.0, "ups": 60.0}
        slow_run = dict(ok_run, frame_p50=30.0, ups=40.0)
        slow_run["invalid"] = cb.invalid_reasons(slow_run)
        no_probe = {"ups": 60.0, "bridge_avg": 1.0}
        no_probe["invalid"] = cb.invalid_reasons(no_probe)
        check("compare_builds: slow, silent and timed-out runs don't count",
              cb.invalid_reasons(ok_run) == [] and slow_run["invalid"] and no_probe["invalid"]
              and cb.invalid_reasons(ok_run, 0, True))
        md = cb.table({"laps": {"A": [ok_run, ok_run, slow_run], "B": [ok_run, no_probe]}}, "A", "B")
        check("compare_builds: the table counts only good runs and says how many each side had",
              "A 2 of 3, B 1 of 2" in md and "| 10.0 ms | 10.0 ms |" in md and "A run 3 not counted" in md, md)
        md = cb.table({"laps": {"A": [slow_run], "B": [ok_run]}}, "A", "B")
        check("compare_builds: a side with no good run gives no comparison", "NO COMPARISON" in md and "Frame time" not in md, md)

        # 7. --summarize on empty probe returns exit code 1.
        r_sum = subprocess.run([sys.executable, str(TOOLS / "bench" / "walk_bench.py"), "--summarize", str(d_empty / "probe.json")],
                               capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=30)
        check("--summarize empty probe exits 1 with INVALID", r_sum.returncode == 1 and "INVALID" in r_sum.stdout, r_sum.stdout)

        # 8. format_cmd_line quotes Windows paths with spaces cleanly for cmd.txt.
        quoted = wb.format_cmd_line([r"C:\Program Files\Godot\godot.exe", "--path", r"D:\Games\Factorio 3D\client", "--probe-out", r"D:\Games\Factorio 3D\out\probe.json"])
        check("format_cmd_line quotes paths with spaces",
              '"C:\\Program Files\\Godot\\godot.exe"' in quoted and '"D:\\Games\\Factorio 3D\\client"' in quoted, quoted)

        # 9. Row 0.4 + 0.5: outback route, EXPECTED_ROUTE_SECONDS, out/return split, ups/fps, stamps, unexplained_slow_pct.
        ob = wb.parse_args(["--route", "outback"])
        ob_cmd = wb.client_command(ob, "godot.exe", out, out / "settings.cfg", [])
        check("outback: CLI passes @outback and EXPECTED_ROUTE_SECONDS is 32.0",
              any(x.startswith("--stutter-probe=") and x.endswith("@outback") for x in ob_cmd)
              and wb.EXPECTED_ROUTE_SECONDS.get("outback") == 32.0, str(ob_cmd))

        ob_frames = []
        # Leg 0 (out): 60 frames at 16.6667 ms (1.0 s), 60 UPS ticks, with chunk rebuilds, sheet bakes, slow frame, DH switches, ground apply.
        for i in range(60):
            ph = {"leg": 0, "after_process": 6.0, "pre_process": 0.2, "flush": 4.0, "ap_deferred": 0.5}
            fms = 16.6667
            pms = 10.0
            if i == 10:
                fms = 120.0
                pms = 18.0
                ph.update({"after_process": 98.0, "flush": 96.0, "ap_deferred": 1.0,
                           "pl_draw": 2, "tex_mem": 1.5, "buf_mem": 0.5,
                           "pc_ml_slow_make": 1, "w_ml_slow_make": 14.0,
                           "pc_ch_rebuilds": 3, "w_ch_rebuild": 6.5,
                           "pc_sheet_bake_initial": 2, "pc_sheet_bake_grow": 1, "w_sheet_bake": 2.1,
                           "pc_dh_level_sw": 4, "w_dh_level_sw": 1.2,
                           "pc_ground_apply": 1, "w_ground_apply": 3.4})
            ob_frames.append(frame(fms, pms, ph, {"World itself": pms}, tick=1000 + i, pipelines=2 if i == 10 else 0))
        # Leg 1 (turn): 6 frames
        for i in range(6):
            ob_frames.append(frame(16.6667, 8.0, {"leg": 1, "after_process": 8.0}, tick=1060 + i))
        # Leg 2 (return): 60 frames with cached return (0 chunk rebuilds, 1 return sheet bake, 1 shrink, 1 slow frame with fallback flush+draw+present)
        for i in range(60):
            ph = {"leg": 2, "after_process": 6.0, "pre_process": 0.2, "flush": 3.0, "ap_deferred": 0.5}
            fms = 16.6667
            pms = 9.0
            if i == 20:
                fms = 40.0
                pms = 10.0
                ph = {"leg": 2, "flush": 12.0, "draw": 6.0, "present": 2.0,
                      "pc_sheet_bake_return": 1, "pc_sheet_bake_shrink": 1, "w_sheet_bake": 1.5}
            ob_frames.append(frame(fms, pms, ph, {"World itself": pms}, tick=1066 + i))
        # Leg 3 (settle): 6 frames
        for i in range(6):
            ob_frames.append(frame(16.6667, 7.0, {"leg": 3, "after_process": 9.0}, tick=1126 + i))

        ob_probe = {"frames": ob_frames, "legs": ["0 out", "1 turn", "2 return", "3 settle"], "route_kind": "outback"}
        obs = wb.summarize(ob_probe)
        check("ups/fps computed when server_tick advances",
              obs["fps"] > 0.0 and obs["fps_p50"] > 0.0 and obs["ups"] is not None and 50.0 <= obs["ups"] <= 62.0,
              str((obs["fps"], obs["fps_p50"], obs["ups"])))
        check("ups is None when server_tick does not advance", wb.summarize({"frames": [frame(10.0, 5.0), frame(10.0, 5.0)]})["ups"] is None)
        stm = obs["stamps"]
        check("stamps aggregate all 7 categories",
              stm["pipelines"] == 2 and stm["tex_mem_events"] == 1 and stm["buf_mem_events"] == 1
              and stm["model_slow_makes"] == 1 and stm["chunk_rebuilds"] == 3
              and stm["sheet_bakes"] == {"initial": 2, "grow": 1, "shrink": 1, "return": 1, "total": 5}
              and stm["dh_level_switches"] == 4 and stm["ground_applies"] == 1,
              str(stm))
        # Slow frames: leg 0 has 120 ms (accounted 18 + 0.2 + 98 = 116.2, unexplained 3.8); leg 2 has 40 ms (fallback 10 + 12 + 6 + 2 = 30, unexplained 10).
        # Total unexplained = 13.8 / 160.0 = 8.625% -> 8.62 or 8.63%.
        check("unexplained_slow_pct accounts after_process and fallback flush+draw+present",
              abs(obs["unexplained_slow_pct"] - 8.62) < 0.05
              and obs["slow_frame_breakdown"]["slow_frames"] == 2
              and obs["slow_frame_breakdown"]["stamps"].get("pc_ch_rebuilds") == 3,
              str((obs["unexplained_slow_pct"], obs["slow_frame_breakdown"])))
        unexp_high = wb.summarize({"frames": [frame(50.0, 5.0, {})]})
        check("unexplained_slow_pct catches unattributed slow frame time",
              abs(unexp_high["unexplained_slow_pct"] - 90.0) < 0.01, str(unexp_high["unexplained_slow_pct"]))
        oret = obs.get("out_return") or {}
        check("outback split: out vs return legs populated with rebuilds, sheet bakes, stalls, unexplained_slow_pct",
              set(oret.keys()) == {"out", "return"}
              and oret["out"]["frames"] == 60 and oret["return"]["frames"] == 60
              and oret["out"]["chunk_rebuilds"] == 3 and oret["return"]["chunk_rebuilds"] == 0
              and oret["out"]["stalls"]["100_300"] == 1 and oret["return"]["stalls"]["100_300"] == 0
              and oret["out"]["sheet_bakes"]["initial"] == 2 and oret["return"]["sheet_bakes"]["return"] == 1
              and abs(oret["out"]["unexplained_slow_pct"] - 3.17) < 0.05
              and abs(oret["return"]["unexplained_slow_pct"] - 25.0) < 0.05,
              str(oret))
        ob_txt = wb.format_summary(obs)
        check("outback format_summary prints out-and-back split, ups/fps, unexplained, and stamps",
              all(tok in ob_txt for tok in ("out-and-back split", "ups ", "unexplained ", "stamps:", "dh_level_sw 4", "ground_apply 1"))
              and "fly speed" not in ob_txt,
              ob_txt)

        # 10. Row 0.4 + 0.5 edge cases: unexplained bounds, separate-thread overlap, UPS/FPS, negative mem, partial outback.
        s_no_slow = wb.summarize({"frames": [frame(10.0, 5.0, {"after_process": 4.0}, tick=10), frame(12.0, 6.0, {"after_process": 5.0}, tick=11)]})
        check("unexplained_slow_pct is 0.0 when no slow frames occur",
              s_no_slow["unexplained_slow_pct"] == 0.0 and s_no_slow["slow_frame_breakdown"]["slow_frames"] == 0,
              str(s_no_slow["slow_frame_breakdown"]))

        s_over_acc = wb.summarize({"frames": [frame(20.0, 15.0, {"pre_process": 5.0, "after_process": 15.0})]})
        s_fb_over = wb.summarize({"frames": [frame(20.0, 10.0, {"flush": 10.0, "draw": 10.0, "present": 10.0})]})
        s_neg_acc = wb.summarize({"frames": [frame(50.0, -10.0, {"pre_process": -5.0, "after_process": -5.0})]})
        check("unexplained_slow_pct stays bounded in [0.0, 100.0] under over-accounted and negative inputs",
              s_over_acc["unexplained_slow_pct"] == 0.0
              and s_fb_over["unexplained_slow_pct"] == 0.0
              and s_neg_acc["unexplained_slow_pct"] == 100.0,
              str((s_over_acc["unexplained_slow_pct"], s_fb_over["unexplained_slow_pct"], s_neg_acc["unexplained_slow_pct"])))

        # Separate render thread: after_process covers flush/draw/present so flush/draw/present are not double-counted.
        s_sep = wb.summarize({"frames": [frame(100.0, 10.0, {"pre_process": 1.0, "after_process": 50.0, "flush": 45.0, "draw": 30.0, "present": 5.0})]})
        check("separate render thread uses after_process without double-counting flush/draw/present",
              abs(s_sep["unexplained_slow_pct"] - 39.0) < 0.01, str(s_sep["unexplained_slow_pct"]))

        # UPS & FPS edge cases: constant tick, decreasing tick, single frame, empty frames, exact fencepost.
        s_const_tick = wb.summarize({"frames": [frame(16.0, 5.0, tick=500), frame(16.0, 5.0, tick=500)]})
        s_dec_tick = wb.summarize({"frames": [frame(16.0, 5.0, tick=500), frame(16.0, 5.0, tick=400)]})
        s_one_frame = wb.summarize({"frames": [frame(16.0, 5.0, tick=500)]})
        s_zero_frames = wb.summarize({"frames": []})
        s_exact_ups = wb.summarize({"frames": [frame(50.0, 5.0, tick=100), frame(16.666667, 5.0, tick=101), frame(16.666667, 5.0, tick=102)]})
        check("ups/fps edge cases (constant, decreasing, single frame, empty, exact fencepost)",
              s_const_tick["ups"] is None
              and s_dec_tick["ups"] is None
              and s_one_frame["ups"] is None and s_one_frame["fps"] == 62.5 and s_one_frame["fps_p50"] == 62.5
              and s_zero_frames["ups"] is None and s_zero_frames["fps"] == 0.0 and s_zero_frames["fps_p50"] == 0.0
              and abs(s_exact_ups["ups"] - 60.0) < 1e-5,
              str((s_const_tick["ups"], s_dec_tick["ups"], s_one_frame["ups"], s_one_frame["fps"], s_zero_frames["fps"], s_exact_ups["ups"])))

        # Unrounded UPS precision: 595 ticks over (595 / 59.4996) s = 59.4996 UPS must NOT round to 59.5.
        dt_ms_594996 = (595.0 / 59.4996) * 1000.0 / 600.0
        p_unrounded = {
            "frames": [frame(dt_ms_594996, 5.0, tick=10000 + int(round((i / 600.0) * 595))) for i in range(601)]
        }
        s_unrounded = wb.summarize(p_unrounded)
        check("summarize preserves raw UPS precision (59.4996 not rounded to 59.5)",
              s_unrounded["ups"] is not None
              and abs(s_unrounded["ups"] - 59.4996) < 1e-6
              and s_unrounded["ups"] < 59.5,
              str(s_unrounded["ups"]))

        # Negative tex_mem/buf_mem deltas (VRAM frees) pass validation and aggregate net MB.
        p_mem = {"frames": [frame(10.0, 5.0, {"tex_mem": 4.25, "buf_mem": -1.5}), frame(10.0, 5.0, {"tex_mem": -1.25, "buf_mem": 0.5})]}
        v_mem = wb.validate_probe(p_mem, diagnostic=True)
        s_mem = wb.summarize(p_mem)
        check("negative tex_mem/buf_mem deltas allowed and summed net",
              v_mem["valid"]
              and s_mem["stamps"]["tex_mem_events"] == 2 and abs(s_mem["stamps"]["tex_mem_mb_net"] - 3.0) < 1e-6
              and s_mem["stamps"]["buf_mem_events"] == 2 and abs(s_mem["stamps"]["buf_mem_mb_net"] - (-1.0)) < 1e-6,
              str((v_mem, s_mem["stamps"])))

        # Outback edge cases: missing return leg, omitted legs header with route_kind=outback, empty frames.
        p_partial_ob = {
            "frames": [frame(16.0, 5.0, {"leg": 0}), frame(20.0, 10.0, {"leg": 0, "after_process": 8.0})],
            "legs": ["0 out", "1 turn", "2 return", "3 settle"],
            "route_kind": "outback",
        }
        s_partial_ob = wb.summarize(p_partial_ob)
        v_partial_ob = wb.validate_probe(
            {"frames": [frame(16.0, 5.0, {"leg": 0}) for _ in range(1000)], "legs": ["0 out", "1 turn", "2 return", "3 settle"], "route_kind": "outback"},
            route="outback", diagnostic=False,
        )
        s_rk_only = wb.summarize({"frames": [frame(16.0, 5.0, {"leg": 0}), frame(16.0, 5.0, {"leg": 2})], "route_kind": "outback"})
        s_empty_ob = wb.summarize({"frames": [], "legs": ["0 out", "1 turn", "2 return", "3 settle"], "route_kind": "outback"})
        check("outback partial/missing return leg and empty frames handled cleanly without KeyError/ZeroDivisionError",
              s_partial_ob["out_return"]["out"]["frames"] == 2
              and s_partial_ob["out_return"]["return"]["frames"] == 0
              and s_partial_ob["out_return"]["return"]["unexplained_slow_pct"] == 0.0
              and "out-and-back split" in wb.format_summary(s_partial_ob)
              and not v_partial_ob["valid"] and "INCOMPLETE_LEGS" in v_partial_ob["reasons"]
              and s_rk_only["out_return"]["out"]["frames"] == 1 and s_rk_only["out_return"]["return"]["frames"] == 1
              and "out-and-back split" in wb.format_summary(s_rk_only)
              and s_empty_ob["out_return"]["out"]["frames"] == 0 and s_empty_ob["out_return"]["return"]["frames"] == 0
              and "out-and-back split" in wb.format_summary(s_empty_ob),
              str((s_partial_ob.get("out_return"), v_partial_ob)))

        # Follow-up 3.3: capture effective world.view_radius and flag mismatch against requested settings.cfg.
        d_vr_ok = tdir / "vr_ok"
        d_vr_ok.mkdir()
        (d_vr_ok / "settings.cfg").write_text("[graphics]\nview_radius=12\n", encoding="utf-8")
        (d_vr_ok / "probe.json").write_text(json.dumps({
            "frames": [frame(16.0, 5.0) for _ in range(10)],
            "world_view_radius": 12,
        }), encoding="utf-8")
        rc_vr_ok = wb.finish(wb.parse_args(["--diagnostic", "--client-setting=view_radius=12"]), d_vr_ok,
                             {"route": "fast", "client_quit": True, "client_exit_code": 0})
        s_vr_ok = json.loads((d_vr_ok / "summary.json").read_text(encoding="utf-8"))
        check("view_radius match captured in walk_bench summary.json",
              rc_vr_ok == 0 and s_vr_ok.get("requested_view_radius") == 12
              and s_vr_ok.get("effective_view_radius") == 12
              and s_vr_ok.get("view_radius_mismatch") is False,
              str(s_vr_ok))

        d_vr_bad = tdir / "vr_bad"
        d_vr_bad.mkdir()
        (d_vr_bad / "settings.cfg").write_text("[graphics]\nview_radius=15\n", encoding="utf-8")
        (d_vr_bad / "probe.json").write_text(json.dumps({
            "frames": [frame(16.0, 5.0) for _ in range(10)],
            "world_view_radius": 10,
        }), encoding="utf-8")
        rc_vr_bad = wb.finish(wb.parse_args(["--diagnostic", "--client-setting=view_radius=15"]), d_vr_bad,
                              {"route": "fast", "client_quit": True, "client_exit_code": 0})
        s_vr_bad = json.loads((d_vr_bad / "summary.json").read_text(encoding="utf-8"))
        check("view_radius mismatch flags INVALID in walk_bench finish()",
              rc_vr_bad == 1 and s_vr_bad["status"] == "INVALID"
              and s_vr_bad.get("view_radius_mismatch") is True
              and any("VIEW_RADIUS_MISMATCH" in x for x in s_vr_bad["validation"]["reasons"]),
              str(s_vr_bad))
    finally:
        _tt.record_metrics = orig_record_metrics

    print("all passed" if not failures else f"{len(failures)} failed: {', '.join(failures)}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
