#!/usr/bin/env python3
"""The Guide's pages (docs/systems/*.html) name only what is there: settings and the pages they are on, menu entries, the bridge
mod's settings, switches, files, functions and constants.

  python tools/test_guide_names.py          the pages, and that this check finds what it should
  python tools/test_guide_names.py --list   what every page names, and where it was found

A page is read as the newest version shows it: what is marked data-until (true only before that version) is left out, and the
mark "Coming in". So a
setting that is renamed, moved to another page or taken out turns this red until the pages say so too.
"""
from __future__ import annotations

import html
import json
import pathlib
import re
import subprocess
import sys
from html.parser import HTMLParser

import check

REPO = pathlib.Path(__file__).resolve().parents[1]
PAGES = REPO / "docs" / "systems"
WINDOW = REPO / "client/scripts/menu/settings_window.gd"
MENU = REPO / "client/scripts/menu/front_end.gd"
ADDONS = REPO / "launcher/app/data/addon-settings.json"  # (the public source is without the launcher: add-ons' settings unchecked)
VOID = {"meta", "br", "hr", "img", "input", "link", "rect", "path", "circle", "line", "polygon", "polyline", "ellipse"}
CODE = {".gd", ".py", ".ps1", ".sh", ".cmd", ".bat", ".lua", ".cpp", ".h", ".hpp", ".gdshader", ".gdshaderinc", ".cfg", ".json", ".yml", ".godot", ".gdextension"}
FILE = re.compile(r"(?<![\w<>*./-])((?:[\w.-]+/)*[\w-]+\.(?:gd|py|lua|cpp|hpp|h|ps1|sh|bat|gdshader|gdshaderinc|md|yml))(?![\w.])")
SWITCH = re.compile(r"(?<![\w-])--[a-z][a-z0-9]+(?:-[a-z0-9]+)*")
WORD = re.compile(r"[A-Za-z_]\w*(?:(?:\.|::)\w+)*(?:\(\))?")
MOD_NAME = re.compile(r"(?<![\w-])f3d-[a-z0-9]+(?:-[a-z0-9]+)*(?![\w*-])")
STRING = re.compile(r'"((?:[^"\\\n]|\\.)*)"')
# Other programs' own: Factorio's, Godot's before "--", git's, NVIDIA's.
NOT_OURS = {"--create", "--start-server"}


class Page(HTMLParser):
    """The bold words and code of a page as the newest version has them, with the line; and the rows of its tables."""

    def __init__(self, text: str):
        super().__init__(convert_charrefs=True)
        self.up: list[tuple[str, dict[str, str]]] = []
        self.gone = 0
        self.bold: list[tuple[int, str]] = []
        self.code: list[tuple[int, str]] = []
        self.tables: list[list[tuple[int, list[dict]]]] = []
        self.open: list[dict] = []
        main = text.find("<main>")
        self.feed("\n" * text.count("\n", 0, main) + text[main:text.find("</main>")])

    def handle_starttag(self, tag, attrs):
        a = {k: v or "" for k, v in attrs}
        if tag in VOID:
            return
        self.up.append((tag, a))
        if self.gone or "data-until" in a or a.get("class") == "soon":
            self.gone += 1
            return
        if tag == "table":
            self.tables.append([])
        elif tag == "tr" and self.tables:
            self.tables[-1].append((self.getpos()[0], []))
        elif tag in ("td", "th") and self.tables and self.tables[-1]:
            self.tables[-1][-1][1].append({"text": "", "bold": []})
        if tag in ("strong", "b", "code"):
            self.open.append({"tag": tag, "line": self.getpos()[0], "text": ""})

    def handle_endtag(self, tag):
        if tag in VOID or not self.up:
            return
        self.up.pop()
        if self.gone:
            self.gone -= 1
            return
        if tag in ("strong", "b", "code") and self.open:
            o = self.open.pop()
            words = " ".join(o["text"].split())
            (self.code if tag == "code" else self.bold).append((o["line"], words))
            if tag != "code" and self.cell() is not None:
                self.cell()["bold"].append(words)

    def handle_data(self, data):
        if self.gone:
            return
        for o in self.open:
            o["text"] += data
        if self.cell() is not None:
            self.cell()["text"] += data

    def cell(self) -> dict | None:
        inside = any(t in ("td", "th") for t, _ in self.up)
        return self.tables[-1][-1][1][-1] if inside and self.tables and self.tables[-1] and self.tables[-1][-1][1] else None


def strings(code: str) -> set[str]:
    return {re.sub(r"\\(.)", r"\1", s) for s in STRING.findall(code)}


def functions(code: str) -> dict[str, str]:
    """A script's top-level functions and constants by their names."""
    out: dict[str, str] = {}
    name = ""
    for line in code.splitlines(keepends=True):
        m = re.match(r"(?:static )?func (\w+)|const (\w+)", line)
        if m:
            name = m.group(1) or m.group(2)
        elif re.match(r"\w", line):
            name = ""
        if name:
            out[name] = out.get(name, "") + line
    return out


def settings_places(window: str, menu: str) -> dict[str, dict[str, set[str]]]:
    """Each page of Zenith's Settings by the name the menu gives it -> {"" or a page of Graphics: the words on it}."""
    of = functions(window)
    said = lambda *names: set().union(*(strings(of[n]) for n in names))
    pages = {name: tab for name, tab in re.findall(r'\["([^"]+)", "([^"]+)"\]', functions(menu)["SETTINGS_PAGES"])}
    graphics = dict(re.findall(r'"(\w+)": "([^"]+)"', of["GRAPHICS_PAGES"]))
    # (what is made in a window of its own, or by a helper, is named with the page that opens it)
    own = {"Graphics": {graphics[k]: said(*f) for k, f in {
        "display": ("_graphics_display", "_upscaling_quality", "_dlss_consent_row", "UPSCALER_ITEMS"), "world": ("_graphics_world",),
        "effects": ("_graphics_effects",), "performance": ("_graphics_performance",), "look": ("_add_shader_cards", "_build_shader_card")}.items()},
        "Sound": {"": said("_sound", "SOUND")}, "Controls": {"": said("_controls")}, "Interface": {"": said("_interface")}, "Other": {"": said("_other")},
        "Mod settings": {"": said("_mod_settings", "MOD_SETTINGS", "MOD_SETTING_CARDS")}, "Camera": {"": said("_camera")},
        "Factorio": {"": said("_factorio", "_save_mode_box", "_backup_when_box", "_ask_again_button", "_world_facts_box")}}
    own["Graphics"][""] = said("_graphics", "_look_dropdown", "PRESET_ITEMS").union(*own["Graphics"].values())
    return {name: own[tab] for name, tab in pages.items()}


def behind_more(window: str) -> set[str]:
    """The settings that show only after a press on the More button of their box."""
    out: set[str] = set()
    for body in functions(window).values():
        for var in re.findall(r'var (\w+): VBoxContainer = \w+\["advanced"\]$', body, re.M):
            out |= set(re.findall(rf'\({var}, "([^"]+)"', body))
        out |= set(re.findall(r'\(\w+\["advanced"\], "([^"]+)"', body))
    return out


def addon_words(data: dict) -> set[str]:
    return {str(s[k]) for a in data["addons"].values() for s in a["settings"] for k in ("label", "section") if s.get(k)}


def tracked() -> list[str]:
    try:
        return subprocess.run(["git", "ls-files"], cwd=REPO, capture_output=True, text=True, check=True).stdout.splitlines()
    except (OSError, subprocess.CalledProcessError):  # (an unpacked source without git)
        return [p.relative_to(REPO).as_posix() for d in ("client", "docs", "launcher", "mod", "server", "tools", ".github") for p in (REPO / d).rglob("*") if p.is_file()]


class Known:
    def __init__(self):
        window, menu = WINDOW.read_text(encoding="utf-8"), MENU.read_text(encoding="utf-8")
        self.settings = settings_places(window, menu)
        self.more = behind_more(window)
        self.menu = strings(menu)
        self.addons = addon_words(json.loads(ADDONS.read_text(encoding="utf-8"))) if ADDONS.is_file() else None
        files = tracked()
        # (What the public source is without isn't there for a page's readers: red here too, not first on GitHub.)
        files = [f for f in files if f not in {t.private for t in check.TESTS}]
        self.files = set(files)
        self.names = {f.rsplit("/", 1)[-1] for f in files}
        own = [f for f in files if pathlib.PurePosixPath(f).suffix in CODE and not f.startswith(("docs/", "launcher/app/data/", "client/assets/", "launcher/hub/"))
               and f != "tools/test_guide_names.py"]
        self.code = "\n".join((REPO / f).read_text(encoding="utf-8", errors="replace") for f in own if (REPO / f).is_file())
        self.words = set(re.findall(r"\w+", self.code)) | {part for f in files for part in re.findall(r"\w+", f)}
        self.switches = set(SWITCH.findall(self.code))
        self.mod = set(MOD_NAME.findall(self.code))

    def path(self, parts: list[str]) -> str:
        """What is wrong with "Settings > Graphics > Lighting & effects > Shadows" or "Single player > Load game", or ""."""
        if parts[0] != "Settings":
            if parts[0] == "Add-ons":
                return ""
            missing = [p for p in parts if p not in self.menu]
            return f'the menu has no "{missing[0]}"' if missing else ""
        page = self.settings.get(parts[1]) if len(parts) > 1 else {}
        if page is None:
            return f'Settings has no page "{parts[1]}" ({", ".join(self.settings)})'
        rest, at = parts[2:], ""
        if rest and rest[0] in page:
            at = rest.pop(0)
        for p in rest:
            if p not in page[at]:
                elsewhere = [" > ".join(["Settings", n, *([s] if s else [])]) for n, subs in self.settings.items() for s, words in subs.items() if p in words]
                return f'"{p}" isn\'t on {" > ".join(parts[:2] + ([at] if at else []))}' + (f", it is on {elsewhere[-1]}" if elsewhere else "")
        return ""


def wrong(name: str, text: str, known: Known, told: list | None = None) -> list[str]:
    page = Page(text)
    out: list[str] = []

    def say(line: int, what: str, why: str) -> None:
        if told is not None:
            told.append((name, line, what, why or "there"))
        if why:
            out.append(f"{name}:{line}: {what}: {why}")

    for line, words in page.bold:
        if " > " in words:
            say(line, words, known.path(words.split(" > ")))
    for table in page.tables:
        head = [c["text"].strip() for c in table[0][1]] if table else []
        if not head or head[0] != "Setting":
            continue
        for line, cells in table[1:]:
            where = " ".join(cells[head.index("Where")]["text"].split()) if "Where" in head else ""
            for setting in cells[0]["bold"]:
                if where.startswith("Settings > "):
                    at = [p for p in re.split(r"[.,;(]", where)[0].strip().split(" > ") if p != "More"]
                    say(line, f"{where}: {setting}", known.path(at) or known.path(at + [setting]))
                    said = any(re.search(r"\bMore\b", b) for c in cells for b in c["bold"]) or re.search(r"\bMore\b", where) is not None
                    if said != (setting in known.more):
                        say(line, setting, "it is behind the More button of its box, and the row doesn't say so" if not said else "it is no longer behind More")
                elif where.startswith("Add-ons") and known.addons is not None:
                    say(line, f"{where}: {setting}", "" if setting in known.addons else "no add-on has this setting")
    for line, code in page.code:
        for switch in SWITCH.findall(code):
            say(line, switch, "" if switch in known.switches | NOT_OURS else "no such switch in the code")
        files = FILE.findall(code)
        for f in files:
            there = f in known.files or any(k.endswith("/" + f) for k in known.files) if "/" in f else f in known.names
            say(line, f, "" if there or f.startswith(("core/", "base/")) else "no such file")  # (those are Factorio's)
        for setting in MOD_NAME.findall(code):
            say(line, setting, "" if setting in known.mod else "the bridge mod has no such setting or command")
        if not files and WORD.fullmatch(code):
            word = re.split(r"\.|::", code.removesuffix("()"))[-1]
            say(line, code, "" if word in known.words or word[0] == "_" and word in known.code else "not in the code")  # ("_native_test": an ending)
    return out


SAMPLE = """<main><p><strong>Settings &gt; Sounds</strong> <strong>Settings &gt; Sound</strong> <strong>Settings &gt; Interface &gt; UI scale</strong>
<strong>Settings &gt; Camera &gt; UI scale</strong> <strong data-until="0.3.4">Settings &gt; Gone</strong><strong>Single player &gt; Lode game</strong></p>
<table><tr><th>Setting</th><th>Where</th></tr>
<tr><td><strong>Shadows</strong></td><td>Settings &gt; Graphics, under Lighting</td></tr>
<tr><td><strong>Shadows</strong></td><td>Settings &gt; Graphics &gt; Display</td></tr>
<tr data-until="0.3.4"><td><strong>Old one</strong></td><td>Settings &gt; Graphics</td></tr>
<tr><td><strong>Old one</strong></td><td>Settings &gt; Graphics</td></tr>
<tr><td><strong>Renderer</strong></td><td>Settings &gt; Graphics &gt; <span class="soon">Coming in 0.3.4</span> Performance, <strong>More</strong></td></tr>
<tr><td><strong>Renderer</strong></td><td>Settings &gt; Graphics</td></tr></table>
<p><code>--belt-engine=v1</code> <code>--belt-engines=v1</code> <code>settings.gd</code> <code>setting.gd</code> <code>Settings.get_value()</code>
<code>Settings.get_values()</code> <code>f3d-*</code> <code>/f3d-perf</code> <code>f3d-nothing-such</code> <code>two words</code></p></main>"""
SAMPLE_WRONG = ["Settings > Sound:", "Settings > Camera > UI scale:", "Single player > Lode game:", "Settings > Graphics > Display: Shadows:",
                "Settings > Graphics: Old one:", "Renderer:", "--belt-engines:", "setting.gd:", "Settings.get_values():", "f3d-nothing-such:"]


def main() -> int:
    known, fails = Known(), []
    got = [w.split(": ", 1)[1] for w in wrong("sample", SAMPLE, known)]
    if len(got) != len(SAMPLE_WRONG) or not all(g.startswith(w) for g, w in zip(sorted(got), sorted(SAMPLE_WRONG))):
        fails.append("the check itself: of the sample it finds\n      " + "\n      ".join(got))
    told: list = []
    pages = sorted(PAGES.glob("*.html"))
    for f in pages:
        fails += wrong(f.name, f.read_text(encoding="utf-8-sig"), known, told)
    if len(pages) < 30 or len(told) < 500:
        fails.append(f"only {len(pages)} pages and {len(told)} names were read")
    if "--list" in sys.argv:
        for name, line, what, why in told:
            print(f"{name}:{line}\t{html.unescape(what)}\t{why}")
    for f in fails:
        print("FAIL  " + f)
    print(f"test_guide_names: {len(told)} names on {len(pages)} pages, {len(fails)} wrong")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
