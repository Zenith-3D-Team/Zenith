"""Resolve git text conflicts as "ours, then theirs" (the merge-to-main skill's docs conflicts).

Usage: python tools/merge_union.py STATUS.md PROGRESS.md docs/SESSION-LOG.md ...

Every <<<<<<< / ======= / >>>>>>> block keeps both sides, ours first. Line endings stay as the file has them
(LF or CRLF), the file is read and written as UTF-8 without adding a BOM, and in PROGRESS.md a blank line is
kept between the two sides so two entries don't run together. diff3 blocks (||||||| base) drop the base.
Prints each file with the number of blocks resolved; exit 1 when a file still holds a conflict marker.
Only for files where both sides' lines belong (records, logs): look at code conflicts by hand.
"""

from __future__ import annotations

import re
import sys

_BLOCK = re.compile(
    r"^<<<<<<< [^\r\n]*\r?\n(.*?)(?:^\|\|\|\|\|\|\| [^\r\n]*\r?\n.*?)?^=======\r?\n(.*?)^>>>>>>> [^\r\n]*(?:\r?\n|\Z)",
    re.S | re.M,
)
_MARKER = re.compile(r"^(<<<<<<< |=======\r?$|>>>>>>> )", re.M)


def union(text: str, blank_between: bool = False) -> tuple[str, int]:
    """Return text with every conflict block replaced by ours + theirs, and the number of blocks."""
    nl = "\r\n" if "\r\n" in text else "\n"

    def rep(m: re.Match[str]) -> str:
        ours, theirs = m.group(1), m.group(2)
        if blank_between and ours and theirs and not ours.endswith(nl + nl):
            ours += nl
        return ours + theirs

    return _BLOCK.subn(rep, text)


def main(argv: list[str]) -> int:
    if not argv:
        print(__doc__.strip())
        return 2
    bad = 0
    for path in argv:
        with open(path, encoding="utf-8", newline="") as f:
            text = f.read()
        out, n = union(text, path.replace("\\", "/").endswith("PROGRESS.md"))
        if n:
            with open(path, "w", encoding="utf-8", newline="") as f:
                f.write(out)
        left = bool(_MARKER.search(out))
        bad += left
        print(f"{path}: {n} block(s) resolved" + (", MARKERS LEFT" if left else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
