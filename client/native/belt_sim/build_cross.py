"""Builds the native library (belt_sim, a GDExtension on godot-cpp) for the platforms other than Windows
x86_64 with Zig as the cross compiler, on this Windows PC (no WSL, Docker or Mac needed). Windows x86_64
stays MSVC's (build.bat). docs/RUNNING.md, "The native belt simulation".

    <main checkout>\\.venv\\Scripts\\python.exe client/native/belt_sim/build_cross.py [--only linux-x86_64,...]
        [-j 4] [--keep-thin] [--zig <zig.exe>] [godot_cpp=<dir>] [other SCons arguments]

Targets (client/native/bin/, all committed like the Windows DLL):
    linux-x86_64    libbelt_sim.linux.template_release.x86_64.so      glibc 2.28+
    linux-arm64     libbelt_sim.linux.template_release.arm64.so       glibc 2.28+
    macos-arm64     \\  joined into libbelt_sim.macos.template_release.universal.dylib (Apple Silicon and
    macos-x86_64    /   Intel, as Godot's universal macOS template; macOS 11+ / 10.15+; the thin ones removed)
    windows-arm64   belt_sim.windows.template_release.arm64.dll         (GNU ABI, the UCRT)

Zig: --zig, else the environment variable ZIG, else `zig` on PATH, else WinGet's install
(winget install zig.zig). Python: needs SCons (the main checkout's .venv has it). godot-cpp: as build.bat,
the main checkout's shared art-src/godot-cpp-cache/godot-cpp (its objects and libraries are named per
platform and architecture, so the Windows ones are never touched; one build at a time by its build.lock).
libc++ is linked statically; each library is checked for belt_sim_library_init afterwards
(tools/release/native_check.py) and paths are trimmed from __FILE__ (leak_scan.py --local-paths).
"""
import argparse
import glob
import os
import pathlib
import shutil
import struct
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
BIN = HERE.parent / "bin"
REPO = HERE.parents[2]
sys.path.insert(0, str(REPO / "tools" / "release"))
import native_check  # noqa: E402

# name -> (godot-cpp platform, arch, zig target)
TARGETS = {
    "linux-x86_64": ("linux", "x86_64", "x86_64-linux-gnu.2.28"),
    "linux-arm64": ("linux", "arm64", "aarch64-linux-gnu.2.28"),
    "macos-arm64": ("macos", "arm64", "aarch64-macos.11.0"),
    "macos-x86_64": ("macos", "x86_64", "x86_64-macos.10.15"),
    "windows-arm64": ("windows", "arm64", "aarch64-windows-gnu"),
}
UNIVERSAL = "libbelt_sim.macos.template_release.universal.dylib"


def output_name(platform, arch):
    prefix, suffix = {"linux": ("lib", ".so"), "macos": ("lib", ".dylib"), "windows": ("", ".dll")}[platform]
    return f"{prefix}belt_sim.{platform}.template_release.{arch}{suffix}"


def find_zig(given=None):
    for cand in (given, os.environ.get("ZIG"), shutil.which("zig")):
        if cand and os.path.isfile(cand):
            return os.path.abspath(cand)
    local = os.environ.get("LOCALAPPDATA", "")
    found = sorted(glob.glob(os.path.join(local, "Microsoft", "WinGet", "Packages", "zig.zig_*", "zig-*", "zig.exe")))
    return found[-1] if found else None


def main_checkout():
    try:
        common = subprocess.run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], cwd=HERE,
                                capture_output=True, text=True, check=True).stdout.strip()
        return pathlib.Path(common).parent
    except (OSError, subprocess.CalledProcessError):
        return REPO


def find_python(main):
    venv = main / ".venv" / ("Scripts/python.exe" if os.name == "nt" else "bin/python")
    for py in (str(venv), sys.executable):
        if os.path.isfile(py) and subprocess.run([py, "-c", "import SCons"], capture_output=True).returncode == 0:
            return py
    return None


def find_godot_cpp(main, extra):
    for a in extra:
        if a.startswith("godot_cpp="):
            return None  # given on the command line, passed through
    if (HERE.parent / "godot-cpp" / "SConstruct").is_file():
        return HERE.parent / "godot-cpp"
    shared = main / "art-src" / "godot-cpp-cache" / "godot-cpp"
    return shared if (shared / "SConstruct").is_file() else None


def lipo(thin_paths, out):
    """A universal Mach-O from thin ones, as Apple's lipo writes it (fat header, each slice page-aligned)."""
    slices = []
    for p in thin_paths:
        data = pathlib.Path(p).read_bytes()
        magic, cpu, sub = struct.unpack_from("<Iii", data, 0)
        if magic != 0xFEEDFACF:
            raise SystemExit(f"{p}: not a 64-bit Mach-O")
        align = 14 if cpu == 0x0100000C else 12  # arm64 16 KB pages, x86_64 4 KB
        slices.append((cpu, sub, align, data))
    slices.sort(key=lambda s: s[2])  # lipo's order: x86_64 before arm64
    header = struct.pack(">II", 0xCAFEBABE, len(slices))
    offset = len(header) + 20 * len(slices)
    entries, body = [], b""
    for cpu, sub, align, data in slices:
        start = (offset + (1 << align) - 1) & ~((1 << align) - 1)
        body += b"\0" * (start - offset) + data
        entries.append(struct.pack(">iiIII", cpu, sub, start, len(data), align))
        offset = start + len(data)
    pathlib.Path(out).write_bytes(header + b"".join(entries) + body)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--only", default=",".join(TARGETS), help="comma-separated targets (default: all): " + ", ".join(TARGETS))
    parser.add_argument("-j", "--jobs", type=int, default=4)
    parser.add_argument("--zig", help="zig.exe (default: $ZIG, PATH, WinGet's install)")
    parser.add_argument("--keep-thin", action="store_true", help="keep the per-architecture macOS dylibs beside the universal one")
    args, extra = parser.parse_known_args()
    names = [n.strip() for n in args.only.split(",") if n.strip()]
    unknown = [n for n in names if n not in TARGETS]
    if unknown:
        sys.exit(f"unknown target(s): {', '.join(unknown)} (known: {', '.join(TARGETS)})")
    zig = find_zig(args.zig)
    if not zig:
        sys.exit("Zig not found: install it (winget install zig.zig) or pass --zig / set ZIG")
    main_dir = main_checkout()
    py = find_python(main_dir)
    if not py:
        sys.exit("no Python with SCons: use the main checkout's .venv (AGENTS.md) or pip install scons")
    gcpp = find_godot_cpp(main_dir, extra)
    scons_args = [f"godot_cpp={gcpp.as_posix()}"] if gcpp else []
    zig_version = subprocess.run([zig, "version"], capture_output=True, text=True).stdout.strip()
    print(f"zig {zig_version}; python {py}; godot-cpp {gcpp or '(from the command line)'}")
    env = dict(os.environ)
    env["ZIG"] = zig
    env["PATH"] = os.path.dirname(zig) + os.pathsep + env.get("PATH", "")
    built, failed = [], []
    for name in names:
        platform, arch, triple = TARGETS[name]
        print(f"== {name} ({triple})", flush=True)
        env["ZIG_TARGET"] = triple
        out = BIN / output_name(platform, arch)
        if out.is_file():
            out.unlink()  # a failed link can leave an empty file that would pass for this build's
        cmd = [py, "-m", "SCons", "target=template_release", f"platform={platform}", f"arch={arch}",
               f"custom_tools={(HERE / 'zig_tools').as_posix()}", f"-j{args.jobs}"] + scons_args + extra
        done = subprocess.run(cmd, cwd=HERE, env=env).returncode == 0
        if platform == "windows":
            # zig's linker also writes an import library named after the first object (git-ignored, unused).
            for stray in BIN.glob(f"*.windows.template_release.{arch}.lib"):
                stray.unlink()
        if not done or not out.is_file() or out.stat().st_size == 0:
            failed.append(name)
            print(f"   {name}: FAILED")
            continue
        built.append(name)
    thin = [BIN / output_name("macos", a) for a in ("x86_64", "arm64")]
    outputs = [BIN / output_name(*TARGETS[n][:2]) for n in built if TARGETS[n][0] != "macos"]
    if all(p.is_file() and p.stat().st_size for p in thin) and any(TARGETS[n][0] == "macos" for n in built):
        lipo(thin, BIN / UNIVERSAL)
        outputs.append(BIN / UNIVERSAL)
        if not args.keep_thin:
            for p in thin:
                p.unlink()
    elif any(TARGETS[n][0] == "macos" for n in built):
        print("   macOS: both architectures are needed for the universal dylib (thin one(s) left in client/native/bin)")
    bad = False
    for out in outputs:
        ok, lines = native_check.describe(out)
        bad = bad or not ok
        for line in lines:
            print(("   ok   " if ok else "   BAD  ") + line)
    if failed or bad:
        sys.exit(f"failed: {', '.join(failed) or 'symbol check'}")
    print("all built; next: python tools/release/leak_scan.py --local-paths <each library>")


if __name__ == "__main__":
    main()
