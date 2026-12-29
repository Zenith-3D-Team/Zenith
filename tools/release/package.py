"""Builds the download players get: the client exported with Godot, with the bridge mod and the
server scripts beside it, zipped as dist/Zenith-<version>-<platform>.zip. Uploads nothing.

    python3 tools/release/package.py [--godot <godot exe>] [--channel public|dev]
        [--platform windows|linux|linux-arm64|windows-arm64|macos|supported|unsupported|all]
        [--no-addons] [--addon <add-on folder>[:off]]... [--addons-dry-run] [--models <folder>]
    python3 tools/release/package.py --models <folder> --zenith-zip <out.zip>   # the zip alone

Two channels (owner: public downloads carry no testing tools; dev builds do). `public`, the
default, is the release on the public repo. `dev` is for the shared private dev repo:
dist/Zenith-<version>-dev-<platform>.zip, exported with the custom feature tag `zenith_dev` (set
on the export preset for that export alone, export_presets.cfg put back after), which
Settings.dev_tools() reads: the main menu's Performance test and --perf-test, the debug menu
(Ctrl+F12) and its overlays are there only then. A dev zip also carries PERFORMANCE-TEST.md and
the docs' dev-build parts (between <!-- dev --> and <!-- /dev --> marks, cut from a public zip's
copies), and START HERE.txt says it is a development build.

Every download carries Zenith's own add-ons (BUNDLED: Cinematic shaders, Immersive Enemies, Immersive
Weather, the Cinematic camera and Terrain Elevation, all switched on, and
Tooltips, switched off by default), each GitHub add-on from its pinned
release tag in BUNDLED (IN_REPO_ADDONS, add-ons kept in this repo, is empty now; never
floating on an unpinned branch) into addons/<id>_<version>.zip, with addons/bundled.json giving each one's
first state (addon_loader.gd) and BUILD.json recording the build's version, channel, and bundled add-ons.
OTHER_ADDONS lists the organization's add-on repos that are known but not in the downloads: the look add-ons Cozy
shaders, Grim Industrial and Cell Shaded shaders, which players install from their own GitHub releases (the launcher's Add-ons page).
--addon <folder>[:off] bundles a local folder (an add-on's clone, a work in progress)
instead of (or besides)
them, the old way; --no-addons leaves them all out; --addons-dry-run prints the add-on list a build would
carry (ids and versions read from the local clones at the pinned tags, nothing downloaded) and builds nothing.

--models <folder> zips a modeller's models (the .glb and .gltf files at the folder's top and in its
items/ folder, with any files a .gltf points at, and its character/ folder: Vasillo's engineer and its masks, on in a
new settings file) into the download's models/Zenith.zip beside the program, with a pack.json
(name "Zenith", author Vasillo, his permission) and a README.txt. Zenith reads that folder at
start-up and the zip is a model pack (model_packs.gd), on top of the built-in ones (FUE5, Wube3DP,
Placeholders) the first time, so the download shows them out of the box; the Model packs window
moves it or turns it off, and `-- --no-custom-models` leaves it out. Only for builds whose modeller
agreed (the dev builds with Vasillo's models): the models aren't Zenith's, and the zip and
the models folder's README.txt say so. --zenith-zip <out.zip> (or its old name
--default-zip) writes that zip alone (a source build's models/Zenith.zip) and builds nothing else.
--extra-pack <folder> (repeatable) zips another model pack folder as it is (pack.json and all) into the download's
models/<folder name>.zip. A look's pack is off in a new settings file and turned on by its look (settings.gd DEFAULTS
model_packs off, "Model packs follow look"). No release build passes it at present: Cozy's pack is in its add-on.
--pack-textures webp (default) writes the zip's .glb files with their pictures as WebP
(tools/models/compress_pack.py: colour maps lossy at 90, normal and data maps lossless; about a
quarter of the size); png puts the modeller's files in as they are, as before.

windows and linux are the downloads Zenith supports. linux-arm64 (issue #8), windows-arm64 and
macos (a universal app: Apple Silicon and Intel) are UNSUPPORTED (owner's label): built the same way, never run by
anyone; each zip says so in its name ("-unsupported") and in UNSUPPORTED.txt inside. macOS is
exported from Windows without Apple's signature (ad-hoc only) or notarization.

Exports with Godot 4.8 only (--godot, default $GODOT, else our 4.8 build in art-src/godot-build/out/4.8-clang/).
Needs the 4.8 export templates in Godot's export_templates/4.8.stable/ folder (Godot: Editor → Manage Export
Templates, or the .tpz from Godot's releases page unpacked there); a platform whose template is missing stops
the build before anything is exported, never an older engine's. The
exported client finds `mod/` and `server/` next to its own executable (client/scripts/menu/paths.gd),
so the zip unpacks into one folder that runs as it is.

The native library (belt_sim: client/native/belt_sim.gdextension, docs/RUNNING.md) is copied here, not
exported by Godot: client/native/ is hidden from Godot's editor (client/scripts/native_library.gd loads
it). Every download gets the .gdextension and its platform's library from client/native/bin (all
committed; nothing here builds them: Windows x86_64 by client/native/belt_sim/build.bat with MSVC, the
others by build_cross.py with Zig) beside the program: Zenith.exe, Zenith.x86_64 / Zenith.arm64, and
macOS's inside Zenith.app/Contents/MacOS/ (the universal dylib). Each library is checked first
(native_check.py: its format, architecture, belt_sim_library_init exported, and built from the C++ sources
as they are here, by the mark the build puts in it, so none that was built from older sources ships). A platform whose library
is missing or wrong stops the build; --allow-missing-native packages it without one (the old way: that
download runs belt_sim.gd and the GDScript twins). The upscalers library
(client/native/upscalers.gdextension and its git-ignored DLL, client/native/upscalers/build.bat; AMD FSR
3.1/4.1 and NVIDIA DLSS's capability checks and drawing, client/scripts/menu/upscalers.gd) goes beside
Zenith.exe the same way when the DLL is there; --windows-template or --vendor-runtimes without it is an
error (those builds are for the vendor upscalers, which would be greyed out without the library).

--windows-template <exe> exports the Windows download with a self-built Godot template
(tools/godot/build_template.ps1) instead of the official one: the Windows preset's
custom_template/release is set to it for that export alone and export_presets.cfg put back byte
for byte after, as with the dev feature, so no build path is ever committed. Without it nothing
changes: Godot's official template, as before.

--shader-baker (default off) turns on Godot's export-time shader baker (Godot 4.5+, the preset option
shader_baker/enabled) for that export alone, export_presets.cfg put back byte for byte after. Godot then
compiles the engine's own shaders and the exported materials' shaders to the platform's driver format
(the project's rendering/rendering_device/driver for that platform: DXIL for Windows' d3d12, SPIR-V for
Linux's vulkan) and stores them in the pck's res://.godot/shader_cache/, so a player's first start
skips that compile (the driver's pipeline step still runs). Shaders of materials made in code at run
time, add-ons' and mods' shaders, and the other driver (Vulkan on Windows) are not baked. The baker
needs the exporting editor to run a real renderer, so such an export runs Godot WITHOUT --headless (an
editor window opens for the export; muted). macOS (Metal) can't be baked from a Windows editor: its
export stays as before, with a note. BUILD.json's "shaders" says "baked" or "runtime".

--vendor-runtimes <dir>|none puts AMD's FSR runtime libraries into the Windows x86_64 download's
vendor/amd/ (the two signed DLLs and AMD's license.md, from <dir>/amd/, which
tools/release/fetch_vendor_runtimes.py fills). Default none: no vendor files, so a release only
carries them when the owner turns it on. No other platform, and no source archive, ever gets them
(tools/release/leak_scan.py checks that on every zip).

--ship-nvidia (default off; needs --vendor-runtimes <dir>) also puts Zenith's own build of Streamline's open part, from
<dir>/streamline-interposer/ (tools/dlss/build_streamline.ps1: sl.interposer.dll, zenith-sl-manifest.txt, Streamline's
MIT license.txt and THIRD-PARTY-NOTICES.txt; the DLL's SHA-256 is checked against the manifest), into the Windows x86_64 download's
vendor/nvidia/, and BUILD.json then says "vendor": "amd+nvidia", the one case leak_scan.py lets vendor/nvidia/
through. NVIDIA's own sl.common.dll, sl.dlss.dll and nvngx_dlss.dll are never shipped: the player downloads them. Without the flag, no NVIDIA file.
"""

import argparse
import hashlib
import io
import json
import urllib.error
import urllib.request
import os
import pathlib
import posixpath
import re
import shutil
import subprocess
import sys
import zipfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import fetch_vendor_runtimes  # noqa: E402
import leak_scan  # noqa: E402
import native_check  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[2]
# BeltSimNative's library and its .gdextension, put beside the program for native_library.gd to load.
NATIVE_CONFIG = ROOT / "client" / "native" / "belt_sim.gdextension"
# platform -> (the library in client/native/bin, the architectures it must hold). Windows x86_64's is MSVC's
# (build.bat), the others Zig's (client/native/belt_sim/build_cross.py); macOS's is universal.
NATIVE_LIBS = {"windows": ("belt_sim.windows.template_release.x86_64.dll", ("x86_64",)),
               "windows-arm64": ("belt_sim.windows.template_release.arm64.dll", ("arm64",)),
               "linux": ("libbelt_sim.linux.template_release.x86_64.so", ("x86_64",)),
               "linux-arm64": ("libbelt_sim.linux.template_release.arm64.so", ("arm64",)),
               "macos": ("libbelt_sim.macos.template_release.universal.dylib", ("x86_64", "arm64"))}
NATIVE_DLL = NATIVE_LIBS["windows"][0]
# Where the program is inside the download, when not at its top: macOS's inside the app bundle (Godot, and
# native_library.gd, look beside the executable).
NATIVE_DEST = {"macos": "Zenith.app/Contents/MacOS"}
# The upscalers library (ZenithUpscalerCaps and the vendor upscalers, upscalers.gd), git-ignored: built by
# client/native/upscalers/build.bat, put beside Zenith.exe when it is there.
UPSCALERS_CONFIG = ROOT / "client" / "native" / "upscalers.gdextension"
UPSCALERS_DLL = "upscalers.windows.template_release.x86_64.dll"
NATIVE_BIN = ROOT / "client" / "native" / "bin"
NATIVE_SOURCES = native_check.SOURCES  # (None: a library's names aren't compared with them)
MOD = ROOT / "mod" / "factorio-3d-bridge"
# platform -> (export preset, the program's name in the folder). macOS's export is a .zip holding
# Zenith.app, whose entries go into the download as they are.
PRESETS = {"windows": ("Windows Desktop", "Zenith.exe"), "linux": ("Linux", "Zenith.x86_64"),
           "linux-arm64": ("Linux ARM64 (unsupported)", "Zenith.arm64"),
           "windows-arm64": ("Windows ARM64 (unsupported)", "Zenith.exe"),
           "macos": ("macOS (unsupported)", "Zenith.zip")}
SUPPORTED = ["windows", "linux"]
UNSUPPORTED_HEAD = """Zenith {version} for {what}: UNSUPPORTED

This build has never been run by anyone, and isn't supported: it is here for players who want to
try it. Please report what happens on the project's issue tracker; there may be no fix.
"""
# Downloads nobody has tried: "-unsupported" in the zip's name and UNSUPPORTED.txt inside.
UNSUPPORTED = {
    "linux-arm64": ("Linux on ARM64 (aarch64)", """
Factorio itself has no Linux ARM64 build. Zenith needs a real Factorio 2.1 running beside it (it
draws Factorio's game, and reads its graphics and sounds from your install), so Factorio has to run
under an x86-64 emulator such as Box64 or FEX-Emu, as a headless server or the full game. Point
Settings -> Factorio install at that Factorio. Expect it to be slow: the emulated Factorio runs the
game, Zenith draws it natively.

The client's textures are packed for desktop graphics (S3TC/BPTC), as the ARM64 desktops' GPUs read
them (Apple, Snapdragon X, NVIDIA and AMD cards); a GPU without them, such as a Raspberry Pi's,
likely can't run it.
"""),
    "windows-arm64": ("Windows on ARM64", """
Zenith runs natively on ARM64 here. Factorio has no Windows ARM64 build: Windows runs Factorio's
x64 build through its own emulation, which Zenith starts like any Factorio. Expect the game itself
to run slower than on an x64 PC. If Factorio isn't found, set it in Settings -> Factorio install.
"""),
    "macos": ("macOS (Apple Silicon and Intel)", """
Zenith.app is a universal app (Apple Silicon and Intel) exported on Windows: it is not signed with
an Apple developer ID (only ad-hoc) and not notarized, so macOS refuses to open it the first time.
Open Terminal in the unpacked Zenith folder and run:
    xattr -dr com.apple.quarantine .
Right-click and Open alone is not enough: macOS then runs Zenith.app from a hidden copy, where it can't
find the folders beside it.

Keep the mod and server folders beside Zenith.app: Zenith starts Factorio with the bridge mod from
there. Factorio has a native macOS build; if Zenith doesn't find it, set Settings -> Factorio
install to factorio.app/Contents/MacOS/factorio. The scripts in server/ are for Windows and Linux;
Zenith's menu starts Factorio by itself.
"""),
}
# relay.py: the user guide's "The server on another PC" runs it from the download's server folder.
SERVER_FILES = ["server-settings.json", "run-server.ps1", "core_split.ps1", "run-headless.sh", "download-headless.sh",
                "factorio-with-zenith.ps1", "relay.py"]
# A path a PowerShell or shell script makes from its own folder or the one above it: Join-Path $here "x", "$here/x", "$repo/x".
SCRIPT_PATH = re.compile(r"""(?:Join-Path\s+\(?|["'])\$\{?(here|PSScriptRoot|repo)\}?["']?(?:\s+["']|[\\/])([\w.\\/-]+)""", re.I)
SCRIPT_KINDS = (".ps1", ".psm1", ".sh", ".py", ".json", ".cmd", ".bat")
# The models from Wube's printable release (CC BY-NC) and from FUE5 (CC BY-NC-SA) ship inside the game:
# their per-model lists and licence terms go beside it, as the licences ask.
DOCS = [("LICENSE", "LICENSE.txt"), ("LICENSING.md", "LICENSING.md"), ("CREDITS.md", "CREDITS.md"), ("docs/USER-GUIDE.md", "USER-GUIDE.md"),
        ("docs/ADDONS.md", "ADDONS.md"), ("docs/MODELLERS.md", "MODELLERS.md"),
        ("docs/MODEL-PACK-STANDARD.md", "MODEL-PACK-STANDARD.md"), ("docs/MODEL-PACK-ENTITIES.md", "MODEL-PACK-ENTITIES.md"),
        ("client/assets/models/packs/wube3dp/CREDITS.md", "MODEL-CREDITS.md"),
        ("client/assets/models/packs/fue5/README.md", "FUE5-MODELS.md"),
        ("client/assets/branding/README.md", "LOGO-LICENCE.md"),
        # Godot's MIT licence text and those of the parts in the engine: they ship with every copy of its binary.
        ("tools/release/GODOT-COPYRIGHT.txt", "GODOT-COPYRIGHT.txt")]
# The testing tools' own docs, only in a dev build.
DEV_DOCS = [("docs/PERFORMANCE-TEST.md", "PERFORMANCE-TEST.md")]
CHANNELS = ["public", "dev"]
# The feature tag a dev export carries (client/scripts/menu/settings.gd DEV_FEATURE).
DEV_FEATURE = "zenith_dev"
# A doc's dev-build parts: whole lines between marks on lines of their own, or words between marks
# inside a line. A dev zip keeps them without the marks, a public one cuts them.
DEV_BLOCK = re.compile(r"^<!-- dev -->\r?\n(.*?)^<!-- /dev -->\r?\n", re.S | re.M)
DEV_INLINE = re.compile(r"<!-- dev -->(.*?)<!-- /dev -->", re.S)
MODELS_README = """Your own 3D models for Zenith.

Put a .glb file here named after the Factorio entity it draws, and Zenith uses it in place of its
own model of that name the next time it starts. Everything not here keeps Zenith's own model; with
nothing here, Zenith looks as it always does.

Model packs go here too, like texture packs: a .zip as you downloaded it (no need to unpack it) or a
folder, its models anywhere inside. The loose .glb files here count as one pack. The Model packs
window (the main menu, the Esc menu, Settings) lists them beside Zenith's own (FUE5, Wube3DP and
Placeholders, built in), with how many models each has: move them between Available and Selected,
order them (when two packs have a model of the same name, the higher one wins), and pick a pack for
any one model with its preview. It also opens this folder.

Names are Factorio's internal names, for example:
  transport-belt.glb, transport-belt-curve-left.glb, transport-belt-curve-right.glb
  inserter.glb, inserter-east.glb, inserter-south.glb, inserter-west.glb (the base, per direction)
  inserter-arm-basic-upper.glb, inserter-arm-basic-hand-open.glb, inserter-arm-basic-hand-closed.glb
  burner-mining-drill.glb, burner-mining-drill-east.glb, -south.glb, -west.glb

1 unit = 1 tile, the origin at the footprint's centre on the ground, facing north (Blender +Y).
Beside Zenith, MODELLERS.md shows how to make a first model, MODEL-PACK-ENTITIES.md has every name
and size, and MODEL-PACK-STANDARD.md the rest: moving parts, materials, belts, pack.json.

To start Zenith with its own models only, without removing these: move the packs to Available in
the Model packs window, or start it with
  -- --no-custom-models
after the program's name (a shortcut's Target), or empty this folder.
"""


# Added to the models folder's README.txt when the download comes with models in it (--models).
MODELS_BUNDLED = """
This download comes with Zenith.zip here: {count} models made by Vasillo for Zenith and used with
his permission (CREDITS.md beside Zenith). They aren't Zenith's own and aren't under its GPL
licence. Move Zenith to Available in the Model packs window, remove the zip, or start Zenith with
-- --no-custom-models, to see Zenith's own.
"""
# The bundled models' pack (--models): models/Zenith.zip's pack.json and README.txt (it was Default.zip, "Default":
# Zenith reads an old one as this pack).
BUNDLED_ZIP = "Zenith.zip"
DEFAULT_PACK = {
    "name": "Zenith",
    "author": "Vasillo",
    "licence": "\u00a9 David (Vasillo), used in Zenith with his permission; not under Zenith's GPL licence",
    # The link at the top of the pack's details, here and in the launcher.
    "homepage": "https://www.patreon.com/cw/Vasillo",
    # The Model packs window's line over the preview (pack.json "credit", used as it is).
    "credit": "© Vasillo · used with permission",
    "description": "Vasillo's textured models made for Zenith: the engineer character (with light and heavy armor, pickaxe, pistol, and submachine gun), transport belts of every tier with curves, start and end pieces, underground belts, splitters, inserters, mining drills, assembling machine 1, pipes, gun turret, stone walls, gate, ores, and item models (including science packs, engines, ammo, rockets, and grenades).",
    "icon": "transport-belt-curve-left",
    # Zenith's gear (Vasillo's too, client/assets/branding/README.md), put in the zip by default_zip.
    "icon_image": "zenith.png",
    # His textures drawn as their files say (pack.json "shading", model_packs.gd shading()).
    "shading": "pbr",
    # Item lane offset from each belt's centre line tuned for Vasillo's belt rails and PBR geometry
    # (pack.json "belt_lane_offset", belt_lane_inset.gd).
    "belt_lane_offset": 0.16,
    # His belt surface (the Belt_Surface mesh of transport-belt, curves, undergrounds, ends and splitter alike)
    # tops out at 0.25: the items' lowest points rest on it, not 0.02 above it (belt_lane_inset.gd item_height).
    "belt_item_height": 0.25,
}
DEFAULT_ICON = ROOT / "client" / "icon.png"
DEFAULT_README = """Zenith: Vasillo's models for Zenith.

These models were made by David (Vasillo) for Zenith and are used in it with his permission. They
aren't Zenith's own and aren't under its GPL licence: don't pass them on apart from Zenith.
Zenith reads this zip as it is (no need to unpack it); the Model packs window orders it among the
other packs or turns it off.
"""


ADDONS_README = """Zenith add-ons go here: each a .zip as you downloaded it (no need to unpack it), or a folder
with its addon.json (or put them in Zenith's user data folder, which keeps them across updates).
The Add-ons menu (main menu, Esc menu, Settings) lists them, with a switch, settings and keys for
each. An add-on is a program running with your rights, so one you add is off until you switch it on
there: switch on only add-ons from people you trust. ADDONS.md says how to write one.
"""

START_HERE = """Zenith {version}: Factorio in 3D

You need Factorio 2.1 (Space Age optional) installed on this computer. Zenith reads Factorio's
graphics, sounds and fonts from your own copy and never copies them.

1. Start {exe}.
2. Single player -> New game (or Load game for one of your saves). Zenith starts Factorio in the
   background with the bridge mod from the mod folder here, and connects by itself.
3. If Factorio isn't found, set its folder in Settings -> Factorio install.

Your worlds are in Factorio's own saves folder. Settings, backups, server data and worlds made with
0.3.3 or older are in Zenith's user folder (%APPDATA%\\Godot\\app_userdata\\Zenith on Windows).
None of it is in this folder, so updating is just unpacking the new version. Much older versions kept
worlds in their own server\\saves folder: unpack this one over such a version to bring them across,
or copy them into the user folder's saves.

Ctrl+F9 opens the same game in Factorio itself; Ctrl+F9 there comes back.
There is also a launcher, which installs Zenith, keeps it up to date and has your worlds, add-ons and
model packs in one window: https://github.com/Zenith-3D-Team/Zenith-Launcher
To use this copy with it, press "I have it already" there.

USER-GUIDE.md has the controls and everything else. Bug reports are welcome on the project's
issue tracker.
"""
START_HERE_DEV = """
This is a DEVELOPMENT BUILD, for the dev repo's testers: it has the testing tools the public
downloads leave out, the main menu's Performance test (PERFORMANCE-TEST.md) and the debug menu
(Ctrl+F12 in a game). Please don't pass it on.
"""
# Belt v2 (the Lines engine) is the default from 0.3.3, with the 0.3.3 bridge optimizations and --dh-narrow-inval on
# by default. A second launch file beside the program starts Zenith the old way, with belt v1 (the Permanent fallback,
# --belt-engine=v1) and those optimizations off for that run; any extra arguments are passed on after it.
V1_LAUNCHER = "Zenith (belt v1)"
# The 0.3.3 bridge optimizations (default on) the v1 launcher turns off, by the bridge's /f3d-bs and /f3d-perf
# switches (sent at every join by --bridge-bs / --bridge-perf). --bridge-session=on sends them as launch pairs: they
# last only while Zenith runs from this launcher; the next normal start puts the save's own (or the defaults) back.
# opt_034_master is sent off too, which forces every 0.3.3 optimization off, also any a save turned on by console.
# Not prof_034 (a profiling gate) nor craft_events_count_only (a diagnostic mode): both are off by default.
V1_BRIDGE_BS = ("opt_034_master", "cert_sched_034", "split_evid_034", "lane_wake_034", "scan_retain_034", "anchor_034",
                "anchor_chest_034", "craft_events_034", "hand_geom_034", "drill_sched_034")
V1_BRIDGE_PERF = ("opt_034_master", "obs_cache_034", "lod_opt_034", "map_inval_034", "circuit_ev_034")
# The client arguments after `--`, one definition for the three platforms' launch files.
V1_ARGS = ("--belt-engine=v1",
           "--bridge-bs=" + ",".join(f"{k}=off" for k in V1_BRIDGE_BS),
           "--bridge-perf=" + ",".join(f"{k}=off" for k in V1_BRIDGE_PERF),
           "--bridge-session=on",
           "--dh-narrow-inval=off")
V1_ARGS_TEXT = " ".join(f'"{a}"' if "," in a else a for a in V1_ARGS)  # commas quoted for cmd's sake
START_HERE_V1 = """
Belts: Zenith simulates belts itself with Belt V2, its default engine since 0.3.3: whole lines of belts
at a time in its native library, checked against the game's reads. V2 is not finished yet: more belt
work is planned before 0.4.0. "{launcher}" starts Zenith the old way instead, with the belt v1 engine
and the bridge optimizations of 0.3.3 off (the same as starting {exe} with: -- --belt-engine=v1 and the
bridge switches in the launch file). Use it if belts look wrong with V2. It applies only while Zenith
is started with this launch file: start {exe} itself and the same save runs with Belt V2 again.{extra}
"""
START_HERE_V1_MAC = ("\nmacOS refuses it the first time too: right-click it and choose Open, or run in Terminal:\n"
                     '    xattr -d com.apple.quarantine "{launcher}"')


def _check_module():
    if str(ROOT / "tools") not in sys.path:
        sys.path.insert(0, str(ROOT / "tools"))
    import check  # noqa: E402
    return check


def default_godot():
    """The Godot 4.8 editor every platform exports with: $GODOT, else our 4.8 build
    (art-src/godot-build/out/4.8-clang/), else a 4.8 elsewhere (tools/check.py godot_path); None without one."""
    return _check_module().godot_path()


# The release template each preset exports with, inside Godot's export_templates/<version>/ folder.
TEMPLATE_FILES = {"windows": "windows_release_x86_64.exe", "windows-arm64": "windows_release_arm64.exe",
                  "linux": "linux_release.x86_64", "linux-arm64": "linux_release.arm64", "macos": "macos.zip"}


def template_folder_name(version):
    """Godot's export templates folder for an editor's `--version` (4.8.stable.zenith.6b1d9928d -> 4.8.stable):
    GODOT_VERSION_FULL_CONFIG, the version number and status without the build name or hash."""
    match = re.match(r"(\d+\.\d+(?:\.\d+)?\.[a-z]+\d*)", version or "")
    return match.group(1) if match else ""


def export_templates_dir(godot):
    """Where that editor looks for export templates: editor_data/export_templates beside it in self-contained
    mode (a _sc_ file there), else the user's Godot data folder."""
    exe = pathlib.Path(godot)
    if (exe.parent / "_sc_").exists() or (exe.parent / "._sc_").exists():
        return exe.parent / "editor_data" / "export_templates"
    if sys.platform == "win32":
        return pathlib.Path(os.environ.get("APPDATA", "")) / "Godot" / "export_templates"
    if sys.platform == "darwin":
        return pathlib.Path.home() / "Library" / "Application Support" / "Godot" / "export_templates"
    data = os.environ.get("XDG_DATA_HOME") or str(pathlib.Path.home() / ".local" / "share")
    return pathlib.Path(data) / "godot" / "export_templates"


def require_godot_48(godot, platforms, windows_template=None):
    """Stop before any export unless `godot` is a Godot 4.8 editor and every platform about to be exported
    has its 4.8 release template (Windows with --windows-template uses that instead). Never an older one."""
    check = _check_module()
    if not godot:
        sys.exit(check.GODOT_MISSING)
    version = check.godot_version(godot)
    if not check.is_godot_series(version):
        sys.exit(f"{godot} is Godot {version or '(version unknown)'}: Zenith exports with Godot "
                 f"{check.GODOT_SERIES} only (pass --godot or set $GODOT to a 4.8 editor)")
    folder = export_templates_dir(godot) / template_folder_name(version)
    missing = [TEMPLATE_FILES[p] for p in platforms
               if not (p == "windows" and windows_template) and not (folder / TEMPLATE_FILES[p]).is_file()]
    if missing:
        sys.exit(f"Godot {version}'s export templates are missing: expected {', '.join(missing)} in {folder} "
                 f"(install the {template_folder_name(version)} templates: Godot's Editor -> Manage Export "
                 f"Templates, or unpack Godot_v{check.GODOT_SERIES}-stable_export_templates.tpz there)")
    return version


# Godot's macOS template is a universal binary only, and a universal (or arm64) export needs every
# texture imported in ETC2/ASTC too. That is switched on for the macOS export alone and back off
# after (the project and its .import files as they were), so the other downloads and everyday work
# keep their imports.
ETC2_SETTING = "textures/vram_compression/import_etc2_astc=true"


def export_with_etc2(godot, preset, out_exe):
    client = ROOT / "client"
    project = client / "project.godot"
    before = project.read_bytes()
    # Every .import file as it is now, written back afterwards byte for byte. (Put back with git
    # checkout, they also lost any change made to them before the build: hundreds after an import.)
    imports = {p: p.read_bytes() for p in client.rglob("*.import") if ".godot" not in p.parts}
    text = before.decode("utf-8")
    nl = "\r\n" if "\r\n" in text else "\n"
    project.write_text(text.replace("[rendering]" + nl, "[rendering]" + nl + nl + ETC2_SETTING + nl, 1),
                       encoding="utf-8", newline="")
    try:
        # An import pass first: the export alone stops at the setting it hasn't imported for yet.
        subprocess.run([godot, "--headless", "--path", str(client), *godot_log("import " + preset), "--import"], capture_output=True, text=True)
        export(godot, preset, out_exe)
    finally:
        project.write_bytes(before)
        for p in client.rglob("*.import"):
            if ".godot" in p.parts:
                continue
            if p not in imports:
                p.unlink()  # made by the import pass
            elif p.read_bytes() != imports[p]:
                p.write_bytes(imports[p])


def with_dev_feature(godot, preset, out_exe, export_fn):
    """Exports with DEV_FEATURE added to the preset's custom features, then puts
    export_presets.cfg back byte for byte: the presets stay one list for both channels."""
    presets = ROOT / "client" / "export_presets.cfg"
    before = presets.read_bytes()
    text = before.decode("utf-8")
    line = re.compile(r'(\nname="%s"\r?\n(?:(?!\[preset).*\n)*?custom_features=)"([^"\r\n]*)"' % re.escape(preset))
    found = line.search(text)
    if not found:
        sys.exit(f"export preset {preset} has no custom_features line in {presets}")
    features = ",".join([f for f in found.group(2).split(",") if f] + [DEV_FEATURE])
    presets.write_text(text[:found.start()] + found.group(1) + f'"{features}"' + text[found.end():], encoding="utf-8", newline="")
    try:
        export_fn(godot, preset, out_exe)
    finally:
        presets.write_bytes(before)


def set_preset_option(text, preset, key, value, raw_value=False, add=False):
    """export_presets.cfg text with `key` in the options of the preset named `preset` set to `value`
    (a quoted string, or written as it is with raw_value, e.g. true). With add, a missing key is added
    at the end of that options section instead of raising."""
    lines = text.splitlines(keepends=True)
    nl = "\r\n" if "\r\n" in text else "\n"
    written = value if raw_value else '"%s"' % value.replace("\\", "/").replace('"', '\\"')
    section, number, found, last = None, None, False, None
    for i, raw in enumerate(lines):
        line = raw.rstrip("\r\n")
        if line.startswith("["):
            section = line
            continue
        if number is None and line == f'name="{preset}"' and re.fullmatch(r"\[preset\.\d+\]", section or ""):
            number = section[len("[preset."):-1]
        elif number is not None and section == f"[preset.{number}.options]":
            if line.startswith(key + "="):
                lines[i] = f"{key}={written}" + raw[len(line):]
                found = True
                break
            if line:
                last = i
    if number is None:
        raise ValueError(f"no export preset named {preset}")
    if not found:
        if not add or last is None:
            raise ValueError(f"export preset {preset} has no {key} line")
        if not lines[last].endswith(("\n", "\r")):
            lines[last] += nl
        lines.insert(last + 1, f"{key}={written}{nl}")
    return "".join(lines)


def with_windows_template(template, export_fn):
    """export_fn with the preset's custom_template/release set to `template` for that one export,
    export_presets.cfg put back byte for byte after (no build path committed)."""
    def run(godot, preset, out_exe):
        presets = ROOT / "client" / "export_presets.cfg"
        before = presets.read_bytes()
        presets.write_text(set_preset_option(before.decode("utf-8"), preset, "custom_template/release", template),
                           encoding="utf-8", newline="")
        try:
            export_fn(godot, preset, out_exe)
        finally:
            presets.write_bytes(before)
    return run


# Platforms whose driver's baker a Windows editor has (Godot's editor_node.cpp registers the Vulkan and
# D3D12 bakers on Windows; Metal's only in an Apple build).
BAKEABLE = ("windows", "windows-arm64", "linux", "linux-arm64")


def with_shader_baker(export_fn):
    """export_fn with the preset's shader_baker/enabled set to true for that one export (added if the
    preset has no such line), export_presets.cfg put back byte for byte after. export_fn is called
    with headless=False: the baker is off unless the editor runs a RenderingDevice renderer. A windowed
    editor also saves project.godot on its way (keys reordered, ones at Godot's default dropped), so
    that is put back byte for byte too."""
    def run(godot, preset, out_exe):
        presets = ROOT / "client" / "export_presets.cfg"
        project = ROOT / "client" / "project.godot"
        before, project_before = presets.read_bytes(), project.read_bytes()
        presets.write_text(set_preset_option(before.decode("utf-8"), preset, "shader_baker/enabled", "true",
                                             raw_value=True, add=True), encoding="utf-8", newline="")
        try:
            export_fn(godot, preset, out_exe, headless=False)
        finally:
            presets.write_bytes(before)
            project.write_bytes(project_before)
    return run


def channel_doc(text, channel):
    """A doc as the channel ships it: dev-build parts kept without their marks, or cut."""
    if channel == "dev":
        return DEV_INLINE.sub(r"\1", DEV_BLOCK.sub(r"\1", text))
    return DEV_INLINE.sub("", DEV_BLOCK.sub("", text))


PUBLIC_REPO = "https://github.com/Zenith-3D-Team/Zenith"
MD_LINK = re.compile(r"(\]\()([^)\s#]+)(#[^)\s]*)?(\))")


def missing_server_files(names=None, folder=None):
    """What the server scripts of a download call that isn't in it, as "run-server.ps1: core_split.ps1"."""
    names = SERVER_FILES if names is None else names
    folder = folder or ROOT / "server"
    missing = []
    for script in names:
        if not script.endswith((".ps1", ".psm1", ".sh")):
            continue
        code = "\n".join(line for line in (folder / script).read_text(encoding="utf-8").splitlines() if not line.lstrip().startswith("#"))
        called = set()
        for where, path in SCRIPT_PATH.findall(code):
            path = path.replace("\\", "/")
            if where.lower() == "repo":  # the download's own folder: only mod/ and server/ are there for a script
                if path.startswith("server/"):
                    called.add(path.removeprefix("server/"))
                elif path.split("/")[0] != "mod":
                    called.add("../" + path)
            elif path.endswith(SCRIPT_KINDS):
                called.add(path)
        # However it is called: any other file of server/ the code names.
        called |= {f.name for f in folder.iterdir()
                   if f.name.endswith(SCRIPT_KINDS) and re.search(r"(?<![\w.-])" + re.escape(f.name) + r"(?![\w-])", code)}
        missing += [f"{script}: {f}" for f in sorted(called) if f not in names]
    return missing


def zip_links(text, src):
    """A doc's relative links as they work in a download, where the docs lie flat: the file beside it when the
    download carries it (under the name it has there), else the page in the public repo."""
    names = dict(DOCS + DEV_DOCS)

    def link(m):
        target = m.group(2)
        if re.match(r"[A-Za-z][A-Za-z0-9+.-]*:|/", target):
            return m.group(0)
        path = posixpath.normpath(posixpath.join(posixpath.dirname(src), target))
        if path.startswith("..") or not (ROOT / path).exists():
            return m.group(0)
        kind = "tree" if (ROOT / path).is_dir() else "blob"
        return m.group(1) + names.get(path, f"{PUBLIC_REPO}/{kind}/main/{path}") + (m.group(3) or "") + m.group(4)
    return MD_LINK.sub(link, text)


def godot_log(name):
    """`--log-file` for a build's Godot run: its log in art-src/release-logs/ (git-ignored), not the
    project's user://logs/, where it would rotate the player's own logs away."""
    folder = ROOT.resolve() / "art-src" / "release-logs"  # absolute: a relative one is user://'s
    folder.mkdir(parents=True, exist_ok=True)
    return ["--log-file", str(folder / (re.sub(r"[^\w.-]+", "_", name) + ".godot.log"))]


def export(godot, preset, out_exe, headless=True):
    out_exe.parent.mkdir(parents=True, exist_ok=True)
    # headless=False (the shader baker): a real renderer, still muted
    mode = ["--headless"] if headless else ["--audio-driver", "Dummy"]
    cmd = [godot, *mode, "--path", str(ROOT / "client"), *godot_log("export " + preset), "--export-release", preset, str(out_exe)]
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0 or not out_exe.exists():
        log = (result.stdout + result.stderr)[-2000:]
        if "template" in log.lower():
            sys.exit(f"Godot's export templates are missing for {preset}: install them (Editor -> Manage "
                     f"Export Templates) and run this again.\n{log}")
        sys.exit(f"export of {preset} failed:\n{log}")


# Programs and scripts that must be executable once unpacked on Linux or macOS. A zip made on Windows
# carries no Unix permissions unless they are written into each entry.
EXECUTABLE = (".x86_64", ".arm64", ".sh", ".command")


# In-repo add-ons bundled directly from this repository ({id: {"path", "default_on"}}). Empty: every add-on,
# Tooltips included, has its own repo and is in BUNDLED. The mechanism stays for a new add-on born in this repo;
# tools/test_profile.py also reads entries here.
IN_REPO_ADDONS = {}

# Zenith's own add-ons, in every download unless --no-addons is passed: each a public GPL-3.0 repo in the
# Zenith-3D-Team organization, fetched from its pinned release tag; "on" is its first state in the download (Tooltips starts off).
# The add-on id is the repo's name in lower case without "Zenith-" (bundled_id). A new add-on version: release
# a tag in its repo, then bump the tag here (docs/ADDONS.md, "Zenith's own add-ons").
BUNDLED = [
    {"repo": "Zenith-3D-Team/Zenith-Cinematic-Shaders", "tag": "v0.6.3", "on": True},
    {"repo": "Zenith-3D-Team/Zenith-Immersive-Enemies", "tag": "v0.1.4", "on": True},
    {"repo": "Zenith-3D-Team/Zenith-Immersive-Weather", "tag": "v0.3.6", "on": True},
    {"repo": "Zenith-3D-Team/Zenith-Cinematic-Camera", "tag": "v0.3.4", "on": True},
    {"repo": "Zenith-3D-Team/Terrain-Elevation", "tag": "v0.1.14", "on": True},
    # Optional: off in the download until the player switches it on in Add-ons.
    {"repo": "Zenith-3D-Team/Zenith-Tooltips", "tag": "v0.1.0", "on": False},
]

# The organization's other add-on repos, known (tests and tools find their clones) but not in the downloads: players
# install them from their releases (the launcher's catalogue, launcher/hub/entries/addons/). Same entry shape as
# BUNDLED; `--addon <its clone>[:off]` bundles one locally.
OTHER_ADDONS = [
    {"repo": "Zenith-3D-Team/Zenith-Cozy-Shaders", "tag": "v0.8.1", "on": False},
    {"repo": "Zenith-3D-Team/Zenith-Grim-Industrial", "tag": "v0.2.0", "on": False},
    {"repo": "Zenith-3D-Team/Zenith-Cell-Shaded-Shaders", "tag": "v0.1.0", "on": False},
]


def bundled_id(repo):
    """The add-on id a repo holds: its name in lower case without a leading "Zenith-"."""
    name = repo.rsplit("/", 1)[-1].lower()
    return name[len("zenith-"):] if name.startswith("zenith-") else name


def _get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "zenith-package", "Accept": "application/vnd.github+json"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()


def zip_manifest(data):
    """An add-on zip's addon.json (at its root or one folder down), or None."""
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        names = [n for n in z.namelist() if n == "addon.json" or (n.count("/") == 1 and n.endswith("/addon.json"))]
        return json.loads(z.read(sorted(names, key=len)[0])) if names else None


def fetch_addon(repo, tag):
    """Fetch an add-on's zip from a pinned GitHub release tag (its first .zip asset, else tag archive)."""
    if not tag:
        sys.exit(f"{repo} has no pinned release tag in BUNDLED: set 'tag' in package.py or pass --no-addons / --addon <folder>")
    try:
        release = json.loads(_get(f"https://api.github.com/repos/{repo}/releases/tags/{tag}"))
        assets = [a for a in release.get("assets", []) if a["name"].endswith(".zip")]
        if assets:
            return _get(assets[0]["browser_download_url"]), f"github:{repo}@{tag}"
    except urllib.error.HTTPError:
        pass  # fall back to the pinned tag archive
    return _get(f"https://github.com/{repo}/archive/refs/tags/{tag}.zip"), f"github:{repo}@{tag}"


def folder_zip(folder):
    """A local add-on folder as zip bytes, its addon.json at the root."""
    folder = pathlib.Path(folder).resolve()
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
        for p in sorted(folder.rglob("*")):
            rel = p.relative_to(folder)
            if p.is_file() and not any(part.startswith(".") for part in rel.parts):
                z.write(p, rel.as_posix())
    return buf.getvalue()


def _safe_local_source(folder):
    """Repo-relative POSIX path when inside ROOT, else folder basename only (never leak user paths)."""
    resolved = pathlib.Path(folder).resolve()
    try:
        return f"local:{resolved.relative_to(ROOT).as_posix()}"
    except ValueError:
        return f"local:{resolved.name}"


def gather_addons(args):
    """List of dicts {filename, data, id, version, source, on} for the downloads, fetched once."""
    local_addons = []
    override_ids = set()
    for spec in getattr(args, "addon", ()):
        # Only a trailing :off or :on is the state: a Windows path has its own colon (C:\...).
        folder, state = spec, "on"
        if spec.endswith((":off", ":on")):
            folder, _, state = spec.rpartition(":")
        data = folder_zip(folder)
        m = zip_manifest(data)
        if not m:
            sys.exit(f"--addon {folder}: no addon.json in that folder")
        override_ids.add(m["id"])
        local_addons.append({
            "filename": f"{m['id']}_{m['version']}.zip",
            "data": data,
            "id": m["id"],
            "version": str(m["version"]),
            "source": _safe_local_source(folder),
            "on": state != "off",
        })

    out = []
    channel = getattr(args, "channel", "public")
    if not getattr(args, "no_addons", False):
        for entry in BUNDLED:
            repo = entry["repo"]
            tag = entry["tag"]
            on = entry["on"]
            hint_id = bundled_id(repo)
            if hint_id in override_ids:
                continue
            if not tag and channel == "dev":
                print(f"note: skipping untagged bundled add-on {repo} on dev channel (pass --addon <folder> to bundle locally)")
                continue
            data, where = fetch_addon(repo, tag)
            m = zip_manifest(data)
            if not m:
                sys.exit(f"{repo} ({where}) has no addon.json")
            if m["id"] in override_ids:
                continue
            print(f"add-on {m['id']} {m['version']} from {repo}, {where}, {'on' if on else 'off'}")
            out.append({
                "filename": f"{m['id']}_{m['version']}.zip",
                "data": data,
                "id": m["id"],
                "version": str(m["version"]),
                "source": where,
                "on": on,
            })
        for add_id, spec in IN_REPO_ADDONS.items():
            if add_id in override_ids:
                continue
            folder = ROOT / spec["path"]
            data = folder_zip(folder)
            m = zip_manifest(data)
            if not m:
                sys.exit(f"in-repo add-on {spec['path']}: no addon.json in that folder")
            if m["id"] in override_ids:
                continue
            on = bool(spec.get("default_on", False))
            where = _safe_local_source(folder)
            print(f"add-on {m['id']} {m['version']} from {where}, {'on' if on else 'off'}")
            out.append({
                "filename": f"{m['id']}_{m['version']}.zip",
                "data": data,
                "id": m["id"],
                "version": str(m["version"]),
                "source": where,
                "on": on,
            })

    for a in local_addons:
        out = [x for x in out if x["id"] != a["id"]]
        out.append(a)
    return out


def _test_profile():
    sys.path.insert(0, str(ROOT / "tools"))
    import test_profile  # noqa: E402  (standard library only; finds the add-on clones)
    return test_profile


def addons_plan(args):
    """The add-ons a build would carry, nothing downloaded: [{id, version, on, source, checked}], each BUNDLED entry's
    id and version read from its local clone at the pinned tag (`git show <tag>:addon.json`), checked False when
    no clone or tag is here (the id then the repo's name, the version unknown)."""
    tp = _test_profile()
    main = tp.main_checkout(ROOT)
    env, config = dict(os.environ), tp.load_config(main)
    plan, override_ids = [], set()
    for spec in getattr(args, "addon", ()):
        folder, state = spec, "on"
        if spec.endswith((":off", ":on")):
            folder, _, state = spec.rpartition(":")
        m = zip_manifest(folder_zip(folder))
        if not m:
            sys.exit(f"--addon {folder}: no addon.json in that folder")
        override_ids.add(m["id"])
        plan.append({"id": m["id"], "version": str(m["version"]), "on": state != "off",
                     "source": _safe_local_source(folder), "checked": True})
    bundled = [] if getattr(args, "no_addons", False) else BUNDLED
    out = []
    for entry in bundled:
        repo, tag = entry["repo"], entry["tag"]
        add_id, version, checked = bundled_id(repo), "?", False
        clone, _how = tp.outside_addon(add_id, repo, main, env, config)
        if clone is not None and tag:
            r = subprocess.run(["git", "-C", str(clone), "show", f"{tag}:addon.json"], capture_output=True, text=True,
                               encoding="utf-8", errors="replace")
            if r.returncode == 0:
                try:
                    m = json.loads(r.stdout)
                    add_id, version, checked = str(m["id"]), str(m["version"]), True
                except (ValueError, KeyError):
                    pass
        if add_id in override_ids:
            continue
        out.append({"id": add_id, "version": version, "on": bool(entry["on"]), "source": f"github:{repo}@{tag}",
                    "checked": checked})
    if not getattr(args, "no_addons", False):
        for add_id, spec in IN_REPO_ADDONS.items():
            if add_id in override_ids:
                continue
            folder = ROOT / spec["path"]
            version, checked = "?", False
            manifest_path = folder / "addon.json"
            if manifest_path.is_file():
                try:
                    m = json.loads(manifest_path.read_text(encoding="utf-8"))
                    add_id = str(m.get("id", add_id))
                    version = str(m.get("version", "?"))
                    checked = True
                except (OSError, ValueError):
                    pass
            if add_id in override_ids:
                continue
            out.append({"id": add_id, "version": version, "on": bool(spec.get("default_on", False)),
                        "source": _safe_local_source(folder), "checked": checked})
    return out + plan


# A --models folder's subfolders that go into Zenith.zip besides its top: items/ (a pack's item models) and
# character/ (Vasillo's engineer: character.glb, its pickaxe and pistol, the colour masks; character_gltf.gd).
BUNDLED_SUBFOLDERS = ("items", "character")

# Files a modeller's folder can hold for a model: the models themselves, and what a .gltf points at.
MODEL_FILES = (".glb", ".gltf", ".bin", ".png", ".jpg", ".jpeg", ".webp", ".ktx2")


def bundled_models(folder):
    """The model files in a --models folder, sorted, as (file, its name in the zip): the folder's top
    level, then its items/ folder (a pack's item models, which Zenith finds only there) as items/<name>."""
    folder = pathlib.Path(folder)
    if not folder.is_dir():
        sys.exit(f"--models {folder}: no such folder")

    def model_files(where):
        return sorted(p for p in where.iterdir()
                      if p.is_file() and not p.name.startswith(".") and p.suffix.lower() in MODEL_FILES)

    files = model_files(folder)
    for sub in BUNDLED_SUBFOLDERS:
        if (folder / sub).is_dir():
            files += model_files(folder / sub)
    if not any(p.suffix.lower() in (".glb", ".gltf") for p in files):
        sys.exit(f"--models {folder}: no .glb or .gltf files in it")
    return [(p, p.relative_to(folder).as_posix()) for p in files]


PACK_TEXTURES = ("webp", "png")


def default_zip(models, out, pack_textures="png"):
    """models/Zenith.zip from a modeller's model files (bundled_models): them at its top (items/ for a pack's items), with
    DEFAULT_PACK as its pack.json, DEFAULT_README and Zenith's gear as the pack's picture. The models
    are stored, not deflated: .glb files hardly shrink, and Zenith unpacks the zip once (model_packs.gd) faster so.
    pack_textures "webp": each .glb's pictures as WebP (tools/models/compress_pack.py); "png": as they are."""
    out = pathlib.Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    if pack_textures not in PACK_TEXTURES:
        raise ValueError(f"pack_textures {pack_textures!r}: one of {', '.join(PACK_TEXTURES)}")
    files = None
    if pack_textures == "webp" and models:
        sys.path.insert(0, str(ROOT / "tools" / "models"))
        import compress_pack  # noqa: E402 - Pillow, only when asked for
        files = compress_pack.compress_files(models)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_STORED) as z:
        z.writestr("pack.json", json.dumps(DEFAULT_PACK, indent=1, ensure_ascii=False) + "\n")
        z.writestr("README.txt", DEFAULT_README)
        z.write(DEFAULT_ICON, DEFAULT_PACK["icon_image"])
        if files is None:
            for p, name in models:
                z.write(p, name)
        else:
            for name, data in files:
                z.writestr(name, data)
    return sum(1 for p, _ in models if p.suffix.lower() in (".glb", ".gltf"))


def extra_pack_zip(folder, out):
    """models/<name>.zip from a model pack folder as it is (pack.json, models, items/, icons/, tiles/ ...), deflated
    (a pack's PNG tiles and icons shrink; Zenith unpacks a pack zip once, model_packs.gd). Returns the file count."""
    folder = pathlib.Path(folder)
    if not (folder / "pack.json").is_file():
        sys.exit(f"--extra-pack {folder}: no pack.json in it")
    files = sorted(p for p in folder.rglob("*") if p.is_file() and not p.name.startswith(".")
                   and "__pycache__" not in p.parts and p.suffix.lower() not in (".import", ".tmp", ".blend1"))
    out = pathlib.Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for p in files:
            z.write(p, p.relative_to(folder).as_posix())
    return len(files)


def template_label(template):
    """BUILD.json's "template": "official", or "our build: <its BUILD.txt's first line>" (beside the exe,
    tools/godot/build_template.ps1 writes it), or "our build: <exe name>" without one."""
    if not template:
        return "official"
    build_txt = pathlib.Path(template).parent / "BUILD.txt"
    first = ""
    if build_txt.is_file():
        lines = build_txt.read_text(encoding="utf-8-sig", errors="replace").splitlines()
        first = lines[0].strip() if lines else ""
    return "our build: " + (first or pathlib.Path(template).name)


def vendor_label(vendor_runtimes, ship_nvidia=False):
    """BUILD.json's "vendor": none, amd, or amd+nvidia (NVIDIA's are only with --ship-nvidia)."""
    parts = (["amd"] if vendor_runtimes else []) + (["nvidia"] if ship_nvidia else [])
    return "+".join(parts) or "none"


def native_library_problem(path, archs):
    """Why a native library can't ship (missing, unreadable, an architecture or belt_sim_library_init
    missing, a Linux one that can be unloaded, one not built from these sources), or "" when it can."""
    path = pathlib.Path(path)
    if not path.is_file():
        return f"no {path.name} in client/native/bin"
    try:
        infos = native_check.read(path)
    except (ValueError, IndexError, native_check.struct.error) as exc:
        return f"{path.name} is not a library ({exc})"
    have = [i["arch"] for i in infos]
    if sorted(have) != sorted(archs):
        return f"{path.name} holds {', '.join(have)}, not {', '.join(archs)}"
    return next((f"{path.name} {why}" for why in (native_check.problem(i, sources=NATIVE_SOURCES) for i in infos) if why), "")


def require_native(platform, bin_dir=None):
    """Stop the build when the platform's native library is missing or wrong (--allow-missing-native skips this)."""
    bin_dir = pathlib.Path(bin_dir) if bin_dir else NATIVE_BIN
    problem = native_library_problem(bin_dir / NATIVE_LIBS[platform][0], NATIVE_LIBS[platform][1])
    if problem:
        raise SystemExit(f"{platform}: {problem}. Build it (Windows x86_64: client/native/belt_sim/build.bat; the others: "
                         "client/native/belt_sim/build_cross.py) or pass --allow-missing-native to package it without "
                         "(belt_sim.gd and the GDScript twins only)")


def copy_native_libraries(folder, bin_dir=None, platform="windows", allow_missing=False):
    """belt_sim's .gdextension + its platform's library beside the program (NATIVE_DEST), and on Windows
    x86_64 the upscalers' .gdextension + DLL when that DLL is there. A missing or wrong belt_sim library
    stops the build unless allow_missing (--allow-missing-native: belt_sim.gd only, as before).
    Returns {"belt_sim": bool, "upscalers": bool} and prints a line for each."""
    bin_dir = pathlib.Path(bin_dir) if bin_dir else NATIVE_BIN
    dest = pathlib.Path(folder) / NATIVE_DEST.get(platform, "")
    name, archs = NATIVE_LIBS[platform]
    problem = native_library_problem(bin_dir / name, archs)
    if problem and not allow_missing:
        require_native(platform, bin_dir)
    got = {"belt_sim": not problem, "upscalers": False}
    if got["belt_sim"]:
        dest.mkdir(parents=True, exist_ok=True)
        shutil.copy2(NATIVE_CONFIG, dest / NATIVE_CONFIG.name)
        shutil.copy2(bin_dir / name, dest / name)
    if platform == "windows":
        got["upscalers"] = (bin_dir / UPSCALERS_DLL).exists()
        if got["upscalers"]:
            shutil.copy2(UPSCALERS_CONFIG, dest / UPSCALERS_CONFIG.name)
            shutil.copy2(bin_dir / UPSCALERS_DLL, dest / UPSCALERS_DLL)
    print(f"  native library: {'in the download' if got['belt_sim'] else 'not in it'}"
          f"{'' if got['belt_sim'] else ' (' + problem + ', --allow-missing-native: belt_sim.gd only)'}")
    if platform == "windows":
        print(f"  upscalers library: {'in the download' if got['upscalers'] else 'not in it'}"
              f"{'' if got['upscalers'] else ' (no ' + UPSCALERS_DLL + ' in client/native/bin: AMD FSR 3.1/4.1 and DLSS greyed out)'}")
    return got


def require_upscalers(windows_template, vendor_runtimes, bin_dir=None):
    """Stop when a build meant for the vendor upscalers (--windows-template, --vendor-runtimes) has no upscalers DLL."""
    bin_dir = pathlib.Path(bin_dir) if bin_dir else NATIVE_BIN
    asked = [f for f, v in (("--windows-template", windows_template), ("--vendor-runtimes", vendor_runtimes)) if v]
    if asked and not (bin_dir / UPSCALERS_DLL).is_file():
        raise SystemExit(f"{' and '.join(asked)} need the upscalers library, but client/native/bin has no {UPSCALERS_DLL}: "
                         "build it with client/native/upscalers/build.bat (or copy the main checkout's)")


def build_manifest(version, channel, addons, template="official", vendor="none", shaders="runtime"):
    """Return the BUILD.json payload recording Zenith version, channel, Godot template, vendor runtimes,
    shaders ("baked" by the export's shader baker, or "runtime"), and bundled add-ons."""
    return {
        "version": version,
        "channel": channel,
        "template": template,
        "vendor": vendor,
        "shaders": shaders,
        "addons": [
            {
                "id": a["id"],
                "version": a["version"],
                "source": a["source"],
                "on": a["on"],
            }
            for a in addons
        ],
    }


def validate_versions(version, project_path=None, presets_path=None):
    """Verify project.godot config/version and export_presets.cfg version strings match info.json."""
    project_path = pathlib.Path(project_path) if project_path else ROOT / "client" / "project.godot"
    presets_path = pathlib.Path(presets_path) if presets_path else ROOT / "client" / "export_presets.cfg"
    shown = re.search(r'^config/version="([^"]*)"', project_path.read_text(encoding="utf-8"), re.M)
    if not shown or shown.group(1) != version:
        raise ValueError(
            f"{project_path} config/version ({shown.group(1) if shown else 'missing'}) "
            f"doesn't match the mod's info.json ({version}): set both to the release's version"
        )
    presets_txt = presets_path.read_text(encoding="utf-8")
    for m in re.finditer(r'^(application/(?:short_)?version)="([^"]*)"', presets_txt, re.M):
        if m.group(2) != version:
            raise ValueError(
                f"{presets_path} {m.group(1)} ({m.group(2)}) "
                f"doesn't match the mod's info.json ({version}): set all preset versions to {version}"
            )


NVIDIA_FILES = leak_scan.VENDOR_NVIDIA_FILES
NVIDIA_MANIFEST = "zenith-sl-manifest.txt"


def copy_nvidia_runtimes(src, folder):
    """Copy <src>/streamline-interposer/ (Zenith's sl.interposer.dll, its manifest and licence texts) to
    <folder>/vendor/nvidia/, all or an error, the DLL's SHA-256 matching the manifest. Never a file of NVIDIA's own."""
    built = pathlib.Path(src) / "streamline-interposer"
    missing = [n for n in NVIDIA_FILES if not (built / n).is_file()]
    if missing:
        raise SystemExit(f"--ship-nvidia: {built} lacks {', '.join(missing)} (tools/dlss/build_streamline.ps1)")
    pins = {}
    for line in (built / NVIDIA_MANIFEST).read_text(encoding="utf-8-sig", errors="replace").splitlines():
        parts = line.split()
        if len(parts) == 2 and not line.lstrip().startswith("#"):
            pins[parts[1]] = parts[0].lower()
    for n in NVIDIA_FILES:
        if not n.endswith(".dll"):  # the manifest and the licence texts
            continue
        got = hashlib.sha256((built / n).read_bytes()).hexdigest()
        if pins.get(n) != got:
            raise SystemExit(f"--ship-nvidia: {n}'s SHA-256 doesn't match {NVIDIA_MANIFEST} (rebuild with tools/dlss/build_streamline.ps1)")
    (folder / "vendor" / "nvidia").mkdir(parents=True)
    for n in NVIDIA_FILES:
        shutil.copy2(built / n, folder / "vendor" / "nvidia" / n)
    print(f"  vendor/nvidia: {', '.join(NVIDIA_FILES)} (Zenith's Streamline interposer; none of NVIDIA's own files)")


def copy_vendor_runtimes(src, folder):
    """Copy <src>/amd/ (AMD's two signed DLLs and license.md) to <folder>/vendor/amd/. All three or an error."""
    amd = pathlib.Path(src) / "amd"
    names = list(fetch_vendor_runtimes.AMD_DLLS) + [fetch_vendor_runtimes.AMD_LICENSE]
    missing = [n for n in names if not (amd / n).is_file()]
    if missing:
        raise SystemExit(f"--vendor-runtimes: {amd} lacks {', '.join(missing)} "
                         "(python tools/release/fetch_vendor_runtimes.py)")
    (folder / "vendor" / "amd").mkdir(parents=True)
    for n in names:
        shutil.copy2(amd / n, folder / "vendor" / "amd" / n)
    print(f"  vendor/amd: {', '.join(names)}")


def v1_launcher(platform, exe):
    """The belt v1 launch file for `platform`: (its name in the folder, its bytes). Beside the program (beside
    Zenith.app on macOS); it starts the program with `-- ` V1_ARGS (belt v1, the 0.3.3 bridge optimizations off) and
    passes on any arguments it is given. Windows: a .cmd (CRLF) that `start`s the program, so no console window stays
    open. Linux: a .sh, macOS: a .command (double-clickable in Finder) that `open`s Zenith.app; both LF and made
    executable in the zip (EXECUTABLE)."""
    if platform.startswith("windows"):
        text = ("@echo off\n"
                "rem Starts Zenith with the belt v1 engine (--belt-engine=v1) and the 0.3.3 bridge optimizations\n"
                "rem off for this run only (--bridge-bs, --bridge-perf, --bridge-session, --dh-narrow-inval);\n"
                "rem extra arguments are passed on.\n"
                f'start "" "%~dp0{exe}" -- {V1_ARGS_TEXT} %*\n')
        return V1_LAUNCHER + ".cmd", text.replace("\n", "\r\n").encode("ascii")
    if platform == "macos":
        text = ("#!/bin/sh\n"
                "# Starts Zenith with the belt v1 engine (--belt-engine=v1) and the 0.3.3 bridge optimizations\n"
                "# off for this run only (--bridge-bs, --bridge-perf, --bridge-session, --dh-narrow-inval);\n"
                "# extra arguments are passed on.\n"
                f'exec open "$(dirname "$0")/Zenith.app" --args -- {V1_ARGS_TEXT} "$@"\n')
        return V1_LAUNCHER + ".command", text.encode("ascii")
    text = ("#!/bin/sh\n"
            "# Starts Zenith with the belt v1 engine (--belt-engine=v1) and the 0.3.3 bridge optimizations\n"
            "# off for this run only (--bridge-bs, --bridge-perf, --bridge-session, --dh-narrow-inval);\n"
            "# extra arguments are passed on.\n"
            f'exec "$(dirname "$0")/{exe}" -- {V1_ARGS_TEXT} "$@"\n')
    return V1_LAUNCHER + ".sh", text.encode("ascii")


def dlss_problems(z):
    """What stops NVIDIA DLSS in a finished Windows x86_64 zip once the player adds NVIDIA's files: Zenith's own part not
    complete in vendor/nvidia/, its DLL not matching the manifest beside it, or a file of NVIDIA's own in it."""
    names = {i.filename.split("/", 1)[-1]: i for i in z.infolist()}
    found = [f"{n} must not be shipped" for n in names
             if "nvngx" in n.lower() or n.lower().endswith(("sl.common.dll", "sl.dlss.dll"))]
    missing = [n for n in NVIDIA_FILES if "vendor/nvidia/" + n not in names]
    if missing:
        return found + [f"vendor/nvidia/ lacks {', '.join(missing)}"]
    text = z.read(names["vendor/nvidia/" + NVIDIA_MANIFEST]).decode("utf-8-sig", "replace")
    pins = {p[1]: p[0].lower() for p in map(str.split, text.splitlines()) if len(p) == 2 and not p[0].startswith("#")}
    return found + [f"vendor/nvidia/{n} doesn't match {NVIDIA_MANIFEST}" for n in NVIDIA_FILES if n.endswith(".dll")
                    and pins.get(n) != hashlib.sha256(z.read(names["vendor/nvidia/" + n])).hexdigest()]


def package(godot, platform, version, addons=(), channel="public", models=(), windows_template=None,
            vendor_runtimes=None, ship_nvidia=False, shader_baker=False, extra_packs=(),
            pack_textures="webp", allow_missing_native=False):
    preset, exe = PRESETS[platform]
    # Before the export: a missing library stops here, not after minutes of exporting.
    if not allow_missing_native:
        require_native(platform)
    dev = channel == "dev"
    folder = ROOT / "dist" / f"Zenith-{version}{'-dev' if dev else ''}-{platform}{'-unsupported' if platform in UNSUPPORTED else ''}"
    if folder.exists():
        shutil.rmtree(folder)
    export_fn = export_with_etc2 if platform == "macos" else export
    if windows_template and platform == "windows":
        export_fn = with_windows_template(windows_template, export_fn)
        print(f"  Godot template: self-built ({pathlib.Path(windows_template).name})")
    baked = bool(shader_baker and platform in BAKEABLE)
    if shader_baker and not baked:
        print(f"  shader baker: not for {platform} from this editor (no baker for its driver), shaders compile at run time")
    if baked:
        export_fn = with_shader_baker(export_fn)
        print("  shader baker: on (an editor window opens for the export)")
    if dev:
        with_dev_feature(godot, preset, folder / exe, export_fn)
    else:
        export_fn(godot, preset, folder / exe)
    copy_native_libraries(folder, platform=platform, allow_missing=allow_missing_native)
    if platform == "windows":
        if vendor_runtimes:
            copy_vendor_runtimes(vendor_runtimes, folder)
        if vendor_runtimes and ship_nvidia:
            copy_nvidia_runtimes(vendor_runtimes, folder)
    shutil.copytree(MOD, folder / "mod" / "factorio-3d-bridge",
                    ignore=shutil.ignore_patterns("__pycache__", ".DS_Store", "Thumbs.db"))
    (folder / "server").mkdir()
    if missing_server_files():
        sys.exit("server/ scripts call files that SERVER_FILES leaves out: " + ", ".join(missing_server_files()))
    for name in SERVER_FILES:
        shutil.copy2(ROOT / "server" / name, folder / "server" / name)
    for src, dst in DOCS + (DEV_DOCS if dev else []):
        if src.endswith(".md"):
            text = (ROOT / src).read_bytes().decode("utf-8")  # its own line endings kept
            (folder / dst).write_text(zip_links(channel_doc(text, channel), src), encoding="utf-8", newline="")
        else:
            shutil.copy2(ROOT / src, folder / dst)
    shown = "Zenith.app" if platform == "macos" else exe
    launcher, launcher_bytes = v1_launcher(platform, exe)
    (folder / launcher).write_bytes(launcher_bytes)
    start = (START_HERE.format(version=version, exe=shown)
             + START_HERE_V1.format(launcher=launcher, exe=shown,
                                    extra=START_HERE_V1_MAC.format(launcher=launcher) if platform == "macos" else "")
             + (START_HERE_DEV if dev else ""))
    (folder / "START HERE.txt").write_text(start, encoding="utf-8")
    if platform in UNSUPPORTED:
        what, body = UNSUPPORTED[platform]
        (folder / "UNSUPPORTED.txt").write_text(UNSUPPORTED_HEAD.format(version=version, what=what) + body, encoding="utf-8")
    (folder / "models").mkdir()
    count = default_zip(models, folder / "models" / BUNDLED_ZIP, pack_textures) if models else 0
    if count:
        print(f"  {count} model(s) in models/{BUNDLED_ZIP}")
    for pack in extra_packs:
        name = pathlib.Path(pack).name + ".zip"
        n = extra_pack_zip(pack, folder / "models" / name)
        print(f"  extra pack models/{name}: {n} file(s), off until its look")
    (folder / "models" / "README.txt").write_text(MODELS_README + (MODELS_BUNDLED.format(count=count) if count else ""),
                                                  encoding="utf-8")
    (folder / "addons").mkdir()
    (folder / "addons" / "README.txt").write_text(ADDONS_README, encoding="utf-8")
    for a in addons:
        (folder / "addons" / a["filename"]).write_bytes(a["data"])
        print(f"  bundled add-on {a['filename']}")
    if addons:
        (folder / "addons" / "bundled.json").write_text(json.dumps({a["id"]: a["on"] for a in addons}, indent=1), encoding="utf-8")
    windows = platform == "windows"
    manifest = build_manifest(version, channel, addons, template_label(windows_template if windows else None),
                              vendor_label(vendor_runtimes if windows else None,
                                           bool(windows and vendor_runtimes and ship_nvidia)),
                              "baked" if baked else "runtime")
    (folder / "BUILD.json").write_text(json.dumps(manifest, indent=1) + "\n", encoding="utf-8")
    out = folder.parent / f"{folder.name}.zip"
    app_zip = folder / exe if platform == "macos" else None
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for p in sorted(folder.rglob("*")):
            if not p.is_file() or p == app_zip:
                continue
            info = zipfile.ZipInfo.from_file(p, f"{folder.name}/{p.relative_to(folder).as_posix()}")
            info.compress_type = zipfile.ZIP_DEFLATED
            # Built on Windows a file says "everybody may write"; as Unix, unzip on Linux and macOS applies what is said here.
            info.external_attr = (0o100755 if p.name.endswith(EXECUTABLE) else 0o100644) << 16
            info.create_system = 3
            z.writestr(info, p.read_bytes())
        if app_zip:
            # Godot's own zip of Zenith.app, entry by entry with its permissions and links.
            with zipfile.ZipFile(app_zip) as app:
                for info in app.infolist():
                    data = app.read(info)
                    info.filename = f"{folder.name}/{info.filename}"
                    z.writestr(info, data)
    with zipfile.ZipFile(out) as zf:
        # (The scan's yes is this run's own --ship-nvidia, never the zip's BUILD.json alone.)
        problems = leak_scan.vendor_problems(out.name, [i.filename for i in zf.infolist()],
                                             bool(ship_nvidia) and leak_scan.zip_ships_nvidia(zf))
        if windows and vendor_runtimes and (ship_nvidia or not dev):
            problems += dlss_problems(zf)
    if problems:
        out.unlink()
        raise SystemExit("vendor files wrong, zip removed: " + "; ".join(problems))
    print(f"wrote {out} ({out.stat().st_size // (1024 * 1024)} MB)")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--godot", default=default_godot(),
                        help="the Godot 4.8 editor to export with (default: $GODOT, else our 4.8 build in "
                             "art-src/godot-build/out/4.8-clang/)")
    parser.add_argument("--platform", choices=list(PRESETS) + ["supported", "unsupported", "all"], default="windows")
    parser.add_argument("--channel", choices=CHANNELS, default="public",
                        help="public (the release; no testing tools) or dev (the performance test and debug menu)")
    parser.add_argument("--addon", action="append", default=[], help="a local add-on folder to bundle, :off for off (repeatable)")
    parser.add_argument("--no-addons", action="store_true", help="bundle no add-ons")
    parser.add_argument("--addons-dry-run", action="store_true",
                        help="print the add-ons a build would carry (ids and versions from the local clones at the "
                             "pinned tags, nothing downloaded) and build nothing")
    parser.add_argument("--models", help="a folder of a modeller's models to put in the download's models/" + BUNDLED_ZIP)
    parser.add_argument("--extra-pack", action="append", default=[], metavar="FOLDER",
                        help="another model pack folder (with its pack.json) to zip as it is into the download's "
                             "models/<folder name>.zip (repeatable)")
    parser.add_argument("--zenith-zip", "--default-zip", dest="zenith_zip", metavar="OUT",
                        help="with --models: write that " + BUNDLED_ZIP + " to OUT and nothing else (--default-zip: its old name)")
    parser.add_argument("--pack-textures", choices=PACK_TEXTURES, default="webp",
                        help="the " + BUNDLED_ZIP + "'s .glb pictures: webp (default; colour lossy at 90, data "
                             "lossless, about a quarter of the size) or png (the modeller's files as they are)")
    parser.add_argument("--windows-template", metavar="EXE",
                        help="a self-built Godot Windows release template (tools/godot/build_template.ps1) "
                             "for the Windows export, instead of the official one")
    parser.add_argument("--vendor-runtimes", default="none", metavar="DIR|none",
                        help="a folder holding amd/ (tools/release/fetch_vendor_runtimes.py) to put in the Windows "
                             "x86_64 download's vendor/amd/; none (default): no vendor files")
    parser.add_argument("--ship-nvidia", action="store_true",
                        help="with --vendor-runtimes: also put Zenith's Streamline interposer (<dir>/streamline-interposer/) in the "
                             "Windows x86_64 download's vendor/nvidia/ (never nvngx_dlss.dll); default off")
    parser.add_argument("--allow-missing-native", action="store_true",
                        help="package a platform whose native library (client/native/bin) is missing or wrong without "
                             "it, as before (belt_sim.gd only); default: such a platform stops the build")
    parser.add_argument("--shader-baker", action="store_true",
                        help="bake shaders into the pck at export (Godot's shader baker; Windows and Linux; opens "
                             "an editor window for the export); default off")
    args = parser.parse_args()
    if args.addons_dry_run:
        for a in addons_plan(args):
            print(f"{a['id']} {a['version']} {'on' if a['on'] else 'off'} from {a['source']}"
                  + ("" if a["checked"] else " (no local clone at that tag: not checked)"))
        return
    vendor = None
    if args.vendor_runtimes.lower() != "none":
        vendor = pathlib.Path(args.vendor_runtimes).resolve()
        if not vendor.is_dir():
            sys.exit(f"--vendor-runtimes: no such folder {vendor}")
    template = None
    if args.windows_template:
        template = pathlib.Path(args.windows_template).resolve()
        if not template.is_file():
            sys.exit(f"--windows-template: no such file {template}")
        template = str(template)
    try:
        require_upscalers(template, vendor)
    except SystemExit as exc:
        sys.exit(str(exc))
    if args.ship_nvidia and not vendor:
        sys.exit("--ship-nvidia needs --vendor-runtimes <dir> (its streamline-interposer/ folder)")
    if vendor and args.channel == "public" and not args.ship_nvidia:
        sys.exit("a public download with vendor files needs --ship-nvidia: without Zenith's Streamline build players can't add DLSS")
    if args.zenith_zip:
        if not args.models:
            sys.exit("--zenith-zip needs --models <folder>")
        count = default_zip(bundled_models(args.models), args.zenith_zip, args.pack_textures)
        print(f"wrote {args.zenith_zip}: {count} model(s), pack.json, README.txt and zenith.png")
        return
    version = json.loads((MOD / "info.json").read_text())["version"]
    try:
        validate_versions(version)
    except ValueError as exc:
        sys.exit(str(exc))
    groups = {"all": list(PRESETS), "supported": SUPPORTED, "unsupported": list(UNSUPPORTED)}
    platforms = groups.get(args.platform, [args.platform])
    if not args.allow_missing_native:  # before anything is zipped: no library that wasn't built from these sources ships
        for platform in platforms:
            require_native(platform)
    models = bundled_models(args.models) if args.models else []
    addons = gather_addons(args)
    require_godot_48(args.godot, platforms, template)
    for platform in platforms:
        package(args.godot, platform, version, addons, args.channel, models, template,
                vendor if platform == "windows" else None, args.ship_nvidia, args.shader_baker, args.extra_pack,
                args.pack_textures, args.allow_missing_native)


if __name__ == "__main__":
    main()
