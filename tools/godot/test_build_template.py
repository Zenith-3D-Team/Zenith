"""build_template.ps1's patch list: the default build unchanged, -Optional adds its patches into an out folder of its own.

Runs the script with -DryRun (prints the list and stops before touching Godot's source), so it needs Windows
PowerShell; elsewhere it skips. When the shared Godot source is there (art-src/godot-build/godot-4.7.2 of the
main checkout), also checks in a temporary index (the source's own index and files untouched) that every
optional patch applies to the pinned tag alone and on top of the default patches.
"""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
SCRIPT = os.path.join(HERE, "build_template.ps1")
PATCHES = os.path.join(REPO, "tools", "godot-patches", "4.7.2")
OPTIONAL = os.path.join(REPO, "tools", "godot-patches", "4.7.2-optional")
TAG_COMMIT = "ed1daf0bf001b61586d9930840f2f1394092c079"  # build_template.ps1's pinned 4.7.2-stable
DEFAULT = sorted(f for f in os.listdir(PATCHES) if f.endswith(".patch"))

failures = 0


def check(cond, what):
    global failures
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        failures += 1


def dry(*args):
    ps = shutil.which("powershell") or shutil.which("pwsh")
    r = subprocess.run([ps, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", SCRIPT, "-DryRun", *args],
        capture_output=True, text=True, timeout=120)
    out = {}
    for line in r.stdout.splitlines():
        k, _, v = line.partition(": ")
        if v:
            out[k.strip()] = v.strip()
    return r.returncode, out, r.stdout + r.stderr


def main():
    if sys.platform != "win32" or not (shutil.which("powershell") or shutil.which("pwsh")):
        print("skip: build_template.ps1 needs Windows PowerShell")
        return 0
    check("0005-pump-takes-no-tasks.patch" in os.listdir(OPTIONAL), "0005 lives in 4.7.2-optional")
    check(not any(f.startswith("0005") for f in DEFAULT), "0005 is not in the default patch folder")

    code, out, _ = dry()
    check(code == 0, "default dry run exits 0")
    check(out.get("out") == "out\\4.7.2-clang", "default out folder is out\\4.7.2-clang (%s)" % out.get("out"))
    check(out.get("patches") == ", ".join(DEFAULT), "default patch list is exactly the 4.7.2 folder's")
    check(out.get("optional") == "none", "default applies no optional patch")
    check(out.get("build.txt") == "Godot 4.7.2-stable (%s), BUILD_NAME zenith" % TAG_COMMIT, "default BUILD.txt first line unchanged")

    code, out, _ = dry("-Compiler", "msvc")
    check(code == 0 and out.get("out") == "out\\4.7.2", "msvc default out folder unchanged")

    for name in ("0005", "0005-pump-takes-no-tasks", "0005-pump-takes-no-tasks.patch", "0005,0005"):
        code, out, _ = dry("-Optional", name)
        check(code == 0, "-Optional %s exits 0" % name)
        check(out.get("out") == "out\\4.7.2-clang-0005", "-Optional %s builds into out\\4.7.2-clang-0005" % name)
        check(out.get("patches") == ", ".join(DEFAULT + ["0005-pump-takes-no-tasks.patch"]),
            "-Optional %s applies the defaults then 0005 once" % name)
        check(out.get("build.txt", "").endswith(", optional 0005-pump-takes-no-tasks.patch"), "-Optional %s named in BUILD.txt's first line" % name)

    code, out, _ = dry("-Compiler", "msvc", "-Optional", "0005")
    check(code == 0 and out.get("out") == "out\\4.7.2-0005", "msvc + 0005 into out\\4.7.2-0005")

    code, out, text = dry("-Optional", "0099")
    check(code != 0 and "0 match" in text, "an unknown optional patch is refused")

    # -DryRun makes nothing: a fresh -BuildDir stays absent.
    with tempfile.TemporaryDirectory() as tmp:
        build_dir = os.path.join(tmp, "godot-build")
        code, out, _ = dry("-Optional", "0005", "-BuildDir", build_dir)
        check(code == 0 and not os.path.exists(build_dir), "-DryRun creates no build or out folder")

    main_checkout = os.path.dirname(subprocess.run(["git", "-C", REPO, "rev-parse", "--path-format=absolute",
        "--git-common-dir"], capture_output=True, text=True).stdout.strip())
    src = os.path.join(main_checkout, "art-src", "godot-build", "godot-4.7.2")
    if not os.path.isdir(os.path.join(src, ".git")):
        print("skip: no Godot source at art-src/godot-build (apply check)")
    else:
        # A temporary index (the source's own index and working tree untouched): the tag, then every default
        # patch, then each optional one, as build_template.ps1 applies them.
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, GIT_INDEX_FILE=os.path.join(tmp, "index"))

            def git(*args):
                return subprocess.run(["git", "-C", src, *args], capture_output=True, text=True, env=env)

            r = git("read-tree", TAG_COMMIT)
            check(r.returncode == 0, "temporary index at 4.7.2-stable %s" % r.stderr.strip())
            for f in sorted(os.listdir(OPTIONAL)):
                if f.endswith(".patch"):
                    r = git("apply", "--check", "--cached", os.path.join(OPTIONAL, f))
                    check(r.returncode == 0, "%s applies to 4.7.2-stable alone %s" % (f, r.stderr.strip()))
            for d in DEFAULT:
                r = git("apply", "--cached", os.path.join(PATCHES, d))
                check(r.returncode == 0, "default %s applies %s" % (d, r.stderr.strip()))
            for f in sorted(os.listdir(OPTIONAL)):
                if f.endswith(".patch"):
                    r = git("apply", "--check", "--cached", os.path.join(OPTIONAL, f))
                    check(r.returncode == 0, "%s applies on top of the default patches %s" % (f, r.stderr.strip()))
    print("%d failure(s)" % failures)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
