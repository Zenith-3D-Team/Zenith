#!/usr/bin/env python3
"""Where a speed test writes while it runs. Zenith waits for its log's writes, so with the run's folder on a busy hard disk
its frames froze for up to 1.5 s: the figures then showed the disk, not Zenith.

    import run_folder                       # tools/ on sys.path
    with run_folder.fast(keep) as out:      # keep: where people look for the results (--out)
        ...                                 # everything is written to `out`

`out` is `keep` itself when that is on an SSD. Else it is a folder on an SSD, copied to `keep` at the end, also when the run
fails or is stopped (Ctrl+C, the owner's game). A run that was killed can't copy: the next one does it (`recover`). What is
printed, and the paths inside small text files, name `keep`. Without an SSD one line says that the figures may hold freezes
from the disk. ZENITH_RUN_FOLDER=off writes to `keep` as before; =<folder> names the fast folder."""
from __future__ import annotations

import contextlib
import json
import os
import pathlib
import shutil
import sys
import tempfile

import safe_delete

FREE_GB = 5.0  # less free space than this on the SSD: it isn't used
TEXT = {".json", ".txt", ".md", ".cfg"}  # small text files that may name the run's folder
TEXT_MAX = 5 * 1024 * 1024
NO_SSD = "[run-folder] no SSD found for this run's files: the figures may contain freezes from the disk"


def is_ssd(path) -> bool | None:
    """Whether the disk under `path` (or its nearest folder that exists; links followed) is an SSD; None: can't tell."""
    p = pathlib.Path(path).resolve()
    while not p.exists() and p != p.parent:
        p = p.parent
    try:
        return _ssd_windows(p) if os.name == "nt" else _ssd_linux(p)
    except (OSError, ValueError, AttributeError):
        return None


def _ssd_windows(p) -> bool | None:
    """Windows' own answer to "does seeking cost time on this disk" (needs no admin rights)."""
    import ctypes
    from ctypes import wintypes
    if len(p.drive) != 2:  # (a network share)
        return None
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.CreateFileW.restype = ctypes.c_void_p
    handle = k.CreateFileW("\\\\.\\" + p.drive, 0, 3, None, 3, 0, None)
    if handle in (None, ctypes.c_void_p(-1).value):
        return None
    try:
        ask = (ctypes.c_uint32 * 3)(7, 0, 0)  # StorageDeviceSeekPenaltyProperty
        said, n = (ctypes.c_uint32 * 3)(), wintypes.DWORD()
        ok = k.DeviceIoControl(ctypes.c_void_p(handle), 0x2D1400, ask, 12, said, 12, ctypes.byref(n), None)
        return not said[2] & 0xFF if ok and n.value >= 9 else None
    finally:
        k.CloseHandle(ctypes.c_void_p(handle))


def _ssd_linux(p) -> bool | None:
    dev = p.stat().st_dev
    block = pathlib.Path("/sys/dev/block/%d:%d" % (os.major(dev), os.minor(dev))).resolve()
    for at in (block, block.parent):  # (a partition's queue is its disk's)
        f = at / "queue" / "rotational"
        if f.exists():
            return f.read_text().strip() == "0"
    return None


def fast_root() -> pathlib.Path | None:
    """A folder on an SSD with room for a run, or None."""
    asked = os.environ.get("ZENITH_RUN_FOLDER", "")
    if asked and asked != "off":
        return pathlib.Path(asked)
    for p in (pathlib.Path(tempfile.gettempdir()), pathlib.Path.home() / ".cache"):
        if is_ssd(p):
            p.mkdir(parents=True, exist_ok=True)
            if shutil.disk_usage(p).free >= FREE_GB * 1e9:
                return p
    return None


def _names(path) -> list[str]:
    """A folder's path as it may stand in a file or a line: as the system writes it, inside JSON, with slashes."""
    s = str(path)
    return list(dict.fromkeys([s.replace("\\", "\\\\"), s, s.replace("\\", "/")]))


def _renamed(text: str, out, keep) -> str:
    for a, b in zip(_names(out), _names(keep)):
        text = text.replace(a, b)
    return text


def copy_back(out, keep) -> None:
    """Every file of `out` into `keep`; links are left out, not followed (a server's folder links to the mod)."""
    out, keep = pathlib.Path(out), pathlib.Path(keep)
    keep.mkdir(parents=True, exist_ok=True)
    wrong = []
    for at, folders, files in os.walk(out):
        at = pathlib.Path(at)
        folders[:] = [f for f in folders if not safe_delete.is_link(at / f)]
        to = keep / at.relative_to(out)
        to.mkdir(parents=True, exist_ok=True)
        for name in files:
            f = at / name
            try:
                if safe_delete.is_link(f):
                    continue
                if f.suffix in TEXT and f.stat().st_size <= TEXT_MAX:
                    (to / name).write_bytes(_renamed(f.read_bytes().decode("utf-8", "surrogateescape"), out, keep).encode("utf-8", "surrogateescape"))
                else:
                    shutil.copy2(f, to / name)
            except OSError as e:
                wrong.append("%s (%s)" % (f, e))
    if wrong:
        raise OSError("%d files not copied: %s" % (len(wrong), "; ".join(wrong[:3])))


def _alive(pid: int) -> bool:
    from belt_truth_run import pid_alive
    return pid_alive(pid)


def recover(root) -> None:
    """The files of runs that were killed before they could copy them."""
    for note in pathlib.Path(root).glob("zenith-run-*/run-folder.json"):
        try:
            said = json.loads(note.read_text(encoding="utf-8"))
            if _alive(int(said["pid"])):
                continue
            copy_back(said["out"], said["keep"])
            safe_delete.remove_tree(note.parent)
            print("[run-folder] an earlier run was killed: its files are now in %s" % said["keep"], flush=True)
        except (OSError, ValueError, KeyError) as e:
            print("[run-folder] an earlier run's files are still in %s (%s)" % (note.parent, e), flush=True)


class _Said:
    """stdout with the fast folder's name changed to the one the files end up in."""

    def __init__(self, to, out, keep):
        self._to, self._out, self._keep = to, out, keep

    def write(self, text):
        self._to.write(_renamed(text, self._out, self._keep))
        return len(text)

    def __getattr__(self, name):
        return getattr(self._to, name)


@contextlib.contextmanager
def fast(keep):
    """The folder to write to during a run whose results belong in `keep` (see the top of this file)."""
    keep = pathlib.Path(keep).resolve()
    if os.environ.get("ZENITH_RUN_FOLDER") == "off" or is_ssd(keep):
        keep.mkdir(parents=True, exist_ok=True)
        yield keep
        return
    root = fast_root()
    if root is None:
        print(NO_SSD, flush=True)
        keep.mkdir(parents=True, exist_ok=True)
        yield keep
        return
    root.mkdir(parents=True, exist_ok=True)
    recover(root)
    home = pathlib.Path(tempfile.mkdtemp(prefix="zenith-run-", dir=root)).resolve()
    out = home / keep.name  # (the same name: some reports carry it)
    out.mkdir()
    (home / "run-folder.json").write_text(json.dumps({"pid": os.getpid(), "out": str(out), "keep": str(keep)}), encoding="utf-8")
    print("[run-folder] writing to the SSD (%s) while it runs; at the end the files are in %s" % (out, keep), flush=True)
    try:
        with contextlib.redirect_stdout(_Said(sys.stdout, out, keep)):
            yield out
    finally:
        try:
            copy_back(out, keep)
        except OSError as e:
            print("[run-folder] NOT COPIED to %s: %s. The files stay in %s" % (keep, e, out), flush=True)
            raise
        else:
            safe_delete.remove_tree(home)
            print("[run-folder] the files are in %s" % keep, flush=True)
