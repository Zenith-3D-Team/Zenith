"""Checks for tools/merge_union.py: both sides kept, CRLF kept, PROGRESS blank line, diff3 base dropped."""

from __future__ import annotations

import pathlib
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import merge_union  # noqa: E402

failures: list[str] = []


def check(cond: bool, what: str) -> None:
    if not cond:
        failures.append(what)
        print("FAIL:", what)


lf = "top\n<<<<<<< HEAD\nours 1\n=======\ntheirs 1\n>>>>>>> alt/x\nbottom\n"
out, n = merge_union.union(lf)
check(n == 1 and out == "top\nours 1\ntheirs 1\nbottom\n", f"LF block: {out!r}")

crlf = lf.replace("\n", "\r\n")
out, n = merge_union.union(crlf)
check(n == 1 and out == "top\r\nours 1\r\ntheirs 1\r\nbottom\r\n", f"CRLF kept: {out!r}")

two = lf + lf
out, n = merge_union.union(two)
check(n == 2 and "<<<<<<<" not in out, f"two blocks: {n}")

out, n = merge_union.union(lf, blank_between=True)
check(out == "top\nours 1\n\ntheirs 1\nbottom\n", f"PROGRESS blank line: {out!r}")

diff3 = "<<<<<<< ours\na\n||||||| base\nold\n=======\nb\n>>>>>>> theirs\n"
out, n = merge_union.union(diff3)
check(n == 1 and out == "a\nb\n", f"diff3 base dropped: {out!r}")

# Backslashes and paths in the text are left as they are (no escape handling anywhere).
bs = "<<<<<<< a\n" + "x" + chr(92) + "4" + chr(92) + "n\n=======\ny\n>>>>>>> b\n"
out, n = merge_union.union(bs)
check(out == "x" + chr(92) + "4" + chr(92) + "n\ny\n", f"backslashes kept: {out!r}")

with tempfile.TemporaryDirectory() as tmp:
    p = pathlib.Path(tmp) / "PROGRESS.md"
    p.write_bytes(crlf.encode("utf-8"))
    rc = merge_union.main([str(p)])
    data = p.read_bytes()
    check(rc == 0 and data == b"top\r\nours 1\r\n\r\ntheirs 1\r\nbottom\r\n" and not data.startswith(b"\xef\xbb\xbf"),
        f"file in place, CRLF, no BOM: {rc} {data!r}")
    q = pathlib.Path(tmp) / "half.md"
    q.write_text("<<<<<<< a\nonly ours\n", encoding="utf-8")
    check(merge_union.main([str(q)]) == 1, "a half block left is reported")

if failures:
    print(f"{len(failures)} merge_union check(s) failed")
    raise SystemExit(1)
print("merge_union checks passed")
