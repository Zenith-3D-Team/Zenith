# NVIDIA DLSS: Zenith's own build of Streamline's open part

Zenith draws NVIDIA DLSS Super Resolution through NVIDIA Streamline (MIT source, github.com/NVIDIA-RTX/Streamline,
v2.14.16). Four DLLs work together, and Zenith ships only the first:

| File | Whose | What is in it |
| --- | --- | --- |
| `sl.interposer.dll` | Zenith's build | Streamline's open part, from the MIT source here, **without its updater** and without NVAPI |
| `sl.common.dll`, `sl.dlss.dll` | NVIDIA's own, signed; the player adds them | Streamline's other parts; `sl.common.dll` holds NVIDIA's closed NGX library |
| `nvngx_dlss.dll` | NVIDIA's own, signed; the player adds it | DLSS itself, closed |

NVIDIA's own `sl.interposer.dll` starts NVIDIA's updater (`nvngx_update.exe -api update`) at every `slInit` on a PC with an
NVIDIA card, whatever the OTA flags say (`pluginManager.cpp` `loadPlugins()`), so Zenith builds that one itself. The other
two never start it by themselves: `sl.common.dll`'s own update call runs only with `eAllowOTA`, which Zenith never sets.

Nothing here is committed but our scripts, patches, the notices and this file. The built `sl.interposer.dll` has nothing of
NVIDIA's closed code in it; the build proves that every time (step 5 below) and writes what was linked to `LINKED.txt`.

## Finding: NVIDIA's driver starts its own updater anyway

Our interposer does what it should: Streamline starts nothing and loads nothing downloaded (`sl_init_probe.ps1`, below).
But on an RTX 5080 with NVIDIA driver 32.0.16.2101, as soon as Streamline's DLSS plugin starts, Streamline asks NGX
for DLSS's requirements (`NVSDK_NGX_D3D12_GetFeatureRequirements`, NVIDIA's closed NGX library linked into
`sl.common.dll`), which loads the driver's NGX runtime, and **the driver's runtime starts
`nvngx_update.exe -api update -cmsid <n> -feature dlss|dlssd|dlssg -bootstrap -gpuarch 352`** (from the driver's
DriverStore folder) about 15 times, with our process as the parent; one run caught one of them connected to port 443
of an outside address. With the DLSS plugin refused, nothing starts. The command line is the driver's, not
Streamline's (Streamline's own was `-feature sl_sdk_2 -type zip`), there is no such string in our DLLs or the NGX
library, and NGX's published headers have no switch to turn it off. Any DLSS through NGX (Streamline or raw NGX)
has to initialise NGX, so this can't be patched out here.

**The owner's decision (`alt/dlss-s7c`): ask the player first.** DLSS is off until the player says yes to a prompt
that names NVIDIA's updater (Settings > Graphics > Upscaling; `[graphics] dlss_consent`, Withdraw under Upscaling,
`--dlss-consent=yes|no` for one run). Before that Zenith loads none of these DLLs and asks NGX nothing: only the
files' presence is checked. `consent_proof.ps1 -Godot <our godot.exe>` proves it headless: a Zenith start with
`--upscaler=dlss` and no OK has no `sl.*.dll` / `nvngx*.dll` loaded and starts no `nvngx_update.exe`; the same start
with `--dlss-consent=yes` loads `sl.interposer.dll` (results in `art-src/dlss-consent-proof/result.json`). Zenith never
blocks, renames or patches NVIDIA's updater or driver.

## Build

```powershell
powershell -ExecutionPolicy Bypass -File tools\dlss\build_streamline.ps1            # -Jobs 4, -OutDir <dir>
```

1. Clones Streamline at tag `v2.14.16`, checks the commit (`625db07d4bca5abc67d781c42af7e7fb0761f1b6`), into the main
   checkout's git-ignored `art-src/streamline-interposer-build/src`. Its Git LFS files (NVIDIA's closed libraries) are not
   fetched, and any `*.lib` under `external/` is deleted.
2. Applies `patches/*.patch` in order:
   - `0001-no-ota-no-updater.patch`: `loadPlugins()` no longer calls `readServerManifest()` / `checkForOTA()` (the
     update check that starts `nvngx_update.exe`); the block that loads downloaded (OTA) plugins is compiled out
     (also the driver's "OTA override" key path); `OTA::invokeNGXUpdater()` never starts a process. (It also changes
     `sl.common`'s source, which isn't built here.) The script then greps the source to check no such call is left.
   - `0002-interposer-without-nvapi.patch`: the three functions that asked NVAPI answer "off" / 0 (only the removed update
     check used them), and `nvapi64.lib` is no longer linked.
   - `0003-build-paths-with-spaces.patch`: quotes the paths in `premake.lua`'s custom build steps (build only).
   Streamline's own check of NVIDIA's signatures (`security::loadLibrary`) stays as it is: the interposer refuses a
   `sl.common.dll` or `sl.dlss.dll` NVIDIA didn't sign.
3. Fetches the two build tools it needs with Streamline's own packman, at the versions pinned in its `project.xml`:
   premake `5.0.0-beta1+nv1` and the Vulkan SDK `1.3.231.1-ext` (headers). Packman itself comes from NVIDIA's bootstrap
   host. The cache stays in the build folder; `PM_PACKAGES_ROOT` is set for the run only, so packman doesn't `setx` it.
4. Generates the Visual Studio solution and builds `sl.interposer` in Streamline's Production configuration with the
   installed MSVC (toolset v145 on VS 2026, v143 on VS 2022), at below-normal priority, keeping `-MinFreeGB` (8) of RAM
   free and stopping its own build if free RAM falls under `-AbortFreeGB` (3).
5. Proves what is in it, or stops: the link command and the linker's map may name only Windows' and MSVC's libraries, and
   the DLL may not hold an NGX or NVAPI name.
6. Copies `sl.interposer.dll` to `art-src/vendor-runtimes/streamline-interposer/` with `zenith-sl-manifest.txt` (its
   SHA-256), `license.txt` (Streamline's MIT), `THIRD-PARTY-NOTICES.txt`, `LINKED.txt` and `BUILD.txt`. The packager ships
   the first four (`--ship-nvidia`).

The DLL needs the Microsoft Visual C++ 2015-2022 runtime (`MSVCP140.dll`, `VCRUNTIME140*.dll`), as most games do.

Packman makes two directory junctions in the source folder (`external\vulkan`, `tools\premake5`) into `packman-repo`. To delete the build folder, remove those as links first
(`cmd /c rmdir <link>` without `/s`, or `tools/safe_delete.py`), never `Remove-Item -Recurse` on the folder.

## Install (for a test, or a player)

Into Zenith's `vendor\nvidia\` beside the program (or the folder `--vendor-dir=<dir>` names, `<dir>\nvidia`; a project
run also looks in the main checkout's `art-src\vendor-runtimes\nvidia`):

| File | From |
| --- | --- |
| `sl.interposer.dll`, `zenith-sl-manifest.txt` | this build (`art-src\vendor-runtimes\streamline-interposer\`) |
| `sl.common.dll`, `sl.dlss.dll`, `nvngx_dlss.dll` | NVIDIA: github.com/NVIDIA-RTX/Streamline, release **v2.14.16**, `streamline-sdk-v2.14.16.zip` (276,016,170 bytes), folder `bin/x64` |

Zenith checks `sl.interposer.dll` against the manifest, NVIDIA's signature on the other three (Windows' Authenticode check,
no network) and that the two `sl.*` are version 2.14.16, the release our interposer is built from. Only then it loads
`sl.interposer.dll`. A file that is missing or doesn't fit is named in Settings (hold the mouse over the grey entry). `slInit` gets `eUseManualHooking | eDisableCLStateTracking` only (never `eAllowOTA` or
`eLoadDownloadedPlugins`), engine type custom with Zenith's own project id, no NVIDIA application id, no log file.

## Test

- `sl_init_probe.ps1 -Nvidia <folder with NVIDIA's two files>` (headless): they load with our interposer, an unsigned file in
  their place is refused, and Streamline starts no updater. The driver's own starts are counted apart; `-Before <dir>`
  runs an earlier build beside it.
- `tools/godot/dlss_window_test.ps1 -NvidiaSl <the same folder>` (an RTX card and a window; see its header): DLSS at DLAA,
  Quality and Performance, the D3D12 debug layer, non-black pictures, and the same watcher.
- `client/tests/upscalers_test.gd` (headless).
