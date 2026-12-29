"""Tests for package.py's model zip (--models / --zenith-zip): a pack folder's top-level models and its
items/ folder go into Zenith.zip under the same names. Builds nothing else and runs no Godot.
    python tools/release/test_package.py
"""
import contextlib
import io
import pathlib
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import fetch_vendor_runtimes  # noqa: E402
import leak_scan  # noqa: E402
import package  # noqa: E402

FAILS = []


def check(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        FAILS.append(what)


def names_in(folder):
    with tempfile.TemporaryDirectory() as out:
        zip_path = pathlib.Path(out) / "Zenith.zip"
        count = package.default_zip(package.bundled_models(folder), zip_path)
        with zipfile.ZipFile(zip_path) as z:
            return count, sorted(z.namelist())


def test_items_folder():
    with tempfile.TemporaryDirectory() as tmp:
        pack = pathlib.Path(tmp)
        (pack / "b.glb").write_bytes(b"glb b")
        (pack / "c.gltf").write_text("{}")
        (pack / "c.bin").write_bytes(b"bin")
        (pack / "notes.txt").write_text("not a model")
        (pack / ".hidden.glb").write_bytes(b"hidden")
        (pack / "items").mkdir()
        (pack / "items" / "a.glb").write_bytes(b"glb a")
        (pack / "items" / "readme.md").write_text("not a model")
        (pack / "other").mkdir()
        (pack / "other" / "x.glb").write_bytes(b"glb x")
        count, names = names_in(pack)
        gear = package.DEFAULT_PACK["icon_image"]
        check("items/a.glb" in names, "items/a.glb is in the zip as items/a.glb")
        check("a.glb" not in names, "the item is not also at the zip's top")
        top = sorted(n for n in names if "/" not in n)
        check(top == sorted(["README.txt", "b.glb", "c.bin", "c.gltf", gear, "pack.json"]),
            f"the zip's top level is unchanged ({top})")
        check(not any(n.startswith("other/") for n in names), "other sub-folders stay out")
        check(count == 3, f"three models counted (b.glb, c.gltf, items/a.glb): {count}")


def test_character_folder():
    # Vasillo's engineer: the pack's character/ folder (models and colour masks) goes in as character/<name>.
    with tempfile.TemporaryDirectory() as tmp:
        pack = pathlib.Path(tmp)
        (pack / "b.glb").write_bytes(b"glb b")
        (pack / "character").mkdir()
        (pack / "character" / "character.glb").write_bytes(b"glb c")
        (pack / "character" / "char_level_0_Mask.png").write_bytes(b"png")
        (pack / "character" / "notes.txt").write_text("not a model")
        count, names = names_in(pack)
        check("character/character.glb" in names and "character/char_level_0_Mask.png" in names
              and "character/notes.txt" not in names and count == 2, f"character/ zips as character/<name> ({names})")


def test_extra_pack():
    with tempfile.TemporaryDirectory() as tmp:
        pack = pathlib.Path(tmp) / "Cozy"
        (pack / "items").mkdir(parents=True)
        (pack / "pack.json").write_text('{"name": "Cozy", "look": "cozy-shaders/cozy"}')
        (pack / "a.glb").write_bytes(b"glb a" * 100)
        (pack / "items" / "b.glb").write_bytes(b"glb b")
        (pack / "a.glb.import").write_text("godot")
        out = pathlib.Path(tmp) / "out" / "Cozy.zip"
        n = package.extra_pack_zip(pack, out)
        with zipfile.ZipFile(out) as z:
            names = sorted(z.namelist())
            deflated = all(i.compress_type == zipfile.ZIP_DEFLATED for i in z.infolist())
        check(n == 3 and names == ["a.glb", "items/b.glb", "pack.json"] and deflated,
              f"--extra-pack zips the pack folder as it is, deflated, .import left out ({names})")


def test_no_items_folder():
    with tempfile.TemporaryDirectory() as tmp:
        pack = pathlib.Path(tmp)
        (pack / "b.glb").write_bytes(b"glb b")
        count, names = names_in(pack)
        check(not any("/" in n for n in names) and "b.glb" in names and count == 1,
            f"a pack without items/ zips as before ({names})")


def test_only_items():
    # A folder whose only models are items is still a model folder.
    with tempfile.TemporaryDirectory() as tmp:
        pack = pathlib.Path(tmp)
        (pack / "items").mkdir()
        (pack / "items" / "a.glb").write_bytes(b"glb a")
        count, names = names_in(pack)
        check(count == 1 and "items/a.glb" in names, "a pack of items alone zips them")


def test_leak_scan_clean_and_hits():
    planted = "C:\\" + "Users\\" + "alice\\secret"
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp)
        clean_dir = root / "clean"
        clean_dir.mkdir()
        (clean_dir / "readme.txt").write_text("C:\\Users\\...\\Zenith\n", encoding="utf-8")
        (clean_dir / "fake.pck").write_bytes(b"GDPC\x01\x00\x00\x00clean-binary")
        check(leak_scan.main([str(clean_dir)]) == 0, "leak_scan passes on a clean tree")

        runner = "C:\\" + "Users\\" + "runneradmin\\.cargo\\registry\\accesskit"
        runner_dir = root / "runner"
        runner_dir.mkdir()
        (runner_dir / "Zenith.exe").write_bytes(b"MZ" + runner.encode() + b"\x00" + runner.encode("utf-16-le"))
        check(leak_scan.main([str(runner_dir)]) == 0, "leak_scan allows GitHub's runneradmin build path")
        (runner_dir / "Zenith.exe").write_bytes(b"MZ" + runner.encode() + b"\x00" + planted.encode("utf-16-le"))
        check(leak_scan.main([str(runner_dir)]) == 1, "leak_scan still fails on a real user beside runneradmin")
        (runner_dir / "Zenith.exe").write_bytes(b"MZ" + ("C:\\" + "Users\\" + "runneradmin2\\x").encode())
        check(leak_scan.main([str(runner_dir)]) == 1, "leak_scan allows only the exact runneradmin name")

        ascii_dir = root / "ascii"
        ascii_dir.mkdir()
        (ascii_dir / "notes.txt").write_text(f"path={planted}\n", encoding="utf-8")
        check(leak_scan.main([str(ascii_dir)]) == 1, "leak_scan fails on planted ASCII hit")

        pck_dir = root / "pck"
        pck_dir.mkdir()
        (pck_dir / "Zenith.pck").write_bytes(b"GDPC\x00" + planted.encode("utf-16-le") + b"\x00\x00")
        pck_hits = leak_scan.scan_target(pck_dir)
        check(len(pck_hits) == 1 and "UTF-16-LE" in pck_hits[0] and leak_scan.main([str(pck_dir)]) == 1,
              "leak_scan fails on UTF-16-LE hit inside a fake .pck")

        inner_buf = io.BytesIO()
        with zipfile.ZipFile(inner_buf, "w") as inner_zip:
            inner_zip.writestr("leak.txt", f"leaked={planted}")
        outer_zip_path = root / "outer.zip"
        with zipfile.ZipFile(outer_zip_path, "w") as outer_zip:
            outer_zip.writestr("nested/inner.zip", inner_buf.getvalue())
        zip_hits = leak_scan.scan_target(outer_zip_path)
        check(len(zip_hits) == 1 and "inner.zip!/leak.txt" in zip_hits[0] and leak_scan.main([str(outer_zip_path)]) == 1,
              "leak_scan fails on planted hit inside a nested .zip")

        fwd_dir = root / "fwd"
        fwd_dir.mkdir()
        fwd_planted = planted.replace("\\", "/")
        (fwd_dir / "BUILD.json").write_text(f'{{"source": "local:{fwd_planted}"}}\n', encoding="utf-8")
        (fwd_dir / "fwd.pck").write_bytes(b"GDPC\x00" + fwd_planted.encode("utf-16-le") + b"\x00\x00")
        fwd_hits = leak_scan.scan_target(fwd_dir)
        check(len(fwd_hits) == 2 and leak_scan.main([str(fwd_dir)]) == 1,
              f"leak_scan catches forward-slash C:/Users/... paths in UTF-8 and UTF-16-LE ({fwd_hits})")


def test_build_manifest_and_version_validation():
    manifest = package.build_manifest(
        "0.3.0",
        "public",
        [{"id": "cinematic-shaders", "version": "1.0.0", "source": "local:addons-src/cinematic-shaders", "on": True}],
    )
    check(
        manifest["version"] == "0.3.0"
        and manifest["channel"] == "public"
        and len(manifest["addons"]) == 1
        and manifest["addons"][0]["id"] == "cinematic-shaders"
        and manifest["addons"][0]["source"] == "local:addons-src/cinematic-shaders"
        and manifest["addons"][0]["on"] is True,
        "build_manifest records version, channel, and bundled add-on metadata",
    )

    # External --addon directory never leaks C:/Users/... into BUILD.json source, and dev channel skips untagged BUNDLED
    with tempfile.TemporaryDirectory() as tmp:
        ext = pathlib.Path(tmp) / "my-addon"
        ext.mkdir()
        (ext / "addon.json").write_text('{"id": "my-addon", "version": "1.2.3", "api": 1.8, "entry": "main.gd"}', encoding="utf-8")
        (ext / "main.gd").write_text("extends Node\n", encoding="utf-8")
        ns = type("Args", (), {"no_addons": False, "channel": "dev", "addon": [f"{ext}:off"]})()
        real_bundled = package.BUNDLED
        real_in_repo = package.IN_REPO_ADDONS
        package.BUNDLED = [{"repo": "Zenith-3D-Team/Zenith-Untagged", "tag": "", "on": True}]
        package.IN_REPO_ADDONS = {}
        try:
            gathered = package.gather_addons(ns)
            check(len(gathered) == 1 and gathered[0]["source"] == "local:my-addon" and gathered[0]["on"] is False,
                  f"gather_addons on dev channel skips untagged BUNDLED and sanitizes external path ({gathered})")

            ns_pub = type("Args", (), {"no_addons": False, "channel": "public", "addon": []})()
            pub_failed = False
            try:
                package.gather_addons(ns_pub)
            except SystemExit:
                pub_failed = True
            check(pub_failed, "gather_addons on public channel refuses untagged BUNDLED entries")
        finally:
            package.BUNDLED = real_bundled
            package.IN_REPO_ADDONS = real_in_repo

    with tempfile.TemporaryDirectory() as tmp:
        d = pathlib.Path(tmp)
        proj = d / "project.godot"
        presets = d / "export_presets.cfg"
        proj.write_text('config/version="0.3.0"\n', encoding="utf-8")
        presets.write_text('application/short_version="0.3.0"\napplication/version="0.3.0"\n', encoding="utf-8")
        package.validate_versions("0.3.0", proj, presets)
        check(True, "validate_versions passes when project.godot and export_presets.cfg match")

        presets.write_text('application/short_version="0.2.1"\napplication/version="0.3.0"\n', encoding="utf-8")
        failed = False
        try:
            package.validate_versions("0.3.0", proj, presets)
        except ValueError:
            failed = True
        check(failed, "validate_versions rejects mismatched export_presets.cfg version")


def test_windows_template_option():
    real = (package.ROOT / "client" / "export_presets.cfg").read_text(encoding="utf-8")
    for nl in ("\n", "\r\n"):
        text = real.replace("\r\n", "\n").replace("\n", nl)
        out = package.set_preset_option(text, "Windows Desktop", "custom_template/release", r"I:\x y\t.exe")
        changed = [(a, b) for a, b in zip(text.split(nl), out.split(nl)) if a != b]
        check(len(changed) == 1 and changed[0][1] == 'custom_template/release="I:/x y/t.exe"'
              and out.count(nl) == text.count(nl),
              "set_preset_option changes only the Windows preset's custom_template/release line (%r)" % nl)
    # Windows ARM64 also has a custom_template/release: only the named preset's line changes
    arm = package.set_preset_option(real, "Windows ARM64 (unsupported)", "custom_template/release", "a.exe")
    check(arm.count('custom_template/release="a.exe"') == 1 and arm.index('custom_template/release="a.exe"') > real.index('name="Windows ARM64'),
          "set_preset_option picks the named preset's own options section")
    for preset, key in (("No such", "custom_template/release"), ("Windows Desktop", "no/such_key")):
        try:
            package.set_preset_option(real, preset, key, "x")
            check(False, "set_preset_option raises for %s / %s" % (preset, key))
        except ValueError:
            check(True, "set_preset_option raises for %s / %s" % (preset, key))
    # the wrapper puts export_presets.cfg back byte for byte, even when the export fails
    presets = package.ROOT / "client" / "export_presets.cfg"
    before = presets.read_bytes()
    seen = []

    def fake_export(godot, preset, out_exe):
        seen.append('custom_template/release="C:/t/w.exe"' in presets.read_text(encoding="utf-8"))
        raise RuntimeError("export failed")
    try:
        package.with_windows_template(r"C:\t\w.exe", fake_export)("godot", "Windows Desktop", pathlib.Path("x"))
    except RuntimeError:
        pass
    check(seen == [True] and presets.read_bytes() == before,
          "with_windows_template sets the template for the export and restores export_presets.cfg after")


def test_shader_baker_option():
    real = (package.ROOT / "client" / "export_presets.cfg").read_text(encoding="utf-8")
    check("shader_baker/enabled" not in real, "export_presets.cfg keeps the baker off (no shader_baker line)")
    for nl in ("\n", "\r\n"):
        text = real.replace("\r\n", "\n").replace("\n", nl)
        out = package.set_preset_option(text, "Windows Desktop", "shader_baker/enabled", "true", raw_value=True, add=True)
        check(out.count("shader_baker/enabled=true" + nl) == 1 and out.count(nl) == text.count(nl) + 1
              and out.replace("shader_baker/enabled=true" + nl, "", 1) == text,
              "set_preset_option(add=True) adds one unquoted shader_baker line (%r)" % nl)
        check(out.index("[preset.0.options]") < out.index("shader_baker/enabled=true") < out.index("[preset.1]"),
              "the added line sits in the Windows preset's own options section (%r)" % nl)
        again = package.set_preset_option(out, "Windows Desktop", "shader_baker/enabled", "false", raw_value=True, add=True)
        check(again.count("shader_baker/enabled") == 1 and "shader_baker/enabled=false" + nl in again,
              "an existing shader_baker line is set in place, not added twice (%r)" % nl)
    try:
        package.set_preset_option(real, "Windows Desktop", "shader_baker/enabled", "true", raw_value=True)
        check(False, "without add a missing key still raises")
    except ValueError:
        check(True, "without add a missing key still raises")
    presets = package.ROOT / "client" / "export_presets.cfg"
    project = package.ROOT / "client" / "project.godot"
    before, project_before = presets.read_bytes(), project.read_bytes()
    seen = []

    def fake_export(godot, preset, out_exe, headless=True):
        seen.append(("shader_baker/enabled=true" in presets.read_text(encoding="utf-8"), headless))
        project.write_bytes(project_before + b"\n; the editor saved me\n")  # as a windowed editor does
        raise RuntimeError("export failed")
    try:
        package.with_shader_baker(fake_export)("godot", "Windows Desktop", pathlib.Path("x"))
    except RuntimeError:
        pass
    finally:
        restored = project.read_bytes() == project_before
        project.write_bytes(project_before)
    check(seen == [(True, False)] and presets.read_bytes() == before and restored,
          "with_shader_baker turns the baker on, exports with a renderer (not headless), "
          "restores export_presets.cfg and project.godot after")
    cmds = []

    class Done(Exception):
        pass

    def fake_run(cmd, **kw):
        cmds.append(cmd)
        raise Done()
    old = package.subprocess.run
    package.subprocess.run = fake_run
    try:
        with tempfile.TemporaryDirectory() as tmp:
            for headless in (True, False):
                try:
                    package.export("godot", "Windows Desktop", pathlib.Path(tmp) / "Zenith.exe", headless=headless)
                except Done:
                    pass
    finally:
        package.subprocess.run = old
    check(len(cmds) == 2 and "--headless" in cmds[0] and "--headless" not in cmds[1]
          and cmds[1][cmds[1].index("--audio-driver") + 1] == "Dummy" and "--log-file" in cmds[1],
          "the baker's export runs without --headless, still muted and with its own --log-file")
    check(set(package.BAKEABLE) <= set(package.PRESETS) and "macos" not in package.BAKEABLE,
          "Windows and Linux presets can bake from this editor, macOS (Metal) not")
    m = package.build_manifest("0.3.2", "public", [], shaders="baked")
    check(m["shaders"] == "baked" and package.build_manifest("0.3.2", "public", [])["shaders"] == "runtime",
          "BUILD.json records shaders baked or runtime")


def _mk_zip(path, names):
    with zipfile.ZipFile(path, "w") as z:
        for n in names:
            z.writestr(n, b"x")


AMD_FILES = ["vendor/amd/amd_fidelityfx_loader_dx12.dll", "vendor/amd/amd_fidelityfx_upscaler_dx12.dll",
             "vendor/amd/license.md"]


def test_vendor_rules():
    top = "Zenith-1.0.0-windows/"
    vp = leak_scan.vendor_problems
    check(vp("Zenith-1.0.0-windows.zip", [top + n for n in AMD_FILES] + [top + "Zenith.exe"]) == [],
          "a Windows zip with AMD's DLLs and license.md is fine")
    check(vp("Zenith-1.0.0-dev-windows.zip", [top + n for n in AMD_FILES]) == [], "the dev channel's Windows zip too")
    check(vp("Zenith-1.0.0-windows.zip", [top + "Zenith.exe", top + "mod/x.lua"]) == [], "a Windows zip with no vendor/ is fine")
    check(len(vp("Zenith-1.0.0-windows.zip", [top + n for n in AMD_FILES[:2]])) == 1, "AMD's DLLs without license.md fail")
    check(len(vp("Zenith-1.0.0-windows.zip", [top + AMD_FILES[2]])) == 1, "license.md without AMD's DLLs fails")
    check(len(vp("Zenith-1.0.0-windows.zip", [top + AMD_FILES[0], top + AMD_FILES[2]])) == 1, "one DLL of two fails")
    check(len(vp("Zenith-1.0.0-windows.zip", [top + n for n in AMD_FILES] + [top + "vendor/nvidia/nvngx_dlss.dll"])) == 1,
          "an NVIDIA file is never shipped")
    for name in ("Zenith-1.0.0-linux.zip", "Zenith-1.0.0-macos-unsupported.zip", "Zenith-1.0.0-windows-arm64-unsupported.zip",
                 "Zenith-1.0.0-source.zip", "Zenith-1.0.0-linux-arm64-unsupported.zip"):
        check(len(vp(name, ["Zenith-1.0.0/" + n for n in AMD_FILES])) == 1, f"{name} may not hold vendor files")
    check(vp("Zenith-1.0.0-linux.zip", ["Zenith-1.0.0/Zenith.x86_64", "Zenith-1.0.0/docs/vendor.md"]) == [],
          "a file only named vendor.md is not a vendor file")
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        bad = tmp / "Zenith-1.0.0-linux.zip"
        _mk_zip(bad, ["Zenith-1.0.0-linux/" + n for n in AMD_FILES])
        check(leak_scan.main([str(bad)]) == 1, "leak_scan fails a Linux zip with vendor files")
        good = tmp / "good" / "Zenith-1.0.0-windows.zip"
        good.parent.mkdir()
        _mk_zip(good, ["Zenith-1.0.0-windows/" + n for n in AMD_FILES])
        check(leak_scan.main([str(good)]) == 0, "leak_scan passes a Windows zip with the AMD set")
        nested = tmp / "nest"
        nested.mkdir()
        _mk_zip(nested / "Zenith-1.0.0-linux.zip", ["Zenith-1.0.0-linux/" + AMD_FILES[2]])
        check(leak_scan.main([str(nested)]) == 1, "leak_scan fails a zip found in a folder scan too")


def test_copy_vendor_runtimes():
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        src, out = tmp / "src", tmp / "out"
        (src / "amd").mkdir(parents=True)
        out.mkdir()
        for n in list(fetch_vendor_runtimes.AMD_DLLS)[:1]:
            (src / "amd" / n).write_bytes(b"dll")
        try:
            package.copy_vendor_runtimes(src, out)
            check(False, "copy_vendor_runtimes stops when a file is missing")
        except SystemExit as e:
            check("lacks" in str(e) and not (out / "vendor").exists(), "copy_vendor_runtimes stops when a file is missing, copies nothing")
        for n in list(fetch_vendor_runtimes.AMD_DLLS) + [fetch_vendor_runtimes.AMD_LICENSE]:
            (src / "amd" / n).write_bytes(b"x")
        package.copy_vendor_runtimes(src, out)
        got = sorted(p.name for p in (out / "vendor" / "amd").iterdir())
        check(got == sorted(list(fetch_vendor_runtimes.AMD_DLLS) + ["license.md"]), f"the three AMD files are copied ({got})")
        check(not (out / "vendor" / "nvidia").exists(), "no nvidia folder")
    check(package.PRESETS["windows"][1] == "Zenith.exe", "windows preset unchanged")


def unmarked(elf):
    """A Linux library as built without -z nodelete: that bit of its DT_FLAGS_1 taken away."""
    out, (table,), (size, count) = bytearray(elf), struct.unpack_from("<Q", elf, 40), struct.unpack_from("<HH", elf, 58)
    for i in range(count):
        kind, _flags, _addr, at, length = struct.unpack_from("<IQQQQ", elf, table + i * size + 4)
        for entry in range(at, at + length if kind == 6 else at, 16):  # SHT_DYNAMIC
            tag, value = struct.unpack_from("<QQ", elf, entry)
            if tag == 0x6FFFFFFB:
                struct.pack_into("<Q", out, entry + 8, value & ~0x8)
    return bytes(out)


def test_native_libraries():
    """(The committed libraries by their format only: on a branch whose C++ changed they are older than the sources until
    all five are built again, which test_native_check.py says and package.py itself refuses.)"""
    sources, package.NATIVE_SOURCES = package.NATIVE_SOURCES, None
    try:
        _native_libraries()
    finally:
        package.NATIVE_SOURCES = sources


def _native_libraries():
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        bin_dir, out = tmp / "bin", tmp / "out"
        bin_dir.mkdir()
        out.mkdir()
        got = package.copy_native_libraries(out, bin_dir, allow_missing=True)
        check(got == {"belt_sim": False, "upscalers": False} and not any(out.iterdir()),
              "no libraries, --allow-missing-native: nothing copied beside the program (as before)")
        stopped = ""
        try:
            package.copy_native_libraries(out, bin_dir)
        except SystemExit as e:
            stopped = str(e)
        check("--allow-missing-native" in stopped and "build.bat" in stopped and not any(out.iterdir()),
              "no belt_sim library: the build stops and says how to build it or skip it")
        (bin_dir / package.UPSCALERS_DLL).write_bytes(b"dll")
        got = package.copy_native_libraries(out, bin_dir, allow_missing=True)
        check(got == {"belt_sim": False, "upscalers": True}
              and sorted(p.name for p in out.iterdir()) == sorted(["upscalers.gdextension", package.UPSCALERS_DLL]),
              "the upscalers DLL and its .gdextension go beside the program")
        check(set(package.NATIVE_LIBS) == set(package.PRESETS), "a native library named for every platform package.py builds")
        config = package.NATIVE_CONFIG.read_text(encoding="utf-8")
        for platform, (name, archs) in package.NATIVE_LIBS.items():
            check(f'"res://native/bin/{name}"' in config, f"belt_sim.gdextension names {platform}'s {name}")
            real = package.NATIVE_BIN / name
            if not real.is_file():
                check(False, f"{name} committed in client/native/bin (build_cross.py / build.bat)")
                continue
            shutil.copy2(real, bin_dir / name)
            dest_root = tmp / ("out-" + platform)
            dest_root.mkdir()
            got = package.copy_native_libraries(dest_root, bin_dir, platform=platform)
            dest = dest_root / package.NATIVE_DEST.get(platform, "")
            want = {"belt_sim.gdextension", name} | ({"upscalers.gdextension", package.UPSCALERS_DLL}
                                                    if platform == "windows" else set())
            check(got["belt_sim"] and got["upscalers"] == (platform == "windows")
                  and {p.name for p in dest.iterdir()} == want,
                  f"{platform}: the .gdextension and {name} beside the program"
                  + (f" ({package.NATIVE_DEST[platform]})" if platform in package.NATIVE_DEST else "")
                  + (", and the upscalers" if platform == "windows" else ", no upscalers"))
            check(package.native_library_problem(bin_dir / name, archs) == "",
                  f"{name}: {'/'.join(archs)}, exports belt_sim_library_init")
            if platform.startswith("linux"):
                (bin_dir / name).write_bytes(unmarked(real.read_bytes()))
                check("can be unloaded" in package.native_library_problem(bin_dir / name, archs),
                      f"{name} without the mark that it stays loaded is refused (Zenith would die with signal 11 at its end)")
                shutil.copy2(real, bin_dir / name)
        # A wrong file under a platform's name stops it.
        linux, linux_arm = package.NATIVE_LIBS["linux"][0], package.NATIVE_LIBS["linux-arm64"]
        if (bin_dir / linux).is_file():
            shutil.copy2(bin_dir / linux, bin_dir / linux_arm[0])
            check("holds x86_64, not arm64" in package.native_library_problem(bin_dir / linux_arm[0], linux_arm[1]),
                  "an x86_64 library under linux-arm64's name is refused")
        (bin_dir / linux).write_bytes(b"not a library")
        check("is not a library" in package.native_library_problem(bin_dir / linux, ("x86_64",)),
              "a file that isn't a library is refused")
        mac, mac_archs = package.NATIVE_LIBS["macos"]
        if (package.NATIVE_BIN / mac).is_file():
            check(sorted(i["arch"] for i in package.native_check.read(package.NATIVE_BIN / mac)) == ["arm64", "x86_64"]
                  and all(i["signed"] for i in package.native_check.read(package.NATIVE_BIN / mac)
                          if i["arch"] == "arm64"),
                  "macOS's dylib is universal and its arm64 slice is signed (ad-hoc)")
        # package() stops before Godot's export when the platform's library is missing.
        saved, package.NATIVE_BIN = package.NATIVE_BIN, tmp / "empty-bin"
        exported = []
        saved_export, package.export = package.export, lambda *a, **k: exported.append(a)
        try:
            stopped = ""
            try:
                package.package("no-godot", "linux", "0.0.0")
            except SystemExit as e:
                stopped = str(e)
            check("--allow-missing-native" in stopped and not exported,
                  "package() for linux without its library stops before exporting")
        finally:
            package.NATIVE_BIN, package.export = saved, saved_export
        empty = tmp / "empty"
        empty.mkdir()
        for template, vendor, should_fail in (("t.exe", None, True), (None, "v", True), ("t.exe", "v", True), (None, None, False)):
            failed = False
            try:
                package.require_upscalers(template, vendor, empty)
            except SystemExit as e:
                failed = "upscalers" in str(e)
            check(failed == should_fail, f"require_upscalers without the DLL: template={template} vendor={vendor} -> "
                  f"{'error' if should_fail else 'fine'}")
        package.require_upscalers("t.exe", "v", bin_dir)
        check(True, "require_upscalers with the DLL is fine")
        check(package.template_label(None) == "official", "BUILD.json template: official without --windows-template")
        tdir = tmp / "tpl"
        tdir.mkdir()
        exe = tdir / "windows_release_x86_64.exe"
        exe.write_bytes(b"x")
        check(package.template_label(str(exe)) == "our build: windows_release_x86_64.exe", "our build without BUILD.txt: its name")
        (tdir / "BUILD.txt").write_text("﻿Godot 4.8-stable (abc), BUILD_NAME zenith\nplatform=windows\n", encoding="utf-8")
        check(package.template_label(str(exe)) == "our build: Godot 4.8-stable (abc), BUILD_NAME zenith",
              f"our build: BUILD.txt's first line ({package.template_label(str(exe))})")
        check([package.vendor_label(None), package.vendor_label("v"), package.vendor_label("v", True)] == ["none", "amd", "amd+nvidia"],
              "BUILD.json vendor: none / amd / amd+nvidia")
        m = package.build_manifest("0.3.1", "public", [], "official", "amd")
        check(m["template"] == "official" and m["vendor"] == "amd" and list(m)[:4] == ["version", "channel", "template", "vendor"],
              "build_manifest records template and vendor")
        check(package.build_manifest("0.3.1", "public", [])["vendor"] == "none", "build_manifest defaults: vendor none")


def test_godot_48_only():
    """Every platform exports with Godot 4.8: an older editor, or a missing 4.8 template, stops the build
    before any export, naming the export_templates/4.8.stable folder it expected (never an older one)."""
    check_mod = package._check_module()
    check(package.template_folder_name("4.8.stable.zenith.6b1d9928d") == "4.8.stable",
          "our 4.8 build's --version -> export_templates/4.8.stable")
    check(package.template_folder_name("4.8.stable.official.6b1d9928d") == "4.8.stable", "official 4.8 -> 4.8.stable")
    check(check_mod.is_godot_series("4.8.stable.zenith.6b1d9928d") and not check_mod.is_godot_series("4.7.2.stable.official.x")
          and not check_mod.is_godot_series("4.80.stable"), "is_godot_series: 4.8 only")
    real_version = check_mod.godot_version
    with tempfile.TemporaryDirectory() as tmp:
        editor = pathlib.Path(tmp) / "godot_editor.exe"
        editor.write_bytes(b"x")
        (editor.parent / "_sc_").write_text("")  # self-contained: templates beside the editor
        folder = editor.parent / "editor_data" / "export_templates" / "4.8.stable"
        folder.mkdir(parents=True)
        (folder / "windows_release_x86_64.exe").write_bytes(b"x")
        old = folder.parent / "4.7.2.stable"
        old.mkdir()
        (old / "linux_release.x86_64").write_bytes(b"x")
        try:
            check_mod.godot_version = lambda exe: "4.8.stable.zenith.6b1d9928d"
            check(package.require_godot_48(str(editor), ["windows"]) == "4.8.stable.zenith.6b1d9928d",
                  "Windows with its 4.8 template: fine")
            try:
                package.require_godot_48(str(editor), ["windows", "linux"])
                check(False, "a missing 4.8 Linux template stops the build")
            except SystemExit as exc:
                check("linux_release.x86_64" in str(exc) and str(folder) in str(exc) and "4.7" not in str(exc),
                      "a missing 4.8 Linux template stops the build, naming 4.8.stable (not the 4.7.2 one beside it)")
            (folder / "windows_release_x86_64.exe").unlink()
            package.require_godot_48(str(editor), ["windows"], "own_template.exe")
            check(True, "--windows-template stands in for the Windows template")
            check_mod.godot_version = lambda exe: "4.7.2.stable.official.ed1daf0bf"
            try:
                package.require_godot_48(str(editor), ["windows"], "own_template.exe")
                check(False, "a 4.7 editor stops the build")
            except SystemExit as exc:
                check("4.8 only" in str(exc), "a 4.7 editor stops the build")
        finally:
            check_mod.godot_version = real_version
    try:
        package.require_godot_48(None, ["windows"])
        check(False, "no Godot stops the build")
    except SystemExit as exc:
        check("Godot 4.8 not found" in str(exc), "no Godot: the 4.8 not-found message")


def test_v1_launcher():
    """Belt v2 and the 0.3.3 bridge optimizations are the default from 0.3.3: every download has a second launch
    file beside the program that starts it the old way, with -- --belt-engine=v1 and the 0.3.3 bridge optimizations
    off for that run only (--bridge-session=on: the next normal start puts the save's own switches, or the
    defaults, back), extra arguments passed on, executable in the zip on Linux and macOS."""
    opts = ('--belt-engine=v1 "--bridge-bs=opt_034_master=off,cert_sched_034=off,split_evid_034=off,lane_wake_034=off,'
            'scan_retain_034=off,anchor_034=off,anchor_chest_034=off,craft_events_034=off,hand_geom_034=off,'
            'drill_sched_034=off" '
            '"--bridge-perf=opt_034_master=off,obs_cache_034=off,lod_opt_034=off,map_inval_034=off,circuit_ev_034=off" '
            '--bridge-session=on --dh-narrow-inval=off')
    check(package.V1_ARGS_TEXT == opts, f"v1 launcher arguments: {package.V1_ARGS_TEXT}")
    check(not hasattr(package, "V2_LAUNCHER") and not hasattr(package, "v2_launcher"),
          "no experimental belt v2 launch file any more (v2 is the default)")
    want = {"windows": ("Zenith (belt v1).cmd", f'"%~dp0Zenith.exe" -- {opts} %*'),
            "windows-arm64": ("Zenith (belt v1).cmd", f'"%~dp0Zenith.exe" -- {opts} %*'),
            "linux": ("Zenith (belt v1).sh", f'exec "$(dirname "$0")/Zenith.x86_64" -- {opts} "$@"'),
            "linux-arm64": ("Zenith (belt v1).sh", f'exec "$(dirname "$0")/Zenith.arm64" -- {opts} "$@"'),
            "macos": ("Zenith (belt v1).command",
                      f'exec open "$(dirname "$0")/Zenith.app" --args -- {opts} "$@"')}
    check(set(want) == set(package.PRESETS), "a v1 launcher expected for every platform package.py builds")
    # Every name the launcher sends is a switch the bridge and client know, taking the word "off".
    scripts = package.ROOT / "mod" / "factorio-3d-bridge" / "scripts"
    bs_src = "".join((scripts / n).read_text(encoding="utf-8")
                     for n in ("belt_sim_options.lua", "belt_sim_sched.lua", "belt_sim_scan.lua"))
    perf_src = (scripts / "perf.lua").read_text(encoding="utf-8")
    for k in package.V1_BRIDGE_BS:
        check(f'"{k}"' in bs_src, f"v1 launcher: /f3d-bs {k} is a bridge switch")
    for k in package.V1_BRIDGE_PERF:
        check(f'"{k}"' in perf_src, f"v1 launcher: /f3d-perf {k} is a bridge switch")
    switches = (package.ROOT / "client" / "scripts" / "switches.gd").read_text(encoding="utf-8")
    for flag in ("--belt-engine", "--bridge-bs", "--bridge-perf", "--bridge-session", "--dh-narrow-inval"):
        check(f'"{flag}": true' in switches, f"v1 launcher: {flag} is a registered client switch")
    for platform, (name, line) in want.items():
        got_name, data = package.v1_launcher(platform, package.PRESETS[platform][1])
        text = data.decode("ascii")
        check(got_name == name, f"{platform}: v1 launcher named {name} ({got_name})")
        check(line in text, f"{platform}: v1 launcher starts the program with -- --belt-engine=v1 and passes arguments on")
        if platform.startswith("windows"):
            check(text.startswith("@echo off\r\n") and text.count("\n") == text.count("\r\n")
                  and 'start "" ' in text, f"{platform}: .cmd with CRLF lines, started with start so no console stays")
        else:
            check(text.startswith("#!/bin/sh\n") and "\r" not in text, f"{platform}: shell script with LF lines")
            check(got_name.endswith(package.EXECUTABLE), f"{platform}: {got_name} made executable in the zip")
    # A whole package() run, Godot's export faked: the launcher in the folder and the zip, START HERE names it.
    version = "0.0.0-v1launcher-test"
    saved = package.export, package.export_with_etc2

    def fake_export(godot, preset, out_exe, headless=True):
        out_exe.parent.mkdir(parents=True, exist_ok=True)
        if out_exe.suffix == ".zip":
            with zipfile.ZipFile(out_exe, "w") as z:
                z.writestr("Zenith.app/Contents/MacOS/Zenith", b"app")
        else:
            out_exe.write_bytes(b"exe")
    package.export = package.export_with_etc2 = fake_export
    made = []
    try:
        for platform in ("windows", "linux", "macos"):
            name = want[platform][0]
            with contextlib.redirect_stdout(io.StringIO()):
                package.package("no-godot", platform, version, allow_missing_native=True)
            folder = package.ROOT / "dist" / (f"Zenith-{version}-{platform}"
                                              + ("-unsupported" if platform in package.UNSUPPORTED else ""))
            made.append(folder)
            out = folder.parent / (folder.name + ".zip")
            made.append(out)
            check((folder / name).is_file(), f"package() {platform}: {name} beside the program")
            start = (folder / "START HERE.txt").read_text(encoding="utf-8")
            check(name in start and "--belt-engine=v1" in start and "Belt V2, its default engine since 0.3.3" in start
                  and "more belt\nwork is planned before 0.4.0" in start,
                  f"package() {platform}: START HERE.txt says belt v2 is the default and names {name}")
            check("Your worlds are in Factorio's own saves folder." in start and "worlds made with\n0.3.3 or older are in Zenith's user folder" in start,
                  f"package() {platform}: START HERE.txt says where the worlds are")
            check("applies only while Zenith\nis started with this launch file" in start and "experimental" not in start,
                  f"package() {platform}: START HERE.txt says the v1 launch file lasts only while it runs")
            with zipfile.ZipFile(out) as z:
                info = z.getinfo(f"{folder.name}/{name}")
                mode = (info.external_attr >> 16) & 0o777
                check(z.read(info) == package.v1_launcher(platform, package.PRESETS[platform][1])[1],
                      f"package() {platform}: the zip holds {name} as written")
                if platform != "windows":
                    check(mode == 0o755 and info.create_system == 3, f"package() {platform}: {name} executable (0755) in the zip")
                rest = [i for i in z.infolist() if ".app/" not in i.filename and not i.filename.endswith(package.EXECUTABLE)]
                check(rest and all((i.external_attr >> 16) & 0o777 == 0o644 for i in rest), f"package() {platform}: only the owner may write the other files (0644)")
    finally:
        package.export, package.export_with_etc2 = saved
        for m in made:
            if m.is_dir():
                shutil.rmtree(m)
            elif m.exists():
                m.unlink()


NVIDIA_FILES = ["vendor/nvidia/" + n for n in ("sl.interposer.dll", "zenith-sl-manifest.txt", "license.txt", "THIRD-PARTY-NOTICES.txt")]
PLAYER_FILES = ("sl.common.dll", "sl.dlss.dll", "nvngx_dlss.dll")  # NVIDIA's own: never in a zip


def test_nvidia_vendor_rules():
    top = "Zenith-1.0.0-windows/"
    vp = leak_scan.vendor_problems
    sl = [top + n for n in NVIDIA_FILES]
    check(len(vp("Zenith-1.0.0-windows.zip", [top + n for n in AMD_FILES] + sl)) == 4,
          "Streamline's files fail without BUILD.json saying nvidia (one problem a file)")
    check(vp("Zenith-1.0.0-windows.zip", [top + n for n in AMD_FILES] + sl, True) == [],
          "exactly Zenith's Streamline build passes when BUILD.json ships nvidia")
    for n in PLAYER_FILES:
        check(len(vp("Zenith-1.0.0-windows.zip", sl + [top + "vendor/nvidia/" + n], True)) == 1, f"{n} never passes, even with nvidia shipped")
    check(len(vp("Zenith-1.0.0-windows.zip", sl + [top + "vendor/nvidia/sub/x.dll"], True)) == 1, "nor any other nvidia file")
    check(len(vp("Zenith-1.0.0-windows.zip", sl[:3], True)) == 1, "part of the Streamline build fails")
    check(len(vp("Zenith-1.0.0-linux.zip", ["Zenith-1.0.0/" + n for n in NVIDIA_FILES], True)) == 1,
          "a Linux zip may not hold them, whatever BUILD.json says")
    check([leak_scan.build_ships_nvidia(b) for b in (None, b"", b"{", b'{"vendor": "amd"}', b'{"vendor": "none"}',
                                                     b'{"vendor": "amd+nvidia"}', b'{"vendor": "nvidia"}', b'[1]')]
          == [False, False, False, False, False, True, True, False], "build_ships_nvidia reads BUILD.json's vendor")
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        for label, build, want in (("amd+nvidia", b'{"vendor": "amd+nvidia"}', 0), ("amd", b'{"vendor": "amd"}', 1),
                                   ("no BUILD.json", None, 1)):
            z = tmp / label / "Zenith-1.0.0-windows.zip"
            z.parent.mkdir()
            with zipfile.ZipFile(z, "w") as zf:
                for n in AMD_FILES + NVIDIA_FILES:
                    zf.writestr("Zenith-1.0.0-windows/" + n, b"x")
                if build is not None:
                    zf.writestr("Zenith-1.0.0-windows/BUILD.json", build)
            check(leak_scan.main([str(z), "--allow-nvidia"]) == want, f"leak_scan --allow-nvidia on a Windows zip with "
                  f"Streamline, BUILD.json {label}: {'clean' if want == 0 else 'fails'}")
            # (rel-031-fix3, Should 4) The zip's own word is never enough: without the scan's yes it fails.
            check(leak_scan.main([str(z)]) == 1, f"leak_scan without --allow-nvidia fails a Windows zip with "
                  f"Streamline, BUILD.json {label}")
        # a BUILD.json deeper in (an add-on's) doesn't count
        z = tmp / "deep" / "Zenith-1.0.0-windows.zip"
        z.parent.mkdir()
        with zipfile.ZipFile(z, "w") as zf:
            for n in NVIDIA_FILES:
                zf.writestr("Zenith-1.0.0-windows/" + n, b"x")
            zf.writestr("Zenith-1.0.0-windows/addons/BUILD.json", b'{"vendor": "amd+nvidia"}')
        check(leak_scan.main([str(z), "--allow-nvidia"]) == 1, "only the download's own top BUILD.json counts")


def test_copy_nvidia_runtimes():
    import hashlib
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        src, out = tmp / "src", tmp / "out"
        built = src / "streamline-interposer"
        built.mkdir(parents=True)
        out.mkdir()
        try:
            package.copy_nvidia_runtimes(src, out)
            check(False, "copy_nvidia_runtimes stops when files are missing")
        except SystemExit as e:
            check("lacks" in str(e) and not (out / "vendor").exists(), "copy_nvidia_runtimes stops when files are missing")
        dll = "sl.interposer.dll"
        (built / dll).write_bytes(dll.encode())
        for n in PLAYER_FILES:
            (built / n).write_bytes(b"nvidia's own")
        (built / "LINKED.txt").write_text("what was linked", encoding="utf-8")
        (built / "THIRD-PARTY-NOTICES.txt").write_text("MIT", encoding="utf-8")
        (built / "BUILD.txt").write_text("build notes", encoding="utf-8")
        (built / "license.txt").write_text("MIT", encoding="utf-8")
        lines = ["# Zenith's self-built Streamline. sha256  file", f"{hashlib.sha256(dll.encode()).hexdigest()}  {dll}"]
        (built / "zenith-sl-manifest.txt").write_text(f"{lines[0]}\n0000  {dll}\n", encoding="ascii")
        try:
            package.copy_nvidia_runtimes(src, out)
            check(False, "a DLL not matching the manifest stops the copy")
        except SystemExit as e:
            check("SHA-256" in str(e) and not (out / "vendor").exists(), "a DLL not matching the manifest stops the copy")
        (built / "zenith-sl-manifest.txt").write_text("\n".join(lines) + "\n", encoding="ascii")
        package.copy_nvidia_runtimes(src, out)
        got = sorted(p.name for p in (out / "vendor" / "nvidia").iterdir())
        check(got == sorted([dll, "zenith-sl-manifest.txt", "license.txt", "THIRD-PARTY-NOTICES.txt"]),
              f"the interposer's four files are copied, none of NVIDIA's own, no BUILD.txt or LINKED.txt ({got})")
    check(package.vendor_label("v", False) == "amd", "without --ship-nvidia BUILD.json says amd")


def test_dlss_problems():
    import hashlib
    import io
    dll = "sl.interposer.dll"
    good = {dll: dll.encode(), "license.txt": b"MIT", "THIRD-PARTY-NOTICES.txt": b"MIT", "zenith-sl-manifest.txt":
            f"# sha256  file\n{hashlib.sha256(dll.encode()).hexdigest()}  {dll}".encode()}

    def problems(files):
        b = io.BytesIO()
        with zipfile.ZipFile(b, "w") as z:
            for n, data in files.items():
                z.writestr("Zenith-1.0.0-windows/vendor/nvidia/" + n, data)
        with zipfile.ZipFile(b) as z:
            return package.dlss_problems(z)
    check(problems(good) == [], "a zip with Zenith's whole own part is fine")
    check(len(problems({})) == 1, "a Windows zip without vendor/nvidia fails")
    for n in good:
        check(len(problems({k: v for k, v in good.items() if k != n})) == 1, f"without {n} it fails")
    check(len(problems(good | {dll: b"other"})) == 1, "a DLL not matching the manifest fails")
    for n in PLAYER_FILES:
        check(len(problems(good | {n: b"x"})) == 1, f"NVIDIA's own {n} in the zip fails")


def test_default_pack_matches_owner_zip():
    """DEFAULT_PACK is the pack.json of the models/Zenith.zip the owner uses (when this checkout has one; git-ignored)."""
    import json
    desc = package.DEFAULT_PACK["description"]
    check("stone walls, gate" in desc and "science packs" in desc, "DEFAULT_PACK's description lists walls, gate and item kinds (0.3.1)")
    owner = package.ROOT / "models" / package.BUNDLED_ZIP
    if not owner.is_file():
        print("skip DEFAULT_PACK against models/Zenith.zip (none in this checkout)")
        return
    with zipfile.ZipFile(owner) as z:
        theirs = json.loads(z.read("pack.json").decode("utf-8"))
    check(theirs == package.DEFAULT_PACK, "DEFAULT_PACK equals models/Zenith.zip's pack.json"
          + ("" if theirs == package.DEFAULT_PACK else f" (differs: {sorted(k for k in set(theirs) | set(package.DEFAULT_PACK) if theirs.get(k) != package.DEFAULT_PACK.get(k))})"))


def test_fetch_vendor_runtimes():
    f = fetch_vendor_runtimes
    check(all(len(d) == 64 for _, d in f.AMD_FILES.values()) and len(f.AMD_ARCHIVE_SHA256) == 64, "pinned SHA-256s are 64 hex")
    check(sorted(n for n, _ in f.AMD_FILES.values()) == sorted(list(f.AMD_DLLS) + [f.AMD_LICENSE]),
          "fetch names match the names package.py and the leak scan expect")
    check(f.AMD_URL.startswith("https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/"), "downloads only from AMD's GitHub")
    try:
        f.download("https://example.com/x.zip", pathlib.Path("never"))
        check(False, "download refuses other hosts")
    except ValueError:
        check(True, "download refuses other hosts")
    # Fake archive with fake pins: checked, extracted, idempotent offline.
    import hashlib
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        blobs = {m: (b"data-" + n.encode()) for m, (n, _) in f.AMD_FILES.items()}
        arc = tmp / "a.zip"
        with zipfile.ZipFile(arc, "w") as z:
            for m, b in blobs.items():
                z.writestr(f.AMD_PREFIX + m, b)
        old = (dict(f.AMD_FILES), f.AMD_ARCHIVE_SHA256)
        try:
            f.AMD_FILES = {m: (n, hashlib.sha256(blobs[m]).hexdigest()) for m, (n, _) in old[0].items()}
            f.AMD_ARCHIVE_SHA256 = f.sha256_file(arc)
            dest = tmp / "dest"
            check(not f.amd_present(dest), "nothing present before")
            f.extract_amd(arc, dest)
            check(f.amd_present(dest), "extract writes the three files and the checksums match")
            check(f.fetch_amd(dest, url="https://invalid.invalid/never") == "present", "fetch is a no-op (no network) when present")
            (dest / "amd" / "license.md").write_bytes(b"changed")
            check(not f.amd_present(dest), "a changed file is not 'present'")
            f.AMD_FILES = {m: (n, "0" * 64) for m, (n, _) in old[0].items()}
            d2 = tmp / "d2"
            try:
                f.extract_amd(arc, d2)
                check(False, "a wrong file hash stops extraction")
            except ValueError:
                check(not (d2 / "amd").exists(), "a wrong file hash stops extraction, nothing written")
        finally:
            f.AMD_FILES, f.AMD_ARCHIVE_SHA256 = old


# The downloads' add-ons as before the move to the Zenith-3D-Team repos (0.3.1: five, all on); Tooltips has its own repo too
# and is bundled off. The looks Cozy, Grim Industrial and Cell Shaded are installed by the player (owner).
EXPECTED_BUNDLED = [("cinematic-shaders", "v0.6.3", True), ("immersive-enemies", "v0.1.4", True),
                    ("immersive-weather", "v0.3.6", True), ("cinematic-camera", "v0.3.4", True),
                    ("terrain-elevation", "v0.1.14", True),
                    ("tooltips", "v0.1.0", False)]


def test_org_addons():
    got = [(package.bundled_id(e["repo"]), e["tag"], e["on"]) for e in package.BUNDLED]
    check(got == EXPECTED_BUNDLED, f"BUNDLED is the downloads' add-ons, pinned, same on/off ({got})")
    check(all(e["repo"].startswith("Zenith-3D-Team/") for e in package.BUNDLED + package.OTHER_ADDONS),
          "every add-on repo is in the Zenith-3D-Team organization")
    check(all(e["tag"].startswith("v") for e in package.BUNDLED + package.OTHER_ADDONS), "every add-on repo has a pinned tag")
    check(package.IN_REPO_ADDONS == {}, f"IN_REPO_ADDONS is empty: Tooltips has its own repo too ({package.IN_REPO_ADDONS})")
    check(not (package.ROOT / "addons" / "tooltips").exists(), "addons/tooltips/ is not in this repo any more")
    others = {package.bundled_id(e["repo"]) for e in package.OTHER_ADDONS}
    check(others == {"cozy-shaders", "grim-industrial", "cell-shaded-shaders"} and
          not others & {i for i, _, _ in EXPECTED_BUNDLED} and not any(e["on"] for e in package.OTHER_ADDONS),
          f"the three looks are known, not in the downloads and on by no default ({sorted(others)})")
    check(package.bundled_id("Zenith-3D-Team/Terrain-Elevation") == "terrain-elevation"
          and package.bundled_id("Zenith-3D-Team/Zenith-Cinematic-Camera") == "cinematic-camera", "bundled_id")
    moved = ["addons-src/" + i for i in ("cinematic-shaders", "immersive-enemies", "immersive-weather")]
    tracked = subprocess.run(["git", "-C", str(package.ROOT), "ls-files", "--", *moved],
                             capture_output=True, text=True).stdout.strip()
    check(tracked == "", "the add-ons that have their own repo are not tracked in addons-src/ any more")

    # The dry run reads clones, never downloads, and a local --addon still replaces a bundled one.
    real_fetch = package.fetch_addon

    def no_fetch(*_a, **_k):
        raise AssertionError("downloaded")
    package.fetch_addon = no_fetch
    with tempfile.TemporaryDirectory() as tmp:
        local = pathlib.Path(tmp) / "cinematic-shaders"
        local.mkdir()
        (local / "addon.json").write_text('{"id": "cinematic-shaders", "version": "9.9.9", "api": 1.7, "entry": "main.gd"}',
                                          encoding="utf-8")
        ns = type("Args", (), {"no_addons": False, "channel": "public", "addon": [f"{local}:off"]})()
        try:
            plan = package.addons_plan(ns)
        finally:
            package.fetch_addon = real_fetch
        ids = [a["id"] for a in plan]
        tt_plan = [a for a in plan if a["id"] == "tooltips"]
        check(ids.count("cinematic-shaders") == 1 and plan[-1]["version"] == "9.9.9" and plan[-1]["on"] is False
              and len(plan) == len(EXPECTED_BUNDLED) + len(package.IN_REPO_ADDONS),
              f"addons_plan: --addon replaces the bundled one and includes IN_REPO_ADDONS ({plan})")
        check(all(a["source"].startswith("github:Zenith-3D-Team/") for a in plan[:len(EXPECTED_BUNDLED) - 1]),
              "addons_plan: pinned sources")
        check(len(tt_plan) == 1 and tt_plan[0]["source"] == "github:Zenith-3D-Team/Zenith-Tooltips@v0.1.0"
              and tt_plan[0]["on"] is False
              and tt_plan[0]["version"] == ("0.1.0" if tt_plan[0]["checked"] else "?"),  # (read from a clone, where there is one)
              f"addons_plan: tooltips from its repo, bundled off ({tt_plan})")
        unchecked = [a for a in plan if not a["checked"]]
        print(f"  addons_plan: {len(plan) - len(unchecked)} of {len(plan)} checked against a local clone")

    # The IN_REPO_ADDONS mechanism (empty now) still works: gather_addons zips an entry off by default, allows
    # --addon override, and respects --no-addons.
    real_bundled, real_in_repo = package.BUNDLED, package.IN_REPO_ADDONS
    with tempfile.TemporaryDirectory() as tmp:
        inrepo = pathlib.Path(tmp) / "example-addon"
        inrepo.mkdir()
        (inrepo / "addon.json").write_text('{"id": "example-addon", "version": "0.1.0", "api": 1.8, "entry": "main.gd"}', encoding="utf-8")
        (inrepo / "main.gd").write_text("extends Node\n", encoding="utf-8")
        package.BUNDLED = []
        package.IN_REPO_ADDONS = {"example-addon": {"path": str(inrepo), "default_on": False}}
        try:
            g_def = package.gather_addons(type("Args", (), {"no_addons": False, "channel": "public", "addon": []})())
            check(len(g_def) == 1 and g_def[0]["id"] == "example-addon" and g_def[0]["filename"] == "example-addon_0.1.0.zip"
                  and g_def[0]["on"] is False,
                  f"gather_addons packages an IN_REPO_ADDONS entry off by default ({g_def})")
            g_ovr = package.gather_addons(type("Args", (), {"no_addons": False, "channel": "public", "addon": [f"{inrepo}:on"]})())
            check(len(g_ovr) == 1 and g_ovr[0]["id"] == "example-addon" and g_ovr[0]["on"] is True,
                  f"gather_addons --addon <id>:on overrides default_on without duplicating ({g_ovr})")
            g_none = package.gather_addons(type("Args", (), {"no_addons": True, "channel": "public", "addon": []})())
            check(g_none == [], f"gather_addons --no-addons omits IN_REPO_ADDONS ({g_none})")
        finally:
            package.BUNDLED, package.IN_REPO_ADDONS = real_bundled, real_in_repo


def test_fetch_addons():
    """tools/fetch_addons.py: release zips (root or one folder down) into OUT/<id>/, kept when the version is there."""
    sys.path.insert(0, str(package.ROOT / "tools"))
    import fetch_addons

    def zip_of(top):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            z.writestr(top + "addon.json", '{"id": "%s", "version": "%s", "entry": "main.gd"}' % (calls[-1][0], calls[-1][1]))
            z.writestr(top + "scripts/x.gd", "extends Node\n")
        return buf.getvalue()

    calls = []

    def fake(repo, tag):
        calls.append((package.bundled_id(repo), tag.lstrip("v")))
        top = "" if len(calls) % 2 else repo.rsplit("/", 1)[-1] + "-" + tag.lstrip("v") + "/"
        return zip_of(top), f"github:{repo}@{tag}"

    with tempfile.TemporaryDirectory() as tmp:
        out = pathlib.Path(tmp)
        done = fetch_addons.fetch(out, fetcher=fake)
        ids = [d[0] for d in done]
        check(ids == [package.bundled_id(e["repo"]) for e in package.BUNDLED] and len(calls) == len(package.BUNDLED),
              f"fetch_addons: every BUNDLED add-on fetched ({ids})")
        check(all((out / i / "addon.json").is_file() and (out / i / "scripts" / "x.gd").is_file() for i in ids),
              "fetch_addons: OUT/<id>/ holds the add-on, a tag archive's top folder dropped")
        before = len(calls)
        again = fetch_addons.fetch(out, fetcher=fake)
        check(len(calls) == before and all(w.endswith("(kept)") for _, _, w in again), "fetch_addons: a fetched version is kept")
        # A made-up entry, so the test doesn't hang on which add-ons OTHER_ADDONS has.
        real_other = package.OTHER_ADDONS
        package.OTHER_ADDONS = [{"repo": "Zenith-3D-Team/Zenith-Extra-Example", "tag": "v0.1.0", "on": False}]
        try:
            fetch_addons.fetch(out, fetcher=fake, also=["extra-example"])
            check((out / "extra-example" / "addon.json").is_file(), "fetch_addons --also extra-example: that one of OTHER_ADDONS")
            shutil.rmtree(out / "extra-example")
            fetch_addons.fetch(out, include_other=True, fetcher=fake)
            check(all((out / package.bundled_id(e["repo"]) / "addon.json").is_file() for e in package.OTHER_ADDONS),
                  "fetch_addons --all: every OTHER_ADDONS one too")
        finally:
            package.OTHER_ADDONS = real_other


def test_zip_links():
    z = package.zip_links
    check(z("[a](LICENSE) [b](docs/ADDONS.md#x)", "CREDITS.md") == "[a](LICENSE.txt) [b](ADDONS.md#x)",
          "zip links: a doc the download carries is linked beside it, by its name there")
    check(z("[a](../ARCHITECTURE.md) [b](RUNNING.md#y) [c](../client/tests)", "docs/ADDONS.md") ==
          f"[a]({package.PUBLIC_REPO}/blob/main/ARCHITECTURE.md) [b]({package.PUBLIC_REPO}/blob/main/docs/RUNNING.md#y) "
          f"[c]({package.PUBLIC_REPO}/tree/main/client/tests)", "zip links: the others go to the public repo")
    same = "[a](https://example.org/x.md) [b](#here) [c](mailto:x) [d](nope.md) [e](../../outside.md)"
    check(z(same, "docs/ADDONS.md") == same, "zip links: web links, anchors and unknown files stay")
    left = []
    for src, _dst in package.DOCS:
        if src.endswith(".md"):
            text = z((package.ROOT / src).read_text(encoding="utf-8"), src)
            left += [f"{src}: {m.group(2)}" for m in package.MD_LINK.finditer(text)
                     if ":" not in m.group(2) and m.group(2) not in [d for _s, d in package.DOCS]]
    check(not left, f"zip links: no doc of a download has a link that leads nowhere there {left[:4]}")


def test_godot_licence():
    src = dict((d, s) for s, d in package.DOCS).get("GODOT-COPYRIGHT.txt")
    text = (package.ROOT / src).read_text(encoding="utf-8") if src else ""
    check("Godot Engine contributors" in text and "Permission is hereby granted" in text,
          "licences: the download carries Godot's MIT notice")


def test_server_scripts():
    check(package.missing_server_files() == [], f"server: every file a packed script calls is packed too {package.missing_server_files()}")
    without = [n for n in package.SERVER_FILES if n != "core_split.ps1"]
    check(package.missing_server_files(without) == ["run-server.ps1: core_split.ps1", "factorio-with-zenith.ps1: core_split.ps1"],
          "server: a script left out is named, with those that call it")
    with tempfile.TemporaryDirectory() as tmp:
        folder = pathlib.Path(tmp)
        (folder / "a.ps1").write_text('# . (Join-Path $here "comment.ps1")\n. (Join-Path $PSScriptRoot "b.ps1")\n& "$here\\lib\\c.ps1"\n'
                                      '$m = Join-Path $here "data\\mods"\n$r = Join-Path $repo "tools\\rcon.py"\n')
        (folder / "d.sh").write_text('# "$here/comment.sh"\nsource "$here/e.sh"\nbash f.sh\nln -s "$repo/mod/x" "$here/data"\npython3 "${here}/g.py"\n')
        (folder / "f.sh").write_text("echo\n")
        got = package.missing_server_files(["a.ps1", "d.sh"], folder)
        check(got == ["a.ps1: ../tools/rcon.py", "a.ps1: b.ps1", "a.ps1: lib/c.ps1", "d.sh: e.sh", "d.sh: f.sh", "d.sh: g.py"],
              f"server: calls are found in PowerShell and shell, not in comments {got}")
    if sys.platform != "win32":
        return
    # As in a download: only the packed files, and a stand-in for Factorio that writes down how it was started.
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp)
        (root / "mod" / "factorio-3d-bridge").mkdir(parents=True)
        (root / "server").mkdir()
        for name in package.SERVER_FILES:
            shutil.copy2(package.ROOT / "server" / name, root / "server" / name)
        (root / "server" / "saves").mkdir()
        (root / "server" / "saves" / "world.zip").write_bytes(b"")
        (root / "game" / "data").mkdir(parents=True)
        (root / "game" / "bin" / "x64").mkdir(parents=True)
        fake = root / "game" / "bin" / "x64" / "factorio.cmd"
        fake.write_text("@echo started %*\n")
        try:
            run = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(root / "server" / "run-server.ps1"),
                                  "-Factorio", str(fake)], capture_output=True, text=True, errors="replace", timeout=120)
            check(run.returncode == 0 and "started " in run.stdout and "--start-server" in run.stdout and "[core-split]" in run.stdout,
                  f"server: run-server.ps1 starts Factorio with only the packed files {(run.stdout + run.stderr)[-300:] if run.returncode else ''}")
        finally:
            link = root / "server" / "data" / "mods" / "factorio-3d-bridge"
            if link.exists():
                link.rmdir()  # the junction itself, before the folder is emptied


def test_launcher_options():
    """client/data/launcher.json tells the launcher, out of Zenith.pck, which of its options this Zenith knows."""
    import fnmatch
    import json
    import re
    root = pathlib.Path(__file__).resolve().parents[2]
    options = json.loads((root / "client/data/launcher.json").read_text(encoding="utf-8"))["options"]
    switches = (root / "client/scripts/switches.gd").read_text(encoding="utf-8")
    check("play-in-place" in options and all(f'"--{o}": true' in switches for o in options), f"launcher.json names options Zenith has: {options}")
    presets = (root / "client/export_presets.cfg").read_text(encoding="utf-8")
    taken = [[p.strip() for p in line.split(",")] for line in re.findall(r'^include_filter="(.*)"', presets, re.M)]
    left_out = [[p.strip() for p in line.split(",")] for line in re.findall(r'^exclude_filter="(.*)"', presets, re.M)]
    there = [any(fnmatch.fnmatch("data/launcher.json", p) for p in f) for f in taken]
    check(len(there) >= 5 and all(there) and not any(fnmatch.fnmatch("data/launcher.json", p) for f in left_out for p in f if p), "and every download has the file")


if __name__ == "__main__":
    test_launcher_options()
    test_server_scripts()
    test_zip_links()
    test_godot_licence()
    test_items_folder()
    test_character_folder()
    test_extra_pack()
    test_no_items_folder()
    test_only_items()
    test_leak_scan_clean_and_hits()
    test_build_manifest_and_version_validation()
    test_windows_template_option()
    test_shader_baker_option()
    test_vendor_rules()
    test_copy_vendor_runtimes()
    test_fetch_vendor_runtimes()
    test_native_libraries()
    test_godot_48_only()
    test_v1_launcher()
    test_nvidia_vendor_rules()
    test_copy_nvidia_runtimes()
    test_dlss_problems()
    test_default_pack_matches_owner_zip()
    test_org_addons()
    test_fetch_addons()
    print(f"{len(FAILS)} fail(s)")
    sys.exit(1 if FAILS else 0)
