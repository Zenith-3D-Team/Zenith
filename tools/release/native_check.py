"""Reads a built native library's file format and exported symbols without running it, for the
libraries this PC can build but not load (client/native/belt_sim/build_cross.py: Linux .so, macOS
.dylib, Windows ARM64 .dll). ELF (.dynsym, DT_NEEDED, the highest GLIBC_ version needed, whether it stays
loaded to the program's end), Mach-O (thin or universal: the export trie, minimum macOS, code signature per slice) and PE (export table,
imported DLLs).

    python tools/release/native_check.py <library>... [--symbol belt_sim_library_init] [--sources <folder>]

Prints one line per library (per slice for a universal Mach-O); exit 1 if one is unreadable, lacks the
symbol, is a Linux one that can be unloaded or was not built from the sources beside it (problem()): a library somebody
forgot to build again loads as ever, without every repair made since. So each build puts the sources' mark into the
library (source_mark(), client/native/belt_sim/SConstruct), and it must be the mark of the sources here.
"""
import argparse
import hashlib
import pathlib
import re
import struct
import sys

ENTRY = "belt_sim_library_init"
SOURCES = pathlib.Path(__file__).resolve().parents[2] / "client" / "native" / "belt_sim" / "src"

ELF_MACHINES = {0x3E: "x86_64", 0xB7: "arm64"}
MACHO_CPUS = {0x01000007: "x86_64", 0x0100000C: "arm64"}
PE_MACHINES = {0x8664: "x86_64", 0xAA64: "arm64"}


def _cstr(data, off):
    end = data.index(b"\0", off)
    return data[off:end].decode("utf-8", "replace")


def _uleb(data, off):
    result = shift = 0
    while True:
        b = data[off]
        off += 1
        result |= (b & 0x7F) << shift
        shift += 7
        if not b & 0x80:
            return result, off


# ELF ---------------------------------------------------------------------------------------------

def read_elf(data):
    if data[4] != 2 or data[5] != 1:
        raise ValueError("only 64-bit little-endian ELF")
    e_type, e_machine = struct.unpack_from("<HH", data, 16)
    e_shoff, = struct.unpack_from("<Q", data, 40)
    e_shentsize, e_shnum = struct.unpack_from("<HH", data, 58)
    sections = []
    for i in range(e_shnum):
        name, stype, _flags, _addr, off, size, link, _info, _align, entsize = struct.unpack_from(
            "<IIQQQQIIQQ", data, e_shoff + i * e_shentsize)
        sections.append((stype, off, size, link, entsize))
    exports, needed, glibc, flags_1 = [], [], [], 0
    for stype, off, size, link, entsize in sections:
        if stype == 11:  # SHT_DYNSYM
            strtab = sections[link][1]
            for j in range(1, size // entsize):
                st_name, st_info, _other, st_shndx = struct.unpack_from("<IBBH", data, off + j * entsize)
                if st_shndx != 0 and (st_info >> 4) in (1, 2):  # defined, GLOBAL or WEAK
                    exports.append(_cstr(data, strtab + st_name))
        elif stype == 6:  # SHT_DYNAMIC
            strtab = sections[link][1]
            for j in range(size // 16):
                tag, val = struct.unpack_from("<qQ", data, off + j * 16)
                if tag == 1:  # DT_NEEDED
                    needed.append(_cstr(data, strtab + val))
                elif tag == 0x6FFFFFFB:  # DT_FLAGS_1
                    flags_1 = val
        elif stype == 0x6FFFFFFE:  # SHT_GNU_verneed
            strtab = sections[link][1]
            pos = off
            while True:
                _ver, cnt, _file, aux, nxt = struct.unpack_from("<HHIII", data, pos)
                apos = pos + aux
                for _ in range(cnt):
                    _hash, _flags, _other, name, anext = struct.unpack_from("<IHHII", data, apos)
                    glibc.append(_cstr(data, strtab + name))
                    apos += anext
                if not nxt:
                    break
                pos += nxt
    versions = [tuple(int(x) for x in v[6:].split(".")) for v in glibc if v.startswith("GLIBC_") and v[6:7].isdigit()]
    info = {"format": "ELF shared object" if e_type == 3 else f"ELF type {e_type}",
            "arch": ELF_MACHINES.get(e_machine, hex(e_machine)), "exports": exports, "needs": needed,
            "stays": bool(flags_1 & 0x8)}  # DF_1_NODELETE
    if versions:
        info["glibc"] = ".".join(str(x) for x in max(versions))
    return [info]


# Mach-O ------------------------------------------------------------------------------------------

def _trie(data, start, size):
    out = []

    def walk(off, prefix):
        term, p = _uleb(data, start + off)
        if term:
            out.append(prefix)
        p += term
        count = data[p]
        p += 1
        for _ in range(count):
            end = data.index(b"\0", p)
            edge = data[p:end].decode("utf-8", "replace")
            child, p = _uleb(data, end + 1)
            if child < size:
                walk(child, prefix + edge)

    if size:
        walk(0, "")
    return out


def _thin_macho(data):
    magic, cpu, _sub, ftype, ncmds = struct.unpack_from("<IiiII", data, 0)
    if magic != 0xFEEDFACF:
        raise ValueError("only 64-bit little-endian Mach-O")
    pos, exports, minos, signed, needs = 32, [], None, False, []
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, pos)
        if cmd in (0x80000022, 0x22):  # LC_DYLD_INFO(_ONLY)
            off, sz = struct.unpack_from("<II", data, pos + 40)
            exports += _trie(data, off, sz)
        elif cmd == 0x80000033:  # LC_DYLD_EXPORTS_TRIE
            off, sz = struct.unpack_from("<II", data, pos + 8)
            exports += _trie(data, off, sz)
        elif cmd == 0x32:  # LC_BUILD_VERSION
            v, = struct.unpack_from("<I", data, pos + 12)
            minos = f"{v >> 16}.{(v >> 8) & 0xFF}"
        elif cmd == 0x24:  # LC_VERSION_MIN_MACOSX
            v, = struct.unpack_from("<I", data, pos + 8)
            minos = f"{v >> 16}.{(v >> 8) & 0xFF}"
        elif cmd == 0x1D:  # LC_CODE_SIGNATURE
            signed = True
        elif cmd in (0xC, 0x80000018):  # LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB
            name_off, = struct.unpack_from("<I", data, pos + 8)
            needs.append(_cstr(data, pos + name_off))
        pos += size
    # Exported C symbols carry Mach-O's leading underscore.
    return {"format": "Mach-O dylib" if ftype == 6 else f"Mach-O type {ftype}",
            "arch": MACHO_CPUS.get(cpu, hex(cpu)), "exports": [e[1:] if e.startswith("_") else e for e in exports],
            "macos": minos, "signed": signed, "needs": needs}


def read_macho(data):
    if struct.unpack_from(">I", data, 0)[0] == 0xCAFEBABE:
        n, = struct.unpack_from(">I", data, 4)
        out = []
        for i in range(n):
            _cpu, _sub, off, size, _align = struct.unpack_from(">iiIII", data, 8 + i * 20)
            info = _thin_macho(data[off:off + size])
            info["format"] = "universal " + info["format"]
            info["bytes"] = data[off:off + size]
            out.append(info)
        return out
    return [_thin_macho(data)]


# PE ----------------------------------------------------------------------------------------------

def read_pe(data):
    pe, = struct.unpack_from("<I", data, 0x3C)
    if data[pe:pe + 4] != b"PE\0\0":
        raise ValueError("no PE header")
    machine, nsec = struct.unpack_from("<HH", data, pe + 4)
    opt_size, chars = struct.unpack_from("<HH", data, pe + 20)
    opt = pe + 24
    magic, = struct.unpack_from("<H", data, opt)
    dirs = opt + (112 if magic == 0x20B else 96)
    secs = [struct.unpack_from("<8sIIII", data, opt + opt_size + i * 40) for i in range(nsec)]

    def at(rva):
        for _name, vsize, vaddr, rsize, roff in secs:
            if vaddr <= rva < vaddr + max(vsize, rsize):
                return roff + rva - vaddr
        raise ValueError("rva outside the sections")

    exports, needs = [], []
    exp_rva, exp_size = struct.unpack_from("<II", data, dirs)
    if exp_rva:
        e = at(exp_rva)
        n_names, = struct.unpack_from("<I", data, e + 24)  # NumberOfNames
        names_rva, = struct.unpack_from("<I", data, e + 32)  # AddressOfNames
        for i in range(n_names):
            rva, = struct.unpack_from("<I", data, at(names_rva) + 4 * i)
            exports.append(_cstr(data, at(rva)))
    imp_rva, _ = struct.unpack_from("<II", data, dirs + 8)
    if imp_rva:
        p = at(imp_rva)
        while True:
            name_rva, = struct.unpack_from("<I", data, p + 12)
            if not name_rva:
                break
            needs.append(_cstr(data, at(name_rva)))
            p += 20
    return [{"format": "PE DLL" if chars & 0x2000 else "PE executable", "arch": PE_MACHINES.get(machine, hex(machine)),
             "exports": exports, "needs": needs}]


def read(path):
    """[info per slice]: format, arch, exports, needs, bytes, and glibc / stays / macos / signed where they apply."""
    data = pathlib.Path(path).read_bytes()
    if data[:4] == b"\x7fELF":
        infos = read_elf(data)
    elif data[:4] in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe"):
        infos = read_macho(data)
    elif data[:2] == b"MZ":
        infos = read_pe(data)
    else:
        raise ValueError("not ELF, Mach-O or PE")
    for info in infos:
        info.setdefault("bytes", data)
    return infos


# The mark of the sources a library was built from --------------------------------------------------

MARK = "zenith-src:"


def source_mark(sources=SOURCES):
    """"zenith-src:<sha256>" of the C++ sources: every source and header's path inside `sources` and its text, line ends
    read as LF, so it is the same on every machine and checkout. "" without sources. The build puts it into the library
    (client/native/belt_sim/SConstruct)."""
    sources = pathlib.Path(sources)
    if not (sources / "register_types.cpp").is_file():
        return ""
    files = {p.relative_to(sources).as_posix(): p for p in sources.rglob("*") if p.suffix in (".c", ".cpp", ".h", ".hpp", ".inc")}
    digest = hashlib.sha256()
    for name in sorted(files):
        data = files[name].read_bytes().replace(b"\r\n", b"\n")
        digest.update(f"{name}\0{len(data)}\0".encode() + data)
    return MARK + digest.hexdigest()


def problem(info, symbol=ENTRY, sources=SOURCES):
    """Why a slice can't ship, or "". Without `sources` (None) its mark isn't compared."""
    if symbol not in info["exports"]:
        return f"does not export {symbol}"
    if not info.get("stays", True):
        return "can be unloaded, and Zenith then dies with signal 11 at its end (client/native/belt_sim/SConstruct: -z nodelete)"
    if sources is None:
        return ""
    mark = source_mark(sources)
    if not mark:
        return f"cannot be checked: no sources in {pathlib.Path(sources).name}"
    if mark.encode() in info["bytes"]:
        return ""
    found = re.search(MARK.encode() + rb"([0-9a-f]{64})", info["bytes"])
    had = f"its mark is {found.group(1).decode()[:12]}" if found else "it has no mark"
    return f"was not built from these sources: {had}, the sources' is {mark[len(MARK):][:12]}. Build it again"


def describe(path, symbol=ENTRY, sources=SOURCES):
    """(ok, [line per slice])."""
    path = pathlib.Path(path)
    try:
        infos = read(path)
    except (ValueError, struct.error, IndexError) as exc:
        return False, [f"{path.name}: unreadable ({exc})"]
    ok, lines = True, []
    size = path.stat().st_size
    for info in infos:
        has = symbol in info["exports"]
        why = problem(info, symbol, sources)
        ok = ok and not why
        extra = [f"OLD: it {why}"] if why.startswith(("was not built", "cannot be checked")) else []
        if "glibc" in info:
            extra.append(f"needs GLIBC {info['glibc']}")
        if "stays" in info:
            extra.append("stays loaded" if info["stays"] else "CAN BE UNLOADED (-z nodelete is missing)")
        if info.get("macos"):
            extra.append(f"macOS {info['macos']}+")
        if "signed" in info:
            extra.append("ad-hoc/code signature" if info["signed"] else "NOT signed")
        if info["needs"]:
            extra.append("links " + ", ".join(info["needs"]))
        lines.append(f"{path.name}: {info['format']} {info['arch']}, {size / 1048576:.1f} MB, "
                     f"{symbol} {'exported' if has else 'MISSING'}" + ("; " + "; ".join(extra) if extra else ""))
    return ok, lines


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("libraries", nargs="+")
    parser.add_argument("--symbol", default=ENTRY)
    parser.add_argument("--sources", type=pathlib.Path, default=SOURCES, help="the C++ sources it must be built from")
    args = parser.parse_args()
    bad = False
    for lib in args.libraries:
        ok, lines = describe(lib, args.symbol, args.sources)
        bad = bad or not ok
        for line in lines:
            print(line)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
