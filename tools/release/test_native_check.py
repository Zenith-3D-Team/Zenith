#!/usr/bin/env python3
"""native_check.py on made-up libraries and sources: only a library holding the mark of these sources passes, for each
system's format and each half of a universal macOS one.

    python tools/release/test_native_check.py

Then says of the committed libraries whether they are of these sources (a line "NOT RUN" when not: on a branch whose C++ changed
all five are built again only as it is merged; package.py refuses to pack an old one).
"""
import os
import pathlib
import struct
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import native_check as nc  # noqa: E402
import package  # noqa: E402

FAILS = []


def check(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        FAILS.append(what)


def words(names):
    return b"\0".join(n.encode() for n in names) + b"\0"


def elf(names):
    """A 64-bit x86_64 shared object that exports belt_sim_library_init and stays loaded, with `names` among its strings."""
    strings = b"\0" + nc.ENTRY.encode() + b"\0" + words(names)
    symbols = bytes(24) + struct.pack("<IBBHQQ", 1, 0x12, 0, 1, 0, 0)
    dynamic = struct.pack("<qQqQ", 0x6FFFFFFB, 0x8, 0, 0)
    body, at = b"", []
    for part in (strings, symbols, dynamic):
        at.append(64 + len(body))
        body += part + bytes(-len(part) % 8)
    head = bytearray(64)
    head[:6] = b"\x7fELF\x02\x01"
    struct.pack_into("<HH", head, 16, 3, 0x3E)
    struct.pack_into("<Q", head, 40, 64 + len(body))
    struct.pack_into("<HH", head, 58, 64, 4)

    def section(kind, off, size, link, entry):
        return struct.pack("<IIQQQQIIQQ", 0, kind, 0, 0, off, size, link, 0, 8, entry)
    return bytes(head) + body + section(0, 0, 0, 0, 0) + section(3, at[0], len(strings), 0, 0) \
        + section(11, at[1], len(symbols), 1, 24) + section(6, at[2], len(dynamic), 1, 16)


def macho(names, cpu):
    """A thin 64-bit dylib whose export trie holds _belt_sim_library_init."""
    edge = b"_" + nc.ENTRY.encode() + b"\0"
    trie = bytes([0, 1]) + edge + bytes([2 + len(edge) + 1]) + bytes([2, 0, 0, 0])
    head = struct.pack("<IiiIIIII", 0xFEEDFACF, cpu, 0, 6, 1, 16, 0, 0)
    return head + struct.pack("<IIII", 0x80000033, 16, len(head) + 16, len(trie)) + trie + words(names)


def universal(slices):
    head, body, at = struct.pack(">II", 0xCAFEBABE, len(slices)), b"", 8 + 20 * len(slices)
    for cpu, data in slices:
        head += struct.pack(">iiIII", cpu, 0, at + len(body), len(data), 0)
        body += data
    return head + body


def pe(names):
    """A 64-bit x86_64 DLL with one section, which holds the export table and the strings."""
    rva, raw = 0x1000, 0x200
    name = nc.ENTRY.encode() + b"\0"
    exports = bytearray(40)
    struct.pack_into("<II", exports, 24, 1, 0)
    struct.pack_into("<I", exports, 32, rva + 40)
    section = bytes(exports) + struct.pack("<I", rva + 44) + name + words(names)
    out = bytearray(raw)
    out[:2] = b"MZ"
    struct.pack_into("<I", out, 0x3C, 0x40)
    out[0x40:0x44] = b"PE\0\0"
    struct.pack_into("<HH", out, 0x44, 0x8664, 1)
    struct.pack_into("<HH", out, 0x54, 240, 0x2000)
    struct.pack_into("<H", out, 0x58, 0x20B)
    struct.pack_into("<IIII", out, 0x58 + 112, rva, 40, 0, 0)
    struct.pack_into("<8sIIII", out, 0x58 + 240, b".rdata", len(section), rva, len(section), raw)
    return bytes(out) + section


def test_made_up():
    with tempfile.TemporaryDirectory() as folder:
        root = pathlib.Path(folder)
        sources = root / "src"
        (sources / "sub").mkdir(parents=True)
        files = {"register_types.cpp": b"// one\n// two\n", "old_native.cpp": b"int f() { return 1; }\n",
                 "sub/a.h": b"#pragma once\n"}

        def lay(changed={}):
            for name, data in {**files, **changed}.items():
                (sources / name).write_bytes(data)

        lay()
        mark = nc.source_mark(sources)
        check(mark.startswith(nc.MARK) and len(mark) == len(nc.MARK) + 64, f"the sources' mark: {mark}")
        lay({name: data.replace(b"\n", b"\r\n") for name, data in files.items()})
        (sources / "old_native.obj").write_bytes(b"built")
        os.utime(sources / "register_types.cpp", (0, 0))
        check(nc.source_mark(sources) == mark, "line ends, file times and build leftovers don't change it")
        for name in files:
            lay({name: files[name] + b"// repair\n"})
            check(nc.source_mark(sources) != mark, f"a change in {name} changes it")
        lay()

        def says(data, sources=sources):
            path = root / "library"
            path.write_bytes(data)
            return nc.describe(path, sources=sources)

        arm, intel = 0x0100000C, 0x01000007
        other = nc.MARK + "0" * 64
        made = {"a Linux library": elf, "a Windows DLL": pe, "a macOS slice": lambda n: macho(n, arm)}
        for what, make in made.items():
            ok, lines = says(make([mark]))
            check(ok and "exported" in lines[0] and "OLD" not in lines[0], f"{what} of these sources passes: {lines}")
            for names, said in (([], "it has no mark"), ([other], "its mark is 000000000000")):
                ok, lines = says(make(names))
                check(not ok and said in lines[0] and "library:" in lines[0], f"{what} of other sources is refused and named: {lines}")
            lay({"old_native.cpp": b"int f() { return 2; }\n"})
            ok, lines = says(make([mark]))
            check(not ok and "OLD" in lines[0], f"{what} is refused once a .cpp changed: {lines}")
            lay()
            ok, lines = says(make([]), sources=None)
            check(ok, f"{what} without sources to compare with is looked at as before: {lines}")
            ok, lines = says(make([mark]), sources=root / "nowhere")
            check(not ok and "cannot be checked" in lines[0], f"{what} with no sources there is refused: {lines}")
        ok, lines = says(universal([(intel, macho([mark], intel)), (arm, macho([], arm))]))
        check(not ok and "OLD" not in lines[0] and "OLD" in lines[1], f"a universal one with one old half is refused, and the half named: {lines}")


def test_committed():
    """What of the committed libraries is of other sources than these."""
    check(nc.source_mark() != "", "the real sources have a mark")
    for path in sorted((nc.SOURCES.parents[1] / "bin").glob("*belt_sim*")):
        if path.suffix not in (".dll", ".so", ".dylib"):
            continue
        _, lines = nc.describe(path)
        old = next((line for line in lines if "OLD" in line), "")
        if old:
            print(f"NOT RUN: {path.name} against these sources, it is from other ones: build it again before a merge or a release")


def test_package_stops():
    """package.py with a library of other sources stops before it zips or exports anything."""
    with tempfile.TemporaryDirectory() as folder:
        root = pathlib.Path(folder)
        (root / package.NATIVE_LIBS["linux"][0]).write_bytes(elf([]))
        made = []
        saved = package.NATIVE_BIN, package.gather_addons, package.bundled_models, package.package, sys.argv
        package.NATIVE_BIN = root
        package.gather_addons = lambda *a: made.append("addons")
        package.bundled_models = lambda *a: made.append("models")
        package.package = lambda *a: made.append("package")
        sys.argv = ["package.py", "--platform", "linux", "--models", str(root)]
        try:
            package.main()
            stopped = ""
        except SystemExit as exc:
            stopped = str(exc)
        finally:
            package.NATIVE_BIN, package.gather_addons, package.bundled_models, package.package, sys.argv = saved
        check("linux: " in stopped and "not built from these sources" in stopped and made == [],
              f"package.py stops first: {stopped[:120]} {made}")


if __name__ == "__main__":
    test_made_up()
    test_committed()
    test_package_stops()
    print(f"{len(FAILS)} fail(s)")
    sys.exit(1 if FAILS else 0)
