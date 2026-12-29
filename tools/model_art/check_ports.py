"""Compare the finished GLB connections with local pipe meshes, without importing the generators.

python tools/model_art/check_ports.py --pack model-packs/foundry --profile zenith --local .
Use --local to point to a checkout with the user's actual pipe packs. Only numeric
measurements are reported. Never copy the local reference meshes into Foundry.
"""
import argparse
from dataclasses import dataclass
from functools import lru_cache
import json
import math
from pathlib import Path
import struct
import sys
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "models"))
from check import mat_mul, node_matrix  # noqa: E402

# Godot X, Z. The pumpjack location depends on its direction. Steam flows
# both ways through a single pair of opposed ports. No direction suffix
# means the client rotates the north-facing mesh about Y.
DIRECTIONS = ((0, -1), (1, 0), (0, 1), (-1, 0))
SUFFIX = ("", "-east", "-south", "-west")
PUMP_PORTS = ((1, -1.5), (1.5, 1), (-1, 1.5), (-1.5, -1))
# Connection bits N=1 E=2 S=4 W=8. A single unconnected stub cannot mate.
SHAPES = ("", "ending-up", "ending-right", "corner-up-right",
          "ending-down", "straight-vertical", "corner-down-right", "t-right",
          "ending-left", "corner-up-left", "straight-horizontal", "t-up",
          "corner-down-left", "t-left", "t-down", "cross")
# Centre height, outer edge radius, inner edge radius in tiles.
GAUGES = {"zenith": (.500, .450, .360), "builtin": (.500, .450, .360),
          "fue5": (.378, .369075, .30555),
          "cozy": (.380, .270, .210), "placeholders": (.420, .400, .300)}
EPS = .00035


def positions(blob):
    """Decode instanced glTF vertex positions with hierarchy and accessor strides."""
    magic, version, size, json_len, kind = struct.unpack_from("<4s4I", blob)
    if (magic, version, size, kind) != (b"glTF", 2, len(blob), 0x4E4F534A):
        raise ValueError("invalid GLB header")
    doc = json.loads(blob[20:20 + json_len])
    data = memoryview(blob)[28 + json_len:]

    def visit(node_index, transform):
        node = doc["nodes"][node_index]
        world = mat_mul(transform, node_matrix(node))
        if "mesh" in node:
            for prim in doc["meshes"][node["mesh"]]["primitives"]:
                acc = doc["accessors"][prim["attributes"]["POSITION"]]
                if acc["componentType"] != 5126 or acc["type"] != "VEC3" or "sparse" in acc:
                    raise ValueError("expected dense float32 VEC3 positions")
                view = doc["bufferViews"][acc["bufferView"]]
                start = view.get("byteOffset", 0) + acc.get("byteOffset", 0)
                step = view.get("byteStride", 12)
                for offset in range(start, start + acc["count"] * step, step):
                    x, y, z = struct.unpack_from("<3f", data, offset)
                    yield tuple(a*x + b*y + c*z + d for a, b, c, d in world[:3])
        for child in node.get("children", []):
            yield from visit(child, world)

    for root in doc["scenes"][doc.get("scene", 0)]["nodes"]:
        yield from visit(root, [[int(i == j) for j in range(4)] for i in range(4)])


class Pack:
    def __init__(self, path):
        self.path = path
        if path.is_dir():
            self.names = {p.stem for p in path.glob("*.glb")}
        elif path.is_file():
            with ZipFile(path) as archive:
                self.names = {n[:-4] for n in archive.namelist() if n.endswith(".glb")}
        else:
            raise FileNotFoundError(f"Missing local pack {path.name}")

    @lru_cache(maxsize=48)
    def vertices(self, name, turn=0):
        if turn:
            return {(-z, y, x) for x, y, z in self.vertices(name, turn-1)}
        if name not in self.names:
            raise ValueError(f"missing {name}.glb")
        if self.path.is_dir():
            blob = (self.path / (name + ".glb")).read_bytes()
        else:
            with ZipFile(self.path) as archive:
                blob = archive.read(name + ".glb")
        return set(positions(blob))


def _rot_xz(x, z, turns):
    for _ in range(turns):
        x, z = -z, x
    return (x, z)


def machines(pack, selected=None):
    want = set(selected) if selected else {"pumpjack", "steam-engine"}
    if "pumpjack" in want:
        for i, at in enumerate(PUMP_PORTS):
            name = "pumpjack" + SUFFIX[i]
            yield name, i, at, pack.vertices(name)
    if "steam-engine" in want:
        for i, (dx, dz) in enumerate(DIRECTIONS):
            horizontal = i % 2
            name = "steam-engine-east" if horizontal and "steam-engine-east" in pack.names else "steam-engine"
            yield "steam-" + "NESW"[i], i, (2.5*dx, 2.5*dz), pack.vertices(name, horizontal if name == "steam-engine" else 0)
    if "chemical-plant" in want:
        base_ports = ((0, (-1.0, -1.5), "in_w"), (0, (1.0, -1.5), "in_e"),
                      (2, (-1.0, 1.5), "out_w"), (2, (1.0, 1.5), "out_e"))
        for i in range(4):
            name = "chemical-plant" + SUFFIX[i]
            verts = pack.vertices(name)
            for p_dir, at, label in base_ports:
                yield f"{name}-{label}", (p_dir + i) % 4, _rot_xz(at[0], at[1], i), verts
    if "oil-refinery" in want:
        verts = pack.vertices("oil-refinery")
        for label, d, at in (
            ("out_w", 0, (-2.0, -2.5)),
            ("out_c", 0, (0.0, -2.5)),
            ("out_e", 0, (2.0, -2.5)),
            ("in_w", 2, (-1.0, 2.5)),
            ("in_e", 2, (1.0, 2.5)),
        ):
            yield f"oil-refinery-{label}", d, at, verts
    if "boiler" in want:
        base_ports = ((0, (0.0, -1.0), "steam"), (1, (1.5, 0.5), "water_e"), (3, (-1.5, 0.5), "water_w"))
        for i in range(4):
            name = "boiler" + SUFFIX[i]
            verts = pack.vertices(name)
            for p_dir, at, label in base_ports:
                yield f"{name}-{label}", (p_dir + i) % 4, _rot_xz(at[0], at[1], i), verts
    if "heat-exchanger" in want:
        verts = pack.vertices("heat-exchanger")
        for label, d, at in (("steam", 0, (0.0, -1.0)), ("water_e", 1, (1.5, 0.5)), ("water_w", 3, (-1.5, 0.5))):
            yield f"heat-exchanger-{label}", d, at, verts
    if "steam-turbine" in want:
        verts = pack.vertices("steam-turbine")
        for i, (dx, dz) in enumerate(DIRECTIONS):
            yield "steam-turbine-" + "NESW"[i], i, (2.5 * dx, 2.5 * dz), pack.vertices("steam-turbine", i % 2)
    if "pump" in want:
        for i, (dx, dz) in enumerate(DIRECTIONS):
            verts = pack.vertices("pump", i)
            yield f"pump-{'NESW'[i]}-out", i, (dx, dz), verts
            yield f"pump-{'NESW'[i]}-in", (i + 2) % 4, (-dx, -dz), verts
    if "storage-tank" in want:
        verts = pack.vertices("storage-tank")
        for label, d, at in (
            ("in_n", 0, (-1.0, -1.5)),
            ("in_w", 3, (-1.5, -1.0)),
            ("out_s", 2, (1.0, 1.5)),
            ("out_e", 1, (1.5, 1.0)),
        ):
            yield f"storage-tank-{label}", d, at, verts
    if "offshore-pump" in want:
        for i in range(4):
            name = "offshore-pump" + SUFFIX[i]
            out_dir = (i + 2) % 4
            dx, dz = DIRECTIONS[out_dir]
            yield f"{name}-out", out_dir, (0.5 * dx, 0.5 * dz), pack.vertices(name)
    if "big-mining-drill" in want:
        verts = pack.vertices("big-mining-drill")
        for label, d, at in (
            ("w", 3, (-2.5, -1.0)),
            ("e", 1, (2.5, -1.0)),
            ("sw", 2, (-1.0, 2.5)),
            ("se", 2, (1.0, 2.5)),
        ):
            yield f"big-mining-drill-{label}", d, at, verts
    if "foundry" in want:
        # The foundry keeps its facing when recipes rotate. Check both axes.
        verts = pack.vertices("foundry")
        for turn, side in enumerate("nesw"):
            for x in (-1, 1):
                yield f"foundry-{side}{x:+d}", turn, _rot_xz(x, -2.5, turn), verts
    if "electromagnetic-plant" in want:
        verts = pack.vertices("electromagnetic-plant")
        for label, d, at in (
            ("n", 0, (-0.5, -2.0)),
            ("e", 1, (2.0, -0.5)),
            ("s", 2, (0.5, 2.0)),
            ("w", 3, (-2.0, 0.5)),
        ):
            yield f"electromagnetic-plant-{label}", d, at, verts
    if "cryogenic-plant" in want:
        verts = pack.vertices("cryogenic-plant")
        for label, d, at in (
            ("nw", 0, (-2.0, -2.5)),
            ("nc", 0, (0.0, -2.5)),
            ("ne", 0, (2.0, -2.5)),
            ("sw", 2, (-2.0, 2.5)),
            ("sc", 2, (0.0, 2.5)),
            ("se", 2, (2.0, 2.5)),
        ):
            yield f"cryogenic-plant-{label}", d, at, verts
    if "biochamber" in want:
        verts = pack.vertices("biochamber")
        for label, d, at in (
            ("nw", 0, (-1.0, -1.5)),
            ("ne", 0, (1.0, -1.5)),
            ("sw", 2, (-1.0, 1.5)),
            ("se", 2, (1.0, 1.5)),
        ):
            yield f"biochamber-{label}", d, at, verts
    if "thruster" in want:
        verts = pack.vertices("thruster")
        for label, d, at in (
            ("fnw", 3, (-2.0, -2.0)),
            ("oxne", 1, (2.0, -2.0)),
            ("oxsw", 3, (-2.0, 0.0)),
            ("fse", 1, (2.0, 0.0)),
        ):
            yield f"thruster-{label}", d, at, verts
    if "fusion-reactor" in want:
        verts = pack.vertices("fusion-reactor")
        for label, d, at in (
            ("wn", 3, (-3.0, -1.5)),
            ("ws", 3, (-3.0, 1.5)),
            ("en", 1, (3.0, -1.5)),
            ("es", 1, (3.0, 1.5)),
        ):
            yield f"fusion-reactor-{label}", d, at, verts
    if "fusion-generator" in want:
        verts = pack.vertices("fusion-generator")
        for label, d, at in (
            ("nw", 0, (-1.0, -2.5)),
            ("ne", 0, (1.0, -2.5)),
        ):
            yield f"fusion-generator-{label}", d, at, verts


def neighbours(pack, back):
    for mask, shape in enumerate(SHAPES):
        if mask & (1 << back):
            name = "pipe-" + shape
            yield name, pack.vertices(name)
            if mask in (5, 10) and name + "-window" in pack.names:
                yield name + "-window", pack.vertices(name + "-window")
    if "pipe-to-ground-east" in pack.names:
        yield "pipe-to-ground", pack.vertices("pipe-to-ground" + SUFFIX[back])
    else:
        yield "pipe-to-ground", pack.vertices("pipe-to-ground", back)


def project(vertices, facing, at):
    """Axial distance beyond the join, signed lateral offset and height."""
    dx, dz = DIRECTIONS[facing]
    return [((x-at[0])*dx + (z-at[1])*dz, (z-at[1])*dx - (x-at[0])*dz, y)
            for x, y, z in vertices]


@dataclass
class Ring:
    radius: float
    centre: tuple
    contour: list
    offset: float


def ring(points, height, radius, edge=0, partial=False):
    # Find the requested annulus, then independently fit its centre to three
    # widely spaced vertices. This also handles asymmetric partial flanges.
    samples = [(x, y, z) for z, x, y in points
               if abs(z-edge) <= EPS and abs(math.hypot(x, y-height)-radius) < .002]
    if len(samples) < 7:
        raise ValueError(f"missing ring of radius {radius:g} at axial offset {edge:g}")
    u = samples[0][:2]
    v = max((p[:2] for p in samples), key=lambda p: math.dist(p, u))
    a, b = v[0]-u[0], v[1]-u[1]
    w = max(samples, key=lambda p: abs(a*(p[1]-u[1]) - b*(p[0]-u[0])))
    c, d = w[0]-u[0], w[1]-u[1]
    det = 2*(a*d-b*c)
    if abs(det) < 1e-8:
        raise ValueError("degenerate rim")
    centre = (u[0] + ((a*a+b*b)*d - (c*c+d*d)*b)/det,
              u[1] + ((c*c+d*d)*a - (a*a+b*b)*c)/det)
    contour = sorted({(round(x, 6), round(y, 6)) for x,y,_ in samples},
                     key=lambda p: math.atan2(p[1]-centre[1], p[0]-centre[0]))
    if math.dist(centre,(0,height)) > EPS:
        raise ValueError(f"axis mismatch {centre}, expected (0, {height})")
    if max(abs(math.dist(p, centre)-radius) for p in contour) > EPS:
        raise ValueError(f"non-circular rim or radius differs from {radius:g}")
    if not partial and max(math.dist(p,contour[i-1]) for i,p in enumerate(contour)) > .82*radius:
        raise ValueError("incomplete circumference")
    return Ring(sum(math.dist(p,centre) for p in contour)/len(contour), centre, contour,
                sum(p[2] for p in samples)/len(samples))


def contour_error(a,b):
    """Largest vertex distance to the opposite polygon, in either direction."""
    def deviation(p, poly):
        def distance(i, q):
            x, y = poly[i-1]
            dx, dy = q[0]-x, q[1]-y
            t = min(1., max(0., ((p[0]-x)*dx+(p[1]-y)*dy)/(dx*dx+dy*dy)))
            return math.hypot(p[0]-x-t*dx,p[1]-y-t*dy)
        return min(distance(i,q) for i,q in enumerate(poly))
    return max(deviation(p,target) for source,target in ((a,b),(b,a)) for p in source)


def placeholder_rim(points, back, underground):
    # The legacy kit uses an overlapping sleeve. Its south branch is cut
    # diagonally across the bottom. The south underground has a bare barrel.
    if back == 2:
        return ring(points,.42,.26,0,True) if underground else ring(points,.42,.406,.04,True)
    if back == 0:
        return ring(points,.42,.39 if underground else .4,.023)
    return ring(points,.42,.335 if underground else .34,-.012)


def check_fasteners(edge):
    """Twelve hex fasteners on the straight artist pipe's 0.810 bolt circle."""
    bolts = [[] for _ in range(12)]
    for d,x,y in edge:
        if abs(d+.089) <= EPS and .369 < math.hypot(x,y-.5) < .44:
            bolts[round(math.atan2(y-.5,x)*12/math.tau) % 12].append((x,y-.5))
    for i,points in enumerate(bolts):
        angle = i*math.tau/12
        target = (.405*math.cos(angle),.405*math.sin(angle))
        if len(points) != 6 or any(abs(math.dist(v,target)-.028)>EPS for v in points):
            raise ValueError(f"missing or misaligned bolt at {i*30} degrees")


def check_one(vertices, at, direction, pipes, profile):
    height, outer, bore = GAUGES[profile]
    if profile == "placeholders" and direction % 2:
        outer,bore = .34,.27
    edge = project(vertices, direction, at)
    if max(d for d, _, _ in edge) > EPS:
        raise ValueError("machine extends past the adjoining tile edge")
    machine = [ring(edge,height,r) for r in (outer,bore)]
    if profile in ("zenith", "builtin"):
        check_fasteners(edge)
    back = (direction + 2) % 4
    paired = []
    for name, verts in neighbours(pipes,back):
        pts = project(verts,back,tuple(.5*v for v in DIRECTIONS[back]))
        try:
            if profile == "placeholders":
                pipe = placeholder_rim(pts,back,name == "pipe-to-ground")
                if max(z for z,x,y in pts if abs(x)<.42) < -EPS:
                    raise ValueError("no shared tile plane")
                # The south-facing underground has a bare barrel that seats
                # on a narrower gasket inside the regular 0.30 socket bore.
                bare = back == 2 and name == "pipe-to-ground"
                ref = ring(edge, height, .26) if bare else machine[0]
                delta = (math.dist(ref.centre, (-pipe.centre[0], pipe.centre[1])),
                         abs(pipe.radius-ref.radius), abs(pipe.offset+ref.offset))
                if delta[0] > EPS or (bare and max(delta) > EPS):
                    raise ValueError(f"legacy join error {delta}")
                # The diagonal cut leaves only the upper half of the barrel
                # at this plane. Each remaining vertex must meet the gasket.
                if bare and any(min(math.dist((-x, y), p) for p in ref.contour) > EPS
                                for x, y in pipe.contour):
                    raise ValueError("barrel facets do not match the gasket")
                paired.append((*delta, None))
                continue
            # Current built-in pipes have a capped face. The machine still needs
            # its open bore and bolt circle, but only the outer rings meet.
            radii = (outer,) if profile == "builtin" else (outer,bore)
            ends = [ring(pts,height,r) for r in radii]
            # Facing planes are opposite, so one local lateral axis flips sign.
            errors = [(math.dist(a.centre,(-b.centre[0],b.centre[1])), abs(a.radius-b.radius),
                       abs(a.offset+b.offset), contour_error(a.contour,[(-x,y) for x,y in b.contour]))
                      for a,b in zip(machine,ends)]
            delta = tuple(map(max,zip(*errors)))
            # A subset of the bundled elbow ends has a 7.5-degree phase
            # offset. Their centres and both radii are held to the same EPS.
            limit = .008 if profile == "zenith" and name.startswith("pipe-corner") else EPS
            if max(delta[:3]) > EPS or delta[3] > limit:
                raise ValueError(f"join error {delta}")
            paired.append(delta)
        except ValueError as exc:
            raise ValueError(f"{name} {exc}") from exc
    return paired


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--pack",type=Path,default=ROOT / "model-packs/foundry")
    p.add_argument("--profile",choices=GAUGES,default="zenith")
    p.add_argument("--local",type=Path,default=ROOT)
    p.add_argument("--report",type=Path,help="Optional JSON output in the private review folder")
    p.add_argument("--models",help="Comma-separated machine names (default: pumpjack,steam-engine)")
    args = p.parse_args()
    source = {"zenith":"models/Zenith.zip", "cozy":"models/Cozy",
              "builtin":"client/assets/models/packs/placeholders"}.get(
        args.profile,"client/assets/models/packs/" + args.profile)
    pipes = Pack(args.local / source)
    result = {"profile":args.profile, "tolerance_tiles":EPS, "ports":{}}
    if args.profile == "placeholders":
        result["mode"] = ("Legacy overlapping sleeves. Compare flange radii and axial offsets. "
                          "The south-facing underground has a cut-back 0.26 barrel measured "
                          "against the gasket inside the 0.30 socket bore. Other joins overlap.")
    elif args.profile == "builtin":
        result["mode"] = "Capped built-in pipes. Check coincident outer rims, machine bore and fasteners."
        result["machine_bolts_per_face"] = 12
    else:
        result["mode"] = "Coincident edge rings. Both outer rim and bore measured."
        if args.profile == "zenith":
            result["elbow_contour_tolerance_tiles"] = .008
            result["machine_bolts_per_face"] = 12
    selected = args.models.split(",") if args.models else None
    for name,direction,at,vertices in machines(Pack(args.pack), selected):
        try:
            pairs = check_one(vertices,at,direction,pipes,args.profile)
        except ValueError as exc:
            raise SystemExit(f"FAIL {name} {exc}") from exc
        summary = {"edge_xz":at,"combinations":len(pairs)}
        for label, values in zip(("axis_error","radius_delta","axial_delta","contour_error"),zip(*pairs)):
            if values[0] is not None:
                summary[label] = round(max(values),8)
        result["ports"][name] = summary
    result["pairs_checked"] = sum(m["combinations"] for m in result["ports"].values())
    payload = json.dumps(result,indent=2)
    if args.report:
        args.report.parent.mkdir(exist_ok=True,parents=True)
        args.report.write_text(payload+"\n",encoding="utf8")
    else:
        print(payload)


if __name__ == "__main__":
    main()
