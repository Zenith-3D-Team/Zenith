"""Puts a generator's `tiles` and `decoratives` sections into a pack's pack.json.

The Nauvis and planet generators here (and tools/model_art/orbital_deck.py) build parts of one shared
pack, client/assets/models/packs/placeholders. Its pack.json also holds everything else about the
pack, so only the entries a generator owns are replaced: the other keys, their order, the
indentation and the line endings stay as they are.
"""
import json
from pathlib import Path

PLACEHOLDERS = Path(__file__).resolve().parents[3] / "client/assets/models/packs/placeholders"
SECTIONS = ("tiles", "decoratives")


def write(out, manifest):
    """Merges `manifest`'s sections into out/pack.json. A folder without one gets the whole manifest."""
    path = Path(out) / "pack.json"
    if not path.exists():
        path.write_bytes((json.dumps(manifest, indent=2, ensure_ascii=False) + "\n").encode("utf-8"))
        return
    raw = path.read_bytes().decode("utf-8")
    pack = json.loads(raw)
    for section in SECTIONS:
        if manifest.get(section):
            pack.setdefault(section, {}).update(manifest[section])
    indent = "\t" if "\n\t" in raw else 2
    text = json.dumps(pack, indent=indent, ensure_ascii=False) + "\n"
    if "\r\n" in raw:
        text = text.replace("\n", "\r\n")
    path.write_bytes(text.encode("utf-8"))
