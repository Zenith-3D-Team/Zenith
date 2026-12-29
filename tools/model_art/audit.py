#!/usr/bin/env python3
"""Inventory model packs and prioritise the industrial placeholder backlog.

Run with stock Python from any checkout. Use --local pointing to the original
checkout for extra player snapshots and installed packs in an isolated worktree.
Only GLB headers are needed. All reports stay private under art-src by default.
"""
from __future__ import annotations

import argparse
from collections import Counter
import csv
import json
from math import log1p
from pathlib import Path
import re
import struct
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[2]
MODELS = ROOT / "tools/models"
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(MODELS))

import check as checks  # noqa: E402  tools/models/check.py
from make_menu_backdrop import read_snapshot  # noqa: E402
import specs  # noqa: E402


# Curated review estimates in tenths. Mechanical points express audit urgency.
# Separate facts from inspection prompts. Do not treat a static port as a failed test.
# name: (prominence, visual deficit, mechanical urgency, reuse, inspection finding or next check)
REVIEWS = {
    "assembling-machine-1": (9, 8, 10, 10, "Rim radii sum to 0.50 tile at 0.381 spacing. Preserve the correct 12:10 speed ratio and link the press."),
    "assembling-machine-2": (9, 7, 9, 10, "Replace 0.29/0.24 gear speed ratio with 14/12. Check the ram guides."),
    "assembling-machine-3": (9, 7, 9, 10, "Replace 0.28/0.25 gear speed ratio with 14/12. Verify both tool strokes."),
    "steam-engine": (9, 8, 10, 9, "Four fixed gears and a stationary piston rod oppose a flywheel carrying a rigid rod stub."),
    "pumpjack": (10, 9, 10, 9, "Pitmans and polished rod belong to the still mesh. Solve crank and saddle linkage across all four bases."),
    "centrifuge": (8, 7, 7, 8, "Three stacks spin with little visible eccentric detail. Replace 126 dark boxes representing holes with texture detail."),
    "electric-furnace": (8, 8, 6, 9, "Dark front slit and flat fans lose contrast. Inspect cap clearance, heat gradient and 22-sided fan collars."),
    "oil-refinery": (10, 7, 9, 8, "Wheel speeds follow radius despite rounded tooth counts. Constrain the yoke and check clearance."),
    "chemical-plant": (8, 7, 6, 9, "Only lamp motion named in the original. Inspect pipe continuity, vessel contrast and all four bases."),
    "steam-turbine": (8, 6, 6, 9, "Check rotor housing separation and exhaust readability beside heat exchangers."),
    "lab": (8, 6, 5, 7, "Check dome readability, working illumination and support paths."),
    "boiler": (7, 6, 5, 9, "Verify draft, firebox contrast and pipe mating in each facing."),
    "storage-tank": (7, 6, 3, 9, "Check ports and seam spacing. Move narrow bands into the surface atlas."),
    "offshore-pump": (6, 6, 7, 8, "Check piston stroke and shoreline intake alignment per direction."),
    "pump": (6, 6, 7, 8, "Check piston phasing and fluid outlet alignment."),
    "medium-electric-pole": (7, 5, 3, 8, "Check lattice width and wire attachment against the far model."),
    "big-electric-pole": (8, 5, 3, 8, "Check silhouette, repeated braces and cable pivots."),
    "substation": (7, 5, 3, 8, "Check transformer insulation and wire endpoint spacing."),
    "heat-pipe": (5, 5, 3, 8, "Check thermal response across junction variants."),
    "heat-exchanger": (7, 6, 4, 8, "Check shared thermal and fluid ports against reactor scale."),
    "nuclear-reactor": (9, 6, 5, 6, "Check fan clearance, thermal gradients and adjoining reactors."),
    "accumulator": (6, 5, 3, 7, "Check repeated cells, terminal placement and state contrast."),
    "solar-panel": (6, 5, 2, 8, "Inspect frame bevels and cell aliasing across large arrays."),
    "radar": (8, 6, 7, 6, "Trace mast pivot and dish motion back to its bearing."),
    "roboport": (9, 6, 7, 8, "Check robot clearance throughout doors and loading states."),
    "small-lamp": (4, 4, 2, 6, "Check lens and bulb geometry under dense placement."),
    "beacon": (7, 6, 5, 7, "Review shell, field indicator and nearby machine visibility."),
    "big-mining-drill": (10, 6, 8, 7, "Check head bearings, collector path and clearance of the rotating cutter."),
    "foundry": (10, 6, 7, 8, "Check feed and pour alignment, glow and heat shielding."),
    "electromagnetic-plant": (9, 6, 7, 8, "Trace drive support and separate busbars from coils."),
    "recycler": (8, 6, 7, 8, "Trace intake through cutters and align discharge."),
    "biochamber": (8, 6, 6, 6, "Check fan axis, duct connection and vessel visibility."),
    "biolab": (9, 6, 6, 7, "Check bellows contraction and membrane clearance."),
    "cryogenic-plant": (9, 6, 6, 7, "Check vessel ports, compressor and refrigeration cues."),
    "agricultural-tower": (9, 6, 7, 7, "Inspect crane reach, joint bearings and footprint."),
    "crusher": (7, 6, 7, 8, "Check rotating tooling contact and ejection path."),
    "asteroid-collector": (9, 6, 7, 7, "Check reach and folding connectors at full extension."),
    "thruster": (9, 6, 5, 7, "Check nozzle support, flow direction and heat shielding."),
    "cargo-bay": (7, 5, 3, 8, "Ensure panel continuity across wall and corner variants."),
    "space-platform-hub": (10, 6, 5, 6, "Check ramp and cargo interfaces against extensions."),
    "rocket-silo": (10, 6, 7, 6, "Check door rails, launch opening and adjacent supports."),
    "rail-signal": (5, 5, 3, 8, "Verify light readability and placement against track."),
    "rail-chain-signal": (5, 5, 3, 8, "Verify signal distinction at distance."),
    "train-stop": (8, 6, 6, 7, "Check indicator positions and vehicle clearances."),
    "locomotive": (9, 6, 7, 7, "Check axle location, wheel roll and coupler clearances."),
    "cargo-wagon": (7, 5, 5, 8, "Check shared bogie alignment and coupler clearance."),
    "fluid-wagon": (7, 5, 5, 8, "Check pump mating points, bogies and couplers."),
    "arithmetic-combinator": (5, 5, 3, 8, "Check terminal and signal representation."),
    "decider-combinator": (5, 5, 3, 8, "Keep indicator and wire terminals distinguishable."),
    "constant-combinator": (5, 5, 3, 8, "Check housing orientation and socket contrast."),
    "programmable-speaker": (5, 5, 3, 6, "Check horn shape at gameplay distance."),
}
FIRST = ("assembling-machine-1", "pumpjack", "electric-furnace", "steam-engine", "centrifuge")
WEIGHTS = (25, 20, 20, 15, 15, 5)
STATIC = "placeholders"


def sample_counts(local):
    """Only report aggregate prototype counts. Same location in different saves is distinct."""
    paths = [ROOT / "client/data/menu_world.json"]
    paths.extend(sorted((local / "art-src/notes/stability/backdrop-default").glob("owner-backdrop-*.json.gz")))
    samples = []
    seen = set()
    for path in paths:
        messages = read_snapshot(path)["messages"]
        protos = {int(p[0]): p[1] for msg in messages if msg["t"] == "protos" for p in msg["l"]}
        placements = frozenset((protos[int(r[1])], r[0], r[2], r[3])
                               for msg in messages if msg["t"] == "ents" for r in msg["e"])
        if placements and placements not in seen:
            seen.add(placements)
            samples.append(Counter(r[0] for r in placements))
    return samples


def generators():
    """Verify direct registrations without importing Blender. Resolve the loop-built families separately."""
    result = {}
    for source in sorted(MODELS.glob("*.py")):
        for key in re.findall(r'(?<!\w)model\(\s*"([a-z0-9-]+)"\s*\)', source.read_text(encoding="utf-8")):
            result[key] = source.name
    return result


FAMILIES = [
    (r"^cliff-", "nature/cliffs.py"),
    (r"^(tree-|dead-|dry-)", "nature/trees.py"),
    (r"^(calcite|tungsten-ore|iron-ore|copper-ore|stone$|stone-(rich|sparse)|coal|uranium-ore)", "nature/rocks.py"),
    (r"-asteroid$", "space_platform.py"),
    (r"-valve$", "circuits.py"),
    (r"^legacy-", "placeholders.py"),
    (r"^(elevated-)?(half-diagonal|straight|curved)-rail", "rails.py"),
    (r"^burner-mining-drill", "machines.py"),
    (r"^pumpjack|^chemical-plant", "oil.py"),
    (r"^boiler", "power.py"),
    (r"^pipe-|^offshore-pump", "fluids.py"),
    (r"^heat-pipe-", "nuclear.py"),
    (r"(pentapod|stomper-shell)$|^gleba-spawner", "gleba_pentapods_old.py"),  # (the present ones name gleba_pentapods.py themselves)
    (r"^demolisher-corpse-", "model_art/demolisher_remains.py"),
    (r"^vulcanus-chimney|^fulgoran-ruin-", "space_nature.py"),
]
PACK_SOURCE = {
    "Zenith.zip": "Vasillo / artist export, permission only",
    "Cozy": "stylized/build_cozy_pack.py",
    "fue5": "fue5.py / adapted FUE5",
    "wube3dp": "wube.py / adapted print",
}


def source_for(pack, name, generator, sources):
    if pack != STATIC:
        return PACK_SOURCE.get(pack, "external GLB / verify owner")
    if "tools/models/" in generator and "noblender" not in generator:
        return generator.split("tools/models/")[-1]
    key = re.sub(r"-(east|south|west|old)$", "", name)
    if key in sources:
        return sources[key]
    return next((file for pattern, file in FAMILIES if re.search(pattern, key)), "verify generator")


def read_header(stream):
    magic, version, _, size, kind = struct.unpack("<4sIII4s", stream.read(20))
    if (magic, version, kind) != (b"glTF", 2, b"JSON"):
        raise ValueError("GLB 2 with a JSON header expected")
    return json.loads(stream.read(size))


def files(local):
    for pack in sorted((ROOT / "client/assets/models/packs").iterdir()) + sorted((local / "models").glob("*")):
        if pack.is_dir():
            for file in sorted(pack.rglob("*.glb")):
                with file.open("rb") as stream:
                    yield pack.name, file.relative_to(pack), read_header(stream)
        elif pack.suffix == ".zip":
            with zipfile.ZipFile(pack) as zip_file:
                for member in sorted(zip_file.namelist()):
                    if member.lower().endswith(".glb"):
                        with zip_file.open(member) as stream:
                            yield pack.name, Path(member), read_header(stream)


def scene_nodes(doc):
    stack = list(doc["scenes"][doc.get("scene", 0)]["nodes"])
    while stack:
        node = doc["nodes"][stack.pop()]
        stack.extend(node.get("children", []))
        yield node


def materials(doc, primitives):
    """Count mapped material slots. Presence does not certify a map's quality or intent."""
    ids = {p["material"] for p in primitives if "material" in p}
    slots = [doc["materials"][i] for i in sorted(ids)]
    pbr = [m.get("pbrMetallicRoughness", {}) for m in slots]
    channels = dict(
        albedo=sum("baseColorTexture" in m for m in pbr),
        mr=sum("metallicRoughnessTexture" in m for m in pbr),
        ao=sum("occlusionTexture" in m for m in slots),
        normal=sum("normalTexture" in m for m in slots),
        emission=sum(any(m.get("emissiveFactor", [])) or "emissiveTexture" in m for m in slots),
        double_sided=sum(m.get("doubleSided", False) for m in slots),
    )
    flags = []
    if any("material" not in p for p in primitives):
        flags.append("default material")
    if any("NORMAL" not in p["attributes"] for p in primitives):
        flags.append("no vertex normals on some surfaces")
    if any("TEXCOORD_0" not in p["attributes"] for p in primitives) and any(channels[k] for k in ("albedo", "mr", "normal", "ao")):
        flags.append("check UV0 coverage")
    if any(m.get("normalTexture", {}).get("index", -1) == p.get("baseColorTexture", {}).get("index", -2)
           for m, p in zip(slots, pbr)):
        flags.append("normal references albedo")
    for k in ("albedo", "mr", "ao", "normal"):
        if channels[k] < len(ids):
            flags.append(f"{k} map partial" if channels[k] else f"no {k} map")
    image_bytes = sum(doc["bufferViews"][img["bufferView"]]["byteLength"] for img in doc.get("images", []) if "bufferView" in img)
    return dict(materials=len(ids), **channels, images=len(doc.get("images", [])), image_bytes=image_bytes,
                material_review=" / ".join(flags))


def placement(name, section, lo, hi, tris, rotated):
    if section == "items":
        return checks.check_item(name, lo, hi, tris, rotated, {name})
    if section == "decoratives":
        return checks.check_decorative(name, lo, hi, tris, rotated, {name})
    flags = ["root transform"] if rotated else []
    spec = specs.SPECS.get(name)
    if not spec:
        return flags + ["no footprint spec"]
    if not -spec.get("sink", 0) - specs.GROUND_TOLERANCE <= lo[1] <= spec.get("lift", 0) + specs.GROUND_TOLERANCE:
        flags.append("ground")
    for axis, box, fill in zip((0, 2), spec["size"], spec.get("fill", specs.DEFAULT_FILL)):
        size = hi[axis] - lo[axis]
        if not box * fill <= size <= box + spec.get("overhang", specs.OVERHANG):
            flags.append("extent " + "xyz"[axis])
        if abs((lo[axis] + hi[axis]) / 2) > spec.get("centre", specs.CENTRE_TOLERANCE) * max(1, box):
            flags.append("origin " + "xyz"[axis])
    if tris > spec["budget"]:
        flags.append("over project budget")
    return flags


def inventory(local):
    sources = generators()
    for pack, path, doc in files(local):
        name = path.stem
        section = path.parent.name or "entity"
        lo, hi, tris, rotated = checks.measure(doc)
        flags = placement(name, section, lo, hi, tris, rotated)
        primitives, parts = [], []
        for node in scene_nodes(doc):
            if "mesh" in node:
                primitives.extend(doc["meshes"][node["mesh"]]["primitives"])
            if node.get("name", "").startswith("anim_"):
                parts.append(node["name"])
        generator = doc["asset"].get("generator", "")
        source = source_for(pack, name, generator, sources)
        editable = pack == STATIC and source != "wube.py" and source != "verify generator"
        yield dict(
            pack=pack, file=path.as_posix(), category=section, model=name,
            source=source, generator=generator, treatment="procedural" if editable else "preserve",
            triangles=tris, vertices=sum(doc["accessors"][p["attributes"]["POSITION"]]["count"] for p in primitives),
            surfaces=len(primitives), **materials(doc, primitives), named_parts=len(parts), parts=" / ".join(parts),
            clips=len(doc.get("animations", [])), skins=len(doc.get("skins", [])),
            width=round(hi[0] - lo[0], 4), height=round(hi[1] - lo[1], 4), depth=round(hi[2] - lo[2], 4),
            bottom=round(lo[1], 4), geometry_review=" / ".join(flags),
        )


def target(name):
    sx, sz = specs.SPECS.get(name, {}).get("size", (3, 3))
    area = sx * sz
    if name in {"small-lamp", "heat-pipe", "rail-signal", "rail-chain-signal"}:
        return 800
    return 2500 if area <= 4 else 6000 if area <= 12 else 12000 if area <= 36 else 30000


def rank(rows, samples):
    counts = sum(samples, Counter())
    machines = {r["model"]: r for r in rows if r["pack"] == STATIC and r["category"] == "entity"
                and r["model"] in REVIEWS and r["treatment"] == "procedural"}
    highest = max([1] + [counts[name] for name in machines])
    ranked = []
    for name, r in machines.items():
        prominence, deficit, mechanical, reuse, note = REVIEWS[name]
        frequency = round(10 * log1p(counts[name]) / log1p(highest), 2)
        budget = target(name)
        cost = round(min(10, 7 * r["triangles"] / budget + 3 * r["surfaces"] / 8), 2)
        values = frequency, prominence, deficit, mechanical, cost, reuse
        priority = round(sum(w * x for w, x in zip(WEIGHTS, values)) / 10, 2)
        ranked.append(dict(
            rank=0, model=name, priority=priority, observed=counts[name],
            **{f"sample_{i}": sample[name] for i, sample in enumerate(samples, 1)},
            frequency=frequency, prominence=prominence, visual_deficit=deficit, mechanical=mechanical,
            inefficiency=cost, reuse=reuse, triangles=r["triangles"], target=budget,
            surfaces=r["surfaces"], source=r["source"], batch="001" if name in FIRST else "", note=note,
        ))
    ranked.sort(key=lambda r: (-r["priority"], r["model"]))
    for i, row in enumerate(ranked, 1):
        row["rank"] = i
    return ranked


def write_csv(path, rows):
    with path.open("w", encoding="utf-8-sig", newline="") as stream:
        writer = csv.DictWriter(stream, list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)


def summary(rows, ranked, samples):
    groups = Counter(r["pack"] for r in rows)
    samples_text = ", ".join(f"{sum(c.values()):,}" for c in samples)
    lines = [
        "# Zenith industrial model audit",
        "",
        f"**{len(rows):,} GLBs across {len(groups)} packs.** The [inventory](inventory.csv) counts every placed mesh in the active glTF scene, including animated children and repeated nodes. It excludes test fixtures, staging backups and generated derivatives outside the model packs.",
        "",
        "| Pack | GLBs | Entity files | Missing or partial map / data flag | Geometry or spec flag |",
        "| --- | ---: | ---: | ---: | ---: |",
    ]
    for pack, count in groups.items():
        subset = [r for r in rows if r["pack"] == pack]
        entities = sum(r["category"] == "entity" for r in subset)
        materials_count = sum(bool(r["material_review"]) for r in subset)
        geometry_count = sum(bool(r["geometry_review"]) for r in subset)
        lines.append(f"| {pack} | {count} | {entities} | {materials_count} | {geometry_count} |")
    lines.extend([
        "",
        "A flag is a review prompt. Missing textures can be deliberate on vertex-coloured or runtime-shaded models. Imported rigs can use transformed roots. Map columns count referenced material slots. Image bytes measure compressed payload. Surface counts precede renderer merging. The geometry check uses the project budgets, world-space accessor bounds, ground, centre, root and footprint tolerances from tools/models/specs.py. Square-model facing, moving bounds and sockets still need visual checks.",
        "",
        "## Ownership and runtime",
        "",
        "- The built-in Placeholders pack contains procedural GLBs. The source column points to family generators in tools/models using registration names, generator tags and variant rules. build.py and noblender.py generate meshes, then bake_pbr.py makes atlases. Preserve any Wube-tagged files even inside Placeholders.",
        "- FUE5 and Wube3DP are separate adaptations. Zenith.zip is the artist's protected pack, including both electric drill versions and the inserter family. Preserve these files. The optional Cozy pack has a separate generator. No source .blend files are tracked for the five baseline machines.",
        "- model_packs.gd normally prioritises the placeholder assemblers and resolves other built-ins FUE5, Wube3DP, Placeholders, then Factorio. Installed packs, family choices, disabled entries and overrides change this. AM1 also exists in Wube3DP. Always use explicit paths when rebuilding. The study compares the placeholder GLBs only.",
        "- model_library.gd binds base colour, occlusion, metallic-roughness, normal and activity emission. The five baselines already use albedo, packed ORM and normal maps. Focus on correct surface response and location of wear. Check shell rims, bearing grease, thermal zones and moving rods at rest and at full speed.",
        "- anim.gd drives named parts. model_skin.gd bakes supported skeletal clips for shader playback. model_lods.gd simplifies bodies and shadow casters while animated parts retain their resolution. inserter_arms.gd follows hand samples. sprite_standins.gd provides runtime cards before the box fallback. These runtime paths have no one-to-one GLB count.",
        "",
        "## Priority and first selection",
        "",
        f"The [ranking](backlog.csv) covers {len(ranked)} industrial placeholder families. It uses {len(samples)} real player snapshots with {samples_text} placements respectively ({sum(sum(c.values()) for c in samples):,} total). The first is the bundled Space Age menu scene, followed by any available local player backdrops. Repeated placement records within a scene and duplicate scenes are removed. The mock stress fixture is excluded. A zero means absent from this sample. No worldwide usage inference is warranted.",
        "",
        "Each criterion ranges from 0 to 10. Observed frequency (25%) uses log(1 + count) relative to the most frequent candidate. Prominence (20%), visual deficit (20%), mechanical urgency (15%) and shared-part reuse (5%) are provisional editorial estimates. Geometry pressure (15%) is capped at ten and combines seven times the triangle-to-target ratio with three times the surface count divided by eight. Targets follow component and footprint classes in audit.py. High scores mean high priority. Inspection prompts outside the first batch await detailed visual review.",
        "",
        "Batch 001 combines the requested eligible benchmarks with the steam engine's broken power path and the centrifuge's costly drum details. The choice samples distinct mechanisms and materials. The ranked queue remains independent of that choice.",
        "",
        "| Rank | Model | Priority | Observed | Tris | Batch | Finding or inspection |",
        "| ---: | --- | ---: | ---: | ---: | --- | --- |",
    ])
    for r in ranked:
        lines.append("| {rank} | {model} | {priority:.2f} | {observed} | {triangles:,} | {batch} | {note} |".format(**r))
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--local", type=Path, default=ROOT, help="checkout containing installed packs and player backdrops")
    parser.add_argument("--out", type=Path, help="private report directory")
    args = parser.parse_args()
    out = args.out or args.local / "art-src/model-review/audit"
    out.mkdir(parents=True, exist_ok=True)
    samples = sample_counts(args.local)
    rows = list(inventory(args.local))
    ranked = rank(rows, samples)
    write_csv(out / "inventory.csv", rows)
    write_csv(out / "backlog.csv", ranked)
    (out / "audit.md").write_text(summary(rows, ranked, samples), encoding="utf-8")
    print(f"{len(rows)} models, {len(ranked)} ranked families, {len(samples)} player scenes")
    for r in ranked:
        if r["batch"]:
            print(f"#{r['rank']} {r['model']} {r['priority']:.2f}")


if __name__ == "__main__":
    main()
