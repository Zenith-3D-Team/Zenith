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


def frame(ms, process, phases=None, segs=None):
    """A probe frame row: [0] frame ms ... [12] _process ms, [14] subtrees, [19] phases."""
    row = [ms] + [0.0] * 11 + [process, 0.0, segs or {}, 0, 0, 0, {}, phases or {}, [0, 0, 0, 0]]
    return row


LOG = pathlib.Path(tempfile.mkdtemp()) / "client.out"


def main() -> int:
    LOG.write_text("D3D12 12_0 - Forward+ - Using Device #0: X\nUpscaling: NVIDIA DLSS through the engine hook (a)\n")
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
    check("window view: windowed 1600x900 in the run's settings", wb.settings_lines(a)[:2] == ['window_mode="windowed"', 'resolution="1600x900"'])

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
    check("--help: --view, --exe, --render-thread, --profile", r.returncode == 0 and all(
        x in r.stdout for x in ("--view", "--exe", "--render-thread", "--profile", "--camera")), (r.stderr or "")[-300:])
    print("all passed" if not failures else f"{len(failures)} failed: {', '.join(failures)}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
