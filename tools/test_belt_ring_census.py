#!/usr/bin/env python3
"""tools/belt_ring_census.py on made-up belts: rings by Chebyshev distance, the bridge's square of chunks, the
client's subscribed chunks (disc, square, cone), the plan's band table and its checks a update, a live row's
reply (and one cut short), the dedupe of entities found in two blocks, and the --from round trip."""

import json
import pathlib
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_ring_census as brc  # noqa: E402

FAILS = []


def check(name, ok, detail=""):
    if not ok:
        FAILS.append(f"{name}: {detail}")
        print(f"FAIL {name} {detail}")


def belt(x, y, items=0, lanes=2):
    return (x + 0.5, y + 0.5, 1, lanes, items, items)


def main():
    # Rings: max(|dx|, |dy|), floored; the bridge's ring for (10.5, -3.5) round (0.5, 0.5) is 10.
    check("ring", brc.ring_of(10.5, -3.5, (0.5, 0.5)) == 10, brc.ring_of(10.5, -3.5, (0.5, 0.5)))
    check("ring diag", brc.ring_of(-20.5, 19.5, (0.5, 0.5)) == 21)
    check("chunk neg", brc.chunk_of(-0.5, 31.9) == (-1, 0))

    # The square: radius 32 round (0, 0) touches chunks -1..1 both ways (9); round (16, 16) 0..1 plus the edge.
    check("square 9", len(brc.square_chunks((0.0, 0.0), 32)) == 9, len(brc.square_chunks((0.0, 0.0), 32)))
    check("square 440", len(brc.square_chunks((-62.0, -26.0), 440)) == 784, len(brc.square_chunks((-62.0, -26.0), 440)))

    # Subscribed: square (2v+1)^2, disc within (v + 0.5)^2, cone wider (1.6 x v) but only ahead of the camera.
    sq = brc.subscribed_chunks((0.0, 0.0), 5, "square")
    disc = brc.subscribed_chunks((0.0, 0.0), 5, "disc")
    cone = brc.subscribed_chunks((0.0, 0.0), 5, "cone")
    check("subs square", len(sq) == 121, len(sq))
    check("subs disc", len(disc) == 97 and (5, 0) in disc and (5, 5) not in disc, len(disc))
    check("subs cone ahead", (0, -8) in cone and (0, 8) not in cone, sorted(c for c in cone if c[0] == 0))
    check("subs cone collar", all((dx, dy) in cone for dx in range(-2, 3) for dy in range(-2, 3)))
    back = brc.subscribed_chunks((0.0, 0.0), 5, "cone", facing=180.0)
    check("subs cone facing", (0, 8) in back and (0, -8) not in back)

    # Bands: the plan's table.
    b = brc.bands()
    check("bands", [(x[0], x[1], x[2]) for x in b[:3]] == [(0, 64, 1), (64, 112, 2), (112, 160, 4)], b[:3])
    check("bands last", (b[8][0], b[8][1], b[8][2]) == (400, 448, 256) and (b[9][0], b[9][1], b[9][2]) == (448, 640, 512), b[8:])

    # A census: a belt in each of band 0 (ring 10), band 1 (ring 100), band 3 (ring 200) and one past 448.
    spot = (0.5, 0.5)
    ents = [belt(10, 0, items=4), belt(100, 0, items=2), belt(0, -200, items=1), belt(500, 0, items=9),
            belt(-150, -150, items=3, lanes=4)]
    subs = brc.subscribed_chunks(spot, 5, "disc")  # 160 tiles out at most: ring 100 in, ring 200 out
    res = brc.census(ents, spot, (64, 128, 192, 256, 448), subs)
    r = res["radii"]
    check("r64", r[64]["full"]["belts"] == 1 and r[64]["full"]["items"] == 4, r[64])
    check("r128", r[128]["full"]["belts"] == 2 and r[128]["subscribed"]["belts"] == 2, r[128])
    check("r192 subs", r[192]["full"]["lanes"] == 2 + 2 + 4 and r[192]["subscribed"]["lanes"] == 4, r[192])
    check("r256", r[256]["full"]["belts"] == 4 and r[256]["full"]["items"] == 10, r[256])
    check("r448 not 500", r[448]["full"]["belts"] == 4, r[448])
    check("chunks", r[448]["full"]["chunks"] == len(brc.square_chunks(spot, 448)))
    check("chunks with belts", r[256]["full"]["chunks_with_belts"] == 4, r[256]["full"]["chunks_with_belts"])
    bands = res["bands"]
    check("band 0", bands[0]["lanes"] == 2 and bands[0]["items"] == 4, bands[0])
    check("band 1", bands[1]["lanes"] == 2 and bands[1]["lanes_subscribed"] == 2, bands[1])
    check("band 2 (ring 150)", bands[2]["lanes"] == 4 and bands[2]["lanes_subscribed"] == 0, bands[2])
    check("band 3", bands[3]["lanes"] == 2, bands[3])
    thin, flat = brc.band_checks(bands, 448)
    # band 0: 2/1, band 1: 2/2, band 2: 4/4, band 3: 2/8 -> (2 + 1 + 1 + 0.25) / 2 = 2.125; unthinned 10/2 = 5.
    check("band checks", abs(thin - 2.125) < 1e-9 and abs(flat - 5.0) < 1e-9, (thin, flat))

    # A live row's reply, positions in half tiles; a reply cut short is an error, not a smaller census.
    rows = brc.parse_row("noise\n2:21,-7,1,2,3,3;-10,4,3,8,0,0")
    check("row", rows == [(10.5, -3.5, 1, 2, 3, 3), (-5.0, 2.0, 3, 8, 0, 0)], rows)
    check("row empty", brc.parse_row("0:") == [])
    try:
        brc.parse_row("3:21,-7,1,2,3,3")
        check("row cut", False, "no error")
    except ValueError:
        pass
    check("dedupe", len(brc.dedupe(rows + rows[:1])) == 2)

    # live_entities over a fake RCON: one call per block of chunks, the first /sc only warns.
    calls = []

    def fake(cmd):
        calls.append(cmd)
        if "find_entities_filtered" not in cmd:
            return "1"
        return "1:1,1,1,2,0,0"  # the same belt in every block (deduped)
    got = brc.live_entities(fake, [(0.0, 0.0)], 64, log=lambda *_: None, span=2)
    check("live calls", len(calls) == 1 + 5 * 3, len(calls))  # 5 rows of 5 chunks in blocks of 2
    check("live dedupe", got == [(0.5, 0.5, 1, 2, 0, 0)], got)
    check("live lua area", "area = {{-64, -64}, {0, -32}}" in calls[1], calls[1][:200])

    # --from round trip and the report's text.
    with tempfile.TemporaryDirectory() as tmp:
        dump = pathlib.Path(tmp) / "d.json"
        dump.write_text(json.dumps({"entities": ents}))
        out = pathlib.Path(tmp) / "o.json"
        rc = brc.main(["--from", str(dump), "--spot=0.5,0.5", "--radii", "64,192", "--json", str(out)])
        data = json.loads(out.read_text())
        check("main", rc == 0 and data["0.5,0.5"]["radii"]["192"]["full"]["lanes"] == 8, data)
    text = brc.report(spot, 5, "disc", res)
    check("report", "| 192 |" in text and "banded 2.1x" in text, text[:300])

    # The mock's busy base (no server): 12,000 empty belts and the 40x30 belt field's 9,600 items.
    mock = brc.mock_entities()
    check("mock belts", len(mock) == 13200, len(mock))
    check("mock items", sum(e[4] for e in mock) == 9600, sum(e[4] for e in mock))

    print("belt_ring_census: %d failures" % len(FAILS) if FAILS else "belt_ring_census: all checks pass")
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
