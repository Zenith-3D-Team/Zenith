"""Tests tools/models/pack_entities.py: the entity list and pack_entities.json are as the generator makes
them now, every model Zenith's own packs have is in them, and nothing but names and sizes is.

    python3 tools/models/test_pack_entities.py
"""

import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import check  # noqa: E402
import pack_entities  # noqa: E402
import specs  # noqa: E402
import validate_pack  # noqa: E402

failures = []


def expect(ok, what):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failures.append(what)


def main():
    expect(pack_entities.main(["--check"]) == 0, "the committed list is up to date (else run tools/models/pack_entities.py)")
    data = json.load(open(os.path.join(HERE, "pack_entities.json"), encoding="utf-8"))
    rows = [e for g in data["groups"] for e in g["entities"]]
    names = [e["name"] for e in rows]
    expect(len(names) == len(set(names)), "no entity is in it twice (%d)" % len(names))
    expect(all(e["tiles"][0] > 0 and e["triangles"] > 0 for e in rows), "each has a footprint and a triangle budget")
    unknown = [e["name"] for e in rows if (e.get("drawn_as") or e.get("recoloured") or names[0]) not in names]
    expect(not unknown, "what an entity is drawn from is in the list too %s" % (unknown or ""))
    expect(len(data["pipe_shapes"]) == 16 and len(data["parts"]) > 50, "the client's tables were read")

    v = validate_pack.Validator(validate_pack.Pack(HERE))
    strangers = []
    for pack in ("fue5", "wube3dp", "placeholders"):
        folder = os.path.join(ROOT, "client", "assets", "models", "packs", pack)
        for f in sorted(os.listdir(folder)):
            name = f[:-4]
            if f.endswith(".glb") and not name.endswith("-old") and not v.is_known(name):
                strangers.append("%s/%s" % (pack, name))
    expect(not strangers, "every model of the built-in packs has its place in the list %s" % (strangers[:6] or ""))
    known = check.known_prototypes()
    expect(check.spec_of("fulgurite-2", known) is specs.SPECS["fulgurite"]
           and check.spec_of("fulgoran-ruin-small-5", known) is specs.SPECS["fulgoran-ruin-small"],
           "check.py: one more shape of a model has that model's limits")
    expect(all(check.spec_of(n, known) is None for n in ("coal-2", "no-such-ruin-2", "no-such-ruin")),
           "check.py: an ore's rock and an unknown name have none")

    page = open(os.path.join(ROOT, "docs", "MODEL-PACK-ENTITIES.md"), encoding="utf-8").read()
    expect(all("`%s`" % n in page for n in names), "the page names them all")
    expect(not re.search(r"\.png|__base__|__core__", page), "it points at no file of Factorio's")
    print("%d failures" % len(failures))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
