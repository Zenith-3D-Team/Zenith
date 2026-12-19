"""build_template.ps1's patch list: Godot 4.8 only (the one pinned version), -Optional refuses a patch that isn't there.

Runs the script with -DryRun (prints the list and stops before touching Godot's source), so it needs Windows
PowerShell; elsewhere it skips. When the shared Godot source is there (art-src/godot-build/godot-4.8 of the
main checkout), also checks in a temporary index (the source's own index and files untouched) that every patch
applies cleanly to the pinned tag.
"""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
SCRIPT = os.path.join(HERE, "build_template.ps1")
PATCHES_48 = os.path.join(REPO, "tools", "godot-patches", "4.8")
OPTIONAL_48 = os.path.join(REPO, "tools", "godot-patches", "4.8-optional")
TAG_COMMIT_48 = "6b1d9928daae3867beddb1110a99468b4b09cf34"  # build_template.ps1's pinned 4.8-stable
DEFAULT_48 = sorted(f for f in os.listdir(PATCHES_48) if f.endswith(".patch"))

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


def _check_apply_sequence(src, tag_commit, patches_dir, default_patches, optional_dir=None, label=""):
    if not os.path.isdir(os.path.join(src, ".git")):
        print("skip: no Godot source at %s (apply check)" % src)
        return
    with tempfile.TemporaryDirectory() as tmp:
        env = dict(os.environ, GIT_INDEX_FILE=os.path.join(tmp, "index"))

        def git(*args):
            return subprocess.run(["git", "-C", src, *args], capture_output=True, text=True, env=env)

        r = git("read-tree", tag_commit)
        check(r.returncode == 0, "temporary index at %s %s" % (label, r.stderr.strip()))
        if optional_dir and os.path.isdir(optional_dir):
            for f in sorted(os.listdir(optional_dir)):
                if f.endswith(".patch"):
                    r = git("apply", "--check", "--cached", os.path.join(optional_dir, f))
                    check(r.returncode == 0, "%s applies to %s alone %s" % (f, label, r.stderr.strip()))
        for d in default_patches:
            r = git("apply", "--cached", os.path.join(patches_dir, d))
            check(r.returncode == 0, "%s %s applies %s" % (label, d, r.stderr.strip()))
        if optional_dir and os.path.isdir(optional_dir):
            for f in sorted(os.listdir(optional_dir)):
                if f.endswith(".patch"):
                    r = git("apply", "--check", "--cached", os.path.join(optional_dir, f))
                    check(r.returncode == 0, "%s applies on top of %s defaults %s" % (f, label, r.stderr.strip()))


def main():
    global failures
    failures = 0
    if sys.platform != "win32" or not (shutil.which("powershell") or shutil.which("pwsh")):
        print("skip: build_template.ps1 needs Windows PowerShell")
        return 0

    check(len(DEFAULT_48) == 5 and "0006-custom-upscaler-null-jitter.patch" in DEFAULT_48,
        "4.8 patch folder has 0001..0004 and 0006")
    check(not os.path.isdir(os.path.join(REPO, "tools", "godot-patches", "4.7.2")), "no 4.7.2 patch folder: Godot 4.8 only")

    # Default is 4.8.
    code, out, _ = dry()
    check(code == 0, "default (4.8) dry run exits 0")
    check(out.get("out") == "out\\4.8-clang", "default out folder is out\\4.8-clang (%s)" % out.get("out"))
    check(out.get("patches") == ", ".join(DEFAULT_48), "default patch list is exactly the 4.8 folder's")
    check(out.get("optional") == "none", "default applies no optional patch")
    check(out.get("build.txt") == "Godot 4.8-stable (%s), BUILD_NAME zenith" % TAG_COMMIT_48, "default 4.8 BUILD.txt first line")

    code, out, _ = dry("-Compiler", "msvc")
    check(code == 0 and out.get("out") == "out\\4.8", "msvc 4.8 default out folder is out\\4.8")

    code, out, text = dry("-GodotVersion", "4.7.2")
    check(code != 0, "-GodotVersion 4.7.2 is refused (Godot 4.8 only)")

    code, out, text = dry("-Optional", "0099")
    check(code != 0 and "0 match" in text, "an unknown optional patch is refused")

    # -DryRun makes nothing: a fresh -BuildDir stays absent.
    with tempfile.TemporaryDirectory() as tmp:
        build_dir = os.path.join(tmp, "godot-build")
        code, out, _ = dry("-BuildDir", build_dir)
        check(code == 0 and not os.path.exists(build_dir), "-DryRun creates no build or out folder")

    main_checkout = os.path.dirname(subprocess.run(["git", "-C", REPO, "rev-parse", "--path-format=absolute",
        "--git-common-dir"], capture_output=True, text=True).stdout.strip())
    _check_apply_sequence(os.path.join(main_checkout, "art-src", "godot-build", "godot-4.8"),
        TAG_COMMIT_48, PATCHES_48, DEFAULT_48, OPTIONAL_48, label="4.8-stable")
    print("%d failure(s)" % failures)
    return 1 if failures else 0


def test_build_template():
    assert main() == 0


if __name__ == "__main__":
    sys.exit(main())
