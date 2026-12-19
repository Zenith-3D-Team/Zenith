"""Composite clean Factorio 2.1 HR entity references from a local Factorio install."""
import argparse
import os
from pathlib import Path
import re
from PIL import Image


def find_factorio_data(explicit=None):
    """Discover local Factorio data directory without hardcoding machine paths in callers."""
    if explicit:
        p = Path(explicit)
        if p.is_dir():
            return p
    env = os.environ.get("FACTORIO_DATA")
    if env and Path(env).is_dir():
        return Path(env)
    vdf = Path(r"C:\Program Files (x86)\Steam\steamapps\libraryfolders.vdf")
    if vdf.is_file():
        for m in re.finditer(r'"path"\s+"([^"]+)"', vdf.read_text(encoding="utf-8", errors="replace")):
            cand = Path(m.group(1).replace("\\\\", "\\")) / "steamapps" / "common" / "Factorio" / "data"
            if cand.is_dir():
                return cand
    for drive in "CDEFGHI":
        for sub in ("Factorio/data", "SteamLibrary/steamapps/common/Factorio/data", "Games/Factorio/data"):
            cand = Path(f"{drive}:/{sub}")
            if cand.is_dir():
                return cand
    raise SystemExit("Factorio data folder not found. Pass --factorio-data <path/to/Factorio/data>.")


def parse_sprite_lua(png_path):
    """Read companion .lua sprite sheet metadata generated beside Space Age HR assets."""
    lua_path = png_path.with_suffix(".lua")
    if not lua_path.is_file():
        return None
    text = lua_path.read_text(encoding="utf-8", errors="replace")
    w = int(re.search(r"width\s*=\s*(\d+)", text).group(1))
    h = int(re.search(r"height\s*=\s*(\d+)", text).group(1))
    ll_m = re.search(r"line_length\s*=\s*(\d+)", text)
    ll = int(ll_m.group(1)) if ll_m else 1
    sh_m = re.search(r"shift\s*=\s*util\.by_pixel\(\s*([-0-9.]+)\s*,\s*([-0-9.]+)\s*\)", text)
    sx, sy = (float(sh_m.group(1)), float(sh_m.group(2))) if sh_m else (0.0, 0.0)
    return dict(w=w, h=h, ll=ll, sx=sx, sy=sy)


def extract_frame(fac_data, rel, w=None, h=None, ll=1, sx=0.0, sy=0.0, idx=0):
    """Crop one frame from a Factorio HR sprite sheet with its HR pixel shift."""
    png_path = fac_data / rel
    if not png_path.is_file():
        raise FileNotFoundError(f"Missing Factorio graphic: {png_path}")
    meta = parse_sprite_lua(png_path)
    if meta:
        w = w or meta["w"]
        h = h or meta["h"]
        ll = meta["ll"] if ll == 1 else ll
        if sx == 0.0 and sy == 0.0:
            sx, sy = meta["sx"], meta["sy"]
    im = Image.open(png_path).convert("RGBA")
    if w is None or h is None:
        w, h = im.size
    col = idx % max(1, ll)
    row = idx // max(1, ll)
    box = (col * w, row * h, (col + 1) * w, (row + 1) * h)
    return im.crop(box), (sx, sy)


def composite_layers(fac_data, layers, size=1100, pad=24, bg=(24, 26, 25)):
    """Composite ordered (rel, kwargs) layers onto a centered dark background."""
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    cx = cy = size // 2
    for rel, opts in layers:
        frame, (sx, sy) = extract_frame(fac_data, rel, **opts)
        dx = round(cx + sx * 2.0 - frame.width / 2.0)
        dy = round(cy + sy * 2.0 - frame.height / 2.0)
        layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        layer.paste(frame, (dx, dy))
        canvas = Image.alpha_composite(canvas, layer)
    bbox = canvas.getbbox()
    if not bbox:
        return Image.new("RGB", (256, 256), bg)
    x0 = max(0, bbox[0] - pad)
    y0 = max(0, bbox[1] - pad)
    x1 = min(size, bbox[2] + pad)
    y1 = min(size, bbox[3] + pad)
    cropped = canvas.crop((x0, y0, x1, y1))
    side = max(cropped.width, cropped.height)
    out = Image.new("RGB", (side, side), bg)
    rgb = Image.new("RGBA", cropped.size, (*bg, 255))
    rgb.alpha_composite(cropped)
    out.paste(rgb.convert("RGB"), ((side - cropped.width) // 2, (side - cropped.height) // 2))
    return out


# Recipes mirror Factorio 2.1 entity prototype layer stacking (shadows excluded).
RECIPES = {
    "nuclear-reactor": {
        "north": [
            ("base/graphics/entity/nuclear-reactor/reactor-pipes.png", dict(w=320, h=316, sx=-1, sy=-5)),
            ("base/graphics/entity/nuclear-reactor/reactor.png", dict(w=302, h=318, sx=-5, sy=-7)),
        ],
    },
    "accumulator": {
        "north": [
            ("base/graphics/entity/accumulator/accumulator.png", dict(w=130, h=189, sx=0, sy=-11)),
        ],
    },
    "solar-panel": {
        "north": [
            ("base/graphics/entity/solar-panel/solar-panel.png", dict(w=230, h=224, sx=-3, sy=3.5)),
        ],
    },
    "medium-electric-pole": {
        d: [("base/graphics/entity/medium-electric-pole/medium-electric-pole.png",
             dict(w=84, h=252, ll=4, sx=3.5, sy=-44, idx=i))]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    "big-electric-pole": {
        d: [("base/graphics/entity/big-electric-pole/big-electric-pole.png",
             dict(w=148, h=312, ll=4, sx=0, sy=-51, idx=i))]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    "substation": {
        d: [("base/graphics/entity/substation/substation.png",
             dict(w=138, h=270, ll=4, sx=0, sy=-31, idx=i))]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    "storage-tank": {
        d: [("base/graphics/entity/storage-tank/storage-tank.png",
             dict(w=219, h=235, ll=2, sx=-0.25, sy=-1.25, idx=i % 2))]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    "offshore-pump": {
        "north": [("base/graphics/entity/offshore-pump/offshore-pump_North.png",
                   dict(w=90, h=162, ll=8, sx=-1, sy=-15, idx=0))],
        "east": [("base/graphics/entity/offshore-pump/offshore-pump_East.png",
                  dict(w=124, h=102, ll=8, sx=15, sy=-2, idx=0))],
        "south": [("base/graphics/entity/offshore-pump/offshore-pump_South.png",
                   dict(w=92, h=192, ll=8, sx=-1, sy=0, idx=0))],
        "west": [("base/graphics/entity/offshore-pump/offshore-pump_West.png",
                  dict(w=124, h=102, ll=8, sx=-15, sy=-2, idx=0))],
    },
    "beacon": {
        "north": [
            ("base/graphics/entity/beacon/beacon-bottom.png", dict(w=212, h=192, sx=0.5, sy=1)),
            ("base/graphics/entity/beacon/beacon-top.png", dict(w=96, h=140, sx=3, sy=-19)),
        ],
    },
    "roboport": {
        "north": [
            ("base/graphics/entity/roboport/roboport-base.png", dict(w=228, h=277, sx=2, sy=-2.25)),
            ("base/graphics/entity/roboport/roboport-door-up.png", dict(w=97, h=38, ll=16, sx=-0.25, sy=-39.5, idx=0)),
            ("base/graphics/entity/roboport/roboport-door-down.png", dict(w=97, h=41, ll=16, sx=-0.25, sy=-19.75, idx=0)),
        ],
    },
    "cryogenic-plant": {
        "north": [
            ("space-age/graphics/entity/cryogenic-plant/cryogenic-plant-main.png", dict()),
            ("space-age/graphics/entity/cryogenic-plant/cryogenic-plant-anim1-base.png", dict(idx=0)),
            ("space-age/graphics/entity/cryogenic-plant/cryogenic-plant-anim2-base.png", dict(idx=0)),
            ("space-age/graphics/entity/cryogenic-plant/cryogenic-plant-anim4-base.png", dict(idx=0)),
            ("space-age/graphics/entity/cryogenic-plant/cryogenic-plant-anim5-base.png", dict(idx=0)),
            ("space-age/graphics/entity/cryogenic-plant/cryogenic-plant-anim6-base.png", dict(idx=0)),
            ("space-age/graphics/entity/cryogenic-plant/cryogenic-plant-glass.png", dict()),
        ],
    },
    "biochamber": {
        d: [
            (f"space-age/graphics/entity/biochamber/biochamber-pipes-{d}-1.png", dict()),
            (f"space-age/graphics/entity/biochamber/biochamber-pipes-{d}-2.png", dict()),
            ("space-age/graphics/entity/biochamber/biochamber.png", dict()),
            ("space-age/graphics/entity/biochamber/biochamber-animation.png", dict(idx=0)),
            ("space-age/graphics/entity/biochamber/biochamber-animation-dome.png", dict(idx=0)),
        ]
        for d in ("north", "east", "south", "west")
    },
    "big-mining-drill": {
        d: [
            (f"space-age/graphics/entity/big-mining-drill/{cap}/big-mining-drill-{tag}-support.png", dict(idx=0)),
            (f"space-age/graphics/entity/big-mining-drill/{cap}/big-mining-drill-{tag}-still.png", dict(idx=0)),
            (f"space-age/graphics/entity/big-mining-drill/{cap}/big-mining-drill-{tag}-wheels.png", dict(idx=0)),
            (f"space-age/graphics/entity/big-mining-drill/{cap}/big-mining-drill-{tag}-still-front.png", dict(idx=0)),
            (f"space-age/graphics/entity/big-mining-drill/{cap}/big-mining-drill-{tag}-top.png", dict(idx=0)),
        ]
        for d, cap, tag in (("north", "North", "N"), ("east", "East", "E"),
                            ("south", "South", "S"), ("west", "West", "W"))
    },
    "asteroid-collector": {
        d: [
            ("space-age/graphics/entity/asteroid-collector/asteroid-collector-bottom.png", dict(idx=i)),
            ("space-age/graphics/entity/asteroid-collector/asteroid-collector-middle.png", dict(idx=i)),
            (f"space-age/graphics/entity/asteroid-collector/asteroid-collector-top-{d}-base.png", dict(idx=0)),
            (f"space-age/graphics/entity/asteroid-collector/asteroid-collector-top-{d}-anim.png", dict(idx=0)),
        ]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    # Batch 008: Circuits & Signals
    "arithmetic-combinator": {
        d: [("base/graphics/entity/combinator/arithmetic-combinator.png",
             dict(w=144, h=124, ll=4, sx=0.5, sy=7.5, idx=i))]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    "decider-combinator": {
        d: [("base/graphics/entity/combinator/decider-combinator.png",
             dict(w=156, h=132, ll=4, sx=0.5, sy=7.5, idx=i))]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    "constant-combinator": {
        d: [("base/graphics/entity/combinator/constant-combinator.png",
             dict(w=114, h=102, ll=4, sx=0.0, sy=5.0, idx=i))]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    "small-lamp": {
        "north": [
            ("base/graphics/entity/small-lamp/lamp.png", dict(w=83, h=70, sx=0.25, sy=3.0)),
            ("base/graphics/entity/small-lamp/lamp-light.png", dict(w=90, h=78, sx=0.0, sy=-7.0)),
        ],
    },
    "programmable-speaker": {
        "north": [
            ("base/graphics/entity/programmable-speaker/programmable-speaker.png",
             dict(w=59, h=178, sx=-2.25, sy=-39.5)),
        ],
    },
    # Batch 009: Space Age Industrial
    "crusher": {
        "north": [
            ("space-age/graphics/entity/crusher/crusher-vertical-integration.png", dict()),
            ("space-age/graphics/entity/crusher/crusher-vertical.png", dict(idx=0)),
        ],
        "east": [
            ("space-age/graphics/entity/crusher/crusher-horizontal-integration.png", dict()),
            ("space-age/graphics/entity/crusher/crusher-horizontal.png", dict(idx=0)),
        ],
    },
    "recycler": {
        d: [(f"recycler/graphics/entity/recycler/recycler-{tag}.png", dict(idx=0))]
        for d, tag in (("north", "N"), ("east", "E"), ("south", "S"), ("west", "W"))
    },
    # Batch 010: Space Age Orbital & Rail Stops
    "thruster": {
        "north": [
            ("space-age/graphics/entity/thruster/thruster-bckg.png", dict()),
            ("space-age/graphics/entity/thruster/thruster-pipe-connection-1.png", dict(w=384, h=832, sx=0.0, sy=95.0)),
            ("space-age/graphics/entity/thruster/thruster-1.png", dict(w=264, h=542, ll=8, sx=1.5, sy=-39.0, idx=0)),
        ],
    },
    "agricultural-tower": {
        "north": [
            ("space-age/graphics/entity/agricultural-tower/agricultural-tower-base.png", dict()),
            ("space-age/graphics/entity/agricultural-tower/agricultural-tower-anim.png", dict(idx=0)),
            ("space-age/graphics/entity/agricultural-tower/agricultural-tower-crane-1-1.png",
             dict(w=406, h=330, ll=8, sx=0.0, sy=-4.5, idx=0)),
        ],
    },
    "biolab": {
        "north": [
            ("space-age/graphics/entity/biolab/biolab-anim.png", dict(idx=0)),
            ("space-age/graphics/entity/biolab/biolab-lights.png", dict(idx=0)),
        ],
    },
    "train-stop": {
        d: [
            ("base/graphics/entity/train-stop/train-stop-bottom.png", dict(w=140, h=291, ll=4, sx=-0.5, sy=-26.75, idx=i)),
            ("base/graphics/entity/train-stop/train-stop-top.png", dict(w=312, h=306, ll=4, sx=0.5, sy=-50.5, idx=i)),
        ]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    # Batch 011: Orbital Hub, Cargo Bay & Rail/Heat Infra
    "space-platform-hub": {
        "north": [
            ("space-age/graphics/entity/cargo-hubs/hubs/platform-hub-0-A.png", dict()),
            ("space-age/graphics/entity/cargo-hubs/hubs/platform-hub-0-B.png", dict()),
            ("space-age/graphics/entity/cargo-hubs/hubs/platform-hub-0-C.png", dict()),
            ("space-age/graphics/entity/cargo-hubs/hubs/platform-hub-0-D.png", dict()),
            ("space-age/graphics/entity/cargo-hubs/hubs/platform-hub-1-A.png", dict()),
            ("space-age/graphics/entity/cargo-hubs/hubs/platform-hub-1-B.png", dict()),
            ("space-age/graphics/entity/cargo-hubs/hubs/platform-hub-1-C.png", dict()),
            ("space-age/graphics/entity/cargo-hubs/hubs/platform-hub-2.png", dict()),
            ("space-age/graphics/entity/cargo-hubs/hubs/platform-hub-3.png", dict()),
        ],
    },
    "cargo-bay": {
        "north": [
            ("space-age/graphics/entity/cargo-hubs/bays/platform-cargo-bay-3.png", dict()),
            ("space-age/graphics/entity/cargo-hubs/bays/shared-cargo-bay-0.png", dict()),
            ("space-age/graphics/entity/cargo-hubs/bays/shared-cargo-bay-emission.png", dict()),
        ],
    },
    "rail-signal": {
        d: [
            ("base/graphics/entity/rail-signal/rail-signal-metals.png", dict(idx=i)),
            ("base/graphics/entity/rail-signal/rail-signal.png", dict(idx=i * 3)),
        ]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    "rail-chain-signal": {
        d: [
            ("base/graphics/entity/rail-chain-signal/rail-chain-signal-metals.png", dict(idx=i)),
            ("base/graphics/entity/rail-chain-signal/rail-chain-signal.png", dict(idx=i * 4)),
        ]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    "heat-pipe": {
        "north": [("base/graphics/entity/heat-pipe/heat-pipe-straight-vertical-1.png", dict(w=64, h=64))],
        "east": [("base/graphics/entity/heat-pipe/heat-pipe-straight-horizontal-1.png", dict(w=64, h=64))],
        "south": [("base/graphics/entity/heat-pipe/heat-pipe-t-up-1.png", dict(w=64, h=64))],
        "west": [("base/graphics/entity/heat-pipe/heat-pipe-t-1.png", dict(w=64, h=64))],
    },
    # Batch 012 — Wube3DP core replacements
    "wooden-chest": {
        "north": [("base/graphics/entity/wooden-chest/wooden-chest.png", dict(w=62, h=72, sx=0, sy=-2))],
    },
    "iron-chest": {
        "north": [("base/graphics/entity/iron-chest/iron-chest.png", dict(w=66, h=76, sx=0, sy=-0.5))],
    },
    "steel-chest": {
        "north": [("base/graphics/entity/steel-chest/steel-chest.png", dict(w=64, h=80, sx=0, sy=-0.5))],
    },
    "small-electric-pole": {
        d: [("base/graphics/entity/small-electric-pole/small-electric-pole.png",
             dict(w=72, h=220, ll=4, sx=1.5, sy=-42.5, idx=i))]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    "stone-furnace": {
        "north": [("base/graphics/entity/stone-furnace/stone-furnace.png", dict(w=151, h=146, sx=-0.25, sy=6))],
    },
    # Batch 013 — Wube3DP logistic chests
    "active-provider-chest": {
        "north": [("base/graphics/entity/logistic-chest/active-provider-chest.png", dict(w=66, h=74, ll=7, sx=0, sy=-2, idx=0))],
    },
    "passive-provider-chest": {
        "north": [("base/graphics/entity/logistic-chest/passive-provider-chest.png", dict(w=66, h=74, ll=7, sx=0, sy=-2, idx=0))],
    },
    "storage-chest": {
        "north": [("base/graphics/entity/logistic-chest/storage-chest.png", dict(w=66, h=74, ll=7, sx=0, sy=-2, idx=0))],
    },
    "buffer-chest": {
        "north": [("base/graphics/entity/logistic-chest/buffer-chest.png", dict(w=66, h=74, ll=7, sx=0, sy=-2, idx=0))],
    },
    "requester-chest": {
        "north": [("base/graphics/entity/logistic-chest/requester-chest.png", dict(w=66, h=74, ll=7, sx=0, sy=-2, idx=0))],
    },
    # Batch 014 — Steel furnace + Fulgora & thermal power
    "steel-furnace": {
        "north": [("base/graphics/entity/steel-furnace/steel-furnace.png", dict(w=171, h=174, sx=-1.25, sy=2))],
    },
    "heating-tower": {
        "north": [
            ("space-age/graphics/entity/heating-tower/heating-tower-pipes.png", dict(idx=0)),
            ("space-age/graphics/entity/heating-tower/heating-tower-main.png", dict()),
        ],
    },
    "lightning-rod": {
        "north": [("space-age/graphics/entity/lightning-rod/lightning-rod.png", dict())],
    },
    "lightning-collector": {
        "north": [("space-age/graphics/entity/lightning-collector/lightning-collector.png", dict())],
    },
    "fusion-reactor": {
        "north": [("space-age/graphics/entity/fusion-reactor/fusion-reactor-main.png", dict())],
    },
    # Batch 015 — Fusion generator, cargo landing pad, selector combinator, display panel, power switch
    "fusion-generator": {
        d: [(f"space-age/graphics/entity/fusion-generator/{d}/fusion-generator-{d}.png", dict(idx=0))]
        for d in ("north", "east", "south", "west")
    },
    "cargo-landing-pad": {
        "north": [
            ("base/graphics/entity/cargo-hubs/hubs/planet-hub-0-A.png", dict()),
            ("base/graphics/entity/cargo-hubs/hubs/planet-hub-0-B.png", dict()),
            ("base/graphics/entity/cargo-hubs/hubs/planet-hub-0-C.png", dict()),
            ("base/graphics/entity/cargo-hubs/hubs/planet-hub-0-D.png", dict()),
            ("base/graphics/entity/cargo-hubs/hubs/planet-hub-1-A.png", dict()),
            ("base/graphics/entity/cargo-hubs/hubs/planet-hub-1-B.png", dict()),
            ("base/graphics/entity/cargo-hubs/hubs/planet-hub-1-C.png", dict()),
            ("base/graphics/entity/cargo-hubs/hubs/planet-hub-2.png", dict()),
            ("base/graphics/entity/cargo-hubs/hubs/planet-hub-3.png", dict()),
        ],
    },
    "selector-combinator": {
        d: [("base/graphics/entity/combinator/selector-combinator.png", dict(w=154, h=160, ll=4, sx=1.0, sy=-1.0, idx=i))]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    "display-panel": {
        d: [("base/graphics/entity/display-panel/display-panel.png", dict(w=128, h=128, ll=4, sx=0, sy=0, idx=i))]
        for i, d in enumerate(("north", "east", "south", "west"))
    },
    "power-switch": {
        "north": [("base/graphics/entity/power-switch/power-switch.png", dict(w=168, h=138, ll=2, sx=-3, sy=2, idx=0))],
    },
}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("models", nargs="+", choices=sorted(RECIPES))
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--factorio-data", type=Path, help="Path to local Factorio/data")
    args = p.parse_args()
    fac = find_factorio_data(args.factorio_data)
    for name in args.models:
        folder = args.out / name
        folder.mkdir(parents=True, exist_ok=True)
        for direction, layers in RECIPES[name].items():
            img = composite_layers(fac, layers)
            out_path = folder / f"ref-{direction}.png"
            img.save(out_path)
            print(f"Saved {out_path} ({img.size})")


if __name__ == "__main__":
    main()
