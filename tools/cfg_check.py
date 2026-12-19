"""Checks a Godot ConfigFile (the client's settings.cfg) the way the client will read it, so a harness that writes
one fails loudly on a bad value instead of the client starting on its defaults (ConfigFile.load() refuses the
whole file on one bad value: an unquoted string such as shadows=medium was enough, and the run measured the
defaults with the Cinematic shaders look).

    setting_line('shadows=medium')  -> 'shadows="medium"'   (a bare word is quoted; numbers, true/false/null,
                                                             quoted strings and Godot literals kept as given)
    check_text(text)                -> [] or a list of "line N: ..." errors
    python tools/cfg_check.py <settings.cfg> ...   exits 1 and prints the errors when a file would not load
"""
from __future__ import annotations

import re
import sys

_NUMBER = re.compile(r"^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$|^[+-]?0x[0-9a-fA-F]+$|^[+-]?(inf|inf_neg|nan)$")
_KEY = re.compile(r"^[A-Za-z0-9_./-]+$")
_CONSTRUCTOR = re.compile(r"^[A-Z][A-Za-z0-9]*\(")
_BARE_WORD = re.compile(r"^[A-Za-z_][A-Za-z0-9_.-]*$")


def _string_end(s: str, i: int) -> int:
    """Index just past the quoted string starting at s[i] == '"', or -1 when it never closes."""
    i += 1
    while i < len(s):
        if s[i] == "\\":
            i += 2
            continue
        if s[i] == '"':
            return i + 1
        i += 1
    return -1


def _balanced(s: str) -> str | None:
    """None when every bracket and string in s closes in order, else what is wrong."""
    stack = []
    pairs = {")": "(", "]": "[", "}": "{"}
    i = 0
    while i < len(s):
        c = s[i]
        if c == '"':
            j = _string_end(s, i)
            if j < 0:
                return "a string that never closes"
            i = j
            continue
        if c in "([{":
            stack.append(c)
        elif c in ")]}":
            if not stack or stack.pop() != pairs[c]:
                return "a '%s' that closes nothing" % c
        i += 1
    return "an unclosed '%s'" % stack[-1] if stack else None


def value_error(value: str) -> str | None:
    """None when Godot's ConfigFile reads `value`, else why not."""
    v = value.strip()
    if v == "":
        return "no value"
    if v in ("true", "false", "null") or _NUMBER.match(v):
        return None
    if v[0] == '"' or v[:2] in ('&"', '^"'):
        start = 0 if v[0] == '"' else 1
        end = _string_end(v, start)
        if end < 0:
            return "a string that never closes"
        if v[end:].strip():
            return "text after the string's closing quote"
        return None
    if v[0] in "[{" or _CONSTRUCTOR.match(v):
        err = _balanced(v)
        if err:
            return err
        closing = {"[": "]", "{": "}"}.get(v[0], ")")
        return None if v.endswith(closing) else "text after the closing '%s'" % closing
    return "an unquoted string (write %s=\"%s\")" % ("<key>", v.replace('"', '\\"'))


def setting_line(line: str) -> str:
    """A harness's key=value line as the client reads it: a bare word value (medium, factorio, smaa) quoted.
    Raises ValueError on a line that would still not load."""
    if "=" not in line:
        raise ValueError("%r: not key=value" % line)
    key, value = line.split("=", 1)
    key, value = key.strip(), value.strip()
    if not _KEY.match(key):
        raise ValueError("%r: the key %r is not a settings key" % (line, key))
    if _BARE_WORD.match(value) and value not in ("true", "false", "null") and not _NUMBER.match(value):
        value = '"%s"' % value
    err = value_error(value)
    if err:
        raise ValueError("%r: %s" % (line, err.replace("<key>", key)))
    return "%s=%s" % (key, value)


def check_text(text: str) -> list[str]:
    """Every reason Godot's ConfigFile would refuse `text` (blank lines, ; comments, [section], key=value;
    a value may run over several lines while its brackets are open)."""
    errors = []
    lines = text.splitlines()
    i = 0
    section = None
    while i < len(lines):
        raw = lines[i].strip()
        n = i + 1
        i += 1
        if raw == "" or raw.startswith(";"):
            continue
        if raw.startswith("["):
            if not re.match(r"^\[[^\[\]]+\]$", raw):
                errors.append("line %d: a bad section header %r" % (n, raw))
            section = raw
            continue
        if "=" not in raw:
            errors.append("line %d: %r is not key=value" % (n, raw))
            continue
        if section is None:
            errors.append("line %d: %r comes before any [section]" % (n, raw))
        key, value = raw.split("=", 1)
        if not _KEY.match(key.strip()):
            errors.append("line %d: the key %r is not a settings key" % (n, key.strip()))
            continue
        value = value.strip()
        if value[:1] in ("[", "{") or _CONSTRUCTOR.match(value):  # a value over several lines
            while i < len(lines) and (_balanced(value) or "").startswith("an unclosed"):
                value += "\n" + lines[i].strip()
                i += 1
        err = value_error(value)
        if err:
            errors.append("line %d: %s=%s: %s" % (n, key.strip(), value, err.replace("<key>", key.strip())))
    return errors


def require_valid(path, what: str = "settings file") -> None:
    """Raises SystemExit naming the bad lines when the client would not load `path`."""
    import pathlib
    errors = check_text(pathlib.Path(path).read_text(encoding="utf-8"))
    if errors:
        raise SystemExit("the %s %s would not load in the client (it would start on its defaults):\n  %s"
                         % (what, path, "\n  ".join(errors)))


if __name__ == "__main__":
    bad = 0
    for p in sys.argv[1:]:
        errs = check_text(open(p, encoding="utf-8").read())
        for e in errs:
            print("%s: %s" % (p, e))
        bad += bool(errs)
    sys.exit(1 if bad else 0)
