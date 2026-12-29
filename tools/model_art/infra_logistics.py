"""Batch 007 — Infrastructure & Fluid Logistics generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched models (8 GLBs) in Z-up tile space (+X east, +Y north, +Z up):
  - substation     (2x2, blue transformer block, 4-leg pylon & exact POLE_POINTS)
  - beacon         (3x3, octagonal pit packed with copper hoses, cables & ribbed mast)
  - roboport       (4x4, grey/ochre octagonal chassis, sunken round hatch & 4 blue arms)
  - storage-tank   (3x3, weathered bronze-rust drum, conical lid, 4 Zenith ports)
  - offshore-pump  (4 dirs, slotted twin barrels, exposed gears, yellow intake collar & 1 Zenith port)
"""
from math import cos, pi, sin, tau

from fittings import coupling
from forge import Model, O, Z, add, mul, unit
from mechanisms import curved_pipe
import inline_pump
from power_grid import (
    _bellows_hose,
    _insulator_at,
    _lerp,
    _uv_sphere,
)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def _rot_pt(pt, facing):
    """Rotate Z-up point clockwise by facing * 90 deg (0=N, 1=E, 2=S, 3=W)."""
    x, y, z = pt
    if facing == 0:
        return (x, y, z)
    if facing == 1:
        return (y, -x, z)
    if facing == 2:
        return (-x, -y, z)
    return (-y, x, z)


def _rot_vec(v, facing):
    return _rot_pt(v, facing)


def _octagon(rx, ry, chamfer, cx=0.0, cy=0.0):
    return [
        (cx + rx, cy - ry + chamfer),
        (cx + rx, cy + ry - chamfer),
        (cx + rx - chamfer, cy + ry),
        (cx - rx + chamfer, cy + ry),
        (cx - rx, cy + ry - chamfer),
        (cx - rx, cy - ry + chamfer),
        (cx - rx + chamfer, cy - ry),
        (cx + rx - chamfer, cy - ry),
    ]


# ---------------------------------------------------------------------------
# 1. Substation (2x2)
# ---------------------------------------------------------------------------

def build_substation():
    """Factorio 2.1 HR substation: slate-blue transformer block + 4-leg tower + POLE_POINTS."""
    m = Model("substation", seconds=2.0)
    b = m.body
    P = {
        "fx": 0.808, "fyf": 0.93, "fyb": 0.864,
        "kx": 0.824, "ky": 1.005, "kz": 1.10,
        "tfw": 0.355, "tfd": 0.39, "thw": 0.2565, "thd": 0.1855,
        "zf": 2.168, "zt": 3.668, "tmid": 0.40,
        "leg": 0.079, "tleg": 0.090, "tbrace": 0.036, "arm_z": -0.099,
        "post": 0.1975, "strut": 0.6625,
        "wire_w": (0.0, 0.0, 4.316),
        "wire_r": (0.688, 0.0, 4.083),
        "wire_g": (-0.656, 0.0, 4.130),
    }

    # Transformer chassis sitting inside corner legs (fulgora_blue + cap_steel + dark grille).
    b.box("fulgora_blue", (0.015, -0.01, 0.36), (1.56, 1.32, 0.64), bevel=0.04)
    b.box("fulgora_blue", (0.015, 0.09, 0.82), (1.52, 1.08, 0.44), bevel=0.04)
    b.box("charcoal", (0.015, -0.76, 0.30), (1.38, 0.20, 0.48), bevel=0.025)
    # Recessed dark front louvered panel + small control box on south face.
    b.box("iron", (0.31, -0.86, 0.26), (0.42, 0.08, 0.30), bevel=0.015)
    for kz in range(3):
        b.box("rustic_steel", (-0.28, -0.86, 0.18 + kz * 0.10), (0.44, 0.05, 0.04))

    # Three stepped horizontal cylindrical transformer coils on top with dark straps.
    for i, (cy, cz) in enumerate(((-0.42, 0.94), (-0.15, 1.15), (0.14, 1.34))):
        w_cyl = 1.32 - 0.10 * i
        b.cyl("rustic_blue", (-w_cyl * 0.5 + 0.02, cy, cz), (w_cyl * 0.5 + 0.02, cy, cz), 0.19, 14)
        b.cyl("iron", (-0.24, cy, cz), (0.24, cy, cz), 0.202, 14)
    b.box("fulgora_blue", (0.015, 0.25, 1.14), (1.26, 0.60, 0.54), bevel=0.04)

    # West horizontal oil expansion drums & circular end cap matching substation.png.
    for wx, wy0, wy1, wz in ((-0.62, -0.58, 0.25, 0.30), (-0.75, -0.72, 0.25, 0.66)):
        b.cyl("rustic_blue", (wx, wy0, wz), (wx, wy1, wz), 0.165, 12)
        b.cyl("charcoal", (wx, wy0 - 0.03, wz), (wx, wy0 + 0.02, wz), 0.12, 10)
    b.cyl("iron", (-0.64, -0.06, 1.12), (-0.52, -0.06, 1.12), 0.19, 12)

    # Recessed intake with a fixed grille on the west side of the transformer.
    b.cyl("iron", (-0.52, 0.06, 1.32), (-0.38, -0.10, 1.46), 0.22, 12)
    face = (-.425, -.14, 1.466)
    axis = unit((-.42, -.56, .71))
    b.cyl("black", add(face, mul(axis, -.13)), face, .19, 14)
    b.ring("rail_steel", face, add(face, mul(axis, .041)), .198, .158, 14)
    for i in range(-2, 3):
        r = (.158**2-(i*.054)**2)**.5
        mid = add(face, mul(unit((-.426, -.568, -.70)), i*.054))
        b.beam("rustic_steel", add(mid, (-.8*r, .6*r, 0)), add(mid, (.8*r, -.6*r, 0)), .022, .028)
    # Ribbed front cooler with a steel return line across its sill.
    b.box("black", (.01, -.656, .799), (.59, .146, .358), bevel=.022)
    for i in range(6):
        b.box("pylon_steel", (.01, -.743, .662+i*.052), (.54, .073, .023))
    b.pipe("cap_steel", [(-.681, -.627, .409), (-.538, -.716, .681),
                          (-.332, -.718, 1.016), (.322, -.718, 1.016),
                          (.545, -.716, .681), (.711, -.575, .458)], .054, 8)
    for side in (-1, 1):
        b.box("pylon_steel", (side*.736, -.64, .381), (.118, .364, .18), bevel=.021)
        for i in range(3):
            b.cyl("cap_steel", (side*.625, -.438+i*.267, .943+i*.19),
                  (side*.49, -.438+i*.267, .943+i*.19), .204, 14)
    b.pipe("rail_steel", [(.473, -.816, .32), (.473, -.949, .247),
                           (.376, -.966, .174), (-.014, -.966, .174),
                           (-.104, -.953, .259), (-.104, -.79, .31)], .042, 7)

    # NE finned radiator housing & white junction block.
    b.box("iron", (0.64, 0.34, 1.02), (0.44, 0.72, 0.54), bevel=0.03)
    for k in range(5):
        b.box("rustic_steel", (0.90, 0.06 + k * 0.14, 1.12), (0.08, 0.06, 0.24))
    b.box("rustic_enamel", (0.58, 0.04, 1.30), (0.14, 0.18, 0.10), bevel=0.01)
    # SE vertical drum.
    b.cyl("rustic_blue", (0.83, -0.28, 0.34), (0.83, -0.28, 0.78), 0.155, 12)

    # Corner leaning steel frame legs & 2-bay tapered lattice tower (pylon_steel).
    mat = "pylon_steel"
    feet = [(P["fx"], P["fyb"]), (-P["fx"], P["fyb"]), (-P["fx"], -P["fyf"]), (P["fx"], -P["fyf"])]
    zf, zt = P["zf"], P["zt"]
    foot = [(sx * P["tfw"], sy * P["tfd"]) for sx, sy in ((1, 1), (-1, 1), (-1, -1), (1, -1))]
    head = [(sx * P["thw"], sy * P["thd"]) for sx, sy in ((1, 1), (-1, 1), (-1, -1), (1, -1))]
    for (fx, fy), (tx, ty) in zip(feet, foot):
        b.box("charcoal", (fx, fy, 0.04), (0.18, 0.18, 0.08))
        if fy < 0:
            b.beam(mat, (fx, fy, 0.04), (tx, ty, zf), P["leg"], P["leg"], up=(1, 1, 0))
        else:
            knee = (fx * P["kx"], fy * P["ky"], P["kz"])
            b.beam(mat, (fx, fy, 0.04), knee, P["leg"], P["leg"], up=(1, 1, 0))
            b.beam(mat, knee, (tx, ty, zf), P["leg"], P["leg"], up=(1, 1, 0))
    b.beam(mat, (*feet[3], 0.08), (*feet[0], 0.08), 0.07, 0.07)

    zm = zf + (zt - zf) * P["tmid"]
    mid = [_lerp(f, h, P["tmid"]) for f, h in zip(foot, head)]
    rings = [(foot, zf), (mid, zm), (head, zt)]
    for i in range(4):
        for (ra, z0), (rb, z1) in zip(rings, rings[1:]):
            b.beam(mat, (*ra[i], z0), (*rb[i], z1), P["tleg"], P["tleg"], up=(1, 1, 0))
    for (ra, z0), (rb, z1) in zip(rings, rings[1:]):
        for i in range(4):
            j = (i + 1) % 4
            if 14 & (1 << i):
                b.beam(mat, (*ra[i], z0), (*rb[j], z1), P["tbrace"], P["tbrace"])
                b.beam(mat, (*ra[j], z0), (*rb[i], z1), P["tbrace"], P["tbrace"])
    for ring_pts, zr in rings:
        for i in range(4):
            b.beam(mat, (*ring_pts[i], zr), (*ring_pts[(i + 1) % 4], zr), P["tbrace"], P["tbrace"])

    # Shallow V crossarm, underside struts & exact ceramic insulators at POLE_POINTS.
    za = zt + P["arm_z"]
    for sx, kind in ((1, "wire_r"), (-1, "wire_g")):
        wx, wy, wz = P[kind]
        b.beam(mat, (0.0, 0.0, za), (wx, wy, wz - 0.17), 0.06, 0.06)
        zp = wz - 0.15 - P["post"]
        b.beam(mat, (wx, wy, wz - 0.15), (wx, wy, zp), 0.05, 0.05)
        hw = P["thw"] + (P["tfw"] - P["thw"]) * P["strut"] / (zt - zf)
        b.beam(mat, (wx, wy, zp), (sx * hw, 0.0, zt - P["strut"]), 0.05, 0.05)
        _insulator_at(b, P[kind])
    wx, wy, wz = P["wire_w"]
    b.beam(mat, (0.0, 0.0, zt), (wx, wy, wz - 0.15), 0.06, 0.06)
    _insulator_at(b, P["wire_w"])

    # Each lead terminates at a fixed porcelain post. The sprite has no
    # working frames, and rotating a rigid group pulled the wires off them.
    for mat, offset, kind in (("copper", -.054, "wire_w"), ("green", 0, "wire_g"),
                              ("red", .054, "wire_r")):
        wx, wy, wz = P[kind]
        curved_pipe(b, mat, [
            (.879, -.357, .721), (.803, -.55+offset, .835), (.544, -.579+offset, 1.123),
            (.29+offset, -.521, 1.236), (.25+offset, -.224, 1.558),
            (.25+offset, -.24, 2.319), (.173+offset, -.194, 3.328),
            (.135+offset, -.19, 3.664), (wx*.86, -.149, wz-.306), (wx, wy, wz-.124),
        ], .018, n=6, bend_r=.055, flanges=False)
    return m


# ---------------------------------------------------------------------------
# 2. Beacon (3x3)
# ---------------------------------------------------------------------------

def build_beacon():
    """Fixed pit and insulator. The client supplies inserts and the climbing arc."""
    from io import BytesIO
    from math import dist
    from pathlib import Path

    from PIL import Image

    import finish
    from forge import GLB, rotate
    from power_grid import _cubic_curve

    # Local finishes share the Foundry UV grid. The ridges run around the hoses
    # and along the wire looms. Their recesses stay dark between specular crests.
    def surface(name):
        colours = {
            "rustic_red": ("771b17", .11, .278),
            "rustic_brass": ("a97c51", .57, .48),
            "brass": ("8e6239", .72, .43),
            "rustic_cast": ("69412b", .69, .54),
            "rail_steel": ("69605a", .74, .52),
            "cap_steel": ("adbacc", .64, .38),
            "rustic_lab_frame": ("b6a58e", .76, .46),
            "hose_brown": ("975333", .53, .43),
            "rib": ("79472f", .43, .5),
        }
        maps = finish.tile(name, colours.get(name, finish.PALETTE[name]))
        if name not in ("hose_brown", "rib", "rail_steel", "rustic_cast"):
            return maps
        colour, orm, normal = (im.load() for im in maps)
        for y in range(finish.N):
            for x in range(finish.N):
                u, v = ((c-finish.PAD+.5)/(finish.N-2*finish.PAD) for c in (x, y))
                rgb = colour[x, y]
                if name in ("rail_steel", "rustic_cast"):
                    edge = min(u, 1-u, v, 1-v)
                    wear = max(0, min(.88, 1.12-edge*9+(rgb[0]-124)*.015))
                    rust = (86, 48, 32) if name == "rail_steel" else (114, 91, 71)
                    colour[x, y] = tuple(round(c+(r-c)*wear) for c, r in zip(rgb, rust))
                    continue
                rings = name == "hose_brown"
                phase = (4*v if rings else 18*u)*tau
                crest = .5-.5*cos(phase)
                shine = crest**11
                shade = (.315+.609*crest**.61+.175*shine) * (.73+rgb[0]/660)
                colour[x, y] = tuple(round(c*shade+shine*w) for c, w in
                                     zip((126, 71, 40) if rings else (71, 41, 23), (12, 15, 10)))
                orm[x, y] = (round(145+110*crest**.4), round(176-63*shine), 140)
                slope = sin(phase)*.74
                n = unit((0, slope, 1) if rings else (-slope, 0, 1))
                normal[x, y] = tuple(round(128+c*127) for c in n)
        return maps

    class Beacon(Model):
        def save(self, path):
            vertices = self.body.groups["alloy"][0]
            indices = {int(u*finish.GRID)+finish.GRID*int(v*finish.GRID) for _, _, (u, v) in vertices}
            glb = GLB(())
            glb.swatches = {key: i for i, key in enumerate(sorted(indices))}
            assert len(indices) <= 16
            pages = [Image.new("RGB", (4*finish.N, 4*finish.N)) for _ in range(3)]
            for key, i in glb.swatches.items():
                for page, patch in zip(pages, surface(list(finish.PALETTE)[key])):
                    page.paste(patch, (i%4*finish.N, i//4*finish.N))
            glb.data.clear()
            glb.doc["bufferViews"].clear()
            for page, image in zip(pages, glb.doc["images"]):
                png = BytesIO()
                page.save(png, "PNG")
                image["bufferView"] = glb.buffer(png.getvalue())
            glb.part(self.body, None, 0)
            glb.save(Path(path))

    m = Beacon("beacon")
    b = m.body

    def stud(x, y, z, r=.033, height=.03, mat="iron", n=6, flare=1):
        b.cyl(mat, (x, y, z), (x, y, z+height), r, n, r2=r*flare, caps=False)
        b.face(mat, [(x+r*flare*cos(tau*i/n), y+r*flare*sin(tau*i/n), z+height) for i in range(n)])

    class Sleeve:
        # Thin wires end inside their fittings. Cap the larger conduits.
        def __init__(self, ribs=0):
            self.ribs = ribs

        def face(self, mat, points, uv=None, normals=None):
            if not uv:
                if self.ribs:
                    b.face("iron", points)
                return
            if mat == "rib" and max(p[2] for p in points) < .068:
                return
            if self.ribs:
                offset = round(uv[0][1]*2*self.ribs)//8
                uv = [(u, v*self.ribs/4-offset) for u, v in uv]
            b.face(mat, points, uv, normals)

    def tube(mat, path, r, sides=6):
        _bellows_hose(Sleeve(), mat, path, r, segs=sides, amp=0)

    # A shallow fold carries one complete band of colour and relief. Advance
    # at equal distances round a bend so the inside of the elbow stays legible.
    def hose(curve, radius, ribs, sides=8):
        pts = _cubic_curve(*curve, steps=64)
        lengths = [0]
        for a, c in zip(pts, pts[1:]):
            lengths.append(lengths[-1]+dist(a, c))
        path = []
        j = 1
        for i in range(2*ribs+1):
            s = lengths[-1]*(i/(2*ribs))
            while lengths[j] < s:
                j += 1
            path.append(_lerp(pts[j-1], pts[j], (s-lengths[j-1])/(lengths[j]-lengths[j-1])))

        _bellows_hose(Sleeve(ribs), "hose_brown", path, radius, segs=sides, amp=.052)

    corners = _octagon(1.395, 1.448, .603, cy=-.025)
    b.prism("black", [(x*.95, y*.95, 0) for x, y in corners], (0, 0, .068))
    for i, (x, y) in enumerate(corners):
        u, v = corners[i-1]
        b.prism("rail_steel", [(u, v, 0), (x, y, 0), (.88*x, .88*y, 0),
                              (.88*u, .88*v, 0)], (0, 0, .283))
        x, y = x*.921, y*(.84 if y > 0 else .887)
        a = (1 if x*y > 0 else -1) * (pi/8 if abs(x) > 1 else 3*pi/8)
        b.box("rail_steel", (x, y, .183), (.324, .216, .366), rot=(0, 0, a))
        b.box("rustic_cast", (x, y, .367), (.273, .156, .024), rot=(0, 0, a))
        stud(x, y, .374, .044, .035)
    for sign in (-1, 1):
        x = sign*1.353
        b.box("rail_steel", (x, sign*.139, .19), (.265, .508, .373), .026)
        for y in (sign*.139-.168, sign*.139+.168):
            stud(x, y, .37, .034, .039)

    # Tilt the rusty flange plates across the chamfers. The return elbow on
    # the south-east plate has a pale ceramic sealing ring.
    for x, y, a in ((-1.105, 1.043, pi/4), (1.156, 1.016, -pi/5), (1.16, -1.197, pi/5)):
        z = .262 if y > 0 else .139
        tilt = (.125 if y > 0 else .24, 0, a)
        b.box("rustic_cast", (x, y, z), (.517, .34, .095), .021, rot=tilt)
        for u in (-.217, .217):
            for v in (-.122, .122):
                stud(*add((x, y, z+.04), rotate((u, v, 0), tilt)), .023, .027, "steel", 5)
        stud(x, y, z+.008, .141, .094, "iron", 10)
        if y < 0:
            stud(x, y, z+.099, .158, .038, "chrome", 12)
            stud(x, y, z+.134, .127, .148, "rustic_cast", 10, .87)
        else:
            stud(x, y, z+.098, .125, .056, "rustic_cast", 10, .85)
    b.box("rustic_cast", (1.106, 1.003, .458), (.281, .29, .162), .038, rot=(.27, -.19, .54))
    stud(-1.15, -1.135, .265, .115, .131, "rustic_cast", 8)
    tube("brass", [(1.16, -1.197, .37), (1.145, -1.177, .47), (1.097, -1.113, .51),
                          (1.008, -1.044, .522), (.92, -1.023, .495), (.849, -1.04, .422),
                          (.81, -1.11, .195)], .095, 9)
    b.cyl("rustic_cast", (.948, -1.032, .509), (1.019, -1.063, .526), .114, 9, caps=False)
    stud(1.299, -.799, .249, .119, .162, "rustic_cast", 9)
    stud(1.299, -.799, .396, .126, .041, "steel", 9)

    # Two arches behind the tower, paired returns to the near rim, and the
    # smaller upright feed that emerges from the hood at the right.
    hose(((-.521, .101, .148), (-.767, .724, .477), (-.328, 1.059, .458), (.118, .923, .154)), .151, 17)
    hose(((-.807, -.089, .129), (-1.207, .443, .217), (-.748, .878, .239), (-.304, .998, .145)), .122, 14)
    hose(((.321, -.28, .148), (.856, -.483, .513), (.384, -.924, .374), (.121, -1.335, .139)), .15, 16)
    hose(((.58, -.308, .134), (1.109, -.478, .361), (.696, -.967, .29), (.429, -1.336, .129)), .127, 15)
    hose(((1.012, .235, .139), (.996, .7, .332), (.944, 1.078, .586), (1.156, 1.016, .385)), .078, 14, 7)
    hose(((-1.295, -.23, .292), (-.902, -.134, .294), (-.95, .173, .317), (-1.322, .063, .29)), .069, 10, 6)
    hose(((.025, .621, .145), (.188, .987, .155), (.745, .806, .179), (1.121, .83, .159)), .108, 12, 7)

    # Lower looms in the well. These pass under the fans and the radial braces.
    for path, r in (
        ([(-.93, -.357, .166), (-.74, -.615, .167), (-.709, -.948, .169), (-.545, -1.201, .15)], .13),
        ([(.18, .181, .162), (.264, .512, .16), (.517, .767, .164), (.806, .902, .155)], .136),
        ([(-1.225, -.496, .147), (-.943, -.387, .171), (-.748, -.126, .183),
          (-.691, .146, .207), (-.334, .326, .156)], .108),
        ([(-1.15, -.821, .141), (-1.013, -.553, .135), (-.955, -.225, .134),
          (-.793, .028, .171), (-.357, .071, .182)], .103),
        ([(-.812, -1.054, .168), (-.633, -1.175, .163), (-.324, -1.18, .181),
          (-.169, -.989, .143), (.009, -.824, .181), (.076, -.351, .21)], .127),
        ([(-.142, -1.338, .172), (-.067, -.885, .18), (.179, -.636, .216),
          (.19, -.408, .197), (.133, -.28, .167)], .113),
        ([(.874, -1.174, .126), (.959, -.81, .184), (1.046, -.49, .193),
          (.911, -.25, .169), (.457, -.144, .184)], .111),
        ([(1.192, .519, .159), (1.009, .257, .117), (.904, .003, .131),
          (.727, -.097, .122), (.303, -.136, .157)], .108),
        ([(.997, .84, .135), (.581, .907, .153), (.268, .77, .168),
          (.093, .596, .189), (-.102, .331, .17)], .128),
        ([(-.936, -.32, .168), (-1.024, -.637, .186), (-.922, -.957, .186),
          (-.713, -1.142, .132), (-.458, -1.249, .141)], .119),
        ([(-.339, 1.16, .14), (-.209, .885, .166), (-.308, .631, .207),
          (-.383, .424, .198), (-.327, .158, .169)], .138),
    ):
        tube("rib", [(u, v, h*.79) for u, v, h in path], r*.77, 6)

    # The return runs drop below the combs and follow the inside of the rim.
    for path in (
        [(-1.099, -.788), (-1.106, -.331), (-1.131, .064), (-1.147, .59), (-1.003, .918)],
        [(-.957, -.731), (-.752, -1.004), (-.55, -1.123), (-.169, -1.016), (-.13, -.794)],
        [(-.77, .829), (-.521, 1.109), (.033, 1.136), (.566, 1.114), (1.011, .962)],
        [(-.895, .204), (-.677, .584), (-.544, .781), (-.126, .771), (-.139, .313)],
        [(.03, -1.324), (.171, -.935), (.307, -.68), (.353, -.428), (.236, -.201)],
        [(1.095, .81), (1.13, .247), (1.162, -.246), (1.052, -.662), (.922, -.974)],
    ):
        tube("rib", [(u, v, .124) for u, v in path], .113, 6)

    red = "rustic_red"
    for radius, wire in (
        (.047, [(-1.105, 1.043, .372), (-1.102, 1.049, .489), (-1.078, 1.067, .539),
                (-1.011, 1.06, .569), (-.922, 1.015, .549), (-.836, .919, .456),
                (-.719, .721, .244), (-.683, .632, .161)]),
        (.046, [(-1.15, -1.135, .36), (-1.18, -1.15, .454), (-1.24, -1.164, .51),
                (-1.304, -1.16, .516), (-1.385, -1.102, .467), (-1.397, -1.013, .439),
                (-1.321, -.908, .444), (-1.213, -.823, .457), (-1.057, -.725, .38), (-1.006, -.586, .14)]),
        (.049, [(-.975, -1.248, .233), (-.955, -1.279, .401), (-.893, -1.307, .457),
                (-.811, -1.342, .436), (-.698, -1.403, .357), (-.571, -1.418, .323),
                (-.443, -1.393, .336), (-.343, -1.295, .329), (-.219, -1.138, .174)]),
        (.079, [(1.299, -.799, .41), (1.28, -.769, .507), (1.24, -.691, .578),
                (1.159, -.628, .596), (1.077, -.585, .546), (.976, -.539, .322),
                (.85, -.423, .126)]),
    ):
        tube(red, wire, radius)
    for j in range(2):
        d = .132*j
        tube(red, [(.293, -.13-d, .216), (.55, -.146-d, .302), (.83, -.224-d, .27),
                  (1.022+d, -.17-d, .248), (1.062+d, .034-d, .379), (1.105+d, .16-d, .493),
                  (1.191+d, .198-d, .526), (1.301+d*.38, .187-d, .491),
                  (1.34, .157-d, .36)], .071-j*.009)
    for j in range(5):
        d = j*.043
        tube(red, [(-1.194+d, 1.015, .27), (-1.143+d, .926, .303), (-1.114+d, .842, .323),
                   (-.986+d*.91, .741, .394-d*.22), (-.988+d, .646, .363), (-1.076+d*.56, .526, .29),
                   (-1.102+d*.68, .423, .182)], .022, 5)

    # Shifts (-16,14.5) and (19,-12) px at the game's camera angle.
    for x, y, z, angle in ((-.5, -.657, .24, -pi/6), (.59375, .362, .21, -3*pi/8)):
        def seat(u, v, h, a=angle):
            return x+u*cos(a)-v*sin(a), y+u*sin(a)+v*cos(a), z+h

        b.box("iron", seat(0, 0, (.063-z)/2), (.431, .431, z-.063), rot=(0, 0, angle))
        b.box("black", seat(0, 0, -.014), (.365, .365, .032), rot=(0, 0, angle))
        for side in range(4):
            a = angle+side*pi/2
            b.box("black", seat(0, .247, -.032, a), (.396, .115, .103), rot=(0, 0, a))
            b.box("rail_steel", seat(0, .183, .009, a), (.38, .023, .025), rot=(0, 0, a))
            for j in range(7):
                u = (j-3)*.052
                left, right = seat(u-.016, .191, .015, a), seat(u+.016, .191, .015, a)
                apex = seat(u, .191, .053, a)
                off = (-.141*sin(a), .141*cos(a), 0)
                b.face("iron", [left, apex, add(apex, off), add(left, off)])
                b.face("iron", [apex, right, add(right, off), add(apex, off)])
                b.face("iron", [add(left, off), add(apex, off), add(right, off)])
        for j in range(4):
            for v in (-.107, 0, .107):
                b.face("rustic_copper", [seat((j-1.5)*.066+u, v+w, .008)
                                        for u, w in ((-.015, -.035), (.015, -.035), (.015, .035), (-.015, .035))])

        # Pale forked catches remain behind when the module is lifted out.
        for sign in (-1, 1):
            def catch(d, w, h):
                return seat(sign*(d+w), sign*(w-d), h)
            b.beam("cap_steel", catch(.201, 0, -.077), catch(.265, 0, .081), .063, .057)
            tip = .252 if sign < 0 else .193
            b.beam("cap_steel", catch(.265, 0, .064), catch(.255, 0, tip), .056, .042)
            for w in (-.088, .088):
                b.beam("cap_steel", catch(.255, 0, tip-.009), catch(.19, w, tip-(.088 if sign < 0 else .053)), .041, .032)
            stud(*catch(.255, 0, tip-.017), .032, .036, "steel")
            stud(*catch(.255, 0, tip+.018), .017, .004, "black", 5)

        # Fan each row of contacts into the winding or back to the frame.
        for side in range(4):
            a = angle+side*pi/2
            for j in range(5):
                u = .047*(j-2)
                start = seat(u, .292, -.028, a)
                if x < 0 and side == 3:
                    path = [start, (-.173-u*.25, -.843-u*.95, .244), (-.085+u*.44, -.834-u*.87, .275),
                            (-.027+u*.89, -.73-u*.4, .305), (.018+u*.96, -.593-u*.21, .336),
                            (.044+u*.94, -.39, .245)]
                elif x > 0 and side == 3:
                    path = [start, (.756-u*.91, -.007+u*.23, .264), (.703-u*.48, -.113+u*.87, .354),
                            (.533-u*.16, -.123+u*.94, .357), (.365, -.095+u, .245)]
                elif x < 0 and side == 1:
                    path = [start, (-.843+u*.78, -.416+u*.58, .224), (-.874+u*.97, -.32, .25),
                            (-.83+u*.84, -.221-u*.53, .296), (-.643+u*.32, -.107-u*.89, .313),
                            (-.384, -.064-u, .229)]
                elif -x*sin(a)+y*cos(a) < -.15:
                    mid = seat(u*1.3, .418, .049+u*.18, a)
                    end = add(mul(unit((mid[0], mid[1], 0)), .345), (0, 0, .239))
                    path = [start, mid, end]
                else:
                    dx, dy = -sin(a), cos(a)
                    travel = min((1.275-start[0]*(1 if dx > 0 else -1))/abs(dx),
                                 (1.301-start[1]*(1 if dy > 0 else -1))/abs(dy))
                    end = (start[0]+dx*travel*.79, start[1]+dy*travel*.79, .112)
                    mid = _lerp(start, end, .53)
                    path = [start, (mid[0], mid[1], .197+u*.18), end]
                tube("rustic_brass", path, .016, 4)

    b.ring("rib", (0, 0, .075), (0, 0, .25), .442, .179, 16)
    for k in range(12):
        a = tau*k/12
        loop = [(r*cos(a), r*sin(a), h) for r, h in
                ((.178, .171), (.232, .294), (.416, .286), (.453, .161))]
        tube("rustic_brass", loop, .018, 4)
    b.cyl("black", (0, 0, .066), (0, 0, .634), .106, 10, caps=False)
    pale = "rustic_lab_frame"
    b.ring(pale, (0, 0, .486), (0, 0, .535), .234, .198, 16)
    for a, radius, h in ((-.433, 1.41, .39), (-.86, .457, .255), (-1.29, .483, .279),
                         (-1.943, .438, .263), (-2.77, .472, .268), (2.726, 1.389, .361),
                         (2.063, .429, .244), (1.201, 1.411, .301)):
        def arm(r, height):
            return r*cos(a), r*sin(a), height
        b.beam("rail_steel", arm(.08, .707), arm(.219, .511), .045, .035)
        if radius > 1:
            # The arched straps rise over the hoses before meeting a rim lug.
            reach = .426 if 0 < a < 2 else .494
            b.beam(pale, arm(.212, .513), arm(.46, .434), .073, .033)
            b.beam(pale, arm(.444, .436), arm(.724, reach), .078, .036)
            b.beam(pale, arm(.704, reach), arm(1.002, reach+.009), .079, .036)
            b.beam(pale, arm(.989, reach+.009), arm(radius, h), .084, .038)
            stud(*arm(radius-.04, .226), .069, h-.226, "rustic_cast")
        else:
            b.beam(pale, arm(.213, .518), arm(radius, h), .082, .038)
        stud(*arm(radius-.042, h+.016), .021, .022, "iron", 5)
    b.cyl("rail_steel", (0, 0, .559), (0, 0, .847), .104, 10, r2=.052)
    tube(red, [(.443, -.081, .227), (.25, -.103, .407), (.159, -.063, .785),
               (.118, -.057, .852), (.042, -.026, .89)], .019)

    # Keep the sleeve envelope and turn pitch. Sharpen the insulator skirts
    # around a narrow core so the gaps stay open behind the moving discharge.
    b.cyl("iron", (0, 0, .794), (0, 0, 2.04), .029, 8, caps=False)
    for k in range(15):
        z, r = .993+k*.072, .088-k*.0027
        mat = "rail_steel" if k < 5 else "steel" if k < 11 else "chrome"
        b.cyl(mat, (0, 0, z), (0, 0, z+.024), r, 8, r2=.026, caps=False)
        b.cyl(mat, (0, 0, z-.006), (0, 0, z), .026, 8, r2=r, caps=False)
    helix = []
    for k in range(73):
        a, r = k*tau/8, .134-.005*k/8
        helix.append((r*cos(a), r*sin(a), .973+.11*k/8))
    tube("steel", [(.023, 0, .895), *helix, (.021, 0, 2.01)], .0065, 4)
    b.cyl("chrome", (0, 0, 1.981), (0, 0, 2.526), .033, 8, r2=.01)
    return m


# ---------------------------------------------------------------------------
# 3. Roboport (4x4)
# ---------------------------------------------------------------------------

def _landing_bay(m, y, z):
    """A fixed landing ring over two shutters. The client drives these on a flight event."""
    b = m.body
    for mat, low, high, outside, inside in (
            ("rustic_brass", -.01, .086, .785, .55),
            ("brass", .086, .11, .739, .581),
            ("rail_steel", .086, .122, .586, .54)):
        b.ring(mat, (0, y, z+low), (0, y, z+high), outside, inside, 32)
    for k in range(20):
        a = k*tau/20
        x, cy = .665*cos(a), y+.665*sin(a)
        b.cyl("iron", (x, cy, z+.11), (x, cy, z+.134), .024, 6)
    b.cyl("black", (0, y, 1.14), (0, y, 1.21), .81, 24)
    # Leave the top of the well clear. Even at full travel the shutters run
    # below the sloping shoulder and above the well floor.
    for sign, name in ((1, "anim_door_n"), (-1, "anim_door_s")):
        part = m.part(name, pivot=(0, y, z-.052))
        half = [(sign*.576*cos(k*pi/16), y+sign*.576*sin(k*pi/16), z-.089) for k in range(17)]
        part.prism("black", half, (0, 0, .032))
        # Curved joins between the three overlapping plates on each shutter.
        def point(a, r):
            bend = .38*(1-r/.57)*sin(a)
            return (sign*r*cos(a+bend), y+sign*r*sin(a+bend), z-.057)
        for leaf in range(3):
            start, end = leaf*pi/3+.012, (leaf+1)*pi/3-.012
            outline = [point(start, r) for r in (.013, .14, .29, .43)]
            outline += [point(start+(end-start)*i/7, .57) for i in range(8)]
            outline += [point(end, r) for r in (.43, .29, .14, .013)]
            part.prism("tank_steel" if leaf == 1 else "tarnish", outline, (0, 0, .022))


def _port_rotor(m, x, y):
    # Eight frames show one quarter turn of a four-arm antenna.
    rotor = m.part("MastBeacon", pivot=(x, y, 2.39), axis=Z, motion=lambda t: (O, -tau*t))
    rotor.cyl("iron", (x, y, 2.31), (x, y, 2.46), .099, 12)
    for k in range(4):
        dx, dy = cos(k*pi/2), sin(k*pi/2)
        def tip(r):
            return x+r*dx, y+r*dy, 2.4
        rotor.cyl("rail_steel", tip(.06), tip(.40), .017, 6)
        rotor.cyl("iron", tip(.105), tip(.177), .107, 10, r2=.066)
        for i in range(3):
            rotor.cyl("steel", tip(.20+i*.058), tip(.225+i*.058), .052-i*.007, 7, r2=.028)


def build_roboport():
    """Factorio 2.1 HR roboport: octagonal grey/ochre body, round hatch doors & 4 blue arms."""
    m = Model("roboport", seconds=64/60)
    b = m.body

    # Octagonal steel base + weathered ochre bands matching roboport-base.png.
    base_oct = _octagon(1.32, 1.50, 0.45)
    body_oct = _octagon(1.22, 1.42, 0.42, 0.0, -0.12)
    band_oct = _octagon(1.24, 1.44, 0.42, 0.0, -0.12)
    b.prism("charcoal", [(*pt, 0.0) for pt in base_oct], (0, 0, 0.12))
    b.prism("tarnish", [(*pt, 0.12) for pt in body_oct], (0, 0, 1.04))
    b.prism("rustic_yellow", [(*pt, 0.12) for pt in band_oct], (0, 0, 0.18))
    for i in range(8):
        ia, ib = band_oct[i], band_oct[(i + 1) % 8]
        b.face("rustic_yellow", [(*ia, 0.94), (*ib, 0.94), (*ib, 1.16), (*ia, 1.16)])

    # Sloped octagonal shoulder frustum + ochre collar up to round top hatch.
    hatch_y, hatch_z = -0.05, 1.85
    top_oct = _octagon(0.85, 0.85, 0.28, 0.0, hatch_y)
    for i in range(8):
        j = (i + 1) % 8
        b.face("tarnish", [(*body_oct[i], 1.16), (*body_oct[j], 1.16),
                           (*top_oct[j], hatch_z - 0.16), (*top_oct[i], hatch_z - 0.16)])
        b.face("rustic_yellow", [(*top_oct[i], hatch_z - 0.16), (*top_oct[j], hatch_z - 0.16),
                                (*top_oct[j], hatch_z), (*top_oct[i], hatch_z)])
    # Annular ochre deck around the r=0.60 open circular pit so the dark bay shows cleanly.
    pit_oct = _octagon(0.56, 0.56, 0.26, 0.0, hatch_y)
    for i in range(8):
        j = (i + 1) % 8
        b.face("rustic_yellow", [(*top_oct[i], hatch_z), (*top_oct[j], hatch_z),
                                (*pit_oct[j], hatch_z), (*pit_oct[i], hatch_z)])

    _landing_bay(m, hatch_y, hatch_z)
    # Flush inclined covers on the front slope. Each is seated on the casing.
    for px in (-.385, .385):
        b.box("rail_steel", (px, -1.248, 1.441), (.695, .072, .675),
              bevel=.018, rot=(-.88, 0, 0))
        for dx in (-.28, .28):
            for u in (-.265, .265):
                a = (px+dx, -1.248+.771*u, 1.441+.637*u)
                b.cyl("iron", a, add(a, (0, -.04, .048)), .022, 6)

    # South front machinery bay: SW louvered box, horizontal compressor cylinder & vertical copper tubes.
    b.box("iron", (-0.86, -1.60, 0.42), (0.62, 0.62, 0.84), bevel=0.03)
    b.box("charcoal", (-0.92, -1.92, 0.42), (0.36, 0.04, 0.34))
    for k in range(4):
        b.box("rustic_steel", (-0.92, -1.94, 0.30 + k * 0.08), (0.32, 0.03, 0.03))
    b.cyl("tarnish", (-0.54, -1.60, 0.42), (0.28, -1.60, 0.42), 0.36, 16)
    b.cyl("rustic_yellow", (-0.18, -1.60, 0.42), (-0.08, -1.60, 0.42), 0.385, 16)
    for cx in (-0.48, -0.34):
        curved_pipe(b, "rustic_copper", [(cx, -1.36, 1.18), (cx, -1.82, 0.96), (cx, -1.95, 0.42)],
                    0.04, n=6, bend_r=0.10, flanges=False)
    for cx, ex in ((0.12, 0.25), (0.32, 0.40)):
        curved_pipe(b, "rustic_copper", [(cx, -1.28, 1.10), (cx, -1.52, 1.04), (ex, -1.52, 0.88)],
                    0.038, n=6, bend_r=0.08, flanges=False)

    # Rear lattice antenna mast, radiator cabinet & vent stacks matching roboport-base.png.
    mcx, mcy = -.65, 1.08
    # Bridge across the north shutter pocket without blocking its travel.
    b.box("iron", (0, 1.1, 1.605), (1.80, .46, .08), bevel=.025)
    for x in (-.69, .69):
        b.box("iron", (x, 1.1, 1.345), (.41, .46, .49), bevel=.033)
    b.box("charcoal", (-.15, 1.14, 1.71), (.41, .33, .25), bevel=.018)
    for x in (.35, .60):
        b.cyl("rustic_brass", (x, 1.15, 1.55), (x, 1.15, 1.79), .125, 10)
    for k in range(5):
        b.box("rail_steel", (-.94+k*.061, .925, 1.702), (.032, .205, .238), rot=(-.35, 0, 0))
    mlegs = [(-.18, -.16), (.18, -.16), (.18, .16), (-.18, .16)]
    for lx, ly in mlegs:
        b.beam("charcoal", (mcx + lx, mcy + ly, 1.60), (mcx + lx * 0.45, mcy + ly * 0.45, 2.26), 0.04, 0.04)
    for z0, z1 in ((1.60, 1.90), (1.90, 2.20), (2.20, 2.26)):
        f0 = 1.0 - 0.55 * (z0 - 1.60) / 0.66
        f1 = 1.0 - 0.55 * (z1 - 1.60) / 0.66
        for i in range(4):
            a_pt, b_pt = mlegs[i], mlegs[(i + 1) % 4]
            b.beam("charcoal", (mcx + a_pt[0] * f0, mcy + a_pt[1] * f0, z0),
                   (mcx + b_pt[0] * f1, mcy + b_pt[1] * f1, z1), 0.025, 0.025)
    b.cyl("iron", (mcx, mcy, 2.235), (mcx, mcy, 2.279), .147, 10)
    b.cyl("rail_steel", (mcx, mcy, 2.279), (mcx, mcy, 2.34), .048, 8)
    _port_rotor(m, mcx, mcy)
    b.box("iron", (-0.15, 1.15, 1.88), (0.38, 0.28, 0.30), bevel=0.02)
    b.cyl("rustic_steel", (0.35, 1.15, 1.72), (0.35, 1.15, 2.02), 0.11, 10)
    b.cyl("rustic_steel", (0.60, 1.15, 1.70), (0.60, 1.15, 1.94), 0.095, 10)

    # The compressor casting joins the front bank and its two U-shaped oil lines.
    b.box("iron", (.58, -1.617, .445), (.88, .622, .787), bevel=.066)
    b.box("rustic_yellow", (.58, -1.65, .79), (.80, .585, .172), bevel=.042)
    for i in range(6):
        x = .27+i*.119
        b.cyl("tarnish", (x, -1.935, .785), (x, -1.97, .785), .028, 6)
    b.cyl("rail_steel", (.09, -1.60, .43), (.235, -1.60, .43), .373, 16)
    for x in (-.51, -.349):
        b.pipe("rustic_copper", [(x, -1.949, .42), (x, -1.949, .082),
                                 (x, -1.89, .052), (x, -1.655, .052)], .034, 7)
    b.pipe("rustic_steel", [(.72, -1.898, .42), (.72, -1.968, .32), (.72, -1.968, .12),
                             (.992, -1.968, .12), (1.047, -1.90, .12), (1.047, -1.66, .25),
                             (.982, -1.66, .31)], .041, 7)

    charge = m.part("anim_charge")
    # Four iconic folded corner charging-arm trusses (blue channels + white steel A-frames).
    for sx in (-1, 1):
        for y_pos, zt in ((-0.95, 1.20), (0.95, 1.56)):
            root = (sx * 1.12, y_pos, 0.45)
            tip = (sx * 1.56, y_pos + (0.18 if y_pos > 0 else -0.18), zt)
            knee = (sx*1.56, tip[1], .405)
            b.beam("fulgora_blue", root, knee, .26, .18)
            b.beam("fulgora_blue", knee, tip, .208, .142)
            b.beam("rustic_steel", (sx*1.02, y_pos*.80, 1.35), tip, .122, .094)
            b.cyl("iron", (sx*1.51, tip[1], zt), (sx*1.71, tip[1], zt), .137, 10)
            for dy in (-0.11, 0.11):
                b.beam("fulgora_blue", add(root, (0, dy, 0)), add(tip, (0, dy, 0)), 0.18, 0.04, up=(0, 1, 0))
            b.beam("iron", (sx * 1.15, y_pos, 0.30), (sx * 1.15, y_pos, 1.00), 0.13, 0.10)
            a_top = add(tip, (sx * 0.05, 0.0, 0.30))
            curved_pipe(b, "rustic_steel", [add(tip, (0, -0.13, 0.04)), a_top, add(tip, (0, 0.13, 0.04))],
                        0.022, n=6, bend_r=0.04, flanges=False)
            _uv_sphere(b, "rustic_steel", a_top, 0.048, segs=8, rings=4)
            b.cyl("rustic_steel", a_top, add(a_top, (sx * 0.05, 0.0, 0.18)), 0.012, 5)
            _uv_sphere(b, "rustic_steel", add(tip, (sx * 0.06, 0.0, 0.06)), 0.06, segs=8, rings=4)
            # Hanging tubular charging loop below channel tip.
            b.beam("rustic_steel", add(tip, (0, -0.13, -0.04)), add(tip, (sx * 0.28, -0.13, -0.16)), 0.028, 0.028)
            b.beam("rustic_steel", add(tip, (0, 0.13, -0.04)), add(tip, (sx * 0.28, 0.13, -0.16)), 0.028, 0.028)
            b.beam("rustic_steel", add(tip, (sx * 0.28, -0.13, -0.16)), add(tip, (sx * 0.28, -0.13, -0.68)), 0.028, 0.028)
            b.beam("rustic_steel", add(tip, (sx * 0.28, 0.13, -0.16)), add(tip, (sx * 0.28, 0.13, -0.68)), 0.028, 0.028)
            b.beam("rustic_steel", add(tip, (sx * 0.28, -0.13, -0.68)), add(tip, (sx * 0.28, 0.13, -0.68)), 0.028, 0.028)
            curved_pipe(b, "rustic_red", [(sx * 1.20, y_pos + 0.08, 0.70), (sx * 1.44, y_pos + 0.10, 1.28),
                                   add(tip, (0, 0.06, 0))], 0.016, n=5, bend_r=0.06, flanges=False)
            b.cyl("iron", tip, add(tip, (sx*.16, 0, -.12)), .048, 8)
            _uv_sphere(charge, "arc", add(tip, (sx*.16, 0, -.12)), .062, segs=8, rings=4)
    return m


# ---------------------------------------------------------------------------
# 4. Storage tank (3x3, 4 Zenith ports)
# ---------------------------------------------------------------------------

def build_storage_tank(profile="zenith"):
    """Factorio 2.1 HR storage tank: bronze-rust drum, shallow lid, breather pipes & 4 ports."""
    m = Model("storage-tank")
    b = m.body
    rx, h = 1.32, 1.34

    # Dark ground skirt & weathered grey-bronze cylindrical main drum (NO roof handrail).
    b.cyl("charcoal", (0.0, 0.0, 0.0), (0.0, 0.0, 0.12), rx * 1.02, 28)
    b.cyl("patina", (0.0, 0.0, 0.08), (0.0, 0.0, h), rx, 28)
    for z_ring in (0.18, h - 0.04):
        b.ring("iron", (0.0, 0.0, z_ring - 0.03), (0.0, 0.0, z_ring + 0.03),
               rx * 1.028, rx * 0.99, 28)

    # Planar-UV riveted shallow conical lid (eliminates radial wood-grain streak lines).
    n_lid = 28
    for k in range(n_lid):
        a0, a1 = k * tau / n_lid, (k + 1) * tau / n_lid
        p0 = (rx * cos(a0), rx * sin(a0), h)
        p1 = (rx * cos(a1), rx * sin(a1), h)
        p2 = (0.25 * cos(a1), 0.25 * sin(a1), h + 0.16)
        p3 = (0.25 * cos(a0), 0.25 * sin(a0), h + 0.16)
        uv_q = [(0.5 + q[0] / (2.2 * rx), 0.5 + q[1] / (2.2 * rx)) for q in (p0, p1, p2, p3)]
        b.face("tank_steel", [p0, p1, p2, p3], uv=uv_q)
    # Folded rim with short studs and four dark welds down the shallow cone.
    b.ring("pole_rust", (0, 0, h-.064), (0, 0, h+.033), rx+.035, rx-.082, 28)
    for k in range(4):
        a = (k+.52)*tau/4
        b.beam("patina", (.232*cos(a), .232*sin(a), h+.165),
               ((rx-.047)*cos(a), (rx-.047)*sin(a), h+.011), .024, .012)
    for k in range(24):
        a = k * tau / 24
        b.cyl("rail_steel", ((rx - 0.03) * cos(a), (rx - 0.03) * sin(a), h),
              ((rx - 0.03) * cos(a), (rx - 0.03) * sin(a), h + 0.064), 0.024, 6)
    b.cyl("iron", (0.0, 0.0, h + 0.14), (0.0, 0.0, h + 0.24), 0.25, 16)
    b.cyl("rustic_steel", (0.0, 0.0, h + 0.24), (0.0, 0.0, h + 0.30), 0.13, 12)
    for k in range(8):
        a = k * tau / 8
        b.cyl("rustic_steel", (0.20 * cos(a), 0.20 * sin(a), h + 0.24),
              (0.20 * cos(a), 0.20 * sin(a), h + 0.27), 0.018, 6)

    # The rear riser branches twice on the lid. Both runs terminate in
    # the crown fitting, one below the other, clear of the sloped panels.
    b.cyl("patina", (0, 0, h+.285), (0, 0, h+.452), .088, 12)
    b.cyl("tarnish", (0, 0, h+.438), (0, 0, h+.476), .102, 12)
    curved_pipe(b, "tarnish", [(-1, 1, .997), (-1, 1, h+.326), (-1, -.12, h+.326),
                                (0, -.12, h+.326), (0, 0, h+.326)], .044, n=10, bend_r=.055, flanges=False)
    b.cyl("rustic_brass", (-1, .305, h+.275), (-1, .305, h+.433), .062, 10)
    curved_pipe(b, "tarnish", [(-1, .305, h+.40), (0, .305, h+.40), (0, 0, h+.40)],
                .044, n=10, bend_r=.069, flanges=False)
    curved_pipe(b, "tarnish", [(0, 0, h+.412), (.21, 0, h+.412), (.978, -.835, h+.267),
                                (1, -1, h+.245), (1, -1, .98)], .045, n=10, bend_r=.063, flanges=False)
    b.pipe("rustic_brass", [(1, -1, .978), (1, -1, 1.38), (1.34, -1, 1.38),
                             (1.38, -1, 1.32), (1.38, -1, .81)], .045, 9)
    for sx in (-1, 1):
        b.cyl("iron", (sx, -sx, 1.107), (sx, -sx, 1.258), .105, 12)
        b.cyl("rustic_brass", (sx, -sx, 1.213), (sx, -sx, 1.27), .144, 12)

    # The tall window is set into a bolted frame on the south wall.
    b.box("patina", (0, -rx+.014, .688), (.51, .155, .946), bevel=.044)
    b.box("black", (0, -rx-.071, .688), (.368, .065, .742), bevel=.03)
    b.box("glass", (0, -rx-.105, .688), (.287, .022, .629), bevel=.009)
    for side in (-1, 1):
        b.box("rustic_brass", (0, -rx-.072, .688+side*.406), (.472, .074, .083), bevel=.012)
        for z in (.282, .688, 1.094):
            b.cyl("rail_steel", (side*.20, -rx-.044, z), (side*.20, -rx-.121, z), .024, 6)

    # NW (-1, +1) and SE (+1, -1) vertical manifold columns + 4 exact Zenith pipe couplings.
    port_defs = [
        ((-1.0, 1.0), ((-1.0, 1.5), (0, 1)), ((-1.5, 1.0), (-1, 0))),
        ((1.0, -1.0), ((1.0, -1.5), (0, -1)), ((1.5, -1.0), (1, 0))),
    ]
    for (cx, cy), p_a, p_b in port_defs:
        b.cyl("iron", (cx, cy, 0.0), (cx, cy, 0.96), 0.26, 14)
        b.cyl("charcoal", (cx, cy, 0.90), (cx, cy, 0.98), 0.285, 14)
        b.cyl("rustic_steel", (cx, cy, 0.96), (cx, cy, 1.12), 0.18, 12)
        for face, normal in (p_a, p_b):
            coupling(b, face, normal, profile, horizontal=bool(normal[0]))
            dx, dy = normal
            b.cyl("iron", (cx, cy, 0.50), (face[0] - dx * 0.22, face[1] - dy * 0.22, 0.50), 0.36, 14)

    return m


# ---------------------------------------------------------------------------
# 5. Offshore pump (4 directional GLBs, 1 Zenith port)
# ---------------------------------------------------------------------------

def build_offshore_pump(facing=0, profile="zenith"):
    """Factorio 2.1 HR offshore pump (4 dirs): slotted twin barrels, exposed gears & yellow collar."""
    suffix = ("", "-east", "-south", "-west")[facing]
    m = Model("offshore-pump" + suffix, seconds=2*inline_pump.DURATION)
    b = m.body

    def rpt(pt):
        return _rot_pt(pt, facing)

    def box(mat, pos, size, bevel=0):
        b.box(mat, rpt(pos), size, bevel=bevel, rot=(0, 0, -facing*pi/2))

    # Exact Zenith pipe outlet at south land tile edge (rotates per directional GLB).
    face = (_rot_pt((0.0, -0.50, 0.0), facing)[0], _rot_pt((0.0, -0.50, 0.0), facing)[1])
    norm_3d = _rot_vec((0.0, -1.0, 0.0), facing)
    normal = (round(norm_3d[0]), round(norm_3d[1]))
    coupling(b, face, normal, profile, horizontal=bool(normal[0]))

    # Rounded land casting and a lower central crankcase below the slotted barrels.
    b.cyl("patina", rpt((0, -.34, .5)), rpt((0, .104, .5)), .355, 16)
    b.cyl("rustic_brass", rpt((0, -.34, .5)), rpt((0, -.277, .5)), .365, 16)
    b.cyl("iron", rpt((0, -.12, 0)), rpt((0, -.12, .37)), .25, 12)
    box("black", (0, .455, .315), (.903, .864, .34), .046)
    box("iron", (0, .564, .492), (.781, .692, .243), .032)
    inline_pump.pump_mechanism(m, rpt, shore=True)

    # Twin suction legs sit inside a single ochre yoke. The band follows the
    # actual bellows centre lines instead of covering the top of either hose.
    box("rustic_yellow", (0, 1.213, .534), (.53, .461, .262), .03)
    for side in (-1, 1):
        x = side*.238
        for mat, low, high, radius in (("iron", .015, .467, .207),
                                       ("tarnish", .187, .29, .23),
                                       ("rustic_yellow", .322, .61, .242),
                                       ("rustic_brass", .61, .655, .233)):
            b.cyl(mat, rpt((x, 1.25, low)), rpt((x, 1.25, high)), radius, 16)
        b.ring("iron", rpt((x, 1.25, .653)), rpt((x, 1.25, .69)), .215, .148, 16)
        box("iron", (x, .784, .642), (.27, .328, .253), .024)
        box("tarnish", (side*.456, 1.22, .385), (.106, .315, .216), .024)
        for y in (1.12, 1.31):
            b.cyl("steel", rpt((side*.50, y, .387)), rpt((side*.526, y, .387)), .024, 6)
        foot = (side*.558, 1.301, .047)
        b.beam("pole_rust", rpt((side*.484, 1.159, .439)), rpt(foot), .09, .075)
        # Outboard of the exposed shaft ends at |x|=.565, even at full throw.
        b.beam("tarnish", rpt((side*.456, 1.14, .39)), rpt((side*.621, 1.08, .394)), .082, .054)
        b.beam("tarnish", rpt((side*.621, 1.08, .394)), rpt((side*.621, .5, .066)), .074, .054)
        box("pole_rust", (side*.621, .5, .052), (.106, .158, .104), .016)
        box("iron", foot, (.108, .157, .094), .013)
    return m


def validate_offshore_pump():
    return inline_pump.validate()


BUILDERS = {
    "substation": build_substation,
    "beacon": build_beacon,
    "roboport": build_roboport,
    "storage-tank": build_storage_tank,
    "offshore-pump": build_offshore_pump,
}
