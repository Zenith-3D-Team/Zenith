"""Master exporter for all 168 Foundry 3D placeholder items (not in Zenith.zip).

Imports all 25 item modules across Waves 1-5, verifies exact 168-item count, and
exports every GLB into `model-packs/foundry/items/<name>.glb` using the current
calibrated `item_forge.py` exposure settings.

Usage:
    python tools/model_art/items/build_items.py
    python tools/model_art/items/build_items.py --wave 1
    python tools/model_art/items/build_items.py --only battery satellite
"""
from __future__ import annotations

import argparse
import importlib
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"

WAVES = {
    1: [
        "items_science",
        "items_modules",
        "items_fuels",
        "items_intermediates_a",
        "items_intermediates_b",
    ],
    2: [
        "items_asteroids",
        "items_space_vulcanus_fulgora",
        "items_space_high_tech",
        "items_gleba_bio",
        "items_gleba_produce",
    ],
    3: [
        "items_ammo_shells",
        "items_capsules",
        "items_defense_mini",
        "items_tiles_a",
        "items_tiles_b",
    ],
    4: [
        "items_belts_mini",
        "items_splitters_inserters_mini",
        "items_chests_mini",
        "items_bots_robo_mini",
        "items_circuits_mini",
    ],
    5: [
        "items_prod_a_mini",
        "items_prod_b_mini",
        "items_power_mini",
        "items_poles_fluids_mini",
        "items_rails_trains_mini",
    ],
}

EXPECTED_TOTAL = 168


def collect_builders(wave_nums):
    builders = {}
    for w in wave_nums:
        for mod_name in WAVES[w]:
            mod = importlib.import_module(mod_name)
            for name, fn in mod.BUILDERS.items():
                if name in builders:
                    raise SystemExit(f"Duplicate item builder: {name} (in {mod_name})")
                builders[name] = (w, mod_name, fn)
    return builders


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--wave", type=int, nargs="*", choices=sorted(WAVES), help="Export only selected wave(s).")
    ap.add_argument("--only", nargs="*", help="Export only selected item name(s).")
    ap.add_argument("--out", type=Path, default=OUT_DIR)
    args = ap.parse_args()

    wave_nums = args.wave if args.wave else sorted(WAVES)
    builders = collect_builders(wave_nums)
    if not args.wave and not args.only and len(builders) != EXPECTED_TOTAL:
        raise SystemExit(f"Expected {EXPECTED_TOTAL} items, found {len(builders)}")

    targets = sorted(builders)
    if args.only:
        missing = [nm for nm in args.only if nm not in builders]
        if missing:
            raise SystemExit(f"Unknown item(s): {', '.join(missing)}")
        targets = list(args.only)

    args.out.mkdir(parents=True, exist_ok=True)
    max_tris = 0
    total_bytes = 0
    for nm in targets:
        _w, _mod_name, fn = builders[nm]
        model = fn()
        out_path = args.out / f"{nm}.glb"
        st = model.save(out_path, strict_size=True)
        kb = out_path.stat().st_size / 1024.0
        max_tris = max(max_tris, st["tris"])
        total_bytes += out_path.stat().st_size
        sx, sz, h = st["size"]
        print(
            f"{nm:32s} tris={st['tris']:3d} sw={st['swatches']:2d} "
            f"mats={st['mats']} {sx:.3f}x{sz:.3f}x{h:.3f} {kb:5.1f} KB"
        )
    print(f"Exported {len(targets)} item GLBs ({total_bytes / (1024 * 1024):.2f} MB total, max tris={max_tris})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
