#!/usr/bin/env python3
"""Belts, lanes and items by ring and by chunk round a spot: what a belt simulation of a given radius would hold,
for the full square the bridge's belt scan walks (every chunk the square touches, belt_sim_scan.lua scan_step)
against only the chunks a client subscribes (W0 of the belt full-view simulation plan, `--belt-fullsim`).

    python tools/belt_ring_census.py --mock-busy --spot 0,160 --spot -3,0.5
    python tools/belt_ring_census.py --rcon-port 36542 --password-file <file> --spot -62,-26 --radius 448
        [--dump census.json] [--json out.json] [--md out.md]
    python tools/belt_ring_census.py --from census.json --spot -62,-26 --view 5 --subs cone

Sources (one of):
  --mock-busy        tools/mock_server.py's --busy factory (12,000 empty belts) plus its --belt-field (40x30 full
                     belts; --belt-field 0x0 for none), built in this process; no server.
  --rcon-port        a running server (use a copy of a save: it uses /sc): every transport-belt, underground,
                     splitter, loader, linked belt and lane splitter in the largest square, one RCON call per row
                     of chunks, with its transport lines (get_max_transport_line_index) and the items on them
                     (get_item_count) and their stacks (#line).
  --from FILE        a --dump written before (the same entity list, offline).

Rings are Chebyshev distance from the spot (max(|dx|, |dy|), the bridge's ring), floored to a tile. For each
--radii radius: the full square (belts with ring < r in the chunks the square touches) and the subscribed part
(the same belts, only in chunks the client subscribes: --subs disc = the chunk disc of --view chunks, the
client's square streaming; square = a (2v+1)^2 square, belt_bench.py's `sub`; cone = the camera cone's disc of
round(view x 1.6) chunks with its 2-chunk collar and a forward wedge of --cone-deg facing --facing, a model of
world.gd's cone streaming). The plan's distance bands (64 tiles, then 48 wide, each doubling the period) get
their share of lanes and the checks an update they would cost against band 0 (unthinned: every lane every
update).
"""

import argparse
import json
import math
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

# Entity kinds (the dump's third number).
KINDS = {1: "transport-belt", 2: "underground-belt", 3: "splitter", 4: "loader", 5: "linked-belt", 6: "lane-splitter"}
TYPE_CODE = {"transport-belt": 1, "underground-belt": 2, "splitter": 3, "loader": 4, "loader-1x1": 4,
             "linked-belt": 5, "lane-splitter": 6}
DEFAULT_RADII = (64, 112, 128, 160, 192, 256, 320, 440, 448)
# The plan's band table (section 1): fs_near 64, fs_band 48, fs_growth 2, the last band reaching 640.
FS_NEAR, FS_BAND, FS_GROWTH, FS_LAST = 64, 48, 2.0, 640
CONE_REACH_MULT, CONE_COLLAR = 1.6, 2  # client/scripts/world/view_priority.gd


def chunk_of(x, y):
    return (math.floor(x / 32), math.floor(y / 32))


def ring_of(x, y, spot):
    return math.floor(max(abs(x - spot[0]), abs(y - spot[1])))


def square_chunks(spot, r):
    """The chunks the bridge's square of radius r round spot touches (belt_sim_scan.lua scan_step)."""
    x0, x1 = math.floor((spot[0] - r) / 32), math.floor((spot[0] + r) / 32)
    y0, y1 = math.floor((spot[1] - r) / 32), math.floor((spot[1] + r) / 32)
    return {(cx, cy) for cx in range(x0, x1 + 1) for cy in range(y0, y1 + 1)}


def subscribed_chunks(spot, view, mode="disc", facing=0.0, cone_deg=60.0):
    """The chunks a client at spot subscribes with view radius `view` chunks. facing: degrees clockwise from
    north (Factorio's -y) the camera looks; cone_deg: the wedge's half-angle (the FOV padded)."""
    c = chunk_of(*spot)
    out = set()
    if mode == "square":
        for dx in range(-view, view + 1):
            for dy in range(-view, view + 1):
                out.add((c[0] + dx, c[1] + dy))
        return out
    r = view if mode == "disc" else max(view, round(view * CONE_REACH_MULT))
    max_d2 = math.floor((r + 0.5) ** 2)
    fx, fy = math.sin(math.radians(facing)), -math.cos(math.radians(facing))
    cos_half = math.cos(math.radians(cone_deg))
    for dx in range(-r, r + 1):
        for dy in range(-r, r + 1):
            if dx * dx + dy * dy > max_d2:
                continue
            if mode == "cone" and max(abs(dx), abs(dy)) > CONE_COLLAR:
                n = math.hypot(dx, dy)
                if (dx * fx + dy * fy) / n < cos_half:
                    continue
            out.add((c[0] + dx, c[1] + dy))
    return out


def bands(last=FS_LAST, near=FS_NEAR, width=FS_BAND, growth=FS_GROWTH):
    """[(lo, hi, every)] of the plan's band table: band 0 0-near every update, then `width` wide bands each
    `growth` times slower, the 9th and later as one (448-640, every 512)."""
    out = [(0, near, 1)]
    lo, every = near, 1
    while lo < last:
        every *= growth
        if len(out) == 9:
            out.append((lo, last, every))
            break
        out.append((lo, lo + width, every))
        lo += width
    return out


def _zero():
    return {"belts": 0, "lanes": 0, "items": 0, "stacks": 0, "chunks": 0, "chunks_with_belts": 0}


def census(entities, spot, radii=DEFAULT_RADII, subs=None):
    """entities: [(x, y, kind, lanes, items, stacks)]. Returns {"radii": {r: {"full": {...}, "subscribed": {...}}},
    "bands": [...], "chunks": {(cx, cy): {...}}} for the spot. subs: the subscribed chunk set (None: none)."""
    subs = subs or set()
    rmax = max(radii)
    per_chunk = {}
    rings = []  # (ring, chunk, lanes, items, stacks)
    for x, y, _kind, lanes, items, stacks in entities:
        ring = ring_of(x, y, spot)
        if ring >= rmax:
            continue
        c = chunk_of(x, y)
        rings.append((ring, c, lanes, items, stacks))
        pc = per_chunk.setdefault(c, {"belts": 0, "lanes": 0, "items": 0, "stacks": 0})
        pc["belts"] += 1
        pc["lanes"] += lanes
        pc["items"] += items
        pc["stacks"] += stacks
    out = {}
    for r in sorted(radii):
        sq = square_chunks(spot, r)
        full, sub = _zero(), _zero()
        full["chunks"] = len(sq)
        sub["chunks"] = len(sq & subs)
        for ring, c, lanes, items, stacks in rings:
            if ring >= r or c not in sq:
                continue
            for agg, inside in ((full, True), (sub, c in subs)):
                if inside:
                    agg["belts"] += 1
                    agg["lanes"] += lanes
                    agg["items"] += items
                    agg["stacks"] += stacks
        full["chunks_with_belts"] = sum(1 for c in sq if c in per_chunk)
        sub["chunks_with_belts"] = sum(1 for c in sq & subs if c in per_chunk)
        out[r] = {"full": full, "subscribed": sub}
    band_rows = []
    for lo, hi, every in bands():
        row = {"lo": lo, "hi": hi, "every": every, "belts": 0, "lanes": 0, "items": 0, "lanes_subscribed": 0}
        for ring, c, lanes, items, _s in rings:
            if lo <= ring < hi:
                row["belts"] += 1
                row["lanes"] += lanes
                row["items"] += items
                if c in subs:
                    row["lanes_subscribed"] += lanes
        band_rows.append(row)
    return {"radii": out, "bands": band_rows, "chunks": per_chunk}


def band_checks(band_rows, upto, key="lanes"):
    """Checks an update over bands below `upto` tiles, with the band schedule and unthinned, as multiples of
    band 0's lanes: (thinned, unthinned)."""
    base = band_rows[0][key] or 1
    thin = sum(b[key] / b["every"] for b in band_rows if b["lo"] < upto)
    flat = sum(b[key] for b in band_rows if b["lo"] < upto)
    return thin / base, flat / base


# ---------------------------------------------------------------- sources

def mock_entities(belt_field="40x30"):
    sys.path.insert(0, str(ROOT / "tools"))
    import mock_server
    game = mock_server.MockGame(1, 0.0)
    game.build_busy_base()
    cols, rows = (int(v) for v in belt_field.lower().split("x"))
    if cols and rows:
        game.build_belt_field(cols, rows)
    items = {}
    if cols and rows:
        for _uid, _name, x, y in game.belt_field_items():
            k = (math.floor(x), math.floor(y))
            items[k] = items.get(k, 0) + 1
    out = []
    for e in game.entities.values():
        code = TYPE_CODE.get(e.name.replace("fast-", "").replace("express-", "").replace("turbo-", ""))
        if code is None:
            continue
        n = items.get((math.floor(e.x), math.floor(e.y)), 0)
        out.append((e.x, e.y, code, 2, n, n))
    return out


ENTITY_TYPES = '{"transport-belt","underground-belt","splitter","loader","loader-1x1","linked-belt","lane-splitter"}'
ROW_LUA = (
    "/sc local s = game.surfaces[{surface}] local T = {codes} local out = {{}} "
    "for _, e in pairs(s.find_entities_filtered{{area = {{{{{x0}, {y0}}}, {{{x1}, {y1}}}}}, type = {types}}}) do "
    "local n, it, st = e.get_max_transport_line_index(), 0, 0 "
    "for i = 1, n do local l = e.get_transport_line(i) it = it + l.get_item_count() "
    "local ok, k = pcall(function() return #l end) st = st + (ok and k or 0) end "
    "out[#out + 1] = math.floor(e.position.x * 2) .. ',' .. math.floor(e.position.y * 2) .. ',' .. "
    "(T[e.type] or 0) .. ',' .. n .. ',' .. it .. ',' .. st end "
    "rcon.print(#out .. ':' .. table.concat(out, ';'))")


def parse_row(text):
    """One row's reply: 'count:x2,y2,kind,lanes,items,stacks;...' -> [(x, y, kind, lanes, items, stacks)]."""
    text = text.strip().splitlines()[-1] if text.strip() else ""
    head, _, body = text.partition(":")
    out = []
    for part in body.split(";") if body else []:
        x2, y2, kind, lanes, items, stacks = (int(v) for v in part.split(","))
        out.append((x2 / 2, y2 / 2, kind, lanes, items, stacks))
    if head.strip().isdigit() and int(head) != len(out):
        raise ValueError(f"row reply cut short: {len(out)} of {head}")
    return out


def live_entities(rcon_run, spots, radius, surface="nauvis", log=print, span=6):
    """Every belt entity in the chunks the largest square round any spot touches, one call per chunk row."""
    chunks = set()
    for spot in spots:
        chunks |= square_chunks(spot, radius)
    rows = sorted({cy for _, cy in chunks})
    codes = "{" + ",".join(f'["{t}"]={c}' for t, c in TYPE_CODE.items()) + "}"
    rcon_run("/sc rcon.print(1)")  # (the first /sc in a save only warns about achievements)
    out = []
    for cy in rows:
        xs = sorted(cx for cx, y in chunks if y == cy)
        got = []
        for i in range(0, len(xs), span):  # (a reply is one RCON packet: a few chunks at a time)
            lua = ROW_LUA.format(surface=json.dumps(surface), codes=codes, types=ENTITY_TYPES,
                                 x0=xs[i] * 32, y0=cy * 32, x1=(xs[min(len(xs), i + span) - 1] + 1) * 32, y1=(cy + 1) * 32)
            got += parse_row(rcon_run(lua))
        out += got
        log(f"  row {cy}: {len(got)} belts")
    return dedupe(out)


def dedupe(entities):
    """One entry per entity: an area search finds an entity whose box crosses its edge in both blocks."""
    seen, out = set(), []
    for e in entities:
        if (e[0], e[1], e[2]) not in seen:
            seen.add((e[0], e[1], e[2]))
            out.append(e)
    return out


# ---------------------------------------------------------------- report

def report(spot, view, subs_mode, result):
    lines = [f"Spot {spot[0]:g},{spot[1]:g} (view {view}, subs {subs_mode})", "",
             "| radius | square chunks | belts | lanes | items | subscribed chunks | belts | lanes | items | lanes subs/full |",
             "|---|---|---|---|---|---|---|---|---|---|"]
    for r, v in result["radii"].items():
        f, s = v["full"], v["subscribed"]
        share = f"{s['lanes'] / f['lanes']:.0%}" if f["lanes"] else "-"
        lines.append(f"| {r} | {f['chunks']} | {f['belts']:,} | {f['lanes']:,} | {f['items']:,} | {s['chunks']} | "
                     f"{s['belts']:,} | {s['lanes']:,} | {s['items']:,} | {share} |")
    lines += ["", "| band | tiles | every | lanes | items | lanes subscribed |", "|---|---|---|---|---|---|"]
    for i, b in enumerate(result["bands"]):
        lines.append(f"| {i} | {b['lo']}-{b['hi']} | {b['every']:g} | {b['lanes']:,} | {b['items']:,} | {b['lanes_subscribed']:,} |")
    for upto in (448, 640):
        thin, flat = band_checks(result["bands"], upto)
        thin_s, flat_s = band_checks(result["bands"], upto, "lanes_subscribed")
        lines.append(f"\nChecks an update to {upto} tiles vs band 0: banded {thin:.1f}x, unthinned {flat:.1f}x "
                     f"(subscribed lanes only: {thin_s:.1f}x, {flat_s:.1f}x)")
    dense = sorted(result["chunks"].items(), key=lambda kv: -kv[1]["lanes"])[:5]
    lines.append("\nDensest chunks (lanes): " + ", ".join(f"{c[0]},{c[1]} {v['lanes']}" for c, v in dense))
    with_belts = [v["lanes"] for v in result["chunks"].values()]
    if with_belts:
        lines.append(f"Chunks with belts: {len(with_belts)}, lanes a chunk mean {sum(with_belts) / len(with_belts):.0f}")
    return "\n".join(lines)


def to_json(result):
    return {"radii": {str(r): v for r, v in result["radii"].items()}, "bands": result["bands"],
            "chunks": {f"{c[0]},{c[1]}": v for c, v in result["chunks"].items()}}


def parse_spot(text):
    x, y = text.split(",")
    return (float(x), float(y))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--mock-busy", action="store_true")
    src.add_argument("--rcon-port", type=int)
    src.add_argument("--from", dest="from_file")
    ap.add_argument("--belt-field", default="40x30", help="with --mock-busy: the belt field COLSxROWS (0x0: none)")
    ap.add_argument("--password-file", default=str(ROOT / "server" / "data" / "rcon-password.txt"))
    ap.add_argument("--surface", default="nauvis")
    ap.add_argument("--spot", action="append", type=parse_spot, help="x,y tiles (repeat for more)")
    ap.add_argument("--radius", type=int, default=0, help="largest radius read (default: the largest of --radii)")
    ap.add_argument("--radii", default=",".join(str(r) for r in DEFAULT_RADII))
    ap.add_argument("--view", type=int, default=5)
    ap.add_argument("--subs", choices=("disc", "square", "cone"), default="disc")
    ap.add_argument("--facing", type=float, default=0.0, help="cone: degrees clockwise from north")
    ap.add_argument("--cone-deg", type=float, default=60.0, help="cone: the wedge's half-angle")
    ap.add_argument("--dump", default="", help="write the entity list read (for --from)")
    ap.add_argument("--json", default="")
    ap.add_argument("--md", default="")
    a = ap.parse_args(argv)
    radii = tuple(sorted(int(r) for r in a.radii.split(",")))
    spots = a.spot or [(0.0, 0.0)]
    reach = max(a.radius, max(radii))
    if a.mock_busy:
        entities = mock_entities(a.belt_field)
    elif a.rcon_port:
        sys.path.insert(0, str(ROOT / "tools"))
        import rcon
        password = pathlib.Path(a.password_file).read_text().strip()
        entities = live_entities(lambda c: rcon.run(c, port=a.rcon_port, password=password, timeout=120.0),
                                 spots, reach, a.surface)
    else:
        entities = [tuple(e) for e in json.loads(pathlib.Path(a.from_file).read_text())["entities"]]
    if a.dump:
        pathlib.Path(a.dump).write_text(json.dumps({"spots": spots, "radius": reach, "entities": entities}))
    texts, results = [], {}
    for spot in spots:
        subs = subscribed_chunks(spot, a.view, a.subs, a.facing, a.cone_deg)
        res = census(entities, spot, radii, subs)
        texts.append(report(spot, a.view, a.subs, res))
        results[f"{spot[0]:g},{spot[1]:g}"] = dict(to_json(res), view=a.view, subs=a.subs, subscribed_chunks=len(subs))
    text = "\n\n".join(texts)
    print(text)
    if a.md:
        pathlib.Path(a.md).write_text(text + "\n", encoding="utf-8")
    if a.json:
        pathlib.Path(a.json).write_text(json.dumps(results, indent=1), encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
